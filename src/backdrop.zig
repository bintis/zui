// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const canvas = @import("canvas.zig");
const glass = @import("glass.zig");
const model = @import("scene.zig");
const sheets = @import("sheets.zig");
const shapes = @import("layers.zig");
const tex = @import("textures.zig");
const uploads = @import("uploads.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const Canvas = canvas.Canvas;
const Image = targets.Image;
const Layer = canvas.Layer;

const pane_limit = 8;
const gap = 2;
const side_step = 256;

const Pane = struct {
    scene: usize,
    node: u16,
    box: zui.Region,
    layer: Layer,
    row: u32,
    column: u32,
    prior: [tex.canvas_scenes + 1]usize,

    fn reach(pane: *const Pane, c: *const Canvas) f32 {
        const n = c.scenes[pane.scene].now.nodes.items[pane.node];
        return n.backdrop_blur * c.size.scale;
    }
};

pub const Panes = struct {
    copy: Layer = .{},
    soft: Layer = .{},
    list: [pane_limit]Pane = undefined,
    count: usize = 0,

    pub fn held(p: *const Panes) u64 {
        return p.copy.held() + p.soft.held();
    }

    fn find(p: *const Panes, scene: usize, node: u16) ?*const Pane {
        for (p.list[0..p.count]) |*pane| {
            if (pane.scene == scene and pane.node == node) return pane;
        }
        return null;
    }
};

fn seat(c: *const Canvas, rect: zui.Rect, pad: i32, size: [2]u32) zui.Region {
    const b = c.deviceBox(rect);
    var ends: [4]i32 = undefined;
    for (size, 0..) |long, i| {
        ends[i] = std.math.clamp(b[i] - pad, 0, @as(i32, @intCast(long)));
        ends[i + 2] = std.math.clamp(b[i + 2] + pad, ends[i], @as(i32, @intCast(long)));
    }
    return .edges(ends);
}

fn grow(c: *Canvas, layer: *Layer, need: [2]u32) !void {
    const image = &layer.image;
    if (image.width >= need[0] and image.height >= need[1]) return;
    try shapes.stock(c, layer, .{
        .width = std.mem.alignForward(u32, @max(need[0], image.width), side_step),
        .height = std.mem.alignForward(u32, @max(need[1], image.height), side_step),
    });
}

fn part(box: zui.Region, row: u32) vk.VkImageCopy {
    const layers = targets.sublayers(0, 0, 1);
    return .{
        .srcSubresource = layers,
        .srcOffset = .{ .x = box.x, .y = box.y, .z = 0 },
        .dstSubresource = layers,
        .dstOffset = .{ .x = 0, .y = @intCast(row), .z = 0 },
        .extent = .{ .width = @intCast(box.w), .height = @intCast(box.h), .depth = 1 },
    };
}

fn take(c: *Canvas, from: *Image, to: *Image, parts: []const vk.VkImageCopy) !void {
    const t = c.target;
    const buffer = try t.commands();
    try t.move(from, targets.source_layout);
    try t.move(to, targets.write_layout);
    const read, const written = .{ targets.source_layout, targets.write_layout };
    const count: u32 = @intCast(parts.len);
    const d = &t.device.d;
    d.vkCmdCopyImage(buffer, from.handle, read, to.handle, written, count, parts.ptr);
}

fn before(c: *Canvas, scene: usize, node: u16, rect: zui.Rect) !?[tex.canvas_scenes + 1]usize {
    const steps = &c.steps;
    var ends: [tex.canvas_scenes + 1]usize = @splat(steps.items.len);
    for (c.scenes[0 .. scene + 1], 0..) |*s, at| {
        const first = steps.items.len;
        const own = at == scene;
        try s.steps(rect, null, steps);
        var last = first;
        const met = for (steps.items[first..]) |step| switch (step) {
            .draw => {
                steps.items[last] = step;
                last += 1;
            },
            .layer => return null,
            .backdrop => |index| {
                if (own and index == node) break true;
                const below = &s.now.nodes.items[index];
                if (below.effect != model.none or tinted(below)) return null;
            },
        } else !own;
        if (!met) return null;
        steps.shrinkRetainingCapacity(last);
        for (ends[at + 1 ..]) |*end| end.* = last;
    }
    return ends;
}

fn tinted(n: *const model.Node) bool {
    return n.tone[0] * n.hue[0] != 1 or n.tone[1] * n.hue[1] != 1;
}

pub fn lift(c: *Canvas, shown: *zui.Frame) !void {
    const p = &c.panes;
    p.count = 0;
    if (c.world == null) return;
    const t = c.target;
    const first = c.steps.items.len;
    defer c.steps.shrinkRetainingCapacity(first);
    const limit = t.device.max_image_dim;
    var tall: [2]u32 = @splat(0);
    var wide: [2]u32 = @splat(0);
    for (&c.scenes, 0..) |*s, scene| for (s.now.nodes.items, 0..) |*n, index| {
        if (n.backdrop_blur <= 0 or n.effect != model.none) continue;
        if (n.depth != @intFromBool(n.layered()) or p.count == pane_limit) continue;
        const node: u16 = @intCast(index);
        const reach = n.backdrop_blur * c.size.scale;
        const size = [2]u32{ t.canvas.width, t.canvas.height };
        const pad: i32 = @intFromFloat(@ceil(reach));
        const box = seat(c, shapes.edge(c, s.clipped(node)).rect, pad, size);
        if (box.area() == 0) continue;
        const high = std.mem.alignForward(u32, @intCast(box.h), 4);
        const long = std.mem.alignForward(u32, @intCast(box.w), 4);
        const down = glass.shrink(reach);
        const full = tall[1] + high > limit or wide[0] + long / down + gap > limit;
        const mark = c.steps.items.len;
        const sides = @Vector(4, i32){ box.x, box.y, box.w, box.h };
        const rect = shapes.logical(c, @floatFromInt(sides));
        const prior = if (full) null else try before(c, scene, node, rect);
        if (prior == null) {
            c.steps.shrinkRetainingCapacity(mark);
            continue;
        }
        p.list[p.count] = .{
            .scene = scene,
            .node = node,
            .box = box,
            .layer = .{
                .image = .{ .width = long, .height = high },
                .soft = .{ .width = long / down, .height = high / down },
                .box = @as(@Vector(4, f32), @floatFromInt(sides)),
            },
            .row = tall[1],
            .column = wide[0] + gap / 2,
            .prior = prior.?,
        };
        p.count += 1;
        tall = .{ @max(tall[0], long), tall[1] + high };
        wide = .{ wide[0] + long / down + gap, @max(wide[1], high / down) };
    };
    if (p.count == 0) return;
    const panes = p.list[0..p.count];
    try grow(c, &p.copy, tall);
    try grow(c, &p.soft, wide);
    var parts: [pane_limit]vk.VkImageCopy = undefined;
    for (panes, parts[0..panes.len]) |*pane, *one| one.* = part(pane.box, pane.row);
    try take(c, &t.canvas, &p.copy.image, parts[0..panes.len]);
    if (c.steps.items.len > first) try overlay(c, panes, tall, shown);
    try t.move(&p.copy.image, targets.read_layout);
    try soften(c, panes, wide);
}

fn overlay(c: *Canvas, panes: []const Pane, size: [2]u32, shown: *zui.Frame) !void {
    const t = c.target;
    const image = &c.panes.copy.image;
    const extent: vk.VkExtent2D = .{ .width = size[0], .height = size[1] };
    const buffer = try t.draw(image, null, .{ .offset = .{ .x = 0, .y = 0 }, .extent = extent });
    for (panes) |*pane| {
        if (pane.prior[0] == pane.prior[tex.canvas_scenes]) continue;
        const cell: zui.Region = .{ .y = @intCast(pane.row), .w = pane.box.w, .h = pane.box.h };
        const cut = targets.regionOf(cell);
        const port: vk.VkViewport = .{
            .x = 0,
            .y = @floatFromInt(cell.y),
            .width = @floatFromInt(cell.w),
            .height = @floatFromInt(cell.h),
            .minDepth = 0,
            .maxDepth = 1,
        };
        t.device.d.vkCmdSetViewport(buffer, 0, 1, &port);
        t.device.d.vkCmdSetScissor(buffer, 0, 1, &cut);
        for (pane.prior[0..tex.canvas_scenes], pane.prior[1..], 0..) |from, to, at| {
            if (from == to) continue;
            const pass: canvas.Pass = .{
                .buffer = buffer,
                .scene = at,
                .view = .{ port.width, port.height },
                .origin = .{ pane.layer.box[0], pane.layer.box[1] },
                .target = image,
                .area = cut,
            };
            try play(c, pass, c.steps.items[from..to], shown);
        }
    }
    t.drawn();
}

fn play(c: *Canvas, pass: canvas.Pass, steps: []const model.Step, shown: *zui.Frame) !void {
    try c.program(pass);
    const d = &c.target.device.d;
    const base = c.stores[@backingInt(uploads.Record.instances)].base[pass.scene];
    const layout = c.pipelines.program_layout;
    const offset = @offsetOf(pipes.Push, "instance_base");
    for (steps) |step| {
        const at: u32 = base + step.draw.first;
        d.vkCmdPushConstants(pass.buffer, layout, pipes.stages, offset, @sizeOf(u32), &at);
        d.vkCmdDraw(pass.buffer, 6, step.draw.count, 0, 0);
        shown.instances += step.draw.count;
        shown.draws += 1;
    }
}

fn soften(c: *Canvas, panes: []Pane, size: [2]u32) !void {
    const t = c.target;
    const V = @Vector(2, f32);
    const copy = &c.panes.copy;
    const soft = &c.panes.soft;
    const from: V = .{ @floatFromInt(copy.image.width), @floatFromInt(copy.image.height) };
    const to: V = .{ @floatFromInt(soft.image.width), @floatFromInt(soft.image.height) };
    const extent: vk.VkExtent2D = .{ .width = size[0], .height = size[1] };
    const area: vk.VkRect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = extent };
    try sheets.aim(c, copy.set, &soft.image, @as([4]f32, @splat(0)), area);
    for (panes) |*pane| {
        const layer = &pane.layer;
        const cell: V = .{ @floatFromInt(layer.image.width), @floatFromInt(layer.image.height) };
        const small: V = .{ @floatFromInt(layer.soft.width), @floatFromInt(layer.soft.height) };
        const most = layer.limit(layer.image);
        const seen = sheets.extentOf(.{ layer.soft.width, layer.soft.height }, most);
        const column: f32 = @floatFromInt(pane.column);
        const row: f32 = @floatFromInt(pane.row);
        const left: i32 = @intCast(pane.column - gap / 2);
        try sheets.sweep(c, &soft.image, .{
            .at = .{ column - gap / 2, 0 },
            .size = small + V{ gap, 0 },
            .cut = .{
                .offset = .{ .x = left, .y = 0 },
                .extent = .{ .width = seen.width + gap, .height = seen.height },
            },
            .step = .{ pane.reach(c) / 12 / cell[0], 0 },
            .most = most,
            .spot = .{ column, 0, 1 / small[0], 1 / small[1] },
            .source = .{ 0, row / from[1], cell[0] / from[0], cell[1] / from[1] },
        });
        layer.source = .{ column / to[0], 0, small[0] / to[0], small[1] / to[1] };
        layer.soft_set = soft.set;
    }
    t.drawn();
    try t.move(&soft.image, targets.read_layout);
}

pub fn draw(c: *Canvas, pass: canvas.Pass, s: *const model.Scene, at: u16) !bool {
    const pane = c.panes.find(pass.scene, at) orelse return false;
    const n = s.now.nodes.items[at];
    const clip = shapes.edge(c, s.clipped(at));
    const tone = [2]f32{ n.tone[0] * n.hue[0], n.tone[1] * n.hue[1] };
    const alpha = n.alpha * n.shade;
    try c.composite(pass, pane.layer, n.backdrop_blur, null, tone, alpha, clip);
    return true;
}

const Seen = struct {
    var parts: [pane_limit]vk.VkImageCopy = undefined;
    var count: u32 = 0;

    fn copy(
        _: vk.VkCommandBuffer,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        given: u32,
        regions: [*c]const vk.VkImageCopy,
    ) callconv(.c) void {
        count = given;
        for (parts[0..given], regions[0..given]) |*one, region| one.* = region;
    }
    fn world(_: *anyopaque, _: zui.Stage) void {}
};

test "panes over a world share one copy and one blur pass and do not break the last pass" {
    const bench = @import("canvas_test.zig");
    const Commands = bench.Commands;
    var b: bench.Bed = undefined;
    try bench.Loads.open(&b);
    defer bench.Loads.close(&b);
    b.device.d.vkCmdCopyImage = &Seen.copy;
    const c = &b.c;
    const s = c.scene(0);
    const fill: zui.Fill = .{ .color = @splat(1) };
    const first: zui.Rect = .{ .x = 100, .y = 10, .w = 60, .h = 40 };
    const second: zui.Rect = .{ .x = 200, .y = 10, .w = 40, .h = 20 };
    const hook: zui.World = .{ .context = &b, .draw = &Seen.world };
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    const alone = "bdde" ++ "bddde";
    const above = "bde" ++ "bdde" ++ "bdddde";
    const apart = "be" ++ "bde" ++ "bdde" ++ "bde" ++ "bde";
    const logs = [_][]const u8{ alone, above, apart };
    for ([_]?zui.World{ hook, hook, null }, [_]bool{ false, true, false }, logs) |w, low, log| {
        c.world = w;
        s.begin();
        const under: zui.Rect = .{ .x = 95, .y = 4, .w = 10, .h = 10 };
        if (low) s.item(0, .{ .box = .{ .rect = under, .fill = fill } });
        s.push(0, .{ .clip = .{ .rect = first }, .backdrop_blur = 8 });
        const inner: zui.Rect = .{ .x = 110, .y = 20, .w = 10, .h = 10 };
        s.item(0, .{ .box = .{ .rect = inner, .fill = fill } });
        s.pop();
        s.push(0, .{ .clip = .{ .rect = second }, .backdrop_blur = 8 });
        s.pop();
        s.end();
        for (&b.target.slots) |*slot| {
            slot.pending = false;
            slot.timed = false;
        }
        b.target.whole = true;
        Commands.count = 0;
        try c.draw(@splat(0), &shown);
        try b.target.send();
        try std.testing.expectEqualStrings(log, Commands.log[0..Commands.count]);
        try std.testing.expectEqual(@as(u32, if (w == null) 1 else 2), Seen.count);
        if (w == null) continue;
        for (Seen.parts[0..2], [_][6]i32{
            .{ 92, 2, 76, 56, 0, 0 }, .{ 192, 2, 56, 36, 0, 56 },
        }) |got, want| {
            const size = [2]i32{ @intCast(got.extent.width), @intCast(got.extent.height) };
            const from = [2]i32{ got.srcOffset.x, got.srcOffset.y };
            const to = [2]i32{ got.dstOffset.x, got.dstOffset.y };
            try std.testing.expectEqual(want, from ++ size ++ to);
        }
    }
}

test "a pane over a pane with a tone takes the ordinary path, so it shows that tone" {
    const bench = @import("canvas_test.zig");
    var b: bench.Bed = undefined;
    try bench.Loads.open(&b);
    defer bench.Loads.close(&b);
    b.device.d.vkCmdCopyImage = &Seen.copy;
    const c = &b.c;
    const s = c.scene(0);
    const low: zui.Rect = .{ .x = 100, .y = 10, .w = 60, .h = 40 };
    const high: zui.Rect = .{ .x = 120, .y = 20, .w = 20, .h = 20 };
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    c.world = .{ .context = &b, .draw = &Seen.world };
    for ([_]f32{ 1, 0.5 }, [_]u32{ 2, 1 }) |tone, copies| {
        s.begin();
        s.push(0, .{ .clip = .{ .rect = low }, .backdrop_blur = 8, .tone = .{ tone, 1 } });
        s.pop();
        s.push(0, .{ .clip = .{ .rect = high }, .backdrop_blur = 8 });
        s.pop();
        s.end();
        for (&b.target.slots) |*slot| {
            slot.pending = false;
            slot.timed = false;
        }
        b.target.whole = true;
        try c.draw(@splat(0), &shown);
        try b.target.send();
        try std.testing.expectEqual(copies, Seen.count);
    }
}
