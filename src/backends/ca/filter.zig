// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const model = @import("../../scene.zig");
const areas = @import("../../damage.zig");
const pixels = @import("pixels.zig");
const Plane = pixels.Plane;
const V = pixels.V;
const Point = pixels.Point;
const pair = pixels.pair;
const all = pixels.all;
const real = pixels.real;
const clamp = pixels.clamp;
const raster = @import("raster.zig");
const Pass = raster.Pass;
const shapes = @import("../layers.zig");
const glass = @import("../../glass.zig");
const Allocator = std.mem.Allocator;

pub const Scratch = struct {
    planes: std.ArrayList(Plane) = .empty,
    used: usize = 0,
    bytes: u64 = 0,

    pub fn trim(s: *Scratch, gpa: Allocator) void {
        for (s.planes.items) |*p| p.free(gpa);
        s.planes.deinit(gpa);
        s.* = .{};
    }

    pub fn obtain(s: *Scratch, c: anytype, w: u32, h: u32) !Plane {
        const amount = @as(u64, w) * h * 4;
        if (s.used == s.planes.items.len) try s.planes.append(c.gpa, .{});
        const p = &s.planes.items[s.used];
        if (p.data.len < amount) {
            const budget = @as(u64, c.target.width) * c.target.height * 32 + (16 << 20);
            s.bytes -= p.data.len;
            p.free(c.gpa);
            if (s.bytes + amount > budget) {
                for (s.planes.items[s.used + 1 ..]) |*idle| {
                    s.bytes -= idle.data.len;
                    idle.free(c.gpa);
                }
            }
            if (s.bytes + amount > budget) return error.OutOfMemory;
            p.* = try Plane.alloc(c.gpa, w, h, .bgra);
            c.target.session.metrics.new_surfaces +|= 1;
            s.bytes += amount;
        }
        s.used += 1;
        return .{ .data = p.data[0..amount], .width = w, .height = h, .pitch = w * 4 };
    }
};

pub const Layer = struct {
    image: Plane,
    soft: Plane = .{},
    mips: [glass.lens_levels - 1]Plane = @splat(.{}),
    box: [4]f32,
    down: u32 = 1,
    sheet_blend: bool = false,

    pub const span = shapes.span;
    pub const limit = shapes.limit;

    pub fn levels(l: *Layer, s: *Scratch, c: anytype) !void {
        var previous = l.image;
        for (&l.mips) |*next| {
            const w = @max(1, previous.width / 2);
            const h = @max(1, previous.height / 2);
            next.* = try s.obtain(c, w, h);
            resize(previous, previous.bounds(), next.*);
            previous = next.*;
            c.target.session.metrics.raster_pixels += @as(u64, w) * h;
        }
    }

    pub fn blur(l: *Layer, s: *Scratch, c: anytype, reach: f32, both: bool, shrink: u32) !void {
        const width = @max(1, l.image.width / shrink);
        const height = @max(1, l.image.height / shrink);
        l.soft = try s.obtain(c, width, height);
        const size = l.span();
        const sx = reach / (12 * real(size[0]));
        const sy = reach / (12 * real(size[1]));
        sweep(c, l.image, l.soft, .{ sx, 0 }, l.limit(l.image), l.sheet_blend);
        if (both) sweep(c, l.soft, l.image, .{ 0, sy }, l.limit(l.soft), l.sheet_blend);
    }
};

pub fn extend(image: Plane, w: u32, h: u32) void {
    std.debug.assert(w > 0 and h > 0 and w <= image.width and h <= image.height);
    std.debug.assert(image.format != .r8);
    if (image.width != w) {
        for (0..h) |y| {
            const last = image.read(w - 1, y);
            for (w..image.width) |x| image.write(x, y, last);
        }
    }
    if (h == image.height) return;
    const stride = image.pitch;
    const span = @as(usize, image.width) * 4;
    const last = image.data[(h - 1) * stride ..][0..span];
    for (h..image.height) |y| @memcpy(image.data[y * stride ..][0..span], last);
}

pub fn resize(src: Plane, box: zui.Region, dest: Plane) void {
    if (box.w == dest.width and box.h == dest.height) {
        return src.copy(box, dest, 0, 0);
    }
    const start = Point{ real(box.x), real(box.y) };
    const full = Point{ real(src.width), real(src.height) };
    const share = Point{ real(box.w), real(box.h) } / Point{ real(dest.width), real(dest.height) };
    for (0..dest.height) |y| {
        for (0..dest.width) |x| {
            const at = (Point{ real(x), real(y) } + pair(0.5)) * share;
            dest.write(x, y, pixels.quantize(src.sample((start + at) / full)));
        }
    }
}

pub const weights = blk: {
    var values: [25]f32 = undefined;
    var sum: f32 = 0;
    for (&values, 0..) |*v, i| {
        const d = real(i) - 12;
        v.* = @exp(-d * d / 72);
        sum += v.*;
    }
    for (&values) |*v| v.* /= sum;
    break :blk values;
};

fn filter(src: Plane, uv: Point, step: Point, most: Point) V {
    if (step[0] + step[1] <= 0) return src.sample(uv);
    var sum = pixels.zero;
    for (weights, 0..) |w, i| {
        const at = uv + step * pair(real(i) - 12);
        sum += src.sample(@min(most, at)) * all(w);
    }
    return sum;
}

fn spread(at: Point) V {
    const dot = at[0] * 0.06711056 + at[1] * 0.00583715;
    const start = all(dot) + V{ 0, 0.4, 0.8, 0 };
    const n = all(52.9829189) * (start - @floor(start));
    return (n - @floor(n) - all(0.5)) * V{ 1, 1, 1, 0 } * all(0.99 / 255.0);
}

fn sweep(c: anytype, src: Plane, dst: Plane, step: Point, most: Point, sheet: bool) void {
    const size = Point{ real(dst.width), real(dst.height) };
    for (0..dst.height) |y| {
        for (0..dst.width) |x| {
            const at = Point{ real(x) + 0.5, real(y) + 0.5 };
            var value = filter(src, at / size, step, most);
            if (sheet and step[1] > 0) {
                dst.blend(x, y, value, false, false);
            } else {
                if (!sheet) value += spread(at);
                const v = @min(all(value[3]), @max(value, pixels.zero));
                dst.write(x, y, pixels.quantize(v));
            }
        }
    }
    c.target.session.metrics.blur_passes += 1;
    c.target.session.metrics.raster_pixels += @as(u64, dst.width) * dst.height;
}

pub fn compose(
    c: anytype,
    pass: Pass,
    layer: Layer,
    radius: f32,
    fade: ?[4]f32,
    tone: [2]f32,
    alpha: f32,
    k: zui.Clip,
) void {
    const values = shapes.compose(c, pass, pass.area, layer, radius, fade, tone, alpha, k);
    const plan = values orelse return;
    const b = plan.cut;
    const source = if (radius > 0) layer.soft else layer.image;
    const params = plan.values;
    const spot = params.spot;
    const edge = params.edge_box;
    const corner = params.filter_value[3];
    const origin = Point{ edge[0], edge[1] };
    const size = Point{ edge[2], edge[3] };
    const map = raster.Map{
        .x = .{ 1, 0 },
        .y = .{ 0, 1 },
        .start = pair(0),
        .grain = pair(1),
        .size = size,
        .radii = all(corner),
    };
    const blur = params.blur;
    const x0: usize = @intCast(b.x);
    const y0: usize = @intCast(b.y);
    const x1: usize = @intCast(b.x + b.w);
    const y1: usize = @intCast(b.y + b.h);
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            const at = Point{ real(x) + 0.5, real(y) + 0.5 };
            const p = at - Point{ spot[0], spot[1] };
            const uv = @abs(p) * Point{ spot[2], spot[3] };
            const local = p - origin;
            var amount = raster.ramp(local, size, params.edge_width) * alpha;
            if (corner > 0) amount *= map.coverage(local, pass.direction(x, y), 1, 0);
            if (amount <= 0) continue;
            const v = filter(source, uv, .{ blur[0], blur[1] }, .{ blur[2], blur[3] });
            const value = pixels.tone(v, tone[0], tone[1]) * all(amount);
            pass.target.blend(x, y, value, false, false);
        }
    }
    c.target.session.metrics.raster_pixels += @intCast(b.area());
}

test "blur scratch stays bounded, reuses retained buffers and clips the softened layer" {
    const t = std.testing;
    const size = zui.Size{ .width = 24, .height = 16, .scale = 1 };
    var target = struct {
        width: u32 = 24,
        height: u32 = 16,
        session: @import("../../frame.zig").Session = .{},
    }{};
    const cv = .{ .size = size, .target = &target, .gpa = t.allocator };
    var scratch = Scratch{};
    defer scratch.trim(t.allocator);
    try t.expectError(error.OutOfMemory, scratch.obtain(cv, 8192, 8192));
    try t.expectEqual(0, scratch.bytes);
    for (0..2) |i| {
        scratch.used = 0;
        const src = try scratch.obtain(cv, 24, 16);
        const dst = try scratch.obtain(cv, 24, 16);
        var layer = Layer{ .image = src, .box = .{ 0, 0, 24, 16 } };
        src.clear(src.bounds(), pixels.zero);
        src.clear(.{ .x = 8, .w = 8, .h = 16 }, .{ 1, 0, 0, 1 });
        try layer.blur(&scratch, cv, 6, true, 1);
        try layer.levels(&scratch, cv);
        dst.clear(dst.bounds(), pixels.zero);
        const pass = Pass.init(dst, 0, 0, 1);
        const clip = zui.Clip{ .rect = .{ .x = 4, .w = 16, .h = 16 }, .radius = 2 };
        compose(cv, pass, layer, 0, null, .{ 1, 1 }, 0.5, clip);
        try t.expect(dst.read(8, 8)[0] > 0.20);
        try t.expect(dst.read(8, 8)[0] < 0.4);
        try t.expectEqual(pixels.zero, dst.read(3, 8));
        try t.expectEqual(5, target.session.metrics.new_surfaces);
        try t.expectEqual(2 * (i + 1), target.session.metrics.blur_passes);
    }
}

test "odd blur inputs extend the last valid row and column without touching row padding" {
    var raw: [60]u8 = @splat(0xab);
    const p = Plane{ .width = 4, .height = 3, .pitch = 20, .data = &raw };
    p.clear(.{ .w = 3, .h = 2 }, pixels.zero);
    p.write(2, 0, .{ 1, 0, 0, 1 });
    p.write(2, 1, .{ 0, 1, 0, 1 });
    extend(p, 3, 2);
    try std.testing.expectEqual(V{ 1, 0, 0, 1 }, p.read(3, 0));
    try std.testing.expectEqual(V{ 0, 1, 0, 1 }, p.read(3, 2));
    try std.testing.expectEqual(pixels.zero, p.read(1, 2));
    for (0..3) |row| try std.testing.expectEqual(0xab, raw[row * 20 + 16]);
}
