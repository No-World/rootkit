import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/chain98260_env.dart';
import 'package:rootkit/version.dart' show kKsuForceFeatures;

/// CVE-2026-98260 路线（ONE_SHOT）的设备侧 env / 命令 / 资产清单测试（纯字符串逻辑，离线）。
///
/// 为什么值得单测：这些都是 `env KEY=VALUE` 串，写错一个键或粘在一起**不会**让
/// `flutter build` / `dart analyze` 报错，只会在真机上退化成「mrc34 的 getenv 读不到 →
/// 静默用默认值」。典型：`PURITY_MIN` 没下发 ⇒ cabB.sh 的看门狗循环照跑 ⇒ 外来分配抢页
/// ⇒ cap16=0（§176）。本文件把 §176 验证过的那套参数钉死。
void main() {
  const tag = 'p1225_010203';

  /// env 串 → token 列表（这些值是单个 token，不含空格）
  List<String> toks(String env) =>
      env.split(' ').where((t) => t.isNotEmpty).toList();

  Map<String, String> kvOf(String env) {
    final m = <String, String>{};
    for (final t in toks(env)) {
      final i = t.indexOf('=');
      m[t.substring(0, i)] = t.substring(i + 1);
    }
    return m;
  }

  group('env 串骨架', () {
    test('没有空 token、没有重复键、每个 token 都是 KEY=VALUE', () {
      final env = chain98260Env(tag: tag);
      final ts = toks(env);
      expect(env.split(' ').where((t) => t.isEmpty), isEmpty);
      final keys = <String>[];
      for (final t in ts) {
        expect(t.contains('='), isTrue, reason: t);
        final k = t.substring(0, t.indexOf('='));
        expect(RegExp(r'^[A-Z][A-Z0-9_]*$').hasMatch(k), isTrue, reason: t);
        keys.add(k);
      }
      // 重复键不会报错，只会让 getenv 取到哪一个是运气 —— 属于隐性 bug
      expect(keys.toSet().length, keys.length);
      // 值里不能有空白（否则 env 会把它拆成两个 token）
      for (final t in ts) {
        expect(t.substring(t.indexOf('=') + 1).contains(RegExp(r'\s')), isFalse,
            reason: t);
      }
      expect(env.contains('\n'), isFalse);
    });

    test('TAG 原样进 env', () {
      expect(kvOf(chain98260Env(tag: tag))['TAG'], tag);
    });
  });

  group('§176 验证过的 ONE_SHOT 参数（P373–P379 5/5 全链）', () {
    final kv = kvOf(chain98260Env(tag: tag));

    test('运行参数与 §176 §6 的「真机验证清单」一致', () {
      expect(kv['ONE_SHOT'], '1');
      expect(kv['CHAIN_CAP'], '0'); // BASE 里是 1，必须被覆盖成 0（ONE_SHOT 不需要 cap stage）
      expect(kv['ATTEMPTS'], '30'); // BASE 里是 2，必须被覆盖成 30
      expect(kv['MR_TIMEOUT'], '1800'); // cabB 默认 150s 太短
      expect(kv['STOP_ON_KSU'], '1'); // 成功后不再打下一发
      expect(kv['TRIPLE_COUNT'], '1'); // 打 [triple] 候选 slab 数
      expect(kv['HALF_FALLBACK_AH'], '1');
      expect(kv['SLAB_MIN_MINE'], '28');
      expect(kv['FINIT_KO'], '/data/local/tmp/rk/module.ko');
    });

    test('PURITY_MIN=0（关看门狗）—— §176 的主因修复', () {
      // cabB_lf2.sh: PMIN=${PURITY_MIN:-32}；PMIN=0 时整段 while kill -0 循环被跳过，
      // 运行期零 fork（否则每 0.3s fork 3–4 个 sh/grep/sed/tail 抢走目标页）
      expect(kv['PURITY_MIN'], '0');
    });

    test('§178：不下发 HOLD_MAX_S（否则有 pending 僵尸时 20s 后 _exit(0) 交 init 收尸 → panic）', () {
      // §178：HOLD_MAX_S=20 会让 rk98260 的「有 pending 僵尸 ⇒ 常驻 park」分支 20s 后自杀
      // ⇒ 僵尸 reparent 给 init ⇒ init wait4 收尸 ⇒ timerqueue_del 踩 stale node ⇒ panic 重启。
      // 必须整键不下发（rk98260 默认 0 = 不超时退出）。
      expect(kv.containsKey('HOLD_MAX_S'), isFalse);
      expect(chain98260Env(tag: tag).contains('HOLD_MAX_S'), isFalse);
      expect(chain98260LaunchCmd(tag: tag).contains('HOLD_MAX_S'), isFalse);
    });

    test('BASE（s174_chain_wsl.sh）里的关键键都在', () {
      const base = {
        'PLANT_BOTH_CRED': '0',
        'TILE_FILL_ALL': '0',
        'SELF_ANCHOR_PROBE': '1',
        'ANCHOR_FIRST': '1',
        'FAST_REARM_ON_FREE': '1',
        'POSTREAP_STOP_SPRAY': '1',
        'NO_ORDER0_HALF': '1',
        'PC98260_POST_CHURN_WAIT_MS': '20000',
        'LEAK_TASK_OFFICIAL': '1',
        'LEAK_TASK_HELPER': '1',
        'HELPER_SELF_HOLD': '1',
        'SELF_FORK_ANCHOR': '1',
        'TASK_PICK': 'self_fork',
        'TASK_PICK_BY_TS_FIRST': '1',
        'SELF_HOLD_MON': '1',
        'MULTI_CRED_AT': '0x1e58',
        'TXQ_SELF': '0',
        'REALCRED_ZERO': '1',
        'RAW_STREAM_DUMP': '1',
        'READBACK_DUMP': '1',
      };
      for (final e in base.entries) {
        expect(kv[e.key], e.value, reason: e.key);
      }
    });
  });

  group('Chain98260Params', () {
    test('verified = 30 发 / 1800s / SLAB_MIN_MINE=28 / module.ko', () {
      const p = Chain98260Params.verified;
      expect(p.attempts, 30);
      expect(p.mrTimeoutSec, 1800);
      expect(p.slabMinMine, 28);
      expect(p.finitKo, '/data/local/tmp/rk/module.ko');
    });

    test('参数可覆盖', () {
      const p = Chain98260Params(
          attempts: 5, mrTimeoutSec: 300, finitKo: '/data/local/tmp/rk/x.ko');
      final kv = kvOf(chain98260Env(tag: tag, p: p));
      expect(kv['ATTEMPTS'], '5');
      expect(kv['MR_TIMEOUT'], '300');
      expect(kv['FINIT_KO'], '/data/local/tmp/rk/x.ko');
      // 其它键保持不变
      expect(kv['ONE_SHOT'], '1');
      expect(kv['PURITY_MIN'], '0');
    });
  });

  group('启动命令', () {
    final cmd = chain98260LaunchCmd(tag: tag);

    test('在 /data/local/tmp/rk 下跑，加载 env 后 sh rk98260_run.sh', () {
      expect(cmd, startsWith('cd /data/local/tmp/rk && '));
      expect(cmd.contains('env TAG=$tag '), isTrue);
      expect(cmd.contains(' sh rk98260_run.sh;'), isTrue);
      expect(cmd.contains('ONE_SHOT=1'), isTrue);
      expect(cmd.contains('FINIT_KO=/data/local/tmp/rk/module.ko'), isTrue);
      expect(cmd.endsWith(r'echo __RC=$?'), isTrue);
    });

    test('开跑前清掉旧日志/旧产物（ksu_load.log 与 finit.log 是 O_APPEND 打开的！）', () {
      // 不清的话：上次的 KSU_FINIT ok=1 / SU_ID_RC=0 会被混进本次解析 ⇒ 假成功
      expect(cmd.contains('rm -f '), isTrue);
      expect(cmd.contains('/data/local/tmp/rk/rk98260_$tag.done'), isTrue);
      expect(cmd.contains('/data/local/tmp/rk/rk98260_$tag.log'), isTrue);
      expect(cmd.contains('/data/local/tmp/rk/ksu_load.log'), isTrue);
      expect(cmd.contains('/data/local/tmp/rk/finit.log'), isTrue);
      expect(cmd.contains('/data/local/tmp/rk/ksu_ready.ko'), isTrue);
    });

    test('单行命令（Shizuku shell 一次只跑一条）', () {
      expect(cmd.contains('\n'), isFalse);
    });
  });

  group('TAG', () {
    test('格式 pMMDD_HHMMSS，shell 安全（只有字母数字下划线）', () {
      final t = new98260Tag(DateTime(2026, 12, 25, 1, 2, 3));
      expect(t, 'p1225_010203');
      expect(RegExp(r'^[A-Za-z0-9_]+$').hasMatch(t), isTrue);
    });
  });

  group('资产清单（9 件，§177 全在 /data/local/tmp/rk/）', () {
    test('设备路径不重复、涵盖 rk98260/rk98260_run.sh/kopatch/tiny/module.ko/ksu 件/libadbroot', () {
      final paths = k98260Assets.map((a) => a.path).toSet();
      expect(k98260Assets.length, 9);
      expect(paths.length, k98260Assets.length);
      expect(paths, {
        '/data/local/tmp/rk/rk98260',
        '/data/local/tmp/rk/rk98260_run.sh',
        '/data/local/tmp/rk/rk98260_kopatch',
        '/data/local/tmp/rk/tiny',
        '/data/local/tmp/rk/module.ko',
        '/data/local/tmp/rk/ksu-template.ko',
        '/data/local/tmp/rk/syms_61258.txt',
        '/data/local/tmp/rk/ksud_kernelsu.manager',
        '/data/local/tmp/rk/libadbroot.so',
      });
    });

    test('大件 gzip，文本/小件明文；只有 module.ko 做名字唯一化', () {
      Map<String, C98260Asset> byPath = {
        for (final a in k98260Assets) a.path: a
      };
      expect(byPath['/data/local/tmp/rk/rk98260']!.gz, isTrue);
      expect(byPath['/data/local/tmp/rk/rk98260_run.sh']!.gz, isFalse);
      expect(byPath['/data/local/tmp/rk/rk98260_kopatch']!.gz, isTrue);
      expect(byPath['/data/local/tmp/rk/tiny']!.gz, isFalse);
      expect(byPath['/data/local/tmp/rk/module.ko']!.gz, isFalse);
      expect(byPath['/data/local/tmp/rk/module.ko']!.uniqueModuleName, isTrue);
      expect(byPath['/data/local/tmp/rk/ksu-template.ko']!.gz, isFalse);
      expect(byPath['/data/local/tmp/rk/syms_61258.txt']!.gz, isFalse);
      expect(byPath['/data/local/tmp/rk/ksud_kernelsu.manager']!.gz, isFalse);
      expect(byPath['/data/local/tmp/rk/libadbroot.so']!.gz, isFalse);
      // 只有 module.ko 需要唯一化（pwn4 → pwnX，同一 boot 允许多次加载）
      expect(k98260Assets.where((a) => a.uniqueModuleName).length, 1);
    });

    test('内容来源：KSU 件动态/管理器 APK 提取；其余内置', () {
      Map<String, C98260Asset> byPath = {
        for (final a in k98260Assets) a.path: a
      };
      // 模板/syms 是运行期生成（下载/缓存/上传 + 离线表生成 syms）
      expect(byPath['/data/local/tmp/rk/ksu-template.ko']!.source,
          C98260AssetSource.template);
      expect(byPath['/data/local/tmp/rk/syms_61258.txt']!.source,
          C98260AssetSource.syms);
      // ksud/libadbroot 从本机管理器 APK 现提取（不内置 3.3.2 资产）
      expect(byPath['/data/local/tmp/rk/ksud_kernelsu.manager']!.source,
          C98260AssetSource.managerApk);
      expect(byPath['/data/local/tmp/rk/libadbroot.so']!.source,
          C98260AssetSource.managerApk);
      // 其余内置资产
      for (final p in [
        '/data/local/tmp/rk/rk98260',
        '/data/local/tmp/rk/rk98260_run.sh',
        '/data/local/tmp/rk/rk98260_kopatch',
        '/data/local/tmp/rk/tiny',
        '/data/local/tmp/rk/module.ko',
      ]) {
        expect(byPath[p]!.source, C98260AssetSource.bundled, reason: p);
      }
    });

    test('运行期来源的 asset 字段为空（LKM / syms / ksud / libadbroot 不内置）', () {
      Map<String, C98260Asset> byPath = {
        for (final a in k98260Assets) a.path: a
      };
      for (final p in [
        '/data/local/tmp/rk/ksu-template.ko',
        '/data/local/tmp/rk/syms_61258.txt',
        '/data/local/tmp/rk/ksud_kernelsu.manager',
        '/data/local/tmp/rk/libadbroot.so',
      ]) {
        final a = byPath[p]!;
        expect(a.asset, isEmpty, reason: p);
        expect(a.source, isNot(C98260AssetSource.bundled), reason: p);
      }
    });
  });

  group('KSU 两枚开关（§177 env 定稿：KSU_ENABLE / SU_ENABLE）', () {
    test('默认：加载 KernelSU=开、启用 su=开 → 两个键都不下发', () {
      final kv = kvOf(chain98260Env(tag: tag));
      expect(Chain98260Params.verified.ksuEnabled, isTrue);
      expect(Chain98260Params.verified.suEnabled, isTrue);
      expect(kv.containsKey(k98260EnvKsuEnable), isFalse);
      expect(kv.containsKey(k98260EnvSuEnable), isFalse);
    });

    test('关掉「加载 KernelSU」→ 下发 KSU_ENABLE=0', () {
      final kv = kvOf(
          chain98260Env(tag: tag, p: const Chain98260Params(ksuEnabled: false)));
      expect(kv[k98260EnvKsuEnable], '0');
      expect(kv.containsKey(k98260EnvSuEnable), isFalse);
    });

    test('关掉「启用 su」→ 下发 SU_ENABLE=0', () {
      final kv = kvOf(
          chain98260Env(tag: tag, p: const Chain98260Params(suEnabled: false)));
      expect(kv[k98260EnvSuEnable], '0');
      expect(kv.containsKey(k98260EnvKsuEnable), isFalse);
    });

    test('KSU_FORCE_FEATURES 固定下发 shell_su_adb_only:0（与 64560 路线同源）', () {
      final kv = kvOf(chain98260Env(tag: tag));
      expect(k98260EnvKsuForceFeatures, 'KSU_FORCE_FEATURES');
      expect(kKsuForceFeatures, 'shell_su_adb_only:0');
      expect(kv[k98260EnvKsuForceFeatures], kKsuForceFeatures);
      expect(
          chain98260LaunchCmd(tag: tag)
              .contains('KSU_FORCE_FEATURES=shell_su_adb_only:0'),
          isTrue);
    });

    test('启动命令也带上（只在开关非默认时）', () {
      final def = chain98260LaunchCmd(tag: tag);
      expect(def.contains(k98260EnvKsuEnable), isFalse);
      expect(def.contains(k98260EnvSuEnable), isFalse);
      expect(
          chain98260LaunchCmd(
                  tag: tag, p: const Chain98260Params(ksuEnabled: false))
              .contains('KSU_ENABLE=0'),
          isTrue);
      expect(
          chain98260LaunchCmd(
                  tag: tag, p: const Chain98260Params(suEnabled: false))
              .contains('SU_ENABLE=0'),
          isTrue);
    });
  });

  group('日志路径', () {
    test('rk98260_<TAG>.log / _h.log / .done（§177 改名）', () {
      expect(chain98260CabLog('X1'), '/data/local/tmp/rk/rk98260_X1.log');
      expect(chain98260HelperLog('X1'), '/data/local/tmp/rk/rk98260_X1_h.log');
      expect(chain98260Done('X1'), '/data/local/tmp/rk/rk98260_X1.done');
    });
  });

  group('资产真存在（防漏打包 / 防改路径后没同步 pubspec）', () {
    test('k98260Assets 里的内置 asset 文件都在仓库里、且 pubspec.yaml 已声明', () {
      final pub = File('pubspec.yaml').readAsStringSync();
      final bundled = k98260Assets.where((a) => a.asset.isNotEmpty).toList();
      expect(bundled.length, 5); // rk98260 / runner / kopatch / tiny / module.ko
      for (final a in bundled) {
        expect(File(a.asset).existsSync(), isTrue, reason: a.asset);
        expect(pub.contains('- ${a.asset}'), isTrue,
            reason: '${a.asset} 未写进 pubspec.yaml 的 flutter.assets');
      }
    });

    test('第三方许可声明也在仓库里且在 APK 里', () {
      final pub = File('pubspec.yaml').readAsStringSync();
      for (final p in const [
        'assets/third_party/kernelsu/COPYING',
        'assets/third_party/kernelsu/NOTICE',
      ]) {
        expect(File(p).existsSync(), isTrue, reason: p);
        expect(pub.contains('- $p'), isTrue, reason: p);
      }
    });

    test('§178：assets/98260/rk98260.gz 是修后的新二进制（不是 v1.1.0 的旧件）', () {
      // §178（2026-12-26）：新二进制未 strip 1,083,752 B（md5 09d5ba57…；旧 1,083,600 B / 5d045302…）。
      // 2026-12-27 载荷 strip：同一源码 + 同参数只加 `-s`（.text 逐字节不变）⇒ 936,576 B，
      // md5 fcd4feebec4f71b20e80cb27761b4a0a。
      // 用「解压长度 + 新日志字符串」钉死，防止打包时忘了换资产（旧二进制在有 pending 僵尸时
      // 成功收尸会误清标记 → 主进程退出 → init 收尸 → panic 重启）。
      final raw = File('assets/98260/rk98260.gz').readAsBytesSync();
      final bin = gzip.decode(raw);
      expect(bin.length, 936576);
      expect(bin.sublist(0, 4), [0x7f, 0x45, 0x4c, 0x46]); // ELF
      final txt = utf8.decode(bin, allowMalformed: true);
      // 新二进制才有的 §178 行（HOLD_MAX_S 被忽略 / pending 台账 park）
      expect(txt.contains('§178：HOLD_MAX_S'), isTrue);
      expect(txt.contains('未收尸僵尸'), isTrue);
    });

    test('大件不是空壳（§177 新文件；rk98260_run.sh 含 PURITY_MIN 看门狗开关）', () {
      expect(File('assets/98260/rk98260.gz').lengthSync(), greaterThan(400 * 1024));
      expect(File('assets/98260/rk98260_kopatch.gz').lengthSync(),
          greaterThan(200 * 1024));
      // rk98260_run.sh 的关键行：PMIN=0 时跳过看门狗循环（§176 主因修复）
      expect(File('assets/98260/rk98260_run.sh').readAsStringSync(),
          contains('PURITY_MIN'));
      expect(File('assets/98260/rk98260_run.sh').readAsStringSync(),
          contains('CAB_WATCHDOG'));
    });
  });
}
