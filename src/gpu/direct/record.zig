// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const port = @import("port.zig");
const isDynamic = @import("d3d12_plan.zig").isDynamic;

const Allocator = std.mem.Allocator;
const Command = port.Command;
const Set = vk.VkDescriptorSet;

pub const Record = struct {
    gpa: Allocator,
    commands: port.Commands,
    short: bool = false,

    pub fn init(gpa: Allocator) Record {
        return .{ .gpa = gpa, .commands = .{ .arena = .init(gpa) } };
    }

    pub fn deinit(r: *Record) void {
        r.commands.list.deinit(r.gpa);
        r.commands.arena.deinit();
    }

    pub fn clear(r: *Record) void {
        r.commands.list.clearRetainingCapacity();
        _ = r.commands.arena.reset(.retain_capacity);
        r.short = false;
    }

    pub fn add(r: *Record, command: Command) void {
        r.commands.list.append(r.gpa, command) catch {
            r.short = true;
        };
    }

    fn keep(r: *Record, value: anytype) ?*const @TypeOf(value) {
        const kept = r.commands.arena.allocator().create(@TypeOf(value)) catch {
            r.short = true;
            return null;
        };
        kept.* = value;
        return kept;
    }

    pub fn begin(r: *Record, info: *const vk.VkRenderingInfo) void {
        var pass: port.Pass = .{ .area = info.renderArea };
        const colors = some(info.pColorAttachments, info.colorAttachmentCount);
        for (pass.colors[0..colors.len], colors) |*color, *given| {
            color.* = targetOf(given, given.clearValue.color.float32);
        }
        if (info.pDepthAttachment != null) {
            const given = info.pDepthAttachment;
            const depth = given.*.clearValue.depthStencil.depth;
            pass.depth = targetOf(given, .{ depth, 0, 0, 0 });
        }
        r.add(.{ .begin = r.keep(pass) orelse return });
    }

    pub fn bind(r: *Record, first: u32, sets: []const Set, starts: []const u32) void {
        var at: usize = 0;
        for (sets, first..) |given, slot| {
            const set = objectOf(port.Set, given) orelse continue;
            var offsets: [port.offsets_most]u32 = @splat(0);
            const count = set.layout.dynamic;
            @memcpy(offsets[0..count], starts[at..][0..count]);
            at += count;
            r.add(.{ .set = .{ .slot = @intCast(slot), .set = set, .offsets = offsets } });
        }
    }

    pub fn push(r: *Record, at: u32, bytes: []const u8) void {
        const kept = r.commands.arena.allocator().dupe(u8, bytes) catch {
            r.short = true;
            return;
        };
        r.add(.{ .push = .{ .at = at, .bytes = kept } });
    }

    pub fn blit(r: *Record, given: port.Blit) void {
        r.add(.{ .blit = r.keep(given) orelse return });
    }
};

pub fn some(list: anytype, count: usize) []const @TypeOf(list[0]) {
    return if (count == 0) &.{} else list[0..count];
}

pub fn objectOf(comptime T: type, handle: anytype) ?*T {
    return @ptrCast(@alignCast(handle));
}

pub fn chained(comptime T: type, first: ?*const anyopaque, wanted: c_uint) ?*const T {
    var at: ?*const vk.VkBaseInStructure = @ptrCast(@alignCast(first));
    while (at) |one| : (at = one.pNext) {
        if (one.sType == wanted) return @ptrCast(@alignCast(one));
    }
    return null;
}

pub fn layoutOf(bindings: []const vk.VkDescriptorSetLayoutBinding) ?port.SetLayout {
    var made: port.SetLayout = .{};
    for (bindings) |*one| {
        if (one.binding >= port.bindings_most or one.pImmutableSamplers != null) return null;
        if (!isTexture(one.descriptorType) and !isBuffer(one.descriptorType)) return null;
        made.slots[one.binding] = .{
            .kind = one.descriptorType,
            .first = 0,
            .count = one.descriptorCount,
        };
    }
    for (&made.slots) |*slot| if (slot.*) |*one| {
        one.first = made.held;
        made.held += one.count;
        if (isDynamic(one.kind)) made.dynamic += one.count;
    };
    return if (made.dynamic > port.offsets_most) null else made;
}

fn isTexture(kind: vk.VkDescriptorType) bool {
    return kind == vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
}

fn isBuffer(kind: vk.VkDescriptorType) bool {
    return isDynamic(kind) or kind == vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER or
        kind == vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
}

pub fn write(given: *const vk.VkWriteDescriptorSet) void {
    const set = objectOf(port.Set, given.dstSet).?;
    const slot = set.layout.slots[given.dstBinding].?;
    const held = set.held[slot.first + given.dstArrayElement ..][0..given.descriptorCount];
    if (isTexture(given.descriptorType)) {
        for (held, some(given.pImageInfo, held.len)) |*to, *info| to.* = .{ .texture = .{
            .view = objectOf(port.View, info.imageView).?,
            .sampler = objectOf(port.Sampler, info.sampler).?,
        } };
    } else for (held, some(given.pBufferInfo, held.len)) |*to, *info| {
        const buffer = objectOf(port.Buffer, info.buffer).?;
        const all = info.range == vk.VK_WHOLE_SIZE;
        to.* = .{ .buffer = .{
            .buffer = buffer,
            .at = info.offset,
            .size = if (all) buffer.size - info.offset else info.range,
        } };
    }
    set.writes +%= 1;
}

fn targetOf(given: *const vk.VkRenderingAttachmentInfo, clear: [4]f32) ?port.Target {
    const view = objectOf(port.View, given.imageView) orelse return null;
    const resolves = given.resolveMode != vk.VK_RESOLVE_MODE_NONE;
    return .{
        .view = view,
        .resolve = if (resolves) objectOf(port.View, given.resolveImageView) else null,
        .clears = given.loadOp == vk.VK_ATTACHMENT_LOAD_OP_CLEAR,
        .fresh = given.loadOp == vk.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
        .clear = clear,
        .read_only = switch (given.imageLayout) {
            vk.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL,
            vk.VK_IMAGE_LAYOUT_DEPTH_READ_ONLY_OPTIMAL,
            vk.VK_IMAGE_LAYOUT_READ_ONLY_OPTIMAL,
            => true,
            else => false,
        },
    };
}

const testing = std.testing;

fn viewOf(image: *port.Image) port.View {
    return .{
        .image = image,
        .format = image.format,
        .array = false,
        .level = 0,
        .levels = 1,
        .layer = 0,
        .layers = 1,
    };
}

fn plainImage() port.Image {
    return .{
        .width = 4,
        .height = 4,
        .levels = 1,
        .layers = 1,
        .samples = 1,
        .format = vk.VK_FORMAT_R8G8B8A8_UNORM,
        .usage = 0,
    };
}

fn bindingOf(at: u32, kind: vk.VkDescriptorType, count: u32) vk.VkDescriptorSetLayoutBinding {
    return .{ .binding = at, .descriptorType = kind, .descriptorCount = count };
}

const sampled = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;

test "a set holds its resources in the order of the bindings, not of the call" {
    const layout = layoutOf(&.{
        bindingOf(4, sampled, 2),
        bindingOf(0, vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC, 1),
        bindingOf(3, sampled, 1),
    }).?;
    try testing.expectEqual(4, layout.held);
    try testing.expectEqual(1, layout.dynamic);
    try testing.expectEqual(0, layout.slots[0].?.first);
    try testing.expectEqual(null, layout.slots[1]);
    try testing.expectEqual(1, layout.slots[3].?.first);
    try testing.expectEqual(2, layout.slots[4].?.first);
}

test "a set layout with a resource that the back ends do not know is refused" {
    const image = bindingOf(0, vk.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 1);
    try testing.expectEqual(null, layoutOf(&.{image}));
    try testing.expectEqual(null, layoutOf(&.{bindingOf(port.bindings_most, sampled, 1)}));
}

test "one write goes on into the next bindings, and a whole buffer ends at its size" {
    const layout = layoutOf(&.{
        bindingOf(0, vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1),
        bindingOf(1, sampled, 1),
        bindingOf(2, sampled, 1),
    }).?;
    var held: [3]port.Held = @splat(.none);
    var set: port.Set = .{ .layout = &layout, .held = &held };
    var buffer: port.Buffer = .{ .size = 100, .usage = 0 };
    var image = plainImage();
    var views = [_]port.View{ viewOf(&image), viewOf(&image) };
    var sampler: port.Sampler = .{ .info = .{} };
    var pictures: [2]vk.VkDescriptorImageInfo = undefined;
    for (&pictures, &views) |*picture, *view| {
        picture.* = .{ .imageView = @ptrCast(view), .sampler = @ptrCast(&sampler) };
    }
    write(&.{
        .dstSet = @ptrCast(&set),
        .dstBinding = 1,
        .descriptorCount = 2,
        .descriptorType = sampled,
        .pImageInfo = &pictures,
    });
    const rest: vk.VkDescriptorBufferInfo = .{
        .buffer = @ptrCast(&buffer),
        .offset = 40,
        .range = vk.VK_WHOLE_SIZE,
    };
    write(&.{
        .dstSet = @ptrCast(&set),
        .descriptorCount = 1,
        .descriptorType = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .pBufferInfo = &rest,
    });
    try testing.expect(held[1].texture.view == &views[0]);
    try testing.expect(held[2].texture.view == &views[1]);
    try testing.expect(held[0].buffer.buffer == &buffer);
    try testing.expectEqual(60, held[0].buffer.size);
    try testing.expectEqual(2, set.writes);
}

test "a pass keeps its targets after the call that gave them" {
    var record: Record = .init(testing.allocator);
    defer record.deinit();
    var image = plainImage();
    var color = viewOf(&image);
    var resolved = viewOf(&image);
    var depth = viewOf(&image);
    {
        var given = [_]vk.VkRenderingAttachmentInfo{
            .{
                .imageView = @ptrCast(&color),
                .resolveMode = vk.VK_RESOLVE_MODE_AVERAGE_BIT,
                .resolveImageView = @ptrCast(&resolved),
                .loadOp = vk.VK_ATTACHMENT_LOAD_OP_CLEAR,
                .clearValue = .{ .color = .{ .float32 = .{ 1, 2, 3, 4 } } },
            },
            .{
                .imageView = @ptrCast(&depth),
                .imageLayout = vk.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL,
                .resolveImageView = @ptrCast(&resolved),
                .loadOp = vk.VK_ATTACHMENT_LOAD_OP_LOAD,
            },
        };
        record.begin(&.{
            .renderArea = .{ .extent = .{ .width = 4, .height = 2 } },
            .colorAttachmentCount = 1,
            .pColorAttachments = &given,
            .pDepthAttachment = &given[1],
        });
        given[0].clearValue.color.float32 = @splat(9);
    }
    const pass = record.commands.list.items[0].begin;
    try testing.expectEqual(2, pass.area.extent.height);
    const first = pass.colors[0].?;
    try testing.expect(first.view == &color and first.resolve.? == &resolved);
    try testing.expect(first.clears and !first.read_only);
    try testing.expectEqual([4]f32{ 1, 2, 3, 4 }, first.clear);
    try testing.expect(pass.colors[1] == null);
    const second = pass.depth.?;
    try testing.expect(second.view == &depth and second.resolve == null);
    try testing.expect(second.read_only and !second.clears and !second.fresh);
}

test "a depth is read only in each layout that says so, and only there" {
    var image = plainImage();
    var depth = viewOf(&image);
    const cases = [_]struct { vk.VkImageLayout, bool }{
        .{ vk.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL, true },
        .{ vk.VK_IMAGE_LAYOUT_DEPTH_READ_ONLY_OPTIMAL, true },
        .{ vk.VK_IMAGE_LAYOUT_READ_ONLY_OPTIMAL, true },
        .{ vk.VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL, false },
        .{ vk.VK_IMAGE_LAYOUT_GENERAL, false },
    };
    for (cases) |case| {
        var record: Record = .init(testing.allocator);
        defer record.deinit();
        const given: vk.VkRenderingAttachmentInfo = .{
            .imageView = @ptrCast(&depth),
            .imageLayout = case[0],
        };
        record.begin(&.{ .pDepthAttachment = &given });
        const pass = record.commands.list.items[0].begin;
        try testing.expectEqual(case[1], pass.depth.?.read_only);
    }
}

test "each set takes its own part of the dynamic offsets" {
    var record: Record = .init(testing.allocator);
    defer record.deinit();
    const layouts = [_]port.SetLayout{ .{ .dynamic = 2 }, .{}, .{ .dynamic = 1 } };
    var sets: [layouts.len]port.Set = undefined;
    var handles: [layouts.len]vk.VkDescriptorSet = undefined;
    for (&sets, &handles, &layouts) |*set, *handle, *layout| {
        set.* = .{ .layout = layout, .held = &.{} };
        handle.* = @ptrCast(set);
    }
    record.bind(1, &handles, &.{ 256, 512, 768 });
    const wanted = [_][2]u32{ .{ 256, 512 }, .{ 0, 0 }, .{ 768, 0 } };
    for (record.commands.list.items, wanted, 1..) |command, offsets, slot| {
        try testing.expectEqual(slot, command.set.slot);
        try testing.expectEqual(offsets, command.set.offsets[0..2].*);
    }
}

test "pushed bytes are a copy, and a clear record is empty and is used again" {
    var record: Record = .init(testing.allocator);
    defer record.deinit();
    var bytes = "abcd".*;
    record.push(8, &bytes);
    bytes = "wxyz".*;
    try testing.expectEqualStrings("abcd", record.commands.list.items[0].push.bytes);
    try testing.expectEqual(8, record.commands.list.items[0].push.at);
    record.clear();
    try testing.expectEqual(0, record.commands.list.items.len);
    record.push(0, &bytes);
    try testing.expectEqualStrings("wxyz", record.commands.list.items[0].push.bytes);
}

test "a record that finds no memory says so and does not keep a part of a command" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var record: Record = .init(failing.allocator());
    defer record.deinit();
    record.push(0, "abcd");
    try testing.expect(record.short);
    try testing.expectEqual(0, record.commands.list.items.len);
}
