# Desktop renderer checks

Build from this directory with the pinned Zig version in `.zigversion`. Set `ZUI_ROOT` to a separate source tree to exercise a
specific revision. Otherwise the host uses the repository containing this directory. Use the same
compiler, options, workload, display, driver and build of the host on both sides of a comparison.

```sh
zig build test install -Doptimize=ReleaseFast
zig-out/bin/zui-probe local.csv verify 960 540 2 1 1 1 all 125 60
zig-out/bin/zui-probe full.csv reference 960 540 2 1 1 1 all 125 60
zig-out/bin/zui-compare pixels local.csv full.csv 125
zig-out/bin/zui-probe paced.csv timed 1920 1080 60 10 5 0 all 125 60
zig-out/bin/zui-compare rounds paced.csv
zig-out/bin/zui-compare report paced.csv
```

The positional arguments are the output file, mode, width, height, seconds, warm-up seconds, rounds,
visibility, scene, last frame or sample count, and input Hz. Optional arguments name the image
prefix, first and last frame for readback. Give each run a new path. A result ends with `done`.
Capture, trace, timeline and unpaced runs are separate from paced performance measurements.
For a short board replay, select a single scene and keep the original last tick and scale count.
Skipped scenes still advance the simulated clock. This preserves the animation timestamps.
Use the full sequence to check resource lifetimes and interactions with earlier scenes.

On Windows, pass `-Dprecise-wake=true` to use one high resolution waitable timer per active
benchmark window. It schedules paced inputs and waits between retries and readbacks. The renderer
never waits. The default keeps the original host clock. The new mode records `rate_waitable` and
fails if the timer is unavailable. Use the same setting for both builds. The comparison tool
rejects mixed timing captures. Short diagnostic runs still do not qualify for release.

Windows needs FreeType. Set `ZUI_FREETYPE` to the development prefix and supply the matching
runtime libraries. The Wayland host uses the dependencies from the parent benchmark and the
wayland-scanner tool. Use `ZUI_WAYLAND_PROTOCOLS` to override the protocol root. Vulkan builds
use `ZUI_VULKAN_INCLUDE`. A real macOS window needs the SDK and a GUI session.

| Mode | Exercise |
| --- | --- |
| idle, quick, timed, soak | Idle work, throughput, paced interaction, sustained scrolling |
| verify, reference | Incremental versus full redraw |
| board, board_full | Text, images, clips, drag, scroll, effects and device scales |
| migration, migration_full | Paths, layered geometry, clipping and animated hit testing |
| reuse, reuse_full | Scroll bands, local edits, reversals, glass dependencies and resets |
| shared, lifecycle, reopen, pause | Multiple windows, resizing, detach, release and visibility |
| transfer, pressure, exhaustion | Pixel ownership, upload budget, readback backlog and failures |
| domain, burst | Shared atlas versions, resource notifications and rapid stream replacement |
| stages, features | System composition controls and independent feature profiles |
| signals, dxgi, kmt, dmabuf | Backend failures, external inputs and Linux export |
| keyed | Direct3D 11 mutex contention, handoff, producer reuse and rejected imports |
| iosurface | CA owner subtree, padded BGRA and RGBA, release, bad imports and reattachment |
| timeline | Wayland presentation feedback |
| gpu | Independent timestamp pairs with frame and slot identity |
| residency | Linux host allocator diagnostics |

Use `-Dtrace=true` for per-frame work records. The `logic` step builds the CPU replay executable.
Use `-Dread-window=true` on Vulkan and Direct3D to inspect the output before presentation or to
inject submission failures. On Windows and macOS, `-Dnative-renderer=true` selects Direct3D 11 or
CA. Add `-Dd3d12=true` on Windows to select Direct3D 12. Both Direct3D builds run the Vulkan
renderer of `desktop/` on the layer in `src/gpu/direct/`. `src/` reaches the same layer with
`zui_features.direct`. Direct3D 12 accepts NT handles only, so `kmt` needs Vulkan or Direct3D 11.
For a Windows rotation check, set `-Dwindow-images=2` or `-Dwindow-images=8` and add
`-Dwindow-fifo=true` for FIFO or `-Dtransparent=true` for a composition window. The defaults
are three requested buffers, mailbox and a regular HWND. Read the observed buffer count in the
`.window` rows. Direct3D 11 reports one image more than the window has.

For Windows `stages`, the test host paints the parent white under the entire child. The child
has no background brush. Check its system-composited RGB against the readback over white,
including the old positions after movement. A 16-pixel border exposes the parent color.
A successful canvas read alone does not establish the color behind a transparent child.

For a macOS compatibility check pass `-Dmetal-parent=true` to host the CA subtree in a CAMetalLayer.

The reference, board_full, migration_full and reuse_full modes disable partial copies, retained
rasters, scrolling and background caches on revisions that support those controls. With trace
enabled the host writes a `.detail` table for allocation and timing fields. A reference read on
a revision with diagnostics fails with `ReferenceReused` if it reports a cache hit or reused
scroll pixels. The offscreen layers can keep their allocations while redrawing their contents. On
revisions with public diagnostics it also writes a `.render` table with target generation, accepted
submission number, fallback, redraw, changed, copied and present areas, scroll reuse, text rasters,
layer counts and surface residency. Join by scene, round and tick within a run. CPU transaction
duration in the CA present column gives no timing information about GPU completion or display.
Keep both trace and output inspection disabled for timing runs.

On revisions with public diagnostics, phase durations and work counters include each attempt
through acceptance of a frame. The final attempt supplies the presentation area, layer occupancy
and fallback. Vulkan staged bytes count the requested payload of each successful reservation
including borrowed space and buffers replaced during recording. Alignment gaps are excluded.
On the original renderer, the host can only inspect the selected slot after the last call.
Warmup can switch slots and a borrowed range can belong to a different slot. Archive those
readings separately and check per-reservation events before attributing a change to the renderer.

The public `gpuTime()` sums completed queries since the last call. It can return zero or combine
several submissions. To inspect individual frames separately use `-Dgpu-samples=true` on Vulkan or
Direct3D and run `gpu` with a moving scene, seconds and input rate. This reads prior timestamp
pairs at the next scheduled input and once after the round. It requires a completed fence. Each row includes the public aggregate, retries, generation, slot,
status, raw tick pair, period in nanoseconds, duration and observation start. Only `ready` rows
have a usable duration. Keep missing samples and retries in the results. Extra reads cost time,
so exclude these runs from CPU and end-to-end release comparisons.

For Wayland presentation diagnostics build with `-Dpresent-time=true` and select a moving scene.

```sh
zig-out/bin/zui-probe display.csv timeline 1920 1080 60 10 5 1 scroll 125 60
```

The independent contracts check buffer rotation, movement, version changes, swept geometry,
pixel tolerances and submission deadlines. Keep raw failures and label incomplete observations.
Tests using a simulator, a software driver or a virtual compositor do not establish native display
latency. Cross-target compilation alone cannot qualify a native backend.

From the repository root, use a fresh prefix to compare CA model frames with archived images.
The desktop image rule and masks are in `contracts/samples.zig`. A model row records work and
pixel checksums. Its absent timing fields are empty. This test does not run AppKit.

```sh
zig build test-ca -Doptimize=ReleaseFast -Dmodel-frames=34 -Dmodel-gold=ca-model
zig run Benchmark/native/contracts/samples.zig -- desktop old-gold ca-model
```

The prefixes identify the two reference suites (`-panels` and `-pieces`). Each suite produces
a CSV plus full BGRA and rectangle files at ticks 33 and 34 on all four scales.
