# LKP Project 2 - Part 5: sched_ext BPF Scheduler Build
#
# IMPORTANT: This scheduler should be built from the kernel source tree.
#
# Setup:
#   1. Copy lkp_sched_wrr.bpf.c and lkp_sched_wrr.c to:
#      /path/to/linux-6.18/tools/sched_ext/
#
#   2. Edit the Makefile in tools/sched_ext/ and add lkp_sched_wrr
#      to the c-sched-targets line:
#
#      c-sched-targets = scx_simple scx_qmap scx_central scx_flatcg lkp_sched_wrr
#
#   3. Build from tools/sched_ext/:
#      cd /path/to/linux-6.18/tools/sched_ext
#      make lkp_sched_wrr
#
#   4. The binary will be at build/bin/lkp_sched_wrr
#
# Prerequisites (already installed on the VM):
#   apt install clang llvm libbpf-dev libelf-dev
#
# Usage:
#   sudo ./build/bin/lkp_sched_wrr    # Load the scheduler
#   cat /sys/kernel/sched_ext/root/ops  # Verify: should show "lkp_wrr"
#   Press Ctrl+C to stop and see statistics

.PHONY: help

help:
	@echo "This scheduler must be built from the kernel source tree."
	@echo ""
	@echo "Steps:"
	@echo "  1. Copy lkp_sched_wrr.bpf.c and lkp_sched_wrr.c to"
	@echo "     your kernel source at tools/sched_ext/"
	@echo ""
	@echo "  2. Edit tools/sched_ext/Makefile:"
	@echo "     Add lkp_sched_wrr to the c-sched-targets line"
	@echo ""
	@echo "  3. Build:"
	@echo "     cd /path/to/linux/tools/sched_ext"
	@echo "     make lkp_sched_wrr"
	@echo ""
	@echo "  4. Run:"
	@echo "     sudo ./build/bin/lkp_sched_wrr"
