import 'package:flutter/material.dart';

import '../../shizuku.dart';

/// 首次启动免责声明（勾「不再显示」后永久记住）
///
/// 返回 true = 这次真的弹了（调用方据此决定要不要补弹更新窗）；
/// false = 之前已勾过「不再显示」，或弹窗还没来得及弹界面就没了。
///
/// （从 main.dart 的 `_HomePageState._maybeShowDisclaimer` 搬出来，纯搬运）
Future<bool> maybeShowDisclaimer(BuildContext context) async {
  // 存在设备目录而不是 App 私有 prefs：系统清包/重装后仍然记得
  // 注意：不要放子目录 —— 若该目录被子目录曾被 root 域进程创建，SELinux 标签会变成
  // u:r:kernel:s0，之后 shell 用户再也写不进去（真机实测 Permission denied）
  final seen = await ShizukuShell.run(
      'cat /data/local/tmp/rk/.disclaimer_hidden /data/local/tmp/rk/state/disclaimer.hidden '
      '2>/dev/null | head -1');
  if (seen.out.trim() == '1') return false;
  final pref = await ShizukuShell.getPref('disclaimer.hidden');
  if (pref == '1') return false;
  if (!context.mounted) return false;
  var dontShow = false;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx2, setSt) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded,
            size: 40, color: Color(0xFFFFC857)),
        title: const Text('免责声明', textAlign: TextAlign.center),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                  '本工具仅用于「本人自有设备」的学习与研究，用于理解 Android 内核的'
                  '权限模型、SELinux 与内核模块加载机制。',
                  style: TextStyle(fontSize: 12.5, height: 1.5)),
              const SizedBox(height: 8),
              const Text('请勿用于任何未经授权的设备；由此产生的一切后果由使用者自行承担。',
                  style: TextStyle(fontSize: 12.5, height: 1.5)),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: const Color(0xFF3A2C12),
                  borderRadius: const BorderRadius.all(Radius.circular(9)),
                  border:
                      Border.all(color: const Color(0xFFD8A13A), width: 1),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: const [
                    Icon(Icons.warning_amber_rounded,
                        size: 15, color: Color(0xFFD8A13A)),
                    SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        '如果你没打算 root：请立刻把系统升级到最新版本。'
                        '本工具利用的是未打补丁系统上的真实漏洞，'
                        '不运行本工具不代表别人不会利用它。',
                        style: TextStyle(
                            fontSize: 11.5,
                            height: 1.45,
                            color: Color(0xFFE8C070)),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              const Text('运行过程中设备可能内核 panic 重启，属已知现象；请确保已备份重要数据。',
                  style: TextStyle(
                      fontSize: 11.5, color: Colors.white54, height: 1.4)),
            ],
          ),
        ),
        actionsAlignment: MainAxisAlignment.spaceBetween,
        actions: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Checkbox(
                value: dontShow,
                onChanged: (v) => setSt(() => dontShow = v ?? false),
                visualDensity: VisualDensity.compact,
              ),
              const Text('不再显示', style: TextStyle(fontSize: 12)),
            ],
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx2).pop(),
            child: const Text('我知道了'),
          ),
        ],
      ),
    ),
  );
  if (dontShow) {
    await ShizukuShell.setPref('disclaimer.hidden', '1');
    await ShizukuShell.run('echo 1 > /data/local/tmp/rk/.disclaimer_hidden');
  }
  return true;
}
