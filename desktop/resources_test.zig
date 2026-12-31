// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const core = @import("zui_core");
const zui = @import("root.zig");
const tex = core.textures;
const Api = core.resources.Api;
const Event = core.resources.Event;

test "only the newest stream pixels become ready before a shared picture is removed" {
    const Atlas = struct { textures: tex.Textures };
    const Camera = struct {
        ready: usize = 0,
        removed: usize = 0,
        version: u64 = 0,

        fn notify(ptr: *anyopaque, event: Event) void {
            const receiver: *@This() = @ptrCast(@alignCast(ptr));
            std.debug.assert(std.mem.eql(u8, event.key, "stream"));
            switch (event.kind) {
                .dropped => receiver.removed += 1,
                .ready => {
                    receiver.ready += 1;
                    receiver.version = event.version;
                },
            }
        }
    };
    var observer: Camera = .{};
    var a = Atlas{ .textures = try tex.Textures.init(std.testing.allocator) };
    const t = &a.textures;
    t.lean = false;
    defer t.deinit();
    const ops = Api(Atlas);
    ops.setPictureListener(&a, .{ .context = &observer, .notify = Camera.notify });
    const opts = zui.SurfaceOptions{ .streaming = true, .double_buffered = true };
    var bytes = [_]u8{ 0, 22, 0, 255 };
    const p = zui.Pixels{ .format = .rgba8, .width = 1, .height = 1, .bytes = &bytes };
    var prior: u64 = 0;
    for (1..100) |tick| {
        bytes[0] = @intCast(tick);
        try t.storeFullRes("stream", p, opts, 4096);
        const state = ops.pictureInfo(&a, "stream").?;
        try std.testing.expect(!state.ready and state.version > prior);
        try std.testing.expectEqual(4, state.queued_bytes);
        try std.testing.expectEqual(1, ops.progress(&a).count);
        try std.testing.expectEqual(0, observer.ready);
        prior = state.version;
    }
    const last = t.uploads.pop().?;
    try std.testing.expectEqual(99, last.bytes[0]);
    t.sent(last);
    const sent = ops.pictureInfo(&a, "stream").?;
    try std.testing.expect(sent.ready and sent.version == prior);
    try std.testing.expectEqual(0, sent.queued_bytes);
    try std.testing.expectEqual(1, observer.ready);
    try std.testing.expectEqual(prior, observer.version);
    t.drop("stream");
    try std.testing.expectEqual(1, observer.removed);
    try std.testing.expectEqual(null, ops.pictureInfo(&a, "stream"));
}

test "surface ownership covers success, bursts, rejected dimensions and drop" {
    const a = std.testing.allocator;
    var t = try tex.Textures.init(a);
    defer t.deinit();
    t.lean = false;
    const opts = zui.SurfaceOptions{ .streaming = true, .double_buffered = true };
    for ([_]usize{ 7, 16, 16, 16, 19 }) |len| {
        const bytes = try a.alloc(u8, len);
        @memset(bytes, 231);
        try t.storeFullRes("view", .{
            .format = .rgba8,
            .width = 2,
            .height = 2,
            .bytes = bytes,
            .owner = a,
        }, opts, 4096);
    }
    try std.testing.expectEqual(1, t.uploads.items.len);
    t.sent(t.uploads.pop().?);
    const bytes = try a.alloc(u8, 16);
    try t.storeFullRes("view", .{
        .format = .rgba8,
        .width = 2,
        .height = 2,
        .bytes = bytes,
        .owner = a,
    }, opts, 4096);
    t.drop("view");
    try std.testing.expect(!t.pending());
}

test "a same-key update invalidates just the picture, including its cached layer key" {
    var work: zui.Replay = undefined;
    try work.open(std.testing.allocator);
    defer work.close();
    const t = &work.textures;
    const scene = &work.scene;
    const area = zui.Rect{ .x = 17, .y = 32, .w = 12, .h = 12 };
    var keys: [2]u64 = undefined;
    for (&keys, 1..) |*key, tick| {
        work.next();
        var bytes = [_]u8{ @intCast(tick), 32, 64, 255 };
        const pixels = zui.Pixels{ .format = .rgba8, .width = 1, .height = 1, .bytes = &bytes };
        try t.storeFullRes("tile", pixels, .{}, 1024);
        t.sent(t.uploads.pop().?);
        scene.begin();
        scene.push(9, .{ .fade = @splat(1) });
        scene.item(8, .{ .picture = .{ .key = "tile", .rect = area } });
        scene.pop();
        scene.item(10, core.scene.square(141, 1));
        scene.end();
        key.* = scene.layerKey(0, .{ 0, 0, 60, 60 });
    }
    try std.testing.expect(keys[0] != keys[1]);
    try std.testing.expectEqualSlices(zui.Rect, &.{area}, scene.damage.items);
}

test "a shown stream stays in the scene while its next pixels wait" {
    if (!zui.features.active.surfaces) return error.SkipZigTest;
    var work: zui.Replay = undefined;
    try work.open(std.testing.allocator);
    defer work.close();
    const t = &work.textures;
    const scene = &work.scene;
    const opts = zui.SurfaceOptions{ .streaming = true, .double_buffered = true };
    const pixels = zui.Pixels{
        .width = 1,
        .height = 1,
        .format = .rgba8,
        .bytes = &.{ 22, 32, 64, 255 },
    };
    for (0..4) |tick| {
        work.next();
        try t.storeFullRes("video", pixels, opts, 1024);
        scene.begin();
        const rect = zui.Rect{ .w = 12, .h = 12 };
        scene.item(8, .{ .picture = .{ .key = "video", .rect = rect } });
        scene.end();
        try std.testing.expectEqual(@intFromBool(tick > 0), scene.now.instances.items.len);
        if (tick == 0) t.sent(t.uploads.pop().?);
    }
}

test "failed replacements release owned input once and preserve the published surface" {
    if (!zui.features.active.surfaces) return error.SkipZigTest;
    const test_api = std.testing;
    for ([_]usize{ 84, 87 }) |length| for (0..4) |step| {
        var mem = test_api.FailingAllocator.init(test_api.allocator, .{});
        var owner = test_api.FailingAllocator.init(test_api.allocator, .{});
        var t = try tex.Textures.init(mem.allocator());
        t.lean = false;
        defer t.deinit();
        const key = "existing";
        try t.storeFullRes(key, .{
            .width = 1,
            .height = 1,
            .format = .rgba8,
            .bytes = &.{ 3, 9, 5, 255 },
        }, .{}, 4096);
        t.sent(t.uploads.pop().?);
        const old = t.pictures.get(key).?;
        const payload = try owner.allocator().alloc(u8, length);
        @memset(payload, 23);
        mem.fail_index = mem.alloc_index + step;
        const result = t.storeFullRes(key, .{
            .format = .rgba8,
            .owner = owner.allocator(),
            .bytes = payload,
            .width = 7,
            .height = 3,
        }, .{ .streaming = true, .double_buffered = true }, 4096);
        if (result) |_| {
            try test_api.expect(t.pictures.get(key).?.version > old.version);
            try test_api.expectEqual(1, t.uploads.items.len);
            t.sent(t.uploads.pop().?);
        } else |err| {
            if (err != error.OutOfMemory) return err;
            try test_api.expect(mem.has_induced_failure);
            try test_api.expectEqual(old, t.pictures.get(key).?);
            try test_api.expectEqual(0, t.uploads.items.len);
        }
        try test_api.expectEqual(1, owner.allocations);
        try test_api.expectEqual(1, owner.deallocations);
        if (zui.features.active.external_import) {
            const prior = t.pictures.get(key).?;
            mem.fail_index = mem.alloc_index;
            try test_api.expectError(error.OutOfMemory, t.attachExternal(key, 3, 7));
            try test_api.expectEqual(prior, t.pictures.get(key).?);
        }
        t.drop(key);
    };
}
