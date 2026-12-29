// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
pub const Push = extern struct {
    view: [2]f32,
    origin: [2]f32,
    scale: f32,
    now: f32,
    bases: [4]u32,
    instance_base: u32 = 0,
};

pub const Filter = extern struct {
    destination: [4]f32,
    edge_width: [4]f32,
    edge_box: [4]f32,
    spot: [4]f32,
    source: [4]f32 = .{ 0, 0, 1, 1 },
    filter_value: [4]f32,
    blur: [4]f32 = @splat(0),
    grain: f32 = 0,
};

pub const Record = enum { instances, transforms, clips, gradients, motions };
pub const strides = [5]u32{ 64, 32, 32, 96, 64 };

test "GPU parameter offsets and the shared instance stride stay stable" {
    const std = @import("std");
    try std.testing.expectEqual(40, @offsetOf(Push, "instance_base"));
    try std.testing.expectEqual(112, @offsetOf(Filter, "grain"));
    try std.testing.expectEqual(44, @sizeOf(Push));
    try std.testing.expectEqual(116, @sizeOf(Filter));
    try std.testing.expectEqual(64, strides[@backingInt(Record.instances)]);
}

pub const Pages = struct {
    marks: []u64,
    total: usize,
    at: usize,
    end: usize,

    pub fn pending(scene: anytype, first: u32, count: u32) Pages {
        const total = scene.now.instances.items.len;
        const stop = @min(@as(usize, first) + count, total);
        return .{
            .marks = scene.sent.items,
            .total = total,
            .at = first >> 8,
            .end = if (count == 0) 0 else (stop + 255) >> 8,
        };
    }

    fn written(p: Pages, index: usize) bool {
        return (p.marks[index >> 6] >> @intCast(index & 63)) & 1 != 0;
    }

    pub fn next(p: *Pages) ?[2]usize {
        while (p.at < p.end and p.written(p.at)) p.at += 1;
        if (p.at >= p.end) return null;
        var stop = p.at + 1;
        while (stop < p.end and !p.written(stop)) stop += 1;
        return .{ p.at << 8, @min(stop << 8, p.total) };
    }

    pub fn finish(p: *Pages, stop: usize) void {
        const last = (stop + 255) >> 8;
        while (p.at < last) : (p.at += 1) {
            p.marks[p.at >> 6] |= @as(u64, 1) << @intCast(p.at & 63);
        }
    }
};

test "a failed upload can retry the same unsent pages across a 64-bit word boundary" {
    const std = @import("std");
    var marks = [2]u64{ @as(u64, 1) << 62, 2 };
    var p = Pages{ .marks = &marks, .total = 16900, .at = 61, .end = 67 };
    try std.testing.expectEqual([2]usize{ 61 * 256, 62 * 256 }, p.next().?);
    try std.testing.expectEqual([2]usize{ 61 * 256, 62 * 256 }, p.next().?);
    p.finish(62 * 256);
    try std.testing.expectEqual([2]usize{ 63 * 256, 65 * 256 }, p.next().?);
    p.finish(65 * 256);
    try std.testing.expectEqual([2]usize{ 66 * 256, 16900 }, p.next().?);
    p.finish(16900);
    try std.testing.expectEqual(null, p.next());
    try std.testing.expectEqual(7, marks[1]);
}
