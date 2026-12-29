// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const api = @import("abi.zig");
const Ref = api.Ref;
const call = api.method;
const check = api.check;
const drop = api.drop;
const Device = @This();
const Library = @import("../../windows_library.zig").Library;
const Programs = @import("pipelines.zig").Programs;

library: Library,
gpu: Ref = null,
ctx: Ref = null,
extension: Ref = null,
dxgi: Ref = null,
factory: Ref = null,
programs: Programs = .{},
generation: u64 = 0,
lost: bool = false,
compressed: bool = false,
max_image_dim: u32 = 16384,

var serial: u64 = 0;

const Create = *const fn (
    Ref,
    u32,
    Ref,
    u32,
    ?[*]const u32,
    u32,
    u32,
    *Ref,
    ?*u32,
    *Ref,
) callconv(.winapi) i32;

pub fn init(_: std.mem.Allocator, _: *anyopaque) api.Error!Device {
    var d = Device{ .library = Library.open("d3d11.dll") catch return error.Unavailable };
    errdefer d.deinit();
    const make = d.library.lookup(Create, "D3D11CreateDevice") orelse return error.Unavailable;
    try check(make(null, 1, null, 0x21, &.{0xb000}, 1, 7, &d.gpu, null, &d.ctx));
    d.dxgi = api.query(d.gpu, &api.Guid.dxgi) orelse return error.Unavailable;
    const Adapter = fn (Ref, *Ref) callconv(.winapi) i32;
    const Parent = fn (Ref, *const api.Guid, *Ref) callconv(.winapi) i32;
    var adapter: Ref = null;
    try check(call(d.dxgi, 7, Adapter)(d.dxgi, &adapter));
    defer drop(adapter);
    try check(call(adapter, 6, Parent)(adapter, &api.Guid.factory, &d.factory));
    const Support = fn (Ref, u32, *u32) callconv(.winapi) i32;
    var mask: u32 = 0;
    if (call(d.gpu, 29, Support)(d.gpu, api.bc7, &mask) >= 0) {
        d.compressed = mask & 0x220 == 0x220;
    }
    const Features = fn (Ref, u32, Ref, u32) callconv(.winapi) i32;
    var options: [14]i32 = @splat(0);
    const rc = call(d.gpu, 33, Features)(d.gpu, 5, &options, @sizeOf(@TypeOf(options)));
    if (rc >= 0 and options[4] != 0) d.extension = api.query(d.ctx, &api.Guid.context1);
    try d.programs.load(&d);
    serial +%= 1;
    d.generation = serial;
    return d;
}

pub fn deinit(d: *Device) void {
    if (d.ctx != null) d.reset();
    d.programs.free();
    drop(d.factory);
    drop(d.dxgi);
    drop(d.extension);
    drop(d.ctx);
    drop(d.gpu);
    d.library.close();
    d.* = undefined;
}

pub fn verify(d: *Device) api.Error!void {
    if (d.lost) return error.DeviceLost;
    const status = call(d.gpu, 39, fn (Ref) callconv(.winapi) i32)(d.gpu);
    if (status >= 0) return;
    d.lost = true;
    return error.DeviceLost;
}

pub fn reset(d: *Device) void {
    call(d.ctx, 110, fn (Ref) callconv(.winapi) void)(d.ctx);
    d.flush();
}

pub fn flush(d: *Device) void {
    call(d.ctx, 111, fn (Ref) callconv(.winapi) void)(d.ctx);
}

pub fn create(d: *Device, comptime op: usize, desc: anytype) api.Error!Ref {
    const Make = fn (Ref, api.Address, ?*const api.Data, *Ref) callconv(.winapi) i32;
    var result: Ref = null;
    try check(call(d.gpu, op, Make)(d.gpu, &desc, null, &result));
    return result;
}

pub fn view(d: *Device, comptime op: usize, image: Ref, desc: ?*const api.View) api.Error!Ref {
    const Make = fn (Ref, Ref, ?*const api.View, *Ref) callconv(.winapi) i32;
    var result: Ref = null;
    try check(call(d.gpu, op, Make)(d.gpu, image, desc, &result));
    return result;
}

pub fn state(d: *Device, comptime op: usize, desc: anytype) api.Error!Ref {
    const Make = fn (Ref, api.Address, *Ref) callconv(.winapi) i32;
    var result: Ref = null;
    try check(call(d.gpu, op, Make)(d.gpu, &desc, &result));
    return result;
}

pub fn write(
    d: *Device,
    dest: Ref,
    index: u32,
    region: ?*const api.Box,
    data: api.Address,
    pitch: u32,
) void {
    const Set = fn (Ref, Ref, u32, ?*const api.Box, api.Address, u32, u32) callconv(.winapi) void;
    call(d.ctx, 48, Set)(d.ctx, dest, index, region, data, pitch, 0);
}

pub fn copy(d: *Device, dest: Ref, x: u32, y: u32, src: Ref, box: api.Box) void {
    const Blit = fn (Ref, Ref, u32, u32, u32, u32, Ref, u32, *const api.Box) callconv(.winapi) void;
    call(d.ctx, 46, Blit)(d.ctx, dest, 0, x, y, 0, src, 0, &box);
}

pub fn copyAll(d: *Device, dest: Ref, src: Ref) void {
    call(d.ctx, 47, fn (Ref, Ref, Ref) callconv(.winapi) void)(d.ctx, dest, src);
}

pub fn generate(d: *Device, input: Ref) void {
    call(d.ctx, 54, fn (Ref, Ref) callconv(.winapi) void)(d.ctx, input);
}

pub fn clear(d: *Device, view0: Ref, rgba: zui.Color, rects: []const api.Rect) void {
    if (rects.len == 0) {
        const All = fn (Ref, Ref, *const zui.Color) callconv(.winapi) void;
        call(d.ctx, 50, All)(d.ctx, view0, &rgba);
    } else {
        const Part = fn (Ref, Ref, *const zui.Color, [*]const api.Rect, u32) callconv(.winapi) void;
        const ctx = d.extension.?;
        call(ctx, 132, Part)(ctx, view0, &rgba, rects.ptr, @intCast(rects.len));
    }
}
