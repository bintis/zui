// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const tex = @import("textures.zig");

pub const Info = struct {
    size: [2]u32,
    ready: bool,
    version: u64,
    queued_bytes: u64,
};

pub const Event = struct {
    kind: enum { ready, dropped },
    key: []const u8,
    version: u64,
    size: [2]u32,
};

pub const Listener = struct {
    context: *anyopaque,
    notify: *const fn (*anyopaque, Event) void,
};

pub const Progress = struct {
    count: usize = 0,
    bytes: u64 = 0,
    uploaded: u64 = 0,
    deferred: usize = 0,
};

pub fn Api(comptime Atlas: type) type {
    return struct {
        pub fn setLimits(a: *Atlas, budgets: ?[2]u64) void {
            a.textures.limits = budgets;
        }

        pub fn limits(a: *const Atlas) ?[2]u64 {
            return a.textures.limits;
        }

        pub fn keep(a: *Atlas, key: []const u8, home: u32) void {
            a.textures.keep(key, home);
        }

        pub fn setPictureListener(a: *Atlas, observer: ?Listener) void {
            a.textures.listener = observer;
        }

        pub fn pictureInfo(a: *const Atlas, key: []const u8) ?Info {
            const entry = a.textures.pictures.getEntry(key) orelse return null;
            const p = entry.value_ptr;
            var bytes: u64 = 0;
            if (!p.ready) for (a.textures.uploads.items) |*u| {
                if (u.key != null and u.key.?.ptr == entry.key_ptr.ptr) bytes += u.bytes.len;
            };
            return .{
                .size = .{ p.width, p.height },
                .ready = p.ready,
                .version = p.version,
                .queued_bytes = bytes,
            };
        }

        pub fn progress(a: *const Atlas) Progress {
            const t = &a.textures;
            var result: Progress = .{ .uploaded = t.uploaded };
            for (t.uploads.items) |*u| {
                result.count += 1;
                result.bytes += u.bytes.len;
                const limited = u.key != null and !u.immediate;
                const over = limited and tex.deferred(t.uploaded, u.bytes.len);
                if (u.waits or over) result.deferred += 1;
            }
            return result;
        }
    };
}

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
        scene.item(10, @import("scene.zig").square(141, 1));
        scene.end();
        key.* = scene.layerKey(0, .{ 0, 0, 60, 60 });
    }
    try std.testing.expect(keys[0] != keys[1]);
    try std.testing.expectEqualSlices(zui.Rect, &.{area}, scene.damage.items);
}
