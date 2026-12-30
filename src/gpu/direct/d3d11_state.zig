// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const direct = @import("direct");
const vk = @import("vulkan");
const port = @import("port.zig");
const formats = @import("formats.zig");
const com = @import("d3d11_com.zig");

const Failure = port.Failure;

const idle_stencil: direct.D3D11_DEPTH_STENCILOP_DESC = .{
    .StencilFailOp = direct.D3D11_STENCIL_OP_KEEP,
    .StencilDepthFailOp = direct.D3D11_STENCIL_OP_KEEP,
    .StencilPassOp = direct.D3D11_STENCIL_OP_KEEP,
    .StencilFunc = direct.D3D11_COMPARISON_ALWAYS,
};
const plain_blend: direct.D3D11_RENDER_TARGET_BLEND_DESC = .{
    .SrcBlend = direct.D3D11_BLEND_ONE,
    .DestBlend = direct.D3D11_BLEND_ZERO,
    .BlendOp = direct.D3D11_BLEND_OP_ADD,
    .SrcBlendAlpha = direct.D3D11_BLEND_ONE,
    .DestBlendAlpha = direct.D3D11_BLEND_ZERO,
    .BlendOpAlpha = direct.D3D11_BLEND_OP_ADD,
    .RenderTargetWriteMask = 0xf,
};

pub fn topologyOf(given: vk.VkPrimitiveTopology) Failure!direct.D3D11_PRIMITIVE_TOPOLOGY {
    if (given > vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP) return com.refuse("a topology is unknown");
    return given + 1;
}

pub fn rasterOf(
    given: *const vk.VkPipelineRasterizationStateCreateInfo,
    samples: u32,
) Failure!direct.D3D11_RASTERIZER_DESC {
    if (given.cullMode > vk.VK_CULL_MODE_BACK_BIT) return com.refuse("both faces are culled");
    const biased = given.depthBiasEnable != 0;
    const turns = given.frontFace == vk.VK_FRONT_FACE_COUNTER_CLOCKWISE;
    return .{
        .FillMode = direct.D3D11_FILL_SOLID,
        .CullMode = given.cullMode + 1,
        .FrontCounterClockwise = @intFromBool(turns),
        .DepthBias = if (biased) @intFromFloat(@round(given.depthBiasConstantFactor)) else 0,
        .DepthBiasClamp = if (biased) given.depthBiasClamp else 0,
        .SlopeScaledDepthBias = if (biased) given.depthBiasSlopeFactor else 0,
        .DepthClipEnable = @intFromBool(given.depthClampEnable == 0),
        .ScissorEnable = 1,
        .MultisampleEnable = @intFromBool(samples > 1),
    };
}

pub fn depthOf(
    given: ?*const vk.VkPipelineDepthStencilStateCreateInfo,
) direct.D3D11_DEPTH_STENCIL_DESC {
    var desc: direct.D3D11_DEPTH_STENCIL_DESC = .{
        .DepthFunc = direct.D3D11_COMPARISON_ALWAYS,
        .StencilReadMask = 0xff,
        .StencilWriteMask = 0xff,
        .FrontFace = idle_stencil,
        .BackFace = idle_stencil,
    };
    const state = given orelse return desc;
    if (state.depthTestEnable == 0) return desc;
    desc.DepthEnable = 1;
    desc.DepthFunc = state.depthCompareOp + 1;
    if (state.depthWriteEnable != 0) desc.DepthWriteMask = direct.D3D11_DEPTH_WRITE_MASK_ALL;
    return desc;
}

pub fn blendOf(
    given: []const vk.VkPipelineColorBlendAttachmentState,
) Failure!direct.D3D11_BLEND_DESC {
    var desc: direct.D3D11_BLEND_DESC = .{
        .IndependentBlendEnable = @intFromBool(given.len > 1),
        .RenderTarget = @splat(plain_blend),
    };
    for (desc.RenderTarget[0..given.len], given) |*to, *from| {
        to.RenderTargetWriteMask = @intCast(from.colorWriteMask & 0xf);
        if (from.blendEnable == 0) continue;
        to.BlendEnable = 1;
        to.SrcBlend = try factorOf(from.srcColorBlendFactor);
        to.DestBlend = try factorOf(from.dstColorBlendFactor);
        to.BlendOp = from.colorBlendOp + 1;
        to.SrcBlendAlpha = alphaOf(try factorOf(from.srcAlphaBlendFactor));
        to.DestBlendAlpha = alphaOf(try factorOf(from.dstAlphaBlendFactor));
        to.BlendOpAlpha = from.alphaBlendOp + 1;
    }
    return desc;
}

fn factorOf(given: vk.VkBlendFactor) Failure!direct.D3D11_BLEND {
    return switch (given) {
        vk.VK_BLEND_FACTOR_ZERO => direct.D3D11_BLEND_ZERO,
        vk.VK_BLEND_FACTOR_ONE => direct.D3D11_BLEND_ONE,
        vk.VK_BLEND_FACTOR_SRC_COLOR => direct.D3D11_BLEND_SRC_COLOR,
        vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR => direct.D3D11_BLEND_INV_SRC_COLOR,
        vk.VK_BLEND_FACTOR_DST_COLOR => direct.D3D11_BLEND_DEST_COLOR,
        vk.VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR => direct.D3D11_BLEND_INV_DEST_COLOR,
        vk.VK_BLEND_FACTOR_SRC_ALPHA => direct.D3D11_BLEND_SRC_ALPHA,
        vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA => direct.D3D11_BLEND_INV_SRC_ALPHA,
        vk.VK_BLEND_FACTOR_DST_ALPHA => direct.D3D11_BLEND_DEST_ALPHA,
        vk.VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA => direct.D3D11_BLEND_INV_DEST_ALPHA,
        vk.VK_BLEND_FACTOR_SRC_ALPHA_SATURATE => direct.D3D11_BLEND_SRC_ALPHA_SAT,
        else => com.refuse("a blend factor is unknown"),
    };
}

fn alphaOf(factor: direct.D3D11_BLEND) direct.D3D11_BLEND {
    return switch (factor) {
        direct.D3D11_BLEND_SRC_COLOR => direct.D3D11_BLEND_SRC_ALPHA,
        direct.D3D11_BLEND_INV_SRC_COLOR => direct.D3D11_BLEND_INV_SRC_ALPHA,
        direct.D3D11_BLEND_DEST_COLOR => direct.D3D11_BLEND_DEST_ALPHA,
        direct.D3D11_BLEND_INV_DEST_COLOR => direct.D3D11_BLEND_INV_DEST_ALPHA,
        direct.D3D11_BLEND_SRC_ALPHA_SAT => direct.D3D11_BLEND_ONE,
        else => factor,
    };
}

pub fn samplerOf(given: *const vk.VkSamplerCreateInfo) direct.D3D11_SAMPLER_DESC {
    const compares = given.compareEnable != 0;
    const smooth = given.anisotropyEnable != 0;
    const against: c_uint = @intFromBool(compares);
    const parts: c_uint = given.mipmapMode | (given.magFilter << 2) | (given.minFilter << 4);
    const filter: c_uint = if (smooth) direct.D3D11_FILTER_ANISOTROPIC else parts;
    const reach = std.math.clamp(given.maxAnisotropy, 1, 16);
    const black: [4]f32 = @splat(0);
    const white: [4]f32 = @splat(1);
    return .{
        .Filter = filter | (against << 7),
        .AddressU = given.addressModeU + 1,
        .AddressV = given.addressModeV + 1,
        .AddressW = given.addressModeW + 1,
        .MipLODBias = std.math.clamp(given.mipLodBias, -16, 15.99),
        .MaxAnisotropy = if (smooth) @intFromFloat(reach) else 1,
        .ComparisonFunc = if (compares) given.compareOp + 1 else direct.D3D11_COMPARISON_NEVER,
        .BorderColor = switch (given.borderColor) {
            vk.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE => white,
            vk.VK_BORDER_COLOR_FLOAT_OPAQUE_BLACK => .{ 0, 0, 0, 1 },
            else => black,
        },
        .MinLOD = given.minLod,
        .MaxLOD = given.maxLod,
    };
}

pub const attributes_most = 16;
pub const Elements = [attributes_most]direct.D3D11_INPUT_ELEMENT_DESC;

pub fn elementsOf(
    given: []const vk.VkVertexInputAttributeDescription,
    out: *Elements,
) Failure![]direct.D3D11_INPUT_ELEMENT_DESC {
    if (given.len > out.len) return com.refuse("a vertex has too many attributes");
    for (out[0..given.len], given) |*to, *from| {
        const form = formats.of(from.format) orelse
            return com.refuse("the format of a vertex attribute is unknown");
        to.* = .{
            .SemanticName = "TEXCOORD",
            .SemanticIndex = from.location,
            .Format = form.view,
            .AlignedByteOffset = from.offset,
            .InputSlotClass = direct.D3D11_INPUT_PER_VERTEX_DATA,
        };
    }
    return out[0..given.len];
}

pub const Part = struct { level: u32, levels: u32 = 1, layer: u32, layers: u32 = 1 };

pub fn seenDesc(
    format: u32,
    samples: u32,
    array: bool,
    part: Part,
) direct.D3D11_SHADER_RESOURCE_VIEW_DESC {
    var desc: direct.D3D11_SHADER_RESOURCE_VIEW_DESC = .{ .Format = format };
    if (samples > 1) {
        desc.ViewDimension = direct.D3D11_SRV_DIMENSION_TEXTURE2DMS;
    } else if (array or part.layer != 0) {
        desc.ViewDimension = direct.D3D11_SRV_DIMENSION_TEXTURE2DARRAY;
        desc.unnamed_0 = .{ .Texture2DArray = .{
            .MostDetailedMip = part.level,
            .MipLevels = part.levels,
            .FirstArraySlice = part.layer,
            .ArraySize = part.layers,
        } };
    } else {
        desc.ViewDimension = direct.D3D11_SRV_DIMENSION_TEXTURE2D;
        desc.unnamed_0 = .{ .Texture2D = .{
            .MostDetailedMip = part.level,
            .MipLevels = part.levels,
        } };
    }
    return desc;
}

pub fn colorDesc(format: u32, samples: u32, part: Part) direct.D3D11_RENDER_TARGET_VIEW_DESC {
    var desc: direct.D3D11_RENDER_TARGET_VIEW_DESC = .{ .Format = format };
    if (samples > 1) {
        desc.ViewDimension = direct.D3D11_RTV_DIMENSION_TEXTURE2DMS;
        return desc;
    }
    desc.ViewDimension = direct.D3D11_RTV_DIMENSION_TEXTURE2DARRAY;
    desc.unnamed_0 = .{ .Texture2DArray = .{
        .MipSlice = part.level,
        .FirstArraySlice = part.layer,
        .ArraySize = 1,
    } };
    return desc;
}

pub fn deepDesc(
    format: u32,
    samples: u32,
    part: Part,
    read_only: bool,
) direct.D3D11_DEPTH_STENCIL_VIEW_DESC {
    var desc: direct.D3D11_DEPTH_STENCIL_VIEW_DESC = .{
        .Format = format,
        .Flags = if (read_only) direct.D3D11_DSV_READ_ONLY_DEPTH else 0,
    };
    if (samples > 1) {
        desc.ViewDimension = direct.D3D11_DSV_DIMENSION_TEXTURE2DMS;
        return desc;
    }
    desc.ViewDimension = direct.D3D11_DSV_DIMENSION_TEXTURE2DARRAY;
    desc.unnamed_0 = .{ .Texture2DArray = .{
        .MipSlice = part.level,
        .FirstArraySlice = part.layer,
        .ArraySize = 1,
    } };
    return desc;
}

const testing = std.testing;

test "the names of both interfaces that are made by a step of one meet" {
    const pairs = [_][2]u32{
        .{ vk.VK_COMPARE_OP_NEVER, direct.D3D11_COMPARISON_NEVER },
        .{ vk.VK_COMPARE_OP_LESS_OR_EQUAL, direct.D3D11_COMPARISON_LESS_EQUAL },
        .{ vk.VK_COMPARE_OP_EQUAL, direct.D3D11_COMPARISON_EQUAL },
        .{ vk.VK_COMPARE_OP_ALWAYS, direct.D3D11_COMPARISON_ALWAYS },
        .{ vk.VK_BLEND_OP_ADD, direct.D3D11_BLEND_OP_ADD },
        .{ vk.VK_BLEND_OP_REVERSE_SUBTRACT, direct.D3D11_BLEND_OP_REV_SUBTRACT },
        .{ vk.VK_BLEND_OP_MAX, direct.D3D11_BLEND_OP_MAX },
        .{ vk.VK_CULL_MODE_NONE, direct.D3D11_CULL_NONE },
        .{ vk.VK_CULL_MODE_FRONT_BIT, direct.D3D11_CULL_FRONT },
        .{ vk.VK_CULL_MODE_BACK_BIT, direct.D3D11_CULL_BACK },
        .{ vk.VK_SAMPLER_ADDRESS_MODE_REPEAT, direct.D3D11_TEXTURE_ADDRESS_WRAP },
        .{ vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE, direct.D3D11_TEXTURE_ADDRESS_CLAMP },
        .{ vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_BORDER, direct.D3D11_TEXTURE_ADDRESS_BORDER },
    };
    for (pairs) |pair| try testing.expectEqual(pair[1], pair[0] + 1);
    const strip = try topologyOf(vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP);
    try testing.expect(strip == direct.D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    const list = try topologyOf(vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST);
    try testing.expect(list == direct.D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
}

test "the alpha channel of a colour factor takes its alpha form" {
    const desc = try blendOf(&.{.{
        .blendEnable = 1,
        .srcColorBlendFactor = vk.VK_BLEND_FACTOR_ONE,
        .dstColorBlendFactor = vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,
        .srcAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE,
        .dstAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,
        .colorWriteMask = 0x7,
    }});
    const first = &desc.RenderTarget[0];
    try testing.expect(first.DestBlend == direct.D3D11_BLEND_INV_SRC_COLOR);
    try testing.expect(first.DestBlendAlpha == direct.D3D11_BLEND_INV_SRC_ALPHA);
    try testing.expect(first.RenderTargetWriteMask == 0x7);
}

test "a filter keeps its three parts, its comparison and its open last level" {
    const soft = samplerOf(&.{
        .magFilter = vk.VK_FILTER_LINEAR,
        .minFilter = vk.VK_FILTER_LINEAR,
        .mipmapMode = vk.VK_SAMPLER_MIPMAP_MODE_LINEAR,
        .compareEnable = 1,
        .compareOp = vk.VK_COMPARE_OP_LESS_OR_EQUAL,
        .maxLod = 1000,
    });
    try testing.expect(soft.Filter == direct.D3D11_FILTER_COMPARISON_MIN_MAG_MIP_LINEAR);
    try testing.expect(soft.ComparisonFunc == direct.D3D11_COMPARISON_LESS_EQUAL);
    try testing.expect(soft.MaxLOD == 1000);
    const flat = samplerOf(&.{ .magFilter = vk.VK_FILTER_LINEAR });
    try testing.expect(flat.Filter == direct.D3D11_FILTER_MIN_POINT_MAG_LINEAR_MIP_POINT);
}

test "a flat view of a later layer keeps its layer" {
    const flat = seenDesc(28, 1, false, .{ .level = 0, .layer = 3 });
    try testing.expect(flat.ViewDimension == direct.D3D11_SRV_DIMENSION_TEXTURE2DARRAY);
    try testing.expect(flat.unnamed_0.Texture2DArray.FirstArraySlice == 3);
    const first = seenDesc(28, 1, false, .{ .level = 0, .layer = 0 });
    try testing.expect(first.ViewDimension == direct.D3D11_SRV_DIMENSION_TEXTURE2D);
}

test "a pipeline without a depth test writes no depth" {
    var state: vk.VkPipelineDepthStencilStateCreateInfo = .{
        .depthWriteEnable = 1,
        .depthCompareOp = vk.VK_COMPARE_OP_EQUAL,
    };
    const closed = depthOf(&state);
    try testing.expect(closed.DepthEnable == 0);
    state.depthTestEnable = 1;
    const open = depthOf(&state);
    try testing.expect(open.DepthEnable == 1);
    try testing.expect(open.DepthFunc == direct.D3D11_COMPARISON_EQUAL);
    try testing.expect(open.DepthWriteMask == direct.D3D11_DEPTH_WRITE_MASK_ALL);
}
