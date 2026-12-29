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
const filter = @import("filter.zig");
const Layer = filter.Layer;
const Params = glass.GpuParams;
const length = raster.length;
const mix = pixels.mix;
const smooth = pixels.smooth;
const rgb = V{ 1, 1, 1, 0 };
const light = V{ 0.2126, 0.7152, 0.0722, 0 };
const Result = struct {
    color: V = pixels.zero,
    veil: f32 = 0,
};

fn xy(v: [4]f32) Point {
    return .{ v[0], v[1] };
}

fn zw(v: [4]f32) Point {
    return .{ v[2], v[3] };
}

fn pow(a: f32, b: f32) f32 {
    return std.math.pow(f32, a, b);
}

fn dot(a: Point, b: Point) f32 {
    return @reduce(.Add, a * b);
}

fn dist(at: Point, rect: [4]f32, radii: V) f32 {
    const half = zw(rect) * pair(0.5);
    return raster.rounded(at - xy(rect) - half, half, radii);
}

fn distance(g: *const Params, p: Point, expand: f32) f32 {
    if (g.meta[0] & 255 != 0) return dist(p, g.edge_box, g.pane_radii[0]);
    const radius: V = g.pane_radii[0];
    var d = dist(p, g.pane_rects[0], radius * all(expand));
    const k = g.optics_c[2];
    var i: usize = 1;
    while (i < g.meta[1]) : (i += 1) {
        const radii: V = g.pane_radii[i];
        const other = dist(p, g.pane_rects[i], radii * all(expand));
        const h = if (k <= 0.0001) 0 else @max(0, k - @abs(d - other)) / k;
        d = @min(d, other) - h * h * k * 0.25;
    }
    return d;
}

fn normal(g: *const Params, p: Point, expand: f32) Point {
    const dx = Point{ 0.5, 0 };
    const dy = Point{ 0, 0.5 };
    const v = Point{
        distance(g, p + dx, expand) - distance(g, p - dx, expand),
        distance(g, p + dy, expand) - distance(g, p - dy, expand),
    };
    return if (length(v) > 0.0001) v / pair(length(v)) else pair(0);
}

fn snell(depth: f32, bezel: f32) f32 {
    if (depth >= bezel or bezel < 0.0001) return 0;
    const u = 1 - @max(depth, 0) / bezel;
    const v = @max(1 - u * u * u * u, 0);
    const a = @sqrt(v * @sqrt(v));
    const b = u * u * u;
    const n = length(.{ a, b });
    if (n < 0.0001) return 0;
    const s = b / n;
    const c = a / n;
    const st = s / 1.5;
    const ct = @sqrt(@max(1 - st * st, 0));
    return (s * ct - c * st) / @max(c * ct + s * st, 0.0001) / 1.118034;
}

const Lens = struct {
    g: *const Params,
    src: *const Layer,
    texels: Plane,
    center: Point,
    half: Point,
    low: Point,
    high: Point,
    dims: Point,

    fn init(g: *const Params, l: *const Layer, plane: Plane) Lens {
        var lo = xy(g.pane_rects[0]);
        var hi = lo + zw(g.pane_rects[0]);
        var i: usize = 1;
        while (i < g.meta[1]) : (i += 1) {
            lo = @min(lo, xy(g.pane_rects[i]));
            hi = @max(hi, xy(g.pane_rects[i]) + zw(g.pane_rects[i]));
        }
        const dims = Point{ real(plane.width), real(plane.height) };
        var start = pair(0);
        var end = zw(g.tex_limit);
        if (g.meta[0] & (1 << 12) != 0) {
            const size = @max(zw(g.layer_box), pair(0.0001));
            const inset = pair(0.5) / dims;
            const first = (xy(g.edge_box) - xy(g.layer_box)) / size;
            start = @max(first + inset, pair(0));
            end = @max(@min(first + zw(g.edge_box) / size - inset, end), start);
        }
        return .{
            .g = g,
            .src = l,
            .texels = plane,
            .center = (lo + hi) * pair(0.5),
            .half = @max((hi - lo) * pair(0.5), pair(0.0001)),
            .low = start,
            .high = end,
            .dims = dims,
        };
    }

    fn read(l: *const Lens, q: Point, lod: f32) V {
        const box = l.g.layer_box;
        const uv = (q - xy(box)) / @max(zw(box), pair(0.0001));
        const room = if (lod > 0) 1.5 * @exp2(@min(@ceil(lod), 2)) - 0.5 else 0;
        const top = @max(l.high - pair(room) / l.dims, l.low);
        const at = @min(top, @max(uv, l.low));
        if (lod <= 0) return l.texels.sample(at);
        if (lod >= 2) return l.src.mips[1].sample(at);
        const mid = l.src.mips[0].sample(at);
        if (lod >= 1) return mix(mid, l.src.mips[1].sample(at), lod - 1);
        return mix(l.texels.sample(at), mid, lod);
    }

    fn column(l: *const Lens, q: Point, gap: f32) V {
        if (gap <= 0) return l.read(q, 0);
        var total = pixels.zero;
        for (filter.weights, 0..) |w, i| {
            const off = Point{ 0, gap * (real(i) - 12) };
            total += l.read(q + off, 0) * all(w);
        }
        return total;
    }

    fn through(l: *const Lens, p: Point, n: Point, depth: f32, height: f32) V {
        const g = l.g;
        const profile = (g.meta[0] >> 10) & 3;
        const band = g.optics_a[0];
        const bend = g.optics_a[1];
        const edge = 1 - smooth(0, band, depth);
        const shift = switch (profile) {
            0 => -n * pair(bend * snell(depth, band)),
            1 => -n * pair(bend * pow(edge, g.optics_d[0])),
            else => radial: {
                const away = p - l.center;
                const fall = pow(clamp(1 - depth / band), g.optics_d[0]);
                break :radial -away * pair(bend * fall / @max(length(away), 0.0001));
            },
        };
        const zoom = 1 + g.optics_d[1] * height;
        const q = l.center + (p + shift - l.center) / pair(zoom);
        var c: V = if ((g.meta[0] >> 8) & 3 == 2) sharp: {
            const scale: f32 = @bitCast(g.meta[2]);
            const split = shift * pair(0.35 * g.optics_d[2] / zoom);
            const lod = @max(0.35 + 1.85 * pow(edge, 1.3) - g.optics_e[3], 0);
            var split_color = l.read(q, lod);
            if (length(split) * scale >= 0.2) {
                split_color[0] = l.read(q + split, lod)[0];
                split_color[2] = l.read(q - split, lod)[2];
            }
            break :sharp split_color;
        } else l.column(q, g.optics_e[2]);
        if (g.meta[0] & (1 << 14) == 0) {
            if (c[3] > 0.0001) c /= all(c[3]);
            c[3] = 1;
        }
        const lum = @reduce(.Add, c * light);
        const low = g.optics_a[2];
        const width = g.optics_a[3] - low;
        const tone = low * c[3] + width * (1 - pow(@max(1 - lum, 0), g.optics_b[0]));
        const color = all(tone) + (c - all(lum)) * all(width * g.optics_b[1]);
        const alpha = c[3];
        c = @max(pixels.zero, @min(all(alpha), color));
        c[3] = alpha;
        var tint: V = g.tint;
        tint[3] = 1;
        return mix(c, tint, g.tint[3]);
    }
};

fn shade(n: Point, x: f32) f32 {
    const up = @max(-n[1], 0);
    const down = @max(n[1], 0);
    const left = @max(-n[0], 0);
    const right = @max(n[0], 0);
    const near = 1 - smooth(0.024, 0.19, x);
    const wide = 1 - smooth(0.13, 0.73, x);
    const ring = (x - 0.45) / 0.26;
    const soft = 0.9 * right + 0.5 * up + 0.4 * left + 0.3 * down;
    const hard = up + 0.6 * left + 0.3 * right + 0.15 * down;
    return 0.1 * (near * hard * 2.2 + wide * left * 2 + @exp(-ring * ring) * soft * 1.5);
}

fn fresnel(x: f32, height: f32) f32 {
    const rise = pow(@max(x, 0.0001), 1.0 / 1.4 - 1.0) / 1.4;
    const tilt = 0.83 * rise * (1 - pow(x, 1.0 / 1.4)) / @max(height, 0.0001);
    return 0.02 * pow(@max(1 - 1 / @sqrt(1 + tilt * tilt), 0), 6);
}

fn pane(l: *const Lens, p: Point, depth: f32, share: f32) Result {
    const g = l.g;
    const word = g.meta[0];
    const reads = ((word >> 8) & 3) != 3;
    const studio = word & (1 << 13) != 0;
    const bevel = g.optics_e[0];
    const power = g.optics_e[1];
    const scale: f32 = @bitCast(g.meta[2]);
    var rim = g.optics_b[3];
    if (studio) rim = @max(rim, 1.1 / @max(scale, 0.0001));
    const reach = @max(bevel, 3.4 * rim, if (reads) g.optics_a[0] else 0);
    var n = pair(0);
    if (reads and (word >> 10) & 3 == 0) {
        n = normal(g, p, 1.5);
    } else if (depth < reach) {
        n = normal(g, p, 1);
    }
    const at = (p - l.center) / l.half;
    const x = if (bevel > 0) @min(depth / bevel, 1) else 1;
    const slope = 1 - pow(x, 1.0 / 1.4);
    const height = @sqrt(@max(1 - slope * slope, 0));
    var c = pixels.premultiply(pixels.unorm(g.meta[3]));
    var held = pair(c[3]);
    if (reads) {
        const frost = g.optics_d[3];
        c = mix(l.through(p, n, depth, height), c, frost);
        const start = Point{ 1, g.tint[3] };
        held = start + (held - start) * pair(frost);
    }
    const down = @max(n[1], 0);
    var lit = @abs(dot(n, xy(g.optics_c)));
    var line = @exp(-depth * depth / (rim * rim));
    if (studio) {
        const flank = if (n[0] > 0) 0.9 * @exp(-4 * at[1] * at[1]) else 0.55;
        lit = n[0] * n[0] * flank + 0.2 * down * down;
        line = (1 - smooth(0, 1.6 * rim, @abs(depth - 1.8 * rim))) * power;
    }
    var shine = rgb * all(g.optics_b[2] * line * lit);
    if (power > 0) {
        const top = (1 - smooth(-0.05, 0.75, at[1])) * (1 - 0.12 * at[0]) * 0.18 + 0.02;
        const first = pow(1 - top * power, 1.0 / 2.2);
        const blue = pow(1 - 0.72 * top * power, 1.0 / 2.2);
        c *= V{ first, first, blue, 1 };
        if (x < 1) {
            c *= all(1) - rgb * all(power * shade(n, x));
            shine += rgb * all(power * lit * fresnel(x, height));
            const warmth = 0.08 * down * smooth(0.72, 0.98, 1 - height);
            shine += V{ 1, 0.92, 0.86, 0 } * all(warmth * power);
        }
    }
    const bright = @min(shine[0], 1);
    c[3] += (1 - c[3]) * bright;
    held += (pair(1) - held) * pair(bright);
    c = @max(pixels.zero, @min(c + shine, all(c[3])));
    if (g.glow[3] > 0) {
        const off = (p - xy(g.glow)) / pair(g.glow[2]);
        const gain = 1 + g.glow[3] * @exp(-dot(off, off));
        const lum = @max(@reduce(.Add, c * light), 0.0001);
        const value = pow(lum, 1 / gain - 1);
        c = @min(c * V{ value, value, value, 1 }, all(c[3]));
    }
    const white = g.press[3] * clamp(1 - length(p - xy(g.press)) / g.press[2]);
    c = mix(c, all(1), white) * all(share);
    if (!reads or word & (1 << 14) == 0) return .{ .color = c };
    held = (held + (pair(1) - held) * pair(white)) * pair(share);
    c[3] = (held[0] - held[1]) / @max(1 - held[1], 0.0001);
    return .{ .color = c, .veil = held[1] };
}

fn evaluate(l: *const Lens, p: Point, side: Point) Result {
    const g = l.g;
    const d = distance(g, p, 1);
    const dx = @abs(distance(g, p + Point{ side[0], 0 }, 1) - d);
    const dy = @abs(distance(g, p + Point{ 0, side[1] }, 1) - d);
    const amount = clamp(0.5 - d / @max(dx + dy, 0.0001)) * g.optics_c[3];
    if (amount <= 0.0001) return .{};
    const mode = g.meta[0] & 255;
    if (mode == 0) return pane(l, p, @max(-d, 0), amount);
    const uv = (p - xy(g.layer_box)) / zw(g.layer_box);
    const a = l.src.image.sample(@min(uv, xy(g.tex_limit)));
    const b = l.texels.sample(@min(uv, zw(g.tex_limit)));
    const params = g.optics_a;
    if (mode == 1) {
        const local = (p - xy(g.edge_box)) / @max(zw(g.edge_box), pair(0.0001));
        const dir = zw(params) - xy(params);
        const part = clamp(dot(local - xy(params), dir) / @max(dot(dir, dir), 0.0001));
        const value = mix(a, b, part);
        var tint: V = g.tint;
        tint[3] = 1;
        const tinted = mix(value, tint * all(value[3]), g.tint[3] * part);
        return .{ .color = tinted * all(amount) };
    }
    const offset = length(p - xy(params));
    const rad = params[2];
    const feather = params[3];
    var weight = smooth(rad - feather, rad + feather, offset);
    if (g.optics_c[0] > 0.5) weight = 1 - weight;
    return .{ .color = mix(b, a, weight) * all(amount) };
}

pub fn draw(
    pass: Pass,
    layer: *const Layer,
    src: Plane,
    g: *const Params,
    cut: zui.Region,
    keep: bool,
) void {
    if (cut.area() == 0) return;
    const lens = Lens.init(g, layer, src);
    const unit = pass.down / pass.scale;
    const px: usize = @intFromFloat(@mod(@floor(pass.origin[0] / pass.down), 2));
    const py: usize = @intFromFloat(@mod(@floor(pass.origin[1] / pass.down), 2));
    const x1: usize = @intCast(cut.x + cut.w);
    const y1: usize = @intCast(cut.y + cut.h);
    for (@as(usize, @intCast(cut.y))..y1) |y| {
        for (@as(usize, @intCast(cut.x))..x1) |x| {
            const at = Point{ real(x) + 0.5, real(y) + 0.5 };
            const device = @as(Point, pass.origin) + at * pair(pass.down);
            const p = device / pair(pass.scale);
            const side = raster.parity(x + px, y + py) * pair(unit);
            const value = evaluate(&lens, p, side);
            if (value.veil > 0) pass.target.over(x, y, .{ 0, 0, 0, value.veil }, false);
            pass.target.over(x, y, value.color, keep);
        }
    }
}

test "a clear pane preserves alpha and the progressive and wave modes choose the right source" {
    const t = std.testing;
    var fg = try Plane.alloc(t.allocator, 12, 12, .bgra);
    defer fg.free(t.allocator);
    var bg = try Plane.alloc(t.allocator, 12, 12, .bgra);
    defer bg.free(t.allocator);
    var dest = try Plane.alloc(t.allocator, 12, 12, .bgra);
    defer dest.free(t.allocator);
    const box = [4]f32{ 0, 0, 12, 12 };
    const layer = Layer{ .image = fg, .box = box, .soft = bg };
    const pass = Pass.init(dest, 0, 0, 1);
    const area = dest.bounds();
    const limit = [2]f32{ 1, 1 };
    const pane_spec = zui.Glass{
        .keep_alpha = true,
        .blur = 0,
        .rim = 0,
        .refraction = 0,
        .low = 0,
        .curve = 1,
    };
    const values = glass.packGlass(pane_spec, box, box, limit, limit, 1, 1);
    dest.clear(area, .{ 0, 0, 0.5, 0.5 });
    fg.clear(area, .{ 0, 0, 0.5, 0.5 });
    draw(pass, &layer, fg, &values, area, true);
    try t.expectEqual(pixels.Pixel{ 0, 0, 128, 128 }, pixels.bytes(dest.read(6, 6)));
    fg.clear(area, .{ 1, 0, 0, 1 });
    bg.clear(area, .{ 0, 0, 1, 1 });
    const progressive = glass.packProgressive(.{}, box, box, limit, limit, 1, 1);
    draw(pass, &layer, bg, &progressive, area, false);
    try t.expect(dest.read(6, 0)[0] > 0.9);
    try t.expect(dest.read(6, 11)[2] > 0.9);
    const wave = zui.ThemeWave{ .center = .{ 6, 6 }, .radius = 3, .feather = 1 };
    const theme = glass.packWave(wave, box, box, limit, limit, 1, 1);
    draw(pass, &layer, bg, &theme, area, false);
    try t.expectEqual(V{ 0, 0, 1, 1 }, dest.read(6, 6));
    try t.expectEqual(V{ 1, 0, 0, 1 }, dest.read(11, 11));
}
