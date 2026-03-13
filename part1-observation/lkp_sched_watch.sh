#!/bin/bash
# LKP Project 2 - Part 1, Task 1.2
# lkp_sched_watch.sh: Track vruntime evolution for processes with different nice values

set -euo pipefail

CPU="${1:-0}"
DURATION="${2:-10}"
OUTPUT="vruntime-data.csv"
PIDS=()

cleanup() {
    echo "Cleaning up processes..."
    for pid in "${PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null
}
trap cleanup EXIT INT TERM

# Helper: extract a field from /proc/PID/sched
get_sched_field() {
    local pid="$1"
    local field="$2"
    # /proc/PID/sched 파일에서 필드명을 찾아 마지막 열(값)을 추출합니다.
    grep "$field" "/proc/$pid/sched" | awk '{print $NF}'
}

echo "=== LKP vruntime Watcher ==="
echo "CPU: ${CPU}, Duration: ${DURATION}s"

# 1. CPU-bound 프로세스 생성 (sha1sum /dev/zero 는 CPU를 100% 점유하는 작업입니다)
echo "Spawning CPU-bound processes..."

# Process A: nice 0, pinned to $CPU
taskset -c "$CPU" nice -n 0 sha1sum /dev/zero > /dev/null &
PID_A=$!
PIDS+=("$PID_A")

# Process B: nice 10, pinned to $CPU
taskset -c "$CPU" nice -n 10 sha1sum /dev/zero > /dev/null &
PID_B=$!
PIDS+=("$PID_B")

echo "Spawned PID_A=$PID_A (nice 0), PID_B=$PID_B (nice 10)"

# CSV 헤더 작성
echo "time,pid,nice,vruntime,exec_runtime,vol_switches,invol_switches" > "$OUTPUT"

# 2. 데이터 수집 루프 (1초 간격으로 DURATION만큼 실행)
echo "Collecting data..."
for t in $(seq 0 $((DURATION - 1))); do
    # Process A (nice 0) 데이터 수집
    vruntime_a=$(get_sched_field "$PID_A" "se.vruntime")
    exec_rt_a=$(get_sched_field "$PID_A" "se.sum_exec_runtime")
    vol_a=$(get_sched_field "$PID_A" "nr_voluntary_switches")
    invol_a=$(get_sched_field "$PID_A" "nr_involuntary_switches")
    echo "$t,$PID_A,0,$vruntime_a,$exec_rt_a,$vol_a,$invol_a" >> "$OUTPUT"

    # Process B (nice 10) 데이터 수집
    vruntime_b=$(get_sched_field "$PID_B" "se.vruntime")
    exec_rt_b=$(get_sched_field "$PID_B" "se.sum_exec_runtime")
    vol_b=$(get_sched_field "$PID_B" "nr_voluntary_switches")
    invol_b=$(get_sched_field "$PID_B" "nr_involuntary_switches")
    echo "$t,$PID_B,10,$vruntime_b,$exec_rt_b,$vol_b,$invol_b" >> "$OUTPUT"

    sleep 1
done

echo ""
echo "Data collection finished. Data saved to $OUTPUT"
