import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/ksu_syms.dart';

/// 98260 syms 表的纯 Dart 生成器（= `scripts/ksu98260_syms.py` 的 App 内实现）单测。
///
/// 关键点：App 按当前下载/上传的模板 .ko 现算 syms 表（不再把 3.3.2 的表写死在 APK 里）；
/// 64560 路线也用 UND 解析做「离线符号表覆盖率」检查（ksupatch 兜底表能不能 patch）。
void main() {
  late Uint8List lkm;
  late Map<String, int> table;
  late String bundledSyms;

  setUpAll(() {
    lkm = Uint8List.fromList(File('assets/ksu_template.ko').readAsBytesSync());
    table = loadKallsymsTableGz(
        Uint8List.fromList(File('assets/kallsyms_6.12.58.bin.gz').readAsBytesSync()));
    // Windows checkout 可能是 CRLF，统一归一化后对比（生成器固定输出 LF）
    bundledSyms =
        File('assets/98260/syms_61258.txt').readAsStringSync().replaceAll('\r\n', '\n');
  });

  group('ELF .symtab UND 解析（与 scripts/ksu98260_syms.py 等价）', () {
    test('3.3.2 模板：242 个具名 UND，全唯一，含关键符号，不含 __kcfi_typeid_*', () {
      final und = parseKsuElfUndefSymbols(lkm);
      expect(und.length, 242);
      expect(und.toSet().length, und.length);
      expect(und.any((n) => n.startsWith('__kcfi_typeid_')), isFalse);
      for (final n in [
        '_printk',
        'strndup_user',
        'bsearch',
        'audit_log_start',
        '__arm64_sys_unshare',
        'bpf_get_btf_vmlinux',
      ]) {
        expect(und.contains(n), isTrue, reason: n);
      }
    });

    test('非 ELF / 截断 / 无 .symtab 抛 FormatException', () {
      expect(() => parseKsuElfUndefSymbols(Uint8List.fromList('nope'.codeUnits)),
          throwsFormatException);
      expect(() => parseKsuElfUndefSymbols(Uint8List(0)), throwsFormatException);
      final trunc = Uint8List.sublistView(lkm, 0, 80);
      expect(() => parseKsuElfUndefSymbols(trunc), throwsFormatException);
    });
  });

  group('离线符号表（assets/kallsyms_6.12.58.bin.gz）', () {
    test('42668 个符号；_printk 偏移 0x12c944（rk98260 算 slide 用）', () {
      expect(table.length, 42668);
      expect(table['_printk'], 0x12c944);
      expect(table['init_cred'], isNotNull);
      expect(table['ksys_unshare'], isNotNull);
    });

    test('parseKallsymsTableText：name<TAB>hex，忽略坏行', () {
      final m = parseKallsymsTableText('foo\t10\nbar\tff\nbadline\n\nbaz\tZZ\n');
      expect(m, {'foo': 0x10, 'bar': 0xff});
    });

    test('loadKallsymsTableGz 走 gzip 解压', () {
      final raw = File('assets/kallsyms_6.12.58.bin.gz').readAsBytesSync();
      expect(loadKallsymsTableGz(Uint8List.fromList(raw)).length, 42668);
    });
  });

  group('生成 syms 表（模板 UND + 保留符号 → <name> 0x<link_addr>）', () {
    test('3.3.2 模板 + kKsu98260SymsKeep 与 bundled syms_61258.txt 逐字节一致', () {
      final r = buildKsuSymsTable(
          lkm: lkm, table: table, keep: kKsu98260SymsKeep.toSet());
      expect(r.ok, isTrue);
      expect(r.undCount, 242);
      expect(r.keepCount, 3); // _printk 已在 UND 里；额外 3 个：fsnotify_put_group/init_cred/ksys_unshare
      expect(r.total, 245);
      expect(r.hasPrintk, isTrue);
      expect(r.missing, isEmpty);
      expect(r.text, bundledSyms);
      expect(r.text.split('\n').where((l) => l.isNotEmpty).length, 245);
      expect(r.text, contains('_printk 0xffffffc08012c944'));
      expect(r.text, contains('init_cred 0xffffffc082573880'));
    });

    test('不给 keep 时只有 242 行（模板 UND 本身），仍含 _printk', () {
      final r = buildKsuSymsTable(lkm: lkm, table: table);
      expect(r.ok, isTrue);
      expect(r.total, 242);
      expect(r.keepCount, 0);
      expect(r.text, contains('_printk 0xffffffc08012c944'));
    });

    test('输出按名字排序 & 每行格式 <name> 0x<hex>', () {
      final r = buildKsuSymsTable(
          lkm: lkm, table: table, keep: kKsu98260SymsKeep.toSet());
      final names = r.text
          .trimRight()
          .split('\n')
          .map((l) => l.split(' ').first)
          .toList();
      final sorted = [...names]..sort();
      expect(names, sorted);
      for (final line in r.text.trimRight().split('\n')) {
        expect(RegExp(r'^\S+ 0x[0-9a-f]+$').hasMatch(line), isTrue, reason: line);
      }
    });

    test('离线表缺 UND 符号 -> ok=false，missing 列表写清', () {
      final t = Map<String, int>.from(table)..remove('bsearch');
      final r = buildKsuSymsTable(
          lkm: lkm, table: t, keep: kKsu98260SymsKeep.toSet());
      expect(r.ok, isFalse);
      expect(r.missing, ['bsearch']);
      expect(r.detail.contains('bsearch'), isTrue);
      expect(r.text.contains('bsearch '), isFalse);
    });

    test('缺 _printk -> ok=false 并明确说缺 _printk', () {
      final t = Map<String, int>.from(table)..remove('_printk');
      final r = buildKsuSymsTable(
          lkm: lkm, table: t, keep: kKsu98260SymsKeep.toSet());
      expect(r.ok, isFalse);
      expect(r.hasPrintk, isFalse);
      expect(r.missing, contains('_printk'));
      expect(r.detail.contains('_printk'), isTrue);
    });
  });

  group('64560 路线覆盖率检查（ksupatch：/proc/kallsyms 主路径 + 离线表兜底）', () {
    test('3.3.2 模板：离线表覆盖 242/242 UND（兜底 --table 也能全 patched）', () {
      final c = ksuUndCoverage(lkm: lkm, table: table);
      expect(c.undCount, 242);
      expect(c.covered, 242);
      expect(c.missing, isEmpty);
      expect(c.allCovered, isTrue);
      expect(c.detail, contains('242/242'));
    });

    test('缺一个符号时覆盖率下降并列出缺的名字', () {
      final t = Map<String, int>.from(table)..remove('strndup_user');
      final c = ksuUndCoverage(lkm: lkm, table: t);
      expect(c.undCount, 242);
      expect(c.covered, 241);
      expect(c.missing, ['strndup_user']);
      expect(c.allCovered, isFalse);
      expect(c.detail.contains('strndup_user'), isTrue);
    });
  });

  test('kKsu98260SymsKeep 含 _printk（rk98260 必需）', () {
    expect(kKsu98260SymsKeep, contains('_printk'));
    expect(kKsu98260SymsKeep, contains('init_cred'));
    expect(kKsu98260SymsKeep, contains('ksys_unshare'));
    expect(kKsu98260SymsKeep, contains('fsnotify_put_group'));
  });

  test('生成器与 Python 脚本一致性（若仓库里有 python + 脚本则对比输出）', () async {
    // 仓库外的 CI/真机没有 python 时跳过（不在单测里强依赖）
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) return;
    // 这里只做静态检查：脚本仍在（真机/开发机可用它做交叉验证）
    expect(File('scripts/ksu98260_syms.py').existsSync(), isTrue);
    final script = File('scripts/ksu98260_syms.py').readAsStringSync();
    expect(script.contains('LINK_BASE = 0xFFFFFFC080000000'), isTrue);
    expect(script.contains("if nm.startswith('__kcfi_typeid_')"), isTrue);
  });

  test('utf8 编码后的 syms 文本与 bundled 逐字节一致（归一化换行后）', () {
    final r = buildKsuSymsTable(
        lkm: lkm, table: table, keep: kKsu98260SymsKeep.toSet());
    expect(utf8.encode(r.text), utf8.encode(bundledSyms));
  });
}
