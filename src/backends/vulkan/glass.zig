// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("../../root.zig");
const model = @import("../../scene.zig");
const canvas = @import("../../canvas.zig");
const targets = @import("../../gpu/target.zig");
const pipes = @import("../../gpu/pipelines.zig");
const Canvas = canvas.Canvas;
const glass = @import("../../glass.zig");
const lens_levels = glass.lens_levels;
const texelsOf = glass.texelsOf;
const Effect = glass.Effect;
const GpuParams = glass.GpuParams;
const Push = glass.Push;
const effects = @import("../effects.zig");
const store_step = 16;

const Want = effects.Want;

const Found = struct { layer: *canvas.Layer, down: u32 };

pub const Stores = struct {
    wants: std.ArrayList(Want) = .empty,
    frosts: std.ArrayList(canvas.Layer) = .empty,
    lens: canvas.Layer = .{},
    grain: u64 = 4,
    planned: bool = false,
    buffer: targets.Buffer = .{},
    used: u32 = 0,
    cap: u32 = 0,

    pub fn held(g: *const Stores) u64 {
        var sum = g.lens.image.footprint;
        for (g.frosts.items) |layer| sum += layer.image.footprint + layer.soft.footprint;
        return sum;
    }
};

pub fn composite(
    c: *Canvas,
    pass: canvas.Pass,
    layer: *canvas.Layer,
    eff: Effect,
    alpha: f32,
    k: zui.Clip,
    quad: [2][2]f32,
) !void {
    const t = c.target;
    const d = &t.device.d;
    const p = c.pipelines;
    const softened = eff.softens() and layer.soft.view != null;
    const texels = if (softened) layer.soft else layer.image;
    const views = [2]vk.VkImageView{ layer.image.view, texels.view };
    const params = effects.paramsFor(c.size.scale, layer, texels, eff, alpha, k, quad);
    if (c.glass.used >= c.glass.cap) try growRecords(c);
    const index = (@as(u32, @intCast(t.slot)) * c.glass.cap) + c.glass.used;
    c.glass.used += 1;
    const records: [*]GpuParams = @ptrCast(@alignCast(c.glass.buffer.bytes));
    records[index] = params;
    const bound = &layer.bound;
    const same = bound.buffer == c.glass.buffer.handle and std.meta.eql(bound.views, views);
    if (bound.set == null or !same) {
        try t.hold(1);
        const set = try p.glassSet(views[0], views[1], c.glass.buffer.handle);
        if (bound.set != null) t.retire(.{ .glass_set = bound.set });
        bound.* = .{ .set = set, .views = views, .buffer = c.glass.buffer.handle };
    }
    const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
    const gl_layout = p.glass_layout;
    d.vkCmdBindDescriptorSets(pass.buffer, graphics, gl_layout, 0, 1, &bound.set, 0, null);
    const keeps = eff == .glass and eff.glass.keep_alpha and eff.reads();
    for ([2]bool{ true, false }) |veil| {
        if (veil and !keeps) continue;
        const push = effects.pushFor(pass, quad, index, veil);
        const length = @sizeOf(Push);
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.glass(keeps and !veil));
        d.vkCmdPushConstants(pass.buffer, gl_layout, pipes.stages, 0, length, &push);
        d.vkCmdDraw(pass.buffer, 4, 1, 0, 0);
    }
}

fn growRecords(c: *Canvas) !void {
    const t = c.target;
    const cap = @max(16, c.glass.cap * 2);
    const size = t.slots.len * @as(usize, cap) * @sizeOf(GpuParams);
    try t.hold(1);
    const usage = vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    const larger = try targets.Buffer.create(t.device, size, usage, false);
    if (c.glass.buffer.handle != null) t.retire(.{ .buffer = c.glass.buffer });
    c.glass.buffer = larger;
    c.glass.cap = cap;
    for (c.glass.frosts.items) |*layer| layer.bound.buffer = null;
    for ([2]*canvas.Layer{ &c.backdrop, &c.glass.lens }) |layer| layer.bound.buffer = null;
}

pub fn freeStores(c: *Canvas) void {
    for (c.glass.frosts.items) |layer| c.drop(layer);
    c.glass.frosts.clearRetainingCapacity();
    for ([2]*canvas.Layer{ &c.backdrop, &c.glass.lens }) |layer| {
        c.drop(layer.*);
        layer.* = .{};
    }
    if (c.glass.buffer.handle != null) c.target.retire(.{ .buffer = c.glass.buffer });
    c.glass.buffer = .{};
    c.glass.cap = 0;
}

pub fn restStores(c: *Canvas) void {
    if (c.glass.buffer.handle == null or !c.target.trim(targets.staging_keep)) return;
    for (&c.scenes) |*s| {
        if (s.now.effects.items.len > 0) return planStores(c) catch freeStores(c);
    }
    freeStores(c);
}

pub fn planStores(c: *Canvas) !void {
    const t = c.target;
    c.glass.planned = true;
    const cost = c.glass.buffer.footprint;
    const lensed = try effects.requirements(c, &c.glass.wants, cost, c.glass.grain);
    var kept: usize = 0;
    for (c.glass.wants.items) |*w| {
        if (w.flat or w.lens) continue;
        const found = for (c.glass.frosts.items[kept..], kept..) |*layer, i| {
            if (w.room.fits(.{ layer.image.width, layer.image.height })) break i;
        } else c.glass.frosts.items.len;
        if (found == c.glass.frosts.items.len) try c.glass.frosts.append(c.gpa, .{});
        std.mem.swap(canvas.Layer, &c.glass.frosts.items[kept], &c.glass.frosts.items[found]);
        w.slot = kept;
        kept += 1;
    }
    while (c.glass.frosts.items.len > kept) {
        if (t.recording) try t.hold(canvas.glass_parts);
        c.drop(c.glass.frosts.pop().?);
    }
    if (lensed or c.glass.lens.image.handle == null) return;
    if (t.recording) try t.hold(canvas.glass_parts);
    c.drop(c.glass.lens);
    c.glass.lens = .{};
}

const within = effects.within;

fn findStore(c: *Canvas, index: usize, at: u16) !?Found {
    if (!c.glass.planned) try planStores(c);
    while (true) {
        const w = for (c.glass.wants.items) |item| {
            if (item.scene == index and item.node == at) break item;
        } else return null;
        if (w.flat) return null;
        const layer = if (w.lens) &c.glass.lens else &c.glass.frosts.items[w.slot];
        const have = [2]u32{ layer.image.width, layer.image.height };
        const need = w.room.size;
        if (have[0] >= need[0] and have[1] >= need[1]) {
            return .{ .layer = layer, .down = w.room.down };
        }
        const shape: targets.Shape = .{
            .width = @max(have[0], std.mem.alignForward(u32, need[0], store_step)),
            .height = @max(have[1], std.mem.alignForward(u32, need[1], store_step)),
            .levels = if (w.lens) lens_levels else 1,
        };
        try c.stock(layer, shape);
        const texels = texelsOf(.{ shape.width, shape.height }, shape.levels);
        const grain = (layer.image.footprint + texels - 1) / texels;
        if (grain <= c.glass.grain) continue;
        c.glass.grain = grain;
        try planStores(c);
    }
}

fn takeBackdrop(
    c: *Canvas,
    pass: canvas.Pass,
    layer: *canvas.Layer,
    down: u32,
    e: *const Effect,
    b: [4]i32,
) !void {
    const t = c.target;
    const step: i32 = @intCast(down);
    const wide = @divTrunc(b[2] - b[0] + step - 1, step);
    const high = @divTrunc(b[3] - b[1] + step - 1, step);
    layer.down = down;
    const spot = @Vector(4, i32){ b[0], b[1], wide * step, high * step };
    layer.box = @as(@Vector(4, f32), @floatFromInt(spot));
    t.drawn();
    try t.move(pass.target, targets.source_layout);
    const image = &layer.image;
    try t.move(image, targets.write_layout);
    const from = texelBox(pass, b);
    const blit = vk.VkImageBlit{
        .srcSubresource = targets.sublayers(0, 0, 1),
        .srcOffsets = .{
            .{ .x = from[0], .y = from[1], .z = 0 }, .{ .x = from[2], .y = from[3], .z = 1 },
        },
        .dstSubresource = targets.sublayers(0, 0, 1),
        .dstOffsets = .{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = wide, .y = high, .z = 1 } },
    };
    const ends = [2]vk.VkImage{ pass.target.handle, image.handle };
    const given = targets.source_layout;
    const taken = targets.write_layout;
    const linear = vk.VK_FILTER_LINEAR;
    const d = &t.device.d;
    d.vkCmdBlitImage(pass.buffer, ends[0], given, ends[1], taken, 1, &blit, linear);
    if (e.glass.source == .sharp) try c.mips(image, .{
        .texture = 0,
        .layer = 0,
        .width = std.mem.alignForward(u32, @intCast(wide), 4),
        .height = std.mem.alignForward(u32, @intCast(high), 4),
    });
    try t.move(image, targets.read_layout);
    const frosted = e.glass.source == .frost;
    const share: f32 = if (frosted) 2 else 1;
    const reach = e.blurReach() * c.size.scale * share;
    if (reach > 0) try c.soften(layer, reach);
    if (reach > 0 and frosted) {
        const long: f32 = @floatFromInt(layer.span()[1]);
        const most = layer.limit(layer.soft);
        try c.smear(layer.soft_set, image, .{ 0, reach / 12 / long }, most);
    }
    _ = try t.draw(pass.target, null, pass.area);
}

pub fn drawPane(c: *Canvas, pass: canvas.Pass, s: *const model.Scene, at: u16) !bool {
    const n = s.now.nodes.items[at];
    if (n.effect == model.none) return false;
    var e = s.now.effects.items[n.effect];
    if (e != .glass) return false;
    const t = c.target;
    const clip = c.edge(s.clipped(at));
    const corners = c.deviceBox(clip.rect);
    const visible = within(c, pass.origin, pass.view, corners, 0);
    if (visible[2] <= visible[0] or visible[3] <= visible[1]) return true;
    var layer = &c.backdrop;
    var b = visible;
    if (e.reads()) {
        if (try findStore(c, pass.scene, at)) |found| {
            layer = found.layer;
            b = within(c, pass.origin, pass.view, corners, e.padPixels(c.size.scale));
            const area = targets.boxOf(pass.area);
            const key = effects.cacheKey(c, pass, area, at, clip, b, found.down);
            if (key != 0 and layer.key == key) {
                t.session.metrics.cache_hits += 1;
            } else {
                layer.key = 0;
                try takeBackdrop(c, pass, layer, found.down, &e, b);
                layer.key = key;
            }
        } else e.glass = e.glass.flat();
    }
    var size = [2]f32{ @floatFromInt(b[2] - b[0]), @floatFromInt(b[3] - b[1]) };
    if (e.reads()) {
        for (&size, layer.span(), layer.box[2..4]) |*long, full, used| {
            long.* = long.* * @as(f32, @floatFromInt(full)) / used;
        }
    } else if (layer.image.layout != targets.read_layout) {
        t.drawn();
        const least: targets.Shape = .{ .width = store_step, .height = store_step };
        if (layer.image.handle == null) try c.stock(layer, least);
        try t.move(&layer.image, targets.read_layout);
        _ = try t.draw(pass.target, null, pass.area);
    }
    const corner = [2]f32{ @floatFromInt(b[0]), @floatFromInt(b[1]) };
    const cut = scissorOf(pass, visible);
    t.device.d.vkCmdSetScissor(pass.buffer, 0, 1, &cut);
    try composite(c, pass, layer, e, n.alpha * n.shade, clip, .{ corner, size });
    t.device.d.vkCmdSetScissor(pass.buffer, 0, 1, &pass.area);
    return true;
}

const texelBox = effects.texelBox;

fn scissorOf(pass: canvas.Pass, b: [4]i32) vk.VkRect2D {
    const box = zui.Region.edges(texelBox(pass, b));
    return targets.regionOf(box.overlap(targets.boxOf(pass.area)));
}
