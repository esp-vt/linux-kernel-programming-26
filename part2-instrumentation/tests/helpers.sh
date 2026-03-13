#!/bin/bash
# helpers.sh - Shared test utilities for lkp_schedmon test suite
#
# Source this from test_schedmon.sh: source helpers.sh

set -euo pipefail

# ============================================================
# Color output
# ============================================================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

PASS_COUNT=0
FAIL_COUNT=0

pass() {
    echo -e "  ${GREEN}PASS${NC}: $1"
    PASS_COUNT=$((PASS_COUNT + 1))
}

fail() {
    echo -e "  ${RED}FAIL${NC}: $1"
    FAIL_COUNT=$((FAIL_COUNT + 1))
}

warn() {
    echo -e "  ${YELLOW}WARN${NC}: $1"
}

summary() {
    echo ""
    echo "=============================="
    echo -e "  ${GREEN}PASS${NC}: ${PASS_COUNT}  ${RED}FAIL${NC}: ${FAIL_COUNT}"
    echo "=============================="
    if [[ "${FAIL_COUNT}" -gt 0 ]]; then
        exit 1
    fi
}

# ============================================================
# Module helpers
# ============================================================
MODULE_NAME="lkp_schedmon"
MODULE_FILE="../lkp_schedmon.ko"
PROC_FILE="/proc/lkp_schedmon"

load_module() {
    local extra_args="${1:-}"
    if lsmod | grep -q "${MODULE_NAME}"; then
        rmmod "${MODULE_NAME}" 2>/dev/null || true
        sleep 0.5
    fi
    insmod "${MODULE_FILE}" ${extra_args}
    sleep 1
}

unload_module() {
    if lsmod | grep -q "${MODULE_NAME}"; then
        rmmod "${MODULE_NAME}" 2>/dev/null || true
        sleep 0.5
    fi
}

check_module_loaded() {
    if lsmod | grep -q "${MODULE_NAME}"; then
        return 0
    fi
    return 1
}

# ============================================================
# Workload generators
# ============================================================
PIDS_TO_KILL=()

cleanup() {
    for p in "${PIDS_TO_KILL[@]}"; do
        kill "${p}" 2>/dev/null || true
    done
    PIDS_TO_KILL=()
    unload_module
}

trap cleanup EXIT INT TERM

# Run a CPU-bound process pinned to a specific CPU with a given nice value
run_cpu_hog() {
    local nice_val="${1}"
    local cpu="${2}"
    local duration="${3}"
    nice -n "${nice_val}" taskset -c "${cpu}" \
        bash -c "end=\$((SECONDS + ${duration})); while [[ \$SECONDS -lt \$end ]]; do :; done" &
    PIDS_TO_KILL+=($!)
    echo $!
}

# Run an I/O-bound (sleep-loop) process pinned to a specific CPU
run_io_bound() {
    local cpu="${1}"
    local duration="${2}"
    taskset -c "${cpu}" bash -c "
        end=\$((SECONDS + ${duration}))
        while [[ \$SECONDS -lt \$end ]]; do
            sleep 0.01
            busy_end=\$((SECONDS * 1000000000 + 1000000))
            while true; do :; done &
            busypid=\$!
            sleep 0.001
            kill \$busypid 2>/dev/null || true
        done
    " &
    PIDS_TO_KILL+=($!)
    echo $!
}

# Check if a column exists in /proc output
check_column() {
    local column_name="${1}"
    if cat "${PROC_FILE}" | head -5 | grep -q "${column_name}"; then
        return 0
    fi
    return 1
}

# Get a field value for a specific PID from /proc output
get_field() {
    local pid="${1}"
    local field_num="${2}"
    cat "${PROC_FILE}" | awk -v pid="${pid}" '$1 == pid { print $'${field_num}' }' | head -1
}
