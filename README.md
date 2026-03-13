# LKP Project 2: Linux CPU Scheduling

**Name:** <!-- TODO: fill in your name -->
**PID:**  <!-- TODO: fill in your PID -->
**Course:** CS 4224 / CS 5264 / ECE 4414 / ECE 5414

## Overview

- **Part 1**: Observed the EEVDF scheduler using `perf sched`, `/proc/[pid]/sched`, and `ftrace`. Captured scheduling latency, vruntime evolution, and tracepoint-level context switch events.
- **Part 2**: Built `lkp_schedmon`, a 5-stage Kprobe-based kernel module that attaches to `pick_next_task_fair()` and exposes scheduling statistics (CPU time, vruntime, EEVDF deadline/vlag, per-CPU context switches, migrations) via `/proc/lkp_schedmon`.
- **Part 3**: Designed three controlled EEVDF fairness experiments: nice-value weight proportionality (< 0.04% error), sleeper fairness via lag tracking, and slice scaling behavior.
- **Part 4**: Compared SCHED_NORMAL, SCHED_FIFO, SCHED_RR latency under CPU pressure; measured EEVDF granularity tradeoffs; quantified Kprobe overhead (~1.25 µs per scheduling event).
- **Part 5**: Built `scx_simple` from the Linux v6.18 source tree; implemented `lkp_sched_wrr`, a weighted round-robin BPF scheduler using a global DSQ with weight-proportional timeslices; evaluated all three schedulers under throughput and latency workloads.
- **Part 6**: Reflected on AI tool usage throughout the project.

## Setup

**Kernel**: Linux v6.18 (custom build with `CONFIG_KPROBES`, `CONFIG_SCHED_CLASS_EXT`, `CONFIG_BPF_SYSCALL`, `CONFIG_DEBUG_INFO_BTF` enabled)

**VM**: QEMU x86_64, 4 CPUs (`-smp 4`), ~4 GB RAM

### Build Part 2 (kernel module)

```bash
cd part2-instrumentation
make
sudo insmod lkp_schedmon.ko
cat /proc/lkp_schedmon
```

### Build Part 4 (pipe latency tool)

```bash
cd part4-policies
make
./pipe_latency
```

### Build Part 5 (sched_ext schedulers)

```bash
# Copy files to kernel source tree
cp part5-schedext/lkp_sched_wrr.{bpf.c,c,h} ~/linux/tools/sched_ext/
# Edit ~/linux/tools/sched_ext/Makefile: add lkp_sched_wrr to c-sched-targets
cd ~/linux/tools/sched_ext
make lkp_sched_wrr     # also: make scx_simple
sudo ./build/bin/lkp_sched_wrr   # load scheduler
```

### Run Part 2 tests

```bash
cd part2-instrumentation/tests
sudo bash test_schedmon.sh all
```
