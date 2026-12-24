# KernelSU v3.3.1（versionCode 32680）装载对齐（离线核对）

> 范围：把本仓库的 KernelSU 装载路径核对/对齐到手机现装的管理器 **KernelSU v3.3.1（32680）**。
> 只做**离线**仓库工作（真机验证等设备空出后另做）。改动涉及：`lib/version.dart`、`lib/chain.dart`、
> `lib/chain98260_env.dart`、`third_party/kernelsu/tools/modload.c` + 重建 `assets/ml2.gz`、
> `scripts/prepare_assets.sh`、单测与文档。

## 1. 版本/资产核对（已对齐）

| 项 | 现状 | 结论 |
|---|---|---|
| 管理器版本常量 | `kKsuManagerVersion = '3.3.1'`；补充 `kKsuManagerVersionCode = 32680` | ✅ 对齐；版本检测仍按 versionName（Honor 的 `versionName=v3.3.1` 由 `_normVer` 去掉 `v`），不匹配只在日志警告、不阻塞（沿用单模板策略） |
| 模板资产 | `assets/ksu_template.ko` 与上游 `lkm-aarch64-android16-6.12_kernelsu.ko`（v3.3.1）**逐字节一致**：SHA256 `7e25d68419d08535d35e3630d9f0ff1a08e97a7026d36e878991eecb13554d9f`、404928 B；`.modinfo` 的 `vermagic=6.12.76-4k`，strings 含 `welcome to KernelSU version 32680` | ✅ 对齐（资产未改写；旧注释「只改写了 vermagic」已纠正） |
| UND 符号 | 具名 UND **225**（`readelf -s` 含 null 为 226）；本仓库离线表 `assets/kallsyms_6.12.58.bin.gz`（42668 符号）host 跑 `ksupatch`：`symbols(placeholders)=225 patched=225 missing=0 kcfi_kept=0` | ✅ 225/225 可绑 |
| vermagic | 模板 `.modinfo` 为 `6.12.76-4k`，目标内核 `6.12.58-…-4k`；但模板带 **`__versions` 段（存在且 `sh_size=0`）** ⇒ Linux `same_magic(modmagic, vermagic, info->index.vers != 0)` 跳过空格前的 release 只比后缀 ` SMP preempt mod_unload modversions aarch64` | ✅ 不改 vermagic 即可在 6.12.58 上加载；PR#16 起 `ksupatch` 的 vermagic 改写（+SHN_XINDEX/`--release`）保留为双保险 |
| `su` 劫持路径 | v3.3.1 `kernel/feature/sucompat.c` 仍是 `SU_PATH="/system/bin/su"` → `KSUD_PATH="/data/adb/ksud"`（`is_ksud_exists()` 门控） | ✅ 代码探测的 `su` / `/system/bin/su` / `/data/adb/ksud` 路径不变 |
| `libksud.so install` | v3.3.1 `manager` 的 `KsuCli.install()` 仍是 `install --libadbroot <libadbroot.so> --data-path <deviceProtectedDataDir>`；`userspace/ksud/src/utils.rs::install()` 行为不变 | ✅ `_ksuUserspaceInstall` 参数逐字一致 |
| 管理器包名 | #3868 把内核 `KSU_PACKAGE_NAME` 固定为 `me.weishu.kernelsu`（throne_tracker 只认它）；主 Activity 仍是 `.ui.MainActivity` | ✅ 预检/拉起管理器用的就是 `me.weishu.kernelsu` / `.ui.MainActivity` |
| 版本匹配 | #3516 起管理器按 UAPI 版本匹配（本版 `KERNEL_SU_UAPI_VERSION=5`），不再卡精确版本号；外部 LKM 显示 "Custom" | ✅ 与现有「版本不同只警告」兼容（提示文案已补 32680 与 UAPI 说明） |
| `/sys/module/kernelsu` 缺失 | v3.3.1 `kernel/core/init.c` 在 `MODULE && !DEBUG` 时主动 `kobject_del(&THIS_MODULE->mkobj.kobj)` 隐藏模块 | 日志文案已从「sysfs 注册失败」改为「KSU LKM 主动隐藏；最终以 su 是否可用为准」 |

## 2. v3.3.1 行为变化对本流程的影响

| v3.3.1 变化 | 对本仓库的影响 | 处理 |
|---|---|---|
| **#3882 `shell_su_adb_only`（feature id 6，默认关）** | **唯一会直接卡住 ⑧ 的变化**：管理器设置里打开后，uid 2000 调 `su` 还要求能沿 `real_parent` 追溯到一个 `u:r:adbd:s0` 或 `ksu` 域祖先。Shizuku 是「从 adb shell 启动后脱离 adbd」的守护进程（祖先链到 init）⇒ `su` 会被拒。本仓库 `allow_shell=1` 本意就是给 shell 授权，二者口径冲突 | ⑥ 与 98260 路线加载时用 **`force_feature=shell_su_adb_only:0`** 强制关掉（内核/ksud 都会把被强制项标成 `FORCED`：`SET_FEATURE` 返回 `-EPERM`，管理器里该开关显示 forced/不可改）；默认没开它时该值本来就是 0，零行为变化 |
| **#3878 `force_feature`（模块参数）** | 是修复上面那条的唯一加载期手段：`force_feature=<name|id>:<value>[,<name|value>...]`，按 `,` 分条、`:` 分名/值；只接受 boot/加载时参数，后期不能被 `SET_FEATURE` 改 | `force_feature=shell_su_adb_only:0` 通过 finit uargs 传入；**不强制 `adb_root`**（见 §3） |
| **#3881 `module_blacklist`** | 只有传了 `block_modules=...` 参数才生效（合并进内核原生 `module_blacklist`） | 本仓库不传，无影响 |
| **#3516 版本匹配改 UAPI** | 见 §1 | 文案补充说明；不阻塞 |
| **#3868 管理器包名固定** | 见 §1 | 已一致；若装了重打包/改包名的管理器，内核不会把它当管理器（预检只认 `me.weishu.kernelsu`） |
| 其他：`throne_tracker` 死锁/延迟、`apk_sign` 只收 v2 签名等内核修复 | 模板本身就是 3.3.1 官方构建，已含这些修复 | 无需改动 |

## 3. `force_feature=adb_root:1` 这个未提交改动：**不加**

上一轮 lab `probe_cand.c:96` 与 main 工作区 `chain.dart:2516` 曾加过
`./ml2 ksu_run.ko allow_shell=1 force_feature=adb_root:1`。结论：**不要加**，原因两条：

1. **它是空操作**：旧 `tools/modload.c` 只把 `argv[2]` 当 `finit_module` 的 uargs，
   `argv[3]`（`force_feature=adb_root:1`）被静默丢弃（`docs/05-64560-align.md` §3 已判过）。
2. **语义也不对**：`adb_root` 是「adbd 以 ksu 域运行 / `adb root`」开关（`kernel/feature/adb_root.c`：
   只拦 `/adbd` 的 execve、注入 `LD_PRELOAD=/data/adb/ksu/lib/libadbroot.so` 再把 adbd 转进 ksu 域），
   与 ⑥/⑦/⑧（加载 LKM → `su -c id`）无关；并且强制后会把管理器里的 ADB root 开关锁成 forced。
   它来自 MagicRoot 参考实现的「adbd 重启不降权」，不是 KSU 3.3.1 适配所需。

所以代码里统一为常量 [`kKsuForceFeatures = 'shell_su_adb_only:0'`](../lib/version.dart)，不出现 `adb_root`。

## 4. 实际改动

- **`lib/version.dart`**：新增 `kKsuManagerVersionCode = 32680`、`kKsuForceFeatures = 'shell_su_adb_only:0'`、
  `kKsuLoadUargs = 'allow_shell=1 force_feature=$kKsuForceFeatures'`；修正模板说明（逐字节官方资产、
  运行期由 ksupatch 改写 vermagic + 绑符号）以及 v3.3.1 UAPI/包名说明。
- **`lib/chain.dart`（64560 回退路径）**：`./ml2 ksu_run.ko "$kKsuLoadUargs"`（带空格整体作为一个 argv 传入，
  兼容旧/新 `ml2`）；打印 `[ksu] 模板 v3.3.1（32680）· ml2 uargs: …`；
  修正 `/sys/module/kernelsu` 缺失的解释；管理器版本提示补 versionCode/UAPI；⑧ 失败原因补
  `shell_su_adb_only` 提示。
- **`lib/chain98260_env.dart`（98260 路线）**：env 固定加 `KSU_FORCE_FEATURES=shell_su_adb_only:0`
  （`rk98260` 会拼成 `allow_shell=1 force_feature=shell_su_adb_only:0`；其二进制已支持该 env，见
  `assets/98260/rk98260` strings：`allow_shell=1 force_feature=%s`）；`chain.dart` 启动日志带上该键。
- **`third_party/kernelsu/tools/modload.c`**：把 **所有**额外 argv 按空格拼成一个 uargs 传给
  `finit_module`（只给 argv[2] 时与旧版等价；单参数带空格写法也保持等价）。用 WSL
  `aarch64-linux-gnu-gcc -O2 -static` 重编 `assets/ml2` → `gzip -9 -n` 得 `assets/ml2.gz`
  （gz md5 `57af510a95712c3e9dd27283611f69c2`，未压缩 md5 `046311e07d9524b0fcd40a8cd7169ff5`）。
  host 编译验证：`/tmp/ml2_host f.ko allow_shell=1 force_feature=shell_su_adb_only:0` 输出
  `(uargs=allow_shell=1 force_feature=shell_su_adb_only:0)`；单参数/带引号写法同样正确。
- **`scripts/prepare_assets.sh`**：`ml2` 改为从仓库内 `third_party/kernelsu/tools/modload.c` 编译
  （不再从 lab 的 `../cve-2026-64560/modload.c`；lab 那份仍是旧代码）。
- **单测**：新增 `test/ksu_params_test.dart`（版本常量、uargs 内容/禁止 adb_root/single-argv 形态、
  `chain.dart` 接线、`assets/ml2.gz` 为多参数新构建、`prepare_assets.sh` 来源）；
  `test/chain98260_env_test.dart` 增 `KSU_FORCE_FEATURES` 断言。
- **文档**：README、CHANGELOG、`docs/01` §6、`docs/06`、`third_party/kernelsu/BUILD.md`、`tools/README.md` 同步。

## 5. 已知限制 / 后续动作

- **64560 候选自加载路径（`assets/pc`）仍只带 `allow_shell=1`**：`pc` 的源码在仓库外
  （`lab/cve-2026-64560/probe_cand.c`），本 PR 不能改。默认管理器设置下 `shell_su_adb_only=0`，该路径正常；
  若用户在管理器打开了「限制 Shell 仅可通过 ADB 获取 Root」，该路径加载后 ⑧ 会失败（回退路径会自动用
  `force_feature` 关掉；⑧ 的失败文案也会提示去关开关）。
  **建议 owner**：把 lab `probe_cand.c:96` 的 `ml2` 命令改成单引号整体参数
  （`ml2 ksu_run.ko "allow_shell=1 force_feature=shell_su_adb_only:0"`）或直接多参数（新 `ml2` 已支持），
  重编 `assets/pc` 后本仓库再同步。
- **真机验证**：本轮只做离线核对 + host 验证 + `flutter test` / `flutter analyze`；真机（MLY-AN00 / 6.12.58，
  管理器 v3.3.1 / 32680）需在设备空出后验证：`su -c id` 返回 `u:r:ksu:s0`、
  `ksud feature get shell_su_adb_only` 显示 `Value: 0` + `Forced: by boot config`、
  管理器中该开关为 forced。
- **旁注（既有状态，本次未改）**：`third_party/kernelsu/tools/ksupatch.c` 仍是 PR#16 之前的文本，
  而 `assets/ksupatch` 已是 PR#16 的新构建（vermagic 改写 + SHN_XINDEX）；`prepare_assets.sh` 目前从
  lab 的 `ksupatch.c` 编译，所以资产本身没问题，但仓库内 tools 副本与资产不同步，待后续统一。
- **以后升级 KSU 版本**：按主人定稿仍保持**单模板**（`assets/ksu_template.ko` + `kKsuManagerVersion`）；
  升级时需同步：替换 `assets/ksu_template.ko(.gz)`、`kKsuManagerVersion`/`kKsuManagerVersionCode`、
  `third_party/kernelsu/` 对应源码与 NOTICE/SHA256SUMS、`docs/01` UND 数、`test/ksu_params_test.dart`，
  并用离线符号表 host 跑一遍 `ksupatch` 确认 `missing=0`、核对新 feature 列表。
