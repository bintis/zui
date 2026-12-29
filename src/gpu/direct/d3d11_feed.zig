// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const formats = @import("formats.zig");

pub const page_size = 4096;
pub const block_size = 256;
pub const Block = [block_size]u8;

pub const Span = struct {
    from: u64 = 0,
    to: u64 = 0,

    pub fn holds(a: Span, b: Span) bool {
        return a.from <= b.from and b.to <= a.to;
    }

    pub fn join(a: Span, b: Span) Span {
        if (b.from > a.to or a.from > b.to) return b;
        return .{ .from = @min(a.from, b.from), .to = @max(a.to, b.to) };
    }
};

pub const Stale = struct {
    written: []const u32,
    sent: []u32,
    at: usize = 0,

    const wide = 16;
    const Wide = @Vector(wide, u32);

    pub fn next(s: *Stale) ?[2]usize {
        const count = s.sent.len;
        while (s.at + wide <= count) : (s.at += wide) {
            const here: Wide = s.sent[s.at..][0..wide].*;
            const there: Wide = s.written[s.at..][0..wide].*;
            if (@reduce(.Or, here != there)) break;
        }
        while (s.at < count and s.sent[s.at] == s.written[s.at]) s.at += 1;
        if (s.at == count) return null;
        const first = s.at;
        while (s.at < count and s.sent[s.at] != s.written[s.at]) : (s.at += 1) {
            s.sent[s.at] = s.written[s.at];
        }
        return .{ first, s.at };
    }
};

pub const Ring = struct {
    room: u32 = 0,
    used: u32 = 0,

    pub const Place = struct { at: u32, fresh: bool };

    pub fn take(r: *Ring, count: u32) ?Place {
        if (count > r.room) return null;
        const fresh = r.used == 0 or count > r.room - r.used;
        const at = if (fresh) 0 else r.used;
        r.used = at + count;
        return .{ .at = at, .fresh = fresh };
    }
};

pub const Reach = struct {
    low: u32 = std.math.maxInt(u32),
    high: u32 = 0,

    pub fn add(reach: *Reach, at: u32) void {
        reach.low = @min(reach.low, at);
        reach.high = @max(reach.high, at + 1);
    }

    pub fn take(reach: *Reach) ?[2]u32 {
        if (reach.low >= reach.high) return null;
        const found = [2]u32{ reach.low, reach.high - reach.low };
        reach.* = .{};
        return found;
    }
};

pub const Sheet = struct {
    row: u32,
    pitch: u32,
    rows: u32,
    layer: u64,

    pub fn of(form: formats.Form, region: *const vk.VkBufferImageCopy) Sheet {
        const size = region.imageExtent;
        const long = if (region.bufferRowLength == 0) size.width else region.bufferRowLength;
        const tall = if (region.bufferImageHeight == 0) size.height else region.bufferImageHeight;
        const pitch = form.pitch(long);
        return .{
            .row = form.pitch(size.width),
            .pitch = pitch,
            .rows = form.rows(size.height),
            .layer = @as(u64, pitch) * form.rows(tall),
        };
    }

    pub fn length(s: Sheet) u64 {
        if (s.rows == 0) return 0;
        return @as(u64, s.pitch) * (s.rows - 1) + s.row;
    }
};

pub const Cut = struct {
    source: [4]f32,
    spot: [4]i32,

    pub fn of(region: *const vk.VkImageBlit, size: [2]u32) Cut {
        const from = [2][2]i32{
            .{ region.srcOffsets[0].x, region.srcOffsets[1].x },
            .{ region.srcOffsets[0].y, region.srcOffsets[1].y },
        };
        const to = [2][2]i32{
            .{ region.dstOffsets[0].x, region.dstOffsets[1].x },
            .{ region.dstOffsets[0].y, region.dstOffsets[1].y },
        };
        var cut: Cut = undefined;
        for (0..2) |axis| {
            const turned = to[axis][1] < to[axis][0];
            const near = from[axis][@intFromBool(turned)];
            const far = from[axis][@intFromBool(!turned)];
            const whole: f32 = @floatFromInt(size[axis]);
            cut.source[axis] = @as(f32, @floatFromInt(near)) / whole;
            cut.source[axis + 2] = @as(f32, @floatFromInt(far - near)) / whole;
            cut.spot[axis] = @min(to[axis][0], to[axis][1]);
            cut.spot[axis + 2] = @intCast(@abs(to[axis][1] - to[axis][0]));
        }
        return cut;
    }
};

pub fn isCopy(region: *const vk.VkImageBlit) bool {
    const from = region.srcOffsets;
    const to = region.dstOffsets;
    const wide = to[1].x - to[0].x;
    const high = to[1].y - to[0].y;
    if (wide <= 0 or high <= 0) return false;
    return from[1].x - from[0].x == wide and from[1].y - from[0].y == high;
}

pub fn nanoseconds(ticks: u64, frequency: u64) u64 {
    if (frequency == 0) return 0;
    return @truncate(@as(u128, ticks) * std.time.ns_per_s / frequency);
}

pub fn milliseconds(patience_ns: u64) u32 {
    const most = std.math.maxInt(u32);
    const whole = patience_ns / std.time.ns_per_ms;
    const rest = @intFromBool(patience_ns % std.time.ns_per_ms != 0);
    return @intCast(@min(whole + rest, most));
}

const testing = std.testing;

test "a page goes to its mirror one time after each write" {
    var written: [40]u32 = @splat(0);
    var sent: [40]u32 = @splat(0);
    var idle: Stale = .{ .written = &written, .sent = &sent };
    try testing.expectEqual(null, idle.next());
    for ([_]usize{ 3, 4, 5, 20, 39 }) |page| written[page] = 7;
    var first: Stale = .{ .written = &written, .sent = &sent };
    try testing.expectEqual([2]usize{ 3, 6 }, first.next().?);
    try testing.expectEqual([2]usize{ 20, 21 }, first.next().?);
    try testing.expectEqual([2]usize{ 39, 40 }, first.next().?);
    try testing.expectEqual(null, first.next());
    written[20] = 8;
    var second: Stale = .{ .written = &written, .sent = &sent };
    try testing.expectEqual([2]usize{ 20, 21 }, second.next().?);
    try testing.expectEqual(null, second.next());
}

test "two buffers in one memory each receive a page that both hold" {
    const written = [_]u32{ 5, 0 };
    var one: [2]u32 = @splat(0);
    var other: [2]u32 = @splat(0);
    for ([_]*[2]u32{ &one, &other }) |sent| {
        var stale: Stale = .{ .written = &written, .sent = sent };
        try testing.expectEqual([2]usize{ 0, 1 }, stale.next().?);
        try testing.expectEqual(null, stale.next());
    }
}

test "checked ranges that touch become one range and a far range takes the place" {
    const near: Span = .{ .from = 10, .to = 20 };
    const all = near.join(.{ .from = 20, .to = 30 });
    try testing.expectEqual(Span{ .from = 10, .to = 30 }, all);
    try testing.expect(all.holds(.{ .from = 12, .to = 30 }));
    try testing.expect(!all.holds(.{ .from = 12, .to = 31 }));
    const far: Span = .{ .from = 40, .to = 50 };
    try testing.expectEqual(far, near.join(far));
}

test "a ring starts new memory at its first use and when a load does not fit after the last" {
    var ring: Ring = .{ .room = 10 };
    try testing.expectEqual(Ring.Place{ .at = 0, .fresh = true }, ring.take(4).?);
    try testing.expectEqual(Ring.Place{ .at = 4, .fresh = false }, ring.take(6).?);
    try testing.expectEqual(Ring.Place{ .at = 0, .fresh = true }, ring.take(1).?);
    try testing.expectEqual(null, ring.take(11));
}

test "the reach of changed slots is given one time" {
    var reach: Reach = .{};
    try testing.expectEqual(null, reach.take());
    for ([_]u32{ 5, 3, 4 }) |slot| reach.add(slot);
    try testing.expectEqual([2]u32{ 3, 3 }, reach.take().?);
    try testing.expectEqual(null, reach.take());
}

test "a sheet uses the row length of the buffer and counts blocks" {
    const plain = formats.of(vk.VK_FORMAT_R8G8B8A8_UNORM).?;
    const wide: Sheet = .of(plain, &.{
        .bufferRowLength = 100,
        .imageExtent = .{ .width = 10, .height = 4, .depth = 1 },
    });
    try testing.expectEqual(Sheet{ .row = 40, .pitch = 400, .rows = 4, .layer = 1600 }, wide);
    try testing.expectEqual(1240, wide.length());
    const blocks = formats.of(vk.VK_FORMAT_BC7_UNORM_BLOCK).?;
    const small: Sheet = .of(blocks, &.{
        .imageExtent = .{ .width = 2, .height = 6, .depth = 1 },
    });
    try testing.expectEqual(Sheet{ .row = 16, .pitch = 16, .rows = 2, .layer = 32 }, small);
}

fn blitOf(from: [4]i32, to: [4]i32) vk.VkImageBlit {
    return .{
        .srcOffsets = .{ .{ .x = from[0], .y = from[1] }, .{ .x = from[2], .y = from[3], .z = 1 } },
        .dstOffsets = .{ .{ .x = to[0], .y = to[1] }, .{ .x = to[2], .y = to[3], .z = 1 } },
    };
}

test "a blit maps its source to the uv square and turns the source for a turned target" {
    const half: Cut = .of(&blitOf(.{ 0, 0, 8, 4 }, .{ 2, 1, 6, 3 }), .{ 16, 8 });
    try testing.expectEqual([4]f32{ 0, 0, 0.5, 0.5 }, half.source);
    try testing.expectEqual([4]i32{ 2, 1, 4, 2 }, half.spot);
    const turned: Cut = .of(&blitOf(.{ 0, 0, 8, 4 }, .{ 6, 1, 2, 3 }), .{ 16, 8 });
    try testing.expectEqual([4]f32{ 0.5, 0, -0.5, 0.5 }, turned.source);
    try testing.expectEqual([4]i32{ 2, 1, 4, 2 }, turned.spot);
}

test "a blit of the same size is a copy, a scaled or turned one is not" {
    try testing.expect(isCopy(&blitOf(.{ 0, 0, 8, 4 }, .{ 2, 1, 10, 5 })));
    try testing.expect(!isCopy(&blitOf(.{ 0, 0, 8, 4 }, .{ 0, 0, 4, 4 })));
    try testing.expect(!isCopy(&blitOf(.{ 8, 0, 0, 4 }, .{ 8, 0, 0, 4 })));
}

test "ticks become nanoseconds with no overflow and a short wait is not zero" {
    try testing.expectEqual(1500, nanoseconds(15, 10_000_000));
    const day: u64 = 86_400 * std.time.ns_per_s;
    try testing.expectEqual(day, nanoseconds(day, std.time.ns_per_s));
    try testing.expectEqual(0, nanoseconds(15, 0));
    try testing.expectEqual(1, milliseconds(1));
    try testing.expectEqual(16, milliseconds(16 * std.time.ns_per_ms));
    try testing.expectEqual(std.math.maxInt(u32), milliseconds(std.math.maxInt(u64)));
}
