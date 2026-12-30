// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const gpu = @import("zui_core").device;
const targets = @import("target.zig");
const Device = gpu.Device;
const allocator = std.heap.c_allocator;
const most = 2;

const Ticket = struct {
    fence: vk.VkFence = null,
    pending: bool = false,

    fn complete(self: *Ticket, d: *Device, timeout: u64) !bool {
        if (!self.pending) return true;
        const result = d.d.vkWaitForFences(d.handle, 1, &self.fence, 1, timeout);
        if (result == vk.VK_TIMEOUT) return false;
        try gpu.checked("vkWaitForFences", result);
        self.pending = false;
        return true;
    }
};

const Requests = struct {
    tickets: []Ticket = &.{},
    queued: bool = false,

    fn completed(self: *Requests, d: *Device, timeout: u64) bool {
        for (self.tickets) |*ticket| {
            if (!(ticket.complete(d, timeout) catch false)) return false;
        }
        return true;
    }

    fn destroy(self: *Requests, d: *Device) void {
        for (self.tickets) |ticket| d.d.vkDestroyFence(d.handle, ticket.fence, null);
        allocator.free(self.tickets);
        self.* = .{};
    }

    fn legacy(self: Requests) bool {
        return self.queued and self.tickets.len == 0;
    }
};

const Retired = struct {
    handle: vk.VkSwapchainKHR,
    semaphores: []vk.VkSemaphore,
    requests: Requests,
    last: targets.Mark,
    replacement: ?targets.Mark = null,

    fn ready(self: *Retired, t: *targets.Target) bool {
        if (self.requests.legacy()) {
            const proof = self.replacement orelse return false;
            if (!t.passed(proof)) return false;
        }
        if (!t.passed(self.last)) return false;
        return self.requests.completed(t.device, 0);
    }

    fn destroy(self: *Retired, d: *Device) void {
        self.requests.destroy(d);
        for (self.semaphores) |s| d.d.vkDestroySemaphore(d.handle, s, null);
        allocator.free(self.semaphores);
        d.d.vkDestroySwapchainKHR(d.handle, self.handle, null);
    }
};

pub const Queue = struct {
    active: Requests = .{},
    old: std.ArrayList(Retired) = .empty,

    pub fn start(self: *Queue, d: *Device, count: usize) !void {
        if (d.capabilities == null) return;
        const info = vk.VkFenceCreateInfo{ .sType = vk.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
        self.active.tickets = try allocator.alloc(Ticket, count);
        @memset(self.active.tickets, .{});
        for (self.active.tickets) |*ticket| {
            try gpu.check(d.d.vkCreateFence(d.handle, &info, null, &ticket.fence));
        }
    }

    pub fn collect(self: *Queue, t: *targets.Target) void {
        var i: usize = 0;
        while (i < self.old.items.len) {
            const retired = &self.old.items[i];
            if (!retired.ready(t)) {
                i += 1;
                continue;
            }
            retired.destroy(t.device);
            _ = self.old.swapRemove(i);
        }
    }

    pub fn reserve(self: *Queue, t: *targets.Target) !void {
        if (t.swapchain == null) return;
        self.collect(t);
        try self.old.ensureUnusedCapacity(allocator, 1);
    }

    pub fn retire(self: *Queue, t: *targets.Target) void {
        if (t.swapchain == null) return;
        for (self.old.items[0..self.old.items.len -| most]) |*r| {
            if (r.replacement == null) r.replacement = t.mark();
        }
        self.old.appendAssumeCapacity(.{
            .handle = t.swapchain,
            .semaphores = t.finished,
            .requests = self.active,
            .last = t.mark(),
        });
        self.active = .{};
        t.finished = &.{};
        t.swapchain = null;
    }

    pub fn acquired(self: *Queue, mark: targets.Mark) void {
        if (self.active.tickets.len != 0) return;
        for (self.old.items) |*r| {
            if (r.replacement == null) r.replacement = mark;
        }
    }

    pub fn reuse(self: *Queue, d: *Device, index: usize) !bool {
        if (self.active.tickets.len == 0) return true;
        const ticket = &self.active.tickets[index];
        if (!ticket.pending) return true;
        if (!try ticket.complete(d, 0)) return false;
        try gpu.checked("vkResetFences", d.d.vkResetFences(d.handle, 1, &ticket.fence));
        return true;
    }

    pub fn offer(
        self: *Queue,
        d: *Device,
        index: usize,
        source: vk.VkPresentInfoKHR,
    ) vk.VkResult {
        var info = source;
        const fences = self.active.tickets;
        const modern = fences.len != 0;
        const completion = vk.VkSwapchainPresentFenceInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_FENCE_INFO_KHR,
            .pNext = info.pNext,
            .swapchainCount = 1,
            .pFences = if (modern) &fences[index].fence else null,
        };
        if (modern) info.pNext = &completion;
        const result = d.d.vkQueuePresentKHR(d.queue, &info);
        const failed = result == vk.VK_ERROR_OUT_OF_HOST_MEMORY or
            result == vk.VK_ERROR_OUT_OF_DEVICE_MEMORY or result == vk.VK_ERROR_DEVICE_LOST;
        if (!failed) {
            self.active.queued = true;
            if (modern) fences[index].pending = true;
        }
        return result;
    }

    pub fn close(self: *Queue, d: *Device) void {
        const forever = std.math.maxInt(u64);
        var drain = self.active.legacy() or !self.active.completed(d, forever);
        for (self.old.items) |*r| {
            if (r.requests.legacy() or !r.requests.completed(d, forever)) drain = true;
        }
        if (drain) _ = d.d.vkDeviceWaitIdle(d.handle);
        for (self.old.items) |*r| r.destroy(d);
        self.old.deinit(allocator);
        self.active.destroy(d);
        self.* = .{};
    }
};

test "legacy retirement uses completion of a later acquisition on a replacement swapchain" {
    var t = targets.Target{ .device = undefined, .width = 8, .height = 8 };
    var held = Retired{
        .handle = null,
        .semaphores = &.{},
        .requests = .{ .queued = true },
        .last = t.mark(),
    };
    try std.testing.expect(!held.ready(&t));
    t.slot = 1;
    t.recording = true;
    held.replacement = t.mark();
    try std.testing.expect(!held.ready(&t));
    t.recording = false;
    try std.testing.expect(held.ready(&t));
}

test "a resize burst leaves two swapchains that wait for a later acquisition" {
    var t = targets.Target{ .device = undefined, .width = 8, .height = 8 };
    var queue = Queue{};
    defer queue.old.deinit(allocator);
    try queue.old.ensureUnusedCapacity(allocator, 5);
    for (1..6) |id| {
        t.swapchain = @ptrFromInt(id * 8);
        queue.active.queued = true;
        queue.retire(&t);
    }
    for (queue.old.items, 0..) |r, at| {
        try std.testing.expectEqual(at < 2, r.replacement != null);
    }
}

test "presentation fences stay pending on outdated frames but not on enqueue failure" {
    const Probe = struct {
        var available = false;
        var reset_count: usize = 0;
        var code: vk.VkResult = vk.VK_ERROR_OUT_OF_DATE_KHR;

        fn present(_: vk.VkQueue, info: [*c]const vk.VkPresentInfoKHR) callconv(.c) vk.VkResult {
            const link: *const vk.VkSwapchainPresentFenceInfoKHR =
                @ptrCast(@alignCast(info.*.pNext.?));
            std.debug.assert(link.pFences[0] != null and link.pNext != null);
            return code;
        }

        fn wait(
            _: vk.VkDevice,
            _: u32,
            _: [*c]const vk.VkFence,
            _: vk.VkBool32,
            timeout: u64,
        ) callconv(.c) vk.VkResult {
            std.debug.assert(timeout == 0);
            return if (available) vk.VK_SUCCESS else vk.VK_TIMEOUT;
        }

        fn reset(_: vk.VkDevice, _: u32, _: [*c]const vk.VkFence) callconv(.c) vk.VkResult {
            reset_count += 1;
            return vk.VK_SUCCESS;
        }
    };
    var d: Device = undefined;
    d.d.vkQueuePresentKHR = Probe.present;
    d.d.vkWaitForFences = Probe.wait;
    d.d.vkResetFences = Probe.reset;
    var events = [_]Ticket{.{ .fence = @ptrFromInt(16) }};
    var queue = Queue{ .active = .{ .tickets = &events } };
    const info = vk.VkPresentInfoKHR{
        .sType = vk.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
        .pNext = @ptrFromInt(8),
    };
    _ = queue.offer(&d, 0, info);
    try std.testing.expect(!try queue.reuse(&d, 0));
    try std.testing.expectEqual(0, Probe.reset_count);
    Probe.available = true;
    try std.testing.expect(try queue.reuse(&d, 0));
    try std.testing.expectEqual(1, Probe.reset_count);
    Probe.code = vk.VK_ERROR_OUT_OF_HOST_MEMORY;
    _ = queue.offer(&d, 0, info);
    try std.testing.expect(try queue.reuse(&d, 0));
    try std.testing.expectEqual(1, Probe.reset_count);
}
