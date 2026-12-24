/// App 版本号（唯一来源）
///
/// 同时被三处使用：标题栏显示、日志 `[diag:*] ver=` 行、与 pubspec.yaml 的 version 保持一致。
/// 改版本时这里和 pubspec.yaml 必须同步（CHANGELOG 也一起改）。
const String kAppVersion = '1.1.0';

/// 与本仓库 `assets/ksu_template.ko.gz` 同源的 KernelSU 管理器版本。
///
/// 模板 .ko 是 KernelSU v3.3.1（versionCode 32680）官方 6.12 LKM：
/// `assets/ksu_template.ko` 与上游 Release 资产逐字节一致（SHA256 7e25d684…），资产本身
/// 未改写；运行期由 `ksupatch` 按目标内核改写 vermagic 并把 225 个 UND 符号绑成 SHN_ABS。
///
/// 管理器的用户态协议要与内核侧一致，所以**管理器版本要跟模板对得上**：版本不符时
/// 不阻塞（多数 3.3.x 协议兼容），但会在日志里警告并要求确认。
///
/// v3.3.1 的两个相关变化已核对：
/// - 管理器改为按 UAPI 版本（本版 KERNEL_SU_UAPI_VERSION=5）判断兼容，不再卡精确版本号；
/// - 管理器包名固定为 `me.weishu.kernelsu`（内核 KSU_PACKAGE_NAME），本仓库预检用的就是它。
const String kKsuManagerVersion = '3.3.1';

/// 上面版本对应的管理器 versionCode（`dumpsys package me.weishu.kernelsu` 里的值）。
/// 仅用于日志/文案展示，版本比较仍按 versionName（Honor 输出带 `v` 前缀，见 `_normVer`）。
const int kKsuManagerVersionCode = 32680;

/// 加载 KernelSU v3.3.1 LKM 时要强制的 feature 值（`force_feature` 的 `<name>:<value>` 列表）。
///
/// v3.3.1 新增 feature `shell_su_adb_only`（#3882，内核默认关，管理器设置里可打开）：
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
