// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const testing = std.testing;
const Pool = if (@hasDecl(zui, "Replay"))
    @FieldType(zui.Replay, "textures")
else
    @typeInfo(@FieldType(zui.Scene, "textures")).pointer.child;

const Mode = enum { absent, bucket, full, stream, external };
const Item = struct {
    mode: Mode = .absent,
    width: u32 = 0,
    height: u32 = 0,
    token: u32 = 0,
    pending: bool = false,
};
const keys = [_][]const u8{
    "file",   "file-1",    "file-17", "v",   "x",   "part",
    "part-1", "part-1998", "01",      "001", "abc", "ABC",
};

fn paint(t: *Pool, key: []const u8, val: Item) !void {
    const n = val.width * val.height;
    var data: [36 * 29]u32 = undefined;
    @memset(data[0..n], val.token);
    const p = zui.Pixels{
        .format = .rgba8,
        .width = val.width,
        .height = val.height,
        .mips = false,
        .bytes = std.mem.sliceAsBytes(data[0..n]),
    };
    switch (val.mode) {
        .absent => t.drop(key),
        .bucket => try t.store(key, p, false),
        .full => try t.storeFullRes(key, p, .{}, 4096),
        .stream => {
            const flags = zui.SurfaceOptions{ .streaming = true, .double_buffered = true };
            try t.storeFullRes(key, p, flags, 4096);
        },
        .external => {
            if (try t.attachExternal(key, val.width, val.height) == null) return error.NoRoom;
        },
    }
    @memset(data[0..n], 0);
}

fn update(kind: Mode, w: u32, h: u32, at: usize) Item {
    return .{
        .mode = kind,
        .width = w,
        .height = h,
        .token = 0xff000000 + @as(u32, @intCast(at)),
        .pending = kind != .external and kind != .absent,
    };
}

fn drain(t: *Pool) void {
    t.arrange(false);
    while (t.uploads.items.len != 0) {
        t.sent(t.uploads.orderedRemove(0));
    }
    t.running = false;
}

fn review(t: *Pool, expected: []const Item) !void {
    var total: usize = 0;
    var pending: usize = 0;
    for (keys, expected) |key, want| {
        if (want.mode == .absent) {
            try testing.expect(t.pictures.get(key) == null);
            continue;
        }
        total += 1;
        const p = t.pictures.get(key) orelse return error.LostPicture;
        try testing.expectEqual(want.width, p.width);
        try testing.expectEqual(want.height, p.height);
        const live = t.slots[p.texture];
        try testing.expect(p.layer < live.layers and live.live > 0);
        if (want.mode == .external) try testing.expect(t.surfaces[p.texture].external);
        var matches: usize = 0;
        for (t.uploads.items) |u| {
            if (u.texture != p.texture or u.layer != p.layer) continue;
            matches += 1;
            try testing.expectEqualStrings(key, u.key.?);
            try testing.expectEqual(want.width * want.height * 4, u.bytes.len);
            for (std.mem.bytesAsSlice(u32, u.bytes)) |v| {
                if (v != want.token) return error.OldBytes;
            }
        }
        if (want.pending) pending += 1;
        try testing.expectEqual(@as(usize, @intFromBool(want.pending)), matches);
        if (!want.pending) try testing.expect(p.ready);
    }
    try testing.expectEqual(total, t.pictures.count());
    try testing.expectEqual(pending > 0, t.pending());
    for (t.uploads.items) |u| {
        const pair = t.pictures.getEntry(u.key.?) orelse return error.OrphanUpload;
        if (pair.key_ptr.*.ptr != u.key.?.ptr) return error.UnownedKey;
        try testing.expectEqual(pair.value_ptr.texture, u.texture);
    }
}

test "keys, layer swaps, drops and rebinding preserve the last published pixels" {
    var t = try Pool.init(testing.allocator);
    defer t.deinit();
    t.lean = false;
    var values: [keys.len]Item = @splat(.{});
    var stream = std.Random.DefaultPrng.init(0xa318_0000_04f6_6631);
    const r = stream.random();
    const kinds = std.enums.values(Mode);
    for (1..20_001) |i| {
        const j = if (i % 7 < 3) 0 else r.uintLessThan(usize, keys.len);
        const m = if (i % 7 < 3) Mode.stream else kinds[r.uintLessThan(usize, kinds.len)];
        const w: u32 = if (i % 83 < 63) 36 else 16;
        const h: u32 = if (i % 91 < 65) 17 else 29;
        const entry = update(m, w, h, i);
        try paint(&t, keys[j], entry);
        values[j] = entry;
        if (i % 13 == 0) {
            try review(&t, &values);
            t.start();
            drain(&t);
            for (&values) |*v| v.pending = false;
            try review(&t, &values);
            t.frame += 1;
        }
        if (i % 389 == 0) {
            for (keys) |key| t.drop(key);
            values = @splat(.{});
            try review(&t, &values);
        }
    }
    try review(&t, &values);
    for (keys) |key| t.drop(key);
    values = @splat(.{});
    try review(&t, &values);
}

test "two updates before rendering select the newest layer for immediate upload" {
    var t = try Pool.init(testing.allocator);
    defer t.deinit();
    const key = keys[0];
    try paint(&t, key, update(.stream, 18, 10, 1));
    try paint(&t, key, update(.stream, 18, 10, 2));
    const current = t.pictures.get(key).?;
    const pos = t.due(key) orelse return error.MissingUpload;
    const u = t.uploads.items[pos];
    try testing.expectEqual(current.layer, u.layer);
    try testing.expectEqual(0xff000002, std.mem.bytesAsSlice(u32, u.bytes)[0]);
}

test "a pending stream replacement does not reuse the old ready flag" {
    var t = try Pool.init(testing.allocator);
    defer t.deinit();
    const key = keys[0];
    try paint(&t, key, update(.stream, 23, 25, 4));
    drain(&t);
    try testing.expect(t.pictures.get(key).?.ready);
    try paint(&t, key, update(.stream, 23, 25, 5));
    try testing.expect(!t.pictures.get(key).?.ready);
}

test "a full resolution picture may become a double-buffered stream of the same dimensions" {
    var t = try Pool.init(testing.allocator);
    defer t.deinit();
    const key = keys[0];
    try paint(&t, key, update(.full, 29, 11, 7));
    drain(&t);
    try paint(&t, key, update(.stream, 29, 11, 8));
    const at = t.pictures.get(key).?.texture;
    try testing.expectEqual(2, t.surfaces[at].layers);
    try testing.expect(t.surfaces[at].streaming);
}
