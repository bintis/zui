// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const areas = @import("zui_core").damage;

pub const limit = areas.limit;
pub const covered = areas.covered;
pub const boxOf = areas.boxOf;
pub const complete = areas.complete;
pub const fit = areas.fit;
pub const admit = areas.admit;
pub const marks = 8;
pub const pixel_limit = 1 << 20;

pub fn deviceBox(r: zui.Rect, scale: f32) [4]i32 {
    return .{
        pixel(@floor(r.x * scale)),        pixel(@floor(r.y * scale)),
        pixel(@ceil((r.x + r.w) * scale)), pixel(@ceil((r.y + r.h) * scale)),
    };
}

fn pixel(value: f32) i32 {
    return @intFromFloat(std.math.clamp(value, -pixel_limit, pixel_limit));
}

pub fn closest(list: []const zui.Rect) [2]usize {
    if (list.len == marks + 1) return compact(list[0 .. marks + 1]);
    return scalar(list);
}

fn scalar(list: []const zui.Rect) [2]usize {
    var pair = [2]usize{ 0, 1 };
    var least = std.math.inf(f32);
    for (list, 0..) |a, i| for (list[i + 1 ..], i + 1..) |b, j| {
        const added = a.join(b).area() - a.area() - b.area();
        if (added >= least) continue;
        least = added;
        pair = .{ i, j };
    };
    return pair;
}

fn compact(list: *const [marks + 1]zui.Rect) [2]usize {
    const V = @Vector(marks, f32);
    const I = @Vector(marks, u32);
    const zero: V = @splat(0);
    var x: V = undefined;
    var y: V = undefined;
    var w: V = undefined;
    var h: V = undefined;
    var col: I = undefined;
    inline for (list[1..], 0..) |r, i| {
        x[i] = r.x;
        y[i] = r.y;
        w[i] = r.w;
        h[i] = r.h;
        col[i] = i;
    }
    const right = x + w;
    const bottom = y + h;
    const first = list[0];
    const extent = @abs(first.x) + @abs(first.y) + @abs(first.w) + @abs(first.h);
    const bounds = @abs(x) + @abs(y) + @abs(w) + @abs(h);
    const safe = bounds <= @as(V, @splat(0x1p60));
    if (!(extent <= 0x1p60 and @reduce(.And, safe))) return scalar(list);
    const area = @max(w, zero) * @max(h, zero);
    var best: V = @splat(std.math.inf(f32));
    var indices: I = @splat(0);
    inline for (list[0..marks], 0..) |a, i| {
        const wide = @max(@as(V, @splat(a.x + a.w)), right) - @min(@as(V, @splat(a.x)), x);
        const tall = @max(@as(V, @splat(a.y + a.h)), bottom) - @min(@as(V, @splat(a.y)), y);
        const score = @max(wide, zero) * @max(tall, zero) - @as(V, @splat(a.area())) - area;
        const mask = col >= @as(I, @splat(i));
        const less = @select(bool, mask, score < best, @as(@Vector(marks, bool), @splat(false)));
        indices = @select(u32, less, @as(I, @splat(i * marks)) + col, indices);
        best = @select(f32, less, score, best);
    }
    const min: V = @splat(@reduce(.Min, best));
    const code = @reduce(.Min, @select(u32, best == min, indices, @as(I, @splat(marks * marks))));
    return .{ code / marks, code % marks + 1 };
}

pub const View = struct {
    width: *const u32,
    height: *const u32,
    whole: *const bool,
    count: *const usize,
    rects: *const [limit]zui.Box,
    size: *const zui.Size,

    pub fn bind(target: anytype, size: *const zui.Size) View {
        const R = @TypeOf(target.damage[0]);
        comptime {
            std.debug.assert(@sizeOf(R) == @sizeOf(zui.Box));
            std.debug.assert(@alignOf(R) == @alignOf(zui.Box));
            if (R != zui.Box) {
                std.debug.assert(@offsetOf(R, "offset") == 0);
                std.debug.assert(@offsetOf(R, "extent") == @offsetOf(zui.Box, "w"));
            }
        }
        return .{
            .width = &target.width,
            .height = &target.height,
            .whole = &target.whole,
            .count = &target.damaged,
            .rects = @ptrCast(&target.damage),
            .size = size,
        };
    }

    pub fn holds(self: *const View, r: zui.Rect) bool {
        if (self.whole.*) return true;
        const raw = deviceBox(r, self.size.scale);
        const screen: zui.Region = .{ .w = @intCast(self.width.*), .h = @intCast(self.height.*) };
        return covered(zui.Region.edges(raw).overlap(screen), self.rects[0..self.count.*]);
    }
};

test "a coverage query follows the size, device scale and caller damage" {
    const size = zui.Size{ .width = 300, .height = 100, .scale = 1.5 };
    var frame = struct {
        width: u32 = 300,
        height: u32 = 100,
        whole: bool = false,
        damage: [limit]zui.Box = undefined,
        damaged: usize = 0,
    }{};
    const view = View.bind(&frame, &size);
    const a = zui.Rect{ .x = 12, .y = 2, .w = 48, .h = 3 };
    try std.testing.expect(!view.holds(a));
    admit(&frame, fit(&frame, .{ 0, 3, 46, 8 }), true);
    admit(&frame, fit(&frame, .{ 46, 3, 91, 8 }), true);
    try std.testing.expect(view.holds(a));
    try std.testing.expect(!view.holds(.{ .x = 12, .y = 2, .w = 49, .h = 3 }));
    try std.testing.expect(complete(&frame, .{ 0, 0, 300, 50 }));
    try std.testing.expectEqual(1, frame.damaged);
    frame.whole = true;
    try std.testing.expect(view.holds(.{ .x = 0, .y = 0, .w = 300, .h = 100 }));
}

test "damage merge picks the same first minimum across ties, overlaps and extreme bounds" {
    const expect = std.testing.expectEqual;
    var list: [marks + 1]zui.Rect = @splat(.{ .x = -1, .y = 3, .w = 12, .h = 6 });
    try expect([2]usize{ 0, 1 }, closest(&list));
    var random = std.Random.DefaultPrng.init(0xa493cfa);
    const r = random.random();
    for (0..4096) |step| {
        const size: i32 = if (step % 2 == 0) 8 else 12000;
        const scale: f32 = if (step % 3 == 0) 1.3 else 1;
        for (&list) |*box| {
            const x: f32 = @floatFromInt(r.intRangeAtMost(i32, -size, size));
            const y: f32 = @floatFromInt(r.intRangeAtMost(i32, -size, size));
            const w: f32 = @floatFromInt(r.intRangeAtMost(i32, 1, 28));
            const h: f32 = @floatFromInt(r.intRangeAtMost(i32, 1, 28));
            box.* = .{ .x = x / scale, .y = y / scale, .w = w / scale, .h = h / scale };
        }
        if (step % 5 == 0) list[7] = list[3];
        if (step % 7 == 0) list[0] = list[1];
        if (step % 97 == 0) list[step % list.len] = .{ .x = -1e30, .w = 2e30, .h = 2e30 };
        try expect(scalar(&list), closest(&list));
    }
    var large: [marks * 3 + 1]zui.Rect = @splat(list[0]);
    @memcpy(large[0..list.len], &list);
    try expect(scalar(&large), closest(&large));
}
