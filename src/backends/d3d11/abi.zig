// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");

pub const Ref = ?*anyopaque;
pub const Address = ?*const anyopaque;
pub const bgra = 87;
pub const rgba = 28;
pub const r8 = 61;
pub const bc7 = 98;
pub const sampled = 8;
pub const target = 32;
pub const staging = 3;
pub const cpu_read = 0x20000;
pub const cpu_write = 0x10000;
pub const dont_wait = 0x100000;
pub const occluded = 0x087a0001;
pub const Error = error{ Busy, Unavailable, OutOfMemory, SurfaceLost, DeviceLost };

pub const Guid = extern struct {
    a: u32,
    b: u16,
    c: u16,
    d: [8]u8,

    fn hex(comptime T: type, comptime s: []const u8) T {
        return std.fmt.parseInt(T, s, 16) catch @compileError("Invalid GUID");
    }

    fn parse(comptime s: []const u8) Guid {
        @setEvalBranchQuota(5000);
        var result = Guid{
            .a = hex(u32, s[0..8]),
            .b = hex(u16, s[9..13]),
            .c = hex(u16, s[14..18]),
            .d = undefined,
        };
        inline for (.{ 19, 21, 24, 26, 28, 30, 32, 34 }, 0..) |at, i| {
            result.d[i] = hex(u8, s[at..][0..2]);
        }
        return result;
    }

    pub const context1 = parse("bb2c6faa-b5fb-4082-8e6b-388b8cfa90e1");
    pub const device1 = parse("a04bfb29-08ef-43d6-a49c-a9bdbdcbe686");
    pub const texture = parse("6f15aaf2-d208-4e89-9ab4-489535d34f9c");
    pub const dxgi = parse("54ec77fa-1377-44e6-8c32-88fd5f44c84c");
    pub const factory = parse("50c83a1c-e072-4c48-87b0-3630fa36a6d0");
    pub const chain3 = parse("94d99bdb-f1f8-4ab0-b236-7da0170edab1");
    pub const composition = parse("c37ea93a-e7aa-450d-b16f-9746cb0407f3");
    pub const mutex = parse("9d8e1289-d7b3-465f-8126-250e349af85d");
};

pub fn method(obj: Ref, comptime at: usize, comptime Fn: type) *const Fn {
    const table: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj.?));
    return @ptrCast(@alignCast(table.*[at]));
}

pub fn drop(obj: Ref) void {
    if (obj == null) return;
    _ = method(obj, 2, fn (Ref) callconv(.winapi) u32)(obj);
}

pub fn query(obj: Ref, iid: *const Guid) Ref {
    const Call = fn (Ref, *const Guid, *Ref) callconv(.winapi) i32;
    var out: Ref = null;
    if (method(obj, 0, Call)(obj, iid, &out) < 0) return null;
    return out;
}

pub fn acquired(status: i32) Error!void {
    if (status == 258) return error.Busy;
    try check(status);
    if (status != 0) return error.Unavailable;
}

pub fn check(hr: i32) Error!void {
    if (hr >= 0) return;
    const code: u32 = @bitCast(hr);
    return switch (code) {
        0x8007000e => error.OutOfMemory,
        0x887a000a => error.Busy,
        0x887a0005, 0x887a0006, 0x887a0007, 0x887a0020 => error.DeviceLost,
        0x887a0026, 0x80070578 => error.SurfaceLost,
        else => fail(code),
    };
}

fn fail(code: u32) Error {
    const Last = struct {
        var status: u32 = 0;
    };
    if (Last.status != code) std.log.scoped(.zui).warn("D3D11 HRESULT 0x{x}", .{code});
    Last.status = code;
    return error.Unavailable;
}

pub const Texture = extern struct {
    width: u32,
    height: u32,
    levels: u32 = 1,
    layers: u32 = 1,
    format: u32 = bgra,
    samples: u32 = 1,
    quality: u32 = 0,
    usage: u32 = 0,
    bind: u32 = sampled,
    access: u32 = 0,
    misc: u32 = 0,
};

pub const Buffer = extern struct {
    size: u32,
    usage: u32 = 0,
    bind: u32,
    access: u32 = 0,
    misc: u32 = 0,
    stride: u32 = 0,
};

pub const View = extern struct {
    format: u32,
    dimension: u32,
    start: u32 = 0,
    count: u32,
    offset: u32 = 0,
    layers: u32 = 0,
};

pub const Data = extern struct {
    ptr: *const anyopaque,
    pitch: u32 = 0,
    stride: u32 = 0,
};

pub const Mapped = extern struct {
    ptr: [*]u8,
    pitch: u32,
    stride: u32,
};

pub const Box = extern struct {
    left: u32,
    top: u32,
    front: u32 = 0,
    right: u32,
    bottom: u32,
    back: u32 = 1,

    pub fn of(x: u32, y: u32, w: u32, h: u32) Box {
        return .{ .left = x, .top = y, .right = x + w, .bottom = y + h };
    }
};

pub const Rect = extern struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn of(b: zui.Region) Rect {
        return .{ .left = b.x, .top = b.y, .right = b.x + b.w, .bottom = b.y + b.h };
    }
};

pub const Swap = extern struct {
    width: u32,
    height: u32,
    format: u32 = bgra,
    stereo: i32 = 0,
    samples: u32 = 1,
    quality: u32 = 0,
    usage: u32 = 32,
    count: u32,
    scaling: u32 = 0,
    effect: u32 = 3,
    alpha: u32 = 3,
    flags: u32 = 0,
};

pub const Present = extern struct {
    count: u32 = 0,
    rects: ?[*]const Rect = null,
    scroll: ?*const Rect = null,
    offset: Address = null,
};

pub const Disjoint = extern struct {
    frequency: u64,
    broken: i32,
};

pub const Sampler = extern struct {
    filter: u32 = 0x15,
    u: u32 = 3,
    v: u32 = 3,
    w: u32 = 3,
    bias: f32 = 0,
    anisotropy: u32 = 1,
    comparison: u32 = 1,
    border: [4]f32 = @splat(0),
    min_lod: f32 = 0,
    max_lod: f32 = 1000,
};

pub const Rasterizer = extern struct {
    fill: u32 = 3,
    cull: u32 = 1,
    front_ccw: i32 = 0,
    bias: i32 = 0,
    clamp: f32 = 0,
    slope: f32 = 0,
    clip: i32 = 1,
    scissor: i32 = 1,
    multisample: i32 = 0,
    aa: i32 = 0,
};

const BlendTarget = extern struct {
    enabled: i32 = 1,
    src: u32 = 2,
    dst: u32 = 6,
    op: u32 = 1,
    src_alpha: u32 = 2,
    dst_alpha: u32 = 6,
    alpha_op: u32 = 1,
    mask: u8 = 15,
};

pub const Blend = extern struct {
    coverage: i32 = 0,
    independent: i32 = 0,
    targets: [8]BlendTarget = @splat(.{}),
};

pub const Viewport = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    width: f32,
    height: f32,
    min: f32 = 0,
    max: f32 = 1,
};

test "the COM structures match their Windows SDK storage sizes" {
    const equal = std.testing.expectEqual;
    try equal(16, @sizeOf(Guid));
    try equal(0x6f15aaf2, Guid.texture.a);
    try equal(0x9c, Guid.texture.d[7]);
    try equal(44, @sizeOf(Texture));
    try equal(24, @sizeOf(Buffer));
    try equal(24, @sizeOf(View));
    try equal(24, @sizeOf(Box));
    try equal(16, @sizeOf(Rect));
    try equal(48, @sizeOf(Swap));
    try equal(4 * @sizeOf(usize), @sizeOf(Present));
    try equal(52, @sizeOf(Sampler));
    try equal(40, @sizeOf(Rasterizer));
    try equal(264, @sizeOf(Blend));
    try equal(24, @sizeOf(Viewport));
    try std.testing.expectError(error.Busy, check(@bitCast(@as(u32, 0x887a000a))));
    try std.testing.expectError(error.DeviceLost, check(@bitCast(@as(u32, 0x887a0005))));
}

test "keyed mutex requires explicit success even for nonnegative wait status" {
    try acquired(0);
    try std.testing.expectError(error.Busy, acquired(258));
    try std.testing.expectError(error.Unavailable, acquired(128));
    try std.testing.expectError(error.Unavailable, acquired(1));
    try std.testing.expectError(error.DeviceLost, acquired(@bitCast(@as(u32, 0x887a0005))));
}
