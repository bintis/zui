// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const vk = @import("vulkan");
const Io = std.Io;
const Target = @typeInfo(@FieldType(zui.Canvas, "target")).pointer.child;
const Shot = @typeInfo(@FieldType(Target, "shots")).array.child;
const Buffer = @FieldType(Shot, "buffer");
const Device = @typeInfo(@FieldType(Target, "device")).pointer.child;
const Calls = @FieldType(Device, "d");
const Rect = vk.VkRectLayerKHR;
const Str = []const u8;
const alloc = std.heap.c_allocator;
const color = vk.VK_IMAGE_ASPECT_COLOR_BIT;
const present_layout = vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
const read_layout = vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
const transfer = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;

var running: ?*Proof = null;

pub const Proof = struct {
    target: *Target,
    original: Calls,
    io: Io,
    file: Io.File,
    swap: Buffer,
    canvas: Buffer,
    previous: []u8,
    first: bool = true,
    live: bool = false,
    snapshots: usize = 0,
    requests: usize = 0,
    frame: usize = 0,
    generation: u32 = 0,
    rejected: bool = false,
    copied: u64 = 0,
    pieces: usize = 0,
    hints: [128]Rect = undefined,
    hinted: usize = 0,
    called: bool = false,
    presented: usize = 0,
    invalid: bool = false,

    pub fn open(cv: *zui.Canvas, io: Io, path: Str) !*Proof {
        const t = cv.target;
        if (running != null or t.swapchain != null) return error.NotIsolated;
        const name = try std.fmt.allocPrint(alloc, "{s}.window", .{path});
        defer alloc.free(name);
        const output = try Io.Dir.cwd().createFile(io, name, .{});
        errdefer output.close(io);
        const names = "scene,round,tick,swapchain,index,images,copies,copied_px,hints,hint_px," ++
            "outside_hint,swap,canvas,tap\n";
        try output.writeStreamingAll(io, names);
        const size = @as(usize, cv.size.width) * cv.size.height * 4;
        var swap = try Buffer.create(t.device, size, vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT, false);
        errdefer swap.destroy(t.device);
        var canvas = try Buffer.create(t.device, size, vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT, false);
        errdefer canvas.destroy(t.device);
        const bytes = try alloc.alloc(u8, size);
        errdefer alloc.free(bytes);
        const p = try alloc.create(Proof);
        p.* = .{
            .target = t,
            .original = t.device.d,
            .io = io,
            .file = output,
            .swap = swap,
            .canvas = canvas,
            .previous = bytes,
        };
        running = p;
        const d = &t.device.d;
        d.vkCreateSwapchainKHR = create;
        d.vkCmdCopyImageToBuffer = watch;
        d.vkCmdCopyImage = count;
        d.vkQueuePresentKHR = present;
        return p;
    }

    pub fn close(p: *Proof) void {
        const dev = p.target.device;
        dev.d = p.original;
        running = null;
        _ = dev.d.vkDeviceWaitIdle(dev.handle);
        p.canvas.destroy(dev);
        p.swap.destroy(dev);
        alloc.free(p.previous);
        p.file.close(p.io);
        alloc.destroy(p);
    }

    fn outside(p: *Proof, current: []const u8, width: u32, height: u32) !u64 {
        if (p.hinted == 0) return 0;
        if (p.first) return error.InitialHint;
        var bad: u64 = 0;
        for (0..height) |y| {
            const base = y * width * 4;
            const old = p.previous[base..][0 .. width * 4];
            const new = current[base..][0 .. width * 4];
            if (std.mem.eql(u8, old, new)) continue;
            var left: usize = 0;
            while (left < width) {
                var stop: usize = width;
                var skip: usize = left;
                for (p.hints[0..p.hinted]) |item| {
                    const row: u32 = @intCast(item.offset.y);
                    if (y < row or y >= row + item.extent.height) continue;
                    const col: u32 = @intCast(item.offset.x);
                    if (col > left) stop = @min(stop, col) else {
                        skip = @max(skip, col + item.extent.width);
                    }
                }
                if (skip > left) {
                    left = skip;
                    continue;
                }
                const range = new[left * 4 .. stop * 4];
                if (!std.mem.eql(u8, old[left * 4 .. stop * 4], range)) {
                    for (left..stop) |x| {
                        const a = old[4 * x ..][0..4].*;
                        const b = new[4 * x ..][0..4].*;
                        bad += @intFromBool(!std.meta.eql(a, b));
                    }
                }
                left = stop;
            }
        }
        return bad;
    }

    pub fn confirm(scene: Str, round: u32, tick: u32, tap: []const u8) !void {
        const p = running orelse return error.NoSurfaceCheck;
        if (!p.live) return error.UnreadableWindow;
        if (p.rejected) return error.Unaccepted;
        if (p.invalid or !p.called or p.snapshots != p.requests + 1) return error.NoWindowRead;
        if (p.frame != p.presented) return error.WrongImage;
        const w = p.target.width;
        const h = p.target.height;
        const n = @as(usize, w) * h * 4;
        if (n != tap.len or n > p.previous.len) return error.UnexpectedSize;
        const from = p.canvas.bytes[0..n];
        const to = p.swap.bytes[0..n];
        const hash = std.hash.Wyhash.hash;
        var hints: u64 = if (p.hinted == 0) @as(u64, w) * h else 0;
        for (p.hints[0..p.hinted]) |box| {
            if (box.layer != 0 or box.offset.x < 0 or box.offset.y < 0) return error.BadHint;
            const dx: u32 = @intCast(box.offset.x);
            const dy: u32 = @intCast(box.offset.y);
            if (dx +| box.extent.width > w or dy +| box.extent.height > h) return error.BadHint;
            hints += @as(u64, box.extent.width) * box.extent.height;
        }
        const missed = try p.outside(to, w, h);
        var buf: [512]u8 = undefined;
        const row = "{s},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{x},{x},{x}\n";
        const line = try std.fmt.bufPrint(&buf, row, .{
            scene,         round,        tick,     p.generation, p.frame, p.target.frames.len,
            p.pieces,      p.copied,     p.hinted, hints,        missed,  hash(0, to),
            hash(0, from), hash(0, tap),
        });
        try p.file.writeStreamingAll(p.io, line);
        if (!std.mem.eql(u8, from, to)) return error.IncompleteWindow;
        if (!std.mem.eql(u8, from, tap)) return error.IncompleteTap;
        if (missed != 0) return error.IncompleteHint;
        @memcpy(p.previous[0..n], to);
        p.first = false;
        p.called = false;
        p.requests += 1;
        p.copied = 0;
        p.pieces = 0;
        p.hinted = 0;
    }
};

fn create(
    device: vk.VkDevice,
    original: [*c]const vk.VkSwapchainCreateInfoKHR,
    callbacks: [*c]const vk.VkAllocationCallbacks,
    out: [*c]vk.VkSwapchainKHR,
) callconv(.c) vk.VkResult {
    const p = running.?;
    const dev = p.target.device;
    var info = original.*;
    const caps = dev.i.vkGetPhysicalDeviceSurfaceCapabilitiesKHR;
    var surface: vk.VkSurfaceCapabilitiesKHR = undefined;
    const result = caps(dev.physical, info.surface, &surface);
    const src = vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    p.live = result == vk.VK_SUCCESS and surface.supportedUsageFlags & src != 0;
    if (info.imageFormat != vk.VK_FORMAT_B8G8R8A8_UNORM) p.live = false;
    if (p.live) info.imageUsage |= src;
    const status = p.original.vkCreateSwapchainKHR(device, &info, callbacks, out);
    if (status == vk.VK_SUCCESS) {
        p.first = true;
        p.generation += 1;
    }
    return status;
}

fn count(
    cmd: vk.VkCommandBuffer,
    from: vk.VkImage,
    before: vk.VkImageLayout,
    to: vk.VkImage,
    after: vk.VkImageLayout,
    total: u32,
    list: [*c]const vk.VkImageCopy,
) callconv(.c) void {
    const p = running.?;
    p.original.vkCmdCopyImage(cmd, from, before, to, after, total, list);
    const t = p.target;
    const index = t.current orelse return;
    if (from != t.canvas.handle or to != t.frames[index].handle) return;
    for (list[0..total]) |box| {
        p.copied += @as(u64, box.extent.width) * box.extent.height;
        p.pieces += 1;
    }
}

fn watch(
    cmd: vk.VkCommandBuffer,
    from: vk.VkImage,
    layout: vk.VkImageLayout,
    into: vk.VkBuffer,
    total: u32,
    list: [*c]const vk.VkBufferImageCopy,
) callconv(.c) void {
    const p = running.?;
    const copy = p.original.vkCmdCopyImageToBuffer;
    copy(cmd, from, layout, into, total, list);
    const t = p.target;
    if (from != t.canvas.handle or !p.live) return;
    const index = t.current orelse return;
    const image = t.frames[index];
    if (image.width != t.width or image.height != t.height or image.layout != present_layout) {
        p.invalid = true;
        return;
    }
    if (@as(usize, image.width) * image.height * 4 > p.previous.len) {
        p.invalid = true;
        return;
    }
    const whole = vk.VkBufferImageCopy{
        .imageSubresource = .{ .aspectMask = color, .layerCount = 1 },
        .imageExtent = .{ .width = image.width, .height = image.height, .depth = 1 },
    };
    const barrier = p.original.vkCmdPipelineBarrier;
    var change = vk.VkImageMemoryBarrier{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = vk.VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask = vk.VK_ACCESS_TRANSFER_READ_BIT,
        .srcQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
        .oldLayout = present_layout,
        .newLayout = read_layout,
        .image = image.handle,
        .subresourceRange = .{ .aspectMask = color, .levelCount = 1, .layerCount = 1 },
    };
    const all = vk.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
    barrier(cmd, all, transfer, 0, 0, null, 0, null, 1, &change);
    copy(cmd, image.handle, read_layout, p.swap.handle, 1, &whole);
    copy(cmd, from, layout, p.canvas.handle, 1, &whole);
    change.srcAccessMask = vk.VK_ACCESS_TRANSFER_READ_BIT;
    change.dstAccessMask = 0;
    change.oldLayout = read_layout;
    change.newLayout = present_layout;
    barrier(cmd, transfer, all, 0, 0, null, 0, null, 1, &change);
    p.frame = index;
    p.snapshots += 1;
}

fn present(queue: vk.VkQueue, info: [*c]const vk.VkPresentInfoKHR) callconv(.c) vk.VkResult {
    const p = running.?;
    if (info.*.swapchainCount != 1 or p.called) p.invalid = true;
    p.called = true;
    p.presented = info.*.pImageIndices[0];
    var next: ?*const anyopaque = info.*.pNext;
    const Link = extern struct { kind: vk.VkStructureType, next: ?*const anyopaque };
    while (next) |opaque_ptr| {
        const header: *const Link = @ptrCast(@alignCast(opaque_ptr));
        if (header.kind == vk.VK_STRUCTURE_TYPE_PRESENT_REGIONS_KHR) {
            const regions: *const vk.VkPresentRegionsKHR = @ptrCast(@alignCast(opaque_ptr));
            const item = regions.pRegions[0];
            if (item.rectangleCount > p.hints.len) {
                p.invalid = true;
            } else if (item.rectangleCount > 0) {
                p.hinted = item.rectangleCount;
                @memcpy(p.hints[0..p.hinted], item.pRectangles[0..p.hinted]);
            }
        }
        next = header.next;
    }
    const result = p.original.vkQueuePresentKHR(queue, info);
    if (result != vk.VK_SUCCESS and result != vk.VK_SUBOPTIMAL_KHR) p.rejected = true;
    return result;
}
