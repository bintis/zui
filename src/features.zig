// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const root = @import("root");

pub const desktop = @hasDecl(@import("vulkan"), "ZUI_DESKTOP");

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
pub const dithered: bool = active.world or active.direct;
pub const world_off = "zui: this part is off, set .world = true in zui_features of the root file";
pub const direct_off = "zui: this part is off, set .direct = true in zui_features of the root file";
