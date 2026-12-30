// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");
const tex = @import("../textures.zig");
const common = @import("../frame.zig");
const Allocator = std.mem.Allocator;
const areas = @import("../damage.zig");
const shared = @import("shared.zig");
const readback = @import("readback.zig");
const model = @import("../scene.zig");
const Scroll = @import("../scroll.zig").State;
const publicError = shared.publicError;

pub const Layer = struct {
    key: u64 = 0,
    tag: zui.Tag = 0,
    box: [4]f32 = @splat(0),
    image: struct { width: u32 = 0, height: u32 = 0 } = .{},
    bytes: u64 = 0,

    pub fn held(layer: Layer) u64 {
        return layer.bytes;
    }

    pub fn rank(layer: Layer, top: *[5]Layer) void {
        var item = layer;
        for (top) |*entry| {
            if (item.bytes > entry.bytes) std.mem.swap(Layer, entry, &item);
        }
    }
};

const Phase = enum { upload, commands, acquire, draw, made, layers, submit, present, after };

pub fn Backend(comptime Impl: type) type {
    return struct {
        pub const Atlas = shared.Shared(Impl);
        pub const Target = struct {
            gpa: Allocator,
            device: *Impl.Device,
            driver: Impl.Driver = .{},
            canvas: Impl.Image = .{},
            surface: ?zui.Surface,
            options: zui.Options,
            session: common.Session = .{},
            width: u32,
            height: u32,
            damaged: usize = 0,
            damage: [areas.limit]zui.Box = undefined,
            whole: bool = true,
            stale: bool = true,
            blended: bool = false,
            unread: usize = 0,
            taps: readback.Queue(Impl.Stage) = .{},
            last_ns: u64 = 0,

            pub fn addDamage(t: *Target, raw: [4]i32) void {
                areas.admit(t, areas.fit(t, raw), true);
            }

            pub fn complete(t: *Target, raw: [4]i32) bool {
                return areas.complete(t, raw);
            }

            pub fn changed(t: *const Target) bool {
                return t.whole or t.stale or t.damaged != 0;
            }

            pub fn rects(t: *const Target) []const zui.Box {
                return if (t.whole) &.{} else t.damage[0..t.damaged];
            }

            pub fn bounds(t: *const Target) zui.Box {
                return .{ .x = 0, .y = 0, .w = t.width, .h = t.height };
            }

            pub fn mark(t: *Target, phase: Phase) void {
                const ns = readback.clock();
                t.session.metrics.phases[@backingInt(phase)] += ns -| t.last_ns;
                t.last_ns = ns;
            }

            fn reset(t: *Target) void {
                t.whole = true;
                t.stale = true;
                t.damaged = 0;
                t.session.busy = false;
                t.taps.complete = true;
            }

            fn ensure(t: *Target, size: zui.Size) !void {
                if (t.device.lost) return error.DeviceLost;
                const surface = t.surface orelse return error.SurfaceLost;
                if (t.stale) {
                    try t.driver.prepare(t, surface, size);
                    t.session.generation +%= 1;
                    t.stale = false;
                    t.whole = true;
                }
                try t.driver.probe(t);
                t.session.busy = false;
            }

            fn fail(t: *Target, err: anyerror) void {
                t.session.busy = err == error.Busy;
                switch (err) {
                    error.DeviceLost => t.device.lost = true,
                    error.SurfaceLost => t.session.detached = true,
                    error.Busy => {},
                    else => t.reset(),
                }
                t.session.metrics.fallback = .failed;
            }
        };

        pub const Canvas = struct {
            gpa: Allocator,
            atlas: *Atlas,
            target: *Target,
            size: zui.Size,
            seat: u3,
            owns: bool = false,
            coverage: areas.View = undefined,
            scenes: [tex.canvas_scenes]model.Scene = undefined,
            steps: std.ArrayList(model.Step) = .empty,
            transforms: [4]std.ArrayList(model.TransformRecord) = @splat(.empty),
            motions: [4]std.ArrayList(model.MotionRecord) = @splat(.empty),
            epoch_ns: u64 = 0,
            now: f32 = 0,
            bands: Scroll = .{},

            const Access = common.Access(Canvas);
            pub const scroll = Access.scroll;
            pub const picture = Access.picture;
            pub const pictureSize = Access.pictureSize;
            pub const glyphPage = Access.glyphPage;
            pub const glyphUpdate = Access.glyphUpdate;
            pub const glyphDrop = Access.glyphDrop;
            pub const setVisible = Access.setVisible;
            pub const setOptimizations = Access.setOptimizations;
            pub const hit = Access.hit;
            pub const scene = Access.scene;
            pub const damage = Access.damage;
            pub const damageAll = Access.damageAll;
            pub const deviceBox = Access.deviceBox;
            pub const pictureFullRes = Access.pictureFullRes;
            pub const updateStream = Access.updateStream;
            pub const importExternal = Access.importExternal;
            pub const importKeyed = Access.importKeyed;
            pub const dropPicture = Access.dropPicture;
            pub const edge = Access.edge;
            pub const layerFit = Access.layerFit;
            pub const logical = Access.logical;

            pub fn open(gpa: Allocator, surface: zui.Surface, size: zui.Size) zui.Error!*Canvas {
                const atlas = try Atlas.openOwned(gpa, surface.display);
                errdefer atlas.close();
                const opt = zui.Options{ .present = .mailbox, .spare = true };
                const c = try openShared(gpa, atlas, surface, size, opt);
                c.owns = true;
                return c;
            }

            pub fn openShared(
                gpa: Allocator,
                atlas: *Atlas,
                surface: zui.Surface,
                size: zui.Size,
                options: zui.Options,
            ) zui.Error!*Canvas {
                if (atlas.device.lost) return error.Unavailable;
                const seat = try atlas.seat();
                errdefer atlas.unseat(seat);
                const t = try gpa.create(Target);
                errdefer gpa.destroy(t);
                t.* = .{
                    .gpa = gpa,
                    .device = atlas.device,
                    .surface = surface,
                    .options = options,
                    .width = size.width,
                    .height = size.height,
                };
                const c = try gpa.create(Canvas);
                c.* = .{ .gpa = gpa, .atlas = atlas, .target = t, .seat = seat, .size = size };
                c.coverage = .bind(t, &c.size);
                for (&c.scenes, 0..) |*s, i| {
                    const index: u5 = @intCast(@as(u5, seat) * tex.canvas_scenes + i);
                    s.* = model.Scene.init(gpa, &atlas.textures, index);
                    s.scale = size.scale;
                    s.home = &c.coverage;
                }
                return c;
            }

            pub fn openExport(
                _: Allocator,
                _: *Atlas,
                _: *anyopaque,
                _: zui.Size,
                _: []const u64,
                _: zui.Options,
            ) zui.Error!*Canvas {
                return error.Unavailable;
            }

            pub fn buffers(_: *Canvas) []const zui.Buffer {
                return &.{};
            }

            pub fn released(_: *Canvas, _: u8) void {}

            pub fn close(c: *Canvas) void {
                const a = c.atlas;
                const t = c.target;
                const own = c.owns;
                for (&c.scenes) |*s| s.deinit();
                for (&c.transforms, &c.motions) |*transforms, *motions| {
                    transforms.deinit(c.gpa);
                    motions.deinit(c.gpa);
                }
                c.steps.deinit(c.gpa);
                t.taps.close(c.gpa, t.device);
                t.driver.close(t);
                t.canvas.free(t.device);
                a.unseat(c.seat);
                c.gpa.destroy(t);
                c.gpa.destroy(c);
                if (own) a.close();
            }

            pub fn resize(c: *Canvas, size: zui.Size) void {
                const t = c.target;
                if (std.meta.eql(c.size, size)) {
                    if (t.stale or !@hasDecl(Impl.Driver, "matches")) return;
                    if (t.driver.matches(size)) return;
                }
                c.size = size;
                t.width = size.width;
                t.height = size.height;
                t.reset();
                c.bands.invalidate();
                for (&c.scenes) |*s| s.scale = size.scale;
            }

            pub fn attach(c: *Canvas, surface: zui.Surface) zui.Error!void {
                if (c.target.device.lost) return error.Unavailable;
                if (c.target.surface != null) c.detach();
                c.target.surface = surface;
                c.target.session.detached = false;
                c.target.reset();
            }

            pub fn detach(c: *Canvas) void {
                const t = c.target;
                t.driver.detach(t);
                t.surface = null;
                t.session.detached = true;
                t.blended = false;
                t.reset();
                c.bands.invalidate();
            }

            pub fn pictureUse(c: *Canvas, key: []const u8) ?[2]u32 {
                return c.atlas.use(key) catch |err| {
                    c.target.fail(err);
                    return null;
                };
            }

            pub fn pictureRead(
                c: *Canvas,
                key: []const u8,
                size: [2]u32,
                levels: u8,
                file: anytype,
            ) !bool {
                return c.atlas.read(key, size, levels, file) catch |err| {
                    if (err == error.DeviceLost) c.target.device.lost = true;
                    return err;
                };
            }

            pub fn pictureTrim(c: *Canvas, limit_bytes: u64) void {
                c.atlas.pictureTrim(limit_bytes);
                c.atlas.collect();
                c.target.driver.prune(c.target);
            }

            pub fn rest(c: *Canvas) bool {
                const t = c.target;
                if (t.changed() or t.device.lost) return false;
                if (t.options.spare) c.atlas.spare(tex.rest_share);
                return t.driver.rest(c);
            }

            pub fn trim(c: *Canvas) Allocator.Error!void {
                const t = c.target;
                t.driver.trim(t);
                c.bands.invalidate();
                try c.atlas.trim();
            }

            pub fn largest(c: *const Canvas) [5]Layer {
                return c.target.driver.largest();
            }

            pub fn tapped(c: *Canvas) zui.Error!?zui.Tap {
                const t = c.target;
                if (t.device.lost) return error.Unavailable;
                return t.taps.read(t) catch |err| {
                    t.fail(err);
                    return publicError(err);
                };
            }

            pub fn warmGlass(c: *Canvas, see_through: bool) zui.Error!void {
                if (!zui.features.needs_glass_pipeline) return;
                c.target.driver.warm(c.target, see_through) catch |err| return publicError(err);
            }

            pub fn memory(c: *const Canvas) zui.Memory {
                const t = c.target;
                var m = zui.Memory{ .canvas = t.canvas.bytes, .taps = t.taps.memory() };
                t.driver.account(t, &m);
                c.atlas.account(&m);
                return m;
            }

            pub fn gpuTime(c: *Canvas) u64 {
                return c.target.driver.elapsed(c.target);
            }

            pub fn status(c: *const Canvas) zui.Status {
                const t = c.target;
                const state = t.session.state(c.size, t.device.lost, t.stale);
                const pending = c.atlas.textures.uploads.items.len != 0;
                const dirty = common.needsDisplay(c);
                return t.session.report(state, dirty, pending, t.unread, t.device.generation);
            }

            pub fn prepare(c: *Canvas) zui.Status {
                switch (c.status().state) {
                    .ready, .busy, .stale => c.target.ensure(c.size) catch |err| c.target.fail(err),
                    else => {},
                }
                return c.status();
            }

            pub fn capabilities(c: *const Canvas) zui.Capabilities {
                const t = c.target;
                var result = t.driver.capabilities(t);
                if (t.stale or t.session.detached or t.device.lost) {
                    result.present = .unavailable;
                    result.transparent = false;
                }
                return result;
            }

            pub fn diagnostics(c: *const Canvas) zui.Diagnostics {
                return c.target.session.metrics;
            }

            pub fn frame(c: *Canvas, now_ns: u64, background: zui.Color) zui.Frame {
                const t = c.target;
                const session = &t.session;
                session.metrics = .{};
                if (session.paused(c.size) or session.detached or t.device.lost) return common.idle;
                t.last_ns = readback.clock();
                defer c.atlas.textures.running = false;
                const active = common.sample(c, now_ns);
                var shown = common.idle;
                c.render(background, &shown) catch |err| {
                    c.bands.invalidate();
                    t.fail(err);
                };
                session.metrics.uploaded_bytes = @intCast(c.atlas.textures.uploaded);
                common.finish(c, &shown, active);
                if (session.detached or t.device.lost) shown.more = false;
                if (t.options.spare and !t.device.lost) {
                    c.atlas.spare(if (session.metrics.uploaded_bytes > 0) 8 else 4);
                }
                t.mark(.after);
                return shown;
            }

            fn render(c: *Canvas, background: zui.Color, shown: *zui.Frame) !void {
                const t = c.target;
                try c.atlas.upload(common.needsDisplay(c));
                c.damageAll();
                t.mark(.upload);
                const clear = common.cleared(t.blended, background);
                if (!std.meta.eql(clear, t.session.clear)) t.whole = true;
                if (!t.changed()) return;
                try t.ensure(c.size);
                try t.taps.prepare(t);
                t.mark(.acquire);
                t.session.clear = common.cleared(t.blended, background);
                try t.driver.draw(c, shown);
                const boxes = t.rects();
                t.mark(.draw);
                try t.driver.present(c, boxes);
                const ns = readback.clock();
                t.mark(.present);
                t.taps.publish(t, boxes, ns);
                t.session.metrics.redrawn_pixels = common.pixels(boxes, t.width, t.height);
                t.session.accepted();
                shown.drawn = true;
                shown.rects = boxes;
                t.whole = false;
                t.damaged = 0;
            }
        };
    };
}
