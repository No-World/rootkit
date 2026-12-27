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
# 部分源在 lab（D:\honor_root）：
#   RK98260 : lab/rk98260/rk98260              （ONE_SHOT 全链二进制，§178 修后 md5 09d5ba57df75ac44b585b2b74a065236；§177 时 5d045302…）
#   RUNNER  : work/tmp/rk98260_run.sh          （设备侧 runner，md5 eb6cd4aa9a46890e251655f15c326f3f）
#   KOPATCH : lab/rk98260/rk98260_kopatch      （自研 kopatch，md5 52131c16bc3d0003e37d43d4f4a33322）
#   TINY    : work/tmp/tiny                    （336B EXEC_TARGET stub）
#
# 也可用环境变量覆盖任一路径：RK98260= RUNNER= KOPATCH= TINY=
set -eu
cd "$(dirname "$0")/.."
A=assets/98260
mkdir -p "$A"

echo "[1/4] rk98260 <- lab/rk98260/rk98260（gzip）"
RK98260=${RK98260:-/d/honor_root/lab/rk98260/rk98260}
[ -f "$RK98260" ] || { echo "缺 $RK98260（用 RK98260=… 指定）"; exit 1; }
gzip -9 -n -c "$RK98260" > "$A/rk98260.gz"

echo "[2/4] rk98260_run.sh <- work/tmp/rk98260_run.sh"
RUNNER=${RUNNER:-/d/honor_root/work/tmp/rk98260_run.sh}
[ -f "$RUNNER" ] || { echo "缺 $RUNNER（用 RUNNER=… 指定）"; exit 1; }
cp "$RUNNER" "$A/rk98260_run.sh"

echo "[3/4] rk98260_kopatch <- lab/rk98260/rk98260_kopatch（gzip）"
KOPATCH=${KOPATCH:-/d/honor_root/lab/rk98260/rk98260_kopatch}
[ -f "$KOPATCH" ] || { echo "缺 $KOPATCH（用 KOPATCH=… 指定）"; exit 1; }
gzip -9 -n -c "$KOPATCH" > "$A/rk98260_kopatch.gz"

echo "[4/4] tiny"
TINY=${TINY:-/d/honor_root/work/tmp/tiny}
[ -f "$TINY" ] || { echo "缺 $TINY（用 TINY=… 指定）"; exit 1; }
cp "$TINY" "$A/tiny"

chmod 644 "$A"/*
echo "---- md5（gzip 文件）----"
md5sum "$A"/*
echo "---- 解压后 md5（应与文档一致）----"
for f in rk98260 rk98260_kopatch; do
  printf '%s ' "$f"; gzip -dc "$A/$f.gz" | md5sum | cut -d' ' -f1
done
printf 'rk98260_run.sh '; md5sum "$A/rk98260_run.sh" | cut -d' ' -f1
echo "预期：rk98260=09d5ba57df75ac44b585b2b74a065236  rk98260_kopatch=52131c16bc3d0003e37d43d4f4a33322  rk98260_run.sh=eb6cd4aa9a46890e251655f15c326f3f"
