// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const profile = @import("profile.zig");
const Io = std.Io;
const ns = std.time.ns_per_s;
const Pixel = [4]u8;
const clear: zui.Color = @splat(0);
const scales = [_]f32{ 1, 1.25, 1.5, 2 };

fn stamp(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

fn spot(probe: anytype, x: f32, y: f32) Pixel {
    const s = probe.host.size;
    const col: usize = @intFromFloat(x * s.scale);
    const row: usize = @intFromFloat(y * s.scale);
    return probe.snapshot[(row * s.width + col) * 4 ..][0..4].*;
}

fn colors(scene: *zui.Scene, changed: bool) void {
    const shades = [_]zui.Color{
        .{ 1, 0, 0, 1 },
        .{ 0, 1, 0, 0.5 },
        .{ 0, 0, 1, 0.25 },
        .{ 1, 1, 1, 1 },
    };
    scene.begin();
    const left: f32 = if (changed) 64 else 32;
    for (shades, 0..) |shade, i| {
        const x = @as(f32, @floatFromInt(i)) * 96 + left;
        scene.item(@intCast(i + 1), .{ .box = .{
            .rect = .{ .x = x, .y = 32, .w = 80, .h = 144 },
            .radii = @splat(16),
            .fill = .{ .color = shade },
        } });
    }
    scene.end();
}

fn verify(probe: anytype, alpha: bool, changed: bool) !void {
    const k: u8 = if (alpha) 0 else 255;
    const expected = [_]Pixel{
        .{ 0, 0, 255, 255 },
        .{ 0, 128, 0, @max(128, k) },
        .{ 64, 0, 0, @max(64, k) },
        .{ 255, 255, 255, 255 },
        .{ 0, 0, 0, k },
        .{ 0, 0, 0, k },
    };
    const dx: f32 = if (changed) 32 else 0;
    const xs = [_]f32{ 72 + dx, 168 + dx, 264 + dx, 360 + dx, 8, if (changed) 48 else 120 };
    for (xs, expected) |x, want| {
        const got = spot(probe, x, 100);
        if (!std.meta.eql(want, got)) {
            try probe.out.send("alpha_error,{d},{any},{any}", .{ x, want, got });
            return error.BadAlpha;
        }
    }
    const corner = spot(probe, 33 + dx, 33);
    if (!std.meta.eql(corner, expected[4])) return error.Unrounded;
}

fn wait(probe: anytype, seconds: u64, now: u64) !void {
    const io = probe.out.io;
    const start = stamp(io);
    var n: usize = 0;
    while (stamp(io) - start < seconds * ns) {
        try probe.host.pump();
        const result = probe.host.canvas.frame(now + stamp(io) - start, clear);
        if (result.drawn or result.more) return error.IdleWork;
        n += 1;
        try Io.sleep(io, .fromMilliseconds(100), .awake);
    }
    try probe.out.send("quiet,{d},{d}", .{ n, stamp(io) - start });
}

pub fn run(probe: anytype, cfg: anytype) !void {
    const cv = probe.host.canvas;
    if (cfg.rounds > scales.len or cfg.width < 960) return error.InvalidScale;
    const io = probe.out.io;
    const epoch = stamp(io);
    for (scales[0..cfg.rounds], 0..) |scale, index| {
        var size = probe.host.size;
        size.scale = scale;
        if (cv.size.scale != scale) try probe.host.resize(size);
        const round: u32 = @intCast(index);
        for (0..2) |tick| {
            try probe.host.pump();
            const start = stamp(io);
            const old = profile.start();
            const when = ns + start - epoch;
            colors(cv.scene(0), tick == 1);
            var sample = try probe.submit(.{
                .kind = .sparse,
                .tick = @intCast(tick),
                .full = false,
                .now_ns = when,
                .old = old,
                .start = start,
                .background = clear,
            });
            sample.checksum = try probe.read(.sparse, @intCast(tick), round);
            try sample.save(probe.out, .sparse, round);
            try verify(probe, sample.clear, tick == 1);
            try probe.out.send("stage,{d},{d},{d},{d}", .{
                round, scale, tick, @intFromBool(sample.clear),
            });
            const hold = if (tick == 0 and index == 0) cfg.duration else cfg.warm;
            try wait(probe, hold, when);
        }
    }
    try probe.memory("stages", 0);
}
