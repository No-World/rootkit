import 'version.dart';

/// KernelSU 版本校验（纯 Dart，离线可单测）。
///
/// 两条链（64560 / 98260）在预检阶段都走这里：
///   · 管理器 versionName **严格等于** [kKsuManagerVersion]（3.3.2）且 versionCode **严格等于**
///     [kKsuManagerVersionCode]（32767）；
///   · 读不到（dumpsys 没输出 / versionName 或 versionCode 解析失败）→ 按「无法校验」失败，不静默放行。
/// 加载后再用 [checkKsuKernelInfo] 核对内核侧 `ksud debug info` 的 version / uapi_version。

/// 本模板唯一支持的 KernelSU 管理器的简短描述（用于文案）。
const String kKsuSupportedLabel =
    'KernelSU v$kKsuManagerVersion（versionCode $kKsuManagerVersionCode）';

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

/// 预检：管理器版本必须严格匹配模板（3.3.2 / 32767）。
///
/// 入参是 `dumpsys package me.weishu.kernelsu` 里读到的原始 versionName / versionCode 字段值
/// （可以为空 / 乱码；此时返回 ok=false 且 detail 明确写「无法校验」）。
KsuManagerCheck checkKsuManagerVersion({
  required String versionNameRaw,
  required String versionCodeRaw,
}) {
  final vn = normalizeKsuVersionName(versionNameRaw);
  final vc = parseKsuVersionCode(versionCodeRaw);
  if (vn.isEmpty || vc == null) {
    final got = [
      if (vn.isEmpty) 'versionName=${versionNameRaw.trim().isEmpty ? '空' : versionNameRaw.trim()}'
      else 'versionName=v$vn',
      if (vc == null) 'versionCode=${versionCodeRaw.trim().isEmpty ? '空' : versionCodeRaw.trim()}'
      else 'versionCode=$vc',
    ].join(' / ');
    return KsuManagerCheck(
      ok: false,
      versionName: vn,
      versionCode: vc,
      detail: '无法校验 KernelSU 管理器版本（$got）：dumpsys package me.weishu.kernelsu '
          '没有返回可解析的 versionName/versionCode（未安装 / 被禁用 / 权限受限）；'
          '本模板只支持 $kKsuSupportedLabel，请安装对应版本并打开一次后再试',
    );
  }
  if (vn != kKsuManagerVersion || vc != kKsuManagerVersionCode) {
    return KsuManagerCheck(
      ok: false,
      versionName: vn,
      versionCode: vc,
      detail: '已装 KernelSU 管理器 v$vn（versionCode $vc），本模板只支持 $kKsuSupportedLabel'
          '（模板 LKM 与内核 UAPI $kKsuUapiVersion / 管理器协议按它对齐）；'
          '请安装 KernelSU v$kKsuManagerVersion（$kKsuManagerVersionCode）后重试',
    );
  }
  return KsuManagerCheck(
    ok: true,
    versionName: vn,
    versionCode: vc,
    detail: 'v$vn（versionCode $vc）与模板 $kKsuSupportedLabel 一致',
  );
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
/// 期望 `version == kKsuKernelVersion (32767)` 且 `uapi_version == kKsuUapiVersion (7)`；
/// 解析不到也判失败（无法核对，不静默放行）。
KsuKernelCheck checkKsuKernelInfo(String out) {
  final version = parseKsudDebugInt(out, 'version');
  final uapi = parseKsudDebugInt(out, 'uapi_version');
  if (version == null || uapi == null) {
    return KsuKernelCheck(
      ok: false,
      version: version,
      uapiVersion: uapi,
      detail: '无法核对内核侧 KernelSU 版本：ksud debug info 输出里没有 version/uapi_version'
          '（ksud 过旧/未安装/内核未响应；期望 version=$kKsuKernelVersion / uapi_version=$kKsuUapiVersion）',
    );
  }
  if (version != kKsuKernelVersion || uapi != kKsuUapiVersion) {
    return KsuKernelCheck(
      ok: false,
      version: version,
      uapiVersion: uapi,
      detail: '内核侧 KernelSU 版本/协议不符：实际 version=$version / uapi_version=$uapi，'
          '期望 version=$kKsuKernelVersion / uapi_version=$kKsuUapiVersion（模板 $kKsuSupportedLabel）；'
          '请确认加载的是本模板 LKM 且管理器/ksud 为 v$kKsuManagerVersion',
    );
  }
  return KsuKernelCheck(
    ok: true,
    version: version,
    uapiVersion: uapi,
    detail: '内核侧 version=$version · uapi_version=$uapi（与模板 $kKsuSupportedLabel 一致）',
  );
}
