# LKP Project 2: Linux CPU Scheduling
# Top-level Makefile

.PHONY: all part2 part4 part5 clean help

all: part2 part4 part5

part2:
	@echo "=== Building Part 2: Instrumentation Module ==="
	$(MAKE) -C part2-instrumentation
	@echo "Part 2 build complete."

part4:
	@echo "=== Building Part 4: Pipe Latency Tool ==="
	$(MAKE) -C part4-policies
	@echo "Part 4 build complete."

part5:
	@echo "=== Building Part 5: sched_ext Scheduler ==="
	$(MAKE) -C part5-schedext
	@echo "Part 5 build complete."

clean:
	$(MAKE) -C part2-instrumentation clean
	$(MAKE) -C part4-policies clean
	$(MAKE) -C part5-schedext clean

help:
	@echo "Usage:"
	@echo "  make part2  - Build Part 2 kernel module"
	@echo "  make part4  - Build Part 4 pipe_latency tool"
	@echo "  make part5  - Build Part 5 sched_ext scheduler"
	@echo "  make clean  - Clean all build artifacts"
