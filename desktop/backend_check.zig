// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");

const Fill = struct {
    pub fn fill(_: Fill, bytes: []u8) bool {
        @memset(bytes, 0);
        return true;
    }
};

export fn verifyDesktop(display: *anyopaque, window: *anyopaque, tick: u64) u64 {
    const gpa = std.heap.page_allocator;
    const surface = zui.Surface{ .display = display, .window = window };
    const size = zui.Size{ .width = 320, .height = 240, .scale = 1 };
    const c = zui.Canvas.open(gpa, surface, size) catch return 0;
    defer c.close();
    _ = c.prepare();
    const desc = zui.ExternalTexture{
        .width = 8,
        .height = 1,
        .handle = switch (zui.renderer) {
            .d3d11 => .{ .dxgi_shared = .{ .handle = @intFromPtr(window) } },
            .ca => .{ .metal_iosurface = .{ .iosurface = window } },
            .vulkan => @compileError("Expected a native desktop renderer"),
        },
    };
    c.importExternal("probe", desc) catch {};
    const rgba = [_]u8{ 0, 0, 0, 0 };
    const source = zui.Pixels{ .format = .rgba8, .width = 1, .height = 1, .bytes = &rgba };
    c.picture("first", source) catch return 0;
    c.pictureFullRes("second", source, .{}) catch return 0;
    c.updateStream("third", source) catch return 0;
    _ = c.pictureUse("first");
    _ = c.pictureRead("blocks", .{ 4, 4 }, 1, Fill{}) catch false;
    _ = c.tapped() catch return 0;
    c.warmGlass(true) catch return 0;
    const s = c.scene(0);
    s.begin();
    s.item(1, .{ .picture = .{ .key = "second", .rect = .{ .w = 1, .h = 1 } } });
    s.end();
    c.setVisible(true);
    const shown = c.frame(tick, .{ 0, 0, 0, 0 });
    _ = c.tapped() catch return 0;
    const info = c.diagnostics();
    const value = c.gpuTime() + c.memory().canvas + c.largest()[0].held();
    const cap = c.capabilities();
    _ = c.rest();
    c.pictureTrim(0);
    c.trim() catch return 0;
    c.detach();
    c.attach(surface) catch return 0;
    c.resize(size);
    return value + info.copied_pixels + @intFromBool(shown.clear and cap.transparent);
}
