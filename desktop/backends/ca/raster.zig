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
const Image = @import("resources.zig").Image;
const Instance = model.Instance;
const View = zui.FrameView;

pub const Pass = struct {
    target: Plane,
    origin: [2]f32,
    view: [2]f32,
    viewport: ?[2]u32 = null,
    area: zui.Region,
    scale: f32,
    down: f32 = 1,
    phase: [2]u1,

    pub fn init(target: Plane, x: i32, y: i32, scale: f32) Pass {
        return .{
            .target = target,
            .origin = .{ real(x), real(y) },
            .view = .{ real(target.width), real(target.height) },
            .area = target.bounds(),
            .scale = scale,
            .phase = .{ @intCast(x & 1), @intCast(y & 1) },
        };
    }

    pub fn direction(pass: Pass, x: usize, y: usize) Point {
        return parity(pass.phase[0] + x, pass.phase[1] + y);
    }

    fn placed(pass: Pass, r: zui.Region) zui.Region {
        var rect = r;
        rect.x -= @intFromFloat(pass.origin[0]);
        rect.y -= @intFromFloat(pass.origin[1]);
        return rect;
    }

    fn soft(pass: Pass, r: zui.Region) bool {
        var rect = r;
        rect.x ^= pass.phase[0];
        rect.y ^= pass.phase[1];
        return softCorners(rect);
    }

    pub fn logical(pass: Pass) zui.Rect {
        return .{
            .x = (pass.origin[0] + real(pass.area.x) * pass.down) / pass.scale,
            .y = (pass.origin[1] + real(pass.area.y) * pass.down) / pass.scale,
            .w = real(pass.area.w) * pass.down / pass.scale,
            .h = real(pass.area.h) * pass.down / pass.scale,
        };
    }

    pub fn cut(pass: Pass, box: zui.Rect) zui.Region {
        const local = zui.Rect{
            .x = box.x * pass.scale - pass.origin[0],
            .y = box.y * pass.scale - pass.origin[1],
            .w = box.w * pass.scale,
            .h = box.h * pass.scale,
        };
        return pass.area.overlap(.edges(areas.deviceBox(local, 1 / pass.down)));
    }
};

pub fn length(p: Point) f32 {
    return @sqrt(@reduce(.Add, p * p));
}

pub fn rounded(p: Point, half: Point, radii: V) f32 {
    const index: usize = if (p[0] > 0)
        (if (p[1] > 0) @as(usize, 2) else 1)
    else if (p[1] > 0) 3 else 0;
    const corners: [4]f32 = radii;
    const r = @min(corners[index], half[0], half[1]);
    const q = @abs(p) - half + pair(r);
    return @min(@max(q[0], q[1]), 0) + length(@max(q, pair(0))) - r;
}

fn erf(x: f32) f32 {
    const t = 1 / (1 + 0.3275911 * @abs(x));
    const a = (1.061405429 * t - 1.453152027) * t + 1.421413741;
    const poly = ((a * t - 0.284496736) * t + 0.254829592) * t;
    const y = 1 - poly * @exp(-x * x);
    return if (x < 0) -y else y;
}

pub fn gradient(record: *const model.GradientRecord, at: Point, size: Point) V {
    const params = record.params;
    const dir: Point = .{ params[0], params[1] };
    const t = if (record.kind == 0) linear: {
        const reach = @reduce(.Add, @abs(size * dir));
        const spot = @reduce(.Add, (at - size * pair(0.5)) * dir);
        break :linear spot / @max(reach, 0.000001) + 0.5;
    } else radial: {
        const radius = @abs(Point{ params[2], params[3] });
        break :radial length((at / size - dir) / @max(radius, pair(0.000001)));
    };
    var color = pixels.unorm(record.colors[0]);
    var i: usize = 1;
    while (i < record.count) : (i += 1) {
        const before = record.positions[i - 1];
        if (t <= before) break;
        const after = record.positions[i];
        const part = clamp((t - before) / @max(after - before, 0.000001));
        const a = pixels.unorm(record.colors[i - 1]);
        color = pixels.mix(a, pixels.unorm(record.colors[i]), part);
    }
    return pixels.premultiply(color);
}

pub fn ramp(at: Point, size: Point, widths: V) f32 {
    const widths_safe = @max(widths, all(0.000001));
    const d = V{ at[1], size[0] - at[0], size[1] - at[1], at[0] };
    const t = @max(pixels.zero, @min(all(1), d / widths_safe));
    return @reduce(.Mul, t * t * (all(3) - all(2) * t));
}

pub const Map = struct {
    x: Point,
    y: Point,
    start: Point,
    grain: Point,
    size: Point,
    radii: V,

    pub fn init(pass: Pass, world: [6]f32, rect: [4]f32, radii: V) ?Map {
        const det = world[0] * world[3] - world[1] * world[2];
        if (det == 0 or !std.math.isFinite(det)) return null;
        const inv = model.invert(world);
        const dx: Point = .{ inv[0], inv[1] };
        const dy: Point = .{ inv[2], inv[3] };
        const unit = pair(pass.down / pass.scale);
        const anchor = Point{
            world[0] * rect[0] + world[2] * rect[1] + world[4],
            world[1] * rect[0] + world[3] * rect[1] + world[5],
        };
        const origin = @as(Point, pass.origin) - anchor * pair(pass.scale);
        return .{
            .x = dx * unit,
            .y = dy * unit,
            .start = origin / pair(pass.down),
            .grain = (@abs(dx) + @abs(dy)) * unit,
            .size = .{ rect[2], rect[3] },
            .radii = radii,
        };
    }

    pub fn local(m: Map, at: Point) Point {
        const p = at + m.start;
        return m.x * pair(p[0]) + m.y * pair(p[1]);
    }

    pub fn dist(m: Map, local_pos: Point) f32 {
        const half = m.size * pair(0.5);
        return rounded(local_pos - half, half, m.radii);
    }

    pub fn coverage(m: Map, p: Point, side: Point, down: f32, inset: f32) f32 {
        const half = m.size * pair(0.5);
        const delta = @abs(p - half) - half;
        if (@reduce(.Or, delta >= m.grain * pair(0.49 / down))) return 0;
        const dist0 = m.dist(p);
        const edge = (dist0 + inset) * down;
        const reach = @reduce(.Add, m.grain);
        if (edge < -reach) return 1;
        if (edge > reach) return 0;
        const fx = @abs(m.dist(p + m.x * pair(side[0])) - dist0);
        const fy = @abs(m.dist(p + m.y * pair(side[1])) - dist0);
        return clamp(0.5 - edge / @max(0.0001, fx + fy));
    }
};

pub fn boxOf(view: View, o: Instance, scale: f32) zui.Rect {
    const world = view.world(o.transform);
    const lengths = axes(world);
    const reach = scale * @min(lengths[0], lengths[1]);
    const pad = 1 / @max(reach, 0.0001);
    const extra = if (o.kind == .shadow) @as(f32, o.soft) * 1.5 else 0;
    const r = o.rect;
    const rect = zui.Rect{ .x = r[0], .y = r[1], .w = r[2], .h = r[3] };
    return model.boundsOf(world, model.widen(rect, pad + extra));
}

fn axes(world: [6]f32) Point {
    return .{ length(.{ world[0], world[1] }), length(.{ world[2], world[3] }) };
}

fn square(view: View, o: Instance, scale: f32) ?zui.Region {
    if (o.kind != .box or o.edge_width != 0 or o.flags != 0) return null;
    for (o.radii) |r| if (r > 0) return null;
    return grid(view.world(o.transform), o.rect, scale);
}

fn softCorners(r: zui.Region) bool {
    return (r.x | r.w) & (r.y | r.h) & 1 != 0;
}

pub fn direct(view: View, o: Instance, scale: f32) ?zui.Region {
    var area = square(view, o, scale) orelse return null;
    if (softCorners(area)) return null;
    var index = o.clip;
    for (0..4) |_| {
        if (index == model.none) break;
        const clip = view.clips[index];
        if (clip.radius > 0) return null;
        const box = aligned(view.world(clip.transform), clip.rect, scale) orelse return null;
        area = area.overlap(box);
        index = clip.parent;
    }
    return area;
}

fn aligned(m: [6]f32, r: [4]f32, s: f32) ?zui.Region {
    const box = grid(m, r, s) orelse return null;
    return if (softCorners(box)) null else box;
}

fn grid(m: [6]f32, r: [4]f32, s: f32) ?zui.Region {
    if (m[1] != 0 or m[2] != 0 or m[0] == 0 or m[3] == 0) return null;
    const rect = zui.Rect{ .x = r[0], .y = r[1], .w = r[2], .h = r[3] };
    const placed = model.boundsOf(m, rect);
    for (placed.ends()) |f| {
        if (f * s != @floor(f * s)) return null;
    }
    return .edges(areas.deviceBox(placed, s));
}

pub fn shade(view: View, o: Instance) f32 {
    const n = if (o.transform == model.none) 1 else view.nodes[o.transform].shade;
    return @as(f32, o.opacity) * n;
}

pub fn hue(view: View, o: Instance) Point {
    const n: Point = if (o.transform == model.none) pair(1) else view.nodes[o.transform].hue;
    return n * Point{ real(o.tone[0]), real(o.tone[1]) } / pair(128);
}

pub fn solid(view: View, o: Instance) V {
    const tint = hue(view, o);
    return pixels.tone(pixels.premultiply(pixels.unorm(o.fill)), tint[0], tint[1]);
}

pub fn blank(o: Instance) bool {
    if (o.kind == .box and o.layer > 1) return true;
    if (o.flags & model.flag_gradient != 0 or o.fill >> 24 != 0) return false;
    if (o.kind == .picture) return false;
    return o.kind != .box or o.edge_width <= 0 or o.edge_color >> 24 == 0;
}

fn parity(x: usize, y: usize) Point {
    return .{ if (x % 2 == 0) 1 else -1, if (y % 2 == 0) 1 else -1 };
}

fn coloredGlyph(texel: V, opacity: f32) V {
    if (texel[3] < 1 or opacity != 1) return texel * all(opacity);
    return pixels.quantize(texel);
}

pub const Projection = struct {
    start: [2]f32,
    offset: [2]f32,
    opposite: [2]f32,
    end: [2]f32,

    fn placed(m: [6]f32, rect: [4]f32, scale: f32, down: f32, origin: Point) ?Projection {
        if (m[1] != 0 or m[2] != 0 or m[0] == 0 or m[3] == 0) return null;
        const step = Point{ m[0], m[3] };
        const move = Point{ m[4], m[5] };
        const reach = @reduce(.Min, @abs(step)) * scale;
        const pad = pair(1 / @max(0.0001, reach));
        const pos = Point{ rect[0], rect[1] };
        const lo = pos - pad;
        const extent = Point{ rect[2], rect[3] } + pad * pair(2);
        const hi = lo + extent;
        const factor = pair(256 * scale / down);
        const from = @round((lo * step + move) * factor) / pair(256);
        return .{
            .start = origin / pair(down) - from,
            .offset = lo - pos,
            .opposite = origin / pair(down) - @round((hi * step + move) * factor) / pair(256),
            .end = hi - pos,
        };
    }
};

pub fn placement(
    world: [6]f32,
    o: Instance,
    scale: f32,
    down: f32,
    origin: Point,
) ?Projection {
    if (o.kind == .shadow) return null;
    if (o.kind == .box and o.clip != model.none and o.flags == 0) return null;
    if (o.clip != model.none and std.meta.eql(world, model.identity)) {
        if (o.kind != .mask) return null;
        var local = o.rect;
        local[1] = 0;
        const y = origin[1] - @round(o.rect[1] * scale * 256) / 256;
        return Projection.placed(world, local, scale, down, .{ origin[0], y });
    }
    return Projection.placed(world, o.rect, scale, down, origin);
}

const Axis = struct {
    start: Point,
    width: Point,
    slope: Point,
    first: Point,
    last: Point,

    fn placed(g: Projection) ?Axis {
        const span = @as(Point, g.start) - @as(Point, g.opposite);
        if (@reduce(.Or, span <= pair(0))) return null;
        const rise = @as(Point, g.end) - @as(Point, g.offset);
        const cross = rise * Point{ span[1], span[0] };
        const area = @reduce(.Mul, span);
        if (!std.math.isFinite(area) or area <= 0) return null;
        if (!std.math.isFinite(@reduce(.Max, cross))) return null;
        const inv = 1 / area;
        if (!std.math.isFinite(inv) or inv <= 0) return null;
        const lower: f32 = @bitCast(@as(u32, @bitCast(inv)) - 1);
        const inverse = pair(if (@mulAdd(f32, area, inv, -1) > 0) lower else inv);
        const slope = @select(f32, rise == span, pair(1), truncMul(cross, inverse));
        if (@reduce(.Or, slope <= pair(0)) or !std.math.isFinite(@reduce(.Max, slope))) {
            return null;
        }
        return .{
            .start = g.start,
            .width = span,
            .slope = slope,
            .first = g.offset,
            .last = g.end,
        };
    }

    fn truncMul(a: Point, b: Point) Point {
        const uns = @Vector(2, u32);
        const p = a * b;
        const err = @mulAdd(Point, a, b, -p);
        const lower: Point = @bitCast(@as(uns, @bitCast(p)) -% @as(uns, @splat(1)));
        return @select(f32, err < pair(0), lower, p);
    }

    fn local(self: Axis, at: Point) Point {
        const from = self.start + at;
        const diagonal = from[0] * self.width[1] + from[1] * self.width[0];
        if (diagonal <= @reduce(.Mul, self.width)) {
            return @mulAdd(Point, from, self.slope, self.first);
        }
        const point = Point{ from[0] - self.width[0], from[1] };
        return @mulAdd(Point, point, self.slope, Point{ self.last[0], self.first[1] });
    }
};

const Brush = struct {
    o: Instance,
    view: View,
    map: Map,
    clips: [4]Map = undefined,
    cut: zui.Region,
    count: usize = 0,
    alpha: f32,
    tint: Point,
    fill: V,
    edge: V,
    stretch: Point,
    texture: ?*const Image = null,
    uv: Point = pair(0),
    span: Point = pair(0),
    level: f32 = 0,
    down: f32 = 1,
    glyph: ?Projection = null,
    plane: ?Axis = null,

    fn init(pass: Pass, view: View, o: Instance, images: []const Image) ?Brush {
        const world = view.world(o.transform);
        const map = Map.init(pass, world, o.rect, @floatCast(@as(@Vector(4, f16), o.radii)));
        var b = Brush{
            .o = o,
            .cut = pass.area,
            .view = view,
            .map = map orelse return null,
            .alpha = shade(view, o),
            .tint = hue(view, o),
            .fill = pixels.premultiply(pixels.unorm(o.fill)),
            .edge = pixels.premultiply(pixels.unorm(o.edge_color)),
            .stretch = axes(world),
        };
        if (placement(world, o, pass.scale, pass.down, pass.origin)) |g| {
            b.plane = Axis.placed(g);
            if (o.kind == .mask) {
                b.glyph = g;
                b.map.start = g.start;
            }
        }
        var index = o.clip;
        for (0..4) |_| {
            if (index == model.none) break;
            const clip = view.clips[index];
            const transform = view.world(clip.transform);
            index = clip.parent;
            if (clip.radius == 0 and pass.down == 1) {
                if (grid(transform, clip.rect, pass.scale)) |cut| {
                    const rect = pass.placed(cut);
                    if (!pass.soft(rect)) {
                        b.cut = b.cut.overlap(rect);
                        continue;
                    }
                }
            }
            b.clips[b.count] = Map.init(pass, transform, clip.rect, all(clip.radius)) orelse
                return null;
            b.count += 1;
        }
        if (o.kind == .mask or o.kind == .picture) {
            if (o.texture >= images.len) return null;
            const image = &images[o.texture];
            b.texture = image;
            const src = @as(V, @floatFromInt(@as(@Vector(4, u16), o.source))) / all(65535);
            b.uv = .{ src[0], src[1] };
            b.span = Point{ src[2], src[3] } - b.uv;
            const dims = Point{ real(image.width), real(image.height) } * b.span / b.map.size;
            const rho = @max(length(b.map.x * dims), length(b.map.y * dims));
            if (o.flags & model.flag_faded != 0) {
                b.down = @max(1, b.map.grain[0] * pass.scale * b.stretch[0]);
            }
            b.level = @log2(@max(1, rho / b.down));
        }
        return b;
    }

    fn paint(b: *const Brush, p: Point) V {
        if (b.o.flags & model.flag_gradient == 0) return b.fill;
        return gradient(&b.view.gradients[b.o.fill], p, b.map.size);
    }

    fn maskPosition(b: *const Brush, at: Point, p: Point) Point {
        const g = b.glyph orelse return p;
        const q = p + @as(Point, g.offset);
        if (@reduce(.And, q >= pair(0))) return q;
        const span = b.map.start - @as(Point, g.opposite);
        if (@reduce(.Or, span == pair(0))) return q;
        const first = at + b.map.start;
        if (@reduce(.Add, first / span) <= 1) return q;
        const last = at + @as(Point, g.opposite);
        const delta = b.map.x * pair(last[0]) + b.map.y * pair(last[1]);
        return delta + @as(Point, g.end);
    }

    fn sample(b: *const Brush, p: Point) V {
        const uv = b.uv + b.span * @min(pair(1), @max(pair(0), p / b.map.size));
        return b.texture.?.sample(b.o.layer, uv, b.level);
    }

    fn keep(b: *const Brush, at: Point, side: Point, move: Point) f32 {
        var factor: f32 = 1;
        for (b.clips[0..b.count]) |*m| {
            const local = m.local(at) + move * m.grain;
            factor *= m.coverage(local, side, b.down, 0);
            if (factor <= 0) break;
        }
        return factor;
    }

    fn toned(b: *const Brush, c: V) V {
        return pixels.tone(c, b.tint[0], b.tint[1]);
    }

    fn faded(b: *const Brush, at: Point, side: Point, p: Point) V {
        const taps: usize = if (b.down > 1.5) 4 else 1;
        var total = pixels.zero;
        for (0..taps) |i| {
            const corner = Point{ real(i & 1), real(i >> 1) };
            const delta = if (taps == 1) pair(0) else (corner - pair(0.5)) / pair(b.down);
            const q = p + delta * b.map.grain;
            const inside = b.map.coverage(q, side, b.down, 0);
            const part = inside * b.keep(at, side, delta);
            if (part > 0) total += b.toned(b.sample(q) * all(part));
        }
        const packed_widths = [2]u32{ b.o.fill, b.o.edge_color };
        const widths: V = @floatCast(@as(@Vector(4, f16), @bitCast(packed_widths)));
        const fade = ramp(p * b.stretch, b.map.size * b.stretch, widths);
        return total * all(fade * b.alpha / real(taps));
    }

    fn color(b: *const Brush, at: Point, side: Point) V {
        const p = if (b.plane) |axis| axis.local(at) else b.map.local(at);
        const o = b.o;
        if (o.flags & model.flag_faded != 0) return b.faded(at, side, p);
        const kept = b.keep(at, side, pair(0));
        if (kept <= 0) return pixels.zero;
        const value = switch (o.kind) {
            .box => box: {
                const full = b.map.coverage(p, side, 1, 0);
                if (full <= 0) return pixels.zero;
                if (o.edge_width <= 0) break :box b.paint(p) * all(full);
                const inner = b.map.coverage(p, side, 1, o.edge_width);
                break :box b.paint(p) * all(inner) + b.edge * all(full - inner);
            },
            .shadow => shadow: {
                const width = @max(@as(f32, o.soft) * 0.5, 0.0001) * 1.4142136;
                const spread = 0.5 - 0.5 * erf(b.map.dist(p) / width);
                break :shadow b.fill * all(spread);
            },
            .mask => mask: {
                const edge = b.maskPosition(at, b.map.local(at));
                if (@reduce(.Or, edge < pair(0)) or @reduce(.Or, edge > b.map.size)) {
                    return pixels.zero;
                }
                const q = if (b.plane != null) p else edge;
                const texel = b.sample(q);
                if (o.flags & model.flag_colored != 0) break :mask coloredGlyph(texel, b.fill[3]);
                break :mask b.paint(q) * all(texel[0]);
            },
            .picture => b.sample(p) * all(b.map.coverage(p, side, 1, 0)),
        };
        return b.toned(value * all(kept)) * all(b.alpha);
    }
};

fn fill(pass: Pass, brush: *const Brush, area: zui.Region, r: zui.Region) bool {
    const rect = pass.placed(r);
    const box = rect.overlap(area);
    if (box.area() == 0) return true;
    const color = solid(brush.view, brush.o);
    if (!pass.soft(rect)) {
        pass.target.clear(box, color);
        return true;
    }
    if (box.w < 3 or box.h < 3) return false;
    const x = box.x;
    const y = box.y;
    pass.target.clear(.{ .x = x, .y = y + 1, .w = box.w, .h = box.h - 2 }, color);
    for ([_]i32{ y, y + box.h - 1 }) |v| {
        pass.target.clear(.{ .x = x + 1, .y = v, .w = box.w - 2, .h = 1 }, color);
        for ([_]i32{ x, x + box.w - 1 }) |u| {
            const at = Point{ real(u) + 0.5, real(v) + 0.5 };
            const side = pass.direction(@intCast(u), @intCast(v));
            const rgba = brush.color(at, side);
            pass.target.blend(@intCast(u), @intCast(v), rgba, false, false);
        }
    }
    return true;
}

pub fn draw(
    pass: Pass,
    view: View,
    instances: []const Instance,
    images: []const Image,
    shown: *zui.Frame,
) void {
    shown.draws +|= 1;
    for (instances) |o| {
        if (blank(o) or o.rect[2] <= 0 or o.rect[3] <= 0) continue;
        const coverage = pass.cut(boxOf(view, o, pass.scale));
        if (coverage.area() == 0) continue;
        const brush = Brush.init(pass, view, o, images) orelse continue;
        const box = coverage.overlap(brush.cut);
        if (box.area() == 0 or brush.alpha <= 0) continue;
        shown.instances +|= 1;
        if (pass.down == 1 and brush.alpha == 1 and brush.count == 0 and o.fill >> 24 == 255) {
            if (square(view, o, pass.scale)) |r| {
                if (fill(pass, &brush, box, r)) continue;
            }
        }
        const x0: usize = @intCast(box.x);
        const y0: usize = @intCast(box.y);
        const x1: usize = @intCast(box.x + box.w);
        const y1: usize = @intCast(box.y + box.h);
        for (y0..y1) |y| {
            for (x0..x1) |x| {
                const at = Point{ real(x) + 0.5, real(y) + 0.5 };
                const rgba = brush.color(at, pass.direction(x, y));
                const fade = o.flags & model.flag_faded != 0;
                pass.target.blend(x, y, rgba, false, fade);
            }
        }
    }
}

test "rounded clip, edge, gradient and shadow keep identical bytes across odd tile seams" {
    const t = std.testing;
    var work: zui.Replay = undefined;
    try work.open(t.allocator);
    defer work.close();
    const scene = &work.scene;
    const stops = [_]zui.Stop{
        .{ .position = 0, .color = .{ 1, 0, 0, 1 } },
        .{ .position = 1, .color = .{ 0, 0, 1, 1 } },
    };
    const linear = zui.Gradient{ .linear = .{ .angle_degrees = 90, .stops = &stops } };
    const r = zui.Rect{ .w = 16, .h = 14 };
    scene.begin();
    scene.push(6, .{
        .transform = .{ 1, 0, 0, 1, 1, 1 },
        .clip = .{ .rect = .{ .w = 15, .h = 14 }, .radius = 6 },
    });
    scene.item(7, .{ .shadow = .{
        .rect = r,
        .shadow = .{ .color = .{ 0, 0, 0, 1 }, .offset = .{ 1, 1 }, .blur = 5, .spread = 0 },
    } });
    scene.item(8, .{ .box = .{
        .rect = r,
        .radii = .{ 7, 3, 5, 3 },
        .fill = .{ .gradient = linear },
        .edge = .{ .color = .{ 0, 1, 0, 1 }, .width = 1 },
    } });
    scene.end();
    const view = View.borrow(scene);
    var shown = @import("../../frame.zig").idle;
    var p = try Plane.alloc(t.allocator, 19, 17, .bgra);
    defer p.free(t.allocator);
    p.clear(p.bounds(), pixels.zero);
    draw(.init(p, 0, 0, 1), view, view.instances, &.{}, &shown);
    try t.expectEqual(0, p.read(1, 1)[3]);
    try t.expectEqual(1, p.read(9, 1)[1]);
    try t.expect(p.read(4, 6)[0] > 0.7);
    try t.expect(p.read(13, 6)[2] > 0.7);
    try t.expectEqual(0, p.read(16, 8)[3]);
    for ([_]i32{ 0, 9 }) |left| {
        const width: u32 = if (left == 0) 9 else 10;
        var tile = try Plane.alloc(t.allocator, width, 17, .bgra);
        defer tile.free(t.allocator);
        tile.clear(tile.bounds(), pixels.zero);
        draw(.init(tile, left, 0, 1), view, view.instances, &.{}, &shown);
        for (0..tile.height) |y| {
            const x: usize = @intCast(left);
            const start = y * p.pitch + x * 4;
            const row = tile.data[y * tile.pitch ..][0..tile.pitch];
            try t.expectEqualSlices(u8, p.data[start..][0..tile.pitch], row);
        }
    }
}

test "monochrome masks, colored glyphs, flipped textures and edge fades use distinct rules" {
    const t = std.testing;
    var work: zui.Replay = undefined;
    try work.open(t.allocator);
    defer work.close();
    work.scene.begin();
    work.scene.end();
    const view = View.borrow(&work.scene);
    var p = try Plane.alloc(t.allocator, 4, 4, .bgra);
    defer p.free(t.allocator);
    var texels = try Plane.alloc(t.allocator, 2, 2, .rgba);
    defer texels.free(t.allocator);
    texels.clear(texels.bounds(), .{ 1, 0, 0, 1 });
    texels.clear(.{ .y = 1, .w = 2, .h = 1 }, .{ 0, 0, 1, 1 });
    const planes = (&texels)[0..1];
    const image = Image{ .width = 2, .height = 2, .layers = 1, .levels = 1, .planes = planes };
    var shown = @import("../../frame.zig").idle;
    var quad = Instance{
        .rect = .{ 0, 0, 4, 4 },
        .fill = 0xff00ff00,
        .kind = .mask,
        .transform = model.none,
        .clip = model.none,
        .opacity = 1,
        .tone = .{ 128, 128 },
        .source = .{ 0, 0, 65535, 65535 },
    };
    const pass = Pass.init(p, 0, 0, 1);
    p.clear(p.bounds(), pixels.zero);
    draw(pass, view, &.{quad}, &.{image}, &shown);
    try t.expectEqual(V{ 0, 1, 0, 1 }, p.read(2, 0));
    try t.expectEqual(pixels.zero, p.read(2, 3));
    quad.flags = model.flag_colored;
    draw(pass, view, &.{quad}, &.{image}, &shown);
    try t.expectEqual(V{ 1, 0, 0, 1 }, p.read(2, 0));
    try t.expectEqual(V{ 0, 0, 1, 1 }, p.read(2, 3));
    quad.kind = .picture;
    quad.flags = model.flag_faded;
    quad.fill = @bitCast([2]f16{ 1, 0 });
    quad.edge_color = 0;
    quad.source = .{ 0, 65535, 65535, 0 };
    p.clear(p.bounds(), pixels.zero);
    draw(pass, view, &.{quad}, &.{image}, &shown);
    try t.expectEqual(pixels.Pixel{ 0, 0, 128, 128 }, pixels.bytes(p.read(2, 0)));
    try t.expectEqual(V{ 1, 0, 0, 1 }, p.read(2, 3));
}

test "opaque fills match shaded corner coverage with odd clips and cropped raster origins" {
    const t = std.testing;
    var work: zui.Replay = undefined;
    try work.open(t.allocator);
    defer work.close();
    const s = &work.scene;
    const color = zui.Color{ 1, 0, 0, 1 };
    const stops = [_]zui.Stop{
        .{ .position = 0, .color = color },
        .{ .position = 1, .color = color },
    };
    const gradient_fill = zui.Gradient{ .linear = .{ .angle_degrees = 0, .stops = &stops } };
    var p = try Plane.alloc(t.allocator, 15, 15, .bgra);
    defer p.free(t.allocator);
    var q = try Plane.alloc(t.allocator, 15, 15, .bgra);
    defer q.free(t.allocator);
    var shown = @import("../../frame.zig").idle;
    for (0..4) |offset| {
        const r = zui.Rect{ .x = real(offset), .y = 3, .w = 13, .h = 9 };
        for (0..6) |mode| {
            const clip = mode % 2;
            const phase: [2]u1 = switch (mode / 2) {
                0 => .{ 1, 1 },
                1 => .{ 0, 0 },
                else => .{ 0, 1 },
            };
            for ([_]Plane{ p, q }, 0..) |plane, i| {
                plane.clear(plane.bounds(), .{ 0, 0, 1, 1 });
                s.begin();
                if (clip != 0) s.push(7, .{
                    .clip = .{ .rect = .{ .x = 3, .y = 1, .w = 8, .h = 8 } },
                });
                const paint: zui.Fill = if (i == 0) .{ .color = color } else .{
                    .gradient = gradient_fill,
                };
                s.item(12, .{ .box = .{ .rect = r, .fill = paint } });
                s.end();
                const v = s.view();
                var pass = Pass.init(plane, 1, 1, 1);
                pass.phase = phase;
                draw(pass, v, v.instances, &.{}, &shown);
            }
            try t.expectEqualSlices(u8, q.data, p.data);
            if (clip == 0 and offset == 2) {
                const red: u8 = if (mode == 4) 191 else 255;
                try t.expectEqual(red, pixels.bytes(p.read(1, 2))[0]);
            }
        }
    }
}

test "an expanded glyph retains the fractional top edge across a tile boundary" {
    const t = std.testing;
    var work: zui.Replay = undefined;
    try work.open(t.allocator);
    defer work.close();
    work.scene.begin();
    work.scene.end();
    const view = View.borrow(&work.scene);
    var source = try Plane.alloc(t.allocator, 1, 1, .r8);
    defer source.free(t.allocator);
    source.clear(source.bounds(), all(1));
    const mono = Image{
        .width = 1,
        .height = 1,
        .layers = 1,
        .levels = 1,
        .planes = (&source)[0..1],
    };
    const quad = Instance{
        .rect = .{ 300, 10, 128, 32 },
        .fill = 0xffffffff,
        .kind = .mask,
        .transform = model.none,
        .clip = model.none,
        .opacity = 1,
        .tone = .{ 128, 128 },
        .source = .{ 0, 0, 65535, 65535 },
    };
    var shown = @import("../../frame.zig").idle;
    var tile = try Plane.alloc(t.allocator, 8, 3, .bgra);
    defer tile.free(t.allocator);
    for ([_]i32{ 529, 532 }) |origin| {
        tile.clear(tile.bounds(), pixels.zero);
        const pass = Pass.init(tile, origin, 11, 1.25);
        draw(pass, view, &.{quad}, &.{mono}, &shown);
        const x: usize = @intCast(532 - origin);
        try t.expectEqual(pixels.zero, tile.read(x, 0));
        try t.expectEqual(all(1), tile.read(x, 1));
        try t.expectEqual(all(1), tile.read(x + 2, 1));
        try t.expectEqual(pixels.zero, tile.read(x + 3, 1));
    }
}

test "solid colored glyph ties use the lower byte and translucent samples retain precision" {
    const t = std.testing;
    const ink = V{ 0.5, 0.25, 1, 1 };
    try t.expectEqual(pixels.Pixel{ 127, 64, 255, 255 }, pixels.bytes(coloredGlyph(ink, 1)));
    const faint = ink * all(0.5);
    try t.expectEqual(faint, coloredGlyph(ink, 0.5));
    try t.expectEqual(faint, coloredGlyph(faint, 1));
}

test "whole pixel shifts preserve projected glyphs under a scroll clip" {
    const t = std.testing;
    var o = Instance{
        .rect = .{ 32, 59, 23, 8 },
        .kind = .mask,
        .transform = model.none,
        .clip = 0,
        .opacity = 1,
        .tone = .{ 128, 128 },
    };
    const before = placement(model.identity, o, 1.25, 1, .{ 0, 40 }).?;
    o.rect[1] += 48;
    const after = placement(model.identity, o, 1.25, 1, .{ 0, 100 }).?;
    try t.expectEqual(before, after);
    o.kind = .box;
    try t.expect(placement(model.identity, o, 1.25, 1, pair(0)) == null);
    o.clip = model.none;
    const unit = placement(model.identity, o, 1, 1, .{ 32, 107 }).?;
    const plane = Axis.placed(unit).?;
    try t.expectEqual(pair(0.5), plane.local(pair(0.5)));
    try t.expectEqual(Point{ 22.5, 7.5 }, plane.local(.{ 22.5, 7.5 }));
    var flipped = model.identity;
    flipped[0] = -1;
    try t.expect(Axis.placed(placement(flipped, o, 1, 1, pair(0)).?) == null);
    flipped[1] = 0.5;
    try t.expect(placement(flipped, o, 1, 1, pair(0)) == null);
}
