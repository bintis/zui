// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const records = @import("records.zig");
const Allocator = std.mem.Allocator;
const Entry = records.Entry;
const Tag = zui.Tag;
const testing = std.testing;

pub const Entries = struct {
    const ratio = @divExact(@sizeOf(Entry), @sizeOf(Tag));

    pub const empty: Entries = .{};

    items: []Entry = &.{},
    capacity: usize = 0,
    tagged: usize = 0,

    pub fn deinit(self: *Entries, gpa: Allocator) void {
        gpa.free(self.items.ptr[0..self.capacity]);
    }

    pub fn clearRetainingCapacity(self: *Entries) void {
        self.shrinkRetainingCapacity(0);
    }

    pub fn shrinkRetainingCapacity(self: *Entries, count: usize) void {
        self.items.len = count;
        self.tagged = @min(self.tagged, count);
    }

    fn room(self: *const Entries) usize {
        return self.capacity * ratio / (ratio + 1);
    }

    fn labels(self: *const Entries) [*]Tag {
        return @ptrCast(self.items.ptr + self.room());
    }

    pub fn tags(self: *const Entries) []const Tag {
        return self.labels()[0..self.tagged];
    }

    fn grow(self: *Entries, gpa: Allocator, size: usize) !void {
        const storage = try gpa.realloc(self.items.ptr[0..self.capacity], size);
        self.items.ptr = storage.ptr;
        const source = self.labels()[0..self.items.len];
        self.capacity = size;
        @memmove(self.labels()[0..source.len], source);
    }

    pub fn ensureTotalCapacityPrecise(self: *Entries, gpa: Allocator, n: usize) !void {
        if (n > self.room()) try self.grow(gpa, n +| ((n - 1) / ratio + 1));
    }

    pub fn ensureUnusedCapacity(self: *Entries, gpa: Allocator, n: usize) !void {
        const needed = self.items.len +| n;
        if (needed <= self.room()) return;
        try self.grow(gpa, std.ArrayList(Entry).growCapacity(@max(needed, self.capacity + 1)));
    }

    pub fn append(self: *Entries, gpa: Allocator, entry: Entry, tag: Tag) !void {
        try self.ensureUnusedCapacity(gpa, 1);
        self.appendAssumeCapacity(entry, tag);
    }

    pub fn appendAssumeCapacity(self: *Entries, entry: Entry, tag: Tag) void {
        const at = self.items.len;
        std.debug.assert(at < self.room());
        self.items.len += 1;
        self.items[at] = entry;
        self.labels()[at] = tag;
        if (tag != 0) self.tagged = at + 1;
    }
};

test "entry growth keeps every tag including anonymous and trailing items" {
    var entries = Entries{};
    const gpa = testing.allocator;
    defer entries.deinit(gpa);
    var tags: [1025]Tag = @splat(0);
    for (&tags, 0..) |*tag, i| {
        if (i % 3 == 0) tag.* = @intCast(i + 100);
        try entries.ensureTotalCapacityPrecise(gpa, i + 1);
        try entries.append(gpa, .{
            .bounds = .{},
            .hash = i,
            .first = @intCast(i),
            .count = 1,
            .group = records.none,
        }, tag.*);
    }
    try testing.expectEqualSlices(Tag, tags[0..1024], entries.tags());
    for (entries.items, 0..) |e, i| try testing.expectEqual(i, e.hash);
    entries.shrinkRetainingCapacity(10);
    try testing.expectEqualSlices(Tag, tags[0..10], entries.tags());
    entries.clearRetainingCapacity();
    try testing.expectEqual(0, entries.tags().len);
    try entries.ensureUnusedCapacity(gpa, 8192);
    try testing.expect(entries.room() >= 8192);
}

test "entry allocation failure preserves both columns" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{
        .fail_index = 1,
        .resize_fail_index = 0,
    });
    const gpa = failing.allocator();
    var entries = Entries{};
    defer entries.deinit(gpa);
    const item = Entry{ .bounds = .{}, .hash = 42, .first = 0, .count = 1, .group = records.none };
    try entries.append(gpa, item, 17);
    try testing.expectError(error.OutOfMemory, entries.ensureUnusedCapacity(gpa, 4096));
    try testing.expectEqual(item, entries.items[0]);
    try testing.expectEqualSlices(Tag, &.{17}, entries.tags());
}
