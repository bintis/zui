// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const options = @import("options");
const capture = @import("capture.zig");
const active = zui.features.active;
const Io = std.Io;
const ns = std.time.ns_per_s;

fn clock(io: Io) i96 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

fn box(s: *zui.Scene, tag: u32, x: f32, color: zui.Color) void {
    s.item(tag, .{ .box = .{
        .rect = .{ .x = x, .y = 24, .w = 96, .h = 112 },
        .fill = .{ .color = color },
        .radii = @splat(12),
    } });
}

fn draw(cv: *zui.Canvas, t: u32) !void {
    const s = cv.scene(0);
    s.begin();
    box(s, 1, 8, if (t & 1 == 0) .{ 1, 0, 0, 1 } else .{ 0, 1, 0, 1 });
    box(s, 2, 122, .{ 0, 0, 1, 1 });
    box(s, 3, 240, .{ 0, 1, 1, 1 });
    s.end();
    const front = cv.scene(3);
    front.begin();
    if (active.glass) {
        const g = zui.Glass{
            .source = .frost,
            .blur = 12,
            .tint = .{ 0.1, 0.2, 0.4, 0.5 },
        };
        const panel = zui.Rect{ .x = 140, .y = 30, .w = 84, .h = 107 };
        front.push(5, .{ .clip = .{ .rect = panel, .radius = 7 }, .glass = &g });
        front.pop();
    }
    if (active.theme_wave) {
        const wave = zui.ThemeWave{
            .center = .{ 270, 55 },
            .radius = 43,
            .feather = 9,
        };
        const area = zui.Rect{ .x = 242, .y = 30, .w = 83, .h = 106 };
        front.push(6, .{ .clip = .{ .rect = area }, .theme_wave = &wave });
        box(front, 7, 245, .{ 1, 0, 1, 1 });
        front.pop();
    }
    if (active.surfaces) {
        if (cv.pictureUse("small") == null) return error.Unusable;
        front.item(8, .{ .picture = .{
            .key = "small",
            .rect = .{ .x = 360, .y = 15, .w = 104, .h = 91 },
        } });
    }
    front.end();
}

fn submit(host: anytype, io: Io, time: u64) !zui.Frame {
    const started = clock(io);
    while (true) {
        try host.pump();
        const row = host.canvas.frame(time, .{ 0, 0, 0, 0 });
        if (row.drawn) return row;
        if (!row.more or clock(io) - started > 5 * ns) return error.FailedFrame;
        try Io.sleep(io, .fromMicroseconds(500), .awake);
    }
}

fn read(host: anytype, io: Io, pixels: []u8, full: bool) !void {
    const started = clock(io);
    while (clock(io) - started < 5 * ns) {
        if (try host.canvas.tapped()) |tap| {
            const size = host.size;
            try capture.replay(pixels, size.width, size.height, tap, full);
            return;
        }
        try host.pump();
        try Io.sleep(io, .fromMicroseconds(500), .awake);
    }
    return error.NoPixels;
}

pub fn run(host: anytype, out: anytype) !void {
    const cv = host.canvas;
    const io = out.io;
    const size = host.size;
    const bytes = try std.heap.c_allocator.alloc(u8, size.width * size.height * 4);
    defer std.heap.c_allocator.free(bytes);
    const data: [33 * 17 * 4]u8 = @splat(255);
    try out.send("features,{d},{d},{d},{d}", .{
        @intFromBool(active.glass),
        @intFromBool(active.theme_wave),
        @intFromBool(active.surfaces),
        @intFromBool(active.external_import),
    });
    if (try cv.tapped() != null) return error.StaleTap;
    try cv.pictureFullRes("small", .{
        .width = 33,
        .height = 17,
        .format = .rgba8,
        .bytes = &data,
    }, .{});
    defer cv.dropPicture("small");
    if ((cv.atlas.pictureSize("small") != null) != active.surfaces) return error.Surface;
    if (comptime active.glass or active.theme_wave) try cv.warmGlass(true);
    if (comptime options.check_import or !active.external_import) {
        const bad = zui.ExternalTexture{
            .width = 1,
            .height = 1,
            .handle = .{ .dma_buf = .{ .fd = -1, .stride = 4 } },
        };
        if (cv.importExternal("failed", bad)) |_| {
            return error.BadInput;
        } else |failure| {
            if (failure != error.Unsupported) return failure;
        }
        if (cv.atlas.pictureSize("failed") != null) return error.VisibleImport;
    } else {
        try out.send("unverified,importExternal", .{});
    }
    for (0..6) |i| {
        try draw(cv, @intCast(i));
        const frame = try submit(host, io, ns + i * 8_333_333);
        const copied = frame.rects.len;
        try read(host, io, bytes, i == 0);
        const spot = (size.width * 60 + 36) * 4;
        const color: [4]u8 = if (i & 1 == 0) .{ 0, 0, 255, 255 } else .{ 0, 255, 0, 255 };
        if (!std.mem.eql(u8, bytes[spot..][0..4], &color)) return error.BasicDraw;
        const right = (size.width * 60 + 394) * 4;
        const white = [_]u8{ 255, 255, 255, 255 };
        if (std.mem.eql(u8, bytes[right..][0..4], &white) != active.surfaces) {
            return error.UnexpectedPicture;
        }
        const hash = std.hash.Wyhash.hash(0, bytes);
        const m = cv.memory();
        try out.send("render,{d},{d},{d},{d},{d},{d},{d},{d},{x}", .{
            i,         frame.instances,           frame.draws, copied, m.layers, m.pictures,
            m.records, @intFromBool(frame.clear), hash,
        });
        if (!active.glass and !active.theme_wave and m.layers != 0) return error.ExtraLayer;
        if (!active.surfaces and m.pictures != 0) return error.ExtraImage;
    }
}

pub fn pause(host: anytype, out: anytype) !void {
    const cv = host.canvas;
    const size = host.size;
    drawInitial(cv);
    const before = try submit(host, out.io, ns);
    var hidden = size;
    hidden.width = 0;
    hidden.height = 0;
    try host.resize(hidden);
    cv.damage(.{ .w = 66, .h = 44 });
    const paused = cv.frame(2 * ns, .{ 0, 0, 0, 1 });
    try out.send("paused,{d},{d},{d}", .{
        @intFromBool(before.drawn), @intFromBool(paused.drawn), @intFromBool(paused.more),
    });
    try host.resize(size);
    const after = try submit(host, out.io, 3 * ns);
    if (after.rects.len != 0) return error.ResumeDamage;
    cv.detach();
    cv.damage(.{ .w = 155, .h = 102 });
    if (cv.frame(4 * ns, .{ 0, 0, 0, 1 }).drawn) return error.Detached;
    try cv.attach(host.surface);
    const fresh = try submit(host, out.io, 5 * ns);
    if (fresh.rects.len != 0) return error.ReattachDamage;
    try out.send("resume,{d},{d}", .{ after.instances, fresh.instances });
    if (paused.drawn) return error.MinimizedDraw;
}

fn drawInitial(cv: *zui.Canvas) void {
    const s = cv.scene(0);
    s.begin();
    box(s, 1, 8, .{ 1, 1, 1, 1 });
    s.end();
}
