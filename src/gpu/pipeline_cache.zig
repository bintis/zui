// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");
const Device = @import("device.zig").Device;

pub const limit = 1 << 20;
const header_size = 32;
const version_one = 1;
const path_max = 4096;
const file_name = "/pipelines.cache";
const read_flags = 0o2000000;
const write_flags = 0o2000000 | 0o1000 | 0o100 | 1;

pub var directory: []const u8 = "";

pub const Key = struct { vendor: u32 = 0, device: u32 = 0, uuid: [16]u8 = @splat(0) };

extern fn open(name: [*:0]const u8, flags: c_int, ...) c_int;
extern fn close(descriptor: c_int) c_int;
extern fn lseek(descriptor: c_int, offset: i64, whence: c_int) i64;
extern fn write(descriptor: c_int, bytes: [*]const u8, count: usize) isize;
extern fn rename(from: [*:0]const u8, to: [*:0]const u8) c_int;
extern fn unlink(name: [*:0]const u8) c_int;
extern fn mmap(
    address: ?*anyopaque,
    length: usize,
    protection: c_int,
    flags: c_int,
    descriptor: c_int,
    offset: i64,
) ?*anyopaque;
extern fn munmap(address: *anyopaque, length: usize) c_int;

pub fn accepts(bytes: []const u8, key: Key) bool {
    if (bytes.len < header_size or bytes.len > limit) return false;
    const size = std.mem.readInt(u32, bytes[0..4], .little);
    if (size < header_size or size > bytes.len) return false;
    if (std.mem.readInt(u32, bytes[4..8], .little) != version_one) return false;
    if (std.mem.readInt(u32, bytes[8..12], .little) != key.vendor) return false;
    if (std.mem.readInt(u32, bytes[12..16], .little) != key.device) return false;
    return std.mem.eql(u8, bytes[16..32], &key.uuid);
}

pub fn create(device: *const Device, saved: *usize) vk.VkPipelineCache {
    var buffer: [path_max]u8 = undefined;
    const mapped = map(path(&buffer, ""));
    defer {
        if (builtin.os.tag == .linux and mapped.len != 0)
            _ = munmap(@ptrCast(@constCast(mapped.ptr)), mapped.len);
    }
    const initial = if (accepts(mapped, device.cache_key)) mapped else mapped[0..0];
    const info: vk.VkPipelineCacheCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO,
        .initialDataSize = initial.len,
        .pInitialData = initial.ptr,
    };
    var cache: vk.VkPipelineCache = null;
    const d = &device.d;
    if (d.vkCreatePipelineCache(device.handle, &info, null, &cache) != vk.VK_SUCCESS) return null;
    if (d.vkGetPipelineCacheData(device.handle, cache, saved, null) != vk.VK_SUCCESS) saved.* = 0;
    return cache;
}

pub fn take(device: *const Device, cache: vk.VkPipelineCache, saved: *usize) ?[]u8 {
    if (cache == null or builtin.os.tag != .linux or directory.len == 0) return null;
    const get = device.d.vkGetPipelineCacheData;
    var size: usize = 0;
    if (get(device.handle, cache, &size, null) != vk.VK_SUCCESS) return null;
    if (size == saved.* or size > limit) return null;
    const bytes = std.heap.page_allocator.alloc(u8, size) catch return null;
    if (get(device.handle, cache, &size, bytes.ptr) == vk.VK_SUCCESS and size == bytes.len) {
        saved.* = size;
        return bytes;
    }
    free(bytes);
    return null;
}

pub fn store(bytes: []u8) void {
    if (builtin.os.tag != .linux) return free(bytes);
    var names: [2][path_max]u8 = undefined;
    const temporary = path(&names[0], ".tmp") orelse return free(bytes);
    const final = path(&names[1], "") orelse return free(bytes);
    const descriptor = open(temporary.ptr, write_flags, @as(c_uint, 0o600));
    var done: usize = 0;
    while (descriptor >= 0 and done < bytes.len) {
        const count = write(descriptor, bytes[done..].ptr, bytes.len - done);
        if (count <= 0) break;
        done += @intCast(count);
    }
    free(bytes);
    if (descriptor < 0) return;
    const written = close(descriptor) == 0 and done == bytes.len;
    if (!written or rename(temporary.ptr, final.ptr) != 0) _ = unlink(temporary.ptr);
}

pub fn free(bytes: []u8) void {
    std.heap.page_allocator.free(bytes);
}

fn path(buffer: *[path_max]u8, suffix: []const u8) ?[:0]const u8 {
    if (builtin.os.tag != .linux or directory.len == 0) return null;
    const format = "{s}" ++ file_name ++ "{s}";
    return std.mem.printSentinel(buffer, format, .{ directory, suffix }, 0) catch null;
}

fn map(name: ?[:0]const u8) []const u8 {
    if (builtin.os.tag != .linux) return &.{};
    const descriptor = open((name orelse return &.{}).ptr, read_flags);
    if (descriptor < 0) return &.{};
    defer _ = close(descriptor);
    const size = lseek(descriptor, 0, 2);
    if (size < header_size or size > limit) return &.{};
    const address = mmap(null, @intCast(size), 1, 2, descriptor, 0) orelse return &.{};
    if (@intFromPtr(address) == std.math.maxInt(usize)) return &.{};
    return @as([*]const u8, @ptrCast(address))[0..@intCast(size)];
}

const testing = std.testing;
const sample_key: Key = .{ .vendor = 0x1002, .device = 0x73bf, .uuid = @splat(7) };

fn sample(key: Key) [header_size + 8]u8 {
    var bytes: [header_size + 8]u8 = @splat(0x5a);
    std.mem.writeInt(u32, bytes[0..4], header_size, .little);
    std.mem.writeInt(u32, bytes[4..8], version_one, .little);
    std.mem.writeInt(u32, bytes[8..12], key.vendor, .little);
    std.mem.writeInt(u32, bytes[12..16], key.device, .little);
    bytes[16..32].* = key.uuid;
    return bytes;
}

test "a pipeline cache header of this device is accepted" {
    const good = sample(sample_key);
    try testing.expect(accepts(&good, sample_key));
}

test "a pipeline cache of another device or vendor is refused" {
    var other = sample_key;
    other.device += 1;
    const device = sample(other);
    try testing.expect(!accepts(&device, sample_key));
    other = sample_key;
    other.vendor += 1;
    const vendor = sample(other);
    try testing.expect(!accepts(&vendor, sample_key));
}

test "a pipeline cache with another cache UUID or version is refused" {
    var other = sample_key;
    other.uuid[15] ^= 1;
    const uuid = sample(other);
    try testing.expect(!accepts(&uuid, sample_key));
    var version = sample(sample_key);
    std.mem.writeInt(u32, version[4..8], version_one + 1, .little);
    try testing.expect(!accepts(&version, sample_key));
}

test "a short pipeline cache file is refused" {
    const good = sample(sample_key);
    try testing.expect(!accepts(good[0 .. header_size - 1], sample_key));
    var claimed = good;
    std.mem.writeInt(u32, claimed[0..4], claimed.len + 1, .little);
    try testing.expect(!accepts(&claimed, sample_key));
}

test "an empty pipeline cache file is refused" {
    try testing.expect(!accepts(&.{}, sample_key));
}
