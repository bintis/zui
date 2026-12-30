// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const direct = @import("direct");
const vk = @import("vulkan");
const port = @import("port.zig");
const formats = @import("formats.zig");
const com = @import("d3d11_com.zig");
const feeds = @import("d3d11_feed.zig");

const Allocator = std.mem.Allocator;
const Failure = port.Failure;
const Resource = direct.ID3D11Resource;

const plate_age = 240;
const plate_step = 64 << 10;

const Shape = struct { format: u32, width: u32, height: u32 };
const Plate = struct { resource: *Resource, shape: Shape, ticket: u64 };
const Open = struct { image: *const port.Image, level: u32, layer: u32, plate: *Plate };

const Reading = struct {
    ticket: u64,
    plate: *Plate,
    to: *port.Buffer,
    at: u64,
    left: u32,
    top: u32,
    sheet: feeds.Sheet,
};

pub const Reads = struct {
    gpa: Allocator,
    device: com.Device,
    context: com.Context,
    plates: std.ArrayList(*Plate) = .empty,
    waiting: std.ArrayList(Reading) = .empty,
    open: ?Open = null,
    done: u64 = 0,

    pub fn close(r: *Reads) void {
        for (r.plates.items) |plate| r.drop(plate);
        r.plates.deinit(r.gpa);
        r.waiting.deinit(r.gpa);
    }

    pub fn image(
        r: *Reads,
        ticket: u64,
        texture: ?*Resource,
        from: *const port.Image,
        to: *port.Buffer,
        region: *const vk.VkBufferImageCopy,
    ) Failure!void {
        const form = formats.of(from.format) orelse return com.refuse("a read of a strange format");
        const part = &region.imageSubresource;
        const size = formats.levelSize(.{ from.width, from.height }, part.mipLevel);
        const shape: Shape = .{ .format = form.resource, .width = size[0], .height = size[1] };
        const sheet: feeds.Sheet = .of(form, region);
        const x: u32 = @intCast(region.imageOffset.x);
        const y: u32 = @intCast(region.imageOffset.y);
        const box: direct.D3D11_BOX = .{
            .left = x,
            .top = y,
            .right = x + form.wide(region.imageExtent.width),
            .bottom = y + form.wide(region.imageExtent.height),
            .back = 1,
        };
        const c = r.context;
        for (0..part.layerCount) |index| {
            const n: u32 = @intCast(index);
            const layer = part.baseArrayLayer + n;
            const plate = try r.shared(ticket, from, part.mipLevel, layer, shape);
            const sub = part.mipLevel + layer * from.levels;
            const copy = c.lpVtbl.*.CopySubresourceRegion.?;
            copy(c, plate.resource, 0, x, y, 0, texture, sub, &box);
            try r.waiting.append(r.gpa, .{
                .ticket = ticket,
                .plate = plate,
                .to = to,
                .at = region.bufferOffset + sheet.layer * n,
                .left = form.pitch(x),
                .top = form.rows(y),
                .sheet = sheet,
            });
        }
    }

    pub fn buffer(
        r: *Reads,
        ticket: u64,
        from: ?*Resource,
        to: *port.Buffer,
        region: *const vk.VkBufferCopy,
    ) Failure!void {
        const size: u32 = @intCast(region.size);
        const plate = try r.plateOf(ticket, .{
            .format = 0,
            .width = std.mem.alignForward(u32, size, plate_step),
            .height = 1,
        });
        const left: u32 = @intCast(region.srcOffset);
        const box: direct.D3D11_BOX = .{
            .left = left,
            .right = left + size,
            .bottom = 1,
            .back = 1,
        };
        const c = r.context;
        c.lpVtbl.*.CopySubresourceRegion.?(c, plate.resource, 0, 0, 0, 0, from, 0, &box);
        try r.waiting.append(r.gpa, .{
            .ticket = ticket,
            .plate = plate,
            .to = to,
            .at = region.dstOffset,
            .left = 0,
            .top = 0,
            .sheet = .{ .row = size, .pitch = size, .rows = 1, .layer = size },
        });
    }

    pub fn finish(r: *Reads, done: u64) void {
        r.done = done;
        var kept: usize = 0;
        for (r.waiting.items) |one| {
            if (one.ticket > done) {
                r.waiting.items[kept] = one;
                kept += 1;
            } else r.lift(&one) catch {};
        }
        r.waiting.shrinkRetainingCapacity(kept);
    }

    pub fn forget(r: *Reads, gone: *const port.Buffer) void {
        var at: usize = 0;
        while (at < r.waiting.items.len) {
            if (r.waiting.items[at].to == gone) _ = r.waiting.orderedRemove(at) else at += 1;
        }
    }

    fn lift(r: *Reads, one: *const Reading) Failure!void {
        const c = r.context;
        const resource = one.plate.resource;
        var found: direct.D3D11_MAPPED_SUBRESOURCE = .{};
        const map = c.lpVtbl.*.Map.?;
        try com.check("Map of a read", map(c, resource, 0, direct.D3D11_MAP_READ, 0, &found));
        defer c.lpVtbl.*.Unmap.?(c, resource, 0);
        const from: [*]const u8 = @ptrCast(found.pData orelse return);
        const host = one.to.host orelse return;
        const room = host.bytes[@intCast(one.to.at + one.at)..];
        const sheet = &one.sheet;
        for (0..sheet.rows) |row| {
            const start = (row + one.top) * found.RowPitch + one.left;
            @memcpy(room[row * sheet.pitch ..][0..sheet.row], from[start..][0..sheet.row]);
        }
    }

    fn shared(
        r: *Reads,
        ticket: u64,
        from: *const port.Image,
        level: u32,
        layer: u32,
        shape: Shape,
    ) Failure!*Plate {
        if (r.open) |*open| {
            const same = open.image == from and open.level == level and open.layer == layer;
            if (same) return open.plate;
        }
        const plate = try r.plateOf(ticket, shape);
        r.open = .{ .image = from, .level = level, .layer = layer, .plate = plate };
        return plate;
    }

    fn plateOf(r: *Reads, ticket: u64, shape: Shape) Failure!*Plate {
        var found: ?*Plate = null;
        var at: usize = 0;
        while (at < r.plates.items.len) {
            const one = r.plates.items[at];
            const free = one.ticket <= r.done;
            if (free and found == null and std.meta.eql(one.shape, shape)) {
                found = one;
            } else if (free and one.ticket + plate_age < ticket) {
                r.drop(r.plates.swapRemove(at));
                continue;
            }
            at += 1;
        }
        const plate = found orelse try r.make(shape);
        plate.ticket = ticket;
        return plate;
    }

    fn make(r: *Reads, shape: Shape) Failure!*Plate {
        try r.plates.ensureUnusedCapacity(r.gpa, 1);
        const plate = try r.gpa.create(Plate);
        errdefer r.gpa.destroy(plate);
        const d = r.device;
        var made: ?*Resource = null;
        if (shape.format == 0) {
            const desc: direct.D3D11_BUFFER_DESC = .{
                .ByteWidth = shape.width,
                .Usage = direct.D3D11_USAGE_STAGING,
                .CPUAccessFlags = direct.D3D11_CPU_ACCESS_READ,
            };
            const create = d.lpVtbl.*.CreateBuffer.?;
            try com.check("CreateBuffer of a read", create(d, &desc, null, @ptrCast(&made)));
        } else {
            const desc: direct.D3D11_TEXTURE2D_DESC = .{
                .Width = shape.width,
                .Height = shape.height,
                .MipLevels = 1,
                .ArraySize = 1,
                .Format = shape.format,
                .SampleDesc = .{ .Count = 1 },
                .Usage = direct.D3D11_USAGE_STAGING,
                .CPUAccessFlags = direct.D3D11_CPU_ACCESS_READ,
            };
            const create = d.lpVtbl.*.CreateTexture2D.?;
            try com.check("CreateTexture2D of a read", create(d, &desc, null, @ptrCast(&made)));
        }
        plate.* = .{ .resource = made.?, .shape = shape, .ticket = 0 };
        r.plates.appendAssumeCapacity(plate);
        return plate;
    }

    fn drop(r: *Reads, plate: *Plate) void {
        com.release(plate.resource);
        r.gpa.destroy(plate);
    }
};
