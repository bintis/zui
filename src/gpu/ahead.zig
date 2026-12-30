// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const log = std.log.scoped(.zui);
const vk = @import("vulkan");
const gpu = @import("device.zig");
const targets = @import("target.zig");
const clock = targets.clock;
const Image = targets.Image;
const Lap = targets.Lap;
const Slot = targets.Slot;
const Target = targets.Target;

const windows_images = 3;
const ready = switch (builtin.os.tag) {
    .linux => !builtin.abi.isAndroid(),
    .windows => true,
    else => false,
};

pub const Pace = struct {
    vacant: vk.VkFence = null,
    asked: bool = false,
    vacancy: [2]bool = .{ true, true },
    image: ?u32 = null,
    waits: bool = false,
    taken: u64 = 0,
    behind: bool = false,
};

pub const Course = struct {
    jobs: u32 = 0,
    began_us: i64 = 0,
    ended_us: i64 = 0,
    seen_us: i64 = 0,
    behind: u32 = 0,
};

pub const Laps = struct {
    from: u64 = 0,
    began: @Vector(4, u64) = @splat(0),
    ns: [std.enums.values(Lap).len]u64 = @splat(0),

    fn usage() @Vector(4, u64) {
        if (builtin.os.tag != .linux) return @splat(0);
        var held: linux.rusage = undefined;
        const done = linux.errno(linux.getrusage(linux.rusage.THREAD, &held)) == .SUCCESS;
        if (!done) return @splat(0);
        const pages: u64 = @intCast(held.minflt + held.majflt);
        const seconds: i64 = held.utime.sec + held.stime.sec;
        const micros = seconds * std.time.us_per_s + held.utime.usec + held.stime.usec;
        return .{ pages, @intCast(held.nvcsw), @intCast(held.nivcsw), @intCast(micros) };
    }

    pub fn start(laps: *Laps) void {
        laps.* = .{ .began = usage(), .from = clock() };
    }

    pub fn end(laps: *Laps, lap: Lap) void {
        const at = clock();
        laps.ns[@backingInt(lap)] += at -| laps.from;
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
            "submit, present, after it {any} us, {d} pages in, {d} sleeps, " ++
            "{d} times put off the CPU, {d} us of CPU";
        const spent = usage() -| laps.began;
        log.info(line, .{ laps.from -| all, us, spent[0], spent[1], spent[2], spent[3] });
    }
};

pub fn fresh(t: *const Target, slot: *Slot) void {
    if (t.await_image == null) slot.image_ns, slot.pace.vacancy[0] = .{ 0, true };
}

fn vacated(t: *Target, slot: *Slot) !bool {
    var one: Slot = .{ .fence = slot.pace.vacant, .pending = slot.pace.asked };
    defer slot.pace.asked = one.pending;
    return t.idle(&one, 0);
}

pub fn begin(t: *Target) !bool {
    if (t.stale) t.current = null;
    if (t.current != null and t.filled) return true;
    _ = try t.commands();
    if (t.current == null and t.await_image != null) {
        try t.send();
        _ = try t.commands();
    }
    t.laps.end(.commands);
    for (0..2) |_| {
        if (t.current == null) {
            if (t.stale and !try t.rebuild()) return false;
            const taken = try take(t, &t.slots[t.slot]);
            if (t.stale) continue;
            if (!taken) return false;
        }
        if (!t.changed()) try t.fill(t.current.?);
        return true;
    }
    _ = gpu.failedOnce("vkAcquireNextImageKHR", vk.VK_ERROR_OUT_OF_DATE_KHR);
    return error.VulkanFailed;
}

fn take(t: *Target, slot: *Slot) !bool {
    const device = t.device;
    const pace = &slot.pace;
    const watched = gpu.Trace.on and try vacated(t, slot);
    const vacant = if (watched) pace.vacant else null;
    var index: u32 = 0;
    const acquire = device.d.vkAcquireNextImageKHR;
    const result = acquire(device.handle, t.swapchain, 0, slot.acquired, vacant, &index);
    t.stale = result == vk.VK_ERROR_OUT_OF_DATE_KHR;
    const none = result == vk.VK_NOT_READY or result == vk.VK_TIMEOUT;
    if (t.stale or none) return false;
    const fine = result == vk.VK_SUCCESS or result == vk.VK_SUBOPTIMAL_KHR;
    if (!fine) {
        _ = gpu.failedOnce("vkAcquireNextImageKHR", result);
        return error.VulkanFailed;
    }
    t.current, t.filled = .{ index, false };
    t.await_image = slot.acquired;
    slot.image_ns = t.frames[index].presented_ns;
    pace.asked = pace.asked or watched;
    if (watched) pace.vacancy[0] = vacated(t, slot) catch false;
    t.frames[index].layout = vk.VK_IMAGE_LAYOUT_UNDEFINED;
    return true;
}

pub fn takeNext(t: *Target) void {
    if (comptime !ready) return;
    const held = t.current != null or t.await_image != null or t.exports.len > 0;
    if (held or t.stale or t.recording) return;
    const next = &t.slots[(t.slot + 1) % t.slots.len];
    if (t.idle(next, 0) catch false) _ = take(t, next) catch false;
}

pub fn modeOf(t: *const Target, offered: []const vk.VkPresentModeKHR) vk.VkPresentModeKHR {
    const Mode = vk.VkPresentModeKHR;
    const mailbox: Mode = vk.VK_PRESENT_MODE_MAILBOX_KHR;
    const immediate: Mode = vk.VK_PRESENT_MODE_IMMEDIATE_KHR;
    const find = std.mem.findScalar;
    if ((t.mailbox or t.free) and find(Mode, offered, mailbox) != null) return mailbox;
    if (t.free and find(Mode, offered, immediate) != null) return immediate;
    return vk.VK_PRESENT_MODE_FIFO_KHR;
}

pub fn imagesOf(t: *const Target, mode: vk.VkPresentModeKHR, least: u32) u32 {
    const wanted = if (mode == vk.VK_PRESENT_MODE_FIFO_KHR) least else least + t.spare;
    return if (builtin.os.tag == .windows) @max(wanted, windows_images) else wanted;
}

pub fn sending(t: *Target, slot: *Slot) void {
    const pace = &slot.pace;
    const other = &t.slots[(t.slot + 1) % t.slots.len];
    pace.behind = !(t.idle(other, 0) catch false);
    if (!gpu.Trace.on) return;
    pace.vacancy[1] = vacated(t, slot) catch false;
    pace.image, pace.waits = .{ t.current, t.await_image != null };
    pace.taken = gpu.Trace.taken.swap(0, .monotonic) >> 10;
}

pub fn report(t: *Target, slot: *const Slot, began_us: i64, ended_us: i64) void {
    const pace = &slot.pace;
    const course = &t.course;
    course.jobs += 1;
    course.began_us += began_us;
    course.ended_us += ended_us;
    course.seen_us += @intCast((clock() -| slot.sent_ns) / std.time.ns_per_us);
    course.behind += @intFromBool(pace.behind);
    if (ended_us <= targets.behind_us and ended_us - began_us <= targets.late_us) return;
    const line = "gpu sent at {d} ns: began {d}, ended {d} us after it, {d} passes, " ++
        "{d} px, {d} KiB in, its image presented before at {d} ns, shown as {d} rects, " ++
        "sent behind an own job {}";
    const kib = slot.fed >> 10;
    const work = .{ slot.passes, slot.texels, kib, slot.image_ns, slot.rects, pace.behind };
    log.info(line, .{ slot.sent_ns, began_us, ended_us } ++ work);
    if (!gpu.Trace.on) return;
    const more = "its image {?d}: free at the acquire {} and at the send {}, the submit " ++
        "waits for it {}, {d} KiB of GPU memory taken since the send before";
    log.info(more, .{ pace.image, pace.vacancy[0], pace.vacancy[1], pace.waits, pace.taken });
}

pub fn collect(t: *Target) void {
    for (&t.slots, 0..) |*slot, index| {
        if (slot.timed and (t.idle(slot, 0) catch false)) t.collect(index);
    }
}

test "the free mode takes mailbox, then immediate; a paced target never takes immediate" {
    const fifo: vk.VkPresentModeKHR = vk.VK_PRESENT_MODE_FIFO_KHR;
    const mailbox: vk.VkPresentModeKHR = vk.VK_PRESENT_MODE_MAILBOX_KHR;
    const immediate: vk.VkPresentModeKHR = vk.VK_PRESENT_MODE_IMMEDIATE_KHR;
    var target: Target = .{ .device = undefined, .width = 8, .height = 8, .mailbox = true };
    try std.testing.expectEqual(mailbox, modeOf(&target, &.{ fifo, immediate, mailbox }));
    try std.testing.expectEqual(fifo, modeOf(&target, &.{ immediate, fifo }));
    target.free = true;
    try std.testing.expectEqual(mailbox, modeOf(&target, &.{ fifo, immediate, mailbox }));
    try std.testing.expectEqual(immediate, modeOf(&target, &.{ fifo, immediate }));
    try std.testing.expectEqual(fifo, modeOf(&target, &.{fifo}));
}

test "a target asks its spare images only for a present mode without a queue" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var target: Target = .{ .device = undefined, .width = 8, .height = 8, .spare = 1 };
    try std.testing.expectEqual(2, imagesOf(&target, vk.VK_PRESENT_MODE_FIFO_KHR, 2));
    try std.testing.expectEqual(5, imagesOf(&target, vk.VK_PRESENT_MODE_MAILBOX_KHR, 4));
    target.spare = 0;
    try std.testing.expectEqual(4, imagesOf(&target, vk.VK_PRESENT_MODE_MAILBOX_KHR, 4));
}

test "the image of the next frame is taken one time after a present and its wait goes to its slot" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const Fake = struct {
        var taken: u32 = 0;

        fn acquire(
            _: vk.VkDevice,
            _: vk.VkSwapchainKHR,
            _: u64,
            _: vk.VkSemaphore,
            _: vk.VkFence,
            index: [*c]u32,
        ) callconv(.c) vk.VkResult {
            taken += 1;
            index.* = 0;
            return if (taken == 1) vk.VK_NOT_READY else vk.VK_SUCCESS;
        }
        fn wait(
            _: vk.VkDevice,
            _: u32,
            _: [*c]const vk.VkFence,
            _: vk.VkBool32,
            _: u64,
        ) callconv(.c) vk.VkResult {
            return vk.VK_TIMEOUT;
        }
    };
    var device: gpu.Device = undefined;
    device.d.vkAcquireNextImageKHR = &Fake.acquire;
    device.d.vkWaitForFences = &Fake.wait;
    var frames = [_]Image{.{ .layout = vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR }};
    var target: Target = .{ .device = &device, .width = 8, .height = 8, .stale = false };
    target.frames = &frames;
    target.slots[1].acquired = @ptrFromInt(8);
    takeNext(&target);
    try std.testing.expect(target.current == null and target.await_image == null);
    for (0..2) |_| takeNext(&target);
    try std.testing.expectEqual(2, Fake.taken);
    try std.testing.expectEqual(0, target.current.?);
    try std.testing.expectEqual(target.slots[1].acquired, target.await_image);
    try std.testing.expect(!target.recording and !target.filled);
    try std.testing.expect(frames[0].layout == vk.VK_IMAGE_LAYOUT_UNDEFINED);
    target.current, target.await_image = .{ null, null };
    target.slots[1].pending = true;
    takeNext(&target);
    try std.testing.expectEqual(2, Fake.taken);
}

test "the GPU time of a job is read one time, after the job ended" {
    const Fake = struct {
        var ended: vk.VkResult = vk.VK_TIMEOUT;
        var reads: u32 = 0;

        fn wait(
            _: vk.VkDevice,
            _: u32,
            _: [*c]const vk.VkFence,
            _: vk.VkBool32,
            _: u64,
        ) callconv(.c) vk.VkResult {
            return ended;
        }
        fn reset(_: vk.VkDevice, _: u32, _: [*c]const vk.VkFence) callconv(.c) vk.VkResult {
            return vk.VK_SUCCESS;
        }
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
            const stamps: *[2]u64 = @ptrCast(@alignCast(out.?));
            stamps.* = .{ 5, 12 };
            reads += 1;
            return vk.VK_SUCCESS;
        }
    };
    var device: gpu.Device = undefined;
    device.tick = 1;
    device.zero = .{ 0, 0 };
    device.d.vkWaitForFences = &Fake.wait;
    device.d.vkResetFences = &Fake.reset;
    device.d.vkGetQueryPoolResults = &Fake.results;
    var target: Target = .{ .device = &device, .width = 8, .height = 8 };
    target.slots[1].pending = true;
    target.slots[1].timed = true;
    try std.testing.expectEqual(0, target.elapsed());
    try std.testing.expectEqual(0, Fake.reads);
    Fake.ended = vk.VK_SUCCESS;
    try std.testing.expectEqual(7, target.elapsed());
    try std.testing.expectEqual(0, target.elapsed());
    try std.testing.expectEqual(1, Fake.reads);
}
