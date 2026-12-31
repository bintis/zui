// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const canvas = @import("canvas.zig");
const tex = @import("textures.zig");
const targets = @import("gpu/target.zig");
const bench = @import("canvas_test.zig");

fn ramp(gaps: [4]f32, widths: [4]f32) f32 {
    var share: f32 = 1;
    for (gaps, widths) |gap, width| {
        const t = std.math.clamp(gap / @max(width, 0.000001), 0, 1);
        share *= t * t * (3 - 2 * t);
    }
    return share;
}

fn faded(p: bench.Probe, centre: [2]f32) f32 {
    const halves: @Vector(4, f16) = @bitCast((@as(u64, p.o.edge_color) << 32) | p.o.fill);
    const widths: @Vector(4, f32) = @floatCast(halves);
    const x = (centre[0] / p.scale - p.m[4]) / p.m[0] - p.o.rect[0];
    const y = (centre[1] / p.scale - p.m[5]) / p.m[3] - p.o.rect[1];
    const right = (p.o.rect[2] - x) * p.m[0];
    const down = (p.o.rect[3] - y) * p.m[3];
    return ramp(.{ y * p.m[3], right, down, x * p.m[0] }, widths);
}

fn compare(
    probes: *const [2]bench.Probe,
    r: zui.Rect,
    fade: [4]f32,
    corner: [2]i32,
    down: i32,
    tint: [2]f32,
) !void {
    const scale = probes[0].scale;
    const taps: i32 = if (down == 1) 1 else 2;
    const first: i32 = @max(0, @divTrunc(down, 2) - 1);
    var held: f32 = 0;
    var veil: f32 = 0;
    var dense: f32 = 0;
    var row: i32 = 0;
    while (row < taps) : (row += 1) {
        var col: i32 = 0;
        while (col < taps) : (col += 1) {
            const cover = probes[0].alpha(corner[0] + first + col, corner[1] + first + row);
            const one = cover * cover * @as(f32, probes[0].o.opacity);
            held += @round(tint[0] * one * 255);
            veil += @round(one * 255);
            dense += one;
        }
    }
    const count: f32 = @floatFromInt(taps * taps);
    const half = @as(f32, @floatFromInt(down)) / 2;
    const centre = [2]f32{
        @as(f32, @floatFromInt(corner[0])) + half, @as(f32, @floatFromInt(corner[1])) + half,
    };
    const x = centre[0] / scale - r.x;
    const y = centre[1] / scale - r.y;
    const share = ramp(.{ y, r.w - x, r.h - y, x }, fade) / count;
    const thin = dense / count * faded(probes[1], centre);
    const layer = @round(held * share + tint[1] * (255 - veil * share));
    const direct = @round(255 * (tint[0] * thin + tint[1] * (1 - thin)));
    try std.testing.expect(@abs(layer - direct) <= 1);
}

test "a faded picture has no layer and its pixels equal the layer result within 1 of 255" {
    var t = try tex.Textures.init(std.testing.allocator);
    defer t.deinit();
    try bench.square(&t, "a", 16);
    t.pictures.getPtr("a").?.ready = true;
    const rect: zui.Rect = .{ .x = 12.3, .y = 13.1, .w = 195.55, .h = 20.2 };
    const fades = [_][4]f32{ .{ 0, 0, 0, 117.33 }, .{ 9.7, 0, 21.1, 0 }, .{ 3, 40.6, 5, 60.1 } };
    const worlds = [_][6]f32{ .{ 1, 0, 0, 1, 0, 0 }, .{ 0.97, 0, 0, 0.97, 3.3, 2.1 } };
    const tints = [_][2]f32{ .{ 1, 0 }, .{ 0, 1 }, .{ 0.7, 0.1 }, .{ 0.5, 0.5 } };
    for ([_]f32{ 1, 1.25, 2 }) |scale| for (worlds) |world| for (fades) |fade| {
        var target: targets.Target = undefined;
        var c: canvas.Canvas = undefined;
        bench.stage(&c, &target, &t, scale);
        defer for (&c.scenes) |*s| s.deinit();
        var probes: [2]bench.Probe = undefined;
        for (&probes, 0..) |*probe, at| {
            const s = c.scene(@intCast(at));
            const own: [4]f32 = if (at == 1) fade else @splat(0);
            s.scale = scale;
            s.begin();
            s.push(0, .{ .transform = world });
            s.push(0, .{ .clip = .{ .rect = rect }, .fade = if (at == 0) fade else null });
            s.item(0, .{ .picture = .{ .key = "a", .rect = rect, .alpha = 0.32, .fade = own } });
            s.end();
            try std.testing.expect(!s.failed);
            try std.testing.expectEqual(1 - at, canvas.layered(c.scenes[at .. at + 1]));
            probe.* = .{ .o = s.now.instances.items[0], .m = world, .scale = scale };
        }
        const r = c.scenes[0].now.nodes.items[1].box().?;
        const box = c.deviceBox(r);
        for ([_]i32{ 1, 2, 4 }) |down| {
            var y = box[1];
            while (y < box[3]) : (y += down) {
                var x = box[0];
                while (x < box[2]) : (x += down) {
                    for (tints) |tint| try compare(&probes, r, fade, .{ x, y }, down, tint);
                }
            }
        }
    };
}

test "an ease keeps the key of a layer outside it and a motion moves only its subtree" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    var keys: [2]u64 = undefined;
    for (&keys, [_]f32{ 0, 20 }) |*key, x| {
        var item = model.square(x, 1);
        item.box.ease = ease;
        s.begin();
        s.push(7, .{ .blur = 8 });
        s.item(1, model.square(0, 1));
        s.pop();
        s.push(9, .{});
        s.item(5, item);
        s.pop();
        s.end();
        _ = s.advance(0);
        key.* = s.layerKey(0, .{ 0, 0, 100, 100 });
    }
    try std.testing.expectEqual(1, s.going.items.len);
    try std.testing.expect(keys[0] != 0);
    try std.testing.expectEqual(keys[0], keys[1]);
    const ms = std.time.ns_per_ms;
    const nodes = s.now.nodes.items;
    for ([_]f32{ 5, 0 }, 0..) |to, at| {
        const go: zui.Motion = .{
            .property = .translation, .to = .{ to, 0 }, .duration_ms = 100, .curve = ease.curve,
        };
        try s.animate(9, go, at * 50 * ms);
        s.moved = false;
        _ = s.advance((at * 100 + 50) * ms);
        try std.testing.expect(!nodes[0].shifted and nodes[1].shifted);
        s.moved = false;
    }
    try std.testing.expectEqual(0, s.owned.items.len);
    _ = s.advance(200 * ms);
    try std.testing.expectEqual([6]f32{ 1, 0, 0, 1, 0, 0 }, nodes[1].delta);
    try std.testing.expectEqual(@as(f32, 20), nodes[1].live.?.x);
}

test "an item that eases out of the area is drawn until it has left" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_]f32{ 0, 500 }) |x| {
        var item = model.square(x, 1);
        item.box.ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
        s.begin();
        s.push(9, .{});
        s.item(5, item);
        s.pop();
        s.end();
        _ = s.advance(0);
    }
    var steps: std.ArrayList(model.Step) = .empty;
    defer steps.deinit(std.testing.allocator);
    for ([_]u64{ 50, 100 }, [_]usize{ 1, 0 }) |at, drawn| {
        _ = s.advance(at * std.time.ns_per_ms);
        steps.clearRetainingCapacity();
        try s.steps(.{ .w = 400, .h = 100 }, null, &steps);
        try std.testing.expectEqual(drawn, steps.items.len);
    }
}

test "a faded picture damages its own device pixels only and is in the draw of its neighbours" {
    var t = try tex.Textures.init(std.testing.allocator);
    defer t.deinit();
    try bench.square(&t, "a", 16);
    t.pictures.getPtr("a").?.ready = true;
    var target: targets.Target = undefined;
    var c: canvas.Canvas = undefined;
    bench.stage(&c, &target, &t, 1);
    defer for (&c.scenes) |*s| s.deinit();
    const s = c.scene(0);
    const rect: zui.Rect = .{ .x = 20, .y = 30, .w = 60, .h = 40 };
    for ([_]f32{ 36, 24 }) |left| {
        s.damage.clearRetainingCapacity();
        s.begin();
        s.item(0, model.square(0, 1));
        s.item(0, .{ .picture = .{ .key = "a", .rect = rect, .fade = .{ 0, 0, 0, left } } });
        s.end();
    }
    c.damageAll();
    try bench.expectHeld(&target, &.{.{ 20, 30, 60, 40 }});
    var steps: std.ArrayList(model.Step) = .empty;
    defer steps.deinit(std.testing.allocator);
    try s.steps(.{ .w = 400, .h = 100 }, null, &steps);
    try std.testing.expectEqual(1, steps.items.len);
    try std.testing.expectEqual(2, steps.items[0].draw.count);
}
