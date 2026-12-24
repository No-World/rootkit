import 'package:flutter/material.dart';

import '../../chain.dart';

/// 阶段进度弹窗（点头部「done / total ›」打开）
///
/// （从 main.dart 的 `_HomePageState._showStagesDialog` / `_stageRow` /
/// `_statusColor` / `_statusIcon` 搬出来，纯搬运）
Future<void> showStagesDialog(BuildContext context, RootChain chain) async {
  final done = chain.stages
      .where((s) =>
          s.status == StageStatus.ok || s.status == StageStatus.skipped)
      .length;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.checklist_rounded, size: 18),
          const SizedBox(width: 8),
          Text('阶段进度 $done/${chain.stages.length}',
              style: const TextStyle(fontSize: 15)),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < chain.stages.length; i++) ...[
                if (i > 0) const Divider(height: 1, color: Colors.white10),
                _stageRow(chain.stages[i]),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

Color _statusColor(StageStatus s) {
  switch (s) {
    case StageStatus.ok:
      return const Color(0xFF4CAF80);
    case StageStatus.running:
      return const Color(0xFF4FA3E3);
    case StageStatus.failed:
      return const Color(0xFFE05B5B);
    case StageStatus.skipped:
      return const Color(0xFF6FA8A0); // 完成态但略淡，区别"本次执行"与"已满足跳过"
    case StageStatus.pending:
      return Colors.white38;
  }
}

IconData _statusIcon(StageStatus s) {
  switch (s) {
    case StageStatus.ok:
      return Icons.check_circle_rounded;
    case StageStatus.running:
      return Icons.sync_rounded;
    case StageStatus.failed:
      return Icons.error_rounded;
    case StageStatus.skipped:
      return Icons.check_circle_rounded; // 跳过 = 已满足，视觉上按完成态处理
    case StageStatus.pending:
      return Icons.radio_button_unchecked_rounded;
  }
}

Widget _stageRow(StageState s) {
  final c = _statusColor(s.status);
  final rate = s.hasRate
      ? '命中 ${s.hits}/${s.tries} (${(s.rate * 100).toStringAsFixed(0)}%)'
      : (s.runs > 0 ? '轮数 ${s.runs}' : '');
  return ListTile(
    dense: true,
    visualDensity: const VisualDensity(vertical: -4),
    leading: Icon(_statusIcon(s.status), color: c, size: 17),
    title: Text(s.title,
        style: TextStyle(
          fontSize: 12.5,
          color:
              s.status == StageStatus.pending ? Colors.white54 : Colors.white,
          fontWeight: s.status == StageStatus.running
              ? FontWeight.w600
              : FontWeight.normal,
        )),
    subtitle: Text(
      [
        if (s.status == StageStatus.skipped && s.detail.isNotEmpty)
          '已满足（跳过）· ${s.detail}',
        if (s.status != StageStatus.skipped && rate.isNotEmpty) rate,
        if (s.status != StageStatus.skipped && s.detail.isNotEmpty) s.detail,
      ].join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 10, color: Colors.white38),
    ),
    trailing: s.status == StageStatus.running
        ? const SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 2))
        : null,
  );
}
