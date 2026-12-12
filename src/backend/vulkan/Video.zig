//! How the Vulkan renderer draws a video: the textures a picture's planes
//! are in, the frame's copies into them, and the draw of each video record.
//!
//! A record of the scene that stands for a video (`scene.Record.video`)
//! draws nothing through the record pipeline. `place` finds each one among
//! the frame's items on the caller's thread, and `record` draws it in its
//! place among the records, with a pipeline of its own that samples a plane
//! of luma and a plane of color differences and turns them into colors by
//! the matrix of the file.
//!
//! A picture reaches its planes one of two ways.
//!
//! A picture in memory, which a software decoder made, is NV12 in the
//! player's slot. `place` copies its bytes once into the frame's staging
//! buffer, and the frame's commands copy them from there into the two
//! textures of the video, once for each new picture: a frame that draws
//! the picture it drew before copies nothing.
//!
//! The renderer asks a player for NV12, so that a picture is uploaded at
//! twelve bits a texel and not at thirty-two.
//!
//! Only a build with `-Dvideo` compiles any of this, since only it has the
//! shaders. Without, `is_enabled` is false and each function returns at
//! once.
//!
//! The types follow `Effects.zig` beside it: what the renderer keeps for
//! as long as it lives, and what one frame in flight holds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const geometry = zui.geometry;
const scene = zui.scene;
const Player = zui.video.Player;
const vk = @import("ffi/vk.zig");
const ffi = @import("ffi/video.zig");
const Video = @This();

const log = std.log.scoped(.vulkan);

pub const is_enabled = zui.video.has_files;

/// What `Draw.none` is to a list of draws: no draw.
pub const none = std.math.maxInt(u32);

const vertex_shader: [@embedFile("video.vert.spv").len]u8 align(4) = @embedFile("video.vert.spv").*;
const fragment_shader: [@embedFile("video.frag.spv").len]u8 align(4) = @embedFile("video.frag.spv").*;

/// How many pictures can have their planes named at once: the textures of
/// the videos a window shows.
const max_sets = 64;

/// Made when a frame first draws a video.
pipeline: ?ffi.Pipeline = null,
/// The textures of each video the renderer drew.
textures: std.ArrayList(Texture) = .empty,
/// Textures no video draws any more, which a frame in flight may still
/// read.
retired: std.ArrayList(Retired) = .empty,
/// How many frames `place` was called for.
placed: u64 = 0,
stats: Stats = .{},

/// What the renderer counted, for a test or a report.
pub const Stats = struct {
    /// Pictures copied into textures.
    uploads: u64 = 0,
    /// The bytes of those pictures.
    upload_bytes: u64 = 0,
};

/// The two planes of one video's picture.
const Texture = struct {
    /// The entry of the scene's videos it is for, and the entry's
    /// generation then.
    index: u32,
    generation: u32,
    width: u32,
    height: u32,
    luma: vk.Image,
    chroma: vk.Image,
    set: ffi.Set,
    /// The picture its planes hold, or zero before the first.
    stamp: u64 = 0,
    /// How the picture it holds turns into colors.
    color: zui.video.Color = .{},

    fn deinit(texture: *Texture, device: vk.Device, pipeline: ffi.Pipeline) void {
        pipeline.freeSet(device, texture.set);
        texture.luma.deinit(device);
        texture.chroma.deinit(device);
        texture.* = undefined;
    }
};

const Retired = struct {
    texture: Texture,
    /// The frame `place` retired it at.
    at: u64,
};

/// What one frame in flight holds of the videos it draws.
pub const Frame = struct {
    /// The pictures on their way to the textures.
    staging: ?vk.Buffer = null,
    uploads: std.ArrayList(Upload) = .empty,
    draws: std.ArrayList(Draw) = .empty,

    pub fn deinit(frame: *Frame, gpa: Allocator, device: vk.Device) void {
        if (frame.staging) |*staging| staging.deinit(device);
        frame.uploads.deinit(gpa);
        frame.draws.deinit(gpa);
        frame.* = undefined;
    }
};

/// A picture to copy from the frame's staging buffer into a texture.
const Upload = struct {
    luma: vk.ImageView,
    chroma: vk.ImageView,
    width: u32,
    height: u32,
    /// Where the luma starts in the staging buffer. The color differences
    /// follow it.
    offset: usize,
    /// Whether the planes hold a picture already, and so are laid out for
    /// a shader to read.
    is_filled: bool,
    /// The picture's bytes where the player keeps them, which only `place`
    /// reads, before it returns.
    bytes: []const u8,
};

/// One video record of the frame's items.
pub const Draw = struct {
    /// The item, by its index among the scene's items, and the record, by
    /// its index in the item's segment.
    item: u32,
    record: u32,
    /// Where the record draws, in window coordinates, for the renderer to
    /// cull it by.
    box: geometry.Rect,
    /// The record's rectangle, in its segment's coordinates.
    rect: geometry.Rect,
    part: [4]f32,
    /// In logical pixels.
    radii: [4]f32,
    alpha: f32,
    turns: u2,
    color: zui.video.Color,
    set: ffi.Set,
};

pub fn deinit(video: *Video, gpa: Allocator, device: vk.Device) void {
    if (!is_enabled) return;
    if (video.pipeline) |*pipeline| {
        for (video.textures.items) |*texture| texture.deinit(device, pipeline.*);
        for (video.retired.items) |*retired| retired.texture.deinit(device, pipeline.*);
        pipeline.deinit(device);
    }
    video.textures.deinit(gpa);
    video.retired.deinit(gpa);
    video.* = undefined;
}

pub const Options = struct {
    device: vk.Device,
    sampler: vk.Sampler,
    target_format: vk.Format,
};

/// Finds each video record that an item of `drawn` draws, and lists in
/// `frame` its draw and, when the player shows a picture its texture does
/// not hold, the picture's upload, whose bytes it copies to the frame's
/// staging buffer. A player that no renderer drew before starts to decode.
/// The caller's thread calls this, after the GPU has finished the frame
/// that `frame` held before.
pub fn place(video: *Video, gpa: Allocator, options: Options, frame: *Frame, drawn: *const scene.Scene) (vk.Error || Allocator.Error)!void {
    if (!is_enabled) return;
    const device = options.device;
    frame.uploads.clearRetainingCapacity();
    frame.draws.clearRetainingCapacity();
    video.placed += 1;
    if (video.pipeline == null) video.pipeline = try .init(device, .{
        .vertex = &vertex_shader,
        .fragment = &fragment_shader,
        .target_format = options.target_format,
        .sets = max_sets,
    });
    const pipeline = video.pipeline.?;
    video.collect(device, pipeline, drawn);

    // The pictures to upload, and how many bytes they are, before the
    // staging buffer is made large enough for them.
    var staged: usize = 0;
    for (drawn.videos.entries.items, 0..) |entry, index| {
        const player = entry.player orelse continue;
        if (entry.places.items.len == 0) continue;
        const first_draw = frame.draws.items.len;
        for (entry.places.items) |at| try listDraws(gpa, frame, drawn, at, @intCast(index));
        if (frame.draws.items.len == first_draw) continue;
        player.begin(.{ .format = .nv12 });
        const picture = player.showing() orelse {
            frame.draws.shrinkRetainingCapacity(first_draw);
            continue;
        };
        if (picture.format != .nv12 or picture.width == 0 or picture.height == 0) {
            frame.draws.shrinkRetainingCapacity(first_draw);
            continue;
        }
        const texture = video.textureFor(gpa, device, pipeline, options.sampler, @intCast(index), entry.generation, picture) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            else => |e| {
                log.warn("no texture for a video, which draws nothing: {t}", .{e});
                frame.draws.shrinkRetainingCapacity(first_draw);
                continue;
            },
        };
        if (texture.stamp != picture.stamp) {
            try frame.uploads.append(gpa, .{
                .luma = texture.luma.view,
                .chroma = texture.chroma.view,
                .width = picture.width,
                .height = picture.height,
                .offset = staged,
                .is_filled = texture.stamp != 0,
                .bytes = picture.bytes,
            });
            staged += picture.bytes.len;
            texture.stamp = picture.stamp;
            texture.color = picture.color;
        }
        for (frame.draws.items[first_draw..]) |*draw| {
            draw.set = texture.set;
            draw.color = texture.color;
            draw.turns = player.info.turns;
        }
    }
    if (frame.uploads.items.len == 0) return;
    if (frame.staging == null or frame.staging.?.bytes.len < staged) {
        if (frame.staging) |*staging| staging.deinit(device);
        frame.staging = null;
        frame.staging = try .init(device, staged, .transfer_source);
    }
    // The one copy the renderer makes of a picture in memory.
    for (frame.uploads.items) |upload| {
        @memcpy(frame.staging.?.bytes[upload.offset..][0..upload.bytes.len], upload.bytes);
        video.stats.uploads += 1;
        video.stats.upload_bytes += upload.bytes.len;
    }
}

/// Appends to the draws of `frame` each item of `drawn` that holds the
/// record at `at`, which stands for entry `index` of the scene's videos.
fn listDraws(gpa: Allocator, frame: *Frame, drawn: *const scene.Scene, at: zui.video.Table.Place, index: u32) Allocator.Error!void {
    const segments = drawn.segments.items;
    if (at.segment >= segments.len or at.record >= segments[at.segment].records.items.len) return;
    const shown = segments[at.segment].records.items[at.record];
    if (shown.videoIndex() != index) return;
    for (drawn.items.items, 0..) |item, item_index| {
        if (item.segment != at.segment or at.record < item.first or at.record - item.first >= item.len) continue;
        const offset = drawn.placements.items[item.placement].offset;
        const steps: f32 = scene.Record.fixed_steps;
        try frame.draws.append(gpa, .{
            .item = @intCast(item_index),
            .record = at.record,
            .box = .{ .x = shown.rect.x + offset.x, .y = shown.rect.y + offset.y, .w = shown.rect.w, .h = shown.rect.h },
            .rect = shown.rect,
            .part = .{ fraction(shown.b[0]), fraction(shown.b[1]), fraction(shown.b[2]), fraction(shown.b[3]) },
            .radii = .{
                @as(f32, @floatFromInt(shown.a[0])) / steps,
                @as(f32, @floatFromInt(shown.a[1])) / steps,
                @as(f32, @floatFromInt(shown.a[2])) / steps,
                @as(f32, @floatFromInt(shown.a[3])) / steps,
            },
            .alpha = @as(f32, @floatFromInt(shown.end_color.a)) / 255,
            .turns = 0,
            .color = .{},
            .set = undefined,
        });
    }
}

fn fraction(part: u16) f32 {
    return @as(f32, @floatFromInt(part)) / 65535;
}

/// Retires the texture of each video that is gone, and destroys the
/// textures retired before the frame the GPU has just finished.
fn collect(video: *Video, device: vk.Device, pipeline: ffi.Pipeline, drawn: *const scene.Scene) void {
    var kept: usize = 0;
    for (video.retired.items) |*retired| {
        // The caller waited for the frame it reuses, and the worker holds
        // at most the one after it, which `place` listed no draw of this
        // texture for.
        if (retired.at < video.placed) {
            retired.texture.deinit(device, pipeline);
            continue;
        }
        video.retired.items[kept] = retired.*;
        kept += 1;
    }
    video.retired.shrinkRetainingCapacity(kept);
    const entries = drawn.videos.entries.items;
    var at: usize = 0;
    while (at < video.textures.items.len) {
        const texture = video.textures.items[at];
        const is_live = texture.index < entries.len and entries[texture.index].player != null and entries[texture.index].generation == texture.generation;
        if (is_live) {
            at += 1;
            continue;
        }
        // `textureFor` made room for it.
        video.retired.appendAssumeCapacity(.{ .texture = video.textures.swapRemove(at), .at = video.placed });
    }
}

fn find(video: *Video, index: u32, generation: u32) ?*Texture {
    for (video.textures.items) |*texture| {
        if (texture.index == index and texture.generation == generation) return texture;
    }
    return null;
}

/// The texture of entry `index`, as large as `picture`, which it makes when
/// the entry has none or one of another size.
fn textureFor(video: *Video, gpa: Allocator, device: vk.Device, pipeline: ffi.Pipeline, sampler: vk.Sampler, index: u32, generation: u32, picture: *const Player.Picture) (vk.Error || Allocator.Error)!*Texture {
    if (video.find(index, generation)) |texture| {
        if (texture.width == picture.width and texture.height == picture.height) return texture;
        const at = (@intFromPtr(texture) - @intFromPtr(video.textures.items.ptr)) / @sizeOf(Texture);
        video.retired.appendAssumeCapacity(.{ .texture = video.textures.swapRemove(at), .at = video.placed });
    }
    try video.textures.ensureUnusedCapacity(gpa, 1);
    // Room to retire every texture, this one too.
    try video.retired.ensureTotalCapacity(gpa, video.retired.items.len + video.textures.items.len + 1);
    var luma: vk.Image = try .init(device, .{
        .format = .r8_unorm,
        .size = .{ picture.width, picture.height },
        .usage = .{ .sampled = true, .transfer_destination = true },
    });
    errdefer luma.deinit(device);
    const pairs = picture.chromaSize();
    var chroma: vk.Image = try .init(device, .{
        .format = ffi.pair_format,
        .size = pairs,
        .usage = .{ .sampled = true, .transfer_destination = true },
    });
    errdefer chroma.deinit(device);
    const set = try pipeline.allocateSet(device, sampler, luma.view, chroma.view);
    video.textures.appendAssumeCapacity(.{
        .index = index,
        .generation = generation,
        .width = picture.width,
        .height = picture.height,
        .luma = luma,
        .chroma = chroma,
        .set = set,
    });
    return &video.textures.items[video.textures.items.len - 1];
}

/// Records the copies of the frame's pictures into their textures. Called
/// outside a render pass.
pub fn recordUploads(commands: vk.CommandBuffer, frame: *const Frame) void {
    if (!is_enabled) return;
    for (frame.uploads.items) |upload| {
        const from: vk.Layout = if (upload.is_filled) .shader_read else .undefined;
        const luma_len = @as(usize, upload.width) * upload.height;
        commands.transition(upload.luma, from, .transfer_destination);
        commands.copyBufferToImage(frame.staging.?, upload.offset, upload.luma, 0, .{ .w = upload.width, .h = upload.height });
        commands.transition(upload.luma, .transfer_destination, .shader_read);
        commands.transition(upload.chroma, from, .transfer_destination);
        commands.copyBufferToImage(frame.staging.?, upload.offset + luma_len, upload.chroma, 0, .{ .w = (upload.width + 1) / 2, .h = (upload.height + 1) / 2 });
        commands.transition(upload.chroma, .transfer_destination, .shader_read);
    }
}

/// Where and how a placement puts the records of an item.
pub const Placed = struct {
    /// The target's size in device pixels.
    size: [2]u32,
    offset: geometry.Point,
    scale: f32,
    opacity: f32,
};

/// Records draw `index` of the frame with `pipeline`, the renderer's, inside
/// the scissor that is set. The caller binds its own pipeline again after
/// it.
pub fn record(pipeline: ?ffi.Pipeline, commands: vk.CommandBuffer, frame: *const Frame, index: u32, placed: Placed) void {
    if (!is_enabled) return;
    const draw = frame.draws.items[index];
    const alpha = draw.alpha * placed.opacity;
    if (!(alpha > 0)) return;
    const s = placed.scale;
    const matrix = draw.color.matrix();
    const constants: ffi.Constants = .{
        .rect = .{ (draw.rect.x + placed.offset.x) * s, (draw.rect.y + placed.offset.y) * s, draw.rect.w * s, draw.rect.h * s },
        .target = .{ @floatFromInt(placed.size[0]), @floatFromInt(placed.size[1]) },
        .turns = @floatFromInt(draw.turns),
        .alpha = alpha,
        .part = draw.part,
        .radii = .{ draw.radii[0] * s, draw.radii[1] * s, draw.radii[2] * s, draw.radii[3] * s },
        .from_luma = matrix.columns[0] ++ .{0},
        .from_blue = matrix.columns[1] ++ .{0},
        .from_red = matrix.columns[2] ++ .{0},
        .offset = matrix.offset ++ .{0},
    };
    pipeline.?.draw(commands, draw.set, &constants);
}
