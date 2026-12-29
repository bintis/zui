// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const Mode = @import("scene.zig").Case;
const profile = @import("profile.zig");
const Io = std.Io;
const Rect = zui.Rect;
const Scene = zui.Scene;
const cv_type = zui.Canvas;
const ink = zui.Color{ 0.94, 0.94, 0.96, 1 };
const edge = zui.Color{ 0.13, 0.5, 0.84, 1 };
const alt = zui.Color{ 0.65, 0.09, 0.15, 1 };
const dark = zui.Color{ 0.05, 0.09, 0.15, 1 };
const view = rect(64, 40, 320, 192);
const area = rect(124, 74, 176, 112);

fn f(value: anytype) f32 {
    return @floatFromInt(value);
}

fn rect(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn box(s: *Scene, tag: u32, r: Rect, color: zui.Color) void {
    s.item(tag, .{ .box = .{ .rect = r, .fill = .{ .color = color } } });
}

fn reset(cv: *cv_type) void {
    for (0..4) |i| {
        const s = cv.scene(@intCast(i));
        s.begin();
        s.end();
    }
}

fn travel(t: u32) f32 {
    return switch (t % 126) {
        0...47 => f(t % 126) * 8,
        48...89 => f(94 - t % 126) * 8,
        90...93 => f(t % 126 - 90) * 480,
        94...100 => f(t % 126 - 94) * 3.25 + 0.125,
        else => f(126 - t % 126) * 4,
    };
}

fn scroll(cv: *cv_type, page: u32, tick: u32) !void {
    const t = tick % 126;
    const y = travel(t);
    const start: u32 = @intFromFloat(@floor(y / 32));
    const show = t >= 33 and t < 61;
    const far = t >= 65 and t < 77;
    const edit = t == 33 or t == 61;
    const chip = rect(244, view.y + 32 * 10 - y + 6, 74, 18);
    const edge_row = rect(108, view.y + 32 * 10 - y + 7, 24, 15);
    if (t == 31) {
        const photo: [24 * 15][4]u8 = @splat(.{ 254, 154, 79, 255 });
        try cv.atlas.picture("late", .{
            .width = 24,
            .height = 15,
            .format = .rgba8,
            .bytes = std.mem.sliceAsBytes(&photo),
        });
    }
    const ready = t >= 31 and cv.pictureUse("late") != null;
    const s = cv.scene(1);
    s.begin();
    s.push(14, .{ .clip = .{ .rect = view } });
    box(s, 15, view, dark);
    for (start..start + 7) |index| {
        const id: u32 = @intCast(index);
        const top = view.y + f(id) * 32 - y;
        const stripe = if (id % 2 == 0) edge else alt;
        box(s, 100 + id, rect(view.x + 4, top + 1, 8, 30), stripe);
        const text = zui.Quad{
            .dest = rect(144 + f(id % 5), top + 8, 32, 16),
            .source = rect(1, 1, 32, 16),
        };
        s.item(200 + id, .{ .glyphs = .{ .page = page, .quads = &.{text}, .color = ink } });
        box(s, 300 + id, rect(194, top + 11, 16 + f(id % 24), 8), edge);
        if (id == 10) {
            box(s, 500, chip, if (show) alt else ink);
            if (ready) s.item(501, .{ .picture = .{ .key = "late", .rect = edge_row } });
        }
    }
    if (far) {
        const region = rect(306, 56, 32, 153);
        s.push(41, .{ .clip = .{ .rect = region, .radius = 7 } });
        box(s, 42, rect(318, 40 - y, 14, 690), edge);
        s.pop();
    }
    s.pop();
    s.end();
    const top = cv.scene(3);
    top.begin();
    box(top, 44, rect(64, 16, 320, 18), edge);
    box(top, 45, rect(396, 41 + @mod(y, 155), 7, 32), alt);
    if (t >= 52 and t < 59) {
        box(top, 46, rect(110, 87, 243, 89), .{ 1, 1, 1, 0.46 });
    }
    top.end();
    if (t == 0) cv.dropPicture("late");
    if (comptime @hasDecl(cv_type, "scroll")) {
        const patches = [_]Rect{ chip, edge_row };
        const changed: []const Rect = if (edit)
            patches[0..1]
        else if (t == 31)
            patches[1..]
        else
            &.{};
        if (!far) cv.scroll(.{
            .scene = 1,
            .tag = 14,
            .viewport = view,
            .offset_y = y,
            .version = if (t < 81) 1 else 2,
            .edits = changed,
        });
    }
}

fn glass(cv: *cv_type, tick: u32) void {
    const t = tick % 126;
    const back = cv.scene(0);
    if (t == 0 or (t >= 26 and t <= 54) or t == 90 or t == 91) {
        back.begin();
        box(back, 7, rect(10, 12, 423, 222), dark);
        for (0..24) |i| {
            const x = 11 + f(i) * 17;
            const tint = if (i % 2 == 1) alt else edge;
            box(back, 100 + @as(u32, @intCast(i)), rect(x, 31, 8, 163), tint);
        }
        const step = if (t >= 26 and t <= 54) f(t - 26) * 8 else 0;
        box(back, 1, rect(114 + step, 52, 4, 138), ink);
        if (t == 90) box(back, 2, rect(408, 104, 14, 22), ink);
        back.end();
    }
    const s = cv.scene(2);
    s.begin();
    var pane = area;
    if (t >= 80 and t < 84) pane.x += 1.5 * f(t - 79);
    const amount = f(t % 19) / 19;
    const g = zui.Glass{
        .source = .blur,
        .blur = if (t >= 62 and t < 68) 20 else 12,
        .light = amount,
        .tint = .{ 0.05, 0.26, 0.38, 0.35 + 0.11 * amount },
        .radii = @splat(8),
        .press = .{ 0.3, 0.4, 0.5, amount },
        .edge = if (t >= 94 and t < 97) .clamp else .open,
    };
    s.push(457, .{ .clip = .{ .rect = pane, .radius = 8 }, .glass = &g });
    box(s, 458, rect(142, 124, 35 + f(t % 41), 13), ink);
    s.pop();
    s.end();
}

fn frame(probe: anytype, which: Mode, t: u32, full: bool, i: u32) !void {
    const cv = probe.host.canvas;
    try probe.host.pump();
    const old = profile.start();
    const start: u64 = @intCast(Io.Clock.awake.now(probe.out.io).toNanoseconds());
    if (t == 0) reset(cv);
    if (which == .scroll) {
        try scroll(cv, probe.fixture.mono, t);
    } else {
        glass(cv, t);
    }
    probe.id += 1;
    var sample = try probe.submit(.{
        .kind = which,
        .tick = t,
        .full = full,
        .now_ns = std.time.ns_per_s + probe.id * 8_333_333,
        .old = old,
        .start = start,
        .background = dark,
    });
    sample.checksum = try probe.read(which, t, i);
    try sample.save(probe.out, which, i);
}

pub fn disable(cv: *cv_type) void {
    if (comptime @hasDecl(cv_type, "setOptimizations")) {
        var config = zui.Optimizations{ .partial_copy = false, .scroll = false, .glass = false };
        if (@hasField(zui.Optimizations, "retained_raster")) config.retained_raster = false;
        cv.setOptimizations(config);
    }
}

pub fn run(probe: anytype, cfg: anytype, full: bool) !void {
    const cv = probe.host.canvas;
    const scales = [_]f32{ 1, 1.25, 1.5, 2 };
    if (cfg.width < 960 or cfg.rounds > scales.len) return error.WrongSize;
    defer cv.dropPicture("late");
    for (scales[0..cfg.rounds], 0..) |scale, idx| {
        var size = probe.host.size;
        size.scale = scale;
        if (cv.size.scale != scale) try probe.host.resize(size);
        const i: u32 = @intCast(idx);
        try probe.out.send("scale,{d},{d}", .{ i, scale });
        for ([_]Mode{ .scroll, .glass }) |key| {
            if (cfg.only) |only| if (key != only) continue;
            for (0..cfg.frames + 1) |tick| try frame(probe, key, @intCast(tick), full, i);
            try probe.memory(@tagName(key), i);
        }
    }
    try probe.memory("end", 0);
}
