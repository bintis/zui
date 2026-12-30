// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const Scene = zui.Scene;
const Rect = zui.Rect;
const Textures = @typeInfo(@FieldType(Scene, "textures")).pointer.child;
const Steps = @FieldType(zui.Replay, "steps");
const expect = std.testing.expect;
const gpa = std.testing.allocator;
const white: zui.Color = @splat(1);
const epoch = std.time.ns_per_s;
const linear = zui.Curve{ .cubic = .{ 0, 0, 1, 1 } };
const spring = zui.Curve{ .spring = .{ .mass = 1, .stiffness = 100, .damping = 3 } };

const Input = struct {
    nested: bool = false,
    shadow: bool = false,
    count: u32 = 1,
    slot: u32 = 0,
    curve: zui.Curve = linear,
    ms: u64 = 50,

    fn draw(job: Input, s: *Scene, left: f32) !void {
        s.begin();
        if (job.nested) {
            s.push(1, .{ .transform = .{ 1, 0, 0, 1, 11, 6 } });
            s.push(2, .{ .clip = .{ .rect = .{ .w = 1024, .h = 160 } } });
        }
        for (0..job.count) |i| {
            const x = if (i == job.slot) left else 850;
            const rect = Rect{ .x = x, .y = 30, .w = 18, .h = 17 };
            const tag: u32 = @intCast(i + 3);
            const ease: ?zui.Ease = if (i == job.slot)
                .{ .duration_ms = 100, .curve = job.curve }
            else
                null;
            if (job.shadow and i == job.slot) {
                s.item(tag, .{ .shadow = .{
                    .rect = rect,
                    .shadow = .{ .color = white, .offset = .{ 0, 0 }, .blur = 8, .spread = 0 },
                    .ease = ease,
                } });
            } else {
                s.item(tag, .{ .box = .{
                    .rect = rect,
                    .fill = .{ .color = white },
                    .ease = ease,
                } });
            }
        }
        if (job.nested) {
            s.pop();
            s.pop();
        }
        s.end();
        try expect(!s.failed);
    }

    fn sample(job: Input) !void {
        var tex = try Textures.init(gpa);
        defer tex.deinit();
        var scene = Scene.init(gpa, &tex, 0);
        defer scene.deinit();
        var steps: Steps = .empty;
        defer steps.deinit(gpa);
        try job.draw(&scene, 24);
        _ = scene.advance(epoch);
        scene.damage.clearRetainingCapacity();
        scene.whole = false;
        try job.draw(&scene, 424);
        _ = scene.advance(epoch + job.ms * std.time.ns_per_ms);
        const e = scene.now.items.items[job.slot];
        const instance = scene.now.instances.items[e.first];
        const rect = instance.rect;
        const elapsed: f64 = @floatFromInt(job.ms);
        const oracle = zui.sample(job.curve, 100, elapsed, 0, 1, 0);
        const predicted: f32 = @floatCast(24 + 400 * oracle.value);
        try std.testing.expectApproxEqAbs(predicted, rect[0], 0.001);
        const x = rect[0] + @as(f32, if (job.nested) 11 else 0);
        const dx: f32 = if (job.shadow) -3 else 2;
        const probe = Rect{ .x = x + dx, .y = 40, .w = 1, .h = 1 };
        var damaged = scene.whole;
        for (scene.damage.items) |r| damaged = damaged or r.meets(probe);
        try expect(damaged);
        try scene.steps(probe, null, &steps);
        for (steps.items) |step| switch (step) {
            .draw => |d| if (d.first <= e.first and d.first + d.count > e.first) return,
            else => {},
        };
        return error.CulledCurrentSample;
    }
};

test "the destination of a completed ease remains drawable" {
    try (Input{ .ms = 150 }).sample();
}

test "a moving instance intersects damage at its current position" {
    try (Input{}).sample();
}

test "the current shadow penumbra is visible inside nested clips" {
    try (Input{ .nested = true, .shadow = true }).sample();
}

test "chunk boundaries include moving geometry" {
    for ([_]u32{ 0, 1, 62, 63, 64, 65, 126, 127 }) |i| {
        try (Input{ .slot = i, .count = 128 }).sample();
    }
}

test "a spring can overshoot both endpoints" {
    try (Input{ .curve = spring, .ms = 300, .nested = true }).sample();
}

test "a simultaneous group shift and ease retain both sampled positions" {
    var t = try Textures.init(gpa);
    defer t.deinit();
    var scene = Scene.init(gpa, &t, 0);
    defer scene.deinit();
    var steps: Steps = .empty;
    defer steps.deinit(gpa);
    const input = Input{ .nested = true };
    try input.draw(&scene, 24);
    _ = scene.advance(epoch);
    try input.draw(&scene, 424);
    try scene.animate(1, .{
        .property = .translation,
        .from = .{ 0, 0 },
        .to = .{ 0, 300 },
        .duration_ms = 100,
        .curve = linear,
    }, epoch);
    _ = scene.advance(epoch + 50 * std.time.ns_per_ms);
    scene.damage.clearRetainingCapacity();
    _ = scene.advance(epoch + 75 * std.time.ns_per_ms);
    for ([_]Rect{
        .{ .x = 236, .y = 190, .w = 2, .h = 2 },
        .{ .x = 336, .y = 265, .w = 2, .h = 2 },
    }) |probe| {
        var changed = false;
        for (scene.damage.items) |r| changed = changed or r.meets(probe);
        try expect(changed);
    }
    try scene.steps(.{ .x = 336, .y = 265, .w = 2, .h = 2 }, null, &steps);
    try std.testing.expectEqual(1, steps.items.len);
}
