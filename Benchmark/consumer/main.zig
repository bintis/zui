// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const profile = @import("profile");

pub const zui_native_renderer = profile.native_renderer;
pub const zui_features: zui.Features = .{
    .glass = profile.glass,
    .surfaces = profile.surfaces,
    .external_import = profile.external_import,
    .theme_wave = profile.theme_wave,
};

pub fn main() !void {
    if (!std.meta.eql(zui.features.active, zui_features)) return error.Profile;
    const native = @hasDecl(zui, "renderer") and zui.renderer != .vulkan;
    if (profile.native_renderer != native) return error.Selection;
    const rect = zui.Rect{ .x = -1, .w = 11, .h = 4 };
    const common = rect.overlap(.{ .w = 12, .h = 1 });
    if (common.w != 10 or common.h != 1) return error.Bounds;
    const curve = zui.Curve{ .cubic = .{ 0, 0, 1, 1 } };
    const end = zui.sample(curve, 120, 120, 0, 10, 0);
    if (end.value != 10 or !end.done) return error.Motion;
    if (smoke(null, null, 0) != 0) return error.Unbound;
}

pub export fn smoke(display: ?*anyopaque, window: ?*anyopaque, stamp: u64) u32 {
    const surface = zui.Surface{
        .display = display orelse return 0,
        .window = window orelse return 0,
    };
    const size = zui.Size{ .width = 320, .height = 200, .scale = 1.25 };
    const cv = zui.Canvas.open(std.heap.c_allocator, surface, size) catch return 0;
    defer cv.close();
    const scene = cv.scene(0);
    scene.begin();
    const panel = zui.Rect{ .x = 8, .y = 16, .w = 104, .h = 60 };
    const pane = zui.Glass{ .blur = 12 };
    scene.push(1, .{
        .clip = .{ .rect = panel, .radius = 8 },
        .glass = if (zui_features.glass) &pane else null,
    });
    scene.item(2, .{ .box = .{
        .rect = panel,
        .fill = .{ .color = .{ 0.1, 0.2, 0.3, 1 } },
    } });
    scene.pop();
    scene.end();
    if (zui_features.surfaces) {
        const rgba = [_]u8{ 30, 40, 50, 255 };
        cv.updateStream("key", .{
            .width = 1,
            .height = 1,
            .format = .rgba8,
            .bytes = &rgba,
        }) catch return 0;
    }
    cv.damage(panel);
    const result = cv.frame(stamp, .{ 0, 0, 0, 1 });
    return result.instances;
}

pub export fn external(cv: *zui.Canvas, handle: usize) bool {
    if (!zui_features.external_import or @import("builtin").os.tag != .windows) return false;
    const desc = zui.ExternalTexture{
        .width = 32,
        .height = 32,
        .handle = .{ .dxgi_shared = .{ .handle = handle } },
    };
    cv.importExternal("shared", desc) catch return false;
    return true;
}
