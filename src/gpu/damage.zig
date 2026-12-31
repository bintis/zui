// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");
const features = @import("../features.zig");

pub const limit = 32;
pub const pixel_limit = 1 << 20;
pub const marks = 8;

pub fn deviceBox(r: zui.Rect, scale: f32) [4]i32 {
    return .{
        pixel(@floor(r.x * scale)),        pixel(@floor(r.y * scale)),
        pixel(@ceil((r.x + r.w) * scale)), pixel(@ceil((r.y + r.h) * scale)),
    };
}

fn pixel(value: f32) i32 {
    return @intFromFloat(std.math.clamp(value, -pixel_limit, pixel_limit));
}

pub fn covered(box: zui.Region, rects: anytype) bool {
    var rest = box;
    for (rects) |area| {
        if (rest.area() == 0) break;
        rest = cut(rest, boxOf(area)) orelse rest;
    }
    return rest.area() == 0;
}

pub fn boxOf(value: anytype) zui.Region {
    const r: zui.Box = if (@TypeOf(value) == zui.Box) value else .{
        .x = value.offset.x,
        .y = value.offset.y,
        .w = value.extent.width,
        .h = value.extent.height,
    };
    return .{ .x = r.x, .y = r.y, .w = @intCast(r.w), .h = @intCast(r.h) };
}

pub fn regionOf(comptime Rect: type, value: zui.Region) Rect {
    const w: u32 = @intCast(value.w);
    const h: u32 = @intCast(value.h);
    if (Rect == zui.Box) {
        return .{ .x = value.x, .y = value.y, .w = w, .h = h };
    }
    return .{
        .offset = .{ .x = value.x, .y = value.y },
        .extent = .{ .width = w, .height = h },
    };
}

pub fn complete(self: anytype, raw: [4]i32) bool {
    const box = fit(self, raw);
    for (self.damage[0..self.damaged]) |held| {
        const common = box.overlap(boxOf(held)).area();
        if (common == 0 or common == box.area()) continue;
        admit(self, box, false);
        return true;
    }
    return false;
}

pub fn fit(self: anytype, raw: [4]i32) zui.Region {
    const screen: zui.Region = .{ .w = @intCast(self.width), .h = @intCast(self.height) };
    return zui.Region.edges(raw).overlap(screen);
}

pub fn admit(self: anytype, new: zui.Region, cuts: bool) void {
    if (self.whole or new.area() == 0) return;
    var box = new;
    var at: usize = 0;
    while (at < self.damaged) {
        const held = boxOf(self.damage[at]);
        const common = box.overlap(held).area();
        const both = box.join(held);
        const waste = both.area() + common - box.area() - held.area();
        const little = !cuts or waste * 4 <= @min(box.area(), held.area());
        if (common == 0) {
            at += 1;
        } else if (if (little) null else cut(box, held)) |rest| {
            box = rest;
        } else if (if (little) null else cut(held, box)) |rest| {
            self.damage[at] = regionOf(@TypeOf(self.damage[0]), rest);
        } else {
            box = both;
            self.damaged -= 1;
            self.damage[at] = self.damage[self.damaged];
            at = 0;
        }
    }
    const most = self.damage.len;
    if (self.damaged < most) {
        self.damage[self.damaged] = regionOf(@TypeOf(self.damage[0]), box);
        self.damaged += 1;
        return;
    }
    var pair = [2]usize{ 0, most };
    var least: i64 = std.math.maxInt(i64);
    var joined = box;
    for (0..most) |i| for (i + 1..most + 1) |j| {
        const a = boxOf(self.damage[i]);
        const b = if (j < most) boxOf(self.damage[j]) else box;
        const both = a.join(b);
        const added = both.area() - a.area() - b.area();
        if (added >= least) continue;
        least = added;
        pair = .{ i, j };
        joined = both;
    };
    if (pair[1] < most) self.damage[pair[1]] = regionOf(@TypeOf(self.damage[0]), box);
    self.damaged -= 1;
    self.damage[pair[0]] = self.damage[self.damaged];
    admit(self, joined, cuts);
}

fn cut(a: zui.Region, b: zui.Region) ?zui.Region {
    const right = a.x + a.w;
    const bottom = a.y + a.h;
    const tall = b.y <= a.y and b.y + b.h >= bottom;
    const wide = b.x <= a.x and b.x + b.w >= right;
    var rest = a;
    if (tall and b.x <= a.x) {
        rest.x = std.math.clamp(b.x + b.w, a.x, right);
        rest.w = right - rest.x;
    } else if (tall and b.x + b.w >= right) {
        rest.w = b.x - a.x;
    } else if (wide and b.y <= a.y) {
        rest.y = std.math.clamp(b.y + b.h, a.y, bottom);
        rest.h = bottom - rest.y;
    } else if (wide and b.y + b.h >= bottom) {
        rest.h = b.y - a.y;
    } else return null;
    return rest;
}

pub fn closest(list: []const zui.Rect) [2]usize {
    if (comptime features.desktop) {
        if (list.len == marks + 1) return compact(list[0 .. marks + 1]);
    }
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
