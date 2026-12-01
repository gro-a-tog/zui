//! The Vulkan renderer. It draws a `scene.Scene` as instanced rectangles,
//! into a window's swapchain or into an image of its own that a test reads
//! back.
//!
//! One draw copies the scene's atlas uploads into two array textures, clears
//! the target, and then draws each item in order: its placement becomes the
//! scissor and the push constants, and one call draws a four-vertex strip
//! for each record of the item. Colors are sRGB bytes blended as they are,
//! premultiplied, on a `UNORM` target.
//!
//! The records stay in a mapped instance buffer from one draw to the next,
//! one run of the buffer for each segment, as `scene.Segment` invites. A draw
//! copies a segment again only when its `generation` or its length differs
//! from the copy, so a frame where nothing changed copies nothing.
//!
//! `shaders/record.vert` and `shaders/record.frag` turn a record into
//! pixels, and say how. Two of their rules shape this file. The fragment
//! stage measures in device pixels from the target's top-left corner, so the
//! viewport covers the whole target and a record lands at its rectangle
//! times the scene's scale. And a quad draws half a device pixel past its
//! rectangle, where its edge is antialiased, so the scissor is what keeps a
//! placement's clip.
//!
//! Two frames are in flight, so the CPU records one while the GPU draws the
//! other. Each has its own command buffer and buffers, and its own copy of
//! the segments, which a draw may write only once the GPU has finished with
//! that frame. Everything keeps its capacity, so a steady frame allocates
//! nothing.
//!
//! The instance and the device are not the renderer's. A `Context` holds
//! them for every renderer of an app, and `Context.zig` says why one per
//! renderer fails.
//!
//! Raw Vulkan stays in `ffi/`. This file is the policy over it. Its shape,
//! a file that is a struct with `init` and `deinit`, follows
//! std/heap/ArenaAllocator.zig, and its buffers grow as std/array_list.zig
//! grows a list.

const Renderer = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const zui = @import("zui");
const geometry = zui.geometry;
const scene = zui.scene;
const vk = @import("ffi/vk.zig");
pub const Context = @import("Context.zig");

const log = std.log.scoped(.vulkan);

gpa: Allocator,
/// Where the instance and the device come from.
context: *Context,
/// The window's surface, or null when headless.
surface: ?vk.Surface,
/// The context's device.
device: vk.Device,
pool: vk.CommandPool,
setup: Setup,
sampler: vk.Sampler,
/// The `a8` and the `rgba8` atlas, in the order of `scene.AtlasFormat`.
atlases: [atlas_count]vk.Image,
pipeline: vk.Pipeline,
target: Target,
frames: [frame_count]Frame,
/// The frame the next draw records.
next_frame: usize,
/// Counts draws, so that a slot can say which draw last looked at it.
draws: u32 = 0,
/// What the last draw did.
stats: Stats = .{},

/// What one draw did, for a test or a benchmark to read.
pub const Stats = struct {
    /// The records the draw copied to memory the GPU reads. A segment that
    /// changed is copied by the next draw into each frame in flight, so
    /// twice in all.
    records_uploaded: usize = 0,
};

const frame_count = 2;
const atlas_count = @typeInfo(scene.AtlasFormat).@"enum".field_names.len;

const vertex_shader: [@embedFile("record.vert.spv").len]u8 align(4) = @embedFile("record.vert.spv").*;
const fragment_shader: [@embedFile("record.frag.spv").len]u8 align(4) = @embedFile("record.frag.spv").*;

/// How the fields of a `scene.Record` reach the vertex shader.
const attributes = [_]vk.Pipeline.Attribute{
    .{ .location = 0, .format = .r32g32b32a32_sfloat, .offset = @offsetOf(scene.Record, "rect") },
    .{ .location = 1, .format = .r16g16b16a16_uint, .offset = @offsetOf(scene.Record, "a") },
    .{ .location = 2, .format = .r16g16b16a16_uint, .offset = @offsetOf(scene.Record, "b") },
    .{ .location = 3, .format = .r8g8b8a8_unorm, .offset = @offsetOf(scene.Record, "color") },
    .{ .location = 4, .format = .r8g8b8a8_unorm, .offset = @offsetOf(scene.Record, "border_color") },
    .{ .location = 5, .format = .r8_uint, .offset = @offsetOf(scene.Record, "kind") },
    .{ .location = 6, .format = .r16_uint, .offset = @offsetOf(scene.Record, "page") },
    .{ .location = 7, .format = .r8g8b8a8_unorm, .offset = @offsetOf(scene.Record, "end_color") },
};

/// What the vertex stage reads for one draw item, laid out as the `Frame`
/// block of `shaders/record.vert`.
const PushConstants = extern struct {
    /// The target's size in logical pixels.
    viewport: geometry.Size,
    /// Added to every record's rectangle.
    offset: geometry.Point,
    /// Device pixels for each logical pixel.
    scale: f32,
    /// Multiplies the alpha of every record.
    opacity: f32,
    padding: [2]f32 = @splat(0),
};

comptime {
    assert(@sizeOf(PushConstants) == 32);
    assert(@offsetOf(scene.Record, "b") == 24);
    assert(@offsetOf(scene.Record, "border_color") == 36);
    zui.backend.checkRenderer(Renderer);
}

/// One command buffer for work outside a frame, which its caller waits for.
const Setup = struct {
    commands: vk.CommandBuffer,
    finished: vk.Fence,

    fn init(device: vk.Device, pool: vk.CommandPool) !Setup {
        const commands = try pool.allocate(device);
        return .{ .commands = commands, .finished = try device.createFence() };
    }

    fn deinit(setup: *Setup, device: vk.Device) void {
        device.destroyFence(setup.finished);
        setup.* = undefined;
    }

    fn begin(setup: Setup) !vk.CommandBuffer {
        try setup.commands.begin();
        return setup.commands;
    }

    /// Submits what was recorded since `begin` and blocks until the GPU has
    /// finished it.
    fn finish(setup: Setup, device: vk.Device) !void {
        try setup.commands.end();
        try device.resetFence(setup.finished);
        try device.submit(setup.commands, .{ .fence = setup.finished });
        try device.waitForFence(setup.finished);
    }
};

/// What one frame owns while the GPU may still be reading it.
const Frame = struct {
    commands: vk.CommandBuffer,
    /// Signaled when the GPU has finished the frame.
    finished: vk.Fence,
    /// Signaled when the swapchain image the frame draws into may be written.
    acquired: vk.Semaphore,
    /// The records of every segment the frame holds a copy of, each in a run
    /// of its own that `slots` says.
    instances: vk.Buffer,
    /// Where each segment's copy is in `instances`, by the segment's index.
    slots: std.ArrayList(Slot) = .empty,
    /// The records `instances` holds runs for. Past it the buffer is free.
    used: u32 = 0,
    /// Atlas texels on their way to the textures.
    staging: vk.Buffer,

    /// The copy of one segment.
    const Slot = struct {
        /// The run of `instances` the copy occupies, in records.
        first: u32 = 0,
        capacity: u32 = 0,
        /// What the segment held when it was copied.
        len: u32 = 0,
        generation: u32 = 0,
        is_copied: bool = false,
        /// The draw that last looked at the slot, so that a segment with
        /// many items is looked at once.
        draw: u32 = 0,
    };

    const initial_record_capacity = 1024;
    const initial_staging_capacity = 64 * 1024;

    fn init(device: vk.Device, pool: vk.CommandPool) !Frame {
        const commands = try pool.allocate(device);
        const finished = try device.createFence();
        errdefer device.destroyFence(finished);
        const acquired = try device.createSemaphore();
        errdefer device.destroySemaphore(acquired);
        var instances: vk.Buffer = try .init(device, initial_record_capacity * @sizeOf(scene.Record), .vertex);
        errdefer instances.deinit(device);
        const staging: vk.Buffer = try .init(device, initial_staging_capacity, .transfer_source);
        return .{
            .commands = commands,
            .finished = finished,
            .acquired = acquired,
            .instances = instances,
            .staging = staging,
        };
    }

    fn deinit(frame: *Frame, gpa: Allocator, device: vk.Device) void {
        frame.slots.deinit(gpa);
        frame.staging.deinit(device);
        frame.instances.deinit(device);
        device.destroySemaphore(frame.acquired);
        device.destroyFence(frame.finished);
        frame.* = undefined;
    }
};

/// Replaces `buffer` with a larger one when it holds fewer than `size` bytes.
/// The old contents are not kept. The GPU must have finished with the buffer.
fn ensureCapacity(buffer: *vk.Buffer, device: vk.Device, size: usize, usage: vk.Buffer.Usage) !void {
    if (buffer.bytes.len >= size) return;
    const larger: vk.Buffer = try .init(device, std.ArrayList(u8).growCapacity(size), usage);
    buffer.deinit(device);
    buffer.* = larger;
}

/// An image of the renderer's own to draw into, and where to read it back.
const Headless = struct {
    image: vk.Image,
    readback: vk.Buffer,
    size: [2]u32,

    const format: vk.Format = .r8g8b8a8_unorm;
    const bytes_per_pixel = 4;

    /// The image starts transparent and readable, so `readPixels` is valid
    /// before the first draw.
    fn init(device: vk.Device, setup: Setup, requested: [2]u32) !Headless {
        // Vulkan has no image without pixels.
        const size: [2]u32 = .{ @max(requested[0], 1), @max(requested[1], 1) };
        var image: vk.Image = try .init(device, .{
            .format = format,
            .size = size,
            .usage = .{ .color_attachment = true, .transfer_source = true, .transfer_destination = true },
        });
        errdefer image.deinit(device);
        var readback: vk.Buffer = try .init(device, @as(usize, size[0]) * size[1] * bytes_per_pixel, .transfer_destination);
        errdefer readback.deinit(device);

        const commands = try setup.begin();
        commands.transition(image.view, .undefined, .transfer_destination);
        commands.clear(image.view, @splat(0));
        commands.transition(image.view, .transfer_destination, .transfer_source);
        try setup.finish(device);
        return .{ .image = image, .readback = readback, .size = size };
    }

    fn deinit(headless: *Headless, device: vk.Device) void {
        headless.readback.deinit(device);
        headless.image.deinit(device);
        headless.* = undefined;
    }
};

/// A window's swapchain.
const Window = struct {
    swapchain: vk.Swapchain,
    /// One for each swapchain image, signaled when the image is ready to
    /// present.
    rendered: []vk.Semaphore,

    fn init(gpa: Allocator, device: vk.Device, surface: vk.Surface, size: [2]u32, old: ?*const Window) !Window {
        var swapchain: vk.Swapchain = try .init(gpa, device, surface, size, if (old) |window| &window.swapchain else null);
        errdefer swapchain.deinit(gpa, device);
        const rendered = try gpa.alloc(vk.Semaphore, swapchain.views.len);
        errdefer gpa.free(rendered);
        var created: usize = 0;
        errdefer for (rendered[0..created]) |semaphore| device.destroySemaphore(semaphore);
        for (rendered) |*semaphore| {
            semaphore.* = try device.createSemaphore();
            created += 1;
        }
        return .{ .swapchain = swapchain, .rendered = rendered };
    }

    fn deinit(window: *Window, gpa: Allocator, device: vk.Device) void {
        for (window.rendered) |semaphore| device.destroySemaphore(semaphore);
        gpa.free(window.rendered);
        window.swapchain.deinit(gpa, device);
        window.* = undefined;
    }
};

const Target = union(enum) {
    headless: Headless,
    window: Window,

    fn format(target: Target) vk.Format {
        return switch (target) {
            .headless => Headless.format,
            .window => |window| window.swapchain.format,
        };
    }

    fn deinit(target: *Target, gpa: Allocator, device: vk.Device) void {
        switch (target.*) {
            .headless => |*headless| headless.deinit(device),
            .window => |*window| window.deinit(gpa, device),
        }
    }
};

/// Creates a renderer that draws on `surface`, `size` device pixels large,
/// with the instance and the device of `context`. The context outlives the
/// renderer and keeps its address. The renderers of one context use its
/// queue, so they draw from one thread.
///
/// A surface the context's device cannot present to fails with
/// `error.NoSuitableDevice`.
pub fn init(gpa: Allocator, io: std.Io, context: *Context, surface: zui.backend.Surface, size: [2]u32) !Renderer {
    // Vulkan does its own waiting, so nothing here reads a clock or a file.
    _ = io;
    const device = context.device;

    const window_surface: ?vk.Surface = switch (surface) {
        .headless => null,
        .wayland => |wayland| created: {
            if (!context.can_present) return error.NoSuitableDevice;
            const created = try context.instance.createWaylandSurface(wayland.display, wayland.surface);
            errdefer context.instance.destroySurface(created);
            if (!try device.canPresent(created)) return error.NoSuitableDevice;
            break :created created;
        },
    };
    errdefer if (window_surface) |created| context.instance.destroySurface(created);

    var pool: vk.CommandPool = try .init(device);
    errdefer pool.deinit(device);
    var setup: Setup = try .init(device, pool);
    errdefer setup.deinit(device);

    var target: Target = switch (surface) {
        .headless => .{ .headless = try .init(device, setup, size) },
        .wayland => .{ .window = try .init(gpa, device, window_surface.?, size, null) },
    };
    errdefer target.deinit(gpa, device);

    const sampler = try device.createSampler();
    errdefer device.destroySampler(sampler);

    var atlases: [atlas_count]vk.Image = undefined;
    var atlases_created: usize = 0;
    errdefer for (atlases[0..atlases_created]) |*atlas| atlas.deinit(device);
    for (&atlases, [atlas_count]vk.Format{ .r8_unorm, .r8g8b8a8_unorm }) |*atlas, atlas_format| {
        atlas.* = try .init(device, .{
            .format = atlas_format,
            .size = @splat(scene.atlas_page_size),
            .layers = scene.atlas_max_pages,
            .usage = .{ .sampled = true, .transfer_destination = true },
        });
        atlases_created += 1;
    }
    // A texel nothing was uploaded to reads as zero, and not as whatever
    // the memory held.
    const commands = try setup.begin();
    for (atlases) |atlas| {
        commands.transition(atlas.view, .undefined, .transfer_destination);
        commands.clear(atlas.view, @splat(0));
        commands.transition(atlas.view, .transfer_destination, .shader_read);
    }
    try setup.finish(device);

    var pipeline = try createPipeline(device, target.format(), atlases, sampler);
    errdefer pipeline.deinit(device);

    var frames: [frame_count]Frame = undefined;
    var frames_created: usize = 0;
    errdefer for (frames[0..frames_created]) |*frame| frame.deinit(gpa, device);
    for (&frames) |*frame| {
        frame.* = try .init(device, pool);
        frames_created += 1;
    }

    return .{
        .gpa = gpa,
        .context = context,
        .surface = window_surface,
        .device = device,
        .pool = pool,
        .setup = setup,
        .sampler = sampler,
        .atlases = atlases,
        .pipeline = pipeline,
        .target = target,
        .frames = frames,
        .next_frame = 0,
    };
}

pub fn deinit(renderer: *Renderer) void {
    const device = renderer.device;
    device.waitIdle();
    for (&renderer.frames) |*frame| frame.deinit(renderer.gpa, device);
    renderer.pipeline.deinit(device);
    for (&renderer.atlases) |*atlas| atlas.deinit(device);
    device.destroySampler(renderer.sampler);
    renderer.target.deinit(renderer.gpa, device);
    renderer.setup.deinit(device);
    renderer.pool.deinit(device);
    if (renderer.surface) |surface| renderer.context.instance.destroySurface(surface);
    renderer.* = undefined;
}

fn createPipeline(device: vk.Device, target_format: vk.Format, atlases: [atlas_count]vk.Image, sampler: vk.Sampler) !vk.Pipeline {
    var textures: [atlas_count]vk.Pipeline.Texture = undefined;
    for (&textures, atlases) |*texture, atlas| texture.* = .{ .view = atlas.view, .sampler = sampler };
    return .init(device, .{
        .vertex = &vertex_shader,
        .fragment = &fragment_shader,
        .stride = @sizeOf(scene.Record),
        .attributes = &attributes,
        .push_constant_size = @sizeOf(PushConstants),
        .textures = &textures,
        .target_format = target_format,
    });
}

/// Makes the target `size` device pixels large. What it showed is gone until
/// the next draw.
pub fn resize(renderer: *Renderer, size: [2]u32) !void {
    const device = renderer.device;
    switch (renderer.target) {
        .headless => |*headless| {
            if (std.mem.eql(u32, &headless.size, &.{ @max(size[0], 1), @max(size[1], 1) })) return;
            device.waitIdle();
            const replacement: Headless = try .init(device, renderer.setup, size);
            headless.deinit(device);
            headless.* = replacement;
        },
        .window => |*window| {
            if (std.mem.eql(u32, &window.swapchain.size, &size)) return;
            try renderer.replaceSwapchain(window, size);
        },
    }
}

fn replaceSwapchain(renderer: *Renderer, window: *Window, size: [2]u32) !void {
    const device = renderer.device;
    device.waitIdle();
    var replacement: Window = try .init(renderer.gpa, device, renderer.surface.?, size, window);
    errdefer replacement.deinit(renderer.gpa, device);
    if (replacement.swapchain.format != window.swapchain.format) {
        const pipeline = try createPipeline(device, replacement.swapchain.format, renderer.atlases, renderer.sampler);
        renderer.pipeline.deinit(device);
        renderer.pipeline = pipeline;
    }
    window.deinit(renderer.gpa, device);
    window.* = replacement;
}

/// Copies the scene's atlas uploads into the textures, draws every item in
/// order over the scene's background, and presents. Headless, the picture
/// stays in the renderer's image for `readPixels`.
pub fn draw(renderer: *Renderer, drawn: *const scene.Scene) !void {
    const device = renderer.device;
    const frame = &renderer.frames[renderer.next_frame];
    renderer.next_frame = (renderer.next_frame + 1) % frame_count;
    try device.waitForFence(frame.finished);

    // Everything that can fail for want of memory happens before an image
    // is acquired, since an acquired image has to be presented.
    try renderer.copySegments(frame, drawn);
    var staged_size: usize = 0;
    for (drawn.uploads.items) |upload| staged_size = stagedOffset(staged_size) + texelBytes(upload);
    try ensureCapacity(&frame.staging, device, staged_size, .transfer_source);

    const acquired: struct { view: vk.ImageView, size: [2]u32, index: u32 } = switch (renderer.target) {
        .headless => |headless| .{ .view = headless.image.view, .size = headless.size, .index = 0 },
        .window => |*window| acquired: {
            const index = try window.swapchain.acquire(device, frame.acquired) orelse index: {
                try renderer.replaceSwapchain(window, window.swapchain.size);
                break :index try window.swapchain.acquire(device, frame.acquired) orelse {
                    log.warn("the swapchain was out of date twice in a row, so one frame was not drawn", .{});
                    return;
                };
            };
            break :acquired .{
                .view = window.swapchain.views[index],
                .size = window.swapchain.size,
                .index = index,
            };
        },
    };

    const commands = frame.commands;
    try commands.begin();
    renderer.recordUploads(commands, frame, drawn);
    commands.transition(acquired.view, .undefined, .color_attachment);
    commands.beginRendering(acquired.view, acquired.size, premultiply(drawn.background));
    commands.bindPipeline(renderer.pipeline, frame.instances);
    renderer.recordItems(commands, frame, drawn, acquired.size);
    commands.endRendering();
    commands.transition(acquired.view, .color_attachment, switch (renderer.target) {
        .headless => .transfer_source,
        .window => .present,
    });
    try commands.end();

    try device.resetFence(frame.finished);
    switch (renderer.target) {
        .headless => try device.submit(commands, .{ .fence = frame.finished }),
        .window => |*window| {
            const rendered = window.rendered[acquired.index];
            try device.submit(commands, .{ .wait = frame.acquired, .signal = rendered, .fence = frame.finished });
            if (!try window.swapchain.present(device, acquired.index, rendered)) {
                try renderer.replaceSwapchain(window, window.swapchain.size);
            }
        },
    }
}

/// Brings the frame's copy of every segment an item draws up to date. A
/// segment whose generation and length match its copy costs nothing. One
/// that changed is copied over its old run when it fits there, and to the
/// end of the used part of the buffer when it does not. When the buffer has
/// no room left, it starts over with only the segments this scene draws,
/// and grows first when even those do not fit.
fn copySegments(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) !void {
    const segments = drawn.segments.items;
    if (frame.slots.items.len < segments.len) {
        try frame.slots.appendNTimes(renderer.gpa, .{}, segments.len - frame.slots.items.len);
    }
    renderer.stats = .{};
    if (renderer.copyChanged(frame, drawn)) return;

    var needed: usize = 0;
    renderer.nextDraw();
    for (drawn.items.items) |item| {
        const slot = &frame.slots.items[item.segment];
        if (slot.draw == renderer.draws) continue;
        slot.draw = renderer.draws;
        needed += segments[item.segment].records.items.len;
    }
    try ensureCapacity(&frame.instances, renderer.device, needed * @sizeOf(scene.Record), .vertex);
    for (frame.slots.items) |*slot| slot.is_copied = false;
    frame.used = 0;
    renderer.stats = .{};
    const fits = renderer.copyChanged(frame, drawn);
    assert(fits);
}

/// Copies what changed of the segments the items draw, and returns whether
/// the buffer had room for all of it. The copies made before it ran out of
/// room stay valid.
fn copyChanged(renderer: *Renderer, frame: *Frame, drawn: *const scene.Scene) bool {
    renderer.nextDraw();
    const capacity = frame.instances.bytes.len / @sizeOf(scene.Record);
    const copies = std.mem.bytesAsSlice(scene.Record, frame.instances.bytes[0 .. capacity * @sizeOf(scene.Record)]);
    for (drawn.items.items) |item| {
        if (item.len == 0) continue;
        const slot = &frame.slots.items[item.segment];
        if (slot.draw == renderer.draws) continue;
        slot.draw = renderer.draws;
        const segment = &drawn.segments.items[item.segment];
        const records = segment.records.items;
        const len: u32 = @intCast(records.len);
        if (slot.is_copied and slot.generation == segment.generation and slot.len == len) continue;
        if (!slot.is_copied or len > slot.capacity) {
            if (frame.used + len > capacity) return false;
            slot.first = frame.used;
            slot.capacity = len;
            frame.used += len;
        }
        @memcpy(copies[slot.first..][0..len], records);
        slot.len = len;
        slot.generation = segment.generation;
        slot.is_copied = true;
        renderer.stats.records_uploaded += len;
    }
    return true;
}

/// Moves `draws` on. When it wraps, no slot may keep a count that a later
/// draw will reach again.
fn nextDraw(renderer: *Renderer) void {
    renderer.draws +%= 1;
    if (renderer.draws != 0) return;
    for (&renderer.frames) |*frame| {
        for (frame.slots.items) |*slot| slot.draw = 0;
    }
    renderer.draws = 1;
}

/// The number of bytes the texels of `upload` take in `Scene.upload_bytes`.
fn texelBytes(upload: scene.AtlasUpload) usize {
    const texel_size: usize = switch (upload.format) {
        .a8 => 1,
        .rgba8 => 4,
    };
    return @as(usize, upload.rect.w) * upload.rect.h * texel_size;
}

/// Where the next upload starts in the staging buffer. A copy into an image
/// must start at a multiple of the texel size, and four suits both formats.
fn stagedOffset(end_of_previous: usize) usize {
    return std.mem.alignForward(usize, end_of_previous, 4);
}

/// Stages the scene's uploads and records their copies into the atlases.
fn recordUploads(renderer: *const Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const scene.Scene) void {
    var has_uploads: [atlas_count]bool = @splat(false);
    var end: usize = 0;
    for (drawn.uploads.items) |upload| {
        const size = texelBytes(upload);
        if (size == 0) continue;
        const start = stagedOffset(end);
        end = start + size;
        @memcpy(frame.staging.bytes[start..end], drawn.upload_bytes.items[upload.start..][0..size]);
        has_uploads[@backingInt(upload.format)] = true;
    }
    for (renderer.atlases, has_uploads, 0..) |atlas, has_upload, atlas_index| {
        if (!has_upload) continue;
        commands.transition(atlas.view, .shader_read, .transfer_destination);
        end = 0;
        for (drawn.uploads.items) |upload| {
            const size = texelBytes(upload);
            if (size == 0) continue;
            const start = stagedOffset(end);
            end = start + size;
            if (@backingInt(upload.format) != atlas_index) continue;
            assert(upload.page < scene.atlas_max_pages);
            assert(@as(u32, upload.rect.x) + upload.rect.w <= scene.atlas_page_size);
            assert(@as(u32, upload.rect.y) + upload.rect.h <= scene.atlas_page_size);
            commands.copyBufferToImage(frame.staging, start, atlas.view, upload.page, .{
                .x = upload.rect.x,
                .y = upload.rect.y,
                .w = upload.rect.w,
                .h = upload.rect.h,
            });
        }
        commands.transition(atlas.view, .transfer_destination, .shader_read);
    }
}

/// Records the draw of each visible item, from its segment's copy in the
/// instance buffer.
fn recordItems(renderer: *const Renderer, commands: vk.CommandBuffer, frame: *Frame, drawn: *const scene.Scene, size: [2]u32) void {
    // The target's size in logical pixels, and not the scene's viewport. The
    // two differ when a window's size is not a whole number of device pixels,
    // or when a scene laid out for one size is drawn on a target of another.
    // Mapping by the target keeps one device pixel for each texel of a glyph.
    const viewport: geometry.Size = .{
        .w = @as(f32, @floatFromInt(size[0])) / drawn.scale,
        .h = @as(f32, @floatFromInt(size[1])) / drawn.scale,
    };
    // The placement whose scissor and constants are set, and whether
    // anything drawn with it can show.
    var placement_index: ?u32 = null;
    var is_visible = false;
    for (drawn.items.items) |item| {
        if (item.len == 0) continue;
        if (placement_index != item.placement) {
            placement_index = item.placement;
            const placement = drawn.placements.items[item.placement];
            const area = scissor(placement.clip, drawn.scale, size);
            is_visible = area != null and placement.opacity > 0;
            if (!is_visible) continue;
            commands.setScissor(area.?);
            const constants: PushConstants = .{
                .viewport = viewport,
                .offset = placement.offset,
                .scale = drawn.scale,
                .opacity = placement.opacity,
            };
            commands.pushConstants(renderer.pipeline, std.mem.asBytes(&constants));
        }
        if (!is_visible) continue;
        commands.draw(4, item.len, frame.slots.items[item.segment].first + item.first);
    }
}

/// The device pixels of a target `size` large that `clip`, in logical pixels,
/// lets through, or null when it lets none through. An edge between two
/// pixels moves to the nearer pixel boundary.
fn scissor(clip: geometry.Rect, scale: f32, size: [2]u32) ?vk.Area {
    const width: f32 = @floatFromInt(size[0]);
    const height: f32 = @floatFromInt(size[1]);
    const left = std.math.clamp(@round(clip.x * scale), 0, width);
    const top = std.math.clamp(@round(clip.y * scale), 0, height);
    const right = std.math.clamp(@round((clip.x + clip.w) * scale), 0, width);
    const bottom = std.math.clamp(@round((clip.y + clip.h) * scale), 0, height);
    // Written so that a NaN, which compares false, lets nothing through.
    if (!(right > left and bottom > top)) return null;
    return .{
        .x = @trunc(left),
        .y = @trunc(top),
        .w = @trunc(right - left),
        .h = @trunc(bottom - top),
    };
}

/// A color as the premultiplied floats a `UNORM` target is cleared with.
fn premultiply(color: geometry.Color) [4]f32 {
    const alpha = @as(f32, color.a) / 255;
    return .{
        @as(f32, color.r) / 255 * alpha,
        @as(f32, color.g) / 255 * alpha,
        @as(f32, color.b) / 255 * alpha,
        alpha,
    };
}

/// Returns what the last draw left in the headless image: RGBA8 with
/// premultiplied alpha, row by row from the top, four bytes for each device
/// pixel. The caller owns the result. Asserts that the renderer is headless.
pub fn readPixels(renderer: *Renderer, gpa: Allocator) ![]u8 {
    const device = renderer.device;
    const headless = &renderer.target.headless;
    const pixels = try gpa.alloc(u8, headless.readback.bytes.len);
    errdefer gpa.free(pixels);

    for (renderer.frames) |frame| try device.waitForFence(frame.finished);
    const commands = try renderer.setup.begin();
    commands.copyImageToBuffer(headless.image.view, headless.size, headless.readback);
    try renderer.setup.finish(device);
    @memcpy(pixels, headless.readback.bytes);
    return pixels;
}

/// Turns pixels that `readPixels` returned into pixels with straight alpha,
/// in place. A picture file holds straight alpha, and so does what
/// `zui.image` writes.
pub fn unpremultiply(pixels: []u8) void {
    assert(pixels.len % 4 == 0);
    var index: usize = 0;
    while (index < pixels.len) : (index += 4) {
        const pixel = pixels[index..][0..4];
        const alpha: u32 = pixel[3];
        // Nothing shows through a pixel with no alpha, and an opaque one is
        // already its own color.
        if (alpha == 0 or alpha == 255) continue;
        for (pixel[0..3]) |*channel| {
            channel.* = @intCast(@min(255, (@as(u32, channel.*) * 255 + alpha / 2) / alpha));
        }
    }
}

test {
    _ = @import("test.zig");
    _ = @import("software_test.zig");
}
