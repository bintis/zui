// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");
const d = @import("direct");
const port = @import("port.zig");
const twelve = @import("d3d12.zig");
const eleven = @import("d3d11.zig");
const com = @import("d3d12_com.zig");
const formats = @import("formats.zig");
const programs = @import("programs.zig");
const records = @import("record.zig");
const Mount = @import("screen.zig").Mount;
const Share = @import("share.zig").Share;

const own = @This();
const gpa = std.heap.c_allocator;
const Record = records.Record;
const some = records.some;
const chained = records.chained;
const objectOf = records.objectOf;
const Result = vk.VkResult;
const Hooks = [*c]const vk.VkAllocationCallbacks;
const Commands = vk.VkCommandBuffer;
const success = vk.VK_SUCCESS;
const no_memory = vk.VK_ERROR_OUT_OF_HOST_MEMORY;
const buffer_step = 256;
const image_step = 1 << 16;
const local_memory = 0b001;
const premultiplied = vk.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR;
const read_usage: u32 = vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
const shown_least = 2;
const chain_least = 3;
const chain_most = @typeInfo(@FieldType(port.Chain, "images")).array.len;
const transfer = vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;

pub var kind: port.Kind = .d3d12;
var token: u8 = 0;

const Extra = struct {
    vkCreateInstance: Pfn("CreateInstance"),
    vkEnumerateInstanceExtensionProperties: Pfn("EnumerateInstanceExtensionProperties"),
    vkGetInstanceProcAddr: Pfn("GetInstanceProcAddr"),
    vkGetPhysicalDeviceFormatProperties: Pfn("GetPhysicalDeviceFormatProperties"),
    vkCmdBindVertexBuffers: Pfn("CmdBindVertexBuffers"),
    vkCmdBindIndexBuffer: Pfn("CmdBindIndexBuffer"),
    vkCmdExecuteCommands: Pfn("CmdExecuteCommands"),
    vkCmdDrawIndexed: Pfn("CmdDrawIndexed"),
    vkCmdDrawIndexedIndirect: Pfn("CmdDrawIndexedIndirect"),
};

fn Pfn(comptime name: []const u8) type {
    return @typeInfo(@field(vk, "PFN_vk" ++ name)).optional.child;
}

pub fn Table(comptime sets: []const type) type {
    return struct {
        const Self = @This();

        pub fn vkGetInstanceProcAddr(
            _: vk.VkInstance,
            name: [*c]const u8,
        ) callconv(.c) vk.PFN_vkVoidFunction {
            return find(std.mem.sliceTo(name, 0));
        }

        pub fn vkGetDeviceProcAddr(
            _: vk.VkDevice,
            name: [*c]const u8,
        ) callconv(.c) vk.PFN_vkVoidFunction {
            return find(std.mem.sliceTo(name, 0));
        }

        fn find(name: []const u8) vk.PFN_vkVoidFunction {
            inline for (sets) |Calls| if (callOf(Self, Calls, name)) |call| return call;
            return callOf(Self, Extra, name);
        }
    };
}

fn callOf(comptime Doors: type, comptime Calls: type, name: []const u8) vk.PFN_vkVoidFunction {
    inline for (@typeInfo(Calls).@"struct".field_names) |field| {
        if (std.mem.eql(u8, field, name)) {
            const given = &@field(if (@hasDecl(Doors, field)) Doors else own, field);
            const opens = comptime std.mem.eql(u8, field, "vkCreateWin32SurfaceKHR");
            const call: @FieldType(Calls, field) = if (opens) @ptrCast(given) else given;
            return @ptrCast(call);
        }
    }
    return null;
}

const WindowInfo = extern struct {
    sType: vk.VkStructureType,
    pNext: ?*const anyopaque,
    flags: vk.VkFlags,
    display: ?*anyopaque,
    window: *anyopaque,
};

fn Answer(comptime name: []const u8) type {
    return @typeInfo(@TypeOf(@field(twelve.Gpu, name))).@"fn".return_type.?;
}

const Root = struct {
    gpu: port.Gpu,
    facts: port.Limits,
    layouts: std.heap.ArenaAllocator = .init(gpa),
    lists: std.ArrayList(*port.Commands) = .empty,
    waiting: ?*port.Image = null,

    fn ask(root: *Root, comptime name: []const u8, args: anytype) Answer(name) {
        return switch (root.gpu) {
            inline else => |g| @call(.auto, @field(@TypeOf(g.*), name), .{g} ++ args),
        };
    }
};

const Memory = struct { host: ?port.Host = null };
const Shelf = struct { most: usize, sets: std.ArrayList(*port.Set) = .empty };
const Desk = struct { records: std.ArrayList(*Record) = .empty };
const Shown = struct { surface: *Surface };

const Surface = struct {
    window: *anyopaque,
    mount: ?Mount = null,
    chain: port.Chain = undefined,
    open: bool = false,
    shown: ?*Shown = null,

    fn size(s: *const Surface) ?[2]u32 {
        var rect: d.RECT = .{};
        if (d.GetClientRect(com.windowOf(s.window), &rect) == 0) return null;
        return .{ @intCast(rect.right - rect.left), @intCast(rect.bottom - rect.top) };
    }

    fn fits(s: *const Surface) bool {
        const now = s.size() orelse return true;
        return now[0] == s.chain.width and now[1] == s.chain.height;
    }

    fn arrange(
        s: *Surface,
        root: *Root,
        info: *const vk.VkSwapchainCreateInfoKHR,
    ) port.Failure!void {
        const chain = &s.chain;
        const extent = info.imageExtent;
        const kept = info.clipped == vk.VK_FALSE;
        const blended = info.compositeAlpha == premultiplied;
        const mount: ?*const Mount = if (!blended) null else if (s.mount) |*one| one else null;
        if (s.open and (chain.kept != kept or chain.mount != mount)) s.close(root);
        if (!s.open) {
            chain.* = .{ .window = s.window, .mount = mount, .kept = kept };
            for (&chain.images, 0..) |*image, n| image.* = .{
                .width = 0,
                .height = 0,
                .levels = 1,
                .layers = 1,
                .samples = 1,
                .format = info.imageFormat,
                .usage = info.imageUsage,
                .chain = chain,
                .index = @intCast(n),
            };
        }
        for (&chain.images) |*image| {
            image.width = extent.width;
            image.height = extent.height;
        }
        chain.width = extent.width;
        chain.height = extent.height;
        chain.count = countOf(info.minImageCount, kept and kind == .d3d11);
        chain.mode = modeOf(info.presentMode);
        if (!s.open) {
            root.ask("makeChain", .{chain}) catch |failure| {
                if (chain.mount == null) return failure;
                s.unmount();
                try root.ask("makeChain", .{chain});
            };
            s.open = true;
            return;
        }
        root.ask("idle", .{});
        errdefer s.close(root);
        try root.ask("resizeChain", .{chain});
    }

    fn close(s: *Surface, root: *Root) void {
        if (!s.open) return;
        root.ask("dropChain", .{&s.chain});
        if (s.chain.mount) |mount| mount.show(null) catch {};
        s.open = false;
    }

    fn unmount(s: *Surface) void {
        if (s.mount) |*mount| mount.close();
        s.mount = null;
        s.chain.mount = null;
    }
};

fn countOf(asked: u32, spare: bool) u32 {
    const more: u32 = @intFromBool(spare);
    return std.math.clamp(asked, chain_least, chain_most - more) + more;
}

fn modeOf(given: vk.VkPresentModeKHR) port.Mode {
    return switch (given) {
        vk.VK_PRESENT_MODE_IMMEDIATE_KHR => .immediate,
        vk.VK_PRESENT_MODE_MAILBOX_KHR => .mailbox,
        else => .fifo,
    };
}

fn rootOf(handle: anytype) *Root {
    return objectOf(Root, handle).?;
}

fn recordOf(handle: Commands) *Record {
    return objectOf(Record, handle).?;
}

fn resultOf(failure: port.ShareFailure) Result {
    return switch (failure) {
        error.Busy => vk.VK_NOT_READY,
        error.BadHandle => vk.VK_ERROR_INVALID_EXTERNAL_HANDLE,
        error.OutOfMemory => vk.VK_ERROR_OUT_OF_DEVICE_MEMORY,
        error.DeviceLost => vk.VK_ERROR_DEVICE_LOST,
        error.Unsupported => vk.VK_ERROR_FEATURE_NOT_PRESENT,
    };
}

fn refuse(comptime what: []const u8) Result {
    com.once("Direct3D does not run " ++ what);
    return vk.VK_ERROR_FEATURE_NOT_PRESENT;
}

fn give(given: anytype, count: [*c]u32, out: anytype) Result {
    const length: u32 = @intCast(given.len);
    if (out == null) {
        count.* = length;
        return success;
    }
    const copied = @min(count.*, length);
    for (out[0..copied], given[0..copied]) |*to, from| to.* = from;
    count.* = copied;
    return if (copied < length) vk.VK_INCOMPLETE else success;
}

fn make(root: *Root, comptime call: []const u8, object: anytype, out: anytype) Result {
    root.ask(call, .{object}) catch |failure| {
        gpa.destroy(object);
        return resultOf(failure);
    };
    out.* = @ptrCast(object);
    return success;
}

fn drop(comptime T: type, root: *Root, comptime call: []const u8, handle: anytype) void {
    const object = objectOf(T, handle) orelse return;
    root.ask(call, .{object});
    gpa.destroy(object);
}

fn extension(comptime name: []const u8) vk.VkExtensionProperties {
    var made: vk.VkExtensionProperties = .{ .specVersion = 1 };
    @memcpy(made.extensionName[0..name.len], name);
    return made;
}

fn vkEnumerateInstanceExtensionProperties(
    _: [*c]const u8,
    count: [*c]u32,
    out: [*c]vk.VkExtensionProperties,
) callconv(.c) Result {
    const names = [_]vk.VkExtensionProperties{
        extension("VK_KHR_surface"),
        extension("VK_KHR_win32_surface"),
    };
    return give(&names, count, out);
}

fn openGpu() port.Failure!port.Gpu {
    return switch (kind) {
        .d3d12 => .{ .d3d12 = try twelve.Gpu.open(gpa) },
        .d3d11 => .{ .d3d11 = try eleven.Gpu.open(gpa) },
    };
}

fn vkCreateInstance(
    _: [*c]const vk.VkInstanceCreateInfo,
    _: Hooks,
    out: [*c]vk.VkInstance,
) callconv(.c) Result {
    const root = gpa.create(Root) catch return no_memory;
    const opened = openGpu() catch {
        gpa.destroy(root);
        return vk.VK_ERROR_INCOMPATIBLE_DRIVER;
    };
    root.* = .{ .gpu = opened, .facts = undefined };
    root.facts = root.ask("limits", .{});
    out.* = @ptrCast(root);
    return success;
}

fn vkDestroyInstance(handle: vk.VkInstance, _: Hooks) callconv(.c) void {
    const root = objectOf(Root, handle) orelse return;
    root.ask("close", .{});
    root.lists.deinit(gpa);
    root.layouts.deinit();
    gpa.destroy(root);
}

fn vkEnumeratePhysicalDevices(
    handle: vk.VkInstance,
    count: [*c]u32,
    out: [*c]vk.VkPhysicalDevice,
) callconv(.c) Result {
    const cards = [_]vk.VkPhysicalDevice{@ptrCast(handle)};
    return give(&cards, count, out);
}

fn vkGetPhysicalDeviceProperties(
    handle: vk.VkPhysicalDevice,
    out: [*c]vk.VkPhysicalDeviceProperties,
) callconv(.c) void {
    const root = rootOf(handle);
    const facts = &root.facts;
    const color: vk.VkFormat = vk.VK_FORMAT_R16G16B16A16_SFLOAT;
    const depth: vk.VkFormat = vk.VK_FORMAT_D32_SFLOAT;
    const colors = root.ask("offer", .{color}).samples;
    const depths = root.ask("offer", .{depth}).samples;
    out.* = .{
        .apiVersion = vk.VK_API_VERSION_1_3,
        .vendorID = facts.vendor,
        .deviceID = facts.device,
        .deviceType = if (facts.device_bytes > facts.shared_bytes / 8)
            vk.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU
        else
            vk.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU,
        .deviceName = facts.name,
        .limits = .{
            .maxImageDimension1D = facts.image_side,
            .maxImageDimension2D = facts.image_side,
            .maxImageArrayLayers = 2048,
            .maxUniformBufferRange = 1 << 16,
            .maxStorageBufferRange = 1 << 27,
            .maxPushConstantsSize = port.push_most,
            .maxMemoryAllocationCount = 1 << 16,
            .maxSamplerAllocationCount = 2048,
            .maxBoundDescriptorSets = port.sets_most,
            .maxColorAttachments = port.colors_most,
            .maxSamplerAnisotropy = 16,
            .maxSamplerLodBias = 15,
            .maxViewports = 1,
            .maxViewportDimensions = @splat(facts.image_side),
            .maxFramebufferWidth = facts.image_side,
            .maxFramebufferHeight = facts.image_side,
            .maxFramebufferLayers = 1,
            .minMemoryMapAlignment = 64,
            .minUniformBufferOffsetAlignment = buffer_step,
            .minStorageBufferOffsetAlignment = 16,
            .framebufferColorSampleCounts = colors,
            .framebufferDepthSampleCounts = depths,
            .sampledImageColorSampleCounts = colors,
            .sampledImageDepthSampleCounts = depths,
            .timestampComputeAndGraphics = vk.VK_TRUE,
            .timestampPeriod = facts.tick_ns,
            .optimalBufferCopyOffsetAlignment = 512,
            .optimalBufferCopyRowPitchAlignment = 256,
            .nonCoherentAtomSize = 1,
        },
    };
}

fn vkGetPhysicalDeviceFeatures(
    _: vk.VkPhysicalDevice,
    out: [*c]vk.VkPhysicalDeviceFeatures,
) callconv(.c) void {
    out.* = .{
        .depthBiasClamp = vk.VK_TRUE,
        .independentBlend = vk.VK_TRUE,
        .samplerAnisotropy = vk.VK_TRUE,
        .textureCompressionBC = vk.VK_TRUE,
    };
}

fn vkGetPhysicalDeviceQueueFamilyProperties(
    _: vk.VkPhysicalDevice,
    count: [*c]u32,
    out: [*c]vk.VkQueueFamilyProperties,
) callconv(.c) void {
    const families = [_]vk.VkQueueFamilyProperties{.{
        .queueFlags = vk.VK_QUEUE_GRAPHICS_BIT | vk.VK_QUEUE_TRANSFER_BIT,
        .queueCount = 1,
        .timestampValidBits = 64,
        .minImageTransferGranularity = .{ .width = 1, .height = 1, .depth = 1 },
    }};
    _ = give(&families, count, out);
}

fn vkGetPhysicalDeviceMemoryProperties(
    handle: vk.VkPhysicalDevice,
    out: [*c]vk.VkPhysicalDeviceMemoryProperties,
) callconv(.c) void {
    const facts = &rootOf(handle).facts;
    const card = vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
    const cached = vk.VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
    const mapped = vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
        vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    out.* = .{ .memoryTypeCount = 3, .memoryHeapCount = 2 };
    out.*.memoryTypes[0] = .{ .propertyFlags = card, .heapIndex = 0 };
    out.*.memoryTypes[1] = .{ .propertyFlags = mapped, .heapIndex = 1 };
    out.*.memoryTypes[2] = .{ .propertyFlags = mapped | cached, .heapIndex = 1 };
    const held = if (facts.device_bytes != 0) facts.device_bytes else facts.shared_bytes;
    out.*.memoryHeaps[0] = .{ .size = held, .flags = vk.VK_MEMORY_HEAP_DEVICE_LOCAL_BIT };
    out.*.memoryHeaps[1] = .{ .size = facts.shared_bytes };
}

fn vkEnumerateDeviceExtensionProperties(
    _: vk.VkPhysicalDevice,
    _: [*c]const u8,
    count: [*c]u32,
    out: [*c]vk.VkExtensionProperties,
) callconv(.c) Result {
    const names = [_]vk.VkExtensionProperties{
        extension("VK_KHR_swapchain"),
        extension("VK_KHR_external_memory_win32"),
    };
    return give(&names, count, out);
}

fn propertiesOf(handle: vk.VkPhysicalDevice, format: vk.VkFormat) vk.VkFormatProperties {
    const offer = rootOf(handle).ask("offer", .{format});
    var image: vk.VkFormatFeatureFlags = 0;
    if (offer.sampled) image |= vk.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT |
        vk.VK_FORMAT_FEATURE_BLIT_SRC_BIT | vk.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT |
        vk.VK_FORMAT_FEATURE_TRANSFER_DST_BIT;
    if (offer.linear) image |= vk.VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT;
    if (offer.color) image |= vk.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT |
        vk.VK_FORMAT_FEATURE_BLIT_DST_BIT;
    if (offer.blend) image |= vk.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT;
    if (offer.depth) image |= vk.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT;
    return .{
        .optimalTilingFeatures = image,
        .bufferFeatures = if (offer.vertex) vk.VK_FORMAT_FEATURE_VERTEX_BUFFER_BIT else 0,
    };
}

fn vkGetPhysicalDeviceFormatProperties(
    handle: vk.VkPhysicalDevice,
    format: vk.VkFormat,
    out: [*c]vk.VkFormatProperties,
) callconv(.c) void {
    out.* = propertiesOf(handle, format);
}

fn vkGetPhysicalDeviceFormatProperties2(
    handle: vk.VkPhysicalDevice,
    format: vk.VkFormat,
    out: [*c]vk.VkFormatProperties2,
) callconv(.c) void {
    out.*.formatProperties = propertiesOf(handle, format);
}

fn vkGetPhysicalDeviceWin32PresentationSupportKHR(
    _: vk.VkPhysicalDevice,
    _: u32,
) callconv(.c) vk.VkBool32 {
    return vk.VK_TRUE;
}

fn vkCreateWin32SurfaceKHR(
    _: vk.VkInstance,
    info: *const WindowInfo,
    _: ?*const vk.VkAllocationCallbacks,
    out: *vk.VkSurfaceKHR,
) callconv(.c) Result {
    const surface = gpa.create(Surface) catch return no_memory;
    surface.* = .{ .window = info.window, .mount = Mount.of(info.window) };
    out.* = @ptrCast(surface);
    return success;
}

fn vkDestroySurfaceKHR(
    handle: vk.VkInstance,
    given: vk.VkSurfaceKHR,
    _: Hooks,
) callconv(.c) void {
    const surface = objectOf(Surface, given) orelse return;
    surface.close(rootOf(handle));
    surface.unmount();
    gpa.destroy(surface);
}

fn vkGetPhysicalDeviceSurfaceCapabilitiesKHR(
    handle: vk.VkPhysicalDevice,
    given: vk.VkSurfaceKHR,
    out: [*c]vk.VkSurfaceCapabilitiesKHR,
) callconv(.c) Result {
    const surface = objectOf(Surface, given).?;
    const size = surface.size() orelse return vk.VK_ERROR_SURFACE_LOST_KHR;
    const extent: vk.VkExtent2D = .{ .width = size[0], .height = size[1] };
    const side = rootOf(handle).facts.image_side;
    const plain: u32 = vk.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
    out.* = .{
        .minImageCount = shown_least,
        .maxImageCount = chain_most,
        .currentExtent = extent,
        .minImageExtent = .{ .width = 1, .height = 1 },
        .maxImageExtent = .{ .width = side, .height = side },
        .maxImageArrayLayers = 1,
        .supportedTransforms = vk.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
        .currentTransform = vk.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
        .supportedCompositeAlpha = if (surface.mount != null) plain | premultiplied else plain,
        .supportedUsageFlags = transfer | vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
    };
    return success;
}

fn vkGetPhysicalDeviceSurfacePresentModesKHR(
    _: vk.VkPhysicalDevice,
    _: vk.VkSurfaceKHR,
    count: [*c]u32,
    out: [*c]vk.VkPresentModeKHR,
) callconv(.c) Result {
    const modes = [_]vk.VkPresentModeKHR{
        vk.VK_PRESENT_MODE_FIFO_KHR,
        vk.VK_PRESENT_MODE_MAILBOX_KHR,
        vk.VK_PRESENT_MODE_IMMEDIATE_KHR,
    };
    return give(&modes, count, out);
}

fn vkCreateDevice(
    handle: vk.VkPhysicalDevice,
    _: [*c]const vk.VkDeviceCreateInfo,
    _: Hooks,
    out: [*c]vk.VkDevice,
) callconv(.c) Result {
    out.* = @ptrCast(handle);
    return success;
}

fn vkDestroyDevice(handle: vk.VkDevice, _: Hooks) callconv(.c) void {
    if (handle != null) rootOf(handle).ask("idle", .{});
}

fn vkGetDeviceQueue(
    handle: vk.VkDevice,
    _: u32,
    _: u32,
    out: [*c]vk.VkQueue,
) callconv(.c) void {
    out.* = @ptrCast(handle);
}

fn vkDeviceWaitIdle(handle: vk.VkDevice) callconv(.c) Result {
    rootOf(handle).ask("idle", .{});
    return success;
}

fn vkCreateSwapchainKHR(
    handle: vk.VkDevice,
    info: [*c]const vk.VkSwapchainCreateInfoKHR,
    _: Hooks,
    out: [*c]vk.VkSwapchainKHR,
) callconv(.c) Result {
    const surface = objectOf(Surface, info.*.surface).?;
    const shown = gpa.create(Shown) catch return no_memory;
    surface.arrange(rootOf(handle), info) catch |failure| {
        gpa.destroy(shown);
        return resultOf(failure);
    };
    shown.* = .{ .surface = surface };
    surface.shown = shown;
    out.* = @ptrCast(shown);
    return success;
}

fn vkDestroySwapchainKHR(
    handle: vk.VkDevice,
    given: vk.VkSwapchainKHR,
    _: Hooks,
) callconv(.c) void {
    const shown = objectOf(Shown, given) orelse return;
    const surface = shown.surface;
    if (surface.shown == shown) {
        surface.close(rootOf(handle));
        surface.shown = null;
    }
    gpa.destroy(shown);
}

fn vkGetSwapchainImagesKHR(
    _: vk.VkDevice,
    given: vk.VkSwapchainKHR,
    count: [*c]u32,
    out: [*c]vk.VkImage,
) callconv(.c) Result {
    const chain = &objectOf(Shown, given).?.surface.chain;
    var handles: [chain_most]vk.VkImage = undefined;
    for (&handles, &chain.images) |*to, *image| to.* = @ptrCast(image);
    return give(handles[0..chain.count], count, out);
}

fn vkAcquireNextImageKHR(
    handle: vk.VkDevice,
    given: vk.VkSwapchainKHR,
    timeout: u64,
    _: vk.VkSemaphore,
    fence: vk.VkFence,
    index: [*c]u32,
) callconv(.c) Result {
    const shown = objectOf(Shown, given).?;
    const surface = shown.surface;
    if (surface.shown != shown or !surface.open or !surface.fits()) {
        return vk.VK_ERROR_OUT_OF_DATE_KHR;
    }
    index.* = rootOf(handle).ask("next", .{&surface.chain}) orelse
        return if (timeout == 0) vk.VK_NOT_READY else vk.VK_TIMEOUT;
    if (objectOf(port.Fence, fence)) |one| one.signaled = true;
    return success;
}

fn present(root: *Root, shown: *Shown) Result {
    const surface = shown.surface;
    if (surface.shown != shown or !surface.open) return vk.VK_ERROR_OUT_OF_DATE_KHR;
    return switch (root.ask("show", .{&surface.chain})) {
        .fine => if (surface.fits()) success else vk.VK_SUBOPTIMAL_KHR,
        .resized => vk.VK_SUBOPTIMAL_KHR,
        .lost => vk.VK_ERROR_DEVICE_LOST,
    };
}

fn vkQueuePresentKHR(
    queue: vk.VkQueue,
    info: [*c]const vk.VkPresentInfoKHR,
) callconv(.c) Result {
    var worst: Result = success;
    for (some(info.*.pSwapchains, info.*.swapchainCount), 0..) |given, n| {
        const result = present(rootOf(queue), objectOf(Shown, given).?);
        if (info.*.pResults != null) info.*.pResults[n] = result;
        if (result != success) worst = result;
    }
    return worst;
}

fn vkCreateImage(
    handle: vk.VkDevice,
    info: [*c]const vk.VkImageCreateInfo,
    _: Hooks,
    out: [*c]vk.VkImage,
) callconv(.c) Result {
    if (info.*.imageType != vk.VK_IMAGE_TYPE_2D) return refuse("images of one or three sides");
    if (info.*.tiling != vk.VK_IMAGE_TILING_OPTIMAL) return refuse("images with open rows");
    const image = gpa.create(port.Image) catch return no_memory;
    image.* = .{
        .width = info.*.extent.width,
        .height = info.*.extent.height,
        .levels = info.*.mipLevels,
        .layers = info.*.arrayLayers,
        .samples = info.*.samples,
        .format = info.*.format,
        .usage = info.*.usage,
    };
    const root = rootOf(handle);
    const kinds = vk.VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO;
    if (chained(vk.VkExternalMemoryImageCreateInfo, info.*.pNext, kinds) == null) {
        return make(root, "makeImage", image, out);
    }
    if (image.usage & ~read_usage != 0 or formats.of(image.format) == null) {
        gpa.destroy(image);
        return refuse("shared images of this format or use");
    }
    image.shared = true;
    root.waiting = image;
    out.* = @ptrCast(image);
    return success;
}

fn vkDestroyImage(handle: vk.VkDevice, given: vk.VkImage, _: Hooks) callconv(.c) void {
    const root = rootOf(handle);
    if (root.waiting == objectOf(port.Image, given)) root.waiting = null;
    drop(port.Image, root, "dropImage", given);
}

fn vkGetImageMemoryRequirements(
    _: vk.VkDevice,
    given: vk.VkImage,
    out: [*c]vk.VkMemoryRequirements,
) callconv(.c) void {
    const image = objectOf(port.Image, given).?;
    const form = formats.of(image.format).?;
    const bytes = formats.weigh(form, .{
        .width = image.width,
        .height = image.height,
        .levels = image.levels,
        .layers = image.layers,
        .samples = image.samples,
    });
    out.* = .{
        .size = std.mem.alignForward(u64, bytes, image_step),
        .alignment = image_step,
        .memoryTypeBits = local_memory,
    };
}

fn vkBindImageMemory(
    _: vk.VkDevice,
    _: vk.VkImage,
    _: vk.VkDeviceMemory,
    _: vk.VkDeviceSize,
) callconv(.c) Result {
    return success;
}

fn vkCreateImageView(
    handle: vk.VkDevice,
    info: [*c]const vk.VkImageViewCreateInfo,
    _: Hooks,
    out: [*c]vk.VkImageView,
) callconv(.c) Result {
    const array = info.*.viewType == vk.VK_IMAGE_VIEW_TYPE_2D_ARRAY;
    if (!array and info.*.viewType != vk.VK_IMAGE_VIEW_TYPE_2D) return refuse("views of cubes");
    if (!std.meta.eql(info.*.components, .{})) return refuse("views with moved components");
    const image = objectOf(port.Image, info.*.image).?;
    const range = &info.*.subresourceRange;
    const view = gpa.create(port.View) catch return no_memory;
    view.* = .{
        .image = image,
        .format = info.*.format,
        .array = array,
        .level = range.baseMipLevel,
        .levels = @min(range.levelCount, image.levels - range.baseMipLevel),
        .layer = range.baseArrayLayer,
        .layers = @min(range.layerCount, image.layers - range.baseArrayLayer),
    };
    return make(rootOf(handle), "makeView", view, out);
}

fn vkDestroyImageView(handle: vk.VkDevice, given: vk.VkImageView, _: Hooks) callconv(.c) void {
    drop(port.View, rootOf(handle), "dropView", given);
}

fn vkCreateSampler(
    handle: vk.VkDevice,
    info: [*c]const vk.VkSamplerCreateInfo,
    _: Hooks,
    out: [*c]vk.VkSampler,
) callconv(.c) Result {
    const sampler = gpa.create(port.Sampler) catch return no_memory;
    sampler.* = .{ .info = info.* };
    return make(rootOf(handle), "makeSampler", sampler, out);
}

fn vkDestroySampler(handle: vk.VkDevice, given: vk.VkSampler, _: Hooks) callconv(.c) void {
    drop(port.Sampler, rootOf(handle), "dropSampler", given);
}

fn vkCreateBuffer(
    _: vk.VkDevice,
    info: [*c]const vk.VkBufferCreateInfo,
    _: Hooks,
    out: [*c]vk.VkBuffer,
) callconv(.c) Result {
    const buffer = gpa.create(port.Buffer) catch return no_memory;
    buffer.* = .{ .size = info.*.size, .usage = info.*.usage };
    out.* = @ptrCast(buffer);
    return success;
}

fn vkDestroyBuffer(handle: vk.VkDevice, given: vk.VkBuffer, _: Hooks) callconv(.c) void {
    drop(port.Buffer, rootOf(handle), "dropBuffer", given);
}

fn vkGetBufferMemoryRequirements(
    _: vk.VkDevice,
    given: vk.VkBuffer,
    out: [*c]vk.VkMemoryRequirements,
) callconv(.c) void {
    const buffer = objectOf(port.Buffer, given).?;
    out.* = .{
        .size = std.mem.alignForward(u64, buffer.size, buffer_step),
        .alignment = buffer_step,
        .memoryTypeBits = memoryOf(buffer.usage),
    };
}

fn memoryOf(usage: vk.VkBufferUsageFlags) u32 {
    const copies = vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    if (usage & ~@as(u32, copies) == 0) return 0b101;
    return if (usage & vk.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT != 0) 0b010 else 0b011;
}

fn vkBindBufferMemory(
    handle: vk.VkDevice,
    given: vk.VkBuffer,
    from: vk.VkDeviceMemory,
    at: vk.VkDeviceSize,
) callconv(.c) Result {
    const buffer = objectOf(port.Buffer, given).?;
    const memory = objectOf(Memory, from).?;
    if (memory.host) |*host| {
        buffer.host = host;
        buffer.at = at;
    }
    rootOf(handle).ask("makeBuffer", .{buffer}) catch |failure| return resultOf(failure);
    return success;
}

fn vkAllocateMemory(
    handle: vk.VkDevice,
    info: [*c]const vk.VkMemoryAllocateInfo,
    _: Hooks,
    out: [*c]vk.VkDeviceMemory,
) callconv(.c) Result {
    const memory = gpa.create(Memory) catch return no_memory;
    fill(rootOf(handle), memory, info) catch |failure| {
        gpa.destroy(memory);
        return resultOf(failure);
    };
    out.* = @ptrCast(memory);
    return success;
}

fn fill(
    root: *Root,
    memory: *Memory,
    info: *const vk.VkMemoryAllocateInfo,
) port.ShareFailure!void {
    memory.* = .{};
    if (try Share.of(info.pNext)) |share| {
        const image = root.waiting orelse return error.BadHandle;
        try root.ask("receive", .{ image, share });
        root.waiting = null;
    } else if (info.memoryTypeIndex != 0) {
        memory.host = .{ .bytes = &.{}, .read_back = info.memoryTypeIndex == 2 };
        try root.ask("makeHost", .{ &memory.host.?, info.allocationSize });
    }
}

fn vkFreeMemory(handle: vk.VkDevice, given: vk.VkDeviceMemory, _: Hooks) callconv(.c) void {
    const memory = objectOf(Memory, given) orelse return;
    if (memory.host) |*host| rootOf(handle).ask("dropHost", .{host});
    gpa.destroy(memory);
}

fn vkMapMemory(
    _: vk.VkDevice,
    given: vk.VkDeviceMemory,
    at: vk.VkDeviceSize,
    _: vk.VkDeviceSize,
    _: vk.VkMemoryMapFlags,
    out: [*c]?*anyopaque,
) callconv(.c) Result {
    const memory = objectOf(Memory, given).?;
    const host = if (memory.host) |*one| one else return vk.VK_ERROR_MEMORY_MAP_FAILED;
    out.* = @ptrCast(host.bytes[@intCast(at)..].ptr);
    return success;
}

fn vkCreateShaderModule(
    _: vk.VkDevice,
    info: [*c]const vk.VkShaderModuleCreateInfo,
    _: Hooks,
    out: [*c]vk.VkShaderModule,
) callconv(.c) Result {
    const code: [*]const u8 = @ptrCast(info.*.pCode);
    const program = programs.from(code[0..info.*.codeSize]) orelse
        return vk.VK_ERROR_FEATURE_NOT_PRESENT;
    out.* = @ptrCast(@constCast(program));
    return success;
}

fn vkDestroyShaderModule(_: vk.VkDevice, _: vk.VkShaderModule, _: Hooks) callconv(.c) void {}

fn vkCreateDescriptorSetLayout(
    handle: vk.VkDevice,
    info: [*c]const vk.VkDescriptorSetLayoutCreateInfo,
    _: Hooks,
    out: [*c]vk.VkDescriptorSetLayout,
) callconv(.c) Result {
    const layout = rootOf(handle).layouts.allocator().create(port.SetLayout) catch
        return no_memory;
    layout.* = records.layoutOf(some(info.*.pBindings, info.*.bindingCount)) orelse
        return refuse("this layout of a descriptor set");
    out.* = @ptrCast(layout);
    return success;
}

fn vkDestroyDescriptorSetLayout(
    _: vk.VkDevice,
    _: vk.VkDescriptorSetLayout,
    _: Hooks,
) callconv(.c) void {}

fn vkCreatePipelineLayout(
    handle: vk.VkDevice,
    info: [*c]const vk.VkPipelineLayoutCreateInfo,
    _: Hooks,
    out: [*c]vk.VkPipelineLayout,
) callconv(.c) Result {
    const root = rootOf(handle);
    const sets = some(info.*.pSetLayouts, info.*.setLayoutCount);
    const layout = root.layouts.allocator().create(port.PipelineLayout) catch return no_memory;
    layout.* = .{};
    for (some(info.*.pPushConstantRanges, info.*.pushConstantRangeCount)) |range| {
        layout.push_bytes = @max(layout.push_bytes, range.offset + range.size);
    }
    if (sets.len > port.sets_most or layout.push_bytes > port.push_most) {
        return refuse("this layout of a pipeline");
    }
    for (layout.sets[0..sets.len], sets) |*to, given| to.* = objectOf(port.SetLayout, given);
    out.* = @ptrCast(layout);
    return success;
}

fn vkDestroyPipelineLayout(_: vk.VkDevice, _: vk.VkPipelineLayout, _: Hooks) callconv(.c) void {}

fn variantOf(info: *const vk.VkSpecializationInfo) port.Failure!u32 {
    var variant: u32 = 0;
    for (some(info.pMapEntries, info.mapEntryCount)) |entry| {
        if (entry.constantID != 0 or entry.size != @sizeOf(u32)) return error.Unsupported;
        const bytes: [*]const u8 = @ptrCast(info.pData.?);
        variant = std.mem.readInt(u32, bytes[entry.offset..][0..@sizeOf(u32)], .little);
    }
    return variant;
}

fn makePipeline(
    root: *Root,
    info: *const vk.VkGraphicsPipelineCreateInfo,
) port.Failure!*port.Pipeline {
    var stages: [2]?*const port.Program = @splat(null);
    var variant: u32 = 0;
    for (some(info.pStages, info.stageCount)) |*stage| {
        const program = objectOf(port.Program, stage.module) orelse return error.Unsupported;
        stages[@intFromBool(program.stage == .fragment)] = program;
        const special = stage.pSpecializationInfo;
        if (special != null) variant = try variantOf(special);
    }
    for (stages) |given| if (given) |program| {
        const known = program.variants.len;
        if (known > 1 and variant >= known) return error.Unsupported;
    };
    const kinds = vk.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO;
    const targets = chained(vk.VkPipelineRenderingCreateInfo, info.pNext, kinds) orelse
        return error.Unsupported;
    const input = info.pVertexInputState;
    const lanes = some(input.*.pVertexBindingDescriptions, input.*.vertexBindingDescriptionCount);
    const each = lanes.len == 1 and lanes[0].inputRate != vk.VK_VERTEX_INPUT_RATE_VERTEX;
    if (lanes.len > 1 or each) {
        _ = refuse("a vertex input with instances or more than one buffer");
        return error.Unsupported;
    }
    const mixing = info.pColorBlendState;
    const counted = info.pMultisampleState;
    const pipeline = try gpa.create(port.Pipeline);
    errdefer gpa.destroy(pipeline);
    pipeline.* = .{
        .layout = objectOf(port.PipelineLayout, info.layout).?,
        .vertex = stages[0] orelse return error.Unsupported,
        .fragment = stages[1],
    };
    const recipe: port.Recipe = .{
        .variant = variant,
        .stride = if (lanes.len == 1) lanes[0].stride else 0,
        .attributes = some(
            input.*.pVertexAttributeDescriptions,
            input.*.vertexAttributeDescriptionCount,
        ),
        .topology = info.pInputAssemblyState.*.topology,
        .raster = info.pRasterizationState,
        .depth = info.pDepthStencilState,
        .blends = if (mixing != null)
            some(mixing.*.pAttachments, mixing.*.attachmentCount)
        else
            &.{},
        .colors = some(targets.pColorAttachmentFormats, targets.colorAttachmentCount),
        .depth_format = targets.depthAttachmentFormat,
        .samples = if (counted != null) counted.*.rasterizationSamples else 1,
    };
    try root.ask("makePipeline", .{ pipeline, &recipe });
    return pipeline;
}

fn vkCreateGraphicsPipelines(
    handle: vk.VkDevice,
    _: vk.VkPipelineCache,
    count: u32,
    infos: [*c]const vk.VkGraphicsPipelineCreateInfo,
    _: Hooks,
    out: [*c]vk.VkPipeline,
) callconv(.c) Result {
    var result: Result = success;
    for (infos[0..count], out[0..count]) |*info, *to| {
        const made: ?*port.Pipeline = makePipeline(rootOf(handle), info) catch |failure| none: {
            result = resultOf(failure);
            break :none null;
        };
        to.* = @ptrCast(made);
    }
    return result;
}

fn vkDestroyPipeline(handle: vk.VkDevice, given: vk.VkPipeline, _: Hooks) callconv(.c) void {
    drop(port.Pipeline, rootOf(handle), "dropPipeline", given);
}

fn vkCreatePipelineCache(
    _: vk.VkDevice,
    _: [*c]const vk.VkPipelineCacheCreateInfo,
    _: Hooks,
    out: [*c]vk.VkPipelineCache,
) callconv(.c) Result {
    out.* = @ptrCast(&token);
    return success;
}

fn vkDestroyPipelineCache(_: vk.VkDevice, _: vk.VkPipelineCache, _: Hooks) callconv(.c) void {}

fn vkGetPipelineCacheData(
    _: vk.VkDevice,
    _: vk.VkPipelineCache,
    size: [*c]usize,
    _: ?*anyopaque,
) callconv(.c) Result {
    size.* = 0;
    return success;
}

fn vkCreateDescriptorPool(
    _: vk.VkDevice,
    info: [*c]const vk.VkDescriptorPoolCreateInfo,
    _: Hooks,
    out: [*c]vk.VkDescriptorPool,
) callconv(.c) Result {
    const shelf = gpa.create(Shelf) catch return no_memory;
    shelf.* = .{ .most = info.*.maxSets };
    out.* = @ptrCast(shelf);
    return success;
}

fn dropSet(root: *Root, set: *port.Set) void {
    root.ask("dropSet", .{set});
    gpa.free(set.held);
    gpa.destroy(set);
}

fn vkDestroyDescriptorPool(
    handle: vk.VkDevice,
    given: vk.VkDescriptorPool,
    _: Hooks,
) callconv(.c) void {
    const shelf = objectOf(Shelf, given) orelse return;
    for (shelf.sets.items) |set| dropSet(rootOf(handle), set);
    shelf.sets.deinit(gpa);
    gpa.destroy(shelf);
}

fn vkAllocateDescriptorSets(
    _: vk.VkDevice,
    info: [*c]const vk.VkDescriptorSetAllocateInfo,
    out: [*c]vk.VkDescriptorSet,
) callconv(.c) Result {
    const shelf = objectOf(Shelf, info.*.descriptorPool).?;
    const layouts = some(info.*.pSetLayouts, info.*.descriptorSetCount);
    if (shelf.sets.items.len + layouts.len > shelf.most) return vk.VK_ERROR_OUT_OF_POOL_MEMORY;
    shelf.sets.ensureUnusedCapacity(gpa, layouts.len) catch return no_memory;
    for (out[0..layouts.len], layouts) |*to, given| {
        const layout = objectOf(port.SetLayout, given).?;
        const held = gpa.alloc(port.Held, layout.held) catch return no_memory;
        @memset(held, .none);
        const set = gpa.create(port.Set) catch {
            gpa.free(held);
            return no_memory;
        };
        set.* = .{ .layout = layout, .held = held };
        shelf.sets.appendAssumeCapacity(set);
        to.* = @ptrCast(set);
    }
    return success;
}

fn vkFreeDescriptorSets(
    handle: vk.VkDevice,
    from: vk.VkDescriptorPool,
    count: u32,
    sets: [*c]const vk.VkDescriptorSet,
) callconv(.c) Result {
    const shelf = objectOf(Shelf, from).?;
    for (some(sets, count)) |given| {
        const set = objectOf(port.Set, given) orelse continue;
        const at = std.mem.findScalar(*port.Set, shelf.sets.items, set) orelse continue;
        _ = shelf.sets.swapRemove(at);
        dropSet(rootOf(handle), set);
    }
    return success;
}

fn vkUpdateDescriptorSets(
    _: vk.VkDevice,
    count: u32,
    writes: [*c]const vk.VkWriteDescriptorSet,
    copies: u32,
    _: [*c]const vk.VkCopyDescriptorSet,
) callconv(.c) void {
    for (some(writes, count)) |*write| records.write(write);
    if (copies != 0) _ = refuse("copies of descriptor sets");
}

fn vkCreateCommandPool(
    _: vk.VkDevice,
    _: [*c]const vk.VkCommandPoolCreateInfo,
    _: Hooks,
    out: [*c]vk.VkCommandPool,
) callconv(.c) Result {
    const desk = gpa.create(Desk) catch return no_memory;
    desk.* = .{};
    out.* = @ptrCast(desk);
    return success;
}

fn vkDestroyCommandPool(
    _: vk.VkDevice,
    given: vk.VkCommandPool,
    _: Hooks,
) callconv(.c) void {
    const desk = objectOf(Desk, given) orelse return;
    for (desk.records.items) |record| {
        record.deinit();
        gpa.destroy(record);
    }
    desk.records.deinit(gpa);
    gpa.destroy(desk);
}

fn vkResetCommandPool(
    _: vk.VkDevice,
    given: vk.VkCommandPool,
    _: vk.VkCommandPoolResetFlags,
) callconv(.c) Result {
    for (objectOf(Desk, given).?.records.items) |record| record.clear();
    return success;
}

fn vkAllocateCommandBuffers(
    _: vk.VkDevice,
    info: [*c]const vk.VkCommandBufferAllocateInfo,
    out: [*c]Commands,
) callconv(.c) Result {
    const desk = objectOf(Desk, info.*.commandPool).?;
    const count = info.*.commandBufferCount;
    desk.records.ensureUnusedCapacity(gpa, count) catch return no_memory;
    for (out[0..count]) |*to| {
        const record = gpa.create(Record) catch return no_memory;
        record.* = .init(gpa);
        desk.records.appendAssumeCapacity(record);
        to.* = @ptrCast(record);
    }
    return success;
}

fn vkBeginCommandBuffer(
    given: Commands,
    _: [*c]const vk.VkCommandBufferBeginInfo,
) callconv(.c) Result {
    recordOf(given).clear();
    return success;
}

fn vkEndCommandBuffer(given: Commands) callconv(.c) Result {
    return if (recordOf(given).short) no_memory else success;
}

fn vkQueueSubmit(
    queue: vk.VkQueue,
    count: u32,
    submits: [*c]const vk.VkSubmitInfo,
    given: vk.VkFence,
) callconv(.c) Result {
    const root = rootOf(queue);
    root.lists.clearRetainingCapacity();
    for (some(submits, count)) |submit| {
        for (some(submit.pCommandBuffers, submit.commandBufferCount)) |commands| {
            root.lists.append(gpa, &recordOf(commands).commands) catch return no_memory;
        }
    }
    const lists: []const *port.Commands = root.lists.items;
    const ticket = root.ask("submit", .{lists}) catch |failure| return resultOf(failure);
    if (objectOf(port.Fence, given)) |fence| fence.* = .{ .ticket = ticket };
    return success;
}

fn vkCreateFence(
    _: vk.VkDevice,
    info: [*c]const vk.VkFenceCreateInfo,
    _: Hooks,
    out: [*c]vk.VkFence,
) callconv(.c) Result {
    const fence = gpa.create(port.Fence) catch return no_memory;
    fence.* = .{ .signaled = info.*.flags & vk.VK_FENCE_CREATE_SIGNALED_BIT != 0 };
    out.* = @ptrCast(fence);
    return success;
}

fn vkDestroyFence(_: vk.VkDevice, given: vk.VkFence, _: Hooks) callconv(.c) void {
    gpa.destroy(objectOf(port.Fence, given) orelse return);
}

fn vkWaitForFences(
    handle: vk.VkDevice,
    count: u32,
    fences: [*c]const vk.VkFence,
    _: vk.VkBool32,
    timeout: u64,
) callconv(.c) Result {
    const root = rootOf(handle);
    for (some(fences, count)) |given| {
        const fence = objectOf(port.Fence, given).?;
        if (fence.signaled) continue;
        if (fence.ticket == 0) return vk.VK_TIMEOUT;
        const args = .{ fence.ticket, timeout };
        const ended = root.ask("reached", args) catch |failure| return resultOf(failure);
        if (!ended) return vk.VK_TIMEOUT;
        fence.signaled = true;
    }
    return success;
}

fn vkResetFences(
    _: vk.VkDevice,
    count: u32,
    fences: [*c]const vk.VkFence,
) callconv(.c) Result {
    for (some(fences, count)) |given| objectOf(port.Fence, given).?.* = .{};
    return success;
}

fn vkCreateSemaphore(
    _: vk.VkDevice,
    _: [*c]const vk.VkSemaphoreCreateInfo,
    _: Hooks,
    out: [*c]vk.VkSemaphore,
) callconv(.c) Result {
    out.* = @ptrCast(&token);
    return success;
}

fn vkDestroySemaphore(_: vk.VkDevice, _: vk.VkSemaphore, _: Hooks) callconv(.c) void {}

fn vkCreateQueryPool(
    handle: vk.VkDevice,
    info: [*c]const vk.VkQueryPoolCreateInfo,
    _: Hooks,
    out: [*c]vk.VkQueryPool,
) callconv(.c) Result {
    if (info.*.queryType != vk.VK_QUERY_TYPE_TIMESTAMP) return refuse("queries but time stamps");
    const stamps = gpa.create(port.Stamps) catch return no_memory;
    stamps.* = .{ .count = info.*.queryCount };
    return make(rootOf(handle), "makeStamps", stamps, out);
}

fn vkDestroyQueryPool(handle: vk.VkDevice, given: vk.VkQueryPool, _: Hooks) callconv(.c) void {
    drop(port.Stamps, rootOf(handle), "dropStamps", given);
}

fn vkGetQueryPoolResults(
    handle: vk.VkDevice,
    given: vk.VkQueryPool,
    first: u32,
    count: u32,
    _: usize,
    out: ?*anyopaque,
    stride: vk.VkDeviceSize,
    flags: vk.VkQueryResultFlags,
) callconv(.c) Result {
    const wide = flags & vk.VK_QUERY_RESULT_64_BIT != 0 and stride == @sizeOf(u64);
    if (!wide) return refuse("time stamps of another size");
    const values: [*]u64 = @ptrCast(@alignCast(out.?));
    const args = .{ objectOf(port.Stamps, given).?, first, values[0..count] };
    return if (rootOf(handle).ask("readStamps", args)) success else vk.VK_NOT_READY;
}

fn vkCmdBeginRendering(
    given: Commands,
    info: [*c]const vk.VkRenderingInfo,
) callconv(.c) void {
    recordOf(given).begin(info);
}

fn vkCmdEndRendering(given: Commands) callconv(.c) void {
    recordOf(given).add(.end);
}

fn vkCmdBindPipeline(
    given: Commands,
    _: vk.VkPipelineBindPoint,
    pipeline: vk.VkPipeline,
) callconv(.c) void {
    recordOf(given).add(.{ .pipeline = objectOf(port.Pipeline, pipeline) orelse return });
}

fn vkCmdBindDescriptorSets(
    given: Commands,
    _: vk.VkPipelineBindPoint,
    _: vk.VkPipelineLayout,
    first: u32,
    count: u32,
    sets: [*c]const vk.VkDescriptorSet,
    start_count: u32,
    starts: [*c]const u32,
) callconv(.c) void {
    recordOf(given).bind(first, some(sets, count), some(starts, start_count));
}

fn vkCmdPushConstants(
    given: Commands,
    _: vk.VkPipelineLayout,
    _: vk.VkShaderStageFlags,
    at: u32,
    size: u32,
    values: ?*const anyopaque,
) callconv(.c) void {
    const bytes: [*]const u8 = @ptrCast(values.?);
    recordOf(given).push(at, bytes[0..size]);
}

fn vkCmdBindVertexBuffers(
    given: Commands,
    first: u32,
    count: u32,
    buffers: [*c]const vk.VkBuffer,
    starts: [*c]const vk.VkDeviceSize,
) callconv(.c) void {
    if (first != 0 or count != 1) {
        _ = refuse("more than one vertex buffer");
        return;
    }
    const buffer = objectOf(port.Buffer, buffers[0]) orelse return;
    recordOf(given).add(.{ .vertices = .{ .buffer = buffer, .at = starts[0] } });
}

fn vkCmdBindIndexBuffer(
    given: Commands,
    from: vk.VkBuffer,
    at: vk.VkDeviceSize,
    size: vk.VkIndexType,
) callconv(.c) void {
    if (size != vk.VK_INDEX_TYPE_UINT32) {
        _ = refuse("indices of 16 bits");
        return;
    }
    const buffer = objectOf(port.Buffer, from) orelse return;
    recordOf(given).add(.{ .indices = .{ .buffer = buffer, .at = at } });
}

fn vkCmdDraw(
    given: Commands,
    count: u32,
    instances: u32,
    first: u32,
    first_instance: u32,
) callconv(.c) void {
    recordOf(given).add(.{ .draw = .{
        .count = count,
        .instances = instances,
        .first = first,
        .first_instance = first_instance,
    } });
}

fn vkCmdDrawIndexed(
    given: Commands,
    count: u32,
    instances: u32,
    first: u32,
    base: i32,
    first_instance: u32,
) callconv(.c) void {
    recordOf(given).add(.{ .draw_indexed = .{
        .count = count,
        .instances = instances,
        .first = first,
        .base = base,
        .first_instance = first_instance,
    } });
}

fn vkCmdDrawIndexedIndirect(
    _: Commands,
    _: vk.VkBuffer,
    _: vk.VkDeviceSize,
    _: u32,
    _: u32,
) callconv(.c) void {
    _ = refuse("indirect draws");
}

fn vkCmdExecuteCommands(
    given: Commands,
    count: u32,
    lists: [*c]const Commands,
) callconv(.c) void {
    for (some(lists, count)) |one| recordOf(given).add(.{ .run = &recordOf(one).commands });
}

fn vkCmdSetViewport(
    given: Commands,
    _: u32,
    _: u32,
    viewports: [*c]const vk.VkViewport,
) callconv(.c) void {
    recordOf(given).add(.{ .viewport = viewports[0] });
}

fn vkCmdSetScissor(
    given: Commands,
    _: u32,
    _: u32,
    scissors: [*c]const vk.VkRect2D,
) callconv(.c) void {
    recordOf(given).add(.{ .scissor = scissors[0] });
}

fn vkCmdPipelineBarrier(
    _: Commands,
    _: vk.VkPipelineStageFlags,
    _: vk.VkPipelineStageFlags,
    _: vk.VkDependencyFlags,
    _: u32,
    _: [*c]const vk.VkMemoryBarrier,
    _: u32,
    _: [*c]const vk.VkBufferMemoryBarrier,
    _: u32,
    _: [*c]const vk.VkImageMemoryBarrier,
) callconv(.c) void {}

fn vkCmdResetQueryPool(_: Commands, _: vk.VkQueryPool, _: u32, _: u32) callconv(.c) void {}

fn vkCmdWriteTimestamp(
    given: Commands,
    _: vk.VkPipelineStageFlagBits,
    pool: vk.VkQueryPool,
    index: u32,
) callconv(.c) void {
    const stamps = objectOf(port.Stamps, pool) orelse return;
    recordOf(given).add(.{ .stamp = .{ .stamps = stamps, .index = index } });
}

fn vkCmdCopyBuffer(
    given: Commands,
    source: vk.VkBuffer,
    goal: vk.VkBuffer,
    count: u32,
    regions: [*c]const vk.VkBufferCopy,
) callconv(.c) void {
    const from = objectOf(port.Buffer, source).?;
    const to = objectOf(port.Buffer, goal).?;
    for (some(regions, count)) |region| {
        recordOf(given).add(.{ .copy_buffer = .{ .from = from, .to = to, .region = region } });
    }
}

fn vkCmdCopyImage(
    given: Commands,
    source: vk.VkImage,
    _: vk.VkImageLayout,
    goal: vk.VkImage,
    _: vk.VkImageLayout,
    count: u32,
    regions: [*c]const vk.VkImageCopy,
) callconv(.c) void {
    const from = objectOf(port.Image, source).?;
    const to = objectOf(port.Image, goal).?;
    for (some(regions, count)) |region| {
        recordOf(given).add(.{ .copy_image = .{ .from = from, .to = to, .region = region } });
    }
}

fn vkCmdCopyImageToBuffer(
    given: Commands,
    source: vk.VkImage,
    _: vk.VkImageLayout,
    goal: vk.VkBuffer,
    count: u32,
    regions: [*c]const vk.VkBufferImageCopy,
) callconv(.c) void {
    const from = objectOf(port.Image, source).?;
    const to = objectOf(port.Buffer, goal).?;
    for (some(regions, count)) |region| {
        recordOf(given).add(.{ .read_image = .{ .from = from, .to = to, .region = region } });
    }
}

fn vkCmdCopyBufferToImage(
    given: Commands,
    source: vk.VkBuffer,
    goal: vk.VkImage,
    _: vk.VkImageLayout,
    count: u32,
    regions: [*c]const vk.VkBufferImageCopy,
) callconv(.c) void {
    const from = objectOf(port.Buffer, source).?;
    const to = objectOf(port.Image, goal).?;
    for (some(regions, count)) |region| {
        recordOf(given).add(.{ .fill_image = .{ .from = from, .to = to, .region = region } });
    }
}

fn vkCmdBlitImage(
    given: Commands,
    source: vk.VkImage,
    _: vk.VkImageLayout,
    goal: vk.VkImage,
    _: vk.VkImageLayout,
    count: u32,
    regions: [*c]const vk.VkImageBlit,
    filter: vk.VkFilter,
) callconv(.c) void {
    const from = objectOf(port.Image, source).?;
    const to = objectOf(port.Image, goal).?;
    const linear = filter == vk.VK_FILTER_LINEAR;
    for (some(regions, count)) |region| {
        recordOf(given).blit(.{ .from = from, .to = to, .region = region, .linear = linear });
    }
}

fn vkCmdClearColorImage(
    given: Commands,
    goal: vk.VkImage,
    _: vk.VkImageLayout,
    color: [*c]const vk.VkClearColorValue,
    count: u32,
    ranges: [*c]const vk.VkImageSubresourceRange,
) callconv(.c) void {
    const image = objectOf(port.Image, goal).?;
    for (some(ranges, count)) |range| recordOf(given).add(.{ .clear = .{
        .image = image,
        .color = color.*.float32,
        .level = range.baseMipLevel,
        .levels = @min(range.levelCount, image.levels - range.baseMipLevel),
        .layer = range.baseArrayLayer,
        .layers = @min(range.layerCount, image.layers - range.baseArrayLayer),
    } });
}

const testing = std.testing;

test "a call struct gets each of its names, and no name that it does not have" {
    const Few = struct { vkCmdEndRendering: Pfn("CmdEndRendering") };
    const found = callOf(struct {}, Few, "vkCmdEndRendering");
    const wanted: vk.PFN_vkVoidFunction = @ptrCast(&vkCmdEndRendering);
    try testing.expect(found == wanted and found != null);
    try testing.expect(callOf(struct {}, Few, "vkCmdDraw") == null);
}

test "a window offers a paced mode, a mode of the newest image and a torn mode" {
    var modes: [4]vk.VkPresentModeKHR = undefined;
    var count: u32 = modes.len;
    const result = vkGetPhysicalDeviceSurfacePresentModesKHR(null, null, &count, &modes);
    try testing.expectEqual(success, result);
    var known: std.EnumSet(port.Mode) = .empty;
    for (modes[0..count]) |mode| known.insert(modeOf(mode));
    try testing.expectEqual(3, count);
    try testing.expectEqual(3, known.count());
}

test "a device offers the import of shared textures, and a short list says so" {
    var room: [4]vk.VkExtensionProperties = undefined;
    var count: u32 = room.len;
    const all = vkEnumerateDeviceExtensionProperties(null, null, &count, &room);
    try testing.expectEqual(success, all);
    const shares = for (room[0..count]) |*one| {
        const name = std.mem.sliceTo(&one.extensionName, 0);
        if (std.mem.eql(u8, name, "VK_KHR_external_memory_win32")) break true;
    } else false;
    try testing.expect(shares);
    count = 1;
    const cut = vkEnumerateDeviceExtensionProperties(null, null, &count, &room);
    try testing.expectEqual(vk.VK_INCOMPLETE, cut);
    try testing.expectEqual(1, count);
}

test "a window has the images that were asked, and one more where the index is counted" {
    try testing.expectEqual(3, countOf(0, false));
    try testing.expectEqual(5, countOf(5, false));
    try testing.expectEqual(chain_most, countOf(20, false));
    try testing.expectEqual(4, countOf(3, true));
    try testing.expectEqual(chain_most, countOf(20, true));
}

test "constants go to memory that the processor writes" {
    const uniform: u32 = vk.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT;
    const copies: u32 = vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    try testing.expectEqual(0, memoryOf(uniform | copies) & local_memory);
    try testing.expect(memoryOf(copies) & local_memory != 0);
    try testing.expect(memoryOf(vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT) & local_memory != 0);
}

test {
    _ = formats;
    _ = programs;
    _ = records;
    _ = @import("share.zig");
    _ = @import("d3d12_state.zig");
    _ = @import("d3d12_plan.zig");
    _ = @import("d3d11_feed.zig");
    if (builtin.os.tag == .windows) _ = @import("d3d11_gpu.zig");
}
