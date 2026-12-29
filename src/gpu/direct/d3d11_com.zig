// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const direct = @import("direct");
const port = @import("port.zig");

const Failure = port.Failure;
const log = std.log.scoped(.direct);

pub const Device = *direct.ID3D11Device5;
pub const Context = *direct.ID3D11DeviceContext4;

pub fn check(comptime call: []const u8, result: direct.HRESULT) Failure!void {
    if (result >= 0) return;
    const Once = struct {
        const step = call;
        var seen: direct.HRESULT = 0;
    };
    const code: u32 = @bitCast(result);
    if (Once.seen != result) log.err("{s} failed: HRESULT 0x{x}", .{ Once.step, code });
    Once.seen = result;
    return switch (code) {
        0x887A0005, 0x887A0006, 0x887A0007, 0x887A0020 => error.DeviceLost,
        0x8007000E => error.OutOfMemory,
        else => error.Unsupported,
    };
}

pub fn note(comptime what: []const u8) void {
    const Once = struct {
        const text = what;
        var told = false;
    };
    if (!Once.told) log.err("Direct3D 11: {s}", .{Once.text});
    Once.told = true;
}

pub fn refuse(comptime what: []const u8) error{Unsupported} {
    note(what);
    return error.Unsupported;
}

pub fn release(object: anytype) void {
    const optional = @typeInfo(@TypeOf(object)) == .optional;
    const held = if (optional) (object orelse return) else object;
    _ = held.lpVtbl.*.Release.?(held);
}

pub fn guid(a: u32, b: u16, c: u16, d: [8]u8) direct.GUID {
    return .{ .Data1 = a, .Data2 = b, .Data3 = c, .Data4 = d };
}
