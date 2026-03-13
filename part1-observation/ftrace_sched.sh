#!/bin/bash
# LKP Project 2 - Part 1, Task 1.3
# ftrace_sched.sh: Enable scheduling tracepoints and capture trace data
#
# Usage: sudo ./ftrace_sched.sh [duration] [output_file]
# Default: 5 seconds, ftrace-output.txt
#
# Must be run as root.

set -euo pipefail

DURATION="${1:-5}"
OUTPUT="${2:-ftrace-output.txt}"
TRACEFS="/sys/kernel/tracing"

if [[ $EUID -ne 0 ]]; then
    echo "Error: This script must be run as root."
    echo "Usage: sudo $0 [duration] [output_file]"
    exit 1
fi

if [[ ! -d "$TRACEFS" ]]; then
    # Try debugfs mount point
    TRACEFS="/sys/kernel/debug/tracing"
    if [[ ! -d "$TRACEFS" ]]; then
        echo "Error: tracefs not found. Is ftrace enabled in your kernel?"
        exit 1
    fi
fi

cleanup() {
    echo "Disabling tracing..."
    echo 0 > "$TRACEFS/tracing_on"
    echo > "$TRACEFS/set_event"
    echo "Tracing stopped."
}
trap cleanup EXIT INT TERM

echo "=== LKP ftrace Scheduling Tracer ==="
echo "Duration: ${DURATION}s"
echo "Output: ${OUTPUT}"
echo ""

# Reset tracing state
echo 0 > "$TRACEFS/tracing_on"
echo > "$TRACEFS/trace"
echo > "$TRACEFS/set_event"

# Enable scheduling tracepoints
echo "sched:sched_switch" > "$TRACEFS/set_event"
echo "sched:sched_wakeup" >> "$TRACEFS/set_event"

echo "Enabled tracepoints:"
cat "$TRACEFS/set_event"
echo ""

# Start tracing
echo 1 > "$TRACEFS/tracing_on"
echo "Tracing started. Capturing for ${DURATION}s..."

# Run a workload in the background (make -j2 on 1 CPU)
# You should run your own workload alongside this script.
# Example: taskset -c 0 make -j2 &
sleep "$DURATION"

# Stop and save
echo 0 > "$TRACEFS/tracing_on"
cat "$TRACEFS/trace" > "$OUTPUT"

LINES=$(wc -l < "$OUTPUT")
echo ""
echo "Captured ${LINES} lines of trace data."
echo "Saved to ${OUTPUT}"
echo ""
echo "Next steps:"
echo "  1. Open $OUTPUT in a text editor"
echo "  2. Find a preemption event (prev_state=R)"
echo "  3. Find a voluntary switch (prev_state=S or D)"
echo "  4. Find a wakeup event (sched_wakeup)"
echo "  5. Document your findings in sched-analysis.md"
