// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const vk = @import("vulkan");
const gpu = @import("gpu/device.zig");
const targets = @import("gpu/target.zig");
const model = @import("scene.zig");
const backdrops = @import("backdrop.zig");
const canvas = @import("canvas.zig");
const Canvas = canvas.Canvas;
const log = std.log.scoped(.zui);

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

pub fn show(c: *Canvas, world: ?zui.World) void {
    const t = c.target;
    t.whole = t.whole or (world == null and c.world != null);
    c.world = world;
    const spare: u32 = if (world == null) 0 else t.slots.len;
    t.stale = t.stale or t.spare != spare;
    t.spare = spare;
}

pub fn ground(c: *Canvas, clear: [4]f32, shown: *zui.Frame) !?[4]f32 {
    if (c.world) |world| try under(c, world);
    try backdrops.lift(c, shown);
    return if (c.world == null) clear else null;
}

pub fn told(layer: *const canvas.Layer, n: *const model.Node) void {
    if (n.blur <= 0 or layer.want == 0) return;
    const line = "blur layer {d}: down {d}, {d:.0}x{d:.0} px, tone {d:.2} {d:.2}";
    const box = layer.box;
    log.info(line, .{ n.tag, layer.down, box[2], box[3], n.tone[0], n.tone[1] });
}

fn under(c: *Canvas, world: zui.World) !void {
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

test "a shown world asks one more swapchain image for each slot of the target" {
    var target: targets.Target = .{ .device = undefined, .width = 8, .height = 6, .stale = false };
    var c: Canvas = undefined;
    c.target = &target;
    c.world = null;
    const world: zui.World = .{ .context = &target, .draw = &stagedWorld };
    for ([_]?zui.World{ world, world, null }, [_]bool{ true, false, true }) |given, stale| {
        target.stale = false;
        target.whole = false;
        show(&c, given);
        try std.testing.expectEqual(stale, target.stale);
        try std.testing.expectEqual(given == null, target.whole);
        try std.testing.expectEqual(if (given == null) 0 else target.slots.len, target.spare);
    }
    try std.testing.expect(c.world == null);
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
