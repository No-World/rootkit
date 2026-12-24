import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/chain.dart';
import 'package:rootkit/chain98260_env.dart';
import 'package:rootkit/chain98260_log.dart';

/// 路线切换（64560 默认 ↔ 98260 独立路线）的离线测试：
/// 阶段列表/标题按路线换、64560 链保留可切换、98260 失败建议能给出下一步。
/// 不联网、不需要设备（ShizukuShell.setPref 走 MethodChannel 失败会被吞掉）。
void main() {
  test('状态监控显示当前路线的 CVE 编号（不拼重复的「路线 xxx」前缀）', () {
    expect(kCve64560, 'CVE-2026-64560');
    expect(kCve98260, 'CVE-2026-98260');
    expect(ChainRoute.c64560.cve, 'CVE-2026-64560');
    expect(ChainRoute.c98260.cve, 'CVE-2026-98260');
    // 两条路线不能撞成同一个 CVE
    expect(ChainRoute.c64560.cve == ChainRoute.c98260.cve, isFalse);
  });

  test('默认 64560 路线：8 个阶段 + 原 64560 标题、资产 4 件', () {
    final c = RootChain();
    expect(c.route, ChainRoute.c64560);
    expect(c.stages.length, 8);
    expect(c.stages.map((s) => s.id).toList(), routeStages[ChainRoute.c64560]);
    expect(c.stages.first.title, stageTitles[StageId.env]);
    expect(c.stages[1].title, contains('Permissive'));
    expect(c.stages[5].title, contains('uid=0'));
    expect(c.assetTotal, 4);
  });

  test('切到 98260 路线：5 个阶段 + 98260 标题；切回 64560 恢复原样', () async {
    final c = RootChain();
    await c.setOptions(route: ChainRoute.c98260);
    expect(c.route, ChainRoute.c98260);
    expect(c.stages.map((s) => s.id).toList(), [
      StageId.env,
      StageId.uaf,
      StageId.cap16,
      StageId.ksu,
      StageId.verify,
    ]);
    expect(c.stages[0].title, contains('98260'));
    expect(c.stages[1].title, contains('UAF'));
    expect(c.stages[2].title, contains('cap16'));
    expect(c.stages[3].title, contains('kopatch'));
    expect(c.stages[4].title, contains('su'));
    expect(c.assetTotal, 9); // §177：9 件（rk98260/rk98260_run.sh/kopatch/tiny/module.ko/ksu-template/syms/ksud/libadbroot）
    // 64560 专属阶段不在 98260 列表里
    expect(c.stages.any((s) => s.id == StageId.permissive), isFalse);
    expect(c.stages.any((s) => s.id == StageId.probe), isFalse);

    // 切回：64560 链仍然完整可用（保留/可回退）
    await c.setOptions(route: ChainRoute.c64560);
    expect(c.route, ChainRoute.c64560);
    expect(c.stages.length, 8);
    expect(c.stages[1].title, contains('Permissive'));
    expect(c.assetTotal, 4);
  });

  test('98260 失败建议：miss 给「重启到干净 boot / 运行期别轮询」', () async {
    final c = RootChain();
    c.report98260 = parse98260Logs(cabLog: r'''
===== attempt 1/30 (posix=800) =====
[stream] page_freed=0 pfn=0 order=-1 cpu=-1 (33453 ms, 0 iter)
attempt 1 未成（enforce 仍 1）
FAIL（未达成，enforce=1）
''');
    await c.setOptions(route: ChainRoute.c98260);
    final t = c.suggestions.join(' ');
    expect(t, contains('没抢到页'));
    expect(t, contains('干净 boot'));
  });

  test('98260 失败建议：foreign 点名抢页者 + 指向 PURITY_MIN=0', () async {
    final c = RootChain();
    c.report98260 = parse98260Logs(cabLog: r'''
===== attempt 1/30 (posix=800) =====
[stream] page_freed=1 pfn=0x9dd076 order=0 cpu=5 (8640 ms, 0 iter)
[judge] got 来自：              sh-8326    [005] .....    77.454908: mm_page_alloc: page=00 pfn=0x9dd077 order=0
[half] ★ fallback 半页命中 pfn=0x9dd076 ⇒ ah=1
[uaf] enforce after reap=1
attempt 1 未成（enforce 仍 1）
FAIL（未达成，enforce=1）
''');
    await c.setOptions(route: ChainRoute.c98260);
    final t = c.suggestions.join(' ');
    expect(t, contains('抢走'));
    expect(t, contains('sh'));
    expect(t, contains('PURITY_MIN=0'));
  });

  test('98260 失败建议：finit errno=8 会说明 vermagic/slide', () async {
    final c = RootChain();
    c.report98260 = parse98260Logs(
      cabLog: r'''
===== attempt 1/30 (posix=800) =====
[stream] page_freed=1 pfn=0xb80992 order=1 cpu=1 (712 ms, 0 iter)
[uaf] enforce after reap=0
[anchor] immediate pid=8350 selfuid=0 ever0=1 resuid=0/2000/2000 cap_rc=0 cap_eff=0x992778/0xffffff8b cap16=1 cnt=747
attempt 1 达成（enforce=0）（NO_EARLY_EXIT ⇒ 继续下一发）
*** STOP_ON_KSU: kernelsu 已在 /proc/modules ⇒ 停手 ***
SUCCESS（enforce=1）
''',
      ksuLog: r'''
KSU_SLIDE kallsyms_printk=0xffffffd10052c944 syms_printk=0xffffffc08012c944 slide=0x1080400000
PATCHED=225 MISSING=0 REPAIRED=0 VERMAGIC=6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k SMP preempt mod_unload modversions aarch64
KO_PATCH_RC=0
KSU_FINIT ok=0 rc=-1 errno=8
KSU_MODS=0
''',
    );
    await c.setOptions(route: ChainRoute.c98260);
    final t = c.suggestions.join(' ');
    expect(t, contains('finit_module'));
    expect(t, contains('errno=8'));
    expect(t, contains('vermagic/slide'));
  });

  test('98260 成功报告 → 建议里没有失败提示', () async {
    final c = RootChain();
    c.report98260 = parse98260Logs(
      cabLog: r'''
===== attempt 1/30 (posix=800) =====
[stream] page_freed=1 pfn=0xb80992 order=1 cpu=1 (712 ms, 0 iter)
[uaf] enforce after reap=0
[anchor] immediate pid=8350 selfuid=0 ever0=1 resuid=0/2000/2000 cap_rc=0 cap_eff=0x992778/0xffffff8b cap16=1 cnt=747
attempt 1 达成（enforce=0）（NO_EARLY_EXIT ⇒ 继续下一发）
*** STOP_ON_KSU: kernelsu 已在 /proc/modules ⇒ 停手 ***
SUCCESS（enforce=1）
''',
      ksuLog: r'''
KSU_SLIDE kallsyms_printk=0xffffffd10052c944 syms_printk=0xffffffc08012c944 slide=0x1080400000
PATCHED=225 MISSING=0 REPAIRED=0 VERMAGIC=6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k SMP preempt mod_unload modversions aarch64
KO_PATCH_RC=0
KSU_FINIT ok=1 rc=0 errno=0
KSU_MODS=1
KSU_LATE_RC=0
kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)
uid=0(root) gid=0(root) context=u:r:ksu:s0
SU_ID_RC=0
u:r:ksu:s0
SU_CTX_RC=0
''',
    );
    expect(c.report98260!.success, isTrue);
    await c.setOptions(route: ChainRoute.c98260);
    final t = c.suggestions.join(' ');
    expect(t.contains('没抢到页'), isFalse);
    expect(t.contains('抢走'), isFalse);
  });

  test('KSU 两枚开关：① 加载 KernelSU 默认开 ② 启用 su 默认开；setOptions 能切', () async {
    final c = RootChain();
    expect(c.optKsuEnable, isTrue);
    expect(c.optSuEnable, isTrue);
    expect(k98260EnvKsuEnable, 'KSU_ENABLE');
    expect(k98260EnvSuEnable, 'SU_ENABLE');
    await c.setOptions(ksuEnable: false);
    expect(c.optKsuEnable, isFalse);
    await c.setOptions(ksuEnable: true, suEnable: false);
    expect(c.optKsuEnable, isTrue);
    expect(c.optSuEnable, isFalse);
    await c.setOptions(suEnable: true);
    expect(c.optSuEnable, isTrue);
  });

}
