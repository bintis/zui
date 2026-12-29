// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const model = @import("scene.zig");
const Scene = model.Scene;
const layers = @import("backends/layers.zig");
const surf = @import("surface.zig");
const coverage_mod = @import("damage.zig");
const Allocator = std.mem.Allocator;
const zui = @import("root.zig");

pub const State = enum { ready, stale, busy, paused, detached, lost };

pub const Status = struct {
    state: State,
    display: bool,
    upload: bool,
    unread: usize,
    generation: u64,
    device_generation: u64,
    submitted: u64,
};

pub const Presentation = enum {
    unavailable,
    fifo,
    mailbox,
    dxgi_interval_0,
    dxgi_interval_1,
    core_animation,
    dma_buf,
};

pub const Capabilities = struct {
    backend: zui.Backend,
    present: Presentation,
    transparent: bool,
    readback: bool,
    bc7: bool,
    gpu_timing: bool,
    dma_buf: bool,
    dxgi_shared: bool,
    iosurface: bool,
    pipeline_cache: bool,
    export_dma_buf: bool,
    max_image_dimension: u32,
    partial_copy: bool,
    dirty_present: bool,
};

pub const Optimizations = struct {
    partial_copy: bool = true,
    retained_raster: bool = true,
    scroll: bool = true,
    glass: bool = true,
};

pub const Fallback = enum { none, disabled, reset, invalid, area, fragmented, unsupported, failed };

pub const Diagnostics = struct {
    phases: [9]u64 = @splat(0),
    uploaded_bytes: usize = 0,
    staged_bytes: usize = 0,
    raster_pixels: u64 = 0,
    redrawn_pixels: u64 = 0,
    changed_pixels: u64 = 0,
    copied_pixels: u64 = 0,
    present_pixels: u64 = 0,
    scroll_pixels: u64 = 0,
    blur_passes: u32 = 0,
    cache_hits: u32 = 0,
    text_rasters: u32 = 0,
    new_surfaces: u32 = 0,
    active_layers: usize = 0,
    rebuilt_layers: u32 = 0,
    surface_bytes: u64 = 0,
    surface_peak: u64 = 0,
    presented: bool = false,
    fallback: Fallback = .none,
};

pub const Session = struct {
    visible: bool = true,
    detached: bool = false,
    busy: bool = false,
    generation: u64 = 0,
    submitted: u64 = 0,
    options: Optimizations = .{},
    metrics: Diagnostics = .{},
    clear: zui.Color = @splat(0),

    pub fn paused(self: *const Session, size: zui.Size) bool {
        return !self.visible or size.width == 0 or size.height == 0 or
            !(size.scale > 0 and std.math.isFinite(size.scale));
    }

    pub fn state(self: *const Session, size: zui.Size, lost: bool, stale: bool) State {
        if (lost) return .lost;
        if (self.detached) return .detached;
        if (self.paused(size)) return .paused;
        if (self.busy) return .busy;
        return if (stale) .stale else .ready;
    }

    pub fn report(
        self: *const Session,
        current: State,
        changed: bool,
        uploads: bool,
        unread: usize,
        device: u64,
    ) Status {
        return .{
            .state = current,
            .display = changed,
            .upload = uploads,
            .unread = unread,
            .generation = self.generation,
            .device_generation = device,
            .submitted = self.submitted,
        };
    }

    pub fn reuseLayer(self: *Session, matched: bool) bool {
        self.metrics.active_layers += 1;
        if (matched and self.options.retained_raster) {
            self.metrics.cache_hits += 1;
            return true;
        }
        self.metrics.rebuilt_layers += 1;
        return false;
    }

    pub fn accepted(self: *Session) void {
        self.submitted +%= 1;
        self.busy = false;
        self.metrics.presented = true;
    }
};

pub fn cleared(blended: bool, background: zui.Color) [4]f32 {
    const a = if (blended) std.math.clamp(background[3], 0, 1) else 1;
    return .{ background[0] * a, background[1] * a, background[2] * a, a };
}

pub const idle = zui.Frame{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
pub const epoch_limit_ns = 1000 * std.time.ns_per_s;

pub fn sample(c: anytype, now_ns: u64) bool {
    const t = &c.atlas.textures;
    t.start();
    t.frame += 1;
    var active = false;
    for (&c.scenes) |*s| active = s.advance(now_ns) or active;
    if (now_ns -% c.epoch_ns > epoch_limit_ns) {
        c.epoch_ns = now_ns;
        for (&c.scenes) |*s| s.moved = true;
    }
    const seconds: f64 = @floatFromInt(now_ns -% c.epoch_ns);
    c.now = @floatCast(seconds / std.time.ns_per_s);
    return active;
}

pub fn finish(c: anytype, shown: *zui.Frame, active: bool) void {
    const t = c.target;
    const pending = c.atlas.textures.pending();
    shown.more = active or pending or t.changed() or t.unread > 0;
    for (&c.scenes) |*s| shown.step_ns = @min(shown.step_ns, s.step_ns);
    shown.clear = t.blended;
}

pub fn needsDisplay(c: anytype) bool {
    if (c.target.changed()) return true;
    for (&c.scenes) |*s| {
        if (s.whole or s.damage.items.len > 0) return true;
    }
    return false;
}

pub fn pixels(rects: []const zui.Box, w: u32, h: u32) u64 {
    if (rects.len == 0) return @as(u64, w) * h;
    return @import("presentation.zig").area(rects);
}

pub fn gather(c: anytype) void {
    const t = c.target;
    const scale = c.size.scale;
    for (&c.scenes) |*s| {
        t.whole = t.whole or s.whole;
        for (s.damage.items) |rect| c.damage(rect);
        s.damage.clearRetainingCapacity();
        s.whole = false;
    }
    var grew = !t.whole and t.damaged > 0;
    while (grew) {
        grew = false;
        for (&c.scenes) |*s| for (s.now.nodes.items, 0..) |*n, at| {
            if (!n.hasBackdrop()) continue;
            const pad: f32 = if (n.effect != model.none) pad: {
                const e = &s.now.effects.items[n.effect];
                if (!e.reads()) continue;
                const reach = e.padPixels(scale);
                break :pad @floatFromInt(if (e.* == .glass) reach else @max(reach, 1));
            } else @ceil(n.backdrop_blur * scale);
            const rect = c.edge(s.clipped(@intCast(at))).rect;
            if (rect.w <= 0 or rect.h <= 0) continue;
            if (t.complete(c.deviceBox(model.widen(rect, pad / scale)))) grew = true;
        };
    }
}

pub fn Access(comptime Canvas: type) type {
    return struct {
        pub fn layerFit(c: *const Canvas, s: *const Scene, at: u16) layers.Fit {
            return layers.layerFit(c, s, at);
        }

        pub fn edge(c: *const Canvas, k: ?zui.Clip) zui.Clip {
            const s = c.size.scale;
            const w: f32 = @floatFromInt(c.target.width);
            const h: f32 = @floatFromInt(c.target.height);
            return k orelse .{ .rect = .{ .w = w / s, .h = h / s } };
        }

        pub fn logical(c: *const Canvas, sides: @Vector(4, f32)) zui.Rect {
            const at = sides / @as(@Vector(4, f32), @splat(c.size.scale));
            return .{ .x = at[0], .y = at[1], .w = at[2], .h = at[3] };
        }

        pub fn hit(c: *const Canvas, point: [2]f32) ?zui.Hit {
            return @import("frame_view.zig").pick(c.size, &c.scenes, point);
        }

        pub fn scene(c: *Canvas, index: u8) *Scene {
            return &c.scenes[index];
        }

        pub fn damage(c: *Canvas, rect: zui.Rect) void {
            c.target.addDamage(c.deviceBox(rect));
        }

        pub fn damageAll(c: *Canvas) void {
            gather(c);
        }

        pub fn deviceBox(c: *const Canvas, r: zui.Rect) [4]i32 {
            return coverage_mod.deviceBox(r, c.size.scale);
        }

        pub fn pictureFullRes(
            c: *Canvas,
            key: []const u8,
            input: zui.Pixels,
            opts: surf.SurfaceOptions,
        ) Allocator.Error!void {
            return c.atlas.pictureFullRes(key, input, opts);
        }

        pub fn updateStream(c: *Canvas, key: []const u8, input: zui.Pixels) Allocator.Error!void {
            return c.atlas.updateStream(key, input);
        }

        pub fn importExternal(c: *Canvas, key: []const u8, desc: surf.ExternalTexture) !void {
            return c.atlas.importExternal(key, desc);
        }

        pub fn importKeyed(
            c: *Canvas,
            key: []const u8,
            desc: surf.ExternalTexture,
            keys: surf.DxgiKeys,
        ) !void {
            return c.atlas.importKeyed(key, desc, keys);
        }

        pub fn dropPicture(c: *Canvas, key: []const u8) void {
            c.atlas.dropPicture(key);
        }

        pub fn picture(c: *Canvas, key: []const u8, p: zui.Pixels) std.mem.Allocator.Error!void {
            return c.atlas.picture(key, p);
        }

        pub fn pictureSize(c: *const Canvas, key: []const u8) ?[2]u32 {
            return c.atlas.pictureSize(key);
        }

        pub fn glyphPage(c: *Canvas, colored: bool) ?u32 {
            return c.atlas.glyphPage(colored);
        }

        pub fn glyphUpdate(
            c: *Canvas,
            page: u32,
            x: u32,
            y: u32,
            width: u32,
            height: u32,
            data: []const u8,
            row: u32,
        ) void {
            c.atlas.glyphUpdate(page, x, y, width, height, data, row);
        }

        pub fn glyphDrop(c: *Canvas, page: u32) void {
            c.atlas.glyphDrop(page);
        }

        pub fn scroll(c: *Canvas, input: zui.Scroll) void {
            c.bands.request(c, input, c.capabilities().backend == .ca);
        }

        pub fn setOptimizations(c: *Canvas, options: Optimizations) void {
            c.target.session.options = options;
        }

        pub fn setVisible(c: *Canvas, visible: bool) void {
            const session = &c.target.session;
            if (session.visible == visible) return;
            session.visible = visible;
            session.busy = false;
            c.target.whole = true;
        }
    };
}

test "visibility and zero extents do not consume a submission" {
    const valid = zui.Size{ .width = 100, .height = 70, .scale = 1.5 };
    var s = Session{};
    try std.testing.expectEqual(State.stale, s.state(valid, false, true));
    s.busy = true;
    try std.testing.expectEqual(State.busy, s.state(valid, false, false));
    s.visible = false;
    try std.testing.expectEqual(State.paused, s.state(valid, false, false));
    s.detached = true;
    try std.testing.expectEqual(State.detached, s.state(valid, false, true));
    try std.testing.expectEqual(State.lost, s.state(valid, true, true));
    try std.testing.expectEqual(0, s.submitted);
    s = .{};
    var empty = valid;
    empty.height = 0;
    try std.testing.expectEqual(State.paused, s.state(empty, false, false));
    try std.testing.expectEqual(State.ready, s.state(valid, false, false));
    s.accepted();
    try std.testing.expectEqual(1, s.submitted);
}
