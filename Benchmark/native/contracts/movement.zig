// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const t = std.testing;

pub const width = 19;
pub const height = 37;
const Row = [width]u32;
const Image = [height]Row;
const blank: Row = @splat(0);
const world = 677;
const start = (world - height) / 2;

pub const Range = struct {
    y: u16,
    count: u16,
};

pub const Segment = struct {
    screen: u16,
    ring: u16,
    count: u16,
};

pub const Input = struct {
    position: i32 = 0,
    revision: u32 = 1,
    identity: u32 = 1,
    edit: ?Range = null,
    exact: bool = true,
    available: bool = true,
};

pub const Patch = struct {
    write: []const Range,
    read: []const Segment,
};

const Grid = struct {
    rows: [world]u32 = @splat(0),
    ring: Image = @splat(blank),
    painted: usize = 0,

    fn generate(g: *Grid, event: Input) Image {
        const y0: usize = @intCast(start + event.position);
        if (event.edit) |edit| {
            for (g.rows[y0 + edit.y ..][0..edit.count]) |*version| version.* +%= 1;
        }
        var content: Image = undefined;
        for (&content, 0..) |*row, y| {
            const at = y + y0;
            for (row, 0..) |*pixel, x| {
                const place: u32 = @intCast(at * width + x);
                const version = event.revision *% 8191 +% event.identity;
                const channel = if (x % 3 == 0) g.rows[at] *% 701 else 0;
                pixel.* = place +% 1 +% channel +% version *% 2773;
                if (!event.exact) pixel.* ^= 0xe134_4321;
            }
        }
        return content;
    }

    fn render(g: *Grid, expected: *const Image, patch: Patch) !void {
        if (patch.read.len == 0 or patch.read.len > 2) return error.WrongSegments;
        var index: [height]u16 = @splat(height);
        var used: [height]bool = @splat(false);
        for (patch.read) |segment| {
            if (segment.count == 0 or segment.count > height) return error.InvalidSize;
            if (segment.screen > height - segment.count) return error.Outside;
            if (segment.ring > height - segment.count) return error.Outside;
            for (0..segment.count) |i| {
                const at = segment.screen + i;
                const texel = segment.ring + i;
                if (index[at] != height or used[texel]) return error.Duplicate;
                index[at] = @intCast(texel);
                used[texel] = true;
            }
        }
        for (index) |sample| if (sample == height) return error.Hole;
        var updated: [height]bool = @splat(false);
        for (patch.write) |band| {
            if (band.count == 0 or band.count > height) return error.InvalidSize;
            if (band.y > height - band.count) return error.Outside;
            for (band.y..band.y + band.count) |y| {
                if (updated[y]) return error.RepeatedPaint;
                updated[y] = true;
                g.ring[index[y]] = expected[y];
                g.painted += width;
            }
        }
        for (expected, index) |*row, texel| {
            if (!std.mem.eql(u32, row, &g.ring[texel])) return error.StaleRow;
        }
    }
};

const full = Range{ .y = 0, .count = height };
const front = Segment{ .screen = 0, .ring = 0, .count = height };
const entire = Patch{ .write = &.{full}, .read = &.{front} };

pub fn exercise(model: anytype, seed: u64, steps: usize) !usize {
    var stream = std.Random.DefaultPrng.init(seed);
    const rand = stream.random();
    var grid: Grid = .{};
    var event: Input = .{};
    for (0..steps) |i| {
        if (i % 151 == 0) {
            model.reset();
            grid.ring = @splat(blank);
        }
        if (i % 79 == 0) event.identity += 1;
        if (i % 137 == 0) event.revision += 1;
        const jump = rand.uintLessThan(u8, 31) == 0;
        const delta = if (jump)
            rand.intRangeAtMost(i32, -125, 129)
        else
            rand.intRangeAtMost(i32, -12, 12);
        event.position = std.math.clamp(event.position + delta, -start, start);
        event.available = rand.uintLessThan(u8, 23) != 0;
        event.exact = rand.uintLessThan(u8, 19) != 0;
        event.edit = null;
        if (rand.uintLessThan(u8, 5) == 0) {
            const y = rand.uintLessThan(u16, height);
            const n = rand.intRangeAtMost(u16, 1, height - y);
            event.edit = .{ .y = y, .count = n };
        }
        const reference = grid.generate(event);
        const proposal = model.prepare(event);
        if (proposal) |patch| {
            if (!event.available or !event.exact) return error.Ineligible;
            try grid.render(&reference, patch);
        } else {
            grid.painted += height * width;
            grid.ring = @splat(blank);
        }
        const ok = rand.uintLessThan(u8, 11) != 0;
        model.finish(ok);
    }
    return grid.painted;
}

const Reference = struct {
    fn reset(_: Reference) void {}
    fn prepare(_: Reference, event: Input) ?Patch {
        return if (event.available and event.exact) entire else null;
    }
    fn finish(_: Reference, _: bool) void {}
};

test "wrong rotation, exposed strip, or missed interior edit is visible" {
    var g: Grid = .{};
    const a = g.generate(.{});
    try g.render(&a, entire);
    const b = g.generate(.{ .position = 3, .edit = .{ .y = 4, .count = 1 } });
    const parts = [_]Segment{
        .{ .screen = 0, .ring = 3, .count = 34 },
        .{ .screen = 34, .ring = 0, .count = 3 },
    };
    const changed = [_]Range{ .{ .y = 34, .count = 3 }, .{ .y = 4, .count = 1 } };
    try t.expectError(error.StaleRow, g.render(&b, .{ .write = &.{}, .read = &parts }));
    try t.expectError(error.StaleRow, g.render(&b, .{ .write = changed[0..1], .read = &parts }));
    try g.render(&b, .{ .write = &changed, .read = &parts });
    try t.expectError(error.StaleRow, g.render(&b, .{ .write = &.{}, .read = &.{front} }));
}

test "a complete reference survives clipping, skipped commits, reversals and resets" {
    const n = try exercise(Reference{}, 0x4f66631a, 10_000);
    try t.expectEqual(10_000 * width * height, n);
}
