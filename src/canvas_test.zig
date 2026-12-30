// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const canvas = @import("canvas.zig");
const tex = @import("textures.zig");
const vk = @import("vulkan");
const gpu = @import("gpu/device.zig");
const exporting = @import("gpu/export.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const glass = @import("glass.zig");
const Atlas = @import("atlas.zig").Atlas;
const Canvas = canvas.Canvas;
const Textures = tex.Textures;
const Scene = model.Scene;
const Image = targets.Image;
const glyphs = tex.glyphs;
const paths = tex.paths;
const pictures = tex.pictures;
const empty = tex.empty;
const weight = tex.weight;
const cleared = canvas.cleared;
const deferred = tex.deferred;
const layered = canvas.layered;
const screen = canvas.screen;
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

var submits: u32 = 0;

fn ended(_: vk.VkCommandBuffer) callconv(.c) vk.VkResult {
    return vk.VK_SUCCESS;
}

fn submitted(
    _: vk.VkQueue,
    _: u32,
    _: [*c]const vk.VkSubmitInfo,
    _: vk.VkFence,
) callconv(.c) vk.VkResult {
    submits += 1;
    return vk.VK_SUCCESS;
}

fn stamped(
    _: vk.VkCommandBuffer,
    _: vk.VkPipelineStageFlags,
    _: vk.VkQueryPool,
    _: u32,
) callconv(.c) void {}

test "a frame without damage still submits its recorded uploads" {
    var device: gpu.Device = undefined;
    device.d.vkEndCommandBuffer = &ended;
    device.d.vkQueueSubmit = &submitted;
    device.d.vkCmdWriteTimestamp = &stamped;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8, .whole = false };
    target.recording = true;
    var c: Canvas = undefined;
    c.target = &target;
    var atlas: Atlas = undefined;
    atlas.pending = null;
    c.atlas = &atlas;
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    submits = 0;
    try std.testing.expect(!c.show(true, .{ 0, 0, 0, 1 }, &shown));
    try std.testing.expectEqual(1, submits);
    try std.testing.expect(!target.recording and !target.changed());
}

fn refused(_: vk.VkCommandBuffer) callconv(.c) vk.VkResult {
    return vk.VK_ERROR_FEATURE_NOT_PRESENT;
}

test "a frame whose command buffer fails to end stops recording and submits nothing" {
    var device: gpu.Device = undefined;
    device.d.vkEndCommandBuffer = &refused;
    device.d.vkQueueSubmit = &submitted;
    device.d.vkCmdWriteTimestamp = &stamped;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8, .whole = false };
    target.recording = true;
    submits = 0;
    try std.testing.expectError(error.VulkanFailed, target.send());
    try std.testing.expectEqual(0, submits);
    try std.testing.expect(!target.recording);
}

var waited: ?u64 = null;

fn waiting(
    _: vk.VkDevice,
    _: u32,
    _: [*c]const vk.VkFence,
    _: vk.VkBool32,
    timeout: u64,
) callconv(.c) vk.VkResult {
    waited = timeout;
    return vk.VK_TIMEOUT;
}

test "a slot still in use makes commands fail at once and keeps the slot" {
    var device: gpu.Device = undefined;
    device.d.vkWaitForFences = &waiting;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8 };
    target.slots[1].pending = true;
    try std.testing.expectError(error.Busy, target.commands());
    try std.testing.expectEqual(0, waited.?);
    try std.testing.expectEqual(0, target.slot);
    try std.testing.expect(!target.recording);
}

test "a tapped frame comes back in order once its slot is free and never waits" {
    var device: gpu.Device = undefined;
    device.d.vkWaitForFences = &waiting;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8, .whole = false };
    try std.testing.expect(try target.tapped() == null);
    try std.testing.expect(target.tapping and target.whole);
    target.shots[0] = .{ .count = 1, .slot = 0, .round = 1, .ns = 5 };
    target.shots[1] = .{ .count = 1, .slot = 1, .round = 1, .ns = 6 };
    target.shot = 2;
    target.unread = 2;
    target.slots[0] = .{ .round = 1, .pending = true };
    target.slots[1].round = 1;
    waited = null;
    try std.testing.expect(try target.tapped() == null);
    try std.testing.expectEqual(0, waited.?);
    target.slots[0].round = 2;
    try std.testing.expectEqual(5, (try target.tapped()).?.ns);
    try std.testing.expectEqual(6, (try target.tapped()).?.ns);
    try std.testing.expect(try target.tapped() == null);
}

test "damage joins only the rectangles that overlap" {
    var target: targets.Target = .{ .device = undefined, .width = 100, .height = 100 };
    target.whole = false;
    for ([_][4]i32{ .{ 0, 0, 10, 10 }, .{ 90, 90, 100, 100 }, .{ 5, 5, 20, 20 } }) |box| {
        target.addDamage(box);
    }
    try std.testing.expectEqual(2, target.damaged);
    try std.testing.expectEqual(90, target.damage[0].offset.x);
    try std.testing.expectEqual(20, target.damage[1].extent.width);
    target.addDamage(.{ 15, 15, 95, 95 });
    try std.testing.expectEqual(1, target.damaged);
    try std.testing.expectEqual(100, target.damage[0].extent.height);
}

test "a clear keeps the background alpha only on a blended surface" {
    const background = zui.Color{ 0.5, 0.25, 1, 0.5 };
    try std.testing.expectEqual([4]f32{ 0.25, 0.125, 0.5, 0.5 }, cleared(true, background));
    try std.testing.expectEqual([4]f32{ 0.5, 0.25, 1, 1 }, cleared(false, background));
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, cleared(true, .{ 1, 1, 1, -1 }));
    try std.testing.expectEqual([4]f32{ 1, 1, 1, 1 }, cleared(true, .{ 1, 1, 1, 2 }));
}

test "memory adds the bytes of each kind of allocation" {
    var frames = [2]Image{ .{ .width = 4, .height = 2 }, .{ .width = 4, .height = 2 } };
    var target: targets.Target = .{ .device = undefined, .width = 4, .height = 2 };
    target.frames = &frames;
    target.canvas.footprint = 100;
    target.slots[1].staging.footprint = 1 << 20;
    var c: Canvas = undefined;
    c.target = &target;
    var atlas: Atlas = undefined;
    c.atlas = &atlas;
    c.atlas.arrays = @splat(.{});
    c.atlas.held = @splat(empty);
    c.stores = @splat(.{});
    c.layers = .empty;
    c.sheets = .empty;
    c.backdrop = .{};
    if (comptime zui.features.active.world) c.panes = .{};
    c.glass = .{};
    c.backdrop.image.footprint = 10;
    c.glass.lens.image.footprint = 20;
    c.glass.buffer.footprint = 7;
    for ([_]u8{ glyphs, paths, pictures, pictures + 5 }, 0..) |class, at| {
        c.atlas.held[at] = class;
        c.atlas.arrays[at].footprint = 1000 * (at + 1);
    }
    c.stores[2].buffer.footprint = 64;
    const m = c.memory();
    try std.testing.expectEqual(2, m.images);
    try std.testing.expectEqual(64, m.swapchain);
    try std.testing.expectEqual(100, m.canvas);
    const kinds = [3]u64{ m.glyphs, m.paths, m.pictures };
    try std.testing.expectEqual([3]u64{ 1000, 2000, 7000 }, kinds);
    try std.testing.expectEqual(4, m.chunks);
    try std.testing.expectEqual(30, m.layers);
    try std.testing.expectEqual(64 + 7, m.records);
    try std.testing.expectEqual(1 << 20, m.staging);
}

test "a phone screen asks for 3 FIFO images and a desktop screen keeps mailbox" {
    const phone: zui.Options = .{ .present = .fifo, .images = 3, .spare = true };
    try std.testing.expectEqual(phone, screen(true));
    const desktop: zui.Options = .{ .present = .mailbox, .images = 0, .spare = true };
    try std.testing.expectEqual(desktop, screen(false));
}

test "a layer is kept only while a scene has a group that needs one" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var scenes = [2]Scene{
        Scene.init(std.testing.allocator, &t, 0),
        Scene.init(std.testing.allocator, &t, 1),
    };
    defer for (&scenes) |*s| s.deinit();
    const fill: zui.Fill = .{ .color = @splat(1) };
    const box: zui.Item = .{ .box = .{ .rect = .{ .w = 8, .h = 8 }, .fill = fill } };
    for ([_]f32{ 8, 0 }, [_]usize{ 1, 0 }) |blur, count| {
        scenes[1].begin();
        scenes[1].push(1, .{ .blur = blur });
        scenes[1].item(2, box);
        scenes[1].pop();
        scenes[1].end();
        try std.testing.expectEqual(count, layered(&scenes));
    }
}

test "trim waits for no slot and reports a slot that the GPU still uses" {
    var device: gpu.Device = undefined;
    device.d.vkWaitForFences = &waiting;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8 };
    target.slots[0].pending = true;
    waited = null;
    try std.testing.expect(!target.trim(0));
    try std.testing.expectEqual(0, waited.?);
    target.slots[0].pending = false;
    try std.testing.expect(target.trim(0));
}

test "a lean atlas keeps keyed upload bytes in pages and other bytes in its allocator" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try std.testing.expectEqual(std.heap.page_allocator.vtable, t.heap(true).vtable);
    try std.testing.expectEqual(t.gpa.vtable, t.heap(false).vtable);
    try square(&t, "a", 128);
    try std.testing.expect(t.uploads.items[0].key != null);
    t.drop("a");
    try square(&t, "b", 128);
    var owned = try Textures.init(std.testing.allocator);
    defer owned.deinit();
    owned.lean = false;
    try square(&owned, "a", 128);
    try std.testing.expectEqual(owned.gpa.vtable, owned.heap(true).vtable);
}

test "a picture without mips keeps level 0 only in a chunk of one level" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 300 * 300 * 4 + 150 * 150 * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 7);
    const pixels: zui.Pixels = .{
        .format = .rgba8,
        .width = 300,
        .height = 300,
        .levels = 2,
        .bytes = bytes,
        .mips = false,
    };
    try t.store("a", pixels, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(1, entry.levels);
    try std.testing.expectEqual(300 * 300 * 4, t.uploads.items[0].bytes.len);
    try std.testing.expectEqual(1, chunk(t.slots[entry.texture].class).levels);
    try std.testing.expectEqual(512 * 512 * 4, weight(t.slots[entry.texture]));
    try square(&t, "b", 300);
    const mipped = t.slots[t.pictures.get("b").?.texture];
    try std.testing.expectEqual(10, chunk(mipped.class).levels);
    try std.testing.expectEqual(512 * 512 * 4 / 3 * 4, weight(mipped));
}

test "an atlas of an owned canvas gives each chunk the full class depth at once" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    t.lean = false;
    try square(&t, "a", 512);
    try std.testing.expectEqual(pictures + 2, t.slots[0].class);
    try std.testing.expectEqual(16, t.slots[0].layers);
    try std.testing.expectEqual(chunk(glyphs).layers, t.depth(glyphs));
}

test "a new path gets a spot when paths still in use keep every path chunk busy" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const corners = [_]zui.Command{
        .{ .move = .{ 0, 0 } },
        .{ .line = .{ 16, 0 } },
        .{ .line = .{ 0, 16 } },
    };
    const shape: zui.Path = .{ .commands = &corners, .fill = .{ .color = .{ 1, 1, 1, 1 } } };
    var live: [2]?f32 = .{ null, null };
    var first: ?u8 = null;
    for (0..64) |at| {
        t.builds[0] += 1;
        const size = 24 + @as(f32, @floatFromInt(at)) / 8;
        const spot = try t.path(shape, @splat(size), .fill, 0);
        try std.testing.expect(spot != null);
        first = first orelse spot.?.texture;
        if (live[0] == null) live[0] = size;
        if (live[1] == null and spot.?.texture != first.?) live[1] = size;
        for (live) |kept| {
            const k = kept orelse continue;
            try std.testing.expect(try t.path(shape, @splat(k), .fill, 0) != null);
        }
    }
}

test "ship uploads only intersecting 256-instance pages, coalesces, and skips sent pages" {
    const Mock = struct {
        var copies: [4][2]u64 = undefined;
        var count: usize = 0;
        var barriers: usize = 0;
        fn copy(
            _: vk.VkCommandBuffer,
            _: vk.VkBuffer,
            _: vk.VkBuffer,
            n: u32,
            regions: [*c]const vk.VkBufferCopy,
        ) callconv(.c) void {
            for (regions[0..n]) |r| {
                copies[count] = .{ r.dstOffset, r.size };
                count += 1;
            }
        }
        fn barrier(
            _: vk.VkCommandBuffer,
            _: vk.VkPipelineStageFlags,
            _: vk.VkPipelineStageFlags,
            _: vk.VkDependencyFlags,
            _: u32,
            _: [*c]const vk.VkMemoryBarrier,
            _: u32,
            _: [*c]const vk.VkBufferMemoryBarrier,
            _: u32,
            _: [*c]const vk.VkImageMemoryBarrier,
        ) callconv(.c) void {
            barriers += 1;
        }
    };
    Mock.count = 0;
    Mock.barriers = 0;
    var device: gpu.Device = undefined;
    device.d.vkCmdCopyBuffer = &Mock.copy;
    device.d.vkCmdPipelineBarrier = &Mock.barrier;
    const staging = try std.testing.allocator.alloc(u8, 64 << 10);
    defer std.testing.allocator.free(staging);
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8, .recording = true };
    target.slots[0].staging = .{ .size = staging.len, .bytes = staging.ptr };
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var c: Canvas = undefined;
    c.target = &target;
    c.stores = @splat(.{});
    c.stores[0].base[0] = 10;
    c.steps = .empty;
    defer c.steps.deinit(std.testing.allocator);
    c.scenes[0] = Scene.init(std.testing.allocator, &t, 0);
    defer c.scenes[0].deinit();
    const fill: zui.Fill = .{ .color = @splat(1) };
    const on: zui.Item = .{ .box = .{ .rect = .{ .w = 10, .h = 10 }, .fill = fill } };
    const off: zui.Item = .{ .box = .{ .rect = .{ .x = 500, .w = 10, .h = 10 }, .fill = fill } };
    const s = &c.scenes[0];
    s.begin();
    for (0..256) |_| s.item(0, on);
    for (0..256) |_| s.item(0, off);
    for (0..44) |_| s.item(0, on);
    s.end();
    const stride = @sizeOf(model.Instance);
    const view: zui.Rect = .{ .w = 50, .h = 50 };
    try c.ship(0, &.{view}, null);
    try std.testing.expectEqual(2, Mock.count);
    try std.testing.expectEqual([2]u64{ 10 * stride, 256 * stride }, Mock.copies[0]);
    try std.testing.expectEqual([2]u64{ (10 + 512) * stride, 44 * stride }, Mock.copies[1]);
    try std.testing.expectEqual(2, Mock.barriers);
    try std.testing.expectEqual(@as(u64, 5), s.sent.items[0]);
    try c.ship(0, &.{view}, null);
    try std.testing.expectEqual(2, Mock.count);
    const far: zui.Rect = .{ .x = 500, .w = 50, .h = 50 };
    try c.ship(0, &.{far}, null);
    try std.testing.expectEqual(3, Mock.count);
    try std.testing.expectEqual([2]u64{ (10 + 256) * stride, 256 * stride }, Mock.copies[2]);
    try std.testing.expectEqual(@as(u64, 7), s.sent.items[0]);
    s.begin();
    for (0..300) |_| s.item(0, on);
    s.end();
    try c.ship(0, &.{view}, null);
    try std.testing.expectEqual(4, Mock.count);
    try std.testing.expectEqual([2]u64{ 10 * stride, 300 * stride }, Mock.copies[3]);
    try std.testing.expectEqual(@as(u64, 3), s.sent.items[0]);
}

test "full-res surface keeps 2560x1440 dimensions and double-buffered streams swap layers" {
    if (!zui.features.active.surfaces) return;
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const w: u32 = 2560;
    const h: u32 = 1440;
    const bytes = try std.testing.allocator.alloc(u8, w * h * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 42);
    const pix: zui.Pixels = .{ .format = .rgba8, .width = w, .height = h, .bytes = bytes };
    try t.storeFullRes("wall", pix, .{}, 16384);
    const entry = t.pictures.get("wall") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual([2]u32{ w, h }, [2]u32{ entry.width, entry.height });
    try std.testing.expectEqual([2]u32{ w, h }, [2]u32{ entry.side, entry.tex_h });
    try std.testing.expectEqual(tex.surface_class, t.slots[entry.texture].class);

    try t.storeFullRes("osr", pix, .{ .streaming = true, .double_buffered = true }, 16384);
    const s0 = t.pictures.get("osr") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 0), s0.layer);
    try std.testing.expect(t.uploads.items[t.uploads.items.len - 1].immediate);
    try t.storeFullRes("osr", pix, .{ .streaming = true, .double_buffered = true }, 16384);
    const s1 = t.pictures.get("osr") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(s0.texture, s1.texture);
    try std.testing.expectEqual(@as(u16, 1), s1.layer);
    t.drop("osr");
    try std.testing.expectEqual(empty, t.slots[s0.texture].class);
}

test "glass group records effect out of line and preserves 64-byte instance stride" {
    try std.testing.expectEqual(@as(usize, 64), @sizeOf(model.Instance));
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var s = Scene.init(std.testing.allocator, &t, 0);
    defer s.deinit();
    const gl: zui.Glass = .{ .blur = 10, .bezel = 36, .radii = @splat(16) };
    s.begin();
    s.push(1, .{ .clip = .{ .rect = .{ .w = 200, .h = 100 }, .radius = 16 }, .glass = &gl });
    s.pop();
    s.end();
    try std.testing.expectEqual(@as(usize, 1), s.now.effects.items.len);
    try std.testing.expect(s.now.nodes.items[0].hasBackdrop());
}

test "a layer box is cut by every clip and takes the radius of the clip that bounds it" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .blur = 8 });
    s.item(1, model.square(0, 1));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .radius = 8 } });
    const groups = [_]zui.Group{
        .{ .blur = 24, .clip = .{ .rect = .{ .y = 20, .w = 100, .h = 20 } } },
        .{ .blur = 24 },
        .{ .blur = 24, .clip = .{ .rect = .{ .x = 20, .y = 20, .w = 20, .h = 20 }, .radius = 6 } },
        .{ .blur = 24, .clip = .{ .rect = .{ .w = 100, .h = 100 }, .radius = 12 } },
    };
    for (groups, 2..) |g, tag| {
        s.push(0, g);
        s.item(@intCast(tag), model.square(0, 1));
        s.pop();
    }
    s.pop();
    s.end();
    try std.testing.expect(!s.failed);
    try std.testing.expect(s.clipped(0) == null);
    const want = [_]zui.Clip{
        .{ .rect = .{ .x = 10, .y = 20, .w = 40, .h = 20 } },
        .{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .radius = 8 },
        .{ .rect = .{ .x = 20, .y = 20, .w = 20, .h = 20 }, .radius = 6 },
        .{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .radius = 8 },
    };
    for (want, 2..) |k, at| try std.testing.expectEqual(k, s.clipped(@intCast(at)).?);
    var out: std.ArrayList(model.Step) = .empty;
    defer out.deinit(std.testing.allocator);
    try s.steps(.{ .x = 60, .w = 40, .h = 100 }, null, &out);
    for (out.items) |step| try std.testing.expect(step != .layer or step.layer == 0);
}

test "compare clips offscreen diffs outside a clip and coalesces over eight damage rects" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_][2]f32{ .{ 100, 0.2 }, .{ 120, 0.8 } }) |pair| {
        s.begin();
        s.push(0, .{ .clip = .{ .rect = .{ .w = 50, .h = 50 } } });
        s.item(1, model.square(pair[0], pair[1]));
        s.pop();
        s.end();
        if (pair[1] < 0.5) s.damage.clearRetainingCapacity();
    }
    try std.testing.expectEqual(0, s.damage.items.len);
    s.begin();
    s.push(0, .{ .clip = .{ .rect = .{ .w = 50, .h = 50 } } });
    s.item(1, model.square(45, 1));
    s.pop();
    s.end();
    try std.testing.expectEqual(1, s.damage.items.len);
    try std.testing.expectEqual(zui.Rect{ .x = 45, .y = 0, .w = 5, .h = 10 }, s.damage.items[0]);
    s.damage.clearRetainingCapacity();
    for ([_]f32{ 0.2, 0.8 }) |red| {
        s.begin();
        for (0..12) |at| s.item(1, model.square(@as(f32, @floatFromInt(at)) * 20, red));
        s.end();
        if (red < 0.5) s.damage.clearRetainingCapacity();
    }
    try std.testing.expectEqualSlices(zui.Rect, &.{
        .{ .x = 0, .y = 0, .w = 90, .h = 10 },   .{ .x = 160, .y = 0, .w = 10, .h = 10 },
        .{ .x = 180, .y = 0, .w = 10, .h = 10 }, .{ .x = 200, .y = 0, .w = 10, .h = 10 },
        .{ .x = 220, .y = 0, .w = 10, .h = 10 }, .{ .x = 100, .y = 0, .w = 10, .h = 10 },
        .{ .x = 120, .y = 0, .w = 10, .h = 10 }, .{ .x = 140, .y = 0, .w = 10, .h = 10 },
    }, s.damage.items);
}

fn lay(s: *Scene, lefts: []const f32) void {
    s.damage.clearRetainingCapacity();
    s.begin();
    for (lefts) |x| s.item(0, model.square(x, 1));
    s.end();
}

fn expectLeft(s: *const Scene, lefts: []const f32) !void {
    try std.testing.expectEqual(lefts.len, s.damage.items.len);
    for (lefts) |x| {
        const want: zui.Rect = .{ .x = x, .y = 0, .w = 10, .h = 10 };
        const found = for (s.damage.items) |r| {
            if (std.meta.eql(r, want)) break true;
        } else false;
        try std.testing.expect(found);
    }
}

test "a new item count damages only the items that came, went or changed their order" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const Case = struct { old: []const f32, new: []const f32, want: []const f32 };
    const cases = [_]Case{
        .{
            .old = &.{ 0, 20, 100, 120, 300, 320 },
            .new = &.{ 0, 20, 140, 160, 180, 300, 320 },
            .want = &.{ 100, 120, 140, 160, 180 },
        },
        .{ .old = &.{ 0, 20 }, .new = &.{ 0, 20, 40 }, .want = &.{40} },
        .{ .old = &.{ 0, 20, 40 }, .new = &.{ 20, 40 }, .want = &.{0} },
        .{ .old = &.{}, .new = &.{ 0, 20 }, .want = &.{ 0, 20 } },
        .{ .old = &.{ 0, 20 }, .new = &.{}, .want = &.{ 0, 20 } },
        .{ .old = &.{ 0, 5 }, .new = &.{ 5, 0 }, .want = &.{0} },
        .{
            .old = &.{ 0, 0, 0, 0, 500, 900 },
            .new = &.{ 1, 1, 1, 1, 1, 500, 901 },
            .want = &.{ 0, 1, 900, 901 },
        },
        .{
            .old = &.{ 0, 20, 500, 40, 60, 80, 100 },
            .new = &.{ 0, 20, 40, 60, 80, 520, 100 },
            .want = &.{ 500, 520 },
        },
    };
    for (cases) |case| {
        lay(s, case.old);
        lay(s, case.new);
        try expectLeft(s, case.want);
        lay(s, case.new);
        try expectLeft(s, &.{});
    }
}

test "equal items after a long changed run are not damaged" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_]usize{ 40, 3, 40 }, [_]f32{ 0.2, 0.6, 0.2 }) |count, red| {
        s.damage.clearRetainingCapacity();
        s.begin();
        s.item(0, model.square(0, 1));
        for (0..count) |at| s.item(0, model.square(@floatFromInt(100 + at * 2), red));
        for (0..4) |at| s.item(0, model.square(@floatFromInt(400 + at * 20), 1));
        for (count..43) |at| s.item(0, model.square(@floatFromInt(100 + at * 2), red + 0.1));
        for (0..2) |at| s.item(0, model.square(@floatFromInt(600 + at * 20), 1));
        s.end();
        if (count == 40 and s.before.items.items.len == 0) continue;
        try std.testing.expect(s.damage.items.len > 0);
        for (s.damage.items) |r| try std.testing.expect(r.x >= 100 and r.x + r.w <= 200);
    }
}

test "equal last items under a different clip are damaged" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_]f32{ 40, 30 }) |wide| {
        s.damage.clearRetainingCapacity();
        s.begin();
        s.item(0, model.square(0, 1));
        s.push(0, .{ .clip = .{ .rect = .{ .x = 20, .w = wide, .h = 20 } } });
        for ([_]f32{ 25, 45 }) |x| s.item(0, model.square(x, 1));
        s.pop();
        s.end();
    }
    const want = [_]zui.Rect{
        .{ .x = 25, .w = 10, .h = 10 },
        .{ .x = 45, .w = 10, .h = 10 },
    };
    try std.testing.expectEqualSlices(zui.Rect, &want, s.damage.items);
}

test "a glass group that changes its place between equal items damages its box" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const pane: zui.Rect = .{ .w = 40, .h = 40 };
    for ([_]usize{ 1, 0 }) |place| {
        s.damage.clearRetainingCapacity();
        s.begin();
        for ([_]f32{ 0, 5 }, 0..) |x, at| {
            if (at == place) {
                s.push(0, .{ .clip = .{ .rect = pane }, .backdrop_blur = 8 });
                s.pop();
            }
            s.item(0, model.square(x, 1));
        }
        s.end();
    }
    try std.testing.expectEqualSlices(zui.Rect, &.{pane}, s.damage.items);
}

test "a change in a blurred group damages its reach and gives the layer new content" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    var contents: [2]u64 = undefined;
    for (&contents, [_]f32{ 0.2, 0.8 }) |*content, red| {
        const stops = [_]zui.Stop{
            .{ .color = .{ red, 0, 0, 1 }, .position = 0 },
            .{ .color = .{ 0, 0, 0, 1 }, .position = 1 },
        };
        const fill: zui.Fill = .{
            .gradient = .{ .linear = .{ .angle_degrees = 0, .stops = &stops } },
        };
        const rect: zui.Rect = .{ .x = 40, .w = 10, .h = 10 };
        s.damage.clearRetainingCapacity();
        s.begin();
        s.push(0, .{ .clip = .{ .rect = .{ .w = 100, .h = 100 } }, .blur = 8 });
        s.item(0, .{ .box = .{ .rect = rect, .fill = fill } });
        s.pop();
        s.end();
        content.* = s.now.nodes.items[0].content;
    }
    try std.testing.expect(contents[0] != contents[1]);
    const want: zui.Rect = .{ .x = 22, .w = 46, .h = 28 };
    try std.testing.expectEqualSlices(zui.Rect, &.{want}, s.damage.items);
}

pub fn stage(c: *Canvas, target: *targets.Target, t: *Textures, scale: f32) void {
    target.* = .{ .device = undefined, .width = 400, .height = 100, .whole = false };
    c.target = target;
    c.size = .{ .width = 400, .height = 100, .scale = scale };
    for (&c.scenes, 0..) |*s, at| {
        s.* = Scene.init(std.testing.allocator, t, @intCast(at));
        s.home = c;
    }
}

pub fn expectHeld(target: *const targets.Target, boxes: []const [4]u32) !void {
    try std.testing.expect(!target.whole);
    try std.testing.expectEqual(boxes.len, target.damaged);
    for (boxes, target.damage[0..boxes.len]) |want, got| {
        const corner = [2]u32{ @intCast(got.offset.x), @intCast(got.offset.y) };
        const seen = [4]u32{ corner[0], corner[1], got.extent.width, got.extent.height };
        try std.testing.expectEqual(want, seen);
    }
}

test "a change below glass damages each glass above it and the caller damage holds its items" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var target: targets.Target = undefined;
    var c: Canvas = undefined;
    stage(&c, &target, &t, 1);
    defer for (&c.scenes) |*s| s.deinit();
    const s = c.scene(0);
    for ([_][3]f32{ .{ 36, 90, 300 }, .{ 300, 90, 36 } }) |panes| {
        target.damaged = 0;
        for ([_]usize{ 1, 2 }) |count| {
            s.damage.clearRetainingCapacity();
            s.begin();
            for (0..count) |at| s.item(0, model.square(20, @floatFromInt(count + at - 1)));
            for (panes) |x| {
                const pane: zui.Rect = .{ .x = x, .w = 40, .h = 50 };
                s.push(0, .{ .clip = .{ .rect = pane }, .backdrop_blur = 8 });
                s.pop();
            }
            s.end();
        }
        try expectLeft(s, &.{20});
        c.damageAll();
        try expectHeld(&target, &.{.{ 20, 0, 118, 58 }});
    }
    lay(s, &.{ 0, 380 });
    s.damage.clearRetainingCapacity();
    target.damaged = 0;
    c.damage(.{ .x = 50, .y = -5, .w = 300, .h = 50 });
    try expectHeld(&target, &.{.{ 50, 0, 300, 45 }});
    s.begin();
    s.item(0, model.square(0, 0));
    for (0..20) |at| s.item(0, model.square(@floatFromInt(60 + at * 14), 1));
    s.item(0, model.square(380, 0));
    s.end();
    try expectLeft(s, &.{ 0, 380 });
    c.damageAll();
    try std.testing.expectEqual(3, target.damaged);
}

test "a caller rectangle keeps the scale of its call and adds no marks for the items in it" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var target: targets.Target = undefined;
    var c: Canvas = undefined;
    stage(&c, &target, &t, 2);
    defer for (&c.scenes) |*s| s.deinit();
    c.damage(.{ .x = 10, .y = 10, .w = 20, .h = 20 });
    try expectHeld(&target, &.{.{ 20, 20, 40, 40 }});
    c.resize(.{ .width = 400, .height = 100, .scale = 1 });
    c.damageAll();
    try expectHeld(&target, &.{.{ 20, 20, 40, 40 }});
    target.damaged = 0;
    c.damage(.{ .x = 50, .y = -5, .w = 300, .h = 50 });
    const s = c.scene(0);
    s.begin();
    for (0..20) |at| s.item(0, model.square(@floatFromInt(60 + at * 14), 1));
    s.item(0, model.square(380, 1));
    s.end();
    try expectLeft(s, &.{380});
    c.damageAll();
    try expectHeld(&target, &.{ .{ 50, 0, 300, 45 }, .{ 380, 0, 10, 10 } });
}

test "damage cuts an overlap that a join would waste and joins the nearest pair at the limit" {
    var target: targets.Target = .{ .device = undefined, .width = 800, .height = 100 };
    target.whole = false;
    const page = [4]i32{ 50, 0, 350, 100 };
    const row = [4]i32{ 10, 20, 52, 40 };
    for ([_][4]i32{ page, row }) |box| target.addDamage(box);
    try expectHeld(&target, &.{ .{ 50, 0, 300, 100 }, .{ 10, 20, 40, 20 } });
    try std.testing.expect(target.holds(row) and !target.holds(.{ 9, 20, 52, 40 }));
    target.damaged = 0;
    for ([_][4]i32{ row, page }) |box| target.addDamage(box);
    try expectHeld(&target, &.{ .{ 10, 20, 40, 20 }, .{ 50, 0, 300, 100 } });
    target.damaged = 0;
    for ([_][4]i32{ .{ 0, 0, 100, 22 }, .{ 0, 20, 100, 42 } }) |box| target.addDamage(box);
    try expectHeld(&target, &.{.{ 0, 0, 100, 42 }});
    for ([_]bool{ false, true }) |reversed| {
        target.damaged = 0;
        for (0..33) |step| {
            const at = if (reversed) 32 - step else step;
            const x: i32 = if (at == 32) 626 else @intCast(at * 20);
            target.addDamage(.{ x, 0, x + 4, 4 });
        }
        try std.testing.expect(!target.whole);
        try std.testing.expectEqual(32, target.damaged);
        var sum: u32 = 0;
        for (target.damage) |r| sum += r.extent.width * r.extent.height;
        try std.testing.expectEqual(31 * 16 + 40, sum);
    }
}

pub const Probe = struct {
    o: model.Instance,
    m: [6]f32,
    scale: f32,

    pub fn local(p: Probe, x: i32, y: i32) [2]f32 {
        const m = p.m;
        const right = (@as(f32, @floatFromInt(x)) + 0.5) / p.scale - m[4];
        const down = (@as(f32, @floatFromInt(y)) + 0.5) / p.scale - m[5];
        const det = m[0] * m[3] - m[1] * m[2];
        return .{
            (m[3] * right - m[2] * down) / det - p.o.rect[0],
            (m[0] * down - m[1] * right) / det - p.o.rect[1],
        };
    }

    pub fn distance(p: Probe, at: [2]f32) f32 {
        const half = [2]f32{ p.o.rect[2] / 2, p.o.rect[3] / 2 };
        const low = at[1] <= half[1];
        const corner: usize = if (at[0] > half[0]) (if (low) 1 else 2) else (if (low) 0 else 3);
        const r = @min(@as(f32, p.o.radii[corner]), @min(half[0], half[1]));
        const x = @abs(at[0] - half[0]) - half[0] + r;
        const y = @abs(at[1] - half[1]) - half[1] + r;
        return @min(@max(x, y), 0) + std.math.hypot(@max(x, 0), @max(y, 0)) - r;
    }

    pub fn alpha(p: Probe, x: i32, y: i32) f32 {
        const at = p.local(x, y);
        const near = [2][2]f32{ p.local(x ^ 1, y), p.local(x, y ^ 1) };
        const d = p.distance(at);
        var inside = true;
        for (at, 0..) |v, axis| {
            const half = p.o.rect[axis + 2] / 2;
            const step = @abs(near[0][axis] - v) + @abs(near[1][axis] - v);
            const slack = if (p.o.kind == .mask) 0 else 0.49 * step;
            inside = inside and @abs(v - half) - half <= slack;
        }
        switch (p.o.kind) {
            .mask => return if (inside) 1 else 0,
            .shadow => {
                const v = d / (@max(@as(f32, p.o.soft) * 0.5, 0.0001) * 1.4142136);
                const t = 1 / (1 + 0.3275911 * @abs(v));
                const ends = [2]f32{ 1.061405429 * t - 1.453152027, 1.421413741 };
                const poly = (((ends[0] * t + ends[1]) * t - 0.284496736) * t + 0.254829592) * t;
                const tail = 0.5 * poly * @exp(-v * v);
                return if (v > 0) tail else 1 - tail;
            },
            .box, .picture => {
                const wide = @abs(p.distance(near[0]) - d) + @abs(p.distance(near[1]) - d);
                const cover = std.math.clamp(0.5 - d / @max(wide, 0.0001), 0, 1);
                return if (inside) cover else 0;
            },
        }
    }
};

test "the damage box of each item kind holds each pixel that its shader draws" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "a", 16);
    t.pictures.getPtr("a").?.ready = true;
    const white: zui.Color = @splat(1);
    const shade: zui.Shadow = .{ .color = white, .offset = .{ 1, 2 }, .blur = 6, .spread = 1 };
    const hard: zui.Shadow = .{ .color = white, .offset = .{ 0, 0 }, .blur = 0, .spread = 1 };
    const line = [_]zui.Command{ .{ .move = .{ 10, 10 } }, .{ .line = .{ 17.3, 15.1 } } };
    const worlds = [_][6]f32{
        .{ 1, 0, 0, 1, 0, 0 },
        .{ 0.5, 0, 0, 1.5, 3.3, 2.1 },
        .{ 0.8660254, 0.5, -0.5, 0.8660254, 20.4, 3.7 },
        .{ 0.70710678, 0.70710678, -0.70710678, 0.70710678, 30.2, 1.6 },
    };
    for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| for (worlds) |world| for (0..16) |part| {
        const shift = @as(f32, @floatFromInt(part)) * 0.0625;
        const rect: zui.Rect = .{ .x = 12 + shift, .y = 13 - shift * 0.7, .w = 10.3, .h = 7 };
        const thin: zui.Rect = .{ .x = rect.x, .y = rect.y, .w = 0, .h = rect.h };
        const quads = [_]zui.Quad{.{ .dest = rect, .source = .{ .w = 10, .h = 7 } }};
        const items = [_]zui.Item{
            .{ .box = .{ .rect = rect, .fill = .{ .color = white } } },
            .{ .box = .{
                .rect = rect,
                .radii = .{ 3, 0, 2, 8 },
                .fill = .{ .color = white },
                .edge = .{ .color = white, .width = 1 },
            } },
            .{ .box = .{ .rect = thin, .fill = .{ .color = white } } },
            .{ .picture = .{ .key = "a", .rect = rect, .radii = @splat(2) } },
            .{ .shadow = .{ .rect = rect, .radii = @splat(4), .shadow = shade } },
            .{ .shadow = .{ .rect = rect, .shadow = hard } },
            .{ .glyphs = .{ .page = 0, .quads = &quads, .color = white } },
            .{ .path = .{ .commands = &line, .stroke = .{ .width = 1.5, .color = white } } },
        };
        var target: targets.Target = undefined;
        var c: Canvas = undefined;
        stage(&c, &target, &t, scale);
        defer for (&c.scenes) |*s| s.deinit();
        const s = c.scene(0);
        s.scale = scale;
        s.begin();
        s.push(0, .{ .transform = world });
        for (items) |item| s.item(0, item);
        s.pop();
        s.end();
        try std.testing.expect(!s.failed);
        try std.testing.expectEqual(items.len, s.now.items.items.len);
        for (s.now.items.items, 0..) |e, at| {
            const box = c.deviceBox(e.bounds);
            const o = s.now.instances.items[e.first];
            const probe: Probe = .{ .o = o, .m = world, .scale = scale };
            var lit: usize = 0;
            var y = box[1] - 4;
            while (y < box[3] + 4) : (y += 1) {
                var x = box[0] - 4;
                while (x < box[2] + 4) : (x += 1) {
                    if (probe.alpha(x, y) * 255 < 0.5) continue;
                    lit += 1;
                    const held = x >= box[0] and x < box[2] and y >= box[1] and y < box[3];
                    try std.testing.expect(held);
                }
            }
            try std.testing.expect(lit > 0 or at == 2);
        }
    };
}

test "a changed route row at scale 2 damages its own device pixels only" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var target: targets.Target = undefined;
    var c: Canvas = undefined;
    stage(&c, &target, &t, 2);
    target.width = 800;
    target.height = 1200;
    defer for (&c.scenes) |*s| s.deinit();
    const s = c.scene(0);
    s.scale = 2;
    const row: zui.Rect = .{ .x = 12, .y = 328, .w = 208, .h = 34 };
    for ([_]f32{ 0.2, 0.8 }) |red| {
        s.damage.clearRetainingCapacity();
        s.begin();
        const fill: zui.Fill = .{ .color = .{ red, 0, 0, 1 } };
        s.item(0, .{ .box = .{ .rect = row, .radii = @splat(8), .fill = fill } });
        s.end();
    }
    c.damageAll();
    try expectHeld(&target, &.{.{ 24, 656, 416, 68 }});
}

pub const Commands = struct {
    pub var log: [64]u8 = undefined;
    pub var count: usize = 0;
    var blit: vk.VkImageBlit = undefined;
    var scissor: vk.VkRect2D = undefined;
    var firsts: [64]u32 = undefined;
    var first: u32 = 0;

    fn note(letter: u8) void {
        log[count] = letter;
        count += 1;
    }
    fn begin(_: vk.VkCommandBuffer, _: [*c]const vk.VkRenderingInfo) callconv(.c) void {
        note('b');
    }
    fn finish(_: vk.VkCommandBuffer) callconv(.c) void {
        note('e');
    }
    fn draw(_: vk.VkCommandBuffer, _: u32, _: u32, vertex: u32, at: u32) callconv(.c) void {
        firsts[count] = if (vertex == 0 and at == 0) first else std.math.maxInt(u32);
        note('d');
    }
    fn copy(
        _: vk.VkCommandBuffer,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: u32,
        regions: [*c]const vk.VkImageBlit,
        _: vk.VkFilter,
    ) callconv(.c) void {
        blit = regions[0];
        note('c');
    }
    fn view(_: vk.VkCommandBuffer, _: u32, _: u32, _: [*c]const vk.VkViewport) callconv(.c) void {}
    fn cut(
        _: vk.VkCommandBuffer,
        _: u32,
        _: u32,
        areas: [*c]const vk.VkRect2D,
    ) callconv(.c) void {
        if (areas[0].extent.width < 400) scissor = areas[0];
    }
    fn pipeline(
        _: vk.VkCommandBuffer,
        _: vk.VkPipelineBindPoint,
        _: vk.VkPipeline,
    ) callconv(.c) void {}
    fn sets(
        _: vk.VkCommandBuffer,
        _: vk.VkPipelineBindPoint,
        _: vk.VkPipelineLayout,
        _: u32,
        _: u32,
        _: [*c]const vk.VkDescriptorSet,
        _: u32,
        _: [*c]const u32,
    ) callconv(.c) void {}
    fn push(
        _: vk.VkCommandBuffer,
        _: vk.VkPipelineLayout,
        _: vk.VkShaderStageFlags,
        offset: u32,
        _: u32,
        values: ?*const anyopaque,
    ) callconv(.c) void {
        if (offset != @offsetOf(pipes.Push, "instance_base")) return;
        first = @as(*const u32, @ptrCast(@alignCast(values))).*;
    }
    fn barrier(
        _: vk.VkCommandBuffer,
        _: vk.VkPipelineStageFlags,
        _: vk.VkPipelineStageFlags,
        _: vk.VkDependencyFlags,
        _: u32,
        _: [*c]const vk.VkMemoryBarrier,
        _: u32,
        _: [*c]const vk.VkBufferMemoryBarrier,
        _: u32,
        _: [*c]const vk.VkImageMemoryBarrier,
    ) callconv(.c) void {}
    fn unbuffer(
        _: vk.VkDevice,
        _: vk.VkBuffer,
        _: [*c]const vk.VkAllocationCallbacks,
    ) callconv(.c) void {}
    fn unmap(
        _: vk.VkDevice,
        _: vk.VkDeviceMemory,
        _: [*c]const vk.VkAllocationCallbacks,
    ) callconv(.c) void {}
};

const Pane = struct { rect: zui.Rect, value: zui.Glass };

pub const Bed = struct {
    device: gpu.Device,
    target: targets.Target,
    pipelines: pipes.Pipelines,
    atlas: Atlas,
    c: Canvas,

    fn open(b: *Bed, width: u32, height: u32, scale: f32) !void {
        b.device.handle = null;
        b.device.d.vkCmdBeginRendering = &Commands.begin;
        b.device.d.vkCmdEndRendering = &Commands.finish;
        b.device.d.vkCmdDraw = &Commands.draw;
        b.device.d.vkCmdBlitImage = &Commands.copy;
        b.device.d.vkCmdSetViewport = &Commands.view;
        b.device.d.vkCmdSetScissor = &Commands.cut;
        b.device.d.vkCmdBindPipeline = &Commands.pipeline;
        b.device.d.vkCmdBindDescriptorSets = &Commands.sets;
        b.device.d.vkCmdPushConstants = &Commands.push;
        b.device.d.vkCmdPipelineBarrier = &Commands.barrier;
        b.device.d.vkDestroyBuffer = &Commands.unbuffer;
        b.device.d.vkFreeMemory = &Commands.unmap;
        Commands.count = 0;
        const gpa = std.testing.allocator;
        b.pipelines = .{ .device = &b.device, .program_pipeline = @ptrFromInt(8) };
        b.atlas = .{ .gpa = gpa, .device = &b.device, .textures = try Textures.init(gpa) };
        const size: zui.Size = .{ .width = width, .height = height, .scale = scale };
        b.c = .{
            .gpa = gpa,
            .target = &b.target,
            .pipelines = &b.pipelines,
            .size = size,
            .atlas = &b.atlas,
            .owns = true,
        };
        stage(&b.c, &b.target, &b.atlas.textures, scale);
        b.c.size = size;
        b.target.device = &b.device;
        b.target.width = width;
        b.target.height = height;
        b.target.canvas = .{ .width = width, .height = height };
    }

    fn close(b: *Bed) void {
        for (&b.c.scenes) |*s| s.deinit();
        b.c.glass.wants.deinit(b.c.gpa);
        b.c.glass.frosts.deinit(b.c.gpa);
        b.c.steps.deinit(b.c.gpa);
        b.atlas.textures.deinit();
    }

    fn show(b: *Bed, panes: []const Pane) void {
        const s = b.c.scene(0);
        s.begin();
        for (panes) |*pane| {
            s.push(0, .{ .clip = .{ .rect = pane.rect }, .glass = &pane.value });
            s.pop();
        }
        s.end();
        s.damage.clearRetainingCapacity();
        b.target.whole = false;
        b.target.damaged = 0;
    }

    fn run(b: *Bed) ![]const u8 {
        const t = &b.target;
        t.recording = true;
        t.rendering = true;
        Commands.count = 0;
        b.c.glass.used = 0;
        b.c.glass.planned = false;
        const size: vk.VkExtent2D = .{ .width = t.width, .height = t.height };
        const view = [2]f32{ @floatFromInt(t.width), @floatFromInt(t.height) };
        var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
        try b.c.run(.{
            .buffer = null,
            .scene = 0,
            .view = view,
            .origin = .{ 0, 0 },
            .target = &t.canvas,
            .area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = size },
        }, b.c.scene(0), .{ .w = view[0], .h = view[1] }, null, &shown);
        t.recording = false;
        t.rendering = false;
        return Commands.log[0..Commands.count];
    }
};

test "each draw range pushes its first instance and draws from vertex 0 and instance 0" {
    var b: Bed = undefined;
    try b.open(400, 100, 1);
    defer b.close();
    const s = b.c.scene(0);
    s.begin();
    for ([3]f32{ 0, 1000, 10 }) |x| for (0..64) |_| s.item(0, model.square(x, 1));
    s.end();
    try std.testing.expectEqualStrings("dd", try b.run());
    const base = b.c.stores[0].base[0];
    try std.testing.expectEqual([2]u32{ base, base + 128 }, Commands.firsts[0..2].*);
}

test "a frame with more than 16 damage areas draws each area once with its own scissor" {
    var b: Bed = undefined;
    try b.open(800, 100, 1);
    defer b.close();
    b.c.stale = false;
    for (0..17) |at| {
        const x: i32 = @intCast(at * 40);
        b.target.addDamage(.{ x, 0, x + 20, 10 });
    }
    try std.testing.expectEqual(17, b.target.damaged);
    b.target.recording = true;
    Commands.count = 0;
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    try b.c.draw(.{ 0, 0, 0, 1 }, &shown);
    b.target.recording = false;
    try std.testing.expectEqual(34, Commands.count);
    for (0..17) |at| try std.testing.expectEqualStrings("be", Commands.log[at * 2 ..][0..2]);
    try std.testing.expectEqual(b.target.damage[16], Commands.scissor);
}

test "a scene without effects makes no glass store, buffer, pipeline or pass" {
    var b: Bed = undefined;
    try b.open(400, 100, 1);
    defer b.close();
    const s = b.c.scene(0);
    s.begin();
    s.item(0, model.square(20, 1));
    s.end();
    const before = b.c.memory();
    try std.testing.expectEqualStrings("d", try b.run());
    b.c.pictureTrim(1 << 30);
    const after = b.c.memory();
    try std.testing.expectEqual(before.layers, after.layers);
    try std.testing.expectEqual(before.records, after.records);
    try std.testing.expect(!b.c.glass.planned);
    try std.testing.expect(b.c.glass.buffer.handle == null);
    try std.testing.expect(b.c.backdrop.image.handle == null);
    try std.testing.expectEqual(0, b.c.glass.wants.capacity + b.c.glass.frosts.capacity);
    try std.testing.expect(b.pipelines.filter_pipeline == null);
    for (b.pipelines.glass_pipelines) |made| try std.testing.expect(made == null);
}

test "a tall and a wide frost pane get stores of their own size" {
    var b: Bed = undefined;
    try b.open(3840, 2160, 2);
    defer b.close();
    const frost: zui.Glass = .{ .source = .frost, .edge = .clamp, .blur = 5 };
    b.show(&.{
        .{ .rect = .{ .w = 232, .h = 1060 }, .value = frost },
        .{ .rect = .{ .x = 244, .y = 984, .w = 1616, .h = 76 }, .value = frost },
    });
    try glass.planStores(&b.c);
    const wants = b.c.glass.wants.items;
    try std.testing.expectEqual(2, wants.len);
    try std.testing.expectEqual([2]u32{ 116, 530 }, wants[0].room.size);
    try std.testing.expectEqual([2]u32{ 808, 38 }, wants[1].room.size);
    for (wants, 0..) |w, at| {
        try std.testing.expect(!w.flat);
        try std.testing.expectEqual(at, w.slot);
    }
    const own = 464 * 2120 + 3232 * 152;
    try std.testing.expect(wants[0].room.texels + wants[1].room.texels < own);
}

test "above the store limit the largest pane is flat and the others keep their stores" {
    var b: Bed = undefined;
    try b.open(3840, 2160, 2);
    defer b.close();
    const frost: zui.Glass = .{ .source = .frost, .edge = .clamp, .blur = 5 };
    b.show(&.{
        .{ .rect = .{ .w = 1920, .h = 1080 }, .value = frost },
        .{ .rect = .{ .x = 244, .y = 984, .w = 1616, .h = 76 }, .value = frost },
        .{ .rect = .{ .x = 300, .y = 300, .w = 100, .h = 40 }, .value = .{ .source = .sharp } },
    });
    try glass.planStores(&b.c);
    const wants = b.c.glass.wants.items;
    for (wants, [_]bool{ true, false, false }) |w, flat| {
        try std.testing.expectEqual(flat, w.flat);
    }
    try std.testing.expectEqual(1, b.c.glass.frosts.items.len);
    const lens = glass.texelsOf(glass.lens_limit, glass.lens_levels);
    try std.testing.expect((wants[1].room.texels + lens) * 4 <= glass.store_limit);
    b.c.glass.grain = 16;
    try glass.planStores(&b.c);
    try std.testing.expect(b.c.glass.wants.items[1].flat);
    try std.testing.expectEqual(0, b.c.glass.frosts.items.len);
}

test "a clamped pane takes no damage from beside it and a sheet only the changed part" {
    var b: Bed = undefined;
    try b.open(400, 100, 1);
    defer b.close();
    const beside: zui.Rect = .{ .x = 90, .y = 30, .w = 8, .h = 8 };
    const inside: zui.Rect = .{ .x = 120, .y = 30, .w = 10, .h = 10 };
    const Case = struct { zui.Glass, [4]u32, [4]u32 };
    const cases = [_]Case{
        .{ .{ .source = .frost, .edge = .clamp }, .{ 90, 30, 8, 8 }, .{ 100, 20, 100, 40 } },
        .{ .{ .source = .sharp }, .{ 84, 4, 132, 72 }, .{ 84, 4, 132, 72 } },
        .{ .{ .source = .none }, .{ 90, 30, 8, 8 }, .{ 120, 30, 10, 10 } },
    };
    const pane: zui.Rect = .{ .x = 100, .y = 20, .w = 100, .h = 40 };
    for (cases) |case| {
        for ([2]zui.Rect{ beside, inside }, [2][4]u32{ case[1], case[2] }) |r, want| {
            b.show(&.{.{ .rect = pane, .value = case[0] }});
            b.c.damage(r);
            b.c.damageAll();
            try expectHeld(&b.target, &.{want});
        }
    }
}

test "a rest frees the stores that no node uses and without glass the buffer too" {
    var b: Bed = undefined;
    try b.open(400, 100, 1);
    defer b.close();
    const c = &b.c;
    const frost: zui.Glass = .{ .source = .frost, .edge = .clamp };
    b.show(&.{.{ .rect = .{ .x = 100, .y = 20, .w = 100, .h = 40 }, .value = frost }});
    for ([_][3]u32{ .{ 304, 16, 300 }, .{ 32, 16, 100 } }) |store| {
        try c.glass.frosts.append(c.gpa, .{ .image = .{
            .handle = @ptrFromInt(8),
            .width = store[0],
            .height = store[1],
            .footprint = store[2],
        } });
    }
    c.glass.lens.image = .{ .handle = @ptrFromInt(8), .footprint = 50 };
    c.glass.buffer = .{ .handle = @ptrFromInt(8), .memory = @ptrFromInt(8) };
    try std.testing.expectEqual(450, c.memory().layers);
    c.pictureTrim(1 << 30);
    try std.testing.expectEqual(100, c.memory().layers);
    try std.testing.expect(c.glass.buffer.handle != null and c.glass.lens.image.handle == null);
    b.show(&.{});
    c.pictureTrim(1 << 30);
    try std.testing.expectEqual(0, c.memory().layers);
    try std.testing.expect(c.glass.buffer.handle == null);
}

pub const Refit = struct {
    pub var made: u32 = 0;
    var copied: u32 = 0;
    pub var freed: u32 = 0;
    var bytes: u64 = 0;
    pub var grants: usize = 0;

    fn image(
        _: vk.VkDevice,
        info: [*c]const vk.VkImageCreateInfo,
        _: [*c]const vk.VkAllocationCallbacks,
        out: [*c]vk.VkImage,
    ) callconv(.c) vk.VkResult {
        bytes = @as(u64, info.*.extent.width) * info.*.extent.height * 4;
        made += 1;
        out.* = @ptrFromInt(8);
        return vk.VK_SUCCESS;
    }
    fn needs(
        _: vk.VkDevice,
        _: vk.VkImage,
        out: [*c]vk.VkMemoryRequirements,
    ) callconv(.c) void {
        out.* = .{ .size = bytes, .alignment = 4, .memoryTypeBits = 1 };
    }
    fn memory(
        _: vk.VkDevice,
        _: [*c]const vk.VkMemoryAllocateInfo,
        _: [*c]const vk.VkAllocationCallbacks,
        out: [*c]vk.VkDeviceMemory,
    ) callconv(.c) vk.VkResult {
        grants += 1;
        out.* = @ptrFromInt(8 * grants);
        return vk.VK_SUCCESS;
    }
    fn bind(
        _: vk.VkDevice,
        _: vk.VkImage,
        _: vk.VkDeviceMemory,
        _: vk.VkDeviceSize,
    ) callconv(.c) vk.VkResult {
        return vk.VK_SUCCESS;
    }
    fn view(
        _: vk.VkDevice,
        _: [*c]const vk.VkImageViewCreateInfo,
        _: [*c]const vk.VkAllocationCallbacks,
        out: [*c]vk.VkImageView,
    ) callconv(.c) vk.VkResult {
        out.* = @ptrFromInt(8);
        return vk.VK_SUCCESS;
    }
    fn set(
        _: vk.VkDevice,
        _: [*c]const vk.VkDescriptorSetAllocateInfo,
        out: [*c]vk.VkDescriptorSet,
    ) callconv(.c) vk.VkResult {
        out.* = @ptrFromInt(8);
        return vk.VK_SUCCESS;
    }
    fn update(
        _: vk.VkDevice,
        _: u32,
        _: [*c]const vk.VkWriteDescriptorSet,
        _: u32,
        _: [*c]const vk.VkCopyDescriptorSet,
    ) callconv(.c) void {}
    fn unset(
        _: vk.VkDevice,
        _: vk.VkDescriptorPool,
        _: u32,
        _: [*c]const vk.VkDescriptorSet,
    ) callconv(.c) vk.VkResult {
        return vk.VK_SUCCESS;
    }
    fn unview(
        _: vk.VkDevice,
        _: vk.VkImageView,
        _: [*c]const vk.VkAllocationCallbacks,
    ) callconv(.c) void {}
    fn unimage(
        _: vk.VkDevice,
        _: vk.VkImage,
        _: [*c]const vk.VkAllocationCallbacks,
    ) callconv(.c) void {
        freed += 1;
    }
    fn pool(
        _: vk.VkDevice,
        _: vk.VkCommandPool,
        _: vk.VkCommandPoolResetFlags,
    ) callconv(.c) vk.VkResult {
        return vk.VK_SUCCESS;
    }
    fn begin(
        _: vk.VkCommandBuffer,
        _: [*c]const vk.VkCommandBufferBeginInfo,
    ) callconv(.c) vk.VkResult {
        return vk.VK_SUCCESS;
    }
    fn queries(_: vk.VkCommandBuffer, _: vk.VkQueryPool, _: u32, _: u32) callconv(.c) void {}
    fn copy(
        _: vk.VkCommandBuffer,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: u32,
        _: [*c]const vk.VkImageCopy,
    ) callconv(.c) void {
        copied += 1;
    }

    fn open(b: *Bed, width: u32, height: u32) !void {
        try b.open(width, height, 1);
        const d = &b.device.d;
        d.vkCreateImage = &image;
        d.vkGetImageMemoryRequirements = &needs;
        d.vkAllocateMemory = &memory;
        d.vkBindImageMemory = &bind;
        d.vkCreateImageView = &view;
        d.vkAllocateDescriptorSets = &set;
        d.vkUpdateDescriptorSets = &update;
        d.vkFreeDescriptorSets = &unset;
        d.vkDestroyImageView = &unview;
        d.vkDestroyImage = &unimage;
        d.vkResetCommandPool = &pool;
        d.vkBeginCommandBuffer = &begin;
        d.vkCmdResetQueryPool = &queries;
        d.vkCmdWriteTimestamp = &stamped;
        d.vkCmdCopyImage = &copy;
        d.vkEndCommandBuffer = &ended;
        d.vkQueueSubmit = &submitted;
        d.vkWaitForFences = &waiting;
        b.device.queue = null;
        b.device.max_image_dim = 4096;
        b.device.pipelines = &b.pipelines;
        b.pipelines.filter_pipeline = @ptrFromInt(8);
        b.device.memory.memoryTypeCount = 1;
        b.device.memory.memoryTypes[0] = .{
            .propertyFlags = vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
            .heapIndex = 0,
        };
        made = 0;
        copied = 0;
        freed = 0;
        grants = 0;
        submits = 0;
    }

    fn close(b: *Bed) void {
        for (&b.target.slots) |*slot| slot.retired.deinit(std.heap.c_allocator);
        for (b.target.blocks.items) |*block| block.parts.deinit(std.heap.c_allocator);
        b.target.blocks.deinit(std.heap.c_allocator);
        b.c.layers.deinit(b.c.gpa);
        for (b.c.sheets.items) |sheet| b.c.gpa.destroy(sheet);
        b.c.sheets.deinit(b.c.gpa);
        b.close();
    }

    fn lay(b: *Bed, rects: []const zui.Rect, blurs: []const f32, sizes: []const [2]u32) !void {
        const c = &b.c;
        const s = c.scene(0);
        const fade: [4]f32 = @splat(0);
        s.begin();
        for (rects, blurs) |rect, blur| {
            s.push(0, .{ .clip = .{ .rect = rect }, .fade = fade, .blur = blur });
            s.pop();
        }
        s.end();
        b.target.whole = false;
        b.target.damaged = 0;
        for (rects, blurs, sizes, 0..) |r, blur, size, at| {
            const held: Image = .{
                .handle = @ptrFromInt(8),
                .memory = @ptrFromInt(8),
                .view = @ptrFromInt(8),
                .width = size[0],
                .height = size[1],
                .footprint = @as(u64, size[0]) * size[1] * 4,
                .layout = targets.read_layout,
            };
            const box = [4]f32{ r.x, r.y, r.w, r.h };
            try c.layers.append(c.gpa, .{
                .image = held,
                .soft = if (blur > 0) held else .{},
                .key = s.layerKey(@intCast(at), box),
                .box = box,
            });
        }
    }

    fn expectSize(b: *const Bed, at: usize, size: [2]u32) !void {
        const layer = b.c.layers.items[at];
        try std.testing.expectEqual(size, [2]u32{ layer.image.width, layer.image.height });
    }
};

test "a rest makes a layer above 2 times its need again one time and presents nothing" {
    var b: Bed = undefined;
    try Refit.open(&b, 400, 100);
    defer Refit.close(&b);
    const c = &b.c;
    try Refit.lay(&b, &.{
        .{ .x = 100, .y = 20, .w = 100, .h = 40 },
        .{ .x = 220, .y = 20, .w = 100, .h = 40 },
        .{ .w = 90, .h = 40 },
    }, &.{ 0, 8, 0 }, &.{ .{ 300, 80 }, .{ 200, 80 }, .{ 120, 60 } });
    b.target.whole = true;
    try std.testing.expect(!c.rest());
    try std.testing.expectEqual(0, Refit.made);
    b.target.whole = false;
    try std.testing.expect(c.rest());
    for ([_][2]u32{ .{ 112, 45 }, .{ 56, 22 }, .{ 120, 60 } }, 0..) |size, at| {
        try Refit.expectSize(&b, at, size);
    }
    try std.testing.expectEqual(20160 + 2 * 4928 + 28800, c.memory().layers);
    const top = c.largest();
    try std.testing.expectEqual([3]u64{ 28800, 20160, 9856 }, [3]u64{
        top[0].held(), top[1].held(), top[2].held(),
    });
    try std.testing.expectEqual(0, top[3].held());
    try std.testing.expectEqual([4]u32{ 3, 3, 0, 1 }, [4]u32{
        Refit.made, Refit.copied, Refit.freed, submits,
    });
    try std.testing.expectEqual(0, Commands.count);
    try std.testing.expect(!b.target.changed());
    waited = null;
    try std.testing.expect(c.rest());
    try std.testing.expectEqual(0, waited.?);
    for (&b.target.slots) |*slot| slot.pending = false;
    try std.testing.expect(!c.rest());
    try std.testing.expectEqual([4]u32{ 3, 3, 3, 1 }, [4]u32{
        Refit.made, Refit.copied, Refit.freed, submits,
    });
}

test "a rest makes at most 2 MiB of layers in one call after the first layer" {
    var b: Bed = undefined;
    try Refit.open(&b, 3840, 2160);
    defer Refit.close(&b);
    const rects = [2]zui.Rect{ .{ .w = 800, .h = 800 }, .{ .x = 1000, .w = 800, .h = 800 } };
    try Refit.lay(&b, &rects, &.{ 0, 0 }, &.{ .{ 3000, 1000 }, .{ 3000, 1000 } });
    for ([_]bool{ true, true, false }, [_]u32{ 1, 2, 2 }) |again, made| {
        try std.testing.expectEqual(again, b.c.rest());
        try std.testing.expectEqual(made, Refit.made);
        for (&b.target.slots) |*slot| slot.pending = false;
    }
    try std.testing.expectEqual(2, Refit.freed);
    for (0..2) |at| try Refit.expectSize(&b, at, .{ 900, 900 });
}

test "new layer images share one block and a free part is used before a new block" {
    var b: Bed = undefined;
    try Refit.open(&b, 400, 100);
    defer Refit.close(&b);
    const t = &b.target;
    const small: targets.Shape = .{ .width = 40, .height = 20 };
    var first: [4]Image = undefined;
    const limit = targets.part_limit;
    try t.stock(&.{ small, small, small, small }, 0, limit, &first);
    try std.testing.expectEqual(1, Refit.grants);
    for (first, [_]u64{ 0, 3200, 6400, 9600 }) |image, at| {
        try std.testing.expectEqual(at, image.part.?);
    }
    t.destroy(.{ .image = first[1] });
    try std.testing.expectEqual(3200, t.blocks.items[0].spare());
    var next: [1]Image = undefined;
    try t.stock(&.{small}, 0, limit, &next);
    try std.testing.expectEqual(1, Refit.grants);
    try std.testing.expectEqual(3200, next[0].part.?);
    for ([_]Image{ first[0], next[0], first[2], first[3] }) |image| t.destroy(.{ .image = image });
    try std.testing.expectEqual(0, t.blocks.items.len);
    try t.stock(&.{.{ .width = 512, .height = 256 }}, 0, limit, &next);
    try std.testing.expectEqual(2, Refit.grants);
    try std.testing.expect(next[0].part == null and t.blocks.items.len == 0);
    t.destroy(.{ .image = next[0] });
}

pub const Loads = struct {
    var staging: []u8 = &.{};
    var copies: u32 = 0;
    var taken: [1]exporting.Buffer = .{.{ .held = true }};

    fn fill(
        _: vk.VkCommandBuffer,
        _: vk.VkBuffer,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: u32,
        _: [*c]const vk.VkBufferImageCopy,
    ) callconv(.c) void {
        copies += 1;
    }
    fn halve(
        _: vk.VkCommandBuffer,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: vk.VkImage,
        _: vk.VkImageLayout,
        _: u32,
        _: [*c]const vk.VkImageBlit,
        _: vk.VkFilter,
    ) callconv(.c) void {}
    fn records(
        _: vk.VkCommandBuffer,
        _: vk.VkBuffer,
        _: vk.VkBuffer,
        _: u32,
        _: [*c]const vk.VkBufferCopy,
    ) callconv(.c) void {}

    pub fn open(b: *Bed) !void {
        try Refit.open(b, 400, 100);
        errdefer Refit.close(b);
        staging = try std.testing.allocator.alloc(u8, 4 << 20);
        b.device.d.vkCmdCopyBufferToImage = &fill;
        b.device.d.vkCmdBlitImage = &halve;
        b.device.d.vkCmdCopyBuffer = &records;
        b.target.exports = &taken;
        for (&b.target.slots) |*slot| {
            slot.staging = .{ .size = staging.len, .bytes = staging.ptr };
        }
        for (&b.c.stores) |*store| {
            store.buffer.handle = @ptrFromInt(8);
            store.cap = @splat(64);
        }
        b.atlas.textures.limits = .{ 3 << 23, 1 << 24 };
    }

    pub fn close(b: *Bed) void {
        for (&b.c.transforms, &b.c.motions) |*transforms, *motions| {
            transforms.deinit(b.c.gpa);
            motions.deinit(b.c.gpa);
        }
        b.atlas.parked.deinit(b.atlas.gpa);
        std.testing.allocator.free(staging);
        Refit.close(b);
    }

    fn cover(key: []const u8) zui.Item {
        return .{ .picture = .{ .key = key, .rect = .{ .w = 10, .h = 10 } } };
    }

    fn build(b: *Bed, keys: []const []const u8) void {
        const s = b.c.scene(0);
        s.begin();
        for (keys) |key| s.item(0, cover(key));
        s.end();
    }

    fn frame(b: *Bed, damaged: bool, at_ms: u64) zui.Frame {
        for (&b.target.slots) |*slot| {
            slot.pending = false;
            slot.timed = false;
        }
        b.target.damaged = 0;
        b.c.scene(0).damage.clearRetainingCapacity();
        if (damaged) b.c.damage(.{ .w = 10, .h = 10 });
        copies = 0;
        return b.c.frame(at_ms * std.time.ns_per_ms, @splat(0));
    }

    fn ready(b: *const Bed, key: []const u8) ?bool {
        return if (b.atlas.textures.pictures.get(key)) |p| p.ready else null;
    }
};

test "covers of the present build upload first, a pinned one waits and the others go" {
    var b: Bed = undefined;
    try Loads.open(&b);
    defer Loads.close(&b);
    const t = &b.atlas.textures;
    const page = [_][]const u8{ "a", "b", "c" };
    const left = [_][]const u8{ "old", "older", "kept" };
    for (left) |key| try square(t, key, 512);
    Loads.build(&b, &left);
    t.keep("kept", 7);
    for (page) |key| try square(t, key, 512);
    Loads.build(&b, &page);
    for ([_]u32{ 2, 1, 0 }, [_]bool{ false, true, true }, 1..) |copies, last, at_ms| {
        try std.testing.expect(Loads.frame(&b, true, at_ms).more);
        try std.testing.expectEqual(copies, Loads.copies);
        try std.testing.expectEqual(4, t.pictures.count());
        for (page, [_]bool{ true, true, last }) |key, ready| {
            try std.testing.expectEqual(ready, Loads.ready(&b, key));
        }
        try std.testing.expectEqual(false, Loads.ready(&b, "kept"));
    }
    try std.testing.expect(!Loads.frame(&b, false, 4).more);
    try std.testing.expectEqual(1, Loads.copies);
    try std.testing.expectEqual(true, Loads.ready(&b, "kept"));
}

test "without picture limits each cover of the queue uploads in frames with damage" {
    var b: Bed = undefined;
    try Loads.open(&b);
    defer Loads.close(&b);
    const t = &b.atlas.textures;
    t.limits = null;
    const keys = [_][]const u8{ "old", "older", "kept", "a", "b", "c" };
    for (keys) |key| try square(t, key, 512);
    Loads.build(&b, keys[0..3]);
    Loads.build(&b, keys[3..]);
    for (1..4) |at_ms| {
        _ = Loads.frame(&b, true, at_ms);
        try std.testing.expectEqual(2, Loads.copies);
        for (keys[3..5]) |key| try std.testing.expectEqual(true, Loads.ready(&b, key));
    }
    for (keys) |key| try std.testing.expectEqual(true, Loads.ready(&b, key));
}

test "a cover that the present build asked for, or that is stored again, uploads under damage" {
    var b: Bed = undefined;
    try Loads.open(&b);
    defer Loads.close(&b);
    const t = &b.atlas.textures;
    const s = b.c.scene(0);
    for ([_][]const u8{ "a", "b", "c" }) |key| try square(t, key, 512);
    s.begin();
    for ([_][]const u8{ "a", "b" }) |key| {
        try std.testing.expect(b.c.pictureUse(key) != null);
    }
    try std.testing.expectEqual(null, b.c.pictureUse("c"));
    s.end();
    for ([_]bool{ false, true }, 1..) |ready, at_ms| {
        _ = Loads.frame(&b, true, at_ms);
        try std.testing.expectEqual(ready, Loads.ready(&b, "c"));
    }
    Loads.build(&b, &.{"c"});
    try square(t, "c", 512);
    try std.testing.expectEqual(false, Loads.ready(&b, "c"));
    _ = Loads.frame(&b, true, 3);
    try std.testing.expectEqual(true, Loads.ready(&b, "c"));
}

test "a picture whose record finds every slot busy gives no size and uploads on later frames" {
    var b: Bed = undefined;
    try Loads.open(&b);
    defer Loads.close(&b);
    const s = b.c.scene(0);
    try square(&b.atlas.textures, "a", 512);
    for (&b.target.slots) |*slot| slot.pending = true;
    s.begin();
    try std.testing.expectEqual(null, b.c.pictureUse("a"));
    s.end();
    try std.testing.expectEqual(false, Loads.ready(&b, "a"));
    _ = Loads.frame(&b, true, 1);
    try std.testing.expectEqual(true, Loads.ready(&b, "a"));
}

test "a fading group keeps its cover layer until the fade ends and two builds pass" {
    var b: Bed = undefined;
    try Loads.open(&b);
    defer Loads.close(&b);
    const t = &b.atlas.textures;
    const s = b.c.scene(0);
    t.limits = .{ 1 << 23, 2 * tex.footprint(pictures + 2, 1) };
    for ([_][]const u8{ "popup", "page" }, [_]u32{ 512, 256 }) |key, side| try square(t, key, side);
    const fade: zui.Motion = .{
        .property = .opacity,
        .to = .{ 0, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    for (0..5) |round| {
        s.begin();
        if (round < 2) {
            s.push(5, .{ .exit = fade });
            s.item(0, Loads.cover("popup"));
            s.pop();
        }
        s.item(0, Loads.cover("page"));
        s.end();
        _ = Loads.frame(&b, true, round + 1);
    }
    const held = t.pictures.get("popup") orelse return error.TestUnexpectedResult;
    try std.testing.expect(s.tail != null);
    const one = s.now.instances.items[s.tail.?.instance];
    const drawn = tex.Place{ .texture = one.texture, .layer = one.layer };
    try std.testing.expectEqual(tex.Place{ .texture = held.texture, .layer = held.layer }, drawn);
    try square(t, "next", 512);
    const next = t.pictures.get("next") orelse return error.TestUnexpectedResult;
    try std.testing.expect(next.texture != held.texture);
    Loads.build(&b, &.{"page"});
    t.trim(0);
    try std.testing.expectEqual(null, Loads.ready(&b, "next"));
    for ([_][]const u8{ "popup", "page" }) |key| {
        try std.testing.expectEqual(true, Loads.ready(&b, key));
    }
    _ = Loads.frame(&b, true, 200);
    try std.testing.expect(s.tail == null);
    for (0..2) |round| {
        Loads.build(&b, &.{"page"});
        _ = Loads.frame(&b, true, 201 + round);
    }
    try square(t, "last", 512);
    const last = t.pictures.get("last") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(held.texture, last.texture);
    try std.testing.expectEqual(null, Loads.ready(&b, "popup"));
    try std.testing.expectEqual(true, Loads.ready(&b, "page"));
}

test "an empty blur group makes no layer, and all filled groups get theirs in one frame" {
    var b: Bed = undefined;
    try Loads.open(&b);
    defer Loads.close(&b);
    const s = b.c.scene(0);
    const fill: zui.Fill = .{ .color = @splat(1) };
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    for ([_]usize{ 0, 3, 3 }, [_]u32{ 0, 2, 2 }, [_]usize{ 0, 1, 1 }) |filled, made, grants| {
        s.begin();
        for ([_]f32{ 0, 100, 200 }, 0..) |x, at| {
            const rect: zui.Rect = .{ .x = x, .w = 80, .h = 40 };
            s.push(0, .{ .clip = .{ .rect = rect }, .blur = 8 });
            if (at < filled) s.item(0, .{ .box = .{ .rect = rect, .fill = fill } });
            s.pop();
        }
        s.end();
        for (&b.target.slots) |*slot| {
            slot.pending = false;
            slot.timed = false;
        }
        b.target.whole = true;
        Commands.count = 0;
        try b.c.draw(@splat(0), &shown);
        try b.target.send();
        try std.testing.expectEqual(made, Refit.made);
        try std.testing.expectEqual(grants, Refit.grants);
        for (s.now.nodes.items, 0..) |n, at| {
            try std.testing.expectEqual(at < filled, n.image != model.none);
        }
    }
    for (b.c.layers.items) |layer| try std.testing.expect(layer.key != 0);
    b.target.whole = false;
    try std.testing.expect(!Loads.frame(&b, false, 1).more);
}

test "a fresh show with no change paints nothing and shows an image filled ahead with no copy" {
    const Output = struct {
        var presents: u32 = 0;
        var partial: bool = false;

        fn present(_: vk.VkQueue, info: [*c]const vk.VkPresentInfoKHR) callconv(.c) vk.VkResult {
            presents += 1;
            partial = info.*.pNext != null;
            return vk.VK_SUCCESS;
        }
        fn acquire(
            _: vk.VkDevice,
            _: vk.VkSwapchainKHR,
            _: u64,
            _: vk.VkSemaphore,
            _: vk.VkFence,
            index: [*c]u32,
        ) callconv(.c) vk.VkResult {
            index.* = 0;
            return vk.VK_SUCCESS;
        }
    };
    var b: Bed = undefined;
    try Loads.open(&b);
    defer Loads.close(&b);
    b.device.d.vkQueuePresentKHR = &Output.present;
    b.device.d.vkAcquireNextImageKHR = &Output.acquire;
    b.device.present_regions = true;
    b.device.calibrate = null;
    b.pipelines.warmed = true;
    var frames = [_]Image{.{ .handle = @ptrFromInt(8), .width = 400, .height = 100 }};
    var finished = [_]vk.VkSemaphore{@ptrFromInt(8)};
    b.target.exports = &.{};
    b.target.surface = @ptrFromInt(8);
    b.target.frames = &frames;
    b.target.finished = &finished;
    b.target.stale = false;
    for ([_][3]bool{
        .{ true, false, false }, .{ true, true, false }, .{ false, true, false },
        .{ true, false, true },  .{ true, true, true },
    }) |case| {
        b.target.current = if (case[2]) null else 0;
        for (&b.target.slots) |*slot| slot.pending, slot.timed = .{ false, false };
        if (case[2]) try std.testing.expect(try b.target.begin());
        try b.target.send();
        b.target.fresh = case[0];
        Commands.count = 0;
        Refit.copied = 0;
        Output.presents = 0;
        const shown = Loads.frame(&b, case[1], 1);
        try std.testing.expect(shown.drawn and !shown.more and !b.target.changed());
        const passes = if (case[1]) "be" else "";
        try std.testing.expectEqualStrings(passes, Commands.log[0..Commands.count]);
        const copies: u32 = @intFromBool(case[1] or !case[2]);
        try std.testing.expectEqual([2]u32{ copies, 1 }, [2]u32{ Refit.copied, Output.presents });
        try std.testing.expectEqual(!case[0], Output.partial);
        try std.testing.expectEqual(case[0], shown.rects.len == 0);
    }
}

test "a frost pane copies its box, blurs on both axes and a sheet adds no pass" {
    var b: Bed = undefined;
    try b.open(400, 100, 1);
    defer b.close();
    const c = &b.c;
    b.pipelines.filter_pipeline = @ptrFromInt(8);
    b.pipelines.glass_pipelines = .{ @ptrFromInt(8), @ptrFromInt(8) };
    var records: [32]glass.GpuParams = undefined;
    c.glass.buffer = .{ .handle = @ptrFromInt(8), .bytes = std.mem.asBytes(&records) };
    c.glass.cap = 16;
    const image: Image = .{
        .handle = @ptrFromInt(8),
        .view = @ptrFromInt(8),
        .width = 32,
        .height = 16,
        .layout = targets.read_layout,
    };
    const held: canvas.Layer = .{ .image = image, .soft = image, .bound = .{
        .set = @ptrFromInt(8),
        .views = .{ image.view, image.view },
        .buffer = c.glass.buffer.handle,
    } };
    try c.glass.frosts.append(c.gpa, held);
    c.backdrop = held;
    const rect: zui.Rect = .{ .x = 100, .y = 20, .w = 100, .h = 40 };
    var value: zui.Glass = .{ .source = .frost, .edge = .clamp, .blur = 4 };
    b.show(&.{.{ .rect = rect, .value = value }});
    try std.testing.expectEqualStrings("ecbdebdebd", try b.run());
    const from = Commands.blit.srcOffsets;
    const to = Commands.blit.dstOffsets;
    const source = [4]i32{ from[0].x, from[0].y, from[1].x, from[1].y };
    try std.testing.expectEqual([4]i32{ 100, 20, 200, 60 }, source);
    try std.testing.expectEqual([2]i32{ 25, 10 }, [2]i32{ to[1].x, to[1].y });
    try std.testing.expectEqual([4]f32{ 100, 20, 128, 64 }, records[0].layer_box);
    try std.testing.expectEqual(@as(f32, 0), records[0].optics_e[2]);
    const area = Commands.scissor;
    const clipped = [4]u32{
        @intCast(area.offset.x), @intCast(area.offset.y), area.extent.width, area.extent.height,
    };
    try std.testing.expectEqual([4]u32{ 100, 20, 100, 40 }, clipped);
    value.keep_alpha = true;
    b.show(&.{.{ .rect = rect, .value = value }});
    try std.testing.expectEqualStrings("ecbdebdebdd", try b.run());
    value.source = .none;
    b.show(&.{.{ .rect = rect, .value = value }});
    b.target.slot = 1;
    try std.testing.expectEqualStrings("d", try b.run());
    try std.testing.expectEqual([4]f32{ 100, 20, 100, 40 }, records[16].layer_box);
}
