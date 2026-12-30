// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");
const device = @import("device.zig");
const Pfn = device.Pfn;
const driver = @import("driver.zig");
const selected = @import("../backend.zig").selected;

const windows = builtin.os.tag == .windows;
pub const direct = selected == .d3d11 or selected == .d3d12;
const table = if (direct) @import("zui_direct") else struct {};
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
pub const Library = if (direct)
    Direct
else if (windows)
    @import("../windows_library.zig").Library
else
    std.DynLib;
pub const forget = driver.forget;

const Direct = struct {
    const sets = [_]type{ device.InstanceCalls, device.DeviceCalls, Calls };

    pub fn close(_: *Direct) void {}

    pub fn lookup(_: *Direct, comptime T: type, _: [:0]const u8) ?T {
        return &table.Table(&sets).vkGetInstanceProcAddr;
    }
};

pub fn openLoader() !Library {
    if (direct) {
        table.kind = if (selected == .d3d11) .d3d11 else .d3d12;
        return .{};
    }
    inline for (loaders) |name| {
        if (Library.open(name)) |library| return library else |_| {}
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
