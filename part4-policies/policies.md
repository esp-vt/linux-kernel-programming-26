# Part 4: Scheduling Policy Comparison

## Task 4.1: RT vs NORMAL Scheduling

**Comparison table (without CPU hog):**
```
Policy        Avg_Latency(us)  P99_Latency(us)  Jitter(us)
SCHED_NORMAL       1.89             3.56            0.60
SCHED_FIFO         1.80             3.63            0.80
SCHED_RR           1.77             3.08            0.71
```
*(Means across 3 trials; jitter = mean stddev)*

**Comparison table (with CPU hog on same CPU):**
```
Policy        Avg_Latency(us)  P99_Latency(us)  Jitter(us)
SCHED_NORMAL       4.27             4.18           37.02
SCHED_FIFO         1.64             1.67            0.58
SCHED_RR           1.65             1.72            0.67
```
*(Means across 3 trials; jitter = mean stddev)*

**Q1.** Why do RT policies give lower latency than SCHED_NORMAL?

RT policies (SCHED_FIFO and SCHED_RR) belong to the real-time scheduling class, which has higher priority than SCHED_NORMAL (EEVDF/CFS). When an RT task is runnable, the kernel immediately preempts any NORMAL task, regardless of how long the NORMAL task has been running or how much of its timeslice remains. Without a hog, latencies are comparable because the pipe_latency processes face no competition. With a CPU-bound SCHED_NORMAL hog present, the hog is instantly preempted whenever the RT pipe_latency processes become runnable after a pipe wake-up, cutting avg latency from 4.27 µs to ~1.64 µs and reducing jitter from 37 µs to under 1 µs.

**Q2.** What is the difference between SCHED_FIFO and SCHED_RR? Did your measurements show a difference?

SCHED_FIFO runs until the task blocks, yields, or is preempted by a higher-priority RT task — it has no timeslice. SCHED_RR adds a round-robin timeslice (typically 100 ms) among equal-priority RT tasks, so they take turns if none block. Our measurements showed no meaningful difference (avg 1.64 vs 1.65 µs, P99 1.67 vs 1.72 µs with hog). This is expected: pipe_latency immediately blocks on each pipe read/write, voluntarily yielding the CPU before any RR timeslice would expire. The distinction between FIFO and RR only matters when RT tasks of equal priority are CPU-bound and never block.


## Task 4.2: Preemption and Interactive Responsiveness

**Granularity results (SCHED_NORMAL, with CPU-bound hog on CPU 0):**
```
base_slice_ns  Multiplier  Avg_Latency(us)  P99_Latency(us)  Hog_Iters/10s
1400000         0.5x            7.00            2.99           79,594,777
2800000         1.0x (def)     17.89           11.78           41,787,338
5600000         2.0x           33.42           45.59           30,202,296
```
*(Avg and P99 are means across 3 trials)*

**Q1.** How does halving the base slice affect interactive latency? How does doubling it?

Halving base_slice_ns from 2.8 ms to 1.4 ms reduces avg latency from ~17.9 µs to ~7.0 µs and P99 from ~11.8 µs to ~3.0 µs — a 2.5× improvement. Smaller slices cause the scheduler to preempt the hog more frequently, so when pipe_latency's child wakes up on a pipe write, it waits a shorter time before being scheduled. Doubling base_slice_ns to 5.6 ms raises avg latency to ~33.4 µs and P99 to ~45.6 µs — roughly 2× worse than default. The hog holds the CPU for longer stretches, making the pipe_latency processes wait for the entire remaining slice before getting CPU.

**Q2.** What happens to the CPU hog's throughput as you change granularity? Why?

Counterintuitively, the hog achieves *more* iterations with a smaller base slice (79.6M at 0.5x vs 30.2M at 2x). With a smaller base_slice_ns, the pipe_latency workload (which alternates between blocking on pipes and running) completes its brief CPU bursts faster and blocks again sooner, returning CPU to the hog more quickly. With a larger slice, pipe_latency's EEVDF lag accumulates while it is blocked; when it wakes up, the scheduler treats it as highly eligible and may grant it extra priority, temporarily starving the hog. As the PDF notes, EEVDF's lag-based eligibility can produce results that differ from the simple "larger slice = less preemption = more hog throughput" intuition.

**Q3.** Explain the latency-throughput tradeoff in one paragraph.

Scheduling granularity captures the fundamental latency-throughput tradeoff: a smaller timeslice (lower base_slice_ns) improves interactive latency by preempting long-running tasks more frequently, giving I/O-bound or short tasks faster access to the CPU when they wake up. However, more frequent preemptions increase the overhead from context switches, TLB flushes, and cache warming — each switch costs roughly 13 µs in our setup. A larger timeslice amortizes this overhead by letting each task run longer, improving throughput for CPU-bound work at the cost of making interactive tasks wait longer for a turn. The default 2.8 ms balances these concerns; halving it to 1.4 ms cuts interactive latency 2.5× but also reduces measured hog throughput, while doubling to 5.6 ms degrades responsiveness significantly with only modest throughput improvement.


## Task 4.3: Scheduling Overhead Measurement

**perf bench sched messaging results (4 groups, 1000 loops):**
```
Trial  Ctx_Switches  CPU_Migrations  Time(s)  Ctx_SW/sec  Migrations/sec
  1      92,853        20,045         0.249    372,900       80,500
  2      98,621        19,367         0.250    394,484       77,468
  3      93,792        18,081         0.234    400,821       77,269
Mean     95,089        19,164         0.244    389,402       78,412
```

**Q1.** Report context switches/sec and CPU migrations/sec during perf bench sched messaging.

Across 3 trials the benchmark produced an average of **389,402 context switches/sec** and **78,412 CPU migrations/sec**. The high migration rate reflects the 32-CPU system's load balancer actively redistributing the messaging threads across idle cores.

**Q2.** What is the Kprobe overhead in nanoseconds per scheduling event?

```
Condition               Avg_Latency(us)  Overhead vs baseline
Baseline (no module)        13.40 µs          —
Instrumented (kprobe)       15.90 µs        +2.50 µs
```

A pipe round-trip involves exactly 2 context switches (parent→child, child→parent), so 2 kprobe invocations of the `pick_next_task_fair` handler. The measured overhead per round-trip is 15.90 − 13.40 = **2.50 µs**, giving a per-scheduling-event overhead of **≈ 1,250 ns (1.25 µs)**. This is consistent with a kprobe handler that reads several task_struct fields, performs a hash lookup under a spinlock, and updates counters.

**Q3.** Compare your overhead to the context switch cost itself. Is the instrumentation cost significant relative to what it measures?

Each context switch costs approximately 13.40 µs / 2 = **6.7 µs** in our setup (half the round-trip latency). The kprobe overhead of 1,250 ns is about **19% of the context switch cost**. For a production system this would be too costly (nearly a 20% slowdown on the measured path), but for a diagnostic monitoring tool it is acceptable — the instrumentation adds less than one-fifth of the cost of the event it observes, and it can be loaded and unloaded on demand without recompiling the kernel.
