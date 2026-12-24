import 'package:flutter/material.dart';

import '../shizuku.dart';

/// 项目主页（AppBar 与选项里都可一键跳转）
const String kRepoUrl = 'https://github.com/No-World/rootkit';

/// 打开项目主页（GitHub）
Future<void> openRepo(BuildContext context) async {
  final ok = await ShizukuShell.openUrl(kRepoUrl);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('没有可用的浏览器，请手动访问 $kRepoUrl')),
    );
  }
}

/// 打开 KernelSU GPL-2.0 合规材料（源码/NOTICE）
Future<void> openThirdPartyKsu(BuildContext context) async {
  const url = '$kRepoUrl/tree/main/third_party/kernelsu';
  final ok = await ShizukuShell.openUrl(url);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('没有可用的浏览器，请手动访问 $url')),
    );
  }
}
