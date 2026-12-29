// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const Ref = *anyopaque;
const Guid = extern struct {
    a: u32,
    b: u16,
    c: u16,
    data: [8]u8,
};

const resource1 = Guid{
    .a = 0x30961379,
    .b = 0x4609,
    .c = 0x4a41,
    .data = .{ 0x99, 0x8e, 0x54, 0xfe, 0x56, 0x7e, 0xe0, 0xc1 },
};
const Tile = extern struct {
    width: u32 = 48,
    height: u32 = 32,
    mips: u32 = 1,
    layers: u32 = 1,
    format: u32 = 87,
    samples: u32 = 1,
    quality: u32 = 0,
    usage: u32 = 0,
    bind: u32 = 0x28,
    cpu: u32 = 0,
    misc: u32 = 2,
};

const Initial = extern struct {
    address: *const anyopaque,
    pitch: u32 = 48 * 4,
    slice: u32 = 0,
};

extern "d3d11" fn D3D11CreateDevice(
    ?Ref,
    u32,
    ?Ref,
    u32,
    ?[*]const u32,
    u32,
    u32,
    *Ref,
    ?*u32,
    *Ref,
) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(Ref) callconv(.winapi) i32;

fn method(obj: Ref, index: usize, comptime Sig: type) *const Sig {
    const table: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj));
    return @ptrCast(table.*[index]);
}

fn drop(object: Ref) void {
    const release = method(object, 2, fn (Ref) callconv(.winapi) u32);
    _ = release(object);
}

const Publisher = struct {
    device: Ref,
    context: Ref,

    fn open() !Publisher {
        var p: Publisher = undefined;
        const make = D3D11CreateDevice;
        const result = make(null, 1, null, 0x21, null, 0, 7, &p.device, null, &p.context);
        if (result < 0) return error.Producer;
        return p;
    }

    fn finish(p: Publisher, io: std.Io) !void {
        const Query = fn (Ref, *const [2]u32, *Ref) callconv(.winapi) i32;
        var event: Ref = undefined;
        if (method(p.device, 24, Query)(p.device, &.{ 0, 0 }, &event) < 0) return error.Query;
        defer drop(event);
        const end = method(p.context, 28, fn (Ref, Ref) callconv(.winapi) void);
        const flush = method(p.context, 111, fn (Ref) callconv(.winapi) void);
        const Read = fn (Ref, Ref, ?Ref, u32, u32) callconv(.winapi) i32;
        const read = method(p.context, 29, Read);
        end(p.context, event);
        flush(p.context);
        const start = std.Io.Clock.awake.now(io);
        const limit = start.toNanoseconds() + 5_000_000_000;
        while (std.Io.Clock.awake.now(io).toNanoseconds() < limit) {
            const code = read(p.context, event, null, 0, 1);
            if (code < 0) return error.Query;
            if (code == 0) return;
            try std.Io.sleep(io, .fromMilliseconds(1), .awake);
        }
        return error.Timeout;
    }

    fn close(p: Publisher) void {
        drop(p.context);
        drop(p.device);
    }
};

fn share(tex: Ref, nt: bool) !Ref {
    const Query = fn (Ref, *const Guid, *Ref) callconv(.winapi) i32;
    var resource: Ref = undefined;
    if (method(tex, 0, Query)(tex, &resource1, &resource) < 0) return error.Interface;
    defer drop(resource);
    var handle: Ref = undefined;
    if (nt) {
        const Create = fn (Ref, ?Ref, u32, ?Ref, *Ref) callconv(.winapi) i32;
        const create = method(resource, 13, Create);
        if (create(resource, null, 0x80000001, null, &handle) < 0) return error.CreateShared;
    } else {
        const Get = fn (Ref, *Ref) callconv(.winapi) i32;
        if (method(resource, 8, Get)(resource, &handle) < 0) return error.GetShared;
    }
    return handle;
}

pub fn testTexture(probe: anytype, nt: bool) !void {
    if (@import("builtin").os.tag != .windows) return error.RequiresWindows;
    const p = try Publisher.open();
    defer p.close();
    const cv = probe.host.canvas;
    if (try cv.tapped() != null) return error.StaleTap;
    const io = probe.out.io;
    const Create = fn (Ref, *const Tile, *const Initial, *Ref) callconv(.winapi) i32;
    const create = method(p.device, 5, Create);
    const desc = Tile{ .misc = if (nt) 0x900 else 2 };
    const area = zui.Rect{ .x = 32, .y = 20, .w = 48, .h = 32 };
    const a = [4]u8{ 49, 119, 240, 255 };
    const b = [4]u8{ 227, 71, 106, 255 };
    const clock = std.Io.Clock.awake;
    for (0..4) |i| {
        const value = if (i % 2 == 0) a else b;
        const pixels: [32 * 48][4]u8 = @splat(value);
        const initial = Initial{ .address = &pixels };
        var texture: Ref = undefined;
        if (create(p.device, &desc, &initial, &texture) < 0) return error.SourceTexture;
        defer drop(texture);
        try p.finish(io);
        const handle = try share(texture, nt);
        defer if (nt) {
            _ = CloseHandle(handle);
        };
        const external = zui.ExternalTexture{
            .width = desc.width,
            .height = desc.height,
            .format = .bgra8,
            .handle = .{ .dxgi_shared = .{ .handle = @intFromPtr(handle), .nt_handle = nt } },
        };
        try cv.importExternal("feed", external);
        defer cv.dropPicture("feed");
        const s = cv.scene(0);
        s.begin();
        s.item(1, .{ .picture = .{ .key = "feed", .rect = area } });
        s.end();
        cv.damage(area);
        const begin = clock.now(io).toNanoseconds();
        while (true) {
            const frame = cv.frame(1_000_000_000 + 16_666_667 * i, .{ 0, 0, 0, 1 });
            if (frame.drawn) break;
            if (!frame.more or clock.now(io).toNanoseconds() - begin > 5_000_000_000) {
                return error.NotShown;
            }
            try probe.host.pump();
            try std.Io.sleep(io, .fromMilliseconds(1), .awake);
        }
        const hash = try probe.read(.fixed, @intCast(i), 0);
        const x = (36 * probe.host.size.width + 56) * 4;
        const actual = probe.snapshot[x..][0..4].*;
        try probe.out.send("external,{d},{d},{x},{x},{x}", .{
            @intFromBool(nt), i, hash, @as(u32, @bitCast(value)), @as(u32, @bitCast(actual)),
        });
        if (!std.meta.eql(value, actual)) return error.WrongPixel;
    }
}
