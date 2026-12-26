# RootKit · 越狱助手（Flutter + Shizuku）

> ## ⚠️ 先看这一条：不打算 root 的话，请直接升级系统
>
> 本工具利用的是内核漏洞 **CVE-2026-64560**（`posix-cpu-timers` 在 exec 竞态下的 use-after-free）。
> **只要系统没打补丁，任何一个普通 App 都能拿它提权** —— 也就是说：
> **你不运行本工具，不代表别人不会用它。**
>
> | 你的情况 | 该做什么 |
> |---|---|
> | 只是好奇 / 不打算长期 root | **立刻升级系统**（设置 → 系统和更新 → 软件更新），升级后本工具失效 —— 这正是你要的结果 |
> | 明确要 root、并接受风险 | 继续往下读；但请**先备份数据**，并知道这里记录的全部副作用 |
>
> - 判断是否受影响：设置 → 关于手机 → **Android 安全补丁级别**。本项目实测机型为
>   MagicOS 11.0.0.110 / **ASB-2026-09**，**该版本仍受影响**；厂商通常在此之后的补丁里修复。
> - 升级后一般无法回退到低版本，root 状态也会一并消失（这属于"恢复原厂安全状态"）。
> - 本工具会把设备置为 `SELinux=Permissive` 并加载自制内核模块，**这会削弱整机安全性**，
>   请只在自有设备、且清楚后果的前提下使用；公共设备、他人设备一律不要用。

---

把本项目的 root 链（CVE-2026-64560 → cred 两阶段写 → 自制内核模块 → KernelSU LKM）
打包成手机端 App：**Shizuku 提供 shell 身份，App 负责编排、显示阶段/状态/成功率/建议**，
KSU 加载成功后自动跳转 KernelSU。

| 关键指标（实测） | 数值 |
|---|---|
| 单发命中率 | ① permissive **77%**（24/31）· ③④ cred 写 **59%**（57/96） |
| 单轮（一次运行）成功率 | **≈65%**（唯一损失是命中后 landing 失败导致的内核 panic 重启） |
| 3 轮内成功率 | **≈96%** |
| 一次提权耗时 | 顺利 ≈3 分钟 · 中位 **≈4 分钟** · 不顺 ≈6 分钟（每发爆破固定 16.4 秒） |
| 已知副作用 | ~~命中后 5–9 分钟 panic 重启~~（**issue #14 已修**：mode3 哑节点终止链 `P645_PTRW_TERM`，真机 30 分钟无 panic，见 `docs/05-64560-align.md` §8）；`selinux_state.initialized` 被清零（模块加载后恢复） |

---

## 1. 它做什么

```
   环境检查 · 资产部署   （x645 / pc / module.ko / ml2 / ksupatch / ksu_template.ko → /data/local/tmp/rk；
                          资产已在位时逐文件比对大小跳过写入，校准照跑）
① SELinux → Permissive   （零写 selinux alias，最多 4 轮 × 4 发，单发 77%）
② 候选进程捕获 cred      （perf kmem_cache_alloc(324) + 一次成功 capset）
③ 零写 cap_bset          （cred+0x48 = 0，最多 3 轮 × 8 发，按 bit16 排序目标）
④ 指针写 cap_effective    （`3:cred+0x38:cred+0x40`；值节点改挂同一 cred 的全零 cap 区 `cred+0x30` 当哑节点
                          （`P645_PTRW_TERM`，默认开）⇒ 收尸时 `leftmost` 归零、不进颜色回溯 ⇒ 不再有延迟 panic）
⑤ 加载模块 → uid=0       （候选自己 finit_module；模块做 uid=0 + 全 caps + 恢复 selinux initialized + 起 5556 root shell）
⑥ 补丁 + 加载 KernelSU   （ksupatch 写 kallsyms 绝对地址 + ml2 装载 LKM；uargs：allow_shell=1 + 强制关 shell_su_adb_only）
⑦ su 验证 · 跳转         （su -c id 通过 → 自动打开 KernelSU；成功后状态变为「越狱成功」）
```

界面上每个阶段有：**状态**（待执行/进行中/成功/失败）、**命中率**（tries/hits）、
**当前建议**（基于命中率、是否重启、失败阶段给出可操作提示），底部实时日志。

---

## 2. 环境要求

- 设备：**仅本机内核镜像** —— 荣耀 Magic9（MLY-AN00），
  `6.12.58-android16-6-g3a7ac1674240-abogki541502914`（MagicOS 11.0.0.110 / ASB-2026-09）。
  - 判据是**完整 vermagic 字符串**，不是"6.12.58"这个大版本：
    同型号 OTA 换了内核构建号、或其它荣耀机型的 6.12.58，都会因为
    `physBase` / `selinux_state` 偏移 / 模块 vermagic / 离线符号表 不同而**在「环境检查」被拦住**；
    例外：只差 `-4k` / `-8k` / `-16k` 页大小后缀的按**同一镜像**处理（`lookupKernel` 会归一化），
    但也只限已验证过的机型 —— 同镜像不等于同内存布局，能跑通要实测；
  - 想支持别的内核，按 [§6 适配其他内核](#6-适配其他内核换机型--换内核版本) 重做 5 项标定；
- **Shizuku** 已安装并运行（无线调试启动；重启后需重新启动）；
- **KernelSU 管理器 App 必须已安装**（`me.weishu.kernelsu`）—— **不再写死版本，模板跟本机管理器版本走**：
  - App 启动（及 Shizuku 授权后）读 `dumpsys package me.weishu.kernelsu` 的 versionName + versionCode；
    按管理器 versionName 取 `tiann/KernelSU` 的 `v<versionName>` Release 的内核对应官方 LKM
    （`lkm-aarch64-android16-6.12_kernelsu.ko`，由 `uname -r` 的 `androidNN-a.b` 推导）。
  - **不自动下载**：没有本地 LKM 缓存、或管理器版本与已缓存/上传的 LKM 不一致时，启动弹窗（取消后点
    「开始越狱」会再弹）让用户选：**从 GitHub 获取**（进度条）/ **本地上传 .ko**（SAF 选文件）/ **取消**；
    本地上传与在线下载走同一套校验（ELF64 aarch64 + 内嵌 `welcome to KernelSU version <versionCode>`
    与当前管理器 versionCode 一致）。未就绪不允许开始（按钮「获取 LKM 后开始」+ 原因）。
  - 成功获取/上传后按版本缓存到 App 私有目录（`ksu_template/lkm_<asset>_v<ver>_c<code>.ko`）；
    管理器升级/降级/重装后旧缓存自动失效并被清理；选项页可以查看当前 LKM 版本/来源/清除。
  - 98260 的 `syms_61258.txt` 用模板 UND + 离线表**运行期生成**；`ksud`/`libadbroot` 从**本机管理器 APK** 提取
    （失败且管理器恰好是 v3.3.2 时回退内置 gz）。内置 `assets/ksu_template.ko(.gz)` 仅作 v3.3.2 可选兜底/测试种子。
  - 预检（两条路线共用）会重新确认模板与当前管理器版本一致（离线，不自动下载），不一致就拦。
    详见 [docs/07-ksu-332-adaptation.md](docs/07-ksu-332-adaptation.md)。
  v3.3.1 起内核把管理器包名固定为 `me.weishu.kernelsu`（改包名/重打包的不再被识别）；
  加载后会用 `ksud debug info` 核对内核侧 `version` == 管理器 versionCode（`uapi_version` 读到即可），
  不符或读不到即判失败。
  `shell_su_adb_only`（设置页「限制 Shell 仅可通过 ADB 获取 Root」）若打开，会让 Shizuku
  这类脱离 adbd 的 shell 调 `su` 被拒 —— ⑥ 回退路径与 98260 路线加载时用 `force_feature=shell_su_adb_only:0`
  强制关掉它；64560 自加载路径（`assets/pc` 内置参数）暂只带 `allow_shell=1`，若 ⑧ 失败先关掉该开关。
  **`su` 是这个管理器释放到 `/data/adb/ksu/bin` 的**，没装它 → 模块能加载、⑧ 一定没有 `su`。
  环境检查会先探测：没装就直接拦下并提示，不会白跑几分钟。
  **不需要点管理器里的「安装/修复」**——那是解锁后改 boot.img 的注入流程，与本路径无关：
  App 在加载完模块后会自己执行 `libksud.so install`（KernelSU 源码里管理器"安装"按钮的第二步），
  把 `/data/adb/ksud` 放好，`su` 才会被内核劫持出来（`kernel/feature/sucompat.c`）。
  已实测同内核镜像的其它机型（荣耀 WIN RT2 / BRT-AN00、荣耀 Magic8 Pro / BKQ-AN10）
  也能通过 ①–⑦（机型清单见 [docs/03-roadmap.md](docs/03-roadmap.md) 顶部状态段）。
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
bash scripts/prepare_assets.sh                              # 从 ../cve-2026-64560 生成原生载荷
LAB=/path/to/cve-2026-64560 bash scripts/prepare_assets.sh   # 源码不在 ../ 时用 LAB 指定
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
- `lib/chain.dart`：阶段机 + 重试 + 命中率统计 + 建议
- `lib/chain98260_env.dart` / `lib/chain98260_log.dart`：**CVE-2026-98260 独立路线**（ONE_SHOT 一发全链）的
  env/命令构造与日志解析（纯 Dart，可离线单测；见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md)）
- `assets/`：x645(exploit，编自 `../cve-2026-64560/exploit_64560_arw.c`)、pc(候选探针)、module.ko(pwn4 模块)、ml2(加载器)、ksupatch、`ksu_template.ko`（v3.3.2 内置兜底/测试种子；运行期模板来自下载/上传）
- `assets/98260/`（§177 改名 + 自研 kopatch）：`rk98260`（ONE_SHOT 全链二进制）/ `rk98260_run.sh`（设备侧 runner）/ `rk98260_kopatch`（自研，按当场 slide 给 KSU 模板打补丁）/ `tiny`；`syms_61258.txt` / `ksud_kernelsu.manager` / `libadbroot.so` 运行期分别由模板生成 / 从管理器 APK 提取（内置仅为 v3.3.2 兜底）；`module.ko` 与 `ksu_template.ko` 的内置兜底复用 64560 的资产

---

## 4. 使用要点

- **两条路线（选项 → 路线，默认 64560）**：
  | 路线 | 做什么 | 状态 |
  |---|---|---|
  | **64560**（默认） | 原 8 阶段链：permissive → 候选 cred → 零写 cap_bset → 指针写 cap_effective → 模块 → KSU → su | 见 §1–§6 |
  | **98260**（新，独立路线） | ONE_SHOT 一发全链：一次 UAF → uid0+enforce=0+cap16 → 当场 slide/ko_patch → finit(module.ko) → finit(KernelSU) → ksud → su = `u:r:ksu:s0` | App 真机验证 2026-12-25 **attempt 1/30 一发全链成功**（lab 5/5）；详见 [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) |
  98260 只验证过 `6.12.58-android16-6-g3a7ac1674240-abogki541502914` 这个内核；运行期间 **不要跑 `adb shell` 轮询**
  （§176：外来分配会抢走目标页），要求干净 boot（Enforcing、load ≤ 25、无 kernelsu）。切回 64560 即恢复原链。
  98260 与 64560 一样在开跑前走温度闸（选项→温度闸强度，默认中等：>44°C 等温、最多 3 分钟，
  等满仍 >55°C 放弃并写清原因；两条路线共用共享预检 `_preflight()` 里的一次检查，**预检通过后才开始跑链**，
  链内与运行期间绝不调用），开跑温度会记进 98260 日志
  （`[98260] 开跑温度 xx.x°C，来源 /sys/class/thermal/thermal_zone0/temp`）。
  **状态监控（状态条最前面）会直接显示当前用的 CVE 号**：`CVE-2026-64560` / `CVE-2026-98260`
  （选项里路线说明也带 CVE 编号）。
- **KernelSU LKM 模板（跟本机管理器版本走；不自动下载）**：启动只检查本地缓存/上传；
  若**没有 LKM 缓存**或**管理器版本与已缓存/上传的 LKM 不一致**，会弹「KernelSU LKM 模板」弹窗让选：
  **从 GitHub 获取**（按管理器 `v<versionName>` 取官方 LKM，带进度条 + sha256/ELF/版本校验）、
  **本地上传 .ko**（SAF 选文件，同样校验 `welcome to KernelSU version <versionCode>` 与管理器一致）、**取消**。
  取消后再点「开始越狱」会再弹；未就绪时按钮显示「获取 LKM 后开始」、不启动链。
  选项页 → KernelSU LKM 模板可看当前版本/来源/符号表覆盖，并有「从 GitHub 获取 / 本地上传 .ko / 清除 LKM 缓存」。
  缓存按版本存 App 私有目录（管理器升级/降级/重装自动失效）；98260 的 `syms_61258.txt` 运行期由模板 UND 生成，
  `ksud`/`libadbroot` 从管理器 APK 提取。详见 [docs/07](docs/07-ksu-332-adaptation.md)。
- **打开 App 会先探测现状**（Shizuku 授权后自动执行，无需点开始）：顶部显示
  `现状：SELinux=… · KSU 已/未加载 · su 可用性 · 资产 n/4`（98260 路线为 `n/8`）。
- **更新检查**（选项里可关，默认开）：启动 2 秒后向 GitHub 读最新**正式** Release
  （`/releases/latest`，PR 预发布不算），与本机版本按数字分段比较；有新版时状态条多一颗
  琥珀色胶囊「新版本 vX.Y.Z」并在没跑链时弹一次窗（可「跳过此版本」）。
  「去下载」= **打开对应的 Release 页面**（APK 挂在那个 Release 里）。
  网络不通只写一条 `[update] 检查失败：…` 日志，**不影响越狱主流程**；
  选项里的「检查更新」可随时手动查（带当前/线上版本与失败原因）。
- **已满足的阶段自动跳过并显示为完成态**（对勾 + 「已满足（跳过）· 原因」，进度计入 n/8）：
  | 探测结果 | 跳过 |
  |---|---|
  | `su -c id -u` = 0 | **全部跳过**，状态直接「已越狱成功（无需操作）」，点开始也只弹成功窗 |
  | `/proc/modules` 有 `pwn*` 但无 `kernelsu` | ①–⑤ 全跳过，从 ⑥ 起跑 |
  | `getenforce` = Permissive | ① |
  | 资产已在 `/data/local/tmp/rk` | 重复写入（仍校验大小，校准照跑） |
- **Shizuku 授权状态每 3 秒轮询**：右上角盾牌 绿=已授权 / 橙=未授权（掉线后自动恢复）。
- **右上角重启是下拉菜单**：软重启（只重启系统框架，KSU 模块保留）/ 正常重启。
- **每次重启后**：Shizuku 会停 → 重新启动 Shizuku → 打开本 App → 点「开始越狱」。
- 单轮约 3–6 分钟；失败会按阶段重试，日志里能看到 `CAPBND_ZERO` / `CAPEFF_OK` / `ROOT_OK` 等判据。
- 中途设备若 panic 重启：历史上是「命中后 5–9 分钟的延迟崩溃」（issue #14，**2026-12-25 已修**：
  `P645_PTRW_TERM` 哑节点终止链）；现在还剩的 panic 是「**命中后落位失败**」（回收没抢到那页，
  见 `docs/04-benchmark.md` 的 ~19%/shot）。App 会提示"设备重启，需重新启动 Shizuku"。
- 成功后：`su` 可用（`allow_shell=1` + 强制关 `shell_su_adb_only`，shell 免审批），App 自动跳到 KernelSU；
  KSU 面板会显示「工作中 [越狱模式]」。
- 同一个 boot 内重复运行：模块名会随机化（`pwn4` → `pwnX`），避免 EEXIST。

---

## 5. 已知限制

- **跑完链后个别系统 App 异常**（v1.0.15 及更早的已知问题，**v1.0.16 已修**）：
  相机闪退、电话自杀、输入法/应用「启动超时」。根因是 permissive 的 8 字节零写把
  `selinux_state.initialized`（+1）一起清零，导致 binder 取不到 SELinux 上下文。
  修复后零写落点改为 `selinux_state − 7`，只清 `enforcing`。
  若你用的是旧版并已中招：**硬重启**恢复（软重启只重启 zygote，内核状态不变，无效）。


- **成功率（真机 120+ 发实测，详见 [`docs/04-benchmark.md`](docs/04-benchmark.md)）**：
  `PRE_PIPES` 从 20000 调到 512 后，落位率 **62% → 80%**（A/B 各 26 发）。
  失败主要是"命中后落位失败 → 内核 panic 重启"，统计上约 **10–30%**。
  > 关于温度：网上常见"越热越差"的说法，**本项目自己的数据不支持**——
  > 179 发里 15 次 panic 全部发生在 ≤34°C，≥35°C 的 32 发没有 panic。
  > 但温度样本没有随机化（存在混杂），所以仍保留保守的温度闸（见选项「温度闸强度」；
  > 64560 / 98260 两条路线都在共享预检里过这道闸，预检通过后才开始跑链），只是它属于经验措施，不是被数据证明的结论。
- panic 重启后需 `pm install -r` 重装（APK 常驻 `/data/local/tmp/rk_latest.apk`，约 30 秒），然后重跑。
- 命中率还受屏幕/射频影响（App 每轮前会自动点屏 + 开飞行模式）；
- permissive 零写会清掉 `selinux_state.initialized`，本链用 pwn4 模块在拿到 root 后恢复；
- KSU 用的是 6.12.76 官方 LKM + kallsyms ABS 静态绑定（本机 69 个符号未导出），
  模块与内核结构体若有差异可能崩，属已知风险。


---

## 6. 适配其他内核（换机型 / 换内核版本）

App 里所有与内核强绑定的东西都集中在 5 个地方，换内核就是把这 5 处重新标定：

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

- **官方 LKM + `ksupatch`**（本项目在用）：模板（按本机管理器版本获取/上传）的 `.symtab`
  **具名 UND 符号**（v3.3.2 = 242 个）由 `ksupatch` 改成 kallsyms 绝对地址
  （PR#16 起还会把 `.modinfo` 的 vermagic 改写成目标内核 release + 修 SHN_XINDEX）；`ml2` 再 `finit_module`，
  uargs 为 `allow_shell=1 force_feature=shell_su_adb_only:0`（带空格整体作为一个参数；`ml2` 也支持多个 argv 自动拼接）；
  需 root 才能读 `/proc/kallsyms`（或用 `--table` 离线表 + slide；预检会打印离线表覆盖率，v3.3.2 = 242/242）；
- **为什么 6.12.76 的模板能在 6.12.58 上装**：官方 v3.3.2 LKM 带一个空 `__versions` 段（段存在、`sh_size=0`），
  内核 `same_magic(..., has_crcs=true)` 会忽略 vermagic 空格前的 release 只比较后缀，故不改 vermagic 也能加载；
  `ksupatch` 的 vermagic 改写是双保险。模板跟管理器版本走的流程/校验/弹窗/缓存见
  [docs/07-ksu-332-adaptation.md](docs/07-ksu-332-adaptation.md)。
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

> 更细的推导过程（每个偏移怎么来、哪些路已证伪）见 [`docs/03-roadmap.md`](docs/03-roadmap.md)
> 与 [`docs/01-cve-2026-64560.md`](docs/01-cve-2026-64560.md)。


## 依赖与来源

### 运行时 / 构建依赖

| 依赖 | 版本 | 仓库 |
|---|---|---|
| Flutter SDK | 3.24.5 | https://github.com/flutter/flutter |
| flutter_svg | ^2.1.0 | https://github.com/dnfield/flutter_svg |
| Shizuku API / Provider | 13.1.5 | https://github.com/RikkaApps/Shizuku-API |
| Shizuku（App，需用户安装） | 13.x | https://github.com/RikkaApps/Shizuku |
| KernelSU（LKM 模板） | 跟本机管理器版本走：按 `v<versionName>` 取官方 LKM（如 v3.3.2 / 32767 的 6.12.76 LKM）；内置 v3.3.2 仅作兜底/种子 | https://github.com/tiann/KernelSU |
| Android Gradle Plugin / SDK | minSdk 26 · targetSdk 34 | https://android.googlesource.com/platform/tools/base/ |

### 素材 / 规范

| 素材 | 用途 | 来源 |
|---|---|---|
| `assets/github.svg` | 顶栏 GitHub 猫图标 | https://github.com/simple-icons/simple-icons（CC0） |
| `assets/98260/{rk98260.gz,rk98260_run.sh,tiny}` | 98260 路线的 OneShot 全链二进制与设备 runner（§177 改名） | 自研 clean-room clone（lab `rk98260`） |
| `assets/98260/rk98260_kopatch.gz` | 按本 boot 的 slide 给 KernelSU 模板打补丁（vermagic + 242 符号 SHN_ABS；§177 自研，不再用 MagicRoot 的 ko_patch） | 自研（`lab/rk98260/rk98260_kopatch.c`） |
| `assets/98260/ksud_kernelsu.manager.gz` | KernelSU 用户态 ksud（**v3.3.2 兜底**；正常从本机管理器 APK 提取；§177 默认 `KSU_MODE=install`：固定全套子命令 install/feature/post-fs-data/services/boot-completed/sepolicy/resetprop/initrc/su） | KernelSU |
| `assets/98260/libadbroot.so.gz` | KernelSU 的 libadbroot.so（**v3.3.2 兜底**；正常从管理器 APK 提取；`ksud install --libadbroot` 用） | KernelSU 管理器 APK |
| 漏洞编号 CVE-2026-64560 | 内核 `posix-cpu-timers` 在 exec 竞态下的 UAF | 本项目自研 PoC，见 [`docs/01-cve-2026-64560.md`](docs/01-cve-2026-64560.md) |
| `assets/` 下的原生载荷 | exploit / 候选探针 / 内核模块 / 加载器 / 符号表 | 本项目自行编译；原生源码在本地 `../cve-2026-64560`（未随本仓库发布） |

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
| [`docs/02-architecture.md`](docs/02-architecture.md) | App 架构：Shizuku 双接口、阶段机、资产流水线、5 项自动校准、体积与失败面 |
| [`docs/03-roadmap.md`](docs/03-roadmap.md) | 适配其他内核的步骤、rootless 路径、稳定性与风险表、明确不做/不可达的项 |
| [`docs/04-benchmark.md`](docs/04-benchmark.md) | **实测基准**：160+ 发参数 A/B（管道页预算、喷页量、delete 线程、阈值）、成功率/panic 统计、可复现命令与判定口径，以及「温度因素被数据推翻」的更正记录 |
| [`docs/05-64560-align.md`](docs/05-64560-align.md) | 64560 优化合入主线（P1-9 / P1-11 / P1-10）：x645 的真实源码是 `exploit_64560_arw.c`、三项对齐、资产重编 md5、`force_feature` 为何不传、2026-12-24 真机验证结果 |
| [`docs/06-cve-2026-98260-route.md`](docs/06-cve-2026-98260-route.md) | **CVE-2026-98260 独立路线**：为什么独立而不是替换 64560、打包的 8 个资产、Shizuku 下的执行命令/参数、日志判据与阶段/进度、失败归因/提示表、真机验证清单 |
| [`docs/07-ksu-332-adaptation.md`](docs/07-ksu-332-adaptation.md) | **KernelSU LKM 模板跟本机管理器版本走**（PR #24）：读管理器版本 → 弹窗选「GitHub 获取（进度条）/ 本地上传 / 取消」→ ELF64/welcome version/HTML/sha256 校验 → 按版本缓存 → syms 表自动生成 → ksud/libadbroot 从管理器 APK 提取 → 版本闸改「管理器↔LKM 一致」→ 64560/98260 两条路线接入；含 v3.3.2 适配记录与真机验证 |

## 许可证

本仓库的**原创代码**采用 [MIT License](LICENSE)，Copyright (c) 2026 No-World。

第三方组件不在此许可范围内，遵循其各自许可证：

| 组件 | 许可证 |
|---|---|
| KernelSU（`assets/ksu_template.ko*`、`assets/98260/ksud_kernelsu.manager.gz`、运行时下载/提取的 LKM/ksud） | GPL-2.0；对应源码、修改工具与 NOTICE 见 [`third_party/kernelsu/`](third_party/kernelsu/) |
| Shizuku API / Provider | Apache-2.0 |
| flutter_svg | MIT |
| Simple Icons（`assets/github.svg`） | CC0-1.0 |

分发本项目的 APK 或二进制时，请同时遵守上述第三方许可证；尤其是 KernelSU 的 GPL-2.0 义务。

> §177（2026-12-25）起，98260 路线改为**全自研**：二进制 `rk98260` / `rk98260_kopatch` 都是本仓库自己的代码，不再使用 MagicRoot 的 `ko_patch`（`third_party/magicroot` 与 AGPL 声明已删除）；`ksud_kernelsu.manager` 与 `libadbroot.so` 是 KernelSU 的文件（GPL-2.0，同 `third_party/kernelsu/` 声明）。

`assets/ksu_template.ko` 是 KernelSU v3.3.2 的官方 LKM（SHA256 `88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85`，v3.3.2 内置兜底/种子），本仓库的 `third_party/kernelsu/source/kernel/` 是对应源码；APK 内也随包携带 `assets/third_party/kernelsu/COPYING` 与 `NOTICE`。`assets/98260/ksud_kernelsu.manager.gz` / `libadbroot.so.gz` 也是 v3.3.2 官方管理器 APK 的文件（GPL-2.0，同一份 NOTICE）；运行期从用户本机管理器 APK 提取的 `libksud.so` / `libadbroot.so` 与从 GitHub Release 下载的官方 LKM 同样受 KernelSU GPL-2.0 约束。
