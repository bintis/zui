// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const port = @import("port.zig");
const formats = @import("formats.zig");
const chained = @import("record.zig").chained;

const import_type = 1000073000;
const keyed_type = 1000075000;
const nt_handle: u32 = vk.VK_EXTERNAL_MEMORY_HANDLE_TYPE_D3D11_TEXTURE_BIT;
const kmt_handle: u32 = vk.VK_EXTERNAL_MEMORY_HANDLE_TYPE_D3D11_TEXTURE_KMT_BIT;

const Import = extern struct {
    sType: c_uint = import_type,
    pNext: ?*const anyopaque = null,
    handleType: u32,
    handle: ?*anyopaque,
    name: ?*const anyopaque = null,
};

const Keyed = extern struct {
    sType: c_uint = keyed_type,
    pNext: ?*const anyopaque = null,
    acquireCount: u32 = 0,
    pAcquireSyncs: ?*const anyopaque = null,
    pAcquireKeys: ?[*]const u64 = null,
    pAcquireTimeouts: ?[*]const u32 = null,
    releaseCount: u32 = 0,
    pReleaseSyncs: ?*const anyopaque = null,
    pReleaseKeys: ?[*]const u64 = null,
};

pub const Share = struct {
    handle: *anyopaque,
    nt: bool,
    keys: ?[2]u64 = null,

    pub fn of(first: ?*const anyopaque) error{BadHandle}!?Share {
        const given = chained(Import, first, import_type) orelse return null;
        if (given.handleType != nt_handle and given.handleType != kmt_handle) {
            return error.BadHandle;
        }
        var share: Share = .{
            .handle = given.handle orelse return error.BadHandle,
            .nt = given.handleType == nt_handle,
        };
        const keyed = chained(Keyed, first, keyed_type) orelse return share;
        if (keyed.acquireCount == 0 and keyed.releaseCount == 0) return share;
        if (keyed.acquireCount == 0 or keyed.releaseCount == 0) return error.BadHandle;
        const taken = keyed.pAcquireKeys orelse return error.BadHandle;
        const given_back = keyed.pReleaseKeys orelse return error.BadHandle;
        share.keys = .{ taken[0], given_back[0] };
        return share;
    }
};

pub fn refusal(failure: port.Failure) port.ShareFailure {
    return if (failure == error.Unsupported) error.BadHandle else failure;
}

pub const Found = struct { shape: formats.Shape, format: u32 };

pub fn fits(image: *const port.Image, found: Found) bool {
    const form = formats.of(image.format) orelse return false;
    const wanted: formats.Shape = .{
        .width = image.width,
        .height = image.height,
        .levels = image.levels,
        .layers = image.layers,
        .samples = image.samples,
    };
    return found.format == form.view and std.meta.eql(found.shape, wanted);
}

const testing = std.testing;

test "a shared handle comes with its kind and with the first key of each side" {
    var texture: u32 = 0;
    const takes = [_]u64{ 3, 9 };
    const gives = [_]u64{4};
    const keyed: Keyed = .{
        .acquireCount = takes.len,
        .pAcquireKeys = &takes,
        .releaseCount = gives.len,
        .pReleaseKeys = &gives,
    };
    var given: Import = .{ .pNext = &keyed, .handleType = nt_handle, .handle = &texture };
    const named = (try Share.of(&given)).?;
    try testing.expect(named.nt and named.handle == @as(*anyopaque, &texture));
    try testing.expectEqual([2]u64{ 3, 4 }, named.keys.?);
    given = .{ .handleType = kmt_handle, .handle = &texture };
    const plain = (try Share.of(&given)).?;
    try testing.expect(!plain.nt and plain.keys == null);
    try testing.expect((try Share.of(null)) == null);
}

test "a handle of another kind, no handle and a key for one side only are refused" {
    var texture: u32 = 0;
    const key = [_]u64{1};
    const half: Keyed = .{ .acquireCount = 1, .pAcquireKeys = &key };
    const wrong = [_]Import{
        .{ .handleType = nt_handle, .handle = null },
        .{ .handleType = nt_handle | kmt_handle, .handle = &texture },
        .{ .pNext = &half, .handleType = nt_handle, .handle = &texture },
    };
    for (&wrong) |*one| try testing.expectError(error.BadHandle, Share.of(one));
}

test "a shared texture must have the size and the format of its image" {
    const image: port.Image = .{
        .width = 48,
        .height = 32,
        .levels = 1,
        .layers = 1,
        .samples = 1,
        .format = vk.VK_FORMAT_B8G8R8A8_UNORM,
        .usage = 0,
    };
    var shape: formats.Shape = .{
        .width = 48,
        .height = 32,
        .levels = 1,
        .layers = 1,
        .samples = 1,
    };
    const format = formats.of(image.format).?.view;
    const other = formats.of(vk.VK_FORMAT_R8G8B8A8_UNORM).?.view;
    try testing.expect(fits(&image, .{ .shape = shape, .format = format }));
    try testing.expect(!fits(&image, .{ .shape = shape, .format = other }));
    shape.height = 31;
    try testing.expect(!fits(&image, .{ .shape = shape, .format = format }));
}
