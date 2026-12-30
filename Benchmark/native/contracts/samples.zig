// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Str = []const u8;
const Pixel = [4]u8;
const gpa = std.heap.page_allocator;
const w = 960;
const h = 540;
const pixels = w * h;
const scales = [_]usize{ 4, 5, 6, 8 };
const Kind = enum { sparse, fragments, scroll, drag, stream, glass, layers, mixed };
const Mask = enum { solid, outline, text, effects, image, other };
const Rule = enum { exact, desktop };

fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}

fn masks(kind: Kind, x: usize, y: usize) Mask {
    if (kind == .mixed) return .other;
    if (y >= 7 and y <= 57) {
        if (x >= 332 and x <= 423) return .text;
        if (x >= 230 and x < 328) return .outline;
        if (x >= 62 and x < 170) return .image;
    }
    if (x <= 470 and y >= 71 and y <= 260) {
        switch (kind) {
            .glass, .layers => return .effects,
            .scroll => if (x >= 30 and x <= 87) return .text,
            .stream => return .image,
            else => {},
        }
    }
    return .other;
}

fn flat(sample: []const Pixel, at: usize) bool {
    const current = sample[at];
    for (current) |v| if (v != 0 and v != 255) return false;
    if (at % w == 0 or at % w == w - 1 or at < w or at >= pixels - w) return true;
    inline for (.{ at - 1, at + 1, at - w, at + w }) |near| {
        if (!std.meta.eql(current, sample[near])) return false;
    }
    return true;
}

const Score = struct {
    total: usize = 0,
    different: usize = 0,
    max: Pixel = @splat(0),
    first: ?usize = null,

    fn add(s: *Score, at: usize, before: Pixel, after: Pixel) void {
        s.total += 1;
        if (std.meta.eql(before, after)) return;
        s.different += 1;
        if (s.first == null) s.first = at;
        for (before, after, &s.max) |x, y, *limit| {
            limit.* = @max(limit.*, @max(x, y) - @min(x, y));
        }
    }

    fn allow(s: Score, key: Mask, rule: Rule) bool {
        if (s.different == 0) return true;
        if (rule == .exact) return false;
        const limit: usize = switch (key) {
            .text => 1,
            .effects => 2,
            else => return false,
        };
        for (s.max) |v| if (v > limit) return false;
        return s.different * 100 <= s.total * limit;
    }
};

const Tally = [std.enums.values(Mask).len]Score;

fn judge(a: []const Pixel, b: []const Pixel, kind: Kind, scale: usize) Tally {
    var list: Tally = @splat(.{});
    for (a, b, 0..) |x, y, i| {
        const which = if (flat(a, i))
            Mask.solid
        else
            masks(kind, ((i % w) * 4 + 2) / scale, ((i / w) * 4 + 2) / scale);
        list[@backingInt(which)].add(i, x, y);
    }
    return list;
}

fn name(buf: []u8, prefix: Str, kind: Kind, suffix: Str) !Str {
    const family = if (kind == .mixed) "pieces" else "panels";
    return std.fmt.bufPrint(buf, "{s}-{s}{s}", .{ prefix, family, suffix });
}

fn nth(line: Str, index: usize) !Str {
    var fields = std.mem.splitScalar(u8, line, ',');
    for (0..index) |_| _ = fields.next() orelse return error.MissingColumn;
    return fields.next() orelse return error.MissingColumn;
}

const Image = struct {
    data: []const u8,
    clear: bool,

    fn row(data: Str, kind: Kind, round: usize, tick: usize) !struct { u64, bool } {
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        var found: ?u64 = null;
        var clear = false;
        var completed = false;
        var started = false;
        var key: [256]u8 = undefined;
        const mark = try std.fmt.bufPrint(&key, "frame,{s},{d},{d},", .{
            @tagName(kind), round, tick,
        });
        while (lines.next()) |line| {
            if (completed) return error.TrailingData;
            if (eq(line, "done")) completed = true;
            if (std.mem.startsWith(u8, line, "start,")) {
                if (started) return error.RepeatedRun;
                const mode = if (kind == .mixed) "migration_full" else "board_full";
                if (!eq(try nth(line, 2), mode)) return error.WrongMode;
                if (!eq(try nth(line, 3), "960") or !eq(try nth(line, 4), "540")) {
                    return error.WrongSize;
                }
                if (!eq(try nth(line, 8), "4")) return error.MissingScales;
                started = true;
            }
            if (!std.mem.startsWith(u8, line, mark)) continue;
            if (!started or found != null) return error.InvalidFrame;
            if (!eq(try nth(line, 9), "518400")) return error.Partial;
            clear = try std.fmt.parseInt(u1, try nth(line, 15), 10) != 0;
            found = try std.fmt.parseInt(u64, try nth(line, 17), 16);
        }
        if (!completed) return error.Incomplete;
        return .{ found orelse return error.MissingFrame, clear };
    }

    fn read(io: Io, prefix: Str, kind: Kind, round: usize, tick: usize) !Image {
        var path: [8192]u8 = undefined;
        const dir = Io.Dir.cwd();
        const csv = try name(&path, prefix, kind, ".csv");
        const table = try dir.readFileAlloc(io, csv, gpa, .limited(8 << 20));
        defer gpa.free(table);
        const hash, const clear = try row(table, kind, round, tick);
        var file: [160]u8 = undefined;
        const base = try std.fmt.bufPrint(&file, "-{s}-{d}-{d}", .{ @tagName(kind), round, tick });
        const n = base.len;
        @memcpy(file[n..][0..6], ".rects");
        const rect = try name(&path, prefix, kind, file[0 .. n + 6]);
        const text = try dir.readFileAlloc(io, rect, gpa, .limited(128));
        defer gpa.free(text);
        if (!eq(std.mem.trimEnd(u8, text, "\r\n"), "0,0,960,540")) return error.NotFull;
        @memcpy(file[n..][0..5], ".bgra");
        const frame = try name(&path, prefix, kind, file[0 .. n + 5]);
        const data = try dir.readFileAlloc(io, frame, gpa, .limited(pixels * 4 + 1));
        errdefer gpa.free(data);
        if (data.len != pixels * 4) return error.WrongSize;
        if (std.hash.Wyhash.hash(0, data) != hash) return error.UnrelatedImage;
        return .{ .data = data, .clear = clear };
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedRuleAndTwoPrefixes;
    const rule = std.meta.stringToEnum(Rule, args[1]) orelse return error.BadPolicy;
    const out = Io.File.stdout();
    const io = init.io;
    const heading = "kind,round,tick,mask,pixels,different,b,g,r,a,first_x,first_y," ++
        "clear_a,clear_b,pass\n";
    try out.writeStreamingAll(io, heading);
    var failed = false;
    for (std.enums.values(Kind)) |kind| {
        for (scales, 0..) |scale, round| {
            for (33..35) |tick| {
                const a = try Image.read(io, args[2], kind, round, tick);
                defer gpa.free(a.data);
                const b = try Image.read(io, args[3], kind, round, tick);
                defer gpa.free(b.data);
                const x = std.mem.bytesAsSlice(Pixel, a.data);
                const y = std.mem.bytesAsSlice(Pixel, b.data);
                var count: usize = 0;
                for (judge(x, y, kind, scale), std.enums.values(Mask)) |s, group| {
                    if (s.total == 0) continue;
                    count += s.total;
                    const ok = a.clear == b.clear and s.allow(group, rule);
                    if (!ok) failed = true;
                    const first = s.first orelse 0;
                    const id = .{ @tagName(kind), round, tick, @tagName(group) };
                    const channels = .{ s.max[0], s.max[1], s.max[2], s.max[3] };
                    const pos = .{ first % w, first / w };
                    const flags = .{ a.clear, b.clear, ok };
                    const format = "{s},{d},{d},{s},{d},{d},{d},{d},{d},{d},{d},{d},{},{},{}\n";
                    var buf: [256]u8 = undefined;
                    const stats = .{ s.total, s.different } ++ channels ++ pos ++ flags;
                    const line = try std.fmt.bufPrint(&buf, format, id ++ stats);
                    try out.writeStreamingAll(io, line);
                }
                if (count != pixels) return error.WrongSize;
            }
        }
    }
    if (failed) return error.DifferentOutput;
}

test "an omitted glyph and a wrong primary pixel fail the desktop policy" {
    var s = Score{ .total = 999 };
    s.add(733, .{ 4, 1, 2, 3 }, .{ 4, 1, 2, 4 });
    try std.testing.expect(!s.allow(.solid, .desktop));
    try std.testing.expect(!s.allow(.text, .exact));
    try std.testing.expect(s.allow(.text, .desktop));
    try std.testing.expect(s.allow(.effects, .desktop));
    try std.testing.expectEqual(733, s.first.?);
    s.add(734, .{ 255, 254, 255, 255 }, .{ 0, 0, 0, 255 });
    try std.testing.expect(!s.allow(.text, .desktop));
    try std.testing.expect(!s.allow(.effects, .desktop));
}

test "each panel and each frame has its own budget" {
    var s = Score{ .total = 100, .different = 1, .max = .{ 0, 1, 0, 0 } };
    try std.testing.expect(s.allow(.text, .desktop));
    s.different = 2;
    try std.testing.expect(!s.allow(.text, .desktop));
    try std.testing.expect(s.allow(.effects, .desktop));
    s.different = 3;
    try std.testing.expect(!s.allow(.effects, .desktop));
    try std.testing.expectEqual(Mask.text, masks(.scroll, 341, 11));
    try std.testing.expectEqual(Mask.outline, masks(.glass, 248, 32));
    try std.testing.expectEqual(Mask.effects, masks(.glass, 248, 171));
    try std.testing.expectEqual(Mask.other, masks(.mixed, 248, 171));
}

test "a partial, unrelated or unfinished frame cannot pass" {
    const a = "rate,160\nstart,windows,board_full,960,540,5000,2,1,4,0\n";
    const b = "frame,drag,1,33,12,23,45,68,5,518400,1,23,4,0,0,1,0,ff\n";
    const c = "frame,drag,1,33,12,23,45,68,5,518399,1,23,4,0,0,1,0,ff\n";
    const d = "done\n";
    const hash, const clear = try Image.row(a ++ b ++ d, .drag, 1, 33);
    try std.testing.expectEqual(255, hash);
    try std.testing.expect(clear);
    try std.testing.expectError(error.InvalidFrame, Image.row(a ++ b ++ b ++ d, .drag, 1, 33));
    try std.testing.expectError(error.MissingFrame, Image.row(a ++ b ++ d, .drag, 1, 34));
    try std.testing.expectError(error.Partial, Image.row(a ++ c ++ d, .drag, 1, 33));
    try std.testing.expectError(error.Incomplete, Image.row(a ++ b, .drag, 1, 33));
}
