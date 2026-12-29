// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const log = std.log.scoped(.zui);
const zui = @import("root.zig");
const vk = @import("vulkan");
const tex = @import("textures.zig");
const gpu = @import("gpu/device.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const surface = @import("surface.zig");
const importer = @import("gpu/import.zig");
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

    const Access = @import("resources.zig").Api(Atlas);
    pub const setLimits = Access.setLimits;
    pub const limits = Access.limits;
    pub const keep = Access.keep;
    pub const setPictureListener = Access.setPictureListener;
    pub const pictureInfo = Access.pictureInfo;
    pub const progress = Access.progress;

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
        const first = @as(usize, at) * tex.canvas_scenes;
        for (a.textures.builds[first..][0..tex.canvas_scenes]) |*build| build.* += 1;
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

    pub fn importExternal(a: *Atlas, key: []const u8, desc: surface.ExternalTexture) !void {
        var img = try importer.importImage(a.device, desc);
        errdefer img.destroy(a.device);
        try a.parked.ensureUnusedCapacity(a.gpa, 1);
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

    pub fn pictureSize(a: *const Atlas, key: []const u8) ?[2]u32 {
        const p = a.textures.pictures.get(key) orelse return null;
        return .{ p.width, p.height };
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

    pub fn sent(a: *Atlas, at: usize) void {
        const x = &a.textures;
        x.sent(x.uploads.orderedRemove(at));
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
