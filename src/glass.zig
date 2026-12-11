// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const model = @import("scene.zig");
const canvas = @import("canvas.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const Canvas = canvas.Canvas;

pub const max_panes: usize = 8;
pub const store_limit: u64 = 4 << 20;
pub const lens_limit = [2]u32{ 512, 256 };
pub const lens_levels = 3;
const lens_room: f32 = 16;
const large_pane = 400_000;
const block_side = 128;
const store_step = 16;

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

const Want = struct {
    scene: usize,
    node: u16,
    room: Room,
    lens: bool,
    flat: bool = false,
    slot: usize = 0,
};

const Found = struct { layer: *canvas.Layer, down: u32 };

pub const Stores = struct {
    wants: std.ArrayList(Want) = .empty,
    frosts: std.ArrayList(canvas.Layer) = .empty,
    lens: canvas.Layer = .{},
    grain: u64 = 4,
    planned: bool = false,
    buffer: targets.Buffer = .{},
    used: u32 = 0,
    cap: u32 = 0,

    pub fn held(g: *const Stores) u64 {
        var sum = g.lens.image.footprint;
        for (g.frosts.items) |layer| sum += layer.image.footprint + layer.soft.footprint;
        return sum;
    }
};

pub fn composite(
    c: *Canvas,
    pass: canvas.Pass,
    layer: *canvas.Layer,
    eff: Effect,
    alpha: f32,
    k: zui.Clip,
    quad: [2][2]f32,
) !void {
    const t = c.target;
    const d = &t.device.d;
    const p = c.pipelines;
    const scale = c.size.scale;
    const at, const size = quad;
    const layer_box = [4]f32{ at[0] / scale, at[1] / scale, size[0] / scale, size[1] / scale };
    const edge_box = [4]f32{ k.rect.x, k.rect.y, k.rect.w, k.rect.h };
    const softened = eff.softens() and layer.soft.view != null;
    const texels = if (softened) layer.soft else layer.image;
    const views = [2]vk.VkImageView{ layer.image.view, texels.view };
    const sharp_lim = layer.limit(layer.image);
    const blur_lim = layer.limit(texels);
    var params: GpuParams = switch (eff) {
        .glass => |g| packGlass(
            g,
            layer_box,
            edge_box,
            sharp_lim,
            blur_lim,
            alpha,
            scale,
        ),
        .progressive_blur => |pb| packProgressive(
            pb,
            layer_box,
            edge_box,
            sharp_lim,
            blur_lim,
            alpha,
            scale,
        ),
        .theme_wave => |tw| packWave(
            tw,
            layer_box,
            edge_box,
            sharp_lim,
            blur_lim,
            alpha,
            scale,
        ),
    };
    params.optics_e[3] = @log2(@as(f32, @floatFromInt(layer.down)));
    if (c.glass.used >= c.glass.cap) try growRecords(c);
    const index = (@as(u32, @intCast(t.slot)) * c.glass.cap) + c.glass.used;
    c.glass.used += 1;
    const records: [*]GpuParams = @ptrCast(@alignCast(c.glass.buffer.bytes));
    records[index] = params;
    const bound = &layer.bound;
    const same = bound.buffer == c.glass.buffer.handle and std.meta.eql(bound.views, views);
    if (bound.set == null or !same) {
        try t.hold(1);
        const set = try p.glassSet(views[0], views[1], c.glass.buffer.handle);
        if (bound.set != null) t.retire(.{ .set = bound.set });
        bound.* = .{ .set = set, .views = views, .buffer = c.glass.buffer.handle };
    }
    const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
    const gl_layout = p.glass_layout;
    d.vkCmdBindDescriptorSets(pass.buffer, graphics, gl_layout, 0, 1, &bound.set, 0, null);
    const keeps = eff == .glass and eff.glass.keep_alpha and eff.reads();
    for ([2]bool{ true, false }) |veil| {
        if (veil and !keeps) continue;
        const push: Push = .{
            .destination = .{
                2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
                2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
                2 * size[0] / pass.view[0],
                2 * size[1] / pass.view[1],
            },
            .param_index = index,
            .veil = @intFromBool(veil),
        };
        const length = @sizeOf(Push);
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.glass(keeps and !veil));
        d.vkCmdPushConstants(pass.buffer, gl_layout, pipes.stages, 0, length, &push);
        d.vkCmdDraw(pass.buffer, 4, 1, 0, 0);
    }
}

fn growRecords(c: *Canvas) !void {
    const t = c.target;
    const cap = @max(16, c.glass.cap * 2);
    const size = t.slots.len * @as(usize, cap) * @sizeOf(GpuParams);
    try t.hold(1);
    const usage = vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    const larger = try targets.Buffer.create(t.device, size, usage, false);
    if (c.glass.buffer.handle != null) t.retire(.{ .buffer = c.glass.buffer });
    c.glass.buffer = larger;
    c.glass.cap = cap;
    for (c.glass.frosts.items) |*layer| layer.bound.buffer = null;
    for ([2]*canvas.Layer{ &c.backdrop, &c.glass.lens }) |layer| layer.bound.buffer = null;
}

pub fn freeStores(c: *Canvas) void {
    for (c.glass.frosts.items) |layer| c.drop(layer);
    c.glass.frosts.clearRetainingCapacity();
    for ([2]*canvas.Layer{ &c.backdrop, &c.glass.lens }) |layer| {
        c.drop(layer.*);
        layer.* = .{};
    }
    if (c.glass.buffer.handle != null) c.target.retire(.{ .buffer = c.glass.buffer });
    c.glass.buffer = .{};
    c.glass.cap = 0;
}

pub fn restStores(c: *Canvas) void {
    if (c.glass.buffer.handle == null or !c.target.trim(targets.staging_keep)) return;
    for (&c.scenes) |*s| {
        if (s.now.effects.items.len > 0) return planStores(c) catch {};
    }
    freeStores(c);
}

pub fn planStores(c: *Canvas) !void {
    const t = c.target;
    c.glass.planned = true;
    c.glass.wants.clearRetainingCapacity();
    const window = [2]f32{ @floatFromInt(t.width), @floatFromInt(t.height) };
    var sum: u64 = 0;
    var lensed = false;
    for (&c.scenes, 0..) |*s, index| {
        if (s.now.effects.items.len == 0) continue;
        for (s.now.nodes.items, 0..) |*n, at| {
            if (n.effect == model.none) continue;
            const e = &s.now.effects.items[n.effect];
            if (e.* != .glass or !e.reads()) continue;
            const corners = c.deviceBox(c.edge(s.clipped(@intCast(at))).rect);
            const b = within(c, @splat(0), window, corners, e.padPixels(c.size.scale));
            if (b[2] <= b[0] or b[3] <= b[1]) continue;
            const size = [2]u32{ @intCast(b[2] - b[0]), @intCast(b[3] - b[1]) };
            const want: Want = .{
                .scene = index,
                .node = @intCast(at),
                .lens = e.glass.source == .sharp,
                .room = e.glass.roomOf(size, c.size.scale),
            };
            try c.glass.wants.append(c.gpa, want);
            sum += want.room.texels;
            lensed = lensed or want.lens;
        }
    }
    if (lensed) sum += texelsOf(lens_limit, lens_levels);
    while (c.glass.buffer.footprint + (sum * c.glass.grain) > store_limit) {
        var most: ?*Want = null;
        for (c.glass.wants.items) |*w| {
            if (w.flat or w.lens) continue;
            if (most == null or w.room.texels > most.?.room.texels) most = w;
        }
        const largest = most orelse break;
        largest.flat = true;
        sum -= largest.room.texels;
    }
    var kept: usize = 0;
    for (c.glass.wants.items) |*w| {
        if (w.flat or w.lens) continue;
        const found = for (c.glass.frosts.items[kept..], kept..) |*layer, i| {
            if (w.room.fits(.{ layer.image.width, layer.image.height })) break i;
        } else c.glass.frosts.items.len;
        if (found == c.glass.frosts.items.len) try c.glass.frosts.append(c.gpa, .{});
        std.mem.swap(canvas.Layer, &c.glass.frosts.items[kept], &c.glass.frosts.items[found]);
        w.slot = kept;
        kept += 1;
    }
    while (c.glass.frosts.items.len > kept) {
        if (t.recording) try t.hold(canvas.glass_parts);
        c.drop(c.glass.frosts.pop().?);
    }
    if (lensed or c.glass.lens.image.handle == null) return;
    if (t.recording) try t.hold(canvas.glass_parts);
    c.drop(c.glass.lens);
    c.glass.lens = .{};
}

fn within(c: *const Canvas, from: [2]f32, view: [2]f32, b: [4]i32, pad: i32) [4]i32 {
    const limits = [2]u32{ c.target.width, c.target.height };
    var out: [4]i32 = undefined;
    for (from, view, limits, 0..) |start, long, limit, i| {
        const low: i32 = @intFromFloat(start);
        const far = low + @as(i32, @intFromFloat(long));
        const high = @max(low, @min(far, @as(i32, @intCast(limit))));
        out[i] = std.math.clamp(b[i] - pad, low, high);
        out[i + 2] = std.math.clamp(b[i + 2] + pad, out[i], high);
    }
    return out;
}

fn findStore(c: *Canvas, index: usize, at: u16) !?Found {
    if (!c.glass.planned) try planStores(c);
    while (true) {
        const w = for (c.glass.wants.items) |item| {
            if (item.scene == index and item.node == at) break item;
        } else return null;
        if (w.flat) return null;
        const layer = if (w.lens) &c.glass.lens else &c.glass.frosts.items[w.slot];
        const have = [2]u32{ layer.image.width, layer.image.height };
        const need = w.room.size;
        if (have[0] >= need[0] and have[1] >= need[1]) {
            return .{ .layer = layer, .down = w.room.down };
        }
        const shape: targets.Shape = .{
            .width = @max(have[0], std.mem.alignForward(u32, need[0], store_step)),
            .height = @max(have[1], std.mem.alignForward(u32, need[1], store_step)),
            .levels = if (w.lens) lens_levels else 1,
        };
        try c.stock(layer, shape);
        const texels = texelsOf(.{ shape.width, shape.height }, shape.levels);
        const grain = (layer.image.footprint + texels - 1) / texels;
        if (grain <= c.glass.grain) continue;
        c.glass.grain = grain;
        try planStores(c);
    }
}

fn takeBackdrop(
    c: *Canvas,
    pass: canvas.Pass,
    layer: *canvas.Layer,
    down: u32,
    e: *const Effect,
    b: [4]i32,
) !void {
    const t = c.target;
    const step: i32 = @intCast(down);
    const wide = @divTrunc(b[2] - b[0] + step - 1, step);
    const high = @divTrunc(b[3] - b[1] + step - 1, step);
    layer.down = down;
    layer.box = .{ b[0], b[1], wide * step, high * step };
    t.drawn();
    try t.move(pass.target, targets.source_layout);
    const image = &layer.image;
    try t.move(image, targets.write_layout);
    const from = texelBox(pass, b);
    const blit = vk.VkImageBlit{
        .srcSubresource = targets.sublayers(0, 0, 1),
        .srcOffsets = .{
            .{ .x = from[0], .y = from[1], .z = 0 }, .{ .x = from[2], .y = from[3], .z = 1 },
        },
        .dstSubresource = targets.sublayers(0, 0, 1),
        .dstOffsets = .{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = wide, .y = high, .z = 1 } },
    };
    const ends = [2]vk.VkImage{ pass.target.handle, image.handle };
    const given = targets.source_layout;
    const taken = targets.write_layout;
    const linear = vk.VK_FILTER_LINEAR;
    const d = &t.device.d;
    d.vkCmdBlitImage(pass.buffer, ends[0], given, ends[1], taken, 1, &blit, linear);
    if (e.glass.source == .sharp) try c.mips(image, .{
        .texture = 0,
        .layer = 0,
        .width = std.mem.alignForward(u32, @intCast(wide), 4),
        .height = std.mem.alignForward(u32, @intCast(high), 4),
    });
    try t.move(image, targets.read_layout);
    const frosted = e.glass.source == .frost;
    const share: f32 = if (frosted) 2 else 1;
    const reach = e.blurReach() * c.size.scale * share;
    if (reach > 0) try c.soften(layer, reach);
    if (reach > 0 and frosted) {
        const long: f32 = @floatFromInt(layer.span()[1]);
        const most = layer.limit(layer.soft);
        try c.smear(layer.soft_set, image, .{ 0, reach / 12 / long }, most);
    }
    _ = try t.draw(pass.target, null, pass.area);
}

pub fn drawPane(c: *Canvas, pass: canvas.Pass, s: *const model.Scene, at: u16) !bool {
    const n = s.now.nodes.items[at];
    if (n.effect == model.none) return false;
    var e = s.now.effects.items[n.effect];
    if (e != .glass) return false;
    const t = c.target;
    const clip = c.edge(s.clipped(at));
    const corners = c.deviceBox(clip.rect);
    const visible = within(c, pass.origin, pass.view, corners, 0);
    if (visible[2] <= visible[0] or visible[3] <= visible[1]) return true;
    var layer = &c.backdrop;
    var b = visible;
    if (e.reads()) {
        if (try findStore(c, pass.scene, at)) |found| {
            layer = found.layer;
            b = within(c, pass.origin, pass.view, corners, e.padPixels(c.size.scale));
            try takeBackdrop(c, pass, layer, found.down, &e, b);
        } else e.glass = e.glass.flat();
    }
    var size = [2]f32{ @floatFromInt(b[2] - b[0]), @floatFromInt(b[3] - b[1]) };
    if (e.reads()) {
        for (&size, layer.span(), layer.box[2..4]) |*long, full, used| {
            const whole = long.* * @as(f32, @floatFromInt(full));
            long.* = whole / @as(f32, @floatFromInt(used));
        }
    } else if (layer.image.layout != targets.read_layout) {
        t.drawn();
        const least: targets.Shape = .{ .width = store_step, .height = store_step };
        if (layer.image.handle == null) try c.stock(layer, least);
        try t.move(&layer.image, targets.read_layout);
        _ = try t.draw(pass.target, null, pass.area);
    }
    const corner = [2]f32{ @floatFromInt(b[0]), @floatFromInt(b[1]) };
    const cut = scissorOf(pass, visible);
    t.device.d.vkCmdSetScissor(pass.buffer, 0, 1, &cut);
    try composite(c, pass, layer, e, n.alpha * n.shade, clip, .{ corner, size });
    t.device.d.vkCmdSetScissor(pass.buffer, 0, 1, &pass.area);
    return true;
}

fn texelBox(pass: canvas.Pass, b: [4]i32) [4]i32 {
    const most = [2]u32{ pass.target.width, pass.target.height };
    var out: [4]i32 = undefined;
    for (most, pass.view, pass.origin, 0..) |limit, long, start, i| {
        const share = @as(f32, @floatFromInt(limit)) / long;
        const low = (@as(f32, @floatFromInt(b[i])) - start) * share;
        const high = (@as(f32, @floatFromInt(b[i + 2])) - start) * share;
        out[i] = @intFromFloat(@floor(low));
        out[i + 2] = @min(@as(i32, @intFromFloat(@ceil(high))), @as(i32, @intCast(limit)));
    }
    return out;
}

fn scissorOf(pass: canvas.Pass, b: [4]i32) vk.VkRect2D {
    const r = texelBox(pass, b);
    const o = pass.area.offset;
    const e = pass.area.extent;
    const low = [2]i32{ @max(r[0], o.x), @max(r[1], o.y) };
    const right = @min(r[2], o.x + @as(i32, @intCast(e.width)));
    const bottom = @min(r[3], o.y + @as(i32, @intCast(e.height)));
    return .{
        .offset = .{ .x = low[0], .y = low[1] },
        .extent = .{
            .width = @intCast(@max(0, right - low[0])),
            .height = @intCast(@max(0, bottom - low[1])),
        },
    };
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
