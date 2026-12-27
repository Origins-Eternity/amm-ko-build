# 5.15.194-android13-8-gd1cdcc28f0f7 (HONOR MAG-AN00) port
# KDIR must point to an android13-5.15 kernel tree whose headers/BTF match the device.
KDIR ?= /path/to/android13-5.15/common
STRIP ?= llvm-strip
KBUILD_FLAGS := ARCH=arm64 LLVM=1 LLVM_IAS=1 KBUILD_MODPOST_WARN=1 CONFIG_DEBUG_INFO_BTF_MODULES=

obj-m := LinYuKernel.o

LinYuKernel-objs := entry.o \
                 kallsyms.o \
                 pte_window.o \
                 memory.o \
                 process.o \
                 hide.o \
                 hide_vfs.o \
                 touch.o \
                 inline_hook.o \
                 hwbp.o \
                 remote_call.o \
                 syscall_trace.o \
                 gyro.o \
                 safe_signal.o \
                 arraylist.o

ccflags-y := -Wno-declaration-after-statement
ifeq ($(LINYU_SELF_HIDE),1)
ccflags-y += -DLINYU_ENABLE_SELF_HIDE
endif

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) $(KBUILD_FLAGS) modules
	@if [ -f $(CURDIR)/LinYuKernel.ko ]; then \
		mkdir -p $(CURDIR)/../out; \
		cp -f $(CURDIR)/LinYuKernel.ko $(CURDIR)/../out/LinYuKernel.debug.ko; \
		cp -f $(CURDIR)/LinYuKernel.ko $(CURDIR)/../out/LinYuKernel.ko; \
		$(STRIP) --strip-debug $(CURDIR)/../out/LinYuKernel.ko; \
	fi

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) $(KBUILD_FLAGS) clean
	rm -f *.ko *.o *.mod *.mod.c .*.cmd modules.order Module.symvers
	rm -f ../out/LinYuKernel.ko ../out/LinYuKernel.debug.ko ../out/LinYuKernel.release.test.ko

.PHONY: all clean
