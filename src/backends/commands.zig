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
