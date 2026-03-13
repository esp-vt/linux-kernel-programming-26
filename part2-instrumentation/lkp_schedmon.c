/*
 * LKP Project 2 - Part 2: Scheduler Instrumentation Module
 *
 * lkp_schedmon.c - Kprobe-based scheduling monitor (Stages 1–5)
 *
 * Attaches a kprobe to pick_next_task_fair() and accumulates per-task
 * scheduling statistics exposed via /proc/lkp_schedmon.
 *
 * Stage 1: Foundation  — kprobe, hash table, sched_count, policy
 * Stage 2: Timing      — TSC-based CPU time, weight, VR_RATE
 * Stage 3: EEVDF       — deadline, vlag, vol/invol classification
 * Stage 4: Multi-CPU   — per-CPU counters, migrations, PELT util_avg
 * Stage 5: Control     — module params (max_display, track_pid), write
 */
#define pr_fmt(fmt) "lkp: " fmt

#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/proc_fs.h>
#include <linux/seq_file.h>
#include <linux/kprobes.h>
#include <linux/hashtable.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
#include <linux/sched.h>
#include <linux/percpu.h>
#include <linux/sort.h>
#include <linux/uaccess.h>
#include <linux/moduleparam.h>
#include <asm/tsc.h>

MODULE_LICENSE("GPL");
MODULE_AUTHOR("LKP Student");
MODULE_DESCRIPTION("LKP: Scheduling Monitor with Kprobes (Stages 1-5)");

/* ============================================================
 * Stage 5: Module Parameters
 * ============================================================ */
static int max_display = 20;
module_param(max_display, int, 0644);
MODULE_PARM_DESC(max_display, "Max tasks to display (default 20)");

static int track_pid = -1;
module_param(track_pid, int, 0644);
MODULE_PARM_DESC(track_pid, "Track only this PID (-1 = all)");

/* ============================================================
 * Data Structures
 * ============================================================ */
#define TASK_HASH_BITS 10   /* 2^10 = 1024 buckets */

struct task_entry {
	int pid;
	char comm[TASK_COMM_LEN];
	unsigned long sched_count;
	int last_prio;
	int policy;

	/* Stage 2: CPU time and fairness */
	u64 total_cpu_cycles;
	u64 max_slice_cycles;
	u64 last_vruntime;
	unsigned long weight;       /* se.load.weight >> SCHED_LOAD_SHIFT */

	/* Stage 3: EEVDF metrics and context switch classification */
	u64 last_deadline;
	s64 last_vlag;
	unsigned long vol_switches;
	unsigned long invol_switches;

	/* Stage 4: migrations and PELT */
	int last_cpu;
	unsigned long migrations;
	unsigned long last_util_avg;

	struct hlist_node node;
};

/* Stage 4: per-CPU statistics */
struct cpu_stats {
	unsigned long context_switches;
};

/* ============================================================
 * Global State
 * ============================================================ */
static DEFINE_HASHTABLE(task_table, TASK_HASH_BITS);
static DEFINE_SPINLOCK(table_lock);

static DEFINE_PER_CPU(u64, last_start_tsc);
static DEFINE_PER_CPU(struct cpu_stats, pcpu_stats);

static struct proc_dir_entry *proc_entry;
static struct kprobe kp;

/* ============================================================
 * Helpers
 * ============================================================ */

static const char *policy_name(int policy)
{
	switch (policy) {
	case SCHED_NORMAL:   return "NORMAL";
	case SCHED_FIFO:     return "FIFO";
	case SCHED_RR:       return "RR";
	case SCHED_BATCH:    return "BATCH";
	case SCHED_IDLE:     return "IDLE";
	case SCHED_DEADLINE: return "DEADLINE";
	default:             return "OTHER";
	}
}

/* Stage 3: classify task behavior by vol/invol ratio (threshold = 10x) */
static const char *task_type(unsigned long vol, unsigned long invol)
{
	if (invol > 10 * vol && invol > 10) return "CPU-bound";
	if (vol > 10 * invol && vol > 10)   return "I/O-bound";
	return "Mixed";
}

/*
 * find_or_create_entry - look up PID in hash table; create if absent.
 * Must be called with table_lock held.
 * Allocates with GFP_ATOMIC (safe in kprobe / interrupt context).
 */
static struct task_entry *find_or_create_entry(int pid, const char *comm,
					       int prio, int policy)
{
	struct task_entry *entry;

	hash_for_each_possible(task_table, entry, node, pid) {
		if (entry->pid == pid)
			return entry;
	}

	entry = kmalloc(sizeof(*entry), GFP_ATOMIC);
	if (!entry)
		return NULL;

	entry->pid          = pid;
	strncpy(entry->comm, comm, TASK_COMM_LEN - 1);
	entry->comm[TASK_COMM_LEN - 1] = '\0';
	entry->sched_count  = 0;
	entry->last_prio    = prio;
	entry->policy       = policy;
	entry->total_cpu_cycles  = 0;
	entry->max_slice_cycles  = 0;
	entry->last_vruntime     = 0;
	entry->weight            = 0;
	entry->last_deadline     = 0;
	entry->last_vlag         = 0;
	entry->vol_switches      = 0;
	entry->invol_switches    = 0;
	entry->last_cpu          = -1;
	entry->migrations        = 0;
	entry->last_util_avg     = 0;

	hash_add(task_table, &entry->node, pid);
	return entry;
}

/* ============================================================
 * Kprobe Handler
 * pick_next_task_fair(struct rq *rq, struct task_struct *prev,
 *                     struct rq_flags *rf)
 * x86_64: rq=rdi, prev=rsi, rf=rdx
 * ============================================================ */
static int handler_pre(struct kprobe *p, struct pt_regs *regs)
{
	struct task_struct *prev = (struct task_struct *)regs->si;
	struct task_entry *entry;
	unsigned long flags;
	u64 now_tsc = rdtsc();
	int cpu = smp_processor_id();

	if (!prev)
		goto out_percpu;

	/* Stage 5: PID filter */
	if (track_pid != -1 && prev->pid != track_pid)
		goto out_percpu;

	spin_lock_irqsave(&table_lock, flags);

	entry = find_or_create_entry(prev->pid, prev->comm,
				     prev->prio, prev->policy);
	if (entry) {
		u64 start_tsc = __this_cpu_read(last_start_tsc);

		/* Stage 1 */
		entry->sched_count++;
		entry->last_prio = prev->prio;
		entry->policy    = prev->policy;

		/* Stage 2: CPU time via TSC */
		if (start_tsc > 0 && now_tsc > start_tsc) {
			u64 elapsed = now_tsc - start_tsc;
			entry->total_cpu_cycles += elapsed;
			if (elapsed > entry->max_slice_cycles)
				entry->max_slice_cycles = elapsed;
		}
		entry->last_vruntime = prev->se.vruntime;
		/*
		 * se.load.weight is scaled by SCHED_LOAD_SHIFT (10 bits) on
		 * 64-bit kernels via scale_load(). Shift back to get the
		 * sched_prio_to_weight[] table value (1024 for nice 0,
		 * 110 for nice 10, etc.).
		 */
		entry->weight = prev->se.load.weight >> 10; /* SCHED_LOAD_SCALE_SHIFT */

		/* Stage 3: EEVDF fields */
		entry->last_deadline = prev->se.deadline;
		entry->last_vlag     = prev->se.vlag;
		if (prev->__state == TASK_RUNNING)
			entry->invol_switches++;   /* preempted while runnable */
		else
			entry->vol_switches++;     /* blocked / sleeping */

		/* Stage 4: migrations and PELT */
		if (entry->last_cpu != -1 && entry->last_cpu != cpu)
			entry->migrations++;
		entry->last_cpu      = cpu;
		entry->last_util_avg = prev->se.avg.util_avg;
	}

	spin_unlock_irqrestore(&table_lock, flags);

out_percpu:
	/* Always update per-CPU TSC and context-switch counter */
	__this_cpu_write(last_start_tsc, now_tsc);
	__this_cpu_inc(pcpu_stats.context_switches);
	return 0;
}

/* ============================================================
 * Sorting comparators for sort()
 * ============================================================ */
static int cmp_cpu_time(const void *a, const void *b)
{
	const struct task_entry *ra = *(const struct task_entry **)a;
	const struct task_entry *rb = *(const struct task_entry **)b;

	if (rb->total_cpu_cycles > ra->total_cpu_cycles) return  1;
	if (rb->total_cpu_cycles < ra->total_cpu_cycles) return -1;
	return 0;
}

static int cmp_migrations(const void *a, const void *b)
{
	const struct task_entry *ra = *(const struct task_entry **)a;
	const struct task_entry *rb = *(const struct task_entry **)b;

	if (rb->migrations > ra->migrations) return  1;
	if (rb->migrations < ra->migrations) return -1;
	return 0;
}

/* ============================================================
 * /proc read handler
 * ============================================================ */
static int schedmon_show(struct seq_file *m, void *v)
{
	struct task_entry *entry, **arr;
	unsigned long flags;
	int bkt, count = 0, i;
	unsigned long cpu_ms, avg_slice_us, weight;
	char vr_buf[16];

	/* --- Section 1: main scheduling table (Stages 1 + 2) --- */
	seq_puts(m, "=== LKP Scheduling Monitor ===\n");
	seq_printf(m, "%-6s %-16s %10s %8s %12s %8s %8s %6s %s\n",
		   "PID", "COMM", "SCHED_CNT", "CPU_MS", "AVG_SLICE_US",
		   "WEIGHT", "VR_RATE", "PRIO", "POLICY");

	spin_lock_irqsave(&table_lock, flags);
	hash_for_each(task_table, bkt, entry, node)
		count++;

	if (count == 0) {
		spin_unlock_irqrestore(&table_lock, flags);
		return 0;
	}

	arr = kmalloc_array(count, sizeof(*arr), GFP_ATOMIC);
	if (!arr) {
		spin_unlock_irqrestore(&table_lock, flags);
		return -ENOMEM;
	}

	i = 0;
	hash_for_each(task_table, bkt, entry, node)
		arr[i++] = entry;

	sort(arr, count, sizeof(*arr), cmp_cpu_time, NULL);

	for (i = 0; i < min(count, max_display); i++) {
		weight = arr[i]->weight;
		cpu_ms = (tsc_khz > 0) ?
			 (unsigned long)(arr[i]->total_cpu_cycles / tsc_khz) : 0;
		avg_slice_us = 0;
		if (arr[i]->sched_count > 0 && tsc_khz > 0) {
			u64 avg_cyc = arr[i]->total_cpu_cycles /
				      arr[i]->sched_count;
			avg_slice_us = (unsigned long)(avg_cyc * 1000 / tsc_khz);
		}
		if (weight > 0)
			snprintf(vr_buf, sizeof(vr_buf), "%lu.%02lu",
				 1024UL / weight,
				 (1024UL * 100 / weight) % 100);
		else
			snprintf(vr_buf, sizeof(vr_buf), "N/A");

		seq_printf(m, "%-6d %-16s %10lu %8lu %12lu %8lu %8s %6d %s\n",
			   arr[i]->pid, arr[i]->comm,
			   arr[i]->sched_count, cpu_ms, avg_slice_us,
			   weight, vr_buf,
			   arr[i]->last_prio, policy_name(arr[i]->policy));
	}

	/* --- Section 2: EEVDF Metrics (Stage 3) --- */
	seq_puts(m, "\n=== EEVDF Metrics ===\n");
	seq_printf(m, "%-6s %-16s %16s %12s %8s %8s %s\n",
		   "PID", "COMM", "DEADLINE", "VLAG", "VOL_SW", "INVOL_SW",
		   "TYPE");
	for (i = 0; i < min(count, max_display); i++) {
		seq_printf(m, "%-6d %-16s %16llu %12lld %8lu %8lu %s\n",
			   arr[i]->pid, arr[i]->comm,
			   arr[i]->last_deadline, arr[i]->last_vlag,
			   arr[i]->vol_switches, arr[i]->invol_switches,
			   task_type(arr[i]->vol_switches,
				     arr[i]->invol_switches));
	}

	/* --- Section 3: Per-CPU Summary (Stage 4) --- */
	seq_puts(m, "\n=== Per-CPU Summary ===\n");
	seq_printf(m, "%-6s %s\n", "CPU", "CONTEXT_SWITCHES");
	for_each_online_cpu(i) {
		seq_printf(m, "%-6d %lu\n", i,
			   per_cpu(pcpu_stats, i).context_switches);
	}

	/* --- Section 4: Top Migrating Tasks (Stage 4) --- */
	seq_puts(m, "\n=== Top Migrating Tasks ===\n");
	seq_printf(m, "%-6s %-16s %10s %8s %8s\n",
		   "PID", "COMM", "MIGRATIONS", "LAST_CPU", "UTIL_AVG");
	sort(arr, count, sizeof(*arr), cmp_migrations, NULL);
	for (i = 0; i < min(count, 10); i++) {
		if (arr[i]->migrations == 0)
			break;
		seq_printf(m, "%-6d %-16s %10lu %8d %8lu\n",
			   arr[i]->pid, arr[i]->comm,
			   arr[i]->migrations, arr[i]->last_cpu,
			   arr[i]->last_util_avg);
	}

	kfree(arr);
	spin_unlock_irqrestore(&table_lock, flags);
	return 0;
}

/* ============================================================
 * Stage 5: /proc write handler  (reset / filter)
 * ============================================================ */
static ssize_t schedmon_write(struct file *file, const char __user *buf,
			      size_t count, loff_t *ppos)
{
	char kbuf[32];
	struct task_entry *entry;
	struct hlist_node *tmp;
	unsigned long flags;
	int bkt, i;

	if (count >= sizeof(kbuf))
		return -EINVAL;
	if (copy_from_user(kbuf, buf, count))
		return -EFAULT;
	kbuf[count] = '\0';
	/* strip trailing newline */
	if (count > 0 && kbuf[count - 1] == '\n')
		kbuf[count - 1] = '\0';

	if (strcmp(kbuf, "reset") == 0) {
		spin_lock_irqsave(&table_lock, flags);
		hash_for_each_safe(task_table, bkt, tmp, entry, node) {
			hash_del(&entry->node);
			kfree(entry);
		}
		spin_unlock_irqrestore(&table_lock, flags);
		for_each_possible_cpu(i)
			per_cpu(pcpu_stats, i).context_switches = 0;
		pr_info("stats reset\n");
	} else if (strncmp(kbuf, "filter ", 7) == 0) {
		if (strcmp(kbuf + 7, "all") == 0) {
			track_pid = -1;
		} else if (kstrtoint(kbuf + 7, 10, &track_pid) == 0) {
			/* Clear existing entries for other PIDs so the display
			 * immediately shows only the target PID. */
			spin_lock_irqsave(&table_lock, flags);
			hash_for_each_safe(task_table, bkt, tmp, entry, node) {
				if (entry->pid != track_pid) {
					hash_del(&entry->node);
					kfree(entry);
				}
			}
			spin_unlock_irqrestore(&table_lock, flags);
		} else {
			return -EINVAL;
		}
	}
	return count;
}

static int schedmon_open(struct inode *inode, struct file *file)
{
	return single_open(file, schedmon_show, NULL);
}

static const struct proc_ops schedmon_proc_ops = {
	.proc_open    = schedmon_open,
	.proc_read    = seq_read,
	.proc_write   = schedmon_write,
	.proc_lseek   = seq_lseek,
	.proc_release = single_release,
};

/* ============================================================
 * Module Init / Exit
 * ============================================================ */
static int __init lkp_schedmon_init(void)
{
	proc_entry = proc_create("lkp_schedmon", 0644, NULL,
				 &schedmon_proc_ops);
	if (!proc_entry)
		return -ENOMEM;

	kp.symbol_name = "pick_next_task_fair";
	kp.pre_handler = handler_pre;

	if (register_kprobe(&kp) < 0) {
		proc_remove(proc_entry);
		return -EAGAIN;
	}

	pr_info("scheduling monitor loaded\n");
	return 0;
}

static void __exit lkp_schedmon_exit(void)
{
	struct task_entry *entry;
	struct hlist_node *tmp;
	int bkt;

	unregister_kprobe(&kp);
	proc_remove(proc_entry);
	hash_for_each_safe(task_table, bkt, tmp, entry, node) {
		hash_del(&entry->node);
		kfree(entry);
	}
	pr_info("scheduling monitor unloaded\n");
}

module_init(lkp_schedmon_init);
module_exit(lkp_schedmon_exit);
