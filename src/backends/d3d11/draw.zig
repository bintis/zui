// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const model = @import("../../scene.zig");
const damage = @import("../../damage.zig");
const api = @import("abi.zig");
const shapes = @import("../layers.zig");
const stats = @import("../native.zig");
const ops = @import("pass.zig");
const Commands = @import("pipelines.zig").Commands;
const Canvas = @import("root.zig").Canvas;
const Target = @import("root.zig").Target;
const Device = @import("device.zig");
const Image = @import("resources.zig").Image;
const Layer = ops.Layer;
const Pass = ops.Pass;
const Draw = @This();

geometry: @import("geometry.zig") = .{},
effects: @import("effects.zig") = .{},
layers: std.ArrayList(Layer) = .empty,
band: Image = .{},

pub fn close(self: *Draw, t: *Target) void {
    self.trim(t);
    self.geometry.close();
}

pub fn trim(self: *Draw, t: *Target) void {
    self.effects.close(t);
    self.band.free(t.device);
    for (self.layers.items) |*layer| layer.free(t.device);
    self.layers.clearAndFree(t.gpa);
}

pub fn prune(self: *Draw, t: *Target) void {
    self.effects.close(t);
    for (self.layers.items) |*layer| if (!layer.taken) layer.free(t.device);
}

pub fn rest(self: *Draw, c: *Canvas) bool {
    if (c.bands.active == null) self.band.free(c.target.device);
    const used = shapes.layered(&c.scenes);
    while (self.layers.items.len > used) {
        var last = self.layers.pop().?;
        last.free(c.target.device);
    }
    return false;
}

pub fn warm(self: *Draw, d: *Device) !void {
    try self.effects.warm(d);
}

pub fn largest(self: *const Draw) [5]stats.Layer {
    var top: [5]stats.Layer = @splat(.{});
    for (self.layers.items) |*layer| layer.info().rank(&top);
    return top;
}

pub fn account(self: *const Draw, m: *zui.Memory) void {
    for (self.layers.items) |*layer| m.layers += layer.info().bytes;
    m.layers += self.effects.memory() + self.band.bytes;
    m.records += self.geometry.memory() + self.effects.params.bytes;
}

fn logical(c: *const Canvas, r: zui.Region) zui.Rect {
    return c.logical(@floatFromInt(@Vector(4, i32){ r.x, r.y, r.w, r.h }));
}

pub fn draw(self: *Draw, c: *Canvas, shown: *zui.Frame) !void {
    const t = c.target;
    const d = t.device;
    try self.geometry.upload(c);
    t.mark(.commands);
    const whole = t.bounds();
    const boxes = if (t.whole) (&whole)[0..1] else t.damage[0..t.damaged];
    var logicals: [damage.limit]zui.Rect = undefined;
    var rects: [damage.limit]api.Rect = undefined;
    for (boxes, 0..) |box, i| {
        const region = damage.boxOf(box);
        logicals[i] = logical(c, region);
        rects[i] = .of(region);
    }
    const areas = logicals[0..boxes.len];
    var cmds = Commands.begin(d);
    defer cmds.finish();
    self.effects.begin(c);
    const depth = try self.assign(c, areas);
    t.mark(.made);
    try self.paint(c, &cmds, depth, shown);
    try self.scroll(c, &cmds, shown);
    t.mark(.layers);
    cmds.output(null);
    d.clear(t.canvas.rtv, t.session.clear, if (t.whole) &.{} else rects[0..boxes.len]);
    for (boxes, areas) |box, rect| {
        var pass = Pass.start(&t.canvas, 0);
        pass.area = damage.boxOf(box);
        t.session.metrics.raster_pixels += @intCast(pass.area.area());
        for (0..c.scenes.len) |index| {
            pass.scene = index;
            if (c.bands.active == index) {
                for (c.bands.sides(pass.area)) |side| {
                    if (side.area() == 0) continue;
                    var strip = pass;
                    strip.area = side;
                    try self.run(c, &cmds, strip, logical(c, side), 0, shown);
                }
                self.show(c, &cmds, pass.area);
            } else try self.run(c, &cmds, pass, rect, null, shown);
        }
    }
}

fn assign(self: *Draw, c: *Canvas, areas: []const zui.Rect) !u8 {
    const used = shapes.mark(c, areas);
    while (self.layers.items.len < used) try self.layers.append(c.gpa, .{});
    if (!c.owns) _ = self.rest(c);
    for (self.layers.items) |*layer| layer.taken = false;
    var depth: u8 = 0;
    const pending = model.none - 1;
    for ([2]bool{ true, false }) |cached| {
        var next: usize = 0;
        for (&c.scenes) |*s| for (s.now.nodes.items, 0..) |*n, i| {
            if (n.image == model.none or (!cached and n.image != pending)) continue;
            const at: u16 = @intCast(i);
            const fit = c.layerFit(s, at);
            const key = s.layerKey(at, fit.box);
            const slot = if (cached) match: {
                if (key != 0) {
                    for (self.layers.items, 0..) |*layer, j| {
                        if (!layer.taken and layer.key == key) break :match j;
                    }
                }
                n.image = pending;
                continue;
            } else free: {
                while (self.layers.items[next].taken) next += 1;
                break :free next;
            };
            const layer = &self.layers.items[slot];
            n.image = @intCast(slot);
            layer.taken = true;
            layer.tag = n.tag;
            layer.sheet_blend = shapes.packs(s.now.nodes.items, at, fit.need);
            layer.want = key;
            layer.box = fit.box;
            layer.down = fit.down;
            if (cached) {
                c.target.session.metrics.cache_hits += 1;
                continue;
            }
            layer.key = 0;
            depth = @max(depth, n.depth);
            try layer.claim(c, fit.need[0], fit.need[1], 1);
            if (n.blur <= 0) layer.soft.free(c.target.device);
        };
    }
    return depth;
}

fn paint(self: *Draw, c: *Canvas, cmds: *Commands, depth: u8, shown: *zui.Frame) !void {
    var level = depth;
    while (level != 0) : (level -= 1) {
        for (&c.scenes, 0..) |*s, index| for (s.now.nodes.items, 0..) |*n, i| {
            if (n.image == model.none or n.depth != level) continue;
            const layer = &self.layers.items[n.image];
            if (layer.key != 0) continue;
            const image = &layer.image;
            var pass = Pass.start(image, index);
            for (&pass.view, layer.span()) |*side, long| side.* = @floatFromInt(long);
            pass.origin = layer.box[0..2].*;
            cmds.d.clear(image.rtv, @splat(0), &.{});
            c.target.session.metrics.raster_pixels += @intCast(pass.area.area());
            try self.run(c, cmds, pass, c.logical(layer.box), @intCast(i), shown);
            if (n.blur > 0) try ops.blur(c, cmds, layer, n.blur * c.size.scale, true, 1);
            layer.key = layer.want;
        };
    }
}

fn run(
    self: *Draw,
    c: *Canvas,
    cmds: *Commands,
    pass: Pass,
    rect: zui.Rect,
    from: ?u16,
    shown: *zui.Frame,
) !void {
    const s = &c.scenes[pass.scene];
    c.steps.clearRetainingCapacity();
    try s.steps(rect, from, &c.steps);
    if (c.steps.items.len == 0) return;
    pass.apply(cmds);
    for (c.steps.items) |step| switch (step) {
        .draw => |range| {
            if (cmds.current != .main) {
                cmds.program(.main, .over);
                self.geometry.bind(cmds.*);
            }
            self.geometry.draw(cmds.*, c, pass, range);
            shown.instances += range.count;
            shown.draws += 1;
        },
        .layer => |at| {
            const n = s.now.nodes.items[at];
            if (n.image == model.none) continue;
            const layer = self.layers.items[n.image];
            const own: ?zui.Clip = if (n.box()) |r| .{ .rect = r } else null;
            const clip = c.edge(if (n.fade == null) s.clipped(at) else own);
            ops.composite(c, cmds, pass, layer, 0, n.fade, .{ 1, 1 }, 1, clip);
        },
        .backdrop => |at| {
            try self.effects.paint(c, cmds, pass, at);
            pass.apply(cmds);
        },
    };
}

fn scroll(self: *Draw, c: *Canvas, cmds: *Commands, shown: *zui.Frame) !void {
    const bands = &c.bands;
    if (!bands.begin(c)) return;
    if (cmds.d.extension == null) return bands.invalidate();
    const plan = &bands.plan;
    const w: u32 = @intCast(plan.viewport.w);
    const h: u32 = @intCast(plan.viewport.h);
    const fresh = self.band.resize(cmds.d, w, h, 1) catch return bands.invalidate();
    if (fresh and plan.reused() > 0) return bands.invalidate();
    if (fresh) c.target.session.metrics.new_surfaces += 1;
    for (plan.parts()) |edit| {
        const split = plan.map(edit);
        for (split.parts()) |part| {
            const r = part.screen;
            var pass = Pass.start(&self.band, bands.active.?);
            pass.area = .{ .x = part.x, .y = part.y, .w = r.w, .h = r.h };
            pass.viewport = .{ c.target.width, c.target.height };
            pass.view = .{ @floatFromInt(c.target.width), @floatFromInt(c.target.height) };
            pass.offset = .{ @floatFromInt(part.x - r.x), @floatFromInt(part.y - r.y) };
            cmds.d.clear(self.band.rtv, @splat(0), &.{.of(pass.area)});
            try self.run(c, cmds, pass, logical(c, r), 0, shown);
            c.target.session.metrics.raster_pixels += @intCast(r.area());
        }
    }
    c.target.session.metrics.scroll_pixels = plan.reused();
    if (plan.reused() != 0) c.target.session.metrics.cache_hits += 1;
}

fn show(self: *Draw, c: *Canvas, cmds: *Commands, area: zui.Region) void {
    const split = c.bands.plan.map(area);
    if (split.count == 0) return;
    cmds.output(null);
    const to = c.target.canvas.handle;
    for (split.parts()) |piece| {
        const r = piece.screen;
        const w: u32 = @intCast(r.w);
        const h: u32 = @intCast(r.h);
        const box = api.Box.of(@intCast(piece.x), @intCast(piece.y), w, h);
        cmds.d.copy(to, @intCast(r.x), @intCast(r.y), self.band.handle, box);
    }
}

test "largest preserves the group and ranks layer storage including the blur surface" {
    const t = std.testing;
    var d = Draw{};
    defer d.layers.deinit(t.allocator);
    for (1..7) |index| {
        const width: u32 = @intCast(index * 8);
        try d.layers.append(t.allocator, .{
            .image = .{ .width = width, .height = 8, .bytes = width * 32 },
            .box = .{ 2, 3, @floatFromInt(width), 8 },
            .tag = @intCast(index),
        });
    }
    d.layers.items[0].soft.bytes = 2048;
    const top = d.largest();
    try t.expectEqual(1, top[0].tag);
    try t.expectEqual(2304, top[0].held());
    try t.expectEqual([4]f32{ 2, 3, 8, 8 }, top[0].box);
    try t.expectEqual(48, top[1].image.width);
    try t.expectEqual(8, top[1].image.height);
    try t.expectEqual(3, top[4].tag);
}
