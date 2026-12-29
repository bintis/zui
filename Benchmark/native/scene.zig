// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const Scene = zui.Scene;
const Color = zui.Color;
const Rect = zui.Rect;

pub const Case = enum {
    fixed,
    sparse,
    fragments,
    scroll,
    drag,
    glass,
    stream,
    layers,
    mixed,
    redraw,
};
pub const background: Color = .{ 0.035, 0.062, 0.098, 1 };
const ink: Color = .{ 0.83, 0.9, 0.96, 1 };
const sky: Color = .{ 0.29, 0.72, 1, 1 };
const teal: Color = .{ 0.08, 0.78, 0.67, 1 };
const stops = [_]zui.Stop{
    .{ .position = 0, .color = .{ 0.06, 0.16, 0.25, 1 } },
    .{ .position = 0.5, .color = .{ 0.1, 0.23, 0.33, 1 } },
    .{ .position = 1, .color = .{ 0.02, 0.12, 0.16, 1 } },
};

fn f(v: anytype) f32 {
    return @floatFromInt(v);
}

fn r(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn box(s: *Scene, tag: u32, q: Rect, radius: f32, color: Color) void {
    s.item(tag, .{ .box = .{
        .rect = q,
        .fill = .{ .color = color },
        .radii = @splat(radius),
    } });
}

pub const Fixture = struct {
    mono: u32,
    colored: u32,
    pixels: [160 * 96 * 4]u8 = undefined,

    pub fn open(c: *zui.Canvas) !Fixture {
        const mono = c.atlas.glyphPage(false) orelse return error.Glyph;
        const colored = c.atlas.glyphPage(true) orelse return error.Glyph;
        var masks: [16 * 40]u8 = @splat(0);
        var colors: [16 * 68]u8 = @splat(0);
        const bar = 8456;
        const glyphs = [2][16]u16{
            .{ 0, 256, 256, 256, 16376, bar, bar, bar, bar, 16376, bar, 256, 256, 256, 256, 0 },
            .{ 0, 256, 128, 0, 32764, 2064, 2080, 1088, 640, 256, 640, 1056, 2064, 4104, 8196, 0 },
        };
        for (0..16) |y| for (0..16) |x| {
            for (glyphs, 0..) |mask, index| {
                const bit = (mask[y] >> @as(u4, @intCast(15 - x))) & 1;
                masks[y * 40 + index * 16 + x] = if (bit == 1) 255 else 0;
            }
            const off = y * 68 + x * 4;
            const dx = f(x) - 7.5;
            const dy = f(y) - 7.5;
            if (dx * dx + dy * dy < 56) {
                colors[off..][0..4].* = .{ 255, @intCast(x * 9 + 76), 58, 255 };
            }
        };
        c.atlas.glyphUpdate(mono, 1, 1, 32, 16, &masks, 40);
        c.atlas.glyphUpdate(colored, 1, 1, 16, 16, &colors, 68);
        var result = Fixture{ .mono = mono, .colored = colored };
        for (0..96) |y| for (0..160) |x| {
            const offset = (y * 160 + x) * 4;
            result.pixels[offset..][0..4].* = .{
                @intCast(x + 32), @intCast(y * 2), @intCast(x ^ y), 255,
            };
        };
        try c.atlas.picture("photo", result.source());
        try c.updateStream("video", result.source());
        try c.pictureFullRes("full", result.source(), .{});
        return result;
    }

    fn source(self: *const Fixture) zui.Pixels {
        return .{ .format = .rgba8, .width = 160, .height = 96, .bytes = &self.pixels };
    }

    pub fn close(self: *Fixture, c: *zui.Canvas) void {
        c.atlas.glyphDrop(self.mono);
        c.atlas.glyphDrop(self.colored);
        for ([_][]const u8{ "photo", "video", "full" }) |key| c.dropPicture(key);
    }

    fn caption(self: *const Fixture, s: *Scene, x: f32, y: f32, n: usize) void {
        var quads: [36]zui.Quad = undefined;
        for (quads[0..n], 0..) |*quad, i| {
            quad.* = .{
                .dest = r(x + f(i) * 16, y, 16, 16),
                .source = r(1 + f(i % 2) * 16, 1, 16, 16),
            };
        }
        s.item(0, .{ .glyphs = .{ .page = self.mono, .quads = quads[0..n], .color = ink } });
        const dot = zui.Quad{ .dest = r(x - 24, y, 16, 16), .source = r(1, 1, 16, 16) };
        s.item(0, .{ .glyphs = .{ .page = self.colored, .quads = &.{dot}, .color = ink } });
    }

    pub fn build(self: *Fixture, c: *zui.Canvas, kind: Case, t: u32) !void {
        const w = f(c.size.width) / c.size.scale;
        const h = f(c.size.height) / c.size.scale;
        const alt = if (t & 1 == 0) sky else teal;
        if (t == 0) {
            const s = c.scene(0);
            s.begin();
            for ([_][]const u8{ "photo", "full", "video" }) |key| {
                _ = c.pictureUse(key) orelse return error.NoPicture;
            }
            const gradient = zui.Gradient{ .linear = .{ .angle_degrees = 20, .stops = &stops } };
            s.item(1, .{ .box = .{
                .rect = r(8, 8, w - 16, h - 16),
                .radii = .{ 20, 14, 6, 10 },
                .fill = .{ .gradient = gradient },
                .edge = .{ .width = 1, .color = sky },
            } });
            self.caption(s, 66, 34, 7);
            const path = [_]zui.Command{
                .{ .move = .{ 24, 96 } },
                .{ .line = .{ 60, 76 } },
                .{ .cubic = .{ .{ 97, 36 }, .{ 118, 110 }, .{ 140, 92 } } },
                .close,
            };
            s.item(2, .{ .path = .{
                .commands = &path,
                .fill = .{ .color = teal },
                .stroke = .{ .color = ink, .width = 1.5, .join = .round },
            } });
            s.item(3, .{ .picture = .{
                .key = "photo",
                .rect = r(24, 112, 132, 80),
                .fit = .cover,
                .radii = @splat(10),
                .fade = .{ 0, 0, 0.12, 0 },
            } });
            s.item(4, .{ .picture = .{
                .key = "full",
                .rect = r(24, 208, 132, 100),
                .fit = .contain,
                .flip_y = true,
            } });
            s.end();
        }
        if (t == 0 or kind == .scroll or kind == .mixed or kind == .redraw) {
            const s = c.scene(1);
            s.begin();
            const view = r(184, 70, w - 212, h - 100);
            s.push(10, .{ .clip = .{ .rect = view, .radius = 14 } });
            const step = if (t % 240 < 120) t % 120 else 240 - t % 240;
            const offset = step * 7;
            const rows = @as(u32, @intFromFloat(view.h / 44)) + 2;
            for (0..rows) |row| {
                const key = @as(u32, @intCast(row)) + offset / 44;
                const top = view.y + f(row) * 44 - f(offset % 44);
                const tone = 0.15 + f(key % 3) * 0.014;
                box(s, 100 + key, r(184, top, view.w, 42), 6, .{ 0.1, tone, 0.21, 1 });
                self.caption(s, 224, top + 12, 9 + key % 14);
                box(s, 0, r(w - 128, top + 12, 32 + f(key % 45), 12), 4, teal);
            }
            s.pop();
            s.end();
        }
        if (kind == .stream or kind == .mixed) {
            const row = t % 96;
            for (0..160) |x| self.pixels[(row * 160 + x) * 4] = @truncate(t);
            try c.updateStream("video", self.source());
            const s = c.scene(2);
            s.begin();
            _ = c.pictureUse("video") orelse return error.NoStream;
            const video = r(24, 320, 132, 80);
            s.item(22, .{ .picture = .{ .key = "video", .rect = video } });
            s.end();
            c.damage(video);
        } else if (t == 0) {
            c.scene(2).begin();
            c.scene(2).end();
        }
        if (kind == .fixed and t > 0) return;
        const s = c.scene(3);
        s.begin();
        if (kind == .sparse or kind == .mixed) {
            const away = (t / 2) % 2 != 0;
            const x: f32 = if (away) w - 176 else 214;
            box(s, 30, r(x, 16, 128, 40), 8, alt);
        } else if (kind == .fragments) {
            for (0..49) |i| {
                const x = 4 + f(i % 7) * ((w - 24) / 7);
                const y = 6 + f(i / 7) * ((h - 24) / 7);
                box(s, @intCast(31 + i), r(x, y, 9, 9), 2, alt);
            }
        }
        if (kind == .drag or kind == .mixed or kind == .redraw) {
            const x = 45 + f(t % 180) / 180 * (w - 315);
            const q = r(x, h * 0.47, 232, 120);
            s.item(32, .{ .shadow = .{
                .rect = q,
                .radii = @splat(12),
                .shadow = .{
                    .offset = .{ 0, 3 },
                    .color = .{ 0, 0, 0, 0.4 },
                    .blur = 8,
                    .spread = 1,
                },
            } });
            box(s, 33, q, 12, .{ 0.17, 0.35, 0.46, 0.85 });
            self.caption(s, x + 42, h * 0.47 + 28, 8);
        }
        if (kind == .glass or kind == .mixed or kind == .redraw) {
            const q = r(w - 314, 68, 260, 160);
            const glass = zui.Glass{
                .source = .frost,
                .tint = .{ 0.22, 0.4, 0.5, 0.35 },
                .blur = 14,
                .radii = @splat(14),
                .light = f(t % 70) / 70,
            };
            s.push(42, .{ .clip = .{ .rect = q, .radius = 14 }, .glass = &glass });
            box(s, 43, r(q.x + 12, q.y + 20, 35 + f(t % 170), 8), 3, alt);
            self.caption(s, q.x + 46, q.y + 54, 7);
            s.pop();
        }
        if (kind == .layers) {
            const outer = r(188, 62, 410, 330);
            s.push(51, .{
                .clip = .{ .rect = outer, .radius = 14 },
                .transform = .{ 1, 0, 0, 1, f(t % 20), 1 },
                .alpha = 0.9,
                .tone = .{ 0.83, 1.05 },
            });
            const inner = r(206, 80, 140, 128);
            s.push(52, .{ .clip = .{ .rect = inner }, .fade = .{ 6, 8, 6, 8 }, .blur = 3 });
            const radial = zui.Gradient{ .radial = .{
                .center = .{ 265, 140 },
                .radius = .{ 75, 75 },
                .stops = &stops,
            } };
            s.item(53, .{ .box = .{
                .rect = r(212, 84, 120, 110),
                .fill = .{ .gradient = radial },
            } });
            box(s, 54, r(226, 122, 83, 26), 3, alt);
            s.pop();
            const blur = zui.ProgressiveBlur{ .blur = 8, .radii = @splat(9) };
            s.push(55, .{ .clip = .{ .rect = r(358, 80, 170, 100) }, .progressive_blur = &blur });
            box(s, 56, r(370, 130, 80, 12), 5, alt);
            s.pop();
            const wave = zui.ThemeWave{
                .center = .{ 300, 218 },
                .radius = f(t % 124) + 40,
                .feather = 12,
            };
            s.push(57, .{ .clip = .{ .rect = r(215, 205, 160, 110) }, .theme_wave = &wave });
            box(s, 58, r(221, 212, 98, 30), 6, sky);
            s.pop();
            s.push(59, .{ .clip = .{ .rect = r(390, 190, 130, 110) }, .backdrop_blur = 5 });
            self.caption(s, 428, 210, 5);
            s.pop();
            s.pop();
        }
        s.end();
        if (kind == .redraw) c.damage(r(0, 0, w, h));
    }
};
