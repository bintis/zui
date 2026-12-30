// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const heap = @import("profile.zig").heap;
const config = @import("options");

const H = *anyopaque;
const word = [*:0]const u16;
const wide = std.unicode.utf8ToUtf16LeStringLiteral;
const glass_class = wide("ZUI test composition surface");
const Proc = fn (H, u32, usize, isize) callconv(.winapi) isize;
const Class = extern struct {
    flags: u32 = 0,
    proc: *const Proc = DefWindowProcW,
    extra: i32 = 0,
    storage: i32 = 0,
    instance: H,
    icon: ?H = null,
    cursor: ?H = null,
    brush: ?H = null,
    menu: ?word = null,
    name: word = glass_class,
};
extern "user32" fn RegisterClassW(*const Class) callconv(.winapi) u16;
extern "user32" fn UnregisterClassW(word, H) callconv(.winapi) i32;
extern "user32" fn DefWindowProcW(H, u32, usize, isize) callconv(.winapi) isize;

const Message = extern struct {
    window: ?H,
    kind: u32,
    w: usize,
    l: isize,
    time: u32,
    point: [2]i32,
    private: u32,
};
extern "kernel32" fn GetModuleHandleW(?word) callconv(.winapi) ?H;
extern "user32" fn SetProcessDpiAwarenessContext(isize) callconv(.winapi) i32;
extern "user32" fn CreateWindowExW(
    u32,
    word,
    word,
    u32,
    i32,
    i32,
    i32,
    i32,
    ?H,
    ?H,
    H,
    ?H,
) callconv(.winapi) ?H;
extern "user32" fn DestroyWindow(H) callconv(.winapi) i32;
extern "user32" fn SetWindowPos(H, usize, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn PeekMessageW(*Message, ?H, u32, u32, u32) callconv(.winapi) i32;
extern "user32" fn DispatchMessageW(*const Message) callconv(.winapi) isize;

extern "kernel32" fn CreateWaitableTimerExW(?H, ?word, u32, u32) callconv(.winapi) ?H;
extern "kernel32" fn SetWaitableTimer(H, *const i64, i32, ?H, ?H, i32) callconv(.winapi) i32;
extern "kernel32" fn WaitForSingleObject(H, u32) callconv(.winapi) u32;
extern "kernel32" fn CloseHandle(H) callconv(.winapi) i32;

pub const Host = struct {
    timer: ?H = null,
    surface: zui.Surface,
    canvas: *zui.Canvas,
    size: zui.Size,
    owns: bool,
    parent: ?H = null,

    pub fn open(w: u32, h: u32, visible: bool) !Host {
        return openWith(w, h, visible, null);
    }

    pub fn openWith(w: u32, h: u32, visible: bool, domain: ?*zui.Atlas) !Host {
        return create(w, h, visible, domain, null);
    }

    pub fn backed(w: u32, h: u32, visible: bool) !Host {
        _ = SetProcessDpiAwarenessContext(-4);
        const instance = GetModuleHandleW(null) orelse return error.Instance;
        if (RegisterClassW(&.{ .instance = instance }) == 0) return error.NoClass;
        errdefer _ = UnregisterClassW(glass_class, instance);
        const parent = CreateWindowExW(
            0x08000080,
            wide("STATIC"),
            wide("ZUI composition check"),
            0x80000006,
            16,
            16,
            @intCast(w + 32),
            @intCast(h + 32),
            null,
            null,
            instance,
            null,
        ) orelse return error.Parent;
        errdefer _ = DestroyWindow(parent);
        if (visible) _ = SetWindowPos(parent, 1, 0, 0, 0, 0, 0x0053);
        var host = try create(w, h, visible, null, parent);
        host.parent = parent;
        return host;
    }

    fn create(w: u32, h: u32, visible: bool, domain: ?*zui.Atlas, parent: ?H) !Host {
        _ = SetProcessDpiAwarenessContext(-4);
        const instance = GetModuleHandleW(null) orelse return error.Instance;
        const title = wide("ZUI native benchmark");
        const window = CreateWindowExW(
            if (config.transparent) 0x08200080 else 0x08000080,
            if (parent != null) glass_class else wide("STATIC"),
            title,
            if (parent != null) 0x40000000 else 0x80000000,
            if (parent != null) 16 else 32,
            if (parent != null) 16 else 32,
            @intCast(w),
            @intCast(h),
            parent,
            null,
            instance,
            null,
        ) orelse return error.CreateWindow;
        errdefer _ = DestroyWindow(window);
        if (visible) _ = SetWindowPos(window, 1, 0, 0, 0, 0, 0x0053);
        const size = zui.Size{ .width = w, .height = h, .scale = 1 };
        const surface = zui.Surface{ .display = instance, .window = window };
        const atlas = domain orelse try zui.Atlas.open(heap, instance);
        errdefer if (domain == null) atlas.close();
        const options = zui.Options{
            .present = if (config.window_fifo) .fifo else .mailbox,
            .images = config.window_images,
        };
        const cv = try zui.Canvas.openShared(heap, atlas, surface, size, options);
        return .{ .surface = surface, .canvas = cv, .size = size, .owns = domain == null };
    }

    pub fn delay(self: *Host, duration_ns: u64) !void {
        if (duration_ns == 0) return;
        if (self.timer == null) {
            const high_resolution = 2;
            const modify_and_wait = 0x00100002;
            self.timer = CreateWaitableTimerExW(null, null, high_resolution, modify_and_wait);
        }
        const handle = self.timer orelse return error.TimerUnavailable;
        const ticks = @divCeil(duration_ns, 100);
        const due = -@as(i64, @intCast(ticks));
        if (SetWaitableTimer(handle, &due, 0, null, null, 0) == 0) return error.TimerSetup;
        if (WaitForSingleObject(handle, 5000) != 0) return error.TimerTimeout;
    }

    pub fn resize(self: *Host, size: zui.Size) !void {
        const w: i32 = @intCast(size.width);
        const h: i32 = @intCast(size.height);
        if (SetWindowPos(self.surface.window, 0, 0, 0, w, h, 0x16) == 0) return error.Resize;
        self.canvas.resize(size);
        self.size = size;
    }

    pub fn pump(_: *Host) !void {
        var event: Message = undefined;
        while (PeekMessageW(&event, null, 0, 0, 1) != 0) {
            if (event.kind == 0x12 or event.kind == 0x10) return error.Closed;
            _ = DispatchMessageW(&event);
        }
    }

    pub fn close(self: *Host) void {
        if (self.timer) |handle| _ = CloseHandle(handle);
        const atlas = self.canvas.atlas;
        self.canvas.close();
        if (self.owns) atlas.close();
        _ = DestroyWindow(self.surface.window);
        if (self.parent) |handle| {
            _ = DestroyWindow(handle);
            _ = UnregisterClassW(glass_class, self.surface.display);
        }
    }
};
