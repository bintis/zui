// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const areas = @import("damage.zig");
const zui = @import("root.zig");

pub const max_images = 8;
const memory = 8;
const invalid = std.math.maxInt(u8);

pub fn area(rects: []const zui.Box) u64 {
    var pixels: u64 = 0;
    for (rects) |r| pixels += @as(u64, r.w) * r.h;
    return pixels;
}

pub const Batch = struct {
    width: u32 = 0,
    height: u32 = 0,
    whole: bool = false,
    reason: zui.Fallback = .none,
    damage: [areas.limit]zui.Box = undefined,
    damaged: usize = 0,

    pub fn boxes(self: *const Batch) []const zui.Box {
        return self.damage[0..self.damaged];
    }

    pub fn clear(self: *Batch) void {
        self.damaged = 0;
        self.whole = false;
        self.reason = .none;
    }

    pub fn full(self: *Batch, why: zui.Fallback) void {
        self.whole = true;
        self.reason = why;
        self.damage[0] = .{ .x = 0, .y = 0, .w = self.width, .h = self.height };
        self.damaged = @intFromBool(self.width != 0 and self.height != 0);
    }

    fn copy(self: *Batch, other: *const Batch) void {
        self.width = other.width;
        self.height = other.height;
        self.whole = other.whole;
        self.damaged = other.damaged;
        self.reason = other.reason;
        @memcpy(self.damage[0..other.damaged], other.boxes());
    }

    pub fn append(self: *Batch, rects: []const zui.Box) void {
        if (self.whole) return;
        if (rects.len == self.damaged and rects.len > 1) {
            const seen = std.mem.sliceAsBytes(self.boxes());
            if (std.mem.eql(u8, seen, std.mem.sliceAsBytes(rects))) return;
        }
        const screen = zui.Region{ .w = @intCast(self.width), .h = @intCast(self.height) };
        for (rects) |r| {
            const box = screen.overlap(areas.boxOf(r));
            if (box.area() == 0) continue;
            if (self.damaged == areas.limit) {
                if (areas.covered(box, self.boxes())) continue;
                return self.full(.fragmented);
            }
            areas.admit(self, box, true);
        }
    }
};

pub const History = struct {
    count: usize = 0,
    ages: [max_images]u8 = @splat(invalid),
    accepted: [memory]Batch = undefined,
    next: usize = 0,
    pending: Batch = .{},
    repairs: Batch = .{},

    pub fn reset(self: *History, count: usize, width: u32, height: u32) void {
        self.count = @min(count, max_images);
        self.ages = @splat(invalid);
        self.next = 0;
        self.pending.width = width;
        self.pending.height = height;
        self.pending.full(.reset);
    }

    pub fn record(self: *History, whole: bool, rects: []const zui.Box) void {
        if (self.pending.whole) return;
        if (whole) return self.pending.full(.none);
        self.pending.append(rects);
    }

    pub fn valid(self: *const History, index: usize) bool {
        return index < self.count and self.ages[index] <= memory;
    }

    pub fn plan(self: *History, index: usize, partial: bool) *const Batch {
        const age = if (self.valid(index)) self.ages[index] else invalid;
        return self.collect(age, partial);
    }

    pub fn sequential(self: *History, partial: bool) *const Batch {
        return self.collect(if (self.count != 0) self.count else invalid, partial);
    }

    fn collect(self: *History, age: usize, partial: bool) *const Batch {
        const patch = &self.repairs;
        patch.copy(&self.pending);
        if (!partial) {
            patch.full(.disabled);
        } else if (!patch.whole) {
            if (age > memory) {
                patch.full(.invalid);
            } else {
                var at = self.next;
                for (0..age) |_| {
                    at = (at + memory - 1) % memory;
                    const old = &self.accepted[at];
                    if (old.whole) patch.full(old.reason) else patch.append(old.boxes());
                    if (patch.whole) break;
                }
            }
        }
        if (!patch.whole and patch.damaged != 0) {
            const pixels = @as(u64, patch.width) * patch.height;
            if (area(patch.boxes()) * 5 >= pixels * 4) patch.full(.area);
        }
        return patch;
    }

    pub fn finish(self: *History, index: usize, success: bool) void {
        if (!success) {
            if (index < self.count) self.ages[index] = invalid;
            return;
        }
        self.accepted[self.next].copy(&self.pending);
        self.next = (self.next + 1) % memory;
        for (self.ages[0..self.count]) |*age| age.* +|= 1;
        if (index < self.count) self.ages[index] = 0;
        self.pending.clear();
    }
};

test "repeated repairs stay unchanged and a moved rectangle remains visible" {
    var batch = Batch{ .width = 120, .height = 60 };
    var rects = [_]zui.Box{
        .{ .x = 4, .y = 10, .w = 20, .h = 14 },
        .{ .x = 42, .y = 6, .w = 18, .h = 25 },
    };
    batch.append(&rects);
    batch.append(&rects);
    try std.testing.expectEqualSlices(zui.Box, &rects, batch.boxes());
    rects[1].x = 88;
    batch.append(&rects);
    try std.testing.expectEqual(3, batch.damaged);
    try std.testing.expect(areas.covered(areas.boxOf(rects[1]), batch.boxes()));
}
