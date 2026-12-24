import 'package:flutter/material.dart';

import '../chain.dart';
import '../shizuku.dart';

/// 底部三个按钮：开始越狱 / 停止 / KernelSU
///
/// （从 main.dart 的 `_HomePageState._buttons` 搬出来，纯搬运）
Widget bottomButtons(RootChain chain) {
  final busy = chain.running;
  final cool = chain.startCooldownLeft;   // >0 = 冷却中，禁止再次点「开始」
  return Row(
    children: [
      Expanded(
        flex: 5,
        child: FilledButton.icon(
          // 连点保护：运行中 或 冷却中 一律禁用（连点只会让设备反复重启升温）
          onPressed: (busy || cool > 0 || !chain.canStart) ? null : () => chain.start(),
          icon: Icon(busy
              ? Icons.hourglass_top_rounded
              : (cool > 0 ? Icons.thermostat_rounded : Icons.play_arrow_rounded),
              size: 18),
          label: Text(
              busy
                  ? '执行中…'
                  : (cool > 0 ? '冷却中 ${cool}s' : '开始越狱'),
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
  );
}
