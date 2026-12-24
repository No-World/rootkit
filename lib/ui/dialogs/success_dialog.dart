import 'package:flutter/material.dart';

import '../../chain.dart';
import '../../shizuku.dart';

/// 越狱成功弹窗（也是「长按标题预览」用的那个）。
///
/// 返回用户选择：0 = 打开 KernelSU，1 = 软重启，2/其他 = 稍后（后续动作由调用方执行）。
/// 正文按选项里的「加载 KernelSU」/「启用 su」开关分三种成功态。
/// （从 main.dart 的 `_HomePageState._showSuccessDialog` 的弹窗部分 + `_QrTile` 搬出来，纯搬运）
Future<int?> showSuccessDialog(BuildContext context, RootChain chain) async {
  return showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.verified_rounded,
          size: 44, color: Color(0xFF4CAF80)),
      title: const Text('越狱成功 🎉', textAlign: TextAlign.center),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!chain.optKsuEnable) ...[
              const Text('已拿到 uid0 + enforce=0 + cap16（「加载 KernelSU」开关已关）：',
                  style: TextStyle(fontSize: 13)),
              const SizedBox(height: 4),
              const SelectableText('uid=0 · enforce=0 · cap_effective bit16（未加载 kernelsu / 无 su）',
                  style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      color: Color(0xFF4CAF80))),
              const SizedBox(height: 10),
              const Text('没有加载 KernelSU / 没有 su（选项里的「加载 KernelSU」开关是关的）。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              const Text('要 KSU / su：到 选项 打开「加载 KernelSU」后再跑一次。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
            ] else if (!chain.optSuEnable) ...[
              const Text('已越狱 + KSU 模块已加载（未启用 su）：',
                  style: TextStyle(fontSize: 13)),
              const SizedBox(height: 4),
              const SelectableText(
                  'uid=0 · enforce=0 · cap16 · kernelsu Live（su_compat 已关）',
                  style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      color: Color(0xFF4CAF80))),
              const SizedBox(height: 10),
              const Text('「启用 su（su_compat）」开关是关的：KSU 模块照常加载，但不启用 sucompat、不做 su 验证。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              const Text('要 su：到 选项 打开「启用 su（su_compat）」后再跑一次。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
            ] else ...[
              const Text('su 已验证通过：', style: TextStyle(fontSize: 13)),
              SizedBox(height: 4),
              const SelectableText('uid=0(root) … context=u:r:ksu:s0',
                  style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      color: Color(0xFF4CAF80))),
              const SizedBox(height: 10),
              const Text('KernelSU 面板如果还显示「未安装 / 未工作」，通常是管理器状态没刷新。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              const Text('建议顺序：① 先试「软重启」（只重启框架，KSU 模块保留）→ ② 再打开 KernelSU。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              const Text('软重启无效时，再用右上角的「重启」（正常重启；重启后需要重新运行本工具）。',
                  style: TextStyle(fontSize: 11, color: Colors.white54)),
              const SizedBox(height: 6),
            ],
            const Text('屏幕常亮 / 关 WiFi·蓝牙 等选项的影响已自动恢复原状。',
                style: TextStyle(fontSize: 11, color: Color(0xFF4CAF80))),
            const SizedBox(height: 12),
            const Divider(height: 1, color: Colors.white10),
            const SizedBox(height: 10),
            const Text('如果对你有帮助，可以请作者喝杯咖啡',
                style: TextStyle(fontSize: 12, color: Color(0xFFFFC857))),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _QrTile(
                    asset: 'assets/qr_wechat.png',
                    label: '微信',
                    fileName: 'rootkit_wechat.png',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _QrTile(
                    asset: 'assets/qr_alipay.png',
                    label: '支付宝',
                    fileName: 'rootkit_alipay.png',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text('点图放大 · 长按保存到相册',
                style: TextStyle(fontSize: 10, color: Colors.white38)),
          ],
        ),
      ),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      actions: [
        Column(
          children: [
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => Navigator.of(ctx).pop(0),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text('打开 KernelSU'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(ctx).pop(1),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    child: const Text('软重启'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(ctx).pop(2),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    child: const Text('稍后'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    ),
  );
}

/// 收款码卡片：点击放大（可双指缩放），长按保存到相册
class _QrTile extends StatelessWidget {
  final String asset;
  final String label;
  final String fileName;

  const _QrTile({
    required this.asset,
    required this.label,
    required this.fileName,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _showZoom(context),
          onLongPress: () => _saveWithDialog(context, asset, fileName),
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Image.asset(asset, height: 132, fit: BoxFit.contain),
          ),
        ),
        const SizedBox(height: 3),
        Text(label,
            style: const TextStyle(fontSize: 10.5, color: Colors.white54)),
      ],
    );
  }

  /// 保存结果用弹窗提示（用户要求：保存时弹窗）
  static Future<void> _saveWithDialog(
      BuildContext ctx, String asset, String fileName) async {
    final msg = await ShizukuShell.saveImage(asset, fileName);
    if (!ctx.mounted) return;
    final ok = msg.startsWith('saved');
    await showDialog<void>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        icon: Icon(ok ? Icons.check_circle_rounded : Icons.error_rounded,
            size: 38,
            color: ok ? const Color(0xFF4CAF80) : const Color(0xFFE05B5B)),
        title: Text(ok ? '已保存到相册' : '保存失败',
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
        content: Text(
          ok
              ? '路径：${msg.replaceFirst('saved: ', '')}\n\n可在系统相册 → Pictures/RootKit 里找到。'
              : msg,
          style: const TextStyle(fontSize: 12.5, height: 1.5),
          textAlign: TextAlign.center,
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dctx).pop(),
            child: const Text('好'),
          ),
        ],
      ),
    );
  }

  void _showZoom(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onLongPress: () => _saveWithDialog(ctx, asset, fileName),
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: InteractiveViewer(
                  minScale: 1,
                  maxScale: 4,
                  child: Image.asset(asset, height: 320, fit: BoxFit.contain),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: () => _saveWithDialog(ctx, asset, fileName),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('保存到相册'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('关闭'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
