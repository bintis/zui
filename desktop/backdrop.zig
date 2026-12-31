// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const model = @import("zui_core").scene;
const zui = @import("root.zig");
const tex = @import("zui_core").textures;
const Scene = model.Scene;
const Hash = std.hash.Wyhash;
const feed = model.feed;

pub const Sample = struct {
    size: zui.Size,
    clear: zui.Color,
    generation: u64,
    scene: usize,
    node: u16,
    edge: zui.Clip,
    bounds: [4]i32,
    down: u32,
};

pub fn key(scenes: []const Scene, sample: Sample) u64 {
    const scene = &scenes[sample.scene];
    const n = &scene.now.nodes.items[sample.node];
    if (n.parent != model.none or n.layered()) return 0;
    const tag = scene.view().key(sample.node) orelse return 0;
    if (n.effect == model.none) return 0;
    const effect = &scene.now.effects.items[n.effect];
    if (effect.* != .glass or !effect.reads()) return 0;
    var hash = Hash.init(sample.generation);
    feed(&hash, sample);
    feed(&hash, .{ tag, effect.glass.source, effect.glass.edge, effect.blurReach() });
    const scale = sample.size.scale;
    const raw = @as(@Vector(4, i32), sample.bounds);
    const sides = @as(@Vector(4, f32), @floatFromInt(raw)) / @as(@Vector(4, f32), @splat(scale));
    const box = model.widen(zui.Rect.edges(sides), 1 / scale);
    for (scenes[0 .. sample.scene + 1], 0..) |*s, i| {
        const current = i == sample.scene;
        const nodes = if (current) sample.node else s.now.nodes.items.len;
        const items = if (current) n.item_first else s.now.items.items.len;
        if (items == 0 and nodes == 0) continue;
        if (!s.diff or s.going.items.len != 0 or s.loose) return 0;
        for (s.owned.items) |o| if (!o.track.rested()) return 0;
        for (s.now.nodes.items[0..nodes]) |*lower| {
            if (lower.hasBackdrop() or lower.layered() or lower.leaving) return 0;
        }
        feed(&hash, i);
        for (s.now.items.items[0..items]) |item| {
            const lower = s.now.node(item.group);
            const bounds = model.boundsOf(lower.delta, item.bounds);
            if (!box.meets(bounds)) continue;
            const start = item.first;
            for (s.now.instances.items[start..][0..item.count]) |*slot| {
                if (slot.kind == .mask or slot.kind == .picture) {
                    if (s.textures.slots[slot.texture].class == tex.external_class) return 0;
                    feed(&hash, s.textures.published);
                    break;
                }
            }
            feed(&hash, .{ item.hash, bounds, lower.delta, lower.shade, lower.hue });
        }
    }
    return hash.final();
}

fn draw(s: *Scene, x: f32, foreground: f32, reach: f32) void {
    s.begin();
    s.item(8, model.square(x, 0.5));
    const pane = zui.Glass{ .light = foreground, .blur = reach };
    const rect = zui.Rect{ .x = 100, .w = 100, .h = 80 };
    s.push(3, .{ .glass = &pane, .clip = .{ .rect = rect } });
    s.item(6, model.square(120, foreground));
    s.pop();
    s.end();
}

test "backdrop keys separate pose and foreground from the expanded sample area" {
    if (!zui.features.active.glass) return error.SkipZigTest;
    var bench: model.Bench = undefined;
    try bench.open();
    defer bench.close();
    const s = &bench.scene;
    var input = Sample{
        .size = .{ .width = 480, .height = 200, .scale = 1 },
        .clear = @splat(0),
        .generation = 1,
        .scene = 0,
        .node = 0,
        .edge = .{ .rect = .{ .x = 100, .w = 100, .h = 80 } },
        .bounds = .{ 80, 0, 220, 100 },
        .down = 2,
    };
    const scenes = s[0..1];
    draw(s, 88, 0, 12);
    const first = key(scenes, input);
    try std.testing.expect(first != 0);
    draw(s, 88, 0.4, 12);
    try std.testing.expectEqual(first, key(scenes, input));
    draw(s, 90, 0.4, 12);
    try std.testing.expect(first != key(scenes, input));
    draw(s, 88, 0.4, 15);
    try std.testing.expect(first != key(scenes, input));
    draw(s, 300, 0.4, 12);
    const outside = key(scenes, input);
    draw(s, 270, 0.4, 12);
    try std.testing.expectEqual(outside, key(scenes, input));
    input.generation += 1;
    try std.testing.expect(outside != key(scenes, input));
    input.generation -= 1;
    input.bounds[0] += 1;
    try std.testing.expect(outside != key(scenes, input));
    input.bounds[0] -= 1;
    input.clear[0] = 0.1;
    try std.testing.expect(outside != key(scenes, input));
}
