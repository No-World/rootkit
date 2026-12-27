import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/chain98260_log.dart';

/// CVE-2026-98260 路线（ONE_SHOT）日志解析测试（离线，不需要设备）。
///
/// fixture 取自真机成功/失败日志（§174 §32 / §176 §7–§9 引用的行），只是裁掉了无关行。
/// 判据就是 §174 §32 的「闭环判据」6 条 + §176 的失败面：
///   · 成功（P373 型）：page_freed=1 → enforce after reap=0 → [anchor] immediate cap16=1 →
///     SELF FOUR ZERO → attempt 达成 → STOP_ON_KSU → SUCCESS；ksu_load.log: KSU_SLIDE →
///     PATCHED=225 MISSING=0 REPAIRED=0 → KO_PATCH_RC=0 → KSU_FINIT ok=1 → KSU_MODS=1 →
///     KSU_LATE_RC=0 → kernelsu Live → su -c id = uid=0(root) … context=u:r:ksu:s0
///   · 失败面：miss（page_freed=0）/ foreign（[judge] got 来自 是 sh）/ half（半页命中无效果）/
///     cap16（达成 enforce=0 但 cap16=0）/ enforce（命中但 enforce 仍 1）/
///     ksu-slide / ksu-patch / ksu-finit / ksu-mods / ksu-late / su
void main() {
  // ------------------------------------------------------------------ fixtures

  /// P373 成功发（cab_<TAG>.log 的骨架；行逐字取自 2026-12-24 P373.log）
  const cabWin = r'''
TSTART 1798121404.874679725
[pid] pid=8324 tid=8324 comm=mrc34
[drop] 当前 uid=2000（非 root）⇒ 保持
[slide] 0x1080400000 (样本 255)
[slide] 缓存写入 0x1080400000 (boot=e2576e50-70f5-46b6-9975-18adb832dd05)
[slide] 0x1080400000  selinux_state=0xffffffd102be7a60
[lifetime] subreaper=1 parent=8324
===== attempt 1/30 (posix=1312) =====
[cand] REALCRED_ZERO：fork+exec anchor pid=8350 ack=M（exec 已提交新 real cred）
[triple] 候选 slab 数=36
[wl] 白名单 65 个 slab 块（captured=2048）
[hitrate] posix_total=3104 victim_nt=2048 other_buckets=1056 other_pct=34%
[tpl] 形状汇总：zerow=1 ptrw=0 realcred=0 none=0 other=0 rzero=1 cred2=1（MULTI_TILE=1 armed=3 buckets_off=1 swap01=0 BOTH_CRED=0 CAP_STAGE=0）⇒ ★ ONE_SHOT 三 tile 形状正确（rzero + selinux + cred2）
[pgfree] ★★★ 区间命中 head=0xb80992 order=1 覆盖 block=0xb80992 我方块=0xb80992 |          rcuop/0-20      [001] b....    66.539209: mm_page_free: page=00000000162f332b pfn=0xb80992 order=1
[tail] ★ page_freed=1 after=601ms scans=2 pfn=0xb80992 order=1 cpu=1 ⇒ 候选1(假 free / kfree_rcu 延迟) 坐实：free 发生在 churn 结束之后
[rearm] ⑦ fast 重开结果：dh=1 writes=2839 elapsed=16ms ⇒ ★ 8KB 重新抢到（fast 命中）
[ah] src=fast value=1（tail 段 REARM fast 命中）
[flow] rearm_hit=1 jump_to_reap（跳过 half/chase/poll）
[stream] page_freed=1 pfn=0xb80992 order=1 cpu=1 (712 ms, 0 iter)
[flow] rearm 已命中（g_rearm_hit=1）⇒ 跳过 stream 喷页段（避免排空吞掉命中 skb）→ 直接 reap
[uaf] waitpid rc=8361 errno=0
[uaf] reaped status=9
[verdict] ah_src=fast hit=1 changed=? enforce=0 uid0=0（pre-diff，§140）
[uaf] enforce after reap=0
[anchor] immediate pid=8350 selfuid=0 ever0=1 resuid=0/2000/2000 cap_rc=0 cap_eff=0x992778/0xffffff8b cap16=1 cnt=747
[anchor] t=0s pid=8350 selfuid=0 ever0=1 | cross /proc Uid=0/0/0/0 state=R rc=0 | SELF Uid=2000/2000/2000/2000 rc=0 dom_len=13 dom=3a723a75.. | probe proof=0 adb=0 local=0 uid0_since=0 | resuid r/e/s=0/2000/2000 cap_rc=0 cap_eff=0x992778/0xffffff8b cap16=1 cnt=747
[anchor] t=5s pid=8350 selfuid=0 ever0=1 | cross /proc Uid=0/0/0/0 state=S rc=0 | SELF Uid=0/0/0/0 rc=0 dom_len=11 dom=3a723a75.. | probe proof=1 adb=0 local=0 uid0_since=68 | resuid r/e/s=0/0/0 cap_rc=0 cap_eff=0xffffffff/0xffffffff cap16=1 cnt=1491 *** SELF FOUR ZERO ***
[holder] t=0s pid=8360 selfuid=2000 euid=2000 ever0=0 back=0 t0=0 seq=3555 | /proc Uid=2000/2000/2000/2000 state=S rc=0 | fsprobe 0/0/0/0 setcon=0
[verdict] ah_src=fast hit=1 changed=-1 enforce=0 uid0=0
attempt 1 达成（enforce=0）（NO_EARLY_EXIT ⇒ 继续下一发）
*** STOP_ON_KSU: kernelsu 已在 /proc/modules ⇒ 停手 ***
SUCCESS（enforce=1）
TEND 1798121439.301796222
rc=0
''';

  /// ksu_load.log 成功发（§174 §31 的 P370/P371 / §176 §7 引用的 P373 输出）
  const ksuWin = r'''
KSU_SLIDE kallsyms_printk=0xffffffd10052c944 syms_printk=0xffffffc08012c944 slide=0x1080400000
TRACK_THRONE=patched track=0xffffffd102b8c598 adrp=0xffffffd1004c6d00 ldr=0xffffffd102b8c510 rd=x8
PATCHED=225 MISSING=0 REPAIRED=0 VERMAGIC=6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k SMP preempt mod_unload modversions aarch64
KO_PATCH_RC=0
-rw-rw-rw- 1 root root 405310 2026-12-24 06:33 /data/local/tmp/rk/ksu_ready.ko
KSU_FINIT ok=1 rc=0 errno=0
KSU_MODS=1
KSU_LATE_RC=0
-rwxr-xr-x 1 root root 4990848 2026-12-24 06:33 /system/bin/su
kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)
uid=0(root) gid=0(root) groups=0(root),1000(context) context=u:r:ksu:s0
SU_ID_RC=0
u:r:ksu:s0
SU_CTX_RC=0
context=u:r:ksu:s0
''';

  const finitWin =
      'FINT_MODULE ok=1 rc=0 errno=0 ko=/data/local/tmp/rk/module.ko pid=8435\n';

  /// P375 型：命中（half 半页）后被外人（sh）抢走页 ⇒ enforce 仍 1 / cap16=0
  const cabForeignHalf = r'''
===== attempt 1/30 (posix=800) =====
[tail] ★ page_freed=1 after=8549ms scans=4 pfn=0x9dd076 order=0 cpu=5 ⇒ 候选1(假 free / kfree_rcu 延迟) 坐实：free 发生在 churn 结束之后
[stream] page_freed=1 pfn=0x9dd076 order=0 cpu=5 (8640 ms, 0 iter)
[judge] got 来自：              sh-8326    [005] .....    77.454908: mm_page_alloc: page=00000000b1d0df6f pfn=0x9dd077 order=0 migratetype=0 gfp_flags=GFP_USER|__GFP_COMP|__GFP_ZERO|__GFP_ACCOUNT
[half] ★ fallback 半页命中 pfn=0x9dd076 ⇒ ah=1（HALF_FALLBACK_AH=1，§140 默认不抬）
[uaf] enforce after reap=1
[anchor] immediate pid=8340 selfuid=2000 ever0=0 resuid=2000/2000/2000 cap_rc=0 cap_eff=0/0 cap16=0 cnt=4398
[anchor] t=5s pid=8340 selfuid=2000 ever0=0 | cross /proc Uid=2000/2000/2000/2000 state=S rc=0 | SELF Uid=2000/2000/2000/2000 rc=0 dom_len=13 dom=3a723a75.. | probe proof=0 adb=0 local=0 uid0_since=0 | resuid r/e/s=2000/2000/2000 cap_rc=0 cap_eff=0/0 cap16=0 cnt=5352
[verdict] ah_src=half-fallback hit=1 changed=-1 enforce=1 uid0=0
attempt 1 未成（enforce 仍 1）
FAIL（未达成，enforce=1）
''';

  /// half 命中、但没有任何外人抢页（判归因 'half'）
  const cabHalfOnly = r'''
===== attempt 1/30 (posix=800) =====
[half] ★ fallback 半页命中 pfn=0x9dd076 ⇒ ah=1（HALF_FALLBACK_AH=1，§140 默认不抬）
[stream] page_freed=1 pfn=0x9dd076 order=0 cpu=1 (100 ms, 0 iter)
[uaf] enforce after reap=1
[anchor] immediate pid=1 selfuid=2000 ever0=0 resuid=2000/2000/2000 cap_rc=0 cap_eff=0/0 cap16=0 cnt=1
attempt 1 未成（enforce 仍 1）
FAIL（未达成，enforce=1）
''';

  /// P363 attempt 6 型：enforce=0 + uid0 + SELF FOUR ZERO，但 cap16=0（free 到 RZERO/SELINUX 槽）
  const cabCap16Missing = r'''
===== attempt 6/10 (posix=1056) =====
[tail] ★ page_freed=1 after=4119ms scans=2 pfn=0xb7f2dc order=0 cpu=1 ⇒ 候选1(假 free / kfree_rcu 延迟) 坐实：free 发生在 churn 结束之后
[stream] page_freed=1 pfn=0xb7f2dc order=0 cpu=1 (4387 ms, 0 iter)
[uaf] enforce after reap=0
[anchor] immediate pid=14255 selfuid=0 ever0=1 resuid=0/2000/2000 cap_rc=0 cap_eff=0/0 cap16=0 cnt=64297
[anchor] t=5s pid=14255 selfuid=0 ever0=1 | cross /proc Uid=0/0/0/0 state=S rc=0 | SELF Uid=0/0/0/0 rc=0 dom_len=13 dom=3a723a75.. | probe proof=1 adb=0 local=0 uid0_since=648 | resuid r/e/s=0/0/0 cap_rc=0 cap_eff=0/0 cap16=0 cnt=65276 *** SELF FOUR ZERO ***
attempt 6 达成（enforce=0）（NO_EARLY_EXIT ⇒ 继续下一发）
FAIL（未达成，enforce=1）
''';

  /// 全 miss（page_freed=0，同 P362/P365）
  const cabMiss = r'''
===== attempt 1/30 (posix=800) =====
[stream] page_freed=0 pfn=0 order=-1 cpu=-1 (33453 ms, 0 iter)
attempt 1 未成（enforce 仍 1）
===== attempt 2/30 (posix=800) =====
[stream] page_freed=0 pfn=0 order=-1 cpu=-1 (38698 ms, 0 iter)
attempt 2 未成（enforce 仍 1）
FAIL（未达成，enforce=1）
TEND 1798121439.301796222
rc=0
''';

  /// 命中但 enforce 仍 1、不是 half、也没外人（'enforce'）
  const cabEnforceStuck = r'''
===== attempt 1/30 (posix=800) =====
[stream] page_freed=1 pfn=0xb80992 order=1 cpu=1 (712 ms, 0 iter)
[uaf] enforce after reap=1
[anchor] immediate pid=8350 selfuid=2000 ever0=0 resuid=2000/2000/2000 cap_rc=0 cap_eff=0/0 cap16=0 cnt=747
attempt 1 未成（enforce 仍 1）
FAIL（未达成，enforce=1）
''';

  /// 成功发 cab 日志最小版（配各种 ksu 变体用）
  const cabHitCap16 = r'''
[slide] 0x1080400000 (样本 255)
===== attempt 1/30 (posix=1312) =====
[stream] page_freed=1 pfn=0xb80992 order=1 cpu=1 (712 ms, 0 iter)
[uaf] enforce after reap=0
[anchor] immediate pid=8350 selfuid=0 ever0=1 resuid=0/2000/2000 cap_rc=0 cap_eff=0x992778/0xffffff8b cap16=1 cnt=747
attempt 1 达成（enforce=0）（NO_EARLY_EXIT ⇒ 继续下一发）
*** STOP_ON_KSU: kernelsu 已在 /proc/modules ⇒ 停手 ***
SUCCESS（enforce=1）
TEND 1798121439.301796222
rc=0
''';

  // ------------------------------------------------------------------ tests

  group('成功发（P373 型）', () {
    final r = parse98260Logs(
        cabLog: cabWin, ksuLog: ksuWin, finitLog: finitWin);

    test('整链成功', () {
      expect(r.success, isTrue);
      expect(r.verdictCode, C98260Verdict.ok);
    });

    test('attempt 级判据', () {
      expect(r.attempts.length, 1);
      expect(r.attemptsMax, 30);
      final a = r.attempts.single;
      expect(a.index, 1);
      expect(a.pageFreed, isTrue);
      expect(a.order, 1);
      expect(a.pfn, '0xb80992');
      expect(a.rearmHit, isTrue);
      expect(a.halfFallback, isFalse);
      expect(a.foreignSteal, isFalse);
      expect(a.enforceAfterReap, 0);
      expect(a.cap16, isTrue);
      expect(a.selfUid, 0);
      expect(a.fourZero, isTrue);
      expect(a.proof, isTrue);
      expect(a.reached, isTrue);
      expect(a.missed, isFalse);
    });

    test('cab 全局字段', () {
      expect(r.finished, isTrue);
      expect(r.sawSuccessLine, isTrue);
      expect(r.stoppedOnKsu, isTrue);
      expect(r.oneShotShapeOk, isTrue);
      expect(r.tripleCandidates, 36);
      expect(r.slide, '0x1080400000');
      expect(r.mrcPid, 8324);
      expect(r.shellRc, 0);
    });

    test('ksu_load.log 字段（§174 §32 闭环判据 2–6）', () {
      final k = r.ksu;
      expect(k.slide, '0x1080400000');
      expect(k.patched, 225);
      expect(k.missing, 0);
      expect(k.repaired, 0);
      expect(k.vermagic,
          '6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k SMP preempt mod_unload modversions aarch64');
      expect(k.koPatchRc, 0);
      expect(k.finitOk, isTrue);
      expect(k.finitRc, 0);
      expect(k.finitErrno, 0);
      expect(k.mods, 1);
      expect(k.lateRc, 0);
      expect(k.kernelsuLive, isTrue);
      expect(k.kernelsuLine, startsWith('kernelsu 221184 0 - Live'));
      expect(k.suIdRc, 0);
      expect(k.suCtxRc, 0);
      expect(k.suIdLine, contains('uid=0(root)'));
      expect(k.suIdLine, contains('context=u:r:ksu:s0'));
      expect(k.suCtx, 'u:r:ksu:s0');
      expect(k.suOk, isTrue);
      expect(k.loaded, isTrue);
      expect(k.trackThrone, 'patched');
      expect(k.errors, isEmpty);
    });

    test('finit.log（FINIT_KO=module.ko）', () {
      expect(r.finit.ok, isTrue);
      expect(r.finit.rc, 0);
      expect(r.finit.errno, 0);
      expect(r.finit.ko, '/data/local/tmp/rk/module.ko');
      expect(r.finit.openFail, isFalse);
    });

    test('无 ksu/finit 日志 → 有 cap16 但不算成功（ksu-slide）', () {
      final r2 = parse98260Logs(cabLog: cabWin);
      expect(r2.success, isFalse);
      expect(r2.verdictCode, C98260Verdict.ksuSlide);
      expect(r2.cap16Count, 1);
    });
  });

  group('失败归因', () {
    test('全部 miss → miss', () {
      final r = parse98260Logs(cabLog: cabMiss);
      expect(r.verdictCode, C98260Verdict.miss);
      expect(r.hitCount, 0);
      expect(r.cap16Count, 0);
      expect(r.attempts.length, 2);
      expect(r.finished, isTrue);
      expect(r.sawFailLine, isTrue);
    });

    test('命中被外人抢页（P375） → foreign', () {
      final r = parse98260Logs(cabLog: cabForeignHalf);
      expect(r.verdictCode, C98260Verdict.foreign);
      expect(r.hitCount, 1);
      expect(r.foreignCount, 1);
      expect(r.halfCount, 1);
      expect(r.cap16Count, 0);
      final a = r.attempts.single;
      expect(a.foreignSteal, isTrue);
      expect(a.foreignDesc, contains('sh'));
      expect(a.foreignDesc, contains('0x9dd077'));
      expect(a.halfFallback, isTrue);
      expect(a.enforceAfterReap, 1);
      expect(a.cap16, isFalse);
      expect(a.missed, isTrue);
    });

    test('只有 half 命中（无外人） → half', () {
      final r = parse98260Logs(cabLog: cabHalfOnly);
      expect(r.verdictCode, C98260Verdict.half);
      expect(r.halfOnly, isTrue);
      expect(r.foreignCount, 0);
      expect(r.hitCount, 1);
      expect(r.attempts.single.halfFallback, isTrue);
    });

    test('达成 enforce=0 但 cap16=0（P363 a6） → cap16', () {
      final r = parse98260Logs(cabLog: cabCap16Missing);
      expect(r.verdictCode, C98260Verdict.cap16);
      expect(r.reachedAny, isTrue);
      expect(r.cap16Count, 0);
      final a = r.attempts.single;
      expect(a.index, 6);
      expect(a.enforceAfterReap, 0);
      expect(a.fourZero, isTrue);
      expect(a.reached, isTrue);
      expect(a.cap16, isFalse);
    });

    test('命中但 enforce 仍 1（非 half、无外人） → enforce', () {
      final r = parse98260Logs(cabLog: cabEnforceStuck);
      expect(r.verdictCode, C98260Verdict.enforce);
      expect(r.hitCount, 1);
      expect(r.attempts.single.enforceAfterReap, 1);
      expect(r.attempts.single.cap16, isFalse);
    });
  });

  group('KSU 段失败面', () {
    // 失败发的真实形态：日志在失败的那一步就中断了（后面不会再有 su 成功行）
    const slideOk = 'KSU_SLIDE kallsyms_printk=0xffffffd10052c944 syms_printk=0xffffffc08012c944 slide=0x1080400000\n';
    const patchedOk =
        'PATCHED=225 MISSING=0 REPAIRED=0 VERMAGIC=6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k SMP preempt mod_unload modversions aarch64\n'
        'KO_PATCH_RC=0\n';

    test('KSU_SLIDE 缺失 → ksu-slide', () {
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: '');
      expect(r.verdictCode, C98260Verdict.ksuSlide);
      expect(r.ksu.slide, isEmpty);
      expect(r.ksu.hasAny, isFalse);
    });

    test('ko_patch 失败（KO_PATCH_RC=1）→ ksu-patch', () {
      final r = parse98260Logs(
          cabLog: cabHitCap16, ksuLog: '$slideOk KO_PATCH_RC=1\n'.replaceAll(' \n', '\n'));
      expect(r.verdictCode, C98260Verdict.ksuPatch);
      expect(r.ksu.koPatchRc, 1);
      expect(r.ksu.patched, isNull);
    });

    test('finit errno=8 ENOEXEC（旧 slide / vermagic 不对）→ ksu-finit', () {
      final ksu = '$slideOk$patchedOk'
          'KSU_FINIT ok=0 rc=-1 errno=8\nKSU_MODS=0\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.verdictCode, C98260Verdict.ksuFinit);
      expect(r.ksu.finitOk, isFalse);
      expect(r.ksu.finitErrno, 8);
      expect(r.ksu.finitLoaded, isFalse);
      expect(r.success, isFalse);
    });

    test('finit errno=17 EEXIST（已加载，幂等）视为已加载', () {
      final ksu = ksuWin.replaceAll(
          'KSU_FINIT ok=1 rc=0 errno=0', 'KSU_FINIT ok=0 rc=-1 errno=17');
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.ksu.finitOk, isFalse);
      expect(r.ksu.finitLoaded, isTrue);
      expect(r.verdictCode, C98260Verdict.ok);
      expect(r.success, isTrue);
    });

    test('finit 成功但 KSU_MODS=0 → ksu-mods', () {
      final ksu = '$slideOk$patchedOk'
          'KSU_FINIT ok=1 rc=0 errno=0\nKSU_MODS=0\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.verdictCode, C98260Verdict.ksuMods);
      expect(r.ksu.finitOk, isTrue);
      expect(r.ksu.loaded, isFalse);
    });

    test('ksud late-load 失败 → ksu-late', () {
      final ksu = '$slideOk$patchedOk'
          'KSU_FINIT ok=1 rc=0 errno=0\nKSU_MODS=1\nKSU_LATE_RC=1\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.verdictCode, C98260Verdict.ksuLate);
      expect(r.ksu.lateRc, 1);
      expect(r.success, isFalse);
    });

    test('kernelsu Live 但 su 不可用（SU_ID_RC=1）→ su', () {
      final ksu = '$slideOk$patchedOk'
          'KSU_FINIT ok=1 rc=0 errno=0\nKSU_MODS=1\nKSU_LATE_RC=0\n'
          'kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)\n'
          'su: permission denied\nSU_ID_RC=1\nSU_CTX_RC=1\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.verdictCode, C98260Verdict.su);
      expect(r.ksu.suOk, isFalse);
      expect(r.success, isFalse);
      expect(r.ksu.loaded, isTrue);
    });

    test('ko_patch 的 ERR= 行会进 errors', () {
      final ksu = '$ksuWin\nERR=vermagic\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.ksu.errors, contains('ERR=vermagic'));
    });

    test('空 ksu 日志 → 有 cap16 → ksu-slide', () {
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: '');
      expect(r.verdictCode, C98260Verdict.ksuSlide);
      expect(r.ksu.hasAny, isFalse);
    });
  });

  group('其它', () {
    test('日志还在写（没有 SUCCESS/FAIL/TEND/rc）→ running', () {
      final cab = cabMiss.split('FAIL')[0];
      final r = parse98260Logs(cabLog: cab);
      expect(r.finished, isFalse);
      expect(r.verdictCode, C98260Verdict.running);
    });

    test('`echo __RC=0` 也算正常结束', () {
      final r = parse98260Logs(
          cabLog: '$cabMiss\n__RC=0\n');
      expect(r.finished, isTrue);
      expect(r.shellRc, 0);
    });

    test('attempt 干净中止（纯度闸）会被记录但不叫命中', () {
      const cab = '===== attempt 1/30 (posix=800) =====\n'
          'attempt 1 干净中止（纯度闸 skip）⇒ 继续下一发\n'
          '===== attempt 2/30 (posix=800) =====\n'
          'attempt 2 未成（enforce 仍 1）\n'
          'FAIL（未达成，enforce=1）\n';
      final r = parse98260Logs(cabLog: cab);
      expect(r.attempts[0].skipped, isTrue);
      expect(r.hitCount, 0);
      expect(r.verdictCode, C98260Verdict.miss);
    });

    test('`[judge] got 来自` 是自己（mrc34）不算 foreign', () {
      const cab = '===== attempt 1/30 (posix=800) =====\n'
          '[judge] got 来自：              mrc34-8468    [005] .....    66.53: mm_page_alloc: page=00 pfn=0xb8eb1e order=1 migratetype=0 gfp_flags=GFP_KERNEL\n'
          '[stream] page_freed=1 pfn=0xb8eb1e order=1 cpu=5 (712 ms, 0 iter)\n'
          'attempt 1 未成（enforce 仍 1）\n'
          'FAIL（未达成，enforce=1）\n';
      final r = parse98260Logs(cabLog: cab);
      expect(r.foreignCount, 0);
      expect(r.attempts.single.gotFrom.single.foreign, isFalse);
    });

    test('增量拼接解析与整份解析结果一致（实时进度用）', () {
      final full = parse98260Logs(
          cabLog: cabWin, ksuLog: ksuWin, finitLog: finitWin);
      final half1 = parse98260Logs(
        cabLog: cabWin.substring(0, cabWin.length ~/ 2),
        ksuLog: ksuWin.substring(0, ksuWin.length ~/ 2),
      );
      // 前半段不该已经判成功（ksu 未走完）
      expect(half1.success, isFalse);
      final full2 = parse98260Logs(
          cabLog: cabWin, ksuLog: ksuWin, finitLog: finitWin);
      expect(full2.verdictCode, full.verdictCode);
      expect(full2.hitCount, full.hitCount);
      expect(full2.ksu.suOk, full.ksu.suOk);
    });

    test('空日志不炸', () {
      final r = parse98260Logs();
      expect(r.attempts, isEmpty);
      expect(r.success, isFalse);
      expect(r.verdictCode, C98260Verdict.running);
      expect(r.ksu.hasAny, isFalse);
      expect(r.finit.hasAny, isFalse);
    });

    test('`[warn] posix_timers_cache 已被撑到 N` 开头的行不会丢 attempt 号', () {
      const cab = '[warn] posix_timers_cache 已被撑到 33824 个对象（基线 ~256）⇒ 命中率会下降\n'
          '===== attempt 1/30 (posix=33824) =====\n'
          'attempt 1 未成（enforce 仍 1）\n'
          'FAIL（未达成，enforce=1）\n';
      final r = parse98260Logs(cabLog: cab);
      expect(r.attempts.single.index, 1);
      expect(r.attempts.single.posix, 33824);
    });

    test('FINT_OPENFAIL 也会被记录', () {
      const finit = 'FINT_OPENFAIL errno=2 ko=/data/local/tmp/rk/module.ko pid=8435\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksuWin, finitLog: finit);
      expect(r.finit.openFail, isTrue);
      expect(r.finit.openErrno, 2);
      expect(r.finit.ko, '/data/local/tmp/rk/module.ko');
    });
  });


  group('§177 KSU 段（KSU_MODE=install 子命令全套 / SU_ENABLE=0 / late-load）', () {
    const slideOk =
        'KSU_SLIDE kallsyms_printk=0xffffffd10052c944 syms_printk=0xffffffc08012c944 slide=0x1080400000\n';
    const patchedOk =
        'PATCHED=225 MISSING=0 REPAIRED=0 VERMAGIC=6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k SMP preempt mod_unload modversions aarch64\nKO_PATCH_RC=0\n';
    const fintOk = 'KSU_FINIT ok=1 rc=0 errno=0 params=[allow_shell=1]\nKSU_MODS=1\n';
    const stepsAllOk =
        'KSU_MODE=install SU_ENABLE=1 KSU_STEPS=install,feature,post-fs-data,service,boot-completed,sepolicy,resetprop,initrc,su\n'
        'KSU_INSTALL_RC=0\nKSU_FEATURE_RC=0\nKSU_PFD_RC=0\nKSU_SVC_RC=0\nKSU_BC_RC=0\n'
        'KSU_SEPOLICY_RC=0\nKSU_SEPOLICY_RC=0\nKSU_RESETPROP_RC=0\nKSU_INITRC_RC=0\n';

    test('KSU_MODE=install 子命令全 RC=0 + su 用 → ok', () {
      final ksu = '$slideOk$patchedOk$fintOk$stepsAllOk'
          'kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)\n'
          'uid=0(root) gid=0(root) context=u:r:ksu:s0\nSU_ID_RC=0\nu:r:ksu:s0\nSU_CTX_RC=0\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.ksu.mode, 'install');
      expect(r.ksu.stepRcs.length, 9);
      expect(r.ksu.stepRcs.every((e) => e == 0), isTrue);
      expect(r.ksu.tailOk, isTrue);
      expect(r.ksu.suWasEnabled, isTrue);
      expect(r.ksu.suOk, isTrue);
      expect(r.success, isTrue);
      expect(r.verdictCode, C98260Verdict.ok);
    });

    test('install 子命令有失败步（KSU_FEATURE_RC=1）→ ksu-steps', () {
      final ksu = '$slideOk$patchedOk$fintOk'
          '${stepsAllOk.replaceFirst('KSU_FEATURE_RC=0', 'KSU_FEATURE_RC=1')}'
          'kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)\n'
          'uid=0(root) context=u:r:ksu:s0\nSU_ID_RC=0\nu:r:ksu:s0\nSU_CTX_RC=0\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.ksu.stepsOk, isFalse);
      expect(r.ksu.tailOk, isFalse);
      expect(r.verdictCode, C98260Verdict.ksuSteps);
      expect(r.success, isFalse);
    });

    test('SU_ENABLE=0（feature set su_compat 0，无 su 验证）→ suWasEnabled=false，不判 su', () {
      final ksu = '$slideOk$patchedOk$fintOk'
          'KSU_MODE=install SU_ENABLE=0 KSU_STEPS=install,feature,post-fs-data,service,boot-completed,sepolicy,resetprop,initrc,su\n'
          'KSU_INSTALL_RC=0\nKSU_FEATURE_RC=0\nKSU_PFD_RC=0\nKSU_SVC_RC=0\nKSU_BC_RC=0\nKSU_SEPOLICY_RC=0\n'
          'KSU_RESETPROP_RC=0\nKSU_INITRC_RC=0\n'
          "Feature 'su_compat' set to 0 (disabled)\nKSU_SUCOMPAT_SET0_RC=0\n"
          'kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)\nSU_ENABLE=0\n';
      final k = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu).ksu;
      expect(k.suEnable, 0);
      expect(k.suEnableOffLine, isTrue);
      expect(k.suWasEnabled, isFalse);
      expect(k.suCompatDisabled, isTrue);
      expect(k.suCompatSet0Rc, 0);
      expect(k.suOk, isFalse);
      expect(k.tailOk, isTrue);
      expect(k.loaded, isTrue);
    });

    test('KSU_MODE=late-load 仍按 KSU_LATE_RC 判', () {
      final ksu = '$slideOk$patchedOk$fintOk'
          'KSU_MODE=late-load SU_ENABLE=1 KSU_STEPS=install,feature\nKSU_LATE_RC=0\n'
          'kernelsu 221184 0 - Live\nuid=0(root) context=u:r:ksu:s0\nSU_ID_RC=0\nu:r:ksu:s0\nSU_CTX_RC=0\n';
      final r = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksu);
      expect(r.ksu.isLateLoadMode, isTrue);
      expect(r.ksu.tailOk, isTrue);
      expect(r.verdictCode, C98260Verdict.ok);
      final bad = ksu.replaceFirst('KSU_LATE_RC=0', 'KSU_LATE_RC=1');
      final r2 = parse98260Logs(cabLog: cabHitCap16, ksuLog: bad);
      expect(r2.ksu.tailOk, isFalse);
      expect(r2.verdictCode, C98260Verdict.ksuLate);
    });

    test('KSU_FINIT 带 params=[…] 仍能解析', () {
      final k =
          parse98260Logs(cabLog: cabHitCap16, ksuLog: '$slideOk$patchedOk$fintOk').ksu;
      expect(k.finitOk, isTrue);
      expect(k.finitErrno, 0);
      expect(k.mods, 1);
    });
  });

  // ------------------------------------------------------------------ §178

  group('§178 退出口 panic：pending 僵尸识别 + live 完成判据', () {
    /// 真实行（2026-12-26 rk98260_p1226_223235.log §2.1）
    const pendingOnly = r'''
===== attempt 1/30 (posix=864) =====
[stream] page_freed=0 pfn=0 order=-1 cpu=-1 (33453 ms, 0 iter)
[uaf] ★★★ 判据未覆盖（ah=0）⇒ **不收尸**：避免 rb_erase 踩垃圾 panic
[uaf]   本发计为白跑；要旧行为（会 panic 重启）用 REAP_ON_MISS=1
[uaf] 僵尸保留 pid=19261（不 wait4；cache 会涨，多发后建议重启）
[uaf] ★ 登记 pending 僵尸 pid=19261：必须保持进程存活（否则 init 收尸会 panic）
attempt 1 未成（enforce 仍 0）
''';

    /// 先 miss（登记 pending 僵尸）再命中（§178 复现型）；命中后常驻 park
    const pendingThenHit = r'''
===== attempt 1/30 (posix=864) =====
[stream] page_freed=0 pfn=0 order=-1 cpu=-1 (33453 ms, 0 iter)
[uaf] 僵尸保留 pid=19261（不 wait4；cache 会涨，多发后建议重启）
[uaf] ★ 登记 pending 僵尸 pid=19261：必须保持进程存活（否则 init 收尸会 panic）
attempt 1 未成（enforce 仍 0）
===== attempt 2/30 (posix=865) =====
[stream] page_freed=1 pfn=0xb80992 order=1 cpu=1 (712 ms, 0 iter)
[uaf] enforce after reap=0
[anchor] immediate pid=8350 selfuid=0 ever0=1 resuid=0/2000/2000 cap_rc=0 cap_eff=0x992778/0xffffff8b cap16=1 cnt=747
attempt 2 达成（enforce=0）（NO_EARLY_EXIT ⇒ 继续下一发）
*** STOP_ON_KSU: kernelsu 已在 /proc/modules ⇒ 停手 ***
SUCCESS（enforce=1）
[hold] ★★ 未收尸僵尸 1 个 [19261] ⇒ 常驻 park（subreaper=1，init 永不收尸；EXIT_ON_MISS=1 可强制退出）
[hold] 存活中（5s）enforce=0 pending=1 [19261]（切勿收尸）
''';

    test('解析 pending 僵尸 pid（登记行 / 僵尸保留行，去重）', () {
      final r = parse98260Logs(cabLog: pendingOnly);
      expect(r.pendingZombiePids, [19261]);
      expect(r.hasPendingZombie, isTrue);
      expect(chain98260HasPendingZombie(pendingOnly), isTrue);
    });

    test('硬闸 / foreign_cover 的登记行也认', () {
      const log = '[uaf] ★ 登记 pending 僵尸 pid=19262（硬闸）\n'
          '[uaf] ★ 登记 pending 僵尸 pid=19263（foreign_cover）\n';
      final r = parse98260Logs(cabLog: log);
      expect(r.pendingZombiePids, [19262, 19263]);
      expect(r.hasPendingZombie, isTrue);
    });

    test('[hold] park 行也能看出 pending（即使没有 pid 台账行）', () {
      const park = '[hold] ★★ 未收尸僵尸 2 个 [19261,19529] ⇒ 常驻 park（subreaper=1）\n';
      const alive = '[hold] 存活中（60s）enforce=1 pending=2 [19261,19529]（切勿收尸）\n';
      const ignored =
          '[hold] §178：HOLD_MAX_S=20 被忽略 —— 还有 2 个 pending 僵尸 [19261,19529]\n';
      expect(parse98260Logs(cabLog: park).hasPendingZombie, isTrue);
      expect(parse98260Logs(cabLog: alive).hasPendingZombie, isTrue);
      expect(parse98260Logs(cabLog: ignored).hasPendingZombie, isTrue);
      expect(
          parse98260Logs(
                  cabLog: '[hold] 存活中（60s）enforce=1 pending=0 []（切勿收尸）\n')
              .hasPendingZombie,
          isFalse);
    });

    test('干净成功日志没有 pending 僵尸 ⇒ 可以 pkill', () {
      expect(parse98260Logs(cabLog: cabWin).hasPendingZombie, isFalse);
      expect(parse98260Logs(cabLog: cabHitCap16).hasPendingZombie, isFalse);
      expect(chain98260HasPendingZombie(cabWin), isFalse);
    });

    test('成功 + pending 僵尸（复现型）⇒ 认定成功但禁止 pkill', () {
      final r = parse98260Logs(
          cabLog: pendingThenHit, ksuLog: ksuWin, finitLog: finitWin);
      expect(r.hasPendingZombie, isTrue);
      expect(r.pendingZombiePids, [19261]);
      expect(r.sawSuccessLine, isTrue);
      expect(is98260LiveSuccess(r), isTrue);
      expect(is98260LiveFinished(r), isTrue);
      expect(chain98260HasPendingZombie(pendingThenHit), isTrue);
    });

    test('ksu.allGreen：全绿才对；任一失败面 / 空日志都不算', () {
      final ok = parse98260Logs(cabLog: cabHitCap16, ksuLog: ksuWin).ksu;
      expect(ok.allGreen, isTrue);
      // 空日志
      expect(parse98260Logs(cabLog: cabHitCap16, ksuLog: '').ksu.allGreen, isFalse);
      // finit 成功但 kernelsu 不在 /proc/modules（KSU_MODS=0 且无 kernelsu Live 行）
      expect(
          parse98260Logs(
                  cabLog: cabHitCap16,
                  ksuLog: ksuWin
                      .replaceFirst('KSU_MODS=1', 'KSU_MODS=0')
                      .replaceFirst(
                          'kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)\n', ''))
              .ksu
              .allGreen,
          isFalse);
      // kopatch 失败
      expect(
          parse98260Logs(
                  cabLog: cabHitCap16,
                  ksuLog: ksuWin.replaceFirst('KO_PATCH_RC=0', 'KO_PATCH_RC=1'))
              .ksu
              .allGreen,
          isFalse);
      // su 没闭环
      expect(
          parse98260Logs(
                  cabLog: cabHitCap16,
                  ksuLog: ksuWin.replaceFirst('SU_ID_RC=0', 'SU_ID_RC=1'))
              .ksu
              .allGreen,
          isFalse);
      // SU_ENABLE=0（关掉「启用 su」）⇒ 不要求 su，其余全绿就算全绿
      const suOff = 'KSU_SLIDE kallsyms_printk=0xffffffd10052c944 syms_printk=0xffffffc08012c944 slide=0x1080400000\n'
          'PATCHED=225 MISSING=0 REPAIRED=0 VERMAGIC=6.12.58-android16-6\nKO_PATCH_RC=0\n'
          'KSU_FINIT ok=1 rc=0 errno=0\nKSU_MODS=1\n'
          'KSU_MODE=install SU_ENABLE=0 KSU_STEPS=install,feature\n'
          'KSU_INSTALL_RC=0\nKSU_FEATURE_RC=0\n'
          'kernelsu 221184 0 - Live 0xffffffd1000f2000 (O)\nSU_ENABLE=0\n';
      expect(parse98260Logs(cabLog: cabHitCap16, ksuLog: suOff).ksu.allGreen, isTrue);
    });

    test('live 成功判据：SUCCESS + ksu 全绿（不等 ShizukuShell.run 返回）', () {
      final win = parse98260Logs(
          cabLog: cabWin, ksuLog: ksuWin, finitLog: finitWin);
      expect(is98260LiveSuccess(win), isTrue);
      // 只有 cab 的 SUCCESS、ksu 不全绿 ⇒ 不算成功
      final noKsu = parse98260Logs(cabLog: cabWin);
      expect(noKsu.sawSuccessLine, isTrue);
      expect(is98260LiveSuccess(noKsu), isFalse);
      // 日志还在写（没 SUCCESS/FAIL）⇒ 既不算完成也不算成功
      final running = parse98260Logs(
          cabLog: cabWin.substring(0, cabWin.indexOf('SUCCESS')),
          ksuLog: ksuWin);
      expect(is98260LiveFinished(running), isFalse);
      expect(is98260LiveSuccess(running), isFalse);
      // 「加载 KernelSU」关掉 ⇒ 跳过 KSU 段（ksu_load.log 为空）：SUCCESS + cap16 即成功
      expect(is98260LiveSuccess(parse98260Logs(cabLog: cabWin), ksuEnabled: false),
          isTrue);
      expect(is98260LiveFinished(parse98260Logs(cabLog: cabWin), ksuEnabled: false),
          isTrue);
    });

    test('live 终局判据：FAIL 立刻结束；SUCCESS 但 ksu 未全绿给 grace 兜底', () {
      final fail = parse98260Logs(cabLog: cabMiss);
      expect(fail.sawFailLine, isTrue);
      expect(is98260LiveFinished(fail), isTrue);
      expect(is98260LiveSuccess(fail), isFalse);
      // SUCCESS 已打印但 ksu_load.log 还没全绿（时序/日志截断）⇒ 先等，超过 grace 才收尾
      final partial = parse98260Logs(cabLog: cabWin);
      expect(is98260LiveFinished(partial, sinceSuccess: Duration.zero), isFalse);
      expect(
          is98260LiveFinished(partial,
              sinceSuccess: const Duration(seconds: 6)),
          isTrue);
      // ksu 全绿则不必等 grace
      final win = parse98260Logs(cabLog: cabWin, ksuLog: ksuWin);
      expect(is98260LiveFinished(win, sinceSuccess: Duration.zero), isTrue);
    });
  });
}
