// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
pub const zui = @import("zui");
pub const zui_features: zui.Features = .{ .direct = true };
pub const std_options: std.Options = .{ .log_level = .warn };

pub fn main(init: std.process.Init.Minimal) !void {
    comptime {
        std.debug.assert(!zui.features.active.world);
        std.debug.assert(zui.features.active.direct);
        std.debug.assert(zui.features.dithered);
    }
    _ = &zui.Canvas.open;
    _ = &zui.Canvas.frame;
    _ = zui.Scene;
    _ = zui.Atlas;
    _ = &zui.graphicsName;
    _ = &zui.addPrograms;
    zui.graphics = .automatic;
    return @import("check_run.zig").run(init);
}
