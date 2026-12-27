# RootKit · 越狱助手（Flutter + Shizuku）

> ## ⚠️ 先看这一条：不打算 root 的话，请直接升级系统
>
> 本工具支持两条内核漏洞路线（`选项 → 路线` 切换）：
> **CVE-2026-64560**（`posix-cpu-timers` 在 exec 竞态下的 use-after-free）与
> **CVE-2026-98260**（ONE_SHOT 一发全链：一次 UAF 同时拿到 uid0 + enforce=0 + cap16）。
> **只要对应内核没打补丁，任何一个普通 App 都能拿它提权** —— 也就是说：
> **你不运行本工具，不代表别人不会用它。**
>
> | 你的情况 | 该做什么 |
> |---|---|
> | 只是好奇 / 不打算长期 root | **立刻升级系统**（设置 → 系统和更新 → 软件更新），升级后本工具失效 —— 这正是你要的结果 |
> | 明确要 root、并接受风险 | 继续往下读；但请**先备份数据**，并知道这里记录的全部副作用 |
>
> - 判断是否受影响：设置 → 关于手机 → **Android 安全补丁级别**。本项目实测机型为
>   MagicOS 11.0.0.110 / **ASB-2026-09**，64560 在该版本仍受影响；98260 在同机 6.12.58 镜像上验证；
>   两条路线都依赖未打补丁的内核，厂商通常在此之后的补丁里修复。
> - 升级后一般无法回退到低版本，root 状态也会一并消失（这属于"恢复原厂安全状态"）。
> - 两条路线都会把设备置为 `SELinux=Permissive`（64560 的零写 / 98260 ONE_SHOT 的 `enforce=0`）
>   并加载自制内核模块，**这会削弱整机安全性**，请只在自有设备、且清楚后果的前提下使用；
>   公共设备、他人设备一律不要用。

---

把本项目的两条 root 链打包成手机端 App：**Shizuku 提供 shell 身份，App 负责编排、显示阶段/状态/成功率/建议**。
`选项 → 路线` 可切换，默认 **64560**：

- **CVE-2026-64560（默认，8 阶段）**：permissive → 候选 cred → 零写 `cap_bset` → 指针写 `cap_effective`
  → 自制内核模块 → KernelSU LKM → `su` 验证；KSU 加载成功后自动跳转 KernelSU。
- **CVE-2026-98260（独立路线，5 阶段，ONE_SHOT 一发全链）**：一次 UAF → `uid0 + enforce=0 + cap16`
  → `finit(module.ko)` → 当场 slide / `rk98260_kopatch` → `finit(KernelSU)` → `ksud` 子命令 → `su` 验证；
  默认 `KSU_MODE=install`，**不自动跳 KernelSU**（不重启管理器）。

### 关键指标（实测）

**CVE-2026-64560（默认路线）**

| 指标 | 数值 |
|---|---|
| 单发命中率 | ① permissive **77%**（24/31）· ③④ cred 写 **59%**（57/96） |
| 单轮（一次运行）成功率 | **≈65%**（唯一损失是命中后 landing 失败导致的内核 panic 重启） |
| 3 轮内成功率 | **≈96%** |
| 一次提权耗时 | 顺利 ≈3 分钟 · 中位 **≈4 分钟** · 不顺 ≈6 分钟（每发爆破固定 16.4 秒） |
| 已知副作用 | ~~命中后 5–9 分钟 panic 重启~~（**issue #14 已修**：mode3 哑节点终止链 `P645_PTRW_TERM`，真机 30 分钟无 panic，见 [`docs/05-64560-align.md`](docs/05-64560-align.md) §8）；`selinux_state.initialized` 被清零（模块加载后恢复） |

**CVE-2026-98260（ONE_SHOT 一发全链）**

| 指标 | 数值 |
|---|---|
| lab 证据 | `rk98260` + `rk98260_run.sh` 在 5 个干净 boot 上 **5/5 一发全链成功** |
| App 真机验证 | 2026-12-25 **attempt 1/30 一发全链成功**（整链 96s，含 env 检查/资产部署；boot 未重启；`su -c id` = `uid=0(root) … context=u:r:ksu:s0`）；同日后续在不同 boot 上再一发成功（2/2） |
| 每 boot 尝试上限 | `ATTEMPTS=30`；lab：命中→cap16 ≈15%/发 ⇒ 30 发 ≈99%；`MR_TIMEOUT=1800`（脚本内 `timeout`） |
| 运行前提 | **干净 boot**：Enforcing、`load ≤ 25`、`/proc/modules` 无 `kernelsu`；只验证过 `6.12.58-android16-6-g3a7ac1674240-abogki541502914` 内核镜像 |
| 运行期纪律 | **不要用 `adb shell` 轮询**、不要操作手机；App 运行期间不 spawn 任何 shell（进度用 `dart:io` 直读设备日志） |
| 资产 | **9 件**（状态条 `资产 n/9`；64560 为 `资产 n/4`） |

---

## 1. 它做什么

`选项 → 路线` 两条路线都是**独立路线**：64560 走 8 阶段，98260 走 5 阶段（ONE_SHOT）。
界面上每个阶段都有：**状态**（待执行/进行中/成功/失败）、**命中率**（tries/hits）、
**当前建议**（基于命中率、是否重启、失败阶段给出可操作提示），底部实时日志；
状态条最前面的胶囊直接显示当前路线的 CVE 号（`CVE-2026-64560` / `CVE-2026-98260`）。

### 1.1 CVE-2026-64560（默认，八阶段链）

```
   环境检查 · 资产部署   （x645 / pc / module.ko / ml2 / ksupatch / ksu_template.ko → /data/local/tmp/rk；
                          资产已在位时逐文件比对大小跳过写入，校准照跑）
① SELinux → Permissive   （零写 selinux alias，最多 4 轮 × 4 发，单发 77%）
② 候选进程捕获 cred      （perf kmem_cache_alloc(324) + 一次成功 capset）
③ 零写 cap_bset          （cred+0x48 = 0，最多 3 轮 × 8 发，按 bit16 排序目标）
④ 指针写 cap_effective    （`3:cred+0x38:cred+0x40`；值节点改挂同一 cred 的全零 cap 区 `cred+0x30` 当哑节点
                          （`P645_PTRW_TERM`，默认开）⇒ 收尸时 `leftmost` 归零、不进颜色回溯 ⇒ 不再有延迟 panic）
⑤ 加载模块 → uid=0       （候选自己 finit_module；模块做 uid=0 + 全 caps + 恢复 selinux initialized + 起 5556 root shell）
⑥ 补丁 + 加载 KernelSU   （ksupatch 写 kallsyms 绝对地址 + ml2 装载 LKM，allow_shell=1）
⑦ su 验证 · 跳转         （su -c id 通过 → 自动打开 KernelSU；成功后状态变为「越狱成功」）
```

### 1.2 CVE-2026-98260（独立路线，ONE_SHOT 一发全链）

```
   环境检查 · 资产部署   （9 件 → /data/local/tmp/rk；已在位时逐文件比对大小跳过写入；
                          校验内核匹配 + 干净 boot 提示 + 共享温度闸；状态条 资产 n/9）
① 触发 UAF · 抢页        （ONE_SHOT=1；同一 boot 最多 30 发，MR_TIMEOUT=1800；
                          PURITY_MIN=0 跳过看门狗循环，避免外来进程抢走目标页）
② uid0 + enforce=0 + cap16 → finit(module.ko)
                         （一次 UAF 同时写三槽 RZERO/SELINUX/CRED2 ⇒ uid0 + enforce=0 + cap_effective bit16；
                            当场 finit 自制 module.ko：uid=0 + 恢复 selinux initialized）
③ 当场 slide → rk98260_kopatch → finit(KernelSU) → ksud
                         （按本 boot 的 slide 给与本机管理器同版本的 KSU 模板打补丁：vermagic + SHN_ABS；
                            finit(ksu_ready.ko)；ksud 子命令全套：install / feature / post-fs-data /
                            services / boot-completed / sepolicy / resetprop / initrc / su）
④ su 验证（u:r:ksu:s0）  （su -c id ⇒ uid=0(root) … context=u:r:ksu:s0；整链成功还要 kernelsu Live）
```

98260 路线有两枚开关（默认都开；开着时不下发，由 `rk98260` 用默认值）：
**加载 KernelSU**（`KSU_ENABLE=0` 时跳过整个 KSU 段，只做 uid0 + enforce=0 + cap16，成功状态「已越狱（uid0）」）与
**启用 su**（`SU_ENABLE=0` 时不做 su 验证并 `ksud feature set su_compat 0`，成功状态「已越狱 + KSU 模块已加载（未启用 su）」）。
两个都开时的成功状态才是「越狱成功」。

---

## 2. 环境要求

- **设备 / 内核**：
  - **64560 路线**：仅本机内核镜像 —— 荣耀 Magic9（MLY-AN00），
    `6.12.58-android16-6-g3a7ac1674240-abogki541502914`（MagicOS 11.0.0.110 / ASB-2026-09）。
    - 判据是**完整 vermagic 字符串**，不是"6.12.58"这个大版本：
      同型号 OTA 换了内核构建号、或其它荣耀机型的 6.12.58，都会因为
      `physBase` / `selinux_state` 偏移 / 模块 vermagic / 离线符号表 不同而**在「环境检查」被拦住**；
      例外：只差 `-4k` / `-8k` / `-16k` 页大小后缀的按**同一镜像**处理（`lookupKernel` 会归一化），
      但也只限已验证过的机型 —— 同镜像不等于同内存布局，能跑通要实测；
    - 已实测同内核镜像的其它机型（荣耀 WIN RT2 / BRT-AN00、荣耀 Magic8 Pro / BKQ-AN10）
      也能通过 ①–⑦（机型清单见 [docs/03-roadmap.md](docs/03-roadmap.md) 顶部状态段）。
  - **98260 路线**：只验证过 `6.12.58-android16-6-g3a7ac1674240-abogki541502914` 这个内核镜像
    （`rk98260` 与 `syms_61258.txt` 是按它编的）；env 阶段会用 `uname -r` + `lookupKernel()` 拦住其它内核，
    并提示「98260 路线只验证过这个内核」。同样只做 `-4k/-8k/-16k` 后缀归一化，同镜像仍要实测。
  - 想支持别的内核，按 [§6 适配其他内核](#6-适配其他内核换机型--换内核版本) 重做 5 项标定；
    98260 还要重编 `rk98260` / `rk98260_kopatch`；`syms_61258.txt` 运行期由模板 UND + 离线表生成，见 §6.4。
- **干净 boot（98260 必须；64560 不强制）**：SELinux `Enforcing`、`load ≤ 25`、`/proc/modules` 无 `kernelsu`；
  上次残留 `Permissive` 或 `load > 25` 时 App 会在 env 检查里提示先正常重启再跑。
  **运行期间不要用 `adb shell` 轮询/操作手机**（App 在 98260 运行期不 spawn 任何 shell，进度用 `dart:io` 直读日志）。
- **Shizuku** 已安装并运行（无线调试启动；重启后需重新启动）；
- **KernelSU 管理器 App 必须已安装**（`me.weishu.kernelsu`）—— **不写死版本，LKM 模板跟本机管理器版本走**：
  - App 启动（及 Shizuku 授权后）读 `dumpsys package me.weishu.kernelsu` 的 versionName + versionCode；
    按管理器 versionName 取 `tiann/KernelSU` 的 `v<versionName>` Release 的内核对应官方 LKM
    （`lkm-aarch64-android16-6.12_kernelsu.ko`，由 `uname -r` 的 `androidNN-a.b` 推导）。
  - **不自动下载**：没有本地 LKM 缓存、或管理器版本与已缓存/上传的 LKM 不一致时，启动弹窗（取消后点「开始越狱」
    会再弹）让用户选：**从 GitHub 获取**（进度条 + `asset.digest` sha256 校验）/ **本地上传 .ko**（SAF 选文件）/ **取消**；
    本地上传与在线下载走同一套校验（ELF64 aarch64 + 内嵌 `welcome to KernelSU version <versionCode>` 与当前管理器
    versionCode 一致）。未就绪不允许开始（按钮「获取 LKM 后开始」+ 原因）。
  - 成功获取/上传后按版本缓存到 App 私有目录（`ksu_template/lkm_<asset>_v<ver>_c<code>.ko`）；管理器升级/降级/
    重装后旧缓存自动失效并被清理；选项页可看当前 LKM 版本/来源/符号表覆盖，并有「从 GitHub 获取 / 本地上传 .ko /
    清除 LKM 缓存」。
  - 98260 的 `syms_61258.txt` 用模板 UND + 离线表**运行期生成**（`lib/ksu_syms.dart` = `scripts/ksu98260_syms.py`）；
    `ksud`/`libadbroot` 从**本机管理器 APK** 提取（失败且管理器恰好是 v3.3.2 时回退内置 gz）。内置
    `assets/ksu_template.ko(.gz)` 仅作 v3.3.2 可选兜底/测试种子。
  - 预检（两条路线共用）会再确认模板与当前管理器版本一致（离线，不自动下载），不一致就拦；加载后用
    `ksud debug info` 核对内核侧 `version` == 管理器 versionCode（`uapi_version` 读到即可）。详见
    [docs/07-ksu-332-adaptation.md](docs/07-ksu-332-adaptation.md)。
  - **两条路线都需要管理器**：64560 的 `su` 由管理器释放（**`su` 是管理器放到 `/data/adb/ksu/bin` 的**，没装它 →
    模块能加载、⑧ 一定没有 `su`；环境检查会先拦并提示）；98260 的 `ksud`/`libadbroot` 从管理器 APK 提取、版本闸也按
    管理器版本。**不需要点管理器里的「安装/修复」**——那是解锁后改 boot.img 的注入流程，App 会自己执行
    `libksud.so install`（KernelSU 源码里管理器"安装"按钮的第二步），把 `/data/adb/ksud` 放好，`su` 才被内核劫持出来
    （`kernel/feature/sucompat.c`）。管理器包名固定 `me.weishu.kernelsu`。
  - `shell_su_adb_only`（设置页「限制 Shell 仅可通过 ADB 获取 Root」）若打开，会让 Shizuku 这类脱离 adbd 的 shell 调 `su`
    被拒 —— ⑥ 回退路径与 98260 路线加载时用 `force_feature=shell_su_adb_only:0` 强制关掉；64560 自加载路径
    （`assets/pc` 内置参数）暂只带 `allow_shell=1`，若 ⑧ 失败先关掉该开关。
- **温度闸（两条路线共用）**：在共享的 `_preflight()` 末尾通过 `_cooldownGate()` 统一做一次（默认「中等」：
  >44.0°C 每 10s 一轮、最多 3 分钟；等满仍 >55.0°C 放弃并写清原因）；**预检通过后才开始跑链**，
  链内与运行期间绝不调用（98260 要求零 adb/spawn）。
  98260 预检通过后、启动 `rk98260` 前会把开跑温度写进日志：
  `[98260] 开跑温度 xx.x°C（<zone>，来源 /sys/class/thermal/thermal_zone0/temp）`。
  档位可在 `选项 → 温度闸强度` 调整（轻/中/重/关闭）。
- 本 App 首次运行需在 Shizuku 弹窗里授权。

> 说明：App 以 **shell（uid 2000）** 身份执行（Shizuku 通道），与 `adb shell` 等价；
> 不需要电脑参与。

---

## 3. 构建

```bash
cd rootkit          # 本仓库根目录
flutter build apk --release
# 产物：build/app/outputs/flutter-apk/app-release.apk
```

依赖：Flutter 3.24.5、JDK 21、Android SDK（compileSdk 随 Flutter）、Shizuku AAR（Maven Central）。

```bash
bash scripts/prepare_assets.sh                              # 64560 原生载荷（从 ../cve-2026-64560 生成）
LAB=/path/to/cve-2026-64560 bash scripts/prepare_assets.sh   # 源码不在 ../ 时用 LAB 指定
bash scripts/prepare_assets_98260.sh                        # 98260 的 assets/98260/*（路径可用 RK98260= RUNNER= KOPATCH= TINY= SYMS= KSUD= ADBROOT= 覆盖）
cp android/key.properties.example android/key.properties    # 填自己的 keystore（本地签名用）
```
签名来源优先级：**环境变量 > `android/key.properties` > debug 签名**。

> 仓库里的 `assets/qr_wechat.png` / `assets/qr_alipay.png` 是**中性占位图**（不含任何个人信息）；
> 官方构建时由 CI 用 Secrets `QR_WECHAT_B64` / `QR_ALIPAY_B64` 覆盖成真实收款码。

关键改动点（相对 `flutter create` 模板）：
- `android/app/build.gradle`：`minSdk=26` + `dev.rikka.shizuku:api/provider:13.1.5`
- `AndroidManifest.xml`：`rikka.shizuku.ShizukuProvider`（authorities `${applicationId}.shizuku`）
- `lib/shizuku.dart`：MethodChannel（check/request/run/openApp/getPref/setPref/**pickKo**）
- `android/.../MainActivity.kt`：`Shizuku.newProcess(["sh","-c",cmd])`，支持 stdin 传资产；`pickKo` = SAF 选本地 .ko
- `lib/chain.dart`：两条路线的阶段机（64560 八阶段 / 98260 五阶段）+ 重试 + 命中率统计 + 建议 + 共享预检（含温度闸、LKM 模板就绪闸）
- `lib/ksu_lkm.dart` / `lib/ksu_syms.dart` / `lib/ksu_version_gate.dart`：LKM 模板动态解析（GitHub Release、校验、按版本缓存/上传）、ELF UND+syms 生成、版本闸
- `lib/ui/dialogs/ksu_lkm_dialog.dart`：LKM 模板弹窗（从 GitHub 获取带进度 / 本地上传 / 取消）
- `lib/x645_env.dart`：64560 路线的设备侧 env/命令
- `lib/chain98260_env.dart` / `lib/chain98260_log.dart`：**CVE-2026-98260 独立路线**（ONE_SHOT 一发全链）的
  env/命令构造与日志解析（纯 Dart，可离线单测；见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md)）
- `assets/`：64560 的 x645(exploit，编自 `../cve-2026-64560/exploit_64560_arw.c`)、pc(候选探针)、module.ko(pwn4 模块)、
  ml2(加载器)、ksupatch、`ksu_template.ko`（v3.3.2 内置兜底/测试种子；运行期模板来自下载/上传）、koquery、kallsyms_6.12.58.bin.gz
- `assets/98260/`（§177 改名 + 自研 kopatch）：`rk98260`（ONE_SHOT 全链二进制）/ `rk98260_run.sh`（设备侧 runner）/
  `rk98260_kopatch`（自研，按当场 slide 给 KSU 模板打补丁）/ `tiny`；`syms_61258.txt` / `ksud_kernelsu.manager` /
  `libadbroot.so` 运行期分别由模板 UND 生成 / 从管理器 APK 提取（内置仅为 v3.3.2 兜底）；`module.ko` 与 `ksu_template.ko` 的内置兜底复用 64560 的资产

相关目录结构：

```
assets/
├── x645.gz / pc.gz / module.ko / ml2.gz / ksupatch.gz / ksu_template.ko.gz   # 64560 载荷
├── koquery.gz / kallsyms_6.12.58.bin.gz                                       # 校准 / 离线符号表
└── 98260/                                                                    # 98260 专属 7 件
    ├── rk98260.gz                      # → /data/local/tmp/rk/rk98260
    ├── rk98260_run.sh                  # → /data/local/tmp/rk/rk98260_run.sh
    ├── rk98260_kopatch.gz              # → /data/local/tmp/rk/rk98260_kopatch
    ├── tiny                            # → /data/local/tmp/rk/tiny
    ├── syms_61258.txt                  # → /data/local/tmp/rk/syms_61258.txt
    ├── ksud_kernelsu.manager.gz        # → /data/local/tmp/rk/ksud_kernelsu.manager
    └── libadbroot.so.gz                # → /data/local/tmp/rk/libadbroot.so
```

**98260 路线资产（9 件，全部部署到 `/data/local/tmp/rk/`；路径被 `rk98260` 写死，不能改）：**

| 设备路径（`/data/local/tmp/rk/`） | APK 内 asset | 部署后大小 | 作用 |
|---|---|---|---|
| `rk98260` | `assets/98260/rk98260.gz` | 1,083,752 B | ONE_SHOT 全链二进制（§177 改名；**§178 修**：pending 僵尸台账 + 成功收尸不再误清 + 禁 `HOLD_MAX_S` 自杀，md5 `09d5ba57…`） |
| `rk98260_run.sh` | `assets/98260/rk98260_run.sh` | 6,307 B | 设备侧 runner（固定 env → `timeout … ./rk98260` → 写 `.done`） |
| `rk98260_kopatch` | `assets/98260/rk98260_kopatch.gz` | 715,600 B | **自研** kopatch：按当场 slide 打 KSU 模板（vermagic + SHN_ABS） |
| `tiny` | `assets/98260/tiny` | 336 B | `EXEC_TARGET`：336B 死循环 stub（缩短 victim exec 路径） |
| `module.ko` | `assets/module.ko`（**复用** 64560 资产） | 4,016 B | `FINIT_KO`（pwn4 模块：uid0 + 恢复 selinux initialized）；部署时模块名 `pwn4`→`pwnX` 唯一化 |
| `ksu-template.ko` | **运行期模板**（缓存/上传/GitHub 获取；`assets/ksu_template.ko.gz` 仅 v3.3.2 兜底/种子） | 随管理器版本 | 与管理器同版本的官方 KSU LKM（v3.3.2 时 472,256 B / sha256 `88dfa463…`），会被当场 kopatch |
| `syms_61258.txt` | **运行期生成**（模板 UND + `assets/kallsyms_6.12.58.bin.gz`；`assets/98260/syms_61258.txt` 仅兜底/种子） | 随模板 UND | `<name> 0x<link_addr>` = 模板具名 UND + 保留辅助符号（含 `_printk`）；v3.3.2 = 245 行、v3.3.1 = 226 行；`lib/ksu_syms.dart` 生成；kopatch 用 |
| `ksud_kernelsu.manager` | **本机管理器 APK 提取**（`lib/arm64-v8a/libksud.so`；`assets/98260/ksud_kernelsu.manager.gz` 仅 v3.3.2 兜底） | 随管理器 APK | 与管理器同版本的 ksud（v3.3.2 时 5,427,408 B / md5 `76f80f27…`，UAPI 7）；默认 `KSU_MODE=install`：固定全套子命令 |
| `libadbroot.so` | **本机管理器 APK 提取**（`lib/arm64-v8a/libadbroot.so`；`assets/98260/libadbroot.so.gz` 仅 v3.3.2 兜底） | 随管理器 APK | 与管理器同版本的 libadbroot.so（v3.3.2 时 9,632 B）；`ksud install --libadbroot` 用 |

> 64560 路线 env 阶段实际写 8 个文件（x645 / pc / module.ko / ml2 / ksupatch / ksu_template.ko / koquery / ksyms.bin.gz），
> 但状态条的 `资产 n/4` 只统计 `x645 / pc / ksupatch / ml2`；98260 路线 9 件全部统计为 `资产 n/9`。
> 两条路线的资产都在 `/data/local/tmp/rk`，已在位且 **md5 一致**时逐文件跳过写入（换模板/换管理器版本会自动重写）。

---

## 4. 使用要点

- **两条路线（`选项 → 路线`，默认 64560）**：
  | 路线 | 阶段（App 里显示） | 做什么 |
  |---|---|---|
  | **64560**（默认，8 阶段） | `env → ①permissive → ②probe cred → ③零写 cap_bset → ④指针写 cap_effective → ⑤模块→uid0 → ⑥KSU → ⑦su 验证` | 原 8 阶段链（`lib/chain.dart` + `lib/x645_env.dart`），一行未改，可随时切回；见 §1.1 |
  | **98260**（独立路线，5 阶段） | `env → ①触发 UAF · 抢页（ONE_SHOT） → ②uid0+enforce=0+cap16 → ③slide/rk98260_kopatch/finit(KernelSU)/ksud → ④su 验证` | ONE_SHOT 一发全链；App 真机验证 2026-12-25 **attempt 1/30 一发全链成功**（lab 5/5）；见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) |
- **98260 路线使用前 / 运行中**：
  - 要求干净 boot（Enforcing、`load ≤ 25`、无 `kernelsu`）；残留 Permissive 或 load 偏高时先正常重启；
  - 只验证过 `6.12.58-android16-6-g3a7ac1674240-abogki541502914` 内核镜像，其它内核会在 env 被拦住；
  - **运行期间不要跑 `adb shell` 轮询、不要操作手机**（外来分配会抢走目标页：lab 命中后 8/8 被抢）；
    App 在 98260 运行期不 spawn 任何 shell，实时进度用 `dart:io` 直读 `rk98260_<TAG>.log`（读不了就结束后再解析）；
  - 同一 boot 最多 30 发（`ATTEMPTS=30`），`MR_TIMEOUT=1800`；命中→cap16 约 15%/发 ⇒ 30 发约 99%（lab）；
  - 98260 有「加载 KernelSU」「启用 su」两枚开关（默认都开）；默认 `KSU_MODE=install`，成功后**不自动跳 KernelSU**；
  - 成功后（默认清理开启）会删掉部署的 9 件资产与 `ksu_ready.ko`，**日志保留** ⇒ 之后 `资产 0/9` 是正常值；
  - 温度闸与 64560 共用共享预检 `_preflight()` 的一次检查（选项 → 温度闸强度；预检通过才开始跑链，运行期不再调用）。
- **KernelSU LKM 模板（跟本机管理器版本走；不自动下载）**：启动只检查本地缓存/上传；若**没有 LKM 缓存**或
  **管理器版本与已缓存/上传的 LKM 不一致**，会弹「KernelSU LKM 模板」弹窗让选：**从 GitHub 获取**（按管理器
  `v<versionName>` 取官方 LKM，带进度条 + sha256/ELF/版本校验）、**本地上传 .ko**（SAF 选文件，同样校验
  `welcome to KernelSU version <versionCode>` 与管理器一致）、**取消**。取消后再点「开始越狱」会再弹；未就绪时按钮
  显示「获取 LKM 后开始」、不启动链。选项页 → KernelSU LKM 模板可看当前版本/来源/符号表覆盖，并有「从 GitHub
  获取 / 本地上传 .ko / 清除 LKM 缓存」。缓存按版本存 App 私有目录（管理器升级/降级/重装自动失效）；98260 的
  `syms_61258.txt` 运行期由模板 UND 生成，`ksud`/`libadbroot` 从管理器 APK 提取。详见 [docs/07](docs/07-ksu-332-adaptation.md)。
- **打开 App 会先探测现状**（Shizuku 授权后自动执行，无需点开始）：顶部显示
  `现状：SELinux=… · KSU 已/未加载 · su 可用性 · 资产 n/4`（98260 路线为 `资产 n/9`）。
- **更新检查**（选项里可关，默认开）：启动 2 秒后向 GitHub 读最新**正式** Release
  （`/releases/latest`，PR 预发布不算），与本机版本按数字分段比较；有新版时状态条多一颗
  琥珀色胶囊「新版本 vX.Y.Z」并在没跑链时弹一次窗（可「跳过此版本」）。
  「去下载」= **打开对应的 Release 页面**（APK 挂在那个 Release 里）。
  网络不通只写一条 `[update] 检查失败：…` 日志，**不影响越狱主流程**；
  选项里的「检查更新」可随时手动查（带当前/线上版本与失败原因）。
- **已满足的阶段自动跳过并显示为完成态**（对勾 + 「已满足（跳过）· 原因」）：
  | 探测结果 | 64560（8 阶段） | 98260（5 阶段） |
  |---|---|---|
  | `su -c id -u` = 0 | **全部跳过**，状态直接「已越狱成功（无需操作）」，点开始也只弹成功窗 | 同左（全部跳过） |
  | `/proc/modules` 有 `pwn*` 但无 `kernelsu` | ①–⑤ 全跳过，从 ⑥ 起跑 | — |
  | `getenforce` = Permissive | ① 跳过 | 不跳过；提示要求干净 boot，建议先正常重启 |
  | `/proc/modules` 有 `kernelsu` | ⑥ 跳过 | ①②③ 跳过，只做 ④ su 验证 |
  | 资产已在 `/data/local/tmp/rk` | 重复写入跳过（仍校验大小，校准照跑；`资产 n/4`） | 9 件逐件比对大小一致就跳过（`资产 n/9`） |
- **Shizuku 授权状态每 3 秒轮询**：右上角盾牌 绿=已授权 / 橙=未授权（掉线后自动恢复）。
- **右上角重启是下拉菜单**：软重启（只重启系统框架，KSU 模块保留）/ 正常重启。
- **每次重启后**：Shizuku 会停 → 重新启动 Shizuku → 打开本 App → 点「开始越狱」。
- 64560 单轮约 3–6 分钟；失败会按阶段重试，日志里能看到 `CAPBND_ZERO` / `CAPEFF_OK` / `ROOT_OK` 等判据。
  98260 单次成功样本整链 96s（含 env/资产部署，attempt 1/30）；失败会按 `miss` / `foreign` / `half` / KSU 段判据给出建议。
- 中途设备若 panic 重启：64560 历史上是「命中后 5–9 分钟的延迟崩溃」（issue #14，**2026-12-25 已修**：
  `P645_PTRW_TERM` 哑节点终止链）；现在还剩的 panic 是「**命中后落位失败**」（回收没抢到那页，
  见 `docs/04-benchmark.md` 的 ~19%/shot）。App 会提示"设备重启，需重新启动 Shizuku"。
- 成功后：64560 `su` 可用（`allow_shell=1`，shell 免审批），App 自动跳到 KernelSU；98260 默认不自动跳（KSU 模块已加载、
  `su` 可用，需自己打开管理器看面板）。两条路线下 KSU 面板都会显示「工作中 [越狱模式]」。
- 同一个 boot 内重复运行：模块名会随机化（`pwn4` → `pwnX`），避免 EEXIST。

---

## 5. 已知限制

- **跑完链后个别系统 App 异常**（v1.0.15 及更早的已知问题，**v1.0.16 已修**）：
  相机闪退、电话自杀、输入法/应用「启动超时」。根因是 permissive 的 8 字节零写把
  `selinux_state.initialized`（+1）一起清零，导致 binder 取不到 SELinux 上下文。
  修复后零写落点改为 `selinux_state − 7`，只清 `enforcing`。
  若你用的是旧版并已中招：**硬重启**恢复（软重启只重启 zygote，内核状态不变，无效）。
  两条路线加载的 `module.ko` 都会在拿到 uid0 后恢复 `selinux_state.initialized`。
- **64560 成功率（真机 120+ 发实测，详见 [`docs/04-benchmark.md`](docs/04-benchmark.md)）**：
  `PRE_PIPES` 从 20000 调到 512 后，落位率 **62% → 80%**（A/B 各 26 发）。
  失败主要是"命中后落位失败 → 内核 panic 重启"，统计上约 **10–30%**。
  > 关于温度：网上常见"越热越差"的说法，**本项目自己的数据不支持**——
  > 179 发里 15 次 panic 全部发生在 ≤34°C，≥35°C 的 32 发没有 panic。
  > 但温度样本没有随机化（存在混杂），所以仍保留保守的温度闸（见选项「温度闸强度」；
  > 64560 / 98260 两条路线都在共享预检里过这道闸，预检通过后才开始跑链），只是它属于经验措施，不是被数据证明的结论。
- panic 重启后需 `pm install -r` 重装（APK 常驻 `/data/local/tmp/rk_latest.apk`，约 30 秒），然后重跑。
- 命中率还受屏幕/射频影响（64560 每轮前会自动点屏 + 开飞行模式；98260 运行期不操作屏幕/不 spawn，开跑前做一次）。
- permissive 零写会清掉 `selinux_state.initialized`，本链用 pwn4 模块在拿到 root 后恢复；
- KSU 用的是 6.12.76 官方 LKM + kallsyms ABS 静态绑定（本机 69 个符号未导出），
  模块与内核结构体若有差异可能崩，属已知风险。

### 98260 路线的额外限制

- **只验证过 6.12.58 内核镜像**：`rk98260` 与 `syms_61258.txt` 按
  `6.12.58-android16-6-g3a7ac1674240-abogki541502914` 编的；其它内核在 env 阶段被 `lookupKernel()` 拦住。
  它不像 64560 那样只靠 5 项标定就能换内核，见 §6.4。
- **干净 boot 与运行期纪律**：要求 Enforcing、`load ≤ 25`、无 `kernelsu`；运行期间**不能 adb 轮询/操作手机**，
  App 不 spawn shell（lab：命中后 8/8 被外来 `sh/grep/sed/tail` 的 `mm_page_alloc` 抢走目标页、`cap16=0`；
  `PURITY_MIN=0` 关看门狗后 5/5 无外人抢页）。
- **失败面（App 会按 `C98260Verdict` 给提示与是否重启）**：
  | 判据 | 含义 / 处理 |
  |---|---|
  | `miss` | 所有 attempt `page_freed=0` ⇒ 重启到干净 boot 后重试；运行期不操作手机/不跑 `adb shell` |
  | `foreign` | 命中目标页被外人抢走（`comm` 不是 `rk98260`，如 `sh-…`/`tail-…`）⇒ 重启；确认 `PURITY_MIN=0`、运行期没人跑 shell |
  | `half` | 命中全是 half-fallback 半页（enforce 仍 1 / cap16=0；lab 0/7）⇒ 重启重跑 |
  | `cap16` / `enforce` | 达成 enforce=0 但 cap16=0，或 enforce 仍 1 ⇒ 重启重跑 |
  | `ksu-slide` / `ksu-patch` / `ksu-finit` / `ksu-mods` / `ksu-steps` / `ksu-late` | KSU 段对应步骤失败（缺 `KSU_SLIDE`、`KO_PATCH_RC≠0`、`finit` errno=8/17、`KSU_MODS=0`、子命令 RC≠0 等）；详见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) §5 |
  | `su` / `running` | kernelsu 已加载但 `su` 未通过 / 日志不完整（可能被停止、设备重启、通道断开）⇒ 打开管理器一次或重启重跑 |
- `rk98260` 日志里的 `SUCCESS（enforce=1）` 只表示「有 attempt 达成 enforce=0」，**不等于整链成功**；
  整链成功判据是 `su` 闭环 + `kernelsu` 已加载 + `ksud` 收尾（`KSU_MODE=install` 时子命令 RC 全 0）。
- `ksu_load.log` 与 `finit.log` 是 `O_APPEND` 打开的，每次开跑前 App 会 `rm -f`（已写进启动命令）；
  手工跑请先清，否则上一次的成功行会混进本次解析造成假成功。
- 98260 真机样本（lab 5/5 干净 boot、App attempt 1/30、同日另一 boot 2/2）内未出现 panic；失败后按提示正常重启再试。
  若设备中途重启，98260 失败详情会显示「日志不完整…设备重启」。
- 98260 默认 `KSU_MODE=install`（不用 late-load 的 `am start` 管理器步骤）⇒ **成功后不自动跳 KernelSU 管理器**；
  管理器面板仍需要安装 KernelSU 管理器才能看。成功后清理（默认开）会把 9 件资产删掉、日志保留，所以 `资产 0/9` 是正常值。

---

## 6. 适配其他内核（换机型 / 换内核版本）

App 里所有与内核强绑定的东西都集中在 5 个地方，换内核就是把这 5 处重新标定（**64560 路线**）：

| # | 需要标定的东西 | 来源 | 工具/文件 | 错填的后果 |
|---|---|---|---|---|
| 1 | 内核版本 token | `/proc/version` | `lib/known_kernels.dart` | 与记录不匹配 → 环境检查阶段直接拦住 |
| 2 | **物理加载基址** | 该机 `boot.img`（`init_boot.img` **不含内核**，别拿错） | `known_kernels.dart` 加记录，或 App 内「手填物理基址」 | 别名算错 → 零写到错误地址 → 命中即 panic |
| 3 | `selinux_state` 偏移 | BTF 或镜像反汇编 | `KnownKernel.selinuxStateOffset` | 同上 |
| 4 | `module_layout` CRC | 任意 vendor `.ko` 的 `__versions` | `koquery`（App 校准项 ④）/ 内置值 | 模块装载被拒（`no symbol version`） |
| 5 | 离线符号表 | 一次 `/proc/kallsyms` 转储 | `scripts/mk_symtab.py` | ⑥ KSU 绑定失败（写不到正确函数地址） |

### 6.1 步骤

**① 取内核版本与物理基址**

```bash
# 版本
adb shell cat /proc/version
#   → 6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k

# 物理基址：从 boot.img 解出 kernel，按 _text 的链接基址反推（本项目用 ghostlock-extract）
# 已知一台就够，写进记录表：
```
```dart
// lib/known_kernels.dart
KnownKernel(
  version: '6.12.58-android16-6-g3a7ac1674240-abogki541502914',
  physBase: 0xC7800000,
  selinuxStateOffset: 0x27D7A60,
  moduleLayoutCrc: 0x797f2b3e,
  note: 'MagicOS 11.0.0.110 (MLY-AN00)',
),
```
> 未登记的内核会在「环境检查」**被拦住**，不会盲写错误地址；手填后会按内核版本存成自定义记录。

**② 生成离线符号表**（⑥ 用）

```bash
adb shell su -c 'cat /proc/kallsyms' > kallsyms_<ver>.txt      # 需要一次 root，或用镜像提取
python3 scripts/mk_symtab.py kallsyms_<ver>.txt assets/kallsyms_<ver>.bin.gz
```
- 解析时**必须跳过 `[modname]` 行**：模块里的同名 static 符号会 last-wins 覆盖核心导出，
  导致 ⑥ 写到模块自己的假地址。
- 表里有 69 个**未导出**符号（`ksupatch` 用绝对地址绑定），所以符号表是必需的，不能靠 `kallsyms_lookup_name`。
- 98260 路线运行期用模板 UND + 离线表生成 `syms_61258.txt`（`lib/ksu_syms.dart`；v3.3.2 = 245 行 / v3.3.1 = 226 行；`assets/98260/syms_61258.txt` 仅兜底/种子），见 §6.4；64560 路线预检也会打印离线表对模板 UND 的覆盖率（v3.3.2 = 242/242）。

**③ 校准 cred 布局 / tracepoint id**（App 自动，可在日志核对）

| 项 | 期望 | 读法 |
|---|---|---|
| `sizeof(struct cred)` | 184 | `/sys/kernel/btf/vmlinux` 的 STRUCT `cred`（BTF kind 编号易错） |
| `fsuid` / `cap_effective` / `cap_bset` | `0x20` / `0x40` / `0x48` | 同上；无 BTF 时用 `cred_jar` 的 objsize 兜底 |
| `kmem_cache_alloc` tracepoint id | 324（本机） | `/sys/kernel/tracing/events/kmem/kmem_cache_alloc/id`（不可读时用默认值） |

**④ 模块编译门槛**（`assets/module.ko`）

| 门槛 | 做法 |
|---|---|
| vermagic | 与内核完全一致（含 `-4k` 后缀，**拼接前先剥掉**，否则出现 `-4k-4k`） |
| `__versions` | **用原始 `.ko` 当模板**重写 CRC；**不要用 `objcopy` 注入 `__versions`** —— 会重排段表，链接报 `overflow in relocation type 261` |
| `__kcfi_typeid_*`（27 个） | **保留原值**；清零会让 PREL32 溢出 |
| `.plt` | 目标内核若无 PLT，需 `-fno-plt` 或用直接调用形式 |

**⑤ KernelSU LKM 绑定**（⑥）

模板来源（两条路相同）：按本机管理器版本获取 / 本地上传的官方 LKM（`lib/ksu_lkm.dart`；详见
[docs/07-ksu-332-adaptation.md](docs/07-ksu-332-adaptation.md)）。绑定有两条路：
- **64560：官方 LKM + `ksupatch` + `ml2`**（本项目在用）：`ksupatch` 把 `.ko` 里的符号重定位改成 kallsyms 绝对地址
  （主路径 `/proc/kallsyms`，兑底 `--table` 离线表 + slide），`ml2` 再 `finit_module`；需 root 才能读 `/proc/kallsyms`；
  预检会打印离线表对模板 UND 的覆盖率（v3.3.2 = 242/242）；
- **98260：`rk98260_kopatch` + `finit`**：用本 boot 的 slide + 运行期生成的 `syms_61258.txt` 给 KSU 模板打补丁
  （vermagic + SHN_ABS），再 `finit(ksu_ready.ko)`，由 `ksud`（从本机管理器 APK 提取）子命令完成用户态收尾；
- **改 vermagic 直接装**：`.modinfo` 段可搬移重写，但 MODVERSIONS CRC 必须与目标内核一致，否则 `invalid module format`。

### 6.2 验证顺序（别跳步）

1. **QEMU 离线**（里面是 root，可随便折腾）：
   - `slub_debug=FZPU` 判 UAF 是否真的发生；
   - `/proc/pagetypeinfo` 判释放页进的 migratetype 桶对不对（`page_alloc.shuffle=0` 做 A/B）；
2. **真机判据**：`/proc/sys/kernel/random/boot_id` 连读两次不同 ⇒ 零写成功（`proc_do_uuid` 的 `data==NULL` 分支）；
   > 不要用 boot_id 当 landing 判据（会被前一次的写污染），landing 看载体页里 node 自写地址能否读回。
3. **小步上真机**：先只跑 ①（permissive），确认 `getenforce` → Permissive，再跑后面的阶段。

### 6.3 常见坑

| 坑 | 后果 | 规避 |
|---|---|---|
| 用 `init_boot.img` 提内核 | 拿不到 kernel，physBase 全靠猜 | 只用 `boot.img` |
| vermagic 重复拼 `-4k` | 模块 `invalid module format` | 拼接前剥后缀 |
| `objcopy` 注入 `__versions` | 段表重排 → 重定位溢出 | 以原始 `.ko` 做模板重写 |
| 清 `__kcfi_typeid_*` | PREL32 溢出、装载崩 | 保留原值 |
| kallsyms 解析没跳 `[modname]` | 符号被模块 static 覆盖 | 过滤 `[` 开头的行 |
| `mode 3` 在 `parent=0` 时用 | 写 `*(0x8)` → NULL 解引用 panic | 指针写一律 `mode 4` |
| 资产重复写（9MB 经 Shizuku） | 拖慢且自身成为干扰源 | 逐文件比对大小，一致就跳过 |
| 98260 运行期跑 `adb shell` / 轮询 | 外来分配抢走目标页、`cap16=0` | 不操作手机；App 运行期不 spawn shell |

### 6.4 98260 路线的额外适配面

98260 不只是 5 项标定：`rk98260` 与 `syms_61258.txt` 都是按 `6.12.58-android16-6-g3a7ac1674240-abogki541502914`
这个镜像编的，换内核要重编这些资产（lab 源码，见 `scripts/prepare_assets_98260.sh` 头部路径）：

- **`symtab`**：运行期由 App 用模板 UND + 离线表生成 `<name> 0x<link_addr>` 表（`lib/ksu_syms.dart`；
  v3.3.2 = 245 行 / v3.3.1 = 226 行，`_printk 0xffffffc08012c944`；`rk98260_kopatch` 用）；缺符号/缺 `_printk` 会在
  预检被拦（`syms 表不可用`）；若缺关键符号会反映在 kopatch 的 `MISSING`/`KO_PATCH_RC`
  与 `ksu-slide`/`ksu-patch` 判据里（见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) §5）；
- **`rk98260_kopatch`**：按目标内核的 KSU 模板与符号，重算 `vermagic + SHN_ABS` 补丁；
- **`rk98260`**：ONE_SHOT 二进制本身也内置了镜像相关偏移，只验证过 6.12.58；其它内核在 env 阶段
  被 `lookupKernel()` 拦住并提示「98260 路线只验证过这个内核」；
- **前提**：干净 boot（Enforcing、`load ≤ 25`、无 `kernelsu`）；运行期不 adb 轮询、不 spawn shell；
  资产 9 件（`资产 n/9`）；温度闸在共享预检 `_preflight()` 里统一过一次。

> 更细的推导过程（每个偏移怎么来、哪些路已证伪）见 [`docs/03-roadmap.md`](docs/03-roadmap.md)
> 与 [`docs/01-cve-2026-64560.md`](docs/01-cve-2026-64560.md)；98260 的细节见
> [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md)。


## 依赖与来源

### 运行时 / 构建依赖

| 依赖 | 版本 | 仓库 |
|---|---|---|
| Flutter SDK | 3.24.5 | https://github.com/flutter/flutter |
| flutter_svg | ^2.1.0 | https://github.com/dnfield/flutter_svg |
| Shizuku API / Provider | 13.1.5 | https://github.com/RikkaApps/Shizuku-API |
| Shizuku（App，需用户安装） | 13.x | https://github.com/RikkaApps/Shizuku |
| KernelSU（LKM 模板 / 用户态） | 跟本机管理器版本走：按 `v<versionName>` 取官方 LKM（如 v3.3.2 / 32767 的 6.12.76 LKM）；98260 另用管理器 APK 的 `libksud.so` / `libadbroot.so`；内置 v3.3.2 仅兜底/种子 | https://github.com/tiann/KernelSU |
| Android Gradle Plugin / SDK | minSdk 26 · targetSdk 34 | https://android.googlesource.com/platform/tools/base/ |

### 素材 / 规范

| 素材 | 用途 | 来源 |
|---|---|---|
| `assets/github.svg` | 顶栏 GitHub 猫图标 | https://github.com/simple-icons/simple-icons（CC0） |
| `assets/98260/rk98260.gz` | 98260 路线的 ONE_SHOT 全链二进制（§177 改名） | 自研（lab `rk98260`） |
| `assets/98260/rk98260_run.sh` | 98260 设备侧 runner（固定 env → `timeout … ./rk98260` → `.done`） | 自研 |
| `assets/98260/rk98260_kopatch.gz` | 按本 boot 的 slide 给 KernelSU 模板打补丁（vermagic + SHN_ABS；§177 自研，不再用 MagicRoot 的 ko_patch） | 自研（`lab/rk98260/rk98260_kopatch.c`） |
| `assets/98260/tiny` | 98260 `EXEC_TARGET` 336B 死循环 stub | 自研 |
| `assets/98260/syms_61258.txt` | 98260 kopatch 符号 link 地址表**兜底/种子**（v3.3.2 245 行；运行期由模板 UND + 离线表生成） | 自研（按 6.12.58 镜像导出） |
| `assets/98260/ksud_kernelsu.manager.gz` | KernelSU 用户态 ksud（**v3.3.2 兜底**；正常从本机管理器 APK 提取；默认 `KSU_MODE=install`：固定全套子命令 install/feature/post-fs-data/services/boot-completed/sepolicy/resetprop/initrc/su） | KernelSU（GPL-2.0） |
| `assets/98260/libadbroot.so.gz` | KernelSU 的 libadbroot.so（**v3.3.2 兜底**；正常从管理器 APK 提取；`ksud install --libadbroot` 用） | KernelSU 管理器 APK（GPL-2.0） |
| `assets/module.ko`、`assets/ksu_template.ko.gz` | 98260 复用 64560 的资产（部署为 `module.ko` / `ksu-template.ko`；后者被当场 kopatch）；`ksu_template.ko` 仅作 **v3.3.2 内置兜底/种子**（运行期模板来自下载/上传） | 本仓库（`module.ko` 自制；`ksu_template.ko` 为 KernelSU v3.3.2 官方 LKM） |
| `assets/` 下的 64560 原生载荷 | x645 / pc / ksupatch / ml2 / koquery / kallsyms_6.12.58.bin.gz / module.ko / ksu_template.ko | 本项目自行编译；原生源码在本地 `../cve-2026-64560`（未随本仓库发布）；98260 的 `rk98260` / `rk98260_kopatch` / `rk98260_run.sh` / `tiny` 源码在本地 lab（见 `scripts/prepare_assets_98260.sh`） |
| 漏洞编号 CVE-2026-64560 | 内核 `posix-cpu-timers` 在 exec 竞态下的 UAF | 本项目自研 PoC，见 [`docs/01-cve-2026-64560.md`](docs/01-cve-2026-64560.md) |
| 漏洞编号 CVE-2026-98260 | ONE_SHOT 一发全链（独立路线） | 本项目自研 PoC，见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) |

### 本项目

- 仓库：https://github.com/No-World/rootkit
- 问题反馈：https://github.com/No-World/rootkit/issues

## 贡献与分支规则

`main` **只接受 PR 合并和发版**，不接受直接推送；新功能/修复一律开分支走 PR，
CI `build-debug` 绿了才合并。发版 = 合并进 `main` → 打 tag → 发布 Release（CI 自动构建并挂 APK）。

完整流程见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 技术资料

| 文档 | 内容 |
|---|---|
| [`docs/01-cve-2026-64560.md`](docs/01-cve-2026-64560.md) | 漏洞机制、两个写原语、cred 两阶段写、模块加载三门槛、KSU 三种符号绑定、实测量化 |
| [`docs/02-architecture.md`](docs/02-architecture.md) | App 架构：Shizuku 双接口、阶段机、资产流水线、5 项自动校准、体积与失败面、共享温度闸/就绪度 |
| [`docs/03-roadmap.md`](docs/03-roadmap.md) | 适配其他内核的步骤、rootless 路径、稳定性与风险表、明确不做/不可达的项 |
| [`docs/04-benchmark.md`](docs/04-benchmark.md) | **实测基准**：160+ 发参数 A/B（管道页预算、喷页量、delete 线程、阈值）、成功率/panic 统计、可复现命令与判定口径，以及「温度因素被数据推翻」的更正记录 |
| [`docs/05-64560-align.md`](docs/05-64560-align.md) | 64560 优化合入主线（P1-9 / P1-11 / P1-10）：x645 的真实源码是 `exploit_64560_arw.c`、三项对齐、资产重编 md5、`force_feature` 为何不传、2026-12-24 真机验证结果；§8 issue #14 延迟 panic 修复 |
| [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) | **CVE-2026-98260 独立路线**：为什么独立而不是替换 64560、打包的 9 个资产、Shizuku 下的执行命令/参数、日志判据与阶段/进度、失败归因/提示表、真机验证清单 |
| [`docs/07-ksu-332-adaptation.md`](docs/07-ksu-332-adaptation.md) | **KernelSU LKM 模板跟本机管理器版本走**（PR #24）：管理器版本读取 → 弹窗选 GitHub 获取/本地上传/取消 → ELF/版本/HTML/sha256 校验 → 按版本缓存 → syms 表运行期生成 → ksud/libadbroot 从管理器 APK 提取 → 版本闸「管理器↔LKM 一致」；含 v3.3.2 适配记录与真机验证（含 3.3.2↔3.3.1 降级/升级） |

## 许可证

本仓库的**原创代码**采用 [MIT License](LICENSE)，Copyright (c) 2026 No-World。

第三方组件不在此许可范围内，遵循其各自许可证：

| 组件 | 许可证 |
|---|---|
| KernelSU（`assets/ksu_template.ko*`、`assets/98260/ksud_kernelsu.manager.gz`、`assets/98260/libadbroot.so.gz`） | GPL-2.0；对应源码、修改工具与 NOTICE 见 [`third_party/kernelsu/`](third_party/kernelsu/) |
| Shizuku API / Provider | Apache-2.0 |
| flutter_svg | MIT |
| Simple Icons（`assets/github.svg`） | CC0-1.0 |

分发本项目的 APK 或二进制时，请同时遵守上述第三方许可证；尤其是 KernelSU 的 GPL-2.0 义务。

> §177（2026-12-25）起，98260 路线改为**全自研**：二进制 `rk98260` / `rk98260_kopatch` 都是本仓库自己的代码，不再使用 MagicRoot 的 `ko_patch`（`third_party/magicroot` 与 AGPL 声明已删除）；`ksud_kernelsu.manager` 与 `libadbroot.so` 是 KernelSU 的文件（GPL-2.0，同 `third_party/kernelsu/` 声明）。

`assets/ksu_template.ko` 是 KernelSU v3.3.2 官方 LKM 的**内置兜底/种子**（SHA256 `88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85`，472256 B；运行期模板按本机管理器版本从 GitHub 获取或本地上传），本仓库的 `third_party/kernelsu/source/kernel/` 是对应源码；APK 内也随包携带 `assets/third_party/kernelsu/COPYING` 与 `NOTICE`。`assets/98260/ksud_kernelsu.manager.gz` / `libadbroot.so.gz` 也是 v3.3.2 官方管理器 APK 的文件（GPL-2.0，同一份 NOTICE）；运行期从用户本机管理器 APK 提取的 `libksud.so` / `libadbroot.so` 与从 GitHub Release 下载的官方 LKM 同样受 KernelSU GPL-2.0 约束。
