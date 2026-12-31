// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const tex = @import("textures.zig");
const surface = @import("surface.zig");
const Allocator = std.mem.Allocator;

pub const Info = struct {
    size: [2]u32,
    ready: bool,
    version: u64,
    queued_bytes: u64,
};

pub const Event = tex.Event;
pub const Listener = tex.Listener;

pub const Progress = struct {
    count: usize = 0,
    bytes: u64 = 0,
    uploaded: u64 = 0,
    deferred: usize = 0,
};

pub fn Api(comptime Atlas: type) type {
    return struct {
        pub fn picture(a: *Atlas, key: []const u8, pixels: zui.Pixels) Allocator.Error!void {
            return a.textures.store(key, pixels, a.device.compressed);
        }

        pub fn pictureFullRes(
            a: *Atlas,
            key: []const u8,
            pixels: zui.Pixels,
            opts: surface.SurfaceOptions,
        ) Allocator.Error!void {
            return a.textures.storeFullRes(key, pixels, opts, a.device.max_image_dim);
        }

        pub fn updateStream(a: *Atlas, key: []const u8, pixels: zui.Pixels) Allocator.Error!void {
            return a.textures.storeFullRes(
                key,
                pixels,
                .{ .streaming = true, .double_buffered = true },
                a.device.max_image_dim,
            );
        }

        pub fn pictureSize(a: *const Atlas, key: []const u8) ?[2]u32 {
            const p = a.textures.pictures.get(key) orelse return null;
            return .{ p.width, p.height };
        }

        pub fn pictureTrim(a: *Atlas, limit_bytes: u64) void {
            a.textures.trim(limit_bytes);
        }

        pub fn glyphPage(a: *Atlas, colored: bool) ?u32 {
            const class = if (colored) tex.color_glyphs else tex.glyphs;
            const place = a.textures.page(class) orelse return null;
            const flag: u32 = if (colored) tex.colored_page else 0;
            return flag | (@as(u32, place.texture) << 16) | place.layer;
        }

        pub fn glyphUpdate(
            a: *Atlas,
            page: u32,
            x: u32,
            y: u32,
            width: u32,
            height: u32,
            pixels: []const u8,
            row: u32,
        ) void {
            const side = zui.glyph_side;
            if (width == 0 or height == 0 or width > side or height > side) return;
            if (x > side - width or y > side - height) return;
            const t = &a.textures;
            const place = t.glyph(page) orelse return;
            const class = t.slots[place.texture].class;
            const span = @as(usize, row) * (height - 1) + width * tex.texelBytes(class);
            if (pixels.len < span) return;
            const bytes = t.gpa.dupe(u8, pixels[0..span]) catch return;
            const item: tex.Upload = .{
                .texture = place.texture,
                .layer = place.layer,
                .x = x,
                .y = y,
                .width = width,
                .height = height,
                .row = row,
                .bytes = bytes,
            };
            t.uploads.append(t.gpa, item) catch t.gpa.free(bytes);
        }

        pub fn glyphDrop(a: *Atlas, page: u32) void {
            const place = a.textures.glyph(page) orelse return;
            a.textures.give(place.texture, place.layer);
        }

        pub fn setLimits(a: *Atlas, budgets: ?[2]u64) void {
            a.textures.limits = budgets;
        }

        pub fn limits(a: *const Atlas) ?[2]u64 {
            return a.textures.limits;
        }

        pub fn keep(a: *Atlas, key: []const u8, home: u32) void {
            a.textures.keep(key, home);
        }

        pub fn setPictureListener(a: *Atlas, observer: ?Listener) void {
            a.textures.listener = observer;
        }

        pub fn pictureInfo(a: *const Atlas, key: []const u8) ?Info {
            const entry = a.textures.pictures.getEntry(key) orelse return null;
            const p = entry.value_ptr;
            var bytes: u64 = 0;
            if (!p.ready) for (a.textures.uploads.items) |*u| {
                if (u.stream == .bound) continue;
                if (u.key != null and u.key.?.ptr == entry.key_ptr.ptr) bytes += u.bytes.len;
            };
            return .{
                .size = .{ p.width, p.height },
                .ready = p.ready,
                .version = p.version,
                .queued_bytes = bytes,
            };
        }

        pub fn progress(a: *const Atlas) Progress {
            const t = &a.textures;
            var result: Progress = .{ .uploaded = t.uploaded };
            for (t.uploads.items) |*u| {
                result.count += 1;
                result.bytes += u.bytes.len;
                const limited = u.key != null and !u.immediate;
                const over = limited and tex.deferred(t.uploaded, u.bytes.len);
                if (u.waits or over) result.deferred += 1;
            }
            return result;
        }
    };
}
