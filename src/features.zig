// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const root = @import("root");

pub const Features = struct {
    glass: bool = true,
    surfaces: bool = true,
    external_import: bool = true,
    theme_wave: bool = true,
    world: bool = false,
    direct: bool = false,
};

pub const active: Features = if (@hasDecl(root, "zui_features"))
    root.zui_features
else
    .{};

pub const needs_glass_pipeline: bool = active.glass or active.theme_wave;
pub const world_off = "zui: this part is off, set .world = true in zui_features of the root file";
pub const direct_off = "zui: this part is off, set .direct = true in zui_features of the root file";

comptime {
    if (active.direct and !active.world) @compileError("zui: .direct = true needs .world = true");
}
