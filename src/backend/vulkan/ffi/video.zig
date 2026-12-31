//! Typed wrappers over the Vulkan calls that draw a video's picture from a
//! plane of luma and a plane of color differences, and that let FFmpeg
//! decode on the renderer's device: what `vk.Device` is made with
//! (`Decoding`), views of FFmpeg's planes (`Planes`), and a submission that
//! waits for the decoder (`Timeline`, `submit`). It follows `vk.zig`.

const std = @import("std");
const assert = std.safety.assert;
const zui = @import("zui");
const c = @import("vulkan_c");
const vk = @import("vk.zig");

const is_enabled = zui.video.has_files;
const Gpu = zui.video.Player.File.Gpu;

/// Two bytes a texel, which is what a plane of color difference pairs is.
pub const pair_format: vk.Format = @fromBackingInt(c.VK_FORMAT_R8G8_UNORM);

/// Two bytes a sample, for a plane of luma and for a plane of color
/// difference pairs of a picture deeper than 8 bits, whose samples sit in
/// the top bits of the two bytes.
pub const deep_format: vk.Format = @fromBackingInt(c.VK_FORMAT_R16_UNORM);
pub const deep_pair_format: vk.Format = @fromBackingInt(c.VK_FORMAT_R16G16_UNORM);

/// What the shaders read for one picture, as `shaders/video.vert` lays the
/// block out.
pub const Constants = extern struct {
    /// The box that cuts the picture, in device pixels, or in those of its
    /// plane: x, y, width, height.
    rect: [4]f32,
    /// The target's size in device pixels.
    target: Size,
    /// Where the curves of the rounded clips that cut the picture start in
    /// the frame's buffer of planes, or where its plane's map does.
    cuts: u32,
    how: How,
    /// How opaque the picture draws, from 0 to 1.
    alpha: f32,
    /// The part of the video that would fill `rect`: left, top, right and
    /// bottom.
    part: [4]f32,
    /// The radii of the corners the picture is cut by, in device pixels:
    /// top-left, top-right, bottom-right, bottom-left.
    radii: [4]f32,
    /// What luma, the blue difference and the red difference each add to
    /// red, green and blue, and the offset added after them. The fourth
    /// of `from_luma` and of `from_blue` are the part of the planes that
    /// the picture is, across and down.
    from_luma: [4]f32,
    from_blue: [4]f32,
    from_red: [4]f32,
    offset: [4]f32,

    pub const Size = bitpack struct(u32) { width: u16, height: u16 };

    pub const How = bitpack struct(u32) {
        /// The quarter turns clockwise that show the stored picture upright.
        turns: u2,
        /// Whether the picture is stored as red, green, blue and alpha.
        is_rgba: bool,
        /// How many curves cut the picture, or half-planes its plane.
        cuts: u29,
    };
};

comptime {
    // A device promises 128 bytes of push constants and no more.
    assert(@sizeOf(Constants) == 128);
}

/// The two planes of one picture, as the pipeline's shaders sample them.
pub const Set = struct { handle: c.VkDescriptorSet };

/// What draws one rectangle from the planes a `Set` names, with
/// premultiplied blending, as the record pipeline blends. Each of its
/// variants is made on its own.
pub const Pipeline = struct {
    layout: c.VkPipelineLayout,
    set_layout: c.VkDescriptorSetLayout,
    pool: c.VkDescriptorPool,

    pub const Options = struct {
        /// SPIR-V, which the build embeds.
        vertex: []align(4) const u8,
        fragment: []align(4) const u8,
        /// The pipeline of the records, whose sets hold the curves.
        records: *const vk.Pipeline,
        /// The format of the image the pipeline draws into.
        target_format: vk.Format,
        /// How many sets `allocateSet` can hand out at once.
        sets: u32,
        cache: ?vk.PipelineCache = null,
    };

    /// The pipeline of one path through the shaders.
    pub const Variant = struct {
        handle: c.VkPipeline,

        pub fn deinit(variant: *Variant, device: vk.Device) void {
            c.vkDestroyPipeline(device.handle, variant.handle, null);
            variant.* = undefined;
        }
    };

    pub fn init(device: vk.Device, options: Options) vk.Error!Pipeline {
        var bindings: [2]c.VkDescriptorSetLayoutBinding = undefined;
        for (&bindings, 0..) |*binding, index| binding.* = .{
            .binding = @intCast(index),
            .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .descriptorCount = 1,
            .stageFlags = c.VK_SHADER_STAGE_FRAGMENT_BIT,
        };
        const set_layout_info: c.VkDescriptorSetLayoutCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            .bindingCount = bindings.len,
            .pBindings = &bindings,
        };
        var set_layout: c.VkDescriptorSetLayout = null;
        try check(c.vkCreateDescriptorSetLayout(device.handle, &set_layout_info, null, &set_layout));
        errdefer c.vkDestroyDescriptorSetLayout(device.handle, set_layout, null);

        const push_range: c.VkPushConstantRange = .{ .stageFlags = stages, .size = @sizeOf(Constants) };
        const set_layouts = [_]c.VkDescriptorSetLayout{ set_layout, options.records.set_layout };
        const layout_info: c.VkPipelineLayoutCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .setLayoutCount = set_layouts.len,
            .pSetLayouts = &set_layouts,
            .pushConstantRangeCount = 1,
            .pPushConstantRanges = &push_range,
        };
        var layout: c.VkPipelineLayout = null;
        try check(c.vkCreatePipelineLayout(device.handle, &layout_info, null, &layout));
        errdefer c.vkDestroyPipelineLayout(device.handle, layout, null);

        const pool_size: c.VkDescriptorPoolSize = .{ .type = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .descriptorCount = 2 * options.sets };
        const pool_info: c.VkDescriptorPoolCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
            // A set goes back to the pool when its picture goes.
            .flags = c.VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT,
            .maxSets = options.sets,
            .poolSizeCount = 1,
            .pPoolSizes = &pool_size,
        };
        var pool: c.VkDescriptorPool = null;
        try check(c.vkCreateDescriptorPool(device.handle, &pool_info, null, &pool));
        errdefer c.vkDestroyDescriptorPool(device.handle, pool, null);

        return .{ .layout = layout, .set_layout = set_layout, .pool = pool };
    }

    /// The pipeline that draws a picture flat, or through the map of a plane
    /// of a 3D rendering context. `options` are those of `init`.
    pub fn initVariant(pipeline: Pipeline, device: vk.Device, options: Options, variant: vk.Pipeline.Variant) vk.Error!Variant {
        const vertex = try createShaderModule(device, options.vertex);
        defer c.vkDestroyShaderModule(device.handle, vertex, null);
        const fragment = try createShaderModule(device, options.fragment);
        defer c.vkDestroyShaderModule(device.handle, fragment, null);
        // A boolean specialization constant takes four bytes.
        const is_projective: c.VkBool32 = if (variant == .projective) c.VK_TRUE else c.VK_FALSE;
        const entry: c.VkSpecializationMapEntry = .{ .constantID = 0, .offset = 0, .size = @sizeOf(c.VkBool32) };
        const specialization: c.VkSpecializationInfo = .{ .mapEntryCount = 1, .pMapEntries = &entry, .dataSize = @sizeOf(c.VkBool32), .pData = &is_projective };
        const shader_stages = [_]c.VkPipelineShaderStageCreateInfo{
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_VERTEX_BIT, .module = vertex, .pName = "main", .pSpecializationInfo = &specialization },
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT, .module = fragment, .pName = "main", .pSpecializationInfo = &specialization },
        };
        // The vertex stage makes the rectangle's corners from the vertex
        // index, so the pipeline reads no vertex buffer.
        const vertex_input: c.VkPipelineVertexInputStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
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
            .layout = pipeline.layout,
        };
        var handle: c.VkPipeline = null;
        const cache: c.VkPipelineCache = if (options.cache) |given| given.handle else null;
        try check(c.vkCreateGraphicsPipelines(device.handle, cache, 1, &info, null, &handle));
        return .{ .handle = handle };
    }

    pub fn deinit(pipeline: *Pipeline, device: vk.Device) void {
        // Destroying the pool frees the sets.
        c.vkDestroyDescriptorPool(device.handle, pipeline.pool, null);
        c.vkDestroyPipelineLayout(device.handle, pipeline.layout, null);
        c.vkDestroyDescriptorSetLayout(device.handle, pipeline.set_layout, null);
        pipeline.* = undefined;
    }

    /// A set that names `luma` and `chroma`, each in the layout
    /// `shader_read` when a draw samples it. Fails with `OutOfMemory` when
    /// the pool has handed out `Options.sets` of them.
    pub fn allocateSet(pipeline: Pipeline, device: vk.Device, sampler: vk.Sampler, luma: vk.ImageView, chroma: vk.ImageView) vk.Error!Set {
        const set_info: c.VkDescriptorSetAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = pipeline.pool,
            .descriptorSetCount = 1,
            .pSetLayouts = &pipeline.set_layout,
        };
        var set: Set = .{ .handle = null };
        switch (c.vkAllocateDescriptorSets(device.handle, &set_info, &set.handle)) {
            c.VK_ERROR_OUT_OF_POOL_MEMORY, c.VK_ERROR_FRAGMENTED_POOL => return error.OutOfMemory,
            else => |result| try check(result),
        }
        var image_infos: [2]c.VkDescriptorImageInfo = undefined;
        var writes: [2]c.VkWriteDescriptorSet = undefined;
        for ([_]vk.ImageView{ luma, chroma }, &image_infos, &writes, 0..) |view, *image_info, *write, index| {
            image_info.* = .{
                .sampler = sampler.handle,
                .imageView = view.handle,
                .imageLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            };
            write.* = .{
                .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                .dstSet = set.handle,
                .dstBinding = @intCast(index),
                .descriptorCount = 1,
                .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                .pImageInfo = image_info,
            };
        }
        c.vkUpdateDescriptorSets(device.handle, writes.len, &writes, 0, null);
        return set;
    }

    /// Gives `set` back to the pool. The GPU must have finished every draw
    /// that read it.
    pub fn freeSet(pipeline: Pipeline, device: vk.Device, set: Set) void {
        _ = c.vkFreeDescriptorSets(device.handle, pipeline.pool, 1, &set.handle);
    }

    /// Draws with `variant` the picture whose planes `set` names as
    /// `constants` say, inside the scissor that is set. Set `planes` of
    /// `records` holds the curves and the maps. The pipeline the caller had
    /// bound is bound no more.
    pub fn draw(pipeline: Pipeline, variant: Variant, commands: vk.CommandBuffer, set: Set, records: *const vk.Pipeline, planes: u32, constants: *const Constants) void {
        c.vkCmdBindPipeline(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, variant.handle);
        const sets = [_]c.VkDescriptorSet{ set.handle, records.sets[planes] };
        c.vkCmdBindDescriptorSets(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.layout, 0, sets.len, &sets, 0, null);
        c.vkCmdPushConstants(commands.handle, pipeline.layout, stages, 0, @sizeOf(Constants), constants);
        c.vkCmdDraw(commands.handle, 4, 1, 0, 0);
    }

    /// Both stages read the push constants.
    const stages = c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT;
};

/// What a device is made with so that FFmpeg decodes on it. FFmpeg submits
/// its compute work to the renderer's queue, under the lock the renderer
/// holds for its own submissions, so a device needs no compute family
/// beside the renderer's, which an Intel GPU has not.
pub const Decoding = struct {
    /// The family that decodes, which may be the renderer's.
    decode_family: u32,
    /// The renderer's family, whose one queue FFmpeg also submits to.
    graphics_family: u32,
    extensions: [max_extensions][*:0]const u8,
    extension_count: u32,
    /// Whether the device decodes VP9, and is made with the feature.
    decodes_vp9: bool,

    /// As many as FFmpeg is told of.
    pub const max_extensions = 8;
    /// The queue families a device with decoding has queues of beside the
    /// renderer's.
    pub const max_families = 1;

    /// The two extensions decoding needs, and one for each codec, which a
    /// device may lack.
    const required = [_][*:0]const u8{ "VK_KHR_video_queue", "VK_KHR_video_decode_queue" };
    const codecs = [_][*:0]const u8{ "VK_KHR_video_decode_h264", "VK_KHR_video_decode_h265", "VK_KHR_video_decode_vp9", "VK_KHR_video_decode_av1" };

    /// Whether the Vulkan headers zui was built against know the decoding
    /// of VP9, which came later than the others and is the one codec that
    /// a device must also be asked for as a feature.
    const has_vp9 = @hasDecl(c, "VkPhysicalDeviceVideoDecodeVP9FeaturesKHR");
    const vp9_name = "VK_KHR_video_decode_vp9";

    /// The features FFmpeg's decoder uses, chained to the device's.
    pub const Features = struct {
        v11: c.VkPhysicalDeviceVulkan11Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES },
        v12: c.VkPhysicalDeviceVulkan12Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES },
        /// Nothing with headers that do not know it.
        vp9: if (has_vp9) c.VkPhysicalDeviceVideoDecodeVP9FeaturesKHR else void =
            if (has_vp9) .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VIDEO_DECODE_VP9_FEATURES_KHR } else {},
    };

    /// What `physical` can be made with for decoding, or null when the
    /// build plays no files or the device decodes nothing.
    pub fn find(physical: c.VkPhysicalDevice, graphics_family: u32) ?Decoding {
        if (!is_enabled) return null;
        var offered: [512]c.VkExtensionProperties = undefined;
        var offered_count: u32 = offered.len;
        switch (c.vkEnumerateDeviceExtensionProperties(physical, null, &offered_count, &offered)) {
            c.VK_SUCCESS, c.VK_INCOMPLETE => {},
            else => return null,
        }
        var decoding: Decoding = .{
            .decode_family = undefined,
            .graphics_family = graphics_family,
            .extensions = undefined,
            .extension_count = 0,
            .decodes_vp9 = false,
        };
        for (required) |name| {
            if (!isOffered(offered[0..offered_count], name)) return null;
            decoding.extensions[decoding.extension_count] = name;
            decoding.extension_count += 1;
        }
        var features: Features = .{};
        var features13: c.VkPhysicalDeviceVulkan13Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES, .pNext = &features.v12 };
        features.v12.pNext = &features.v11;
        const offers_vp9 = has_vp9 and isOffered(offered[0..offered_count], vp9_name);
        if (has_vp9 and offers_vp9) features.v11.pNext = &features.vp9;
        var features2: c.VkPhysicalDeviceFeatures2 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &features13 };
        c.vkGetPhysicalDeviceFeatures2(physical, &features2);
        if (features.v11.samplerYcbcrConversion == c.VK_FALSE or features.v12.timelineSemaphore == c.VK_FALSE or features13.synchronization2 == c.VK_FALSE) return null;
        decoding.decodes_vp9 = if (has_vp9) offers_vp9 and features.vp9.videoDecodeVP9 != c.VK_FALSE else false;

        for (codecs) |name| {
            if (!isOffered(offered[0..offered_count], name)) continue;
            if (std.mem.orderZ(u8, name, vp9_name) == .eq and !decoding.decodes_vp9) continue;
            decoding.extensions[decoding.extension_count] = name;
            decoding.extension_count += 1;
        }
        if (decoding.extension_count == required.len) return null;

        var families: [32]c.VkQueueFamilyProperties = undefined;
        var family_count: u32 = families.len;
        c.vkGetPhysicalDeviceQueueFamilyProperties(physical, &family_count, &families);
        // FFmpeg asks the renderer's family for compute and for copies.
        if (graphics_family >= family_count or (families[graphics_family].queueFlags & c.VK_QUEUE_COMPUTE_BIT) == 0) return null;
        for (families[0..family_count], 0..) |family, index| {
            if (family.queueCount == 0 or (family.queueFlags & c.VK_QUEUE_VIDEO_DECODE_BIT_KHR) == 0) continue;
            decoding.decode_family = @intCast(index);
            return decoding;
        }
        return null;
    }

    fn isOffered(offered: []const c.VkExtensionProperties, name: [*:0]const u8) bool {
        for (offered) |*extension| {
            if (std.mem.eql(u8, std.mem.sliceTo(&extension.extensionName, 0), std.mem.span(name))) return true;
        }
        return false;
    }

    /// Adds to what a device is created with: the extensions, one queue
    /// of the family that decodes when that is not the renderer's, and the
    /// features, which it chains after `features13`.
    pub fn addTo(
        decoding: *const Decoding,
        extensions: [][*c]const u8,
        extension_count: *u32,
        queues: []c.VkDeviceQueueCreateInfo,
        queue_count: *u32,
        priority: *const f32,
        features: *Features,
        features13: *c.VkPhysicalDeviceVulkan13Features,
    ) void {
        for (decoding.extensions[0..decoding.extension_count]) |name| {
            extensions[extension_count.*] = name;
            extension_count.* += 1;
        }
        if (decoding.decode_family != decoding.graphics_family) {
            queues[queue_count.*] = .{
                .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                .queueFamilyIndex = decoding.decode_family,
                .queueCount = 1,
                .pQueuePriorities = priority,
            };
            queue_count.* += 1;
        }
        // FFmpeg's decoder makes a conversion for the views of its images,
        // orders its work by timeline semaphores, and submits and moves
        // images between layouts with the calls of synchronization2.
        features.v11.samplerYcbcrConversion = c.VK_TRUE;
        features.v12.timelineSemaphore = c.VK_TRUE;
        features13.synchronization2 = c.VK_TRUE;
        features.v12.pNext = &features.v11;
        features.v11.pNext = features13.pNext;
        features13.pNext = &features.v12;
        if (has_vp9 and decoding.decodes_vp9) {
            features.vp9.videoDecodeVP9 = c.VK_TRUE;
            features.vp9.pNext = features.v11.pNext;
            features.v11.pNext = &features.vp9;
        }
    }

    /// Whether the device is made with `extension`, such as
    /// `VK_KHR_video_decode_h265`, and so decodes that codec.
    pub fn has(decoding: *const Decoding, extension: [*:0]const u8) bool {
        for (decoding.extensions[0..decoding.extension_count]) |name| {
            if (std.mem.orderZ(u8, name, extension) == .eq) return true;
        }
        return false;
    }

    /// The device as FFmpeg takes one that another program made.
    /// `queue_lock` is the lock the renderer holds while it submits to
    /// its queue, which FFmpeg then takes around each submission of its
    /// own, and which outlives every player.
    pub fn gpu(decoding: *const Decoding, instance: vk.Instance, device: vk.Device, queue_lock: *std.Io.Mutex) Gpu {
        comptime assert(max_extensions == Gpu.max_extensions);
        var shared: Gpu = .{
            .instance = @fromBackingInt(@intFromPtr(instance.handle)),
            .physical_device = @fromBackingInt(@intFromPtr(device.physical)),
            .logical_device = @fromBackingInt(@intFromPtr(device.handle)),
            .get_instance_proc_addr = @ptrCast(&c.vkGetInstanceProcAddr),
            .queue_lock = queue_lock,
        };
        @memcpy(shared.extensions[0..decoding.extension_count], decoding.extensions[0..decoding.extension_count]);
        shared.extension_count = decoding.extension_count;
        // The renderer's queue also computes and copies, which FFmpeg asks
        // a family for by the name of transfer, and an image FFmpeg makes
        // is shared among the families it was told of, so the renderer
        // reads it.
        const decodes_here = decoding.decode_family == decoding.graphics_family;
        shared.families[0] = .{ .index = decoding.graphics_family, .count = 1, .flags = .{ .graphics = true, .compute = true, .transfer = true, .video_decode = decodes_here } };
        shared.family_count = 1;
        if (!decodes_here) {
            shared.families[1] = .{ .index = decoding.decode_family, .count = 1, .flags = .{ .video_decode = true } };
            shared.family_count = 2;
        }
        return shared;
    }
};

/// Whether a validation message, by its rule, is about a call of FFmpeg's
/// decoder: FFmpeg makes its images sampled, with a view per plane, which
/// the driver does not list for the codec's formats, so the layer reports
/// each image though the driver makes it and decodes into it.
pub fn isDecoderMessage(rule: ?[*:0]const u8) bool {
    if (!is_enabled) return false;
    const name = std.mem.span(rule orelse return false);
    return std.mem.eql(u8, name, "VUID-VkImageCreateInfo-pNext-06811");
}

/// Views of the two planes of an image that FFmpeg's decoder made, which
/// has luma in one plane and pairs of color differences in the other.
pub const Planes = struct {
    luma: vk.ImageView,
    chroma: vk.ImageView,

    /// `image` is a `VkImage` of `device`, as the number FFmpeg gives,
    /// whose samples are two bytes each when `is_deep` and one otherwise.
    pub fn init(device: vk.Device, image: u64, is_deep: bool) vk.Error!Planes {
        const handle: c.VkImage = @ptrFromInt(@as(usize, @intCast(image)));
        var views: [2]c.VkImageView = .{ null, null };
        errdefer for (views) |view| if (view != null) c.vkDestroyImageView(device.handle, view, null);
        const formats: [2]c.VkFormat = if (is_deep)
            .{ c.VK_FORMAT_R16_UNORM, c.VK_FORMAT_R16G16_UNORM }
        else
            .{ c.VK_FORMAT_R8_UNORM, c.VK_FORMAT_R8G8_UNORM };
        const aspects = [2]c.VkImageAspectFlags{ c.VK_IMAGE_ASPECT_PLANE_0_BIT, c.VK_IMAGE_ASPECT_PLANE_1_BIT };
        for (&views, formats, aspects) |*view, format, aspect| {
            // The image is also what the decoder writes and reads, which a
            // view in the format of one plane cannot be used for.
            const usage: c.VkImageViewUsageCreateInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_USAGE_CREATE_INFO,
                .usage = c.VK_IMAGE_USAGE_SAMPLED_BIT,
            };
            const info: c.VkImageViewCreateInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
                .pNext = &usage,
                .image = handle,
                .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
                .format = format,
                .subresourceRange = .{ .aspectMask = aspect, .levelCount = 1, .layerCount = 1 },
            };
            try check(c.vkCreateImageView(device.handle, &info, null, view));
        }
        return .{ .luma = .{ .handle = views[0], .image = handle }, .chroma = .{ .handle = views[1], .image = handle } };
    }

    pub fn deinit(planes: *Planes, device: vk.Device) void {
        c.vkDestroyImageView(device.handle, planes.luma.handle, null);
        c.vkDestroyImageView(device.handle, planes.chroma.handle, null);
        planes.* = undefined;
    }
};

/// The layout a shader samples an image in, and how it then uses it, as
/// the numbers FFmpeg keeps of an image's state.
pub const sampled_layout: u32 = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
pub const sampled_access: u64 = c.VK_ACCESS_2_SHADER_READ_BIT;

/// Records the move of FFmpeg's `image` from `layout`, the one its decoder
/// left it in, to the layout a shader samples it in. The submission waits
/// for the decoder by the image's semaphore, so the move waits for no
/// stage of its own.
pub fn makeSampled(commands: vk.CommandBuffer, image: u64, layout: u32) void {
    const barrier: c.VkImageMemoryBarrier = .{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = 0,
        .dstAccessMask = c.VK_ACCESS_SHADER_READ_BIT,
        .oldLayout = layout,
        .newLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
        .image = @ptrFromInt(@as(usize, @intCast(image))),
        .subresourceRange = .{
            .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
            .levelCount = 1,
            .layerCount = c.VK_REMAINING_ARRAY_LAYERS,
        },
    };
    c.vkCmdPipelineBarrier(commands.handle, c.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, c.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0, 0, null, 0, null, 1, &barrier);
}

/// A timeline semaphore of FFmpeg's that a submission waits for at one
/// value and signals to the next.
pub const Timeline = struct {
    /// The `VkSemaphore`, as the number FFmpeg gives.
    semaphore: u64,
    wait: u64,
    signal: u64,
};

/// The most images of FFmpeg's one submission reads.
pub const max_timelines = 16;

/// Submits `commands`, after those of `options.first`, as `vk.Device.submit`
/// does, and has them also wait for each of `timelines` before a fragment
/// shader runs, and signal each when they have finished.
pub fn submit(device: vk.Device, commands: vk.CommandBuffer, options: vk.Device.Submit, timelines: []const Timeline) vk.Error!void {
    assert(timelines.len <= max_timelines);
    var waits: [max_timelines + 1]c.VkSemaphore = undefined;
    var wait_values: [max_timelines + 1]u64 = undefined;
    var wait_stages: [max_timelines + 1]c.VkPipelineStageFlags = undefined;
    var signals: [max_timelines + 1]c.VkSemaphore = undefined;
    var signal_values: [max_timelines + 1]u64 = undefined;
    var wait_count: u32 = 0;
    var signal_count: u32 = 0;
    // A semaphore that is no timeline ignores its value.
    if (options.wait) |semaphore| {
        waits[0] = semaphore.handle;
        wait_values[0] = 0;
        wait_stages[0] = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | c.VK_PIPELINE_STAGE_TRANSFER_BIT;
        wait_count = 1;
    }
    if (options.signal) |semaphore| {
        signals[0] = semaphore.handle;
        signal_values[0] = 0;
        signal_count = 1;
    }
    for (timelines) |timeline| {
        const handle: c.VkSemaphore = @ptrFromInt(@as(usize, @intCast(timeline.semaphore)));
        waits[wait_count] = handle;
        wait_values[wait_count] = timeline.wait;
        wait_stages[wait_count] = c.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
        wait_count += 1;
        signals[signal_count] = handle;
        signal_values[signal_count] = timeline.signal;
        signal_count += 1;
    }
    const values: c.VkTimelineSemaphoreSubmitInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_TIMELINE_SEMAPHORE_SUBMIT_INFO,
        .waitSemaphoreValueCount = wait_count,
        .pWaitSemaphoreValues = &wait_values,
        .signalSemaphoreValueCount = signal_count,
        .pSignalSemaphoreValues = &signal_values,
    };
    const buffers = [2]c.VkCommandBuffer{ if (options.first) |first| first.handle else commands.handle, commands.handle };
    const info: c.VkSubmitInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .pNext = &values,
        .waitSemaphoreCount = wait_count,
        .pWaitSemaphores = &waits,
        .pWaitDstStageMask = &wait_stages,
        .commandBufferCount = if (options.first != null) 2 else 1,
        .pCommandBuffers = &buffers,
        .signalSemaphoreCount = signal_count,
        .pSignalSemaphores = &signals,
    };
    try check(c.vkQueueSubmit(device.queue, 1, &info, options.fence.handle));
}

fn createShaderModule(device: vk.Device, code: []align(4) const u8) vk.Error!c.VkShaderModule {
    const info: c.VkShaderModuleCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = code.len,
        .pCode = @ptrCast(code.ptr),
    };
    var module: c.VkShaderModule = null;
    try check(c.vkCreateShaderModule(device.handle, &info, null, &module));
    return module;
}

fn check(result: c.VkResult) vk.Error!void {
    switch (result) {
        c.VK_SUCCESS => {},
        c.VK_ERROR_OUT_OF_HOST_MEMORY => return error.OutOfMemory,
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY => return error.OutOfDeviceMemory,
        c.VK_ERROR_DEVICE_LOST => return error.DeviceLost,
        else => return error.Unexpected,
    }
}
