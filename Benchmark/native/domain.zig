// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const profile = @import("profile.zig");
const Io = std.Io;
const cv_type = zui.Canvas;
const ns = std.time.ns_per_s;
const area = zui.Rect{ .x = 64, .y = 16, .w = 160, .h = 96 };
const source = "topic";
const color = [4]u8;
const black = zui.Color{ 0, 0, 0, 1 };
const live = @hasDecl(zui.Atlas, "setPictureListener") and @hasDecl(zui, "PictureEvent");
const event_type = if (live) zui.PictureEvent else void;
const targeted = live and @hasDecl(event_type, "scenes");
const versioned = @hasDecl(zui.Atlas, "pictureInfo");
const status = @hasDecl(cv_type, "status");
const prepare = @hasDecl(cv_type, "prepare");
const capability = @hasDecl(cv_type, "capabilities");
const limits = @hasDecl(zui.Atlas, "setLimits");

const Listener = struct {
    notified: u32 = 0,
    last: u64 = 0,
    drops: u32 = 0,
    repeated: u32 = 0,
    windows: ?[3]*cv_type = null,
    mismatch: bool = false,

    fn notify(context: *anyopaque, value: event_type) void {
        if (!live) return;
        const self: *Listener = @ptrCast(@alignCast(context));
        if (!std.mem.eql(u8, source, value.key)) return;
        switch (value.kind) {
            .ready => {
                if (value.version <= self.last) self.repeated += 1;
                if (targeted) if (self.windows) |windows| {
                    const expected: u4 = if (self.notified == 0) 0 else 2;
                    if (value.scenes(windows[0]) != expected) self.mismatch = true;
                    if (value.scenes(windows[1]) != expected) self.mismatch = true;
                    if (value.scenes(windows[2]) != 0) self.mismatch = true;
                };
                self.notified += 1;
                self.last = value.version;
            },
            .dropped => self.drops += 1,
        }
    }
};

fn now(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

fn tone(code: u32) color {
    return switch (code % 3) {
        0 => .{ 255, 20, 61, 255 },
        1 => .{ 30, 253, 110, 255 },
        else => .{ 88, 24, 251, 255 },
    };
}

fn publish(cv: *cv_type, code: u32) !void {
    const rows: u32 = if (code % 5 < 3) 30 else 17;
    const data: [71 * 30]color = @splat(tone(code));
    const input = zui.Pixels{
        .width = 71,
        .height = rows,
        .format = .rgba8,
        .mips = false,
        .bytes = std.mem.sliceAsBytes(data[0 .. 71 * rows]),
    };
    switch ((code / 6) % 3) {
        0 => try cv.atlas.picture(source, input),
        1 => try cv.pictureFullRes(source, input, .{}),
        2 => try cv.updateStream(source, input),
        else => unreachable,
    }
    if (versioned) {
        const info = cv.atlas.pictureInfo(source) orelse return error.MissingVersion;
        if (info.size[0] != 71 or info.size[1] != rows) return error.WrongVersionSize;
    }
}

fn render(probe: anytype, round: u32, code: u32, full: bool) !u64 {
    const cv = probe.host.canvas;
    const start = now(probe.out.io);
    const old = profile.start();
    if (cv.pictureUse(source) == null) return error.Unavailable;
    const scene = cv.scene(1);
    scene.diff = false;
    defer scene.diff = true;
    scene.begin();
    scene.item(101, .{ .picture = .{ .key = source, .rect = area } });
    scene.end();
    cv.damage(area);
    probe.id += 1;
    var sample = try probe.submit(.{
        .kind = .stream,
        .tick = code,
        .now_ns = ns + probe.id * 10_000_000,
        .full = full,
        .old = old,
        .start = start,
        .background = black,
    });
    if (code > 0 and !full) {
        if (sample.rectangles == 0 or sample.areas > 170 * 106) return error.ExcessDamage;
    }
    sample.checksum = try probe.read(.stream, code, round);
    try sample.save(probe.out, .stream, round);
    const offset = (52 * cv.size.width + 142) * 4;
    const got = probe.snapshot[offset..][0..4].*;
    const rgba = tone(code);
    const want = color{ rgba[2], rgba[1], rgba[0], 255 };
    if (!std.meta.eql(got, want)) {
        try probe.out.send("mismatch,{d},{d},{any},{any}", .{ round, code, want, got });
        return error.StaleVersion;
    }
    if (capability) {
        const caps = cv.capabilities();
        if (caps.transparent != sample.clear or !caps.readback) return error.BadCapability;
    }
    return sample.checksum;
}

fn ready(probe: anytype) !void {
    const cv = probe.host.canvas;
    if (prepare and status) {
        const started = now(probe.out.io);
        while (true) {
            try probe.host.pump();
            const phase = cv.prepare();
            switch (phase.state) {
                .ready => break,
                .busy, .stale => {},
                else => return error.NotReady,
            }
            if (now(probe.out.io) - started > 2 * ns) return error.NoProgress;
            try Io.sleep(probe.out.io, .fromMilliseconds(1), .awake);
        }
        if (cv.status().state != .ready) return error.Status;
    }
    if (capability) {
        const caps = cv.capabilities();
        const fmt = "caps,{s},{s},{d},{d},{d},{d},{d},{d},{d},{d}";
        try probe.out.send(fmt, .{
            @tagName(caps.backend),         @tagName(caps.present),
            @intFromBool(caps.transparent), @intFromBool(caps.readback),
            @intFromBool(caps.bc7),         @intFromBool(caps.gpu_timing),
            @intFromBool(caps.dma_buf),     @intFromBool(caps.dxgi_shared),
            @intFromBool(caps.iosurface),   @intFromBool(caps.pipeline_cache),
        });
    }
}

fn visibility(probe: anytype, code: u32) !void {
    const cv = probe.host.canvas;
    const has_visibility = @hasDecl(cv_type, "setVisible");
    if (has_visibility and status) {
        cv.setVisible(false);
        cv.damage(area);
        if (cv.status().state != .paused) return error.NotPaused;
        const frame = cv.frame(ns + (probe.id + 1) * 10_000_000, black);
        if (frame.drawn or frame.more) return error.RepeatedWhenHidden;
        cv.setVisible(true);
        try ready(probe);
        _ = try render(probe, 3, code, true);
    }
    cv.detach();
    if (status and cv.status().state != .detached) return error.Status;
    try cv.attach(probe.host.surface);
    try ready(probe);
    _ = try render(probe, 4, code, true);
}

pub fn run(probe: anytype, cfg: anytype) !void {
    const cv = probe.host.canvas;
    const atlas = cv.atlas;
    const Host = @TypeOf(probe.host.*);
    const out = probe.out;
    const complete = live and versioned and status and prepare and capability and limits;
    if (!complete) try out.send("unverified,contract", .{});
    const budget = [2]u64{ 128 << 20, 128 << 20 };
    const before = if (limits) atlas.limits();
    if (limits) {
        atlas.setLimits(budget);
        if (!std.meta.eql(atlas.limits().?, budget)) return error.Budget;
    }
    defer if (limits) atlas.setLimits(before);
    var listener = Listener{};
    if (live) atlas.setPictureListener(.{ .context = &listener, .notify = Listener.notify });
    defer if (live) atlas.setPictureListener(null);
    try ready(probe);
    _ = try cv.tapped();
    defer cv.dropPicture(source);
    var witness = try Host.openWith(cfg.width, cfg.height, false, atlas);
    defer witness.close();
    const blank = witness.canvas;
    const clock = Io.Clock.awake;
    const begin = clock.now(out.io).toNanoseconds();
    while (!blank.frame(ns, black).drawn) {
        if (clock.now(out.io).toNanoseconds() - begin > 2 * ns) return error.NoBackground;
        try witness.pump();
        try Io.sleep(out.io, .fromMilliseconds(1), .awake);
    }
    var second = try Host.openWith(cfg.width, cfg.height, false, atlas);
    var open = true;
    defer if (open) second.close();
    var peer = probe.*;
    peer.host = &second;
    peer.last_ns = 0;
    peer.snapshot = try std.heap.c_allocator.alloc(u8, probe.snapshot.len);
    defer std.heap.c_allocator.free(peer.snapshot);
    _ = try peer.host.canvas.tapped();
    try ready(&peer);
    listener.windows = .{ cv, peer.host.canvas, blank };
    defer listener.windows = null;
    var previous: u64 = 0;
    const count = @max(cfg.frames, 18);
    for (0..count) |idx| {
        const i: u32 = @intCast(idx);
        const one = if (idx % 2 == 0) probe else &peer;
        const two = if (idx % 2 == 0) &peer else probe;
        try publish(one.host.canvas, i);
        const first = try render(one, 0, i, false);
        if (versioned) {
            const info = atlas.pictureInfo(source) orelse return error.MissingVersion;
            if (!info.ready or info.version <= previous) return error.OldVersion;
            previous = info.version;
        }
        const other = try render(two, 1, i, false);
        if (first != other) return error.SplitView;
        try witness.pump();
        const quiet = blank.frame(ns + 10_000_000 * (idx + 1), black);
        if (quiet.drawn or quiet.more) return error.UnrelatedChange;
    }
    if (listener.mismatch) return error.UnrelatedNotification;
    if (targeted) try out.send("scenes,{d},2,2,0", .{count - 1});
    listener.windows = null;
    second.close();
    open = false;
    try finish(probe, &listener, count, previous);
}

fn finish(probe: anytype, listener: *Listener, count: u32, previous: u64) !void {
    const cv = probe.host.canvas;
    try visibility(probe, count - 1);
    cv.dropPicture(source);
    if (versioned and cv.atlas.pictureInfo(source) != null) return error.AfterDrop;
    if (live) {
        if (listener.repeated != 0 or listener.notified != count or
            listener.drops == 0 or listener.last != previous) return error.Notification;
    }
    try probe.out.send("versions,{d},{d},{d},{d}", .{
        count, listener.notified, listener.drops, previous,
    });
}

fn replace(cv: *cv_type, code: u32, num: u32, last: u32, prior: *u64) !void {
    const rows: u32 = if (code % 41 < 30) 30 else 17;
    const actual = if (num == last) code else (code + 1 + num % 2);
    var data: [71 * 30]color = @splat(tone(actual));
    const input = zui.Pixels{
        .width = 71,
        .height = rows,
        .format = .rgba8,
        .mips = false,
        .bytes = std.mem.sliceAsBytes(data[0 .. 71 * rows]),
    };
    if (num == 0 and code % 19 == 0) {
        try cv.pictureFullRes(source, input, .{});
    } else {
        try cv.updateStream(source, input);
    }
    @memset(&data, .{ 0, 0, 0, 0 });
    if (versioned) {
        const info = cv.atlas.pictureInfo(source) orelse return error.MissingVersion;
        if (info.size[0] != 71 or info.size[1] != rows) return error.WrongVersionSize;
        if (info.ready or info.version <= prior.*) return error.PendingVersion;
        prior.* = info.version;
    }
}

pub fn burst(probe: anytype, cfg: anytype) !void {
    const cv = probe.host.canvas;
    const atlas = cv.atlas;
    if (!live or !versioned) try probe.out.send("unverified,burst-versions", .{});
    var listener = Listener{};
    if (live) atlas.setPictureListener(.{ .context = &listener, .notify = Listener.notify });
    defer if (live) atlas.setPictureListener(null);
    try ready(probe);
    _ = try cv.tapped();
    defer cv.dropPicture(source);
    var version: u64 = 0;
    var total: usize = 0;
    const count = @max(cfg.frames, 43);
    for (0..count) |i| {
        try probe.host.pump();
        const code: u32 = @intCast(i);
        if (i % 53 == 51) cv.dropPicture(source);
        const last = (code + 1) % 7;
        for (0..last + 1) |n| {
            try replace(cv, code, @intCast(n), last, &version);
            total += 1;
        }
        _ = try render(probe, 0, code, false);
        if (versioned) {
            const info = atlas.pictureInfo(source) orelse return error.MissingVersion;
            if (!info.ready or info.version != version) return error.WrongVersion;
        }
        if (live) {
            if (listener.last != version or listener.notified != i + 1) return error.Intermediate;
        }
    }
    cv.dropPicture(source);
    if (versioned and atlas.pictureInfo(source) != null) return error.AfterDrop;
    if (live and listener.drops == 0) return error.Notification;
    try probe.out.send("burst,{d},{d},{d},{d},{d}", .{
        count, total, version, listener.notified, listener.drops,
    });
}
