import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/main.dart' show logIsAtBottom;
import 'package:rootkit/ui/log_panel.dart' show LogFollowState;

/// 日志「终端式自动滚动」的判据（纯函数）：只有贴底时才跟随。
///
/// 旧行为：每次 `chain.notifyListeners()` 都 `jumpTo(maxScrollExtent)` ⇒ 用户往上翻看日志时
/// 会被拽回底部（「日志怎么过一会自动转到底部」）。现在改成：贴底才滚，否则停住；
/// 不在底部时始终显示气泡：只是上翻 ⇒ 灰「回到底部 ↓」，离开底部之后有新日志 ⇒ 绿「新日志 ↓」；
/// 用户手动滚回底部或点气泡即恢复跟随并清未读。
void main() {
  test('贴底：pixels == maxScrollExtent → 跟随', () {
    expect(logIsAtBottom(1000, 1000), isTrue);
  });

  test('贴底容忍小误差（≤ threshold，例如最后一行刚露出来）', () {
    expect(logIsAtBottom(990, 1000), isTrue); // 10px < 24
    expect(logIsAtBottom(976, 1000), isTrue); // 24px == threshold
  });

  test('不贴底：用户往上翻了 → 不要自动滚', () {
    expect(logIsAtBottom(900, 1000), isFalse);
    expect(logIsAtBottom(0, 5000), isFalse);
  });

  test('内容不足一屏（maxScrollExtent<=0）→ 算贴底（跟随）', () {
    expect(logIsAtBottom(0, 0), isTrue);
    expect(logIsAtBottom(0, -1), isTrue);
  });

  test('threshold 可调：越大越宽松', () {
    expect(logIsAtBottom(900, 1000), isFalse);
    expect(logIsAtBottom(900, 1000, threshold: 100), isTrue);
    expect(logIsAtBottom(950, 1000, threshold: 0), isFalse);
  });

  test('旧行为会误跟的场景：位置留在旧底、新内容把 max 拉大 → 不算贴底', () {
    // 用户曾在 1000 处停住；新日志让 max 变成 1400
    expect(logIsAtBottom(1000, 1400), isFalse);
  });

  group('LogFollowState：贴底跟随 / 两态气泡（灰「回到底部 ↓」/ 绿「新日志 ↓」）', () {
    test('初始：贴底自动跟随，不显示气泡', () {
      final s = LogFollowState();
      expect(s.follow, isTrue);
      expect(s.hasUnseen, isFalse);
      expect(s.showBubble, isFalse);
      expect(s.showNewLogsBubble, isFalse);
    });

    test('到底：chain 通知（新内容布局前贴底）→ 继续跟随，记住已读条数', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      expect(s.follow, isTrue);
      expect(s.showBubble, isFalse);
      expect(s.seenCount, 10);
    });

    test('离开：用户往上翻（无新日志）→ 停住，显示灰气泡「回到底部 ↓」', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      // 实时：只有滚动事件、没有 chain 通知
      final changed = s.onScroll(atBottom: false, logCount: 10);
      expect(changed, isTrue);
      expect(s.follow, isFalse);
      expect(s.hasUnseen, isFalse);
      expect(s.showBubble, isTrue);
      expect(s.showNewLogsBubble, isFalse); // 灰「回到底部 ↓」，不是「新日志 ↓」
    });

    test('离开后 chain 通知但日志数没变（无新日志）→ 仍是灰气泡', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      s.onLogsChanged(atBottom: false, logCount: 10);
      expect(s.follow, isFalse);
      expect(s.hasUnseen, isFalse);
      expect(s.showNewLogsBubble, isFalse);
    });

    test('离开之后有新日志到达 → 切换成绿气泡「新日志 ↓」', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      final changed = s.onLogsChanged(atBottom: false, logCount: 12);
      expect(changed, isTrue);
      expect(s.follow, isFalse);
      expect(s.hasUnseen, isTrue);
      expect(s.showBubble, isTrue);
      expect(s.showNewLogsBubble, isTrue); // 绿「新日志 ↓」
    });

    test('未读期间继续来新日志 / 继续滚动一点（仍未贴底）→ 保持绿气泡、未读不清', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      s.onLogsChanged(atBottom: false, logCount: 12);
      expect(s.showNewLogsBubble, isTrue);
      // 再滚一下但没到底：不算已读
      final changed = s.onScroll(atBottom: false, logCount: 12);
      expect(changed, isFalse); // 可见状态没变，不该重建
      expect(s.hasUnseen, isTrue);
      expect(s.showNewLogsBubble, isTrue);
      // 继续来日志
      s.onLogsChanged(atBottom: false, logCount: 15);
      expect(s.hasUnseen, isTrue);
      expect(s.showNewLogsBubble, isTrue);
    });

    test('手动滚回底部 → 立刻隐藏气泡、恢复跟随并清未读', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      s.onLogsChanged(atBottom: false, logCount: 12);
      expect(s.showNewLogsBubble, isTrue);
      final changed = s.onScroll(atBottom: true, logCount: 12);
      expect(changed, isTrue);
      expect(s.follow, isTrue);
      expect(s.hasUnseen, isFalse);
      expect(s.showBubble, isFalse);
      expect(s.seenCount, 12);
    });

    test('点气泡（绿态「新日志 ↓」）→ 恢复跟随并清未读（隐藏）', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      s.onLogsChanged(atBottom: false, logCount: 12);
      expect(s.showNewLogsBubble, isTrue);
      final changed = s.jumpToBottom(12);
      expect(changed, isTrue);
      expect(s.follow, isTrue);
      expect(s.hasUnseen, isFalse);
      expect(s.showBubble, isFalse);
    });

    test('点气泡（灰态「回到底部 ↓」）→ 恢复跟随（隐藏）', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      expect(s.showBubble, isTrue);
      expect(s.showNewLogsBubble, isFalse);
      s.jumpToBottom(10);
      expect(s.follow, isTrue);
      expect(s.showBubble, isFalse);
    });

    test('回到/滚到底部后再离开：基准更新，之前的新日志不再算未读', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      s.onLogsChanged(atBottom: false, logCount: 12); // 绿
      s.onScroll(atBottom: true, logCount: 12); // 回底清未读，基准=12
      s.onScroll(atBottom: false, logCount: 12); // 再离开 → 灰
      expect(s.follow, isFalse);
      expect(s.hasUnseen, isFalse);
      expect(s.showNewLogsBubble, isFalse);
      s.onLogsChanged(atBottom: false, logCount: 13); // 又一条新日志 → 绿
      expect(s.hasUnseen, isTrue);
      expect(s.showNewLogsBubble, isTrue);
    });

    test('恢复跟随后再上翻 → 再次停住（状态可来回切换）', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 5);
      s.onScroll(atBottom: false, logCount: 5);
      expect(s.follow, isFalse);
      s.onScroll(atBottom: true, logCount: 5);
      expect(s.follow, isTrue);
      s.onScroll(atBottom: false, logCount: 5);
      expect(s.follow, isFalse);
      s.onLogsChanged(atBottom: true, logCount: 5);
      expect(s.follow, isTrue);
    });

    test('日志被清空/重置 → 未读标记清掉、基准回退', () {
      final s = LogFollowState();
      s.onLogsChanged(atBottom: true, logCount: 10);
      s.onScroll(atBottom: false, logCount: 10);
      s.onLogsChanged(atBottom: false, logCount: 12);
      expect(s.hasUnseen, isTrue);
      s.onLogsChanged(atBottom: false, logCount: 0);
      expect(s.hasUnseen, isFalse);
      expect(s.seenCount, 0);
      expect(s.showNewLogsBubble, isFalse);
      expect(s.showBubble, isTrue); // 仍不在底部 → 灰「回到底部 ↓」
    });

    test('返回值只反映可见状态变化（避免每次滚动 setState）', () {
      final s = LogFollowState();
      expect(s.onLogsChanged(atBottom: true, logCount: 5), isFalse);
      expect(s.onScroll(atBottom: true, logCount: 5), isFalse);
      expect(s.onScroll(atBottom: false, logCount: 5), isTrue); // 显示灰气泡
      expect(s.onScroll(atBottom: false, logCount: 5), isFalse); // 状态没变
      expect(s.onLogsChanged(atBottom: false, logCount: 5), isFalse); // 无新日志
      expect(s.onLogsChanged(atBottom: false, logCount: 6), isTrue); // 绿气泡
      expect(s.onLogsChanged(atBottom: false, logCount: 7), isFalse); // 已是绿
      expect(s.onScroll(atBottom: true, logCount: 7), isTrue); // 隐藏
      expect(s.jumpToBottom(7), isFalse); // 已是贴底无未读
    });
  });
}
