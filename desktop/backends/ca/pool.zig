// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const api = @import("abi.zig");
const pixels = @import("pixels.zig");
const Allocator = std.mem.Allocator;
const Slot = @This().Storage;

pub const Storage = struct {
    io: api.Id = null,
    image: api.Id = null,
    plane: pixels.Plane = .{},
    bytes: u64 = 0,
    users: u32 = 0,
    locked: bool = false,
    occupied: if (api.native) void else bool = if (api.native) {} else false,

    fn create(gpa: Allocator, w: u32, h: u32) !Slot {
        if (w == 0 or h == 0) return error.Unavailable;
        if (!api.native) {
            const test_plane = try pixels.Plane.alloc(gpa, w, h, .bgra);
            return .{ .plane = test_plane, .bytes = test_plane.data.len };
        }
        const io = try api.surface(w, h);
        errdefer api.release(io);
        const pitch = api.IOSurfaceGetBytesPerRow(io);
        const size = api.IOSurfaceGetAllocSize(io);
        if (pitch < w * 4 or pitch > size / h) return error.Unavailable;
        return .{
            .io = io,
            .plane = .{ .width = w, .height = h, .pitch = pitch },
            .bytes = size,
        };
    }

    fn destroy(s: *Slot, gpa: Allocator) void {
        std.debug.assert(s.users == 0 and !s.locked);
        if (!api.native) s.plane.free(gpa);
        api.release(s.io);
        gpa.destroy(s);
    }

    fn idle(s: *const Slot) bool {
        if (s.users != 0 or s.locked) return false;
        if (!api.native) return !s.occupied;
        return !api.IOSurfaceIsInUse(s.io);
    }

    fn start(s: *Slot) !void {
        std.debug.assert(s.users == 0);
        if (api.native) {
            if (api.IOSurfaceLock(s.io, api.avoid_sync, null) != 0) return error.Busy;
            errdefer _ = api.IOSurfaceUnlock(s.io, api.avoid_sync, null);
            const ptr = api.IOSurfaceGetBaseAddress(s.io) orelse return error.Unavailable;
            const data: [*]u8 = @ptrCast(ptr);
            s.plane.data = data[0 .. s.plane.pitch * s.plane.height];
        }
        s.locked = true;
        s.users = 1;
    }

    pub fn seal(s: *Slot, space: api.Id) !void {
        std.debug.assert(s.locked and s.users == 1);
        s.locked = false;
        if (!api.native) return;
        if (api.IOSurfaceUnlock(s.io, api.avoid_sync, null) != 0) return error.Unavailable;
        s.image = try api.image(s.io, space, s.plane.width, s.plane.height);
    }

    pub fn read(s: *Slot) !pixels.Plane {
        std.debug.assert(s.users > 0 and !s.locked);
        if (!api.native) return s.plane;
        const flags = api.read_only | api.avoid_sync;
        if (api.IOSurfaceLock(s.io, flags, null) != 0) return error.Busy;
        errdefer _ = api.IOSurfaceUnlock(s.io, flags, null);
        const ptr = api.IOSurfaceGetBaseAddress(s.io) orelse return error.Unavailable;
        const bytes: [*]u8 = @ptrCast(ptr);
        s.plane.data = bytes[0 .. s.plane.pitch * s.plane.height];
        return s.plane;
    }

    pub fn endRead(s: *Slot) void {
        const flags = api.read_only | api.avoid_sync;
        if (api.native) _ = api.IOSurfaceUnlock(s.io, flags, null);
    }

    pub fn retain(s: *Slot) void {
        std.debug.assert(s.users > 0 and !s.locked);
        s.users += 1;
    }

    pub fn release(s: *Slot) void {
        std.debug.assert(s.users > 0);
        s.users -= 1;
        if (s.users != 0) return;
        if (api.native and s.locked) _ = api.IOSurfaceUnlock(s.io, api.avoid_sync, null);
        s.locked = false;
        api.release(s.image);
        s.image = null;
    }
};

pub const Pool = struct {
    list: std.ArrayList(*Slot) = .empty,
    limit: u64 = 0,
    used: u64 = 0,
    peak: u64 = 0,
    created: u32 = 0,

    pub fn configure(p: *Pool, w: u32, h: u32) void {
        p.limit = @as(u64, w) * h * 16 + (8 << 20);
    }

    pub fn deinit(p: *Pool, gpa: Allocator) void {
        for (p.list.items) |s| s.destroy(gpa);
        p.list.deinit(gpa);
        p.* = .{};
    }

    pub fn trim(p: *Pool, gpa: Allocator, threshold: u64) void {
        var i = p.list.items.len;
        while (i > 0 and p.used > threshold) {
            i -= 1;
            const slot = p.list.items[i];
            if (!slot.idle()) continue;
            p.used -= slot.bytes;
            slot.destroy(gpa);
            _ = p.list.swapRemove(i);
        }
    }

    pub fn acquire(p: *Pool, gpa: Allocator, w: u32, h: u32) !*Slot {
        for (p.list.items) |s| {
            if (s.plane.width != w or s.plane.height != h or !s.idle()) continue;
            try s.start();
            return s;
        }
        const least = @as(u64, w) * h * 4;
        if (least > p.limit) return error.OutOfMemory;
        if (p.used + least > p.limit) p.trim(gpa, p.limit - least);
        if (p.used + least > p.limit) return error.Busy;
        try p.list.ensureUnusedCapacity(gpa, 1);
        const slot = try gpa.create(Slot);
        slot.* = Slot.create(gpa, w, h) catch |err| {
            gpa.destroy(slot);
            return err;
        };
        errdefer slot.destroy(gpa);
        if (slot.bytes > p.limit) return error.OutOfMemory;
        if (p.used + slot.bytes > p.limit) p.trim(gpa, p.limit - slot.bytes);
        if (p.used + slot.bytes > p.limit) return error.Busy;
        try slot.start();
        p.list.appendAssumeCapacity(slot);
        p.used += slot.bytes;
        p.peak = @max(p.peak, p.used);
        p.created +%= 1;
        return slot;
    }
};

test "a submitted IOSurface remains immutable until both consumers have released it" {
    const gpa = std.testing.allocator;
    var p = Pool{ .limit = 2 * 16 * 16 * 4 };
    defer p.deinit(gpa);
    const a = try p.acquire(gpa, 16, 16);
    @memset(a.plane.data, 15);
    try a.seal(null);
    a.occupied = true;
    a.retain();
    a.release();
    const b = try p.acquire(gpa, 16, 16);
    try std.testing.expect(a != b);
    @memset(b.plane.data, 34);
    try b.seal(null);
    a.release();
    try std.testing.expectError(error.Busy, p.acquire(gpa, 16, 16));
    for (a.plane.data) |pixel| try std.testing.expectEqual(15, pixel);
    a.occupied = false;
    const again = try p.acquire(gpa, 16, 16);
    try std.testing.expect(again == a);
    again.release();
    b.release();
    p.trim(gpa, 0);
    try std.testing.expectEqual(0, p.used);
    try std.testing.expectEqual(2048, p.peak);
    try std.testing.expectEqual(2, p.created);
}
