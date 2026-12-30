// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const direct = @import("direct");
const vk = @import("vulkan");
const port = @import("port.zig");
const eleven = @import("d3d11_gpu.zig");
const formats = @import("formats.zig");
const com = @import("d3d11_com.zig");
const feeds = @import("d3d11_feed.zig");
const states = @import("d3d11_state.zig");
const Reads = @import("d3d11_read.zig").Reads;
const isDynamic = @import("d3d12_plan.zig").isDynamic;

const Allocator = std.mem.Allocator;
const Failure = port.Failure;
const Resource = direct.ID3D11Resource;
const Seen = direct.ID3D11ShaderResourceView;
const Color = direct.ID3D11RenderTargetView;
const Deep = direct.ID3D11DepthStencilView;
const Colors = [port.colors_most]?*Color;

pub const views_most = 128;
pub const samplers_most = 16;
pub const constants_most = 14;
const pads_most = 64;
const clocks_most = 8;
const raws_most = 64;
const ring_least = 4096;
const constants_per_block = feeds.block_size / 16;
const constants_longest = 65536;

const Piece = struct { first: u32 = 0, count: u32 = 0 };
const Turn = struct { push: u32 = 0, base: u32 = 0 };
const Fed = struct { buffer: *const port.Buffer, span: feeds.Span, piece: Piece };
const Hold = struct { set: ?*const port.Set = null, offsets: [port.offsets_most]u32 = @splat(0) };
const Timed = struct { stamps: *port.Stamps, index: u32 };
const BlitPush = extern struct { source: [4]f32, level: f32, layer: f32 };

const Stream = struct {
    buffer: ?*direct.ID3D11Buffer = null,
    at: direct.UINT = 0,
    stride: direct.UINT = 0,
};

const Inputs = struct {
    views: [views_most]?*Seen = @splat(null),
    images: [views_most]?*const port.Image = @splat(null),
    samplers: [samplers_most]?*direct.ID3D11SamplerState = @splat(null),
    pieces: [constants_most]Piece = @splat(.{}),
    fresh_views: feeds.Reach = .{},
    fresh_samplers: feeds.Reach = .{},
};

const Bound = struct {
    vertex: ?*direct.ID3D11VertexShader = null,
    fragment: ?*direct.ID3D11PixelShader = null,
    layout: ?*direct.ID3D11InputLayout = null,
    raster: ?*direct.ID3D11RasterizerState = null,
    blend: ?*direct.ID3D11BlendState = null,
    depth: ?*direct.ID3D11DepthStencilState = null,
    topology: direct.D3D11_PRIMITIVE_TOPOLOGY = 0,
    vertices: Stream = .{},
    indices: Stream = .{},
    viewport: direct.D3D11_VIEWPORT = .{},
    scissor: direct.D3D11_RECT = .{},
    aimed: bool = false,
    colors: Colors = @splat(null),
    deep: ?*Deep = null,
    stages: std.EnumArray(port.Stage, Inputs) = .initFill(.{}),
};

const Now = struct {
    pass: ?*const port.Pass = null,
    pipeline: ?*const eleven.Pipeline = null,
    sets: [port.sets_most]Hold = @splat(.{}),
    vertices: Stream = .{},
    indices: Stream = .{},
    viewport: direct.D3D11_VIEWPORT = .{},
    scissor: direct.D3D11_RECT = .{},
    stale: bool = true,
};

const Draft = struct {
    pipeline: ?*const eleven.Pipeline = null,
    sets: [port.sets_most]Hold = @splat(.{}),
    push: [port.push_most]u8 = @splat(0),
    pushed: bool = false,
    pair: ?[2]i32 = null,
    zero: ?u32 = null,
    turn: Turn = .{},
    timed: bool = false,
};

const Pad = struct {
    image: ?*const port.Image = null,
    level: u32 = 0,
    layer: ?u32 = null,
    seen: ?*Seen = null,
    color: ?*Color = null,

    fn drop(p: *Pad) void {
        com.release(p.seen);
        com.release(p.color);
        p.* = .{};
    }
};

const Clock = struct {
    query: ?*direct.ID3D11Query = null,
    ticket: u64 = 0,
    known: bool = false,
    torn: bool = false,
};

pub const Mark = struct {
    query: ?*direct.ID3D11Query = null,
    ticket: u64 = 0,
    clock: usize = 0,
    ns: u64 = 0,
    ready: bool = false,
};

pub const Tools = struct {
    blit: eleven.Pipeline = .{},
    sink: eleven.Pipeline = .{},
    soft: ?*direct.ID3D11SamplerState = null,
    hard: ?*direct.ID3D11SamplerState = null,
};

pub const Run = struct {
    gpa: Allocator,
    device: com.Device,
    context: com.Context,
    reads: Reads,
    tools: Tools = .{},
    blocks: std.ArrayList(feeds.Block) = .empty,
    turns: std.ArrayList(Turn) = .empty,
    fed: std.ArrayList(Fed) = .empty,
    addresses: std.ArrayList(direct.PVOID) = .empty,
    timed: std.ArrayList(Timed) = .empty,
    gone: std.ArrayList(*const port.Image) = .empty,
    forgets_all: bool = false,
    ring: feeds.Ring = .{},
    constants: ?*direct.ID3D11Buffer = null,
    base: u32 = 0,
    turn: usize = 0,
    ticket: u64 = 0,
    now: Now = .{},
    bound: Bound = .{},
    pads: [pads_most]Pad = @splat(.{}),
    next_pad: usize = 0,
    clocks: [clocks_most]Clock = @splat(.{}),
    clock: usize = 0,
    frequency: u64 = 0,

    pub fn init(gpa: Allocator, device: com.Device, context: com.Context) Run {
        return .{
            .gpa = gpa,
            .device = device,
            .context = context,
            .reads = .{ .gpa = gpa, .device = device, .context = context },
        };
    }

    pub fn close(r: *Run) void {
        r.reads.close();
        for (&r.pads) |*one| one.drop();
        for (&r.clocks) |*one| com.release(one.query);
        com.release(r.constants);
        com.release(r.tools.soft);
        com.release(r.tools.hard);
        r.blocks.deinit(r.gpa);
        r.turns.deinit(r.gpa);
        r.fed.deinit(r.gpa);
        r.addresses.deinit(r.gpa);
        r.timed.deinit(r.gpa);
        r.gone.deinit(r.gpa);
    }

    pub fn rest(r: *Run) void {
        const c = r.context;
        c.lpVtbl.*.ClearState.?(c);
        c.lpVtbl.*.Flush.?(c);
        r.bound = .{};
    }

    pub fn leave(r: *Run, image: *const port.Image) void {
        r.gone.append(r.gpa, image) catch {
            r.forgets_all = true;
        };
    }

    pub fn unmark(r: *Run, stamps: *const port.Stamps) void {
        var at: usize = 0;
        while (at < r.timed.items.len) {
            if (r.timed.items[at].stamps == stamps) _ = r.timed.swapRemove(at) else at += 1;
        }
    }

    pub fn finish(r: *Run, done: u64) void {
        r.reads.finish(done);
        var at: usize = 0;
        while (at < r.timed.items.len) {
            const one = r.timed.items[at];
            const mark = &one.stamps.eleven.marks[one.index];
            if (mark.ticket <= done and r.tell(mark)) _ = r.timed.swapRemove(at) else at += 1;
        }
    }

    pub fn submit(r: *Run, lists: []const *port.Commands, ticket: u64) Failure!void {
        r.forget();
        r.ticket = ticket;
        r.turn = 0;
        r.blocks.clearRetainingCapacity();
        r.turns.clearRetainingCapacity();
        r.fed.clearRetainingCapacity();
        var draft: Draft = .{};
        for (lists) |list| try r.gather(&draft, list);
        try r.ship();
        if (draft.timed) try r.startClock();
        defer if (draft.timed) r.stopClock();
        r.now = .{};
        for (lists) |list| try r.play(list);
        r.reads.open = null;
    }

    fn forget(r: *Run) void {
        if (r.forgets_all) {
            for (&r.pads) |*one| one.drop();
            for (&r.bound.stages.values) |*in| for (&in.images, 0..) |*held, at| {
                if (held.* != null) clearSlot(in, at);
            };
        }
        for (r.gone.items) |image| {
            for (&r.pads) |*one| if (one.image == image) one.drop();
            r.part(image);
        }
        r.settle();
        r.gone.clearRetainingCapacity();
        r.forgets_all = false;
    }

    fn gather(r: *Run, d: *Draft, commands: *const port.Commands) Failure!void {
        for (commands.list.items) |*command| switch (command.*) {
            .pipeline => |pipeline| d.pipeline = &pipeline.eleven,
            .set => |*given| {
                const hold: Hold = .{ .set = given.set, .offsets = given.offsets };
                if (std.meta.eql(d.sets[given.slot], hold)) continue;
                d.sets[given.slot] = hold;
                try r.feedSet(&hold);
            },
            inline .vertices, .indices => |given| if (given.buffer.host != null) {
                try r.refresh(given.buffer, .{ .from = given.at, .to = given.buffer.size });
            },
            .push => |given| {
                @memcpy(d.push[given.at..][0..given.bytes.len], given.bytes);
                d.pushed = false;
            },
            .draw => |given| try r.feedDraw(d, .{
                @bitCast(given.first),
                @bitCast(given.first_instance),
            }),
            .draw_indexed => |given| try r.feedDraw(d, .{
                given.base,
                @bitCast(given.first_instance),
            }),
            .blit => |given| if (!copies(given)) try r.feedBlit(given),
            .stamp => d.timed = true,
            .run => |inner| try r.gather(d, inner),
            else => {},
        };
    }

    fn feedSet(r: *Run, hold: *const Hold) Failure!void {
        const set = hold.set.?;
        var turn: usize = 0;
        for (set.layout.slots) |slot| {
            const given = slot orelse continue;
            const moves = isDynamic(given.kind);
            for (set.held[given.first..][0..given.count]) |held| {
                const offset = if (moves) hold.offsets[turn] else 0;
                turn += @intFromBool(moves);
                const one = switch (held) {
                    .buffer => |one| one,
                    .none, .texture => continue,
                };
                const span = spanOf(one.buffer, one.at, one.size, offset);
                if (eleven.isUniform(given.kind)) {
                    try r.feedConstants(one.buffer, span);
                } else if (one.buffer.host != null) {
                    try r.refresh(one.buffer, span);
                }
            }
        }
    }

    fn feedConstants(r: *Run, buffer: *const port.Buffer, span: feeds.Span) Failure!void {
        if (r.pieceOf(buffer, span) != null) return;
        const host = buffer.host orelse return;
        const size: usize = @intCast(@min(span.to - span.from, constants_longest));
        const bytes = host.bytes[@intCast(buffer.at + span.from)..][0..size];
        const first: u32 = @intCast(r.blocks.items.len);
        const count = (size + feeds.block_size - 1) / feeds.block_size;
        const room = std.mem.sliceAsBytes(try r.blocks.addManyAsSlice(r.gpa, count));
        @memcpy(room[0..size], bytes);
        const piece: Piece = .{ .first = first, .count = @intCast(count) };
        try r.fed.append(r.gpa, .{ .buffer = buffer, .span = span, .piece = piece });
    }

    fn pieceOf(r: *const Run, buffer: *const port.Buffer, span: feeds.Span) ?Piece {
        for (r.fed.items) |*one| {
            if (one.buffer == buffer and std.meta.eql(one.span, span)) return one.piece;
        }
        return null;
    }

    fn feedDraw(r: *Run, d: *Draft, pair: [2]i32) Failure!void {
        const p = d.pipeline orelse return;
        const pushes = p.pushes.get(.vertex) != null or p.pushes.get(.fragment) != null;
        if (pushes and !d.pushed) {
            d.turn.push = try r.block(&d.push);
            d.pushed = true;
        }
        const same = if (d.pair) |last| last[0] == pair[0] and last[1] == pair[1] else false;
        if (p.based != null and !same) {
            const plain = pair[0] == 0 and pair[1] == 0;
            const kept = if (plain) d.zero else null;
            d.turn.base = kept orelse try r.block(std.mem.asBytes(&pair));
            if (plain) d.zero = d.turn.base;
            d.pair = pair;
        }
        try r.turns.append(r.gpa, d.turn);
    }

    fn feedBlit(r: *Run, given: *const port.Blit) Failure!void {
        const from = &given.region.srcSubresource;
        const size = sizeOf(given.from, from.mipLevel);
        const cut: feeds.Cut = .of(&given.region, size);
        for (0..from.layerCount) |n| {
            const layer = from.baseArrayLayer + @as(u32, @intCast(n));
            const push: BlitPush = .{
                .source = cut.source,
                .level = 0,
                .layer = @floatFromInt(layer),
            };
            const at = try r.block(std.mem.asBytes(&push));
            try r.turns.append(r.gpa, .{ .push = at });
        }
    }

    fn block(r: *Run, bytes: []const u8) Failure!u32 {
        const at: u32 = @intCast(r.blocks.items.len);
        const room = try r.blocks.addOne(r.gpa);
        @memcpy(room[0..bytes.len], bytes);
        return at;
    }

    fn refresh(r: *Run, buffer: *port.Buffer, span: feeds.Span) Failure!void {
        const own = &buffer.eleven;
        const known = own.ticket == r.ticket;
        if (span.from >= span.to or own.resource == null) return;
        if (known and own.checked.holds(span)) return;
        const host = buffer.host orelse return;
        const page = feeds.page_size;
        const start = buffer.at / page;
        const first = (buffer.at + span.from) / page;
        const last = (buffer.at + span.to + page - 1) / page;
        try r.watch(host, @intCast(first), @intCast(last));
        var stale: feeds.Stale = .{
            .written = host.eleven.written[@intCast(first)..@intCast(last)],
            .sent = own.sent[@intCast(first - start)..@intCast(last - start)],
        };
        const c = r.context;
        const update = c.lpVtbl.*.UpdateSubresource1.?;
        while (stale.next()) |pages| {
            const from = @max((first + pages[0]) * page, buffer.at);
            const to = @min((first + pages[1]) * page, buffer.at + buffer.size);
            const box: direct.D3D11_BOX = .{
                .left = @intCast(from - buffer.at),
                .right = @intCast(to - buffer.at),
                .bottom = 1,
                .back = 1,
            };
            const bytes = host.bytes[@intCast(from)..@intCast(to)];
            update(c, @ptrCast(own.resource), 0, &box, bytes.ptr, 0, 0, 0);
        }
        own.checked = if (known) own.checked.join(span) else span;
        own.ticket = r.ticket;
    }

    fn watch(r: *Run, host: *port.Host, first: usize, last: usize) Failure!void {
        const page = feeds.page_size;
        if (host.eleven.written.len == 0) {
            const pages = (host.bytes.len + page - 1) / page;
            host.eleven.written = try r.gpa.alloc(u32, pages);
            @memset(host.eleven.written, 0);
        }
        const written = host.eleven.written;
        const count = last - first;
        try r.addresses.resize(r.gpa, count);
        var found: direct.ULONG_PTR = count;
        var grain: direct.DWORD = 0;
        const start = @intFromPtr(host.bytes.ptr);
        const failed = direct.GetWriteWatch(
            direct.WRITE_WATCH_FLAG_RESET,
            @ptrFromInt(start + first * page),
            count * page,
            r.addresses.items.ptr,
            &found,
            &grain,
        ) != 0;
        const time: u32 = @truncate(r.ticket);
        if (failed) {
            com.note("GetWriteWatch failed, each page is sent again");
            @memset(written[first..last], time);
            return;
        }
        for (r.addresses.items[0..@intCast(found)]) |address| {
            written[(@intFromPtr(address) - start) / page] = time;
        }
    }

    fn ship(r: *Run) Failure!void {
        const count: u32 = @intCast(r.blocks.items.len);
        if (count == 0) return;
        const place = r.ring.take(count) orelse widened: {
            try r.widen(count);
            break :widened r.ring.take(count).?;
        };
        const c = r.context;
        const kind: direct.D3D11_MAP = if (place.fresh)
            direct.D3D11_MAP_WRITE_DISCARD
        else
            direct.D3D11_MAP_WRITE_NO_OVERWRITE;
        var found: direct.D3D11_MAPPED_SUBRESOURCE = .{};
        const map = c.lpVtbl.*.Map.?;
        const resource: ?*Resource = @ptrCast(r.constants);
        try com.check("Map of the constants", map(c, resource, 0, kind, 0, &found));
        const room: [*]u8 = @ptrCast(found.pData orelse return error.Unsupported);
        const bytes = std.mem.sliceAsBytes(r.blocks.items);
        const start = @as(usize, place.at) * feeds.block_size;
        @memcpy(room[start..][0..bytes.len], bytes);
        c.lpVtbl.*.Unmap.?(c, resource, 0);
        r.base = place.at;
    }

    fn widen(r: *Run, count: u32) Failure!void {
        const room = @max(ring_least, r.ring.room * 2, count * 2);
        const desc: direct.D3D11_BUFFER_DESC = .{
            .ByteWidth = room * feeds.block_size,
            .Usage = direct.D3D11_USAGE_DYNAMIC,
            .BindFlags = direct.D3D11_BIND_CONSTANT_BUFFER,
            .CPUAccessFlags = direct.D3D11_CPU_ACCESS_WRITE,
        };
        const d = r.device;
        var made: ?*direct.ID3D11Buffer = null;
        const create = d.lpVtbl.*.CreateBuffer.?;
        try com.check("CreateBuffer of the constants", create(d, &desc, null, @ptrCast(&made)));
        com.release(r.constants);
        r.constants = made;
        r.ring = .{ .room = room };
        for (&r.bound.stages.values) |*in| in.pieces = @splat(.{});
    }

    fn startClock(r: *Run) Failure!void {
        r.clock = (r.clock + 1) % clocks_most;
        const clock = &r.clocks[r.clock];
        if (clock.query == null) {
            const d = r.device;
            const desc: direct.D3D11_QUERY_DESC = .{
                .Query = direct.D3D11_QUERY_TIMESTAMP_DISJOINT,
            };
            const create = d.lpVtbl.*.CreateQuery.?;
            const made = create(d, &desc, @ptrCast(&clock.query));
            try com.check("CreateQuery of the clock", made);
        }
        clock.* = .{ .query = clock.query, .ticket = r.ticket };
        const c = r.context;
        c.lpVtbl.*.Begin.?(c, @ptrCast(clock.query));
    }

    fn stopClock(r: *Run) void {
        const c = r.context;
        c.lpVtbl.*.End.?(c, @ptrCast(r.clocks[r.clock].query));
    }

    fn stamp(r: *Run, stamps: *port.Stamps, index: u32) Failure!void {
        const mark = &stamps.eleven.marks[index];
        const listed = mark.ticket != 0 and !mark.ready;
        if (!listed) try r.timed.append(r.gpa, .{ .stamps = stamps, .index = index });
        mark.* = .{ .query = mark.query, .ticket = r.ticket, .clock = r.clock };
        const c = r.context;
        c.lpVtbl.*.End.?(c, @ptrCast(mark.query));
    }

    fn tell(r: *Run, mark: *Mark) bool {
        const clock = &r.clocks[mark.clock];
        const own = clock.ticket == mark.ticket;
        if (own and !clock.known) {
            var found: direct.D3D11_QUERY_DATA_TIMESTAMP_DISJOINT = .{};
            if (!r.fetch(clock.query, &found)) return false;
            clock.known = true;
            clock.torn = found.Disjoint != 0;
            r.frequency = found.Frequency;
        }
        var ticks: u64 = 0;
        if (!r.fetch(mark.query, &ticks)) return false;
        const torn = own and clock.torn;
        mark.ns = if (torn) 0 else feeds.nanoseconds(ticks, r.frequency);
        mark.ready = true;
        return true;
    }

    fn fetch(r: *Run, query: ?*direct.ID3D11Query, out: anytype) bool {
        const c = r.context;
        const size = @sizeOf(@TypeOf(out.*));
        const quiet = direct.D3D11_ASYNC_GETDATA_DONOTFLUSH;
        return c.lpVtbl.*.GetData.?(c, @ptrCast(query), out, size, quiet) == 0;
    }

    fn play(r: *Run, commands: *const port.Commands) Failure!void {
        for (commands.list.items) |*command| {
            if (command.* != .read_image) r.reads.open = null;
            switch (command.*) {
                .begin => |pass| r.begin(pass),
                .end => r.end(),
                .pipeline => |pipeline| {
                    r.now.stale = r.now.stale or r.now.pipeline != &pipeline.eleven;
                    r.now.pipeline = &pipeline.eleven;
                },
                .set => |*given| {
                    r.now.sets[given.slot] = .{ .set = given.set, .offsets = given.offsets };
                    r.now.stale = true;
                },
                .vertices => |given| r.now.vertices = streamOf(given.buffer, given.at),
                .indices => |given| r.now.indices = streamOf(given.buffer, given.at),
                .push => {},
                .draw => |given| if (r.dress()) {
                    const c = r.context;
                    const draw = c.lpVtbl.*.DrawInstanced.?;
                    draw(c, given.count, given.instances, given.first, given.first_instance);
                },
                .draw_indexed => |given| if (r.dress()) r.drawIndexed(&given),
                .viewport => |given| r.now.viewport = .{
                    .TopLeftX = given.x,
                    .TopLeftY = given.y,
                    .Width = given.width,
                    .Height = given.height,
                    .MinDepth = given.minDepth,
                    .MaxDepth = given.maxDepth,
                },
                .scissor => |given| r.now.scissor = rectOf(given),
                .copy_buffer => |*given| try r.copyBuffer(given.from, given.to, &given.region),
                .fill_image => |*given| try r.fillImage(given.from, given.to, &given.region),
                .read_image => |*given| {
                    const texture = resourceOf(given.from);
                    const region = &given.region;
                    try r.reads.image(r.ticket, texture, given.from, given.to, region);
                },
                .copy_image => |*given| try r.copyImage(given.from, given.to, &given.region),
                .blit => |given| try r.blit(given),
                .clear => |*given| for (0..given.layers) |layer| for (0..given.levels) |level| {
                    const at = given.level + @as(u32, @intCast(level));
                    const on = given.layer + @as(u32, @intCast(layer));
                    const view = try r.paint(given.image, at, on) orelse continue;
                    const c = r.context;
                    c.lpVtbl.*.ClearRenderTargetView.?(c, view, &given.color);
                },
                .stamp => |given| try r.stamp(given.stamps, given.index),
                .run => |inner| try r.play(inner),
            }
        }
    }

    fn drawIndexed(r: *Run, given: anytype) void {
        const c = r.context;
        const wanted = r.now.indices;
        if (!std.meta.eql(r.bound.indices, wanted)) {
            r.bound.indices = wanted;
            const set = c.lpVtbl.*.IASetIndexBuffer.?;
            set(c, wanted.buffer, formats.index_format, wanted.at);
        }
        const draw = c.lpVtbl.*.DrawIndexedInstanced.?;
        const stand = given.first_instance;
        draw(c, given.count, given.instances, given.first, given.base, stand);
    }

    fn dress(r: *Run) bool {
        const p = r.now.pipeline orelse return false;
        const turn = r.turns.items[r.turn];
        r.turn += 1;
        r.wear(p);
        if (r.now.stale) r.link(p);
        r.settle();
        r.hand(p, turn);
        r.frame(r.now.viewport, r.now.scissor);
        if (p.stride == 0) return true;
        var wanted = r.now.vertices;
        wanted.stride = p.stride;
        if (std.meta.eql(r.bound.vertices, wanted)) return true;
        r.bound.vertices = wanted;
        const c = r.context;
        const set = c.lpVtbl.*.IASetVertexBuffers.?;
        set(c, 0, 1, @ptrCast(&wanted.buffer), &wanted.stride, &wanted.at);
        return true;
    }

    fn wear(r: *Run, p: *const eleven.Pipeline) void {
        const c = r.context;
        const v = c.lpVtbl;
        const b = &r.bound;
        if (b.vertex != p.vertex) v.*.VSSetShader.?(c, p.vertex, null, 0);
        if (b.fragment != p.fragment) v.*.PSSetShader.?(c, p.fragment, null, 0);
        if (b.layout != p.layout) v.*.IASetInputLayout.?(c, p.layout);
        if (b.topology != p.topology) v.*.IASetPrimitiveTopology.?(c, p.topology);
        if (b.raster != p.raster) v.*.RSSetState.?(c, p.raster);
        if (b.blend != p.blend) v.*.OMSetBlendState.?(c, p.blend, null, 0xffffffff);
        if (b.depth != p.depth) v.*.OMSetDepthStencilState.?(c, p.depth, 0);
        b.vertex = p.vertex;
        b.fragment = p.fragment;
        b.layout = p.layout;
        b.topology = p.topology;
        b.raster = p.raster;
        b.blend = p.blend;
        b.depth = p.depth;
    }

    fn link(r: *Run, p: *const eleven.Pipeline) void {
        r.now.stale = false;
        for (p.links) |*one| {
            const hold = &r.now.sets[one.set];
            const set = hold.set orelse continue;
            const offset = if (one.turn) |turn| hold.offsets[turn] else 0;
            switch (set.held[one.held]) {
                .none => {},
                .texture => |given| switch (one.class) {
                    .texture => {
                        const image = given.view.image;
                        const view = if (r.isPainted(image)) null else given.view.eleven.seen;
                        r.see(one.stage, one.register, view, image);
                    },
                    .sampler => r.sample(one.stage, one.register, given.sampler.eleven.state),
                    .constants, .bytes => {},
                },
                .buffer => |given| {
                    const span = spanOf(given.buffer, given.at, given.size, offset);
                    switch (one.class) {
                        .bytes => r.see(one.stage, one.register, r.raw(given.buffer, span), null),
                        .constants => {
                            const piece = r.pieceOf(given.buffer, span) orelse continue;
                            r.constant(one.stage, one.register, piece);
                        },
                        .texture, .sampler => {},
                    }
                },
            }
        }
    }

    fn hand(r: *Run, p: *const eleven.Pipeline, turn: Turn) void {
        for (std.enums.values(port.Stage)) |stage| {
            const register = p.pushes.get(stage) orelse continue;
            r.constant(stage, register, .{ .first = turn.push, .count = 1 });
        }
        const register = p.based orelse return;
        r.constant(.vertex, register, .{ .first = turn.base, .count = 1 });
    }

    fn isPainted(r: *const Run, image: *const port.Image) bool {
        const pass = r.now.pass orelse return false;
        for (&pass.colors) |*given| if (given.*) |*target| {
            if (target.view.image == image) return true;
        };
        const deep = if (pass.depth) |*target| target else return false;
        return deep.view.image == image and !deep.read_only;
    }

    fn see(
        r: *Run,
        stage: port.Stage,
        at: u32,
        view: ?*Seen,
        image: ?*const port.Image,
    ) void {
        const in = r.bound.stages.getPtr(stage);
        in.images[at] = image;
        if (in.views[at] == view) return;
        in.views[at] = view;
        in.fresh_views.add(at);
    }

    fn sample(r: *Run, stage: port.Stage, at: u32, state: ?*direct.ID3D11SamplerState) void {
        const in = r.bound.stages.getPtr(stage);
        if (in.samplers[at] == state) return;
        in.samplers[at] = state;
        in.fresh_samplers.add(at);
    }

    fn constant(r: *Run, stage: port.Stage, at: u32, given: Piece) void {
        const wanted: Piece = .{ .first = r.base + given.first, .count = given.count };
        const held = &r.bound.stages.getPtr(stage).pieces[at];
        if (held.first == wanted.first and held.count == wanted.count) return;
        held.* = wanted;
        const first: direct.UINT = wanted.first * constants_per_block;
        const count: direct.UINT = wanted.count * constants_per_block;
        const c = r.context;
        const set = switch (stage) {
            .vertex => c.lpVtbl.*.VSSetConstantBuffers1.?,
            .fragment => c.lpVtbl.*.PSSetConstantBuffers1.?,
        };
        set(c, at, 1, @ptrCast(&r.constants), &first, &count);
    }

    fn settle(r: *Run) void {
        const c = r.context;
        const v = c.lpVtbl;
        for (std.enums.values(port.Stage)) |stage| {
            const in = r.bound.stages.getPtr(stage);
            if (in.fresh_views.take()) |span| {
                const set = switch (stage) {
                    .vertex => v.*.VSSetShaderResources.?,
                    .fragment => v.*.PSSetShaderResources.?,
                };
                set(c, span[0], span[1], @ptrCast(&in.views[span[0]]));
            }
            if (in.fresh_samplers.take()) |span| {
                const set = switch (stage) {
                    .vertex => v.*.VSSetSamplers.?,
                    .fragment => v.*.PSSetSamplers.?,
                };
                set(c, span[0], span[1], @ptrCast(&in.samplers[span[0]]));
            }
        }
    }

    fn part(r: *Run, image: *const port.Image) void {
        for (&r.bound.stages.values) |*in| for (&in.images, 0..) |*held, at| {
            if (held.* == image) clearSlot(in, at);
        };
    }

    fn aim(r: *Run, colors: Colors, deep: ?*Deep) void {
        const b = &r.bound;
        const same = b.aimed and b.deep == deep and std.meta.eql(b.colors, colors);
        if (same) return;
        b.aimed = true;
        b.colors = colors;
        b.deep = deep;
        const c = r.context;
        c.lpVtbl.*.OMSetRenderTargets.?(c, colors.len, @ptrCast(&colors), deep);
    }

    fn frame(r: *Run, viewport: direct.D3D11_VIEWPORT, scissor: direct.D3D11_RECT) void {
        const c = r.context;
        const b = &r.bound;
        if (!std.meta.eql(b.viewport, viewport)) {
            b.viewport = viewport;
            c.lpVtbl.*.RSSetViewports.?(c, 1, &viewport);
        }
        if (!std.meta.eql(b.scissor, scissor)) {
            b.scissor = scissor;
            c.lpVtbl.*.RSSetScissorRects.?(c, 1, &scissor);
        }
    }

    fn begin(r: *Run, pass: *const port.Pass) void {
        r.now.pass = pass;
        r.now.stale = true;
        var colors: Colors = @splat(null);
        for (&colors, &pass.colors) |*color, *given| if (given.*) |*target| {
            r.part(target.view.image);
            color.* = colorOf(target.view);
        };
        var deep: ?*Deep = null;
        if (pass.depth) |*target| {
            const own = &target.view.eleven;
            deep = if (target.read_only) own.deep_read else own.deep;
            if (!target.read_only) r.part(target.view.image);
        }
        r.settle();
        r.aim(colors, deep);
        for (colors, &pass.colors) |color, *given| {
            const view = color orelse continue;
            const target = &given.*.?;
            if (!r.clearsWhole(@ptrCast(view), target, pass.area)) continue;
            const c = r.context;
            c.lpVtbl.*.ClearRenderTargetView.?(c, view, &target.clear);
        }
        const view = deep orelse return;
        const target = &pass.depth.?;
        if (!r.clearsWhole(@ptrCast(view), target, pass.area)) return;
        const c = r.context;
        const clear = c.lpVtbl.*.ClearDepthStencilView.?;
        clear(c, view, direct.D3D11_CLEAR_DEPTH, target.clear[0], 0);
    }

    fn clearsWhole(
        r: *Run,
        view: *direct.ID3D11View,
        target: *const port.Target,
        area: vk.VkRect2D,
    ) bool {
        const size = sizeOf(target.view.image, target.view.level);
        const whole = area.offset.x <= 0 and area.offset.y <= 0 and
            area.extent.width >= size[0] and area.extent.height >= size[1];
        const c = r.context;
        if (!target.clears) {
            if (target.fresh and whole) c.lpVtbl.*.DiscardView.?(c, view);
            return false;
        }
        if (whole) return true;
        const rect = rectOf(area);
        c.lpVtbl.*.ClearView.?(c, view, &target.clear, &rect, 1);
        return false;
    }

    fn end(r: *Run) void {
        const pass = r.now.pass orelse return;
        r.now.pass = null;
        for (&pass.colors) |*given| if (given.*) |*target| {
            if (target.resolve) |into| r.melt(target.view, into);
        };
        const target = if (pass.depth) |*target| target else return;
        if (target.resolve) |into| r.sink(target.view, into);
    }

    fn melt(r: *Run, from: *const port.View, to: *const port.View) void {
        const form = formats.of(to.format) orelse return;
        const c = r.context;
        c.lpVtbl.*.ResolveSubresource.?(
            c,
            resourceOf(to.image),
            to.level + to.layer * to.image.levels,
            resourceOf(from.image),
            from.level + from.layer * from.image.levels,
            form.view,
        );
    }

    fn sink(r: *Run, from: *const port.View, to: *const port.View) void {
        const tool = &r.tools.sink;
        const size = sizeOf(to.image, to.level);
        r.part(to.image);
        r.settle();
        r.aim(@splat(null), to.eleven.deep);
        r.wear(tool);
        for (tool.links) |*one| if (one.class == .texture) {
            r.see(one.stage, one.register, from.eleven.seen, from.image);
        };
        r.settle();
        r.frame(viewportOf(.{ 0, 0, @intCast(size[0]), @intCast(size[1]) }), .{
            .right = @intCast(size[0]),
            .bottom = @intCast(size[1]),
        });
        const c = r.context;
        c.lpVtbl.*.Draw.?(c, 4, 0);
        r.now.stale = true;
    }

    fn blit(r: *Run, given: *const port.Blit) Failure!void {
        const region = &given.region;
        const from = &region.srcSubresource;
        const to = &region.dstSubresource;
        if (copies(given)) return r.copyImage(given.from, given.to, &.{
            .srcSubresource = from.*,
            .srcOffset = region.srcOffsets[0],
            .dstSubresource = to.*,
            .dstOffset = region.dstOffsets[0],
            .extent = .{
                .width = @intCast(region.srcOffsets[1].x - region.srcOffsets[0].x),
                .height = @intCast(region.srcOffsets[1].y - region.srcOffsets[0].y),
                .depth = 1,
            },
        });
        const cut: feeds.Cut = .of(region, sizeOf(given.from, from.mipLevel));
        const spot = cut.spot;
        const tool = &r.tools.blit;
        const state = if (given.linear) r.tools.soft else r.tools.hard;
        const c = r.context;
        r.now.stale = true;
        for (0..from.layerCount) |n| {
            const turn = r.turns.items[r.turn];
            r.turn += 1;
            const layer = to.baseArrayLayer + @as(u32, @intCast(n));
            const color = try r.paint(given.to, to.mipLevel, layer) orelse continue;
            r.part(given.to);
            r.settle();
            var colors: Colors = @splat(null);
            colors[0] = color;
            r.aim(colors, null);
            const seen = try r.pad(given.from, from.mipLevel, null);
            r.wear(tool);
            for (tool.links) |*one| switch (one.class) {
                .texture => r.see(one.stage, one.register, seen.seen, given.from),
                .sampler => r.sample(one.stage, one.register, state),
                .constants, .bytes => {},
            };
            r.settle();
            r.hand(tool, turn);
            r.frame(viewportOf(spot), .{
                .left = spot[0],
                .top = spot[1],
                .right = spot[0] + spot[2],
                .bottom = spot[1] + spot[3],
            });
            c.lpVtbl.*.Draw.?(c, 4, 0);
        }
    }

    fn paint(r: *Run, image: *const port.Image, level: u32, layer: u32) Failure!?*Color {
        if (image.chain) |chain| return chain.eleven.color;
        const made = try r.pad(image, level, layer);
        return made.color;
    }

    fn pad(r: *Run, image: *const port.Image, level: u32, layer: ?u32) Failure!*const Pad {
        for (&r.pads) |*one| {
            if (one.image == image and one.level == level and one.layer == layer) return one;
        }
        const form = formats.of(image.format) orelse return com.refuse("a blit has no format");
        const own = &r.pads[r.next_pad];
        r.next_pad = (r.next_pad + 1) % pads_most;
        own.drop();
        const d = r.device;
        const resource = resourceOf(image);
        if (layer) |on| {
            const desc = states.colorDesc(form.view, 1, .{ .level = level, .layer = on });
            const create = d.lpVtbl.*.CreateRenderTargetView.?;
            const made = create(d, resource, &desc, @ptrCast(&own.color));
            try com.check("CreateRenderTargetView of a blit", made);
        } else {
            const all: states.Part = .{ .level = level, .layer = 0, .layers = image.layers };
            const desc = states.seenDesc(form.view, 1, true, all);
            const create = d.lpVtbl.*.CreateShaderResourceView.?;
            const made = create(d, resource, &desc, @ptrCast(&own.seen));
            try com.check("CreateShaderResourceView of a blit", made);
        }
        own.image = image;
        own.level = level;
        own.layer = layer;
        return own;
    }

    fn raw(r: *Run, buffer: *port.Buffer, span: feeds.Span) ?*Seen {
        const own = &buffer.eleven;
        const first: u32 = @intCast(span.from / 4);
        const count: u32 = @intCast((span.to - span.from + 3) / 4);
        if (count == 0) return null;
        for (own.raws.items) |*one| {
            if (one.first == first and one.count == count) return one.view;
        }
        if (own.raws.items.len == raws_most) {
            r.settle();
            own.dropRaws();
        }
        own.raws.ensureUnusedCapacity(r.gpa, 1) catch return null;
        const desc: direct.D3D11_SHADER_RESOURCE_VIEW_DESC = .{
            .Format = direct.DXGI_FORMAT_R32_TYPELESS,
            .ViewDimension = direct.D3D11_SRV_DIMENSION_BUFFEREX,
            .unnamed_0 = .{ .BufferEx = .{
                .FirstElement = first,
                .NumElements = count,
                .Flags = direct.D3D11_BUFFEREX_SRV_FLAG_RAW,
            } },
        };
        const d = r.device;
        var view: ?*Seen = null;
        const create = d.lpVtbl.*.CreateShaderResourceView.?;
        const made = create(d, @ptrCast(own.resource), &desc, @ptrCast(&view));
        com.check("CreateShaderResourceView of a buffer", made) catch return null;
        own.raws.appendAssumeCapacity(.{ .first = first, .count = count, .view = view.? });
        return view;
    }

    fn copyBuffer(
        r: *Run,
        from: *port.Buffer,
        to: *port.Buffer,
        region: *const vk.VkBufferCopy,
    ) Failure!void {
        const size: usize = @intCast(region.size);
        if (size == 0) return;
        const source: ?[]const u8 = if (from.host) |host|
            host.bytes[@intCast(from.at + region.srcOffset)..][0..size]
        else
            null;
        if (to.host) |host| {
            const bytes = source orelse
                return r.reads.buffer(r.ticket, @ptrCast(from.eleven.resource), to, region);
            @memmove(host.bytes[@intCast(to.at + region.dstOffset)..][0..size], bytes);
            return;
        }
        const c = r.context;
        const target: ?*Resource = @ptrCast(to.eleven.resource);
        const start = if (source == null) region.srcOffset else region.dstOffset;
        const box: direct.D3D11_BOX = .{
            .left = @intCast(start),
            .right = @intCast(start + region.size),
            .bottom = 1,
            .back = 1,
        };
        if (source) |bytes| {
            c.lpVtbl.*.UpdateSubresource1.?(c, target, 0, &box, bytes.ptr, 0, 0, 0);
            return;
        }
        const at: u32 = @intCast(region.dstOffset);
        const given: ?*Resource = @ptrCast(from.eleven.resource);
        c.lpVtbl.*.CopySubresourceRegion1.?(c, target, 0, at, 0, 0, given, 0, &box, 0);
    }

    fn fillImage(
        r: *Run,
        from: *const port.Buffer,
        to: *const port.Image,
        region: *const vk.VkBufferImageCopy,
    ) Failure!void {
        const host = from.host orelse return com.refuse("an image takes bytes of a device buffer");
        const form = formats.of(to.format) orelse return com.refuse("a fill of a strange format");
        const sheet: feeds.Sheet = .of(form, region);
        const place = &region.imageSubresource;
        const box = boxOf(form, region.imageOffset, region.imageExtent);
        const c = r.context;
        for (0..place.layerCount) |n| {
            const start = from.at + region.bufferOffset + sheet.layer * n;
            const bytes = host.bytes[@intCast(start)..][0..@intCast(sheet.length())];
            const layer = place.baseArrayLayer + @as(u32, @intCast(n));
            c.lpVtbl.*.UpdateSubresource1.?(
                c,
                resourceOf(to),
                place.mipLevel + layer * to.levels,
                &box,
                bytes.ptr,
                sheet.pitch,
                0,
                0,
            );
        }
    }

    fn copyImage(
        r: *Run,
        from: *const port.Image,
        to: *const port.Image,
        region: *const vk.VkImageCopy,
    ) Failure!void {
        const form = formats.of(from.format) orelse return com.refuse("a copy of a strange format");
        const box = boxOf(form, region.srcOffset, region.extent);
        const source = &region.srcSubresource;
        const target = &region.dstSubresource;
        const plain = from.samples == 1 and form.depth == 0;
        const c = r.context;
        for (0..source.layerCount) |index| {
            const n: u32 = @intCast(index);
            c.lpVtbl.*.CopySubresourceRegion1.?(
                c,
                resourceOf(to),
                target.mipLevel + (target.baseArrayLayer + n) * to.levels,
                @intCast(region.dstOffset.x),
                @intCast(region.dstOffset.y),
                0,
                resourceOf(from),
                source.mipLevel + (source.baseArrayLayer + n) * from.levels,
                if (plain) &box else null,
                0,
            );
        }
    }
};

fn clearSlot(in: *Inputs, at: usize) void {
    in.images[at] = null;
    in.views[at] = null;
    in.fresh_views.add(@intCast(at));
}

fn copies(given: *const port.Blit) bool {
    const plain = given.from.samples == 1 and given.to.samples == 1;
    return plain and given.from.format == given.to.format and feeds.isCopy(&given.region);
}

fn sizeOf(image: *const port.Image, level: u32) [2]u32 {
    return formats.levelSize(.{ image.width, image.height }, level);
}

fn spanOf(buffer: *const port.Buffer, at: u64, size: u64, offset: u32) feeds.Span {
    const from = @min(at + offset, buffer.size);
    return .{ .from = from, .to = from + @min(size, buffer.size - from) };
}

fn streamOf(buffer: *const port.Buffer, at: u64) Stream {
    return .{ .buffer = buffer.eleven.resource, .at = @intCast(at) };
}

fn rectOf(area: vk.VkRect2D) direct.D3D11_RECT {
    const wide: i32 = @intCast(area.extent.width);
    const high: i32 = @intCast(area.extent.height);
    return .{
        .left = area.offset.x,
        .top = area.offset.y,
        .right = area.offset.x +| wide,
        .bottom = area.offset.y +| high,
    };
}

fn viewportOf(spot: [4]i32) direct.D3D11_VIEWPORT {
    return .{
        .TopLeftX = @floatFromInt(spot[0]),
        .TopLeftY = @floatFromInt(spot[1]),
        .Width = @floatFromInt(spot[2]),
        .Height = @floatFromInt(spot[3]),
        .MaxDepth = 1,
    };
}

fn boxOf(form: formats.Form, at: vk.VkOffset3D, size: vk.VkExtent3D) direct.D3D11_BOX {
    const x: u32 = @intCast(at.x);
    const y: u32 = @intCast(at.y);
    return .{
        .left = x,
        .top = y,
        .right = x + form.wide(size.width),
        .bottom = y + form.wide(size.height),
        .back = 1,
    };
}

fn resourceOf(image: *const port.Image) ?*Resource {
    if (image.chain) |chain| return @ptrCast(chain.eleven.back);
    return @ptrCast(image.eleven.texture);
}

fn colorOf(view: *const port.View) ?*Color {
    if (view.image.chain) |chain| return chain.eleven.color;
    return view.eleven.color;
}

const testing = std.testing;

test "a bound range ends with its buffer, also for the whole size and a dynamic offset" {
    const buffer: port.Buffer = .{ .size = 1000, .usage = 0 };
    const whole = spanOf(&buffer, 200, vk.VK_WHOLE_SIZE, 300);
    try testing.expectEqual(feeds.Span{ .from = 500, .to = 1000 }, whole);
    const small = spanOf(&buffer, 0, 100, 256);
    try testing.expectEqual(feeds.Span{ .from = 256, .to = 356 }, small);
    const past = spanOf(&buffer, 900, 100, 256);
    try testing.expectEqual(past.from, past.to);
}

test "a box of blocks covers whole blocks in a level below the size of a block" {
    const form = formats.of(vk.VK_FORMAT_BC7_UNORM_BLOCK).?;
    const box = boxOf(form, .{ .x = 4 }, .{ .width = 1, .height = 2, .depth = 1 });
    try testing.expect(box.left == 4 and box.top == 0);
    try testing.expect(box.right == 8 and box.bottom == 4);
}
