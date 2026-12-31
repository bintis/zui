// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("zui_core").scene;
const testing = std.testing;
const ms = std.time.ns_per_ms;
const Rect = zui.Rect;
const Step = model.Step;
const Bench = model.Bench;
const square = model.square;

test "aligned shadows use their soft extent while rotated edges keep a device pixel" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const r = Rect{ .x = 20, .y = 30, .w = 100, .h = 40 };
    const turn = [6]f32{ 0, 1, -1, 0, 0, 0 };
    const soft: zui.Shadow = .{ .color = @splat(1), .offset = .{ 0, 0 }, .blur = 8, .spread = 0 };
    const item: zui.Item = .{ .shadow = .{ .rect = r, .shadow = soft } };
    for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| {
        s.scale = scale;
        s.begin();
        s.item(0, item);
        s.push(0, .{ .transform = turn });
        s.item(0, item);
        s.pop();
        s.end();
        const items = s.now.items.items;
        try testing.expectEqual(model.widen(r, 12), items[0].bounds);
        const rotated = model.boundsOf(turn, model.widen(r, 12 + 1 / scale));
        try testing.expectEqual(rotated, items[1].bounds);
    }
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
