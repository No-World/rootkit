import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chain.dart';
import '../version.dart';

/// 日志滚动是否「贴底」—— 终端式自动滚动的判据（纯函数，单测用）。
///
/// `maxScrollExtent <= 0` 说明内容还不够一屏（自然算贴底）；否则只看当前位置距底部是否
/// ≤ [threshold] 像素。`threshold` 小一点更“严格”（必须真的滚到底才继续自动跟）。
/// 返回 true：下一条日志到来时自动滚到底；false：用户往上翻过，不要动它。
bool logIsAtBottom(double pixels, double maxScrollExtent, {double threshold = 24}) =>
    maxScrollExtent <= 0 || pixels >= maxScrollExtent - threshold;

/// 一键复制：把「版本 + 设备现状 + 阶段结果 + 日志」一起复制
///
/// 只复制日志时，别人拿到截图/文本不知道你跑的是哪个版本、卡在哪个阶段；
/// 这里把这三样拼在头部，配合 App 里的 [diag:*] 行，远程排障不用再问一轮。
///
/// [ctx] 用来弹「已复制」的 SnackBar（弹窗里调就传弹窗的 context）。
Future<void> copyLogs(BuildContext ctx, RootChain chain, List<String> lines,
    {String label = '日志'}) async {
  final buf = StringBuffer()
    ..writeln('=== 越狱助手 v$kAppVersion $label ===')
    ..writeln('时间: ${DateTime.now().toString().substring(0, 19)}')
    ..writeln('设备: ${chain.devState}');
  final bad = chain.stages
      .where((s) => s.status == StageStatus.failed)
      .map((s) => '${s.title}=${s.detail}')
      .join(' | ');
  if (bad.isNotEmpty) buf.writeln('失败阶段: $bad');
  if (chain.lastError != null && chain.lastError!.isNotEmpty) {
    buf.writeln('lastError: ${chain.lastError}');
  }
  buf
    ..writeln(
        '阶段: ${chain.stages.map((s) => '${s.title}=${s.status.name}').join(' ')}')
    ..writeln('--- 日志 ${lines.length} 行 ---')
    ..writeln(lines.join('\n'));
  await Clipboard.setData(ClipboardData(text: buf.toString()));
  if (!ctx.mounted) return;
  ScaffoldMessenger.of(ctx).showSnackBar(
    SnackBar(content: Text('已复制 ${lines.length} 行（含版本与阶段摘要）')),
  );
}

/// 日志面板：日志卡（贴底自动跟随 + 「新日志 ↓」）/ 全屏日志 / 历史日志
///
/// 自己监听 [chain]：新日志到达时，先看滚轮是不是还贴底（在**新内容布局之前**看），
/// 贴底才跟随滚到底，用户往上翻过就停住。这样翻看旧日志时不会被反复拽回底部。
class LogPanel extends StatefulWidget {
  const LogPanel({super.key, required this.chain});

  final RootChain chain;

  @override
  State<LogPanel> createState() => _LogPanelState();
}

class _LogPanelState extends State<LogPanel> {
  final GlobalKey _logCardKey = GlobalKey(); // 日志卡片（用于"从卡片放大"的起点矩形）
  final GlobalKey _logBodyKey = GlobalKey();
  final ScrollController _logScroll = ScrollController();

  /// 日志是否「贴底自动跟随」（终端式）：贴底 ⇒ 新日志自动滚到底；用户往上翻 ⇒ 停住不动。
  bool _logFollow = true;
  static const double _logFollowThreshold = 24; // px：距底部 ≤ 这个值算「贴底」

  RootChain get chain => widget.chain;

  @override
  void initState() {
    super.initState();
    chain.addListener(_onChange);
  }

  @override
  void dispose() {
    chain.removeListener(_onChange);
    _logScroll.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    // 终端式自动滚动：在**新内容布局之前**看当前位置是不是贴底（此时 position/max 还是旧内容）——
    // 贴底 ⇒ 继续跟随；用户往上翻过 ⇒ 不再动它（等用户滚回底部或点「新日志 ↓」）。
    if (_logScroll.hasClients) {
      final p = _logScroll.position;
      _logFollow = logIsAtBottom(p.pixels, p.maxScrollExtent,
          threshold: _logFollowThreshold);
    }
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 只在贴底时跟随：不在底部时不要拽回去（旧行为：每次通知都 jumpTo(max) → 翻看被拉走）
      if (!_logFollow) return;
      if (_logScroll.hasClients) {
        _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
      }
    });
  }

  /// 点「新日志 ↓」：滚到底并恢复自动跟随
  void _jumpLogToBottom() {
    if (_logScroll.hasClients) {
      _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
    }
    setState(() => _logFollow = true);
  }

  Future<void> _showPrevLog() async {
    final lines = await chain.loadPrevLog();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog.fullscreen(
        backgroundColor: const Color(0xFF101416),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                child: Row(
                  children: [
                    const Text('历史日志（含上次运行）',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    IconButton(
                      tooltip: '复制',
                      icon: const Icon(Icons.copy_rounded, size: 19),
                      onPressed: () => copyLogs(ctx, chain, lines, label: '历史日志'),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 21),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: Colors.white10),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(10),
                  child: SelectableText(
                    lines.isEmpty ? '（还没有历史日志）' : lines.join('\n'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      height: 1.3,
                      color: Colors.white70,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 取日志卡片当前在屏幕上的矩形（动效起点）
  Rect? _logCardRect() {
    final ro = _logCardKey.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      final off = ro.localToGlobal(Offset.zero);
      return off & ro.size;
    }
    return null;
  }

  Future<void> _showLogFullscreen() async {
    final from = _logCardRect();
    await Navigator.of(context).push(_ExpandFromRectRoute(
      from: from,
      background: const Color(0xFF101416),
      builder: (ctx) => SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
              child: Row(
                children: [
                  const Text('日志（全屏）',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  IconButton(
                    tooltip: '复制',
                    icon: const Icon(Icons.copy_rounded, size: 19),
                    onPressed: () => copyLogs(ctx, chain, chain.logs),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close_rounded, size: 21),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Colors.white10),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(10),
                child: SelectableText(
                  chain.logs.isEmpty ? '（等待运行…）' : chain.logs.join('\n'),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.35,
                    color: Colors.white70,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      key: _logCardKey,
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            child: Row(
              children: [
                const Text('日志',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                const Spacer(),
                IconButton(
                  tooltip: '复制全部日志',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.copy_all_rounded, size: 18),
                  onPressed: () => copyLogs(context, chain, chain.logs),
                ),
                IconButton(
                  tooltip: '上次运行日志',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.history_rounded, size: 18),
                  onPressed: _showPrevLog,
                ),
                IconButton(
                  tooltip: '全屏',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.fullscreen_rounded, size: 18),
                  onPressed: _showLogFullscreen,
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white10),
          Expanded(
            child: Stack(
              children: [
                Scrollbar(
                  key: _logBodyKey,
                  controller: _logScroll,
                  child: SingleChildScrollView(
                    controller: _logScroll,
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                    child: SelectableText(
                      chain.logs.isEmpty ? '（等待运行…）' : chain.logs.join('\n'),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 10,
                        height: 1.3,
                        color: Colors.white70,
                      ),
                    ),
                  ),
                ),
                // 用户往上翻、不在底部时：不自动滚，显示一颗「新日志 ↓」点回底部并恢复跟随
                if (!_logFollow)
                  Positioned(
                    right: 12,
                    bottom: 10,
                    child: GestureDetector(
                      onTap: _jumpLogToBottom,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFF2E7D6B),
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black45,
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                        child: const Text('新日志 ↓',
                            style: TextStyle(
                                fontSize: 10.5, color: Colors.white)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 从某个矩形（例如日志卡片）展开成全屏的路由。
/// 进入：从 from 矩形放大到全屏（圆角 16 -> 0，略淡入）
/// 退出：反向收缩回 from 矩形
class _ExpandFromRectRoute<T> extends PageRouteBuilder<T> {
  final Rect? from;
  final Color background;
  final WidgetBuilder builder;

  _ExpandFromRectRoute({
    required this.from,
    required this.background,
    required this.builder,
  }) : super(
          transitionDuration: const Duration(milliseconds: 280),
          reverseTransitionDuration: const Duration(milliseconds: 230),
          opaque: false,
          barrierColor: Colors.black26,
          pageBuilder: (ctx, a1, a2) => Material(
            color: background,
            child: builder(ctx),
          ),
        );

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    final size = MediaQuery.of(context).size;
    final t = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic);
    final begin = from ??
        Rect.fromCenter(
            center: Offset(size.width / 2, size.height * 0.75),
            width: size.width * 0.9,
            height: 160);
    return AnimatedBuilder(
      animation: t,
      builder: (ctx, _) {
        final r = Rect.lerp(begin, Offset.zero & size, t.value)!;
        return Stack(
          children: [
            Positioned(
              left: r.left,
              top: r.top,
              width: r.width,
              height: r.height,
              child: Opacity(
                opacity: (0.55 + 0.45 * t.value).clamp(0.0, 1.0),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16 * (1 - t.value)),
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: SizedBox(
                      width: size.width,
                      height: size.height,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
