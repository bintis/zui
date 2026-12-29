// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const model = @import("../../scene.zig");
const glass = @import("../../glass.zig");
const common = @import("../effects.zig");
const pass_ops = @import("pass.zig");
const pipes = @import("pipelines.zig");
const api = @import("abi.zig");
const Layer = pass_ops.Layer;
const Pass = pass_ops.Pass;
const Canvas = @import("root.zig").Canvas;
const Target = @import("root.zig").Target;
const Device = @import("device.zig");
const Effects = @This();

plain: Layer = .{},
lens: Layer = .{},
flat: Layer = .{},
panes: std.ArrayList(Layer) = .empty,
wants: std.ArrayList(common.Want) = .empty,
params: pipes.Raw = .{},
planned: bool = false,

pub fn close(g: *Effects, t: *Target) void {
    g.plain.free(t.device);
    g.lens.free(t.device);
    g.flat.free(t.device);
    g.params.free();
    for (g.panes.items) |*l| l.free(t.device);
    g.panes.deinit(t.gpa);
    g.wants.deinit(t.gpa);
    g.* = .{};
}

pub fn memory(g: *const Effects) u64 {
    var used = g.plain.info().bytes + g.lens.info().bytes + g.flat.info().bytes;
    for (g.panes.items) |*l| used += l.info().bytes;
    return used;
}

pub fn warm(g: *Effects, d: *Device) !void {
    _ = try g.params.ensure(d, @sizeOf(glass.GpuParams));
}

fn plan(g: *Effects, c: *Canvas) !void {
    const d = c.target.device;
    try g.warm(d);
    const lensed = try common.requirements(c, &g.wants, g.params.bytes + 4, 4);
    if (!lensed) g.lens.free(d);
    var count: usize = 0;
    for (g.wants.items) |*want| {
        if (want.lens or want.flat) continue;
        if (g.panes.items.len == count) try g.panes.append(c.gpa, .{});
        want.slot = count;
        const slot = &g.panes.items[count];
        if (!want.room.fits(.{ slot.image.width, slot.image.height })) slot.free(d);
        count += 1;
    }
    while (g.panes.items.len > count) {
        var old = g.panes.pop().?;
        old.free(d);
    }
    g.planned = true;
}

pub fn begin(g: *Effects, c: *Canvas) void {
    g.planned = false;
    for (&c.scenes) |*s| if (s.now.effects.items.len != 0) return;
    if (g.panes.items.len != 0 or g.lens.image.handle != null) g.close(c.target);
}

fn prepare(
    g: *Effects,
    c: *Canvas,
    index: usize,
    node: u16,
    down: *u32,
) !?*Layer {
    if (!g.planned) try g.plan(c);
    for (g.wants.items) |w| {
        if (w.scene != index or w.node != node) continue;
        if (w.flat) return null;
        const dest = if (w.lens) &g.lens else &g.panes.items[w.slot];
        const width = std.mem.alignForward(u32, w.room.size[0], 16);
        const height = std.mem.alignForward(u32, w.room.size[1], 16);
        try dest.claim(c, width, height, if (w.lens) glass.lens_levels else 1);
        down.* = w.room.down;
        return dest;
    }
    return null;
}

fn compose(
    g: *Effects,
    c: *Canvas,
    cmds: *pipes.Commands,
    p: Pass,
    layer: *Layer,
    e: glass.Effect,
    alpha: f32,
    k: zui.Clip,
    quad: [2][2]f32,
    cut: zui.Region,
) !void {
    if (cut.area() == 0) return;
    try g.warm(cmds.d);
    const softened = e.softens() and layer.soft.srv != null;
    const texels = if (softened) layer.soft else layer.image;
    const data = common.paramsFor(c.size.scale, layer, texels, e, alpha, k, quad);
    const bytes = std.mem.asBytes(&data);
    g.params.update(cmds.d, 0, bytes);
    c.target.session.metrics.staged_bytes += bytes.len;
    p.apply(cmds);
    cmds.scissor(cut);
    const keeps = e == .glass and e.glass.keep_alpha and e.reads();
    for ([2]bool{ true, false }) |veil| {
        if (veil and !keeps) continue;
        cmds.program(.glass, if (keeps and !veil) .keep_alpha else .over);
        cmds.bind(8, 0, &.{ layer.image.srv, texels.srv, g.params.srv });
        cmds.push(common.pushFor(p, quad, 0, veil));
        cmds.quad(4);
    }
    cmds.scissor(p.area);
}

fn backdrop(
    c: *Canvas,
    cmds: *pipes.Commands,
    p: Pass,
    l: *Layer,
    down: u32,
    e: glass.Effect,
    bounds: [4]i32,
) !void {
    const from = common.texelBox(p, bounds);
    const step: i32 = @intCast(down);
    const w = @divTrunc(bounds[2] - bounds[0] + step - 1, step);
    const h = @divTrunc(bounds[3] - bounds[1] + step - 1, step);
    if (w <= 0 or h <= 0 or w > l.image.width or h > l.image.height) return error.Unavailable;
    l.down = down;
    const spot = @Vector(4, i32){ bounds[0], bounds[1], w * step, h * step };
    l.box = @as(@Vector(4, f32), @floatFromInt(spot));
    cmds.output(null);
    const x: u32 = @intCast(from[0]);
    const y: u32 = @intCast(from[1]);
    if (w == from[2] - from[0] and h == from[3] - from[1]) {
        cmds.d.copy(l.image.handle, 0, 0, p.target.handle, .of(x, y, @intCast(w), @intCast(h)));
    } else {
        pass_ops.resize(cmds, p.target, from, &l.image, @intCast(w), @intCast(h));
        c.target.session.metrics.raster_pixels += @as(u64, @intCast(w)) * @as(u64, @intCast(h));
        cmds.output(null);
    }
    if (e.glass.source == .sharp) cmds.d.generate(l.image.srv);
    const frosted = e.glass.source == .frost;
    const factor: f32 = if (frosted) 2 else 1;
    const reach = e.blurReach() * c.size.scale * factor;
    if (reach > 0) {
        const shrink = @max(1, glass.shrink(reach) / l.down);
        try pass_ops.blur(c, cmds, l, reach, frosted, shrink);
    }
}

fn pane(
    g: *Effects,
    c: *Canvas,
    cmds: *pipes.Commands,
    p: Pass,
    at: u16,
    spec: glass.Effect,
    clip: zui.Clip,
    alpha: f32,
) !void {
    const corners = c.deviceBox(clip.rect);
    const visible = common.within(c, p.origin, p.view, corners, 0);
    if (visible[2] <= visible[0] or visible[3] <= visible[1]) return;
    const cut = zui.Region.edges(common.texelBox(p, visible)).overlap(p.area);
    if (cut.area() == 0) return;
    var e = spec;
    var layer = &g.flat;
    var b = visible;
    var down: u32 = 1;
    if (e.reads()) {
        if (try g.prepare(c, p.scene, at, &down)) |found| {
            layer = found;
            b = common.within(c, p.origin, p.view, corners, e.padPixels(c.size.scale));
            const key = common.cacheKey(c, p, p.area, at, clip, b, down);
            if (key != 0 and layer.key == key) {
                c.target.session.metrics.cache_hits += 1;
            } else {
                layer.key = 0;
                try backdrop(c, cmds, p, layer, down, e, b);
                layer.key = key;
            }
        } else e.glass = e.glass.flat();
    }
    var size = [2]f32{ @floatFromInt(b[2] - b[0]), @floatFromInt(b[3] - b[1]) };
    if (e.reads()) {
        for (&size, layer.span(), layer.box[2..4]) |*n, full, used| {
            n.* = n.* * @as(f32, @floatFromInt(full)) / used;
        }
    } else if (layer.image.handle == null) {
        try layer.claim(c, 1, 1, 1);
        cmds.d.clear(layer.image.rtv, @splat(0), &.{});
        layer.box = .{ 0, 0, 1, 1 };
    }
    const corner = [2]f32{ @floatFromInt(b[0]), @floatFromInt(b[1]) };
    try g.compose(c, cmds, p, layer, e, alpha, clip, .{ corner, size }, cut);
}

pub fn paint(g: *Effects, c: *Canvas, cmds: *pipes.Commands, p: Pass, at: u16) !void {
    const s = &c.scenes[p.scene];
    const n = s.now.nodes.items[at];
    const scale = c.size.scale;
    const clip = c.edge(s.clipped(at));
    const alpha = n.alpha * n.shade;
    const list = s.now.effects.items;
    const effect: ?glass.Effect = if (n.effect == model.none) null else list[n.effect];
    if (effect) |e| {
        if (e == .glass and zui.features.active.glass) {
            return g.pane(c, cmds, p, at, e, clip, alpha);
        }
        if (e == .theme_wave and !zui.features.active.theme_wave) return;
        if (e != .theme_wave and !zui.features.active.glass) return;
    }
    const radius = if (effect) |e| e.blurReach() else n.backdrop_blur;
    const ordinary: i32 = @intFromFloat(@ceil(radius * scale));
    const pad = if (effect) |e| e.padPixels(scale) else ordinary;
    const bounds = common.within(c, p.origin, p.view, c.deviceBox(clip.rect), pad);
    const b = common.texelBox(p, bounds);
    if (b[2] <= b[0] or b[3] <= b[1]) return;
    const w: u32 = @intCast(b[2] - b[0]);
    const h: u32 = @intCast(b[3] - b[1]);
    const layer = &g.plain;
    const width = std.mem.alignForward(u32, @max(layer.image.width, w), 4);
    const height = std.mem.alignForward(u32, @max(layer.image.height, h), 4);
    try layer.claim(c, width, height, 1);
    const corner = [2]f32{ @floatFromInt(bounds[0]), @floatFromInt(bounds[1]) };
    layer.box = .{ corner[0], corner[1], @floatFromInt(w), @floatFromInt(h) };
    cmds.output(null);
    const region = api.Box.of(@intCast(b[0]), @intCast(b[1]), w, h);
    cmds.d.copy(layer.image.handle, 0, 0, p.target.handle, region);
    const reach = radius * scale;
    if (reach > 0) try pass_ops.blur(c, cmds, layer, reach, false, glass.shrink(reach));
    if (effect) |e| {
        if (comptime zui.features.needs_glass_pipeline) {
            const size = [2]f32{ @floatFromInt(width), @floatFromInt(height) };
            try g.compose(c, cmds, p, layer, e, alpha, clip, .{ corner, size }, p.area);
        }
    } else {
        const tone = [2]f32{ n.tone[0] * n.hue[0], n.tone[1] * n.hue[1] };
        pass_ops.composite(c, cmds, p, layer.*, radius, null, tone, alpha, clip);
    }
}
