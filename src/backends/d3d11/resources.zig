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
const features = @import("../../features.zig");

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
            const dest = try d.view(9, im.handle, &.{
                .format = im.format,
                .dimension = 5,
                .count = u.layer,
                .offset = 1,
            });
            defer drop(dest);
            d.clear(dest, @splat(0), &.{});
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

    pub fn external(
        d: *Device,
        desc: zui.ExternalTexture,
        handoff: ?zui.DxgiKeys,
    ) api.Error!Image {
        if (!features.active.external_import) return error.Unavailable;
        if (desc.width == 0 or desc.height == 0) return error.Unavailable;
        if (@max(desc.width, desc.height) > d.max_image_dim) return error.Unavailable;
        const shared = switch (desc.handle) {
            .dxgi_shared => |v| v,
            else => return error.Unavailable,
        };
        if (shared.handle == 0 or shared.handle == std.math.maxInt(usize)) return error.Unavailable;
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
