# OpenCode v2.4.5 LoongArch64 移植资料

本仓库保存 OpenCode v2.4.5 在 LoongArch64 上移植的文档、构建脚本和关键 patch。
宿主环境以 **AOSC OS 14 / LoongArch64 3A6000（16K 页）** 为准，完整过程见
[`port.md`](./port.md)。

> 本文中的 `/your/path` 是占位符，请替换为本机实际工作目录。脚本默认以
> `LOONG64_WORKSPACE`（默认为 opencode 源码目录的上一级）推导原生依赖路径；
> 也可以用 `BUN_PTY_LIB`、`ROLLDOWN_BINDING`、`LIGHTNINGCSS_BINDING` 等变量覆盖。

> **重要：本仓库不是可直接构建的 OpenCode 源码树。**
> 当前只包含：
>
> - `port.md`：移植记录、设计说明、验证清单和排错；
> - `script/loong64-setup.sh`：安装/链接 loong64 原生依赖；
> - `script/loong64-build.sh`：构建并打包 CLI；
> - `script/loong64-release.sh`：把归档和 npm 包发布到 GitHub Releases；
> - `script/loong64-nix-0.25.1.patch`：构建 bun-pty 时给 nix 0.25.1 的补丁；
> - `patches/@opentui%2Fcore@0.9.13.patch`：`@opentui/core@0.9.13` 的 loong64
>   指针宽度 / 原生库定位 / FFI 栈参数补丁。
>
> OpenCode 源码本身的移植改动（`build.ts`、`native-arch.ts`、
> `postinstall.mjs`、`pack.ts`、`app-assets.ts`、`ripgrep.ts` 等）尚未作为
> 完整 patch 收进本仓库；只有下面这些脚本不能完成完整移植。源码改动清单见
> `port.md` 的 14.7 节。

---

## 1. 文件结构

```text
opencode-loong64/
├── README.md
├── port.md
├── script/
│   ├── loong64-setup.sh
│   ├── loong64-build.sh
│   ├── loong64-release.sh
│   └── loong64-nix-0.25.1.patch
└── patches/
    └── @opentui%2Fcore@0.9.13.patch
```

这些文件在 OpenCode 源码树中应位于相同的相对路径：

```text
opencode/
├── script/
│   ├── loong64-setup.sh
│   ├── loong64-build.sh
│   ├── loong64-release.sh
│   └── loong64-nix-0.25.1.patch
└── patches/
    └── @opentui%2Fcore@0.9.13.patch
```

---

## 2. 适用环境

最低要求：

| 组件 | 要求 |
| --- | --- |
| CPU / 内核 | LoongArch64，la64v1.0；3A6000 / 3B6000M 或更新；不支持 LASX 的机器不要用 LASX 构建 |
| 构建机 OS | AOSC OS 14（已在 3A6000、16K 页内核上验证） |
| Bun | 1.4.0 loong64 bootstrap，放在 `~/tools/bin/bun`（AOSC 没有 bun 包） |
| Zig | 系统 `/usr/bin/zig` 0.17.1（用于 OpenTUI native） |
| Rust | 系统 `rustc` / `cargo` 1.100+（用于 fff、bun-pty、ripgrep） |
| Node | 26.x（仅 Web UI 构建与 node-gyp） |
| 构建机 glibc | >= 2.36；本机为 2.44 |
| 目标机 glibc | **>= 2.38**（当前产物实测要求，见下） |
| 目标机 ICU | **78.x** |

目标机运行时依赖：

```text
glibc >= 2.38
ICU 78.x        (libicui18n.so.78 / libicuuc.so.78)
libstdc++       (GLIBCXX_3.4.31，parcel-watcher.node)
libz
```

`libopentui.so` 本身是 glibc 2.36；但 `opencode`、`parcel-watcher.node`、
`libfff_c.so` 实际引用 `GLIBC_2.38` 的 `__isoc23_*` 符号。归档不包含 ICU，
复制到其他发行版前请先确认目标机满足上述条件。

---

## 3. 快速开始

### 3.1 准备 OpenCode 源码

先取得与 `port.md` 对应的 OpenCode v2.4.5 源码，并应用完整的 loong64 源码补丁
（本仓库未包含完整 patch，见上文说明）。本机验证基线是 dev 分支
`3809c867fe`（v2.4.5 之后的快照）。

### 3.2 放入脚本和 patch

从本仓库复制到 OpenCode 源码根目录：

```bash
cp -a /your/path/opencode-loong64/script/loong64-* /path/to/opencode/script/
cp -a '/your/path/opencode-loong64/patches/@opentui%2Fcore@0.9.13.patch' \
  /path/to/opencode/patches/
```

确认 `package.json` 的 `patchedDependencies` 包含：

```json
{
  "patchedDependencies": {
    "@opentui/core@0.9.13": "patches/@opentui%2Fcore@0.9.13.patch"
  }
}
```

然后安装依赖：

```bash
cd /path/to/opencode
bun install
# Bun 可能拦截 @parcel/watcher 的 postinstall：
#   bun pm trust @parcel/watcher
```

### 3.3 构建前置原生库

`loong64-setup.sh` 只负责安装和链接，不会从源码构建这些库。需要先准备：

- OpenTUI 的 `libopentui.so`：见 `port.md` 4.5 / 14.2；
- fff v0.10.5 的 `libfff_c.so`：见 14.4；
- bun-pty v0.4.11 的 `librust_pty.so`：见 14.5（nix 补丁用
  `script/loong64-nix-0.25.1.patch`）；
- rolldown 的 `rolldown-binding.linux-loong64-gnu.node`：见 14.8；
- lightningcss 的 `lightningcss.linux-loong64-gnu.node`：见 14.8；
- ripgrep：首版直接使用系统 `/usr/bin/rg` 即可。

默认布局是把所有源码放在同一个工作目录下：

```text
/your/path/
├── opencode/
├── opentui/
├── fff/
├── bun-pty/
├── rolldown/
└── lightningcss/
```

脚本默认用 `LOONG64_WORKSPACE=/your/path`（即 opencode 源码目录的上一级）推导；
如果依赖不在这里，显式设置：

```bash
export LOONG64_WORKSPACE=/your/path
export BUN_PTY_LIB=/your/path/bun-pty/rust-pty/target/release/librust_pty.so
export ROLLDOWN_BINDING=/your/path/rolldown/target/release/rolldown-binding.linux-loong64-gnu.node
export LIGHTNINGCSS_BINDING=/your/path/lightningcss/target/release/liblightningcss_node.so
export OPENTUI_LOONG64_LIB=/your/path/opentui/packages/native/lib/loongarch64-linux/libopentui.so
export FFF_LOONG64_LIB=/your/path/fff/target/release/libfff_c.so
```

### 3.4 一键构建

```bash
cd /path/to/opencode
bash script/loong64-build.sh
```

默认会：

1. 检查是否在 LoongArch64 主机上；
2. 找到 `~/tools/bin/bun`（或 PATH 中的 bun）；
3. 设置 `LOONG64_WORKSPACE`、`OPENTUI_LOONG64_LIB`、`FFF_LOONG64_LIB`；
4. 执行 `script/loong64-setup.sh`；
5. 构建内嵌 Web UI；
6. 编译 CLI；
7. 生成归档和 npm 包。

只要 CLI、不要 Web UI：

```bash
LOONG64_WEB_UI=0 bash script/loong64-build.sh
```

可覆盖的变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `OPENCODE_VERSION` | `<package.json version>-loong64.1` | build 与 pack 必须一致 |
| `OPENCODE_CHANNEL` | `dev` | dev channel 会生成 `*.map` |
| `OPENCODE_RIPGREP_BIN` | `/usr/bin/rg` | loong64 本地 rg |
| `LOONG64_WEB_UI` | `1` | 设为 `0` 跳过 Web UI |
| `LOONG64_WORKSPACE` | opencode 源码目录的上一级 | 原生依赖根目录 |
| `BUN_PTY_LIB` | `$LOONG64_WORKSPACE/bun-pty/.../librust_pty.so` | bun-pty sidecar |
| `ROLLDOWN_BINDING` | `$LOONG64_WORKSPACE/rolldown/...node` | Vite/Web UI |
| `LIGHTNINGCSS_BINDING` | `$LOONG64_WORKSPACE/lightningcss/...so` | CSS 处理 |
| `OPENTUI_LOONG64_LIB` | `$LOONG64_WORKSPACE/opentui/.../libopentui.so` | build 时嵌入的 OpenTUI 库 |
| `FFF_LOONG64_LIB` | `$LOONG64_WORKSPACE/fff/.../libfff_c.so` | build 时嵌入的 fff 库 |
| `PARCEL_WATCHER_LOONG64_NODE` | `<opencode>/packages/core/node_modules/...` | 可选，覆盖 watcher sidecar |

### 3.5 手动等价命令

```bash
cd /path/to/opencode
export PATH="$HOME/tools/bin:$PATH"
export OPENCODE_BUN_BOOTSTRAP=1
export OPENCODE_CHANNEL=dev
export OPENCODE_VERSION=2.4.5-loong64.1
export OPENCODE_RIPGREP_BIN=/usr/bin/rg
export LOONG64_WORKSPACE=/your/path
export OPENTUI_LOONG64_LIB="$LOONG64_WORKSPACE/opentui/packages/native/lib/loongarch64-linux/libopentui.so"
export FFF_LOONG64_LIB="$LOONG64_WORKSPACE/fff/target/release/libfff_c.so"

bash script/loong64-setup.sh
bun run --cwd packages/cli build --skip-install
bun run --cwd packages/cli pack
```

---

## 4. 产物

```text
packages/cli/dist/cli-linux-loong64/bin/
├── opencode
├── libopentui.so
├── parcel-watcher.node
└── libfff_c.so
```

dev channel 还会生成 `index.js.map`、`claude-folder-worker.js.map`、
`photon-worker.js.map`，并被打进归档和 npm 包。发布版建议在 `pack.ts` /
`postinstall.mjs` 中过滤 `*.map`。

归档与 npm 包：

```text
dist/archives/opencode-linux-loong64.tar.gz
dist/npm/opencode-cli-linux-loong64-<version>.tgz
dist/npm/opencode-cli-<version>.tgz
```

> 4 个文件（主程序 + 3 个 sidecar）必须放在同一目录；
> 它们按 `path.dirname(process.execPath)` 加载，单独拷贝 `opencode` 会丢失
> TUI、文件监听和文件搜索能力。

### 4.1 发布到 GitHub Releases

归档约 100 MB，超过 GitHub 普通 Git 仓库的单文件 100 MB 上限，而且大文件会永久
留在 Git 历史里。因此**发布到 GitHub Release 的 assets，不要提交进 Git**。

准备一个 fine-grained PAT：只授权 `xiangzhai/opencode-loong64`，权限选
**Contents: Read and write**。然后从源码树（或本仓库）运行：

```bash
cd /path/to/opencode
GITHUB_TOKEN=<pat> bash script/loong64-release.sh v2.4.5-loong64.1
```

脚本会：

1. 收集 `dist/archives/opencode-linux-loong64.tar.gz` 和 `dist/npm/*.tgz`；
2. 生成 `SHA256SUMS`；
3. 按 tag 创建 Release（已存在则复用）并上传/覆盖同名 asset；
4. 打印每个 asset 的下载地址。

也可以显式指定要上传的文件、仓库或先做一次试运行：

```bash
# 只上传归档
GITHUB_TOKEN=<pat> bash script/loong64-release.sh v2.4.5-loong64.1 \
  dist/archives/opencode-linux-loong64.tar.gz

# 发布到 fork 或别的仓库
GITHUB_REPOSITORY=<owner>/<repo> GITHUB_TOKEN=<pat> \
  bash script/loong64-release.sh v2.4.5-loong64.1

# 先看会传什么，不访问网络
DRY_RUN=1 bash script/loong64-release.sh v2.4.5-loong64.1
```

asset 名称不带版本号，因此发布后可以用稳定地址下载最新版：

```text
https://github.com/xiangzhai/opencode-loong64/releases/latest/download/opencode-linux-loong64.tar.gz
https://github.com/xiangzhai/opencode-loong64/releases/latest/download/SHA256SUMS
```

发布后自检：

```bash
curl -fsSL https://github.com/xiangzhai/opencode-loong64/releases/latest/download/SHA256SUMS | \
  grep opencode-linux-loong64.tar.gz
```

注意事项：

- 上传 100 MB 左右的文件，网络不通时按需使用 `proxychains4`；
- 当前 dev channel 会把 `*.map`（约 66 MB）打进归档和 npm 包，发布前建议按
  `port.md` 12.2 第 6 条过滤；
- 不想用脚本时，也可以用 `gh release create <tag> <files...>`；AOSC OS 没有
  `gh` 软件包，需要手动安装官方静态二进制或改用上面的 API 脚本。

---

## 5. 验证

```bash
BIN=packages/cli/dist/cli-linux-loong64/bin/opencode
"$BIN" --version
"$BIN" --help >/dev/null

LC_ALL=C objdump -T "$BIN" | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1
LC_ALL=C readelf -d "$BIN" | grep NEEDED
```

更完整的验收脚本见 `port.md` 附录 B。

TUI 冒烟测试：

```bash
BIN="$HOME/opencode-loong64/opencode"
HOME=/tmp/ochome TERM=xterm-256color \
  timeout 20 script -qec "$BIN --standalone /tmp" /tmp/tui.log
```

---

## 6. 当前限制

- 本仓库目前只有文档、构建脚本和一个 `@opentui/core` patch；OpenCode 源码的
  完整移植 patch 尚未发布。
- 脚本默认按 `LOONG64_WORKSPACE`（opencode 源码目录的上一级）推导路径；如果
  fff、bun-pty、rolldown、lightningcss 不在这个布局下，需要显式设置
  `LOONG64_WORKSPACE`、`BUN_PTY_LIB`、`ROLLDOWN_BINDING`、`LIGHTNINGCSS_BINDING`、
  `OPENTUI_LOONG64_LIB`、`FFF_LOONG64_LIB`，否则会报找不到 sidecar。
- 产物实际要求 **glibc >= 2.38 + ICU 78**；Debian 13、Ubuntu 24.04 等
  ICU < 78 的发行版不能直接运行。
- Web UI 依赖从源码构建的 rolldown / lightningcss；没有绑定时 `app-assets.ts`
  会自动退化为“无 Web UI 的 CLI”。
- 持久 PTY、Iroh、Node SEA（`build:node`）和 Desktop 未移植。
- `oxlint` 没有 loong64 原生绑定，`bun run check` / `lint:changed` 暂不可用。

---

## 7. 相关文档

- [`port.md`](./port.md)：完整移植记录。
- `port.md` 0.2：运行时依赖与产物校验。
- `port.md` 14.3：`@opentui/core` patch 与 FFI 栈参数 bug。
- `port.md` 14.7：OpenCode 源码补丁清单。
- `port.md` 附录 B：产物验收脚本。
