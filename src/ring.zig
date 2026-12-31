// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");

const sides = 4;
const least_area = 4096;

pub fn split(s: *model.Scene, first: usize, depth: u8) !u16 {
    const list = &s.now.instances;
    const one = list.items[first];
    const clear = one.flags & model.flag_gradient == 0 and one.fill >> 24 == 0;
    const lined = one.edge_width > 0 and one.edge_color >> 24 != 0;
    const large = one.rect[2] * one.rect[3] >= least_area;
    if (depth > 0 or !clear or !lined or !large) return 1;
    for (try list.addManyAsArray(s.gpa, sides - 1), 2..) |*side, layer| {
        side.* = one;
        side.layer = @intCast(layer);
    }
    list.items[first].layer = 1;
    return sides;
}

pub fn place(s: *model.Scene, slot: u32, o: model.Instance) void {
    const count: usize = if (o.layer == 0) 1 else sides;
    for (s.now.instances.items[slot..][0..count], slot.., o.layer..) |*side, at, layer| {
        side.* = o;
        side.layer = @intCast(layer);
        const page = at >> 8;
        if ((page >> 6) >= s.sent.items.len) continue;
        s.sent.items[page >> 6] &= ~(@as(u64, 1) << @intCast(page & 63));
    }
}

const testing = std.testing;
const white: zui.Color = @splat(1);
const linear: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };

fn border(rect: zui.Rect, alpha: f32, radii: [4]f32, width: f32) zui.Item {
    return .{ .box = .{
        .rect = rect,
        .radii = radii,
        .fill = .{ .color = .{ 1, 1, 1, alpha } },
        .edge = .{ .color = white, .width = width },
    } };
}

fn hole(o: model.Instance, m: [6]f32, scale: f32) [2]f32 {
    const det = @abs(m[0] * m[3] - m[1] * m[2]) * scale;
    const grain = (std.math.hypot(m[3], m[1]) + std.math.hypot(m[2], m[0])) / det;
    const line = @as(f32, o.edge_width) + 0.5 * grain;
    const half = [2]f32{ o.rect[2] / 2, o.rect[3] / 2 };
    const wide: f32 = @reduce(.Max, @as(@Vector(4, f16), o.radii));
    const r = @min(wide, @min(half[0], half[1]));
    const deep = @max(line, line + (r - line) * 0.2928932);
    return .{ @min(deep, half[0]), @min(deep, half[1]) };
}

test "a border without a fill has no color in the hole that its four sides leave out" {
    const Probe = @import("coverage_test.zig").Probe;
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const rect: zui.Rect = .{ .x = 12.3, .y = 9.7, .w = 90.4, .h = 62.9 };
    const worlds = [_][6]f32{
        .{ 1, 0, 0, 1, 0, 0 },
        .{ 0.5, 0, 0, 1.5, 3.3, 2.1 },
        .{ 0.8660254, 0.5, -0.5, 0.8660254, 60.4, 3.7 },
        .{ 0.70710678, 0.70710678, -0.70710678, 0.70710678, 90.2, 1.6 },
    };
    const rounds = [_][4]f32{ @splat(0), @splat(14), .{ 3, 0, 25, 8 }, @splat(99) };
    for ([_]f32{ 1, 1.25, 2 }) |scale| for (worlds) |world| for (rounds) |radii| {
        for ([_]f32{ 1, 2.5 }) |width| {
            s.scale = scale;
            s.begin();
            s.push(0, .{ .transform = world });
            s.item(0, border(rect, 0, radii, width));
            s.end();
            const list = s.now.instances.items;
            try testing.expectEqual(sides, list.len);
            try testing.expectEqual(sides, s.now.items.items[0].count);
            for (list, 1..) |side, layer| try testing.expectEqual(layer, side.layer);
            const probe: Probe = .{ .o = list[0], .m = world, .scale = scale };
            const inset = hole(list[0], world, scale);
            const area = s.now.items.items[0].bounds;
            var bare: usize = 0;
            var y: i32 = @intFromFloat(area.y * scale);
            while (y < @as(i32, @intFromFloat((area.y + area.h) * scale))) : (y += 1) {
                var x: i32 = @intFromFloat(area.x * scale);
                while (x < @as(i32, @intFromFloat((area.x + area.w) * scale))) : (x += 1) {
                    const at = probe.local(x, y);
                    const across = at[0] > inset[0] and at[0] < rect.w - inset[0];
                    if (!across or at[1] <= inset[1] or at[1] >= rect.h - inset[1]) continue;
                    const d = probe.distance(at);
                    const wide = @abs(probe.distance(probe.local(x ^ 1, y)) - d) +
                        @abs(probe.distance(probe.local(x, y ^ 1)) - d);
                    try testing.expect(0.5 - (d + width) / @max(wide, 0.0001) >= 1);
                    bare += 1;
                }
            }
            try testing.expect(bare > 0);
        }
    };
}

test "a filled, small, unlined or layered border stays one instance" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const large: zui.Rect = .{ .w = 64, .h = 64 };
    const small: zui.Rect = .{ .w = 64, .h = 63 };
    var unlined = border(large, 0, @splat(0), 1);
    unlined.box.edge.?.color[3] = 0;
    s.begin();
    s.item(0, border(large, 1, @splat(0), 1));
    s.item(0, border(small, 0, @splat(0), 1));
    s.item(0, unlined);
    s.push(0, .{ .blur = 8 });
    s.item(0, border(large, 0, @splat(0), 1));
    s.pop();
    s.item(0, border(large, 0, @splat(0), 1));
    s.end();
    const counts = [_]u16{ 1, 1, 1, 1, sides };
    var first: u32 = 0;
    for (counts, s.now.items.items) |count, entry| {
        try testing.expectEqual(count, entry.count);
        try testing.expectEqual(first, entry.first);
        first += count;
    }
    try testing.expectEqual(first, s.now.instances.items.len);
}

test "an ease from a filled border to a clear one moves all four sides on both pages" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const ms = std.time.ns_per_ms;
    for ([_]f32{ 1, 0 }) |alpha| {
        var item = border(.{ .w = 90, .h = 60 }, alpha, @splat(8), 1);
        item.box.ease = linear;
        s.begin();
        for (0..254) |_| s.item(0, model.square(0, 1));
        s.item(5, item);
        s.end();
        _ = s.advance(0);
    }
    try testing.expectEqual(1, s.going.items.len);
    for ([_]u64{ 50, 100 }) |now| {
        @memset(s.sent.items, ~@as(u64, 0));
        try testing.expectEqual(now < 100, s.advance(now * ms));
        try testing.expectEqual(~@as(u64, 3), s.sent.items[0]);
        const list = s.now.instances.items[254..];
        try testing.expectEqual(sides, list.len);
        for (list, 1..) |side, layer| {
            try testing.expectEqual(layer, side.layer);
            try testing.expectEqual(list[0].fill, side.fill);
            try testing.expectEqual(now == 100, side.fill >> 24 == 0);
        }
    }
}
