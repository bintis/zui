// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const api = @import("abi.zig");
const Ref = api.Ref;
const call = api.method;
const check = api.check;
const drop = api.drop;
const Device = @import("device.zig");
const tex = @import("../../textures.zig");
const edge = 16;

pub const Image = struct {
    handle: Ref = null,
    srv: Ref = null,
    rtv: Ref = null,
    width: u32 = 0,
    height: u32 = 0,
    levels: u32 = 0,
    layers: u32 = 0,
    format: u32 = api.bgra,
    bytes: u64 = 0,

    pub fn free(self: *Image, _: *Device) void {
        drop(self.rtv);
        drop(self.srv);
        drop(self.handle);
        self.* = .{};
    }

    pub fn target(d: *Device, width: u32, height: u32, levels: u32) api.Error!Image {
        return create(d, .{
            .width = width,
            .height = height,
            .levels = levels,
            .bind = api.target | api.sampled,
            .misc = @intFromBool(levels > 1),
        }, false);
    }

    pub fn resize(self: *Image, d: *Device, w: u32, h: u32, levels: u32) api.Error!bool {
        if (self.width == w and self.height == h and self.levels == levels) return false;
        const fresh = try target(d, w, h, levels);
        self.free(d);
        self.* = fresh;
        return true;
    }

    pub fn array(
        d: *Device,
        storage: tex.Storage,
        width: u32,
        height: u32,
        layers: u16,
        levels: u32,
    ) api.Error!Image {
        const format: u32 = switch (storage) {
            .rgba8 => api.rgba,
            .r8 => api.r8,
            .bc7 => api.bc7,
        };
        const color = storage != .bc7;
        return create(d, .{
            .width = width,
            .height = height,
            .levels = levels,
            .layers = layers,
            .format = format,
            .bind = if (color) api.sampled | api.target else api.sampled,
            .misc = @intFromBool(color and levels > 1),
        }, true);
    }

    fn create(d: *Device, desc: api.Texture, layered: bool) api.Error!Image {
        if (desc.width == 0 or desc.height == 0) return error.Unavailable;
        if (@max(desc.width, desc.height) > d.max_image_dim) return error.Unavailable;
        var fresh = Image{
            .width = desc.width,
            .height = desc.height,
            .layers = desc.layers,
            .levels = desc.levels,
            .format = desc.format,
        };
        errdefer fresh.free(d);
        fresh.handle = try d.create(5, desc);
        fresh.srv = try d.view(7, fresh.handle, if (layered) &.{
            .format = desc.format,
            .dimension = 5,
            .count = desc.levels,
            .layers = desc.layers,
        } else null);
        if (!layered) fresh.rtv = try d.view(9, fresh.handle, null);
        for (0..desc.levels) |level| {
            const n = tex.levelBytes(desc.format == api.bc7, desc.width, desc.height, level);
            fresh.bytes += @as(u64, if (desc.format == api.r8) n / 4 else n) * desc.layers;
        }
        return fresh;
    }

    pub fn upload(im: *Image, d: *Device, u: tex.Upload) api.Error!void {
        const block = im.format == api.bc7;
        const fill = u.key != null and (u.width < im.width or u.height < im.height);
        const base = u.layer * im.levels;
        if (u.layer >= im.layers or u.levels > im.levels) return error.Unavailable;
        if (u.bytes.len == 0 or (fill and !block)) {
            for (0..u.levels) |level| {
                const dest = try d.view(9, im.handle, &.{
                    .format = im.format,
                    .dimension = 5,
                    .start = @intCast(level),
                    .count = u.layer,
                    .offset = 1,
                });
                defer drop(dest);
                d.clear(dest, @splat(0), &.{});
            }
            if (u.bytes.len == 0) return;
        }
        var at: usize = 0;
        for (0..u.levels) |level| {
            const shift: u5 = @intCast(level);
            const w = @max(1, u.width >> shift);
            const h = @max(1, u.height >> shift);
            const region = api.Box.of(u.x, u.y, w, h);
            const pitch = if (block) tex.blocks(w) * 16 else if (level > 0) w * 4 else u.row;
            const which = base + @as(u32, @intCast(level));
            d.write(im.handle, which, &region, u.bytes.ptr + at, pitch);
            if (fill and !block and level + 1 == u.levels and u.levels < im.levels) {
                im.extend(d, which, .{ w, h }, u.bytes[at..], pitch);
            }
            at += tex.levelBytes(block, u.width, u.height, level);
        }
        if (block or u.levels == im.levels) return;
        const srv = try d.view(7, im.handle, &.{
            .format = im.format,
            .dimension = 5,
            .start = u.levels - 1,
            .count = im.levels - u.levels + 1,
            .offset = u.layer,
            .layers = 1,
        });
        defer drop(srv);
        d.generate(srv);
    }

    fn extend(
        im: *Image,
        d: *Device,
        which: u32,
        size: [2]u32,
        bytes: []const u8,
        pitch: u32,
    ) void {
        const shift: u5 = @intCast(which % im.levels);
        const wide = @min(im.width >> shift, std.mem.alignForward(u32, size[0], edge));
        const high = @min(im.height >> shift, std.mem.alignForward(u32, size[1], edge));
        const side = bytes[(size[0] - 1) * 4 ..];
        const last = bytes[(size[1] - 1) * pitch ..];
        for (size[0]..wide) |x| {
            d.write(im.handle, which, &.of(@intCast(x), 0, 1, size[1]), side.ptr, pitch);
        }
        for (size[1]..high) |y| {
            d.write(im.handle, which, &.of(0, @intCast(y), size[0], 1), last.ptr, pitch);
        }
        if (wide == size[0] or high == size[1]) return;
        const corner: [edge * edge][4]u8 = @splat(last[(size[0] - 1) * 4 ..][0..4].*);
        const rest = api.Box.of(size[0], size[1], wide - size[0], high - size[1]);
        d.write(im.handle, which, &rest, @ptrCast(&corner), edge * 4);
    }

    pub fn external(
        d: *Device,
        desc: zui.ExternalTexture,
        handoff: ?zui.DxgiKeys,
    ) !Image {
        if (@max(desc.width, desc.height) > d.max_image_dim) return error.Unavailable;
        const shared = switch (desc.handle) {
            .dxgi_shared => |v| v,
            else => return error.Unsupported,
        };
        if (shared.handle == 0) return error.Unsupported;
        if (shared.handle == std.math.maxInt(usize)) return error.Unavailable;
        const device1 = if (shared.nt_handle) api.query(d.gpu, &api.Guid.device1) else null;
        defer drop(device1);
        if (shared.nt_handle and device1 == null) return error.Unavailable;
        const Open = fn (Ref, Ref, *const api.Guid, *Ref) callconv(.winapi) i32;
        const open = if (shared.nt_handle) call(device1, 48, Open) else call(d.gpu, 28, Open);
        var source: Ref = null;
        const handle: Ref = @ptrFromInt(shared.handle);
        try check(open(device1 orelse d.gpu, handle, &api.Guid.texture, &source));
        defer drop(source);
        var actual: api.Texture = undefined;
        const Describe = fn (Ref, *api.Texture) callconv(.winapi) void;
        call(source, 10, Describe)(source, &actual);
        const format: u32 = if (desc.format == .bgra8) api.bgra else api.rgba;
        if (actual.width != desc.width or actual.height != desc.height) return error.Unavailable;
        if (actual.format != format or actual.layers != 1 or actual.samples != 1)
            return error.Unavailable;
        const keyed = actual.misc & 0x100 != 0;
        if (!keyed and (!shared.dedicated or handoff != null)) return error.Unavailable;
        var result = try create(d, .{
            .width = desc.width,
            .height = desc.height,
            .format = format,
        }, true);
        errdefer result.free(d);
        const mutex = if (keyed) api.query(source, &api.Guid.mutex) else null;
        defer drop(mutex);
        if (keyed) {
            const lock = mutex orelse return error.Unavailable;
            const Acquire = fn (Ref, u64, u32) callconv(.winapi) i32;
            const key = if (handoff) |keys| keys.acquire else 0;
            try api.acquired(call(lock, 8, Acquire)(lock, key, 0));
        }
        d.copy(result.handle, 0, 0, source, .of(0, 0, desc.width, desc.height));
        if (mutex) |lock| {
            const Release = fn (Ref, u64) callconv(.winapi) i32;
            const key = if (handoff) |keys| keys.release else 0;
            try check(call(lock, 9, Release)(lock, key));
        }
        d.flush();
        try d.verify();
        return result;
    }
};
