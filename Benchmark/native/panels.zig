// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const profile = @import("profile.zig");
const Kind = @import("scene.zig").Case;
const Rect = zui.Rect;
const Color = zui.Color;
const Scene = zui.Scene;
const Canvas = zui.Canvas;
const Io = std.Io;

const clear: Color = .{ 0, 0, 0, 0 };
const black: Color = .{ 0, 0, 0, 1 };
const white: Color = .{ 1, 1, 1, 1 };
const red: Color = .{ 1, 0, 0, 1 };
const green: Color = .{ 0, 1, 0, 1 };
const blue: Color = .{ 0, 0, 1, 1 };
const pomegranate: Color = .{ 0.97, 0.28, 0.35, 1 };
const sea: Color = .{ 0.17, 0.69, 0.63, 1 };
const tint: Color = .{ 0.07, 0.2, 0.34, 1 };
const stops = [_]zui.Stop{
    .{ .position = 0, .color = pomegranate },
    .{ .position = 0.27, .color = tint },
    .{ .position = 0.78, .color = sea },
    .{ .position = 1, .color = white },
};
const curve = zui.Curve{ .cubic = .{ 0.21, 0.22, 0.73, 1 } };

fn f(v: anytype) f32 {
    return @floatFromInt(v);
}

fn rect(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn box(s: *Scene, tag: u32, r: Rect, color: Color) void {
    s.item(tag, .{ .box = .{ .rect = r, .fill = .{ .color = color } } });
}

fn picture(s: *Scene, tag: u32, key: []const u8, r: Rect, flip: bool) void {
    s.item(tag, .{ .picture = .{ .key = key, .rect = r, .flip_y = flip } });
}

fn markers(cv: *Canvas, mono: u32) !void {
    var bytes: [48 * 20 * 4]u8 = undefined;
    for (0..20) |y| for (0..48) |x| {
        const at = (y * 48 + x) * 4;
        const data: [4]u8 = if (y < 10) .{ 255, 0, 0, 255 } else .{ 0, 255, 0, 255 };
        bytes[at..][0..4].* = data;
    };
    const p = zui.Pixels{ .width = 48, .height = 20, .format = .rgba8, .bytes = &bytes };
    try cv.atlas.picture("stripes", p);
    try cv.pictureFullRes("uncropped", p, .{});
    @memset(&bytes, 0);
    const zui_rows: [7]u16 = .{
        0b11111_10001_11111, 0b00001_10001_00100, 0b00010_10001_00100,
        0b00100_10001_00100, 0b01000_10001_00100, 0b10000_10001_00100,
        0b11111_01110_11111,
    };
    var glyph: [7 * 23]u8 = @splat(0);
    for (zui_rows, 0..) |row, y| for (0..15) |x| {
        const shift: u4 = @intCast(14 - x);
        if ((row >> shift) & 1 == 1) glyph[y * 23 + x + x / 5] = 255;
    };
    cv.atlas.glyphUpdate(mono, 2, 40, 17, 7, &glyph, 23);
    @memset(&glyph, 0);
}

fn banner(cv: *Canvas, mono: u32, colored: u32) !void {
    const s = cv.scene(0);
    s.begin();
    for ([_][]const u8{ "stripes", "uncropped" }) |name| {
        _ = cv.pictureUse(name) orelse return error.MissingBand;
    }
    box(s, 1, rect(4, 4, 463, 61), black);
    s.item(2, .{ .box = .{
        .rect = rect(8, 8, 48, 48),
        .radii = .{ 14, 0, 18, 5 },
        .fill = .{ .color = red },
        .edge = .{ .color = green, .width = 6 },
    } });
    picture(s, 3, "stripes", rect(64, 8, 48, 40), false);
    picture(s, 4, "uncropped", rect(120, 8, 48, 40), true);
    s.push(5, .{ .transform = .{ 1, 0, 0, 1, 176, 8 } });
    s.push(6, .{ .clip = .{ .rect = rect(0, 0, 44, 44), .radius = 18 } });
    box(s, 7, rect(-6, -6, 56, 56), blue);
    s.pop();
    s.pop();
    const hole = [_]zui.Command{
        .{ .move = .{ 232, 10 } }, .{ .line = .{ 280, 10 } },
        .{ .line = .{ 280, 54 } }, .{ .line = .{ 232, 54 } },
        .close,                    .{ .move = .{ 246, 22 } },
        .{ .line = .{ 266, 22 } }, .{ .line = .{ 266, 42 } },
        .{ .line = .{ 246, 42 } }, .close,
    };
    s.item(8, .{ .path = .{
        .id = 0x829d,
        .commands = &hole,
        .rule = .even_odd,
        .fill = .{ .color = white },
        .stroke = .{ .width = 2, .color = red, .join = .bevel, .cap = .square },
    } });
    const arc = [_]zui.Command{
        .{ .move = .{ 290, 30 } },
        .{ .arc = .{
            .center = .{ 308, 30 },
            .radius = 14,
            .from = std.math.pi,
            .to = std.math.pi * 2,
            .clockwise = true,
        } },
        .{ .cubic = .{ .{ 326, 40 }, .{ 311, 61 }, .{ 291, 49 } } },
    };
    s.item(9, .{ .path = .{
        .commands = &arc,
        .stroke = .{ .width = 3, .color = white, .join = .round, .cap = .round },
    } });
    const latin = zui.Quad{ .dest = rect(334, 10, 51, 21), .source = rect(2, 40, 17, 7) };
    s.item(10, .{ .glyphs = .{ .page = mono, .quads = &.{latin}, .color = white } });
    const han = zui.Quad{ .dest = rect(338, 38, 32, 16), .source = rect(1, 1, 32, 16) };
    s.item(11, .{ .glyphs = .{ .page = mono, .quads = &.{han}, .color = white } });
    const dot = zui.Quad{ .dest = rect(390, 14, 31, 31), .source = rect(1, 1, 16, 16) };
    s.item(12, .{ .glyphs = .{ .page = colored, .quads = &.{dot}, .color = red } });
    s.item(13, .{ .box = .{
        .rect = rect(432, 8, 28, 48),
        .fill = .{ .gradient = .{ .linear = .{ .angle_degrees = 45, .stops = &stops } } },
    } });
    box(s, 14, rect(4, 72, 463, 187), tint);
    for (0..18) |i| {
        const color = if (i % 2 == 1) sea else pomegranate;
        box(s, 0, rect(6 + f(i) * 25, 75, 14, 182), color);
    }
    s.end();
}

const Pixel = [4]u8;
const Control = struct { x: u32, y: u32, value: Pixel };
const R: Pixel = .{ 0, 0, 255, 255 };
const G: Pixel = .{ 0, 255, 0, 255 };
const B: Pixel = .{ 255, 0, 0, 255 };
const K: Pixel = .{ 0, 0, 0, 255 };
const W: Pixel = @splat(255);
const controls = [_]Control{
    .{ .x = 32, .y = 32, .value = R },
    .{ .x = 11, .y = 32, .value = G },
    .{ .x = 8, .y = 8, .value = K },
    .{ .x = 78, .y = 16, .value = R },
    .{ .x = 78, .y = 38, .value = G },
    .{ .x = 142, .y = 16, .value = G },
    .{ .x = 142, .y = 38, .value = R },
    .{ .x = 197, .y = 30, .value = B },
    .{ .x = 178, .y = 10, .value = K },
    .{ .x = 238, .y = 30, .value = W },
    .{ .x = 257, .y = 30, .value = K },
};

fn pixel(probe: anytype, x: u32, y: u32) Pixel {
    const size = probe.host.size;
    const dx: usize = @intFromFloat(f(x) * size.scale);
    const dy: usize = @intFromFloat(f(y) * size.scale);
    return probe.snapshot[(dy * size.width + dx) * 4 ..][0..4].*;
}

fn check(probe: anytype, transparent: bool, tick: u32) !void {
    for (controls) |p| {
        const got = pixel(probe, p.x, p.y);
        if (!std.meta.eql(got, p.value)) {
            try probe.out.send("expected,{d},{d},{d},{any},{any}", .{
                tick, p.x, p.y, p.value, got,
            });
            return error.ChannelMismatch;
        }
    }
    const background: Pixel = if (transparent) @splat(0) else K;
    if (!std.meta.eql(pixel(probe, 1, 1), background)) return error.WrongAlpha;
    const dot = pixel(probe, 405, 29);
    if (dot[0] != 58 or dot[2] != 255 or dot[3] != 255) return error.ColorGlyph;
}

fn list(cv: *Canvas, mono: u32, timing: u32) !void {
    const s = cv.scene(1);
    s.begin();
    const r = rect(18, 84, 393, 156);
    const t = timing % 116;
    const offset = switch (t) {
        0...46 => 7 * t,
        47...92 => (92 - t) * 7,
        93...98 => (t - 93) * 643,
        else => (116 - t) * 11,
    };
    const minor = timing % 31;
    const edit = t >= 34 and t < 69;
    if (timing == 17) {
        const bytes: [24 * 9 * 4]u8 = @splat(255);
        try cv.atlas.picture("delayed", .{
            .width = 24,
            .height = 9,
            .format = .rgba8,
            .bytes = &bytes,
        });
    }
    if (timing >= 17) _ = cv.pictureUse("delayed");
    s.push(101, .{ .clip = .{ .rect = r, .radius = 6 } });
    const base = offset / 24;
    for (0..9) |i| {
        const id = base + @as(u32, @intCast(i));
        const y = r.y + f(i) * 24 - f(offset % 24);
        const color = if (edit and id % 4 == 1) pomegranate else tint;
        s.push(200 + id, .{ .transform = .{ 1, 0, 0, 1, 0, y } });
        box(s, 500 + id, rect(r.x, 0, r.w, 23), color);
        const text = [_]zui.Quad{
            .{ .dest = rect(31, 4, 32, 16), .source = rect(1, 1, 32, 16) },
            .{ .dest = rect(69, 9, 17, 7), .source = rect(2, 40, 17, 7) },
        };
        s.item(800 + id, .{ .glyphs = .{ .page = mono, .quads = &text, .color = white } });
        box(s, 1100 + id, rect(104, 7, 60 + f(id % 73), 9), sea);
        if (id % 2 == 0) {
            picture(s, 1400 + id, "delayed", rect(295, 5, 24, 9), false);
        }
        s.pop();
    }
    s.push(102, .{ .clip = .{ .rect = rect(335, 102, 58, 130) } });
    const slide = f(offset % 193);
    box(s, 103, rect(345, 71 - slide, 27, 244), .{ 1, 1, 1, 0.67 });
    s.pop();
    s.pop();
    s.end();
    const overlay = cv.scene(3);
    overlay.begin();
    box(overlay, 104, rect(18, 77, 393, 11), white);
    box(overlay, 105, rect(413, 92 + f(offset % 109), 6, 24), black);
    if (minor < 13) {
        box(overlay, 106, rect(242, 127, 180, 80), .{ 0.03, 0.2, 0.35, 0.72 });
    }
    overlay.end();
}

fn moving(s: *Scene, t: u32, when: u64) !void {
    const travel = if (t % 90 < 45) t % 90 else 90 - t % 90;
    const x = f(travel) * 4.125;
    const close = zui.Motion{
        .property = .opacity,
        .duration_ms = 110,
        .to = .{ 0, 0 },
        .curve = .{ .decay = .{ .time_constant_ms = 44 } },
    };
    s.begin();
    s.push(501, .{ .clip = .{ .rect = rect(9, 78, 450, 164), .radius = 13 } });
    if (t % 33 < 21) {
        s.push(502, .{
            .exit = close,
            .alpha = 0.83,
            .transform = .{ 1, 0.1, -0.1, 1, x, 0.5 },
            .clip = .{ .rect = rect(39, 86, 209, 122), .radius = 10 },
        });
        s.item(503, .{ .picture = .{
            .key = "photo",
            .rect = rect(45, 90, 182, 102),
            .fit = .cover,
            .radii = .{ 1, 7, 24, 11 },
            .alpha = 0.7,
            .fade = .{ 13, 11, 7, 1 },
        } });
        s.pop();
    }
    const size = rect(215 + x, 141, 54, 56);
    const timing = zui.Ease{ .duration_ms = 80, .curve = curve };
    s.item(504, .{ .shadow = .{
        .rect = size,
        .radii = @splat(12),
        .shadow = .{
            .color = .{ 0, 0, 0, 0.8 },
            .offset = .{ 3, 2 },
            .spread = 2,
            .blur = 7 + f(t % 7),
        },
        .ease = timing,
    } });
    s.item(505, .{ .box = .{
        .rect = size,
        .radii = @splat(2 + f(t % 19)),
        .fill = .{ .color = if (t % 11 < 5) white else black },
        .edge = .{ .width = 1 + f(t % 5), .color = sea },
        .ease = timing,
    } });
    s.pop();
    s.end();
    if (t == 0 or t == 44) {
        try s.animate(501, .{
            .property = .tone,
            .duration_ms = 142,
            .alternate = true,
            .repeat = 2,
            .to = .{ 0.5, 1.25 },
            .curve = curve,
        }, when);
    }
}

fn glass(s: *Scene, t: u32) void {
    s.begin();
    for (0..4) |i| {
        const x = 12 + 108 * f(i);
        const r = rect(x, 92, 116, 125);
        const panes = [_]zui.GlassPane{
            .{ .rect = rect(x, 92, 68, 125), .radii = @splat(9) },
            .{ .rect = rect(x + 54, 113, 62, 77), .radii = @splat(16) },
        };
        const amount = f(t % 41) / 40;
        const g = zui.Glass{
            .source = switch (i) {
                0 => .frost,
                1 => .blur,
                2 => .sharp,
                else => .none,
            },
            .edge = if (i == 1) .clamp else .open,
            .profile = switch (i) {
                0 => .rim,
                2 => .radial,
                else => .snell,
            },
            .tint = .{ 0.18, 0.25, 0.5, 0.5 },
            .keep_alpha = i == 2,
            .radii = .{ 16, 8, 10, 1 },
            .blur = 12,
            .merge = if (i == 0) 0.4 else 0,
            .panes = if (i == 0) &panes else &.{},
            .bevel = 0.2,
            .light = amount,
            .studio = i == 1,
            .press = .{ 0.48, 0.52, 0.4, amount },
            .glow = .{ 0.1, 0.3, 0.7, 0.25 },
            .dispersion = if (i == 2) 0.3 else 0,
        };
        s.push(@intCast(600 + i), .{ .clip = .{ .rect = r, .radius = 8 }, .glass = &g });
        box(s, @intCast(610 + i), rect(x + 7, 131, 35 + f(t % 41), 8), white);
        s.pop();
    }
    s.end();
}

fn layers(s: *Scene, t: u32, when: u64) !void {
    s.begin();
    s.push(710, .{ .clip = .{ .rect = rect(12, 82, 420, 158), .radius = 18 } });
    for (0..3) |i| {
        const x = 15 + 111 * f(i);
        const r = rect(x, 89, 104, 143);
        s.push(@intCast(720 + i), .{
            .blur = if (i == 0) 1.5 else 6,
            .fade = .{ 11, 12, 13, 1 },
            .tone = .{ 0.7, 1.02 },
            .clip = .{ .rect = r },
        });
        const radial = zui.Gradient{ .radial = .{
            .center = .{ x + 41, 154 },
            .radius = .{ 42, 63 },
            .stops = &stops,
        } };
        s.item(@intCast(730 + i), .{ .box = .{
            .rect = rect(x + 3, 99, 92, 133),
            .fill = .{ .gradient = radial },
        } });
        s.pop();
    }
    const effect = zui.ProgressiveBlur{
        .blur = 16,
        .start = .{ 0.1, 0.1 },
        .end = .{ 0.85, 0.92 },
        .radii = @splat(8),
        .tint = .{ 0.18, 0.23, 0.45, 0.2 },
    };
    s.push(741, .{ .progressive_blur = &effect, .clip = .{ .rect = rect(280, 88, 134, 55) } });
    s.pop();
    const wave = zui.ThemeWave{
        .center = .{ 280, 158 },
        .radius = 8 + f(t % 85),
        .feather = 19,
        .invert = t % 63 >= 31,
        .radii = .{ 12, 8, 1, 13 },
    };
    s.push(742, .{ .theme_wave = &wave, .clip = .{ .rect = rect(240, 158, 142, 70) } });
    box(s, 743, rect(267, 166, 78, 31), white);
    s.pop();
    s.push(744, .{
        .backdrop_blur = 8,
        .clip = .{ .rect = rect(331, 139, 95, 78), .radius = 10 },
    });
    s.pop();
    s.pop();
    s.end();
    if (t == 0) {
        try s.animate(710, .{
            .property = .translation,
            .duration_ms = 195,
            .from = .{ 0, 0 },
            .to = .{ 16, 7 },
            .repeat = 2,
            .alternate = true,
            .curve = curve,
        }, when);
        try s.animate(722, .{
            .property = .opacity,
            .duration_ms = 300,
            .delay_ms = 50,
            .from = .{ 0.2, 0.2 },
            .to = .{ 1, 1 },
            .curve = .{ .spring = .{ .stiffness = 105, .damping = 16, .mass = 1 } },
        }, when);
    }
}

fn stream(cv: *Canvas, t: u32) !void {
    const width: usize = if (t % 23 < 11) 79 else 113;
    const height: usize = if (t % 23 < 11) 41 else 55;
    var data: [113 * 55 * 4]u8 = undefined;
    for (0..height) |y| for (0..width) |x| {
        const at = (y * width + x) * 4;
        data[at..][0..4].* = .{
            @intCast((t + x) % 185),
            @intCast(y * 3),
            @intCast((x ^ y) % 166),
            195,
        };
    };
    const p = zui.Pixels{
        .width = @intCast(width),
        .height = @intCast(height),
        .format = .rgba8,
        .bytes = data[0 .. width * height * 4],
    };
    const s = cv.scene(2);
    s.begin();
    try cv.updateStream("stream", p);
    try cv.atlas.picture("same", p);
    const view = rect(17, 83, 420, 152);
    cv.damage(view);
    _ = cv.pictureUse("stream") orelse return error.Stream;
    _ = cv.pictureUse("same") orelse return error.Same;
    picture(s, 801, "stream", rect(18, 94, 160, 82), true);
    s.item(802, .{ .picture = .{
        .key = "same",
        .rect = rect(220, 84, 191, 142),
        .fit = if (t % 13 < 8) .contain else .cover,
        .radii = .{ 0, 16, 19, 1 },
        .fade = .{ 3, 4, 11, 12 },
    } });
    s.end();
}

fn sparse(cv: *Canvas, t: u32) void {
    const s = cv.scene(2);
    s.diff = false;
    defer s.diff = true;
    const old = rect(17, 86, 53, 37);
    const new = rect(391, 209, 51, 31);
    cv.damage(old);
    cv.damage(new);
    s.begin();
    if (t % 4 < 2) {
        box(s, 900, old, if (t & 1 == 0) red else green);
    } else {
        box(s, 900, new, if (t & 1 == 0) white else black);
    }
    s.end();
}

fn fragments(s: *Scene, t: u32) void {
    s.begin();
    for (0..49) |i| {
        const x = 10 + f(i % 7) * 66 + f(t % 17) * 0.5;
        const y = 81 + f(i / 7) * 26;
        const tone = if ((i + t) % 2 == 0) white else black;
        box(s, @intCast(950 + i), rect(x, y, 9.5, 7.5), tone);
    }
    s.end();
}

fn score(probe: anytype, kind: Kind, i: u32, round: u32, full: bool) !void {
    try probe.host.pump();
    const cv = probe.host.canvas;
    probe.id += 1;
    const now = std.time.ns_per_s + probe.id * 8_333_333;
    const old = profile.start();
    const start: u64 = @intCast(Io.Clock.awake.now(probe.out.io).toNanoseconds());
    const mono = probe.fixture.mono;
    if (i == 0) {
        try banner(cv, mono, probe.fixture.colored);
        for (1..4) |j| {
            const s = cv.scene(@intCast(j));
            s.begin();
            s.end();
        }
    }
    const front = cv.scene(3);
    switch (kind) {
        .sparse => sparse(cv, i),
        .fragments => fragments(front, i),
        .scroll => try list(cv, mono, i),
        .drag => try moving(front, i, now),
        .stream => try stream(cv, i),
        .glass, .layers => {
            const s = cv.scene(1);
            s.begin();
            if (i % 75 > 25) {
                const x = 20 + f(i % 75 - 26) * 8.5;
                box(s, 77, rect(x, 84, 11, 156), white);
            }
            s.end();
            if (kind == .glass) glass(front, i) else try layers(front, i, now);
        },
        else => return error.InvalidBoard,
    }
    var sample = try probe.submit(.{
        .kind = kind,
        .tick = i,
        .full = full,
        .now_ns = now,
        .old = old,
        .start = start,
        .background = clear,
    });
    sample.checksum = try probe.read(kind, i, round);
    try sample.save(probe.out, kind, round);
    try check(probe, sample.clear, i);
}

pub fn run(probe: anytype, cfg: anytype) !void {
    const cv = probe.host.canvas;
    const scales = [_]f32{ 1, 1.25, 1.5, 2 };
    const cases = [_]Kind{ .sparse, .fragments, .scroll, .drag, .stream, .glass, .layers };
    if (cfg.width < 960 or cfg.height < 540) return error.TooSmall;
    if (cfg.rounds > scales.len) return error.InvalidScale;
    try markers(cv, probe.fixture.mono);
    defer for ([_][]const u8{
        "stripes", "uncropped", "delayed", "stream", "same",
    }) |name| cv.dropPicture(name);
    for (scales[0..cfg.rounds], 0..) |scale, round| {
        var target = probe.host.size;
        target.scale = scale;
        if (target.scale != cv.size.scale) try probe.host.resize(target);
        try probe.out.send("scale,{d},{d}", .{ round, scale });
        for (cases) |kind| {
            if (cfg.only) |only| if (kind != only) {
                probe.id += cfg.frames + 1;
                continue;
            };
            for (0..cfg.frames + 1) |i| {
                try score(probe, kind, @intCast(i), @intCast(round), cfg.mode == .board_full);
            }
            try probe.memory(@tagName(kind), @intCast(round));
            cv.dropPicture("delayed");
        }
    }
    try probe.memory("end", 0);
}
