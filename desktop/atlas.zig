// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const log = std.log.scoped(.zui);
const zui = @import("root.zig");
const vk = @import("vulkan");
const tex = @import("zui_core").textures;
const gpu = @import("zui_core").device;
const targets = @import("gpu/target.zig");
const pipes = @import("zui_core").pipelines;
const surface = @import("zui_core").surface;
const importer = @import("zui_core").importing;
const Allocator = std.mem.Allocator;
const Image = targets.Image;

pub const Atlas = struct {
    gpa: Allocator,
    device: *gpu.Device,
    textures: tex.Textures,
    arrays: [pipes.arrays]Image = @splat(.{}),
    held: [pipes.arrays]u8 = @splat(tex.empty),
    blank: Image = .{},
    version: u64 = 0,
    seats: u8 = 0,
    seated: [tex.seat_count]?*targets.Target = @splat(null),
    pending: ?*targets.Target = null,
    parked: std.ArrayList(Parked) = .empty,

    const Access = @import("zui_core").resources.Api(Atlas);
    pub const setLimits = Access.setLimits;
    pub const limits = Access.limits;
    pub const keep = Access.keep;
    pub const setPictureListener = Access.setPictureListener;
    pub const pictureInfo = Access.pictureInfo;
    pub const progress = Access.progress;
    pub const picture = Access.picture;
    pub const pictureFullRes = Access.pictureFullRes;
    pub const updateStream = Access.updateStream;
    pub const pictureSize = Access.pictureSize;
    pub const pictureTrim = Access.pictureTrim;
    pub const glyphPage = Access.glyphPage;
    pub const glyphUpdate = Access.glyphUpdate;
    pub const glyphDrop = Access.glyphDrop;

    pub fn open(gpa: Allocator, display: *anyopaque) zui.Error!*Atlas {
        const device = gpu.Device.acquire(@ptrCast(display)) catch |failure|
            return gpu.unavailable("Device.acquire", failure);
        errdefer device.release();
        var textures = tex.Textures.init(gpa) catch |failure|
            return gpu.unavailable("Textures.init", failure);
        errdefer textures.deinit();
        const shape: targets.Shape = .{ .width = 1, .height = 1, .array = true };
        const sampled = vk.VK_IMAGE_USAGE_SAMPLED_BIT;
        var blank = Image.create(device, shape, vk.VK_FORMAT_R8_UNORM, sampled) catch |failure|
            return gpu.unavailable("Image.create", failure);
        errdefer blank.destroy(device);
        const a = try gpa.create(Atlas);
        a.* = .{ .gpa = gpa, .device = device, .textures = textures, .blank = blank };
        return a;
    }

    pub fn openOwned(gpa: Allocator, display: *anyopaque) zui.Error!*Atlas {
        const a = try open(gpa, display);
        a.textures.lean = false;
        return a;
    }

    pub fn close(a: *Atlas) void {
        std.debug.assert(a.seats == 0);
        const device = a.device;
        a.collect();
        a.parked.deinit(a.gpa);
        for (&a.arrays) |*image| image.destroy(device);
        a.blank.destroy(device);
        a.textures.deinit();
        a.gpa.destroy(a);
        device.release();
    }

    pub fn seat(a: *Atlas, t: *targets.Target) ?u3 {
        const free = @ctz(~a.seats);
        if (free == tex.seat_count) return null;
        a.seats |= @as(u8, 1) << @intCast(free);
        a.seated[free] = t;
        return @intCast(free);
    }

    pub fn unseat(a: *Atlas, at: u3, t: *targets.Target) void {
        a.textures.unseat(at);
        a.seats &= ~(@as(u8, 1) << at);
        a.seated[at] = null;
        for (a.parked.items) |*p| p.marks[at] = null;
        a.disown(t);
    }

    pub fn own(a: *Atlas, t: *targets.Target) !void {
        if (a.pending) |other| if (other != t) try other.send();
        a.pending = t;
    }

    pub fn disown(a: *Atlas, t: *targets.Target) void {
        if (a.pending == t) a.pending = null;
    }

    pub fn importExternal(a: *Atlas, key: []const u8, desc: surface.ExternalTexture) !void {
        return a.receive(key, desc, null);
    }

    pub fn importKeyed(
        a: *Atlas,
        key: []const u8,
        desc: surface.ExternalTexture,
        keys: zui.DxgiKeys,
    ) !void {
        if (comptime zui.renderer != .d3d11) return error.Unsupported;
        return a.receive(key, desc, keys);
    }

    fn receive(
        a: *Atlas,
        key: []const u8,
        desc: surface.ExternalTexture,
        keys: ?zui.DxgiKeys,
    ) !void {
        if (a.textures.available(key) == null) return error.Unavailable;
        try a.parked.ensureUnusedCapacity(a.gpa, 1);
        var img = try importer.importImage(a.device, desc, keys);
        errdefer img.destroy(a.device);
        const idx = try a.textures.attachExternal(key, desc.width, desc.height) orelse
            return error.Unavailable;
        try a.park(idx);
        a.arrays[idx] = img;
        a.held[idx] = tex.external_class;
        a.version += 1;
    }

    pub fn dropPicture(a: *Atlas, key: []const u8) void {
        const idx = if (a.textures.pictures.get(key)) |p| p.texture else null;
        a.textures.drop(key);
        if (idx) |i| {
            if (a.textures.slots[i].class == tex.empty and a.held[i] != tex.empty) {
                a.park(i) catch |err| log.warn("dropPicture: park {d}: {t}", .{ i, err });
            }
        }
    }

    pub fn due(a: *Atlas, t: *targets.Target, key: []const u8) ?Due {
        const x = &a.textures;
        const p = x.pictures.getPtr(key) orelse return null;
        const size: [2]u32 = .{ p.width, p.height };
        if (p.ready) return .{ .size = size };
        x.start();
        const at = x.due(key) orelse return null;
        a.own(t) catch |failure| {
            log.warn("own failed: {t}", .{failure});
            return null;
        };
        a.sync(p.texture) catch |failure| {
            log.warn("sync failed: {t}", .{failure});
            return null;
        };
        return .{ .size = size, .at = at, .upload = x.uploads.items[at] };
    }

    pub fn bindStream(a: *Atlas, at: usize) bool {
        const t = &a.textures;
        if (t.listener != null or t.uploads.items.len != 1) return false;
        const u = &t.uploads.items[at];
        if (u.stream != .copied or a.held[u.texture] != tex.surface_class) return false;
        const image = &a.arrays[u.texture];
        if (image.layers < 2 or image.layout != targets.read_layout) return false;
        u.stream = .bound;
        t.publish(u.key.?);
        return true;
    }

    pub fn boundStream(a: *const Atlas) ?tex.Upload {
        const items = a.textures.uploads.items;
        if (items.len == 0 or items[0].stream != .bound) return null;
        return items[0];
    }

    pub fn sent(a: *Atlas, at: usize) void {
        const x = &a.textures;
        x.sent(x.uploads.orderedRemove(at));
    }

    pub fn sync(a: *Atlas, index: usize) !void {
        const class = a.textures.slots[index].class;
        if (class == tex.external_class) return;
        const layers = a.textures.slots[index].layers;
        if (class == tex.surface_class) {
            const info = a.textures.surfaces[index];
            const same = a.held[index] == class and a.arrays[index].width == info.width and
                a.arrays[index].height == info.height and a.arrays[index].layers == layers;
            if (same) return;
            try a.park(index);
            const usage = vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT |
                vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
            const shape: targets.Shape = .{
                .width = info.width,
                .height = info.height,
                .layers = layers,
                .levels = 1,
                .array = true,
            };
            a.arrays[index] = try Image.create(a.device, shape, vk.VK_FORMAT_R8G8B8A8_UNORM, usage);
            a.held[index] = class;
            a.version += 1;
            return;
        }
        const same = class == tex.empty or a.arrays[index].layers == layers;
        if (class == a.held[index] and same) return;
        try a.park(index);
        if (class == tex.empty) return;
        const k = tex.chunk(class);
        const usage = vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT |
            vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        const shape: targets.Shape = .{
            .width = k.side,
            .height = k.side,
            .layers = layers,
            .levels = k.levels,
            .array = true,
        };
        a.arrays[index] = try Image.create(a.device, shape, targets.formatOf(k.format), usage);
        a.held[index] = class;
    }

    pub fn trim(a: *Atlas) Allocator.Error!void {
        a.textures.sweep();
        for (a.textures.slots, a.held, 0..) |slots, held, index| {
            if (slots.class == tex.empty and held != tex.empty) try a.park(index);
        }
        a.collect();
    }

    pub fn collect(a: *Atlas) void {
        var kept: usize = 0;
        for (a.parked.items) |p| {
            const busy = for (a.seated, p.marks) |seated, mark| {
                const m = mark orelse continue;
                if (!seated.?.passed(m)) break true;
            } else false;
            if (busy) {
                a.parked.items[kept] = p;
                kept += 1;
            } else {
                var image = p.image;
                image.destroy(a.device);
            }
        }
        a.parked.shrinkRetainingCapacity(kept);
    }

    fn park(a: *Atlas, index: usize) !void {
        const image = a.arrays[index];
        if (image.handle != null) {
            var marks: [tex.seat_count]?targets.Mark = @splat(null);
            for (a.seated, &marks) |seated, *mark| {
                if (seated) |t| mark.* = t.mark();
            }
            try a.parked.append(a.gpa, .{ .image = image, .marks = marks });
        }
        a.arrays[index] = .{};
        a.held[index] = tex.empty;
        a.version += 1;
    }
};

const Due = struct { size: [2]u32, at: usize = 0, upload: ?tex.Upload = null };

const Parked = struct { image: Image, marks: [tex.seat_count]?targets.Mark };

var signaled: usize = 0;

fn fenced(
    _: vk.VkDevice,
    _: u32,
    fences: [*c]const vk.VkFence,
    _: vk.VkBool32,
    _: u64,
) callconv(.c) vk.VkResult {
    const signal = signaled & @intFromPtr(fences[0].?) != 0;
    return if (signal) vk.VK_SUCCESS else vk.VK_TIMEOUT;
}

fn reset(_: vk.VkDevice, _: u32, _: [*c]const vk.VkFence) callconv(.c) vk.VkResult {
    return vk.VK_SUCCESS;
}

test "trim frees an atlas image only after the fence of every seated canvas signals" {
    var device: gpu.Device = undefined;
    device.d.vkWaitForFences = &fenced;
    device.d.vkResetFences = &reset;
    var first: targets.Target = .{ .device = &device, .width = 8, .height = 8 };
    var second: targets.Target = .{ .device = &device, .width = 8, .height = 8 };
    first.slots[0] = .{ .pending = true, .fence = @ptrFromInt(1) };
    second.slots[0] = .{ .pending = true, .fence = @ptrFromInt(2) };
    const textures = try tex.Textures.init(std.testing.allocator);
    var a: Atlas = .{ .gpa = std.testing.allocator, .device = &device, .textures = textures };
    defer a.textures.deinit();
    defer a.parked.deinit(a.gpa);
    _ = a.seat(&first);
    _ = a.seat(&second);
    signaled = 0;
    try a.trim();
    try std.testing.expectEqual(0, a.parked.items.len);
    a.held[0] = tex.glyphs;
    a.arrays[0].handle = @ptrFromInt(8);
    try a.trim();
    try std.testing.expectEqual(null, a.arrays[0].handle);
    try std.testing.expectEqual(tex.empty, a.held[0]);
    try std.testing.expectEqual(1, a.parked.items.len);
    signaled = 1;
    a.collect();
    try std.testing.expectEqual(1, a.parked.items.len);
    signaled = 3;
    a.collect();
    try std.testing.expectEqual(0, a.parked.items.len);
}

test "two canvases keep a picture in use while either current build shows it" {
    var t = try tex.Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 64 * 64 * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    try t.store("a", .{ .format = .rgba8, .width = 64, .height = 64, .bytes = bytes }, false);
    t.builds[0] += 1;
    t.builds[4] += 1;
    _ = t.picture("a", 4);
    t.builds[0] += 1;
    t.trim(0);
    try std.testing.expect(t.pictures.get("a") != null);
    t.builds[4] += 1;
    t.trim(0);
    try std.testing.expect(t.pictures.get("a") == null);
}

test "a busy stream keeps its bound layer and cannot publish a newer copy" {
    const expect = std.testing.expect;
    const gpa = std.testing.allocator;
    var device: gpu.Device = undefined;
    device.handle = null;
    device.d.vkWaitForFences = &fenced;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8 };
    target.slots[1] = .{ .pending = true, .fence = @ptrFromInt(4) };
    var a = Atlas{ .gpa = gpa, .device = &device, .textures = try tex.Textures.init(gpa) };
    defer a.textures.deinit();
    const t = &a.textures;
    var cv: @import("canvas.zig").Canvas = undefined;
    cv.atlas = &a;
    cv.target = &target;
    const opts = surface.SurfaceOptions{ .streaming = true, .double_buffered = true };
    var bytes = [_]u8{ 4, 2, 0, 255 };
    const pixels = zui.Pixels{ .width = 1, .height = 1, .format = .rgba8, .bytes = &bytes };
    try t.storeFullRes("video", pixels, opts, 4096);
    const idx = t.pictures.get("video").?.texture;
    try expect(!a.bindStream(0));
    a.held[idx] = tex.surface_class;
    a.arrays[idx] = .{ .width = 1, .height = 1, .layers = 2, .levels = 1 };
    try expect(!a.bindStream(0));
    a.sent(0);
    a.arrays[idx].layout = targets.read_layout;
    bytes[0] = 8;
    try t.storeFullRes("video", pixels, opts, 4096);
    try expect(cv.pictureUse("video") != null);
    try expect(cv.pictureUse("video") != null);
    try expect(a.pictureInfo("video").?.ready and t.pending());
    try expect(a.boundStream().?.bytes[0] == 8);
    const old = a.pictureInfo("video").?.version;
    for (9..18) |i| {
        bytes[0] = @intCast(i);
        try t.storeFullRes("video", pixels, opts, 4096);
    }
    const latest = a.pictureInfo("video").?;
    try expect(!latest.ready and latest.version > old and latest.queued_bytes == 4);
    try expect(t.uploads.items.len == 2 and t.uploads.items[1].bytes[0] == 17);
    signaled = 0;
    try expect(cv.pictureUse("video") != null);
    try expect(t.pending() and a.boundStream().?.bytes[0] == 8);
    try expect(t.due("video").? == 1);
    a.sent(0);
    try expect(!a.pictureInfo("video").?.ready);
    try expect(a.bindStream(0));
    try expect(a.pictureInfo("video").?.ready);
    t.drop("video");
    try expect(a.boundStream() == null and !t.pending());

    const owned = try gpa.dupe(u8, &bytes);
    var moved = pixels;
    moved.bytes = owned;
    moved.owner = gpa;
    try t.storeFullRes("video", moved, opts, 4096);
    try expect(!a.bindStream(0));
}
