// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const HostHeap = struct {
    bytes: std.atomic.Value(usize) = .init(0),

    pub const countable = @TypeOf(std.c.malloc_usable_size) != void;
    pub var vulkan: HostHeap = .{};
    pub var count_vulkan = false;

    pub fn held(h: *HostHeap, block: ?*anyopaque, before: usize) ?*anyopaque {
        const kept = block orelse return null;
        _ = h.bytes.fetchAdd(std.c.malloc_usable_size(kept), .monotonic);
        _ = h.bytes.fetchSub(before, .monotonic);
        return kept;
    }

    pub fn free(h: *HostHeap, block: ?*anyopaque) void {
        _ = h.bytes.fetchSub(std.c.malloc_usable_size(block), .monotonic);
        std.c.free(block);
    }
};
