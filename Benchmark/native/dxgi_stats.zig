// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const method = @import("dxgi_probe.zig").method;
const Io = std.Io;
const Ref = ?*anyopaque;
const ns = std.time.ns_per_s;

const Stats = extern struct {
    present: u32 = 0,
    refresh: u32 = 0,
    sync: u32 = 0,
    qpc: i64 = 0,
    gpu: i64 = 0,

    fn vblank(self: Stats, status: i32, hz: u64) ?u64 {
        if (status != 0 or self.present == 0 or self.qpc <= 0 or hz == 0) return null;
        if (self.refresh == 0 or self.refresh != self.sync) return null;
        const ticks: u128 = @intCast(self.qpc);
        return std.math.cast(u64, ticks * ns / hz);
    }
};

const Row = struct {
    due: u64 = 0,
    started: u64 = 0,
    submitted: u64 = 0,
    retries: u32 = 0,
    generation: u64 = 0,
    last_hr: i32 = 0,
    last: u32 = 0,
    read_hr: i32 = 0,
    stats: Stats = .{},
    observed: u64 = 0,

    fn observe(row: *Row, host: anytype, io: Io, clock: anytype) !void {
        const target = host.canvas.target;
        const chain = target.driver.chain.handle orelse return error.MissingChain;
        const Last = fn (Ref, *u32) callconv(.winapi) i32;
        const Read = fn (Ref, *Stats) callconv(.winapi) i32;
        row.generation = target.session.generation;
        row.last_hr = method(chain, 17, Last)(chain, &row.last);
        row.read_hr = method(chain, 16, Read)(chain, &row.stats);
        row.observed = clock(io);
    }

    fn save(row: Row, out: anytype, round: usize, index: usize, hz: u64) !void {
        const s = row.stats;
        const fmt = "dxgi,{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}";
        try out.send(fmt, .{
            round,         index,       row.due,                            row.started,
            row.submitted, row.retries, row.generation,                     row.last_hr,
            row.last,      row.read_hr, s.present,                          s.refresh,
            s.sync,        s.qpc,       s.vblank(row.read_hr, hz) orelse 0, row.observed,
        });
    }
};

pub fn run(probe: anytype, cfg: anytype, clock: anytype) !void {
    const kind = cfg.only orelse return error.ExpectedCase;
    if (!cfg.visible) return error.ExpectedVisibleWindow;
    if (kind == .fixed or cfg.duration == 0) return error.ExpectedMotion;
    const count = cfg.duration * cfg.hz;
    if (count > 1_000_000) return error.TooManyRequests;
    const win = std.os.windows;
    var qpf: win.LARGE_INTEGER = undefined;
    if (!win.ntdll.RtlQueryPerformanceFrequency(&qpf).toBool() or qpf <= 0) return error.Clock;
    const hz: u64 = @intCast(qpf);
    const out = probe.out;
    try out.send("dxgi_stats,{s},{d},{d}", .{ @tagName(kind), hz, count });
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
        const start = clock(out.io);
        for (rows, 1..) |*row, i| {
            const due = try pace(out.io, start, @intCast(i), cfg.hz);
            const s = try probe.record(kind, tick, false);
            row.* = .{
                .due = due,
                .started = s.input,
                .submitted = s.end,
                .retries = s.retries,
            };
            try row.observe(probe.host, out.io, clock);
            tick += 1;
        }
        try Io.sleep(out.io, .fromMilliseconds(50), .awake);
        try probe.host.pump();
        var tail: Row = .{};
        try tail.observe(probe.host, out.io, clock);
        for (rows, 1..) |row, i| try row.save(out, round, i, hz);
        try tail.save(out, round, 0, hz);
    }
}

test "Only synchronized DXGI refresh counters identify a vblank" {
    const expect = std.testing.expect;
    try expect(@sizeOf(Stats) == 32 and @offsetOf(Stats, "qpc") == 16);
    const hz = 10_000_000;
    var s = Stats{ .present = 9, .refresh = 10, .sync = 10, .qpc = 18_000_000_001 };
    try expect(s.vblank(0, hz).? == 1_800_000_000_100);
    try expect(s.vblank(-1, hz) == null);
    try expect(s.vblank(0, 0) == null);
    s.sync += 1;
    try expect(s.vblank(0, hz) == null);
    s.refresh += 1;
    s.qpc = -1;
    try expect(s.vblank(0, hz) == null);
    s.qpc = std.math.maxInt(i64);
    try expect(s.vblank(0, hz) == null);
}
