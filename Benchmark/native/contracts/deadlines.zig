// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Str = []const u8;
const names = [_]Str{
    "sparse", "fragments", "scroll", "drag", "glass", "stream", "layers", "mixed", "redraw",
};
const labels = [_]Str{
    "scheduled", "latency",  "encode",  "calls", "gpu",     "late",   "outside",
    "upload",    "commands", "acquire", "draw",  "prepare", "layers", "submit",
    "present",   "after",    "other",
};
const base = 7;
const stages = 9;
const Values = [labels.len]u64;
const Rank = [3]u64;

fn eq(x: Str, y: Str) bool {
    return std.mem.eql(u8, x, y);
}

fn unsigned(s: Str) !u64 {
    if (s.len == 0) return error.Empty;
    for (s) |c| if (!std.ascii.isDigit(c)) return error.InvalidNumber;
    return std.fmt.parseInt(u64, s, 10);
}

const Csv = struct {
    lines: std.mem.TokenIterator(u8, .scalar),

    fn from(bytes: Str) Csv {
        return .{ .lines = std.mem.tokenizeScalar(u8, bytes, '\n') };
    }

    fn next(c: *Csv, comptime n: usize, tag: Str) ![n]Str {
        const row = c.lines.next() orelse return error.Truncated;
        var cells = std.mem.splitScalar(u8, std.mem.trimEnd(u8, row, "\r"), ',');
        var fields: [n]Str = undefined;
        for (&fields) |*field| field.* = cells.next() orelse return error.ShortRow;
        if (!eq(fields[0], tag) or cells.next() != null) return error.WrongRow;
        return fields;
    }
};

const Clock = struct {
    epoch: ?u64 = null,
    previous: u64 = 0,

    fn reset(self: *Clock) void {
        self.epoch = null;
    }

    fn check(c: *Clock, hz: u64, index: u64, now: u64, latency: u64, late: u64) !void {
        if (now < c.previous or now < late) return error.Order;
        c.previous = try std.math.add(u64, now, latency);
        const offset = 1_000_000_000 * index / hz;
        if (c.epoch) |epoch| {
            if (now -| (epoch + offset) != late) return error.ShiftedInput;
        } else if (late != 0) {
            if (now - late < offset) return error.Order;
            c.epoch = now - late - offset;
        }
    }
};

const Counts = struct {
    early: usize = 0,
    execution: usize = 0,
    due: usize = 0,
    chain: usize = 0,
    longest: usize = 0,
    episodes: usize = 0,
    missing: usize = 0,
    retries: u64 = 0,
    worst: u64 = 0,
    dominant: [labels.len]usize = @splat(0),

    fn push(s: *Counts, values: Values, budget: u64, tries: u64, trace: bool) void {
        s.missing += @intFromBool(values[4] == 0);
        s.retries += tries;
        s.worst = @max(s.worst, values[0]);
        s.execution += @intFromBool(values[1] > budget);
        if (values[0] <= budget) {
            s.chain = 0;
            return;
        }
        s.due += 1;
        if (s.chain == 0) s.episodes += 1;
        s.chain += 1;
        s.longest = @max(s.longest, s.chain);
        var leader: usize = 5;
        if (values[1] > budget) {
            const last: usize = if (trace) labels.len else base;
            leader = 2;
            for (3..last) |i| {
                if ((trace and i == 3) or i == 4 or i == 5) continue;
                if (values[i] > values[leader]) leader = i;
            }
        }
        s.dominant[leader] += 1;
    }
};

const Summary = struct {
    n: usize,
    ranks: [labels.len]Rank,
    counts: Counts,

    fn collect(points: []const Values, scratch: []u64, counts: Counts, trace: bool) Summary {
        var result = Summary{
            .n = points.len,
            .ranks = @splat(@splat(0)),
            .counts = counts,
        };
        const last: usize = if (trace) labels.len else base;
        for (0..last) |i| {
            for (points, scratch) |item, *p| p.* = item[i];
            std.mem.sortUnstable(u64, scratch, {}, std.sort.asc(u64));
            for ([_]usize{ 50, 95, 99 }, &result.ranks[i]) |q, *v| {
                v.* = scratch[(points.len * q + 99) / 100 - 1];
            }
        }
        return result;
    }
};

const Run = struct {
    os: Str,
    hz: u64,
    width: u64,
    cases: [names.len]?Summary = @splat(null),
    trace: bool,

    fn read(host: Str, side: ?Str, alloc: Allocator) !Run {
        var csv = Csv.from(host);
        const hz = try unsigned((try csv.next(2, "rate"))[1]);
        const head = try csv.next(10, "start");
        const stress = hz == 240;
        if (hz != 60 and hz != 160 and !stress) return error.Rate;
        const width = try unsigned(head[3]);
        if (width != 1920 and width != 3840) return error.Width;
        if (try unsigned(head[4]) != width * 9 / 16) return error.Height;
        const seconds: u64 = if (stress) 5 else 60;
        const warm: u64 = if (stress) 2 else 10;
        if (!eq(head[2], "timed") or !eq(head[8], "5") or !eq(head[9], "0")) {
            return error.Mode;
        }
        if (try unsigned(head[6]) != seconds or try unsigned(head[7]) != warm) {
            return error.Duration;
        }
        const trace = side != null;
        var stream: ?Csv = null;
        if (side) |bytes| {
            stream = Csv.from(bytes);
            const cols = try stream.?.next(23, "scene");
            for (cols[7..16], labels[base..][0..stages]) |col, expected| {
                if (!std.mem.endsWith(u8, col, "_ns") or
                    !eq(col[0 .. col.len - 3], expected)) return error.InvalidStage;
            }
        }
        const count: usize = @intCast(seconds * hz);
        const capacity = count * 5;
        const scratch = try alloc.alloc(u64, capacity);
        defer alloc.free(scratch);
        var data: [names.len]?[]Values = @splat(null);
        defer for (data) |set| if (set) |items| alloc.free(items);
        var stats: [names.len]Counts = @splat(.{});
        var time: Clock = .{};
        const budget = if (stress) 4_120_000 else @as(u64, 1_000_000_000) / hz;
        var selected: ?usize = null;
        for (0..5) |round| {
            if (!stress) {
                const fixed = try csv.next(18, "frame");
                if (!eq(fixed[1], "fixed") or try unsigned(fixed[2]) != round) {
                    return error.Scene;
                }
                if (stream) |*extra| _ = try extra.next(23, "fixed");
                const idle = try csv.next(6, "idle");
                if (!eq(idle[3], "0") or !eq(idle[4], "0")) return error.NotIdle;
                _ = try csv.next(14, "memory");
            }
            const runs: usize = if (stress) 1 else names.len;
            for (0..runs) |index| {
                const first = try csv.next(18, "frame");
                const slot = if (stress) try scenario(first[1]) else index;
                if (stress) {
                    if (selected == null) selected = slot;
                    if (selected.? != slot) return error.Scene;
                }
                const name = names[slot];
                try identity(first[1..4], name, round, 0);
                if (stream) |*extra| {
                    const start = try extra.next(23, name);
                    try identity(start[0..3], name, round, 0);
                }
                const span = try csv.next(6, "span");
                if (!eq(span[1], name) or try unsigned(span[2]) != round or
                    try unsigned(span[3]) != count or try unsigned(span[5]) != (seconds + warm) *
                    hz + 1) return error.Span;
                const duration = try unsigned(span[4]);
                const goal = (count - 1) * 1_000_000_000 / hz;
                if (duration < goal) stats[slot].early += 1;
                const memory = try csv.next(14, "memory");
                if (!eq(memory[1], name) or !eq(memory[13], "0")) return error.Readback;
                if (data[slot] == null) data[slot] = try alloc.alloc(Values, capacity);
                const set = data[slot].?[round * count ..][0..count];
                const tracker = &stats[slot];
                tracker.chain = 0;
                time.reset();
                for (set, 0..) |*values, i| {
                    const row = try csv.next(18, "frame");
                    const tick = i + warm * hz + 1;
                    try identity(row[1..4], name, round, tick);
                    values.* = try parse(row, &stream);
                    try time.check(hz, i, try unsigned(row[4]), values[1], values[5]);
                    tracker.push(values.*, budget, try unsigned(row[13]), trace);
                }
                if (time.epoch) |epoch| {
                    if (time.previous - epoch > duration) return error.ShortSpan;
                }
            }
        }
        const end = try csv.next(14, "memory");
        if (!eq(end[1], "end")) return error.NoEnd;
        _ = try csv.next(1, "done");
        if (csv.lines.next() != null) return error.TrailingRows;
        if (stream) |*extra| {
            const closed = try extra.next(7, "closed");
            if (extra.lines.next() != null or !eq(closed[5], "0")) return error.Allocation;
        }
        var run: Run = .{ .hz = hz, .os = head[1], .width = width, .trace = trace };
        for (data, 0..) |set, i| {
            if (set) |items| run.cases[i] = Summary.collect(items, scratch, stats[i], trace);
        }
        return run;
    }
};

fn scenario(s: Str) !usize {
    for (names, 0..) |name, i| {
        if (eq(name, s) and (eq(s, "scroll") or eq(s, "drag"))) return i;
    }
    return error.Scene;
}

fn identity(keys: *const [3]Str, name: Str, round: usize, tick: usize) !void {
    if (!eq(keys[0], name) or try unsigned(keys[1]) != round or try unsigned(keys[2]) != tick) {
        return error.Misaligned;
    }
}

fn parse(row: [18]Str, stream: *?Csv) !Values {
    var v: Values = @splat(0);
    v[1] = try unsigned(row[7]);
    v[2] = try unsigned(row[5]);
    v[3] = try unsigned(row[6]);
    if (v[1] == 0 or v[2] > v[1] or v[3] > v[1] - v[2]) return error.Time;
    v[4] = try unsigned(row[8]);
    v[5] = try unsigned(row[16]);
    v[0] = try std.math.add(u64, v[1], v[5]);
    v[6] = v[1] - v[2] - v[3];
    if (!eq(row[17], "0") or try unsigned(row[9]) == 0) return error.Empty;
    if (stream.*) |*extra| {
        const fields = try extra.next(23, row[1]);
        for (fields[0..3], row[1..4]) |a, b| if (!eq(a, b)) return error.Misaligned;
        var elapsed: u64 = 0;
        for (fields[7..16], v[base..][0..stages]) |column, *p| {
            p.* = try unsigned(column);
            elapsed = try std.math.add(u64, elapsed, p.*);
        }
        if (elapsed == 0) return error.Unmeasured;
        if (elapsed > v[3]) return error.Excess;
        v[v.len - 1] = v[3] - elapsed;
    }
    return v;
}

fn write(io: Io, comptime fmt: Str, args: anytype) !void {
    var buffer: [1024]u8 = undefined;
    const line = try std.fmt.bufPrint(&buffer, fmt ++ "\n", args);
    try Io.File.stdout().writeStreamingAll(io, line);
}

fn increased(before: Rank, after: Rank) bool {
    for (before, after) |a, b| if (b > a) return true;
    return false;
}

fn compare(io: Io, a: Run, b: Run) !void {
    if (a.width != b.width or a.hz != b.hz or !eq(a.os, b.os) or a.trace != b.trace) {
        return error.DifferentInputs;
    }
    const cols = "scene,metric,n,base_p50,base_p95,base_p99,p50,p95,p99," ++
        "base_dominant,dominant,status";
    try write(io, cols, .{});
    var failures: usize = 0;
    for (a.cases, b.cases, names) |old, next, name| {
        if (old == null and next == null) continue;
        const x = old orelse return error.Scene;
        const y = next orelse return error.Scene;
        const last: usize = if (a.trace) labels.len else base;
        for (0..last) |i| {
            const before = x.ranks[i];
            const after = y.ranks[i];
            const missing = i == 4 and (x.counts.missing > 0 or y.counts.missing > 0);
            const worse = increased(before, after);
            const status = if (missing) "missing" else if (worse) "slower" else "within";
            failures += @intFromBool(missing or worse);
            const first = .{ name, labels[i], x.n, before[0], before[1], before[2] };
            const second = .{ after[0], after[1], after[2] };
            const tail = .{ x.counts.dominant[i], y.counts.dominant[i], status };
            try write(io, "{s},{s},{d},{d},{d},{d},{d},{d},{d},{d},{d},{s}", first ++
                second ++ tail);
        }
        const totals = .{
            "execution", "due", "longest", "episodes", "retries", "missing", "early",
        };
        inline for (totals) |field| {
            const left = @field(x.counts, field);
            const right = @field(y.counts, field);
            const early = eq(field, "early") and (left != 0 or right != 0);
            const status = if (early) "short" else if (right > left) "higher" else "within";
            failures += @intFromBool(early or right > left);
            try write(io, "{s},{s},{d},{d},,,{d},,,,,{s}", .{
                name, field, x.n, left, right, status,
            });
        }
    }
    if (failures != 0) return error.Unmet;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3 and args.len != 5) return error.ExpectedPair;
    const dir = Io.Dir.cwd();
    const alloc = std.heap.c_allocator;
    const io = init.io;
    var pair: [2]Run = undefined;
    for (&pair, 0..) |*run, i| {
        const data = try dir.readFileAlloc(io, args[1 + i], alloc, .unlimited);
        defer alloc.free(data);
        const side = if (args.len == 5)
            try dir.readFileAlloc(io, args[3 + i], alloc, .unlimited)
        else
            null;
        defer if (side) |extra| alloc.free(extra);
        run.* = try Run.read(data, side, alloc);
        run.os = try init.arena.allocator().dupe(u8, run.os);
    }
    try compare(io, pair[0], pair[1]);
}

test "the scheduled epoch must match the declared rate in every row" {
    var t: Clock = .{};
    try t.check(240, 0, 101, 2, 1);
    try t.check(240, 1, 4166767, 2, 1);
    try std.testing.expectError(error.ShiftedInput, t.check(240, 2, 8333435, 2, 1));
    t.reset();
    try t.check(240, 0, 9000001, 2, 3);
    try std.testing.expectError(error.Order, t.check(240, 1, 9000002, 2, 3));
}

test "the gate counts one contiguous run and a separate run after recovery" {
    var s: Counts = .{};
    var values: Values = @splat(0);
    values[4] = 17;
    values[0] = 16;
    values[1] = 16;
    values[3] = 15;
    values[14] = 9;
    s.push(values, 15, 0, true);
    values[1] = 1;
    values[5] = 15;
    s.push(values, 15, 0, true);
    values[0] = 15;
    s.push(values, 15, 0, true);
    values[0] = 17;
    s.push(values, 15, 0, true);
    try std.testing.expectEqual(1, s.execution);
    try std.testing.expectEqual(3, s.due);
    try std.testing.expectEqual(2, s.longest);
    try std.testing.expectEqual(2, s.episodes);
    try std.testing.expectEqual(2, s.dominant[5]);
    try std.testing.expectEqual(1, s.dominant[14]);
}

test "one nanosecond of regression cannot be averaged out" {
    try std.testing.expect(increased(.{ 12, 13, 14 }, .{ 2, 3, 15 }));
    try std.testing.expect(!increased(.{ 12, 13, 14 }, .{ 11, 12, 14 }));
}
