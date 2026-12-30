// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const port = @import("port.zig");

const Class = port.Binding.Class;
const both = 3;
pub const entries_most = 64;

pub const Entry = struct {
    class: Class,
    set: u8,
    held: u32,
    count: u32,
    register: u32,
    sees: u2,
    order: ?u8 = null,

    fn meets(a: *const Entry, b: *const Entry) bool {
        const same = a.class == b.class and a.set == b.set and a.held == b.held;
        return same and a.count == b.count and a.register == b.register;
    }
};

pub const Plan = struct {
    entries: [entries_most]Entry = undefined,
    count: usize = 0,
    push: [2]?u8 = @splat(null),
    push_words: u32 = 0,
    base: ?u8 = null,

    pub fn of(
        layout: *const port.PipelineLayout,
        vertex: *const port.Program,
        fragment: ?*const port.Program,
    ) port.Failure!Plan {
        var plan: Plan = .{
            .push = .{ vertex.push_register, if (fragment) |f| f.push_register else null },
            .push_words = std.mem.alignForward(u32, layout.push_bytes, 16) / 4,
            .base = vertex.base_register,
        };
        for (vertex.bindings) |*binding| try plan.add(layout, binding, 1);
        if (fragment) |f| for (f.bindings) |*binding| try plan.add(layout, binding, 2);
        return plan;
    }

    pub fn list(p: *const Plan) []const Entry {
        return p.entries[0..p.count];
    }

    pub fn eql(a: *const Plan, b: *const Plan) bool {
        if (a.count != b.count or a.push_words != b.push_words) return false;
        if (!std.meta.eql(a.push, b.push) or !std.meta.eql(a.base, b.base)) return false;
        for (a.list(), b.list()) |one, other| if (!std.meta.eql(one, other)) return false;
        return true;
    }

    fn add(
        p: *Plan,
        layout: *const port.PipelineLayout,
        binding: *const port.Binding,
        sees: u2,
    ) port.Failure!void {
        const set = layout.sets[binding.set] orelse return error.Unsupported;
        const slot = set.slots[binding.binding] orelse return error.Unsupported;
        var order: u8 = 0;
        for (set.slots[0..binding.binding]) |earlier| {
            if (earlier) |one| order += if (isDynamic(one.kind)) @intCast(one.count) else 0;
        }
        const new: Entry = .{
            .class = binding.class,
            .set = binding.set,
            .held = slot.first,
            .count = @min(binding.count, slot.count),
            .register = binding.register,
            .sees = sees,
            .order = if (isDynamic(slot.kind)) order else null,
        };
        for (p.entries[0..p.count]) |*known| {
            if (!known.meets(&new)) continue;
            known.sees |= sees;
            return;
        }
        if (p.count == entries_most) return error.Unsupported;
        p.entries[p.count] = new;
        p.count += 1;
    }
};

pub fn isDynamic(kind: vk.VkDescriptorType) bool {
    return kind == vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC or
        kind == vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
}

const testing = std.testing;

fn slotOf(kind: vk.VkDescriptorType, first: u32, count: u32) port.Slot {
    return .{ .kind = kind, .first = first, .count = count };
}

fn programOf(stage: port.Stage, bindings: []const port.Binding, push: ?u8) port.Program {
    return .{
        .name = "",
        .stage = stage,
        .source = 0,
        .variants = &.{},
        .bindings = bindings,
        .push_register = push,
    };
}

test "one resource at one register of both stages is one entry, any other register is its own" {
    var set: port.SetLayout = .{ .held = 4, .dynamic = 2 };
    set.slots[0] = slotOf(vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC, 0, 1);
    set.slots[1] = slotOf(vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC, 1, 1);
    set.slots[3] = slotOf(vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 2, 2);
    var layout: port.PipelineLayout = .{ .push_bytes = 44 };
    layout.sets[1] = &set;
    const frame: port.Binding = .{ .class = .constants, .set = 1, .binding = 0, .register = 0 };
    const rows: port.Binding = .{ .class = .bytes, .set = 1, .binding = 1, .register = 4 };
    var moved = rows;
    moved.register = 5;
    const picture: port.Binding = .{
        .class = .texture,
        .set = 1,
        .binding = 3,
        .count = 2,
        .register = 4,
    };
    const first = [_]port.Binding{ frame, rows };
    const second = [_]port.Binding{ frame, moved, picture };
    const vertex = programOf(.vertex, &first, 1);
    const fragment = programOf(.fragment, &second, null);
    const plan: Plan = try .of(&layout, &vertex, &fragment);
    try testing.expectEqual(4, plan.count);
    try testing.expectEqual(both, plan.entries[0].sees);
    try testing.expectEqual(0, plan.entries[0].order.?);
    try testing.expectEqual(1, plan.entries[1].sees);
    try testing.expectEqual(1, plan.entries[1].order.?);
    try testing.expectEqual(2, plan.entries[2].sees);
    try testing.expectEqual(2, plan.entries[3].held);
    try testing.expectEqual(null, plan.entries[3].order);
    try testing.expectEqual(12, plan.push_words);
    try testing.expect(plan.eql(&plan));
    const alone: Plan = try .of(&layout, &vertex, null);
    try testing.expect(!plan.eql(&alone));
}

test "a program that reads a binding which its layout does not have is refused" {
    const layout: port.PipelineLayout = .{};
    const picture: port.Binding = .{ .class = .texture, .set = 0, .binding = 0, .register = 0 };
    const vertex = programOf(.vertex, (&picture)[0..1], null);
    try testing.expectError(error.Unsupported, Plan.of(&layout, &vertex, null));
}
