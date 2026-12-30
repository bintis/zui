// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const zui = @import("../../root.zig");
const native = @import("../native.zig");
const types = native.Backend(@This());
const api = @import("abi.zig");
const resources = @import("resources.zig");
const Tiles = @import("tiles.zig");
pub const Canvas = types.Canvas;
pub const Atlas = types.Atlas;
pub const Target = types.Target;
pub const Device = resources.Device;
pub const Image = resources.Image;
pub const Stage = resources.Stage;
pub const HostHeap = @import("../../host_heap.zig").HostHeap;
pub const pipeline_cache = @import("../../cache_header.zig");

pub const Driver = struct {
    tiles: Tiles = .{},

    pub fn prepare(self: *Driver, t: *Target, surface: zui.Surface, size: zui.Size) !void {
        if (@max(size.width, size.height) > t.device.max_image_dim) return error.Unavailable;
        try self.tiles.tree.prepare(surface.window, size);
        t.blended = if (api.native) api.msg(u8, surface.window, "isOpaque", .{}) == 0 else true;
    }

    pub fn probe(self: *Driver, _: *Target) !void {
        if (self.tiles.tree.host == null) return error.SurfaceLost;
        if (!api.mainThread()) return error.Unavailable;
    }

    pub fn detach(self: *Driver, t: *Target) void {
        self.tiles.tree.detach();
        self.tiles.trim(t.gpa);
        t.canvas.free(t.device);
    }

    pub fn close(self: *Driver, t: *Target) void {
        self.tiles.close(t.gpa);
    }

    pub fn elapsed(_: *Driver, _: *Target) u64 {
        return 0;
    }

    pub fn prune(self: *Driver, t: *Target) void {
        self.tiles.tree.buffers.trim(t.gpa, 0);
    }

    pub fn rest(self: *Driver, c: *Canvas) bool {
        const pool = &self.tiles.tree.buffers;
        if (pool.used > pool.limit) pool.trim(c.gpa, pool.limit);
        if (!self.tiles.tree.front_resolved) self.tiles.paint.scratch.trim(c.gpa);
        return false;
    }

    pub fn trim(self: *Driver, t: *Target) void {
        self.tiles.trim(t.gpa);
        if (!t.taps.enabled) t.canvas.free(t.device);
    }

    pub fn largest(self: *const Driver) [5]native.Layer {
        return self.tiles.tree.largest();
    }

    pub fn account(self: *const Driver, _: *const Target, m: *zui.Memory) void {
        const paint = &self.tiles.paint;
        m.layers += self.tiles.tree.buffers.used + paint.scratch.bytes + paint.resident;
    }

    pub fn capabilities(_: *const Driver, t: *const Target) zui.Capabilities {
        return .{
            .backend = .ca,
            .transparent = t.blended,
            .present = .core_animation,
            .readback = true,
            .bc7 = false,
            .gpu_timing = false,
            .dma_buf = false,
            .dxgi_shared = false,
            .iosurface = zui.features.active.external_import,
            .pipeline_cache = false,
            .export_dma_buf = false,
            .max_image_dimension = t.device.max_image_dim,
            .partial_copy = false,
            .dirty_present = false,
        };
    }

    pub fn warm(self: *Driver, t: *Target, _: bool) !void {
        try self.tiles.paint.wants.ensureTotalCapacity(t.gpa, 8);
    }

    pub fn draw(self: *Driver, c: *Canvas, shown: *zui.Frame) !void {
        try self.tiles.draw(c, shown);
        const tree = &self.tiles.tree;
        if (tree.resolved != tree.front_resolved) c.target.whole = true;
    }

    pub fn present(self: *Driver, c: *Canvas, _: []const zui.Box) !void {
        const tree = &self.tiles.tree;
        errdefer tree.abort();
        try tree.publish(c.target, c.size);
    }
};
