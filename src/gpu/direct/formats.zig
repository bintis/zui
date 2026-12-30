// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");

const dxgi = struct {
    const r32g32b32a32_float = 2;
    const r32g32b32_float = 6;
    const r16g16b16a16_float = 10;
    const r16g16b16a16_uint = 12;
    const r32g32_float = 16;
    const r11g11b10_float = 26;
    const r8g8b8a8_unorm = 28;
    const r8g8b8a8_unorm_srgb = 29;
    const r16g16_float = 34;
    const r32_typeless = 39;
    const d32_float = 40;
    const r32_float = 41;
    const r16_float = 54;
    const r8_unorm = 61;
    const b8g8r8a8_unorm = 87;
    const bc7_unorm = 98;
    const bc7_unorm_srgb = 99;
};

pub const index_format = 42;

pub const Form = struct {
    resource: u32,
    view: u32,
    depth: u32 = 0,
    bytes: u32,
    side: u32 = 1,

    pub fn paints(f: Form) bool {
        return f.depth == 0 and f.side == 1;
    }

    pub fn wide(f: Form, texels: u32) u32 {
        return std.mem.alignForward(u32, texels, f.side);
    }

    pub fn pitch(f: Form, texels: u32) u32 {
        return f.wide(texels) / f.side * f.bytes;
    }

    pub fn rows(f: Form, texels: u32) u32 {
        return f.wide(texels) / f.side;
    }
};

pub fn of(format: vk.VkFormat) ?Form {
    return switch (format) {
        vk.VK_FORMAT_R8_UNORM => plain(dxgi.r8_unorm, 1),
        vk.VK_FORMAT_R8G8B8A8_UNORM => plain(dxgi.r8g8b8a8_unorm, 4),
        vk.VK_FORMAT_R8G8B8A8_SRGB => plain(dxgi.r8g8b8a8_unorm_srgb, 4),
        vk.VK_FORMAT_B8G8R8A8_UNORM => plain(dxgi.b8g8r8a8_unorm, 4),
        vk.VK_FORMAT_B10G11R11_UFLOAT_PACK32 => plain(dxgi.r11g11b10_float, 4),
        vk.VK_FORMAT_R16_SFLOAT => plain(dxgi.r16_float, 2),
        vk.VK_FORMAT_R16G16_SFLOAT => plain(dxgi.r16g16_float, 4),
        vk.VK_FORMAT_R16G16B16A16_SFLOAT => plain(dxgi.r16g16b16a16_float, 8),
        vk.VK_FORMAT_R16G16B16A16_UINT => plain(dxgi.r16g16b16a16_uint, 8),
        vk.VK_FORMAT_R32_SFLOAT => plain(dxgi.r32_float, 4),
        vk.VK_FORMAT_R32G32_SFLOAT => plain(dxgi.r32g32_float, 8),
        vk.VK_FORMAT_R32G32B32_SFLOAT => plain(dxgi.r32g32b32_float, 12),
        vk.VK_FORMAT_R32G32B32A32_SFLOAT => plain(dxgi.r32g32b32a32_float, 16),
        vk.VK_FORMAT_BC7_UNORM_BLOCK => block(dxgi.bc7_unorm),
        vk.VK_FORMAT_BC7_SRGB_BLOCK => block(dxgi.bc7_unorm_srgb),
        vk.VK_FORMAT_D32_SFLOAT => .{
            .resource = dxgi.r32_typeless,
            .view = dxgi.r32_float,
            .depth = dxgi.d32_float,
            .bytes = 4,
        },
        else => null,
    };
}

fn plain(format: u32, bytes: u32) Form {
    return .{ .resource = format, .view = format, .bytes = bytes };
}

fn block(format: u32) Form {
    return .{ .resource = format, .view = format, .bytes = 16, .side = 4 };
}

pub const Shape = struct { width: u32, height: u32, levels: u32, layers: u32, samples: u32 };

pub fn weigh(form: Form, shape: Shape) u64 {
    var bytes: u64 = 0;
    for (0..shape.levels) |level| {
        const size = levelSize(.{ shape.width, shape.height }, @intCast(level));
        bytes += @as(u64, form.pitch(size[0])) * form.rows(size[1]);
    }
    return bytes * shape.layers * shape.samples;
}

pub fn levelSize(size: [2]u32, level: u32) [2]u32 {
    const shift: u5 = @intCast(level);
    return .{ @max(1, size[0] >> shift), @max(1, size[1] >> shift) };
}

const testing = std.testing;

test "a block format counts whole blocks, also in a level below the size of a block" {
    const form = of(vk.VK_FORMAT_BC7_UNORM_BLOCK).?;
    try testing.expectEqual(16, form.pitch(1));
    try testing.expectEqual(32, form.pitch(5));
    try testing.expectEqual(2, form.rows(8));
    const shape: Shape = .{ .width = 8, .height = 8, .levels = 4, .layers = 2, .samples = 1 };
    try testing.expectEqual(2 * (64 + 16 + 16 + 16), weigh(form, shape));
}

test "a depth image is typeless and is read as a float" {
    const form = of(vk.VK_FORMAT_D32_SFLOAT).?;
    try testing.expect(form.resource != form.view and form.depth != 0 and !form.paints());
    try testing.expect(of(vk.VK_FORMAT_R8G8B8A8_UNORM).?.paints());
    try testing.expect(of(vk.VK_FORMAT_D24_UNORM_S8_UINT) == null);
}
