// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const port = @import("port.zig");
const formats = @import("formats.zig");
const com = @import("d3d12_com.zig");
const memory = @import("d3d12_memory.zig");
const pipelines = @import("d3d12_pipeline.zig");
const state = @import("d3d12_state.zig");
const gpus = @import("d3d12_gpu.zig");

const d = com.d;
const Gpu = gpus.Gpu;
const Room = memory.Room;
const Span = state.Span;
const every_part = std.math.maxInt(u32);
const barriers_most = 64;
const marks_most = 64;
const pitch_step = 256;
const place_step = 512;
const all_sets = (1 << port.sets_most) - 1;

const Bound = struct { set: *port.Set, offsets: [port.offsets_most]u32 };
const Place = struct { buffer: *port.Buffer, at: u64 };
const Mark = struct { stamps: *port.Stamps, first: u32, count: u32 };
const Blit = extern struct { source: [4]f32, level: f32 = 0, layer: f32 = 0 };

const Stale = struct {
    pipeline: bool = true,
    vertices: bool = true,
    indices: bool = true,
    window: bool = true,
    base: bool = true,
    sets: u8 = 0,
};

const Sink = struct {
    turn_of: *Turn,
    image: *port.Image,

    pub fn turn(s: Sink, part: ?u32, from: u32, to: u32) void {
        const t = s.turn_of;
        t.barrier(s.image.twelve.resource.?, part orelse every_part, from, to);
        if (from & state.shader != 0 and to & state.shader == 0) t.g.moved += 1;
    }
};

pub const Turn = struct {
    g: *Gpu,
    list: *d.ID3D12GraphicsCommandList1,
    ticket: u64,
    barriers: [barriers_most]d.D3D12_RESOURCE_BARRIER = undefined,
    waiting: u32 = 0,
    pass: ?*const port.Pass = null,
    pipeline: ?*port.Pipeline = null,
    sets: [port.sets_most]?Bound = @splat(null),
    vertices: ?Place = null,
    indices: ?Place = null,
    viewport: vk.VkViewport = .{},
    scissor: vk.VkRect2D = .{},
    pushed: [port.push_most]u8 align(4) = @splat(0),
    low: u32 = 0,
    high: u32 = 0,
    reach: u32 = 0,
    base: [2]i32 = @splat(0),
    state: ?*d.ID3D12PipelineState = null,
    root: ?*const pipelines.Root = null,
    topology: u32 = 0,
    stride: u32 = 0,
    stale: Stale = .{},
    calm: u64 = 0,
    marks: [marks_most]Mark = undefined,
    mark_count: usize = 0,
    shown: [8]*port.Image = undefined,
    shown_count: usize = 0,

    pub fn run(t: *Turn, commands: *const port.Commands) void {
        for (commands.list.items) |*command| switch (command.*) {
            .begin => |pass| t.begin(pass),
            .end => t.end(),
            .pipeline => |one| {
                t.stale.pipeline = t.stale.pipeline or t.pipeline != one;
                t.pipeline = one;
            },
            .set => |*one| t.bind(one.slot, one.set, one.offsets),
            .vertices => |one| {
                t.vertices = .{ .buffer = one.buffer, .at = one.at };
                t.stale.vertices = true;
            },
            .indices => |one| {
                t.indices = .{ .buffer = one.buffer, .at = one.at };
                t.stale.indices = true;
            },
            .push => |one| t.push(one.at, one.bytes),
            .draw => |one| {
                if (!t.ready(.{ @bitCast(one.first), @bitCast(one.first_instance) })) continue;
                const list = t.list;
                const first = one.first_instance;
                const call = list.lpVtbl.*.DrawInstanced.?;
                call(list, one.count, one.instances, one.first, first);
            },
            .draw_indexed => |one| {
                if (!t.ready(.{ one.base, @bitCast(one.first_instance) })) continue;
                const list = t.list;
                const first = one.first_instance;
                const call = list.lpVtbl.*.DrawIndexedInstanced.?;
                call(list, one.count, one.instances, one.first, one.base, first);
            },
            .viewport => |one| {
                t.stale.window = t.stale.window or !std.meta.eql(t.viewport, one);
                t.viewport = one;
            },
            .scissor => |one| {
                t.stale.window = t.stale.window or !std.meta.eql(t.scissor, one);
                t.scissor = one;
            },
            .copy_buffer => |*one| t.copyBuffer(one.from, one.to, &one.region),
            .fill_image => |*one| t.fillImage(one.from, one.to, &one.region),
            .read_image => |*one| t.readImage(one.from, one.to, &one.region),
            .copy_image => |*one| t.copyImage(one.from, one.to, &one.region),
            .blit => |one| t.blit(one),
            .clear => |*one| t.clear(one.image, &one.color, .{
                .level = one.level,
                .levels = one.levels,
                .layer = one.layer,
                .layers = one.layers,
            }),
            .stamp => |one| t.stamp(one.stamps, one.index),
            .run => |one| t.run(one),
        };
    }

    pub fn close(t: *Turn) void {
        for (t.shown[0..t.shown_count]) |image| t.move(image, spanOf(image), state.rest);
        t.flush();
        const list = t.list;
        for (t.marks[0..t.mark_count]) |mark| {
            const own = &mark.stamps.twelve;
            const kind = d.D3D12_QUERY_TYPE_TIMESTAMP;
            const at = @as(u64, mark.first) * @sizeOf(u64);
            const resolve = list.lpVtbl.*.ResolveQueryData.?;
            resolve(list, own.heap.?, kind, mark.first, mark.count, own.room.resource.?, at);
        }
    }

    fn barrier(t: *Turn, resource: *d.ID3D12Resource, part: u32, from: u32, to: u32) void {
        if (t.waiting == t.barriers.len) t.flush();
        t.barriers[t.waiting] = .{
            .Type = d.D3D12_RESOURCE_BARRIER_TYPE_TRANSITION,
            .Flags = d.D3D12_RESOURCE_BARRIER_FLAG_NONE,
            .unnamed_0 = .{ .Transition = .{
                .pResource = resource,
                .Subresource = part,
                .StateBefore = from,
                .StateAfter = to,
            } },
        };
        t.waiting += 1;
    }

    fn flush(t: *Turn) void {
        if (t.waiting == 0) return;
        t.list.lpVtbl.*.ResourceBarrier.?(t.list, t.waiting, &t.barriers);
        t.waiting = 0;
    }

    fn move(t: *Turn, image: *port.Image, span: Span, want: u32) void {
        const parts = &image.twelve.parts;
        if (!parts.split and state.holds(parts.whole, want)) return;
        if (image.chain != null and want != state.rest) t.show(image);
        const size = [2]u32{ image.levels, image.layers };
        const sink: Sink = .{ .turn_of = t, .image = image };
        parts.move(t.g.gpa, size, span, want, sink) catch com.once("no memory for image states");
    }

    fn show(t: *Turn, image: *port.Image) void {
        for (t.shown[0..t.shown_count]) |known| if (known == image) return;
        if (t.shown_count == t.shown.len) return;
        t.shown[t.shown_count] = image;
        t.shown_count += 1;
    }

    fn need(t: *Turn, room: *Room, want: u32) void {
        if (room.fixed) return;
        if (room.ticket != t.ticket) {
            room.ticket = t.ticket;
            room.state = state.rest;
            room.firm = false;
        }
        if (state.holds(room.state, want)) return;
        const reads = state.isRead(want);
        const kept = reads and state.isRead(room.state);
        if (!room.firm and (room.state == state.rest or kept)) {
            room.state |= want;
            return;
        }
        const after = if (reads) state.every_read else want;
        t.barrier(room.resource.?, every_part, room.state, after);
        if (!reads) t.g.moved += 1;
        room.state = after;
        room.firm = true;
    }

    fn bind(t: *Turn, slot: u32, set: *port.Set, offsets: [port.offsets_most]u32) void {
        if (t.sets[slot]) |*known| {
            if (known.set == set and std.mem.eql(u32, &known.offsets, &offsets)) return;
        }
        t.sets[slot] = if (t.g.prepare(set)) .{ .set = set, .offsets = offsets } else null;
        t.stale.sets |= @as(u8, 1) << @intCast(slot);
    }

    fn push(t: *Turn, at: u32, bytes: []const u8) void {
        const past = at + @as(u32, @intCast(bytes.len));
        @memcpy(t.pushed[at..past], bytes);
        t.low = if (t.low == t.high) at else @min(t.low, at);
        t.high = @max(t.high, past);
        t.reach = @max(t.reach, past);
    }

    fn settle(t: *Turn, root: *const pipelines.Root) bool {
        for (root.reads[0..root.read_count]) |*read| {
            const bound = if (t.sets[read.set]) |*one| one else {
                com.once("a draw without its descriptor set is left out");
                return false;
            };
            for (bound.set.held[read.first..][0..read.count]) |*held| switch (held.*) {
                .none => {},
                .texture => |one| t.move(one.view.image, spanOfView(one.view), read.want),
                .buffer => |one| t.need(gpus.roomOf(one.buffer), read.want),
            };
        }
        if (t.vertices) |one| t.need(gpus.roomOf(one.buffer), state.constants);
        if (t.indices) |one| t.need(gpus.roomOf(one.buffer), state.indices);
        t.calm = t.g.moved;
        return true;
    }

    fn ready(t: *Turn, base: [2]i32) bool {
        const pipeline = t.pipeline orelse {
            com.once("a draw without a pipeline is left out");
            return false;
        };
        const own = &pipeline.twelve;
        const root = own.root orelse {
            com.once("a draw whose pipeline has no root signature is left out");
            return false;
        };
        const list = t.list;
        const calls = list.lpVtbl;
        if (t.stale.pipeline) {
            t.stale.pipeline = false;
            if (t.state != own.state) calls.*.SetPipelineState.?(list, own.state);
            if (t.topology != own.topology) {
                calls.*.IASetPrimitiveTopology.?(list, own.topology);
            }
            if (t.stride != own.stride) t.stale.vertices = true;
            if (t.root != root) {
                calls.*.SetGraphicsRootSignature.?(list, root.signature);
                t.stale.sets = all_sets;
                t.stale.base = true;
                t.low = 0;
                t.high = t.reach;
            }
            t.state = own.state;
            t.topology = own.topology;
            t.stride = own.stride;
            t.root = root;
        }
        const placed = t.stale.vertices or t.stale.indices or t.stale.sets != 0;
        if ((placed or t.calm != t.g.moved) and !t.settle(root)) return false;
        t.flush();
        if (t.stale.sets != 0) t.layTables(root);
        if (t.low < t.high) t.layPush(root);
        if (root.base) |slot| if (t.stale.base or !std.mem.eql(i32, &t.base, &base)) {
            calls.*.SetGraphicsRoot32BitConstants.?(list, slot, base.len, &base, 0);
            t.base = base;
            t.stale.base = false;
        };
        if (t.stale.vertices or t.stale.indices) t.layGeometry();
        if (t.stale.window) t.layWindow();
        return true;
    }

    fn layTables(t: *Turn, root: *const pipelines.Root) void {
        const list = t.list;
        const calls = list.lpVtbl;
        for (root.params[0..root.count], root.first..) |*param, at| {
            if ((t.stale.sets >> @intCast(param.set)) & 1 == 0) continue;
            const bound = if (t.sets[param.set]) |*one| one else continue;
            const own = &bound.set.twelve;
            const slot: c_uint = @intCast(at);
            const table = calls.*.SetGraphicsRootDescriptorTable.?;
            switch (param.kind) {
                .texture => table(list, slot, t.g.views.seenAt(own.place orelse continue)),
                .sampler => {
                    const first = own.samplers orelse continue;
                    table(list, slot, t.g.samplers.heap.seenAt(first));
                },
                .constants => calls.*.SetGraphicsRootConstantBufferView.?(
                    list,
                    slot,
                    addressOf(bound, param),
                ),
                .bytes => calls.*.SetGraphicsRootShaderResourceView.?(
                    list,
                    slot,
                    addressOf(bound, param),
                ),
            }
        }
        t.stale.sets = 0;
    }

    fn layPush(t: *Turn, root: *const pipelines.Root) void {
        const past = @min(t.high, root.plan.push_words * 4);
        const list = t.list;
        const call = list.lpVtbl.*.SetGraphicsRoot32BitConstants.?;
        if (t.low < past) for (root.push[0..root.push_count]) |slot| {
            call(list, slot, (past - t.low + 3) / 4, &t.pushed[t.low], t.low / 4);
        };
        t.low = 0;
        t.high = 0;
    }

    fn layGeometry(t: *Turn) void {
        const list = t.list;
        const calls = list.lpVtbl;
        const most = std.math.maxInt(u32);
        if (t.vertices) |one| if (t.stale.vertices and t.stride != 0) {
            const view: d.D3D12_VERTEX_BUFFER_VIEW = .{
                .BufferLocation = gpus.addressOf(one.buffer) + one.at,
                .SizeInBytes = @intCast(@min(one.buffer.size - one.at, most)),
                .StrideInBytes = t.stride,
            };
            calls.*.IASetVertexBuffers.?(list, 0, 1, &view);
        };
        if (t.indices) |one| if (t.stale.indices) {
            const view: d.D3D12_INDEX_BUFFER_VIEW = .{
                .BufferLocation = gpus.addressOf(one.buffer) + one.at,
                .SizeInBytes = @intCast(@min(one.buffer.size - one.at, most)),
                .Format = formats.index_format,
            };
            calls.*.IASetIndexBuffer.?(list, &view);
        };
        t.stale.vertices = false;
        t.stale.indices = false;
    }

    fn layWindow(t: *Turn) void {
        const from = &t.viewport;
        const viewport: d.D3D12_VIEWPORT = .{
            .TopLeftX = from.x,
            .TopLeftY = from.y,
            .Width = from.width,
            .Height = from.height,
            .MinDepth = from.minDepth,
            .MaxDepth = from.maxDepth,
        };
        const rect = rectOf(&t.scissor);
        const list = t.list;
        list.lpVtbl.*.RSSetViewports.?(list, 1, &viewport);
        list.lpVtbl.*.RSSetScissorRects.?(list, 1, &rect);
        t.stale.window = false;
    }

    fn begin(t: *Turn, pass: *const port.Pass) void {
        t.pass = pass;
        var colors: [port.colors_most]d.D3D12_CPU_DESCRIPTOR_HANDLE = undefined;
        var count: u32 = 0;
        for (&pass.colors) |*given| {
            const target = if (given.*) |*one| one else break;
            t.move(target.view.image, spanOfView(target.view), state.target);
            colors[count] = t.g.targetOf(target.view) orelse break;
            count += 1;
        }
        var depth: ?d.D3D12_CPU_DESCRIPTOR_HANDLE = null;
        if (pass.depth) |*target| {
            const seen = state.depth_read | state.shader;
            const want: u32 = if (target.read_only) seen else state.depth_write;
            t.move(target.view.image, spanOfView(target.view), want);
            depth = t.g.depthOf(target.view, target.read_only);
        }
        t.flush();
        const list = t.list;
        const calls = list.lpVtbl;
        const deep: [*c]const d.D3D12_CPU_DESCRIPTOR_HANDLE = if (depth) |*one| one else null;
        calls.*.OMSetRenderTargets.?(list, count, &colors, 0, deep);
        const rect = rectOf(&pass.area);
        for (pass.colors[0..count], colors[0..count]) |*given, handle| {
            const target = &given.*.?;
            if (!target.clears) continue;
            const part = @intFromBool(!covers(&pass.area, target.view));
            calls.*.ClearRenderTargetView.?(list, handle, &target.clear, part, &rect);
        }
        if (pass.depth) |*target| if (target.clears) {
            const part = @intFromBool(!covers(&pass.area, target.view));
            const flags = d.D3D12_CLEAR_FLAG_DEPTH;
            const value = target.clear[0];
            const handle = depth orelse return;
            calls.*.ClearDepthStencilView.?(list, handle, flags, value, 0, part, &rect);
        };
    }

    fn end(t: *Turn) void {
        const pass = t.pass orelse return;
        t.pass = null;
        for (&pass.colors) |*given| {
            const target = if (given.*) |*one| one else break;
            const to = target.resolve orelse continue;
            t.resolveColor(target.view, to, &pass.area);
        }
        if (pass.depth) |*target| {
            if (target.resolve) |to| t.resolveDepth(target.view, to, &pass.area);
        }
    }

    fn resolveColor(t: *Turn, from: *port.View, to: *port.View, area: *const vk.VkRect2D) void {
        t.move(from.image, spanOfView(from), state.resolve_from);
        t.move(to.image, spanOfView(to), state.resolve_to);
        t.flush();
        const list = t.list;
        const calls = list.lpVtbl;
        const source = from.image.twelve.resource.?;
        const goal = to.image.twelve.resource.?;
        const form = formats.of(to.format) orelse return;
        const parts = .{ partOf(to.image, to.level, to.layer), partOf(from.image, 0, from.layer) };
        if (covers(area, to)) {
            const every = calls.*.ResolveSubresource.?;
            return every(list, goal, parts[0], source, parts[1], form.view);
        }
        var rect = rectOf(area);
        const x: u32 = @intCast(area.offset.x);
        const y: u32 = @intCast(area.offset.y);
        const some = calls.*.ResolveSubresourceRegion.?;
        const mode = d.D3D12_RESOLVE_MODE_AVERAGE;
        some(list, goal, parts[0], x, y, source, parts[1], &rect, form.view, mode);
    }

    fn resolveDepth(t: *Turn, from: *port.View, to: *port.View, area: *const vk.VkRect2D) void {
        const g = t.g;
        const tool = g.tools.take(g, true, to.format) catch return;
        const place = g.lend(t.ticket) orelse return;
        g.describe(from, g.views.at(place));
        t.move(from.image, spanOfView(from), state.shader);
        t.move(to.image, spanOfView(to), state.depth_write);
        const handle = g.depthOf(to, false) orelse return;
        const size = sizeOf(to.image, to.level);
        t.flush();
        t.list.lpVtbl.*.OMSetRenderTargets.?(t.list, 0, null, 0, &handle);
        t.paint(tool, place, 0, null, .{ .extent = size }, area);
    }

    fn paint(
        t: *Turn,
        tool: *const port.Pipeline,
        place: u32,
        sampler: u32,
        words: ?*const Blit,
        box: vk.VkRect2D,
        cut: *const vk.VkRect2D,
    ) void {
        const list = t.list;
        const calls = list.lpVtbl;
        const own = &tool.twelve;
        const root = own.root orelse return;
        calls.*.SetPipelineState.?(list, own.state);
        calls.*.SetGraphicsRootSignature.?(list, root.signature);
        calls.*.IASetPrimitiveTopology.?(list, own.topology);
        for (root.params[0..root.count], root.first..) |*param, at| {
            const table = calls.*.SetGraphicsRootDescriptorTable.?;
            const slot: c_uint = @intCast(at);
            switch (param.kind) {
                .texture => table(list, slot, t.g.views.seenAt(place)),
                .sampler => table(list, slot, t.g.samplers.heap.seenAt(sampler)),
                .constants, .bytes => {},
            }
        }
        const base = [2]i32{ 0, 0 };
        const push_words = calls.*.SetGraphicsRoot32BitConstants.?;
        if (root.base) |slot| push_words(list, slot, base.len, &base, 0);
        if (words) |given| for (root.push[0..root.push_count]) |slot| {
            push_words(list, slot, @sizeOf(Blit) / 4, given, 0);
        };
        const kept = .{ t.viewport, t.scissor };
        t.viewport = .{
            .x = @floatFromInt(box.offset.x),
            .y = @floatFromInt(box.offset.y),
            .width = @floatFromInt(box.extent.width),
            .height = @floatFromInt(box.extent.height),
            .maxDepth = 1,
        };
        t.scissor = cut.*;
        t.layWindow();
        calls.*.DrawInstanced.?(list, 4, 1, 0, 0);
        t.viewport, t.scissor = kept;
        t.state = null;
        t.root = null;
        t.topology = 0;
        t.stale.pipeline = true;
        t.stale.window = true;
    }

    fn blit(t: *Turn, given: *const port.Blit) void {
        const g = t.g;
        const region = &given.region;
        const from, const to = .{ given.from, given.to };
        const source, const goal = .{ region.srcSubresource, region.dstSubresource };
        const tool = g.tools.take(g, false, to.format) catch return;
        const sampler = g.blitSampler(given.linear) orelse return;
        const size = sizeOf(from, source.mipLevel);
        const wide: f32 = @floatFromInt(size.width);
        const high: f32 = @floatFromInt(size.height);
        const corners = region.srcOffsets;
        const words: Blit = .{ .source = .{
            real(corners[0].x) / wide,
            real(corners[0].y) / high,
            real(corners[1].x - corners[0].x) / wide,
            real(corners[1].y - corners[0].y) / high,
        } };
        const spots = region.dstOffsets;
        const box: vk.VkRect2D = .{
            .offset = .{ .x = spots[0].x, .y = spots[0].y },
            .extent = .{
                .width = @intCast(spots[1].x - spots[0].x),
                .height = @intCast(spots[1].y - spots[0].y),
            },
        };
        for (0..goal.layerCount) |n| {
            const layer: u32 = @intCast(n);
            const place = g.lend(t.ticket) orelse return;
            var view: port.View = .{
                .image = from,
                .format = from.format,
                .array = true,
                .level = source.mipLevel,
                .levels = 1,
                .layer = source.baseArrayLayer + layer,
                .layers = 1,
            };
            g.describe(&view, g.views.at(place));
            t.move(from, spanOfView(&view), state.shader);
            view.image = to;
            view.level = goal.mipLevel;
            view.layer = goal.baseArrayLayer + layer;
            t.move(to, spanOfView(&view), state.target);
            t.flush();
            const handle = g.scratch(to, spanOfView(&view));
            t.list.lpVtbl.*.OMSetRenderTargets.?(t.list, 1, &handle, 0, null);
            t.paint(tool, place, sampler, &words, box, &box);
        }
    }

    fn clear(t: *Turn, image: *port.Image, color: *const [4]f32, span: Span) void {
        t.move(image, span, state.target);
        t.flush();
        const list = t.list;
        for (span.level..span.level + span.levels) |level| {
            const handle = t.g.scratch(image, .{
                .level = @intCast(level),
                .levels = 1,
                .layer = span.layer,
                .layers = span.layers,
            });
            list.lpVtbl.*.ClearRenderTargetView.?(list, handle, color, 0, null);
        }
    }

    fn copyBuffer(
        t: *Turn,
        from: *port.Buffer,
        to: *port.Buffer,
        region: *const vk.VkBufferCopy,
    ) void {
        const source, const goal = .{ gpus.roomOf(from), gpus.roomOf(to) };
        t.need(source, state.copy_from);
        t.need(goal, state.copy_to);
        t.flush();
        const list = t.list;
        list.lpVtbl.*.CopyBufferRegion.?(
            list,
            goal.resource.?,
            to.at + region.dstOffset,
            source.resource.?,
            from.at + region.srcOffset,
            region.size,
        );
    }

    fn fillImage(
        t: *Turn,
        from: *port.Buffer,
        to: *port.Image,
        region: *const vk.VkBufferImageCopy,
    ) void {
        const rows: Rows = Rows.of(to.format, region) orelse return;
        const goal = region.imageSubresource;
        for (0..goal.layerCount) |n| {
            const layer = goal.baseArrayLayer + @as(u32, @intCast(n));
            const start = from.at + region.bufferOffset + n * rows.slice;
            var source: Lay = .{ .at = start, .pitch = rows.pitch };
            if (rows.isStraight(start)) {
                const room = gpus.roomOf(from);
                t.need(room, state.copy_from);
                source.resource = room.resource.?;
            } else {
                const host = from.host orelse
                    return com.once("a device buffer fills an image with rows of another pitch");
                source.pitch = std.mem.alignForward(u32, rows.bytes, pitch_step);
                const piece = t.g.piece(&t.g.uploads, source.pitch * rows.count) orelse return;
                source.resource = piece.resource;
                source.at = piece.at;
                gpus.copyRows(
                    .{ .bytes = piece.bytes, .pitch = source.pitch },
                    .{ .bytes = host.bytes[@intCast(start)..], .pitch = rows.pitch },
                    rows.bytes,
                    rows.count,
                );
            }
            t.move(to, partSpan(goal.mipLevel, layer), state.copy_to);
            t.flush();
            const spot = region.imageOffset;
            const list = t.list;
            const read = source.place(&rows);
            const write = partPlace(to, goal.mipLevel, layer);
            const x, const y = .{ whole(spot.x), whole(spot.y) };
            list.lpVtbl.*.CopyTextureRegion.?(list, &write, x, y, 0, &read, null);
        }
    }

    fn readImage(
        t: *Turn,
        from: *port.Image,
        to: *port.Buffer,
        region: *const vk.VkBufferImageCopy,
    ) void {
        const rows: Rows = Rows.of(from.format, region) orelse return;
        const source = region.imageSubresource;
        for (0..source.layerCount) |n| {
            const layer = source.baseArrayLayer + @as(u32, @intCast(n));
            const start = to.at + region.bufferOffset + n * rows.slice;
            var goal: Lay = .{ .at = start, .pitch = rows.pitch };
            if (rows.isStraight(start)) {
                const room = gpus.roomOf(to);
                t.need(room, state.copy_to);
                goal.resource = room.resource.?;
            } else {
                const host = to.host orelse
                    return com.once("a device buffer takes an image with rows of another pitch");
                goal.pitch = std.mem.alignForward(u32, rows.bytes, pitch_step);
                const piece = t.g.piece(&t.g.returns, goal.pitch * rows.count) orelse return;
                goal.resource = piece.resource;
                goal.at = piece.at;
                t.g.awaitRows(.{
                    .ticket = t.ticket,
                    .from = .{ .bytes = piece.bytes, .pitch = goal.pitch },
                    .to = .{ .bytes = host.bytes[@intCast(start)..], .pitch = rows.pitch },
                    .bytes = rows.bytes,
                    .count = rows.count,
                });
            }
            t.move(from, partSpan(source.mipLevel, layer), state.copy_from);
            t.flush();
            const list = t.list;
            const read = partPlace(from, source.mipLevel, layer);
            const write = goal.place(&rows);
            const part = Part.of(from, source.mipLevel, region.imageOffset, region.imageExtent);
            list.lpVtbl.*.CopyTextureRegion.?(list, &write, 0, 0, 0, &read, part.pointer());
        }
    }

    fn copyImage(
        t: *Turn,
        from: *port.Image,
        to: *port.Image,
        region: *const vk.VkImageCopy,
    ) void {
        const source, const goal = .{ region.srcSubresource, region.dstSubresource };
        for (0..source.layerCount) |n| {
            const more: u32 = @intCast(n);
            const layers = [2]u32{ source.baseArrayLayer + more, goal.baseArrayLayer + more };
            t.move(from, partSpan(source.mipLevel, layers[0]), state.copy_from);
            t.move(to, partSpan(goal.mipLevel, layers[1]), state.copy_to);
            t.flush();
            const read = partPlace(from, source.mipLevel, layers[0]);
            const write = partPlace(to, goal.mipLevel, layers[1]);
            const part = Part.of(from, source.mipLevel, region.srcOffset, region.extent);
            const x, const y = .{ whole(region.dstOffset.x), whole(region.dstOffset.y) };
            const list = t.list;
            list.lpVtbl.*.CopyTextureRegion.?(list, &write, x, y, 0, &read, part.pointer());
        }
    }

    fn stamp(t: *Turn, stamps: *port.Stamps, index: u32) void {
        const own = &stamps.twelve;
        const heap = own.heap orelse return;
        const last = if (t.mark_count > 0) &t.marks[t.mark_count - 1] else null;
        if (last != null and last.?.stamps == stamps and last.?.first + last.?.count == index) {
            last.?.count += 1;
        } else {
            if (t.mark_count == t.marks.len) return com.once("too many runs of time stamps");
            t.marks[t.mark_count] = .{ .stamps = stamps, .first = index, .count = 1 };
            t.mark_count += 1;
        }
        own.tickets[index] = t.ticket;
        t.list.lpVtbl.*.EndQuery.?(t.list, heap, d.D3D12_QUERY_TYPE_TIMESTAMP, index);
    }
};

const Rows = struct {
    format: u32,
    size: [2]u32,
    bytes: u32,
    count: u32,
    pitch: u32,
    slice: u64,

    fn of(format: vk.VkFormat, region: *const vk.VkBufferImageCopy) ?Rows {
        const form = formats.of(format) orelse return null;
        const extent = region.imageExtent;
        const long = if (region.bufferRowLength != 0) region.bufferRowLength else extent.width;
        const tall = if (region.bufferImageHeight != 0) region.bufferImageHeight else extent.height;
        return .{
            .format = form.resource,
            .size = .{ form.wide(extent.width), form.wide(extent.height) },
            .bytes = form.pitch(extent.width),
            .count = form.rows(extent.height),
            .pitch = form.pitch(long),
            .slice = @as(u64, form.pitch(long)) * form.rows(tall),
        };
    }

    fn isStraight(rows: *const Rows, start: u64) bool {
        return rows.pitch % pitch_step == 0 and start % place_step == 0;
    }
};

const Lay = struct {
    resource: *d.ID3D12Resource = undefined,
    at: u64,
    pitch: u32,

    fn place(lay: *const Lay, rows: *const Rows) d.D3D12_TEXTURE_COPY_LOCATION {
        return .{
            .pResource = lay.resource,
            .Type = d.D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT,
            .unnamed_0 = .{ .PlacedFootprint = .{
                .Offset = lay.at,
                .Footprint = .{
                    .Format = rows.format,
                    .Width = rows.size[0],
                    .Height = rows.size[1],
                    .Depth = 1,
                    .RowPitch = lay.pitch,
                },
            } },
        };
    }
};

fn partPlace(image: *const port.Image, level: u32, layer: u32) d.D3D12_TEXTURE_COPY_LOCATION {
    return .{
        .pResource = image.twelve.resource.?,
        .Type = d.D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX,
        .unnamed_0 = .{ .SubresourceIndex = partOf(image, level, layer) },
    };
}

fn partOf(image: *const port.Image, level: u32, layer: u32) u32 {
    return layer * image.levels + level;
}

fn partSpan(level: u32, layer: u32) Span {
    return .{ .level = level, .levels = 1, .layer = layer, .layers = 1 };
}

fn spanOf(image: *const port.Image) Span {
    return .{ .level = 0, .levels = image.levels, .layer = 0, .layers = image.layers };
}

fn spanOfView(view: *const port.View) Span {
    return .{
        .level = view.level,
        .levels = view.levels,
        .layer = view.layer,
        .layers = view.layers,
    };
}

fn sizeOf(image: *const port.Image, level: u32) vk.VkExtent2D {
    const size = formats.levelSize(.{ image.width, image.height }, level);
    return .{ .width = size[0], .height = size[1] };
}

fn covers(area: *const vk.VkRect2D, view: *const port.View) bool {
    const size = sizeOf(view.image, view.level);
    const starts = area.offset.x <= 0 and area.offset.y <= 0;
    return starts and area.extent.width >= size.width and area.extent.height >= size.height;
}

fn rectOf(area: *const vk.VkRect2D) d.D3D12_RECT {
    const wide: i32 = @intCast(area.extent.width);
    const high: i32 = @intCast(area.extent.height);
    return .{
        .left = area.offset.x,
        .top = area.offset.y,
        .right = area.offset.x + wide,
        .bottom = area.offset.y + high,
    };
}

const Part = struct {
    box: ?d.D3D12_BOX,

    fn of(
        image: *const port.Image,
        level: u32,
        corner: vk.VkOffset3D,
        extent: vk.VkExtent3D,
    ) Part {
        const size = sizeOf(image, level);
        if (extent.width == size.width and extent.height == size.height) return .{ .box = null };
        const x, const y = .{ whole(corner.x), whole(corner.y) };
        return .{ .box = .{
            .left = x,
            .top = y,
            .front = 0,
            .right = x + extent.width,
            .bottom = y + extent.height,
            .back = 1,
        } };
    }

    fn pointer(part: *const Part) [*c]const d.D3D12_BOX {
        return if (part.box) |*box| box else null;
    }
};

fn whole(place: i32) u32 {
    return @intCast(place);
}

fn real(value: i32) f32 {
    return @floatFromInt(value);
}

fn addressOf(bound: *const Bound, param: *const pipelines.Param) u64 {
    const held = &bound.set.held[param.held];
    if (held.* != .buffer) return 0;
    const more: u64 = if (param.order) |order| bound.offsets[order] else 0;
    return gpus.addressOf(held.buffer.buffer) + held.buffer.at + more;
}
