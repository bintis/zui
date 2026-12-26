// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const motion = @import("motion.zig");
const canvas = @import("canvas.zig");
const tex = @import("textures.zig");
const glass_mod = @import("glass.zig");
const diff = @import("scene_diff.zig");
const sheets = @import("sheets.zig");
const Allocator = std.mem.Allocator;
const Rect = zui.Rect;
const Tag = zui.Tag;

pub const none: u16 = 0xffff;
const varied: u16 = none - 1;
const identity = [6]f32{ 1, 0, 0, 1, 0, 0 };
const marks = 8;

pub const Kind = enum(u8) { box, shadow, mask, picture };
const flag_gradient: u8 = 1;
const flag_colored: u8 = 2;
const flag_faded: u8 = 4;

pub const Instance = extern struct {
    rect: [4]f32, radii: [4]f16 = @splat(0), fill: u32 = 0, edge_color: u32 = 0,
    edge_width: f16 = 0, soft: f16 = 0, source: [4]u16 = @splat(0), layer: u16 = 0,
    kind: Kind, flags: u8 = 0, transform: u16, clip: u16, opacity: f16, tone: [2]u8,
    texture: u8 = 0, mark: [7]u8 = @splat(0),
};
comptime {
    std.debug.assert(@sizeOf(Instance) == 64);
}
const Place = extern struct { turn: [4]f32, at: [4]i32 };
pub const TransformRecord = extern struct {
    matrix: [6]f32, parent: u16, motion: u16, spare: u32 = 0,
};
pub const ClipRecord = extern struct {
    rect: [4]f32, radius: f32, transform: u16, parent: u16, spare: [2]u32 = .{ 0, 0 },
};
pub const GradientRecord = extern struct {
    kind: u32, count: u32 = 0, spare: [2]u32 = .{ 0, 0 }, params: [4]f32,
    colors: [8]u32 = @splat(0), positions: [8]f32 = @splat(0),
};
pub const MotionRecord = extern struct {
    from: [2]f32, velocity: [2]f32, to: [2]f32, spare: [2]f32 = .{ 0, 0 },
    start: f32, duration: f32, property: u8, curve: u8, next: u16, cycle: u32 = 0, params: [4]f32,
};
pub const Step = union(enum) { draw: struct { first: u32, count: u32 }, layer: u16, backdrop: u16 };

pub const Entry = struct { bounds: Rect, hash: u64, first: u32, count: u16, group: u16 };

const Eased = struct { tag: Tag, slot: u32, item: u32, ease: zui.Ease, to: Instance = undefined };

const Chunk = struct { bounds: Rect, group: u16 };

const Going = struct {
    slot: u32, order: u32, from: Instance, to: Instance, track: motion.Track, area: Rect,
    runs: bool,
};

fn earlier(_: void, a: Eased, b: Eased) bool {
    return a.tag < b.tag;
}

const Outside = struct { matrix: [6]f32, anchor: u16 };

pub const Build = struct {
    items: std.ArrayList(Entry) = .empty, nodes: std.ArrayList(Node) = .empty,
    clips: std.ArrayList(ClipRecord) = .empty, instances: std.ArrayList(Instance) = .empty,
    gradients: std.ArrayList(GradientRecord) = .empty, tags: std.ArrayList(Tag) = .empty,
    eased: std.ArrayList(Eased) = .empty, chunks: std.ArrayList(Chunk) = .empty,
    effects: std.ArrayList(glass_mod.Effect) = .empty,

    fn deinit(b: *Build, gpa: Allocator) void {
        inline for (@typeInfo(Build).@"struct".field_names) |name| @field(b, name).deinit(gpa);
    }

    fn clear(b: *Build) void {
        inline for (@typeInfo(Build).@"struct".field_names) |name| {
            @field(b, name).clearRetainingCapacity();
        }
    }

    pub fn node(b: *const Build, group: u16) *const Node {
        return if (group == none) &root else &b.nodes.items[group];
    }
};

const Owned = struct { tag: Tag, property: zui.Property, track: motion.Track };

const Tail = struct { node: u16, instance: u32, item: u32, gradient: u32, clip: u32 };
const Start = struct { tag: Tag, motion: zui.Motion };

pub const Node = struct {
    tag: Tag, parent: u16, frame: u16,
    local: [6]f32, world: [6]f32, delta: [6]f32 = identity,
    shade: f32 = 1, hue: [2]f32 = .{ 1, 1 },
    hash: u64, clip: u16, area: ?Rect = null,
    alpha: f32, tone: [2]f32, fade: ?[4]f32, blur: f32 = 0, backdrop_blur: f32 = 0,
    depth: u8, first: u32, end: u32 = 0, item_first: u32 = 0, item_end: u32 = 0,
    own: ?Rect = null, bounds: ?Rect = null, mask: ?Rect = null, live: ?Rect = null,
    image: u16 = none, effect: u16 = none, exit: ?zui.Motion = null, leaving: bool = false,
    shifted: bool = false, content: u64 = 0, inner: u16 = none,

    pub fn box(n: Node) ?Rect {
        return boundsOf(mul(n.delta, n.world), n.area orelse return null);
    }

    pub fn layered(n: Node) bool {
        return n.fade != null or n.blur > 0;
    }

    pub fn hasBackdrop(n: Node) bool {
        return n.backdrop_blur > 0 or n.effect != none;
    }
};

fn lower(comptime T: type, items: []const T, tag: Tag) usize {
    var low: usize = 0;
    var high = items.len;
    while (low < high) {
        const middle = (low + high) / 2;
        const key = if (T == Tag) items[middle] else items[middle].tag;
        if (key < tag) low = middle + 1 else high = middle;
    }
    return low;
}

pub const Scene = struct {
    diff: bool = true, gpa: Allocator, textures: *tex.Textures, index: u5,
    scale: f32 = 1, now_ns: u64 = 0, now: Build = .{}, before: Build = .{},
    owned: std.ArrayList(Owned) = .empty, stack: std.ArrayList(u16) = .empty,
    damage: std.ArrayList(Rect) = .empty, going: std.ArrayList(Going) = .empty,
    passing: std.ArrayList(Going) = .empty, sent: std.ArrayList(u64) = .empty, tail: ?Tail = null,
    whole: bool = false, fresh: bool = false, moved: bool = false, loose: bool = false,
    failed: bool = false, keeps: bool = false, home: ?*const canvas.Canvas = null,
    step_ns: u64 = std.math.maxInt(u64),

    pub fn init(gpa: Allocator, textures: *tex.Textures, index: u5) Scene {
        return .{ .gpa = gpa, .textures = textures, .index = index };
    }

    pub fn deinit(s: *Scene) void {
        s.now.deinit(s.gpa);
        s.before.deinit(s.gpa);
        const lists = .{ &s.owned, &s.stack, &s.damage, &s.going, &s.passing, &s.sent };
        inline for (lists) |l| l.deinit(s.gpa);
    }

    pub fn begin(s: *Scene) void {
        std.mem.swap(Build, &s.now, &s.before);
        s.now.clear();
        s.stack.clearRetainingCapacity();
        s.failed = false;
        s.textures.builds[s.index] += 1;
        s.textures.building = s.index;
        s.textures.start();
    }

    pub fn item(s: *Scene, tag: Tag, value: zui.Item) void {
        s.add(tag, value) catch { s.failed = true; };
    }

    pub fn push(s: *Scene, tag: Tag, group: zui.Group) void {
        s.open(tag, group) catch { s.failed = true; };
    }

    pub fn pop(s: *Scene) void {
        const group = s.stack.pop() orelse return;
        const n = &s.now.nodes.items[group];
        n.end = @intCast(s.now.instances.items.len);
        n.item_end = @intCast(s.now.items.items.len);
    }

    pub fn end(s: *Scene) void {
        while (s.stack.items.len > 0) s.pop();
        if (!s.failed) s.finish() catch { s.failed = true; };
        if (!s.failed) return;
        std.mem.swap(Build, &s.now, &s.before);
        s.loose = true;
        s.textures.builds[s.index] -= 1;
    }

    fn finish(s: *Scene) !void {
        for (s.now.nodes.items) |n| if (n.tag != 0) try s.now.tags.append(s.gpa, n.tag);
        s.passing.clearRetainingCapacity();
        if (s.now.eased.items.len > 0) {
            try s.passing.ensureTotalCapacity(s.gpa, s.now.eased.items.len);
        }
        if (s.now.tags.items.len > 1) {
            std.mem.sortUnstable(Tag, s.now.tags.items, {}, std.sort.asc(Tag));
        }
        try s.keepLeaving();
        const nodes = s.now.nodes.items;
        const items = s.now.items.items;
        var base: usize = 0;
        while (base < items.len) : (base += 64) {
            const slice = items[base..@min(base + 64, items.len)];
            var box = slice[0].bounds;
            var group = slice[0].group;
            for (slice[1..]) |e| {
                box = join(box, e.bounds);
                if (e.group != group) group = varied;
            }
            if (group == varied) {
                for (slice) |e| {
                    if (e.group != none) nodes[e.group].own = join(nodes[e.group].own, e.bounds);
                }
            } else if (group != none) nodes[group].own = join(nodes[group].own, box);
            if (slice.len < 64) continue;
            try s.now.chunks.append(s.gpa, .{ .bounds = box, .group = group });
        }
        for (nodes) |*n| n.bounds = n.own;
        var at = nodes.len;
        while (at > 0) {
            at -= 1;
            const n = &nodes[at];
            if (n.hasBackdrop()) {
                if (n.area) |a| n.bounds = join(n.bounds, boundsOf(n.world, a));
            }
            if (n.parent == none) continue;
            const b = widen(n.bounds orelse continue, if (n.blur > 0) 2 * n.blur + 2 else 0);
            nodes[n.parent].bounds = join(nodes[n.parent].bounds, b);
        }
        s.prune();
        for (s.now.nodes.items) |*n| s.locate(n);
        s.refresh();
        if (s.diff) diff.compare(s);
        for (nodes, 0..) |*n, index| if (n.layered()) { n.content = s.contentOf(@intCast(index)); };
        s.ease();
        s.keeps = s.now.eased.items.len > 0 or s.tail != null;
        for (s.now.nodes.items) |n| s.keeps = s.keeps or n.exit != null;
        try s.sent.resize(s.gpa, (s.now.instances.items.len + 16383) >> 14);
        @memset(s.sent.items, 0);
        s.fresh = true;
        s.moved = true;
    }

    fn ease(s: *Scene) void {
        const list = s.now.eased.items;
        if (list.len == 0) {
            s.going.clearRetainingCapacity();
            return;
        }
        std.sort.block(Eased, list, {}, earlier);
        const old = s.before.eased.items;
        var cursor: usize = 0;
        for (list, 0..) |*e, at| {
            e.to = s.now.instances.items[e.slot];
            const found = lower(Eased, old, e.tag) + (at - lower(Eased, list, e.tag));
            if (found >= old.len or old[found].tag != e.tag) continue;
            var from = old[found].to; var runs = false;
            const going = s.going.items;
            while (cursor < going.len and going[cursor].order < found) cursor += 1;
            if (cursor < going.len and going[cursor].order == found) {
                from = blend(going[cursor], s.now_ns);
                runs = going[cursor].track.start_ns < s.now_ns;
            }
            const to = e.to;
            const plain = (from.flags | to.flags) & flag_gradient == 0;
            if (!plain or from.kind != to.kind) continue;
            const same = std.meta.eql(from.rect, to.rect) and std.meta.eql(from.radii, to.radii);
            const tinted = from.fill == to.fill and from.edge_color == to.edge_color;
            const sized = from.edge_width == to.edge_width and from.soft == to.soft;
            if (same and tinted and sized) continue;
            const entry = s.now.items.items[e.item];
            const world = s.now.node(entry.group).world;
            const before = s.reach(from.kind, asRect(from.rect), from.soft, world);
            const going_now: Going = .{
                .slot = e.slot, .order = @intCast(at), .from = from, .to = to, .runs = runs,
                .area = join(before, entry.bounds),
                .track = .{
                    .curve = e.ease.curve, .start_ns = s.now_ns,
                    .duration_ms = e.ease.duration_ms, .from = .{ 0, 0 }, .to = .{ 1, 1 },
                },
            };
            s.passing.appendAssumeCapacity(going_now);
            s.now.instances.items[e.slot] = blend(going_now, s.now_ns);
        }
        std.mem.swap(std.ArrayList(Going), &s.going, &s.passing);
    }

    fn keepLeaving(s: *Scene) !void {
        s.tail = null;
        const old = &s.before;
        const was = old.nodes.items;
        const any_exit = for (was) |n| {
            if (n.leaving or (n.tag != 0 and n.exit != null)) break true;
        } else false;
        if (!any_exit) return;
        var starts: std.ArrayList(Start) = .empty;
        defer starts.deinit(s.gpa);
        var chain: std.ArrayList(ClipRecord) = .empty;
        defer chain.deinit(s.gpa);
        var at: usize = 0;
        while (at < was.len) {
            const n = was[at];
            const gone = n.tag != 0 and n.exit != null and !s.known(n.tag);
            if (n.leaving and !gone and n.tag != 0) {
                var home = n.exit.?;
                home.to = motion.Track.rest(home.property).to;
                home.from = null;
                try starts.append(s.gpa, .{ .tag = n.tag, .motion = home });
            }
            if (!gone) { at += 1; continue; }
            var last = at + 1;
            while (last < was.len) : (last += 1) {
                var up = was[last].parent;
                while (up != none and up > at) up = was[up].parent;
                if (up != at) break;
            }
            const now = &s.now;
            if (now.nodes.items.len + last - at >= varied) return error.OutOfMemory;
            const base: u16 = @intCast(now.nodes.items.len);
            const shift: u32 = @intCast(now.instances.items.len);
            const item_shift: u32 = @intCast(now.items.items.len);
            if (s.tail == null) s.tail = .{
                .node = base, .instance = shift, .item = item_shift,
                .gradient = @intCast(now.gradients.items.len),
                .clip = @intCast(now.clips.items.len),
            };
            const low: u16 = @intCast(at);
            const high: u16 = @intCast(last);
            const floor = n.depth - @intFromBool(n.layered());
            for (was[at..last], at..) |part, index| {
                var copy = part;
                const outer = index == at or part.parent < low or part.parent >= high;
                copy.parent = if (outer) none else part.parent - low + base;
                const inner = part.frame >= low and part.frame < high;
                copy.frame = if (inner) part.frame - low + base else base;
                copy.first = part.first - n.first + shift;
                copy.end = part.end - n.first + shift;
                copy.item_first = part.item_first - n.item_first + item_shift;
                copy.item_end = part.item_end - n.item_first + item_shift;
                copy.depth = part.depth - floor;
                copy.own = null;
                copy.bounds = null;
                copy.mask = null;
                copy.live = null;
                copy.delta = identity;
                copy.leaving = index == at;
                copy.clip, copy.inner = .{ none, none };
                if (part.effect != none) {
                    copy.effect = @intCast(now.effects.items.len);
                    try now.effects.append(s.gpa, old.effects.items[part.effect]);
                }
                if (index == at) copy.local = part.world;
                try now.nodes.append(s.gpa, copy);
            }
            for (old.instances.items[n.first..n.end]) |one| {
                var slot = one;
                const inner = slot.transform >= low and slot.transform < high;
                slot.transform = if (inner) slot.transform - low + base else base;
                chain.clearRetainingCapacity();
                var clip = one.clip;
                while (clip != none) {
                    var c = old.clips.items[clip];
                    clip = c.parent;
                    if (c.transform >= low and c.transform < high) {
                        c.transform = c.transform - low + base;
                    } else {
                        const rel = mul(invert(n.world), old.node(c.transform).world);
                        const kept = boundsOf(rel, asRect(c.rect));
                        c.rect = .{ kept.x, kept.y, kept.w, kept.h };
                        c.transform = base;
                    }
                    try chain.append(s.gpa, c);
                }
                slot.clip = none;
                while (chain.pop()) |c| {
                    var linked = c;
                    linked.parent = slot.clip;
                    slot.clip = @intCast(now.clips.items.len);
                    try now.clips.append(s.gpa, linked);
                }
                if (slot.flags & flag_gradient != 0) {
                    try now.gradients.append(s.gpa, old.gradients.items[slot.fill]);
                    slot.fill = @intCast(now.gradients.items.len - 1);
                }
                try now.instances.append(s.gpa, slot);
                if (slot.kind == .mask) s.textures.hold(slot.texture, s.index);
                if (slot.kind != .picture) continue;
                s.textures.holdPicture(slot.texture, slot.layer, s.index);
            }
            for (old.items.items[n.item_first..n.item_end]) |e| {
                var entry = e;
                entry.first = e.first - n.first + shift;
                const inner = e.group >= low and e.group < high;
                entry.group = if (inner) e.group - low + base else base;
                try now.items.append(s.gpa, entry);
            }
            try now.tags.append(s.gpa, n.tag);
            if (!n.leaving) try starts.append(s.gpa, .{ .tag = n.tag, .motion = n.exit.? });
            at = last;
        }
        if (s.tail != null) std.mem.sortUnstable(Tag, s.now.tags.items, {}, std.sort.asc(Tag));
        for (starts.items) |one| try s.animate(one.tag, one.motion, s.now_ns);
    }

    fn dropLeft(s: *Scene, now_ns: u64) void {
        const tail = s.tail orelse return;
        const nodes = s.now.nodes.items;
        for (nodes[tail.node..]) |n| {
            if (n.parent != none or n.shade < 1.0 / 512.0) continue;
            for (s.tracks(n.tag)) |o| if (!o.track.at(now_ns).done) return;
        }
        for (nodes[tail.node..], 0..) |n, at| if (n.bounds) |b| {
            const group: u16 = @intCast(tail.node + at);
            if (s.shown(nodes, group, n.delta, n.mask, b)) |r| s.mark(r);
        };
        const now = &s.now;
        now.nodes.shrinkRetainingCapacity(tail.node);
        now.instances.shrinkRetainingCapacity(tail.instance);
        const words = (now.instances.items.len + 16383) >> 14;
        if (s.sent.items.len > words) s.sent.shrinkRetainingCapacity(words);
        now.items.shrinkRetainingCapacity(tail.item);
        now.chunks.shrinkRetainingCapacity(tail.item >> 6);
        now.gradients.shrinkRetainingCapacity(tail.gradient);
        now.clips.shrinkRetainingCapacity(tail.clip);
        now.tags.clearRetainingCapacity();
        for (now.nodes.items) |n| if (n.tag != 0) now.tags.appendAssumeCapacity(n.tag);
        std.mem.sortUnstable(Tag, now.tags.items, {}, std.sort.asc(Tag));
        s.prune();
        s.tail = null;
        s.moved = true;
    }

    pub fn animate(s: *Scene, tag: Tag, value: zui.Motion, now_ns: u64) Allocator.Error!void {
        if (tag == 0 or !s.known(tag)) return;
        s.moved = true;
        for (s.tracks(tag)) |*o| {
            if (o.property == value.property) return o.track.go(now_ns, value);
        }
        var track = motion.Track.rest(value.property);
        track.go(now_ns, value);
        const owned: Owned = .{ .tag = tag, .property = value.property, .track = track };
        try s.owned.insert(s.gpa, lower(Owned, s.owned.items, tag), owned);
    }

    pub fn advance(s: *Scene, now_ns: u64) bool {
        s.now_ns = now_ns;
        s.step_ns = std.math.maxInt(u64);
        var active = false; var live = s.moved or s.loose;
        for (s.owned.items) |*o| {
            live = live or !o.track.rested();
            const state = o.track.at(now_ns);
            const due = if (state.done) std.math.maxInt(u64) else o.track.dueNs(now_ns);
            active = active or due == 0;
            if (due != 0) s.step_ns = @min(s.step_ns, due);
            if (!state.done or o.track.rested()) continue;
            o.track.settle();
            s.moved = true;
        }
        const timed = s.step_ns != std.math.maxInt(u64);
        const nodes = s.now.nodes.items;
        var shifted = false;
        for (nodes[0..if (live) nodes.len else 0], 0..) |*n, at| {
            const led = n.parent != none and nodes[n.parent].shifted;
            const own = if (n.tag != 0) s.tracks(n.tag) else s.owned.items[0..0];
            n.shifted = false;
            if (!s.loose and !led and own.len == 0) continue;
            const delta = n.delta; const shade = n.shade;
            const hue = n.hue; const old_mask = n.mask;
            s.locate(n);
            for (own) |o| {
                s.step_ns = @min(s.step_ns, o.track.stepNs(o.property, n.mask, n.box(), s.scale));
            }
            const same = std.meta.eql(.{ delta, shade, hue }, .{ n.delta, n.shade, n.hue });
            n.shifted = !same or !std.meta.eql(old_mask, n.mask);
            shifted = shifted or n.shifted;
            if (same or own.len == 0) continue;
            const bounds = n.bounds orelse continue;
            const Span = struct { m: [6]f32, k: ?Rect };
            for ([2]Span{ .{ .m = delta, .k = old_mask }, .{ .m = n.delta, .k = n.mask } }) |sp| {
                const r = s.shown(nodes, @intCast(at), sp.m, sp.k, bounds);
                if (r) |box| s.mark(box);
            }
        }
        if (shifted) s.refresh();
        var kept: usize = 0;
        for (s.owned.items) |o| {
            if (o.track.still(o.property)) continue;
            s.owned.items[kept] = o; kept += 1;
        }
        s.loose = kept < s.owned.items.len;
        s.moved = s.moved or s.loose;
        s.owned.shrinkRetainingCapacity(kept);
        var moving: usize = 0;
        for (s.going.items) |held| {
            var one = held;
            const o = blend(one, now_ns);
            s.now.instances.items[one.slot] = o;
            const world = s.now.node(o.transform).world;
            one.area = join(one.area, s.reach(o.kind, asRect(o.rect), o.soft, world));
            const page = one.slot >> 8;
            if ((page >> 6) < s.sent.items.len) {
                s.sent.items[page >> 6] &= ~(@as(u64, 1) << @intCast(page & 63));
            }
            if (s.diff) s.mark(one.area);
            if (one.track.at(now_ns).done) continue;
            s.going.items[moving] = one;
            moving += 1;
        }
        s.going.shrinkRetainingCapacity(moving);
        s.dropLeft(now_ns);
        return moving > 0 or active or (timed and (!s.diff or s.whole or s.damage.items.len > 0));
    }

    pub fn steps(s: *const Scene, area: Rect, from: ?u16, out: *std.ArrayList(Step)) !void {
        const nodes = s.now.nodes.items;
        var at: u32 = if (from) |f| nodes[f].item_first else 0;
        const total: u32 = @intCast(s.now.items.items.len);
        const stop = if (from) |f| nodes[f].item_end else total;
        const depth: u8 = if (from) |f| nodes[f].depth + 1 else 1;
        var node_end: usize = nodes.len;
        if (from) |f| {
            node_end = f + 1;
            while (node_end < nodes.len) : (node_end += 1) {
                const up = nodes[node_end].parent;
                if (up == none or up < f) break;
            }
        }
        var next: usize = if (from) |f| f + 1 else 0;
        var run: ?[2]u32 = null;
        var cached_group: u32 = std.math.maxInt(u32);
        var delta: [6]f32 = identity;
        var direct = true;
        var local = area;
        while (true) {
            while (next < node_end and nodes[next].item_first < at) next += 1;
            if (next < node_end and nodes[next].item_first == at) {
                const n = nodes[next];
                const lay = n.layered();
                const layer_hit = lay and n.depth == depth;
                const back_hit = n.hasBackdrop() and n.depth == depth - @intFromBool(!lay);
                if (back_hit) {
                    try s.flush(out, &run);
                    const box = if (s.clipped(@intCast(next))) |k| k.rect else null;
                    if (box == null or box.?.meets(area)) {
                        try out.append(s.gpa, .{ .backdrop = @intCast(next) });
                    }
                }
                if (layer_hit) {
                    try s.flush(out, &run);
                    const box = if (s.clipped(@intCast(next))) |k| k.rect else null;
                    if (box == null or box.?.meets(area)) {
                        try out.append(s.gpa, .{ .layer = @intCast(next) });
                    }
                    at = n.item_end; next += 1; continue;
                }
                if (!n.layered() and !back_hit and (n.live == null or !n.live.?.meets(area))) {
                    if (n.item_end > at) try s.flush(out, &run);
                    at = n.item_end; next += 1; continue;
                }
                next += 1; continue;
            }
            if (at >= stop) break;
            const e = s.now.items.items[at];
            if (e.group != cached_group) {
                cached_group = e.group;
                delta = if (e.group == none) identity else nodes[e.group].delta;
                direct = delta[0] == 1 and delta[1] == 0 and delta[2] == 0 and delta[3] == 1;
                local = area; local.x -= delta[4]; local.y -= delta[5];
            }
            const box = if (direct) local else area;
            const aligned = at & 63 == 0 and at + 64 <= stop;
            const clear = next >= node_end or nodes[next].item_first >= at + 64;
            if (aligned and clear) {
                const c = s.now.chunks.items[at >> 6];
                const keep = c.group == varied or
                    (if (direct) c.bounds else boundsOf(delta, c.bounds)).meets(box);
                if (!keep) { try s.flush(out, &run); at += 64; continue; }
            }
            const hit = (if (direct) e.bounds else boundsOf(delta, e.bounds)).meets(box);
            if (hit) {
                const last = e.first + e.count - 1;
                if (run) |*r| r[1] = last else run = .{ e.first, last };
            }
            at += 1;
        }
        try s.flush(out, &run);
    }

    pub fn records(
        s: *const Scene, epoch_ns: u64,
        transforms: *std.ArrayList(TransformRecord), motions: *std.ArrayList(MotionRecord),
    ) !void {
        if (s.now.nodes.items.len + s.owned.items.len >= varied) return error.OutOfMemory;
        transforms.clearRetainingCapacity();
        motions.clearRetainingCapacity();
        var extra: u16 = @intCast(s.now.nodes.items.len);
        for (s.now.nodes.items) |n| {
            var head = none;
            for (s.tracks(n.tag)) |o| {
                try motions.append(s.gpa, motionRecord(o, epoch_ns, head));
                head = @intCast(motions.items.len - 1);
            }
            const outer = s.outside(transforms.items, n);
            if (head == none) {
                try transforms.append(s.gpa, .{
                    .matrix = mul(outer.matrix, n.local), .parent = outer.anchor, .motion = none,
                });
                continue;
            }
            const plain = std.meta.eql(outer.matrix, identity);
            const parent = if (plain) outer.anchor else extra;
            try transforms.append(s.gpa, .{ .matrix = n.local, .parent = parent, .motion = head });
            extra += @intFromBool(!plain);
        }
        for (s.now.nodes.items, 0..) |n, index| {
            if (transforms.items[index].motion == none) continue;
            const outer = s.outside(transforms.items, n);
            if (std.meta.eql(outer.matrix, identity)) continue;
            try transforms.append(s.gpa, .{
                .matrix = outer.matrix, .parent = outer.anchor, .motion = none,
            });
        }
    }

    fn outside(s: *const Scene, transforms: []const TransformRecord, n: Node) Outside {
        if (n.parent == none) return .{ .matrix = identity, .anchor = none };
        const parent = s.now.nodes.items[n.parent];
        const record = &transforms[n.parent];
        const anchor = if (record.motion != none) n.parent else record.parent;
        if (anchor == none) return .{ .matrix = parent.world, .anchor = none };
        const base = s.now.nodes.items[anchor].world;
        return .{ .matrix = mul(invert(base), parent.world), .anchor = anchor };
    }

    pub fn gather(s: *Scene, rect: ?Rect) void {
        const r = rect orelse return;
        if (!(r.w > 0 and r.h > 0)) return;
        for (s.damage.items) |d| {
            const wide = r.x >= d.x and r.x + r.w <= d.x + d.w;
            if (wide and r.y >= d.y and r.y + r.h <= d.y + d.h) return;
        }
        if (s.home) |c| if (c.target.holds(c.deviceBox(r))) return;
        s.mark(r);
        const list = s.damage.items;
        const given = if (s.home) |c| c.target.damaged > 0 else false;
        if (list.len <= @as(usize, if (given) 3 * marks else marks)) return;
        var pair = [2]usize{ 0, 1 };
        var least = std.math.inf(f32);
        for (list, 0..) |a, i| for (list[i + 1 ..], i + 1..) |b, j| {
            const added = a.join(b).area() - a.area() - b.area();
            if (added >= least) continue;
            least = added;
            pair = .{ i, j };
        };
        list[pair[0]] = list[pair[0]].join(list[pair[1]]);
        _ = s.damage.swapRemove(pair[1]);
    }

    fn flush(s: *const Scene, out: *std.ArrayList(Step), run: *?[2]u32) !void {
        const r = run.* orelse return;
        run.* = null;
        try out.append(s.gpa, .{ .draw = .{ .first = r[0], .count = r[1] - r[0] + 1 } });
    }

    fn refresh(s: *Scene) void {
        const nodes = s.now.nodes.items;
        for (nodes) |*n| n.live = if (n.own) |b| boundsOf(n.delta, b) else null;
        const all: Rect = .{ .x = -1e30, .y = -1e30, .w = 2e30, .h = 2e30 };
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            const n = &nodes[i];
            if (n.layered() or n.hasBackdrop()) {
                const box = if (s.clipped(@intCast(i))) |k| k.rect else all;
                n.live = if (n.layered()) box else join(n.live, box);
            } else if (n.mask) |m| {
                if (n.live) |l| {
                    const r = l.overlap(m);
                    n.live = if (r.w > 0 and r.h > 0) r else null;
                }
            }
            if (n.parent != none) {
                if (n.live) |l| nodes[n.parent].live = join(nodes[n.parent].live, l);
            }
        }
    }

    fn prune(s: *Scene) void {
        var kept: usize = 0;
        for (s.owned.items) |o| if (s.known(o.tag)) { s.owned.items[kept] = o; kept += 1; };
        s.owned.shrinkRetainingCapacity(kept);
    }

    fn known(s: *const Scene, tag: Tag) bool {
        const tags = s.now.tags.items;
        const at = lower(Tag, tags, tag);
        return at < tags.len and tags[at] == tag;
    }

    fn tracks(s: *const Scene, tag: Tag) []Owned {
        const all = s.owned.items;
        const low = lower(Owned, all, tag);
        var high = low;
        while (high < all.len and all[high].tag == tag) high += 1;
        return all[low..high];
    }

    pub fn clipped(s: *const Scene, at: u16) ?zui.Clip { return s.within(at, s.now.node(at).clip); }

    pub fn within(s: *const Scene, at: u16, chain: u16) ?zui.Clip {
        const n = s.now.nodes.items[at];
        var r = n.box(); var least = std.math.inf(f32); var radius: f32 = 0; var clip = chain;
        while (clip != none) {
            const c = s.now.clips.items[clip];
            const frame = s.now.node(c.transform);
            const m = mul(frame.delta, frame.world);
            const b = boundsOf(m, asRect(c.rect));
            r = if (r) |o| o.overlap(b) else b;
            if (c.radius > 0 and b.w * b.h < least) {
                least = b.w * b.h;
                radius = c.radius * @sqrt(@abs(m[0] * m[3] - m[1] * m[2]));
            }
            clip = c.parent;
        }
        const box = r orelse return null;
        const fits = least - box.w * box.h <= 0.5 * (box.w + box.h);
        return .{ .rect = box, .radius = if (fits) radius else 0 };
    }

    pub fn layerKey(s: *const Scene, at: u16, box: [4]f32) u64 {
        const nodes = s.now.nodes.items;
        var last = @as(usize, at) + 1;
        while (last < nodes.len) : (last += 1) {
            var up = nodes[last].parent;
            while (up != none and up > at) up = nodes[up].parent;
            if (up != at) break;
        }
        const n = &nodes[at];
        const spot: Rect = n.bounds orelse .{};
        const from = [2]f32{ box[0], box[1] };
        var hash = std.hash.Wyhash.init(n.content);
        feed(&hash, .{ box[2], box[3], n.blur });
        var clip = n.inner;
        while (clip != none) : (clip = s.now.clips.items[clip].parent) {
            const c = s.now.clips.items[clip];
            feed(&hash, .{ s.sidesOf(c, box), c.radius });
        }
        var still = true;
        for (s.going.items) |g| still = still and (g.slot < n.first or g.slot >= n.end);
        for (nodes[at..last], at..) |part, index| {
            feed(&hash, .{ placed(part.delta, spot, from, s.scale), part.shade, part.hue });
            if (part.hasBackdrop()) feed(&hash, .{ part.hash, part.world, box });
            if (index > at and part.layered()) {
                const k = s.clipped(@intCast(index));
                feed(&hash, .{ part.blur, part.fade, if (k) |o| o.radius else 0 });
                for ([2]?Rect{ part.box(), if (k) |o| o.rect else null }) |edge| {
                    const r = edge orelse Rect{ .x = -from[0], .y = -from[1], .w = -1 };
                    feed(&hash, placed(identity, r, from, s.scale));
                }
            }
            if (part.tag == 0) continue;
            for (s.tracks(part.tag)) |o| still = still and o.track.at(s.now_ns).done;
        }
        return if (still) hash.final() else 0;
    }

    fn contentOf(s: *const Scene, at: u16) u64 {
        const n = &s.now.nodes.items[at];
        const spot: Rect = n.bounds orelse .{};
        const from = [2]f32{ spot.x * s.scale, spot.y * s.scale };
        var hash = std.hash.Wyhash.init(@as(u32, @bitCast(s.scale)));
        var held: u32 = std.math.maxInt(u32);
        for (s.now.instances.items[n.first..n.end]) |one| {
            var slot = one;
            slot.clip = @intFromBool(held != one.clip);
            slot.transform = if (one.transform == none) 0 else one.transform -| at;
            if (slot.clip != 0) {
                held = one.clip;
                var clip = one.clip;
                while (clip != none and (n.inner == none or clip > n.inner)) {
                    const c = s.now.clips.items[clip];
                    const owner = if (c.transform == none) 0 else c.transform -| at;
                    const m = s.now.node(c.transform).world;
                    feed(&hash, .{ placed(m, asRect(c.rect), from, s.scale), c.radius, owner });
                    clip = c.parent;
                }
                var outer: u32 = 0;
                while (clip != none) : (outer += 1) clip = s.now.clips.items[clip].parent;
                feed(&hash, outer);
            }
            if (slot.flags & flag_gradient != 0) {
                feed(&hash, s.now.gradients.items[slot.fill]);
                slot.fill = 0;
            }
            const m = s.now.node(one.transform).world;
            feed(&hash, placed(m, asRect(one.rect), from, s.scale));
            hash.update(std.mem.asBytes(&slot)[16..]);
        }
        return hash.final();
    }

    fn sidesOf(s: *const Scene, c: ClipRecord, box: [4]f32) Place {
        const V = @Vector(4, f32);
        const frame = s.now.node(c.transform);
        const m = mul(frame.delta, frame.world);
        const ends: V = asRect(box).ends();
        const r = asRect(c.rect);
        if (m[1] != 0 or m[2] != 0) return placed(m, r, .{ ends[0], ends[1] }, s.scale);
        const near = 8 + 2 * c.radius * @max(@abs(m[0]), @abs(m[3])) * s.scale;
        const far = std.math.inf(f32);
        const sides = @as(V, boundsOf(m, r).ends()) * @as(V, @splat(s.scale)) - ends;
        const inner = @min(sides, V{ far, far, near, near });
        return .{
            .turn = .{ m[0], m[1], m[2], m[3] },
            .at = grain(@max(inner, V{ -near, -near, -far, -far })),
        };
    }

    fn locate(s: *Scene, n: *Node) void {
        const up = s.now.node(n.parent);
        const around = if (up.inner == up.clip) up.mask else up.box();
        if (n.tag == 0 or s.tracks(n.tag).len == 0) {
            n.delta = up.delta; n.shade = up.shade; n.hue = up.hue;
        } else {
            var local = n.local; var shade: f32 = 1; var hue = up.hue;
            for (s.tracks(n.tag)) |o| {
                const v = o.track.at(s.now_ns).value;
                switch (o.property) {
                    .translation => local = mul(.{ 1, 0, 0, 1, v[0], v[1] }, local),
                    .scale => local = mul(local, .{ v[0], 0, 0, v[1], 0, 0 }),
                    .opacity => shade *= v[0],
                    .tone => hue = .{ hue[0] * v[0], hue[1] * v[1] },
                }
            }
            n.hue = hue;
            const moved = mul(mul(up.delta, up.world), local);
            n.delta = mul(moved, invert(n.world));
            n.shade = shade * up.shade;
        }
        n.mask = if (n.box()) |b| (if (around) |m| m.overlap(b) else b) else around;
    }

    fn mark(s: *Scene, rect: Rect) void {
        if (!s.diff) return;
        s.damage.append(s.gpa, rect) catch { s.whole = true; };
    }

    fn open(s: *Scene, tag: Tag, g: zui.Group) !void {
        const parent = s.stack.last() orelse none;
        const index = s.now.nodes.items.len;
        if (index >= varied) return error.OutOfMemory;
        const up = s.now.node(parent);
        const hash = if (s.diff) hashOf(up.hash, g) else 0;
        if (tag == 0 and g.clip != null and hash != 0) {
            if (s.again(parent, hash)) |same| return s.stack.append(s.gpa, same);
        }
        const moved = tag != 0 or !std.meta.eql(g.transform, identity);
        var made: Node = .{
            .tag = tag, .parent = parent, .frame = if (moved) @intCast(index) else up.frame,
            .local = g.transform, .world = if (moved) mul(up.world, g.transform) else up.world,
            .hash = hash, .clip = up.inner,
            .area = if (g.clip) |c| c.rect else null, .alpha = up.alpha * g.alpha,
            .tone = .{ up.tone[0] * g.tone[0], up.tone[1] * g.tone[1] },
            .fade = g.fade, .exit = g.exit, .blur = @max(0, g.blur),
            .backdrop_blur = @max(0, g.backdrop_blur),
            .depth = up.depth + @intFromBool(g.fade != null or g.blur > 0),
            .first = @intCast(s.now.instances.items.len),
            .item_first = @intCast(s.now.items.items.len),
        };
        if (g.glass) |gl| {
            made.effect = @intCast(s.now.effects.items.len);
            try s.now.effects.append(s.gpa, .{ .glass = gl.* });
        } else if (g.progressive_blur) |pb| {
            made.effect = @intCast(s.now.effects.items.len);
            try s.now.effects.append(s.gpa, .{ .progressive_blur = pb.* });
        } else if (g.theme_wave) |tw| {
            made.effect = @intCast(s.now.effects.items.len);
            try s.now.effects.append(s.gpa, .{ .theme_wave = tw.* });
        }
        if (g.clip) |c| made.clip = try s.cut(made, c);
        made.inner = try sheets.inside(s, &made);
        try s.now.nodes.append(s.gpa, made);
        try s.stack.append(s.gpa, @intCast(index));
    }

    fn again(s: *const Scene, parent: u16, hash: u64) ?u16 {
        const nodes = s.now.nodes.items;
        if (nodes.len == 0) return null;
        var at: u16 = @intCast(nodes.len - 1);
        while (nodes[at].parent != parent) {
            at = nodes[at].parent;
            if (at == none) return null;
        }
        const n = &nodes[at];
        const plain = n.tag == 0 and !n.layered() and !n.hasBackdrop();
        const last = n.end == s.now.instances.items.len and n.item_end == s.now.items.items.len;
        return if (n.hash == hash and plain and last) at else null;
    }

    fn cut(s: *Scene, made: Node, c: zui.Clip) !u16 {
        var rect = c.rect;
        var outer = made.clip;
        if (outer != none and made.tag == 0) {
            const o = s.now.clips.items[outer];
            const held = s.now.node(o.transform).world;
            const rel = if (made.frame == o.transform) identity else mul(invert(made.world), held);
            const plain = o.radius == 0 and rel[1] == 0 and rel[2] == 0;
            var group = made.parent;
            while (group != o.transform and s.now.nodes.items[group].tag == 0) {
                group = s.now.nodes.items[group].parent;
            }
            if (plain and group == o.transform) {
                const both = rect.overlap(boundsOf(rel, asRect(o.rect)));
                const V = @Vector(4, f32);
                const lost = @abs(@as(V, both.ends()) - @as(V, rect.ends()));
                if (c.radius == 0 or @reduce(.Max, lost) < 1.0 / 1024.0) {
                    rect = both;
                    outer = o.parent;
                }
            }
        }
        try s.now.clips.append(s.gpa, .{
            .rect = .{ rect.x, rect.y, rect.w, rect.h },
            .radius = c.radius, .transform = made.frame, .parent = outer,
        });
        return @intCast(s.now.clips.items.len - 1);
    }

    fn add(s: *Scene, tag: Tag, value: zui.Item) !void {
        const group = s.stack.last() orelse none;
        const owner = s.now.node(group);
        const seed = if (tag == 0) owner.hash else std.hash.Wyhash.hash(
            owner.hash, std.mem.asBytes(&tag),
        );
        const hash = if (s.diff) hashOf(seed, value) else 0;
        const first = s.now.instances.items.len;
        switch (value) {
            .box => |b| {
                const slot = try s.put(.box, b.rect, 1);
                slot.radii = toHalf(b.radii);
                if (b.edge) |e| {
                    slot.edge_color = pack(e.color);
                    slot.edge_width = @floatCast(e.width);
                }
                try s.paint(slot, b.fill);
                if (b.ease) |e| if (tag != 0) try s.now.eased.append(s.gpa, .{
                    .tag = tag, .slot = @intCast(s.now.instances.items.len - 1),
                    .item = @intCast(s.now.items.items.len), .ease = e,
                });
                try s.now.items.append(s.gpa, .{
                    .bounds = s.reach(.box, b.rect, 0, owner.world),
                    .hash = hash, .first = @intCast(first), .count = 1, .group = group,
                });
                return;
            },
            .shadow => |d| {
                const v = d.shadow;
                const rect: Rect = .{
                    .x = d.rect.x + v.offset[0] - v.spread, .y = d.rect.y + v.offset[1] - v.spread,
                    .w = d.rect.w + 2 * v.spread, .h = d.rect.h + 2 * v.spread,
                };
                if (rect.w <= 0 or rect.h <= 0) return;
                const slot = try s.put(.shadow, rect, 1);
                var radii = d.radii;
                for (&radii) |*r| r.* = @max(0, r.* + v.spread);
                slot.radii = toHalf(radii);
                slot.fill = pack(v.color);
                const soft_h: f16 = @floatCast(@max(0, v.blur));
                slot.soft = soft_h;
                if (d.ease) |e| if (tag != 0) try s.now.eased.append(s.gpa, .{
                    .tag = tag, .slot = @intCast(s.now.instances.items.len - 1),
                    .item = @intCast(s.now.items.items.len), .ease = e,
                });
                try s.now.items.append(s.gpa, .{
                    .bounds = s.reach(.shadow, rect, soft_h, owner.world),
                    .hash = hash, .first = @intCast(first), .count = 1, .group = group,
                });
                return;
            },
            .picture => |p| try s.picture(p),
            .glyphs => |g| {
                if (g.quads.len == 0) return;
                const colored = g.page & tex.colored_page != 0;
                const place = tex.placeOf(g.page);
                const V = @Vector(4, f32); const zero: V = @splat(0); const top: V = @splat(65535);
                const scale: V = @splat(65535.0 / @as(f32, @floatFromInt(zui.glyph_side)));
                var base: Instance = .{
                    .rect = undefined, .fill = pack(g.color), .layer = place.layer, .kind = .mask,
                    .flags = if (colored) flag_colored else 0, .transform = owner.frame,
                    .clip = owner.inner, .opacity = @floatCast(std.math.clamp(owner.alpha, 0, 1)),
                    .tone = .{ byte(owner.tone[0]), byte(owner.tone[1]) }, .texture = place.texture,
                };
                try s.now.items.ensureUnusedCapacity(s.gpa, (g.quads.len + 65534) / 65535);
                const dst = try s.now.instances.addManyAsSlice(s.gpa, g.quads.len);
                var off: usize = 0; var part: u64 = 0;
                while (off < g.quads.len) : (part += 1) {
                    const count = @min(g.quads.len - off, 65535);
                    var min_x = std.math.inf(f32); var min_y = min_x;
                    var max_x = -min_x; var max_y = -min_x;
                    for (g.quads[off .. off + count], dst[off .. off + count]) |q, *slot| {
                        const r = q.dest; const c = q.source;
                        min_x = @min(min_x, r.x); min_y = @min(min_y, r.y);
                        max_x = @max(max_x, r.x + r.w); max_y = @max(max_y, r.y + r.h);
                        base.rect = .{ r.x, r.y, r.w, r.h };
                        const uv = V{ c.x, c.y, c.x + c.w, c.y + c.h } * scale;
                        const clamped = @max(zero, @min(uv, top)) + @as(V, @splat(0.5));
                        base.source = @as(@Vector(4, u16), @intFromFloat(clamped));
                        slot.* = base;
                    }
                    const local: Rect = .{
                        .x = min_x, .y = min_y, .w = max_x - min_x, .h = max_y - min_y,
                    };
                    const wide = s.reach(.mask, local, 0, owner.world);
                    s.now.items.appendAssumeCapacity(.{
                        .bounds = wide, .hash = hash +% part,
                        .first = @intCast(first + off), .count = @intCast(count), .group = group,
                    });
                    off += count;
                }
                return;
            },
            .path => |p| {
                const w = owner.world;
                const scale = [2]f32{
                    std.math.hypot(w[0], w[1]) * s.scale,
                    std.math.hypot(w[2], w[3]) * s.scale,
                };
                const id = if (p.id != 0) p.id else hash;
                if (p.fill) |fill| if (try s.textures.path(p, scale, .fill, s.index)) |spot| {
                    try s.paint(try s.mask(spot, scale, id), fill);
                };
                if (p.stroke) |stroke| if (try s.textures.path(p, scale, .stroke, s.index)) |spot| {
                    (try s.mask(spot, scale, ~id)).fill = pack(stroke.color);
                };
            },
        }
        const added = s.now.instances.items[first..];
        if (added.len == 0) return;
        var box: ?Rect = null;
        for (added) |slot| {
            box = join(box, s.reach(slot.kind, asRect(slot.rect), slot.soft, owner.world));
        }
        try s.now.items.append(s.gpa, .{
            .bounds = box.?, .hash = hash,
            .first = @intCast(first), .count = @intCast(added.len), .group = group,
        });
    }

    fn reach(s: *const Scene, kind: Kind, r: Rect, soft: f32, m: [6]f32) Rect {
        const level = m[1] == 0 and m[2] == 0 and r.w > 0 and r.h > 0;
        var pad = soft * 1.5;
        if (!level and (kind == .box or kind == .picture)) {
            const least = @min(std.math.hypot(m[0], m[1]), std.math.hypot(m[2], m[3]));
            pad = 1 / @max(least * s.scale, 0.0001);
        }
        const local = widen(r, pad);
        return if (std.meta.eql(m, identity)) local else boundsOf(m, local);
    }

    pub fn shown(
        s: *const Scene, nodes: []const Node, group: u16, delta: [6]f32, edge: ?Rect, bounds: Rect,
    ) ?Rect {
        const still = std.meta.eql(delta, identity);
        var r = if (still) bounds else widen(boundsOf(delta, bounds), 1 / s.scale);
        if (edge) |m| r = r.overlap(m);
        var at = group;
        while (at != none and nodes[at].depth > 0) : (at = nodes[at].parent) {
            if (r.w <= 0 or r.h <= 0) return null;
            if (nodes[at].blur > 0) r = widen(r, 2 * nodes[at].blur + 2);
            if (if (at == group) edge else nodes[at].mask) |m| r = r.overlap(m);
        }
        return if (r.w > 0 and r.h > 0) r else null;
    }

    fn picture(s: *Scene, p: @FieldType(zui.Item, "picture")) !void {
        const found = s.textures.picture(p.key, s.index) orelse return;
        if (!found.ready) return;
        const size = [2]f32{ @floatFromInt(found.width), @floatFromInt(found.height) };
        var rect = p.rect;
        var crop: Rect = .{ .w = size[0], .h = size[1] };
        const wide = p.rect.w / size[0];
        const high = p.rect.h / size[1];
        switch (p.fit) {
            .fill => {},
            .cover => {
                const ratio = @max(wide, high);
                crop.w = p.rect.w / ratio;
                crop.h = p.rect.h / ratio;
                crop.x = (size[0] - crop.w) / 2;
                crop.y = (size[1] - crop.h) / 2;
            },
            .contain => {
                const ratio = @min(wide, high);
                rect.w = size[0] * ratio;
                rect.h = size[1] * ratio;
                rect.x += (p.rect.w - rect.w) / 2;
                rect.y += (p.rect.h - rect.h) / 2;
            },
        }
        const slot = try s.put(.picture, rect, p.alpha);
        const ends: u64 = @bitCast(@as(@Vector(4, f16), toHalf(p.fade)));
        slot.radii = toHalf(p.radii);
        slot.texture = found.texture;
        slot.layer = found.layer;
        const id = std.hash.Wyhash.hash(0, p.key);
        std.mem.writeInt(u56, &slot.mark, @truncate(id), .little);
        slot.fill = @truncate(ends);
        slot.edge_color = @intCast(ends >> 32);
        if (ends != 0) slot.flags = flag_faded;
        const tex_w: f32 = @floatFromInt(found.side);
        const tex_h: f32 = @floatFromInt(if (found.tex_h != 0) found.tex_h else found.side);
        slot.source = cornersRect(crop, tex_w, tex_h);
        if (p.flip_y) std.mem.swap(u16, &slot.source[1], &slot.source[3]);
    }

    fn put(s: *Scene, kind: Kind, rect: Rect, alpha: f32) !*Instance {
        const owner = s.now.node(s.stack.last() orelse none);
        const slot = try s.now.instances.addOne(s.gpa);
        slot.* = .{
            .rect = .{ rect.x, rect.y, rect.w, rect.h }, .kind = kind,
            .transform = owner.frame, .clip = owner.inner,
            .opacity = @floatCast(std.math.clamp(alpha * owner.alpha, 0, 1)),
            .tone = .{ byte(owner.tone[0]), byte(owner.tone[1]) },
        };
        return slot;
    }

    fn mask(s: *Scene, spot: tex.Spot, scale: [2]f32, id: u64) !*Instance {
        const width: f32 = @floatFromInt(spot.width);
        const height: f32 = @floatFromInt(spot.height);
        const rect: Rect = .{
            .x = spot.origin[0] / scale[0], .y = spot.origin[1] / scale[1],
            .w = width / scale[0], .h = height / scale[1],
        };
        const slot = try s.put(.mask, rect, 1);
        slot.texture = spot.texture;
        slot.layer = spot.layer;
        std.mem.writeInt(u56, &slot.mark, @truncate(id), .little);
        const at = [2]f32{ @floatFromInt(spot.x), @floatFromInt(spot.y) };
        const source: Rect = .{ .x = at[0], .y = at[1], .w = width, .h = height };
        const side: f32 = @floatFromInt(zui.glyph_side);
        slot.source = cornersRect(source, side, side);
        return slot;
    }

    fn paint(s: *Scene, slot: *Instance, fill: zui.Fill) !void {
        const gradient = switch (fill) {
            .color => |c| { slot.fill = pack(c); return; },
            .gradient => |g| g,
        };
        var record: GradientRecord = switch (gradient) {
            .linear => |l| linear: {
                const a = l.angle_degrees * std.math.pi / 180;
                break :linear .{ .kind = 0, .params = .{ @sin(a), -@cos(a), 0, 0 } };
            },
            .radial => |r| .{
                .kind = 1, .params = .{ r.center[0], r.center[1], r.radius[0], r.radius[1] },
            },
        };
        const stops = switch (gradient) { inline else => |g| g.stops };
        record.count = @intCast(@min(stops.len, record.colors.len));
        for (stops[0..record.count], 0..) |stop, at| {
            record.colors[at] = pack(stop.color);
            record.positions[at] = stop.position;
        }
        slot.fill = @intCast(s.now.gradients.items.len);
        slot.flags |= flag_gradient;
        try s.now.gradients.append(s.gpa, record);
    }
};

const root: Node = .{
    .tag = 0, .parent = none, .frame = none, .local = identity, .world = identity,
    .hash = 0, .clip = none, .alpha = 1, .tone = .{ 1, 1 }, .fade = null,
    .depth = 0, .first = 0,
};

fn blend(g: Going, now_ns: u64) Instance {
    const t = g.track.at(now_ns).value[0]; const h: f16 = @floatCast(t); var out = g.to;
    for (&out.rect, g.from.rect, g.to.rect) |*o, a, b| o.* = a + (b - a) * t;
    for (&out.radii, g.from.radii, g.to.radii) |*o, a, b| o.* = a + (b - a) * h;
    out.edge_width = g.from.edge_width + (g.to.edge_width - g.from.edge_width) * h;
    out.soft = g.from.soft + (g.to.soft - g.from.soft) * h;
    inline for (.{ "fill", "edge_color" }) |name| {
        var mixed: zui.Color = undefined;
        for (&mixed, 0..) |*channel, at| {
            const shift: u5 = @intCast(at * 8);
            const a: f32 = @floatFromInt((@field(g.from, name) >> shift) & 0xff);
            const b: f32 = @floatFromInt((@field(g.to, name) >> shift) & 0xff);
            channel.* = (a + (b - a) * t) / 255;
        }
        @field(out, name) = pack(mixed);
    }
    return out;
}

fn motionRecord(o: Owned, epoch_ns: u64, next: u16) MotionRecord {
    const t = o.track;
    const gap: i64 = @bitCast(t.start_ns -% epoch_ns);
    return .{
        .from = t.from, .velocity = t.velocity, .to = t.to,
        .start = @floatCast(@as(f64, @floatFromInt(gap)) / 1e9), .duration = t.duration_ms,
        .property = @backingInt(o.property), .curve = @backingInt(t.curve), .next = next,
        .cycle = @as(u32, t.repeat) | (@as(u32, @intFromBool(t.alternate)) << 16),
        .params = switch (t.curve) {
            .cubic => |c| c, .spring => |sp| .{ sp.stiffness, sp.damping, sp.mass, 0 },
            .decay => |d| .{ d.time_constant_ms, 0, 0, 0 },
        },
    };
}

fn hashOf(seed: u64, value: anytype) u64 {
    if (@TypeOf(value) == zui.Item) switch (value) {
        .box => |b| if (b.fill == .color and b.edge == null and b.ease == null) {
            const Key = extern struct { rect: [4]f32, radii: [4]f32, color: zui.Color };
            const key: Key = .{
                .rect = .{ b.rect.x, b.rect.y, b.rect.w, b.rect.h },
                .radii = b.radii, .color = b.fill.color,
            };
            return std.hash.Wyhash.hash(seed ^ 1, std.mem.asBytes(&key));
        },
        .glyphs => |g| {
            const Head = extern struct { page: u32, color: zui.Color };
            const head: Head = .{ .page = g.page, .color = g.color };
            var h = std.hash.Wyhash.init(seed ^ 2);
            h.update(std.mem.asBytes(&head));
            h.update(std.mem.sliceAsBytes(g.quads));
            return h.final();
        },
        .path => |p| if (p.id != 0) {
            var h = std.hash.Wyhash.init(seed ^ 4);
            feed(&h, .{ p.id, p.fill, p.stroke });
            return h.final();
        },
        else => {},
    };
    if (@TypeOf(value) == zui.Group) if (value.clip) |c| {
        if (std.meta.eql(value, .{ .clip = c }))
            return std.hash.Wyhash.hash(seed ^ 3, std.mem.asBytes(&c));
    } else if (std.meta.eql(value, .{ .transform = value.transform })) {
        return std.hash.Wyhash.hash(seed ^ 5, std.mem.asBytes(&value.transform));
    };
    var h = std.hash.Wyhash.init(seed);
    feed(&h, value);
    return h.final();
}

inline fn flat(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float => @sizeOf(T) * 8 == @bitSizeOf(T),
        .array => |info| flat(info.child),
        .@"struct" => |info| {
            var size: usize = 0;
            inline for (info.field_types) |field| {
                if (!flat(field)) return false; size += @sizeOf(field);
            }
            return size == @sizeOf(T);
        },
        else => false,
    };
}

pub fn feed(h: *std.hash.Wyhash, value: anytype) void {
    if (comptime flat(@TypeOf(value))) return h.update(std.mem.asBytes(&value));
    switch (@typeInfo(@TypeOf(value))) {
        .void => {},
        .@"struct" => |info| inline for (info.field_names) |name| feed(h, @field(value, name)),
        .@"union" => switch (value) {
            inline else => |v, tag| {
                h.update(@tagName(tag));
                feed(h, v);
            },
        },
        .optional => if (value) |v| { h.update("1"); feed(h, v); } else h.update("0"),
        .pointer => |ptr| if (ptr.size == .one) {
            feed(h, value.*);
        } else if (comptime flat(std.meta.Elem(@TypeOf(value)))) {
            h.update(std.mem.sliceAsBytes(value));
        } else for (value) |v| feed(h, v),
        .array => if (comptime flat(std.meta.Elem(@TypeOf(value)))) {
            h.update(std.mem.sliceAsBytes(&value));
        } else for (value) |v| feed(h, v),
        else => h.update(std.mem.asBytes(&value)),
    }
}

fn mul(a: [6]f32, b: [6]f32) [6]f32 {
    return .{
        a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1],
        a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3],
        a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5],
    };
}

fn placed(m: [6]f32, r: Rect, from: [2]f32, scale: f32) Place {
    return .{ .turn = .{ m[0], m[1], m[2], m[3] }, .at = grain(.{
        (m[0] * r.x + m[2] * r.y + m[4]) * scale - from[0],
        (m[1] * r.x + m[3] * r.y + m[5]) * scale - from[1],
        r.w * (@abs(m[0]) + @abs(m[1])) * scale,
        r.h * (@abs(m[2]) + @abs(m[3])) * scale,
    }) };
}

fn grain(v: @Vector(4, f32)) [4]i32 {
    const most: @Vector(4, f32) = @splat(1 << 30);
    const fine = @round(v * @as(@Vector(4, f32), @splat(256)));
    return @as(@Vector(4, i32), @intFromFloat(@max(-most, @min(fine, most))));
}

fn invert(m: [6]f32) [6]f32 {
    const det = m[0] * m[3] - m[1] * m[2];
    if (det == 0) return identity;
    const d = 1 / det;
    return .{
        m[3] * d, -m[1] * d, -m[2] * d, m[0] * d,
        (m[2] * m[5] - m[3] * m[4]) * d, (m[1] * m[4] - m[0] * m[5]) * d,
    };
}

fn boundsOf(m: [6]f32, r: Rect) Rect {
    var low: [2]f32 = undefined;
    var high: [2]f32 = undefined;
    for (&low, &high, 0..) |*l, *h, i| {
        const a = [2]f32{ m[i] * r.x, m[i] * (r.x + r.w) };
        const b = [2]f32{ m[i + 2] * r.y, m[i + 2] * (r.y + r.h) };
        l.* = @min(a[0], a[1]) + @min(b[0], b[1]) + m[i + 4];
        h.* = @max(a[0], a[1]) + @max(b[0], b[1]) + m[i + 4];
    }
    return .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
}

fn join(a: ?Rect, b: Rect) Rect {
    const r = a orelse return b;
    return r.join(b);
}

fn asRect(r: [4]f32) Rect {
    return .{ .x = r[0], .y = r[1], .w = r[2], .h = r[3] };
}

pub fn widen(r: Rect, by: f32) Rect {
    return .{ .x = r.x - by, .y = r.y - by, .w = r.w + 2 * by, .h = r.h + 2 * by };
}

pub fn alike(was: *const Build, is: *const Build, a: Entry, b: Entry) bool {
    if (a.hash != b.hash or !std.meta.eql(a.bounds, b.bounds)) return false;
    const n = was.node(a.group);
    const m = is.node(b.group);
    if (n.shade != m.shade or !std.meta.eql(n.hue, m.hue)) return false;
    if (!std.meta.eql(n.mask, m.mask)) return false;
    if (std.meta.eql(n.delta, m.delta)) return true;
    return std.meta.eql(boundsOf(n.delta, a.bounds), boundsOf(m.delta, b.bounds));
}

pub fn touches(r: Rect, areas: []const Rect) bool {
    for (areas) |area| if (r.meets(area)) return true;
    return false;
}

fn pack(c: zui.Color) u32 {
    var out: u32 = 0;
    for (c, 0..) |channel, at| {
        const value: u32 = @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255));
        out |= value << @intCast(at * 8);
    }
    return out;
}

fn byte(value: f32) u8 {
    return @intFromFloat(@min(255, @round(std.math.clamp(value, 0, 2) * 128)));
}

fn toHalf(v: [4]f32) [4]f16 {
    return .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]), @floatCast(v[3]) };
}

fn cornersRect(r: Rect, width: f32, height: f32) [4]u16 {
    const edges = [4]f32{ r.x / width, r.y / height, (r.x + r.w) / width, (r.y + r.h) / height };
    var out: [4]u16 = undefined;
    for (&out, edges) |*o, e| o.* = @intFromFloat(@round(std.math.clamp(e, 0, 1) * 65535));
    return out;
}

const testing = std.testing;
const ms = std.time.ns_per_ms;

pub const Bench = struct {
    textures: tex.Textures,
    scene: Scene,

    pub fn open(b: *Bench) !void {
        b.textures = try tex.Textures.init(testing.allocator);
        b.scene = Scene.init(testing.allocator, &b.textures, 0);
    }

    pub fn close(b: *Bench) void {
        b.scene.deinit();
        b.textures.deinit();
    }
};

pub fn square(x: f32, red: f32) zui.Item {
    const rect: Rect = .{ .x = x, .w = 10, .h = 10 };
    return .{ .box = .{ .rect = rect, .fill = .{ .color = .{ red, 0, 0, 1 } } } };
}

test "the instances and the records keep their sizes and field offsets" {
    const instance = .{
        .{ "rect", 0 },        .{ "radii", 16 }, .{ "fill", 24 },      .{ "edge_color", 28 },
        .{ "edge_width", 32 }, .{ "soft", 34 },  .{ "source", 36 },    .{ "layer", 44 },
        .{ "kind", 46 },       .{ "flags", 47 }, .{ "transform", 48 }, .{ "clip", 50 },
        .{ "opacity", 52 },    .{ "tone", 54 },  .{ "texture", 56 },
    };
    inline for (instance) |field| try testing.expectEqual(field[1], @offsetOf(Instance, field[0]));
    const sizes = .{ .{ Instance, 64 }, .{ TransformRecord, 32 }, .{ ClipRecord, 32 } } ++
        .{ .{ GradientRecord, 96 }, .{ MotionRecord, 64 } };
    inline for (sizes) |size| try testing.expectEqual(size[1], @sizeOf(size[0]));
    try testing.expectEqual(24, @offsetOf(TransformRecord, "parent"));
    try testing.expectEqual(26, @offsetOf(TransformRecord, "motion"));
    try testing.expectEqual(20, @offsetOf(ClipRecord, "transform"));
    try testing.expectEqual(22, @offsetOf(ClipRecord, "parent"));
    try testing.expectEqual(16, @offsetOf(GradientRecord, "params"));
    try testing.expectEqual(32, @offsetOf(GradientRecord, "colors"));
    try testing.expectEqual(64, @offsetOf(GradientRecord, "positions"));
    try testing.expectEqual(32, @offsetOf(MotionRecord, "start"));
    try testing.expectEqual(40, @offsetOf(MotionRecord, "property"));
    try testing.expectEqual(42, @offsetOf(MotionRecord, "next"));
    try testing.expectEqual(48, @offsetOf(MotionRecord, "params"));
}

test "a rebuild with one changed item damages only its rectangle" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for (0..2) |round| {
        s.begin();
        for (0..3) |at| {
            const red: f32 = if (round == 1 and at == 1) 1 else 0.5;
            s.item(1, square(@as(f32, @floatFromInt(at)) * 20, red));
        }
        s.end();
        if (round == 0) s.damage.clearRetainingCapacity();
    }
    try testing.expect(s.damage.items.len > 0);
    for (s.damage.items) |r| try testing.expectEqual(Rect{ .x = 20, .y = 0, .w = 10, .h = 10 }, r);
}

fn slide(s: *Scene) !void {
    s.begin();
    s.push(7, .{});
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    const move: zui.Motion = .{
        .property = .translation,
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, move, 0);
}

fn expectMoved(s: *Scene, now: u64, active: bool, lefts: []const f32) !void {
    try testing.expectEqual(active, s.advance(now));
    try testing.expectEqual(lefts.len, s.damage.items.len);
    for (lefts, s.damage.items) |left, r| try testing.expectApproxEqAbs(left, r.x, 0.01);
    s.damage.clearRetainingCapacity();
}

test "an animate which cannot keep its track returns the error and adds no track" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(7, .{});
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    s.gpa = failing.allocator();
    defer s.gpa = testing.allocator;
    const move: zui.Motion = .{
        .property = .translation,
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try testing.expectError(error.OutOfMemory, s.animate(7, move, 0));
    try testing.expectEqual(0, s.owned.items.len);
}

test "a group motion damages its last and its new box and nothing after its end" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    try slide(&b.scene);
    try expectMoved(&b.scene, 50 * ms, true, &.{ 0, 49 });
    try expectMoved(&b.scene, 100 * ms, false, &.{ 49, 99 });
    try expectMoved(&b.scene, 150 * ms, false, &.{});
}

test "a slide back to the rest value damages its final frame" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    try slide(s);
    try expectMoved(s, 100 * ms, false, &.{ 0, 99 });
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const home: zui.Motion = .{
        .property = .translation,
        .to = .{ 0, 0 },
        .duration_ms = 100,
        .curve = curve,
    };
    try s.animate(7, home, s.now_ns);
    try expectMoved(s, 150 * ms, true, &.{ 99, 49 });
    try expectMoved(s, 200 * ms, false, &.{ 49, 0 });
    try expectMoved(s, 250 * ms, false, &.{});
    try testing.expectEqual(0, s.owned.items.len);
}

test "a motion with a start value begins there and keeps the velocity" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    try slide(s);
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const back: zui.Motion = .{
        .property = .translation,
        .to = .{ 0, 0 },
        .duration_ms = 100,
        .curve = curve,
        .from = .{ 40, 0 },
    };
    try s.animate(7, back, 50 * ms);
    try expectMoved(s, 100 * ms, true, &.{ 0, 19 });
    try expectMoved(s, 150 * ms, false, &.{ 19, 0 });
}

fn painted(s: *Scene, red: f32, x: f32) void {
    var item = square(x, red);
    item.box.ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    s.begin();
    s.item(5, item);
    s.end();
}

test "an eased box goes from its last color and place to the new ones" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    painted(s, 0, 0);
    _ = s.advance(0);
    painted(s, 1, 20);
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(f32, 0), s.now.instances.items[0].rect[0]);
    s.damage.clearRetainingCapacity();
    try testing.expect(s.advance(50 * ms));
    const half = s.now.instances.items[0];
    try testing.expectApproxEqAbs(@as(f32, 10), half.rect[0], 0.01);
    try testing.expectEqual(@as(u32, 128), half.fill & 0xff);
    try testing.expect(s.damage.items.len > 0);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectEqual(@as(f32, 20), s.now.instances.items[0].rect[0]);
    try testing.expectEqual(0, s.going.items.len);
}

test "an ease cut off on the way starts again from the shown value" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    painted(s, 0, 0);
    _ = s.advance(0);
    painted(s, 0, 20);
    _ = s.advance(50 * ms);
    painted(s, 0, 0);
    try testing.expectApproxEqAbs(@as(f32, 10), s.going.items[0].from.rect[0], 0.01);
}

test "a shadow and a box under one tag each ease from their own last value" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    const rect: Rect = .{ .w = 10, .h = 10 };
    for ([_]f32{ 0, 1 }) |red| {
        const color: zui.Color = .{ red, 0, 0, 1 };
        const shade: zui.Shadow = .{ .color = color, .offset = .{ 0, 2 }, .blur = 4, .spread = 0 };
        s.begin();
        s.item(5, .{ .shadow = .{ .rect = rect, .shadow = shade, .ease = ease } });
        s.item(5, .{ .box = .{ .rect = rect, .fill = .{ .color = color }, .ease = ease } });
        s.end();
        _ = s.advance(0);
    }
    try testing.expectEqual(2, s.going.items.len);
    try testing.expect(s.going.items[0].from.kind != s.going.items[1].from.kind);
}

const fade_out: zui.Motion = .{
    .property = .opacity,
    .to = .{ 0, 0 },
    .duration_ms = 100,
    .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
};

fn fading(s: *Scene, present: bool) void {
    s.begin();
    if (present) {
        s.push(7, .{ .exit = fade_out });
        s.item(3, square(0, 1));
        s.pop();
    }
    s.item(4, square(40, 1));
    s.end();
}

test "a group with an exit motion stays drawn until its exit ends and then goes" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    try testing.expectEqual(1, s.now.nodes.items.len);
    try testing.expect(s.now.nodes.items[0].leaving);
    try testing.expectEqual(2, s.now.instances.items.len);
    try testing.expectEqual(1, s.owned.items.len);
    try testing.expect(s.advance(50 * ms));
    try testing.expectEqual(1, s.now.nodes.items.len);
    fading(s, false);
    try testing.expectEqual(1, s.now.nodes.items.len);
    s.damage.clearRetainingCapacity();
    _ = s.advance(100 * ms);
    try testing.expectEqual(0, s.now.nodes.items.len);
    try testing.expectEqual(1, s.now.instances.items.len);
    try testing.expect(s.damage.items.len > 0);
    try testing.expectEqual(0, s.owned.items.len);
}

test "an exit group goes as soon as no colour step of it is left" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    for ([_]u64{ 99 * ms, 99 * ms + ms * 9 / 10 }, [_]usize{ 1, 0 }) |at, nodes| {
        _ = s.advance(at);
        try testing.expectEqual(nodes, s.now.nodes.items.len);
    }
}

test "a group that comes back cancels its exit" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    fading(s, true);
    try testing.expectEqual(1, s.now.nodes.items.len);
    try testing.expect(!s.now.nodes.items[0].leaving);
}

test "a leaving group keeps the place of an outer clip without a transform" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_]bool{ true, false }) |present| {
        s.begin();
        s.push(0, .{ .clip = .{ .rect = .{ .x = 5, .y = 5, .w = 20, .h = 20 } } });
        if (present) {
            s.push(7, .{ .transform = .{ 1, 0, 0, 1, 30, 40 }, .exit = fade_out });
            s.item(3, square(0, 1));
            s.pop();
        }
        s.pop();
        s.end();
        try testing.expectEqual(none, s.now.clips.items[0].transform);
    }
    try testing.expect(!s.failed);
    try testing.expect(s.now.nodes.items[1].leaving);
    const held = s.now.clips.items[s.now.instances.items[0].clip];
    try testing.expectEqual(1, held.transform);
    try testing.expectEqual([4]f32{ -25, -35, 20, 20 }, held.rect);
}

test "a backdrop blur group emits a backdrop step before its own items and for empty groups" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.item(1, square(0, 1));
    const glass: zui.Clip = .{ .rect = .{ .x = 5, .y = 5, .w = 40, .h = 40 }, .radius = 8 };
    s.push(0, .{ .clip = glass, .backdrop_blur = 16 });
    s.item(2, square(10, 0.5));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 60, .y = 5, .w = 20, .h = 20 } }, .backdrop_blur = 8 });
    s.pop();
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 100, .h = 100 }, null, &out);
    try testing.expectEqual(4, out.items.len);
    try testing.expect(out.items[0] == .draw);
    try testing.expectEqual(@as(u16, 0), out.items[1].backdrop);
    try testing.expect(out.items[2] == .draw);
    try testing.expectEqual(@as(u16, 1), out.items[3].backdrop);
}

test "a tone motion tints the group and its children on the GPU chain and goes at rest" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(7, .{});
    s.push(0, .{ .tone = .{ 0.5, 1 } });
    s.item(3, square(0, 1));
    s.pop();
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    var lit: zui.Motion = .{
        .property = .tone,
        .to = .{ 1, 1.25 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, lit, 0);
    try testing.expect(s.advance(50 * ms));
    const nodes = s.now.nodes.items;
    try testing.expectApproxEqAbs(@as(f32, 1.125), nodes[0].hue[1], 0.001);
    try testing.expectEqual(nodes[0].hue, nodes[1].hue);
    try testing.expectEqual(2, s.damage.items.len);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(100 * ms));
    try testing.expectApproxEqAbs(@as(f32, 1.25), nodes[0].hue[1], 0.001);
    var transforms: std.ArrayList(TransformRecord) = .empty;
    defer transforms.deinit(testing.allocator);
    var motions: std.ArrayList(MotionRecord) = .empty;
    defer motions.deinit(testing.allocator);
    try s.records(0, &transforms, &motions);
    try testing.expectEqual(1, motions.items.len);
    try testing.expectEqual(@backingInt(zui.Property.tone), motions.items[0].property);
    try testing.expectEqual(0, transforms.items[0].motion);
    lit.to = .{ 1, 1 };
    try s.animate(7, lit, 100 * ms);
    try testing.expect(!s.advance(200 * ms));
    try testing.expectEqual(0, s.owned.items.len);
    try testing.expectEqual([2]f32{ 1, 1 }, nodes[1].hue);
}

test "steps skips off-area and clipped groups and splits draws around them" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{});
    s.item(1, square(200, 1));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 200, .w = 20, .h = 20 } } });
    s.item(2, square(0, 1));
    s.pop();
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(0, out.items.len);
    s.begin();
    s.item(1, square(0, 1));
    s.push(0, .{});
    s.item(2, square(200, 1));
    s.pop();
    s.item(3, square(10, 1));
    s.push(0, .{ .clip = .{ .rect = .{ .x = 200, .w = 20, .h = 20 } } });
    s.item(4, square(15, 1));
    s.pop();
    s.item(5, square(20, 1));
    s.end();
    out.clearRetainingCapacity();
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(3, out.items.len);
    const got = [3][2]u32{
        .{ out.items[0].draw.first, out.items[0].draw.count },
        .{ out.items[1].draw.first, out.items[1].draw.count },
        .{ out.items[2].draw.first, out.items[2].draw.count },
    };
    try testing.expectEqual([3][2]u32{ .{ 0, 1 }, .{ 2, 1 }, .{ 4, 1 } }, got);
}

test "equal clip groups in a row share one node until an item or another clip comes between" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    for ([_]f32{ 20, 20, 30, 30 }, 0..) |wide, at| {
        if (at == 3) s.item(1, square(0, 1));
        s.push(0, .{ .clip = .{ .rect = .{ .w = wide, .h = 20 } } });
        s.item(1, square(@floatFromInt(at * 5), 1));
        s.pop();
    }
    s.end();
    try testing.expectEqual(3, s.now.nodes.items.len);
    try testing.expectEqual(2, s.now.nodes.items[0].end);
    try testing.expectEqual(3, s.now.clips.items.len);
}

test "advance clips group motion damage to an outer stationary clip" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .clip = .{ .rect = .{ .w = 50, .h = 50 } } });
    s.push(7, .{});
    s.item(3, square(40, 1));
    s.pop();
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const go: zui.Motion = .{
        .property = .translation, .to = .{ 5, 0 }, .duration_ms = 100, .curve = curve,
    };
    try s.animate(7, go, 0);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectEqual(2, s.damage.items.len);
    try testing.expectEqual(Rect{ .x = 40, .y = 0, .w = 10, .h = 10 }, s.damage.items[0]);
    try testing.expectEqual(Rect{ .x = 44, .y = 0, .w = 6, .h = 11 }, s.damage.items[1]);
    s.damage.clearRetainingCapacity();
    const out: zui.Motion = .{
        .property = .translation, .from = .{ 60, 0 }, .to = .{ 100, 0 },
        .duration_ms = 100, .curve = curve,
    };
    try s.animate(7, out, 100 * ms);
    try testing.expect(s.advance(150 * ms));
    try testing.expectEqual(1, s.damage.items.len);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(200 * ms));
    try testing.expectEqual(0, s.damage.items.len);
}

test "multi-quad glyphs span one entry, decouple later eased items, and keep leaving" {
    try testing.expectEqual(32, @sizeOf(Entry));
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const quads = [_]zui.Quad{
        .{ .dest = .{ .x = 10, .y = 10, .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 20, .y = 12, .w = 8, .h = 10 }, .source = .{ .x = 8, .w = 8, .h = 10 } },
        .{ .dest = .{ .x = 30, .y = 8, .w = 8, .h = 12 }, .source = .{ .x = 16, .w = 8, .h = 12 } },
    };
    const white: zui.Color = .{ 1, 1, 1, 1 };
    const glyphs: zui.Item = .{ .glyphs = .{ .page = 0, .quads = &quads, .color = white } };
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    var box0 = square(100, 0);
    box0.box.ease = ease;
    s.begin();
    s.push(7, .{ .exit = fade_out });
    s.item(1, glyphs);
    s.pop();
    s.item(5, box0);
    s.end();
    _ = s.advance(0);
    try testing.expectEqual(4, s.now.instances.items.len);
    try testing.expectEqual(2, s.now.items.items.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 8, .w = 28, .h = 14 }, s.now.items.items[0].bounds);
    try testing.expectEqual([4]u16{ 512, 0, 1024, 640 }, s.now.instances.items[1].source);
    var box1 = square(120, 1);
    box1.box.ease = ease;
    s.begin();
    s.item(2, .{ .glyphs = .{ .page = 0, .quads = quads[0..2], .color = .{ 1, 1, 1, 1 } } });
    s.item(5, box1);
    s.end();
    try testing.expectEqual(6, s.now.instances.items.len);
    try testing.expectEqual(3, s.now.items.items.len);
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(f32, 100), s.now.instances.items[2].rect[0]);
    try testing.expectEqual(@as(u32, 3), s.now.items.items[2].first);
    try testing.expectEqual(@as(u16, 3), s.now.items.items[2].count);
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 150, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 0, .count = 6 } }, out.items[0]);
    try testing.expect(s.advance(50 * ms));
    try testing.expectApproxEqAbs(@as(f32, 110), s.now.instances.items[2].rect[0], 0.01);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectApproxEqAbs(@as(f32, 120), s.now.instances.items[2].rect[0], 0.01);
    try testing.expectEqual(0, s.now.nodes.items.len);
    try testing.expectEqual(3, s.now.instances.items.len);
    try testing.expectEqual(2, s.now.items.items.len);
    out.clearRetainingCapacity();
    try s.steps(.{ .w = 150, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 0, .count = 3 } }, out.items[0]);
}

test "steps skips off-area 64-entry chunks and splits draws even after upload clears instances" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const quads = [_]zui.Quad{
        .{ .dest = .{ .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 8, .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 16, .w = 4, .h = 8 }, .source = .{ .w = 4, .h = 8 } },
    };
    s.begin();
    s.push(0, .{});
    s.item(1, .{ .glyphs = .{ .page = 0, .quads = &quads, .color = .{ 1, 1, 1, 1 } } });
    for (1..64) |_| s.item(0, square(0, 1));
    for (0..64) |_| s.item(0, square(200, 1));
    for (0..64) |_| s.item(0, square(10, 1));
    s.pop();
    s.end();
    try testing.expectEqual(3, s.now.chunks.items.len);
    s.now.instances.clearRetainingCapacity();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(2, out.items.len);
    const got = [2][2]u32{
        .{ out.items[0].draw.first, out.items[0].draw.count },
        .{ out.items[1].draw.first, out.items[1].draw.count },
    };
    try testing.expectEqual([2][2]u32{ .{ 0, 66 }, .{ 130, 64 } }, got);
    out.clearRetainingCapacity();
    try s.steps(.{ .x = 200, .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 66, .count = 64 } }, out.items[0]);
}

test "sent tracks 256-instance pages and advance clears only eased slots without setting fresh" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.end();
    try testing.expectEqual(0, s.sent.items.len);
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    for ([_]f32{ 0, 20 }) |x| {
        s.begin();
        for (0..16384) |_| s.item(0, square(0, 0));
        var box = square(x, 1);
        box.box.ease = ease;
        s.item(5, box);
        s.end();
        try testing.expectEqualSlices(u64, &.{ 0, 0 }, s.sent.items);
        if (x == 0) _ = s.advance(0);
    }
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(u32, 16384), s.going.items[0].slot);
    s.fresh = false;
    @memset(s.sent.items, ~@as(u64, 0));
    try testing.expect(s.advance(50 * ms));
    try testing.expect(!s.fresh);
    try testing.expectEqualSlices(u64, &.{ ~@as(u64, 0), ~@as(u64, 1) }, s.sent.items);
}

test "dropLeft shrinks sent without zeroing retained pages or setting fresh" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    for (0..16384) |_| s.item(0, square(0, 0));
    s.push(7, .{ .exit = fade_out });
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    _ = s.advance(0);
    s.begin();
    for (0..16384) |_| s.item(0, square(0, 0));
    s.end();
    try testing.expectEqual(2, s.sent.items.len);
    s.fresh = false;
    s.sent.items[0] = 0x55;
    _ = s.advance(100 * ms);
    try testing.expect(!s.fresh);
    try testing.expectEqualSlices(u64, &.{0x55}, s.sent.items);
}
