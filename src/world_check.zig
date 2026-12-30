// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
pub const zui = @import("zui");
pub const zui_features: zui.Features = .{ .world = true, .direct = true };
pub const std_options: std.Options = .{ .log_level = .warn };

pub fn main(init: std.process.Init.Minimal) !void {
    comptime {
        std.debug.assert(zui.features.active.world);
        std.debug.assert(zui.features.active.direct);
    }
    _ = &zui.Canvas.open;
    _ = &zui.Canvas.frame;
    _ = zui.Scene;
    _ = zui.Atlas;
    _ = zui.World;
    _ = zui.Vulkan;
    return @import("check_run.zig").run(init);
}
