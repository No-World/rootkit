# KernelSU — GPL-2.0 合规材料（不再内置 KernelSU 二进制）

本目录是 KernelSU（<https://github.com/tiann/KernelSU>，GPL-2.0）的**对应源码、修改工具与许可证说明**。
**本仓库 / APK 不再内置任何 KernelSU 二进制**（没有 LKM 模板、没有 `ksud`、没有 `libadbroot.so`）：
PR #24 起 LKM 模板跟本机管理器版本走（从 GitHub Release 获取或本地上传），`ksud` / `libadbroot.so`
从用户已安装的 KernelSU 管理器 APK 里现提取。

> ⚠️ **许可范围**：本目录下的 KernelSU 源码与 `COPYING` 是 **GPL-2.0**，
> 不是仓库根目录的 MIT。仓库其余原创代码仍按根 `LICENSE`（MIT）授权。

---

## 1. 运行期获取的 KernelSU 文件（不在本仓库 / APK 内）

| 文件 | 运行时来源 |
|---|---|
| LKM 模板（如 `lkm-aarch64-android16-6.12_kernelsu.ko`） | 官方 Release：`https://github.com/tiann/KernelSU/releases/tag/v<本机管理器 versionName>`（App 校验 `asset.digest` sha256 + ELF64 aarch64 + `welcome to KernelSU version <versionCode>` == 管理器 versionCode）；或用户本地导入 `.ko` |
| `ksud`（`libksud.so`） | 从本机已安装的 KernelSU 管理器 APK（`me.weishu.kernelsu`）的 `lib/arm64-v8a/libksud.so` 提取（`unzip -p` / `lib/<abi>` 目录） |
| `libadbroot.so` | 同一管理器 APK 的 `lib/arm64-v8a/libadbroot.so` |
| `syms` 表 | App 运行期用模板 UND 符号 + `assets/kallsyms_6.12.58.bin.gz` 生成（`lib/ksu_syms.dart`，等价 `scripts/ksu98260_syms.py`）；不内置表 |

参考（开发/测试时用到的 v3.3.2 官方资产，未随仓库分发）：

- LKM：`lkm-aarch64-android16-6.12_kernelsu.ko`（SHA256 `88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85`，472256 B）
- 管理器 APK：`KernelSU_v3.3.2_32767-release.apk`（`libksud.so` 5427408 B / `libadbroot.so` 9632 B）
- 上游 Release：<https://github.com/tiann/KernelSU/releases/tag/v3.3.2>

## 2. 对应源码

- 上游 tag：`v3.3.2`
- commit：`fdd2012b811825045f757d6dc502707558f140f7`
- 源码 tarball：<https://github.com/tiann/KernelSU/archive/refs/tags/v3.3.2.tar.gz>
- tarball SHA256：`a4e14f76f04569cc18cb32b8b6b75c3c4613d2964b75ddf19eafa4edeb47e4b3`
- 本目录 `source/kernel/` = 上述 tarball 中的 `kernel/` 目录（完整 LKM 源码，未修改）。
- `COPYING` = 上游 `kernel/LICENSE`（GPL-2.0）。

> **可移植性说明**：上游 `kernel/include/uapi` 是指向 `../../uapi` 的符号链接。
> 为了让 Windows 检出也能直接构建，本仓库把它落成了真实目录，
> 内容与上游 `uapi/` 逐文件一致（未改代码）。

## 3. 运行期修改（App 在设备上做的事）

用户设备上下载/导入的官方 LKM 本身未修改；运行期由 RootKit 的 MIT 工具适配到目标内核：

- `tools/ksupatch.c`（MIT）把 LKM 的 UND 符号改成目标内核 `/proc/kallsyms` / 离线符号表里的
  绝对地址（`SHN_ABS`），并按目标内核改写 vermagic / 修 SHN_XINDEX；
- `tools/modload.c`（MIT）调用 `finit_module` 加载（产物名 `ml2`，支持多个参数拼成 uargs）；
- 加载时 uargs 为 `allow_shell=1 force_feature=shell_su_adb_only:0`（KernelSU v3.3.1+
  的 `shell_su_adb_only` 强制关闭；不强制 `adb_root`），见 `docs/07-ksu-332-adaptation.md`；
- 98260 路线用自研 `rk98260_kopatch` + 运行期生成的 syms 表（模板 UND + 离线符号表）当场给模板打补丁。

这些工具是 RootKit 的原创代码，不是 KernelSU 的一部分；`tools/koquery.c`（读取 `.ko` 的
vermagic / `module_layout` CRC）同样是 MIT。

## 4. 重新构建 / 参考资产

见 [`BUILD.md`](BUILD.md)。官方 Release 资产由上游 CI 构建；本地重建需要
DDK + Android 16 / 6.12 KMI，不保证与官方资产逐字节相同。

## 5. 源码提供承诺

见 [`SOURCE_OFFER.md`](SOURCE_OFFER.md)。本目录已包含对应源码；如仍需书面提供，
可通过 GitHub Issues 联系。

## 6. 文件清单

```
third_party/kernelsu/
├── README.md          本文件
├── COPYING            GPL-2.0 全文（来自上游 kernel/LICENSE）
├── NOTICE             来源、版本、哈希、修改说明
├── BUILD.md           从源码构建 LKM 的步骤
├── SOURCE_OFFER.md    GPL-2.0 §3(b) 源码提供承诺
├── SHA256SUMS         说明：本仓库不分发 KernelSU 二进制（仅留上游 tarball 哈希）
├── source/
│   ├── LICENSE        GPL-2.0（副本）
│   └── kernel/        v3.3.2 的完整 LKM 源码
└── tools/
    ├── README.md      运行期工具的 MIT 说明
    ├── ksupatch.c     UND → SHN_ABS（+ vermagic / SHN_XINDEX）
    ├── modload.c      finit_module 加载器（多参数拼 uargs）
    └── koquery.c      .ko 元信息读取
```
