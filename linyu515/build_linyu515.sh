#!/usr/bin/env bash
# 为 HONOR MAG-AN00 (5.15.194-android13-8-gd1cdcc28f0f7) 编译 LinYuKernel 5.15 移植模块。
# 配方沿用 amm_ko_build/build_amm.sh 的 ACK android13-5.15-lts + clang-18 流程，
# 并按 Magic5 gd1cdcc KABI 布局对齐（tasks=0x480 / mm=0x4d0 / cred=0x750 / stack_canary=0x590）。
# 用法：在 ubuntu-24.04 或 Linux x86_64 上执行 bash build_linyu515.sh
set -euo pipefail
export PATH="/usr/lib/llvm-18/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
tar xzf "$HERE/scripts.tar.gz" -C "$HERE"
WORK="${WORK:-$HOME/linyu-lkm-mag515}"

# 上游脚本把 ACK 路径写死为 /data/local/tmp/build/ack（Termux 布局），统一替换为 $WORK/ack
find "$HERE/scripts" -type f \( -name '*.py' -o -name '*.sh' \) -exec \
  sed -i "s|/data/local/tmp/build/ack|$WORK/ack|g" {} +

mkdir -p "$WORK"
cd "$WORK"

# 1) ACK android13-5.15-lts 通用内核树
if [ ! -d ack/.git ]; then
  git clone --depth 1 -b android13-5.15-lts \
    https://android.googlesource.com/kernel/common ack
fi

# 2) 设备真实 config + 精确内核 release
cp "$HERE/config_194.txt" ack/.config
sed -i 's/^SUBLEVEL = .*/SUBLEVEL = 194/' ack/Makefile
sed -i 's/^EXTRAVERSION =.*/EXTRAVERSION =/' ack/Makefile
printf '#!/bin/sh\necho "-android13-8-gd1cdcc28f0f7"\n' > ack/scripts/setlocalversion
chmod +x ack/scripts/setlocalversion
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 olddefconfig)
#   设备 config_194 开启 CONFIG_UBSAN_TRAP=y：CFI 失败直接 trap，模块不会引用
#   设备 kallsyms 中不存在的 __ubsan_handle_cfi_check_fail_abort。
sed -i 's/^# CONFIG_UBSAN_TRAP is not set/CONFIG_UBSAN_TRAP=y/' ack/.config
grep -q '^CONFIG_UBSAN_TRAP=y' ack/.config || echo 'CONFIG_UBSAN_TRAP=y' >> ack/.config
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 olddefconfig)

# 3) 栈保护 guard 偏移：MAG-AN00 BTF 实测 task_struct.stack_canary=0x590=1424
python3 - "$WORK/ack/arch/arm64/Makefile" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
pat = re.compile(r'-mstack-protector-guard-offset=\$\(shell.*?asm-offsets\.h\)\)', re.S)
s2, n = pat.subn('-mstack-protector-guard-offset=1424)', s)
if n != 1:
    raise SystemExit(f'patch stack protector offset failed (n={n})')
open(p, 'w').write(s2)
print('arm64 Makefile: stack protector guard offset -> 0x590 (1424)')
PY

# 4) gd1cdcc KABI 布局对齐（Magic5 / MAG-AN00 专用，不能套用标准 GKI）
python3 "$HERE/scripts/build/fix_layout.py"
python3 "$HERE/scripts/build/fix_layout2.py"
python3 "$HERE/scripts/build/pad_task.py"
python3 "$HERE/scripts/build/fix_module_layout.py"

# 5) SELinux 头生成器适配 + modules_prepare
python3 "$HERE/scripts/build/fix_selinux_tools.py"
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 HOSTCC=clang-18 modules_prepare)
(cd ack && ./scripts/selinux/genheaders/genheaders \
     security/selinux/flask.h security/selinux/av_permissions.h)
cp "$WORK/ack/security/selinux/flask.h" "$WORK/ack/security/selinux/include/flask.h"
cp "$WORK/ack/security/selinux/av_permissions.h" "$WORK/ack/security/selinux/include/av_permissions.h"

# 6) 编译 LinYuKernel 5.15 移植版（Kbuild 源码在 src/src 下）
make -C "$WORK/ack" M="$HERE/src/src" ARCH=arm64 LLVM=1 \
     CC=clang-18 LD=ld.lld-18 AR=llvm-ar-18 NM=llvm-nm-18 \
     OBJCOPY=llvm-objcopy-18 OBJDUMP=llvm-objdump-18 STRIP=llvm-strip-18 \
     modules -j"$(nproc)"

KO="$HERE/src/src/LinYuKernel.ko"
#   5.15.194-gd1cdcc28f0f7 only exports __ubsan_handle_cfi_check_fail (no _abort).
#   HAN Root's ko_patch maps _abort -> __ubsan_handle_cfi_check_fail on this device;
#   do the same at link-time via symbol rename so insmod has zero unknown symbols.
llvm-objcopy-18 --redefine-sym \
  __ubsan_handle_cfi_check_fail_abort=__ubsan_handle_cfi_check_fail "$KO"
llvm-strip-18 --strip-debug "$KO"
cp "$KO" "$HERE/LinYuKernel.ko"

# 7) 离线校验 vermagic 与导入符号
VM=$(grep -a -o 'vermagic=[^[:space:]]*' "$KO" | head -1)
echo "vermagic: $VM"
[ "$VM" = "vermagic=5.15.194-android13-8-gd1cdcc28f0f7" ] || {
    echo "[FAIL] vermagic 不匹配，禁止发布"
    exit 1
}
llvm-nm-18 -u "$KO" | awk '{print $2}' | sort -u > "$HERE/linyu_undef.txt"
echo "undefined symbols: $(wc -l < "$HERE/linyu_undef.txt")"
echo "[OK] LinYuKernel.ko ready"
