// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const motion = @import("motion.zig");
const Rect = zui.Rect;
const Tag = zui.Tag;

pub const none: u16 = 0xffff;
pub const varied: u16 = none - 1;
pub const identity = [6]f32{ 1, 0, 0, 1, 0, 0 };
pub const Kind = enum(u8) { box, shadow, mask, picture };
pub const flag_gradient: u8 = 1;
pub const flag_colored: u8 = 2;
pub const flag_faded: u8 = 4;

pub const Instance = extern struct {
    rect: [4]f32, radii: [4]f16 = @splat(0), fill: u32 = 0, edge_color: u32 = 0,
    edge_width: f16 = 0, soft: f16 = 0, source: [4]u16 = @splat(0), layer: u16 = 0,
    kind: Kind, flags: u8 = 0, transform: u16, clip: u16, opacity: f16, tone: [2]u8,
    texture: u8 = 0, mark: [7]u8 = @splat(0),
};
comptime {
    std.debug.assert(@sizeOf(Instance) == 64);
}

pub const Place = extern struct { turn: [4]f32, at: [4]i32 };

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
pub const Eased = struct {
    tag: Tag, slot: u32, item: u32, ease: zui.Ease, to: Instance = undefined,
};
pub const Chunk = struct { bounds: Rect, group: u16 };

pub const Going = struct {
    slot: u32, order: u32, from: Instance, to: Instance, track: motion.Track, area: Rect,
    runs: bool,
};

pub fn earlier(_: void, a: Eased, b: Eased) bool {
    return a.tag < b.tag;
}

pub const Outside = struct { matrix: [6]f32, anchor: u16 };
pub const Tail = struct { node: u16, instance: u32, item: u32, gradient: u32, clip: u32 };
pub const Start = struct { tag: Tag, motion: zui.Motion };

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

pub fn lower(comptime T: type, items: []const T, tag: Tag) usize {
    var low: usize = 0;
    var high = items.len;
    while (low < high) {
        const middle = (low + high) / 2;
        const key = if (T == Tag) items[middle] else items[middle].tag;
        if (key < tag) low = middle + 1 else high = middle;
    }
    return low;
}

pub const root: Node = .{
    .tag = 0, .parent = none, .frame = none, .local = identity, .world = identity,
    .hash = 0, .clip = none, .alpha = 1, .tone = .{ 1, 1 }, .fade = null,
    .depth = 0, .first = 0,
};

pub fn blend(g: Going, now_ns: u64) Instance {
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

pub fn motionRecord(o: anytype, epoch_ns: u64, next: u16) MotionRecord {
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

pub fn hashOf(seed: u64, value: anytype) u64 {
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

pub inline fn flat(comptime T: type) bool {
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

pub fn mul(a: [6]f32, b: [6]f32) [6]f32 {
    return .{
        a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1],
        a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3],
        a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5],
    };
}

pub fn placed(m: [6]f32, r: Rect, from: [2]f32, scale: f32) Place {
    return .{ .turn = .{ m[0], m[1], m[2], m[3] }, .at = grain(.{
        (m[0] * r.x + m[2] * r.y + m[4]) * scale - from[0],
        (m[1] * r.x + m[3] * r.y + m[5]) * scale - from[1],
        r.w * (@abs(m[0]) + @abs(m[1])) * scale,
        r.h * (@abs(m[2]) + @abs(m[3])) * scale,
    }) };
}

pub fn grain(v: @Vector(4, f32)) [4]i32 {
    const most: @Vector(4, f32) = @splat(1 << 30);
    const fine = @round(v * @as(@Vector(4, f32), @splat(256)));
    return @as(@Vector(4, i32), @intFromFloat(@max(-most, @min(fine, most))));
}

pub fn invert(m: [6]f32) [6]f32 {
    const det = m[0] * m[3] - m[1] * m[2];
    if (det == 0) return identity;
    const d = 1 / det;
    return .{
        m[3] * d, -m[1] * d, -m[2] * d, m[0] * d,
        (m[2] * m[5] - m[3] * m[4]) * d, (m[1] * m[4] - m[0] * m[5]) * d,
    };
}

pub fn boundsOf(m: [6]f32, r: Rect) Rect {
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

pub fn join(a: ?Rect, b: Rect) Rect {
    const r = a orelse return b;
    return r.join(b);
}

pub fn asRect(r: [4]f32) Rect {
    return .{ .x = r[0], .y = r[1], .w = r[2], .h = r[3] };
}

pub fn widen(r: Rect, by: f32) Rect {
    return .{ .x = r.x - by, .y = r.y - by, .w = r.w + 2 * by, .h = r.h + 2 * by };
}

pub fn touches(r: Rect, areas: []const Rect) bool {
    for (areas) |area| if (r.meets(area)) return true;
    return false;
}

pub fn pack(c: zui.Color) u32 {
    var out: u32 = 0;
    for (c, 0..) |channel, at| {
        const value: u32 = @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255));
        out |= value << @intCast(at * 8);
    }
    return out;
}

pub fn byte(value: f32) u8 {
    return @intFromFloat(@min(255, @round(std.math.clamp(value, 0, 2) * 128)));
}

pub fn toHalf(v: [4]f32) [4]f16 {
    return .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]), @floatCast(v[3]) };
}

pub fn cornersRect(r: Rect, width: f32, height: f32) [4]u16 {
    const edges = [4]f32{ r.x / width, r.y / height, (r.x + r.w) / width, (r.y + r.h) / height };
    var out: [4]u16 = undefined;
    for (&out, edges) |*o, e| o.* = @intFromFloat(@round(std.math.clamp(e, 0, 1) * 65535));
    return out;
}
