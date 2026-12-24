import 'package:flutter/material.dart';

import '../../chain.dart';
import '../../shizuku.dart';

/// 右上角「重启」菜单：软重启直接执行；正常重启先确认再 reboot
///
/// （从 main.dart 的 `_HomePageState._confirmReboot` 搬出来，纯搬运）
Future<void> confirmReboot(BuildContext context, RootChain chain,
    {bool soft = false}) async {
  if (soft) {
    final ok = await chain.softReboot();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok ? '已发出软重启（KSU 模块保留）' : '软重启被拒，请改用正常重启'),
    ));
    return;
  }
  final permissive = chain.health['E'] == 'Permissive';
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.restart_alt_rounded, size: 20),
          SizedBox(width: 8),
          Text('重启设备', style: TextStyle(fontSize: 16)),
        ],
      ),
      content: Text(
        permissive
            ? '当前是 Permissive（SELinux 已被打坏）。现在做一次**正常重启**，'
                '比等它 panic 重启快得多，也不会长时间黑屏。\n\n'
                '重启后 SELinux 会恢复 Enforcing，需要重新运行本工具。'
            : '将执行正常重启（约 30–60 秒）。\n\n'
                '如果刚跑到一半，进度会丢失，重启后需要重新开始。',
        style: const TextStyle(fontSize: 13, height: 1.4),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('立即重启'),
        ),
      ],
    ),
  );
  if (ok != true) return;

  chain.logs.add('[reboot] 正在重启（正常 reboot）…');
  chain.notifyListeners();
  // 先把能恢复的恢复（有 root shell 时让模块修 initialized），再 reboot
  await ShizukuShell.run(
    'echo "chmod 755 /data/local/tmp/rk/module.ko 2>/dev/null; '
    'for m in /data/local/tmp/rk/module*.ko; do /data/local/tmp/rk/ml2 \$m >/dev/null 2>&1; done" '
    '| nc -w 3 127.0.0.1 5556 2>/dev/null',
    timeoutMs: 8000,
  );
  await ShizukuShell.run('svc power reboot 2>/dev/null || reboot',
      timeoutMs: 8000);
}
