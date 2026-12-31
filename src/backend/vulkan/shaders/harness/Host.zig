//! A Vulkan host that draws `scene.Record`s into an image with a pair of
//! shaders and hands back the pixels, so that a test can see what a shader
//! draws without the renderer. It gives each stage the least of the
//! renderer's shader interface, so a shader that draws here draws under any
//! wider layout. What the validation layer reports fails the call.

const Host = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const vk = @import("vulkan_c");
const zui = @import("zui");
const AtlasFormat = zui.scene.AtlasFormat;
const AtlasRect = zui.scene.AtlasRect;
const Record = zui.scene.Record;
const space = zui.space;

const log = std.log.scoped(.shader_host);

gpa: Allocator,
options: Options,
/// On the heap because the validation layer keeps its address.
reports: *Reports,
instance: vk.VkInstance = null,
messenger: vk.VkDebugUtilsMessengerEXT = null,
destroy_messenger: vk.PFN_vkDestroyDebugUtilsMessengerEXT = null,
device_name: [vk.VK_MAX_PHYSICAL_DEVICE_NAME_SIZE]u8 = @splat(0),
memory_properties: vk.VkPhysicalDeviceMemoryProperties = .{},
device: vk.VkDevice = null,
queue: vk.VkQueue = null,
command_pool: vk.VkCommandPool = null,
commands: vk.VkCommandBuffer = null,
fence: vk.VkFence = null,
target: Image = .{},
/// Receives the target after a draw.
readback: Buffer = .{},
/// The instance buffer.
records: Buffer = .{},
/// The map and the half-planes of a frame drawn through a plane.
planes: Buffer = .{},
/// Holds texels on their way to an atlas.
staging: Buffer = .{},
/// Indexed by `AtlasFormat`.
atlases: [2]Image = @splat(.{}),
sampler: vk.VkSampler = null,
set_layout: vk.VkDescriptorSetLayout = null,
descriptor_pool: vk.VkDescriptorPool = null,
descriptor_set: vk.VkDescriptorSet = null,
/// The same, with the `rgba8` atlas in place of every texture, for the
/// passes of an effect group that read colors, as `Frame.source` picks.
color_set: vk.VkDescriptorSet = null,
pipeline_layout: vk.VkPipelineLayout = null,

pub const Options = struct {
    /// The size of the target, in device pixels.
    width: u32 = 64,
    height: u32 = 64,
    /// The side of an atlas page in texels. The renderer takes this and the
    /// number of pages from `scene`. A test keeps both small.
    atlas_page_size: u32 = 64,
    atlas_pages: u32 = 2,
    /// The most records one draw takes.
    max_records: u32 = 64,
    /// The most half-planes a frame drawn through a plane takes.
    max_half_planes: u32 = 32,
    filter: Filter = .linear,

    /// How the atlases are sampled.
    pub const Filter = enum { nearest, linear };
};

pub const Error = error{
    /// A Vulkan call failed. The log has its result code.
    VulkanFailed,
    /// `VK_LAYER_KHRONOS_validation` is not installed.
    ValidationLayerMissing,
    /// No device can draw.
    NoGraphicsDevice,
    /// The validation layer reported a problem. The log has its text.
    ValidationFailed,
} || Allocator.Error;

/// Where and how a draw places its records.
pub const Frame = struct {
    /// Added to every record's rectangle, in logical pixels.
    offset: zui.geometry.Point = .{},
    /// Device pixels for each logical pixel.
    scale: f32 = 1,
    /// Multiplies the alpha of every record.
    opacity: f32 = 1,
    /// What the target shows where nothing is drawn.
    background: zui.geometry.Color = .transparent,
    /// The plane the records are drawn through, or null to draw them flat.
    plane: ?Plane = null,
    /// The shapes of clip paths and backdrops that the passes of an effect
    /// group read from the buffer of planes, from its first vector on, as
    /// `Effects.zig` lays them out. Only a flat frame has them.
    shapes: []const [4]f32 = &.{},
    /// The atlas every texture of the shaders reads: `a8` holds the glyphs
    /// and the passes' sources beside `rgba8`, and `rgba8` alone gives the
    /// passes colors, as the layers of an effect group hold them.
    source: AtlasFormat = .a8,
    /// Whether the records are the passes of an effect group.
    draws_passes: bool = false,
};

/// A plane of a 3D rendering context, as a renderer hands one to the
/// shaders.
pub const Plane = struct {
    /// Takes a point of the records, in logical pixels with z = 0, to device
    /// pixels once divided by its w. The frame's offset moves the letters
    /// among the records before it, and no other record.
    matrix: space.Mat4,
    /// The half-planes a point of the records must be inside, in the
    /// records' logical pixels.
    half_planes: []const space.HalfPlane = &.{},
};

/// A vertex shader and a fragment shader as SPIR-V, and the name of the
/// entry point of each.
pub const Shaders = struct {
    vertex: []const u8,
    vertex_entry: [:0]const u8 = "main",
    fragment: []const u8,
    fragment_entry: [:0]const u8 = "main",
};

/// A pair of shaders made into three pipelines: one that draws records flat,
/// one that draws them through a plane, and one that draws the passes of an
/// effect group.
pub const Program = struct {
    vertex: vk.VkShaderModule = null,
    fragment: vk.VkShaderModule = null,
    pipeline: vk.VkPipeline = null,
    projective: vk.VkPipeline = null,
    passes: vk.VkPipeline = null,

    pub fn init(host: *Host, shaders: Shaders) Error!Program {
        var program: Program = .{};
        errdefer program.deinit(host);
        program.vertex = try host.createShaderModule(shaders.vertex);
        program.fragment = try host.createShaderModule(shaders.fragment);
        program.pipeline = try host.createPipeline(program, shaders, .{});
        program.projective = try host.createPipeline(program, shaders, .{ .is_projective = true });
        program.passes = try host.createPipeline(program, shaders, .{ .draws_passes = true });
        try host.expectNoReports();
        return program;
    }

    pub fn deinit(program: *Program, host: *Host) void {
        vk.vkDestroyPipeline(host.device, program.passes, null);
        vk.vkDestroyPipeline(host.device, program.projective, null);
        vk.vkDestroyPipeline(host.device, program.pipeline, null);
        vk.vkDestroyShaderModule(host.device, program.fragment, null);
        vk.vkDestroyShaderModule(host.device, program.vertex, null);
        program.* = undefined;
    }
};

/// The push constants of the shader interface.
const Constants = extern struct {
    viewport: [2]f32,
    offset: [2]f32,
    scale: f32,
    opacity: f32,
    plane: u32 = 0,
    half_planes: u32 = 0,
};

comptime {
    assert(@sizeOf(Constants) == 32);
}

const target_format = vk.VK_FORMAT_R8G8B8A8_UNORM;

const Reports = struct {
    count: u32 = 0,
};

const Image = struct {
    handle: vk.VkImage = null,
    memory: vk.VkDeviceMemory = null,
    view: vk.VkImageView = null,
};

const Buffer = struct {
    handle: vk.VkBuffer = null,
    memory: vk.VkDeviceMemory = null,
    /// The whole buffer, mapped for as long as it lives.
    bytes: []u8 = &.{},
};

pub fn init(gpa: Allocator, options: Options) Error!Host {
    const reports = try gpa.create(Reports);
    reports.* = .{};
    var host: Host = .{ .gpa = gpa, .options = options, .reports = reports };
    errdefer host.deinit();

    try host.createInstance();
    try host.createDevice();
    try host.createCommands();

    const pixels = @as(u64, options.width) * options.height * 4;
    host.target = try host.createImage(target_format, options.width, options.height, 1, vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT);
    host.readback = try host.createBuffer(pixels, vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT);
    host.records = try host.createBuffer(@as(u64, options.max_records) * @sizeOf(Record), vk.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
    host.planes = try host.createBuffer((3 + @as(u64, options.max_half_planes)) * @sizeOf([4]f32), vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
    host.staging = try host.createBuffer(@as(u64, options.atlas_page_size) * options.atlas_page_size * 4, vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT);

    try host.createAtlases();
    try host.createLayouts();
    try host.expectNoReports();
    return host;
}

pub fn deinit(host: *Host) void {
    if (host.device != null) {
        _ = vk.vkDeviceWaitIdle(host.device);
        vk.vkDestroyPipelineLayout(host.device, host.pipeline_layout, null);
        vk.vkDestroyDescriptorPool(host.device, host.descriptor_pool, null);
        vk.vkDestroyDescriptorSetLayout(host.device, host.set_layout, null);
        vk.vkDestroySampler(host.device, host.sampler, null);
        for (host.atlases) |atlas| host.destroyImage(atlas);
        host.destroyBuffer(host.staging);
        host.destroyBuffer(host.planes);
        host.destroyBuffer(host.records);
        host.destroyBuffer(host.readback);
        host.destroyImage(host.target);
        vk.vkDestroyFence(host.device, host.fence, null);
        vk.vkDestroyCommandPool(host.device, host.command_pool, null);
        vk.vkDestroyDevice(host.device, null);
    }
    if (host.instance != null) {
        if (host.destroy_messenger) |destroy| destroy(host.instance, host.messenger, null);
        vk.vkDestroyInstance(host.instance, null);
    }
    host.gpa.destroy(host.reports);
    host.* = undefined;
}

/// Returns the host to the state `init` leaves it in, keeping its instance,
/// device and memory: every atlas texel is zero and no report is pending.
/// Tests that share one host call this before each scene, so that nothing
/// one scene uploaded shows in the next.
pub fn reset(host: *Host) Error!void {
    host.reports.count = 0;
    try host.clearAtlases(.sampled);
    try host.expectNoReports();
}

/// The name of the device that draws.
pub fn deviceName(host: *const Host) []const u8 {
    return std.mem.sliceTo(&host.device_name, 0);
}

/// Copies `texels` into `rect` of one atlas page, row by row: one byte a
/// texel for `a8`, four for `rgba8`.
pub fn upload(host: *Host, format: AtlasFormat, page: u16, rect: AtlasRect, texels: []const u8) Error!void {
    const texel_size: usize = switch (format) {
        .a8 => 1,
        .rgba8 => 4,
    };
    assert(texels.len == @as(usize, rect.w) * rect.h * texel_size);
    assert(page < host.options.atlas_pages);
    assert(@as(u32, rect.x) + rect.w <= host.options.atlas_page_size);
    assert(@as(u32, rect.y) + rect.h <= host.options.atlas_page_size);
    const atlas = host.atlases[@backingInt(format)].handle;

    @memcpy(host.staging.bytes[0..texels.len], texels);

    try host.begin();
    host.transition(atlas, .sampled, .copy_target);
    const region: vk.VkBufferImageCopy = .{
        .imageSubresource = .{ .aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT, .baseArrayLayer = page, .layerCount = 1 },
        .imageOffset = .{ .x = rect.x, .y = rect.y },
        .imageExtent = .{ .width = rect.w, .height = rect.h, .depth = 1 },
    };
    vk.vkCmdCopyBufferToImage(host.commands, host.staging.handle, atlas, vk.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
    host.transition(atlas, .copy_target, .sampled);
    try host.submit();
    try host.expectNoReports();
}

/// Clears the target to the frame's background, draws `records` in order
/// with `program`, and copies the target into `pixels`: four bytes for each
/// pixel, red first, row by row from the top, with premultiplied alpha.
/// `records` are laid out as `scene.Record` is, or as an effect group's
/// passes, whose kinds `scene.Record.Kind` does not name.
pub fn draw(host: *Host, program: Program, frame: Frame, records: []const u8, pixels: []u8) Error!void {
    assert(records.len % @sizeOf(Record) == 0);
    const count = records.len / @sizeOf(Record);
    assert(count <= host.options.max_records);
    assert(pixels.len == host.readback.bytes.len);
    const width = host.options.width;
    const height = host.options.height;

    @memcpy(host.records.bytes[0..records.len], records);
    var half_planes: u32 = 0;
    if (frame.shapes.len != 0) {
        assert(frame.plane == null);
        assert(frame.shapes.len <= 3 + host.options.max_half_planes);
        @memcpy(std.mem.bytesAsSlice([4]f32, host.planes.bytes)[0..frame.shapes.len], frame.shapes);
    }
    if (frame.plane) |plane| {
        assert(plane.half_planes.len <= host.options.max_half_planes);
        // As `planes` in `record.vert` lays them out: the map and the
        // half-planes.
        const vectors = std.mem.bytesAsSlice([4]f32, host.planes.bytes);
        const map: space.Homography = .of(plane.matrix);
        const s = frame.scale;
        for (vectors[0..3], map.h) |*vector, row| vector.* = .{ row[0], row[1], row[2], 0 };
        for (vectors[3..][0..plane.half_planes.len], plane.half_planes) |*vector, half| vector.* = .{ half.a, half.b, half.c * s, 0 };
        half_planes = @intCast(plane.half_planes.len);
    }

    try host.begin();
    host.transition(host.target.handle, .undefined, .color_target);

    const background = frame.background;
    const alpha = @as(f32, background.a) / 255;
    const attachment: vk.VkRenderingAttachmentInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
        .imageView = host.target.view,
        .imageLayout = vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        .loadOp = vk.VK_ATTACHMENT_LOAD_OP_CLEAR,
        .storeOp = vk.VK_ATTACHMENT_STORE_OP_STORE,
        .clearValue = .{ .color = .{ .float32 = .{
            @as(f32, background.r) / 255 * alpha,
            @as(f32, background.g) / 255 * alpha,
            @as(f32, background.b) / 255 * alpha,
            alpha,
        } } },
    };
    const area: vk.VkRect2D = .{ .extent = .{ .width = width, .height = height } };
    const rendering: vk.VkRenderingInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_RENDERING_INFO,
        .renderArea = area,
        .layerCount = 1,
        .colorAttachmentCount = 1,
        .pColorAttachments = &attachment,
    };
    vk.vkCmdBeginRendering(host.commands, &rendering);
    if (count != 0) {
        const pipeline = if (frame.draws_passes) program.passes else if (frame.plane != null) program.projective else program.pipeline;
        vk.vkCmdBindPipeline(host.commands, vk.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
        const viewport: vk.VkViewport = .{ .width = @floatFromInt(width), .height = @floatFromInt(height), .maxDepth = 1 };
        vk.vkCmdSetViewport(host.commands, 0, 1, &viewport);
        vk.vkCmdSetScissor(host.commands, 0, 1, &area);
        const set = switch (frame.source) {
            .a8 => &host.descriptor_set,
            .rgba8 => &host.color_set,
        };
        vk.vkCmdBindDescriptorSets(host.commands, vk.VK_PIPELINE_BIND_POINT_GRAPHICS, host.pipeline_layout, 0, 1, set, 0, null);
        const offset: vk.VkDeviceSize = 0;
        vk.vkCmdBindVertexBuffers(host.commands, 0, 1, &host.records.handle, &offset);
        const constants: Constants = .{
            .viewport = .{ @as(f32, @floatFromInt(width)) / frame.scale, @as(f32, @floatFromInt(height)) / frame.scale },
            .offset = .{ frame.offset.x, frame.offset.y },
            .scale = frame.scale,
            .opacity = frame.opacity,
            .half_planes = half_planes,
        };
        vk.vkCmdPushConstants(host.commands, host.pipeline_layout, vk.VK_SHADER_STAGE_VERTEX_BIT, 0, @sizeOf(Constants), &constants);
        vk.vkCmdDraw(host.commands, 4, @intCast(count), 0, 0);
    }
    vk.vkCmdEndRendering(host.commands);

    host.transition(host.target.handle, .color_target, .copy_source);
    const region: vk.VkBufferImageCopy = .{
        .imageSubresource = .{ .aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 },
        .imageExtent = .{ .width = width, .height = height, .depth = 1 },
    };
    vk.vkCmdCopyImageToBuffer(host.commands, host.target.handle, vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, host.readback.handle, 1, &region);
    try host.submit();
    try host.expectNoReports();

    @memcpy(pixels, host.readback.bytes);
}

fn createInstance(host: *Host) Error!void {
    const application: vk.VkApplicationInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .apiVersion = vk.VK_API_VERSION_1_3,
    };
    const layers = [_][*c]const u8{"VK_LAYER_KHRONOS_validation"};
    const extensions = [_][*c]const u8{vk.VK_EXT_DEBUG_UTILS_EXTENSION_NAME};
    const instance_info: vk.VkInstanceCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &application,
        .enabledLayerCount = layers.len,
        .ppEnabledLayerNames = &layers,
        .enabledExtensionCount = extensions.len,
        .ppEnabledExtensionNames = &extensions,
    };
    switch (vk.vkCreateInstance(&instance_info, null, &host.instance)) {
        vk.VK_SUCCESS => {},
        vk.VK_ERROR_LAYER_NOT_PRESENT => return error.ValidationLayerMissing,
        else => |result| return check(result),
    }

    // The loader does not export the functions of an extension.
    const create: vk.PFN_vkCreateDebugUtilsMessengerEXT = @ptrCast(vk.vkGetInstanceProcAddr(host.instance, "vkCreateDebugUtilsMessengerEXT"));
    host.destroy_messenger = @ptrCast(vk.vkGetInstanceProcAddr(host.instance, "vkDestroyDebugUtilsMessengerEXT"));
    const messenger_info: vk.VkDebugUtilsMessengerCreateInfoEXT = .{
        .sType = vk.VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
        .messageSeverity = vk.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | vk.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
        .messageType = vk.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT,
        .pfnUserCallback = &report,
        .pUserData = host.reports,
    };
    const create_messenger = create orelse return error.VulkanFailed;
    try check(create_messenger(host.instance, &messenger_info, null, &host.messenger));
}

fn report(
    severity: vk.VkDebugUtilsMessageSeverityFlagBitsEXT,
    types: vk.VkDebugUtilsMessageTypeFlagsEXT,
    data: [*c]const vk.VkDebugUtilsMessengerCallbackDataEXT,
    user_data: ?*anyopaque,
) callconv(.c) vk.VkBool32 {
    _ = severity;
    _ = types;
    const reports: *Reports = @ptrCast(@alignCast(user_data));
    reports.count += 1;
    log.err("{s}", .{std.mem.span(data.*.pMessage)});
    return vk.VK_FALSE;
}

fn expectNoReports(host: *Host) error{ValidationFailed}!void {
    if (host.reports.count != 0) return error.ValidationFailed;
}

fn createDevice(host: *Host) Error!void {
    var count: u32 = 0;
    try check(vk.vkEnumeratePhysicalDevices(host.instance, &count, null));
    const devices = try host.gpa.alloc(vk.VkPhysicalDevice, count);
    defer host.gpa.free(devices);
    try check(vk.vkEnumeratePhysicalDevices(host.instance, &count, devices.ptr));

    const physical_device, const family: u32 = found: for (devices[0..count]) |candidate| {
        var families: [32]vk.VkQueueFamilyProperties = undefined;
        var family_count: u32 = families.len;
        vk.vkGetPhysicalDeviceQueueFamilyProperties(candidate, &family_count, &families);
        for (families[0..family_count], 0..) |properties, index| {
            if (properties.queueFlags & vk.VK_QUEUE_GRAPHICS_BIT != 0) break :found .{ candidate, @intCast(index) };
        }
    } else return error.NoGraphicsDevice;

    var properties: vk.VkPhysicalDeviceProperties = .{};
    vk.vkGetPhysicalDeviceProperties(physical_device, &properties);
    host.device_name = properties.deviceName;
    vk.vkGetPhysicalDeviceMemoryProperties(physical_device, &host.memory_properties);

    // The fragment shader ends the invocation of a pixel outside a
    // half-plane.
    var features: vk.VkPhysicalDeviceVulkan13Features = .{
        .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
        .dynamicRendering = vk.VK_TRUE,
        .shaderTerminateInvocation = vk.VK_TRUE,
    };
    const priority: f32 = 1;
    const queue_info: vk.VkDeviceQueueCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = family,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    const device_info: vk.VkDeviceCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = &features,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queue_info,
    };
    try check(vk.vkCreateDevice(physical_device, &device_info, null, &host.device));
    vk.vkGetDeviceQueue(host.device, family, 0, &host.queue);

    const pool_info: vk.VkCommandPoolCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = vk.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
        .queueFamilyIndex = family,
    };
    try check(vk.vkCreateCommandPool(host.device, &pool_info, null, &host.command_pool));
}

fn createCommands(host: *Host) Error!void {
    const commands_info: vk.VkCommandBufferAllocateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = host.command_pool,
        .level = vk.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    try check(vk.vkAllocateCommandBuffers(host.device, &commands_info, &host.commands));
    const fence_info: vk.VkFenceCreateInfo = .{ .sType = vk.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    try check(vk.vkCreateFence(host.device, &fence_info, null, &host.fence));
}

fn createAtlases(host: *Host) Error!void {
    const size = host.options.atlas_page_size;
    const pages = host.options.atlas_pages;
    const usage = vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    host.atlases[@backingInt(AtlasFormat.a8)] = try host.createImage(vk.VK_FORMAT_R8_UNORM, size, size, pages, usage);
    host.atlases[@backingInt(AtlasFormat.rgba8)] = try host.createImage(vk.VK_FORMAT_R8G8B8A8_UNORM, size, size, pages, usage);

    // A texel no test uploaded reads as nothing, and not as whatever the
    // memory held.
    try host.clearAtlases(.undefined);

    const filter: vk.VkFilter = switch (host.options.filter) {
        .nearest => vk.VK_FILTER_NEAREST,
        .linear => vk.VK_FILTER_LINEAR,
    };
    const sampler_info: vk.VkSamplerCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
        .magFilter = filter,
        .minFilter = filter,
        .mipmapMode = vk.VK_SAMPLER_MIPMAP_MODE_NEAREST,
        .addressModeU = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .addressModeV = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .addressModeW = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
    };
    try check(vk.vkCreateSampler(host.device, &sampler_info, null, &host.sampler));
}

/// Sets every texel of every page of both atlases to zero. `from` is what
/// the atlases were last used for.
fn clearAtlases(host: *Host, from: Use) Error!void {
    try host.begin();
    for (host.atlases) |atlas| {
        host.transition(atlas.handle, from, .copy_target);
        const nothing: vk.VkClearColorValue = .{ .float32 = @splat(0) };
        const range: vk.VkImageSubresourceRange = .{
            .aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT,
            .levelCount = 1,
            .layerCount = vk.VK_REMAINING_ARRAY_LAYERS,
        };
        vk.vkCmdClearColorImage(host.commands, atlas.handle, vk.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &nothing, 1, &range);
        host.transition(atlas.handle, .copy_target, .sampled);
    }
    try host.submit();
}

/// Points the four textures of `set` at the atlases that `atlases` names
/// by `AtlasFormat`, and its buffer at the planes.
fn writeSet(host: *Host, set: vk.VkDescriptorSet, atlases: [4]u1) void {
    var images: [4]vk.VkDescriptorImageInfo = undefined;
    var writes: [5]vk.VkWriteDescriptorSet = undefined;
    for (&images, writes[0..4], atlases, 0..) |*image, *write, atlas, index| {
        image.* = .{
            .sampler = host.sampler,
            .imageView = host.atlases[atlas].view,
            .imageLayout = vk.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        };
        write.* = .{
            .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = set,
            .dstBinding = @intCast(index),
            .descriptorCount = 1,
            .descriptorType = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .pImageInfo = image,
        };
    }
    const planes: vk.VkDescriptorBufferInfo = .{ .buffer = host.planes.handle, .range = vk.VK_WHOLE_SIZE };
    writes[4] = .{
        .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
        .dstSet = set,
        .dstBinding = 4,
        .descriptorCount = 1,
        .descriptorType = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .pBufferInfo = &planes,
    };
    vk.vkUpdateDescriptorSets(host.device, writes.len, &writes, 0, null);
}

/// Creates the descriptor set that holds the atlases and the planes, and the
/// pipeline layout every program shares. The shaders read four textures,
/// the last two only for an effect group's passes, which take the atlases
/// here, and the planes after them.
fn createLayouts(host: *Host) Error!void {
    var bindings: [5]vk.VkDescriptorSetLayoutBinding = undefined;
    for (bindings[0..4], 0..) |*binding, index| binding.* = .{
        .binding = @intCast(index),
        .descriptorType = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
        .descriptorCount = 1,
        .stageFlags = vk.VK_SHADER_STAGE_VERTEX_BIT | vk.VK_SHADER_STAGE_FRAGMENT_BIT,
    };
    bindings[4] = .{
        .binding = 4,
        .descriptorType = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .descriptorCount = 1,
        .stageFlags = vk.VK_SHADER_STAGE_VERTEX_BIT | vk.VK_SHADER_STAGE_FRAGMENT_BIT,
    };
    const set_layout_info: vk.VkDescriptorSetLayoutCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = bindings.len,
        .pBindings = &bindings,
    };
    try check(vk.vkCreateDescriptorSetLayout(host.device, &set_layout_info, null, &host.set_layout));

    const pool_sizes = [_]vk.VkDescriptorPoolSize{
        .{ .type = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .descriptorCount = 8 },
        .{ .type = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = 2 },
    };
    const pool_info: vk.VkDescriptorPoolCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = 2,
        .poolSizeCount = pool_sizes.len,
        .pPoolSizes = &pool_sizes,
    };
    try check(vk.vkCreateDescriptorPool(host.device, &pool_info, null, &host.descriptor_pool));
    const set_info: vk.VkDescriptorSetAllocateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = host.descriptor_pool,
        .descriptorSetCount = 1,
        .pSetLayouts = &host.set_layout,
    };
    try check(vk.vkAllocateDescriptorSets(host.device, &set_info, &host.descriptor_set));
    try check(vk.vkAllocateDescriptorSets(host.device, &set_info, &host.color_set));
    host.writeSet(host.descriptor_set, .{ 0, 1, 0, 1 });
    host.writeSet(host.color_set, .{ 1, 1, 1, 1 });

    const constants: vk.VkPushConstantRange = .{
        .stageFlags = vk.VK_SHADER_STAGE_VERTEX_BIT,
        .size = @sizeOf(Constants),
    };
    const layout_info: vk.VkPipelineLayoutCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = 1,
        .pSetLayouts = &host.set_layout,
        .pushConstantRangeCount = 1,
        .pPushConstantRanges = &constants,
    };
    try check(vk.vkCreatePipelineLayout(host.device, &layout_info, null, &host.pipeline_layout));
}

fn createShaderModule(host: *Host, code: []const u8) Error!vk.VkShaderModule {
    // Vulkan reads SPIR-V as words, and embedded bytes have no alignment.
    const words = try host.gpa.alloc(u32, code.len / 4);
    defer host.gpa.free(words);
    @memcpy(std.mem.sliceAsBytes(words), code[0 .. words.len * 4]);

    const info: vk.VkShaderModuleCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = words.len * 4,
        .pCode = words.ptr,
    };
    var module: vk.VkShaderModule = null;
    try check(vk.vkCreateShaderModule(host.device, &info, null, &module));
    return module;
}

/// What a pipeline draws, as the shaders' specialization constants say it.
const PipelineOptions = struct {
    /// Constant 0: whether the records go through a plane.
    is_projective: bool = false,
    /// Constant 1: whether the records are the passes of an effect group.
    draws_passes: bool = false,
};

/// Makes the program's shaders into a pipeline.
fn createPipeline(host: *Host, program: Program, shaders: Shaders, options: PipelineOptions) Error!vk.VkPipeline {
    // A boolean specialization constant is four bytes.
    const constants = [_]vk.VkBool32{
        if (options.is_projective) vk.VK_TRUE else vk.VK_FALSE,
        if (options.draws_passes) vk.VK_TRUE else vk.VK_FALSE,
    };
    const entries = [_]vk.VkSpecializationMapEntry{
        .{ .constantID = 0, .offset = 0, .size = @sizeOf(vk.VkBool32) },
        .{ .constantID = 1, .offset = @sizeOf(vk.VkBool32), .size = @sizeOf(vk.VkBool32) },
    };
    const specialization: vk.VkSpecializationInfo = .{
        .mapEntryCount = entries.len,
        .pMapEntries = &entries,
        .dataSize = @sizeOf(@TypeOf(constants)),
        .pData = &constants,
    };
    const stages = [_]vk.VkPipelineShaderStageCreateInfo{
        .{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = vk.VK_SHADER_STAGE_VERTEX_BIT,
            .module = program.vertex,
            .pName = shaders.vertex_entry,
            .pSpecializationInfo = &specialization,
        },
        .{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = vk.VK_SHADER_STAGE_FRAGMENT_BIT,
            .module = program.fragment,
            .pName = shaders.fragment_entry,
            .pSpecializationInfo = &specialization,
        },
    };

    const binding: vk.VkVertexInputBindingDescription = .{
        .binding = 0,
        .stride = @sizeOf(Record),
        .inputRate = vk.VK_VERTEX_INPUT_RATE_INSTANCE,
    };
    const attributes = [_]vk.VkVertexInputAttributeDescription{
        .{ .location = 0, .format = vk.VK_FORMAT_R32G32B32A32_SFLOAT, .offset = @offsetOf(Record, "rect") },
        .{ .location = 1, .format = vk.VK_FORMAT_R16G16B16A16_UINT, .offset = @offsetOf(Record, "a") },
        .{ .location = 2, .format = vk.VK_FORMAT_R16G16B16A16_UINT, .offset = @offsetOf(Record, "b") },
        .{ .location = 3, .format = vk.VK_FORMAT_R8G8B8A8_UNORM, .offset = @offsetOf(Record, "color") },
        .{ .location = 4, .format = vk.VK_FORMAT_R8G8B8A8_UNORM, .offset = @offsetOf(Record, "border_color") },
        .{ .location = 5, .format = vk.VK_FORMAT_R8_UINT, .offset = @offsetOf(Record, "kind") },
        .{ .location = 6, .format = vk.VK_FORMAT_R16_UINT, .offset = @offsetOf(Record, "page") },
        .{ .location = 7, .format = vk.VK_FORMAT_R8G8B8A8_UNORM, .offset = @offsetOf(Record, "end_color") },
        .{ .location = 8, .format = vk.VK_FORMAT_R8_UINT, .offset = @offsetOf(Record, "padding") },
    };
    const vertex_input: vk.VkPipelineVertexInputStateCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .vertexBindingDescriptionCount = 1,
        .pVertexBindingDescriptions = &binding,
        .vertexAttributeDescriptionCount = attributes.len,
        .pVertexAttributeDescriptions = &attributes,
    };
    const assembly: vk.VkPipelineInputAssemblyStateCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .topology = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP,
    };
    const viewport: vk.VkPipelineViewportStateCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        .viewportCount = 1,
        .scissorCount = 1,
    };
    const raster: vk.VkPipelineRasterizationStateCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .polygonMode = vk.VK_POLYGON_MODE_FILL,
        .cullMode = vk.VK_CULL_MODE_NONE,
        .lineWidth = 1,
    };
    const multisample: vk.VkPipelineMultisampleStateCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .rasterizationSamples = vk.VK_SAMPLE_COUNT_1_BIT,
    };
    const attachment: vk.VkPipelineColorBlendAttachmentState = .{
        .blendEnable = vk.VK_TRUE,
        .srcColorBlendFactor = vk.VK_BLEND_FACTOR_ONE,
        .dstColorBlendFactor = vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .colorBlendOp = vk.VK_BLEND_OP_ADD,
        .srcAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE,
        .dstAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .alphaBlendOp = vk.VK_BLEND_OP_ADD,
        .colorWriteMask = vk.VK_COLOR_COMPONENT_R_BIT | vk.VK_COLOR_COMPONENT_G_BIT | vk.VK_COLOR_COMPONENT_B_BIT | vk.VK_COLOR_COMPONENT_A_BIT,
    };
    const blend: vk.VkPipelineColorBlendStateCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .attachmentCount = 1,
        .pAttachments = &attachment,
    };
    const dynamic_states = [_]vk.VkDynamicState{ vk.VK_DYNAMIC_STATE_VIEWPORT, vk.VK_DYNAMIC_STATE_SCISSOR };
    const dynamic: vk.VkPipelineDynamicStateCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .dynamicStateCount = dynamic_states.len,
        .pDynamicStates = &dynamic_states,
    };
    const color_format: vk.VkFormat = target_format;
    const rendering: vk.VkPipelineRenderingCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
        .colorAttachmentCount = 1,
        .pColorAttachmentFormats = &color_format,
    };
    const info: vk.VkGraphicsPipelineCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .pNext = &rendering,
        .stageCount = stages.len,
        .pStages = &stages,
        .pVertexInputState = &vertex_input,
        .pInputAssemblyState = &assembly,
        .pViewportState = &viewport,
        .pRasterizationState = &raster,
        .pMultisampleState = &multisample,
        .pColorBlendState = &blend,
        .pDynamicState = &dynamic,
        .layout = host.pipeline_layout,
    };
    var pipeline: vk.VkPipeline = null;
    try check(vk.vkCreateGraphicsPipelines(host.device, null, 1, &info, null, &pipeline));
    return pipeline;
}

fn createImage(host: *Host, format: vk.VkFormat, width: u32, height: u32, layers: u32, usage: vk.VkImageUsageFlags) Error!Image {
    var image: Image = .{};
    errdefer host.destroyImage(image);

    const info: vk.VkImageCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = vk.VK_IMAGE_TYPE_2D,
        .format = format,
        .extent = .{ .width = width, .height = height, .depth = 1 },
        .mipLevels = 1,
        .arrayLayers = layers,
        .samples = vk.VK_SAMPLE_COUNT_1_BIT,
        .tiling = vk.VK_IMAGE_TILING_OPTIMAL,
        .usage = usage,
    };
    try check(vk.vkCreateImage(host.device, &info, null, &image.handle));
    var requirements: vk.VkMemoryRequirements = .{};
    vk.vkGetImageMemoryRequirements(host.device, image.handle, &requirements);
    image.memory = try host.allocateMemory(requirements, vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, 0);
    try check(vk.vkBindImageMemory(host.device, image.handle, image.memory, 0));

    const view_info: vk.VkImageViewCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image.handle,
        // The shaders declare both atlases as arrays, whatever the number
        // of pages.
        .viewType = if (usage & vk.VK_IMAGE_USAGE_SAMPLED_BIT != 0) vk.VK_IMAGE_VIEW_TYPE_2D_ARRAY else vk.VK_IMAGE_VIEW_TYPE_2D,
        .format = format,
        .subresourceRange = .{ .aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = layers },
    };
    try check(vk.vkCreateImageView(host.device, &view_info, null, &image.view));
    return image;
}

fn destroyImage(host: *Host, image: Image) void {
    vk.vkDestroyImageView(host.device, image.view, null);
    vk.vkDestroyImage(host.device, image.handle, null);
    vk.vkFreeMemory(host.device, image.memory, null);
}

/// Creates a buffer the host can read and write through `Buffer.bytes`.
fn createBuffer(host: *Host, size: u64, usage: vk.VkBufferUsageFlags) Error!Buffer {
    var buffer: Buffer = .{};
    errdefer host.destroyBuffer(buffer);

    const info: vk.VkBufferCreateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size,
        .usage = usage,
    };
    try check(vk.vkCreateBuffer(host.device, &info, null, &buffer.handle));
    var requirements: vk.VkMemoryRequirements = .{};
    vk.vkGetBufferMemoryRequirements(host.device, buffer.handle, &requirements);
    // Cached memory, as `Buffer.init` of `ffi/vk.zig` takes and says why.
    buffer.memory = try host.allocateMemory(requirements, vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, vk.VK_MEMORY_PROPERTY_HOST_CACHED_BIT);
    try check(vk.vkBindBufferMemory(host.device, buffer.handle, buffer.memory, 0));

    var mapped: ?*anyopaque = null;
    try check(vk.vkMapMemory(host.device, buffer.memory, 0, size, 0, &mapped));
    const bytes: [*]u8 = @ptrCast(mapped orelse return error.VulkanFailed);
    buffer.bytes = bytes[0..@intCast(size)];
    return buffer;
}

fn destroyBuffer(host: *Host, buffer: Buffer) void {
    vk.vkDestroyBuffer(host.device, buffer.handle, null);
    vk.vkFreeMemory(host.device, buffer.memory, null);
}

fn findMemoryType(host: *const Host, type_bits: u32, flags: vk.VkMemoryPropertyFlags) ?u32 {
    const properties = &host.memory_properties;
    return for (properties.memoryTypes[0..properties.memoryTypeCount], 0..) |memory_type, index| {
        const is_allowed = type_bits & (@as(u32, 1) << @intCast(index)) != 0;
        if (is_allowed and memory_type.propertyFlags & flags == flags) break @intCast(index);
    } else null;
}

/// Allocates memory of a type that has all of `flags`, and all of
/// `preferred` when one has both.
fn allocateMemory(host: *Host, requirements: vk.VkMemoryRequirements, flags: vk.VkMemoryPropertyFlags, preferred: vk.VkMemoryPropertyFlags) Error!vk.VkDeviceMemory {
    const bits = requirements.memoryTypeBits;
    const index = host.findMemoryType(bits, flags | preferred) orelse host.findMemoryType(bits, flags) orelse return error.VulkanFailed;

    const info: vk.VkMemoryAllocateInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = requirements.size,
        .memoryTypeIndex = index,
    };
    var memory: vk.VkDeviceMemory = null;
    try check(vk.vkAllocateMemory(host.device, &info, null, &memory));
    return memory;
}

/// Starts recording into the host's one command buffer.
fn begin(host: *Host) Error!void {
    const info: vk.VkCommandBufferBeginInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = vk.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    try check(vk.vkBeginCommandBuffer(host.commands, &info));
}

/// Runs what was recorded since `begin` and waits for it to finish.
fn submit(host: *Host) Error!void {
    try check(vk.vkEndCommandBuffer(host.commands));
    const info: vk.VkSubmitInfo = .{
        .sType = vk.VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1,
        .pCommandBuffers = &host.commands,
    };
    try check(vk.vkQueueSubmit(host.queue, 1, &info, host.fence));
    try check(vk.vkWaitForFences(host.device, 1, &host.fence, vk.VK_TRUE, std.math.maxInt(u64)));
    try check(vk.vkResetFences(host.device, 1, &host.fence));
}

/// What an image is used for next, which decides its layout and who waits
/// for whom.
const Use = enum {
    undefined,
    color_target,
    copy_source,
    copy_target,
    sampled,

    fn layout(use: Use) vk.VkImageLayout {
        return switch (use) {
            .undefined => vk.VK_IMAGE_LAYOUT_UNDEFINED,
            .color_target => vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .copy_source => vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .copy_target => vk.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .sampled => vk.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        };
    }

    fn access(use: Use) vk.VkAccessFlags {
        return switch (use) {
            .undefined => 0,
            .color_target => vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            .copy_source => vk.VK_ACCESS_TRANSFER_READ_BIT,
            .copy_target => vk.VK_ACCESS_TRANSFER_WRITE_BIT,
            .sampled => vk.VK_ACCESS_SHADER_READ_BIT,
        };
    }

    fn stage(use: Use) vk.VkPipelineStageFlags {
        return switch (use) {
            .undefined => vk.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
            .color_target => vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            .copy_source, .copy_target => vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .sampled => vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
        };
    }
};

fn transition(host: *Host, image: vk.VkImage, from: Use, to: Use) void {
    const barrier: vk.VkImageMemoryBarrier = .{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = from.access(),
        .dstAccessMask = to.access(),
        .oldLayout = from.layout(),
        .newLayout = to.layout(),
        .srcQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresourceRange = .{
            .aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT,
            .levelCount = 1,
            .layerCount = vk.VK_REMAINING_ARRAY_LAYERS,
        },
    };
    vk.vkCmdPipelineBarrier(host.commands, from.stage(), to.stage(), 0, 0, null, 0, null, 1, &barrier);
}

fn check(result: vk.VkResult) error{VulkanFailed}!void {
    if (result == vk.VK_SUCCESS) return;
    log.err("Vulkan returned {d}", .{result});
    return error.VulkanFailed;
}
