#!/bin/bash
# LKP Project 2 - Part 3, Task 3.1
# run_fairness.sh: Nice value fairness experiment
#
# Runs 3 CPU-bound processes with different nice values on 1 CPU
# and measures CPU time distribution.
#
# Usage: sudo ./run_fairness.sh [cpu] [duration]

set -euo pipefail

CPU="${1:-0}"
DURATION="${2:-30}"
PIDS=()
OUTPUT="fairness-results.csv"

cleanup() {
    echo "Cleaning up..."
    for pid in "${PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null
}
trap cleanup EXIT INT TERM

echo "=== Nice Value Fairness Experiment ==="
echo "CPU: ${CPU}, Duration: ${DURATION}s"
echo ""

# Expected weights from sched_prio_to_weight[] table:
#   nice  0 -> weight 1024
#   nice  5 -> weight  335
#   nice 10 -> weight  110
# Total weight: 1024 + 335 + 110 = 1469
# Expected shares: 69.7%, 22.8%, 7.5%

echo "Spawning 3 CPU-bound processes..."

# CPU-bound workload: infinite loop with arithmetic
cpu_hog() {
    local x=0
    while true; do
        x=$(( (x + 1) % 1000000 ))
    done
}

# Process A: nice 0
taskset -c "$CPU" nice -n 0 bash -c '
    x=0; while true; do x=$(( (x + 1) % 1000000 )); done
' &
PID_A=$!
PIDS+=($PID_A)
echo "  Process A (nice  0, weight 1024): PID $PID_A"

# Process B: nice 5
taskset -c "$CPU" nice -n 5 bash -c '
    x=0; while true; do x=$(( (x + 1) % 1000000 )); done
' &
PID_B=$!
PIDS+=($PID_B)
echo "  Process B (nice  5, weight  335): PID $PID_B"

# Process C: nice 10
taskset -c "$CPU" nice -n 10 bash -c '
    x=0; while true; do x=$(( (x + 1) % 1000000 )); done
' &
PID_C=$!
PIDS+=($PID_C)
echo "  Process C (nice 10, weight  110): PID $PID_C"

echo ""
echo "Running for ${DURATION}s..."
sleep "$DURATION"

echo ""
echo "Collecting results..."

# Write CSV header
echo "pid,nice,weight,expected_pct,sum_exec_runtime,vruntime,nr_switches,invol_switches" > "$OUTPUT"

# Collect data from /proc/PID/sched
for info in "$PID_A,0,1024,69.7" "$PID_B,5,335,22.8" "$PID_C,10,110,7.5"; do
    pid=$(echo "$info" | cut -d, -f1)
    nice_val=$(echo "$info" | cut -d, -f2)
    weight=$(echo "$info" | cut -d, -f3)
    expected=$(echo "$info" | cut -d, -f4)

    if [[ -f "/proc/$pid/sched" ]]; then
        exec_rt=$(grep "se.sum_exec_runtime" "/proc/$pid/sched" | awk '{print $NF}')
        vruntime=$(grep "se.vruntime" "/proc/$pid/sched" | awk '{print $NF}')
        nr_sw=$(grep "^nr_switches" "/proc/$pid/sched" | awk '{print $NF}')
        invol=$(grep "nr_involuntary_switches" "/proc/$pid/sched" | awk '{print $NF}')
        echo "$pid,$nice_val,$weight,$expected,$exec_rt,$vruntime,$nr_sw,$invol" >> "$OUTPUT"
    else
        echo "$pid,$nice_val,$weight,$expected,N/A,N/A,N/A,N/A" >> "$OUTPUT"
    fi
done

echo ""
echo "Results saved to $OUTPUT"
echo ""
cat "$OUTPUT"
echo ""
echo "Also check: cat /proc/lkp_schedmon  (if module is loaded)"
