// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const zui = @import("../root.zig");
const areas = @import("zui_core").damage;
const draw = @import("zui_core").glass_draw;

pub const Want = draw.Want;
pub const requirements = draw.requirements;
pub const paramsFor = draw.paramsFor;
pub const pushFor = draw.pushFor;
pub const within = draw.within;
pub const texelBox = draw.texelBox;

pub fn paneKey(
    c: anytype,
    pass: anytype,
    at: u16,
    clip: zui.Clip,
    b: [4]i32,
    down: u32,
) u64 {
    const t = c.target;
    const screen = zui.Region.edges(b);
    const area = areas.boxOf(pass.area);
    const complete = area.overlap(screen).area() == screen.area();
    const visible_here = pass.target == &t.canvas and complete;
    if (!visible_here) return 0;
    return dependency(c, pass.scene, at, clip, b, down);
}

pub fn dependency(
    c: anytype,
    scene: usize,
    at: u16,
    clip: zui.Clip,
    b: [4]i32,
    down: u32,
) u64 {
    const t = c.target;
    return if (t.session.options.glass) @import("../backdrop.zig").key(&c.scenes, .{
        .size = c.size,
        .clear = t.session.clear,
        .generation = t.session.generation,
        .scene = scene,
        .node = at,
        .edge = clip,
        .bounds = b,
        .down = down,
    }) else 0;
}
