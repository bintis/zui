// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const vk = @import("vulkan");
const gpu = @import("gpu/device.zig");
const targets = @import("gpu/target.zig");
const Canvas = @import("canvas.zig").Canvas;

pub fn vulkan(c: *const Canvas) zui.Vulkan {
    const d = c.target.device;
    const get = d.library.lookup(gpu.Pfn("GetInstanceProcAddr"), "vkGetInstanceProcAddr");
    return .{
        .get = @ptrCast(get),
        .instance = d.instance,
        .physical = d.physical,
        .device = d.handle,
        .queue = d.queue,
        .family = d.family,
        .format = gpu.color_format,
        .indirect = d.indirect,
    };
}

pub fn under(c: *Canvas, world: zui.World) !void {
    const t = c.target;
    const buffer = try t.commands();
    try t.move(&t.canvas, vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    world.draw(world.context, .{
        .commands = buffer,
        .view = t.canvas.view,
        .width = t.canvas.width,
        .height = t.canvas.height,
        .slot = @intCast(t.slot),
    });
}

var staged: ?zui.Stage = null;

fn stagedWorld(_: *anyopaque, given: zui.Stage) void {
    staged = given;
}

test "a world draws on the canvas image in the slot of the frame" {
    var device: gpu.Device = undefined;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 6 };
    target.recording = true;
    target.slot = 1;
    const layout = vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    target.canvas = .{ .width = 8, .height = 6, .layout = layout };
    var c: Canvas = undefined;
    c.target = &target;
    staged = null;
    try under(&c, .{ .context = &target, .draw = &stagedWorld });
    try std.testing.expectEqual(8, staged.?.width);
    try std.testing.expectEqual(6, staged.?.height);
    try std.testing.expectEqual(1, staged.?.slot);
    try std.testing.expect(target.canvas.layout == layout);
}
