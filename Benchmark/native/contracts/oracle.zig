// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const testing = std.testing;

const width = 47;
const height = 29;
const stride = width * height;
const Plane = [stride]u32;
const zero: Plane = @splat(0);
const span = Box{ .x = 0, .y = 0, .w = width, .h = height };

pub const Box = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
};

pub const Patch = struct {
    copies: []const Box,
    hints: []const Box,
};

const Grid = struct {
    content: Plane = zero,
    visible: Plane = zero,
    buffers: [9]Plane = @splat(zero),
    sequence: u32 = 0,
    copied: usize = 0,

    fn write(self: *Grid, updates: []const Box) void {
        self.sequence += 1;
        for (updates) |box| {
            for (0..height) |y| {
                if (y < box.y or y >= box.y + box.h) continue;
                for (0..width) |x| {
                    if (x >= box.x and x < box.x + box.w) {
                        self.content[y * width + x] = self.sequence;
                    }
                }
            }
        }
    }

    fn blit(dest: *Plane, src: *const Plane, boxes: []const Box) !usize {
        var pixels: usize = 0;
        for (boxes) |box| {
            if (box.x < 0 or box.y < 0 or box.w <= 0 or box.h <= 0) return error.InvalidBox;
            if (box.w > width - box.x or box.h > height - box.y) return error.Outside;
            const length: usize = @intCast(box.w);
            const top: usize = @intCast(box.y);
            const bottom: usize = @intCast(box.y + box.h);
            for (top..bottom) |y| {
                const start = y * width + @as(usize, @intCast(box.x));
                const end = start + length;
                @memcpy(dest[start..end], src[start..end]);
                pixels += length;
            }
        }
        return pixels;
    }

    fn submit(self: *Grid, at: usize, change: Patch, success: bool) !void {
        const image = &self.buffers[at];
        self.copied += try blit(image, &self.content, change.copies);
        if (!success) {
            image.* = @splat(0xbaad_cafe);
            return;
        }
        if (!std.mem.eql(u32, image, &self.content)) return error.StaleImage;
        _ = try blit(&self.visible, image, change.hints);
        if (!std.mem.eql(u32, &self.visible, &self.content)) return error.StaleDisplay;
    }

    fn rebuild(self: *Grid) void {
        self.buffers = @splat(@splat(0xbad0_0001));
        self.visible = @splat(0xdead_0002);
    }
};

const a = Box{ .x = 1, .y = 1, .w = 2, .h = 1 };
const b = Box{ .x = 24, .y = 24, .w = 2, .h = 1 };
const c = Box{ .x = 39, .y = 1, .w = 2, .h = 1 };

test "an omitted repair is visible even when the hint is correct" {
    var grid: Grid = .{};
    grid.write(&.{a});
    try grid.submit(0, .{ .copies = &.{a}, .hints = &.{a} }, true);
    grid.write(&.{b});
    try grid.submit(2, .{ .copies = &.{ a, b }, .hints = &.{b} }, true);
    grid.write(&.{c});
    const bad = Patch{ .copies = &.{c}, .hints = &.{c} };
    try testing.expectError(error.StaleImage, grid.submit(0, bad, true));
    try grid.submit(0, .{ .copies = &.{ b, c }, .hints = &.{c} }, true);
    try testing.expectError(error.StaleImage, grid.submit(1, bad, true));
    try grid.submit(1, .{ .copies = &.{ a, b, c }, .hints = &.{} }, true);
}

test "a narrow hint misses an update after rejection despite a complete copy" {
    var grid: Grid = .{};
    grid.write(&.{a});
    try grid.submit(0, .{ .copies = &.{a}, .hints = &.{a} }, false);
    grid.write(&.{b});
    const bad = Patch{ .copies = &.{span}, .hints = &.{b} };
    try testing.expectError(error.StaleDisplay, grid.submit(1, bad, true));
    try grid.submit(1, .{ .copies = &.{span}, .hints = &.{ a, b } }, true);
    const clipped = Patch{ .copies = &.{b}, .hints = &.{} };
    try testing.expectError(error.StaleImage, grid.submit(0, clipped, true));
}

test "a rebuild invalidates even an untouched back buffer" {
    var grid: Grid = .{};
    grid.rebuild();
    const bad = Patch{ .copies = &.{a}, .hints = &.{span} };
    try testing.expectError(error.StaleImage, grid.submit(0, bad, true));
    var invalid = a;
    invalid.x = -5;
    try testing.expectError(error.InvalidBox, Grid.blit(&grid.visible, &zero, &.{invalid}));
    invalid.x = width - 1;
    try testing.expectError(error.Outside, Grid.blit(&grid.visible, &zero, &.{invalid}));
}

fn randomBox(r: std.Random) Box {
    return .{
        .x = r.intRangeLessThan(i32, -4, width + 2),
        .y = r.intRangeLessThan(i32, -4, height + 2),
        .w = r.intRangeAtMost(i32, 1, 8),
        .h = r.intRangeAtMost(i32, 1, 6),
    };
}

pub fn exercise(model: anytype, count: usize, seed: u64, steps: usize) !usize {
    var grid: Grid = .{};
    var stream = std.Random.DefaultPrng.init(seed);
    const r = stream.random();
    var updates: [49]Box = undefined;
    var previous: usize = 0;
    for (0..steps) |i| {
        if (i % 313 == 0 or r.uintLessThan(u32, 109) == 0) {
            grid.rebuild();
            model.rebuild(count, width, height);
        }
        const n = if (i % 113 == 0) updates.len else r.uintLessThan(usize, 5);
        for (updates[0..n]) |*box| box.* = randomBox(r);
        if (n != 0 and i % 197 == 0) updates[0] = span;
        grid.write(updates[0..n]);
        model.update(updates[0..n]);
        if (r.uintLessThan(u8, 13) == 0) continue;
        const at = if (i % 7 == 0) previous else r.uintLessThan(usize, count);
        previous = at;
        const plan: Patch = model.prepare(at);
        const ok = r.uintLessThan(u8, 7) != 0;
        try grid.submit(at, plan, ok);
        model.finish(at, ok);
    }
    return grid.copied;
}

pub fn flip(model: anytype, count: usize, physical: usize) !void {
    var grid: Grid = .{};
    var slot: usize = 0;
    for (0..513) |i| {
        if (i % 173 == 0) {
            grid.rebuild();
            model.rebuild(count, width, height);
        }
        const x: i32 = @intCast((i * 13) % (width - 1));
        const y: i32 = @intCast((i * 7) % height);
        const dirty = [_]Box{.{ .x = x, .y = y, .w = 2, .h = 1 }};
        grid.write(&dirty);
        model.update(&dirty);
        if (i % 31 == 0) continue;
        const plan = model.prepare(0);
        const ok = i % 71 != 0;
        try grid.submit(slot, plan, ok);
        model.finish(0, ok);
        if (ok or i % 2 == 0) slot = (slot + 1) % physical;
    }
    try testing.expect(grid.copied < stride * 128);
}

const Full = struct {
    fn rebuild(_: Full, _: usize, _: u32, _: u32) void {}
    fn update(_: Full, _: []const Box) void {}
    fn prepare(_: Full, _: usize) Patch {
        return .{ .copies = &.{span}, .hints = &.{span} };
    }
    fn finish(_: Full, _: usize, _: bool) void {}
};

test "complete copying is an independent reference over random failures and rotation" {
    for ([_]usize{ 2, 3, 4, 8 }) |count| {
        const pixels = try exercise(Full{}, count, 0x0000_4f66_631a_0000 + count, 8192);
        try testing.expect(pixels > stride * 4096);
    }
}
