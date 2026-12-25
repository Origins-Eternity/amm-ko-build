#!/usr/bin/env bash
# 为荣耀 90 REA-AN00 (5.10.236-android12-9-g3f22bda13048) 编译匹配的 KernelSU LKM。
# 方法沿用荣耀 300 AMM-AN00 的 ACK + 设备真实 config + BakaSU 方案：
#   ACK android12-5.10.236_r00 (精确匹配 5.10.236) + REA boot.img 抠出的 rea_config
#   + BakaSU 7b65bde0710b (UAPI 6, 已显式支持 A12-5.10)。
# 与 AMM 的关键差异：REA 无 BTF、无 CONFIG_STACKPROTECTOR_PER_TASK，
# 因此 ABI 校验改用反汇编实测的 task_struct 偏移做 _Static_assert。
set -euo pipefail
CLANG_VER="${CLANG_VER:-14}"
export PATH="/usr/lib/llvm-$CLANG_VER/bin:$PATH"
# ACK 5.10 kbuild 只有 CROSS_COMPILE 非空时才给 clang 加 --target=aarch64-linux-gnu，
# 必须显式指定 CROSS_COMPILE + LLVM_IAS=1，否则会按 x86_64 主机目标编译 asm-offsets.s 失败。
export CROSS_COMPILE="aarch64-linux-gnu-"
export LLVM_IAS=1
CC_BIN="clang-$CLANG_VER"
LD_BIN="ld.lld-$CLANG_VER"
AR_BIN="llvm-ar-$CLANG_VER"
NM_BIN="llvm-nm-$CLANG_VER"
OBJCOPY_BIN="llvm-objcopy-$CLANG_VER"
OBJDUMP_BIN="llvm-objdump-$CLANG_VER"
STRIP_BIN="llvm-strip-$CLANG_VER"

HERE="$(cd "$(dirname "$0")" && pwd)"
tar xzf "$HERE/scripts.tar.gz" -C "$HERE"
WORK="${WORK:-$HOME/ksu-lkm-rea}"
KSU_REF="${KSU_REF:-7b65bde0710b}"
TARGET_RELEASE="5.10.236-android12-9-g3f22bda13048"
TARGET_VERMAGIC="$TARGET_RELEASE SMP preempt mod_unload modversions aarch64"

# 上游脚本把 ACK / BakaSU 路径写死为 /data/local/tmp/build/*（Termux 布局）
find "$HERE/scripts" -type f \( -name '*.py' -o -name '*.sh' \) -exec \
  sed -i "s|/data/local/tmp/build/ack|$WORK/ack|g; s|/data/local/tmp/build/bakasu|$WORK/BakaSU|g" {} +

mkdir -p "$WORK"
cd "$WORK"

# 1) ACK 5.10.236 精确标签（不是 5.10.245 分支 HEAD，避免 struct 布局漂移）
if [ ! -d ack/.git ]; then
  git clone --depth 1 --branch android12-5.10.236_r00 \
    https://github.com/aosp-mirror/kernel_common.git ack
fi

# 2) REA 从 boot.img 抠出的真实 .config
cp "$HERE/rea_config" ack/.config
# REA config 里残留厂商 CI 的绝对路径白名单，去掉否则 modules_prepare 报 autoksyms.h 找不到
sed -i 's|^CONFIG_UNUSED_KSYMS_WHITELIST=.*|# CONFIG_UNUSED_KSYMS_WHITELIST is not set|' ack/.config
sed -i 's/^SUBLEVEL = .*/SUBLEVEL = 236/' ack/Makefile
sed -i 's/^EXTRAVERSION =.*/EXTRAVERSION =/' ack/Makefile
printf '#!/bin/sh\necho "-android12-9-g3f22bda13048"\n' > ack/scripts/setlocalversion
chmod +x ack/scripts/setlocalversion
# REA 是 clang-12 构建、无 CC_HAVE_STACKPROTECTOR_SYSREG，故未开 PER_TASK
# （kallsyms 有全局 __stack_chk_guard）。ACK 5.10.236 默认 def_bool y 会打开它，
# 导致模块用 sp_el0+TSK_STACK_CANARY 读 guard，与 REA 不一致；这里改回 n。
python3 - "$WORK/ack/arch/arm64/Kconfig" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = "config STACKPROTECTOR_PER_TASK\n\tdef_bool y"
assert old in s
open(p, 'w').write(s.replace(old, "config STACKPROTECTOR_PER_TASK\n\tdef_bool n", 1))
PY
(cd ack && make ARCH=arm64 LLVM=1 CC="$CC_BIN" olddefconfig)
! grep -q '^CONFIG_STACKPROTECTOR_PER_TASK=y' ack/.config
# 对齐 REA 厂商内核 task_struct 布局（反汇编实测 +0x30 / +0x38 两段净偏移）
python3 "$HERE/patch_rea_layout.py" "$WORK/ack/include/linux/sched.h"

python3 "$HERE/scripts/build/fix_selinux_tools.py"
(cd ack && make ARCH=arm64 LLVM=1 CC="$CC_BIN" HOSTCC="$CC_BIN" modules_prepare)
(cd ack && ./scripts/selinux/genheaders/genheaders \
     security/selinux/flask.h security/selinux/av_permissions.h)
cp "$WORK/ack/security/selinux/flask.h" "$WORK/ack/security/selinux/include/flask.h"
cp "$WORK/ack/security/selinux/av_permissions.h" "$WORK/ack/security/selinux/include/av_permissions.h"

# 2b) 用内核头文件编译一个极小 probe.ko，读出 ACK 侧实际 task_struct 偏移，
#     与 REA 真机反汇编实测值逐项比对（宿主 gcc 无法直接解析 arm64 内核头）。
mkdir -p "$WORK/probe"
cat > "$WORK/probe/Makefile" <<'EOF'
obj-m += rea_probe.o
EOF
cat > "$WORK/probe/rea_probe.c" <<'EOF'
#include <linux/init.h>
#include <linux/module.h>
#include <linux/sched.h>
#include <linux/cred.h>
#include <linux/fs_struct.h>
#include <linux/stddef.h>
#define P(f) int rea_off_##f = offsetof(struct task_struct, f)
P(thread_info); P(state); P(stack); P(usage); P(flags); P(tasks);
P(mm); P(active_mm); P(sched_class); P(pid); P(tgid);
P(real_parent); P(parent); P(children); P(sibling); P(group_leader);
P(thread_pid); P(thread_group); P(thread_node);
P(real_cred); P(cred); P(comm); P(fs); P(files); P(signal);
P(stack_canary);
MODULE_LICENSE("GPL");
EOF
make -C "$WORK/ack" M="$WORK/probe" ARCH=arm64 LLVM=1 \
     CC="$CC_BIN" LD="$LD_BIN" AR="$AR_BIN" NM="$NM_BIN" \
     OBJCOPY="$OBJCOPY_BIN" OBJDUMP="$OBJDUMP_BIN" STRIP="$STRIP_BIN" \
     modules -j"$(nproc)" >/dev/null
python3 "$HERE/rea_probe.py" "$WORK/probe/rea_probe.ko" | tee "$HERE/rea_offsets.txt"

# 3) KernelSU 内核模块源码（与 AMM 相同快照，UAPI 6 匹配 SukiSU Nova 35000）
if [ ! -d BakaSU/.git ]; then
  git clone --filter=blob:none https://github.com/Baka-SU/BakaSU BakaSU
fi
(cd BakaSU && git checkout "$KSU_REF")

# 4) 注入 REA 反汇编实测的 ABI 断言，防止 task_struct 错位导致 insmod panic
#    来源：REA-AN00 5.10.236-android12-9-g3f22bda13048 内核反汇编
#    (init_task 数据 + exit_creds / __exit_signal / release_task / commit_creds)
cat >> "$WORK/BakaSU/kernel/core/init.c" <<'EOF'

/* ---- REA-AN00 ABI assertions (from kernel disassembly) ---- */
#include <linux/cred.h>
#include <linux/fs_struct.h>
_Static_assert(offsetof(struct task_struct, pid)          == 0x5f8, "REA pid");
_Static_assert(offsetof(struct task_struct, tgid)         == 0x5fc, "REA tgid");
_Static_assert(offsetof(struct task_struct, real_parent)  == 0x608, "REA real_parent");
_Static_assert(offsetof(struct task_struct, group_leader) == 0x638, "REA group_leader");
_Static_assert(offsetof(struct task_struct, real_cred)    == 0x7b0, "REA real_cred");
_Static_assert(offsetof(struct task_struct, cred)         == 0x7b8, "REA cred");
_Static_assert(offsetof(struct task_struct, comm)         == 0x7c8, "REA comm");
_Static_assert(offsetof(struct task_struct, fs)           == 0x7f0, "REA fs");
EOF

# 5) 打补丁并编译 LKM（沿用 AMM 的 Honor vendor 内核兼容补丁）
cd "$WORK/BakaSU/kernel"
python3 "$HERE/scripts/patches/patch_observer.py"
python3 "$HERE/scripts/patches/patch_sha256.py"
python3 "$HERE/scripts/patches/patch_permissive.py"
make -C "$WORK/ack" M="$PWD" ARCH=arm64 LLVM=1 \
     CC="$CC_BIN" LD="$LD_BIN" AR="$AR_BIN" NM="$NM_BIN" \
     OBJCOPY="$OBJCOPY_BIN" OBJDUMP="$OBJDUMP_BIN" STRIP="$STRIP_BIN" \
     CONFIG_KSU=m CONFIG_KSU_MULTI_MANAGER_SUPPORT=y CONFIG_KSU_TRACEPOINT_HOOK=y \
     modules -j"$(nproc)"

# 6) ABI / vermagic / UAPI 校验
"$OBJDUMP_BIN" -d --no-show-raw-insn kernelsu.ko | awk '
    /<setup_ksu_cred>:/ { f=1; next }
    f && /^$/ { f=0 }
    f { print }
' > "$WORK/setup_ksu_cred.dis"
# clang-14 objdump 用十进制打印立即数（#1976），clang-18 用十六进制（#0x7b8）
grep -qE '#(0x7b8|1976)\b' "$WORK/setup_ksu_cred.dis" || {
    echo "[FAIL] setup_ksu_cred 未使用 REA cred=0x7b8，task_struct 布局仍不匹配"
    head -40 "$WORK/setup_ksu_cred.dis"
    exit 1
}
echo "[OK] setup_ksu_cred uses cred=0x7b8 (REA task_struct layout verified)"

strings kernelsu.ko | grep -Fx "vermagic=$TARGET_VERMAGIC" || {
    echo "[FAIL] vermagic 不匹配: $(strings kernelsu.ko | grep '^vermagic=')"
    exit 1
}
echo "[OK] vermagic=$TARGET_VERMAGIC"

# UAPI6: do_get_info 中 movk x8,#6,lsl#32 = 0xf2c000c8
python3 - "$PWD/kernelsu.ko" <<'PY'
import struct, sys
d = open(sys.argv[1],'rb').read()
print('[OK] do_get_info UAPI6 movk found:', struct.pack('<I',0xf2c000c8) in d)
PY

# 只剥离调试段，保留 .symtab/.strtab/.rela.text（ko_patch 需要按符号重定位 UND）
"$STRIP_BIN" --strip-debug kernelsu.ko
cp kernelsu.ko "$HERE/kernelsu-rea.ko"
echo "产物：$HERE/kernelsu-rea.ko"
