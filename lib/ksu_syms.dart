import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

/// 98260 路线 syms 表的纯 Dart 生成器（= `scripts/ksu98260_syms.py` 的 App 内实现）。
///
/// 原理（与脚本一致）：
///   · 从模板 `.ko` 的 `.symtab` 取所有具名 UND 符号（跳过 `__kcfi_typeid_*`，kopatch 也保留它们）；
///   · 用离线符号表（`assets/kallsyms_6.12.58.bin.gz`：`name<TAB>offset`）换算 link 地址
///     （`_text` 链接基址 0xffffffc080000000）；
///   · 保留历史辅助符号（[kKsu98260SymsKeep]：`_printk` 用于算 KASLR slide，另 3 个对 kopatch 无害）；
///   · 输出每行 `<name> 0x<link_addr>`，按名字排序。
///
/// 64560 路线也复用这里的 UND 解析做「离线符号表覆盖率」检查：ksupatch 默认读
/// `/proc/kallsyms`（root），兜底 `--table /tmp/ksyms.txt --slide` 用同一份离线表；
/// 所有 UND 都在表里 ⇒ 两条路径都能 patch 成功。

/// `_text` 链接地址（与 `scripts/ksu98260_syms.py` / `ksupatch` 默认 `--link` 一致）
final BigInt kKsuSymsLinkBase = BigInt.parse('ffffffc080000000', radix: 16);

/// 98260 的历史辅助符号（`--keep`）：`_printk`（rk98260 算 slide 必需）+ 3 个旧表遗留。
/// 对 kopatch 无害（多打几个 SHN_ABS 绑定）；`_printk` 也是 3.3.2 模板的 UND，但显式保留
/// 保证未来模板即使不 UND `_printk` 也还能算 slide。
const List<String> kKsu98260SymsKeep = [
  '_printk',
  'fsnotify_put_group',
  'init_cred',
  'ksys_unshare',
];

/// 解析 ELF64 的 `.symtab`：返回具名 UND 符号（按出现顺序去重；跳过 `__kcfi_typeid_*`）。
///
/// 与 `scripts/ksu98260_syms.py:elf_undef_names()` 等价：只认 `st_name != 0 && st_shndx == 0`。
/// 不是 ELF64 / 没有 `.symtab`+`.strtab` 时抛 [FormatException]。
List<String> parseKsuElfUndefSymbols(Uint8List d) {
  if (d.length < 64 ||
      d[0] != 0x7f ||
      d[1] != 0x45 ||
      d[2] != 0x4c ||
      d[3] != 0x46 ||
      d[4] != 2) {
    throw const FormatException('不是 ELF64（无法解析 .symtab）');
  }
  final bd = ByteData.sublistView(d);
  final eShoff = bd.getUint64(0x28, Endian.little);
  final eShentsize = bd.getUint16(0x3A, Endian.little);
  final eShnum = bd.getUint16(0x3C, Endian.little);
  final eShstrndx = bd.getUint16(0x3E, Endian.little);
  if (eShnum == 0 || eShentsize < 64) {
    throw const FormatException('ELF 节头表缺失（e_shnum/e_shentsize 异常）');
  }
  if (eShstrndx >= eShnum) {
    throw const FormatException('ELF e_shstrndx 越界');
  }
  if (eShoff + eShnum * eShentsize > d.length) {
    throw const FormatException('ELF 节头表越界（文件被截断？）');
  }

  // 每个节头：(nameOff, offset, size, entsize)
  final names = <int>[];
  final offs = <int>[];
  final sizes = <int>[];
  final ents = <int>[];
  for (var i = 0; i < eShnum; i++) {
    final base = eShoff + i * eShentsize;
    names.add(bd.getUint32(base + 0, Endian.little));
    offs.add(bd.getUint64(base + 24, Endian.little));
    sizes.add(bd.getUint64(base + 32, Endian.little));
    ents.add(bd.getUint64(base + 56, Endian.little));
  }
  final shstrOff = offs[eShstrndx];

  String cstr(int off) {
    var end = off;
    while (end < d.length && d[end] != 0) {
      end++;
    }
    return utf8.decode(d.sublist(off, end), allowMalformed: true);
  }

  String secName(int i) => cstr(shstrOff + names[i]);

  int? symI, strI;
  for (var i = 0; i < eShnum; i++) {
    final n = secName(i);
    if (n == '.symtab') {
      symI = i;
    } else if (n == '.strtab') {
      strI = i;
    }
  }
  if (symI == null || strI == null) {
    throw const FormatException('模板缺少 .symtab / .strtab（已 strip？）');
  }
  final symOff = offs[symI];
  final symSize = sizes[symI];
  final symEnt = ents[symI] != 0 ? ents[symI] : 24;
  final strOff = offs[strI];

  final out = <String>[];
  final seen = <String>{};
  final n = symSize ~/ symEnt;
  for (var i = 0; i < n; i++) {
    final base = symOff + i * symEnt;
    if (base + 24 > d.length) break;
    final stName = bd.getUint32(base + 0, Endian.little);
    final stShndx = bd.getUint16(base + 6, Endian.little);
    if (stName == 0 || stShndx != 0) continue; // 只要具名 UND
    final nm = cstr(strOff + stName);
    if (nm.isEmpty) continue;
    if (nm.startsWith('__kcfi_typeid_')) continue;
    if (seen.add(nm)) out.add(nm);
  }
  return out;
}

/// 解析离线符号表文本（`name<TAB>offset_hex`）→ `name → 相对 _text 偏移`
Map<String, int> parseKallsymsTableText(String text) {
  final t = <String, int>{};
  for (final line in const LineSplitter().convert(text)) {
    final tab = line.lastIndexOf('\t');
    if (tab <= 0) continue;
    final name = line.substring(0, tab);
    final off = int.tryParse(line.substring(tab + 1).trim(), radix: 16);
    if (name.isNotEmpty && off != null) t[name] = off;
  }
  return t;
}

/// 解压 + 解析 `assets/kallsyms_6.12.58.bin.gz`
Map<String, int> loadKallsymsTableGz(Uint8List gzBytes) {
  final raw = gzip.decode(gzBytes);
  return parseKallsymsTableText(utf8.decode(raw, allowMalformed: true));
}

/// syms 表生成结果
class KsuSymsBuild {
  /// 是否可用：`missing` 为空 且 有 `_printk`（rk98260 用它算 slide）
  final bool ok;

  /// 完整文本（每行 `<name> 0x<link_addr>`，末尾换行；缺符号时只含能解析的行）
  final String text;

  /// 模板具名 UND 符号数（去重）
  final int undCount;

  /// 保留的额外符号数（不在 UND 里的）
  final int keepCount;

  /// 输出行数（= 能解析的 UND ∪ keep）
  final int total;

  /// 离线表里缺的符号名（排序）
  final List<String> missing;

  /// 是否含 `_printk` 且离线表里有它
  final bool hasPrintk;

  /// 一句话说明（日志/错误）
  final String detail;

  const KsuSymsBuild({
    required this.ok,
    required this.text,
    required this.undCount,
    required this.keepCount,
    required this.total,
    required this.missing,
    required this.hasPrintk,
    required this.detail,
  });
}

/// 由模板 `.ko` + 离线符号表生成 98260 的 syms 文本
/// （= `python3 scripts/ksu98260_syms.py <ko> <table.gz> --keep ...`）。
///
/// 缺符号 / 缺 `_printk` 时 `ok=false`（[text] 仍是部分结果，供排障/64560 只看覆盖率）。
KsuSymsBuild buildKsuSymsTable({
  required Uint8List lkm,
  required Map<String, int> table,
  Set<String> keep = const {},
  BigInt? linkBase,
}) {
  final base = linkBase ?? kKsuSymsLinkBase;
  final mask = (BigInt.one << 64) - BigInt.one;
  final und = parseKsuElfUndefSymbols(lkm);
  final undSet = und.toSet();
  final keepExtra = keep.where((n) => !undSet.contains(n)).toList()..sort();
  final all = <String>{...undSet, ...keep}.toList()..sort();
  final missing = <String>[];
  final lines = <String>[];
  for (final n in all) {
    final off = table[n];
    if (off == null) {
      missing.add(n);
      continue;
    }
    final addr = (base + BigInt.from(off)) & mask;
    lines.add('$n 0x${addr.toRadixString(16)}');
  }
  final hasPrintk = all.contains('_printk') && table.containsKey('_printk');
  final ok = missing.isEmpty && hasPrintk;
  final text = lines.isEmpty ? '' : '${lines.join('\n')}\n';
  final String detail;
  if (ok) {
    detail = '模板 UND=${undSet.length} · 保留额外 ${keepExtra.length} · 共 ${lines.length} 行（含 _printk）';
  } else if (!hasPrintk) {
    detail = '缺少 _printk（rk98260 用它算 KASLR slide）'
        '${missing.isEmpty ? '' : '；离线符号表缺 ${missing.length} 个符号：${missing.take(12).join(', ')}'}';
  } else {
    detail = '离线符号表缺 ${missing.length} 个模板 UND 符号：'
        '${missing.take(12).join(', ')}${missing.length > 12 ? ' …' : ''}';
  }
  return KsuSymsBuild(
    ok: ok,
    text: text,
    undCount: undSet.length,
    keepCount: keepExtra.length,
    total: lines.length,
    missing: missing,
    hasPrintk: hasPrintk,
    detail: detail,
  );
}

/// 离线符号表对模板 UND 的覆盖率（64560 路线预检用）
class KsuUndCoverage {
  final int undCount;
  final int covered;
  final List<String> missing;
  const KsuUndCoverage({
    required this.undCount,
    required this.covered,
    required this.missing,
  });

  bool get allCovered => missing.isEmpty;
  String get detail => '离线表覆盖 $covered/$undCount UND'
      '${missing.isEmpty ? '' : '（缺 ${missing.length}：${missing.take(10).join(', ')}${missing.length > 10 ? ' …' : ''}）'}';
}

/// 统计模板 UND 里离线表缺哪些符号（不要求 `_printk`）
KsuUndCoverage ksuUndCoverage({
  required Uint8List lkm,
  required Map<String, int> table,
}) {
  final und = parseKsuElfUndefSymbols(lkm).toSet().toList()..sort();
  final missing = <String>[];
  var covered = 0;
  for (final n in und) {
    if (table.containsKey(n)) {
      covered++;
    } else {
      missing.add(n);
    }
  }
  return KsuUndCoverage(
      undCount: und.length, covered: covered, missing: missing);
}
