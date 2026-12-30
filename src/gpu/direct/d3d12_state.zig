// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const rest = 0;
pub const constants = 0x1;
pub const indices = 0x2;
pub const target = 0x4;
pub const depth_write = 0x10;
pub const depth_read = 0x20;
pub const shader = 0xc0;
pub const copy_to = 0x400;
pub const copy_from = 0x800;
pub const resolve_to = 0x1000;
pub const resolve_from = 0x2000;
pub const every_read = 0xac3;
const reads = every_read | depth_read;

pub fn isRead(state: u32) bool {
    return state != rest and state & reads == state;
}

pub fn holds(have: u32, want: u32) bool {
    return have == want or (isRead(want) and have & want == want);
}

pub const Span = struct { level: u32, levels: u32, layer: u32, layers: u32 };

pub const Parts = struct {
    whole: u32 = rest,
    each: []u32 = &.{},
    split: bool = false,

    pub fn drop(p: *Parts, gpa: Allocator) void {
        gpa.free(p.each);
        p.* = .{};
    }

    pub fn move(
        p: *Parts,
        gpa: Allocator,
        size: [2]u32,
        span: Span,
        want: u32,
        sink: anytype,
    ) Allocator.Error!void {
        const levels, const layers = size;
        const all = span.levels == levels and span.layers == layers;
        if (!p.split) {
            if (holds(p.whole, want)) return;
            if (all) {
                sink.turn(null, p.whole, want);
                p.whole = want;
                return;
            }
            if (p.each.len == 0) p.each = try gpa.alloc(u32, levels * layers);
            @memset(p.each, p.whole);
            p.split = true;
        }
        for (span.layer..span.layer + span.layers) |layer| {
            for (span.level..span.level + span.levels) |level| {
                const part: u32 = @intCast(layer * levels + level);
                const have = p.each[part];
                if (holds(have, want)) continue;
                sink.turn(part, have, want);
                p.each[part] = want;
            }
        }
        if (!all) return;
        p.whole = p.each[0];
        p.split = !std.mem.allEqual(u32, p.each, p.whole);
    }
};

pub const Places = struct {
    limit: u32,
    used: u32 = 0,
    spare: [kinds]std.ArrayList(u32) = @splat(.empty),

    const kinds = 8;
    pub const most = 1 << (kinds - 1);

    pub fn deinit(p: *Places, gpa: Allocator) void {
        for (&p.spare) |*list| list.deinit(gpa);
    }

    pub fn take(p: *Places, count: u32) ?u32 {
        const kind = std.math.log2_int_ceil(u32, count);
        if (p.spare[kind].pop()) |place| return place;
        const size = @as(u32, 1) << @intCast(kind);
        if (p.used + size > p.limit) return null;
        defer p.used += size;
        return p.used;
    }

    pub fn give(p: *Places, gpa: Allocator, place: u32, count: u32) void {
        const kind = std.math.log2_int_ceil(u32, count);
        p.spare[kind].append(gpa, place) catch {};
    }
};

const testing = std.testing;

const Seen = struct {
    turns: [16]struct { ?u32, u32, u32 } = undefined,
    count: usize = 0,

    fn turn(s: *Seen, part: ?u32, from: u32, to: u32) void {
        s.turns[s.count] = .{ part, from, to };
        s.count += 1;
    }
};

const whole: Span = .{ .level = 0, .levels = 3, .layer = 0, .layers = 2 };

test "an image of one state turns as a whole, and a held state gives no barrier" {
    var parts: Parts = .{};
    defer parts.drop(testing.allocator);
    var seen: Seen = .{};
    try parts.move(testing.allocator, .{ 3, 2 }, whole, shader, &seen);
    try parts.move(testing.allocator, .{ 3, 2 }, whole, shader, &seen);
    const one: Span = .{ .level = 1, .levels = 1, .layer = 1, .layers = 1 };
    try parts.move(testing.allocator, .{ 3, 2 }, one, 0x80, &seen);
    try testing.expectEqual(1, seen.count);
    try testing.expectEqual(null, seen.turns[0][0]);
    try testing.expect(!parts.split and parts.each.len == 0);
}

test "a level that is drawn from the level above it turns alone, then the image is whole again" {
    var parts: Parts = .{ .whole = copy_to };
    defer parts.drop(testing.allocator);
    var seen: Seen = .{};
    const above: Span = .{ .level = 0, .levels = 1, .layer = 1, .layers = 1 };
    const below: Span = .{ .level = 1, .levels = 1, .layer = 1, .layers = 1 };
    try parts.move(testing.allocator, .{ 3, 2 }, above, shader, &seen);
    try parts.move(testing.allocator, .{ 3, 2 }, below, target, &seen);
    try testing.expectEqual(2, seen.count);
    try testing.expectEqual(3, seen.turns[0][0].?);
    try testing.expectEqual(4, seen.turns[1][0].?);
    try testing.expect(parts.split);
    try parts.move(testing.allocator, .{ 3, 2 }, whole, shader, &seen);
    try testing.expectEqual(2 + 5, seen.count);
    try testing.expect(!parts.split and parts.whole == shader);
}

test "a depth that is tested and read at the same time holds both states" {
    try testing.expect(holds(depth_read | shader, shader));
    try testing.expect(holds(depth_read | shader, depth_read));
    try testing.expect(!holds(depth_write, depth_read));
    try testing.expect(!holds(shader, depth_read | shader));
    try testing.expect(!holds(every_read, rest));
}

test "a place that is given back goes to the next set of its size" {
    var places: Places = .{ .limit = 24 };
    defer places.deinit(testing.allocator);
    const first = places.take(5).?;
    const second = places.take(8).?;
    try testing.expect(first != second and first % 8 == 0 and second % 8 == 0);
    try testing.expectEqual(16, places.take(6).?);
    try testing.expectEqual(null, places.take(1));
    places.give(testing.allocator, first, 5);
    try testing.expectEqual(first, places.take(7).?);
}
