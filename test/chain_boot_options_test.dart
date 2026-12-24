import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/chain.dart';

/// 冷启竞态（选项读取是异步的）：
///
/// 启动时 `loadOptions()` 走通道异步读 App 私有 SharedPreferences，而 `detectStatus()`
/// 可能在它之前就被触发（`initState` 里的 `startHealthPolling()` / `_refreshShizuku()`）——
/// 那时各开关还是默认值，按默认值探出来的结论（哪些阶段可跳过 / 是否已越狱）会写错。
/// 修法：`loadOptions()` 完成之前 `detectStatus()` 是空操作；读完选项后由界面重探一次
/// （main.dart `_bootOptions`）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loadOptions 之前 detectStatus 是空操作：不探、不改任何状态', () async {
    final c = RootChain();
    await c.detectStatus();
    expect(c.health, isEmpty);
    expect(c.devState, isEmpty);
    expect(c.alreadyRooted, isFalse);
    expect(c.skipReason, isEmpty);
    expect(c.stages.every((s) => s.status == StageStatus.pending), isTrue);
  });

  test('loadOptions 之后 detectStatus 才真正探测（测试环境无 Shizuku：不抛，写出 health/devState）', () async {
    final c = RootChain();
    expect(c.health, isEmpty);
    await c.loadOptions(); // 读出选项（测试环境 getPref 全返回 null ⇒ 保持默认值）
    await c.detectStatus();
    expect(c.health, isNotEmpty); // E/G/K/A/S 写进来了
    expect(c.devState, isNotEmpty);
    // 本分支 StageId 含 98260 专属阶段（uaf/cap16），所以按当前路线的阶段表比
    expect(c.stages.length, routeStages[c.route]!.length);
    expect(c.stages.every((s) => s.status == StageStatus.pending), isTrue);
  });

  test('门控是一次性的：读完选项后反复探测都照跑（界面重探不会变成空操作）', () async {
    final c = RootChain();
    await c.loadOptions();
    await c.detectStatus();
    expect(c.health, isNotEmpty);
    c.health.clear();
    await c.detectStatus();
    expect(c.health, isNotEmpty);
  });
}
