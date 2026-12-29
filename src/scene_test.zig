// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const testing = std.testing;
const ms = std.time.ns_per_ms;
const Rect = zui.Rect;
const none = model.none;
const Instance = model.Instance;
const TransformRecord = model.TransformRecord;
const ClipRecord = model.ClipRecord;
const GradientRecord = model.GradientRecord;
const MotionRecord = model.MotionRecord;
const Step = model.Step;
const Entry = model.Entry;
const Scene = model.Scene;
const Bench = model.Bench;
const square = model.square;

test "the instances and the records keep their sizes and field offsets" {
    const instance = .{
        .{ "rect", 0 },        .{ "radii", 16 }, .{ "fill", 24 },      .{ "edge_color", 28 },
        .{ "edge_width", 32 }, .{ "soft", 34 },  .{ "source", 36 },    .{ "layer", 44 },
        .{ "kind", 46 },       .{ "flags", 47 }, .{ "transform", 48 }, .{ "clip", 50 },
        .{ "opacity", 52 },    .{ "tone", 54 },  .{ "texture", 56 },
    };
    inline for (instance) |field| try testing.expectEqual(field[1], @offsetOf(Instance, field[0]));
    const sizes = .{ .{ Instance, 64 }, .{ TransformRecord, 32 }, .{ ClipRecord, 32 } } ++
        .{ .{ GradientRecord, 96 }, .{ MotionRecord, 64 } };
    inline for (sizes) |size| try testing.expectEqual(size[1], @sizeOf(size[0]));
    try testing.expectEqual(24, @offsetOf(TransformRecord, "parent"));
    try testing.expectEqual(26, @offsetOf(TransformRecord, "motion"));
    try testing.expectEqual(20, @offsetOf(ClipRecord, "transform"));
    try testing.expectEqual(22, @offsetOf(ClipRecord, "parent"));
    try testing.expectEqual(16, @offsetOf(GradientRecord, "params"));
    try testing.expectEqual(32, @offsetOf(GradientRecord, "colors"));
    try testing.expectEqual(64, @offsetOf(GradientRecord, "positions"));
    try testing.expectEqual(32, @offsetOf(MotionRecord, "start"));
    try testing.expectEqual(40, @offsetOf(MotionRecord, "property"));
    try testing.expectEqual(42, @offsetOf(MotionRecord, "next"));
    try testing.expectEqual(48, @offsetOf(MotionRecord, "params"));
}

test "a rebuild with one changed item damages only its rectangle" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for (0..2) |round| {
        s.begin();
        for (0..3) |at| {
            const red: f32 = if (round == 1 and at == 1) 1 else 0.5;
            s.item(1, square(@as(f32, @floatFromInt(at)) * 20, red));
        }
        s.end();
        if (round == 0) s.damage.clearRetainingCapacity();
    }
    try testing.expect(s.damage.items.len > 0);
    for (s.damage.items) |r| try testing.expectEqual(Rect{ .x = 20, .y = 0, .w = 10, .h = 10 }, r);
}

fn slide(s: *Scene) !void {
    s.begin();
    s.push(7, .{});
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    const move: zui.Motion = .{
        .property = .translation,
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, move, 0);
}

fn expectMoved(s: *Scene, now: u64, active: bool, lefts: []const f32) !void {
    try testing.expectEqual(active, s.advance(now));
    try testing.expectEqual(lefts.len, s.damage.items.len);
    for (lefts, s.damage.items) |left, r| try testing.expectApproxEqAbs(left, r.x, 0.01);
    s.damage.clearRetainingCapacity();
}

test "an animate which cannot keep its track returns the error and adds no track" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(7, .{});
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    s.gpa = failing.allocator();
    defer s.gpa = testing.allocator;
    const move: zui.Motion = .{
        .property = .translation,
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try testing.expectError(error.OutOfMemory, s.animate(7, move, 0));
    try testing.expectEqual(0, s.owned.items.len);
}

test "a group motion damages its last and its new box and nothing after its end" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    try slide(&b.scene);
    try expectMoved(&b.scene, 50 * ms, true, &.{ 0, 49 });
    try expectMoved(&b.scene, 100 * ms, false, &.{ 49, 99 });
    try expectMoved(&b.scene, 150 * ms, false, &.{});
}

test "a slide back to the rest value damages its final frame" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    try slide(s);
    try expectMoved(s, 100 * ms, false, &.{ 0, 99 });
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const home: zui.Motion = .{
        .property = .translation,
        .to = .{ 0, 0 },
        .duration_ms = 100,
        .curve = curve,
    };
    try s.animate(7, home, s.now_ns);
    try expectMoved(s, 150 * ms, true, &.{ 99, 49 });
    try expectMoved(s, 200 * ms, false, &.{ 49, 0 });
    try expectMoved(s, 250 * ms, false, &.{});
    try testing.expectEqual(0, s.owned.items.len);
}

test "a motion with a start value begins there and keeps the velocity" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    try slide(s);
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const back: zui.Motion = .{
        .property = .translation,
        .to = .{ 0, 0 },
        .duration_ms = 100,
        .curve = curve,
        .from = .{ 40, 0 },
    };
    try s.animate(7, back, 50 * ms);
    try expectMoved(s, 100 * ms, true, &.{ 0, 19 });
    try expectMoved(s, 150 * ms, false, &.{ 19, 0 });
}

fn painted(s: *Scene, red: f32, x: f32) void {
    var item = square(x, red);
    item.box.ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    s.begin();
    s.item(5, item);
    s.end();
}

test "an eased box goes from its last color and place to the new ones" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    painted(s, 0, 0);
    _ = s.advance(0);
    painted(s, 1, 20);
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(f32, 0), s.now.instances.items[0].rect[0]);
    s.damage.clearRetainingCapacity();
    try testing.expect(s.advance(50 * ms));
    const half = s.now.instances.items[0];
    try testing.expectApproxEqAbs(@as(f32, 10), half.rect[0], 0.01);
    try testing.expectEqual(@as(u32, 128), half.fill & 0xff);
    try testing.expect(s.damage.items.len > 0);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectEqual(@as(f32, 20), s.now.instances.items[0].rect[0]);
    try testing.expectEqual(0, s.going.items.len);
}

test "an ease cut off on the way starts again from the shown value" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    painted(s, 0, 0);
    _ = s.advance(0);
    painted(s, 0, 20);
    _ = s.advance(50 * ms);
    painted(s, 0, 0);
    try testing.expectApproxEqAbs(@as(f32, 10), s.going.items[0].from.rect[0], 0.01);
}

test "a shadow and a box under one tag each ease from their own last value" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    const rect: Rect = .{ .w = 10, .h = 10 };
    for ([_]f32{ 0, 1 }) |red| {
        const color: zui.Color = .{ red, 0, 0, 1 };
        const shade: zui.Shadow = .{ .color = color, .offset = .{ 0, 2 }, .blur = 4, .spread = 0 };
        s.begin();
        s.item(5, .{ .shadow = .{ .rect = rect, .shadow = shade, .ease = ease } });
        s.item(5, .{ .box = .{ .rect = rect, .fill = .{ .color = color }, .ease = ease } });
        s.end();
        _ = s.advance(0);
    }
    try testing.expectEqual(2, s.going.items.len);
    try testing.expect(s.going.items[0].from.kind != s.going.items[1].from.kind);
}

const fade_out: zui.Motion = .{
    .property = .opacity,
    .to = .{ 0, 0 },
    .duration_ms = 100,
    .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
};

fn fading(s: *Scene, present: bool) void {
    s.begin();
    if (present) {
        s.push(7, .{ .exit = fade_out });
        s.item(3, square(0, 1));
        s.pop();
    }
    s.item(4, square(40, 1));
    s.end();
}

test "a group with an exit motion stays drawn until its exit ends and then goes" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    try testing.expectEqual(1, s.now.nodes.items.len);
    try testing.expect(s.now.nodes.items[0].leaving);
    try testing.expectEqual(2, s.now.instances.items.len);
    try testing.expectEqual(1, s.owned.items.len);
    try testing.expect(s.advance(50 * ms));
    try testing.expectEqual(1, s.now.nodes.items.len);
    fading(s, false);
    try testing.expectEqual(1, s.now.nodes.items.len);
    s.damage.clearRetainingCapacity();
    _ = s.advance(100 * ms);
    try testing.expectEqual(0, s.now.nodes.items.len);
    try testing.expectEqual(1, s.now.instances.items.len);
    try testing.expect(s.damage.items.len > 0);
    try testing.expectEqual(0, s.owned.items.len);
}

test "an exit group goes as soon as no colour step of it is left" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    for ([_]u64{ 99 * ms, 99 * ms + ms * 9 / 10 }, [_]usize{ 1, 0 }) |at, nodes| {
        _ = s.advance(at);
        try testing.expectEqual(nodes, s.now.nodes.items.len);
    }
}

test "a group that comes back cancels its exit" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    fading(s, true);
    try testing.expectEqual(1, s.now.nodes.items.len);
    try testing.expect(!s.now.nodes.items[0].leaving);
}

test "a leaving group keeps the place of an outer clip without a transform" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_]bool{ true, false }) |present| {
        s.begin();
        s.push(0, .{ .clip = .{ .rect = .{ .x = 5, .y = 5, .w = 20, .h = 20 } } });
        if (present) {
            s.push(7, .{ .transform = .{ 1, 0, 0, 1, 30, 40 }, .exit = fade_out });
            s.item(3, square(0, 1));
            s.pop();
        }
        s.pop();
        s.end();
        try testing.expectEqual(none, s.now.clips.items[0].transform);
    }
    try testing.expect(!s.failed);
    try testing.expect(s.now.nodes.items[1].leaving);
    const held = s.now.clips.items[s.now.instances.items[0].clip];
    try testing.expectEqual(1, held.transform);
    try testing.expectEqual([4]f32{ -25, -35, 20, 20 }, held.rect);
}

test "a backdrop blur group emits a backdrop step before its own items and for empty groups" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.item(1, square(0, 1));
    const glass: zui.Clip = .{ .rect = .{ .x = 5, .y = 5, .w = 40, .h = 40 }, .radius = 8 };
    s.push(0, .{ .clip = glass, .backdrop_blur = 16 });
    s.item(2, square(10, 0.5));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 60, .y = 5, .w = 20, .h = 20 } }, .backdrop_blur = 8 });
    s.pop();
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 100, .h = 100 }, null, &out);
    try testing.expectEqual(4, out.items.len);
    try testing.expect(out.items[0] == .draw);
    try testing.expectEqual(@as(u16, 0), out.items[1].backdrop);
    try testing.expect(out.items[2] == .draw);
    try testing.expectEqual(@as(u16, 1), out.items[3].backdrop);
}

test "a tone motion tints the group and its children on the GPU chain and goes at rest" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(7, .{});
    s.push(0, .{ .tone = .{ 0.5, 1 } });
    s.item(3, square(0, 1));
    s.pop();
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    var lit: zui.Motion = .{
        .property = .tone,
        .to = .{ 1, 1.25 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, lit, 0);
    try testing.expect(s.advance(50 * ms));
    const nodes = s.now.nodes.items;
    try testing.expectApproxEqAbs(@as(f32, 1.125), nodes[0].hue[1], 0.001);
    try testing.expectEqual(nodes[0].hue, nodes[1].hue);
    try testing.expectEqual(2, s.damage.items.len);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(100 * ms));
    try testing.expectApproxEqAbs(@as(f32, 1.25), nodes[0].hue[1], 0.001);
    var transforms: std.ArrayList(TransformRecord) = .empty;
    defer transforms.deinit(testing.allocator);
    var motions: std.ArrayList(MotionRecord) = .empty;
    defer motions.deinit(testing.allocator);
    try s.records(0, &transforms, &motions);
    try testing.expectEqual(1, motions.items.len);
    try testing.expectEqual(@backingInt(zui.Property.tone), motions.items[0].property);
    try testing.expectEqual(0, transforms.items[0].motion);
    lit.to = .{ 1, 1 };
    try s.animate(7, lit, 100 * ms);
    try testing.expect(!s.advance(200 * ms));
    try testing.expectEqual(0, s.owned.items.len);
    try testing.expectEqual([2]f32{ 1, 1 }, nodes[1].hue);
}

test "steps skips off-area and clipped groups and splits draws around them" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{});
    s.item(1, square(200, 1));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 200, .w = 20, .h = 20 } } });
    s.item(2, square(0, 1));
    s.pop();
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(0, out.items.len);
    s.begin();
    s.item(1, square(0, 1));
    s.push(0, .{});
    s.item(2, square(200, 1));
    s.pop();
    s.item(3, square(10, 1));
    s.push(0, .{ .clip = .{ .rect = .{ .x = 200, .w = 20, .h = 20 } } });
    s.item(4, square(15, 1));
    s.pop();
    s.item(5, square(20, 1));
    s.end();
    out.clearRetainingCapacity();
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(3, out.items.len);
    const got = [3][2]u32{
        .{ out.items[0].draw.first, out.items[0].draw.count },
        .{ out.items[1].draw.first, out.items[1].draw.count },
        .{ out.items[2].draw.first, out.items[2].draw.count },
    };
    try testing.expectEqual([3][2]u32{ .{ 0, 1 }, .{ 2, 1 }, .{ 4, 1 } }, got);
}

test "equal clip groups in a row share one node until an item or another clip comes between" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    for ([_]f32{ 20, 20, 30, 30 }, 0..) |wide, at| {
        if (at == 3) s.item(1, square(0, 1));
        s.push(0, .{ .clip = .{ .rect = .{ .w = wide, .h = 20 } } });
        s.item(1, square(@floatFromInt(at * 5), 1));
        s.pop();
    }
    s.end();
    try testing.expectEqual(3, s.now.nodes.items.len);
    try testing.expectEqual(2, s.now.nodes.items[0].end);
    try testing.expectEqual(3, s.now.clips.items.len);
}

test "advance clips group motion damage to an outer stationary clip" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .clip = .{ .rect = .{ .w = 50, .h = 50 } } });
    s.push(7, .{});
    s.item(3, square(40, 1));
    s.pop();
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const go: zui.Motion = .{
        .property = .translation,
        .to = .{ 5, 0 },
        .duration_ms = 100,
        .curve = curve,
    };
    try s.animate(7, go, 0);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectEqual(2, s.damage.items.len);
    try testing.expectEqual(Rect{ .x = 40, .y = 0, .w = 10, .h = 10 }, s.damage.items[0]);
    try testing.expectEqual(Rect{ .x = 44, .y = 0, .w = 6, .h = 11 }, s.damage.items[1]);
    s.damage.clearRetainingCapacity();
    const out: zui.Motion = .{
        .property = .translation,
        .from = .{ 60, 0 },
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = curve,
    };
    try s.animate(7, out, 100 * ms);
    try testing.expect(s.advance(150 * ms));
    try testing.expectEqual(1, s.damage.items.len);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(200 * ms));
    try testing.expectEqual(0, s.damage.items.len);
}

test "multi-quad glyphs span one entry, decouple later eased items, and keep leaving" {
    try testing.expectEqual(32, @sizeOf(Entry));
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const quads = [_]zui.Quad{
        .{ .dest = .{ .x = 10, .y = 10, .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 20, .y = 12, .w = 8, .h = 10 }, .source = .{ .x = 8, .w = 8, .h = 10 } },
        .{ .dest = .{ .x = 30, .y = 8, .w = 8, .h = 12 }, .source = .{ .x = 16, .w = 8, .h = 12 } },
    };
    const white: zui.Color = .{ 1, 1, 1, 1 };
    const glyphs: zui.Item = .{ .glyphs = .{ .page = 0, .quads = &quads, .color = white } };
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    var box0 = square(100, 0);
    box0.box.ease = ease;
    s.begin();
    s.push(7, .{ .exit = fade_out });
    s.item(1, glyphs);
    s.pop();
    s.item(5, box0);
    s.end();
    _ = s.advance(0);
    try testing.expectEqual(4, s.now.instances.items.len);
    try testing.expectEqual(2, s.now.items.items.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 8, .w = 28, .h = 14 }, s.now.items.items[0].bounds);
    try testing.expectEqual([4]u16{ 512, 0, 1024, 640 }, s.now.instances.items[1].source);
    var box1 = square(120, 1);
    box1.box.ease = ease;
    s.begin();
    s.item(2, .{ .glyphs = .{ .page = 0, .quads = quads[0..2], .color = .{ 1, 1, 1, 1 } } });
    s.item(5, box1);
    s.end();
    try testing.expectEqual(6, s.now.instances.items.len);
    try testing.expectEqual(3, s.now.items.items.len);
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(f32, 100), s.now.instances.items[2].rect[0]);
    try testing.expectEqual(@as(u32, 3), s.now.items.items[2].first);
    try testing.expectEqual(@as(u16, 3), s.now.items.items[2].count);
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 150, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 0, .count = 6 } }, out.items[0]);
    try testing.expect(s.advance(50 * ms));
    try testing.expectApproxEqAbs(@as(f32, 110), s.now.instances.items[2].rect[0], 0.01);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectApproxEqAbs(@as(f32, 120), s.now.instances.items[2].rect[0], 0.01);
    try testing.expectEqual(0, s.now.nodes.items.len);
    try testing.expectEqual(3, s.now.instances.items.len);
    try testing.expectEqual(2, s.now.items.items.len);
    out.clearRetainingCapacity();
    try s.steps(.{ .w = 150, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 0, .count = 3 } }, out.items[0]);
}

test "steps skips off-area 64-entry chunks and splits draws even after upload clears instances" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const quads = [_]zui.Quad{
        .{ .dest = .{ .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 8, .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 16, .w = 4, .h = 8 }, .source = .{ .w = 4, .h = 8 } },
    };
    s.begin();
    s.push(0, .{});
    s.item(1, .{ .glyphs = .{ .page = 0, .quads = &quads, .color = .{ 1, 1, 1, 1 } } });
    for (1..64) |_| s.item(0, square(0, 1));
    for (0..64) |_| s.item(0, square(200, 1));
    for (0..64) |_| s.item(0, square(10, 1));
    s.pop();
    s.end();
    try testing.expectEqual(3, s.now.chunks.items.len);
    s.now.instances.clearRetainingCapacity();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(2, out.items.len);
    const got = [2][2]u32{
        .{ out.items[0].draw.first, out.items[0].draw.count },
        .{ out.items[1].draw.first, out.items[1].draw.count },
    };
    try testing.expectEqual([2][2]u32{ .{ 0, 66 }, .{ 130, 64 } }, got);
    out.clearRetainingCapacity();
    try s.steps(.{ .x = 200, .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 66, .count = 64 } }, out.items[0]);
}

test "sent tracks 256-instance pages and advance clears only eased slots without setting fresh" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.end();
    try testing.expectEqual(0, s.sent.items.len);
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    for ([_]f32{ 0, 20 }) |x| {
        s.begin();
        for (0..16384) |_| s.item(0, square(0, 0));
        var box = square(x, 1);
        box.box.ease = ease;
        s.item(5, box);
        s.end();
        try testing.expectEqualSlices(u64, &.{ 0, 0 }, s.sent.items);
        if (x == 0) _ = s.advance(0);
    }
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(u32, 16384), s.going.items[0].slot);
    s.fresh = false;
    @memset(s.sent.items, ~@as(u64, 0));
    try testing.expect(s.advance(50 * ms));
    try testing.expect(!s.fresh);
    try testing.expectEqualSlices(u64, &.{ ~@as(u64, 0), ~@as(u64, 1) }, s.sent.items);
}

test "dropLeft shrinks sent without zeroing retained pages or setting fresh" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    for (0..16384) |_| s.item(0, square(0, 0));
    s.push(7, .{ .exit = fade_out });
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    _ = s.advance(0);
    s.begin();
    for (0..16384) |_| s.item(0, square(0, 0));
    s.end();
    try testing.expectEqual(2, s.sent.items.len);
    s.fresh = false;
    s.sent.items[0] = 0x55;
    _ = s.advance(100 * ms);
    try testing.expect(!s.fresh);
    try testing.expectEqualSlices(u64, &.{0x55}, s.sent.items);
}

test "a rounded wave invalidates the last sample outside the mathematical clip" {
    if (!zui.features.active.theme_wave) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const view: Rect = .{ .x = 215, .y = 206, .w = 160, .h = 110 };
    for (0..2) |i| {
        s.damage.clearRetainingCapacity();
        s.begin();
        const wave: zui.ThemeWave = .{ .radius = @floatFromInt(40 + i), .radii = @splat(9) };
        s.push(57, .{ .clip = .{ .rect = view }, .theme_wave = &wave });
        s.pop();
        s.end();
    }
    const edge = Rect{ .x = 217, .y = 316, .w = 1, .h = 1 };
    var hit = false;
    for (s.damage.items) |r| hit = hit or r.meets(edge);
    try testing.expect(hit);
    var list: std.ArrayList(Step) = .empty;
    defer list.deinit(s.gpa);
    try s.steps(edge, null, &list);
    try testing.expectEqual(1, list.items.len);
    try testing.expectEqual(0, list.items[0].backdrop);
}

test "the final GPU sample is invalidated even if the CPU transform already rounded to rest" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(101, .{ .transform = .{ 1, 0, 0, 1, 4, 3 } });
    s.item(102, square(4, 1));
    s.pop();
    s.end();
    try s.animate(101, .{
        .property = .translation,
        .from = .{ 0, 0 },
        .to = .{ 120, 0 },
        .duration_ms = 1000,
        .curve = .{ .cubic = .{ 0.25, 0.25, 0.75, 0.75 } },
    }, 0);
    _ = s.advance(std.time.ns_per_s - 1);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(std.time.ns_per_s + ms));
    try testing.expect(s.damage.items.len > 0);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(std.time.ns_per_s + 2 * ms));
    try testing.expectEqual(0, s.damage.items.len);
}
