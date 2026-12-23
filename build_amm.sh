#!/usr/bin/env bash
# 为荣耀 300 AMM-AN00 (5.15.194-android13-8-gef70c8ac1ab0) 编译匹配的 KernelSU LKM。
# 配方来源：Sakuramoe233/magic5-one-click-root (docs/BUILD.md)，仅替换设备 config/BTF。
# 依赖：git make bc bison flex libssl-dev python3 xz-utils lz4 clang/lld (约 40GB 磁盘)
# 用法：在 Linux x86_64 或 GitHub Actions ubuntu-latest 上执行 bash build_amm.sh
set -euo pipefail
export PATH="/usr/lib/llvm-18/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
tar xzf "$HERE/scripts.tar.gz" -C "$HERE"
WORK="${WORK:-$HOME/ksu-lkm-amm}"
KSU_REF="${KSU_REF:-main}"

#   上游脚本把 ACK / BakaSU 路径写死为 /data/local/tmp/build/*（Termux 布局），
#   这里统一替换为 $WORK 下的实际路径（须在任何脚本调用前完成）。
find "$HERE/scripts" -type f \( -name '*.py' -o -name '*.sh' \) -exec \
  sed -i "s|/data/local/tmp/build/ack|$WORK/ack|g; s|/data/local/tmp/build/bakasu|$WORK/BakaSU|g" {} +

mkdir -p "$WORK"
cd "$WORK"

# 1) ACK android13-5.15-lts 通用内核树（不是厂商源码树）
if [ ! -d ack/.git ]; then
  git clone --depth 1 -b android13-5.15-lts \
    https://android.googlesource.com/kernel/common ack
fi

# 2) 用 AMM 从 boot.img 抠出的真实 config（含 KASAN/SCHEDSTATS/CFI/LTO 等）
zcat "$HERE/amm-config.gz" > ack/.config
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 olddefconfig)
#   patch SELinux header 生成器（bionic -idirafter 适配）并生成 flask.h
python3 "$HERE/scripts/build/fix_selinux_tools.py"
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 HOSTCC=clang-18 scripts/selinux/genheaders/genheaders)
#   生成外部模块编译所需的 asm-generic 链接与 generated 头文件
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 modules_prepare)
#   生成 SELinux flask.h / av_permissions.h（BakaSU 编译需要；modules_prepare 不会生成）
(cd ack && ./scripts/selinux/genheaders/genheaders \
     security/selinux/flask.h security/selinux/av_permissions.h)
cp "$WORK/ack/security/selinux/flask.h" "$WORK/ack/security/selinux/include/flask.h"
cp "$WORK/ack/security/selinux/av_permissions.h" "$WORK/ack/security/selinux/include/av_permissions.h"

#   用上游对齐脚本修正 ACK 头文件里的 ANDROID_KABI_RESERVE 槽位，
#   使 task_struct / struct module 布局与 AMM BTF 一致。
python3 "$HERE/scripts/build/fix_layout.py"
python3 "$HERE/scripts/build/fix_layout2.py"
python3 "$HERE/scripts/build/fix_module_layout.py"
#   注意：reserves 数需按 AMM BTF 迭代（目标 tasks=0x4d0 / cred=0x798），
#   首次编出后用 verify_ko_layout.py 校验，若不匹配再调 reserves 重编。

# 3) KernelSU 内核模块源码（pin 到内置 ko / 上游补丁对应的 BakaSU 快照）
if [ ! -d BakaSU/.git ]; then
  git clone --filter=blob:none https://github.com/Baka-SU/BakaSU BakaSU
fi
(cd BakaSU && git checkout 7b65bde0710b)

# 4) 打补丁并编译 LKM
cd BakaSU/kernel
python3 "$HERE/scripts/patches/patch_observer.py"
python3 "$HERE/scripts/patches/patch_sha256.py"
python3 "$HERE/scripts/patches/patch_permissive.py"
make -C "$WORK/ack" M="$PWD" ARCH=arm64 LLVM=1 \
     CC=clang-18 LD=ld.lld-18 AR=llvm-ar-18 NM=llvm-nm-18 \
     OBJCOPY=llvm-objcopy-18 OBJDUMP=llvm-objdump-18 STRIP=llvm-strip-18 \
     CONFIG_KSU=m CONFIG_KSU_MULTI_MANAGER_SUPPORT=y \
     modules -j"$(nproc)"

# 5) ABI 校验：必须 [OK] 才能用（AMM tasks=0x4d0, cred=0x798）
export PATH="/usr/lib/llvm-*/bin:$PATH"
gzip -dc "$HERE/vmlinux.btf.gz" > "$WORK/vmlinux.btf"
python3 "$HERE/scripts/build/verify_ko_layout.py" kernelsu.ko "$WORK/vmlinux.btf"

echo "产物：$PWD/kernelsu.ko"
cp kernelsu.ko "$HERE/kernelsu-amm.ko"
echo "下一步：按 HAN Root ko_patch.c 重定位 UND 符号 + vermagic=5.15.194-android13-8-gef70c8ac1ab0 + UAPI"
