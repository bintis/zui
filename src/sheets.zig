// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const layers = @import("layers.zig");
const features = @import("features.zig");
const memory = @import("gpu/memory.zig");
const layouts = @import("gpu/layout.zig");
const pipes = @import("gpu/pipelines.zig");
const Image = memory.Image;

const most_cells = 64;
const pool_limit = 8 << 20;
const sheet_parts = 4;
const gap = layers.sheet_gap;

const Want = struct { layer: u16, soft: bool, shape: memory.Shape };
const Small = struct { layer: u16, need: [2]u32 };
const Job = struct { scene: usize, node: u16 };

const Sweep = struct {
    at: @Vector(2, f32) = @splat(0),
    size: @Vector(2, f32),
    cut: vk.VkRect2D,
    step: [2]f32,
    most: [2]f32,
    spot: [4]f32,
    source: [4]f32 = .{ 0, 0, 1, 1 },
    ways: []const f32 = &.{1},
    grain: f32 = if (pipes.dithered) 1 else 0,
};

pub const Cell = struct {
    sheet: *Sheet,
    at: u32,

    pub fn free(cell: Cell) void {
        cell.sheet.used &= ~(@as(u64, 1) << @intCast(cell.at));
    }
};

pub const Sheet = struct {
    tall: Image = .{},
    wide: Image = .{},
    sets: [2]vk.VkDescriptorSet = @splat(null),
    size: [2]u32,
    cells: u32,
    used: u64 = 0,

    pub fn held(sheet: *const Sheet) u64 {
        return sheet.tall.footprint + sheet.wide.footprint;
    }

    pub fn spare(sheet: *const Sheet) u64 {
        return sheet.held() - sheet.held() / sheet.cells * @popCount(sheet.used);
    }

    pub fn top(sheet: *const Sheet, at: usize) u32 {
        return @as(u32, @intCast(at)) * (sheet.size[1] + gap) + 1;
    }

    fn give(sheet: *Sheet, layer: anytype) void {
        const at: u32 = @ctz(~sheet.used);
        sheet.used |= @as(u64, 1) << @intCast(at);
        const want = layer.want;
        layer.* = .{
            .image = .{
                .width = sheet.size[0],
                .height = sheet.size[1],
                .footprint = sheet.held() / sheet.cells,
            },
            .set = sheet.sets[0],
            .want = want,
            .taken = true,
            .cell = .{ .sheet = sheet, .at = at },
        };
    }
};

fn place(c: anytype, small: Small) !bool {
    var best: ?*Sheet = null;
    var least: u64 = std.math.maxInt(u64);
    for (c.sheets.items) |sheet| {
        const size = sheet.size;
        const area = @as(u64, size[0]) * size[1];
        if (@popCount(sheet.used) >= sheet.cells or area >= least) continue;
        if (size[0] < small.need[0] or size[1] < small.need[1]) continue;
        best = sheet;
        least = area;
    }
    const sheet = best orelse return false;
    const layer = &c.layers.items[small.layer];
    try c.target.hold(layers.layer_parts);
    c.drop(layer.*);
    sheet.give(layer);
    return true;
}

fn open(c: anytype, size: [2]u32, count: u32) !void {
    const t = c.target;
    const high = size[1] + gap;
    const across = t.device.max_image_dim / size[0];
    const cells: u32 = @min(most_cells, layers.sheet_side / high, across, count + count / 4);
    try c.sheets.ensureUnusedCapacity(c.gpa, 1);
    try t.hold(sheet_parts);
    const sheet = try c.gpa.create(Sheet);
    sheet.* = .{ .size = size, .cells = cells };
    errdefer close(c, sheet);
    const shapes = [2]memory.Shape{
        .{ .width = size[0], .height = high * cells },
        .{ .width = size[0] * cells, .height = size[1] },
    };
    var images: [2]Image = undefined;
    try t.pool.stock(t.device, &shapes, layers.layer_usage, pool_limit, &images);
    sheet.tall = images[0];
    sheet.wide = images[1];
    for (&sheet.sets, images) |*set, image| set.* = try c.pipelines.textureSet(image.view);
    c.sheets.appendAssumeCapacity(sheet);
}

fn close(c: anytype, sheet: *Sheet) void {
    const t = c.target;
    for (sheet.sets) |set| if (set != null) t.retire(.{ .set = set });
    t.retire(.{ .image = sheet.tall });
    t.retire(.{ .image = sheet.wide });
    c.gpa.destroy(sheet);
}

pub fn clean(c: anytype) void {
    const t = c.target;
    var at = c.sheets.items.len;
    while (at > 0) {
        at -= 1;
        if (c.sheets.items[at].used != 0) continue;
        if (t.recording) t.hold(sheet_parts) catch t.settle();
        close(c, c.sheets.swapRemove(at));
    }
}

fn shelve(c: anytype, smalls: []Small) !void {
    std.mem.sort(Small, smalls, {}, larger);
    for (smalls, 0..) |small, first| {
        if (try place(c, small)) continue;
        const size = [2]u32{ small.need[0], std.mem.alignForward(u32, small.need[1], 2) };
        var count: u32 = 0;
        for (smalls[first..]) |one| {
            count += @intFromBool(one.need[0] <= size[0] and one.need[1] <= size[1]);
        }
        var bytes = @as(u64, size[0]) * (size[1] + gap / 2) * 8 * count;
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

pub fn furnish(c: anytype) !void {
    const t = c.target;
    var wants: std.MultiArrayList(Want) = .empty;
    defer wants.deinit(c.gpa);
    var smalls: std.ArrayList(Small) = .empty;
    defer smalls.deinit(c.gpa);
    for (&c.scenes) |*s| for (s.now.nodes.items, 0..) |*n, at| {
        if (n.image == layers.none) continue;
        const layer = &c.layers.items[n.image];
        const need = c.layerFit(s, @intCast(at)).need;
        const small = layers.packs(s.now.nodes.items, at, need);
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
        const shape: memory.Shape = .{ .width = size[0], .height = size[1] };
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
    try t.pool.stock(t.device, wants.items(.shape), layers.layer_usage, layers.part_limit, images);
    var kept: usize = 0;
    errdefer for (images[kept..]) |image| t.destroy(.{ .image = image });
    for (images, wants.items(.layer), wants.items(.soft)) |image, index, soft| {
        const layer = &c.layers.items[index];
        try t.hold(layers.layer_parts);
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

pub fn paint(c: anytype, shown: *zui.Frame) !void {
    const t = c.target;
    for (c.sheets.items) |sheet| {
        var jobs: [most_cells]?Job = @splat(null);
        var first: u32 = most_cells;
        var end: u32 = 0;
        for (&c.scenes, 0..) |*s, index| for (s.now.nodes.items, 0..) |*n, node| {
            if (n.image == layers.none) continue;
            const layer = &c.layers.items[n.image];
            const cell = layer.cell orelse continue;
            if (cell.sheet != sheet or layer.key != 0) continue;
            jobs[cell.at] = .{ .scene = index, .node = @intCast(node) };
            first = @min(first, cell.at);
            end = @max(end, cell.at + 1);
        };
        if (end == 0) continue;
        const clear: [4]f32 = @splat(0);
        for (jobs, 0..) |found, at| {
            const job = found orelse {
                t.drawn();
                continue;
            };
            const row = sheet.top(at);
            if (!t.rendering) {
                var last = at + 1;
                while (last < jobs.len and jobs[last] != null) last += 1;
                _ = try t.draw(&sheet.tall, clear, .{
                    .offset = .{ .x = 0, .y = @intCast(row - 1) },
                    .extent = .{ .width = sheet.size[0], .height = sheet.top(last) - row },
                });
            }
            try layers.paint(c, &c.scenes[job.scene], job.scene, job.node, row, shown);
        }
        t.drawn();
        for ([_]bool{ false, true }) |down| try blur(c, sheet, jobs[first..end], first, down);
        for (jobs) |found| {
            const job = found orelse continue;
            const layer = &c.layers.items[c.scenes[job.scene].now.nodes.items[job.node].image];
            layer.key = layer.want;
        }
    }
}

pub fn extentOf(size: [2]u32, most: [2]f32) vk.VkExtent2D {
    var ext: [2]u32 = undefined;
    for (&ext, size, most) |*e, lim, m| {
        const end = std.math.clamp(m, 0, 1) * @as(f32, @floatFromInt(lim)) + 1.5;
        e.* = @min(lim, @max(1, @as(u32, @intFromFloat(@ceil(end)))));
    }
    return .{ .width = ext[0], .height = ext[1] };
}

pub fn aim(
    c: anytype,
    from: vk.VkDescriptorSet,
    to: *Image,
    clear: ?[4]f32,
    area: vk.VkRect2D,
) !void {
    const buffer = try c.target.draw(to, clear, area);
    const d = &c.target.device.d;
    const p = c.pipelines;
    const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
    d.vkCmdBindPipeline(buffer, graphics, try p.filter());
    d.vkCmdBindDescriptorSets(buffer, graphics, p.filter_layout, 0, 1, &from, 0, null);
}

pub fn sweep(c: anytype, to: *const Image, s: Sweep) !void {
    if (comptime features.desktop) c.target.session.metrics.blur_passes += 1;
    const buffer = try c.target.commands();
    const d = &c.target.device.d;
    const half = @Vector(2, f32){ @floatFromInt(to.width), @floatFromInt(to.height) } /
        @as(@Vector(2, f32), @splat(2));
    const low = s.at / half - @as(@Vector(2, f32), @splat(1));
    const size = s.size / half;
    d.vkCmdSetScissor(buffer, 0, 1, &s.cut);
    for (s.ways) |way| {
        const values: pipes.Filter = .{
            .destination = .{ low[0], low[1], size[0], size[1] * way },
            .edge_width = @splat(0),
            .edge_box = .{ -1e6, -1e6, 2e6, 2e6 },
            .spot = s.spot,
            .source = s.source,
            .filter_value = .{ 1, 1, 1, 0 },
            .blur = .{ s.step[0], s.step[1], s.most[0], s.most[1] },
            .grain = s.grain,
        };
        const bytes = @sizeOf(pipes.Filter);
        const layout = c.pipelines.filter_layout;
        d.vkCmdPushConstants(buffer, layout, pipes.stages, 0, bytes, &values);
        d.vkCmdDraw(buffer, if (s.ways.len == 1) 4 else 6, 1, 0, 0);
    }
}

fn blur(c: anytype, sheet: *Sheet, jobs: []const ?Job, first: u32, down: bool) !void {
    const t = c.target;
    const V = @Vector(2, f32);
    const from = if (down) &sheet.wide else &sheet.tall;
    const to = if (down) &sheet.tall else &sheet.wide;
    const count: u32 = @intCast(jobs.len);
    const long, const high = sheet.size;
    const area: vk.VkRect2D = if (down) .{
        .offset = .{ .x = 0, .y = @intCast(sheet.top(first) - 1) },
        .extent = .{ .width = long, .height = count * (high + gap) },
    } else .{
        .offset = .{ .x = @intCast(first * long), .y = 0 },
        .extent = .{ .width = count * long, .height = high },
    };
    const zero: [4]f32 = @splat(0);
    try t.move(from, layouts.read_layout);
    try aim(c, sheet.sets[@intFromBool(down)], to, if (down) null else zero, area);
    const size: V = .{ @floatFromInt(long), @floatFromInt(high) };
    const whole: V = .{ @floatFromInt(from.width), @floatFromInt(from.height) };
    for (jobs, first..) |found, at| {
        const job = found orelse continue;
        const n = &c.scenes[job.scene].now.nodes.items[job.node];
        const layer = &c.layers.items[n.image];
        const most = layer.limit(layer.image);
        const step = n.blur * c.size.scale / 12;
        const span: V = @floatFromInt(@as(@Vector(2, u32), layer.span()));
        const row = sheet.top(at);
        const column = @as(u32, @intCast(at)) * long;
        const rows: V = .{ 0, @floatFromInt(row) };
        const columns: V = .{ @floatFromInt(column), 0 };
        const source = if (down) columns else rows;
        const seat = if (down) rows else columns;
        var part: vk.VkRect2D = .{
            .offset = .{ .x = @intCast(column), .y = 0 },
            .extent = extentOf(sheet.size, most),
        };
        if (down) {
            part.offset = .{ .x = 0, .y = @intCast(row - 1) };
            part.extent.height += gap;
        }
        try sweep(c, to, .{
            .at = seat - source,
            .size = whole,
            .cut = part,
            .step = if (down) .{ 0, step / span[1] } else .{ step / span[0], 0 },
            .most = most,
            .spot = .{ seat[0], seat[1], 1 / size[0], 1 / size[1] },
            .source = .{
                source[0] / whole[0], source[1] / whole[1], size[0] / whole[0], size[1] / whole[1],
            },
            .ways = if (down) &.{ 1, -1 } else &.{1},
        });
    }
    t.drawn();
    try t.move(to, layouts.read_layout);
}
