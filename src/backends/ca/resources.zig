// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const tex = @import("../../textures.zig");
const api = @import("abi.zig");
const pixels = @import("pixels.zig");
const readback = @import("../readback.zig");
const Plane = pixels.Plane;
const real = pixels.real;
const Allocator = std.mem.Allocator;

pub const Device = struct {
    gpa: Allocator,
    space: api.Id = null,
    generation: u64 = 0,
    revision: u64 = 0,
    lost: bool = false,
    compressed: bool = false,
    max_image_dim: u32 = 16384,

    var serial: u64 = 0;

    pub fn init(gpa: Allocator, _: *anyopaque) !Device {
        const space = try api.openSpace();
        serial +%= 1;
        return .{ .gpa = gpa, .space = space, .generation = serial };
    }

    pub fn deinit(d: *Device) void {
        api.release(d.space);
        d.* = undefined;
    }
};

pub const Image = struct {
    width: u32 = 0,
    height: u32 = 0,
    levels: u32 = 0,
    layers: u32 = 0,
    bytes: u64 = 0,
    format: pixels.Format = .bgra,
    planes: []Plane = &.{},
    output: Plane = .{},
    version: u64 = 0,

    pub fn free(im: *Image, d: *Device) void {
        for (im.planes) |*p| p.free(d.gpa);
        d.gpa.free(im.planes);
        im.output.free(d.gpa);
        im.* = .{};
    }

    pub fn resize(im: *Image, d: *Device, width: u32, height: u32) !void {
        if (im.output.width == width and im.output.height == height) return;
        const fresh = try Plane.alloc(d.gpa, width, height, .bgra);
        im.free(d);
        im.* = .{ .output = fresh, .width = width, .height = height, .bytes = fresh.data.len };
    }

    pub fn array(
        d: *Device,
        storage: tex.Storage,
        w: u32,
        h: u32,
        layers: u16,
        levels: u32,
    ) !Image {
        if (storage == .bc7 or levels == 0 or layers == 0) return error.Unavailable;
        if (w == 0 or h == 0 or @max(w, h) > d.max_image_dim) return error.Unavailable;
        const planes = try d.gpa.alloc(Plane, @as(usize, layers) * levels);
        @memset(planes, .{});
        return .{
            .width = w,
            .height = h,
            .levels = levels,
            .layers = layers,
            .planes = planes,
            .format = if (storage == .r8) .r8 else .rgba,
        };
    }

    fn plane(im: *Image, d: *Device, layer: u16, level: u32) !*Plane {
        if (layer >= im.layers or level >= im.levels) return error.Unavailable;
        const value = &im.planes[layer * im.levels + level];
        if (value.data.len != 0) return value;
        const shift: u5 = @intCast(level);
        const w = @max(1, im.width >> shift);
        const h = @max(1, im.height >> shift);
        value.* = try Plane.alloc(d.gpa, w, h, im.format);
        im.bytes += value.data.len;
        @memset(value.data, 0);
        return value;
    }

    pub fn sample(im: *const Image, layer: u16, uv: pixels.Point, lod: f32) pixels.V {
        if (layer >= im.layers or im.levels == 0) return pixels.zero;
        const level = std.math.clamp(lod, 0, real(im.levels - 1));
        const n: u32 = @intFromFloat(level);
        const pos = layer * im.levels + n;
        const first = im.planes[pos].sample(uv);
        if (level == real(n)) return first;
        const next = im.planes[pos + 1].sample(uv);
        return pixels.mix(first, next, level - real(n));
    }

    fn changed(im: *Image, d: *Device) void {
        d.revision +%= 1;
        im.version = d.revision;
    }

    pub fn upload(im: *Image, d: *Device, u: tex.Upload) !void {
        im.changed(d);
        if (u.levels == 0 or u.levels > im.levels) return error.Unavailable;
        if (u.bytes.len == 0) {
            const dest = try im.plane(d, u.layer, 0);
            @memset(dest.data, 0);
            return;
        }
        var at: usize = 0;
        var prior: ?Plane = null;
        var wide = u.width;
        var high = u.height;
        const bpp: usize = if (im.format == .r8) 1 else 4;
        for (0..im.levels) |level| {
            const dest = try im.plane(d, u.layer, @intCast(level));
            if (u.key != null and (u.width < im.width or u.height < im.height)) {
                @memset(dest.data, 0);
            }
            if (level < u.levels) {
                const shift: u5 = @intCast(level);
                wide = @max(1, u.width >> shift);
                high = @max(1, u.height >> shift);
                if (u.x +| wide > dest.width or u.y +| high > dest.height) return error.Unavailable;
                const row = @as(usize, wide) * bpp;
                const pitch = if (level == 0) u.row else row;
                const stop = at + (high - 1) * pitch + row;
                if (pitch < row or stop > u.bytes.len) return error.Unavailable;
                for (0..high) |i| {
                    const start = (u.y + i) * dest.pitch + u.x * bpp;
                    @memcpy(dest.data[start..][0..row], u.bytes[at..][0..row]);
                    at += pitch;
                }
            } else {
                const src = prior.?;
                const w = (wide + 1) / 2;
                const h = (high + 1) / 2;
                const factor = pixels.Point{ real(wide) / real(w), real(high) / real(h) };
                for (0..h) |y| for (0..w) |x| {
                    const point = pixels.Point{ real(x) + 0.5, real(y) + 0.5 };
                    dest.write(x, y, src.linear(point * factor - pixels.pair(0.5)));
                };
                wide = w;
                high = h;
            }
            prior = dest.*;
        }
    }

    fn importRows(dest: Plane, data: []const u8, pitch: usize) !void {
        if (pitch < dest.pitch or pitch > data.len / dest.height) return error.Unavailable;
        for (0..dest.height) |i| {
            const row = dest.data[i * dest.pitch ..][0..dest.pitch];
            @memcpy(row, data[i * pitch ..][0..row.len]);
        }
    }

    fn copySurface(io: api.Id, dest: Plane) !void {
        const base = api.IOSurfaceGetBaseAddress(io) orelse return error.Unavailable;
        const data: [*]const u8 = @ptrCast(base);
        const size = api.IOSurfaceGetAllocSize(io);
        try importRows(dest, data[0..size], api.IOSurfaceGetBytesPerRow(io));
    }

    pub fn external(d: *Device, desc: zui.ExternalTexture, keys: ?zui.DxgiKeys) !Image {
        if (keys != null) return error.Unsupported;
        if (!api.native or !zui.features.active.external_import) return error.Unavailable;
        if (desc.width == 0 or desc.height == 0) return error.Unavailable;
        if (@max(desc.width, desc.height) > d.max_image_dim) return error.Unavailable;
        const shared = switch (desc.handle) {
            .metal_iosurface => |value| value,
            else => return error.Unavailable,
        };
        if (shared.metal_texture != null) return error.MetalTextureUnsupported;
        const io = shared.iosurface;
        if (!api.matches(io, desc)) return error.Unavailable;
        var input = try array(d, .rgba8, desc.width, desc.height, 1, 1);
        errdefer input.free(d);
        if (desc.format == .bgra8) input.format = .bgra;
        const p = try input.plane(d, 0, 0);
        const flags = api.read_only | api.avoid_sync;
        if (api.IOSurfaceLock(io, flags, null) != 0) return error.Busy;
        const result = copySurface(io, p.*);
        if (api.IOSurfaceUnlock(io, flags, null) != 0) return error.Unavailable;
        try result;
        input.changed(d);
        return input;
    }
};

pub const Stage = struct {
    data: []u8 = &.{},
    bytes: u64 = 0,

    pub fn free(s: *Stage, gpa: Allocator, _: *Device) void {
        gpa.free(s.data);
        s.* = .{};
    }

    pub fn fits(s: Stage, w: u32, h: u32) bool {
        return s.data.len >= @as(usize, w) * h * 4;
    }

    pub fn prepare(s: *Stage, gpa: Allocator, _: *Device, w: u32, h: u32) !void {
        s.data = try gpa.realloc(s.data, @as(usize, w) * h * 4);
        s.bytes = s.data.len;
    }

    pub fn record(s: Stage, _: *Device, im: *const Image, boxes: []const zui.Box) void {
        const n = @import("../../presentation.zig").area(boxes) * 4;
        readback.pack(im.output.data.ptr, im.output.pitch, boxes, s.data[0..@intCast(n)]);
    }

    pub fn read(s: Stage, _: *Device, _: []const zui.Box, out: []u8) !bool {
        @memcpy(out, s.data[0..out.len]);
        return true;
    }
};

test "page masks and RGBA mips accept unaligned pitch and preserve other layers" {
    const mem = std.testing.allocator;
    var d = Device{ .gpa = mem };
    var mono = try Image.array(&d, .r8, 11, 5, 3, 1);
    defer mono.free(&d);
    try mono.upload(&d, .{ .texture = 0, .layer = 2 });
    var data = [_]u8{ 4, 81, 35, 99, 99, 88, 73, 59 };
    try mono.upload(&d, .{
        .texture = 0,
        .layer = 2,
        .x = 4,
        .y = 2,
        .width = 3,
        .height = 2,
        .row = 5,
        .bytes = &data,
    });
    try std.testing.expectEqual(55, mono.bytes);
    try std.testing.expectEqual(0, mono.planes[1].data.len);
    try std.testing.expectEqual(73, mono.planes[2].data[38]);
    var rgba = try Image.array(&d, .rgba8, 4, 4, 2, 3);
    defer rgba.free(&d);
    var colors = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255, 60, 75, 110, 255 };
    try rgba.upload(&d, .{
        .texture = 1,
        .layer = 1,
        .width = 3,
        .height = 1,
        .row = 12,
        .key = "odd",
        .bytes = &colors,
    });
    const sample = rgba.sample(1, .{ 0.25, 0.25 }, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), sample[0], 0.003);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), sample[2], 0.003);
    try std.testing.expectEqual(84, rgba.bytes);
    try std.testing.expectError(error.Unavailable, Image.array(&d, .bc7, 1, 1, 1, 1));
}

test "surface copies are independent of row padding, byte order and producer reuse" {
    const t = std.testing;
    const top = [4]u8{ 25, 65, 101, 255 };
    const bottom = [4]u8{ 106, 130, 237, 255 };
    for ([_]pixels.Format{ .bgra, .rgba }) |fmt| {
        var dest = try Plane.alloc(t.allocator, 1, 2, fmt);
        defer dest.free(t.allocator);
        var data: [32]u8 = @splat(195);
        @memcpy(data[0..4], &top);
        @memcpy(data[16..20], &bottom);
        try Image.importRows(dest, &data, 16);
        @memset(&data, 0);
        try t.expectError(error.Unavailable, Image.importRows(dest, data[0..31], 16));
        try t.expectError(error.Unavailable, Image.importRows(dest, &data, 3));
        try t.expectError(error.Unavailable, Image.importRows(dest, &data, std.math.maxInt(usize)));
        for ([_][4]u8{ top, bottom }, 0..) |wanted, i| {
            const value = pixels.bytes(dest.read(0, i));
            try t.expectEqual(wanted[if (fmt == .bgra) @as(usize, 2) else 0], value[0]);
            try t.expectEqual(wanted[1], value[1]);
            try t.expectEqual(wanted[if (fmt == .bgra) @as(usize, 0) else 2], value[2]);
            try t.expectEqual(wanted[3], value[3]);
        }
    }
}
