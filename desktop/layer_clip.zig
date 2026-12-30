// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const model = @import("scene.zig");

const whole_side = 1024;

pub fn inside(s: *model.Scene, n: *const model.Node) std.mem.Allocator.Error!u16 {
    const nodes = s.now.nodes.items;
    if (n.blur <= 0 or n.frame == nodes.len) return n.clip;
    const box = n.box() orelse return n.clip;
    if (@max(box.w, box.h) * s.scale > whole_side) return n.clip;
    const clips = s.now.clips.items;
    var clip = n.clip;
    while (clip != model.none and clips[clip].transform == n.frame) clip = clips[clip].parent;
    if (clip == model.none) return n.clip;
    while (clip != model.none) : (clip = clips[clip].parent) {
        if (clips[clip].radius > 0) return n.clip;
    }
    var up = n.parent;
    while (up != model.none) : (up = nodes[up].parent) {
        if (nodes[up].exit != null) return n.clip;
    }
    return copied(s, n.clip, n.frame);
}

fn copied(s: *model.Scene, at: u16, frame: u16) std.mem.Allocator.Error!u16 {
    const clips = &s.now.clips;
    if (at == model.none or clips.items[at].transform != frame) return model.none;
    const parent = try copied(s, clips.items[at].parent, frame);
    try clips.ensureUnusedCapacity(s.gpa, 1);
    const own = clips.addOneAssumeCapacity();
    own.* = clips.items[at];
    own.parent = parent;
    return @intCast(clips.items.len - 1);
}
