// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const options = @import("options");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Align = std.mem.Alignment;
const backing = std.heap.c_allocator;

pub const enabled = options.trace;

const Counter = struct {
    calls: u64 = 0,
    live: u64 = 0,
    peak: u64 = 0,
    grown: u64 = 0,

    fn mark(self: *Counter, before: usize, after: usize) void {
        self.live = self.live - before + after;
        self.peak = @max(self.peak, self.live);
        if (before < after) {
            self.calls += 1;
            self.grown += after - before;
        }
    }
};

var current: Counter = .{};

fn alloc(_: *anyopaque, len: usize, alignment: Align, ra: usize) ?[*]u8 {
    const result = backing.rawAlloc(len, alignment, ra) orelse return null;
    current.mark(0, len);
    return result;
}

fn resize(_: *anyopaque, buf: []u8, a: Align, len: usize, ra: usize) bool {
    if (!backing.rawResize(buf, a, len, ra)) return false;
    current.mark(buf.len, len);
    return true;
}

fn remap(_: *anyopaque, buf: []u8, a: Align, len: usize, ra: usize) ?[*]u8 {
    const result = backing.rawRemap(buf, a, len, ra) orelse return null;
    current.mark(buf.len, len);
    return result;
}

fn free(_: *anyopaque, buf: []u8, a: Align, ra: usize) void {
    current.mark(buf.len, 0);
    backing.rawFree(buf, a, ra);
}

const tracked = Allocator{
    .ptr = &current,
    .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free },
};

pub const heap = if (enabled) tracked else backing;
pub const Point = if (enabled) Counter else void;
pub const Row = if (enabled) Trace else void;

pub fn start() Point {
    if (enabled) return current;
}

pub const Attempts = struct {
    const available = measured and (enabled or @import("builtin").is_test);
    const Prior = if (available) ?zui.Diagnostics else void;
    prior: Prior = if (available) null else {},

    pub fn retry(self: *Attempts, cv: *zui.Canvas) void {
        if (measured and enabled) self.prior = self.total(cv.diagnostics());
    }

    fn total(self: *const Attempts, final: zui.Diagnostics) zui.Diagnostics {
        const first = self.prior orelse return final;
        var d = final;
        for (&d.phases, first.phases) |*time, extra| time.* += extra;
        const amounts = .{
            "uploaded_bytes", "staged_bytes", "raster_pixels", "copied_pixels",
            "blur_passes",    "cache_hits",   "text_rasters",  "new_surfaces",
            "rebuilt_layers",
        };
        inline for (amounts) |name| @field(d, name) += @field(first, name);
        d.surface_peak = @max(d.surface_peak, first.surface_peak);
        return d;
    }

    pub fn stop(self: *const Attempts, cv: *zui.Canvas, before: Point, area: u32) Row {
        if (enabled) return Trace.record(cv, before, area, self);
    }
};

fn write(file: Io.File, io: Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [1536]u8 = undefined;
    const data = try std.fmt.bufPrint(&buf, fmt ++ "\n", args);
    try file.writeStreamingAll(io, data);
}

fn table(io: Io, path: []const u8, suffix: []const u8, comptime header: []const u8) !Io.File {
    var buf: [8192]u8 = undefined;
    const name = try std.fmt.bufPrint(&buf, "{s}.{s}", .{ path, suffix });
    const file = try Io.Dir.cwd().createFile(io, name, .{});
    errdefer file.close(io);
    try write(file, io, header, .{});
    return file;
}

pub fn open(io: Io, path: []const u8) !?Io.File {
    if (!enabled) return null;
    const heading = "scene,round,tick,alloc_growth_calls,alloc_growth_bytes,live,peak," ++
        "upload_ns,commands_ns,acquire_ns,draw_ns,prepare_ns,layers_ns,submit_ns,present_ns," ++
        "after_ns,uploaded,staged,raster_px,copied_px,present_hint_px,blur_passes,cache_hits";
    return try table(io, path, "detail", heading);
}

const measured = @hasDecl(zui, "Diagnostics");

pub fn renderer(io: Io, path: []const u8) !?Io.File {
    if (!enabled or !measured) return null;
    const header = "scene,round,tick,backend,generation,submitted,fallback," ++
        "redrawn_px,changed_px,copied_px,present_px,scroll_reused_px,text_rasters," ++
        "new_surfaces,active_layers,rebuilt_layers,surface_bytes,surface_peak";
    return try table(io, path, "render", header);
}

const Work = if (measured) struct {
    generation: u64,
    submitted: u64,
    backend: zui.Backend,
    diagnostics: zui.Diagnostics,

    fn collect(cv: *zui.Canvas, d: zui.Diagnostics) Work {
        const status = cv.status();
        return .{
            .generation = status.generation,
            .submitted = status.submitted,
            .backend = cv.capabilities().backend,
            .diagnostics = d,
        };
    }

    fn save(self: Work, out: anytype, scene: []const u8, round: u32, tick: u32) !void {
        const d = self.diagnostics;
        const fmt = "{s},{d},{d},{s},{d},{d},{s}" ++
            ",{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}";
        const key = .{ scene, round, tick, @tagName(self.backend), self.generation };
        const fields = key ++ .{ self.submitted, @tagName(d.fallback) };
        const area = .{ d.redrawn_pixels, d.changed_pixels, d.copied_pixels, d.present_pixels };
        const hits = .{ d.scroll_pixels, d.text_rasters, d.new_surfaces, d.active_layers };
        const pool = .{ d.rebuilt_layers, d.surface_bytes, d.surface_peak };
        try write(out.render.?, out.io, fmt, fields ++ area ++ hits ++ pool);
    }
} else void;

pub fn closed(file: Io.File, io: Io, index: usize) !void {
    try write(file, io, "closed,{d},0,{d},{d},{d},{d}", .{
        index, current.calls, current.grown, current.live, current.peak,
    });
    if (current.live != 0) return error.HostAllocationLeak;
    current = .{};
}

const Trace = struct {
    memory: Counter,
    work: Work = undefined,
    phases: [9]u64,
    uploaded: usize,
    staged: usize,
    raster: u64,
    copy: u64,
    hint: u64,
    blurred: i64,
    reused: i64,

    fn record(cv: *zui.Canvas, before: Counter, area: u32, attempts: *const Attempts) Trace {
        var delta = current;
        delta.calls -= before.calls;
        delta.grown -= before.grown;
        if (measured) {
            const d = attempts.total(cv.diagnostics());
            return .{
                .memory = delta,
                .work = Work.collect(cv, d),
                .phases = d.phases,
                .uploaded = d.uploaded_bytes,
                .staged = d.staged_bytes,
                .raster = d.raster_pixels,
                .copy = d.copied_pixels,
                .hint = d.present_pixels,
                .blurred = d.blur_passes,
                .reused = d.cache_hits,
            };
        }
        const target = cv.target;
        const slot = &target.slots[target.slot];
        const size = @as(u64, target.width) * target.height;
        return .{
            .memory = delta,
            .phases = target.laps.ns,
            .uploaded = cv.atlas.textures.uploaded,
            .staged = slot.fed,
            .raster = slot.texels,
            .copy = size,
            .hint = if (target.device.present_regions) area else size,
            .blurred = -1,
            .reused = -1,
        };
    }

    pub fn save(row: Trace, out: anytype, scene: []const u8, round: u32, tick: u32) !void {
        const m = row.memory;
        const header = .{ scene, round, tick, m.calls, m.grown, m.live, m.peak };
        const times = row.phases;
        const suffix = .{
            row.uploaded, row.staged, row.raster, row.copy, row.hint, row.blurred, row.reused,
        };
        const text = "{s},{d},{d}" ++ ",{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}" ++
            ",{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}";
        const a = .{ times[0], times[1], times[2], times[3], times[4] };
        const b = .{ times[5], times[6], times[7], times[8] };
        try write(out.detail.?, out.io, text, header ++ a ++ b ++ suffix);
        if (measured) try row.work.save(out, scene, round, tick);
    }
};

test "count allocations and releases independently from render timing" {
    const old = current;
    defer current = old;
    current = .{};
    const bytes = try tracked.alloc(u8, 34);
    const more = try tracked.realloc(bytes, 73);
    try std.testing.expect(current.live == 73);
    try std.testing.expect(current.peak >= current.live);
    try std.testing.expect(current.calls >= 2);
    tracked.free(more);
    try std.testing.expectEqual(0, current.live);
}

test "count work on retries and keep the accepted presentation" {
    if (!measured) return error.SkipZigTest;
    var attempts: Attempts = .{};
    attempts.prior = .{
        .phases = @splat(2),
        .uploaded_bytes = 61440,
        .staged_bytes = 61440,
        .new_surfaces = 1,
        .surface_peak = 900,
        .active_layers = 5,
        .fallback = .failed,
    };
    attempts.prior = attempts.total(.{ .phases = @splat(3) });
    const d = attempts.total(.{
        .phases = @splat(7),
        .staged_bytes = 64,
        .raster_pixels = 400,
        .redrawn_pixels = 400,
        .changed_pixels = 400,
        .copied_pixels = 500,
        .present_pixels = 400,
        .surface_peak = 700,
        .active_layers = 2,
        .presented = true,
    });
    try std.testing.expectEqual(61440, d.uploaded_bytes);
    try std.testing.expectEqual(61504, d.staged_bytes);
    try std.testing.expectEqual(1, d.new_surfaces);
    try std.testing.expectEqual(900, d.surface_peak);
    try std.testing.expectEqual(2, d.active_layers);
    try std.testing.expectEqual(500, d.copied_pixels);
    try std.testing.expectEqual(400, d.changed_pixels);
    try std.testing.expectEqual(400, d.present_pixels);
    try std.testing.expect(d.presented and d.fallback == .none);
    for (d.phases) |value| try std.testing.expectEqual(12, value);
}
