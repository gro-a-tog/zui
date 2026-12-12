//! Typed wrappers over the Vulkan calls that draw a video's picture, which
//! `vk.zig` beside it has none of: a pipeline that samples a plane of luma
//! and a plane of color differences, the descriptor set that names the two
//! planes of one picture, and the draw of one rectangle.
//!
//! It follows `vk.zig`: each wrapper takes Zig values, fills the C
//! structure, and turns a `VkResult` into `vk.Error`, and a type that owns
//! device objects takes the device on each call.

const std = @import("std");
const assert = std.debug.assert;
const c = @import("vulkan_c");
const vk = @import("vk.zig");

/// Two bytes a texel, which is what a plane of color difference pairs is.
pub const pair_format: vk.Format = @fromBackingInt(c.VK_FORMAT_R8G8_UNORM);

/// What the shaders read for one picture, as `shaders/video.vert` lays the
/// block out.
pub const Constants = extern struct {
    /// Where the picture draws, in device pixels: x, y, width, height.
    rect: [4]f32,
    /// The target's size in device pixels.
    target: [2]f32,
    /// The quarter turns clockwise that show the stored picture upright.
    turns: f32,
    /// How opaque the picture draws, from 0 to 1.
    alpha: f32,
    /// The part of the video the rectangle shows: left, top, right and
    /// bottom, each from 0 to 1.
    part: [4]f32,
    /// The radii of the corners the picture is cut by, in device pixels:
    /// top-left, top-right, bottom-right, bottom-left.
    radii: [4]f32,
    /// What luma, the blue difference and the red difference each add to
    /// red, green and blue, and the offset added after them.
    from_luma: [4]f32,
    from_blue: [4]f32,
    from_red: [4]f32,
    offset: [4]f32,
};

comptime {
    // A device promises 128 bytes of push constants and no more.
    assert(@sizeOf(Constants) == 128);
}

/// The two planes of one picture, as the pipeline's shaders sample them.
pub const Set = struct { handle: c.VkDescriptorSet };

/// A pipeline that draws one rectangle from the planes a `Set` names, with
/// premultiplied blending, as the record pipeline blends.
pub const Pipeline = struct {
    handle: c.VkPipeline,
    layout: c.VkPipelineLayout,
    set_layout: c.VkDescriptorSetLayout,
    pool: c.VkDescriptorPool,

    pub const Options = struct {
        /// SPIR-V, which the build embeds.
        vertex: []align(4) const u8,
        fragment: []align(4) const u8,
        /// The format of the image the pipeline draws into.
        target_format: vk.Format,
        /// How many sets `allocateSet` can hand out at once.
        sets: u32,
        cache: ?vk.PipelineCache = null,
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

        const vertex = try createShaderModule(device, options.vertex);
        defer c.vkDestroyShaderModule(device.handle, vertex, null);
        const fragment = try createShaderModule(device, options.fragment);
        defer c.vkDestroyShaderModule(device.handle, fragment, null);
        const shader_stages = [_]c.VkPipelineShaderStageCreateInfo{
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_VERTEX_BIT, .module = vertex, .pName = "main" },
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT, .module = fragment, .pName = "main" },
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
            .layout = layout,
        };
        var handle: c.VkPipeline = null;
        const cache: c.VkPipelineCache = if (options.cache) |given| given.handle else null;
        try check(c.vkCreateGraphicsPipelines(device.handle, cache, 1, &info, null, &handle));
        return .{ .handle = handle, .layout = layout, .set_layout = set_layout, .pool = pool };
    }

    pub fn deinit(pipeline: *Pipeline, device: vk.Device) void {
        c.vkDestroyPipeline(device.handle, pipeline.handle, null);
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

    /// Draws the picture whose planes `set` names as `constants` say, inside
    /// the scissor that is set. The pipeline the caller had bound is bound
    /// no more.
    pub fn draw(pipeline: Pipeline, commands: vk.CommandBuffer, set: Set, constants: *const Constants) void {
        c.vkCmdBindPipeline(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.handle);
        c.vkCmdBindDescriptorSets(commands.handle, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.layout, 0, 1, &set.handle, 0, null);
        c.vkCmdPushConstants(commands.handle, pipeline.layout, stages, 0, @sizeOf(Constants), constants);
        c.vkCmdDraw(commands.handle, 4, 1, 0, 0);
    }

    /// Both stages read the push constants.
    const stages = c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT;
};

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
