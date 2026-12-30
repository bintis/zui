// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const port = @import("port.zig");
const com = @import("d3d12_com.zig");
const state = @import("d3d12_state.zig");

const d = com.d;
const Allocator = std.mem.Allocator;
const Device = d.ID3D12Device;
const page_least = 1 << 20;
const page_kept = 4 << 20;
const piece_step = 512;
const sampler_most = 2048;

pub const Kind = enum { local, upload, shared, returned };

pub const Room = struct {
    resource: ?*d.ID3D12Resource = null,
    address: u64 = 0,
    state: u32 = state.rest,
    ticket: u64 = 0,
    firm: bool = false,
    fixed: bool = false,

    pub fn make(device: *Device, kind: Kind, size: u64) port.Failure!Room {
        const heap: d.D3D12_HEAP_PROPERTIES = switch (kind) {
            .local => .{ .Type = d.D3D12_HEAP_TYPE_DEFAULT },
            .upload => .{ .Type = d.D3D12_HEAP_TYPE_UPLOAD },
            .returned => .{ .Type = d.D3D12_HEAP_TYPE_READBACK },
            .shared => .{
                .Type = d.D3D12_HEAP_TYPE_CUSTOM,
                .CPUPageProperty = d.D3D12_CPU_PAGE_PROPERTY_WRITE_BACK,
                .MemoryPoolPreference = d.D3D12_MEMORY_POOL_L0,
            },
        };
        const desc: d.D3D12_RESOURCE_DESC = .{
            .Dimension = d.D3D12_RESOURCE_DIMENSION_BUFFER,
            .Width = size,
            .Height = 1,
            .DepthOrArraySize = 1,
            .MipLevels = 1,
            .SampleDesc = .{ .Count = 1 },
            .Layout = d.D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
        };
        const start: d.D3D12_RESOURCE_STATES = switch (kind) {
            .local, .shared => d.D3D12_RESOURCE_STATE_COMMON,
            .upload => d.D3D12_RESOURCE_STATE_GENERIC_READ,
            .returned => d.D3D12_RESOURCE_STATE_COPY_DEST,
        };
        var found: ?*anyopaque = null;
        const result = device.lpVtbl.*.CreateCommittedResource.?(
            device,
            &heap,
            d.D3D12_HEAP_FLAG_NONE,
            &desc,
            start,
            null,
            com.idOf(d.ID3D12Resource),
            &found,
        );
        const made = try com.got(d.ID3D12Resource, "CreateCommittedResource", result, found);
        return .{
            .resource = made,
            .address = made.lpVtbl.*.GetGPUVirtualAddress.?(made),
            .fixed = kind == .upload or kind == .returned,
        };
    }

    pub fn map(room: *const Room, size: usize) port.Failure![]align(16) u8 {
        const resource = room.resource.?;
        var bytes: ?*anyopaque = null;
        const result = resource.lpVtbl.*.Map.?(resource, 0, null, &bytes);
        try com.check("ID3D12Resource.Map", result);
        const start: [*]align(16) u8 = @ptrCast(@alignCast(bytes orelse return error.Unsupported));
        return start[0..size];
    }

    pub fn drop(room: *Room) void {
        com.drop(room.resource);
        room.* = .{};
    }
};

pub const Piece = struct { resource: *d.ID3D12Resource, at: u64, bytes: []u8 };

const Page = struct { room: Room, bytes: []u8, used: usize = 0, ticket: u64 = 0 };

pub const Ring = struct {
    kind: Kind,
    pages: std.ArrayList(Page) = .empty,

    pub const Turn = struct { gpa: Allocator, device: *Device, ended: u64, ticket: u64 };

    pub fn take(r: *Ring, turn: Turn, size: usize) port.Failure!Piece {
        const page = r.roomy(turn.ended, size) orelse try r.grow(turn, size);
        const at = page.used;
        page.used = std.mem.alignForward(usize, at + size, piece_step);
        page.ticket = turn.ticket;
        return .{ .resource = page.room.resource.?, .at = at, .bytes = page.bytes[at..][0..size] };
    }

    pub fn trim(r: *Ring, ended: u64) void {
        var at: usize = 0;
        while (at < r.pages.items.len) {
            const page = &r.pages.items[at];
            if (page.ticket > ended or page.bytes.len <= page_kept) {
                at += 1;
                continue;
            }
            page.room.drop();
            _ = r.pages.swapRemove(at);
        }
    }

    pub fn close(r: *Ring, gpa: Allocator) void {
        for (r.pages.items) |*page| page.room.drop();
        r.pages.deinit(gpa);
    }

    fn roomy(r: *Ring, ended: u64, size: usize) ?*Page {
        for (r.pages.items) |*page| {
            if (page.ticket <= ended) page.used = 0;
            if (page.used + size <= page.bytes.len) return page;
        }
        return null;
    }

    fn grow(r: *Ring, turn: Turn, size: usize) port.Failure!*Page {
        try r.pages.ensureUnusedCapacity(turn.gpa, 1);
        const whole = @max(page_least, std.mem.alignForward(usize, size, 1 << 16));
        var room: Room = try .make(turn.device, r.kind, whole);
        errdefer room.drop();
        const bytes = try room.map(whole);
        r.pages.appendAssumeCapacity(.{ .room = room, .bytes = bytes });
        return &r.pages.items[r.pages.items.len - 1];
    }
};

pub const Heap = struct {
    heap: *d.ID3D12DescriptorHeap,
    places: state.Places,
    first: usize,
    seen: u64,
    step: u32,

    pub fn open(
        device: *Device,
        kind: d.D3D12_DESCRIPTOR_HEAP_TYPE,
        count: u32,
        visible: bool,
    ) port.Failure!Heap {
        const desc: d.D3D12_DESCRIPTOR_HEAP_DESC = .{
            .Type = kind,
            .NumDescriptors = count,
            .Flags = if (visible)
                d.D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE
            else
                d.D3D12_DESCRIPTOR_HEAP_FLAG_NONE,
        };
        var found: ?*anyopaque = null;
        const id = com.idOf(d.ID3D12DescriptorHeap);
        const result = device.lpVtbl.*.CreateDescriptorHeap.?(device, &desc, id, &found);
        const heap = try com.got(d.ID3D12DescriptorHeap, "CreateDescriptorHeap", result, found);
        const calls = heap.lpVtbl;
        var first: d.D3D12_CPU_DESCRIPTOR_HANDLE = .{};
        _ = calls.*.GetCPUDescriptorHandleForHeapStart.?(heap, &first);
        var seen: d.D3D12_GPU_DESCRIPTOR_HANDLE = .{};
        if (visible) _ = calls.*.GetGPUDescriptorHandleForHeapStart.?(heap, &seen);
        return .{
            .heap = heap,
            .places = .{ .limit = count },
            .first = first.ptr,
            .seen = seen.ptr,
            .step = device.lpVtbl.*.GetDescriptorHandleIncrementSize.?(device, kind),
        };
    }

    pub fn at(h: *const Heap, place: u32) d.D3D12_CPU_DESCRIPTOR_HANDLE {
        return .{ .ptr = h.first + @as(usize, place) * h.step };
    }

    pub fn seenAt(h: *const Heap, place: u32) d.D3D12_GPU_DESCRIPTOR_HANDLE {
        return .{ .ptr = h.seen + @as(u64, place) * h.step };
    }

    pub fn close(h: *Heap, gpa: Allocator) void {
        com.give(h.heap);
        h.places.deinit(gpa);
    }
};

pub const Samplers = struct {
    heap: Heap,
    known: std.ArrayList(d.D3D12_SAMPLER_DESC) = .empty,
    laid: [sampler_most]u16 = undefined,
    used: u32 = 0,

    pub fn open(device: *Device) port.Failure!Samplers {
        const kind = d.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER;
        return .{ .heap = try .open(device, kind, sampler_most, true) };
    }

    pub fn close(s: *Samplers, gpa: Allocator) void {
        s.heap.close(gpa);
        s.known.deinit(gpa);
    }

    pub fn admit(s: *Samplers, gpa: Allocator, desc: d.D3D12_SAMPLER_DESC) port.Failure!u16 {
        for (s.known.items, 0..) |known, id| if (std.meta.eql(known, desc)) return @intCast(id);
        try s.known.append(gpa, desc);
        return @intCast(s.known.items.len - 1);
    }

    pub fn table(s: *Samplers, device: *Device, ids: []const u16) ?u32 {
        if (std.mem.find(u16, s.laid[0..s.used], ids)) |found| return @intCast(found);
        if (s.used + ids.len > s.laid.len) return null;
        const first = s.used;
        for (ids, s.laid[first..][0..ids.len], first..) |id, *laid, place| {
            const to = s.heap.at(@intCast(place));
            device.lpVtbl.*.CreateSampler.?(device, &s.known.items[id], to);
            laid.* = id;
        }
        s.used += @intCast(ids.len);
        return first;
    }
};
