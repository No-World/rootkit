# KernelSU LKM 模板跟本机管理器版本走（含 v3.3.2 适配记录）

> 范围（PR #24 方向更新）：把 KernelSU LKM 模板从「写死 v3.3.2」改为**跟本机管理器
> （`me.weishu.kernelsu`）版本走**：
> 读管理器 versionName / versionCode → 按 `v<versionName>` 从 `tiann/KernelSU` 取同版本的官方 LKM
> （`lkm-aarch64-android16-6.12_kernelsu.ko`）或本地上传 → 校验「ELF64 aarch64 + 内嵌
> `welcome to KernelSU version <versionCode>` 与管理器一致」→ 按版本缓存 →
> 自动生成 98260 的 syms 表 → ksud/libadbroot 从管理器 APK 现提取。
> 版本闸从「必须 = 3.3.2 / 32767」改为「**管理器版本 ↔ LKM 版本互相一致**」。
>
> 本文同时保留 2026-12-26 的 v3.3.2 适配事实与真机验证记录（见 §12–§13）；内置
> `assets/ksu_template.ko(.gz)` 仍作为 v3.3.2 的**可选兜底/测试种子**（不自动使用）。

## 1. 总览（改了哪些行为）

| 项 | 旧（写死 v3.3.2） | 新（跟管理器版本走） |
|---|---|---|
| 模板来源 | `assets/ksu_template.ko(.gz)` 写死 v3.3.2 | 按管理器 `versionName` 取 GitHub Release `v<versionName>` 的 `lkm-<arch>-android<NN>-<a.b>_kernelsu.ko`；或用户本地上传 `.ko`；或内置 v3.3.2 兜底（仅管理器 = 3.3.2 时可选） |
| 版本闸 | `kKsuManagerVersion=3.3.2` / `kKsuManagerVersionCode=32767` 严格相等 | 读到的管理器 versionName/versionCode **只要求可读**；校验 LKM 内嵌 `welcome to KernelSU version <N>` 的 **N == 管理器 versionCode**；加载后 `ksud debug info` 的 `version == 管理器 versionCode` |
| 98260 syms 表 | `assets/98260/syms_61258.txt` 写死（3.3.2 的 245 行） | 运行期用**模板 `.symtab` 的 UND 名单 + `assets/kallsyms_6.12.58.bin.gz`** 生成（= `scripts/ksu98260_syms.py` 的 Dart 实现；保留 `_printk` 等 4 个辅助符号） |
| 98260 ksud / libadbroot | 写死 `assets/98260/*.gz`（3.3.2 APK 文件） | 从**本机管理器 APK**（`pm path me.weishu.kernelsu` → `lib/arm64-v8a/libksud.so` / `libadbroot.so`）现提取；提取失败且管理器 = 3.3.2 才回退内置 gz（打日志） |
| 64560 模板 | `assets/ksu_template.ko.gz` | 同运行期模板（`_run64560Env` 用它写 `/data/local/tmp/rk/ksu_template.ko`）；用 UND 解析检查离线表覆盖率（ksupatch 主路径/兜底都覆盖） |
| 下载时机 | — | **不自动下载**：启动只检查本地缓存/上传；缺失/不一致 ⇒ 弹窗让用户选「从 GitHub 获取（进度条）/ 本地上传 / 取消」；未就绪不允许开始；预检再确认一次 |

## 2. 流程（启动 → 就绪闸 → 预检）

纯 Dart 逻辑在 `lib/ksu_lkm.dart`、`lib/ksu_syms.dart`、`lib/ksu_version_gate.dart`；
编排在 `lib/chain.dart`（`checkKsuTemplate` / `_resolveLocalKsuTemplate` /
`fetchKsuTemplateFromGitHub` / `uploadKsuTemplateBytes` / `useBundledKsuTemplate` /
`clearKsuTemplateCache`）。

1. **启动 / Shizuku 授权后**（`main.dart`）：`checkKsuTemplate()` **只查本地**（不联网）：
   - `_queryKsuInfoShell()` 一次读：管理器装没装、versionName、versionCode、`/data/adb/ksu`、su、
     `pm path`（APK 路径）、`uname -r`、`uname -m`、`ro.build.version.release`；
   - 用 `checkKsuManagerVersion` 规范化 versionName（Honor 的 `v` 前缀）与解析 versionCode；
     读不到（未装 / 无权限 / 解析失败）⇒ `error`（未安装 / 无法校验），start 被拦并提示；
   - 先看**本地上传的模板**（`ksu_template/uploaded.ko` + `uploaded.json`）：meta 的
     versionName/versionCode 必须与当前管理器一致，字节也要通过 `validateKsuLkmBytes`；
     不一致/校验失败 ⇒ 作废（删除）并继续往下；
   - 再看**同版本缓存**（`lkm_<asset>_v<ver>_c<code>.ko`）：key 与当前管理器版本一致且校验通过 ⇒ `ready`；
     同时清掉其他版本的旧缓存（管理器升级/降级/重装都会命中这条）；
   - 都没有 ⇒ `KsuTemplateState.missing`（状态条胶囊「LKM 需获取」，文案区分「没有 LKM 缓存」与
     「管理器 vX 与已有/上传的 LKM 不一致」）。
2. **弹窗**（`lib/ui/dialogs/ksu_lkm_dialog.dart`；启动时 `ksuTemplateNeedsPrompt` 为真自动弹一次，
   取消后再点「开始越狱」会再弹）：
   - **从 GitHub 获取** → `fetchKsuTemplateFromGitHub()`：进度条显示「查询 Release → 下载（百分比/字节）→
     校验并生成 syms 表」，成功后把模板按版本写入缓存并关闭弹窗；
   - **本地上传 LKM** → `pickAndUploadKsuTemplate()`（SAF `ACTION_OPEN_DOCUMENT`，上行 8MB 上限），
     通过同一套校验后存为当前模板（来源「本地上传」）；
   - **取消** → 什么都不做。
   - 当内置兜底模板（v3.3.2 / 32767）与当前管理器版本一致时，额外给一个「使用内置 v3.3.2 模板」小按钮
     （断网兜底，**不自动选**）。
3. **开始按钮**（`ui/bottom_bar.dart` + `main.dart _onStart`）：模板未就绪时按钮仍可点但不会开始，
   而是弹上面那个弹窗；按钮文案「获取 LKM 后开始」，上方显示未就绪原因。`RootChain.start()` 里也有守卫
   （`!ksuTemplateReady` ⇒ 直接返回并写 `lastError`）。
4. **预检 `_preflight()`（两条路线共用）**：再读一次管理器版本 + 调 `_resolveLocalKsuTemplate`（**只查本地**，
   不联网）确认模板仍与管理器版本一致（防中途换版本/删文件）；不一致缺缓存 ⇒ `_stop` + `lastError`
   提示去弹窗/选项里获取或上传。98260 路线还要求 syms 表生成成功（见 §6）。
5. 就绪判定：`ksuTemplateReady == (state == ready && bytes != null && (route != c98260 || symsOk))`；
   98260 在 syms 不可用时也算未就绪（原因写清缺哪些符号）。

## 3. GitHub Release 资产选择与下载

- 仓库：`tiann/KernelSU`，tag 就是 `v<versionName>`（管理器 `versionName=v3.3.2` → `v3.3.2`）。
- `GET https://api.github.com/repos/tiann/KernelSU/releases/tags/v<versionName>`
  （User-Agent / `Accept: application/vnd.github+json` / `X-GitHub-Api-Version: 2022-11-28`；
  404 ⇒「GitHub 上没有 KernelSU vX 的 Release」；403/429 ⇒ 限流提示）。
- 资产名由内核推导（`ksuLkmAssetName`）：`lkm-<arch>-android<android>-<major.minor>_kernelsu.ko`
  - 内核 `major.minor` 取 `uname -r` 开头（本机 `6.12.58-android16-…` → `6.12`）；
  - android 号优先取 `uname -r` 里的 `android16`，没有时退回 `ro.build.version.release`；
  - arch 取 `uname -m`（`arm64`/`arm64-v8a` 归一化成 `aarch64`）。
  - 本机 → `lkm-aarch64-android16-6.12_kernelsu.ko`。
- 资产没有 ⇒ 报错并列出该 Release 里可选 `lkm-*` 资产名。
- 下载走 `browser_download_url`；**`asset.digest`（`sha256:<64hex>`）有就必比**；`asset.size` 有就校大小
  （截断/代理错误页会在这里或内容校验被拒）。上限 16MB。

## 4. 下载 / 上传统一校验（`validateKsuLkmBytes`）

在线下载、设备缓存、本地上传、内置兜底都走同一个函数：
1. 非空；
2. **不是 HTML**（首字节 `<` 或前 1KB 含 `<html`/`<!doctype`/`<head` ⇒ 网络拦截/限流页）；
3. 文件头是 ELF，`EI_CLASS=2`（ELF64）、`EI_DATA=1`（小端）、`e_machine=183`（AArch64）；
4. 字节里必须能找到 `welcome to KernelSU version <N>`，且 **N == 当前管理器 versionCode**
   （`checkKsuLkmMatchesManager`）。内嵌 N 与管理器不一致 ⇒ 拒绝（提示重新获取/上传对应版本的官方 LKM）。
失败原因（实际值/期望值）直接显示在弹窗与日志里。

## 5. 缓存按版本 + 本地上传

存储位置：App 私有目录 `filesDir/ksu_template/`（`ShizukuShell.filesDir()`；拿不到时缓存禁用只放内存）。

| 文件 | 内容 |
|---|---|
| `lkm_<assetName>_v<versionName>_c<versionCode>.ko` | 按版本区分的下载/兜底/上传缓存（key 含内核资产名 + 管理器版本名 + versionCode） |
| `uploaded.ko` + `uploaded.json` | 本地上传模板 + meta（`name/versionName/versionCode/sha256/size/savedAt`） |

- **管理器升级 / 降级 / 卸载重装**：版本变了 ⇒ 缓存 key 不命中，`purgeCacheExcept` 清掉旧 `lkm_*.ko`；
  上传模板的 meta versionName/versionCode 与当前管理器不一致 ⇒ 自动作废并删除；下次启动/预检重新进入
  `missing`（弹窗）。重装同版本时 key 不变且内容校验通过，可继续复用。
- 清除入口：选项页「KernelSU LKM 模板 → 清除 LKM 缓存」会清掉上传 + 下载缓存并重新按当前管理器版本检查
  （回到 `missing`，可重新获取/上传）。
- 本地上传的 `.ko` 与在线下载走同一校验（§4），通过后 `saveUploaded` + 设为当前模板，来源标「本地上传」。

## 6. syms 表自动生成（`lib/ksu_syms.dart`）

= `scripts/ksu98260_syms.py` 的 App 内 Dart 实现：
- `parseKsuElfUndefSymbols`：解析模板 ELF64 `.symtab`/`.strtab`，取具名 UND（`st_name != 0 && st_shndx == 0`），
  跳过 `__kcfi_typeid_*`（kopatch 也保留它们）；
- `loadKallsymsTableGz`：解压并解析 `assets/kallsyms_6.12.58.bin.gz`（`name<TAB>offset_hex`，42668 个符号）；
- `buildKsuSymsTable`：对 `UND ∪ keep` 排序，输出 `<name> 0x<link_addr>`（`_text` 链接基址 `0xffffffc080000000`，
  BigInt 计算 64 位地址）；`keep = kKsu98260SymsKeep = [_printk, fsnotify_put_group, init_cred, ksys_unshare]`
  （前 3 个之外的额外 3 个是历史遗留；`_printk` 是 rk98260 算 KASLR slide 必需）；
- 缺符号 / 缺 `_printk` ⇒ `ok=false` 并列出缺失名字；98260 预检直接拦截（否则 kopatch 会 `MISSING>0`）；
  v3.3.2 模板生成结果与 bundled `assets/98260/syms_61258.txt` 逐字节一致（245 行）。

**64560 路线也检查**（`ksuUndCoverage`）：同一份 UND 解析 + 离线表算覆盖率并写日志。
`ksupatch` 的用法（`assets/ksupatch` 是 P1-10 新构建，`third_party/kernelsu/tools/ksupatch.c` 文本较旧）：
- 主路径 `ksupatch <in.ko> <out.ko>`：读 `/proc/kallsyms` 真地址（需 root / `kptr_restrict=0`）；
- 兜底 `ksupatch <in.ko> <out.ko> --table /tmp/ksyms.txt --slide <hex>`：`gzip -dc ksyms.bin.gz` 得到的
  离线表 + 当场 slide（`--link` 默认 `0xffffffc080000000`）；
- ksupatch 按 `.ko` 里的 `.symtab` 动态处理 UND（不是写死符号表），并改写 vermagic（模板 `.modinfo`
  `6.12.76-4k`；空 `__versions` 段让内核跳过 release 比较，改写是双保险）。
因此新模板在 64560 也能 patch 成功：预检日志会打印「离线表覆盖 N/N UND」——v3.3.2 为 242/242（兜底表全命中）；
如果将来模板 UND 多出离线表没有的符号，日志会告警（主路径 `/proc/kallsyms` 仍可用；98260 则会直接拦）。

## 7. ksud / libadbroot 从本机管理器 APK 提取

98260 的 `_deployKsuNativeLibsFromManagerApk()`：
- `A=$(pm path me.weishu.kernelsu | head -1 | sed 's/^package://')`；
- 先找 `$APK_DIR/lib/*/` 下同时有 `libksud.so` + `libadbroot.so` 的目录（`extractNativeLibs=true` 布局），
  直接 `cp` 到 `/data/local/tmp/rk/ksud_kernelsu.manager` 与 `libadbroot.so`；
- 否则 `unzip -l "$A" | grep -oE '[^ ]*libksud[.]so$'` 找 zip 条目（如 `lib/arm64-v8a/libksud.so`），
  `unzip -p "$A" <entry>` 解出；
- 校验 `head -c 4` 是 `7f454c46`（ELF）、ksud > 200KB、libadbroot > 1KB；失败删掉半截文件并返回 false；
- 兜底：只有当前管理器 `versionName/versionCode == v3.3.2/32767` 时才允许用内置
  `assets/98260/{ksud_kernelsu.manager.gz,libadbroot.so.gz}`（并打日志「回退内置 v3.3.2 资产」）；
  其他版本提取失败 ⇒ 98260 env 直接失败（提示管理器 APK 不可读）。
- 64560 的 `_ksuUserspaceInstall()` 同样支持从 APK 提取（原来只找 `$B/lib/*`），
  执行 `$lib/libksud.so install --libadbroot $lib/libadbroot.so --data-path /data/user_de/0/me.weishu.kernelsu`。

## 8. 版本闸（`lib/ksu_version_gate.dart`）

- `normalizeKsuVersionName`：Honor 的 `versionName=v3.3.1` → `3.3.1`；
- `parseKsuVersionCode`：`32767` / `32767 minSdk=…` / `versionCode=32767 …`；
- `checkKsuManagerVersion({versionNameRaw, versionCodeRaw})`：只要求能解析出 versionName + versionCode；
  读不到 ⇒ `无法校验 KernelSU 管理器版本（…）`，不静默放行；
- `checkKsuLkmMatchesManager({managerVersionCode, lkm})` → `validateKsuLkmBytes`（§4）；
- `checkKsuKernelInfo(out, {expectedVersion, expectedUapiVersion})`：要求 `ksud debug info` 的
  `version == 管理器 versionCode`，`uapi_version` 必须读到（给出 `expectedUapiVersion` 时才严格比）；
  64560 在 `_run64560Verify`、98260 在 `_apply98260Result` 成功分支 / `_run98260Verify` 里调用；
- `lib/version.dart`：删除 `kKsuManagerVersion` / `kKsuManagerVersionCode` / `kKsuKernelVersion` /
  `kKsuUapiVersion`；只保留内置兜底常量 `kKsuBundledTemplateVersion = '3.3.2'`、
  `kKsuBundledTemplateVersionCode = 32767`、`kKsuBundledTemplateSha256 = 88dfa463…`（仅在可选兜底/测试用）；
  `kKsuForceFeatures = 'shell_su_adb_only:0'` 与 `kKsuLoadUargs` 不变。

## 9. 两条路线接入

- **64560**：`_run64560Env` 部署 `ksu_template.ko` 用 `ksuTemplateBytes`（不再读内置 gz，除非异常回退）；
  `_run64560Ksu` 日志打印模板版本/来源/资产/sha256；`_verifyKsuKernel` 期望 `version == 管理器 versionCode`。
- **98260**：`_deploy98260Assets` 用 `k98260Assets` 的 `source` 字段：
  `template` → `ksuTemplateBytes`；`syms` → `ksuSymsText`（UTF-8）；`managerApk` → 管理器 APK 提取
  （成功就跳过内置部署）；其余 `bundled`。`chain98260_env.dart` 增加 `C98260AssetSource`。
- 资产部署仍按 md5 比对跳过重复写入（内容变化会重写；换模板/换管理器版本自动触发）。

## 10. UI / 入口

- 状态条胶囊（`ui/header.dart`）：`LKM 未检查 / 检查中… / 需获取 / 下载中… / 未就绪 / LKM vX / Y 就绪`。
- 底部「开始越狱」：未就绪时显示「获取 LKM 后开始」+ 原因行；点击弹「KernelSU LKM 模板」弹窗（不启动链）。
- 选项页新增「KernelSU LKM 模板」区块：当前状态/来源/资产/sha256/符号表覆盖 + 「从 GitHub 获取 / 重试」、
  「本地上传 .ko」、「清除 LKM 缓存」。
- 弹窗（`ui/dialogs/ksu_lkm_dialog.dart`）：「从 GitHub 获取（进度条）」「本地上传 LKM」「取消」；
  管理器正好是 v3.3.2 时多一个「使用内置 v3.3.2 模板」小按钮（断网兜底）。
- 原生通道（`MainActivity.kt` / `lib/shizuku.dart`）：`pickKo` → SAF `ACTION_OPEN_DOCUMENT`
  （`*/*`，无需存储权限；读上限 8MB；`onActivityResult` 回传 `{name, size, b64}`）；不引第三方插件。

## 11. 代码 / 测试 / 文档改动

- 新增：`lib/ksu_lkm.dart`（资产名、Release 解析、HTTP 取 Release/下载、LKM 校验、按版本缓存/上传存储、
  状态/来源枚举）、`lib/ksu_syms.dart`（ELF UND 解析、离线表、syms 生成、覆盖率）、
  `lib/ui/dialogs/ksu_lkm_dialog.dart`。
- 修改：`lib/ksu_version_gate.dart`（新语义）、`lib/version.dart`（删硬编码常量/留兜底常量）、
  `lib/chain.dart`（模板就绪闸、弹窗/上传/GitHub 获取/清除、预检再确认、64560/98260 部署、
  ksud 提取、内核侧核对按管理器 versionCode）、`lib/chain98260_env.dart`（`source` 字段）、
  `lib/shizuku.dart` + `MainActivity.kt`（`pickKo`）、`lib/main.dart`（启动检查/弹窗/开始回调）、
  `lib/ui/bottom_bar.dart`、`lib/ui/header.dart`、`lib/ui/settings_sheet.dart`。
- 测试：新增 `test/ksu_lkm_test.dart`、`test/ksu_syms_test.dart`、`test/ksu_template_state_test.dart`；
  更新 `test/ksu_params_test.dart`、`test/ksu_version_gate_test.dart`、`test/chain98260_env_test.dart`；
  `flutter test` 全绿、`flutter analyze` 无 error。
- 文档：`README.md`、`docs/01`、`docs/02`、`docs/06`、`docs/07`（本文）、`CHANGELOG.md`。

## 12. 保留的 v3.3.2 适配事实（内置兜底/历史）

- 内置兜底模板 `assets/ksu_template.ko(.gz)` = 官方 v3.3.2 `lkm-aarch64-android16-6.12_kernelsu.ko`
  （SHA256 `88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85`、472256 B、242 个具名 UND、
  strings `welcome to KernelSU version 32767`、`.modinfo` `vermagic=6.12.76-4k`）；
- 98260 内置兜底资产（v3.3.2 APK）：`ksud_kernelsu.manager.gz`（5427408 B，md5 `76f80f27…`，UAPI 7）、
  `libadbroot.so.gz`（9632 B，md5 `dcbc30e5…`）、`syms_61258.txt`（245 行 = 242 UND + 3 额外）；
- `third_party/kernelsu/source/kernel/` = v3.3.2 源码（tag `v3.3.2`、commit `fdd2012b…`），
  NOTICE/SHA256SUMS 等同步；
- v3.3.2 关键差异：`KERNEL_SU_UAPI_VERSION = 7`（3.3.1 为 5）；features 不变（`shell_su_adb_only` id 6）；
  包名固定 `me.weishu.kernelsu`；`sucompat` `/system/bin/su`→`/data/adb/ksud`；
  `ksud install --libadbroot --data-path` 不变；`kobject_del` 隐藏 sysfs 不变；
- 强制 feature：`allow_shell=1 force_feature=shell_su_adb_only:0`（64560 uargs + 98260 `KSU_FORCE_FEATURES`），
  **不加** `adb_root:1`；
- 脚本：`scripts/ksu98260_syms.py`（Dart 实现的对照/主机工具）、`scripts/prepare_assets*.sh`（3.3.2 兜底资产）。

## 13. 真机验证记录

### 13.1 2026-12-26（MLY-AN00 / 6.12.58）· 98260 路线 · 旧「写死 v3.3.2」流程 ✅

> 设备 HONOR MLY-AN00（`6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k`），boot
> `869f172c-b6ab-4d47-b1fa-e9eb1937880b`；管理器 v3.3.2（32767）；debug APK v1.1.0-prtest。
> 结果：版本严格预检 `[pre] ✓ …一致`、资产 md5 比对生效、
> `KSU_FINIT ok=1 params=[allow_shell=1 force_feature=shell_su_adb_only:0]`、
> `PATCHED=242 MISSING=0`、`su -c id` = `u:r:ksu:s0`、`ksud debug info` version 32767 / uapi 7、
> `ksud feature get shell_su_adb_only` Value 0 + `Forced: by boot config`、
> 管理器面板「版本：32767-7」「此功能已被启动配置强制指定」。
> 证据路径：设备 `/data/local/tmp/rk/ksu_load.log`（on device）、`rk98260_p1226_221343.log`；
> 本地副本 `C:\Users\NoWorld\AppData\Local\Temp\ksu_load_verified.log`、`rk98260_verified.log`。

### 13.2 新流程（管理器版本 → 缓存/弹窗 GitHub 获取/上传 → 校验 → syms 生成 → APK 提取）⏳ 待真机验证

离线已验证：`flutter test` 全绿（189 条，含真实 v3.3.2 模板与离线表的解析/生成/校验、loopback HTTP 下载+
digest、按版本缓存/上传存储、就绪闸/弹窗条件）。真机请覆盖：
1. 管理器 v3.3.2 + 首次无缓存 ⇒ 启动弹窗；点「从 GitHub 获取」进度条 → 就绪 → 开始可点；
   再启动命中缓存（不再弹）；缓存文件在 App 私有目录 `ksu_template/lkm_lkm-aarch64-android16-6.12_kernelsu.ko_v3.3.2_c32767.ko`。
2. 管理器升级/降级（versionCode 变化）⇒ 启动识别不一致并弹窗；旧缓存被清；重新获取后可跑。
3. 「本地上传 LKM」：选正确 v3.3.2 官方 LKM 通过；选其他版本/HTML/错误文件被拒并说明原因；
   清除上传后回到自动获取/重新选择。
4. 98260：ksud/libadbroot 从管理器 APK 提取日志（`ksud/libadbroot 已从管理器 APK 提取（…）`）、
   `syms_61258.txt` 与 bundled 一致、`PATCHED=242 MISSING=0`、管理器面板 UAPI 7 正常。
5. 64560：`[ksu] 模板：…`、离线表覆盖 242/242、`ksupatch` 主路径/兜底均 `missing=0` + 加载后
   `ksud debug info` version == 管理器 versionCode。

## 14. 已知限制 / 后续

- **64560 真机**未在本轮复测（只做了离线覆盖率核对；v3.3.1 之前 64560 曾跑过 ①–③ 并在 ④ phase2 panic，
  属 64560 已知概率面）；候选自加载路径 `assets/pc` 仍只带 `allow_shell=1`（见旧 §6）。
- **98260 syms** 依赖离线表 `assets/kallsyms_6.12.58.bin.gz`（6.12.58 镜像）：如果未来模板的 UND 出现离线表
  没有的符号，98260 会预检拦截（需重建离线表或从设备 `/proc/kallsyms` 补）；64560 主路径不受影响（只告警）。
- **内置兜底只覆盖 v3.3.2**（3.3.2/32767）：其他管理器版本没缓存又没网时必须本地上传 `.ko`。
- 本地上传文件上限 8MB（APK 侧 `MainActivity.kt` 同值）；SAF 文件选择器在没有 DocumentsUI 的极简 ROM 上
  可能不可用（此时用「从 GitHub 获取」或清除缓存重试）。
- `third_party/kernelsu/tools/ksupatch.c` 仍是旧文本（`assets/ksupatch` 是新构建）；待后续统一。
- PR #25（共享温度闸 + 64560 `_run*` 重命名）已并入 main 且本分支已合并（见合并提交）；item 52 的 App 修复
  也在改 `lib/chain.dart`，后续合并注意 base 冲突。
- 以后升级 KernelSU：无需改 `lib/version.dart` 的版本常量（只有内置兜底常量在换兜底模板时改）；
  若 UAPI/特性有变化，按需更新 `docs/07` 与 `third_party/kernelsu/` 的 NOTICE/SHA256SUMS/源码，
  并用离线表跑 `ksupatch` / host `rk98260_kopatch` 确认 missing=0。
