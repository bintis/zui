// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");
const native = @import("native.zig");
const tex = @import("../textures.zig");
const Allocator = std.mem.Allocator;
const mem = std.testing.allocator;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const types = native.Backend(@This());
const Canvas = types.Canvas;

pub const Device = struct {
    max_image_dim: u32 = 4096,
    generation: u64 = 7,
    lost: bool = false,
    compressed: bool = false,

    pub fn init(_: Allocator, _: *anyopaque) !Device {
        return .{};
    }

    pub fn deinit(_: *Device) void {}
};

pub const Image = struct {
    width: u32 = 0,
    height: u32 = 0,
    layers: u32 = 0,
    bytes: u64 = 0,
    pixel: u8 = 0,

    pub fn external(_: *Device, _: zui.ExternalTexture, _: ?zui.DxgiKeys) error{DeviceLost}!Image {
        return error.DeviceLost;
    }

    pub fn free(im: *Image, _: *Device) void {
        im.* = .{};
    }

    pub fn array(_: *Device, _: tex.Storage, w: u32, h: u32, n: u16, _: u32) !Image {
        return .{ .width = w, .height = h, .layers = n, .bytes = @as(u64, w) * h * n * 4 };
    }

    pub fn upload(im: *Image, _: *Device, u: tex.Upload) !void {
        im.pixel = if (u.bytes.len == 0) 0 else u.bytes[0];
    }
};

pub const Stage = struct {
    bytes: u64 = 0,
    value: u8 = 0,
    ready: bool = false,

    pub fn free(st: *Stage, _: Allocator, _: *Device) void {
        st.* = .{};
    }

    pub fn fits(st: Stage, w: u32, h: u32) bool {
        return st.bytes == @as(u64, w) * h * 4;
    }

    pub fn prepare(st: *Stage, _: Allocator, _: *Device, w: u32, h: u32) !void {
        st.* = .{ .bytes = @as(u64, w) * h * 4 };
    }

    pub fn record(st: *Stage, _: *Device, im: *const Image, _: []const zui.Box) void {
        st.value = im.pixel;
        st.ready = false;
    }

    pub fn read(st: *Stage, _: *Device, _: []const zui.Box, out: []u8) !bool {
        if (!st.ready) {
            st.ready = true;
            return false;
        }
        @memset(out, st.value);
        return true;
    }
};

pub const Driver = struct {
    inject: ?anyerror = null,
    color: u8 = 0,

    pub fn prepare(_: *Driver, t: anytype, _: zui.Surface, _: zui.Size) !void {
        t.blended = true;
    }

    pub fn probe(_: *Driver, _: anytype) !void {}

    pub fn present(self: *Driver, _: *Canvas, _: []const zui.Box) !void {
        if (self.inject) |err| return err;
    }

    pub fn draw(self: *Driver, c: *Canvas, _: *zui.Frame) !void {
        c.target.canvas.pixel = self.color;
    }

    pub fn account(_: *Driver, _: anytype, _: *zui.Memory) void {}

    pub fn close(_: *Driver, _: anytype) void {}

    pub fn detach(_: *Driver, _: anytype) void {}
};

var token: u32 = 0;
const win = zui.Surface{ .display = &token, .window = &token };
const size = zui.Size{ .width = 24, .height = 12, .scale = 1 };
const partial = zui.Rect{ .x = 2, .y = 4, .w = 2, .h = 3 };
const black: zui.Color = .{ 0, 0, 0, 1 };

fn read(c: *Canvas, expected: u8, bytes: usize) !void {
    try equal(null, try c.tapped());
    const tap = (try c.tapped()).?;
    try equal(bytes, tap.pixels.len);
    for (tap.pixels) |p| try equal(expected, p);
    try expect(tap.ns > 0);
}

test "busy and rejected presents do not consume changes or any unread capture" {
    const c = try Canvas.open(mem, win, size);
    defer c.close();
    try equal(0, c.memory().taps);
    try equal(zui.State.ready, c.prepare().state);
    try equal(null, try c.tapped());
    for (1..4) |i| {
        c.target.driver.color = @intCast(i);
        c.damage(partial);
        const frame = c.frame(i, black);
        try expect(frame.drawn and frame.clear);
        try equal(@as(usize, @intFromBool(i > 1)), frame.rects.len);
    }
    c.damage(partial);
    c.target.driver.inject = error.Busy;
    try expect(!c.frame(4, black).drawn);
    try equal(zui.State.busy, c.status().state);
    try expect(c.status().display);
    try equal(3, c.status().submitted);
    try equal(3, c.status().unread);
    c.resize(.{ .width = 22, .height = 11, .scale = 1.5 });
    c.target.driver.inject = error.Unavailable;
    try expect(!c.frame(5, black).drawn);
    try equal(3, c.status().unread);
    try read(c, 1, 24 * 12 * 4);
    try read(c, 2, 2 * 3 * 4);
    try read(c, 3, 2 * 3 * 4);
    c.target.driver.color = 9;
    c.target.driver.inject = null;
    const out = c.frame(6, black);
    try expect(out.drawn and out.rects.len == 0);
    try read(c, 9, 22 * 11 * 4);
    try equal(0, c.status().unread);
    try expect(!c.frame(7, black).drawn);
}

test "capture overwrite is atomic and a hidden canvas preserves its pending upload" {
    const c = try Canvas.open(mem, win, size);
    defer c.close();
    try equal(null, try c.tapped());
    for (0..4) |i| {
        c.target.driver.color = @intCast(i + 1);
        c.damage(partial);
        try expect(c.frame(i, black).drawn);
    }
    try equal(3, c.status().unread);
    try read(c, 2, 24);
    try read(c, 3, 24);
    try read(c, 4, 24 * 12 * 4);
    c.setVisible(false);
    c.damage(partial);
    try c.updateStream("a", .{
        .format = .rgba8,
        .width = 1,
        .height = 1,
        .bytes = &.{ 7, 9, 5, 255 },
    });
    if (!zui.features.active.surfaces) return;
    try expect(!c.frame(5, black).more);
    try expect(c.status().upload);
    try equal(zui.State.paused, c.status().state);
    c.setVisible(true);
    const first = c.frame(6, black);
    try expect(first.drawn and first.rects.len == 0);
    try expect(c.atlas.pictureInfo("a").?.ready);
    try equal(8, c.memory().pictures);
    c.dropPicture("a");
    try equal(0, c.memory().pictures);
}

test "shared device generation, seat release, detach and loss are observable" {
    const atlas = try types.Atlas.open(mem, win.display);
    defer atlas.close();
    var windows: [8]*Canvas = undefined;
    var opened: usize = 0;
    defer for (windows[0..opened]) |c| c.close();
    for (&windows) |*window| {
        window.* = try Canvas.openShared(mem, atlas, win, size, .{});
        opened += 1;
    }
    try std.testing.expectError(error.Unavailable, Canvas.openShared(mem, atlas, win, size, .{}));
    opened -= 1;
    windows[opened].close();
    const c = try Canvas.openShared(mem, atlas, win, size, .{});
    defer c.close();
    try equal(7, c.seat);
    try equal(7, c.status().device_generation);
    try expect(c.frame(0, black).drawn);
    c.detach();
    try equal(zui.State.detached, c.status().state);
    try expect(!c.frame(1, black).more);
    try c.attach(win);
    try expect(c.frame(2, black).drawn);
    try equal(2, c.status().generation);
    c.target.driver.inject = error.DeviceLost;
    c.damage(partial);
    try expect(!c.frame(3, black).drawn);
    for (windows[0..opened]) |other| {
        try equal(zui.State.lost, other.status().state);
        try expect(!other.frame(4, black).more);
    }
}

test "ready events identify only current references across windows and seat reuse" {
    const Watch = struct {
        windows: [3]*Canvas,
        ready: [3]u4 = @splat(15),
        removed: [3]u4 = @splat(15),

        fn observe(ptr: *anyopaque, event: zui.PictureEvent) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            const refs = if (event.kind == .ready) &self.ready else &self.removed;
            for (self.windows, refs) |c, *bits| bits.* = event.scenes(c);
        }
    };
    const a = try types.Atlas.open(mem, win.display);
    defer a.close();
    const c = try Canvas.openShared(mem, a, win, size, .{});
    defer c.close();
    const other = try Canvas.open(mem, win, size);
    defer other.close();
    var peer: ?*Canvas = try Canvas.openShared(mem, a, win, size, .{});
    defer if (peer) |window| window.close();
    var watch = Watch{ .windows = .{ c, peer.?, other } };
    a.setPictureListener(.{ .context = &watch, .notify = Watch.observe });
    defer a.setPictureListener(null);
    const key = "live";
    const input = zui.Pixels{
        .format = .rgba8,
        .width = 1,
        .height = 1,
        .bytes = &.{ 62, 43, 27, 255 },
    };
    try a.picture("preload", input);
    try expect(c.pictureUse("preload") != null);
    try equal([3]u4{ 0, 0, 0 }, watch.ready);
    try other.picture(key, input);
    try a.picture(key, input);
    for ([_]*zui.Scene{ c.scene(0), c.scene(3), peer.?.scene(1), other.scene(2) }) |s| {
        s.begin();
        s.item(1, .{ .picture = .{ .key = key, .rect = partial } });
        s.end();
    }
    try expect(c.pictureUse(key) != null);
    try equal([3]u4{ 9, 2, 0 }, watch.ready);
    c.scene(0).begin();
    c.scene(0).end();
    try a.picture(key, input);
    try equal([3]u4{ 8, 2, 0 }, watch.removed);
    try expect(c.pictureUse(key) != null);
    try equal(watch.removed, watch.ready);
    peer.?.close();
    peer = null;
    peer = try Canvas.openShared(mem, a, win, size, .{});
    watch.windows[1] = peer.?;
    try equal(1, peer.?.seat);
    if (zui.features.active.surfaces) {
        try c.updateStream(key, input);
        try equal([3]u4{ 8, 0, 0 }, watch.removed);
        try expect(c.pictureUse(key) != null);
        try equal(watch.removed, watch.ready);
    }
    if (zui.features.active.external_import) {
        watch.ready = @splat(15);
        _ = try a.textures.attachExternal(key, 12, 13);
        try equal([3]u4{ 8, 0, 0 }, watch.ready);
    }
    c.dropPicture(key);
    try equal([3]u4{ 8, 0, 0 }, watch.removed);
    try expect(@sizeOf(tex.Picture) <= 112);
}

test "invalid external dimensions never reach the driver or replace a live picture" {
    const c = try Canvas.open(mem, win, size);
    defer c.close();
    const key = "current";
    try c.picture(key, .{
        .format = .rgba8,
        .width = 1,
        .height = 1,
        .bytes = &.{ 36, 23, 17, 255 },
    });
    const before = c.atlas.pictureSize(key);
    try expect(before != null);
    var desc = zui.ExternalTexture{
        .width = 0,
        .height = 1,
        .handle = .{ .dma_buf = .{ .fd = -1, .stride = 4 } },
    };
    const failure = if (zui.features.active.external_import)
        error.InvalidDimensions
    else
        error.Unsupported;
    try std.testing.expectError(failure, c.importExternal(key, desc));
    desc.width = 1;
    desc.height = 0;
    try std.testing.expectError(failure, c.atlas.importExternal(key, desc));
    try equal(before, c.atlas.pictureSize(key));
    try expect(!c.atlas.device.lost);
}

test "readback allocates by peak unread depth and preserves outstanding shots" {
    const c = try Canvas.open(mem, win, size);
    defer c.close();
    const bytes = 24 * 12 * 4;
    try equal(null, try c.tapped());
    for (1..17) |i| {
        c.target.driver.color = @intCast(i);
        c.damage(partial);
        try expect(c.frame(i, black).drawn);
        try read(c, @intCast(i), if (i == 1) bytes else 24);
        try equal(2 * bytes, c.memory().taps);
        try equal(0, c.status().unread);
    }
    for (17..34) |i| {
        c.target.driver.color = @intCast(i);
        c.damage(partial);
        try expect(c.frame(i, black).drawn);
        if (i == 17) continue;
        try equal(2, c.status().unread);
        try read(c, @intCast(i - 1), 24);
        try equal(3 * bytes, c.memory().taps);
    }
    for (34..37) |i| {
        c.target.driver.color = @intCast(i);
        c.damage(partial);
        try expect(c.frame(i, black).drawn);
    }
    try equal(3, c.status().unread);
    try equal(4 * bytes, c.memory().taps);
    try read(c, 34, 24);
    try read(c, 35, 24);
    try read(c, 36, bytes);
}
