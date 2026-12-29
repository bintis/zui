// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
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

pub fn draw(
    g: *const Geometry,
    cmds: pipes.Commands,
    c: *Canvas,
    pass: anytype,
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
    cmds.push(layout.Push{
        .view = pass.view,
        .origin = pass.origin,
        .scale = c.size.scale,
        .now = c.now,
        .bases = bases,
        .instance_base = base + range.first,
    });
    cmds.batch(range.count);
}
