// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const vk = @import("vulkan");
const gpu = @import("device.zig");
const desktop = @import("window_system.zig").desktop;

pub const read_layout = vk.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
pub const write_layout = vk.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
pub const source_layout = vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
const color_read = vk.VK_ACCESS_COLOR_ATTACHMENT_READ_BIT;
const color_access = color_read | vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
pub const Layout = vk.VkImageLayout;
const shown_stage = if (desktop)
    vk.VK_PIPELINE_STAGE_TRANSFER_BIT
else
    vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
const color_aspect = vk.VK_IMAGE_ASPECT_COLOR_BIT;

pub fn subrange(level: usize, levels: u32, layer: u32, layers: u32) vk.VkImageSubresourceRange {
    return .{
        .aspectMask = color_aspect,
        .baseMipLevel = @intCast(level),
        .levelCount = levels,
        .baseArrayLayer = layer,
        .layerCount = layers,
    };
}

pub fn sublayers(level: usize, layer: u32, layers: u32) vk.VkImageSubresourceLayers {
    return .{
        .aspectMask = color_aspect,
        .mipLevel = @intCast(level),
        .baseArrayLayer = layer,
        .layerCount = layers,
    };
}

const Use = struct { stage: vk.VkPipelineStageFlags, access: vk.VkAccessFlags };

fn use(layout: Layout) Use {
    return switch (layout) {
        write_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .access = vk.VK_ACCESS_TRANSFER_WRITE_BIT,
        },
        source_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .access = vk.VK_ACCESS_TRANSFER_READ_BIT,
        },
        read_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
            .access = vk.VK_ACCESS_SHADER_READ_BIT,
        },
        vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL => .{
            .stage = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            .access = color_access,
        },
        vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR => .{ .stage = shown_stage, .access = 0 },
        else => .{ .stage = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, .access = 0 },
    };
}

pub fn change(
    d: *const gpu.DeviceCalls,
    buffer: vk.VkCommandBuffer,
    image: vk.VkImage,
    range: vk.VkImageSubresourceRange,
    before: Layout,
    after: Layout,
) void {
    const to = use(after);
    const fresh = before == vk.VK_IMAGE_LAYOUT_UNDEFINED;
    const from: Use = if (fresh) .{ .stage = to.stage, .access = 0 } else use(before);
    const info = vk.VkImageMemoryBarrier{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = from.access,
        .dstAccessMask = to.access,
        .oldLayout = before,
        .newLayout = after,
        .srcQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresourceRange = range,
    };
    d.vkCmdPipelineBarrier(buffer, from.stage, to.stage, 0, 0, null, 0, null, 1, &info);
}
