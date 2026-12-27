import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/chain.dart';
import 'package:rootkit/ksu_lkm.dart';
import 'package:rootkit/version.dart';

/// KernelSU LKM 模板「就绪闸」的离线单测（不联网、不需要设备）：
///   · 没就绪不允许 `start()`；
///   · 缺失/不一致 ⇒ `ksuTemplateNeedsPrompt == true`（界面弹窗让用户选「从 GitHub 获取 / 本地上传 / 取消」）；
///   · 98260 路线还要求 syms 表可用；
///   · 内置兜底只在管理器版本 == 内置版本（3.3.2 / 32767）时可选。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  RootChain fresh() => RootChain();

  test('默认状态：未就绪、不弹窗（尚未检查）、原因/胶囊文案可读', () {
    final c = fresh();
    expect(c.ksuTemplateState, KsuTemplateState.idle);
    expect(c.ksuTemplateReady, isFalse);
    expect(c.ksuTemplateNeedsPrompt, isFalse);
    expect(c.ksuTemplateNotReadyReason, isNotEmpty);
    expect(c.ksuTemplateChipText, 'LKM 未检查');
    expect(c.ksuTemplateDetailText, contains('尚未检查'));
    expect(c.ksuTemplateBytes, isNull);
  });

  test('未就绪时 start() 直接拒绝：不进入 running、写清 lastError', () async {
    final c = fresh();
    await c.start();
    expect(c.running, isFalse);
    expect(c.lastError, isNotNull);
    expect(c.lastError!, contains('模板未就绪'));
    expect(c.logs.join('\n'), contains('[start] ✗'));
  });

  test('没有 Shizuku 权限时 checkKsuTemplate 只停在 idle（提示等待授权），不报错', () async {
    final c = fresh();
    await c.checkKsuTemplate(trigger: '单测');
    expect(c.ksuTemplateState, KsuTemplateState.idle);
    expect(c.ksuTemplateStatus, contains('等待 Shizuku 授权'));
    expect(c.ksuTemplateReady, isFalse);
  });

  test('就绪状态（64560）：bytes + symsOk；切 98260 且 syms 不可用 -> 不就绪并说明原因', () async {
    final c = fresh();
    c.ksuTemplateState = KsuTemplateState.ready;
    c.ksuTemplateBytes = Uint8List.fromList([1, 2, 3]);
    c.ksuTemplateVersionLabel = 'v3.3.2 / 32767';
    c.ksuTemplateSourceLabel = KsuTemplateSource.cache.label;
    c.ksuTemplateSha256 = 'ab' * 32;
    c.ksuSymsOk = true;
    c.ksuTemplateStatus = 'LKM v3.3.2 / 32767 就绪（同版本缓存）';

    // 64560：只要模板就绪即可
    expect(c.route, ChainRoute.c64560);
    expect(c.ksuTemplateReady, isTrue);
    expect(c.ksuTemplateNotReadyReason, isEmpty);
    expect(c.ksuTemplateChipText, 'LKM v3.3.2 / 32767 就绪');
    expect(c.ksuTemplateDetailText, contains('来源：同版本缓存'));
    expect(c.ksuTemplateDetailText, contains('sha256'));

    // 98260 需要 syms 表
    await c.setOptions(route: ChainRoute.c98260);
    c.ksuSymsOk = false;
    c.ksuSymsProblem = '离线符号表缺 2 个模板 UND 符号：a, b';
    expect(c.ksuTemplateReady, isFalse);
    expect(c.ksuTemplateNotReadyReason, contains('syms'));
    expect(c.ksuTemplateNotReadyReason, contains('缺 2 个'));
    expect(c.ksuTemplateNeedsPrompt, isTrue);
    expect(c.ksuTemplateChipText, 'LKM syms 未就绪');

    c.ksuSymsOk = true;
    expect(c.ksuTemplateReady, isTrue);
    expect(c.ksuTemplateNotReadyReason, isEmpty);
  });

  test('missing（无缓存/与缓存不一致）→ 需要弹窗；取消后再点开始仍会弹', () async {
    final c = fresh();
    // 模拟本地解析结果：missing
    c.ksuTemplateState = KsuTemplateState.missing;
    c.ksuTemplateStatus =
        '没有 LKM 缓存（管理器 v3.3.3 / 32768） —— 需要获取与本机管理器同版本的 KernelSU LKM（lkm-aarch64-android16-6.12_kernelsu.ko）';
    c.ksuTemplateError = '没有 LKM 缓存（管理器 v3.3.3 / 32768）';
    expect(c.ksuTemplateReady, isFalse);
    expect(c.ksuTemplateNeedsPrompt, isTrue);
    expect(c.ksuTemplateChipText, 'LKM 需获取');
    expect(c.ksuTemplateNotReadyReason, contains('没有 LKM 缓存'));
    expect(c.ksuTemplateDetailText, contains('没有 LKM 缓存'));
  });

  test('error：管理器已装且能读版本 -> 需要弹窗（可重试/上传）；未装管理器 -> 不自动弹', () async {
    final c = fresh();
    c.ksuTemplateState = KsuTemplateState.error;
    c.ksuTemplateError = '从 GitHub 获取 LKM 失败：网络不可用';
    c.ksuTemplateStatus = '从 GitHub 获取 LKM 失败';
    // 未装管理器：不自动弹（header 显示未就绪；点开始才弹）
    expect(c.ksuTemplateNeedsPrompt, isFalse);

    c.ksuAppInstalled = true;
    c.ksuAppVersion = '3.3.2';
    c.ksuAppVersionCode = 32767;
    expect(c.ksuTemplateNeedsPrompt, isTrue);
    expect(c.ksuTemplateNotReadyReason, contains('从 GitHub 获取 LKM 失败'));
    expect(c.ksuTemplateChipText, 'LKM 未就绪');
  });

  test('内置兜底模板只在管理器 versionName/versionCode 正好是 3.3.2/32767 时可选', () async {
    final c = fresh();
    expect(c.ksuBundledTemplateSelectable, isFalse);
    // 不可选时直接拒绝（不读 assets、不需要设备）
    final r0 = await c.useBundledKsuTemplate();
    expect(r0.ok, isFalse);
    expect(r0.message, contains('不能使用'));

    c.ksuAppInstalled = true;
    c.ksuAppVersion = kKsuBundledTemplateVersion;
    c.ksuAppVersionCode = kKsuBundledTemplateVersionCode;
    expect(c.ksuBundledTemplateSelectable, isTrue);

    c.ksuAppVersion = '3.3.3';
    c.ksuAppVersionCode = 32768;
    expect(c.ksuBundledTemplateSelectable, isFalse);
  });

  test('上行下载中的状态文案（downloading）', () async {
    final c = fresh();
    c.ksuTemplateState = KsuTemplateState.downloading;
    c.ksuTemplateStatus = '正在下载 lkm-aarch64-android16-6.12_kernelsu.ko（42%）…';
    c.ksuTemplateProgress = 0.42;
    expect(c.ksuTemplateReady, isFalse);
    expect(c.ksuTemplateChipText, 'LKM 下载中…');
    expect(c.ksuTemplateNotReadyReason, contains('正在下载'));
    // 下载中不弹「选择」弹窗（弹窗自己正在显示进度）
    expect(c.ksuTemplateNeedsPrompt, isFalse);
  });
}
