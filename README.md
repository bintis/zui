<div align="center">

**简体中文** | [日本語](./README.ja.md) | [English](./README.en.md)

# zui

[![Release](https://img.shields.io/github/v/release/bintis/zui?include_prereleases&style=flat-square)](https://github.com/bintis/zui/releases/latest)
[![License: MIT](https://img.shields.io/github/license/bintis/zui?style=flat-square)](./LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.17.1%2B-f7a41d?style=flat-square)](https://ziglang.org/)

一个用 Zig 编写、速度极快、追求极致低内存占用的 UI 框架。

</div>

> [!WARNING]
> **实验性项目**：当前处于早期开发阶段，API、架构与渲染行为均不稳定，随时可能引入破坏性更新，请勿直接用于生产环境。

## 特性

- **高性能渲染**：单线程、无阻塞等待的 Vulkan 实例化渲染，支持保留式场景差分（scene diff）与局部脏矩形（damage rect）重绘。
- **低内存与低显存占用**：按需增长的纹理数组分块、跨画布共享 `Atlas`、暂存缓冲区与离屏层自动回收（`trim`）。
- **核心渲染能力**：圆角矩形、渐变、阴影、FreeType 矢量路径栅格化、字形图集、离屏渐隐与模糊层、组动效（cubic / spring / decay）及命中测试。
- **跨平台后端**：统一 Vulkan 渲染后端，支持 Linux（Wayland）、Windows 与 macOS（MoltenVK）。

## 获取与使用

可在 [GitHub Releases](https://github.com/bintis/zui/releases/latest) 下载源码发布包（`.tar.gz` / `.zip`），或通过 `zig fetch` 引入对应版本：

```sh
zig fetch --save https://github.com/bintis/zui/releases/download/<tag>/zui-<version>.tar.gz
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

[MIT](./LICENSE)
