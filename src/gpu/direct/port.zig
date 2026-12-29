// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const twelve = @import("d3d12.zig");
const eleven = @import("d3d11.zig");

pub const sets_most = 4;
pub const bindings_most = 16;
pub const offsets_most = 4;
pub const colors_most = 2;
pub const push_most = 128;
pub const frames_most = 3;

pub const Failure = error{ OutOfMemory, DeviceLost, Unsupported };
pub const Kind = enum { d3d12, d3d11 };

pub const Limits = struct {
    name: [256]u8 = @splat(0),
    vendor: u32 = 0,
    device: u32 = 0,
    device_bytes: u64 = 0,
    shared_bytes: u64 = 0,
    image_side: u32 = 16384,
    /// The period of one timestamp tick.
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

/// The memory a processor writes or reads. A device memory has no Host.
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
    /// The place of the buffer in its host memory.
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
    /// Set for an image of a swapchain; the back end keeps the resource.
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
    /// The place of the first resource of the slot in Set.held.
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
    /// Grows with each write, so a back end knows that its copy is old.
    writes: u32 = 0,
    twelve: twelve.Set = .{},
    eleven: eleven.Set = .{},
};

pub const PipelineLayout = struct {
    sets: [sets_most]?*const SetLayout = @splat(null),
    push_bytes: u32 = 0,
    twelve: twelve.PipelineLayout = .{},
    eleven: eleven.PipelineLayout = .{},
};

pub const Stage = enum { vertex, fragment };

/// One resource of a shader, and the register that its bytecode reads it from.
pub const Binding = struct {
    pub const Class = enum { texture, sampler, constants, bytes };
    class: Class,
    set: u8,
    binding: u8,
    count: u8 = 1,
    register: u8,
};

/// Shader model 5.0 bytecode, the same for both back ends. The words of a specialization
/// constant are variants: variant v is the code for the value v of constant 0.
pub const Program = struct {
    name: []const u8,
    stage: Stage,
    /// std.hash.Wyhash.hash(0, the SPIR-V file).
    source: u64,
    variants: []const []const u8,
    bindings: []const Binding,
    push_register: ?u8 = null,
    /// The constants { int base_vertex; int base_instance; }.
    base_register: ?u8 = null,
};

pub const Pipeline = struct {
    layout: *const PipelineLayout,
    vertex: *const Program,
    fragment: ?*const Program,
    twelve: twelve.Pipeline = .{},
    eleven: eleven.Pipeline = .{},
};

/// The state of a pipeline while it is made. The pointers live as long as the call.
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
    /// The submission that signals the fence; zero is a fence that has no work.
    ticket: u64 = 0,
    signaled: bool = false,
};

pub const Stamps = struct {
    count: u32,
    twelve: twelve.Stamps = .{},
    eleven: eleven.Stamps = .{},
};

pub const Chain = struct {
    window: *anyopaque,
    width: u32,
    height: u32,
    count: u32,
    paced: bool,
    images: [8]Image = undefined,
    twelve: twelve.Chain = .{},
    eleven: eleven.Chain = .{},
};

pub const Target = struct {
    view: *View,
    resolve: ?*View = null,
    clears: bool = false,
    /// The old content has no use.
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

/// The recorded commands; passes, blits and pushed bytes live in the arena until a reset.
pub const Commands = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Command) = .empty,
};

pub const Shown = enum { fine, resized, lost };

/// Each back end is one file with a struct Gpu that has these functions:
///
///   open(gpa) Failure!*Gpu                          close(g)
///   limits(g) Limits                                offer(g, format) Offer
///   makeHost(g, *Host, size) Failure!void           dropHost
///   makeBuffer(g, *Buffer) Failure!void             dropBuffer
///   makeImage(g, *Image) Failure!void               dropImage
///   makeView(g, *View) Failure!void                 dropView
///   makeSampler(g, *Sampler) Failure!void           dropSampler
///   makeLayout(g, *PipelineLayout) Failure!void     dropLayout
///   makePipeline(g, *Pipeline, *const Recipe) Failure!void    dropPipeline
///   dropSet(g, *Set)                                a set is prepared at its first use
///   makeStamps(g, *Stamps) Failure!void             dropStamps
///   readStamps(g, *Stamps, first, out: []u64) bool  false while the work runs
///   submit(g, lists: []const *Commands) Failure!u64 the ticket of the work, from 1 up
///   reached(g, ticket, timeout_ns) Failure!bool     idle(g)
///   makeChain(g, *Chain) Failure!void               resizeChain, dropChain
///   next(g, *Chain) ?u32                            the image to draw now, null: none is free
///   show(g, *Chain) Shown
///
/// The caller drops an object only after the work that uses it has ended.
pub const Gpu = union(Kind) {
    d3d12: *twelve.Gpu,
    d3d11: *eleven.Gpu,
};
