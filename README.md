<div align="center">

**简体中文** | [日本語](./README.ja.md) | [English](./README.en.md)

# zui

[![Release](https://img.shields.io/github/v/release/bintis/zui?include_prereleases&style=flat-square)](https://github.com/bintis/zui/releases/latest)
[![License: MIT](https://img.shields.io/github/license/bintis/zui?style=flat-square)](./LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.17.1%2B-f7a41d?style=flat-square)](https://ziglang.org/)

一个用 Zig 编写、Blazing Fast、极致低内存占用、专为打造 240Hz App 设计的 UI 框架。

</div>

> [!WARNING]
> **实验性项目**：当前处于早期开发阶段，API、架构与渲染行为均不稳定，随时可能引入破坏性更新，请勿直接用于生产环境。

## 特性

- **高性能渲染**：单线程、无阻塞等待的 Vulkan 实例化渲染，支持保留式场景差分（scene diff）与局部脏矩形（damage rect）重绘。
- **低内存与低显存占用**：按需增长的纹理数组分块、跨画布共享 `Atlas`、暂存缓冲区与离屏层自动回收（`trim`）。
- **核心渲染能力**：圆角矩形、渐变、阴影、FreeType 矢量路径栅格化、字形图集、离屏渐隐与模糊层、组动效（cubic / spring / decay）及命中测试。
- **跨平台后端**：统一 Vulkan 渲染后端，支持 Linux（Wayland）、Windows 与 macOS（MoltenVK）。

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

**数据来源与测试口径说明**：
- **测试套件与被测源码**：基于 [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench)（派生自 [`zortax/gui-bench`](https://github.com/zortax/gui-bench)）的无头 Wayland 合成器（`fakeland`，`1280×800`）测试。交互延迟按 `gui-bench` 标准口径记为 `input_to_commit_p50 + commit_to_ready_p50`（输入注入到 GPU 帧渲染就绪的中位耗时，不含 VBlank 等待）。`zui` 被测程序完整源码位于本仓库 [`./Benchmark`](./Benchmark)。
- **同机实测数据（`zui v0.1.1` 与 `mygo`）**：在同一台 Linux x86_64 主机（AMD Ryzen 7 8700G / Radeon 780M Graphics，Wayland `fakeland` @ 144Hz & 240Hz）上与 [`egoist/mygo`](https://github.com/egoist/mygo) `v1.0.0-beta.4`（GTK4 + Vulkan 后端）直接同机对比实测。
- **官网榜单与 `*` 标记说明**：“官网非裁剪第 1”（18 个全量建树框架的各单项最优）与“裁剪版 `nsh` / `nsh-rs`*”（`v0.8.1`）取自 [`huacnlee.github.io/gui-bench`](https://huacnlee.github.io/gui-bench/) 公开数据集（`data/2026-12-04-linux-x64`，24 核 Intel Core Ultra 7 270K Plus，Linux x86_64 @ 144Hz；因硬件不同，跨机数据仅供参考，同机基准以 `mygo` 列为准）。`*` 注：`nsh` / `nsh-rs` 在 `app/3000` 滚动容器中默认裁剪视口外子节点（约 32 个活动行 + 2,968 个占位块），在 `gui-bench` 官网全量 `app` 榜中单独标注。

## 获取与使用

可在 [GitHub Releases](https://github.com/bintis/zui/releases/latest) 下载源码发布包（`.tar.gz` / `.zip`），或通过 `zig fetch` 引入对应版本：

```sh
zig fetch --save https://github.com/bintis/zui/releases/download/v0.1.1/zui-0.1.1.tar.gz
```

环境要求：
- Zig `0.17.1+`
- Vulkan 头文件（必要时通过 `RYN_VULKAN_INCLUDE` 指定路径）
- FreeType（Linux 链接系统 `freetype`；Windows / macOS 可通过 `RYN_FREETYPE` 指定静态库目录）

运行单元测试（无需 GPU）：

```sh
zig build test
```

接口与设计细节见 [SPEC.md](./SPEC.md)。

## 版本管理

版本号统一由 [build.zig.zon](./build.zig.zon) 中的 `.version` 维护。在 `main` 分支更新版本号、推送对应的 `v*` 标签或手动触发 Release 工作流时，GitHub Actions 会自动打包源码并发布 Release。

## 许可证

- `zui` 核心库与源码发布包：[MIT](./LICENSE)。
- [`./Benchmark`](./Benchmark) 基准测试程序：第一方 `zui` Wayland/Vulkan 宿主代码采用 [MIT](./LICENSE)；基准场景规范与确定性数据集（`Benchmark/src/spec.zig`）移植自 [`zortax/gui-bench`](https://github.com/zortax/gui-bench) / [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench) 的 `apps/shared/dashboard.rs` 与 `cli.rs`（遵循 [Apache-2.0](./Benchmark/LICENSE-APACHE)，详见 [Benchmark/NOTICE](./Benchmark/NOTICE) 与 [Benchmark/README.md](./Benchmark/README.md)）。
