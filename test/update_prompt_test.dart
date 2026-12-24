import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/main.dart' show shouldAutoPopupUpdate;

/// 更新弹窗自动弹出判据（纯函数）：「不再提醒」与「跳过此版本」的区分。
///
/// - 不再提醒（update.noAutoRemind）：以后都不再自动弹（手动点「检查更新」仍可查看）；
/// - 跳过此版本（update.skip）：只跳过这一个版本号，出了更新的版本仍会自动弹。
void main() {
  bool decide({
    bool hasUpdate = true,
    bool autoShown = false,
    bool noRemind = false,
    String latestVersion = '1.0.19',
    String skippedVersion = '',
  }) =>
      shouldAutoPopupUpdate(
        hasUpdate: hasUpdate,
        autoShown: autoShown,
        noRemind: noRemind,
        latestVersion: latestVersion,
        skippedVersion: skippedVersion,
      );

  test('有新版、未弹过、未跳过 → 自动弹', () {
    expect(decide(), isTrue);
  });

  test('没有新版 → 不弹', () {
    expect(decide(hasUpdate: false), isFalse);
  });

  test('本次启动已经自动弹过 → 不重复弹（幂等）', () {
    expect(decide(autoShown: true), isFalse);
  });

  test('勾过「不再提醒」→ 任何新版本都不自动弹（手动「检查更新」仍可查看）', () {
    expect(decide(noRemind: true), isFalse);
    expect(decide(noRemind: true, latestVersion: '9.9.9'), isFalse);
  });

  test('「跳过此版本」只跳过那一个版本，更高的新版本仍自动弹', () {
    expect(decide(skippedVersion: '1.0.19'), isFalse);
    expect(decide(skippedVersion: '1.0.18', latestVersion: '1.0.19'), isTrue);
  });

  test('没有最新版本号 → 不自动弹（避免空版本号误判）', () {
    expect(decide(latestVersion: ''), isFalse);
  });
}
