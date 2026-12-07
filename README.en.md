<div align="center">

[简体中文](./README.md) | [日本語](./README.ja.md) | **English**

# zui

[![Release](https://img.shields.io/github/v/release/bintis/zui?include_prereleases&style=flat-square)](https://github.com/bintis/zui/releases/latest)
[![License: MIT](https://img.shields.io/github/license/bintis/zui?style=flat-square)](./LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.17.1%2B-f7a41d?style=flat-square)](https://ziglang.org/)

A fast, low-memory UI framework written in Zig.

</div>

> [!WARNING]
> **Experimental**: This project is in early development. APIs, architecture, and rendering behavior are unstable and subject to breaking changes without notice. Not recommended for production use yet.

## Highlights

- **Fast GPU Rendering**: Single-threaded, non-blocking instanced Vulkan rendering with retained scene diffing and partial damage-rect redraws.
- **Low Memory & VRAM Footprint**: On-demand growing texture array chunks, shared `Atlas` across canvases, and automatic reclamation (`trim`) of staging buffers and offscreen layers.
- **Core Capabilities**: Rounded boxes, gradients, shadows, FreeType vector path rasterization, glyph atlases, offscreen fade & blur layers, group animations (cubic / spring / decay), and hit testing.
- **Cross-Platform Backend**: Unified Vulkan backend supporting Linux (Wayland), Windows, and macOS (MoltenVK).

## Download & Quick Start

Download the source archive (`.tar.gz` / `.zip`) from [GitHub Releases](https://github.com/bintis/zui/releases/latest), or fetch a release directly with `zig fetch`:

```sh
zig fetch --save https://github.com/bintis/zui/releases/download/<tag>/zui-<version>.tar.gz
```

Requirements:
- Zig `0.17.1+`
- Vulkan headers (set `RYN_VULKAN_INCLUDE` if not in your system include path)
- FreeType (links system `freetype` on Linux; set `RYN_FREETYPE` to the static library directory on Windows / macOS)

Run unit tests (no GPU required):

```sh
zig build test
```

See [SPEC.md](./SPEC.md) for interface specifications.

## Versioning

The project version is managed centrally in [build.zig.zon](./build.zig.zon) (`.version`). Updating `.version` on `main`, pushing a matching `v*` tag, or triggering the workflow manually automatically packages the source archives and publishes a GitHub Release.

## License

[MIT](./LICENSE)
