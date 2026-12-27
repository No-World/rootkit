import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/version.dart';

/// KernelSU LKM 模板「跟本机管理器版本走」相关护栏（纯 Dart、离线）。
///
/// 方向（PR #24）：仓库 / APK **不内置**任何 KernelSU 二进制（没有 LKM 模板、没有 ksud、没有
/// libadbroot、没有 syms 表）：App 读管理器 versionName/versionCode → 按管理器 versionName 取
/// `tiann/KernelSU` 的 `v<versionName>` Release 的官方 LKM（或用户本地上传）→ 校验 + 运行期生成
/// syms 表；ksud/libadbroot 从本机管理器 APK 提取。
///
/// 这些串拼错了不会让 build/analyze 报错，只会在真机上退化成「参数没传到内核」
/// （旧 ml2 只取 argv[2] 就是例子：force_feature 被静默丢掉）。
void main() {
  group('不内置 KernelSU 二进制（模板 / ksud / libadbroot / syms 表）', () {
    test('仓库里没有已删除的内置资产文件', () {
      for (final p in const [
        'assets/ksu_template.ko',
        'assets/ksu_template.ko.gz',
        'assets/98260/syms_61258.txt',
        'assets/98260/ksud_kernelsu.manager.gz',
        'assets/98260/libadbroot.so.gz',
      ]) {
        expect(File(p).existsSync(), isFalse, reason: p);
      }
    });

    test('pubspec.yaml 不再声明这些资产', () {
      final pub = File('pubspec.yaml').readAsStringSync();
      for (final p in const [
        'assets/ksu_template.ko.gz',
        'assets/98260/syms_61258.txt',
        'assets/98260/ksud_kernelsu.manager.gz',
        'assets/98260/libadbroot.so.gz',
      ]) {
        expect(pub.contains('- $p'), isFalse, reason: p);
      }
    });

    test('代码里没有内置兜底模板的常量 / 路径 / 方法', () {
      final version = File('lib/version.dart').readAsStringSync();
      expect(version.contains('kKsuBundledTemplate'), isFalse);
      final chain = File('lib/chain.dart').readAsStringSync();
      expect(chain.contains('kKsuBundledTemplate'), isFalse);
      expect(chain.contains('useBundledKsuTemplate'), isFalse);
      expect(chain.contains('ksuBundledTemplateSelectable'), isFalse);
      expect(chain.contains('assets/ksu_template.ko'), isFalse);
      final dialog =
          File('lib/ui/dialogs/ksu_lkm_dialog.dart').readAsStringSync();
      expect(dialog.contains('使用内置'), isFalse);
      expect(dialog.contains('useBundled'), isFalse);
      expect(dialog.contains('kKsuBundledTemplate'), isFalse);
      final lkm = File('lib/ksu_lkm.dart').readAsStringSync();
      expect(lkm.contains('bundled('), isFalse);
      expect(lkm.contains('内置兜底'), isFalse);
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

    test('64560 部署用运行期模板（@runtime 哨兵），不读内置 .gz 资产', () {
      final s = File('lib/chain.dart').readAsStringSync();
      expect(s.contains("'@runtime/ksu_template.ko': 'ksu_template.ko'"), isTrue);
      expect(s.contains("rootBundle.load('assets/ksu_template.ko.gz')"), isFalse);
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
      // 脚本不再拷贝/打包内置 KSU 模板
      expect(sh.contains('ksu_template.ko'), isFalse);
    });
  });
}
