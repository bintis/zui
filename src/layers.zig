// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const vk = @import("vulkan");
const records = @import("records.zig");
const features = @import("features.zig");
const glass = @import("glass.zig");
const sheets = @import("sheets.zig");
const gpu = @import("gpu/device.zig");
const memory = @import("gpu/memory.zig");
const layouts = @import("gpu/layout.zig");
const pipes = @import("gpu/pipelines.zig");
const pixel_limit = @import("gpu/damage.zig").pixel_limit;
const Image = memory.Image;
const read_layout = layouts.read_layout;
const world = features.active.world;

pub const none = records.none;
pub const layer_parts = 4;
pub const glass_parts = layer_parts + 1;
pub const layer_usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_SAMPLED_BIT |
    vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;

const whole_side = 1024;
pub const part_limit = 256 << 10;
pub const sheet_side = 4096;
pub const sheet_gap = 2;
pub const Fit = struct { box: [4]f32, need: [2]u32, down: u32 };
pub const Stage = enum { paint, painted, blur, ready };
pub const Composition = struct { values: pipes.Filter, cut: zui.Region, whole: bool };

const Bound = struct {
    set: vk.VkDescriptorSet = null,
    views: [2]vk.VkImageView = .{ null, null },
    buffer: vk.VkBuffer = null,
};

pub const Layer = struct {
    image: Image = .{},
    set: vk.VkDescriptorSet = null,
    box: [4]f32 = @splat(0),
    soft: Image = .{},
    soft_set: vk.VkDescriptorSet = null,
    key: u64 = 0,
    want: u64 = 0,
    down: u32 = 1,
    taken: bool = false,
    cell: ?sheets.Cell = null,
    bound: Bound = .{},
    tag: zui.Tag = 0,
    source: if (world) [4]f32 else void = if (world) .{ 0, 0, 1, 1 } else {},

    pub fn held(layer: Layer) u64 {
        return layer.image.footprint + layer.soft.footprint;
    }

    pub fn smaller(layer: Layer, need: [2]u32) ?memory.Shape {
        const texels = @as(u64, layer.image.width) * layer.image.height;
        if (layer.cell != null or texels <= 2 * @as(u64, need[0]) * need[1]) return null;
        return .{
            .width = @min(layer.image.width, need[0] + need[0] / 8),
            .height = @min(layer.image.height, need[1] + need[1] / 8),
        };
    }

    pub const span = spanOf;
    pub const limit = limitOf;
};

pub const Pass = struct {
    buffer: vk.VkCommandBuffer,
    scene: usize,
    view: [2]f32,
    origin: [2]f32,
    target: *Image,
    area: vk.VkRect2D,
    viewport: ?[2]u32 = null,
};

pub fn packs(nodes: anytype, at: usize, need: [2]u32) bool {
    const bytes = @as(u64, need[0]) * need[1] * 4;
    if (nodes[at].blur <= 0 or nodes[at].hasBackdrop()) return false;
    if (bytes > part_limit or need[1] > sheet_side - sheet_gap - 1) return false;
    if (need[0] > sheet_side) return false;
    for (nodes[at + 1 ..]) |n| {
        if (n.parent == none or n.parent < at) break;
        if (n.layered() or n.hasBackdrop()) return false;
    }
    return true;
}

pub fn spanOf(layer: anytype) [2]u32 {
    return .{ layer.image.width * layer.down, layer.image.height * layer.down };
}

pub fn limitOf(layer: anytype, texels: anytype) [2]f32 {
    const V = @Vector(2, f32);
    const box: V = .{ layer.box[2], layer.box[3] };
    const full: V = @floatFromInt(@as(@Vector(2, u32), layer.span()));
    const half: V = @floatFromInt(@Vector(2, u32){ texels.width, texels.height });
    const covered = @floor(box / (full / half));
    return @max(@as(V, @splat(0)), (covered - @as(V, @splat(0.5))) / half);
}

pub fn edge(c: anytype, k: ?zui.Clip) zui.Clip {
    const s = c.size.scale;
    const w: f32 = @floatFromInt(c.target.width);
    const h: f32 = @floatFromInt(c.target.height);
    return k orelse .{ .rect = .{ .w = w / s, .h = h / s } };
}

pub fn logical(c: anytype, sides: @Vector(4, f32)) zui.Rect {
    const at = sides / @as(@Vector(4, f32), @splat(c.size.scale));
    return .{ .x = at[0], .y = at[1], .w = at[2], .h = at[3] };
}

pub fn layerFit(c: anytype, s: anytype, at: u16) Fit {
    const nodes = s.now.nodes.items;
    const rect = edge(c, s.within(at, nodes[at].inner)).rect;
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
            n.image = none;
            if (!n.layered() or bare(nodes, at)) continue;
            var up = n.parent;
            while (up != none and !nodes[up].layered()) up = nodes[up].parent;
            const inner = up != none and nodes[up].image != none;
            const box = edge(c, s.clipped(@intCast(at))).rect;
            if (!inner and !records.touches(box, rects)) continue;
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
    const sight = records.widen(k.rect, blur + 1 / c.size.scale).ends();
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
    var part: [4]f32 = if (comptime world) layer.source else .{ 0, 0, 1, 1 };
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

fn bare(nodes: anytype, at: usize) bool {
    if (nodes[at].item_end > nodes[at].item_first) return false;
    for (nodes[at + 1 ..]) |n| {
        if (n.parent == none or n.parent < at) break;
        if (n.hasBackdrop()) return false;
    }
    return true;
}

fn drifts(nodes: anytype, at: usize) bool {
    for (nodes[at..], at..) |*n, index| {
        if (index > at and (n.parent == none or n.parent < at)) break;
        if (n.hasBackdrop() or (n.layered() and n.blur <= 0)) return false;
    }
    return true;
}

pub fn layered(scenes: anytype) usize {
    var count: usize = 0;
    for (scenes) |*s| {
        for (s.now.nodes.items) |n| count += @intFromBool(n.layered());
    }
    return count;
}

pub fn inside(s: anytype, n: anytype) std.mem.Allocator.Error!u16 {
    const nodes = s.now.nodes.items;
    if (n.blur <= 0 or n.frame == nodes.len) return n.clip;
    const box = n.box() orelse return n.clip;
    if (@max(box.w, box.h) * s.scale > whole_side) return n.clip;
    const clips = s.now.clips.items;
    var clip = n.clip;
    while (clip != none and clips[clip].transform == n.frame) clip = clips[clip].parent;
    if (clip == none) return n.clip;
    while (clip != none) : (clip = clips[clip].parent) {
        if (clips[clip].radius > 0) return n.clip;
    }
    var up = n.parent;
    while (up != none) : (up = nodes[up].parent) {
        if (nodes[up].exit != null) return n.clip;
    }
    return cloned(s, n.clip, n.frame);
}

fn cloned(s: anytype, at: u16, frame: u16) std.mem.Allocator.Error!u16 {
    const clips = &s.now.clips;
    if (at == none or clips.items[at].transform != frame) return none;
    const parent = try cloned(s, clips.items[at].parent, frame);
    try clips.ensureUnusedCapacity(s.gpa, 1);
    const own = clips.addOneAssumeCapacity();
    own.* = clips.items[at];
    own.parent = parent;
    return @intCast(clips.items.len - 1);
}

pub fn advance(c: anytype, level: u8, stage: Stage, shown: *zui.Frame) !void {
    const t = c.target;
    for (&c.scenes, 0..) |*s, index| for (s.now.nodes.items, 0..) |*n, at| {
        if (n.image == none or n.depth != level) continue;
        const layer = &c.layers.items[n.image];
        if (layer.key != 0 or layer.cell != null) continue;
        switch (stage) {
            .paint => try paint(c, s, index, @intCast(at), null, shown),
            .painted => try t.move(&layer.image, read_layout),
            .blur => if (n.blur > 0) {
                const wide: f32 = @floatFromInt(layer.span()[0]);
                const step = n.blur * c.size.scale / 12 / wide;
                const most = layer.limit(layer.image);
                try c.smear(layer.set, &layer.soft, .{ step, 0 }, most);
            },
            .ready => {
                if (n.blur > 0) {
                    const high: f32 = @floatFromInt(layer.span()[1]);
                    const step = n.blur * c.size.scale / 12 / high;
                    const most = layer.limit(layer.soft);
                    try c.smear(layer.soft_set, &layer.image, .{ 0, step }, most);
                }
                layer.key = layer.want;
            },
        }
    };
}

pub fn paint(
    c: anytype,
    s: anytype,
    index: usize,
    at: u16,
    row: ?u32,
    shown: *zui.Frame,
) !void {
    const t = c.target;
    const layer = &c.layers.items[s.now.nodes.items[at].image];
    const room = c.layerFit(s, at);
    const area = logical(c, room.box);
    const full = vk.VkRect2D{
        .offset = .{ .x = 0, .y = 0 },
        .extent = .{ .width = layer.image.width, .height = layer.image.height },
    };
    const alone = row == null;
    const top = row orelse 0;
    const clear: [4]f32 = @splat(0);
    const buffer = try if (alone) t.draw(&layer.image, clear, full) else t.commands();
    const tight = for (s.now.nodes.items[@as(usize, at) + 1 ..]) |child| {
        if (child.parent == none or child.parent < at) break true;
        if (child.hasBackdrop()) break false;
    } else true;
    const view_px = if (tight) room.need else [2]u32{ layer.image.width, layer.image.height };
    const cut = vk.VkRect2D{
        .offset = .{ .x = 0, .y = @intCast(top) },
        .extent = .{ .width = room.need[0], .height = room.need[1] },
    };
    if (tight) {
        const vp = vk.VkViewport{
            .x = 0,
            .y = @floatFromInt(top),
            .width = @floatFromInt(room.need[0]),
            .height = @floatFromInt(room.need[1]),
            .minDepth = 0,
            .maxDepth = 1,
        };
        t.device.d.vkCmdSetViewport(buffer, 0, 1, &vp);
    }
    t.device.d.vkCmdSetScissor(buffer, 0, 1, &cut);
    const span = [2]u32{ view_px[0] * room.down, view_px[1] * room.down };
    const pass: Pass = .{
        .buffer = buffer,
        .scene = index,
        .view = .{ @floatFromInt(span[0]), @floatFromInt(span[1]) },
        .origin = .{ room.box[0], room.box[1] },
        .target = &layer.image,
        .area = cut,
        .viewport = view_px,
    };
    try c.run(pass, s, area, at, shown);
    if (alone) t.drawn();
}

pub fn soften(c: anytype, layer: *Layer, reach: f32) !void {
    const t = c.target;
    const down = @max(1, glass.shrink(reach) / layer.down);
    const width = @max(1, layer.image.width / down);
    const height = @max(1, layer.image.height / down);
    if (layer.soft.width != width or layer.soft.height != height) {
        try t.hold(2);
        const shape: memory.Shape = .{ .width = width, .height = height };
        var image = try Image.create(t.device, shape, gpu.color_format, layer_usage);
        errdefer image.destroy(t.device);
        const set = try c.pipelines.textureSet(image.view);
        if (layer.soft.handle != null) t.retire(.{ .image = layer.soft });
        if (layer.soft_set != null) t.retire(.{ .set = layer.soft_set });
        layer.soft = image;
        layer.soft_set = set;
    }
    const wide: f32 = @floatFromInt(layer.span()[0]);
    const most = layer.limit(layer.image);
    try c.smear(layer.set, &layer.soft, .{ reach / 12 / wide, 0 }, most);
}

pub fn stock(c: anytype, layer: *Layer, shape: memory.Shape) !void {
    const t = c.target;
    try t.hold(glass_parts);
    const drawn: vk.VkImageUsageFlags = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    const copied: vk.VkImageUsageFlags = vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    const read: vk.VkImageUsageFlags =
        vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    const usage = read | (if (shape.levels > 1) copied else drawn);
    var image = try Image.create(t.device, shape, gpu.color_format, usage);
    errdefer image.destroy(t.device);
    const set = try c.pipelines.textureSet(image.view);
    c.drop(layer.*);
    layer.* = .{ .image = image, .set = set };
}

pub fn largest(c: anytype) [5]Layer {
    var top: [5]Layer = @splat(.{});
    for (c.layers.items) |layer| {
        var next = layer;
        for (&top) |*place| {
            if (next.held() > place.held()) std.mem.swap(Layer, place, &next);
        }
    }
    return top;
}
