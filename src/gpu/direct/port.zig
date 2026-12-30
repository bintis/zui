// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const twelve = @import("d3d12.zig");
const eleven = @import("d3d11.zig");
const Mount = @import("screen.zig").Mount;

pub const sets_most = 4;
pub const bindings_most = 16;
pub const offsets_most = 4;
pub const colors_most = 2;
pub const push_most = 128;

pub const Failure = error{ OutOfMemory, DeviceLost, Unsupported };
pub const ShareFailure = Failure || error{ Busy, BadHandle };
pub const Kind = enum { d3d12, d3d11 };

pub const Limits = struct {
    name: [256]u8 = @splat(0),
    vendor: u32 = 0,
    device: u32 = 0,
    device_bytes: u64 = 0,
    shared_bytes: u64 = 0,
    image_side: u32 = 16384,
    tick_ns: f32 = 1,
};

pub const Offer = bitpack struct {
    sampled: bool = false,
    linear: bool = false,
    color: bool = false,
    blend: bool = false,
    depth: bool = false,
    vertex: bool = false,
    samples: u32 = 1,
};

pub const Host = struct {
    bytes: []align(16) u8,
    read_back: bool,
    twelve: twelve.Host = .{},
    eleven: eleven.Host = .{},
};

pub const Buffer = struct {
    size: u64,
    usage: vk.VkBufferUsageFlags,
    host: ?*Host = null,
    at: u64 = 0,
    twelve: twelve.Buffer = .{},
    eleven: eleven.Buffer = .{},
};

pub const Image = struct {
    width: u32,
    height: u32,
    levels: u32,
    layers: u32,
    samples: u32,
    format: vk.VkFormat,
    usage: vk.VkImageUsageFlags,
    shared: bool = false,
    chain: ?*Chain = null,
    index: u32 = 0,
    twelve: twelve.Image = .{},
    eleven: eleven.Image = .{},
};

pub const View = struct {
    image: *Image,
    format: vk.VkFormat,
    array: bool,
    level: u32,
    levels: u32,
    layer: u32,
    layers: u32,
    twelve: twelve.View = .{},
    eleven: eleven.View = .{},
};

pub const Sampler = struct {
    info: vk.VkSamplerCreateInfo,
    twelve: twelve.Sampler = .{},
    eleven: eleven.Sampler = .{},
};

pub const Slot = struct {
    kind: vk.VkDescriptorType,
    first: u32,
    count: u32,
};

pub const SetLayout = struct {
    slots: [bindings_most]?Slot = @splat(null),
    held: u32 = 0,
    dynamic: u32 = 0,
};

pub const Held = union(enum) {
    none,
    texture: struct { view: *View, sampler: *Sampler },
    buffer: struct { buffer: *Buffer, at: u64, size: u64 },
};

pub const Set = struct {
    layout: *const SetLayout,
    held: []Held,
    writes: u32 = 0,
    twelve: twelve.Set = .{},
    eleven: eleven.Set = .{},
};

pub const PipelineLayout = struct {
    sets: [sets_most]?*const SetLayout = @splat(null),
    push_bytes: u32 = 0,
};

pub const Stage = enum { vertex, fragment };

pub const Binding = struct {
    pub const Class = enum { texture, sampler, constants, bytes };
    class: Class,
    set: u8,
    binding: u8,
    count: u8 = 1,
    register: u8,
};

pub const Program = struct {
    name: []const u8,
    stage: Stage,
    source: u64,
    variants: []const []const u8,
    bindings: []const Binding,
    push_register: ?u8 = null,
    base_register: ?u8 = null,
};

pub const Pipeline = struct {
    layout: *const PipelineLayout,
    vertex: *const Program,
    fragment: ?*const Program,
    twelve: twelve.Pipeline = .{},
    eleven: eleven.Pipeline = .{},
};

pub const Recipe = struct {
    variant: u32,
    stride: u32,
    attributes: []const vk.VkVertexInputAttributeDescription,
    topology: vk.VkPrimitiveTopology,
    raster: *const vk.VkPipelineRasterizationStateCreateInfo,
    depth: ?*const vk.VkPipelineDepthStencilStateCreateInfo,
    blends: []const vk.VkPipelineColorBlendAttachmentState,
    colors: []const vk.VkFormat,
    depth_format: vk.VkFormat,
    samples: u32,
};

pub const Fence = struct {
    ticket: u64 = 0,
    signaled: bool = false,
};

pub const Stamps = struct {
    count: u32,
    twelve: twelve.Stamps = .{},
    eleven: eleven.Stamps = .{},
};

pub const Mode = enum { fifo, mailbox, immediate };

pub const Chain = struct {
    window: *anyopaque,
    mount: ?*const Mount = null,
    kept: bool = false,
    width: u32 = 0,
    height: u32 = 0,
    count: u32 = 0,
    mode: Mode = .fifo,
    images: [8]Image = undefined,
    twelve: twelve.Chain = .{},
    eleven: eleven.Chain = .{},
};

pub const Target = struct {
    view: *View,
    resolve: ?*View = null,
    clears: bool = false,
    fresh: bool = false,
    clear: [4]f32 = @splat(0),
    read_only: bool = false,
};

pub const Pass = struct {
    area: vk.VkRect2D,
    colors: [colors_most]?Target = @splat(null),
    depth: ?Target = null,
};

pub const Command = union(enum) {
    begin: *const Pass,
    end,
    pipeline: *Pipeline,
    set: struct { slot: u32, set: *Set, offsets: [offsets_most]u32 },
    vertices: struct { buffer: *Buffer, at: u64 },
    indices: struct { buffer: *Buffer, at: u64 },
    push: struct { at: u32, bytes: []const u8 },
    draw: struct { count: u32, instances: u32, first: u32, first_instance: u32 },
    draw_indexed: struct {
        count: u32,
        instances: u32,
        first: u32,
        base: i32,
        first_instance: u32,
    },
    viewport: vk.VkViewport,
    scissor: vk.VkRect2D,
    copy_buffer: struct { from: *Buffer, to: *Buffer, region: vk.VkBufferCopy },
    fill_image: struct { from: *Buffer, to: *Image, region: vk.VkBufferImageCopy },
    read_image: struct { from: *Image, to: *Buffer, region: vk.VkBufferImageCopy },
    copy_image: struct { from: *Image, to: *Image, region: vk.VkImageCopy },
    blit: *const Blit,
    clear: struct {
        image: *Image,
        color: [4]f32,
        level: u32,
        levels: u32,
        layer: u32,
        layers: u32,
    },
    stamp: struct { stamps: *Stamps, index: u32 },
    run: *Commands,
};

pub const Blit = struct { from: *Image, to: *Image, region: vk.VkImageBlit, linear: bool };

pub const Commands = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Command) = .empty,
};

pub const Shown = enum { fine, resized, lost };

pub const Gpu = union(Kind) {
    d3d12: *twelve.Gpu,
    d3d11: *eleven.Gpu,
};
