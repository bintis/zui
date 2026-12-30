// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");
const model = @import("../scene.zig");
const glass = @import("../glass.zig");
const pixel_limit = @import("../damage.zig").pixel_limit;
const pipes = @import("commands.zig");
const Scene = model.Scene;
pub const part_limit = 256 << 10;
pub const sheet_side = 4096;
pub const sheet_gap = 2;
pub const Fit = struct { box: [4]f32, need: [2]u32, down: u32 };
pub const Composition = struct { values: pipes.Filter, cut: zui.Region, whole: bool };

pub fn packs(nodes: []const model.Node, at: usize, need: [2]u32) bool {
    const bytes = @as(u64, need[0]) * need[1] * 4;
    if (nodes[at].blur <= 0 or nodes[at].hasBackdrop()) return false;
    if (bytes > part_limit or need[1] > sheet_side - sheet_gap - 1) return false;
    if (need[0] > sheet_side) return false;
    for (nodes[at + 1 ..]) |n| {
        if (n.parent == model.none or n.parent < at) break;
        if (n.layered() or n.hasBackdrop()) return false;
    }
    return true;
}

pub fn span(layer: anytype) [2]u32 {
    return .{ layer.image.width * layer.down, layer.image.height * layer.down };
}

pub fn limit(layer: anytype, texels: anytype) [2]f32 {
    const V = @Vector(2, f32);
    const box: V = .{ layer.box[2], layer.box[3] };
    const full: V = @floatFromInt(@as(@Vector(2, u32), layer.span()));
    const half: V = @floatFromInt(@Vector(2, u32){ texels.width, texels.height });
    const covered = @floor(box / (full / half));
    return @max(@as(V, @splat(0)), (covered - @as(V, @splat(0.5))) / half);
}

pub fn layerFit(c: anytype, s: *const Scene, at: u16) Fit {
    const nodes = s.now.nodes.items;
    const rect = c.edge(s.within(at, nodes[at].inner)).rect;
    const corners = c.deviceBox(rect);
    const free = nodes[at].inner != nodes[at].clip;
    const low: i32 = if (free) -pixel_limit else 0;
    const wide: i32 = if (free) pixel_limit else @intCast(c.target.width);
    const high: i32 = if (free) pixel_limit else @intCast(c.target.height);
    const left = std.math.clamp(corners[0], low, wide - 1);
    const top = std.math.clamp(corners[1], low, high - 1);
    const right = std.math.clamp(corners[2], left + 1, wide);
    const bottom = std.math.clamp(corners[3], top + 1, high);
    const down = glass.shrink(nodes[at].blur * c.size.scale);
    var start: f32 = @floatFromInt(top);
    var size = [2]u32{ @intCast(right - left), @intCast(bottom - top) };
    if (down > 1 and top == corners[1] and bottom == corners[3] and drifts(nodes, at)) {
        start = rect.y * c.size.scale;
        const long = @ceil(rect.h * c.size.scale - 1.0 / 256.0);
        size[1] = @intFromFloat(@max(1, long));
    }
    return .{
        .box = .{ @floatFromInt(left), start, @floatFromInt(size[0]), @floatFromInt(size[1]) },
        .need = .{ (size[0] + down - 1) / down, (size[1] + down - 1) / down },
        .down = down,
    };
}

pub fn mark(c: anytype, rects: []const zui.Rect) u16 {
    var used: u16 = 0;
    for (&c.scenes) |*s| {
        const nodes = s.now.nodes.items;
        for (nodes, 0..) |*n, at| {
            n.image = model.none;
            if (!n.layered() or bare(nodes, at)) continue;
            var up = n.parent;
            while (up != model.none and !nodes[up].layered()) up = nodes[up].parent;
            const inner = up != model.none and nodes[up].image != model.none;
            const box = c.edge(s.clipped(@intCast(at))).rect;
            if (!inner and !model.touches(box, rects)) continue;
            n.image = used;
            used += 1;
        }
    }
    return used;
}

pub fn compose(
    c: anytype,
    pass: anytype,
    area: zui.Region,
    layer: anytype,
    blur: f32,
    fade: ?[4]f32,
    tone: [2]f32,
    alpha: f32,
    k: zui.Clip,
) ?Composition {
    const lim = pass.viewport orelse [2]u32{ pass.target.width, pass.target.height };
    var box: [4]i32 = undefined;
    var spot: [4]f32 = undefined;
    const share = @as(f32, @floatFromInt(lim[0])) / pass.view[0];
    const sight = model.widen(k.rect, blur + 1 / c.size.scale).ends();
    for (lim, layer.span(), pass.origin, 0..) |end, long, start, i| {
        const lo = (layer.box[i] - start) * share;
        const hi = (layer.box[i] + layer.box[i + 2] - start) * share;
        spot[i] = lo;
        spot[i + 2] = 1 / (@as(f32, @floatFromInt(long)) * share);
        const near = @max(lo, (sight[i] * c.size.scale - start) * share);
        const last = @min(hi, (sight[i + 2] * c.size.scale - start) * share);
        box[i] = @max(0, @as(i32, @intFromFloat(@floor(near))));
        box[i + 2] = @min(@as(i32, @intFromFloat(@ceil(last))), @as(i32, @intCast(end)));
    }
    const cut = zui.Region.edges(box).overlap(area);
    if (cut.area() == 0) return null;
    const r = k.rect;
    const scale = c.size.scale;
    var at = [2]f32{ layer.box[0], layer.box[1] };
    var size = [2]f32{ @floatFromInt(layer.span()[0]), @floatFromInt(layer.span()[1]) };
    const cell_backed = @hasField(@TypeOf(layer), "cell");
    const whole = (cell_backed and layer.cell != null) or at[1] == @floor(at[1]);
    var part: [4]f32 = .{ 0, 0, 1, 1 };
    if (cell_backed) if (layer.cell) |cell| {
        const row: f32 = @floatFromInt(cell.sheet.top(cell.at) * layer.down);
        const high: f32 = @floatFromInt(cell.sheet.tall.height * layer.down);
        part = .{ 0, row / high, 1, size[1] / high };
        at[1] -= row;
        size[1] = high;
    };
    const unit = scale * share;
    const left, const top = .{ layer.box[0] * share, layer.box[1] * share };
    const widths: @Vector(4, f32) = fade orelse [4]f32{ 0, 0, 0, 0 };
    const spread = blur * scale / 12 / size[1];
    const most = if (blur > 0) layer.limit(layer.soft) else [2]f32{ 0, 0 };
    const values: pipes.Filter = .{
        .destination = .{
            2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
            2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
            2 * size[0] / pass.view[0],
            2 * size[1] / pass.view[1],
        },
        .edge_width = widths * @as(@Vector(4, f32), @splat(unit)),
        .edge_box = .{ r.x * unit - left, r.y * unit - top, r.w * unit, r.h * unit },
        .spot = spot,
        .source = part,
        .filter_value = .{ tone[0], tone[1], alpha, k.radius * unit },
        .blur = if (blur > 0) .{ 0, spread, most[0], most[1] } else @splat(0),
    };
    return .{ .cut = cut, .values = values, .whole = whole };
}

fn bare(nodes: []const model.Node, at: usize) bool {
    if (nodes[at].item_end > nodes[at].item_first) return false;
    for (nodes[at + 1 ..]) |n| {
        if (n.parent == model.none or n.parent < at) break;
        if (n.hasBackdrop()) return false;
    }
    return true;
}

fn drifts(nodes: []const model.Node, at: usize) bool {
    for (nodes[at..], at..) |*n, index| {
        if (index > at and (n.parent == model.none or n.parent < at)) break;
        if (n.hasBackdrop() or (n.layered() and n.blur <= 0)) return false;
    }
    return true;
}

pub fn layered(scenes: []const Scene) usize {
    var count: usize = 0;
    for (scenes) |*s| {
        for (s.now.nodes.items) |n| count += @intFromBool(n.layered());
    }
    return count;
}
