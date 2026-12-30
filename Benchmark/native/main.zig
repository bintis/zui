// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const scenarios = @import("scene.zig");
const options = @import("options");
const capture = @import("capture.zig");
const audit = @import("audit.zig");
const dxgi = builtin.os.tag == .windows and options.native_renderer;
pub const zui_dxgi_probe = if (dxgi and options.read_window) @import("dxgi_probe.zig") else void;
const Witness = if (dxgi) zui_dxgi_probe else @import("window_probe.zig");
const Proof = if (options.read_window) Witness.Proof else void;
const profile = @import("profile.zig");
const variants = @import("variants.zig");
const Host = switch (builtin.os.tag) {
    .windows => @import("windows.zig").Host,
    .macos => @import("macos.zig").Host,
    .linux => @import("wayland.zig").Host,
    else => @compileError("Desktop host required"),
};
pub const zui_native_renderer = options.native_renderer;
pub const zui_features = zui.Features{
    .glass = options.glass,
    .surfaces = options.surfaces,
    .external_import = options.external,
    .theme_wave = options.wave,
};
pub const std_options: std.Options = .{ .log_level = .warn };
const Io = std.Io;
const ns = std.time.ns_per_s;
const sec: u64 = ns;
const Mode = enum {
    quick,
    timed,
    verify,
    reference,
    idle,
    lifecycle,
    soak,
    reopen,
    shared,
    pressure,
    dmabuf,
    dxgi,
    kmt,
    keyed,
    iosurface,
    board,
    board_full,
    transfer,
    exhaustion,
    features,
    pause,
    signals,
    timeline,
    gpu,
    stages,
    residency,
    domain,
    burst,
    reuse,
    reuse_full,
    migration,
    migration_full,
};
const Case = scenarios.Case;

fn clock(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

const Output = struct {
    io: Io,
    file: Io.File,
    detail: ?Io.File,
    render: ?Io.File,
    path: []const u8,

    pub fn send(self: Output, comptime format: []const u8, args: anytype) !void {
        var buf: [1024]u8 = undefined;
        const row = try std.fmt.bufPrint(&buf, format ++ "\n", args);
        try self.file.writeStreamingAll(self.io, row);
    }
};

const Sample = struct {
    tick: u32,
    input: u64,
    encode: u64,
    submit: u64,
    end: u64,
    gpu: u64,
    areas: u32,
    rectangles: usize,
    instances: u32,
    draws: u32,
    retries: u32,
    more: bool,
    clear: bool,
    late: u64 = 0,
    checksum: u64 = 0,
    trace: profile.Row,

    pub fn save(s: Sample, out: Output, kind: Case, round: u32) !void {
        if (profile.enabled) try s.trace.save(out, @tagName(kind), round, s.tick);
        const fmt = "frame,{s},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{x}";
        try out.send(fmt, .{
            @tagName(kind), round,                s.tick,                s.input,
            s.encode,       s.submit,             s.end - s.input,       s.gpu,
            s.areas,        s.rectangles,         s.instances,           s.draws,
            s.retries,      @intFromBool(s.more), @intFromBool(s.clear), s.late,
            s.checksum,
        });
    }
};

const Probe = struct {
    host: *Host,
    fixture: *scenarios.Fixture,
    out: Output,
    id: u64 = 0,
    reference: bool = false,
    snapshot: []u8,
    last_ns: u64 = 0,
    dump: ?capture.Capture = null,

    pub fn record(self: *Probe, kind: Case, tick: u32, full: bool) !Sample {
        const io = self.out.io;
        const cv = self.host.canvas;
        try self.host.pump();
        self.id += 1;
        const now_ns = ns + self.id * 8_333_333;
        const old = profile.start();
        const start = clock(io);
        try self.fixture.build(cv, kind, tick);
        if (kind == .layers and tick % 60 == 0) {
            try cv.scene(3).animate(51, .{
                .property = .translation,
                .to = .{ 9, 7 },
                .from = .{ 0, 0 },
                .duration_ms = 225,
                .curve = .{ .cubic = .{ 0.3, 0.1, 0.6, 1 } },
                .repeat = 2,
                .alternate = true,
            }, now_ns);
        }
        return self.submit(.{
            .kind = kind,
            .tick = tick,
            .full = full,
            .now_ns = now_ns,
            .old = old,
            .start = start,
            .background = scenarios.background,
        });
    }

    const Input = struct {
        kind: Case,
        tick: u32,
        full: bool,
        now_ns: u64,
        old: profile.Point,
        start: u64,
        background: zui.Color,
    };

    pub fn submit(self: *Probe, input: Input) !Sample {
        const io = self.out.io;
        const cv = self.host.canvas;
        const kind = input.kind;
        const tick = input.tick;
        const old = input.old;
        const start = input.start;
        if (tick == 0 or input.full) {
            const w: f32 = @floatFromInt(self.host.size.width);
            const h: f32 = @floatFromInt(self.host.size.height);
            cv.damage(.{ .w = w / self.host.size.scale, .h = h / self.host.size.scale });
        }
        const ready = clock(io);
        var before = ready;
        var elapsed: u64 = 0;
        var retries: u32 = 0;
        var attempts: profile.Attempts = .{};
        while (true) {
            const frame = cv.frame(input.now_ns, input.background);
            const done = clock(io);
            elapsed += done - before;
            if (frame.drawn) {
                var area: u32 = 0;
                for (frame.rects) |box| area += box.w * box.h;
                if (frame.rects.len == 0) area = cv.size.width * cv.size.height;
                return .{
                    .tick = tick,
                    .input = start,
                    .encode = ready - start,
                    .submit = elapsed,
                    .end = done,
                    .gpu = cv.gpuTime(),
                    .areas = area,
                    .trace = attempts.stop(cv, old, area),
                    .rectangles = frame.rects.len,
                    .instances = frame.instances,
                    .draws = frame.draws,
                    .retries = retries,
                    .more = frame.more,
                    .clear = frame.clear,
                };
            }
            if (done - start > 5 * ns or !frame.more) {
                try self.out.send("blocked,{s},{d},{d},{}", .{
                    @tagName(kind), tick, retries, frame.more,
                });
                return error.NoFrame;
            }
            attempts.retry(cv);
            retries += 1;
            try self.host.pump();
            try self.delay(250_000);
            before = clock(io);
        }
    }

    pub fn read(self: *Probe, kind: Case, tick: u32, round: u32) !u64 {
        if (@hasDecl(zui.Canvas, "diagnostics") and self.reference) {
            const info = self.host.canvas.diagnostics();
            if (info.cache_hits != 0 or info.scroll_pixels != 0) return error.ReferenceReused;
        }
        const io = self.out.io;
        const start = clock(io);
        const width = self.host.size.width;
        const height = self.host.size.height;
        while (clock(io) - start <= 5 * ns) {
            if (try self.host.canvas.tapped()) |tap| {
                if (tap.ns == 0 or tap.ns < self.last_ns) return error.BadTimestamp;
                const full = tick == 0 or self.last_ns == 0;
                self.last_ns = tap.ns;
                try capture.replay(self.snapshot, width, height, tap, full);
                if (self.dump) |file| try file.save(kind, tick, round, tap.rects, self.snapshot);
                if (options.read_window) {
                    try Proof.confirm(@tagName(kind), round, tick, self.snapshot);
                }
                return std.hash.Wyhash.hash(0, self.snapshot);
            }
            try self.host.pump();
            try self.delay(500_000);
        }
        return error.MissingTap;
    }

    pub fn memory(self: *Probe, name: []const u8, round: u32) !void {
        const m = self.host.canvas.memory();
        try self.out.send("memory,{s},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}", .{
            name,     round,    m.swapchain, m.images,  m.canvas, m.pictures, m.glyphs, m.paths,
            m.chunks, m.layers, m.records,   m.staging, m.taps,
        });
    }

    fn delay(self: *Probe, duration_ns: u64) !void {
        if (options.precise_wake) return self.host.delay(duration_ns);
        try Io.sleep(self.out.io, .fromNanoseconds(duration_ns), .awake);
    }

    pub fn pace(self: *Probe, start: u64, index: u32, hz: u32) !u64 {
        const io = self.out.io;
        const deadline = start + @as(u64, index) * ns / hz;
        const now = clock(io);
        if (now < deadline) try self.delay(deadline - now);
        return deadline;
    }

    fn testCase(self: *Probe, kind: Case, round: u32, cfg: Config) !void {
        const io = self.out.io;
        const timed = cfg.mode == .timed or cfg.mode == .soak;
        const compare = cfg.mode == .verify or cfg.mode == .reference;
        const first = try self.record(kind, 0, true);
        var settled = first;
        if (compare) settled.checksum = try self.read(kind, 0, round);
        try settled.save(self.out, kind, round);
        if (kind == .fixed) {
            if (compare) return;
            const start = clock(io);
            var drawn: u32 = 0;
            var more: u32 = 0;
            const seconds = if (cfg.mode == .idle) cfg.duration else 0;
            var calls: u32 = 0;
            while (calls < 10 or clock(io) - start < seconds * sec) {
                try self.host.pump();
                const stamp = ns + self.id * 8_333_333;
                const frame = self.host.canvas.frame(stamp, scenarios.background);
                drawn += @intFromBool(frame.drawn);
                more += @intFromBool(frame.more);
                calls += 1;
                if (seconds != 0) try Io.sleep(io, .fromMilliseconds(200), .awake);
            }
            try self.out.send("idle,{d},{d},{d},{d},{d}", .{
                round, calls, drawn, more, clock(io) - start,
            });
            try self.memory("fixed", round);
            if (drawn != 0 or more != 0) return error.IdleWork;
            return;
        }
        var tick: u32 = 1;
        const warm = clock(io);
        if (timed) {
            while (tick <= cfg.warm * cfg.hz) : (tick += 1) {
                _ = try self.pace(warm, tick - 1, cfg.hz);
                _ = try self.record(kind, tick, false);
            }
        }
        const steps: u32 = if (timed) @intCast(cfg.duration * cfg.hz) else cfg.frames;
        const wanted = if (cfg.mode == .soak) steps / 60 + 1 else steps;
        const samples = try std.heap.c_allocator.alloc(Sample, wanted);
        defer std.heap.c_allocator.free(samples);
        var count: usize = 0;
        const start = clock(io);
        for (0..steps) |index| {
            const due = if (timed) try self.pace(start, @intCast(index), cfg.hz) else 0;
            var sample = try self.record(kind, tick, cfg.mode == .reference);
            if (timed) sample.late = sample.input -| due;
            if (compare) sample.checksum = try self.read(kind, tick, round);
            if (cfg.mode != .soak or tick % 60 == 0) {
                samples[count] = sample;
                count += 1;
            }
            if (cfg.mode == .soak and tick % 600 == 0) try self.memory("soak", tick);
            tick += 1;
        }
        const end = clock(io);
        try self.out.send("span,{s},{d},{d},{d},{d}", .{
            @tagName(kind), round, count, end - start, tick,
        });
        try self.memory(@tagName(kind), round);
        for (samples[0..count]) |sample| try sample.save(self.out, kind, round);
    }

    fn lifecycle(self: *Probe) !void {
        const first = self.host.size;
        const cv = self.host.canvas;
        for (0..4) |index| {
            var size = first;
            if (index & 1 == 0) {
                size.width -= 64;
                size.height -= 48;
                size.scale = 1.25;
            }
            try self.host.resize(size);
            const frame = try self.record(.mixed, 0, true);
            try frame.save(self.out, .mixed, @intCast(index));
            cv.detach();
            cv.damage(.{ .w = 80, .h = 80 });
            if (cv.frame(ns + self.id * 8_333_333, scenarios.background).drawn) {
                return error.DetachedFrame;
            }
            try cv.attach(self.host.surface);
            const next = try self.record(.sparse, 0, true);
            if (next.rectangles != 0) return error.Rebind;
            try self.memory("rebind", @intCast(index));
        }
    }
};

const Config = struct {
    mode: Mode,
    width: u32,
    height: u32,
    duration: u64,
    warm: u64,
    rounds: u32,
    visible: bool,
    frames: u32,
    hz: u32,
    only: ?Case,
    dump: ?capture.Capture,
};

fn number(args: anytype, index: usize, fallback: u32) !u32 {
    if (index >= args.len) return fallback;
    return std.fmt.parseInt(u32, args[index], 10);
}

fn run(out: Output, cfg: Config) !void {
    if (cfg.width < 640 or cfg.height < 480 or cfg.width > 8192 or cfg.height > 8192) {
        return error.InvalidExtent;
    }
    if (cfg.hz == 0 or cfg.hz > 1000 or cfg.duration > 7200) return error.BadInterval;
    if (cfg.rounds == 0 or cfg.rounds > 1000 or cfg.warm > 7200) return error.BadInterval;
    if (cfg.frames > 1_000_000) return error.BadInterval;
    const rate = if (options.precise_wake) "rate_waitable" else "rate";
    try out.send(rate ++ ",{d}", .{cfg.hz});
    const start = clock(out.io);
    var host = if (builtin.os.tag == .windows and cfg.mode == .stages)
        try Host.backed(cfg.width, cfg.height, cfg.visible)
    else
        try Host.open(cfg.width, cfg.height, cfg.visible);
    defer host.close();
    const opened = clock(out.io);
    const w = host.size.width;
    const h = host.size.height;
    try out.send("start,{s},{s},{d},{d},{d},{d},{d},{d},{d}", .{
        @tagName(builtin.os.tag), @tagName(cfg.mode), w,
        h,                        opened - start,     cfg.duration,
        cfg.warm,                 cfg.rounds,         @intFromBool(cfg.visible),
    });
    if (w != cfg.width or h != cfg.height) return error.ExtentChanged;
    if (cfg.mode == .signals) {
        if (options.read_window) {
            if (dxgi) return zui_dxgi_probe.run(&host, out);
            return @import("faults.zig").run(&host, out);
        }
        return error.DiagnosticsDisabled;
    }
    const reference = switch (cfg.mode) {
        .reference, .board_full, .migration_full, .reuse_full => true,
        else => false,
    };
    if (reference) @import("reuse.zig").disable(host.canvas);
    if (cfg.mode == .features) return variants.run(&host, out);
    if (cfg.mode == .pause) return variants.pause(&host, out);
    var fixture = try scenarios.Fixture.open(host.canvas);
    defer fixture.close(host.canvas);
    const board = cfg.mode == .board or cfg.mode == .board_full;
    const trial = cfg.mode == .migration or cfg.mode == .migration_full;
    const reading = cfg.mode == .verify or cfg.mode == .reference;
    const reuse = cfg.mode == .reuse or cfg.mode == .reuse_full;
    const compare = reading or board or trial or reuse or cfg.mode == .stages;
    const shared = switch (cfg.mode) {
        .dxgi, .kmt, .keyed, .iosurface => true,
        else => false,
    };
    const inspect = cfg.mode == .shared or cfg.mode == .transfer or cfg.mode == .exhaustion;
    if (options.read_window and !compare and !shared) return error.NotAReadbackMode;
    const proof = if (options.read_window) try Proof.open(host.canvas, out.io, out.path);
    defer if (options.read_window) proof.close();
    const draws = cfg.mode == .domain or cfg.mode == .burst or cfg.mode == .pressure;
    const needs_pixels = compare or draws or inspect or shared;
    const bytes: usize = if (needs_pixels) @as(usize, w) * h * 4 else 0;
    const pixels = try std.heap.c_allocator.alloc(u8, bytes);
    defer std.heap.c_allocator.free(pixels);
    @memset(pixels, 0);
    if (compare or cfg.mode == .shared) _ = try host.canvas.tapped();
    var probe = Probe{ .host = &host, .fixture = &fixture, .out = out, .snapshot = pixels };
    probe.reference = reference;
    probe.dump = cfg.dump;
    switch (cfg.mode) {
        .reuse, .reuse_full => {
            return @import("reuse.zig").run(&probe, cfg, cfg.mode == .reuse_full);
        },
        .burst => return @import("domain.zig").burst(&probe, cfg),
        .domain => return @import("domain.zig").run(&probe, cfg),
        .residency => {
            if (options.heap_study) return @import("residency.zig").run(&probe, cfg);
            return error.DiagnosticsDisabled;
        },
        .stages => return @import("stages.zig").run(&probe, cfg),
        .gpu => {
            if (!options.gpu_samples) return error.DiagnosticsDisabled;
            return @import("gpu_samples.zig").run(&probe, cfg, clock, dxgi);
        },
        .timeline => {
            if (options.present_time) {
                if (dxgi) return @import("dxgi_stats.zig").run(&probe, cfg, clock);
                return @import("feedback.zig").run(&probe, cfg);
            }
            return error.DiagnosticsDisabled;
        },
        .migration, .migration_full => {
            return @import("migration.zig").run(&probe, cfg, cfg.mode == .migration_full);
        },
        .exhaustion => return @import("exhaustion.zig").run(&probe),
        .transfer => return @import("transfer.zig").run(&probe),
        .board, .board_full => return @import("panels.zig").run(&probe, cfg),
        .shared => return audit.openWindows(&probe, cfg),
        .pressure => return audit.pressure(&probe),
        .dmabuf => return audit.exportBuffers(&probe),
        .iosurface => {
            if (builtin.os.tag != .macos or !options.native_renderer) return error.RequiresCA;
            return @import("macos.zig").surfaceTrial(&probe);
        },
        .keyed => return @import("publisher.zig").keyed(&probe),
        .dxgi, .kmt => return @import("publisher.zig").testTexture(&probe, cfg.mode == .dxgi),
        .reopen => {
            const frame = try probe.record(.mixed, 0, true);
            try frame.save(out, .mixed, 0);
            if (frame.rectangles != 0) return error.FirstDamage;
            return probe.memory("opened", 0);
        },
        else => {},
    }
    if (cfg.mode == .lifecycle) {
        for (0..cfg.rounds) |_| try probe.lifecycle();
        return;
    }
    for (0..cfg.rounds) |round| {
        for (std.enums.values(Case)) |kind| {
            if (cfg.mode == .idle and kind != .fixed) continue;
            if (cfg.mode == .soak and kind != (cfg.only orelse .mixed)) continue;
            if (cfg.only) |only| if (only != kind) continue;
            try probe.testCase(kind, @intCast(round), cfg);
        }
    }
    try probe.memory("end", 0);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.ExpectedFileAndMode;
    const io = init.io;
    const file = try Io.Dir.cwd().createFile(io, args[1], .{});
    defer file.close(io);
    const detail = try profile.open(io, args[1]);
    defer if (detail) |log| log.close(io);
    const metrics = try profile.renderer(io, args[1]);
    defer if (metrics) |log| log.close(io);
    const out = Output{
        .io = io,
        .file = file,
        .detail = detail,
        .render = metrics,
        .path = args[1],
    };
    const mode = std.meta.stringToEnum(Mode, args[2]) orelse return error.InvalidMode;
    const only = if (args.len > 9 and !std.mem.eql(u8, args[9], "all"))
        std.meta.stringToEnum(Case, args[9]) orelse return error.InvalidCase
    else
        null;
    const dump: ?capture.Capture = if (args.len > 12) .{
        .prefix = args[12],
        .first = try number(args, 13, 0),
        .last = try number(args, 14, 0),
        .io = io,
    } else null;
    const cfg = Config{
        .mode = mode,
        .width = try number(args, 3, 960),
        .height = try number(args, 4, 540),
        .duration = try number(args, 5, 60),
        .warm = try number(args, 6, 10),
        .rounds = try number(args, 7, 1),
        .visible = try number(args, 8, 0) != 0,
        .frames = try number(args, 10, 48),
        .hz = try number(args, 11, 160),
        .only = only,
        .dump = dump,
    };
    const count = if (mode == .reopen) cfg.rounds else 1;
    if (count == 0 or count > 1000) return error.BadCount;
    for (0..count) |index| {
        const start = clock(io);
        const inspect = options.heap_study and mode == .residency;
        if (inspect) try @import("residency.zig").start(out, cfg.warm != 0);
        run(out, cfg) catch |err| {
            try out.send("fail,{s}", .{@errorName(err)});
            return err;
        };
        if (inspect) try @import("residency.zig").end(out);
        if (detail) |log| try profile.closed(log, io, index);
        if (mode == .reopen) try out.send("closed,{d},{d}", .{ index, clock(io) - start });
    }
    try out.send("done", .{});
}

test {
    _ = @import("gpu_samples.zig");
    _ = @import("dxgi_stats.zig");
    _ = @import("transfer.zig");
    _ = capture;
    _ = profile;
}
