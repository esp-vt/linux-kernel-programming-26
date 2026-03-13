#!/bin/bash
# test_schedmon.sh - Automated test harness for lkp_schedmon module
#
# Usage: sudo bash test_schedmon.sh [1|2|3|4|5|all]
#
# Each stage re-runs all previous stage checks (regression).
# Must be run as root (sudo).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

source helpers.sh

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Must run as root (sudo)"
    exit 1
fi

STAGE="${1:-all}"
PROC_FILE="/proc/lkp_schedmon"

echo "============================================"
echo "  LKP Scheduling Monitor Test Suite"
echo "============================================"
echo ""

# ============================================================
# Stage 1: Foundation
# ============================================================
test_stage1() {
    echo "--- Stage 1: Foundation ---"

    # 1.1 Module compiles (assume .ko exists if we got here)
    if [[ -f "${MODULE_FILE}" ]]; then
        pass "Module file exists"
    else
        fail "Module file not found at ${MODULE_FILE}"
        return
    fi

    # 1.2 Module loads
    load_module
    if check_module_loaded; then
        pass "Module loaded successfully"
    else
        fail "Module failed to load"
        return
    fi

    # 1.3 Check dmesg for load message
    if dmesg | tail -20 | grep -q "scheduling monitor loaded"; then
        pass "dmesg shows load message"
    else
        fail "dmesg missing load message"
    fi

    # 1.4 /proc/lkp_schedmon exists
    if [[ -f "${PROC_FILE}" ]]; then
        pass "/proc/lkp_schedmon exists"
    else
        fail "/proc/lkp_schedmon not found"
        return
    fi

    # 1.5 Header present
    if cat "${PROC_FILE}" | grep -q "=== LKP Scheduling Monitor ==="; then
        pass "Header '=== LKP Scheduling Monitor ===' present"
    else
        fail "Header missing"
    fi

    # 1.6 Required columns
    local header
    header=$(cat "${PROC_FILE}" | head -3)
    local cols_ok=true
    for col in PID COMM SCHED_CNT PRIO POLICY; do
        if ! echo "${header}" | grep -q "${col}"; then
            fail "Column ${col} missing from header"
            cols_ok=false
        fi
    done
    if [[ "${cols_ok}" == "true" ]]; then
        pass "All Stage 1 columns present (PID, COMM, SCHED_CNT, PRIO, POLICY)"
    fi

    # 1.7 After stress, process appears with SCHED_CNT > 0
    local stress_pid
    stress_pid=$(run_cpu_hog 0 0 4)
    sleep 3
    local sched_cnt
    sched_cnt=$(get_field "${stress_pid}" 3)
    if [[ -n "${sched_cnt}" ]] && [[ "${sched_cnt}" -gt 0 ]]; then
        pass "Stress process (PID ${stress_pid}) has SCHED_CNT=${sched_cnt} > 0"
    else
        fail "Stress process not found or SCHED_CNT = 0"
    fi
    kill "${stress_pid}" 2>/dev/null || true
    sleep 1

    # 1.8 Module unloads cleanly
    unload_module
    if ! check_module_loaded; then
        pass "Module unloaded cleanly"
    else
        fail "Module still loaded after rmmod"
    fi

    # Check for oops/panic
    if dmesg | tail -30 | grep -qi "oops\|panic\|bug:"; then
        fail "Kernel oops/panic detected in dmesg"
    else
        pass "No oops/panic in dmesg"
    fi
}

# ============================================================
# Stage 2: Timing and Fairness
# ============================================================
test_stage2() {
    echo ""
    echo "--- Stage 2: Timing and Fairness ---"

    load_module

    # 2.1 CPU_MS and AVG_SLICE_US columns present
    local header
    header=$(cat "${PROC_FILE}" | head -3)
    if echo "${header}" | grep -q "CPU_MS" && echo "${header}" | grep -q "AVG_SLICE_US"; then
        pass "CPU_MS and AVG_SLICE_US columns present"
    else
        fail "CPU_MS and/or AVG_SLICE_US columns missing"
    fi

    # 2.2 WEIGHT column present
    if echo "${header}" | grep -q "WEIGHT"; then
        pass "WEIGHT column present"
    else
        fail "WEIGHT column missing"
    fi

    # 2.3 VR_RATE column present
    if echo "${header}" | grep -q "VR_RATE"; then
        pass "VR_RATE column present"
    else
        fail "VR_RATE column missing"
    fi

    # 2.4 Run two CPU hogs with different nice values on CPU 0
    local pid_nice0 pid_nice10
    pid_nice0=$(run_cpu_hog 0 0 12)
    pid_nice10=$(run_cpu_hog 10 0 12)
    sleep 10

    # 2.5 Check weight values
    local w0 w10
    w0=$(get_field "${pid_nice0}" 6)
    w10=$(get_field "${pid_nice10}" 6)
    if [[ -n "${w0}" ]] && [[ "${w0}" == "1024" ]]; then
        pass "Nice 0 weight = ${w0} (expected 1024)"
    else
        fail "Nice 0 weight = '${w0}' (expected 1024)"
    fi
    if [[ -n "${w10}" ]] && [[ "${w10}" == "110" ]]; then
        pass "Nice 10 weight = ${w10} (expected 110)"
    else
        fail "Nice 10 weight = '${w10}' (expected 110)"
    fi

    # 2.6 CPU_MS ratio within 30% of expected 1024:110
    local cpu0 cpu10
    cpu0=$(get_field "${pid_nice0}" 4)
    cpu10=$(get_field "${pid_nice10}" 4)
    if [[ -n "${cpu0}" ]] && [[ -n "${cpu10}" ]] && [[ "${cpu10}" -gt 0 ]]; then
        local ratio=$((cpu0 * 100 / cpu10))
        local expected_ratio=$((1024 * 100 / 110))   # ~931
        local low=$((expected_ratio * 70 / 100))
        local high=$((expected_ratio * 130 / 100))
        if [[ "${ratio}" -ge "${low}" ]] && [[ "${ratio}" -le "${high}" ]]; then
            pass "CPU_MS ratio ${cpu0}:${cpu10} = ${ratio}% (expected ~${expected_ratio}%, within 30%)"
        else
            fail "CPU_MS ratio ${cpu0}:${cpu10} = ${ratio}% (expected ~${expected_ratio}%, outside 30%)"
        fi
    else
        fail "Could not read CPU_MS for both processes"
    fi

    # 2.7 AVG_SLICE_US is reasonable (100-5000 range)
    local avg_slice
    avg_slice=$(get_field "${pid_nice0}" 5)
    if [[ -n "${avg_slice}" ]] && [[ "${avg_slice}" -ge 100 ]] && [[ "${avg_slice}" -le 5000 ]]; then
        pass "AVG_SLICE_US = ${avg_slice} (in reasonable 100-5000 range)"
    else
        warn "AVG_SLICE_US = '${avg_slice}' (outside expected 100-5000 range)"
    fi

    kill "${pid_nice0}" "${pid_nice10}" 2>/dev/null || true
    sleep 1
    unload_module
}

# ============================================================
# Stage 3: EEVDF Deep Dive
# ============================================================
test_stage3() {
    echo ""
    echo "--- Stage 3: EEVDF Deep Dive ---"

    load_module

    # 3.1 EEVDF Metrics section present
    sleep 2
    if cat "${PROC_FILE}" | grep -q "=== EEVDF Metrics ==="; then
        pass "EEVDF Metrics section present"
    else
        fail "EEVDF Metrics section missing"
    fi

    # 3.2 VOL_SW and INVOL_SW columns present
    if cat "${PROC_FILE}" | grep -q "VOL_SW" && cat "${PROC_FILE}" | grep -q "INVOL_SW"; then
        pass "VOL_SW and INVOL_SW columns present"
    else
        fail "VOL_SW and/or INVOL_SW columns missing"
    fi

    # 3.3 Run CPU hog + sleep loop for classification test
    local cpu_pid io_pid
    cpu_pid=$(run_cpu_hog 0 0 12)
    # Simple sleep loop as I/O-bound process
    taskset -c 0 bash -c "
        end=\$((SECONDS + 12))
        while [[ \$SECONDS -lt \$end ]]; do sleep 0.01; done
    " &
    io_pid=$!
    PIDS_TO_KILL+=("${io_pid}")
    sleep 10

    # 3.4 CPU hog: INVOL_SW >> VOL_SW, TYPE = CPU-bound
    local eevdf_section
    eevdf_section=$(cat "${PROC_FILE}" | sed -n '/=== EEVDF Metrics ===/,/^$/p')
    local cpu_type
    cpu_type=$(echo "${eevdf_section}" | awk -v pid="${cpu_pid}" '$1 == pid { print $NF }')
    if [[ "${cpu_type}" == "CPU-bound" ]]; then
        pass "CPU hog classified as CPU-bound"
    else
        fail "CPU hog classified as '${cpu_type}' (expected CPU-bound)"
    fi

    # 3.5 Sleep loop: VOL_SW >> INVOL_SW, TYPE = I/O-bound
    local io_type
    io_type=$(echo "${eevdf_section}" | awk -v pid="${io_pid}" '$1 == pid { print $NF }')
    if [[ "${io_type}" == "I/O-bound" ]]; then
        pass "Sleep loop classified as I/O-bound"
    else
        warn "Sleep loop classified as '${io_type}' (expected I/O-bound, may be Mixed)"
    fi

    # 3.6 DEADLINE and VLAG columns are non-zero for CPU hog
    if echo "${eevdf_section}" | grep -q "DEADLINE" && echo "${eevdf_section}" | grep -q "VLAG"; then
        pass "DEADLINE and VLAG columns present"
    else
        fail "DEADLINE and/or VLAG columns missing"
    fi

    # 3.7 Check VOL_SW + INVOL_SW ~ SCHED_CNT
    local main_section vol invol sched_cnt
    main_section=$(cat "${PROC_FILE}" | sed -n '/=== LKP Scheduling Monitor ===/,/^$/p')
    sched_cnt=$(echo "${main_section}" | awk -v pid="${cpu_pid}" '$1 == pid { print $3 }')
    vol=$(echo "${eevdf_section}" | awk -v pid="${cpu_pid}" '$1 == pid { print $5 }')
    invol=$(echo "${eevdf_section}" | awk -v pid="${cpu_pid}" '$1 == pid { print $6 }')
    if [[ -n "${sched_cnt}" ]] && [[ -n "${vol}" ]] && [[ -n "${invol}" ]]; then
        local sum=$((vol + invol))
        local diff
        if [[ "${sched_cnt}" -gt "${sum}" ]]; then
            diff=$((sched_cnt - sum))
        else
            diff=$((sum - sched_cnt))
        fi
        local threshold=$((sched_cnt / 10))
        if [[ "${diff}" -le "${threshold}" ]]; then
            pass "VOL_SW(${vol}) + INVOL_SW(${invol}) = ${sum} ~ SCHED_CNT(${sched_cnt})"
        else
            warn "VOL_SW + INVOL_SW = ${sum}, SCHED_CNT = ${sched_cnt} (diff > 10%)"
        fi
    else
        warn "Could not verify VOL_SW + INVOL_SW ~ SCHED_CNT"
    fi

    kill "${cpu_pid}" "${io_pid}" 2>/dev/null || true
    sleep 1
    unload_module
}

# ============================================================
# Stage 4: Multi-CPU Intelligence
# ============================================================
test_stage4() {
    echo ""
    echo "--- Stage 4: Multi-CPU Intelligence ---"

    load_module

    sleep 2

    # 4.1 Per-CPU Summary section present
    if cat "${PROC_FILE}" | grep -q "=== Per-CPU Summary ==="; then
        pass "Per-CPU Summary section present"
    else
        fail "Per-CPU Summary section missing"
    fi

    # 4.2 Shows online CPUs
    local ncpus
    ncpus=$(nproc)
    if cat "${PROC_FILE}" | grep -A "${ncpus}" "=== Per-CPU Summary ===" | grep -q "CONTEXT_SWITCHES"; then
        pass "CONTEXT_SWITCHES column in Per-CPU Summary"
    else
        fail "CONTEXT_SWITCHES column missing"
    fi

    # 4.3 Top Migrating Tasks section
    if cat "${PROC_FILE}" | grep -q "=== Top Migrating Tasks ==="; then
        pass "Top Migrating Tasks section present"
    else
        fail "Top Migrating Tasks section missing"
    fi

    # 4.4 UTIL_AVG column
    if cat "${PROC_FILE}" | grep -q "UTIL_AVG"; then
        pass "UTIL_AVG column present"
    else
        fail "UTIL_AVG column missing"
    fi

    # 4.5 Pinned stress has 0 migrations
    local pinned_pid
    pinned_pid=$(run_cpu_hog 0 0 8)
    sleep 6

    local mig_section mig_count
    mig_section=$(cat "${PROC_FILE}" | sed -n '/=== Top Migrating Tasks ===/,/^$/p')
    mig_count=$(echo "${mig_section}" | awk -v pid="${pinned_pid}" '$1 == pid { print $3 }')
    if [[ -z "${mig_count}" ]] || [[ "${mig_count}" == "0" ]]; then
        pass "Pinned process (PID ${pinned_pid}) has 0 migrations"
    else
        fail "Pinned process has ${mig_count} migrations (expected 0)"
    fi

    # 4.6 Unpinned stress has migrations > 0
    local unpinned_pid
    bash -c "end=\$((SECONDS + 8)); while [[ \$SECONDS -lt \$end ]]; do :; done" &
    unpinned_pid=$!
    PIDS_TO_KILL+=("${unpinned_pid}")
    sleep 6

    mig_section=$(cat "${PROC_FILE}" | sed -n '/=== Top Migrating Tasks ===/,/^$/p')
    # Check if any process has migrations > 0
    local any_migrations
    any_migrations=$(echo "${mig_section}" | awk 'NR > 2 && $3 > 0 { print $3 }' | head -1)
    if [[ -n "${any_migrations}" ]]; then
        pass "At least one process has migrations > 0"
    else
        warn "No processes with migrations > 0 (may happen on single-CPU VM)"
    fi

    kill "${pinned_pid}" "${unpinned_pid}" 2>/dev/null || true
    sleep 1
    unload_module
}

# ============================================================
# Stage 5: Interactive Control
# ============================================================
test_stage5() {
    echo ""
    echo "--- Stage 5: Interactive Control ---"

    # 5.1 Load with max_display=5
    load_module "max_display=5"

    local cpu_pid
    cpu_pid=$(run_cpu_hog 0 0 6)
    sleep 4

    local line_count
    line_count=$(cat "${PROC_FILE}" | sed -n '/=== LKP Scheduling Monitor ===/,/^$/p' | \
                 grep -cE '^[0-9]')
    if [[ "${line_count}" -le 5 ]]; then
        pass "max_display=5 limits output to ${line_count} entries"
    else
        fail "max_display=5 but got ${line_count} entries"
    fi

    kill "${cpu_pid}" 2>/dev/null || true
    sleep 1
    unload_module

    # 5.2 Test reset command
    load_module
    cpu_pid=$(run_cpu_hog 0 0 6)
    sleep 3

    echo reset > "${PROC_FILE}"
    sleep 1

    local sched_cnt_after
    sched_cnt_after=$(cat "${PROC_FILE}" | awk 'NR > 2 && $1 ~ /^[0-9]/ { sum += $3 } END { print sum+0 }')
    # After reset, new counts should be small (accumulated in ~1 second)
    if [[ -z "${sched_cnt_after}" ]] || [[ "${sched_cnt_after}" -lt 500 ]]; then
        pass "Reset cleared counters (total SCHED_CNT after reset = ${sched_cnt_after:-0})"
    else
        fail "Reset may not have worked (total SCHED_CNT = ${sched_cnt_after})"
    fi

    kill "${cpu_pid}" 2>/dev/null || true
    sleep 1

    # 5.3 Test filter command
    cpu_pid=$(run_cpu_hog 0 0 6)
    sleep 1
    echo "filter ${cpu_pid}" > "${PROC_FILE}"
    sleep 3

    local filtered_pids
    filtered_pids=$(cat "${PROC_FILE}" | sed -n '/=== LKP Scheduling Monitor ===/,/=== /p' | \
                    awk '$1 ~ /^[0-9]/ { print $1 }')
    local only_target=true
    while IFS= read -r line; do
        if [[ -n "${line}" ]] && [[ "${line}" != "${cpu_pid}" ]]; then
            only_target=false
            break
        fi
    done <<< "${filtered_pids}"

    if [[ "${only_target}" == "true" ]] && [[ -n "${filtered_pids}" ]]; then
        pass "Filter shows only PID ${cpu_pid}"
    else
        warn "Filter may not be working (saw PIDs: ${filtered_pids})"
    fi

    # 5.4 Test filter all
    echo "filter all" > "${PROC_FILE}"
    sleep 2

    local all_count
    all_count=$(cat "${PROC_FILE}" | sed -n '/=== LKP Scheduling Monitor ===/,/^$/p' | \
                grep -cE '^[0-9]')
    if [[ "${all_count}" -gt 1 ]]; then
        pass "Filter all restored tracking (${all_count} tasks visible)"
    else
        fail "Filter all may not be working (only ${all_count} tasks)"
    fi

    kill "${cpu_pid}" 2>/dev/null || true
    sleep 1

    # 5.5 Module loads/unloads cleanly
    unload_module
    if ! check_module_loaded; then
        pass "Module unloaded cleanly after all operations"
    else
        fail "Module still loaded"
    fi
}

# ============================================================
# Main: run requested stages
# ============================================================

case "${STAGE}" in
    1)
        test_stage1
        ;;
    2)
        test_stage1
        test_stage2
        ;;
    3)
        test_stage1
        test_stage2
        test_stage3
        ;;
    4)
        test_stage1
        test_stage2
        test_stage3
        test_stage4
        ;;
    5|all)
        test_stage1
        test_stage2
        test_stage3
        test_stage4
        test_stage5
        ;;
    *)
        echo "Usage: sudo bash test_schedmon.sh [1|2|3|4|5|all]"
        exit 1
        ;;
esac

summary
