// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const api = @import("abi.zig");
const Device = @import("device.zig");
const Image = @import("resources.zig").Image;
const pipes = @import("pipelines.zig");
const shapes = @import("../layers.zig");
const Filter = @import("../commands.zig").Filter;
const Canvas = @import("root.zig").Canvas;
const stats = @import("../native.zig");

pub const Layer = struct {
    image: Image = .{},
    soft: Image = .{},
    box: [4]f32 = @splat(0),
    down: u32 = 1,
    key: u64 = 0,
    want: u64 = 0,
    tag: zui.Tag = 0,
    taken: bool = false,
    sheet_blend: bool = false,

    pub const span = shapes.span;
    pub const limit = shapes.limit;

    pub fn free(self: *Layer, d: *Device) void {
        self.image.free(d);
        self.soft.free(d);
        self.* = .{};
    }

    pub fn info(self: *const Layer) stats.Layer {
        return .{
            .key = self.key,
            .tag = self.tag,
            .box = self.box,
            .image = .{ .width = self.image.width, .height = self.image.height },
            .bytes = self.image.bytes + self.soft.bytes,
        };
    }

    pub fn claim(self: *Layer, c: *Canvas, w: u32, h: u32, levels: u32) !void {
        const d = c.target.device;
        if (!try self.image.resize(d, w, h, levels)) return;
        self.key = 0;
        c.target.session.metrics.new_surfaces += 1;
    }
};

pub const Pass = struct {
    scene: usize,
    view: [2]f32,
    origin: [2]f32 = @splat(0),
    target: *Image,
    area: zui.Region,
    viewport: ?[2]u32 = null,
    offset: [2]f32 = @splat(0),

    pub fn start(image: *Image, scene: usize) Pass {
        return .{
            .scene = scene,
            .view = .{ @floatFromInt(image.width), @floatFromInt(image.height) },
            .target = image,
            .area = .{ .w = @intCast(image.width), .h = @intCast(image.height) },
        };
    }

    pub fn apply(p: Pass, cmds: *pipes.Commands) void {
        cmds.output(p.target.rtv);
        const size = p.viewport orelse [2]u32{ p.target.width, p.target.height };
        cmds.volume(.{
            .x = p.offset[0],
            .y = p.offset[1],
            .width = @floatFromInt(size[0]),
            .height = @floatFromInt(size[1]),
        });
        cmds.scissor(p.area);
    }
};

pub fn filter(
    cmds: *pipes.Commands,
    source: api.Ref,
    params: Filter,
    whole: bool,
    mode: pipes.Mixing,
) void {
    cmds.program(.filter, mode);
    var values = params;
    const ways: []const f32 = if (whole) &.{1} else &.{ 1, -1 };
    for (ways) |way| {
        values.destination[3] *= way;
        cmds.bind(8, 0, &.{source});
        cmds.push(values);
        cmds.quad(if (whole) 4 else 6);
    }
}

pub fn composite(
    c: *Canvas,
    cmds: *pipes.Commands,
    pass: Pass,
    layer: Layer,
    radius: f32,
    fade: ?[4]f32,
    tone: [2]f32,
    alpha: f32,
    k: zui.Clip,
) void {
    const setup = shapes.compose(c, pass, pass.area, layer, radius, fade, tone, alpha, k);
    const plan = setup orelse return;
    pass.apply(cmds);
    cmds.scissor(plan.cut);
    const source = if (radius > 0) layer.soft.srv else layer.image.srv;
    filter(cmds, source, plan.values, plan.whole, .over);
    cmds.scissor(pass.area);
}

pub fn resize(
    cmds: *pipes.Commands,
    src: *const Image,
    part: [4]i32,
    to: *Image,
    w: u32,
    h: u32,
) void {
    const width: f32 = @floatFromInt(src.width);
    const height: f32 = @floatFromInt(src.height);
    const dx: f32 = @floatFromInt(w);
    const dy: f32 = @floatFromInt(h);
    var output = Pass.start(to, 0);
    output.viewport = .{ w, h };
    output.area = .{ .w = @intCast(w), .h = @intCast(h) };
    output.apply(cmds);
    const sides: @Vector(4, f32) = @floatFromInt(@as(@Vector(4, i32), part));
    filter(cmds, src.srv, .{
        .destination = .{ -1, -1, 2, 2 },
        .edge_width = @splat(0),
        .edge_box = .{ -1e6, -1e6, 2e6, 2e6 },
        .spot = .{ 0, 0, 1 / dx, 1 / dy },
        .source = .{
            sides[0] / width,
            sides[1] / height,
            (sides[2] - sides[0]) / width,
            (sides[3] - sides[1]) / height,
        },
        .filter_value = .{ 1, 1, 1, 0 },
    }, true, .replace);
}

pub fn blur(
    c: *Canvas,
    cmds: *pipes.Commands,
    layer: *Layer,
    reach: f32,
    both: bool,
    shrink: u32,
) !void {
    const width = @max(1, layer.image.width / shrink);
    const height = @max(1, layer.image.height / shrink);
    const d = c.target.device;
    if (try layer.soft.resize(d, width, height, 1)) c.target.session.metrics.new_surfaces += 1;
    const size = layer.span();
    const wide: f32 = @floatFromInt(size[0]);
    const high: f32 = @floatFromInt(size[1]);
    const across = [2]f32{ reach / 12 / wide, 0 };
    const bounds = layer.limit(layer.image);
    sweep(c, cmds, &layer.image, &layer.soft, across, bounds, layer.sheet_blend);
    if (both) {
        const step = [2]f32{ 0, reach / 12 / high };
        const edge = layer.limit(layer.soft);
        sweep(c, cmds, &layer.soft, &layer.image, step, edge, layer.sheet_blend);
    }
}

fn sweep(
    c: *Canvas,
    cmds: *pipes.Commands,
    from: *const Image,
    to: *Image,
    step: [2]f32,
    most: [2]f32,
    sheet: bool,
) void {
    var output = Pass.start(to, 0);
    var extent: [2]i32 = undefined;
    for (&extent, output.view, most) |*n, max, bound| {
        const end = std.math.clamp(bound, 0, 1) * max + 1.5;
        n.* = @intFromFloat(@min(max, @max(1, @ceil(end))));
    }
    output.area = .{ .w = extent[0], .h = extent[1] };
    output.apply(cmds);
    c.target.session.metrics.blur_passes += 1;
    c.target.session.metrics.raster_pixels += @intCast(output.area.area());
    const over = sheet and step[1] > 0;
    if (!over and (to.width != extent[0] or to.height != extent[1])) {
        cmds.d.clear(to.rtv, @splat(0), &.{});
    }
    filter(cmds, from.srv, .{
        .destination = .{ -1, -1, 2, 2 },
        .edge_width = @splat(0),
        .edge_box = .{ -1e6, -1e6, 2e6, 2e6 },
        .spot = .{ 0, 0, 1 / output.view[0], 1 / output.view[1] },
        .filter_value = .{ 1, 1, 1, 0 },
        .blur = .{ step[0], step[1], most[0], most[1] },
        .grain = if (sheet) 0 else 0.99 / 255.0,
    }, true, if (over) .over else .replace);
}
