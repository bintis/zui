// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const port = @import("port.zig");
pub const d = @import("direct");

const log = std.log.scoped(.direct);
const removed = [_]u32{ 0x887a0005, 0x887a0006, 0x887a0007, 0x887a0020 };
const no_memory = 0x8007000e;

pub fn guid(first: u32, second: u16, third: u16, rest: [8]u8) d.IID {
    return .{ .Data1 = first, .Data2 = second, .Data3 = third, .Data4 = rest };
}

const ids = struct {
    const device = guid(0x189819f1, 0x1db6, 0x4b57, .{
        0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7,
    });
    const resource = guid(0x696442be, 0xa72e, 0x4059, .{
        0xbc, 0x79, 0x5b, 0x5c, 0x98, 0x04, 0x0f, 0xad,
    });
    const queue = guid(0x0ec870a6, 0x5d7e, 0x4c22, .{
        0x8c, 0xfc, 0x5b, 0xaa, 0xe0, 0x76, 0x16, 0xed,
    });
    const allocator = guid(0x6102dee4, 0xaf59, 0x4b09, .{
        0xb9, 0x99, 0xb4, 0x4d, 0x73, 0xf0, 0x9b, 0x24,
    });
    const list = guid(0x553103fb, 0x1fe7, 0x4557, .{
        0xbb, 0x38, 0x94, 0x6d, 0x7d, 0x0e, 0x7c, 0xa7,
    });
    const fence = guid(0x0a753dcf, 0xc4d8, 0x4b91, .{
        0xad, 0xf6, 0xbe, 0x5a, 0x60, 0xd9, 0x5a, 0x76,
    });
    const descriptors = guid(0x8efb471d, 0x616c, 0x4f49, .{
        0x90, 0xf7, 0x12, 0x7b, 0xb7, 0x63, 0xfa, 0x51,
    });
    const queries = guid(0x0d9658ae, 0xed45, 0x469e, .{
        0xa6, 0x1d, 0x97, 0x0e, 0xc5, 0x83, 0xca, 0xb4,
    });
    const signature = guid(0xc54a6b66, 0x72df, 0x4ee8, .{
        0x8b, 0xe5, 0xa9, 0x46, 0xa1, 0x42, 0x92, 0x14,
    });
    const pipeline = guid(0x765a30f3, 0xf624, 0x4c6f, .{
        0xa8, 0x28, 0xac, 0xe9, 0x48, 0x62, 0x24, 0x45,
    });
    const debug = guid(0x344488b7, 0x6846, 0x474b, .{
        0xb9, 0x89, 0xf0, 0x27, 0x44, 0x82, 0x45, 0xe0,
    });
    const messages = guid(0x0742a90b, 0xc387, 0x483f, .{
        0xb9, 0x46, 0x30, 0xa7, 0xe4, 0xe6, 0x14, 0x58,
    });
    const factory = guid(0x1bc6ea02, 0xef36, 0x464f, .{
        0xbf, 0x0c, 0x21, 0xca, 0x39, 0xe5, 0x16, 0x8a,
    });
    const chooser = guid(0xc1b6694f, 0xff09, 0x44a9, .{
        0xb0, 0x3c, 0x77, 0x90, 0x0a, 0x0a, 0x1d, 0x17,
    });
    const adapter = guid(0x29038f61, 0x3839, 0x4626, .{
        0x91, 0xfd, 0x08, 0x68, 0x79, 0x01, 0x1a, 0x05,
    });
    const chain = guid(0x94d99bdb, 0xf1f8, 0x4ab0, .{
        0xb2, 0x36, 0x7d, 0xa0, 0x17, 0x0e, 0xda, 0xb1,
    });
    const mutex = guid(0x9d8e1289, 0xd7b3, 0x465f, .{
        0x81, 0x26, 0x25, 0x0e, 0x34, 0x9a, 0xf8, 0x5d,
    });
};

pub fn idOf(comptime T: type) *const d.IID {
    return switch (T) {
        d.ID3D12Device => &ids.device,
        d.ID3D12Resource => &ids.resource,
        d.ID3D12CommandQueue => &ids.queue,
        d.ID3D12CommandAllocator => &ids.allocator,
        d.ID3D12GraphicsCommandList1 => &ids.list,
        d.ID3D12Fence => &ids.fence,
        d.ID3D12DescriptorHeap => &ids.descriptors,
        d.ID3D12QueryHeap => &ids.queries,
        d.ID3D12RootSignature => &ids.signature,
        d.ID3D12PipelineState => &ids.pipeline,
        d.ID3D12Debug => &ids.debug,
        d.ID3D12InfoQueue => &ids.messages,
        d.IDXGIFactory4 => &ids.factory,
        d.IDXGIFactory6 => &ids.chooser,
        d.IDXGIAdapter1 => &ids.adapter,
        d.IDXGISwapChain3 => &ids.chain,
        d.IDXGIKeyedMutex => &ids.mutex,
        else => @compileError("no GUID is written for " ++ @typeName(T)),
    };
}

pub fn check(comptime call: []const u8, result: d.HRESULT) port.Failure!void {
    if (result >= 0) return;
    const Last = struct {
        const name = call;
        var seen: std.atomic.Value(u32) = .init(0);
    };
    const code: u32 = @bitCast(result);
    if (Last.seen.swap(code, .monotonic) != code) {
        log.err("{s} failed: HRESULT 0x{x:0>8}", .{ Last.name, code });
    }
    if (std.mem.findScalar(u32, &removed, code) != null) return error.DeviceLost;
    return if (code == no_memory) error.OutOfMemory else error.Unsupported;
}

pub fn once(comptime line: []const u8) void {
    const Told = struct {
        const text = line;
        var already: std.atomic.Value(bool) = .init(false);
    };
    if (!Told.already.swap(true, .monotonic)) log.err("{s}", .{Told.text});
}

pub fn got(
    comptime T: type,
    comptime call: []const u8,
    result: d.HRESULT,
    found: ?*anyopaque,
) port.Failure!*T {
    try check(call, result);
    return @ptrCast(@alignCast(found orelse return error.Unsupported));
}

pub fn query(comptime T: type, object: anytype) ?*T {
    var found: ?*anyopaque = null;
    if (object.lpVtbl.*.QueryInterface.?(object, idOf(T), &found) < 0) return null;
    return @ptrCast(@alignCast(found));
}

pub fn windowOf(window: *anyopaque) d.HWND {
    @setRuntimeSafety(false);
    return @ptrCast(@alignCast(window));
}

pub fn drop(object: anytype) void {
    if (object) |one| _ = one.lpVtbl.*.Release.?(one);
}

pub fn give(object: anytype) void {
    _ = object.lpVtbl.*.Release.?(object);
}
