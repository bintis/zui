// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const features = @import("features.zig");
const sheets = @import("sheets.zig");
const glass = @import("glass.zig");
const surf = @import("surface.zig");
const backdrops = @import("backdrop.zig");
const tex = @import("textures.zig");
const vk = @import("vulkan");
const system = @import("gpu/window_system.zig");
const gpu = @import("gpu/device.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const pacing = @import("gpu/ahead.zig");
const exports = @import("gpu/export.zig");
const Allocator = std.mem.Allocator;
const Image = targets.Image;
const Scene = model.Scene;
const Atlas = @import("atlas.zig").Atlas;
const worlds = @import("world.zig");
const world_on = features.active.world;

const epoch_limit_ns = 1000 * std.time.ns_per_s;
pub const layer_parts = 4;
pub const glass_parts = layer_parts + 1;
const quiet_share = 4;
const busy_share = 8;
const strides = [pipes.stores]u32{ 64, 32, 32, 96, 64 };
const store_step = 256 / 32;
const pixel_limit = 1 << 20;
const grain = if (features.dithered) 1.0 else 0.99 / 255.0;
const read_layout = targets.read_layout;
const write_layout = targets.write_layout;
const color_layout = vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
const source_layout = targets.source_layout;
const copy_usage = vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
const store_usage = vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | copy_usage;
pub const layer_usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_SAMPLED_BIT |
    vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
const vertex_stage = vk.VK_PIPELINE_STAGE_VERTEX_SHADER_BIT;
const shader_stages = vertex_stage | vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
const transfer = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
const transfer_access = vk.VK_ACCESS_TRANSFER_READ_BIT | vk.VK_ACCESS_TRANSFER_WRITE_BIT;
const shader_read = vk.VK_ACCESS_SHADER_READ_BIT;
const transfer_write = vk.VK_ACCESS_TRANSFER_WRITE_BIT;

pub const Record = enum { instances, transforms, clips, gradients, motions };
const Stage = enum { paint, painted, blur, ready };

pub fn screen(phone: bool) zui.Options {
    if (phone) return .{ .images = 3, .spare = true };
    return .{ .present = .mailbox, .spare = true };
}

pub fn cleared(blended: bool, background: zui.Color) [4]f32 {
    const a = if (blended) std.math.clamp(background[3], 0, 1) else 1;
    return .{ background[0] * a, background[1] * a, background[2] * a, a };
}

const Store = struct {
    buffer: targets.Buffer = .{},
    base: [4]u32 = @splat(0),
    cap: [4]u32 = @splat(0),
    used: [4]u32 = @splat(0),
};

const Bound = struct {
    set: vk.VkDescriptorSet = null,
    views: [2]vk.VkImageView = .{ null, null },
    buffer: vk.VkBuffer = null,
};

pub const Layer = struct {
    image: Image = .{},
    set: vk.VkDescriptorSet = null,
    box: [4]f32 = @splat(0),
    soft: Image = .{},
    soft_set: vk.VkDescriptorSet = null,
    key: u64 = 0,
    want: u64 = 0,
    down: u32 = 1,
    taken: bool = false,
    cell: ?sheets.Cell = null,
    bound: Bound = .{},
    tag: zui.Tag = 0,
    source: if (world_on) [4]f32 else void = if (world_on) .{ 0, 0, 1, 1 } else {},

    pub fn held(layer: Layer) u64 {
        return layer.image.footprint + layer.soft.footprint;
    }

    pub fn smaller(layer: Layer, need: [2]u32) ?targets.Shape {
        const texels = @as(u64, layer.image.width) * layer.image.height;
        if (layer.cell != null or texels <= 2 * @as(u64, need[0]) * need[1]) return null;
        return .{
            .width = @min(layer.image.width, need[0] + need[0] / 8),
            .height = @min(layer.image.height, need[1] + need[1] / 8),
        };
    }

    pub fn span(layer: Layer) [2]u32 {
        return .{ layer.image.width * layer.down, layer.image.height * layer.down };
    }

    pub fn limit(layer: Layer, texels: Image) [2]f32 {
        const V = @Vector(2, f32);
        const box: V = .{ layer.box[2], layer.box[3] };
        const full: V = @floatFromInt(@as(@Vector(2, u32), layer.span()));
        const half: V = @floatFromInt(@Vector(2, u32){ texels.width, texels.height });
        const covered = @floor(box / (full / half));
        return @max(@as(V, @splat(0)), (covered - @as(V, @splat(0.5))) / half);
    }
};

const Fit = struct { box: [4]f32, need: [2]u32, down: u32 };

const unclaimed: u16 = model.none - 1;

pub const Pass = struct {
    buffer: vk.VkCommandBuffer,
    scene: usize,
    view: [2]f32,
    origin: [2]f32,
    target: *Image,
    area: vk.VkRect2D,
    viewport: ?[2]u32 = null,
};

pub const Canvas = struct {
    gpa: Allocator,
    target: *targets.Target,
    pipelines: *pipes.Pipelines,
    size: zui.Size,
    atlas: *Atlas,
    seat: u3 = 0,
    version: u64 = 0,
    scenes: [tex.canvas_scenes]Scene = undefined,
    stores: [pipes.stores]Store = @splat(.{}),
    set: vk.VkDescriptorSet = null,
    stale: bool = true,
    copying: bool = false,
    layers: std.ArrayList(Layer) = .empty,
    sheets: std.ArrayList(*sheets.Sheet) = .empty,
    backdrop: Layer = .{},
    panes: if (world_on) backdrops.Panes else void = if (world_on) .{} else {},
    used_layers: u16 = 0,
    steps: std.ArrayList(model.Step) = .empty,
    transforms: [4]std.ArrayList(model.TransformRecord) = @splat(.empty),
    motions: [4]std.ArrayList(model.MotionRecord) = @splat(.empty),
    epoch_ns: u64 = 0,
    now: f32 = 0,
    spares: bool = false,
    owns: bool = false,
    exported: [2]zui.Buffer = undefined,
    glass: glass.Stores = .{},
    world: if (world_on) ?zui.World else void = if (world_on) null else {},
    pub const vulkan = if (world_on) worlds.vulkan else @compileError(features.world_off);
    pub const showWorld = if (world_on) worlds.show else @compileError(features.world_off);

    pub fn open(gpa: Allocator, surface: zui.Surface, size: zui.Size) zui.Error!*Canvas {
        const atlas = try Atlas.openOwned(gpa, surface.display);
        errdefer atlas.close();
        const display: *system.Connection = @ptrCast(surface.display);
        const window: *system.Window = @ptrCast(surface.window);
        const target = targets.Target.open(display, window, size.width, size.height) catch |failure|
            return gpu.unavailable("Target.open", failure);
        const options = screen(system.android or @import("builtin").os.tag == .ios);
        target.mailbox = options.present == .mailbox;
        target.images = options.images;
        target.lean = false;
        const c = try adopt(gpa, atlas, target, size, options);
        c.owns = true;
        return c;
    }

    pub fn openShared(
        gpa: Allocator,
        atlas: *Atlas,
        surface: zui.Surface,
        size: zui.Size,
        options: zui.Options,
    ) zui.Error!*Canvas {
        const display: *system.Connection = @ptrCast(surface.display);
        const window: *system.Window = @ptrCast(surface.window);
        const target = targets.Target.open(display, window, size.width, size.height) catch |failure|
            return gpu.unavailable("Target.open", failure);
        target.mailbox = options.present == .mailbox;
        target.images = options.images;
        target.modal = true;
        return adopt(gpa, atlas, target, size, options);
    }

    pub fn openExport(
        gpa: Allocator,
        atlas: *Atlas,
        display: *anyopaque,
        size: zui.Size,
        modifiers: []const u64,
        options: zui.Options,
    ) zui.Error!*Canvas {
        const connection: *system.Connection = @ptrCast(display);
        const count = if (options.images == 0) 2 else options.images;
        const target = targets.Target.openExport(
            connection,
            size.width,
            size.height,
            modifiers,
            count,
        ) catch |failure| return gpu.unavailable("Target.openExport", failure);
        return adopt(gpa, atlas, target, size, options);
    }

    fn adopt(
        gpa: Allocator,
        atlas: *Atlas,
        target: *targets.Target,
        size: zui.Size,
        opt: zui.Options,
    ) zui.Error!*Canvas {
        errdefer target.close();
        const device = target.device;
        if (device.pipelines == null) {
            device.pipelines = pipes.Pipelines.create(device, target.lean) catch |failure|
                return gpu.unavailable("Pipelines.create", failure);
        }
        const c = try gpa.create(Canvas);
        errdefer gpa.destroy(c);
        const seat = atlas.seat(target) orelse return gpu.unavailable("atlas.seat", error.NoSeat);
        c.* = .{
            .gpa = gpa,
            .target = target,
            .pipelines = device.pipelines.?,
            .size = size,
            .atlas = atlas,
            .seat = seat,
            .spares = opt.spare,
        };
        for (&c.scenes, 0..) |*s, at| {
            s.* = Scene.init(gpa, &atlas.textures, @intCast(@as(u5, c.seat) * c.scenes.len + at));
            s.scale = size.scale;
            s.home = c;
        }
        errdefer c.release();
        for (std.enums.values(Record)) |table| {
            c.fit(table, @splat(0), @splat(true)) catch |failure|
                return gpu.unavailable("fit", failure);
        }
        return c;
    }

    pub fn close(c: *Canvas) void {
        const atlas = if (c.owns) c.atlas else null;
        c.release();
        c.target.close();
        c.gpa.destroy(c);
        if (atlas) |a| a.close();
    }

    fn release(c: *Canvas) void {
        const t = c.target;
        t.settle();
        for (&c.scenes) |*s| s.deinit();
        c.atlas.unseat(c.seat, t);
        for (c.stores) |store| t.destroy(.{ .buffer = store.buffer });
        for (c.layers.items) |layer| c.drop(layer);
        sheets.clean(c);
        glass.freeStores(c);
        if (c.set != null) t.destroy(.{ .set = c.set });
        for (&c.transforms, &c.motions) |*transforms, *motions| {
            transforms.deinit(c.gpa);
            motions.deinit(c.gpa);
        }
        const panes = &c.glass;
        const lists = .{ &c.layers, &c.sheets, &c.steps, &panes.wants, &panes.frosts };
        inline for (lists) |list| list.deinit(c.gpa);
    }

    pub fn drop(c: *Canvas, layer: Layer) void {
        if (layer.cell) |cell| return cell.free();
        c.target.retire(.{ .image = layer.image });
        if (layer.set != null) c.target.retire(.{ .set = layer.set });
        if (layer.soft.handle != null) c.target.retire(.{ .image = layer.soft });
        if (layer.soft_set != null) c.target.retire(.{ .set = layer.soft_set });
        if (layer.bound.set != null) c.target.retire(.{ .set = layer.bound.set });
    }

    pub fn resize(c: *Canvas, size: zui.Size) void {
        c.size = size;
        c.target.resize(size.width, size.height);
        for (&c.scenes) |*s| s.scale = size.scale;
    }

    pub fn attach(c: *Canvas, surface: zui.Surface) zui.Error!void {
        const display: *system.Connection = @ptrCast(surface.display);
        const window: *system.Window = @ptrCast(surface.window);
        c.target.attach(display, window) catch |failure| return gpu.unavailable("attach", failure);
    }

    pub fn detach(c: *Canvas) void {
        c.target.detach();
    }

    pub fn scene(c: *Canvas, index: u8) *Scene {
        return &c.scenes[index];
    }

    pub fn damage(c: *Canvas, rect: zui.Rect) void {
        c.target.addDamage(c.deviceBox(rect));
    }

    pub fn damageAll(c: *Canvas) void {
        const t = c.target;
        const scale = c.size.scale;
        for (&c.scenes) |*s| {
            t.whole = t.whole or s.whole;
            for (s.damage.items) |rect| c.damage(rect);
            s.damage.clearRetainingCapacity();
            s.whole = false;
        }
        var grew = !t.whole and t.damaged > 0;
        while (grew) {
            grew = false;
            for (&c.scenes) |*s| for (s.now.nodes.items, 0..) |*n, at| {
                if (!n.hasBackdrop()) continue;
                const pad: f32 = if (n.effect != model.none) pad: {
                    const e = &s.now.effects.items[n.effect];
                    if (!e.reads()) continue;
                    break :pad @floatFromInt(e.padPixels(scale));
                } else @ceil(n.backdrop_blur * scale);
                const rect = c.edge(s.clipped(@intCast(at))).rect;
                if (rect.w <= 0 or rect.h <= 0) continue;
                if (t.complete(c.deviceBox(model.widen(rect, pad / scale)))) grew = true;
            };
        }
    }

    pub fn deviceBox(c: *const Canvas, r: zui.Rect) [4]i32 {
        const s = c.size.scale;
        return .{
            pixel(@floor(r.x * s)),        pixel(@floor(r.y * s)),
            pixel(@ceil((r.x + r.w) * s)), pixel(@ceil((r.y + r.h) * s)),
        };
    }

    pub fn pictureFullRes(
        c: *Canvas,
        key: []const u8,
        pixels: zui.Pixels,
        opts: surf.SurfaceOptions,
    ) Allocator.Error!void {
        return c.atlas.pictureFullRes(key, pixels, opts);
    }

    pub fn updateStream(c: *Canvas, key: []const u8, pixels: zui.Pixels) Allocator.Error!void {
        return c.atlas.updateStream(key, pixels);
    }

    pub fn importExternal(c: *Canvas, key: []const u8, desc: surf.ExternalTexture) !void {
        return c.atlas.importExternal(key, desc);
    }

    pub fn dropPicture(c: *Canvas, key: []const u8) void {
        c.atlas.dropPicture(key);
    }

    pub fn pictureUse(c: *Canvas, key: []const u8) ?[2]u32 {
        const due = c.atlas.due(c.target, key) orelse return null;
        const item = due.upload orelse return due.size;
        c.record(item) catch |failure| {
            if (failure != error.Busy) _ = gpu.failedOnce("Canvas.record", failure);
            return null;
        };
        c.atlas.sent(due.at);
        return due.size;
    }

    pub fn pictureRead(c: *Canvas, key: []const u8, size: [2]u32, levels: u8, file: anytype) !bool {
        if (!c.atlas.device.compressed) return false;
        const t = &c.atlas.textures;
        t.start();
        try c.atlas.own(c.target);
        const u = try t.reserve(key, size, levels) orelse return false;
        errdefer t.drop(key);
        try c.atlas.sync(u.texture);
        var bytes: usize = 0;
        for (0..u.levels) |level| bytes += tex.levelBytes(true, u.width, u.height, level);
        const span = try c.target.reserve(bytes, 16);
        if (!file.fill(span.bytes[0..bytes])) return error.Unavailable;
        const image = &c.atlas.arrays[u.texture];
        try c.target.move(image, write_layout);
        try c.copyLevels(c.atlas.held[u.texture], image, u, span);
        t.pictures.getPtr(key).?.ready = true;
        return true;
    }

    pub fn pictureTrim(c: *Canvas, limit_bytes: u64) void {
        c.atlas.pictureTrim(limit_bytes);
        if (comptime features.needs_glass_pipeline) glass.restStores(c);
        if (c.owns) return;
        while (c.layers.items.len > c.used_layers) {
            if (c.target.recording) c.target.hold(layer_parts) catch c.target.settle();
            c.drop(c.layers.pop().?);
        }
        sheets.clean(c);
        _ = c.target.trim(targets.staging_keep);
    }

    pub fn rest(c: *Canvas) bool {
        const t = c.target;
        if (t.recording or t.changed() or t.exports.len > 0) return false;
        if (!t.trim(targets.staging_keep)) return true;
        if (c.spares) c.spare(tex.rest_share);
        var done: u64 = 0;
        for (&c.scenes) |*s| for (s.now.nodes.items, 0..) |*n, at| {
            if (!n.layered()) continue;
            const room = c.layerFit(s, @intCast(at));
            const key = s.layerKey(@intCast(at), room.box);
            if (key == 0) continue;
            for (c.layers.items) |*layer| {
                if (layer.key != key) continue;
                const shape = layer.smaller(room.need) orelse continue;
                const texels = @as(u64, shape.width) * shape.height;
                const bytes = texels * @as(u64, if (n.blur > 0) 8 else 4);
                if (tex.deferred(done, bytes)) continue;
                c.refit(layer, shape, n.blur > 0) catch continue;
                done += bytes;
            }
        };
        t.send() catch return false;
        return done > 0;
    }

    fn refit(c: *Canvas, layer: *Layer, shape: targets.Shape, blurred: bool) !void {
        const t = c.target;
        try t.hold(glass_parts);
        var image = try Image.create(t.device, shape, gpu.color_format, layer_usage);
        errdefer image.destroy(t.device);
        const set = try c.pipelines.textureSet(image.view);
        errdefer c.pipelines.free(set);
        var soft: Image = .{};
        if (blurred) soft = try Image.create(t.device, shape, gpu.color_format, layer_usage);
        errdefer soft.destroy(t.device);
        const soft_set = if (blurred) try c.pipelines.textureSet(soft.view) else null;
        errdefer if (blurred) c.pipelines.free(soft_set);
        try c.crop(&layer.image, &image);
        if (blurred) try c.crop(&layer.soft, &soft);
        c.drop(layer.*);
        layer.image = image;
        layer.set = set;
        layer.soft = soft;
        layer.soft_set = soft_set;
        layer.bound = .{};
    }

    fn crop(c: *Canvas, from: *Image, to: *Image) !void {
        const t = c.target;
        try t.move(from, source_layout);
        try t.move(to, write_layout);
        const part = targets.sublayers(0, 0, 1);
        const copy = vk.VkImageCopy{
            .srcSubresource = part,
            .dstSubresource = part,
            .extent = .{ .width = to.width, .height = to.height, .depth = 1 },
        };
        const buffer = try t.commands();
        const d = &t.device.d;
        d.vkCmdCopyImage(buffer, from.handle, source_layout, to.handle, write_layout, 1, &copy);
        try t.move(to, read_layout);
    }

    pub fn largest(c: *const Canvas) [5]Layer {
        var top: [5]Layer = @splat(.{});
        for (c.layers.items) |layer| {
            var next = layer;
            for (&top) |*place| {
                if (next.held() > place.held()) std.mem.swap(Layer, place, &next);
            }
        }
        return top;
    }

    pub fn trim(c: *Canvas) Allocator.Error!void {
        const t = c.target;
        if (!t.trim(0)) return;
        for (c.layers.items) |layer| c.drop(layer);
        sheets.clean(c);
        glass.freeStores(c);
        c.layers.clearAndFree(c.gpa);
        const whole = for (c.scenes) |s| {
            if (!s.diff) break false;
        } else true;
        if (whole and t.exports.len == 0) {
            t.retire(.{ .image = t.canvas });
            t.canvas = .{};
        }
        try c.atlas.trim();
    }

    pub fn tapped(c: *Canvas) zui.Error!?zui.Tap {
        const found = c.target.tapped() catch return error.Unavailable;
        const shot = found orelse return null;
        const rects: []const zui.Box = @ptrCast(shot.rects[0..shot.count]);
        return .{ .ns = shot.ns, .rects = rects, .pixels = shot.buffer.bytes[0..shot.bytes] };
    }

    pub fn memory(c: *const Canvas) zui.Memory {
        const t = c.target;
        var m: zui.Memory = .{ .canvas = t.canvas.footprint, .images = @intCast(t.frames.len) };
        if (t.exports.len > 0) m.canvas = 0;
        for (t.exports) |b| m.canvas += b.image.footprint;
        for (t.frames) |image| m.swapchain += @as(u64, image.width) * image.height * 4;
        for (c.atlas.arrays, c.atlas.held) |image, class| {
            if (class == tex.empty) continue;
            m.chunks += 1;
            const kind = switch (class) {
                tex.glyphs, tex.color_glyphs => &m.glyphs,
                tex.paths => &m.paths,
                else => &m.pictures,
            };
            kind.* += image.footprint;
        }
        for (c.layers.items) |layer| m.layers += layer.held();
        for (c.sheets.items) |sheet| m.layers += sheet.spare();
        for (t.blocks.items) |block| m.layers += block.spare();
        m.layers += c.backdrop.held() + c.glass.held();
        if (comptime world_on) m.layers += c.panes.held();
        m.records += c.glass.buffer.footprint;
        for (c.stores) |store| m.records += store.buffer.footprint;
        for (t.slots) |slot| m.staging += slot.staging.footprint;
        for (t.shots) |shot| m.taps += shot.buffer.footprint;
        return m;
    }

    pub fn buffers(c: *Canvas) []const zui.Buffer {
        const t = c.target;
        for (t.exports, c.exported[0..t.exports.len]) |b, *out| out.* = .{
            .fd = b.fd,
            .width = b.image.width,
            .height = b.image.height,
            .stride = b.stride,
            .offset = b.offset,
            .modifier = b.modifier,
            .format = exports.fourcc,
        };
        return c.exported[0..t.exports.len];
    }

    pub fn released(c: *Canvas, index: u8) void {
        if (index < c.target.exports.len) c.target.exports[index].held = false;
    }

    pub fn gpuTime(c: *Canvas) u64 {
        return c.target.elapsed();
    }

    pub fn frame(c: *Canvas, now_ns: u64, background: zui.Color) zui.Frame {
        c.target.now_ns = now_ns;
        c.target.laps.start();
        c.atlas.collect();
        c.atlas.textures.start();
        defer c.atlas.textures.running = false;
        c.atlas.textures.frame += 1;
        var active = false;
        for (&c.scenes) |*s| active = s.advance(now_ns) or active;
        if (now_ns -% c.epoch_ns > epoch_limit_ns) {
            c.epoch_ns = now_ns;
            for (&c.scenes) |*s| s.moved = true;
        }
        c.glass.used = 0;
        c.glass.planned = false;
        const seconds: f64 = @floatFromInt(now_ns -% c.epoch_ns);
        c.now = @floatCast(seconds / std.time.ns_per_s);
        if (comptime world_on) c.target.whole = c.target.whole or c.world != null;
        const loaded = c.still() or !std.meta.isError(c.upload());
        c.damageAll();
        c.target.laps.end(.upload);
        var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
        shown.drawn = c.show(loaded, background, &shown);
        const unread = c.target.unread > 0;
        shown.more = active or c.atlas.textures.pending() or c.target.changed() or unread;
        for (&c.scenes) |*s| shown.step_ns = @min(shown.step_ns, s.step_ns);
        shown.clear = c.target.blended;
        shown.buffer = c.target.shown;
        shown.fence = c.target.fence;
        c.target.shown = null;
        c.target.fence = -1;
        const share: u32 = if (c.atlas.textures.uploaded == 0) quiet_share else busy_share;
        if (c.spares) c.spare(share);
        c.target.laps.end(.after);
        c.target.laps.tell();
        return shown;
    }

    fn still(c: *const Canvas) bool {
        const t = c.target;
        if (t.changed() or t.recording or t.unread > 0 or t.exports.len > 0) return false;
        for (&c.scenes) |*s| if (s.whole or s.damage.items.len > 0) return false;
        for (&c.atlas.textures.slots, c.atlas.held) |*slots, class| {
            if (slots.class != class) return false;
        }
        return c.atlas.textures.uploads.items.len == 0;
    }

    fn spare(c: *Canvas, share: u32) void {
        const t = &c.atlas.textures;
        const class = t.needy(share) orelse return;
        const index = for (t.slots, 0..) |slots, at| {
            if (slots.class == tex.empty) break at;
        } else return;
        t.slots[index].layers = t.depth(class);
        t.slots[index].class = class;
        c.atlas.sync(index) catch t.clear(@intCast(index));
    }

    fn upload(c: *Canvas) !void {
        c.copying = false;
        const t = &c.atlas.textures;
        try c.atlas.own(c.target);
        const busy = c.target.changed() or for (&c.scenes) |*s| {
            if (s.whole or s.damage.items.len > 0) break true;
        } else false;
        t.arrange(busy);
        for (0..pipes.arrays) |index| try c.atlas.sync(index);
        for (0..2) |phase| {
            var kept: usize = 0;
            var wrote = false;
            var at: usize = 0;
            while (at < t.uploads.items.len) {
                const group = tex.strip(t.uploads.items[at..]);
                at += group.len;
                const u = group[0];
                const wanted = (u.bytes.len == 0) == (phase == 0);
                const capped = u.key != null and !u.immediate;
                const late = u.waits or (capped and tex.deferred(t.uploaded, u.bytes.len));
                if (!wanted or late or std.meta.isError(c.recordStrip(group))) {
                    std.mem.copyForwards(tex.Upload, t.uploads.items[kept..], group);
                    kept += group.len;
                    continue;
                }
                wrote = true;
                for (group) |one| t.sent(one);
            }
            t.uploads.shrinkRetainingCapacity(kept);
            if (phase > 0 or !wrote) continue;
            try c.guard(transfer, transfer_write, transfer, transfer_access);
        }
        for (&c.scenes, 0..) |*s, index| {
            if (s.moved) try s.records(c.epoch_ns, &c.transforms[index], &c.motions[index]);
        }
        for (std.enums.values(Record)) |table| try c.write(table);
        for (&c.scenes) |*s| {
            if (s.fresh and !s.keeps) s.now.gradients.clearRetainingCapacity();
            s.fresh = false;
            s.moved = false;
        }
        if (c.copying) try c.guard(transfer, transfer_write, shader_stages, shader_read);
    }

    fn write(c: *Canvas, table: Record) !void {
        const store = &c.stores[@backingInt(table)];
        var counts = store.used;
        var parts: [4]?[]const u8 = @splat(null);
        var fresh: [4]bool = undefined;
        const bytes = std.mem.sliceAsBytes;
        const moving = table == .transforms or table == .motions;
        for (&c.scenes, &parts, &counts, &fresh, 0..) |*s, *part, *count, *rewritten, index| {
            rewritten.* = if (moving) s.moved else s.fresh;
            if (table == .instances) {
                count.* = @intCast(s.now.instances.items.len);
                continue;
            }
            if (!rewritten.*) continue;
            part.* = switch (table) {
                .instances => unreachable,
                .transforms => bytes(c.transforms[index].items),
                .clips => bytes(s.now.clips.items),
                .gradients => bytes(s.now.gradients.items),
                .motions => bytes(c.motions[index].items),
            };
            count.* = @intCast(part.*.?.len / strides[@backingInt(table)]);
        }
        try c.fit(table, counts, fresh);
        for (parts, counts, 0..) |part, count, index| {
            store.used[index] = count;
            if (part) |data| try c.put(table, store.base[index], data);
        }
    }

    fn guard(
        c: *Canvas,
        from: vk.VkPipelineStageFlags,
        before: vk.VkAccessFlags,
        to: vk.VkPipelineStageFlags,
        after: vk.VkAccessFlags,
    ) !void {
        const info = vk.VkMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .srcAccessMask = before,
            .dstAccessMask = after,
        };
        const buffer = try c.target.commands();
        c.target.device.d.vkCmdPipelineBarrier(buffer, from, to, 0, 1, &info, 0, null, 0, null);
    }

    fn put(c: *Canvas, table: Record, at: u64, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        const store = &c.stores[@backingInt(table)];
        try c.startCopy();
        const span = try c.target.reserve(bytes.len, 16);
        @memcpy(span.bytes[0..bytes.len], bytes);
        const stride = strides[@backingInt(table)];
        const region = vk.VkBufferCopy{
            .srcOffset = span.offset,
            .dstOffset = at * stride,
            .size = bytes.len,
        };
        const buffer = try c.target.commands();
        c.target.device.d.vkCmdCopyBuffer(buffer, span.buffer, store.buffer.handle, 1, &region);
    }

    pub fn ship(c: *Canvas, one: ?usize, areas: []const zui.Rect, from: ?u16) !void {
        c.copying = false;
        const lo = one orelse 0;
        const hi = if (one) |i| i + 1 else c.scenes.len;
        for (areas) |area| {
            for (lo..hi) |index| try c.shipScene(index, area, from);
        }
        if (c.copying) try c.guard(transfer, transfer_write, shader_stages, shader_read);
    }

    fn shipScene(c: *Canvas, index: usize, area: zui.Rect, from: ?u16) !void {
        const s = &c.scenes[index];
        const total = s.now.instances.items.len;
        if (total == 0) return;
        const mark = c.steps.items.len;
        defer c.steps.shrinkRetainingCapacity(mark);
        try s.steps(area, from, &c.steps);
        const base = c.stores[@backingInt(Record.instances)].base[index];
        for (c.steps.items[mark..]) |step| {
            const range = switch (step) {
                .draw => |r| r,
                .layer, .backdrop => continue,
            };
            if (range.count == 0) continue;
            var p: usize = range.first >> 8;
            const last = @as(usize, range.first) + range.count - 1;
            const p1 = @min(last >> 8, (total - 1) >> 8);
            while (p <= p1) {
                if ((s.sent.items[p >> 6] >> @intCast(p & 63)) & 1 != 0) {
                    p += 1;
                    continue;
                }
                var end_p = p + 1;
                while (end_p <= p1) : (end_p += 1) {
                    if ((s.sent.items[end_p >> 6] >> @intCast(end_p & 63)) & 1 != 0) break;
                }
                const first_i = p << 8;
                const end_i = @min(end_p << 8, total);
                const bytes = std.mem.sliceAsBytes(s.now.instances.items[first_i..end_i]);
                try c.put(.instances, @as(u64, base) + first_i, bytes);
                while (p < end_p) : (p += 1) {
                    s.sent.items[p >> 6] |= @as(u64, 1) << @intCast(p & 63);
                }
            }
        }
    }

    fn startCopy(c: *Canvas) !void {
        if (c.copying) return;
        c.copying = true;
        const before = transfer_write | shader_read;
        try c.guard(transfer | shader_stages, before, transfer, transfer_access);
    }

    fn fit(c: *Canvas, table: Record, counts: [4]u32, fresh: [4]bool) !void {
        const s = &c.stores[@backingInt(table)];
        const exists = s.buffer.handle != null;
        var cap = s.cap;
        var grow = !exists;
        for (&cap, counts) |*room, count| {
            if (exists and count <= room.*) continue;
            room.* = std.mem.alignForward(u32, @max(count, room.* * 2, 64), store_step);
            grow = true;
        }
        if (!grow) return;
        var base: [4]u32 = undefined;
        var total: u32 = 0;
        for (&base, cap) |*b, room| {
            b.* = total;
            total += room;
        }
        const stride = strides[@backingInt(table)];
        try c.target.hold(1);
        var larger = try targets.Buffer.create(c.target.device, total * stride, store_usage, true);
        errdefer larger.destroy(c.target.device);
        var regions: [4]vk.VkBufferCopy = undefined;
        var moved: u32 = 0;
        for (s.used, s.base, base, fresh) |used, from, to, rewritten| {
            if (used == 0 or rewritten) continue;
            regions[moved] = .{
                .srcOffset = @as(u64, from) * stride,
                .dstOffset = @as(u64, to) * stride,
                .size = @as(u64, used) * stride,
            };
            moved += 1;
        }
        if (moved > 0) {
            try c.startCopy();
            const buffer = try c.target.commands();
            const d = &c.target.device.d;
            d.vkCmdCopyBuffer(buffer, s.buffer.handle, larger.handle, moved, &regions);
        }
        if (exists) c.target.retire(.{ .buffer = s.buffer });
        s.buffer = larger;
        s.cap = cap;
        s.base = base;
        c.stale = true;
    }

    fn recordStrip(c: *Canvas, group: []const tex.Upload) !void {
        if (group.len == 1) return c.record(group[0]);
        const image = &c.atlas.arrays[group[0].texture];
        try c.target.move(image, write_layout);
        const texel = tex.texelBytes(c.atlas.held[group[0].texture]);
        var width: u32 = 0;
        var height: u32 = 0;
        for (group) |u| width += u.width + 1;
        for (group) |u| height = @max(height, u.height);
        const span = try c.target.reserve(@as(usize, width) * height * texel, 16);
        var to = span.bytes;
        for (0..height) |line| for (group) |u| {
            const long = if (line < u.height) u.width * texel else 0;
            const whole = (u.width + 1) * texel;
            if (long != 0) @memcpy(to[0..long], u.bytes[line * u.row ..][0..long]);
            @memset(to[long..whole], 0);
            to += whole;
        };
        const region = vk.VkBufferImageCopy{
            .bufferOffset = span.offset,
            .imageSubresource = targets.sublayers(0, group[0].layer, 1),
            .imageOffset = .{ .x = @intCast(group[0].x), .y = @intCast(group[0].y), .z = 0 },
            .imageExtent = .{ .width = width, .height = height, .depth = 1 },
        };
        const buffer = try c.target.commands();
        const d = &c.target.device.d;
        d.vkCmdCopyBufferToImage(buffer, span.buffer, image.handle, write_layout, 1, &region);
    }

    fn record(c: *Canvas, u: tex.Upload) !void {
        const image = &c.atlas.arrays[u.texture];
        try c.target.move(image, write_layout);
        const d = &c.target.device.d;
        if (u.bytes.len == 0) return c.wipe(image, u.layer);
        const class = c.atlas.held[u.texture];
        if (class == tex.surface_class) {
            const span = try c.target.reserve(u.bytes.len, 16);
            @memcpy(span.bytes[0..u.bytes.len], u.bytes);
            const region = vk.VkBufferImageCopy{
                .bufferOffset = span.offset,
                .bufferRowLength = u.row / 4,
                .imageSubresource = targets.sublayers(0, u.layer, 1),
                .imageOffset = .{ .x = @intCast(u.x), .y = @intCast(u.y), .z = 0 },
                .imageExtent = .{ .width = u.width, .height = u.height, .depth = 1 },
            };
            const buffer = try c.target.commands();
            d.vkCmdCopyBufferToImage(buffer, span.buffer, image.handle, write_layout, 1, &region);
            return;
        }
        const k = tex.chunk(class);
        if (u.key != null and !k.block and (u.width < k.side or u.height < k.side)) {
            try c.wipe(image, u.layer);
            try c.guard(transfer, transfer_write, transfer, transfer_access);
        }
        const span = try c.target.reserve(u.bytes.len, 16);
        @memcpy(span.bytes[0..u.bytes.len], u.bytes);
        try c.copyLevels(class, image, u, span);
        if (u.key != null and !k.block) try c.mips(image, u);
    }

    fn copyLevels(c: *Canvas, class: u8, image: *Image, u: tex.Upload, span: targets.Span) !void {
        const block = tex.chunk(class).block;
        var regions: [16]vk.VkBufferImageCopy = undefined;
        var offset = span.offset;
        for (regions[0..u.levels], 0..) |*region, level| {
            const shift: u5 = @intCast(level);
            const extent = [2]u32{ @max(1, u.width >> shift), @max(1, u.height >> shift) };
            region.* = .{
                .bufferOffset = offset,
                .bufferRowLength = if (block or level > 0) 0 else u.row / tex.texelBytes(class),
                .imageSubresource = targets.sublayers(level, u.layer, 1),
                .imageOffset = .{ .x = @intCast(u.x), .y = @intCast(u.y), .z = 0 },
                .imageExtent = .{ .width = extent[0], .height = extent[1], .depth = 1 },
            };
            offset += tex.levelBytes(block, u.width, u.height, level);
        }
        const buffer = try c.target.commands();
        const copy = c.target.device.d.vkCmdCopyBufferToImage;
        copy(buffer, span.buffer, image.handle, write_layout, u.levels, &regions);
    }

    fn wipe(c: *Canvas, image: *Image, layer: u32) !void {
        const zero: vk.VkClearColorValue = .{ .float32 = .{ 0, 0, 0, 0 } };
        const range = targets.subrange(0, image.levels, layer, 1);
        const buffer = try c.target.commands();
        const handle = image.handle;
        c.target.device.d.vkCmdClearColorImage(buffer, handle, write_layout, &zero, 1, &range);
    }

    pub fn mips(c: *Canvas, image: *Image, u: tex.Upload) !void {
        const t = c.target;
        const d = &t.device.d;
        if (u.levels >= image.levels) return;
        const corner = vk.VkOffset3D{ .x = 0, .y = 0, .z = 0 };
        const shift: u5 = @intCast(u.levels - 1);
        const top = [2]u32{ u.width >> shift, u.height >> shift };
        var size = [2]i32{ @intCast(@max(1, top[0])), @intCast(@max(1, top[1])) };
        for (u.levels..image.levels) |level| {
            const above = level - 1;
            const range = targets.subrange(above, 1, u.layer, 1);
            try t.barrier(image.handle, range, write_layout, source_layout);
            const next = [2]i32{ @divTrunc(size[0] + 1, 2), @divTrunc(size[1] + 1, 2) };
            const blit = vk.VkImageBlit{
                .srcSubresource = targets.sublayers(above, u.layer, 1),
                .srcOffsets = .{ corner, .{ .x = size[0], .y = size[1], .z = 1 } },
                .dstSubresource = targets.sublayers(level, u.layer, 1),
                .dstOffsets = .{ corner, .{ .x = next[0], .y = next[1], .z = 1 } },
            };
            const buffer = try t.commands();
            const linear = vk.VK_FILTER_LINEAR;
            const h = image.handle;
            d.vkCmdBlitImage(buffer, h, source_layout, h, write_layout, 1, &blit, linear);
            size = next;
        }
        const done = targets.subrange(u.levels - 1, image.levels - u.levels, u.layer, 1);
        try t.barrier(image.handle, done, source_layout, write_layout);
    }

    fn bind(c: *Canvas) !void {
        const t = c.target;
        for (&c.atlas.arrays) |*image| {
            if (image.handle != null) try t.move(image, read_layout);
        }
        try t.move(&c.atlas.blank, read_layout);
        if (!c.stale and c.version == c.atlas.version) return;
        c.version = c.atlas.version;
        var handles: [pipes.stores]vk.VkBuffer = undefined;
        for (&handles, c.stores) |*buffer, store| buffer.* = store.buffer.handle;
        var views: [pipes.arrays]vk.VkImageView = undefined;
        for (&views, c.atlas.arrays) |*view, image| {
            view.* = if (image.handle != null) image.view else c.atlas.blank.view;
        }
        try t.hold(1);
        const set = try c.pipelines.mainSet(handles, views);
        if (c.set != null) t.retire(.{ .set = c.set });
        c.set = set;
        c.stale = false;
    }

    pub fn show(c: *Canvas, loaded: bool, background: zui.Color, shown: *zui.Frame) bool {
        const t = c.target;
        defer c.atlas.disown(t);
        const ready = loaded and t.changed() and (t.begin() catch |failure|
            (failure != error.Busy and gpu.failedOnce("Target.begin", failure)));
        t.laps.end(.acquire);
        if (!ready or std.meta.isError(c.draw(background, shown))) {
            t.send() catch {};
            return false;
        }
        const all = t.whole or t.fresh;
        const rects: []const zui.Box = if (all) &.{} else @ptrCast(t.damage[0..t.damaged]);
        t.present() catch |failure| return gpu.failedOnce("Target.present", failure);
        t.laps.end(.present);
        shown.rects = rects;
        if (!c.pipelines.warmed) c.warm() catch |failure| {
            c.pipelines.warmed = failure != error.Busy;
            if (failure != error.Busy) _ = gpu.failedOnce("Canvas.warm", failure);
        };
        if (comptime world_on) {
            if (!all) pacing.takeNext(t);
        }
        return true;
    }

    fn warm(c: *Canvas) !void {
        const t = c.target;
        _ = try c.pipelines.filter();
        var coded = tex.pictures;
        while (!tex.chunk(coded).block) coded += 1;
        const usage = vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT |
            vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        for ([_]u8{ tex.glyphs, tex.pictures, coded }) |class| {
            const k = tex.chunk(class);
            if (k.block and !t.device.compressed) continue;
            var shape: targets.Shape = .{ .width = 4, .height = 4, .array = true };
            shape.levels = @min(k.levels, 2);
            const span = try t.reserve(64, 16);
            try t.hold(1);
            var image = try Image.create(t.device, shape, k.format, usage);
            defer t.retire(.{ .image = image });
            try t.move(&image, write_layout);
            if (!k.block) try c.wipe(&image, 0);
            try c.guard(transfer, transfer_write, transfer, transfer_access);
            const u: tex.Upload = .{ .texture = 0, .layer = 0, .width = 4, .height = 4, .row = 16 };
            try c.copyLevels(class, &image, u, span);
            if (!k.block) try c.mips(&image, u);
        }
        try t.send();
        c.pipelines.warmed = true;
    }

    pub fn draw(c: *Canvas, background: zui.Color, shown: *zui.Frame) !void {
        const t = c.target;
        try c.bind();
        const whole = vk.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = t.canvas.width, .height = t.canvas.height },
        };
        const areas = if (t.whole) (&whole)[0..1] else t.damage[0..t.damaged];
        var logicals: [targets.damage_limit]zui.Rect = undefined;
        for (areas, logicals[0..areas.len]) |area, *rect| {
            const box = targets.boxOf(area);
            const sides = @Vector(4, i32){ box.x, box.y, box.w, box.h };
            rect.* = c.logical(@floatFromInt(sides));
        }
        const rects = logicals[0..areas.len];
        var used: u16 = 0;
        for (&c.scenes) |*s| {
            const nodes = s.now.nodes.items;
            for (nodes, 0..) |*n, at| {
                n.image = model.none;
                if (!n.layered() or bare(nodes, at)) continue;
                var up = n.parent;
                while (up != model.none and !nodes[up].layered()) up = nodes[up].parent;
                const inner = up != model.none and nodes[up].image != model.none;
                const box = c.edge(s.clipped(@intCast(at))).rect;
                if (!inner and !model.touches(box, rects)) continue;
                n.image = used;
                used += 1;
            }
        }
        c.used_layers = used;
        while (c.layers.items.len < used) try c.layers.append(c.gpa, .{});
        while (!c.owns and c.layers.items.len > layered(&c.scenes)) {
            try t.hold(layer_parts);
            c.drop(c.layers.pop().?);
        }
        for (c.layers.items) |*layer| layer.taken = false;
        for ([2]bool{ true, false }) |claim| for (&c.scenes) |*s| {
            for (s.now.nodes.items, 0..) |*n, at| {
                const wants = if (claim) n.image != model.none else n.image == unclaimed;
                if (wants) n.image = c.layerSlot(s, @intCast(at), claim);
            }
        };
        t.laps.end(.draw);
        try sheets.furnish(c);
        t.laps.end(.made);
        try c.paintLayers(rects, shown);
        t.laps.end(.layers);
        const clear = if (comptime world_on)
            try worlds.ground(c, cleared(t.blended, background), shown)
        else
            cleared(t.blended, background);
        const view = [2]f32{ @floatFromInt(t.canvas.width), @floatFromInt(t.canvas.height) };
        for (areas, rects) |area, rect| {
            const buffer = try t.draw(&t.canvas, clear, area);
            for (&c.scenes, 0..) |*s, index| {
                const pass: Pass = .{
                    .buffer = buffer,
                    .scene = index,
                    .view = view,
                    .origin = @splat(0),
                    .target = &t.canvas,
                    .area = area,
                };
                try c.run(pass, s, rect, null, shown);
            }
            t.drawn();
        }
    }

    pub fn edge(c: *const Canvas, k: ?zui.Clip) zui.Clip {
        const s = c.size.scale;
        const w: f32 = @floatFromInt(c.target.width);
        const h: f32 = @floatFromInt(c.target.height);
        return k orelse .{ .rect = .{ .w = w / s, .h = h / s } };
    }

    pub fn logical(c: *const Canvas, sides: @Vector(4, f32)) zui.Rect {
        const at = sides / @as(@Vector(4, f32), @splat(c.size.scale));
        return .{ .x = at[0], .y = at[1], .w = at[2], .h = at[3] };
    }

    fn paintLayers(c: *Canvas, rects: []const zui.Rect, shown: *zui.Frame) !void {
        const t = c.target;
        var level: u8 = 0;
        for (&c.scenes, 0..) |*s, index| for (s.now.nodes.items, 0..) |*n, at| {
            if (n.image == model.none) continue;
            const layer = &c.layers.items[n.image];
            const group: u16 = @intCast(at);
            const room = c.layerFit(s, group);
            layer.box = room.box;
            if (layer.key != 0 and layer.key == layer.want) continue;
            layer.key = 0;
            layer.down = room.down;
            layer.tag = n.tag;
            if (comptime world_on) worlds.told(layer, n);
            try c.ship(index, &.{c.logical(room.box)}, group);
            if (layer.cell != null) continue;
            level = @max(level, n.depth);
            try t.move(&layer.image, color_layout);
            if (n.blur > 0) try t.move(&layer.soft, color_layout);
        };
        try c.ship(null, rects, null);
        try sheets.paint(c, shown);
        while (level > 0) : (level -= 1) {
            for (std.enums.values(Stage)) |stage| try c.advance(level, stage, shown);
        }
    }

    fn advance(c: *Canvas, level: u8, stage: Stage, shown: *zui.Frame) !void {
        const t = c.target;
        for (&c.scenes, 0..) |*s, index| for (s.now.nodes.items, 0..) |*n, at| {
            if (n.image == model.none or n.depth != level) continue;
            const layer = &c.layers.items[n.image];
            if (layer.key != 0 or layer.cell != null) continue;
            switch (stage) {
                .paint => try c.paint(s, index, @intCast(at), null, shown),
                .painted => try t.move(&layer.image, read_layout),
                .blur => if (n.blur > 0) {
                    const wide: f32 = @floatFromInt(layer.span()[0]);
                    const step = n.blur * c.size.scale / 12 / wide;
                    const most = layer.limit(layer.image);
                    try c.smear(layer.set, &layer.soft, .{ step, 0 }, most);
                },
                .ready => {
                    if (n.blur > 0) {
                        const high: f32 = @floatFromInt(layer.span()[1]);
                        const step = n.blur * c.size.scale / 12 / high;
                        const most = layer.limit(layer.soft);
                        try c.smear(layer.soft_set, &layer.image, .{ 0, step }, most);
                    }
                    layer.key = layer.want;
                },
            }
        };
    }

    pub fn paint(
        c: *Canvas,
        s: *Scene,
        index: usize,
        at: u16,
        row: ?u32,
        shown: *zui.Frame,
    ) !void {
        const t = c.target;
        const layer = &c.layers.items[s.now.nodes.items[at].image];
        const room = c.layerFit(s, at);
        const area = c.logical(room.box);
        const full = vk.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = layer.image.width, .height = layer.image.height },
        };
        const alone = row == null;
        const top = row orelse 0;
        const clear: [4]f32 = @splat(0);
        const buffer = try if (alone) t.draw(&layer.image, clear, full) else t.commands();
        const tight = for (s.now.nodes.items[@as(usize, at) + 1 ..]) |child| {
            if (child.parent == model.none or child.parent < at) break true;
            if (child.hasBackdrop()) break false;
        } else true;
        const view_px = if (tight) room.need else [2]u32{ layer.image.width, layer.image.height };
        const cut = vk.VkRect2D{
            .offset = .{ .x = 0, .y = @intCast(top) },
            .extent = .{ .width = room.need[0], .height = room.need[1] },
        };
        if (tight) {
            const vp = vk.VkViewport{
                .x = 0,
                .y = @floatFromInt(top),
                .width = @floatFromInt(room.need[0]),
                .height = @floatFromInt(room.need[1]),
                .minDepth = 0,
                .maxDepth = 1,
            };
            t.device.d.vkCmdSetViewport(buffer, 0, 1, &vp);
        }
        t.device.d.vkCmdSetScissor(buffer, 0, 1, &cut);
        const span = [2]u32{ view_px[0] * room.down, view_px[1] * room.down };
        const pass: Pass = .{
            .buffer = buffer,
            .scene = index,
            .view = .{ @floatFromInt(span[0]), @floatFromInt(span[1]) },
            .origin = .{ room.box[0], room.box[1] },
            .target = &layer.image,
            .area = cut,
            .viewport = view_px,
        };
        try c.run(pass, s, area, at, shown);
        if (alone) t.drawn();
    }

    pub fn layerFit(c: *const Canvas, s: *const Scene, at: u16) Fit {
        const nodes = s.now.nodes.items;
        const rect = c.edge(s.within(at, nodes[at].inner)).rect;
        const corners = c.deviceBox(rect);
        const free = nodes[at].inner != nodes[at].clip;
        const low: i32 = if (free) -pixel_limit else 0;
        const wide: i32 = if (free) pixel_limit else @intCast(c.target.width);
        const high: i32 = if (free) pixel_limit else @intCast(c.target.height);
        const left = std.math.clamp(corners[0], low, wide - 1);
        const top = std.math.clamp(corners[1], low, high - 1);
        const right = std.math.clamp(corners[2], left + 1, wide);
        const bottom = std.math.clamp(corners[3], top + 1, high);
        const down = glass.shrink(nodes[at].blur * c.size.scale);
        var start: f32 = @floatFromInt(top);
        var size = [2]u32{ @intCast(right - left), @intCast(bottom - top) };
        if (down > 1 and top == corners[1] and bottom == corners[3] and drifts(nodes, at)) {
            start = rect.y * c.size.scale;
            const long = @ceil(rect.h * c.size.scale - 1.0 / 256.0);
            size[1] = @intFromFloat(@max(1, long));
        }
        return .{
            .box = .{ @floatFromInt(left), start, @floatFromInt(size[0]), @floatFromInt(size[1]) },
            .need = .{ (size[0] + down - 1) / down, (size[1] + down - 1) / down },
            .down = down,
        };
    }

    fn layerSlot(c: *Canvas, s: *const Scene, at: u16, claim: bool) u16 {
        const room = c.layerFit(s, at);
        const key = s.layerKey(at, room.box);
        const small = sheets.packs(s.now.nodes.items, at, room.need);
        var chosen: usize = 0;
        var least: u64 = std.math.maxInt(u64);
        const matched = for (c.layers.items, 0..) |item, index| {
            if (item.taken) continue;
            if (key != 0 and key == item.key) {
                chosen = index;
                break true;
            }
            if (claim) continue;
            const grows = (item.cell != null) != small or
                item.image.width < room.need[0] or item.image.height < room.need[1];
            const area = @as(u64, item.image.width) * item.image.height;
            const cost = (@as(u64, @intFromBool(grows)) << 48) | area;
            if (cost < least) {
                least = cost;
                chosen = index;
            }
        } else false;
        if (claim and !matched) return unclaimed;
        const layer = &c.layers.items[chosen];
        layer.taken = true;
        layer.want = key;
        return @intCast(chosen);
    }

    pub fn soften(c: *Canvas, layer: *Layer, reach: f32) !void {
        const t = c.target;
        const down = @max(1, glass.shrink(reach) / layer.down);
        const width = @max(1, layer.image.width / down);
        const height = @max(1, layer.image.height / down);
        if (layer.soft.width != width or layer.soft.height != height) {
            try t.hold(2);
            const shape: targets.Shape = .{ .width = width, .height = height };
            var image = try Image.create(t.device, shape, gpu.color_format, layer_usage);
            errdefer image.destroy(t.device);
            const set = try c.pipelines.textureSet(image.view);
            if (layer.soft.handle != null) t.retire(.{ .image = layer.soft });
            if (layer.soft_set != null) t.retire(.{ .set = layer.soft_set });
            layer.soft = image;
            layer.soft_set = set;
        }
        const wide: f32 = @floatFromInt(layer.span()[0]);
        const most = layer.limit(layer.image);
        try c.smear(layer.set, &layer.soft, .{ reach / 12 / wide, 0 }, most);
    }

    pub fn smear(
        c: *Canvas,
        from: vk.VkDescriptorSet,
        to: *Image,
        step: [2]f32,
        most: [2]f32,
    ) !void {
        const zero: [4]f32 = @splat(0);
        var part = vk.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = to.width, .height = to.height },
        };
        try sheets.aim(c, from, to, zero, part);
        part.extent = sheets.extentOf(.{ to.width, to.height }, most);
        const size = @Vector(2, f32){ @floatFromInt(to.width), @floatFromInt(to.height) };
        try sheets.sweep(c, to, .{
            .size = size,
            .cut = part,
            .step = step,
            .most = most,
            .spot = .{ 0, 0, 1 / size[0], 1 / size[1] },
            .grain = grain,
        });
        c.target.drawn();
        try c.target.move(to, read_layout);
    }

    pub fn run(
        c: *Canvas,
        pass: Pass,
        s: *Scene,
        area: zui.Rect,
        from: ?u16,
        shown: *zui.Frame,
    ) !void {
        const first = c.steps.items.len;
        defer c.steps.shrinkRetainingCapacity(first);
        try s.steps(area, from, &c.steps);
        if (c.steps.items.len == first) return;
        try c.program(pass);
        const d = &c.target.device.d;
        const base = c.stores[@backingInt(Record.instances)].base[pass.scene];
        const layout = c.pipelines.program_layout;
        for (c.steps.items[first..]) |step| switch (step) {
            .draw => |range| {
                const at: u32 = base + range.first;
                const offset = @offsetOf(pipes.Push, "instance_base");
                d.vkCmdPushConstants(pass.buffer, layout, pipes.stages, offset, @sizeOf(u32), &at);
                d.vkCmdDraw(pass.buffer, 6, range.count, 0, 0);
                shown.instances += range.count;
                shown.draws += 1;
            },
            .layer => |at| {
                const n = s.now.nodes.items[at];
                if (n.image == model.none) continue;
                const own: ?zui.Clip = if (n.box()) |r| .{ .rect = r } else null;
                const clip = c.edge(if (n.fade == null) s.clipped(at) else own);
                try c.composite(pass, c.layers.items[n.image], 0, n.fade, .{ 1, 1 }, 1, clip);
                try c.program(pass);
            },
            .backdrop => |at| {
                if (comptime features.needs_glass_pipeline) {
                    if (try glass.drawPane(c, pass, s, at)) {
                        try c.program(pass);
                        continue;
                    }
                }
                if (comptime world_on) {
                    if (try backdrops.draw(c, pass, s, at)) {
                        try c.program(pass);
                        continue;
                    }
                }
                const n = s.now.nodes.items[at];
                const t = c.target;
                const sc = c.size.scale;
                const clip = c.edge(s.clipped(at));
                const b = c.deviceBox(clip.rect);
                const eff: ?glass.Effect = if (n.effect != model.none)
                    s.now.effects.items[n.effect]
                else
                    null;
                const blur_r = if (eff) |e| e.blurReach() else n.backdrop_blur;
                const pad: i32 = if (eff) |e|
                    e.padPixels(sc)
                else
                    @intFromFloat(@ceil(n.backdrop_blur * sc));
                const ox: i32 = @intFromFloat(pass.origin[0]);
                const oy: i32 = @intFromFloat(pass.origin[1]);
                const tw: i32 = @intCast(pass.target.width);
                const th: i32 = @intCast(pass.target.height);
                const x0 = std.math.clamp(b[0] - pad - ox, 0, tw);
                const y0 = std.math.clamp(b[1] - pad - oy, 0, th);
                const x1 = std.math.clamp(b[2] + pad - ox, x0, tw);
                const y1 = std.math.clamp(b[3] + pad - oy, y0, th);
                if (x1 <= x0 or y1 <= y0) continue;
                const w: u32 = @intCast(x1 - x0);
                const h: u32 = @intCast(y1 - y0);
                t.drawn();
                if (c.backdrop.image.width < w or c.backdrop.image.height < h) {
                    const shape: targets.Shape = .{
                        .width = std.mem.alignForward(u32, @max(w, c.backdrop.image.width), 4),
                        .height = std.mem.alignForward(u32, @max(h, c.backdrop.image.height), 4),
                    };
                    try c.stock(&c.backdrop, shape);
                }
                const spot = @Vector(4, i32){ ox + x0, oy + y0, x1 - x0, y1 - y0 };
                c.backdrop.box = @as(@Vector(4, f32), @floatFromInt(spot));
                try t.move(pass.target, source_layout);
                try t.move(&c.backdrop.image, write_layout);
                const ls = targets.sublayers(0, 0, 1);
                const copy = vk.VkImageCopy{
                    .srcSubresource = ls,
                    .srcOffset = .{ .x = x0, .y = y0, .z = 0 },
                    .dstSubresource = ls,
                    .dstOffset = .{ .x = 0, .y = 0, .z = 0 },
                    .extent = .{ .width = w, .height = h, .depth = 1 },
                };
                const src = pass.target.handle;
                const dst = c.backdrop.image.handle;
                d.vkCmdCopyImage(pass.buffer, src, source_layout, dst, write_layout, 1, &copy);
                try t.move(&c.backdrop.image, read_layout);
                if (blur_r > 0) try c.soften(&c.backdrop, blur_r * sc);
                _ = try t.draw(pass.target, null, pass.area);
                const tone = [2]f32{ n.tone[0] * n.hue[0], n.tone[1] * n.hue[1] };
                const a = n.alpha * n.shade;
                if (eff) |e| {
                    if (comptime features.needs_glass_pipeline) {
                        const span = c.backdrop.span();
                        const at_px = [2]f32{ c.backdrop.box[0], c.backdrop.box[1] };
                        const size = [2]f32{ @floatFromInt(span[0]), @floatFromInt(span[1]) };
                        try glass.composite(c, pass, &c.backdrop, e, a, clip, .{ at_px, size });
                    }
                } else {
                    try c.composite(pass, c.backdrop, n.backdrop_blur, null, tone, a, clip);
                }
                try c.program(pass);
            },
        };
    }

    pub fn program(c: *Canvas, pass: Pass) !void {
        const d = &c.target.device.d;
        const p = c.pipelines;
        const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.program());
        d.vkCmdBindDescriptorSets(pass.buffer, graphics, p.program_layout, 0, 1, &c.set, 0, null);
        var bases: [4]u32 = undefined;
        for (&bases, c.stores[1..]) |*base, store| base.* = store.base[pass.scene];
        const push: pipes.Push = .{
            .view = pass.view,
            .origin = pass.origin,
            .scale = c.size.scale,
            .now = c.now,
            .bases = bases,
        };
        const size = @sizeOf(pipes.Push);
        d.vkCmdPushConstants(pass.buffer, p.program_layout, pipes.stages, 0, size, &push);
    }

    pub fn composite(
        c: *Canvas,
        pass: Pass,
        layer: Layer,
        blur: f32,
        fade: ?[4]f32,
        tone: [2]f32,
        alpha: f32,
        k: zui.Clip,
    ) !void {
        const lim = pass.viewport orelse [2]u32{ pass.target.width, pass.target.height };
        var box: [4]i32 = undefined;
        var spot: [4]f32 = undefined;
        const share = @as(f32, @floatFromInt(lim[0])) / pass.view[0];
        const sight = model.widen(k.rect, blur + 1 / c.size.scale).ends();
        for (lim, layer.span(), pass.origin, 0..) |end, long, start, i| {
            const lo = (layer.box[i] - start) * share;
            const hi = (layer.box[i] + layer.box[i + 2] - start) * share;
            spot[i] = lo;
            spot[i + 2] = 1 / (@as(f32, @floatFromInt(long)) * share);
            const near = @max(lo, (sight[i] * c.size.scale - start) * share);
            const last = @min(hi, (sight[i + 2] * c.size.scale - start) * share);
            box[i] = @max(0, @as(i32, @intFromFloat(@floor(near))));
            box[i + 2] = @min(@as(i32, @intFromFloat(@ceil(last))), @as(i32, @intCast(end)));
        }
        const cut = targets.regionOf(zui.Region.edges(box).overlap(targets.boxOf(pass.area)));
        if (cut.extent.width == 0 or cut.extent.height == 0) return;
        const r = k.rect;
        const d = &c.target.device.d;
        const p = c.pipelines;
        const scale = c.size.scale;
        var at = [2]f32{ layer.box[0], layer.box[1] };
        var size = [2]f32{ @floatFromInt(layer.span()[0]), @floatFromInt(layer.span()[1]) };
        const whole = layer.cell != null or at[1] == @floor(at[1]);
        var part: [4]f32 = .{ 0, 0, 1, 1 };
        if (comptime world_on) part = layer.source;
        if (layer.cell) |cell| {
            const row: f32 = @floatFromInt(cell.sheet.top(cell.at) * layer.down);
            const high: f32 = @floatFromInt(cell.sheet.tall.height * layer.down);
            part = .{ 0, row / high, 1, size[1] / high };
            at[1] -= row;
            size[1] = high;
        }
        const unit = scale * share;
        const left, const top = .{ layer.box[0] * share, layer.box[1] * share };
        const widths: @Vector(4, f32) = fade orelse [4]f32{ 0, 0, 0, 0 };
        const spread = blur * scale / 12 / size[1];
        const most = if (blur > 0) layer.limit(layer.soft) else [2]f32{ 0, 0 };
        var values: pipes.Filter = .{
            .destination = .{
                2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
                2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
                2 * size[0] / pass.view[0],
                2 * size[1] / pass.view[1],
            },
            .edge_width = widths * @as(@Vector(4, f32), @splat(unit)),
            .edge_box = .{ r.x * unit - left, r.y * unit - top, r.w * unit, r.h * unit },
            .spot = spot,
            .source = part,
            .filter_value = .{ tone[0], tone[1], alpha, k.radius * unit },
            .blur = if (blur > 0) .{ 0, spread, most[0], most[1] } else @splat(0),
        };
        const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.filter());
        const filter = p.filter_layout;
        const source = if (blur > 0) &layer.soft_set else &layer.set;
        d.vkCmdBindDescriptorSets(pass.buffer, graphics, filter, 0, 1, source, 0, null);
        d.vkCmdSetScissor(pass.buffer, 0, 1, &cut);
        const ways: []const f32 = if (whole) &.{1} else &.{ 1, -1 };
        for (ways) |way| {
            values.destination[3] *= way;
            const bytes = @sizeOf(pipes.Filter);
            d.vkCmdPushConstants(pass.buffer, filter, pipes.stages, 0, bytes, &values);
            d.vkCmdDraw(pass.buffer, if (whole) 4 else 6, 1, 0, 0);
        }
        d.vkCmdSetScissor(pass.buffer, 0, 1, &pass.area);
    }

    pub fn warmGlass(c: *Canvas, see_through: bool) zui.Error!void {
        if (comptime !features.needs_glass_pipeline) return;
        _ = c.pipelines.filter() catch |failure| return gpu.unavailable("filter", failure);
        _ = c.pipelines.glass(false) catch |failure| return gpu.unavailable("glass", failure);
        if (see_through) _ = c.pipelines.glass(true) catch |failure|
            return gpu.unavailable("glass", failure);
    }

    pub fn stock(c: *Canvas, layer: *Layer, shape: targets.Shape) !void {
        const t = c.target;
        try t.hold(glass_parts);
        const drawn: vk.VkImageUsageFlags = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
        const copied: vk.VkImageUsageFlags = vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        const read: vk.VkImageUsageFlags =
            vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
        const usage = read | (if (shape.levels > 1) copied else drawn);
        var image = try Image.create(t.device, shape, gpu.color_format, usage);
        errdefer image.destroy(t.device);
        const set = try c.pipelines.textureSet(image.view);
        c.drop(layer.*);
        layer.* = .{ .image = image, .set = set };
    }
};

fn bare(nodes: []const model.Node, at: usize) bool {
    if (nodes[at].item_end > nodes[at].item_first) return false;
    for (nodes[at + 1 ..]) |n| {
        if (n.parent == model.none or n.parent < at) break;
        if (n.hasBackdrop()) return false;
    }
    return true;
}

fn drifts(nodes: []const model.Node, at: usize) bool {
    for (nodes[at..], at..) |*n, index| {
        if (index > at and (n.parent == model.none or n.parent < at)) break;
        if (n.hasBackdrop() or (n.layered() and n.blur <= 0)) return false;
    }
    return true;
}

pub fn layered(scenes: []const Scene) usize {
    var count: usize = 0;
    for (scenes) |*s| {
        for (s.now.nodes.items) |n| count += @intFromBool(n.layered());
    }
    return count;
}

fn pixel(value: f32) i32 {
    return @intFromFloat(std.math.clamp(value, -pixel_limit, pixel_limit));
}

test "pooled layer size leaves limit texel, paint pass, and composite scissor invariant" {
    const Mock = struct {
        var vp: vk.VkViewport = undefined;
        var paint_vp: vk.VkViewport = undefined;
        var scissors: [8]vk.VkRect2D = undefined;
        var sc_count: usize = 0;
        var push_view: [2]f32 = .{ 0, 0 };
        var draws: usize = 0;
        var grains: usize = 0;
        fn begin(_: vk.VkCommandBuffer, _: [*c]const vk.VkRenderingInfo) callconv(.c) void {}
        fn finish(_: vk.VkCommandBuffer) callconv(.c) void {}
        fn draw(_: vk.VkCommandBuffer, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {
            draws += 1;
        }
        fn view(
            _: vk.VkCommandBuffer,
            _: u32,
            _: u32,
            vps: [*c]const vk.VkViewport,
        ) callconv(.c) void {
            vp = vps[0];
        }
        fn cut(
            _: vk.VkCommandBuffer,
            _: u32,
            _: u32,
            areas: [*c]const vk.VkRect2D,
        ) callconv(.c) void {
            if (sc_count < scissors.len) {
                scissors[sc_count] = areas[0];
                sc_count += 1;
            }
        }
        fn pipe(
            _: vk.VkCommandBuffer,
            _: vk.VkPipelineBindPoint,
            _: vk.VkPipeline,
        ) callconv(.c) void {}
        fn sets(
            _: vk.VkCommandBuffer,
            _: vk.VkPipelineBindPoint,
            _: vk.VkPipelineLayout,
            _: u32,
            _: u32,
            _: [*c]const vk.VkDescriptorSet,
            _: u32,
            _: [*c]const u32,
        ) callconv(.c) void {}
        fn push(
            _: vk.VkCommandBuffer,
            _: vk.VkPipelineLayout,
            _: vk.VkShaderStageFlags,
            _: u32,
            size: u32,
            data: ?*const anyopaque,
        ) callconv(.c) void {
            if (size == @sizeOf(pipes.Push)) {
                const p: *const pipes.Push = @ptrCast(@alignCast(data.?));
                push_view = p.view;
                paint_vp = vp;
            } else if (size == @sizeOf(pipes.Filter)) {
                const f: *const pipes.Filter = @ptrCast(@alignCast(data.?));
                grains += @intFromBool(f.grain == grain);
            }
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
            _: u32,
            _: [*c]const vk.VkImageMemoryBarrier,
        ) callconv(.c) void {}
    };
    const sizes = [_][2]u32{ .{ 152, 76 }, .{ 171, 85 }, .{ 400, 300 }, .{ 1600, 400 } };
    for (sizes) |sz| {
        const img: Image = .{ .width = sz[0], .height = sz[1] };
        const layer: Layer = .{
            .image = img,
            .soft = img,
            .box = .{ 2483, 1250, 606, 303 },
            .down = 4,
        };
        const lim = layer.limit(img);
        const w: f32 = @floatFromInt(sz[0]);
        const h: f32 = @floatFromInt(sz[1]);
        try std.testing.expectApproxEqAbs(@as(f32, 150.5), lim[0] * w, 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 74.5), lim[1] * h, 1e-4);
    }
    const tiny: Layer = .{
        .image = .{ .width = 1, .height = 1 },
        .box = .{ 0, 0, 1, 1 },
        .down = 4,
    };
    try std.testing.expectEqual([2]f32{ 0, 0 }, tiny.limit(tiny.image));

    var device: gpu.Device = undefined;
    device.handle = null;
    device.d.vkCmdBeginRendering = &Mock.begin;
    device.d.vkCmdEndRendering = &Mock.finish;
    device.d.vkCmdDraw = &Mock.draw;
    device.d.vkCmdSetViewport = &Mock.view;
    device.d.vkCmdSetScissor = &Mock.cut;
    device.d.vkCmdBindPipeline = &Mock.pipe;
    device.d.vkCmdBindDescriptorSets = &Mock.sets;
    device.d.vkCmdPushConstants = &Mock.push;
    device.d.vkCmdPipelineBarrier = &Mock.barrier;
    var target: targets.Target = .{
        .device = &device,
        .width = 3840,
        .height = 2160,
        .recording = true,
        .canvas = .{ .width = 3840, .height = 2160 },
    };
    var pipelines: pipes.Pipelines = .{
        .device = &device,
        .program_pipeline = @ptrFromInt(8),
        .filter_pipeline = @ptrFromInt(8),
    };
    const gpa = std.testing.allocator;
    var atlas: Atlas = .{
        .gpa = gpa,
        .device = &device,
        .textures = try tex.Textures.init(gpa),
    };
    defer atlas.textures.deinit();
    var c: Canvas = .{
        .gpa = gpa,
        .target = &target,
        .pipelines = &pipelines,
        .size = .{ .width = 3840, .height = 2160, .scale = 2 },
        .atlas = &atlas,
    };
    for (&c.scenes, 0..) |*s, at| {
        s.* = Scene.init(gpa, &atlas.textures, @intCast(at));
        s.scale = 2;
        s.home = &c;
    }
    defer {
        for (&c.scenes) |*s| s.deinit();
        c.layers.deinit(gpa);
        c.steps.deinit(gpa);
    }
    const card: zui.Rect = .{ .x = 1241.5, .y = 625, .w = 303, .h = 151.5 };
    const clip: zui.Clip = .{ .rect = card, .radius = 12 };
    const s = c.scene(0);
    s.begin();
    s.push(0, .{ .clip = clip, .blur = 24 });
    s.item(0, .{ .box = .{ .rect = card, .fill = .{ .color = @splat(1) } } });
    s.pop();
    s.end();
    s.sent.items[0] = 1;
    try c.layers.append(gpa, .{});
    s.now.nodes.items[0].image = 0;
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    const pass: Pass = .{
        .buffer = null,
        .scene = 0,
        .view = .{ 3840, 2160 },
        .origin = .{ 0, 0 },
        .target = &target.canvas,
        .area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 3840, .height = 2160 } },
    };
    for ([_][2]u32{ .{ 152, 76 }, .{ 400, 300 } }) |sz| {
        const img: Image = .{
            .handle = @ptrFromInt(8),
            .view = @ptrFromInt(8),
            .width = sz[0],
            .height = sz[1],
            .layout = read_layout,
        };
        c.layers.items[0] = .{ .image = img, .soft = img, .want = 1 };
        Mock.sc_count = 0;
        Mock.grains = 0;
        Mock.push_view = .{ 0, 0 };
        Mock.paint_vp = .{ .x = 0, .y = 0, .width = 0, .height = 0, .minDepth = 0, .maxDepth = 1 };
        try c.paintLayers(&.{}, &shown);
        try std.testing.expectEqual([2]f32{ 608, 304 }, Mock.push_view);
        try std.testing.expectEqual(@as(f32, 152), Mock.paint_vp.width);
        try std.testing.expectEqual(@as(f32, 76), Mock.paint_vp.height);
        try std.testing.expectEqual(@as(u32, 152), Mock.scissors[1].extent.width);
        try std.testing.expectEqual(@as(u32, 76), Mock.scissors[1].extent.height);
        try std.testing.expectEqual(@as(u32, @min(sz[0], 152)), Mock.scissors[3].extent.width);
        try std.testing.expectEqual(@as(u32, @min(sz[1], 76)), Mock.scissors[3].extent.height);
        try std.testing.expectEqual(6, Mock.sc_count);
        try std.testing.expectEqual(2, Mock.grains);
        try std.testing.expectEqual(Mock.scissors[3].extent, Mock.scissors[5].extent);
        Mock.sc_count = 0;
        try c.composite(pass, c.layers.items[0], 24, null, .{ 1, 1 }, 1, clip);
        try std.testing.expectEqual(@as(usize, 2), Mock.sc_count);
        try std.testing.expectEqual(@as(i32, 2483), Mock.scissors[0].offset.x);
        try std.testing.expectEqual(@as(i32, 1250), Mock.scissors[0].offset.y);
        try std.testing.expectEqual(@as(u32, 606), Mock.scissors[0].extent.width);
        try std.testing.expectEqual(@as(u32, 303), Mock.scissors[0].extent.height);
        try std.testing.expectEqual(@as(u32, 3840), Mock.scissors[1].extent.width);
        for ([_]f32{ 0, 0.5 }, [_]usize{ 1, 2 }, [_]u32{ 303, 304 }) |slip, draws, high| {
            c.layers.items[0].box[1] = 1250 + slip;
            Mock.sc_count = 0;
            Mock.draws = 0;
            try c.composite(pass, c.layers.items[0], 24, null, .{ 1, 1 }, 1, clip);
            try std.testing.expectEqual(draws, Mock.draws);
            try std.testing.expectEqual(@as(i32, 1250), Mock.scissors[0].offset.y);
            try std.testing.expectEqual(high, Mock.scissors[0].extent.height);
        }
    }
    target.recording, target.whole, s.whole = .{ false, false, false };
    s.damage.clearRetainingCapacity();
    shown = c.frame(2 * epoch_limit_ns, @splat(0));
    try std.testing.expect(!shown.drawn and !shown.more and s.fresh and s.moved);
    try std.testing.expectEqual(2 * epoch_limit_ns, c.epoch_ns);
    try std.testing.expect(c.still());
    target.unread = 1;
    try std.testing.expect(!c.still());
    target.unread = 0;
    c.damage(card);
    try std.testing.expect(!c.still());
}

test "an empty fade group does not hide the item after it" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .fade = .{ 4, 4, 4, 4 } });
    s.pop();
    s.item(1, model.square(0, 1));
    s.end();
    var out: std.ArrayList(model.Step) = .empty;
    defer out.deinit(std.testing.allocator);
    try s.steps(.{ .w = 100, .h = 100 }, null, &out);
    try std.testing.expectEqual(2, out.items.len);
    try std.testing.expectEqual(0, out.items[0].layer);
    const draw = out.items[1].draw;
    try std.testing.expectEqual([2]u32{ 0, 1 }, [2]u32{ draw.first, draw.count });
}

test "without layers each damage rectangle gets one draw" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    for (0..10) |at| s.item(0, model.square(@as(f32, @floatFromInt(at)) * 20, 1));
    s.end();
    var out: std.ArrayList(model.Step) = .empty;
    defer out.deinit(std.testing.allocator);
    const areas = [_]zui.Rect{ .{ .x = 25, .w = 30, .h = 10 }, .{ .x = 150, .w = 100, .h = 10 } };
    const draws = [_][2]u32{ .{ 1, 2 }, .{ 8, 2 } };
    for (areas, draws) |area, draw| {
        out.clearRetainingCapacity();
        try s.steps(area, null, &out);
        try std.testing.expectEqual(1, out.items.len);
        const got = out.items[0].draw;
        try std.testing.expectEqual(draw, [2]u32{ got.first, got.count });
    }
}

test "a blurred group draws through its own layer" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .blur = 8 });
    s.item(1, model.square(0, 1));
    s.pop();
    s.end();
    var out: std.ArrayList(model.Step) = .empty;
    defer out.deinit(std.testing.allocator);
    try s.steps(.{ .w = 100, .h = 100 }, null, &out);
    try std.testing.expectEqual(1, out.items.len);
    try std.testing.expectEqual(0, out.items[0].layer);
    try std.testing.expectEqual(1, s.now.nodes.items[0].depth);
    try std.testing.expect(!s.keeps);
    const box = [4]f32{ 0, 0, 100, 100 };
    const first = s.layerKey(0, box);
    try std.testing.expect(first != 0);
    s.begin();
    s.push(0, .{ .blur = 8 });
    s.item(1, model.square(4, 1));
    s.pop();
    s.end();
    try std.testing.expect(s.layerKey(0, box) != first);
}

test "a layer key holds while the group is still and changes with its content" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const box = [4]f32{ 0, 0, 100, 100 };
    var keys: [4]u64 = undefined;
    for (&keys, [_]f32{ 0, 0, 4, 4 }, [_]f32{ 8, 8, 8, 4 }) |*key, x, blur| {
        s.begin();
        s.push(7, .{ .blur = blur });
        s.item(1, model.square(x, 1));
        s.pop();
        s.end();
        _ = s.advance(0);
        key.* = s.layerKey(0, box);
    }
    try std.testing.expect(keys[0] != 0);
    try std.testing.expectEqual(keys[0], keys[1]);
    try std.testing.expect(keys[2] != keys[1]);
    try std.testing.expect(keys[3] != keys[2]);
    try std.testing.expect(s.layerKey(0, .{ 0, 0, 50, 100 }) != keys[3]);
    const fade: zui.Motion = .{
        .property = .opacity,
        .to = .{ 0.5, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, fade, 0);
    try std.testing.expect(s.advance(50 * std.time.ns_per_ms));
    try std.testing.expectEqual(0, s.layerKey(0, box));
    _ = s.advance(100 * std.time.ns_per_ms);
    try std.testing.expect(s.layerKey(0, box) != 0);
}

test "a card that only moves keeps its layer key and a change of its pixels makes another key" {
    const bench = @import("canvas_test.zig");
    const Card = struct {
        at: [2]f32 = .{ 20, 40 },
        view: zui.Rect = .{ .x = -100, .y = -100, .w = 400, .h = 500 },
        rows: usize = 0,
        art: []const u8 = "a",
        shift: f32 = 0,
        red: f32 = 1,

        fn key(card: @This(), c: *Canvas) u64 {
            const s = c.scene(0);
            const rect: zui.Rect = .{ .x = card.at[0], .y = card.at[1], .w = 100, .h = 60 };
            const part: zui.Rect = .{ .x = rect.x + card.shift, .y = rect.y, .w = 40, .h = 60 };
            const stops = [_]zui.Stop{
                .{ .color = .{ card.red, 0, 0, 1 }, .position = 0 },
                .{ .color = .{ 0, 0, 0, 1 }, .position = 1 },
            };
            const fill: zui.Fill = .{
                .gradient = .{ .linear = .{ .angle_degrees = 0, .stops = &stops } },
            };
            s.begin();
            s.push(0, .{ .clip = .{ .rect = card.view, .radius = 30 } });
            for (0..card.rows) |at| {
                s.push(0, .{ .clip = .{ .rect = .{ .w = 10, .h = @floatFromInt(at + 1) } } });
                s.item(0, .{ .box = .{ .rect = rect, .fill = fill } });
                s.pop();
            }
            s.push(9, .{});
            s.push(0, .{ .clip = .{ .rect = rect, .radius = 12 } });
            s.push(0, .{ .clip = .{ .rect = rect }, .blur = 8 });
            s.item(0, .{ .box = .{ .rect = rect, .fill = fill } });
            s.push(0, .{ .clip = .{ .rect = part, .radius = 4 } });
            s.item(0, .{ .picture = .{ .key = card.art, .rect = part } });
            s.end();
            return now(c);
        }

        fn now(c: *Canvas) u64 {
            const s = c.scene(0);
            for (s.now.nodes.items, 0..) |n, at| {
                if (n.layered()) return s.layerKey(@intCast(at), c.layerFit(s, @intCast(at)).box);
            }
            return 0;
        }
    };
    var t = try tex.Textures.init(std.testing.allocator);
    defer t.deinit();
    var target: targets.Target = undefined;
    var c: Canvas = undefined;
    bench.stage(&c, &target, &t, 2);
    defer for (&c.scenes) |*s| s.deinit();
    target.width = 800;
    target.height = 800;
    const s = c.scene(0);
    s.scale = 2;
    try bench.square(&t, "a", 16);
    t.pictures.getPtr("a").?.ready = true;
    const still = (Card{}).key(&c);
    try std.testing.expect(still != 0);
    const far: zui.Rect = .{ .x = -100, .y = -140, .w = 400, .h = 540 };
    const moved = [_]Card{
        .{ .at = .{ 33, 47.5 } }, .{ .at = .{ 20, 40.25 } }, .{ .at = .{ 33, 47.3 } },
        .{ .rows = 3 },           .{ .view = far },
    };
    for (moved) |card| try std.testing.expectEqual(still, card.key(&c));
    const boxes = [_][4]f32{ .{ 40, 80, 200, 120 }, .{ 40, 80.5, 200, 120 }, .{ 40, 0, 200, 100 } };
    for (boxes, [_]f32{ 40, 40.25, -10.25 }) |box, top| {
        _ = (Card{ .at = .{ 20, top } }).key(&c);
        try std.testing.expectEqual(box, c.layerFit(s, 3).box);
    }
    const low: zui.Rect = .{ .x = -100, .y = 70, .w = 400, .h = 330 };
    const changed = [_]Card{
        .{ .at = .{ 20.25, 40 } }, .{ .shift = 0.25 }, .{ .red = 0.5 }, .{ .view = low },
    };
    for (changed) |card| try std.testing.expect(card.key(&c) != still);
    var cuts: [2]u64 = undefined;
    for (&cuts, [_]f32{ 40, 36 }) |*cut, top| {
        const view: zui.Rect = .{ .x = 20, .y = top, .w = 280, .h = 360 };
        cut.* = (Card{ .view = view }).key(&c);
    }
    try std.testing.expect(cuts[0] != cuts[1]);
    const held = t.pictures.get("a").?;
    t.drop("a");
    try bench.square(&t, "b", 16);
    t.pictures.getPtr("b").?.ready = true;
    const next = t.pictures.get("b").?;
    try std.testing.expectEqual(held.texture, next.texture);
    try std.testing.expectEqual(held.layer, next.layer);
    const other = (Card{ .art = "b" }).key(&c);
    try std.testing.expect(other != still);
    try s.animate(9, .{
        .property = .translation,
        .to = .{ 0, 10 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    }, 0);
    _ = s.advance(100 * std.time.ns_per_ms);
    try std.testing.expectEqual(@as(f32, 10), s.now.nodes.items[1].delta[5]);
    try std.testing.expectEqual(other, Card.now(&c));
}
