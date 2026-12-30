<div align="center">

[English](./README.md) | [日本語](./README.ja.md) | **简体中文**

# zui

[![Release](https://img.shields.io/github/v/release/bintis/zui?include_prereleases&style=flat-square)](https://github.com/bintis/zui/releases/latest)
[![License: MIT](https://img.shields.io/github/license/bintis/zui?style=flat-square)](./LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.18.0--dev.2051%2B779ca78e4-f7a41d?style=flat-square)](https://ziglang.org/)

一个用 Zig 编写、Blazing Fast、极致低内存占用、专为打造 240Hz App 设计的 UI 框架。

**版本 `0.1.6` · 锁定的 Zig 版本 `0.18.0-dev.2051+779ca78e4`**

</div>

> [!WARNING]
> **实验性项目**：当前处于早期开发阶段，API、架构与渲染行为均不稳定，随时可能引入破坏性更新，请勿直接用于生产环境。

## 特性

- **高性能渲染**：单线程、无阻塞等待的 Vulkan 实例化渲染，支持保留式场景差分（scene diff）与局部脏矩形（damage rect）重绘。
- **低内存与低显存占用**：按需增长的纹理数组分块、跨画布共享 `Atlas`、暂存缓冲区与离屏层自动回收（`trim`）。
- **核心渲染能力**：圆角矩形、渐变、阴影、FreeType 矢量路径栅格化、字形图集、离屏渐隐与模糊层、组动效（cubic / spring / decay）及命中测试。
- **跨平台后端**：统一 Vulkan 渲染后端，支持 Linux（Wayland）、Windows 与 macOS（MoltenVK）。
- **可选的 3D 部分（默认关闭）**：`world` 让程序在界面下方绘制自己的 3D 场景，`direct` 在 Windows 上增加 Direct3D 12 和 Direct3D 11。见[可选部分](#可选部分)。
- **分层组件生态**：`zui` 专注单线程零阻塞 GPU 渲染底座；跨平台原生窗口、HarfBuzz 排版、Flex / 虚拟列表布局、标准控件与浮层、系统托盘、原生对话框、WebView、国际化及终端画布等完整上层工具包见 [`zui-kit`](https://github.com/bintis/zui-kit)。

## 桌面渲染后端（可选，实验）

默认构建只编译 `src/`。新的桌面渲染代码在 `desktop/`，只有显式传入构建选项才编译：

| 选项 | 平台 | 渲染 |
| --- | --- | --- |
| `-Dbackend=auto`（默认） | 全部 | `src/` 的 Vulkan |
| `-Dbackend=vulkan` | Linux、Windows、macOS | `desktop/` 的 Vulkan，增量更新 |
| `-Dbackend=d3d11` | Windows | `desktop/` 的同一渲染器，用 Direct3D 11 |
| `-Dbackend=d3d12` | Windows | `desktop/` 的同一渲染器，用 Direct3D 12 |
| `-Dbackend=ca` | macOS | Core Animation |

Direct3D 11 和 12 共用 `src/gpu/direct/` 的一个层。它用 Direct3D 回答 Vulkan 调用。默认的 `src/` 渲染器用 `zui_features.direct` 使用同一层。

用法、窗口所有权和限制见[迁移说明](MIGRATION.md)。

## 性能基准测试（`gui-bench`）

在 `app/3000` 全量构建（实打实建满 3,000 行订单与 3,000 张多行消息卡片，共 `33,228` 个场景图元，无应用层占位裁剪）与 `list/1M` 百万行虚拟列表场景下，`zui` 所有核心交互均稳定压在 240Hz 单帧预算（`4.16 ms`）以内：

| `app/3000` / `list/1M` 核心项 | `zui` (`v0.1.1`) | 同机 `mygo 1.0`（领先倍数） | 官网非裁剪第 1（领先倍数） | 裁剪版 `nsh` / `nsh-rs`*（领先倍数） |
| :--- | :---: | :---: | :---: | :---: |
| `hover-nav` | **0.28 ms** | 0.75 ms (2.7×) | `zgui` 1.81 ms (6.5×) | `nsh-rs`* 1.44 ms (5.1×) |
| `hover-row` | **0.33 ms** | 0.77 ms (2.3×) | `zgui` 2.89 ms (8.8×) | `nsh-rs`* 1.52 ms (4.6×) |
| `click-menu` | **0.28 ms** | 1.01 ms (3.6×) | `tauri` 5.83 ms (20.8×) | `nsh-rs`* 2.61 ms (9.3×) |
| `click-compare` | **0.34 ms** | 0.99 ms (2.9×) | `tauri` 6.31 ms (18.5×) | `nsh-rs`* 2.76 ms (8.1×) |
| `key-type`（3000 条消息打字） | **0.28 ms** | 0.77 ms (2.7×) | `zgui` 2.63 ms (9.4×) | `nsh`* 6.53 ms (23.3×) |
| `key-search`（全表搜索） | **1.58 ms** | 8.47 ms (5.4×) | `egui` 20.49 ms (13.0×) | `nsh`* 8.94 ms (5.7×) |
| `click-filter`（全表过滤） | **2.52 ms** | 4.46 ms (1.8×) | `egui` 25.86 ms (10.3×) | `nsh`* 9.78 ms (3.9×) |
| `click-sort`（3000 行排序） | **2.68 ms** | 4.74 ms (1.8×) | `zgui` 21.34 ms (8.0×) | `nsh`* 18.36 ms (6.8×) |
| `page-messages`（切 3000 消息） | **3.33 ms** | 15.23 ms (4.6×) | `egui` 27.86 ms (8.4×) | `nsh`* 18.16 ms (5.5×) |
| `page-overview`（切 3000 概览） | **3.78 ms**（低负载 2.97 ms） | 14.17 ms (3.8–4.8×) | `egui` 32.01 ms (8.5–10.8×) | `nsh`* 17.12 ms (4.5–5.8×) |
| `list/1M` 100 万行排序 | **3.32 ms** | 73.82 ms (22.2×) | `egui` 11.37 ms (3.4×) | `nsh-rs` ~28 ms / `nsh` ~1100 ms |
| `list/1M` 行悬停 / 内存 | **0.29 ms / 37.7 MB** | 0.71 ms / 87.0 MB (2.4× / 2.3×) | `freya` 1.78 ms / 48.3 MB | `nsh-rs` 1.48 ms (5.1×) |
| 冷启动（`app/3000`） | **37.5 ms** | 170.2 ms (4.5×) | `tauri` 161.4 ms (4.3×) | `nsh`* 210.3 ms (5.6×) |
| 空闲内存（`app/3000` RSS） | **41.3 MB** | 117.4 MB (2.8×) | `iced` 128.8 MB (3.1×) | `nsh`* 97.3 MB (2.4×) |
| 空闲 CPU（`app/3000`） | **0.018 ms/s** | 0.32 ms/s (18×) | `flutter` 0.09 ms/s (5×) | `nsh-rs`* 0.23 ms/s (13×) |
| 滚动 CPU（144Hz 满帧 0 丢帧） | **25.7 ms/s** | 129.7 ms/s (5.0×) | `zgui` 82 ms/s (3.2×) | `nsh-rs`* 75 ms/s (2.9×, 丢 2 帧) |
| 最小二进制体积 | **0.41 MiB** | 10.38 MiB (25×) | `qt` 1.63 MiB / `zgui` 368 MiB (4×–900×) | `nsh-rs` 51.9 MiB (126×) |

**240 Hz 门禁，用 `v0.1.5` 测量**（`v0.1.6` 的默认基准程序与它逐字节相同）：最慢的核心交互是 `page-messages`，中位数 **3.42 ms**（`app/3000`，4 轮）。`list/1M` 排序的中位数是 **3.31 ms**（5 轮）。空闲内存 **41.9 MB**。同一批轮次里，`v0.1.5` 之前的 `main` 是 3.56 ms、3.44 ms 和 43.9 MB。

**数据来源与测试口径说明**：
- **测试套件与被测源码**：基于 [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench)（派生自 [`zortax/gui-bench`](https://github.com/zortax/gui-bench)）的无头 Wayland 合成器（`fakeland`，`1280×800`）测试。交互延迟按 `gui-bench` 标准口径记为 `input_to_commit_p50 + commit_to_ready_p50`（输入注入到 GPU 帧渲染就绪的中位耗时，不含 VBlank 等待）。`zui` 被测程序完整源码位于本仓库 [`./Benchmark`](./Benchmark)。
- **同机实测数据（`zui v0.1.1` 与 `mygo`）**：在同一台 Linux x86_64 主机（AMD Ryzen 7 8700G / Radeon 780M Graphics，Wayland `fakeland` @ 144Hz & 240Hz）上与 [`egoist/mygo`](https://github.com/egoist/mygo) `v1.0.0-beta.4`（GTK4 + Vulkan 后端）直接同机对比实测。
- **官网榜单与 `*` 标记说明**：“官网非裁剪第 1”（18 个全量建树框架的各单项最优）与“裁剪版 `nsh` / `nsh-rs`*”（`v0.8.1`）取自 [`huacnlee.github.io/gui-bench`](https://huacnlee.github.io/gui-bench/) 公开数据集（`data/2026-12-04-linux-x64`，24 核 Intel Core Ultra 7 270K Plus，Linux x86_64 @ 144Hz；因硬件不同，跨机数据仅供参考，同机基准以 `mygo` 列为准）。`*` 注：`nsh` / `nsh-rs` 在 `app/3000` 滚动容器中默认裁剪视口外子节点（约 32 个活动行 + 2,968 个占位块），在 `gui-bench` 官网全量 `app` 榜中单独标注。

## 获取与使用

可在 [GitHub Releases](https://github.com/bintis/zui/releases/latest) 下载源码发布包（`.tar.gz` / `.zip`），或通过 `zig fetch` 引入对应版本：

```sh
zig fetch --save https://github.com/bintis/zui/releases/download/v0.1.6/zui-0.1.6.tar.gz
```

环境要求：
- Zig `0.18.0-dev.2051+779ca78e4`。每个发布版本都用这个锁定版本构建和测试。能构建的最旧版本是 `0.18.0-dev.1452+1261d08ff`。
- 用新版 Zig 第一次构建时需要网络。新版 Zig 不再内置 C 翻译器，构建会取得官方包 [`translate_c`](https://codeberg.org/ziglang/translate-c)。服务器拒绝连接时，再运行一次构建。
- Vulkan 头文件（必要时通过 `ZUI_VULKAN_INCLUDE` 指定路径）
- FreeType（Linux 链接系统 `freetype`；Windows / macOS 可通过 `ZUI_FREETYPE` 指定静态库目录）

运行单元测试（无需 GPU）：

```sh
zig build test
```

接口与设计细节见 [SPEC.md](./SPEC.md)。

### 可选部分

两个部分默认关闭。程序不打开它们时，不含它们的代码。在程序的根源文件里打开：

```zig
pub const zui_features: zui.Features = .{ .world = true, .direct = true };
```

- `world`：界面下方的 3D 场景（`Canvas.showWorld`、`Canvas.vulkan`）。
- `direct`：Windows 上的 Direct3D 12 和 Direct3D 11。它不需要 `world`。目标是 Windows 时，还要给 `b.dependency("zui", ...)` 选项 `.direct = true`。自己添加 `src/root.zig` 的程序改为提供名为 `direct` 的导入，它由 `src/gpu/direct/direct.h` 翻译。

## 相关项目

- [**`zui-kit`**](https://github.com/bintis/zui-kit)：基于 `zui` 构建的 MIT 许可跨平台可复用 Zig UI 组件与应用宿主工具包，涵盖 Wayland / Win32 / AppKit 窗口与背景模糊、HarfBuzz + FreeType 排版、Unicode 17.0.0、Flex / Grid / 虚拟列表布局与 FLIP 动效、内置控件与扩展视图（毛玻璃、富文本、Markdown、图表、代码 / Diff、终端）、系统托盘、文件对话框、桌面背景层（`backdrop`）、原生 WebView、纯 Zig D-Bus、CLDR / ICU4X 国际化及 Linux 终端画布（`tui`）。

## 版本管理

版本号统一由 [build.zig.zon](./build.zig.zon) 中的 `.version` 维护。在 `main` 分支更新版本号、推送对应的 `v*` 标签或手动触发 Release 工作流时，GitHub Actions 会自动打包源码并发布 Release。

[.zigversion](./.zigversion) 保存锁定的 Zig 版本。任何一份 README 没有写明项目版本和锁定的 Zig 版本时，Release 工作流会停止。

## 参与贡献

非常欢迎参与贡献！为了保持 `zui` 在 240Hz 场景下的极致渲染性能、低内存占用与代码精炼度，在提交 Pull Request 前，恳请留意以下约定：

- **欢迎 AI 辅助编码，建议先开 Issue 讨论**：我们**不拒绝** AI 辅助或生成的代码，欢迎使用任何能提升效率的工具。但由于渲染 API 与内部架构仍在快速演进，在着手实现较大特性或重构前，**建议先创建 Issue 对齐设计方案与范围**；提交者仍需对所提交代码的原理、正确性与细节打磨负责。
- **代码优雅且可复用**：请保持单线程、无阻塞热路径上的简洁与克制，优先复用现有图元与数据结构，避免重复造轮子或引入一次性的特判补丁。
- **通过 `zig build test` 与 Zig Lint（`zig build check`）**：提交前请确保通过 `zig build test` 与 `zig build check`（含 Windows / macOS 交叉编译检查、2 行 MIT SPDX 文件头、`.zig` 单行 `<= 100` 字符、单文件 `<= 2000` 行、无行内注释及代码规模约束）。
- **改动 `desktop/` 时**：再运行 `zig build test-desktop test-contract test-replay test-ca check-package`。
- **通过本体 240Hz 门禁与集成校验**：在极低内存与显存占用下将核心交互稳定压在 240Hz 单帧预算（`<= 4.16 ms`）以内是硬性指标。PR 合入前除需通过 Zig lint 外，还需在 [`./Benchmark`](./Benchmark)（`gui-bench`）及上游宿主应用本体中跑通 **240Hz 性能与验收门禁**。

## 许可证

- `zui` 核心库与源码发布包：[MIT](./LICENSE)。
- [`./Benchmark`](./Benchmark) 基准测试程序：第一方 `zui` Wayland/Vulkan 宿主代码采用 [MIT](./LICENSE)；基准场景规范与确定性数据集（`Benchmark/src/spec.zig`）移植自 [`zortax/gui-bench`](https://github.com/zortax/gui-bench) / [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench) 的 `apps/shared/dashboard.rs` 与 `cli.rs`（遵循 [Apache-2.0](./Benchmark/LICENSE-APACHE)，详见 [Benchmark/NOTICE](./Benchmark/NOTICE) 与 [Benchmark/README.md](./Benchmark/README.md)）。
