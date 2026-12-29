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
const areas = @import("../../damage.zig");
const history = @import("../../presentation.zig");
const app = @import("root");
const witness = if (@hasDecl(app, "zui_dxgi_probe")) app.zui_dxgi_probe else void;
const Library = @import("../../windows_library.zig").Library;

const Composition = struct {
    library: ?Library = null,
    device: Ref = null,
    target: Ref = null,
    visual: Ref = null,

    fn close(self: *Composition) void {
        if (self.target != null) {
            const Set = fn (Ref, Ref) callconv(.winapi) i32;
            _ = call(self.target, 3, Set)(self.target, null);
            _ = call(self.device, 3, fn (Ref) callconv(.winapi) i32)(self.device);
        }
        drop(self.visual);
        drop(self.target);
        drop(self.device);
        if (self.library) |*lib| lib.close();
        self.* = .{};
    }

    fn mount(self: *Composition, d: *Device, window: Ref, chain: Ref) api.Error!void {
        self.library = Library.open("dcomp.dll") catch return error.Unavailable;
        errdefer self.close();
        const Create = *const fn (Ref, *const api.Guid, *Ref) callconv(.winapi) i32;
        const make = self.library.?.lookup(Create, "DCompositionCreateDevice") orelse
            return error.Unavailable;
        try check(make(d.dxgi, &api.Guid.composition, &self.device));
        const Connect = fn (Ref, Ref, i32, *Ref) callconv(.winapi) i32;
        try check(call(self.device, 6, Connect)(self.device, window, 1, &self.target));
        const Layer = fn (Ref, *Ref) callconv(.winapi) i32;
        try check(call(self.device, 7, Layer)(self.device, &self.visual));
        const Set = fn (Ref, Ref) callconv(.winapi) i32;
        try check(call(self.visual, 15, Set)(self.visual, chain));
        try check(call(self.target, 3, Set)(self.target, self.visual));
        try check(call(self.device, 3, fn (Ref) callconv(.winapi) i32)(self.device));
    }
};

const Client = struct {
    width: u32,
    height: u32,
    transparent: bool,

    fn bounds(box: api.Rect, minimized: bool, style: i32) api.Error!Client {
        if (minimized or box.right <= 0 or box.bottom <= 0) return error.Busy;
        return .{
            .width = @intCast(box.right),
            .height = @intCast(box.bottom),
            .transparent = style & 0x00200000 != 0,
        };
    }

    fn read(window: Ref) api.Error!Client {
        var user = Library.open("user32.dll") catch return error.Unavailable;
        defer user.close();
        const Query = *const fn (Ref, *api.Rect) callconv(.winapi) i32;
        const Iconic = *const fn (Ref) callconv(.winapi) i32;
        const Style = *const fn (Ref, i32) callconv(.winapi) i32;
        const query = user.lookup(Query, "GetClientRect") orelse return error.Unavailable;
        const iconic = user.lookup(Iconic, "IsIconic") orelse return error.Unavailable;
        const style = user.lookup(Style, "GetWindowLongW") orelse return error.Unavailable;
        var box: api.Rect = undefined;
        if (query(window, &box) == 0) return error.SurfaceLost;
        return bounds(box, iconic(window) != 0, style(window, -20));
    }
};

pub const Chain = struct {
    handle: Ref = null,
    identity: Ref = null,
    buffer: Ref = null,
    padding: Ref = null,
    width: u32 = 0,
    height: u32 = 0,
    images: u32 = 0,
    history: history.History = .{},
    composition: Composition = .{},
    previous: ?u32 = null,
    rotation: enum { indexed, sequential, invalid } = .indexed,
    occluded: bool = false,

    fn release(self: *Chain) void {
        drop(self.padding);
        drop(self.buffer);
        self.padding = null;
        self.buffer = null;
    }

    pub fn close(self: *Chain, d: *Device) void {
        if (self.handle == null) return;
        self.composition.close();
        self.release();
        drop(self.identity);
        drop(self.handle);
        d.reset();
        self.* = .{};
    }

    fn interval(request: zui.Present) u32 {
        return @intFromBool(request == .fifo);
    }

    pub fn mode(request: zui.Present) zui.Presentation {
        return if (interval(request) == 0) .dxgi_interval_0 else .dxgi_interval_1;
    }

    pub fn transparent(self: *const Chain) bool {
        return self.composition.visual != null;
    }

    fn compose(self: *Chain, d: *Device, window: Ref, config: api.Swap) api.Error!Ref {
        var desc = config;
        desc.alpha = 1;
        const Make = fn (Ref, Ref, *const api.Swap, Ref, *Ref) callconv(.winapi) i32;
        var chain: Ref = null;
        try check(call(d.factory, 24, Make)(d.factory, d.gpu, &desc, null, &chain));
        errdefer drop(chain);
        try self.composition.mount(d, window, chain);
        return chain;
    }

    fn create(
        self: *Chain,
        d: *Device,
        window: Ref,
        config: api.Swap,
        direct: bool,
    ) api.Error!Ref {
        if (direct) {
            if (self.compose(d, window, config)) |chain| return chain else |err| {
                if (err != error.Unavailable) return err;
            }
        }
        const Make = fn (Ref, Ref, Ref, *const api.Swap, Ref, Ref, *Ref) callconv(.winapi) i32;
        var chain: Ref = null;
        const make = call(d.factory, 15, Make);
        try check(make(d.factory, d.gpu, window, &config, null, null, &chain));
        return chain;
    }

    pub fn fit(
        self: *Chain,
        d: *Device,
        window: Ref,
        w: u32,
        h: u32,
        images: u32,
    ) api.Error!void {
        if (window == null) return error.SurfaceLost;
        if (w == 0 or h == 0) return error.Busy;
        const client = try Client.read(window);
        const width = client.width;
        const height = client.height;
        if (@max(w, h, width, height) > d.max_image_dim) return error.Unavailable;
        const n = if (images == 0) 3 else std.math.clamp(images, 2, history.max_images);
        if (self.handle == null) {
            const config = api.Swap{ .width = width, .height = height, .count = n };
            self.handle = try self.create(d, window, config, client.transparent);
            self.identity = api.query(self.handle, &api.Guid.chain3);
        } else if (width != self.width or height != self.height or n != self.images) {
            self.release();
            d.reset();
            const Resize = fn (Ref, u32, u32, u32, u32, u32) callconv(.winapi) i32;
            try check(call(self.handle, 13, Resize)(self.handle, n, width, height, api.bgra, 0));
        }
        self.width = width;
        self.height = height;
        self.images = n;
        if (self.buffer == null) {
            const Get = fn (Ref, u32, *const api.Guid, *Ref) callconv(.winapi) i32;
            try check(call(self.handle, 9, Get)(self.handle, 0, &api.Guid.texture, &self.buffer));
        }
        if (width > w or height > h) {
            if (self.padding == null) self.padding = try d.view(9, self.buffer, null);
        } else {
            drop(self.padding);
            self.padding = null;
        }
        self.history.reset(n, @min(width, w), @min(height, h));
        self.previous = null;
        self.rotation = .indexed;
        self.occluded = false;
    }

    pub fn probe(self: *Chain) api.Error!void {
        if (!self.occluded) return;
        const Test = fn (Ref, u32, u32) callconv(.winapi) i32;
        const hr = call(self.handle, 8, Test)(self.handle, 0, 1);
        if (hr == api.occluded) return error.Busy;
        try check(hr);
        self.occluded = false;
    }

    fn index(self: *Chain) usize {
        const at = self.identity orelse return history.max_images;
        const get = call(at, 36, fn (Ref) callconv(.winapi) u32);
        return self.track(get(at));
    }

    fn track(self: *Chain, current: u32) usize {
        if (current >= self.images) self.rotation = .invalid;
        if (self.rotation == .invalid) return history.max_images;
        if (self.rotation == .indexed) {
            if (self.previous) |last| {
                if (current != (last + 1) % self.images) self.rotation = .sequential;
            }
        }
        return current;
    }

    pub fn matches(self: *const Chain, w: u32, h: u32) bool {
        return self.width == w and self.height == h;
    }

    pub fn canPatch(self: *const Chain) bool {
        return self.identity != null and self.rotation != .invalid;
    }

    pub fn send(
        self: *Chain,
        t: *@import("root.zig").Target,
        rects: []const zui.Box,
        timer: *@import("queries.zig").Timer,
    ) api.Error!void {
        const d = t.device;
        const src = t.canvas.handle;
        const session = &t.session;
        const index0 = self.index();
        const log = &self.history;
        log.record(rects.len == 0, rects);
        errdefer {
            log.finish(index0, false);
            log.pending.full(.failed);
        }
        const matched = self.matches(t.width, t.height);
        const partial = matched and session.options.partial_copy;
        const patch = if (self.rotation == .sequential)
            log.sequential(partial)
        else
            log.plan(index0, partial);
        const stats = &session.metrics;
        stats.fallback = patch.reason;
        stats.changed_pixels = history.area(log.pending.boxes());
        stats.copied_pixels = history.area(patch.boxes());
        var hints: [areas.limit]api.Rect = undefined;
        var params = api.Present{};
        if (!matched) {
            if (self.padding != null) d.clear(self.padding, @splat(0), &.{});
            d.copy(self.buffer, 0, 0, src, .of(0, 0, patch.width, patch.height));
        } else if (patch.whole) {
            d.copyAll(self.buffer, src);
        } else {
            for (patch.boxes(), 0..) |r, i| {
                const x: u32 = @intCast(r.x);
                const y: u32 = @intCast(r.y);
                d.copy(self.buffer, x, y, src, .of(x, y, r.w, r.h));
                hints[i] = .of(areas.boxOf(r));
            }
            params.count = @intCast(patch.damaged);
            params.rects = &hints;
        }
        timer.end(d);
        t.mark(.submit);
        const Show = fn (Ref, u32, u32, *const api.Present) callconv(.winapi) i32;
        const sync = interval(t.options.present);
        const result: ?i32 = if (witness != void)
            witness.observe(d, src, self.buffer, index0, params)
        else
            null;
        const hr = result orelse call(self.handle, 22, Show)(self.handle, sync, 8, &params);
        if (hr == api.occluded) {
            self.occluded = true;
            return error.Busy;
        }
        try check(hr);
        log.finish(index0, true);
        self.previous = @intCast(index0);
        stats.present_pixels = if (matched)
            stats.copied_pixels
        else
            @as(u64, self.width) * self.height;
    }
};

test "DXGI reports the interval passed to Present1 for both requests" {
    try std.testing.expectEqual(zui.Presentation.dxgi_interval_0, Chain.mode(.mailbox));
    try std.testing.expectEqual(zui.Presentation.dxgi_interval_1, Chain.mode(.fifo));
    try std.testing.expectEqual(0, Chain.interval(.mailbox));
    try std.testing.expectEqual(1, Chain.interval(.fifo));
}

test "DXGI keeps sequential coverage after a repeated index and rejects invalid identities" {
    var chain = Chain{ .images = 3 };
    try std.testing.expect(!chain.canPatch());
    var identity: u32 = 0;
    chain.identity = &identity;
    try std.testing.expect(chain.canPatch());
    for ([_]u32{ 2, 0, 1, 2 }) |at| {
        try std.testing.expectEqual(at, chain.track(at));
        try std.testing.expectEqual(.indexed, chain.rotation);
        chain.previous = at;
    }
    try std.testing.expectEqual(2, chain.track(2));
    try std.testing.expectEqual(.sequential, chain.rotation);
    try std.testing.expectEqual(0, chain.track(0));
    try std.testing.expectEqual(.sequential, chain.rotation);
    try std.testing.expect(chain.canPatch());
    try std.testing.expectEqual(history.max_images, chain.track(3));
    try std.testing.expectEqual(history.max_images, chain.track(1));
    try std.testing.expectEqual(.invalid, chain.rotation);
    try std.testing.expect(!chain.canPatch());
    chain = .{ .images = 3, .previous = 0 };
    try std.testing.expectEqual(2, chain.track(2));
    try std.testing.expectEqual(.sequential, chain.rotation);
}

test "DXGI client measurements exclude an iconic or empty window" {
    const bounds = api.Rect.of(.{ .w = 971, .h = 513 });
    const client = try Client.bounds(bounds, false, 0x00200000);
    try std.testing.expect(client.transparent);
    try std.testing.expectEqual(@as(u32, 971), client.width);
    try std.testing.expectEqual(@as(u32, 513), client.height);
    try std.testing.expect(!(try Client.bounds(bounds, false, 0)).transparent);
    try std.testing.expectError(error.Busy, Client.bounds(bounds, true, 0));
    try std.testing.expectError(error.Busy, Client.bounds(.of(.{ .w = 10 }), false, 0));
    try std.testing.expectError(error.Busy, Client.bounds(.of(.{ .h = 10 }), false, 0));
    const chain = Chain{ .width = client.width, .height = client.height };
    try std.testing.expect(!chain.matches(960, 540));
    try std.testing.expect(chain.matches(971, 513));
}
