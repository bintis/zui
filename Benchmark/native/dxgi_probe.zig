// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const signals = @import("signals.zig");
const Io = std.Io;
const Str = []const u8;
const Ref = ?*anyopaque;
const alloc = std.heap.c_allocator;
const Target = @typeInfo(@FieldType(zui.Canvas, "target")).pointer.child;
const Device = @typeInfo(@FieldType(Target, "device")).pointer.child;
const Action = enum { idle, busy, occluded, rejected, surface, lost };
const Rect = struct {
    offset: struct { x: i32, y: i32 },
    extent: struct { width: u32, height: u32 },
};
const Texture = extern struct {
    width: u32,
    height: u32,
    mips: u32 = 1,
    layers: u32 = 1,
    format: u32 = 87,
    samples: u32 = 1,
    quality: u32 = 0,
    usage: u32 = 3,
    bind: u32 = 0,
    access: u32 = 0x20000,
    misc: u32 = 0,
};
const Mapped = extern struct { ptr: [*]const u8, pitch: u32, stride: u32 };

var pending: Action = .idle;
var running: ?*Proof = null;

pub fn method(obj: Ref, comptime slot: usize, comptime Sig: type) *const Sig {
    const table: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj.?));
    return @ptrCast(@alignCast(table.*[slot]));
}

fn drop(obj: Ref) void {
    if (obj != null) _ = method(obj, 2, fn (Ref) callconv(.winapi) u32)(obj);
}

fn snapshot(d: *Device, resource: Ref, w: u32, h: u32, pixels: []u8) !void {
    const Map = fn (Ref, Ref, u32, u32, u32, *Mapped) callconv(.winapi) i32;
    const Unmap = fn (Ref, Ref, u32) callconv(.winapi) void;
    var view: Mapped = undefined;
    const ctx = d.ctx;
    const hr = method(ctx, 14, Map)(ctx, resource, 0, 1, 0x100000, &view);
    if (hr != 0) return error.UnreadableSurface;
    defer method(ctx, 15, Unmap)(ctx, resource, 0);
    const stride = @as(usize, w) * 4;
    if (view.pitch < stride or pixels.len != h * stride) return error.RowLength;
    for (0..h) |y| {
        @memcpy(pixels[y * stride ..][0..stride], (view.ptr + y * view.pitch)[0..stride]);
    }
}

pub const Proof = struct {
    target: *Target,
    io: Io,
    file: Io.File,
    swap: Ref = null,
    canvas: Ref = null,
    bytes: []u8 = &.{},
    previous: []u8 = &.{},
    first: bool = true,
    called: bool = false,
    generation: u64 = 0,
    frame: usize = 0,
    hints: [32]Rect = undefined,
    hinted: usize = 0,

    pub fn open(cv: *zui.Canvas, io: Io, path: Str) !*Proof {
        if (running != null) return error.NotIsolated;
        const name = try std.fmt.allocPrint(alloc, "{s}.window", .{path});
        defer alloc.free(name);
        const output = try Io.Dir.cwd().createFile(io, name, .{});
        errdefer output.close(io);
        const names = "scene,round,tick,swapchain,index,images,copies,copied_px,hints,hint_px," ++
            "outside_hint,swap,canvas,tap\n";
        try output.writeStreamingAll(io, names);
        const p = try alloc.create(Proof);
        p.* = .{ .target = cv.target, .io = io, .file = output };
        running = p;
        return p;
    }

    pub fn close(p: *Proof) void {
        running = null;
        drop(p.swap);
        drop(p.canvas);
        alloc.free(p.bytes);
        p.file.close(p.io);
        alloc.destroy(p);
    }

    fn capture(p: *Proof, d: *Device, src: Ref, dst: Ref, index: usize, params: anytype) !void {
        const t = p.target;
        if (p.generation != t.session.generation) {
            const desc = Texture{ .width = t.width, .height = t.height };
            const n = @as(usize, t.width) * t.height * 4;
            p.bytes = try alloc.realloc(p.bytes, 3 * n);
            p.previous = p.bytes[0..n];
            drop(p.swap);
            drop(p.canvas);
            p.swap = null;
            p.canvas = null;
            p.swap = try d.create(5, desc);
            p.canvas = try d.create(5, desc);
            p.first = true;
            p.generation = t.session.generation;
        }
        p.frame = index;
        p.hinted = params.count;
        if (p.hinted > p.hints.len) return error.ExcessHints;
        if (p.hinted > 0) {
            for (params.rects.?[0..p.hinted], p.hints[0..p.hinted]) |r, *out| {
                if (r.left < 0 or r.top < 0 or r.right > t.width or r.bottom > t.height)
                    return error.InvalidHint;
                if (r.left >= r.right or r.top >= r.bottom) return error.EmptyHint;
                out.* = .{
                    .offset = .{ .x = r.left, .y = r.top },
                    .extent = .{
                        .width = @intCast(r.right - r.left),
                        .height = @intCast(r.bottom - r.top),
                    },
                };
            }
        }
        const Copy = fn (Ref, Ref, Ref) callconv(.winapi) void;
        const copy = method(d.ctx, 47, Copy);
        copy(d.ctx, p.swap, dst);
        copy(d.ctx, p.canvas, src);
        p.called = true;
    }

    pub fn confirm(scene: Str, round: u32, tick: u32, tap: []const u8) !void {
        const p = running orelse return error.NoSurfaceCheck;
        if (!p.called) return error.NoWindowRead;
        const t = p.target;
        const w = t.width;
        const h = t.height;
        const n = @as(usize, w) * h * 4;
        if (n != tap.len or p.bytes.len != 3 * n) return error.UnexpectedSize;
        const from = p.bytes[n..][0..n];
        const to = p.bytes[n + n ..];
        try snapshot(t.device, p.canvas, w, h, from);
        try snapshot(t.device, p.swap, w, h, to);
        const hash = std.hash.Wyhash.hash;
        var hints: u64 = if (p.hinted == 0) @as(u64, w) * h else 0;
        for (p.hints[0..p.hinted]) |box| {
            hints += @as(u64, box.extent.width) * box.extent.height;
        }
        const missed = try signals.outside(p, to, w, h);
        const images = t.driver.chain.images;
        const copied = t.session.metrics.copied_pixels;
        const row = "{s},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{x},{x},{x}\n";
        var buf: [512]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, row, .{
            scene,  round,    tick,  p.generation, p.frame,     images,        @max(1, p.hinted),
            copied, p.hinted, hints, missed,       hash(0, to), hash(0, from), hash(0, tap),
        });
        try p.file.writeStreamingAll(p.io, line);
        if (!std.mem.eql(u8, from, to)) return error.IncompleteWindow;
        if (!std.mem.eql(u8, from, tap)) return error.IncompleteTap;
        if (missed != 0 or hints != copied) return error.IncompleteHint;
        @memcpy(p.previous, to);
        p.first = false;
        p.called = false;
    }
};

pub fn observe(d: *Device, src: Ref, dst: Ref, index: usize, params: anytype) ?i32 {
    const action = pending;
    pending = .idle;
    const code: u32 = switch (action) {
        .idle => {
            if (running) |p| p.capture(d, src, dst, index, params) catch |err| {
                std.debug.panic("DXGI inspection failed {t}", .{err});
            };
            return null;
        },
        .busy => 0x887a000a,
        .occluded => 0x087a0001,
        .rejected => 0x8007000e,
        .surface => 0x887a0026,
        .lost => 0x887a0005,
    };
    return @bitCast(code);
}

pub fn run(host: anytype, out: anytype) !void {
    const cv = host.canvas;
    const n = @as(usize, host.size.width) * host.size.height * 4;
    const data = try alloc.alloc(u8, n);
    defer alloc.free(data);
    @memset(data, 0);
    _ = try cv.tapped();
    signals.build(cv, 0);
    const first = try signals.submit(host, out.io, 0);
    if (!first.drawn or first.rects.len != 0) return error.InitialFrame;
    try signals.read(host, out.io, 0, data, true);
    defer pending = .idle;
    const actions = [_]Action{ .busy, .occluded, .rejected, .surface, .lost };
    for (actions, 1..) |action, i| {
        const order: u32 = @intCast(i);
        signals.build(cv, order);
        const prior = cv.status();
        pending = action;
        const sample = cv.frame((@as(u64, order) + 1) * std.time.ns_per_s, signals.black);
        const state = cv.status();
        try out.send("signal,{s},{d},{d},{d},{d},{d},{s}", .{
            @tagName(action),               @intFromBool(sample.drawn), @intFromBool(sample.more),
            @intFromBool(pending == .idle), state.unread,               sample.rects.len,
            @tagName(state.state),
        });
        if (pending != .idle or sample.drawn) return error.SignalMissed;
        if (state.submitted != prior.submitted or state.unread != 0) return error.LostQueue;
        const expected: zui.State = switch (action) {
            .busy, .occluded => .busy,
            .surface => .detached,
            .lost => .lost,
            .rejected => .stale,
            .idle => unreachable,
        };
        if (state.state != expected or !state.display) return error.State;
        if (action == .surface) {
            cv.detach();
            try cv.attach(host.surface);
        }
        if (action != .lost) {
            const accepted = try signals.submit(host, out.io, order);
            const full = action == .surface or action == .rejected;
            if (!accepted.drawn or (full and accepted.rects.len > 0)) return error.NoRecovery;
            try signals.read(host, out.io, order, data, full);
        } else if (sample.more or cv.frame(0, signals.black).drawn) return error.UnexpectedRetry;
        try out.send("case,{s},1", .{@tagName(action)});
    }
}
