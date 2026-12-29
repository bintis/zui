// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const Ref = *anyopaque;
const trial = @import("external.zig");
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
    for (0..4) |i| {
        const value = if (i % 2 == 0) trial.first else trial.second;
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
        const Dxgi = @FieldType(zui.ExternalHandle, "dxgi_shared");
        if (@import("options").native_renderer and @hasField(Dxgi, "keys") and !nt) {
            var invalid = external;
            invalid.handle.dxgi_shared.keys = &.{ .acquire = 0, .release = 1 };
            try trial.rejected(cv, invalid, error.Unavailable);
            invalid = external;
            invalid.handle.dxgi_shared.dedicated = false;
            try trial.rejected(cv, invalid, error.Unavailable);
        }
        try trial.show(probe, @intFromBool(nt), i, value);
    }
}

const Mutex = struct {
    object: Ref,

    fn from(texture: Ref) !Mutex {
        const id = Guid{
            .a = 0x9d8e1289,
            .b = 0xd7b3,
            .c = 0x465f,
            .data = .{ 0x81, 0x26, 0x25, 0x0e, 0x34, 0x9a, 0xf8, 0x5d },
        };
        const Query = fn (Ref, *const Guid, *Ref) callconv(.winapi) i32;
        var lock: Ref = undefined;
        if (method(texture, 0, Query)(texture, &id, &lock) < 0) return error.NoMutex;
        return .{ .object = lock };
    }

    fn take(self: Mutex, key: u64, io: std.Io) !void {
        const Acquire = fn (Ref, u64, u32) callconv(.winapi) i32;
        const acquire = method(self.object, 8, Acquire);
        const clock = std.Io.Clock.awake;
        const limit = clock.now(io).toNanoseconds() + 5_000_000_000;
        while (clock.now(io).toNanoseconds() < limit) {
            const result = acquire(self.object, key, 0);
            if (result == 0) return;
            if (result != 258) return error.BrokenMutex;
            try std.Io.sleep(io, .fromMilliseconds(1), .awake);
        }
        return error.MutexTimeout;
    }

    fn send(self: Mutex, key: u64) !void {
        const Release = fn (Ref, u64) callconv(.winapi) i32;
        if (method(self.object, 9, Release)(self.object, key) != 0) return error.Release;
    }
};

fn change(p: Publisher, texture: Ref, color: [4]u8, io: std.Io) !void {
    const Write = fn (Ref, Ref, u32, ?Ref, *const anyopaque, u32, u32) callconv(.winapi) void;
    const bytes: [32 * 48][4]u8 = @splat(color);
    method(p.context, 48, Write)(p.context, texture, 0, null, &bytes, 48 * 4, 0);
    try p.finish(io);
}

pub fn keyed(probe: anytype) !void {
    const request = @FieldType(zui.ExternalHandle, "dxgi_shared");
    if (@import("builtin").os.tag != .windows or !@import("options").native_renderer or
        !@hasField(request, "keys")) return error.RequiresD3D11;
    const p = try Publisher.open();
    defer p.close();
    const cv = probe.host.canvas;
    const io = probe.out.io;
    if (try cv.tapped() != null) return error.StaleTap;
    const desc = Tile{ .misc = 0x900 };
    const Make = fn (Ref, *const Tile, ?*const Initial, *Ref) callconv(.winapi) i32;
    var texture: Ref = undefined;
    if (method(p.device, 5, Make)(p.device, &desc, null, &texture) < 0) return error.Source;
    defer drop(texture);
    const handle = try share(texture, true);
    defer _ = CloseHandle(handle);
    const lock = try Mutex.from(texture);
    defer drop(lock.object);
    const external = zui.ExternalTexture{
        .width = desc.width,
        .height = desc.height,
        .handle = .{ .dxgi_shared = .{
            .handle = @intFromPtr(handle),
            .keys = &.{ .acquire = 19, .release = 23 },
        } },
    };
    defer cv.dropPicture("feed");
    var prior: u64 = 0;
    for (0..8) |i| {
        try lock.take(0, io);
        const rgba = if (i % 2 == 0) trial.first else trial.second;
        try change(p, texture, rgba, io);
        try trial.rejected(cv, external, error.Busy);
        try lock.send(19);
        try cv.importExternal("feed", external);
        const info = cv.atlas.pictureInfo("feed") orelse return error.MissingTexture;
        if (!info.ready or info.version <= prior) return error.OldTexture;
        prior = info.version;
        try lock.take(23, io);
        try change(p, texture, .{ 31, 5, 42, 255 }, io);
        try lock.send(0);
        var invalid = external;
        invalid.width += 1;
        try trial.rejected(cv, invalid, error.Unavailable);
        invalid = external;
        invalid.format = .rgba8;
        try trial.rejected(cv, invalid, error.Unavailable);
        try trial.rejected(cv, external, error.Busy);
        try trial.show(probe, 2, i, rgba);
    }
    try probe.out.send("keyed,8,16,16,{d}", .{prior});
}
