import 'package:flutter/material.dart';

import '../chain.dart';
import '../updater.dart';

/// 头部状态卡：状态指示点 / 阶段进度条 / 健康状态条 / 错误行
///
/// （从 main.dart 的 `_HomePageState._headerCard` 搬出来，纯搬运）
class HeaderCard extends StatelessWidget {
  const HeaderCard({
    super.key,
    required this.chain,
    required this.shizuku,
    required this.onShowStages,
    required this.update,
    required this.onShowUpdate,
  });

  final RootChain chain;
  final bool shizuku;
  final VoidCallback onShowStages;
  final UpdateCheck? update;
  final VoidCallback onShowUpdate;

  /// 头部状态指示点：成功/已越狱=绿（带光晕）、运行中=蓝、有失败=红、空闲=灰
  Color _statusDotColor() {
    if (chain.success || chain.alreadyRooted) return const Color(0xFF59C98B);
    if (chain.stages.any((s) => s.status == StageStatus.failed)) {
      return const Color(0xFFE05B5B);
    }
    if (chain.running) return const Color(0xFF4FA3E3);
    return Colors.white30;
  }

  @override
  Widget build(BuildContext context) {
    final done = chain.stages
        .where((s) =>
            s.status == StageStatus.ok || s.status == StageStatus.skipped)
        .length;
    final total = chain.stages.length;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _statusDotColor(),
                    boxShadow: (chain.success || chain.alreadyRooted)
                        ? [
                            BoxShadow(
                              color: const Color(0xFF59C98B).withOpacity(0.55),
                              blurRadius: 7,
                              spreadRadius: 1,
                            ),
                          ]
                        : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '状态：${!chain.running && chain.allDoneOrSkipped && chain.phase == '空闲' ? '已完成（含跳过）' : chain.phase}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton(
                  onPressed: onShowStages,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text('$done / $total ›',
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white54)),
                ),
              ],
            ),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: total == 0 ? 0 : done / total,
                minHeight: 4,
                backgroundColor: Colors.white10,
              ),
            ),
            const SizedBox(height: 7),
            if (!shizuku)
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text('Shizuku 未授权：点右上角盾牌图标授权后自动探测设备状态',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: Color(0xFFD8A13A))),
              ),
            _healthRow(),
            if (chain.lastError != null) ...[
              const SizedBox(height: 5),
              Text(
                chain.lastError!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFE05B5B), fontSize: 11),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 状态条：**一行看完**设备现状（原来"现状"那行已并进来）
  ///
  /// 顺序按"越靠前越容易出问题"排：温度 → 内存/slab → SELinux → 模块/KSU 管理器/su/资产 → 内核。
  /// 全部来自 5s 轮询的 health，不需要打开 App 后再点开始。
  Widget _healthRow() {
    final h = chain.health;
    final items = <String>[];
    // 当前路线所用的 CVE 编号（64560 → CVE-2026-64560 / 98260 → CVE-2026-98260）
    // —— 直接显示在状态条最前面（CVE 号本身就说明了哪条链，不再拼「路线 98260」）
    items.add(chain.route.cve);
    // KernelSU LKM 模板就绪状态（跟管理器版本走；缺失/不一致时会弹窗让用户选）
    items.add(chain.ksuTemplateChipText);
    final t = int.tryParse(h['T'] ?? '');
    if (t != null && t > 0) {
      // 分档与参考实现一致：≤40 最佳 / ≤55 可用 / >55 偏高
      final tier = RootChain.tempTier(t);
      final tag = tier == 0 ? '最佳' : (tier == 1 ? '可用' : '偏高');
      items.add('${(t / 1000).toStringAsFixed(1)}°C $tag');
    }
    if ((h['W'] ?? '').isNotEmpty) items.add(h['W']!);
    // M 现在是 '7G/14G' 形式（旧版是 14858/15011MB），别再加 MB 后缀
    if ((h['M'] ?? '').isNotEmpty) items.add('内存 ${h['M']}');
    if ((h['P'] ?? '').isNotEmpty) items.add('posix ${h['P']}');
    if ((h['C'] ?? '').isNotEmpty) items.add('cred ${h['C']}');
    if ((h['E'] ?? '').isNotEmpty) items.add(h['E']!);
    // 下面这几项原来在"现状：…"那一行，现在并进同一条状态带
    final ksu = int.tryParse((h['K'] ?? '0').trim()) ?? 0;
    final pwn = int.tryParse((h['G'] ?? '0').trim()) ?? 0;
    if (ksu > 0) {
      items.add('KSU 已加载');
    } else if (pwn > 0) {
      items.add('root 模块 $pwn');
    } else {
      items.add('KSU 未加载');
    }
    items.add(chain.ksuAppInstalled
        ? '管理器 ${chain.ksuAppVersion.isEmpty ? "已装" : "v${chain.ksuAppVersion}${chain.ksuAppVersionCode == null ? "" : "(${chain.ksuAppVersionCode})"}"}'
        : '管理器 未装');
    items.add((h['S'] ?? '0').trim() == '1' ? 'su ✓' : 'su ✗');
    if ((h['A'] ?? '').isNotEmpty) items.add('资产 ${h['A']}/${chain.assetTotal}');
    if ((h['L'] ?? '').isNotEmpty) items.add('load ${h['L']}');
    if (chain.lastResetType.toLowerCase().contains('panic'))
      items.add('上次 panic');
    final kv = chain.calib.kernelVersion;
    if (kv.isNotEmpty) {
      items.add('内核 ${kv.split('-').take(2).join('-')}');
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final s in items) _chip(s),
        // 有新版本时多一颗可点的琥珀色胶囊（点开更新弹窗）
        if (update?.hasUpdate == true)
          _chip('新版本 v${update!.latestVersion}',
              highlight: true, onTap: onShowUpdate),
      ],
    );
  }

  /// 状态条上的小胶囊（[highlight] 用于「有新版本」这类需要看见的提示）
  Widget _chip(String text, {bool highlight = false, VoidCallback? onTap}) {
    final box = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: highlight ? const Color(0x2EFFC857) : Colors.white10,
        borderRadius: BorderRadius.circular(5),
        border: highlight ? Border.all(color: const Color(0x59FFC857)) : null,
      ),
      child: Text(text,
          style: TextStyle(
              fontSize: 9.5,
              color: highlight ? const Color(0xFFFFC857) : Colors.white54)),
    );
    if (onTap == null) return box;
    return GestureDetector(onTap: onTap, child: box);
  }
}

/// 建议卡：显示 chain 给出的前两条可操作建议
///
/// （从 main.dart 的 `_HomePageState._adviceCard` 搬出来，纯搬运）
class AdviceCard extends StatelessWidget {
  const AdviceCard({super.key, required this.chain});

  final RootChain chain;

  @override
  Widget build(BuildContext context) {
    final list = chain.suggestions.take(2).toList();
    return Card(
      margin: EdgeInsets.zero,
      color: const Color(0xFF1B2A2E),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.lightbulb_outline,
                    size: 14, color: Color(0xFFFFC857)),
                SizedBox(width: 5),
                Text('建议',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 4),
            for (final s in list)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text('· $s',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        const TextStyle(fontSize: 11, color: Colors.white70)),
              ),
          ],
        ),
      ),
    );
  }
}
