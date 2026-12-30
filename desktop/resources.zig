// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const tex = @import("textures.zig");
const surface = @import("zui_core").surface;
const Allocator = std.mem.Allocator;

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
    references: u32 = 0,
    source: ?*const anyopaque = null,

    pub fn scenes(event: Event, canvas: anytype) u4 {
        const registry: *const anyopaque = &canvas.atlas.textures;
        if (registry != event.source) return 0;
        const first = @as(u5, canvas.seat) * tex.canvas_scenes;
        return @truncate(event.references >> first);
    }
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
        pub fn picture(a: *Atlas, key: []const u8, pixels: zui.Pixels) Allocator.Error!void {
            return a.textures.store(key, pixels, a.device.compressed);
        }

        pub fn pictureFullRes(
            a: *Atlas,
            key: []const u8,
            pixels: zui.Pixels,
            opts: surface.SurfaceOptions,
        ) Allocator.Error!void {
            return a.textures.storeFullRes(key, pixels, opts, a.device.max_image_dim);
        }

        pub fn updateStream(a: *Atlas, key: []const u8, pixels: zui.Pixels) Allocator.Error!void {
            return a.textures.storeFullRes(
                key,
                pixels,
                .{ .streaming = true, .double_buffered = true },
                a.device.max_image_dim,
            );
        }

        pub fn pictureSize(a: *const Atlas, key: []const u8) ?[2]u32 {
            const p = a.textures.pictures.get(key) orelse return null;
            return .{ p.width, p.height };
        }

        pub fn pictureTrim(a: *Atlas, limit_bytes: u64) void {
            a.textures.trim(limit_bytes);
        }

        pub fn glyphPage(a: *Atlas, colored: bool) ?u32 {
            const class = if (colored) tex.color_glyphs else tex.glyphs;
            const place = a.textures.page(class) orelse return null;
            const flag: u32 = if (colored) tex.colored_page else 0;
            return flag | (@as(u32, place.texture) << 16) | place.layer;
        }

        pub fn glyphUpdate(
            a: *Atlas,
            page: u32,
            x: u32,
            y: u32,
            width: u32,
            height: u32,
            pixels: []const u8,
            row: u32,
        ) void {
            const side = zui.glyph_side;
            if (width == 0 or height == 0 or width > side or height > side) return;
            if (x > side - width or y > side - height) return;
            const t = &a.textures;
            const place = t.glyph(page) orelse return;
            const class = t.slots[place.texture].class;
            const span = @as(usize, row) * (height - 1) + width * tex.texelBytes(class);
            if (pixels.len < span) return;
            const bytes = t.gpa.dupe(u8, pixels[0..span]) catch return;
            const item: tex.Upload = .{
                .texture = place.texture,
                .layer = place.layer,
                .x = x,
                .y = y,
                .width = width,
                .height = height,
                .row = row,
                .bytes = bytes,
            };
            t.uploads.append(t.gpa, item) catch t.gpa.free(bytes);
        }

        pub fn glyphDrop(a: *Atlas, page: u32) void {
            const place = a.textures.glyph(page) orelse return;
            a.textures.give(place.texture, place.layer);
        }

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
                if (u.stream == .bound) continue;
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
