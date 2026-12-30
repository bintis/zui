// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const testing = std.testing;
const oracle = @import("oracle.zig");
const History = zui.Replay.History;

const Model = struct {
    history: History = .{},
    patches: [32]oracle.Box = undefined,
    visible: [32]oracle.Box = undefined,
    dxgi: bool,
    sequential: bool = false,

    fn convert(out: []oracle.Box, boxes: []const zui.Box) []const oracle.Box {
        for (boxes, 0..) |r, i| {
            out[i] = .{ .x = r.x, .y = r.y, .w = @intCast(r.w), .h = @intCast(r.h) };
        }
        return out[0..boxes.len];
    }

    pub fn rebuild(self: *Model, count: usize, w: u32, h: u32) void {
        self.history.reset(count, w, h);
    }

    pub fn update(self: *Model, changes: []const oracle.Box) void {
        var rects: [49]zui.Box = undefined;
        for (changes, 0..) |r, i| {
            rects[i] = .{ .x = r.x, .y = r.y, .w = @intCast(r.w), .h = @intCast(r.h) };
        }
        self.history.record(false, rects[0..changes.len]);
    }

    pub fn prepare(self: *Model, at: usize) oracle.Patch {
        const patch = if (self.sequential)
            self.history.sequential(true)
        else
            self.history.plan(at, true);
        const boxes = patch.boxes();
        const hints = if (self.dxgi) boxes else self.history.pending.boxes();
        return .{ .copies = convert(&self.patches, boxes), .hints = convert(&self.visible, hints) };
    }

    pub fn finish(self: *Model, at: usize, ok: bool) void {
        self.history.finish(at, ok);
        if (self.sequential and !ok) self.history.pending.full(.failed);
    }
};

test "arbitrary acquisitions and failures keep images and the final display current" {
    for ([_]bool{ false, true }) |dxgi| {
        var model: Model = .{ .dxgi = dxgi };
        for ([_]usize{ 2, 3, 4, 8 }) |count| {
            const seed = 0x0000_4f66_631a_0000 + count;
            const pixels = try oracle.exercise(&model, count, seed, 8192);
            try testing.expect(pixels < 47 * 29 * 4096);
        }
    }
}

test "a constant DXGI index can hide a full flip sequence and one extra surface" {
    var model: Model = .{ .dxgi = true, .sequential = true };
    for (2..9) |count| {
        for (1..count + 2) |physical| try oracle.flip(&model, count, physical);
    }
}

fn dot(x: i32) zui.Box {
    return .{ .x = x, .y = 1, .w = 4, .h = 2 };
}

fn start() History {
    var h: History = .{};
    h.reset(3, 1920, 1080);
    for (0..3) |i| {
        std.debug.assert(h.plan(i, true).whole);
        h.finish(i, true);
    }
    return h;
}

test "the third acquisition owes B and C while untouched image one owes A B C" {
    var h = start();
    h.record(false, &.{dot(40)});
    try testing.expectEqual(1, h.plan(0, true).damaged);
    h.finish(0, true);
    h.record(false, &.{dot(80)});
    try testing.expectEqual(2, h.plan(2, true).damaged);
    h.finish(2, true);
    h.record(false, &.{dot(120)});
    const bc = h.plan(0, true).boxes();
    try testing.expectEqual(2, bc.len);
    try testing.expectEqual(dot(120), bc[0]);
    try testing.expectEqual(dot(80), bc[1]);
    try testing.expectEqual(1, h.pending.damaged);
    h.finish(0, true);
    try testing.expectEqual(3, h.plan(1, true).damaged);
    h.finish(1, false);
    h.record(false, &.{ dot(140), dot(140) });
    try testing.expect(h.plan(1, true).whole);
    try testing.expectEqual(1, h.plan(0, true).damaged);
    try testing.expectEqual(1, h.pending.damaged);
    h.finish(0, true);
    try testing.expectEqual(0, h.plan(0, true).damaged);
}

test "disable, overflow, fragmentation and area limits all regenerate a complete image" {
    var h = start();
    try testing.expectEqual(.disabled, h.plan(0, false).reason);
    for (0..10) |_| h.finish(0, true);
    try testing.expectEqual(.invalid, h.plan(1, true).reason);
    for (0..33) |i| h.record(false, &.{dot(@intCast(i * 5))});
    try testing.expectEqual(.fragmented, h.plan(0, true).reason);
    h.finish(0, true);
    h.record(false, &.{.{ .x = 0, .y = 0, .w = 1600, .h = 1080 }});
    try testing.expectEqual(.area, h.plan(0, true).reason);
}

test "sparse rotation copies less than one percent even with dropped submissions" {
    var h = start();
    var copied: u64 = 0;
    const frames = 8192;
    for (0..frames) |i| {
        h.record(false, &.{dot(@intCast((i * 173) % 1800))});
        const patch = h.plan(i % 3, true);
        for (patch.boxes()) |r| copied += @as(u64, r.w) * r.h;
        h.finish(i % 3, i % 197 != 0);
    }
    try testing.expect(copied * 100 < 1920 * 1080 * frames);
}

test "a dense change can request a full repair without enlarging the window hint" {
    var h = start();
    const band = zui.Box{ .x = 100, .y = 0, .w = 1600, .h = 1080 };
    h.record(false, &.{band});
    const patch = h.plan(0, true);
    try testing.expect(patch.whole);
    try testing.expectEqual(.area, patch.reason);
    try testing.expect(!h.pending.whole);
    try testing.expectEqualSlices(zui.Box, &.{band}, h.pending.boxes());
    h.finish(0, true);
    h.record(false, &.{dot(0)});
    try testing.expectEqual(.area, h.plan(1, true).reason);
    try testing.expectEqualSlices(zui.Box, &.{dot(0)}, h.pending.boxes());
}

test "sequential copying keeps N prior updates and restarts on failure and resize" {
    var h: History = .{};
    for (2..9) |n| {
        h.reset(n, 800, 600);
        for (0..n + 1) |i| {
            h.record(false, &.{dot(@intCast(i * 20))});
            try testing.expect(h.sequential(true).whole);
            h.finish(0, true);
        }
        h.record(false, &.{dot(400)});
        try testing.expectEqual(.disabled, h.sequential(false).reason);
        const boxes = h.sequential(true).boxes();
        try testing.expectEqual(n + 1, boxes.len);
        try testing.expectEqual(dot(400), boxes[0]);
        for (boxes[1..], 0..) |r, i| try testing.expectEqual(dot(@intCast((n - i) * 20)), r);
        h.finish(0, false);
        h.pending.full(.failed);
        try testing.expectEqual(.failed, h.sequential(true).reason);
        h.finish(0, true);
        try testing.expect(h.sequential(true).whole);
        h.reset(n, 720, 540);
        try testing.expectEqual(.reset, h.sequential(true).reason);
        try testing.expectEqual(720, h.sequential(true).boxes()[0].w);
    }
}
