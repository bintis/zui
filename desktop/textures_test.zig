// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const tex = @import("textures.zig");
const Textures = tex.Textures;
const pictures = tex.pictures;
const empty = tex.empty;
const weight = tex.weight;
const deferred = tex.deferred;
const chunk = tex.chunk;

test "an upload after the first waits only when the byte cap is spent" {
    try std.testing.expect(!deferred(0, 64 << 20));
    try std.testing.expect(!deferred(1 << 20, 1 << 20));
    try std.testing.expect(deferred(1 << 20, (1 << 20) + 1));
}

pub fn square(t: *Textures, key: []const u8, side: u32) !void {
    const bytes = try std.testing.allocator.alloc(u8, side * side * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    try t.store(key, .{ .format = .rgba8, .width = side, .height = side, .bytes = bytes }, false);
}

test "trim drops the oldest chunk when chunks hold more than the limit" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const keys = [_][]const u8{ "a", "b", "c" };
    for (keys, [_]u32{ 100, 200, 400 }) |key, side| try square(&t, key, side);
    for ([_][]const u8{ "b", "a", "c" }) |key| {
        t.frame += 1;
        _ = t.picture(key, 0);
    }
    t.builds[0] += 1;
    const chunks = [2]u8{ t.pictures.get("a").?.texture, t.pictures.get("c").?.texture };
    t.trim(weight(t.slots[chunks[0]]) + weight(t.slots[chunks[1]]));
    try std.testing.expect(t.pictures.get("b") == null);
    try std.testing.expect(t.pictures.get("a") != null and t.pictures.get("c") != null);
}

test "a pinned picture survives trim, and the oldest home loses its pictures first" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "old", 100);
    t.frame += 1;
    _ = t.picture("old", 0);
    t.keep("old", 7);
    for ([_]u32{ 0, 9 }, [_][]const u8{ "old", "new" }) |home, left| {
        try square(&t, "new", 200);
        t.frame += 1;
        _ = t.picture("new", 0);
        t.keep("new", home);
        t.builds[0] += 1;
        t.trim(weight(t.slots[t.pictures.get(left).?.texture]));
        try std.testing.expectEqual(1, t.pictures.count());
        try std.testing.expect(t.pictures.get(left) != null);
    }
}

test "a long scroll stays inside the picture limits and keeps the window of another home" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    t.lean = false;
    t.limits = .{ 3 << 23, 1 << 22 };
    try std.testing.expectEqual(1 << 23, tex.footprint(pictures, 64));
    var name: [8]u8 = undefined;
    for (0..336) |at| {
        const home: u32 = if (at < 36) 1 else 2;
        try square(&t, try std.fmt.bufPrint(&name, "{d}", .{at}), 128);
        if (at % 50 == 0) try square(&t, try std.fmt.bufPrint(&name, "L{d}", .{at}), 512);
        for (t.uploads.items) |u| t.sent(u);
        t.uploads.clearRetainingCapacity();
        t.frame += 1;
        t.builds[0] += 1;
        const first: usize = if (home == 1) 0 else @max(36, at -| 49);
        for (first..at + 1) |shown| {
            const key = try std.fmt.bufPrint(&name, "{d}", .{shown});
            try std.testing.expect(t.picture(key, 0) != null);
            t.keep(key, home);
        }
        var held: [2]u64 = .{ 0, 0 };
        for (t.slots) |slots| {
            if (!tex.isBucketPicture(slots.class)) continue;
            const bytes = tex.footprint(slots.class, slots.layers);
            held[@intFromBool(slots.class != pictures)] += bytes;
        }
        try std.testing.expect(held[0] <= 3 << 23 and held[1] <= 1 << 22);
    }
    try std.testing.expectEqual(null, t.needy(4));
    for (0..36) |at| {
        const key = try std.fmt.bufPrint(&name, "{d}", .{at});
        try std.testing.expect(t.pictures.get(key) != null);
    }
}

test "a 2048 pixel picture halves into the 1024 class" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "a", 2048);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    const sizes = [3]u32{ entry.width, entry.height, entry.side };
    try std.testing.expectEqual([3]u32{ 1024, 1024, 1024 }, sizes);
    try std.testing.expectEqual(1024 * 1024 * 4, t.uploads.items[0].bytes.len);
}

test "a 4097 pixel picture halves three times with 2x2 means" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 4097 * 2 * 4);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, at| byte.* = @intCast((at / 4) % 251);
    try t.store("a", .{ .format = .rgba8, .width = 4097, .height = 2, .bytes = bytes }, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual([2]u32{ 513, 1 }, [2]u32{ entry.width, entry.height });
    const out = t.uploads.items[0].bytes;
    try std.testing.expectEqual(513 * 4, out.len);
    const texels = [3]u8{ out[0], out[256 * 4], out[512 * 4] };
    try std.testing.expectEqual([3]u8{ 44, 84, 121 }, texels);
    try std.testing.expectEqualSlices(u8, &.{ 121, 121, 121, 121 }, out[512 * 4 ..]);
}

test "halving keeps the last column and row of an odd picture" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 2049 * 3 * 4);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, at| {
        const edge = (at / 4) % 2049 == 2048 or at / 4 / 2049 == 2;
        byte.* = if (edge) 255 else 0;
    }
    try t.store("a", .{ .format = .rgba8, .width = 2049, .height = 3, .bytes = bytes }, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual([2]u32{ 513, 1 }, [2]u32{ entry.width, entry.height });
    const out = t.uploads.items[0].bytes;
    const texels = [3]u8{ out[0], out[511 * 4], out[512 * 4] };
    try std.testing.expectEqual([3]u8{ 128, 128, 255 }, texels);
}

test "a 2048 pixel picture with two levels uploads level 1" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const top = 2048 * 2048 * 4;
    const bytes = try std.testing.allocator.alloc(u8, top + 1024 * 1024 * 4);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, at| byte.* = @truncate(at % 253);
    const pixels: zui.Pixels = .{
        .format = .rgba8,
        .width = 2048,
        .height = 2048,
        .levels = 2,
        .bytes = bytes,
    };
    try t.store("a", pixels, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(1024, entry.width);
    try std.testing.expectEqualSlices(u8, bytes[top..], t.uploads.items[0].bytes);
}

test "a bc7 picture whose smallest level is over 1024 pixels is not kept" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 512 * 512 * 16);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    try t.store("a", .{ .format = .bc7, .width = 2048, .height = 2048, .bytes = bytes }, true);
    try std.testing.expect(t.pictures.get("a") == null);
}

test "the eight 256 pixel covers of a grid row are due in one frame however long its build ran" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const keys = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i" };
    for (keys) |key| try square(&t, key, 256);
    t.running = true;
    for (keys[0..8]) |key| {
        const at = t.due(key) orelse return error.TestUnexpectedResult;
        t.sent(t.uploads.orderedRemove(at));
    }
    try std.testing.expect(t.due("i") == null);
}

test "a picture asked for uploads at once while the frame cap allows" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    for ([_][]const u8{ "a", "b", "c" }) |key| try square(&t, key, 512);
    t.start();
    for ([_][]const u8{ "a", "b" }) |key| {
        const at = t.due(key) orelse return error.TestUnexpectedResult;
        t.sent(t.uploads.orderedRemove(at));
    }
    try std.testing.expect(t.due("c") == null);
    try std.testing.expectEqual(1, t.uploads.items.len);
}

test "a path that opens a new page queues the page and its mask in a full upload list" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try t.uploads.ensureTotalCapacityPrecise(std.testing.allocator, 1);
    const corners = [_]zui.Command{
        .{ .move = .{ 0, 0 } },
        .{ .line = .{ 16, 0 } },
        .{ .line = .{ 0, 16 } },
    };
    const shape: zui.Path = .{ .commands = &corners, .fill = .{ .color = .{ 1, 1, 1, 1 } } };
    const spot = try t.path(shape, .{ 1, 1 }, .fill, 0) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(2, t.uploads.items.len);
    for (t.uploads.items) |u| try std.testing.expectEqual(spot.texture, u.texture);
    try std.testing.expectEqual(0, t.uploads.items[0].bytes.len);
    try std.testing.expectEqual(@as(usize, spot.width) * spot.height, t.uploads.items[1].bytes.len);
}

test "chunks of a class start with one layer and double up to the class depth" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var names: [20][3]u8 = undefined;
    for (&names, 0..) |*name, at| _ = try std.fmt.bufPrint(name, "k{d:0>2}", .{at});
    for (&names) |*name| try square(&t, name, 512);
    var layers: [5]u16 = undefined;
    for (&layers, t.slots[0..5]) |*count, slots| count.* = slots.layers;
    try std.testing.expectEqual([5]u16{ 1, 2, 4, 8, 16 }, layers);
    try std.testing.expectEqual(512 * 512 * 16 * 4 / 3 * 4, weight(t.slots[4]));
    try std.testing.expectEqual(16, t.depth(pictures + 2));
    try std.testing.expectEqual(null, t.needy(4));
}

test "a class asks for a spare chunk when less than a quarter of its next chunk is free" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "a", 128);
    try std.testing.expectEqual(pictures, t.needy(4).?);
    t.drop("a");
    try std.testing.expectEqual(null, t.needy(4));
}

test "a spare chunk is used last and trim drops it last" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "x", 256);
    try square(&t, "a", 128);
    t.drop("x");
    t.slots[0].layers = 1;
    t.slots[0].class = pictures;
    t.slots[1].layers = 2;
    try t.slots[1].free.ensureTotalCapacity(std.testing.allocator, 2);
    try square(&t, "b", 128);
    try std.testing.expectEqual(1, t.pictures.get("b").?.texture);
    t.builds[0] += 1;
    t.trim(weight(t.slots[1]));
    try std.testing.expectEqual(0, t.pictures.count());
    try std.testing.expectEqual(pictures, t.slots[0].class);
    t.trim(0);
    try std.testing.expectEqual(empty, t.slots[0].class);
}
