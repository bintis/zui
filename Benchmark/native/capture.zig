// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Case = @import("scene.zig").Case;

pub const Capture = struct {
    prefix: []const u8,
    first: u32,
    last: u32,
    io: Io,

    pub fn save(
        self: Capture,
        kind: Case,
        tick: u32,
        round: u32,
        rects: []const zui.Box,
        bgra: []const u8,
    ) !void {
        if (tick < self.first or tick > self.last) return;
        const cwd = Io.Dir.cwd();
        var buf: [16384]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "{s}-{s}-{d}-{d}", .{
            self.prefix, @tagName(kind), round, tick,
        });
        const pixel = try std.fmt.bufPrint(buf[path.len..], ".bgra", .{});
        try cwd.writeFile(self.io, .{
            .sub_path = buf[0 .. path.len + pixel.len],
            .data = bgra,
        });
        const suffix = try std.fmt.bufPrint(buf[path.len..], ".rects", .{});
        const log = try cwd.createFile(self.io, buf[0 .. path.len + suffix.len], .{});
        defer log.close(self.io);
        for (rects) |rect| {
            var row: [128]u8 = undefined;
            const text = try std.fmt.bufPrint(&row, "{d},{d},{d},{d}\n", .{
                rect.x, rect.y, rect.w, rect.h,
            });
            try log.writeStreamingAll(self.io, text);
        }
    }
};

pub fn replay(
    pixels: []u8,
    width: usize,
    height: usize,
    tap: zui.Tap,
    require_full: bool,
) !void {
    if (pixels.len != width * height * 4) return error.BadSize;
    if (require_full) {
        if (tap.rects.len != 1) return error.MissingFull;
        const rect = tap.rects[0];
        if (rect.w != width or rect.h != height) return error.MissingFull;
    }
    var bytes: usize = 0;
    for (tap.rects) |rect| {
        if (rect.x < 0 or rect.y < 0) return error.BadOrigin;
        const x: usize = @intCast(rect.x);
        const y: usize = @intCast(rect.y);
        if (x + rect.w > width or y + rect.h > height) return error.BadExtent;
        const row: usize = rect.w * 4;
        if (row == 0 or rect.h == 0) return error.EmptyTap;
        for (0..rect.h) |line| {
            const off = ((y + line) * width + x) * 4;
            if (bytes + row > tap.pixels.len) return error.BadTap;
            @memcpy(pixels[off..][0..row], tap.pixels[bytes..][0..row]);
            bytes += row;
        }
    }
    if (bytes != tap.pixels.len or bytes == 0) return error.BadSize;
}

test "two packed rectangles reassemble without rewriting unrelated pixels" {
    const expect = std.testing.expectEqualSlices;
    var pixels: [16]u8 = @splat(5);
    var rects = [_]zui.Box{
        .{ .x = 1, .y = 0, .w = 1, .h = 1 },
        .{ .x = 0, .y = 1, .w = 1, .h = 1 },
    };
    const tap = zui.Tap{ .ns = 4, .rects = &rects, .pixels = &.{ 1, 2, 3, 4, 6, 7, 8, 9 } };
    const fail = std.testing.expectError;
    try fail(error.MissingFull, replay(&pixels, 2, 2, tap, true));
    try replay(&pixels, 2, 2, tap, false);
    try expect(u8, &.{ 5, 5, 5, 5, 1, 2, 3, 4, 6, 7, 8, 9, 5, 5, 5, 5 }, &pixels);
    rects[0].x = -1;
    try fail(error.BadOrigin, replay(&pixels, 2, 2, tap, false));
    rects[0].x = 2;
    try fail(error.BadExtent, replay(&pixels, 2, 2, tap, false));
    rects[0].x = 0;
    rects[1].w = 2;
    try fail(error.BadTap, replay(&pixels, 2, 2, tap, false));
}
