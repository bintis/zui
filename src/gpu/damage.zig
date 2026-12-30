// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");

pub const limit = 32;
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
