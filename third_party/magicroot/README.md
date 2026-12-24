# third_party/magicroot — ko_patch（AGPL-3.0）

CVE-2026-98260 路线（`lib/chain98260_*.dart`）需要设备侧 `/data/local/tmp/magic/ko_patch`：
`mr_clone.p5h` 在拿到 cap16 之后**当场**算 KASLR slide 并调用它，把 KernelSU 模板
`ksu-template.ko` 打成 `ksu_ready.ko`（vermagic + 225 个 SHN_ABS 符号 + track_throne 改写）。

- `source/ko_patch.c`、`source/throne_patch.c`、`source/throne_patch.h`：
  `magicroot-public/64560/native/` 快照（AGPL-3.0，`LICENSE` 同目录）。
- `NOTICE`：二进制来源、构建参数、SHA256。
- 对应的 gzip 二进制在 `assets/98260/ko_patch.gz`（APK 内以 `assets/third_party/magicroot/NOTICE` + `COPYING` 附带许可声明）。

## 重建（与当前资产逐字节等价的条件：工具链版本一致）

```bash
NDK=/path/to/Android/Sdk/ndk/29.0.13113456
CC=$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin/aarch64-linux-android35-clang
"$CC" -std=gnu11 -O2 -pthread -I third_party/magicroot/source \
  -o /tmp/ko_patch third_party/magicroot/source/ko_patch.c third_party/magicroot/source/throne_patch.c
gzip -9 -n -c /tmp/ko_patch > assets/98260/ko_patch.gz
sha256sum /tmp/ko_patch   # 3e2d04375a67e155110598f7ff33f4f5611d316d24714164530d07d48885da75
```

不同 NDK/编译器出来的二进制 md5 会变（功能一致）；只要 `PATCHED=225 MISSING=0`
与 `TRACK_THRONE=patched` 能出来就说明补丁逻辑正常。

## 为什么不是 `assets/ksupatch`

`mr_clone.p5h` 的二进制定死了调用路径 `/data/local/tmp/magic/ko_patch` 与参数表
`<in.ko> <out.ko> <syms.txt> <slide_hex> <vermagic>`；我们自己的 `ksupatch`（64560 线）
CLI 不同，不能直接顶替（所以这里单独带一个 ko_patch）。
