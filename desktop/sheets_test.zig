// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const model = @import("zui_core").scene;
const targets = @import("gpu/target.zig");
const Canvas = @import("canvas.zig").Canvas;
const sheets = @import("zui_core").sheets;
const layers = @import("zui_core").layers;
const pipes = @import("zui_core").pipelines;

const most_cells = 64;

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
    const one = "bde" ++ "bde" ++ "bdde" ++ composed;
    const logs = [_][]const u8{ painted, composed, painted, one, painted, composed };
    const reds = [_]f32{ 1, 1, 0.5, 0.5, 0.5, 0.5 };
    const mids = [_]f32{ 1, 1, 0.5, 1, 1, 1 };
    const changed = [_]usize{ 5, 0, 5, 1, 5, 0 };
    for (reds, mids, logs, changed, 0..) |red, middle, passes, count, i| {
        c.setOptimizations(.{ .retained_raster = i != 4 });
        b.target.session.metrics = .{};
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
        const stats = b.target.session.metrics;
        try std.testing.expectEqual(5, stats.active_layers);
        try std.testing.expectEqual(count, stats.rebuilt_layers);
        try std.testing.expectEqual(5 - count, stats.cache_hits);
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
    sheets.clean(c);
    try std.testing.expectEqual(0, Refit.freed);
    for (c.layers.items) |*layer| {
        c.drop(layer.*);
        layer.* = .{};
    }
    sheets.clean(c);
    try std.testing.expectEqual(2, Refit.freed);
    try std.testing.expectEqual(0, c.memory().layers);
}

test "a small blurred card keeps its whole layer and its key when a plain view cuts it" {
    const bench = @import("canvas_test.zig");
    var t = try @import("zui_core").textures.Textures.init(std.testing.allocator);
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
        try std.testing.expectEqual(small, layers.packs(nodes, at, .{ 152, 76 }));
    }
    try std.testing.expect(!layers.packs(nodes, 0, .{ 512, 256 }));
    try std.testing.expect(!layers.packs(nodes, 0, .{ 1, layers.sheet_side + 1 }));
}
