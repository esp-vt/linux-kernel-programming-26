/* SPDX-License-Identifier: GPL-2.0 */
/*
 * LKP Project 2 - Part 5: Weighted Round-Robin sched_ext Scheduler
 *
 * lkp_sched_wrr.h - Shared definitions between BPF and user-space
 *
 * IMPORTANT: This header defines the struct layout shared between the BPF
 * program and the user-space loader. Both sides MUST agree on field order
 * and types, since BPF maps transfer raw bytes.
 */
#ifndef __LKP_SCHED_WRR_H
#define __LKP_SCHED_WRR_H

/* DSQ ID for the global dispatch queue */
#define WRR_DSQ_GLOBAL  0

/* Base timeslice in nanoseconds (5ms) */
#define WRR_BASE_SLICE_NS   (5ULL * 1000 * 1000)

/* Default weight for scaling (nice 0 = weight 100 in sched_ext) */
#define WRR_DEFAULT_WEIGHT  100

/* Maximum tasks to track in BPF maps */
#define WRR_MAX_TASKS   4096

/*
 * Per-task statistics, stored in a BPF hash map.
 * Shared between BPF program and user-space loader.
 *
 * Field order must match exactly in both lkp_sched_wrr.bpf.c and
 * lkp_sched_wrr.c. Do not reorder fields.
 */
struct task_stat {
    char comm[16];
    unsigned int nr_runs;               /* number of times scheduled */
    unsigned long long total_runtime_ns; /* cumulative runtime in ns */
    unsigned int weight;                /* task weight (from p->scx.weight) */
};

#endif /* __LKP_SCHED_WRR_H */
