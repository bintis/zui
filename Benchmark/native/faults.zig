// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const vk = @import("vulkan");
const signals = @import("signals.zig");
const now = signals.now;
const build = signals.build;
const submit = signals.submit;
const read = signals.read;
const Io = std.Io;
const Target = @typeInfo(@FieldType(zui.Canvas, "target")).pointer.child;
const Device = @typeInfo(@FieldType(Target, "device")).pointer.child;
const Calls = @FieldType(Device, "d");
const ns = std.time.ns_per_s;
const black = signals.black;

const Action = enum { idle, busy, timeout, outdated, suboptimal, rejected, surface, lost };

var saved: Calls = undefined;
var pending: Action = .idle;
var seen: Action = .idle;
var offered: u32 = 0;

var attached: *Target = undefined;
var complete = false;

fn copy(
    cmd: vk.VkCommandBuffer,
    from: vk.VkImage,
    before: vk.VkImageLayout,
    to: vk.VkImage,
    after: vk.VkImageLayout,
    total: u32,
    list: [*c]const vk.VkImageCopy,
) callconv(.c) void {
    saved.vkCmdCopyImage(cmd, from, before, to, after, total, list);
    const index = attached.current orelse return;
    const image = attached.frames[index];
    if (from != attached.canvas.handle or to != image.handle) return;
    for (list[0..total]) |piece| {
        if (piece.dstOffset.x != 0 or piece.dstOffset.y != 0) continue;
        if (piece.srcOffset.x != 0 or piece.srcOffset.y != 0) continue;
        const size = piece.extent;
        if (size.width == image.width and size.height == image.height) complete = true;
    }
}

fn take() void {
    seen = pending;
    pending = .idle;
}

fn acquire(
    device: vk.VkDevice,
    chain: vk.VkSwapchainKHR,
    wait: u64,
    event: vk.VkSemaphore,
    fence: vk.VkFence,
    index: [*c]u32,
) callconv(.c) vk.VkResult {
    const code: vk.VkResult = switch (pending) {
        .busy => vk.VK_NOT_READY,
        .timeout => vk.VK_TIMEOUT,
        .outdated => vk.VK_ERROR_OUT_OF_DATE_KHR,
        .lost => vk.VK_ERROR_DEVICE_LOST,
        else => return saved.vkAcquireNextImageKHR(device, chain, wait, event, fence, index),
    };
    take();
    return code;
}

fn present(queue: vk.VkQueue, info: [*c]const vk.VkPresentInfoKHR) callconv(.c) vk.VkResult {
    const result = saved.vkQueuePresentKHR(queue, info);
    offered += 1;
    if (result != vk.VK_SUCCESS and result != vk.VK_SUBOPTIMAL_KHR) return result;
    const code: vk.VkResult = switch (pending) {
        .suboptimal => vk.VK_SUBOPTIMAL_KHR,
        .rejected => vk.VK_ERROR_OUT_OF_DATE_KHR,
        .surface => vk.VK_ERROR_SURFACE_LOST_KHR,
        else => return result,
    };
    take();
    return code;
}

fn state(cv: *zui.Canvas) []const u8 {
    if (comptime @hasDecl(zui.Canvas, "status")) return @tagName(cv.status().state);
    return "unverified";
}

fn inspect(host: anytype, out: anytype, order: u32, action: Action, data: []u8) !bool {
    const cv = host.canvas;
    build(cv, order);
    complete = false;
    pending = action;
    seen = .idle;
    offered = 0;
    const time = (@as(u64, order) + 1) * ns;
    const start = now(out.io);
    var sample = cv.frame(time, black);
    while (seen == .idle and !sample.drawn and sample.more) {
        if (now(out.io) - start > 5 * ns) return error.SignalTimeout;
        try host.pump();
        try Io.sleep(out.io, .fromMicroseconds(500), .awake);
        sample = cv.frame(time, black);
    }
    if (seen != action) return error.SignalMissed;
    const report = state(cv);
    const queued = cv.target.unread;
    const row = "signal,{s},{d},{d},{d},{d},{d},{s}";
    try out.send(row, .{
        @tagName(action), @intFromBool(sample.drawn), @intFromBool(sample.more),
        offered,          queued,                     sample.rects.len,
        report,
    });
    const ready = sample.drawn;
    const step = sample.more;
    const can_rebind = action == .surface;
    if (action == .lost) {
        if (ready or queued != 0 or step) return false;
        if (comptime @hasDecl(zui.Canvas, "status")) {
            if (!std.mem.eql(u8, report, "lost")) return false;
        }
        return true;
    }
    if (action == .surface or action == .rejected) {
        const bad = ready or queued > 0;
        if (queued != 0) try read(host, out.io, order, data, false);
        if (can_rebind) {
            cv.detach();
            try cv.attach(host.surface);
        }
        const waiting = try submit(host, out.io, order);
        try out.send("resume,{s},{d},{d},{d}", .{
            @tagName(action), @intFromBool(waiting.drawn), waiting.rects.len, offered,
        });
        if (waiting.drawn) try read(host, out.io, order, data, true);
        if (!waiting.drawn) {
            cv.damage(.{ .w = 5000, .h = 5000 });
            const forced = try submit(host, out.io, order);
            if (!forced.drawn) return error.NoRecovery;
            try read(host, out.io, order, data, true);
        }
        return !bad and waiting.drawn and waiting.rects.len == 0;
    }
    if (action == .busy or action == .timeout) {
        if (ready or !step or offered != 0 or queued != 0) return false;
    }
    const frame = if (ready) sample else try submit(host, out.io, order);
    if (!frame.drawn) return error.ChangedStatus;
    if (action == .outdated) {
        try out.send("rebuild,{d},{d}", .{ frame.rects.len, @intFromBool(complete) });
        if (!complete) return error.MissingFullCopy;
    }
    try read(host, out.io, order, data, false);
    return true;
}

pub fn run(host: anytype, out: anytype) !void {
    const cv = host.canvas;
    saved = cv.target.device.d;
    attached = cv.target;
    defer cv.target.device.d = saved;
    defer pending = .idle;
    const n = @as(usize, host.size.width) * host.size.height * 4;
    const data = try std.heap.c_allocator.alloc(u8, n);
    defer std.heap.c_allocator.free(data);
    @memset(data, 0);
    _ = try cv.tapped();
    build(cv, 0);
    const first = try submit(host, out.io, 0);
    if (!first.drawn or first.rects.len > 0) return error.InitialFrame;
    try read(host, out.io, 0, data, true);
    cv.target.device.d.vkCmdCopyImage = copy;
    cv.target.device.d.vkAcquireNextImageKHR = acquire;
    cv.target.device.d.vkQueuePresentKHR = present;
    const actions = [_]Action{
        .busy, .timeout, .outdated, .suboptimal, .rejected, .surface, .lost,
    };
    var failed: usize = 0;
    for (actions, 1..) |test_case, index| {
        const ok = try inspect(host, out, @intCast(index), test_case, data);
        try out.send("case,{s},{d}", .{ @tagName(test_case), @intFromBool(ok) });
        if (!ok) failed += 1;
    }
    if (failed != 0) return error.NotRecovered;
}
