// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const api = @import("abi.zig");
const Ref = api.Ref;
const call = api.method;
const check = api.check;
const drop = api.drop;
const Device = @import("device.zig");
const effects = @import("../../features.zig").needs_glass_pipeline;

pub const Raw = struct {
    buffer: Ref = null,
    srv: Ref = null,
    bytes: u32 = 0,

    pub fn ensure(self: *Raw, d: *Device, need: u32) api.Error!bool {
        if (self.buffer != null and self.bytes >= need) return false;
        if (need > (1 << 30)) return error.OutOfMemory;
        const size = std.math.ceilPowerOfTwoAssert(u32, @max(need, 256));
        var fresh = Raw{ .bytes = size };
        errdefer fresh.free();
        fresh.buffer = try d.create(3, api.Buffer{ .size = size, .bind = api.sampled, .misc = 32 });
        fresh.srv = try d.view(7, fresh.buffer, &.{
            .format = 39,
            .dimension = 11,
            .count = size / 4,
            .offset = 1,
        });
        self.free();
        self.* = fresh;
        return true;
    }

    pub fn free(self: *Raw) void {
        drop(self.srv);
        drop(self.buffer);
        self.* = .{};
    }

    pub fn update(self: *const Raw, d: *Device, at: u32, bytes: []const u8) void {
        if (bytes.len == 0) return;
        std.debug.assert(at + bytes.len <= self.bytes);
        d.write(self.buffer, 0, &.of(at, 0, @intCast(bytes.len), 1), bytes.ptr, 0);
    }
};

pub const Program = enum { main, filter, glass, blit };
pub const max_blits = 8;
pub const Mixing = enum { replace, over, keep_alpha };

pub const Programs = struct {
    vertex: [3]Ref = @splat(null),
    pixel: [4]Ref = @splat(null),
    constants: Ref = null,
    raster: Ref = null,
    blend: Ref = null,
    masked: Ref = null,
    sampler: Ref = null,

    pub fn load(p: *Programs, d: *Device) api.Error!void {
        p.vertex[0] = try shader(d, 12, "zui.vert");
        p.vertex[1] = try shader(d, 12, "filter.vert");
        p.pixel[0] = try shader(d, 15, "zui.frag");
        p.pixel[1] = try shader(d, 15, "filter.frag");
        if (effects) p.pixel[2] = try shader(d, 15, "glass.frag");
        p.constants = try d.create(3, api.Buffer{ .size = 128, .bind = 4 });
        p.raster = try d.state(22, api.Rasterizer{});
        p.blend = try d.state(20, api.Blend{});
        if (@import("../../features.zig").active.glass) {
            var masked = api.Blend{};
            masked.targets[0].mask = 7;
            p.masked = try d.state(20, masked);
        }
        p.sampler = try d.state(23, api.Sampler{});
        p.loadBlit(d) catch |err| switch (err) {
            error.Unavailable, error.OutOfMemory => {},
            else => return err,
        };
    }

    fn loadBlit(p: *Programs, d: *Device) api.Error!void {
        const vertex = try shader(d, 12, "blit.vert");
        errdefer drop(vertex);
        p.pixel[3] = try shader(d, 15, "blit.frag");
        p.vertex[2] = vertex;
    }

    pub fn canBlit(p: *const Programs) bool {
        return p.vertex[2] != null;
    }

    fn shader(d: *Device, comptime index: usize, comptime name: []const u8) api.Error!Ref {
        const code = @embedFile("../../shaders/" ++ name ++ ".dxbc");
        const Load = fn (Ref, [*]const u8, usize, Ref, *Ref) callconv(.winapi) i32;
        var result: Ref = null;
        try check(call(d.gpu, index, Load)(d.gpu, code.ptr, code.len, null, &result));
        return result;
    }

    pub fn free(p: *Programs) void {
        for (p.vertex) |obj| drop(obj);
        for (p.pixel) |obj| drop(obj);
        drop(p.constants);
        drop(p.raster);
        drop(p.masked);
        drop(p.blend);
        drop(p.sampler);
        p.* = .{};
    }
};

pub const Commands = struct {
    d: *Device,
    current: ?Program = null,
    alpha: ?Mixing = null,
    dest: Ref = null,

    pub fn begin(d: *Device) Commands {
        const p = &d.programs;
        const ctx = d.ctx;
        call(ctx, 43, fn (Ref, Ref) callconv(.winapi) void)(ctx, p.raster);
        const c = Commands{ .d = d };
        c.bind(10, 0, &.{ p.sampler, p.sampler });
        c.bind(7, 0, &.{p.constants});
        c.bind(16, 0, &.{p.constants});
        return c;
    }

    pub fn bind(c: Commands, comptime at: usize, slot: u32, views: []const Ref) void {
        const Bind = fn (Ref, u32, u32, [*]const Ref) callconv(.winapi) void;
        call(c.d.ctx, at, Bind)(c.d.ctx, slot, @intCast(views.len), views.ptr);
    }

    pub fn finish(c: *Commands) void {
        c.output(null);
        const empty: [69]Ref = @splat(null);
        c.bind(8, 0, &empty);
        c.bind(25, 0, empty[0..5]);
    }

    pub fn output(c: *Commands, rtv: Ref) void {
        if (rtv == c.dest) return;
        c.dest = rtv;
        const Set = fn (Ref, u32, ?*const Ref, Ref) callconv(.winapi) void;
        call(c.d.ctx, 33, Set)(c.d.ctx, @intFromBool(rtv != null), &rtv, null);
    }

    pub fn volume(c: Commands, view0: api.Viewport) void {
        const Set = fn (Ref, u32, *const api.Viewport) callconv(.winapi) void;
        call(c.d.ctx, 44, Set)(c.d.ctx, 1, &view0);
    }

    pub fn scissor(c: Commands, box: zui.Region) void {
        const Cut = fn (Ref, u32, *const api.Rect) callconv(.winapi) void;
        call(c.d.ctx, 45, Cut)(c.d.ctx, 1, &.of(box));
    }

    pub fn program(c: *Commands, kind: Program, alpha: Mixing) void {
        const ctx = c.d.ctx;
        const p = &c.d.programs;
        if (c.current != kind) {
            const Bind = fn (Ref, Ref, Ref, u32) callconv(.winapi) void;
            const Set = fn (Ref, u32) callconv(.winapi) void;
            const vs = p.vertex[
                switch (kind) {
                    .main => 0,
                    .filter, .glass => 1,
                    .blit => 2,
                }
            ];
            const ps = p.pixel[@backingInt(kind)];
            call(ctx, 11, Bind)(ctx, vs, null, 0);
            call(ctx, 9, Bind)(ctx, ps, null, 0);
            call(ctx, 24, Set)(ctx, if (kind == .main) 4 else 5);
            c.current = kind;
        }
        if (c.alpha != alpha) {
            const Apply = fn (Ref, Ref, ?*const zui.Color, u32) callconv(.winapi) void;
            const mode = switch (alpha) {
                .replace => null,
                .over => p.blend,
                .keep_alpha => p.masked,
            };
            call(ctx, 35, Apply)(ctx, mode, null, 0xffffffff);
            c.alpha = alpha;
        }
    }

    pub fn push(c: Commands, value: anytype) void {
        var block: [128]u8 align(16) = @splat(0);
        const bytes = std.mem.asBytes(&value);
        @memcpy(block[0..bytes.len], bytes);
        c.d.write(c.d.programs.constants, 0, null, &block, 0);
    }

    pub fn blit(
        d: *Device,
        target: Ref,
        source: Ref,
        width: u32,
        height: u32,
        rects: []const zui.Box,
    ) void {
        const w: f32 = @floatFromInt(width);
        const h: f32 = @floatFromInt(height);
        var boxes: [max_blits][4]f32 = @splat(@splat(0));
        for (rects, 0..) |r, i| {
            const x: f32 = @floatFromInt(r.x);
            const y: f32 = @floatFromInt(r.y);
            const dx: f32 = @floatFromInt(r.w);
            const dy: f32 = @floatFromInt(r.h);
            boxes[i] = .{ 2 * x / w - 1, 2 * y / h - 1, 2 * dx / w, 2 * dy / h };
        }
        var c = begin(d);
        c.program(.blit, .replace);
        c.output(target);
        c.volume(.{ .width = w, .height = h });
        c.scissor(.{ .w = @intCast(width), .h = @intCast(height) });
        c.bind(8, 0, &.{source});
        c.push(boxes);
        c.batch(4, @intCast(rects.len));
        c.bind(8, 0, &.{null});
        c.output(null);
    }

    pub fn batch(c: Commands, comptime vertices: u32, count: u32) void {
        const Draw = fn (Ref, u32, u32, u32, u32) callconv(.winapi) void;
        call(c.d.ctx, 21, Draw)(c.d.ctx, vertices, count, 0, 0);
    }

    pub fn quad(c: Commands, vertices: u32) void {
        const Draw = fn (Ref, u32, u32) callconv(.winapi) void;
        call(c.d.ctx, 13, Draw)(c.d.ctx, vertices, 0);
        c.bind(8, 0, &.{ null, null, null });
    }
};
