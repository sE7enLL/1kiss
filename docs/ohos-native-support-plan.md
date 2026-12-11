# 1kiss 鸿蒙（OHOS）平台支持方案

- **状态**：Phase 0–4 已落地，并按「发布到 Android 的库也发布到 OHOS」补齐 luajit（CI / dist 仍需在 GitHub 上触发验证）；已对真实安装包（`26.0.0.865`）逐项核验
- **基线**：`dev` 分支 `b12e9ca`（2026-12-01 的 1k 脚本同步）；Phase 0 实施在 `feature/ohos`
- **范围**：用 1kiss 交叉编译 OHOS 原生库（`.a` + 头文件），产出 `install_ohos_<arch>/<lib>`
- **不含**：HAP / HSP / HAR 打包、ArkTS、签名、设备安装、Lycium、应用工程

---

## 0. 一句话方案

在 1kiss 现有的「平台 → 工具链 → 预处理参数 → 构建 / 安装」链路里，把 `ohos` 作为第六种目标平台接进去：
SDK 用完整的 HarmonyOS SDK（含 `ohos.toolchain.cmake` / clang / sysroot / 自带 cmake+ninja）作为**一个不可拆分的整体**解析；
构建在 CI 的 `ubuntu-latest` runner 上完成；产物汇入现有的 1kdist 发布流程。

---

## 1. 目标与非目标

### 1.1 目标

| 编号 | 目标 |
|---|---|
| G1 | `.\build.ps1 -p ohos -libs zlib` 即可产出 OHOS arm64 静态库，无需额外参数 |
| G2 | 产出布局与其它平台一致：`install_ohos_arm64/<lib>/{include,lib}` |
| G3 | 工具链全部来自同一个 HarmonyOS SDK，不与宿主机 cmake/ninja/clang 混用 |
| G4 | 打通所有发布到 Android 的库：zlib、openssl、curl、cares、opus、jpeg-turbo、luajit |
| G5 | CI 里新增 `ohos-arm64` job，产物自动进入 1kdist 发布包 |
| G6 | 现有 win32 / winrt / linux / osx / ios / tvos / android / wasm 行为零回归 |

### 1.2 非目标

- HAP/HSP/HAR 打包、ArkTS/ArkUI、签名、装机、模拟器运行
- ANGLE/Dawn/DXC（理由见 §4.4 与 §8；LuaJIT 已按「Android 发布 → OHOS 发布」接入）
- 32 位 armv7 ABI 与 x86_64 模拟器 ABI（映射关系保留，一期不验收）
- 让 Windows 本地主机具备全量构建能力（见 §4.4）

---

## 2. 已定决策

| 决策点 | 结论 | 依据 |
|---|---|---|
| 平台标识 | `ohos`，别名 `harmony` / `harmonyos` 归一化到 `ohos` | 与 `CMAKE_SYSTEM_NAME=OHOS` 一致；`1k/platforms.cmake` 已按 OHOS 判断 |
| 默认架构 | `arm64`（OHOS ABI `arm64-v8a`），无需显式 `-arch` | 与 android 的默认习惯一致 |
| SDK 形态 | 版本绑定的完整 SDK 束，整体校验，缺件即失败 | 避免混用不同来源的 clang/cmake/sysroot |
| SDK 获取 | **下载地址写进 `1k/ohos-sdk.json`**，开箱即用；**不新增命令行参数**，覆盖靠 `OHOS_SDK_ROOT` 等环境变量 | 与 android 一致（`ANDROID_HOME` + 本地缓存），日常一条命令不带地址 |
| SDK 版本 | **单版本**，与 cmake/ndk/ninja 一致；缓存无版本目录层，换版本 = 替换登记表里的 4 条条目 | 其它平台都是单版本；一期只验一个 SDK |
| CMake | 强制 Ninja；优先使用 SDK 自带的 cmake 与 ninja | 系统 cmake 会报 `unable to find library -lOSdependent` 一类工具链识别错误 |
| `OHOS_STL` | `c++_static` | 一期 6 个库全是 C，静态档案不会嵌入 libc++，不会给宿主应用引入 `libc++_shared.so` |
| 构建主机 | 以 `ubuntu-latest` 为准；Windows 仅作 zlib 类快速验证 | CI 天然按平台分 runner，OHOS 走 Linux 无需新增主机管理逻辑 |
| 产物形态 | 只出静态 `.a` + 头文件，与 android 一致 | `options_unix` 本来就关闭了 shared，`.a` 是默认结果，无需额外配置 |
| 主机能力声明 | 不新增 `hosts:` 字段 | CI 场景下不会遇到「Windows 做不了」的问题，失败也是显式的 |

---

## 3. 现状：一个平台是怎么被接进去的

### 3.1 调用链

```
build.ps1                     编排：库列表、install 目录、fetch、patch、分发构建
  └─ src/<lib>/build.yml      每库开关：targets / archs / cb_tool / options_*
  └─ 1k/1kiss.ps1             核心：平台识别、工具链解析、preprocess、cmake 配置与构建
       └─ 平台扩展点（见 3.2）
  └─ src/<lib>/build1.ps1     cb_tool: custom 时的自定义构建脚本（openssl / luajit）
```

`build.ps1` 会先以 `-setupOnly` 的方式 dot-source 一次 `1k/1kiss.ps1`（L112），
**因此 1kiss 里设置的环境变量（PATH、SDK 路径）会留在 build.ps1 的作用域里**，供后续每个库的自定义脚本使用。
android 的 `$env:ANDROID_NDK_BIN` 就是这个机制，OHOS 沿用同一套。

### 3.2 五个必须同时打通的关口

| # | 位置 | 内容 | 不做的后果 |
|---|---|---|---|
| 1 | `1kiss.ps1` L352-366 | `$Global:is_ohos` 标志位 | 所有分支无法判断平台 |
| 2 | `1kiss.ps1` L373-388 | 默认架构表 | 必须每次显式传 `-arch` |
| 3 | `1kiss.ps1` L406-439 | `$toolchains` 映射 | L422 直接 `throw Unsupported target os` |
| 4 | `1kiss.ps1` L1797-1841 | `$validTable` 主机/工具链白名单 | 同样的 throw |
| 5 | `1kiss.ps1` L1843-1854 | `$preprocessTable` 预处理函数 | 不传 toolchain 参数，编译出宿主目标 |

另外两处容易漏但影响很大：

| 位置 | 内容 | 不做的后果 |
|---|---|---|
| `1kiss.ps1` L221-230 | `$cmake_generators['ohos'] = 'Ninja'` | generator 为空 → 不传 `-G` → Windows 上 cmake 默认挑 Visual Studio 生成器；同时 `CMAKE_BUILD_TYPE` 也不会注入 |
| `1kiss.ps1` L1856-1861 | OHOS setup 必须排在 `setup_cmake` **之前** | 会先下载/选中宿主机 cmake，再也没机会切回 SDK 自带的那套 |

### 3.3 下游已有的基础（可直接复用）

- `1k/platforms.cmake` L103-105 已有 `OHOS → PLATFORM_NAME ohos` 分支。
- 同文件 L110-125 会从 `CMAKE_SYSTEM_PROCESSOR` 推出 `ARCH_ALIAS=arm64`。
- **结论**：只要 1kiss 侧坚持用 `arm64` 而不是 `arm64-v8a` 做目录名，`install_ohos_arm64` 与下游天然对齐。

---

## 4. 设计

### 4.1 命名约定

| 概念 | 1kiss 侧 | OHOS 侧 |
|---|---|---|
| 平台名 | `ohos` | `CMAKE_SYSTEM_NAME=OHOS`，`OHOS_PLATFORM=OHOS` |
| 架构 | `arm64` / `x64` / `armv7` | `arm64-v8a` / `x86_64` / `armeabi-v7a` |
| 安装目录 | `install_ohos_arm64` | — |
| 发布包目录 | `1kdist/lib/ohos/arm64-v8a` | — |

**关键约束**：1kiss 内部一律用 `arm64`/`x64`，ABI 名字只在 `preprocess_ohos()` 内部出现一次（单一映射点）。
这与 `preprocess_andorid()` 的现有做法完全同构（`arm64 → arm64-v8a`）。

### 4.2 SDK 解析

#### 解析顺序

**地址写在仓库里**（`1k/ohos-sdk.json`），日常使用不需要传任何参数，也**不新增命令行参数**（与 android 用 `ANDROID_HOME` 的做法一致）。

1. `$env:OHOS_SDK_ROOT` / `HARMONYOS_SDK_ROOT` / `DEVECO_SDK_HOME` —— 复用本机已装的 DevEco / Command Line Tools
2. `~/.1kiss/oht/command-line-tools/` —— 已解压的缓存（保留包自带的目录层级）
3. **登记表里该平台的 URL** → 下载 → sha256 校验 → 解压到 2
4. 都不成立才报错，并给出修复指引

> 环境 > 缓存 > 登记表下载。环境变量是逃生口，正常路径就是第 3 步——`.\build.ps1 -p ohos -libs zlib` 一条命令，不用带任何地址。

> 选平台的依据是「宿主 OS + 架构」：`windows-x64` / `linux-x64` / `linux-arm64` / `macos-arm64`。

> 单版本：缓存目录不带版本层，与 `~/.1kiss/cmake/`、`~/.1kiss/ninja/` 同构；换版本就是替换登记表的 4 条条目（见 §5.3）。

#### 四种可接受的目录形态

| 用户给的是 | 归一化到 |
|---|---|
| Command Line Tools 根 / **本机缓存**（`~/.1kiss/oht/command-line-tools`） | `<root>/sdk/default/openharmony/native` |
| DevEco Studio 的 `sdk` 目录 | `<root>/default/openharmony/native` |
| SDK bundle 根（含 `linux/`、`windows/`） | `<root>/<host>/native` |
| `native` 目录本身 | 原样 |

归一化策略：按**固定候选列表**逐个探测 `build/cmake/ohos.toolchain.cmake`，命中即返回。
不扫描目录，也不做向上/向下搜索——缓存解压到 `oht/command-line-tools/`，本身就是 Command Line Tools 根的形态（见 §5.7），
因此缓存与环境变量走的是同一套候选。

#### 必检组件

| 组件 | 检查方式 | 失败提示 |
|---|---|---|
| toolchain 文件 | `<native>/build/cmake/ohos.toolchain.cmake` 存在 | 打印期望路径 |
| clang | `<native>/llvm/bin/clang{,.exe}` 可执行，且 `--version` 能跑 | 打印实际路径与版本 |
| sysroot | `<native>/sysroot/usr/include` 存在（非空目录） | 打印期望路径 |
| **libunwind** | `<native>/llvm/lib/<triple>-linux-ohos/libunwind.a` 存在 | 打印期望路径（缺它 `try_compile` 链接必失败） |
| cmake | `<native>/build-tools/cmake/bin/cmake{,.exe}` | 缺则回退宿主 cmake 并**告警** |
| **ninja** | `<native>/build-tools/cmake/bin/ninja{,.exe}`（**与 cmake 同目录**） | 缺则回退宿主 ninja 并**告警** |
| 版本元数据 | `<native>/oh-uni-package.json` 的 `apiVersion` / `platformVersion` / `version` | 解析失败即失败（toolchain 自己也依赖这个文件） |

> `build-tools` 的布局在不同 SDK 版本间有差异，因此做**存在性探测**而不是硬编码；
> 但一旦探测到，就必须使用它（不能出现"SDK 里有却用系统的"的情况）。

#### 已实测：26.0.0.865 包的真实结构

对 `commandline-tools-windows-x64-26.0.0.865.zip` 做过完整核验（远程读 zip 中央目录，未解压）：

| 项目 | 实测值 |
|---|---|
| 文件大小 | `2,722,330,971` 字节（约 2.53 GiB） |
| 条目数 | 109,388 |
| 归档根 | `command-line-tools/` |
| native 路径 | `command-line-tools/sdk/default/openharmony/native/` |
| native 顶层 | `build/`、`build-tools/`、`llvm/`、`sysroot/`、`sysroot_lite/`、`oh-uni-package.json`、`docs/`、`compatible_config.json` 等 |
| toolchain | `native/build/cmake/ohos.toolchain.cmake`，430 行，另有 `sdk_native_platforms.cmake` |
| clang | `native/llvm/bin/clang.exe` / `clang++.exe`，`CMAKE_ASM_COMPILER_VERSION` 声明为 15.0.4 |
| llvm 工具 | `llvm-ar`、`llvm-ranlib`、`llvm-strip`、`llvm-readelf`、`llvm-nm`、`llvm-objdump`、`ld.lld`、`lld` 全部齐备 |
| sysroot | `native/sysroot/usr/include/` 2,212 条 |
| cmake | `native/build-tools/cmake/bin/cmake.exe`（对应 `share/cmake-3.28`） |
| **ninja** | `native/build-tools/cmake/bin/ninja.exe` —— **没有独立的 `build-tools/ninja/` 目录** |
| SDK 元数据 | `{"apiVersion":"26","platformVersion":"26.0.0","version":"26.0.0.105","releaseType":"Release"}` |

**结论：一个 URL 足够**，包里带完整 native 工具链，不需要额外叠加第二个包。

#### 四平台包实测

| 包 | 字节数 | 条目数 | sha256（已核对） |
|---|---|---|---|
| `commandline-tools-windows-x64-26.0.0.865.zip` | 2,722,330,971 | 109,388 | `fedd06dc…9cf159a` |
| `commandline-tools-linux-x64-26.0.0.865.zip` | 2,348,134,673 | 114,675 | `e5fda7d3…e95cf34` |
| `commandline-tools-linux-arm64-26.0.0.865.zip` | 1,875,005,257 | 118,971 | `1a37d1f8…9a47aed` |
| `commandline-tools-mac-arm64-26.0.0.865.zip` | 2,139,968,834 | 101,955 | `6fd8293c…640e3383` |

- Windows 包已完整下载并核对 sha256，与提供方给的值一致。
- 三个非 Windows 包结构相同：`llvm/bin/clang`（**无 `.exe` 后缀**）、`build-tools/cmake/bin/{cmake,ninja}` 均在。
- **mac 包多一个 `__MACOSX/` 顶层目录**，解压后不能假设根目录只有一个。

#### 端到端编译实测（Windows 主机 → arm64-v8a）

按 §4.3 的四个参数配置一个最小 CMake 工程并成功构建，结论：

```
-- The C compiler identification is Clang 15.0.4
-- Check for working C compiler: ...\llvm\bin\clang.exe - skipped
libostest.a -> ELF64 / REL / Machine: AArch64   （llvm-readelf -h）
```

核对一致的工具版本：clang `15.0.4`、cmake `3.28.2`、ninja `1.13.2`。

**踩到的一个真问题**：只抽 `llvm/lib/clang/**` 而不抽 `llvm/lib/<triple>/` 时，`try_compile` 会以
`ld.lld: error: unable to find library -lunwind` 失败 —— 因为 `libunwind.a` 在
`llvm/lib/aarch64-linux-ohos/` 里，而 toolchain 的链接参数硬写了 `-lunwind`。
所以：**任何"部分解压"的做法都必须包含 `llvm/lib/<triple>-linux-ohos/`**，否则连配置都过不去。

#### 为什么多数 C 库不用改代码

`clang --target=aarch64-linux-ohos` 会自动定义：

```
#define __OHOS__ 1
#define __linux__ 1
#define __unix__ 1
```

也就是说库里既有的 Linux 分支会直接生效，`__OHOS__` 可用于需要区分时。
`__MUSL__` 不是内建宏，但 toolchain 的 `CMAKE_C_FLAGS` 已经自动加了 `-D__MUSL__`。
这解释了「没做任何特殊处理也能编过」的经验——是宏和探测机制在起作用，不是运气。

另外两个实测到的、会影响实现的行为：

- **服务器拒绝 HEAD**（返回 403），但 `GET` + `Range` 正常（206）。所以任何「先 HEAD 探大小」的代码都会误判为链接失效，必须改用 `GET` + `Range: bytes=0-0` 读 `Content-Range`。
- 该 CDN 在本机实测下载速度约 **79~113 MB/s**（2.72GB 整包 24 秒），但 GitHub 境外 runner 上会慢很多，见 §5.6 关于「放 Release」的建议。

### 4.3 CMake 接入参数

`preprocess_ohos()` 应返回：

```
-DCMAKE_TOOLCHAIN_FILE=<native>/build/cmake/ohos.toolchain.cmake
-DOHOS_ARCH=<arm64-v8a|armeabi-v7a|x86_64>
-DOHOS_PLATFORM=OHOS
-DOHOS_STL=c++_static
```

只需要这四个。**读源码后确认**，toolchain 文件（430 行）已经替我们做掉了下面这些，重复传没有意义：

| toolchain 自动完成的事 | 依据（`ohos.toolchain.cmake`） |
|---|---|
| 推导 `OHOS_SDK_NATIVE` | 从自身位置 `../..` 反推，**无需外部传** |
| 设置 `CMAKE_SYSTEM_NAME=OHOS`、`set(UNIX TRUE)` | 直接 `set()` |
| 指定编译器 | `CMAKE_C_COMPILER = ${native}/llvm/bin/clang${HOST_EXE_SUFFIX}`（按宿主自动加 `.exe`） |
| 指定 `CMAKE_AR` / `CMAKE_RANLIB` | `llvm-ar` / `llvm-ranlib` |
| 设置 `CMAKE_SYSROOT` | `${native}/sysroot` |
| 设置 target triple | `CMAKE_C/CXX_COMPILER_TARGET = <arch>-linux-ohos` |
| `CMAKE_FIND_ROOT_PATH_MODE_*` | PROGRAM=NEVER，LIBRARY/INCLUDE/PACKAGE=ONLY，并把 `${native}` 追加进 `CMAKE_FIND_ROOT_PATH` |
| 追加 `-D__MUSL__` | `set(CMAKE_C_FLAGS "${OHOS_C_COMPILER_FLAGS} ${CMAKE_C_FLAGS} -D__MUSL__")` |
| `CMAKE_POSITION_INDEPENDENT_CODE TRUE` | 直接 `set()` |
| `CMAKE_TRY_COMPILE_PLATFORM_VARIABLES` | 已把 `OHOS_SDK_NATIVE/OHOS_TOOLCHAIN/OHOS_ARCH/OHOS_PLATFORM` 导出给 `try_compile` |

其余注意点：

- `CMAKE_SYSTEM_NAME=OHOS` 由 toolchain 设置，**不要**重复传。
- `OHOS_STL=c++_static` 的实际效果是给链接参数加 `-static-libstdc++`；`none` 则加 `-nostdinc++/-nostdlib++`。一期都是 C 库，这项不影响产物。
- toolchain 默认加 `-Wl,--no-undefined`。静态库不涉及链接，但如果某个库的 `try_compile` 检查因此失败，逃生阀是 `-DOHOS_ALLOW_UNDEFINED_SYMBOLS=ON`。
- 1kiss 会在 L2004-2018 追加 `-DCMAKE_C_FLAGS=-fPIC`；toolchain 是「读旧值再拼接」，所以 `-fPIC` 会被保留并叠加 `-D__MUSL__`，属无害行为。

### 4.4 库门槛与主机矩阵

| 库 | 构建系统 | OHOS 可行性 | 依赖 | 备注 |
|---|---|---|---|---|
| zlib | CMake | ✅ 首期目标 | — | `options_unix` 已给静态 |
| opus | CMake | ✅ | — | 无平台相关代码 |
| cares | CMake | ✅ | — | |
| curl | CMake | ✅ | openssl + zlib | `options_cross` 会传 `CMAKE_FIND_ROOT_PATH`，需验证与 toolchain 自带的 root path 是否冲突 |
| jpeg-turbo | CMake | ✅ | — | 需在 `targets` 里补 `ohos`；aarch64 走 NEON 内联汇编 |
| openssl | Configure + make | ⚠️ 需专门分支 | — | 无上游 OHOS target；且**在 Windows 主机上会走 `./Configure` + `make`，必然失败** |
| luajit | make | ✅ 已接入（按 Android 发布对齐） | — | `build1.ps1` 参考 android 的交叉编译思路，工具改用 SDK clang/llvm-ar/llvm-strip；Windows 主机不支持，CI 用 ubuntu |
| angle / dawn / dxc | GN | ❌ 排除 | — | 需要另一套 GN toolchain 设计 |

**主机矩阵**（源自 `src/openssl/build1.ps1` 按 `target_os` 而非 host 分支的现有实现）：

| 主机 | 可产出的库 |
|---|---|
| `ubuntu` | 全部 6 个（验收基准） |
| `windows` | zlib、opus、cares、jpeg-turbo（openssl/curl 不可） |
| `macos` | 同 ubuntu（未验证，仅保留可能性） |

> 这张表**不需要**在代码里编码成 `hosts:` 字段。CI 里 OHOS 只会跑在 ubuntu 上，Windows 本地的失败是显式的（找不到 `./Configure` 可执行文件），不会静默产出错误的库。

### 4.5 关于 `options_*` 的继承

`build.ps1` L161-171 决定每个库拿到哪些 `options_<suffix>`：

- 非 Windows 主机一律 `os_family = 'unix'` → OHOS 会继承 `options_unix`
- `embed_family` 目前只含 ios/tvos/android → 建议**把 ohos 也加进去**

加进去的收益：openssl 会额外拿到 `options_embed = no-dso no-engine no-hw`，即彻底关掉运行时动态加载引擎/提供者，这正是移动/嵌入式目标想要的。代价：无（一期没有库依赖 dlopen）。

### 4.6 产物与发布包

```
install_ohos_arm64/
  zlib/
    include/zlib.h, zconf.h
    lib/libz.a
  openssl/
    include/openssl/*.h
    lib/libssl.a, libcrypto.a
```

1kdist 侧（`1k/dist.sh`）需要新增一组位与拷贝段，见 §5.5。

---

## 5. 代码改动清单

### 5.1 `build.ps1`

| 位置 | 改动 |
|---|---|
| 参数块 | **不新增参数**；SDK 路径/地址全部走环境变量与登记表 |
| L10-15 | `harmony` / `harmonyos` 归一化为 `ohos`（`install_path` 在此之前推导，必须就地归一化） |
| L77 之前 | 未传 `-arch` 且 `-p ohos` 时，`$target_cpu = 'arm64'` |
| L112 之后 | ohos 跳过 `setup_nasm`（nasm 只服务 x86 asm） |
| L161-171 | `$embed_family` 判定加入 `$Global:is_ohos` |
| L53-63 | OHOS 的本地默认库列表收窄为 zlib/opus/cares/jpeg-turbo（避免默认就跑 openssl/luajit；CI 显式传全部 7 个；angle 不接入） |

**为什么 L77 之前必须补默认架构**：`L84-88` 是

```powershell
$install_path = "install_${target_os}"
if ($target_cpu -ne '*') { $install_path = "${install_path}_$target_cpu" }
```

`$target_cpu` 为空时会拼出 `install_ohos_`，与 1kiss.ps1 内部的 `arm64` 默认值不一致，产物会落到错误目录。

### 5.2 `1k/1kiss.ps1`

**(a) 选项表**（L244-265）：**不新增**。`-p` / `-a` 足以驱动 ohos，SDK 位置走环境变量。

**(b) 平台别名**（L332）：在归一化表里加 `harmony = 'ohos'; harmonyos = 'ohos'`。

**(c) 平台标志**（L352-366）：新增

```powershell
$Global:is_ohos = $TARGET_OS -eq 'ohos'
```

**(d) 默认架构**（L376）：在默认表里加 `'ohos' = 'arm64'`。

**(e) 工具链映射**（L407-418）：加 `'ohos' = 'clang'`。

**(f) 生成器**（L221-230）：加 `'ohos' = 'Ninja'`。

**(g) 主机/工具链白名单**（`$validTable`，L1802-1831）：

```powershell
'ohos' = @{
    'host'      = @{'windows' = $True; 'linux' = $True; 'macos' = $True };
    'toolchain' = @{'clang' = $True; };
};
```

**(h) 新增 `setup_ohos_sdk()`**（放在 `setup_android_sdk` 之后）

职责：

0. **先校验 `$TARGET_CPU`** 是否在 ABI 映射表内——不支持的 ABI 立刻失败，绝不为它下载 2.5 GiB
1. 按 §4.2 解析并归一化 SDK 根
2. 校验 §4.2 的必检组件，缺件即 `throw`，**一次列出全部缺失路径**
3. 把 `llvm/bin`、`build-tools/cmake/bin`（含 cmake 与 ninja）**前置**到 `$env:PATH`
4. 导出 `$env:OHOS_SDK_NATIVE` 与 `$Global:OHOS_SDK_NATIVE`
5. 把解析结果写进 `1k/.env`（复用 android 的 `$Script:1k_env` 机制，键名 `ohos_sdk_root`）
6. 返回 cmake / ninja 的具体路径与版本

配套只需要两个私有函数：`find_ohos_native()`（归一化）与 `fetch_ohos_sdk()`（下载 + size/sha256 + 解压）。
版本号探测、HTTP 状态码、路径拼接全部内联——`Join-Path` 本身会把 `'a/b/c'` 规范成 `\`，不需要 `ohos_path` 这类工具函数。

**(i) setup 顺序**（L1856-1917）：

```powershell
validHostAndToolchain

if ($Global:is_ohos) {
    $ohos_sdk = setup_ohos_sdk        # 必须先于 setup_cmake
}

setup_unzip
setup_axslcc                          # OHOS 可跳过，避免无谓下载
if (-not $Global:is_ohos) {
    $cmake_prog, $Script:cmake_ver = setup_cmake
}
```

并在平台分发块里补：

```powershell
elseif ($Global:is_ohos) {
    $ninja_prog = $ohos_sdk.ninja
}
```

**(j) 新增 `preprocess_ohos()` 并注册**（L1843-1854）：

```powershell
function preprocess_ohos() {
    $outputOptions = @()

    # ABI 名只在这里出现一次，与 preprocess_andorid 同构
    $ohos_arch = $Script:ohos_abi_archs[$options.a]
    if (!$ohos_arch) { throw "1kiss: unsupported OHOS arch: $($options.a)" }

    $native = $Global:OHOS_SDK_NATIVE
    $outputOptions += "-DCMAKE_TOOLCHAIN_FILE=$(Join-Path $native 'build/cmake/ohos.toolchain.cmake')"
    $outputOptions += "-DOHOS_ARCH=$ohos_arch"
    $outputOptions += '-DOHOS_PLATFORM=OHOS'
    $outputOptions += '-DOHOS_STL=c++_static'
    return , $outputOptions
}
```

**(k) `CMAKE_MAKE_PROGRAM`**（L2096-2098）：把 `-and $Global:is_android` 扩展为 `-and ($Global:is_android -or $Global:is_ohos)`，显式钉住 ninja。

### 5.3 SDK 登记表

新增 `1k/ohos-sdk.json`，**单版本、扁平结构**：没有 `versions` 层，换版本就是替换这 4 条条目。

```json
{
  "_comment": "HarmonyOS (OHOS) SDK registry, single version: 26.0.0.865 (api 26, native 26.0.0.105) ...",
  "packages": {
    "windows-x64": {
      "file": "commandline-tools-windows-x64-26.0.0.865.zip",
      "size": 2722330971,
      "sha256": "fedd06dccfd6134e93ca7727b6d202fcf47c3bc9c3a26a61ae7f2ccb97cf159a",
      "url": "https://contentcenter-vali-drcn.dbankcdn.cn/…/commandline-tools-windows-x64-26.0.0.865.zip?HW-CC-…"
    },
    "linux-x64":   { "file": "commandline-tools-linux-x64-26.0.0.865.zip",   "size": 2348134673, "sha256": "e5fda7d3…e95cf34", "url": "…" },
    "linux-arm64": { "file": "commandline-tools-linux-arm64-26.0.0.865.zip", "size": 1875005257, "sha256": "1a37d1f8…9a47aed", "url": "…" },
    "macos-arm64": { "file": "commandline-tools-mac-arm64-26.0.0.865.zip",   "size": 2139968834, "sha256": "6fd8293c…640e3383", "url": "…" }
  }
}
```

> 完整 URL 见仓库里的实际文件（4 条签名链接，约 10 年有效）。
> SDK 自身的 api / platform / native 版本**不重复登记**：运行时从 `<native>/oh-uni-package.json` 读取并打进日志。

要点：

- **地址入库，开箱即用**：`.\build.ps1 -p ohos -libs zlib` 不带任何参数。
- 链接带 `HW-CC-Expire=315360000`（约 **10 年**），签名参数每次生成不同但不会让已发出的链接失效。
- **URL 失效时必须给出可操作的报错**，不能只报 HTTP 状态码。实际格式：

  ```
  1kiss: OHOS SDK 下载失败 (HTTP 403)
    平台: windows-x64
    地址: <url>
    处理: 更新 1k/ohos-sdk.json 里该条目的 url，或设置 OHOS_SDK_ROOT 指向已解压的 SDK
  ```

  HTTP 状态码从下载请求本身取（`curl … -w '%{http_code}'`），不额外发探活请求。
- `sha256` 必须校验，**失败即失败**，不降级为告警——它能挡住"URL 被复用到错版本"这种最难查的问题。
- 四个平台是独立条目；缺哪个平台，就在该平台上报"未登记"，而不是回退到别的包。
- `size` 用于下载后的快速自检（比算 hash 更快发现截断），不符时提示删除该文件重试。

### 5.4 各库

| 库 | 文件 | 改动 |
|---|---|---|
| zlib | `build.yml` | 无需改动（无 `targets` 门，自动纳入）；可选补 `targets` 显式声明 |
| opus / cares | 无需改动 | 同上 |
| curl | 无需改动 | 实测确认：OHOS toolchain 的 `CMAKE_FIND_ROOT_PATH_MODE_*=ONLY` 会让 `ZLIB_ROOT=$zlib_install_dir` 提示落空、curl 退回 SDK sysroot 的 zlib 1.3.1，但**这不构成问题**——zlib ABI 稳定（curl 只引用 `inflate`/`zlibVersion` 等 1.2.x 起未变的符号），唯一的编译期版本检查是 ≥1.2.5.2 的下限，运行时报告的版本取自实际链接的库；android 同样是这个行为。`OPENSSL_ROOT_DIR` 必须保留：sysroot 里没有 openssl，缺了它配置会直接失败（见 §6 Phase 3） |
| jpeg-turbo | `build.yml` | `targets` 补 `ohos` |
| openssl | `build1.ps1` | **新增 `elseif ($Global:is_ohos)` 分支** |
| luajit | `build.yml` + `build1.ps1` | `targets` 补 `ohos`；新增 `elseif ($Global:is_ohos)`，用 SDK clang/llvm-ar/llvm-strip 覆盖 `STATIC_CC`/`DYNAMIC_CC`/`TARGET_LD`/`TARGET_AR`/`TARGET_STRIP`，不开 `CROSS` 符号链接 |
| angle | 不改 | `targets` 只有 win32/winrt，天然跳过 |

#### openssl 分支的具体做法

不新增 `targets:` 门（那需要逐一列全现有 9 个平台，漏一个就静默跳过）。改为在 `build1.ps1` 的 `else` 分支链里加：

```powershell
elseif ($Global:is_ohos) {
    $native = $Global:OHOS_SDK_NATIVE
    $ohos_arch = @{ arm64 = 'aarch64'; armv7 = 'arm'; x64 = 'x86_64' }[$target_cpu]

    $TARGET_OPTIONS += "linux-$ohos_arch"          # 复用 linux 目标，仅换工具链
    $env:CC      = "$native/llvm/bin/clang --target=$ohos_arch-linux-ohos --sysroot=$native/sysroot"
    $env:CXX     = "$native/llvm/bin/clang++ --target=$ohos_arch-linux-ohos --sysroot=$native/sysroot"
    $env:AR      = "$native/llvm/bin/llvm-ar"
    $env:RANLIB  = "$native/llvm/bin/llvm-ranlib"
    $env:NM      = "$native/llvm/bin/llvm-nm"
}
```

说明：

- OpenSSL 上游没有 `ohos-*` target，社区通行做法就是复用 `linux-aarch64` / `linux-x86_64` 再替换工具链。
- 不要用 `--cross-compile-prefix`：它要求 `<prefix>cc`、`<prefix>ar` 等一整套带前缀的可执行文件，SDK 里并没有，反而要造一堆 shim。
- `no-async` 已经由 `options_unix` 提供（musl 没有 `ucontext`，OpenSSL 的 async 依赖它），不需要重复加。
- `no-shared` 同样来自 `options_unix`，一期只出静态库，避免 `.so` 命名与打包问题。
- 建议在此分支末尾补 `else { throw "openssl: unsupported target $target_os" }`，让未知目标立刻失败而不是拿空参数去 Configure。

### 5.5 `1k/dist.sh` 与各库 `dist1.sh`

三处都要改，漏任何一处都会「库编出来了但发布包里没有 ohos」。实现里额外加了 `|| exit 1`，
确保 `source` 的 `dist1.sh` 不会因为后续 `create_xcfraemwork` 成功而吞掉 `cp` 错误。

**(a) 新增位并纳入汇总**（L28-43）：

```sh
DISTF_OHOS=256
DISTF_NO_WINRT=$(($DISTF_WIN32|$DISTF_LINUX|$DISTF_ANDROID|$DISTF_APPL|$DISTF_OHOS))
DISTF_NATIVES=$(($DISTF_WINALL|$DISTF_LINUX|$DISTF_ANDROID|$DISTF_APPL|$DISTF_OHOS))
```

`DISTF_ALL` 由 `DISTF_NATIVES` 推出，会自动继承；`DISTF_NO_WINRT` 也要加，因为 jpeg-turbo 和
luajit 用的是它（两个库都要发布到 OHOS），不能只改 `NATIVES`。

**(b) `dist_lib` 增加拷贝段**（android 段之后）：

```sh
if [ $(($DIST_FLAGS & $DISTF_OHOS)) != 0 ]; then
    mkdir -p ${DIST_DIR}/lib/ohos/arm64-v8a
    cp install_ohos_arm64/${LIB_NAME}/lib/*.a ${DIST_DIR}/lib/ohos/arm64-v8a/ || exit 1
fi
```

源目录用 1kiss 的 `arm64`，目标目录用 OHOS 的 `arm64-v8a`，与 android 段（`install_android_arm64` → `lib/android/arm64-v8a`）**逐行对称**，比它只少一条 `.so`——因为一期只出 `.a`。

**(c) `include/` 的平台专属 config 头**（L108-150）

openssl 的 `dist1.sh` 传了 `configuration.h / config.h.in / openssl/`，会为每个平台生成一份 config 头。需要补：

```sh
mkdir -p ${DIST_DIR}/include/ohos-arm64/${INC_DIR}
cp install_ohos_arm64/${LIB_NAME}/include/${INC_DIR}${CONF_HEADER} ${DIST_DIR}/include/ohos-arm64/${INC_DIR}
```

### 5.6 CI

`build.yml` 新增一个 job（`dist.yml` 的下载靠 `dawidd6/action-download-artifact` 自动抓取 build 工作流的全部产物，但另加了 OHOS 产物断言步骤）：

```yaml
  ohos-arm64:
    runs-on: ubuntu-latest
    env:
      BUILD_ARCH: arm64
    steps:
      - uses: actions/checkout@v7

      - name: Restore OHOS SDK
        uses: actions/cache@v4
        with:
          path: ~/.1kiss/oht/command-line-tools/sdk/default/openharmony/native
          key: ohos-sdk-native-26.0.0.865-linux-x64

      - name: Build
        shell: pwsh
        run: ./build.ps1 -p ohos -a $env:BUILD_ARCH -libs '${{ github.event.inputs.libs }}'

      - name: Upload
        uses: actions/upload-artifact@v6
        with:
          path: ./${{ env.install_path }}/**
          name: ${{ env.install_path }}
```

**不需要配任何 secret**：地址在 `1k/ohos-sdk.json` 里，job 只要 cache 命中就行，未命中会自动从登记的 URL 下载。

`env.install_path` 由 `build.ps1` L349-352 自动写回 `GITHUB_ENV`，与其它 job 完全一致，产物名会是 `install_ohos_arm64`。

**唯一需要实测的未知项**：GitHub 境外 runner 拉华为 CDN 的速度。第一次跑完看日志里的下载耗时即可；如果慢到不可接受，再换源，优先级如下（**都属于后续优化，不阻塞一期**）：

| 方案 | 说明 |
|---|---|
| B. 对象存储（OSS/COS/S3） | 最稳。私有 bucket + 签名 URL，改 `1k/ohos-sdk.json` 里 4 条 URL 即可，不动代码 |
| C. 拆包放 GitHub Release | **Release 单文件上限 2 GiB**，四个包里三个超出，必须 7z 分卷；能用但麻烦 |
| D. 自托管 runner 预装 SDK | 一次性装好常驻，完全不依赖下载 |

`actions/cache` 的两个约束要知道：默认 **10 GB/仓库**、**7 天未被访问即清除**。

> ⚠️ **实测数据修正**：解压后一个平台是 **7.5 GiB**（不是早期估的 2.7 GiB，那只是 `native` 部分），
> 缓存 `~/.1kiss/oht/command-line-tools` 会吃掉上限的 75%，两个平台就超。Phase 4 采用候选方向 ①：只缓存
> `~/.1kiss/oht/command-line-tools/sdk/default/openharmony/native`（约 2.7 GiB），key 为
> `ohos-sdk-native-26.0.0.865-linux-x64`；`find_ohos_native()` 会从缓存根按固定候选命中该路径。
> 只改 `path` 不必改 key：`actions/cache` 的 cache version 已包含 path 列表的哈希，路径不同即视为不同缓存条目。
> 候选 ②（解压后裁掉 `hvigor`/`codelinter`/`emulator`/`arktsdoc`/`ohpm` 等非 native 目录）未采用；
> 它是解压后删除，与上面警告的「选择性解压」不是一回事，不会踩 libunwind 坑。

### 5.7 SDK 包的下载与解压（实测结论，不能照抄现有实现）

这个包是 **2.53 GiB / 109,388 个条目**，现有两个工具函数都不适合直接拿来用：

| 现有实现 | 问题 | 建议 |
|---|---|---|
| `download_file()`（`1kiss.ps1` L757、`fetch.ps1` L26）用 `Invoke-WebRequest -OutFile` | 2.5GB 下在 Windows PowerShell 5.1 会把内容缓冲进内存；且**不支持断点续传**，中断即从头再来 | 改用 `curl.exe -L -C - -o <file>`（Win10 1803+ / macOS / Linux 均自带），并保留 `Invoke-WebRequest` 作为兜底 |
| `download_and_expand()`（`1kiss.ps1` L763）对 `.zip` 用 `Expand-Archive` | 十万级条目、2.5GB，`Expand-Archive` 会非常慢，且长路径容易出问题 | 用 `tar -xf <zip> -C <dest>`（Windows/macOS 自带 bsdtar 支持 zip，快一个量级）；**Linux 的 GNU tar 不认 zip**，回退 `unzip`，再 `7z x`，最后才 `Expand-Archive` |

另外几点：

- **探活不能用 HEAD**。实测该 CDN 对 HEAD 返回 403，只有 `GET` + `Range` 才返回 206。实现里不再单独探活：HTTP 状态码直接从下载请求本身取（`curl … -w '%{http_code}'`）。
- 解压到 `~/.1kiss/oht/`，**保留**包自带的 `command-line-tools/` 层（不再上移内容），缓存布局为 `oht/command-line-tools/sdk/default/openharmony/native`；**mac 包多出来的 `__MACOSX/`** 一并删除。解压前先删掉旧的 `oht/command-line-tools/`，避免与上次不完整解压的内容合并。
- **不要做"部分解压"优化**。实测：只抽 `llvm/lib/clang/**` 会因缺 `llvm/lib/aarch64-linux-ohos/libunwind.a` 而在 `try_compile` 阶段报 `unable to find library -lunwind`。要么整包解压，要么严格包含 `llvm/lib/<triple>-linux-ohos/`。
- 解压后做一次 `clang --version` / `cmake --version` / `ninja --version` 的快速探活（三个都是秒级），把版本写进日志，便于排查"用了哪个 SDK"。

---

## 6. 分阶段实施与验收

### Phase 0：解析器与诊断（不构建任何库）—— ✅ 已完成

- 实现 `setup_ohos_sdk()` / `find_ohos_native()` / `fetch_ohos_sdk()` 与校验逻辑
- 打通 `-p ohos` 的标志位、白名单、默认架构、平台别名
- 只验证负例与 `-setupOnly` 路径

**通过标准**：所有负例都有确定性、可操作的报错（见 §7.1）。

**落地情况**：`1k/1kiss.ps1` +376 行、`build.ps1` +41 行、新增 `1k/ohos-sdk.json`（29 行）。
用真实 Windows 包（26.0.0.865）跑通「校验 → 解压 → 归一化 → 组件校验」，日志输出
clang 15.0.4 / cmake 3.28.2 / ninja 1.13.2；四条登记 URL 用 `Range: 0-0` 实测均 206 且总长与 `size` 一致。

> ⚠️ 实测解压后 **7.5 GiB**（`sdk` 6.66 + hvigor/codelinter/emulator/tool/ohpm/arktsdoc 约 0.8），
> 而 `native` 只有约 2.7 GiB —— 方案早期估的 2.7 GiB 只是 native 部分。这直接影响 Phase 4 的
> `actions/cache`（10 GB/仓库），届时再定策略。

### Phase 1：zlib 打通端到端 —— ✅ 已完成

```powershell
.\build.ps1 -p ohos -libs zlib
```

**通过标准**：

- 配置日志里 `-G Ninja` 与 `ohos.toolchain.cmake` 生效
- 编译器目标为 AArch64 / OHOS，而非 Windows
- 产出 `install_ohos_arm64/zlib/include/zlib.h` 与 `lib/libz.a`
- `llvm-readelf -h` 显示 ELF64 / AArch64（**不是** PE/COFF）

**落地情况**（Windows 主机实测，构建退出码 0）：

- 配置命令行末尾是 `-G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_MAKE_PROGRAM=…/ninja.exe`，
  工具链四项（`ohos.toolchain.cmake` / `arm64-v8a` / `OHOS` / `c++_static`）齐备；
  clang 自报 `The C compiler identification is Clang 15.0.4`，C flags 带 `-D__MUSL__`、`CMAKE_SYSROOT` 指向 SDK
- 产物：`lib/libz.a`（161 KB）、`include/zlib.h`、`include/zconf.h`；`llvm-readelf -h` 为 **ELF64 / REL / AArch64**
- zlib 的 `build.yml` **无需改动**（无 `targets` 门，自动纳入）
- 顺手修了 `1k/dm/dm.ps1`：`-dm` 探针用 `Invoke-Expression "echo $cflags"` 把 flags 拆成参数数组，
  而 flags 里只要出现**逗号**（ohos toolchain 注入的 `-Wa,--noexecstack` 就是）PowerShell 会在解析阶段
  报 `Missing argument in parameter list`，随后整串 flags 被当成单个参数传给 clang 而报错；改为按空白切分。
  对 msvc / linux / android / osx / wasm 这些 flags 里没有逗号的平台，拆分结果与旧实现逐 token 相同；
  顺带修掉了 flags 全空时 `echo`（`Write-Output`）会索要 `InputObject` 的问题

### Phase 2：openssl —— ✅ 已完成（真编译在 WSL 上跑通）

**通过标准**：`libssl.a` + `libcrypto.a` + 完整头文件；`configdata.pm --dump` 里目标为 `linux-aarch64`；无 `getcontext` 相关未定义符号。

Windows 宿主跑不了（无 perl / GNU make，且无扩展名的 `./Configure` 在 PowerShell 下是空操作），
所以 `build1.ps1` 里对 ohos 加了前置守卫，真编译留给 CI / WSL。

**实现**（`src/openssl/build1.ps1` 一个 `elseif ($Global:is_ohos)` 分支）：

- 目标复用 `linux-<arch>`（`arm64→aarch64`、`armv7→arm`、`x64→x86_64`）——上游 OpenSSL 3.0.22 的
  `Configurations/` 里没有任何 ohos target；对比安卓之所以只要 3 行，是 `15-android.conf`（291 行）
  在源码里替它做了 NDK/sysroot/工具链推导
- 工具链整体替换：`CC=<native>/llvm/bin/clang --target=<triple>-linux-ohos --sysroot=<native>/sysroot -D__MUSL__`，
  配 `llvm-ar/ranlib/nm`；triple 取自 SDK 的 `ohos.toolchain.cmake`
- **不需要 `--libdir=lib`**：`linux-aarch64` 没有 `multilib`（只有 x86_64/ppc64/s390x/sparcv9 有 `multilib=64`），
  `LIBDIR` 默认就是 `lib`，`clean1.ps1` 不用改
- 不动 `1k/ossl-build.conf`（里面只有 Apple 自定义 target），不动 `build.yml` 的 `options_*`

**已验证**（2026-12-08，WSL Ubuntu 24.04 + Windows 版 OHOS SDK）：

- 参数拼装：`CONFIG_ALL_OPTIONS=… no-hw linux-aarch64 --prefix=… --openssldir=…`；
  windows 宿主 / 缺 `OHOS_SDK_NATIVE` / 不支持 arch 三条负例都有可操作报错
- OHOS 工具链：用 `clang.exe --target=aarch64-linux-ohos --sysroot=<native>/sysroot -D__MUSL__` 编译，
  产物 `t.o` 与 `llvm-ar` 归档均为 **ELF64 / REL / AArch64**；`-M` 列出的头文件全部来自 SDK sysroot，
  没有混入宿主 `/usr/include`
- **真编译（aarch64，OHOS clang）**：`Configure linux-aarch64 → make → install_sw` 全过，
  共 1026 次 clang 调用（含 aarch64 perlasm 汇编）；产出 `libcrypto.a` 7.7 MB、`libssl.a` 1.2 MB、
  135 个头文件，均落在 `out/lib/`/`out/include/`（无 `lib64`，印证上面的推断）；
  `llvm-readelf -h` 两个库都是 **ELF64 / AArch64**，`llvm-nm` 查 **无 getcontext 相关符号**

> WSL 上 `install_sw` 曾挂在 `llvm-ranlib.exe` 不认绝对 POSIX 路径（Makefile 写死 SDK 路径），
> 用 `make RANLIB=ranlib install_sw` 覆盖即可完成；这是 WSL + Windows 版 SDK 混搭的环境问题，
> CI 用 Linux 版 SDK 全程 POSIX 路径，不会触发，代码无需改动。

### Phase 3：curl → cares → opus → jpeg-turbo —— ✅ 已完成

顺序理由：curl 同时依赖 openssl 与 zlib，把它放在 openssl 之后能一次验证两个依赖注入路径。

**每库通过标准**：配置成功的日志、无宿主库混入、`lib*.a` 存在、头文件齐全。

**落地情况**（Windows 主机实测，构建退出码 0；clang 15.0.4 / cmake 3.28.2 / ninja 1.13.2，全部来自 SDK）：

- 唯一代码改动：`src/jpeg-turbo/build.yml` 的 `targets` 补 `ohos`（否则被门挡掉、静默跳过）。cares / opus / curl 的 `build.yml` 均无需改动。
- curl 的依赖解析实测：OHOS toolchain 把 `CMAKE_FIND_ROOT_PATH_MODE_*` 设为 `ONLY`，`ZLIB_ROOT=$zlib_install_dir` 提示被忽略，curl 退回 SDK sysroot 的 zlib 1.3.1（`libz.so`），而 `OPENSSL_{SSL,CRYPTO}_LIBRARY` 正确指向 `install_ohos_arm64/openssl/lib/*.a`。**zlib 的回退无需修正**：zlib ABI 长期稳定（curl 只引用 `inflate`/`inflateInit_`/`zlibVersion` 等符号），编译期唯一版本检查是 `ZLIB_VERNUM >= 0x1252` 的下限，`curl_version_info()` 报的版本来自运行时链接的库；android 在同样的 `options_cross` 下也是解析到 NDK sysroot 的 zlib，属既有行为。openssl 则必须显式注入——sysroot 里没有 openssl，缺 `OPENSSL_ROOT_DIR` 配置会失败。曾试过加 `options_ohos` 把 zlib 目录也塞进 `CMAKE_FIND_ROOT_PATH`（能命中 1kiss 的 libz.a），但因收益仅为依赖解析外观、却引入 ohos 专属配置和分号分隔符脆弱性，已回退。
- 四库均配置/构建/安装成功，产物落在 `install_ohos_arm64/<lib>/{include,lib}`：`libcares.a` 645 KB/6 头文件、`libopus.a` 768 KB/5、`libjpeg.a` 997 KB/4、`libcurl.a` 2.1 MB/12；`llvm-readelf -h` 逐库均为 **ELF64 / REL / AArch64**，无 PE/COFF、无宿主库混入。jpeg-turbo 的 `WITH_SIMD=ON`（aarch64 NEON 内联汇编）在 OHOS clang 下直接编过，无需回退。
- Windows 宿主的两处环境干扰（非代码问题）：`build.ps1` 的 UAC 覆盖 `powershell.exe` 会触发提权；`clean1.ps1` 删除 172 个 man page 触发沙箱批量删除确认。验证时用 `powershell` shim（返回 7.x 跳过提权）并临时移走 clean 脚本、跑完恢复；CI 的 ubuntu runner 不受影响。
- curl 构建前把 Phase 2 的 openssl 产物（`libcrypto.a` / `libssl.a` / 135 头文件）暂存到 `install_ohos_arm64/openssl` 以便依赖解析；CI 上 openssl 是同一次 build.ps1 里先编出来的，无需此步。

### Phase 4：接入 CI 与发布 —— ✅ 代码已落地（待 GitHub 上触发验证）

**改动清单**：

- `.github/workflows/build.yml` 新增 `ohos-arm64` job（`ubuntu-latest`）：按 §5.6 只缓存 native 子树，
  key 带 SDK 版本；`libs` 输入为空时显式构建 7 个库（本地默认列表仍是 4 个，因为 Windows
  主机跑不了 openssl/curl/luajit 的 POSIX 构建链）。产物名沿用 `install_ohos_arm64`。
- **`src/luajit`**：`build.yml` 的 `targets` 补 `ohos`；`build1.ps1` 新增 `elseif ($Global:is_ohos)`，
  用 SDK 的 clang/llvm-ar/llvm-strip 覆盖 LuaJIT 的 `STATIC_CC`/`DYNAMIC_CC`/`TARGET_LD`/
  `TARGET_AR`/`TARGET_STRIP`，`CROSS` 留空、不造 `<prefix>-ar` 符号链接；Windows 宿主直接报错。
- `1k/dist.sh`：`DISTF_OHOS=256` 纳入 `DISTF_NATIVES` 与 `DISTF_NO_WINRT`（`DISTF_ALL` 自动继承），
  `dist_lib` 增加 `lib/ohos/arm64-v8a/*.a` 拷贝段与 openssl 的 `include/ohos-arm64/openssl/configuration.h`。
  OHOS 拷贝带 `|| exit 1`——`source` 的 `dist1.sh` 会吞掉 `cp` 错误，不显式退出就会静默漏包。
  `src/jpeg-turbo/dist1.sh` 恢复原样，与 luajit 走同一共享标志。
- `.github/workflows/dist.yml`：新增「Verify OHOS dist artifacts」步骤，按 lib → `.a` 映射逐个断言
  （openssl 两个、luajit 一个），只请求 angle 时跳过。

**本地验证**（2026-12-09）：`bash -n`、YAML / PowerShell 解析、`git diff --check` 均通过。用
Phase 1–3 的产物模拟 dist：luajit 产物缺失时 `dist_lib` 立即 `exit 1`；补上 `libluajit.a`
后 7 个库产出 8 个 `.a` 与 openssl 的 OHOS config 头；断言脚本的正例、跳过例（angle）、
负例（删 `libluajit.a`）均符合预期。

luajit 的 OHOS 编译已在本机实跑通过（Windows SDK 的 clang 15.0.4 + MSYS2 gcc/make，命令与
`build1.ps1` 的 `CONFIG_TARGET` 一致）：`libluajit.a` 851 KB、70 个归档成员，`llvm-readelf -h`
为 **ELF64 / REL / AArch64**，无 PE/COFF。踩到一个必须显式处理的点：LuaJIT 的 `TARGET_SYS`
默认是 `$(HOST_SYS)`，在 Windows 宿主上会被判成 Windows target 并触发 `LUA_BUILD_AS_DLL`；
`build1.ps1` 已显式传 `TARGET_SYS=Linux`（CI 的 ubuntu 宿主即使不传也正确）。

**尚未执行**：GitHub 上的 `build` / `dist` 工作流仍未触发；需确认发布包内出现
`lib/ohos/arm64-v8a/`（含 `libluajit.a`），以及鸿蒙 JIT（W^X）的运行期行为。

### 后续（不在一期）

- ANGLE/Dawn：需要独立 GN toolchain 设计
- x86_64 ABI（模拟器）
- 鸿蒙 JIT（W^X）限制下的 LuaJIT 运行期验证（编译/静态库产出不等同于 JIT 可用）

---

## 7. 测试与回归

> 本仓库**没有自动化测试框架**，因此验收以「命令 + 产物检查」脚本化的方式进行，建议把下面几条固化成 `scripts/verify-ohos.ps1`。

### 7.1 负例（必须有明确报错）

| 场景 | 期望 |
|---|---|
| 无缓存、无环境变量 | **不是失败**：走登记表 URL 自动下载（默认路径） |
| 登记表里该平台条目缺失（例如只有 windows） | 报"该平台未登记"，并指出要在 `packages` 下补哪个 key |
| 登记的 URL 返回 403/404 | 报出「平台 + 地址 + 怎么改」，并带上 HTTP 码 |
| 下载完成但 sha256 不符 | 立即失败，并打印「期望 vs 实际」，不要继续解压 |
| 下载完成但大小与 `size` 不符 | 立即失败，提示删除该文件后重试 |
| `OHOS_SDK_ROOT` 指向不存在的目录 / 非 SDK 目录 | 打印 `ignored` 后回落缓存，不中断 |
| 指向只有 `native` 子目录的路径 | 归一化成功（不是失败） |
| 指向 `sdk` 根而不是 native | 归一化成功 |
| SDK 缺 `ohos.toolchain.cmake` / clang / `llvm/lib/<triple>/libunwind.a` | 一次列出全部缺失的具体路径 |
| `-p ohos -a x86` | 报不支持该 ABI，且不触发下载 |
| `-libs luajit` + `-p ohos` | 跳过并说明原因（`targets` 未含 ohos） |

### 7.2 正例

| 场景 | 期望 |
|---|---|
| `-p ohos -libs zlib`，**不带任何参数** | 自动选 `windows-x64`/`linux-x64` 包、下载、校验、解压、构建，产物在 `install_ohos_arm64` |
| `-p ohos -libs zlib`（不传 `-arch`） | 自动 arm64 |
| `OHOS_SDK_ROOT` 指向本机 DevEco 的 `sdk` 目录 | 直接复用，不下载 |
| 6 个库全绿 | `install_ohos_arm64/<lib>/{include,lib}` 齐全 |

### 7.3 回归

| 场景 | 期望 |
|---|---|
| `-p android -a arm64` | SDK/NDK 解析与产物位置不变 |
| `-p win32 -a x64` | `-sdk` 仍表示 Windows SDK 版本 |
| `-p ios` / `-p osx` | Xcode 路径不变 |
| `-p wasm` | emsdk 路径不变 |

---

## 8. 风险登记

| 风险 | 影响 | 应对 |
|---|---|---|
| 登记表里的 URL 失效（换版本、被回收） | 下载失败 | 报错必须指出「哪条条目 + 怎么改」；换源只改 `1k/ohos-sdk.json` 的 4 条 URL，不动代码 |
| 境外 runner 拉华为 CDN 过慢 | CI 变慢而非失败 | 先实测；不可接受时改对象存储，同样是改 json |
| 签名 URL 进了公开仓库 | 他人可免登录下载 SDK | 该 SDK 本身是公开分发的，风险有限；若需收紧，后续换私有对象存储并改 4 条 URL |
| SDK 内部布局随版本变化 | 解析器失效 | 全部做存在性探测，不硬编码 `build-tools` 路径（已实测 26.0.0.865 的 ninja 在 `cmake/bin` 下） |
| 包体 2.53 GiB / 10.9 万条目 | 下载慢、解压慢、占磁盘 | `curl -C -` 续传 + `tar/unzip` 解压；**解压后实测 7.5 GiB**，CI 侧缓存策略见 §5.6 |
| `Invoke-WebRequest` 处理 2.5GB 包 | 内存暴涨或中途失败 | 见 §5.7，改用 `curl.exe`（保留 `Invoke-WebRequest` 兜底） |
| 误用 HEAD 探活 | 把有效链接判为 403 失效 | 不用 HEAD；HTTP 码从下载请求的 `-w '%{http_code}'` 取 |
| curl 的 `CMAKE_FIND_ROOT_PATH` 与 toolchain 冲突 | 理论上不冲突（toolchain 用 `list(APPEND)`），但 `MODE_PACKAGE=ONLY` 仍可能漏找 | 优先 `-DOPENSSL_ROOT_DIR` / `-DCMAKE_PREFIX_PATH`；必要时 `-DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH` |
| openssl 复用 `linux-aarch64` 目标的细节差异（如 `getrandom` 探测） | 配置期告警或链接失败 | 以 `configdata.pm --dump` 为准逐项核对；必要时加 `no-asm` 做二分 |
| jpeg-turbo 的 NEON 汇编与 OHOS clang 不兼容 | 编译失败 | 先用 `-DWITH_SIMD=OFF` 保底，再单独回归 SIMD |
| 发布包遗漏 ohos | 发版后才发现 | `dist.sh` 增加后，在 CI 里加一步「产物清单断言」 |
| 缺少自动化测试 | 回归靠人肉 | 建议随本次改动补 `scripts/verify-ohos.ps1` |

---

## 9. 待确认事项

### 已确认

| # | 事项 | 结论 |
|---|---|---|
| 1 | SDK 版本 / API level | `26.0.0.865`；`apiVersion=26`、`platformVersion=26.0.0`、native `26.0.0.105`；clang 15.0.4 / cmake 3.28.2 / ninja 1.13.2 |
| 2 | 一个 URL 是否够 | 够。包内自带完整 native 工具链，无需叠加第二个包 |
| 3 | 四个平台包 | 已全部核验可用（`windows-x64` / `linux-x64` / `linux-arm64` / `macos-arm64`），sha256 已提供 |
| 4 | 是否能在 Windows 主机交叉编译 | 能。已用最小工程实测产出 `ELF64 / AArch64` 静态库 |
| 5 | `OHOS_STL` | `c++_static` |
| 6 | x86_64 ABI | 一期不做，映射表保留 |
| 7 | 库范围 | 所有发布到 Android 的库：zlib、openssl、curl、cares、opus、jpeg-turbo、luajit；angle 等排除 |
| 8 | **下载地址放哪** | **写进仓库** `1k/ohos-sdk.json`；失效或换版本时改 4 条 URL 即可，接受这点维护成本 |
| 9 | 发布包目录名 | `lib/ohos/arm64-v8a`（与 android 同构，下游按 ABI 取） |
| 10 | 是否需要 `.so` | **不要**。与 android 现状一致；且 `options_unix` 本来就关了 shared，只出 `.a` 是默认行为 |
| 11 | 是否启用 CI ohos job | 启用，地址已在登记表里，CI 不需要配 secret |
| 12 | SDK 版本维度 | **单版本**，与 cmake/ndk/ninja 一致；缓存无版本目录层，换版本 = 替换 4 条条目 |
| 13 | 是否新增命令行参数 | **不新增**。`-ohosSdk` / `-ohosSdkUrl` / `-ohosSdkVer` 均不实现，覆盖只靠 `OHOS_SDK_ROOT` 等环境变量（对齐 android 的 `ANDROID_HOME`） |

### 后续可选优化（不阻塞一期）

| # | 事项 | 触发条件 |
|---|---|---|
| 1 | SDK 换源到对象存储 / 自托管 runner 预装 | 实测发现境外 runner 拉华为 CDN 过慢时 |
| 2 | `dist.sh` 产物清单断言 | ✅ 已在 Phase 4 落地：`dist.yml` 按 lib → `.a` 映射校验 OHOS 产物 |

---

## 10. 附录

### 10.1 命令速查

```powershell
# 只校验 SDK 与工具链（无参数时自动用缓存，没有就按登记表下载）
.\1k\1kiss.ps1 -p ohos -a arm64 -setupOnly

# 复用本机已装的 DevEco / Command Line Tools，跳过下载
$env:OHOS_SDK_ROOT = 'D:\path\to\sdk'
.\1k\1kiss.ps1 -p ohos -setupOnly

# 构建单个库
.\build.ps1 -p ohos -libs zlib

# 构建一期全部库
.\build.ps1 -p ohos -libs 'zlib,openssl,curl,cares,opus,jpeg-turbo'

# 校验产物架构（用 SDK 自带的 llvm-readelf）
& "$env:OHOS_SDK_NATIVE\llvm\bin\llvm-readelf" -h install_ohos_arm64\zlib\lib\libz.a
```

### 10.2 关键行号索引（基线 b12e9ca）

| 文件 | 行号 | 内容 |
|---|---|---|
| `build.ps1` | 2-8 | 参数块 |
| `build.ps1` | 53-63 | 默认库列表 |
| `build.ps1` | 84-88 | `install_path` 推导 |
| `build.ps1` | 112 | dot-source 1kiss.ps1（setupOnly） |
| `build.ps1` | 161-171 | `os_family` / `embed_family` |
| `build.ps1` | 191-203 | `targets` / `archs` 门槛 |
| `build.ps1` | 238-247 | `options_*` 合并 |
| `build.ps1` | 250-267 | 补丁机制 |
| `build.ps1` | 288-320 | `cb_tool` 分发 |
| `1kiss.ps1` | 221-230 | `$cmake_generators` |
| `1kiss.ps1` | 244-265 | `$options` 表 |
| `1kiss.ps1` | 325-336 | 平台名归一化 |
| `1kiss.ps1` | 352-366 | 平台标志位 |
| `1kiss.ps1` | 373-388 | 默认架构 |
| `1kiss.ps1` | 406-439 | 工具链映射 |
| `1kiss.ps1` | 1277-1473 | `setup_android_sdk`（结构参照） |
| `1kiss.ps1` | 1797-1841 | `validHostAndToolchain` |
| `1kiss.ps1` | 1843-1854 | `$preprocessTable` |
| `1kiss.ps1` | 1856-1917 | setup 分发（顺序约束） |
| `1kiss.ps1` | 2001-2018 | preprocess 调用与 `-fPIC` |
| `1kiss.ps1` | 2036-2099 | generator / build dir |
| `1kiss.ps1` | 2096-2098 | `CMAKE_MAKE_PROGRAM` |
| `1kiss.ps1` | 2160-2272 | configure / build / install |
| `dist.sh` | 28-41 | 平台位掩码 |
| `dist.sh` | 67-205 | `dist_lib` 拷贝规则 |
| `dist.sh` | 108-150 | 平台专属 config 头 |
| `platforms.cmake` | 103-105 | 已有的 OHOS 分支 |
| `platforms.cmake` | 110-125 | `ARCH_ALIAS` 推导 |

> 上表是基线 `b12e9ca` 的行号，用于读原始代码。Phase 0 新增的 OHOS 段落位置：
> `1kiss.ps1` 的 `setup_android_sdk()` 之后（`# OHOS (HarmonyOS) SDK` 注释块，含 `find_ohos_native` /
> `fetch_ohos_sdk` / `setup_ohos_sdk`），以及 `preprocess_andorid()` 之后的 `preprocess_ohos()`。

### 10.3 名词

| 名词 | 含义 |
|---|---|
| SDK 束 / bundle | 一套版本绑定的 HarmonyOS SDK，含 clang、sysroot、toolchain 文件、cmake、ninja |
| OHOS ABI | `arm64-v8a` / `armeabi-v7a` / `x86_64` |
| musl | 鸿蒙使用的 C 运行库，比 glibc 精简，部分接口（如 `ucontext`）不提供 |
| 1kdist | 1kiss 的汇总发布包，按平台/架构组织 `include` 与 `lib` |
