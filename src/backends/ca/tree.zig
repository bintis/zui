// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const api = @import("abi.zig");
const pixels = @import("pixels.zig");
const pool = @import("pool.zig");
const areas = @import("../../damage.zig");
const stats = @import("../native.zig");
const Device = @import("resources.zig").Device;
const Allocator = std.mem.Allocator;
const Storage = pool.Storage;
const Tree = @This();
const Id = api.Id;
const msg = api.msg;

pub const Key = struct {
    owner: u64,
    scene: u8,
    run: u32,
    tile: u32,
    tag: zui.Tag = 0,
    part: u8 = 0,
};

pub const Item = struct {
    key: Key,
    version: u64,
    frame: zui.Region,
    source: zui.Region = .{},
    opacity: f32 = 1,
    color: ?zui.Color = null,
    content: ?*Storage = null,
    layer: Id = null,
    tint: Id = null,
    old: ?usize = null,
    taken: bool = false,

    fn discard(item: *Item, remove: bool) void {
        if (item.content) |s| s.release();
        if (remove) api.remove(item.layer);
        api.release(item.tint);
        item.* = undefined;
    }

    fn composite(item: *const Item, dest: pixels.Plane, clip: zui.Region) !void {
        const intersection = item.frame.overlap(clip);
        if (intersection.area() == 0) return;
        const solid: pixels.V = if (item.color) |rgba| pixels.premultiply(rgba) else pixels.zero;
        const alpha = pixels.all(item.opacity);
        if (solid[3] * item.opacity == 1) return dest.clear(intersection, solid);
        const source = if (item.content) |s| try s.read() else pixels.Plane{};
        defer if (item.content) |s| s.endRead();
        const x0: usize = @intCast(intersection.x);
        const y0: usize = @intCast(intersection.y);
        const x1: usize = @intCast(intersection.x + intersection.w);
        const y1: usize = @intCast(intersection.y + intersection.h);
        for (y0..y1) |y| {
            for (x0..x1) |x| {
                const value = if (item.content != null) sample: {
                    const dx = @as(i32, @intCast(x)) - item.frame.x;
                    const dy = @as(i32, @intCast(y)) - item.frame.y;
                    const u: usize = @intCast(item.source.x + dx);
                    const v: usize = @intCast(item.source.y + dy);
                    break :sample source.read(u, v);
                } else solid;
                const rgba = value * alpha;
                const blend = item.content != null and item.opacity != 1;
                if (blend) {
                    dest.blend(x, y, rgba, false, false);
                } else dest.over(x, y, rgba, false);
            }
        }
    }
};

host: Id = null,
root: Id = null,
front: std.ArrayList(Item) = .empty,
next: std.ArrayList(Item) = .empty,
lookup: std.AutoHashMapUnmanaged(Key, usize) = .empty,
size: zui.Size = .{ .width = 0, .height = 0, .scale = 1 },
clear: zui.Color = @splat(0),
resolved: bool = false,
front_resolved: bool = false,
buffers: pool.Pool = .{},

pub fn prepare(tree: *Tree, host: *anyopaque, size: zui.Size) !void {
    if (!api.mainThread()) return error.Unavailable;
    if (tree.root == null) tree.root = try api.layer();
    tree.host = host;
    tree.buffers.configure(size.width, size.height);
    const old_area = @as(u64, tree.size.width) * tree.size.height;
    const new_area = @as(u64, size.width) * size.height;
    if (new_area < old_area) {
        tree.buffers.limit = @max(tree.buffers.limit, old_area * 16 + (8 << 20));
    }
}

pub fn abort(tree: *Tree) void {
    for (tree.next.items) |*item| item.discard(item.old == null);
    tree.next.clearRetainingCapacity();
    for (tree.front.items) |*item| item.taken = false;
}

pub fn detach(tree: *Tree) void {
    tree.abort();
    api.begin();
    defer api.commit();
    for (tree.front.items) |*item| item.discard(true);
    tree.front.clearRetainingCapacity();
    tree.lookup.clearRetainingCapacity();
    api.remove(tree.root);
    tree.root = null;
    tree.host = null;
    tree.size.width = 0;
}

pub fn close(tree: *Tree, gpa: Allocator) void {
    tree.detach();
    tree.buffers.deinit(gpa);
    tree.lookup.deinit(gpa);
    tree.front.deinit(gpa);
    tree.next.deinit(gpa);
    tree.* = .{};
}

pub fn start(tree: *Tree, gpa: Allocator) !void {
    tree.abort();
    tree.resolved = false;
    tree.lookup.clearRetainingCapacity();
    try tree.lookup.ensureTotalCapacity(gpa, @intCast(tree.front.items.len));
    for (tree.front.items, 0..) |*item, i| {
        tree.lookup.putAssumeCapacity(item.key, i);
    }
}

pub fn prior(tree: *const Tree, key: Key) ?*const Item {
    const index = tree.lookup.get(key) orelse return null;
    const item = &tree.front.items[index];
    return if (!item.taken) item else null;
}

pub fn append(tree: *Tree, gpa: Allocator, item: Item) !void {
    if (item.frame.area() == 0 or item.opacity <= 0) return;
    var entry = item;
    if (tree.lookup.get(item.key)) |index| {
        const old = &tree.front.items[index];
        if (!old.taken) {
            entry.old = index;
            entry.layer = old.layer;
            old.taken = true;
        }
    }
    try tree.next.append(gpa, entry);
    if (entry.content) |s| s.retain();
}

fn scaled(r: zui.Region, scale: f64) api.Rect {
    const w: f64 = @floatFromInt(r.w);
    const h: f64 = @floatFromInt(r.h);
    return .{ .size = .{ .x = w / scale, .y = h / scale } };
}

fn rectangle(item: *const Item) api.Rect {
    const s = item.content orelse return .{ .size = .{ .x = 1, .y = 1 } };
    const w: f64 = @floatFromInt(s.plane.width);
    const h: f64 = @floatFromInt(s.plane.height);
    const x: f64 = @floatFromInt(item.source.x);
    const y: f64 = @floatFromInt(item.source.y);
    const dx: f64 = @floatFromInt(item.source.w);
    const dy: f64 = @floatFromInt(item.source.h);
    return .{ .origin = .{ .x = x / w, .y = y / h }, .size = .{ .x = dx / w, .y = dy / h } };
}

fn place(layer: Id, box: zui.Region, scale: f64) void {
    const x: f64 = @floatFromInt(box.x);
    const y: f64 = @floatFromInt(box.y);
    msg(void, layer, "setAnchorPoint:", .{api.Point{}});
    msg(void, layer, "setBounds:", .{scaled(box, scale)});
    msg(void, layer, "setPosition:", .{api.Point{ .x = x / scale, .y = y / scale }});
    msg(void, layer, "setContentsScale:", .{scale});
}

fn install(tree: *Tree, item: *Item, order: usize, size: zui.Size) void {
    if (!api.native) return;
    const layer = item.layer;
    const old = if (item.old) |i| tree.front.items[i] else Item{
        .key = item.key,
        .version = 0,
        .frame = .{},
        .opacity = 1,
    };
    if (item.old == null) msg(void, tree.root, "addSublayer:", .{layer});
    if (item.old != order) {
        const z: f64 = @floatFromInt(order);
        msg(void, layer, "setZPosition:", .{z});
    }
    if (size.scale != tree.size.scale or !std.meta.eql(old.frame, item.frame)) {
        place(layer, item.frame, size.scale);
    }
    if (item.opacity != old.opacity) msg(void, layer, "setOpacity:", .{item.opacity});
    if (!std.meta.eql(item.color, old.color)) msg(void, layer, "setBackgroundColor:", .{item.tint});
    if (item.content != old.content) {
        const image = if (item.content) |s| s.image else null;
        msg(void, layer, "setContents:", .{image});
    }
    if (item.content != old.content or !std.meta.eql(item.source, old.source)) {
        msg(void, layer, "setContentsRect:", .{rectangle(item)});
    }
}

pub fn color(clear: zui.Color) zui.Color {
    const a = clear[3];
    if (a <= 0) return @splat(0);
    return .{ clear[0] / a, clear[1] / a, clear[2] / a, a };
}

pub fn publish(tree: *Tree, t: anytype, size: zui.Size) !void {
    if (!api.mainThread() or tree.host == null) return error.SurfaceLost;
    const d: *Device = t.device;
    const changed = !std.meta.eql(size, tree.size);
    const clear: zui.Color = if (tree.resolved) @splat(0) else t.session.clear;
    const paint = changed or !std.meta.eql(clear, tree.clear);
    const background = if (paint) try api.color(d.space, color(clear)) else null;
    defer api.release(background);
    for (tree.next.items) |*item| {
        if (item.old == null) {
            item.layer = try api.layer();
            t.session.metrics.rebuilt_layers += 1;
        }
        if (item.color) |fill| {
            const prev = if (item.old) |index| &tree.front.items[index] else null;
            if (prev == null or !std.meta.eql(prev.?.color, item.color)) {
                item.tint = try api.color(d.space, fill);
            }
        }
    }
    if (t.taps.enabled) try tree.capture(t);
    t.mark(.submit);
    api.begin();
    defer api.commit();
    if (api.native) {
        if (tree.size.width == 0) {
            msg(void, tree.root, "setGeometryFlipped:", .{@as(u8, 1)});
            msg(void, tree.root, "setMasksToBounds:", .{@as(u8, 1)});
            msg(void, tree.host, "addSublayer:", .{tree.root});
        }
        if (changed) place(tree.root, areas.boxOf(t.bounds()), size.scale);
        if (paint) msg(void, tree.root, "setBackgroundColor:", .{background});
    }
    for (tree.next.items, 0..) |*item, i| tree.install(item, i, size);
    for (tree.front.items) |*item| item.discard(!item.taken);
    tree.front.clearRetainingCapacity();
    std.mem.swap(std.ArrayList(Item), &tree.front, &tree.next);
    tree.size = size;
    tree.clear = clear;
    tree.front_resolved = tree.resolved;
    tree.buffers.configure(size.width, size.height);
    const m = &t.session.metrics;
    m.active_layers = tree.front.items.len + 1;
    m.surface_bytes = tree.buffers.used;
    m.surface_peak = tree.buffers.peak;
    m.changed_pixels = @import("../../frame.zig").pixels(t.rects(), t.width, t.height);
    m.present_pixels = @as(u64, size.width) * size.height;
}

fn capture(tree: *Tree, t: anytype) !void {
    try t.canvas.resize(t.device, t.width, t.height);
    const p = t.canvas.output;
    errdefer t.taps.complete = true;
    const full = t.bounds();
    const damage = if (t.whole or t.taps.complete) (&full)[0..1] else t.rects();
    for (damage) |area| {
        const clip = areas.boxOf(area);
        p.clear(clip, if (tree.resolved) pixels.zero else t.session.clear);
        for (tree.next.items) |*item| try item.composite(p, clip);
    }
}

pub fn largest(tree: *const Tree) [5]stats.Layer {
    var top: [5]stats.Layer = @splat(.{});
    for (tree.front.items) |*item| {
        const s = item.content orelse continue;
        if (item.key.part != 0) continue;
        const r = item.frame;
        const box: @Vector(4, f32) = @floatFromInt(@Vector(4, i32){ r.x, r.y, r.w, r.h });
        const info = stats.Layer{
            .key = item.version,
            .tag = item.key.tag,
            .box = box,
            .image = .{ .width = s.plane.width, .height = s.plane.height },
            .bytes = s.bytes,
        };
        info.rank(&top);
    }
    return top;
}

test "aborting a rebuilt subtree preserves prior order, contents and frame" {
    const gpa = std.testing.allocator;
    const Mock = struct {
        device: *Device,
        canvas: @import("resources.zig").Image = .{},
        session: @import("../../frame.zig").Session = .{},
        taps: struct { enabled: bool = true, complete: bool = true } = .{},
        width: u32 = 8,
        height: u32 = 8,
        whole: bool = true,

        pub fn mark(_: *@This(), _: enum { submit }) void {}

        pub fn rects(_: *@This()) []const zui.Box {
            return &.{};
        }

        pub fn bounds(_: *@This()) zui.Box {
            return .{ .x = 0, .y = 0, .w = 8, .h = 8 };
        }
    };
    var d = Device{ .gpa = gpa };
    var t = Mock{ .device = &d };
    defer t.canvas.free(&d);
    var tree = Tree{};
    defer tree.close(gpa);
    const size = zui.Size{ .width = 8, .height = 8, .scale = 2 };
    try tree.prepare(&t, size);
    try tree.start(gpa);
    const s = try tree.buffers.acquire(gpa, 4, 4);
    s.plane.clear(s.plane.bounds(), .{ 1, 0, 0, 1 });
    try s.seal(d.space);
    const key = Key{ .owner = 5, .scene = 0, .run = 1, .tile = 0 };
    var other = key;
    other.scene += 1;
    const base = Item{
        .key = key,
        .version = 2,
        .content = s,
        .frame = s.plane.bounds(),
        .source = s.plane.bounds(),
    };
    try tree.append(gpa, base);
    s.release();
    const cover = Item{
        .key = other,
        .version = 1,
        .color = .{ 0, 1, 0, 1 },
        .opacity = 0.5,
        .frame = s.plane.bounds(),
    };
    try tree.append(gpa, cover);
    try tree.publish(&t, size);
    const value = pixels.bytes(t.canvas.output.read(1, 1));
    try std.testing.expectEqual(pixels.Pixel{ 128, 128, 0, 255 }, value);
    try std.testing.expectEqual(2, t.session.metrics.rebuilt_layers);
    try tree.start(gpa);
    try tree.append(gpa, cover);
    var moved = base;
    moved.frame.x += 2;
    try tree.append(gpa, moved);
    try std.testing.expectEqual(2, s.users);
    tree.abort();
    try std.testing.expectEqual(1, s.users);
    try std.testing.expectEqual(0, tree.prior(key).?.frame.x);
    try std.testing.expectEqual(2, tree.prior(key).?.version);
    t.session.metrics = .{};
    try tree.start(gpa);
    try tree.append(gpa, cover);
    try tree.append(gpa, moved);
    try tree.publish(&t, size);
    try std.testing.expectEqual(0, t.session.metrics.rebuilt_layers);
    try std.testing.expectEqual(3, t.session.metrics.active_layers);
    try std.testing.expectEqual(1, s.users);
    try std.testing.expectEqual(pixels.V{ 1, 0, 0, 1 }, t.canvas.output.read(3, 1));
    try std.testing.expectEqual(0, t.canvas.output.read(1, 1)[0]);
    tree.detach();
    try std.testing.expectEqual(0, s.users);
    try std.testing.expectEqual(0, tree.front.items.len);
}
