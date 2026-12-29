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
