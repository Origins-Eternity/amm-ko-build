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
#   ACK 5.15.227 的 SUBLEVEL 与 AMM 5.15.194 不同，且 ko_patch 只能原地覆盖 vermagic
#   （新串不能更长），故把内核 release 精确改造成 AMM 目标串，使 ko 原生 vermagic 匹配：
#   KERNELVERSION = VERSION.PATCHLEVEL.SUBLEVEL + CONFIG_LOCALVERSION(+ setlocalversion)
sed -i 's/^SUBLEVEL = .*/SUBLEVEL = 194/' ack/Makefile
sed -i 's/^EXTRAVERSION =.*/EXTRAVERSION =/' ack/Makefile
#   KERNELVERSION 不含 localversion，后缀由 scripts/setlocalversion 输出；
#   直接固定输出 AMM 目标后缀，避开 git dirty '+' 与 CONFIG_LOCALVERSION 读取差异。
printf '#!/bin/sh\necho "-android13-8-gef70c8ac1ab0"\n' > ack/scripts/setlocalversion
chmod +x ack/scripts/setlocalversion
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 olddefconfig)
#   patch SELinux header 生成器（bionic -idirafter 适配）
python3 "$HERE/scripts/build/fix_selinux_tools.py"
#   生成外部模块编译所需的 asm-generic 链接、generated 头文件与 genheaders
(cd ack && make ARCH=arm64 LLVM=1 CC=clang-18 HOSTCC=clang-18 modules_prepare)
#   生成 SELinux flask.h / av_permissions.h（BakaSU 编译需要；modules_prepare 不会生成）
(cd ack && ./scripts/selinux/genheaders/genheaders \
     security/selinux/flask.h security/selinux/av_permissions.h)
cp "$WORK/ack/security/selinux/flask.h" "$WORK/ack/security/selinux/include/flask.h"
cp "$WORK/ack/security/selinux/av_permissions.h" "$WORK/ack/security/selinux/include/av_permissions.h"

#   【AMM 与 Magic5 的关键差异】
#   上游 fix_layout.py / fix_layout2.py / fix_module_layout.py 是把 ACK 5.15.195
#   强行改写成 Magic5(gd1cdcc, 5.15.180) 的 KABI 布局（tasks=0x480 / cred=0x750）。
#   而 AMM(gef70c8a, 5.15.194) 是标准 GKI 布局（tasks=0x4d0 / cred=0x798），
#   恰好对应 ACK 默认头文件，因此绝不能套用这三个 gd1cdcc 专用脚本。
#   直接保持 ACK 默认布局，由下面 verify_ko_layout.py 校验 AMM ABI。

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
     CONFIG_KSU=m CONFIG_KSU_MULTI_MANAGER_SUPPORT=y CONFIG_KSU_TRACEPOINT_HOOK=y \
     modules -j"$(nproc)"

# 5) ABI 校验：必须 [OK] 才能用（AMM tasks=0x4d0, cred=0x798）
export PATH="/usr/lib/llvm-*/bin:$PATH"
gzip -dc "$HERE/vmlinux.btf.gz" > "$WORK/vmlinux.btf"
python3 "$HERE/scripts/build/verify_ko_layout.py" kernelsu.ko "$WORK/vmlinux.btf"

#   只剥离调试段，保留 .symtab/.strtab/.rela.text（ko_patch 需要按符号重定位 UND 与定位 do_get_info）
llvm-strip-18 --strip-debug kernelsu.ko
echo "产物：$PWD/kernelsu.ko"
cp kernelsu.ko "$HERE/kernelsu-amm.ko"
echo "下一步：按 HAN Root ko_patch.c 重定位 UND 符号 + vermagic=5.15.194-android13-8-gef70c8ac1ab0 + UAPI"
