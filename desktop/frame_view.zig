// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const model = @import("scene.zig");
const zui = @import("root.zig");
const none = model.none;
const Point = [2]f32;

pub const Hit = struct {
    scene: u8,
    tag: zui.Tag,
    group: zui.Tag,
};

pub const View = struct {
    index: u8,
    nodes: []const model.Node,
    items: []const model.Entry,
    item_tags: []const zui.Tag,
    old_tags: []const zui.Tag,
    instances: []const model.Instance,
    gradients: []const model.GradientRecord,
    clips: []const model.ClipRecord,
    effects: []const zui.glass_mod.Effect,
    old_nodes: []const model.Node,
    old_items: []const model.Entry,
    tags: []const zui.Tag,
    damage: []const zui.Rect,
    whole: bool,

    pub fn borrow(s: *const model.Scene) View {
        return .{
            .index = s.index % @import("zui_core").textures.canvas_scenes,
            .nodes = s.now.nodes.items,
            .items = s.now.items.items,
            .item_tags = s.now.items.tags(),
            .old_tags = s.before.items.tags(),
            .instances = s.now.instances.items,
            .gradients = s.now.gradients.items,
            .clips = s.now.clips.items,
            .effects = s.now.effects.items,
            .old_nodes = s.before.nodes.items,
            .old_items = s.before.items.items,
            .tags = s.now.tags.items,
            .damage = s.damage.items,
            .whole = s.whole,
        };
    }

    pub fn key(view: View, group: u16) ?zui.Tag {
        const node = view.nodes[group];
        if (node.tag == 0 or node.leaving) return null;
        const at = model.lower(zui.Tag, view.tags, node.tag);
        if (at >= view.tags.len or view.tags[at] != node.tag) return null;
        if (at + 1 < view.tags.len and view.tags[at + 1] == node.tag) return null;
        return node.tag;
    }

    pub fn world(view: View, group: u16) [6]f32 {
        if (group == none) return model.identity;
        const n = &view.nodes[group];
        return model.mul(n.delta, n.world);
    }

    pub fn local(view: View, group: u16, p: Point) ?Point {
        if (group == none) return p;
        const m = view.world(group);
        const det = m[0] * m[3] - m[1] * m[2];
        if (!std.math.isFinite(det) or det == 0) return null;
        return transform(model.invert(m), p);
    }

    fn groupAt(view: View, owner: u16, point: Point) ?zui.Tag {
        var group = owner;
        var tag: zui.Tag = 0;
        while (group != none) : (group = view.nodes[group].parent) {
            const n = &view.nodes[group];
            if (n.leaving or n.shade <= 0 or n.alpha <= 0) return null;
            if (tag == 0) tag = n.tag;
            if (n.area == null or n.clip == none) continue;
            const clip = view.clips[n.clip];
            const p = view.local(clip.transform, point) orelse return null;
            if (!inside(clip.rect, @splat(clip.radius), p)) return null;
        }
        return tag;
    }

    pub fn hit(view: View, point: Point) ?Hit {
        var at = view.item_tags.len;
        while (at > 0) {
            at -= 1;
            const item = &view.items[at];
            const tag = view.item_tags[at];
            if (tag == 0) continue;
            const group = view.groupAt(item.group, point) orelse continue;
            const p = view.local(item.group, point) orelse continue;
            const end = item.first + item.count;
            if (end > view.instances.len) continue;
            for (view.instances[item.first..end]) |*slot| {
                if (slot.opacity <= 0) continue;
                const radii: @Vector(4, f32) = @floatCast(@as(@Vector(4, f16), slot.radii));
                if (!inside(slot.rect, radii, p)) continue;
                return .{ .scene = view.index, .tag = tag, .group = group };
            }
        }
        return null;
    }
};

pub fn transform(m: [6]f32, p: Point) Point {
    return .{
        m[0] * p[0] + m[2] * p[1] + m[4],
        m[1] * p[0] + m[3] * p[1] + m[5],
    };
}

pub fn inside(rect: [4]f32, radii: [4]f32, p: Point) bool {
    const x = p[0] - rect[0];
    const y = p[1] - rect[1];
    if (!(x >= 0 and y >= 0 and x < rect[2] and y < rect[3])) return false;
    const half_w = rect[2] * 0.5;
    const half_h = rect[3] * 0.5;
    const upper = y <= half_h;
    const corner: usize = if (x > half_w) (if (upper) 1 else 2) else (if (upper) 0 else 3);
    const radius = @min(radii[corner], half_w, half_h);
    if (radius <= 0) return true;
    const dx = @max(0, radius - @min(x, rect[2] - x));
    const dy = @max(0, radius - @min(y, rect[3] - y));
    return dx * dx + dy * dy <= radius * radius;
}

pub fn pick(size: zui.Size, scenes: []const model.Scene, point: Point) ?Hit {
    const x = size.scale * point[0];
    const y = size.scale * point[1];
    if (x < 0 or y < 0) return null;
    if (x >= @as(f32, @floatFromInt(size.width))) return null;
    if (y >= @as(f32, @floatFromInt(size.height))) return null;
    var i = scenes.len;
    while (i > 0) {
        i -= 1;
        if (scenes[i].view().hit(point)) |found| return found;
    }
    return null;
}

test "a borrowed frame keeps 64-byte slots and exact item identities" {
    try std.testing.expectEqual(64, @sizeOf(model.Instance));
    try std.testing.expectEqual(32, @sizeOf(model.Entry));
    var work: zui.Replay = undefined;
    try work.open(std.testing.allocator);
    defer work.close();
    const scene = &work.scene;
    for ([_]zui.Tag{ 8675309, 0xfffffff7 }) |tag| {
        scene.begin();
        scene.push(12, .{});
        scene.item(tag, model.square(4, 1));
        scene.pop();
        scene.end();
        const borrowed = scene.view();
        try std.testing.expectEqual(tag, borrowed.item_tags[0]);
        try std.testing.expectEqual(12, borrowed.key(0).?);
        try std.testing.expectEqual(tag, scene.hit(.{ 9, 5 }).?.tag);
        try std.testing.expect(borrowed.instances.ptr == scene.now.instances.items.ptr);
    }
    try std.testing.expectEqual(8675309, scene.view().old_tags[0]);
    scene.begin();
    for (0..2) |_| {
        scene.push(9, .{});
        scene.item(20, model.square(3, 1));
        scene.pop();
    }
    scene.end();
    try std.testing.expectEqual(null, scene.view().key(0));
    try std.testing.expectEqual(null, scene.view().key(1));
}

test "logical hit follows a moving rounded clip and scene stacking" {
    const t = std.testing;
    var textures = try @import("zui_core").textures.Textures.init(t.allocator);
    defer textures.deinit();
    var scenes: [4]model.Scene = undefined;
    for (&scenes, 0..) |*s, i| s.* = .init(t.allocator, &textures, @intCast(12 + i));
    defer for (&scenes) |*s| s.deinit();
    const size = zui.Size{ .width = 300, .height = 150, .scale = 1.5 };
    const scene = &scenes[2];
    scene.begin();
    scene.push(6, .{ .clip = .{ .rect = .{ .w = 105, .h = 100 } } });
    scene.push(7, .{
        .transform = .{ 1, 0, 0, 1, 20, 10 },
        .clip = .{ .rect = .{ .w = 40, .h = 40 }, .radius = 16 },
    });
    scene.item(8, .{ .box = .{
        .rect = .{ .w = 45, .h = 45 },
        .fill = .{ .color = @splat(1) },
    } });
    scene.end();
    try scene.animate(7, .{
        .property = .translation,
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    }, 0);
    _ = scene.advance(50 * std.time.ns_per_ms);
    try t.expectEqual(null, pick(size, &scenes, .{ 40, 30 }));
    try t.expectEqual(null, pick(size, &scenes, .{ 71, 11 }));
    try t.expectEqual(null, pick(size, &scenes, .{ 106, 30 }));
    const center = Point{ 90, 30 };
    const expected = Hit{ .scene = 2, .tag = 8, .group = 7 };
    try t.expectEqual(expected, pick(size, &scenes, center).?);
    const top = &scenes[3];
    top.begin();
    top.push(11, .{ .transform = .{ 0, 1, -1, 0, 95, 25 } });
    top.item(13, model.square(0, 1));
    top.item(14, model.square(0, 1));
    top.end();
    const front = Hit{ .scene = 3, .tag = 14, .group = 11 };
    try t.expectEqual(front, pick(size, &scenes, center).?);
    top.begin();
    top.push(12, .{ .transform = .{ 0, 0, 0, 0, 90, 30 } });
    top.item(16, model.square(0, 1));
    top.end();
    try t.expectEqual(expected, pick(size, &scenes, center).?);
}

test "item round corners and transparent groups do not mask lower hits" {
    var work: zui.Replay = undefined;
    try work.open(std.testing.allocator);
    defer work.close();
    const s = &work.scene;
    s.begin();
    s.item(1, model.square(0, 1));
    var item = model.square(0, 1);
    item.box.radii = @splat(5);
    s.item(2, item);
    s.push(9, .{ .alpha = 0 });
    s.item(3, item);
    s.end();
    try std.testing.expectEqual(1, s.hit(.{ 1, 1 }).?.tag);
    try std.testing.expectEqual(2, s.hit(.{ 5, 5 }).?.tag);
    try std.testing.expectEqual(null, s.hit(.{ 10, 5 }));
}
