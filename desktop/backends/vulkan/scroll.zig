// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const vk = @import("vulkan");
const zui = @import("../../root.zig");
const canvas = @import("../../canvas.zig");
const targets = @import("../../gpu/target.zig");
const gpu = @import("zui_core").device;
const uploads = @import("zui_core").uploads;
const Canvas = canvas.Canvas;
const Image = targets.Image;

pub fn clear(c: *Canvas) void {
    c.bands.invalidate();
    c.target.band_image.destroy(c.target.device);
}

fn storage(c: *Canvas) !void {
    const t = c.target;
    const view = c.bands.plan.viewport;
    const image = &c.target.band_image;
    if (image.width == view.w and image.height == view.h) return;
    try t.hold(1);
    const shape: targets.Shape = .{ .width = @intCast(view.w), .height = @intCast(view.h) };
    const usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    const next = try Image.create(t.device, shape, gpu.color_format, usage);
    t.retire(.{ .image = image.* });
    image.* = next;
}

fn logical(r: zui.Region, scale: f32) zui.Rect {
    const xywh = @Vector(4, i32){ r.x, r.y, r.w, r.h };
    const p = @as(@Vector(4, f32), @floatFromInt(xywh)) / @as(@Vector(4, f32), @splat(scale));
    return .{ .x = p[0], .y = p[1], .w = p[2], .h = p[3] };
}

pub fn update(c: *Canvas, shown: *zui.Frame) !void {
    const bands = &c.bands;
    if (!bands.begin(c)) return;
    storage(c) catch return bands.invalidate();
    errdefer bands.invalidate();
    const t = c.target;
    const plan = &bands.plan;
    const scene = bands.active.?;
    const s = &c.scenes[scene];
    const scale = c.size.scale;
    for (plan.parts()) |edit| {
        try uploads.ship(c, scene, &.{logical(edit, scale)}, 0);
    }
    for (plan.parts()) |edit| {
        const split = plan.map(edit);
        for (split.parts()) |piece| {
            const rect = piece.screen;
            const dst: zui.Region = .{ .x = piece.x, .y = piece.y, .w = rect.w, .h = rect.h };
            const cut = targets.regionOf(dst);
            const buffer = try t.draw(&c.target.band_image, @splat(0), cut);
            const vp = vk.VkViewport{
                .x = @floatFromInt(dst.x - rect.x),
                .y = @floatFromInt(dst.y - rect.y),
                .width = @floatFromInt(t.width),
                .height = @floatFromInt(t.height),
                .minDepth = 0,
                .maxDepth = 1,
            };
            t.device.d.vkCmdSetViewport(buffer, 0, 1, &vp);
            const pass = canvas.Pass{
                .buffer = buffer,
                .scene = scene,
                .view = .{ vp.width, vp.height },
                .origin = @splat(0),
                .target = &c.target.band_image,
                .area = cut,
            };
            try c.run(pass, s, logical(rect, scale), 0, shown);
            t.drawn();
        }
    }
    try t.move(&c.target.band_image, targets.source_layout);
    t.session.metrics.scroll_pixels = plan.reused();
    if (plan.reused() > 0) t.session.metrics.cache_hits += 1;
}

pub fn show(c: *Canvas, pass: canvas.Pass, shown: *zui.Frame) !void {
    const d = &c.target.device.d;
    const s = &c.scenes[pass.scene];
    for (c.bands.sides(targets.boxOf(pass.area))) |side| {
        if (side.area() == 0) continue;
        var strip = pass;
        strip.area = targets.regionOf(side);
        d.vkCmdSetScissor(pass.buffer, 0, 1, &strip.area);
        try c.run(strip, s, logical(side, c.size.scale), 0, shown);
    }
    d.vkCmdSetScissor(pass.buffer, 0, 1, &pass.area);
    const split = c.bands.plan.map(targets.boxOf(pass.area));
    if (split.count == 0) return;
    var copies: [2]vk.VkImageCopy = undefined;
    const layers = targets.sublayers(0, 0, 1);
    for (split.parts(), copies[0..split.count]) |p, *copy| {
        const r = p.screen;
        copy.* = .{
            .srcSubresource = layers,
            .srcOffset = .{ .x = p.x, .y = p.y, .z = 0 },
            .dstSubresource = layers,
            .dstOffset = .{ .x = r.x, .y = r.y, .z = 0 },
            .extent = .{ .width = @intCast(r.w), .height = @intCast(r.h), .depth = 1 },
        };
    }
    const t = c.target;
    t.drawn();
    try t.move(pass.target, targets.write_layout);
    const copy = t.device.d.vkCmdCopyImage;
    const from = c.target.band_image.handle;
    const to = pass.target.handle;
    const count: u32 = @intCast(split.count);
    const src = targets.source_layout;
    copy(pass.buffer, from, src, to, targets.write_layout, count, &copies);
    _ = try t.draw(pass.target, null, pass.area);
}
