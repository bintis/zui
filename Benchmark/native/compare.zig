// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Str = []const u8;
const cases = [_]Str{
    "fixed", "sparse", "fragments", "scroll", "drag",
    "glass", "stream", "layers",    "mixed",  "redraw",
};
const columns = [_]Str{ "encode", "submit", "latency", "gpu" };
const quantiles = [_]usize{ 50, 95, 99 };
const Memory = [11]u64;
const Times = [4]u64;

fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}

fn number(s: Str) !u64 {
    if (s.len == 0 or s.len > 20) return error.InvalidNumber;
    for (s) |c| if (c < '0' or c > '9') return error.InvalidNumber;
    return std.fmt.parseInt(u64, s, 10);
}

const Rows = struct {
    lines: std.mem.TokenIterator(u8, .scalar),

    fn init(data: Str) Rows {
        return .{ .lines = std.mem.tokenizeScalar(u8, data, '\n') };
    }

    fn expect(r: *Rows, comptime fields: usize, kind: Str) ![fields]Str {
        const line = r.lines.next() orelse return error.Truncated;
        var tokens = std.mem.splitScalar(u8, std.mem.trimEnd(u8, line, "\r"), ',');
        var parts: [fields]Str = undefined;
        for (&parts) |*p| p.* = tokens.next() orelse return error.TruncatedRow;
        if (!eq(parts[0], kind) or tokens.next() != null) return error.InvalidRow;
        return parts;
    }

    fn memory(r: *Rows, name: Str, round: usize) !Memory {
        const row = try r.expect(14, "memory");
        if (!eq(row[1], name) or try number(row[2]) != round) return error.MisalignedMemory;
        var values: Memory = undefined;
        for (&values, row[3..]) |*v, str| v.* = try number(str);
        if (values[0] == 0 or values[1] == 0 or values[10] != 0) return error.BadMemorySample;
        return values;
    }

    fn frame(r: *Rows, name: Str, round: usize, tick: usize) !Frame {
        const row = try r.expect(18, "frame");
        if (!eq(row[1], name) or try number(row[2]) != round or try number(row[3]) != tick) {
            return error.MisalignedFrame;
        }
        var times: Times = undefined;
        for (row[5..9], &times) |v, *timing| timing.* = try number(v);
        if (times[2] == 0 or times[0] > times[2] or times[1] > times[2] - times[0]) {
            return error.BadTiming;
        }
        const more = try number(row[14]);
        const clear = try number(row[15]);
        if (more > 1 or clear > 1) return error.BadFlags;
        const pixels = try number(row[9]);
        if (pixels == 0) return error.EmptyDraw;
        return .{
            .start = try number(row[4]),
            .times = times,
            .retries = try number(row[13]),
            .late = try number(row[16]),
            .flags = clear * 2 + more,
            .checksum = try std.fmt.parseInt(u64, row[17], 16),
            .pixels = pixels,
            .rects = try number(row[10]),
            .instances = try number(row[11]),
            .draws = try number(row[12]),
        };
    }

    fn done(r: *Rows) !void {
        _ = try r.expect(1, "done");
        if (r.lines.next() != null) return error.TrailingRows;
    }
};

const Frame = struct {
    start: u64,
    times: Times,
    retries: u64,
    late: u64,
    flags: u64,
    checksum: u64,
    pixels: u64,
    rects: u64,
    instances: u64,
    draws: u64,
};

const Header = struct {
    os: Str,
    mode: Str,
    hz: u64,
    width: u64,
    height: u64,
    open_ns: u64,
    seconds: u64,
    warm: u64,
    rounds: usize,
    shown: u64,
    precise_wake: bool = false,

    fn read(rows: *Rows) !Header {
        const first = rows.lines.peek() orelse return error.Truncated;
        const precise = std.mem.startsWith(u8, first, "rate_waitable,");
        const rate = try rows.expect(2, if (precise) "rate_waitable" else "rate");
        const line = try rows.expect(10, "start");
        const h: Header = .{
            .os = line[1],
            .mode = line[2],
            .hz = try number(rate[1]),
            .precise_wake = precise,
            .width = try number(line[3]),
            .height = try number(line[4]),
            .open_ns = try number(line[5]),
            .seconds = try number(line[6]),
            .warm = try number(line[7]),
            .rounds = @intCast(try number(line[8])),
            .shown = try number(line[9]),
        };
        if (precise and !eq(h.os, "windows")) return error.InvalidHeader;
        if (h.hz == 0 or h.hz > 1000 or h.rounds == 0 or h.rounds > 100) {
            return error.InvalidHeader;
        }
        if (h.width < 640 or h.height < 480 or h.seconds > 7200 or h.warm > 7200) {
            return error.InvalidHeader;
        }
        if (h.open_ns == 0 or h.shown > 1 or h.os.len == 0) return error.InvalidHeader;
        return h;
    }

    fn matches(a: Header, b: Header) bool {
        return a.precise_wake == b.precise_wake and eq(a.os, b.os) and
            a.width == b.width and a.height == b.height and
            a.shown == b.shown and a.hz == b.hz and a.rounds == b.rounds and
            a.seconds == b.seconds and a.warm == b.warm;
    }

    fn requireTimed(h: Header) !void {
        if (!eq(h.mode, "timed")) return error.TimedOnly;
        if (h.rounds < 5 or h.seconds < 60 or h.warm < 10) return error.ShortRun;
    }
};

test "Timing comparisons require the same host wake mechanism" {
    const capture = "start,windows,timed,1920,1080,128,60,10,5,0\n";
    var legacy = Rows.init("rate,500\n" ++ capture);
    var high = Rows.init("rate_waitable,500\n" ++ capture);
    const older = try Header.read(&legacy);
    const recent = try Header.read(&high);
    try t.expect(!older.matches(recent));
    try t.expect(recent.matches(recent));
    const wrong = "rate_waitable,500\nstart,linux,timed,1920,1080,128,60,10,5,0\n";
    var rows = Rows.init(wrong);
    try t.expectError(error.InvalidHeader, Header.read(&rows));
}

const Summary = struct {
    results: [4][3]u64,
    frames: usize,
    retries: u64 = 0,
    missed: u64 = 0,
    missed_paced: u64 = 0,
    gpu_missing: u64 = 0,
    peak_bytes: u64 = 0,
    pixels: u64 = 0,
    instances: u64 = 0,
    draws: u64 = 0,
    memory: Memory = @splat(0),
    semantics: u64 = 0,
    work_ns: u64 = 0,
    steady_bytes: u64 = 0,
    longest_miss: u64 = 0,
    span_ns: u64 = 0,

    fn compare(a: Summary, b: Summary) !bool {
        if (a.frames != b.frames or a.semantics != b.semantics) return error.BehaviorChanged;
        if (a.gpu_missing > 0 or b.gpu_missing > 0) return error.GpuTimingIncomplete;
        if (b.retries > a.retries or b.missed > a.missed) return false;
        if (b.missed_paced > a.missed_paced or b.peak_bytes > a.peak_bytes) return false;
        if (b.work_ns > a.work_ns or b.span_ns > a.span_ns) return false;
        if (b.longest_miss > a.longest_miss or b.steady_bytes > a.steady_bytes) return false;
        for (a.results, b.results) |old, new| {
            for (old, new) |limit, actual| if (actual > limit) return false;
        }
        return true;
    }

    fn emit(s: Summary, io: Io, name: Str, status: Str) !void {
        var buf: [1024]u8 = undefined;
        const fmt = "{s},{s},{d}" ++ ",{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}" ++
            ",{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}" ++ ",{d},{d},{d}\n";
        const a = s.results;
        const row = try std.fmt.bufPrint(&buf, fmt, .{
            name,           status,       s.frames,
            a[0][0],        a[0][1],      a[0][2],
            a[1][0],        a[1][1],      a[1][2],
            a[2][0],        a[2][1],      a[2][2],
            a[3][0],        a[3][1],      a[3][2],
            s.retries,      s.missed,     s.missed_paced,
            s.gpu_missing,  s.peak_bytes, s.pixels,
            s.instances,    s.draws,      s.memory[0],
            s.memory[2],    s.work_ns,    s.steady_bytes,
            s.longest_miss, s.span_ns,
        });
        try Io.File.stdout().writeStreamingAll(io, row);
    }
};

fn footprint(m: Memory) !u64 {
    var bytes: u64 = 0;
    for (m, 0..) |v, i| {
        if (i == 1 or i == 6) continue;
        bytes = try std.math.add(u64, bytes, v);
    }
    return bytes;
}

fn percentile(values: []const u64, percent: usize) u64 {
    return values[(values.len * percent + 99) / 100 - 1];
}

const Samples = struct {
    frames: std.ArrayList(Frame) = .empty,
    peak: u64 = 0,
    memory: Memory = @splat(0),
    steady: u64 = 0,
    elapsed: u64 = 0,

    fn push(self: *Samples, gpa: Allocator, frame: Frame) !void {
        if (frame.checksum != 0) return error.TimingWithReadback;
        if (self.frames.last()) |last| {
            if (frame.start <= last.start) return error.NonMonotonicClock;
        }
        try self.frames.append(gpa, frame);
    }

    fn observe(self: *Samples, mem: Memory) !void {
        const total = try footprint(mem);
        self.steady = total;
        if (total > self.peak) {
            self.peak = total;
            self.memory = mem;
        }
    }

    fn summarize(self: *Samples, gpa: Allocator, hz: u64) !Summary {
        const frames = self.frames.items;
        if (frames.len == 0) return error.EmptyScenario;
        const scratch = try gpa.alloc(u64, frames.len);
        defer gpa.free(scratch);
        var result = Summary{
            .frames = frames.len,
            .results = @splat(@splat(0)),
            .peak_bytes = self.peak,
            .steady_bytes = self.steady,
            .span_ns = self.elapsed,
            .memory = self.memory,
        };
        var flags = std.hash.Wyhash.init(0);
        var chain: u64 = 0;
        var previous: u64 = 0;
        for (frames) |frame| {
            result.retries += frame.retries;
            result.gpu_missing += @intFromBool(frame.times[3] == 0);
            result.work_ns = try std.math.add(u64, result.work_ns, frame.times[2]);
            result.pixels += frame.pixels;
            result.instances += frame.instances;
            result.draws += frame.draws;
            flags.update(std.mem.asBytes(&frame.flags));
            const budget = std.time.ns_per_s / hz;
            result.missed += @intFromBool(frame.times[2] > budget);
            const missed = frame.times[2] +| frame.late > budget;
            if (frame.start -| previous > std.time.ns_per_s) chain = 0;
            previous = frame.start;
            result.missed_paced += @intFromBool(missed);
            chain = if (missed) chain + 1 else 0;
            result.longest_miss = @max(result.longest_miss, chain);
        }
        result.semantics = flags.final();
        for (0..columns.len) |index| {
            var n: usize = 0;
            for (frames) |frame| {
                if (index == 3 and frame.times[index] == 0) continue;
                scratch[n] = frame.times[index];
                n += 1;
            }
            if (n == 0) continue;
            const set = scratch[0..n];
            std.mem.sortUnstable(u64, set, {}, std.sort.asc(u64));
            for (quantiles, 0..) |q, j| result.results[index][j] = percentile(set, q);
        }
        return result;
    }
};

const Run = struct {
    header: Header,
    scenes: [cases.len]Summary,

    fn parse(gpa: Allocator, data: Str) !Run {
        return decode(gpa, data, null);
    }

    fn decode(gpa: Allocator, data: Str, io: ?Io) !Run {
        return scan(gpa, data, io, null);
    }

    fn scan(gpa: Allocator, data: Str, io: ?Io, quick: ?u32) !Run {
        var rows = Rows.init(data);
        const h = try Header.read(&rows);
        if (quick) |size| {
            if (!eq(h.mode, "quick")) return error.QuickOnly;
            if (size < 512 or size > 1_000_000 or h.rounds < 5) return error.ShortRun;
        } else try h.requireTimed();
        var samples: [cases.len]Samples = @splat(.{});
        defer for (&samples) |*group| group.frames.deinit(gpa);
        const warm = if (quick == null) h.warm * h.hz else 0;
        const count = if (quick) |n| n else h.seconds * h.hz;
        for (0..h.rounds) |round| {
            for (cases, &samples, 0..) |name, *group, i| {
                const first_index = group.frames.items.len;
                var duration: u64 = 0;
                const start = try rows.frame(name, round, 0);
                if (start.checksum != 0 or start.instances == 0) return error.MissingContent;
                if (i == 0) {
                    const idle = try rows.expect(6, "idle");
                    if (try number(idle[1]) != round or try number(idle[2]) < 10) {
                        return error.MissingIdle;
                    }
                    if (try number(idle[3]) != 0 or try number(idle[4]) != 0) {
                        return error.IdleWork;
                    }
                    try group.push(gpa, start);
                } else {
                    const span = try rows.expect(6, "span");
                    if (!eq(span[1], name) or try number(span[2]) != round) {
                        return error.MissingScenario;
                    }
                    if (try number(span[3]) != count or try number(span[5]) != warm + count + 1) {
                        return error.WorkloadChanged;
                    }
                    const expected = h.seconds * std.time.ns_per_s;
                    const period = std.time.ns_per_s / h.hz;
                    duration = try number(span[4]);
                    if (duration == 0) return error.ShortSpan;
                    if (quick == null and duration +| 2 * period < expected) {
                        return error.ShortSpan;
                    }
                    group.elapsed = try std.math.add(u64, group.elapsed, duration);
                }
                const memory = try rows.memory(name, round);
                try group.observe(memory);
                const num = if (i == 0) 0 else count;
                for (0..num) |j| {
                    const frame = try rows.frame(name, round, warm + j + 1);
                    if (frame.instances == 0 or frame.draws == 0) return error.MissingContent;
                    try group.push(gpa, frame);
                }
                if (num > 0) {
                    const segment = group.frames.items[first_index..];
                    const last = segment[segment.len - 1];
                    const work = (last.start - segment[0].start) +| last.times[2];
                    if (duration < work) return error.ShortSpan;
                }
                if (io) |out| {
                    var slice = Samples{ .elapsed = duration };
                    slice.frames.items = group.frames.items[first_index..];
                    try slice.observe(memory);
                    const result = try slice.summarize(gpa, h.hz);
                    var buffer: [32]u8 = undefined;
                    const id = try std.fmt.bufPrint(&buffer, "round-{d}", .{round});
                    try result.emit(out, name, id);
                }
            }
        }
        _ = try rows.memory("end", 0);
        try rows.done();
        var result = Run{ .header = h, .scenes = undefined };
        for (&samples, &result.scenes) |*set, *summary| {
            summary.* = try set.summarize(gpa, h.hz);
        }
        return result;
    }
};

const Soak = struct {
    header: Header,
    summary: Summary,
    first: u64,
    last: u64,
    samples: usize,

    fn read(gpa: Allocator, data: Str) !Soak {
        var rows = Rows.init(data);
        const h = try Header.read(&rows);
        if (!eq(h.mode, "soak") or h.rounds != 1) return error.SoakOnly;
        if (h.seconds < 1800 or h.warm < 10) return error.ShortRun;
        const warm = h.warm * h.hz;
        const end = warm + h.seconds * h.hz;
        const start = try rows.frame("scroll", 0, 0);
        if (start.instances == 0 or start.checksum != 0) return error.MissingContent;
        var samples: Samples = .{};
        defer samples.frames.deinit(gpa);
        var first: u64 = 0;
        var last: u64 = 0;
        var seen: usize = 0;
        var tick = (warm / 600 + 1) * 600;
        while (tick <= end) : (tick += 600) {
            const mem = try rows.memory("soak", @intCast(tick));
            try samples.observe(mem);
            const bytes = try footprint(mem);
            if (seen == 0) first = bytes;
            last = bytes;
            seen += 1;
        }
        if (seen < 2) return error.MissingMemory;
        const span = try rows.expect(6, "span");
        if (!eq(span[1], "scroll") or try number(span[2]) != 0) return error.MissingScenario;
        const count = end / 60 - warm / 60;
        if (try number(span[3]) != count or try number(span[5]) != end + 1) {
            return error.WorkloadChanged;
        }
        samples.elapsed = try number(span[4]);
        const period = std.time.ns_per_s / h.hz;
        const expected = h.seconds * std.time.ns_per_s;
        if (samples.elapsed +| 2 * period < expected) return error.ShortSpan;
        try samples.observe(try rows.memory("scroll", 0));
        tick = (warm / 60 + 1) * 60;
        while (tick <= end) : (tick += 60) {
            const frame = try rows.frame("scroll", 0, @intCast(tick));
            if (frame.instances == 0 or frame.draws == 0) return error.MissingContent;
            try samples.push(gpa, frame);
        }
        try samples.observe(try rows.memory("end", 0));
        try rows.done();
        return .{
            .header = h,
            .summary = try samples.summarize(gpa, h.hz),
            .first = first,
            .last = last,
            .samples = seen,
        };
    }

    fn check(a: Soak, b: Soak, io: Io) !void {
        if (!a.header.matches(b.header)) return error.ProfileMismatch;
        try Io.File.stdout().writeStreamingAll(io, headings);
        try a.summary.emit(io, "scroll", "baseline");
        try b.summary.emit(io, "scroll", "candidate");
        if (a.samples != b.samples or b.last > a.last or b.last > b.first) {
            return error.GrowingMemory;
        }
        if (!try a.summary.compare(b.summary)) return error.SoakRegression;
        if (b.header.open_ns > a.header.open_ns) return error.SlowerOpen;
    }
};

fn readback(rows: *Rows, name: Str, round: usize) !void {
    const row = try rows.expect(14, "memory");
    if (!eq(row[1], name) or try number(row[2]) != round) return error.MisalignedMemory;
    if (try number(row[13]) == 0) return error.ReadbackMissing;
}

fn visible(frame: Frame, h: Header) !void {
    if (frame.checksum == 0 or frame.start == 0) return error.ReadbackMissing;
    const plate = eq(h.mode, "board_full") or eq(h.mode, "migration_full");
    const full = plate or eq(h.mode, "reference");
    if (full and frame.pixels != h.width * h.height) return error.IncompleteReference;
}

fn matchBoards(a: Str, b: Str, length: u32, io: Io) !void {
    return matchScales(a, b, length, io, .boards);
}

const Matrix = enum { boards, migration, reuse };

fn matchScales(a: Str, b: Str, length: u32, io: Io, matrix: Matrix) !void {
    const trial = matrix == .migration;
    if (length == 0 or length > 1_000_000) return error.ShortRun;
    const scales = [_]Str{ "1", "1.25", "1.5", "2" };
    const names: []const Str = switch (matrix) {
        .migration => &.{"mixed"},
        .reuse => &.{ "scroll", "glass" },
        .boards => &.{
            "sparse", "fragments", "scroll", "drag", "stream", "glass", "layers",
        },
    };
    var old = Rows.init(a);
    var new = Rows.init(b);
    const h = try Header.read(&old);
    const k = try Header.read(&new);
    if (!h.matches(k) or h.rounds != scales.len) return error.ProfileMismatch;
    for ([_]Header{ h, k }) |header| {
        if (trial) {
            if (!eq(header.mode, "migration") and !eq(header.mode, "migration_full")) {
                return error.InvalidMode;
            }
        } else if (matrix == .reuse) {
            if (!eq(header.mode, "reuse") and !eq(header.mode, "reuse_full")) {
                return error.InvalidMode;
            }
        } else if (!eq(header.mode, "board") and !eq(header.mode, "board_full")) {
            return error.InvalidMode;
        }
    }
    if (trial) {
        if (length < 125) return error.ShortRun;
        for ([_]*Rows{ &old, &new }) |records| {
            var look = records.*;
            const row = look.lines.next() orelse return error.Truncated;
            if (eq(std.mem.trimEnd(u8, row, "\r"), "unverified,hit")) {
                try Io.File.stderr().writeStreamingAll(io, "unverified,hit\n");
                records.* = look;
            }
        }
    }
    const stderr = Io.File.stderr();
    var changed: u64 = 0;
    var buf: [250]u8 = undefined;
    for (scales, 0..) |scale, round| {
        for ([_]*Rows{ &old, &new }) |records| {
            const row = try records.expect(3, "scale");
            if (try number(row[1]) != round or !eq(scale, row[2])) return error.WrongScale;
        }
        for (names) |name| {
            var failed: u32 = 0;
            for (0..length + 1) |tick| {
                const x = try old.frame(name, round, tick);
                const y = try new.frame(name, round, tick);
                try visible(x, h);
                try visible(y, k);
                if (x.flags != y.flags or x.checksum != y.checksum) {
                    if (failed < 4) {
                        const line = try std.fmt.bufPrint(&buf, "diff,{s},{s},{d},{x},{x}\n", .{
                            name, scale, tick, x.checksum, y.checksum,
                        });
                        try stderr.writeStreamingAll(io, line);
                    }
                    failed += 1;
                }
            }
            try readback(&old, name, round);
            try readback(&new, name, round);
            const result = try std.fmt.bufPrint(&buf, "{s},{s},{d},{d}\n", .{
                name, scale, length + 1, failed,
            });
            try Io.File.stdout().writeStreamingAll(io, result);
            changed += failed;
        }
    }
    for ([_]*Rows{ &old, &new }) |records| {
        try readback(records, "end", 0);
        try records.done();
    }
    if (changed > 0) return error.OutputChanged;
}

fn matchPixels(a: Str, b: Str, length: u32, io: Io) !void {
    if (length == 0 or length > 1_000_000) return error.ShortRun;
    var old = Rows.init(a);
    var new = Rows.init(b);
    const h = try Header.read(&old);
    const k = try Header.read(&new);
    if (!h.matches(k)) return error.ProfileMismatch;
    if (!eq(h.mode, "verify") and !eq(h.mode, "reference")) return error.InvalidMode;
    if (!eq(k.mode, "verify") and !eq(k.mode, "reference")) return error.InvalidMode;
    var changed: u64 = 0;
    for (0..h.rounds) |round| {
        for (cases, 0..) |name, i| {
            const l = try old.frame(name, round, 0);
            const r = try new.frame(name, round, 0);
            try visible(l, h);
            try visible(r, k);
            if (l.flags != r.flags or l.checksum != r.checksum) changed += 1;
            if (i == 0) continue;
            for ([_]*Rows{ &old, &new }) |src| {
                const span = try src.expect(6, "span");
                if (!eq(span[1], name) or try number(span[2]) != round) {
                    return error.MissingScenario;
                }
                if (try number(span[3]) != length) return error.WorkloadChanged;
                if (try number(span[5]) != length + 1) return error.WorkloadChanged;
                try readback(src, name, round);
            }
            var failed: usize = 0;
            for (1..length + 1) |tick| {
                const x = try old.frame(name, round, tick);
                const y = try new.frame(name, round, tick);
                try visible(x, h);
                try visible(y, k);
                if (x.flags != y.flags or x.checksum != y.checksum) failed += 1;
            }
            var buf: [300]u8 = undefined;
            const summary = try std.fmt.bufPrint(&buf, "{s},{d},{d},{d}\n", .{
                name, round, length, failed,
            });
            try Io.File.stdout().writeStreamingAll(io, summary);
            changed += failed;
        }
    }
    for ([_]*Rows{ &old, &new }) |src| {
        try readback(src, "end", 0);
        try src.done();
    }
    if (changed > 0) return error.OutputChanged;
}

const headings = "scene,status,frames,encode_p50_ns,encode_p95_ns,encode_p99_ns," ++
    "submit_p50_ns,submit_p95_ns,submit_p99_ns,latency_p50_ns,latency_p95_ns,latency_p99_ns," ++
    "gpu_p50_ns,gpu_p95_ns,gpu_p99_ns,retries,over_budget,over_deadline,gpu_missing," ++
    "peak_bytes,pixels,instances,draws,swapchain,canvas,work_ns," ++
    "steady_bytes,longest_miss,span_ns\n";

fn report(io: Io, a: *const Run, b: ?*const Run) !void {
    if (b) |run| {
        if (!a.header.matches(run.header)) return error.ProfileMismatch;
    }
    var failed = false;
    const stdout = Io.File.stdout();
    try stdout.writeStreamingAll(io, headings);
    for (cases, a.scenes, 0..) |name, old, i| {
        try old.emit(io, name, "baseline");
        const run = b orelse continue;
        const new = run.scenes[i];
        const ok = old.compare(new) catch |err| {
            try new.emit(io, name, @errorName(err));
            failed = true;
            continue;
        };
        if (!ok) failed = true;
        try new.emit(io, name, if (ok) "within" else "regression");
    }
    if (b) |run| {
        if (run.header.open_ns > a.header.open_ns) return error.SlowerOpen;
    }
    if (failed) return error.Blocked;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.ExpectedModeAndInput;
    const io = init.io;
    const gpa = std.heap.c_allocator;
    const cwd = Io.Dir.cwd();
    if (args.len == 4 and (eq(args[1], "reopen") or eq(args[1], "launch"))) {
        const launch = eq(args[1], "launch");
        var measurements: [2]Restart = undefined;
        for (&measurements, args[2..4]) |*sample, file| {
            sample.* = if (launch)
                try Restart.launches(io, gpa, file)
            else
                try Restart.read(io, gpa, file);
        }
        return measurements[0].check(measurements[1], io);
    }
    const a = try cwd.readFileAlloc(io, args[2], gpa, .unlimited);
    defer gpa.free(a);
    if (eq(args[1], "logic") and args.len == 4) {
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        defer gpa.free(b);
        var x = try Logic.read(gpa, a);
        defer x.free(gpa);
        var y = try Logic.read(gpa, b);
        defer y.free(gpa);
        try x.check(&y, io, gpa);
    } else if (eq(args[1], "usage") and args.len == 5) {
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        defer gpa.free(b);
        try @import("usage.zig").compare(gpa, io, a, b, try number(args[4]));
    } else if (eq(args[1], "report") and args.len == 3) {
        const run = try Run.parse(gpa, a);
        try report(io, &run, null);
    } else if (eq(args[1], "rounds") and args.len == 3) {
        try Io.File.stdout().writeStreamingAll(io, headings);
        _ = try Run.decode(gpa, a, io);
    } else if (eq(args[1], "compare") and args.len == 4) {
        const baseline = try Run.parse(gpa, a);
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        defer gpa.free(b);
        const result = try Run.parse(gpa, b);
        try report(io, &baseline, &result);
    } else if ((eq(args[1], "trace") or eq(args[1], "copy")) and args.len == 5) {
        const length = try std.fmt.parseInt(u32, args[4], 10);
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        defer gpa.free(b);
        const x = try Detail.readSide(io, gpa, args[2], a, length);
        const y = try Detail.readSide(io, gpa, args[3], b, length);
        try x.check(&y, io, eq(args[1], "copy"));
    } else if (eq(args[1], "throughput") and args.len == 5) {
        const length = try std.fmt.parseInt(u32, args[4], 10);
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        const x = try Run.scan(gpa, a, null, length);
        const y = try Run.scan(gpa, b, null, length);
        try report(io, &x, &y);
    } else if (eq(args[1], "timeline") and (args.len == 3 or args.len == 4)) {
        const x = try Timeline.read(gpa, a);
        try Io.File.stdout().writeStreamingAll(io, "set,case,frames,presented,discarded," ++
            "missing,late,overdue,worst,retries,hw_completion,refresh_ns," ++
            "submit_p50,submit_p95,submit_p99,shown_p50,shown_p95,shown_p99\n");
        try x.emit(io, "baseline");
        if (args.len == 4) {
            const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
            defer gpa.free(b);
            const y = try Timeline.read(gpa, b);
            try y.emit(io, "candidate");
            try x.check(y);
        }
    } else if (eq(args[1], "soak") and args.len == 4) {
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        const x = try Soak.read(gpa, a);
        try x.check(try Soak.read(gpa, b), io);
    } else if (args.len == 5 and std.meta.stringToEnum(Matrix, args[1]) != null) {
        const matrix = std.meta.stringToEnum(Matrix, args[1]).?;
        const length = try std.fmt.parseInt(u32, args[4], 10);
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        defer gpa.free(b);
        try matchScales(a, b, length, io, matrix);
    } else if (eq(args[1], "pixels") and args.len == 5) {
        const length = try std.fmt.parseInt(u32, args[4], 10);
        const b = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
        defer gpa.free(b);
        try matchPixels(a, b, length, io);
    } else return error.ExpectedReportCompareOrPixels;
}

test {
    _ = @import("usage.zig");
}

const t = std.testing;

const Restart = struct {
    const rounds = 100;
    const cold = 10;
    const keys = [_]Str{ "open", "first", "ready", "memory", "allocated", "peak", "total" };
    const Entry = [keys.len]u64;
    const Result = [keys.len][4]u64;
    h: Header,
    limits: Result,

    fn scores(h: Header, entries: []const Entry) Restart {
        var scratch: [rounds]u64 = undefined;
        const data = scratch[0..entries.len];
        var limits: Result = undefined;
        for (&limits, 0..) |*set, i| {
            for (data, entries) |*n, row| n.* = row[i];
            std.mem.sortUnstable(u64, data, {}, std.sort.asc(u64));
            for (quantiles, 0..) |q, j| set[j] = percentile(data, q);
            set[3] = data[data.len - 1];
        }
        return .{ .h = h, .limits = limits };
    }

    fn require(h: Header, initial: Frame) !void {
        if (initial.checksum != 0 or initial.instances == 0) return error.IncompleteStartup;
        if (initial.pixels != h.width * h.height or initial.rects != 0) return error.PartialStartup;
    }

    fn launches(io: Io, gpa: Allocator, prefix: Str) !Restart {
        var list: [cold]Entry = undefined;
        var first: Header = undefined;
        var os: [64]u8 = undefined;
        for (&list, 0..) |*entry, i| {
            const path = try std.fmt.allocPrint(gpa, "{s}-{d}.csv", .{ prefix, i });
            defer gpa.free(path);
            const file = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
            defer gpa.free(file);
            var rows = Rows.init(file);
            const h = try Header.read(&rows);
            if (!eq(h.mode, "idle") or h.seconds != 0 or h.warm != 0 or h.rounds != 1) {
                return error.InvalidLaunch;
            }
            if (i == 0) {
                first = h;
                if (h.os.len > os.len) return error.InvalidHeader;
                @memcpy(os[0..h.os.len], h.os);
                first.os = os[0..h.os.len];
                first.mode = "idle";
            } else if (!h.matches(first)) return error.LaunchChanged;
            const frame = try rows.frame("fixed", 0, 0);
            try require(h, frame);
            const idle = try rows.expect(6, "idle");
            if (try number(idle[2]) < 10 or try number(idle[3]) != 0 or try number(idle[4]) != 0) {
                return error.IdleWork;
            }
            const bytes = try footprint(try rows.memory("fixed", 0));
            _ = try rows.memory("end", 0);
            try rows.done();
            entry.* = .{ h.open_ns, frame.times[2], h.open_ns +| frame.times[2], bytes, 0, 0, 0 };
        }
        const names = [_]Str{ "windows", "linux", "macos" };
        first.os = for (names) |name| {
            if (eq(first.os, name)) break name;
        } else return error.UnknownPlatform;
        return scores(first, &list);
    }

    fn verify(data: Str, side: Str) !Restart {
        var rows = Rows.init(data);
        var log = Rows.init(side);
        const head = log.lines.next() orelse return error.MissingTrace;
        if (!eq(std.mem.trimEnd(u8, head, "\r"), Detail.heading)) return error.TraceColumns;
        var first: Header = undefined;
        var list: [rounds]Entry = undefined;
        for (&list, 0..) |*entry, i| {
            const h = try Header.read(&rows);
            if (!eq(h.mode, "reopen") or h.rounds != rounds) return error.InvalidReopen;
            if (i == 0) first = h else if (!first.matches(h)) return error.ProfileMismatch;
            const frame = try rows.frame("mixed", 0, 0);
            try require(h, frame);
            const mem = try footprint(try rows.memory("opened", 0));
            const end = try rows.expect(3, "closed");
            const total = try number(end[2]);
            const ready = h.open_ns +| frame.times[2];
            if (try number(end[1]) != i or total < ready) return error.InvalidClose;
            const detail = try log.expect(23, "mixed");
            if (try number(detail[1]) != 0 or try number(detail[2]) != 0) {
                return error.TraceMismatch;
            }
            const values = try Detail.fields(detail);
            const drop = try log.expect(7, "closed");
            if (try number(drop[1]) != i or try number(drop[5]) != 0) return error.HostLeak;
            const high = try number(drop[6]);
            if (high < values[3]) return error.InvalidHighWater;
            entry.* = .{ h.open_ns, frame.times[2], ready, mem, try number(drop[4]), high, total };
        }
        try rows.done();
        if (log.lines.next() != null) return error.ExtraTraces;
        return scores(first, &list);
    }

    fn read(io: Io, gpa: Allocator, name: Str) !Restart {
        const path = try std.fmt.allocPrint(gpa, "{s}.detail", .{name});
        defer gpa.free(path);
        const side = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
        defer gpa.free(side);
        const data = try Io.Dir.cwd().readFileAlloc(io, name, gpa, .unlimited);
        defer gpa.free(data);
        var value = try verify(data, side);
        const names = [_]Str{ "windows", "linux", "macos" };
        value.h.os = for (names) |n| {
            if (eq(value.h.os, n)) break n;
        } else return error.UnknownPlatform;
        value.h.mode = "reopen";
        return value;
    }

    fn check(a: Restart, b: Restart, io: Io) !void {
        if (!a.h.matches(b.h) or !eq(a.h.mode, b.h.mode)) return error.ProfileMismatch;
        const file = Io.File.stdout();
        try file.writeStreamingAll(io, "metric,state,p50,p95,p99,max\n");
        var blocked = false;
        var buf: [192]u8 = undefined;
        for (keys, a.limits, b.limits, 0..) |name, old, new, i| {
            if (eq(a.h.mode, "idle") and i > 3) continue;
            var good = true;
            for (old, new) |limit, value| if (value > limit) {
                good = false;
            };
            const result: Str = if (good) "within" else "regression";
            blocked = blocked or !good;
            for ([_][4]u64{ old, new }, 0..) |r, index| {
                const state = if (index == 0) "baseline" else result;
                const line = try std.fmt.bufPrint(&buf, "{s},{s},{d},{d},{d},{d}\n", .{
                    name, state, r[0], r[1], r[2], r[3],
                });
                try file.writeStreamingAll(io, line);
            }
        }
        if (blocked) return error.RestartRegression;
    }
};

test "startup requires a complete first image and every close" {
    const raw = "rate,60\nstart,linux,reopen,960,540,5,2,1,100,0\n";
    const frame = "frame,mixed,0,0,123,8,80,88,45,10,1,1,1,0,1,1,0,0\n";
    try t.expectError(error.Truncated, Restart.verify(raw, Detail.heading));
    try t.expectError(error.PartialStartup, Restart.verify(raw ++ frame, Detail.heading));
}

const Detail = struct {
    const heading = "scene,round,tick,alloc_growth_calls,alloc_growth_bytes,live,peak," ++
        "upload_ns,commands_ns,acquire_ns,draw_ns,prepare_ns,layers_ns,submit_ns,present_ns," ++
        "after_ns,uploaded,staged,raster_px,copied_px,present_hint_px,blur_passes,cache_hits";
    const keys = [_]Str{
        "alloc_growth_calls", "alloc_growth_bytes", "live",        "peak",
        "upload_ns",          "commands_ns",        "acquire_ns",  "draw_ns",
        "prepare_ns",         "layers_ns",          "submit_ns",   "present_ns",
        "after_ns",           "uploaded",           "staged",      "raster_px",
        "copied_px",          "present_hint_px",    "blur_passes", "cache_hits",
    };
    const unavailable = std.math.maxInt(u64);
    const Values = [keys.len]u64;
    const Row = [6]u64;

    header: Header,
    values: [cases.len][keys.len]?Row,
    first_copy: [cases.len]u64,
    closed: [3]u64,

    fn metric(data: []const Values, index: usize, temp: []u64) !?Row {
        var n: usize = 0;
        var total: u64 = 0;
        for (data) |frame| {
            const value = frame[index];
            if (value == unavailable) continue;
            temp[n] = value;
            n += 1;
            total = try std.math.add(u64, total, value);
        }
        if (n == 0) return null;
        if (n != data.len) return error.IncompleteMetric;
        const set = temp[0..n];
        std.mem.sortUnstable(u64, set, {}, std.sort.asc(u64));
        return .{
            total,               percentile(set, 50), percentile(set, 95),
            percentile(set, 99), set[n - 1],          data[n - 1][index],
        };
    }

    fn fields(row: [23]Str) !Values {
        var result: Values = undefined;
        for (&result, row[3..], 0..) |*slot, value, i| {
            if (i >= 18 and eq(value, "-1")) {
                slot.* = unavailable;
            } else {
                slot.* = try number(value);
                if (slot.* == unavailable) return error.InvalidNumber;
            }
        }
        if (result[3] < result[2] or result[3] == 0) return error.InvalidHighWater;
        return result;
    }

    fn read(gpa: Allocator, data: Str, side: Str, count: usize) !Detail {
        if (count < 125 or count > 100000) return error.ShortRun;
        var rows = Rows.init(data);
        const h = try Header.read(&rows);
        if (!eq(h.mode, "quick") or h.rounds != 1) return error.TraceOnly;
        var log = Rows.init(side);
        const head = log.lines.next() orelse return error.MissingTrace;
        if (!eq(std.mem.trimEnd(u8, head, "\r"), heading)) return error.TraceColumns;
        const samples = try gpa.alloc(Values, count);
        defer gpa.free(samples);
        const temp = try gpa.alloc(u64, count);
        defer gpa.free(temp);
        var detail: Detail = undefined;
        detail.header = h;
        var last: u64 = 0;
        for (cases, 0..) |name, i| {
            const start = try rows.frame(name, 0, 0);
            if (start.checksum != 0 or start.instances == 0) return error.InvalidFirst;
            const initial = try log.expect(23, name);
            if (try number(initial[1]) != 0 or try number(initial[2]) != 0) {
                return error.MisalignedFrame;
            }
            samples[0] = try fields(initial);
            if (samples[0][3] < last) return error.InvalidHighWater;
            last = samples[0][3];
            detail.first_copy[i] = samples[0][16];
            if (i == 0) {
                const idle = try rows.expect(6, "idle");
                if (try number(idle[2]) < 10 or try number(idle[3]) +| try number(idle[4]) != 0) {
                    return error.IdleWork;
                }
            } else {
                const span = try rows.expect(6, "span");
                if (!eq(span[1], name) or try number(span[2]) != 0 or
                    try number(span[3]) != count or try number(span[5]) != count + 1)
                {
                    return error.WorkloadChanged;
                }
            }
            _ = try rows.memory(name, 0);
            const active = samples[0..if (i == 0) 1 else count];
            if (i != 0) for (active, 1..) |*entry, tick| {
                const frame = try rows.frame(name, 0, tick);
                if (frame.checksum != 0 or frame.draws == 0) return error.TimingWithReadback;
                const row = try log.expect(23, name);
                if (try number(row[1]) != 0 or try number(row[2]) != tick) {
                    return error.TraceMismatch;
                }
                entry.* = try fields(row);
                if (entry[3] < last) return error.InvalidHighWater;
                last = entry[3];
            };
            for (&detail.values[i], 0..) |*key, j| key.* = try metric(active, j, temp);
        }
        _ = try rows.memory("end", 0);
        try rows.done();
        const closing = try log.expect(7, "closed");
        if (try number(closing[1]) != 0 or try number(closing[5]) != 0) return error.HostLeak;
        if (log.lines.next() != null) return error.ExtraTraces;
        detail.closed = .{ try number(closing[3]), try number(closing[4]), try number(closing[6]) };
        if (detail.closed[2] < last) return error.InvalidHighWater;
        return detail;
    }

    fn within(key: usize, before: ?Row, after: ?Row) bool {
        const previous = before orelse return true;
        const current = after orelse return false;
        if (key == 19) return current[0] >= previous[0];
        if (key >= 4 and key < 13) {
            for (previous[0..4], current[0..4]) |limit, actual| if (actual > limit) return false;
        } else if (key == 2 or key == 3) {
            if (current[4] > previous[4] or current[5] > previous[5]) return false;
        } else if (current[0] > previous[0]) return false;
        return true;
    }

    fn check(a: *const Detail, b: *const Detail, io: Io, optimize: bool) !void {
        if (!a.header.matches(b.header)) return error.ProfileMismatch;
        const file = Io.File.stdout();
        const titles = "scene,metric,state,total,p50,p95,p99,peak,last\n";
        try file.writeStreamingAll(io, titles);
        var failed = false;
        var buf: [512]u8 = undefined;
        for (cases, 0..) |name, i| {
            for (keys, 0..) |key, j| {
                const x = a.values[i][j];
                const y = b.values[i][j];
                var good = within(j, x, y);
                if (optimize and i == 1 and j == 16) {
                    if (x == null or y == null or x.?[0] == 0 or y.?[0] > x.?[0] / 5) good = false;
                }
                failed = failed or !good;
                const result: Str = if (!good) "regression" else if (x == null) "new" else "within";
                for ([_]?Row{ x, y }, 0..) |row, order| {
                    const state = if (order == 0) "baseline" else result;
                    const line = if (row) |r0|
                        try std.fmt.bufPrint(&buf, "{s},{s},{s},{d},{d},{d},{d},{d},{d}\n", .{
                            name, key, state, r0[0], r0[1], r0[2], r0[3], r0[4], r0[5],
                        })
                    else
                        try std.fmt.bufPrint(&buf, "{s},{s},{s},NA,,,,,\n", .{ name, key, state });
                    try file.writeStreamingAll(io, line);
                }
            }
        }
        for (a.closed, b.closed) |old, new| if (new > old) return error.HostAllocationGrowth;
        if (failed) return error.PhaseRegression;
    }

    fn readSide(io: Io, gpa: Allocator, name: Str, data: Str, count: u32) !Detail {
        const path = try std.fmt.allocPrint(gpa, "{s}.detail", .{name});
        defer gpa.free(path);
        const side = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
        defer gpa.free(side);
        return read(gpa, data, side, count);
    }
};

test "phase counters distinguish unavailable from zero and reject isolated regressions" {
    const a: Detail.Row = .{ 4, 1, 2, 3, 4, 2 };
    var b = a;
    try t.expect(Detail.within(7, a, b));
    b[3] += 1;
    try t.expect(!Detail.within(7, a, b));
    try t.expect(!Detail.within(18, a, null));
    try t.expect(Detail.within(18, null, a));
    var items: [2]Detail.Values = @splat(@splat(0));
    var temp: [2]u64 = undefined;
    items[0][18] = Detail.unavailable;
    try t.expectError(error.IncompleteMetric, Detail.metric(&items, 18, &temp));
    items[1][18] = Detail.unavailable;
    try t.expect(try Detail.metric(&items, 18, &temp) == null);
}

test "strict parsing rejects short runs, malformed metadata and truncated profiles" {
    const gpa = t.allocator;
    const meta = "rate,60\nstart,linux,timed,1920,1080,12345,60,10,";
    const head = meta ++ "5,0\n";
    try t.expectError(error.ShortRun, Run.parse(gpa, meta ++ "4,0\n"));
    try t.expectError(error.Truncated, Run.parse(gpa, head));
    try t.expectError(error.InvalidNumber, Run.parse(gpa, meta ++ "5,z\n"));
    try t.expectError(error.TruncatedRow, Run.parse(gpa, head ++ "frame,fixed,0,1,123\n"));
    var extra = Rows.init("done\nfail,Broken\n");
    try t.expectError(error.TrailingRows, extra.done());
}

test "failure to quiesce, dropped frames and insufficient recording block comparison" {
    const begin = "rate,60\nstart,linux,timed,1920,1080,12345,60,10,5,0\n" ++
        "frame,fixed,0,0,10000,20,30,50,90,2000,1,5,1,0,0,1,0,0\n";
    try t.expectError(error.IdleWork, Run.parse(t.allocator, begin ++ "idle,0,100,0,1,0\n"));
    const next = begin ++ "idle,0,100,0,0,500\n" ++
        "memory,fixed,0,40000,3,5000,800,300,200,0,0,0,0,0\n" ++
        "frame,sparse,0,0,20000,30,40,70,95,2000,1,5,1,0,0,1,0,0\n";
    const missing = next ++ "span,sparse,0,3599,60000000000,4201\n";
    const short = next ++ "span,sparse,0,3600,59000000000,4201\n";
    try t.expectError(error.WorkloadChanged, Run.parse(t.allocator, missing));
    try t.expectError(error.ShortSpan, Run.parse(t.allocator, short));
}

test "quantiles include tails and missing GPU times are never treated as free work" {
    const gpa = t.allocator;
    var data: Samples = .{};
    defer data.frames.deinit(gpa);
    var rows = Rows.init("frame,fixed,0,0,123,10,20,30,77,40,1,5,1,0,0,0,0,0\n");
    var f = try rows.frame("fixed", 0, 0);
    for (1..101) |n| {
        f.start += n;
        f.times = .{ n, 1, n + 1, 100 - n };
        try data.push(gpa, f);
    }
    try t.expectError(error.NonMonotonicClock, data.push(gpa, f));
    f.checksum = 1234;
    try t.expectError(error.TimingWithReadback, data.push(gpa, f));
    const s = try data.summarize(gpa, 60);
    try t.expectEqual([3]u64{ 50, 95, 99 }, s.results[0]);
    try t.expectEqual([3]u64{ 50, 95, 99 }, s.results[3]);
    try t.expectEqual(1, s.gpu_missing);
    try t.expectError(error.GpuTimingIncomplete, s.compare(s));
}

test "one slower percentile, more work, extra memory or changed output blocks the run" {
    const s = Summary{ .results = @splat(@splat(100)), .frames = 6000 };
    try t.expect(try s.compare(s));
    for (0..columns.len) |index| {
        for (0..quantiles.len) |q| {
            var next = s;
            next.results[0][0] = 1;
            next.results[index][q] = 101;
            try t.expect(!try s.compare(next));
        }
    }
    const metrics = .{
        "retries",      "missed",       "missed_paced", "peak_bytes",
        "steady_bytes", "longest_miss", "span_ns",      "work_ns",
    };
    inline for (metrics) |field| {
        var next = s;
        @field(next, field) += 1;
        try t.expect(!try s.compare(next));
    }
    var altered = s;
    altered.semantics += 1;
    try t.expectError(error.BehaviorChanged, s.compare(altered));
    try t.expectEqual(90, try footprint(.{ 10, 3, 10, 10, 10, 10, 8, 10, 10, 10, 10 }));
}

test "strict gate consumes a complete matrix and catches one missing final frame" {
    const gpa = t.allocator;
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(gpa);
    const head = "rate,1\nstart,linux,timed,1920,1080,111,60,10,5,0\n";
    const record = "frame,{s},{d},{d},{d},10,25,35,10,128,1,1,1,0,0,1,0,0\n";
    const memory = "memory,{s},{d},40000,3,5000,800,300,200,0,0,0,0,0\n";
    var stamp: u64 = 1;
    try data.appendSlice(gpa, head);
    var cut: usize = 0;
    for (0..5) |round| {
        for (cases, 0..) |name, i| {
            try data.print(gpa, record, .{ name, round, 0, stamp });
            stamp += 1;
            if (i == 0) {
                try data.print(gpa, "idle,{d},10,0,0,61\n", .{round});
            } else {
                try data.print(gpa, "span,{s},{d},60,60000000000,71\n", .{ name, round });
            }
            try data.print(gpa, memory, .{ name, round });
            if (i == 0) continue;
            stamp += 10 * std.time.ns_per_s;
            for (11..71) |tick| {
                cut = data.items.len;
                try data.print(gpa, record, .{ name, round, tick, stamp });
                stamp += std.time.ns_per_s;
            }
        }
    }
    try data.print(gpa, memory, .{ "end", 0 });
    try data.appendSlice(gpa, "done\n");
    const full = try Run.parse(gpa, data.items);
    try t.expectEqual(5, full.scenes[0].frames);
    try t.expectEqual(300, full.scenes[9].frames);
    for (full.scenes) |summary| try t.expect(try summary.compare(summary));
    try t.expectError(error.Truncated, Run.parse(gpa, data.items[0..cut]));
}

test "board comparison refuses a partial reference or the wrong sequence of scales" {
    const header = "rate,60\nstart,linux,board_full,960,540,123,2,1,4,0\n";
    const mismatch = header ++ "scale,0,2\n";
    try t.expectError(error.WrongScale, matchBoards(mismatch, mismatch, 4, t.io));
    const bad = header ++ "scale,0,1\n" ++
        "frame,sparse,0,0,123,8,80,88,45,10,1,1,1,0,1,1,0,abc\n";
    try t.expectError(error.IncompleteReference, matchBoards(bad, bad, 4, t.io));
}

test "a throughput probe or short scroll cannot replace a paced or endurance run" {
    const rate = "rate,60\nstart,windows,";
    const quick = rate ++ "quick,960,540,1,2,1,5,0\n";
    const soak = rate ++ "soak,960,540,1,1799,10,1,0\n";
    try t.expectError(error.TimedOnly, Run.parse(t.allocator, quick));
    try t.expectError(error.ShortRun, Run.scan(t.allocator, quick, null, 511));
    try t.expectError(error.ShortRun, Soak.read(t.allocator, soak));
    try t.expectError(error.QuickOnly, Run.scan(t.allocator, soak, null, 1024));
}

const Timeline = struct {
    header: Header,
    name: Str,
    clock: u64,
    refresh: ?u64 = null,
    results: [2][3]u64 = undefined,
    seen: usize = 0,
    shown: usize = 0,
    discarded: usize = 0,
    missing: usize = 0,
    late: usize = 0,
    overdue: usize = 0,
    worst: usize = 0,
    hardware: usize = 0,
    retries: u64 = 0,

    fn read(gpa: Allocator, data: Str) !Timeline {
        var rows = Rows.init(data);
        const h = try Header.read(&rows);
        if (!eq(h.mode, "timeline") or !eq(h.os, "linux")) return error.NotWayland;
        const meta = try rows.expect(4, "presentation");
        const count = try number(meta[3]);
        if (count == 0 or count != h.hz * h.seconds) return error.InvalidLength;
        if (count > 1_000_000 or h.rounds * count > data.len / 30) return error.InvalidLength;
        var result = Timeline{ .header = h, .name = meta[1], .clock = try number(meta[2]) };
        for (cases[1..]) |key| {
            if (eq(result.name, key)) break;
        } else return error.UnknownScene;
        switch (result.clock) {
            1, 4, 7 => {},
            else => return error.InvalidClock,
        }
        const ns = std.time.ns_per_s;
        const values = try gpa.alloc(u64, count * h.rounds);
        defer gpa.free(values);
        const issued = try gpa.alloc(u64, count * h.rounds);
        defer gpa.free(issued);
        var previous: u64 = 0;
        var feedback: u64 = 0;
        for (0..h.rounds) |round| {
            var origin: u64 = 0;
            var streak: usize = 0;
            for (1..count + 1) |i| {
                const r = try rows.expect(12, "timeline");
                if (try number(r[1]) != round or try number(r[2]) != i) {
                    return error.InvalidSequence;
                }
                const due = try number(r[4]);
                const start = try number(r[5]);
                const end = try number(r[6]);
                const when = try number(r[7]);
                const refresh = try number(r[8]);
                const sequence = try number(r[9]);
                const flags = try number(r[10]);
                const attempts = try number(r[11]);
                result.retries = try std.math.add(u64, result.retries, attempts);
                if (start < previous or start > end or due < ns / h.hz) return error.BadClock;
                previous = end;
                if (i == 1) origin = due - ns / h.hz;
                if (due < origin or due - origin != i * ns / h.hz) return error.InvalidRate;
                issued[result.seen] = end - start;
                result.seen += 1;
                var late = true;
                var overdue = true;
                if (eq(r[3], "presented")) {
                    if (when < start or when < feedback or when < due) return error.BadFeedback;
                    if (refresh > std.math.maxInt(u32) or flags > 15) return error.BadFeedback;
                    if (result.refresh) |old| {
                        if (old != refresh) return error.ChangedRefresh;
                    } else result.refresh = refresh;
                    feedback = when;
                    if (flags & 4 != 0) result.hardware += 1;
                    values[result.shown] = when - start;
                    result.shown += 1;
                    late = when - start > ns / h.hz;
                    overdue = when - due > ns / h.hz;
                } else {
                    if (when | refresh | sequence | flags != 0) return error.BadFeedback;
                    if (eq(r[3], "discarded")) {
                        result.discarded += 1;
                    } else if (eq(r[3], "missing")) {
                        result.missing += 1;
                    } else return error.InvalidEvent;
                }
                result.late += @intFromBool(late);
                result.overdue += @intFromBool(overdue);
                streak = if (overdue) streak + 1 else 0;
                result.worst = @max(streak, result.worst);
            }
        }
        try rows.done();
        if (result.shown == 0) return error.NoPresentations;
        for ([_][]u64{ issued, values[0..result.shown] }, &result.results) |set, *times| {
            std.mem.sortUnstable(u64, set, {}, std.sort.asc(u64));
            for (quantiles, times) |q, *v| v.* = percentile(set, q);
        }
        return result;
    }

    fn emit(self: Timeline, io: Io, label: Str) !void {
        var buf: [512]u8 = undefined;
        const refresh_ns = self.refresh orelse 0;
        const a = self.results[0];
        const b = self.results[1];
        const line = try std.fmt.bufPrint(&buf, "{s},{s},{d},{d},{d},{d},{d},{d},{d}," ++
            "{d},{d},{d},{d},{d},{d},{d},{d},{d}\n", .{
            label,     self.name,    self.seen,  self.shown,   self.discarded, self.missing,
            self.late, self.overdue, self.worst, self.retries, self.hardware,  refresh_ns,
            a[0],      a[1],         a[2],       b[0],         b[1],           b[2],
        });
        try Io.File.stdout().writeStreamingAll(io, line);
    }

    fn check(a: Timeline, b: Timeline) !void {
        if (!a.header.matches(b.header) or !eq(a.name, b.name) or a.clock != b.clock or
            a.refresh != b.refresh or a.seen != b.seen) return error.ProfileMismatch;
        if (a.header.seconds < 60 or a.header.warm < 10 or a.header.rounds < 5) {
            return error.ShortRun;
        }
        if (a.missing != 0 or b.missing != 0) return error.MissingFeedback;
        if (a.hardware == a.shown and b.hardware != b.shown) return error.LostPrecision;
        if (b.discarded > a.discarded or b.late > a.late or b.overdue > a.overdue or
            b.worst > a.worst or b.retries > a.retries) return error.PresentationRegression;
        for (a.results, b.results) |limit, times| {
            for (limit, times) |old, new| {
                if (new > old) return error.PresentationRegression;
            }
        }
    }
};

test "compositor drop is not zero latency and missing presentation blocks a release" {
    const header = "rate,3\nstart,linux,timeline,960,540,10000,1,0,1,0\n" ++
        "presentation,drag,4,3\n";
    const first = "timeline,0,1,presented,333333333,333333333,333333343,333333373,100,4,0,0\n";
    const second = "timeline,0,2,discarded,666666666,666666666,666666696,0,0,0,0,0\n";
    const last = "timeline,0,3,missing,1000000000,1000000000,1000000020,0,0,0,0,1\ndone\n";
    var a = try Timeline.read(t.allocator, header ++ first ++ second ++ last);
    try t.expectEqual(1, a.shown);
    try t.expectEqual(2, a.worst);
    try t.expectEqual(1, a.discarded);
    try t.expectEqual(1, a.missing);
    try t.expectEqual(20, a.results[0][0]);
    try t.expectEqual(40, a.results[1][0]);
    try t.expectError(error.ShortRun, a.check(a));
    a.header.seconds = 60;
    a.header.warm = 10;
    a.header.rounds = 5;
    try t.expectError(error.MissingFeedback, a.check(a));
    a.missing = 0;
    try a.check(a);
    var b = a;
    b.results[1][2] += 1;
    try t.expectError(error.PresentationRegression, a.check(b));
    const twice = header ++ first ++ first ++ last;
    try t.expectError(error.InvalidSequence, Timeline.read(t.allocator, twice));
    const bad = "timeline,0,2,presented,666666666,666666666,666666696,500000000,100,5,4,0\n";
    const reversed = header ++ first ++ bad ++ last;
    try t.expectError(error.BadFeedback, Timeline.read(t.allocator, reversed));
}

const Logic = struct {
    const keys = [_]Str{ "still", "local", "scroll", "order", "motion", "layers" };
    const counts = [_]u32{ 32, 256, 1024 };
    const phases = [_]Str{ "items", "end", "animate", "records", "steps", "total" };
    const Values = [phases.len]u64;
    const Stats = struct {
        times: std.ArrayList(Values) = .empty,
        fingerprint: std.hash.Wyhash = .init(0),
        allocations: u64 = 0,
        peak: u64 = 0,
    };
    const entry_count = counts.len * keys.len;
    rows: [entry_count]Stats = @splat(.{}),
    os: Str,
    samples: u64,
    rounds: u64,
    tracked: u64,

    fn free(self: *Logic, alloc: Allocator) void {
        for (&self.rows) |*row| row.times.deinit(alloc);
    }

    fn read(alloc: Allocator, data: Str) !Logic {
        var it = Rows.init(data);
        const header = try it.expect(5, "scene");
        var result = Logic{
            .os = header[1],
            .tracked = try number(header[2]),
            .rounds = try number(header[3]),
            .samples = try number(header[4]),
        };
        errdefer result.free(alloc);
        if (result.tracked > 1 or result.os.len == 0) return error.BadMetadata;
        if (result.rounds < 5 or result.samples < 1024) return error.ShortRun;
        if (result.rounds > 50 or result.samples > 65_536) return error.InvalidLength;
        for (0..result.rounds) |r| {
            for (0..counts.len) |step| {
                const index = (step + r) % counts.len;
                const count = counts[index];
                for (keys, 0..) |name, kind| {
                    const series = &result.rows[index * keys.len + kind];
                    for (128..128 + result.samples) |tick| {
                        const v = try it.expect(17, "logic");
                        if (!eq(v[1], name) or try number(v[2]) != count or
                            try number(v[3]) != r or try number(v[4]) != tick)
                        {
                            return error.WorkloadChanged;
                        }
                        const id = try std.fmt.parseInt(u64, v[5], 16);
                        const instances = try number(v[6]);
                        const damage = try number(v[7]);
                        const calls = try number(v[8]);
                        if (instances != count * 3 or calls == 0) return error.EmptyDraw;
                        const signature = [4]u64{ id, instances, damage, calls };
                        series.fingerprint.update(std.mem.asBytes(&signature));
                        var times: Values = undefined;
                        var total: u64 = 0;
                        for (&times, v[9..15], 0..) |*p, value, i| {
                            p.* = try number(value);
                            if (i < times.len - 1) total = try std.math.add(u64, total, p.*);
                        }
                        if (total == 0 or total != times[times.len - 1]) return error.BadTiming;
                        try series.times.append(alloc, times);
                        const grown = try number(v[15]);
                        series.allocations = try std.math.add(u64, series.allocations, grown);
                        series.peak = @max(try number(v[16]), series.peak);
                    }
                }
            }
        }
        try it.done();
        return result;
    }

    fn measure(s: *const Stats, index: usize, space: []u64) [3]u64 {
        for (s.times.items, space) |item, *dest| dest.* = item[index];
        std.mem.sortUnstable(u64, space, {}, std.sort.asc(u64));
        return .{ percentile(space, 50), percentile(space, 95), percentile(space, 99) };
    }

    fn check(a: *Logic, b: *Logic, io: Io, alloc: Allocator) !void {
        if (a.samples != b.samples or a.rounds != b.rounds or
            a.tracked != b.tracked or !eq(a.os, b.os)) return error.ProfileMismatch;
        const out = Io.File.stdout();
        const headings_cpu = "case,groups,phase,samples,original_p50,original_p95," ++
            "original_p99,p50,p95,p99,old_alloc,alloc,old_peak,peak,old_hash,hash,state\n";
        try out.writeStreamingAll(io, headings_cpu);
        const space = try alloc.alloc(u64, a.samples * a.rounds);
        defer alloc.free(space);
        var blocked = false;
        var changed = false;
        for (&a.rows, &b.rows, 0..) |*x, *y, i| {
            const name = keys[i % keys.len];
            const count = counts[i / keys.len];
            const first = x.fingerprint.final();
            const second = y.fingerprint.final();
            changed = changed or first != second;
            for (phases, 0..) |phase, j| {
                const m = measure(x, j, space);
                const n = measure(y, j, space);
                var worse = y.allocations > x.allocations or y.peak > x.peak;
                for (m, n) |base, value| {
                    if (value > base) worse = true;
                }
                const state = if (first != second)
                    "changed"
                else if (worse)
                    "regression"
                else
                    "within";
                blocked = blocked or worse;
                const meta = .{ name, count, phase, space.len };
                const q = .{ m[0], m[1], m[2], n[0], n[1], n[2] };
                const memory = .{ x.allocations, y.allocations, x.peak, y.peak };
                const args = meta ++ q ++ memory ++ .{ first, second, state };
                const fmt = "{s},{d},{s},{d},{d},{d},{d},{d},{d}," ++
                    "{d},{d},{d},{d},{d},{x},{x},{s}\n";
                var buf: [512]u8 = undefined;
                try out.writeStreamingAll(io, try std.fmt.bufPrint(&buf, fmt, args));
            }
        }
        if (changed) return error.BehaviorChanged;
        if (blocked) return error.SceneRegression;
    }
};

test "logic checks phase totals, group order, and complete input" {
    const head = "scene,linux,1,5,1024\n";
    const example = "logic,still,32,0,128,1d,96,1,2,1,2,3,4,5,15,0,55\n";
    const wrong = "logic,still,32,0,128,1d,96,1,2,1,2,3,4,5,11,0,55\n";
    try t.expectError(error.ShortRun, Logic.read(t.allocator, "scene,linux,1,5,128\n"));
    try t.expectError(error.Truncated, Logic.read(t.allocator, head ++ example));
    try t.expectError(error.BadTiming, Logic.read(t.allocator, head ++ wrong));
    try t.expectError(error.WorkloadChanged, Logic.read(t.allocator, head ++ example ++ example));
}
