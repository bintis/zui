<div align="center">

[简体中文](./README.md) | [日本語](./README.ja.md) | **English**

# zui

[![Release](https://img.shields.io/github/v/release/bintis/zui?include_prereleases&style=flat-square)](https://github.com/bintis/zui/releases/latest)
[![License: MIT](https://img.shields.io/github/license/bintis/zui?style=flat-square)](./LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.17.1%2B-f7a41d?style=flat-square)](https://ziglang.org/)

A Blazing Fast, ultra-low-memory UI framework written in Zig, purpose-built for 240Hz apps.

</div>

> [!WARNING]
> **Experimental**: This project is in early development. APIs, architecture, and rendering behavior are unstable and subject to breaking changes without notice. Not recommended for production use yet.

## Highlights

- **Fast GPU Rendering**: Single-threaded, non-blocking instanced Vulkan rendering with retained scene diffing and partial damage-rect redraws.
- **Low Memory & VRAM Footprint**: On-demand growing texture array chunks, shared `Atlas` across canvases, and automatic reclamation (`trim`) of staging buffers and offscreen layers.
- **Core Capabilities**: Rounded boxes, gradients, shadows, FreeType vector path rasterization, glyph atlases, offscreen fade & blur layers, group animations (cubic / spring / decay), and hit testing.
- **Cross-Platform Backend**: Unified Vulkan backend supporting Linux (Wayland), Windows, and macOS (MoltenVK).

## Benchmarks (`gui-bench`)

Across full-tree `app/3000` (all 3,000 real order rows and 3,000 wrapped message cards built without placeholder culling — `33,228` scene primitives) and virtualized `list/1M` (1,000,000 rows), every core `zui` operation completes within a single 240Hz frame budget (`4.16 ms`):

| `app/3000` / `list/1M` Metric | `zui` (`v0.1.1`) | Same-Host `mygo 1.0` (Speedup) | Official `gui-bench` Non-Culled #1 | Culled `nsh` / `nsh-rs`* |
| :--- | :---: | :---: | :---: | :---: |
| `hover-nav` | **0.28 ms** | 0.75 ms (2.7×) | `zgui` 1.81 ms (6.5×) | `nsh-rs`* 1.44 ms (5.1×) |
| `hover-row` | **0.33 ms** | 0.77 ms (2.3×) | `zgui` 2.89 ms (8.8×) | `nsh-rs`* 1.52 ms (4.6×) |
| `click-menu` | **0.28 ms** | 1.01 ms (3.6×) | `tauri` 5.83 ms (20.8×) | `nsh-rs`* 2.61 ms (9.3×) |
| `click-compare` | **0.34 ms** | 0.99 ms (2.9×) | `tauri` 6.31 ms (18.5×) | `nsh-rs`* 2.76 ms (8.1×) |
| `key-type` (3,000 msgs typing) | **0.28 ms** | 0.77 ms (2.7×) | `zgui` 2.63 ms (9.4×) | `nsh`* 6.53 ms (23.3×) |
| `key-search` (full-table search) | **1.58 ms** | 8.47 ms (5.4×) | `egui` 20.49 ms (13.0×) | `nsh`* 8.94 ms (5.7×) |
| `click-filter` (full-table filter) | **2.52 ms** | 4.46 ms (1.8×) | `egui` 25.86 ms (10.3×) | `nsh`* 9.78 ms (3.9×) |
| `click-sort` (3,000-row sort) | **2.68 ms** | 4.74 ms (1.8×) | `zgui` 21.34 ms (8.0×) | `nsh`* 18.36 ms (6.8×) |
| `page-messages` (3,000 msgs) | **3.33 ms** | 15.23 ms (4.6×) | `egui` 27.86 ms (8.4×) | `nsh`* 18.16 ms (5.5×) |
| `page-overview` (3,000 overview) | **3.78 ms** (2.97 ms low-load) | 14.17 ms (3.8–4.8×) | `egui` 32.01 ms (8.5–10.8×) | `nsh`* 17.12 ms (4.5–5.8×) |
| `list/1M` 1,000,000-row sort | **3.32 ms** | 73.82 ms (22.2×) | `egui` 11.37 ms (3.4×) | `nsh-rs` ~28 ms / `nsh` ~1100 ms |
| `list/1M` row hover / RSS | **0.29 ms / 37.7 MB** | 0.71 ms / 87.0 MB (2.4× / 2.3×) | `freya` 1.78 ms / 48.3 MB | `nsh-rs` 1.48 ms (5.1×) |
| Cold startup (`app/3000`) | **37.5 ms** | 170.2 ms (4.5×) | `tauri` 161.4 ms (4.3×) | `nsh`* 210.3 ms (5.6×) |
| Idle memory (`app/3000` RSS) | **41.3 MB** | 117.4 MB (2.8×) | `iced` 128.8 MB (3.1×) | `nsh`* 97.3 MB (2.4×) |
| Idle CPU (`app/3000`) | **0.018 ms/s** | 0.32 ms/s (18×) | `flutter` 0.09 ms/s (5×) | `nsh-rs`* 0.23 ms/s (13×) |
| Scroll CPU (144Hz full FPS, 0 drops) | **25.7 ms/s** | 129.7 ms/s (5.0×) | `zgui` 82 ms/s (3.2×) | `nsh-rs`* 75 ms/s (2.9×, 2 drops) |
| Min binary size | **0.41 MiB** | 10.38 MiB (25×) | `qt` 1.63 MiB / `zgui` 368 MiB (4×–900×) | `nsh-rs` 51.9 MiB (126×) |

**Data Sources & Methodology**:
- **Benchmark suite & harness**: Measured using [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench) (fork of [`zortax/gui-bench`](https://github.com/zortax/gui-bench)) under its headless Wayland compositor (`fakeland`, `1280×800`). Interaction latency follows `gui-bench`'s standard `input_to_commit_p50 + commit_to_ready_p50` metric (median input-to-GPU-frame-ready time excluding VBlank wait). The complete `zui` benchmark app lives in [`./Benchmark`](./Benchmark).
- **Same-host measurements (`zui v0.1.1` & `mygo`)**: Measured head-to-head on the same Linux x86_64 host (AMD Ryzen 7 8700G / Radeon 780M Graphics, Wayland `fakeland` @ 144Hz & 240Hz) against [`egoist/mygo`](https://github.com/egoist/mygo) `v1.0.0-beta.4` (GTK4 + Vulkan renderer).
- **Official leaderboard columns & `*` footnote**: "Official `gui-bench` Non-Culled #1" (per-metric best across 18 full-tree frameworks) and "Culled `nsh` / `nsh-rs`*" (`v0.8.1`) come from the published [`huacnlee.github.io/gui-bench`](https://huacnlee.github.io/gui-bench/) dataset (`data/2026-12-04-linux-x64`, 24-core Intel Core Ultra 7 270K Plus, Linux x86_64 @ 144Hz; cross-machine results are shown for reference while same-host `mygo` serves as the direct apples-to-apples control). `*` In `app/3000`, `nsh` / `nsh-rs` cull off-screen scroll children by default (~32 live rows + 2,968 placeholders) and are tracked outside `gui-bench`'s full-tree `app` ranking.

## Download & Quick Start

Download the source archive (`.tar.gz` / `.zip`) from [GitHub Releases](https://github.com/bintis/zui/releases/latest), or fetch a release directly with `zig fetch`:

```sh
zig fetch --save https://github.com/bintis/zui/releases/download/v0.1.1/zui-0.1.1.tar.gz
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

- `zui` core library and source release archives: [MIT](./LICENSE).
- [`./Benchmark`](./Benchmark) benchmark suite: first-party `zui` Wayland/Vulkan harness code is licensed under [MIT](./LICENSE); the benchmark scenario specification and deterministic dataset (`Benchmark/src/spec.zig`) are ported from `apps/shared/dashboard.rs` and `cli.rs` of [`zortax/gui-bench`](https://github.com/zortax/gui-bench) / [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench) under [Apache-2.0](./Benchmark/LICENSE-APACHE) (see [Benchmark/NOTICE](./Benchmark/NOTICE) and [Benchmark/README.md](./Benchmark/README.md)).
