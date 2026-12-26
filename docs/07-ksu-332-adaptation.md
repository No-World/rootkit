# KernelSU v3.3.2（versionCode 32767）适配（含版本硬校验）

> 范围：把本仓库的 KernelSU 装载路径对齐到 **KernelSU v3.3.2（32767，2026-12-12 发布）**。
> 主线 v1.1.0 原本按 v3.3.1（32680）适配；v3.3.2 的关键变化是 **UAPI 5 → 7**、
> late-load 修正（#4048/#4032）、以及 98260 路线用的 `ksud` 也要同步到 3.3.2（否则 UAPI 校验会拒）。
> 同时按 owner 要求补上：**管理器版本/versionCode 严格阻塞**、**加载后内核侧版本/UAPI 核对**、
> **资产部署按 md5 比对**（修「同大小 645760B 的旧 ml2 会被跳过」）。

## 1. 版本/资产核对

| 项 | 现状 | 结论 |
|---|---|---|
| 管理器版本常量 | `kKsuManagerVersion = '3.3.2'`、`kKsuManagerVersionCode = 32767`、`kKsuKernelVersion = 32767`、`kKsuUapiVersion = 7` | ✅ 对齐；**严格阻塞**（见 §4） |
| 模板资产 | `assets/ksu_template.ko` 与上游 `lkm-aarch64-android16-6.12_kernelsu.ko`（v3.3.2）**逐字节一致**：SHA256 `88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85`、**472256 B**；`.modinfo` `vermagic=6.12.76-4k`，strings 含 `welcome to KernelSU version 32767` | ✅ 已替换（旧 3.3.1 为 404928 B / 7e25d684…） |
| UND 符号 | 具名 UND **242**（3.3.1 为 225）；本仓库离线表 `assets/kallsyms_6.12.58.bin.gz`（42668 符号）host 跑 `ksupatch`：`242/242 patched, missing=0 kcfi_kept=0`；**离线表无需重建**（同一内核镜像，已覆盖全部 242 个） | ✅ 242/242 可绑 |
| vermagic | 模板 `.modinfo` 仍是 `6.12.76-4k`；模板带空 `__versions` 段（存在、`sh_size=0`）⇒ 内核 `same_magic(..., has_crcs=true)` 跳过 release 只比后缀 ` SMP preempt mod_unload modversions aarch64` | ✅ 不改 vermagic 也能在 6.12.58 上加载；`ksupatch` 改写是双保险 |
| UAPI | `KERNEL_SU_UAPI_VERSION = 7`（3.3.1 为 5；6=LOOKUP_SYMBOLS/PREINIT，7=UID policy snapshots） | ✅ 模板/管理器/ksud 都要 7；旧 3.3.1 ksud（uapi 5）会被 `ensure_uapi_version_matched()` 拒 |
| features | 列表不变：`su_compat`0 / `kernel_umount`1 / `sulog`2 / `adb_root`3 / `selinux_hide`4 / `shell_su_adb_only`**6**（默认关） | ✅ `shell_su_adb_only` 仍在，`force_feature` 方案继续有效 |
| `su` 劫持路径 | `kernel/feature/sucompat.c`：`SU_PATH="/system/bin/su"` → `KSUD_PATH="/data/adb/ksud"`（`is_ksud_exists()` 门控） | ✅ 不变 |
| `libksud.so install` | v3.3.2 manager `KsuCli.install()` / ksud `Install` 参数仍是 `install --libadbroot <so> --data-path <dir>` | ✅ 不变 |
| 管理器包名 | 内核 `KSU_PACKAGE_NAME = me.weishu.kernelsu`；主 Activity `.ui.MainActivity` | ✅ 不变 |
| `/sys/module/kernelsu` | `kernel/core/init.c` 仍主动 `kobject_del(&THIS_MODULE->mkobj.kobj)` 隐藏自己 | ✅ 日志文案已是「KSU LKM 主动隐藏」 |
| 98260 `ksud_kernelsu.manager` | 换为 v3.3.2 APK 的 `lib/arm64-v8a/libksud.so`（5427408 B，md5 `76f80f27…`；strings 含 `32767` / `3.3.2` / `uapi: 7`）；旧 3.3.1 版是 4990848 B / uapi 5 | ✅ 必须换（UAPI 7 校验） |
| 98260 `libadbroot.so` | 换为 v3.3.2 APK 的 `lib/arm64-v8a/libadbroot.so`（9632 B，md5 `dcbc30e5…`；旧的 9392 B） | ✅ 已换 |
| 98260 `syms_61258.txt` | v3.3.2 模板的 242 个 UND 全部要在表里（旧表 226 行缺 19 个：`strndup_user`/`bsearch`/`audit_log_*`/`btf_*`/`__arm64_sys_unshare` 等）→ 用 `scripts/ksu98260_syms.py` 按模板 UND + 离线表重建为 **245 行**（242 + 保留的 3 个辅助符号，含 `_printk`）；host 编译 `rk98260_kopatch` 实测 `PATCHED=242 MISSING=0`、patch 后 UND=0 | ✅ 已重建 |
| 98260 ksud 子命令 | rk98260 固定用的 `install --libadbroot --data-path`、`feature load`、`post-fs-data`、`services`、`boot-completed`、`sepolicy apply`、`resetprop`、`initrc refresh`、`feature set su_compat 0` 在 v3.3.2 cli.rs 都存在 | ✅ 无需改 rk98260 |

## 2. v3.3.2 行为变化对本流程的影响

| v3.3.2 变化 | 影响 | 处理 |
|---|---|---|
| `KERNEL_SU_UAPI_VERSION` 5 → 7 | 管理器 3.3.2 期望 UAPI 7；**3.3.1 的 ksud（uapi 5）对 3.3.2 内核会直接报 UAPI mismatch**；3.3.2 管理器对 3.3.1 内核也不匹配 | 模板、管理器、98260 的 ksud 全部升到 3.3.2；版本硬校验要求管理器 = 3.3.2/32767；加载后用 `ksud debug info` 核 `version=32767` / `uapi_version=7` |
| #4048 late-load 下关闭 ksud execve hook | 修复 late-load 模式下每次 Zygote 重启误触 `on_post_fs_data()`（工作队列告警/重复 observer） | 模板自带修复，对 64560 回退 late-load 有利 |
| #4032 late-load 切 init mount namespace | 修复 late-load 时模块/挂载命名空间 | 模板自带修复 |
| #3999 精确符号查找取第一个匹配 / #4030 非导出 selinux 符号走 kallsyms / #3804 kallsyms token 容错 | 内核内部健壮性 | 模板自带修复 |
| #4067 UID policy snapshots（UAPI 7） | 新 UAPI；旧管理器/ksud 不兼容 | 见上 |
| #3882 `shell_su_adb_only`（3.3.1 引入，3.3.2 保留） | 打开后 uid 2000 的 su 需能追溯到 adbd/ksu 域祖先；Shizuku 会被拒 | 加载时 `force_feature=shell_su_adb_only:0` 强制关闭（64560 回退路径 + 98260 `KSU_FORCE_FEATURES`），**不加 `adb_root`** |

### 2.1 `force_feature=adb_root:1` 结论（延续）

不加：旧 `ml2` 只取 `argv[2]` 时它是空操作；且 `adb_root` 是「adb root」开关，与 ⑥⑦⑧ 无关，
强制后还会把管理器开关锁成 forced（历史结论见 `docs/05-64560-align.md` §3）。
统一使用 `kKsuForceFeatures = 'shell_su_adb_only:0'`。

## 3. 版本硬校验（owner 要求）

### 3.1 预检阶段（64560 与 98260 两条链都执行）

`_preflight()`（两条链共用）读取 `dumpsys package me.weishu.kernelsu` 的 `versionName` 和 `versionCode`：
- `versionName` 先用 `normalizeKsuVersionName` 规范化（Honor 输出 `versionName=v3.3.2` 带 `v` 前缀，去前缀取 `x.y.z`）；
- `versionCode` 用 `parseKsuVersionCode` 解析（`32767` / `32767 minSdk=…` / `versionCode=32767 …` 都能认，只认开头整数）；
- `checkKsuManagerVersion`：**必须同时等于 3.3.2 与 32767**；否则**预检直接阻塞**（`_stop=true`），
  `lastError` 写明「已装 vX（versionCode Y），本模板只支持 KernelSU v3.3.2（versionCode 32767）…」；
- **读不到**（dumpsys 无输出 / versionName 或 versionCode 解析失败 / 未安装）也阻塞，文案以「无法校验」开头，不静默放行；
  98260 路线不再允许「没装管理器也跑」。

逻辑在纯 Dart 文件 [`lib/ksu_version_gate.dart`](../lib/ksu_version_gate.dart)，单测见
[`test/ksu_version_gate_test.dart`](../test/ksu_version_gate_test.dart)（相等 / versionName 不等 / versionCode 不等 /
`v` 前缀 / 读不到 / 乱码）。

### 3.2 加载后内核侧核对

用管理器/ksud 自带的 `ksud debug info`（GET_INFO ioctl 的 `perm_check` 是 `always_allow`，
输出含 `version:` / `uapi_version:` / `lkm:` / `late_load:`）：
- 64560 路线：⑦ ⑧ 中 `su` 确认可用后，执行 `su -c '/data/adb/ksud debug info'`；
- 98260 路线：`_apply98260Result` 的成功分支 / `_run98260Verify` 中执行
  `/data/local/tmp/rk/ksud_kernelsu.manager debug info`（直接 shell 可跑；有 su 时兜底 `su -c`）；
- `checkKsuKernelInfo` 要求 `version == 32767` 且 `uapi_version == 7`；**不符或读不到都判失败**，
  `lastError` 写明实际值与期望值（例如「实际 version=32680 / uapi_version=5，期望 32767/7」）。

## 4. 资产部署按 md5 比对（修旧隐患）

原来 64560 `_runEnv` 与 98260 `_deploy98260Assets` 只比较 **文件大小** 就跳过写入；
真机发现旧 `ml2`（只取 argv[2]）与新 `ml2`（多参数拼接）**未压缩大小同为 645760 B**，
同大小不同内容会被跳过，设备上可能一直留着旧二进制。

现在两处都改为：
- Dart 侧用 `package:crypto` 的 `md5` 算最终字节（含 gzip 解压、module.ko 改名/别名改写后的内容）；
- 设备侧 `md5sum <file> | cut -c1-32` 取前 32 位比对；一致才跳过，不一致打印 `内容有变化（md5 old → new）⇒ 重写`。

## 5. 实际改动

- `lib/version.dart`：`3.3.2` / `32767` / UAPI `7` / KERNEL_SU_VERSION `32767`；模板说明更新（sha 88dfa…、472256B、242 UND）。
- `lib/ksu_version_gate.dart`（新）：versionName/versionCode 解析、管理器严格校验、`ksud debug info` 解析/内核侧校验。
- `lib/chain.dart`：
  · `_preflight` 读 versionName+versionCode，严格阻塞（两条链共用）；
  · `ksuAppVersionCode` 字段、状态/日志/`composeDevState`/`ui/header.dart` 显示 versionCode；
  · 新增 `_verifyKsuKernel`；64560 `_runVerify`、98260 `_apply98260Result` 成功分支与 `_run98260Verify` 接入内核侧核对；
  · 两处资产部署改 md5 比对；`import package:crypto`。
- `lib/chain98260_env.dart`：保持 `KSU_FORCE_FEATURES=shell_su_adb_only:0`；注释更新到 v3.3.2。
- `pubspec.yaml` / `pubspec.lock`：加 `crypto: ^3.0.3`。
- 资产：
  · `assets/ksu_template.ko(.gz)` → v3.3.2 LKM（sha `88dfa463…` / gz sha `8896d475…`）；
  · `assets/98260/ksud_kernelsu.manager.gz` → 3.3.2 `libksud.so`（5427408 B）；
  · `assets/98260/libadbroot.so.gz` → 3.3.2 `libadbroot.so`（9632 B）；
  · `assets/98260/syms_61258.txt` → 245 行（覆盖 242 UND）；
  · `third_party/kernelsu/source/kernel/` → v3.3.2 源码（tag `v3.3.2`，commit `fdd2012b…`）；
    NOTICE / SHA256SUMS / README / BUILD / SOURCE_OFFER 与 `assets/third_party/kernelsu/NOTICE` 同步。
- 脚本：`scripts/ksu98260_syms.py`（新，按模板 UND + 离线表生成 syms）；`prepare_assets.sh`、`prepare_assets_98260.sh` 更新到 3.3.2。
- 单测：`test/ksu_params_test.dart` 更新（3.3.2/32767/UAPI 7、模板 472256B、98260 ksud/libadbroot/syms 断言）；
  `test/ksu_version_gate_test.dart`（新）；`test/chain98260_env_test.dart` 保留 `KSU_FORCE_FEATURES` 断言。

## 6. 已知限制 / 后续

- **64560 候选自加载路径 `assets/pc`** 仍只带 `allow_shell=1`（源码在仓库外 lab `probe_cand.c`）；
  默认管理器下 `shell_su_adb_only=0` 正常；若开了该开关则回退路径会强制关、自加载路径 ⑧ 会被拒。
  owner 后续同步 lab `probe_cand.c:96` 并重编 `assets/pc` 即可。
- **`third_party/kernelsu/tools/ksupatch.c`** 仍是 PR#16 之前的文本，而 `assets/ksupatch` 已是 PR#16 新构建
  （`prepare_assets.sh` 从 lab 编译 ksupatch，资产不受影响）；待后续统一。
- 以后升级 KSU 版本：替换模板/98260 ksud+libadbroot、重跑 `scripts/ksu98260_syms.py`、
  改 `lib/version.dart` 的 4 个常量与 `lib/ksu_version_gate.dart` 文案、更新 `docs/01` 与 `third_party/kernelsu/` 的
  NOTICE/SHA256SUMS/源码，并用离线表跑 `ksupatch` / host `rk98260_kopatch` 确认 missing=0。
- **真机验证**（MLY-AN00 / 6.12.58，管理器升级到 v3.3.2 / 32767）：见 §7（记录实测结果）。

## 7. 真机验证（2026-12-26，MLY-AN00 / 6.12.58 · 98260 路线）

> 设备 HONOR MLY-AN00（`6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k`），
> boot `869f172c-b6ab-4d47-b1fa-e9eb1937880b`，跑前 `getenforce=Enforcing`、`kernelsu=0`、`load≈21`；
> 管理器升级到 **v3.3.2（versionCode 32767）**；debug APK `com.noworld.rootkit.debug` v1.1.0-prtest
> （本地 `PR_TEST_BUILD=1 flutter build apk --release --target-platform android-arm64` 构建，
> md5 `b8a38d95c911e2e6642546050457dc7d`，23.7MB），路线 **98260**（App 状态条 `CVE-2026-98260`）。

### 7.1 结果：✅ 全部通过

| 验证项 | 实测 |
|---|---|
| 版本严格预检（管理器） | App 日志：`[pre] KernelSU 管理器：已安装 v3.3.2（32767）（本模板只支持 v3.3.2 / 32767）` → `[pre] ✓ KernelSU 管理器 v3.3.2（versionCode 32767）与模板 KernelSU v3.3.2（versionCode 32767） 一致` |
| 资产 md5 比对（部署） | `[98260] rk98260 已存在且 md5 一致（1058KB）跳过写入` 等同型；`module.ko 内容有变化（md5 4afc34b2… → 784c3947…）⇒ 重写`（每轮随机模块名导致内容变，如实重写） |
| 下发 `KSU_FORCE_FEATURES` | App 日志：`[98260] 启动：TAG=p1226_221343 ... KSU_FORCE_FEATURES=shell_su_adb_only:0`；设备 `ksu_load.log`：`KSU_FINIT ok=1 rc=0 errno=0 params=[allow_shell=1 force_feature=shell_su_adb_only:0]` |
| 新 3.3.2 模板 patch | `ksu_load.log`：`KSU_SLIDE kallsyms_printk=0xffffffebdfb2c944 syms_printk=0xffffffc08012c944 slide=0x2b5fa00000` → `PATCHED=242 MISSING=0 REPAIRED=0 VERMAGIC=6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k SMP preempt mod_unload modversions aarch64` → `KO_PATCH_RC=0` |
| KSU 装载（§177 install 全套） | `KSU_FINIT ok=1 rc=0 errno=0`、`KSU_MODS=1`、`KSU_MODE=install SU_ENABLE=1 KSU_STEPS=install,feature,post-fs-data,service,boot-completed,sepolicy,resetprop,initrc,su`；`KSU_INSTALL_RC=0 / KSU_FEATURE_RC=0 / KSU_PFD_RC=0 / KSU_SVC_RC=0 / KSU_BC_RC=0 / KSU_SEPOLICY_RC=0×2 / KSU_RESETPROP_RC=0 / KSU_INITRC_RC=0 / SU_ID_RC=0 / SU_CTX_RC=0` |
| 运行日志 | `rk98260_p1226_221343.log`：`attempt 2 达成（enforce=0）` → `*** STOP_ON_KSU: kernelsu 已在 /proc/modules ⇒ 停手 ***` → `SUCCESS`；`/proc/modules`：`kernelsu 253952 1 - Live 0xffffffebe4568000 (O)` + `pwnv 8192 0 [permanent], Live` |
| `su` 验证 | `su -c id` = `uid=0(root) gid=0(root) groups=0(root) context=u:r:ksu:s0`；`SU_ID_RC=0`、`SU_CTX_RC=0` |
| 内核侧版本/协议核对 | `/data/adb/ksud debug info`：`version: 32767`、`flags: 0x5`、`uapi_version: 7`、`features: 0x7`、`lkm: true`、`bundled: false`、`late_load: true`、`runtime_mode: late-load`（与 `lib/ksu_version_gate.dart` 期望一致） |
| `shell_su_adb_only` 被强制关 | `/data/adb/ksud feature get shell_su_adb_only`：`Feature: shell_su_adb_only (6)` / `Value: 0` / `Status: disabled` / `Forced: by boot config`；`feature check shell_su_adb_only` = `forced` |
| 管理器 UI | 主页：`工作中 [越狱模式]`、`版本：32767-7`、`自定义`、`管理器版本 v3.3.2 (32767-7)`、SELinux `强制执行`；设置页：`限制 Shell 仅可通过 ADB 获取 Root` → `此功能已被启动配置强制指定` |
| App 最终状态 | `100%, 状态：已越狱成功（无需操作） · CVE-2026-98260 · Enforcing · KSU 已加载 · 管理器 已装 · su ✓ · 资产 9/9` |

### 7.2 证据路径

- 设备：`/data/local/tmp/rk/ksu_load.log`（6927 B，2026-12-26 22:14）、
  `/data/local/tmp/rk/rk98260_p1226_221343.log`（36675 B，2026-12-26 22:15）、
  `/data/local/tmp/rk/finit.log`；
  App 日志：`/data/user/0/com.noworld.rootkit.debug/files/app.log`（root 可读；含 `[pre] ✓ …一致`、
  资产 md5 日志、`KSU_FORCE_FEATURES=shell_su_adb_only:0` 与 98260 进度）；
  副本拉回本地：`C:\Users\NoWorld\AppData\Local\Temp\ksu_load_verified.log`、
  `rk98260_verified.log`。
- 设备最终状态：boot `869f172c…`、Enforcing、`kernelsu 253952 1 - Live` + `pwnv` 在位、`su -c id` = `u:r:ksu:s0`；
  已停掉残留 `rk98260` 进程与 debug App/管理器 UI，保留 KSU 状态与日志。

### 7.3 说明（不是产品问题）

- 更早一次 98260 尝试（boot `a514e259`，TAG `p1226_220809`）在 attempt 2/3 出现
  `[judge] got 来自 sh-20567 / dp_refill_threa-6208`（外来进程抢页）并在 attempt 4 后 panic：
  `sh-20567` 是我在运行期间执行 `adb shell` / `uiautomator dump` / `logcat` 引入的干扰（违反 98260 运行期静默纪律）。
  之后按「开跑后全程零 adb 命令」重测（boot `869f172c`，`p1226_221343`）attempt 2 即成功。
- 本轮按 owner 要求只真机验证 **98260 路线**；v3.3.2 模板在 64560 路线（ksupatch + ml2 回退路径）未重新真机跑
  （此前 v3.3.1 下 64560 曾跑过 ①–③ 并在 ④ phase2 panic，属 64560 已知概率面；模板符号已离线核对 242/242）。
