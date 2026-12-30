// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const profile = @import("profile.zig");
const Failing = std.testing.FailingAllocator;
const free = std.math.maxInt(usize);

fn paint(s: *zui.Scene, dense: bool) void {
    s.begin();
    s.push(100, .{ .clip = .{ .rect = .{ .w = 122, .h = 156 }, .radius = 5 } });
    const count: usize = if (dense) 72 else 1;
    const color: zui.Color = if (dense) .{ 1, 0, 0, 1 } else .{ 0, 0, 1, 1 };
    for (0..count) |i| {
        s.item(@intCast(i + 1), .{ .box = .{
            .rect = .{ .x = @floatFromInt(i), .w = 110, .h = 140 },
            .fill = .{ .color = color },
        } });
    }
    s.pop();
    s.end();
}

fn show(probe: anytype, tag: u32) !u64 {
    probe.id += 1;
    const t: u64 = @intCast(std.Io.Clock.awake.now(probe.out.io).toNanoseconds());
    if (tag == 1) {
        probe.host.canvas.damage(.{ .x = 11, .y = 11, .w = 3, .h = 3 });
    }
    var row = try probe.submit(.{
        .kind = .fixed,
        .tick = tag,
        .full = tag != 1,
        .old = profile.start(),
        .now_ns = std.time.ns_per_s + probe.id * 8_333_333,
        .start = t,
        .background = .{ 0, 0, 0, 1 },
    });
    row.checksum = try probe.read(.fixed, tag, 0);
    try row.save(probe.out, .fixed, 0);
    return row.checksum;
}

fn testBuild(probe: anytype, mem: *Failing, at: usize, standalone: bool) !bool {
    const host = probe.host;
    const original = host.canvas;
    const cv = try zui.Canvas.openShared(
        mem.allocator(),
        original.atlas,
        host.surface,
        host.size,
        .{ .present = .mailbox, .images = 3 },
    );
    defer cv.close();
    host.canvas = cv;
    defer host.canvas = original;
    if (try cv.tapped() != null) return error.UnexpectedTap;
    const s = cv.scene(0);
    paint(s, false);
    const blue = try show(probe, 0);
    mem.fail_index = mem.alloc_index + at;
    mem.resize_fail_index = mem.resize_index;
    if (standalone) {
        const motion = zui.Motion{
            .property = .opacity,
            .to = .{ 0, 0 },
            .duration_ms = 60,
            .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
        };
        if (s.animate(100, motion, 1_000_000_000)) |_| {
            return error.ExpectedAllocation;
        } else |err| {
            if (err != error.OutOfMemory) return err;
        }
    } else {
        paint(s, true);
    }
    const failed = mem.has_induced_failure;
    mem.fail_index = free;
    mem.resize_fail_index = free;
    const after = try show(probe, 1);
    paint(s, true);
    const red = try show(probe, 2);
    if (red == blue) return error.FailedRetry;
    if (standalone and after != blue) return error.MotionOnFailure;
    if (!failed and after != red) return error.Unstable;
    if (after != red and after != blue) return error.PartialBuild;
    if (failed and after == red) try probe.out.send("repaint,{d}", .{at});
    return failed;
}

pub fn run(probe: anytype) !void {
    const host = probe.host;
    const original = host.canvas;
    original.detach();
    const gpa = profile.heap;
    var bad = Failing.init(gpa, .{ .fail_index = 0 });
    if (zui.Canvas.openShared(
        bad.allocator(),
        original.atlas,
        host.surface,
        host.size,
        .{},
    )) |cv| {
        cv.close();
        return error.AllocationRequired;
    } else |err| {
        if (err != error.OutOfMemory) return err;
    }
    if (!bad.has_induced_failure or bad.freed_bytes != bad.allocated_bytes) {
        return error.LeakDuringOpen;
    }
    try probe.out.send("denied,open", .{});
    var hit: usize = 0;
    var ok = false;
    for (0..64) |i| {
        var test_heap = Failing.init(gpa, .{});
        const failed = try testBuild(probe, &test_heap, i -| 1, i == 0);
        const bytes = test_heap.allocated_bytes;
        try probe.out.send("allocation,{d},{d},{d},{d}", .{
            i, @intFromBool(failed), bytes, test_heap.freed_bytes,
        });
        if (bytes != test_heap.freed_bytes) return error.LeakDuringBuild;
        if (failed) {
            hit += 1;
            continue;
        }
        ok = true;
        break;
    }
    if (hit < 4 or !ok) return error.FailureCoverage;
    try original.attach(host.surface);
    const first = try probe.record(.mixed, 0, true);
    if (first.rectangles != 0) return error.ResumeAfterFailure;
    try probe.out.send("recovered,{d}", .{hit});
}
