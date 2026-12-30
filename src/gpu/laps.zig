// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const clock = @import("memory.zig").clock;
const linux = std.os.linux;
const log = std.log.scoped(.zui);
const lap_ns = 100 * std.time.ns_per_us;

pub const Laps = struct {
    pub const Phase = enum {
        upload, commands, acquire, draw, made, layers, submit, present, after,
    };
    const phases = std.enums.values(Phase).len;

    from: [4]u64 = @splat(0),
    began: [4]u64 = @splat(0),
    ns: [phases]u64 = @splat(0),
    pages: [phases]u64 = @splat(0),

    fn now() [4]u64 {
        if (builtin.os.tag != .linux) return .{ clock(), 0, 0, 0 };
        var usage: linux.rusage = undefined;
        const done = linux.errno(linux.getrusage(linux.rusage.THREAD, &usage)) == .SUCCESS;
        if (!done) return .{ clock(), 0, 0, 0 };
        const pages: u64 = @intCast(usage.minflt + usage.majflt);
        return .{ clock(), pages, @intCast(usage.nvcsw), @intCast(usage.nivcsw) };
    }

    pub fn start(laps: *Laps) void {
        const at = now();
        laps.* = .{ .from = at, .began = at };
    }

    pub fn end(laps: *Laps, phase: Phase) void {
        const at = clock();
        const spent = at -| laps.from[0];
        laps.ns[@backingInt(phase)] += spent;
        if (spent >= lap_ns) {
            const use = now();
            laps.pages[@backingInt(phase)] += use[1] -| laps.from[1];
            laps.from = use;
        }
        laps.from[0] = at;
    }

    pub fn tell(laps: *const Laps) void {
        var us = laps.ns;
        var all: u64 = 0;
        for (&us) |*one| {
            all += one.*;
            one.* /= std.time.ns_per_us;
        }
        if (all <= 2 * std.time.ns_per_ms) return;
        const line = "slow send at {d} ns: upload, commands, acquire, draw, made, layers, " ++
            "submit, present, after it {any} us, pages in {any}, {d} sleeps, " ++
            "{d} times put off the CPU";
        const use = now();
        const slept, const off = .{ use[2] -| laps.began[2], use[3] -| laps.began[3] };
        log.info(line, .{ laps.from[0] -| all, us, laps.pages, slept, off });
    }
};
