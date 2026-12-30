// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("root.zig");
const tex = @import("textures.zig");
const features = @import("features.zig");
const memory = @import("gpu/memory.zig");
const layouts = @import("gpu/layout.zig");
const arrays = @import("gpu/pipelines.zig").arrays;
const Image = memory.Image;

const read_layout = layouts.read_layout;
const write_layout = layouts.write_layout;
const source_layout = layouts.source_layout;
const store_step = 256 / 32;
const copy_usage = vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
const store_usage = vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | copy_usage;
const vertex_stage = vk.VK_PIPELINE_STAGE_VERTEX_SHADER_BIT;
const shader_stages = vertex_stage | vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
const transfer = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
const transfer_access = vk.VK_ACCESS_TRANSFER_READ_BIT | vk.VK_ACCESS_TRANSFER_WRITE_BIT;
const shader_read = vk.VK_ACCESS_SHADER_READ_BIT;
const transfer_write = vk.VK_ACCESS_TRANSFER_WRITE_BIT;

pub const Record = enum { instances, transforms, clips, gradients, motions };
pub const strides = [5]u32{ 64, 32, 32, 96, 64 };

pub const Store = struct {
    buffer: memory.Buffer = .{},
    base: [4]u32 = @splat(0),
    cap: [4]u32 = @splat(0),
    used: [4]u32 = @splat(0),
};

pub const Pages = struct {
    marks: []u64,
    total: usize,
    at: usize,
    end: usize,

    pub fn pending(scene: anytype, first: u32, count: u32) Pages {
        const total = scene.now.instances.items.len;
        const stop = @min(@as(usize, first) + count, total);
        return .{
            .marks = scene.sent.items,
            .total = total,
            .at = first >> 8,
            .end = if (count == 0) 0 else (stop + 255) >> 8,
        };
    }

    fn written(p: Pages, index: usize) bool {
        return (p.marks[index >> 6] >> @intCast(index & 63)) & 1 != 0;
    }

    pub fn next(p: *Pages) ?[2]usize {
        while (p.at < p.end and p.written(p.at)) p.at += 1;
        if (p.at >= p.end) return null;
        var stop = p.at + 1;
        while (stop < p.end and !p.written(stop)) stop += 1;
        return .{ p.at << 8, @min(stop << 8, p.total) };
    }

    pub fn finish(p: *Pages, stop: usize) void {
        const last = (stop + 255) >> 8;
        while (p.at < last) : (p.at += 1) {
            p.marks[p.at >> 6] |= @as(u64, 1) << @intCast(p.at & 63);
        }
    }
};

fn guard(
    c: anytype,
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

pub fn chain(c: anytype) !void {
    return guard(c, transfer, transfer_write, transfer, transfer_access);
}

fn startCopy(c: anytype) !void {
    if (c.copying) return;
    c.copying = true;
    const before = transfer_write | shader_read;
    try guard(c, transfer | shader_stages, before, transfer, transfer_access);
}

fn put(c: anytype, table: Record, at: u64, bytes: []const u8) !void {
    if (bytes.len == 0) return;
    const store = &c.stores[@backingInt(table)];
    try startCopy(c);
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

pub fn fit(c: anytype, table: Record, counts: [4]u32, fresh: [4]bool) !void {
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
    var larger = try memory.Buffer.create(c.target.device, total * stride, store_usage, true);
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
        try startCopy(c);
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

fn write(c: anytype, table: Record) !void {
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
    try fit(c, table, counts, fresh);
    for (parts, counts, 0..) |part, count, index| {
        store.used[index] = count;
        if (part) |data| try put(c, table, store.base[index], data);
    }
}

pub fn ship(c: anytype, one: ?usize, areas: []const zui.Rect, from: ?u16) !void {
    c.copying = false;
    const lo = one orelse 0;
    const hi = if (one) |i| i + 1 else c.scenes.len;
    for (areas) |area| {
        for (lo..hi) |index| try shipScene(c, index, area, from);
    }
    if (c.copying) try guard(c, transfer, transfer_write, shader_stages, shader_read);
}

fn shipScene(c: anytype, index: usize, area: zui.Rect, from: ?u16) !void {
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
        var pages = Pages.pending(s, range.first, range.count);
        while (pages.next()) |part| {
            const data = s.now.instances.items[part[0]..part[1]];
            try put(c, .instances, @as(u64, base) + part[0], std.mem.sliceAsBytes(data));
            pages.finish(part[1]);
        }
    }
}

pub fn flushStream(c: anytype) !void {
    const command = c.atlas.boundStream() orelse return;
    try c.atlas.own(c.target);
    try record(c, command);
    c.atlas.sent(0);
}

pub fn upload(c: anytype) !void {
    c.copying = false;
    const t = &c.atlas.textures;
    try c.atlas.own(c.target);
    const busy = c.target.changed() or for (&c.scenes) |*s| {
        if (s.whole or s.damage.items.len > 0) break true;
    } else false;
    if (comptime features.desktop) try flushStream(c);
    t.arrange(busy);
    for (0..arrays) |index| try c.atlas.sync(index);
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
            if (!wanted or late or std.meta.isError(recordStrip(c, group))) {
                std.mem.copyForwards(tex.Upload, t.uploads.items[kept..], group);
                kept += group.len;
                continue;
            }
            wrote = true;
            for (group) |one| t.sent(one);
        }
        t.uploads.shrinkRetainingCapacity(kept);
        if (phase > 0 or !wrote) continue;
        try chain(c);
    }
    for (&c.scenes, 0..) |*s, index| {
        if (s.moved) try s.records(c.epoch_ns, &c.transforms[index], &c.motions[index]);
    }
    for (std.enums.values(Record)) |table| try write(c, table);
    for (&c.scenes) |*s| {
        if (s.fresh and !s.keeps) s.now.gradients.clearRetainingCapacity();
        s.fresh = false;
        s.moved = false;
    }
    if (c.copying) try guard(c, transfer, transfer_write, shader_stages, shader_read);
}

fn recordStrip(c: anytype, group: []const tex.Upload) !void {
    if (group.len == 1) return record(c, group[0]);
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
        .imageSubresource = layouts.sublayers(0, group[0].layer, 1),
        .imageOffset = .{ .x = @intCast(group[0].x), .y = @intCast(group[0].y), .z = 0 },
        .imageExtent = .{ .width = width, .height = height, .depth = 1 },
    };
    const buffer = try c.target.commands();
    const d = &c.target.device.d;
    d.vkCmdCopyBufferToImage(buffer, span.buffer, image.handle, write_layout, 1, &region);
}

pub fn record(c: anytype, u: tex.Upload) !void {
    const image = &c.atlas.arrays[u.texture];
    try c.target.move(image, write_layout);
    const d = &c.target.device.d;
    if (u.bytes.len == 0) return wipe(c, image, u.layer);
    const class = c.atlas.held[u.texture];
    if (class == tex.surface_class) {
        const span = try c.target.reserve(u.bytes.len, 16);
        @memcpy(span.bytes[0..u.bytes.len], u.bytes);
        const region = vk.VkBufferImageCopy{
            .bufferOffset = span.offset,
            .bufferRowLength = u.row / 4,
            .imageSubresource = layouts.sublayers(0, u.layer, 1),
            .imageOffset = .{ .x = @intCast(u.x), .y = @intCast(u.y), .z = 0 },
            .imageExtent = .{ .width = u.width, .height = u.height, .depth = 1 },
        };
        const buffer = try c.target.commands();
        d.vkCmdCopyBufferToImage(buffer, span.buffer, image.handle, write_layout, 1, &region);
        return;
    }
    const k = tex.chunk(class);
    if (u.key != null and !k.block and (u.width < k.side or u.height < k.side)) {
        try wipe(c, image, u.layer);
        try chain(c);
    }
    const span = try c.target.reserve(u.bytes.len, 16);
    @memcpy(span.bytes[0..u.bytes.len], u.bytes);
    try copyLevels(c, class, image, u, span);
    if (u.key != null and !k.block) try mips(c, image, u);
}

pub fn copyLevels(c: anytype, class: u8, image: *Image, u: tex.Upload, span: memory.Span) !void {
    const block = tex.chunk(class).block;
    var regions: [16]vk.VkBufferImageCopy = undefined;
    var offset = span.offset;
    for (regions[0..u.levels], 0..) |*region, level| {
        const shift: u5 = @intCast(level);
        const extent = [2]u32{ @max(1, u.width >> shift), @max(1, u.height >> shift) };
        region.* = .{
            .bufferOffset = offset,
            .bufferRowLength = if (block or level > 0) 0 else u.row / tex.texelBytes(class),
            .imageSubresource = layouts.sublayers(level, u.layer, 1),
            .imageOffset = .{ .x = @intCast(u.x), .y = @intCast(u.y), .z = 0 },
            .imageExtent = .{ .width = extent[0], .height = extent[1], .depth = 1 },
        };
        offset += tex.levelBytes(block, u.width, u.height, level);
    }
    const buffer = try c.target.commands();
    const copy = c.target.device.d.vkCmdCopyBufferToImage;
    copy(buffer, span.buffer, image.handle, write_layout, u.levels, &regions);
}

pub fn wipe(c: anytype, image: *Image, layer: u32) !void {
    const zero: vk.VkClearColorValue = .{ .float32 = .{ 0, 0, 0, 0 } };
    const range = layouts.subrange(0, image.levels, layer, 1);
    const buffer = try c.target.commands();
    const handle = image.handle;
    c.target.device.d.vkCmdClearColorImage(buffer, handle, write_layout, &zero, 1, &range);
}

pub fn mips(c: anytype, image: *Image, u: tex.Upload) !void {
    const t = c.target;
    const d = &t.device.d;
    if (u.levels >= image.levels) return;
    const corner = vk.VkOffset3D{ .x = 0, .y = 0, .z = 0 };
    const shift: u5 = @intCast(u.levels - 1);
    const top = [2]u32{ u.width >> shift, u.height >> shift };
    var size = [2]i32{ @intCast(@max(1, top[0])), @intCast(@max(1, top[1])) };
    for (u.levels..image.levels) |level| {
        const above = level - 1;
        const range = layouts.subrange(above, 1, u.layer, 1);
        try t.barrier(image.handle, range, write_layout, source_layout);
        const next = [2]i32{ @divTrunc(size[0] + 1, 2), @divTrunc(size[1] + 1, 2) };
        const blit = vk.VkImageBlit{
            .srcSubresource = layouts.sublayers(above, u.layer, 1),
            .srcOffsets = .{ corner, .{ .x = size[0], .y = size[1], .z = 1 } },
            .dstSubresource = layouts.sublayers(level, u.layer, 1),
            .dstOffsets = .{ corner, .{ .x = next[0], .y = next[1], .z = 1 } },
        };
        const buffer = try t.commands();
        const linear = vk.VK_FILTER_LINEAR;
        const h = image.handle;
        d.vkCmdBlitImage(buffer, h, source_layout, h, write_layout, 1, &blit, linear);
        size = next;
    }
    const done = layouts.subrange(u.levels - 1, image.levels - u.levels, u.layer, 1);
    try t.barrier(image.handle, done, source_layout, write_layout);
}

pub fn crop(c: anytype, from: *Image, to: *Image) !void {
    const t = c.target;
    try t.move(from, source_layout);
    try t.move(to, write_layout);
    const part = layouts.sublayers(0, 0, 1);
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

test "a failed upload can retry the same unsent pages across a 64-bit word boundary" {
    var marks = [2]u64{ @as(u64, 1) << 62, 2 };
    var p = Pages{ .marks = &marks, .total = 16900, .at = 61, .end = 67 };
    try std.testing.expectEqual([2]usize{ 61 * 256, 62 * 256 }, p.next().?);
    try std.testing.expectEqual([2]usize{ 61 * 256, 62 * 256 }, p.next().?);
    p.finish(62 * 256);
    try std.testing.expectEqual([2]usize{ 63 * 256, 65 * 256 }, p.next().?);
    p.finish(65 * 256);
    try std.testing.expectEqual([2]usize{ 66 * 256, 16900 }, p.next().?);
    p.finish(16900);
    try std.testing.expectEqual(null, p.next());
    try std.testing.expectEqual(7, marks[1]);
}
