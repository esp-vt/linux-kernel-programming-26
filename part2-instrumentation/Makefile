# LKP Project 2 - Part 2: Kernel Module Makefile
obj-m += lkp_schedmon.o

KDIR ?= /lib/modules/$(shell uname -r)/build

all:
	$(MAKE) -C $(KDIR) M=$(PWD) modules

clean:
	$(MAKE) -C $(KDIR) M=$(PWD) clean

load:
	sudo insmod lkp_schedmon.ko
	@echo "Module loaded. Check: cat /proc/lkp_schedmon"

unload:
	sudo rmmod lkp_schedmon
	@echo "Module unloaded."

test: load
	cat /proc/lkp_schedmon
	@echo ""
	@echo "Run some workload, then: cat /proc/lkp_schedmon"

.PHONY: all clean load unload test
