// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const model = @import("../../scene.zig");
const areas = @import("../../damage.zig");
const pixels = @import("pixels.zig");
const Plane = pixels.Plane;
const V = pixels.V;
const Point = pixels.Point;
const pair = pixels.pair;
const all = pixels.all;
const real = pixels.real;
const clamp = pixels.clamp;
const raster = @import("raster.zig");
const Pass = raster.Pass;
const Tree = @import("tree.zig");
const Paint = @import("effects.zig");
const Region = zui.Region;
const View = zui.FrameView;
const Instance = model.Instance;
const Allocator = std.mem.Allocator;
const Runs = @import("runs.zig");
const Run = Runs.Run;
const Storage = @import("pool.zig").Storage;
const Tiles = @This();
const side = 256;

const Grid = struct {
    area: Region,
    x: i32 = 0,
    y: i32 = 0,
    serial: u32 = 0,

    fn next(self: *Grid) ?Region {
        if (self.y >= self.area.h) return null;
        const w = @min(self.area.w - self.x, side);
        const h = @min(self.area.h - self.y, side);
        const x = self.area.x + self.x;
        const y = self.area.y + self.y;
        self.x += w;
        if (self.x >= self.area.w) {
            self.x = 0;
            self.y += h;
        }
        self.serial += 1;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }
};

tree: Tree = .{},
paint: Paint = .{},
runs: Runs = .{},

pub fn trim(self: *Tiles, gpa: Allocator) void {
    self.paint.trim(gpa);
    self.runs.trim(gpa);
    self.tree.buffers.trim(gpa, 0);
}

pub fn close(self: *Tiles, gpa: Allocator) void {
    self.trim(gpa);
    self.tree.close(gpa);
}

fn acquire(self: *Tiles, c: anytype, area: Region) !*Storage {
    const w: u32 = @intCast(area.w);
    const h: u32 = @intCast(area.h);
    return self.tree.buffers.acquire(c.gpa, w, h);
}

fn item(key: Tree.Key, tile: Region, version: u64, slot: *Storage) Tree.Item {
    return .{
        .key = key,
        .version = version,
        .frame = tile,
        .content = slot,
        .source = slot.plane.bounds(),
    };
}

fn batch(self: *Tiles, c: anytype, run: Run, shown: *zui.Frame) !void {
    const metrics = &c.target.session.metrics;
    const view = c.scenes[run.key.scene].view();
    const items = run.range(view);
    var grid = Grid{ .area = run.bounds };
    while (grid.next()) |box| {
        var key = run.key;
        key.tile = grid.serial;
        const version = Runs.version(c, run, box);
        if (self.tree.prior(key)) |prev| {
            if (c.target.session.options.retained_raster and
                prev.version == version and prev.content != null)
            {
                const same = item(key, box, version, prev.content.?);
                try self.tree.append(c.gpa, same);
                metrics.cache_hits += 1;
                continue;
            }
        }
        const slot = try self.acquire(c, box);
        defer slot.release();
        const pass = Pass.init(slot.plane, box.x, box.y, c.size.scale);
        slot.plane.clear(pass.area, pixels.zero);
        raster.draw(pass, view, items, &c.atlas.arrays, shown);
        try slot.seal(c.target.device.space);
        try self.tree.append(c.gpa, item(key, box, version, slot));
        metrics.raster_pixels += @intCast(box.area());
        if (run.kind == .text) metrics.text_rasters += 1;
    }
}

fn shifted(r: Region, dx: i32, dy: i32) Region {
    return .{ .x = r.x + dx, .y = r.y + dy, .w = r.w, .h = r.h };
}

fn ring(self: *Tiles, c: anytype, key: Tree.Key, slot: *Storage, tile: Region) !void {
    const plan = &c.bands.plan;
    const all_parts = plan.map(plan.viewport);
    var piece_key = key;
    for (all_parts.parts()) |piece| {
        const screen = piece.screen;
        const ring_box = Region{ .x = piece.x, .y = piece.y, .w = screen.w, .h = screen.h };
        const section = tile.overlap(ring_box);
        if (section.area() == 0) continue;
        try self.tree.append(c.gpa, .{
            .key = piece_key,
            .version = c.target.session.submitted +% 1,
            .frame = shifted(section, screen.x - piece.x, screen.y - piece.y),
            .source = shifted(section, -tile.x, -tile.y),
            .content = slot,
        });
        piece_key.part += 1;
    }
}

fn band(self: *Tiles, c: anytype, run: Run, shown: *zui.Frame) !void {
    const metrics = &c.target.session.metrics;
    const plan = &c.bands.plan;
    var grid = Grid{ .area = .{ .w = run.bounds.w, .h = run.bounds.h } };
    while (grid.next()) |tile| {
        var key = run.key;
        key.tile = grid.serial;
        const old = self.tree.prior(key);
        var slot: ?*Storage = null;
        defer if (slot) |value| value.release();
        if (plan.reused() == 0) {
            slot = try self.acquire(c, tile);
        } else {
            if (old == null or old.?.content == null) return error.BandLost;
            const prior = old.?.content.?.plane;
            if (prior.width != tile.w or prior.height != tile.h) return error.BandLost;
        }
        for (plan.parts()) |edit| {
            const pieces = plan.map(edit);
            for (pieces.parts()) |part| {
                const screen = part.screen;
                const at = Region{ .x = part.x, .y = part.y, .w = screen.w, .h = screen.h };
                const section = tile.overlap(at);
                if (section.area() == 0) continue;
                if (slot == null) {
                    slot = try self.acquire(c, tile);
                    const prev = old.?.content.?;
                    const source = try prev.read();
                    defer prev.endRead();
                    source.copy(source.bounds(), slot.?.plane, 0, 0);
                    metrics.copied_pixels += @intCast(tile.area());
                }
                const x = screen.x - part.x + tile.x;
                const y = screen.y - part.y + tile.y;
                var pass = Pass.init(slot.?.plane, x, y, c.size.scale);
                pass.area = shifted(section, -tile.x, -tile.y);
                slot.?.plane.clear(pass.area, pixels.zero);
                try self.paint.scene(c, run.key.scene, pass, 0, shown);
                metrics.raster_pixels += @intCast(section.area());
            }
        }
        if (slot) |value| try value.seal(c.target.device.space);
        try self.ring(c, key, slot orelse old.?.content.?, tile);
    }
    metrics.scroll_pixels = plan.reused();
    if (plan.reused() > 0) metrics.cache_hits += 1;
}

fn previous(self: *Tiles, c: anytype, key: Tree.Key, box: Region) ?*Storage {
    const t = c.target;
    if (t.whole or !t.session.options.retained_raster) return null;
    const old = self.tree.prior(key) orelse return null;
    if (!std.meta.eql(old.frame, box) or old.content == null) return null;
    for (t.rects()) |dirty| if (areas.boxOf(dirty).meets(box)) return null;
    return old.content;
}

fn resolve(self: *Tiles, c: anytype, shown: *zui.Frame) !void {
    c.bands.invalidate();
    const t = c.target;
    const metrics = &t.session.metrics;
    self.tree.resolved = true;
    const screen = areas.boxOf(t.bounds());
    var grid = Grid{ .area = screen };
    var key = Tree.Key{ .owner = 0, .scene = 255, .run = 0, .tile = 0 };
    var update: Region = .{};
    while (grid.next()) |box| {
        key.tile = grid.serial;
        if (self.previous(c, key, box) != null) continue;
        update = if (update.area() == 0) box else update.join(box);
    }
    const enlarged = Paint.expand(c, update);
    const scratch = &self.paint.scratch;
    defer scratch.used = 0;
    var plane = Plane{};
    if (update.area() != 0) {
        plane = try scratch.obtain(c, @intCast(enlarged.w), @intCast(enlarged.h));
        const pass = Pass.init(plane, enlarged.x, enlarged.y, c.size.scale);
        plane.clear(pass.area, t.session.clear);
        metrics.raster_pixels += @intCast(pass.area.area());
        for (0..c.scenes.len) |i| try self.paint.scene(c, i, pass, null, shown);
    }
    grid = .{ .area = screen };
    while (grid.next()) |box| {
        key.tile = grid.serial;
        const version = t.session.submitted +% 1;
        if (self.previous(c, key, box)) |prev| {
            try self.tree.append(c.gpa, item(key, box, version, prev));
            metrics.cache_hits += 1;
            continue;
        }
        const slot = try self.acquire(c, box);
        defer slot.release();
        const source = shifted(box, -enlarged.x, -enlarged.y);
        plane.copy(source, slot.plane, 0, 0);
        try slot.seal(t.device.space);
        try self.tree.append(c.gpa, item(key, box, version, slot));
        metrics.copied_pixels += @intCast(box.area());
    }
}

fn compose(self: *Tiles, c: anytype, shown: *zui.Frame) !void {
    const scrolling = c.bands.begin(c);
    if (!try self.runs.gather(c, scrolling)) return error.TooManyLayers;
    for (self.runs.list.items) |run| switch (run.kind) {
        .native => try Runs.simple(&self.tree, c, run, shown),
        .text, .batch => try self.batch(c, run, shown),
        .band => try self.band(c, run, shown),
    };
}

pub fn draw(self: *Tiles, c: anytype, shown: *zui.Frame) !void {
    const count = self.tree.buffers.created;
    defer c.target.session.metrics.new_surfaces +|= self.tree.buffers.created -% count;
    try self.tree.start(c.gpa);
    errdefer self.tree.abort();
    c.steps.clearRetainingCapacity();
    if (try self.paint.begin(c)) return self.resolve(c, shown);
    self.compose(c, shown) catch |err| switch (err) {
        error.TooManyLayers, error.BandLost => {
            self.tree.abort();
            c.target.session.metrics.fallback = .area;
            try self.resolve(c, shown);
        },
        else => return err,
    };
}
