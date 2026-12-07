# OpenCode v2.4.5 LoongArch64 本机移植文档

> 目标：在 LoongArch64（LoongArch，LP64D，glibc）Linux 主机上，从源码构建并运行
> OpenCode v2.4.5 的 CLI/TUI，包含 JavaScript JIT、文件监听、内嵌 Web UI、
> 终端 PTY、文件搜索（fff/ripgrep）等原生能力。
>
> 注：文中的 `/your/path` 是占位符，请替换为本机实际工作目录。
>
> 本文档基于 2026-12 的 `dev` 分支（v2.4.5）编写，参考仓库：
>
> - `phorcys/opencode-loong64`（`loong64-runtime-fixes`、`loong64-v1.18.15`）
> - `phorcys/bun-loong64`（`bun-loong64`、`claude/loong64-1.4.0-dev`）
> - `phorcys/WebKit-loong64-bun`（`loong64jit`）
> - `phorcys/opentui-loong64`（`loong64-v0.4.5`）
> - `phorcys/zig-loong64-bun`（`zig-bun-loong64`）

## 目录

- 0. 结论与快速开始
  - 0.1 本机环境
  - 0.2 产物、运行时依赖与校验
  - 0.3 仍未完成
  - 0.4 原始可行性结论（仅供参考）
- 1. 版本与参考基线
- 2. 总体架构与依赖关系
- 3. 环境准备
- 4. Zig 0.17.1
- 5. 构建 Bun
- 6. 构建 OpenTUI（历史方案，当前见 14.2/14.3）
- 7. 第三方原生依赖
- 8. OpenCode 补丁
- 9. 构建 OpenCode（当前见 14.10）
- 10. 验证清单
- 11. 常见问题排查
- 12. 限制与后续工作
- 13. 参考命令速查
- 14. 复现步骤（当前有效路径）
- 附录 A：参考分支的关键改动索引
- 附录 B：产物验收脚本
- 附录 C：版本差异

> **阅读指南**：要构建/复现，直接读 **0、14**；要理解补丁，读 **14.3/14.7、2、5.6**。
> 第 1–13 节是最初的可行性分析，其中第 6、9 节的部分步骤已被第 14 节取代。

---

## 0. 结论与快速开始（2026-12-05 初版，2026-12-07 复核）

> 本节汇总已经在本机跑通的结果和运行时要求；第 1–13 节、0.4 保留最初的可行性分析，
> 个别细节与实际实现不同之处以本节和第 14 节为准。

### 0.1 本机环境（AOSC OS 14.0.3）

```text
CPU/内核  LoongArch64 3A6000，16K 页，Linux 7.1.13-aosc-main-16k
glibc     2.44（构建机）
GCC       16.2.0（默认 C23；这会影响产物要求的 glibc，见 0.2）
Zig       0.17.1（AOSC 原生 /usr/bin/zig）
Rust      1.100.0（AOSC 原生 /usr/bin/{rustc,cargo}）
Node      26.14.0（仅用于 Web UI 构建与 node-gyp）
Bun       1.4.0 loong64（phorcys/bun-loong64 预编译包，bootstrap）
```

除 Bun/WebKit 预编译包外，其余原生组件都在本机用原生 loong64 工具链构建，
**没有使用 box64 / latx / qemu 等 x86_64 二进制翻译**。

### 0.2 产物、运行时依赖与校验

#### 构建输出目录

```text
/your/path/opencode/packages/cli/dist/cli-linux-loong64/bin/
├── opencode              161 MB   LoongArch ELF（内嵌 Web UI）
├── libopentui.so          32 MB   LoongArch ELF
├── parcel-watcher.node   669 KB   LoongArch ELF
├── libfff_c.so           9.9 MB   LoongArch ELF
├── index.js.map           63 MB   dev channel source map（可选）
├── claude-folder-worker.js.map
└── photon-worker.js.map
```

> `.map` 由 `OPENCODE_CHANNEL=dev` 时的 `sourcemap` 设置生成，当前会被
> `pack.ts` 一起打进归档和 npm 包。发布版建议在打包时过滤 `*.map`（见 8.3 / 12.2）。

直接运行：

```bash
/your/path/opencode/packages/cli/dist/cli-linux-loong64/bin/opencode --version
# opencode v2.4.5-loong64.1
```

> **必须整个目录一起使用**：`libopentui.so`、`parcel-watcher.node`、
> `libfff_c.so` 是按 `path.dirname(process.execPath)` 从主程序同目录加载的
> sidecar。只拷贝 `opencode` 单个文件会丢失 TUI、文件监听和文件搜索能力。

#### 可分发归档（推荐复制到其他机器/长期保存）

```text
/your/path/opencode/dist/archives/opencode-linux-loong64.tar.gz             104 MB
/your/path/opencode/dist/npm/opencode-cli-linux-loong64-2.4.5-loong64.1.tgz 103 MB
/your/path/opencode/dist/npm/opencode-cli-2.4.5-loong64.1.tgz               3.1 KB
```

> 归档只包含 `opencode` 和 3 个 sidecar（以及 dev channel 的 `.map`），**不包含 ICU**。
> 复制到其他机器前先确认目标机满足下面的运行时依赖。

解包到固定目录并运行：

```bash
mkdir -p ~/opencode-loong64
tar xzf /your/path/opencode/dist/archives/opencode-linux-loong64.tar.gz \
  -C ~/opencode-loong64
~/opencode-loong64/opencode --version
# opencode v2.4.5-loong64.1
```

#### 运行时依赖（重要）

`opencode` 是动态链接的，目标机必须满足：

| 依赖 | 要求 | 说明 |
| --- | --- | --- |
| glibc | **>= 2.38** | 实测 `opencode`、`parcel-watcher.node`、`libfff_c.so` 引用 `GLIBC_2.38`（`__isoc23_*`）；只有 `libopentui.so` 是 2.36 |
| ICU | **78.x** | `NEEDED libicui18n.so.78` / `libicuuc.so.78`；归档不带 ICU |
| libstdc++ | **GLIBCXX_3.4.31** | `parcel-watcher.node` |
| libz | 1.x | `libfff_c.so` |

检查命令：

```bash
BIN=/your/path/opencode/packages/cli/dist/cli-linux-loong64/bin
objdump -T "$BIN/opencode" | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1
LC_ALL=C readelf -d "$BIN/opencode" | grep NEEDED
```

> 目前只在 AOSC 14（glibc 2.44、ICU 78.3）上验证。Debian 13、Ubuntu 24.04
> 等 ICU < 78 的发行版不能直接运行；要扩大分发范围，需静态链接 ICU 或随包
> 附带 ICU 78 并设置 rpath/LD_LIBRARY_PATH。若确实要支持 glibc 2.36，C/C++
> 组件需用 `-std=gnu17`/`-std=gnu++17` 重新构建，见 5.6/7.1。

#### 产物校验

```bash
file /your/path/opencode/packages/cli/dist/cli-linux-loong64/bin/opencode
# ELF 64-bit LSB executable, LoongArch ...

LC_ALL=C readelf -h /your/path/opencode/packages/cli/dist/cli-linux-loong64/bin/opencode \
  | grep Machine
# Machine: LoongArch
```

验证结果：

| 项目 | 结果 |
| --- | --- |
| `opencode --version` | `opencode v2.4.5-loong64.1` |
| `opencode --help` | 正常 |
| TUI（`opencode --standalone <dir>`） | OpenTUI 原生库加载成功，界面、输入框、状态栏、session 迁移均正常 |
| Web UI（`opencode serve` + `GET /`） | 200，返回内嵌 `index.html`（约 9.8 KB） |
| TUI 输入并提交提示词 | 已修复 loong64 FFI 栈参数问题；`hi` 和 Markdown 回复均不再崩溃 |
| `NativeArch.verify` | 内嵌 4 个 ELF 均为 loong64（258），无 x64/arm64 片段 |
| npm 安装流程 | postinstall 把主程序 + 3 个 sidecar（dev 构建还会带 `.map`）一起装入 `bin/`，`--version` 正常 |
| bundle 内嵌 `bun-pty` | loong64 `librust_pty.so`，不是 x86_64 预编译 |
| 文件搜索 fff | 使用 v0.10.5 `libfff_c.so` sidecar |
| ripgrep | 首版使用系统 `rg` 15.1.0（`OPENCODE_RIPGREP_BIN=/usr/bin/rg`） |
| 文件监听 | `@parcel/watcher` 2.5.1 本机 node-gyp 构建 |
| 运行时依赖 | glibc >= 2.38、ICU 78.x、GLIBCXX_3.4.31、libz；详见上表 |

### 0.3 仍未完成

| 项目 | 现状 |
| --- | --- |
| FFmpeg 视频解码 | OpenTUI 用 `-Dvideo=false` 构建，暂时没有视频，TUI 主体不受影响 |
| `build:node`（Node SEA） | 未移植，需要 node-pty/ffi-rs/iroh/@opencode/pty 的 loong64 资产 |
| 持久 PTY / Iroh | 无 loong64 包，运行时按原有逻辑降级 |
| Desktop（Electron） | Electron 无 loong64，不在范围 |
| 开发校验工具 | `oxlint` 没有 loong64 原生绑定，`bun run check` / `lint:changed` 暂不可用；不影响构建与运行，CI 校验需要在 x64 runner 或自行构建 oxlint |

### 0.4 原始可行性结论（仅供参考）

移植是可行的，但 **不能直接照搬参考分支**，因为参考分支对应的是 V1 版本线
（opencode 1.15.x / 1.18.x、opentui 0.4.5、bun 1.3.14/1.4.0），而 v2.4.5 已经换成：

| 组件 | v2.4.5 要求 | 参考分支实际 | 处理方式 |
| --- | --- | --- | --- |
| OpenCode | 2.4.5 | 1.18.15 | 按 14.3/14.7 移植 V1 的 LoongArch64 运行时补丁 |
| Bun | packageManager `bun@1.4.4` | `bun-loong64` = 1.3.14；`claude/loong64-1.4.0-dev` = 1.4.0 | 先用 1.4.0 分支落地，或把补丁 rebase 到 1.4.4 |
| JavaScriptCore | Bun 内置 | WebKit `loong64jit` + 预编译包 | 使用 phorcys 的 `la64v1.0` 预编译 WebKit |
| OpenTUI | `@opentui/core@0.9.13` | `loong64-v0.4.5` = 0.4.5 | 以 0.4.5 补丁为模板，移植到 0.9.13 |
| Zig | OpenTUI 0.9.13 要求 `0.17.1` | AOSC 仓库原生提供 0.17.1 | 直接用 `/usr/bin/zig`，无需自行构建 |
| FFmpeg | OpenTUI 原生视频依赖 9.0.2 | 0.4.5 无 FFmpeg | 增加 loongarch64-linux 目标；首版可 `-Dvideo=false` |
| 其余原生包 | parcel-watcher / fff / bun-pty / ripgrep | 参考分支已处理其中大部分 | 逐一源码构建并作为 sidecar 打包 |

**建议的第一次落地路径（历史建议；实际落地见第 14 节）：**

1. 用 `bun-loong64` 的 1.4.0 预编译发行包作为 bootstrap bun。
2. 使用 AOSC 仓库原生的 Zig 0.17.1（`oma install zig`，已装则为 `/usr/bin/zig`）。
3. 构建 opentui 0.9.13 的 `loongarch64-linux` 原生库。
4. 源码构建 parcel-watcher、fff、bun-pty，准备 loong64 版 ripgrep。
5. 给 opencode v2.4.5 打上“构建目标 + sidecar 注入 + 打包”补丁。
6. 用第 1 步的 bun 执行 `Bun.build --compile --target=bun-linux-loong64`。
7. 按第 10 节逐项验证；确认稳定后，再把 bun 补丁升级到 1.4.4。

---

## 1. 版本与参考基线

### 1.1 本仓库

```text
OpenCode 2.4.5
  bun.lock / packageManager：bun@1.4.4
  @opentui/core：0.9.13（根 package.json catalog）
  vite：8.2.4（packages/app）
  esbuild：0.25.12 / 0.28.1 / 0.28.2（bun.lock；根依赖为 0.28.2）
  rollup：4.62.4（bun.lock）
  @tailwindcss/oxide：4.3.3
  @parcel/watcher：2.5.1
  @ff-labs/fff-bun：0.10.5
  bun-pty：0.4.11
  ripgrep：16.0.0（首版用系统 15.1.0）
  Zod / Effect / SolidJS 等纯 JS 依赖不需要移植
```

### 1.2 参考分支对应关系

```text
refs/heads/loong64-runtime-fixes   e484add458e1b324d712c7d89fdace04ee67b991
refs/heads/loong64-v1.18.15        a6c2ea5cf57f3d13d3d479d56cbdfde3c2457803
refs/heads/loong64-dev             347526e9fdd9d81e7130c493809b5c82f4924240 （1.17.13）

bun-loong64                         94eb57b4be494cfd61f13e768451e97897d7de58 （1.3.14）
claude/loong64-1.4.0-dev            0cf15662883213a90210c6c0fc3b8a532523bca3 （1.4.0）
WebKit loong64jit                   b3ff33d349ed1848cfe3b5e97051d7df739fcb19
opentui loong64-v0.4.5              7aa4b3764c35f8fb0a1ef2def2c67ad2781c58dd
zig zig-bun-loong64                 121046afa5d1a4a783207d51db5a8e02666ade19 （Zig 0.15.2）
```

`loong64-v1.18.15` 是参考价值最高的一支：它已经包含完整的
`script/loong64-setup.sh`、`packages/opencode/script/build.ts` 的 sidecar 注入、
`postinstall` 多文件拷贝、watcher 的 sidecar 回退、`index.ts` 提前加载 `@opentui/core`
等改动。v2.4.5 的移植应以此为基础做“目录/API 迁移”，而不是重新发明。

---

## 2. 总体架构与依赖关系

```text
                    ┌──────────────────────────────┐
                    │  Zig 0.17.1 (loongarch64)     │
                    └──────────────┬───────────────┘
                                   │ 编译
              ┌────────────────────┴────────────────────┐
              │                                         │
   ┌──────────▼──────────┐                   ┌──────────▼──────────┐
   │ OpenTUI native      │                   │ Bun (Rust + Zig +    │
   │ libopentui.so       │                   │ C++ + JSC)           │
   └──────────┬──────────┘                   └──────────┬──────────┘
              │                                         │ 链接
              │                              ┌──────────▼──────────┐
              │                              │ WebKit/JSC 预编译     │
              │                              │ loong64jit + ICU     │
              │                              └──────────┬──────────┘
              │                                         │
              │                              ┌──────────▼──────────┐
              │                              │ bun runtime 1.4.x    │
              │                              └──────────┬──────────┘
              │                                         │ bun build --compile
              └────────────────────┬────────────────────┘
                                   │
                     ┌─────────────▼───────────────┐
                     │ opencode-linux-loong64       │
                     │ bin/opencode                 │
                     │ bin/libopentui.so            │
                     │ bin/parcel-watcher.node      │
                     │ bin/libfff_c.so              │
                     └─────────────┬───────────────┘
                                   │ 依赖
                     ┌─────────────▼───────────────┐
                     │ Web UI (vite/tailwind)       │
                     │ 纯 JS/WASM，无需额外移植      │
                     └─────────────────────────────┘
```

关键点：

- **Bun 是唯一需要 JSC JIT 的运行时**；opencode 本身是 `bun build --compile` 的产物。
- **OpenTUI 是 Zig 原生库**，通过 `bun:ffi` 调用；它的 FFI 指针宽度必须是 8 字节。
- **parcel-watcher、fff、bun-pty、ripgrep** 是独立原生组件，必须为 loong64 单独编译。
- **Web UI** 由 Vite 构建，但需要 loong64 版 esbuild/rollup；tailwind 使用 WASM 版 oxide。
- **Node SEA 产物（`build:node`）暂不作为第一目标**：它还需要 node-pty、ffi-rs、
  iroh、@opencode/pty 的 loong64 构建，Bun 产物跑通后再考虑。

---

## 3. 环境准备

以下以 AOSC OS 14 / LoongArch64 3A6000（16K 页内核）为例；Debian/麒麟等发行版
只需替换包管理器命令。

### 3.1 系统与基础工具

AOSC OS 使用 `oma`；Debian/麒麟等把 `oma` 换成对应的包管理器：

```bash
sudo oma install \
  build-essential clang lld llvm-22 llvm-22-dev libclang-22-dev liblld-22-dev \
  cmake ninja-build python3 pkg-config git curl wget xz-utils zstd tar unzip \
  libicu-dev icu-devtools nodejs npm rustc cargo \
  libx11-dev libxcb1-dev libxkbcommon-dev libwayland-dev
```

要求：

- `clang` / `llvm-config` 为 22.x（Bun 1.4.x 构建系统要求 LLVM 22）。
- 构建机：`glibc >= 2.36`（LoongArch64 基线；Bun 的 `workaround-missing-symbols.cpp`
  以 `GLIBC_2.36` 为基准）。本机为 2.44。
- 产物运行：当前产物实际要求 **glibc >= 2.38 + ICU 78.x**（见 0.2；只有
  `libopentui.so` 是 2.36）。
- `cmake >= 3.20`、`ninja`。
- `python3`（node-gyp）、`node >= 24`（仅 Web UI 构建辅助；Bun 构建本身不依赖 Node）。
- `tar` 需要支持 `--zstd`（用于 WebKit 预编译包）。

本机参考版本：

```text
clang 22.1.8
LLVM 22
node v26.14.0
npm 11.21.3
Python 3.14.10
ICU 78.3
```

### 3.2 Rust（源码构建 fff / bun-pty / ripgrep）

AOSC OS 14 同样**原生提供 Rust 工具链**，直接安装即可，不需要 rustup 或自建 toolchain：

```bash
sudo oma install rustc        # 已安装时跳过
/usr/bin/rustc --version      # rustc 1.100.0
/usr/bin/cargo --version      # cargo 1.100.0
```

fff / bun-pty / ripgrep 都是普通 Rust 项目，系统稳定版 Rust 1.100.0 已能直接构建
（本机已用它完成 `fff-c v0.10.5` 的 release 构建）。仓库里的 `rust-toolchain.toml`
要求 `stable`，与系统版本一致，因此无需 `rustup`。

> 早期 `~/tools/pkg/usr/bin/{rustc,cargo}` 只是从 AOSC 包中解出来的副本，
> 与 `/usr/bin/{rustc,cargo}` 的 md5 完全相同（`f5661a2daac204c9287fd6f8f6595193`），
> 现已冗余。请直接使用 `/usr/bin/cargo`，不要把它放在 PATH 前面。
>
> 只有在需要构建 Bun 源码本身时，才需要按 Bun 的 `rust-toolchain.toml`
> 安装对应 nightly（见第 5 节）；移植 opencode/opentui/fff/bun-pty 不需要。

### 3.3 bootstrap Bun（AOSC 没有 bun 包）

AOSC OS 没有 `bun` 包，LoongArch64 也没有官方 Bun 发行版，因此仍需 phorcys 的
预编译包作为 bootstrap。本机的固定位置是 `~/tools/bin/bun`：

```bash
mkdir -p ~/tools/bin && cd /tmp
curl -fLO https://github.com/phorcys/bun-loong64/releases/download/\
bun-loong64-1.4.0-la64v1.0/bun-linux-loong64-1.4.0-la64v1.0.tar.gz
tar xzf bun-linux-loong64-1.4.0-la64v1.0.tar.gz
install -m755 bun-linux-loong64/bin/bun ~/tools/bin/bun
export PATH="$HOME/tools/bin:$PATH"
bun --version
# 1.4.0
bun -e 'console.log(process.arch, process.platform, Bun.version)'
# loong64 linux 1.4.0
```

该预编译包的关键参数（来自 release README）：

```text
Bun.revision: 0cf1566288
WebKit prebuilt: webkit-loong64jit-prebuilt-c9ad5813fd23-loong64-563a3c9024c2-la64v1.0-mcmodel-medium
JIT/DFG/FTL: enabled
LASX: none
la64v1.1 AM* .b/.h atomics: none (-march=la64v1.0)
Runs on: Loongson-3B6000M (LA364) and newer
```

实测 `bun build --compile --target=bun-linux-loong64` 可用：

```bash
printf 'console.log("hello", process.arch, Bun.version)\n' > /tmp/hello.ts
bun build --compile --target=bun-linux-loong64 /tmp/hello.ts --outfile /tmp/hello
file /tmp/hello
# ELF 64-bit LSB executable, LoongArch, ...
/tmp/hello
# hello loong64 1.4.0
```

如果 `bun --version` 报 JIT/段错误，先检查 `/proc/cpuinfo` 的 `isa` 是否包含
`lsx`，并确认内核没有开启不兼容的 `LASX` 强制开关。参考构建使用
`-march=la64v1.0`（3A6000/3B6000M 级别，禁用 v1.1 AM* 原子指令）和
`HWY_DISABLED_TARGETS`（禁用 Highway LASX）。

### 3.4 本机已实测通过的部分（2026-12-05，LoongArch64 3A6000）

| 项目 | 结果 |
| --- | --- |
| `bun-linux-loong64-1.4.0-la64v1.0` | `bun 1.4.0`，`process.arch=loong64`，JIT/DFG/FTL 可用 |
| `bun build --compile --target=bun-linux-loong64` | 生成 LoongArch ELF，可运行 |
| Zig 0.17.1（AOSC 原生） | OpenTUI 0.9.13 原生库构建成功 |
| Rust 1.100.0（AOSC 原生） | fff / bun-pty / lightningcss 构建成功 |
| `@opentui/core@0.9.13` + loong64 `libopentui.so` | TUI 正常渲染 |
| `@parcel/watcher@2.5.1` | `node-gyp rebuild` 成功，生成 LoongArch `watcher.node` |
| fff `v0.10.5` | `libfff_c.so` 生成成功，C ABI 与 `@ff-labs/fff-bun@0.10.5` 对齐 |
| bun-pty `v0.4.11` + nix 补丁 | `librust_pty.so` 生成成功 |
| `@esbuild/linux-loong64` | esbuild 自动下载原生二进制，可用 |
| `@rollup/rollup-linux-loong64-gnu@4.62.4` | 可加载，`VERSION` 正常 |
| lightningcss 原生绑定 | 从源码构建，`transform` 正常 |
| rolldown 原生绑定 | 官方无 loong64 包；已从源码构建 v1.2.5 的 `rolldown_binding` |
| opencode CLI/TUI | 已构建、打包、运行通过 |

仍需额外处理：FFmpeg 视频（可选）、Node SEA 构建（未移植）、oxlint 的 loong64
原生绑定（只影响开发校验）。

---

## 4. Zig 0.17.1（AOSC OS 已原生提供）

### 4.1 直接用系统 Zig，不需要自己维护

AOSC OS 14 的仓库已经提供 **Zig 0.17.1 的 loongarch64 原生包**，版本与
OpenTUI 0.9.13 的要求完全一致：

```bash
$ oma list | grep '^zig'
zig/stable,now 0.17.1 loongarch64 [installed]
$ /usr/bin/zig version
0.17.1
$ grep minimum_zig_version /your/path/opentui/packages/native/build.zig.zon
.minimum_zig_version = "0.17.1",
```

因此**不要再从源码构建或单独维护一份 Zig**，直接使用 `/usr/bin/zig` 即可：

```bash
export PATH="/usr/bin:$PATH"   # 确保用到系统 zig
zig version                   # 0.17.1
```

> 注意：`~/tools/pkg/usr/bin/zig` 只是早期从 AOSC 的 zig 包里解出来的副本
> （与 `/usr/bin/zig` 的 md5 完全相同：`4682379f109c91afdd14d64518fb1259`），
> 现在已经冗余。不要再把它放在 PATH 前面，也不要再执行 4.4 的源码构建，
> 除非目标发行版确实没有 0.17.1。

### 4.2 为什么不能用参考分支的 Zig

`zig-loong64-bun` 的 `CMakeLists.txt` 固定为 **0.15.2**，而 OpenTUI 0.9.13 要求 0.17.1：

```cmake
set(ZIG_VERSION_MAJOR 0)
set(ZIG_VERSION_MINOR 15)
set(ZIG_VERSION_PATCH 2)
```

所以参考分支的 Zig 二进制不能直接用于 OpenTUI 0.9.13。它仍然有参考价值：
“Fix LoongArch64 Zig C backend runtime issues” 涉及 `lib/compiler_rt/common.zig`
（f16）、`lib/std/debug.zig`（栈回溯）、`lib/std/dynamic_library.zig`、
`lib/std/os/linux/loongarch64.zig` 等；这些修复在系统 0.17.1 上目前**没有复现**，
无需移植。

### 4.3 0.17.1 在 LoongArch64 上的已知问题：translate-c 缺少架构宏

`zig cc` / 真正的 C 编译会正确定义 LoongArch64 宏，但 `zig translate-c` 不会。
于是 glibc 的 `loongarch-linux-gnu/bits/wordsize.h` 直接报错：

```text
error: unsupported ABI
# error unsupported ABI
```

OpenTUI 的 `build.zig` 会用 `addTranslateC` 翻译 `miniaudio.h`、`yoga-bridge.h`、
`include/opentui.h`，因此必须给这三处补上架构宏（仅 loongarch64 生效）：

```zig
// packages/native/build.zig
fn addLoongArchTranslateCMacros(translate: anytype, target: std.Build.ResolvedTarget) void {
    if (target.result.cpu.arch != .loongarch64) return;
    translate.defineCMacro("__loongarch_grlen", "64");
    translate.defineCMacro("__loongarch_frlen", "64");
    translate.defineCMacro("__loongarch_double_float", "1");
    translate.defineCMacro("__loongarch_hard_float", "1");
    translate.defineCMacro("__loongarch_lp64", "1");
}
```

并分别在 `miniaudio_translate`、`yoga_translate`、`addContextABIHeader` 的
`addTranslateC(...)` 之后调用。这是 Zig 0.17.1 的缺陷，与 AOSC 打包无关；
上游修复后可删除该补丁。

### 4.4 可选：发行版没有 0.17.1 时才从源码构建

```bash
mkdir -p /your/path && cd /your/path
curl -fLO https://ziglang.org/download/0.17.1/zig-0.17.1.tar.xz
tar xf zig-0.17.1.tar.xz && cd zig-0.17.1
cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH=/usr/lib/llvm-22 -DZIG_SHARED_LLVM=ON
cmake --build build -j"$(nproc)"
sudo cmake --install build --prefix /usr/local
```

需要 LLVM 22 + clang + lld 开发包。若运行时报 `Illegal instruction`，用
`-Dcpu=loongarch64`（纯 64 位基线，不含 LSX/LASX）重新编译；需要 LSX 时用
`-Dcpu=generic_la64`（含 LSX，不含 LASX）。不要使用带 LASX 的 `la464`/`la664`
CPU 模型，3A6000 不支持 LASX。

### 4.5 本机已验证的 OpenTUI 原生构建

```bash
cd /your/path/opentui/packages/native
sh scripts/prepare-zig-deps.sh          # 使用仓库内自带的 zig-deps.tar.gz，无需联网
zig build -Doptimize=ReleaseFast -Dvideo=false
```

产物：

```text
packages/native/lib/loongarch64-linux/libopentui.so   # ELF 64-bit LSB shared object, LoongArch
packages/native/lib/loongarch64-linux/libopentui.a
```

`-Dvideo=false` 表示不带 FFmpeg 视频解码；后续需要视频时再为
`loongarch64-linux` 构建 FFmpeg（见 6.3(3)），不影响 TUI 主体功能。

## 5. 构建 Bun（LoongArch64）

### 5.1 选择分支

- **首选**：`claude/loong64-1.4.0-dev`（Rust 重写后的构建系统，已带
  LoongArch64 支持、WebKit 预编译 URL、ICU 交叉处理、TinyCC loongarch64 后端）。
- **备选**：`bun-loong64`（1.3.14），仅当 1.4.0 分支无法满足时回退。

v2.4.5 的 `build.ts` 使用了 `bun install --libc="*"`，而 Bun **1.4.0 尚无
`--libc` 参数**（1.4.4 才加入）。所以有两条路线：

#### 路线 1：用 1.4.0 先落地（推荐首次移植）

在 opencode 的 `packages/cli/script/build.ts` 中，为 loong64 去掉 `--libc`：

```ts
// Bun 1.4.0 没有 --libc；loong64 只支持 glibc。
await $`bun install --os="*" --cpu="*" ${
  process.arch === "loong64" ? "" : `--libc="*"`
} @opentui/core@${pkg.dependencies["@opentui/core"]} @opencode/pty@${pkg.dependencies["@opencode/pty"]}`
```

并在构建时使用 1.4.0 分支的 WebKit 预编译包。

#### 路线 2：对齐 1.4.4（最终目标）

把 `claude/loong64-1.4.0-dev` 的补丁 rebase 到 `bun-v1.4.4`，并同步：

```text
scripts/build/deps/webkit.ts   WEBKIT_VERSION = d6375c72affe0f70222cdcb45012b10f0bf3a9d5
```

1.4.4 的 WebKit 版本与 1.4.0 不同，必须用 **同一 WebKit commit** 重新生成
LoongArch64 预编译包，否则 Bun 的 C++ 绑定会因 JSC 头文件/ABI 不一致而崩溃。

### 5.2 拉取源码

```bash
cd /your/path
git clone -b claude/loong64-1.4.0-dev https://github.com/phorcys/bun-loong64.git bun
git clone -b zig-bun-loong64 https://github.com/phorcys/zig-loong64-bun.git zig-loong64
git clone -b loong64jit https://github.com/phorcys/WebKit-loong64-bun.git WebKit-loong64
```

### 5.3 获取 WebKit 预编译包

参考代码中的 URL：

```text
https://github.com/phorcys/WebKit-loong64-bun/releases/download/
  webkit-loong64jit-prebuilt-c9ad5813fd23-loong64-563a3c9024c2-la64v1.0-mcmodel-medium/
  bun-webkit-linux-loongarch64-la64v1.0.tar.zst
```

> 注意：参考分支 `scripts/build/deps/webkit.ts` 里写的是
> `bun-webkit-linux-loongarch64.tar.zst`（少了 `-la64v1.0`），实际 release
> 资产名带 `-la64v1.0`，需要修正，否则下载 404。
>
> 预编译包解压后约 1.1GB（`libJavaScriptCore.a` 单个文件就约 1.1GB），
> 建议准备至少 15–20GB 空闲磁盘和 8GB 以上内存用于链接。
>
> 预编译包特性：LoongArch64 v1.0、`-mcmodel=medium`、非 LTO、非 ASAN。
> 因此 Bun 构建必须使用 `release`（非 LTO）配置：
>
> ```bash
> bun run build:release --build-dir=build/release-la64v10
> ```

### 5.4 ICU

本地 loong64 原生构建直接链接系统 ICU（`-licudata -licui18n -licuuc`）。
参考 `scripts/build/deps/webkit.ts` 的分支：

```ts
if ((cfg.webkit === "local" || (cfg.linux && cfg.loongarch64 && cfg.webkit === "prebuilt")) &&
    cfg.abi !== "android" &&
    !(cfg.linux && cfg.loongarch64 && cfg.crossTarget !== undefined)) {
  libs.push("-licudata", "-licui18n", "-licuuc");
}
```

要求系统 ICU 为 **78.3**（本机 `/usr/include/unicode/uvernum.h` 已确认）。
如果需要交叉/自定义 ICU，使用：

```bash
export BUN_LOONGARCH64_ICU_ROOT=$HOME/icu-loongarch64/install
```

参考布局：`build/icu-loongarch64-gnu/install/{include,lib}`。

### 5.5 构建

```bash
cd /your/path/bun
export PATH="/your/path/zig-loong64:$PATH"   # Bun 构建使用 zig-loong64（0.15.2 fork），不要用系统 0.17.1
export BUN_DEBUG_QUIET_LOGS=1

# 1.4.0 分支的构建入口
bun run build:release --build-dir=build/release-la64v10 -j"$(nproc)"
```

产物：

```text
build/release-la64v10/bun
```

冒烟测试：

```bash
build/release-la64v10/bun --version
build/release-la64v10/bun -e '
  const t = process.hrtime.bigint();
  let x = 0;
  for (let i = 0; i < 1e7; i++) x += i % 7;
  console.log(process.arch, Bun.version, Number(process.hrtime.bigint() - t) / 1e6, x);
'
# loong64 1.4.0 ...（应快速完成，说明 JIT 正常）
```

编译产物能力测试（opencode 打包依赖）：

```bash
cat >/tmp/hello.ts <<'TS'
console.log("hello", process.arch, Bun.version)
TS
build/release-la64v10/bun build --compile --target=bun-linux-loong64 /tmp/hello.ts --outfile /tmp/hello
/tmp/hello
```

### 5.6 已知限制（Bun on LoongArch64）

- `-march=la64v1.0`：3A6000/3B6000M 等核心不支持 v1.1 的 `AM*.b/h` 原子指令；
  `-march=la64v1.1` 会生成非法指令。
- `HWY_DISABLED_TARGETS=1099511627776`：禁用 Highway 的 LASX（256-bit），
  避免在不支持 LASX 的 3A6000 上崩溃；LSX 保持可用。
- `-mcmodel=medium`：JSC 静态链接后代码/跳转表超出 small code model。
- 禁用 `-Wl,--gc-sections` 与 `-Wl,-icf=safe`：LoongArch64 上 ICU 的 EH/COMDAT
  与 lld 配合会出错。
- 不支持 `-flto`、ASAN 的 LoongArch64 WebKit 预编译包；`release` 配置即可。
- Bun 上游代码以 glibc 2.36 为目标（`workaround-missing-symbols.cpp`），但**本机
  GCC 16 默认 C23，实际产物中的 `opencode` 仍引用 `__isoc23_*`（GLIBC_2.38）**。
  如果要覆盖 glibc 2.36 目标机，C/C++ 组件需加 `-std=gnu17`/`-std=gnu++17` 重新
  构建，或按 0.2 把运行要求写成 glibc >= 2.38。
- Zig/AST 的 `stat` 系列兼容符号 wrap 在 loong64 上关闭（glibc 2.36 已有）。
- `scripts/build/deps/tinycc.ts` 增加 `loongarch64-gen/link/asm.c`；
  `libtcc1.c` 需要 `__loongarch64` 分支。
- `scripts/build/deps/zlib.ts` 使用 `arch/generic` + `WITH_ALL_FALLBACKS`。
- `scripts/build/deps/boringssl.ts` 需要 `patches/boringssl/loongarch64-target.patch`。
- Rust 侧：`src/platform/linux.rs` 的 raw syscall 使用 LoongArch64 ABI
  （`syscall 0`，`$r11` 放 syscall number，`$r4..$r9` 放参数）；
  `src/runtime/ffi/ffi_body.rs` 增加 `/usr/include/loongarch64-linux-gnu`。
- `src/jsc/bindings/BunProcess.cpp` 返回 `process.arch = "loong64"`。
- `src/js/node/os.ts` 的 `endianness()`/`machine()`/`platform()` 需要 loong64 分支。

---

## 6. 构建 OpenTUI 0.9.13 for LoongArch64

> 实际落地方式：原生库用 Zig 0.17.1 构建；JS 侧不重新打 bundle，而是用
> `bun patch @opentui/core@0.9.13` 直接给已发布 chunk 加 loong64 分支
> （指针宽度 + 原生库定位）。详见 14.3。
>
> **状态：第 6 节是源码构建 OpenTUI 的历史方案。当前产物只修改 `build.zig`
> （14.2）并对 npm 包打 patch（14.3）；6.3 的 (1)(5)(6)(7)(8)(9)(10) 未用于当前构建。**


### 6.1 版本差异

参考分支 `opentui-loong64` 的 `loong64-v0.4.5` 只做了 4 处改动：

```text
packages/core/scripts/build.ts               variants 增加 linux/loong64；archMap 增加 loong64 -> loongarch64
packages/core/package.json                   optionalDependencies 增加 @opentui/core-linux-loong64
packages/core/src/zig/build.zig              SUPPORTED_TARGETS 增加 loongarch64-linux-gnu.2.36
packages/core/src/platform/ffi.ts            toArrayBuffer 识别 Bun 返回的 Error 并抛出
packages/core/src/platform/ffi.test.ts       对应测试
```

0.9.13 的 native 代码已经迁移到 `packages/native`，并新增了 FFmpeg 静态链接，
需要把上述改动“翻译”到新结构。

### 6.2 获取源码

```bash
cd /your/path
git clone -b v0.9.13 https://github.com/anomalyco/opentui.git opentui
cd opentui
bun install
```

### 6.3 补丁清单

#### (1) `packages/core/scripts/variants.ts`

```ts
export const variants: Variant[] = [
  { platform: "darwin", arch: "x64" },
  { platform: "darwin", arch: "arm64" },
  { platform: "linux", arch: "x64" },
  { platform: "linux", arch: "arm64" },
  { platform: "linux", arch: "loong64" },   // 新增
  { platform: "linux", arch: "x64", abi: "musl" },
  { platform: "linux", arch: "arm64", abi: "musl" },
  { platform: "win32", arch: "x64" },
  { platform: "win32", arch: "arm64" },
]

const archMap: Record<string, string> = {
  x64: "x86_64",
  arm64: "aarch64",
  loong64: "loongarch64",   // 新增
}
```

#### (2) `packages/native/build.zig`

```zig
const SUPPORTED_TARGETS = [_]SupportedTarget{
    .{ .zig_target = "x86_64-linux-gnu.2.17",       .output_name = "x86_64-linux",       .description = "Linux x86_64" },
    .{ .zig_target = "aarch64-linux-gnu.2.17",      .output_name = "aarch64-linux",      .description = "Linux aarch64" },
    .{ .zig_target = "loongarch64-linux-gnu.2.36",  .output_name = "loongarch64-linux",  .description = "Linux LoongArch64" }, // 新增
    .{ .zig_target = "x86_64-linux-musl",           .output_name = "x86_64-linux-musl",  .description = "Linux x86_64 (musl)" },
    .{ .zig_target = "aarch64-linux-musl",          .output_name = "aarch64-linux-musl", .description = "Linux aarch64 (musl)" },
    .{ .zig_target = "x86_64-macos.13.0",           .output_name = "x86_64-macos",       .description = "macOS x86_64 (Intel)" },
    .{ .zig_target = "aarch64-macos.13.0",          .output_name = "aarch64-macos",      .description = "macOS aarch64 (Apple Silicon)" },
    .{ .zig_target = "x86_64-windows-gnu",          .output_name = "x86_64-windows",     .description = "Windows x86_64" },
    .{ .zig_target = "aarch64-windows-gnu",         .output_name = "aarch64-windows",    .description = "Windows aarch64" },
};
```

#### (3) `packages/native/scripts/build-ffmpeg.ts`（可选，但推荐）

```ts
interface Target {
  name: string
  zig: string
  arch: "x86_64" | "aarch64" | "loongarch64"   // 扩展
  os: "darwin" | "linux" | "mingw32"
}

const targets: Target[] = [
  ...
  { name: "loongarch64-linux", zig: "loongarch64-linux-gnu.2.36", arch: "loongarch64", os: "linux" }, // 新增
]

// 主机映射
const arch = { arm64: "aarch64", x64: "x86_64", loong64: "loongarch64" }[process.arch as string]
if (!platform || !arch) throw new Error(`Unsupported FFmpeg build host: ${process.platform}-${process.arch}`)

// Windows 的 nasm 分支只在 x86_64 下需要
if (target.arch === "x86_64") buildNasm()
```

FFmpeg 9.0.2 已支持 LoongArch（LSX），configure 用 `--arch=loongarch64`；
如果交叉编译失败，可先跳过视频：

```bash
cd packages/native
zig build -Doptimize=ReleaseFast -Dvideo=false
```

#### (4) `packages/native/build.zig` 的 FFmpeg 目标名

```zig
const arch = switch (target.result.cpu.arch) {
    .x86_64 => "x86_64",
    .aarch64 => "aarch64",
    .loongarch64 => "loongarch64",   // 新增
    else => return null,
};
```

#### (5) `packages/core/scripts/native-abi.ts`

```ts
const archNames: Record<string, string> = {
  x64: "x86_64",
  arm64: "aarch64",
  loong64: "loongarch64",   // 新增
}
```

然后重新生成 ABI 校验文件：

```bash
cd packages/core
bun scripts/native-abi.ts --write
bun scripts/native-abi.ts --check
```

> ABI 文件与 Zig 版本、头文件布局相关，必须在 LoongArch64 主机上用系统的 0.17.1
> 重新生成，不能复用 x64/arm64 的结果。

#### (6) `packages/core/src/node-asset-target.ts`

```ts
export type NodeAssetTarget = {
  readonly platform: "darwin" | "linux" | "win32"
  readonly arch: "arm64" | "x64" | "loong64"   // 扩展
  readonly libc?: "glibc" | "musl"
}

// getNativeAssetDescriptor 的架构检查
if (
  !Object.hasOwn(NATIVE_FILE_NAMES, target.platform) ||
  (target.arch !== "arm64" && target.arch !== "x64" && target.arch !== "loong64")
) {
  throw new Error(`Unsupported OpenTUI Node asset target: ${String(target.platform)}-${String(target.arch)}`)
}
```

#### (7) `packages/core/src/platform/runtime-assets.bun.ts`

在 loong64 上不通过 npm 原生包解析，而是使用 sidecar（与参考分支一致）：

```ts
import { dirname, join, resolve } from "node:path"

export async function resolveNativeLibraryPath(): Promise<string> {
  const asset = getNativeAssetDescriptor(getCurrentNodeAssetTarget())
  if (process.env.OPENTUI_LIB_PATH) {
    return resolve(process.env.OPENTUI_LIB_PATH)
  }

  // 运行时用 OPENTUI_LIB_PATH 指定 .so；OPENTUI_LOONG64_LIB 只在构建时
  // 给 build.ts 找 sidecar 用（见 8.1(6)/14.3）。
  const arch = process.arch as string
  if (process.platform === "linux" && arch === "loong64") {
    return join(dirname(process.execPath), "libopentui.so")
  }

  const configuredPath = resolveAssetRootPath(asset.key)
  ...
}
```

#### (8) `packages/core/src/platform/ffi.ts`

Bun 的 `toArrayBuffer` 在失败时会返回 `Error` 而不是抛出。参考 0.4.5 分支的修复：

```ts
toArrayBuffer(pointer, offset, length) {
  try {
    const buffer = bun.toArrayBuffer(toBunPointer(pointer), offset, length)
    if (buffer instanceof Error) {
      throw buffer
    }
    return buffer
  } catch (e) {
    if (process.env.OPENCODE_DEBUG_NATIVE) {
      console.error("OpenTUI toArrayBuffer failed", { pointer, offset, length, error: String(e) })
    }
    throw e
  }
},
```

#### (9) `bun-ffi-structs` 指针宽度

> **当前构建不使用本节。** 已发布 chunk 内联了 `pointerSize`，实际修改见 14.3；
> 只有在从源码构建 OpenTUI JS bundle 时才需要下面的 `bun-ffi-structs` patch。

0.9.13 通过 `bun-ffi-structs@0.3.1` 计算指针宽度：

```js
// node_modules/bun-ffi-structs/dist/index.js
var pointerSize = process.arch === "x64" || process.arch === "arm64" ? 8 : 4;
```

LoongArch64 是 64 位，必须为 8。否则结构体偏移全部错误，表现为
`toArrayBuffer failed`、渲染花屏或 FFI 崩溃。

注意 patch 必须落在**实际被 bundle 的那份** `bun-ffi-structs` 上：

- 如果 opencode 通过 `bun link` 使用 `/your/path/opentui/packages/core` 源码，
  依赖会从 `/your/path/opentui` 的 `node_modules` 解析，因此要在 **opentui 仓库**里
  加 `patchedDependencies`（或直接 `bun patch bun-ffi-structs@0.3.1`）。
- 如果使用 opentui 预先构建好的 `index.bun.js`/`chunk-bun-*.js`（其中已经内联
  `pointerSize`），则必须用 patch 后的依赖重新执行 `bun run build:lib`，
  否则改不到已内联的代码。
- 在 opencode 根 `package.json` 里同时加上同样的 patch 无害，可覆盖
  opencode 自己依赖树中的副本。

```json
// opentui/package.json（以及可选的 opencode/package.json）
"patchedDependencies": {
  "bun-ffi-structs@0.3.1": "patches/bun-ffi-structs@0.3.1.patch"
}
```

```diff
--- a/dist/index.js
+++ b/dist/index.js
@@
-var pointerSize = process.arch === "x64" || process.arch === "arm64" ? 8 : 4;
+var pointerSize = process.arch === "x64" || process.arch === "arm64" || process.arch === "loong64" ? 8 : 4;
```

#### (10) `packages/core/package.json`（可选，便于发布私有包）

```json
"optionalDependencies": {
  ...
  "@opentui/core-linux-loong64": "0.9.13"
}
```

如果只是本地 sidecar 方式，不必发布该包。

### 6.4 构建

```bash
cd /your/path/opentui
bun install          # 应用 bun-ffi-structs patch
bun run build:native # 内部会执行 prepare:native（含 FFmpeg）和 zig build
# 如跳过 FFmpeg：
#   cd packages/native && zig build -Doptimize=ReleaseFast -Dvideo=false
```

产物位置（`buildNativeTarget` 把 native 目标安装到 `lib/<output_name>`）：

```text
packages/native/lib/loongarch64-linux/libopentui.so
```

`bun run build:native` 还会把该库复制/封装到：

```text
packages/core/node_modules/@opentui/core-linux-loong64/libopentui.so
```

验证 `.so` 架构：

```bash
file packages/native/lib/loongarch64-linux/libopentui.so
# ELF 64-bit LSB shared object, LoongArch, ...
LC_ALL=C readelf -d packages/native/lib/loongarch64-linux/libopentui.so | grep NEEDED
```

最小 FFI 冒烟测试（需要已构建的 bun）：

```bash
cat >/tmp/otui-smoke.ts <<'TS'
import { dlopen } from "bun:ffi"
const lib = dlopen("/path/to/libopentui.so", {})
console.log("opentui loaded")
lib.close()
TS
bun /tmp/otui-smoke.ts
```

---

## 7. 第三方原生依赖

> 实际版本与命令见 14.4–14.6：fff 用 v0.10.5（与 `@ff-labs/fff-bun@0.10.5` 对齐），
> bun-pty 用 v0.4.11 + nix 0.25.1 的 loongarch64 补丁。


### 7.1 parcel-watcher（`parcel-watcher.node`）

`@parcel/watcher-linux-loong64-glibc` 不存在，需要源码构建。当前 `@parcel/watcher`
被提升到 `packages/core/node_modules`（根 `node_modules` 下没有）：

```bash
cd /your/path/opencode
bun install
cd packages/core/node_modules/@parcel/watcher
npx node-gyp rebuild --release
ls -l build/Release/watcher.node
```

如果 `npx node-gyp` 找不到可执行文件，使用 14.6 的完整路径：

```bash
node /usr/lib/node-26/lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js \
  rebuild --release --nodedir=/usr/lib/node-26
```

本机实测 `node-gyp` 会直接读取 host 的 `process.arch=loong64`，不需要额外
`--arch` 参数。注意 GCC 16 默认 C23 会让产物引用 `__isoc23_*`（GLIBC_2.38）；
如果要兼容 glibc 2.36，重新构建时加：

```bash
CFLAGS=-std=gnu17 CXXFLAGS=-std=gnu++17 npx node-gyp rebuild --release
```

产物即可作为 sidecar。确认：

```bash
file build/Release/watcher.node
# ELF 64-bit LSB shared object, LoongArch, ...
```

> `@parcel/watcher` 的自带 prebuild 不包含 loong64；必须确保构建时使用
> `glibc`（不是 musl）。运行时会通过 sidecar 加载，不再依赖 npm 包名。

### 7.2 fff（`libfff_c.so`，v0.10.5）

必须与 `@ff-labs/fff-bun@0.10.5` 的 C ABI 对齐：

```bash
cd /your/path
git clone --depth 1 --branch v0.10.5 https://github.com/dmtrKovalenko/fff.git
cd fff
cargo build -p fff-c --release
ls -l target/release/libfff_c.so
file target/release/libfff_c.so
```

### 7.3 bun-pty（`librust_pty.so`，v0.4.11）

先在独立目录构建（nix 0.25.1 的 loongarch64 补丁见 14.5）：

```bash
cd /your/path/bun-pty/rust-pty
cargo build --release
```

Bun 编译时会通过 `bun-pty/src/terminal.ts` 里的静态 `require` 把
`../rust-pty/target/release/librust_pty.so` 和 `librust_pty_musl.so` 都嵌入二进制。
两个文件都必须是 loong64，并且要放到实际被解析的 store 目录：

```bash
DIR=/your/path/opencode/node_modules/.bun/bun-pty@0.4.11/node_modules/bun-pty/rust-pty/target/release
cp target/release/librust_pty.so "$DIR/librust_pty.so"
cp target/release/librust_pty.so "$DIR/librust_pty_musl.so"
```

> 根 `node_modules/bun-pty` 在 workspace 布局下通常不存在，不要照旧文档往那里拷。

### 7.4 ripgrep（`rg`）

ripgrep 16.0.0 没有官方 loong64 release，两种方式：

**方式 A（对齐 16.0.0）：源码构建并随 opencode 打包**

```bash
cd /your/path
curl -fLO https://github.com/BurntSushi/ripgrep/archive/refs/tags/16.0.0.tar.gz
tar xf 16.0.0.tar.gz && cd ripgrep-16.0.0
cargo build --release
ls -l target/release/rg
```

放到 opencode 构建可访问的位置，例如
`/your/path/ripgrep-16.0.0/target/release/rg`。当前首版没有构建 16.0.0，
直接用系统 `/usr/bin/rg`（见下面的方式 B）。

**方式 B（当前首版）：使用系统 ripgrep**

```bash
sudo oma install ripgrep
```

> 当前首版直接用系统 `/usr/bin/rg`（AOSC 为 15.1.0），构建时设置
> `OPENCODE_RIPGREP_BIN=/usr/bin/rg`；16.0.0 只是对齐版本。

opencode 的 `packages/core/src/ripgrep/binary.ts` 会先 `which("rg")`，
找到系统 rg 就不下载、不嵌入。适合“先跑起来”的验证阶段。

要在打包产物中自带 rg，需要给 `packages/cli/script/ripgrep.ts` 增加本地路径支持：

```ts
export async function resolveRipgrep(target: { os: string; arch: string; abi?: "musl" }) {
  const local = process.env.OPENCODE_RIPGREP_BIN
  if (local && target.os === process.platform && target.arch === process.arch) {
    return withHash(path.resolve(local))
  }

  // loong64 没有官方 release，未提供本地 rg 时返回 undefined。
  if (target.arch === "loong64") return undefined
  ...
}
```

并在构建时设置 `OPENCODE_RIPGREP_BIN=.../rg`。

### 7.5 暂不支持的组件

| 组件 | 现状 | 运行时行为 |
| --- | --- | --- |
| `@opencode/pty` 持久 PTY 二进制 | 无 loong64 包 | `PersistentPty.available=false`，shell 回退到普通 spawn（功能可用，重启后不保留） |
| `@lydell/node-pty` | 无 loong64 包 | 仅 Node 构建使用；Bun 构建使用 bun-pty |
| `@number0/iroh` | 无 loong64 包 | machine link 返回 `undefined`，该功能不可用 |
| `@yuuang/ffi-rs` | 无 loong64 包 | 仅 Node 构建使用 |
| OpenCode Desktop | Electron 无 loong64 | 不在本移植范围 |

---

## 8. OpenCode v2.4.5 补丁

> 实际落地的补丁与本节设计基本一致，差异是：fff 只覆盖 `embedded.ts`（`findBinary()`
> 会返回 null 并回退到它）；`ws` 需要针对 Bun 1.4.0 去掉 `extension`/`subprotocol`
> 两个导出；bun-pty 需要同时替换 `librust_pty.so` 和 `librust_pty_musl.so`。
> 完整清单见 14.7。


以下改动是让 `bun build --compile` 产出可运行的 loong64 CLI 的最小集合。
建议按顺序应用。

### 8.1 `packages/cli/script/build.ts`

#### (1) 增加目标

```ts
const allTargets: {
  os: string
  arch: "arm64" | "x64" | "loong64"
  abi?: "musl"
  avx2?: false
}[] = [
  { os: "linux", arch: "arm64" },
  { os: "linux", arch: "x64" },
  { os: "linux", arch: "x64", avx2: false },
  { os: "linux", arch: "loong64" },        // 新增
  ...
]
```

#### (2) 跳过不存在的 npm 原生包

```ts
const parcelWatcherPackage = `@parcel/watcher-${item.os}-${item.arch}${item.os === "linux" ? `-${item.abi ?? "glibc"}` : ""}`
const loong64 = item.os === "linux" && item.arch === "loong64"

const parcelWatcherPlugin: BunPlugin = {
  name: "parcel-watcher-binding",
  setup(build) {
    build.onLoad({ filter: /filesystem[/\\]watcher-binding\.ts$/ }, () => ({
      loader: "js",
      contents: loong64
        ? `import path from "node:path"
export default () => require(process.env.OPENCODE_PARCEL_WATCHER_PATH ?? path.join(path.dirname(process.execPath), "parcel-watcher.node"))`
        : `export default () => require(${JSON.stringify(parcelWatcherPackage)})`,
    }))
  },
}

// iroh 没有 loong64 包；否则 Bun.build 会在解析 require 时失败
const irohPackage =
  item.arch === "loong64"
    ? undefined
    : item.os === "darwin" && item.arch === "x64"
      ? undefined
      : `@number0/iroh-${item.os}-${item.arch}${item.os === "linux" ? `-${item.abi === "musl" ? "musl" : "gnu"}` : item.os === "win32" ? "-msvc" : ""}`
```

#### (3) fff sidecar 注入

`@ff-labs/fff-bun` 在模块初始化时解析 `@ff-labs/fff-bin-linux-<arch>-gnu`，
loong64 没有该包。当前实现只覆盖 `embedded.ts`；`findBinary()` 在 loong64 返回
`null`，`ffi.ts` 会自动回退到 `embeddedLibPath`，不需要改 `ffi.ts`：

```ts
const fffPlugin: BunPlugin = {
  name: "opencode-fff-loong64",
  setup(build) {
    build.onLoad({ filter: /@ff-labs\/fff-bun\/src\/embedded\.ts$/ }, () => ({
      loader: "ts",
      contents: `import path from "node:path"
export const embeddedLibPath: string | null =
  process.env.OPENCODE_FFF_LIB ?? path.join(path.dirname(process.execPath), "libfff_c.so")`,
    }))
  },
}
```

> 实际代码见 `packages/cli/script/build.ts` 的 `fffPlugin`。早期方案还尝试替换
> `ffi.ts` 的 `binaryPath`，但 0.10.5 不需要，且该 needle 已不存在。

#### (4) 关闭 loong64 上不稳定的打包选项

参考分支在 loong64 上关闭了 `minify` 与 `splitting`：

```ts
minify: !loong64,
bytecode: !loong64,       // 首版建议关闭，确认 JSC 字节码可用后再打开
splitting: !loong64,
```

如果 `splitting: false` 导致内嵌 Web UI 体积/加载问题，可保持 `splitting: true`
但必须在 `packages/cli/src/index.ts` 顶部提前加载 OpenTUI（见 8.4）。

#### (5) 构建前安装依赖时去掉 `--libc`（仅 Bun 1.4.0）

见 5.1 路线 1。

#### (6) 复制 sidecar、写入打包目录

```ts
if (loong64) {
  const sidecars = [
    { from: process.env.OPENTUI_LOONG64_LIB, name: "libopentui.so" },
    { from: process.env.PARCEL_WATCHER_LOONG64_NODE, name: "parcel-watcher.node" },
    { from: process.env.FFF_LOONG64_LIB, name: "libfff_c.so" },
  ]
  for (const sidecar of sidecars) {
    if (!sidecar.from) throw new Error(`set the loong64 sidecar path for ${sidecar.name}`)
    if (!(await Bun.file(sidecar.from).exists())) {
      throw new Error(`missing loong64 sidecar ${sidecar.name}: ${sidecar.from}`)
    }
    await Bun.write(path.join(outdir, name, "bin", sidecar.name), Bun.file(sidecar.from))
    await $`chmod 755 ${path.join(outdir, name, "bin", sidecar.name)}`
  }
}
```

> 参考分支还实现了若干候选路径回退（如 `OPENTUI_SOURCE_DIR`、
> `PARCEL_WATCHER_LOONG64_NODE`、`FFF_SOURCE_DIR`），可按需移植；
> 本机第一次构建直接用环境变量最不容易错。


`name` 是 `cli-linux-loong64`，最终布局：

```text
dist/cli-linux-loong64/
  bin/
    opencode
    libopentui.so
    parcel-watcher.node
    libfff_c.so
  package.json
```

### 8.2 `script/native-arch.ts`

`NativeArch.verify` 默认只认 x64/arm64，且 ELF machine 表没有 LoongArch。
如果不改，构建会在 `NativeArch.verify(...)` 处失败：

```ts
const ELF_MACHINES: Record<number, string> = {
  62: "x64",
  183: "arm64",
  3: "x86",
  40: "arm",
  258: "loong64",   // EM_LOONGARCH
}

export async function verify(file: string, arch: "x64" | "arm64" | "loong64") {
  ...
}
```

### 8.3 `packages/cli/script/postinstall.mjs` 与 `pack.ts`

npm 安装器只拷贝了主二进制；loong64 必须把同目录 sidecar 一起拷到 `bin/`，
否则运行时报 “binding not found / OpenTUI is not supported”。

`postinstall.mjs` 需要把“解析单个二进制”改成“解析包内 bin 目录”，并拷贝目录下
所有文件。参考 V1 分支的 `resolvePackageBinDir` / `installPackageBinDir`：

```js
function resolvePackageBinDir(name) {
  const packagePath = require.resolve(`${name}/package.json`)
  const version = JSON.parse(fs.readFileSync(packagePath, "utf8")).version
  if (version !== dependencies[name]) throw new Error(`${name} is ${version}, expected ${dependencies[name]}`)
  const binDir = path.join(path.dirname(packagePath), "bin")
  if (!fs.existsSync(path.join(binDir, sourceBinary))) {
    throw new Error(`Binary not found at ${path.join(binDir, sourceBinary)}`)
  }
  return binDir
}

function installPackageBinDir(binDir) {
  copyBinary(path.join(binDir, sourceBinary))   // 原有主二进制 link/copy 逻辑

  const targetDir = path.dirname(targetBinary)
  for (const name of fs.readdirSync(binDir)) {
    if (name === sourceBinary) continue
    const from = path.join(binDir, name)
    if (!fs.statSync(from).isFile()) continue
    const to = path.join(targetDir, name)
    if (fs.existsSync(to)) fs.unlinkSync(to)
    try { fs.linkSync(from, to) } catch { fs.copyFileSync(from, to) }
  }
}

// main() 中：
// copyBinary(resolveBinary(name), targetBinary)
// 改为：
// installPackageBinDir(resolvePackageBinDir(name))
// installPackage 中 npm 安装完成后同样调用 installPackageBinDir(...)
```

> 以上是示意代码；`postinstall.mjs` 是 ESM，实际文件用
> `createRequire(import.meta.url)` 得到 `require`。

`pack.ts`：

```ts
// 顶层包的 cpu 列表
cpu: ["arm64", "x64", "loong64"],

// archive：把 bin 目录下的所有文件都打进 tar.gz
const entries = (await Array.fromAsync(new Bun.Glob("*").scan({ cwd: bin }))).sort()
await $`tar --mtime=@0 --owner=0 --group=0 --numeric-owner -czf ${output} -C ${bin} ${entries}`
```

检查生成的 npm 包/tar 包：

```bash
tar tzf dist/archives/opencode-linux-loong64.tar.gz
# opencode
# libopentui.so
# parcel-watcher.node
# libfff_c.so
# 以及 dev channel 的 *.js.map（发布版建议过滤，见 12.2）
```

### 8.4 `packages/cli/src/index.ts`

参考分支在 CLI 入口提前加载 `@opentui/core`，避免 `splitting` 产生的 chunk
在 OpenTUI 顶层 await 初始化完成前扩展其类：

```ts
import { ensurePluginRuntime } from "@opencode/plugin/runtime"
// ...

ensurePluginRuntime()

// OpenTUI core 有顶层异步原生初始化。先加载它，避免 split chunk
// 在 core 仍处于 suspended 时扩展 OpenTUI 类。
await import("@opentui/core")
```

如果 8.1 已关闭 `splitting`，这一条不是必需，但保留更安全。

### 8.5 `packages/cli/src/node/target.ts`（仅 `build:node`）

如果后续要构建 Node SEA 版本，才需要给这里的 `arch` 联合类型增加 `loong64`，
并补齐 `node-pty`、`ffi-rs`、fff、@opencode/pty 的 loong64 资产映射。
第一版可以跳过整个 `build:node`。

### 8.6 `script/loong64-setup.sh`

**以仓库里的实际脚本为准**（`script/loong64-setup.sh`），不要照抄早期的简化版本。
脚本做 7 件事：

1. 安装 esbuild 0.25.12 / 0.28.1 / 0.28.2、rollup 4.62.4、fff 0.10.5 的 loong64 包；
2. 解包 `@tailwindcss/oxide-wasm32-wasi`（Bun 不会安装 cpu=wasm32 的包）；
3. 修复 Bun 1.4.0 `bun patch` 不截断目标文件导致的尾部残留；
4. 把 Bun 缓存里的原生包 link 到 `node_modules`；
5. link rolldown 绑定、复制 lightningcss 绑定；
6. 给 rolldown loader 加私有变量 `ROLLDOWN_NATIVE_LIBRARY_PATH`；
7. 覆盖 bun-pty 的 `librust_pty.so` / `librust_pty_musl.so`。

前提是已经按 14.4 / 14.5 / 14.8 构建好 fff、bun-pty、rolldown、lightningcss；
脚本只负责安装和链接，不负责从源码构建这些库。默认按 `LOONG64_WORKSPACE`
（未设置时取 opencode 源码目录的上一级）推导 `$WORKSPACE/{bun-pty,rolldown,lightningcss}`；
路径可用 `BUN_PTY_LIB`、`ROLLDOWN_BINDING`、`LIGHTNINGCSS_BINDING` 覆盖。

版本以 `bun.lock` 和脚本为准；当前根依赖是 `@esbuild/linux-loong64@0.28.2`，
不是旧文档里的 0.25.12。

### 8.7 可选：Vite 构建挂起规避

loong64 上 Vite 的 esbuild service/WASI worker 可能在构建完成后不退出。
如果遇到，给子进程加超时和失败检测，并且只清理自己启动的进程：

```ts
const proc = Bun.spawn({
  cmd: ["bash", "-c", `bun run build > "${log}" 2>&1`],
})
const deadline = Date.now() + 10 * 60_000
while (proc.exitCode === null) {
  if (Date.now() > deadline) {
    proc.kill("SIGKILL")
    throw new Error("vite build timed out")
  }
  if ((await Bun.file(log).text()).includes("built in")) break
  await Bun.sleep(2000)
}
if ((await proc.exited) !== 0) throw new Error(`vite build failed: ${log}`)
```

不要用 `pkill -f esbuild`：同一台机器上的其他构建也会被误杀。
首版也可以先用 `--skip-web-ui` 构建出可运行 CLI，再单独解决 Web UI。

## 9. 构建 OpenCode

> **当前有效路径见 14.9–14.10。** 本节不再保留早期的 `bun-ffi-structs` /
> `bun link @opentui/core` 手工步骤；那条路径已被 14.3 的 `@opentui/core`
> patch 取代，混用会重新引入指针宽度和 FFI 问题。

### 9.1 一键构建

```bash
cd /your/path/opencode
bash script/loong64-build.sh
```

脚本会依次执行 `script/loong64-setup.sh`、构建内嵌 Web UI、编译 CLI 并打包。
只要 CLI、不要 Web UI：

```bash
LOONG64_WEB_UI=0 bash script/loong64-build.sh
```

### 9.2 手动等价命令

```bash
cd /your/path/opencode
export PATH="$HOME/tools/bin:$PATH"        # Bun 1.4.0 loong64
export OPENCODE_BUN_BOOTSTRAP=1
export OPENCODE_CHANNEL=dev
export OPENCODE_VERSION=2.4.5-loong64.1
export OPENCODE_RIPGREP_BIN=/usr/bin/rg   # 首版使用系统 rg 15.1.0

bash script/loong64-setup.sh
bun run --cwd packages/cli build --skip-install
bun run --cwd packages/cli pack
```

预期产物在 `packages/cli/dist/cli-linux-loong64/`；归档与 npm 包在仓库根 `dist/`：

```text
packages/cli/dist/cli-linux-loong64/bin/{opencode,libopentui.so,parcel-watcher.node,libfff_c.so}
dist/archives/opencode-linux-loong64.tar.gz
dist/npm/opencode-cli-linux-loong64-<version>.tgz
```

> `build` 与 `pack` 必须使用同一个 `OPENCODE_VERSION`，否则 `pack.ts` 的版本校验会失败。
> `OPENCODE_BUN_BOOTSTRAP=1` 是必需的：Bun 1.4.0 不满足 `packageManager: bun@1.4.4`。

### 9.3 检查

```bash
file packages/cli/dist/cli-linux-loong64/bin/opencode
LC_ALL=C readelf -h packages/cli/dist/cli-linux-loong64/bin/opencode | grep Machine
objdump -T packages/cli/dist/cli-linux-loong64/bin/opencode | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1
LC_ALL=C readelf -d packages/cli/dist/cli-linux-loong64/bin/opencode | grep NEEDED
```

运行时依赖见 0.2；归档/安装细节见 8.3。

## 10. 验证清单

### 10.1 运行时基础

```bash
opencode --version                  # opencode v2.4.5-loong64.1
opencode --help
bun -e 'console.log(process.arch)'  # loong64
```

### 10.2 TUI

```bash
cd /path/to/project
opencode
```

确认：

- 首屏渲染正常（OpenTUI native 加载成功）。
- 中英文/宽字符/emoji 显示正常。
- 输入框、滚动、弹窗、快捷键正常。
- 退出后终端状态恢复（PTY 正常）。
- 长时间运行不出现 JSC worker-thread 段错误。

### 10.3 JavaScript 引擎

```bash
opencode run -m <model> "写一个快速排序并运行测试"
```

或直接验证 JIT：

```bash
bun -e '
  function fib(n){return n<2?n:fib(n-1)+fib(n-2)}
  console.log(fib(35))
'
```

`--smol` 只表示“少内存、更频繁 GC”，不是解释器模式；产物在 `build.ts` 的
`execArgv` 中固定带 `--smol`。要验证 JIT，请用关闭 JIT 的 Bun/JSC 配置做对照，
并记录默认模式与对照模式的耗时。

### 10.4 文件监听（parcel-watcher）

- 打开一个会话，修改项目文件，确认文件变更事件被感知。
- 检查日志中是否出现 `filesystem watcher` 相关错误。
- 如果没有 sidecar 或加载失败，opencode 会回退到 `fs.watch`（功能降级）。

### 10.5 文件搜索（fff / ripgrep）

```bash
opencode run -m <model> "在当前项目里搜索所有 TODO"
```

确认：

- fff 搜索可用（`libfff_c.so` 被加载）。
- shell 工具能执行 `rg`。
- 如未内置 rg，系统 `rg` 在 PATH 中。

### 10.6 终端与 PTY

- 打开 TUI 的终端面板/执行 shell 命令。
- 运行 `vim` / `top` / `htop` 等全屏程序，确认按键、窗口大小、退出正常。
- 持久 PTY 不可用时，命令仍能执行（回退路径）。

### 10.7 MCP / 插件 / Web UI

- 启动一个 stdio MCP server，确认工具列表与调用。
- 打开内嵌 Web UI（`opencode serve` 或桌面链接），确认页面加载。
- 安装/启用一个插件，确认运行时模块加载。

### 10.8 升级/服务

```bash
opencode service status
opencode upgrade --help
```

（升级下载的官方发行包不含 loong64，实际升级需要改用本地构建。）

---

## 11. 常见问题排查

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `bun: command not found` / bootstrap 段错误 | 使用了不兼容的 Bun 预编译包 | 使用 `bun-loong64-1.4.0-la64v1.0`，并确认 CPU 支持 LSX、无 LASX 强制 |
| `Illegal instruction` | 编译使用了 `la64v1.1` 或 LASX | 使用 `-march=la64v1.0`，禁用 LASX；Zig 用 `-Dcpu=loongarch64` |
| `GLIBC_2.xx not found` | 构建机 glibc 高于目标机；GCC 16 默认 C23 会引入 `__isoc23_*`（GLIBC_2.38） | 目标机需 glibc >= 2.38；若要 2.36，C/C++ 组件用 `-std=gnu17`/`gnu++17` 重建；`libopentui.so` 本身是 2.36 |
| `libicui18n.so.78: cannot open shared object file` | 目标机 ICU 不是 78.x | 安装 ICU 78，或随包附带 ICU 并设置 rpath/LD_LIBRARY_PATH；见 0.2 |
| `OpenTUI is not supported on the current platform: linux-loong64` | 未使用 14.3 的 `@opentui/core` patch | 应用 14.3 的 chunk patch（含 loong64 平台分支） |
| `toArrayBuffer failed` / 渲染花屏 | 指针宽度按 4 字节计算 | 应用 14.3 的 `pointerSize` patch（或源码构建时的 6.3(9)） |
| `parcel-watcher` 加载失败 | 没有 `@parcel/watcher-linux-loong64-glibc`，或 sidecar 没拷到 bin/ | 源码构建 `watcher.node`，构建时注入 sidecar，postinstall 拷贝 |
| `libfff_c.so` 找不到 | fff 未编译或 sidecar 未注入 | 源码构建 fff，使用 8.1 (3) 插件 |
| 输入提示词后 `OpenCode crashed`：`ot_markdown_read_leaf failed: InvalidArgument` | Bun 1.4.0 LoongArch64 FFI 栈参数 bug（>8 参数时 u32 被错误打包） | 应用 14.3 的 `@opentui/core` FFI 补丁（原生调用 u32→u64） |
| 启动日志 `ot_edit_buffer_get_range failed: InvalidArgument` | 同上，输入框原生调用也超过 8 个参数 | 同上 |
| Vite 构建卡住/Web UI 构建失败 | esbuild service/WASI worker 不退出，或 rolldown 绑定缺失 | 运行 `script/loong64-setup.sh` 链接本地绑定；缺少绑定时 `app-assets.ts` 会自动改为构建无 Web UI 的 CLI |
| `@esbuild/linux-loong64` 缺失 | Bun 默认跳过非本机可选依赖 | 运行 `script/loong64-setup.sh` |
| tailwind 报 oxide 加载失败 | `@tailwindcss/oxide-wasm32-wasi` 未安装 | 运行 `script/loong64-setup.sh`（8.6） |
| `NativeArch.verify` 报不是原生文件/架构不符 | ELF machine 258 未识别 | 应用 8.2 补丁 |
| TUI 启动崩溃在 JSC worker | Bun 1.3.x + opentui 0.4.5 的已知问题 | 使用 Bun >= 1.4.0 + loong64jit WebKit |
| `bun install --libc` 报未知参数 | Bun 1.4.0 不支持 `--libc` | 用 5.1 路线 1，或升级到 1.4.4 |
| WebKit 预编译包 404 | 参考代码资产名少了 `-la64v1.0` | 改为 `bun-webkit-linux-loongarch64-la64v1.0.tar.zst` |
| 构建产物没有任何 sidecar | 未打包整个 `bin/` 目录 | 应用 8.3 的 `pack.ts`/`postinstall.mjs` 补丁 |

---

## 12. 限制与后续工作

### 12.1 当前限制

- **Bun 版本**：参考 Bun 分支为 1.4.0，v2.4.5 声明 1.4.4。1.4.0 缺少
  `bun install --libc`，需要本地补丁；长期应把 LoongArch64 补丁 rebase 到 1.4.4。
- **WebKit 预编译包**：`c9ad5813` / `la64v1.0` / `mcmodel=medium`，对应 Bun 1.4.0。
  Bun 1.4.4 的 `WEBKIT_VERSION` 是 `d6375c72`，需要重新生成 loong64 预编译包。
- **JSC JIT**：JavaScript Baseline/DFG 已可用；Wasm OMG/FTL、Float16、部分
  SIMD 仍是 partial/WIP。Bun 的 Wasm（如 tree-sitter WASM）走 IPInt/BBQ，
  当前覆盖已足够。
- **LASX**：禁用；LSX 可用。
- **LTO/ASAN**：loong64 WebKit 预编译包不支持。
- **Node SEA（`build:node`）**：未移植（node-pty、ffi-rs、iroh、@opencode/pty）。
- **Desktop**：Electron 不支持 loong64，不在范围。
- **libc / 运行时**：只支持 glibc；产物实际要求 **glibc >= 2.38 + ICU 78.x**
  （只有 `libopentui.so` 是 2.36）。
- **持久 PTY / Iroh**：功能降级，不影响核心 TUI/Shell。

### 12.2 后续路线

1. **Bun 1.4.4**：rebase `claude/loong64-1.4.0-dev` → `bun-v1.4.4`，重新生成
   `d6375c72` 的 WebKit loong64 预编译包，去掉 opencode 的 `--libc` 兼容补丁。
2. **OpenTUI 0.9.13 上游化**：把 variants/FFmpeg/ABI/ffi 补丁整理成 PR，
   争取上游原生支持 loongarch64-linux。
3. **发布 prebuilt 包**：`@opentui/core-linux-loong64`、`@parcel/watcher-linux-loong64-glibc`、
   `@ff-labs/fff-bin-linux-loong64-gnu`、`@opencode/pty-linux-loong64-gnu`，
   让 opencode 构建不再依赖 sidecar 注入。
4. **CI**：在 LoongArch64 runner 上跑 `bun run check`、TUI 渲染测试、
   `pack` 产物校验；增加 `NativeArch.verify`（含 sidecar）、`objdump -T` 的
   GLIBC 上限、`readelf -d` 的 ICU/NEEDED 检查、归档无 `.map`。
5. **性能**：验证 JIT 热身后性能；评估 LSX 在 OpenTUI/FFmpeg 中的收益；
   评估 16K 页内核下的内存/映射行为。
6. **打包瘦身**：dev channel 的 `*.map` 目前会进入归档/npm 包（约 66 MB 未压缩）；
   发布构建应在 `pack.ts`/`postinstall.mjs` 过滤 `*.map`，或改用非 dev channel。
7. **运行时依赖**：在 CI/发布说明中固化 glibc、ICU、libstdc++ 要求；评估静态 ICU
   或随包 ICU。

---

## 13. 参考命令速查

> 当前一键构建见 14.10；以下保留组件级命令。

```bash
# 0) 工具链
bun --version
zig version

# 1) Bun（仅当需要从源码构建 Bun 时；当前使用 ~/tools/bin/bun 预编译包）
cd /your/path/bun
bun run build:release --build-dir=build/release-la64v10

# 2) OpenTUI
cd /your/path/opentui/packages/native
zig build -Doptimize=ReleaseFast -Dvideo=false

# 3) 原生依赖（路径按当前目录树）
cd /your/path/opencode/packages/core/node_modules/@parcel/watcher && npx node-gyp rebuild --release
cd /your/path/fff && cargo build -p fff-c --release
cd /your/path/bun-pty/rust-pty && cargo build --release
# rg：首版使用系统 /usr/bin/rg（15.1.0）

# 4) opencode（当前推荐一键）
cd /your/path/opencode
bash script/loong64-build.sh

# 手动等价：
# bash script/loong64-setup.sh
# OPENCODE_BUN_BOOTSTRAP=1 OPENCODE_TARGET=linux-loong64 \
#   bun run --cwd packages/cli build --skip-install
# bun run --cwd packages/cli pack

# 5) 验证
./packages/cli/dist/cli-linux-loong64/bin/opencode --version
```

---

## 14. 复现步骤（当前有效路径，2026-12-05 初版 / 2026-12-07 复核）

本节记录本次真正执行的命令与补丁，可以直接照着在新机器上复现 v2.4.5 的 loong64 CLI/TUI。

### 14.1 目录约定

```text
/your/path/opencode      本仓库，OpenCode 2.4.5
/your/path/opentui       OpenTUI 0.9.13 源码（官方 tarball 解压后 git init）
/your/path/bun-pty       bun-pty v0.4.11
/your/path/fff           fff v0.10.5
/your/path/nix-vendor    nix 0.25.1 + loongarch64 补丁
/your/path/lightningcss  lightningcss v1.32.0（Web UI 用原生绑定）
/your/path/rolldown      rolldown v1.2.5（Web UI 用原生绑定）
~/tools/bin/bun              Bun 1.4.0 loong64 bootstrap
```

所有 clone 都放在 `/your/path/` 下，不使用 `/tmp` 存放源码。
下文用 `$WORKSPACE` 指代这个目录；脚本在未设置 `LOONG64_WORKSPACE` 时会把
opencode 源码目录的上一级当作 `$WORKSPACE`。
`zig`、`rustc`、`cargo` 使用 AOSC 系统包，不再维护 `~/tools/pkg` 里的副本。

### 14.2 构建 OpenTUI 原生库

```bash
cd /your/path/opentui/packages/native
sh scripts/prepare-zig-deps.sh            # 使用仓库自带 zig-deps.tar.gz
zig build -Doptimize=ReleaseFast -Dvideo=false
```

产物：

```text
packages/native/lib/loongarch64-linux/libopentui.so   32 MB
packages/native/lib/loongarch64-linux/libopentui.a
```

`packages/native/build.zig` 需要三处修改：

```zig
// 1. 原生目标列表
.{ .zig_target = "loongarch64-linux-gnu.2.36", .output_name = "loongarch64-linux", .description = "Linux LoongArch64" },

// 2. FFmpeg 目标名（将来启用视频时）
.loongarch64 => "loongarch64",

// 3. translate-c 缺少 LoongArch64 架构宏
fn addLoongArchTranslateCMacros(translate: anytype, target: std.Build.ResolvedTarget) void {
    if (target.result.cpu.arch != .loongarch64) return;
    translate.defineCMacro("__loongarch_grlen", "64");
    translate.defineCMacro("__loongarch_frlen", "64");
    translate.defineCMacro("__loongarch_double_float", "1");
    translate.defineCMacro("__loongarch_hard_float", "1");
    translate.defineCMacro("__loongarch_lp64", "1");
}
```

并在 `miniaudio_translate`、`yoga_translate`、`addContextABIHeader` 三处
`addTranslateC(...)` 之后调用 `addLoongArchTranslateCMacros`。
这是 Zig 0.17.1 的 translate-c 缺陷，真正的 C 编译（aro）不受影响。

### 14.3 给 `@opentui/core@0.9.13` 打补丁

不重建 opentui 的 JS bundle，直接对 npm 包的 `chunk-bun-*.js` 打补丁：

```bash
cd /your/path/opencode
bun patch @opentui/core@0.9.13
# 编辑 node_modules/@opentui/core/chunk-bun-psrb5060.js：
#   1) pointerSize 增加 loong64
#   2) resolveNativeLibraryPath 增加 loong64 sidecar 分支
bun patch --commit 'node_modules/@opentui/core'
```

改动内容（已保存为 `patches/@opentui%2Fcore@0.9.13.patch`）：

```js
// 1) 指针宽度：bun-ffi-structs 内联在这里
var pointerSize =
  process.arch === "x64" || process.arch === "arm64" || process.arch === "loong64" ? 8 : 4;

// 2) 原生库定位：在原有平台分支之前插入 loong64 sidecar 分支，
//    其他平台（darwin/x64/arm64/win32）的行为保持不变
async function resolveNativeLibraryPath() {
  if (process.env.OPENTUI_LIB_PATH) return resolve2(process.env.OPENTUI_LIB_PATH);
  if (process.platform === "linux" && process.arch === "loong64") {
    return join2(dirname(process.execPath), "libopentui.so");
  }
  const asset = getNativeAssetDescriptor(getCurrentNodeAssetTarget());
  // ...原有 darwin / linux / win32 分支保持不变...
}

// 3) Bun 1.4.0 LoongArch64 的 FFI 栈参数 bug：超过 8 个参数时，栈上的 u32
//    参数会被错误打包，原生函数读到垃圾值。把“原生调用”的 u32 声明成 u64，
//    强制 Bun 使用 8 字节栈槽；C ABI 只取低 32 位，行为等价。
var LOONG64_FFI_ARGS = process.arch === "loong64";
function normalizeBunDefinitions(definitions) {
  return Object.fromEntries(
    Object.entries(definitions).map(([name, definition]) => [name, normalizeBunDefinition(definition, true)]),
  );
}
function normalizeBunDefinition(definition, isNativeCall) {
  return {
    args: isNativeCall && LOONG64_FFI_ARGS
      ? definition.args.map((arg) => (arg === "u32" ? "u64" : arg))
      : definition.args,
    // ...其余字段不变...
  };
}
```

> **这是本次移植最关键的运行时修复。** 没有它，任何参数超过 8 个、且第 9 个及
> 之后含 `u32` 的原生调用都会失败，典型表现：
>
> ```text
> NativeError: ot_markdown_read_leaf failed: InvalidArgument
> NativeError: ot_edit_buffer_get_range failed: InvalidArgument
> ```
>
> 前者在模型回复第一次渲染 Markdown 时弹出 “OpenCode crashed”，后者在启动时
> 记录 uncaught exception。根因在 Bun 1.4.0 的 LoongArch64 FFI 栈参数打包，
> 不在 OpenTUI 的 Zig 代码；OpenTUI 的单元测试和渲染本身都正常。
>
> 已用最小 C/FFI 程序验证：13 个参数中栈上的 `u32` 被传入非零垃圾值，而指针
> 参数本身正确。把原生调用的 `u32` 声明改为 `u64` 后，低 32 位正确，崩溃消失。
> 该补丁只影响 `dlopen` 的原生函数调用，不影响 `JSCallback` 回调参数。
>
> `OPENTUI_LOONG64_LIB` 只是构建时给 `build.ts` 找 sidecar 用的变量；运行时只用
> `OPENTUI_LIB_PATH` 或可执行文件同目录的 `libopentui.so`。

> 只加分支、不删除原分支很重要：opencode 的 `patchedDependencies` 对所有平台生效，
> 删除原分支会让 macOS/Windows/x64 构建失去 OpenTUI 原生库解析能力。loong64 构建时
> Bun 不会嵌入其他平台的 `import("@opentui/core-linux-x64")`，`NativeArch.verify`
> 已确认最终二进制只含 loong64 ELF。

> **Bun 1.4.0 的坑**：`bun patch --commit` 应用补丁时不会截断原文件，导致文件尾部
> 残留旧内容（表现为 “Unexpected }”）。解决方法是删掉该包的 store 目录后重新
> `bun install`：
>
> ```bash
> rm -rf node_modules/.bun/@opentui+core@0.9.13+*/
> bun install
> ```
>
> `script/loong64-setup.sh` 会自动检测并修复。

### 14.4 fff（`libfff_c.so`，v0.10.5）

必须与 `@ff-labs/fff-bun@0.10.5` 的 C ABI 对齐：

```bash
cd /your/path
git clone --depth 1 --branch v0.10.5 https://github.com/dmtrKovalenko/fff.git fff
cd fff
cargo build -p fff-c --release
# 产物 target/release/libfff_c.so（LoongArch ELF，约 10 MB）
```

### 14.5 bun-pty（`librust_pty.so`，v0.4.11）

bun-pty 0.4.11 通过 `portable-pty 0.8.1` 锁死 `nix 0.25.1`，而 nix 0.25.1 的
`sys/ioctl/linux.rs` 没有 loongarch64 分支，编译报 `could not find consts`。

把 nix 0.25.1 复制出来，给 generic ioctl 协议加上 `target_arch = "loongarch64"`：

```bash
mkdir -p /your/path/nix-vendor
cp -r ~/.cargo/registry/src/*/nix-0.25.1 /your/path/nix-vendor/
chmod -R u+w /your/path/nix-vendor/nix-0.25.1
cd /your/path/nix-vendor/nix-0.25.1
patch -p1 < /your/path/opencode/script/loong64-nix-0.25.1.patch
```

补丁内容（已保存在仓库 `script/loong64-nix-0.25.1.patch`）：LoongArch64 使用
asm-generic 的 ioctl 编码，把 `loongarch64` 加入 generic `consts` 的 cfg 列表即可。

然后：

```bash
cd /your/path
git clone --depth 1 --branch v0.4.11 https://github.com/sursaone/bun-pty.git bun-pty
cd bun-pty/rust-pty
cat >> Cargo.toml <<'EOF'

[patch.crates-io]
nix = { path = "/your/path/nix-vendor/nix-0.25.1" }
EOF
cargo build --release
```

`bun-pty/src/terminal.ts` 里有两个静态 `require`：`librust_pty.so` 和
`librust_pty_musl.so`。Bun 会把**两个**都嵌入。因此两个文件都必须换成 loong64，
否则 `NativeArch.verify` 会发现二进制里带 x86_64 片段：

```bash
cd /your/path/opencode
SRC=/your/path/bun-pty/rust-pty/target/release/librust_pty.so
DIR=node_modules/.bun/bun-pty@0.4.11/node_modules/bun-pty/rust-pty/target/release
cp "$SRC" "$DIR/librust_pty.so"
cp "$SRC" "$DIR/librust_pty_musl.so"
```

### 14.6 parcel-watcher 与 ripgrep

```bash
cd /your/path/opencode/packages/core/node_modules/@parcel/watcher
node /usr/lib/node-26/lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js \
  rebuild --release --nodedir=/usr/lib/node-26
```

ripgrep 16.0.0 没有官方 loong64 release。首版直接用系统 `rg`：

```bash
export OPENCODE_RIPGREP_BIN=/usr/bin/rg     # AOSC 提供 ripgrep 15.1.0
```

需要严格对齐 16.0.0 时，从源码 `cargo build --release` 后把
`OPENCODE_RIPGREP_BIN` 指到 `target/release/rg`。

### 14.7 OpenCode 源码补丁清单

| 文件 | 改动 |
| --- | --- |
| `packages/cli/script/build.ts` | 增加 `linux/loong64` 目标；loong64 关闭 `minify`/`bytecode`/`splitting`；parcel-watcher/fff 使用 sidecar 路径；iroh 置空；`bun install` 去掉 `--libc`；构建后复制 3 个 sidecar；`ws` 导出针对 Bun 1.4.0 调整 |
| `script/native-arch.ts` | ELF machine `258 -> "loong64"`；`verify` 支持 loong64 |
| `packages/cli/script/ripgrep.ts` | loong64 通过 `OPENCODE_RIPGREP_BIN` 使用本地 rg |
| `packages/cli/script/app-assets.ts` | loong64 用 Node + `--configLoader runner` 构建 Web UI，关闭 PWA，并传入本地 rolldown 绑定路径；绑定缺失时自动退化为无 Web UI |
| `packages/app/vite.config.ts` | `OPENCODE_DISABLE_PWA=1` 时不注册 `vite-plugin-pwa` |
| `packages/cli/script/postinstall.mjs` | 安装整个平台包 `bin/` 目录（主程序 + sidecar），npm 回退路径同样处理 |
| `packages/cli/script/pack.ts` | 顶层包 `cpu` 增加 loong64；tar 归档打包 `bin/` 下所有文件 |
| `packages/script/src/index.ts` | 允许 `OPENCODE_BUN_BOOTSTRAP=1` 时用 loong64 Bun 1.4.0 |
| `package.json` / `bun.lock` | 增加 `@opentui/core@0.9.13` patch；loong64 原生依赖（esbuild/rollup/fff） |
| `patches/@opentui%2Fcore@0.9.13.patch` | 新增：指针宽度、loong64 sidecar 定位、Bun FFI 栈参数兼容（见 14.3） |
| `script/loong64-setup.sh` | 新增，一次安装/修复所有 loong64 原生依赖 |

`build.ts` 里 loong64 的关键片段：

```ts
const loong64 = item.os === "linux" && item.arch === "loong64"

// parcel-watcher 没有 loong64 npm 包，从可执行文件同目录加载 sidecar
contents: loong64
  ? `import path from "node:path"
export default () => require(process.env.OPENCODE_PARCEL_WATCHER_PATH ?? path.join(path.dirname(process.execPath), "parcel-watcher.node"))`
  : `export default () => require(${JSON.stringify(parcelWatcherPackage)})`

// fff 覆盖 embeddedLibPath；findBinary() 在 loong64 返回 null，会自动回退到它
contents: `import path from "node:path"
export const embeddedLibPath: string | null = process.env.OPENCODE_FFF_LIB ?? path.join(path.dirname(process.execPath), "libfff_c.so")`

// 构建完成后复制 sidecar
await copyLoong64Sidecars(path.join(outdir, name, "bin"))
```

### 14.8 Web UI 的 loong64 依赖

Web UI 构建在 `buildAppArchive()` 里执行 `vite build`。loong64 上需要四个原生/兼容件：

| 组件 | loong64 方案 |
| --- | --- |
| esbuild | esbuild 的 postinstall 自动下载 `downloaded-@esbuild-linux-loong64-esbuild`，无需额外处理 |
| rollup | `@rollup/rollup-linux-loong64-gnu@4.62.4` 存在；用 `--os=* --cpu=*` 安装，再把 Bun 缓存 link 进 `node_modules` |
| lightningcss | 官方无 loong64 包；从源码构建 `lightningcss/node` crate，放置为 `lightningcss.linux-loong64-gnu.node` |
| rolldown | 官方无 loong64 绑定；从源码构建 `rolldown_binding`，放到 `packages/app/node_modules/.cache/rolldown-binding.linux-loong64-gnu.node` |
| tailwind oxide | 官方无 loong64 包；手工解包 `@tailwindcss/oxide-wasm32-wasi`（必须与 oxide JS 版本一致，当前 4.3.3） |

#### rolldown 原生绑定

```bash
cd /your/path
git clone --depth 1 --branch v1.2.5 https://github.com/rolldown/rolldown.git
cd rolldown
cargo build -p rolldown_binding --release
# 约 14 分钟（8 核）
cp target/release/librolldown_binding.so \
   target/release/rolldown-binding.linux-loong64-gnu.node
```

`script/loong64-setup.sh` 会把它链接到
`packages/app/node_modules/.cache/rolldown-binding.linux-loong64-gnu.node`。

rolldown 自带的 napi loader 没有 loong64 分支，只支持
`NAPI_RS_NATIVE_LIBRARY_PATH`。这个变量是 **napi-rs 全局变量**，如果直接设置，
`@tailwindcss/oxide` 也会去加载 rolldown 的 `.node`，导致 `Scanner` 丢失并报
`TypeError: Y is not a constructor`。因此 setup 脚本给 rolldown 的 loader 打一个
小补丁，改用私有变量 `ROLLDOWN_NATIVE_LIBRARY_PATH`：

```js
function requireNative() {
  if (process.env.ROLLDOWN_NATIVE_LIBRARY_PATH) try {
    return __require(process.env.ROLLDOWN_NATIVE_LIBRARY_PATH);
  } catch (err) {
    loadErrors.push(err);
  }
  else if (process.env.NAPI_RS_NATIVE_LIBRARY_PATH) try {
    // 原有逻辑
  }
}
```

#### lightningcss 原生绑定

```bash
cd /your/path
git clone --depth 1 --branch v1.32.0 https://github.com/parcel-bundler/lightningcss.git
cd lightningcss/node
cargo build --release          # 约 8.5 分钟
cp ../target/release/liblightningcss_node.so \
   /your/path/opencode/node_modules/.bun/lightningcss@1.33.0/node_modules/lightningcss/lightningcss.linux-loong64-gnu.node
# 1.32.0 / 1.33.0 等所有已安装版本各复制一份；setup 脚本会自动处理
```

#### tailwind oxide 的 WASI 回退

```bash
tmp=$(mktemp -d)
curl -fsSL -o "$tmp/p.tgz" \
  https://registry.npmjs.org/@tailwindcss/oxide-wasm32-wasi/-/oxide-wasm32-wasi-4.3.3.tgz
tar xzf "$tmp/p.tgz" -C "$tmp"
rm -rf node_modules/@tailwindcss/oxide-wasm32-wasi
mkdir -p node_modules/@tailwindcss/oxide-wasm32-wasi
cp -r "$tmp/package/." node_modules/@tailwindcss/oxide-wasm32-wasi/
```

#### 为什么 Web UI 构建要用 Node + runner loader

`packages/cli/script/app-assets.ts` 在 loong64 上改成：

```ts
const command = [
  Bun.which("node") ?? "node",
  "<vite>/bin/vite.js",
  "build",
  "--configLoader", "runner",
]
```

原因有三个：

1. **必须用 Node**：Bun 无法实例化 oxide 的同步 `napi-wasm` 模块，
   `require("@tailwindcss/oxide")` 会直接失败；Node 26 的 WASI 支持可以正常加载。
2. **必须用 `--configLoader runner`**：Vite 8 的 native config loader 在打包
   `@tailwindcss/oxide` 的 CommonJS 导出时会丢掉动态赋值的 `Scanner`，表现为
   `TypeError: Y is not a constructor`。runner 模式按普通 ESM 加载配置，问题消失。
3. **关闭 PWA**：`vite-plugin-pwa` 的 `closeBundle` 在当前 Vite 8 + rolldown 组合下
   先于输出落盘执行，`generateSW` 看到空 `dist` 就失败。loong64 构建设置
   `OPENCODE_DISABLE_PWA=1`，Web UI 仍可正常使用，只少了离线 Service Worker。

这些逻辑都封装在 `app-assets.ts` 里，构建时不再需要手动设置环境变量。

### 14.9 一键准备

```bash
cd /your/path/opencode
bash script/loong64-setup.sh
```

脚本的实际步骤见 8.6。它要求先构建好 fff、bun-pty、rolldown、lightningcss；
默认按 `LOONG64_WORKSPACE`（opencode 源码目录的上一级）推导路径，也可用
`BUN_PTY_LIB`、`ROLLDOWN_BINDING`、`LIGHTNINGCSS_BINDING` 覆盖。
`loong64-build.sh` 还会把 `OPENTUI_LOONG64_LIB` 和 `FFF_LOONG64_LIB` 默认指向
`$WORKSPACE/opentui/packages/native/lib/loongarch64-linux/libopentui.so` 和
`$WORKSPACE/fff/target/release/libfff_c.so`。不要把 `~/tools/env.sh` 放在 PATH
前面：它包含的 `~/tools/pkg/usr/bin` 是早期解包的 Zig/Rust 副本，见 3.2/4.1。

### 14.10 构建与打包

一键脚本（推荐，会自动设置 `LOONG64_WORKSPACE` 和 sidecar 路径、跑 14.9 的准备步骤、构建内嵌 Web UI，并生成归档与 npm 包）：

```bash
cd /your/path/opencode
bash script/loong64-build.sh
# 本机实测约 2.5 分钟（含 Web UI 的 Vite 构建与 brotli 压缩）
# 只要 CLI、不要 Web UI：LOONG64_WEB_UI=0 bash script/loong64-build.sh
```

等价的逐步命令：

```bash
cd /your/path/opencode
export PATH="$HOME/tools/bin:$PATH"        # Bun 1.4.0 loong64
export OPENCODE_BUN_BOOTSTRAP=1            # 允许 1.4.0 代替 1.4.4
export OPENCODE_RIPGREP_BIN=/usr/bin/rg
export OPENCODE_CHANNEL=dev
export OPENCODE_VERSION=2.4.5-loong64.1    # build 与 pack 必须使用同一个版本号
export LOONG64_WORKSPACE=/your/path
export OPENTUI_LOONG64_LIB="$LOONG64_WORKSPACE/opentui/packages/native/lib/loongarch64-linux/libopentui.so"
export FFF_LOONG64_LIB="$LOONG64_WORKSPACE/fff/target/release/libfff_c.so"

cd packages/cli
OPENCODE_TARGET=linux-loong64 bun run build --skip-install

cd /your/path/opencode
bun run --cwd packages/cli pack
```

`pack` 会在仓库根部生成：

```text
dist/archives/opencode-linux-loong64.tar.gz
dist/npm/opencode-cli-<version>.tgz
dist/npm/opencode-cli-linux-loong64-<version>.tgz
```

### 14.11 验收

```bash
cd /your/path/opencode
BIN=packages/cli/dist/cli-linux-loong64/bin
file "$BIN/opencode"
LC_ALL=C readelf -h "$BIN/opencode" | grep Machine
"$BIN/opencode" --version
"$BIN/opencode" --help >/dev/null

# 运行时依赖：最高 GLIBC / NEEDED
objdump -T "$BIN/opencode" | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1
LC_ALL=C readelf -d "$BIN/opencode" | grep NEEDED

# 解包归档到固定目录，验证 sidecar 是从 execPath 同目录加载的
mkdir -p ~/opencode-loong64
tar xzf dist/archives/opencode-linux-loong64.tar.gz -C ~/opencode-loong64
~/opencode-loong64/opencode --version
ls ~/opencode-loong64
# dev 构建：opencode、3 个 sidecar、3 个 .map；发布版建议过滤 .map

# TUI（需要一个终端；无显示环境可用 script 分配 pty）
BIN="$HOME/opencode-loong64/opencode"
HOME=/tmp/ochome TERM=xterm-256color \
  timeout 20 script -qec "$BIN --standalone /tmp" /tmp/tui.log
```

TUI 启动后应看到 OpenCode 界面、输入框和状态栏；退出后终端状态正常恢复。

产物位置速查：

| 用途 | 路径 |
| --- | --- |
| 直接运行（构建输出） | `/your/path/opencode/packages/cli/dist/cli-linux-loong64/bin/opencode` |
| 分发归档 | `/your/path/opencode/dist/archives/opencode-linux-loong64.tar.gz` |
| npm 平台包 | `/your/path/opencode/dist/npm/opencode-cli-linux-loong64-2.4.5-loong64.1.tgz` |
| npm 顶层启动器 | `/your/path/opencode/dist/npm/opencode-cli-2.4.5-loong64.1.tgz` |
| 长期安装示例 | `~/opencode-loong64/`（解包归档所得；dev 构建含 4 个主文件 + 3 个 `.map`） |

> 不要把 `/tmp/oc-web`、`/tmp/oc-final` 当成安装位置，它们只是验证时的临时解包副本。

### 14.12 后续工作

1. **Bun 1.4.4**：把 phorcys 的 loong64 补丁 rebase 到 `bun-v1.4.4`，
   重新生成对应 WebKit commit 的预编译包，去掉 `OPENCODE_BUN_BOOTSTRAP`。
   同时确认 1.4.4 是否修复了 LoongArch64 FFI 的 u32 栈参数 bug；修复后可去掉
   14.3 的 `u32 -> u64` 兼容补丁。
2. **OpenTUI 上游化**：把 `build.zig` 的 loongarch64 目标、translate-c 宏修复、
   `@opentui/core` 的指针宽度/sidecar 定位整理成上游 PR。
3. **FFmpeg**：为 `loongarch64-linux` 增加目标，启用视频解码。
4. **rolldown / lightningcss 上游化**：把 loong64 绑定和 `--configLoader runner`
   的需求反馈给上游，争取官方发布 loong64 包。
5. **日常升级**：`bash script/loong64-build.sh` 即可完成 setup + build + pack；
   版本号默认取根 `package.json` 的 version 加 `-loong64.1`，可用 `OPENCODE_VERSION` 覆盖。
6. **v2.4.6+**：本机已固定 bun/opentui/zig/rust 工具链与 ffmpeg/lightningcss 构建方式，
   升级 opencode 时只需要重新跑第 14 节；opencode 本身补丁集中在
   `build.ts`/`native-arch.ts`/`postinstall.mjs`/`pack.ts`/`ripgrep.ts` 与一个 opentui patch。

---

---

## 附录 A：参考分支的关键改动索引

### A.1 `opencode-loong64`（V1）

```text
script/loong64-setup.sh
  - bun install --os=* --cpu=* @opentui/core / @parcel/watcher / @ff-labs/fff-bun
  - 手工安装 @esbuild/linux-loong64、@tailwindcss/oxide-wasm32-wasi
  - 把 @rollup/rollup-linux-loong64-gnu、oxide-wasm32-wasi link 进 bun cache links

packages/opencode/script/build.ts
  - allTargets 增加 linux/loong64
  - 解析并复制 libopentui.so / parcel-watcher.node / libfff_c.so
  - 注入 OpenTUI 原生库加载、fff embeddedLibPath、parcel-watcher sidecar
  - loong64 关闭 minify / splitting
  - Vite 构建挂起规避
  - npm 安装器打包 sidecar

packages/opencode/script/postinstall.mjs
  - 把 package bin 目录下所有文件（不只主二进制）拷贝到安装目录

packages/core/src/filesystem/watcher.ts
  - loong64 优先从 process.execPath 同目录加载 parcel-watcher.node

packages/opencode/src/index.ts
  - 提前 await import("@opentui/core")

package.json
  - 增加 @esbuild/linux-loong64、@ff-labs/fff-bun、@tailwindcss/oxide-wasm32-wasi
```

### A.2 `bun-loong64` / WebKit / Zig

```text
scripts/build/config.ts
  - Arch 增加 loongarch64；loongarch64 分支；Cross target

scripts/build/deps/webkit.ts
  - WebKit 预编译 URL / 缓存 key / ICU 静态链接
  - -mcmodel=medium
  - ENABLE_JIT / ENABLE_C_LOOP=OFF / WTF+JavaScriptCore+bmalloc targets

scripts/build/deps/tinycc.ts
  - loongarch64-gen/link/asm.c；TCC_TARGET_LOONGARCH64

scripts/build/deps/zlib.ts
  - loongarch64 使用 generic kernels + WITH_ALL_FALLBACKS

scripts/build/deps/boringssl.ts
  - patches/boringssl/loongarch64-target.patch

scripts/build/flags.ts
  - -march=la64v1.0
  - -DHWY_DISABLED_TARGETS=1099511627776（禁用 LASX）
  - loong64 关闭 gc-sections / ICF
  - loong64 关闭 stat 系列 --wrap

scripts/build/rust.ts
  - rustTarget/allRustTargets/CPU 增加 loongarch64

src/platform/linux.rs
  - LoongArch64 syscall6 ABI

src/jsc/bindings/BunProcess.cpp
  - process.arch = "loong64"

src/runtime/ffi/ffi_body.rs
  - /usr/include/loongarch64-linux-gnu、/usr/lib/loongarch64-linux-gnu

WebKit loong64jit
  - offlineasm/loongarch64.rb
  - LOONGARCH64Assembler / MacroAssemblerLOONGARCH64
  - Baseline JIT / LLInt / Yarr JIT / Wasm IPInt / BBQ / DFG / FTL（逐步完善）
```

---

## 附录 B：产物验收脚本

```bash
#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

BIN="${1:-./packages/cli/dist/cli-linux-loong64/bin/opencode}"
DIR="$(dirname "$BIN")"

echo "== binary"
file "$BIN"
LC_ALL=C readelf -h "$BIN" | grep -E "Class|Machine|Type"

echo "== sidecars"
for f in libopentui.so parcel-watcher.node libfff_c.so; do
  test -f "$DIR/$f" || { echo "missing $f"; exit 1; }
  file "$DIR/$f"
done

echo "== glibc requirements"
for f in "$BIN" "$DIR/parcel-watcher.node" "$DIR/libfff_c.so" "$DIR/libopentui.so"; do
  printf '%s: ' "$(basename "$f")"
  objdump -T "$f" 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1
done

echo "== needed libraries"
readelf -d "$BIN" | grep NEEDED

echo "== version"
"$BIN" --version

echo "== smoke"
"$BIN" --help >/dev/null

echo "OK"
```

> 脚本开头的 `export LC_ALL=C` 是必要的：本机 `readelf` 在中文 locale 下会输出
> “系统架构”而不是 “Machine”，否则 `grep` 会失败。
>
> 如果目标机没有 ICU 78，`readelf -d` 里的 `libicui18n.so.78` / `libicuuc.so.78`
> 会在启动时失败；见 0.2。归档检查还应确认没有意外的 `.map`：

```bash
tar tzf dist/archives/opencode-linux-loong64.tar.gz
```

## 附录 C：本次分析涉及的实际版本差异（重要）

参考分支是在 V1 代码上验证的，直接套用到 v2.4.5 会踩到以下具体差异：

| 差异点 | V1 参考 | v2.4.5 | 影响 |
| --- | --- | --- | --- |
| 构建目录 | `packages/opencode/script/build.ts` | `packages/cli/script/build.ts` | 补丁路径需迁移 |
| watcher 文件 | `packages/core/src/filesystem/watcher.ts` | `watcher-binding.ts` + `watcher.ts` | sidecar 回退点在 `watcher-binding.ts` |
| fff | `@ff-labs/fff-bun` 0.9.x | 0.10.5（带 `patches/`） | 在现有 patch 基础上增加 embedded 覆盖 |
| OpenTUI | 0.4.5 | 0.9.13（Rust/Zig 新构建） | 需要重新做 variants/FFmpeg/ABI 补丁 |
| Zig | 0.15.2 | 0.17.1 | AOSC 原生提供，直接用系统 zig |
| Bun | 1.3.14 / 1.4.0 | 1.4.4 | 1.4.0 缺少 `--libc`；WebKit commit 不同 |
| WebKit | c9ad5813 | d6375c72（1.4.4） | 需重新生成预编译包 |
| ripgrep | 无内置 | 16.0.0 内置 | 需要 loong64 rg 或系统 rg |
| NativeArch | 无 | `script/native-arch.ts` | 必须识别 ELF 258 |

---

**文档结束。**
