// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const model = @import("scene.zig");
const canvas = @import("canvas.zig");
const gpu = @import("gpu/device.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const Canvas = canvas.Canvas;
const Layer = canvas.Layer;
const Image = targets.Image;

const most_cells = 64;
const side_limit = 4096;
const pool_limit = 8 << 20;
const sheet_parts = 2 * most_cells + 3;

const Want = struct { layer: u16, soft: bool, shape: targets.Shape };
const Small = struct { layer: u16, need: [2]u32 };
const Job = struct { scene: usize, node: u16 };

pub const Cell = struct {
    sheet: *Sheet,
    at: u32,

    pub fn free(cell: Cell) void {
        cell.sheet.used &= ~(@as(u64, 1) << @intCast(cell.at));
    }
};

pub const Sheet = struct {
    sharp: Image = .{},
    soft: Image = .{},
    set: vk.VkDescriptorSet = null,
    views: [most_cells]vk.VkImageView = @splat(null),
    sets: [most_cells]vk.VkDescriptorSet = @splat(null),
    used: u64 = 0,

    fn held(sheet: *const Sheet) u64 {
        return sheet.sharp.footprint + sheet.soft.footprint;
    }

    pub fn spare(sheet: *const Sheet) u64 {
        return sheet.held() - sheet.held() / sheet.soft.layers * @popCount(sheet.used);
    }

    fn give(sheet: *Sheet, layer: *Layer) void {
        const at: u32 = @ctz(~sheet.used);
        sheet.used |= @as(u64, 1) << @intCast(at);
        const image: Image = .{ .width = sheet.soft.width, .height = sheet.soft.height };
        var soft = image;
        soft.footprint = sheet.held() / sheet.soft.layers;
        const want = layer.want;
        layer.* = .{
            .image = image,
            .set = sheet.set,
            .soft = soft,
            .soft_set = sheet.sets[at],
            .want = want,
            .taken = true,
            .cell = .{ .sheet = sheet, .at = at },
        };
    }
};

pub fn packs(nodes: []const model.Node, at: usize, need: [2]u32) bool {
    const bytes = @as(u64, need[0]) * need[1] * 4;
    if (nodes[at].blur <= 0 or nodes[at].hasBackdrop()) return false;
    if (bytes > targets.part_limit or need[1] > side_limit) return false;
    for (nodes[at + 1 ..]) |n| {
        if (n.parent == model.none or n.parent < at) break;
        if (n.layered() or n.hasBackdrop()) return false;
    }
    return true;
}

fn place(c: *Canvas, small: Small) !bool {
    var best: ?*Sheet = null;
    var least: u64 = std.math.maxInt(u64);
    for (c.sheets.items) |sheet| {
        const size = [2]u32{ sheet.soft.width, sheet.soft.height };
        const area = @as(u64, size[0]) * size[1];
        if (@popCount(sheet.used) >= sheet.soft.layers or area >= least) continue;
        if (size[0] < small.need[0] or size[1] < small.need[1]) continue;
        best = sheet;
        least = area;
    }
    const sheet = best orelse return false;
    const layer = &c.layers.items[small.layer];
    try c.target.hold(canvas.layer_parts);
    c.drop(layer.*);
    sheet.give(layer);
    return true;
}

fn open(c: *Canvas, size: [2]u32, count: u32) !void {
    const t = c.target;
    const cells: u32 = @min(most_cells, side_limit / size[1], count + count / 4);
    try c.sheets.ensureUnusedCapacity(c.gpa, 1);
    try t.hold(sheet_parts);
    const sheet = try c.gpa.create(Sheet);
    sheet.* = .{};
    errdefer close(c, sheet);
    const shapes = [2]targets.Shape{
        .{ .width = size[0], .height = size[1] * cells },
        .{ .width = size[0], .height = size[1], .layers = cells, .array = true },
    };
    var images: [2]Image = undefined;
    try t.stock(&shapes, canvas.layer_usage, pool_limit, &images);
    sheet.sharp = images[0];
    sheet.soft = images[1];
    sheet.set = try c.pipelines.textureSet(sheet.sharp.view);
    const flat = vk.VK_IMAGE_VIEW_TYPE_2D;
    for (sheet.views[0..cells], sheet.sets[0..cells], 0..) |*view, *set, at| {
        const range = targets.subrange(0, 1, @intCast(at), 1);
        view.* = try sheet.soft.look(t.device, flat, gpu.color_format, range);
        set.* = try c.pipelines.textureSet(view.*);
    }
    c.sheets.appendAssumeCapacity(sheet);
}

fn close(c: *Canvas, sheet: *Sheet) void {
    const t = c.target;
    for (sheet.views, sheet.sets) |view, set| {
        if (view != null) t.retire(.{ .image = .{ .view = view } });
        if (set != null) t.retire(.{ .set = set });
    }
    if (sheet.set != null) t.retire(.{ .set = sheet.set });
    t.retire(.{ .image = sheet.sharp });
    t.retire(.{ .image = sheet.soft });
    c.gpa.destroy(sheet);
}

pub fn clean(c: *Canvas) void {
    const t = c.target;
    var at = c.sheets.items.len;
    while (at > 0) {
        at -= 1;
        if (c.sheets.items[at].used != 0) continue;
        if (t.recording) t.hold(sheet_parts) catch t.settle();
        close(c, c.sheets.swapRemove(at));
    }
}

fn shelve(c: *Canvas, smalls: []Small) !void {
    std.mem.sort(Small, smalls, {}, larger);
    for (smalls, 0..) |small, first| {
        if (try place(c, small)) continue;
        const size = [2]u32{ small.need[0], std.mem.alignForward(u32, small.need[1], 2) };
        var count: u32 = 0;
        for (smalls[first..]) |one| {
            count += @intFromBool(one.need[0] <= size[0] and one.need[1] <= size[1]);
        }
        var bytes = @as(u64, size[0]) * size[1] * 8 * count;
        for (c.sheets.items) |sheet| bytes += sheet.held();
        if (bytes > pool_limit) {
            for (c.layers.items) |*layer| {
                if (layer.taken or layer.cell == null) continue;
                c.drop(layer.*);
                layer.* = .{};
            }
            if (try place(c, small)) continue;
            clean(c);
        }
        try open(c, size, count);
        _ = try place(c, small);
    }
}

fn larger(_: void, a: Small, b: Small) bool {
    return @as(u64, a.need[0]) * a.need[1] > @as(u64, b.need[0]) * b.need[1];
}

pub fn furnish(c: *Canvas) !void {
    const t = c.target;
    var wants: std.MultiArrayList(Want) = .empty;
    defer wants.deinit(c.gpa);
    var smalls: std.ArrayList(Small) = .empty;
    defer smalls.deinit(c.gpa);
    for (&c.scenes) |*s| for (s.now.nodes.items, 0..) |*n, at| {
        if (n.image == model.none) continue;
        const layer = &c.layers.items[n.image];
        const need = c.layerFit(s, @intCast(at)).need;
        const small = packs(s.now.nodes.items, at, need);
        if (layer.cell != null and !small) {
            const want = layer.want;
            c.drop(layer.*);
            layer.* = .{ .want = want, .taken = true };
        }
        const img = [2]u32{ layer.image.width, layer.image.height };
        const soft_img = [2]u32{ layer.soft.width, layer.soft.height };
        const fits = img[0] >= need[0] and img[1] >= need[1];
        if (small) {
            if (layer.cell != null and fits) continue;
            const one: Small = .{ .layer = n.image, .need = need };
            if (!try place(c, one)) try smalls.append(c.gpa, one);
            continue;
        }
        const keep = fits and (n.blur <= 0 or std.meta.eql(img, soft_img) or
            layer.smaller(need) == null);
        const size = if (keep) img else need;
        const shape: targets.Shape = .{ .width = size[0], .height = size[1] };
        const keep_image = std.meta.eql(size, img);
        for ([2]Image{ layer.image, layer.soft }, [2]bool{ false, true }) |held, soft| {
            if (soft and n.blur <= 0) continue;
            if (keep_image and std.meta.eql(size, .{ held.width, held.height })) continue;
            try wants.append(c.gpa, .{ .layer = n.image, .soft = soft, .shape = shape });
        }
    };
    try shelve(c, smalls.items);
    if (wants.len == 0) return;
    const images = try c.gpa.alloc(Image, wants.len);
    defer c.gpa.free(images);
    try t.stock(wants.items(.shape), canvas.layer_usage, targets.part_limit, images);
    var kept: usize = 0;
    errdefer for (images[kept..]) |image| t.destroy(.{ .image = image });
    for (images, wants.items(.layer), wants.items(.soft)) |image, index, soft| {
        const layer = &c.layers.items[index];
        try t.hold(canvas.layer_parts);
        const set = try c.pipelines.textureSet(image.view);
        if (soft) {
            if (layer.soft.handle != null) t.retire(.{ .image = layer.soft });
            if (layer.soft_set != null) t.retire(.{ .set = layer.soft_set });
            layer.soft = image;
            layer.soft_set = set;
            layer.key = 0;
        } else {
            const want = layer.want;
            c.drop(layer.*);
            layer.* = .{ .image = image, .set = set, .want = want, .taken = true };
        }
        kept += 1;
    }
}

pub fn paint(c: *Canvas, shown: *zui.Frame) !void {
    const t = c.target;
    for (c.sheets.items) |sheet| {
        var jobs: [most_cells]?Job = @splat(null);
        var first: u32 = most_cells;
        var end: u32 = 0;
        for (&c.scenes, 0..) |*s, index| for (s.now.nodes.items, 0..) |*n, node| {
            if (n.image == model.none) continue;
            const layer = &c.layers.items[n.image];
            const cell = layer.cell orelse continue;
            if (cell.sheet != sheet or layer.key != 0) continue;
            jobs[cell.at] = .{ .scene = index, .node = @intCast(node) };
            first = @min(first, cell.at);
            end = @max(end, cell.at + 1);
        };
        if (end == 0) continue;
        const high = sheet.soft.height;
        _ = try t.draw(&sheet.sharp, .{ 0, 0, 0, 0 }, .{
            .offset = .{ .x = 0, .y = @intCast(first * high) },
            .extent = .{ .width = sheet.soft.width, .height = (end - first) * high },
        });
        for (jobs, 0..) |found, at| {
            const job = found orelse continue;
            const row = @as(u32, @intCast(at)) * high;
            try c.paint(&c.scenes[job.scene], job.scene, job.node, row, shown);
        }
        t.drawn();
        try t.move(&sheet.sharp, targets.read_layout);
        try t.move(&sheet.soft, canvas.color_layout);
        const rows: f32 = @floatFromInt(sheet.soft.layers);
        for (jobs, 0..) |found, at| {
            const job = found orelse continue;
            const n = &c.scenes[job.scene].now.nodes.items[job.node];
            const layer = &c.layers.items[n.image];
            var into = sheet.soft;
            into.view = sheet.views[at];
            const wide: f32 = @floatFromInt(layer.span()[0]);
            const step = n.blur * c.size.scale / 12 / wide;
            const most = layer.limit(layer.image);
            const row = [2]f32{ @floatFromInt(at), rows };
            try c.sweep(sheet.set, &into, .{ step, 0 }, most, row, .{ 0, 1 });
        }
        try t.move(&sheet.soft, targets.read_layout);
        var parts: [most_cells]vk.VkImageCopy = undefined;
        var count: u32 = 0;
        for (jobs, 0..) |found, at| {
            const job = found orelse continue;
            const n = &c.scenes[job.scene].now.nodes.items[job.node];
            const layer = &c.layers.items[n.image];
            const cell: u32 = @intCast(at);
            const long: f32 = @floatFromInt(layer.span()[1]);
            const step = [2]f32{ 0, n.blur * c.size.scale / 12 / long };
            const most = layer.limit(layer.soft);
            const seat = [2]u32{ cell, sheet.soft.layers };
            try c.sweep(sheet.sets[at], &sheet.sharp, step, most, .{ 0, 1 }, seat);
            parts[count] = .{
                .srcSubresource = targets.sublayers(0, 0, 1),
                .srcOffset = .{ .x = 0, .y = @intCast(cell * high), .z = 0 },
                .dstSubresource = targets.sublayers(0, cell, 1),
                .extent = .{ .width = sheet.soft.width, .height = high, .depth = 1 },
            };
            count += 1;
            layer.key = layer.want;
        }
        try t.move(&sheet.sharp, targets.source_layout);
        try t.move(&sheet.soft, targets.write_layout);
        const buffer = try t.commands();
        const from, const to = .{ sheet.sharp, sheet.soft };
        const copy = t.device.d.vkCmdCopyImage;
        copy(buffer, from.handle, from.layout, to.handle, to.layout, count, &parts);
        try t.move(&sheet.soft, targets.read_layout);
    }
}

const Seen = struct {
    var rows: [16][3]f32 = undefined;
    var sweeps: usize = 0;
    var low: f32 = 0;

    fn push(
        _: vk.VkCommandBuffer,
        _: vk.VkPipelineLayout,
        _: vk.VkShaderStageFlags,
        _: u32,
        size: u32,
        values: ?*const anyopaque,
    ) callconv(.c) void {
        if (size != @sizeOf(pipes.Filter)) return;
        const f: *const pipes.Filter = @ptrCast(@alignCast(values.?));
        if (f.blur[0] == 0) return;
        rows[sweeps] = .{ f.destination[1], f.destination[3], f.blur[3] };
        sweeps += 1;
    }
    fn view(_: vk.VkCommandBuffer, _: u32, _: u32, all: [*c]const vk.VkViewport) callconv(.c) void {
        low = @max(low, all[0].y);
    }
};

test "blurred groups share two images and one paint pass, and later content makes no image" {
    const bench = @import("canvas_test.zig");
    const Refit = bench.Refit;
    const Commands = bench.Commands;
    var b: bench.Bed = undefined;
    try bench.Loads.open(&b);
    defer bench.Loads.close(&b);
    b.device.d.vkCmdPushConstants = &Seen.push;
    b.device.d.vkCmdSetViewport = &Seen.view;
    const c = &b.c;
    const s = c.scene(0);
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    const composed = "bddddde";
    const painted = composed ++ "bdebdebdebdebdebdebdebdebdebde" ++ composed;
    for ([_]f32{ 1, 1, 0.5 }, [_][]const u8{ painted, composed, painted }) |red, passes| {
        const fill: zui.Fill = .{ .color = .{ red, 0, 0, 1 } };
        s.begin();
        for ([_]f32{ 0, 20, 40, 60, 80 }) |x| {
            const rect: zui.Rect = .{ .x = x, .w = 12, .h = 40 };
            s.push(0, .{ .clip = .{ .rect = rect }, .blur = 8 });
            s.item(0, .{ .box = .{ .rect = rect, .fill = fill } });
            s.pop();
        }
        s.end();
        for (&b.target.slots) |*slot| {
            slot.pending = false;
            slot.timed = false;
        }
        b.target.whole = true;
        Commands.count = 0;
        Seen.sweeps = 0;
        Seen.low = 0;
        try c.draw(@splat(0), &shown);
        try b.target.send();
        try std.testing.expectEqualStrings(passes, Commands.log[0..Commands.count]);
        try std.testing.expectEqual(2, Refit.made);
        try std.testing.expectEqual(1, Refit.grants);
        for (Seen.rows[0..Seen.sweeps], 0..) |row, at| {
            const from: f32 = @floatFromInt(at);
            try std.testing.expectApproxEqAbs(@as(f32, -1), row[0] + row[1] * from / 6, 1e-5);
            try std.testing.expectApproxEqAbs(@as(f32, 1), row[0] + row[1] * (from + 1) / 6, 1e-5);
            try std.testing.expectApproxEqAbs(from * 20 + 19.5, row[2] * 120, 1e-3);
        }
        const last: f32 = if (Seen.sweeps == 0) 0 else 80;
        try std.testing.expectEqual(last, Seen.low);
    }
    for (c.layers.items, 0..) |*layer, at| {
        try std.testing.expectEqual(at, layer.cell.?.at);
        try std.testing.expect(layer.key != 0 and layer.key == layer.want);
    }
    const sheet = c.sheets.items[0];
    try std.testing.expectEqual([3]u32{ 6, 20, 6 }, [3]u32{
        sheet.soft.width, sheet.soft.height, sheet.soft.layers,
    });
    try std.testing.expectEqual(sheet.held() / 6, sheet.spare());
    for (&b.target.slots) |*slot| slot.pending = false;
    clean(c);
    try std.testing.expectEqual(0, Refit.freed);
    for (c.layers.items) |*layer| {
        c.drop(layer.*);
        layer.* = .{};
    }
    clean(c);
    try std.testing.expectEqual(2, Refit.freed);
    try std.testing.expectEqual(0, c.memory().layers);
}

test "only a small blurred group with no layer or backdrop inside it goes into a sheet" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .blur = 8 });
    s.item(1, model.square(0, 1));
    s.pop();
    s.push(0, .{ .blur = 8 });
    s.push(0, .{ .fade = .{ 4, 4, 4, 4 } });
    s.item(2, model.square(20, 1));
    s.pop();
    s.pop();
    s.push(0, .{ .blur = 8 });
    s.push(0, .{ .backdrop_blur = 4 });
    s.item(3, model.square(40, 1));
    s.end();
    const nodes = s.now.nodes.items;
    try std.testing.expectEqual(5, nodes.len);
    for ([_]bool{ true, false, false, false, false }, 0..) |small, at| {
        try std.testing.expectEqual(small, packs(nodes, at, .{ 152, 76 }));
    }
    try std.testing.expect(!packs(nodes, 0, .{ 512, 256 }));
    try std.testing.expect(!packs(nodes, 0, .{ 1, side_limit + 1 }));
}
