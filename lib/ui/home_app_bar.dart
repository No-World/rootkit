import 'package:flutter/material.dart';

import '../github_icon.dart';
import '../version.dart';

/// 主界面 AppBar：标题（长按预览成功弹窗）+ GitHub / 选项 / 重启菜单 / Shizuku 盾牌
///
/// （从 main.dart 的 `_HomePageState.build` 里的 AppBar 搬出来，纯搬运）
PreferredSizeWidget buildHomeAppBar({
  required bool shizuku,
  required VoidCallback onPreviewSuccess,
  required VoidCallback onOpenRepo,
  required VoidCallback onOpenSettings,
  required void Function(bool soft) onReboot,
  required VoidCallback onAuthorize,
}) {
  return AppBar(
    title: GestureDetector(
      onLongPress: onPreviewSuccess, // 长按标题：预览成功弹窗（不跑链，仅看 UI）
      child: const Row(
        children: [
          Text('越狱助手'),
          SizedBox(width: 6),
          Text('v$kAppVersion',
              style: TextStyle(fontSize: 11, color: Colors.white38)),
        ],
      ),
    ),
    actions: [
      IconButton(
        tooltip: 'GitHub 项目主页',
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 30, minHeight: 34),
        icon: const GithubMark(size: 19),
        onPressed: onOpenRepo,
      ),
      IconButton(
        tooltip: '选项',
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 30, minHeight: 34),
        icon: const Icon(Icons.tune_rounded, size: 19),
        onPressed: onOpenSettings,
      ),
      PopupMenuButton<String>(
        tooltip: '重启',
        padding: EdgeInsets.zero,
        iconSize: 19,
        icon: const Icon(Icons.restart_alt_rounded, size: 19),
        onSelected: (v) => onReboot(v == 'soft'),
        itemBuilder: (ctx) => const [
          PopupMenuItem(
            value: 'soft',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.bolt_rounded, size: 20),
              title: Text('软重启', style: TextStyle(fontSize: 13)),
              subtitle: Text('只重启系统框架，KSU 模块保留',
                  style: TextStyle(fontSize: 10.5)),
            ),
          ),
          PopupMenuItem(
            value: 'hard',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.power_settings_new_rounded, size: 20),
              title: Text('重启', style: TextStyle(fontSize: 13)),
              subtitle: Text('正常重启整机（约 30–60 秒）',
                  style: TextStyle(fontSize: 10.5)),
            ),
          ),
        ],
      ),
      IconButton(
        tooltip: shizuku ? 'Shizuku 已授权' : 'Shizuku 未授权（点击授权）',
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 30, minHeight: 34),
        icon: Icon(
          shizuku ? Icons.shield_rounded : Icons.shield_outlined,
          size: 19,
          color: shizuku ? const Color(0xFF4CAF80) : Colors.orange,
        ),
        onPressed: shizuku ? null : onAuthorize,
      ),
      const SizedBox(width: 6),
    ],
  );
}
