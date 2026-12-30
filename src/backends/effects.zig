// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");
const model = @import("../scene.zig");
const glass = @import("../glass.zig");
const store_limit = glass.store_limit;
const lens_limit = glass.lens_limit;
const lens_levels = glass.lens_levels;
const texelsOf = glass.texelsOf;
const Room = glass.Room;
const Effect = glass.Effect;
const GpuParams = glass.GpuParams;
const Push = glass.Push;
const packGlass = glass.packGlass;
const packProgressive = glass.packProgressive;
const packWave = glass.packWave;

pub const Want = struct {
    scene: usize,
    node: u16,
    room: Room,
    lens: bool,
    flat: bool = false,
    slot: usize = 0,
};

pub fn requirements(
    c: anytype,
    wants: *std.ArrayList(Want),
    overhead: u64,
    grain: u64,
) !bool {
    const t = c.target;
    wants.clearRetainingCapacity();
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
            try wants.append(c.gpa, want);
            sum += want.room.texels;
            lensed = lensed or want.lens;
        }
    }
    if (lensed) sum += texelsOf(lens_limit, lens_levels);
    while (overhead + (sum * grain) > store_limit) {
        var most: ?*Want = null;
        for (wants.items) |*w| {
            if (w.flat or w.lens) continue;
            if (most == null or w.room.texels > most.?.room.texels) most = w;
        }
        const largest = most orelse break;
        largest.flat = true;
        sum -= largest.room.texels;
    }
    return lensed;
}

pub fn paramsFor(
    scale: f32,
    layer: anytype,
    texels: anytype,
    eff: Effect,
    alpha: f32,
    k: zui.Clip,
    quad: [2][2]f32,
) GpuParams {
    const at, const size = quad;
    const layer_box = [4]f32{ at[0] / scale, at[1] / scale, size[0] / scale, size[1] / scale };
    const edge_box = [4]f32{ k.rect.x, k.rect.y, k.rect.w, k.rect.h };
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
    return params;
}

pub fn pushFor(pass: anytype, quad: [2][2]f32, index: u32, veil: bool) Push {
    const at, const size = quad;
    return .{
        .destination = .{
            2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
            2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
            2 * size[0] / pass.view[0],
            2 * size[1] / pass.view[1],
        },
        .param_index = index,
        .veil = @intFromBool(veil),
    };
}

pub fn cacheKey(
    c: anytype,
    pass: anytype,
    area: zui.Region,
    at: u16,
    clip: zui.Clip,
    b: [4]i32,
    down: u32,
) u64 {
    const t = c.target;
    const screen = zui.Region.edges(b);
    const complete = area.overlap(screen).area() == screen.area();
    const visible_here = pass.target == &t.canvas and complete;
    if (!visible_here) return 0;
    return dependency(c, pass.scene, at, clip, b, down);
}

pub fn dependency(
    c: anytype,
    scene: usize,
    at: u16,
    clip: zui.Clip,
    b: [4]i32,
    down: u32,
) u64 {
    const t = c.target;
    return if (t.session.options.glass) @import("../backdrop.zig").key(&c.scenes, .{
        .size = c.size,
        .clear = t.session.clear,
        .generation = t.session.generation,
        .scene = scene,
        .node = at,
        .edge = clip,
        .bounds = b,
        .down = down,
    }) else 0;
}

pub fn within(c: anytype, from: [2]f32, view: [2]f32, b: [4]i32, pad: i32) [4]i32 {
    const screen: zui.Region = .{ .w = @intCast(c.target.width), .h = @intCast(c.target.height) };
    const window = zui.Region{
        .x = @intFromFloat(from[0]),
        .y = @intFromFloat(from[1]),
        .w = @intFromFloat(view[0]),
        .h = @intFromFloat(view[1]),
    };
    const padded = zui.Region.edges(.{ b[0] - pad, b[1] - pad, b[2] + pad, b[3] + pad });
    return padded.overlap(window.overlap(screen)).ends();
}

pub fn texelBox(pass: anytype, b: [4]i32) [4]i32 {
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
