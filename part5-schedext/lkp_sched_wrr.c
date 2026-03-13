/* SPDX-License-Identifier: GPL-2.0 */
/*
 * LKP Project 2 - Part 5: Weighted Round-Robin sched_ext Scheduler
 *
 * lkp_sched_wrr.c - User-space loader for the BPF scheduler
 *
 * This program:
 * 1. Loads the BPF scheduler (lkp_sched_wrr.bpf.o)
 * 2. Attaches it to sched_ext
 * 3. Periodically prints dispatch count
 * 4. On Ctrl+C, reads per-task stats from the BPF map and prints a summary
 *
 * Build: Copy into tools/sched_ext/ in your kernel source tree,
 *        add lkp_sched_wrr to the Makefile targets, then: make lkp_sched_wrr
 *
 * Reference: tools/sched_ext/scx_simple.c in the kernel source
 */
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <unistd.h>
#include <string.h>
#include <assert.h>
#include <libgen.h>
#include <bpf/bpf.h>
#include <scx/common.h>

#include "lkp_sched_wrr.h"
#include "lkp_sched_wrr.bpf.skel.h"

static volatile int running = 1;

static void sigint_handler(int sig)
{
	(void)sig;
	running = 0;
}

/*
 * print_task_stats - Read and display per-task statistics from the BPF map
 *
 * Iterates over the task_stats BPF hash map and prints a summary table.
 */
static void print_task_stats(int map_fd)
{
	unsigned int key = 0, next_key;
	struct task_stat stat;
	int count = 0;

	printf("\n=== lkp_sched_wrr Statistics ===\n");
	printf("%-6s %-16s %8s %12s %14s %8s\n",
	       "PID", "COMM", "RUNS", "TOTAL_US", "AVG_SLICE_US", "WEIGHT");

	while (bpf_map_get_next_key(map_fd, &key, &next_key) == 0) {
		if (bpf_map_lookup_elem(map_fd, &next_key, &stat) == 0) {
			unsigned long long total_us = stat.total_runtime_ns / 1000;
			unsigned long long avg_us = stat.nr_runs > 0 ?
						    total_us / stat.nr_runs : 0;
			printf("%-6u %-16s %8u %12llu %14llu %8u\n",
			       next_key, stat.comm, stat.nr_runs,
			       total_us, avg_us, stat.weight);
			count++;
		}
		key = next_key;
	}

	printf("\nTotal tasks tracked: %d\n", count);
}

int main(int argc, char *argv[])
{
	struct lkp_sched_wrr *skel;
	struct bpf_link *link;

	(void)argc;
	(void)argv;

	signal(SIGINT, sigint_handler);
	signal(SIGTERM, sigint_handler);

	/* Open the BPF skeleton */
	skel = SCX_OPS_OPEN(wrr_ops, lkp_sched_wrr);

	/* Load the BPF program */
	SCX_OPS_LOAD(skel, wrr_ops, lkp_sched_wrr, uei);

	/* Attach the scheduler */
	link = SCX_OPS_ATTACH(skel, wrr_ops, lkp_sched_wrr);

	printf("lkp_sched_wrr loaded. Press Ctrl+C to stop.\n");

	/* Main loop: print dispatch stats every second */
	while (running && !UEI_EXITED(skel, uei)) {
		printf("dispatches: %llu\n",
		       (unsigned long long)skel->bss->nr_dispatches);
		fflush(stdout);
		sleep(1);
	}

	/* Print per-task stats on exit */
	int map_fd = bpf_map__fd(skel->maps.task_stats);
	print_task_stats(map_fd);

	/* Clean up */
	bpf_link__destroy(link);
	UEI_REPORT(skel, uei);
	lkp_sched_wrr__destroy(skel);

	return 0;
}
