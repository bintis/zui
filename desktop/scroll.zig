// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("zui_core").scene;
const areas = @import("zui_core").damage;
const Region = zui.Region;
const edits_limit = 8;
const min_pixels = 64 * 64;
const max_pixels = 1024 * 1024;

pub const Request = struct {
    scene: u8,
    tag: zui.Tag,
    viewport: zui.Rect,
    offset_y: f32,
    version: u64,
    edits: []const zui.Rect = &.{},
};

const Key = struct {
    scene: u8,
    tag: zui.Tag,
    version: u64,
    viewport: Region,
    scale: f32,
    generation: u64,
    published: u64,
};

const Hint = struct {
    key: Key,
    build: u64,
    offset: i32,
    changed: [edits_limit]Region = undefined,
    count: usize = 0,
    phased: bool = false,
    band: bool = false,
};

pub const Piece = struct {
    screen: Region,
    x: i32,
    y: i32,
};

pub const Split = struct {
    pieces: [2]Piece = undefined,
    count: usize = 0,

    pub fn parts(s: *const Split) []const Piece {
        return s.pieces[0..s.count];
    }
};

pub const Plan = struct {
    top: i32,
    viewport: Region,
    updates: [edits_limit + 1]Region = undefined,
    count: usize = 0,

    pub fn parts(p: *const Plan) []const Region {
        return p.updates[0..p.count];
    }

    pub fn map(p: *const Plan, bounds: Region) Split {
        var result: Split = .{};
        const clip = p.viewport.overlap(bounds);
        if (clip.area() == 0) return result;
        const x = clip.x - p.viewport.x;
        const y = @mod(p.top + clip.y - p.viewport.y, p.viewport.h);
        const h = @min(p.viewport.h - y, clip.h);
        result.pieces[0] = .{
            .screen = .{ .x = clip.x, .y = clip.y, .w = clip.w, .h = h },
            .x = x,
            .y = y,
        };
        result.count = 1;
        if (clip.h > h) {
            result.pieces[1] = .{
                .screen = .{ .x = clip.x, .y = clip.y + h, .w = clip.w, .h = clip.h - h },
                .x = x,
                .y = 0,
            };
            result.count = 2;
        }
        return result;
    }

    fn add(p: *Plan, region: Region) void {
        var edit = p.viewport.overlap(region);
        if (edit.area() == 0) return;
        var i: usize = 0;
        while (i < p.count) {
            if (!p.updates[i].meets(edit)) {
                i += 1;
                continue;
            }
            edit = edit.join(p.updates[i]);
            p.count -= 1;
            p.updates[i] = p.updates[p.count];
            i = 0;
        }
        p.updates[p.count] = edit;
        p.count += 1;
    }

    pub fn reused(p: *const Plan) u64 {
        var used = p.viewport.area();
        for (p.parts()) |box| used -= box.area();
        return @intCast(used);
    }

    fn initial(view: Region) Plan {
        var value = Plan{ .viewport = view, .top = 0 };
        value.add(view);
        return value;
    }

    fn step(view: Region, old_top: i32, delta: i32, edits: []const Region) Plan {
        if (@abs(delta) >= view.h) return initial(view);
        var value = Plan{ .viewport = view, .top = @mod(old_top + delta, view.h) };
        if (delta != 0) {
            const begin = if (delta > 0) view.y + view.h - delta else view.y;
            value.add(.{ .x = view.x, .y = begin, .w = view.w, .h = @intCast(@abs(delta)) });
        }
        for (edits) |edit| value.add(edit);
        return value;
    }
};

pub const State = struct {
    next: ?Hint = null,
    last: ?Hint = null,
    plan: Plan = undefined,
    active: ?usize = null,

    pub fn invalidate(self: *State) void {
        self.active = null;
        self.last = null;
    }

    pub fn request(self: *State, c: anytype, r: Request, screen_space: bool) void {
        self.next = null;
        if (!c.target.session.options.scroll or r.scene >= c.scenes.len) return;
        if (r.tag == 0 or r.edits.len > edits_limit) return;
        const scale = c.size.scale;
        const offset = r.offset_y * scale;
        if (!pixel(offset)) return;
        for (r.viewport.ends()) |v| if (!pixel(v * scale)) return;
        const box = Region.edges(areas.deviceBox(r.viewport, scale));
        if (box.area() < min_pixels or box.area() > max_pixels) return;
        if (box.x < 0 or box.y < 0) return;
        if (box.x + box.w > c.size.width or box.y + box.h > c.size.height) return;
        const s = &c.scenes[r.scene];
        if (!simple(s, r.tag, r.viewport)) return;
        var hint = Hint{
            .key = .{
                .tag = r.tag,
                .scene = r.scene,
                .version = r.version,
                .viewport = box,
                .scale = scale,
                .generation = c.target.session.generation,
                .published = s.textures.published,
            },
            .build = s.textures.builds[s.index],
            .offset = @intFromFloat(offset),
            .phased = phased(s, scale),
            .band = !screen_space,
        };
        if ((box.x | box.w) & (box.y | box.h) & 1 != 0) return;
        if (hint.phased and !screen_space and ((box.x | box.y | box.h) & 1 != 0)) return;
        for (r.edits) |edit| {
            for (edit.ends()) |v| if (!std.math.isFinite(v)) return;
            hint.changed[hint.count] = Region.edges(areas.deviceBox(edit, scale));
            hint.count += 1;
        }
        self.next = hint;
    }

    pub fn sides(self: *const State, area: Region) [2]Region {
        const box = self.last.?.key.viewport;
        const band = self.plan.viewport;
        var left = box;
        var right = box;
        left.w = band.x - box.x;
        right.x = band.x + band.w;
        right.w = box.x + box.w - right.x;
        return .{ left.overlap(area), right.overlap(area) };
    }

    pub fn begin(self: *State, c: anytype) bool {
        const last = self.last;
        self.invalidate();
        var hint = self.next orelse return false;
        if (!c.target.session.options.scroll) return false;
        const s = &c.scenes[hint.key.scene];
        if (s.textures.builds[s.index] != hint.build) return false;
        if (c.size.scale != hint.key.scale) return false;
        if (s.owned.items.len > 0 or s.going.items.len > 0) return false;
        var view = hint.key.viewport;
        if (view.x + view.w > c.size.width or view.y + view.h > c.size.height) return false;
        if (hint.band) {
            const items = s.now.instances.items[1..];
            view = interior(items, view, hint.key.scale) orelse return false;
        }
        hint.key.generation = c.target.session.generation;
        hint.key.published = s.textures.published;
        const p = if (last) |old| block: {
            if (!std.meta.eql(old.key, hint.key)) break :block Plan.initial(view);
            if (!std.meta.eql(self.plan.viewport, view)) break :block Plan.initial(view);
            if (old.build == hint.build and old.offset == hint.offset) {
                break :block Plan.step(view, self.plan.top, 0, hint.changed[0..hint.count]);
            }
            if (old.build +% 1 != hint.build) break :block Plan.initial(view);
            const delta = hint.offset - old.offset;
            if (delta & 1 != 0 and (hint.phased or old.phased)) break :block Plan.initial(view);
            const changed = hint.changed[0..hint.count];
            const step = Plan.step(view, self.plan.top, delta, changed);
            if (step.reused() == 0 or !equivalent(s, &step, delta)) break :block Plan.initial(view);
            break :block step;
        } else Plan.initial(view);
        self.plan = p;
        self.active = hint.key.scene;
        self.last = hint;
        self.next.?.count = 0;
        return true;
    }
};

fn interior(items: []const model.Instance, outer: Region, scale: f32) ?Region {
    const rim = 2;
    const start = outer.x + rim;
    const end = outer.x + outer.w - rim;
    if (start >= end) return null;
    var low = end;
    var high = start;
    var first = end;
    var last = start;
    for (items) |o| {
        for (o.rect) |v| if (!pixel(v * scale)) return null;
        if (o.edge_width > 0 or o.flags & model.flag_faded != 0) return null;
        for (o.radii) |r| if (r > 0) return null;
        const x: i32 = @intFromFloat(o.rect[0] * scale);
        const w: i32 = @intFromFloat(o.rect[2] * scale);
        if (x + w <= start or x >= end) continue;
        if (o.kind != .mask and (x | w) & 1 != 0) {
            low = @min(low, (x - rim) & ~@as(i32, 1));
            high = @max(high, (x + w + rim + 1) & ~@as(i32, 1));
        } else {
            first = @min(first, @max(x, start));
            last = @max(last, @min(x + w, end));
        }
    }
    var result = outer;
    if (first >= last) return null;
    if (low - first >= last - high) {
        if (low <= first) return null;
        result.x = start;
        result.w = low - start;
    } else {
        if (last <= high) return null;
        result.x = high;
        result.w = end - high;
    }
    if (result.area() < min_pixels) return null;
    return result;
}

fn pixel(value: f32) bool {
    return @abs(value) < areas.pixel_limit and @floor(value) == value;
}

fn phased(s: *const model.Scene, scale: f32) bool {
    for (s.now.instances.items[1..]) |o| {
        if (o.kind == .mask) continue;
        if (o.edge_width > 0 or o.flags & model.flag_faded != 0) return true;
        for (o.radii) |r| if (r > 0) return true;
        for (o.rect) |v| if (!pixel(v * scale)) return true;
        const x: i32 = @intFromFloat(o.rect[0] * scale);
        const w: i32 = @intFromFloat(o.rect[2] * scale);
        if ((x | w) & 1 != 0) return true;
    }
    return false;
}

pub fn isolated(s: *const model.Scene) bool {
    const nodes = s.now.nodes.items;
    if (nodes.len != 1 or nodes[0].tag == 0) return false;
    const area = nodes[0].area orelse return false;
    return simple(s, nodes[0].tag, area);
}

fn simple(s: *const model.Scene, tag: zui.Tag, view: zui.Rect) bool {
    const frame = s.view();
    if (frame.nodes.len != 1 or frame.key(0) != tag) return false;
    const n = &frame.nodes[0];
    if (n.layered() or n.hasBackdrop() or n.clip == model.none) return false;
    if (n.first != 0 or n.end != frame.instances.len or n.end == 0) return false;
    if (!std.meta.eql(n.world, model.identity)) return false;
    if (!std.meta.eql(n.delta, model.identity)) return false;
    if (n.alpha != 1 or n.shade != 1 or frame.clips[n.clip].radius != 0) return false;
    if (!std.meta.eql(n.area orelse return false, view)) return false;
    const base = frame.instances[0];
    if (base.kind != .box or base.fill >> 24 != 255 or base.opacity != 1) return false;
    const rect = [4]f32{ view.x, view.y, view.w, view.h };
    if (!std.meta.eql(rect, base.rect) or base.flags != 0 or base.edge_width != 0) return false;
    for (base.radii) |radius| if (radius != 0) return false;
    for (frame.instances[1..]) |o| {
        if (o.kind == .shadow or o.flags & model.flag_gradient != 0) return false;
        if (o.rect[2] <= 0 or o.rect[3] <= 0) return false;
        if (o.kind == .picture and s.textures.slots[o.texture].class ==
            @import("zui_core").textures.external_class) return false;
    }
    return true;
}

const Stream = struct {
    instances: []const model.Instance,
    shift: i32,

    fn next(self: *Stream, p: *const Plan, scale: f32) ?model.Instance {
        while (self.instances.len > 0) {
            var item = self.instances[0];
            self.instances = self.instances[1..];
            const rect: zui.Rect = .{
                .x = item.rect[0],
                .y = item.rect[1],
                .w = item.rect[2],
                .h = item.rect[3],
            };
            var box = Region.edges(areas.deviceBox(rect, scale));
            box.y -= self.shift;
            box = box.overlap(p.viewport);
            if (box.area() == 0) continue;
            for (p.parts()) |part| {
                if (part.overlap(box).area() == box.area()) break;
            } else {
                item.rect[1] = item.rect[1] * scale - @as(f32, @floatFromInt(self.shift));
                return item;
            }
        }
        return null;
    }
};

fn equivalent(s: *const model.Scene, p: *const Plan, delta: i32) bool {
    const old = s.before.instances.items;
    const now = s.now.instances.items;
    if (old.len == 0 or !std.meta.eql(old[0], now[0])) return false;
    var a = Stream{ .instances = old[1..], .shift = delta };
    var b = Stream{ .instances = now[1..], .shift = 0 };
    while (a.next(p, s.scale)) |v| {
        const w = b.next(p, s.scale) orelse return false;
        if (!std.meta.eql(v, w)) return false;
    }
    return b.next(p, s.scale) == null;
}

test "ring updates match every row through wraps, direction changes, edits and jumps" {
    const view = Region{ .x = 11, .y = 16, .w = 5, .h = 37 };
    var cache: [37][5]i64 = undefined;
    var p = Plan.initial(view);
    var offset: i32 = 0;
    var random = std.Random.DefaultPrng.init(0xc91af);
    const r = random.random();
    var reused: u64 = 0;
    for (0..4096) |i| {
        const delta = if (i % 131 == 0) 80 else r.intRangeAtMost(i32, -12, 12);
        if (i > 0) {
            offset += delta;
            const edit = Region{ .x = 12, .y = view.y + 9 - offset, .w = 2, .h = 1 };
            p = Plan.step(view, p.top, delta, &.{edit});
        }
        reused += p.reused();
        for (p.parts()) |update| {
            const split = p.map(update);
            for (split.parts()) |part| {
                const box = part.screen;
                var y: i32 = 0;
                while (y < box.h) : (y += 1) {
                    const row = box.y + y - view.y + offset;
                    var x = part.x;
                    while (x < part.x + box.w) : (x += 1) {
                        const edit = row == 9 and x >= 1 and x < 3;
                        const value: i64 = if (edit) @intCast(i) else row * 5 + x;
                        cache[@intCast(part.y + y)][@intCast(x)] = value;
                    }
                }
            }
        }
        const split = p.map(view);
        var lines: usize = 0;
        for (split.parts()) |piece| {
            for (0..@intCast(piece.screen.h)) |y| {
                const row = offset + @as(i64, @intCast(lines));
                const line = cache[y + @as(usize, @intCast(piece.y))];
                for (line, 0..) |actual, x| {
                    const edit = row == 9 and x >= 1 and x < 3;
                    const original = row * 5 + @as(i64, @intCast(x));
                    const want: i64 = if (edit) @intCast(i) else original;
                    try std.testing.expectEqual(want, actual);
                }
                lines += 1;
            }
        }
        try std.testing.expectEqual(37, lines);
    }
    try std.testing.expect(reused > 4096 * 37 * 5 * 3 / 4);
}

test "cache checks recorded content even when edits or resource invalidations are omitted" {
    var b: model.Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const Dummy = struct {
        session: @import("frame.zig").Session = .{},
        size: zui.Size = .{ .width = 640, .height = 480, .scale = 1 },
        scenes: []model.Scene,
        target: *@This() = undefined,
    };
    var c = Dummy{ .scenes = s[0..1] };
    c.target = &c;
    var bands = State{};
    const view = zui.Rect{ .x = 32, .y = 40, .w = 128, .h = 128 };
    var q = Request{ .scene = 0, .tag = 14, .viewport = view, .offset_y = 0, .version = 1 };
    for (0..6) |tick| {
        const y: f32 = @floatFromInt(tick * 8);
        const r = zui.Rect{ .x = 72, .y = 112 - y, .w = 14, .h = 10 };
        const ink = zui.Color{ 0, 0, 0, 1 };
        const changed = tick == 2;
        const color = if (changed) zui.Color{ 1, 0, 0, 1 } else ink;
        s.begin();
        s.push(14, .{ .clip = .{ .rect = view } });
        s.item(1, .{ .box = .{ .rect = view, .fill = .{ .color = ink } } });
        s.item(2, .{ .box = .{ .rect = r, .fill = .{ .color = color } } });
        s.pop();
        s.end();
        q.offset_y = y;
        q.edits = if (tick == 3) &.{r} else &.{};
        bands.request(&c, q, false);
        if (tick == 4) b.textures.published += 1;
        try std.testing.expect(bands.begin(&c));
        const sides = bands.sides(Region{ .x = 31, .y = 64, .w = 131, .h = 16 });
        try std.testing.expectEqual(Region{ .x = 32, .y = 64, .w = 2, .h = 16 }, sides[0]);
        try std.testing.expectEqual(Region{ .x = 158, .y = 64, .w = 2, .h = 16 }, sides[1]);
        const reused = bands.plan.reused();
        if (tick == 1 or tick == 3 or tick == 5) {
            try std.testing.expect(reused > 14000);
        } else try std.testing.expectEqual(0, reused);
    }
    q.offset_y = 42.25;
    bands.request(&c, q, false);
    try std.testing.expect(!bands.begin(&c));
}

test "GPU bands exclude both clip edges and unstable box corners" {
    const t = std.testing;
    const outer = Region{ .x = 64, .y = 40, .w = 320, .h = 192 };
    const stripe = model.Instance{
        .kind = .box,
        .rect = .{ 68, 41, 8, 30 },
        .fill = 0xff818282,
        .tone = @splat(128),
        .opacity = 1,
        .transform = 0,
        .clip = 0,
    };
    var edge = stripe;
    edge.rect = .{ 194, 83, 17, 8 };
    const left = interior(&.{ stripe, edge }, outer, 1).?;
    try t.expectEqual(Region{ .x = 66, .y = 40, .w = 126, .h = 192 }, left);
    var opposite = stripe;
    opposite.rect[0] = 300;
    const right = interior(&.{ edge, opposite }, outer, 1).?;
    try t.expectEqual(Region{ .x = 214, .y = 40, .w = 168, .h = 192 }, right);
    try t.expect(interior(&.{ edge, stripe }, outer, 1.5) == null);
    try t.expect(interior(&.{edge}, outer, 1) == null);
    edge.rect = .{ 64, 83, 319, 8 };
    try t.expect(interior(&.{ edge, stripe }, outer, 1) == null);
    var aligned = stripe;
    aligned.rect = .{ 80, 48, 8, 32 };
    const middle = interior(&.{aligned}, outer, 1.25).?;
    try t.expectEqual(@as(i32, 316), middle.w);
}
