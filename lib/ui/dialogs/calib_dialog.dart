import 'package:flutter/material.dart';

import '../../chain.dart';

/// 校准结果弹窗（5 项自动探测的结果 + 手填物理基址的入口）
///
/// （从 main.dart 的 `_HomePageState._showCalibDialog` 搬出来，纯搬运）
Future<void> showCalibDialog(BuildContext context, RootChain chain) async {
  final c = chain.calib;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.biotech_rounded, size: 20),
          SizedBox(width: 8),
          Flexible(child: Text('校准结果', style: TextStyle(fontSize: 16))),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final it in c.items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                          it.ok
                              ? Icons.check_circle_rounded
                              : Icons.error_rounded,
                          size: 14,
                          color: it.ok
                              ? const Color(0xFF4CAF80)
                              : const Color(0xFFE05B5B)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(it.name,
                                style: const TextStyle(fontSize: 12.5)),
                            Text(it.value,
                                style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 10.5,
                                    color: Colors.white54)),
                            if (it.note.isNotEmpty)
                              Text(it.note,
                                  style: const TextStyle(
                                      fontSize: 10, color: Colors.white38)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
              Text('零写目标 selinux 别名：${c.selinuxAliasHex}',
                  style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                      color: Color(0xFF4FA3E3))),
              if (!c.items.any((e) => e.name == '内核物理基址' && e.ok))
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                      '提示：物理基址需 root 读 /proc/iomem；拿不到时请用该机 boot.img 推导后手动填入。',
                      style: TextStyle(fontSize: 10.5, color: Colors.orange)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            Navigator.of(ctx).pop();
            await editPhysBaseDialog(context, chain);
          },
          child: const Text('手填物理基址'),
        ),
        TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭')),
      ],
    ),
  );
}

/// 手动填入内核物理基址（从该机 boot.img 推导出的加载地址）
///
/// （从 main.dart 的 `_HomePageState._editPhysBase` 搬出来，纯搬运）
Future<void> editPhysBaseDialog(BuildContext context, RootChain chain) async {
  final ctrl = TextEditingController(
      text: '0x${chain.calib.physBase.toRadixString(16)}');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('内核物理基址', style: TextStyle(fontSize: 16)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: ctrl,
            decoration: const InputDecoration(
              labelText: 'phys base (hex)',
              hintText: '0xC7800000',
            ),
            style: const TextStyle(fontFamily: 'monospace'),
          ),
          const SizedBox(height: 8),
          const Text(
              '要求 2MB 对齐、0x80000000–0xFFFFFFFF。\n'
              '取法：① root 下读 /proc/iomem 的 “Kernel code”（自动）；'
              '② 上传本机 boot.img → 识别内核版本/哈希 → 命中记录即自动套用；'
              '③ 用已知同型号的值。',
              style: TextStyle(fontSize: 11, color: Colors.white54)),
          const SizedBox(height: 6),
          Text('当前别名：${chain.calib.selinuxAliasHex}',
              style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10.5,
                  color: Color(0xFF4FA3E3))),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消')),
        FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('应用')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final v = int.tryParse(ctrl.text.trim().replaceAll('0x', ''), radix: 16);
  if (v == null || !chain.calib.setPhysBase(v)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('地址无效：需 2MB 对齐且在 0x80000000–0xFFFFFFFF')),
      );
    }
    return;
  }
  await chain.calib.save();
  // addLogFromCalib 走 chain 的通知管道 ⇒ 界面会自动重建，不用再 setState
  chain.addLogFromCalib('物理基址已手填为 0x${v.toRadixString(16)}，'
      '别名=${chain.calib.selinuxAliasHex}');
}
