#!/usr/bin/env python3
"""ksu98260_syms.py — 为 98260 路线生成 rk98260_kopatch 用的 syms 表（主机侧工具 / 与 App 内 Dart 实现等价）。

用法:
    python3 scripts/ksu98260_syms.py <lkm_template.ko> <kallsyms_61258.bin.gz> \
        [--keep <old_syms.txt>] > syms_61258.txt

注：App 运行期用 `lib/ksu_syms.dart` 按模板 UND + 离线表现算 syms 表（不再把表内置在仓库）；
本脚本保留作交叉验证/主机工具。模板 .ko 由 App 按本机管理器版本获取或用户导入，不随仓库分发。

原理：
  · 从模板 .ko 的 .symtab 里取所有具名 UND 符号（跳过 __kcfi_typeid_*，kopatch 也会保留它们）；
  · 用离线符号表（name → 相对 _text 的偏移）换算 link 地址（_text 链接基址 0xffffffc080000000）；
  · --keep 可保留旧表里的额外符号（如 _printk：rk98260 用它算 KASLR slide；
    以及历史遗留的 init_cred / ksys_unshare 等，对 kopatch 无害）。

输出每行: <name> 0x<link_addr>
"""
import argparse
import gzip
import struct
import sys

LINK_BASE = 0xFFFFFFC080000000


def elf_undef_names(path: str):
    d = open(path, 'rb').read()
    if d[:4] != b'\x7fELF' or d[4] != 2:  # ELF64
        raise SystemExit('not ELF64: ' + path)
    e_shoff = struct.unpack_from('<Q', d, 0x28)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from('<HHH', d, 0x3A)
    sh = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        name, typ, flags, addr, offset, size, link, info, align, entsize = struct.unpack_from(
            '<IIQQQQIIQQ', d, off)
        sh.append((name, typ, offset, size, link, entsize))
    shstr_off = sh[e_shstrndx][2]

    def cstr(off):
        end = d.index(b'\0', off)
        return d[off:end].decode('utf-8', 'replace')

    def secname(idx):
        return cstr(shstr_off + sh[idx][0])

    sym_i = str_i = None
    for i in range(e_shnum):
        n = secname(i)
        if n == '.symtab':
            sym_i = i
        elif n == '.strtab':
            str_i = i
    if sym_i is None or str_i is None:
        raise SystemExit('no .symtab/.strtab')
    sym_off, sym_size, _, sym_entsize = sh[sym_i][2], sh[sym_i][3], sh[sym_i][4], sh[sym_i][5]
    str_off = sh[str_i][2]
    names = []
    n = sym_size // (sym_entsize or 24)
    for i in range(n):
        st_name, st_info, st_other, st_shndx, st_value, st_size = struct.unpack_from(
            '<IBBHQQ', d, sym_off + i * (sym_entsize or 24))
        if st_name == 0 or st_shndx != 0:  # 只要具名 UND
            continue
        nm = cstr(str_off + st_name)
        if nm.startswith('__kcfi_typeid_'):
            continue
        names.append(nm)
    return names


def load_table(path: str):
    data = gzip.open(path, 'rt').read() if path.endswith('.gz') else open(path).read()
    t = {}
    for line in data.splitlines():
        if '\t' not in line:
            continue
        n, o = line.rsplit('\t', 1)
        t[n] = int(o, 16)
    return t


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('ko')
    ap.add_argument('table')
    ap.add_argument('--keep', action='append', default=[])
    a = ap.parse_args()

    und = elf_undef_names(a.ko)
    keep = set()
    for p in a.keep:
        for line in open(p):
            parts = line.split()
            if len(parts) == 2:
                keep.add(parts[0])
    names = sorted(set(und) | keep)
    tab = load_table(a.table)
    miss = [n for n in names if n not in tab]
    if miss:
        raise SystemExit('表里缺 %d 个符号: %s' % (len(miss), ' '.join(miss[:20])))
    if '_printk' not in names:
        raise SystemExit('缺少 _printk（rk98260 用它算 slide）')
    out = []
    for n in names:
        out.append('%s 0x%x' % (n, (LINK_BASE + tab[n]) & 0xFFFFFFFFFFFFFFFF))
    sys.stdout.write('\n'.join(out) + '\n')
    sys.stderr.write('und=%d keep=%d total=%d\n' % (len(set(und)), len(keep), len(names)))


if __name__ == '__main__':
    main()
