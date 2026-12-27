import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/ksu_lkm.dart';
import 'package:rootkit/ksu_version_gate.dart';

/// KernelSU 版本闸（新方向：管理器版本 ↔ LKM 版本一致）的纯 Dart 单测。
///
///   · `checkKsuManagerVersion`：只要求能读到 versionName/versionCode（不写死 3.3.2/32767）；
///   · `checkKsuLkmMatchesManager`：LKM 内嵌 `welcome to KernelSU version <N>` 的 N 必须等于
///     当前管理器 versionCode（ELF64 aarch64 + 不是 HTML）；
///   · `checkKsuKernelInfo`：加载后 `ksud debug info` 的 version 必须等于管理器 versionCode。
///
/// 注：仓库不再内置 LKM 模板（见 docs/07），这里用合成的最小 ELF64 aarch64 字节串做夹具。
void main() {
  late Uint8List lkm332;
  setUpAll(() {
    lkm332 = syntheticLkm(versionCode: 32767);
  });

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

  group('管理器版本读取（不写死某个版本）', () {
    test('任意版本都可读（v3.3.1 / v3.3.2 / 未来版本）', () {
      for (final pair in [
        ['v3.3.1', '32680 minSdk=31'],
        ['v3.3.2', '32767 minSdk=31'],
        ['v3.4.0', '40000'],
        ['3.3.2', '32767'],
      ]) {
        final r = checkKsuManagerVersion(
            versionNameRaw: pair[0], versionCodeRaw: pair[1]);
        expect(r.ok, isTrue, reason: pair.join('/'));
        expect(r.versionName, normalizeKsuVersionName(pair[0]));
        expect(r.versionCode, isNotNull);
      }
      final r = checkKsuManagerVersion(
          versionNameRaw: 'v3.3.2', versionCodeRaw: '32767 minSdk=31 targetSdk=37');
      expect(r.versionName, '3.3.2');
      expect(r.versionCode, 32767);
      expect(r.detail.contains('3.3.2'), isTrue);
      expect(r.detail.contains('32767'), isTrue);
    });

    test('读不到（dumpsys 无输出 / 解析失败）-> 按无法校验阻塞，不静默放行', () {
      for (final pair in [
        ['', ''],
        ['   ', '   '],
        ['abc', '32767'],
        ['v3.3.2', 'abc'],
        ['v3.3.2', ''],
        ['', '32767'],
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

  group('LKM ↔ 管理器 一致性（checkKsuLkmMatchesManager）', () {
    test('合法 ELF64 aarch64 LKM（合成，内嵌 version 32767）对管理器 32767 -> ok', () {
      final r = checkKsuLkmMatchesManager(managerVersionCode: 32767, lkm: lkm332);
      expect(r.ok, isTrue);
      expect(r.versionCode, 32767);
      expect(r.sha256Hex.length, 64);
      expect(r.detail.contains('32767'), isTrue);
    });

    test('管理器 versionCode 不同（3.3.1=32680 / 未来 40000）-> 拒绝并说明实际/期望', () {
      for (final code in [32680, 40000]) {
        final r = checkKsuLkmMatchesManager(
            managerVersionCode: code, lkm: lkm332);
        expect(r.ok, isFalse, reason: '$code');
        expect(r.versionCode, 32767);
        expect(r.detail.contains('version=32767'), isTrue);
        expect(r.detail.contains('$code'), isTrue);
      }
    });

    test('HTML 错误页 / 非 ELF / 非 aarch64 / 空文件 都拒绝', () {
      final html = Uint8List.fromList(
          '<!DOCTYPE html><html><body>rate limited</body></html>'.codeUnits);
      final rHtml =
          checkKsuLkmMatchesManager(managerVersionCode: 32767, lkm: html);
      expect(rHtml.ok, isFalse);
      expect(rHtml.detail.contains('HTML'), isTrue);

      final rEmpty = checkKsuLkmMatchesManager(
          managerVersionCode: 32767, lkm: Uint8List(0));
      expect(rEmpty.ok, isFalse);

      final text = Uint8List.fromList('not an elf file at all'.codeUnits);
      final rText =
          checkKsuLkmMatchesManager(managerVersionCode: 32767, lkm: text);
      expect(rText.ok, isFalse);
      expect(rText.detail.contains('ELF'), isTrue);

      // ELF64 但 e_machine=x86_64(62)
      final fake = Uint8List(128);
      fake[0] = 0x7f;
      fake[1] = 0x45;
      fake[2] = 0x4c;
      fake[3] = 0x46;
      fake[4] = 2;
      fake[5] = 1;
      fake[18] = 62;
      final rMach =
          checkKsuLkmMatchesManager(managerVersionCode: 32767, lkm: fake);
      expect(rMach.ok, isFalse);
      expect(rMach.detail.contains('aarch64'), isTrue);
    });
  });

  group('加载后内核侧核对（ksud debug info）', () {
    const okOut = 'version: 32767\nflags: 0xd\n'
        'uapi_version: 7\nfeatures: 0x7\nlkm: true\n'
        'bundled: false\nlate_load: true\nruntime_mode: lkm\npr_build: false\n';

    test('version 与管理器 versionCode 一致 -> ok（uapi 读到即可）', () {
      final r = checkKsuKernelInfo(okOut, expectedVersion: 32767);
      expect(r.ok, isTrue);
      expect(r.version, 32767);
      expect(r.uapiVersion, 7);
      expect(r.detail.contains('uapi_version=7'), isTrue);
      expect(r.detail.contains('32767'), isTrue);
    });

    test('version 不符（旧 3.3.1=32680 vs 管理器 32767）-> 判失败并说明实际/期望', () {
      const out = 'version: 32680\nuapi_version: 7\n';
      final r = checkKsuKernelInfo(out, expectedVersion: 32767);
      expect(r.ok, isFalse);
      expect(r.detail.contains('version=32680'), isTrue);
      expect(r.detail.contains('期望 version=32767'), isTrue);
    });

    test('expectedUapiVersion 给出时也严格比', () {
      const out = 'version: 32767\nuapi_version: 5\n';
      final r = checkKsuKernelInfo(out, expectedVersion: 32767, expectedUapiVersion: 7);
      expect(r.ok, isFalse);
      expect(r.detail.contains('uapi_version=5'), isTrue);
      expect(r.detail.contains('uapi_version=7'), isTrue);
      // 不给期望 uapi 时只要求读到（uapi 会随 KernelSU 版本变化，不再写死 7）
      final r2 = checkKsuKernelInfo(out, expectedVersion: 32767);
      expect(r2.ok, isTrue);
      expect(r2.uapiVersion, 5);
    });

    test('输出为空/不可解析 -> 无法核对（判失败）', () {
      for (final out in ['', 'could not retrieve kernelsu driver fd', 'version: abc']) {
        final r = checkKsuKernelInfo(out, expectedVersion: 32767);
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

  test('ksuLkmAssetName 与常用内核对应', () {
    expect(
        ksuLkmAssetName(
            unameR: '6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k'),
        'lkm-aarch64-android16-6.12_kernelsu.ko');
  });

  test('validateKsuLkmBytes 边界：文件头识别', () {
    expect(looksLikeHtmlBytes(Uint8List.fromList('  <html>x'.codeUnits)), isTrue);
    expect(looksLikeHtmlBytes(lkm332), isFalse);
    expect(extractKsuWelcomeVersion(lkm332), 32767);
  });
}

/// 合成最小 ELF64 aarch64 + `welcome to KernelSU version <N>`（测试夹具；仓库不再内置真实 LKM）。
Uint8List syntheticLkm({int versionCode = 32767}) {
  final marker = 'welcome to KernelSU version $versionCode';
  final b = Uint8List(128 + marker.length);
  b[0] = 0x7f;
  b[1] = 0x45;
  b[2] = 0x4c;
  b[3] = 0x46;
  b[4] = 2; // ELFCLASS64
  b[5] = 1; // little-endian
  b[18] = 183; // e_machine = AArch64
  final m = marker.codeUnits;
  for (var i = 0; i < m.length; i++) {
    b[128 + i] = m[i];
  }
  return b;
}
