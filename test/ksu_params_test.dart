import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/version.dart';

/// KernelSU v3.3.1（32680）装载参数与 ml2 uargs 护栏（纯 Dart、离线）。
///
/// 这些串拼错了不会让 build/analyze 报错，只会在真机上退化成「参数没传到内核」
/// （旧 ml2 只取 argv[2] 就是例子：force_feature 被静默丢掉）。
void main() {
  group('KSU 版本常量', () {
    test('模板对应 KernelSU v3.3.1 / versionCode 32680', () {
      expect(kKsuManagerVersion, '3.3.1');
      expect(kKsuManagerVersionCode, 32680);
    });
  });

  group('finit_module uargs（kKsuLoadUargs）', () {
    test('allow_shell=1 + 强制关闭 3.3.1 的 shell_su_adb_only', () {
      expect(kKsuForceFeatures, 'shell_su_adb_only:0');
      expect(kKsuLoadUargs, 'allow_shell=1 force_feature=$kKsuForceFeatures');
      expect(kKsuLoadUargs.split(' '),
          ['allow_shell=1', 'force_feature=shell_su_adb_only:0']);
    });

    test('不加 adb_root（与 ⑥⑦⑧ 无关，且会把管理器开关锁成 forced）', () {
      expect(kKsuLoadUargs.contains('adb_root'), isFalse);
      expect(kKsuForceFeatures.contains('adb_root'), isFalse);
    });

    test('整串单行、无引号、每个 token 都是 key=value（可直接当 ml2 的单个 argv）', () {
      expect(kKsuLoadUargs.contains('\n'), isFalse);
      expect(kKsuLoadUargs.contains('"'), isFalse);
      expect(kKsuLoadUargs.contains("'"), isFalse);
      for (final t in kKsuLoadUargs.split(' ')) {
        expect(RegExp(r'^[a-z_]+=.+$').hasMatch(t), isTrue, reason: t);
      }
    });

    test('chain.dart 回退路径把 kKsuLoadUargs 整体加引号传给 ml2', () {
      final s = File('lib/chain.dart').readAsStringSync();
      expect(s.contains('./ml2 ksu_run.ko "\$kKsuLoadUargs"'), isTrue);
      // 旧写法（不带 force_feature）不应再出现
      expect(s.contains('./ml2 ksu_run.ko allow_shell=1;'), isFalse);
    });
  });

  group('assets/ml2.gz 与 modload.c 同步', () {
    test('ml2 是支持多参数拼 uargs 的新构建（usage 含 [param=value ...]）', () {
      final s = latin1.decode(
          gzip.decode(File('assets/ml2.gz').readAsBytesSync()),
          allowInvalid: true);
      expect(s.contains('usage: modload file.ko [param=value ...]'), isTrue,
          reason:
              'assets/ml2.gz 还是旧构建（只取 argv[2]）：重跑 scripts/prepare_assets.sh');
      expect(s.contains('(uargs=%s)'), isTrue);
    });

    test('prepare_assets.sh 的 ml2 来源是仓库内 tools/modload.c', () {
      final sh = File('scripts/prepare_assets.sh').readAsStringSync();
      expect(sh.contains('third_party/kernelsu/tools/modload.c'), isTrue);
      expect(sh.contains('\$LAB/modload.c'), isFalse);
    });
  });
}
