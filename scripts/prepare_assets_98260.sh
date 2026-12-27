#!/bin/bash
# prepare_assets_98260.sh — 重建 CVE-2026-98260 路线（docs/06-cve-2026-98260-route.md）的 assets/98260/*
#
# §177（2026-12-25 晚）：98260 线改名 + 全自研（不再用 MagicRoot 的 ko_patch / AGPL）。
# PR #24 起 KernelSU 相关件**不内置**（跟本机管理器版本走）：
#   · 模板 ksu-template.ko：App 按管理器 versionName 从 GitHub 获取 / 本地导入；
#   · syms_61258.txt：App 运行期用模板 UND + assets/kallsyms_6.12.58.bin.gz 生成（lib/ksu_syms.dart）；
#   · ksud_kernelsu.manager / libadbroot.so：App 从本机管理器 APK 现提取。
# 所以本脚本只重建 98260 的**自研/固定**资产（rk98260 / runner / kopatch / tiny）；
# module.ko 复用 64560 的 assets/module.ko。
#
# 载荷 strip（2026-12-27）：rk98260 / rk98260_kopatch 从 lab 源码用**原参数 + `-s`**重编
# （`-s` 在链接参数里，只去 .symtab/.strtab；.text/.rodata/.data 与未 strip 版逐字节一致，
# 见 docs/06）。不要编译后用 strip/objcopy 后处理：这些静态 ELF 的 `.rela.plt` 会让本机
# llvm-strip/objcopy 报 "Link field value 26 in section .rela.plt is not a symbol table"。
#   rk98260 参数（lab/rk98260/README.md）：-O2 -static -pthread -fno-stack-protector -s
#     ★ -fno-stack-protector 必须带（否则与设备验证过的二进制不一致）
#   rk98260_kopatch 参数：-O2 -static -s
#
# 部分源在 lab（D:\honor_root）：
#   RK98260 : lab/rk98260/rk98260.c        （ONE_SHOT 全链源码 → 编译 → rk98260.gz，strip 后 936,576 B）
#   RUNNER  : work/tmp/rk98260_run.sh      （设备侧 runner，md5 eb6cd4aa9a46890e251655f15c326f3f）
#   KOPATCH : lab/rk98260/rk98260_kopatch.c（自研 kopatch 源码 → 编译 → rk98260_kopatch.gz，strip 后 608,304 B）
#   TINY    : work/tmp/tiny                （336B EXEC_TARGET stub）
#
# 也可用环境变量覆盖任一路径（RK98260= / KOPATCH= 直接给预编译文件也可以：会跳过编译只 gzip）：
#   RK98260= KOPATCH= RUNNER= TINY= CC=
set -eu
cd "$(dirname "$0")/.."
A=assets/98260
mkdir -p "$A"
CC=${CC:-aarch64-linux-gnu-gcc}
L98260=${L98260:-/d/honor_root/lab/rk98260}

# 生成 $A/<name>.gz：来源是 .c 就按 "$@" 参数 + -s 编译，否则当预编译件原样复制
pack_gz() {
  src=$1; name=$2; shift 2
  raw="$A/.$name.raw"
  [ -f "$src" ] || { echo "缺 $src（用 RK98260= / KOPATCH= 指定）"; exit 1; }
  case "$src" in
    *.c) $CC "$@" -s -o "$raw" "$src" ;;
    *)   cp "$src" "$raw" ;;
  esac
  gzip -9 -n -c "$raw" > "$A/$name.gz"
  rm -f "$raw"
}

echo "[1/4] rk98260 <- lab/rk98260/rk98260.c（-O2 -static -pthread -fno-stack-protector -s → gzip -9 -n）"
pack_gz "${RK98260:-$L98260/rk98260.c}" rk98260 -O2 -static -pthread -fno-stack-protector

echo "[2/4] rk98260_run.sh <- work/tmp/rk98260_run.sh"
RUNNER=${RUNNER:-/d/honor_root/work/tmp/rk98260_run.sh}
[ -f "$RUNNER" ] || { echo "缺 $RUNNER（用 RUNNER=… 指定）"; exit 1; }
cp "$RUNNER" "$A/rk98260_run.sh"

echo "[3/4] rk98260_kopatch <- lab/rk98260/rk98260_kopatch.c（-O2 -static -s → gzip -9 -n）"
pack_gz "${KOPATCH:-$L98260/rk98260_kopatch.c}" rk98260_kopatch -O2 -static

echo "[4/4] tiny"
TINY=${TINY:-/d/honor_root/work/tmp/tiny}
[ -f "$TINY" ] || { echo "缺 $TINY（用 TINY=… 指定）"; exit 1; }
cp "$TINY" "$A/tiny"

chmod 644 "$A"/*
echo "---- md5（gzip 文件）----"
md5sum "$A"/*
echo "---- 解压后大小 / md5（应与文档一致）----"
for f in rk98260 rk98260_kopatch; do
  printf '%s %s ' "$f" "$(gzip -dc "$A/$f.gz" | wc -c)"
  gzip -dc "$A/$f.gz" | md5sum | cut -d' ' -f1
done
printf 'rk98260_run.sh '; md5sum "$A/rk98260_run.sh" | cut -d' ' -f1
echo "预期：rk98260=936576B/fcd4feebec4f71b20e80cb27761b4a0a"
echo "      rk98260_kopatch=608304B/77b11734c30e70df1e18bf6135b9617c"
echo "      rk98260_run.sh=eb6cd4aa9a46890e251655f15c326f3f"
