// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const capture = @import("capture.zig");
const Io = std.Io;
const ns = std.time.ns_per_s;
pub const black = zui.Color{ 0, 0, 0, 1 };

pub fn now(io: Io) i96 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

pub fn build(cv: *zui.Canvas, order: u32) void {
    const s = cv.scene(0);
    s.begin();
    for (0..2) |i| {
        const odd = order & 1 != 0;
        const red = (i == 0) == odd;
        const color: zui.Color = if (red) .{ 1, 0, 0, 1 } else .{ 0, 1, 0, 1 };
        s.item(@intCast(i + 1), .{ .box = .{
            .rect = .{ .x = if (i == 0) 10 else 552, .y = 12, .w = 70, .h = 60 },
            .fill = .{ .color = color },
        } });
    }
    s.end();
}

pub fn submit(host: anytype, io: Io, order: u32) !zui.Frame {
    const start = now(io);
    while (now(io) - start < 5 * ns) {
        try host.pump();
        const frame = host.canvas.frame((@as(u64, order) + 1) * ns, black);
        if (frame.drawn or !frame.more) return frame;
        try Io.sleep(io, .fromMicroseconds(500), .awake);
    }
    return error.SubmitTimeout;
}

pub fn read(host: anytype, io: Io, order: u32, pixels: []u8, full: bool) !void {
    const start = now(io);
    while (now(io) - start < 5 * ns) {
        if (try host.canvas.tapped()) |tap| {
            const w = host.size.width;
            try capture.replay(pixels, w, host.size.height, tap, full);
            const red = [4]u8{ 0, 0, 255, 255 };
            const green = [4]u8{ 0, 255, 0, 255 };
            const a = pixels[(32 * w + 40) * 4 ..][0..4].*;
            const b = pixels[(32 * w + 582) * 4 ..][0..4].*;
            const odd = order & 1 != 0;
            if (!std.meta.eql(a, if (odd) red else green)) return error.LostLeft;
            if (!std.meta.eql(b, if (odd) green else red)) return error.LostRight;
            return;
        }
        try host.pump();
        try Io.sleep(io, .fromMicroseconds(500), .awake);
    }
    return error.NoTap;
}

pub fn outside(p: anytype, current: []const u8, width: u32, height: u32) !u64 {
    if (p.hinted == 0) return 0;
    if (p.first) return error.InitialHint;
    var bad: u64 = 0;
    for (0..height) |y| {
        const base = y * width * 4;
        const old = p.previous[base..][0 .. width * 4];
        const new = current[base..][0 .. width * 4];
        if (std.mem.eql(u8, old, new)) continue;
        var left: usize = 0;
        while (left < width) {
            var stop: usize = width;
            var skip: usize = left;
            for (p.hints[0..p.hinted]) |item| {
                const row: u32 = @intCast(item.offset.y);
                if (y < row or y >= row + item.extent.height) continue;
                const col: u32 = @intCast(item.offset.x);
                if (col > left) stop = @min(stop, col) else {
                    skip = @max(skip, col + item.extent.width);
                }
            }
            if (skip > left) {
                left = skip;
                continue;
            }
            const range = new[left * 4 .. stop * 4];
            if (!std.mem.eql(u8, old[left * 4 .. stop * 4], range)) {
                for (left..stop) |x| {
                    const a = old[4 * x ..][0..4].*;
                    const b = new[4 * x ..][0..4].*;
                    bad += @intFromBool(!std.meta.eql(a, b));
                }
            }
            left = stop;
        }
    }
    return bad;
}
