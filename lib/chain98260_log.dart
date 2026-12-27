/// CVE-2026-98260 路线（ONE_SHOT 一发全链）的日志解析 —— 纯 Dart，可离线单测。
///
/// 输入三份日志（都在设备 /data/local/tmp/rk/ 下，由 mrc34 / cabB 写）：
///
///  | 文件 | 写者 | 内容 |
///  |---|---|---|
///  | `cab_<TAG>.log` | mrc34（stdout→文件） | 每发 attempt：`page_freed=1` / `[uaf] enforce after reap=` / `[anchor] … cap16=` / `attempt N 达成|未成` / `SUCCESS|FAIL` |
///  | `ksu_load.log` | mrc34 的 KSU 块（anchor fork 的 sh） | `KSU_SLIDE` → `PATCHED=` → `KO_PATCH_RC=` → `KSU_FINIT` → `KSU_MODS=` → `KSU_LATE_RC=` → `su -c id` / `SU_ID_RC` / `SU_CTX_RC` |
///  | `finit.log` | mrc34 anchor（cap16 后） | `FINT_MODULE ok=… rc=… errno=… ko=…`（FINIT_KO=module.ko） |
///
/// 判据（来自 §174 §32 / §176 §7 的成功发 P370/P371/P373）：
///  1. attempt：`page_freed=1` → `[uaf] enforce after reap=0` →
///     `[anchor] immediate … cap16=1`（uid0 + enforce=0 + cap_effective bit16）→ `attempt N 达成`
///  2. KSU：`KSU_SLIDE slide=0x…` → `PATCHED=225 MISSING=0 REPAIRED=0` → `KO_PATCH_RC=0`
///     → `KSU_FINIT ok=1 rc=0 errno=0` → `KSU_MODS=1` → `KSU_LATE_RC=0` → `kernelsu … Live`
///     → `su -c id` 出 `uid=0(root) … context=u:r:ksu:s0`（`SU_ID_RC=0` / `SU_CTX_RC=0`）
///  3. 失败面：`page_freed=0`（miss）/ `[half] ★ fallback 半页命中`（half 无效果）/ 
///     `[judge] got 来自：` 里出现外人 comm（foreign 抢页）/ `达成` 但 `cap16=0`（命中的不是 CRED2 槽）
library;

/// `[judge] got 来自：` 抓到的「谁先分配了目标页」（trace 行的 comm-pid）
class C98260GotFrom {
  /// trace 行原样的 comm-pid token（如 `sh-8326`）
  final String token;

  /// 去掉尾部 `-<pid>` 的 comm（如 `sh`）
  final String comm;

  /// 该 alloc 的 pfn（`pfn=0x…`，可能为空）
  final String pfn;

  const C98260GotFrom(this.token, this.comm, this.pfn);

  /// 是不是「外人」抢到的（不是 mrc34 自己）
  bool get foreign => !comm.contains('mrc34');

  @override
  String toString() => '$comm${pfn.isEmpty ? '' : '→$pfn'}';
}

/// 一次 attempt（`===== attempt N/M =====` 到下一个 header）
class C98260Attempt {
  final int index;

  /// `(posix=…种子数)`：`posix_timers_cache` 当前对象数（>4000 说明 cache 被 churn 撑大，命中率会降）
  int? posix;

  /// 有没有命中目标页（`[stream] page_freed=1` 或 `[tail] ★ page_freed=1`）
  bool pageFreed = false;

  /// 命中页的 order（1=8KB 主路径，0=4KB half 路径）
  int? order;

  /// 命中页的 pfn（`0x…`）
  String pfn = '';

  /// `[rearm] ⑦ fast 重开结果：dh=1`（或 `[flow] rearm_hit=1`）⇒ 命中后 8KB 重新抢到
  bool rearmHit = false;

  /// `[half] ★ fallback 半页命中` ⇒ 走 half 分支（§176：7 个 half 命中全部 cap16=False）
  bool halfFallback = false;

  /// `[judge] got 来自：` 记录（外人抢页的诊断）
  final List<C98260GotFrom> gotFrom = [];

  /// `attempt N 干净中止（纯度闸 skip）`
  bool skipped = false;

  /// `[uaf] enforce after reap=0/1`
  int? enforceAfterReap;

  /// `[anchor] immediate … selfuid=N`（0=anchor 已是 uid0）
  int? selfUid;

  /// `[anchor] t=… SELF Uid=0/0/0/0 … probe proof=1 … *** SELF FOUR ZERO ***`
  bool fourZero = false;
  bool proof = false;

  /// `cap16=1`（cap_effective bit16 = CAP_SYS_MODULE；ONE_SHOT 三 tile 命中的判据）
  bool cap16 = false;

  /// `attempt N 达成（enforce=0）`
  bool reached = false;

  /// `attempt N 未成（enforce 仍 N）`
  bool missed = false;
  int? missedEnforce;

  C98260Attempt(this.index);

  bool get hit => pageFreed;

  /// 「命中后被外人抢走」：只在真命中（page_freed=1）的 attempt 上算（§176 的口径）
  bool get foreignSteal => pageFreed && gotFrom.any((g) => g.foreign);

  String get foreignDesc => gotFrom
      .where((g) => g.foreign)
      .map((g) => g.toString())
      .join(', ');
}

/// KSU 段（`ksu_load.log`）的解析结果
class C98260Ksu {
  /// `KSU_SLIDE kallsyms_printk=… syms_printk=… slide=0x…`
  String slide = '';
  String kallsymsPrintk = '';
  String symsPrintk = '';

  /// `PATCHED=225 MISSING=0 REPAIRED=0 VERMAGIC=…`
  int? patched;
  int? missing;
  int? repaired;
  String vermagic = '';

  /// `TRACK_THRONE=…`（patched / unavailable / absent / no_reloc …）
  String trackThrone = '';

  /// `KO_PATCH_RC=…`
  int? koPatchRc;

  /// `KSU_FINIT ok=… rc=… errno=…`
  bool? finitOk;
  int? finitRc;
  int? finitErrno;

  /// `KSU_MODS=…`（/proc/modules 里有没有 `kernelsu`）
  int? mods;

  /// `KSU_LATE_RC=…`（ksud late-load 退出码；仅 `KSU_MODE=late-load` 时会有）
  int? lateRc;

  /// §177 `KSU_MODE=install|late-load` / `SU_ENABLE=0|1` / `KSU_STEPS=…` 头部行
  String mode = '';
  int? suEnable;
  String steps = '';

  /// §177 `KSU_MODE=install`（默认）的固定子命令逐步退出码（`KSU_*_RC`）：
  /// install / feature / post-fs-data / services / boot-completed / sepolicy / resetprop / initrc
  int? installRc;
  int? featureRc;
  int? pfdRc;
  int? svcRc;
  int? bcRc;
  final List<int> sepolicyRcs = [];
  int? resetpropRc;
  int? initrcRc;
  int? suCompatSet0Rc;

  /// `Feature 'su_compat' set to 0`（SU_ENABLE=0 ⇒ ksud feature set su_compat 0）
  bool suCompatDisabled = false;

  /// 末尾的 `SU_ENABLE=0` 行
  bool suEnableOffLine = false;

  /// `kernelsu 221184 0 - Live …` 行
  bool kernelsuLive = false;
  String kernelsuLine = '';

  /// `su -c id` 输出 / `SU_ID_RC` / `SU_CTX_RC`
  String suIdLine = '';
  String suCtx = '';
  int? suIdRc;
  int? suCtxRc;

  /// kopatch / finit / ksud 打出的 ERR 行（如 `ERR=vermagic`、`ERR=track_throne:…`）
  final List<String> errors = [];

  bool get hasAny =>
      slide.isNotEmpty ||
      patched != null ||
      finitOk != null ||
      mods != null ||
      lateRc != null ||
      mode.isNotEmpty ||
      installRc != null ||
      featureRc != null ||
      pfdRc != null ||
      svcRc != null ||
      bcRc != null ||
      sepolicyRcs.isNotEmpty ||
      resetpropRc != null ||
      initrcRc != null ||
      suCompatSet0Rc != null ||
      suIdRc != null ||
      suCtxRc != null ||
      errors.isNotEmpty;

  /// `finit_module` 成功，或「已加载（errno=17 EEXIST）」的幂等成功
  bool get finitLoaded =>
      finitOk == true || (finitErrno == 17 && (mods == 1 || kernelsuLive));

  /// `kernelsu` 确实在 `/proc/modules`
  bool get loaded => mods == 1 || kernelsuLive;

  /// §177：`KSU_MODE=late-load`（回旧行为：ksud late-load，会重启管理器）
  bool get isLateLoadMode => mode == 'late-load';

  /// §177：`KSU_MODE=install` 的逐步 RC（非空项；旧格式/无子命令时为 []）
  List<int> get stepRcs => [
        if (installRc != null) installRc!,
        if (featureRc != null) featureRc!,
        if (pfdRc != null) pfdRc!,
        if (svcRc != null) svcRc!,
        if (bcRc != null) bcRc!,
        ...sepolicyRcs,
        if (resetpropRc != null) resetpropRc!,
        if (initrcRc != null) initrcRc!,
      ];

  /// §177 子命令全部 RC=0（无子命令 RC 的旧格式日志 ⇒ true，不拿它判）
  bool get stepsOk => stepRcs.isEmpty || stepRcs.every((r) => r == 0);

  /// KSU 用户态收尾是否成功：§177 install ⇒ 子命令 RC 全 0；late-load/旧格式 ⇒ `KSU_LATE_RC==0`
  bool get tailOk {
    if (stepRcs.isNotEmpty) return stepsOk;
    if (lateRc != null) return lateRc == 0;
    return true;
  }

  /// 日志里「启用 su」是否开着（头部 `SU_ENABLE=1` / 无该行 ⇒ 默认开；SU_ENABLE=0 ⇒ 关）
  bool get suWasEnabled => suEnable != 0 && !suEnableOffLine;

  /// `su` 闭环判据：`su -c id` 输出里 `uid=0(root)` / `u:r:ksu:s0`，且 `SU_ID_RC=0`（若已打印）。
  /// （若日志被截断、`SU_ID_RC` 还没打印，只要 uid0 + ksu 上下文都在也算过）
  bool get suOk {
    if (suIdRc != null && suIdRc != 0) return false;
    final uid0 = suIdLine.contains('uid=0(root)');
    final ctx = suCtx.contains('u:r:ksu:s0') || suIdLine.contains('u:r:ksu:s0');
    return (suIdRc == 0 && (uid0 || ctx)) || (uid0 && ctx);
  }

  /// `ksu_load.log` **全绿**（KSU 段从头到尾成功；§178 live 完成判据的第二半）：
  ///   slide 有 → kopatch 成功（`PATCHED≥1 MISSING=0 KO_PATCH_RC=0`）→ finit 成功（含 EEXIST 幂等）
  ///   → kernelsu 在 /proc/modules → 用户态收尾 RC 全 0 →（启用 su 时）su 闭环。
  /// 注：`SU_ENABLE=0`（关掉「启用 su」）时没有 su 验证，不算失败；`KSU_ENABLE=0`（关掉 KSU 段、
  /// ksu_load.log 为空）由调用方（is98260LiveSuccess）的 `ksuEnabled` 分支处理。
  bool get allGreen =>
      slide.isNotEmpty &&
      koPatchRc == 0 &&
      patched != null &&
      (missing ?? 0) == 0 &&
      finitLoaded &&
      loaded &&
      tailOk &&
      (!suWasEnabled || suOk);
}

/// `finit.log`（cap16 后 anchor 加载 FINIT_KO=module.ko）
class C98260Finit {
  bool? ok;
  int? rc;
  int? errno;
  String ko = '';
  bool openFail = false;
  int? openErrno;

  bool get hasAny => ok != null || openFail;
}

/// 整份报告（cab + ksu + finit）
class C98260Report {
  /// 按 attempt 序号升序
  final List<C98260Attempt> attempts = [];

  /// `===== attempt N/M =====` 里的 M
  int attemptsMax = 0;

  /// mrc34 打印了 `TEND` / `rc=` / `SUCCESS` / `FAIL`（正常跑完）
  bool finished = false;

  /// mrc34 结尾的 `SUCCESS（enforce=N）` / `FAIL（未达成，enforce=N）`
  bool sawSuccessLine = false;
  bool sawFailLine = false;

  /// `echo __RC=$?` 的 rc（壳返回码）
  int? shellRc;

  /// `*** STOP_ON_KSU: kernelsu 已在 /proc/modules ⇒ 停手 ***`
  bool stoppedOnKsu = false;

  /// `[tpl] 形状汇总 … ⇒ ★ ONE_SHOT 三 tile 形状正确`
  bool oneShotShapeOk = false;

  /// `[triple] 候选 slab 数=N`（最后一次）
  int? tripleCandidates;

  /// `[hitrate] posix_total=N`
  int? posixTotal;

  /// 运行前自测的 slide（`[slide] 0x… (样本 N)`）
  String slide = '';

  /// `[pid] pid=… comm=mrc34`
  int? mrcPid;
  int? startUid;

  /// §178：日志里**登记过的 pending 僵尸** pid（`[uaf] ★ 登记 pending 僵尸 pid=N…` /
  /// `[uaf] 僵尸保留 pid=N…`）。rk98260 不收尸时留它们活着，自己必须常驻 park；
  /// 主进程一死 → 僵尸 reparent 给 init → init wait4 收尸 → 概率性 timerqueue_del panic。
  /// ⇒ App 侧**停止/清理时绝对不能 `pkill -9 -x rk98260`**（见 `hasPendingZombie`）。
  final List<int> pendingZombiePids = [];

  /// 日志里出现「还有 N 个 pending 僵尸 / 未收尸僵尸 N 个 / pending=N」（N>0），
  /// 但那一行没带具体 pid 列表（`[hold]` 行只报数量）。
  bool holdSawPending = false;

  /// 有没有 pending 僵尸（pid 台账非空或 `[hold]` 行报了 pending 数 > 0）
  bool get hasPendingZombie => pendingZombiePids.isNotEmpty || holdSawPending;

  final C98260Ksu ksu = C98260Ksu();
  final C98260Finit finit = C98260Finit();

  // ------------------------------------------------------------------ 聚合

  List<C98260Attempt> get hits => attempts.where((a) => a.pageFreed).toList();
  int get hitCount => hits.length;
  int get cap16Count => attempts.where((a) => a.cap16).length;
  int get foreignCount => attempts.where((a) => a.foreignSteal).length;
  int get halfCount => hits.where((a) => a.halfFallback).length;
  bool get reachedAny => attempts.any((a) => a.reached);

  /// 命中全部来自 half 分支（§176：half 命中 0/7 成功）
  bool get halfOnly => hitCount > 0 && hits.every((a) => a.halfFallback);

  /// 整链成功（判据见库文档）
  /// 整链成功：su 闭环 + kernelsu 已加载 + KSU 用户态收尾成功（§177 install 子命令 RC 全 0 / late-load RC=0）
  bool get success => ksu.suOk && ksu.loaded && ksu.tailOk;

  /// 失败/进行中的归因码（见 [C98260Verdict]）
  String get verdictCode {
    if (success) return C98260Verdict.ok;
    if (!finished) return C98260Verdict.running;
    if (attempts.isEmpty) return C98260Verdict.unknown;
    if (cap16Count == 0) {
      if (hitCount == 0) return C98260Verdict.miss;
      if (reachedAny) return C98260Verdict.cap16;
      if (foreignCount > 0) return C98260Verdict.foreign;
      if (halfOnly) return C98260Verdict.half;
      return C98260Verdict.enforce;
    }
    // 有 cap16 ⇒ 卡在 KSU / su 段
    if (ksu.slide.isEmpty) return C98260Verdict.ksuSlide;
    if (ksu.koPatchRc != 0 || ksu.patched == null) {
      return C98260Verdict.ksuPatch;
    }
    if (!ksu.finitLoaded) return C98260Verdict.ksuFinit;
    if (!ksu.loaded) return C98260Verdict.ksuMods;
    if (!ksu.tailOk) {
      return ksu.stepRcs.isNotEmpty
          ? C98260Verdict.ksuSteps
          : C98260Verdict.ksuLate;
    }
    if (ksu.suWasEnabled && !ksu.suOk) return C98260Verdict.su;
    return C98260Verdict.unknown;
  }

  C98260Attempt _ensure(int idx) {
    for (final a in attempts) {
      if (a.index == idx) return a;
    }
    final a = C98260Attempt(idx);
    attempts.add(a);
    attempts.sort((x, y) => x.index.compareTo(y.index));
    return a;
  }

  C98260Attempt? get current =>
      attempts.isEmpty ? null : attempts.last;
}

/// 归因码常量
class C98260Verdict {
  /// 整链成功（su 可用 + kernelsu 已加载）
  static const ok = 'ok';

  /// 还在跑（日志没写完）
  static const running = 'running';

  /// 日志里没有任何 attempt
  static const unknown = 'unknown';

  /// 全部 attempt 都没有 `page_freed=1`（没抢到页）
  static const miss = 'miss';

  /// 命中但被外人抢走（`[judge] got 来自：` 是 sh/grep/sed/tail 之类）
  static const foreign = 'foreign';

  /// 只有 half-fallback 半页命中（`enforce` 仍 1 / `cap16=0`）
  static const half = 'half';

  /// `达成（enforce=0）` 了但 `cap16=0`（free 到 RZERO/SELINUX 槽而不是 CRED2）
  static const cap16 = 'cap16';

  /// 命中了但 `enforce after reap` 仍 1（没写进内核，或写到别的页）
  static const enforce = 'enforce';

  static const ksuSlide = 'ksu-slide';
  static const ksuPatch = 'ksu-patch';
  static const ksuFinit = 'ksu-finit';
  static const ksuMods = 'ksu-mods';
  static const ksuLate = 'ksu-late';

  /// §177 `KSU_MODE=install` 有子命令 RC != 0
  static const ksuSteps = 'ksu-steps';
  static const su = 'su';
}

/// 解析三份日志（可只给部分；缺失的当空串）。
C98260Report parse98260Logs({
  String cabLog = '',
  String ksuLog = '',
  String finitLog = '',
}) {
  final r = C98260Report();
  _parseCab(cabLog, r);
  _parseKsu(ksuLog, r.ksu);
  _parseFinit(finitLog, r.finit);
  return r;
}

// ------------------------------------------------------------------ cab

final _reAttemptHdr = RegExp(r'^===== attempt (\d+)/(\d+) \(posix=(\d+)\) =====');
final _reStream = RegExp(r'^\[stream\] page_freed=(\d+) pfn=([^\s]+) order=(-?\d+)');
final _reTailFree = RegExp(
    r'^\[tail\] ★ page_freed=1 after=(\d+)ms scans=(\d+) pfn=([^\s]+) order=(-?\d+)');
final _reRearm = RegExp(r'^\[rearm\] ⑦ fast 重开结果：dh=(\d+)');
final _reJudgeGot = RegExp(r'^\[judge\] got 来自：\s*(.+)$');
final _reEnfAfter = RegExp(r'^\[uaf\] enforce after reap=(\d)');
final _reImmediate = RegExp(r'^\[anchor\] immediate ');
final _reAnchorT = RegExp(r'^\[anchor\] t=(\d+)s');
final _reSelfUid = RegExp(r'selfuid=(\d+)');
final _reCap16 = RegExp(r'cap16=(\d)');
final _reProof = RegExp(r'probe proof=(\d)');
final _reReached = RegExp(r'^attempt (\d+) 达成');
final _reMissed = RegExp(r'^attempt (\d+) 未成（enforce 仍 (\d+)）');
final _reSkipped = RegExp(r'^attempt (\d+) 干净中止');
final _reTriple = RegExp(r'^\[triple\] 候选 slab 数=(\d+)');
final _reHitrate = RegExp(r'^\[hitrate\] posix_total=(\d+)');
final _reSlide = RegExp(r'^\[slide\] (0x[0-9a-fA-F]+) \(样本 \d+\)');
final _rePid = RegExp(r'^\[pid\] pid=(\d+) tid=(\d+) comm=(\S+)');
final _reDrop = RegExp(r'^\[drop\] 当前 uid=(\d+)');
final _reWarnPosix = RegExp(r'^\[warn\] posix_timers_cache 已被撑到 (\d+)');
final _reRcLine = RegExp(r'^rc=(-?\d+)\s*$');

// §178 pending 僵尸（rk98260 不收尸时登记；有它 ⇒ rk98260 必须常驻 park）
final _rePendingReg = RegExp(r'^\[uaf\].*登记 pending 僵尸 pid=(\d+)');
final _reZombieKept = RegExp(r'^\[uaf\] 僵尸保留 pid=(\d+)');
final _reHoldPendingCounts = <RegExp>[
  RegExp(r'^\[hold\].*pending=(\d+)'),
  RegExp(r'^\[hold\].*未收尸僵尸 (\d+) 个'),
  RegExp(r'^\[hold\].*还有 (\d+) 个 pending 僵尸'),
];

/// 把一行里的 pending 僵尸信息记进 [r]；返回是否命中（命中则继续下一行）
bool _parsePendingZombieLine(String line, C98260Report r) {
  final reg = _rePendingReg.firstMatch(line) ?? _reZombieKept.firstMatch(line);
  if (reg != null) {
    final pid = int.parse(reg.group(1)!);
    if (!r.pendingZombiePids.contains(pid)) r.pendingZombiePids.add(pid);
    return true;
  }
  if (line.startsWith('[hold]')) {
    for (final re in _reHoldPendingCounts) {
      final m = re.firstMatch(line);
      if (m != null) {
        if ((int.tryParse(m.group(1)!) ?? 0) > 0) r.holdSawPending = true;
        return true;
      }
    }
  }
  return false;
}

/// 日志里有没有 pending 僵尸（§178）：有 ⇒ **不能 `pkill -9 -x rk98260`**
/// （主进程一死，僵尸 reparent 给 init → init 收尸 → 概率性 timerqueue_del panic 重启）。
bool chain98260HasPendingZombie(String cabLog) =>
    parse98260Logs(cabLog: cabLog).hasPendingZombie;

/// live reader 的**终局判据**（§178）：本轮是否已有结论（不再等 `ShizukuShell.run` 返回）。
///
/// 背景：有 pending 僵尸时（修好的）rk98260 打完 `SUCCESS`/`FAIL` 会常驻 park、**不退出**，
/// `ShizukuShell.run(chain98260LaunchCmd(...))` 一直到 Shizuku 超时（33 分钟）才返回。
///   · `FAIL` 行 ⇒ 已有结论（失败）；
///   · `SUCCESS` 行 ⇒ 有结论；「加载 KernelSU」开着时还要 `ksu_load.log` 全绿。正常时序里
///     KSU 段在 `SUCCESS` 之前就写完了；给 [grace] 兜底（拿到 `SUCCESS` 后再等一个周期仍不全绿
///     ⇒ 当作失败结论，不无限等，比如 KSU 段失败/日志被截断）。
bool is98260LiveFinished(
  C98260Report rep, {
  bool ksuEnabled = true,
  Duration sinceSuccess = Duration.zero,
  Duration grace = const Duration(seconds: 6),
}) {
  if (rep.sawFailLine) return true;
  if (!rep.sawSuccessLine) return false;
  if (!ksuEnabled) return true;
  if (rep.ksu.allGreen) return true;
  return sinceSuccess >= grace;
}

/// live reader 的**成功判据**（§178）：`SUCCESS` + `ksu_load.log` 全绿即认定完成。
/// （`SUCCESS` 只是 rk98260 的「有 attempt 达成」，不等于整链成功；所以必须配上 KSU 全绿。
/// 「加载 KernelSU 模块」关掉时 rk98260 跳过 KSU 段 ⇒ ksu_load.log 为空，只看 `SUCCESS` + cap16。）
bool is98260LiveSuccess(C98260Report rep, {bool ksuEnabled = true}) =>
    rep.sawSuccessLine &&
    rep.cap16Count > 0 &&
    (!ksuEnabled || rep.ksu.allGreen);

void _parseCab(String text, C98260Report r) {
  if (text.isEmpty) return;
  C98260Attempt? cur;
  for (final raw in text.split('\n')) {
    final line = raw.trimRight();
    if (line.isEmpty) continue;

    final hdr = _reAttemptHdr.firstMatch(line);
    if (hdr != null) {
      final idx = int.parse(hdr.group(1)!);
      r.attemptsMax = int.parse(hdr.group(2)!);
      cur = r._ensure(idx);
      cur.posix = int.parse(hdr.group(3)!);
      continue;
    }
    final pidM = _rePid.firstMatch(line);
    if (pidM != null) {
      r.mrcPid = int.parse(pidM.group(1)!);
      continue;
    }
    final dropM = _reDrop.firstMatch(line);
    if (dropM != null) {
      r.startUid = int.parse(dropM.group(1)!);
      continue;
    }
    // §178：pending 僵尸登记 / [hold] 常驻 park 行（有它 ⇒ rk98260 不能死）
    if (_parsePendingZombieLine(line, r)) continue;
    final slideM = _reSlide.firstMatch(line);
    if (slideM != null) {
      r.slide = slideM.group(1)!;
      continue;
    }
    if (_reWarnPosix.hasMatch(line)) {
      // `[warn] posix_timers_cache 已被撑到 N 个对象`（cache 撑大 ⇒ 命中率会降）
      continue;
    }
    final tripleM = _reTriple.firstMatch(line);
    if (tripleM != null) {
      r.tripleCandidates = int.parse(tripleM.group(1)!);
      continue;
    }
    final hitrateM = _reHitrate.firstMatch(line);
    if (hitrateM != null) {
      r.posixTotal = int.parse(hitrateM.group(1)!);
      continue;
    }
    if (line.startsWith('[tpl] 形状汇总')) {
      if (line.contains('ONE_SHOT 三 tile 形状正确')) r.oneShotShapeOk = true;
      continue;
    }
    final streamM = _reStream.firstMatch(line);
    if (streamM != null) {
      final n = int.parse(streamM.group(1)!);
      if (n == 1) {
        cur ??= r._ensure(r.attempts.isEmpty ? 1 : r.attempts.last.index);
        cur.pageFreed = true;
        cur.pfn = streamM.group(2)!;
        cur.order = int.parse(streamM.group(3)!);
      }
      continue;
    }
    final tailM = _reTailFree.firstMatch(line);
    if (tailM != null) {
      cur ??= r._ensure(r.attempts.isEmpty ? 1 : r.attempts.last.index);
      cur.pageFreed = true;
      cur.pfn = tailM.group(3)!;
      cur.order = int.parse(tailM.group(4)!);
      continue;
    }
    final rearmM = _reRearm.firstMatch(line);
    if (rearmM != null) {
      if (rearmM.group(1) == '1') cur?.rearmHit = true;
      continue;
    }
    if (line.startsWith('[flow] rearm_hit=1')) {
      cur?.rearmHit = true;
      continue;
    }
    if (line.startsWith('[half] ★ fallback 半页命中')) {
      cur?.halfFallback = true;
      continue;
    }
    final gotM = _reJudgeGot.firstMatch(line);
    if (gotM != null) {
      final rest = gotM.group(1)!.trim();
      final tok = rest.split(RegExp(r'\s+')).first;
      String comm = tok;
      final cm = RegExp(r'^(.+)-(\d+)$').firstMatch(tok);
      if (cm != null) comm = cm.group(1)!;
      final pm = RegExp(r'pfn=(0x[0-9a-fA-F]+)').firstMatch(rest);
      (cur ??= r._ensure(r.attempts.isEmpty ? 1 : r.attempts.last.index))
          .gotFrom
          .add(C98260GotFrom(tok, comm, pm?.group(1) ?? ''));
      continue;
    }
    final enfM = _reEnfAfter.firstMatch(line);
    if (enfM != null) {
      cur?.enforceAfterReap = int.parse(enfM.group(1)!);
      continue;
    }
    if (_reImmediate.hasMatch(line)) {
      cur ??= r._ensure(r.attempts.isEmpty ? 1 : r.attempts.last.index);
      final su = _reSelfUid.firstMatch(line);
      if (su != null) cur.selfUid = int.parse(su.group(1)!);
      final c16 = _reCap16.firstMatch(line);
      if (c16 != null && c16.group(1) == '1') cur.cap16 = true;
      continue;
    }
    if (_reAnchorT.hasMatch(line)) {
      cur ??= r._ensure(r.attempts.isEmpty ? 1 : r.attempts.last.index);
      if (line.contains('SELF Uid=0/0/0/0')) cur.fourZero = true;
      final pf = _reProof.firstMatch(line);
      if (pf != null && pf.group(1) == '1') cur.proof = true;
      final c16 = _reCap16.firstMatch(line);
      if (c16 != null && c16.group(1) == '1') cur.cap16 = true;
      final su = _reSelfUid.firstMatch(line);
      if (su != null) cur.selfUid = int.parse(su.group(1)!);
      continue;
    }
    final reachedM = _reReached.firstMatch(line);
    if (reachedM != null) {
      r._ensure(int.parse(reachedM.group(1)!)).reached = true;
      continue;
    }
    final missedM = _reMissed.firstMatch(line);
    if (missedM != null) {
      final a = r._ensure(int.parse(missedM.group(1)!));
      a.missed = true;
      a.missedEnforce = int.parse(missedM.group(2)!);
      continue;
    }
    final skippedM = _reSkipped.firstMatch(line);
    if (skippedM != null) {
      r._ensure(int.parse(skippedM.group(1)!)).skipped = true;
      continue;
    }
    if (line.contains('STOP_ON_KSU')) {
      r.stoppedOnKsu = true;
      continue;
    }
    if (line.startsWith('SUCCESS')) {
      r.sawSuccessLine = true;
      r.finished = true;
      continue;
    }
    if (line.startsWith('FAIL')) {
      r.sawFailLine = true;
      r.finished = true;
      continue;
    }
    if (line.startsWith('TEND ')) {
      r.finished = true;
      continue;
    }
    final rcM = _reRcLine.firstMatch(line);
    if (rcM != null) {
      r.shellRc = int.parse(rcM.group(1)!);
      r.finished = true;
      continue;
    }
    if (line.startsWith('__RC=')) {
      // 启动命令末尾 `echo __RC=$?`
      r.shellRc = int.tryParse(line.substring(5).trim());
      r.finished = true;
      continue;
    }
  }
}

// ------------------------------------------------------------------ ksu

final _reKsuSlide = RegExp(
    r'^KSU_SLIDE kallsyms_printk=(0x[0-9a-fA-F]+) syms_printk=(0x[0-9a-fA-F]+) slide=(0x[0-9a-fA-F]+)');
final _rePatched =
    RegExp(r'PATCHED=(\d+) MISSING=(\d+) REPAIRED=(\d+) VERMAGIC=(.*)$');
final _reKoPatchRc = RegExp(r'^KO_PATCH_RC=(-?\d+)');
final _reKsuFinit = RegExp(r'^KSU_FINIT ok=(\d+) rc=(-?\d+) errno=(-?\d+)');
final _reKsuMods = RegExp(r'^KSU_MODS=(\d+)');
final _reLateRc = RegExp(r'^KSU_LATE_RC=(-?\d+)');
final _reSuIdRc = RegExp(r'^SU_ID_RC=(-?\d+)');
final _reSuCtxRc = RegExp(r'^SU_CTX_RC=(-?\d+)');
final _reTrackThrone = RegExp(r'^TRACK_THRONE=(\S+)');
final _reKernelsuLive = RegExp(r'^kernelsu \d+ \d+ - Live');
final _reKsuMode = RegExp(r'^KSU_MODE=(\S+) SU_ENABLE=(\d) KSU_STEPS=(.*)$');
final _reKsuInstallRc = RegExp(r'^KSU_INSTALL_RC=(-?\d+)');
final _reKsuFeatureRc = RegExp(r'^KSU_FEATURE_RC=(-?\d+)');
final _reKsuPfdRc = RegExp(r'^KSU_PFD_RC=(-?\d+)');
final _reKsuSvcRc = RegExp(r'^KSU_SVC_RC=(-?\d+)');
final _reKsuBcRc = RegExp(r'^KSU_BC_RC=(-?\d+)');
final _reKsuSepolicyRc = RegExp(r'^KSU_SEPOLICY_RC=(-?\d+)');
final _reKsuResetpropRc = RegExp(r'^KSU_RESETPROP_RC=(-?\d+)');
final _reKsuInitrcRc = RegExp(r'^KSU_INITRC_RC=(-?\d+)');
final _reKsuSuCompatSet0Rc = RegExp(r'^KSU_SUCOMPAT_SET0_RC=(-?\d+)');
final _reSuEnableOff = RegExp(r'^SU_ENABLE=0\s*$');

void _parseKsu(String text, C98260Ksu k) {
  if (text.isEmpty) return;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final slideM = _reKsuSlide.firstMatch(line);
    if (slideM != null) {
      k.kallsymsPrintk = slideM.group(1)!;
      k.symsPrintk = slideM.group(2)!;
      k.slide = slideM.group(3)!;
      continue;
    }
    final patchedM = _rePatched.firstMatch(line);
    if (patchedM != null) {
      k.patched = int.parse(patchedM.group(1)!);
      k.missing = int.parse(patchedM.group(2)!);
      k.repaired = int.parse(patchedM.group(3)!);
      k.vermagic = patchedM.group(4)!.trim();
      continue;
    }
    final throneM = _reTrackThrone.firstMatch(line);
    if (throneM != null) {
      k.trackThrone = throneM.group(1)!;
      continue;
    }
    final kpM = _reKoPatchRc.firstMatch(line);
    if (kpM != null) {
      k.koPatchRc = int.parse(kpM.group(1)!);
      continue;
    }
    final finitM = _reKsuFinit.firstMatch(line);
    if (finitM != null) {
      k.finitOk = finitM.group(1) == '1';
      k.finitRc = int.parse(finitM.group(2)!);
      k.finitErrno = int.parse(finitM.group(3)!);
      continue;
    }
    final modsM = _reKsuMods.firstMatch(line);
    if (modsM != null) {
      k.mods = int.parse(modsM.group(1)!);
      continue;
    }
    final lateM = _reLateRc.firstMatch(line);
    if (lateM != null) {
      k.lateRc = int.parse(lateM.group(1)!);
      continue;
    }
    final modeM = _reKsuMode.firstMatch(line);
    if (modeM != null) {
      k.mode = modeM.group(1)!;
      k.suEnable = int.parse(modeM.group(2)!);
      k.steps = modeM.group(3)!.trim();
      continue;
    }
    final irM = _reKsuInstallRc.firstMatch(line);
    if (irM != null) {
      k.installRc = int.parse(irM.group(1)!);
      continue;
    }
    final frM = _reKsuFeatureRc.firstMatch(line);
    if (frM != null) {
      k.featureRc = int.parse(frM.group(1)!);
      continue;
    }
    final pfM = _reKsuPfdRc.firstMatch(line);
    if (pfM != null) {
      k.pfdRc = int.parse(pfM.group(1)!);
      continue;
    }
    final svM = _reKsuSvcRc.firstMatch(line);
    if (svM != null) {
      k.svcRc = int.parse(svM.group(1)!);
      continue;
    }
    final bcM = _reKsuBcRc.firstMatch(line);
    if (bcM != null) {
      k.bcRc = int.parse(bcM.group(1)!);
      continue;
    }
    final spM = _reKsuSepolicyRc.firstMatch(line);
    if (spM != null) {
      k.sepolicyRcs.add(int.parse(spM.group(1)!));
      continue;
    }
    final rpM = _reKsuResetpropRc.firstMatch(line);
    if (rpM != null) {
      k.resetpropRc = int.parse(rpM.group(1)!);
      continue;
    }
    final inM = _reKsuInitrcRc.firstMatch(line);
    if (inM != null) {
      k.initrcRc = int.parse(inM.group(1)!);
      continue;
    }
    final scM = _reKsuSuCompatSet0Rc.firstMatch(line);
    if (scM != null) {
      k.suCompatSet0Rc = int.parse(scM.group(1)!);
      continue;
    }
    if (_reSuEnableOff.hasMatch(line)) {
      k.suEnableOffLine = true;
      continue;
    }
    if (line.contains('su_compat') && line.contains('set to 0')) {
      k.suCompatDisabled = true;
      continue;
    }
    final suIdM = _reSuIdRc.firstMatch(line);
    if (suIdM != null) {
      k.suIdRc = int.parse(suIdM.group(1)!);
      continue;
    }
    final suCtxM = _reSuCtxRc.firstMatch(line);
    if (suCtxM != null) {
      k.suCtxRc = int.parse(suCtxM.group(1)!);
      continue;
    }
    if (_reKernelsuLive.hasMatch(line)) {
      k.kernelsuLive = true;
      k.kernelsuLine = line;
      continue;
    }
    if (line.startsWith('ERR=')) {
      k.errors.add(line);
      continue;
    }
    if (line.contains('uid=0(root)')) {
      k.suIdLine = line;
      continue;
    }
    if (line == 'u:r:ksu:s0' || line.startsWith('u:r:ksu:s0')) {
      k.suCtx = line;
      continue;
    }
    if (line.contains('context=u:r:ksu:s0')) {
      k.suCtx = 'u:r:ksu:s0';
      continue;
    }
  }
}

// ------------------------------------------------------------------ finit

final _reFintModule =
    RegExp(r'^FINT_MODULE ok=(\d+) rc=(-?\d+) errno=(-?\d+) ko=(\S+) pid=(\d+)');
final _reFintOpenFail = RegExp(r'^FINT_OPENFAIL errno=(-?\d+) ko=(\S+) pid=(\d+)');

void _parseFinit(String text, C98260Finit f) {
  if (text.isEmpty) return;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final modM = _reFintModule.firstMatch(line);
    if (modM != null) {
      f.ok = modM.group(1) == '1';
      f.rc = int.parse(modM.group(2)!);
      f.errno = int.parse(modM.group(3)!);
      f.ko = modM.group(4)!;
      continue;
    }
    final openM = _reFintOpenFail.firstMatch(line);
    if (openM != null) {
      f.openFail = true;
      f.openErrno = int.parse(openM.group(1)!);
      f.ko = openM.group(2)!;
      continue;
    }
  }
}
