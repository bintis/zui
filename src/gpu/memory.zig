// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const gpu = @import("device.zig");
const subrange = @import("layout.zig").subrange;
const Storage = @import("../textures.zig").Storage;
const Device = gpu.Device;
const check = gpu.check;
const allocator = std.heap.c_allocator;
const log = std.log.scoped(.zui);

pub const late_us = 1000;
pub const staging_keep = 64 << 10;
const views = [2]vk.VkImageViewType{ vk.VK_IMAGE_VIEW_TYPE_2D, vk.VK_IMAGE_VIEW_TYPE_2D_ARRAY };
const visible = vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
const memory_kinds = [2][]const vk.VkMemoryPropertyFlags{
    &.{ visible | vk.VK_MEMORY_PROPERTY_HOST_CACHED_BIT, visible },
    &.{vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT},
};

pub fn formatOf(kind: Storage) vk.VkFormat {
    return switch (kind) {
        .r8 => vk.VK_FORMAT_R8_UNORM,
        .rgba8 => vk.VK_FORMAT_R8G8B8A8_UNORM,
        .bc7 => vk.VK_FORMAT_BC7_UNORM_BLOCK,
    };
}

pub const Shape = struct {
    width: u32,
    height: u32,
    layers: u32 = 1,
    levels: u32 = 1,
    array: bool = false,
};

pub const Extra = struct {
    tiling: vk.VkImageTiling = vk.VK_IMAGE_TILING_OPTIMAL,
    image: ?*const anyopaque = null,
    memory: ?*const anyopaque = null,
};

pub const Image = struct {
    handle: vk.VkImage = null,
    memory: vk.VkDeviceMemory = null,
    view: vk.VkImageView = null,
    width: u32 = 0,
    height: u32 = 0,
    layers: u32 = 1,
    levels: u32 = 1,
    layout: vk.VkImageLayout = vk.VK_IMAGE_LAYOUT_UNDEFINED,
    footprint: u64 = 0,
    part: ?u64 = null,
    presented_ns: u64 = 0,

    pub fn create(
        device: *Device,
        shape: Shape,
        format: vk.VkFormat,
        usage: vk.VkImageUsageFlags,
    ) !Image {
        return make(device, shape, format, usage, .{});
    }

    pub fn make(
        device: *Device,
        shape: Shape,
        format: vk.VkFormat,
        usage: vk.VkImageUsageFlags,
        extra: Extra,
    ) !Image {
        const d = &device.d;
        const from_ns = clock();
        var image: Image = .{};
        const needs = try image.form(device, shape, format, usage, extra);
        errdefer d.vkDestroyImage(device.handle, image.handle, null);
        image.memory = try device.allocate(needs, memory_kinds[1], extra.memory);
        errdefer device.freeMemory(image.memory);
        try image.bind(device, format, shape.array);
        const took_us = (clock() - from_ns) / std.time.ns_per_us;
        const values = .{ shape.width, shape.height, shape.layers, format, took_us };
        const line = "image {d}x{d} with {d} layers of format {d} made in {d} us";
        if (took_us > late_us) log.info(line, values);
        return image;
    }

    fn form(
        image: *Image,
        device: *Device,
        shape: Shape,
        format: vk.VkFormat,
        usage: vk.VkImageUsageFlags,
        extra: Extra,
    ) !vk.VkMemoryRequirements {
        const d = &device.d;
        const info = vk.VkImageCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = extra.image,
            .imageType = vk.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = shape.width, .height = shape.height, .depth = 1 },
            .mipLevels = shape.levels,
            .arrayLayers = shape.layers,
            .samples = vk.VK_SAMPLE_COUNT_1_BIT,
            .tiling = extra.tiling,
            .usage = usage,
            .sharingMode = vk.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = vk.VK_IMAGE_LAYOUT_UNDEFINED,
        };
        image.* = .{
            .width = shape.width,
            .height = shape.height,
            .layers = shape.layers,
            .levels = shape.levels,
        };
        try check(d.vkCreateImage(device.handle, &info, null, &image.handle));
        var needs: vk.VkMemoryRequirements = undefined;
        d.vkGetImageMemoryRequirements(device.handle, image.handle, &needs);
        image.footprint = needs.size;
        return needs;
    }

    fn bind(image: *Image, device: *Device, format: vk.VkFormat, array: bool) !void {
        const d = &device.d;
        const at = image.part orelse 0;
        try check(d.vkBindImageMemory(device.handle, image.handle, image.memory, at));
        const range = subrange(0, image.levels, 0, image.layers);
        image.view = try image.look(device, views[@intFromBool(array)], format, range);
    }

    pub fn look(
        image: *const Image,
        device: *Device,
        kind: vk.VkImageViewType,
        format: vk.VkFormat,
        range: vk.VkImageSubresourceRange,
    ) !vk.VkImageView {
        const info = vk.VkImageViewCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = image.handle,
            .viewType = kind,
            .format = format,
            .subresourceRange = range,
        };
        var view: vk.VkImageView = null;
        try check(device.d.vkCreateImageView(device.handle, &info, null, &view));
        return view;
    }

    pub fn destroy(self: *Image, device: *Device) void {
        if (self.view != null) device.d.vkDestroyImageView(device.handle, self.view, null);
        if (self.memory != null) {
            device.d.vkDestroyImage(device.handle, self.handle, null);
            if (self.part == null) device.freeMemory(self.memory);
        }
        self.* = .{};
    }
};

const Part = struct { at: u64, end: u64 };

const Block = struct {
    memory: vk.VkDeviceMemory,
    size: u64,
    parts: std.ArrayList(Part) = .empty,

    fn take(block: *Block, needs: vk.VkMemoryRequirements) !?u64 {
        var at: u64 = 0;
        const index = for (block.parts.items, 0..) |part, n| {
            if (at + needs.size <= part.at) break n;
            at = std.mem.alignForward(u64, part.end, needs.alignment);
        } else block.parts.items.len;
        if (at + needs.size > block.size) return null;
        try block.parts.insert(allocator, index, .{ .at = at, .end = at + needs.size });
        return at;
    }

    pub fn spare(block: Block) u64 {
        var left = block.size;
        for (block.parts.items) |part| left -= part.end - part.at;
        return left;
    }
};

pub const Pool = struct {
    blocks: std.ArrayList(Block) = .empty,

    pub fn stock(
        pool: *Pool,
        device: *Device,
        shapes: []const Shape,
        usage: vk.VkImageUsageFlags,
        limit: u64,
        out: []Image,
    ) !void {
        const d = &device.d;
        const format = gpu.color_format;
        @memset(out, .{});
        errdefer for (out) |*image| {
            if (image.memory == null) d.vkDestroyImage(device.handle, image.handle, null);
            pool.drop(device, image);
        };
        var total: u64 = 0;
        var needs: vk.VkMemoryRequirements = undefined;
        for (shapes, out) |shape, *image| {
            needs = try image.form(device, shape, format, usage, .{});
            if (needs.size > limit) {
                image.memory = try device.allocate(needs, memory_kinds[1], null);
            } else if (!try pool.place(image, needs)) {
                total = std.mem.alignForward(u64, total, needs.alignment) + needs.size;
            }
        }
        if (total > 0) {
            try pool.blocks.ensureUnusedCapacity(allocator, 1);
            needs.size = total;
            const memory = try device.allocate(needs, memory_kinds[1], null);
            pool.blocks.appendAssumeCapacity(.{ .memory = memory, .size = total });
        }
        for (shapes, out) |shape, *image| {
            if (image.memory == null) {
                d.vkGetImageMemoryRequirements(device.handle, image.handle, &needs);
                if (!try pool.place(image, needs)) return error.VulkanFailed;
            }
            try image.bind(device, format, shape.array);
        }
    }

    fn place(pool: *Pool, image: *Image, needs: vk.VkMemoryRequirements) !bool {
        for (pool.blocks.items) |*block| {
            image.part = try block.take(needs) orelse continue;
            image.memory = block.memory;
            return true;
        }
        return false;
    }

    pub fn drop(pool: *Pool, device: *Device, image: *Image) void {
        const held = image.*;
        image.destroy(device);
        const at = held.part orelse return;
        const index = for (pool.blocks.items, 0..) |block, n| {
            if (block.memory == held.memory) break n;
        } else return;
        const parts = &pool.blocks.items[index].parts;
        const gone = for (parts.items, 0..) |part, n| {
            if (part.at == at) break n;
        } else return;
        _ = parts.orderedRemove(gone);
        if (parts.items.len > 0) return;
        parts.deinit(allocator);
        _ = pool.blocks.swapRemove(index);
        device.freeMemory(held.memory);
    }

    pub fn spare(pool: Pool) u64 {
        var left: u64 = 0;
        for (pool.blocks.items) |block| left += block.spare();
        return left;
    }

    pub fn destroy(pool: *Pool, device: *Device) void {
        for (pool.blocks.items) |*block| {
            device.freeMemory(block.memory);
            block.parts.deinit(allocator);
        }
        pool.blocks.deinit(allocator);
    }
};

pub const Buffer = struct {
    handle: vk.VkBuffer = null,
    memory: vk.VkDeviceMemory = null,
    bytes: [*]u8 = undefined,
    size: usize = 0,
    used: usize = 0,
    footprint: u64 = 0,

    pub fn create(device: *Device, size: usize, usage: vk.VkBufferUsageFlags, local: bool) !Buffer {
        const d = &device.d;
        const info = vk.VkBufferCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .size = size,
            .usage = usage,
            .sharingMode = vk.VK_SHARING_MODE_EXCLUSIVE,
        };
        var buffer = Buffer{ .size = size };
        try check(d.vkCreateBuffer(device.handle, &info, null, &buffer.handle));
        errdefer d.vkDestroyBuffer(device.handle, buffer.handle, null);
        var needs: vk.VkMemoryRequirements = undefined;
        d.vkGetBufferMemoryRequirements(device.handle, buffer.handle, &needs);
        buffer.footprint = needs.size;
        buffer.memory = try device.allocate(needs, memory_kinds[@intFromBool(local)], null);
        errdefer device.freeMemory(buffer.memory);
        try check(d.vkBindBufferMemory(device.handle, buffer.handle, buffer.memory, 0));
        if (local) return buffer;
        var mapped: ?*anyopaque = null;
        try check(d.vkMapMemory(device.handle, buffer.memory, 0, vk.VK_WHOLE_SIZE, 0, &mapped));
        buffer.bytes = @ptrCast(mapped.?);
        return buffer;
    }

    pub fn destroy(self: *Buffer, device: *Device) void {
        if (self.handle == null) return;
        device.d.vkDestroyBuffer(device.handle, self.handle, null);
        device.freeMemory(self.memory);
        self.* = .{};
    }
};

pub const Span = struct {
    buffer: vk.VkBuffer,
    offset: usize,
    bytes: [*]u8,
};

pub fn clock() u64 {
    const io = std.Io.Threaded.global_single_threaded.io();
    return @intCast(std.Io.Clock.awake.now(io).nanoseconds);
}
