/* SPDX-License-Identifier: GPL-2.0 */
/*
 * LKP Project 2 - Part 5: Weighted Round-Robin sched_ext Scheduler
 *
 * lkp_sched_wrr.bpf.c - BPF scheduler implementing weighted round-robin
 *
 * Tasks with higher weight get proportionally longer timeslices.
 * All tasks are dispatched to a single global DSQ.
 *
 * Build: Copy into tools/sched_ext/ in your kernel source tree,
 *        add lkp_sched_wrr to the Makefile targets, then: make lkp_sched_wrr
 *
 * Reference: tools/sched_ext/scx_simple.bpf.c in the kernel source
 */
#include <scx/common.bpf.h>

char _license[] SEC("license") = "GPL";

/*
 * Shared constants (must match lkp_sched_wrr.h).
 * We redefine them here because BPF programs cannot directly #include
 * user-space headers. Keep these in sync with lkp_sched_wrr.h.
 */
#define WRR_DSQ_GLOBAL    0
#define WRR_BASE_SLICE_NS (5ULL * 1000 * 1000)  /* 5ms base slice */

UEI_DEFINE(uei);

/* Counter for total dispatches (visible to user-space via bss) */
u64 nr_dispatches;

/*
 * Per-task statistics stored in a BPF hash map.
 * IMPORTANT: Field order must match struct task_stat in lkp_sched_wrr.h
 * and lkp_sched_wrr.c exactly, since BPF maps transfer raw bytes.
 */
struct task_stat {
	char comm[16];
	u32 nr_runs;
	u64 total_runtime_ns;
	u32 weight;
};

struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(max_entries, 4096);
	__type(key, u32);     /* PID */
	__type(value, struct task_stat);
} task_stats SEC(".maps");

/* Per-CPU tracking of task start time */
struct {
	__uint(type, BPF_MAP_TYPE_PERCPU_ARRAY);
	__uint(max_entries, 1);
	__type(key, u32);
	__type(value, u64);   /* start timestamp in ns */
} start_time SEC(".maps");

/*
 * ops.select_cpu - Called to select which CPU a waking task should run on
 *
 * If the selected CPU is idle, dispatch directly to its local DSQ
 * to avoid the overhead of going through the global DSQ.
 */
s32 BPF_STRUCT_OPS(wrr_select_cpu, struct task_struct *p,
		   s32 prev_cpu, u64 wake_flags)
{
	bool is_idle = false;
	s32 cpu;

	cpu = scx_bpf_select_cpu_dfl(p, prev_cpu, wake_flags, &is_idle);

	if (is_idle) {
		u64 slice = WRR_BASE_SLICE_NS * p->scx.weight / 100;
		scx_bpf_dsq_insert(p, SCX_DSQ_LOCAL, slice, 0);
		__sync_fetch_and_add(&nr_dispatches, 1);
	}

	return cpu;
}

/*
 * ops.enqueue - Called when a task becomes runnable
 *
 * Dispatch the task to the global DSQ with a timeslice proportional
 * to its weight.
 *
 * Weight-proportional slice:
 *   slice_ns = WRR_BASE_SLICE_NS * p->scx.weight / 100
 *
 * sched_ext weights (p->scx.weight):
 *   nice -20 -> weight ~3273 -> slice ~= 163.65ms
 *   nice 0   -> weight 100   -> slice = 5ms
 *   nice 5   -> weight ~33   -> slice ~= 1.65ms
 *   nice 10  -> weight ~11   -> slice ~= 0.55ms
 */
void BPF_STRUCT_OPS(wrr_enqueue, struct task_struct *p, u64 enq_flags)
{
	u64 slice = WRR_BASE_SLICE_NS * p->scx.weight / 100;
	scx_bpf_dsq_insert(p, WRR_DSQ_GLOBAL, slice, enq_flags);
	__sync_fetch_and_add(&nr_dispatches, 1);
}

/*
 * ops.dispatch - Called when a CPU needs work
 *
 * Move tasks from the global DSQ to the requesting CPU's local DSQ.
 */
void BPF_STRUCT_OPS(wrr_dispatch, s32 cpu, struct task_struct *prev)
{
	scx_bpf_dsq_move_to_local(WRR_DSQ_GLOBAL);
}

/*
 * ops.running - Called when a task starts running on a CPU
 *
 * Record the start time so we can compute runtime in ops.stopping.
 */
void BPF_STRUCT_OPS(wrr_running, struct task_struct *p)
{
	u32 key = 0;
	u64 now = bpf_ktime_get_ns();
	u64 *start = bpf_map_lookup_elem(&start_time, &key);
	if (start)
		*start = now;
}

/*
 * ops.stopping - Called when a task stops running
 *
 * Compute how long the task ran and accumulate statistics.
 */
void BPF_STRUCT_OPS(wrr_stopping, struct task_struct *p, bool runnable)
{
	u32 key = 0;
	u64 now = bpf_ktime_get_ns();
	u64 delta = 0;
	u64 *start;
	struct task_stat *stat, new_stat = {};

	start = bpf_map_lookup_elem(&start_time, &key);
	if (start && *start) {
		delta = now - *start;
		*start = 0;
	}

	/* Copy pid to stack so the verifier accepts it as a map key */
	u32 pid = p->pid;
	stat = bpf_map_lookup_elem(&task_stats, &pid);
	if (stat) {
		stat->nr_runs++;
		stat->total_runtime_ns += delta;
		stat->weight = p->scx.weight;
	} else {
		new_stat.nr_runs = 1;
		new_stat.total_runtime_ns = delta;
		new_stat.weight = p->scx.weight;
		bpf_probe_read_kernel_str(new_stat.comm, sizeof(new_stat.comm),
					  p->comm);
		bpf_map_update_elem(&task_stats, &pid, &new_stat, BPF_ANY);
	}
}

/*
 * ops.enable - Called when a task is enabled for scheduling by this scheduler
 */
void BPF_STRUCT_OPS(wrr_enable, struct task_struct *p)
{
	/* Nothing special needed for WRR */
}

/*
 * ops.init - Called when the scheduler is loaded
 *
 * Create the global DSQ.
 */
s32 BPF_STRUCT_OPS_SLEEPABLE(wrr_init)
{
	return scx_bpf_create_dsq(WRR_DSQ_GLOBAL, -1);
}

/*
 * ops.exit - Called when the scheduler is unloaded
 */
void BPF_STRUCT_OPS(wrr_exit, struct scx_exit_info *ei)
{
	UEI_RECORD(uei, ei);
}

/*
 * Scheduler operations structure - register callbacks with sched_ext
 */
SCX_OPS_DEFINE(wrr_ops,
	       .select_cpu  = (void *)wrr_select_cpu,
	       .enqueue     = (void *)wrr_enqueue,
	       .dispatch    = (void *)wrr_dispatch,
	       .running     = (void *)wrr_running,
	       .stopping    = (void *)wrr_stopping,
	       .enable      = (void *)wrr_enable,
	       .init        = (void *)wrr_init,
	       .exit        = (void *)wrr_exit,
	       .name        = "lkp_wrr");
