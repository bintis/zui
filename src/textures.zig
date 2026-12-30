// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const log = std.log.scoped(.zui);
const zui = @import("root.zig");
const records = @import("records.zig");
const vector = @import("path.zig");
const features = @import("features.zig");
const surf = @import("surface.zig");
pub const arrays = @import("gpu/pipelines.zig").arrays;
const desktop = features.desktop;
const Allocator = std.mem.Allocator;

pub const Storage = enum { r8, rgba8, bc7 };

pub const glyphs: u8 = 0;
pub const color_glyphs: u8 = 1;
pub const paths: u8 = 2;
pub const pictures: u8 = 3;
pub const colored_page: u32 = 1 << 31;
pub const seat_count = 8;
pub const canvas_scenes = 4;
pub const scene_ids = seat_count * canvas_scenes;
const span = std.math.maxInt(u16);

const upload_bytes = 2 << 20;
const sides = [4]u32{ 128, 256, 512, 1024 };
const depths = [4]u16{ 64, 64, 16, 8 };
pub const empty: u8 = 0xff;
pub const surface_class: u8 = 0xfd;
pub const external_class: u8 = 0xfc;
pub const rest_share = 1;
const path_chunks = 2;
const spare_slots = 8;
const pinned_rank = 1 << 62;
const max_path_chunks = 16;
const classes = pictures + std.enums.values(zui.Format).len * 2 * sides.len;

const Chunk = struct {
    format: Storage,
    side: u32,
    levels: u32,
    layers: u16,
    block: bool = false,
};

pub fn chunk(class: u8) Chunk {
    if (class < pictures) {
        const formats = [2]Storage{ .r8, .rgba8 };
        const format = formats[@intFromBool(class == color_glyphs)];
        return .{ .format = format, .side = zui.glyph_side, .levels = 1, .layers = 4 };
    }
    const size = (class - pictures) % sides.len;
    const side = sides[size];
    const layers = depths[size];
    const steps = std.math.log2_int(u32, side);
    const kind = (class - pictures) / sides.len;
    const block = kind >= 2;
    const levels: u32 = if (kind % 2 == 1) 1 else if (block) steps - 1 else steps + 1;
    const formats = [2]Storage{ .rgba8, .bc7 };
    const format = formats[@intFromBool(block)];
    return .{ .format = format, .side = side, .levels = levels, .layers = layers, .block = block };
}

const Version = if (desktop) u64 else void;
const first_version: Version = if (desktop) 0 else {};

pub const Event = struct {
    kind: enum { ready, dropped },
    key: []const u8,
    version: u64,
    size: [2]u32,
    references: u32 = 0,
    source: ?*const anyopaque = null,

    pub fn scenes(event: Event, canvas: anytype) u4 {
        const registry: *const anyopaque = &canvas.atlas.textures;
        if (registry != event.source) return 0;
        const first = @as(u5, canvas.seat) * canvas_scenes;
        return @truncate(event.references >> first);
    }
};

pub const Listener = struct {
    context: *anyopaque,
    notify: *const fn (*anyopaque, Event) void,
};

pub const Picture = struct {
    texture: u8,
    layer: u16,
    width: u32,
    height: u32,
    side: u32,
    levels: u8,
    tex_h: u32 = 0,
    ready: bool = false,
    streamed: bool = false,
    version: Version = first_version,
    used: u64 = 0,
    seen: [scene_ids]u16 = @splat(0),
    references: u32 = 0,
    home: u32 = 0,
};

const Home = struct { tag: u32 = 0, used: u64 = 0 };

pub const Spot = struct {
    texture: u8,
    layer: u16,
    x: u16,
    y: u16,
    width: u16,
    height: u16,
    origin: [2]f32,
};

pub const Place = struct { texture: u8, layer: u16 };

const Slots = struct {
    class: u8 = empty,
    layers: u16 = 0,
    count: u16 = 0,
    live: u16 = 0,
    stale: bool = false,
    used: u64 = 0,
    seen: [scene_ids]u16 = @splat(0),
    free: std.ArrayList(u16) = .empty,

    fn take(slots: *Slots) ?u16 {
        const layer = slots.free.pop() orelse layer: {
            if (slots.count == slots.layers) return null;
            slots.count += 1;
            break :layer slots.count - 1;
        };
        slots.live += 1;
        return layer;
    }
};

pub const Upload = struct {
    texture: u8,
    layer: u16,
    x: u32 = 0,
    y: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    levels: u8 = 1,
    row: u32 = 0,
    bytes: []u8 = &.{},
    key: ?[]const u8 = null,
    shown: u64 = std.math.maxInt(u64),
    immediate: bool = false,
    stream: enum { none, copied, bound } = .none,
    waits: bool = false,
    heap: ?Allocator = null,
};

fn newer(_: void, a: Upload, b: Upload) bool {
    return if (a.shown == b.shown) spotOf(a) < spotOf(b) else a.shown > b.shown;
}

fn spotOf(u: Upload) u64 {
    if (u.key != null) return 0;
    const page = (@as(u64, u.texture) << 16) | u.layer;
    return (page << 32) | (@as(u64, u.y) << 16) | u.x;
}

pub fn strip(list: []const Upload) []const Upload {
    for (list[1..], 1..) |b, count| {
        const a = list[count - 1];
        const masks = a.key == null and b.key == null and a.bytes.len != 0;
        const beside = spotOf(b) -% spotOf(a) == a.width + 1;
        if (!masks or !beside) return list[0..count];
    }
    return list;
}

const Shelf = struct { place: ?Place = null, x: u32 = 0, y: u32 = 0, row: u32 = 0 };

pub const Textures = struct {
    gpa: Allocator,
    raster: vector.Raster,
    frame: u64 = 0,
    builds: [scene_ids]u64 = @splat(1),
    aged: [scene_ids]u64 = @splat(0),
    uploaded: u64 = 0,
    running: bool = false,
    slots: [arrays]Slots = @splat(.{}),
    surfaces: [arrays]surf.SlotInfo = @splat(.{}),
    pictures: std.StringHashMapUnmanaged(Picture) = .empty,
    paths: std.AutoHashMapUnmanaged(u64, Spot) = .empty,
    shelf: Shelf = .{},
    uploads: std.ArrayList(Upload) = .empty,
    lean: bool = true,
    limits: ?[2]u64 = null,
    homes: [16]Home = @splat(.{}),
    building: u5 = 0,
    serial: Version = first_version,
    published: Version = first_version,
    listener: if (desktop) ?Listener else void = if (desktop) null else {},
    telling: std.debug.SafetyLock = .{},

    fn listened(t: *const Textures) bool {
        return if (comptime desktop) t.listener != null else false;
    }

    fn nextVersion(t: *Textures) Version {
        if (comptime !desktop) return;
        t.telling.assertUnlocked();
        t.serial +%= 1;
        if (t.serial == 0) t.serial = 1;
        return t.serial;
    }

    fn referenced(t: *const Textures, p: *const Picture) u32 {
        var left = p.references;
        var mask: u32 = 0;
        while (left != 0) : (left &= left - 1) {
            const index: u5 = @intCast(@ctz(left));
            if (p.seen[index] == stamp(t.builds[index])) mask |= @as(u32, 1) << index;
        }
        return mask;
    }

    fn inherit(t: *const Textures, next: *Picture, old: ?Picture) void {
        if (!t.listened()) return;
        const p = old orelse return;
        next.references = t.referenced(&p);
        next.seen = p.seen;
    }

    fn notify(
        t: *Textures,
        key: []const u8,
        p: *const Picture,
        kind: @FieldType(Event, "kind"),
    ) void {
        if (comptime !desktop) return;
        const listener = t.listener orelse return;
        t.telling.lock();
        defer t.telling.unlock();
        listener.notify(listener.context, .{
            .kind = kind,
            .key = key,
            .version = p.version,
            .size = .{ p.width, p.height },
            .references = t.referenced(p),
            .source = t,
        });
    }

    pub fn publish(t: *Textures, key: []const u8) void {
        const p = t.pictures.getPtr(key) orelse return;
        if (p.ready) return;
        p.ready = true;
        t.notify(key, p, .ready);
    }

    pub fn init(gpa: Allocator) !Textures {
        return .{ .gpa = gpa, .raster = try vector.Raster.open() };
    }

    pub fn deinit(t: *Textures) void {
        for (t.uploads.items) |u| (u.heap orelse t.heap(u.key != null)).free(u.bytes);
        t.uploads.deinit(t.gpa);
        var entries = t.pictures.iterator();
        while (entries.next()) |e| t.gpa.free(e.key_ptr.*);
        inline for (.{ &t.pictures, &t.paths }) |map| map.deinit(t.gpa);
        for (&t.slots) |*slots| slots.free.deinit(t.gpa);
        t.raster.close();
    }

    pub fn picture(t: *Textures, key: []const u8, scene: u5) ?Picture {
        const p = t.pictures.getPtr(key) orelse return null;
        p.seen[scene] = stamp(t.builds[scene]);
        p.references |= @as(u32, 1) << scene;
        t.slots[p.texture].seen[scene] = p.seen[scene];
        t.slots[p.texture].used = t.frame;
        p.used = t.frame;
        return p.*;
    }

    pub fn keep(t: *Textures, key: []const u8, home: u32) void {
        if (home == 0) return;
        const p = t.pictures.getPtr(key) orelse return;
        p.home = home;
        var at: usize = 0;
        for (t.homes, 0..) |h, index| {
            if (h.tag == home or h.used < t.homes[at].used) at = index;
            if (h.tag == home) break;
        }
        t.homes[at] = .{ .tag = home, .used = t.frame };
    }

    fn pinned(t: *const Textures, p: *const Picture) bool {
        if (p.home == 0) return false;
        for (t.homes) |h| if (h.tag == p.home and p.used >= h.used) return true;
        return false;
    }

    fn rank(t: *const Textures, p: *const Picture) u64 {
        return if (t.pinned(p)) pinned_rank | p.used else p.used;
    }

    fn fits(t: *const Textures, class: u8) bool {
        const limits = t.limits orelse return true;
        if (!isBucketPicture(class)) return true;
        var total = footprint(class, t.depth(class));
        for (&t.slots) |*slots| {
            if (!isBucketPicture(slots.class) or large(slots.class) != large(class)) continue;
            total += footprint(slots.class, slots.layers);
        }
        return total <= limits[@intFromBool(large(class))];
    }

    fn roomy(t: *const Textures, class: u8) bool {
        for (&t.slots) |*slots| {
            if (slots.class == class and slots.live < slots.layers) return true;
        }
        return false;
    }

    fn oldest(t: *Textures, class: u8, limit: u64) ?[]const u8 {
        var chosen: ?[]const u8 = null;
        var least = limit;
        var entries = t.pictures.iterator();
        while (entries.next()) |e| {
            const p = e.value_ptr;
            if (p.used >= least) continue;
            const held = t.slots[p.texture].class;
            if (!isBucketPicture(held) or large(held) != large(class)) continue;
            if (limit == pinned_rank and held != class) continue;
            const value = t.rank(p);
            if (value >= least or !p.ready or t.visible(p, 1)) continue;
            least = value;
            chosen = e.key_ptr.*;
        }
        return chosen;
    }

    fn vacate(t: *Textures, class: u8) ?Place {
        if (t.roomy(class)) return null;
        while (!t.fits(class)) {
            const key = t.oldest(class, std.math.maxInt(u64)) orelse return null;
            const p = t.pictures.getPtr(key).?;
            const place: Place = .{ .texture = p.texture, .layer = p.layer };
            if (t.slots[place.texture].class != class) {
                if (t.shrink(large(class)) == null) t.drop(key);
                continue;
            }
            const removed = t.pictures.fetchRemove(key).?;
            t.notify(removed.key, &removed.value, .dropped);
            t.gpa.free(removed.key);
            return place;
        }
        return null;
    }

    noinline fn age(t: *Textures, scene: usize) void {
        const build = t.builds[scene];
        if (build <= t.aged[scene] + span / 2) return;
        t.aged[scene] = build;
        var all = t.pictures.valueIterator();
        while (all.next()) |p| {
            const at = &p.seen[scene];
            if (lately(build, at.*) == null) at.* = 0;
        }
        for (&t.slots) |*slots| {
            const at = &slots.seen[scene];
            if (lately(build, at.*) != null) continue;
            if (at.* != stamp(build - 2)) at.* = 0;
        }
    }

    pub fn unseat(t: *Textures, seat: u3) void {
        const first = @as(usize, seat) * canvas_scenes;
        for (first..first + canvas_scenes) |scene| {
            t.builds[scene] += 1;
            t.age(scene);
        }
    }

    pub fn start(t: *Textures) void {
        t.age(t.building);
        if (t.running) return;
        t.running = true;
        t.uploaded = 0;
    }

    pub fn arrange(t: *Textures, busy: bool) void {
        var at = t.uploads.items.len;
        while (at > 0) {
            at -= 1;
            const u = &t.uploads.items[at];
            const key = u.key orelse continue;
            const p = t.pictures.getPtr(key).?;
            const shown = t.visible(p, 0);
            const bucket = isBucketPicture(t.slots[u.texture].class);
            u.shown = if (shown) p.used + 1 else 0;
            u.waits = t.limits != null and busy and bucket and !shown;
            if (u.waits and !t.pinned(p)) t.drop(key);
        }
        std.sort.block(Upload, t.uploads.items, {}, newer);
    }

    pub fn due(t: *Textures, key: []const u8) ?usize {
        const entry = t.pictures.getEntry(key) orelse return null;
        const owned = entry.key_ptr.*;
        if (t.limits != null) {
            const current = stamp(t.builds[t.building]);
            if (entry.value_ptr.seen[t.building] != current) {
                entry.value_ptr.references &= ~(@as(u32, 1) << t.building);
                entry.value_ptr.seen[t.building] = current;
            }
            t.hold(entry.value_ptr.texture, t.building);
        }
        const at = for (t.uploads.items, 0..) |u, index| {
            if (u.stream == .bound) continue;
            if (u.key != null and u.key.?.ptr == owned.ptr) break index;
        } else return null;
        const u = t.uploads.items[at];
        if (!u.immediate and deferred(t.uploaded, u.bytes.len)) return null;
        return at;
    }

    pub fn sent(t: *Textures, u: Upload) void {
        if (comptime desktop) t.published +%= 1;
        const class = t.slots[u.texture].class;
        if (!isBucketPicture(class) or !chunk(class).block) t.uploaded += u.bytes.len;
        (u.heap orelse t.heap(u.key != null)).free(u.bytes);
        if (u.stream == .bound) return;
        const key = u.key orelse return;
        t.publish(key);
    }

    pub fn glyph(t: *const Textures, id: u32) ?Place {
        const place = placeOf(id);
        if (place.texture >= arrays) return null;
        const slots = t.slots[place.texture];
        const class = if (id & colored_page != 0) color_glyphs else glyphs;
        if (slots.class != class or place.layer >= slots.count) return null;
        if (std.mem.findScalar(u16, slots.free.items, place.layer) != null) return null;
        return place;
    }

    fn inUse(t: *const Textures, seen: [scene_ids]u16, slack: u64) bool {
        for (seen, t.builds) |at, build| {
            if (lately(build, at)) |full| if (full + slack >= build) return true;
        }
        return false;
    }

    fn visible(t: *const Textures, p: *const Picture, slack: u64) bool {
        return t.inUse(p.seen, slack);
    }

    pub fn path(
        t: *Textures,
        value: zui.Path,
        scale: [2]f32,
        part: vector.Part,
        scene: u5,
    ) Allocator.Error!?Spot {
        var h = std.hash.Wyhash.init(@backingInt(part));
        if (value.id == 0) records.feed(&h, .{ value.commands, value.rule });
        records.feed(&h, value.id);
        if (part == .stroke) {
            const s = value.stroke.?;
            records.feed(&h, .{ s.width, s.join, s.cap });
        }
        records.feed(&h, [2]f32{ @round(scale[0] * 64), @round(scale[1] * 64) });
        const key = h.final();
        if (t.paths.get(key)) |kept| {
            if (!t.slots[kept.texture].stale) {
                t.hold(kept.texture, scene);
                return kept;
            }
        }
        try t.paths.ensureUnusedCapacity(t.gpa, 1);
        const spot = try t.rasterize(value, scale, part) orelse t.paths.get(key) orelse return null;
        t.paths.putAssumeCapacity(key, spot);
        t.hold(spot.texture, scene);
        return spot;
    }

    pub fn hold(t: *Textures, texture: u8, scene: u5) void {
        t.slots[texture].seen[scene] = stamp(t.builds[scene]);
    }

    pub fn holdPicture(t: *Textures, texture: u8, layer: u16, scene: u5) void {
        if (t.limits == null and !t.listened()) return;
        t.hold(texture, scene);
        var all = t.pictures.valueIterator();
        while (all.next()) |p| {
            if (p.texture != texture or p.layer != layer) continue;
            p.seen[scene] = stamp(t.builds[scene]);
            p.references |= @as(u32, 1) << scene;
            break;
        }
    }

    fn rasterize(t: *Textures, value: zui.Path, scale: [2]f32, part: vector.Part) !?Spot {
        const made = t.raster.render(t.gpa, value, scale, part) catch |err| {
            return if (err == error.OutOfMemory) error.OutOfMemory else null;
        };
        const mask = made orelse return null;
        errdefer t.gpa.free(mask.pixels);
        const spot = t.shelve(mask) orelse {
            t.gpa.free(mask.pixels);
            return null;
        };
        try t.uploads.ensureUnusedCapacity(t.gpa, 1);
        const upload: Upload = .{
            .texture = spot.texture,
            .layer = spot.layer,
            .x = spot.x,
            .y = spot.y,
            .width = mask.width,
            .height = mask.height,
            .row = mask.width,
            .bytes = mask.pixels,
        };
        t.uploads.appendAssumeCapacity(upload);
        return spot;
    }

    fn shelve(t: *Textures, mask: vector.Mask) ?Spot {
        const side = zui.glyph_side;
        const shelf = &t.shelf;
        if (shelf.x + mask.width + 1 > side) {
            shelf.x = 0;
            shelf.y += shelf.row;
            shelf.row = 0;
        }
        if (shelf.place == null or shelf.y + mask.height + 1 > side) {
            const place = while (true) {
                if (t.page(paths)) |found| break found;
                if (!t.evict() and !t.retire()) return null;
                shelf.* = .{};
            };
            shelf.* = .{ .place = place };
        }
        const spot: Spot = .{
            .texture = shelf.place.?.texture,
            .layer = shelf.place.?.layer,
            .x = @intCast(shelf.x),
            .y = @intCast(shelf.y),
            .width = @intCast(mask.width),
            .height = @intCast(mask.height),
            .origin = mask.origin,
        };
        shelf.x += mask.width + 1;
        shelf.row = @max(shelf.row, mask.height + 1);
        return spot;
    }

    pub fn page(t: *Textures, class: u8) ?Place {
        const place = t.claim(class) orelse return null;
        t.uploads.append(t.gpa, .{ .texture = place.texture, .layer = place.layer }) catch |err| {
            t.give(place.texture, place.layer);
            log.warn("page {d}: upload list: {t}", .{ class, err });
            return null;
        };
        return place;
    }

    fn claim(t: *Textures, class: u8) ?Place {
        var open: ?usize = null;
        var spare: ?usize = null;
        var held: usize = 0;
        var free_slots: usize = 0;
        for (&t.slots, 0..) |*slots, index| {
            if (slots.class == empty) {
                free_slots += 1;
                if (open == null) open = index;
            }
            if (slots.class != class or slots.stale) continue;
            held += 1;
            if (slots.live == 0) spare = index;
            if (slots.live == 0) continue;
            const layer = slots.take() orelse continue;
            return .{ .texture = @intCast(index), .layer = layer };
        }
        const path_cap: usize = if (free_slots > spare_slots) max_path_chunks else path_chunks;
        if (class == paths and held >= path_cap and spare == null) return null;
        const index = spare orelse open orelse return null;
        const slots = &t.slots[index];
        if (spare == null) slots.layers = t.depth(class);
        slots.free.ensureTotalCapacity(t.gpa, slots.layers) catch |failure| {
            log.warn("texture slots failed: {t}", .{failure});
            return null;
        };
        slots.class = class;
        return .{ .texture = @intCast(index), .layer = slots.take().? };
    }

    pub fn needy(t: *const Textures, share: u32) ?u8 {
        var free: [classes]u32 = @splat(0);
        var present: [classes]bool = @splat(false);
        for (t.slots) |slots| {
            if (slots.class == empty or slots.class >= external_class) continue;
            const rested = share == rest_share;
            if (rested != chunk(slots.class).block) continue;
            if (!rested and t.limits != null and large(slots.class)) continue;
            present[slots.class] = true;
            free[slots.class] += slots.layers - slots.live;
        }
        for (present, free, 0..) |shown, left, class| {
            if (!shown or class == paths or left * share >= t.depth(@intCast(class))) continue;
            if (t.fits(@intCast(class))) return @intCast(class);
        }
        return null;
    }

    pub fn depth(t: *const Textures, class: u8) u16 {
        const k = chunk(class);
        const limited = t.limits != null and large(class);
        if (!t.lean and !limited) return k.layers;
        var most: u16 = 0;
        for (t.slots) |slots| {
            if (slots.class == class and !slots.stale) most = @max(most, slots.layers);
        }
        const per: u64 = if (limited) t.limits.?[1] / footprint(class, 1) else k.layers;
        const least: u16 = if (k.block) k.layers / 4 else 1;
        return @intCast(@min(k.layers, @max(k.layers / 4, per), @max(least, most * 2)));
    }

    pub fn give(t: *Textures, texture: u8, layer: u16) void {
        const slots = &t.slots[texture];
        if (slots.live == 0) return;
        slots.live -= 1;
        if (slots.live == 0) return t.clear(texture);
        t.unqueue(texture, layer);
        slots.free.appendAssumeCapacity(layer);
    }

    pub fn clear(t: *Textures, texture: u8) void {
        t.unqueue(texture, null);
        var free = t.slots[texture].free;
        free.clearRetainingCapacity();
        t.slots[texture] = .{ .free = free };
        t.surfaces[texture] = .{};
    }

    pub fn heap(t: *const Textures, keyed: bool) Allocator {
        return if (keyed and t.lean) std.heap.page_allocator else t.gpa;
    }

    fn unqueue(t: *Textures, texture: u8, layer: ?u16) void {
        var kept: usize = 0;
        for (t.uploads.items) |u| {
            if (u.texture == texture and (layer == null or u.layer == layer.?)) {
                (u.heap orelse t.heap(u.key != null)).free(u.bytes);
                continue;
            }
            t.uploads.items[kept] = u;
            kept += 1;
        }
        t.uploads.shrinkRetainingCapacity(kept);
    }

    fn evict(t: *Textures) bool {
        for (t.slots, 0..) |slots, index| {
            if (slots.class != paths or t.inUse(slots.seen, 1)) continue;
            var entries = t.paths.iterator();
            while (entries.next()) |e| {
                if (e.value_ptr.texture == index) t.paths.removeByPtr(e.key_ptr);
            }
            t.clear(@intCast(index));
            return true;
        }
        return false;
    }

    fn retire(t: *Textures) bool {
        var held: usize = 0;
        var stale: usize = 0;
        var open = false;
        for (t.slots) |slots| {
            open = open or slots.class == empty;
            if (slots.class != paths) continue;
            if (slots.stale) stale += 1 else held += 1;
        }
        if (!open or held < path_chunks or stale >= path_chunks) return false;
        for (&t.slots) |*slots| {
            if (slots.class == paths) slots.stale = true;
        }
        return true;
    }

    pub fn sweep(t: *Textures) void {
        while (t.evict()) {}
        if (t.shelf.place) |place| {
            if (t.slots[place.texture].class == empty) t.shelf = .{};
        }
        for (t.slots, 0..) |slots, index| {
            if (isBucketPicture(slots.class) and slots.live == 0) {
                t.clear(@intCast(index));
            }
        }
    }

    pub fn store(t: *Textures, key: []const u8, pixels: zui.Pixels, compressed: bool) !void {
        var kept = false;
        defer if (pixels.owner) |owner| if (!kept) owner.free(@constCast(pixels.bytes));
        const previous = t.remove(key);
        const was = if (t.limits != null or t.listened()) previous else null;
        if (pixels.width == 0 or pixels.height == 0 or pixels.levels > 32) return;
        const area = @as(u64, pixels.width) * pixels.height;
        if (area > std.math.maxInt(u32) / 4) return;
        const block = pixels.format == .bc7;
        var p = pixels;
        if (block) {
            const at = sizeOf(@max(p.width, p.height)) orelse return;
            p.width, p.height = .{ sides[at], sides[at] };
        }
        p.levels = @max(1, p.levels);
        var need: usize = 0;
        for (0..p.levels) |level| need += levelBytes(block, p.width, p.height, level);
        if ((block and !compressed) or p.bytes.len < need) return;
        const largest = sides[sides.len - 1];
        while (p.levels > 1 and @max(p.width, p.height) > largest) {
            p.bytes = p.bytes[levelBytes(block, p.width, p.height, 0)..];
            p.levels -= 1;
            p.width = @max(1, p.width >> 1);
            p.height = @max(1, p.height >> 1);
        }
        var halves: u5 = 0;
        var long = @max(p.width, p.height);
        while (long > largest) : (halves += 1) long = (long + 1) >> 1;
        const class = t.classOf(p.format, pixels.mips, sizeOf(long) orelse return);
        if (chunk(class).levels == 1) p.bytes = p.bytes[0..levelBytes(block, p.width, p.height, 0)];
        const adopt = pixels.owner != null and halves == 0 and p.bytes.len == pixels.bytes.len;
        const mem = if (adopt) pixels.owner.? else t.heap(true);
        const first = levelBytes(false, p.width + 1, p.height + 1, 1);
        var bytes = if (adopt)
            @constCast(p.bytes)
        else
            try mem.alloc(u8, if (halves == 0) p.bytes.len else first);
        errdefer if (!adopt) mem.free(bytes);
        if (halves == 0 and !adopt) @memcpy(bytes, p.bytes);
        var from: []const u8 = p.bytes;
        for (0..halves) |_| {
            const wide = @max(1, (p.width + 1) >> 1);
            const high = @max(1, (p.height + 1) >> 1);
            for (0..high) |y| {
                const rows = [2]usize{ 2 * y, @min(2 * y + 1, p.height - 1) };
                for (0..wide) |x| {
                    const columns = [2]usize{ 2 * x, @min(2 * x + 1, p.width - 1) };
                    var sum: @Vector(4, u16) = @splat(2);
                    for (0..4) |corner| {
                        const at = (rows[corner / 2] * p.width + columns[corner % 2]) * 4;
                        const texel: @Vector(4, u8) = from[at..][0..4].*;
                        sum += @as(@Vector(4, u16), @intCast(texel));
                    }
                    const mean: @Vector(4, u8) = @intCast(sum / @as(@Vector(4, u16), @splat(4)));
                    bytes[(y * wide + x) * 4 ..][0..4].* = mean;
                }
            }
            from = bytes;
            p.width = wide;
            p.height = high;
        }
        if (halves > 1) bytes = try mem.realloc(bytes, levelBytes(false, p.width, p.height, 0));
        try t.uploads.ensureUnusedCapacity(t.gpa, 1);
        const shown = if (block) pixels else p;
        const got = try t.enter(key, class, .{ shown.width, shown.height }, p.levels, was);
        var upload = got orelse return if (!adopt) mem.free(bytes);
        upload.row = p.width * 4;
        upload.bytes = bytes;
        upload.heap = if (adopt) mem else null;
        t.uploads.appendAssumeCapacity(upload);
        kept = adopt;
    }

    pub fn reserve(t: *Textures, key: []const u8, size: [2]u32, levels: u8) !?Upload {
        const at = sizeOf(@max(size[0], size[1])) orelse return null;
        if (size[0] == 0 or size[1] == 0) return null;
        const class = t.classOf(.bc7, true, at);
        if (levels == 0 or levels > chunk(class).levels) return null;
        const previous = t.remove(key);
        if (!t.roomy(class)) if (t.oldest(class, pinned_rank)) |left| t.drop(left);
        return t.enter(key, class, size, levels, if (t.listened()) previous else null);
    }

    fn classOf(t: *const Textures, format: zui.Format, mips: bool, size: usize) u8 {
        const kind = @as(usize, @backingInt(format)) * 2 + @intFromBool(!mips);
        const class: u8 = @intCast(pictures + kind * sides.len + size);
        const flat = t.limits != null and large(class) and chunk(class).levels > 1;
        return if (flat) class + @as(u8, sides.len) else class;
    }

    fn enter(
        t: *Textures,
        key: []const u8,
        class: u8,
        size: [2]u32,
        levels: u8,
        was: ?Picture,
    ) !?Upload {
        const k = chunk(class);
        const place = t.vacate(class) orelse t.claim(class) orelse return null;
        t.slots[place.texture].used = t.frame;
        errdefer t.give(place.texture, place.layer);
        const owned = try t.gpa.dupe(u8, key);
        errdefer t.gpa.free(owned);
        var entry: Picture = .{
            .texture = place.texture,
            .layer = place.layer,
            .width = size[0],
            .height = size[1],
            .side = k.side,
            .version = t.nextVersion(),
            .used = t.frame,
            .levels = @intCast(@max(1, @min(levels, k.levels))),
        };
        if (was) |old| {
            entry.seen = old.seen;
            entry.home = old.home;
            for (&t.slots[place.texture].seen, old.seen, t.builds) |*to, past, build| {
                const held = lately(build, past) orelse continue;
                if (held > (lately(build, to.*) orelse 0)) to.* = past;
            }
        }
        t.inherit(&entry, was);
        entry.seen[t.building] = stamp(t.builds[t.building]);
        t.hold(place.texture, t.building);
        try t.pictures.put(t.gpa, owned, entry);
        return .{
            .texture = place.texture,
            .layer = place.layer,
            .width = if (k.block) k.side else size[0],
            .height = if (k.block) k.side else size[1],
            .levels = entry.levels,
            .key = owned,
            .shown = 0,
            .immediate = k.block,
        };
    }

    pub fn storeFullRes(
        t: *Textures,
        key: []const u8,
        pixels: zui.Pixels,
        opts: surf.SurfaceOptions,
        max_dim: u32,
    ) !void {
        var kept = false;
        defer if (pixels.owner) |owner| if (!kept) owner.free(@constCast(pixels.bytes));
        if (comptime !features.active.surfaces) return;
        if (pixels.format != .rgba8) return;
        if (!surf.validateDimensions(pixels.width, pixels.height, max_dim)) return;
        const need = surf.expectedRgbaBytes(pixels.width, pixels.height);
        if (pixels.bytes.len < need) return;
        const layers: u16 = if (opts.streaming and opts.double_buffered) 2 else 1;
        const old = t.pictures.getEntry(key);
        const same = if (old) |entry| match: {
            const idx = entry.value_ptr.texture;
            const info = t.surfaces[idx];
            if (t.slots[idx].class != surface_class or !opts.streaming) break :match false;
            break :match info.streaming and info.layers == layers and
                info.width == pixels.width and info.height == pixels.height;
        } else false;
        const idx = if (same) old.?.value_ptr.texture else t.available(key) orelse return;
        const replaces = same and (!desktop or !old.?.value_ptr.ready);
        const prior = if (replaces) t.queued(idx) else null;
        if (prior == null) try t.uploads.ensureUnusedCapacity(t.gpa, 1);
        const adopt = pixels.owner != null and pixels.bytes.len == need;
        const copied = opts.streaming and !adopt;
        const small = copied and need <= upload_bytes;
        const mem = if (adopt) pixels.owner.? else t.heap(!small);
        const reuse = if (prior) |u|
            copied and u.stream == .copied and u.bytes.len == need
        else
            false;
        const bytes = if (adopt)
            @constCast(pixels.bytes)
        else if (reuse)
            prior.?.bytes
        else
            try mem.alloc(u8, need);
        errdefer if (!adopt and !reuse) mem.free(bytes);
        if (!adopt) @memcpy(bytes, pixels.bytes[0..need]);
        const layer = if (same) t.surfaces[idx].nextLayer() else 0;
        const owned = if (same) old.?.key_ptr.* else try t.bindSurface(key, idx, pixels, opts);
        const p = t.pictures.getPtr(owned).?;
        p.layer = layer;
        if (comptime desktop) {
            p.streamed = same and (p.ready or p.streamed);
            p.ready = false;
            p.version = t.nextVersion();
        }
        p.used = t.frame;
        t.slots[idx].used = t.frame;
        const upload: Upload = .{
            .texture = idx,
            .layer = layer,
            .width = pixels.width,
            .height = pixels.height,
            .row = pixels.width * 4,
            .bytes = bytes,
            .heap = if (adopt or copied) mem else null,
            .stream = if (copied) .copied else .none,
            .key = owned,
            .shown = if (opts.streaming) std.math.maxInt(u64) else 0,
            .immediate = opts.streaming,
        };
        if (prior) |u| {
            if (!reuse) (u.heap orelse t.heap(true)).free(u.bytes);
            u.* = upload;
        } else t.uploads.appendAssumeCapacity(upload);
        kept = adopt;
    }

    pub fn streamed(t: *const Textures, key: []const u8) ?[2]u32 {
        const p = t.pictures.get(key) orelse return null;
        return if (p.streamed) .{ p.width, p.height } else null;
    }

    pub fn available(t: *Textures, key: []const u8) ?u8 {
        if (t.pictures.getPtr(key)) |p| {
            const slots = t.slots[p.texture];
            if (slots.class >= external_class or slots.live == 1) return p.texture;
        }
        for (&t.slots, 0..) |*slots, i| if (slots.class == empty) return @intCast(i);
        return null;
    }

    fn queued(t: *Textures, idx: u8) ?*Upload {
        for (t.uploads.items) |*u| {
            if (u.texture == idx and u.stream != .bound) return u;
        }
        return null;
    }

    fn bindSurface(
        t: *Textures,
        key: []const u8,
        idx: u8,
        pixels: zui.Pixels,
        opts: surf.SurfaceOptions,
    ) ![]const u8 {
        const owned = try t.gpa.dupe(u8, key);
        errdefer t.gpa.free(owned);
        if (!t.pictures.contains(key)) try t.pictures.ensureUnusedCapacity(t.gpa, 1);
        const previous = t.remove(key);
        const layers: u16 = if (opts.streaming and opts.double_buffered) 2 else 1;
        const slot = &t.slots[idx];
        slot.class = surface_class;
        slot.layers = layers;
        slot.count = layers;
        slot.live = layers;
        t.surfaces[idx] = .{
            .width = pixels.width,
            .height = pixels.height,
            .streaming = opts.streaming,
            .layers = layers,
        };
        t.pictures.putAssumeCapacityNoClobber(owned, .{
            .texture = idx,
            .layer = 0,
            .width = pixels.width,
            .height = pixels.height,
            .side = pixels.width,
            .tex_h = pixels.height,
            .levels = 1,
        });
        if (t.listened()) t.inherit(t.pictures.getPtr(owned).?, previous);
        return owned;
    }

    pub fn attachExternal(t: *Textures, key: []const u8, width: u32, height: u32) !?u8 {
        if (comptime !features.active.external_import) return null;
        if (width == 0 or height == 0) return null;
        const idx = t.available(key) orelse return null;
        const owned = try t.gpa.dupe(u8, key);
        errdefer t.gpa.free(owned);
        if (!t.pictures.contains(key)) try t.pictures.ensureUnusedCapacity(t.gpa, 1);
        const previous = t.remove(key);
        t.slots[idx].class = external_class;
        t.slots[idx].layers = 1;
        t.slots[idx].count = 1;
        t.slots[idx].live = 1;
        t.slots[idx].used = t.frame;
        t.surfaces[idx] = .{
            .width = width,
            .height = height,
            .external = true,
            .layers = 1,
        };
        t.pictures.putAssumeCapacityNoClobber(owned, .{
            .texture = idx,
            .layer = 0,
            .width = width,
            .height = height,
            .side = width,
            .tex_h = height,
            .levels = 1,
            .version = t.nextVersion(),
        });
        if (t.listened()) t.inherit(t.pictures.getPtr(owned).?, previous);
        if (comptime desktop) t.published +%= 1;
        t.publish(owned);
        return idx;
    }

    pub fn drop(t: *Textures, key: []const u8) void {
        _ = t.remove(key);
    }

    fn remove(t: *Textures, key: []const u8) ?Picture {
        t.telling.assertUnlocked();
        const entry = t.pictures.fetchRemove(key) orelse return null;
        const class = t.slots[entry.value.texture].class;
        if (class == surface_class or class == external_class) {
            t.clear(entry.value.texture);
        } else {
            t.give(entry.value.texture, entry.value.layer);
        }
        t.notify(entry.key, &entry.value, .dropped);
        t.gpa.free(entry.key);
        return entry.value;
    }

    pub fn trim(t: *Textures, limit_bytes: u64) void {
        var total: u64 = 0;
        for (t.slots) |slots| {
            if (isBucketPicture(slots.class)) total += t.bulk(slots);
        }
        while (total > limit_bytes) total -= t.shrink(null) orelse return;
    }

    fn shrink(t: *Textures, group: ?bool) ?u64 {
        var chosen: ?usize = null;
        var least: u64 = std.math.maxInt(u64);
        var ranks: [arrays]u64 = @splat(0);
        var all = t.pictures.valueIterator();
        while (all.next()) |p| ranks[p.texture] = @max(ranks[p.texture], t.rank(p));
        for (t.slots, ranks, 0..) |slots, kept, index| {
            if (!isBucketPicture(slots.class)) continue;
            if (group) |big| if (large(slots.class) != big) continue;
            if (t.inUse(slots.seen, @intFromBool(group != null))) continue;
            const spare = @as(u64, @intFromBool(slots.live == 0)) << 63;
            const value = spare | @max(slots.used, kept);
            if (value >= least) continue;
            least = value;
            chosen = index;
        }
        const index = chosen orelse return null;
        const was = t.bulk(t.slots[index]);
        var keys: [depths[0]][]const u8 = undefined;
        var count: usize = 0;
        var entries = t.pictures.iterator();
        while (entries.next()) |e| {
            if (e.value_ptr.texture != index or count == keys.len) continue;
            keys[count] = e.key_ptr.*;
            count += 1;
        }
        if (count == 0 and t.slots[index].live > 0) return null;
        for (keys[0..count]) |key| t.drop(key);
        if (t.slots[index].live == 0) t.clear(@intCast(index));
        return if (t.slots[index].class == empty) was else 0;
    }

    fn bulk(t: *const Textures, slots: Slots) u64 {
        return if (t.limits == null) weight(slots) else footprint(slots.class, slots.layers);
    }

    pub fn pending(t: *const Textures) bool {
        for (t.uploads.items) |u| if (u.key != null) return true;
        return false;
    }
};

fn stamp(build: u64) u16 {
    return @intCast(build % span + 1);
}

fn lately(build: u64, at: u16) ?u64 {
    const back = (build + span + 2 - at) % span;
    return if (at != 0 and back < 3) build + 1 - back else null;
}

fn sizeOf(long: u32) ?usize {
    return for (sides, 0..) |side, index| {
        if (long <= side) break index;
    } else null;
}

pub fn isBucketPicture(class: u8) bool {
    return class >= pictures and class < external_class;
}

fn large(class: u8) bool {
    return isBucketPicture(class) and chunk(class).side > sides[0];
}

pub fn footprint(class: u8, layers: u16) u64 {
    const k = chunk(class);
    const tile: u32 = if (k.block) 256 else 128;
    var tiles: u64 = 0;
    for (0..k.levels) |level| {
        const across = (k.side >> @intCast(level)) / tile;
        tiles += @max(1, across * across);
        if (across == 0) break;
    }
    return (tiles << 16) * layers;
}

pub fn weight(slots: Slots) u64 {
    if (slots.class >= external_class) return 0;
    const k = chunk(slots.class);
    var texels = @as(u64, k.side) * k.side * slots.layers;
    if (k.levels > 1) texels = texels * 4 / 3;
    return if (k.block) texels else texels * 4;
}

pub fn levelBytes(block: bool, width: u32, height: u32, level: usize) u32 {
    const shift: u5 = @intCast(level);
    if (block) return blocks(width >> shift) * blocks(height >> shift) * 16;
    return @max(1, width >> shift) * @max(1, height >> shift) * 4;
}

pub fn deferred(done: u64, bytes: u64) bool {
    return done > 0 and done + bytes > upload_bytes;
}

pub fn blocks(size: u32) u32 {
    return (@max(1, size) + 3) / 4;
}

pub fn placeOf(page: u32) Place {
    return .{ .texture = @truncate(page >> 16), .layer = @truncate(page) };
}

pub fn texelBytes(class: u8) u32 {
    return if (class == glyphs or class == paths) 1 else 4;
}

test "a picture stored after the last build stays through arrange and trim until the next build" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    t.limits = .{ 3 << 23, 1 << 22 };
    const bytes = try std.testing.allocator.alloc(u8, 256 * 256 * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    const pixels: zui.Pixels = .{ .format = .rgba8, .width = 256, .height = 256, .bytes = bytes };
    try t.store("drawn", pixels, false);
    t.builds[0] += 1;
    _ = t.picture("drawn", 0);
    try t.store("late", pixels, false);
    t.arrange(true);
    t.trim(0);
    try std.testing.expect(t.pictures.get("late") != null and t.pictures.get("drawn") != null);
    try std.testing.expectEqual(2, t.uploads.items.len);
    t.builds[0] += 1;
    _ = t.picture("drawn", 0);
    t.trim(0);
    try std.testing.expect(t.pictures.get("late") == null and t.pictures.get("drawn") != null);
}

test "a build number that wraps keeps a drawn picture and never brings an old one back" {
    const bytes: [4 * 4 * 4]u8 = @splat(0);
    const pixels: zui.Pixels = .{ .format = .rgba8, .width = 4, .height = 4, .bytes = &bytes };
    for ([_]u64{ 2, 65_534, 65_535, 65_536, 131_070 }) |build| {
        var t = try Textures.init(std.testing.allocator);
        defer t.deinit();
        t.limits = .{ 3 << 23, 1 << 22 };
        t.builds[0] = build;
        try t.store("a", pixels, false);
        for ([_]u64{ build, build - 1 }) |current| {
            t.builds[0] = current;
            t.arrange(true);
            try std.testing.expect(t.pictures.contains("a"));
        }
        t.builds[0] = build + 40_000;
        t.start();
        for ([_]u64{ build + 65_534, build + 65_535, build + 65_536 }) |later| {
            t.builds[0] = later;
            try std.testing.expect(!t.visible(t.pictures.getPtr("a").?, 1));
        }
        t.arrange(true);
        try std.testing.expect(!t.pictures.contains("a"));
    }
}

test "masks side by side on one shelf form one strip and a gap or another shelf ends it" {
    var one = [_]u8{0};
    var list: [4]Upload = undefined;
    for (&list, [_]u32{ 9, 0, 5, 0 }, [_]u32{ 0, 0, 0, 8 }) |*u, x, y| {
        u.* = .{ .texture = 0, .layer = 0, .x = x, .y = y, .width = 4, .height = 1, .bytes = &one };
    }
    std.sort.block(Upload, &list, {}, newer);
    try std.testing.expectEqual(2, strip(&list).len);
    try std.testing.expectEqual(1, strip(list[2..]).len);
    try std.testing.expectEqual(8, list[3].y);
}

test "a store adopts owned picture bytes and frees owned bytes that it halves" {
    const gpa = std.testing.allocator;
    var t = try Textures.init(gpa);
    defer t.deinit();
    const kept = try gpa.alloc(u8, 256 * 256 * 4);
    @memset(kept, 0);
    try t.store("kept", .{
        .format = .rgba8,
        .width = 256,
        .height = 256,
        .bytes = kept,
        .owner = gpa,
    }, false);
    try std.testing.expectEqual(kept.ptr, t.uploads.items[0].bytes.ptr);
    const wide = try gpa.alloc(u8, 4097 * 2 * 4);
    @memset(wide, 0);
    try t.store("wide", .{
        .format = .rgba8,
        .width = 4097,
        .height = 2,
        .bytes = wide,
        .owner = gpa,
    }, false);
    try std.testing.expect(t.uploads.items[1].heap == null);
    try std.testing.expectEqual(2, t.uploads.items.len);
}

test "a bc7 picture fills its layer, uses no byte cap, and the small limit holds 368 of them" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    t.limits = .{ 3 << 23, 1 << 22 };
    const bytes: [21_840]u8 = @splat(0);
    var pixels: zui.Pixels = .{ .format = .bc7, .width = 100, .height = 60, .bytes = &bytes };
    pixels.levels = 6;
    var name: [3]u8 = undefined;
    for (0..400) |at| {
        try t.store(try std.fmt.bufPrint(&name, "{d}", .{at}), pixels, true);
        const u = t.uploads.pop() orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual([3]u32{ 128, 128, 6 }, [3]u32{ u.width, u.height, u.levels });
        t.sent(u);
        t.builds[0] += 2;
    }
    try std.testing.expectEqual(0, t.uploaded);
    try std.testing.expectEqual(368, t.pictures.count());
    const last = t.pictures.get("399") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual([2]u32{ 100, 60 }, [2]u32{ last.width, last.height });
    pixels.bytes = bytes[1..];
    try t.store("short", pixels, true);
    try std.testing.expect(t.pictures.get("short") == null);
}

test "a cover read in a paint takes the layer of one that left the view, a rest makes room" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    t.limits = .{ 3 << 23, 1 << 30 };
    var name: [2]u8 = undefined;
    for (0..40) |at| {
        const key = try std.fmt.bufPrint(&name, "{d}", .{at});
        const u = try t.reserve(key, .{ 256, 256 }, 1) orelse return error.TestUnexpectedResult;
        t.pictures.getPtr(u.key.?).?.ready = true;
        t.builds[0] += 1;
    }
    try std.testing.expectEqual(16, t.pictures.count());
    try std.testing.expect(t.pictures.contains("39") and t.pictures.contains("38"));
    try std.testing.expectEqual(null, t.needy(4));
    try std.testing.expectEqual(t.slots[0].class, t.needy(rest_share).?);
}

test "80 covers of 256 px on screen stay stored, and under picture limits none of them has mips" {
    const bytes = try std.testing.allocator.alloc(u8, 256 * 256 * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    const pixels: zui.Pixels = .{ .format = .rgba8, .width = 256, .height = 256, .bytes = bytes };
    const limits = [2][2]u64{ .{ 3 << 23, 1 << 22 }, .{ 3 << 23, 1 << 40 } };
    for (limits, [2]usize{ 80, 80 }, [2]u64{ 24_903_680, 33_292_288 }) |limit, flats, bulk| {
        var t = try Textures.init(std.testing.allocator);
        defer t.deinit();
        t.limits = limit;
        var name: [2]u8 = undefined;
        for (0..80) |at| {
            const key = try std.fmt.bufPrint(&name, "{d}", .{at});
            try t.store(key, pixels, false);
            try std.testing.expect(t.pictures.contains(key));
            t.arrange(true);
            for (t.uploads.items) |u| t.sent(u);
            t.uploads.clearRetainingCapacity();
            t.trim(limit[0] + limit[1]);
            try std.testing.expectEqual(at + 1, t.pictures.count());
            if (at % 4 < 3) continue;
            t.builds[0] += 1;
            for (0..at + 1) |shown| {
                const drawn = try std.fmt.bufPrint(&name, "{d}", .{shown});
                try std.testing.expect(t.picture(drawn, 0) != null);
            }
        }
        t.builds[0] += 1;
        var flat: usize = 0;
        var all = t.pictures.iterator();
        while (all.next()) |e| {
            _ = t.picture(e.key_ptr.*, 0);
            const one = chunk(t.slots[e.value_ptr.texture].class).levels == 1;
            flat += @intFromBool(one and e.value_ptr.levels == 1);
        }
        t.trim(0);
        var held: u64 = 0;
        for (t.slots) |slots| {
            if (isBucketPicture(slots.class)) held += footprint(slots.class, slots.layers);
        }
        try std.testing.expectEqual(80, t.pictures.count());
        try std.testing.expectEqual(flats, flat);
        try std.testing.expectEqual(bulk, held);
        for (0..80 - flats) |at| t.drop(try std.fmt.bufPrint(&name, "{d}", .{at}));
        t.trim(0);
        try std.testing.expectEqual(flats, t.pictures.count());
        try std.testing.expectEqual(0, t.uploads.items.len);
    }
}

test "texture slot retention follows full build numbers across wrap and rollback" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const scene = 31;
    t.building = scene;
    for ([_]u64{ span / 2, span - 1, span, span + 1, 2 * span, 3 * span }) |at| {
        t.slots[0].seen = @splat(0);
        t.builds[scene] = at;
        t.hold(0, scene);
        for ([_]u64{ at - 1, at, at + 1, at + 2 }) |current| {
            t.builds[scene] = current;
            for (0..2) |slack| {
                try std.testing.expectEqual(at + slack >= current, t.inUse(t.slots[0].seen, slack));
            }
        }
        t.aged[scene] = at + 2 - span / 2 - 1;
        t.start();
        t.builds[scene] -= 1;
        try std.testing.expect(t.inUse(t.slots[0].seen, 1));
        try std.testing.expect(!t.inUse(t.slots[0].seen, 0));
        t.builds[scene] = at + span / 2 + 3;
        t.start();
        t.builds[scene] = at + span;
        try std.testing.expect(!t.inUse(t.slots[0].seen, 1));
    }
}

test "reuse of a shared seat cannot revive stale slot or picture stamps" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = [_]u8{ 1, 2, 3, 255 };
    const image: zui.Pixels = .{ .format = .rgba8, .width = 1, .height = 1, .bytes = &bytes };
    try t.store("old", image, false);
    const picture = t.pictures.getPtr("old").?;
    const slot = &t.slots[picture.texture];
    const other = picture.texture ^ 1;
    t.hold(other, 31);
    try std.testing.expect(t.inUse(slot.seen, 0));
    for (0..span) |_| t.unseat(0);
    try std.testing.expect(!t.inUse(slot.seen, 1));
    try std.testing.expect(!t.visible(picture, 1));
    try std.testing.expect(t.inUse(t.slots[other].seen, 0));
}
