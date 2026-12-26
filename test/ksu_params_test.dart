import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/ksu_lkm.dart';
import 'package:rootkit/version.dart';

/// KernelSU LKM 模板「跟本机管理器版本走」相关常量与兜底资产护栏（纯 Dart、离线）。
///
/// 新方向（PR #24）：运行期不再写死 KernelSU 版本 —— App 读管理器 versionName/versionCode →
/// 按管理器 versionName 取 `tiann/KernelSU` 的 `v<versionName>` Release 的官方 LKM
/// （`lkm-aarch64-android16-6.12_kernelsu.ko`）→ 校验 + 生成 syms 表。
/// APK 里的 `assets/ksu_template.ko(.gz)` 只作为「内置兜底（仅管理器 = v3.3.2 时可选）」与测试种子。
///
/// 这些串拼错了不会让 build/analyze 报错，只会在真机上退化成「参数没传到内核」
/// （旧 ml2 只取 argv[2] 就是例子：force_feature 被静默丢掉）。
void main() {
  group('内置兜底常量（只用于断网兜底；不是运行期硬编码的版本闸）', () {
    test('内置模板对应 v3.3.2 / 32767，sha256 与资产一致', () {
      expect(kKsuBundledTemplateVersion, '3.3.2');
      expect(kKsuBundledTemplateVersionCode, 32767);
      final raw = File('assets/ksu_template.ko').readAsBytesSync();
      expect(sha256HexOf(raw), kKsuBundledTemplateSha256);
    });
  });

  group('finit_module uargs（kKsuLoadUargs）', () {
    test('allow_shell=1 + 强制关闭 shell_su_adb_only', () {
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

  group('assets/ksu_template.ko（内置兜底 = 官方 v3.3.2 LKM）', () {
    test('大小 472256B、含 version 32767 / vermagic 6.12.76-4k', () {
      final f = File('assets/ksu_template.ko');
      expect(f.lengthSync(), 472256);
      final s = latin1.decode(f.readAsBytesSync(), allowInvalid: true);
      expect(s.contains('welcome to KernelSU version 32767'), isTrue);
      expect(s.contains('vermagic=6.12.76-4k'), isTrue);
    });

    test('gz 解压后与 .ko 一致（472256B）', () {
      final raw =
          gzip.decode(File('assets/ksu_template.ko.gz').readAsBytesSync());
      expect(raw.length, 472256);
      expect(raw, File('assets/ksu_template.ko').readAsBytesSync());
    });
  });

  group('assets/98260 兜底资产（v3.3.2，仅提取失败时兜底）', () {
    test('ksud_kernelsu.manager 是 3.3.2 / 32767 / uapi 7 的构建', () {
      final s = latin1.decode(
          gzip.decode(File('assets/98260/ksud_kernelsu.manager.gz')
              .readAsBytesSync()),
          allowInvalid: true);
      expect(s.contains('32767'), isTrue);
      expect(s.contains('3.3.2'), isTrue);
      expect(s.contains('uapi: 7'), isTrue);
    });

    test('libadbroot.so 是 v3.3.2 APK 的构建（9632B）', () {
      final raw =
          gzip.decode(File('assets/98260/libadbroot.so.gz').readAsBytesSync());
      expect(raw.length, 9632);
    });

    test('syms_61258.txt 兜底种子（= 3.3.2 模板 245 行；运行期按模板自动生成）', () {
      final lines = File('assets/98260/syms_61258.txt')
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(lines.length, 245);
      final names = lines.map((l) => l.split(' ').first).toList();
      expect(names.toSet().length, names.length); // 无重复
      final set = names.toSet();
      expect(set.contains('_printk'), isTrue); // rk98260 用它算 slide
      for (final n in [
        'strndup_user',
        'bsearch',
        'audit_log_start',
        '__arm64_sys_unshare',
        'bpf_get_btf_vmlinux',
      ]) {
        expect(set.contains(n), isTrue, reason: '缺 3.3.2 新增 UND: $n');
      }
    });
  });

  group('assets/ml2.gz 与 modload.c 同步', () {
    test('ml2 是支持多参数拼 uargs 的新构建（usage 含 [param=value ...]）', () {
      final s = latin1.decode(gzip.decode(File('assets/ml2.gz').readAsBytesSync()),
          allowInvalid: true);
      expect(s.contains('usage: modload file.ko [param=value ...]'), isTrue,
          reason: 'assets/ml2.gz 还是旧构建（只取 argv[2]）：重跑 scripts/prepare_assets.sh');
      expect(s.contains('(uargs=%s)'), isTrue);
    });

    test('prepare_assets.sh 的 ml2 来源是仓库内 tools/modload.c', () {
      final sh = File('scripts/prepare_assets.sh').readAsStringSync();
      expect(sh.contains('third_party/kernelsu/tools/modload.c'), isTrue);
      expect(sh.contains('\$LAB/modload.c'), isFalse);
    });
  });
}
