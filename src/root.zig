// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");

pub const Rect = Bounds(f32);
pub const Region = Bounds(i32);

pub fn Bounds(comptime T: type) type {
    return struct {
        x: T = 0,
        y: T = 0,
        w: T = 0,
        h: T = 0,

        const Self = @This();
        const Area = if (@typeInfo(T) == .float) T else i64;

        pub fn edges(e: [4]T) Self {
            return .{ .x = e[0], .y = e[1], .w = e[2] - e[0], .h = e[3] - e[1] };
        }

        pub fn ends(a: Self) [4]T {
            return .{ a.x, a.y, a.x + a.w, a.y + a.h };
        }

        pub fn overlap(a: Self, b: Self) Self {
            const x = @max(a.x, b.x);
            const y = @max(a.y, b.y);
            const w = @max(0, @min(a.x + a.w, b.x + b.w) - x);
            const h = @max(0, @min(a.y + a.h, b.y + b.h) - y);
            return .{ .x = x, .y = y, .w = w, .h = h };
        }

        pub fn join(a: Self, b: Self) Self {
            const x = @min(a.x, b.x);
            const y = @min(a.y, b.y);
            const w = @max(a.x + a.w, b.x + b.w) - x;
            const h = @max(a.y + a.h, b.y + b.h) - y;
            return .{ .x = x, .y = y, .w = w, .h = h };
        }

        pub fn meets(a: Self, b: Self) bool {
            const across = a.x < b.x + b.w and b.x < a.x + a.w;
            return across and a.y < b.y + b.h and b.y < a.y + a.h;
        }

        pub fn area(a: Self) Area {
            const w: Area = @max(0, a.w);
            return w * @max(0, a.h);
        }
    };
}
pub const Color = [4]f32;
pub const Tag = u32;
pub const Size = struct { width: u32, height: u32, scale: f32 };
pub const Surface = struct { display: *anyopaque, window: *anyopaque };

pub const Stop = struct { color: Color, position: f32 };
pub const Gradient = union(enum) {
    linear: struct { angle_degrees: f32, stops: []const Stop },
    radial: struct { center: [2]f32, radius: [2]f32, stops: []const Stop },
};
pub const Fill = union(enum) { color: Color, gradient: Gradient };
pub const Edge = struct { color: Color, width: f32 };
pub const Shadow = struct { color: Color, offset: [2]f32, blur: f32, spread: f32 };
pub const Fit = enum(u8) { fill, cover, contain };

pub const Command = union(enum) {
    move: [2]f32,
    line: [2]f32,
    cubic: [3][2]f32,
    arc: struct { center: [2]f32, radius: f32, from: f32, to: f32, clockwise: bool },
    close,
};
pub const Rule = enum(u8) { nonzero, even_odd };
pub const Join = enum(u8) { miter, round, bevel };
pub const Cap = enum(u8) { butt, round, square };
pub const Stroke = struct {
    width: f32,
    color: Color,
    join: Join = .miter,
    cap: Cap = .butt,
};
pub const Path = struct {
    id: u64 = 0,
    commands: []const Command,
    rule: Rule = .nonzero,
    fill: ?Fill = null,
    stroke: ?Stroke = null,
};
pub const Quad = struct { dest: Rect, source: Rect };

pub const Ease = struct { duration_ms: f32, curve: Curve };
pub const Item = union(enum) {
    box: struct {
        rect: Rect,
        radii: [4]f32 = @splat(0),
        fill: Fill,
        edge: ?Edge = null,
        ease: ?Ease = null,
    },
    shadow: struct { rect: Rect, radii: [4]f32 = @splat(0), shadow: Shadow, ease: ?Ease = null },
    picture: struct {
        key: []const u8,
        rect: Rect,
        fit: Fit = .fill,
        radii: [4]f32 = @splat(0),
        alpha: f32 = 1,
        flip_y: bool = false,
        fade: [4]f32 = @splat(0),
    },
    glyphs: struct { page: u32, quads: []const Quad, color: Color },
    path: Path,
};
pub const Clip = struct { rect: Rect, radius: f32 = 0 };
pub const Group = struct {
    transform: [6]f32 = .{ 1, 0, 0, 1, 0, 0 },
    clip: ?Clip = null,
    alpha: f32 = 1,
    tone: [2]f32 = .{ 1, 1 },
    fade: ?[4]f32 = null,
    exit: ?Motion = null,
    blur: f32 = 0,
    backdrop_blur: f32 = 0,
    glass: ?*const Glass = null,
    progressive_blur: ?*const ProgressiveBlur = null,
    theme_wave: ?*const ThemeWave = null,
};

pub const Property = enum(u8) { translation, scale, opacity, tone };
pub const Curve = union(enum) {
    cubic: [4]f32,
    spring: struct { stiffness: f32, damping: f32, mass: f32 },
    decay: struct { time_constant_ms: f32 },
};
pub const Motion = struct {
    property: Property,
    to: [2]f32,
    duration_ms: f32,
    delay_ms: f32 = 0,
    curve: Curve,
    from: ?[2]f32 = null,
    repeat: u16 = 1,
    alternate: bool = false,
};

pub const Present = enum(u8) { fifo, mailbox };
pub const Options = struct { present: Present = .fifo, images: u32 = 0, spare: bool = false };
pub const Format = enum(u8) { rgba8, bc7 };
pub const Pixels = struct {
    format: Format,
    width: u32,
    height: u32,
    levels: u8 = 1,
    bytes: []const u8,
    mips: bool = true,
    owner: ?std.mem.Allocator = null,
};
pub const glyph_side: u32 = 1024;
pub const Box = extern struct { x: i32, y: i32, w: u32, h: u32 };
pub const Frame = struct {
    drawn: bool,
    more: bool,
    instances: u32,
    draws: u32,
    rects: []const Box = &.{},
    clear: bool = false,
    buffer: ?u8 = null,
    fence: i32 = -1,
    step_ns: u64 = std.math.maxInt(u64),
};
pub const Buffer = struct {
    fd: i32,
    width: u32,
    height: u32,
    stride: u32,
    offset: u32,
    modifier: u64,
    format: u32,
};
pub const Memory = struct {
    swapchain: u64 = 0,
    images: u32 = 0,
    canvas: u64 = 0,
    pictures: u64 = 0,
    glyphs: u64 = 0,
    paths: u64 = 0,
    chunks: u32 = 0,
    layers: u64 = 0,
    records: u64 = 0,
    staging: u64 = 0,
    taps: u64 = 0,
};
pub const Tap = struct { ns: u64, rects: []const Box, pixels: []const u8 };
pub const Vulkan = if (features.active.world) struct {
    get: ?*const anyopaque,
    instance: ?*anyopaque,
    physical: ?*anyopaque,
    device: ?*anyopaque,
    queue: ?*anyopaque,
    family: u32,
    format: u32,
    indirect: bool,
} else @compileError(features.world_off);
pub const Stage = if (features.active.world) struct {
    commands: ?*anyopaque,
    view: ?*anyopaque,
    width: u32,
    height: u32,
    slot: u8,
} else @compileError(features.world_off);
pub const World = if (features.active.world) struct {
    context: *anyopaque,
    draw: *const fn (context: *anyopaque, stage: Stage) void,
} else @compileError(features.world_off);
pub const Error = error{Unavailable} || std.mem.Allocator.Error;

pub const Graphics = enum { automatic, vulkan, d3d12, d3d11 };
pub var graphics: Graphics = if (features.active.direct)
    .automatic
else
    @compileError(features.direct_off);

pub fn graphicsName() []const u8 {
    if (comptime !features.active.direct) @compileError(features.direct_off);
    return switch (@import("gpu/device.zig").runs) {
        .automatic => "none",
        .vulkan => "Vulkan",
        .d3d12 => "Direct3D 12",
        .d3d11 => "Direct3D 11",
    };
}

pub fn addPrograms(bytes: []const u8) error{ BadPrograms, OutOfMemory }!void {
    if (comptime !features.active.direct) @compileError(features.direct_off);
    if (builtin.os.tag != .windows) return;
    return @import("gpu/direct/programs.zig").add(bytes);
}

pub const features = @import("features.zig");
pub const Features = features.Features;
pub const glass_mod = @import("glass.zig");
pub const Glass = glass_mod.Glass;
pub const GlassStyle = glass_mod.GlassStyle;
pub const GlassPane = glass_mod.GlassPane;
pub const ProgressiveBlur = glass_mod.ProgressiveBlur;
pub const ThemeWave = glass_mod.ThemeWave;
pub const surface = @import("surface.zig");
pub const SurfaceOptions = surface.SurfaceOptions;
pub const ExternalFormat = surface.ExternalFormat;
pub const ExternalHandle = surface.ExternalHandle;
pub const ExternalTexture = surface.ExternalTexture;
pub const Scene = @import("scene.zig").Scene;
pub const Sample = @import("motion.zig").Sample;
pub const sample = @import("motion.zig").sample;
pub const Canvas = @import("canvas.zig").Canvas;
pub const Atlas = @import("atlas.zig").Atlas;
pub const HostHeap = @import("gpu/device.zig").HostHeap;
pub const Trace = if (features.active.world)
    @import("gpu/device.zig").Trace
else
    @compileError(features.world_off);
pub const pipeline_cache = @import("gpu/pipeline_cache.zig");

test {
    _ = @import("motion.zig");
    _ = @import("path.zig");
    _ = @import("glass.zig");
    _ = @import("surface.zig");
    _ = @import("gpu/import.zig");
    _ = @import("gpu/device.zig");
    _ = @import("gpu/pipeline_cache.zig");
    _ = @import("scene.zig");
    _ = @import("ring.zig");
    _ = @import("canvas.zig");
    _ = @import("sheets.zig");
    _ = @import("canvas_test.zig");
    _ = @import("fade_test.zig");
    _ = @import("atlas.zig");
    _ = @import("textures.zig");
    if (comptime features.active.world) {
        _ = @import("backdrop.zig");
        _ = @import("world.zig");
        _ = @import("gpu/ahead.zig");
    }
    if (comptime features.active.direct) {
        _ = @import("gpu/direct/formats.zig");
        _ = @import("gpu/direct/programs.zig");
        _ = @import("gpu/direct/record.zig");
        _ = @import("gpu/direct/d3d12_state.zig");
        _ = @import("gpu/direct/d3d12_plan.zig");
        _ = @import("gpu/direct/d3d11_feed.zig");
        if (builtin.os.tag == .windows) _ = @import("gpu/direct/d3d11_gpu.zig");
    }
}
