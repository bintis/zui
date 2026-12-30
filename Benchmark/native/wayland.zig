// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const heap = @import("profile.zig").heap;
const Window = @import("wayland_window").Window;
const c = @import("c");

pub const Host = struct {
    window: *Window,
    surface: zui.Surface,
    canvas: *zui.Canvas,
    size: zui.Size,

    pub fn open(width: u32, height: u32, _: bool) !Host {
        const w = try Window.create(heap, width, height, "ZUI native benchmark");
        errdefer w.deinit();
        _ = w.applyPendingConfigure();
        const cv = w.canvas orelse return error.MissingCanvas;
        const surface = zui.Surface{ .display = w.display, .window = w.surface.? };
        return .{ .window = w, .surface = surface, .canvas = cv, .size = cv.size };
    }

    pub fn openWith(w: u32, h: u32, visible: bool, domain: ?*zui.Atlas) !Host {
        var host = try open(w, h, visible);
        const atlas = domain orelse return host;
        const window = host.window;
        errdefer window.deinit();
        host.canvas.close();
        window.canvas = null;
        if (window.atlas) |own| own.close();
        window.atlas = null;
        host.canvas = try zui.Canvas.openShared(
            heap,
            atlas,
            host.surface,
            host.size,
            .{ .present = .mailbox, .images = 3 },
        );
        window.canvas = host.canvas;
        return host;
    }

    pub fn resize(self: *Host, size: zui.Size) !void {
        self.window.width = size.width;
        self.window.height = size.height;
        self.window.updateOpaqueRegion();
        self.canvas.resize(size);
        self.size = size;
    }

    pub fn pump(self: *Host) !void {
        const display = self.window.display;
        if (c.wl_display_dispatch_pending(display) < 0) return error.Display;
        _ = c.wl_display_flush(display);
        _ = self.window.applyPendingConfigure();
        self.window.events.clearRetainingCapacity();
        if (!self.window.open) return error.Closed;
    }

    pub fn close(self: *Host) void {
        self.window.deinit();
    }
};
