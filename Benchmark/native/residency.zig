// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const profile = @import("profile.zig");
const heap = @import("zui").HostHeap;
const Scene = @import("scene.zig").Case;
const Info = extern struct {
    arena: usize,
    ordblks: usize,
    smblks: usize,
    hblks: usize,
    hblkhd: usize,
    usmblks: usize,
    fsmblks: usize,
    uordblks: usize,
    fordblks: usize,
    keepcost: usize,
};

extern "c" fn mallinfo2() Info;
extern "c" fn malloc_trim(usize) c_int;

fn amount(text: []const u8, key: []const u8) !u64 {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, key)) continue;
        var parts = std.mem.tokenizeAny(u8, line[key.len..], " \t");
        const number = parts.next() orelse return error.NoAmount;
        return try std.fmt.parseInt(u64, number, 10) * 1024;
    }
    return error.NoEntry;
}

fn snapshot(out: anytype, phase: []const u8, index: usize, turn: usize) !void {
    var buf: [8192]u8 = undefined;
    const dir = std.Io.Dir.cwd();
    const src = try dir.readFile(out.io, "/proc/self/status", &buf);
    const seen = try amount(src, "VmRSS:");
    const anon = try amount(src, "RssAnon:");
    const file = try amount(src, "RssFile:");
    const total = mallinfo2();
    const live = profile.start();
    const in_vk = heap.vulkan.bytes.load(.monotonic);
    const fmt = "resident,{s},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}";
    const a = .{ phase, index, turn, live.live, live.peak, live.calls, in_vk };
    const b = .{ total.arena, total.uordblks, total.fordblks, total.hblkhd, total.hblks };
    try out.send(fmt, a ++ b ++ .{ seen, anon, file });
}

pub fn start(out: anytype, observed: bool) !void {
    if (!heap.countable or !profile.enabled) return error.MissingCounters;
    heap.count_vulkan = observed;
    try out.send("observed,{d}", .{@intFromBool(observed)});
    try snapshot(out, "pre", 0, 0);
}

pub fn end(out: anytype) !void {
    defer heap.count_vulkan = false;
    try snapshot(out, "closed", 0, 0);
    _ = malloc_trim(0);
    try snapshot(out, "trimmed", 0, 0);
}

pub fn run(probe: anytype, cfg: anytype) !void {
    if (cfg.frames == 0) return error.Empty;
    const cv = probe.host.canvas;
    const out = probe.out;
    try snapshot(out, "open", 0, 0);
    for (0..cfg.rounds) |round| {
        for (std.enums.values(Scene)) |kind| {
            if (cfg.only) |only| if (kind != only) continue;
            _ = try probe.record(kind, 0, true);
            const name = @tagName(kind);
            try snapshot(out, name, round, 0);
            for (1..cfg.frames + 1) |step| {
                if (kind != .fixed) {
                    _ = try probe.record(kind, @intCast(step), false);
                } else {
                    try probe.host.pump();
                    const time = std.time.ns_per_s + probe.id * 8_333_333;
                    const quiet = cv.frame(time, @import("scene.zig").background);
                    if (quiet.drawn or quiet.more) return error.IdleWork;
                }
                if (step % 500 == 0 or step == cfg.frames) try snapshot(out, name, round, step);
            }
            try probe.memory(name, @intCast(round));
        }
    }
    _ = cv.rest();
    try cv.trim();
    try snapshot(out, "rest", 0, 0);
}
