#!/bin/bash
# prepare_assets_98260.sh — 重建 CVE-2026-98260 路线（docs/06-cve-2026-98260-route.md）的 assets/98260/*
#
# §177（2026-12-25 晚）：98260 线改名 + 全自研（不再用 MagicRoot 的 ko_patch / AGPL）。
# 适配目标：KernelSU v3.3.2（versionCode 32767）—— 以下资产现为「内置兜底/测试种子」：
# PR #24 起运行期模板/ksud/libadbroot/syms 都改为动态（按本机管理器版本从 GitHub 获取或本地上传 /
# 从本机管理器 APK 提取 / 用模板 UND + 离线表生成，见 docs/07-ksu-332-adaptation.md）；
# 这里的 v3.3.2 资产只在「管理品恰为 v3.3.2 且无缓存/提取失败」时兜底。
# 部分源在 lab（D:\honor_root）：
#   RK98260 : lab/rk98260/rk98260              （ONE_SHOT 全链二进制，§178 修后 md5 09d5ba57df75ac44b585b2b74a065236；§177 时 5d045302…）
#   RUNNER  : work/tmp/rk98260_run.sh          （设备侧 runner，md5 eb6cd4aa9a46890e251655f15c326f3f）
#   KOPATCH : lab/rk98260/rk98260_kopatch      （自研 kopatch，md5 52131c16bc3d0003e37d43d4f4a33322）
#   TINY    : work/tmp/tiny                    （336B EXEC_TARGET stub）
#
# 以下三项按 KernelSU v3.3.2 更新：
#   SYMS    : 由 scripts/ksu98260_syms.py 按 assets/ksu_template.ko（v3.3.2，242 个具名 UND）
#             + assets/kallsyms_6.12.58.bin.gz 生成（当前 245 行：含 _printk 与历史保留符号）
#   KSUD    : KernelSU_v3.3.2_32767-release.apk 的 lib/arm64-v8a/libksud.so
#             （5427408 B，md5 76f80f27e151f25cc286fea4bdd8316b；部署为 ksud_kernelsu.manager）
#   ADBROOT : 同一 APK 的 lib/arm64-v8a/libadbroot.so
#             （9632 B，md5 dcbc30e5e37efae47c5124dfadb84a89；KernelSU 的 libadbroot.so）
#
# 另有两件不在这里生成（复用 64560 的资产，App 部署时改名）：
#   assets/module.ko        → 设备 /data/local/tmp/rk/module.ko（FINIT_KO）
#   assets/ksu_template.ko.gz → 设备 /data/local/tmp/rk/ksu-template.ko（v3.3.2 官方 LKM）
#
# 也可用环境变量覆盖任一路径：RK98260= RUNNER= KOPATCH= TINY= SYMS= KSUD= ADBROOT=
set -eu
cd "$(dirname "$0")/.."
A=assets/98260
mkdir -p "$A"

echo "[1/7] rk98260 <- lab/rk98260/rk98260（gzip）"
RK98260=${RK98260:-/d/honor_root/lab/rk98260/rk98260}
[ -f "$RK98260" ] || { echo "缺 $RK98260（用 RK98260=… 指定）"; exit 1; }
gzip -9 -n -c "$RK98260" > "$A/rk98260.gz"

echo "[2/7] rk98260_run.sh <- work/tmp/rk98260_run.sh"
RUNNER=${RUNNER:-/d/honor_root/work/tmp/rk98260_run.sh}
[ -f "$RUNNER" ] || { echo "缺 $RUNNER（用 RUNNER=… 指定）"; exit 1; }
cp "$RUNNER" "$A/rk98260_run.sh"

echo "[3/7] rk98260_kopatch <- lab/rk98260/rk98260_kopatch（gzip）"
KOPATCH=${KOPATCH:-/d/honor_root/lab/rk98260/rk98260_kopatch}
[ -f "$KOPATCH" ] || { echo "缺 $KOPATCH（用 KOPATCH=… 指定）"; exit 1; }
gzip -9 -n -c "$KOPATCH" > "$A/rk98260_kopatch.gz"

echo "[4/7] tiny"
TINY=${TINY:-/d/honor_root/work/tmp/tiny}
[ -f "$TINY" ] || { echo "缺 $TINY（用 TINY=… 指定）"; exit 1; }
cp "$TINY" "$A/tiny"

echo "[5/7] syms_61258.txt"
if [ -n "${SYMS:-}" ]; then
  [ -f "$SYMS" ] || { echo "缺 $SYMS"; exit 1; }
  cp "$SYMS" "$A/syms_61258.txt"
else
  # 按当前模板（assets/ksu_template.ko，v3.3.2）+ 离线符号表生成；保留旧表里的辅助符号（_printk 等）
  tmp=$(mktemp)
  if [ -f "$A/syms_61258.txt" ]; then
    python3 scripts/ksu98260_syms.py assets/ksu_template.ko assets/kallsyms_6.12.58.bin.gz \
      --keep "$A/syms_61258.txt" > "$tmp"
  else
    python3 scripts/ksu98260_syms.py assets/ksu_template.ko assets/kallsyms_6.12.58.bin.gz > "$tmp"
  fi
  mv "$tmp" "$A/syms_61258.txt"
fi

echo "[6/7] ksud_kernelsu.manager <- KernelSU v3.3.2 APK 的 libksud.so（gzip）"
KSUD=${KSUD:-/d/tmp/ksu332/libksud.so}
[ -f "$KSUD" ] || { echo "缺 $KSUD（用 KSUD=… 指定；从 KernelSU_v3.3.2_32767-release.apk 解出 lib/arm64-v8a/libksud.so）"; exit 1; }
gzip -9 -n -c "$KSUD" > "$A/ksud_kernelsu.manager.gz"

echo "[7/7] libadbroot.so <- KernelSU v3.3.2 APK 的 libadbroot.so（gzip）"
ADBROOT=${ADBROOT:-/d/tmp/ksu332/libadbroot.so}
[ -f "$ADBROOT" ] || { echo "缺 $ADBROOT（用 ADBROOT=… 指定；从 KernelSU_v3.3.2_32767-release.apk 解出 lib/arm64-v8a/libadbroot.so）"; exit 1; }
gzip -9 -n -c "$ADBROOT" > "$A/libadbroot.so.gz"

chmod 644 "$A"/*
echo "---- md5（gzip 文件）----"
md5sum "$A"/*
echo "---- 解压后 md5（应与文档一致）----"
for f in rk98260 rk98260_kopatch ksud_kernelsu.manager libadbroot.so; do
  printf '%s ' "$f"; gzip -dc "$A/$f.gz" | md5sum | cut -d' ' -f1
done
printf 'rk98260_run.sh '; md5sum "$A/rk98260_run.sh" | cut -d' ' -f1
echo "预期：rk98260=09d5ba57df75ac44b585b2b74a065236  rk98260_kopatch=52131c16bc3d0003e37d43d4f4a33322"
echo "      ksud_kernelsu.manager=76f80f27e151f25cc286fea4bdd8316b  libadbroot.so=dcbc30e5e37efae47c5124dfadb84a89  rk98260_run.sh=eb6cd4aa9a46890e251655f15c326f3f"
