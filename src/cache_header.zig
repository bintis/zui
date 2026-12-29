// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const limit = 1 << 20;
pub const header_size = 32;
pub const version_one = 1;

pub var directory: []const u8 = "";

pub const Key = struct { vendor: u32 = 0, device: u32 = 0, uuid: [16]u8 = @splat(0) };

pub fn accepts(bytes: []const u8, key: Key) bool {
    if (bytes.len < header_size or bytes.len > limit) return false;
    const size = std.mem.readInt(u32, bytes[0..4], .little);
    if (size < header_size or size > bytes.len) return false;
    if (std.mem.readInt(u32, bytes[4..8], .little) != version_one) return false;
    if (std.mem.readInt(u32, bytes[8..12], .little) != key.vendor) return false;
    if (std.mem.readInt(u32, bytes[12..16], .little) != key.device) return false;
    return std.mem.eql(u8, bytes[16..32], &key.uuid);
}
