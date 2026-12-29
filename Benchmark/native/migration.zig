// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const profile = @import("profile.zig");
const Io = std.Io;
const Rect = zui.Rect;
const Scene = zui.Scene;
const Color = zui.Color;
const Bgra = [4]u8;
const R: Color = .{ 1, 0, 0, 1 };
const G: Color = .{ 0, 1, 0, 1 };
const B: Color = .{ 0, 0, 1, 1 };
const W: Color = @splat(1);
const black: Color = .{ 0, 0, 0, 1 };
const red: Bgra = .{ 0, 0, 255, 255 };
const green: Bgra = .{ 0, 255, 0, 255 };
const blue: Bgra = .{ 255, 0, 0, 255 };
const white: Bgra = @splat(255);
const dark: Bgra = .{ 0, 0, 0, 255 };
const shades = [_][3]u8{
    .{ 255, 0, 0 },
    .{ 241, 40, 51 },
    .{ 226, 56, 75 },
    .{ 212, 66, 93 },
    .{ 198, 73, 109 },
    .{ 184, 78, 123 },
    .{ 169, 81, 137 },
    .{ 155, 83, 150 },
    .{ 140, 83, 162 },
    .{ 126, 82, 174 },
    .{ 111, 80, 186 },
    .{ 96, 76, 198 },
    .{ 81, 71, 210 },
    .{ 65, 64, 221 },
    .{ 48, 54, 232 },
    .{ 29, 38, 244 },
    .{ 0, 0, 255 },
};

fn f(x: anytype) f32 {
    return @floatFromInt(x);
}

fn r(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn box(s: *Scene, tag: u32, pos: Rect, color: Color) void {
    s.item(tag, .{ .box = .{ .rect = pos, .fill = .{ .color = color } } });
}

fn prepare(c: *zui.Canvas, page: u32) !void {
    var glyphs: [8 * 39]u8 = @splat(192);
    const cover = [_]u8{ 0, 64, 128, 255 };
    for (0..8) |y| for (0..32) |x| {
        glyphs[39 * y + x] = cover[x / 8];
    };
    c.atlas.glyphUpdate(page, 16, 64, 32, 8, &glyphs, 39);
    @memset(&glyphs, 33);
    var quad: [64 * 32 * 4]u8 = @splat(255);
    for (0..32) |y| for (0..64) |x| {
        const at = (y * 64 + x) * 4;
        const rgb: [3]u8 = if (x < 16 or x >= 48)
            .{ 255, 0, 0 }
        else if (x < 32)
            .{ 0, 255, 0 }
        else
            .{ 0, 0, 255 };
        quad[at..][0..3].* = rgb;
    };
    try c.atlas.picture("source", .{
        .format = .rgba8,
        .width = 64,
        .height = 32,
        .bytes = &quad,
    });
    var wheel: [64 * 64 * 4]u8 = @splat(0);
    for (0..64) |y| for (0..64) |x| {
        const at = (y * 64 + x) * 4;
        const a = f(x) - 31.5;
        const b = f(y) - 31.5;
        const len = a * a + b * b;
        if (len > 31 * 31 or len < 23 * 23) continue;
        const k: usize = @intFromFloat(@round(16 * @abs(std.math.atan2(b, a)) / std.math.pi));
        wheel[at..][0..3].* = shades[k];
        wheel[at + 3] = 255;
    };
    try c.atlas.picture("wheel", .{
        .format = .rgba8,
        .width = 64,
        .height = 64,
        .bytes = &wheel,
    });
    @memset(&wheel, 0);
}

fn plates(c: *zui.Canvas, page: u32) !void {
    const s = c.scene(0);
    s.begin();
    for ([_][]const u8{ "source", "wheel" }) |key| {
        _ = c.pictureUse(key) orelse return error.MissingTexture;
    }
    box(s, 1, r(10, 10, 96, 3), R);
    box(s, 2, r(10, 13, 5, 49), G);
    box(s, 3, r(97, 13, 9, 49), B);
    box(s, 4, r(10, 62, 96, 11), W);
    for (0..6) |i| box(s, 0, r(16 + 14 * f(i), 35, 8, 3), W);
    const frame = [_]zui.Command{
        .{ .move = .{ 116, 10 } }, .{ .line = .{ 202, 10 } },
        .{ .line = .{ 202, 73 } }, .{ .line = .{ 116, 73 } },
        .close,                    .{ .move = .{ 130, 22 } },
        .{ .line = .{ 191, 22 } }, .{ .line = .{ 191, 61 } },
        .{ .line = .{ 130, 61 } }, .close,
    };
    box(s, 10, r(117, 12, 82, 59), G);
    s.item(11, .{ .path = .{
        .commands = &frame,
        .rule = .even_odd,
        .fill = .{ .color = W },
    } });
    s.push(20, .{ .clip = .{ .rect = r(216, 10, 64, 64) } });
    s.item(21, .{ .picture = .{ .key = "source", .rect = r(184, 10, 128, 64) } });
    s.pop();
    const coverage = zui.Quad{ .dest = r(300, 10, 128, 32), .source = r(16, 64, 32, 8) };
    s.item(22, .{ .glyphs = .{ .page = page, .quads = &.{coverage}, .color = W } });
    for (shades, 0..) |rgb, i| {
        box(s, 0, r(10 + f(i) * 10, 90, 10, 31), .{
            f(rgb[0]) / 255, f(rgb[1]) / 255, f(rgb[2]) / 255, 1,
        });
    }
    s.item(30, .{ .picture = .{ .key = "wheel", .rect = r(202, 84, 64, 64) } });
    box(s, 31, r(288, 89, 150, 62), W);
    s.push(32, .{ .clip = .{ .rect = r(288, 89, 150, 62) } });
    const edge = zui.Shadow{
        .offset = .{ 0, 0 },
        .color = black,
        .blur = 14,
        .spread = 0,
    };
    for ([_]Rect{ r(270, 64, 182, 25), r(270, 151, 182, 25) }) |q| {
        s.item(0, .{ .shadow = .{ .rect = q, .shadow = edge } });
    }
    s.pop();
    box(s, 90, r(250, 181, 150, 53), B);
    s.end();
}

fn overlay(c: *zui.Canvas, tick: u32, now: u64) !void {
    const s = c.scene(2);
    s.begin();
    s.push(100, .{ .clip = .{ .rect = r(8, 167, 198, 80) } });
    s.push(101, .{
        .transform = .{ 1, 0, 0, 1, 4, 3 },
        .clip = .{ .rect = r(8, 180, 48, 48), .radius = 16 },
    });
    box(s, 102, r(4, 176, 58, 58), G);
    s.pop();
    s.pop();
    box(s, 103, r(276, 188, 70, 35), R);
    s.end();
    if (tick == 0) try s.animate(101, .{
        .property = .translation,
        .from = .{ 0, 0 },
        .to = .{ 120, 0 },
        .duration_ms = 1000,
        .curve = .{ .cubic = .{ 0.25, 0.25, 0.75, 0.75 } },
    }, now);
    const top = c.scene(3);
    top.begin();
    if (tick % 20 < 10) box(top, 104, r(312, 190, 78, 38), W);
    box(top, 105, r(415, 200, 20, 20), if (tick % 2 == 0) R else B);
    top.end();
}

fn sample(probe: anytype, x: u32, y: u32) Bgra {
    const size = probe.host.size;
    const a: usize = @intFromFloat(f(x) * size.scale);
    const b: usize = @intFromFloat(f(y) * size.scale);
    return probe.snapshot[(a + b * size.width) * 4 ..][0..4].*;
}

fn exact(probe: anytype, x: u32, y: u32, value: Bgra) !void {
    const got = sample(probe, x, y);
    if (!std.meta.eql(got, value)) {
        try probe.out.send("wrong,{d},{d},{any},{any}", .{ x, y, value, got });
        return error.PrimitiveDifference;
    }
}

fn check(probe: anytype, tick: u32) !void {
    try exact(probe, 26, 11, red);
    try exact(probe, 12, 30, green);
    try exact(probe, 100, 30, blue);
    try exact(probe, 42, 66, white);
    try exact(probe, 19, 36, white);
    try exact(probe, 27, 36, dark);
    try exact(probe, 122, 35, white);
    try exact(probe, 155, 40, green);
    try exact(probe, 211, 40, dark);
    try exact(probe, 230, 40, green);
    try exact(probe, 263, 40, blue);
    try exact(probe, 283, 40, dark);
    for ([_]u8{ 0, 64, 128, 255 }, 0..) |v, i| {
        try exact(probe, @intCast(316 + 32 * i), 26, .{ v, v, v, 255 });
    }
    for (shades, 0..) |rgb, i| {
        try exact(probe, @intCast(15 + 10 * i), 102, .{ rgb[2], rgb[1], rgb[0], 255 });
    }
    try exact(probe, 234, 116, dark);
    try exact(probe, 261, 116, red);
    try exact(probe, 207, 116, blue);
    const edge = sample(probe, 355, 90);
    if (edge[0] == 0 or edge[0] == 255) return error.MissingInset;
    try exact(probe, 355, 120, white);
    try exact(probe, 355, 83, dark);
    try exact(probe, 265, 200, blue);
    try exact(probe, 292, 200, red);
    const top = tick % 20 < 10;
    try exact(probe, 323, 200, if (top) white else red);
    try exact(probe, 421, 205, if (tick % 2 == 0) red else blue);
    const x: u32 = @min(tick, 120);
    try exact(probe, x + 36, 207, green);
    try exact(probe, x + 13, 184, dark);
    if (x > 40) try exact(probe, 36, 207, dark);
    if (comptime @hasDecl(zui.Canvas, "hit")) {
        const cv = probe.host.canvas;
        const a = cv.hit(.{ f(x + 36), 207 }) orelse return error.AnimatedHit;
        if (a.scene != 2 or a.tag != 102 or a.group != 101) return error.HitOrder;
        if (cv.hit(.{ f(x + 13), 184 }) != null) return error.CornerHit;
        if (x > 40 and cv.hit(.{ 36, 207 }) != null) return error.StationaryHit;
        const b = cv.hit(.{ 323, 200 }) orelse return error.MissingHit;
        if (b.scene != @as(u8, if (top) 3 else 2)) return error.OverlayScene;
        if (b.tag != @as(u32, if (top) 104 else 103)) return error.OverlayTag;
    }
}

pub fn run(probe: anytype, cfg: anytype, all: bool) !void {
    const cv = probe.host.canvas;
    const scales = [_]f32{ 1, 1.25, 1.5, 2 };
    if (cfg.width < 960 or cfg.height < 540) return error.TooSmall;
    if (cfg.rounds > scales.len) return error.Scale;
    const mono = probe.fixture.mono;
    try prepare(cv, mono);
    defer cv.dropPicture("source");
    defer cv.dropPicture("wheel");
    if (!@hasDecl(zui.Canvas, "hit")) try probe.out.send("unverified,hit", .{});
    for (scales[0..cfg.rounds], 0..) |scale, round| {
        var size = probe.host.size;
        size.scale = scale;
        if (size.scale != cv.size.scale) try probe.host.resize(size);
        try probe.out.send("scale,{d},{d}", .{ round, scale });
        for (0..cfg.frames + 1) |i| {
            const tick: u32 = @intCast(i);
            const old = profile.start();
            try probe.host.pump();
            const start: u64 = @intCast(Io.Clock.awake.now(probe.out.io).toNanoseconds());
            probe.id += 1;
            const now = std.time.ns_per_s + probe.id * 8_333_333;
            if (tick == 0) try plates(cv, mono);
            try overlay(cv, tick, now);
            var row = try probe.submit(.{
                .kind = .mixed,
                .tick = tick,
                .full = all,
                .now_ns = now,
                .old = old,
                .start = start,
                .background = black,
            });
            row.checksum = try probe.read(.mixed, tick, @intCast(round));
            try row.save(probe.out, .mixed, @intCast(round));
            try check(probe, tick);
        }
        try probe.memory("mixed", @intCast(round));
    }
    try probe.memory("end", 0);
}
