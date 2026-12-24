import 'package:flutter/material.dart';

import '../../shizuku.dart';
import '../../updater.dart';

/// 下载 = 打开对应的 Release 页面（APK 挂在那个页面里）
///
/// （从 main.dart 的 `_HomePageState._openReleasePage` 搬出来，纯搬运）
Future<void> openReleasePage(BuildContext context, GitHubRelease? rel) async {
  final url = rel?.htmlUrl ?? kReleasesPageUrl;
  final ok = await ShizukuShell.openUrl(url);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('没有可用的浏览器，请手动访问 $url')),
    );
  }
}

/// 更新弹窗的结果：「跳过此版本」与「不再提醒」两个勾选状态（由调用方决定是否落盘）
class UpdateDialogResult {
  final bool skip;
  final bool noRemind;
  const UpdateDialogResult({required this.skip, required this.noRemind});
}

/// 更新弹窗：有新版 → 去 Release 页面（APK 在 Release 里下）；没新版/失败也给出明确结论
///
/// [noRemind] 是「不再提醒」复选框的初值；返回用户关窗后的状态。
/// [onRetry] = 用户点了「重试」（弹窗先关再调，与原来一致）。
///
/// （从 main.dart 的 `_HomePageState._showUpdateDialog` 搬出来，纯搬运）
Future<UpdateDialogResult> showUpdateDialog(
  BuildContext context,
  UpdateCheck r, {
  required bool noRemind,
  required VoidCallback onRetry,
}) async {
  final rel = r.latest;
  var skip = false;
  var remind = noRemind;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx2, setDlg) => AlertDialog(
        icon: Icon(
          r.error != null
              ? Icons.cloud_off_rounded
              : r.hasUpdate
                  ? Icons.system_update_rounded
                  : Icons.check_circle_rounded,
          size: 34,
          color: r.error != null
              ? Colors.orange
              : r.hasUpdate
                  ? const Color(0xFFFFC857)
                  : const Color(0xFF4CAF80),
        ),
        title: Text(
          r.error != null
              ? '检查更新失败'
              : r.hasUpdate
                  ? '发现新版本 v${rel!.version}'
                  : '已是最新版本',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '当前 v${r.current}'
                '${rel == null ? '' : '  ·  线上 v${rel.version}'}',
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
              if (r.error != null) ...[
                const SizedBox(height: 8),
                Text(r.error!,
                    style: const TextStyle(fontSize: 12.5, height: 1.4)),
                const SizedBox(height: 6),
                const Text('越狱主流程不受影响，可以继续用当前版本。',
                    style: TextStyle(fontSize: 11.5, color: Colors.white38)),
              ],
              if (r.hasUpdate) ...[
                if (rel!.summary().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 200),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        rel.summary(),
                        style: const TextStyle(
                            fontSize: 11.5,
                            height: 1.45,
                            color: Colors.white70),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  rel.apkSize > 0
                      ? '安装包 ${formatBytes(rel.apkSize)}，在 Release 页面下载'
                      : 'APK 还在上传（刚发的 Release 要等 CI 构建完），稍后再看',
                  style: const TextStyle(fontSize: 11, color: Colors.white38),
                ),
                const SizedBox(height: 10),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: remind,
                  onChanged: (v) => setDlg(() => remind = v ?? false),
                  title: const Text('不再提醒',
                      style: TextStyle(fontSize: 12.5)),
                  subtitle: const Text('以后不自动弹更新窗，手动「检查更新」仍可查看',
                      style: TextStyle(fontSize: 11)),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (r.error != null)
            TextButton(
              onPressed: () {
                Navigator.of(ctx2).pop();
                onRetry();
              },
              child: const Text('重试'),
            ),
          if (r.hasUpdate)
            TextButton(
              onPressed: () {
                skip = true;
                Navigator.of(ctx2).pop();
              },
              child: const Text('跳过此版本'),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx2).pop(),
            child: Text(r.hasUpdate ? '稍后' : '关闭'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx2).pop();
              openReleasePage(context, rel);
            },
            child: Text(r.hasUpdate ? '去下载' : '打开发布页'),
          ),
        ],
      ),
    ),
  );
  return UpdateDialogResult(skip: skip, noRemind: remind);
}
