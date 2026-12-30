// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const model = @import("../../scene.zig");
const Rect = @import("../../root.zig").Rect;
const tex = @import("../../textures.zig");
const api = @import("abi.zig");
const pipes = @import("pipelines.zig");
const layout = @import("../commands.zig");
const Store = struct {
    raw: pipes.Raw = .{},
    base: [4]u32 = @splat(0),
    room: [4]u32 = @splat(0),
};
const Record = layout.Record;
const strides = layout.strides;
const Canvas = @import("root.zig").Canvas;
const Geometry = @This();

tables: [5]Store = @splat(.{}),
views: [5]api.Ref = @splat(null),
pictures: [tex.arrays]api.Ref = @splat(null),

pub fn close(g: *Geometry) void {
    for (&g.tables) |*t| t.raw.free();
    g.* = .{};
}

pub fn memory(g: *const Geometry) u64 {
    var bytes: u64 = 0;
    for (&g.tables) |*t| bytes += t.raw.bytes;
    return bytes;
}

pub fn upload(g: *Geometry, c: *Canvas) !void {
    for (&c.scenes, 0..) |*s, i| {
        if (s.moved) try s.records(c.epoch_ns, &c.transforms[i], &c.motions[i]);
    }
    for (std.enums.values(Record)) |kind| try g.write(c, kind);
    for (&c.scenes) |*s| {
        s.fresh = false;
        s.moved = false;
    }
    for (&g.pictures, &c.atlas.arrays) |*slot, *image| slot.* = image.srv;
}

fn data(c: *const Canvas, kind: Record, i: usize) []const u8 {
    const bytes = std.mem.sliceAsBytes;
    const now = &c.scenes[i].now;
    return switch (kind) {
        .instances => bytes(now.instances.items),
        .clips => bytes(now.clips.items),
        .gradients => bytes(now.gradients.items),
        .transforms => bytes(c.transforms[i].items),
        .motions => bytes(c.motions[i].items),
    };
}

fn write(g: *Geometry, c: *Canvas, kind: Record) !void {
    const d = c.target.device;
    const at = @backingInt(kind);
    const store = &g.tables[at];
    const stride = strides[at];
    const moving = kind == .transforms or kind == .motions;
    var changed = store.raw.buffer == null;
    var desired = store.room;
    var size: u64 = 0;
    for (&desired, 0..) |*n, i| {
        const count = data(c, kind, i).len / stride;
        if (count > 0x10000000) return error.OutOfMemory;
        if (count > n.*) {
            const length: u32 = @intCast(count);
            n.* = std.math.ceilPowerOfTwoAssert(u32, @max(length, 8));
            changed = true;
        }
        size += @as(u64, n.*) * stride;
    }
    if (size > 1 << 30) return error.OutOfMemory;
    if (changed) {
        _ = try store.raw.ensure(d, @intCast(size));
        g.views[at] = store.raw.srv;
        store.room = desired;
        var base: u32 = 0;
        for (&store.base, desired) |*value, n| {
            value.* = base;
            base += n;
        }
    }
    if (kind == .instances) {
        if (changed) for (&c.scenes) |*s| {
            @memset(s.sent.items, 0);
        };
        return;
    }
    for (&c.scenes, 0..) |*s, i| {
        if (!changed and !(if (moving) s.moved else s.fresh)) continue;
        const bytes = data(c, kind, i);
        store.raw.update(d, stride * store.base[i], bytes);
        c.target.session.metrics.staged_bytes += bytes.len;
    }
}

pub fn bind(g: *const Geometry, cmds: pipes.Commands) void {
    cmds.bind(25, 0, &g.views);
    cmds.bind(8, 0, &g.views);
    cmds.bind(8, 5, &g.pictures);
}

const Linear = extern struct {
    count: u32 = 0,
    span: [4]f32 = @splat(0),
    stops: [4]f32 = @splat(0),
    colors: [4]u32 = @splat(0),
    radii: [4]f32 = @splat(0),
    width: f32 = 0,
    edge: u32 = 0,
    border: u32 = 0,

    fn select(
        o: *const model.Instance,
        gradients: []const model.GradientRecord,
        area: Rect,
        scale: f32,
    ) Linear {
        if (o.flags != model.flag_gradient or o.kind != .box or o.layer != 0) return .{};
        if (o.transform != model.none or o.clip != model.none or o.opacity != 1) return .{};
        if (o.tone[0] != 128 or o.tone[1] != 128 or o.fill >= gradients.len) return .{};
        const g = &gradients[o.fill];
        if (g.kind != 0 or g.count > 4 or g.count < 2) return .{};
        if (!(scale > 0 and scale < 1024)) return .{};
        const p: @Vector(4, f32) = o.rect;
        if (!(@reduce(.Max, @abs(p)) * scale < 1048576)) return .{};
        const radii: @Vector(4, f16) = o.radii;
        const radius: f32 = @floatCast(@reduce(.Max, radii));
        const margin = @max(0, @as(f32, o.edge_width)) + @max(0, radius) * 0.5 + 2 / scale;
        const inside = area.x >= p[0] + margin and area.y >= p[1] + margin and
            area.x + area.w <= p[0] + p[2] - margin and
            area.y + area.h <= p[1] + p[3] - margin;
        if (!std.math.isFinite(g.params[0]) or !std.math.isFinite(g.params[1])) return .{};
        for (0..g.count) |i| {
            if (g.colors[i] >> 24 != 255 or !std.math.isFinite(g.positions[i])) return .{};
            if (i != 0 and g.positions[i] < g.positions[i - 1]) return .{};
        }
        return .{
            .span = .{ p[2], p[3], g.params[0], g.params[1] },
            .count = g.count,
            .stops = g.positions[0..4].*,
            .colors = g.colors[0..4].*,
            .radii = @as(@Vector(4, f32), @floatCast(radii)),
            .width = o.edge_width,
            .edge = o.edge_color,
            .border = @intFromBool(!inside),
        };
    }
};

const Block = extern struct {
    info: layout.Push,
    linear: Linear = .{},
};

comptime {
    std.debug.assert(@offsetOf(Block, "linear") == 44);
    std.debug.assert(@sizeOf(Block) == 124);
}

pub fn draw(
    g: *const Geometry,
    cmds: pipes.Commands,
    c: *Canvas,
    pass: anytype,
    area: Rect,
    range: anytype,
) void {
    const s = &c.scenes[pass.scene];
    const store = &g.tables[0];
    const base = store.base[pass.scene];
    var pages = layout.Pages.pending(s, range.first, range.count);
    while (pages.next()) |part| {
        const items = s.now.instances.items[part[0]..part[1]];
        const bytes = std.mem.sliceAsBytes(items);
        const offset = (@as(usize, base) + part[0]) * strides[0];
        store.raw.update(cmds.d, @intCast(offset), bytes);
        c.target.session.metrics.staged_bytes += bytes.len;
        pages.finish(part[1]);
    }
    var bases: [4]u32 = undefined;
    for (&bases, g.tables[1..]) |*dest, *table| dest.* = table.base[pass.scene];
    var block = Block{ .info = .{
        .view = pass.view,
        .origin = pass.origin,
        .scale = c.size.scale,
        .now = c.now,
        .bases = bases,
        .instance_base = base + range.first,
    } };
    if (pass.target == &c.target.canvas and pass.viewport == null and range.count != 0) {
        const o = &s.now.instances.items[range.first];
        block.linear = Linear.select(o, s.now.gradients.items, area, c.size.scale);
    }
    cmds.push(block);
    cmds.batch(6, range.count);
}

test "constant paint preserves border coverage outside the opaque interior" {
    const expect = std.testing.expect;
    const o = model.Instance{
        .rect = .{ 0, 0, 200, 100 },
        .kind = .box,
        .flags = model.flag_gradient,
        .transform = model.none,
        .clip = model.none,
        .opacity = 1,
        .tone = .{ 128, 128 },
    };
    const g = model.GradientRecord{
        .kind = 0,
        .count = 4,
        .params = .{ 1, 0, 0, 0 },
        .colors = .{ 0xff000000, 0xff444444, 0xff222222, 0xffffffff, 0, 0, 0, 0 },
        .positions = .{ 0, 0.5, 0.5, 1, 0, 0, 0, 0 },
    };
    const r = Rect{ .x = 2, .y = 2, .w = 196, .h = 96 };
    const paint = Linear.select(&o, &.{g}, r, 1);
    try expect(paint.count == 4 and paint.span[0] == 200 and paint.colors[2] == g.colors[2]);
    try expect(Linear.select(&o, &.{}, r, 1).count == 0);
    try expect(Linear.select(&o, &.{g}, r, 0.5).border == 1);
    try expect(Linear.select(&o, &.{g}, r, std.math.nan(f32)).count == 0);
    var box = o;
    box.radii[2] = 1;
    const rounded = Linear.select(&box, &.{g}, r, 1);
    try expect(rounded.border == 1 and rounded.radii[2] == 1);
    box.radii[2] = 0;
    box.edge_width = 1;
    box.edge_color = 0xc0807060;
    const stroke = Linear.select(&box, &.{g}, r, 1);
    try expect(stroke.border == 1 and stroke.width == 1 and stroke.edge == box.edge_color);
    var edge = r;
    edge.w += 1;
    try expect(Linear.select(&o, &.{g}, edge, 1).border == 1);
    try expect(Linear.select(&o, &.{g}, edge, 2).border == 0);
    inline for (.{
        .{ .opacity = 0.5 },
        .{ .transform = 0 },
        .{ .clip = 0 },
        .{ .tone = .{ 127, 128 } },
        .{ .layer = 1 },
        .{ .flags = model.flag_gradient | model.flag_faded },
        .{ .kind = .mask },
    }) |overrides| {
        var item = o;
        inline for (@typeInfo(@TypeOf(overrides)).@"struct".field_names) |name| {
            @field(item, name) = @field(overrides, name);
        }
        try expect(Linear.select(&item, &.{g}, r, 1).count == 0);
    }
    var ramp = g;
    ramp.kind = 1;
    try expect(Linear.select(&o, &.{ramp}, r, 1).count == 0);
    ramp.kind = 0;
    for (1..6) |n| {
        ramp.count = @intCast(n);
        const count = Linear.select(&o, &.{ramp}, r, 1).count;
        try expect(count == if (n == 1 or n == 5) 0 else n);
    }
    ramp = g;
    ramp.positions[2] = 0.25;
    try expect(Linear.select(&o, &.{ramp}, r, 1).count == 0);
    ramp = g;
    ramp.colors[3] = 0x7fffffff;
    try expect(Linear.select(&o, &.{ramp}, r, 1).count == 0);
}
