/// App 版本号（唯一来源）
///
/// 同时被三处使用：标题栏显示、日志 `[diag:*] ver=` 行、与 pubspec.yaml 的 version 保持一致。
/// 改版本时这里和 pubspec.yaml 必须同步（CHANGELOG 也一起改）。
const String kAppVersion = '1.1.0';

/// 与本仓库 `assets/ksu_template.ko.gz` 同源的 KernelSU 管理器版本（严格匹配，见 `_preflight`）。
///
/// 模板 .ko 是 KernelSU **v3.3.2**（versionCode 32767）官方 6.12 LKM：
/// `assets/ksu_template.ko` 与上游 Release 资产逐字节一致
/// （SHA256 88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85、472256 B、
/// 242 个具名 UND 符号、strings 含 `welcome to KernelSU version 32767`）。
/// 运行期由 `ksupatch` 按目标内核改写 vermagic + SHN_ABS 绑定符号。
///
/// v3.3.2 相关事实（已核对源码）：
/// - `KERNEL_SU_UAPI_VERSION = 7`（v3.3.1 是 5；管理器/ksud 会按 UAPI 校验兼容性）；
/// - 管理器包名固定为 `me.weishu.kernelsu`（内核 KSU_PACKAGE_NAME）；
/// - feature 列表不变：`shell_su_adb_only` 仍为 id 6（默认关，管理器可开）；
/// - `ksud debug info` 可打印内核侧 `version` / `uapi_version` 用于加载后核对；
/// - `kernel/core/init.c` 仍主动 `kobject_del()` 隐藏 /sys/module/kernelsu。
///
/// 管理器版本/versionCode 现在**严格阻塞**：不等于本模板对应的 3.3.2 / 32767 时预检直接失败
/// （读不到也按「无法校验」失败），见 `lib/ksu_version_gate.dart`。
const String kKsuManagerVersion = '3.3.2';

/// 上面版本对应的管理器 versionCode（`dumpsys package me.weishu.kernelsu` 里的值）。
const int kKsuManagerVersionCode = 32767;

/// v3.3.2 内核侧期望的 `KERNEL_SU_UAPI_VERSION`（`kernel/include/uapi/supercall.h`）。
const int kKsuUapiVersion = 7;

/// v3.3.2 内核侧期望的 `KERNEL_SU_VERSION`（= 模板 strings 里的 KernelSU version 32767）。
const int kKsuKernelVersion = 32767;

/// 加载 KernelSU LKM 时要强制的 feature 值（`force_feature` 的 `<name>:<value>` 列表）。
///
/// v3.3.1 新增 feature `shell_su_adb_only`（#3882，内核默认关，管理器设置里可打开；v3.3.2 保留）：
/// 打开后 uid 2000 调 su 还必须能追溯到 adbd / ksu 域的祖先；Shizuku 是「从 adb shell
/// 启动后脱离 adbd」的守护进程，会被它拦死 ⇒ 加载时强制关掉，保证 ⑥⑦⑧ 可复现。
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
