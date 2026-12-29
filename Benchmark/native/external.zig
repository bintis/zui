// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
pub const first = [4]u8{ 49, 119, 240, 255 };
pub const second = [4]u8{ 227, 71, 106, 255 };

pub fn rejected(cv: *zui.Canvas, external: zui.ExternalTexture, expected: anyerror) !void {
    try refused(cv, external, false, expected);
}

pub fn refused(
    cv: *zui.Canvas,
    external: zui.ExternalTexture,
    comptime keyed: bool,
    expected: anyerror,
) !void {
    const prior = cv.atlas.pictureInfo("feed");
    const attempt = if (keyed)
        cv.importKeyed("feed", external, .{ .acquire = 19, .release = 23 })
    else
        cv.importExternal("feed", external);
    if (attempt) |_| {
        return error.AcceptedInvalidTexture;
    } else |err| if (err != expected) return err;
    if (!std.meta.eql(cv.atlas.pictureInfo("feed"), prior)) return error.ChangedOnError;
}

pub fn show(probe: anytype, kind: u8, i: usize, value: [4]u8) !void {
    const cv = probe.host.canvas;
    const io = probe.out.io;
    const area = zui.Rect{ .x = 32, .y = 20, .w = 48, .h = 32 };
    const clock = std.Io.Clock.awake;
    const s = cv.scene(0);
    s.begin();
    s.item(1, .{ .picture = .{ .key = "feed", .rect = area } });
    s.end();
    cv.damage(area);
    const begin = clock.now(io).toNanoseconds();
    while (true) {
        const frame = cv.frame(1_000_000_000 + 16_666_667 * i, .{ 0, 0, 0, 1 });
        if (frame.drawn) break;
        if (!frame.more or clock.now(io).toNanoseconds() - begin > 5_000_000_000) {
            return error.NotShown;
        }
        try probe.host.pump();
        try std.Io.sleep(io, .fromMilliseconds(1), .awake);
    }
    const hash = try probe.read(.fixed, @intCast(i), 0);
    const x = (36 * probe.host.size.width + 56) * 4;
    const actual = probe.snapshot[x..][0..4].*;
    try probe.out.send("external,{d},{d},{x},{x},{x}", .{
        kind, i, hash, @as(u32, @bitCast(value)), @as(u32, @bitCast(actual)),
    });
    if (!std.meta.eql(value, actual)) return error.WrongPixel;
}
