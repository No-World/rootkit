import 'package:flutter/material.dart';

import '../chain.dart';
import '../shizuku.dart';

/// 底部三个按钮：开始越狱 / 停止 / KernelSU
///
/// [onStart] 由 main.dart 提供：模板就绪时直接 `chain.start()`；未就绪时弹
/// 「KernelSU LKM 模板」弹窗（从 GitHub 获取 / 本地上传 / 取消）——**不允许在模板未就绪时开始**。
Widget bottomButtons(RootChain chain, {required Future<void> Function() onStart}) {
  final busy = chain.running;
  final cool = chain.startCooldownLeft; // >0 = 冷却中，禁止再次点「开始」
  final ready = chain.ksuTemplateReady;
  final canTap = !busy && cool <= 0 && chain.canStart;
  final reason = chain.ksuTemplateNotReadyReason;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (!ready && !busy)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              const Icon(Icons.info_outline_rounded,
                  size: 14, color: Color(0xFFD8A13A)),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  'KernelSU LKM 未就绪：$reason',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 10.5, color: Color(0xFFD8A13A)),
                ),
              ),
            ],
          ),
        ),
      Row(
        children: [
          Expanded(
            flex: 5,
            child: FilledButton.icon(
              // 连点保护：运行中 / 冷却中禁用；模板未就绪时按钮可点（点击会弹「获取 LKM」弹窗）
              onPressed: canTap ? onStart : null,
              icon: Icon(
                  busy
                      ? Icons.hourglass_top_rounded
                      : (cool > 0
                          ? Icons.thermostat_rounded
                          : (ready
                              ? Icons.play_arrow_rounded
                              : Icons.cloud_download_rounded)),
                  size: 18),
              label: Text(
                  busy
                      ? '执行中…'
                      : (cool > 0
                          ? '冷却中 ${cool}s'
                          : (ready ? '开始越狱' : '获取 LKM 后开始')),
                  style: const TextStyle(fontSize: 13)),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: OutlinedButton(
              onPressed: busy ? () => chain.stop() : null,
              style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 11)),
              child: const Text('停止', style: TextStyle(fontSize: 13)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: OutlinedButton(
              onPressed: () => ShizukuShell.openApp('me.weishu.kernelsu'),
              style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 11)),
              child: const Text('KernelSU', style: TextStyle(fontSize: 13)),
            ),
          ),
        ],
      ),
    ],
  );
}
