#!/bin/bash
# prepare_assets.sh — 本地生成 APK 需要的原生载荷
#
# 原生源码在 ../cve-2026-64560/（未随本仓库发布）；仓库内保留预编译产物，
# 便于 CI/直接构建。第三方许可见 third_party/kernelsu/。
#
# 依赖（相对本仓库，可用 LAB 环境变量覆盖）：../cve-2026-64560/ 下的源码与二进制
#   exploit_64560_arw.c → x645        （CVE-2026-64560 利用器，App 实际跑的主载荷；
#                                      已含 2026-12-20 P1-11 四项对齐：is_landed_node /
#                                      mode4 node+0x20 归 0 / min_drain 4500 / selinux base-7）
#   probe_cand.c        → pc          （候选进程探针：perf 抓 cred + 自加载模块）
#   pwn_mod.c           → module.ko   （自制内核模块：uid=0 + 恢复 selinux initialized）
#   third_party/kernelsu/tools/modload.c → ml2（仓库内源码；finit_module 加载器，多参数拼 uargs）
#   ksupatch.c          → ksupatch    （UND→kallsyms 绝对地址 / 离线表）
#   koquery.c           → koquery     （读 .ko 的 vermagic / module_layout CRC）
#   kallsyms_6.12.58.bin.gz → 离线符号表（scripts/mk_symtab.py 生成；syms 表与 ksupatch 兑底表用）
#
# 注意：**仓库 / APK 不再内置 KernelSU LKM 模板**（模板跟本机管理器版本走：App 从 GitHub 获取或
# 用户本地导入；校验/缓存见 lib/ksu_lkm.dart；文档 docs/07-ksu-332-adaptation.md）。
#
# 载荷全部 strip 过（2026-12-27）：`-s` 加在**链接参数**里，只去 `.symtab`/`.strtab`，
# `.text`/`.rodata`/`.data`/`.eh_frame` 与未 strip 版逐字节一致（程序头/入口也一致）。
# 不要编译后用 strip/objcopy 后处理：这些静态 ELF 的 `.rela.plt` 会让本机
# llvm-strip/objcopy 报 "Link field value 26 in section .rela.plt is not a symbol table"。
set -eu
cd "$(dirname "$0")/.."
# LAB 可覆盖：worktree（git worktree 布局）里 ../cve-2026-64560 不存在，
# 构建时传 LAB=/path/to/lab/cve-2026-64560 即可。
LAB=${LAB:-../cve-2026-64560}
A=assets
mkdir -p "$A"
CC=${CC:-aarch64-linux-gnu-gcc}
FLAGS="-O2 -static -pthread -s"

echo "[1/4] 编译 exploit / 探针 / 工具"
$CC $FLAGS -o "$A/x645" "$LAB/exploit_64560_arw.c"
$CC $FLAGS -o "$A/pc" "$LAB/probe_cand.c"
$CC $FLAGS -o "$A/ml2" third_party/kernelsu/tools/modload.c
$CC -O2 -static -s -o "$A/ksupatch" "$LAB/ksupatch.c"
$CC -O2 -static -s -o "$A/koquery" "$LAB/koquery.c"

echo "[2/4] 内核模块"
$CC -c -DMODNAME='"pwn4"' -O2 -fno-pic -fno-stack-protector \
    -fno-asynchronous-unwind-tables -fno-unwind-tables -march=armv8-a \
    -o "$A/module.ko" "$LAB/pwn_mod.c"

echo "[3/4] 离线符号表（若缺请手动生成）"
if [ ! -f "$A/kallsyms_6.12.58.bin.gz" ]; then
  echo "  缺 $A/kallsyms_6.12.58.bin.gz：请运行 python3 scripts/mk_symtab.py <kallsyms_dump> $A/kallsyms_6.12.58.bin.gz"
fi

echo "[4/4] gzip -9 -n（APK 内以 .gz 存放；-n 不写文件名/mtime ⇒ 可重复）"
for f in x645 pc ml2 ksupatch koquery; do
  gzip -9 -n -c "$A/$f" > "$A/$f.gz"
done

echo "---- 载荷 md5（strip 后，应与文档一致）----"
md5sum "$A/x645" "$A/pc" "$A/ml2" "$A/ksupatch" "$A/koquery"
echo "预期：x645=c219eaa2e0d1c5a1091faa9761e6a882  pc=5ac7ac4cfa48466700746b9b55cf450b"
echo "      ml2=e35096923bf06cc8466416a34d28a632  ksupatch=01544d8501a31776f8ebf1e0886924fd"
echo "      koquery=5c0036823ba7bf23e63cfe26863d5633（.comment 的 gcc 版本串随工具链小版本变；以 .text 为准）"
echo "完成。若缺离线符号表，请运行：python3 scripts/mk_symtab.py <kallsyms_dump> $A/kallsyms_6.12.58.bin.gz"
ls -la "$A" | tail -20
