import 'dart:typed_data';

import 'ksu_lkm.dart';

/// KernelSU 版本校验（纯 Dart，离线可单测）。
///
/// **新方向（PR #24 改为「跟本机管理器版本走」）**：不再硬编码支持某个 KernelSU 版本。
/// 版本闸变成「管理器版本 ↔ LKM 版本互相一致」：
///   1. [checkKsuManagerVersion]：读 `dumpsys package me.weishu.kernelsu` 的
///      versionName（规范化 `v` 前缀）与 versionCode —— 只要求**能读到**；读不到按「无法校验」失败，
///      不静默放行；
///   2. [checkKsuLkmMatchesManager]：模板 LKM（在线下载 / 缓存 / 上传 / 内置兜底）的
///      ELF64 aarch64 + 内嵌 `welcome to KernelSU version <N>` 必须与**当前管理器 versionCode**
///      一致（N == managerVersionCode）。下载流程本来也是按管理器 versionName 去
///      `tiann/KernelSU` 取 `v<versionName>` 的 Release，所以管理器换了版本 ⇔ 模板跟着换；
///   3. [checkKsuKernelInfo]：加载后用 `ksud debug info` 核对内核侧 `version` 必须等于
///      管理器 versionCode（`uapi_version` 读到即可；给出 [expectedUapiVersion] 时也严格比）。

/// `dumpsys package me.weishu.kernelsu` 的 versionName 解析结果。
///
/// 坑：Honor 的 dumpsys 输出是 `versionName=v3.3.1`（自带 `v` 前缀），
/// 直接拼接会变成 `vv3.3.1`，也会让版本比较假报警 —— 统一在这里规范化。
String normalizeKsuVersionName(String raw) {
  final m = RegExp(r'[vV]?(\d+(?:\.\d+)+)').firstMatch(raw.trim());
  return m?.group(1) ?? '';
}

/// 解析 dumpsys 的 versionCode 字段值。
///
/// dumpsys 常见两种形态：`32767`（sed 去掉前缀后）、`32767 minSdk=31 targetSdk=37`、
/// 或整行 `versionCode=32767 minSdk=31 ...`。只认开头的整数，读不到返回 null。
int? parseKsuVersionCode(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return null;
  final m = RegExp(r'^(?:versionCode=)?\s*(\d+)').firstMatch(t);
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// 管理器版本校验结果。
class KsuManagerCheck {
  final bool ok;
  final String versionName; // 规范化后的 x.y.z（读不到为空串）
  final int? versionCode;

  /// 失败原因 / 成功说明（直接放进 lastError / 日志）。
  final String detail;

  const KsuManagerCheck({
    required this.ok,
    required this.versionName,
    required this.versionCode,
    required this.detail,
  });

  /// `v3.3.2（32767）` 形式；读不到的部分不显示。
  String get label {
    if (versionName.isEmpty && versionCode == null) return '未知版本';
    final v = versionName.isEmpty ? '?' : versionName;
    return versionCode == null ? 'v$v' : 'v$v（$versionCode）';
  }
}

/// 预检第一步：读取并规范化本机 KernelSU 管理器版本（**不**限定某个固定版本）。
///
/// 入参是 `dumpsys package me.weishu.kernelsu` 里读到的原始 versionName / versionCode 字段值
/// （可以为空 / 乱码；此时返回 ok=false 且 detail 明确写「无法校验」，不静默放行）。
/// 读不到（未安装 / 被禁用 / 权限受限）直接阻塞。
KsuManagerCheck checkKsuManagerVersion({
  required String versionNameRaw,
  required String versionCodeRaw,
}) {
  final vn = normalizeKsuVersionName(versionNameRaw);
  final vc = parseKsuVersionCode(versionCodeRaw);
  if (vn.isEmpty || vc == null) {
    final got = [
      if (vn.isEmpty)
        'versionName=${versionNameRaw.trim().isEmpty ? '空' : versionNameRaw.trim()}'
      else
        'versionName=v$vn',
      if (vc == null)
        'versionCode=${versionCodeRaw.trim().isEmpty ? '空' : versionCodeRaw.trim()}'
      else
        'versionCode=$vc',
    ].join(' / ');
    return KsuManagerCheck(
      ok: false,
      versionName: vn,
      versionCode: vc,
      detail: '无法校验 KernelSU 管理器版本（$got）：dumpsys package me.weishu.kernelsu '
          '没有返回可解析的 versionName/versionCode（未安装 / 被禁用 / 权限受限）；'
          '本 App 按管理器版本下载对应版本的官方 LKM，读不到版本无法继续。'
          '请装好 KernelSU 管理器并打开一次后再试',
    );
  }
  return KsuManagerCheck(
    ok: true,
    versionName: vn,
    versionCode: vc,
    detail: 'v$vn（versionCode $vc）',
  );
}

/// 校验「模板 LKM ↔ 当前管理器」版本一致。
///
/// 走 [validateKsuLkmBytes]：ELF64 aarch64、不是 HTML、内嵌 `welcome to KernelSU version <N>`
/// 且 N == [managerVersionCode]。下载/上传/内置兜底都走这一道。
KsuLkmCheck checkKsuLkmMatchesManager({
  required int managerVersionCode,
  required Uint8List lkm,
}) {
  return validateKsuLkmBytes(lkm, expectedVersionCode: managerVersionCode);
}

/// 内核侧 `ksud debug info` 校验结果。
class KsuKernelCheck {
  final bool ok;
  final int? version;
  final int? uapiVersion;
  final String detail;

  const KsuKernelCheck({
    required this.ok,
    required this.version,
    required this.uapiVersion,
    required this.detail,
  });
}

/// 从 `ksud debug info` 输出里取一个整数字段（`version: 32767` / `uapi_version: 7`）。
int? parseKsudDebugInt(String out, String key) {
  final m = RegExp('^\\s*$key:\\s*(-?\\d+)', multiLine: true).firstMatch(out);
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// 加载后核对内核侧 KernelSU 版本/协议（ksud debug info 输出）。
///
/// 期望 `version == [expectedVersion]`（= 管理器 versionCode，见 [checkKsuKernelInfo] 调用方）；
/// `uapi_version` 必须能读到；给出 [expectedUapiVersion] 时也必须相等。
/// 解析不到也判失败（无法核对，不静默放行）。
KsuKernelCheck checkKsuKernelInfo(
  String out, {
  required int expectedVersion,
  int? expectedUapiVersion,
}) {
  final version = parseKsudDebugInt(out, 'version');
  final uapi = parseKsudDebugInt(out, 'uapi_version');
  final wantUapi =
      expectedUapiVersion == null ? '' : ' / uapi_version=$expectedUapiVersion';
  if (version == null || uapi == null) {
    return KsuKernelCheck(
      ok: false,
      version: version,
      uapiVersion: uapi,
      detail: '无法核对内核侧 KernelSU 版本：ksud debug info 输出里没有 version/uapi_version'
          '（ksud 过旧/未安装/内核未响应；期望 version=$expectedVersion$wantUapi）',
    );
  }
  if (version != expectedVersion) {
    return KsuKernelCheck(
      ok: false,
      version: version,
      uapiVersion: uapi,
      detail: '内核侧 KernelSU 版本不符：实际 version=$version / uapi_version=$uapi，'
          '期望 version=$expectedVersion（= 当前管理器 versionCode）$wantUapi；'
          '请确认加载的是与当前管理器版本一致的官方 LKM 模板（加载前可重新下载/上传模板）',
    );
  }
  if (expectedUapiVersion != null && uapi != expectedUapiVersion) {
    return KsuKernelCheck(
      ok: false,
      version: version,
      uapiVersion: uapi,
      detail: '内核侧 KernelSU 协议不符：实际 version=$version / uapi_version=$uapi，'
          '期望 version=$expectedVersion$wantUapi',
    );
  }
  return KsuKernelCheck(
    ok: true,
    version: version,
    uapiVersion: uapi,
    detail: '内核侧 version=$version · uapi_version=$uapi（与管理器 versionCode $expectedVersion 一致）',
  );
}
