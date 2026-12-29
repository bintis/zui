// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const direct = @import("direct");
const vk = @import("vulkan");
const port = @import("port.zig");
const programs = @import("programs.zig");
const formats = @import("formats.zig");
const com = @import("d3d11_com.zig");
const feeds = @import("d3d11_feed.zig");
const runs = @import("d3d11_run.zig");
const states = @import("d3d11_state.zig");
const Library = @import("../window_system.zig").Library;
const windowOf = @import("d3d12_com.zig").windowOf;

const Allocator = std.mem.Allocator;
const Failure = port.Failure;
const windows = std.os.windows;
const nt = windows.ntdll;
const log = std.log.scoped(.direct);
const forever = std.math.maxInt(u64);
const buffers_least = 2;
const latency = 2;
const name_most = 128;
const wait_timeout = 258;
const present_tearing = 0x200;
const waitable: direct.UINT = direct.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
const tearing: direct.UINT = direct.DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING;

const factory_id = com.guid(
    0xc1b6694f,
    0xff09,
    0x44a9,
    .{ 0xb0, 0x3c, 0x77, 0x90, 0x0a, 0x0a, 0x1d, 0x17 },
);
const adapter_id = com.guid(
    0x29038f61,
    0x3839,
    0x4626,
    .{ 0x91, 0xfd, 0x08, 0x68, 0x79, 0x01, 0x1a, 0x05 },
);
const device_id = com.guid(
    0x8ffde202,
    0xa0e7,
    0x45df,
    .{ 0x9e, 0x01, 0xe8, 0x37, 0x80, 0x1b, 0x5e, 0xa0 },
);
const context_id = com.guid(
    0x917600da,
    0xf58c,
    0x4c33,
    .{ 0x98, 0xd8, 0x3e, 0x15, 0xb3, 0x90, 0xfa, 0x24 },
);
const fence_id = com.guid(
    0xaffde9d1,
    0x1df7,
    0x4bb7,
    .{ 0x8a, 0x34, 0x0f, 0x46, 0x25, 0x1d, 0xab, 0x80 },
);
const swap_id = com.guid(
    0x94d99bdb,
    0xf1f8,
    0x4ab0,
    .{ 0xb2, 0x36, 0x7d, 0xa0, 0x17, 0x0e, 0xda, 0xb1 },
);
const texture_id = com.guid(
    0x6f15aaf2,
    0xd208,
    0x4e89,
    .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
);
const messages_id = com.guid(
    0x6543dbb6,
    0x1b48,
    0x42f5,
    .{ 0xab, 0x82, 0xe9, 0x7e, 0xc7, 0x43, 0x26, 0xf6 },
);

const MakeDevice = @typeInfo(direct.PFN_D3D11_CREATE_DEVICE).optional.child;
const MakeFactory = *const fn (
    direct.UINT,
    [*c]const direct.IID,
    [*c]?*anyopaque,
) callconv(.c) direct.HRESULT;

pub const Host = struct { written: []u32 = &.{} };

pub const Raw = struct { first: u32, count: u32, view: *direct.ID3D11ShaderResourceView };

pub const Buffer = struct {
    resource: ?*direct.ID3D11Buffer = null,
    sent: []u32 = &.{},
    checked: feeds.Span = .{},
    ticket: u64 = 0,
    raws: std.ArrayList(Raw) = .empty,

    pub fn dropRaws(b: *Buffer) void {
        for (b.raws.items) |*one| com.release(one.view);
        b.raws.clearRetainingCapacity();
    }
};

pub const Image = struct { texture: ?*direct.ID3D11Texture2D = null };

pub const View = struct {
    seen: ?*direct.ID3D11ShaderResourceView = null,
    color: ?*direct.ID3D11RenderTargetView = null,
    deep: ?*direct.ID3D11DepthStencilView = null,
    deep_read: ?*direct.ID3D11DepthStencilView = null,

    fn drop(v: *View) void {
        com.release(v.seen);
        com.release(v.color);
        com.release(v.deep);
        com.release(v.deep_read);
        v.* = .{};
    }
};

pub const Sampler = struct { state: ?*direct.ID3D11SamplerState = null };
pub const Set = struct {};
pub const PipelineLayout = struct {};

pub const Link = struct {
    stage: port.Stage,
    class: port.Binding.Class,
    register: u8,
    set: u8,
    held: u32,
    turn: ?u8,
};

pub const Pipeline = struct {
    vertex: ?*direct.ID3D11VertexShader = null,
    fragment: ?*direct.ID3D11PixelShader = null,
    layout: ?*direct.ID3D11InputLayout = null,
    raster: ?*direct.ID3D11RasterizerState = null,
    blend: ?*direct.ID3D11BlendState = null,
    depth: ?*direct.ID3D11DepthStencilState = null,
    topology: direct.D3D11_PRIMITIVE_TOPOLOGY = 0,
    stride: u32 = 0,
    links: []const Link = &.{},
    pushes: std.EnumArray(port.Stage, ?u8) = .initFill(null),
    based: ?u8 = null,

    fn drop(p: *Pipeline, gpa: Allocator) void {
        com.release(p.layout);
        com.release(p.raster);
        com.release(p.blend);
        com.release(p.depth);
        gpa.free(p.links);
        p.* = .{};
    }
};

pub const Stamps = struct { marks: []runs.Mark = &.{} };

pub const Chain = struct {
    swap: ?*direct.IDXGISwapChain3 = null,
    back: ?*direct.ID3D11Texture2D = null,
    color: ?*direct.ID3D11RenderTargetView = null,
    ready: direct.HANDLE = null,
    taken: bool = false,
    turn: u32 = 0,
};

const Lock = struct {
    word: windows.SRWLOCK = .{},

    fn enter(l: *Lock) void {
        nt.RtlAcquireSRWLockExclusive(&l.word);
    }

    fn leave(l: *Lock) void {
        nt.RtlReleaseSRWLockExclusive(&l.word);
    }
};

const Card = struct {
    device: com.Device,
    context: com.Context,
    messages: ?*direct.ID3D11InfoQueue,
    about: port.Limits,

    fn drop(card: *const Card) void {
        com.release(card.messages);
        com.release(card.context);
        com.release(card.device);
    }
};

pub const Gpu = struct {
    gpa: Allocator,
    d3d11: Library,
    dxgi: Library,
    factory: *direct.IDXGIFactory6,
    device: com.Device,
    context: com.Context,
    messages: ?*direct.ID3D11InfoQueue,
    fence: *direct.ID3D11Fence,
    event: direct.HANDLE,
    about: port.Limits,
    tears: bool,
    lock: Lock = .{},
    forge: Lock = .{},
    shaders: std.AutoHashMapUnmanaged(usize, *direct.IUnknown) = .empty,
    run: runs.Run,
    sent: u64 = 0,
    lost: bool = false,

    pub fn open(gpa: Allocator) Failure!*Gpu {
        var d3d11 = Library.open("d3d11.dll") catch return com.refuse("no d3d11.dll");
        errdefer d3d11.close();
        var dxgi = Library.open("dxgi.dll") catch return com.refuse("no dxgi.dll");
        errdefer dxgi.close();
        const make_device = d3d11.lookup(MakeDevice, "D3D11CreateDevice") orelse
            return com.refuse("no D3D11CreateDevice");
        const make_factory = dxgi.lookup(MakeFactory, "CreateDXGIFactory2") orelse
            return com.refuse("no CreateDXGIFactory2");
        var factory: ?*direct.IDXGIFactory6 = null;
        const listed = make_factory(0, &factory_id, @ptrCast(&factory));
        try com.check("CreateDXGIFactory2", listed);
        errdefer com.release(factory);
        const card = try choose(factory.?, make_device);
        errdefer card.drop();
        const d = card.device;
        var fence: ?*direct.ID3D11Fence = null;
        const fenced = d.lpVtbl.*.CreateFence.?(d, 0, 0, &fence_id, @ptrCast(&fence));
        try com.check("CreateFence", fenced);
        errdefer com.release(fence);
        const event = direct.CreateEventW(null, 0, 0, null);
        if (event == null) return com.refuse("no event for the fence");
        errdefer _ = direct.CloseHandle(event);
        const g = try gpa.create(Gpu);
        errdefer gpa.destroy(g);
        g.* = .{
            .gpa = gpa,
            .d3d11 = d3d11,
            .dxgi = dxgi,
            .factory = factory.?,
            .device = d,
            .context = card.context,
            .messages = card.messages,
            .fence = fence.?,
            .event = event,
            .about = card.about,
            .tears = tearsIn(factory.?),
            .run = .init(gpa, d, card.context),
        };
        errdefer g.strip();
        try g.equip();
        log.info("Direct3D 11 on {s}, tearing {}", .{ std.mem.sliceTo(&g.about.name, 0), g.tears });
        return g;
    }

    pub fn close(g: *Gpu) void {
        g.run.rest();
        g.strip();
        _ = direct.CloseHandle(g.event);
        com.release(g.fence);
        com.release(g.messages);
        com.release(g.context);
        com.release(g.device);
        com.release(g.factory);
        g.dxgi.close();
        g.d3d11.close();
        g.gpa.destroy(g);
    }

    fn strip(g: *Gpu) void {
        g.run.tools.blit.drop(g.gpa);
        g.run.tools.sink.drop(g.gpa);
        g.run.close();
        var shaders = g.shaders.valueIterator();
        while (shaders.next()) |one| com.release(one.*);
        g.shaders.deinit(g.gpa);
    }

    fn equip(g: *Gpu) Failure!void {
        programs.addOwn() catch return com.refuse("the pack of the own programs is broken");
        var form: port.SetLayout = .{ .held = 1 };
        form.slots[0] = .{
            .kind = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .first = 0,
            .count = 1,
        };
        const tools = &g.run.tools;
        tools.blit = try g.tool(&form, "blit.vert", "blit.frag", null);
        const written: vk.VkPipelineDepthStencilStateCreateInfo = .{
            .depthTestEnable = 1,
            .depthWriteEnable = 1,
            .depthCompareOp = vk.VK_COMPARE_OP_ALWAYS,
        };
        tools.sink = try g.tool(&form, "resolve_depth.vert", "resolve_depth.frag", &written);
        const edge: vk.VkSamplerCreateInfo = .{
            .addressModeU = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .addressModeV = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .addressModeW = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        };
        var smooth = edge;
        smooth.magFilter = vk.VK_FILTER_LINEAR;
        smooth.minFilter = vk.VK_FILTER_LINEAR;
        tools.hard = try g.stateOf(&edge);
        tools.soft = try g.stateOf(&smooth);
    }

    fn tool(
        g: *Gpu,
        form: *const port.SetLayout,
        vertex: []const u8,
        fragment: []const u8,
        depth: ?*const vk.VkPipelineDepthStencilStateCreateInfo,
    ) Failure!Pipeline {
        var layout: port.PipelineLayout = .{ .push_bytes = 24 };
        layout.sets[0] = form;
        var made: port.Pipeline = .{
            .layout = &layout,
            .vertex = programs.named(vertex) orelse return com.refuse("a tool has no program"),
            .fragment = programs.named(fragment) orelse return com.refuse("a tool has no program"),
        };
        const plain: [1]vk.VkPipelineColorBlendAttachmentState = .{.{ .colorWriteMask = 0xf }};
        try g.makePipeline(&made, &.{
            .variant = 0,
            .stride = 0,
            .attributes = &.{},
            .topology = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP,
            .raster = &.{},
            .depth = depth,
            .blends = if (depth == null) &plain else &.{},
            .colors = &.{},
            .depth_format = vk.VK_FORMAT_UNDEFINED,
            .samples = 1,
        });
        return made.eleven;
    }

    pub fn limits(g: *const Gpu) port.Limits {
        return g.about;
    }

    pub fn offer(g: *Gpu, format: vk.VkFormat) port.Offer {
        const form = formats.of(format) orelse return .{};
        const seen = g.support(form.view);
        const sampled = direct.D3D11_FORMAT_SUPPORT_SHADER_LOAD;
        const linear = direct.D3D11_FORMAT_SUPPORT_SHADER_SAMPLE;
        var made: port.Offer = .{
            .sampled = seen & sampled != 0 or seen & linear != 0,
            .linear = seen & linear != 0,
            .vertex = seen & direct.D3D11_FORMAT_SUPPORT_IA_VERTEX_BUFFER != 0,
        };
        const layered = direct.D3D11_FORMAT_SUPPORT_MULTISAMPLE_RENDERTARGET;
        if (form.depth != 0) {
            const deep = g.support(form.depth);
            const loads = seen & direct.D3D11_FORMAT_SUPPORT_MULTISAMPLE_LOAD != 0;
            made.depth = deep & direct.D3D11_FORMAT_SUPPORT_DEPTH_STENCIL != 0;
            if (loads and deep & layered != 0) made.samples |= g.counts(form.depth);
        } else {
            const resolves = seen & direct.D3D11_FORMAT_SUPPORT_MULTISAMPLE_RESOLVE != 0;
            made.color = seen & direct.D3D11_FORMAT_SUPPORT_RENDER_TARGET != 0;
            made.blend = seen & direct.D3D11_FORMAT_SUPPORT_BLENDABLE != 0;
            if (resolves and seen & layered != 0) made.samples |= g.counts(form.view);
        }
        return made;
    }

    fn support(g: *Gpu, format: u32) c_uint {
        const d = g.device;
        var found: direct.UINT = 0;
        const known = d.lpVtbl.*.CheckFormatSupport.?(d, format, &found) >= 0;
        return if (known) found else 0;
    }

    fn counts(g: *Gpu, format: u32) u32 {
        const d = g.device;
        var mask: u32 = 0;
        for ([_]u32{ 2, 4, 8 }) |count| {
            var levels: direct.UINT = 0;
            const check = d.lpVtbl.*.CheckMultisampleQualityLevels.?;
            if (check(d, format, count, &levels) >= 0 and levels > 0) mask |= count;
        }
        return mask;
    }

    pub fn makeHost(_: *Gpu, host: *port.Host, size: u64) Failure!void {
        const kind = direct.MEM_RESERVE | direct.MEM_COMMIT | direct.MEM_WRITE_WATCH;
        const found = direct.VirtualAlloc(null, size, kind, direct.PAGE_READWRITE);
        const start = found orelse return error.OutOfMemory;
        const bytes: [*]align(16) u8 = @ptrCast(@alignCast(start));
        host.bytes = bytes[0..@intCast(size)];
    }

    pub fn dropHost(g: *Gpu, host: *port.Host) void {
        _ = direct.VirtualFree(host.bytes.ptr, 0, direct.MEM_RELEASE);
        g.gpa.free(host.eleven.written);
        host.eleven = .{};
    }

    pub fn makeBuffer(g: *Gpu, buffer: *port.Buffer) Failure!void {
        const vertex = buffer.usage & vk.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT != 0;
        const index = buffer.usage & vk.VK_BUFFER_USAGE_INDEX_BUFFER_BIT != 0;
        const storage = buffer.usage & vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT != 0;
        const uniform = buffer.usage & vk.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT != 0;
        const read = vertex or index or storage;
        if (buffer.host == null and uniform) return com.refuse("constants in device memory");
        if (buffer.host != null and !read) return;
        const size = std.mem.alignForward(u64, buffer.size, 16);
        if (size > std.math.maxInt(u32)) return error.OutOfMemory;
        var flags: direct.UINT = 0;
        if (vertex) flags |= direct.D3D11_BIND_VERTEX_BUFFER;
        if (index) flags |= direct.D3D11_BIND_INDEX_BUFFER;
        const raw = storage or !read;
        if (raw) flags |= direct.D3D11_BIND_SHADER_RESOURCE;
        const desc: direct.D3D11_BUFFER_DESC = .{
            .ByteWidth = @intCast(size),
            .Usage = direct.D3D11_USAGE_DEFAULT,
            .BindFlags = flags,
            .MiscFlags = if (raw) direct.D3D11_RESOURCE_MISC_BUFFER_ALLOW_RAW_VIEWS else 0,
        };
        var own: Buffer = .{};
        errdefer g.gpa.free(own.sent);
        if (buffer.host != null) {
            const page = feeds.page_size;
            const last = (buffer.at + buffer.size + page - 1) / page;
            own.sent = try g.gpa.alloc(u32, @intCast(last - buffer.at / page));
            @memset(own.sent, 0);
        }
        const d = g.device;
        const create = d.lpVtbl.*.CreateBuffer.?;
        try com.check("CreateBuffer", create(d, &desc, null, @ptrCast(&own.resource)));
        buffer.eleven = own;
    }

    pub fn dropBuffer(g: *Gpu, buffer: *port.Buffer) void {
        if (buffer.host != null) {
            g.lock.enter();
            defer g.lock.leave();
            g.run.reads.forget(buffer);
        }
        const own = &buffer.eleven;
        own.dropRaws();
        own.raws.deinit(g.gpa);
        com.release(own.resource);
        g.gpa.free(own.sent);
        own.* = .{};
    }

    pub fn makeImage(g: *Gpu, image: *port.Image) Failure!void {
        if (image.chain != null) return;
        const form = formats.of(image.format) orelse return com.refuse("an image has no format");
        const usage = image.usage;
        const sampled = usage & vk.VK_IMAGE_USAGE_SAMPLED_BIT != 0;
        const given = usage & vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT != 0;
        const taken = usage & vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT != 0;
        const color = usage & vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT != 0;
        const deep = form.depth != 0;
        var flags: direct.UINT = 0;
        if (deep) flags |= direct.D3D11_BIND_DEPTH_STENCIL;
        if (sampled or given or image.samples > 1) flags |= direct.D3D11_BIND_SHADER_RESOURCE;
        if (form.paints() and (color or taken)) flags |= direct.D3D11_BIND_RENDER_TARGET;
        const desc: direct.D3D11_TEXTURE2D_DESC = .{
            .Width = image.width,
            .Height = image.height,
            .MipLevels = image.levels,
            .ArraySize = image.layers,
            .Format = form.resource,
            .SampleDesc = .{ .Count = image.samples },
            .Usage = direct.D3D11_USAGE_DEFAULT,
            .BindFlags = flags,
        };
        const d = g.device;
        var own: Image = .{};
        const create = d.lpVtbl.*.CreateTexture2D.?;
        try com.check("CreateTexture2D", create(d, &desc, null, @ptrCast(&own.texture)));
        image.eleven = own;
    }

    pub fn dropImage(g: *Gpu, image: *port.Image) void {
        {
            g.lock.enter();
            defer g.lock.leave();
            g.run.leave(image);
        }
        com.release(image.eleven.texture);
        image.eleven = .{};
    }

    pub fn makeView(g: *Gpu, view: *port.View) Failure!void {
        const image = view.image;
        if (image.chain != null) return;
        const form = formats.of(view.format) orelse return com.refuse("a view format is unknown");
        const part: states.Part = .{
            .level = view.level,
            .levels = @min(view.levels, image.levels - view.level),
            .layer = view.layer,
            .layers = @min(view.layers, image.layers - view.layer),
        };
        const d = g.device;
        const v = d.lpVtbl;
        const resource: *direct.ID3D11Resource = @ptrCast(image.eleven.texture orelse
            return com.refuse("a view of an image with no memory"));
        var own: View = .{};
        errdefer own.drop();
        const sampled = image.usage & vk.VK_IMAGE_USAGE_SAMPLED_BIT != 0;
        const deep = form.depth != 0;
        if (sampled or (deep and image.samples > 1)) {
            const desc = states.seenDesc(form.view, image.samples, view.array, part);
            const create = v.*.CreateShaderResourceView.?;
            const made = create(d, resource, &desc, @ptrCast(&own.seen));
            try com.check("CreateShaderResourceView", made);
        }
        if (form.paints() and image.usage & vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT != 0) {
            const desc = states.colorDesc(form.view, image.samples, part);
            const create = v.*.CreateRenderTargetView.?;
            const made = create(d, resource, &desc, @ptrCast(&own.color));
            try com.check("CreateRenderTargetView", made);
        }
        if (deep) for ([_]bool{ false, true }) |read_only| {
            const desc = states.deepDesc(form.depth, image.samples, part, read_only);
            const slot = if (read_only) &own.deep_read else &own.deep;
            const create = v.*.CreateDepthStencilView.?;
            const made = create(d, resource, &desc, @ptrCast(slot));
            try com.check("CreateDepthStencilView", made);
        };
        view.eleven = own;
    }

    pub fn dropView(_: *Gpu, view: *port.View) void {
        view.eleven.drop();
    }

    pub fn makeSampler(g: *Gpu, sampler: *port.Sampler) Failure!void {
        sampler.eleven = .{ .state = try g.stateOf(&sampler.info) };
    }

    fn stateOf(
        g: *Gpu,
        info: *const vk.VkSamplerCreateInfo,
    ) Failure!?*direct.ID3D11SamplerState {
        const d = g.device;
        const desc = states.samplerOf(info);
        var made: ?*direct.ID3D11SamplerState = null;
        const create = d.lpVtbl.*.CreateSamplerState.?;
        try com.check("CreateSamplerState", create(d, &desc, @ptrCast(&made)));
        return made;
    }

    pub fn dropSampler(_: *Gpu, sampler: *port.Sampler) void {
        com.release(sampler.eleven.state);
        sampler.eleven = .{};
    }

    pub fn makeLayout(_: *Gpu, _: *port.PipelineLayout) Failure!void {}

    pub fn dropLayout(_: *Gpu, _: *port.PipelineLayout) void {}

    pub fn dropSet(_: *Gpu, _: *port.Set) void {}

    pub fn makePipeline(
        g: *Gpu,
        pipeline: *port.Pipeline,
        recipe: *const port.Recipe,
    ) Failure!void {
        var own: Pipeline = .{
            .topology = try states.topologyOf(recipe.topology),
            .stride = recipe.stride,
            .based = pipeline.vertex.base_register,
        };
        errdefer own.drop(g.gpa);
        own.links = try linksOf(g.gpa, pipeline);
        const code = codeOf(pipeline.vertex, recipe.variant);
        own.vertex = @ptrCast(try g.shader(.vertex, code));
        own.pushes.set(.vertex, pipeline.vertex.push_register);
        if (pipeline.fragment) |fragment| {
            const shade = codeOf(fragment, recipe.variant);
            own.fragment = @ptrCast(try g.shader(.fragment, shade));
            own.pushes.set(.fragment, fragment.push_register);
        }
        const d = g.device;
        const v = d.lpVtbl;
        if (recipe.attributes.len > 0) {
            var room: states.Elements = undefined;
            const list = try states.elementsOf(recipe.attributes, &room);
            const count: direct.UINT = @intCast(list.len);
            const create = v.*.CreateInputLayout.?;
            const made = create(d, list.ptr, count, code.ptr, code.len, @ptrCast(&own.layout));
            try com.check("CreateInputLayout", made);
        }
        const raster = try states.rasterOf(recipe.raster, recipe.samples);
        const rastered = v.*.CreateRasterizerState.?(d, &raster, @ptrCast(&own.raster));
        try com.check("CreateRasterizerState", rastered);
        const depth = states.depthOf(recipe.depth);
        const deepened = v.*.CreateDepthStencilState.?(d, &depth, @ptrCast(&own.depth));
        try com.check("CreateDepthStencilState", deepened);
        const blend = try states.blendOf(recipe.blends);
        const blended = v.*.CreateBlendState.?(d, &blend, @ptrCast(&own.blend));
        try com.check("CreateBlendState", blended);
        pipeline.eleven = own;
    }

    pub fn dropPipeline(g: *Gpu, pipeline: *port.Pipeline) void {
        pipeline.eleven.drop(g.gpa);
    }

    fn shader(g: *Gpu, comptime stage: port.Stage, code: []const u8) Failure!*direct.IUnknown {
        g.forge.enter();
        defer g.forge.leave();
        const key = @intFromPtr(code.ptr);
        if (g.shaders.get(key)) |known| return known;
        try g.shaders.ensureUnusedCapacity(g.gpa, 1);
        const d = g.device;
        var found: ?*direct.IUnknown = null;
        const call = switch (stage) {
            .vertex => "CreateVertexShader",
            .fragment => "CreatePixelShader",
        };
        const create = @field(d.lpVtbl.*, call).?;
        try com.check(call, create(d, code.ptr, code.len, null, @ptrCast(&found)));
        g.shaders.putAssumeCapacity(key, found.?);
        return found.?;
    }

    pub fn makeStamps(g: *Gpu, stamps: *port.Stamps) Failure!void {
        const marks = try g.gpa.alloc(runs.Mark, stamps.count);
        @memset(marks, .{});
        errdefer {
            for (marks) |*mark| com.release(mark.query);
            g.gpa.free(marks);
        }
        const d = g.device;
        const desc: direct.D3D11_QUERY_DESC = .{ .Query = direct.D3D11_QUERY_TIMESTAMP };
        const create = d.lpVtbl.*.CreateQuery.?;
        for (marks) |*mark| {
            try com.check("CreateQuery", create(d, &desc, @ptrCast(&mark.query)));
        }
        stamps.eleven = .{ .marks = marks };
    }

    pub fn dropStamps(g: *Gpu, stamps: *port.Stamps) void {
        {
            g.lock.enter();
            defer g.lock.leave();
            g.run.unmark(stamps);
        }
        for (stamps.eleven.marks) |*mark| com.release(mark.query);
        g.gpa.free(stamps.eleven.marks);
        stamps.eleven = .{};
    }

    pub fn readStamps(g: *Gpu, stamps: *port.Stamps, first: u32, out: []u64) bool {
        g.lock.enter();
        defer g.lock.leave();
        const marks = stamps.eleven.marks[first..][0..out.len];
        for (marks) |*mark| if (!mark.ready) return false;
        for (out, marks) |*ns, *mark| ns.* = mark.ns;
        return true;
    }

    pub fn submit(g: *Gpu, lists: []const *port.Commands) Failure!u64 {
        g.lock.enter();
        defer g.lock.leave();
        _ = try g.reap();
        const ticket = g.sent + 1;
        const played = g.run.submit(lists, ticket);
        g.tell();
        try played;
        const c = g.context;
        const signaled = c.lpVtbl.*.Signal.?(c, g.fence, ticket);
        com.check("Signal", signaled) catch |failure| {
            if (failure == error.DeviceLost) g.lose();
            return failure;
        };
        c.lpVtbl.*.Flush.?(c);
        g.sent = ticket;
        return ticket;
    }

    pub fn reached(g: *Gpu, ticket: u64, timeout_ns: u64) Failure!bool {
        if (try g.look() >= ticket) return true;
        if (timeout_ns == 0) return false;
        const patience = feeds.milliseconds(timeout_ns);
        const f = g.fence;
        while (true) {
            const asked = f.lpVtbl.*.SetEventOnCompletion.?(f, ticket, g.event);
            try com.check("SetEventOnCompletion", asked);
            const late = direct.WaitForSingleObject(g.event, patience) != 0;
            if (try g.look() >= ticket) return true;
            if (late) return false;
        }
    }

    pub fn idle(g: *Gpu) void {
        _ = g.reached(g.sent, forever) catch false;
        g.lock.enter();
        defer g.lock.leave();
        g.run.rest();
    }

    fn look(g: *Gpu) Failure!u64 {
        g.lock.enter();
        defer g.lock.leave();
        return g.reap();
    }

    fn reap(g: *Gpu) Failure!u64 {
        if (g.lost) return error.DeviceLost;
        const f = g.fence;
        const done = f.lpVtbl.*.GetCompletedValue.?(f);
        if (done == forever) {
            g.lose();
            return error.DeviceLost;
        }
        g.run.finish(done);
        return done;
    }

    fn lose(g: *Gpu) void {
        g.lost = true;
        const d = g.device;
        const reason: u32 = @bitCast(d.lpVtbl.*.GetDeviceRemovedReason.?(d));
        log.err("the device is lost: reason 0x{x}", .{reason});
    }

    fn tell(g: *Gpu) void {
        const q = g.messages orelse return;
        const v = q.lpVtbl;
        for (0..@intCast(v.*.GetNumStoredMessages.?(q))) |at| {
            var room: [4096]u8 align(8) = undefined;
            var length: direct.SIZE_T = room.len;
            const message: *direct.D3D11_MESSAGE = @ptrCast(&room);
            if (v.*.GetMessageA.?(q, at, message, &length) < 0) continue;
            const words = message.pDescription[0..@intCast(message.DescriptionByteLength -| 1)];
            log.warn("debug layer: {s}", .{words});
        }
        v.*.ClearStoredMessages.?(q);
    }

    pub fn makeChain(g: *Gpu, chain: *port.Chain) Failure!void {
        const window = windowOf(chain.window);
        const form = formats.of(chain.images[0].format) orelse
            return com.refuse("the format of a swapchain is unknown");
        const desc: direct.DXGI_SWAP_CHAIN_DESC1 = .{
            .Width = chain.width,
            .Height = chain.height,
            .Format = form.view,
            .SampleDesc = .{ .Count = 1 },
            .BufferUsage = direct.DXGI_USAGE_RENDER_TARGET_OUTPUT,
            .BufferCount = @max(chain.count, buffers_least),
            .Scaling = direct.DXGI_SCALING_NONE,
            .SwapEffect = direct.DXGI_SWAP_EFFECT_FLIP_DISCARD,
            .AlphaMode = direct.DXGI_ALPHA_MODE_IGNORE,
            .Flags = g.swapFlags(),
        };
        const f = g.factory;
        const v = f.lpVtbl;
        var plain: ?*direct.IDXGISwapChain1 = null;
        const create = v.*.CreateSwapChainForHwnd.?;
        const device: *direct.IUnknown = @ptrCast(g.device);
        const made = create(f, device, window, &desc, null, null, @ptrCast(&plain));
        try com.check("CreateSwapChainForHwnd", made);
        defer com.release(plain);
        var own: Chain = .{};
        errdefer com.release(own.swap);
        const p = plain.?;
        const asked = p.lpVtbl.*.QueryInterface.?(p, &swap_id, @ptrCast(&own.swap));
        try com.check("QueryInterface of IDXGISwapChain3", asked);
        const keys = direct.DXGI_MWA_NO_ALT_ENTER | direct.DXGI_MWA_NO_WINDOW_CHANGES;
        _ = v.*.MakeWindowAssociation.?(f, window, keys);
        const swap = own.swap.?;
        const eased = swap.lpVtbl.*.SetMaximumFrameLatency.?(swap, latency);
        try com.check("SetMaximumFrameLatency", eased);
        own.ready = swap.lpVtbl.*.GetFrameLatencyWaitableObject.?(swap);
        errdefer _ = direct.CloseHandle(own.ready);
        try g.back(&own);
        chain.eleven = own;
    }

    pub fn resizeChain(g: *Gpu, chain: *port.Chain) Failure!void {
        const own = &chain.eleven;
        const form = formats.of(chain.images[0].format) orelse
            return com.refuse("the format of a swapchain is unknown");
        g.bare(own);
        const swap = own.swap orelse return com.refuse("a resize of a closed swapchain");
        const resized = swap.lpVtbl.*.ResizeBuffers.?(
            swap,
            @max(chain.count, buffers_least),
            chain.width,
            chain.height,
            form.view,
            g.swapFlags(),
        );
        try com.check("ResizeBuffers", resized);
        try g.back(own);
    }

    pub fn dropChain(g: *Gpu, chain: *port.Chain) void {
        const own = &chain.eleven;
        g.bare(own);
        com.release(own.swap);
        if (own.ready != null) _ = direct.CloseHandle(own.ready);
        own.* = .{};
        g.lock.enter();
        defer g.lock.leave();
        g.run.rest();
    }

    fn swapFlags(g: *const Gpu) direct.UINT {
        return if (g.tears) waitable | tearing else waitable;
    }

    fn back(g: *Gpu, own: *Chain) Failure!void {
        const swap = own.swap.?;
        const got = swap.lpVtbl.*.GetBuffer.?(swap, 0, &texture_id, @ptrCast(&own.back));
        try com.check("GetBuffer", got);
        errdefer {
            com.release(own.back);
            own.back = null;
        }
        const d = g.device;
        const create = d.lpVtbl.*.CreateRenderTargetView.?;
        const made = create(d, @ptrCast(own.back), null, @ptrCast(&own.color));
        try com.check("CreateRenderTargetView of a swapchain", made);
    }

    fn bare(g: *Gpu, own: *Chain) void {
        com.release(own.color);
        com.release(own.back);
        own.color = null;
        own.back = null;
        g.lock.enter();
        defer g.lock.leave();
        g.run.rest();
    }

    pub fn next(_: *Gpu, chain: *port.Chain) ?u32 {
        const own = &chain.eleven;
        if (chain.paced and !own.taken) {
            const waits = direct.WaitForSingleObject(own.ready, 0) == wait_timeout;
            if (waits) return null;
            own.taken = true;
        }
        return own.turn % chain.count;
    }

    pub fn show(g: *Gpu, chain: *port.Chain) port.Shown {
        g.lock.enter();
        defer g.lock.leave();
        const own = &chain.eleven;
        const swap = own.swap orelse return .lost;
        const torn = !chain.paced and g.tears;
        const flags: direct.UINT = if (torn) present_tearing else 0;
        const shown = swap.lpVtbl.*.Present.?(swap, @intFromBool(chain.paced), flags);
        g.run.bound.aimed = false;
        com.check("Present", shown) catch |failure| {
            if (failure != error.DeviceLost) return .resized;
            g.lose();
            return .lost;
        };
        own.turn +%= 1;
        own.taken = false;
        var room: direct.RECT = .{};
        const window = windowOf(chain.window);
        if (direct.GetClientRect(window, &room) == 0) return .fine;
        const wide: u32 = @intCast(room.right - room.left);
        const high: u32 = @intCast(room.bottom - room.top);
        const same = wide == chain.width and high == chain.height;
        return if (same or wide == 0 or high == 0) .fine else .resized;
    }
};

fn choose(factory: *direct.IDXGIFactory6, make: MakeDevice) Failure!Card {
    const debug = std.c.getenv("ZUI_DIRECT_DEBUG") != null;
    const v = factory.lpVtbl;
    const fastest = direct.DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE;
    var index: direct.UINT = 0;
    while (true) : (index += 1) {
        var adapter: ?*direct.IDXGIAdapter1 = null;
        const list = v.*.EnumAdapterByGpuPreference.?;
        const found = list(factory, index, fastest, &adapter_id, @ptrCast(&adapter));
        if (found < 0) return com.refuse("no adapter has Direct3D 11.4 on feature level 11_0");
        const one = adapter orelse continue;
        defer com.release(one);
        var desc: direct.DXGI_ADAPTER_DESC1 = .{};
        const known = one.lpVtbl.*.GetDesc1.?(one, &desc) >= 0;
        if (!known or desc.Flags & direct.DXGI_ADAPTER_FLAG_SOFTWARE != 0) continue;
        const about = aboutOf(&desc);
        return cardOf(one, make, debug, about) catch |failure| {
            const name = std.mem.sliceTo(&about.name, 0);
            log.warn("adapter {s} skipped: {t}", .{ name, failure });
            continue;
        };
    }
}

fn cardOf(
    adapter: *direct.IDXGIAdapter1,
    make: MakeDevice,
    debug: bool,
    about: port.Limits,
) Failure!Card {
    const kind = direct.D3D_DRIVER_TYPE_UNKNOWN;
    const version = direct.D3D11_SDK_VERSION;
    const levels = [_]direct.D3D_FEATURE_LEVEL{
        direct.D3D_FEATURE_LEVEL_11_1,
        direct.D3D_FEATURE_LEVEL_11_0,
    };
    var device: ?*direct.ID3D11Device = null;
    var context: ?*direct.ID3D11DeviceContext = null;
    const plain: *direct.IDXGIAdapter = @ptrCast(adapter);
    const layers: [2]direct.UINT = .{ if (debug) direct.D3D11_CREATE_DEVICE_DEBUG else 0, 0 };
    var made: direct.HRESULT = 0;
    for (layers) |flags| {
        made = make(
            plain,
            kind,
            null,
            flags,
            &levels,
            levels.len,
            version,
            @ptrCast(&device),
            null,
            @ptrCast(&context),
        );
        if (made >= 0 or flags == 0) break;
        com.note("the debug layer is not installed");
    }
    try com.check("D3D11CreateDevice", made);
    const d = device.?;
    defer com.release(d);
    const c = context.?;
    defer com.release(c);
    var new_device: ?com.Device = null;
    const newer = d.lpVtbl.*.QueryInterface.?(d, &device_id, @ptrCast(&new_device));
    try com.check("QueryInterface of ID3D11Device5", newer);
    errdefer com.release(new_device);
    var new_context: ?com.Context = null;
    const also = c.lpVtbl.*.QueryInterface.?(c, &context_id, @ptrCast(&new_context));
    try com.check("QueryInterface of ID3D11DeviceContext4", also);
    errdefer com.release(new_context);
    var options: direct.D3D11_FEATURE_DATA_D3D11_OPTIONS = .{};
    const told = d.lpVtbl.*.CheckFeatureSupport.?(
        d,
        direct.D3D11_FEATURE_D3D11_OPTIONS,
        &options,
        @sizeOf(@TypeOf(options)),
    );
    try com.check("CheckFeatureSupport", told);
    const shifts = options.ConstantBufferOffsetting != 0 and
        options.MapNoOverwriteOnDynamicConstantBuffer != 0;
    if (!shifts) return com.refuse("the driver has no offsets in constant buffers");
    if (options.ClearView == 0) return com.refuse("the driver has no ClearView");
    var messages: ?*direct.ID3D11InfoQueue = null;
    if (debug) _ = d.lpVtbl.*.QueryInterface.?(d, &messages_id, @ptrCast(&messages));
    return .{
        .device = new_device.?,
        .context = new_context.?,
        .messages = messages,
        .about = about,
    };
}

fn aboutOf(desc: *const direct.DXGI_ADAPTER_DESC1) port.Limits {
    var about: port.Limits = .{
        .vendor = desc.VendorId,
        .device = desc.DeviceId,
        .device_bytes = desc.DedicatedVideoMemory,
        .shared_bytes = desc.SharedSystemMemory,
        .image_side = direct.D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION,
    };
    const wide: *const [name_most]u16 = @ptrCast(&desc.Description);
    var room: [name_most * 3]u8 = undefined;
    const length = std.unicode.wtf16LeToWtf8(&room, std.mem.sliceTo(wide, 0));
    const kept = @min(length, about.name.len - 1);
    @memcpy(about.name[0..kept], room[0..kept]);
    return about;
}

fn tearsIn(factory: *direct.IDXGIFactory6) bool {
    var allowed: direct.WINBOOL = 0;
    const check = factory.lpVtbl.*.CheckFeatureSupport.?;
    const feature = direct.DXGI_FEATURE_PRESENT_ALLOW_TEARING;
    const known = check(factory, feature, &allowed, @sizeOf(direct.WINBOOL)) >= 0;
    return known and allowed != 0;
}

fn codeOf(program: *const port.Program, variant: u32) []const u8 {
    const at = if (variant < program.variants.len) variant else 0;
    return program.variants[at];
}

pub fn isDynamic(kind: vk.VkDescriptorType) bool {
    return kind == vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC or
        kind == vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
}

pub fn isUniform(kind: vk.VkDescriptorType) bool {
    return kind == vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC or
        kind == vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
}

fn turnOf(layout: *const port.SetLayout, binding: u8) ?u8 {
    const own = layout.slots[binding] orelse return null;
    if (!isDynamic(own.kind)) return null;
    var turn: u8 = 0;
    for (layout.slots[0..binding]) |slot| {
        const before = slot orelse continue;
        if (isDynamic(before.kind)) turn += @intCast(before.count);
    }
    return turn;
}

fn linksOf(gpa: Allocator, pipeline: *const port.Pipeline) Failure![]const Link {
    var list: std.ArrayList(Link) = .empty;
    errdefer list.deinit(gpa);
    for ([_]?*const port.Program{ pipeline.vertex, pipeline.fragment }) |given| {
        const program = given orelse continue;
        for (program.bindings) |*one| {
            const layout = pipeline.layout.sets[one.set];
            const slot = if (layout) |form| form.slots[one.binding] else null;
            const known = slot orelse return lacks(program, one);
            const most: u32 = switch (one.class) {
                .texture, .bytes => runs.views_most,
                .sampler => runs.samplers_most,
                .constants => runs.constants_most,
            };
            if (@as(u32, one.register) + one.count > most) return lacks(program, one);
            const first_turn = turnOf(layout.?, one.binding);
            for (0..@min(one.count, known.count)) |index| {
                const n: u8 = @intCast(index);
                try list.append(gpa, .{
                    .stage = program.stage,
                    .class = one.class,
                    .register = one.register + n,
                    .set = one.set,
                    .held = known.first + n,
                    .turn = if (first_turn) |turn| turn + n else null,
                });
            }
        }
    }
    return try list.toOwnedSlice(gpa);
}

fn lacks(program: *const port.Program, one: *const port.Binding) error{Unsupported} {
    const values = .{ program.name, one.set, one.binding, one.register };
    log.err("{s}: set {d} binding {d} register {d} has no place in the layout", values);
    return error.Unsupported;
}

const testing = std.testing;

test "a pipeline links each register to its place in the set and to its dynamic offset" {
    var form: port.SetLayout = .{ .held = 5, .dynamic = 2 };
    form.slots[0] = .{
        .kind = vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC,
        .first = 0,
        .count = 1,
    };
    form.slots[2] = .{
        .kind = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC,
        .first = 1,
        .count = 1,
    };
    form.slots[3] = .{
        .kind = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
        .first = 2,
        .count = 3,
    };
    var layout: port.PipelineLayout = .{};
    layout.sets[1] = &form;
    const vertex: port.Program = .{
        .name = "a.vert",
        .stage = .vertex,
        .source = 0,
        .variants = &.{"code"},
        .bindings = &.{
            .{ .class = .bytes, .set = 1, .binding = 2, .register = 7 },
            .{ .class = .texture, .set = 1, .binding = 3, .count = 3, .register = 4 },
        },
    };
    var pipeline: port.Pipeline = .{ .layout = &layout, .vertex = &vertex, .fragment = null };
    const links = try linksOf(testing.allocator, &pipeline);
    defer testing.allocator.free(links);
    try testing.expectEqual(4, links.len);
    try testing.expectEqual(1, links[0].held);
    try testing.expectEqual(1, links[0].turn.?);
    for (links[1..], 0..) |*link, n| {
        try testing.expectEqual(4 + n, link.register);
        try testing.expectEqual(2 + n, link.held);
        try testing.expectEqual(null, link.turn);
    }
    layout.sets[1] = null;
    try testing.expectError(error.Unsupported, linksOf(testing.allocator, &pipeline));
}

test {
    _ = feeds;
    _ = states;
    _ = runs;
}
