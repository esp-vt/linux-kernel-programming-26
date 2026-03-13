#!/bin/bash
# LKP Project 2 - Part 3, Task 3.2
# run_sleeper.sh: EEVDF Sleeper Fairness experiment
#
# Spawns a CPU-bound hog and an I/O-bound sleeper on the same CPU,
# samples /proc/[pid]/sched every 2 seconds for 20 seconds.
#
# Usage: sudo ./run_sleeper.sh [cpu]

set -euo pipefail

CPU="${1:-0}"
DURATION=20
INTERVAL=2
OUTPUT="sleeper-results.csv"

PIDS=()
cleanup() {
    for pid in "${PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null
}
trap cleanup EXIT INT TERM

echo "=== EEVDF Sleeper Fairness Experiment ==="
echo "CPU: ${CPU}, Duration: ${DURATION}s, Sample interval: ${INTERVAL}s"
echo ""

# CPU-bound hog (nice 0)
taskset -c "$CPU" yes > /dev/null &
PID_HOG=$!
PIDS+=($PID_HOG)
echo "  CPU hog  (nice 0): PID $PID_HOG"

# I/O-bound sleeper: sleep 10ms, spin 1ms, repeat (nice 0)
taskset -c "$CPU" bash -c '
    while true; do
        sleep 0.01
        end=$(( $(date +%s%N) + 1000000 ))
        while [[ $(date +%s%N) -lt $end ]]; do :; done
    done
' &
PID_SLEEPER=$!
PIDS+=($PID_SLEEPER)
echo "  Sleeper  (nice 0): PID $PID_SLEEPER"

echo ""
echo "pid,role,sample,vruntime,sum_exec_runtime_ms,nr_invol_switches" > "$OUTPUT"

get_sched_field() {
    local pid="$1"
    local field="$2"
    grep -E "^${field}" "/proc/${pid}/sched" 2>/dev/null | awk '{print $NF}' | head -1
}

echo "Sampling every ${INTERVAL}s for ${DURATION}s..."
sample=0
elapsed=0
while [[ $elapsed -lt $DURATION ]]; do
    sleep "$INTERVAL"
    elapsed=$(( elapsed + INTERVAL ))
    sample=$(( sample + 1 ))

    for entry in "$PID_HOG,hog" "$PID_SLEEPER,sleeper"; do
        pid=$(echo "$entry" | cut -d, -f1)
        role=$(echo "$entry" | cut -d, -f2)
        if [[ -f "/proc/$pid/sched" ]]; then
            vrt=$(get_sched_field "$pid" "se\.vruntime")
            exec_rt=$(get_sched_field "$pid" "se\.sum_exec_runtime")
            invol=$(get_sched_field "$pid" "nr_involuntary_switches")
            # Convert sum_exec_runtime from ms (it's already in ms in /proc/sched)
            echo "$pid,$role,$sample,$vrt,$exec_rt,$invol" >> "$OUTPUT"
        fi
    done
done

echo ""
echo "Results saved to $OUTPUT"
echo ""
cat "$OUTPUT"
