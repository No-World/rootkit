// 原生载荷（assets/*.gz）与 lab 源码同步的回归护栏。
//
// 载荷来自仓库外的 ../cve-2026-64560（见 README「依赖与来源」），由
// scripts/prepare_assets.sh 预编译入库。改了 lab 源码却忘了重跑脚本，就会留下
// 「源码已改、APK 里还是旧载荷」的假象 —— 2026-12-24 合入 64560 优化时正好踩到
// （probe_cand.c / exploit_64560_arw.c / ksupatch.c 都改了，assets 还是十月的）。
// 这里只断言「只有新源码才编得出来」的几个字符串，纯 Dart、几毫秒，CI 能跑。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 解压并转成可 `contains` 的字符串（ELF 里的常量串都是 ASCII）。
String _payloadStrings(String gzPath) =>
    latin1.decode(gzip.decode(File(gzPath).readAsBytesSync()), allowInvalid: true);

void main() {
  test('x645 是 P1-11 对齐后的构建（min_drain 门槛 + 落地判据 + selinux base-7）', () {
    final s = _payloadStrings('assets/x645.gz');
    // P1-11 ④：新加的 env 开关，旧构建里没有
    expect(s.contains('P645_MIN_DRAIN_MS'), isTrue,
        reason: 'x645 是旧构建：重跑 scripts/prepare_assets.sh');
    // P1-11 ②：外部 P645_FORCE_LEFT 优先于默认 selinux_state-7
    expect(s.contains('P645_FORCE_LEFT'), isTrue);
    // 自检标记：阶段的锚点日志还在（别把载荷换成别的 payload）
    expect(s.contains('stage_done st='), isTrue);
  });

  test('ksupatch 是 P1-10 之后的构建（vermagic 改写 / SHN_XINDEX / --release）', () {
    final s = _payloadStrings('assets/ksupatch.gz');
    expect(s.contains('xindex_repaired='), isTrue,
        reason: 'ksupatch 是旧构建：重跑 scripts/prepare_assets.sh');
    expect(s.contains('VERMAGIC='), isTrue);
    expect(s.contains('--release'), isTrue);
    expect(s.contains('vermagic='), isTrue);
  });

  test('pc 不带失效的 force_feature argv[3] 写法', () {
    final s = _payloadStrings('assets/pc.gz');
    expect(s.contains('CAND idx='), isTrue,
        reason: 'pc 不像 probe_cand 的产物（候选行格式变了？）');
    // modload.c 只把 argv[2] 当 finit_module 的 uargs，argv[3] 被丢弃 ⇒
    // `ml2 ksu_run.ko allow_shell=1 force_feature=adb_root:1` 是空操作，别塞回去。
    expect(s.contains('force_feature'), isFalse,
        reason: 'probe_cand.c 又给 ml2 加了失效的 force_feature 参数？');
  });
}
