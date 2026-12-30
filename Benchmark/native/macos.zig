// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const heap = @import("profile.zig").heap;
const flags = @import("options");
const native = flags.native_renderer;
const Id = ?*anyopaque;
const Point = extern struct { x: f64, y: f64 };
const Rect = extern struct { at: Point, size: Point };
extern "objc" fn objc_getClass([*:0]const u8) Id;
extern "objc" fn sel_registerName([*:0]const u8) Id;
extern "objc" fn objc_msgSend() void;
extern "objc" fn objc_autoreleasePoolPush() Id;
extern "objc" fn objc_autoreleasePoolPop(Id) void;
extern "CoreFoundation" fn CFRunLoopRunInMode(Id, f64, u8) i32;
extern "CoreFoundation" const kCFRunLoopDefaultMode: Id;

fn msg(comptime R: type, obj: Id, name: [*:0]const u8, args: anytype) R {
    const values = .{ obj, sel_registerName(name) } ++ args;
    const types = @typeInfo(@TypeOf(values)).@"struct".field_types;
    const attrs: [types.len]std.lang.Type.Fn.ParamAttributes = @splat(.{});
    const Fn = @Fn(types, &attrs, R, .{ .@"callconv" = .c });
    const call: *const Fn = @ptrCast(&objc_msgSend);
    return @call(.auto, call, values);
}

var pool: Id = null;
var users: usize = 0;
var launched: bool = false;

fn enter() Id {
    if (users == 0) pool = objc_autoreleasePoolPush();
    users += 1;
    const app = msg(Id, objc_getClass("NSApplication"), "sharedApplication", .{});
    if (!launched) {
        msg(void, app, "finishLaunching", .{});
        launched = true;
    }
    return app;
}

fn leave() void {
    users -= 1;
    if (users != 0) return;
    objc_autoreleasePoolPop(pool);
    pool = null;
}

pub const Host = struct {
    app: Id,
    window: Id,
    surface: zui.Surface,
    canvas: *zui.Canvas,
    size: zui.Size,

    pub fn open(w: u32, h: u32, visible: bool) !Host {
        return openWith(w, h, visible, null);
    }

    pub fn openWith(w: u32, h: u32, visible: bool, domain: ?*zui.Atlas) !Host {
        const app = enter();
        errdefer leave();
        const raw = msg(Id, objc_getClass("NSWindow"), "alloc", .{});
        const rect = Rect{
            .at = .{ .x = 20, .y = 20 },
            .size = .{ .x = @floatFromInt(w), .y = @floatFromInt(h) },
        };
        const init = "initWithContentRect:styleMask:backing:defer:";
        const params = .{ rect, @as(usize, 0), @as(usize, 2), @as(u8, 0) };
        const window = msg(Id, raw, init, params) orelse return error.NoWindow;
        errdefer msg(void, window, "release", .{});
        msg(void, window, "setReleasedWhenClosed:", .{@as(u8, 0)});
        errdefer msg(void, window, "close", .{});
        if (flags.transparent) {
            const clear = msg(Id, objc_getClass("NSColor"), "clearColor", .{});
            msg(void, window, "setOpaque:", .{@as(u8, 0)});
            msg(void, window, "setHasShadow:", .{@as(u8, 0)});
            msg(void, window, "setBackgroundColor:", .{clear});
        }
        const metal = !native or flags.metal_parent;
        const cls = objc_getClass(if (metal) "CAMetalLayer" else "CALayer");
        const layer = msg(Id, cls, "layer", .{}) orelse return error.Layer;
        if (native) {
            const is_opaque = @as(u8, @intFromBool(!flags.transparent));
            msg(void, layer, "setOpaque:", .{is_opaque});
        }
        const view = msg(Id, window, "contentView", .{}) orelse return error.NoView;
        msg(void, view, "setLayer:", .{@as(Id, layer)});
        msg(void, view, "setWantsLayer:", .{@as(u8, 1)});
        if (visible) msg(void, window, "orderBack:", .{@as(Id, null)});
        const display = if (native) view else window;
        const surface = zui.Surface{ .display = display, .window = layer };
        const size = zui.Size{ .width = w, .height = h, .scale = 1 };
        const cv = if (domain) |atlas|
            try zui.Canvas.openShared(heap, atlas, surface, size, .{})
        else
            try zui.Canvas.open(heap, surface, size);
        errdefer cv.close();
        var host = Host{
            .app = app,
            .window = window,
            .surface = surface,
            .canvas = cv,
            .size = size,
        };
        try host.resize(size);
        return host;
    }

    pub fn resize(self: *Host, size: zui.Size) !void {
        const px = Point{ .x = @floatFromInt(size.width), .y = @floatFromInt(size.height) };
        const scale: f64 = size.scale;
        const logical = Point{ .x = px.x / scale, .y = px.y / scale };
        msg(void, self.window, "setContentSize:", .{logical});
        msg(void, self.surface.window, "setContentsScale:", .{scale});
        if (!native or flags.metal_parent) {
            msg(void, self.surface.window, "setDrawableSize:", .{px});
        }
        self.canvas.resize(size);
        self.size = size;
    }

    pub fn pump(self: *Host) !void {
        const past = msg(Id, objc_getClass("NSDate"), "distantPast", .{});
        const mask: usize = std.math.maxInt(usize);
        const args = .{ mask, past, kCFRunLoopDefaultMode, @as(u8, 1) };
        const method = "nextEventMatchingMask:untilDate:inMode:dequeue:";
        for (0..64) |_| {
            const event = msg(Id, self.app, method, args) orelse break;
            msg(void, self.app, "sendEvent:", .{event});
        }
        msg(void, self.app, "updateWindows", .{});
        _ = CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, 1);
        objc_autoreleasePoolPop(pool);
        pool = objc_autoreleasePoolPush();
    }

    pub fn close(self: *Host) void {
        self.canvas.close();
        msg(void, self.window, "close", .{});
        msg(void, self.window, "release", .{});
        leave();
    }
};

const surface_test = @import("external.zig");
extern "IOSurface" const kIOSurfaceWidth: Id;
extern "IOSurface" const kIOSurfaceHeight: Id;
extern "IOSurface" const kIOSurfacePixelFormat: Id;
extern "IOSurface" const kIOSurfaceBytesPerElement: Id;
extern "IOSurface" const kIOSurfaceBytesPerRow: Id;
extern "IOSurface" fn IOSurfaceCreate(Id) Id;
extern "IOSurface" fn IOSurfaceLock(Id, u32, ?*u32) i32;
extern "IOSurface" fn IOSurfaceUnlock(Id, u32, ?*u32) i32;
extern "IOSurface" fn IOSurfaceGetBaseAddress(Id) Id;
extern "IOSurface" fn IOSurfaceGetBytesPerRow(Id) usize;
extern "CoreFoundation" fn CFRelease(Id) void;

fn field(properties: Id, name: Id, value: u64) void {
    const number = objc_getClass("NSNumber");
    const entry = msg(Id, number, "numberWithUnsignedLongLong:", .{value});
    msg(void, properties, "setObject:forKey:", .{ entry, name });
}

fn makeSurface(format: zui.ExternalFormat) !*anyopaque {
    const dict = msg(Id, objc_getClass("NSMutableDictionary"), "dictionary", .{});
    field(dict, kIOSurfaceWidth, 48);
    field(dict, kIOSurfaceHeight, 32);
    field(dict, kIOSurfaceBytesPerElement, 4);
    field(dict, kIOSurfaceBytesPerRow, 256);
    field(dict, kIOSurfacePixelFormat, if (format == .bgra8) 0x42475241 else 0x52474241);
    return IOSurfaceCreate(dict) orelse error.CreateSurface;
}

fn fillSurface(surface: Id, value: [4]u8) !void {
    if (IOSurfaceLock(surface, 2, null) != 0) return error.ProducerBusy;
    var locked = true;
    errdefer if (locked) {
        _ = IOSurfaceUnlock(surface, 2, null);
    };
    const bytes: [*]u8 = @ptrCast(IOSurfaceGetBaseAddress(surface) orelse return error.NoData);
    const step = IOSurfaceGetBytesPerRow(surface);
    if (step < 256) return error.ShortPitch;
    const row: [48][4]u8 = @splat(value);
    for (0..32) |i| {
        const dest = bytes[i * step ..][0..step];
        @memset(dest, 37);
        @memcpy(dest[0..192], std.mem.asBytes(&row));
    }
    locked = false;
    if (IOSurfaceUnlock(surface, 2, null) != 0) return error.ProducerUnlock;
}

pub fn surfaceTrial(probe: anytype) !void {
    if (!native) return error.RequiresCA;
    const cv = probe.host.canvas;
    if (!cv.capabilities().iosurface) return error.RequiresImport;
    if (try cv.tapped() != null) return error.StaleTap;
    const parent = probe.host.surface.window;
    const sentinel = msg(Id, objc_getClass("CALayer"), "layer", .{});
    if (sentinel == null) return error.MissingLayer;
    msg(void, parent, "addSublayer:", .{sentinel});
    defer msg(void, sentinel, "removeFromSuperlayer", .{});
    const before = msg(usize, msg(Id, parent, "sublayers", .{}), "count", .{});
    defer cv.dropPicture("feed");
    var prior: u64 = 0;
    for (0..8) |i| {
        const format: zui.ExternalFormat = if (i % 2 == 0) .bgra8 else .rgba8;
        const value = if ((i / 2) % 2 == 0) surface_test.first else surface_test.second;
        const input = if (format == .bgra8) value else [4]u8{ value[2], value[1], value[0], 255 };
        {
            const io = try makeSurface(format);
            defer CFRelease(io);
            try fillSurface(io, input);
            const external = zui.ExternalTexture{
                .width = 48,
                .height = 32,
                .format = format,
                .handle = .{ .metal_iosurface = .{ .iosurface = io } },
            };
            try cv.importExternal("feed", external);
            const info = cv.atlas.pictureInfo("feed") orelse return error.MissingTexture;
            if (!info.ready or info.version <= prior) return error.OldTexture;
            prior = info.version;
            try fillSurface(io, .{ 7, 0, 19, 255 });
            var invalid = external;
            invalid.height += 1;
            try surface_test.rejected(cv, invalid, error.Unavailable);
            invalid = external;
            invalid.format = if (format == .bgra8) .rgba8 else .bgra8;
            try surface_test.rejected(cv, invalid, error.Unavailable);
            invalid = external;
            invalid.handle.metal_iosurface.metal_texture = io;
            try surface_test.rejected(cv, invalid, error.MetalTextureUnsupported);
        }
        try surface_test.show(probe, 3, i, value);
        const list = msg(Id, parent, "sublayers", .{});
        if (msg(usize, list, "count", .{}) != before + 1) return error.InvalidRoot;
        if (msg(Id, sentinel, "superlayer", .{}) != parent) return error.HostChanged;
        const tree = msg(Id, list, "lastObject", .{});
        const children = msg(Id, tree, "sublayers", .{});
        const total = msg(usize, children, "count", .{}) + 1;
        if (total != cv.diagnostics().active_layers) return error.InvalidSubtree;
        if (i == 3) {
            cv.detach();
            const left = msg(Id, parent, "sublayers", .{});
            if (msg(usize, left, "count", .{}) != before) return error.OwnerLeak;
            try cv.attach(probe.host.surface);
        }
    }
    try probe.out.send("iosurface,8,24,{d}", .{prior});
}
