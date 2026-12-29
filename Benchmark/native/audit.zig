// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const bg = @import("scene.zig").background;
const ns = std.time.ns_per_s;
const io_clock = std.Io.Clock.awake;

pub fn openWindows(probe: anytype, cfg: anytype) !void {
    const Host = @TypeOf(probe.host.*);
    const cv = probe.host.canvas;
    _ = try probe.record(.fixed, 0, true);
    const first = try probe.read(.fixed, 0, 0);
    const atlas = cv.atlas;
    for (0..cfg.rounds) |i| {
        var second = try Host.openWith(cfg.width, cfg.height, cfg.visible, atlas);
        defer second.close();
        if (second.canvas == cv or second.canvas.atlas != atlas) return error.SharedDomain;
        if (!std.meta.eql(probe.host.size, second.size)) return error.SharedSize;
        var other = probe.*;
        other.host = &second;
        other.last_ns = 0;
        if (try second.canvas.tapped() != null) return error.StaleTap;
        _ = try other.record(.fixed, 0, true);
        const hash = try other.read(.fixed, 0, @intCast(i));
        if (first != hash) return error.InconsistentWindows;
        _ = try other.record(.fragments, 1, false);
        const changed = try other.read(.fragments, 1, @intCast(i));
        if (hash == changed) return error.UnchangedContent;
        if (cv.frame(ns + probe.id * 8_333_333 + i, bg).drawn) return error.CrossWindowDamage;
        try other.memory("shared", @intCast(i));
    }
    _ = try probe.record(.fixed, 0, true);
    const result = try probe.read(.fixed, 0, 1);
    if (first != result) return error.DamagedAfterClose;
    try probe.out.send("shared,{d},{x},{x}", .{ cfg.rounds, first, result });
}

fn expectSize(size: ?[2]u32, w: u32, h: u32) !void {
    const value = size orelse return error.MissingPicture;
    if (value[0] != w or value[1] != h) return error.WrongSize;
}

pub fn pressure(probe: anytype) !void {
    const cv = probe.host.canvas;
    const atlas = cv.atlas;
    if (cv.memory().taps != 0) return error.EagerReadback;
    _ = try probe.record(.fixed, 0, true);
    if (try cv.tapped() != null) return error.StaleTap;
    for (0..7) |i| _ = try probe.record(.sparse, @intCast(i), i == 0);
    var last: u64 = 0;
    for (0..3) |i| {
        last = try probe.read(.sparse, @intCast(4 + i), 0);
        try probe.out.send("backlog,{d},{x},{d}", .{ 4 + i, last, probe.last_ns });
    }
    if (try cv.tapped() != null) return error.LongQueue;
    _ = try probe.record(.sparse, 6, true);
    const current = try probe.read(.sparse, 6, 1);
    if (current != last) return error.LostChanges;
    try probe.memory("backlog", 0);
    const bytes = try std.heap.c_allocator.alloc(u8, 2049 * 33 * 4);
    defer std.heap.c_allocator.free(bytes);
    @memset(bytes, 255);
    const pixels = zui.Pixels{ .format = .rgba8, .width = 2049, .height = 33, .bytes = bytes };
    try atlas.picture("bigger", pixels);
    errdefer cv.dropPicture("bigger");
    try expectSize(atlas.pictureSize("bigger"), 513, 9);
    try expectSize(cv.pictureUse("bigger"), 513, 9);
    try cv.pictureFullRes("source", pixels, .{});
    errdefer cv.dropPicture("source");
    try expectSize(cv.pictureUse("source"), 2049, 33);
    try cv.updateStream("changing", pixels);
    errdefer cv.dropPicture("changing");
    try expectSize(cv.pictureUse("changing"), 2049, 33);
    var small = pixels;
    small.width = 131;
    small.height = 27;
    for (0..5) |index| {
        @memset(bytes[0 .. small.width * small.height * 4], @intCast(index * 30));
        try cv.updateStream("changing", small);
        try expectSize(cv.pictureUse("changing"), small.width, small.height);
        _ = try probe.record(.stream, @intCast(index), true);
        _ = try probe.read(.stream, @intCast(index), 0);
    }
    const bad = zui.ExternalTexture{
        .width = 0,
        .height = 17,
        .handle = .{ .dma_buf = .{ .fd = -1, .stride = 128 } },
    };
    if (!@import("options").check_import) {
        try probe.out.send("unverified,importExternal", .{});
    } else if (cv.importExternal("changing", bad)) {
        return error.BadExternalAccepted;
    } else |err| {
        try probe.out.send("invalid,{s}", .{@errorName(err)});
        const required = if (zui.features.active.external_import)
            error.InvalidDimensions
        else
            error.Unsupported;
        if (err != required) return err;
    }
    try expectSize(atlas.pictureSize("changing"), 131, 27);
    cv.dropPicture("changing");
    cv.dropPicture("source");
    cv.dropPicture("bigger");
    if (atlas.pictureSize("changing") != null) return error.NotReleased;
    cv.pictureTrim(2 << 20);
    _ = cv.rest();
    try probe.memory("released", 0);
}

pub fn exportBuffers(probe: anytype) !void {
    if (@import("builtin").os.tag != .linux) return error.RequiresLinux;
    const host = probe.host;
    const cv = try zui.Canvas.openExport(
        std.heap.c_allocator,
        host.canvas.atlas,
        host.surface.display,
        host.size,
        &.{0},
        .{ .images = 3 },
    );
    defer cv.close();
    const buffers = cv.buffers();
    if (buffers.len != 2) return error.NoBuffers;
    for (buffers, 0..) |data, i| {
        if (data.fd < 0 or data.stride == 0) return error.BadDescriptor;
        if (data.width != host.size.width or data.height != host.size.height) {
            return error.BufferExtent;
        }
        try probe.out.send("buffer,{d},{d},{d},{d}", .{
            i, data.stride, data.format, data.modifier,
        });
    }
    const io = probe.out.io;
    var closed: [2]bool = @splat(true);
    for (0..10) |i| {
        try probe.fixture.build(cv, .sparse, @intCast(i));
        const start = io_clock.now(io).toNanoseconds();
        while (true) {
            const frame = cv.frame(ns + i * 8_333_333, bg);
            if (frame.drawn) {
                const at = frame.buffer orelse return error.MissingExport;
                if (at >= closed.len or !closed[at]) return error.BufferInUse;
                closed[at] = false;
                if (frame.fence >= 0) _ = std.c.close(frame.fence);
                try probe.out.send("export,{d},{d},{d}", .{ i, at, frame.fence });
                cv.released(at);
                closed[at] = true;
                break;
            }
            if (!frame.more or io_clock.now(io).toNanoseconds() - start > 5 * ns) {
                return error.ExportFailed;
            }
            try std.Io.sleep(io, .fromMilliseconds(1), .awake);
        }
    }
}
