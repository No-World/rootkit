import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/ksu_lkm.dart';

/// KernelSU LKM 动态解析（跟管理器版本走）的纯逻辑/存储/HTTP 单测（离线，本地 loopback 服务器）。
///
/// 注：仓库不再内置 LKM 模板（见 docs/07），这里用合成的最小 ELF64 aarch64 字节串做夹具。
void main() {
  late Uint8List lkm332;
  setUpAll(() {
    lkm332 = syntheticLkm(versionCode: 32767);
  });

  group('LKM 资产名（uname -r + arch + android → GitHub Release asset）', () {
    test('Honor 6.12.58-android16 → lkm-aarch64-android16-6.12_kernelsu.ko', () {
      expect(
          ksuLkmAssetName(
              unameR: '6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k'),
          'lkm-aarch64-android16-6.12_kernelsu.ko');
    });

    test('uname 里没有 androidNN 时退回 ro.build.version.release', () {
      expect(
          ksuLkmAssetName(unameR: '6.12.58-4k', androidRelease: '16'),
          'lkm-aarch64-android16-6.12_kernelsu.ko');
      expect(
          ksuLkmAssetName(unameR: '6.12.58-4k', androidRelease: '16.0'),
          'lkm-aarch64-android16-6.12_kernelsu.ko');
    });

    test('arm64 / arm64-v8a 归一化成 aarch64；未知 arch 保持原样', () {
      expect(
          ksuLkmAssetName(
              unameR: '6.12.58-android16-g1', arch: 'arm64'),
          'lkm-aarch64-android16-6.12_kernelsu.ko');
      expect(
          ksuLkmAssetName(
              unameR: '6.12.58-android16-g1', arch: 'arm64-v8a'),
          'lkm-aarch64-android16-6.12_kernelsu.ko');
      expect(
          ksuLkmAssetName(unameR: '6.1.99-android14-g1', arch: 'aarch64'),
          'lkm-aarch64-android14-6.1_kernelsu.ko');
    });

    test('推不出来返回 null（空 arch / 无内核版本 / 无 android）', () {
      expect(
          ksuLkmAssetName(unameR: '6.12.58-android16', arch: ''), isNull);
      expect(ksuLkmAssetName(unameR: '', androidRelease: '16'), isNull);
      expect(ksuLkmAssetName(unameR: 'weird-kernel'), isNull);
    });
  });

  group('Release JSON 解析与资产选择', () {
    String sampleJson(
        {String? digest,
        String name = 'lkm-aarch64-android16-6.12_kernelsu.ko'}) {
      final d = digest ?? 'sha256:${'a' * 64}';
      return jsonEncode(<String, dynamic>{
        'tag_name': 'v3.3.2',
        'html_url': 'https://github.com/tiann/KernelSU/releases/tag/v3.3.2',
        'assets': <Map<String, dynamic>>[
          {
            'name': 'KernelSU_v3.3.2_32767-release.apk',
            'browser_download_url': 'https://example.com/ksu.apk',
            'size': 123,
          },
          {
            'name': name,
            'browser_download_url': 'https://example.com/lkm.ko',
            'size': 472256,
            'digest': d,
          },
          {
            'name': 'lkm-aarch64-android15-6.6_kernelsu.ko',
            'browser_download_url': 'https://example.com/lkm15.ko',
            'size': 387560,
          },
        ],
      });
    }

    test('解析 tag / assets / digest，并选出内核对应资产', () {
      final rel = parseKsuReleaseJson(sampleJson());
      expect(rel.tag, 'v3.3.2');
      final a = pickKsuLkmAsset(rel, 'lkm-aarch64-android16-6.12_kernelsu.ko');
      expect(a, isNotNull);
      expect(a!.name, 'lkm-aarch64-android16-6.12_kernelsu.ko');
      expect(a.url, 'https://example.com/lkm.ko');
      expect(a.size, 472256);
      expect(a.hasSha256, isTrue);
      expect(a.sha256Hex, 'a' * 64);
      expect(rel.lkmNames, [
        'lkm-aarch64-android15-6.6_kernelsu.ko',
        'lkm-aarch64-android16-6.12_kernelsu.ko'
      ]);
    });

    test('digest 只有合法 sha256:64hex 才作数', () {
      final good = KsuLkmAsset(
          name: 'x',
          url: 'u',
          digest: 'sha256:${'a' * 64}');
      expect(good.hasSha256, isTrue);
      expect(good.sha256Hex, 'a' * 64);
      expect(const KsuLkmAsset(name: 'x', url: 'u', digest: 'md5:123').hasSha256,
          isFalse);
      expect(const KsuLkmAsset(name: 'x', url: 'u').hasSha256, isFalse);
    });

    test('资产不存在返回 null；不是 JSON / 不是对象抛 KsuLkmException', () {
      final rel = parseKsuReleaseJson(sampleJson());
      expect(pickKsuLkmAsset(rel, 'lkm-aarch64-android99-9.9_kernelsu.ko'),
          isNull);
      expect(() => parseKsuReleaseJson('<html>oops</html>'),
          throwsA(isA<KsuLkmException>()));
      expect(() => parseKsuReleaseJson('[]'), throwsA(isA<KsuLkmException>()));
    });
  });

  group('LKM 内容校验（在线下载 / 缓存 / 上传统一入口）', () {
    test('合法 ELF64 aarch64 LKM（合成，内嵌 version 32767）对 versionCode 32767 通过', () {
      final r = validateKsuLkmBytes(lkm332, expectedVersionCode: 32767);
      expect(r.ok, isTrue);
      expect(r.versionCode, 32767);
      expect(r.size, lkm332.length);
      expect(r.sha256Hex, sha256HexOf(lkm332));
      expect(r.detail.contains('32767'), isTrue);
    });

    test('管理器 versionCode 不一致 -> 拒绝（含实际/期望）', () {
      final r = validateKsuLkmBytes(lkm332, expectedVersionCode: 32680);
      expect(r.ok, isFalse);
      expect(r.versionCode, 32767);
      expect(r.detail.contains('version=32767'), isTrue);
      expect(r.detail.contains('32680'), isTrue);
    });

    test('HTML 错误页 / 空文件 / 非 ELF / 非 aarch64 / 无版本标记 都拒绝', () {
      final html = Uint8List.fromList(
          '  <!DOCTYPE html><html><body>Too Many Requests</body></html>'.codeUnits);
      expect(validateKsuLkmBytes(html, expectedVersionCode: 32767).ok, isFalse);
      expect(
          validateKsuLkmBytes(html, expectedVersionCode: 32767)
              .detail
              .contains('HTML'),
          isTrue);

      expect(validateKsuLkmBytes(Uint8List(0), expectedVersionCode: 32767).ok,
          isFalse);

      final text = Uint8List.fromList('hello world'.codeUnits);
      expect(validateKsuLkmBytes(text, expectedVersionCode: 32767).ok, isFalse);

      // ELF64 aarch64 但没有任何 welcome 标记
      final fake = Uint8List(128);
      fake[0] = 0x7f;
      fake[1] = 0x45;
      fake[2] = 0x4c;
      fake[3] = 0x46;
      fake[4] = 2;
      fake[5] = 1;
      fake[18] = 183;
      final r = validateKsuLkmBytes(fake, expectedVersionCode: 32767);
      expect(r.ok, isFalse);
      expect(r.detail.contains('KernelSU LKM'), isTrue);

      // 非 aarch64
      fake[18] = 62;
      expect(validateKsuLkmBytes(fake, expectedVersionCode: 32767).detail.contains('aarch64'),
          isTrue);
    });

    test('welcome 标记提取（32767）', () {
      expect(extractKsuWelcomeVersion(lkm332), 32767);
    });
  });

  group('GitHub 取 Release / 下载（本地 loopback 服务器）', () {
    HttpOverrides? saved;
    setUp(() {
      saved = HttpOverrides.current;
      // flutter_test 默认把 HttpClient 换成返回 400 的 mock；这里要测真实请求
      HttpOverrides.global = null;
    });
    tearDown(() {
      HttpOverrides.global = saved;
    });

    Future<HttpServer> serve(
        FutureOr<void> Function(HttpRequest req) handler) async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        try {
          await handler(req);
        } catch (_) {
          try {
            req.response.statusCode = 500;
            await req.response.close();
          } catch (_) {}
        }
      });
      return srv;
    }

    test('按 v<versionName> 取 Release → 选资产 → 下载（digest 校验）', () async {
      late int port;
      final requestedPaths = <String>[];
      final srv = await serve((req) async {
        requestedPaths.add(req.uri.path);
        if (req.uri.path.endsWith('/releases/tags/v3.3.2')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'tag_name': 'v3.3.2',
            'assets': [
              {
                'name': 'lkm-aarch64-android16-6.12_kernelsu.ko',
                'browser_download_url': 'http://127.0.0.1:$port/lkm.ko',
                'size': lkm332.length,
                'digest': 'sha256:${sha256HexOf(lkm332)}',
              }
            ],
          }));
        } else if (req.uri.path == '/lkm.ko') {
          req.response.add(lkm332);
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      port = srv.port;
      try {
        final rel = await fetchKsuRelease('3.3.2',
            apiBase: Uri.parse('http://127.0.0.1:$port/repos/tiann/KernelSU/releases'));
        // GitHub 端点必须是 /releases/tags/v<versionName>（漏了 /tags/ 会 404）
        expect(requestedPaths,
            ['/repos/tiann/KernelSU/releases/tags/v3.3.2']);
        expect(rel.tag, 'v3.3.2');
        final asset =
            pickKsuLkmAsset(rel, 'lkm-aarch64-android16-6.12_kernelsu.ko');
        expect(asset, isNotNull);
        expect(asset!.hasSha256, isTrue);
        final bytes = await downloadKsuLkm(asset);
        expect(bytes.length, lkm332.length);
        expect(sha256HexOf(bytes), sha256HexOf(lkm332));
        expect(validateKsuLkmBytes(bytes, expectedVersionCode: 32767).ok,
            isTrue);
      } finally {
        await srv.close(force: true);
      }
    });

    test('asset.digest 与实际不符 -> 拒绝；404 -> 说清没有该版本 Release', () async {
      late int port;
      final srv = await serve((req) async {
        if (req.uri.path.endsWith('/releases/tags/v3.3.2')) {
          req.response.write(jsonEncode(<String, dynamic>{
            'tag_name': 'v3.3.2',
            'assets': [
              {
                'name': 'lkm-aarch64-android16-6.12_kernelsu.ko',
                'browser_download_url': 'http://127.0.0.1:$port/bad.ko',
                'size': 0,
                'digest': 'sha256:${'0' * 64}',
              }
            ],
          }));
        } else if (req.uri.path == '/bad.ko') {
          req.response.add(lkm332);
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      port = srv.port;
      try {
        final rel = await fetchKsuRelease('3.3.2',
            apiBase: Uri.parse('http://127.0.0.1:$port/repos/tiann/KernelSU/releases'));
        final asset =
            pickKsuLkmAsset(rel, 'lkm-aarch64-android16-6.12_kernelsu.ko')!;
        await expectLater(
            downloadKsuLkm(asset), throwsA(isA<KsuLkmException>()));
        try {
          await downloadKsuLkm(asset);
          fail('应当抛 digest 不符');
        } on KsuLkmException catch (e) {
          expect(e.message.contains('SHA256'), isTrue);
        }
        // 404：没有该 tag 的 Release
        await expectLater(
            fetchKsuRelease('9.9.9',
                apiBase: Uri.parse(
                    'http://127.0.0.1:$port/repos/tiann/KernelSU/releases')),
            throwsA(predicate((e) =>
                e is KsuLkmException && e.message.contains('没有 KernelSU v9.9.9'))));
      } finally {
        await srv.close(force: true);
      }
    });
  });

  group('KsuTemplateStore（按版本缓存 + 上传模板）', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('ksu_store_test_');
    });
    tearDown(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    test('缓存文件名带 asset / versionName / versionCode', () {
      final n = ksuTemplateCacheFileName(
          assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
          versionName: '3.3.2',
          versionCode: 32767);
      expect(n, 'lkm_lkm-aarch64-android16-6.12_kernelsu.ko_v3.3.2_c32767.ko');
    });

    test('按版本写/读缓存：换管理器版本后旧 key 不命中，purgeCacheExcept 清旧留新', () async {
      final store = KsuTemplateStore(tmp.path);
      final ok = await store.writeCache(
          assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
          versionName: '3.3.2',
          versionCode: 32767,
          bytes: lkm332);
      expect(ok, isTrue);
      final got = await store.readCache(
          assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
          versionName: '3.3.2',
          versionCode: 32767);
      expect(got, isNotNull);
      expect(got!.length, lkm332.length);
      // 管理器升级到 3.3.3 / 32768：不同 key ⇒ 读不到旧缓存
      final stale = await store.readCache(
          assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
          versionName: '3.3.3',
          versionCode: 32768);
      expect(stale, isNull);
      // 新版本写入后清旧缓存（保留当前 key）
      final keep = ksuTemplateCacheFileName(
          assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
          versionName: '3.3.3',
          versionCode: 32768);
      await store.writeCache(
          assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
          versionName: '3.3.3',
          versionCode: 32768,
          bytes: [1, 2, 3]);
      final removed = await store.purgeCacheExcept(keep);
      expect(removed, 1);
      expect(
          await store.readCache(
              assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
              versionName: '3.3.2',
              versionCode: 32767),
          isNull);
      expect(
          await store.readCache(
              assetName: 'lkm-aarch64-android16-6.12_kernelsu.ko',
              versionName: '3.3.3',
              versionCode: 32768),
          isNotNull);
    });

    test('上传模板保存/读取/清除（meta 带版本，用于换管理器后判定失效）', () async {
      final store = KsuTemplateStore(tmp.path);
      expect(await store.readUploaded(), isNull);
      final sha = sha256HexOf(lkm332);
      final ok = await store.saveUploaded(lkm332,
          name: 'my-lkm.ko',
          versionName: '3.3.2',
          versionCode: 32767,
          sha256Hex: sha);
      expect(ok, isTrue);
      final up = await store.readUploaded();
      expect(up, isNotNull);
      expect(up!.meta.name, 'my-lkm.ko');
      expect(up.meta.versionName, '3.3.2');
      expect(up.meta.versionCode, 32767);
      expect(up.meta.sha256Hex, sha);
      expect(up.meta.size, lkm332.length);
      expect(up.bytes.length, lkm332.length);
      await store.clearUploaded();
      expect(await store.readUploaded(), isNull);
    });

    test('clearCache 只清下载缓存，不动上传模板', () async {
      final store = KsuTemplateStore(tmp.path);
      await store.writeCache(
          assetName: 'a',
          versionName: '3.3.2',
          versionCode: 32767,
          bytes: [1]);
      await store.saveUploaded([1, 2],
          name: 'u.ko', versionName: '3.3.2', versionCode: 32767, sha256Hex: 'x');
      await store.clearCache();
      expect(
          await store.readCache(
              assetName: 'a', versionName: '3.3.2', versionCode: 32767),
          isNull);
      expect(await store.readUploaded(), isNotNull);
    });

    test('rootDir 为空（拿不到 App 私有目录）时静默禁用', () async {
      final store = KsuTemplateStore('');
      expect(store.enabled, isFalse);
      expect(
          await store.writeCache(
              assetName: 'a', versionName: '3.3.2', versionCode: 32767, bytes: [1]),
          isFalse);
      expect(
          await store.readCache(
              assetName: 'a', versionName: '3.3.2', versionCode: 32767),
          isNull);
      expect(await store.readUploaded(), isNull);
      expect(await store.purgeCacheExcept('x'), 0);
    });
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
