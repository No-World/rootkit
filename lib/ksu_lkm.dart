import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'updater.dart' show friendlyNetworkError;
import 'version.dart';

/// KernelSU LKM 模板：跟**本机管理器版本**走（纯 Dart，离线可单测）。
///
/// 流程（见 `lib/chain.dart` `prepareKsuTemplate` / `_preflight`）：
///   1. 读本机管理器（`me.weishu.kernelsu`）versionName / versionCode；
///   2. 按内核（`uname -r` 里的 `androidNN-a.b`）拼出 GitHub Release 资产名，
///      如 `lkm-aarch64-android16-6.12_kernelsu.ko`；
///   3. `GET https://api.github.com/repos/tiann/KernelSU/releases/tags/v<versionName>`
///      选资产 → 下载（校验 `asset.digest` 的 sha256）→ 校验内容
///      （ELF64 aarch64 + `welcome to KernelSU version <versionCode>` + 不是 HTML 错误页）；
///   4. 缓存按「版本」区分（文件名带 assetName / versionName / versionCode），
///      管理器升级/降级/重装后旧缓存自动失效并重新下载；
///   5. 也支持用户上传本地 `.ko`（走同一套校验，存成「上传模板」，可随时清除）。
///
/// 本文件不依赖 Flutter（只 dart:io + crypto），便于 `flutter test` 直接测。

/// KernelSU 上游仓库（`tiann/KernelSU`，Release tag 就是 `v<versionName>`）
const String kKsuGitHubRepo = 'tiann/KernelSU';

/// Replies API（`/releases`；取某个版本时拼 `/<tag>`）
const String kKsuReleasesApiBase =
    'https://api.github.com/repos/$kKsuGitHubRepo/releases';

/// Release 页面（文案 / User-Agent 用）
const String kKsuReleasesPage = 'https://github.com/$kKsuGitHubRepo/releases';

/// ELF `e_machine`：AArch64（64 位 ARM）
const int kElfMachineAarch64 = 183;

/// 单个 LKM 资产的上限（防代理塞错东西/无限流）
const int kMaxKsuLkmBytes = 16 * 1024 * 1024;

/// 上传本地 .ko 的上限（Android 侧同值）
const int kMaxUploadKsuKoBytes = 8 * 1024 * 1024;

/// KernelSU LKM 里的版本标记（后面紧跟十进制 versionCode）
const String kKsuWelcomeVersionPrefix = 'welcome to KernelSU version ';

/// 可读的错误（网络 / 校验 / 解析失败统一用这个，界面直接显示 [message]）
class KsuLkmException implements Exception {
  final String message;
  const KsuLkmException(this.message);
  @override
  String toString() => message;
}

/// 把底层异常翻译成人话（网络类复用 `updater.dart` 的 `friendlyNetworkError`）
String ksuLkmErrorText(Object e) {
  if (e is KsuLkmException) return e.message;
  return friendlyNetworkError(e);
}

/// 由内核信息推导 GitHub Release 里的 LKM 资产名。
///
/// 例：`uname -r` = `6.12.58-android16-6-g3a7ac1674240-abogki541502914-4k`
///     → `lkm-aarch64-android16-6.12_kernelsu.ko`。
/// android 号优先取 `uname -r` 里的 `androidNN`（内核 GKI 平台），没有时退回
/// `ro.build.version.release`（如 `16`）。`arch` 为 `uname -m`（`aarch64` / `arm64`）。
/// 推不出来返回 null（预检会拦并说明）。
String? ksuLkmAssetName({
  required String unameR,
  String androidRelease = '',
  String arch = 'aarch64',
}) {
  final a = arch.trim().toLowerCase();
  if (a.isEmpty) return null;
  final archTok =
      (a == 'arm64' || a == 'arm64-v8a' || a == 'aarch64') ? 'aarch64' : a;
  final kernel =
      RegExp(r'^(\d+\.\d+)').firstMatch(unameR.trim())?.group(1);
  if (kernel == null) return null;
  var android = RegExp(r'android(\d+)', caseSensitive: false)
      .firstMatch(unameR)
      ?.group(1);
  if (android == null || android.isEmpty) {
    android = RegExp(r'^\s*(\d+)').firstMatch(androidRelease.trim())?.group(1);
  }
  if (android == null || android.isEmpty) return null;
  return 'lkm-$archTok-android$android-$kernel' '_kernelsu.ko';
}

/// GitHub Release 里的一个 asset（只留需要的字段）
class KsuLkmAsset {
  /// asset 文件名，如 `lkm-aarch64-android16-6.12_kernelsu.ko`
  final String name;

  /// `browser_download_url`（直链）
  final String url;

  /// `digest`，GitHub 形如 `sha256:<64hex>`；没有时为空串
  final String digest;

  /// 字节数（未知为 0）
  final int size;

  const KsuLkmAsset({
    required this.name,
    required this.url,
    this.digest = '',
    this.size = 0,
  });

  /// digest 里的 sha256（小写 hex）；不是 sha256 或格式不对返回空串
  String get sha256Hex {
    final d = digest.trim().toLowerCase();
    if (!d.startsWith('sha256:')) return '';
    final h = d.substring('sha256:'.length).trim();
    return RegExp(r'^[0-9a-f]{64}$').hasMatch(h) ? h : '';
  }

  bool get hasSha256 => sha256Hex.isNotEmpty;
}

/// 一个 KernelSU Release（tag + assets）
class KsuRelease {
  final String tag;

  /// Release 网页地址（可能为空串）
  final String htmlUrl;

  final List<KsuLkmAsset> assets;

  const KsuRelease({required this.tag, this.htmlUrl = '', required this.assets});

  /// 所有 lkm 资产名（错误文案里列出可选项）
  List<String> get lkmNames =>
      assets.map((a) => a.name).where((n) => n.startsWith('lkm-')).toList()
        ..sort();
}

/// 解析 `GET /repos/tiann/KernelSU/releases/tags/vX` 的 JSON 响应
KsuRelease parseKsuReleaseJson(String body) {
  final Object? j;
  try {
    j = jsonDecode(body);
  } on FormatException {
    throw const KsuLkmException('GitHub API 返回的不是 JSON（可能被网络中间页拦截）');
  }
  if (j is! Map) {
    throw const KsuLkmException('GitHub API 返回格式不对（期望对象）');
  }
  final tag = (j['tag_name'] as String?)?.trim() ?? '';
  final rawAssets = (j['assets'] is List) ? j['assets'] as List : const [];
  final assets = <KsuLkmAsset>[];
  for (final a in rawAssets) {
    if (a is! Map) continue;
    final name = (a['name'] as String?)?.trim() ?? '';
    final url = (a['browser_download_url'] as String?)?.trim() ?? '';
    if (name.isEmpty || url.isEmpty) continue;
    assets.add(KsuLkmAsset(
      name: name,
      url: url,
      digest: (a['digest'] as String?)?.trim() ?? '',
      size: (a['size'] as num?)?.toInt() ?? 0,
    ));
  }
  return KsuRelease(
    tag: tag,
    htmlUrl: (j['html_url'] as String?)?.trim() ?? '',
    assets: assets,
  );
}

/// 从 Release assets 里选内核对应的 LKM（按资产名精确匹配）
KsuLkmAsset? pickKsuLkmAsset(KsuRelease release, String assetName) {
  for (final a in release.assets) {
    if (a.name == assetName) return a;
  }
  return null;
}

/// sha256（小写 hex）
String sha256HexOf(List<int> bytes) => sha256.convert(bytes).toString();

/// 简要 hash（日志里显示前 12 位）
String ksuShortHash(String hex) =>
    hex.length <= 12 ? hex : '${hex.substring(0, 12)}…';

/// 内容是不是 HTML 错误页（GitHub 限流页 / 代理错误页 / 跳转页）
bool looksLikeHtmlBytes(Uint8List d) {
  if (d.isEmpty) return false;
  var i = 0;
  // 跳过 UTF-8 BOM 与空白
  while (i < d.length && i < 16) {
    final b = d[i];
    if (b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0d || b == 0xef ||
        b == 0xbb || b == 0xbf) {
      i++;
      continue;
    }
    break;
  }
  if (i < d.length && d[i] == 0x3c) return true; // '<'
  final n = d.length < 1024 ? d.length : 1024;
  final s = latin1.decode(d.sublist(0, n), allowInvalid: true).toLowerCase();
  return s.contains('<html') || s.contains('<!doctype') || s.contains('<head');
}

/// 从 LKM 字节里取 `welcome to KernelSU version <N>` 的 N；找不到返回 null
int? extractKsuWelcomeVersion(Uint8List d) {
  final needle = kKsuWelcomeVersionPrefix.codeUnits;
  final at = _indexOfBytes(d, needle, 0);
  if (at < 0) return null;
  var i = at + needle.length;
  final sb = StringBuffer();
  while (i < d.length && d[i] >= 0x30 && d[i] <= 0x39) {
    sb.writeCharCode(d[i]);
    i++;
  }
  if (sb.isEmpty) return null;
  return int.tryParse(sb.toString());
}

int _indexOfBytes(Uint8List hay, List<int> needle, int start) {
  if (needle.isEmpty) return start;
  final end = hay.length - needle.length;
  outer:
  for (var i = start; i <= end; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

/// LKM 内容校验结果（在线下载 / 缓存 / 上传 / 内置兜底都走同一套）
class KsuLkmCheck {
  final bool ok;

  /// LKM 内嵌的 KernelSU version（`welcome to KernelSU version <N>`）
  final int? versionCode;

  /// 失败原因 / 成功说明
  final String detail;

  /// sha256（小写 hex）
  final String sha256Hex;

  /// 字节数
  final int size;

  const KsuLkmCheck({
    required this.ok,
    this.versionCode,
    required this.detail,
    this.sha256Hex = '',
    this.size = 0,
  });
}

/// 校验一个 KernelSU LKM 字节流（在线下载 / 缓存 / 上传 / 内置兜底统一入口）：
///   · 不是 HTML 错误页；
///   · ELF64 小端、`e_machine == AArch64`；
///   · 含 `welcome to KernelSU version <N>`，且 N == [expectedVersionCode]（= 管理器 versionCode）。
KsuLkmCheck validateKsuLkmBytes(
  Uint8List bytes, {
  required int expectedVersionCode,
}) {
  final size = bytes.length;
  final sha = sha256HexOf(bytes);
  if (size == 0) {
    return const KsuLkmCheck(ok: false, detail: '文件为空（0B）', size: 0);
  }
  if (looksLikeHtmlBytes(bytes)) {
    return KsuLkmCheck(
      ok: false,
      detail: '内容像 HTML 页面（不是 .ko LKM）：可能被网络拦截 / GitHub 限流 / 代理错误页',
      sha256Hex: sha,
      size: size,
    );
  }
  if (size < 64 ||
      bytes[0] != 0x7f ||
      bytes[1] != 0x45 ||
      bytes[2] != 0x4c ||
      bytes[3] != 0x46) {
    return KsuLkmCheck(
      ok: false,
      detail: '不是 ELF 文件（magic 不符）：下载到的不是 .ko 内核模块',
      sha256Hex: sha,
      size: size,
    );
  }
  if (bytes[4] != 2) {
    return KsuLkmCheck(
      ok: false,
      detail: '不是 ELF64（EI_CLASS=${bytes[4]}，期望 2）',
      sha256Hex: sha,
      size: size,
    );
  }
  if (bytes[5] != 1) {
    return KsuLkmCheck(
      ok: false,
      detail: '不是小端 ELF（EI_DATA=${bytes[5]}，期望 1）',
      sha256Hex: sha,
      size: size,
    );
  }
  final machine = bytes[18] | (bytes[19] << 8);
  if (machine != kElfMachineAarch64) {
    return KsuLkmCheck(
      ok: false,
      detail: '不是 aarch64 LKM（e_machine=$machine，期望 $kElfMachineAarch64）',
      sha256Hex: sha,
      size: size,
    );
  }
  final vc = extractKsuWelcomeVersion(bytes);
  if (vc == null) {
    return KsuLkmCheck(
      ok: false,
      detail: '不是 KernelSU LKM：找不到 "$kKsuWelcomeVersionPrefix<N>" 标记',
      sha256Hex: sha,
      size: size,
    );
  }
  if (vc != expectedVersionCode) {
    return KsuLkmCheck(
      ok: false,
      versionCode: vc,
      detail: 'LKM 内嵌 KernelSU version=$vc 与当前管理器 versionCode=$expectedVersionCode 不一致'
          '（换了管理器版本请重新下载/上传对应版本的官方 LKM）',
      sha256Hex: sha,
      size: size,
    );
  }
  return KsuLkmCheck(
    ok: true,
    versionCode: vc,
    detail: 'v$vc（sha256 ${ksuShortHash(sha)} · ${(size / 1024).toStringAsFixed(0)}KB）',
    sha256Hex: sha,
    size: size,
  );
}

class _HttpResp {
  final int status;
  final Uint8List bytes;
  const _HttpResp(this.status, this.bytes);
}

Future<_HttpResp> _httpGet(
  Uri uri, {
  HttpClient? client,
  required Duration timeout,
  required bool binary,
  int maxBytes = kMaxKsuLkmBytes,
  void Function(int received, int total)? onProgress,
}) async {
  final owned = client == null;
  final c = client ??
      (HttpClient()
        ..connectionTimeout = const Duration(seconds: 10)
        ..userAgent = 'RootKit/$kAppVersion');
  try {
    final req = await c.getUrl(uri).timeout(timeout);
    // GitHub API 强制要求 User-Agent（缺了 403）
    req.headers.set('User-Agent', 'RootKit/$kAppVersion (+$kKsuReleasesPage)');
    req.headers.set(
        'Accept', binary ? 'application/octet-stream' : 'application/vnd.github+json');
    if (!binary) req.headers.set('X-GitHub-Api-Version', '2022-11-28');
    final resp = await req.close().timeout(timeout);
    final builder = BytesBuilder(copy: false);
    final total = resp.contentLength > 0 ? resp.contentLength : 0;
    await for (final chunk in resp.timeout(timeout)) {
      if (builder.length + chunk.length > maxBytes) {
        throw KsuLkmException('响应超过上限（${(maxBytes / 1024 / 1024).toStringAsFixed(1)}MB）');
      }
      builder.add(chunk);
      onProgress?.call(builder.length, total);
    }
    return _HttpResp(resp.statusCode, builder.takeBytes());
  } finally {
    if (owned) {
      try {
        c.close(force: true);
      } catch (_) {}
    }
  }
}

/// 取 KernelSU 某个 tag（`v<versionName>`）的 Release JSON。
///
/// [apiBase] 仅测试用（默认 [kKsuReleasesApiBase]）；失败抛 [KsuLkmException]。
Future<KsuRelease> fetchKsuRelease(
  String versionName, {
  Uri? apiBase,
  HttpClient? client,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final v = versionName.trim();
  if (v.isEmpty) {
    throw const KsuLkmException('管理器 versionName 为空，无法定位 KernelSU Release');
  }
  final tag =
      (v.startsWith('v') || v.startsWith('V')) ? 'v${v.substring(1)}' : 'v$v';
  final base = apiBase ?? Uri.parse(kKsuReleasesApiBase);
  final baseStr = base.toString().replaceAll(RegExp(r'/+$'), '');
  // GitHub 取单个 Release 的端点：`/repos/{owner}/{repo}/releases/tags/{tag}`
  // （注意有 `/tags/` 这一段；直接 `/releases/v3.3.2` 会 404）
  final uri = Uri.parse('$baseStr/tags/${Uri.encodeComponent(tag)}');
  final resp =
      await _httpGet(uri, client: client, timeout: timeout, binary: false, maxBytes: 4 * 1024 * 1024);
  if (resp.status == 404) {
    throw KsuLkmException(
        'GitHub 上没有 KernelSU $tag 的 Release（管理器版本可能不是正式版，或 tag 不存在）');
  }
  if (resp.status == 403 || resp.status == 429) {
    throw KsuLkmException('GitHub API 限流（HTTP ${resp.status}）：稍后重试');
  }
  if (resp.status != 200) {
    throw KsuLkmException(
        'GitHub API 返回 HTTP ${resp.status}${resp.status >= 500 ? '（GitHub 服务端问题，稍后再试）' : ''}');
  }
  return parseKsuReleaseJson(utf8.decode(resp.bytes, allowMalformed: true));
}

/// 下载 LKM 并校验大小 + `asset.digest`（sha256 有就必比）。
///
/// 内容级校验（ELF/版本/HTML）由 [validateKsuLkmBytes] 做。
Future<Uint8List> downloadKsuLkm(
  KsuLkmAsset asset, {
  HttpClient? client,
  Duration timeout = const Duration(seconds: 60),
  void Function(int received, int total)? onProgress,
}) async {
  if (asset.url.trim().isEmpty) {
    throw const KsuLkmException('asset 没有 browser_download_url（Release 资产缺少直链）');
  }
  final resp = await _httpGet(
    Uri.parse(asset.url.trim()),
    client: client,
    timeout: timeout,
    binary: true,
    maxBytes: kMaxKsuLkmBytes,
    onProgress: onProgress,
  );
  if (resp.status != 200) {
    throw KsuLkmException('下载 LKM 失败（HTTP ${resp.status}）');
  }
  final bytes = resp.bytes;
  if (asset.size > 0 && bytes.length != asset.size) {
    throw KsuLkmException(
        'LKM 大小不符（Release 写 ${asset.size}B，实际 ${bytes.length}B）：下载被截断？');
  }
  final sha = sha256HexOf(bytes);
  if (asset.hasSha256 && sha != asset.sha256Hex) {
    throw KsuLkmException(
        'LKM SHA256 与 Release asset.digest 不一致（期望 ${asset.sha256Hex}，实际 $sha）');
  }
  return bytes;
}

/// 模板来源（界面展示 + 日志 + 测试断言）
enum KsuTemplateSource {
  none('未解析'),
  uploaded('本地上传'),
  cache('同版本缓存'),
  download('GitHub 在线下载'),
  bundled('内置兜底');

  const KsuTemplateSource(this.label);
  final String label;
}

/// 模板准备状态（启动只检查本地缓存/上传，不自动下载；缺失/不一致时弹窗让用户选）
enum KsuTemplateState {
  idle('未检查'),
  checking('检查中'),
  missing('需要获取 LKM'),
  downloading('下载中'),
  ready('就绪'),
  error('未就绪');

  const KsuTemplateState(this.label);
  final String label;
}

/// 按版本区分的缓存文件名（管理器升级/降级/换内核后 key 变了 ⇒ 旧缓存自然不命中）。
///
/// 例：`lkm_lkm-aarch64-android16-6.12_kernelsu.ko_v3.3.2_c32767.ko`
String ksuTemplateCacheFileName({
  required String assetName,
  required String versionName,
  required int versionCode,
}) {
  String safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return 'lkm_${safe(assetName)}_v${safe(versionName)}_c$versionCode.ko';
}

/// 上传模板的元数据（用来做「管理器版本变了 ⇒ 上传模板失效」判定）
class KsuUploadedMeta {
  /// 用户选的文件名（仅展示）
  final String name;

  /// 上传时的管理器 versionName / versionCode
  final String versionName;
  final int versionCode;

  /// 文件 sha256（小写 hex）
  final String sha256Hex;

  /// 字节数
  final int size;

  /// 上传时间（ISO8601）
  final String savedAt;

  const KsuUploadedMeta({
    required this.name,
    required this.versionName,
    required this.versionCode,
    required this.sha256Hex,
    required this.size,
    required this.savedAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'versionName': versionName,
        'versionCode': versionCode,
        'sha256': sha256Hex,
        'size': size,
        'savedAt': savedAt,
      };

  static KsuUploadedMeta? fromJson(Object? j) {
    if (j is! Map) return null;
    final vn = (j['versionName'] as String?)?.trim() ?? '';
    final vc = (j['versionCode'] as num?)?.toInt();
    if (vn.isEmpty || vc == null) return null;
    return KsuUploadedMeta(
      name: (j['name'] as String?)?.trim() ?? '',
      versionName: vn,
      versionCode: vc,
      sha256Hex: (j['sha256'] as String?)?.trim().toLowerCase() ?? '',
      size: (j['size'] as num?)?.toInt() ?? 0,
      savedAt: (j['savedAt'] as String?)?.trim() ?? '',
    );
  }
}

/// 上传模板的读结果（bytes + meta）
class KsuUploadedTemplate {
  final Uint8List bytes;
  final KsuUploadedMeta meta;
  const KsuUploadedTemplate(this.bytes, this.meta);
}

/// 设备上（App 私有目录 `filesDir/ksu_template/`）的模板缓存 / 上传存储。
///
/// [rootDir] 为空（拿不到 App 私有目录 / 单测）时所有写操作静默跳过、读返回 null。
/// 目录布局：
///   · 下载缓存：`lkm_<asset>_v<ver>_c<code>.ko`（按版本区分；管理器换版本后旧文件被清掉）
///   · 上传模板：`uploaded.ko` + `uploaded.json`（meta 记录 versionName/versionCode）
class KsuTemplateStore {
  final String rootDir;
  KsuTemplateStore(this.rootDir);

  bool get enabled => rootDir.trim().isNotEmpty;
  String get dirPath => '$rootDir/ksu_template';

  File cacheFile({
    required String assetName,
    required String versionName,
    required int versionCode,
  }) =>
      File('$dirPath/${ksuTemplateCacheFileName(assetName: assetName, versionName: versionName, versionCode: versionCode)}');

  File get _uploadedFile => File('$dirPath/uploaded.ko');
  File get _uploadedMetaFile => File('$dirPath/uploaded.json');

  Future<Uint8List?> _read(File f) async {
    if (!enabled) return null;
    try {
      if (!await f.exists()) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _write(File f, List<int> bytes) async {
    if (!enabled) return false;
    try {
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      if (await f.exists()) await f.delete();
      await tmp.rename(f.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _delete(File f) async {
    if (!enabled) return false;
    try {
      if (await f.exists()) await f.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 读某个版本的缓存
  Future<Uint8List?> readCache({
    required String assetName,
    required String versionName,
    required int versionCode,
  }) =>
      _read(cacheFile(assetName: assetName, versionName: versionName, versionCode: versionCode));

  /// 写某个版本的缓存
  Future<bool> writeCache({
    required String assetName,
    required String versionName,
    required int versionCode,
    required List<int> bytes,
  }) =>
      _write(
          cacheFile(assetName: assetName, versionName: versionName, versionCode: versionCode),
          bytes);

  /// 清掉「不是当前版本 key」的旧缓存（管理器升级/降级/卸载重装后调用）。
  /// 返回删掉的文件数；[keepName] 为当前 key 的缓存文件名（保留）。
  Future<int> purgeCacheExcept(String keepName) async {
    if (!enabled) return 0;
    var removed = 0;
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) return 0;
      await for (final ent in dir.list(followLinks: false)) {
        if (ent is! File) continue;
        final base = ent.uri.pathSegments.isEmpty ? '' : ent.uri.pathSegments.last;
        if (!base.startsWith('lkm_') || !base.endsWith('.ko')) continue;
        if (keepName.isNotEmpty && base == keepName) continue;
        try {
          await ent.delete();
          removed++;
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  /// 清掉所有下载缓存（上传模板不动）
  Future<void> clearCache() async {
    await purgeCacheExcept('');
  }

  /// 读上传的模板（bytes + meta）；任一缺失返回 null
  Future<KsuUploadedTemplate?> readUploaded() async {
    if (!enabled) return null;
    final bytes = await _read(_uploadedFile);
    final metaBytes = await _read(_uploadedMetaFile);
    if (bytes == null || metaBytes == null) return null;
    try {
      final meta = KsuUploadedMeta.fromJson(jsonDecode(utf8.decode(metaBytes)));
      if (meta == null) return null;
      return KsuUploadedTemplate(bytes, meta);
    } catch (_) {
      return null;
    }
  }

  /// 保存上传的模板（先写 bytes 再写 meta）
  Future<bool> saveUploaded(
    List<int> bytes, {
    required String name,
    required String versionName,
    required int versionCode,
    required String sha256Hex,
  }) async {
    if (!enabled) return false;
    final ok = await _write(_uploadedFile, bytes);
    if (!ok) return false;
    final meta = KsuUploadedMeta(
      name: name,
      versionName: versionName,
      versionCode: versionCode,
      sha256Hex: sha256Hex,
      size: bytes.length,
      savedAt: DateTime.now().toUtc().toIso8601String(),
    );
    final ok2 = await _write(_uploadedMetaFile, utf8.encode(jsonEncode(meta.toJson())));
    if (!ok2) {
      await clearUploaded();
      return false;
    }
    return true;
  }

  /// 清除上传模板（回到自动下载/缓存）
  Future<void> clearUploaded() async {
    await _delete(_uploadedFile);
    await _delete(_uploadedMetaFile);
  }
}
