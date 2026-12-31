// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const model = @import("scene.zig");

pub const Probe = struct {
    o: model.Instance,
    m: [6]f32,
    scale: f32,

    pub fn local(p: Probe, x: i32, y: i32) [2]f32 {
        const m = p.m;
        const right = (@as(f32, @floatFromInt(x)) + 0.5) / p.scale - m[4];
        const down = (@as(f32, @floatFromInt(y)) + 0.5) / p.scale - m[5];
        const det = m[0] * m[3] - m[1] * m[2];
        return .{
            (m[3] * right - m[2] * down) / det - p.o.rect[0],
            (m[0] * down - m[1] * right) / det - p.o.rect[1],
        };
    }

    pub fn distance(p: Probe, at: [2]f32) f32 {
        const half = [2]f32{ p.o.rect[2] / 2, p.o.rect[3] / 2 };
        const low = at[1] <= half[1];
        const corner: usize = if (at[0] > half[0]) (if (low) 1 else 2) else (if (low) 0 else 3);
        const r = @min(@as(f32, p.o.radii[corner]), @min(half[0], half[1]));
        const x = @abs(at[0] - half[0]) - half[0] + r;
        const y = @abs(at[1] - half[1]) - half[1] + r;
        return @min(@max(x, y), 0) + std.math.hypot(@max(x, 0), @max(y, 0)) - r;
    }

    pub fn alpha(p: Probe, x: i32, y: i32) f32 {
        const at = p.local(x, y);
        const near = [2][2]f32{ p.local(x ^ 1, y), p.local(x, y ^ 1) };
        const d = p.distance(at);
        var inside = true;
        for (at, 0..) |v, axis| {
            const half = p.o.rect[axis + 2] / 2;
            const step = @abs(near[0][axis] - v) + @abs(near[1][axis] - v);
            const slack = if (p.o.kind == .mask) 0 else 0.49 * step;
            inside = inside and @abs(v - half) - half <= slack;
        }
        switch (p.o.kind) {
            .mask => return if (inside) 1 else 0,
            .shadow => {
                const v = d / (@max(@as(f32, p.o.soft) * 0.5, 0.0001) * 1.4142136);
                const t = 1 / (1 + 0.3275911 * @abs(v));
                const ends = [2]f32{ 1.061405429 * t - 1.453152027, 1.421413741 };
                const poly = (((ends[0] * t + ends[1]) * t - 0.284496736) * t + 0.254829592) * t;
                const tail = 0.5 * poly * @exp(-v * v);
                return if (v > 0) tail else 1 - tail;
            },
            .box, .picture => {
                const wide = @abs(p.distance(near[0]) - d) + @abs(p.distance(near[1]) - d);
                const cover = std.math.clamp(0.5 - d / @max(wide, 0.0001), 0, 1);
                return if (inside) cover else 0;
            },
        }
    }
};
