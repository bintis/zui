// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const layers = @import("layers.zig");
const uploads = @import("uploads.zig");
const features = @import("features.zig");
const glass = @import("glass.zig");
const memory = @import("gpu/memory.zig");
const layouts = @import("gpu/layout.zig");
const areas = @import("gpu/damage.zig");
const pipes = @import("gpu/pipelines.zig");
const Layer = layers.Layer;
const Pass = layers.Pass;
const Effect = glass.Effect;
const GpuParams = glass.GpuParams;
const Push = glass.Push;
const lens_levels = glass.lens_levels;
const texelsOf = glass.texelsOf;
const none = layers.none;
const staging_keep = memory.staging_keep;
const store_step = 16;

pub const Want = struct {
    scene: usize,
    node: u16,
    room: glass.Room,
    lens: bool,
    flat: bool = false,
    slot: usize = 0,
};

const Found = struct { layer: *Layer, down: u32 };

pub const Stores = struct {
    wants: std.ArrayList(Want) = .empty,
    frosts: std.ArrayList(Layer) = .empty,
    lens: Layer = .{},
    grain: u64 = 4,
    planned: bool = false,
    buffer: memory.Buffer = .{},
    used: u32 = 0,
    cap: u32 = 0,

    pub fn held(g: *const Stores) u64 {
        var sum = g.lens.image.footprint;
        for (g.frosts.items) |layer| sum += layer.image.footprint + layer.soft.footprint;
        return sum;
    }
};

pub fn requirements(
    c: anytype,
    wants: *std.ArrayList(Want),
    overhead: u64,
    grain: u64,
) !bool {
    const t = c.target;
    wants.clearRetainingCapacity();
    const window = [2]f32{ @floatFromInt(t.width), @floatFromInt(t.height) };
    var sum: u64 = 0;
    var lensed = false;
    for (&c.scenes, 0..) |*s, index| {
        if (s.now.effects.items.len == 0) continue;
        for (s.now.nodes.items, 0..) |*n, at| {
            if (n.effect == none) continue;
            const e = &s.now.effects.items[n.effect];
            if (e.* != .glass or !e.reads()) continue;
            const corners = c.deviceBox(layers.edge(c, s.clipped(@intCast(at))).rect);
            const b = within(c, @splat(0), window, corners, e.padPixels(c.size.scale));
            if (b[2] <= b[0] or b[3] <= b[1]) continue;
            const size = [2]u32{ @intCast(b[2] - b[0]), @intCast(b[3] - b[1]) };
            const want: Want = .{
                .scene = index,
                .node = @intCast(at),
                .lens = e.glass.source == .sharp,
                .room = e.glass.roomOf(size, c.size.scale),
            };
            try wants.append(c.gpa, want);
            sum += want.room.texels;
            lensed = lensed or want.lens;
        }
    }
    if (lensed) sum += texelsOf(glass.lens_limit, lens_levels);
    while (overhead + (sum * grain) > glass.store_limit) {
        var most: ?*Want = null;
        for (wants.items) |*w| {
            if (w.flat or w.lens) continue;
            if (most == null or w.room.texels > most.?.room.texels) most = w;
        }
        const largest = most orelse break;
        largest.flat = true;
        sum -= largest.room.texels;
    }
    return lensed;
}

pub fn paramsFor(
    scale: f32,
    layer: anytype,
    texels: anytype,
    eff: Effect,
    alpha: f32,
    k: zui.Clip,
    quad: [2][2]f32,
) GpuParams {
    const at, const size = quad;
    const layer_box = [4]f32{ at[0] / scale, at[1] / scale, size[0] / scale, size[1] / scale };
    const edge_box = [4]f32{ k.rect.x, k.rect.y, k.rect.w, k.rect.h };
    const sharp_lim = layer.limit(layer.image);
    const blur_lim = layer.limit(texels);
    var params: GpuParams = switch (eff) {
        .glass => |g| glass.packGlass(
            g,
            layer_box,
            edge_box,
            sharp_lim,
            blur_lim,
            alpha,
            scale,
        ),
        .progressive_blur => |pb| glass.packProgressive(
            pb,
            layer_box,
            edge_box,
            sharp_lim,
            blur_lim,
            alpha,
            scale,
        ),
        .theme_wave => |tw| glass.packWave(
            tw,
            layer_box,
            edge_box,
            sharp_lim,
            blur_lim,
            alpha,
            scale,
        ),
    };
    params.optics_e[3] = @log2(@as(f32, @floatFromInt(layer.down)));
    return params;
}

pub fn pushFor(pass: anytype, quad: [2][2]f32, index: u32, veil: bool) Push {
    const at, const size = quad;
    return .{
        .destination = .{
            2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
            2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
            2 * size[0] / pass.view[0],
            2 * size[1] / pass.view[1],
        },
        .param_index = index,
        .veil = @intFromBool(veil),
    };
}

pub fn within(c: anytype, from: [2]f32, view: [2]f32, b: [4]i32, pad: i32) [4]i32 {
    const screen: zui.Region = .{ .w = @intCast(c.target.width), .h = @intCast(c.target.height) };
    const window = zui.Region{
        .x = @intFromFloat(from[0]),
        .y = @intFromFloat(from[1]),
        .w = @intFromFloat(view[0]),
        .h = @intFromFloat(view[1]),
    };
    const padded = zui.Region.edges(.{ b[0] - pad, b[1] - pad, b[2] + pad, b[3] + pad });
    return padded.overlap(window.overlap(screen)).ends();
}

pub fn texelBox(pass: anytype, b: [4]i32) [4]i32 {
    const most = [2]u32{ pass.target.width, pass.target.height };
    var out: [4]i32 = undefined;
    for (most, pass.view, pass.origin, 0..) |limit, long, start, i| {
        const share = @as(f32, @floatFromInt(limit)) / long;
        const low = (@as(f32, @floatFromInt(b[i])) - start) * share;
        const high = (@as(f32, @floatFromInt(b[i + 2])) - start) * share;
        out[i] = @intFromFloat(@floor(low));
        out[i + 2] = @min(@as(i32, @intFromFloat(@ceil(high))), @as(i32, @intCast(limit)));
    }
    return out;
}

pub fn composite(
    c: anytype,
    pass: Pass,
    layer: *Layer,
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
    const params = paramsFor(c.size.scale, layer, texels, eff, alpha, k, quad);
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
        if (bound.set != null) {
            t.retire(if (features.desktop) .{ .glass_set = bound.set } else .{ .set = bound.set });
        }
        bound.* = .{ .set = set, .views = views, .buffer = c.glass.buffer.handle };
    }
    const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
    const gl_layout = p.glass_layout;
    d.vkCmdBindDescriptorSets(pass.buffer, graphics, gl_layout, 0, 1, &bound.set, 0, null);
    const keeps = eff == .glass and eff.glass.keep_alpha and eff.reads();
    for ([2]bool{ true, false }) |veil| {
        if (veil and !keeps) continue;
        const push = pushFor(pass, quad, index, veil);
        const length = @sizeOf(Push);
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.glass(keeps and !veil));
        d.vkCmdPushConstants(pass.buffer, gl_layout, pipes.stages, 0, length, &push);
        d.vkCmdDraw(pass.buffer, 4, 1, 0, 0);
    }
}

fn growRecords(c: anytype) !void {
    const t = c.target;
    const cap = @max(16, c.glass.cap * 2);
    const size = t.slots.len * @as(usize, cap) * @sizeOf(GpuParams);
    try t.hold(1);
    const usage = vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    const larger = try memory.Buffer.create(t.device, size, usage, false);
    if (c.glass.buffer.handle != null) t.retire(.{ .buffer = c.glass.buffer });
    c.glass.buffer = larger;
    c.glass.cap = cap;
    for (c.glass.frosts.items) |*layer| layer.bound.buffer = null;
    for ([2]*Layer{ &c.backdrop, &c.glass.lens }) |layer| layer.bound.buffer = null;
}

pub fn freeStores(c: anytype) void {
    for (c.glass.frosts.items) |layer| c.drop(layer);
    c.glass.frosts.clearRetainingCapacity();
    for ([2]*Layer{ &c.backdrop, &c.glass.lens }) |layer| {
        c.drop(layer.*);
        layer.* = .{};
    }
    if (comptime features.active.world) {
        for ([2]*Layer{ &c.panes.copy, &c.panes.soft }) |layer| {
            c.drop(layer.*);
            layer.* = .{};
        }
    }
    if (c.glass.buffer.handle != null) c.target.retire(.{ .buffer = c.glass.buffer });
    c.glass.buffer = .{};
    c.glass.cap = 0;
}

pub fn restStores(c: anytype) void {
    if (c.glass.buffer.handle == null or !c.target.trim(staging_keep)) return;
    for (&c.scenes) |*s| {
        if (s.now.effects.items.len > 0) return planStores(c) catch freeStores(c);
    }
    freeStores(c);
}

pub fn planStores(c: anytype) !void {
    const t = c.target;
    c.glass.planned = true;
    const cost = c.glass.buffer.footprint;
    const lensed = try requirements(c, &c.glass.wants, cost, c.glass.grain);
    var kept: usize = 0;
    for (c.glass.wants.items) |*w| {
        if (w.flat or w.lens) continue;
        const found = for (c.glass.frosts.items[kept..], kept..) |*layer, i| {
            if (w.room.fits(.{ layer.image.width, layer.image.height })) break i;
        } else c.glass.frosts.items.len;
        if (found == c.glass.frosts.items.len) try c.glass.frosts.append(c.gpa, .{});
        std.mem.swap(Layer, &c.glass.frosts.items[kept], &c.glass.frosts.items[found]);
        w.slot = kept;
        kept += 1;
    }
    while (c.glass.frosts.items.len > kept) {
        if (t.recording) try t.hold(layers.glass_parts);
        c.drop(c.glass.frosts.pop().?);
    }
    if (lensed or c.glass.lens.image.handle == null) return;
    if (t.recording) try t.hold(layers.glass_parts);
    c.drop(c.glass.lens);
    c.glass.lens = .{};
}

fn findStore(c: anytype, index: usize, at: u16) !?Found {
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
        const shape: memory.Shape = .{
            .width = @max(have[0], std.mem.alignForward(u32, need[0], store_step)),
            .height = @max(have[1], std.mem.alignForward(u32, need[1], store_step)),
            .levels = if (w.lens) lens_levels else 1,
        };
        try layers.stock(c, layer, shape);
        const texels = texelsOf(.{ shape.width, shape.height }, shape.levels);
        const grain = (layer.image.footprint + texels - 1) / texels;
        if (grain <= c.glass.grain) continue;
        c.glass.grain = grain;
        try planStores(c);
    }
}

fn takeBackdrop(
    c: anytype,
    pass: Pass,
    layer: *Layer,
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
    try t.move(pass.target, layouts.source_layout);
    const image = &layer.image;
    try t.move(image, layouts.write_layout);
    const from = texelBox(pass, b);
    const blit = vk.VkImageBlit{
        .srcSubresource = layouts.sublayers(0, 0, 1),
        .srcOffsets = .{
            .{ .x = from[0], .y = from[1], .z = 0 }, .{ .x = from[2], .y = from[3], .z = 1 },
        },
        .dstSubresource = layouts.sublayers(0, 0, 1),
        .dstOffsets = .{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = wide, .y = high, .z = 1 } },
    };
    const ends = [2]vk.VkImage{ pass.target.handle, image.handle };
    const given = layouts.source_layout;
    const taken = layouts.write_layout;
    const linear = vk.VK_FILTER_LINEAR;
    const d = &t.device.d;
    d.vkCmdBlitImage(pass.buffer, ends[0], given, ends[1], taken, 1, &blit, linear);
    if (e.glass.source == .sharp) try uploads.mips(c, image, .{
        .texture = 0,
        .layer = 0,
        .width = std.mem.alignForward(u32, @intCast(wide), 4),
        .height = std.mem.alignForward(u32, @intCast(high), 4),
    });
    try t.move(image, layouts.read_layout);
    const frosted = e.glass.source == .frost;
    const share: f32 = if (frosted) 2 else 1;
    const reach = e.blurReach() * c.size.scale * share;
    if (reach > 0) try layers.soften(c, layer, reach);
    if (reach > 0 and frosted) {
        const long: f32 = @floatFromInt(layer.span()[1]);
        const most = layer.limit(layer.soft);
        try c.smear(layer.soft_set, image, .{ 0, reach / 12 / long }, most);
    }
    _ = try t.draw(pass.target, null, pass.area);
}

pub fn drawPane(c: anytype, pass: Pass, s: anytype, at: u16) !bool {
    const n = s.now.nodes.items[at];
    if (n.effect == none) return false;
    var e = s.now.effects.items[n.effect];
    if (e != .glass) return false;
    const t = c.target;
    const clip = layers.edge(c, s.clipped(at));
    const corners = c.deviceBox(clip.rect);
    const visible = within(c, pass.origin, pass.view, corners, 0);
    if (visible[2] <= visible[0] or visible[3] <= visible[1]) return true;
    var layer = &c.backdrop;
    var b = visible;
    if (e.reads()) {
        if (try findStore(c, pass.scene, at)) |found| {
            layer = found.layer;
            b = within(c, pass.origin, pass.view, corners, e.padPixels(c.size.scale));
            const key = if (features.desktop) c.paneKey(pass, at, clip, b, found.down) else 0;
            if (features.desktop and key != 0 and layer.key == key) {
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
    } else if (layer.image.layout != layouts.read_layout) {
        t.drawn();
        const least: memory.Shape = .{ .width = store_step, .height = store_step };
        if (layer.image.handle == null) try layers.stock(c, layer, least);
        try t.move(&layer.image, layouts.read_layout);
        _ = try t.draw(pass.target, null, pass.area);
    }
    const corner = [2]f32{ @floatFromInt(b[0]), @floatFromInt(b[1]) };
    const cut = scissorOf(pass, visible);
    t.device.d.vkCmdSetScissor(pass.buffer, 0, 1, &cut);
    try composite(c, pass, layer, e, n.alpha * n.shade, clip, .{ corner, size });
    t.device.d.vkCmdSetScissor(pass.buffer, 0, 1, &pass.area);
    return true;
}

fn scissorOf(pass: Pass, b: [4]i32) vk.VkRect2D {
    const box = zui.Region.edges(texelBox(pass, b));
    return areas.regionOf(vk.VkRect2D, box.overlap(areas.boxOf(pass.area)));
}
