# zui

一个用 Zig 编写、速度极快、追求极致低内存占用的 UI 框架。

A fast, low-memory UI framework written in Zig.

> [!WARNING]
> **实验性项目 / Experimental**
> 本项目目前处于早期实验阶段，API、架构与渲染行为均不稳定，随时可能引入破坏性更新，请勿直接用于生产环境。
>
> This project is currently experimental and under active development. APIs, architecture, and behavior are unstable and subject to breaking changes without notice.

## 特性 / Highlights

- **高性能渲染 / Fast GPU Rendering**：单线程、无阻塞等待的 Vulkan 实例化渲染，支持保留式场景差分（scene diff）与局部脏矩形（damage rect）重绘。
- **低内存与低显存占用 / Low Memory Footprint**：按需增长的纹理数组分块、跨画布共享 `Atlas`、暂存缓冲区与离屏层自动回收（`trim`）。
- **核心渲染能力 / Core Capabilities**：圆角矩形、渐变、阴影、FreeType 矢量路径栅格化、字形图集、离屏渐隐与模糊层、组动效（cubic / spring / decay）及命中测试。
- **跨平台后端 / Cross-Platform**：统一 Vulkan 渲染后端，支持 Linux（Wayland）、Windows 与 macOS（MoltenVK）。

## 快速开始 / Quick Start

环境要求 / Requirements：
- Zig `0.17.1+`
- Vulkan 头文件（必要时通过 `RYN_VULKAN_INCLUDE` 指定路径）
- FreeType（Linux 链接系统 `freetype`；Windows / macOS 可通过 `RYN_FREETYPE` 指定静态库目录）

运行单元测试（无需 GPU）/ Run unit tests (no GPU required)：

```sh
zig build test
```

接口与设计细节见 [SPEC.md](./SPEC.md)。
For interface details, see [SPEC.md](./SPEC.md).

## 许可证 / License

[MIT](./LICENSE)
