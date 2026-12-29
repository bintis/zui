// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");

pub const V = @Vector(4, f32);
pub const Point = @Vector(2, f32);
pub const Pixel = @Vector(4, u8);
pub const zero: V = @splat(0);
pub const Format = enum { r8, rgba, bgra };

pub inline fn all(a: f32) V {
    return @splat(a);
}

pub inline fn pair(a: f32) Point {
    return @splat(a);
}

pub inline fn real(i: anytype) f32 {
    return @floatFromInt(i);
}

pub inline fn clamp(x: f32) f32 {
    return @min(1, @max(0, x));
}

pub inline fn mix(a: V, b: V, t: f32) V {
    return a + (b - a) * all(t);
}

pub fn smooth(a: f32, b: f32, x: f32) f32 {
    if (a == b) return @floatFromInt(@intFromBool(x >= b));
    const t = clamp((x - a) / (b - a));
    return t * t * (3 - 2 * t);
}

pub inline fn premultiply(rgba: V) V {
    return rgba * V{ rgba[3], rgba[3], rgba[3], 1 };
}

pub fn unorm(rgba: u32) V {
    const parts: Pixel = @bitCast(rgba);
    return @as(V, @floatFromInt(parts)) * all(1.0 / 255.0);
}

pub inline fn tone(color: V, amount: f32, value: f32) V {
    if (amount == 1 and value == 1) return color;
    const light = @reduce(.Add, color * V{ 0.2126, 0.7152, 0.0722, 0 });
    var result = @min(all(color[3]), @max(zero, mix(all(light), color, amount) * all(value)));
    result[3] = color[3];
    return result;
}

pub inline fn swap(channels: anytype) @TypeOf(channels) {
    return .{ channels[2], channels[1], channels[0], channels[3] };
}

pub inline fn bytes(rgba: V) Pixel {
    return @intFromFloat(@round(@max(zero, @min(all(1), rgba)) * all(255)));
}

fn levels(src: V, fade: bool) V {
    const scaled = @floor(src * all(4096)) * all(255.0 / 4096.0);
    return if (fade) @round(scaled) else @ceil(scaled - all(0.5));
}

pub inline fn quantize(src: V) V {
    return levels(src, false) * all(1.0 / 255.0);
}

pub const Plane = struct {
    data: []u8 = &.{},
    pitch: usize = 0,
    width: u32 = 0,
    height: u32 = 0,
    format: Format = .bgra,

    pub fn alloc(gpa: std.mem.Allocator, w: u32, h: u32, format: Format) !Plane {
        if (w == 0 or h == 0 or @max(w, h) > 16384) return error.OutOfMemory;
        const pitch = @as(usize, w) * @as(usize, if (format == .r8) 1 else 4);
        const memory = try gpa.alloc(u8, pitch * h);
        return .{ .data = memory, .pitch = pitch, .width = w, .height = h, .format = format };
    }

    pub fn free(p: *Plane, gpa: std.mem.Allocator) void {
        gpa.free(p.data);
        p.* = .{};
    }

    pub fn bounds(p: Plane) zui.Region {
        return .{ .w = @intCast(p.width), .h = @intCast(p.height) };
    }

    pub fn clear(p: Plane, rect: zui.Region, rgba: V) void {
        const area = p.bounds().overlap(rect);
        if (area.area() == 0) return;
        const value = bytes(if (p.format == .bgra) swap(rgba) else rgba);
        const w: usize = @intCast(area.w);
        const x: usize = @intCast(area.x);
        const y: usize = @intCast(area.y);
        for (y..y + @as(usize, @intCast(area.h))) |row| {
            const at = row * p.pitch;
            if (p.format == .r8) {
                @memset(p.data[at + x ..][0..w], value[0]);
            } else {
                const dest = p.data[at + x * 4 ..][0 .. w * 4];
                @memset(std.mem.bytesAsSlice(u32, dest), @as(u32, @bitCast(value)));
            }
        }
    }

    pub fn read(p: Plane, x: usize, y: usize) V {
        if (p.format == .r8) return .{ real(p.data[y * p.pitch + x]) / 255, 0, 0, 1 };
        const raw: Pixel = p.data[y * p.pitch + 4 * x ..][0..4].*;
        const rgba = if (p.format == .bgra) swap(raw) else raw;
        return @as(V, @floatFromInt(rgba)) * all(1.0 / 255.0);
    }

    pub fn write(p: Plane, x: usize, y: usize, value: V) void {
        const color = bytes(if (p.format == .bgra) swap(value) else value);
        if (p.format == .r8) {
            p.data[y * p.pitch + x] = color[0];
        } else {
            p.data[y * p.pitch + 4 * x ..][0..4].* = color;
        }
    }

    pub fn blend(p: Plane, x: usize, y: usize, rgba: V, keep: bool, fade: bool) void {
        const src = levels(rgba, fade);
        if (src[3] <= 0 and !keep) return;
        if (p.format == .r8) return p.over(x, y, src * all(1.0 / 255.0), keep);
        const at = p.data[y * p.pitch + x * 4 ..][0..4];
        var value = if (p.format == .bgra) swap(src) else src;
        if (src[3] < 255 or keep) {
            const dest: V = @floatFromInt(@as(Pixel, at.*));
            value += dest * all((255 - src[3]) / 255);
            if (keep) value[3] = dest[3];
        }
        const result: Pixel = @intFromFloat(@round(@max(zero, @min(value, all(255)))));
        at.* = result;
    }

    pub fn over(p: Plane, x: usize, y: usize, src: V, keep_alpha: bool) void {
        if (src[3] <= 0 and !keep_alpha) return;
        if (src[3] >= 1 and !keep_alpha) return p.write(x, y, src);
        const dst = p.read(x, y);
        var value = src + dst * all(1 - src[3]);
        if (keep_alpha) value[3] = dst[3];
        p.write(x, y, value);
    }

    pub fn copy(src: Plane, area: zui.Region, dst: Plane, dx: i32, dy: i32) void {
        const into = zui.Region{ .x = dx, .y = dy, .w = area.w, .h = area.h };
        const cut = into.overlap(dst.bounds());
        const sx = area.x + cut.x - dx;
        const sy = area.y + cut.y - dy;
        if (cut.area() == 0) return;
        std.debug.assert(src.format == dst.format);
        std.debug.assert(sx >= 0 and sx + cut.w <= src.width);
        std.debug.assert(sy >= 0 and sy + cut.h <= src.height);
        const bpp: usize = if (src.format == .r8) 1 else 4;
        const row = @as(usize, @intCast(cut.w)) * bpp;
        const left = @as(usize, @intCast(sx)) * bpp;
        const right = @as(usize, @intCast(cut.x)) * bpp;
        for (0..@intCast(cut.h)) |i| {
            const src_y: usize = @intCast(sy);
            const dst_y: usize = @intCast(cut.y);
            const a = left + (src_y + i) * src.pitch;
            const b = right + (dst_y + i) * dst.pitch;
            @memcpy(dst.data[b..][0..row], src.data[a..][0..row]);
        }
    }

    pub fn sample(p: Plane, uv: Point) V {
        const size = Point{ real(p.width), real(p.height) };
        const texel = @round(uv * size * pair(256)) / pair(256);
        const value = p.interpolate(texel - pair(0.5), true);
        return @round(value * all(65536)) * all(1.0 / 65536.0);
    }

    pub fn linear(p: Plane, at: Point) V {
        return p.interpolate(at, false);
    }

    fn interpolate(p: Plane, at: Point, comptime fixed: bool) V {
        if (p.width == 0 or p.height == 0) return zero;
        const pos = @min(@max(at, pair(0)), Point{ real(p.width - 1), real(p.height - 1) });
        const x: usize = @intFromFloat(pos[0]);
        const y: usize = @intFromFloat(pos[1]);
        const next = @min(x + 1, p.width - 1);
        const row = @min(y + 1, p.height - 1);
        const fx = pos[0] - real(x);
        const fy = pos[1] - real(y);
        const a = p.read(x, y);
        const b = p.read(next, y);
        if (fy == 0) return mix(a, b, fx);
        const c = p.read(x, row);
        if (fx == 0) return mix(a, c, fy);
        const d = p.read(next, row);
        if (!fixed) return mix(mix(a, b, fx), mix(c, d, fx), fy);
        const xy = @round(fx * fy * 256) / 256;
        const high = a * all(1 - fx - fy + xy) + b * all(fx - xy);
        return high + c * all(fy - xy) + d * all(xy);
    }
};

test "premultiplied BGRA storage, clipped copies and interpolation preserve row padding" {
    var raw: [28]u8 = @splat(0xcd);
    var more: [28]u8 = @splat(0);
    const p = Plane{ .data = &raw, .pitch = 14, .width = 3, .height = 2 };
    const q = Plane{ .data = &more, .pitch = 14, .width = 3, .height = 2 };
    p.clear(p.bounds(), .{ 0, 0, 1, 1 });
    p.over(1, 1, .{ 0.5, 0, 0, 0.5 }, false);
    const expected = [_]u8{ 128, 0, 128, 255 };
    try std.testing.expectEqualSlices(u8, &expected, raw[18..22]);
    try std.testing.expectEqual(0xcd, raw[12]);
    p.copy(p.bounds(), q, -1, 0);
    try std.testing.expectEqualSlices(u8, &expected, more[14..18]);
    try std.testing.expectEqual(0, more[26]);
    const v = p.linear(.{ 0.5, 1 });
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), v[0], 0.002);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), v[2], 0.002);
}

test "bilinear weights on the subtexel grid preserve constant texels and diagonal coverage" {
    const t = std.testing;
    var raw = [_]u8{ 0, 0, 0, 255 };
    const p = Plane{ .data = &raw, .width = 2, .height = 2, .pitch = 2, .format = .r8 };
    const at = Point{ 85.0 / 256.0, 86.0 / 256.0 };
    const uv = (at + pair(0.5)) * pair(0.5);
    try t.expectEqual(29.0 / 256.0, p.sample(uv)[0]);
    try t.expectEqual(28, bytes(p.linear(at))[0]);
    @memset(&raw, 255);
    for (0..257) |i| {
        const x = real(i) / 512;
        try t.expectEqual(1, p.sample(.{ 0.25 + x, 0.75 - x })[0]);
    }
}

test "source coverage, edge fades and preserved destination alpha use their own rounding" {
    var raw: [12]u8 = @splat(0);
    const p = Plane{ .width = 3, .height = 1, .pitch = 12, .data = &raw };
    const ink: V = .{ 0.5, 0, 0, 0.5 };
    p.blend(0, 0, ink, false, false);
    p.blend(1, 0, ink, false, true);
    p.write(2, 0, .{ 0, 0, 0.5, 0.75 });
    p.blend(2, 0, ink, true, false);
    const expected = [_]u8{ 0, 0, 127, 127, 0, 0, 128, 128, 64, 0, 127, 191 };
    try std.testing.expectEqualSlices(u8, &expected, &raw);
}
