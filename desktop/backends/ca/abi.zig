// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const zui = @import("../../root.zig");

pub const native = builtin.os.tag == .macos and !builtin.is_test;
pub const Id = ?*anyopaque;
pub const Point = extern struct { x: f64 = 0, y: f64 = 0 };
pub const Rect = extern struct { origin: Point = .{}, size: Point = .{} };
pub const Transform = extern struct {
    a: f64 = 1,
    b: f64 = 0,
    c: f64 = 0,
    d: f64 = 1,
    x: f64 = 0,
    y: f64 = 0,
};

pub const bgra: u32 = 0x42475241;
pub const rgba: u32 = 0x52474241;
pub const avoid_sync: u32 = 2;
pub const read_only: u32 = 1;

extern "objc" fn objc_getClass([*:0]const u8) Id;
extern "objc" fn sel_registerName([*:0]const u8) Id;
extern "objc" fn objc_msgSend() void;
extern "c" fn pthread_main_np() c_int;
extern "CoreFoundation" fn CFRetain(Id) Id;
pub extern "CoreFoundation" fn CFRelease(Id) void;
extern "CoreFoundation" fn CFGetTypeID(Id) usize;
extern "CoreFoundation" fn CFNumberCreate(Id, isize, *const anyopaque) Id;
const Callbacks = ?*const anyopaque;
extern "CoreFoundation" fn CFDictionaryCreateMutable(Id, isize, Callbacks, Callbacks) Id;
extern "CoreFoundation" fn CFDictionarySetValue(Id, Id, Id) void;
extern "CoreFoundation" const kCFTypeDictionaryKeyCallBacks: u8;
extern "CoreFoundation" const kCFTypeDictionaryValueCallBacks: u8;

extern "IOSurface" const kIOSurfaceWidth: Id;
extern "IOSurface" const kIOSurfaceHeight: Id;
extern "IOSurface" const kIOSurfacePixelFormat: Id;
extern "IOSurface" const kIOSurfaceBytesPerElement: Id;
extern "IOSurface" const kIOSurfaceBytesPerRow: Id;
extern "IOSurface" fn IOSurfaceGetTypeID() usize;
extern "IOSurface" fn IOSurfaceCreate(Id) Id;
pub extern "IOSurface" fn IOSurfaceGetBaseAddress(Id) Id;
pub extern "IOSurface" fn IOSurfaceGetBytesPerRow(Id) usize;
pub extern "IOSurface" fn IOSurfaceGetAllocSize(Id) usize;
pub extern "IOSurface" fn IOSurfaceLock(Id, u32, ?*u32) i32;
pub extern "IOSurface" fn IOSurfaceUnlock(Id, u32, ?*u32) i32;
pub extern "IOSurface" fn IOSurfaceIsInUse(Id) bool;
extern "IOSurface" fn IOSurfaceGetWidth(Id) usize;
extern "IOSurface" fn IOSurfaceGetHeight(Id) usize;
extern "IOSurface" fn IOSurfaceGetPixelFormat(Id) u32;
extern "IOSurface" fn IOSurfaceGetBytesPerElement(Id) usize;
extern "IOSurface" fn IOSurfaceGetPlaneCount(Id) usize;
extern "IOSurface" fn IOSurfaceIncrementUseCount(Id) void;
extern "IOSurface" fn IOSurfaceDecrementUseCount(Id) void;

const Release = *const fn (Id, *const anyopaque, usize) callconv(.c) void;
extern "CoreGraphics" const kCGColorSpaceSRGB: Id;
extern "CoreGraphics" fn CGColorSpaceCreateWithName(Id) Id;
extern "CoreGraphics" fn CGColorCreate(Id, *const [4]f64) Id;
extern "CoreGraphics" fn CGDataProviderCreateWithData(Id, *const anyopaque, usize, Release) Id;
extern "CoreGraphics" fn CGImageCreate(
    usize,
    usize,
    usize,
    usize,
    usize,
    Id,
    u32,
    Id,
    ?[*]const f64,
    bool,
    u32,
) Id;

pub fn msg(comptime R: type, obj: Id, name: [*:0]const u8, args: anytype) R {
    const values = .{ obj, sel_registerName(name) } ++ args;
    const types = @typeInfo(@TypeOf(values)).@"struct".field_types;
    const attrs: [types.len]std.lang.Type.Fn.ParamAttributes = @splat(.{});
    const Fn = @Fn(types, &attrs, R, .{ .@"callconv" = .c });
    const call: *const Fn = @ptrCast(&objc_msgSend);
    return @call(.auto, call, values);
}

pub fn mainThread() bool {
    return !native or pthread_main_np() != 0;
}

pub fn openSpace() !Id {
    if (!native) return null;
    if (!mainThread()) return error.Unavailable;
    return CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse error.Unavailable;
}

pub fn color(space: Id, value: zui.Color) !Id {
    if (!native) return null;
    const f = [4]f64{ value[0], value[1], value[2], value[3] };
    return CGColorCreate(space, &f) orelse error.OutOfMemory;
}

pub fn release(value: Id) void {
    if (native and value != null) CFRelease(value);
}

pub fn layer() !Id {
    if (!native) return null;
    return msg(Id, objc_getClass("CALayer"), "new", .{}) orelse error.OutOfMemory;
}

pub fn remove(value: Id) void {
    if (!native or value == null) return;
    msg(void, value, "removeFromSuperlayer", .{});
    msg(void, value, "release", .{});
}

pub fn begin() void {
    if (!native) return;
    const cls = objc_getClass("CATransaction");
    msg(void, cls, "begin", .{});
    msg(void, cls, "setDisableActions:", .{@as(u8, 1)});
}

pub fn commit() void {
    if (native) msg(void, objc_getClass("CATransaction"), "commit", .{});
}

fn put(dict: Id, key: Id, value: u64) !void {
    const number = CFNumberCreate(null, 4, &value) orelse return error.OutOfMemory;
    defer CFRelease(number);
    CFDictionarySetValue(dict, key, number);
}

pub fn surface(width: u32, height: u32) !Id {
    const keys = &kCFTypeDictionaryKeyCallBacks;
    const values = &kCFTypeDictionaryValueCallBacks;
    const dict = CFDictionaryCreateMutable(null, 0, keys, values) orelse return error.OutOfMemory;
    defer CFRelease(dict);
    try put(dict, kIOSurfaceWidth, width);
    try put(dict, kIOSurfaceHeight, height);
    try put(dict, kIOSurfacePixelFormat, bgra);
    try put(dict, kIOSurfaceBytesPerElement, 4);
    try put(dict, kIOSurfaceBytesPerRow, std.mem.alignForward(u64, @as(u64, width) * 4, 64));
    return IOSurfaceCreate(dict) orelse error.OutOfMemory;
}

pub fn matches(io: Id, desc: zui.ExternalTexture) bool {
    if (!native or io == null) return false;
    if (CFGetTypeID(io) != IOSurfaceGetTypeID()) return false;
    if (IOSurfaceGetWidth(io) != desc.width or IOSurfaceGetHeight(io) != desc.height) return false;
    if (IOSurfaceGetBytesPerElement(io) != 4 or IOSurfaceGetPlaneCount(io) > 1) return false;
    if (IOSurfaceGetPixelFormat(io) != (if (desc.format == .bgra8) bgra else rgba)) return false;
    const pitch = IOSurfaceGetBytesPerRow(io);
    return pitch >= desc.width * 4 and pitch <= IOSurfaceGetAllocSize(io) / desc.height;
}

fn dispose(io: Id, _: *const anyopaque, _: usize) callconv(.c) void {
    IOSurfaceDecrementUseCount(io);
    CFRelease(io);
}

pub fn image(io: Id, space: Id, width: u32, height: u32) !Id {
    const base = IOSurfaceGetBaseAddress(io) orelse return error.Unavailable;
    const stride = IOSurfaceGetBytesPerRow(io);
    const n = height * stride;
    if (stride < width * 4 or IOSurfaceGetAllocSize(io) < n) return error.Unavailable;
    IOSurfaceIncrementUseCount(io);
    const provider = CGDataProviderCreateWithData(CFRetain(io), base, n, dispose) orelse {
        dispose(io, base, n);
        return error.OutOfMemory;
    };
    defer CFRelease(provider);
    const make = CGImageCreate;
    return make(width, height, 8, 32, stride, space, 0x2002, provider, null, false, 0) orelse
        error.OutOfMemory;
}

test "Core Animation uses 64 bit CGFloat geometry" {
    try std.testing.expectEqual(16, @sizeOf(Point));
    try std.testing.expectEqual(32, @sizeOf(Rect));
    try std.testing.expectEqual(48, @sizeOf(Transform));
    try std.testing.expectEqual(0x42475241, bgra);
}
