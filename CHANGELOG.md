# 变更记录

## 未发布

- **载荷 strip（7 个 `.gz` 合计 -219 KB / APK ≈ -1.1%）**：7 个静态 ELF 载荷（`x645` / `pc` / `ksupatch` /
  `koquery` / `ml2` / `assets/98260/{rk98260,rk98260_kopatch}`）用**原参数 + 链接期 `-s`** 重编
  （只去 `.symtab`/`.strtab`，源码与编译器同前）：
  - **代码不变**：逐文件比对 `.text` md5 全部相同；`.rodata`/`.data`/`.eh_frame` 与程序头/入口也一致
    （仅 `.note.gnu.build-id` 因加 `-s` 重算而变；`koquery` 的 `.comment` 是 gcc 小版本串 22.04.3→22.04.4）。
  - **收益**：7 个 `.gz` 合计 2,494,840 → 2,275,341 B（**-219,499 B / -8.8%**）；解压后
    5,423,736 → 4,603,392 B（-15.1%）。新未压缩 md5：x645 `c219eaa2…`(731,752 B) / pc `5ac7ac4c…`(624,728 B) /
    ksupatch `01544d85…`(612,400 B) / koquery `5c003682…`(546,864 B) / ml2 `e3509692…`(542,768 B) /
    rk98260 `fcd4feeb…`(936,576 B) / rk98260_kopatch `77b11734…`(608,304 B)。
  - **为何用编译期 `-s`**：本机 `llvm-strip`/`objcopy` 处理这些 ELF 报
    `Link field value 26 in section .rela.plt is not a symbol table`。
  - **同步**：`scripts/prepare_assets.sh`（FLAGS 加 `-s`、`gzip -9 -n`、预期 md5）、
    `scripts/prepare_assets_98260.sh`（改为从 lab 源码按原参数 + `-s` 编译，`gzip -9 -n`，预期 md5/大小）、
    `test/payload_assets_test.dart` 新增「7 个载荷无 `.symtab`/`.strtab` 段」（按 ELF 段名表查，
    不搜字符串——ksupatch/koquery/rk98260_kopatch 的代码自己就要解析 `.ko` 的 `.symtab`）、
    `test/chain98260_env_test.dart` 解压长度 936,576、`README` / `docs/06` / 预期 md5 注释同步。
  - **只测量、未入本 PR**（会改代码生成，需真机复测）：去 `.eh_frame`
    （`-fno-asynchronous-unwind-tables -fno-unwind-tables`，7 个合计 gz 仅 -5.6 KB：静态 glibc 自己的表还在；
    `.eh_frame` 当前共 ~373 KB，rk98260 最大 66,620 B）、`-Os`（gz -29 KB）、
    `-ffunction-sections -fdata-sections -Wl,--gc-sections`（gz **-68 KB**，最大头）、
    `-Wl,--build-id=none`（gz -0.6 KB）；`-Os` + 去 unwind + gc-sections 合起来 gz -102 KB。

## v1.1.1 — 2026-12-27

- **★ 移除内置 KernelSU 二进制（不再内置 LKM 模板 / ksud / libadbroot / syms 表）**（owner：「其实我们没有必要内置 lkm」）：
  - 删除仓库 / APK 内的 `assets/ksu_template.ko`、`assets/ksu_template.ko.gz`、
    `assets/98260/{ksud_kernelsu.manager.gz,libadbroot.so.gz,syms_61258.txt}` 及 `pubspec.yaml` 声明。
  - 删除「内置兜底模板」全部代码路径：`kKsuBundledTemplateVersion*` / `kKsuBundledTemplateSha256` 常量、
    `useBundledKsuTemplate()` / `ksuBundledTemplateSelectable`、弹窗里的「使用内置 v3.3.2 模板」按钮、
    `KsuTemplateSource.bundled` 及所有 `rootBundle.load('assets/ksu_template.ko.gz')` 引用。
  - 98260 的 ksud/libadbroot 不再有 v3.3.2 内置兜底：从本机管理器 APK 提取失败直接报错（提示管理器 APK 不可读）；
    `C98260Asset` 的 template/syms/managerApk 条目 `asset` 为空（仅 bundled 的 5 件有 APK asset）。
  - 64560/98260 部署改用 `@runtime/ksu_template.ko` 哨兵读运行期模板；模板未就绪由「未就绪闸 / 预检」拦住
    （`_run64560Env` / `_deploy98260Assets` 也有防御性失败，不会让 ksupatch/kopatch/koquery 碰到缺模板而崩）。
  - 测试改用合成 ELF64（.symtab/.strtab）+ 真实离线符号表 `assets/kallsyms_6.12.58.bin.gz` 做夹具（不再依赖真实 LKM）；
    新增断言：仓库无内置资产、pubspec 未声明、`lib/` 无内置兜底代码/路径；`flutter test` 全绿、`flutter analyze` 无 error。
  - 文档/许可：`README`、`docs/01`、`docs/02`、`docs/06`、`docs/07`、`third_party/kernelsu/{README,NOTICE,SHA256SUMS,SOURCE_OFFER,BUILD}`、
    `assets/third_party/kernelsu/NOTICE`、`CONTRIBUTING.md`、`scripts/prepare_assets*.sh` 同步为「不内置 KernelSU 二进制」；
    来源仍为 GPL-2.0（运行期从官方 GitHub 获取 / 从管理器 APK 提取）；`third_party/kernelsu/source/kernel/` 源码与 COPYING 保留。
- **修复（§178）：98260 退出口 panic——同一处重启两回（pending 僵尸 + 成功收尸误清标记）**：
  根因是 `rk98260` 的 pending 僵尸标记被成功收尸误清（本应进常驻 park 却直接退出）⇒ 僵尸 reparent 给 init
  ⇒ init `wait4` 收尸 ⇒ `cleanup_timerqueue → rb_erase(stale node)` ⇒ panic 重启；App 侧三处配套：
  - **不再下发 `HOLD_MAX_S=20`**（`lib/chain98260_env.dart`）：有 pending 僵尸时它会让 park 分支 20s 后
    `_exit(0)` 把僵尸交给 init 收尸；不下发 ⇒ rk98260 默认 0（不超时退出）；
  - **成功判定改成 live reader**（`_run98260Chain`）：读到 `SUCCESS` + `ksu_load.log` 全绿即认定完成
    （`is98260LiveSuccess` / `is98260LiveFinished`，`C98260Ksu.allGreen`），**不再等 `ShizukuShell.run` 返回**
    （有 pending 僵尸时 rk98260 常驻 park，启动命令要等到 Shizuku 超时 33 分钟才返回）；`r.code == -9`
    时**不 pkill**；`FAIL` 行也立即收尾，不让失败发挂到超时；
  - **有 pending 僵尸时拒绝 `pkill -9 -x rk98260`**（`stop()` / `cleanupAfterSuccess()`）：
    解析 `rk98260_<TAG>.log` 的 `[uaf] ★ 登记 pending 僵尸 pid=…` / `僵尸保留 pid=…` / `[hold] … pending=N`
    （`hasPendingZombie` / `chain98260HasPendingZombie`）；有则保留 park、提示直接重启设备（cleanup 仍删落盘件）。
  - **资产同步**：`assets/98260/rk98260.gz` 换成 §178 修后的新二进制（解压后 1,083,752 B，md5
    `09d5ba57df75ac44b585b2b74a065236`；替换 v1.1.0 的 `5d045302…`）——pending 僵尸台账、成功收尸不再误清、
    `pending_any()` 时忽略 `HOLD_MAX_S`（双保险）；测试钉死解压长度与新日志字符串。
  - 测试：`test/chain98260_log_test.dart` 新增 §178 组（pending 僵尸识别 / `ksu.allGreen` / live 完成与成功判据 /
    grace 兜底）；`test/chain98260_env_test.dart` 断言 `HOLD_MAX_S` 不下发 + 资产是新二进制。
    文档：`docs/06-cve-2026-98260-route.md` §2 / §3 / §4.1.1 / §6 同步。
  - **真机验证（2026-12-27，MLY-AN00 / 6.12.58，干净 boot；PR #27 + PR #24 合并的 debug 包）**：
    回归型 ×3（attempt 1 直接命中、无 pending）全部通过 —— `live reader 已读到结论（44s/44s/42s）⇒ 认定完成`、
    `ksu_load.log` 全绿、`su -c id` 正常、`boot_id` 不变、无 panic；复现型 ×2（先 miss 登记 pending 僵尸，
    见 `docs/06` §4.1.2）通过 —— attempt 1 `判据未覆盖（ah=0）⇒ 不收尸` 登记 `pending 僵尸`，
    attempt 2 命中后 `[hold] ★★ 未收尸僵尸 1 个 [...] ⇒ 常驻 park`（无 `TEND`/`.done`）、
    App `live reader 已读到结论（112s/116s）`（此时 `ShizukuShell.run` 的 `sh -c` 仍存活）、
    `[clean] ⚠ 日志里有 pending 僵尸 ⇒ 拒绝 pkill rk98260`、僵尸 `Z PPid=rk98260` 未被 reparent。
    ⚠ 注意：park 期间执行 `adb usb`（adbd 重启/transport 切换）会触发同型 panic（第 5 轮 15.6 分钟后）：
    faultdetect `page_request` / `rb_erase+0x230` / `timerqueue_del+0x48`；第 6 轮同方案且**park 后不做 `adb usb`**、
    静置 20 分钟无 panic（park 存活 1145s+、`boot_id` 不变）⇒ 属外部 kill 触发面，不是 park 缺陷；
    证据见 `docs/06` §4.1.2。
- **★ KernelSU LKM 模板改为「跟本机管理器版本走」**（PR #24；替换原来「写死 v3.3.2 + 严格匹配 3.3.2/32767」）：
  - **读管理器版本**：`_queryKsuInfoShell` 一次读 `dumpsys package me.weishu.kernelsu` 的 versionName
    （`normalizeKsuVersionName` 去 Honor 的 `v` 前缀）+ versionCode（`parseKsuVersionCode`）、`pm path`、
    `uname -r` / `uname -m`、`ro.build.version.release`。
  - **按版本取官方 LKM**（`lib/ksu_lkm.dart`）：`GET https://api.github.com/repos/tiann/KernelSU/releases/tags/v<versionName>`
    → 选内核对应的 asset（`lkm-aarch64-android16-6.12_kernelsu.ko`，由 `uname -r` 的 `androidNN-a.b` 推导）
    → `browser_download_url` 下载 → `asset.digest`（sha256）有就必比。
  - **下载/上传统一校验**（`validateKsuLkmBytes`）：不是 HTML 错误页、ELF64 小端 aarch64（`e_machine=183`）、
    内含 `welcome to KernelSU version <N>` 且 **N == 当前管理器 versionCode**；不符/空/截断直接拒绝并写明原因。
  - **不自动下载**（owner）：启动只检查「本地缓存/上传」并与当前管理器版本比对；缺失或不一致 ⇒ 弹窗
    （`lib/ui/dialogs/ksu_lkm_dialog.dart`）让用户选「从 GitHub 获取（带进度条）/ 本地上传 LKM / 取消」；
    取消后再点「开始越狱」会再弹；**模板未就绪不允许开始**（按钮文案「获取 LKM 后开始」+ 原因行；`start()` 内也有守卫）。
  - **缓存按版本区分**：App 私有目录 `ksu_template/` 下文件名 `lkm_<asset>_v<ver>_c<code>.ko`；管理器升级/
    降级/重装 ⇒ key 不命中且旧缓存被清理；上传模板的 meta 记录 versionName/versionCode，管理器换版本后作废。
    设置页可看当前 LKM 版本/来源/符号表覆盖，并有「从 GitHub 获取 / 本地上传 .ko / 清除 LKM 缓存」。
  - **本地上传 LKM**：SAF `ACTION_OPEN_DOCUMENT`（MethodChannel `pickKo`，不引第三方插件、无需存储权限；上限 8MB）
    → 走同一套校验 → 存为当前模板（来源标记「本地上传」）；「清除 LKM 缓存」可回到自动获取/重新选择。
  - **syms 表自动生成**（`lib/ksu_syms.dart`，= `scripts/ksu98260_syms.py` 的 Dart 实现）：模板 `.symtab`
    的具名 UND 名单（跳过 `__kcfi_typeid_*`）+ `assets/kallsyms_6.12.58.bin.gz` → 98260 的 `syms_61258.txt`
    （保留 `_printk` 等 4 个辅助符号；当时还与内置 v3.3.2 表逐字节一致，该内置表后续已删除）；缺符号/缺 `_printk` 时 98260 预检拦截。
    64560 路线用同一 UND 解析做离线表覆盖率检查（ksupatch 默认 `/proc/kallsyms` 主路径 + `ksyms.bin.gz --table`
    兜底；离线表覆盖全部 UND ⇒ 新模板同样可 patch；v3.3.2 = 242/242）。
  - **ksud / libadbroot 从本机管理器 APK 提取**（`_deployKsuNativeLibsFromManagerApk`）：
    `pm path me.weishu.kernelsu` → APK 的 `lib/arm64-v8a/libksud.so`、`libadbroot.so`（`lib/<abi>` 目录或
    `unzip -p`）写 `/data/local/tmp/rk/{ksud_kernelsu.manager,libadbroot.so}`；校验 ELF magic + 大小；
    提取失败且管理器恰好是 v3.3.2（32767）才回退内置 gz 资产（并打日志说明）；64560 的 `_ksuUserspaceInstall`
    同样支持从 APK 提取（原来只找 nativeLibDir）。
  - **版本闸改「管理器 ↔ LKM 一致」**（`lib/ksu_version_gate.dart`）：`checkKsuManagerVersion` 只要求能读到版本
    （不再要求等于 3.3.2/32767）；`checkKsuLkmMatchesManager` 校验 LKM 内嵌 version == 管理器 versionCode；
    加载后 `checkKsuKernelInfo` 要求 `ksud debug info` 的 `version == 管理器 versionCode`（`uapi_version`
    读到即可，可选严格比对）；`version.dart` 删除 `kKsuManagerVersion/kKsuManagerVersionCode/kKsuKernelVersion/
    kKsuUapiVersion`（当时还保留过内置兜底常量 `kKsuBundledTemplate*`，后续按「移除内置 LKM」条目已删除）。
  - **两条路线都走新逻辑**：`_run64560Env` 部署 `ksu_template.ko` 用运行期模板；`_deploy98260Assets` 的
    ksu-template/syms 用运行期结果、ksud/libadbroot 用管理器 APK 提取；`k98260Assets` 增加 `source` 字段
    （bundled/template/syms/managerApk）；内置 `assets/ksu_template.ko(.gz)` / `assets/98260/syms_61258.txt` /
    `ksud_kernelsu.manager.gz` / `libadbroot.so.gz` 当时保留为 v3.3.2 兜底/测试种子（后续已删除，见顶部条目）。
  - **保留 v3.3.2 适配记录**：v3.3.2 官方模板参考哈希（SHA256 `88dfa463…`、472256 B、242 UND、UAPI 7；内置资产后续已删除）、
    `third_party/kernelsu/source/kernel/` v3.3.2 源码、`scripts/ksu98260_syms.py`、`prepare_assets*.sh`、
    `shell_su_adb_only:0` / `ml2` 多参数等不变（详见 `docs/07-ksu-332-adaptation.md`）。
  - **测试/文档**：新增 `test/ksu_lkm_test.dart`（资产名 / release 解析 / 校验 / 本机 loopback 下载+digest /
    按版本缓存与上传存储）、`test/ksu_syms_test.dart`（UND 解析 / 离线表 / 生成表与旧内置表一致 / 缺符号 /
    覆盖率；后续改用合成 ELF 夹具）、`test/ksu_template_state_test.dart`（就绪闸 / 弹窗条件 / 98260 syms 要求；
    内置兜底条件测试后续已删）；
    更新 `test/ksu_params_test.dart`、`test/ksu_version_gate_test.dart`、`test/chain98260_env_test.dart`；
    文档 `README.md`、`docs/06`、`docs/07`、`docs/01`、`docs/02`、`CHANGELOG.md`；`flutter test` 189/189 通过、
    `flutter analyze` 无 error。
- **资产部署改为 md5 比对**（修真机发现的隐患）：64560 `_run64560Env` 与 98260 `_deploy98260Assets` 原来只比较
  `wc -c` 大小就跳过写入；而旧/新 `ml2` 未压缩大小同为 645760 B（内容不同）⇒ 新 ml2 会被跳过、设备留旧二进制。
  现在 Dart 侧用 `package:crypto` 的 `md5` 算最终字节（含解压 / module.ko 改名与别名改写），设备侧
  `md5sum | cut -c1-32` 比对；不一致打印 `内容有变化（md5 old → new）⇒ 重写`。`pubspec.yaml` 加 `crypto: ^3.0.3`。
- **真机验证（2026-12-26，MLY-AN00 / 6.12.58，98260 路线）**：旧「写死 v3.3.2」流程下全部通过 —— 管理器升级
  v3.3.2（32767）后，版本严格预检 `[pre] ✓ …一致`、资产 md5 比对生效、
  `KSU_FINIT ok=1 params=[allow_shell=1 force_feature=shell_su_adb_only:0]`、`PATCHED=242 MISSING=0`、
  `su -c id` = `u:r:ksu:s0`、`ksud debug info` version 32767 / uapi 7、`ksud feature get shell_su_adb_only`
  Value 0 + `Forced: by boot config`、管理器设置页「此功能已被启动配置强制指定」；
  详见 `docs/07-ksu-332-adaptation.md`（证据：`/data/local/tmp/rk/ksu_load.log`、`rk98260_p1226_221343.log`）。
  **新流程真机验证（2026-12-27，MLY-AN00 / 6.12.58，98260 路线，干净 boot）✅**：首次无缓存启动弹窗（取消后
  再点开始再弹）、GitHub 获取进度条 + 校验 + 缓存命中、管理器与缓存不一致弹窗 + 旧缓存清理、SAF 本地上传、
  syms 242 UND/245 行、ksud/libadbroot 从管理器 APK 提取（md5 `76f80f27…` / `dcbc30e5…`）、98260 attempt 1 命中（43s）、
  `PATCHED=242 MISSING=0`、`su -c id` = `u:r:ksu:s0`、`ksud debug info` version 32767 / uapi 7、
  `shell_su_adb_only` = 0 `Forced: by boot config`；真机发现并修复：GitHub API 漏 `/tags/`（404）与建议卡不刷新；
  另验了管理器降级/升级（§13.3）：`3.3.2 → 3.3.1`（root `pm install -r -d` 无损降级，`adb install -d` 对非 debuggable 包无效）
  App 识别「管理器 v3.3.1（32680）与已上传的 LKM 不一致」并清旧模板、下载 3.3.1 LKM（404928 B / sha `7e25d684…` /
  syms 225 UND+1=226 行）就绪；升级回 3.3.2 后同样检测不一致并重新获取 3.3.2（3.3.1 内核侧未在真机验证，
  需干净 boot 重载模块）；详见 `docs/07-ksu-332-adaptation.md` §13.2–§13.3。

- **文档：README 重写为两条 CVE 路线（CVE-2026-64560 / CVE-2026-98260）**：顶部说明、关键指标、§1 它做什么、
  §2 环境要求、§4 使用要点、§5 已知限制、§6 适配其他内核、资产表与依赖来源都按两条路线并列写清
  —— 64560 八阶段链 vs 98260 ONE_SHOT 一发全链；补齐 98260 的干净 boot（Enforcing / load ≤ 25 / 无 kernelsu）、
  运行期不能 adb 轮询/不 spawn shell、只验证过 6.12.58 镜像、`ATTEMPTS=30`、KSU 两枚开关、默认不自动跳 KernelSU、
  资产 9 件（状态条 `n/9`，修正原 `n/8`）、共享温度闸等；`assets/98260/` 各资产（rk98260 / rk98260_run.sh /
  rk98260_kopatch / tiny / syms_61258.txt / ksud_kernelsu.manager / libadbroot.so）与依赖来源逐条说明。
  KernelSU 版本按当前 main 的 v3.3.1 写；纯文档，不改代码。
- **修复：日志面板气泡判断 / 实时响应（两态气泡：灰「回到底部 ↓」/ 绿「新日志 ↓」）**：原来只要不在底部
  就一直显示「新日志 ↓」气泡（并没有判断是否真有新日志到达），而且 `_logFollow` 只在 chain 通知时更新、
  滚轮动了不更新（离开底部显示慢、回到底部消失慢）。现在不在底部始终显示气泡，分两态：只是上翻、没有
  新日志 ⇒ 灰「回到底部 ↓」；离开底部之后有新日志到达 ⇒ 用原来的绿「新日志 ↓」气泡。点气泡（两种状态
  一样）滚到底、恢复自动跟随并清未读；用户手动滚回底部也恢复跟随并清标记。新增 `ScrollController` 监听：
  每次滚动实时用 `logIsAtBottom` 更新，离开底部立刻显示、回到底部立刻隐藏，仅在可见状态变化时 `setState`
  （`LogFollowState.onScroll` 返回是否变化）；`_pendingFollowJump` 防止新日志撑高内容时被误判成上翻。
  贴底 ⇒ 新日志自动跟随、上翻 ⇒ 停住不动的终端式行为不变。补单测 `test/log_scroll_test.dart`（`LogFollowState`
  的到底 / 离开 / 无新日志灰态 / 有新日志绿态 / 滚回底部 / 点气泡 / 基准更新等 13 条）；`flutter test` 全绿、
  `flutter analyze` 无 error。
- **修复：98260 路线没有过温度闸；温度闸改为两条路线共用的统一预检**：`_cooldownGate()` 移到共享的
  `_preflight()` 末尾调用一次（env 预检，两条路线都会走到，与 `requireManager` 无关），**预检通过后才开始跑链**；
  删掉链内调用（`_run98260Chain` 以及 64560 的 `_run64560Permissive` / `_run64560Phase1` / `_run64560Phase2`，
  含 `relaxed` 参数与宽松档逻辑）。用户档位 `optTempGate` 默认 normal —— >44.0°C 每 10s 一轮、最多 3 分钟，
  等满仍 >55.0°C 放弃（`_stop` + `lastError` 文案不变；env 阶段标 failed「温度闸未通过（机身过热）」，不启动链）；
  `[temp]` 日志 / `health['T']` 更新照旧。98260 预检通过后、启动 `rk98260` 前仍打印开跑温度日志：
  `[98260] 开跑温度 xx.x°C（<zone>，来源 /sys/class/thermal/thermal_zone0/temp）`（直读 sysfs，不 spawn）。
- **整理（纯重命名，不改行为）**：64560 路线 `_run*` 方法名统一加 `64560` 前缀，与 98260 路线对称：
  `_run64560Env` / `_run64560Permissive` / `_run64560Probe` / `_run64560Phase1` / `_run64560Phase2` /
  `_run64560Root` / `_run64560Ksu` / `_run64560Verify`（含调用点、注释与文档里的提及）。
- **测试**：新增 `test/temp_gate_test.dart`（四档数值与等待时长 / `fromIdx` 越界回退 / `tempGateStep` 与 `tempGateAbort`
  边界 / `tempTier` 分档 / 98260 开跑温度日志格式）；`flutter test` 全绿、`flutter analyze` 无 error。
  文档：`docs/02-architecture.md` §8、`docs/06-cve-2026-98260-route.md`、`README.md` 同步「温度闸是两条路线共用的统一预检、预检通过后才开始跑链」设计。


## v1.1.0 — 2026-12-26 — CVE-2026-98260 独立路线 · 64560 优化与延迟 panic 修复 · 日志与设置页改进

- **★ 新增：CVE-2026-98260 独立路线（`选项 → 路线` 可切 64560 / 98260）**（#17）：
  ONE_SHOT 一发全链 —— 一次 UAF → `uid0 + enforce=0 + cap16` → 当场 slide → 自研 `rk98260_kopatch`
  给 KSU 模板打补丁 → `finit(KernelSU)` → `ksud` 子命令一套（install / feature / post-fs-data /
  services / boot-completed / sepolicy / resetprop / initrc）→ `su` 验证。
  路线资产 9 件全自研（`rk98260` / `rk98260_run.sh` / `rk98260_kopatch` / `tiny` / `module.ko` /
  `ksu-template.ko` / `syms_61258.txt` / `ksud_kernelsu.manager` / `libadbroot.so`，不再依赖第三方链代码）；
  两枚开关「加载 KernelSU」（`KSU_ENABLE`）与「启用 su」（`SU_ENABLE`）；不自动跳 KernelSU 管理器。
  真机 5/5 个 boot 全链成功（attempt 1/30），`su -c id` → `uid=0(root) context=u:r:ksu:s0`。
- **新增：64560 载荷优化（assets 重编：`x645` / `pc` / `ksupatch`）**（#16）：
  落地判据 `is_landed_node`、mode4 `node+0x20=0`、drain `min_drain=4500`、pc bit16 口径
  `((cred+0x40)>>16)&1`、ksupatch vermagic 改写 + SHN_XINDEX；真机全链验证通过。
- **修复：64560 命中后 5–9 分钟延迟 panic（issue #14）**（#22）：
  mode3 哑节点终止链 `P645_PTRW_TERM`（默认开，`=0` 可回滚）—— 值节点改挂同一 cred 的全零 cap 区
  （`C=cred+0x30`）当哑节点，`rb_next` 停在 C、`leftmost=NULL` 收尾，不进 `____rb_erase_color`、
  不解引用野指针；真机命中后观测 38 分钟无 panic（`boot_id` 不变、`uptime` 连续）。
- **修复：冷启阶段停在 1/5**（#20）：选项读取异步导致的阶段竞态（`_optionsLoaded` 门控 /
  `_stage` 空安全 / 读完选项重探）。
- **改进：日志终端式自动滚动**（#20）：只有贴底才自动跟随，上翻停住并显示「新日志 ↓」按钮
  （点回底部恢复跟随）。
- **改进：设置页**（#19）：温度闸强度改下拉框（与开关同一行）；新增「启动时检查软件更新」开关；
  更新弹窗新增「不再提醒」复选框；补回手动「检查更新」入口。
- **改进：开跑前就绪度检测**（#15）：tracefs / 事件 / 内存就绪才开打（可整项关闭，最多等 60s 滑杆 0–180）；
  温度闸补「关闭」档。
- **重构：`lib/main.dart` 按职责拆分（2344→343 行）**（#21）：`update_controller` + `ui/*` +
  `ui/dialogs/*`（纯搬运不改行为）。

以下为各 PR 的详细记录（按合入时间倒序）：

### 64560 延迟 panic 修复（issue #14：mode3 哑节点终止链 `P645_PTRW_TERM`）— 2026-12-25

- **issue #14「命中后 5–9 分钟必炸」已修**：`exploit_64560_arw.c` mode 3 的指针写（phase2 cap_effective）
  原来把值节点挂 `cred+0x40`（别人内存）—— 收尸 `cleanup_timerqueue()` 的 `rb_next(node)` 停在 C
  （`*(C+0x10)=cap_ambient=0`）⇒ 第二轮擦的是 cred 内存（`tmp=0`/`child=cap_bset=0` ⇒
  `rebalance=parent` 进 `____rb_erase_color`，乱读乱写 + `head->rb_leftmost` 残留）⇒ 5–9 分钟后 panic。
  **修法**：新开关 `P645_PTRW_TERM`（默认 1；`=0` 一行回滚）—— 把值节点改成 **同一 cred 的全零 cap 区**
  （`C = parent-8 = cred+0x30`：`C+8=cap_permitted=0`、`C+0x10=cap_effective=0` 且正好是写目标）当哑节点：
  `rb_next` 停在 C → 擦 #1 写 `cap_effective=C` / `cap_inheritable=P`（child≠0 ⇒ rebalance=NULL）→
  擦 #2 时 `C->rb_left` 已自指 ⇒ 走「只有左子」分支（rebalance=NULL，写保住）→ `rb_next(C)` 父链 walk
  到 `cap_permitted=0` 得 NULL ⇒ **`leftmost=NULL`**，收尸循环收尾。
  只认老配方形状（`g_mode==3 && child==parent+8`）；`P645_MODE=4` 零写与 ring/ARW 路线**一行不动**。
  日志：`ptrw_term try parent=… -> child=…`、`fake_node … ptrw_term=<0|1>`。
- **真机验证（2026-12-25，MLY-AN00 / 6.12.58，boot `518c59a1…`）**：phase2 **try0 直接命中**
  ——`ptrw_term try parent=0xffffff882935bc38 -> child=0xffffff882935bc30`；
  `CAPEFF_OK idx=6 CapEff=ffffff882935bc30 CapPrm=0000000000000000 uid=2000 fsuid=2000`（落点与推导逐字一致：
  `cap_effective=cred+0x30`、`cap_permitted` 未动）→ `AFTER_MOD uid=0 euid=0 CapEff=ffffffffffffffff` /
  `ROOT_OK idx=6 pid=11582` / `/sys/module/pwn4` → KSU：`PATCH_RC=0` `LOAD_RC=0` `KSU_MODS=1` →
  `su -c id` = `uid=0(root) … u:r:ksu:s0`，`getenforce`=Enforcing；**观测 30 分钟 `boot_id` 未变、
  `uptime` 连续**（无延迟 panic）。详见 `docs/05-64560-align.md` §8。
  （另：本轮也撞到一次历史已知的 shot panic：attempt#1 的 phase1 mode4 在 `v8_reaping` 崩
  `sreason=null_pointer` = **回收没抢到页**，与本 PR 无关，属 `docs/04-benchmark.md` 的 ~19%/shot 面。）
- **资产重编**：`assets/x645`（md5 `45dcf4e9…`，872232B / `x645.gz` `40e91c83…`）
  （WSL `aarch64-linux-gnu-gcc 11.4.0 -O2 -static -pthread`；先核过：旧源码重编 == 旧资产 `ef383fe2…` 逐字节一致）。
  `test/payload_assets_test.dart` 新增 3 个锚点拦截「源码改了、assets 还是旧构建」：
  `P645_PTRW_TERM` / `ptrw_term %s parent=%#llx -> child=%#llx` / `ptrw_term=`。

### CVE-2026-98260 独立路线（ONE_SHOT 一发全链，可在选项切换）— 2026-12-25

- **§177：98260 线改名 + 全自研 + KSU 用户态收尾开关（2026-12-25 晚）**：
  · 改名：`mr_clone.p5h`→`rk98260`（md5 `5d045302…`）、`cabB`→`rk98260_run.sh`、`ko_patch`→`rk98260_kopatch`
    （自研，md5 `52131c16…`，`throne_patch` 砍掉）；设备资产全部收在 `/data/local/tmp/rk/`（不再用 `magic/`）；
    日志改名 `rk98260_<TAG>.log` / `_h.log` / `.done`；`third_party/magicroot` 与 AGPL 声明删除。
  · KSU 段：`KSU_MODE=install`（默认）→ 固定全套 ksud 子命令（install → feature load → post-fs-data → services →
    boot-completed → sepolicy apply → resetprop → initrc refresh → su），**不做 am force-stop/am start 管理器 ⇒ 不自动跳 KSU**；
    `KSU_MODE=late-load` 回旧行为（A/B）。env：`KSU_ENABLE=0` 跳过整段；`SU_ENABLE=0` 不做 su 验证 + `ksud feature set su_compat 0`；
    `KSU_FORCE_FEATURES="su_compat:1,adb_root:1"` 拼进 finit params 的 `force_feature=`（默认空）。
  · App 侧：两枚开关 env 定为 `KSU_ENABLE=0` / `SU_ENABLE=0`（默认都不下发）；解析器按新 `ksu_load.log` 格式更新
    （`KSU_MODE`/步 RC/`SU_ENABLE=0`），新增失败归因 `ksu-steps`；旧格式日志仍兼容。
  · 真机 P382–P385 验证（§177 文档）：默认全步骤 RC=0、su `u:r:ksu:s0`、**前台仍是 rootkit app 不跳 KSU**；
    `SU_ENABLE=0` 正常、`KSU_ENABLE=0` 整段没跑、`KSU_FORCE_FEATURES=su_compat:0` 无 /system/bin/su。
- **新增「98260 路线」（独立路线，不替换 64560 链）**：`选项 → 路线` 切 `64560`（默认）/ `98260`。
  98260 在**一次 UAF** 里同时拿到 uid0 + enforce=0 + cap_effective bit16（ONE_SHOT），随后当场算 slide →
  `rk98260_kopatch` 给 KSU 模板打补丁 → finit(module.ko) → finit(ksu_ready.ko) → **ksud 子命令全套**
  （§177 默认 `KSU_MODE=install`：install/feature/post-fs-data/services/boot-completed/sepolicy/resetprop/initrc/su；
  不调 late-load ⇒ 不重启管理器 ⇒ 不自动跳 KSU）→ `su = u:r:ksu:s0`。
  阶段：`env → ①触发 UAF·抢页 → ②uid0+enforce=0+cap16 → ③slide/ko_patch/KSU/ksud → ④su 验证`；
  64560 的 8 阶段链保持原样、可随时切回（默认就是 64560）。详见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md)。
  - 设备侧命令与 host 端验证过的 shot 脚本逐字等价（§177 `rk98260_shot_wsl.sh` / 之前 `s174_chain_wsl.sh` 的 BASE + `ONE_SHOT=1 CHAIN_CAP=0`
    `ATTEMPTS=30 MR_TIMEOUT=1800 STOP_ON_KSU=1 TRIPLE_COUNT=1 HALF_FALLBACK_AH=1 SLAB_MIN_MINE=28`
    `FINIT_KO=/data/local/tmp/rk/module.ko PURITY_MIN=0`）。
  - **开跑前 `rm -f ksu_load.log finit.log ksu_ready.ko`**：rk98260 用 `O_APPEND` 打开前两个 log，
    不清会把上一次的 `KSU_FINIT ok=1` / `SU_ID_RC=0` 混进本次解析（假成功）。
  - **运行期不 spawn 任何 shell**（§176：命中后被外来进程的 `mm_page_alloc` 抢走目标页 8/8 ⇒ cap16=0）：
    98260 路线把 20s 心跳（点屏/健康探针）改成只刷 UI；进度用 `dart:io` 直读 `rk98260_<TAG>.log` 做增量 tail
    （`_C98260LiveReader`，读不到 EACCES 就等结束再解析）；结束后才 shell `cat` 三份日志。
  - 资产（9 件，§177 全部落 `/data/local/tmp/rk/`）：`rk98260`（md5 `5d045302…`）、`rk98260_run.sh`、
    `rk98260_kopatch`（自研 kopatch，md5 `52131c16…`）、`tiny`、`module.ko`（FINIT_KO）、
    `ksu-template.ko`（**复用** `assets/ksu_template.ko.gz`）、`syms_61258.txt`、`ksud_kernelsu.manager`、
    `libadbroot.so`；部署时大小一致就跳过写入。
  - 日志解析器 `lib/chain98260_log.dart`（纯 Dart）：attempt 级（`page_freed`/order/rearm/half/foreign
    `[judge] got 来自`/`enforce after reap`/`cap16`/`SELF FOUR ZERO`/达成|未成）+ KSU 级（`KSU_SLIDE` →
    `PATCHED/MISSING/REPAIRED` → `KO_PATCH_RC` → `KSU_FINIT`（含 `params=[…]`）→ `KSU_MODS` →
    `KSU_MODE=install|late-load` / `SU_ENABLE=0|1` / `KSU_STEPS=…` → 子命令逐步 `KSU_*_RC`（install/feature/pfd/svc/bc/
    sepolicy/resetprop/initrc）或 `KSU_LATE_RC` → `kernelsu … Live` → su id/`SU_ID_RC`/`SU_CTX_RC`
    （`SU_ENABLE=0` 时是 `KSU_SUCOMPAT_SET0_RC` + `SU_ENABLE=0`，不做 su 验证））+ `finit.log`；
    失败归因 13 类（miss/foreign/half/cap16/enforce/ksu-slide/ksu-patch/ksu-finit/ksu-mods/ksu-steps/ksu-late/su/running）
    并各自给可操作建议；`errno=17 EEXIST` 当幂等成功；旧格式（无 KSU_MODE/steps）日志仍按 `KSU_LATE_RC` 兼容。
  - env 阶段前置检查：不支持的内核（`lookupKernel` 不命中）直接拦；Permissive 残留 / load>25 / 已有 kernelsu 打警告。
  - 选项里 98260 下隐藏 64560 专属的「参数集（PRE_PIPES）」并改显示固定参数说明；状态条最前面新增
    `CVE-2026-64560` / `CVE-2026-98260` 胶囊（**状态监控里直接显示当前用的 CVE 号**；`ChainRoute.cve`）、
    `load` 胶囊；资产计数按路线 `n/9`；选项→路线的说明也带 CVE 编号。
- **第三方许可（§177 起）**：98260 线改为**全自研**（`rk98260` / `rk98260_kopatch`），**不再依赖 MagicRoot** ——
  `third_party/magicroot/` 与 `assets/third_party/magicroot/`（AGPL 声明）已删；
  `ksud_kernelsu.manager` + `libadbroot.so` 归 KernelSU（GPL-2.0，复用 `third_party/kernelsu/` 的声明）。
- **新增离线单测**：`test/chain98260_env_test.dart`（env 无重复键 / §176 参数钉死 / 启动命令 / 资产真实存在且 pubspec 已声明）、
  `test/chain98260_log_test.dart`（P373 成功全字段 + P375 foreign+half + P363 cap16 + KSU 7 种失败 + 增量/截断）、
  `test/chain_route_test.dart`（64560↔98260 切换/标题/阶段数、失败建议文案、CVE 标签、KSU 两枚开关）；
  `flutter test` 全绿，`flutter analyze` 无 error。
- **状态监控显示当前路线的 CVE 号（真机确认）**：状态条最前面的胶囊 `CVE-2026-64560` / `CVE-2026-98260`
  （只显示 CVE 号——`CVE-2026-98260` 本身就说明了路线，去掉了多余的「路线 98260 ·」前缀；`ChainRoute.cve`）；
  选项→路线说明同样带 CVE 号。真机 UI dump：`CVE-2026-98260`（切 64560 后 `CVE-2026-64560`）。
- **「自动跳转 KernelSU」根因调查（§177 已按主人定稿解决：默认 `KSU_MODE=install` 走子命令全套，不重启管理器）**：KernelSU v3.3.1
  `userspace/ksud/src/late_load.rs:135-147` 第 14 步固定 `am force-stop <package_name>` +
  `am start -n <package_name>/me.weishu.kernelsu.ui.MainActivity`（重启管理器拿新 ksu fd）；我们传的
  `--package-name me.weishu.kernelsu` 就是它；`--package-name` 有默认值（`KSU_PACKAGE_NAME`）不传也会跳；
  64560 不跳是因为它走 `ksupatch+ml2+libksud.so install`、不调 ksud late-load。A/B/C/D 方案与证据见
  [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) §9。
- **设置页只加工两枚 KSU 开关（主人定稿；§177 env 已定稿 `KSU_ENABLE` / `SU_ENABLE`）**：
  · **「加载 KernelSU」总开关**（默认开；`optKsuEnable`，env `KSU_ENABLE=0`）：关 ⇒ 跳过整个 KSU 段，只做 ONE_SHOT 的
    uid0+enforce=0+cap16（`ksu`/`verify` 阶段标 **skipped 未启用**；成功状态 **「已越狱（uid0）」**，不是 su 可用）。
  · **「启用 su（su_compat）」开关**（默认开；`optSuEnable`，§177 定稿 env `SU_ENABLE=0`）：关 ⇒ rk98260 不做 su 验证
    并 `ksud feature set su_compat 0`；KernelSU 模块照常加载、其余 KSU 初始化照跑
    （成功状态 **「已越狱 + KSU 模块已加载（未启用 su）」**）。
  · 其它子命令 / feature **不单独做开关**（§177：固定全套子命令，等价 late-load 全套但不从 ksud 走最后的 `am start`
    管理器 ⇒ 不自动跳 KSU）；「KSU 初始化步骤（自定义）」9 项组、其它 feature 开关、KSU 子命令开关**均不做**。
    `KSU_MODE=install`（默认）/ `KSU_FORCE_FEATURES`（默认空）本 App 不设，用默认。详见 docs/06 §9.3。
- 真机补充：不同 boot（`685e347e` / `10cc0806`）98260 各一发成功（2/2）；安装 APK 时 Honor 会弹
  **指纹验证**（不按/超时 = `User rejected permissions`）；`pm install` 在刚 push 完又 panic 重启后可能报
  `Failed to parse APK`（设备上文件 md5 不符）→ 重 push 并校 md5 即可。
- **真机验证（2026-12-25，HONOR MLY-AN00，boot `685e347e`，debug APK v1.0.18-debug，Shizuku-Next 14.0.35-next）：✅ attempt 1/30 一发全链成功**：
  UI 切 98260 → 点开始 → `[98260] shell rc=0（96s）`；cab 日志 `page_freed=1 pfn=0xaeead4 order=1` → `enforce after reap=0`
  → `cap16=1` → `SELF FOUR ZERO` → `attempt 1 达成` → `STOP_ON_KSU`；ksu_load.log：`KSU_SLIDE slide=0x1316000000` →
  `PATCHED=226 MISSING=0 REPAIRED=0` → `KO_PATCH_RC=0` → `KSU_FINIT ok=1` → `KSU_MODS=1` → `KSU_LATE_RC=0` →
  `kernelsu Live` → `su -c id` = `uid=0(root) … context=u:r:ksu:s0`。App 侧：8 件资产 7 件同大小跳过、`ko_patch` 被重写（旧 7992B→16KB 的 NDK 构建）；
  实时进度 3 条（dart:io 直读生效）；无失败误报；成功后弹「越狱成功」窗口；二次点击走 alreadyRooted 短路；切回 64560 UI 正常（0/8、资产 4/4）。
  卡点：重启后 BFU 锁屏时 `adb/pm install` 报 `INSTALL_FAILED_ABORTED: User rejected permissions`（解锁后正常）；重启后需在 Shizuku app 里手动点「启动」。
  详见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) §7。
- **未做**：`CAB_WATCHDOG=1` 的 foreign 对照（可选）；64560 路线整链回归（只做了 UI 切回检查；PR #16 的资产对齐另测）。

### 日志改成终端式自动滚动（贴底才跟随）；冷启探测等选项读完 — 2026-12-25

- **日志改成终端式自动滚动**：`_onChange` 不再每次通知都 `jumpTo(maxScrollExtent)`，
  只在新日志到达前**已贴底**（`logIsAtBottom(pixels, max)`，阈 24px）时才跟随；
  用户往上翻 → 停住不动，并显示一颗「新日志 ↓」按钮（点它回底部并恢复自动跟随）；
  首次显示仍滚到底。之前往上翻看日志时会被每次通知拽回底部。
- **冷启竞态：`detectStatus()` 等选项读完再探**（选项读取是异步的）：
  `loadOptions()` 走通道读 App 私有 SharedPreferences，而启动时的探测可能在它之前就跑
  （`initState` 里的轮询/授权回调都会触发）——那时各开关还是默认值，探出来的结论（哪些阶段
  可跳过、是否已越狱）不可信。修：`RootChain._optionsLoaded` 门控（未读完 `detectStatus()`
  直接返回）、`_bootOptions()` 读完选项后重置重探一次、`_stage()` 对阶段表里没有的 id 空安全忽略。
  注：98260 路线上「冷启阶段停在 1/5」（`opt.route` 读到之前用默认路线探）是同一竞态的路线侧
  表现，依赖 `ChainRoute`（只在 PR #17 分支），那部分留在 PR #17。
- **新增单测** `test/log_scroll_test.dart`（`logIsAtBottom` 纯函数 6 条）+
  `test/chain_boot_options_test.dart`（选项未读时 `detectStatus()` 空操作 3 条）。

### 64560 优化合入（P1-9 / P1-11 / P1-10；assets 重编 + 真机验证）— 2026-12-24

- **资产重编：把 64560 的离线优化真正合进 APK（之前只停在「源码 + `.new`」）**
  `assets/{x645,pc,ksupatch}` 之前都是十月的旧构建，而 lab 源码已经改了三处；
  用 `scripts/prepare_assets.sh` 重编 + gzip。详表见 [`docs/05-64560-align.md`](docs/05-64560-align.md)。
  · **x645 ← `exploit_64560_arw.c`（App 真正跑的载荷），不是 `exploit_64560.c`**：
    上一轮 P1-11 的 4 项全改在 `exploit_64560.c` 上，但 `prepare_assets.sh` 编 x645 用的是
    `exploit_64560_arw.c` ⇒ 那 4 项里只有「selinux base-7 默认」在 arw 中本来就存在。
    本轮把剩下 3 项移植到 arw 再编进 x645：
    ① 落地判据改成 `is_landed_node(v,q)`（内核指针区间 + `(v&0xfff)==(q&0xfff)` 同页自证 +
    `(q%0x100)==0x78` 槽偏移），替换 7 处扫描（`scan_pipes` / `scan_v8` 的 pipe·pipe2·sock /
    `anon2_scan` / anon LEAK / `spray_worker` LEAK）。旧 `(v&0xfff)==(q&0xfff)` 把 4K 页内
    任意 8 字节偏移都算 LEAK（假阳性）。
    ③ mode4 的 `node+0x20`（`ctmr->head`）从 `0x4141414141414141` 改 `0`（`fill_fake_page` /
    `uhid_spray` / `build_uhid_ev`）—— 非 0 时 `posix_cpu_timer_del` 会解引用野指针。
    ④ drain 判据补 `min_drain`：新增 `DRAIN_SLACK 320` / `g_min_drain_ms=4500` / `g_baseline_active` /
    `P645_MIN_DRAIN_MS`（设 0 可关掉下限）；**运行时行为变化**：drain 至少等满 4500ms 才早退，
    单发略久（`P645_DRAIN_WAIT_MS` 25000 仍是上限）。
    md5：旧 `54141c77…`（867800B）→ 新 `ef383fe2…`（868040B）。
  · **pc ← `probe_cand.c`**：P1-9 的 bit16 公式 `((cred+0x40)>>16)&1` 进资产；同时**撤掉**
    上一轮加的 `force_feature=adb_root:1`（见下条）。旧 `292b72d9…` → 新 `d1b7bc51…`。
  · **ksupatch ← `ksupatch.c`**：P1-10 的 vermagic 改写 + SHN_XINDEX + `--release` 进资产；
    host 实测 `ksu_template.ko` → `225/225 patched, missing=0`、
    `VERMAGIC=6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k …`；旧 `a5eabfa2…` → 新 `10f38ea1…`。
  · `koquery` / `ml2.gz` / `module.ko` / `ksu_template.ko.gz` 源码没变，重编后只差 build-id 或
    GCC 补丁版本串 ⇒ **保留旧资产**，不引入字节噪声。
- **`scripts/prepare_assets.sh` 支持 `LAB=` 覆盖**：原来的 `LAB=../cve-2026-64560` 在 git worktree
  布局里不存在，改成 `LAB=${LAB:-../cve-2026-64560}`；并注明 x645 的来源与 P1-11 已合入。
- **不给 `ml2` 传 `force_feature=adb_root:1`**：`modload.c` 只把 `argv[2]` 当 `finit_module` 的
  uargs，`argv[3]` 直接被丢弃 ⇒ 那是空操作。`chain.dart` 保持 `allow_shell=1`（不塞失效写法），
  `probe_cand.c` 那一处也撤回并加注释。KSU 3.3.1 的 `force_feature=shell_su_adb_only:0` 属
  KSU 版本迭代那条线，本轮不动。
- **新增 `test/payload_assets_test.dart`**：解 `assets/*.gz` 断言「只有新源码才编得出来」的锚点串
  （x645 的 `P645_MIN_DRAIN_MS`、ksupatch 的 `xindex_repaired=` / `--release`、pc 不含 `force_feature`）
  —— 防「源码改了、assets 还是旧构建」这类假象重演。`flutter test` 101/101 通过；`flutter analyze` 49 条既有告警（无 error）。
- **真机验证（2026-12-24，MLY-AN00 / 6.12.58，boot `eda7cd13`）全链通**：
  permissive try1 命中（`LEAK_ORACLE off=0xc78`、`v8_drain drained=1 wait=7908ms`）→ pc 14 候选
  （`bit16 == ((cred+0x40)>>16)&1` 14/14 全对）→ phase1 try2 命中 `CAPBND_ZERO idx=13`
  → phase2 try3 命中 `CAPEFF_OK` → `TRYLOAD ret=0` / `AFTER_MOD uid=0` / `ROOT_OK` →
  ksupatch `225/225 patched, missing=0` + `VERMAGIC=6.12.58-…`（默认读 osrelease）+ ml2 `finit ret=0`
  → `kernelsu` 在 `/proc/modules`、`su -c id` → `u:r:ksu:s0`。三次命中的槽偏移均 `%0x100==0x78`，
  `min_drain` 生效（wait 5111/7759/7908ms ≥ 4500），命中后 10+ 分钟无重启（boot_id 未变）。
  详见 `docs/05-64560-align.md` §6。新发现（不阻塞本 PR）：probe_cand 的 `try_load_ksu` 没先
  `echo 0 > kptr_restrict`（本机 `kptr_restrict=2`）⇒ 候选自加载 KSU 走不通，App 的 ⑥ 会等 24s
  后回退 root-shell 路径（能过）；`try_load_ksu` 里 `… | tail -4; echo PATCH_RC=$?` 的 `$?` 是
  `tail` 的，恒 0（不可当判据）。

## v1.0.18 — 2026-11-17 — BKQ-AN10 适配修复
- **★ 修 `permissive` 阶段「判据通过但内核零写入」（关键 bug）**：
  载荷构造 `fake_node` 时读的是 `P645_LEFT`（符号 `g_left_arg`，配置结构 `+0xA8`），
  而 `P645_FORCE_LEFT`（`g_force_left`）要更晚一步才回填进同一个字段 —— 但 `fake_node …`
  打印与 `WARN mode4 left==0` 判断都发生在回填**之前**。App 之前只传 `P645_FORCE_LEFT`，
  `fake_node.left` 就可能是 `0`，`mode=4` 走 `rb_left == 0` 的 case1 分支
  ⇒ **race 命中、判据成立，但 `rb_erase` 不产生任何写**。
  （回填只在 `g_is_stage_child != 0` 时走，且 `g_force_left` 为 0 时会兜底成
  `0xffffff8049fe7a60` = `selinux_state` 别名本体、不是 −7 的落点 ⇒ 永远别省 `P645_FORCE_LEFT`。）
  现场特征（stderr，容易被误读成"命中率低"）：
  ```
  fake_node mode=4 parent=0 child=0 left=0 ...
  WARN mode4 left==0 -> rb_left=0 (case1, 无写入!)
  ```
  修复：env 同时下发 `P645_LEFT` 与 `P645_FORCE_LEFT`（值相同，均为 `calib.selinuxZeroTargetHex`）。
  实测（HONOR BKQ-AN10 / 6.12.58，同一发参数）：
  · 修复前：`stage_done st=0 try=0..5 leak=0`，`getenforce` 始终 `Enforcing`
  · 修复后：`leak=0xffffff89ad031078`、`stage_all_done`、`getenforce` → **Permissive**（try=0 即落地）
- **新增已验证机型记录：HONOR BKQ-AN10（Magic8 Pro）**
  内核构建号 `6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k` 与 MLY-AN00 条目**逐字符一致**，
  因此 `physBase=0xC7800000` / `selinuxStateOffset=0x27D7A60` 可直接复用；
  `selinuxZeroTargetHex=0xffffff8049fe7a59` 与实测日志吻合。
  整链实测通过：`permissive → 候选捕获(14 cred，5 个 bit16=1) → 零写 cap_bset(CapBnd=0)
  → 指针写 cap_effective(CapEff=0xffffffffffffffff, Uid=0) → ksupatch(225/225 符号, miss=0)
  → ml2(finit ret=0) → su -c id 返回 context=u:r:ksu:s0`。
  补充实测事实（供后续机型参考）：
  · 6.12 的 `struct cred` slab objsize = **192**（6.6 为 184），但 **caps 偏移与 6.6 相同**
    （`cap_permitted@0x38` / `cap_effective@0x40` / `cap_bset@0x48`）——差异在尾部，改 cred 偏移是错的方向
  · 本机型 `mm_struct` = `0x4c0`(1216)、`file_operations` = `ioctl@0x50 / open@0x68 / release@0x78`
  · permissive 生效后 `kmem_cache_alloc` tracepoint id 与 `/sys/kernel/btf/vmlinux` 才变为可读
    （Enforcing 下均 `Permission denied`）。手动适配时校准要放在 permissive 之后再做；
    App 内的自动校准跑在 env 阶段（permissive 之前），这些项读不到会**回落默认值**（UI 标 `ok`，note 里写明）
- **整理（无行为变化）**：`_run64560Permissive` 与 `_runShot` 的 x645 env 串抽成 `lib/x645_env.dart`
  的 `x645StageEnv()` —— 这两处以前是手抄的两份，上面那个 `P645_LEFT` 的修复就只落在其中一份上；
  顺带补 `test/x645_env_test.dart`（漏键 / 粘键 / 重复键 / 整串 golden —— 这类问题 build 与 analyze 都发现不了）；
- **CI 补单测门禁**：`build-debug` 现在在打 APK 之前跑 `flutter test --no-pub`（纯 Dart，几秒）。
  同时删掉 Flutter 模板遗留的 `test/widget_test.dart`：它 `import 'package:rootkit/main.dart'` 后
  `const MyApp()` 根本不存在，`flutter test` 直接编译失败 —— 也就是说这份单测**以前从来没跑过**。
  `docs/04-benchmark.md` 的复现命令补 `P645_LEFT`（原文自述"与 App 同一套 env"却缺这一项，
  照抄会复现旧 bug）；README 的已验证机型清单补 BKQ-AN10，并注明 `-4k` 等页大小后缀按同镜像归一化；
  `known_kernels` 的 note 不再硬编码派生值 `selinuxZeroTargetHex`（`physBase`/偏移一改就漂）

## v1.0.17 — 2026-10-26
- **★ 开打前预建管道数 20000 → 512（真机 A/B：落位率 63% → 88%）**：
  uid 2000 的管道页预算 = `pipe-user-pages-soft` = 16384 页（64MB）。原来预建 20000 个 pipe
  会把预算吃满，导致后面 `PIPE512` 的 512KB 管道载体 **100% 拿到 EPERM**
  （62 份真机日志里 `v8_pipe first F_SETPIPE_SZ=-1 errno=1` 无一例外），只退化成 8KB×8000。
  实测边界：`PRE_PIPES=2048` 也已是 `-1`（2048×8 页 = 16384，正好撞上限）。
  A/B（冷机 25–32°C，与 App 的 permissive 阶段同一套 env，累计 120 发）：
  · `PRE_PIPES=20000` → 16/26 = **62%**（panic 12%）
  · `PRE_PIPES=512`   → 37/46 = **80%**（panic 7%），两组独立复现：88%、70%
  · `PRE_PIPES=0`     → 13/20 = 65%（预建的那批 pipe 本身也在帮忙，不能省）
  `PIPE512` 从 64 提到 128 实测无差异（85% vs 75–88%，n=20），故不动。
- **新增「参数集（PRE_PIPES）」开关：modern（默认）/ classic**
  · **modern**：`PRE_PIPES=512` ⇒ 512KB 管道载体能建起来，落位率约 **80%**（真机 A/B 各 26 发）
  · **classic**：`PRE_PIPES=20000`（v1.0.16 的原参数）⇒ 预建管道占满 uid 2000 的 64MB 预算，
    512KB 载体必然 EPERM，落位率约 **62%**
  保留 classic 只为回退对比与排障；日常用 modern。

- **温度闸改成三档可选（轻度 / 中等 / 重度）**：原来的"严格温度"开关只有开/关，
  现在按真机数据给了三档量化参数：

  | 档位 | 等到 ≤ | 最多等 | 等满仍 > 则放弃 |
  |---|---|---|---|
  | 轻度 | 48°C | 60s | 58°C |
  | 中等（默认） | 44°C | 3 分钟 | 55°C |
  | 重度 | 40°C | 6 分钟 | 50°C |

  **注意**：最初写这三档时的依据（"冷机 80% / ≥50°C 42%"）**已被自己的数据推翻**——
  那个 42% 是脚本把 11 行落位成功的记录误判成 `SKIP_boot` 丢弃导致的；如实计入是 18/19 = 95%，
  且该组 0 次 panic。179 发里 15 次 panic 全在 ≤34°C。
  所以这三档保留为**经验性保守措施**（>55°C 确实不建议开打），但不是被证明的温度曲线。

- **新增选项「运行时把屏幕压到最暗」（默认开）**：跑链时屏幕没人看，而屏幕是 SoC 之外最大的热源。
  快照新增亮度/亮度模式，跑完按原值恢复。
- **修两个误报 + 一个真机事实**：
  · **内核镜像核对误报"不一致"**：`kptr_restrict=2` 时 `/proc/kallsyms` 对所有域返回全 0，
    旧代码把 0x0 当成"偏移不符"⇒ 打出"这台机器的内核与本机标定不同"。已改成：
    先在自己 ID=0 的 root shell 里临时把 `kptr_restrict` 置 0、读完写回原值；
    若仍全 0 则输出「跳过镜像核对」而不是"不一致"。
  · **`/sys/module/kernelsu` 缺失不是失败**：真机实测 `kernelsu` 在 `/proc/modules`（Live）、
    `su -c id` = `uid=0 ... context=u:r:ksu:s0` 正常，但 `/sys/module/kernelsu` 确实不存在
    （dmesg 里那条 `no extended symbol version for module_layout` /
    `overflow in relocation type 275` 就是它的 sysfs 注册失败）。所以 ⑦ 的门控改用
    `/proc/modules`，`/sys/module` 只作信息，不再拦 ksud install、也不再判失败。
  · `[diag-root:*]` 输出清洗：去掉 `nc` 回显的 `:/data/local/tmp/rk #`、`> `、tty 警告。
- **★ 修 panic 率过高（真凶：跑链期间还在每 3 秒做重活）**
  实测统计（App 自己的 app.log，同一台机器同一天）：
  · v1.0.16：8 次开打 → 7 次拿到判据（有泄漏/有 verdict），1 次中断
  · v1.0.17 测试版：**7 次开打 → 7 次全部在开打后中断（panic）**
  温度不是原因（用户是在降温后跑的，且 v1.0.16 反而是 panic 重启后直接跑）。
  差异在 v1.0.17 新增的重活：
  · `detectStatus` 被 `_pollShizuku` **每 3 秒**调一次，而它新增了 `pm list packages`
    （枚举全部包）与 `dumpsys package me.weishu.kernelsu`（整包 dump，几百毫秒 + 大量分配）；
  · `refreshHealth` 每 5 秒还会读 `/proc/slabinfo`（要拿 slab 锁）与 `dumpsys power`。
  这些在竞态窗口里反复分配/持锁 ⇒ 被 UAF 释放的 `posix_timers_cache` 页更容易被重新占用、
  写入垃圾 ⇒ 删除循环读到垃圾指针 ⇒ panic。
  修法：**跑链期间彻底静默**（3s 探测、5s 健康轮询全部跳过；`refreshHealth` 里也加 `running` 早退），
  并把 `detectStatus` 的 KSU 探测改轻量（`pm path` 代替 `pm list packages`；`dumpsys package`
  只在还没拿到版本时查一次）。
- **修「打开 App / 授权后不自动开始检测」**：5s 轮询的守卫是 `if (!shizukuOk) return`，
  而 `shizukuOk` 只在 `refreshHealth` 成功时才置位 ⇒ 死锁，永远不轮询。改成用
  `ShizukuShell.checkPermission()`（binder，不 spawn 进程）先翻状态；授权后立即刷一次。
- **★★ 修「选项改过的系统设置从来不还原」**（最要命的一条，v1.0.15/1.0.16 就有）
  `restoreOptions()` 写好了，但**从来没被调用过**（全文只有定义，没有调用点）⇒ 跑完之后
  `screen_off_timeout` 一直停在 30 分钟、`stay_on_while_plugged_in`（开发者选项里的
  「保持唤醒」）一直停在 7。WiFi/飞行还能手动关，这个开关藏在开发者选项里很难改回来。
  现在三处都会还原：**跑完一轮**（无论成败）、**用户点停止**、以及**下次打开 App**
  （读遗留快照）。且恢复顺序把 `stay_on` 放在最前面。
- **★ 修「panic 之后系统设置回不去」**（用户实测：一次 panic 后屏幕超时一直是 30 分钟）
  根因：原设置快照只存在内存里（`_orig`），panic 重启后进程消失 ⇒ 再也没有机会还原。
  修法：快照**落盘**到 `/data/local/tmp/rk/opt_snapshot.txt`（`T/S/A/W/B` 五项 base64 写入），
  下次打开 App（detectStatus）或开跑（② 入口）时检测到遗留快照就**按记录还原并删除**，
  日志打 `[opt] 发现上次运行遗留的设置快照（很可能是 panic 重启），正在按记录还原：…`。
  正常跑完仍走原来的 restore（同时删掉快照文件）。
  现场证据：设备上 `screen_off_timeout=1800000`、`stay_on_while_plugged_in=15`（15 是用户自己
  在开发者选项里开的），而快照文件不存在 —— 正是「panic 后内存快照丢失」的后果。
- **新增「开打前清理后台」选项（默认关闭）**：**只清理第三方 App 的后台进程**
  （`pm list packages -3` ∩ 正在运行的进程 → `am kill <pkg>`，只杀可安全杀的后台；
  系统/供应商服务、Shizuku、KernelSU 一律不动），并记录 `[killbg:*] 只清第三方后台：N 个（列表）· 进程 a → b`。
  坑：① 不能用 `am kill-all`——真机上它把系统后台服务一起杀了；
  ② 进程名要用 `ps -A -o args`，`-o NAME` 截断到 15 字符，长包名匹配不上。动机：后台 App 多时
  ① 全局 pipe 页预算被占（日志里 `v8_pipe first F_SETPIPE_SZ=-1 errno=1`）、
  ② 页回收竞争变强 ⇒ 落位失败 ⇒ panic。软重启即可全部恢复（进程本来会重建）。
  同时新增 `[envprobe:*]`：每发前记录 唤醒态 / MemAvailable / Dirty / SwapFree / 进程数 /
  前三大户，以及 `_ensureAwake()`（Dozing 时先点屏唤醒，唤不醒就放弃本轮）。
- **选项里加两个手动按钮**：
  · 「现在关闭常亮（含开发者选项里的『保持唤醒』）」→ `svc power stayon false` +
    把 `screen_off_timeout` 恢复成运行前的值（没记录就 30s）。用户自己开过开发者选项的
    「保持唤醒」时，一键就能关掉，不用等下一轮 restore。
  · 「立即恢复运行前的系统设置（超时/常亮/飞行/WiFi/蓝牙）」→ 直接调 `restoreOptions()`。
  顺带修一个 bug：`restoreOptions()` 原来写成 `if (optStayOn && …)`，用户在跑链中途关掉开关后
  反而恢复不了超时/常亮；现在只要快照里记过就恢复。
- **防连点/连跑**：点一次「开始」后按钮立刻不可用；一轮结束进入冷却
  （成功 0s / 未成功 90s / **本轮检测到重启 180s**），按钮显示 `冷却中 123s` 倒计时，
  冷却期内 `start()` 也会直接拒绝。理由：每次 panic 重启都在重新加热机身，
  连点只会让设备在 68°C 上反复崩。
- **双包共存提醒**：`.debug` 测试包与正式包同时装着时，两个 App 各自的 3s/5s 轮询会一起往
  竞态窗口里 spawn shell（实测显著提高 panic 率）。② 预检会检测「正式包在运行」并提示：
  `am force-stop com.noworld.rootkit` 或临时卸载它。
- **开打前加温度闸（两级）**：**>40°C 只提醒**（照打，日志标 ⚠），**≥45°C 阻断**并等降温
  （10s × 30 = 最多 5 分钟）；5 分钟仍 ≥45°C **放弃本轮**并提示关屏静置 10–15 分钟。
  实测依据：连跑一小时后机身 68.2°C、load 19.7（8 核），此时连 v1.0.16 也开始 miss/panic ——
  过热硬打等于白烧一次重启。
- **「现状」并进状态条，一行看完**：原来「现状：…」单独占一行、且只有打开 App 的快照；
  现在并进温度那条状态带（`温度 · 唤醒 · 内存 · posix · cred · SELinux · KSU/模块 ·
  管理器 · su ✓/✗ · 资产 n/4 · 上次 panic · 内核`），与温度同一个 5s 轮询，不再单独占行。
- **打开 App 就显示上次重启类型**：`sys.resettype`（如 `abnormal:AP_S_PANIC`）不需要 root 就能读，
  探测时写进日志并在状态条显示「上次 panic」。
- **打开 App 就开始检测**：`shizukuOk` 之前只在「开始」时置位，导致 5s 轮询的守卫永远拦着；
  现在 `refreshHealth` 一旦拿到数据就置位，授权后立即开跑（不需要先点开始）。
- **ksud 用户态安装加两道闸**（因为测试版出现过早期 panic，怀疑与"往半加载的 KSU 模块发 prctl"有关）：
  · `/sys/module/kernelsu` 不存在 ⇒ 直接跳过（模块没真正注册，戳它会崩）
  · 每个 boot 只试一次（`/data/local/tmp/rk/.ksud_tried_<boot_id>` 标记），避免反复戳内核
- **检测逻辑按"是否在跑"分流**（最终版）：
  · **空闲期**：`startHealthPolling()` 每 5s 刷健康条（温度/内存/slab/SELinux）。
    打开 App、授权成功、切回前台都会立刻刷一次（不再等第一个 5s）。
  · **运行期**：回到 v1.0.16 的行为 —— `refreshHealth` / `detectStatus` **一律不跑**，
    只剩「开打前一次温度闸（`refreshHealth(force: true)` 的等价：直接读 thermal_zone0）」
    与 20s 心跳里的 prep；跑完一轮后再统一刷一次。
  · 统一判据 `chain.busy`（= running），以后接的更新检查/网络请求也必须先看它。
- **跑链时暂停轮询**：5s 一次的 shell spawn 会干扰竞态窗口（影响命中率/panic），运行期间自动停。
- **新增「上次重启现场」采集**（`[crash]`）：拿到 root 后读 `/sys/fs/pstore/console-ramoops*`、
  `/proc/last_kmsg`、`sys.resettype`，把 `Kernel panic / Unable to handle / BUG: / Call trace`
  的尾部十几行写进日志 —— 再遇到莫名重启，日志里直接有 panic 现场。
- **CI 构建告警清理**：`compileOptions` 保持 Java 8，用 `-Xlint:-options` 关掉
  `source value 8 is obsolete / target value 8 is obsolete` 这一类警告。
  **不能**直接把它提到 17：AGP 8.1.0 + JDK 21 下 target 17 会触发 `JdkImageTransform` → `jlink`，
  而 JDK 21 移除了 jlink 的 `system-modules` 插件 ⇒ 构建直接失败（已实测踩坑，见 build.gradle 注释）；
  真要升 17 必须同时升 AGP 8.6+ / Gradle 8.7+。
  `MaterialIcons-Regular.otf was tree-shaken … 99.7%` 是**正常提示**（图标字体按需裁剪，
  1.6MB → 4.8KB），加 `--no-tree-shake-icons` 只会让包变大。
- **测试包签名固定生效**：上一发验证 APK 的 `Signer #1 SHA-256` = `8F:CD:CE:47:…:D8:03:ED`，
  从此 PR 测试包可直接覆盖安装（`adb install -r`），不再 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`。
- **状态区（温度/唤醒/内存/slab/SELinux）改成每 5 秒主动刷新**
  之前只在「运行中」的 20s 心跳里刷，空闲时温度一直是打开 App 时的旧值。
  现在：前台每 5s 轮询（值没变化就不重绘整屏），回到前台立即刷一次，退到后台暂停；
  同理修复了「温度显示不跟着变」导致的误判（机身已经 60°C，界面还显示 42°C）。
- **测试包签名固定**（可覆盖安装）：见下条 commit 说明。
- **日志一键复制**：日志卡片头部新增「复制全部日志」，全屏/历史日志的复制按钮也统一走同一逻辑。
  复制内容是**自带上下文**的一段文本，直接贴进 Issue 就能定位：
  ```
  === 越狱助手 v1.0.17 日志 ===
  时间: 2026-10-26 14:03:21
  设备: SELinux=Enforcing · KSU 未加载 · KSU 管理器 v3.3.1 · su 不可用 · 资产 0/4
  失败阶段: ⑧ su 验证=su 不存在 | …
  lastError: …
  阶段: ①=ok ②=ok … ⑧=failed
  --- 日志 137 行 ---
  …
  ```
- **修 `vv3.3.1`**：Honor 的 `dumpsys package` 输出自带 `v` 前缀（`versionName=v3.3.1`），
  拼成 `" v$ver"` 就成了 `vv3.3.1`，还会让「管理器版本 ≠ 模板版本」假报警。现在统一规范化。
- 原设置快照的日志把 `null` 显示成 `(未记录)`（Shizuku 尚未授权时取不到值，属正常）。
- **⑦ 之后自动补做 KernelSU 的「用户态安装」**（这是本次真正的功能修复）
  依据 KernelSU 源码，`su` 是**虚拟**的：`kernel/feature/sucompat.c` 把 `/system/bin/su`
  在 `faccessat/newfstatat/execve` 上劫持到 **`/data/adb/ksud`**，且只有 `is_ksud_exists()`
  为真才劫持 ⇒ 没有 `/data/adb/ksud` 时 `su` 就是 `ENOENT`（用户日志里那句
  `su: inaccessible or not found`）。
  而 `/data/adb/ksud` 是**管理器**跑 `libksud.so install --libadbroot … --data-path …` 生成的
  （`userspace/ksud/src/utils.rs::install()`：把自己拷到 `/data/adb/ksud`、解 assets、建软链）。
  本版在加载完模块后**自己跑这一条**（我们此时已有 root），
  因此 **不需要点管理器的「安装」（那是解锁后改 boot.img 的注入流程）、也不需要解锁 BL**。
  流程：等 su → 仍无则跑 ksud install → 仍无才拉起一次管理器 → 复查，每步都记日志。
- **环境预检提前到 ② 一开始**（原来要跑到 ⑧ 才失败）：
  · **没装 KernelSU 管理器 ⇒ 直接拦下**并说明（`su` 由管理器释放，不装它整条链到 ⑧ 必没有 su，
    白跑 3–6 分钟）。要求 **KernelSU v3.3.1**（与本仓库 `ksu_template.ko` 同源），版本不同只警告。
  · 打印 `/data/adb/ksu` 是否已初始化、`su` 当前路径。
  · 启动探测（打开 App 即跑）的现状行也带上 `KSU 管理器 vX` / `su=路径`。
- **⑦ 的"模块是否真的加载成功"改成三元判定**（用户反馈：模块在 /proc/modules 里但 KSU 不可用）：
  · `/proc/modules` 有 `kernelsu`
  · `/sys/module/kernelsu` 存在（区分"载入即退出"的假成功）
  · `su` 是否存在（由管理器释放，与上两条无关）
  三者分别打日志，⑧ 失败时按三元组合给出不同结论。
- **新增分阶段自检日志（远程排障用）**：`[diag:env] / [diag:ksu] / [diag:verify-fail]`
  与 `[diag-root:*]`（走自己的 root shell），一次截图就能定位：
  · `ver= / zero= / alias= / phys=`：版本与零写落点（区分新旧版的关键）
  · 机型指纹、`uname -r`、`getenforce`、`id -Z`
  · 模块现状（`pwn*` / `kernelsu`）、KernelSU 管理器是否安装、`/data/adb/ksu` 是否存在
  · `su` 在 4 条候选路径上的 `ls -l` 结果
  · **内核镜像核对**：取 `_stext` 与 `selinux_state / init_task / commit_creds /
    prepare_kernel_cred / init_cred`，算相对偏移与内置标定比对，打印 `5/5 一致` 或逐个不一致项
    ⇒ 其它机型是否真的同一镜像，不用猜
- **⑧ 修复：su 不再只在 PATH 里找**。KernelSU 的 su 由管理器释放到 `/data/adb/ksu/bin/su`，
  有的机型在 `/system/xbin/su` 或 `/debug_ramdisk/su`；现在逐个试并记录每一条结果。
- **⑧ 失败原因直接写清楚**（不再只报「su 不可用」）：
  · 模块在、`/data/adb/ksu` 不存在 ⇒ 管理器没初始化（打开 KernelSU 按提示装一次）
  · 模块在、管理器没装 ⇒ 装管理器
  · 模块不在 ⇒ ⑦ 其实没成功
- **⑦ 之后等 su 最多 10s**（管理器释放 su 有延迟），并把 `[diag:ksu]` 落进日志。
- 版本号收口到 `lib/version.dart`（`chain.dart` 的日志也要用，避免循环 import）。

## v1.0.16 — 2026-10-25
- **修复：跑完链后相机崩溃 / 系统服务连环崩（本次核心）**
  根因：零写原语是 8 字节 store，之前直接写 `selinux_state` 基址，会连带清零 +1 的 `initialized`
  ⇒ 内核报 `security_sid_to_context_core: called before initializing` ⇒ **binder 取不到安全上下文**，
  于是系统服务成片失效：相机 HAL `CamX::Actuator::AcquireResources` 空指针（provider 段错误→
  `cameraserver` 把 22 个 device 全摘→相机 App 闪退）、`com.android.phone` 报
  `selinux_android_setcontext failed` 自杀、输入法/应用 `start timeout` 被 AM 杀。
  且**软重启不清内核**，所以「重启也修不好」，必须硬重启。
- 修法：零写落点从 `selinux_state` 改为 **`selinux_state − 7`**，8 字节覆盖 `[base−7 … base]`，
  最后一个字节恰好是 `enforcing`，`initialized`(+1) 与 `status_page`(+8) 完好；
  base−7…base−1 是 `avc_latest_notif_update.notif_lock`（未持锁全 0，本机未开 DEBUG_SPINLOCK/LOCKDEP）
  ⇒ 零写对它是 no-op。**做完仍是 Permissive（`getenforce`=Permissive），但 binder/AVC 正常工作。**
- 真机验证：同 boot 内 `dmesg` 的 `before initializing|failed to get security context` 从「成片」降到 **0**，
  相机正常出预览（devices=23），后续阶段与整链不受影响。

## v1.0.14 — 2026-10-25
- **GitHub 图标改用 flutter_svg 真 SVG 渲染**：`assets/github.svg`（simple-icons 的 GitHub mark）
  + `SvgPicture.asset(colorFilter: srcIn)`，跟随主题色、任意尺寸清晰（替代手写的 CustomPainter 解析器）
- 验证踩坑：`pm install -r` 后如果旧进程还活着，界面仍是旧代码 ⇒ 验证前必须 `am force-stop`
  （本次直接 uninstall + 重装确认）

## v1.0.13 — 2026-10-25
- **新增 GitHub 入口**：顶栏加 GitHub 图标按钮；「选项」弹窗底部也有一行「GitHub 项目主页」
  （用系统浏览器打开 `https://github.com/No-World/rootkit`，走 `Intent.ACTION_VIEW`，不加依赖）
- **CI 触发时机修正**：`build-release.yml` 只在**打 tag（v*）**或手动触发时构建并发布；
  push main 的编译校验交给 `build-debug.yml`（不再每次 push 都跑签名发布流程）

## v1.0.12 — 2026-10-25
- **修：免责声明标记写不进去**。`/data/local/tmp/rk/state` 目录的 SELinux 标签被子目录曾被
  root 域进程（KSU `su`）创建时写成 `u:r:kernel:s0`，之后 shell 用户在该目录连 `touch` 都
  `Permission denied`。标记文件改为直接放 `/data/local/tmp/rk/.disclaimer_hidden`
  （读取兼容旧路径），不再依赖子目录

## v1.0.11 — 2026-10-25
- **免责声明增加醒目升级提示**：橙框告警「如果你没打算 root，请立刻把系统升级到最新版本 ——
  不运行本工具不代表别人不会利用它」
- README 顶部同样加入该提示（含判断受影响的「安全补丁级别」路径与版本说明）

## v1.0.9 — 2026-10-25
- **资产已在位时不再重复写入**：`_run64560Env` 逐文件比对大小，一致就跳过（省下 ~9MB 经 Shizuku 的写入时间）；
  校准照常执行（此前整体跳过 env 会导致校准跑不到）
- env 阶段被跳过时后续阶段仍可继续（门条件改为「完成或跳过」）

## v1.0.8 — 2026-10-25
- **打开即探测 + 已越狱即全绿**：`detectStatus()` 自上而下判定
  · su 可用 ⇒ 8 个阶段全部完成、状态「已越狱成功（无需操作）」、建议栏给 KernelSU/撤销指引
  · `/proc/modules` 有 `pwn*` 但无 `kernelsu` ⇒ ①–⑤ 置完成，从 ⑥ 起跑
- **Shizuku 授权状态主动轮询**（3 秒一次，掉线时用真实命令复核防抖）；切回前台立即刷新
- Shizuku 授权后自动探测一次设备现状，无需点「开始」
- 顶部按钮紧凑化（选项/重启内边距归零、Shizuku 宽 chip → 19px 盾牌图标）
- 去掉「设备状态读取中…」空壳占位

## v1.0.6 — 2026-10-24
- **跳过 = 完成态**：进度统计计入 skipped；图标改为对勾（略淡）；副标题「已满足（跳过）· 原因」；
  全部 ok/skipped 且空闲时顶部显示「已完成（含跳过）」

## v1.0.5 — 2026-10-24
- **启动状态探测** `detectStatus()`：SELinux / KSU 是否已加载 / su 是否可用 / root shell 在线 / 资产就位，
  顶部显示「现状：…」；已满足的阶段自动标 skip（①permissive、部署、⑤⑥、⑦）
- **重启改为下拉**：软重启（只重启框架，KSU 保留）/ 正常重启
- 成功后 `phase` 改为「越狱成功」，不再停在“验证 su”
- 版本号统一为常量 `kAppVersion`（此前标题写死 v1.0.0/v1.0.1 与实际不符）
- 校准：`module_layout CRC` 改由内核记录表提供（`koquery` 的 glob 在 Shizuku shell 下不展开）
- 长按标题可预览成功弹窗（不跑链即可验证 UI）


## v1.0.0 — 2026-10-24（首个正式版）
首个可用性达标的版本：**整链在 App 内一键完成**，从 permissive 一路到 KernelSU 自动跳转。

- 端到端：permissive → 候选 cred → 零写 cap_bset → 指针写 cap_effective → 自制模块 uid=0
  → ksupatch + KernelSU → `su -c id` 验证 → 自动打开 KernelSU
- 5 项自动校准（vermagic / tracepoint id / cred via BTF / module_layout CRC / 物理基址→别名），
  启动即校准；按内核版本记录表命中即跳过探测，未登记内核在环境检查阶段被拦住
- 离线符号表（394KB）+ KASLR slide，ksupatch 可脱离 root 使用
- 选项作用于运行前、结束自动恢复（屏幕超时 / 常亮 / 飞行 / WiFi / 蓝牙）
- 成功后清理原生件与临时文件（可关），停掉 5556 root shell
- UI：单屏不滚动、阶段进度弹窗、日志全屏（从卡片放大动效）、历史日志、首启免责声明、
  成功弹窗（含收款码，点击放大 / 长按保存到相册）
- CI：debug / release 两个 workflow，签名走 Secrets；正式版 17.9MB（arm64）

**签名指纹（v1.0.0）**：`CN=NoWorld RootKit`，SHA-256 `0e53f61ff75d021faa9abe480b3b4cba4a08bd1028e9065f3e5fdc8fce1ef866`
（keystore 不入库；升级安装必须使用同一 keystore，请自行备份）

## v0.3 — 2026-10-24
- **动效**：日志全屏改为「从日志卡片矩形放大」的自绘路由（`_ExpandFromRectRoute`，280ms/230ms，圆角+淡入，可反向收回）
- **成功弹窗**：加入微信/支付宝收款码（并排、点击放大可双指缩放、长按保存到相册 → 保存结果用**弹窗**提示，存至 `Pictures/RootKit/`）
- **成功后清理**：停 5556 root shell、删 `/data/local/tmp/rk` 原生件与 `/tmp` 临时文件（保留日志；新选项可关）
- **离线符号表**：`kallsyms_6.12.58.bin.gz` 从 1.07MB 压到 **394KB**（只留 T/D/B/R + KSU 所需 225 个白名单，缺失 0）
- **签名**：自建 release key（RSA4096，v2+v3），替代原来的 debug 签名
- **校准**：启动即自动校准；手填物理基址入口；按内核版本命中记录直接跳过探测

## v0.2 — 2026-10-24
- 5 项自动校准：vermagic / tracepoint id / cred 布局（真 BTF 解析）/ module_layout CRC / 内核物理基址→selinux 别名
- 选项作用于运行前，运行结束（成功/停止/失败）自动恢复原状
- 首次启动免责声明（含「不再显示」）
- 修 bug：别名算式 +0x10000、`pkill -x`、phase2 取最新 CRED、kcfi 判断提前、Shizuku 授权超时、部署字节校验、日志批量落盘、BTF 分块读、模块 `real_cred==cred`

## v0.1 — 2026-10-24
- 首个可运行版本：8 阶段状态机 + 命中率 + 建议 + 实时日志
- Shizuku 双接口（反射 `Shizuku.newProcess` / AIDL `IShizukuService.newProcess`）
- 资产 gz 内置（x645 / pc / module.ko / ml2 / ksupatch / ksu_template.ko / koquery）
- 包体积 43.6MB → 16.5MB（arm64 only + 资产 gzip）
