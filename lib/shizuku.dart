import 'dart:convert';

import 'package:flutter/services.dart';

class ShellResult {
  final int code;
  final String out;
  final String err;
  final String via;

  const ShellResult(this.code, this.out, this.err, [this.via = '']);

  String get all => (out + err).trimRight();

  @override
  String toString() => 'rc=$code\n$all';
}

/// 用户通过系统文件选择器（SAF）选中的本地 .ko 文件
class PickedKoFile {
  /// 文件显示名（仅展示 / 日志用，可能是空串）
  final String name;

  /// 文件内容（Kotlin 侧读好 base64 回传）
  final Uint8List bytes;

  const PickedKoFile(this.name, this.bytes);
}

/// Shizuku shell 通道（Kotlin 侧用 Shizuku.newProcess 以 shell 身份执行）
class ShizukuShell {
  static const MethodChannel _ch = MethodChannel('rootkit/shizuku');

  static Future<bool> checkPermission() async {
    try {
      return await _ch.invokeMethod<bool>('check') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestPermission(
      {Duration timeout = const Duration(seconds: 20)}) async {
    try {
      final r = await _ch
          .invokeMethod<bool>('request')
          .timeout(timeout, onTimeout: () => false);
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<ShellResult> run(
    String cmd, {
    Uint8List? stdin,
    int timeoutMs = 120000,
  }) async {
    try {
      final m = await _ch.invokeMethod<Map<dynamic, dynamic>>('run', {
        'cmd': cmd,
        'stdin': stdin == null ? null : base64Encode(stdin),
        'timeoutMs': timeoutMs,
      });
      final code = (m?['code'] as num?)?.toInt() ?? -1;
      final out = (m?['out'] as String?) ?? '';
      final err = (m?['err'] as String?) ?? '';
      final via = (m?['via'] as String?) ?? '';
      return ShellResult(code, out, err, via);
    } catch (e) {
      return ShellResult(-1, '', 'channel error: $e');
    }
  }

  static Future<bool> openApp(String pkg) async {
    try {
      return await _ch.invokeMethod<bool>('openApp', {'pkg': pkg}) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 打开系统文件选择器（SAF，无需存储权限）选一个本地 `.ko`，返回文件名 + 字节。
  ///
  /// 用户取消 / 无文件选择器 / 超过上限（8MB）返回 null（调用方给「已取消 / 太大」文案）。
  static Future<PickedKoFile?> pickKoFile() async {
    try {
      final m = await _ch.invokeMethod<Map<dynamic, dynamic>>('pickKo');
      if (m == null) return null;
      final b64 = (m['b64'] as String?) ?? '';
      if (b64.isEmpty) return null;
      final name = (m['name'] as String?) ?? '';
      return PickedKoFile(name, Uint8List.fromList(base64Decode(b64)));
    } catch (_) {
      return null;
    }
  }

  /// 用系统浏览器打开链接（GitHub 仓库等）
  static Future<bool> openUrl(String url) async {
    try {
      return await _ch.invokeMethod<bool>('openUrl', {'url': url}) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 把 APK 内的图片保存到相册（Android 10+ 无需存储权限）
  static Future<String> saveImage(String asset, String name) async {
    try {
      return await _ch.invokeMethod<String>(
              'saveImage', {'asset': asset, 'name': name}) ??
          'save fail';
    } catch (e) {
      return 'save fail: $e';
    }
  }

  static Future<String> filesDir() async {
    try {
      return await _ch.invokeMethod<String>('filesDir') ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<String?> getPref(String key) async {
    try {
      return await _ch.invokeMethod<String>('getPref', {'key': key});
    } catch (_) {
      return null;
    }
  }

  static Future<void> setPref(String key, String value) async {
    try {
      await _ch.invokeMethod('setPref', {'key': key, 'value': value});
    } catch (_) {}
  }
}
