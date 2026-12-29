// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const ns = std.time.ns_per_s;
const Io = std.Io;
const Ref = ?*anyopaque;
const State = enum { pending, ready, missing, reused, disjoint, invalid, failed };

const Row = struct {
    tick: u32,
    input: u64 = 0,
    submitted: u64 = 0,
    aggregate: u64 = 0,
    retries: u32 = 0,
    generation: u64 = 0,
    slot: usize = 0,
    serial: u64 = 0,
    state: State = .pending,
    low: u64 = 0,
    high: u64 = 0,
    period: f64 = 0,
    elapsed: u64 = 0,
    observed: u64 = 0,

    fn finish(self: *Row, period: f64) State {
        if (self.high <= self.low or !(period > 0)) return .invalid;
        self.period = period;
        const dt: f64 = @floatFromInt(self.high - self.low);
        const duration = dt * period;
        if (!(duration >= 1 and duration < 0x1p64)) return .invalid;
        self.elapsed = @intFromFloat(duration);
        return .ready;
    }

    fn save(self: Row, out: anytype, round: usize) !void {
        const fmt = "query,{d},{d},{d},{d},{d},{d},{d},{d},{s},{d},{d},{d},{d},{d}";
        try out.send(fmt, .{
            round,                self.tick,     self.input,      self.submitted,
            self.aggregate,       self.retries,  self.generation, self.slot,
            @tagName(self.state), self.low,      self.high,       self.period,
            self.elapsed,         self.observed,
        });
    }
};

fn vulkan(row: *Row, target: anytype) State {
    const vk = @import("vulkan");
    const device = target.device;
    const d = &device.d;
    const slot = &target.slots[row.slot];
    if (slot.round != row.serial) return .reused;
    if (slot.pending) {
        const rc = d.vkWaitForFences(device.handle, 1, &slot.fence, 1, 0);
        if (rc == vk.VK_TIMEOUT) return .pending;
        if (rc != vk.VK_SUCCESS) return .failed;
    }
    const first: u32 = @intCast(row.slot * 2);
    var values = [2]u64{ 0, 0 };
    const flags = vk.VK_QUERY_RESULT_64_BIT;
    const get = d.vkGetQueryPoolResults;
    const rc = get(device.handle, target.timer, first, 2, 16, &values, 8, flags);
    if (rc == vk.VK_NOT_READY) return .pending;
    if (rc != vk.VK_SUCCESS) return .failed;
    row.low, row.high = values;
    return row.finish(device.tick);
}

fn dxRead(ctx: Ref, query: Ref, out: anytype) State {
    const method = @import("dxgi_probe.zig").method;
    const Get = fn (Ref, Ref, Ref, u32, u32) callconv(.winapi) i32;
    const rc = method(ctx, 29, Get)(ctx, query, out, @sizeOf(@TypeOf(out.*)), 1);
    return switch (rc) {
        0 => .ready,
        1 => .pending,
        else => .failed,
    };
}

fn d3d11(row: *Row, target: anytype) State {
    const timer = &target.driver.timer;
    if (!timer.available) return .missing;
    const q = &timer.queries[row.slot];
    if (!q.valid) return .reused;
    const ctx = target.device.ctx;
    var span: extern struct { frequency: u64, broken: i32 } = undefined;
    const a = dxRead(ctx, q.span, &span);
    if (a != .ready) return a;
    if (span.broken != 0 or span.frequency == 0) return .disjoint;
    const b = dxRead(ctx, q.begin, &row.low);
    if (b != .ready) return b;
    const c = dxRead(ctx, q.end, &row.high);
    if (c != .ready) return c;
    return row.finish(ns / @as(f64, @floatFromInt(span.frequency)));
}

fn generation(target: anytype) u64 {
    if (@hasField(@TypeOf(target.*), "session")) return target.session.generation;
    return 0;
}

const Queue = struct {
    pending: [8]?*Row = @splat(null),

    fn push(self: *Queue, row: *Row, index: usize) void {
        if (self.pending[index]) |old| old.state = .reused;
        self.pending[index] = row;
        row.slot = index;
    }

    fn submit(self: *Queue, row: *Row, target: anytype, comptime dx: bool) void {
        row.generation = generation(target);
        if (dx) {
            if (row.retries != 0) {
                for (&self.pending) |*item| {
                    if (item.*) |older| older.state = .reused;
                    item.* = null;
                }
            }
            const t = &target.driver.timer;
            if (!t.available or !t.ended) {
                row.state = .missing;
                return;
            }
            const n = t.queries.len;
            self.push(row, (t.head + t.used + n - 1) % n);
        } else {
            row.serial = target.slots[target.slot].round;
            self.push(row, target.slot);
        }
    }

    fn observe(self: *Queue, target: anytype, stamp: u64, comptime dx: bool) void {
        for (&self.pending) |*item| {
            const row = item.* orelse continue;
            row.state = if (row.generation != generation(target))
                .reused
            else if (dx)
                d3d11(row, target)
            else
                vulkan(row, target);
            if (row.state == .pending) continue;
            row.observed = stamp;
            item.* = null;
        }
    }
};

pub fn run(probe: anytype, cfg: anytype, clock: anytype, comptime dx: bool) !void {
    const kind = cfg.only orelse return error.ExpectedCase;
    if (kind == .fixed or cfg.duration == 0) return error.ExpectedMotion;
    const count = cfg.duration * cfg.hz;
    if (count > 1_000_000) return error.TooManyRequests;
    const out = probe.out;
    const target = probe.host.canvas.target;
    try out.send("queries,{s},{d}", .{ @tagName(kind), count });
    const pace = @TypeOf(probe.*).pace;
    const rows = try std.heap.c_allocator.alloc(Row, count);
    defer std.heap.c_allocator.free(rows);
    for (0..cfg.rounds) |round| {
        _ = try probe.record(kind, 0, true);
        const warm = clock(out.io);
        var tick: u32 = 1;
        while (tick <= cfg.warm * cfg.hz) : (tick += 1) {
            _ = try pace(out.io, warm, tick, cfg.hz);
            _ = try probe.record(kind, tick, false);
        }
        var queue: Queue = .{};
        const start = clock(out.io);
        for (rows, 1..) |*row, i| {
            _ = try pace(out.io, start, @intCast(i), cfg.hz);
            queue.observe(target, clock(out.io), dx);
            const s = try probe.record(kind, tick, false);
            row.* = .{
                .tick = tick,
                .input = s.input,
                .submitted = s.end,
                .aggregate = s.gpu,
                .retries = s.retries,
            };
            queue.submit(row, target, dx);
            tick += 1;
        }
        try Io.sleep(out.io, .fromMilliseconds(50), .awake);
        queue.observe(target, clock(out.io), dx);
        for (rows) |row| try row.save(out, round);
    }
}

test "Keep late queries distinct from zero duration and overwritten observations" {
    const expect = std.testing.expect;
    var queue: Queue = .{};
    var a = Row{ .tick = 1 };
    var b = Row{ .tick = 2 };
    queue.push(&a, 1);
    queue.push(&b, 1);
    try expect(a.state == .reused and b.state == .pending);
    try expect(b.finish(1) == .invalid);
    b.low, b.high = .{ 3, 11 };
    try expect(b.finish(0) == .invalid);
    try expect(b.finish(1.25) == .ready and b.elapsed == 10);
}
