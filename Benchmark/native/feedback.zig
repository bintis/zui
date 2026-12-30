// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("timestamp");
const linux = std.os.linux;
const Io = std.Io;
const Registry = c.struct_wl_registry;
const Presentation = c.struct_wp_presentation;
const Object = c.struct_wp_presentation_feedback;
const Display = c.struct_wl_display;
const ns = std.time.ns_per_s;

const Source = struct {
    display: *Display,
    registry: ?*Registry = null,
    wp: ?*Presentation = null,
    clock_id: ?linux.clockid_t = null,

    const globals = c.struct_wl_registry_listener{ .global = add, .global_remove = remove };
    const listener = c.struct_wp_presentation_listener{ .clock_id = clock };

    fn add(
        data: ?*anyopaque,
        registry: ?*Registry,
        key: u32,
        name: [*c]const u8,
        version: u32,
    ) callconv(.c) void {
        const self: *Source = @ptrCast(@alignCast(data.?));
        if (version == 0 or self.wp != null) return;
        if (!std.mem.eql(u8, std.mem.span(name), "wp_presentation")) return;
        const iface = &c.wp_presentation_interface;
        self.wp = @ptrCast(c.wl_registry_bind(registry, key, iface, 1));
        if (self.wp != null) _ = c.wp_presentation_add_listener(self.wp, &listener, self);
    }

    fn remove(_: ?*anyopaque, _: ?*Registry, _: u32) callconv(.c) void {}

    fn clock(data: ?*anyopaque, _: ?*Presentation, id: u32) callconv(.c) void {
        const self: *Source = @ptrCast(@alignCast(data.?));
        self.clock_id = switch (id) {
            1 => .MONOTONIC,
            4 => .MONOTONIC_RAW,
            7 => .BOOTTIME,
            else => null,
        };
    }

    fn open(self: *Source) !void {
        self.registry = c.wl_display_get_registry(self.display) orelse return error.NoRegistry;
        if (c.wl_registry_add_listener(self.registry, &globals, self) != 0) return error.Registry;
        for (0..2) |_| {
            if (c.wl_display_roundtrip(self.display) < 0) return error.Wayland;
        }
        if (self.wp == null) return error.NoPresentation;
        if (self.clock_id == null) return error.UnsupportedClock;
    }

    fn close(self: *Source) void {
        if (self.wp) |wp| c.wp_presentation_destroy(wp);
        if (self.registry) |reg| c.wl_registry_destroy(reg);
    }

    fn dispatch(self: *Source) !void {
        const dsp = self.display;
        while (c.wl_display_prepare_read(dsp) != 0) {
            if (c.wl_display_dispatch_pending(dsp) < 0) return error.Wayland;
        }
        _ = c.wl_display_flush(dsp);
        var fd = [_]linux.pollfd{.{
            .fd = c.wl_display_get_fd(dsp),
            .events = linux.POLL.IN,
            .revents = 0,
        }};
        if (linux.poll(&fd, 1, 0) == 1 and fd[0].revents & linux.POLL.IN != 0) {
            if (c.wl_display_read_events(dsp) < 0) return error.Disconnected;
        } else {
            c.wl_display_cancel_read(dsp);
        }
        if (c.wl_display_dispatch_pending(dsp) < 0) return error.Wayland;
    }

    fn now(self: *Source) !u64 {
        var ts: linux.timespec = undefined;
        if (linux.clock_gettime(self.clock_id.?, &ts) != 0) return error.Clock;
        return @as(u64, @intCast(ts.sec)) * ns + @as(u64, @intCast(ts.nsec));
    }
};

const Item = struct {
    token: ?*Object = null,
    state: enum { missing, presented, discarded } = .missing,
    due: u64 = 0,
    started: u64 = 0,
    submitted: u64 = 0,
    shown: u64 = 0,
    refresh: u32 = 0,
    sequence: u64 = 0,
    flags: u32 = 0,
    retries: u32 = 0,

    const listener = c.struct_wp_presentation_feedback_listener{
        .sync_output = output,
        .presented = presented,
        .discarded = discarded,
    };

    fn output(_: ?*anyopaque, _: ?*Object, _: ?*c.struct_wl_output) callconv(.c) void {}

    fn presented(
        data: ?*anyopaque,
        _: ?*Object,
        sec_hi: u32,
        sec_lo: u32,
        nsec: u32,
        refresh: u32,
        seq_hi: u32,
        seq_lo: u32,
        flags: u32,
    ) callconv(.c) void {
        const self: *Item = @ptrCast(@alignCast(data.?));
        self.state = .presented;
        self.shown = ((@as(u64, sec_hi) << 32) | sec_lo) * ns + nsec;
        self.refresh = refresh;
        self.sequence = (@as(u64, seq_hi) << 32) | seq_lo;
        self.flags = flags;
        self.clear();
    }

    fn discarded(data: ?*anyopaque, _: ?*Object) callconv(.c) void {
        const self: *Item = @ptrCast(@alignCast(data.?));
        self.state = .discarded;
        self.clear();
    }

    fn clear(self: *Item) void {
        if (self.token) |p| c.wp_presentation_feedback_destroy(p);
        self.token = null;
    }

    fn request(self: *Item, src: *Source, surface: *anyopaque) !void {
        self.token = c.wp_presentation_feedback(src.wp, @ptrCast(surface)) orelse
            return error.NoFeedback;
        if (c.wp_presentation_feedback_add_listener(self.token, &listener, self) != 0) {
            return error.Listener;
        }
    }
};

fn pace(src: *Source, io: Io, deadline: u64) !void {
    const stamp = try src.now();
    if (stamp < deadline) try Io.sleep(io, .fromNanoseconds(deadline - stamp), .awake);
    try src.dispatch();
}

pub fn run(probe: anytype, cfg: anytype) !void {
    const kind = cfg.only orelse return error.ExpectedCase;
    if (kind == .fixed or cfg.duration == 0) return error.ExpectedMotion;
    const count = cfg.duration * cfg.hz;
    if (count > 1_000_000) return error.TooManyRequests;
    const host = probe.host;
    const out = probe.out;
    var source = Source{ .display = @ptrCast(host.surface.display) };
    defer source.close();
    try source.open();
    try out.send("presentation,{s},{d},{d}", .{
        @tagName(kind), @backingInt(source.clock_id.?), count,
    });
    const alloc = std.heap.c_allocator;
    const items = try alloc.alloc(Item, count);
    defer alloc.free(items);
    for (0..cfg.rounds) |round| {
        @memset(items, .{});
        defer for (items) |*it| it.clear();
        _ = try probe.record(kind, 0, true);
        const warm = try source.now();
        var tick: u32 = 1;
        while (tick <= cfg.warm * cfg.hz) : (tick += 1) {
            try pace(&source, out.io, warm + @as(u64, tick) * ns / cfg.hz);
            _ = try probe.record(kind, tick, false);
        }
        const start = try source.now();
        for (items, 1..) |*it, i| {
            it.due = start + i * ns / cfg.hz;
            try pace(&source, out.io, it.due);
            try it.request(&source, host.surface.window);
            it.started = try source.now();
            const sample = try probe.record(kind, tick, false);
            it.submitted = try source.now();
            it.retries = sample.retries;
            tick += 1;
        }
        const limit = try source.now() + 2 * ns;
        while (try source.now() < limit) {
            try source.dispatch();
            for (items) |*it| {
                if (it.token != null) break;
            } else break;
            try Io.sleep(out.io, .fromMilliseconds(1), .awake);
        }
        for (items, 1..) |*it, i| {
            const fmt = "timeline,{d},{d},{s},{d},{d},{d},{d},{d},{d},{d},{d}";
            try out.send(fmt, .{
                round,    i,          @tagName(it.state), it.due,   it.started, it.submitted,
                it.shown, it.refresh, it.sequence,        it.flags, it.retries,
            });
        }
    }
}
