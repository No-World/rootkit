import 'package:flutter/foundation.dart';

import 'chain.dart';
import 'shizuku.dart';
import 'updater.dart';
import 'version.dart';

/// 自动弹更新窗的判据（纯函数，便于单测）：有新版本、本次启动还没自动弹过、
/// 没勾「不再提醒」、且这个版本没被「跳过此版本」。
bool shouldAutoPopupUpdate({
  required bool hasUpdate,
  required bool autoShown,
  required bool noRemind,
  required String latestVersion,
  required String skippedVersion,
}) =>
    hasUpdate &&
    !autoShown &&
    !noRemind &&
    latestVersion.isNotEmpty &&
    latestVersion != skippedVersion;

/// 更新检查（GitHub Release）的状态 + 逻辑。
///
/// 从 main.dart 的 `_HomePageState` 抽出来（纯搬运）：
/// 自动检查的门控（开关 / 跑链 / 10 分钟节流）、手动检查、自动弹窗（幂等 + 跳过版本 + 不再提醒）、
/// 「跳过此版本」/「不再提醒」的持久化，以及选项页那一行提示文案。
/// 弹窗本身在 `lib/ui/dialogs/update_dialog.dart`，由界面通过 [showUpdateDialog] 注入；
/// `updater.dart` 只负责 GitHub API 请求与解析。
///
/// 约定（见 chain.busy 注释）：跑链期间一律不检查、不弹窗 ——
/// 网络请求 / shell spawn 都可能干扰竞态窗口。
class UpdateController extends ChangeNotifier {
  UpdateController({
    required this.chain,
    required this.showUpdateDialog,
    required this.canAutoPopup,
  });

  final RootChain chain;

  /// 弹更新窗（界面提供：弹窗要 BuildContext，controller 不碰 UI）
  final Future<void> Function() showUpdateDialog;

  /// 自动弹窗的前置条件：不在跑链（每轮 `input tap` 可能点到弹窗按钮上）、
  /// 没有别的弹窗压着
  final bool Function() canAutoPopup;

  // ---- 更新检查（GitHub Release）----
  UpdateCheck? _update; // 最近一次检查结果（null = 本次启动还没查过）
  bool _busy = false; // 正在检查
  DateTime? _triedAt; // 上次发起检查的时间（失败后不频繁重试）
  String _skipped = ''; // 用户点过「跳过此版本」的版本号
  bool _noRemind = false; // 用户勾过「不再提醒」：以后不再自动弹更新窗（手动仍可看）
  bool _autoShown = false; // 本次启动是否已自动弹过更新窗
  bool _alive = true; // 界面还活着（detach 之后挂起的请求不再通知/弹窗）

  /// 最近一次检查结果（null = 本次启动还没查过）
  UpdateCheck? get update => _update;

  /// 正在检查
  bool get busy => _busy;

  /// 用户点过「跳过此版本」的版本号（空串 = 没跳过）
  String get skipped => _skipped;

  /// 用户勾过「不再提醒」
  bool get noRemind => _noRemind;

  void _notify() {
    if (_alive) notifyListeners();
  }

  /// 界面 dispose 时调用：挂起的请求回来后就不要再通知 / 弹窗（对应原来的 `mounted` 检查）
  void detach() {
    _alive = false;
  }

  /// 启动时读回「跳过此版本」与「不再提醒」的记录（App 私有 prefs，和选项同一套）
  Future<void> loadPrefs() async {
    final skip = await ShizukuShell.getPref('update.skip');
    if (skip != null && skip.isNotEmpty && _alive) {
      _skipped = skip;
      _notify();
    }
    final noRemind = await ShizukuShell.getPref('update.noAutoRemind');
    if (noRemind == '1' && _alive) {
      _noRemind = true;
      _notify();
    }
  }

  /// 自动检查的入口：开关关掉 / 正在跑链 / 10 分钟内查过 ⇒ 不发请求
  Future<void> maybeCheck() async {
    if (_busy || !chain.optUpdateCheck || chain.busy) return;
    final last = _triedAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return;
    }
    await check();
  }

  /// 真正发请求；[manual] = 用户点了「检查更新」，此时无论如何都弹结果
  Future<void> check({bool manual = false}) async {
    if (_busy) return;
    _busy = true;
    _triedAt = DateTime.now();
    _notify();
    final r = await checkForUpdate(current: kAppVersion);
    if (!_alive) {
      _busy = false;
      return;
    }
    _update = r;
    _busy = false;
    _notify();
    // 日志留一行：排障时能看出「查过 / 为什么没更新」
    chain.addLog(r.error != null
        ? '[update] 检查失败：${r.error}'
        : '[update] 当前 v${r.current}，线上 v${r.latestVersion}'
            '${r.hasUpdate ? '（有新版）' : '（已是最新）'}');
    if (manual) {
      await showUpdateDialog();
    } else {
      maybeAutoPopup();
    }
  }

  /// 自动弹更新窗（幂等）：本次启动只自动弹一次；
  /// 点过「跳过此版本」或勾过「不再提醒」的都不再自动弹（手动点「检查更新」仍会弹）
  void maybeAutoPopup() {
    final r = _update;
    if (r == null) return;
    if (!shouldAutoPopupUpdate(
      hasUpdate: r.hasUpdate,
      autoShown: _autoShown,
      noRemind: _noRemind,
      latestVersion: r.latest?.version ?? '',
      skippedVersion: _skipped,
    )) {
      return;
    }
    if (!canAutoPopup()) return; // 开屏免责声明/选项弹窗还开着？等它关了再补
    _autoShown = true;
    showUpdateDialog();
  }

  /// 「跳过此版本」：记在 App 私有 prefs（和选项同一套），下次开机不再自动弹这个版本
  Future<void> skipVersion(String version) async {
    _skipped = version;
    await ShizukuShell.setPref('update.skip', version);
    chain.addLog('[update] 已跳过 v$version（手动「检查更新」仍会提示）');
    _notify();
  }

  /// 「不再提醒」：记在 App 私有 prefs（update.noAutoRemind）。
  /// 与「跳过此版本」不同：勾上后以后都不再自动弹更新窗（手动「检查更新」仍可查看）；
  /// 随时可以在手动检查的弹窗里取消勾选恢复自动提醒。
  Future<void> setNoRemind(bool value) async {
    _noRemind = value;
    await ShizukuShell.setPref('update.noAutoRemind', value ? '1' : '0');
    chain.addLog(value
        ? '[update] 已开启「不再提醒」：以后不再自动弹更新窗（手动「检查更新」仍可查看）'
        : '[update] 已关闭「不再提醒」：有新版本会再次自动弹窗');
    _notify();
  }

  /// 选项里「检查更新」那一行的副标题
  String updateHint() {
    if (_busy) return '正在检查…';
    final flags = [
      if (!chain.optUpdateCheck) '启动时检查已关',
      if (_noRemind) '不再自动弹窗',
    ];
    final off = flags.isEmpty ? '' : '（${flags.join('；')}）';
    final u = _update;
    if (u == null) return '当前 v$kAppVersion$off';
    return '${u.statusLine}$off';
  }
}
