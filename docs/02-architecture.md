# RootKit 架构（Flutter + Shizuku）

## 1. 总体分层

```
┌──────────────────────────────────────────────┐
│ Flutter UI（lib/main.dart + lib/ui/*）       │
│  · 单屏不滚动：状态卡 / 建议卡 / 日志卡        │
│  · 阶段进度=弹窗；日志=全屏(从卡片放大动效)     │
│  · 选项：自动点屏 / 常亮 / 关 WiFi·蓝牙 / 清理  │
└───────────────┬──────────────────────────────┘
                │ MethodChannel("rootkit/shizuku")
┌───────────────▼──────────────────────────────┐
│ Kotlin 通道（MainActivity.kt）                │
│  · run(cmd, stdinB64, timeoutMs) → {code,out,err,via}│
│  · 双接口自动适配（见 §2）                     │
│  · saveImage(asset,name)：assets → MediaStore  │
│  · filesDir / getPref / setPref / openApp      │
└───────────────┬──────────────────────────────┘
                │ Shizuku（shell, uid 2000）
┌───────────────▼──────────────────────────────┐
│ 设备侧（/data/local/tmp/rk）                   │
│  x645  exploit        pc  候选探针             │
│  module.ko 自制模块   ml2 finit 加载器          │
│  ksupatch / koquery  KSU 打补丁 / 读 CRC        │
│  ksu_template.ko 运行期模板  ksyms.bin.gz 符号表 │
└──────────────────────────────────────────────┘
```

UI 文件划分（`lib/`，`main.dart` 只剩 `RootKitApp` + `HomePage` 骨架）：

| 文件 | 职责 |
|---|---|
| `main.dart` | `RootKitApp` + `HomePage` 骨架（链生命周期：Shizuku 轮询 / 冷却计时 / 启动收尾 / 成功弹窗后续动作） |
| `update_controller.dart` | 更新检查的状态 + 逻辑（ChangeNotifier；`updater.dart` 只保留 GitHub API 请求 / 解析） |
| `ui/header.dart` | 头部状态卡 / 健康条（`healthRow` / `chip`）/ 建议卡 |
| `ui/home_app_bar.dart` | AppBar：主页 / 选项 / 重启菜单 / Shizuku 授权 |
| `ui/log_panel.dart` | 日志卡 + 全屏日志 + 历史日志 + 两态气泡（灰「回到底部 ↓」/ 绿「新日志 ↓」）+ `logIsAtBottom` / `LogFollowState` / `copyLogs` |
| `ui/settings_sheet.dart` | 选项页（含 KernelSU LKM 模板：状态/来源/清除/上传/从 GitHub 获取） |
| `ui/bottom_bar.dart` | 开始越狱 / 停止 / KernelSU 三个按钮（LKM 未就绪时显示原因、点击弹获取弹窗） |
| `ui/app_links.dart` | GitHub 链接（主页 / third_party 合规材料） |
| `ui/dialogs/` | 成功 / 更新 / 校准 / 免责声明 / 阶段进度 / 重启确认 / **KernelSU LKM 模板（获取·上传·进度）** 弹窗 |
| `ksu_lkm.dart` | KernelSU LKM 动态解析（资产名/Release 解析/HTTP 下载/LKM 校验/按版本缓存/上传存储） |
| `ksu_syms.dart` | ELF `.symtab` UND 解析 + 离线表 + 98260 syms 生成 + 64560 覆盖率检查 |
| `ksu_version_gate.dart` | 版本闸：管理器版本读取、LKM↔管理器 consistency、`ksud debug info` 核对 |

## 2. Shizuku 双接口

| 路径 | 说明 |
|---|---|
| `Shizuku.newProcess()`（反射调用，13.1.5 里是 private） | 首选；返回标准 `Process`，流读写简单 |
| `IShizukuService.newProcess()` → `IRemoteProcess`（AIDL 直连） | 兜底；注意不同 Shizuku 版本的 `waitForTimeout` 签名可能不兼容（曾出现 `No enum constant TimeUnit`） |

`run()` 依次尝试，成功即把 `via` 字段回传，界面/日志可显示当前走的是哪条路径。
失败信息（含异常栈前 3 行）原样回传，便于定位是权限、版本还是命令本身的问题。

## 3. 阶段机（lib/chain.dart）

```
env(部署+校准) → ①permissive → ②probe cred → ③零写 cap_bset
        → ④指针写 cap_effective → ⑤模块→uid0 → ⑥KSU → ⑦su 验证
```

设计要点：

- **每阶段独立状态**：`pending / running / ok / failed`，带 `tries/hits/runs` 与明细；
- **`guarded()` 包裹**：阶段抛异常只标该阶段失败；函数正常返回却没置状态 ⇒ 记为「未完成」，
  不会静默停在 pending（否则界面会一直显示“执行中”且无错误）；
- **判据一律来自目标进程自报**（如候选进程自己读 `/proc/self/status`），不依赖外部 oracle；
- **重启感知**：每步比对 `boot_id`，一旦变化立即停止并提示；
- **重复执行安全**：模块名每轮随机（`pwn4` → `pwnX`）、日志文件名带毫秒+序号、
  起候选前 `pkill -x pc`、每发前后 `pkill -x x645`。

## 4. 资产流水线

1. 构建期：二进制放 `assets/`，除 `module.ko` 外都 `gzip -9`（APK 内体积 17.9MB → 见 §6）；
   来源见 `scripts/prepare_assets.sh`（源码在 `../cve-2026-64560`，可用 `LAB=` 覆盖）：
   **x645 ← `exploit_64560_arw.c`**（App 实际跑的载荷，不是 `exploit_64560.c`）· pc ← `probe_cand.c` ·
   ksupatch ← `ksupatch.c` · koquery ← `koquery.c` · ml2 ← `modload.c` · module.ko ← `pwn_mod.c`。
   **改了源码必须重跑脚本**：否则会出现「源码已改、APK 里还是旧构建」的假象；
   `test/payload_assets_test.dart` 用「只有新源码才编得出来的锚点串」拦这类不同步（纯 Dart，CI 能跑）。
2. 运行期（env 阶段）：`cat > 文件`（stdin 传 base64 二进制）→ `chmod 755` → `wc -c` 校验字节数
   （只校验文件名会把“半截文件”判成成功）；已存在且 md5 一致则跳过写入。
   **KernelSU 相关件不写死**（PR #24，见 [`docs/07-ksu-332-adaptation.md`](07-ksu-332-adaptation.md)）：
   `ksu_template.ko` 来自运行期模板（按本机管理器版本从 GitHub 获取/本地上传/同版本缓存，**不内置 LKM**），
   `syms_61258.txt` 用模板 UND + 离线表运行期生成，`ksud_kernelsu.manager`/`libadbroot.so` 从本机管理器 APK 现提取；
   仓库 / APK **不内置任何 KernelSU 二进制**（无模板 / ksud / libadbroot 兜底资产）。
3. 目录权限 `755`：该目录里的二进制会被 **root shell 以 root 执行**，
   若为 `777`，任何 App 都能替换 `ksupatch`/`ksu_template.ko` 实现提权；
4. 成功后（可选）：停 5556 root shell、删除原生件与 `/tmp` 临时文件，仅保留日志。

## 5. 5 项自动校准（lib/calib.dart + lib/known_kernels.dart）

| # | 项 | 来源 | 失败兜底 |
|---|---|---|---|
| 1 | vermagic | `/proc/version` | 用默认值并标红 |
| 2 | tracepoint id | `/sys/kernel/tracing/events/kmem/kmem_cache_alloc/id` | 沿用 324 |
| 3 | cred 布局 | **真 BTF 解析** `/sys/kernel/btf/vmlinux`（扫 STRUCT `cred` 成员） | `cred_jar` objsize + 标准布局 |
| 4 | module_layout CRC | 任意 vendor `.ko` 的 `__versions`（`koquery`） | 用内置值 |
| 5 | 内核物理基址 → selinux 别名 | **按内核版本命中内置记录**（`known_kernels.dart`） | `su -c 'grep "Kernel code" /proc/iomem'` → 成功则存为该版本记录；否则**阻止运行**，提示手填 |

- 校准结果持久化（含 `bootId`）；启动时若「首次 / 换 boot / 有失败项」自动重探；
- 别名算式：`alias = PAGE_OFFSET - memstart + physBase + 0x10000 + selinux_state_offset`
  （`0x10000` 是 `_stext - _text`），并用 `/proc/kallsyms` 的 `selinux_state` 交叉校验，不符即标红；
- 手填物理基址会按内核版本存成自定义记录，下次同内核直接命中。

## 6. 体积

| 阶段 | APK |
|---|---|
| `flutter create` 默认（3 ABI + 未压缩资产） | 43.6MB |
| 仅 arm64 + 资产 gzip | 16.5MB |
| + 离线符号表（1.07MB gz） | 19.1MB |
| 符号表瘦身到 394KB（只留 `T/D/B/R` + KSU 所需 242 个白名单） | **17.5MB** |
| + 收款码（2 张 512×512） | 17.9MB |

## 7. 失败面与提示

| 现象 | 根因 | App 的处理 |
|---|---|---|
| `Shizuku 未授权` | 未在 Shizuku 弹窗里允许 | 徽章可点，触发授权；Kotlin 侧 10s、Dart 侧 20s 双超时，避免永久挂起 |
| `资产部署失败` | 目录不可写 / 传输截断 | 逐文件 `wc -c` 比对字节数 |
| 阶段① 长时间不命中 | 息屏/doze、机身过热、射频干扰 | 每轮自动点屏；健康卡显示温度/唤醒/内存/posix slab；开跑前统一预检温度闸（64560/98260 共用一次）；建议卡给出可操作项 |
| ⑥ `kernelsu 未加载` | kallsyms 不可读 / 符号缺失 / 版本不符 | 先真地址、失败自动切离线表+slide；失败时把 `PATCH_RC / LOAD_RC` 写进阶段明细 |
| 命中后设备重启 | timerqueue 被写坏的固有副作用（5–9 分钟）—— **issue #14 已修**（`P645_PTRW_TERM` 哑节点终止链）；剩下的 panic 面是「命中后落位失败」（~19%/shot） | 检测 `boot_id` 变化并提示；界面提供「重启」按钮做正常重启 |

## 8. 开跑前的就绪度门（2026-12-01）

温度侧是「温度闸强度」（`TempGate` + `_cooldownGate()`：**轻/中/重/关闭**四档，10s 一次采样；
读数异常（0 / 超出 10–120°C）跳过，等满仍高于放弃线就放弃本轮并写清 `lastError`；
选「关闭」则任何温度都直接开打）：

| 档位 | 开始等（严格大于） | 最多等 | 等满仍高于（严格大于） |
|---|---|---|---|
| 轻 | 48.0°C | 6 轮 × 10s = 60s | 58.0°C 放弃 |
| 中（默认） | 44.0°C | 18 轮 × 10s = 3 分钟 | 55.0°C 放弃 |
| 重 | 40.0°C | 36 轮 × 10s = 6 分钟 | 50.0°C 放弃 |
| 关闭 | — | — | 任何温度直接开打 |

- 边界与实测口径一致：恰在 44.0°C 不开等（44.1°C 才等），等满恰在 55.0°C 照打（仅警告），>55.0°C 才放弃。
- **统一预检（两条路线共用）**：`_cooldownGate()` 只在共享的 `_preflight()`（env 预检，64560/98260 都会走，
  与 `requireManager` 无关）`末尾调用一次；**预检通过后才开始跑链**，链内各阶段（64560 的 permissive/phase1/phase2、
  98260 的 ONE_SHOT）**不再调用**；98260 运行期间严禁 adb/spawn（§176）。
  等满仍过热 ⇒ `_stop` + `lastError`（文案不变），env 阶段标 failed「温度闸未通过（机身过热）」，两条路线都不会开跑。
- **开跑温度日志**：98260 在预检通过后、启动 `rk98260` 前打印
  `[98260] 开跑温度 xx.x°C（<zone>，来源 /sys/class/thermal/thermal_zone0/temp）`（直读 sysfs，不 spawn）；
  64560 由 `[temp]` 日志给出温度与档位判断；`health['T']` 两者共用。
- 纯函数（`tempGateStep` / `tempGateAbort` / `tempTier`）由 `test/temp_gate_test.dart` 离线覆盖。

本节说的是**另一道门**：设备**就绪度**。

刚重启时 tracefs 可能没就绪、`kmem` 事件还没打开、可用内存不足 —— 这时硬跑会把命中率
直接打下去（历史现象：fresh boot 第一发容易中，同 boot 复发变差）。所以启动链路时先探一轮：

| 指标 | 判据 | 探针文件（shell 可访问） |
|---|---|---|
| tracefs 可写 | `echo 1 > tracing_on` 成功 | `tracing_on`(0666) |
| 原始环形缓冲可读 | `trace_pipe_raw` 能读 | `per_cpu/cpu0/trace_pipe_raw`(0440 `readtracefs`) |
| kmem 事件可用 | 写 `enable_event:kmem:kmem_cache_alloc` 成功 | `events/kmem/rss_stat/trigger`(0666) |
| 事件真能出记录 | kick 一次后 `trace` 里 `grep kmem_cache_alloc > 0` | `trace`(0666) |
| 内存够 | `MemAvailable ≥ 1.2 GB` | `/proc/meminfo` |

- 全部**不需要 root**（这正是 MagicRoot 的 `--check` 用的那套文件）。
- 实现：`lib/chain.dart` → `_probeReady()` / `_waitReady()`，在 `start()` 里 `_snapshotOptions()`
  之后调用；每 3 s 重试一次，最多等 `optReadySec`（默认 60 s，滑杆 0–180），超时也开跑。
- 选项里可**整项关闭**（`opt.ready=false`），关掉只打一行 `[ready] 就绪度检测已关闭（选项）`。
