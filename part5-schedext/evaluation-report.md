# Part 5: Scheduler Evaluation Report

## Comparison Table

```
Scheduler       Workload                    Completion(s)  Avg_Lat(us)   P99_Lat(us)  Ctx_Switches
EEVDF           perf bench sched messaging      0.650           --            --          13,253
EEVDF           pipe_latency + CPU hog           --             4.70          3.89           --
scx_simple      perf bench sched messaging      0.754           --            --          68,684
scx_simple      pipe_latency + CPU hog           --             1.81          2.26           --
lkp_sched_wrr   perf bench sched messaging      0.685           --            --          13,166
lkp_sched_wrr   pipe_latency + CPU hog           --         11,999.67    12,002.51           --
```

*(Completion(s) and ctx_switches from `perf stat -e context-switches perf bench sched messaging -g 4 -l 1000`; latencies from `pipe_latency 1000` with a `yes` hog pinned to CPU 0, means over 3 trials.)*

## Task 5.1: scx_simple vs EEVDF

**Is scx_simple faster or slower than EEVDF?**

For the throughput workload (`perf bench sched messaging`), scx_simple is **slower** (0.754s mean vs. 0.650s for EEVDF) but generates **5× more context switches** (68,684 vs. 13,253). For the interactive latency workload (`pipe_latency + hog`), scx_simple is **faster** (1.81 µs vs. 4.70 µs).

The reason for these diverging results lies in scx_simple's design: it uses a **single global vtime-ordered DSQ**. Scheduling all tasks through one shared structure adds contention overhead, explaining the slower messaging benchmark (more context-switch overhead). However, the vtime ordering (similar to CFS virtual time) gives I/O-bound tasks that have been sleeping a lower virtual time than the CPU-bound hog, so the pipe_latency process gets dispatched ahead of the hog when it wakes — producing excellent interactive latency despite the simpler scheduler design. EEVDF is better overall because its per-rq EEVDF tree and lag-based eligibility are more cache-friendly and handle multi-CPU workloads with less global serialization.

## Per-Scheduler Analysis

### EEVDF (default)

EEVDF is the kernel's built-in scheduler. It gave the fastest perf bench completion (0.650s mean) and moderate pipe latency (4.70 µs avg) under CPU pressure. EEVDF uses lag-based eligibility: when pipe_latency's child wakes after a pipe write, it has accumulated positive lag (it was sleeping) and is immediately eligible with an earlier virtual deadline than the hog. This allows it to preempt the hog quickly — typically within one context switch delay (~13 µs). Context switches are low (13,253) because EEVDF gives each task a predictable base slice.

### scx_simple (FIFO global DSQ with vtime ordering)

scx_simple ran perf bench in 0.754s (slower than EEVDF) but produced the lowest pipe latency of all three schedulers: 1.81 µs avg with a CPU hog present. This seems counterintuitive, but scx_simple (in its default vtime mode) maintains per-task virtual time similar to CFS/EEVDF. The pipe_latency tasks accumulate low virtual time while sleeping, so they are dispatched ahead of the CPU-bound hog in the vtime-ordered global DSQ. The extremely high context switch count (68,684 vs. 13,253 for EEVDF) reflects that scx_simple's user-space vtime tracking causes more scheduling events than the kernel's native EEVDF implementation.

### lkp_sched_wrr (weighted round-robin)

lkp_sched_wrr ran perf bench in 0.685s (close to EEVDF) but produced catastrophic pipe latency: 11,999.67 µs (≈12ms) average — 2,553× worse than EEVDF. The root cause is the FIFO global DSQ: when pipe_latency's parent writes to the pipe and blocks on read, the child wakes and is enqueued in the global DSQ. However, the CPU hog was enqueued in the global DSQ *before* the child woke (it was re-enqueued when its 5ms slice expired prior to parent's write). Because the DSQ is strictly FIFO, the hog runs its full 5ms slice before the child can execute, and then another 5ms passes before parent can read the response. The measured 12ms round trip ≈ 2 × 5ms base_slice confirms this: each of parent→child and child→parent transitions must wait for one full hog timeslice.

The lkp_sched_wrr context switch count (13,166) is similar to EEVDF because both use similar base slices.

## CPU Time Fairness (lkp_sched_wrr)

Two `yes` CPU hogs pinned to CPU 0 ran for 10 seconds under lkp_sched_wrr — one at nice 0 (scx.weight=100) and one at nice 5 (scx.weight=33):

```
Nice  scx.weight  Expected_Ratio  Measured_Ratio  Nice0_ms  Nice5_ms
  0      100          3.03:1          2.98:1        2499.8    838.8
  5       33          1.00:1          1.00:1
```

The expected ratio is `100/33 = 3.03:1`; the measured ratio is `2499.8/838.8 = 2.98:1` — an error of only 1.7%. This confirms that the weight-proportional slice formula `slice_ns = WRR_BASE_SLICE_NS × weight / 100` correctly distributes CPU time.

## Future Improvements

To make lkp_sched_wrr production-quality, the following enhancements would be necessary:

1. **Virtual time / lag tracking**: Replace the FIFO global DSQ with a vtime-ordered DSQ (`scx_bpf_dsq_insert_vtime`). Track accumulated CPU time and compute a virtual deadline per task so that tasks that have used less CPU (sleepers, interactive tasks) are dispatched ahead of CPU-bound tasks. This alone would bring the pipe latency from 12ms to EEVDF-comparable levels.

2. **Per-CPU local DSQs**: The current design funnels all tasks through a single global DSQ, which becomes a contention point on multi-CPU systems. Using per-CPU local DSQs with a work-stealing mechanism (pull tasks from global when local is empty) would dramatically improve scalability.

3. **Yield-aware re-enqueueing**: Tasks that voluntarily yield (e.g., `sched_yield`) should not get a full fresh slice; they should receive a penalized slice or be placed at the back of the queue with their remaining slice time.

4. **Cache-warm affinity**: When a task is re-scheduled after blocking, it should preferentially return to the same CPU (its `prev_cpu`) to exploit warm caches. `scx_bpf_select_cpu_dfl` does this automatically, but a production scheduler should also track NUMA topology.

5. **Statistics and observability**: The current BPF map-based stats only capture per-task totals. A production scheduler would expose per-CPU utilization, queue depths, per-task miss rates, and latency histograms via BPF ring buffers or perf events.
