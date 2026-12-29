// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const cases = @import("scene.zig");
const options = @import("options");
const Fixture = cases.Fixture;
const Case = cases.Case;
const t = std.testing;
const width = 960;
const height = 540;
const size = zui.Size{ .width = width, .height = height, .scale = 1 };
const Suite = enum { board, migration, reuse };
const Mode = enum { board, board_full };
const Config = struct {
    width: u32 = 960,
    height: u32 = 540,
    frames: u32 = options.frames,
    rounds: u32 = 4,
    only: ?Case = null,
    mode: Mode,
};

const Host = struct {
    canvas: *zui.Canvas,
    size: zui.Size,

    pub fn resize(host: *Host, next: zui.Size) !void {
        host.canvas.resize(next);
        host.size = next;
    }

    pub fn pump(_: *Host) !void {}
};

const Output = struct {
    io: std.Io,

    pub fn send(_: Output, comptime fmt: []const u8, args: anytype) !void {
        if (!std.mem.startsWith(u8, fmt, "scale")) std.debug.print(fmt ++ "\n", args);
    }
};

const Input = struct {
    kind: Case,
    tick: u32,
    full: bool,
    now_ns: u64,
    old: void,
    start: u64,
    background: zui.Color,
};

const Sample = struct {
    checksum: u64 = 0,
    clear: bool,

    pub fn save(_: Sample, _: Output, _: Case, _: u32) !void {}
};

const Probe = struct {
    host: *Host,
    snapshot: []u8,
    fixture: *Fixture,
    out: Output,
    id: u64 = 0,
    full: bool,
    reference: *std.ArrayList(u64),
    count: usize = 0,
    prior: u64 = 0,
    scrolled: u64 = 0,
    hits: u64 = 0,

    pub fn submit(self: *Probe, in: Input) !Sample {
        const c = self.host.canvas;
        try t.expectEqual(self.full, in.full);
        if (in.tick == 0 or in.full) c.target.whole = true;
        if (in.full) c.target.session.generation +%= 1;
        const frame = c.frame(in.now_ns, in.background);
        if (!frame.drawn) {
            const details = .{ @tagName(in.kind), in.tick, c.status() };
            std.debug.print("no frame {s} {d} {any}\n", details);
            return error.NoFrame;
        }
        const info = c.diagnostics();
        try t.expect(info.presented);
        try t.expect(info.active_layers != 0);
        self.scrolled += info.scroll_pixels;
        self.hits += info.cache_hits;
        return .{ .clear = frame.clear };
    }

    pub fn read(self: *Probe, kind: Case, tick: u32, round: u32) !u64 {
        const c = self.host.canvas;
        const tap = try c.tapped() orelse return error.MissingTap;
        try t.expect(tap.ns >= self.prior and tap.ns != 0);
        self.prior = tap.ns;
        const full = tick == 0 or self.full;
        try @import("capture.zig").replay(self.snapshot, width, height, tap, full);
        const hash = std.hash.Wyhash.hash(0, self.snapshot);
        if (self.full) {
            try self.reference.append(t.allocator, hash);
        } else {
            const expected = self.reference.items[self.count];
            if (hash != expected) {
                const msg = "{s} scale {d} tick {d} expected {x} got {x} {any}\n";
                const details = .{ @tagName(kind), c.size.scale, tick, expected, hash, tap.rects };
                std.debug.print(msg, details);
                try self.explain(expected);
                return error.DamagedFrame;
            }
        }
        _ = round;
        self.count += 1;
        return hash;
    }

    fn explain(self: *Probe, expected: u64) !void {
        const c = self.host.canvas;
        const target = c.target;
        target.whole = true;
        target.session.generation +%= 1;
        c.setOptimizations(.{ .partial_copy = false, .scroll = false, .glass = false });
        var shown = zui.Frame{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
        try target.driver.draw(c, &shown);
        try target.driver.present(c, &.{});
        const bytes = target.canvas.output.data;
        const ref = std.hash.Wyhash.hash(0, bytes);
        if (ref != expected) std.debug.print("fresh sample {x}\n", .{ref});
        var different: usize = 0;
        var peak: u16 = 0;
        for (0..width * height) |i| {
            const p = i * 4;
            const a = bytes[p..][0..4];
            const b = self.snapshot[p..][0..4];
            if (std.mem.eql(u8, a, b)) continue;
            if (different < 5) {
                const details = .{ i % width, i / width, a.*, b.* };
                std.debug.print("pixel {d},{d} full {any} incremental {any}\n", details);
            }
            for (a, b) |u, v| peak = @max(peak, @abs(@as(i16, u) - v));
            different += 1;
        }
        std.debug.print("{d} differing pixels, max step {d}\n", .{ different, peak });
    }

    pub fn memory(self: *Probe, _: []const u8, _: u32) !void {
        const c = self.host.canvas;
        const m = c.memory();
        try t.expect(m.canvas == width * height * 4 and m.taps != 0);
        try t.expect(c.target.driver.tiles.paint.resident <= zui.glass_mod.store_limit);
    }
};

fn compare(suite: Suite) !void {
    var reference: std.ArrayList(u64) = .empty;
    defer reference.deinit(t.allocator);
    for ([_]bool{ true, false }) |full| {
        var token: u8 = 0;
        const surface = zui.Surface{ .display = &token, .window = &token };
        const c = try zui.Canvas.open(t.allocator, surface, size);
        defer c.close();
        try t.expectEqual(zui.Backend.ca, c.capabilities().backend);
        var host = Host{ .canvas = c, .size = size };
        var fixture = try Fixture.open(c);
        defer fixture.close(c);
        try t.expectEqual(null, try c.tapped());
        const snapshot = try t.allocator.alloc(u8, width * height * 4);
        defer t.allocator.free(snapshot);
        @memset(snapshot, 0x3f);
        var probe = Probe{
            .host = &host,
            .fixture = &fixture,
            .out = .{ .io = t.io },
            .snapshot = snapshot,
            .reference = &reference,
            .full = full,
        };
        const cfg = Config{ .mode = if (full) .board_full else .board };
        switch (suite) {
            .board => try @import("panels.zig").run(&probe, cfg),
            .migration => try @import("migration.zig").run(&probe, cfg, full),
            .reuse => try @import("reuse.zig").run(&probe, cfg, full),
        }
        try t.expectEqual(reference.items.len, probe.count);
        if (suite == .reuse and !full and options.frames > 2) {
            try t.expect(probe.scrolled > 0);
            try t.expect(probe.hits > 0);
        }
    }
}

test "CA model replays the native board on all four scales" {
    try compare(.board);
}

test "CA model preserves path, gradient, border, UV, hit and animated overlay samples" {
    try compare(.migration);
}

test "CA model verifies scroll and glass reuse against independent full frames" {
    try compare(.reuse);
}
