// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const targets = @import("../../gpu/target.zig");
const Device = @import("../../gpu/device.zig").Device;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;

var next: u32 = 0;
var copies: [targets.damage_limit]vk.VkImageCopy = undefined;
var count: u32 = 0;
var hints: u32 = 0;
var previous: vk.VkImageLayout = vk.VK_IMAGE_LAYOUT_UNDEFINED;
var waits: u32 = 0;
var signals: u32 = 0;

fn acquire(
    _: vk.VkDevice,
    _: vk.VkSwapchainKHR,
    _: u64,
    _: vk.VkSemaphore,
    _: vk.VkFence,
    index: [*c]u32,
) callconv(.c) vk.VkResult {
    index.* = next;
    return vk.VK_SUCCESS;
}

fn copy(
    _: vk.VkCommandBuffer,
    _: vk.VkImage,
    _: vk.VkImageLayout,
    _: vk.VkImage,
    _: vk.VkImageLayout,
    n: u32,
    parts: [*c]const vk.VkImageCopy,
) callconv(.c) void {
    count = n;
    @memcpy(copies[0..n], parts[0..n]);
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
    n: u32,
    changes: [*c]const vk.VkImageMemoryBarrier,
) callconv(.c) void {
    for (changes[0..n]) |change| {
        if (change.newLayout == targets.write_layout) previous = change.oldLayout;
    }
}

fn stamp(
    _: vk.VkCommandBuffer,
    _: vk.VkPipelineStageFlags,
    _: vk.VkQueryPool,
    _: u32,
) callconv(.c) void {}

fn end(_: vk.VkCommandBuffer) callconv(.c) vk.VkResult {
    return vk.VK_SUCCESS;
}

fn submit(
    _: vk.VkQueue,
    _: u32,
    info: [*c]const vk.VkSubmitInfo,
    _: vk.VkFence,
) callconv(.c) vk.VkResult {
    waits = info.*.waitSemaphoreCount;
    signals = info.*.signalSemaphoreCount;
    return vk.VK_SUCCESS;
}

fn present(_: vk.VkQueue, info: [*c]const vk.VkPresentInfoKHR) callconv(.c) vk.VkResult {
    hints = 0;
    if (info.*.pNext) |raw| {
        const regions: *const vk.VkPresentRegionsKHR = @ptrCast(@alignCast(raw));
        hints = regions.pRegions.*.rectangleCount;
    }
    return vk.VK_SUCCESS;
}

fn surface(
    _: vk.VkPhysicalDevice,
    _: vk.VkSurfaceKHR,
    limits: [*c]vk.VkSurfaceCapabilitiesKHR,
) callconv(.c) vk.VkResult {
    limits.* = std.mem.zeroes(vk.VkSurfaceCapabilitiesKHR);
    return vk.VK_SUCCESS;
}

const Window = struct {
    device: Device,
    frames: [3]targets.Image,
    finished: [3]vk.VkSemaphore,
    t: targets.Target,

    fn setup(self: *Window) void {
        const d = &self.device;
        d.d.vkAcquireNextImageKHR = acquire;
        d.d.vkCmdCopyImage = copy;
        d.d.vkCmdPipelineBarrier = barrier;
        d.d.vkCmdWriteTimestamp = stamp;
        d.d.vkEndCommandBuffer = end;
        d.d.vkQueueSubmit = submit;
        d.d.vkQueuePresentKHR = present;
        d.i.vkGetPhysicalDeviceSurfaceCapabilitiesKHR = surface;
        d.present_regions = true;
        d.calibrate = null;
        self.frames = @splat(.{ .width = 640, .height = 360 });
        self.finished = @splat(@ptrFromInt(8));
        self.t = .{
            .device = d,
            .width = 640,
            .height = 360,
            .surface = @ptrFromInt(8),
            .swapchain = @ptrFromInt(8),
            .stale = false,
            .canvas = .{ .width = 640, .height = 360, .layout = targets.source_layout },
            .frames = &self.frames,
            .finished = &self.finished,
        };
        self.t.slots[0].acquired = @ptrFromInt(16);
        self.t.history.reset(3, 640, 360);
    }

    fn update(self: *Window, image: u32, x: i32) !void {
        const t = &self.t;
        next = image;
        count = 0;
        t.session.metrics = .{};
        t.slots[0].pending = false;
        t.recording = true;
        if (x > 0) t.addDamage(.{ x, 20, x + 5, 24 });
        try expect(try t.begin());
        try t.present();
        try equal(1, waits);
        try equal(1, signals);
    }
};

test "repair copies use the previous layout and stay independent of present hints" {
    if (!targets.preserve) return error.SkipZigTest;
    var win: Window = undefined;
    win.setup();
    const t = &win.t;
    for (0..3) |i| {
        try win.update(@intCast(i), 0);
        try equal(640 * 360, t.session.metrics.copied_pixels);
    }
    try win.update(0, 100);
    try equal(20, t.session.metrics.copied_pixels);
    try win.update(2, 200);
    try win.update(0, 300);
    try expect(previous == vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
    try equal(2, count);
    try equal(1, hints);
    try equal(300, copies[0].srcOffset.x);
    try equal(200, copies[1].dstOffset.x);
    try equal(40, t.session.metrics.copied_pixels);
    try equal(20, t.session.metrics.present_pixels);
    win.device.present_regions = false;
    try win.update(1, 400);
    try equal(4, count);
    try equal(0, hints);
    try equal(80, t.session.metrics.copied_pixels);
    try equal(640 * 360, t.session.metrics.present_pixels);
    t.session.options.partial_copy = false;
    try win.update(1, 500);
    try equal(640 * 360, t.session.metrics.copied_pixels);
}

test "resize consumes an acquired semaphore without presenting into the retired generation" {
    var win: Window = undefined;
    win.setup();
    const t = &win.t;
    next = 0;
    t.recording = true;
    t.whole = false;
    try expect(try t.begin());
    try expect(t.encoded);
    t.resize(320, 180);
    try std.testing.expectError(error.Busy, t.prepare());
    try expect(t.whole and t.stale and t.current == null and t.await_image == null);
    try equal(1, waits);
    try equal(0, signals);
}
