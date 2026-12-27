import 'package:flutter/material.dart';

import '../chain.dart';
import '../github_icon.dart';
import '../update_controller.dart';
import 'app_links.dart';
import 'dialogs/ksu_lkm_dialog.dart';

/// 选项页（AppBar 右侧「选项」按钮）
///
/// [updates] 提供「检查更新」那一行的状态与手动检查（见 update_controller.dart）。
/// [onRecalibrate] = 「重新校准（5 项自动探测）」按钮：关掉选项页后由界面去跑
/// （要改 `chain.phase` 并弹校准结果窗，属于主界面的状态，见 main.dart `_recalibrate`）。
///
/// （从 main.dart 的 `_HomePageState._showOptions` 搬出来，纯搬运）
Future<void> showSettingsSheet(
  BuildContext context,
  RootChain chain,
  UpdateController updates, {
  required Future<void> Function() onRecalibrate,
}) async {
  final maxH = MediaQuery.of(context).size.height * 0.72;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx2, setSt) => AlertDialog(
        // 关闭按钮放在标题右侧（原来在最底部，屏幕矮时够不到）
        titlePadding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
        contentPadding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
        title: Row(
          children: [
            const Icon(Icons.tune_rounded, size: 20),
            const SizedBox(width: 8),
            const Text('选项', style: TextStyle(fontSize: 16)),
            const Spacer(),
            IconButton(
              tooltip: '关闭',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 20),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ],
        ),
        // 设置项可上下滑动：内容比屏幕高时不再被截断
        content: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // ── 路线：64560（原 8 阶段）/ 98260（ONE_SHOT 一发全链，独立路线）──
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('路线', style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                      chain.route == ChainRoute.c98260
                          ? '${ChainRoute.c98260.cve}：ONE_SHOT 一发全链（uid0+enforce=0+cap16 → 当场 slide/kopatch → '
                              'finit(KernelSU) → ksud → su）。固定参数：ATTEMPTS=30 / MR_TIMEOUT=1800 / '
                              'PURITY_MIN=0；要求干净 boot（Enforcing、load ≤ 25、无 kernelsu）'
                          : '${ChainRoute.c64560.cve}：原 8 阶段链（permissive → 候选 cred → 零写 cap_bset → '
                              '指针写 cap_effective → 模块 → KSU → su）',
                      style: const TextStyle(fontSize: 11)),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: SegmentedButton<ChainRoute>(
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: const [
                      ButtonSegment(
                          value: ChainRoute.c64560, label: Text('64560')),
                      ButtonSegment(
                          value: ChainRoute.c98260, label: Text('98260')),
                    ],
                    selected: {chain.route},
                    onSelectionChanged: chain.running
                        ? null
                        : (sel) async {
                            await chain.setOptions(route: sel.first);
                            if (ctx2.mounted) setSt(() {});
                          },
                  ),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optTap,
                  title: const Text('每轮自动点屏', style: TextStyle(fontSize: 14)),
                  subtitle: const Text('息屏/doze 会让命中率归零',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(tap: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optStayOn,
                  title: const Text('保持屏幕常亮', style: TextStyle(fontSize: 14)),
                  subtitle: const Text('运行期间不让屏幕熄灭',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(stayOn: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 2, bottom: 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: const Size(0, 28),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                      icon: const Icon(Icons.brightness_2_rounded, size: 15),
                      label: const Text('现在关闭常亮（含开发者选项里的「保持唤醒」）',
                          style: TextStyle(fontSize: 11.5)),
                      onPressed: () async {
                        await chain.disableStayOnNow();
                        if (ctx2.mounted) {
                          ScaffoldMessenger.of(ctx2).showSnackBar(const SnackBar(
                              content: Text('已关闭常亮并恢复屏幕超时')));
                        }
                      },
                    ),
                  ),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optWifiOff,
                  title: const Text('运行前打开飞行模式',
                      style: TextStyle(fontSize: 14)),
                  subtitle: const Text('射频干扰更少，命中率更高。'
                      '代价：Shizuku 无线调试会断开，重启后要重新开「无线调试」'
                      '（用电脑 adb 启动则不受影响）',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(wifiOff: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optDim,
                  title: const Text('运行时把屏幕压到最暗',
                      style: TextStyle(fontSize: 14)),
                  subtitle: const Text('屏幕是 SoC 之外最大的热源；跑完自动恢复原亮度',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(dim: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                if (chain.route == ChainRoute.c64560) ...[
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title:
                        const Text('参数集（PRE_PIPES）', style: TextStyle(fontSize: 14)),
                    subtitle: Text(
                        chain.optParamSet == ParamSet.classic
                            ? 'classic = v1.0.16 参数：PRE_PIPES=20000，预建管道占满 64MB 预算，'
                                '512KB 载体必然 EPERM，落位约 62%'
                            : 'modern = 新版参数：PRE_PIPES=512，512KB 管道载体生效，'
                                '落位约 80%（真机 A/B 各 26 发）',
                        style: const TextStyle(fontSize: 11)),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: SegmentedButton<ParamSet>(
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      segments: const [
                        ButtonSegment(value: ParamSet.modern, label: Text('modern')),
                        ButtonSegment(value: ParamSet.classic, label: Text('classic')),
                      ],
                      selected: {chain.optParamSet},
                      onSelectionChanged: (sel) async {
                        await chain.setOptions(paramSet: sel.first);
                        if (ctx2.mounted) setSt(() {});
                      },
                    ),
                  ),
                ] else
                  const ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('98260 参数（固定）', style: TextStyle(fontSize: 14)),
                    subtitle: Text(
                        'ATTEMPTS=30 · MR_TIMEOUT=1800 · STOP_ON_KSU=1 · ONE_SHOT=1 · CHAIN_CAP=0 · '
                        'PURITY_MIN=0（关看门狗，§176）· FINIT_KO=/data/local/tmp/rk/module.ko',
                        style: TextStyle(fontSize: 11)),
                  ),
                // ── KSU 开关（最终定稿只留两枚）：① 「加载 KernelSU」总开关 ② 「启用 su」──
                // 其余 KSU 初始化步骤 / 其它 feature 不单独做开关（一套全跑）。
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optKsuEnable,
                  title: const Text('加载 KernelSU',
                      style: TextStyle(fontSize: 14)),
                  subtitle: const Text(
                      '98260 路线。默认开：照旧加载 KernelSU（kopatch → finit(KernelSU) → '
                      'ksud 初始化 → su）。关：跳过整个 KSU 段，只做 ONE_SHOT 的 uid0 + enforce=0 + cap16'
                      '（KSU/su 阶段显示 skipped；成功状态「已越狱（uid0）」）。'
                      'env：关时下发 KSU_ENABLE=0',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(ksuEnable: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optSuEnable,
                  title: const Text('启用 su（su_compat）',
                      style: TextStyle(fontSize: 14)),
                  subtitle: const Text(
                      '98260 路线。默认开。关：KernelSU 模块照常加载、其余 KSU 初始化照跑，'
                      '但不启用 sucompat、不做 su 验证（成功状态「已越狱 + KSU 模块已加载（未启用 su）」）。'
                      'env：关时下发 SU_ENABLE=0（并 ksud feature set su_compat 0）',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(suEnable: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                // ── KernelSU LKM 模板（跟本机管理器版本走；不自动下载）──
                // 缺失/不一致时启动或点「开始越狱」会弹窗让用户选（从 GitHub 获取 / 本地上传 / 取消）。
                const Divider(height: 16),
                ListenableBuilder(
                  listenable: chain,
                  builder: (ctx3, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.extension_rounded, size: 20),
                        title: const Text('KernelSU LKM 模板',
                            style: TextStyle(fontSize: 14)),
                        subtitle: Text(chain.ksuTemplateDetailText,
                            style: const TextStyle(fontSize: 11)),
                      ),
                      Wrap(
                        spacing: 2,
                        runSpacing: 2,
                        children: [
                          TextButton.icon(
                            style: TextButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                                minimumSize: const Size(0, 28),
                                tapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap),
                            onPressed: chain.running
                                ? null
                                : () async {
                                    await showKsuLkmDialog(ctx2, chain,
                                        reason:
                                            chain.ksuTemplateNotReadyReason);
                                    if (ctx2.mounted) setSt(() {});
                                  },
                            icon: const Icon(Icons.cloud_download_rounded,
                                size: 15),
                            label: const Text('从 GitHub 获取 / 重试',
                                style: TextStyle(fontSize: 11.5)),
                          ),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                                minimumSize: const Size(0, 28),
                                tapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap),
                            onPressed: chain.running
                                ? null
                                : () async {
                                    final r = await chain
                                        .pickAndUploadKsuTemplate();
                                    if (ctx2.mounted) {
                                      setSt(() {});
                                      ScaffoldMessenger.of(ctx2).showSnackBar(
                                          SnackBar(content: Text(r.message)));
                                    }
                                  },
                            icon: const Icon(Icons.upload_file_rounded,
                                size: 15),
                            label: const Text('本地上传 .ko',
                                style: TextStyle(fontSize: 11.5)),
                          ),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                                minimumSize: const Size(0, 28),
                                tapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap),
                            onPressed: chain.running
                                ? null
                                : () async {
                                    final r =
                                        await chain.clearKsuTemplateCache();
                                    if (ctx2.mounted) {
                                      setSt(() {});
                                      ScaffoldMessenger.of(ctx2).showSnackBar(
                                          SnackBar(content: Text(r.message)));
                                    }
                                  },
                            icon: const Icon(Icons.delete_outline_rounded,
                                size: 15),
                            label: const Text('清除 LKM 缓存',
                                style: TextStyle(fontSize: 11.5)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                // 和上面的开关一样：标题 + 说明在左，控件在右（同一行）。
                // 原来是 4 个挤一排的 SegmentedButton，既占整行又挤。
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('温度闸强度', style: TextStyle(fontSize: 14)),
                  subtitle: Text(chain.optTempGate.desc,
                      style: const TextStyle(fontSize: 11)),
                  trailing: DropdownButton<TempGate>(
                    value: chain.optTempGate,
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(8),
                    style: const TextStyle(fontSize: 13),
                    items: [
                      for (final g in TempGate.values)
                        DropdownMenuItem<TempGate>(
                          value: g,
                          child: Text(g.title),
                        ),
                    ],
                    onChanged: (g) async {
                      if (g == null) return;
                      await chain.setOptions(tempGate: g);
                      if (ctx2.mounted) setSt(() {});
                    },
                  ),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optReady,
                  title: const Text('开跑前就绪度检测', style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                      '刚重启时 tracefs/事件/内存可能还没就绪，硬跑会拉低命中率。'
                      '就绪才开打，最多等 ${chain.optReadySec}s',
                      style: const TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(ready: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                if (chain.optReady)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, right: 8),
                    child: Row(children: [
                      const Text('最多等',
                          style: TextStyle(fontSize: 11, color: Colors.white54)),
                      Expanded(
                        child: Slider(
                          min: 0,
                          max: 180,
                          divisions: 12,
                          value: chain.optReadySec.toDouble().clamp(0, 180),
                          label: '${chain.optReadySec}s',
                          onChanged: (v) async {
                            await chain.setOptions(readySec: v.round());
                            if (ctx2.mounted) setSt(() {});
                          },
                        ),
                      ),
                      Text('${chain.optReadySec}s', style: const TextStyle(fontSize: 11)),
                    ]),
                  ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optKillBg,
                  title: const Text('运行前清理第三方后台',
                      style: TextStyle(fontSize: 14)),
                  subtitle: const Text('系统服务、Shizuku、KernelSU 不动。'
                      '后台少了更不容易失败（进而 panic）',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(killBg: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optCleanup,
                  title: const Text('成功后清理残留文件', style: TextStyle(fontSize: 14)),
                  subtitle: const Text('停掉 root shell、删掉 /data/local/tmp/rk 里的文件。'
                      '已加载的模块不受影响，下次运行会自动重新部署',
                      style: TextStyle(fontSize: 11)),
                  onChanged: (v) async {
                    await chain.setOptions(cleanup: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                const Divider(height: 16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    icon: const Icon(Icons.restore_rounded, size: 15),
                    label: const Text('立即恢复运行前的系统设置（超时/常亮/飞行模式）',
                        style: TextStyle(fontSize: 11.5)),
                    onPressed: () async {
                      await chain.restoreOptions();
                      if (ctx2.mounted) {
                        ScaffoldMessenger.of(ctx2).showSnackBar(const SnackBar(
                            content: Text('已恢复运行前的系统设置')));
                      }
                    },
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    onPressed: () async {
                      Navigator.of(ctx).pop();
                      await onRecalibrate();
                    },
                    icon: const Icon(Icons.biotech_rounded, size: 16),
                    label: const Text('重新校准（5 项自动探测）',
                        style: TextStyle(fontSize: 11.5)),
                  ),
                ),
                const Divider(height: 16),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const GithubMark(size: 20),
                  title: const Text('GitHub 项目主页', style: TextStyle(fontSize: 14)),
                  subtitle: const Text(kRepoUrl, style: TextStyle(fontSize: 11)),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 16),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    openRepo(context);
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: chain.optUpdateCheck,
                  title: const Text('启动时检查软件更新',
                      style: TextStyle(fontSize: 14)),
                  onChanged: (v) async {
                    await chain.setOptions(updateCheck: v);
                    if (ctx2.mounted) setSt(() {});
                  },
                ),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.system_update_alt_rounded, size: 20),
                  title: const Text('检查更新', style: TextStyle(fontSize: 14)),
                  subtitle: Text(updates.updateHint(),
                      style: const TextStyle(fontSize: 11)),
                  trailing: updates.busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.refresh_rounded, size: 18),
                  onTap: updates.busy
                      ? null
                      : () {
                          Navigator.of(ctx).pop();
                          updates.check(manual: true);
                        },
                ),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.description_outlined, size: 20),
                  title: const Text('第三方许可证 / KernelSU (GPL-2.0)',
                      style: TextStyle(fontSize: 14)),
                  subtitle: const Text('对应源码与 NOTICE',
                      style: TextStyle(fontSize: 11)),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 16),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    openThirdPartyKsu(context);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
