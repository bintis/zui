// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");
const gpu = @import("device.zig");
const Pfn = gpu.Pfn;
const driver = @import("driver.zig");
const zui = @import("../root.zig");
const Graphics = zui.Graphics;

const windows = builtin.os.tag == .windows;
const switches = @import("../features.zig").active;
const only: ?Graphics = if (@hasDecl(vk, "ZUI_D3D12"))
    .d3d12
else if (@hasDecl(vk, "ZUI_D3D11"))
    .d3d11
else
    null;
pub const direct = windows and (switches.direct or only != null);
const table = if (direct) @import("direct/table.zig") else struct {};
const sets = [_]type{ gpu.InstanceCalls, gpu.DeviceCalls, Calls };
pub const apple = builtin.os.tag == .macos or builtin.os.tag == .ios;
pub const android = builtin.abi.isAndroid();
pub const wayland = !(windows or apple or android);
pub const rebuild_suboptimal = !android;

pub const Connection = if (wayland) vk.struct_wl_display else opaque {};
const Native = if (android) vk.struct_ANativeWindow else vk.struct_wl_surface;
pub const Window = if (wayland or android) Native else opaque {};
const loaders: []const []const u8 = switch (builtin.os.tag) {
    .windows => &.{"vulkan-1.dll"},
    .macos => &.{ "libvulkan.1.dylib", "libMoltenVK.dylib" },
    .ios => &.{ "@rpath/vulkan.framework/vulkan", "@rpath/MoltenVK.framework/MoltenVK" },
    else => if (android) &.{"libvulkan.so"} else &.{"libvulkan.so.1"},
};
const linux_surface = if (android) "VK_KHR_android_surface" else "VK_KHR_wayland_surface";
pub const instance_extensions: []const [*c]const u8 = switch (builtin.os.tag) {
    .windows => &.{ "VK_KHR_surface", "VK_KHR_win32_surface" },
    .macos, .ios => &.{
        "VK_KHR_surface",
        "VK_EXT_metal_surface",
        "VK_KHR_portability_enumeration",
    },
    else => &.{ "VK_KHR_surface", linux_surface },
};
pub const instance_flags: vk.VkInstanceCreateFlags =
    if (apple) vk.VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR else 0;
pub const choose = driver.choose;
pub const Library = if (windows) @import("direct/library.zig").Library else std.DynLib;
pub const forget = driver.forget;

pub fn screen(phone: bool) zui.Options {
    if (phone) return .{ .images = 3, .spare = true };
    return .{ .present = .mailbox, .spare = true };
}

pub const Kind = if (switches.direct) Graphics else void;
pub const Loader = if (direct) union(enum) {
    library: Library,
    direct,

    pub fn close(self: *@This()) void {
        switch (self.*) {
            .library => |*library| library.close(),
            .direct => {},
        }
    }

    pub fn lookup(self: *@This(), comptime T: type, name: [:0]const u8) ?T {
        switch (self.*) {
            .library => |*library| return library.lookup(T, name),
            .direct => {
                if (T != Pfn("GetInstanceProcAddr")) return null;
                return &table.Table(&sets).vkGetInstanceProcAddr;
            },
        }
    }
} else Library;

pub fn openLoader(kind: Kind) !Loader {
    if (comptime direct) {
        const wanted: Graphics = if (only) |fixed| fixed else kind;
        switch (wanted) {
            .automatic, .vulkan => {},
            .d3d12, .d3d11 => {
                table.kind = if (wanted == .d3d12) .d3d12 else .d3d11;
                return .direct;
            },
        }
    }
    inline for (loaders) |name| {
        if (Library.open(name)) |library| {
            if (comptime direct) return .{ .library = library };
            return library;
        } else |_| {}
    }
    return error.FileNotFound;
}

const Info = if (windows) extern struct {
    sType: vk.VkStructureType,
    pNext: ?*const anyopaque = null,
    flags: vk.VkFlags = 0,
    display: *Connection,
    surface: *Window,
} else if (apple)
    vk.VkMetalSurfaceCreateInfoEXT
else if (android)
    vk.VkAndroidSurfaceCreateInfoKHR
else
    vk.VkWaylandSurfaceCreateInfoKHR;
const info_type = if (windows)
    1000009000
else if (apple)
    vk.VK_STRUCTURE_TYPE_METAL_SURFACE_CREATE_INFO_EXT
else if (android)
    vk.VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR
else
    vk.VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR;
const Create = fn (
    vk.VkInstance,
    *const Info,
    ?*const vk.VkAllocationCallbacks,
    *vk.VkSurfaceKHR,
) callconv(.c) vk.VkResult;
const Supports = Pfn("GetPhysicalDeviceWaylandPresentationSupportKHR");

pub const Calls = if (windows) struct {
    vkGetPhysicalDeviceWin32PresentationSupportKHR: *const fn (
        vk.VkPhysicalDevice,
        u32,
    ) callconv(.c) vk.VkBool32,
    vkCreateWin32SurfaceKHR: *const Create,
} else if (apple) struct {
    vkCreateMetalSurfaceEXT: Pfn("CreateMetalSurfaceEXT"),
} else if (android) struct {
    vkCreateAndroidSurfaceKHR: Pfn("CreateAndroidSurfaceKHR"),
} else struct {
    vkGetPhysicalDeviceWaylandPresentationSupportKHR: Supports,
    vkCreateWaylandSurfaceKHR: Pfn("CreateWaylandSurfaceKHR"),
};
const names = @typeInfo(Calls).@"struct".field_names;

pub fn presents(
    calls: *const Calls,
    physical: vk.VkPhysicalDevice,
    family: u32,
    display: *Connection,
) bool {
    if (apple or android) return true;
    const args = if (windows) .{ physical, family } else .{ physical, family, display };
    return @call(.auto, @field(calls, names[0]), args) != 0;
}

pub fn createSurface(
    calls: *const Calls,
    instance: vk.VkInstance,
    connection: *Connection,
    window: *Window,
    surface: *vk.VkSurfaceKHR,
) vk.VkResult {
    const info: Info = if (apple)
        .{ .sType = info_type, .pLayer = window }
    else if (android)
        .{ .sType = info_type, .window = window }
    else
        .{ .sType = info_type, .display = connection, .surface = window };
    return @field(calls, names[names.len - 1])(instance, &info, null, surface);
}

test "a phone screen asks for 3 FIFO images and a desktop screen keeps mailbox" {
    const phone: zui.Options = .{ .present = .fifo, .images = 3, .spare = true };
    try std.testing.expectEqual(phone, screen(true));
    const desktop: zui.Options = .{ .present = .mailbox, .images = 0, .spare = true };
    try std.testing.expectEqual(desktop, screen(false));
}
