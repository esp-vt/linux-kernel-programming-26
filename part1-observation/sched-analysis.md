# Part 1: Scheduler Observation Analysis

## Task 1.1: perf sched Analysis

**Q1.** Which process type (CPU-bound, I/O-bound, sleep) has the highest average scheduling latency? Why?

I/O-bound processes have the highest average scheduling latency. From `perf-sched-latency.txt`, sshd (I/O-bound) averaged 0.179 ms and gmain averaged 0.222 ms, compared to dd (CPU-bound) at 0.137 ms and sleep processes at 0.093 ms. I/O-bound processes frequently wake from blocking calls and must wait in the run queue until a CPU is freed; since the CPU-bound `dd` processes monopolize CPUs by running their full timeslice, I/O-bound tasks accumulate more queue time before being selected. Sleep processes have the lowest latency because they wake at predictable, infrequent intervals when CPUs tend to be available.

**Q2.** From `perf sched map`, how many CPUs are actively used? Are any CPUs idle during the workload?

The system has 32 CPUs (CPUs 0–31), confirmed by the 32 migration threads (migration/0 through migration/31) visible in the latency table. During the 5-second recording all 32 CPUs had at least transient activity (kworker and migration events on every CPU). However, meaningful compute work (`dd`) was concentrated on roughly 8–10 CPUs; the remaining CPUs spent the majority of time in the idle state (`<idle>` entries dominate many CPU columns in the timehist output).

**Q3.** From `perf sched timehist`, what is the typical timeslice length for the CPU-bound processes?

The `dd` processes (CPU-bound) ran for approximately **1.6–2.3 ms** per scheduling event. Representative samples from `perf-sched-timehist.txt`: 1.694 ms (CPU 5), 2.257 ms (CPU 1), 1.967 ms (CPU 2), 1.872 ms (CPU 14), 1.653 ms (CPU 19), 1.610 ms (CPU 20). The typical timeslice is roughly 2 ms, consistent with EEVDF's default `base_slice_ns` (~2.8 ms) minus scheduler overhead.


## Task 1.2: vruntime Tracking

**Q1.** How does vruntime grow differently for nice 0 vs nice 10? Compute the ratio of vruntime growth rates and compare to the expected weight ratio from `sched_prio_to_weight[]` (nice 0 = 1024, nice 10 = 110).

Both processes have nearly identical **vruntime growth rates** over the 9-second run:

| PID   | nice | vruntime start (ms) | vruntime end (ms) | Δvruntime (ms) | exec_runtime Δ (ms) |
|-------|------|--------------------:|------------------:|---------------:|--------------------:|
| 30742 | 0    | 2752.27             | 11327.99          | **8575.7**     | 8575.8              |
| 30743 | 10   | 2781.79             | 11355.41          | **8573.6**     | 921.9               |

The vruntime growth rates are essentially **1:1** (both advance ~953 virtual ms/s), even though their actual CPU time differs by 9.3×. This is EEVDF's fairness invariant: Δvruntime = Δt_actual × (NICE_0_LOAD / weight). Nice 10 receives 1/9.31 of the CPU time, but each millisecond of real CPU time contributes 9.31× more to its vruntime—so the net virtual advance is equal for both. The actual exec_runtime ratio is 8575.8 / 921.9 ≈ **9.30×**, matching the theoretical weight ratio 1024/110 = **9.31×** to within 0.1%. Nice 0's measured CPU share is 8575.8 / (8575.8 + 921.9) = **90.3%**, matching the theoretical share 1024 / (1024 + 110) = **90.3%** exactly.

**Q2.** What is the ratio of involuntary to voluntary context switches for a CPU-bound process? Explain why this ratio makes sense.

For PID 30742 (nice 0, CPU-bound), at t = 9 s: **323 involuntary / 6 voluntary = 53.8:1**. This ratio makes sense because a CPU-bound process never blocks on I/O or sleeps—it always has work to do. The only way it leaves the CPU is when the scheduler timer fires and forces a preemption (involuntary switch). The tiny voluntary count (6 over 9 s) reflects only initial setup/startup calls, not steady-state behavior. A ratio >50:1 is characteristic of a tight compute loop with no blocking system calls.


## Task 1.3: ftrace Analysis

**Preemption event** (prev_state=R):
```
<idle>-0       [011] dNh2.  1301.142604: sched_wakeup: comm=kworker/u128:5 pid=217 prio=120 target_cpu=011
<idle>-0       [011] d..2.  1301.142615: sched_switch: prev_comm=swapper/11 prev_pid=0 prev_prio=120 prev_state=R ==> next_comm=kworker/u128:5 next_pid=217 next_prio=120
```
Explanation: The idle task (`swapper/11`) on CPU 11 was preempted while still runnable (`prev_state=R`). An interrupt woke `kworker/u128:5` (pid 217), whose wakeup (`sched_wakeup`) was recorded 11 µs before the switch. Because a newly-woken runnable task has lower vruntime than the idle task, the scheduler immediately preempted the idle task and switched to `kworker/u128:5`. The `dNh2` flags confirm the wakeup fired from a hardware interrupt context (`h`).

**Voluntary switch** (prev_state=S or D):
```
ftrace_sched.sh-31025   [004] d..2.  1301.142760: sched_switch: prev_comm=ftrace_sched.sh prev_pid=31025 prev_prio=120 prev_state=S ==> next_comm=swapper/4 next_pid=0 next_prio=120
```
Explanation: `ftrace_sched.sh` (pid 31025) voluntarily yielded CPU 4 (`prev_state=S`, interruptible sleep). The script called `sleep` or a blocking system call, causing it to block and remove itself from the run queue. With no other runnable task on CPU 4, the scheduler selected the idle task (`swapper/4`). This is a voluntary context switch: the process chose to wait rather than being forced off the CPU.

**Wakeup event** (sched_wakeup):
```
<idle>-0       [005] dNs6.  1301.159281: sched_wakeup: comm=sshd pid=2022 prio=120 target_cpu=005
<idle>-0       [005] d..2.  1301.159309: sched_switch: prev_comm=swapper/5 prev_pid=0 prev_prio=120 prev_state=R ==> next_comm=sshd next_pid=2022 next_prio=120
```
Explanation: `sshd` (pid 2022) was woken on CPU 5 at timestamp 1301.159281. The `sched_wakeup` event records that the kernel moved `sshd` from a sleeping state back onto the run queue, targeting CPU 5. The `dNs6` flags indicate the wakeup was triggered from a softirq context (`s`), consistent with a network packet arriving and notifying the SSH daemon. Within 28 µs, the scheduler preempted the idle task and switched to `sshd`.
