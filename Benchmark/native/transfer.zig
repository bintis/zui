// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const Allocator = std.mem.Allocator;
const Align = std.mem.Alignment;
const heap = std.heap.c_allocator;
const profile = @import("profile.zig");

const Owner = struct {
    frees: usize = 0,
    released: usize = 0,

    fn allocator(self: *Owner) Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = Allocator.noResize,
                .remap = Allocator.noRemap,
                .free = release,
            },
        };
    }

    fn alloc(_: *anyopaque, size: usize, a: Align, ret: usize) ?[*]u8 {
        return heap.rawAlloc(size, a, ret);
    }

    fn release(raw: *anyopaque, bytes: []u8, a: Align, ret: usize) void {
        const owner: *Owner = @ptrCast(@alignCast(raw));
        owner.frees += 1;
        owner.released += bytes.len;
        heap.rawFree(bytes, a, ret);
    }

    fn image(self: *Owner, atlas: *zui.Atlas, name: []const u8, count: usize) !void {
        const mem = self.allocator();
        const src = try mem.alloc(u8, count);
        @memset(src, 255);
        try atlas.picture(name, .{
            .width = 16,
            .height = 16,
            .format = .rgba8,
            .bytes = src,
            .owner = mem,
        });
    }
};

const Block = struct {
    accept: bool,
    calls: usize = 0,

    pub fn fill(self: *Block, bytes: []u8) bool {
        self.calls += 1;
        if (!self.accept or bytes.len != 128 * 128) return false;
        @memset(bytes, 255);
        for (0..bytes.len / 16) |i| bytes[i * 16] = 0xc0;
        return true;
    }
};

fn place(cv: *zui.Canvas, key: []const u8) void {
    const s = cv.scene(0);
    s.begin();
    s.item(101, .{ .picture = .{ .key = key, .rect = .{ .w = 128, .h = 128 } } });
    s.end();
}

fn display(probe: anytype, i: u32, white: bool) !void {
    const io = probe.out.io;
    probe.id += 1;
    const stamp = std.time.ns_per_s + probe.id * 8_333_333;
    const begin: u64 = @intCast(std.Io.Clock.awake.now(io).toNanoseconds());
    var sample = try probe.submit(.{
        .kind = .stream,
        .tick = i,
        .full = true,
        .now_ns = stamp,
        .old = profile.start(),
        .start = begin,
        .background = .{ 0, 0, 0, 1 },
    });
    sample.checksum = try probe.read(.stream, i, 0);
    try sample.save(probe.out, .stream, 0);
    if (white) {
        const k = (probe.host.size.width * 41 + 46) * 4;
        const actual = probe.snapshot[k..][0..4];
        const want: [4]u8 = @splat(255);
        if (!std.mem.eql(u8, &want, actual)) return error.Color;
    }
}

fn ownership(probe: anytype) !void {
    var owner = Owner{};
    const cv = probe.host.canvas;
    const atlas = cv.atlas;
    defer cv.dropPicture("owned");
    try owner.image(atlas, "owned", 12);
    if (atlas.pictureSize("owned") != null or owner.frees != 1) return error.ShortImage;
    try owner.image(atlas, "owned", 1024);
    try owner.image(atlas, "owned", 1024);
    if (owner.frees < 2 or owner.frees > 3) return error.Replace;
    if (cv.pictureUse("owned") == null) return error.Invisible;
    place(cv, "owned");
    try display(probe, 1, true);
    if (owner.frees != 3) return error.ReleaseAfterUpload;
    try owner.image(atlas, "owned", 1024);
    cv.dropPicture("owned");
    if (owner.frees != 4 or owner.released != 3084) return error.ReleaseOnDrop;
    try probe.out.send("owner,{d},{d}", .{ owner.frees, owner.released });
}

fn budget(probe: anytype) !void {
    const cv = probe.host.canvas;
    const keys = [_][]const u8{ "over", "half", "half-alt", "tiny" };
    defer for (keys) |key| cv.dropPicture(key);
    const data = try heap.alloc(u8, 1024 * 540 * 4);
    defer heap.free(data);
    @memset(data, 255);
    var p = zui.Pixels{
        .width = 1024,
        .height = 540,
        .format = .rgba8,
        .bytes = data,
        .mips = false,
    };
    try cv.atlas.picture("over", p);
    p.width = 512;
    p.height = 512;
    p.bytes = data[0 .. 512 * 512 * 4];
    try cv.atlas.picture("half", p);
    try cv.atlas.picture("half-alt", p);
    p.width = 1;
    p.height = 1;
    p.bytes = data[0..4];
    try cv.atlas.picture("tiny", p);
    @memset(data, 0);
    if (cv.pictureUse("over") == null) return error.RejectedFirst;
    if (cv.pictureUse("tiny") != null) return error.OverLimit;
    place(cv, "over");
    try display(probe, 2, true);
    if (cv.pictureUse("half") == null) return error.MissingFirst;
    if (cv.pictureUse("half-alt") == null) return error.MissingSecond;
    if (cv.pictureUse("tiny") != null) return error.TwoMiB;
    place(cv, "half-alt");
    try display(probe, 3, true);
    if (cv.pictureUse("tiny") == null) return error.Deferral;
    place(cv, "tiny");
    try display(probe, 4, true);
    try probe.out.send("budget,{d},{d},{d}", .{ data.len, 2 << 20, 4 });
}

fn block(probe: anytype) !void {
    const cv = probe.host.canvas;
    var reject = Block{ .accept = false };
    const size = [2]u32{ 128, 128 };
    if (cv.pictureRead("rejected", size, 1, &reject)) |ok| {
        if (ok or reject.calls > 0) return error.InvalidFill;
    } else |err| {
        if (err != error.Unavailable or reject.calls != 1) return err;
    }
    if (cv.atlas.pictureSize("rejected") != null) return error.Partial;
    var reader = Block{ .accept = true };
    if (!try cv.pictureRead("compressed", size, 1, &reader)) {
        if (reader.calls != 0 or reject.calls != 0) return error.UnexpectedCall;
        try probe.out.send("unverified,bc7", .{});
        return;
    }
    defer cv.dropPicture("compressed");
    if (reader.calls != 1 or reject.calls != 1) return error.NoRead;
    if (cv.pictureUse("compressed") == null) return error.NotReady;
    place(cv, "compressed");
    try display(probe, 5, true);
    try probe.out.send("compressed,{d},{d}", .{ reader.calls, reject.calls });
}

fn supplied(probe: anytype) !void {
    const cv = probe.host.canvas;
    const base = 2048 * 34 * 4;
    const next = 1024 * 17 * 4;
    const levels = try heap.alloc(u8, base + next);
    defer heap.free(levels);
    @memset(levels[0..base], 0);
    @memset(levels[base..], 255);
    const p = zui.Pixels{
        .format = .rgba8,
        .width = 2048,
        .height = 34,
        .bytes = levels,
        .levels = 2,
    };
    try cv.atlas.picture("mips", p);
    defer cv.dropPicture("mips");
    const size = cv.pictureUse("mips") orelse return error.NoMip;
    if (size[0] != 1024 or size[1] != 17) return error.MipSize;
    place(cv, "mips");
    try display(probe, 6, true);
    try probe.out.send("mips,{d},{d}", .{ size[0], size[1] });
}

pub fn run(probe: anytype) !void {
    const cv = probe.host.canvas;
    if (try cv.tapped() != null) return error.Tap;
    _ = try probe.record(.fixed, 0, true);
    _ = try probe.read(.fixed, 0, 0);
    for (0..4) |i| {
        const s = cv.scene(@intCast(i));
        s.begin();
        s.end();
    }
    try ownership(probe);
    try budget(probe);
    try block(probe);
    try supplied(probe);
    const s = cv.scene(0);
    s.begin();
    s.end();
    try display(probe, 7, false);
    _ = cv.gpuTime();
    if (cv.gpuTime() != 0) return error.RetainedGpuTime;
    try cv.trim();
    try cv.atlas.trim();
    try probe.memory("trimmed", 0);
}

test "solid block and rejected block preserve the fill contract" {
    var data: [128 * 128]u8 = @splat(1);
    var input = Block{ .accept = false };
    try std.testing.expect(!input.fill(&data));
    try std.testing.expectEqual(@as(u8, 1), data[0]);
    input.accept = true;
    try std.testing.expect(input.fill(&data));
    try std.testing.expectEqual(@as(u8, 0xc0), data[16]);
    try std.testing.expectEqual(@as(u8, 0xff), data[17]);
    try std.testing.expect(!input.fill(data[0..15]));
}
