// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Str = []const u8;
const Allocator = std.mem.Allocator;
const linux = "uptime_s,working_set_kib,peak_working_set_kib,anonymous_kib,files";
const windows = "elapsed_ms,cpu_ms,working_set,peak_working_set,private,handles";
const vram = "elapsed_ms,instance,total_committed,local_usage,nonlocal_usage," ++
    "dedicated_usage,shared_usage";

fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}

fn valid(s: Str) !u64 {
    if (s.len == 0 or s.len > 20) return error.BadInteger;
    for (s) |v| if (!std.ascii.isDigit(v)) return error.BadInteger;
    return std.fmt.parseInt(u64, s, 10);
}

fn uptime(s: Str) !u64 {
    const at = std.mem.findScalar(u8, s, '.') orelse return error.Uptime;
    if (s.len - at != 3) return error.Uptime;
    const seconds = try valid(s[0..at]);
    if (seconds > std.math.maxInt(u64) / 1000 - 1) return error.Uptime;
    return seconds * 1000 + try valid(s[at + 1 ..]) * 10;
}

const Format = enum {
    win,
    wsl,
    gpu,

    fn header(value: Str) !Format {
        if (eq(value, windows)) return .win;
        if (eq(value, linux)) return .wsl;
        if (eq(value, vram)) return .gpu;
        return error.UnknownSampler;
    }

    fn labels(self: Format) []const Str {
        return switch (self) {
            .win => &.{ "working_set", "peak_working_set", "private", "handles" },
            .wsl => &.{ "working_set_kib", "peak_working_set_kib", "anonymous_kib", "files" },
            .gpu => &.{ "committed", "local", "nonlocal", "dedicated", "shared" },
        };
    }
};

const Sample = struct {
    time: u64,
    work: u64 = 0,
    values: [5]u64 = @splat(0),
};

const Metric = struct { top: u64, stable: u64, growing: bool };

fn median(points: []const Sample, column: usize, scratch: []u64) u64 {
    const values = scratch[0..points.len];
    for (points, values) |point, *dst| dst.* = point.values[column];
    std.mem.sortUnstable(u64, values, {}, std.sort.asc(u64));
    return values[(values.len - 1) / 2];
}

const Track = struct {
    device: Str,
    list: std.ArrayList(Sample) = .empty,

    fn add(track: *Track, gpa: Allocator, f: Format, row: Sample) !void {
        const values = track.list.items;
        if (values.len != 0) {
            const previous = values[values.len - 1];
            const gap: u64 = if (f == .gpu) 60_000 else 30_000;
            if (row.time <= previous.time or row.time - previous.time > gap) return error.BadGap;
            if (row.work < previous.work) return error.NonMonotone;
            if (f != .gpu and row.values[1] < previous.values[1]) return error.BadPeak;
        }
        if (f != .gpu and (row.values[0] == 0 or row.values[1] < row.values[0])) {
            return error.BadPeak;
        }
        try track.list.append(gpa, row);
    }

    fn coverage(track: Track, f: Format, seconds: u64) !void {
        const interval: u64 = if (f == .gpu) 30_000 else 15_000;
        const duration = seconds * 1000;
        const vals = track.list.items;
        if (vals.len < 8) return error.TooFewSamples;
        const start = vals[0].time;
        const end = vals[vals.len - 1].time;
        if (f != .wsl and start > interval) return error.LateSampler;
        if (end - start < duration -| 2 * interval) return error.ShortCoverage;
        if (f != .wsl and end < duration -| interval) return error.ShortCoverage;
        if (vals.len + 1 < duration / interval) return error.ShortCoverage;
    }

    fn metric(track: Track, column: usize, scratch: []u64) Metric {
        const p = track.list.items;
        const n = (p.len + 4) / 5;
        const end = p.len;
        const a = median(p[end - 3 * n .. end - 2 * n], column, scratch);
        const b = median(p[end - 2 * n .. end - n], column, scratch);
        const c = median(p[end - n ..], column, scratch);
        var top: u64 = 0;
        for (p) |item| top = @max(top, item.values[column]);
        return .{ .top = top, .stable = c, .growing = a < b and b < c };
    }
};

const Book = struct {
    format: Format,
    tracks: std.ArrayList(Track) = .empty,

    fn deinit(book: *Book, gpa: Allocator) void {
        for (book.tracks.items) |*track| track.list.deinit(gpa);
        book.tracks.deinit(gpa);
    }

    fn find(book: *const Book, name: Str) ?*Track {
        for (book.tracks.items) |*item| {
            if (eq(name, item.device)) return item;
        }
        return null;
    }

    fn read(gpa: Allocator, data: Str) !Book {
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        const f = try Format.header(lines.next() orelse return error.MissingHeader);
        var book = Book{ .format = f };
        errdefer book.deinit(gpa);
        var process: ?u64 = null;
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, ',');
            const ms = fields.next() orelse return error.NoTime;
            var sample = Sample{ .time = if (f == .wsl) try uptime(ms) else try valid(ms) };
            var name: Str = "process";
            if (f == .win) sample.work = try valid(fields.next() orelse return error.NoWork);
            if (f == .gpu) {
                const dev = fields.next() orelse return error.NoDevice;
                if (!std.mem.startsWith(u8, dev, "pid_")) return error.BadPid;
                const n = std.mem.find(u8, dev, "_luid_") orelse return error.NoDevice;
                if (n < 5 or n + 6 == dev.len) return error.BadPid;
                const pid = try valid(dev[4..n]);
                if (pid == 0 or (process != null and process.? != pid)) return error.BadPid;
                process = pid;
                name = dev[n + 1 ..];
            }
            for (0..f.labels().len) |column| {
                sample.values[column] = try valid(fields.next() orelse return error.NoValue);
            }
            if (fields.next() != null) return error.ExtraFields;
            if (book.find(name) == null) {
                try book.tracks.append(gpa, .{ .device = name });
            }
            try book.find(name).?.add(gpa, f, sample);
        }
        if (book.tracks.items.len == 0) return error.NoSamples;
        return book;
    }
};

pub fn compare(gpa: Allocator, io: Io, old: Str, data: Str, seconds: u64) !void {
    if (seconds > 86_400 or seconds < 120) return error.Duration;
    var base = try Book.read(gpa, old);
    defer base.deinit(gpa);
    var result = try Book.read(gpa, data);
    defer result.deinit(gpa);
    const f = base.format;
    if (f != result.format or base.tracks.items.len != result.tracks.items.len) {
        return error.SamplerChanged;
    }
    const out = Io.File.stdout();
    const header = "device,field,base_n,count,base_steady,steady,base_top,top," ++
        "base_trend,trend,state\n";
    try out.writeStreamingAll(io, header);
    var bad = false;
    var short = false;
    var buf: [400]u8 = undefined;
    for (base.tracks.items) |track| {
        const other = result.find(track.device) orelse return error.ChangedDevice;
        track.coverage(f, seconds) catch {
            short = true;
        };
        other.coverage(f, seconds) catch {
            short = true;
        };
        const n = track.list.items.len;
        const m = other.list.items.len;
        if (@min(n, m) < 8) return error.TooFewSamples;
        const scratch = try gpa.alloc(u64, (@max(n, m) + 4) / 5);
        defer gpa.free(scratch);
        for (f.labels(), 0..) |label, i| {
            const a = track.metric(i, scratch);
            const b = other.metric(i, scratch);
            const blocked = b.top > a.top or b.stable > a.stable;
            bad = bad or blocked;
            const state = if (blocked) "regression" else if (short) "incomplete" else "within";
            const fmt = "{s},{s},{d},{d},{d},{d},{d},{d},{d},{d},{s}\n";
            const first = .{ track.device, label, n, m, a.stable, b.stable, a.top, b.top };
            const more = .{ @intFromBool(a.growing), @intFromBool(b.growing), state };
            const row = try std.fmt.bufPrint(&buf, fmt, first ++ more);
            try out.writeStreamingAll(io, row);
        }
    }
    if (short) return error.Incomplete;
    if (bad) return error.ResourceRegression;
}

test "reject mixed PIDs, missing samples, reversed time, or lower high water" {
    const t = std.testing;
    const gpa = t.allocator;
    const first = vram ++ "\n7,pid_2_luid_1,100,40,60,40,60\n";
    const second = "20,pid_3_luid_1,100,40,60,40,60\n";
    try t.expectError(error.BadPid, Book.read(gpa, first ++ second));
    try t.expectError(error.NoSamples, Book.read(gpa, linux ++ "\n"));
    const point = "\n15.10,50,60,10,3\n";
    try t.expectError(error.BadGap, Book.read(gpa, linux ++ point ++ point));
    const down = "\n100,10,50,60,10,3\n200,11,51,54,12,3\n";
    try t.expectError(error.BadPeak, Book.read(gpa, windows ++ down));
}

test "process steady state and a short device trace are checked independently" {
    const t = std.testing;
    var track = Track{ .device = "test" };
    defer track.list.deinit(t.allocator);
    for (0..20) |i| {
        const point = Sample{ .time = 30_000 * i, .values = .{ 10 + i, 0, 0, 0, 0 } };
        try track.add(t.allocator, .gpu, point);
    }
    try track.coverage(.gpu, 600);
    try t.expectError(error.ShortCoverage, track.coverage(.gpu, 900));
    var temp: [4]u64 = undefined;
    const m = track.metric(0, &temp);
    try t.expectEqual(29, m.top);
    try t.expectEqual(27, m.stable);
    try t.expect(m.growing);
    track.list.items[7].values[0] = 30;
    try t.expectEqual(30, track.metric(0, &temp).top);
}
