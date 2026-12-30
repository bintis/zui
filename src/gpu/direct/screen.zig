// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const port = @import("port.zig");
const formats = @import("formats.zig");
const com = @import("d3d12_com.zig");
const Library = @import("library.zig").Library;

const d = com.d;
const Failure = port.Failure;
const extended_style = -20;
const unbacked = 0x00200000;
const topmost = 1;
const present_tearing = 0x200;
const waitable: d.UINT = d.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
const tearing: d.UINT = d.DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING;
const composition_id: d.IID = com.guid(0xc37ea93a, 0xe7aa, 0x450d, .{
    0xb1, 0x6f, 0x97, 0x46, 0xcb, 0x04, 0x07, 0xf3,
});

const Part = extern struct { calls: [*]const *const anyopaque };
const Create = *const fn (?*anyopaque, *const d.IID, *?*anyopaque) callconv(.c) d.HRESULT;
const Connect = fn (*Part, d.HWND, c_int, *?*anyopaque) callconv(.c) d.HRESULT;
const Make = fn (*Part, *?*anyopaque) callconv(.c) d.HRESULT;
const Give = fn (*Part, ?*anyopaque) callconv(.c) d.HRESULT;
const Commit = fn (*Part) callconv(.c) d.HRESULT;
const Release = fn (*Part) callconv(.c) u32;

fn method(part: *Part, comptime Call: type, at: usize) *const Call {
    return @ptrCast(@alignCast(part.calls[at]));
}

fn release(part: *Part) void {
    _ = method(part, Release, 2)(part);
}

pub const Mount = struct {
    library: Library,
    device: *Part,
    target: *Part,
    visual: *Part,

    pub fn of(window: *anyopaque) ?Mount {
        const style: u32 = @bitCast(d.GetWindowLongW(com.windowOf(window), extended_style));
        if (style & unbacked == 0) return null;
        return open(window) catch null;
    }

    fn open(window: *anyopaque) Failure!Mount {
        var library = Library.open("dcomp.dll") catch return error.Unsupported;
        errdefer library.close();
        const create = library.lookup(Create, "DCompositionCreateDevice") orelse
            return error.Unsupported;
        var found: ?*anyopaque = null;
        const opened = create(null, &composition_id, &found);
        const device = try com.got(Part, "DCompositionCreateDevice", opened, found);
        errdefer release(device);
        const connect = method(device, Connect, 6);
        const connected = connect(device, com.windowOf(window), topmost, &found);
        const target = try com.got(Part, "CreateTargetForHwnd", connected, found);
        errdefer release(target);
        const made = method(device, Make, 7)(device, &found);
        const visual = try com.got(Part, "CreateVisual", made, found);
        errdefer release(visual);
        try com.check("SetRoot", method(target, Give, 3)(target, visual));
        return .{ .library = library, .device = device, .target = target, .visual = visual };
    }

    pub fn close(m: *Mount) void {
        release(m.visual);
        release(m.target);
        release(m.device);
        m.library.close();
    }

    pub fn show(m: *const Mount, content: ?*anyopaque) Failure!void {
        try com.check("SetContent", method(m.visual, Give, 15)(m.visual, content));
        try com.check("Commit", method(m.device, Commit, 3)(m.device));
    }
};

pub fn make(
    factory: *d.IDXGIFactory4,
    device: *d.IUnknown,
    chain: *const port.Chain,
    buffers: u32,
    tears: bool,
) Failure!*d.IDXGISwapChain3 {
    const window = com.windowOf(chain.window);
    const mounted = chain.mount != null;
    const desc: d.DXGI_SWAP_CHAIN_DESC1 = .{
        .Width = chain.width,
        .Height = chain.height,
        .Format = try formatOf(chain),
        .SampleDesc = .{ .Count = 1 },
        .BufferUsage = d.DXGI_USAGE_RENDER_TARGET_OUTPUT,
        .BufferCount = buffers,
        .Scaling = if (mounted) d.DXGI_SCALING_STRETCH else d.DXGI_SCALING_NONE,
        .SwapEffect = if (chain.kept)
            d.DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL
        else
            d.DXGI_SWAP_EFFECT_FLIP_DISCARD,
        .AlphaMode = if (mounted) d.DXGI_ALPHA_MODE_PREMULTIPLIED else d.DXGI_ALPHA_MODE_IGNORE,
        .Flags = flagsOf(tears),
    };
    const v = factory.lpVtbl;
    var plain: [*c]d.IDXGISwapChain1 = null;
    const made = if (mounted)
        v.*.CreateSwapChainForComposition.?(factory, device, &desc, null, &plain)
    else
        v.*.CreateSwapChainForHwnd.?(factory, device, window, &desc, null, null, &plain);
    try com.check("CreateSwapChain", made);
    const first: *d.IDXGISwapChain1 = plain;
    defer com.give(first);
    const keys = d.DXGI_MWA_NO_ALT_ENTER | d.DXGI_MWA_NO_WINDOW_CHANGES;
    _ = v.*.MakeWindowAssociation.?(factory, window, keys);
    const swap = com.query(d.IDXGISwapChain3, first) orelse {
        com.once("there is no IDXGISwapChain3");
        return error.Unsupported;
    };
    errdefer com.give(swap);
    if (chain.mount) |mount| try mount.show(swap);
    return swap;
}

pub fn resize(
    swap: *d.IDXGISwapChain3,
    chain: *const port.Chain,
    buffers: u32,
    tears: bool,
) Failure!void {
    const format = try formatOf(chain);
    const wide, const high = .{ chain.width, chain.height };
    const call = swap.lpVtbl.*.ResizeBuffers.?;
    try com.check("ResizeBuffers", call(swap, buffers, wide, high, format, flagsOf(tears)));
}

pub fn present(swap: *d.IDXGISwapChain3, mode: port.Mode, tears: bool) d.HRESULT {
    const flags: d.UINT = if (mode == .immediate and tears) present_tearing else 0;
    return swap.lpVtbl.*.Present.?(swap, @intFromBool(mode == .fifo), flags);
}

fn formatOf(chain: *const port.Chain) Failure!u32 {
    const form = formats.of(chain.images[0].format) orelse {
        com.once("the format of a swapchain is unknown");
        return error.Unsupported;
    };
    return form.view;
}

fn flagsOf(tears: bool) d.UINT {
    return if (tears) waitable | tearing else waitable;
}
