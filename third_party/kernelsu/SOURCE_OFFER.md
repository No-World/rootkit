# GPL-2.0 源码提供承诺

本仓库 / APK **不再分发任何 KernelSU 二进制**：LKM 模板由 App 按本机管理器版本从
KernelSU 官方 GitHub Release 获取（或用户本地导入），`ksud`（`libksud.so`）与
`libadbroot.so` 从用户已安装的 KernelSU 管理器 APK 里现提取。这些文件在用户设备上使用，
仍按 **GNU General Public License v2.0** 授权。

为便于合规核对，本仓库随附了 KernelSU v3.3.2 的对应源码（与参考版本哈希）：

- `third_party/kernelsu/source/kernel/` —— 完整 LKM 源码（tag `v3.3.2`，commit `fdd2012b…`；
  上游 tarball SHA256 `a4e14f76f04569cc18cb32b8b6b75c3c4613d2964b75ddf19eafa4edeb47e4b3`）
- `third_party/kernelsu/COPYING` —— GPL-2.0 全文
- `third_party/kernelsu/NOTICE` —— 来源、版本、哈希、修改说明

如你需要以其他形式获取对应源码（例如物理介质），自本版本分发之日起**三年内**，
我们可以按不超过实际分发成本的价格提供。联系方式：

- GitHub Issues: <https://github.com/No-World/rootkit/issues>

本承诺依据 GPL-2.0 第 3(b) 条；本仓库同时以第 3(a) 条随附源码。
