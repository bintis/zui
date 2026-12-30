// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../root.zig");
const tex = @import("../textures.zig");
const Allocator = std.mem.Allocator;
const features = @import("../features.zig");

pub fn publicError(err: anyerror) zui.Error {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.Unavailable;
}

pub fn Shared(comptime Impl: type) type {
    const Device = Impl.Device;
    const Image = Impl.Image;
    return struct {
        const Atlas = @This();
        gpa: Allocator,
        device: *Device,
        textures: tex.Textures,
        arrays: [tex.arrays]Image = @splat(.{}),
        held: [tex.arrays]u8 = @splat(tex.empty),
        seats: u8 = 0,
        staging: []u8 = &.{},

        const Access = @import("../resources.zig").Api(Atlas);
        pub const setLimits = Access.setLimits;
        pub const limits = Access.limits;
        pub const keep = Access.keep;
        pub const setPictureListener = Access.setPictureListener;
        pub const pictureInfo = Access.pictureInfo;
        pub const progress = Access.progress;
        pub const picture = Access.picture;
        pub const pictureFullRes = Access.pictureFullRes;
        pub const updateStream = Access.updateStream;
        pub const pictureSize = Access.pictureSize;
        pub const pictureTrim = Access.pictureTrim;
        pub const glyphPage = Access.glyphPage;
        pub const glyphUpdate = Access.glyphUpdate;
        pub const glyphDrop = Access.glyphDrop;

        pub fn open(gpa: Allocator, display: *anyopaque) zui.Error!*Atlas {
            const device = try gpa.create(Device);
            errdefer gpa.destroy(device);
            device.* = Device.init(gpa, display) catch |err| return publicError(err);
            errdefer device.deinit();
            var textures = tex.Textures.init(gpa) catch |err| return publicError(err);
            errdefer textures.deinit();
            const a = try gpa.create(Atlas);
            a.* = .{ .gpa = gpa, .device = device, .textures = textures };
            return a;
        }

        pub fn openOwned(gpa: Allocator, display: *anyopaque) zui.Error!*Atlas {
            const a = try open(gpa, display);
            a.textures.lean = false;
            return a;
        }

        pub fn close(a: *Atlas) void {
            std.debug.assert(a.seats == 0);
            for (&a.arrays) |*image| image.free(a.device);
            a.gpa.free(a.staging);
            a.textures.deinit();
            a.device.deinit();
            a.gpa.destroy(a.device);
            a.gpa.destroy(a);
        }

        pub fn seat(a: *Atlas) zui.Error!u3 {
            const at = @ctz(~a.seats);
            if (at == tex.seat_count) return error.Unavailable;
            a.seats |= @as(u8, 1) << @intCast(at);
            return @intCast(at);
        }

        pub fn unseat(a: *Atlas, at: u3) void {
            a.textures.unseat(at);
            a.seats &= ~(@as(u8, 1) << at);
        }

        pub fn importExternal(a: *Atlas, key: []const u8, desc: zui.ExternalTexture) !void {
            return a.receive(key, desc, null);
        }

        pub fn importKeyed(
            a: *Atlas,
            key: []const u8,
            desc: zui.ExternalTexture,
            keys: zui.DxgiKeys,
        ) !void {
            return a.receive(key, desc, keys);
        }

        fn receive(
            a: *Atlas,
            key: []const u8,
            desc: zui.ExternalTexture,
            keys: ?zui.DxgiKeys,
        ) !void {
            if (!features.active.external_import) return error.Unsupported;
            if (desc.width == 0 or desc.height == 0) return error.InvalidDimensions;
            if (a.device.lost) return error.Unavailable;
            if (a.textures.available(key) == null) return error.Unavailable;
            var input = Image.external(a.device, desc, keys) catch |err| {
                if (err == error.DeviceLost) a.device.lost = true;
                return err;
            };
            errdefer input.free(a.device);
            const idx = try a.textures.attachExternal(key, desc.width, desc.height) orelse
                return error.Unavailable;
            a.arrays[idx].free(a.device);
            a.arrays[idx] = input;
            a.held[idx] = tex.external_class;
            a.collect();
        }

        pub fn dropPicture(a: *Atlas, key: []const u8) void {
            const idx = if (a.textures.pictures.get(key)) |p| p.texture else null;
            a.textures.drop(key);
            if (idx) |i| if (a.textures.slots[i].class == tex.empty) a.free(i);
        }

        fn free(a: *Atlas, i: usize) void {
            a.arrays[i].free(a.device);
            a.held[i] = tex.empty;
        }

        pub fn collect(a: *Atlas) void {
            for (a.textures.slots, a.held, 0..) |slots, held, i| {
                if (slots.class == tex.empty and held != tex.empty) a.free(i);
            }
        }

        pub fn trim(a: *Atlas) Allocator.Error!void {
            a.textures.sweep();
            a.collect();
            a.gpa.free(a.staging);
            a.staging = &.{};
        }

        fn sync(a: *Atlas, index: usize) !void {
            const slots = a.textures.slots[index];
            const class = slots.class;
            if (class == tex.external_class) return;
            const image = &a.arrays[index];
            if (class == tex.empty) return a.free(index);
            const info = a.textures.surfaces[index];
            if (class == a.held[index] and image.layers == slots.layers) {
                if (class != tex.surface_class) return;
                if (image.width == info.width and image.height == info.height) return;
            }
            a.free(index);
            const d = a.device;
            if (class == tex.surface_class) {
                image.* = try Image.array(d, .rgba8, info.width, info.height, slots.layers, 1);
            } else {
                const k = tex.chunk(class);
                image.* = try Image.array(d, k.format, k.side, k.side, slots.layers, k.levels);
            }
            a.held[index] = class;
        }

        pub fn upload(a: *Atlas, busy: bool) !void {
            const t = &a.textures;
            a.collect();
            if (t.uploads.items.len == 0) return;
            t.arrange(busy);
            for (t.uploads.items) |u| try a.sync(u.texture);
            for (0..2) |phase| {
                var kept: usize = 0;
                var failed: ?anyerror = null;
                for (t.uploads.items) |u| {
                    const wanted = (u.bytes.len == 0) == (phase == 0);
                    const capped = u.key != null and !u.immediate;
                    const late = u.waits or (capped and tex.deferred(t.uploaded, u.bytes.len));
                    if (wanted and !late and failed == null) {
                        if (a.arrays[u.texture].upload(a.device, u)) |_| {
                            t.sent(u);
                            continue;
                        } else |err| failed = err;
                    }
                    t.uploads.items[kept] = u;
                    kept += 1;
                }
                t.uploads.shrinkRetainingCapacity(kept);
                if (failed) |err| return err;
            }
        }

        pub fn use(a: *Atlas, key: []const u8) !?[2]u32 {
            if (a.device.lost) return error.Unavailable;
            const t = &a.textures;
            const p = t.pictures.get(key) orelse return null;
            if (!p.ready) {
                t.start();
                const at = t.due(key) orelse return null;
                try a.sync(p.texture);
                try a.arrays[p.texture].upload(a.device, t.uploads.items[at]);
                t.sent(t.uploads.orderedRemove(at));
            }
            return .{ p.width, p.height };
        }

        pub fn read(a: *Atlas, key: []const u8, size: [2]u32, levels: u8, file: anytype) !bool {
            if (!a.device.compressed or a.device.lost) return false;
            const t = &a.textures;
            t.start();
            var u = try t.reserve(key, size, levels) orelse return false;
            errdefer a.dropPicture(key);
            var length: usize = 0;
            for (0..u.levels) |level| length += tex.levelBytes(true, u.width, u.height, level);
            if (a.staging.len < length) a.staging = try a.gpa.realloc(a.staging, length);
            u.bytes = a.staging[0..length];
            if (!file.fill(u.bytes)) return error.Unavailable;
            try a.sync(u.texture);
            try a.arrays[u.texture].upload(a.device, u);
            t.published +%= 1;
            t.publish(key);
            return true;
        }

        pub fn spare(a: *Atlas, share: u32) void {
            const t = &a.textures;
            const class = t.needy(share) orelse return;
            const index = for (t.slots, 0..) |slots, at| {
                if (slots.class == tex.empty) break at;
            } else return;
            t.slots[index].layers = t.depth(class);
            t.slots[index].class = class;
            a.sync(index) catch t.clear(@intCast(index));
        }

        pub fn account(a: *const Atlas, m: *zui.Memory) void {
            m.staging += a.staging.len;
            for (&a.arrays, a.held) |*image, class| {
                if (class == tex.empty) continue;
                m.chunks += 1;
                const kind = switch (class) {
                    tex.glyphs, tex.color_glyphs => &m.glyphs,
                    tex.paths => &m.paths,
                    else => &m.pictures,
                };
                kind.* += image.bytes;
            }
        }
    };
}
