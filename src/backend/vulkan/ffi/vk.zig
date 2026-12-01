//! Typed wrappers over the Vulkan calls the renderer makes.
//!
//! This directory is the only place that names the translated header, casts
//! a pointer, or holds a C pointer. Each wrapper takes Zig values, fills the
//! C structure, and turns a `VkResult` into an error, as the protocol
//! wrappers of std/os/uefi/protocol do for a UEFI status. A type that owns
//! device objects takes the device on each call and keeps no copy of it, the
//! way an unmanaged container takes its allocator.
//!
//! Unlike std's wrappers, every call shares one error set. Vulkan documents
//! nearly the same few failures for each call, and the renderer treats them
//! alike.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const c = @import("vulkan_c");
const zui = @import("zui");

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
    /// The surface offers no 8-bit `UNORM` format in the sRGB color space.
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

    pub const Options = struct {
        /// Enables the extensions a Wayland surface needs.
        wayland: bool = false,
        /// Loads the Khronos validation layer when it is installed, and sends
        /// what it reports to `std.log` under the scope `vulkan`.
        validate: bool = false,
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
        if (validate) {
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
        var instance: Instance = .{ .handle = null };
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
};

pub const Device = struct {
    handle: c.VkDevice,
    physical: c.VkPhysicalDevice,
    queue: c.VkQueue,
    queue_family: u32,
    memory: c.VkPhysicalDeviceMemoryProperties,

    pub const Options = struct {
        /// Enables the swapchain extension.
        swapchain: bool = false,
    };

    pub fn init(physical: PhysicalDevice, options: Options) Error!Device {
        var features13: c.VkPhysicalDeviceVulkan13Features = .{
            .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            .dynamicRendering = c.VK_TRUE,
        };
        const priority: f32 = 1;
        const queue_info: c.VkDeviceQueueCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
            .queueFamilyIndex = physical.queue_family,
            .queueCount = 1,
            .pQueuePriorities = &priority,
        };
        const extensions = [_][*c]const u8{c.VK_KHR_SWAPCHAIN_EXTENSION_NAME};
        const info: c.VkDeviceCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
            .pNext = &features13,
            .queueCreateInfoCount = 1,
            .pQueueCreateInfos = &queue_info,
            .enabledExtensionCount = if (options.swapchain) extensions.len else 0,
            .ppEnabledExtensionNames = &extensions,
        };
        var device: Device = .{
            .handle = null,
            .physical = physical.handle,
            .queue = null,
            .queue_family = physical.queue_family,
            .memory = undefined,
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

    fn findMemoryType(device: Device, type_bits: u32, flags: c.VkMemoryPropertyFlags) Error!u32 {
        for (device.memory.memoryTypes[0..device.memory.memoryTypeCount], 0..) |memory_type, index| {
            const bit = @as(u32, 1) << @intCast(index);
            if ((type_bits & bit) != 0 and (memory_type.propertyFlags & flags) == flags) return @intCast(index);
        }
        return error.Unexpected;
    }

    fn allocate(device: Device, requirements: c.VkMemoryRequirements, flags: c.VkMemoryPropertyFlags) Error!c.VkDeviceMemory {
        const info: c.VkMemoryAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .allocationSize = requirements.size,
            .memoryTypeIndex = try device.findMemoryType(requirements.memoryTypeBits, flags),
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
        /// The commands wait for this before they write a color attachment.
        wait: ?Semaphore = null,
        /// Signaled when the commands have finished.
        signal: ?Semaphore = null,
        /// Signaled when the commands have finished.
        fence: Fence,
    };

    pub fn submit(device: Device, commands: CommandBuffer, options: Submit) Error!void {
        const wait_stage: c.VkPipelineStageFlags = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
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

    pub const Usage = enum {
        /// Vertex input.
        vertex,
        /// The source of a copy into an image.
        transfer_source,
        /// The destination of a copy from an image.
        transfer_destination,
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
            },
        };
        var handle: c.VkBuffer = null;
        try check(c.vkCreateBuffer(device.handle, &info, null, &handle));
        errdefer c.vkDestroyBuffer(device.handle, handle, null);

        var requirements: c.VkMemoryRequirements = undefined;
        c.vkGetBufferMemoryRequirements(device.handle, handle, &requirements);
        const memory = try device.allocate(requirements, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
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
        const memory = try device.allocate(requirements, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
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

/// A pipeline that draws instanced triangle strips with premultiplied
/// blending, together with the one descriptor set its shaders read.
pub const Pipeline = struct {
    handle: c.VkPipeline,
    layout: c.VkPipelineLayout,
    set_layout: c.VkDescriptorSetLayout,
    pool: c.VkDescriptorPool,
    set: c.VkDescriptorSet,
    push_constant_size: u32,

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

    pub const Options = struct {
        /// SPIR-V. Both entry points are named `main`.
        vertex: []align(4) const u8,
        fragment: []align(4) const u8,
        /// The size of one instance in the one vertex buffer, in bytes.
        stride: u32,
        attributes: []const Attribute,
        /// The size of the push constant block, which the vertex stage reads.
        push_constant_size: u32,
        /// Bound in set 0 as combined image samplers for the fragment stage,
        /// at bindings 0, 1 and so on, and expected in the layout
        /// `shader_read` when a draw runs.
        textures: []const Texture,
        /// The format of the one color attachment.
        target_format: Format,
    };

    pub fn init(device: Device, options: Options) Error!Pipeline {
        assert(options.attributes.len <= max_attributes);
        assert(options.textures.len <= max_textures);
        const texture_count: u32 = @intCast(options.textures.len);

        var bindings: [max_textures]c.VkDescriptorSetLayoutBinding = undefined;
        for (bindings[0..texture_count], 0..) |*binding, index| binding.* = .{
            .binding = @intCast(index),
            .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .descriptorCount = 1,
            .stageFlags = c.VK_SHADER_STAGE_FRAGMENT_BIT,
        };
        const set_layout_info: c.VkDescriptorSetLayoutCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            .bindingCount = texture_count,
            .pBindings = &bindings,
        };
        var set_layout: c.VkDescriptorSetLayout = null;
        try check(c.vkCreateDescriptorSetLayout(device.handle, &set_layout_info, null, &set_layout));
        errdefer c.vkDestroyDescriptorSetLayout(device.handle, set_layout, null);

        const push_range: c.VkPushConstantRange = .{ .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT, .size = options.push_constant_size };
        const layout_info: c.VkPipelineLayoutCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .setLayoutCount = 1,
            .pSetLayouts = &set_layout,
            .pushConstantRangeCount = 1,
            .pPushConstantRanges = &push_range,
        };
        var layout: c.VkPipelineLayout = null;
        try check(c.vkCreatePipelineLayout(device.handle, &layout_info, null, &layout));
        errdefer c.vkDestroyPipelineLayout(device.handle, layout, null);

        const pool_size: c.VkDescriptorPoolSize = .{
            .type = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .descriptorCount = texture_count,
        };
        const pool_info: c.VkDescriptorPoolCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
            .maxSets = 1,
            .poolSizeCount = 1,
            .pPoolSizes = &pool_size,
        };
        var pool: c.VkDescriptorPool = null;
        try check(c.vkCreateDescriptorPool(device.handle, &pool_info, null, &pool));
        // Destroying the pool frees the set.
        errdefer c.vkDestroyDescriptorPool(device.handle, pool, null);

        const set_info: c.VkDescriptorSetAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = pool,
            .descriptorSetCount = 1,
            .pSetLayouts = &set_layout,
        };
        var set: c.VkDescriptorSet = null;
        try check(c.vkAllocateDescriptorSets(device.handle, &set_info, &set));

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

        const vertex = try createShaderModule(device, options.vertex);
        defer c.vkDestroyShaderModule(device.handle, vertex, null);
        const fragment = try createShaderModule(device, options.fragment);
        defer c.vkDestroyShaderModule(device.handle, fragment, null);

        const shader_stages = [_]c.VkPipelineShaderStageCreateInfo{
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_VERTEX_BIT, .module = vertex, .pName = "main" },
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT, .module = fragment, .pName = "main" },
        };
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
        const info: c.VkGraphicsPipelineCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = &rendering,
            .stageCount = shader_stages.len,
            .pStages = &shader_stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &assembly,
            .pViewportState = &viewport,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pColorBlendState = &blend,
            .pDynamicState = &dynamic,
            .layout = layout,
        };
        var handle: c.VkPipeline = null;
        try check(c.vkCreateGraphicsPipelines(device.handle, null, 1, &info, null, &handle));
        return .{
            .handle = handle,
            .layout = layout,
            .set_layout = set_layout,
            .pool = pool,
            .set = set,
            .push_constant_size = options.push_constant_size,
        };
    }

    pub fn deinit(pipeline: *Pipeline, device: Device) void {
        c.vkDestroyPipeline(device.handle, pipeline.handle, null);
        c.vkDestroyDescriptorPool(device.handle, pipeline.pool, null);
        c.vkDestroyPipelineLayout(device.handle, pipeline.layout, null);
        c.vkDestroyDescriptorSetLayout(device.handle, pipeline.set_layout, null);
        pipeline.* = undefined;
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
        // passed, and that wait sits at the stage of the layout to enter.
        const source_stage = if (from == .undefined) to.stage() else from.stage();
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

    /// Starts drawing into `view`, `size` pixels large and in the layout
    /// `color_attachment`, after clearing it to `color`.
    pub fn beginRendering(commands: CommandBuffer, view: ImageView, size: [2]u32, color: [4]f32) void {
        const attachment: c.VkRenderingAttachmentInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = view.handle,
            .imageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = c.VK_ATTACHMENT_LOAD_OP_CLEAR,
            .storeOp = c.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = .{ .float32 = color } },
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

    /// Binds the pipeline, its descriptor set, and `instances` as the vertex
    /// buffer.
    pub fn bindPipeline(commands: CommandBuffer, pipeline: Pipeline, instances: Buffer) void {
        c.vkCmdBindPipeline(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.handle);
        c.vkCmdBindDescriptorSets(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.layout, 0, 1, &pipeline.set, 0, null);
        const offset: c.VkDeviceSize = 0;
        c.vkCmdBindVertexBuffers(commands.handle, 0, 1, &instances.handle, &offset);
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
    handle: c.VkSwapchainKHR,
    format: Format,
    size: [2]u32,
    /// One for each image, in the order `acquire` numbers them.
    views: []ImageView,

    /// Creates a swapchain for `surface` with images `size` pixels large, or
    /// as close to that as the surface allows. `old`, when given, is the
    /// swapchain this one replaces, and the caller still deinits it.
    pub fn init(gpa: Allocator, device: Device, surface: Surface, size: [2]u32, old: ?*const Swapchain) (Error || Allocator.Error)!Swapchain {
        var capabilities: c.VkSurfaceCapabilitiesKHR = undefined;
        try check(c.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(device.physical, surface.handle, &capabilities));

        var formats: [128]c.VkSurfaceFormatKHR = undefined;
        var format_count: u32 = formats.len;
        switch (c.vkGetPhysicalDeviceSurfaceFormatsKHR(device.physical, surface.handle, &format_count, &formats)) {
            c.VK_SUCCESS, c.VK_INCOMPLETE => {},
            else => |result| try check(result),
        }
        const format = chooseFormat(formats[0..format_count]) orelse return error.NoSuitableFormat;

        // A Wayland surface has no size of its own, and says so with the
        // largest number.
        const extent: c.VkExtent2D = if (capabilities.currentExtent.width != std.math.maxInt(u32)) capabilities.currentExtent else .{
            .width = std.math.clamp(size[0], capabilities.minImageExtent.width, capabilities.maxImageExtent.width),
            .height = std.math.clamp(size[1], capabilities.minImageExtent.height, capabilities.maxImageExtent.height),
        };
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
            .imageUsage = c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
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
    pub fn present(swapchain: Swapchain, device: Device, index: u32, wait: Semaphore) Error!bool {
        const info: c.VkPresentInfoKHR = .{
            .sType = c.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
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
