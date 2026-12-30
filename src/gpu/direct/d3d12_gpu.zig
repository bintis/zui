// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const port = @import("port.zig");
const formats = @import("formats.zig");
const programs = @import("programs.zig");
const com = @import("d3d12_com.zig");
const memory = @import("d3d12_memory.zig");
const pipelines = @import("d3d12_pipeline.zig");
const state = @import("d3d12_state.zig");
const system = @import("../window_system.zig");
const Turn = @import("d3d12_turn.zig").Turn;

const d = com.d;
const log = std.log.scoped(.direct);
const Allocator = std.mem.Allocator;
const Room = memory.Room;
const Place = d.D3D12_CPU_DESCRIPTOR_HANDLE;
const Serialize = @typeInfo(d.PFN_D3D12_SERIALIZE_ROOT_SIGNATURE).optional.child;
const MakeDevice = @typeInfo(d.PFN_D3D12_CREATE_DEVICE).optional.child;
const GetDebug = @typeInfo(d.PFN_D3D12_GET_DEBUG_INTERFACE).optional.child;
const MakeFactory = *const fn (d.UINT, *const d.IID, *?*anyopaque) callconv(.c) d.HRESULT;
const adapters_most = 16;
const letters_most = 80;
const views_most = 1 << 16;
const targets_most = 4096;
const depths_most = 1024;
const scratch_place = 0;
const forever = std.math.maxInt(u64);
const endless = 0xffffffff;
const debug_factory = 1;
const plain_mapping = 0x1688;
const render_target_output = 0x20;
const present_tearing = 0x200;
const keep_window = 1 | 2;
const waitable = d.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
const clear_messages = [_]d.D3D12_MESSAGE_ID{ 820, 821 };

pub const Host = struct { room: Room = .{} };
pub const Buffer = struct { room: Room = .{} };
pub const Image = struct { resource: ?*d.ID3D12Resource = null, parts: state.Parts = .{} };
pub const View = struct { target: ?u32 = null, depths: [2]?u32 = @splat(null) };
pub const Sampler = struct { id: u16 = 0 };
pub const PipelineLayout = struct {};
pub const Pipeline = pipelines.Made;

pub const Set = struct {
    place: ?u32 = null,
    samplers: ?u32 = null,
    writes: u32 = 0,
    ready: bool = false,
};

pub const Stamps = struct {
    heap: ?*d.ID3D12QueryHeap = null,
    room: Room = .{},
    values: []const u64 = &.{},
    tickets: []u64 = &.{},
};

pub const Chain = struct {
    chain: ?*d.IDXGISwapChain3 = null,
    gate: d.HANDLE = null,
    ready: bool = false,
    held: u32 = 0,
};

pub const Lines = struct { bytes: []u8, pitch: u32 };
pub const Wait = struct { ticket: u64, from: Lines, to: Lines, bytes: u32, count: u32 };
const Loan = struct { ticket: u64, place: u32 };
const Recorder = struct { ticket: u64, allocator: *d.ID3D12CommandAllocator };
const Card = struct { device: *d.ID3D12Device, facts: port.Limits };

pub const Gpu = struct {
    gpa: Allocator,
    base: system.Library,
    dxgi: system.Library,
    factory: *d.IDXGIFactory4,
    device: *d.ID3D12Device,
    queue: *d.ID3D12CommandQueue,
    fence: *d.ID3D12Fence,
    event: *anyopaque,
    list: *d.ID3D12GraphicsCommandList1,
    serialize: Serialize,
    messages: ?*d.ID3D12InfoQueue,
    facts: port.Limits,
    tearing: bool,
    views: memory.Heap,
    samplers: memory.Samplers,
    targets: memory.Heap,
    depths: memory.Heap,
    uploads: memory.Ring = .{ .kind = .upload },
    returns: memory.Ring = .{ .kind = .returned },
    recorders: std.ArrayList(Recorder) = .empty,
    waits: std.ArrayList(Wait) = .empty,
    loans: std.ArrayList(Loan) = .empty,
    roots: std.ArrayList(*pipelines.Root) = .empty,
    tools: pipelines.Tools = .{},
    blit_samplers: [2]?u32 = @splat(null),
    sent: u64 = 0,
    ended: u64 = 0,
    moved: u64 = 0,

    pub fn open(gpa: Allocator) port.Failure!*Gpu {
        programs.addOwn() catch |failure| {
            log.err("the pack of the back end is not read: {t}", .{failure});
            return error.Unsupported;
        };
        var base = system.Library.open("d3d12.dll") catch return missing("d3d12.dll");
        errdefer base.close();
        var dxgi = system.Library.open("dxgi.dll") catch return missing("dxgi.dll");
        errdefer dxgi.close();
        const make_device = base.lookup(MakeDevice, "D3D12CreateDevice") orelse
            return missing("D3D12CreateDevice");
        const serialize = base.lookup(Serialize, "D3D12SerializeRootSignature") orelse
            return missing("D3D12SerializeRootSignature");
        const make_factory = dxgi.lookup(MakeFactory, "CreateDXGIFactory2") orelse
            return missing("CreateDXGIFactory2");
        const debug = std.c.getenv("ZUI_DIRECT_DEBUG") != null and turnDebugOn(&base);
        const factory = try openFactory(make_factory, debug);
        errdefer com.give(factory);
        const card = try openCard(factory, make_device);
        const device = card.device;
        errdefer com.give(device);
        const messages = if (debug) com.query(d.ID3D12InfoQueue, device) else null;
        errdefer com.drop(messages);
        if (messages) |queue| quiet(queue);
        const queue = try openQueue(device);
        errdefer com.give(queue);
        const fence = try openFence(device);
        errdefer com.give(fence);
        const event = d.CreateEventW(null, 0, 0, null) orelse return missing("an event");
        errdefer _ = d.CloseHandle(event);
        const first = try openAllocator(device);
        errdefer com.give(first);
        const list = try openList(device, first);
        errdefer com.give(list);
        var views: memory.Heap = try .open(device, heaps.views, views_most, true);
        errdefer views.close(gpa);
        var samplers: memory.Samplers = try .open(device);
        errdefer samplers.close(gpa);
        var targets: memory.Heap = try .open(device, heaps.targets, targets_most, false);
        errdefer targets.close(gpa);
        targets.places.used = scratch_place + 1;
        var depths: memory.Heap = try .open(device, heaps.depths, depths_most, false);
        errdefer depths.close(gpa);
        const g = try gpa.create(Gpu);
        errdefer gpa.destroy(g);
        g.* = .{
            .gpa = gpa,
            .base = base,
            .dxgi = dxgi,
            .factory = factory,
            .device = device,
            .queue = queue,
            .fence = fence,
            .event = event,
            .list = list,
            .serialize = serialize,
            .messages = messages,
            .facts = card.facts,
            .tearing = tears(factory),
            .views = views,
            .samplers = samplers,
            .targets = targets,
            .depths = depths,
        };
        try g.recorders.append(gpa, .{ .ticket = 0, .allocator = first });
        g.facts.tick_ns = tickOf(queue);
        return g;
    }

    pub fn close(g: *Gpu) void {
        const gpa = g.gpa;
        g.idle();
        g.tools.close(g);
        for (g.roots.items) |root| {
            com.give(root.signature);
            gpa.destroy(root);
        }
        g.roots.deinit(gpa);
        g.uploads.close(gpa);
        g.returns.close(gpa);
        g.waits.deinit(gpa);
        g.loans.deinit(gpa);
        g.views.close(gpa);
        g.samplers.close(gpa);
        g.targets.close(gpa);
        g.depths.close(gpa);
        com.give(g.list);
        for (g.recorders.items) |recorder| com.give(recorder.allocator);
        g.recorders.deinit(gpa);
        _ = d.CloseHandle(g.event);
        com.give(g.fence);
        com.give(g.queue);
        g.tell();
        com.drop(g.messages);
        com.give(g.device);
        com.give(g.factory);
        g.dxgi.close();
        g.base.close();
        gpa.destroy(g);
    }

    pub fn limits(g: *Gpu) port.Limits {
        return g.facts;
    }

    pub fn offer(g: *Gpu, format: vk.VkFormat) port.Offer {
        const form = formats.of(format) orelse return .{};
        const deep = form.depth != 0;
        const seen = g.supportOf(form.view);
        const drawn = if (deep) g.supportOf(form.depth) else seen;
        const color = form.paints() and seen & d.D3D12_FORMAT_SUPPORT1_RENDER_TARGET != 0;
        const depth = deep and drawn & d.D3D12_FORMAT_SUPPORT1_DEPTH_STENCIL != 0;
        var samples: u32 = 1;
        if (color or depth) for ([_]u32{ 2, 4, 8 }) |count| {
            if (g.multiplies(if (deep) form.depth else form.view, count)) samples |= count;
        };
        const read = d.D3D12_FORMAT_SUPPORT1_SHADER_LOAD | d.D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE;
        return .{
            .sampled = seen & read != 0,
            .linear = seen & d.D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE != 0,
            .color = color,
            .blend = color and seen & d.D3D12_FORMAT_SUPPORT1_BLENDABLE != 0,
            .depth = depth,
            .vertex = seen & d.D3D12_FORMAT_SUPPORT1_IA_VERTEX_BUFFER != 0,
            .samples = samples,
        };
    }

    fn supportOf(g: *Gpu, format: u32) u32 {
        var data: d.D3D12_FEATURE_DATA_FORMAT_SUPPORT = .{ .Format = format };
        const known = g.ask(d.D3D12_FEATURE_FORMAT_SUPPORT, &data);
        return if (known) data.Support1 else 0;
    }

    fn multiplies(g: *Gpu, format: u32, count: u32) bool {
        var data: d.D3D12_FEATURE_DATA_MULTISAMPLE_QUALITY_LEVELS = .{
            .Format = format,
            .SampleCount = count,
        };
        const known = g.ask(d.D3D12_FEATURE_MULTISAMPLE_QUALITY_LEVELS, &data);
        return known and data.NumQualityLevels > 0;
    }

    fn ask(g: *Gpu, feature: d.D3D12_FEATURE, data: anytype) bool {
        const size = @sizeOf(@TypeOf(data.*));
        const call = g.device.lpVtbl.*.CheckFeatureSupport.?;
        return call(g.device, feature, data, size) >= 0;
    }

    pub fn makeHost(g: *Gpu, host: *port.Host, size: u64) port.Failure!void {
        var room: Room = try .make(g.device, if (host.read_back) .shared else .upload, size);
        errdefer room.drop();
        host.bytes = try room.map(@intCast(size));
        host.twelve = .{ .room = room };
    }

    pub fn dropHost(_: *Gpu, host: *port.Host) void {
        host.twelve.room.drop();
    }

    pub fn makeBuffer(g: *Gpu, buffer: *port.Buffer) port.Failure!void {
        if (buffer.host != null) return;
        const size = std.mem.alignForward(u64, buffer.size, 256);
        buffer.twelve = .{ .room = try .make(g.device, .local, size) };
    }

    pub fn dropBuffer(_: *Gpu, buffer: *port.Buffer) void {
        buffer.twelve.room.drop();
    }

    pub fn makeImage(g: *Gpu, image: *port.Image) port.Failure!void {
        const form = formats.of(image.format) orelse {
            com.once("an image has an unknown format");
            return error.Unsupported;
        };
        const deep = form.depth != 0;
        const target = image.usage & vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT != 0;
        const filled = image.usage & vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT != 0;
        const painted = form.paints() and (target or filled);
        const desc: d.D3D12_RESOURCE_DESC = .{
            .Dimension = d.D3D12_RESOURCE_DIMENSION_TEXTURE2D,
            .Width = image.width,
            .Height = image.height,
            .DepthOrArraySize = @intCast(image.layers),
            .MipLevels = @intCast(image.levels),
            .Format = form.resource,
            .SampleDesc = .{ .Count = image.samples },
            .Flags = if (deep)
                d.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL
            else if (painted)
                d.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET
            else
                d.D3D12_RESOURCE_FLAG_NONE,
        };
        const heap: d.D3D12_HEAP_PROPERTIES = .{ .Type = d.D3D12_HEAP_TYPE_DEFAULT };
        const cleared: d.D3D12_CLEAR_VALUE = .{
            .Format = if (deep) form.depth else form.view,
            .unnamed_0 = if (deep)
                .{ .DepthStencil = .{ .Depth = 1 } }
            else
                .{ .Color = @splat(0) },
        };
        var found: ?*anyopaque = null;
        const result = g.device.lpVtbl.*.CreateCommittedResource.?(
            g.device,
            &heap,
            d.D3D12_HEAP_FLAG_NONE,
            &desc,
            d.D3D12_RESOURCE_STATE_COMMON,
            if (deep or (painted and target)) &cleared else null,
            com.idOf(d.ID3D12Resource),
            &found,
        );
        const what = "CreateCommittedResource of an image";
        image.twelve = .{ .resource = try com.got(d.ID3D12Resource, what, result, found) };
    }

    pub fn dropImage(g: *Gpu, image: *port.Image) void {
        com.drop(image.twelve.resource);
        image.twelve.parts.drop(g.gpa);
        image.twelve = .{};
    }

    pub fn makeView(_: *Gpu, _: *port.View) port.Failure!void {}

    pub fn dropView(g: *Gpu, view: *port.View) void {
        const own = &view.twelve;
        if (own.target) |place| g.targets.places.give(g.gpa, place, 1);
        for (own.depths) |given| if (given) |place| g.depths.places.give(g.gpa, place, 1);
        own.* = .{};
    }

    pub fn makeSampler(g: *Gpu, sampler: *port.Sampler) port.Failure!void {
        sampler.twelve = .{ .id = try g.samplers.admit(g.gpa, samplerOf(&sampler.info)) };
    }

    pub fn dropSampler(_: *Gpu, _: *port.Sampler) void {}

    pub fn makeLayout(_: *Gpu, _: *port.PipelineLayout) port.Failure!void {}

    pub fn dropLayout(_: *Gpu, _: *port.PipelineLayout) void {}

    pub fn makePipeline(
        g: *Gpu,
        pipeline: *port.Pipeline,
        recipe: *const port.Recipe,
    ) port.Failure!void {
        return pipelines.make(g, pipeline, recipe);
    }

    pub fn dropPipeline(_: *Gpu, pipeline: *port.Pipeline) void {
        com.drop(pipeline.twelve.state);
        pipeline.twelve = .{};
    }

    pub fn dropSet(g: *Gpu, set: *port.Set) void {
        if (set.twelve.place) |place| g.views.places.give(g.gpa, place, set.layout.held);
        set.twelve = .{};
    }

    pub fn makeStamps(g: *Gpu, stamps: *port.Stamps) port.Failure!void {
        const desc: d.D3D12_QUERY_HEAP_DESC = .{
            .Type = d.D3D12_QUERY_HEAP_TYPE_TIMESTAMP,
            .Count = stamps.count,
        };
        var found: ?*anyopaque = null;
        const id = com.idOf(d.ID3D12QueryHeap);
        const result = g.device.lpVtbl.*.CreateQueryHeap.?(g.device, &desc, id, &found);
        const heap = try com.got(d.ID3D12QueryHeap, "CreateQueryHeap", result, found);
        errdefer com.give(heap);
        const size = stamps.count * @sizeOf(u64);
        var room: Room = try .make(g.device, .returned, size);
        errdefer room.drop();
        const bytes = try room.map(size);
        const tickets = try g.gpa.alloc(u64, stamps.count);
        @memset(tickets, 0);
        const values: [*]const u64 = @ptrCast(bytes.ptr);
        stamps.twelve = .{
            .heap = heap,
            .room = room,
            .values = values[0..stamps.count],
            .tickets = tickets,
        };
    }

    pub fn dropStamps(g: *Gpu, stamps: *port.Stamps) void {
        const own = &stamps.twelve;
        com.drop(own.heap);
        own.room.drop();
        g.gpa.free(own.tickets);
        own.* = .{};
    }

    pub fn readStamps(g: *Gpu, stamps: *port.Stamps, first: u32, out: []u64) bool {
        const own = &stamps.twelve;
        g.refresh() catch return false;
        for (own.tickets[first..][0..out.len]) |ticket| {
            if (ticket == 0 or ticket > g.ended) return false;
        }
        @memcpy(out, own.values[first..][0..out.len]);
        return true;
    }

    pub fn submit(g: *Gpu, lists: []const *port.Commands) port.Failure!u64 {
        try g.refresh();
        g.collect();
        const ticket = g.sent + 1;
        const recorder = try g.spareRecorder();
        const allocator = recorder.allocator;
        const list = g.list;
        const calls = list.lpVtbl;
        try com.check("Reset of an allocator", allocator.lpVtbl.*.Reset.?(allocator));
        try com.check("Reset of a list", calls.*.Reset.?(list, allocator, null));
        const seen = [_][*c]d.ID3D12DescriptorHeap{ g.views.heap, g.samplers.heap.heap };
        calls.*.SetDescriptorHeaps.?(list, seen.len, &seen);
        var turn: Turn = .{ .g = g, .list = list, .ticket = ticket };
        for (lists) |commands| turn.run(commands);
        turn.close();
        const closed = calls.*.Close.?(list);
        g.tell();
        try com.check("Close of a list", closed);
        const given = [_][*c]d.ID3D12CommandList{@ptrCast(list)};
        const queue = g.queue;
        queue.lpVtbl.*.ExecuteCommandLists.?(queue, given.len, &given);
        recorder.ticket = ticket;
        try g.signal();
        return ticket;
    }

    fn signal(g: *Gpu) port.Failure!void {
        g.sent += 1;
        const queue = g.queue;
        try com.check("Signal", queue.lpVtbl.*.Signal.?(queue, g.fence, g.sent));
    }

    fn spareRecorder(g: *Gpu) port.Failure!*Recorder {
        for (g.recorders.items) |*recorder| if (recorder.ticket <= g.ended) return recorder;
        try g.recorders.ensureUnusedCapacity(g.gpa, 1);
        const allocator = try openAllocator(g.device);
        g.recorders.appendAssumeCapacity(.{ .ticket = 0, .allocator = allocator });
        return &g.recorders.items[g.recorders.items.len - 1];
    }

    fn refresh(g: *Gpu) port.Failure!void {
        const now = g.fence.lpVtbl.*.GetCompletedValue.?(g.fence);
        if (now == forever) {
            const reason = g.device.lpVtbl.*.GetDeviceRemovedReason.?(g.device);
            g.tell();
            try com.check("the device", reason);
            return error.DeviceLost;
        }
        if (now <= g.ended) return;
        g.ended = now;
        var kept: usize = 0;
        for (g.waits.items) |wait| {
            if (wait.ticket <= now) {
                copyRows(wait.to, wait.from, wait.bytes, wait.count);
            } else {
                g.waits.items[kept] = wait;
                kept += 1;
            }
        }
        g.waits.shrinkRetainingCapacity(kept);
    }

    fn collect(g: *Gpu) void {
        g.uploads.trim(g.ended);
        g.returns.trim(g.ended);
        var at: usize = 0;
        while (at < g.loans.items.len) {
            const loan = g.loans.items[at];
            if (loan.ticket > g.ended) {
                at += 1;
                continue;
            }
            g.views.places.give(g.gpa, loan.place, 1);
            _ = g.loans.swapRemove(at);
        }
    }

    pub fn reached(g: *Gpu, ticket: u64, timeout_ns: u64) port.Failure!bool {
        if (ticket <= g.ended) return true;
        try g.refresh();
        if (ticket <= g.ended) return true;
        if (timeout_ns == 0) return false;
        const set = g.fence.lpVtbl.*.SetEventOnCompletion.?(g.fence, ticket, g.event);
        try com.check("SetEventOnCompletion", set);
        const wanted = timeout_ns / std.time.ns_per_ms + 1;
        const wait_ms: d.DWORD = @intCast(@min(wanted, endless));
        while (true) {
            const woke = d.WaitForSingleObject(g.event, wait_ms) == 0;
            try g.refresh();
            if (ticket <= g.ended) return true;
            if (!woke) return false;
        }
    }

    pub fn idle(g: *Gpu) void {
        g.signal() catch return;
        _ = g.reached(g.sent, forever) catch return;
        g.collect();
    }

    pub fn makeChain(g: *Gpu, chain: *port.Chain) port.Failure!void {
        const own = &chain.twelve;
        const form = formats.of(chain.images[0].format) orelse return error.Unsupported;
        const desc: d.DXGI_SWAP_CHAIN_DESC1 = .{
            .Width = chain.width,
            .Height = chain.height,
            .Format = form.view,
            .SampleDesc = .{ .Count = 1 },
            .BufferUsage = render_target_output,
            .BufferCount = chain.count,
            .Scaling = d.DXGI_SCALING_NONE,
            .SwapEffect = d.DXGI_SWAP_EFFECT_FLIP_DISCARD,
            .AlphaMode = d.DXGI_ALPHA_MODE_IGNORE,
            .Flags = g.chainFlags(),
        };
        const factory = g.factory;
        const window = com.windowOf(chain.window);
        var plain: [*c]d.IDXGISwapChain1 = null;
        const made = factory.lpVtbl.*.CreateSwapChainForHwnd.?(
            factory,
            @ptrCast(g.queue),
            window,
            &desc,
            null,
            null,
            &plain,
        );
        try com.check("CreateSwapChainForHwnd", made);
        const first: *d.IDXGISwapChain1 = plain;
        defer com.give(first);
        _ = factory.lpVtbl.*.MakeWindowAssociation.?(factory, window, keep_window);
        const link = com.query(d.IDXGISwapChain3, first) orelse return missing("IDXGISwapChain3");
        const calls = link.lpVtbl;
        const latency = calls.*.SetMaximumFrameLatency.?(link, @max(1, chain.count - 1));
        com.check("SetMaximumFrameLatency", latency) catch {};
        own.* = .{ .chain = link, .gate = calls.*.GetFrameLatencyWaitableObject.?(link) };
        errdefer g.dropChain(chain);
        try takeBuffers(chain);
    }

    pub fn resizeChain(g: *Gpu, chain: *port.Chain) port.Failure!void {
        const link = chain.twelve.chain orelse return error.Unsupported;
        const form = formats.of(chain.images[0].format) orelse return error.Unsupported;
        g.leaveBuffers(chain);
        const resized = link.lpVtbl.*.ResizeBuffers.?(
            link,
            chain.count,
            chain.width,
            chain.height,
            form.view,
            g.chainFlags(),
        );
        try com.check("ResizeBuffers", resized);
        try takeBuffers(chain);
    }

    pub fn dropChain(g: *Gpu, chain: *port.Chain) void {
        const own = &chain.twelve;
        g.idle();
        g.leaveBuffers(chain);
        if (own.gate) |gate| _ = d.CloseHandle(gate);
        com.drop(own.chain);
        own.* = .{};
    }

    fn chainFlags(g: *const Gpu) d.UINT {
        const tearing = d.DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING;
        return if (g.tearing) waitable | tearing else waitable;
    }

    fn takeBuffers(chain: *port.Chain) port.Failure!void {
        const own = &chain.twelve;
        const link = own.chain.?;
        for (chain.images[0..chain.count], 0..) |*image, n| {
            var found: ?*anyopaque = null;
            const id = com.idOf(d.ID3D12Resource);
            const result = link.lpVtbl.*.GetBuffer.?(link, @intCast(n), id, &found);
            const made = try com.got(d.ID3D12Resource, "GetBuffer", result, found);
            image.twelve = .{ .resource = made };
            own.held += 1;
        }
    }

    fn leaveBuffers(g: *Gpu, chain: *port.Chain) void {
        for (chain.images[0..chain.twelve.held]) |*image| g.dropImage(image);
        chain.twelve.held = 0;
    }

    pub fn next(_: *Gpu, chain: *port.Chain) ?u32 {
        const own = &chain.twelve;
        const link = own.chain orelse return null;
        if (!own.ready) {
            if (own.gate) |gate| if (d.WaitForSingleObject(gate, 0) != 0) return null;
            own.ready = true;
        }
        return link.lpVtbl.*.GetCurrentBackBufferIndex.?(link);
    }

    pub fn show(g: *Gpu, chain: *port.Chain) port.Shown {
        const own = &chain.twelve;
        const link = own.chain orelse return .lost;
        const torn = !chain.paced and g.tearing;
        const flags: d.UINT = if (torn) present_tearing else 0;
        const result = link.lpVtbl.*.Present.?(link, @intFromBool(chain.paced), flags);
        own.ready = result < 0;
        com.check("Present", result) catch |failure| {
            g.tell();
            return if (failure == error.DeviceLost) .lost else .resized;
        };
        return .fine;
    }

    pub fn prepare(g: *Gpu, set: *port.Set) bool {
        const own = &set.twelve;
        if (own.ready and own.writes == set.writes) return true;
        const count = set.layout.held;
        if (count > state.Places.most) {
            com.once("a descriptor set holds too many resources");
            return false;
        }
        const known = for (set.held) |held| {
            if (held == .texture) break held.texture.sampler.twelve.id;
        } else null;
        if (known) |usual| {
            const place = own.place orelse g.views.places.take(count) orelse {
                com.once("the descriptor heap is full");
                return false;
            };
            own.place = place;
            var ids: [state.Places.most]u16 = undefined;
            for (set.held, ids[0..count], place..) |*held, *id, at| {
                const to = g.views.at(@intCast(at));
                switch (held.*) {
                    .texture => |one| {
                        g.describe(one.view, to);
                        id.* = one.sampler.twelve.id;
                    },
                    .none, .buffer => {
                        g.blank(to);
                        id.* = usual;
                    },
                }
            }
            own.samplers = g.samplers.table(g.device, ids[0..count]) orelse {
                com.once("the sampler heap is full");
                return false;
            };
        }
        own.writes = set.writes;
        own.ready = true;
        return true;
    }

    fn blank(g: *Gpu, to: Place) void {
        const desc: d.D3D12_SHADER_RESOURCE_VIEW_DESC = .{
            .Format = (comptime formats.of(vk.VK_FORMAT_R8G8B8A8_UNORM).?).view,
            .ViewDimension = d.D3D12_SRV_DIMENSION_TEXTURE2D,
            .Shader4ComponentMapping = plain_mapping,
            .unnamed_0 = .{ .Texture2D = .{ .MipLevels = 1 } },
        };
        g.device.lpVtbl.*.CreateShaderResourceView.?(g.device, null, &desc, to);
    }

    pub fn describe(g: *Gpu, view: *const port.View, to: Place) void {
        const image = view.image;
        const form = formats.of(view.format) orelse return;
        var desc: d.D3D12_SHADER_RESOURCE_VIEW_DESC = .{
            .Format = form.view,
            .Shader4ComponentMapping = plain_mapping,
        };
        if (image.samples > 1) {
            desc.ViewDimension = d.D3D12_SRV_DIMENSION_TEXTURE2DMS;
        } else if (view.array or view.layer != 0) {
            desc.ViewDimension = d.D3D12_SRV_DIMENSION_TEXTURE2DARRAY;
            desc.unnamed_0 = .{ .Texture2DArray = .{
                .MostDetailedMip = view.level,
                .MipLevels = view.levels,
                .FirstArraySlice = view.layer,
                .ArraySize = view.layers,
            } };
        } else {
            desc.ViewDimension = d.D3D12_SRV_DIMENSION_TEXTURE2D;
            desc.unnamed_0 = .{ .Texture2D = .{
                .MostDetailedMip = view.level,
                .MipLevels = view.levels,
            } };
        }
        const resource = image.twelve.resource;
        g.device.lpVtbl.*.CreateShaderResourceView.?(g.device, resource, &desc, to);
    }

    pub fn targetOf(g: *Gpu, view: *port.View) ?Place {
        const own = &view.twelve;
        const place = own.target orelse {
            const made = g.targets.places.take(1) orelse {
                com.once("the heap of render targets is full");
                return null;
            };
            own.target = made;
            const to = g.targets.at(made);
            g.aim(view.image, view.format, view.level, .{ view.layer, view.layers }, to);
            return to;
        };
        return g.targets.at(place);
    }

    pub fn scratch(g: *Gpu, image: *const port.Image, span: state.Span) Place {
        const to = g.targets.at(scratch_place);
        g.aim(image, image.format, span.level, .{ span.layer, span.layers }, to);
        return to;
    }

    fn aim(
        g: *Gpu,
        image: *const port.Image,
        format: vk.VkFormat,
        level: u32,
        layers: [2]u32,
        to: Place,
    ) void {
        const form = formats.of(format) orelse return;
        var desc: d.D3D12_RENDER_TARGET_VIEW_DESC = .{ .Format = form.view };
        if (image.samples > 1) {
            desc.ViewDimension = d.D3D12_RTV_DIMENSION_TEXTURE2DMS;
        } else if (image.layers > 1) {
            desc.ViewDimension = d.D3D12_RTV_DIMENSION_TEXTURE2DARRAY;
            desc.unnamed_0 = .{ .Texture2DArray = .{
                .MipSlice = level,
                .FirstArraySlice = layers[0],
                .ArraySize = layers[1],
            } };
        } else {
            desc.ViewDimension = d.D3D12_RTV_DIMENSION_TEXTURE2D;
            desc.unnamed_0 = .{ .Texture2D = .{ .MipSlice = level } };
        }
        const resource = image.twelve.resource;
        g.device.lpVtbl.*.CreateRenderTargetView.?(g.device, resource, &desc, to);
    }

    pub fn depthOf(g: *Gpu, view: *port.View, read_only: bool) ?Place {
        const slot = &view.twelve.depths[@intFromBool(read_only)];
        if (slot.*) |place| return g.depths.at(place);
        const form = formats.of(view.format) orelse return null;
        const made = g.depths.places.take(1) orelse {
            com.once("the heap of depth targets is full");
            return null;
        };
        slot.* = made;
        const image = view.image;
        var desc: d.D3D12_DEPTH_STENCIL_VIEW_DESC = .{
            .Format = form.depth,
            .Flags = if (read_only)
                d.D3D12_DSV_FLAG_READ_ONLY_DEPTH
            else
                d.D3D12_DSV_FLAG_NONE,
        };
        if (image.samples > 1) {
            desc.ViewDimension = d.D3D12_DSV_DIMENSION_TEXTURE2DMS;
        } else if (image.layers > 1) {
            desc.ViewDimension = d.D3D12_DSV_DIMENSION_TEXTURE2DARRAY;
            desc.unnamed_0 = .{ .Texture2DArray = .{
                .MipSlice = view.level,
                .FirstArraySlice = view.layer,
                .ArraySize = view.layers,
            } };
        } else {
            desc.ViewDimension = d.D3D12_DSV_DIMENSION_TEXTURE2D;
            desc.unnamed_0 = .{ .Texture2D = .{ .MipSlice = view.level } };
        }
        const to = g.depths.at(made);
        const resource = image.twelve.resource;
        g.device.lpVtbl.*.CreateDepthStencilView.?(g.device, resource, &desc, to);
        return to;
    }

    pub fn lend(g: *Gpu, ticket: u64) ?u32 {
        g.loans.ensureUnusedCapacity(g.gpa, 1) catch return null;
        const place = g.views.places.take(1) orelse {
            com.once("the descriptor heap is full");
            return null;
        };
        g.loans.appendAssumeCapacity(.{ .ticket = ticket, .place = place });
        return place;
    }

    pub fn blitSampler(g: *Gpu, linear: bool) ?u32 {
        const known = &g.blit_samplers[@intFromBool(linear)];
        if (known.*) |place| return place;
        const filter: vk.VkFilter = if (linear) vk.VK_FILTER_LINEAR else vk.VK_FILTER_NEAREST;
        const edge: vk.VkSamplerAddressMode = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
        const id = g.samplers.admit(g.gpa, samplerOf(&.{
            .minFilter = filter,
            .magFilter = filter,
            .addressModeU = edge,
            .addressModeV = edge,
            .addressModeW = edge,
        })) catch return null;
        known.* = g.samplers.table(g.device, &.{id});
        return known.*;
    }

    pub fn piece(g: *Gpu, ring: *memory.Ring, size: usize) ?memory.Piece {
        const turn: memory.Ring.Turn = .{
            .gpa = g.gpa,
            .device = g.device,
            .ended = g.ended,
            .ticket = g.sent + 1,
        };
        return ring.take(turn, size) catch null;
    }

    pub fn awaitRows(g: *Gpu, wait: Wait) void {
        g.waits.append(g.gpa, wait) catch com.once("no memory for a read of an image");
    }

    pub fn tell(g: *Gpu) void {
        const queue = g.messages orelse return;
        const calls = queue.lpVtbl;
        const count: usize = @intCast(calls.*.GetNumStoredMessages.?(queue));
        for (0..count) |n| {
            var size: d.SIZE_T = 0;
            if (calls.*.GetMessageA.?(queue, n, null, &size) < 0) continue;
            const align_of: std.mem.Alignment = .of(d.D3D12_MESSAGE);
            const bytes = g.gpa.alignedAlloc(u8, align_of, @intCast(size)) catch break;
            defer g.gpa.free(bytes);
            const message: *d.D3D12_MESSAGE = @ptrCast(bytes.ptr);
            if (calls.*.GetMessageA.?(queue, n, message, &size) < 0) continue;
            const length: usize = @intCast(message.DescriptionByteLength);
            const text = std.mem.trimEnd(u8, message.pDescription[0..length], "\r\n\x00");
            if (message.Severity <= d.D3D12_MESSAGE_SEVERITY_ERROR) {
                log.err("d3d12 {d}: {s}", .{ message.ID, text });
            } else log.warn("d3d12 {d}: {s}", .{ message.ID, text });
        }
        calls.*.ClearStoredMessages.?(queue);
    }
};

const heaps = struct {
    const views = d.D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;
    const targets = d.D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    const depths = d.D3D12_DESCRIPTOR_HEAP_TYPE_DSV;
};

pub fn roomOf(buffer: *port.Buffer) *Room {
    return if (buffer.host) |host| &host.twelve.room else &buffer.twelve.room;
}

pub fn addressOf(buffer: *port.Buffer) u64 {
    return roomOf(buffer).address + buffer.at;
}

pub fn copyRows(to: Lines, from: Lines, bytes: u32, count: u32) void {
    for (0..count) |row| {
        const source = from.bytes[row * from.pitch ..][0..bytes];
        @memcpy(to.bytes[row * to.pitch ..][0..bytes], source);
    }
}

fn missing(comptime what: []const u8) port.Failure {
    com.once("Direct3D 12 does not start, there is no " ++ what);
    return error.Unsupported;
}

fn turnDebugOn(base: *system.Library) bool {
    const get = base.lookup(GetDebug, "D3D12GetDebugInterface") orelse return false;
    var found: ?*anyopaque = null;
    const result = get(com.idOf(d.ID3D12Debug), &found);
    const what = "D3D12GetDebugInterface";
    const debug = com.got(d.ID3D12Debug, what, result, found) catch return false;
    defer com.give(debug);
    debug.lpVtbl.*.EnableDebugLayer.?(debug);
    return true;
}

fn quiet(queue: *d.ID3D12InfoQueue) void {
    var levels = [_]d.D3D12_MESSAGE_SEVERITY{d.D3D12_MESSAGE_SEVERITY_INFO};
    var numbers = clear_messages;
    var filter: d.D3D12_INFO_QUEUE_FILTER = .{ .DenyList = .{
        .NumSeverities = levels.len,
        .pSeverityList = &levels,
        .NumIDs = numbers.len,
        .pIDList = &numbers,
    } };
    _ = queue.lpVtbl.*.AddStorageFilterEntries.?(queue, &filter);
}

fn openFactory(make: MakeFactory, debug: bool) port.Failure!*d.IDXGIFactory4 {
    const id = com.idOf(d.IDXGIFactory4);
    var found: ?*anyopaque = null;
    if (debug and make(debug_factory, id, &found) >= 0) return @ptrCast(@alignCast(found.?));
    const result = make(0, id, &found);
    return com.got(d.IDXGIFactory4, "CreateDXGIFactory2", result, found);
}

fn openCard(factory: *d.IDXGIFactory4, make: MakeDevice) port.Failure!Card {
    const chooser = com.query(d.IDXGIFactory6, factory);
    defer com.drop(chooser);
    for (0..adapters_most) |n| {
        const adapter = adapterAt(factory, chooser, @intCast(n)) orelse break;
        defer com.give(adapter);
        var desc: d.DXGI_ADAPTER_DESC1 = .{};
        if (adapter.lpVtbl.*.GetDesc1.?(adapter, &desc) < 0) continue;
        if (desc.Flags & d.DXGI_ADAPTER_FLAG_SOFTWARE != 0) continue;
        var found: ?*anyopaque = null;
        const id = com.idOf(d.ID3D12Device);
        const result = make(@ptrCast(adapter), d.D3D_FEATURE_LEVEL_11_0, id, &found);
        const device = com.got(d.ID3D12Device, "D3D12CreateDevice", result, found) catch continue;
        const facts = factsOf(&desc);
        log.info("Direct3D 12 on {s}", .{std.mem.sliceTo(&facts.name, 0)});
        return .{ .device = device, .facts = facts };
    }
    return missing("adapter of feature level 11_0");
}

fn adapterAt(
    factory: *d.IDXGIFactory4,
    chooser: ?*d.IDXGIFactory6,
    index: d.UINT,
) ?*d.IDXGIAdapter1 {
    var found: ?*anyopaque = null;
    if (chooser) |one| {
        const id = com.idOf(d.IDXGIAdapter1);
        const wish = d.DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE;
        const result = one.lpVtbl.*.EnumAdapterByGpuPreference.?(one, index, wish, id, &found);
        return if (result < 0) null else @ptrCast(@alignCast(found));
    }
    var adapter: [*c]d.IDXGIAdapter1 = null;
    const result = factory.lpVtbl.*.EnumAdapters1.?(factory, index, &adapter);
    return if (result < 0) null else adapter;
}

fn factsOf(desc: *const d.DXGI_ADAPTER_DESC1) port.Limits {
    var facts: port.Limits = .{
        .vendor = desc.VendorId,
        .device = desc.DeviceId,
        .device_bytes = desc.DedicatedVideoMemory,
        .shared_bytes = desc.SharedSystemMemory,
    };
    const wide: *const [letters_most]u16 = @ptrCast(&desc.Description);
    const letters = std.mem.sliceTo(wide, 0);
    _ = std.unicode.utf16LeToUtf8(&facts.name, letters) catch 0;
    return facts;
}

fn openQueue(device: *d.ID3D12Device) port.Failure!*d.ID3D12CommandQueue {
    const desc: d.D3D12_COMMAND_QUEUE_DESC = .{ .Type = d.D3D12_COMMAND_LIST_TYPE_DIRECT };
    var found: ?*anyopaque = null;
    const id = com.idOf(d.ID3D12CommandQueue);
    const result = device.lpVtbl.*.CreateCommandQueue.?(device, &desc, id, &found);
    return com.got(d.ID3D12CommandQueue, "CreateCommandQueue", result, found);
}

fn openFence(device: *d.ID3D12Device) port.Failure!*d.ID3D12Fence {
    var found: ?*anyopaque = null;
    const id = com.idOf(d.ID3D12Fence);
    const result = device.lpVtbl.*.CreateFence.?(device, 0, d.D3D12_FENCE_FLAG_NONE, id, &found);
    return com.got(d.ID3D12Fence, "CreateFence", result, found);
}

fn openAllocator(device: *d.ID3D12Device) port.Failure!*d.ID3D12CommandAllocator {
    var found: ?*anyopaque = null;
    const id = com.idOf(d.ID3D12CommandAllocator);
    const kind = d.D3D12_COMMAND_LIST_TYPE_DIRECT;
    const result = device.lpVtbl.*.CreateCommandAllocator.?(device, kind, id, &found);
    return com.got(d.ID3D12CommandAllocator, "CreateCommandAllocator", result, found);
}

fn openList(
    device: *d.ID3D12Device,
    allocator: *d.ID3D12CommandAllocator,
) port.Failure!*d.ID3D12GraphicsCommandList1 {
    var found: ?*anyopaque = null;
    const id = com.idOf(d.ID3D12GraphicsCommandList1);
    const kind = d.D3D12_COMMAND_LIST_TYPE_DIRECT;
    const make = device.lpVtbl.*.CreateCommandList.?;
    const result = make(device, 0, kind, allocator, null, id, &found);
    const list = try com.got(d.ID3D12GraphicsCommandList1, "CreateCommandList", result, found);
    errdefer com.give(list);
    try com.check("Close of a list", list.lpVtbl.*.Close.?(list));
    return list;
}

fn tears(factory: *d.IDXGIFactory4) bool {
    const newer = com.query(d.IDXGIFactory6, factory) orelse return false;
    defer com.give(newer);
    var allowed: d.WINBOOL = 0;
    const feature = d.DXGI_FEATURE_PRESENT_ALLOW_TEARING;
    const call = newer.lpVtbl.*.CheckFeatureSupport.?;
    return call(newer, feature, &allowed, @sizeOf(d.WINBOOL)) >= 0 and allowed != 0;
}

fn tickOf(queue: *d.ID3D12CommandQueue) f32 {
    var frequency: d.UINT64 = 0;
    const result = queue.lpVtbl.*.GetTimestampFrequency.?(queue, &frequency);
    com.check("GetTimestampFrequency", result) catch return 1;
    return @floatCast(@as(f64, std.time.ns_per_s) / @as(f64, @floatFromInt(@max(1, frequency))));
}

fn samplerOf(info: *const vk.VkSamplerCreateInfo) d.D3D12_SAMPLER_DESC {
    const compares: u32 = if (info.compareEnable != 0) 0x80 else 0;
    const near = (info.minFilter << 4) | (info.magFilter << 2) | info.mipmapMode;
    const sharp = info.anisotropyEnable != 0;
    const filter: u32 = if (sharp) d.D3D12_FILTER_ANISOTROPIC else near;
    return .{
        .Filter = compares | filter,
        .AddressU = info.addressModeU + 1,
        .AddressV = info.addressModeV + 1,
        .AddressW = info.addressModeW + 1,
        .MipLODBias = info.mipLodBias,
        .MaxAnisotropy = if (sharp) @intFromFloat(info.maxAnisotropy) else 1,
        .ComparisonFunc = if (compares != 0)
            info.compareOp + 1
        else
            d.D3D12_COMPARISON_FUNC_NEVER,
        .BorderColor = switch (info.borderColor) {
            vk.VK_BORDER_COLOR_FLOAT_OPAQUE_BLACK => .{ 0, 0, 0, 1 },
            vk.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE => @splat(1),
            else => @splat(0),
        },
        .MinLOD = info.minLod,
        .MaxLOD = info.maxLod,
    };
}
