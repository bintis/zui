// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const profile = @import("profile.zig");
const options = @import("options");
const Io = std.Io;
const hash = std.hash.Wyhash;
const Scene = zui.Scene;
const Allocator = std.mem.Allocator;
const Work = if (@hasDecl(zui, "Replay")) zui.Replay else Legacy;
pub const zui_native_renderer = options.native_renderer;
const size = zui.Rect{ .w = 1920, .h = 1080 };
const Case = enum { still, local, scroll, order, motion, layers };
const counts = [_]u32{ 32, 256, 1024 };
const profile_names = [_][]const u8{ "items", "end", "animate", "records", "steps", "total" };
const colors = [_]zui.Color{ .{ 0.1, 0.2, 0.3, 1 }, .{ 0.8, 0.2, 0.6, 1 } };
const ink = zui.Color{ 0.8, 0.8, 0.8, 1 };
const ns = std.time.ns_per_s;

const Legacy = struct {
    const Textures = @typeInfo(@FieldType(Scene, "textures")).pointer.child;
    const Canvas = zui.Canvas;
    const Transforms = @typeInfo(@FieldType(Canvas, "transforms")).array.child;
    const Motions = @typeInfo(@FieldType(Canvas, "motions")).array.child;
    const Steps = @FieldType(Canvas, "steps");

    textures: Textures,
    scene: Scene,
    steps: Steps = .empty,
    transforms: Transforms = .empty,
    motions: Motions = .empty,

    pub fn open(self: *Legacy, alloc: Allocator) !void {
        self.* = .{ .textures = try Textures.init(alloc), .scene = undefined };
        self.scene = Scene.init(alloc, &self.textures, 0);
    }

    pub fn close(self: *Legacy) void {
        const alloc = self.scene.gpa;
        self.steps.deinit(alloc);
        self.motions.deinit(alloc);
        self.transforms.deinit(alloc);
        self.scene.deinit();
        self.textures.deinit();
    }

    pub fn next(self: *Legacy) void {
        self.textures.running = false;
        self.textures.frame += 1;
        self.scene.damage.clearRetainingCapacity();
        self.scene.whole = false;
        self.scene.moved = false;
        self.scene.fresh = false;
        self.steps.clearRetainingCapacity();
    }
};

fn now(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

fn f(x: anytype) f32 {
    return @floatFromInt(x);
}

fn rectangle(x: f32, y: f32, w: f32, h: f32) zui.Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn fill(s: *Scene, tag: u32, shape: zui.Rect, color: zui.Color) void {
    s.item(tag, .{ .box = .{
        .rect = shape,
        .radii = .{ 2, 3, 5, 4 },
        .fill = .{ .color = color },
    } });
}

fn populate(s: *Scene, kind: Case, groups: u32, tick: u32) void {
    const step = tick % 240;
    const limit = @min(groups / 16 * 38 - 44, 600);
    const offset: f32 = if (kind == .scroll) f(@min(step, 240 - step) * limit / 120) else 0;
    const edit = tick % groups;
    const swapping = kind == .order and tick % 2 == 1;
    s.begin();
    s.push(1, .{ .clip = .{ .rect = size } });
    for (0..groups) |entry| {
        const i: u32 = @intCast(entry);
        const id = if (swapping and i < groups / 4) i ^ 1 else i;
        const x = f(i % 16) * 119;
        const y = f(i / 16) * 38 - offset;
        const clip = zui.Clip{ .rect = rectangle(1, 1, 113, 33), .radius = 6 };
        const layered = kind == .layers and i % 7 == 0;
        s.push(id + 10, .{
            .transform = .{ 1, 0, 0, 1, x, y },
            .clip = if (layered or i % 8 == 0) clip else null,
            .blur = if (layered) 4 else 0,
            .alpha = if (layered) 0.8 else 1,
        });
        const changed = kind == .local and i == edit;
        const source = id * 3 + 20_000;
        fill(s, source, rectangle(0, 0, 115, 34), colors[id % 2]);
        const span = f(id % 55) + if (changed) @as(f32, 7) else 30;
        fill(s, source + 1, rectangle(8, 9, span, 7), ink);
        fill(s, source + 2, rectangle(10, 20, 7, 8), colors[(id + 1) % 2]);
        s.pop();
    }
    s.pop();
}

fn fingerprint(work: *const Work) u64 {
    const scene = &work.scene;
    var state = hash.init(scene.step_ns);
    const tables = .{
        scene.now.instances.items, scene.now.clips.items, work.transforms.items,
        work.motions.items,        scene.damage.items,
    };
    inline for (tables) |values| state.update(std.mem.sliceAsBytes(values));
    for (work.steps.items) |step| {
        const words: [3]u32 = switch (step) {
            .draw => |draw| .{ 0, draw.first, draw.count },
            .layer => |at| .{ 1, at, 0 },
            .backdrop => |at| .{ 2, at, 0 },
        };
        state.update(std.mem.asBytes(&words));
    }
    return state.final();
}

const Sample = struct {
    identity: u64,
    phases: [profile_names.len]u64,
    instances: usize,
    regions: usize,
    commands: usize,
    allocations: u64,
    live: u64,
};

fn evaluate(io: Io, work: *Work, kind: Case, groups: u32, tick: u32) !Sample {
    const scene = &work.scene;
    const stamp = ns + @as(u64, tick) * 8_333_333;
    const before = profile.start();
    const a = now(io);
    work.next();
    populate(scene, kind, groups, tick);
    const b = now(io);
    scene.end();
    if (scene.failed) return error.DroppedBuild;
    const c = now(io);
    if (kind == .motion and tick % 79 == 0) {
        try scene.animate(21, .{
            .property = .translation,
            .from = .{ 0, 0 },
            .to = .{ 11, 26 },
            .curve = .{ .cubic = .{ 0.2, 0.3, 0.6, 1 } },
            .duration_ms = 257,
            .alternate = true,
            .repeat = 2,
        }, stamp);
    }
    _ = scene.advance(stamp);
    const d = now(io);
    try scene.records(ns, &work.transforms, &work.motions);
    const e = now(io);
    const column = f(tick % 16) * 119;
    const region = if (kind == .local) rectangle(column, 0, 119, 1080) else size;
    try scene.steps(region, null, &work.steps);
    const end = now(io);
    const after = profile.start();
    if (scene.now.instances.items.len != groups * 3 or work.steps.items.len == 0) {
        return error.WrongWorkload;
    }
    return .{
        .identity = fingerprint(work),
        .phases = .{ b - a, c - b, d - c, e - d, end - e, end - a },
        .instances = scene.now.instances.items.len,
        .regions = scene.damage.items.len,
        .commands = work.steps.items.len,
        .allocations = if (profile.enabled) after.calls - before.calls else 0,
        .live = if (profile.enabled) after.live else 0,
    };
}

fn send(io: Io, out: Io.File, comptime fmt: []const u8, args: anytype) !void {
    var buf: [512]u8 = undefined;
    const row = try std.fmt.bufPrint(&buf, fmt ++ "\n", args);
    try out.writeStreamingAll(io, row);
}

fn series(io: Io, out: Io.File, kind: Case, n: u32, round: usize, samples: []Sample) !void {
    var work: Work = undefined;
    try work.open(profile.heap);
    defer work.close();
    for (0..128) |i| _ = try evaluate(io, &work, kind, n, @intCast(i));
    for (samples, 128..) |*sample, tick| {
        sample.* = try evaluate(io, &work, kind, n, @intCast(tick));
    }
    for (samples, 128..) |sample, tick| {
        const fmt = "logic,{s},{d},{d},{d},{x},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}";
        const p = sample.phases;
        const id = .{ @tagName(kind), n, round, tick, sample.identity };
        const calls = .{ sample.instances, sample.regions, sample.commands };
        const times = .{ p[0], p[1], p[2], p[3], p[4], p[5], sample.allocations, sample.live };
        try send(io, out, fmt, id ++ calls ++ times);
    }
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedOutputRoundsAndSamples;
    const io = init.io;
    const rounds = try std.fmt.parseInt(u32, args[2], 10);
    const count = try std.fmt.parseInt(u32, args[3], 10);
    if (rounds == 0 or rounds > 50 or count == 0 or count > 65_536) return error.BadCount;
    const alloc = std.heap.c_allocator;
    const samples = try alloc.alloc(Sample, count);
    defer alloc.free(samples);
    const out = try Io.Dir.cwd().createFile(io, args[1], .{});
    defer out.close(io);
    const os = @tagName(@import("builtin").os.tag);
    try send(io, out, "scene,{s},{d},{d},{d}", .{
        os, @intFromBool(profile.enabled), rounds, count,
    });
    for (0..rounds) |r| {
        for (counts, 0..) |_, i| {
            const n = counts[(i + r) % counts.len];
            for (std.enums.values(Case)) |kind| try series(io, out, kind, n, r, samples);
        }
        if (profile.enabled and profile.start().live != 0) return error.Leak;
    }
    try send(io, out, "done", .{});
}
