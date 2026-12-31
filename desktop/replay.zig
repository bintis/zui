// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const model = @import("zui_core").scene;
const Textures = @import("zui_core").textures.Textures;
const Scene = model.Scene;
const Allocator = std.mem.Allocator;

pub const Replay = struct {
    pub const History = @import("presentation.zig").History;

    textures: Textures,
    scene: Scene,
    steps: std.ArrayList(model.Step) = .empty,
    transforms: std.ArrayList(model.TransformRecord) = .empty,
    motions: std.ArrayList(model.MotionRecord) = .empty,

    pub fn open(self: *Replay, alloc: Allocator) !void {
        self.* = .{ .textures = try Textures.init(alloc), .scene = undefined };
        self.scene = Scene.init(alloc, &self.textures, 0);
    }

    pub fn close(self: *Replay) void {
        const alloc = self.scene.gpa;
        self.steps.deinit(alloc);
        self.motions.deinit(alloc);
        self.transforms.deinit(alloc);
        self.scene.deinit();
        self.textures.deinit();
    }

    pub fn next(self: *Replay) void {
        self.textures.running = false;
        self.textures.frame += 1;
        self.scene.damage.clearRetainingCapacity();
        self.scene.whole = false;
        self.scene.moved = false;
        self.scene.fresh = false;
        self.steps.clearRetainingCapacity();
    }
};

test "windowless replay uses the same scene, records and commands" {
    var work: Replay = undefined;
    try work.open(std.testing.allocator);
    defer work.close();
    for (0..2) |i| {
        work.next();
        const s = &work.scene;
        s.begin();
        s.push(1, .{});
        s.item(2, model.square(12, 1));
        s.pop();
        s.end();
        try std.testing.expect(!s.failed);
        try std.testing.expect(!s.advance(@intCast(i)));
        try s.records(0, &work.transforms, &work.motions);
        try s.steps(.{ .w = 800, .h = 600 }, null, &work.steps);
        try std.testing.expectEqual(1, work.steps.items.len);
        try std.testing.expectEqual(1, work.steps.items[0].draw.count);
        if (i > 0) try std.testing.expectEqual(0, s.damage.items.len);
    }
}
