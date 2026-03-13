#!/bin/bash
# LKP Project 2 - Part 3, Task 3.3
# run_slice_scaling.sh: EEVDF Slice Scaling experiment
#
# Runs 1, 2, 4, 8 identical CPU-bound processes on CPU 0 and measures
# average timeslice and context switch rate from lkp_schedmon.
#
# Usage: sudo ./run_slice_scaling.sh [cpu]
# Requires: lkp_schedmon module loaded

set -euo pipefail

CPU="${1:-0}"
DURATION=15
PROC_FILE="/proc/lkp_schedmon"
OUTPUT="slice-scaling-results.csv"

if [[ ! -f "$PROC_FILE" ]]; then
    echo "ERROR: $PROC_FILE not found. Load lkp_schedmon first."
    exit 1
fi

echo "=== EEVDF Slice Scaling Experiment ==="
echo "CPU: ${CPU}, Duration per run: ${DURATION}s"
echo ""

echo "num_tasks,avg_slice_us,ctx_switches_total,ctx_switches_per_sec,per_task_cpu_pct,sum_exec_runtime_ms,nr_invol_switches" > "$OUTPUT"

for N in 1 2 4 8; do
    echo "--- Running with $N task(s) ---"
    PIDS=()

    # Reset module stats
    echo reset > "$PROC_FILE"
    sleep 0.5

    # Spawn N CPU hogs pinned to CPU
    for (( i=0; i<N; i++ )); do
        taskset -c "$CPU" bash -c \
            "end=\$((SECONDS + ${DURATION} + 2)); while [[ \$SECONDS -lt \$end ]]; do :; done" &
        PIDS+=($!)
    done

    # Let them run
    sleep "$DURATION"

    # Collect from lkp_schedmon: sum AVG_SLICE_US and ctx switches for our PIDs
    total_avg_slice=0
    total_cpu_ms=0
    total_invol=0
    total_sum_exec=0
    found=0

    for pid in "${PIDS[@]}"; do
        # Get AVG_SLICE_US (field 5) and CPU_MS (field 4) from main section
        line=$(awk -v p="$pid" '$1==p {print}' "$PROC_FILE" | head -1)
        if [[ -n "$line" ]]; then
            avg_slice=$(echo "$line" | awk '{print $5}')
            cpu_ms=$(echo "$line" | awk '{print $4}')
            total_avg_slice=$(( total_avg_slice + avg_slice ))
            total_cpu_ms=$(( total_cpu_ms + cpu_ms ))
            found=$(( found + 1 ))
        fi

        # Get from /proc/pid/sched
        if [[ -f "/proc/$pid/sched" ]]; then
            invol=$(grep "nr_involuntary_switches" "/proc/$pid/sched" | awk '{print $NF}' | head -1)
            exec_rt=$(grep "se\.sum_exec_runtime" "/proc/$pid/sched" | awk '{print $NF}' | head -1)
            total_invol=$(( total_invol + ${invol:-0} ))
            # sum_exec_runtime is a float in ms; truncate to int
            total_sum_exec=$(echo "$total_sum_exec + ${exec_rt:-0}" | awk '{printf "%d", $1}')
        fi
    done

    # Get total context switches on CPU 0 from Per-CPU Summary
    cpu0_switches=$(awk '/=== Per-CPU Summary ===/,/=== /' "$PROC_FILE" | \
                    awk -v cpu="$CPU" '$1==cpu {print $2}' | head -1)
    cpu0_switches=${cpu0_switches:-0}
    ctx_per_sec=$(( cpu0_switches / DURATION ))

    # Average slice across found tasks
    if [[ $found -gt 0 ]]; then
        avg_slice_avg=$(( total_avg_slice / found ))
    else
        avg_slice_avg=0
    fi

    # Per-task CPU%: each task gets 1/N of the CPU
    per_task_pct=$(echo "scale=1; 100 / $N" | bc)

    echo "  Tasks found in module: $found / $N"
    echo "  Avg slice: ${avg_slice_avg} us"
    echo "  CPU 0 ctx switches: ${cpu0_switches} (${ctx_per_sec}/sec)"
    echo "  Per-task CPU: ${per_task_pct}%"
    echo ""

    echo "$N,$avg_slice_avg,$cpu0_switches,$ctx_per_sec,$per_task_pct,$total_sum_exec,$total_invol" >> "$OUTPUT"

    # Kill hogs
    for pid in "${PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null || true
    sleep 1
done

echo "Results saved to $OUTPUT"
echo ""
cat "$OUTPUT"
