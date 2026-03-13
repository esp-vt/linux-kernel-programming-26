#!/bin/bash
# LKP Project 2 - Part 1, Task 1.1
# workload_mix.sh: Spawn a mix of CPU-bound, I/O-bound, and sleeping processes
#
# Usage: sudo ./workload_mix.sh [duration_seconds]
# Default duration: 10 seconds

set -euo pipefail

DURATION="${1:-10}"
PIDS=()

cleanup() {
    echo "Cleaning up..."
    for pid in "${PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null
    echo "All workload processes terminated."
}
trap cleanup EXIT INT TERM

echo "=== LKP Workload Mix ==="
echo "Duration: ${DURATION}s"
echo ""

# CPU-bound: tight loop doing arithmetic
echo "Starting 2 CPU-bound processes..."
for i in 1 2; do
    (
        end=$((SECONDS + DURATION))
        x=0
        while [[ $SECONDS -lt $end ]]; do
            x=$(( (x + 1) % 1000000 ))
        done
    ) &
    PIDS+=($!)
    echo "  CPU-bound PID: ${PIDS[-1]}"
done

# I/O-bound: repeatedly read from /dev/urandom and write to /dev/null
echo "Starting 2 I/O-bound processes..."
for i in 1 2; do
    (
        end=$((SECONDS + DURATION))
        while [[ $SECONDS -lt $end ]]; do
            dd if=/dev/urandom of=/dev/null bs=4096 count=1 2>/dev/null
        done
    ) &
    PIDS+=($!)
    echo "  I/O-bound PID: ${PIDS[-1]}"
done

# Sleep-heavy: mostly sleeping with brief wakeups
echo "Starting 2 sleep-heavy processes..."
for i in 1 2; do
    (
        end=$((SECONDS + DURATION))
        while [[ $SECONDS -lt $end ]]; do
            sleep 0.1
        done
    ) &
    PIDS+=($!)
    echo "  Sleep-heavy PID: ${PIDS[-1]}"
done

echo ""
echo "All processes started. Waiting ${DURATION}s..."
echo "PIDs: ${PIDS[*]}"
echo ""
echo "Run in another terminal:"
echo "  sudo perf sched record -- sleep ${DURATION}"
echo ""

sleep "$DURATION"
echo "Workload complete."
