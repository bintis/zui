// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");
const history = @import("../presentation.zig");
const areas = @import("zui_core").damage;
const Allocator = std.mem.Allocator;

pub fn clock() u64 {
    const io = std.Io.Threaded.global_single_threaded.io();
    return @intCast(std.Io.Clock.awake.now(io).nanoseconds);
}

pub fn Queue(comptime Stage: type) type {
    return struct {
        const Self = @This();
        const Shot = struct {
            stage: Stage = .{},
            ns: u64 = 0,
            rects: [areas.limit]zui.Box = undefined,
            count: usize = 0,
            bytes: usize = 0,

            fn boxes(s: *const Shot) []const zui.Box {
                return s.rects[0..s.count];
            }
        };

        slots: [3]Shot = @splat(.{}),
        scratch: Stage = .{},
        next: usize = 0,
        swap: bool = false,
        enabled: bool = false,
        complete: bool = true,
        pixels: []u8 = &.{},

        pub fn close(q: *Self, gpa: Allocator, d: anytype) void {
            for (&q.slots) |*s| s.stage.free(gpa, d);
            q.scratch.free(gpa, d);
            gpa.free(q.pixels);
            q.* = .{};
        }

        pub fn memory(q: *const Self) u64 {
            var bytes: u64 = q.pixels.len + q.scratch.bytes;
            for (&q.slots) |*s| bytes += s.stage.bytes;
            return bytes;
        }

        pub fn prepare(q: *Self, t: anytype) !void {
            if (!q.enabled) return;
            const reused = &q.slots[q.next].stage;
            q.swap = false;
            if (reused.fits(t.width, t.height)) return;
            const available = q.slots.len - t.unread;
            if (available > 1) {
                for (1..available) |i| {
                    const old = &q.slots[(q.next + i) % q.slots.len].stage;
                    if (old.fits(t.width, t.height)) {
                        std.mem.swap(Stage, old, reused);
                        return;
                    }
                }
            }
            q.swap = available == 0;
            const into = if (q.swap) &q.scratch else reused;
            if (!into.fits(t.width, t.height)) try into.prepare(t.gpa, t.device, t.width, t.height);
        }

        pub fn publish(q: *Self, t: anytype, rects: []const zui.Box, ns: u64) void {
            if (!q.enabled) return;
            const shot = &q.slots[q.next];
            if (q.swap) {
                std.mem.swap(Stage, &q.scratch, &shot.stage);
                q.scratch.free(t.gpa, t.device);
            }
            const whole = q.complete or t.unread == q.slots.len or rects.len == 0;
            if (whole) {
                shot.rects[0] = .{ .x = 0, .y = 0, .w = t.width, .h = t.height };
                shot.count = 1;
            } else {
                @memcpy(shot.rects[0..rects.len], rects);
                shot.count = rects.len;
            }
            shot.bytes = @intCast(history.area(shot.boxes()) * 4);
            shot.stage.record(t.device, &t.canvas, shot.boxes());
            shot.ns = ns;
            q.next = (q.next + 1) % q.slots.len;
            t.unread = @min(t.unread + 1, q.slots.len);
            q.complete = false;
        }

        pub fn read(q: *Self, t: anytype) !?zui.Tap {
            if (!q.enabled) {
                t.whole = true;
                q.enabled = true;
            }
            if (t.unread == 0) return null;
            const head = (q.next + q.slots.len - t.unread) % q.slots.len;
            const s = &q.slots[head];
            if (q.pixels.len < s.bytes) q.pixels = try t.gpa.realloc(q.pixels, s.bytes);
            const out = q.pixels[0..s.bytes];
            if (!try s.stage.read(t.device, s.boxes(), out)) return null;
            t.unread -= 1;
            if (t.unread == 0) q.next = head;
            return .{ .ns = s.ns, .rects = s.boxes(), .pixels = out };
        }
    };
}

pub fn pack(data: [*]const u8, pitch: usize, rects: []const zui.Box, out: []u8) void {
    var at: usize = 0;
    for (rects) |r| {
        const x: usize = @intCast(r.x);
        const y: usize = @intCast(r.y);
        const row = @as(usize, r.w) * 4;
        for (0..r.h) |i| {
            @memcpy(out[at..][0..row], (data + (y + i) * pitch + x * 4)[0..row]);
            at += row;
        }
    }
    std.debug.assert(at == out.len);
}

test "readback packs multiple rectangles without the driver pitch or surrounding pixels" {
    var padded: [3 * 20]u8 = undefined;
    for (&padded, 0..) |*b, i| b.* = @intCast(i);
    var out: [20]u8 = undefined;
    pack(&padded, 20, &.{
        .{ .x = 1, .y = 1, .w = 2, .h = 2 },
        .{ .x = 3, .y = 0, .w = 1, .h = 1 },
    }, &out);
    try std.testing.expectEqualSlices(u8, padded[24..32], out[0..8]);
    try std.testing.expectEqualSlices(u8, padded[44..52], out[8..16]);
    try std.testing.expectEqualSlices(u8, padded[12..16], out[16..20]);
}
