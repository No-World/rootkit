#!/bin/bash
# prepare_assets_98260.sh — 重建 CVE-2026-98260 路线（docs/06-cve-2026-98260-route.md）的 assets/98260/*
#
# 98260 的二进制/设备脚本来自 lab（D:\honor_root），不在本仓库的 64560 资产流水线里：
#   MRC   : lab/mr-clone/mr_clone.p5h          （ONE_SHOT 全链二进制，md5 ea6e1d796c8c8be50c1d0c2656300965）
#   CAB   : work/tmp/cabB_lf2.sh               （设备侧 cabB.sh，md5 baa7b1c7389beb9a52d75f5137b5e26d）
#   TINY  : work/tmp/tiny                      （336B EXEC_TARGET stub）
#   SYMS  : work/tmp/mrg/magic/syms_61258.txt  （226 行符号表，_printk 0xffffffc08012c944）
#   KSUD  : work/tmp/mrg/magic/ksud_kernelsu   （KernelSU ksud，部署为 ksud_kernelsu.manager）
#   ko_patch: 由 third_party/magicroot/source/{ko_patch.c,throne_patch.c} 现场编译（需 Android NDK clang）
#
# 也可用环境变量覆盖任一路径：MRC= CAB= TINY= SYMS= KSUD= NDK= CC=
set -eu
cd "$(dirname "$0")/.."
A=assets/98260
mkdir -p "$A"

echo "[1/6] mrc34 <- mr_clone.p5h（gzip）"
MRC=${MRC:-/d/honor_root/lab/mr-clone/mr_clone.p5h}
[ -f "$MRC" ] || { echo "缺 $MRC（用 MRC=… 指定）"; exit 1; }
gzip -9 -n -c "$MRC" > "$A/mrc34.gz"

echo "[2/6] cabB.sh <- cabB_lf2.sh"
CAB=${CAB:-/d/honor_root/work/tmp/cabB_lf2.sh}
[ -f "$CAB" ] || { echo "缺 $CAB（用 CAB=… 指定）"; exit 1; }
cp "$CAB" "$A/cabB.sh"

echo "[3/6] tiny"
TINY=${TINY:-/d/honor_root/work/tmp/tiny}
[ -f "$TINY" ] || { echo "缺 $TINY（用 TINY=… 指定）"; exit 1; }
cp "$TINY" "$A/tiny"

echo "[4/6] syms_61258.txt"
SYMS=${SYMS:-/d/honor_root/work/tmp/mrg/magic/syms_61258.txt}
[ -f "$SYMS" ] || { echo "缺 $SYMS（用 SYMS=… 指定）"; exit 1; }
cp "$SYMS" "$A/syms_61258.txt"

echo "[5/6] ko_patch <- third_party/magicroot/source（AGPL-3.0，见 third_party/magicroot/）"
NDK=${NDK:-/c/Users/NoWorld/AppData/Local/Android/Sdk/ndk/29.0.13113456}
CC=${CC:-$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin/aarch64-linux-android35-clang}
if [ ! -x "$CC" ] && ! command -v "$CC" >/dev/null 2>&1; then
  echo "找不到 NDK clang：$CC（用 NDK=… 或 CC=… 指定）"; exit 1
fi
"$CC" -std=gnu11 -O2 -pthread -I third_party/magicroot/source \
  -o /tmp/ko_patch_98260 third_party/magicroot/source/ko_patch.c third_party/magicroot/source/throne_patch.c
gzip -9 -n -c /tmp/ko_patch_98260 > "$A/ko_patch.gz"

echo "[6/6] ksud_kernelsu.manager <- KernelSU ksud（gzip）"
KSUD=${KSUD:-/d/honor_root/work/tmp/mrg/magic/ksud_kernelsu}
[ -f "$KSUD" ] || { echo "缺 $KSUD（用 KSUD=… 指定）"; exit 1; }
gzip -9 -n -c "$KSUD" > "$A/ksud_kernelsu.manager.gz"

chmod 644 "$A"/*
echo "---- sha256 ----"
sha256sum "$A"/*
echo "完成（ko_patch 的 md5 依赖 NDK 版本；功能验证：PATCHED=225 MISSING=0 / TRACK_THRONE=patched）"
