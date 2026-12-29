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
const Hash = std.hash.Wyhash;
const feed = model.feed;
const Runs = @This();

const Kind = enum { native, text, batch, band };
pub const Run = struct {
    key: Tree.Key,
    bounds: Region,
    kind: Kind,
    first: u32 = 0,
    count: u32 = 0,

    pub fn range(r: Run, view: View) []const Instance {
        return view.instances[r.first..][0..r.count];
    }
};

list: std.ArrayList(Run) = .empty,
ids: std.AutoHashMapUnmanaged(u64, u32) = .empty,
area: u64 = 0,

pub fn trim(self: *Runs, gpa: Allocator) void {
    self.list.deinit(gpa);
    self.ids.deinit(gpa);
    self.* = .{};
}

fn groupPath(view: View, owner: u16, kind: Kind, i: usize) u64 {
    var hash = Hash.init(view.index);
    var up = owner;
    feed(&hash, kind);
    while (up != model.none) {
        const n = &view.nodes[up];
        feed(&hash, .{ n.tag, n.leaving });
        if (n.tag == 0) feed(&hash, up);
        up = n.parent;
    }
    const tag = if (i < view.item_tags.len) view.item_tags[i] else 0;
    feed(&hash, tag);
    return hash.final();
}

fn identify(self: *Runs, c: anytype, view: View, i: usize, kind: Kind) !Tree.Key {
    const path = groupPath(view, view.items[i].group, kind, i);
    const id = try self.ids.getOrPut(c.gpa, path);
    if (!id.found_existing) id.value_ptr.* = 0;
    const run = id.value_ptr.*;
    id.value_ptr.* += 1;
    const group = view.items[i].group;
    const tag = if (group == model.none) 0 else view.nodes[group].tag;
    return .{ .owner = path, .scene = view.index, .run = run, .tile = 0, .tag = tag };
}

fn category(view: View, i: usize, screen: Region, scale: f32) Kind {
    const e = view.items[i];
    const o = view.instances[e.first];
    if (o.kind == .mask) return .text;
    if (e.count != 1) return .batch;
    if (raster.direct(view, o, scale)) |box| {
        if (view.items.len <= 48 or box.area() * 3 > screen.area()) return .native;
    }
    return .batch;
}

pub fn gather(self: *Runs, c: anytype, scrolling: bool) !bool {
    self.list.clearRetainingCapacity();
    self.area = 0;
    const screen = areas.boxOf(c.target.bounds());
    const scale = c.size.scale;
    for (&c.scenes, 0..) |*s, scene| {
        const view = s.view();
        self.ids.clearRetainingCapacity();
        if (scrolling and scene == c.bands.active) {
            const band = c.bands.plan.viewport;
            try self.list.append(c.gpa, .{
                .kind = .band,
                .key = .{
                    .owner = 0,
                    .scene = view.index,
                    .run = 0,
                    .tile = 0,
                    .tag = view.nodes[0].tag,
                },
                .bounds = band,
            });
            self.area += @intCast(band.area());
            continue;
        }
        const isolated = @import("../../scroll.zig").isolated(s);
        if (isolated) {
            if (raster.direct(view, view.instances[0], scale)) |viewport| {
                const bounds = viewport.overlap(screen);
                if (bounds.area() == 0) continue;
                try self.list.append(c.gpa, .{
                    .key = try self.identify(c, view, 0, .batch),
                    .kind = .batch,
                    .bounds = bounds,
                    .count = @intCast(view.instances.len),
                });
                self.area += @intCast(bounds.area());
                continue;
            }
        }
        var i: usize = 0;
        while (i < view.items.len) {
            const entry = view.items[i];
            const first = entry.first;
            const kind = category(view, i, screen, scale);
            const key = try self.identify(c, view, i, kind);
            i += 1;
            if (kind != .native) {
                while (i < view.items.len) : (i += 1) {
                    if (entry.group != view.items[i].group) break;
                    if (kind != category(view, i, screen, scale)) break;
                }
            }
            const last = view.items[i - 1];
            const end = last.first + last.count;
            var bounds: Region = .{};
            if (kind == .native) {
                const o = view.instances[first];
                if (raster.blank(o) or raster.shade(view, o) <= 0) continue;
                bounds = raster.direct(view, o, scale).?;
            } else {
                for (view.instances[first..end]) |o| {
                    if (raster.blank(o) or raster.shade(view, o) <= 0) continue;
                    const rect = raster.boxOf(view, o, scale);
                    const box = Region.edges(c.deviceBox(rect));
                    if (!box.meets(screen)) continue;
                    bounds = if (bounds.area() == 0) box else bounds.join(box);
                }
                bounds = bounds.overlap(screen);
                self.area += @intCast(bounds.area());
            }
            if (!bounds.meets(screen) or bounds.area() == 0) continue;
            try self.list.append(c.gpa, .{
                .key = key,
                .kind = kind,
                .bounds = bounds,
                .first = first,
                .count = end - first,
            });
            if (self.list.items.len > 256 or self.area * 2 > screen.area() * 3) return false;
        }
    }
    return self.list.items.len <= 256 and self.area * 2 <= screen.area() * 3;
}

fn relative(view: View, group: u16, rect: [4]f32, box: Region, scale: f32) [6]f32 {
    var m = view.world(group);
    m[4] = (m[0] * rect[0] + m[2] * rect[1] + m[4]) * scale - real(box.x);
    m[5] = (m[1] * rect[0] + m[3] * rect[1] + m[5]) * scale - real(box.y);
    return m;
}

fn enclosed(view: View, clip: model.ClipRecord, rect: zui.Rect, scale: f32) bool {
    const m = view.world(clip.transform);
    if (m[0] != 1 or m[1] != 0 or m[2] != 0 or m[3] != 1) return false;
    const edge = model.widen(rect, @max(0, clip.radius) + 2 / scale);
    const x = clip.rect[0] + m[4];
    const y = clip.rect[1] + m[5];
    return edge.x > x and edge.y > y and
        edge.x + edge.w < x + clip.rect[2] and edge.y + edge.h < y + clip.rect[3];
}

pub fn version(c: anytype, run: Run, tile: Region) u64 {
    const view = c.scenes[run.key.scene].view();
    const scale = c.size.scale;
    var hash = Hash.init(c.target.session.generation);
    feed(&hash, .{ scale, tile.w, tile.h });
    var position_checked = false;
    for (run.range(view)) |o| {
        if (raster.blank(o) or raster.shade(view, o) <= 0) continue;
        const rect = raster.boxOf(view, o, scale);
        if (!Region.edges(c.deviceBox(rect)).meets(tile)) continue;
        if (o.kind == .mask) {
            const m = view.world(o.transform);
            const start = Point{ real(tile.x), real(tile.y) };
            if (raster.Glyph.placed(m, o.rect, scale, 1, start)) |glyph| feed(&hash, glyph);
        } else if (!position_checked) {
            feed(&hash, .{ tile.x & 1, tile.y & 1 });
            position_checked = true;
        }
        const world = relative(view, o.transform, o.rect, tile, scale);
        const tint: [2]f32 = raster.hue(view, o);
        feed(&hash, .{ world, tint, raster.shade(view, o) });
        var part = o;
        part.rect[0] = 0;
        part.rect[1] = 0;
        part.transform = model.none;
        part.clip = model.none;
        feed(&hash, part);
        if (o.flags & model.flag_gradient != 0) feed(&hash, &view.gradients[o.fill]);
        if (o.kind == .picture or o.kind == .mask) {
            feed(&hash, c.atlas.arrays[o.texture].version);
        }
        var clip = o.clip;
        for (0..4) |_| {
            if (clip == model.none) break;
            const r = view.clips[clip];
            clip = r.parent;
            if (o.kind == .mask and enclosed(view, r, rect, scale)) continue;
            if (!position_checked) {
                feed(&hash, .{ tile.x & 1, tile.y & 1 });
                position_checked = true;
            }
            const pos = relative(view, r.transform, r.rect, tile, scale);
            feed(&hash, .{ pos, r.rect[2], r.rect[3], r.radius });
        }
    }
    return hash.final();
}

pub fn simple(tree: *Tree, c: anytype, run: Run, shown: *zui.Frame) !void {
    const view = c.scenes[run.key.scene].view();
    const o = view.instances[run.first];
    try tree.append(c.gpa, .{
        .key = run.key,
        .version = c.target.session.generation,
        .opacity = pixels.clamp(raster.shade(view, o)),
        .color = Tree.color(raster.solid(view, o)),
        .frame = run.bounds,
    });
    shown.instances +|= 1;
    shown.draws +|= 1;
}
