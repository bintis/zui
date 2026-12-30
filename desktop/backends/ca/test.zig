// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const t = std.testing;
const zui = @import("../../root.zig");
const pixels = @import("pixels.zig");
const Canvas = @import("root.zig").Canvas;
const real = pixels.real;
const red = zui.Color{ 1, 0, 0, 1 };
const blue = zui.Color{ 0, 0, 1, 1 };
const green = zui.Color{ 0, 1, 0, 1 };
const clear = zui.Color{ 0, 0, 0, 0 };
var token: u8 = 0;
const surface = zui.Surface{ .display = &token, .window = &token };

fn open(w: u32, h: u32) !*Canvas {
    return Canvas.open(t.allocator, surface, .{ .width = w, .height = h, .scale = 1 });
}

fn box(r: zui.Rect, fill: zui.Color) zui.Item {
    return .{ .box = .{ .rect = r, .fill = .{ .color = fill } } };
}

fn draw(c: *Canvas, index: u64) !void {
    const frame = c.frame(index * std.time.ns_per_ms, clear);
    try t.expect(frame.drawn);
    try t.expect(c.diagnostics().presented);
    try t.expectEqual(zui.State.ready, c.status().state);
    if (c.target.taps.enabled) try t.expect(try c.tapped() != null);
}

fn check(c: *Canvas, x: u32, y: u32, color: zui.Color) !void {
    const value = c.target.canvas.output.read(x, y);
    try t.expectEqual(pixels.bytes(color), pixels.bytes(value));
}

fn text(c: *Canvas, page: u32, x: f32, value: zui.Color) void {
    const s = c.scene(0);
    s.begin();
    s.push(19, .{ .transform = .{ 1, 0, 0, 1, x, 4 } });
    var glyphs: [40]zui.Quad = undefined;
    for (&glyphs, 0..) |*q, i| q.* = .{
        .dest = .{ .x = real(5 * i), .w = 4, .h = 6 },
        .source = .{ .w = 4, .h = 6 },
    };
    s.item(8, .{ .glyphs = .{ .page = page, .color = value, .quads = &glyphs } });
    s.end();
}

test "40 glyphs share one surface, integer translation changes no bytes or layer identity" {
    const c = try open(320, 40);
    defer c.close();
    try t.expectEqual(zui.Presentation.unavailable, c.capabilities().present);
    try t.expectEqual(zui.State.ready, c.prepare().state);
    try t.expectEqual(zui.Presentation.core_animation, c.capabilities().present);
    try t.expectEqual(zui.Backend.ca, c.capabilities().backend);
    const page = c.glyphPage(false) orelse return error.NoPage;
    defer c.glyphDrop(page);
    const white: [24]u8 = @splat(255);
    c.glyphUpdate(page, 0, 0, 4, 6, &white, 4);
    text(c, page, 4, red);
    try draw(c, 1);
    const tree = &c.target.driver.tiles.tree;
    const slot = tree.front.items[0].content.?;
    const top = c.largest();
    try t.expectEqual(19, top[0].tag);
    try t.expectEqual(slot.plane.width, top[0].image.width);
    try t.expectEqual(slot.plane.height, top[0].image.height);
    try t.expectEqual(slot.bytes, top[0].held());
    try t.expectEqual(0, top[1].held());
    try t.expectEqual(2, c.diagnostics().active_layers);
    try t.expectEqual(1, c.diagnostics().text_rasters);
    try t.expectEqual(0, c.memory().canvas);
    try t.expectEqual(0, c.memory().taps);
    try t.expectEqual(null, try c.tapped());
    for (2..18) |tick| {
        text(c, page, real(tick * 3), red);
        try draw(c, tick);
        try t.expectEqual(0, c.diagnostics().text_rasters);
        try t.expectEqual(0, c.diagnostics().rebuilt_layers);
        try t.expectEqual(0, c.diagnostics().raster_pixels);
        try t.expectEqual(0, c.diagnostics().new_surfaces);
        try t.expectEqual(slot, tree.front.items[0].content.?);
        try t.expectEqual(top[0].box[0] + real(tick * 3) - 4, c.largest()[0].box[0]);
        try check(c, @intCast(tick * 3 + 1), 6, red);
        try check(c, 4, 6, clear);
    }
    c.setOptimizations(.{ .retained_raster = false });
    c.damage(.{ .w = 320, .h = 40 });
    try draw(c, 17);
    try t.expectEqual(1, c.diagnostics().text_rasters);
    try t.expectEqual(0, c.diagnostics().cache_hits);
    try t.expect(slot != tree.front.items[0].content.?);
    try check(c, 52, 6, red);
    c.setOptimizations(.{});
    text(c, page, 52.25, red);
    try draw(c, 18);
    try t.expectEqual(1, c.diagnostics().text_rasters);
    text(c, page, 52.25, blue);
    try draw(c, 19);
    try t.expectEqual(1, c.diagnostics().text_rasters);
    try check(c, 53, 6, blue);
    const empty: [24]u8 = @splat(0);
    c.glyphUpdate(page, 0, 0, 4, 6, &empty, 4);
    c.damage(.{ .w = 320, .h = 40 });
    try draw(c, 20);
    try t.expectEqual(1, c.diagnostics().text_rasters);
    try check(c, 53, 6, clear);
    try c.trim();
    c.detach();
    try t.expectEqual(zui.Presentation.unavailable, c.capabilities().present);
    try t.expect(!c.capabilities().transparent);
    try t.expectEqual(0, c.memory().layers);
    try t.expectEqual(0, c.memory().canvas);
    try c.attach(surface);
    c.resize(.{ .width = 600, .height = 80, .scale = 2 });
    try draw(c, 21);
    try t.expect(c.diagnostics().text_rasters > 0);
}

test "opaque base, native clipping and reordered groups do not need a tiled canvas" {
    const c = try open(72, 72);
    defer c.close();
    try t.expectEqual(null, try c.tapped());
    const s = c.scene(1);
    for (0..2) |tick| {
        s.begin();
        for (0..2) |i| {
            const tag: u32 = @intCast(7 + (i ^ tick));
            const x: f32 = if (tag == 7) 7 else 3;
            s.push(tag, .{ .clip = .{ .rect = .{ .x = x, .w = 60, .h = 40 } } });
            s.item(tag + 1, box(.{ .w = 50, .h = 60 }, if (tag == 7) blue else red));
            s.pop();
        }
        s.end();
        try draw(c, tick + 1);
        try t.expectEqual(3, c.diagnostics().active_layers);
        try t.expectEqual(0, c.diagnostics().surface_bytes);
        if (tick > 0) try t.expectEqual(0, c.diagnostics().rebuilt_layers);
        try check(c, 5, 5, red);
        try check(c, 8, 8, if (tick == 0) red else blue);
        try check(c, 8, 42, clear);
    }
}

const viewport = zui.Rect{ .x = 3, .y = 4, .w = 80, .h = 296 };

fn scrollScene(c: *Canvas, offset: i32, selected: i32, odd: bool) void {
    const left: f32 = if (odd) 5 else 6;
    const width: f32 = if (odd) 73 else 74;
    const s = c.scene(0);
    s.begin();
    s.push(11, .{ .clip = .{ .rect = viewport } });
    s.item(1, box(viewport, blue));
    for (0..108) |row| {
        const top = real(row * 8) + viewport.y - real(offset);
        const r = zui.Rect{ .x = left, .y = top, .w = width, .h = 4 };
        s.item(@intCast(row + 2), box(r, if (row == selected) green else red));
    }
    s.end();
    const above = c.scene(1);
    above.begin();
    above.item(18, box(.{ .x = 31, .y = 2, .w = 8, .h = 14 }, green));
    above.end();
    const edits = [_]zui.Rect{.{
        .x = left,
        .y = real(selected * 8 - offset) + viewport.y,
        .w = width,
        .h = 4,
    }};
    c.scroll(.{
        .scene = 0,
        .tag = 11,
        .viewport = viewport,
        .offset_y = real(offset),
        .version = 9,
        .edits = if (selected >= 0) &edits else &.{},
    });
    c.damage(viewport);
}

test "tile and ring boundaries scroll in both directions under an unchanged overlay" {
    try checkScroll(true);
    try checkScroll(false);
}

fn checkScroll(odd: bool) !void {
    const c = try open(96, 312);
    defer c.close();
    try t.expectEqual(null, try c.tapped());
    const positions = [_]i32{ 0, 1, 3, 14, 55, 127, 141, 241, 261, 312, 299, 223, 17, 4, 1 };
    var prior: i32 = 0;
    for (positions, 0..) |offset, i| {
        scrollScene(c, offset, -1, odd);
        try draw(c, i + 1);
        const step = @abs(offset - prior);
        const amount: u64 = if (i == 0 or (odd and step & 1 != 0)) 296 else step;
        const layers = c.largest();
        try t.expectEqual(11, layers[0].tag);
        try t.expectEqual(11, layers[1].tag);
        try t.expectEqual(0, layers[2].held());
        try t.expectEqual(80 * amount, c.diagnostics().raster_pixels);
        try t.expectEqual(80 * (296 - amount), c.diagnostics().scroll_pixels);
        try check(c, 34, 7, green);
        try check(c, 4, 260, blue);
        try check(c, 1, 260, clear);
        try check(c, 15, 300, clear);
        for (0..296) |row| {
            const index = @as(i32, @intCast(row)) + offset;
            const value = if (@mod(index, 8) < 4) red else blue;
            try check(c, 15, @intCast(row + 4), value);
        }
        const y: u32 = @intCast(@mod(-offset, 8) + 12);
        const corner = zui.Color{ 0.75, 0, 0.25, 1 };
        try check(c, if (odd) 5 else 6, y, if (odd and offset & 1 != 0) corner else red);
        prior = offset;
    }
    scrollScene(c, 1, 10, odd);
    try draw(c, 30);
    const changed: u64 = if (odd) 73 * 4 else 74 * 4;
    try t.expectEqual(changed, c.diagnostics().raster_pixels);
    try check(c, 15, 83, green);
    try check(c, 15, 87, blue);
    try check(c, 15, 91, red);
}

test "an occupied surface can reject a frame while its old pixels and tap remain intact" {
    const c = try open(96, 48);
    defer c.close();
    try t.expectEqual(null, try c.tapped());
    const s = c.scene(0);
    var shape = box(.{ .x = 4, .y = 4, .w = 50, .h = 30 }, red);
    shape.box.radii = @splat(7);
    s.begin();
    s.item(1, shape);
    s.end();
    try t.expect(c.frame(1, clear).drawn);
    const tree = &c.target.driver.tiles.tree;
    const old = tree.front.items[0].content.?;
    const normal = tree.buffers.limit;
    tree.buffers.limit = tree.buffers.used;
    s.begin();
    shape.box.fill = .{ .color = green };
    s.item(1, shape);
    s.end();
    try t.expect(!c.frame(2, clear).drawn);
    try t.expectEqual(zui.State.busy, c.status().state);
    try t.expectEqual(1, c.status().submitted);
    try t.expectEqual(1, c.status().unread);
    try t.expectEqual(1, old.users);
    try t.expectEqual(0, tree.next.items.len);
    try check(c, 15, 20, red);
    const tap = (try c.tapped()).?;
    const pixel = (20 * 96 + 15) * 4;
    try t.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, tap.pixels[pixel..][0..4]);
    tree.buffers.limit = normal;
    try draw(c, 3);
    try t.expectEqual(2, c.status().submitted);
    try check(c, 15, 20, green);
}

fn paneScene(c: *Canvas, under: zui.Color, x: f32, source: zui.glass_mod.GlassSource) void {
    const s = c.scene(0);
    const pane = zui.Glass{
        .source = source,
        .blur = 5,
        .low = 0,
        .refraction = 0,
        .rim = 0,
        .curve = 1,
        .radii = @splat(7),
    };
    s.begin();
    s.item(1, box(.{ .x = 160, .w = 155, .h = 55 }, under));
    s.push(2, .{ .clip = .{ .rect = .{ .x = 226, .y = 5, .w = 66, .h = 40 } }, .glass = &pane });
    s.item(3, box(.{ .x = x, .y = 8, .w = 4, .h = 5 }, red));
    s.end();
}

test "glass samples crossing a tile boundary track lower content and ignore foreground changes" {
    if (!zui.features.active.glass) return error.SkipZigTest;
    const c = try open(384, 72);
    defer c.close();
    try t.expectEqual(null, try c.tapped());
    paneScene(c, blue, 240, .blur);
    try draw(c, 1);
    try t.expect(c.diagnostics().blur_passes > 0);
    try check(c, 241, 9, red);
    try check(c, 255, 19, blue);
    try check(c, 256, 19, blue);
    paneScene(c, blue, 236, .blur);
    try draw(c, 2);
    try t.expectEqual(0, c.diagnostics().blur_passes);
    try t.expect(c.diagnostics().cache_hits > 0);
    try check(c, 241, 9, blue);
    try check(c, 237, 9, red);
    paneScene(c, green, 236, .blur);
    try draw(c, 3);
    try t.expect(c.diagnostics().blur_passes > 0);
    try check(c, 255, 19, green);
    try check(c, 256, 19, green);
    c.setOptimizations(.{ .glass = false });
    c.damage(.{ .x = 230, .y = 8, .w = 4, .h = 5 });
    try draw(c, 4);
    try t.expect(c.diagnostics().blur_passes > 0);
    paneScene(c, blue, 244, .sharp);
    try draw(c, 5);
    try check(c, 255, 19, blue);
    paneScene(c, green, 247, .frost);
    try draw(c, 6);
    try t.expectEqual(2, c.diagnostics().blur_passes);
    try check(c, 257, 19, green);
}

test "a scaled blur inside a fading layer preserves transparent edges and clip lifetime" {
    const c = try open(112, 112);
    defer c.close();
    try t.expectEqual(null, try c.tapped());
    c.resize(.{ .width = 112, .height = 112, .scale = 2 });
    const s = c.scene(0);
    s.begin();
    s.push(10, .{
        .clip = .{ .rect = .{ .x = 4, .y = 4, .w = 48, .h = 48 } },
        .fade = .{ 8, 0, 8, 0 },
    });
    s.push(20, .{
        .clip = .{ .rect = .{ .x = 2, .y = 2, .w = 52, .h = 52 } },
        .blur = 4,
    });
    s.item(30, box(.{ .w = 56, .h = 56 }, red));
    s.end();
    try draw(c, 1);
    try t.expectEqual(2, c.diagnostics().blur_passes);
    try check(c, 56, 56, red);
    try check(c, 7, 56, clear);
    const v = c.target.canvas.output.read(56, 15);
    try t.expect(v[3] > 0.2 and v[3] < 0.8);
    try t.expectEqual(v[0], v[3]);
    s.begin();
    s.end();
    try draw(c, 2);
    try check(c, 56, 56, clear);
    try t.expectEqual(1, c.diagnostics().active_layers);
    try c.trim();
    try t.expectEqual(0, c.memory().layers);
}

test "an odd shift of fractional edges restarts the strip before even shifts resume" {
    const c = try open(192, 192);
    defer c.close();
    c.resize(.{ .width = 192, .height = 192, .scale = 1.25 });
    const rect = zui.Rect{ .w = 128, .h = 128 };
    const s = c.scene(0);
    for ([_]f32{ 0, 4, 12 }, 0..) |offset, tick| {
        s.begin();
        s.push(17, .{ .clip = .{ .rect = rect } });
        s.item(12, box(rect, blue));
        s.item(13, box(.{ .x = 19, .y = 37 - offset, .w = 11, .h = 10 }, red));
        s.end();
        c.scroll(.{ .scene = 0, .tag = 17, .viewport = rect, .offset_y = offset, .version = 3 });
        c.damage(rect);
        try draw(c, tick + 1);
        const kept: u64 = if (tick == 2) 160 * 150 else 0;
        try t.expectEqual(kept, c.diagnostics().scroll_pixels);
    }
}

fn interrupted(at: usize) !bool {
    const unlimited = std.math.maxInt(usize);
    var mem = t.FailingAllocator.init(t.allocator, .{});
    const size = zui.Size{ .width = 384, .height = 72, .scale = 1.25 };
    const c = try Canvas.open(mem.allocator(), surface, size);
    var closed = false;
    defer if (!closed) c.close();
    try t.expectEqual(null, try c.tapped());
    const initial = c.scene(0);
    initial.begin();
    initial.item(1, box(.{ .w = 300, .h = 48 }, red));
    initial.end();
    try t.expect(c.frame(1, clear).drawn);
    try check(c, 255, 19, red);
    const tree = &c.target.driver.tiles.tree;
    const old = tree.front.items[0].key;
    paneScene(c, blue, 236, .blur);
    if (zui.features.active.surfaces) {
        try c.updateStream("upload", .{
            .width = 7,
            .height = 3,
            .format = .rgba8,
            .bytes = &@as([84]u8, @splat(197)),
        });
    }
    mem.fail_index = mem.alloc_index + at;
    mem.resize_fail_index = mem.resize_index;
    const shown = c.frame(2, clear);
    const failed = mem.has_induced_failure;
    mem.fail_index = unlimited;
    mem.resize_fail_index = unlimited;
    if (!shown.drawn) {
        try t.expect(failed and shown.more);
        try t.expectEqual(1, c.status().submitted);
        try t.expectEqual(1, c.status().unread);
        try t.expectEqual(0, tree.next.items.len);
        try t.expectEqual(old, tree.front.items[0].key);
        try check(c, 255, 19, red);
        const retry = c.frame(3, clear);
        try t.expect(retry.drawn and retry.rects.len == 0);
    }
    try t.expectEqual(2, c.status().submitted);
    try t.expectEqual(2, c.status().unread);
    try check(c, 255, 19, blue);
    mem.fail_index = mem.alloc_index;
    try t.expectError(error.OutOfMemory, c.tapped());
    try t.expectEqual(2, c.status().unread);
    mem.fail_index = unlimited;
    const first = (try c.tapped()).?;
    const index = (19 * 384 + 255) * 4;
    try t.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, first.pixels[index..][0..4]);
    const next = (try c.tapped()).?;
    try t.expect(first.ns <= next.ns);
    try t.expectEqual(0, c.status().unread);
    c.close();
    closed = true;
    try t.expectEqual(mem.allocated_bytes, mem.freed_bytes);
    return failed;
}

test "allocation failures preserve the last submitted subtree, uploads and unread frames" {
    if (!zui.features.active.glass) return error.SkipZigTest;
    for (0..96) |at| {
        if (!try interrupted(at)) {
            try t.expect(at >= 8);
            return;
        }
    }
    return error.MissingSuccess;
}

test "the second blur pass preserves sheet content only for small isolated groups" {
    const c = try open(80, 64);
    defer c.close();
    try t.expectEqual(null, try c.tapped());
    const s = c.scene(0);
    const packs = @import("zui_core").layers.packs;
    const rect = zui.Rect{ .x = 8, .y = 8, .w = 64, .h = 48 };
    const clip = zui.Clip{ .rect = rect };
    for ([_]bool{ false, true }, 0..) |nested, i| {
        s.begin();
        s.push(1, .{ .clip = clip, .blur = 1.5 });
        if (nested) s.push(2, .{ .clip = clip, .fade = @splat(0) });
        s.item(3, box(rect, .{ 1, 0, 0, 0.5 }));
        s.end();
        try t.expectEqual(!nested, packs(s.now.nodes.items, 0, .{ 256, 256 }));
        try t.expect(!packs(s.now.nodes.items, 0, .{ 257, 256 }));
        try draw(c, i + 1);
        const value = pixels.bytes(c.target.canvas.output.read(34, 32));
        const want: u8 = if (nested) 128 else 192;
        try t.expectEqual(pixels.Pixel{ want, 0, 0, want }, value);
        try t.expectEqual(2, c.diagnostics().blur_passes);
    }
}

test "clipped text reuses interior integer translations and updates at the clip edge" {
    const c = try open(144, 48);
    defer c.close();
    const page = c.glyphPage(false) orelse return error.NoPage;
    defer c.glyphDrop(page);
    const white: [24]u8 = @splat(255);
    c.glyphUpdate(page, 0, 0, 4, 6, &white, 4);
    const q = zui.Quad{ .dest = .{ .w = 4, .h = 6 }, .source = .{ .w = 4, .h = 6 } };
    const clip = zui.Rect{ .x = 12, .y = 2, .w = 104, .h = 42 };
    try t.expectEqual(null, try c.tapped());
    const sequence = [_]u32{ 42, 43, 54, 77, 11, 9, 66, 55 };
    for (sequence, 0..) |x, i| {
        const s = c.scene(0);
        s.begin();
        s.push(23, .{ .clip = .{ .rect = clip, .radius = 7 } });
        s.push(24, .{ .transform = .{ 1, 0, 0, 1, real(x), 16 } });
        s.item(25, .{ .glyphs = .{ .page = page, .color = red, .quads = &.{q} } });
        s.end();
        try draw(c, i + 1);
        const reused = i > 0 and x > 24 and sequence[i - 1] > 24;
        try t.expectEqual(@intFromBool(!reused), c.diagnostics().text_rasters);
        try check(c, x, 18, if (x < 12) clear else red);
        try check(c, x + 3, 18, red);
    }
}

test "switching backdrop composition refreshes uncovered fractional edges" {
    if (!zui.features.active.glass) return error.SkipZigTest;
    const size = zui.Size{ .width = 208, .height = 144, .scale = 1.25 };
    const c = try Canvas.open(t.allocator, surface, size);
    defer c.close();
    const ref = try Canvas.open(t.allocator, surface, size);
    defer ref.close();
    try t.expectEqual(null, try c.tapped());
    try t.expectEqual(null, try ref.tapped());
    const edge = zui.Color{ 0.13, 0.5, 0.84, 1 };
    const bg = zui.Color{ 0.05, 0.09, 0.15, 1 };
    const glass = zui.Glass{ .source = .blur, .blur = 6, .radii = @splat(7) };
    const pane = zui.Rect{ .x = 18, .y = 58, .w = 108, .h = 36 };
    for ([_]bool{ true, false, true, false }, 1..) |active, tick| {
        for ([_]*Canvas{ c, ref }) |canvas| {
            const s = canvas.scene(0);
            s.begin();
            s.item(1, box(.{ .x = 16, .y = 16, .w = 128, .h = 18 }, edge));
            if (active) {
                s.push(2, .{ .glass = &glass, .clip = .{ .rect = pane, .radius = 7 } });
                s.item(3, box(.{ .x = 30, .y = 66, .w = 24, .h = 10 }, red));
                s.pop();
            }
            s.end();
            if (canvas == ref) canvas.target.whole = true;
            try t.expect(canvas.frame(tick, bg).drawn);
            try t.expect(try canvas.tapped() != null);
        }
        const expected = ref.target.canvas.output.data;
        try t.expectEqualSlices(u8, expected, c.target.canvas.output.data);
    }
}
