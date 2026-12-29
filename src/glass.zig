// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const gpu = @import("backends/vulkan/glass.zig");

pub const Stores = gpu.Stores;
pub const composite = gpu.composite;
pub const freeStores = gpu.freeStores;
pub const restStores = gpu.restStores;
pub const planStores = gpu.planStores;
pub const drawPane = gpu.drawPane;

pub const max_panes: usize = 8;
pub const store_limit: u64 = 4 << 20;
pub const lens_limit = [2]u32{ 512, 256 };
pub const lens_levels = 3;
const lens_room: f32 = 16;
const large_pane = 400_000;
const block_side = 128;

pub const GlassStyle = enum(u8) { regular, clear };

pub const GlassSource = enum(u8) { blur, frost, sharp, none };
pub const GlassEdge = enum(u8) { open, clamp };
pub const GlassProfile = enum(u8) { snell, rim, radial };

pub const Room = struct {
    down: u32,
    size: [2]u32,
    texels: u64,

    pub fn fits(r: Room, have: [2]u32) bool {
        if (have[0] < r.size[0] or have[1] < r.size[1]) return false;
        return texelsOf(have, 1) == texelsOf(r.size, 1);
    }
};

pub fn texelsOf(size: [2]u32, levels: u32) u64 {
    var sum: u64 = 0;
    for (0..levels) |level| {
        const shift: u5 = @intCast(level);
        const wide = std.mem.alignForward(u64, @max(1, size[0] >> shift), block_side);
        const high = std.mem.alignForward(u64, @max(1, size[1] >> shift), block_side);
        sum += wide * high;
    }
    return sum;
}

pub fn shrink(reach: f32) u32 {
    return if (reach < 4) 1 else if (reach < 16) 2 else 4;
}

pub const GlassPane = struct {
    rect: zui.Rect,
    radii: [4]f32 = @splat(0),
};

pub const Glass = struct {
    blur: f32 = 10,
    bezel: f32 = 36,
    refraction: f32 = 1.6,
    low: f32 = 0.541,
    high: f32 = 1.0,
    curve: f32 = 1.2,
    saturation: f32 = 1.0,
    rim: f32 = 0.35,
    rim_width: f32 = 1.0,
    light_angle: f32 = std.math.pi * 0.5,
    tint: zui.Color = .{ 0, 0, 0, 0 },
    radii: [4]f32 = @splat(0),
    merge: f32 = 0,
    panes: []const GlassPane = &.{},
    source: GlassSource = .blur,
    edge: GlassEdge = .open,
    profile: GlassProfile = .snell,
    bend: f32 = 0,
    band: f32 = 0,
    bend_curve: f32 = 1.6,
    magnify: f32 = 0,
    dispersion: f32 = 0,
    frost: f32 = 0,
    fill: zui.Color = .{ 0, 0, 0, 0 },
    bevel: f32 = 0,
    light: f32 = 0,
    studio: bool = false,
    glow: [4]f32 = @splat(0),
    press: [4]f32 = @splat(0),
    keep_alpha: bool = false,

    fn blurred(g: Glass) f32 {
        return switch (g.source) {
            .blur, .frost => @max(0, g.blur),
            .sharp, .none => 0,
        };
    }

    pub fn roomOf(g: Glass, pane: [2]u32, scale: f32) Room {
        var down: u32 = 1;
        if (g.source == .frost) {
            const large = @as(u64, pane[0]) * pane[1] > large_pane;
            down = if (large and g.blur * scale >= 16) 8 else 4;
        }
        if (g.source == .sharp) {
            while (pane[0] > lens_limit[0] * down or pane[1] > lens_limit[1] * down) down *= 2;
        }
        const size = [2]u32{ (pane[0] + down - 1) / down, (pane[1] + down - 1) / down };
        const soft = shrink(g.blur * scale);
        return .{ .down = down, .size = size, .texels = switch (g.source) {
            .frost => 2 * texelsOf(size, 1),
            .blur => texelsOf(size, 1) + texelsOf(.{ size[0] / soft, size[1] / soft }, 1),
            .sharp, .none => 0,
        } };
    }

    pub fn flat(g: Glass) Glass {
        const open = 1 - g.tint[3];
        const share = std.math.clamp(g.frost, 0, 1);
        const seen = open * std.math.clamp(g.high - g.low, 0, 1);
        const cover = ((1 - seen) * (1 - share)) + (g.fill[3] * share);
        var out = g;
        out.source = .none;
        out.fill = .{ 0, 0, 0, cover };
        for (out.fill[0..3], g.tint[0..3], g.fill[0..3]) |*channel, tint, fill| {
            const veil = (open * g.low) + (g.tint[3] * tint);
            const light = (veil * (1 - share)) + (fill * g.fill[3] * share);
            channel.* = light / @max(cover, 0.0001);
        }
        return out;
    }

    fn word(g: Glass) u32 {
        const source: u32 = @backingInt(g.source);
        const profile: u32 = @backingInt(g.profile);
        const held: u32 = @intFromBool(g.edge == .clamp);
        const studio: u32 = @intFromBool(g.studio);
        const kept: u32 = @intFromBool(g.keep_alpha);
        const look = (source << 8) | (profile << 10);
        return @backingInt(Mode.glass) | look | (held << 12) | (studio << 13) | (kept << 14);
    }
};

pub const ProgressiveBlur = struct {
    blur: f32 = 16,
    start: [2]f32 = .{ 0, 0 },
    end: [2]f32 = .{ 0, 1 },
    radii: [4]f32 = @splat(0),
    tint: zui.Color = .{ 0, 0, 0, 0 },
};

pub const ThemeWave = struct {
    center: [2]f32 = .{ 0, 0 },
    radius: f32 = 0,
    feather: f32 = 48,
    invert: bool = false,
    radii: [4]f32 = @splat(0),
};

pub const Effect = union(enum) {
    glass: Glass,
    progressive_blur: ProgressiveBlur,
    theme_wave: ThemeWave,

    pub fn blurReach(e: Effect) f32 {
        return switch (e) {
            .glass => |g| g.blurred(),
            .progressive_blur => |p| @max(0, p.blur),
            .theme_wave => 0,
        };
    }

    pub fn reads(e: Effect) bool {
        return e != .glass or e.glass.source != .none;
    }

    pub fn softens(e: Effect) bool {
        return e.blurReach() > 0 and (e != .glass or e.glass.source == .blur);
    }

    pub fn padPixels(e: Effect, scale: f32) i32 {
        return switch (e) {
            .glass => |g| blk: {
                if (g.edge == .clamp) break :blk 0;
                const lens = g.source == .sharp;
                const reach = if (lens) lens_room else @max(g.blur, g.bezel * g.refraction * 0.5);
                break :blk @intFromFloat(@ceil(reach * scale));
            },
            .progressive_blur => |p| @intFromFloat(@ceil(@max(0, p.blur) * scale)),
            .theme_wave => 0,
        };
    }
};

pub const Mode = enum(u32) {
    glass = 0,
    progressive_blur = 1,
    theme_wave = 2,
};

pub const GpuParams = extern struct {
    layer_box: [4]f32,
    edge_box: [4]f32,
    tex_limit: [4]f32,
    tint: [4]f32,
    optics_a: [4]f32,
    optics_b: [4]f32,
    optics_c: [4]f32,
    meta: [4]u32,
    optics_d: [4]f32,
    optics_e: [4]f32,
    glow: [4]f32,
    press: [4]f32,
    pane_rects: [max_panes][4]f32,
    pane_radii: [max_panes][4]f32,
};

pub const Push = extern struct {
    destination: [4]f32,
    param_index: u32,
    veil: u32 = 0,
    pad1: u32 = 0,
    pad2: u32 = 0,
};

fn bytes(color: zui.Color) u32 {
    const V = @Vector(4, f32);
    const zero: V = @splat(0);
    const one: V = @splat(1);
    const full: V = @splat(255);
    const scaled = @round(@min(@max(@as(V, color), zero), one) * full);
    return @bitCast(@as(@Vector(4, u8), @intFromFloat(scaled)));
}

pub fn packGlass(
    g: Glass,
    layer_box: [4]f32,
    edge_box: [4]f32,
    sharp_limit: [2]f32,
    blur_limit: [2]f32,
    alpha: f32,
    scale: f32,
) GpuParams {
    var out: GpuParams = std.mem.zeroes(GpuParams);
    out.layer_box = layer_box;
    out.edge_box = edge_box;
    out.tex_limit = .{ sharp_limit[0], sharp_limit[1], blur_limit[0], blur_limit[1] };
    out.tint = g.tint;
    const bezel = @max(1.0, g.bezel);
    const bend: [2]f32 = switch (g.profile) {
        .snell => .{ bezel, g.refraction * bezel },
        .rim, .radial => .{ @max(0.01, g.band), g.bend },
    };
    out.optics_a = .{ bend[0], bend[1], g.low, g.high };
    out.optics_b = .{
        @max(0.01, g.curve),
        @max(0.0, g.saturation),
        @max(0.0, g.rim),
        @max(0.1, g.rim_width),
    };
    out.optics_c = .{
        @cos(g.light_angle),
        @sin(g.light_angle),
        @max(0.0, g.merge),
        std.math.clamp(alpha, 0, 1),
    };
    out.optics_d = .{
        @max(0.01, g.bend_curve),
        @max(0.0, g.magnify),
        @max(0.0, g.dispersion),
        std.math.clamp(g.frost, 0, 1),
    };
    out.optics_e = .{
        @max(0.0, g.bevel),
        std.math.clamp(g.light, 0, 1),
        if (g.source == .blur) g.blurred() / 12 else 0,
        0,
    };
    out.glow = .{ g.glow[0], g.glow[1], @max(0.01, g.glow[2]), @max(0.0, g.glow[3]) };
    const white = std.math.clamp(g.press[3], 0, 1);
    out.press = .{ g.press[0], g.press[1], @max(0.01, g.press[2]), white };
    if (g.panes.len == 0) {
        out.meta = .{ g.word(), 1, @bitCast(scale), bytes(g.fill) };
        out.pane_rects[0] = edge_box;
        out.pane_radii[0] = g.radii;
    } else {
        const count: usize = @min(g.panes.len, max_panes);
        out.meta = .{ g.word(), @intCast(count), @bitCast(scale), bytes(g.fill) };
        for (g.panes[0..count], 0..) |pane, i| {
            out.pane_rects[i] = .{ pane.rect.x, pane.rect.y, pane.rect.w, pane.rect.h };
            out.pane_radii[i] = pane.radii;
        }
    }
    return out;
}

pub fn packProgressive(
    p: ProgressiveBlur,
    layer_box: [4]f32,
    edge_box: [4]f32,
    sharp_limit: [2]f32,
    blur_limit: [2]f32,
    alpha: f32,
    scale: f32,
) GpuParams {
    var out: GpuParams = std.mem.zeroes(GpuParams);
    out.layer_box = layer_box;
    out.edge_box = edge_box;
    out.tex_limit = .{ sharp_limit[0], sharp_limit[1], blur_limit[0], blur_limit[1] };
    out.tint = p.tint;
    out.optics_a = .{ p.start[0], p.start[1], p.end[0], p.end[1] };
    out.optics_c = .{ 0, 0, 0, std.math.clamp(alpha, 0, 1) };
    out.meta = .{ @backingInt(Mode.progressive_blur), 1, @bitCast(scale), 0 };
    out.pane_radii[0] = p.radii;
    return out;
}

pub fn packWave(
    w: ThemeWave,
    layer_box: [4]f32,
    edge_box: [4]f32,
    sharp_limit: [2]f32,
    blur_limit: [2]f32,
    alpha: f32,
    scale: f32,
) GpuParams {
    var out: GpuParams = std.mem.zeroes(GpuParams);
    out.layer_box = layer_box;
    out.edge_box = edge_box;
    out.tex_limit = .{ sharp_limit[0], sharp_limit[1], blur_limit[0], blur_limit[1] };
    out.optics_a = .{
        w.center[0],
        w.center[1],
        @max(0.0, w.radius),
        @max(0.5, w.feather),
    };
    out.optics_c = .{ if (w.invert) 1.0 else 0.0, 0, 0, std.math.clamp(alpha, 0, 1) };
    out.meta = .{ @backingInt(Mode.theme_wave), 1, @bitCast(scale), 0 };
    out.pane_radii[0] = w.radii;
    return out;
}

test "glass gpu params layout matches std430 alignment and packs panes" {
    try std.testing.expectEqual(@as(usize, 448), @sizeOf(GpuParams));
    try std.testing.expectEqual(@as(usize, 112), @offsetOf(GpuParams, "meta"));
    try std.testing.expectEqual(@as(usize, 128), @offsetOf(GpuParams, "optics_d"));
    try std.testing.expectEqual(@as(usize, 144), @offsetOf(GpuParams, "optics_e"));
    try std.testing.expectEqual(@as(usize, 160), @offsetOf(GpuParams, "glow"));
    try std.testing.expectEqual(@as(usize, 176), @offsetOf(GpuParams, "press"));
    try std.testing.expectEqual(@as(usize, 192), @offsetOf(GpuParams, "pane_rects"));
    try std.testing.expectEqual(@as(usize, 320), @offsetOf(GpuParams, "pane_radii"));
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(Push));
    const panes = [_]GlassPane{
        .{ .rect = .{ .x = 10, .y = 20, .w = 80, .h = 40 }, .radii = @splat(16) },
        .{ .rect = .{ .x = 96, .y = 20, .w = 80, .h = 40 }, .radii = @splat(16) },
    };
    const packed_g = packGlass(
        .{ .merge = 24, .panes = &panes },
        .{ 0, 0, 200, 100 },
        .{ 10, 20, 166, 40 },
        .{ 1, 1 },
        .{ 1, 1 },
        1,
        2,
    );
    try std.testing.expectEqual(@as(u32, 0), packed_g.meta[0]);
    try std.testing.expectEqual(@as(u32, 2), packed_g.meta[1]);
    try std.testing.expectEqual(@as(f32, 24), packed_g.optics_c[2]);
}

test "a default glass packs the optics of the snell pane" {
    const box: [4]f32 = .{ 10, 20, 166, 40 };
    const got = packGlass(.{}, .{ 0, 0, 200, 100 }, box, .{ 0.5, 0.25 }, .{ 0.75, 0.5 }, 1, 2);
    const scale: u32 = @bitCast(@as(f32, 2));
    try std.testing.expectEqual([4]f32{ 0, 0, 200, 100 }, got.layer_box);
    try std.testing.expectEqual(box, got.edge_box);
    try std.testing.expectEqual([4]f32{ 0.5, 0.25, 0.75, 0.5 }, got.tex_limit);
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, got.tint);
    try std.testing.expectEqual([4]f32{ 36, @as(f32, 1.6) * 36, 0.541, 1 }, got.optics_a);
    try std.testing.expectEqual([4]f32{ 1.2, 1, 0.35, 1 }, got.optics_b);
    for ([4]f32{ 0, 1, 0, 1 }, got.optics_c) |want, value| {
        try std.testing.expectApproxEqAbs(want, value, 0.000001);
    }
    try std.testing.expectEqual([4]u32{ 0, 1, scale, 0 }, got.meta);
    try std.testing.expectEqual(box, got.pane_rects[0]);
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, got.pane_radii[0]);
    try std.testing.expectEqual([4]f32{ 1.6, 0, 0, 0 }, got.optics_d);
    try std.testing.expectEqual([4]f32{ 0, 0, @as(f32, 10) / 12, 0 }, got.optics_e);
    try std.testing.expectEqual(@as(f32, 0), got.glow[3]);
    try std.testing.expectEqual(@as(f32, 0), got.press[3]);
    const effect: Effect = .{ .glass = .{} };
    try std.testing.expectEqual(@as(f32, 10), effect.blurReach());
    try std.testing.expectEqual(@as(i32, 58), effect.padPixels(2));
}

test "a lens packs its bend, light, fill and flags and asks for no blur" {
    const lens: Glass = .{
        .source = .sharp,
        .edge = .clamp,
        .profile = .radial,
        .bend = 12,
        .band = 8,
        .bend_curve = 12,
        .magnify = 0.12,
        .dispersion = 0.12,
        .frost = 1.5,
        .fill = .{ 1, 0, 0.2, 1 },
        .bevel = 20,
        .light = 0.5,
        .studio = true,
        .glow = .{ 1, 2, 30, 3.55 },
        .press = .{ 3, 4, 36, 0.16 },
        .keep_alpha = true,
    };
    const box: [4]f32 = .{ 0, 0, 80, 40 };
    const got = packGlass(lens, box, box, .{ 1, 1 }, .{ 1, 1 }, 1, 2);
    const flags: u32 = (2 << 8) | (2 << 10) | (1 << 12) | (1 << 13) | (1 << 14);
    try std.testing.expectEqual(flags, got.meta[0]);
    try std.testing.expectEqual(@as(u32, 0xff3300ff), got.meta[3]);
    try std.testing.expectEqual([4]f32{ 8, 12, 0.541, 1 }, got.optics_a);
    try std.testing.expectEqual([4]f32{ 12, 0.12, 0.12, 1 }, got.optics_d);
    try std.testing.expectEqual([4]f32{ 20, 0.5, 0, 0 }, got.optics_e);
    try std.testing.expectEqual(lens.glow, got.glow);
    try std.testing.expectEqual(lens.press, got.press);
    for ([_]GlassSource{ .blur, .frost, .sharp, .none }, [_]f32{ 10, 10, 0, 0 }) |source, want| {
        const effect: Effect = .{ .glass = .{ .source = source } };
        try std.testing.expectEqual(want, effect.blurReach());
    }
}

test "the bend falls from the rim, the bevel rises to its top and magnify pulls to the centre" {
    const optics = struct {
        fn height(depth: f32, bevel: f32) f32 {
            const x = if (bevel > 0) @min(depth / bevel, 1) else 1;
            const s = 1 - std.math.pow(f32, x, 1.0 / 1.4);
            return @sqrt(@max(1 - (s * s), 0));
        }

        fn rim(g: Glass, depth: f32) f32 {
            const t = std.math.clamp(depth / g.band, 0, 1);
            const edge = 1 - (t * t * (3 - (2 * t)));
            return g.bend * std.math.pow(f32, edge, g.bend_curve);
        }

        fn radial(g: Glass, depth: f32) f32 {
            const left = std.math.clamp(1 - (depth / g.band), 0, 1);
            return g.bend * std.math.pow(f32, left, g.bend_curve);
        }

        fn magnified(g: Glass, at: f32, center: f32, depth: f32) f32 {
            return center + ((at - center) / (1 + (g.magnify * height(depth, g.bevel))));
        }
    };
    const near = std.testing.expectApproxEqAbs;
    const lens: Glass = .{ .bend = 12, .band = 8, .magnify = 0.12, .bevel = 20 };
    try near(@as(f32, 12), optics.rim(lens, 0), 0.001);
    try near(@as(f32, 9.1437), optics.rim(lens, 2), 0.001);
    try near(@as(f32, 3.9585), optics.rim(lens, 4), 0.001);
    try near(@as(f32, 0), optics.rim(lens, 8), 0.001);
    const card: Glass = .{ .bend = 16, .band = 70, .bend_curve = 12 };
    try near(@as(f32, 16), optics.radial(card, 0), 0.001);
    try near(@as(f32, 4.5189), optics.radial(card, 7), 0.001);
    try near(@as(f32, 0), optics.radial(card, 70), 0.001);
    try near(@as(f32, 0), optics.height(0, 20), 0.001);
    try near(@as(f32, 0.7778), optics.height(5, 20), 0.001);
    try near(@as(f32, 1), optics.height(20, 20), 0.001);
    try near(@as(f32, 1), optics.height(3, 0), 0.001);
    try near(@as(f32, 100), optics.magnified(lens, 100, 60, 0), 0.001);
    try near(@as(f32, 95.7143), optics.magnified(lens, 100, 60, 20), 0.001);
}

test "a clamped pane has no reach and an open lens reaches its side room" {
    const cases = [_]struct { GlassSource, GlassEdge, i32 }{
        .{ .blur, .open, 58 }, .{ .frost, .open, 58 }, .{ .sharp, .open, 32 },
        .{ .blur, .clamp, 0 }, .{ .frost, .clamp, 0 }, .{ .sharp, .clamp, 0 },
    };
    for (cases) |case| {
        const effect: Effect = .{ .glass = .{ .source = case[0], .edge = case[1] } };
        try std.testing.expectEqual(case[2], effect.padPixels(2));
        try std.testing.expect(effect.reads());
    }
    const sheet: Effect = .{ .glass = .{ .source = .none } };
    try std.testing.expect(!sheet.reads() and !sheet.softens());
}

test "a frost store is a quarter or an eighth of its pane and a lens copy keeps its limit" {
    const frost: Glass = .{ .source = .frost, .blur = 10.25 };
    const menu = frost.roomOf(.{ 464, 800 }, 2);
    try std.testing.expectEqual(@as(u32, 4), menu.down);
    try std.testing.expectEqual([2]u32{ 116, 200 }, menu.size);
    try std.testing.expectEqual(@as(u64, 2 * 128 * 256), menu.texels);
    const bar = frost.roomOf(.{ 3232, 152 }, 2);
    try std.testing.expectEqual(@as(u32, 8), bar.down);
    try std.testing.expectEqual([2]u32{ 404, 19 }, bar.size);
    try std.testing.expectEqual(@as(u32, 4), frost.roomOf(.{ 3232, 152 }, 1).down);
    try std.testing.expect(menu.fits(.{ 128, 208 }) and menu.fits(.{ 116, 256 }));
    try std.testing.expect(!menu.fits(.{ 112, 208 }) and !menu.fits(.{ 144, 208 }));
    const glass: Glass = .{ .source = .sharp };
    for ([_][2]u32{ .{ 512, 256 }, .{ 513, 100 }, .{ 280, 600 } }, [_]u32{ 1, 2, 4 }) |pane, down| {
        const copy = glass.roomOf(pane, 2);
        try std.testing.expectEqual(down, copy.down);
        try std.testing.expect(copy.size[0] <= lens_limit[0] and copy.size[1] <= lens_limit[1]);
    }
    try std.testing.expect(texelsOf(lens_limit, lens_levels) * 4 < store_limit / 4);
}

test "a flat pane shows the tint and the tone limits of its glass over any backdrop" {
    const bar: Glass = .{
        .source = .frost,
        .low = 0,
        .high = 0.69,
        .curve = 1,
        .tint = .{ 0.105, 0.2, 0.3, 0.6 },
    };
    const sheet = bar.flat();
    try std.testing.expectEqual(GlassSource.none, sheet.source);
    for ([_]f32{ 0, 0.5, 1 }) |backdrop| for (0..3) |i| {
        const want = ((1 - bar.tint[3]) * bar.high * backdrop) + (bar.tint[3] * bar.tint[i]);
        const got = (sheet.fill[i] * sheet.fill[3]) + ((1 - sheet.fill[3]) * backdrop);
        try std.testing.expectApproxEqAbs(want, got, 0.0001);
    };
    const rest: Glass = .{ .source = .sharp, .frost = 1, .fill = .{ 1, 0.5, 0.25, 0.18 } };
    for (rest.fill, rest.flat().fill) |want, got| {
        try std.testing.expectApproxEqAbs(want, got, 0.0001);
    }
}

test "the veil and the colour of a see-through pane replace the backdrop and keep its alpha" {
    const over = struct {
        fn mix(a: f32, b: f32, share: f32) f32 {
            return a + ((b - a) * share);
        }
    };
    const near = std.testing.expectApproxEqAbs;
    const color: f32 = 0.2;
    const fill = [2]f32{ 0.09, 0.18 };
    const tint: f32 = 0.6;
    for ([_]f32{ 0, 0.3, 1 }) |ground| for ([_]f32{ 0, 0.5, 1 }) |share| {
        for ([_]f32{ 0, 0.4, 1 }) |frost| {
            const below = 0.7 * ground;
            const replaced = over.mix(1, fill[1], frost) * share;
            const hidden = over.mix(tint, fill[1], frost) * share;
            const light = over.mix(color, fill[0], frost) * share;
            const rest = (replaced - hidden) / @max(1 - hidden, 0.0001);
            const seen = light + ((1 - rest) * (1 - hidden) * below);
            const alpha = hidden + ((1 - hidden) * ground);
            try near(light + ((1 - replaced) * below), seen, 0.0001);
            if (frost > 0) continue;
            const pane = ground + ((1 - ground) * tint);
            try near(over.mix(ground, pane, share), alpha, 0.0001);
        }
    };
}
