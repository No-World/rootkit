import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rootkit/ksu_syms.dart';

/// 98260 syms 表的纯 Dart 生成器（= `scripts/ksu98260_syms.py` 的 App 内实现）单测。
///
/// 仓库不再内置 LKM 模板 / syms 表：这里用合成的 ELF64 `.symtab` + 真实离线符号表
/// （`assets/kallsyms_6.12.58.bin.gz`，运行期生成 syms / 64560 覆盖率检查仍必需）做夹具。
void main() {
  late Map<String, int> table;

  setUpAll(() {
    table = loadKallsymsTableGz(Uint8List.fromList(
        File('assets/kallsyms_6.12.58.bin.gz').readAsBytesSync()));
  });

  group('ELF .symtab UND 解析（与 scripts/ksu98260_syms.py 等价）', () {
    test('只取具名 UND，跳过 __kcfi_typeid_* 与已定义符号，去重', () {
      final lkm = buildElfWithSymbols(
        und: ['bsearch', 'strndup_user', '_printk', 'bsearch', '__kcfi_typeid_abc'],
        defined: ['some_defined_symbol'],
      );
      final und = parseKsuElfUndefSymbols(lkm);
      expect(und, ['bsearch', 'strndup_user', '_printk']);
    });

    test('非 ELF / 截断 / 无 .symtab 抛 FormatException', () {
      expect(() => parseKsuElfUndefSymbols(Uint8List.fromList('nope'.codeUnits)),
          throwsFormatException);
      expect(() => parseKsuElfUndefSymbols(Uint8List(0)), throwsFormatException);
      final lkm = buildElfWithSymbols(und: ['_printk']);
      expect(() => parseKsuElfUndefSymbols(Uint8List.sublistView(lkm, 0, 80)),
          throwsFormatException);
      // ELF64 但 e_shnum=0（没有节表）
      final hdrOnly = Uint8List(64);
      hdrOnly[0] = 0x7f;
      hdrOnly[1] = 0x45;
      hdrOnly[2] = 0x4c;
      hdrOnly[3] = 0x46;
      hdrOnly[4] = 2;
      expect(() => parseKsuElfUndefSymbols(hdrOnly), throwsFormatException);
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
    test('合成模板 UND + kKsu98260SymsKeep → 排序 + 链接地址', () {
      final lkm =
          buildElfWithSymbols(und: ['bsearch', 'strndup_user', '_printk']);
      final r = buildKsuSymsTable(
          lkm: lkm, table: table, keep: kKsu98260SymsKeep.toSet());
      expect(r.ok, isTrue);
      expect(r.undCount, 3);
      // _printk 已在 UND 里；额外保留 3 个：fsnotify_put_group / init_cred / ksys_unshare
      expect(r.keepCount, 3);
      expect(r.total, 6);
      expect(r.hasPrintk, isTrue);
      expect(r.missing, isEmpty);
      expect(r.text, contains('_printk 0xffffffc08012c944'));
      expect(r.text, contains('init_cred 0xffffffc082573880'));
      final names = r.text
          .trimRight()
          .split('\n')
          .map((l) => l.split(' ').first)
          .toList();
      expect(names, [...names]..sort());
      for (final line in r.text.trimRight().split('\n')) {
        expect(RegExp(r'^\S+ 0x[0-9a-f]+$').hasMatch(line), isTrue, reason: line);
      }
    });

    test('不给 keep 时只输出模板 UND 本身（含 _printk）', () {
      final lkm =
          buildElfWithSymbols(und: ['bsearch', 'strndup_user', '_printk']);
      final r = buildKsuSymsTable(lkm: lkm, table: table);
      expect(r.ok, isTrue);
      expect(r.total, 3);
      expect(r.keepCount, 0);
      expect(r.text, contains('_printk 0xffffffc08012c944'));
    });

    test('离线表缺 UND 符号 -> ok=false，missing 列表写清', () {
      final lkm = buildElfWithSymbols(und: ['bsearch', '_printk']);
      final t = Map<String, int>.from(table)..remove('bsearch');
      final r = buildKsuSymsTable(
          lkm: lkm, table: t, keep: kKsu98260SymsKeep.toSet());
      expect(r.ok, isFalse);
      expect(r.missing, ['bsearch']);
      expect(r.detail.contains('bsearch'), isTrue);
      expect(r.text.contains('bsearch '), isFalse);
    });

    test('缺 _printk -> ok=false 并明确说缺 _printk', () {
      final lkm = buildElfWithSymbols(und: ['bsearch', '_printk']);
      final t = Map<String, int>.from(table)..remove('_printk');
      final r = buildKsuSymsTable(
          lkm: lkm, table: t, keep: kKsu98260SymsKeep.toSet());
      expect(r.ok, isFalse);
      expect(r.hasPrintk, isFalse);
      expect(r.missing, contains('_printk'));
      expect(r.detail.contains('_printk'), isTrue);
    });

    test('模板不含 _printk 但 keep 有且离线表有 -> 仍可用（输出 _printk 地址）', () {
      final lkm = buildElfWithSymbols(und: ['bsearch']);
      final r = buildKsuSymsTable(
          lkm: lkm, table: table, keep: kKsu98260SymsKeep.toSet());
      expect(r.ok, isTrue);
      expect(r.undCount, 1);
      expect(r.hasPrintk, isTrue);
      expect(r.text, contains('_printk 0xffffffc08012c944'));
    });
  });

  group('64560 路线覆盖率检查（ksupatch：/proc/kallsyms 主路径 + 离线表兜底）', () {
    test('合成 UND 全部在离线表 -> allCovered', () {
      final lkm =
          buildElfWithSymbols(und: ['bsearch', '_printk', 'strndup_user']);
      final c = ksuUndCoverage(lkm: lkm, table: table);
      expect(c.undCount, 3);
      expect(c.covered, 3);
      expect(c.missing, isEmpty);
      expect(c.allCovered, isTrue);
      expect(c.detail, contains('3/3'));
    });

    test('缺一个符号时覆盖率下降并列出缺的名字', () {
      final lkm =
          buildElfWithSymbols(und: ['bsearch', '_printk', 'strndup_user']);
      final t = Map<String, int>.from(table)..remove('strndup_user');
      final c = ksuUndCoverage(lkm: lkm, table: t);
      expect(c.undCount, 3);
      expect(c.covered, 2);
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

  test('生成器与 Python 脚本 / 文档约定一致（静态检查）', () async {
    expect(File('scripts/ksu98260_syms.py').existsSync(), isTrue);
    final script = File('scripts/ksu98260_syms.py').readAsStringSync();
    expect(script.contains('LINK_BASE = 0xFFFFFFC080000000'), isTrue);
    expect(script.contains("if nm.startswith('__kcfi_typeid_')"), isTrue);
  });
}

/// 合成最小 ELF64（little-endian AArch64）：含 `.symtab` / `.strtab` / `.shstrtab`。
///
/// [und] 里的符号 `st_shndx=0`（UND）；[defined] 里的符号 `st_shndx=1`（已定义）。
/// 全部按出现顺序写入 `.symtab`（第 0 项为保留空项）；重复名字保留（由解析器去重）。
Uint8List buildElfWithSymbols({
  required List<String> und,
  List<String> defined = const [],
}) {
  final names = [...und, ...defined];
  // .strtab
  final strb = BytesBuilder();
  strb.addByte(0);
  final nameOff = <String, int>{};
  for (final n in names) {
    nameOff.putIfAbsent(n, () {
      final off = strb.length;
      strb.add(utf8.encode(n));
      strb.addByte(0);
      return off;
    });
  }
  final strtab = strb.toBytes();
  // .shstrtab：\0.symtab\0.strtab\0.shstrtab\0（name offsets 1 / 9 / 17）
  final shstrtab = latin1.encode('\x00.symtab\x00.strtab\x00.shstrtab\x00');
  // .symtab（Elf64_Sym = 24 bytes）
  const symEnt = 24;
  final symCount = 1 + names.length;
  final symtab = Uint8List(symCount * symEnt);
  final sbd = ByteData.sublistView(symtab);
  for (var i = 0; i < names.length; i++) {
    final base = (i + 1) * symEnt;
    final n = names[i];
    sbd.setUint32(base + 0, nameOff[n]!, Endian.little);
    sbd.setUint8(base + 4, 0x10); // st_info: GLOBAL FUNC
    sbd.setUint8(base + 5, 0); // st_other
    sbd.setUint16(base + 6, und.contains(n) ? 0 : 1, Endian.little);
  }

  // 布局：ehdr(64) | shstrtab | pad | strtab | pad | symtab | pad | shdr*4
  var off = 64;
  final shstrOff = off;
  off += shstrtab.length;
  while (off % 8 != 0) {
    off++;
  }
  final strOff = off;
  off += strtab.length;
  while (off % 8 != 0) {
    off++;
  }
  final symOff = off;
  off += symtab.length;
  while (off % 8 != 0) {
    off++;
  }
  final shOff = off;
  off += 4 * 64;
  final d = Uint8List(off);
  final bd = ByteData.sublistView(d);
  d[0] = 0x7f;
  d[1] = 0x45;
  d[2] = 0x4c;
  d[3] = 0x46;
  d[4] = 2; // ELFCLASS64
  d[5] = 1; // little-endian
  d[6] = 1; // EV_CURRENT
  bd.setUint16(16, 1, Endian.little); // e_type = ET_REL
  bd.setUint16(18, 183, Endian.little); // e_machine = AArch64
  bd.setUint32(20, 1, Endian.little); // e_version
  bd.setUint64(0x28, shOff, Endian.little); // e_shoff
  bd.setUint16(0x34, 64, Endian.little); // e_ehsize
  bd.setUint16(0x3A, 64, Endian.little); // e_shentsize
  bd.setUint16(0x3C, 4, Endian.little); // e_shnum
  bd.setUint16(0x3E, 3, Endian.little); // e_shstrndx
  d.setRange(shstrOff, shstrOff + shstrtab.length, shstrtab);
  d.setRange(strOff, strOff + strtab.length, strtab);
  d.setRange(symOff, symOff + symtab.length, symtab);

  void sec(int idx, int nameOff, int type, int offset, int size,
      {int link = 0, int entsize = 0}) {
    final b = shOff + idx * 64;
    bd.setUint32(b + 0, nameOff, Endian.little);
    bd.setUint32(b + 4, type, Endian.little);
    bd.setUint64(b + 24, offset, Endian.little);
    bd.setUint64(b + 32, size, Endian.little);
    bd.setUint32(b + 40, link, Endian.little);
    bd.setUint64(b + 56, entsize, Endian.little);
  }

  sec(1, 1, 2, symOff, symtab.length, link: 2, entsize: symEnt); // .symtab
  sec(2, 9, 3, strOff, strtab.length); // .strtab
  sec(3, 17, 3, shstrOff, shstrtab.length); // .shstrtab
  return d;
}
