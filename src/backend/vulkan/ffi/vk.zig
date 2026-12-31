//! Typed wrappers over the Vulkan calls the renderer makes. Only this
//! directory names the translated header, casts a pointer, or holds a C
//! pointer. A type that owns device objects takes the device on each call,
//! as an unmanaged container takes its allocator. Every call shares one
//! error set, since Vulkan documents nearly the same failures for each.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const c = @import("vulkan_c");
const zui = @import("zui");
const video = @import("video.zig");

const log = std.log.scoped(.vulkan);

pub const Error = error{
    OutOfMemory,
    OutOfDeviceMemory,
    DeviceLost,
    SurfaceLost,
    /// No installed driver can create a Vulkan 1.3 instance.
    DriverUnavailable,
    /// No device draws with dynamic rendering and, when a surface was given,
    /// presents to it.
    NoSuitableDevice,
    /// The surface offers no 8-bit `UNORM` format in the sRGB color space,
    /// or its images cannot take a copy.
    NoSuitableFormat,
    Unexpected,
};

/// Call this when a Vulkan call returns a result its wrapper does not expect.
fn unexpectedResult(result: c.VkResult) error{Unexpected} {
    if (std.options.unexpected_error_tracing) {
        std.debug.print("unexpected VkResult: {d}\n", .{result});
        std.debug.dumpCurrentStackTrace(.{});
    }
    return error.Unexpected;
}

fn check(result: c.VkResult) Error!void {
    switch (result) {
        c.VK_SUCCESS => {},
        c.VK_ERROR_OUT_OF_HOST_MEMORY => return error.OutOfMemory,
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY => return error.OutOfDeviceMemory,
        c.VK_ERROR_DEVICE_LOST => return error.DeviceLost,
        c.VK_ERROR_SURFACE_LOST_KHR => return error.SurfaceLost,
        c.VK_ERROR_INCOMPATIBLE_DRIVER => return error.DriverUnavailable,
        else => return unexpectedResult(result),
    }
}

/// Takes one from `refusals`, a count of the next objects that a test
/// refuses as a GPU with no room left would, and returns whether it took
/// one. Null counts none. Threadsafe.
pub fn takeRefusal(refusals: ?*std.atomic.Value(u32)) bool {
    const count = refusals orelse return false;
    var left = count.load(.monotonic);
    while (left != 0) left = count.cmpxchgWeak(left, left - 1, .acquire, .monotonic) orelse return true;
    return false;
}

pub const Format = enum(c.VkFormat) {
    r8_unorm = c.VK_FORMAT_R8_UNORM,
    r8_uint = c.VK_FORMAT_R8_UINT,
    r16_uint = c.VK_FORMAT_R16_UINT,
    r8g8b8a8_unorm = c.VK_FORMAT_R8G8B8A8_UNORM,
    b8g8r8a8_unorm = c.VK_FORMAT_B8G8R8A8_UNORM,
    r16g16b16a16_uint = c.VK_FORMAT_R16G16B16A16_UINT,
    r32g32b32a32_sfloat = c.VK_FORMAT_R32G32B32A32_SFLOAT,
    _,
};

/// What an image is laid out for. The renderer names the layout an image has
/// and the one it needs, and `CommandBuffer.transition` derives the rest.
pub const Layout = enum {
    /// The contents do not matter. Only ever the layout to leave.
    undefined,
    color_attachment,
    transfer_source,
    transfer_destination,
    shader_read,
    present,

    fn raw(layout: Layout) c.VkImageLayout {
        return switch (layout) {
            .undefined => c.VK_IMAGE_LAYOUT_UNDEFINED,
            .color_attachment => c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .transfer_source => c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .transfer_destination => c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .shader_read => c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            .present => c.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
        };
    }

    fn access(layout: Layout) c.VkAccessFlags {
        return switch (layout) {
            .undefined, .present => 0,
            .color_attachment => c.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            .transfer_source => c.VK_ACCESS_TRANSFER_READ_BIT,
            .transfer_destination => c.VK_ACCESS_TRANSFER_WRITE_BIT,
            .shader_read => c.VK_ACCESS_SHADER_READ_BIT,
        };
    }

    fn stage(layout: Layout) c.VkPipelineStageFlags {
        return switch (layout) {
            .undefined => c.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
            .present => c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,
            .color_attachment => c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            .transfer_source, .transfer_destination => c.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .shader_read => c.VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | c.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
        };
    }
};

/// What a window shows.
pub const Surface = struct { handle: c.VkSurfaceKHR };

/// Signaled when the GPU has finished what was submitted with it.
pub const Fence = struct { handle: c.VkFence };

/// Orders work on the GPU: one step signals it and another waits for it.
pub const Semaphore = struct { handle: c.VkSemaphore };

pub const Sampler = struct { handle: c.VkSampler };

/// A view of all the layers of an image, together with the image. Whoever
/// made it destroys it: an `Image`, or a `Swapchain`.
pub const ImageView = struct {
    handle: c.VkImageView,
    image: c.VkImage,
};

const validation_layer = "VK_LAYER_KHRONOS_validation";

pub const Instance = struct {
    handle: c.VkInstance,
    messenger: c.VkDebugUtilsMessengerEXT = null,
    destroy_messenger: c.PFN_vkDestroyDebugUtilsMessengerEXT = null,
    /// Whether the instance has `VK_EXT_debug_utils`, which names objects
    /// and passes (`../debug/Names.zig`).
    has_debug_utils: bool = false,

    pub const Options = struct {
        /// Enables the extensions a Wayland surface needs.
        wayland: bool = false,
        /// Loads the Khronos validation layer when it is installed, and sends
        /// what it reports to `std.log` under the scope `vulkan`.
        validate: bool = false,
        /// Enables `VK_EXT_debug_utils` when the loader offers it, so that
        /// objects and passes carry names. Validation enables it too.
        names: bool = false,
    };

    pub fn init(options: Options) Error!Instance {
        var extensions: [3][*c]const u8 = undefined;
        var extension_count: u32 = 0;
        if (options.wayland) {
            extensions[0] = c.VK_KHR_SURFACE_EXTENSION_NAME;
            extensions[1] = c.VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME;
            extension_count = 2;
        }
        const validate = options.validate and hasValidationLayer();
        const has_debug_utils = validate or (options.names and hasInstanceExtension(c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME));
        if (has_debug_utils) {
            extensions[extension_count] = c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME;
            extension_count += 1;
        }
        const layers = [_][*c]const u8{validation_layer};
        const application: c.VkApplicationInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .apiVersion = c.VK_API_VERSION_1_3,
        };
        // Chained here as well, the messenger also hears what the layer says
        // about creating and destroying the instance itself.
        const messenger_info: c.VkDebugUtilsMessengerCreateInfoEXT = .{
            .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
            .messageSeverity = c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
            .messageType = c.VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT | c.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT,
            .pfnUserCallback = &onMessage,
        };
        const info: c.VkInstanceCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .pNext = if (validate) &messenger_info else null,
            .pApplicationInfo = &application,
            .enabledLayerCount = if (validate) layers.len else 0,
            .ppEnabledLayerNames = &layers,
            .enabledExtensionCount = extension_count,
            .ppEnabledExtensionNames = &extensions,
        };
        var instance: Instance = .{ .handle = null, .has_debug_utils = has_debug_utils };
        try check(c.vkCreateInstance(&info, null, &instance.handle));
        errdefer instance.deinit();
        if (validate) {
            // The loader exports no extension entry points, so these two come
            // from the instance by name.
            const create: c.PFN_vkCreateDebugUtilsMessengerEXT = @ptrCast(c.vkGetInstanceProcAddr(instance.handle, "vkCreateDebugUtilsMessengerEXT"));
            instance.destroy_messenger = @ptrCast(c.vkGetInstanceProcAddr(instance.handle, "vkDestroyDebugUtilsMessengerEXT"));
            if (create) |createMessenger| try check(createMessenger(instance.handle, &messenger_info, null, &instance.messenger));
        }
        return instance;
    }

    pub fn deinit(instance: *Instance) void {
        if (instance.destroy_messenger) |destroyMessenger| destroyMessenger(instance.handle, instance.messenger, null);
        c.vkDestroyInstance(instance.handle, null);
        instance.* = undefined;
    }

    pub fn createWaylandSurface(instance: Instance, display: *zui.backend.WaylandDisplay, surface: *zui.backend.WaylandSurface) Error!Surface {
        // The core's two opaque types stand for libwayland's `wl_display`
        // and `wl_surface`, which the translated header declares on its own.
        const info: c.VkWaylandSurfaceCreateInfoKHR = .{
            .sType = c.VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR,
            .display = @ptrCast(display),
            .surface = @ptrCast(surface),
        };
        var created: Surface = .{ .handle = null };
        try check(c.vkCreateWaylandSurfaceKHR(instance.handle, &info, null, &created.handle));
        return created;
    }

    pub fn destroySurface(instance: Instance, surface: Surface) void {
        c.vkDestroySurfaceKHR(instance.handle, surface.handle, null);
    }

    /// Picks the device to draw with: one that has Vulkan 1.3 with dynamic
    /// rendering and a graphics queue that can present to `surface`, when
    /// one is given. A discrete GPU wins over an integrated one, and that
    /// over anything else.
    pub fn selectDevice(instance: Instance, surface: ?Surface) Error!PhysicalDevice {
        var handles: [16]c.VkPhysicalDevice = undefined;
        var count: u32 = handles.len;
        switch (c.vkEnumeratePhysicalDevices(instance.handle, &count, &handles)) {
            c.VK_SUCCESS, c.VK_INCOMPLETE => {},
            else => |result| try check(result),
        }
        var best: ?PhysicalDevice = null;
        var best_rank: u8 = 0;
        for (handles[0..count]) |handle| {
            var properties: c.VkPhysicalDeviceProperties = undefined;
            c.vkGetPhysicalDeviceProperties(handle, &properties);
            if (properties.apiVersion < c.VK_API_VERSION_1_3) continue;

            var features13: c.VkPhysicalDeviceVulkan13Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
            var features: c.VkPhysicalDeviceFeatures2 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &features13 };
            c.vkGetPhysicalDeviceFeatures2(handle, &features);
            if (features13.dynamicRendering == c.VK_FALSE) continue;
            if (features13.shaderTerminateInvocation == c.VK_FALSE) continue;

            const queue_family = try findQueueFamily(handle, surface) orelse continue;
            const rank: u8 = switch (properties.deviceType) {
                c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => 3,
                c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => 2,
                else => 1,
            };
            if (rank > best_rank) {
                best_rank = rank;
                best = .{
                    .handle = handle,
                    .queue_family = queue_family,
                    .has_swapchain = hasDeviceExtension(handle, c.VK_KHR_SWAPCHAIN_EXTENSION_NAME),
                    .has_incremental_present = hasDeviceExtension(handle, c.VK_KHR_INCREMENTAL_PRESENT_EXTENSION_NAME),
                    .vendor_id = properties.vendorID,
                    .device_id = properties.deviceID,
                    .driver_version = properties.driverVersion,
                    .pipeline_cache_uuid = properties.pipelineCacheUUID,
                };
            }
        }
        return best orelse error.NoSuitableDevice;
    }
};

/// Whether the loader offers the two instance extensions that a Wayland
/// surface needs.
pub fn hasWaylandExtensions() bool {
    var extensions: [64]c.VkExtensionProperties = undefined;
    var count: u32 = extensions.len;
    switch (c.vkEnumerateInstanceExtensionProperties(null, &count, &extensions)) {
        c.VK_SUCCESS, c.VK_INCOMPLETE => {},
        else => return false,
    }
    return hasExtension(extensions[0..count], c.VK_KHR_SURFACE_EXTENSION_NAME) and
        hasExtension(extensions[0..count], c.VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME);
}

fn hasInstanceExtension(name: [*:0]const u8) bool {
    var extensions: [64]c.VkExtensionProperties = undefined;
    var count: u32 = extensions.len;
    switch (c.vkEnumerateInstanceExtensionProperties(null, &count, &extensions)) {
        c.VK_SUCCESS, c.VK_INCOMPLETE => {},
        else => return false,
    }
    return hasExtension(extensions[0..count], name);
}

fn hasDeviceExtension(handle: c.VkPhysicalDevice, name: [*:0]const u8) bool {
    var extensions: [512]c.VkExtensionProperties = undefined;
    var count: u32 = extensions.len;
    switch (c.vkEnumerateDeviceExtensionProperties(handle, null, &count, &extensions)) {
        c.VK_SUCCESS, c.VK_INCOMPLETE => {},
        else => return false,
    }
    return hasExtension(extensions[0..count], name);
}

fn hasExtension(extensions: []const c.VkExtensionProperties, name: [*:0]const u8) bool {
    for (extensions) |*extension| {
        if (std.mem.eql(u8, std.mem.sliceTo(&extension.extensionName, 0), std.mem.span(name))) return true;
    }
    return false;
}

fn hasValidationLayer() bool {
    var layers: [64]c.VkLayerProperties = undefined;
    var count: u32 = layers.len;
    switch (c.vkEnumerateInstanceLayerProperties(&count, &layers)) {
        c.VK_SUCCESS, c.VK_INCOMPLETE => {},
        else => return false,
    }
    for (layers[0..count]) |*layer| {
        if (std.mem.eql(u8, std.mem.sliceTo(&layer.layerName, 0), validation_layer)) return true;
    }
    return false;
}

fn onMessage(
    severity: c.VkDebugUtilsMessageSeverityFlagBitsEXT,
    kinds: c.VkDebugUtilsMessageTypeFlagsEXT,
    data: [*c]const c.VkDebugUtilsMessengerCallbackDataEXT,
    user_data: ?*anyopaque,
) callconv(.c) c.VkBool32 {
    _ = kinds;
    _ = user_data;
    if (video.isDecoderMessage(data.*.pMessageIdName)) return c.VK_FALSE;
    const message = std.mem.span(data.*.pMessage);
    if ((severity & c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT) != 0) {
        log.err("{s}", .{message});
    } else {
        log.warn("{s}", .{message});
    }
    return c.VK_FALSE;
}

fn findQueueFamily(handle: c.VkPhysicalDevice, surface: ?Surface) Error!?u32 {
    var families: [32]c.VkQueueFamilyProperties = undefined;
    var count: u32 = families.len;
    c.vkGetPhysicalDeviceQueueFamilyProperties(handle, &count, &families);
    for (families[0..count], 0..) |family, index| {
        if ((family.queueFlags & c.VK_QUEUE_GRAPHICS_BIT) == 0) continue;
        if (surface) |present_to| {
            var supported: c.VkBool32 = c.VK_FALSE;
            try check(c.vkGetPhysicalDeviceSurfaceSupportKHR(handle, @intCast(index), present_to.handle, &supported));
            if (supported == c.VK_FALSE) continue;
        }
        return @intCast(index);
    }
    return null;
}

pub const PhysicalDevice = struct {
    handle: c.VkPhysicalDevice,
    /// A queue family that draws, and that presents when a surface was given.
    queue_family: u32,
    /// Whether the device offers the swapchain extension.
    has_swapchain: bool,
    /// Whether the device offers `VK_KHR_incremental_present`, which tells
    /// the surface what part of an image changed.
    has_incremental_present: bool,
    /// What a pipeline cache's data is valid for: the PCI vendor and device,
    /// the driver's version, and the UUID that the driver changes whenever
    /// its data would no longer fit.
    vendor_id: u32,
    device_id: u32,
    driver_version: u32,
    pipeline_cache_uuid: [c.VK_UUID_SIZE]u8,
};

/// The nanoseconds of one tick of a timestamp on the queue family of
/// `physical`, or null when that family writes none.
fn timestampPeriod(physical: PhysicalDevice) ?f32 {
    var properties: c.VkPhysicalDeviceProperties = undefined;
    c.vkGetPhysicalDeviceProperties(physical.handle, &properties);
    var families: [16]c.VkQueueFamilyProperties = undefined;
    var count: u32 = families.len;
    c.vkGetPhysicalDeviceQueueFamilyProperties(physical.handle, &count, &families);
    if (physical.queue_family >= count or families[physical.queue_family].timestampValidBits == 0) return null;
    return properties.limits.timestampPeriod;
}

/// The most pixels along a side of an image that `device` makes.
pub fn largestSide(device: Device) u32 {
    var properties: c.VkPhysicalDeviceProperties = undefined;
    c.vkGetPhysicalDeviceProperties(device.physical, &properties);
    return properties.limits.maxImageDimension2D;
}

pub const Device = struct {
    handle: c.VkDevice,
    physical: c.VkPhysicalDevice,
    queue: c.VkQueue,
    queue_family: u32,
    memory: c.VkPhysicalDeviceMemoryProperties,
    /// Whether a present can say which parts of the image changed.
    has_incremental_present: bool,
    /// The nanoseconds of one tick of a timestamp, or null when the queue
    /// writes none.
    timestamp_period: ?f32,
    /// What the device was made with for FFmpeg to decode videos on it,
    /// in a build that plays video files, when the device can.
    decoding: ?video.Decoding = null,

    pub const Options = struct {
        /// Enables the swapchain extension, and `VK_KHR_incremental_present`
        /// with it when the device offers that.
        swapchain: bool = false,
    };

    pub fn init(physical: PhysicalDevice, options: Options) Error!Device {
        // The record shader ends the invocation of a pixel that a half-plane
        // of a 3D context cuts away.
        var features13: c.VkPhysicalDeviceVulkan13Features = .{
            .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            .dynamicRendering = c.VK_TRUE,
            .shaderTerminateInvocation = c.VK_TRUE,
        };
        const priority: f32 = 1;
        const queue_info: c.VkDeviceQueueCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
            .queueFamilyIndex = physical.queue_family,
            .queueCount = 1,
            .pQueuePriorities = &priority,
        };
        const has_incremental_present = options.swapchain and physical.has_incremental_present;
        var extensions: [2 + video.Decoding.max_extensions][*c]const u8 = undefined;
        extensions[0] = c.VK_KHR_SWAPCHAIN_EXTENSION_NAME;
        extensions[1] = c.VK_KHR_INCREMENTAL_PRESENT_EXTENSION_NAME;
        var extension_count: u32 = if (has_incremental_present) 2 else if (options.swapchain) 1 else 0;
        var queues: [1 + video.Decoding.max_families]c.VkDeviceQueueCreateInfo = undefined;
        queues[0] = queue_info;
        var queue_count: u32 = 1;
        var decoding_features: video.Decoding.Features = .{};
        const decoding = video.Decoding.find(physical.handle, physical.queue_family);
        if (decoding) |*found| found.addTo(&extensions, &extension_count, &queues, &queue_count, &priority, &decoding_features, &features13);
        const info: c.VkDeviceCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
            .pNext = &features13,
            .queueCreateInfoCount = queue_count,
            .pQueueCreateInfos = &queues,
            .enabledExtensionCount = extension_count,
            .ppEnabledExtensionNames = &extensions,
        };
        var device: Device = .{
            .handle = null,
            .physical = physical.handle,
            .queue = null,
            .queue_family = physical.queue_family,
            .memory = undefined,
            .has_incremental_present = has_incremental_present,
            .timestamp_period = timestampPeriod(physical),
            .decoding = decoding,
        };
        try check(c.vkCreateDevice(physical.handle, &info, null, &device.handle));
        c.vkGetDeviceQueue(device.handle, physical.queue_family, 0, &device.queue);
        c.vkGetPhysicalDeviceMemoryProperties(physical.handle, &device.memory);
        return device;
    }

    pub fn deinit(device: *Device) void {
        c.vkDestroyDevice(device.handle, null);
        device.* = undefined;
    }

    /// Whether the device's queue can present to `surface`.
    pub fn canPresent(device: Device, surface: Surface) Error!bool {
        var supported: c.VkBool32 = c.VK_FALSE;
        try check(c.vkGetPhysicalDeviceSurfaceSupportKHR(device.physical, device.queue_family, surface.handle, &supported));
        return supported != c.VK_FALSE;
    }

    /// Blocks until the GPU has finished everything submitted so far.
    pub fn waitIdle(device: Device) void {
        // The only failures are a lost device and exhausted memory, and
        // every caller is about to destroy what it waited for either way.
        _ = c.vkDeviceWaitIdle(device.handle);
    }

    fn findMemoryType(device: Device, type_bits: u32, flags: c.VkMemoryPropertyFlags) ?u32 {
        for (device.memory.memoryTypes[0..device.memory.memoryTypeCount], 0..) |memory_type, index| {
            const bit = @as(u32, 1) << @intCast(index);
            if ((type_bits & bit) != 0 and (memory_type.propertyFlags & flags) == flags) return @intCast(index);
        }
        return null;
    }

    /// Allocates memory of the first type that has all of `flags` and
    /// `preferred`, or of the first that has all of `flags` when none has
    /// both.
    fn allocate(device: Device, requirements: c.VkMemoryRequirements, flags: c.VkMemoryPropertyFlags, preferred: c.VkMemoryPropertyFlags) Error!c.VkDeviceMemory {
        const bits = requirements.memoryTypeBits;
        const info: c.VkMemoryAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .allocationSize = requirements.size,
            .memoryTypeIndex = device.findMemoryType(bits, flags | preferred) orelse
                device.findMemoryType(bits, flags) orelse return error.Unexpected,
        };
        var memory: c.VkDeviceMemory = null;
        try check(c.vkAllocateMemory(device.handle, &info, null, &memory));
        return memory;
    }

    /// A fence that starts signaled, so the first wait on it returns at once.
    pub fn createFence(device: Device) Error!Fence {
        const info: c.VkFenceCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            .flags = c.VK_FENCE_CREATE_SIGNALED_BIT,
        };
        var fence: Fence = .{ .handle = null };
        try check(c.vkCreateFence(device.handle, &info, null, &fence.handle));
        return fence;
    }

    pub fn destroyFence(device: Device, fence: Fence) void {
        c.vkDestroyFence(device.handle, fence.handle, null);
    }

    pub fn waitForFence(device: Device, fence: Fence) Error!void {
        try check(c.vkWaitForFences(device.handle, 1, &fence.handle, c.VK_TRUE, std.math.maxInt(u64)));
    }

    /// Whether the GPU has signaled `fence`. It does not wait.
    pub fn isFenceSignaled(device: Device, fence: Fence) bool {
        return c.vkGetFenceStatus(device.handle, fence.handle) == c.VK_SUCCESS;
    }

    pub fn resetFence(device: Device, fence: Fence) Error!void {
        try check(c.vkResetFences(device.handle, 1, &fence.handle));
    }

    pub fn createSemaphore(device: Device) Error!Semaphore {
        const info: c.VkSemaphoreCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
        var semaphore: Semaphore = .{ .handle = null };
        try check(c.vkCreateSemaphore(device.handle, &info, null, &semaphore.handle));
        return semaphore;
    }

    pub fn destroySemaphore(device: Device, semaphore: Semaphore) void {
        c.vkDestroySemaphore(device.handle, semaphore.handle, null);
    }

    /// A sampler that filters linearly and clamps at the edge.
    pub fn createSampler(device: Device) Error!Sampler {
        const info: c.VkSamplerCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            .magFilter = c.VK_FILTER_LINEAR,
            .minFilter = c.VK_FILTER_LINEAR,
            .mipmapMode = c.VK_SAMPLER_MIPMAP_MODE_NEAREST,
            .addressModeU = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .addressModeV = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .addressModeW = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        };
        var sampler: Sampler = .{ .handle = null };
        try check(c.vkCreateSampler(device.handle, &info, null, &sampler.handle));
        return sampler;
    }

    pub fn destroySampler(device: Device, sampler: Sampler) void {
        c.vkDestroySampler(device.handle, sampler.handle, null);
    }

    pub const Submit = struct {
        /// The commands wait for this before they write a color attachment
        /// or copy.
        wait: ?Semaphore = null,
        /// Signaled when the commands have finished.
        signal: ?Semaphore = null,
        /// Signaled when the commands have finished.
        fence: Fence,
        /// The semaphores of the images of a video decoder that the
        /// commands read.
        timelines: []const video.Timeline = &.{},
        /// Other commands that run before them, where `timelines` has any.
        first: ?CommandBuffer = null,
    };

    pub fn submit(device: Device, commands: CommandBuffer, options: Submit) Error!void {
        if (options.timelines.len != 0) return video.submit(device, commands, options, options.timelines);
        const wait_stage: c.VkPipelineStageFlags = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | c.VK_PIPELINE_STAGE_TRANSFER_BIT;
        const info: c.VkSubmitInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .waitSemaphoreCount = if (options.wait != null) 1 else 0,
            .pWaitSemaphores = if (options.wait) |*semaphore| &semaphore.handle else null,
            .pWaitDstStageMask = &wait_stage,
            .commandBufferCount = 1,
            .pCommandBuffers = &commands.handle,
            .signalSemaphoreCount = if (options.signal != null) 1 else 0,
            .pSignalSemaphores = if (options.signal) |*semaphore| &semaphore.handle else null,
        };
        try check(c.vkQueueSubmit(device.queue, 1, &info, options.fence.handle));
    }
};

/// Host memory the GPU reads or writes, mapped for as long as it lives.
pub const Buffer = struct {
    handle: c.VkBuffer,
    memory: c.VkDeviceMemory,
    bytes: []u8,
    /// One more than that of the buffer whose place it took. A driver may
    /// give a new buffer the handle of one that is gone.
    generation: u32 = 0,

    pub const Usage = enum {
        /// Vertex input.
        vertex,
        /// The source of a copy into an image.
        transfer_source,
        /// The destination of a copy from an image.
        transfer_destination,
        /// A storage buffer that shaders read.
        storage,
    };

    pub fn init(device: Device, size: usize, usage: Usage) Error!Buffer {
        assert(size != 0);
        const info: c.VkBufferCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .size = size,
            .usage = switch (usage) {
                .vertex => c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
                .transfer_source => c.VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
                .transfer_destination => c.VK_BUFFER_USAGE_TRANSFER_DST_BIT,
                .storage => c.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
            },
        };
        var handle: c.VkBuffer = null;
        try check(c.vkCreateBuffer(device.handle, &info, null, &handle));
        errdefer c.vkDestroyBuffer(device.handle, handle, null);

        var requirements: c.VkMemoryRequirements = undefined;
        c.vkGetBufferMemoryRequirements(device.handle, handle, &requirements);
        // On NVIDIA the GPU may read zeros where the host wrote into a new
        // allocation of memory that the host does not cache.
        const memory = try device.allocate(requirements, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, c.VK_MEMORY_PROPERTY_HOST_CACHED_BIT);
        errdefer c.vkFreeMemory(device.handle, memory, null);
        try check(c.vkBindBufferMemory(device.handle, handle, memory, 0));

        var mapped: ?*anyopaque = null;
        try check(c.vkMapMemory(device.handle, memory, 0, size, 0, &mapped));
        const bytes: [*]u8 = @ptrCast(mapped.?);
        return .{ .handle = handle, .memory = memory, .bytes = bytes[0..size] };
    }

    pub fn deinit(buffer: *Buffer, device: Device) void {
        c.vkDestroyBuffer(device.handle, buffer.handle, null);
        // Freeing the memory unmaps it.
        c.vkFreeMemory(device.handle, buffer.memory, null);
        buffer.* = undefined;
    }
};

/// An image with memory of its own and one view of all its layers.
pub const Image = struct {
    view: ImageView,
    memory: c.VkDeviceMemory,

    pub const Usage = struct {
        color_attachment: bool = false,
        sampled: bool = false,
        transfer_source: bool = false,
        transfer_destination: bool = false,
    };

    pub const Options = struct {
        format: Format,
        size: [2]u32,
        /// With null, the image has one layer and a shader sees a plain 2D
        /// texture. Otherwise a shader sees an array texture, even of one
        /// layer.
        layers: ?u32 = null,
        usage: Usage,
    };

    pub fn init(device: Device, options: Options) Error!Image {
        var usage: c.VkImageUsageFlags = 0;
        if (options.usage.color_attachment) usage |= c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
        if (options.usage.sampled) usage |= c.VK_IMAGE_USAGE_SAMPLED_BIT;
        if (options.usage.transfer_source) usage |= c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        if (options.usage.transfer_destination) usage |= c.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
        const info: c.VkImageCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = @backingInt(options.format),
            .extent = .{ .width = options.size[0], .height = options.size[1], .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = options.layers orelse 1,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = usage,
        };
        var handle: c.VkImage = null;
        try check(c.vkCreateImage(device.handle, &info, null, &handle));
        errdefer c.vkDestroyImage(device.handle, handle, null);

        var requirements: c.VkMemoryRequirements = undefined;
        c.vkGetImageMemoryRequirements(device.handle, handle, &requirements);
        const memory = try device.allocate(requirements, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, 0);
        errdefer c.vkFreeMemory(device.handle, memory, null);
        try check(c.vkBindImageMemory(device.handle, handle, memory, 0));

        return .{ .view = try createView(device, handle, options.format, options.layers), .memory = memory };
    }

    pub fn deinit(image: *Image, device: Device) void {
        c.vkDestroyImageView(device.handle, image.view.handle, null);
        c.vkDestroyImage(device.handle, image.view.image, null);
        c.vkFreeMemory(device.handle, image.memory, null);
        image.* = undefined;
    }
};

fn createView(device: Device, image: c.VkImage, format: Format, layers: ?u32) Error!ImageView {
    const info: c.VkImageViewCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image,
        .viewType = if (layers == null) c.VK_IMAGE_VIEW_TYPE_2D else c.VK_IMAGE_VIEW_TYPE_2D_ARRAY,
        .format = @backingInt(format),
        .subresourceRange = .{
            .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
            .levelCount = 1,
            .layerCount = layers orelse 1,
        },
    };
    var view: ImageView = .{ .handle = null, .image = image };
    try check(c.vkCreateImageView(device.handle, &info, null, &view.handle));
    return view;
}

/// Two graphics pipelines from one pair of shaders that draw instanced
/// triangle strips with premultiplied blending: `handle` with specialization
/// constant 0 false and `projective` with it true. They share a layout, so
/// `CommandBuffer.bindVariant` keeps the descriptor set and push constants.
pub const Pipeline = struct {
    handle: c.VkPipeline,
    /// Null in a pipeline that `Options.draws_passes`.
    projective: c.VkPipeline,
    layout: c.VkPipelineLayout,
    set_layout: c.VkDescriptorSetLayout,
    pool: c.VkDescriptorPool,
    /// The descriptor sets, which differ only in their storage buffer.
    sets: [max_sets]c.VkDescriptorSet,
    /// The generation of the storage buffer each set holds, or null for a set
    /// that holds none yet.
    set_generations: [max_sets]?u32,
    set_count: u32,
    /// The binding of the storage buffer, the one after the textures.
    buffer_binding: u32,
    push_constant_size: u32,
    /// Whether the driver took what it made from the cache in
    /// `Options.cache` and compiled nothing, as it reports through
    /// pipeline creation feedback.
    is_cached: bool,

    /// Which of the two pipelines a draw uses.
    pub const Variant = enum { flat, projective };

    pub const Attribute = struct {
        location: u32,
        format: Format,
        /// Where the attribute starts in one instance, in bytes.
        offset: u32,
    };

    pub const Texture = struct {
        view: ImageView,
        sampler: Sampler,
    };

    pub const max_attributes = 16;
    pub const max_textures = 4;
    pub const max_sets = 4;

    pub const Options = struct {
        /// SPIR-V. Both entry points are named `main`.
        vertex: []align(4) const u8,
        fragment: []align(4) const u8,
        /// The size of one instance in the one vertex buffer, in bytes.
        stride: u32,
        attributes: []const Attribute,
        /// The size of the push constant block, which the vertex stage reads.
        push_constant_size: u32,
        /// Bound in set 0 as combined image samplers for both stages,
        /// at bindings 0, 1 and so on, and expected in the layout
        /// `shader_read` when a draw runs.
        textures: []const Texture,
        /// How many descriptor sets to make. Each holds the textures, and at
        /// the binding after them a storage buffer for both stages, which
        /// `useBuffer` sets.
        sets: u32,
        /// The format of the one color attachment.
        target_format: Format,
        /// Specialization constant 1: whether the shaders draw the passes of
        /// effect groups and not the records of a scene. No pass is drawn
        /// projective, so that variant is not made.
        draws_passes: bool = false,
        /// Where the driver looks for the compiled pipelines first, and puts
        /// what it compiles. Null compiles them with no cache of the
        /// program's own, though the driver may keep one of its own.
        cache: ?PipelineCache = null,
    };

    pub fn init(device: Device, options: Options) Error!Pipeline {
        assert(options.attributes.len <= max_attributes);
        assert(options.textures.len <= max_textures);
        assert(options.sets >= 1);
        assert(options.sets <= max_sets);
        const texture_count: u32 = @intCast(options.textures.len);
        const layouts: Layouts = try .init(device, texture_count, options.push_constant_size);
        errdefer layouts.deinit(device);

        const pool_sizes = [_]c.VkDescriptorPoolSize{
            .{ .type = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .descriptorCount = texture_count * options.sets },
            .{ .type = c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = options.sets },
        };
        const pool_info: c.VkDescriptorPoolCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
            .maxSets = options.sets,
            .poolSizeCount = pool_sizes.len,
            .pPoolSizes = &pool_sizes,
        };
        var pool: c.VkDescriptorPool = null;
        try check(c.vkCreateDescriptorPool(device.handle, &pool_info, null, &pool));
        // Destroying the pool frees the sets.
        errdefer c.vkDestroyDescriptorPool(device.handle, pool, null);

        var set_layouts: [max_sets]c.VkDescriptorSetLayout = undefined;
        @memset(&set_layouts, layouts.set);
        const set_info: c.VkDescriptorSetAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = pool,
            .descriptorSetCount = options.sets,
            .pSetLayouts = &set_layouts,
        };
        var sets: [max_sets]c.VkDescriptorSet = @splat(null);
        try check(c.vkAllocateDescriptorSets(device.handle, &set_info, &sets));

        for (sets[0..options.sets]) |set| {
            var image_infos: [max_textures]c.VkDescriptorImageInfo = undefined;
            var writes: [max_textures]c.VkWriteDescriptorSet = undefined;
            for (options.textures, image_infos[0..texture_count], writes[0..texture_count], 0..) |texture, *image_info, *write, index| {
                image_info.* = .{
                    .sampler = texture.sampler.handle,
                    .imageView = texture.view.handle,
                    .imageLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                };
                write.* = .{
                    .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                    .dstSet = set,
                    .dstBinding = @intCast(index),
                    .descriptorCount = 1,
                    .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                    .pImageInfo = image_info,
                };
            }
            c.vkUpdateDescriptorSets(device.handle, texture_count, &writes, 0, null);
        }

        // Both in one call, but for passes, which are never projective.
        const variants: []const Variant = if (options.draws_passes) &.{.flat} else &.{ .flat, .projective };
        var handles: [variant_count]c.VkPipeline = @splat(null);
        const is_cached = try create(device, options, layouts.pipeline, variants, &handles);
        return .{
            .handle = handles[0],
            .projective = handles[1],
            .layout = layouts.pipeline,
            .set_layout = layouts.set,
            .pool = pool,
            .sets = sets,
            .set_generations = @splat(null),
            .set_count = options.sets,
            .buffer_binding = texture_count,
            .push_constant_size = options.push_constant_size,
            .is_cached = is_cached,
        };
    }

    /// Compiles one variant into `options.cache`, where `init` with the same
    /// options finds it, and keeps nothing else. `init` meets what fails here
    /// and returns the error. Several threads may compile into one cache.
    pub fn warm(device: Device, options: Options, variant: Variant) void {
        const layouts = Layouts.init(device, @intCast(options.textures.len), options.push_constant_size) catch return;
        defer layouts.deinit(device);
        var handles: [variant_count]c.VkPipeline = @splat(null);
        _ = create(device, options, layouts.pipeline, &.{variant}, &handles) catch return;
        c.vkDestroyPipeline(device.handle, handles[0], null);
    }

    const variant_count = std.enums.values(Variant).len;

    /// What a pipeline's shaders read, as the driver compiles them for it.
    const Layouts = struct {
        set: c.VkDescriptorSetLayout,
        pipeline: c.VkPipelineLayout,

        fn init(device: Device, texture_count: u32, push_constant_size: u32) Error!Layouts {
            var bindings: [max_textures + 1]c.VkDescriptorSetLayoutBinding = undefined;
            for (bindings[0..texture_count], 0..) |*binding, index| binding.* = .{
                .binding = @intCast(index),
                .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                .descriptorCount = 1,
                .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT,
            };
            bindings[texture_count] = .{
                .binding = texture_count,
                .descriptorType = c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                .descriptorCount = 1,
                .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT,
            };
            const set_info: c.VkDescriptorSetLayoutCreateInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
                .bindingCount = texture_count + 1,
                .pBindings = &bindings,
            };
            var layouts: Layouts = .{ .set = null, .pipeline = null };
            try check(c.vkCreateDescriptorSetLayout(device.handle, &set_info, null, &layouts.set));
            errdefer c.vkDestroyDescriptorSetLayout(device.handle, layouts.set, null);

            const push_range: c.VkPushConstantRange = .{ .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT, .size = push_constant_size };
            const pipeline_info: c.VkPipelineLayoutCreateInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
                .setLayoutCount = 1,
                .pSetLayouts = &layouts.set,
                .pushConstantRangeCount = 1,
                .pPushConstantRanges = &push_range,
            };
            try check(c.vkCreatePipelineLayout(device.handle, &pipeline_info, null, &layouts.pipeline));
            return layouts;
        }

        fn deinit(layouts: Layouts, device: Device) void {
            c.vkDestroyPipelineLayout(device.handle, layouts.pipeline, null);
            c.vkDestroyDescriptorSetLayout(device.handle, layouts.set, null);
        }
    };

    /// Makes `variants` in one call of the driver, and returns whether it
    /// took all of them from the cache.
    fn create(device: Device, options: Options, layout: c.VkPipelineLayout, variants: []const Variant, handles: *[variant_count]c.VkPipeline) Error!bool {
        const vertex = try createShaderModule(device, options.vertex);
        defer c.vkDestroyShaderModule(device.handle, vertex, null);
        const fragment = try createShaderModule(device, options.fragment);
        defer c.vkDestroyShaderModule(device.handle, fragment, null);

        // A boolean specialization constant takes four bytes.
        const draws_passes: c.VkBool32 = if (options.draws_passes) c.VK_TRUE else c.VK_FALSE;
        var constants: [variant_count][2]c.VkBool32 = undefined;
        for (constants[0..variants.len], variants) |*constant, variant| constant.* = .{ if (variant == .projective) c.VK_TRUE else c.VK_FALSE, draws_passes };
        const entries = [_]c.VkSpecializationMapEntry{
            .{ .constantID = 0, .offset = 0, .size = @sizeOf(c.VkBool32) },
            .{ .constantID = 1, .offset = @sizeOf(c.VkBool32), .size = @sizeOf(c.VkBool32) },
        };
        var specializations: [variant_count]c.VkSpecializationInfo = undefined;
        var stages: [variant_count][2]c.VkPipelineShaderStageCreateInfo = undefined;
        for (&specializations, &stages, &constants) |*specialization, *pair, *constant| {
            specialization.* = .{ .mapEntryCount = entries.len, .pMapEntries = &entries, .dataSize = @sizeOf([2]c.VkBool32), .pData = constant };
            pair.* = .{
                .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_VERTEX_BIT, .module = vertex, .pName = "main", .pSpecializationInfo = specialization },
                .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT, .module = fragment, .pName = "main", .pSpecializationInfo = specialization },
            };
        }
        const vertex_binding: c.VkVertexInputBindingDescription = .{
            .binding = 0,
            .stride = options.stride,
            .inputRate = c.VK_VERTEX_INPUT_RATE_INSTANCE,
        };
        var attributes: [max_attributes]c.VkVertexInputAttributeDescription = undefined;
        for (options.attributes, attributes[0..options.attributes.len]) |attribute, *raw| raw.* = .{
            .location = attribute.location,
            .binding = 0,
            .format = @backingInt(attribute.format),
            .offset = attribute.offset,
        };
        const vertex_input: c.VkPipelineVertexInputStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
            .vertexBindingDescriptionCount = 1,
            .pVertexBindingDescriptions = &vertex_binding,
            .vertexAttributeDescriptionCount = @intCast(options.attributes.len),
            .pVertexAttributeDescriptions = &attributes,
        };
        const assembly: c.VkPipelineInputAssemblyStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
            .topology = c.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP,
        };
        // The viewport and the scissor are set while recording.
        const viewport: c.VkPipelineViewportStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
            .viewportCount = 1,
            .scissorCount = 1,
        };
        const raster: c.VkPipelineRasterizationStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
            .polygonMode = c.VK_POLYGON_MODE_FILL,
            .cullMode = c.VK_CULL_MODE_NONE,
            .lineWidth = 1,
        };
        const multisample: c.VkPipelineMultisampleStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
            .rasterizationSamples = c.VK_SAMPLE_COUNT_1_BIT,
        };
        // Premultiplied alpha: the source color already carries its alpha.
        const attachment: c.VkPipelineColorBlendAttachmentState = .{
            .blendEnable = c.VK_TRUE,
            .srcColorBlendFactor = c.VK_BLEND_FACTOR_ONE,
            .dstColorBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
            .colorBlendOp = c.VK_BLEND_OP_ADD,
            .srcAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE,
            .dstAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
            .alphaBlendOp = c.VK_BLEND_OP_ADD,
            .colorWriteMask = c.VK_COLOR_COMPONENT_R_BIT | c.VK_COLOR_COMPONENT_G_BIT | c.VK_COLOR_COMPONENT_B_BIT | c.VK_COLOR_COMPONENT_A_BIT,
        };
        const blend: c.VkPipelineColorBlendStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
            .attachmentCount = 1,
            .pAttachments = &attachment,
        };
        const dynamic_states = [_]c.VkDynamicState{ c.VK_DYNAMIC_STATE_VIEWPORT, c.VK_DYNAMIC_STATE_SCISSOR };
        const dynamic: c.VkPipelineDynamicStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
            .dynamicStateCount = dynamic_states.len,
            .pDynamicStates = &dynamic_states,
        };
        const target_format: c.VkFormat = @backingInt(options.target_format);
        const rendering: c.VkPipelineRenderingCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
            .colorAttachmentCount = 1,
            .pColorAttachmentFormats = &target_format,
        };
        var feedbacks: [variant_count]c.VkPipelineCreationFeedback = @splat(.{});
        var feedback_infos: [variant_count]c.VkPipelineCreationFeedbackCreateInfo = undefined;
        for (&feedback_infos, &feedbacks) |*feedback_info, *feedback| feedback_info.* = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_CREATION_FEEDBACK_CREATE_INFO,
            .pNext = &rendering,
            .pPipelineCreationFeedback = feedback,
        };
        var infos: [variant_count]c.VkGraphicsPipelineCreateInfo = undefined;
        for (&infos, &stages, &feedback_infos) |*info, *pair, *feedback_info| info.* = .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = feedback_info,
            .stageCount = pair.len,
            .pStages = pair,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &assembly,
            .pViewportState = &viewport,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pColorBlendState = &blend,
            .pDynamicState = &dynamic,
            .layout = layout,
        };
        const cache: c.VkPipelineCache = if (options.cache) |given| given.handle else null;
        // A call that fails still gives the pipelines it could make.
        errdefer for (handles) |handle| c.vkDestroyPipeline(device.handle, handle, null);
        try check(c.vkCreateGraphicsPipelines(device.handle, cache, @intCast(variants.len), &infos, null, handles));
        const hit = c.VK_PIPELINE_CREATION_FEEDBACK_VALID_BIT | c.VK_PIPELINE_CREATION_FEEDBACK_APPLICATION_PIPELINE_CACHE_HIT_BIT;
        var is_cached = options.cache != null;
        for (feedbacks[0..variants.len]) |feedback| is_cached = is_cached and (feedback.flags & hit) == hit;
        return is_cached;
    }

    /// Makes descriptor set `set` hold `buffer` as its storage buffer, if it
    /// holds one whose place `buffer` took. The GPU must have finished every
    /// draw that bound the set, and no command buffer that is recording may
    /// have bound it.
    pub fn useBuffer(pipeline: *Pipeline, device: Device, set: u32, buffer: Buffer) void {
        assert(set < pipeline.set_count);
        if (pipeline.set_generations[set] == buffer.generation) return;
        const info: c.VkDescriptorBufferInfo = .{ .buffer = buffer.handle, .range = c.VK_WHOLE_SIZE };
        const write: c.VkWriteDescriptorSet = .{
            .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = pipeline.sets[set],
            .dstBinding = pipeline.buffer_binding,
            .descriptorCount = 1,
            .descriptorType = c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
            .pBufferInfo = &info,
        };
        c.vkUpdateDescriptorSets(device.handle, 1, &write, 0, null);
        pipeline.set_generations[set] = buffer.generation;
    }

    /// Makes binding `binding` of descriptor set `set`, one of the
    /// textures the pipeline was made with, hold `texture`. The GPU must
    /// have finished every draw that bound the set, and no command buffer
    /// that is recording may have bound it.
    pub fn useTexture(pipeline: *Pipeline, device: Device, set: u32, binding: u32, texture: Texture) void {
        assert(set < pipeline.set_count);
        assert(binding < pipeline.buffer_binding);
        const info: c.VkDescriptorImageInfo = .{
            .sampler = texture.sampler.handle,
            .imageView = texture.view.handle,
            .imageLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        };
        const write: c.VkWriteDescriptorSet = .{
            .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = pipeline.sets[set],
            .dstBinding = binding,
            .descriptorCount = 1,
            .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .pImageInfo = &info,
        };
        c.vkUpdateDescriptorSets(device.handle, 1, &write, 0, null);
    }

    pub fn deinit(pipeline: *Pipeline, device: Device) void {
        c.vkDestroyPipeline(device.handle, pipeline.projective, null);
        c.vkDestroyPipeline(device.handle, pipeline.handle, null);
        c.vkDestroyDescriptorPool(device.handle, pipeline.pool, null);
        c.vkDestroyPipelineLayout(device.handle, pipeline.layout, null);
        c.vkDestroyDescriptorSetLayout(device.handle, pipeline.set_layout, null);
        pipeline.* = undefined;
    }
};

/// Compiled pipelines that the driver looks in before it compiles one, and
/// adds what it compiles to. The driver guards it, so pipelines may be made
/// with one cache from several threads at once.
pub const PipelineCache = struct {
    handle: c.VkPipelineCache,

    /// Makes a cache that starts with `initial`, data that `read` gave for
    /// the same device and driver. The driver ignores data it cannot use.
    pub fn init(device: Device, initial: []const u8) Error!PipelineCache {
        const info: c.VkPipelineCacheCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO,
            .initialDataSize = initial.len,
            .pInitialData = if (initial.len == 0) null else initial.ptr,
        };
        var cache: PipelineCache = .{ .handle = null };
        try check(c.vkCreatePipelineCache(device.handle, &info, null, &cache.handle));
        return cache;
    }

    /// No pipeline may be being made with the cache.
    pub fn deinit(cache: *PipelineCache, device: Device) void {
        c.vkDestroyPipelineCache(device.handle, cache.handle, null);
        cache.* = undefined;
    }

    /// How many bytes `read` would write now.
    pub fn len(cache: PipelineCache, device: Device) Error!usize {
        var size: usize = 0;
        try check(c.vkGetPipelineCacheData(device.handle, cache.handle, &size, null));
        return size;
    }

    /// Writes what the cache holds into `buffer`, which the driver's own
    /// header starts, and returns the part written, or null when `buffer`
    /// is too small for all of it.
    pub fn read(cache: PipelineCache, device: Device, buffer: []u8) Error!?[]u8 {
        var size: usize = buffer.len;
        switch (c.vkGetPipelineCacheData(device.handle, cache.handle, &size, buffer.ptr)) {
            c.VK_SUCCESS => return buffer[0..size],
            c.VK_INCOMPLETE => return null,
            else => |result| {
                try check(result);
                return unexpectedResult(result);
            },
        }
    }
};

fn createShaderModule(device: Device, code: []align(4) const u8) Error!c.VkShaderModule {
    const info: c.VkShaderModuleCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = code.len,
        .pCode = @ptrCast(code.ptr),
    };
    var module: c.VkShaderModule = null;
    try check(c.vkCreateShaderModule(device.handle, &info, null, &module));
    return module;
}

/// Two timestamps that the GPU writes around the work of one submission,
/// with `CommandBuffer.writeTimestamp`.
pub const Timestamps = struct {
    handle: c.VkQueryPool,

    pub const Which = enum(u32) { start, end };

    pub fn init(device: Device) Error!Timestamps {
        const info: c.VkQueryPoolCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = c.VK_QUERY_TYPE_TIMESTAMP,
            .queryCount = 2,
        };
        var handle: c.VkQueryPool = null;
        try check(c.vkCreateQueryPool(device.handle, &info, null, &handle));
        return .{ .handle = handle };
    }

    pub fn deinit(timestamps: *Timestamps, device: Device) void {
        c.vkDestroyQueryPool(device.handle, timestamps.handle, null);
        timestamps.* = undefined;
    }

    /// The nanoseconds from the start to the end, or null until the GPU has
    /// written both, or when the device writes no timestamps.
    pub fn elapsed(timestamps: Timestamps, device: Device) Error!?u64 {
        const period = device.timestamp_period orelse return null;
        var ticks: [2]u64 = undefined;
        switch (c.vkGetQueryPoolResults(device.handle, timestamps.handle, 0, 2, @sizeOf([2]u64), &ticks, @sizeOf(u64), c.VK_QUERY_RESULT_64_BIT)) {
            c.VK_SUCCESS => {},
            c.VK_NOT_READY => return null,
            else => |result| {
                try check(result);
                return unexpectedResult(result);
            },
        }
        if (ticks[1] < ticks[0]) return null;
        const nanoseconds: u64 = @trunc(@as(f64, @floatFromInt(ticks[1] - ticks[0])) * period);
        return nanoseconds;
    }
};

/// The memory command buffers record into.
pub const CommandPool = struct {
    handle: c.VkCommandPool,

    pub fn init(device: Device) Error!CommandPool {
        const info: c.VkCommandPoolCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            // Each buffer is recorded again every frame.
            .flags = c.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            .queueFamilyIndex = device.queue_family,
        };
        var handle: c.VkCommandPool = null;
        try check(c.vkCreateCommandPool(device.handle, &info, null, &handle));
        return .{ .handle = handle };
    }

    /// Frees every command buffer the pool allocated.
    pub fn deinit(pool: *CommandPool, device: Device) void {
        c.vkDestroyCommandPool(device.handle, pool.handle, null);
        pool.* = undefined;
    }

    pub fn allocate(pool: CommandPool, device: Device) Error!CommandBuffer {
        const info: c.VkCommandBufferAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            .commandPool = pool.handle,
            .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            .commandBufferCount = 1,
        };
        var handle: c.VkCommandBuffer = null;
        try check(c.vkAllocateCommandBuffers(device.handle, &info, &handle));
        return .{ .handle = handle };
    }
};

/// A rectangle of pixels.
pub const Area = struct {
    x: u32 = 0,
    y: u32 = 0,
    w: u32,
    h: u32,
};

pub const CommandBuffer = struct {
    handle: c.VkCommandBuffer,

    /// Starts recording, dropping what the buffer held before.
    pub fn begin(commands: CommandBuffer) Error!void {
        const info: c.VkCommandBufferBeginInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        try check(c.vkBeginCommandBuffer(commands.handle, &info));
    }

    pub fn end(commands: CommandBuffer) Error!void {
        try check(c.vkEndCommandBuffer(commands.handle));
    }

    /// Moves every layer of `image` from one layout to another.
    pub fn transition(commands: CommandBuffer, image: ImageView, from: Layout, to: Layout) void {
        const barrier: c.VkImageMemoryBarrier = .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .srcAccessMask = from.access(),
            .dstAccessMask = to.access(),
            .oldLayout = from.raw(),
            .newLayout = to.raw(),
            .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
            .image = image.image,
            .subresourceRange = .{
                .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
                .levelCount = 1,
                .layerCount = c.VK_REMAINING_ARRAY_LAYERS,
            },
        };
        // An image whose contents do not matter has nothing to wait for, but
        // a swapchain image is only ours once the submit's semaphore wait has
        // passed, and that wait sits at the stage of the layout to enter. A
        // swapchain image that comes back from the screen keeps its pixels
        // and waits the same way.
        const source_stage = if (from == .undefined or from == .present) to.stage() else from.stage();
        c.vkCmdPipelineBarrier(commands.handle, source_stage, to.stage(), 0, 0, null, 0, null, 1, &barrier);
    }

    /// Fills every layer of `image`, which is in the layout
    /// `transfer_destination`.
    pub fn clear(commands: CommandBuffer, image: ImageView, color: [4]f32) void {
        const value: c.VkClearColorValue = .{ .float32 = color };
        const range: c.VkImageSubresourceRange = .{
            .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
            .levelCount = 1,
            .layerCount = c.VK_REMAINING_ARRAY_LAYERS,
        };
        c.vkCmdClearColorImage(commands.handle, image.image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &value, 1, &range);
    }

    /// Copies tightly packed texels, which start `offset` bytes into
    /// `buffer`, to `area` of one layer of `image`. The image is in the
    /// layout `transfer_destination`.
    pub fn copyBufferToImage(commands: CommandBuffer, buffer: Buffer, offset: usize, image: ImageView, layer: u32, area: Area) void {
        const region: c.VkBufferImageCopy = .{
            .bufferOffset = offset,
            .imageSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .baseArrayLayer = layer, .layerCount = 1 },
            .imageOffset = .{ .x = @intCast(area.x), .y = @intCast(area.y), .z = 0 },
            .imageExtent = .{ .width = area.w, .height = area.h, .depth = 1 },
        };
        c.vkCmdCopyBufferToImage(commands.handle, buffer.handle, image.image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
    }

    /// Copies the first layer of `image`, `size` pixels of it from the top
    /// left, to the start of `buffer`, row by row. The image is in the layout
    /// `transfer_source`.
    pub fn copyImageToBuffer(commands: CommandBuffer, image: ImageView, size: [2]u32, buffer: Buffer) void {
        const region: c.VkBufferImageCopy = .{
            .imageSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 },
            .imageExtent = .{ .width = size[0], .height = size[1], .depth = 1 },
        };
        c.vkCmdCopyImageToBuffer(commands.handle, image.image, c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buffer.handle, 1, &region);
    }

    /// What drawing into an image starts from.
    pub const Start = union(enum) {
        /// Every pixel cleared to a color.
        clear: [4]f32,
        /// The pixels the image holds.
        keep,
    };

    /// Starts drawing into `view`, `size` pixels large and in the layout
    /// `color_attachment`, from what `start` says.
    pub fn beginRendering(commands: CommandBuffer, view: ImageView, size: [2]u32, start: Start) void {
        const attachment: c.VkRenderingAttachmentInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = view.handle,
            .imageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = switch (start) {
                .clear => c.VK_ATTACHMENT_LOAD_OP_CLEAR,
                .keep => c.VK_ATTACHMENT_LOAD_OP_LOAD,
            },
            .storeOp = c.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = .{ .float32 = switch (start) {
                .clear => |color| color,
                .keep => @splat(0),
            } } },
        };
        const info: c.VkRenderingInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_INFO,
            .renderArea = .{ .extent = .{ .width = size[0], .height = size[1] } },
            .layerCount = 1,
            .colorAttachmentCount = 1,
            .pColorAttachments = &attachment,
        };
        c.vkCmdBeginRendering(commands.handle, &info);
        const viewport: c.VkViewport = .{ .width = @floatFromInt(size[0]), .height = @floatFromInt(size[1]), .maxDepth = 1 };
        c.vkCmdSetViewport(commands.handle, 0, 1, &viewport);
    }

    pub fn endRendering(commands: CommandBuffer) void {
        c.vkCmdEndRendering(commands.handle);
    }

    /// Fills `area` of the image being drawn into with `color`, between
    /// `beginRendering` and `endRendering`.
    pub fn clearArea(commands: CommandBuffer, area: Area, color: [4]f32) void {
        const attachment: c.VkClearAttachment = .{
            .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
            .colorAttachment = 0,
            .clearValue = .{ .color = .{ .float32 = color } },
        };
        const rect: c.VkClearRect = .{
            .rect = .{ .offset = .{ .x = @intCast(area.x), .y = @intCast(area.y) }, .extent = .{ .width = area.w, .height = area.h } },
            .baseArrayLayer = 0,
            .layerCount = 1,
        };
        c.vkCmdClearAttachments(commands.handle, 1, &attachment, 1, &rect);
    }

    /// The most areas one `copyImage` copies.
    pub const max_copied_areas = 32;

    /// Copies `areas` of the first layer of `source`, in the layout
    /// `transfer_source`, to the same pixels of `destination`, in the layout
    /// `transfer_destination`. The two have the same format.
    pub fn copyImage(commands: CommandBuffer, source: ImageView, destination: ImageView, areas: []const Area) void {
        assert(areas.len <= max_copied_areas);
        var regions: [max_copied_areas]c.VkImageCopy = undefined;
        for (regions[0..areas.len], areas) |*region, area| {
            const subresource: c.VkImageSubresourceLayers = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 };
            const offset: c.VkOffset3D = .{ .x = @intCast(area.x), .y = @intCast(area.y), .z = 0 };
            region.* = .{
                .srcSubresource = subresource,
                .srcOffset = offset,
                .dstSubresource = subresource,
                .dstOffset = offset,
                .extent = .{ .width = area.w, .height = area.h, .depth = 1 },
            };
        }
        c.vkCmdCopyImage(commands.handle, source.image, c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, destination.image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, @intCast(areas.len), &regions);
    }

    /// Copies the first `layers` layers of `source`, in the layout
    /// `transfer_source`, `size` pixels of each from the top left, to the
    /// same layers and pixels of `destination`, in the layout
    /// `transfer_destination`. The two have the same format.
    pub fn copyLayers(commands: CommandBuffer, source: ImageView, destination: ImageView, size: [2]u32, layers: u32) void {
        const subresource: c.VkImageSubresourceLayers = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = layers };
        const region: c.VkImageCopy = .{
            .srcSubresource = subresource,
            .dstSubresource = subresource,
            .extent = .{ .width = size[0], .height = size[1], .depth = 1 },
        };
        c.vkCmdCopyImage(commands.handle, source.image, c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, destination.image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
    }

    /// Sets both timestamps of `timestamps` back to unwritten, outside
    /// `beginRendering` and `endRendering`.
    pub fn resetTimestamps(commands: CommandBuffer, timestamps: Timestamps) void {
        c.vkCmdResetQueryPool(commands.handle, timestamps.handle, 0, 2);
    }

    /// Writes timestamp `which` once the work recorded before it has
    /// finished, outside `beginRendering` and `endRendering`.
    pub fn writeTimestamp(commands: CommandBuffer, timestamps: Timestamps, which: Timestamps.Which) void {
        const stage: c.VkPipelineStageFlagBits = switch (which) {
            .start => c.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
            .end => c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,
        };
        c.vkCmdWriteTimestamp(commands.handle, stage, timestamps.handle, @backingInt(which));
    }

    /// Binds the pipeline's flat variant, its descriptor set `set`, and
    /// `instances` as the vertex buffer.
    pub fn bindPipeline(commands: CommandBuffer, pipeline: Pipeline, set: u32, instances: Buffer) void {
        assert(set < pipeline.set_count);
        c.vkCmdBindPipeline(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.handle);
        c.vkCmdBindDescriptorSets(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.layout, 0, 1, &pipeline.sets[set], 0, null);
        const offset: c.VkDeviceSize = 0;
        c.vkCmdBindVertexBuffers(commands.handle, 0, 1, &instances.handle, &offset);
    }

    /// Binds one variant of a pipeline that `bindPipeline` bound. The
    /// descriptor set, the vertex buffer and the push constants stay.
    pub fn bindVariant(commands: CommandBuffer, pipeline: Pipeline, variant: Pipeline.Variant) void {
        const handle = switch (variant) {
            .flat => pipeline.handle,
            .projective => pipeline.projective,
        };
        assert(handle != null);
        c.vkCmdBindPipeline(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, handle);
    }

    /// Nothing is drawn outside `area`.
    pub fn setScissor(commands: CommandBuffer, area: Area) void {
        const rect: c.VkRect2D = .{
            .offset = .{ .x = @intCast(area.x), .y = @intCast(area.y) },
            .extent = .{ .width = area.w, .height = area.h },
        };
        c.vkCmdSetScissor(commands.handle, 0, 1, &rect);
    }

    /// Sets the whole push constant block.
    pub fn pushConstants(commands: CommandBuffer, pipeline: Pipeline, bytes: []const u8) void {
        assert(bytes.len == pipeline.push_constant_size);
        c.vkCmdPushConstants(commands.handle, pipeline.layout, c.VK_SHADER_STAGE_VERTEX_BIT, 0, pipeline.push_constant_size, bytes.ptr);
    }

    pub fn draw(commands: CommandBuffer, vertex_count: u32, instance_count: u32, first_instance: u32) void {
        c.vkCmdDraw(commands.handle, vertex_count, instance_count, 0, first_instance);
    }
};

/// Colors are blended as the sRGB bytes they are, so the target must store
/// what the shader writes without encoding it again.
fn chooseFormat(offered: []const c.VkSurfaceFormatKHR) ?Format {
    for ([_]Format{ .b8g8r8a8_unorm, .r8g8b8a8_unorm }) |wanted| {
        for (offered) |surface_format| {
            if (surface_format.format == @backingInt(wanted) and surface_format.colorSpace == c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) return wanted;
        }
    }
    return null;
}

/// The images a surface shows, presented in FIFO order.
pub const Swapchain = struct {
    /// The most rectangles one `present` says changed.
    pub const max_changed = 32;

    handle: c.VkSwapchainKHR,
    format: Format,
    size: [2]u32,
    /// One for each image, in the order `acquire` numbers them.
    views: []ImageView,

    /// The format a swapchain for `surface` would have, which a renderer's
    /// pipelines need before the swapchain is made. The query sets nothing
    /// up on the surface, unlike `init`: a driver that presents with
    /// explicit sync ties the surface to it when the swapchain is made, and
    /// a compositor then refuses any buffer committed without a sync point,
    /// as one in shared memory is.
    pub fn formatOf(device: Device, surface: Surface) Error!Format {
        var formats: [128]c.VkSurfaceFormatKHR = undefined;
        var format_count: u32 = formats.len;
        switch (c.vkGetPhysicalDeviceSurfaceFormatsKHR(device.physical, surface.handle, &format_count, &formats)) {
            c.VK_SUCCESS, c.VK_INCOMPLETE => {},
            else => |result| try check(result),
        }
        return chooseFormat(formats[0..format_count]) orelse error.NoSuitableFormat;
    }

    /// Creates a swapchain for `surface` with images `size` pixels large, or
    /// as close to that as the surface allows. `old`, when given, is the
    /// swapchain this one replaces, and the caller still deinits it.
    pub fn init(gpa: Allocator, device: Device, surface: Surface, size: [2]u32, old: ?*const Swapchain) (Error || Allocator.Error)!Swapchain {
        var capabilities: c.VkSurfaceCapabilitiesKHR = undefined;
        try check(c.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(device.physical, surface.handle, &capabilities));
        const format = try formatOf(device, surface);

        // A Wayland surface has no size of its own, and says so with the
        // largest number.
        const extent: c.VkExtent2D = if (capabilities.currentExtent.width != std.math.maxInt(u32)) capabilities.currentExtent else .{
            .width = std.math.clamp(size[0], capabilities.minImageExtent.width, capabilities.maxImageExtent.width),
            .height = std.math.clamp(size[1], capabilities.minImageExtent.height, capabilities.maxImageExtent.height),
        };
        // The renderer draws into an image of its own and copies to these.
        if ((capabilities.supportedUsageFlags & c.VK_IMAGE_USAGE_TRANSFER_DST_BIT) == 0) return error.NoSuitableFormat;
        var image_count = capabilities.minImageCount + 1;
        if (capabilities.maxImageCount != 0) image_count = @min(image_count, capabilities.maxImageCount);
        // The renderer writes premultiplied colors, so a compositor that
        // can blend them shows a translucent background as translucent.
        const composite_alpha: c.VkCompositeAlphaFlagBitsKHR = for ([_]c.VkCompositeAlphaFlagBitsKHR{
            c.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,
            c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
        }) |wanted| {
            if ((capabilities.supportedCompositeAlpha & wanted) != 0) break wanted;
        } else c.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR;

        const info: c.VkSwapchainCreateInfoKHR = .{
            .sType = c.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .surface = surface.handle,
            .minImageCount = image_count,
            .imageFormat = @backingInt(format),
            .imageColorSpace = c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
            .imageExtent = extent,
            .imageArrayLayers = 1,
            .imageUsage = c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | c.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
            .imageSharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .preTransform = capabilities.currentTransform,
            .compositeAlpha = composite_alpha,
            .presentMode = c.VK_PRESENT_MODE_FIFO_KHR,
            .clipped = c.VK_TRUE,
            .oldSwapchain = if (old) |swapchain| swapchain.handle else null,
        };
        var handle: c.VkSwapchainKHR = null;
        try check(c.vkCreateSwapchainKHR(device.handle, &info, null, &handle));
        errdefer c.vkDestroySwapchainKHR(device.handle, handle, null);

        var count: u32 = 0;
        try check(c.vkGetSwapchainImagesKHR(device.handle, handle, &count, null));
        const images = try gpa.alloc(c.VkImage, count);
        defer gpa.free(images);
        try check(c.vkGetSwapchainImagesKHR(device.handle, handle, &count, images.ptr));

        const views = try gpa.alloc(ImageView, count);
        errdefer gpa.free(views);
        var created: usize = 0;
        errdefer for (views[0..created]) |view| c.vkDestroyImageView(device.handle, view.handle, null);
        for (images, views) |image, *view| {
            view.* = try createView(device, image, format, null);
            created += 1;
        }
        return .{
            .handle = handle,
            .format = format,
            .size = .{ extent.width, extent.height },
            .views = views,
        };
    }

    pub fn deinit(swapchain: *Swapchain, gpa: Allocator, device: Device) void {
        for (swapchain.views) |view| c.vkDestroyImageView(device.handle, view.handle, null);
        gpa.free(swapchain.views);
        c.vkDestroySwapchainKHR(device.handle, swapchain.handle, null);
        swapchain.* = undefined;
    }

    /// Waits for the next image to draw into and returns its index, or null
    /// when the swapchain no longer fits the surface and must be made again.
    /// `signal` is signaled once the image may be written.
    pub fn acquire(swapchain: Swapchain, device: Device, signal: Semaphore) Error!?u32 {
        var index: u32 = undefined;
        switch (c.vkAcquireNextImageKHR(device.handle, swapchain.handle, std.math.maxInt(u64), signal.handle, null, &index)) {
            c.VK_SUCCESS, c.VK_SUBOPTIMAL_KHR => return index,
            c.VK_ERROR_OUT_OF_DATE_KHR => return null,
            else => |result| {
                try check(result);
                return unexpectedResult(result);
            },
        }
    }

    /// Hands image `index` to the surface once `wait` is signaled. Returns
    /// false when the swapchain no longer fits the surface and must be made
    /// again. A swapchain that still presents, only not in the best way, is
    /// kept: making it again every frame would cost more than it saves.
    ///
    /// `changed` lists the parts of the image that differ from the image
    /// presented before, at most `max_changed` of them. A device with
    /// `VK_KHR_incremental_present` hands them to the surface, which may
    /// then composite only those. Empty says that all of it changed.
    pub fn present(swapchain: Swapchain, device: Device, index: u32, wait: Semaphore, changed: []const Area) Error!bool {
        assert(changed.len <= max_changed);
        var rects: [max_changed]c.VkRectLayerKHR = undefined;
        for (rects[0..changed.len], changed) |*rect, area| rect.* = .{
            .offset = .{ .x = @intCast(area.x), .y = @intCast(area.y) },
            .extent = .{ .width = area.w, .height = area.h },
            .layer = 0,
        };
        const region: c.VkPresentRegionKHR = .{ .rectangleCount = @intCast(changed.len), .pRectangles = &rects };
        const regions: c.VkPresentRegionsKHR = .{
            .sType = c.VK_STRUCTURE_TYPE_PRESENT_REGIONS_KHR,
            .swapchainCount = 1,
            .pRegions = &region,
        };
        const info: c.VkPresentInfoKHR = .{
            .sType = c.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
            .pNext = if (device.has_incremental_present and changed.len != 0) &regions else null,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &wait.handle,
            .swapchainCount = 1,
            .pSwapchains = &swapchain.handle,
            .pImageIndices = &index,
        };
        switch (c.vkQueuePresentKHR(device.queue, &info)) {
            c.VK_SUCCESS, c.VK_SUBOPTIMAL_KHR => return true,
            c.VK_ERROR_OUT_OF_DATE_KHR => return false,
            else => |result| {
                try check(result);
                return unexpectedResult(result);
            },
        }
    }
};
