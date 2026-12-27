# 从源码构建 KernelSU v3.3.2 LKM

`source/kernel/` 是 KernelSU v3.3.2 的完整 LKM 源码。官方 Release 资产由上游 CI
（DDK）构建；下面是等价的本地方案。

## 依赖

- Linux 构建机（x86_64）
- Android NDK / clang（与目标 KMI 匹配）
- [DDK](https://github.com/5ec1cff/ddk)
- Android 16 / 6.12 KMI（DDK 会下载对应的 GKI 内核树）

## 构建

```bash
cd source/kernel

# 方式 A：DDK
ddk build android16-6.12 "ODIR=$PWD/out" -e CONFIG_KSU=m
llvm-strip -d out/kernelsu.ko

# 方式 B：使用上游脚本
./build-all.sh android16-6.12
```

产物：`kernelsu.ko`（或 `kernelsu-android16-6.12.ko`）。

## 校验

```bash
modinfo kernelsu.ko | grep -E 'vermagic|name|license'
sha256sum kernelsu.ko
```

参考：官方 v3.3.2 资产的 SHA256 为
`88dfa46395894a77bce9faeb617546a602f6b415c919c6253ffe7c8e5946ff85`（472256 B，
strings 含 `welcome to KernelSU version 32767`，`KERNEL_SU_UAPI_VERSION=7`，
具名 UND 符号 242 个）。**本仓库不内置模板**：App 运行期按本机管理器版本从 GitHub Release
（`v<versionName>`）下载或由用户本地导入，见 `docs/07-ksu-332-adaptation.md`。
本地重建因工具链/内核树差异，哈希可能不同，属正常。

## 运行期适配

```bash
# 目标设备上（需能读 kallsyms，或使用离线符号表）
# 注：ksu_template.ko 是 App 按本机管理器版本下载/上传后部署到 /data/local/tmp/rk/ 的模板，
# 不是仓库内置文件。
./ksupatch ksu_template.ko ksu_run.ko
# finit_module 的 uargs：带空格时必须整体作为一个参数（加引号）；
# ml2 也支持多个 argv 自动用空格拼成 uargs。
./ml2 ksu_run.ko "allow_shell=1 force_feature=shell_su_adb_only:0"
```

`force_feature=shell_su_adb_only:0` 是 KernelSU v3.3.1+ 的模块参数
（格式 `name:value`，多条用 `,` 分隔）：`shell_su_adb_only`（默认关、管理器里可开）
开启后 uid 2000 的 `su` 还要能追溯到 adbd / ksu 域的祖先；Shizuku 这类脱离 adbd
的守护进程会被拒，所以加载时强制关掉。
**不要**加 `force_feature=adb_root:1`：那是 `adb root` 开关，与 su 验证无关，
还会把管理器里的开关锁成 forced。

`ksupatch` / `ml2` 的源码在 `tools/`，按 MIT 授权；它们不属于 KernelSU。
