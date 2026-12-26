import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/chain.dart';

/// 温度闸档位与边界逻辑（纯函数，离线）。
/// 温度闸是两条路线共用的统一预检：`_preflight()` 末尾调一次 `_cooldownGate()`，
/// 预检通过后才开始跑链（链内各阶段不再调用）；这里覆盖：
///   · 四档数值与最长等待时长（轻 60s / 中 180s / 重 360s）及 `fromIdx` 越界回退
///   · 单轮判定 `tempGateStep` 的边界（44.0/44.1°C、40.0/40.1°C、读数 0）
///   · 等满后的放弃判定 `tempGateAbort`（55.0/55.1°C）
///   · `tempTier` 分档 与 98260 开跑温度日志格式
void main() {
  group('TempGate 档位', () {
    test('默认 normal：>44°C 开始等，18 轮×10s=3 分钟，等满 >55°C 放弃', () {
      const g = TempGate.normal;
      expect(g.title, '中等');
      expect(g.limitMc, 44000);
      expect(g.tries, 18);
      expect(g.tries * 10, 180); // 3 分钟
      expect(g.abortMc, 55000);
    });

    test('各档最长等待时长与文案一致（轻 60s / 中 180s / 重 360s）', () {
      expect(TempGate.light.tries * 10, 60);
      expect(TempGate.normal.tries * 10, 180);
      expect(TempGate.strict.tries * 10, 360);
      expect(TempGate.off.tries, 0);
    });

    test('四档数值：轻/中/重/关闭', () {
      expect(TempGate.light.limitMc, 48000);
      expect(TempGate.light.tries, 6);
      expect(TempGate.light.abortMc, 58000);
      expect(TempGate.strict.limitMc, 40000);
      expect(TempGate.strict.tries, 36);
      expect(TempGate.strict.abortMc, 50000);
      expect(TempGate.off.limitMc, 0);
      expect(TempGate.off.tries, 0);
      expect(TempGate.off.abortMc, 0);
      // 严格度：strict 最保守（上限最低、等待最久），light 最快
      expect(TempGate.strict.limitMc < TempGate.normal.limitMc, isTrue);
      expect(TempGate.normal.limitMc < TempGate.light.limitMc, isTrue);
      expect(TempGate.strict.tries > TempGate.normal.tries, isTrue);
      expect(TempGate.normal.tries > TempGate.light.tries, isTrue);
      expect(TempGate.strict.abortMc < TempGate.normal.abortMc, isTrue);
      expect(TempGate.normal.abortMc < TempGate.light.abortMc, isTrue);
    });

    test('fromIdx 越界回退到 normal', () {
      expect(TempGate.fromIdx(0), TempGate.light);
      expect(TempGate.fromIdx(1), TempGate.normal);
      expect(TempGate.fromIdx(2), TempGate.strict);
      expect(TempGate.fromIdx(3), TempGate.off);
      expect(TempGate.fromIdx(-1), TempGate.normal);
      expect(TempGate.fromIdx(99), TempGate.normal);
    });

    test('默认档位是 normal（两条路线在共享预检里共用同一个闸）', () {
      expect(RootChain().optTempGate, TempGate.normal);
    });
  });

  group('tempGateStep 边界（normal 档 limitMc=44000）', () {
    TempGateStep step(int mc, {int round = 0}) => RootChain.tempGateStep(mc,
        limitMc: TempGate.normal.limitMc, round: round);

    test('读数异常 0 ⇒ skip（跳过温度闸）', () {
      expect(step(0), TempGateStep.skip);
    });

    test('恰在 44.0°C 不开等；44.1°C 起 wait', () {
      expect(step(44000), TempGateStep.passOk);
      expect(step(44001), TempGateStep.wait);
      expect(step(55200), TempGateStep.wait);
      expect(step(88000), TempGateStep.wait);
    });

    test('≤40.0°C：首轮静默开打，等候后的轮次记「最佳」', () {
      expect(step(40000), TempGateStep.passSilent);
      expect(step(40000, round: 1), TempGateStep.passBest);
      expect(step(39999, round: 2), TempGateStep.passBest);
      expect(step(25000, round: 0), TempGateStep.passSilent);
    });

    test('40.1–44.0°C ⇒ passOk（可用，打日志）', () {
      expect(step(40001), TempGateStep.passOk);
      expect(step(43000), TempGateStep.passOk);
    });

    test('light/strict 档沿用同一判定', () {
      TempGateStep s(int mc, int limit, {int round = 0}) =>
          RootChain.tempGateStep(mc, limitMc: limit, round: round);
      expect(s(48000, TempGate.light.limitMc), TempGateStep.passOk);
      expect(s(48001, TempGate.light.limitMc), TempGateStep.wait);
      expect(s(40000, TempGate.strict.limitMc), TempGateStep.passSilent);
      expect(s(40000, TempGate.strict.limitMc, round: 1), TempGateStep.passBest);
      expect(s(40001, TempGate.strict.limitMc), TempGateStep.wait);
    });
  });

  group('tempGateAbort 边界（等满后是否放弃）', () {
    test('normal：>55.0°C 才放弃；恰在 55.0°C 照打（仅警告）', () {
      expect(RootChain.tempGateAbort(55000, abortMc: TempGate.normal.abortMc),
          isFalse);
      expect(RootChain.tempGateAbort(55001, abortMc: TempGate.normal.abortMc),
          isTrue);
      expect(RootChain.tempGateAbort(0, abortMc: TempGate.normal.abortMc),
          isFalse);
    });

    test('light/strict 档放弃边界', () {
      expect(RootChain.tempGateAbort(58000, abortMc: TempGate.light.abortMc),
          isFalse);
      expect(RootChain.tempGateAbort(58001, abortMc: TempGate.light.abortMc),
          isTrue);
      expect(RootChain.tempGateAbort(50000, abortMc: TempGate.strict.abortMc),
          isFalse);
      expect(RootChain.tempGateAbort(50001, abortMc: TempGate.strict.abortMc),
          isTrue);
    });
  });

  test('tempTier 分档：≤40 最佳 / 40–55 可用 / >55 偏高', () {
    expect(RootChain.tempTier(40000), 0);
    expect(RootChain.tempTier(40001), 1);
    expect(RootChain.tempTier(44000), 1);
    expect(RootChain.tempTier(55000), 1);
    expect(RootChain.tempTier(55001), 2);
  });

  group('98260 开跑温度日志', () {
    test('格式：xx.x°C + zone 名 + 来源 thermal_zone0/temp', () {
      final line = RootChain.format98260StartTempLog(38500, zoneName: 'cpu-0-0');
      expect(line, startsWith('[98260] 开跑温度 38.5°C'));
      expect(line, contains('cpu-0-0'));
      expect(line, contains('/sys/class/thermal/thermal_zone0/temp'));
    });

    test('读数异常时写清未知（不伪装成 0.0°C）', () {
      final line = RootChain.format98260StartTempLog(0);
      expect(line, contains('开跑温度未知'));
      expect(line, contains('/sys/class/thermal/thermal_zone0/temp'));
      expect(line.contains('0.0°C'), isFalse);
    });
  });
}
