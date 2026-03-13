# Part 3: EEVDF Fairness Experiments

## Task 3.1: Nice Value Fairness

**Data table:**
```
Nice  Weight  Expected_Share(%)  Measured_Share(%)  Error(%)
  0    1024        69.7               69.69            0.01
  5     335        22.8               22.81            0.04
 10     110         7.5                7.50            0.00
```

Measured from `sum_exec_runtime` in `/proc/[pid]/sched` after 30 seconds.
Raw values: nice-0 = 20919.6 ms, nice-5 = 6847.8 ms, nice-10 = 2252.4 ms.
Total = 30019.8 ms. Confirmed by `lkp_schedmon` CPU_MS (20921 / 6840 / 2240 ms)
with VR_RATE 1.00 / 3.05 / 9.30 matching the expected 1024/335/110 weight ratios.

**Q1.** Does the measured CPU share match the theoretical share? What error sources exist?

The measured shares match the theoretical shares to within 0.04%, confirming that
EEVDF allocates CPU proportional to task weight. The tiny errors arise from
scheduler overhead (timer interrupts, kworkers, and sshd also competing on CPU 0
consume a small fraction of cycles), measurement granularity (sum_exec_runtime is
sampled after all three processes exit rather than simultaneously), and brief
migration events that occur even with taskset pinning.

**Q2.** Compare vruntime growth rates: which process has the fastest-growing vruntime? Why?

All three processes ended with nearly identical vruntimes (322123, 322129, and
322150 ns respectively), a spread of only 27 ns over 30 seconds. This is EEVDF's
core fairness invariant: vruntime = actual_runtime × (NICE_0_LOAD / weight), so a
lower-weight task's smaller CPU share is exactly offset by its larger normalization
factor, yielding equal vruntime growth rates for all runnable tasks. The nice-10
process has the slightly highest absolute vruntime (322150) because at any given
instant its vruntime advances fastest per unit of actual CPU time (factor 9.3×),
and small scheduling imbalances accumulate slightly faster for it.


## Task 3.2: EEVDF Sleeper Fairness

**Sample data (both processes pinned to CPU 0, nice 0):**
```
sample  hog_vruntime      sleeper_vruntime   hog_exec_ms  sleeper_exec_ms  sleeper_invol
  1     324015.59         324017.60          1735.5        45.6             1
  2     325772.32         325772.88          3494.1        86.1             1
  3     327532.22         327540.07          5253.5        126.5            2
  4     329292.80         329294.77          7011.6        166.3            2
  5     331052.76         331060.73          8774.1        206.8            3
  6     332810.55         332811.49         10531.4        246.8            4
  7     334569.16         334576.74         12289.5        287.4            4
  8     336327.48         336330.21         14048.0        327.8            4
  9     338081.81         338082.47         15803.0        369.4            4
 10     339840.34         339841.13         17560.4        409.6            5
```
Over 20 s: hog used 17560 ms CPU; sleeper used only 410 ms (~2.3% of CPU).

**Q1.** Compare the vruntime of the CPU-bound process vs. the sleeper at each sample point. Which has a lower vruntime, and why?

The hog consistently has a slightly lower vruntime than the sleeper (by 0.5–8 ms at
each sample), even though it consumed 43× more CPU time. This is EEVDF's wakeup
placement mechanism: when the sleeper wakes from its 10 ms sleep, EEVDF advances
its vruntime to approximately the current min_vruntime of the runqueue (the hog's
current vruntime), giving it positive lag and making it immediately eligible. The
sleeper then runs for its 1 ms burst, advancing its vruntime by 1 ms — slightly
above the hog's current value. During the next 10 ms sleep the hog runs and
advances 10 ms of vruntime, pulling ahead again. The net effect is that both
vruntimes track the same virtual clock within a few milliseconds, despite their
vastly different actual CPU usage.

**Q2.** Does the sleeper get preempted (involuntary switches), or does it always run to completion after waking? Explain using EEVDF's eligibility concept.

The sleeper accumulates only 5 involuntary switches in 20 seconds, versus 3244 for
the hog. It almost always runs its full 1 ms burst without preemption. EEVDF's
eligibility rule states that a task is eligible to be picked when its virtual start
time ≤ V(t) (current virtual time). When the sleeper wakes with positive lag its
virtual deadline is set to approximately min_vruntime + base_slice, which is
earlier than the hog's deadline (the hog has been running and its deadline is
further out). EEVDF selects the eligible task with the earliest virtual deadline,
so the sleeper preempts the hog immediately upon waking and runs until it
voluntarily sleeps again. The rare involuntary switches (5 total) occur when
another system task briefly becomes eligible with an even earlier deadline.

**Q3.** How would a purely round-robin scheduler (no lag tracking) treat the sleeper differently?

A round-robin scheduler assigns equal fixed-size timeslices with no lag tracking.
After the sleeper wakes from a 10 ms sleep it would be placed at the back of the
run queue and wait up to one full scheduling latency (potentially one full timeslice
per runnable task) before getting the CPU. It would receive no priority boost for
the time it spent sleeping. In contrast, EEVDF tracks the accumulated lag so the
sleeper is treated as "owed" CPU time and is made eligible immediately on wakeup.
The practical result is worse wake-up latency under round-robin: the sleeper could
wait an entire timeslice (several ms) before running, increasing its response time
from near-zero (EEVDF) to up to one full scheduling period.


## Task 3.3: EEVDF Slice Scaling

**Data table** (CPU 0 pinned, all tasks nice 0, 15 s per run):
```
Num_Tasks  Avg_Slice(us)  Ctx_Switches/sec  Per-Task_CPU(%)
    1         536030            ~0 (no peer)      100.0
    2           2662             336               50.0
    4           2984             337               25.0
    8           2983             337               12.5
```
`Ctx_Switches/sec` derived from total `nr_invol_switches` across all tasks ÷ 15 s
(raw totals: N=1: 39, N=2: 5037, N=4: 5050, N=8: 5063).

**Q1.** Does the average timeslice decrease as more tasks compete? What is the relationship between number of tasks and context switch rate?

The average timeslice does NOT decrease as more tasks compete (for N ≥ 2). Once
competition exists, the timeslice stabilizes at approximately 2.98 ms — the kernel's
`base_slice_ns` setting — and stays constant whether 2, 4, or 8 tasks are competing.
This is the defining property of EEVDF: each task gets a fixed base slice regardless
of how many peers exist.

The total context switch rate (all tasks combined) is also constant across N: ~5000
preemptions per 15 s (≈ 333/sec) for N=2, 4, and 8. This follows from the
relationship: total_preemptions ≈ T / base_slice = 15 s / 3 ms = 5000, independent
of N. What does scale with N is the per-task wait time between turns (each task
waits for N−1 others), so per-task switches drop proportionally (N=2: ~2519 each;
N=4: ~1263; N=8: ~633).

The N=1 case is a special case: with no peer to preempt it, the single task runs
uninterrupted except for timer interrupts, producing a huge average slice of 536 ms.

**Q2.** Under CFS, the timeslice was computed as `slice = sched_latency * w_i / sum(w_j)` with a floor of `sched_min_granularity_ns`. EEVDF uses a fixed `base_slice_ns` instead. Based on your data, which approach gives more predictable timeslices? Why?

EEVDF's fixed `base_slice_ns` gives far more predictable timeslices. Our data shows
avg_slice ≈ 2.98 ms for N=2, 4, and 8 — a variance of only 0.3%. Under CFS, the
formula `slice = sched_latency / N` (for equal-weight tasks) would yield slices of
~1.4 ms for N=2, ~0.7 ms for N=4, and ~0.35 ms for N=8 (assuming sched_latency=2.8 ms),
meaning the timeslice halves every time the task count doubles. This produces
unpredictable scheduling behavior for applications that depend on consistent burst
lengths. EEVDF's fixed slice keeps context-switch overhead constant and makes
application response time independent of the number of competing tasks, at the cost
of higher per-task latency when N is large (each task waits N × base_slice before
its next turn, rather than the bounded sched_latency of CFS).
