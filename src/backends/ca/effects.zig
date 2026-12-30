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
const filters = @import("filter.zig");
const optics = @import("optics.zig");
const common = @import("../effects.zig");
const Layer = filters.Layer;
const Region = zui.Region;
const Effect = glass.Effect;
const Paint = @This();

const Saved = struct {
    key: u64 = 0,
    image: Plane = .{},
    soft: Plane = .{},

    fn free(s: *Saved, gpa: Allocator) void {
        s.image.free(gpa);
        s.soft.free(gpa);
        s.key = 0;
    }

    fn cost(s: *const Saved) u64 {
        return s.image.data.len + s.soft.data.len;
    }

    fn copy(gpa: Allocator, source: Plane) !Plane {
        if (source.width == 0) return .{};
        const p = try Plane.alloc(gpa, source.width, source.height, .bgra);
        source.copy(source.bounds(), p, 0, 0);
        return p;
    }

    fn store(s: *Saved, gpa: Allocator, layer: *const Layer, key: u64) !void {
        s.image = try copy(gpa, layer.image);
        errdefer s.image.free(gpa);
        s.soft = try copy(gpa, layer.soft);
        s.key = key;
    }
};

scratch: filters.Scratch = .{},
wants: std.ArrayList(common.Want) = .empty,
saved: std.ArrayList(Saved) = .empty,
resident: u64 = 0,

pub fn trim(self: *Paint, gpa: Allocator) void {
    self.scratch.trim(gpa);
    for (self.saved.items) |*entry| entry.free(gpa);
    self.saved.deinit(gpa);
    self.wants.deinit(gpa);
    self.* = .{};
}

pub fn begin(self: *Paint, c: anytype) !bool {
    self.scratch.used = 0;
    var effects = false;
    for (&c.scenes) |*s| {
        for (s.now.nodes.items) |*n| {
            if (n.hasBackdrop() or n.layered()) {
                effects = true;
                break;
            }
        }
    }
    self.wants.clearRetainingCapacity();
    if (effects and zui.features.active.glass) {
        const overhead = @sizeOf(glass.GpuParams) + 4;
        _ = try common.requirements(c, &self.wants, overhead, 4);
    }
    var used: usize = 0;
    for (self.wants.items) |*w| {
        if (w.lens or w.flat) continue;
        if (used == self.saved.items.len) try self.saved.append(c.gpa, .{});
        w.slot = used;
        used += 1;
    }
    for (self.saved.items[used..]) |*old| {
        self.resident -= old.cost();
        old.free(c.gpa);
    }
    self.saved.shrinkRetainingCapacity(used);
    return effects;
}

fn pad(e: ?Effect, n: *const model.Node, scale: f32) i32 {
    if (e) |eff| return eff.padPixels(scale);
    return @intFromFloat(@ceil(n.backdrop_blur * scale));
}

pub fn expand(c: anytype, damage: Region) Region {
    var result = damage;
    var i: usize = c.scenes.len;
    const view = [2]f32{ real(c.size.width), real(c.size.height) };
    while (i != 0) {
        i -= 1;
        const s = &c.scenes[i];
        const nodes = s.now.nodes.items;
        var j = nodes.len;
        while (j != 0) {
            j -= 1;
            const n = &nodes[j];
            if (!n.hasBackdrop()) continue;
            const edge = c.deviceBox(c.edge(s.clipped(@intCast(j))).rect);
            if (!Region.edges(edge).meets(result)) continue;
            const records = s.now.effects.items;
            const effect: ?Effect = if (n.effect == model.none) null else records[n.effect];
            if (effect) |e| if (!e.reads()) continue;
            const margin = pad(effect, n, c.size.scale);
            const need = Region.edges(common.within(c, @splat(0), view, edge, margin));
            if (need.area() != 0) result = result.join(need);
        }
    }
    return result;
}

pub fn scene(
    self: *Paint,
    c: anytype,
    index: usize,
    pass: Pass,
    from: ?u16,
    shown: *zui.Frame,
) anyerror!void {
    const s = &c.scenes[index];
    const view = s.view();
    const first = c.steps.items.len;
    defer c.steps.shrinkRetainingCapacity(first);
    try s.steps(pass.logical(), from, &c.steps);
    const end = c.steps.items.len;
    for (first..end) |i| {
        const step = c.steps.items[i];
        const used = self.scratch.used;
        defer self.scratch.used = used;
        switch (step) {
            .draw => |r| {
                const items = view.instances[r.first..][0..r.count];
                raster.draw(pass, view, items, &c.atlas.arrays, shown);
            },
            .layer => |at| try self.group(c, index, pass, at, shown),
            .backdrop => |at| try self.backdrop(c, index, pass, at),
        }
    }
}

fn group(
    self: *Paint,
    c: anytype,
    index: usize,
    pass: Pass,
    at: u16,
    shown: *zui.Frame,
) !void {
    const s = &c.scenes[index];
    const n = &s.now.nodes.items[at];
    const fit = c.layerFit(s, at);
    const p = try self.scratch.obtain(c, fit.need[0], fit.need[1]);
    var layer = Layer{
        .image = p,
        .box = fit.box,
        .down = fit.down,
        .sheet_blend = shapes.packs(s.now.nodes.items, at, fit.need),
    };
    const size = layer.span();
    const sub = Pass{
        .target = p,
        .origin = fit.box[0..2].*,
        .phase = .{ 0, @intFromBool(layer.sheet_blend) },
        .view = .{ real(size[0]), real(size[1]) },
        .scale = pass.scale,
        .down = real(fit.down),
        .area = p.bounds(),
    };
    p.clear(sub.area, pixels.zero);
    c.target.session.metrics.raster_pixels += @intCast(sub.area.area());
    try self.scene(c, index, sub, at, shown);
    if (n.blur > 0) try layer.blur(&self.scratch, c, n.blur * pass.scale, true, 1);
    const own: ?zui.Clip = if (n.box()) |r| .{ .rect = r } else null;
    const clip = c.edge(if (n.fade == null) s.clipped(at) else own);
    filters.compose(c, pass, layer, 0, n.fade, .{ 1, 1 }, 1, clip);
}

fn remember(self: *Paint, c: anytype, entry: *Saved, layer: *const Layer, key: u64) void {
    self.resident -= entry.cost();
    entry.free(c.gpa);
    if (key == 0) return;
    const cost = layer.image.data.len + layer.soft.data.len;
    if (cost + self.resident + @sizeOf(glass.GpuParams) + 4 > glass.store_limit) return;
    entry.store(c.gpa, layer, key) catch return;
    self.resident += cost;
    c.target.session.metrics.copied_pixels += cost / 4;
}

fn backdrop(self: *Paint, c: anytype, index: usize, pass: Pass, at: u16) !void {
    const s = &c.scenes[index];
    const n = &s.now.nodes.items[at];
    const clip = c.edge(s.clipped(at));
    const corners = c.deviceBox(clip.rect);
    const visible = common.within(c, pass.origin, pass.view, corners, 0);
    const cut = Region.edges(common.texelBox(pass, visible)).overlap(pass.area);
    if (cut.area() == 0) return;
    const alpha = n.alpha * n.shade;
    const scale = pass.scale;
    var spec: ?Effect = if (n.effect == model.none) null else s.now.effects.items[n.effect];
    var down: u32 = 1;
    var entry: ?*Saved = null;
    if (spec) |*e| {
        if (e.* == .theme_wave and !zui.features.active.theme_wave) return;
        if (e.* != .theme_wave and !zui.features.active.glass) return;
        if (e.* == .glass and e.reads()) {
            for (self.wants.items) |w| {
                if (w.scene != index or w.node != at) continue;
                if (w.flat) {
                    e.glass = e.glass.flat();
                } else {
                    down = w.room.down;
                    if (!w.lens) entry = &self.saved.items[w.slot];
                }
                break;
            }
        }
    }
    const read = if (spec) |e| e.reads() else true;
    const margin = if (read) pad(spec, n, scale) else 0;
    const b = common.within(c, pass.origin, pass.view, corners, margin);
    const from = Region.edges(common.texelBox(pass, b)).overlap(pass.target.bounds());
    if (from.area() == 0) return;
    const w = (@as(u32, @intCast(from.w)) + down - 1) / down;
    const h = (@as(u32, @intCast(from.h)) + down - 1) / down;
    const radius = if (spec) |e| e.blurReach() else n.backdrop_blur;
    const size = [2]f32{ real(b[2] - b[0]), real(b[3] - b[1]) };
    const corner = [2]f32{ real(b[0]), real(b[1]) };
    var layer = Layer{
        .image = .{},
        .down = down,
        .box = .{ corner[0], corner[1], real(w * down), real(h * down) },
    };
    const key = if (entry != null) common.dependency(c, index, at, clip, b, down) else 0;
    const metrics = &c.target.session.metrics;
    if (key != 0 and entry.?.key == key) {
        layer.image = entry.?.image;
        layer.soft = entry.?.soft;
        metrics.cache_hits += 1;
    } else if (read) {
        const pane = if (spec) |e| e == .glass else false;
        const mip_step = @as(u32, 1) << (glass.lens_levels - 1);
        const aligned = if (pane) mip_step else glass.shrink(radius * scale);
        const width = std.mem.alignForward(u32, w, aligned);
        const height = std.mem.alignForward(u32, h, aligned);
        layer.image = try self.scratch.obtain(c, width, height);
        var part = layer.image;
        part.width = w;
        part.height = h;
        filters.resize(pass.target, from, part);
        filters.extend(layer.image, w, h);
        metrics.copied_pixels += @as(u64, width) * height;
        if (pane and spec.?.glass.source == .sharp) try layer.levels(&self.scratch, c);
        const frost = pane and spec.?.glass.source == .frost;
        const reach = radius * scale * @as(f32, if (frost) 2 else 1);
        if (reach > 0) {
            const shrink = @max(1, glass.shrink(reach) / down);
            try layer.blur(&self.scratch, c, reach, frost, shrink);
        }
        if (entry) |save| self.remember(c, save, &layer, key);
    } else {
        layer.image = try self.scratch.obtain(c, 1, 1);
        layer.image.clear(layer.image.bounds(), pixels.zero);
        layer.box = .{ 0, 0, 1, 1 };
    }
    if (spec) |e| {
        if (comptime !zui.features.needs_glass_pipeline) return;
        const texels = if (e.softens()) layer.soft else layer.image;
        var extent = size;
        if (read) {
            for (&extent, layer.span(), layer.box[2..4]) |*axis, full, used| {
                axis.* = axis.* * real(full) / used;
            }
        }
        const quad = .{ corner, extent };
        const params = common.paramsFor(scale, layer, texels, e, alpha, clip, quad);
        const keep = e == .glass and read and e.glass.keep_alpha;
        optics.draw(pass, &layer, texels, &params, cut, keep);
        metrics.raster_pixels += @intCast(cut.area());
    } else {
        const tone = [2]f32{ n.tone[0] * n.hue[0], n.tone[1] * n.hue[1] };
        filters.compose(c, pass, layer, radius, null, tone, alpha, clip);
    }
}
