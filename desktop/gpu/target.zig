// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const log = std.log.scoped(.zui);
const vk = @import("vulkan");
const zui = @import("../root.zig");
const common = @import("../frame.zig");
const gpu = @import("device.zig");
const system = @import("window_system.zig");
const exporting = @import("export.zig");
const Device = gpu.Device;
const check = gpu.check;
const checked = gpu.checked;
const allocator = std.heap.c_allocator;

pub const staging_keep = 64 << 10;
const steady_keep = 4 << 20;
const staging_idle_ns = 2 * std.time.ns_per_s;
pub const part_limit = @import("../backends/layers.zig").part_limit;
const late_us = 1000;
const behind_us = 2000;
const areas = @import("../damage.zig");
const presentation = @import("../presentation.zig");
pub const preserve = system.wayland or builtin.os.tag == .windows;
pub const damage_limit = areas.limit;
const forever = std.math.maxInt(u64);
const color_aspect = vk.VK_IMAGE_ASPECT_COLOR_BIT;
const attachment = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
const views = [2]vk.VkImageViewType{ vk.VK_IMAGE_VIEW_TYPE_2D, vk.VK_IMAGE_VIEW_TYPE_2D_ARRAY };
const visible = vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
const memory_kinds = [2][]const vk.VkMemoryPropertyFlags{
    &.{ visible | vk.VK_MEMORY_PROPERTY_HOST_CACHED_BIT, visible },
    &.{vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT},
};
const semaphore_info = vk.VkSemaphoreCreateInfo{
    .sType = vk.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
};
pub const read_layout = vk.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
pub const write_layout = vk.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
pub const source_layout = vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
const color_read = vk.VK_ACCESS_COLOR_ATTACHMENT_READ_BIT;
const color_access = color_read | vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
const Layout = vk.VkImageLayout;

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

pub fn formatOf(kind: @import("../textures.zig").Storage) vk.VkFormat {
    return switch (kind) {
        .r8 => vk.VK_FORMAT_R8_UNORM,
        .rgba8 => vk.VK_FORMAT_R8G8B8A8_UNORM,
        .bc7 => vk.VK_FORMAT_BC7_UNORM_BLOCK,
    };
}

pub const Image = struct {
    handle: vk.VkImage = null,
    memory: vk.VkDeviceMemory = null,
    view: vk.VkImageView = null,
    width: u32 = 0,
    height: u32 = 0,
    layers: u32 = 1,
    levels: u32 = 1,
    layout: Layout = vk.VK_IMAGE_LAYOUT_UNDEFINED,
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

pub const Block = struct {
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

pub const Retired = union(enum) {
    image: Image,
    buffer: Buffer,
    set: vk.VkDescriptorSet,
    main_set: vk.VkDescriptorSet,
    glass_set: vk.VkDescriptorSet,
};

pub const Mark = struct { slot: usize, round: u32 };

const Slot = struct {
    pool: vk.VkCommandPool = null,
    commands: vk.VkCommandBuffer = null,
    fence: vk.VkFence = null,
    pending: bool = false,
    timed: bool = false,
    acquired: vk.VkSemaphore = null,
    staging: Buffer = .{},
    lent: usize = 0,
    retired: std.ArrayList(Retired) = .empty,
    round: u32 = 0,
    touched: u64 = 0,
    crowded: u64 = 0,
    sent_ns: u64 = 0,
    image_ns: u64 = 0,
    passes: u32 = 0,
    texels: u64 = 0,
    fed: usize = 0,
    rects: usize = 0,
};

pub const Shot = struct {
    buffer: Buffer = .{},
    rects: [damage_limit]vk.VkRect2D = undefined,
    count: usize = 0,
    bytes: usize = 0,
    slot: usize = 0,
    round: u32 = 0,
    ns: u64 = 0,
};

const Laps = struct {
    const Phase = enum { upload, commands, acquire, draw, made, layers, submit, present, after };
    const phases = std.enums.values(Phase).len;

    from: [4]u64 = @splat(0),
    began: [4]u64 = @splat(0),
    ns: [phases]u64 = @splat(0),
    pages: [phases]u64 = @splat(0),

    fn now() [4]u64 {
        if (builtin.os.tag != .linux) return .{ clock(), 0, 0, 0 };
        var usage: linux.rusage = undefined;
        const done = linux.errno(linux.getrusage(linux.rusage.THREAD, &usage)) == .SUCCESS;
        if (!done) return .{ clock(), 0, 0, 0 };
        const pages: u64 = @intCast(usage.minflt + usage.majflt);
        return .{ clock(), pages, @intCast(usage.nvcsw), @intCast(usage.nivcsw) };
    }

    pub fn start(laps: *Laps) void {
        const at = now();
        laps.* = .{ .from = at, .began = at };
    }

    pub fn end(laps: *Laps, phase: Phase) void {
        const at = now();
        laps.ns[@backingInt(phase)] += at[0] -| laps.from[0];
        laps.pages[@backingInt(phase)] += at[1] -| laps.from[1];
        laps.from = at;
    }

    pub fn tell(laps: *const Laps) void {
        var us = laps.ns;
        var all: u64 = 0;
        for (&us) |*one| {
            all += one.*;
            one.* /= std.time.ns_per_us;
        }
        if (all <= 2 * std.time.ns_per_ms) return;
        const line = "slow send at {d} ns: upload, commands, acquire, draw, made, layers, " ++
            "submit, present, after it {any} us, pages in {any}, {d} sleeps, " ++
            "{d} times put off the CPU";
        const slept, const off = .{ laps.from[2] -| laps.began[2], laps.from[3] -| laps.began[3] };
        log.info(line, .{ laps.from[0] -| all, us, laps.pages, slept, off });
    }
};

pub const Target = struct {
    device: *Device,
    width: u32,
    height: u32,
    surface: vk.VkSurfaceKHR = null,
    swapchain: vk.VkSwapchainKHR = null,
    presentation_queue: @import("present_queue.zig").Queue = .{},
    stale: bool = true,
    frames: []Image = &.{},
    finished: []vk.VkSemaphore = &.{},
    current: ?u32 = null,
    filled: bool = false,
    encoded: bool = false,
    history: presentation.History = .{},
    await_image: vk.VkSemaphore = null,
    canvas: Image = .{},
    band_image: Image = .{},
    slots: [2]Slot = .{ .{}, .{} },
    slot: usize = 0,
    timer: vk.VkQueryPool = null,
    gpu_ns: u64 = 0,
    recording: bool = false,
    rendering: bool = false,
    blended: bool = false,
    mailbox: bool = false,
    actual_mailbox: bool = false,
    session: common.Session = .{},
    images: u32 = 0,
    modal: bool = false,
    lean: bool = true,
    now_ns: u64 = 0,
    exports: []exporting.Buffer = &.{},
    signal: vk.VkSemaphore = null,
    fence: i32 = -1,
    shown: ?u8 = null,
    previous: ?u32 = null,
    last: [damage_limit]vk.VkRect2D = undefined,
    last_count: usize = 0,
    last_whole: bool = true,
    damage: [damage_limit]vk.VkRect2D = undefined,
    damaged: usize = 0,
    whole: bool = true,
    fresh: bool = false,
    shots: [3]Shot = @splat(.{}),
    overrun: Shot = .{},
    shot: usize = 0,
    unread: usize = 0,
    tapping: bool = false,
    blocks: std.ArrayList(Block) = .empty,
    laps: Laps = .{},

    pub fn addDamage(self: *Target, raw: [4]i32) void {
        areas.admit(self, areas.fit(self, raw), true);
    }

    pub fn holds(self: *const Target, raw: [4]i32) bool {
        const rects = self.damage[0..self.damaged];
        return self.whole or areas.covered(areas.fit(self, raw), rects);
    }

    pub fn complete(self: *Target, raw: [4]i32) bool {
        return areas.complete(self, raw);
    }

    pub fn changed(self: *const Target) bool {
        return self.whole or self.fresh or self.damaged > 0;
    }

    pub fn open(
        display: *system.Connection,
        window: *system.Window,
        width: u32,
        height: u32,
    ) !*Target {
        const self = try start(display, width, height);
        errdefer self.close();
        try self.attach(display, window);
        return self;
    }

    pub fn attach(self: *Target, display: *system.Connection, window: *system.Window) !void {
        if (self.surface != null) self.detach();
        const s = &self.device.s;
        try check(system.createSurface(s, self.device.instance, display, window, &self.surface));
        self.stale = true;
        self.whole = true;
        self.session.detached = false;
        self.session.busy = false;
    }

    pub fn detach(self: *Target) void {
        const device = self.device;
        self.settle();
        for (&self.slots) |*slot| self.release(slot);
        self.presentation_queue.close(device);
        for (self.finished) |semaphore| device.d.vkDestroySemaphore(device.handle, semaphore, null);
        self.destroyFrames();
        device.d.vkDestroySwapchainKHR(device.handle, self.swapchain, null);
        device.i.vkDestroySurfaceKHR(device.instance, self.surface, null);
        self.swapchain = null;
        self.surface = null;
        self.current = null;
        self.encoded = false;
        self.filled = false;
        self.history.count = 0;
        self.stale = true;
        self.session.detached = true;
        self.session.busy = false;
    }

    pub fn openExport(
        display: *system.Connection,
        width: u32,
        height: u32,
        modifiers: []const u64,
        count: u32,
    ) !*Target {
        const self = try start(display, width, height);
        errdefer self.close();
        const device = self.device;
        self.blended = true;
        self.exports = try allocator.alloc(exporting.Buffer, std.math.clamp(count, 1, 2));
        @memset(self.exports, .{});
        for (self.exports) |*b| b.* = try .create(device, self.width, self.height, modifiers);
        const shared = vk.VkExportSemaphoreCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_EXPORT_SEMAPHORE_CREATE_INFO,
            .handleTypes = vk.VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT,
        };
        var info = semaphore_info;
        info.pNext = &shared;
        try check(device.d.vkCreateSemaphore(device.handle, &info, null, &self.signal));
        return self;
    }

    fn start(display: *system.Connection, width: u32, height: u32) !*Target {
        const device = try Device.acquire(display);
        errdefer device.release();
        const self = try allocator.create(Target);
        errdefer allocator.destroy(self);
        self.* = .{ .device = device, .width = @max(width, 1), .height = @max(height, 1) };
        errdefer self.destroyObjects();
        const d = &device.d;
        for (&self.slots) |*slot| {
            const pool_info = vk.VkCommandPoolCreateInfo{
                .sType = vk.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                .queueFamilyIndex = device.family,
            };
            try check(d.vkCreateCommandPool(device.handle, &pool_info, null, &slot.pool));
            const buffer_info = vk.VkCommandBufferAllocateInfo{
                .sType = vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                .commandPool = slot.pool,
                .level = vk.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                .commandBufferCount = 1,
            };
            try check(d.vkAllocateCommandBuffers(device.handle, &buffer_info, &slot.commands));
            const fence_info = vk.VkFenceCreateInfo{
                .sType = vk.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            };
            try check(d.vkCreateFence(device.handle, &fence_info, null, &slot.fence));
            try check(d.vkCreateSemaphore(device.handle, &semaphore_info, null, &slot.acquired));
        }
        const query_info = vk.VkQueryPoolCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = vk.VK_QUERY_TYPE_TIMESTAMP,
            .queryCount = 2 * self.slots.len,
        };
        try check(d.vkCreateQueryPool(device.handle, &query_info, null, &self.timer));
        return self;
    }

    pub fn close(self: *Target) void {
        const device = self.device;
        self.destroyObjects();
        allocator.destroy(self);
        device.release();
    }

    fn destroyObjects(self: *Target) void {
        const device = self.device;
        const d = &device.d;
        self.detach();
        for (&self.slots) |*slot| {
            slot.retired.deinit(allocator);
            slot.staging.destroy(device);
            d.vkDestroySemaphore(device.handle, slot.acquired, null);
            d.vkDestroyFence(device.handle, slot.fence, null);
            d.vkDestroyCommandPool(device.handle, slot.pool, null);
        }
        for (&self.shots) |*shot| shot.buffer.destroy(device);
        self.overrun.buffer.destroy(device);
        d.vkDestroyQueryPool(device.handle, self.timer, null);
        if (self.exports.len == 0) self.canvas.destroy(device);
        self.band_image.destroy(device);
        for (self.blocks.items) |*block| {
            device.freeMemory(block.memory);
            block.parts.deinit(allocator);
        }
        self.blocks.deinit(allocator);
        for (self.exports) |*b| b.destroy(device);
        allocator.free(self.exports);
        d.vkDestroySemaphore(device.handle, self.signal, null);
        exporting.shut(self.fence);
    }

    fn destroyFrames(self: *Target) void {
        allocator.free(self.frames);
        allocator.free(self.finished);
        self.frames = &.{};
        self.finished = &.{};
    }

    pub fn settle(self: *Target) void {
        if (self.recording) self.send() catch |err| log.warn("settle: send: {t}", .{err});
        for (&self.slots) |*slot| _ = self.idle(slot, forever) catch false;
    }

    pub fn trim(self: *Target, keep: usize) bool {
        var whole = true;
        for (&self.slots, 0..) |*slot, index| {
            const recorded = self.recording and index == self.slot;
            if (recorded or !(self.idle(slot, 0) catch false)) {
                whole = false;
                continue;
            }
            self.release(slot);
            const free = slot.lent == 0 and self.spent(slot, keep, forever);
            if (free) slot.staging.destroy(self.device);
        }
        self.presentation_queue.collect(self);
        if (whole and !self.recording) self.overrun.buffer.destroy(self.device);
        return whole;
    }

    fn release(self: *Target, slot: *Slot) void {
        for (slot.retired.items) |item| self.destroy(item);
        slot.retired.clearRetainingCapacity();
    }

    pub fn destroy(self: *Target, item: Retired) void {
        switch (item) {
            inline .image, .buffer => |object| {
                var owned = object;
                owned.destroy(self.device);
                if (comptime @TypeOf(object) == Image) self.vacate(object);
            },
            .set => |set| self.device.pipelines.?.recycle(.texture, set),
            .main_set => |set| self.device.pipelines.?.recycle(.main, set),
            .glass_set => |set| self.device.pipelines.?.recycle(.glass, set),
        }
    }

    pub fn stock(
        self: *Target,
        shapes: []const Shape,
        usage: vk.VkImageUsageFlags,
        limit: u64,
        out: []Image,
    ) !void {
        const device = self.device;
        const d = &device.d;
        const format = gpu.color_format;
        @memset(out, .{});
        errdefer for (out) |image| {
            if (image.memory == null) d.vkDestroyImage(device.handle, image.handle, null);
            self.destroy(.{ .image = image });
        };
        var total: u64 = 0;
        var needs: vk.VkMemoryRequirements = undefined;
        for (shapes, out) |shape, *image| {
            needs = try image.form(device, shape, format, usage, .{});
            if (needs.size > limit) {
                image.memory = try device.allocate(needs, memory_kinds[1], null);
            } else if (!try self.place(image, needs)) {
                total = std.mem.alignForward(u64, total, needs.alignment) + needs.size;
            }
        }
        if (total > 0) {
            try self.blocks.ensureUnusedCapacity(allocator, 1);
            needs.size = total;
            const memory = try device.allocate(needs, memory_kinds[1], null);
            self.blocks.appendAssumeCapacity(.{ .memory = memory, .size = total });
        }
        for (shapes, out) |shape, *image| {
            if (image.memory == null) {
                d.vkGetImageMemoryRequirements(device.handle, image.handle, &needs);
                if (!try self.place(image, needs)) return error.VulkanFailed;
            }
            try image.bind(device, format, shape.array);
        }
    }

    fn place(self: *Target, image: *Image, needs: vk.VkMemoryRequirements) !bool {
        for (self.blocks.items) |*block| {
            image.part = try block.take(needs) orelse continue;
            image.memory = block.memory;
            return true;
        }
        return false;
    }

    fn vacate(self: *Target, image: Image) void {
        const at = image.part orelse return;
        const index = for (self.blocks.items, 0..) |block, n| {
            if (block.memory == image.memory) break n;
        } else return;
        const parts = &self.blocks.items[index].parts;
        const gone = for (parts.items, 0..) |part, n| {
            if (part.at == at) break n;
        } else return;
        _ = parts.orderedRemove(gone);
        if (parts.items.len > 0) return;
        parts.deinit(allocator);
        _ = self.blocks.swapRemove(index);
        self.device.freeMemory(image.memory);
    }

    pub fn hold(self: *Target, count: usize) !void {
        _ = try self.commands();
        try self.slots[self.slot].retired.ensureUnusedCapacity(allocator, count);
    }

    pub fn retire(self: *Target, object: Retired) void {
        if (!self.recording) {
            self.settle();
            return self.destroy(object);
        }
        self.slots[self.slot].retired.appendAssumeCapacity(object);
    }

    pub fn resize(self: *Target, width: u32, height: u32) void {
        const wide = @max(width, 1);
        const high = @max(height, 1);
        if (wide == self.width and high == self.height) return;
        self.width = wide;
        self.height = high;
        self.stale = true;
        self.whole = true;
    }

    pub fn commands(self: *Target) !vk.VkCommandBuffer {
        if (self.recording) return self.slots[self.slot].commands;
        const d = &self.device.d;
        const next = (self.slot + 1) % self.slots.len;
        const slot = &self.slots[next];
        if (!try self.idle(slot, 0)) return error.Busy;
        const shared = slot.lent > 0 and !try self.idle(&self.slots[self.slot], 0);
        const lent = if (shared) slot.lent else 0;
        slot.lent = 0;
        slot.round +%= 1;
        self.slot = next;
        self.release(slot);
        if (self.presentation_queue.old.items.len != 0) self.presentation_queue.collect(self);
        self.collect(self.slot);
        const staging = &slot.staging;
        if (lent == 0 and self.spent(slot, 0, self.now_ns)) staging.destroy(self.device);
        staging.used = lent;
        slot.image_ns = 0;
        slot.passes = 0;
        slot.texels = 0;
        slot.fed = 0;
        slot.rects = 0;
        try checked("vkResetCommandPool", d.vkResetCommandPool(self.device.handle, slot.pool, 0));
        const info = vk.VkCommandBufferBeginInfo{
            .sType = vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = vk.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        try checked("vkBeginCommandBuffer", d.vkBeginCommandBuffer(slot.commands, &info));
        const first: u32 = @intCast(self.slot * 2);
        d.vkCmdResetQueryPool(slot.commands, self.timer, first, 2);
        const top = vk.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT;
        if (self.device.tick > 0) d.vkCmdWriteTimestamp(slot.commands, top, self.timer, first);
        self.recording = true;
        return slot.commands;
    }

    fn spent(self: *const Target, slot: *const Slot, keep: usize, now_ns: u64) bool {
        const staging = slot.staging;
        if (!self.lean) return staging.size > steady_keep and staging.used == 0;
        const untouched = now_ns -% slot.touched >= staging_idle_ns;
        const roomy = staging.size > staging_keep and now_ns -% slot.crowded >= staging_idle_ns;
        return staging.size > keep and (untouched or roomy);
    }

    fn idle(self: *Target, slot: *Slot, timeout: u64) !bool {
        if (!slot.pending) return true;
        const d = &self.device.d;
        const result = d.vkWaitForFences(self.device.handle, 1, &slot.fence, 1, timeout);
        if (result == vk.VK_TIMEOUT) return false;
        try checked("vkWaitForFences", result);
        try checked("vkResetFences", d.vkResetFences(self.device.handle, 1, &slot.fence));
        slot.pending = false;
        return true;
    }

    pub fn mark(self: *const Target) Mark {
        return .{ .slot = self.slot, .round = self.slots[self.slot].round };
    }

    pub fn passed(self: *Target, m: Mark) bool {
        const slot = &self.slots[m.slot];
        if (slot.round != m.round) return true;
        if (self.recording and self.slot == m.slot) return false;
        return self.idle(slot, 0) catch false;
    }

    pub fn tapped(self: *Target) !?*Shot {
        self.whole = self.whole or !self.tapping;
        self.tapping = true;
        if (self.unread == 0) return null;
        const shot = &self.shots[(self.shot + self.shots.len - self.unread) % self.shots.len];
        const slot = &self.slots[shot.slot];
        if (slot.round == shot.round and !try self.idle(slot, 0)) return null;
        self.unread -= 1;
        if (comptime gpu.color_format != vk.VK_FORMAT_B8G8R8A8_UNORM) {
            const pixels = std.mem.bytesAsSlice([4]u8, shot.buffer.bytes[0..shot.bytes]);
            for (pixels) |*pixel| std.mem.swap(u8, &pixel[0], &pixel[2]);
        }
        return shot;
    }

    fn snap(self: *Target, buffer: vk.VkCommandBuffer, count: usize) !*Shot {
        const shot = &self.shots[self.shot];
        if (shot.bytes > 0 and !self.passed(.{ .slot = shot.slot, .round = shot.round })) {
            return error.Busy;
        }
        const size: vk.VkExtent2D = .{ .width = self.canvas.width, .height = self.canvas.height };
        const whole = [1]vk.VkRect2D{.{ .offset = .{ .x = 0, .y = 0 }, .extent = size }};
        const lost = count == 0 or self.unread == self.shots.len;
        const boxes = if (lost) whole[0..] else self.damage[0..count];
        var regions: [damage_limit]vk.VkBufferImageCopy = undefined;
        var bytes: usize = 0;
        for (boxes, regions[0..boxes.len]) |box, *region| {
            const extent = box.extent;
            region.* = .{
                .bufferOffset = bytes,
                .imageSubresource = sublayers(0, 0, 1),
                .imageOffset = .{ .x = box.offset.x, .y = box.offset.y, .z = 0 },
                .imageExtent = .{ .width = extent.width, .height = extent.height, .depth = 1 },
            };
            bytes += @as(usize, extent.width) * extent.height * 4;
        }
        if (shot.buffer.size < bytes) {
            shot.buffer.destroy(self.device);
            const usage = vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
            shot.buffer = try Buffer.create(self.device, bytes, usage, false);
        }
        const d = &self.device.d;
        const canvas = self.canvas.handle;
        const into = shot.buffer.handle;
        const pieces: u32 = @intCast(boxes.len);
        d.vkCmdCopyImageToBuffer(buffer, canvas, source_layout, into, pieces, &regions);
        const readable = vk.VkMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .srcAccessMask = vk.VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask = vk.VK_ACCESS_HOST_READ_BIT,
        };
        const from = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
        const host = vk.VK_PIPELINE_STAGE_HOST_BIT;
        d.vkCmdPipelineBarrier(buffer, from, host, 0, 1, &readable, 0, null, 0, null);
        @memcpy(shot.rects[0..boxes.len], boxes);
        shot.count = boxes.len;
        shot.bytes = bytes;
        shot.slot = self.slot;
        shot.round = self.slots[self.slot].round;
        return shot;
    }

    pub fn reserve(self: *Target, bytes: usize, step: usize) !Span {
        _ = try self.commands();
        const buffer = &self.slots[self.slot].staging;
        var offset = std.mem.alignForwardAnyAlign(usize, buffer.used, step);
        if (offset + bytes > buffer.size) {
            if (try self.borrow(bytes, step)) |span| return span;
            const usage = vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
            const keep: usize = if (self.lean) staging_keep else steady_keep;
            const size = @max(buffer.size * 2, bytes, keep);
            try self.hold(1);
            const larger = try Buffer.create(self.device, size, usage, false);
            self.retire(.{ .buffer = buffer.* });
            buffer.* = larger;
            offset = 0;
        }
        buffer.used = offset + bytes;
        const slot = &self.slots[self.slot];
        slot.touched = self.now_ns;
        if (buffer.used > staging_keep) slot.crowded = self.now_ns;
        return self.stagedSpan(buffer, offset, bytes);
    }

    fn stagedSpan(self: *Target, buffer: *const Buffer, offset: usize, len: usize) Span {
        self.slots[self.slot].fed += len;
        return .{ .buffer = buffer.handle, .offset = offset, .bytes = buffer.bytes + offset };
    }

    fn borrow(self: *Target, bytes: usize, step: usize) !?Span {
        const other = &self.slots[(self.slot + 1) % self.slots.len];
        const buffer = &other.staging;
        const offset = std.mem.alignForwardAnyAlign(usize, other.lent, step);
        if (offset + bytes > buffer.size or !try self.idle(other, 0)) return null;
        other.lent = offset + bytes;
        return self.stagedSpan(buffer, offset, bytes);
    }

    pub fn barrier(
        self: *Target,
        image: vk.VkImage,
        range: vk.VkImageSubresourceRange,
        before: Layout,
        after: Layout,
    ) !void {
        const to = use(after);
        const fresh = before == vk.VK_IMAGE_LAYOUT_UNDEFINED;
        const from: Use = if (fresh) .{ .stage = to.stage, .access = 0 } else use(before);
        const info = vk.VkImageMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .srcAccessMask = from.access,
            .dstAccessMask = to.access,
            .oldLayout = before,
            .newLayout = after,
            .srcQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresourceRange = range,
        };
        const buffer = try self.commands();
        const d = &self.device.d;
        d.vkCmdPipelineBarrier(buffer, from.stage, to.stage, 0, 0, null, 0, null, 1, &info);
    }

    pub fn move(self: *Target, image: *Image, layout: Layout) !void {
        if (image.layout == layout) return;
        const range = subrange(0, image.levels, 0, image.layers);
        try self.barrier(image.handle, range, image.layout, layout);
        image.layout = layout;
    }

    fn abandon(self: *Target) !void {
        if (!self.stale or self.swapchain == null) return;
        const recorded = self.encoded or self.await_image != null;
        self.current = null;
        self.filled = false;
        self.encoded = false;
        if (recorded) try self.send();
    }

    pub fn prepare(self: *Target) !void {
        if (self.device.lost()) return error.DeviceLost;
        if (self.exports.len > 0) {
            self.session.busy = false;
            return;
        }
        if (self.surface == null) return error.SurfaceLost;
        try self.abandon();
        if (self.stale and !try self.rebuild()) return error.Busy;
        if (!self.recording) {
            const next = (self.slot + 1) % self.slots.len;
            if (!try self.idle(&self.slots[next], 0)) return error.Busy;
        }
        self.session.busy = false;
    }

    pub fn begin(self: *Target) !bool {
        if (self.exports.len > 0) return self.claim();
        if (self.surface == null) return false;
        try self.abandon();
        if (self.canvas.width != self.width or self.canvas.height != self.height) {
            try self.hold(1);
            const read = vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
            const usage = attachment | read | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
            const shape: Shape = .{ .width = self.width, .height = self.height };
            const made = try Image.create(self.device, shape, gpu.color_format, usage);
            self.retire(.{ .image = self.canvas });
            self.canvas = made;
            self.whole = true;
        }
        if (self.current) |i| return self.presentation_queue.reuse(self.device, i);
        _ = try self.commands();
        const device = self.device;
        const slot = &self.slots[self.slot];
        self.laps.end(.commands);
        for (0..2) |_| {
            if (self.stale and !try self.rebuild()) return false;
            var index: u32 = 0;
            const acquire = device.d.vkAcquireNextImageKHR;
            const result = acquire(device.handle, self.swapchain, 0, slot.acquired, null, &index);
            if (result == vk.VK_ERROR_OUT_OF_DATE_KHR) {
                self.stale = true;
                continue;
            }
            if (result == vk.VK_NOT_READY or result == vk.VK_TIMEOUT) {
                self.session.busy = true;
                return false;
            }
            if (result == vk.VK_ERROR_SURFACE_LOST_KHR) self.session.detached = true;
            const fine = result == vk.VK_SUCCESS or result == vk.VK_SUBOPTIMAL_KHR;
            if (!fine) {
                _ = gpu.failedOnce("vkAcquireNextImageKHR", result);
                return error.VulkanFailed;
            }
            self.current, self.filled = .{ index, false };
            self.await_image = slot.acquired;
            slot.image_ns = self.frames[index].presented_ns;
            if (!self.history.valid(index)) {
                self.frames[index].layout = vk.VK_IMAGE_LAYOUT_UNDEFINED;
            }
            if (slot.image_ns != 0) self.presentation_queue.acquired(self.mark());
            if (!try self.presentation_queue.reuse(device, index)) return false;
            if (!self.changed()) try self.fill(index);
            return true;
        }
        _ = gpu.failedOnce("vkAcquireNextImageKHR", vk.VK_ERROR_OUT_OF_DATE_KHR);
        return error.VulkanFailed;
    }

    fn claim(self: *Target) !bool {
        if (self.current != null) return true;
        const at = for (self.exports, 0..) |b, index| {
            if (!b.held) break index;
        } else return false;
        const buffer = try self.commands();
        self.canvas = self.exports[at].image;
        self.current = @intCast(at);
        const from = self.previous orelse return true;
        if (from == at or self.whole) return true;
        const written = vk.VkMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .srcAccessMask = vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            .dstAccessMask = vk.VK_ACCESS_TRANSFER_READ_BIT,
        };
        const d = &self.device.d;
        const output = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        const copying = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
        d.vkCmdPipelineBarrier(buffer, output, copying, 0, 1, &written, 0, null, 0, null);
        try self.move(&self.canvas, write_layout);
        const size: vk.VkExtent2D = .{ .width = self.width, .height = self.height };
        const full = [1]vk.VkRect2D{.{ .offset = .{ .x = 0, .y = 0 }, .extent = size }};
        const boxes = if (self.last_whole) full[0..] else self.last[0..self.last_count];
        const source = self.exports[from].image.handle;
        self.copyAreas(buffer, source, general, self.canvas.handle, @ptrCast(boxes));
        return true;
    }

    fn rebuild(self: *Target) !bool {
        const device = self.device;
        const d = &device.d;
        var limits: vk.VkSurfaceCapabilitiesKHR = undefined;
        const capabilities = device.i.vkGetPhysicalDeviceSurfaceCapabilitiesKHR;
        const result = capabilities(device.physical, self.surface, &limits);
        if (result == vk.VK_ERROR_SURFACE_LOST_KHR) {
            self.session.detached = true;
            return error.SurfaceLost;
        }
        try check(result);
        const fixed = limits.currentExtent.width != std.math.maxInt(u32);
        const low = limits.minImageExtent;
        const high = limits.maxImageExtent;
        const size: vk.VkExtent2D = if (fixed) limits.currentExtent else .{
            .width = std.math.clamp(self.width, low.width, high.width),
            .height = std.math.clamp(self.height, low.height, high.height),
        };
        const identity = vk.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
        const upright = limits.supportedTransforms & identity != 0;
        const transform: vk.VkSurfaceTransformFlagBitsKHR =
            if (upright) identity else limits.currentTransform;
        const quarter = vk.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR |
            vk.VK_SURFACE_TRANSFORM_ROTATE_270_BIT_KHR;
        const turned = transform & quarter != 0;
        const extent: vk.VkExtent2D =
            if (turned) .{ .width = size.height, .height = size.width } else size;
        if (extent.width == 0 or extent.height == 0) return false;
        if (comptime system.direct) for (&self.slots) |*slot| {
            if (!try self.idle(slot, 0)) return false;
        };
        var modes: [8]vk.VkPresentModeKHR = @splat(vk.VK_PRESENT_MODE_FIFO_KHR);
        var mode_count: u32 = modes.len;
        const listed = device.i.vkGetPhysicalDeviceSurfacePresentModesKHR;
        _ = listed(device.physical, self.surface, &mode_count, &modes);
        const mailbox: vk.VkPresentModeKHR = vk.VK_PRESENT_MODE_MAILBOX_KHR;
        const found = std.mem.findScalar(vk.VkPresentModeKHR, modes[0..mode_count], mailbox);
        var mode: vk.VkPresentModeKHR = vk.VK_PRESENT_MODE_FIFO_KHR;
        if (self.mailbox and found != null) mode = mailbox;
        var least = limits.minImageCount;
        var each = vk.VkSurfacePresentModeKHR{
            .sType = vk.VK_STRUCTURE_TYPE_SURFACE_PRESENT_MODE_KHR,
            .presentMode = mode,
        };
        if (if (self.modal) device.capabilities else null) |query| {
            const surface_info = vk.VkPhysicalDeviceSurfaceInfo2KHR{
                .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SURFACE_INFO_2_KHR,
                .pNext = &each,
                .surface = self.surface,
            };
            var surface_limits = vk.VkSurfaceCapabilities2KHR{
                .sType = vk.VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_2_KHR,
            };
            const answer = query(device.physical, &surface_info, &surface_limits);
            if (answer == vk.VK_SUCCESS) least = surface_limits.surfaceCapabilities.minImageCount;
        }
        var wanted = @max(self.images, least);
        if (limits.maxImageCount != 0) wanted = @min(wanted, limits.maxImageCount);
        const chosen = vk.VkSwapchainPresentModesCreateInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_MODES_CREATE_INFO_KHR,
            .presentModeCount = 1,
            .pPresentModes = &mode,
        };
        const premultiplied = vk.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR;
        const blended = limits.supportedCompositeAlpha & premultiplied != 0;
        self.blended = blended;
        const old = self.swapchain;
        const info = vk.VkSwapchainCreateInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .pNext = if (self.modal and device.capabilities != null) &chosen else null,
            .surface = self.surface,
            .minImageCount = wanted,
            .imageFormat = gpu.color_format,
            .imageColorSpace = vk.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
            .imageExtent = extent,
            .imageArrayLayers = 1,
            .imageUsage = attachment | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
            .imageSharingMode = vk.VK_SHARING_MODE_EXCLUSIVE,
            .preTransform = transform,
            .compositeAlpha = if (blended) premultiplied else vk.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
            .presentMode = mode,
            .clipped = @intFromBool(!preserve),
            .oldSwapchain = old,
        };
        try self.presentation_queue.reserve(self);
        var swapchain: vk.VkSwapchainKHR = null;
        const made = d.vkCreateSwapchainKHR(device.handle, &info, null, &swapchain);
        self.presentation_queue.retire(self);
        self.destroyFrames();
        self.history.count = 0;
        if (made == vk.VK_ERROR_SURFACE_LOST_KHR) self.session.detached = true;
        try check(made);
        self.swapchain = swapchain;
        var count: u32 = 0;
        try check(d.vkGetSwapchainImagesKHR(device.handle, swapchain, &count, null));
        const handles = try allocator.alloc(vk.VkImage, count);
        defer allocator.free(handles);
        try check(d.vkGetSwapchainImagesKHR(device.handle, swapchain, &count, handles.ptr));
        const frames = try allocator.alloc(Image, count);
        const finished = allocator.alloc(vk.VkSemaphore, count) catch |failure| {
            allocator.free(frames);
            return failure;
        };
        @memset(finished, null);
        self.frames = frames;
        self.finished = finished;
        for (frames, handles[0..count]) |*image, handle| {
            image.* = .{ .handle = handle, .width = extent.width, .height = extent.height };
        }
        for (finished) |*semaphore| {
            try check(d.vkCreateSemaphore(device.handle, &semaphore_info, null, semaphore));
        }
        const w = @min(self.width, extent.width);
        const h = @min(self.height, extent.height);
        try self.presentation_queue.start(device, count);
        self.history.reset(count, w, h);
        self.actual_mailbox = mode == mailbox;
        self.session.generation +%= 1;
        self.stale = false;
        return true;
    }

    pub fn draw(
        self: *Target,
        color: *Image,
        clear: ?[4]f32,
        area: vk.VkRect2D,
    ) !vk.VkCommandBuffer {
        const device = self.device;
        const buffer = try self.commands();
        try self.move(color, vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
        const op: vk.VkAttachmentLoadOp = if (clear != null)
            vk.VK_ATTACHMENT_LOAD_OP_CLEAR
        else
            vk.VK_ATTACHMENT_LOAD_OP_LOAD;
        const color_info = vk.VkRenderingAttachmentInfo{
            .sType = vk.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = color.view,
            .imageLayout = vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = op,
            .storeOp = vk.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = .{ .float32 = clear orelse @splat(0) } },
        };
        const info = vk.VkRenderingInfo{
            .sType = vk.VK_STRUCTURE_TYPE_RENDERING_INFO,
            .renderArea = area,
            .layerCount = 1,
            .colorAttachmentCount = 1,
            .pColorAttachments = &color_info,
        };
        device.d.vkCmdBeginRendering(buffer, &info);
        const viewport = vk.VkViewport{
            .x = 0,
            .y = 0,
            .width = @floatFromInt(color.width),
            .height = @floatFromInt(color.height),
            .minDepth = 0,
            .maxDepth = 1,
        };
        device.d.vkCmdSetViewport(buffer, 0, 1, &viewport);
        device.d.vkCmdSetScissor(buffer, 0, 1, &area);
        const slot = &self.slots[self.slot];
        slot.passes += 1;
        slot.texels += @as(u64, area.extent.width) * area.extent.height;
        self.rendering = true;
        return buffer;
    }

    pub fn drawn(self: *Target) void {
        if (!self.rendering) return;
        self.device.d.vkCmdEndRendering(self.slots[self.slot].commands);
        self.rendering = false;
    }

    pub fn send(self: *Target) !void {
        if (!self.recording) return;
        const device = self.device;
        const d = &device.d;
        const slot = &self.slots[self.slot];
        self.drawn();
        const bottom = vk.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT;
        const last: u32 = @intCast(self.slot * 2 + 1);
        slot.timed = device.tick > 0;
        if (slot.timed) d.vkCmdWriteTimestamp(slot.commands, bottom, self.timer, last);
        self.recording = false;
        errdefer {
            device.invalidate();
            slot.timed = false;
            self.await_image = null;
            self.current = null;
            self.whole = true;
            self.stale = true;
        }
        try checked("vkEndCommandBuffer", d.vkEndCommandBuffer(slot.commands));
        const stage: vk.VkPipelineStageFlags = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
        const at = self.current orelse 0;
        const shown = self.current != null and self.encoded;
        const handed = self.exports.len > 0 and self.canvas.layout == general;
        const signal = if (shown) &self.finished[at] else if (handed) &self.signal else null;
        const info = vk.VkSubmitInfo{
            .sType = vk.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .waitSemaphoreCount = @intFromBool(self.await_image != null),
            .pWaitSemaphores = &self.await_image,
            .pWaitDstStageMask = &stage,
            .commandBufferCount = 1,
            .pCommandBuffers = &slot.commands,
            .signalSemaphoreCount = @intFromBool(signal != null),
            .pSignalSemaphores = signal,
        };
        self.session.metrics.staged_bytes += slot.fed;
        self.session.metrics.raster_pixels += slot.texels;
        self.laps.end(.draw);
        slot.sent_ns = clock();
        try checked("vkQueueSubmit", d.vkQueueSubmit(device.queue, 1, &info, slot.fence));
        self.laps.end(.submit);
        self.await_image = null;
        self.filled = self.filled or shown;
        self.encoded = false;
        slot.pending = true;
    }

    fn collect(self: *Target, index: usize) void {
        const slot = &self.slots[index];
        if (!slot.timed) return;
        var stamps: [2]u64 = .{ 0, 0 };
        const first: u32 = @intCast(index * 2);
        const results = self.device.d.vkGetQueryPoolResults;
        const flags = vk.VK_QUERY_RESULT_64_BIT;
        const size = @sizeOf([2]u64);
        const done = results(self.device.handle, self.timer, first, 2, size, &stamps, 8, flags);
        if (done != vk.VK_SUCCESS) return;
        slot.timed = false;
        const spent_ns = self.device.spanNs(stamps[0], stamps[1]);
        self.gpu_ns +|= std.math.lossyCast(u64, spent_ns);
        if (self.device.zero[1] == 0) return;
        const began_us = self.device.sinceUs(stamps[0], slot.sent_ns);
        const ended_us = self.device.sinceUs(stamps[1], slot.sent_ns);
        if (ended_us <= behind_us and ended_us - began_us <= late_us) return;
        const line = "gpu sent at {d} ns: began {d}, ended {d} us after it, {d} passes, " ++
            "{d} px, {d} KiB in, its image presented before at {d} ns, shown as {d} rects";
        const kib = slot.fed >> 10;
        const work = .{ slot.passes, slot.texels, kib, slot.image_ns, slot.rects };
        log.info(line, .{ slot.sent_ns, began_us, ended_us } ++ work);
    }

    pub fn elapsed(self: *Target) u64 {
        for (0..self.slots.len) |index| self.collect(index);
        const sum = self.gpu_ns;
        self.gpu_ns = 0;
        return sum;
    }

    fn hand(self: *Target, index: u32, count: usize) !?*Shot {
        try self.move(&self.canvas, source_layout);
        const buffer = try self.commands();
        const shot = if (self.tapping) try self.snap(buffer, count) else null;
        try self.move(&self.canvas, general);
        self.slots[self.slot].rects = @max(count, 1);
        try self.send();
        exporting.shut(self.fence);
        self.fence = -1;
        self.fence = exporting.fence(self.device, self.signal) catch |failure| {
            self.session.detached = true;
            return failure;
        };
        self.last_whole = count == 0;
        self.last_count = count;
        @memcpy(self.last[0..count], self.damage[0..count]);
        self.exports[index].image = self.canvas;
        self.exports[index].held = true;
        self.canvas = .{};
        self.current = null;
        self.previous = index;
        self.shown = @intCast(index);
        return shot;
    }

    fn accepted(self: *Target, shot: ?*Shot) void {
        self.whole = false;
        self.damaged = 0;
        if (shot) |taken| {
            taken.ns = clock();
            self.shot = (self.shot + 1) % self.shots.len;
            self.unread = @min(self.unread + 1, self.shots.len);
        }
    }

    fn copyAreas(
        self: *Target,
        buffer: vk.VkCommandBuffer,
        src: vk.VkImage,
        layout: Layout,
        dst: vk.VkImage,
        boxes: []const zui.Box,
    ) void {
        if (boxes.len == 0) return;
        const d = &self.device.d;
        const layers = sublayers(0, 0, 1);
        var regions: [damage_limit]vk.VkImageCopy = undefined;
        for (boxes, regions[0..boxes.len]) |box, *part| {
            const corner: vk.VkOffset3D = .{ .x = box.x, .y = box.y, .z = 0 };
            part.* = .{
                .srcSubresource = layers,
                .srcOffset = corner,
                .dstSubresource = layers,
                .dstOffset = corner,
                .extent = .{ .width = box.w, .height = box.h, .depth = 1 },
            };
        }
        const count: u32 = @intCast(boxes.len);
        d.vkCmdCopyImage(buffer, src, layout, dst, write_layout, count, &regions);
        self.session.metrics.copied_pixels += presentation.area(boxes);
    }

    fn fill(self: *Target, index: u32) !void {
        const image = &self.frames[index];
        const buffer = try self.commands();
        if (self.filled) {
            const slot = &self.slots[self.slot];
            std.mem.swap(vk.VkSemaphore, &self.finished[index], &slot.acquired);
            self.await_image = slot.acquired;
            self.filled = false;
        }
        try self.move(&self.canvas, source_layout);
        const options = self.session.options;
        const w = @min(self.canvas.width, image.width);
        const h = @min(self.canvas.height, image.height);
        const full = zui.Box{ .x = 0, .y = 0, .w = w, .h = h };
        const tracked = self.history.count > 0;
        const partial = tracked and options.partial_copy and preserve and
            self.width == image.width and self.height == image.height;
        const patch = self.history.plan(index, partial);
        const boxes = if (tracked) patch.boxes() else &[_]zui.Box{full};
        self.session.metrics.fallback = patch.reason;
        if (boxes.len > 0) {
            try self.move(image, write_layout);
            if (image.width > w or image.height > h) {
                const range = subrange(0, 1, 0, 1);
                const value: vk.VkClearColorValue = .{ .float32 = @splat(0) };
                const clear = self.device.d.vkCmdClearColorImage;
                clear(buffer, image.handle, write_layout, &value, 1, &range);
                try self.barrier(image.handle, range, write_layout, write_layout);
            }
            self.copyAreas(buffer, self.canvas.handle, source_layout, image.handle, boxes);
            try self.move(image, vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
        }
        self.encoded = true;
    }

    pub fn present(self: *Target) !void {
        const device = self.device;
        const index = self.current orelse return self.send();
        self.drawn();
        var rects: [damage_limit]vk.VkRectLayerKHR = undefined;
        const count = if (self.whole or self.fresh) 0 else self.damaged;
        const overrun = self.tapping and self.unread == self.shots.len;
        if (overrun) std.mem.swap(Shot, &self.shots[self.shot], &self.overrun);
        errdefer {
            if (overrun) std.mem.swap(Shot, &self.shots[self.shot], &self.overrun);
            self.whole = true;
            self.session.metrics.fallback = .failed;
        }
        const refresh = self.fresh;
        self.fresh = false;
        if (self.exports.len > 0) return self.accepted(try self.hand(index, count));
        const tracked = self.history.count > 0;
        const damage: []const zui.Box = @ptrCast(self.damage[0..self.damaged]);
        if (tracked) self.history.record(self.whole, damage);
        errdefer if (tracked) self.history.finish(index, false);
        const changes = if (tracked) self.history.pending.boxes() else damage;
        const whole = self.whole or refresh or (tracked and self.history.pending.whole);
        const hints: []const zui.Box = if (!device.present_regions or whole) &.{} else changes;
        for (hints, rects[0..hints.len]) |box, *shown| {
            shown.* = .{
                .offset = .{ .x = box.x, .y = box.y },
                .extent = .{ .width = box.w, .height = box.h },
                .layer = 0,
            };
        }
        const ready = !self.tapping and !self.changed();
        const ahead = ready and self.filled;
        if (!ahead and !(ready and self.encoded)) try self.fill(index);
        const shot = if (self.tapping) try self.snap(try self.commands(), count) else null;
        self.slots[self.slot].rects = @max(count, 1);
        if (!ahead) try self.send();
        self.current = null;
        const region = vk.VkPresentRegionKHR{
            .rectangleCount = @intCast(hints.len),
            .pRectangles = &rects,
        };
        const regions = vk.VkPresentRegionsKHR{
            .sType = vk.VK_STRUCTURE_TYPE_PRESENT_REGIONS_KHR,
            .swapchainCount = 1,
            .pRegions = &region,
        };
        const info = vk.VkPresentInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
            .pNext = if (hints.len > 0) &regions else null,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &self.finished[index],
            .swapchainCount = 1,
            .pSwapchains = &self.swapchain,
            .pImageIndices = &index,
        };
        const size = &self.frames[index];
        const m = &self.session.metrics;
        m.changed_pixels = presentation.area(changes);
        m.present_pixels = common.pixels(hints, size.width, size.height);
        const result = self.presentation_queue.offer(device, index, info);
        if (result != vk.VK_SUCCESS and result != vk.VK_SUBOPTIMAL_KHR) {
            self.stale = true;
            self.session.detached = result == vk.VK_ERROR_SURFACE_LOST_KHR;
            try checked("vkQueuePresentKHR", result);
        }
        if (result == vk.VK_SUBOPTIMAL_KHR and system.rebuild_suboptimal) self.stale = true;
        if (tracked) self.history.finish(index, true);
        self.accepted(shot);
        self.frames[index].presented_ns = clock();
        device.measure(self.frames[index].presented_ns);
    }
};

const general = vk.VK_IMAGE_LAYOUT_GENERAL;

pub const boxOf = areas.boxOf;

pub fn regionOf(b: zui.Region) vk.VkRect2D {
    return .{
        .offset = .{ .x = b.x, .y = b.y },
        .extent = .{ .width = @intCast(b.w), .height = @intCast(b.h) },
    };
}

pub fn clock() u64 {
    const io = std.Io.Threaded.global_single_threaded.io();
    return @intCast(std.Io.Clock.awake.now(io).nanoseconds);
}

pub fn subrange(level: usize, levels: u32, layer: u32, layers: u32) vk.VkImageSubresourceRange {
    return .{
        .aspectMask = color_aspect,
        .baseMipLevel = @intCast(level),
        .levelCount = levels,
        .baseArrayLayer = layer,
        .layerCount = layers,
    };
}

pub fn sublayers(level: usize, layer: u32, layers: u32) vk.VkImageSubresourceLayers {
    return .{
        .aspectMask = color_aspect,
        .mipLevel = @intCast(level),
        .baseArrayLayer = layer,
        .layerCount = layers,
    };
}

const Use = struct { stage: vk.VkPipelineStageFlags, access: vk.VkAccessFlags };

fn use(layout: Layout) Use {
    return switch (layout) {
        vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR => .{
            .stage = vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .access = 0,
        },
        write_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .access = vk.VK_ACCESS_TRANSFER_WRITE_BIT,
        },
        source_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .access = vk.VK_ACCESS_TRANSFER_READ_BIT,
        },
        read_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
            .access = vk.VK_ACCESS_SHADER_READ_BIT,
        },
        vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL => .{
            .stage = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            .access = color_access,
        },
        else => .{ .stage = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, .access = 0 },
    };
}

var offsets: [2]u64 = .{ 0, 0 };

fn copied(
    _: vk.VkCommandBuffer,
    _: vk.VkImage,
    _: vk.VkImageLayout,
    _: vk.VkBuffer,
    count: u32,
    regions: [*c]const vk.VkBufferImageCopy,
) callconv(.c) void {
    for (regions[0..count], offsets[0..count]) |region, *offset| offset.* = region.bufferOffset;
}

fn fenced(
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

test "a tap packs each damage rectangle row by row and a full ring taps the whole canvas" {
    var device: Device = undefined;
    device.d.vkCmdCopyImageToBuffer = &copied;
    device.d.vkCmdPipelineBarrier = &fenced;
    var target: Target = .{ .device = &device, .width = 8, .height = 4, .whole = false };
    target.canvas = .{ .width = 8, .height = 4 };
    for (&target.shots) |*shot| shot.buffer.size = 1 << 10;
    target.damage[0] = .{ .offset = .{ .x = 1, .y = 1 }, .extent = .{ .width = 2, .height = 2 } };
    target.damage[1] = .{ .offset = .{ .x = 4, .y = 0 }, .extent = .{ .width = 3, .height = 1 } };
    const shot = try target.snap(null, 2);
    try std.testing.expectEqual(2, shot.count);
    try std.testing.expectEqual(28, shot.bytes);
    try std.testing.expectEqual([2]u64{ 0, 16 }, offsets);
    target.unread = target.shots.len;
    const whole = try target.snap(null, 2);
    try std.testing.expectEqual(1, whole.count);
    try std.testing.expectEqual(128, whole.bytes);
    try std.testing.expectEqual(8, whole.rects[0].extent.width);
}

test "GPU time adds a frame whose counter wrapped and nothing for stamps that run backwards" {
    const Pool = struct {
        var stamps: [2]u64 = undefined;

        fn results(
            _: vk.VkDevice,
            _: vk.VkQueryPool,
            _: u32,
            _: u32,
            _: usize,
            out: ?*anyopaque,
            _: vk.VkDeviceSize,
            _: vk.VkQueryResultFlags,
        ) callconv(.c) vk.VkResult {
            @as(*[2]u64, @ptrCast(@alignCast(out.?))).* = stamps;
            return vk.VK_SUCCESS;
        }
    };
    var device: Device = undefined;
    device.handle = null;
    device.tick = 52;
    device.spare_bits = 28;
    device.zero = .{ 0, 0 };
    device.d.vkGetQueryPoolResults = &Pool.results;
    var target: Target = .{ .device = &device, .width = 8, .height = 8 };
    const top = 1 << 36;
    const cases = [_]struct { [2]u64, u64 }{ .{ .{ top - 4, 6 }, 520 }, .{ .{ 9, 5 }, 0 } };
    for (cases) |case| {
        Pool.stamps, const wanted_ns = case;
        target.slots[0].timed = true;
        try std.testing.expectEqual(wanted_ns, target.elapsed());
    }
}

test "rebuild takes a fixed surface extent, clamps a free one and skips a zero one" {
    const Fake = struct {
        var limits = std.mem.zeroes(vk.VkSurfaceCapabilitiesKHR);
        var extent: vk.VkExtent2D = .{ .width = 0, .height = 0 };
        var created: usize = 0;
        var request: [2]u32 = .{ 0, 0 };
        fn capabilities(
            _: vk.VkPhysicalDevice,
            _: vk.VkSurfaceKHR,
            out: [*c]vk.VkSurfaceCapabilitiesKHR,
        ) callconv(.c) vk.VkResult {
            out.* = limits;
            return vk.VK_SUCCESS;
        }
        fn modes(
            _: vk.VkPhysicalDevice,
            _: vk.VkSurfaceKHR,
            count: [*c]u32,
            _: [*c]vk.VkPresentModeKHR,
        ) callconv(.c) vk.VkResult {
            count.* = 1;
            return vk.VK_SUCCESS;
        }
        fn fewest(
            _: vk.VkPhysicalDevice,
            info: [*c]const vk.VkPhysicalDeviceSurfaceInfo2KHR,
            out: [*c]vk.VkSurfaceCapabilities2KHR,
        ) callconv(.c) vk.VkResult {
            const each: *const vk.VkSurfacePresentModeKHR = @ptrCast(@alignCast(info.*.pNext));
            const fifo = each.presentMode == vk.VK_PRESENT_MODE_FIFO_KHR;
            out.*.surfaceCapabilities.minImageCount = if (fifo) 2 else 4;
            return vk.VK_SUCCESS;
        }
        fn create(
            _: vk.VkDevice,
            info: [*c]const vk.VkSwapchainCreateInfoKHR,
            _: [*c]const vk.VkAllocationCallbacks,
            _: [*c]vk.VkSwapchainKHR,
        ) callconv(.c) vk.VkResult {
            extent = info.*.imageExtent;
            request = .{ info.*.minImageCount, @intCast(info.*.presentMode) };
            created += 1;
            return vk.VK_ERROR_INITIALIZATION_FAILED;
        }
    };
    var device: Device = undefined;
    device.i.vkGetPhysicalDeviceSurfaceCapabilitiesKHR = &Fake.capabilities;
    device.i.vkGetPhysicalDeviceSurfacePresentModesKHR = &Fake.modes;
    device.d.vkCreateSwapchainKHR = &Fake.create;
    device.capabilities = null;
    var target: Target = .{ .device = &device, .width = 800, .height = 600, .recording = true };
    defer target.slots[0].retired.deinit(allocator);
    Fake.limits.currentExtent = .{ .width = 640, .height = 480 };
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual(vk.VkExtent2D{ .width = 640, .height = 480 }, Fake.extent);
    Fake.limits.minImageCount = 4;
    Fake.limits.maxImageCount = 5;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual([2]u32{ 4, vk.VK_PRESENT_MODE_FIFO_KHR }, Fake.request);
    device.capabilities = &Fake.fewest;
    target.mailbox = true;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual([2]u32{ 4, vk.VK_PRESENT_MODE_FIFO_KHR }, Fake.request);
    target.modal = true;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual([2]u32{ 2, vk.VK_PRESENT_MODE_FIFO_KHR }, Fake.request);
    target.images = 9;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual(5, Fake.request[0]);
    const free = std.math.maxInt(u32);
    Fake.limits.currentExtent = .{ .width = free, .height = free };
    Fake.limits.minImageExtent = .{ .width = 1, .height = 1 };
    Fake.limits.maxImageExtent = .{ .width = 700, .height = 4096 };
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual(vk.VkExtent2D{ .width = 700, .height = 600 }, Fake.extent);
    Fake.limits.currentExtent = .{ .width = 0, .height = 0 };
    try std.testing.expectEqual(false, try target.rebuild());
    try std.testing.expectEqual(6, Fake.created);
}

test "a staging buffer goes 2 s after its last use, a large one 2 s after its last large use" {
    const second = std.time.ns_per_s;
    var target: Target = .{ .device = undefined, .width = 8, .height = 8 };
    var slot: Slot = .{ .touched = 10 * second, .crowded = 9 * second };
    slot.staging.size = staging_keep;
    try std.testing.expect(!target.spent(&slot, 0, 11 * second + second / 2));
    try std.testing.expect(target.spent(&slot, 0, 12 * second));
    try std.testing.expect(!target.spent(&slot, staging_keep, forever));
    slot.staging.size = 4 * staging_keep;
    try std.testing.expect(target.spent(&slot, 0, 11 * second));
    slot.crowded = 10 * second;
    try std.testing.expect(!target.spent(&slot, 0, 11 * second));
}

test "a full staging buffer takes the room of the other slot while that slot is idle" {
    var device: gpu.Device = undefined;
    var target: Target = .{ .device = &device, .width = 8, .height = 8, .recording = true };
    var rooms: [2][64]u8 = undefined;
    for (&target.slots, &rooms) |*slot, *room| {
        slot.staging = .{ .size = room.len, .bytes = room };
    }
    const first = try target.reserve(56, 16);
    const second = try target.reserve(40, 16);
    const third = try target.reserve(16, 16);
    try std.testing.expectEqual(@as([*]u8, &rooms[0]), first.bytes);
    try std.testing.expectEqual(@as([*]u8, &rooms[1]), second.bytes);
    try std.testing.expectEqual(48, third.offset);
    try std.testing.expectEqual(64, target.slots[1].lent);
    try std.testing.expectEqual(112, target.slots[0].fed);
    try std.testing.expectEqual(0, target.slots[1].fed);
}

test "a target of an owned canvas keeps its staging up to 4 MiB and the rest while used" {
    var device: gpu.Device = undefined;
    var target: Target = .{ .device = &device, .width = 8, .height = 8, .lean = false };
    target.now_ns = 60 * std.time.ns_per_s;
    var slot: Slot = .{};
    slot.staging.size = steady_keep;
    try std.testing.expect(!target.spent(&slot, 0, forever));
    slot.staging.size = steady_keep + 1;
    try std.testing.expect(target.spent(&slot, 0, target.now_ns));
    slot.staging.used = 1;
    try std.testing.expect(!target.spent(&slot, 0, forever));
    target.lean = true;
    slot.staging.size = staging_keep;
    try std.testing.expect(target.spent(&slot, 0, target.now_ns));
}
