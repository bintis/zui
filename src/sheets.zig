// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const model = @import("scene.zig");
const canvas = @import("canvas.zig");
const features = @import("features.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const Canvas = canvas.Canvas;
const Layer = canvas.Layer;
const Image = targets.Image;

const most_cells = 64;
const side_limit = 4096;
const pool_limit = 8 << 20;
const sheet_parts = 4;
const gap = 2;
const whole_side = 1024;

const Want = struct { layer: u16, soft: bool, shape: targets.Shape };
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
    grain: f32 = if (features.dithered) 1 else 0,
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

    fn held(sheet: *const Sheet) u64 {
        return sheet.tall.footprint + sheet.wide.footprint;
    }

    pub fn spare(sheet: *const Sheet) u64 {
        return sheet.held() - sheet.held() / sheet.cells * @popCount(sheet.used);
    }

    pub fn top(sheet: *const Sheet, at: usize) u32 {
        return @as(u32, @intCast(at)) * (sheet.size[1] + gap) + 1;
    }

    fn give(sheet: *Sheet, layer: *Layer) void {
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

pub fn packs(nodes: []const model.Node, at: usize, need: [2]u32) bool {
    const bytes = @as(u64, need[0]) * need[1] * 4;
    if (nodes[at].blur <= 0 or nodes[at].hasBackdrop()) return false;
    if (bytes > targets.part_limit or need[1] > side_limit - gap - 1) return false;
    if (need[0] > side_limit) return false;
    for (nodes[at + 1 ..]) |n| {
        if (n.parent == model.none or n.parent < at) break;
        if (n.layered() or n.hasBackdrop()) return false;
    }
    return true;
}

pub fn inside(s: *model.Scene, n: *const model.Node) std.mem.Allocator.Error!u16 {
    const nodes = s.now.nodes.items;
    if (n.blur <= 0 or n.frame == nodes.len) return n.clip;
    const box = n.box() orelse return n.clip;
    if (@max(box.w, box.h) * s.scale > whole_side) return n.clip;
    const clips = s.now.clips.items;
    var clip = n.clip;
    while (clip != model.none and clips[clip].transform == n.frame) clip = clips[clip].parent;
    if (clip == model.none) return n.clip;
    while (clip != model.none) : (clip = clips[clip].parent) {
        if (clips[clip].radius > 0) return n.clip;
    }
    var up = n.parent;
    while (up != model.none) : (up = nodes[up].parent) {
        if (nodes[up].exit != null) return n.clip;
    }
    return copied(s, n.clip, n.frame);
}

fn copied(s: *model.Scene, at: u16, frame: u16) std.mem.Allocator.Error!u16 {
    const clips = &s.now.clips;
    if (at == model.none or clips.items[at].transform != frame) return model.none;
    const parent = try copied(s, clips.items[at].parent, frame);
    try clips.ensureUnusedCapacity(s.gpa, 1);
    const own = clips.addOneAssumeCapacity();
    own.* = clips.items[at];
    own.parent = parent;
    return @intCast(clips.items.len - 1);
}

fn place(c: *Canvas, small: Small) !bool {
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
    try c.target.hold(canvas.layer_parts);
    c.drop(layer.*);
    sheet.give(layer);
    return true;
}

fn open(c: *Canvas, size: [2]u32, count: u32) !void {
    const t = c.target;
    const high = size[1] + gap;
    const across = t.device.max_image_dim / size[0];
    const cells: u32 = @min(most_cells, side_limit / high, across, count + count / 4);
    try c.sheets.ensureUnusedCapacity(c.gpa, 1);
    try t.hold(sheet_parts);
    const sheet = try c.gpa.create(Sheet);
    sheet.* = .{ .size = size, .cells = cells };
    errdefer close(c, sheet);
    const shapes = [2]targets.Shape{
        .{ .width = size[0], .height = high * cells },
        .{ .width = size[0] * cells, .height = size[1] },
    };
    var images: [2]Image = undefined;
    try t.pool.stock(t.device, &shapes, canvas.layer_usage, pool_limit, &images);
    sheet.tall = images[0];
    sheet.wide = images[1];
    for (&sheet.sets, images) |*set, image| set.* = try c.pipelines.textureSet(image.view);
    c.sheets.appendAssumeCapacity(sheet);
}

fn close(c: *Canvas, sheet: *Sheet) void {
    const t = c.target;
    for (sheet.sets) |set| if (set != null) t.retire(.{ .set = set });
    t.retire(.{ .image = sheet.tall });
    t.retire(.{ .image = sheet.wide });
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
    try t.pool.stock(t.device, wants.items(.shape), canvas.layer_usage, targets.part_limit, images);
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
            try c.paint(&c.scenes[job.scene], job.scene, job.node, row, shown);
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
    c: *Canvas,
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

pub fn sweep(c: *Canvas, to: *const Image, s: Sweep) !void {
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

fn blur(c: *Canvas, sheet: *Sheet, jobs: []const ?Job, first: u32, down: bool) !void {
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
    try t.move(from, targets.read_layout);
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
    try t.move(to, targets.read_layout);
}

const Seen = struct {
    var sweeps: [2][2 * most_cells][7]f32 = undefined;
    var counts: [2]usize = @splat(0);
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
        if (f.blur[0] + f.blur[1] == 0) return;
        const way = @intFromBool(f.blur[0] == 0);
        const d = &f.destination;
        const places = .{ f.spot[way], f.source[1 - way] };
        sweeps[way][counts[way]] = .{ d[0], d[1], d[3], f.blur[2], f.blur[3] } ++ places;
        counts[way] += 1;
    }
    fn view(_: vk.VkCommandBuffer, _: u32, _: u32, all: [*c]const vk.VkViewport) callconv(.c) void {
        low = @max(low, all[0].y);
    }
    fn expect(want: [7]f32, got: [7]f32) !void {
        for (want, got) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-4);
    }
};

test "blurred groups share two images and three passes, and later content makes no image" {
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
    const painted = composed ++ composed ++ "bdddddddddde" ++ composed;
    const logs = [_][]const u8{ painted, composed, painted, "bde" ++ "bde" ++ "bdde" ++ composed };
    const reds = [_]f32{ 1, 1, 0.5, 0.5 };
    const changed = [_]usize{ 5, 0, 5, 1 };
    for (reds, [_]f32{ 1, 1, 0.5, 1 }, logs, changed) |red, middle, passes, count| {
        s.begin();
        for ([_]f32{ 0, 20, 40, 60, 80 }) |x| {
            const rect: zui.Rect = .{ .x = x, .w = 12, .h = 40 };
            const fill: zui.Fill = .{ .color = .{ if (x == 40) middle else red, 0, 0, 1 } };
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
        Seen.counts = @splat(0);
        Seen.low = 0;
        try c.draw(@splat(0), &shown);
        try b.target.send();
        try std.testing.expectEqualStrings(passes, Commands.log[0..Commands.count]);
        try std.testing.expectEqual(2, Refit.made);
        try std.testing.expectEqual(1, Refit.grants);
        try std.testing.expectEqual([2]usize{ count, 2 * count }, Seen.counts);
        for (Seen.sweeps[0][0..count], 5 - count..) |row, at| {
            const x: f32 = @floatFromInt(at);
            const y = x * 22 + 1;
            const seat = [2]f32{ x * 6, y / 132 };
            const span = [5]f32{ x / 3 - 1, -y / 10 - 1, 13.2, 5.5 / 6.0, 0.975 };
            try Seen.expect(span ++ seat, row);
        }
        for (Seen.sweeps[1][0 .. 2 * count], 0..) |row, index| {
            const x: f32 = @floatFromInt(5 - count + index / 2);
            const long: f32 = if (index % 2 == 0) 20.0 / 66.0 else -20.0 / 66.0;
            const y = x * 22 + 1;
            const span = [5]f32{ -1 - 2 * x, y / 66 - 1, long, 5.5 / 6.0, 0.975 };
            try Seen.expect(span ++ [2]f32{ y, x / 6 }, row);
        }
        try std.testing.expectEqual(@as(f32, if (count == 0) 0 else 89), Seen.low);
    }
    for (c.layers.items, 0..) |*layer, at| {
        try std.testing.expectEqual(at, layer.cell.?.at);
        try std.testing.expect(layer.key != 0 and layer.key == layer.want);
    }
    const sheet = c.sheets.items[0];
    try std.testing.expectEqual([3]u32{ 6, 20, 6 }, sheet.size ++ [1]u32{sheet.cells});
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

test "a small blurred card keeps its whole layer and its key when a plain view cuts it" {
    const bench = @import("canvas_test.zig");
    var t = try @import("textures.zig").Textures.init(std.testing.allocator);
    defer t.deinit();
    var target: targets.Target = undefined;
    var c: Canvas = undefined;
    bench.stage(&c, &target, &t, 2);
    defer for (&c.scenes) |*s| s.deinit();
    target.width = 800;
    target.height = 800;
    const s = c.scene(0);
    s.scale = 2;
    var keys: [5]u64 = undefined;
    const tops = [_]f32{ 40, 320.5, 380, -20, -20 };
    const seen = [_]f32{ 60, 39.5, 0, 40, 40 };
    const rounds = [_]f32{ 0, 0, 0, 0, 30 };
    for (&keys, tops, seen, rounds) |*key, top, high, round| {
        const view: zui.Rect = .{ .w = 400, .h = 360 };
        const rect: zui.Rect = .{ .x = 20, .y = top, .w = 100, .h = 60 };
        const low: zui.Rect = .{ .x = 20, .y = top + 30, .w = 100, .h = 30 };
        const fill: zui.Fill = .{ .color = @splat(1) };
        s.begin();
        s.push(0, .{ .clip = .{ .rect = view, .radius = round } });
        s.push(9, .{});
        s.push(0, .{ .clip = .{ .rect = rect, .radius = 12 } });
        s.push(0, .{ .clip = .{ .rect = rect }, .blur = 24 });
        s.item(0, .{ .box = .{ .rect = rect, .fill = fill } });
        s.push(0, .{ .clip = .{ .rect = low, .radius = 4 } });
        s.item(0, .{ .box = .{ .rect = low, .fill = fill } });
        s.end();
        const nodes = s.now.nodes.items;
        const whole = round == 0;
        const room = c.layerFit(s, 3);
        const box: [4]f32 = if (whole) .{ 40, 2 * top, 200, 120 } else .{ 40, 0, 200, 80 };
        try std.testing.expectEqual(box, room.box);
        try std.testing.expectEqual(high, s.clipped(3).?.rect.h);
        try std.testing.expectEqual(whole, nodes[3].inner != nodes[3].clip);
        if (whole) try std.testing.expectEqual(low, nodes[4].mask.?);
        key.* = s.layerKey(3, room.box);
    }
    for (keys[0..4]) |key| try std.testing.expectEqual(keys[0], key);
    try std.testing.expect(keys[0] != 0 and keys[4] != keys[0]);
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
