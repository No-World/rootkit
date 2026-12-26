import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/ksu_version_gate.dart';
import 'package:rootkit/version.dart';

/// KernelSU 版本校验的纯 Dart 单测（管理器 versionName/versionCode 相等/不等/解析失败；
/// 加载后内核侧 `ksud debug info` 的 version/uapi_version 核对）。
void main() {
  group('解析 versionName（Honor 的 v 前缀坑）', () {
    test('v 前缀 / V 前缀 / 后缀都规范化成 x.y.z', () {
      expect(normalizeKsuVersionName('v3.3.2'), '3.3.2');
      expect(normalizeKsuVersionName('3.3.2'), '3.3.2');
      expect(normalizeKsuVersionName(' V3.3.1 '), '3.3.1');
      expect(normalizeKsuVersionName('v3.3.2-12'), '3.3.2');
      expect(normalizeKsuVersionName('v3.3.2 (32767)'), '3.3.2');
    });

    test('空串 / 乱码 -> 空串（无法校验）', () {
      expect(normalizeKsuVersionName(''), '');
      expect(normalizeKsuVersionName('   '), '');
      expect(normalizeKsuVersionName('abc'), '');
    });
  });

  group('解析 versionCode', () {
    test('裸数字 / 带后缀 / 带 versionCode= 前缀', () {
      expect(parseKsuVersionCode('32767'), 32767);
      expect(parseKsuVersionCode('32767 minSdk=31 targetSdk=37'), 32767);
      expect(parseKsuVersionCode('versionCode=32767 minSdk=31'), 32767);
      expect(parseKsuVersionCode(' 32680 '), 32680);
    });

    test('空 / 非数字 / 版本名 -> null', () {
      expect(parseKsuVersionCode(''), isNull);
      expect(parseKsuVersionCode('abc'), isNull);
      expect(parseKsuVersionCode('v3.3.2'), isNull);
    });
  });

  group('管理器版本校验（严格匹配 3.3.2 / 32767）', () {
    test('相等 -> ok', () {
      final r = checkKsuManagerVersion(
          versionNameRaw: 'v3.3.2', versionCodeRaw: '32767 minSdk=31 targetSdk=37');
      expect(r.ok, isTrue);
      expect(r.versionName, '3.3.2');
      expect(r.versionCode, 32767);
      expect(r.detail.contains('3.3.2'), isTrue);
    });

    test('versionName 不等（v3.3.1 / v3.3.3）-> 阻塞', () {
      for (final v in ['v3.3.1', 'v3.3.3', '3.4.0']) {
        final r = checkKsuManagerVersion(
            versionNameRaw: v, versionCodeRaw: '32767');
        expect(r.ok, isFalse, reason: v);
        expect(r.detail.contains('只支持'), isTrue);
        expect(r.detail.contains('v3.3.2'), isTrue);
      }
    });

    test('versionCode 不等（旧 32680 / 新 32768）-> 阻塞（即使 versionName 写 3.3.2）', () {
      for (final c in ['32680', '32768']) {
        final r = checkKsuManagerVersion(
            versionNameRaw: 'v3.3.2', versionCodeRaw: c);
        expect(r.ok, isFalse, reason: c);
        expect(r.detail.contains('versionCode $c'), isTrue);
      }
    });

    test('读不到（dumpsys 无输出 / 解析失败）-> 按无法校验阻塞，不静默放行', () {
      for (final pair in [
        ['', ''],
        ['   ', '   '],
        ['abc', '32767'],
        ['v3.3.2', 'abc'],
        ['v3.3.2', ''],
      ]) {
        final r = checkKsuManagerVersion(
            versionNameRaw: pair[0], versionCodeRaw: pair[1]);
        expect(r.ok, isFalse, reason: pair.join('/'));
        expect(r.detail.contains('无法校验'), isTrue, reason: pair.join('/'));
      }
    });

    test('label 显示', () {
      expect(
          checkKsuManagerVersion(versionNameRaw: 'v3.3.2', versionCodeRaw: '32767')
              .label,
          'v3.3.2（32767）');
      expect(
          checkKsuManagerVersion(versionNameRaw: '', versionCodeRaw: '').label,
          '未知版本');
    });
  });

  group('加载后内核侧核对（ksud debug info）', () {
    const okOut = 'version: 32767\nflags: 0xd\n'
        'uapi_version: 7\nfeatures: 0x7\nlkm: true\n'
        'bundled: false\nlate_load: true\nruntime_mode: lkm\npr_build: false\n';

    test('version=32767 / uapi=7 -> ok', () {
      final r = checkKsuKernelInfo(okOut);
      expect(r.ok, isTrue);
      expect(r.version, 32767);
      expect(r.uapiVersion, 7);
      expect(r.detail.contains('uapi_version=7'), isTrue);
    });

    test('version 不符（旧 3.3.1=32680）-> 判失败并说明期望值', () {
      const out = 'version: 32680\nuapi_version: 7\n';
      final r = checkKsuKernelInfo(out);
      expect(r.ok, isFalse);
      expect(r.detail.contains('version=32680'), isTrue);
      expect(r.detail.contains('期望 version=32767'), isTrue);
    });

    test('uapi_version 不符（旧 5）-> 判失败并说明期望 7', () {
      const out = 'version: 32767\nuapi_version: 5\n';
      final r = checkKsuKernelInfo(out);
      expect(r.ok, isFalse);
      expect(r.detail.contains('uapi_version=5'), isTrue);
      expect(r.detail.contains('uapi_version=$kKsuUapiVersion'), isTrue);
    });

    test('输出为空/不可解析 -> 无法核对（判失败）', () {
      for (final out in ['', 'could not retrieve kernelsu driver fd', 'version: abc']) {
        final r = checkKsuKernelInfo(out);
        expect(r.ok, isFalse, reason: out);
        expect(r.detail.contains('无法核对'), isTrue, reason: out);
      }
    });

    test('parseKsudDebugInt 单独解析', () {
      expect(parseKsudDebugInt(okOut, 'version'), 32767);
      expect(parseKsudDebugInt(okOut, 'uapi_version'), 7);
      expect(parseKsudDebugInt(okOut, 'nope'), isNull);
    });
  });
}
