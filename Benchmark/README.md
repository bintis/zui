# zui Benchmark Suite (`gui-bench`)

Wayland + Vulkan benchmark application implementing the [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench) (`app/30..3000` dashboard & `list/10K..1M` virtual list) specification on top of `zui`.

## Requirements (Linux)

- Zig `0.18.0-dev.2051+779ca78e4` (the pinned version; the oldest that builds is `0.18.0-dev.1452+1261d08ff`)
- `pkg-config`, `wayland-client`, `wayland-protocols`, `wayland-scanner`
- `freetype2`, `harfbuzz`, `fontconfig`, `xkbcommon`
- Vulkan headers (`ZUI_VULKAN_INCLUDE` if outside `/usr/include`) and Vulkan loader (`libvulkan.so.1`)

On NixOS, `./env.sh` automatically discovers required packages from `/nix/store` and caches the resolved environment in `.env-cache.sh` (gitignored). On standard Linux distributions, `./env.sh` uses the system `pkg-config` environment directly.

## Build & Test

With ZUI's own build dependencies configured, `zig build test` in this directory runs on
Windows and Linux even if Wayland or pkg-config is missing. The GUI executable still requires
the Linux packages above. A missing package fails the install step.

Run the benchmark dataset & sorting unit tests (including 600,000-row radix sort tie-stability verification):

```sh
./env.sh zig build test
```

Build both `ReleaseFast` (`target/release/zui-bench`) and `ReleaseSmall` (`target/min/zui-bench`, `~0.41 MiB`):

```sh
./build.sh
```

## Running with `gui-bench`

Symlink this directory as `apps/zui` inside a checkout of [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench):

```sh
ln -s /path/to/zui/Benchmark /path/to/gui-bench/apps/zui
```

`./env.sh` resolves `ZUI_ROOT` physically through symlinks (or honors an explicit `ZUI_ROOT=/path/to/zui`), so `gui-bench` can invoke `./build.sh` and benchmark `target/release/zui-bench` / `target/min/zui-bench` directly.

## Origin & License

- **Benchmark specification & dataset (`src/spec.zig`)**: Ported from `apps/shared/dashboard.rs` and `apps/shared/cli.rs` of [`zortax/gui-bench`](https://github.com/zortax/gui-bench) and [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench) under **Apache-2.0** (see [`./LICENSE-APACHE`](./LICENSE-APACHE) and [`./NOTICE`](./NOTICE)), with `zui`-specific Zig modifications (static buffers and 32-bit packed LSD radix sort) under `MIT AND Apache-2.0`.
- **First-party `zui` harness**: The Wayland + Vulkan host, text shaping/caching engine, retained scene builder, and build scripts in `Benchmark/` (`build.zig`, `build.sh`, `env.sh`, `src/c.h`, `src/main.zig`, `src/window.zig`, `src/text.zig`, `src/dashboard.zig`) are licensed under **[MIT](../LICENSE)**.
- **Core `zui` library**: `../src/` and the published `zui` source release archives do **not** include `Benchmark/` and remain pure **[MIT](../LICENSE)**.
