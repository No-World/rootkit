import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/main.dart' show logIsAtBottom;

/// 日志「终端式自动滚动」的判据（纯函数）：只有贴底时才跟随。
///
/// 旧行为：每次 `chain.notifyListeners()` 都 `jumpTo(maxScrollExtent)` ⇒ 用户往上翻看日志时
/// 会被拽回底部（「日志怎么过一会自动转到底部」）。现在改成：贴底才滚，否则停住
/// （并用「新日志 ↓」按钮让用户自己点回去）。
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
}
