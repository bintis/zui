// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const builtin = @import("builtin");
const std = @import("std");
const vk = @import("vulkan");
const zui = @import("../root.zig");
const switches = @import("../features.zig").active;
const system = @import("window_system.zig");
const Pipelines = @import("pipelines.zig").Pipelines;
const pipeline_cache = @import("pipeline_cache.zig");
const clock = @import("memory.zig").clock;
const desktop = @import("../features.zig").desktop;

pub const color_format: vk.VkFormat =
    if (system.android) vk.VK_FORMAT_R8G8B8A8_UNORM else vk.VK_FORMAT_B8G8R8A8_UNORM;
const log = std.log.scoped(.zui);

const Needs = vk.VkMemoryRequirements;
const Flags = vk.VkMemoryPropertyFlags;

pub fn Pfn(comptime name: []const u8) type {
    return @typeInfo(@field(vk, "PFN_vk" ++ name)).optional.child;
}

fn load(comptime Calls: type, get: anytype, owner: anytype) !Calls {
    var calls: Calls = undefined;
    inline for (@typeInfo(Calls).@"struct".field_names) |field| {
        const found = get(owner, field) orelse return missing(field);
        @field(calls, field) = @ptrCast(found);
    }
    return calls;
}

pub const InstanceCalls = struct {
    vkDestroyInstance: Pfn("DestroyInstance"),
    vkEnumeratePhysicalDevices: Pfn("EnumeratePhysicalDevices"),
    vkGetPhysicalDeviceProperties: Pfn("GetPhysicalDeviceProperties"),
    vkGetPhysicalDeviceFeatures: Pfn("GetPhysicalDeviceFeatures"),
    vkGetPhysicalDeviceQueueFamilyProperties: Pfn("GetPhysicalDeviceQueueFamilyProperties"),
    vkGetPhysicalDeviceMemoryProperties: Pfn("GetPhysicalDeviceMemoryProperties"),
    vkEnumerateDeviceExtensionProperties: Pfn("EnumerateDeviceExtensionProperties"),
    vkCreateDevice: Pfn("CreateDevice"),
    vkGetDeviceProcAddr: Pfn("GetDeviceProcAddr"),
    vkDestroySurfaceKHR: Pfn("DestroySurfaceKHR"),
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR: Pfn("GetPhysicalDeviceSurfaceCapabilitiesKHR"),
    vkGetPhysicalDeviceSurfacePresentModesKHR: Pfn("GetPhysicalDeviceSurfacePresentModesKHR"),
    vkGetPhysicalDeviceFormatProperties2: Pfn("GetPhysicalDeviceFormatProperties2"),
};

pub const ExportCalls = struct {
    vkGetMemoryFdKHR: Pfn("GetMemoryFdKHR"),
    vkGetSemaphoreFdKHR: Pfn("GetSemaphoreFdKHR"),
    vkGetImageDrmFormatModifierPropertiesEXT: Pfn("GetImageDrmFormatModifierPropertiesEXT"),
    vkGetImageSubresourceLayout: Pfn("GetImageSubresourceLayout"),
};
const maintenance1 = "VK_KHR_swapchain_maintenance1";
const maintenance_ext = "VK_EXT_swapchain_maintenance1";
const exports = [_][:0]const u8{
    "VK_EXT_image_drm_format_modifier",
    "VK_EXT_external_memory_dma_buf",
    "VK_KHR_external_memory_fd",
    "VK_KHR_external_semaphore_fd",
};

pub const DeviceCalls = struct {
    vkDestroyDevice: Pfn("DestroyDevice"),
    vkGetDeviceQueue: Pfn("GetDeviceQueue"),
    vkDeviceWaitIdle: Pfn("DeviceWaitIdle"),
    vkCreateSwapchainKHR: Pfn("CreateSwapchainKHR"),
    vkDestroySwapchainKHR: Pfn("DestroySwapchainKHR"),
    vkGetSwapchainImagesKHR: Pfn("GetSwapchainImagesKHR"),
    vkAcquireNextImageKHR: Pfn("AcquireNextImageKHR"),
    vkQueuePresentKHR: Pfn("QueuePresentKHR"),
    vkCreateImage: Pfn("CreateImage"),
    vkDestroyImage: Pfn("DestroyImage"),
    vkGetImageMemoryRequirements: Pfn("GetImageMemoryRequirements"),
    vkBindImageMemory: Pfn("BindImageMemory"),
    vkCreateImageView: Pfn("CreateImageView"),
    vkDestroyImageView: Pfn("DestroyImageView"),
    vkCreateSampler: Pfn("CreateSampler"),
    vkDestroySampler: Pfn("DestroySampler"),
    vkCreateBuffer: Pfn("CreateBuffer"),
    vkDestroyBuffer: Pfn("DestroyBuffer"),
    vkGetBufferMemoryRequirements: Pfn("GetBufferMemoryRequirements"),
    vkBindBufferMemory: Pfn("BindBufferMemory"),
    vkAllocateMemory: Pfn("AllocateMemory"),
    vkFreeMemory: Pfn("FreeMemory"),
    vkMapMemory: Pfn("MapMemory"),
    vkCreateShaderModule: Pfn("CreateShaderModule"),
    vkDestroyShaderModule: Pfn("DestroyShaderModule"),
    vkCreateDescriptorSetLayout: Pfn("CreateDescriptorSetLayout"),
    vkDestroyDescriptorSetLayout: Pfn("DestroyDescriptorSetLayout"),
    vkCreatePipelineLayout: Pfn("CreatePipelineLayout"),
    vkDestroyPipelineLayout: Pfn("DestroyPipelineLayout"),
    vkCreateGraphicsPipelines: Pfn("CreateGraphicsPipelines"),
    vkDestroyPipeline: Pfn("DestroyPipeline"),
    vkCreatePipelineCache: Pfn("CreatePipelineCache"),
    vkDestroyPipelineCache: Pfn("DestroyPipelineCache"),
    vkGetPipelineCacheData: Pfn("GetPipelineCacheData"),
    vkCreateDescriptorPool: Pfn("CreateDescriptorPool"),
    vkDestroyDescriptorPool: Pfn("DestroyDescriptorPool"),
    vkAllocateDescriptorSets: Pfn("AllocateDescriptorSets"),
    vkFreeDescriptorSets: Pfn("FreeDescriptorSets"),
    vkUpdateDescriptorSets: Pfn("UpdateDescriptorSets"),
    vkCreateCommandPool: Pfn("CreateCommandPool"),
    vkDestroyCommandPool: Pfn("DestroyCommandPool"),
    vkResetCommandPool: Pfn("ResetCommandPool"),
    vkAllocateCommandBuffers: Pfn("AllocateCommandBuffers"),
    vkBeginCommandBuffer: Pfn("BeginCommandBuffer"),
    vkEndCommandBuffer: Pfn("EndCommandBuffer"),
    vkQueueSubmit: Pfn("QueueSubmit"),
    vkCreateFence: Pfn("CreateFence"),
    vkDestroyFence: Pfn("DestroyFence"),
    vkWaitForFences: Pfn("WaitForFences"),
    vkResetFences: Pfn("ResetFences"),
    vkCreateSemaphore: Pfn("CreateSemaphore"),
    vkDestroySemaphore: Pfn("DestroySemaphore"),
    vkCmdBeginRendering: Pfn("CmdBeginRendering"),
    vkCmdEndRendering: Pfn("CmdEndRendering"),
    vkCmdBindPipeline: Pfn("CmdBindPipeline"),
    vkCmdBindDescriptorSets: Pfn("CmdBindDescriptorSets"),
    vkCmdPushConstants: Pfn("CmdPushConstants"),
    vkCmdDraw: Pfn("CmdDraw"),
    vkCmdSetViewport: Pfn("CmdSetViewport"),
    vkCmdSetScissor: Pfn("CmdSetScissor"),
    vkCmdPipelineBarrier: Pfn("CmdPipelineBarrier"),
    vkCreateQueryPool: Pfn("CreateQueryPool"),
    vkDestroyQueryPool: Pfn("DestroyQueryPool"),
    vkCmdResetQueryPool: Pfn("CmdResetQueryPool"),
    vkCmdWriteTimestamp: Pfn("CmdWriteTimestamp"),
    vkGetQueryPoolResults: Pfn("GetQueryPoolResults"),
    vkCmdCopyBuffer: Pfn("CmdCopyBuffer"),
    vkCmdCopyImage: Pfn("CmdCopyImage"),
    vkCmdCopyImageToBuffer: Pfn("CmdCopyImageToBuffer"),
    vkCmdCopyBufferToImage: Pfn("CmdCopyBufferToImage"),
    vkCmdBlitImage: Pfn("CmdBlitImage"),
    vkCmdClearColorImage: Pfn("CmdClearColorImage"),
};

pub const HostHeap = struct {
    bytes: std.atomic.Value(usize) = .init(0),

    pub const countable = @TypeOf(std.c.malloc_usable_size) != void;
    pub var vulkan: HostHeap = .{};
    pub var count_vulkan = false;

    pub fn held(h: *HostHeap, block: ?*anyopaque, before: usize) ?*anyopaque {
        const kept = block orelse return null;
        _ = h.bytes.fetchAdd(std.c.malloc_usable_size(kept), .monotonic);
        _ = h.bytes.fetchSub(before, .monotonic);
        return kept;
    }

    pub fn free(h: *HostHeap, block: ?*anyopaque) void {
        _ = h.bytes.fetchSub(std.c.malloc_usable_size(block), .monotonic);
        std.c.free(block);
    }
};

pub const Trace = struct {
    pub var on = false;
    pub var taken: std.atomic.Value(u64) = .init(0);
};

const windows_world = switches.world and builtin.os.tag == .windows;
const Scope = vk.VkSystemAllocationScope;
const narrow = @alignOf(std.c.max_align_t);
const host_calls: vk.VkAllocationCallbacks = .{
    .pfnAllocation = &hostAlloc,
    .pfnReallocation = &hostRealloc,
    .pfnFree = &hostFree,
};

fn hostAlloc(_: ?*anyopaque, size: usize, alignment: usize, _: Scope) callconv(.c) ?*anyopaque {
    if (alignment <= narrow) return HostHeap.vulkan.held(std.c.malloc(size), 0);
    var block: ?*anyopaque = null;
    _ = std.c.posix_memalign(&block, alignment, size);
    return HostHeap.vulkan.held(block, 0);
}

fn hostRealloc(
    _: ?*anyopaque,
    old: ?*anyopaque,
    size: usize,
    alignment: usize,
    scope: Scope,
) callconv(.c) ?*anyopaque {
    const block = old orelse return hostAlloc(null, size, alignment, scope);
    if (size == 0) {
        hostFree(null, block);
        return null;
    }
    const before = std.c.malloc_usable_size(block);
    const moved = if (alignment <= narrow)
        std.c.realloc(block, size)
    else
        wide(block, before, size, alignment);
    return HostHeap.vulkan.held(moved, before);
}

fn wide(block: *anyopaque, len: usize, size: usize, alignment: usize) ?*anyopaque {
    inline for (5..13) |shift| if (alignment == 1 << shift) {
        const start: [*]align(1 << shift) u8 = @ptrCast(@alignCast(block));
        const moved = std.heap.c_allocator.realloc(start[0..len], size) catch return null;
        return @ptrCast(moved.ptr);
    };
    return null;
}

fn hostFree(_: ?*anyopaque, block: ?*anyopaque) callconv(.c) void {
    HostHeap.vulkan.free(block);
}

pub var runs: zui.Graphics = .automatic;

fn graphicsOrder(wanted: zui.Graphics) []const zui.Graphics {
    if (builtin.os.tag != .windows) return &.{.vulkan};
    return switch (wanted) {
        .automatic, .vulkan => &.{ .vulkan, .d3d12, .d3d11 },
        .d3d12 => &.{ .d3d12, .vulkan, .d3d11 },
        .d3d11 => &.{ .d3d11, .vulkan, .d3d12 },
    };
}

pub const Device = struct {
    library: system.Loader,
    instance: vk.VkInstance,
    physical: vk.VkPhysicalDevice,
    handle: vk.VkDevice,
    queue: vk.VkQueue,
    family: u32,
    memory: vk.VkPhysicalDeviceMemoryProperties,
    present_regions: bool,
    compressed: bool,
    indirect: if (switches.world) bool else void,
    import_dmabuf: bool = false,
    import_win32: bool = false,
    import_metal: bool = false,
    max_image_dim: u32 = 4096,
    tick: f64,
    spare_bits: u6 = 0,
    zero: [2]u64 = .{ 0, 0 },
    calibrate: ?Pfn("GetCalibratedTimestampsKHR") = null,
    capabilities: ?Pfn("GetPhysicalDeviceSurfaceCapabilities2KHR") = null,
    exporting: ?ExportCalls = null,
    i: InstanceCalls,
    s: system.Calls,
    d: DeviceCalls,
    pipelines: ?*Pipelines = null,
    users: u32 = 0,
    host: ?*const vk.VkAllocationCallbacks = null,
    cache_key: pipeline_cache.Key = .{},
    generation: if (desktop) u64 else void = if (desktop) 0 else {},

    var shared: ?*Device = null;
    var failed: ?*Device = null;
    var generation_id: u64 = 0;

    pub fn lost(self: *const Device) bool {
        return failed == self;
    }

    fn track(result: vk.VkResult) void {
        if (result != vk.VK_ERROR_DEVICE_LOST) return;
        const device = shared orelse return;
        device.invalidate();
    }

    pub fn invalidate(device: *Device) void {
        if (device != shared or device.lost()) return;
        failed = device;
        device.renew();
    }

    fn renew(device: *Device) void {
        generation_id +%= 1;
        device.generation = generation_id;
    }

    pub fn acquire(display: *system.Connection) !*Device {
        if (shared) |device| {
            if (comptime desktop) if (device.lost()) return error.DeviceLost;
            device.users += 1;
            return device;
        }
        const device = try std.heap.c_allocator.create(Device);
        errdefer std.heap.c_allocator.destroy(device);
        if (comptime windows_world) Cycles.start = Cycles.pair();
        if (comptime switches.direct) try device.openFirst(display) else {
            const narrowed = system.choose();
            open(device, {}, display) catch |failure| {
                if (!narrowed) return failure;
                log.warn("device open with the chosen driver failed: {t}", .{failure});
                system.forget();
                try open(device, {}, display);
            };
        }
        device.users = 1;
        if (comptime desktop) device.renew();
        shared = device;
        return device;
    }

    pub fn release(self: *Device) void {
        self.users -= 1;
        if (self.users != 0) return;
        shared = null;
        if (comptime switches.direct) runs = .automatic;
        if (comptime desktop) failed = null;
        _ = self.d.vkDeviceWaitIdle(self.handle);
        if (self.pipelines) |pipelines| pipelines.destroy();
        self.d.vkDestroyDevice(self.handle, self.host);
        self.i.vkDestroyInstance(self.instance, self.host);
        self.library.close();
        std.heap.c_allocator.destroy(self);
    }

    fn openFirst(self: *Device, display: *system.Connection) !void {
        const order = graphicsOrder(zui.graphics);
        for (order, 1..) |graphics, tried| {
            self.start(graphics, display) catch |failure| {
                if (tried == order.len) return failure;
                log.warn("graphics {t} do not run: {t}", .{ graphics, failure });
                continue;
            };
            runs = graphics;
            return;
        }
    }

    fn start(self: *Device, graphics: zui.Graphics, display: *system.Connection) !void {
        const narrowed = graphics == .vulkan and system.choose();
        self.open(graphics, display) catch |failure| {
            if (!narrowed) return failure;
            log.warn("device open with the chosen driver failed: {t}", .{failure});
            system.forget();
            try self.open(graphics, display);
        };
    }

    fn open(self: *Device, kind: system.Kind, display: *system.Connection) !void {
        var library = try system.openLoader(kind);
        errdefer library.close();
        const get = library.lookup(Pfn("GetInstanceProcAddr"), "vkGetInstanceProcAddr") orelse
            return missing("vkGetInstanceProcAddr");
        const named = get(null, "vkCreateInstance") orelse return missing("vkCreateInstance");
        const create: Pfn("CreateInstance") = @ptrCast(named);
        const listed_name = get(null, "vkEnumerateInstanceExtensionProperties") orelse
            return missing("vkEnumerateInstanceExtensionProperties");
        const list: Pfn("EnumerateInstanceExtensionProperties") = @ptrCast(listed_name);
        var instance_offer: [128]vk.VkExtensionProperties = undefined;
        var offer_count: u32 = instance_offer.len;
        if (list(null, &offer_count, &instance_offer) < 0) offer_count = 0;
        const offer = instance_offer[0..offer_count];
        const portable = has(offer, "VK_KHR_portability_enumeration");
        const enumerated = system.instance_flags == 0 or portable;
        var instance_names: [8][*c]const u8 = undefined;
        var instance_count = system.instance_extensions.len - @intFromBool(!enumerated);
        @memcpy(instance_names[0..instance_count], system.instance_extensions[0..instance_count]);
        const query_name = "VK_KHR_get_surface_capabilities2";
        const khr_name = "VK_KHR_surface_maintenance1";
        const ext_name = "VK_EXT_surface_maintenance1";
        const surface_khr = has(offer, query_name) and has(offer, khr_name);
        const surface_ext = desktop and has(offer, query_name) and has(offer, ext_name);
        const surface_names = [_]struct { bool, [*c]const u8 }{
            .{ surface_khr or surface_ext, query_name },
            .{ surface_khr, khr_name },
            .{ surface_ext, ext_name },
        };
        for (surface_names) |entry| {
            const offered, const name = entry;
            if (!offered) continue;
            instance_names[instance_count] = name;
            instance_count += 1;
        }
        const application = vk.VkApplicationInfo{
            .sType = vk.VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = "zui",
            .apiVersion = vk.VK_API_VERSION_1_3,
        };
        const instance_info = vk.VkInstanceCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .flags = if (enumerated) system.instance_flags else 0,
            .pApplicationInfo = &application,
            .enabledExtensionCount = @intCast(instance_count),
            .ppEnabledExtensionNames = &instance_names,
        };
        const host: ?*const vk.VkAllocationCallbacks =
            if (HostHeap.countable and HostHeap.count_vulkan) &host_calls else null;
        var instance: vk.VkInstance = null;
        try check(create(&instance_info, host, &instance));
        const i = try load(InstanceCalls, get, instance);
        errdefer i.vkDestroyInstance(instance, host);
        const s = try load(system.Calls, get, instance);

        var found: [8]vk.VkPhysicalDevice = undefined;
        var count: u32 = found.len;
        const listed = i.vkEnumeratePhysicalDevices(instance, &count, &found);
        if (listed != vk.VK_SUCCESS and listed != vk.VK_INCOMPLETE) try check(listed);
        if (comptime windows_world) {
            std.sort.insertion(vk.VkPhysicalDevice, found[0..count], &i, strongerFirst);
        }
        var chosen: ?vk.VkPhysicalDevice = null;
        var family: Family = .{};
        var properties: vk.VkPhysicalDeviceProperties = undefined;
        var available: [512]vk.VkExtensionProperties = undefined;
        var available_count: u32 = 0;
        var rendering: Rendering = .{};
        for (found[0..count]) |candidate| {
            i.vkGetPhysicalDeviceProperties(candidate, &properties);
            available_count = available.len;
            const enumerate = i.vkEnumerateDeviceExtensionProperties;
            const listing = enumerate(candidate, null, &available_count, &available);
            if (listing != vk.VK_SUCCESS and listing != vk.VK_INCOMPLETE) available_count = 0;
            rendering = dynamicRendering(properties.apiVersion, available[0..available_count]);
            const usable = rendering.missing == null;
            const drawn = if (usable) drawFamily(&i, &s, candidate, display) else null;
            family = drawn orelse {
                const name = std.mem.sliceTo(&properties.deviceName, 0);
                const what = rendering.missing orelse "graphics queue that presents";
                const api = properties.apiVersion;
                log.warn("device {s} skipped: API 0x{x}, no {s}", .{ name, api, what });
                continue;
            };
            chosen = candidate;
            break;
        }
        const physical = chosen orelse {
            const api = if (count == 0) 0 else properties.apiVersion;
            log.warn("no Vulkan device: {d} listed, last API 0x{x}", .{ count, api });
            return error.NoVulkanDevice;
        };

        const known = available[0..available_count];
        const regions = presentRegions(known, system.android);
        const capabilities_call = get(instance, "vkGetPhysicalDeviceSurfaceCapabilities2KHR");
        const swapchain_khr = surface_khr and has(known, maintenance1);
        const swapchain_ext = surface_ext and has(known, maintenance_ext);
        const features_call = get(instance, "vkGetPhysicalDeviceFeatures2");
        const swapchain_listed = swapchain_khr or swapchain_ext;
        const swapchain_maintained = swapchain_listed and (!desktop or
            (capabilities_call != null and presentFences(physical, features_call)));
        const exportable = for (exports) |name| {
            if (!has(known, name)) break false;
        } else true;
        const can_dmabuf = builtin.os.tag == .linux and !system.android and
            has(known, "VK_EXT_external_memory_dma_buf") and
            has(known, "VK_KHR_external_memory_fd");
        const can_win32 = builtin.os.tag == .windows and
            has(known, "VK_KHR_external_memory_win32");
        const can_metal = system.apple and
            has(known, "VK_EXT_metal_objects");
        var extensions: [16][*c]const u8 = @splat("VK_KHR_swapchain");
        var extension_count: u32 = 1;
        const optional = [_][:0]const u8{
            "VK_KHR_incremental_present",
            "VK_KHR_portability_subset",
            "VK_EXT_calibrated_timestamps",
        };
        for (optional) |name| {
            if (!has(known, name)) continue;
            extensions[extension_count] = name;
            extension_count += 1;
        }
        if (swapchain_maintained) {
            extensions[extension_count] = if (swapchain_khr) maintenance1 else maintenance_ext;
            extension_count += 1;
        }
        if (exportable) {
            for (exports) |name| {
                extensions[extension_count] = name;
                extension_count += 1;
            }
        } else if (can_dmabuf) {
            for ([_][:0]const u8{
                "VK_EXT_external_memory_dma_buf",
                "VK_KHR_external_memory_fd",
            }) |name| {
                extensions[extension_count] = name;
                extension_count += 1;
            }
            if (has(known, "VK_EXT_image_drm_format_modifier")) {
                extensions[extension_count] = "VK_EXT_image_drm_format_modifier";
                extension_count += 1;
            }
        }
        const modified = can_dmabuf and has(known, "VK_EXT_image_drm_format_modifier");
        if ((exportable or modified) and properties.apiVersion < vk.VK_API_VERSION_1_2) {
            extensions[extension_count] = "VK_KHR_image_format_list";
            extension_count += 1;
        }
        for (rendering.enable) |name| {
            extensions[extension_count] = name;
            extension_count += 1;
        }
        if (can_win32) {
            extensions[extension_count] = "VK_KHR_external_memory_win32";
            extension_count += 1;
        }
        if (can_metal) {
            extensions[extension_count] = "VK_EXT_metal_objects";
            extension_count += 1;
        }
        var offered: vk.VkPhysicalDeviceFeatures = undefined;
        i.vkGetPhysicalDeviceFeatures(physical, &offered);
        const handle = try createDevice(
            &i,
            physical,
            family.index,
            &offered,
            swapchain_maintained,
            rendering,
            extensions[0..extension_count],
            host,
        );
        const monotonic = builtin.os.tag == .linux and !system.android;
        const lookup = DeviceLookup{
            .get = i.vkGetDeviceProcAddr,
            .handle = handle,
            .suffix = rendering.enable.len != 0,
        };
        const d = try load(DeviceCalls, deviceCall, lookup);
        const export_calls: ?ExportCalls = if (!exportable) null else load(
            ExportCalls,
            i.vkGetDeviceProcAddr,
            handle,
        ) catch |failure| blk: {
            log.warn("export calls load failed: {t}", .{failure});
            break :blk null;
        };
        errdefer d.vkDestroyDevice(handle, host);

        self.* = .{
            .library = library,
            .instance = instance,
            .physical = physical,
            .handle = handle,
            .queue = null,
            .family = family.index,
            .memory = undefined,
            .present_regions = regions,
            .compressed = offered.textureCompressionBC != 0,
            .indirect = if (comptime switches.world)
                offered.multiDrawIndirect & offered.drawIndirectFirstInstance != 0
            else {},
            .import_dmabuf = can_dmabuf,
            .import_win32 = can_win32,
            .import_metal = can_metal,
            .max_image_dim = properties.limits.maxImageDimension2D,
            .tick = if (family.stamp_bits == 0) 0 else properties.limits.timestampPeriod,
            .spare_bits = @intCast(64 - @max(1, family.stamp_bits)),
            .cache_key = .{
                .vendor = properties.vendorID,
                .device = properties.deviceID,
                .uuid = properties.pipelineCacheUUID,
            },
            .calibrate = if (monotonic and has(known, "VK_EXT_calibrated_timestamps"))
                @ptrCast(i.vkGetDeviceProcAddr(handle, "vkGetCalibratedTimestampsEXT"))
            else
                null,
            .capabilities = if (swapchain_maintained) @ptrCast(capabilities_call) else null,
            .exporting = if (exportable) export_calls else null,
            .i = i,
            .s = s,
            .d = d,
            .host = host,
        };
        d.vkGetDeviceQueue(handle, family.index, 0, &self.queue);
        i.vkGetPhysicalDeviceMemoryProperties(physical, &self.memory);
    }

    pub fn measure(self: *Device, now_ns: u64) void {
        const sample = self.calibrate orelse return;
        if (now_ns -% self.zero[1] < std.time.ns_per_s) return;
        var infos: [2]vk.VkCalibratedTimestampInfoKHR = @splat(.{
            .sType = vk.VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_KHR,
            .timeDomain = vk.VK_TIME_DOMAIN_DEVICE_KHR,
        });
        infos[1].timeDomain = vk.VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR;
        var stamps: [2]u64 = undefined;
        var deviation: u64 = 0;
        const result = sample(self.handle, infos.len, &infos, &stamps, &deviation);
        if (result == vk.VK_SUCCESS) self.zero = stamps;
    }

    pub fn sinceUs(self: *const Device, stamp: u64, from_ns: u64) i64 {
        const passed_ns = std.math.lossyCast(i64, self.spanNs(self.zero[0], stamp));
        const start_ns: i64 = @bitCast(self.zero[1] -% from_ns);
        return @divTrunc(start_ns +| passed_ns, std.time.ns_per_us);
    }

    pub fn spanNs(self: *const Device, from: u64, to: u64) f64 {
        const ticks = @as(i64, @bitCast((to -% from) << self.spare_bits)) >> self.spare_bits;
        return @as(f64, @floatFromInt(ticks)) * self.tick;
    }

    pub fn allocate(
        self: *const Device,
        needs: Needs,
        choices: []const Flags,
        next: ?*const anyopaque,
    ) !vk.VkDeviceMemory {
        const kinds = self.memory.memoryTypes[0..self.memory.memoryTypeCount];
        const index: u32 = found: for (choices) |flags| {
            for (kinds, 0..) |kind, at| {
                const allowed = (needs.memoryTypeBits >> @intCast(at)) & 1 != 0;
                if (allowed and kind.propertyFlags & flags == flags) break :found @intCast(at);
            }
        } else {
            log.warn("no Vulkan memory type: bits 0x{x}", .{needs.memoryTypeBits});
            return error.NoVulkanMemoryType;
        };
        const info = vk.VkMemoryAllocateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .pNext = next,
            .allocationSize = needs.size,
            .memoryTypeIndex = index,
        };
        var memory: vk.VkDeviceMemory = null;
        const from_ns = clock();
        const result = self.d.vkAllocateMemory(self.handle, &info, null, &memory);
        const busy = desktop and (result == vk.VK_NOT_READY or result == vk.VK_TIMEOUT);
        if (busy) return error.Busy;
        try check(result);
        const took_us = (clock() - from_ns) / std.time.ns_per_us;
        if (comptime switches.world) {
            if (Trace.on) _ = Trace.taken.fetchAdd(needs.size, .monotonic);
        }
        const line = "gpu memory of {d} KiB taken at {d} ns in {d} us";
        log.info(line, .{ needs.size >> 10, from_ns, took_us });
        return memory;
    }

    pub fn freeMemory(self: *const Device, memory: vk.VkDeviceMemory) void {
        const from_ns = clock();
        self.d.vkFreeMemory(self.handle, memory, null);
        const took_us = (clock() - from_ns) / std.time.ns_per_us;
        log.info("gpu memory given back at {d} ns in {d} us", .{ from_ns, took_us });
    }
};

const Cycles = struct {
    const window_ns = std.time.ns_per_ms;
    var start: ?[2]u64 = null;
    var tick_ns: f64 = 0;

    extern "kernel32" fn QueryThreadCycleTime(
        thread: std.os.windows.HANDLE,
        cycles: *u64,
    ) callconv(.winapi) c_int;

    fn pair() [2]u64 {
        var low: u32 = undefined;
        var high: u32 = undefined;
        asm volatile ("rdtsc"
            : [low] "={eax}" (low),
              [high] "={edx}" (high),
        );
        return .{ (@as(u64, high) << 32) | low, clock() };
    }

    fn now() u64 {
        if (tick_ns == 0) tick_ns = measured();
        var cycles: u64 = 0;
        const thread = std.os.windows.GetCurrentThread();
        if (QueryThreadCycleTime(thread, &cycles) == 0) return 0;
        return @intFromFloat(@as(f64, @floatFromInt(cycles)) * tick_ns);
    }

    fn measured() f64 {
        const from = start orelse pair();
        while (true) {
            const to = pair();
            const passed_ns: f64 = @floatFromInt(to[1] - from[1]);
            if (passed_ns < window_ns) continue;
            return passed_ns / @as(f64, @floatFromInt(to[0] - from[0]));
        }
    }
};

pub fn cpuNs() u64 {
    if (comptime windows_world) return Cycles.now();
    const io = std.Io.Threaded.global_single_threaded.io();
    return @intCast(std.Io.Clock.cpu_thread.now(io).nanoseconds);
}

pub fn check(result: vk.VkResult) !void {
    if (result == vk.VK_SUCCESS) return;
    if (comptime desktop) Device.track(result);
    log.warn("vulkan call failed: VkResult {d}", .{result});
    return error.VulkanFailed;
}

pub fn failedOnce(comptime step: []const u8, failure: anytype) bool {
    if (comptime desktop and @TypeOf(failure) == vk.VkResult) Device.track(failure);
    const Seen = struct {
        var kinds: [8]@TypeOf(failure) = undefined;
        var count: usize = 0;
    };
    for (Seen.kinds[0..Seen.count]) |kind| if (kind == failure) return false;
    if (Seen.count == Seen.kinds.len) return false;
    Seen.kinds[Seen.count] = failure;
    Seen.count += 1;
    if (@TypeOf(failure) == vk.VkResult) {
        log.warn("{s} failed: VkResult {d}", .{ step, failure });
    } else log.warn("{s} failed: {t}", .{ step, failure });
    return false;
}

pub fn checked(comptime call: []const u8, result: vk.VkResult) !void {
    if (result == vk.VK_SUCCESS) return;
    if (comptime desktop) Device.track(result);
    const Last = struct {
        var seen: vk.VkResult = vk.VK_SUCCESS;
    };
    if (Last.seen != result) log.warn("{s} failed: VkResult {d}", .{ call, result });
    Last.seen = result;
    return error.VulkanFailed;
}

fn missing(name: []const u8) error{MissingVulkanFunction} {
    log.warn("vulkan function {s} is missing", .{name});
    return error.MissingVulkanFunction;
}

pub fn unavailable(step: []const u8, failure: anyerror) error{Unavailable} {
    log.warn("{s} failed: {t}", .{ step, failure });
    return error.Unavailable;
}

fn presentRegions(known: []const vk.VkExtensionProperties, android: bool) bool {
    return !android and has(known, "VK_KHR_incremental_present");
}

fn has(available: []const vk.VkExtensionProperties, name: []const u8) bool {
    for (available) |*extension| {
        if (std.mem.eql(u8, std.mem.sliceTo(&extension.extensionName, 0), name)) return true;
    }
    return false;
}

const Rendering = struct { enable: []const [:0]const u8 = &.{}, missing: ?[]const u8 = null };

const rendering_extensions = [_][:0]const u8{
    "VK_KHR_dynamic_rendering",
    "VK_KHR_depth_stencil_resolve",
    "VK_KHR_create_renderpass2",
};

fn dynamicRendering(api: u32, known: []const vk.VkExtensionProperties) Rendering {
    if (api >= vk.VK_API_VERSION_1_3) return .{};
    if (api < vk.VK_API_VERSION_1_1) return .{ .missing = "Vulkan 1.1" };
    const all: []const [:0]const u8 = &rendering_extensions;
    const enable = if (api < vk.VK_API_VERSION_1_2) all else all[0..1];
    for (enable) |name| if (!has(known, name)) return .{ .missing = name };
    return .{ .enable = enable };
}

const DeviceLookup = struct { get: Pfn("GetDeviceProcAddr"), handle: vk.VkDevice, suffix: bool };

const rendering_calls = [_][:0]const u8{ "vkCmdBeginRenderingKHR", "vkCmdEndRenderingKHR" };

fn deviceCall(lookup: DeviceLookup, name: [:0]const u8) vk.PFN_vkVoidFunction {
    for (rendering_calls) |call| {
        const core = call[0 .. call.len - 3];
        if (!lookup.suffix or !std.mem.eql(u8, core, name)) continue;
        return lookup.get(lookup.handle, call.ptr);
    }
    return lookup.get(lookup.handle, name.ptr);
}

fn presentFences(physical: vk.VkPhysicalDevice, supports: vk.PFN_vkVoidFunction) bool {
    const read: Pfn("GetPhysicalDeviceFeatures2") = @ptrCast(supports orelse return false);
    var maintained = vk.VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR{
        .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_KHR,
    };
    var info = vk.VkPhysicalDeviceFeatures2{
        .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
        .pNext = &maintained,
    };
    read(physical, &info);
    return maintained.swapchainMaintenance1 != 0;
}

fn createDevice(
    i: *const InstanceCalls,
    physical: vk.VkPhysicalDevice,
    family: u32,
    offered: *const vk.VkPhysicalDeviceFeatures,
    swapchain_maintained: bool,
    rendering: Rendering,
    extensions: []const [*c]const u8,
    host: ?*const vk.VkAllocationCallbacks,
) !vk.VkDevice {
    const features = vk.VkPhysicalDeviceFeatures{
        .textureCompressionBC = offered.textureCompressionBC,
        .multiDrawIndirect = if (comptime switches.world) offered.multiDrawIndirect else 0,
        .drawIndirectFirstInstance = if (comptime switches.world)
            offered.drawIndirectFirstInstance
        else
            0,
    };
    const priority: f32 = 1;
    const queue_info = vk.VkDeviceQueueCreateInfo{
        .sType = vk.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = family,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    var maintained = vk.VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR{
        .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_KHR,
        .swapchainMaintenance1 = 1,
    };
    var modern = vk.VkPhysicalDeviceVulkan13Features{
        .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
        .pNext = if (swapchain_maintained) &maintained else null,
        .dynamicRendering = 1,
    };
    var promoted = vk.VkPhysicalDeviceDynamicRenderingFeaturesKHR{
        .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DYNAMIC_RENDERING_FEATURES_KHR,
        .pNext = modern.pNext,
        .dynamicRendering = 1,
    };
    const device_info = vk.VkDeviceCreateInfo{
        .sType = vk.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = if (rendering.enable.len == 0) &modern else &promoted,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queue_info,
        .enabledExtensionCount = @intCast(extensions.len),
        .ppEnabledExtensionNames = extensions.ptr,
        .pEnabledFeatures = &features,
    };
    var handle: vk.VkDevice = null;
    try check(i.vkCreateDevice(physical, &device_info, host, &handle));
    return handle;
}

fn strongerFirst(i: *const InstanceCalls, a: vk.VkPhysicalDevice, b: vk.VkPhysicalDevice) bool {
    return rankOf(i, a) < rankOf(i, b);
}

fn rankOf(i: *const InstanceCalls, physical: vk.VkPhysicalDevice) u8 {
    var properties: vk.VkPhysicalDeviceProperties = undefined;
    i.vkGetPhysicalDeviceProperties(physical, &properties);
    return switch (properties.deviceType) {
        vk.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => 0,
        vk.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => 1,
        else => 2,
    };
}

const Family = struct { index: u32 = 0, stamp_bits: u32 = 0 };

fn drawFamily(
    i: *const InstanceCalls,
    s: *const system.Calls,
    physical: vk.VkPhysicalDevice,
    display: *system.Connection,
) ?Family {
    var families: [16]vk.VkQueueFamilyProperties = undefined;
    var count: u32 = families.len;
    i.vkGetPhysicalDeviceQueueFamilyProperties(physical, &count, &families);
    for (families[0..count], 0..) |family, index| {
        if (family.queueFlags & vk.VK_QUEUE_GRAPHICS_BIT == 0) continue;
        if (!system.presents(s, physical, @intCast(index), display)) continue;
        return .{ .index = @intCast(index), .stamp_bits = family.timestampValidBits };
    }
    return null;
}

test "a GPU time span stays right when a counter of 36 or 64 bits wraps" {
    var device: Device = undefined;
    device.tick = 52;
    for ([_]u6{ 28, 0 }) |spare_bits| {
        device.spare_bits = spare_bits;
        const last = @as(u64, std.math.maxInt(u64)) >> spare_bits;
        try std.testing.expectEqual(520, device.spanNs(100, 110));
        try std.testing.expectEqual(520, device.spanNs(last - 3, 6));
        try std.testing.expectEqual(-520, device.spanNs(6, last - 3));
    }
    device.zero = .{ 0, 0 };
    device.spare_bits = 0;
    const most = std.math.maxInt(i64);
    try std.testing.expectEqual(most / std.time.ns_per_us, device.sinceUs(most, 0));
}

test "the counted Vulkan host heap keeps alignment and bytes and gives the count back" {
    if (!HostHeap.countable) return error.SkipZigTest;
    const before = HostHeap.vulkan.bytes.load(.monotonic);
    const first: [*]u8 = @ptrCast(hostAlloc(null, 100, 64, 0).?);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(first) % 64);
    first[99] = 7;
    const grown: [*]u8 = @ptrCast(hostRealloc(null, first, 1 << 20, 64, 0).?);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(grown) % 64);
    try std.testing.expectEqual(@as(u8, 7), grown[99]);
    try std.testing.expect(HostHeap.vulkan.bytes.load(.monotonic) >= before + (1 << 20));
    const small = hostRealloc(null, null, 24, 8, 0).?;
    try std.testing.expect(hostRealloc(null, small, 0, 8, 0) == null);
    hostFree(null, grown);
    try std.testing.expectEqual(before, HostHeap.vulkan.bytes.load(.monotonic));
}

fn extensionList(comptime names: []const []const u8) [names.len]vk.VkExtensionProperties {
    var list: [names.len]vk.VkExtensionProperties = undefined;
    for (names, &list) |name, *entry| {
        entry.* = std.mem.zeroes(vk.VkExtensionProperties);
        @memcpy(entry.extensionName[0..name.len], name);
    }
    return list;
}

test "an Android device presents with no present regions and other platforms keep them" {
    const known = extensionList(&.{ "VK_KHR_swapchain", "VK_KHR_incremental_present" });
    try std.testing.expect(!presentRegions(&known, true));
    try std.testing.expect(presentRegions(&known, false));
    try std.testing.expect(!presentRegions(&extensionList(&.{"VK_KHR_swapchain"}), false));
}

test "a Vulkan 1.3 device uses core dynamic rendering and enables no extension for it" {
    const choice = dynamicRendering(vk.VK_API_VERSION_1_3, &.{});
    try std.testing.expect(choice.missing == null);
    try std.testing.expectEqual(@as(usize, 0), choice.enable.len);
}

test "a Vulkan 1.1 device with the dynamic rendering extensions enables them" {
    const known = extensionList(&.{
        "VK_KHR_swapchain",
        "VK_KHR_create_renderpass2",
        "VK_KHR_depth_stencil_resolve",
        "VK_KHR_dynamic_rendering",
    });
    const choice = dynamicRendering(0x40116b, &known);
    try std.testing.expect(choice.missing == null);
    try std.testing.expectEqual(@as(usize, 3), choice.enable.len);
    for (choice.enable) |name| try std.testing.expect(has(&known, name));
}

test "a Vulkan 1.1 device without VK_KHR_dynamic_rendering is skipped with that name" {
    const known = extensionList(&.{ "VK_KHR_create_renderpass2", "VK_KHR_depth_stencil_resolve" });
    const choice = dynamicRendering(vk.VK_API_VERSION_1_1, &known);
    try std.testing.expectEqualStrings("VK_KHR_dynamic_rendering", choice.missing.?);
    try std.testing.expectEqual(@as(usize, 0), choice.enable.len);
}

test "a Vulkan 1.0 device is skipped with Vulkan 1.1 as the missing thing" {
    const known = extensionList(&.{
        "VK_KHR_create_renderpass2",
        "VK_KHR_depth_stencil_resolve",
        "VK_KHR_dynamic_rendering",
    });
    const choice = dynamicRendering(vk.VK_API_VERSION_1_0, &known);
    try std.testing.expectEqualStrings("Vulkan 1.1", choice.missing.?);
    try std.testing.expectEqual(@as(usize, 0), choice.enable.len);
}
