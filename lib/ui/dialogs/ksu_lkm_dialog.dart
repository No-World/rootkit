import 'package:flutter/material.dart';

import '../../chain.dart';
import '../../ksu_lkm.dart';
import '../../version.dart';

/// KernelSU LKM 模板弹窗（owner：**不自动下载**；缺失/不一致时弹窗让用户选）
///
/// 触发时机：
///   · App 启动检查到「没有 LKM 缓存」或「管理器版本与缓存/上传的 LKM 不一致」；
///   · 取消后再点「开始越狱」会再次弹（直到模板就绪）。
///
/// 三个选项：
///   1. **从 GitHub 获取** —— 按管理器 versionName 取 `tiann/KernelSU` 的 `v<versionName>` Release，
///      下载内核对应的 `lkm-aarch64-androidNN-a.b_kernelsu.ko`；带进度条（查询 → 下载 → 校验/syms）；
///      成功后关弹窗并记住缓存（按版本存）；
///   2. **本地上传 LKM** —— SAF 选本地 `.ko`（同一套校验：ELF64 aarch64 +
///      `welcome to KernelSU version <versionCode>` 与当前管理器一致），通过后存为当前缓存；
///   3. **取消** —— 什么都不做。
///
/// 额外：当内置兜底模板（v3.3.2）与当前管理器版本一致时，提供一个「使用内置模板」小按钮（断网兜底，
/// **不自动选**）。
Future<void> showKsuLkmDialog(
  BuildContext context,
  RootChain chain, {
  String? reason,
  bool autoCloseOnReady = true,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _KsuLkmDialog(
      chain: chain,
      reason: reason,
      autoCloseOnReady: autoCloseOnReady,
    ),
  );
}

class _KsuLkmDialog extends StatefulWidget {
  final RootChain chain;
  final String? reason;
  final bool autoCloseOnReady;

  const _KsuLkmDialog({
    required this.chain,
    this.reason,
    this.autoCloseOnReady = true,
  });

  @override
  State<_KsuLkmDialog> createState() => _KsuLkmDialogState();
}

class _KsuLkmDialogState extends State<_KsuLkmDialog> {
  bool _working = false;
  String? _msg;
  bool _closing = false;

  Future<void> _afterAction(KsuActionResult r) async {
    if (!mounted) return;
    setState(() {
      _working = false;
      _msg = r.cancelled ? null : r.message;
    });
    if (r.ok && widget.chain.ksuTemplateReady && widget.autoCloseOnReady) {
      _close();
    }
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  Future<void> _getFromGitHub() async {
    if (_working) return;
    setState(() {
      _working = true;
      _msg = null;
    });
    final r = await widget.chain.fetchKsuTemplateFromGitHub();
    await _afterAction(r);
  }

  Future<void> _uploadLocal() async {
    if (_working) return;
    setState(() {
      _working = true;
      _msg = null;
    });
    final r = await widget.chain.pickAndUploadKsuTemplate();
    await _afterAction(r);
  }

  Future<void> _useBundled() async {
    if (_working) return;
    setState(() {
      _working = true;
      _msg = null;
    });
    final r = await widget.chain.useBundledKsuTemplate();
    await _afterAction(r);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.chain;
    return ListenableBuilder(
      listenable: c,
      builder: (ctx, _) {
        final state = c.ksuTemplateState;
        final downloading = state == KsuTemplateState.downloading;
        final canGet = !_working && c.ksuAppInstalled && c.ksuAppVersionCode != null;
        final canUpload = !_working;
        final reasonText = (widget.reason ?? '').trim().isNotEmpty
            ? widget.reason!
            : c.ksuTemplateNotReadyReason;
        final ver = c.ksuAppVersion.isEmpty
            ? '（版本未知）'
            : 'v${c.ksuAppVersion}（versionCode ${c.ksuAppVersionCode ?? '?'}）';
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.extension_rounded, size: 20),
              SizedBox(width: 8),
              Text('KernelSU LKM 模板', style: TextStyle(fontSize: 16)),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    reasonText.isEmpty ? '需要与本机管理器版本一致的 KernelSU LKM 模板' : reasonText,
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '模板跟本机管理器版本走：需要与本机 KernelSU 管理器 $ver 同版本的官方 LKM'
                    '${c.ksuTemplateAssetName.isEmpty ? '' : '（${c.ksuTemplateAssetName}）'}。'
                    '校验：ELF64 aarch64 + 内嵌 `welcome to KernelSU version <versionCode>` 与管理器一致；'
                    '98260 路线的 syms 表会自动生成。缓存按版本存，管理器升级/降级后旧缓存自动失效。',
                    style: const TextStyle(fontSize: 11, color: Colors.white60),
                  ),
                  if (downloading || c.ksuTemplateProgress != null) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(value: c.ksuTemplateProgress),
                    const SizedBox(height: 5),
                    Text(c.ksuTemplateStatus,
                        style: const TextStyle(fontSize: 11)),
                  ],
                  if (state == KsuTemplateState.error &&
                      (c.ksuTemplateError ?? '').isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      c.ksuTemplateError!,
                      style: const TextStyle(
                          fontSize: 11, color: Color(0xFFE05B5B)),
                    ),
                  ],
                  if (_msg != null &&
                      _msg!.isNotEmpty &&
                      state != KsuTemplateState.error) ...[
                    const SizedBox(height: 10),
                    Text(_msg!,
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white70)),
                  ],
                  if (c.ksuBundledTemplateSelectable) ...[
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: const Size(0, 28),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: _working ? null : _useBundled,
                        icon: const Icon(Icons.inventory_2_outlined, size: 15),
                        label: const Text(
                            '使用内置 v$kKsuBundledTemplateVersion 模板（断网兜底，与在线资产逐字节一致）',
                            style: TextStyle(fontSize: 11)),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: _working ? null : _close,
              child: const Text('取消'),
            ),
            TextButton.icon(
              onPressed: canUpload ? _uploadLocal : null,
              icon: const Icon(Icons.upload_file_rounded, size: 16),
              label: const Text('本地上传 LKM'),
            ),
            FilledButton.icon(
              onPressed: canGet ? _getFromGitHub : null,
              icon: const Icon(Icons.cloud_download_rounded, size: 16),
              label: Text(_working ? '获取中…' : '从 GitHub 获取'),
            ),
          ],
        );
      },
    );
  }
}
