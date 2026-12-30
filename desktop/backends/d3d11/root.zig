// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const zui = @import("../../root.zig");
const native = @import("../native.zig");
const types = native.Backend(@This());
const Chain = @import("present.zig").Chain;
const ScenePass = @import("draw.zig");
const queries = @import("queries.zig");
pub const Canvas = types.Canvas;
pub const Atlas = types.Atlas;
pub const Target = types.Target;
pub const Device = @import("device.zig");
pub const Image = @import("resources.zig").Image;
pub const Stage = queries.Stage;
pub const HostHeap = @import("../../host_heap.zig").HostHeap;
pub const pipeline_cache = @import("../../cache_header.zig");

pub const Driver = struct {
    chain: Chain = .{},
    timer: queries.Timer = .{},
    paint: ScenePass = .{},

    pub fn matches(self: *const Driver, size: zui.Size) bool {
        return self.chain.matches(size.width, size.height);
    }

    pub fn prepare(self: *Driver, t: *Target, surface: zui.Surface, size: zui.Size) !void {
        const d = t.device;
        try d.verify();
        try self.chain.fit(d, surface.window, size.width, size.height, t.options.images);
        t.blended = self.chain.transparent();
        if (!self.timer.available) self.timer.init(d);
        _ = try t.canvas.resize(d, size.width, size.height, 1);
    }

    pub fn probe(self: *Driver, t: *Target) !void {
        try self.chain.probe();
        if (t.device.extension == null) t.whole = true;
    }

    pub fn detach(self: *Driver, t: *Target) void {
        self.chain.close(t.device);
    }

    pub fn close(self: *Driver, t: *Target) void {
        self.detach(t);
        self.timer.close();
        self.paint.close(t);
    }

    pub fn elapsed(self: *Driver, t: *Target) u64 {
        return self.timer.read(t.device);
    }

    pub fn prune(self: *Driver, t: *Target) void {
        self.paint.prune(t);
    }

    pub fn rest(self: *Driver, c: *Canvas) bool {
        return self.paint.rest(c);
    }

    pub fn trim(self: *Driver, t: *Target) void {
        self.paint.trim(t);
    }

    pub fn largest(self: *const Driver) [5]native.Layer {
        return self.paint.largest();
    }

    pub fn account(self: *const Driver, t: *const Target, m: *zui.Memory) void {
        _ = t;
        m.images = self.chain.images;
        m.swapchain = @as(u64, self.chain.width) * self.chain.height * m.images * 4;
        self.paint.account(m);
    }

    pub fn capabilities(self: *const Driver, t: *const Target) zui.Capabilities {
        return .{
            .backend = .d3d11,
            .transparent = t.blended,
            .present = Chain.mode(t.options.present),
            .readback = true,
            .bc7 = t.device.compressed,
            .gpu_timing = self.timer.available,
            .dma_buf = false,
            .dxgi_shared = zui.features.active.external_import,
            .iosurface = false,
            .pipeline_cache = false,
            .export_dma_buf = false,
            .max_image_dimension = t.device.max_image_dim,
            .partial_copy = self.chain.canPatch() and self.chain.matches(t.width, t.height),
            .dirty_present = true,
        };
    }

    pub fn warm(self: *Driver, t: *Target, _: bool) !void {
        try self.paint.warm(t.device);
    }

    pub fn draw(self: *Driver, c: *Canvas, shown: *zui.Frame) !void {
        const t = c.target;
        const d = t.device;
        self.timer.prepare(d);
        const partial = t.session.options.partial_copy and self.matches(c.size);
        if (partial and self.chain.small(t.rects())) d.record();
        self.timer.begin(d);
        errdefer self.abort(t);
        try self.paint.draw(c, shown);
    }

    pub fn present(self: *Driver, c: *Canvas, boxes: []const zui.Box) !void {
        errdefer self.abort(c.target);
        try self.chain.send(c.target, boxes, &self.timer);
        self.timer.accept();
    }

    fn abort(self: *Driver, t: *Target) void {
        const d = t.device;
        self.timer.end(d);
        if (!d.recording) return;
        self.timer.discard();
        d.abandon();
        self.paint.close(t);
        self.chain.retry = true;
    }
};
