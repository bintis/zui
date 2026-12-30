// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const api = @import("abi.zig");
const Ref = api.Ref;
const call = api.method;
const check = api.check;
const drop = api.drop;
const Device = @import("device.zig");
const readback = @import("../readback.zig");
const Image = @import("resources.zig").Image;

pub const Stage = struct {
    handle: Ref = null,
    width: u32 = 0,
    height: u32 = 0,
    bytes: u64 = 0,

    pub fn free(s: *Stage, _: std.mem.Allocator, _: *Device) void {
        drop(s.handle);
        s.* = .{};
    }

    pub fn fits(s: Stage, w: u32, h: u32) bool {
        return s.width == w and s.height == h;
    }

    pub fn prepare(s: *Stage, gpa: std.mem.Allocator, d: *Device, w: u32, h: u32) !void {
        if (s.fits(w, h)) return;
        const image = try d.create(5, api.Texture{
            .width = w,
            .height = h,
            .bind = 0,
            .usage = api.staging,
            .access = api.cpu_read,
        });
        s.free(gpa, d);
        s.* = .{ .handle = image, .width = w, .height = h, .bytes = @as(u64, w) * h * 4 };
    }

    pub fn record(s: Stage, d: *Device, src: *const Image, boxes: []const zui.Box) void {
        for (boxes) |b| {
            const x: u32 = @intCast(b.x);
            const y: u32 = @intCast(b.y);
            d.copy(s.handle, x, y, src.handle, .of(x, y, b.w, b.h));
        }
        d.flush();
    }

    pub fn read(s: Stage, d: *Device, boxes: []const zui.Box, out: []u8) !bool {
        const Map = fn (Ref, Ref, u32, u32, u32, *api.Mapped) callconv(.winapi) i32;
        const Unmap = fn (Ref, Ref, u32) callconv(.winapi) void;
        var mapped: api.Mapped = undefined;
        check(call(d.ctx, 14, Map)(d.ctx, s.handle, 0, 1, api.dont_wait, &mapped)) catch |err| {
            if (err == error.Busy) return false;
            return err;
        };
        defer call(d.ctx, 15, Unmap)(d.ctx, s.handle, 0);
        readback.pack(mapped.ptr, mapped.pitch, boxes, out);
        return true;
    }
};

const Query = struct {
    span: Ref = null,
    begin: Ref = null,
    end: Ref = null,
    valid: bool = false,

    fn init(self: *Query, d: *Device) api.Error!void {
        self.span = try d.state(24, [2]u32{ 3, 0 });
        self.begin = try d.state(24, [2]u32{ 2, 0 });
        self.end = try d.state(24, [2]u32{ 2, 0 });
    }

    fn deinit(self: *Query) void {
        drop(self.end);
        drop(self.begin);
        drop(self.span);
        self.* = .{};
    }

    fn mark(self: Query, d: *Device, start: bool) void {
        const Mark = fn (Ref, Ref) callconv(.winapi) void;
        const finish = call(d.ctx, 28, Mark);
        if (start) {
            call(d.ctx, 27, Mark)(d.ctx, self.span);
            finish(d.ctx, self.begin);
        } else {
            finish(d.ctx, self.end);
            finish(d.ctx, self.span);
        }
    }

    fn value(d: *Device, resource: Ref, out: anytype) api.Error!bool {
        const Get = fn (Ref, Ref, Ref, u32, u32) callconv(.winapi) i32;
        const rc = call(d.ctx, 29, Get)(d.ctx, resource, out, @sizeOf(@TypeOf(out.*)), 1);
        try check(rc);
        return rc == 0;
    }

    fn elapsed(self: Query, d: *Device) api.Error!?u64 {
        var span: api.Disjoint = undefined;
        if (!try value(d, self.span, &span)) return null;
        if (!self.valid or span.broken != 0 or span.frequency == 0) return 0;
        var start: u64 = 0;
        var stop: u64 = 0;
        if (!try value(d, self.begin, &start)) return null;
        if (!try value(d, self.end, &stop)) return null;
        const ticks: u128 = stop -| start;
        return @intCast((ticks * std.time.ns_per_s) / span.frequency);
    }
};

pub const Timer = struct {
    queries: [8]Query = @splat(.{}),
    available: bool = false,
    opened: bool = false,
    head: usize = 0,
    used: usize = 0,
    saved: u64 = 0,
    ended: bool = false,

    pub fn init(self: *Timer, d: *Device) void {
        for (&self.queries) |*q| q.init(d) catch return self.close();
        self.available = true;
    }

    pub fn close(self: *Timer) void {
        for (&self.queries) |*q| q.deinit();
        self.* = .{};
    }

    fn next(self: *Timer) *Query {
        return &self.queries[(self.head + self.used) % self.queries.len];
    }

    pub fn prepare(self: *Timer, d: *Device) void {
        self.ended = false;
        if (!self.available) return;
        if (self.used == self.queries.len) self.saved += self.collect(d);
    }

    pub fn begin(self: *Timer, d: *Device) void {
        if (!self.available or self.used == self.queries.len) return;
        self.next().mark(d, true);
        self.opened = true;
    }

    pub fn end(self: *Timer, d: *Device) void {
        if (!self.opened) return;
        self.next().mark(d, false);
        self.next().valid = false;
        self.opened = false;
        self.ended = true;
        self.used += 1;
    }

    pub fn discard(self: *Timer) void {
        if (!self.ended) return;
        self.ended = false;
        self.used -= 1;
    }

    pub fn accept(self: *Timer) void {
        if (!self.ended) return;
        self.queries[(self.head + self.used - 1) % self.queries.len].valid = true;
    }

    pub fn read(self: *Timer, d: *Device) u64 {
        const prior = self.saved;
        self.saved = 0;
        return prior + self.collect(d);
    }

    fn collect(self: *Timer, d: *Device) u64 {
        var sum: u64 = 0;
        const count = self.used;
        for (0..count) |_| {
            const next_ns = self.first(d) orelse break;
            sum += next_ns;
        }
        return sum;
    }

    fn first(self: *Timer, d: *Device) ?u64 {
        const result = self.queries[self.head].elapsed(d) catch {
            self.close();
            return null;
        };
        if (result == null) return null;
        self.head = (self.head + 1) % self.queries.len;
        self.used -= 1;
        return result.?;
    }
};

test "a discarded command list cannot consume the preceding timestamp" {
    var timer = Timer{ .used = 2, .head = 7, .ended = true };
    timer.queries[7].valid = true;
    timer.discard();
    timer.discard();
    try std.testing.expectEqual(1, timer.used);
    try std.testing.expectEqual(7, timer.head);
    try std.testing.expect(timer.queries[7].valid);
    try std.testing.expect(!timer.ended);
}
