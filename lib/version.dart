/// App 版本号（唯一来源）
///
/// 同时被三处使用：标题栏显示、日志 `[diag:*] ver=` 行、与 pubspec.yaml 的 version 保持一致。
/// 改版本时这里和 pubspec.yaml 必须同步（CHANGELOG 也一起改）。
const String kAppVersion = '1.1.0';

/// 内置兜底 KernelSU LKM 模板（`assets/ksu_template.ko.gz`）对应的管理器版本。
///
/// **新方向（PR #24 改为「模板跟本机管理器版本走」）**：运行期不再写死支持哪个 KernelSU 版本。
/// App 读本机管理器（`me.weishu.kernelsu`）的 versionName / versionCode → 去
/// `tiann/KernelSU` 的 `v<versionName>` Release 下载同版本官方 LKM（`lkm-aarch64-android16-6.12_kernelsu.ko`
/// 之类）→ 校验内嵌 `welcome to KernelSU version <versionCode>` 与管理器 versionCode 一致；
/// 下载/上传/缓存逻辑见 `lib/ksu_lkm.dart`、`lib/ksu_syms.dart`、`lib/ksu_version_gate.dart`。
///
/// 下面这几项**只在兜底时用**：
/// - 断网且没有同版本缓存时，如果本机管理器恰好也是 v3.3.2（versionCode 32767），
///   直接用 APK 内置的 v3.3.2 官方模板（与 GitHub 资产逐字节一致，见 [kKsuBundledTemplateSha256]）；
/// - 98260 路线的内置 `ksud_kernelsu.manager.gz` / `libadbroot.so.gz` 也是 v3.3.2 管理器 APK 的
///   文件（正常路径是从本机管理器 APK 里现提取；只有提取失败且管理器是 3.3.2 才兜底）。
const String kKsuBundledTemplateVersion = '3.3.2';

/// 内置兜底模板对应的管理器 versionCode（`dumpsys package me.weishu.kernelsu` 的值）。
const int kKsuBundledTemplateVersionCode = 32767;

/// 内置兜底模板（`assets/ksu_template.ko`）的 SHA256：
/// 与上游 `lkm-aarch64-android16-6.12_kernelsu.ko`（v3.3.2）逐字节一致（472256 B）。
const String kKsuBundledTemplateSha256 =
    '88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85';

/// 加载 KernelSU LKM 时要强制的 feature 值（`force_feature` 的 `<name>:<value>` 列表）。
///
/// v3.3.1 新增 feature `shell_su_adb_only`（#3882，内核默认关，管理器设置里可打开；v3.3.2 保留：
/// 打开后 uid 2000 调 su 还必须能追溯到 adbd / ksu 域的祖先；Shizuku 是「从 adb shell
/// 启动后脱离 adbd」的守护进程，会被它拦死 ⇒ 加载时强制关掉，保证 ⑥⑦⑧ 可复现。
/// 该 feature id 在 v3.3.1 / v3.3.2 都是 6；更老版本没有该 feature 时，未知 feature 名的
/// `force_feature` 项会被内核忽略（不报错）。
///
/// **不要**改成/加上 `adb_root:1`：adbd 以 ksu 域运行是「adb root」开关，与 ⑥⑦⑧ 无关，
/// 还会把管理器里的开关锁成 forced（不可切回）；旧写法 `ml2 ... force_feature=adb_root:1`
/// 还因为 argv[3] 被旧 ml2 丢弃而是空操作。
const String kKsuForceFeatures = 'shell_su_adb_only:0';

/// ⑥（64560 路线）用 ml2（finit_module）加载 `ksu_template.ko` 时传给内核的模块参数（uargs）。
///
/// - `allow_shell=1`：让 shell（uid 2000，Shizuku 就是它）无需管理器授权即可 su；
/// - `force_feature=$kKsuForceFeatures`：见 [kKsuForceFeatures]。
///
/// 注意：这是 finit_module 的 **uargs**，带空格必须整体作为 ml2 的单个参数传（加引号）；
/// `third_party/kernelsu/tools/modload.c` 现在也会把多个 argv 拼成一个 uargs，
/// 两种写法等价。98260 路线由 rk98260 自己拼 `allow_shell=1 force_feature=<KSU_FORCE_FEATURES>`，
/// env 里传的就是 [kKsuForceFeatures]。
const String kKsuLoadUargs = 'allow_shell=1 force_feature=$kKsuForceFeatures';
