import 'dart:async';

import 'package:flutter/material.dart';

import 'chain.dart';
import 'ksu_lkm.dart';
import 'shizuku.dart';
import 'ui/app_links.dart';
import 'ui/bottom_bar.dart';
import 'ui/dialogs/calib_dialog.dart';
import 'ui/dialogs/disclaimer_dialog.dart';
import 'ui/dialogs/ksu_lkm_dialog.dart';
import 'ui/dialogs/reboot_dialog.dart';
import 'ui/dialogs/stages_dialog.dart';
import 'ui/dialogs/success_dialog.dart';
import 'ui/dialogs/update_dialog.dart';
import 'ui/header.dart';
import 'ui/home_app_bar.dart';
import 'ui/log_panel.dart';
import 'ui/settings_sheet.dart';
import 'update_controller.dart';

/// 日志「终端式自动滚动」的判据仍在 main 上导出（`test/log_scroll_test.dart` 从这里 import）
export 'ui/log_panel.dart' show logIsAtBottom;

/// 自动弹更新窗的判据仍在 main 上导出（`test/update_prompt_test.dart` 从这里 import）
export 'update_controller.dart' show shouldAutoPopupUpdate;

/// 版本号（与 pubspec 的 version 保持一致）
// 版本号在 lib/version.dart（chain.dart 也要用，避免循环 import）

void main() {
  runApp(const RootKitApp());
}

class RootKitApp extends StatelessWidget {
  const RootKitApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '越狱助手',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2E7D6B),
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF101416),
      ),
      home: const HomePage(),
    );
  }
}

/// 主界面骨架：只留「链」的生命周期（Shizuku 轮询、冷却计时、启动收尾）+ 顶部/底部条，
/// 其余按职责分在各文件：
///   · ui/header.dart          头部状态卡 / 健康条 / 建议卡
///   · ui/log_panel.dart       日志卡 + 全屏日志 + 历史日志 + copyLogs / logIsAtBottom / LogFollowState
///   · ui/settings_sheet.dart  选项页
///   · ui/dialogs/*            成功 / 更新 / 校准 / 免责声明 / 阶段 / 重启确认
///   · ui/app_links.dart       GitHub 链接
///   · update_controller.dart  更新检查的状态 + 逻辑
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final RootChain chain = RootChain();

  /// 更新检查的状态 + 逻辑（弹窗在 ui/dialogs/update_dialog.dart）
  late final UpdateController _updates = UpdateController(
    chain: chain,
    showUpdateDialog: _showUpdateDialog,
    canAutoPopup: _canAutoPopup,
  );

  bool _shizuku = false;
  Timer? _shizukuPoll;   // Shizuku 授权状态轮询（3s，仅 binder 查询）
  Timer? _coolTick;   // 冷却倒计时用（1s，纯 UI，不 spawn shell）
  bool _pollBusy = false;
  bool _statusProbed = false;
  bool _ksuAutoPrompted = false; // 启动时「获取 LKM 模板」弹窗是否已自动弹过（取消后再点开始才会再弹）

  @override
  void initState() {
    super.initState();
    chain.addListener(_onChange);
    _updates.addListener(_onUpdateChanged);
    WidgetsBinding.instance.addObserver(this);
    _bootOptions();
    _refreshShizuku();
    _startShizukuPoll();
    chain.startHealthPolling(); // 空闲期每 5s 刷状态；跑链期间自动静默
    _maybeShowDisclaimer();
  }

  /// 启动收尾：先读回选项（含「启动时检查更新」开关），再按开关决定要不要查更新
  ///
  /// 不在 initState 里 await：读选项要走 Shizuku 通道，不能阻塞首帧。
  Future<void> _bootOptions() async {
    await chain.loadOptions();
    // 选项（含各开关）现在才读进来 ⇒ 启动时那次 detectStatus 可能因「选项未读」被门控跳过，
    // 这里重置后重探一次（否则界面可能一直停在“未探测”的状态）
    _statusProbed = false;
    if (mounted && _shizuku) _probeStatusOnce();
    // 读回「跳过此版本」/「不再提醒」的记录（App 私有 prefs，和选项同一套；见 update_controller.dart）
    await _updates.loadPrefs();
    // KernelSU LKM 模板：启动只检查本地缓存/上传（**不自动下载**）；
    // 没有缓存 / 管理器版本与缓存不一致 ⇒ 弹窗让用户选（从 GitHub 获取 / 本地上传 / 取消）。
    unawaited(_checkKsuTemplateAndMaybePrompt());
    // 等首帧 / 免责声明稳住再发请求，开屏不抢带宽
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) _updates.maybeCheck();
  }

  /// KernelSU LKM 模板：启动/授权后检查本地缓存与上传（不联网）；缺失/不一致弹窗让用户选
  Future<void> _checkKsuTemplateAndMaybePrompt({bool allowPrompt = true}) async {
    if (chain.busy) return;
    await chain.checkKsuTemplate(trigger: '启动');
    if (!mounted || chain.busy) return;
    if (!allowPrompt) return;
    await _promptKsuTemplateIfNeeded();
  }

  /// 弹「KernelSU LKM 模板」弹窗（若需要且当前没有别的弹窗压着）；本次启动只自动弹一次
  Future<void> _promptKsuTemplateIfNeeded() async {
    if (!mounted || chain.busy || _ksuAutoPrompted) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!chain.ksuTemplateNeedsPrompt) return;
    _ksuAutoPrompted = true;
    await showKsuLkmDialog(context, chain,
        reason: chain.ksuTemplateNotReadyReason);
  }

  /// 「开始越狱」：模板未就绪时弹「获取 LKM 模板」弹窗（取消后再点开始会再弹），就绪了才真正开始
  Future<void> _onStart() async {
    if (chain.running) return;
    if (!chain.ksuTemplateReady) {
      await showKsuLkmDialog(context, chain,
          reason: chain.ksuTemplateNotReadyReason);
      return;
    }
    await chain.start();
  }

  /// 主动轮询 Shizuku 授权状态：用户在别的界面授权/撤销后，本界面 3 秒内跟上
  void _startShizukuPoll() {
    _shizukuPoll?.cancel();
    _shizukuPoll =
        Timer.periodic(const Duration(seconds: 3), (_) => _pollShizuku());
  }

  /// 约定：任何"额外的后台工作"（状态探测、更新检查、网络请求）都必须先看 [chain.busy]
  /// —— 跑链期间一律不做，避免干扰竞态窗口（见 CHANGELOG v1.0.17 的 panic 分析）。
  Future<void> _pollShizuku() async {
    if (!mounted || _pollBusy) return;
    _pollBusy = true;
    try {
      final ok = await ShizukuShell.checkPermission();
      if (!mounted) return;
      if (ok && !_shizuku) {
        setState(() => _shizuku = true);
        // 授权成功 ⇒ 立刻开始空闲期轮询（内部先刷一次健康条）
        chain.startHealthPolling();
        // 授权后补一次 LKM 模板检查（启动时没权限时只停在 idle）
        unawaited(_checkKsuTemplateAndMaybePrompt());
      } else if (ok && _shizuku) {
        // 这个 3s 定时器只负责"权限还活着吗"（binder 查询，不 spawn 进程）；
        // 状态刷新交给 startHealthPolling 的 5s 轮询（空闲期才跑）。
      } else if (!ok && _shizuku) {
        // 权限查询可能滞后：用一条真实命令复核，避免图标闪跳
        final r = await ShizukuShell.run('echo RK_OK');
        final alive = r.out.contains('RK_OK');
        if (mounted && !alive) setState(() => _shizuku = false);
      }
    } catch (_) {
      // 轮询失败不改状态
    } finally {
      _pollBusy = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshShizuku();
      _startShizukuPoll();
      chain.startHealthPolling();
      _updates.maybeCheck(); // 回前台顺手查一次（内部先看 chain.busy）
    } else if (state == AppLifecycleState.paused) {
      _shizukuPoll?.cancel();
      _shizukuPoll = null;
      chain.stopHealthPolling();
    }
  }

  bool _celebrated = false;

  /// 冷却倒计时：只在「运行中或冷却中」时每秒刷一次 UI（纯 setState，不 spawn 任何进程）
  void _ensureCoolTick() {
    final need = chain.running || chain.startCooldownLeft > 0;
    if (!need) {
      _coolTick?.cancel();
      _coolTick = null;
      return;
    }
    _coolTick ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (!chain.running && chain.startCooldownLeft == 0) {
        _coolTick?.cancel();
        _coolTick = null;
      }
    });
  }

  /// 链有变化（新日志/阶段变化/跑完）→ 重建界面；成功后弹一次成功窗
  ///
  /// 日志的「贴底自动跟随」不在这里：日志面板自己监听 chain（见 ui/log_panel.dart）。
  void _onChange() {
    _ensureCoolTick();
    if (!mounted) return;
    setState(() {});
    if (chain.success && !_celebrated) {
      _celebrated = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _showSuccessDialog());
    }
  }

  /// 更新状态变了（正在检查 / 查到结果 / 跳过版本）→ 重建界面
  void _onUpdateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _refreshShizuku() async {
    var ok = await ShizukuShell.checkPermission();
    if (!ok) {
      // 权限查询偶尔滞后：直接用一条命令验证真实能力
      final r = await ShizukuShell.run('echo RK_OK');
      ok = r.out.contains('RK_OK');
    }
    if (mounted) setState(() => _shizuku = ok);
    if (ok) {
      _probeStatusOnce();
      if (chain.ksuTemplateState == KsuTemplateState.idle) {
        unawaited(_checkKsuTemplateAndMaybePrompt());
      }
    }
  }

  /// 授权后自动探测一次设备现状（打开 App 即显示「现状：…」，无需点开始）
  void _probeStatusOnce() {
    if (_statusProbed) return;
    _statusProbed = true;
    chain.detectStatus().catchError((Object e) {
      _statusProbed = false; // 失败允许下次重试
    });
  }

  Future<void> _authorize() async {
    final ok = await ShizukuShell.requestPermission();
    if (mounted) setState(() => _shizuku = ok);
  }

  @override
  void dispose() {
    _shizukuPoll?.cancel();
    _coolTick?.cancel();
    chain.stopHealthPolling();
    WidgetsBinding.instance.removeObserver(this);
    chain.removeListener(_onChange);
    _updates.removeListener(_onUpdateChanged);
    _updates.detach();
    _updates.dispose();
    chain.dispose();
    super.dispose();
  }

  /// 首次启动免责声明（勾「不再显示」后永久记住）；关掉后补弹一次更新窗
  Future<void> _maybeShowDisclaimer() async {
    final shown = await maybeShowDisclaimer(context);
    if (!shown) return;
    // 开屏弹窗关掉了：若更新检查早就出结果（有新版）但当时没机会弹，现在补一次
    _updates.maybeAutoPopup();
    // 开屏弹窗关掉了：若 LKM 模板缺失/不一致且还没自动弹过，现在补弹一次
    await _promptKsuTemplateIfNeeded();
  }

  /// 选项页里的「重新校准（5 项自动探测）」：跑一遍并弹校准结果
  Future<void> _recalibrate() async {
    setState(() => chain.phase = '校准中');
    await chain.calib.detect(log: chain.addLogFromCalib);
    if (mounted) {
      setState(() => chain.phase = '空闲');
      showCalibDialog(context, chain);
    }
  }

  Future<void> _showSuccessDialog() async {
    final soft = await showSuccessDialog(context, chain);
    if (soft == null || !mounted) return;
    if (soft == 1) {
      final ok = await chain.softReboot();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            ok ? '已发出软重启，等桌面恢复后再打开 KernelSU（模块仍在）' : '软重启被拒；请用右上角「重启」做正常重启'),
      ));
    } else if (soft == 0) {
      // 打开前先杀掉 KernelSU 后台，让它重新读取模块状态
      await ShizukuShell.run('am force-stop me.weishu.kernelsu');
      await Future.delayed(const Duration(milliseconds: 600));
      await ShizukuShell.openApp('me.weishu.kernelsu');
    }
  }

  // ===================== 更新检查（界面部分） =====================
  // 状态 + 逻辑在 update_controller.dart；弹窗在 ui/dialogs/update_dialog.dart。
  // 约定（见 chain.busy 注释）：跑链期间一律不检查、不弹窗 ——
  // 网络请求 / shell spawn 都可能干扰竞态窗口。

  /// 更新弹窗：有新版 → 去 Release 页面（APK 在 Release 里下）；没新版/失败也给出明确结论
  Future<void> _showUpdateDialog() async {
    final r = _updates.update;
    if (!mounted || r == null) return;
    final rel = r.latest;
    final res = await showUpdateDialog(
      context,
      r,
      noRemind: _updates.noRemind,
      onRetry: () => _updates.check(manual: true),
    );
    if (res.skip && rel != null) await _updates.skipVersion(rel.version);
    if (res.noRemind != _updates.noRemind) {
      await _updates.setNoRemind(res.noRemind);
    }
  }

  /// 自动弹窗的前置条件：不在跑链（每轮 `input tap` 可能点到弹窗按钮上）、没有别的弹窗压着
  bool _canAutoPopup() {
    if (!mounted || chain.busy) return false;
    return ModalRoute.of(context)?.isCurrent ?? true;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: buildHomeAppBar(
        shizuku: _shizuku,
        onPreviewSuccess: _showSuccessDialog, // 长按标题：预览成功弹窗（不跑链，仅看 UI）
        onOpenRepo: () => openRepo(context),
        onOpenSettings: () => showSettingsSheet(context, chain, _updates,
            onRecalibrate: _recalibrate),
        onReboot: (soft) => confirmReboot(context, chain, soft: soft),
        onAuthorize: _authorize,
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HeaderCard(
                chain: chain,
                shizuku: _shizuku,
                onShowStages: () => showStagesDialog(context, chain),
                update: _updates.update,
                onShowUpdate: _showUpdateDialog,
              ),
              const SizedBox(height: 6),
              AdviceCard(chain: chain),
              const SizedBox(height: 6),
              Expanded(child: LogPanel(chain: chain)),
              const SizedBox(height: 8),
              bottomButtons(chain, onStart: _onStart),
            ],
          ),
        ),
      ),
    );
  }
}
