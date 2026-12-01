//! An element that draws a path, between a tape and the scene: its glyph
//! records for paint, and the rasters behind them.
//!
//! The path goes into the element's content box as `Look.view_box` says,
//! and the box cuts what reaches past it. A fill and a stroke are a raster
//! and a glyph record each, the stroke over the fill. A raster covers what
//! the path draws inside the box, in whole device pixels from the box's
//! corner, which sits on a device pixel as an icon's does.
//!
//! It takes the text system as `text/element.zig` does, as a pointer whose
//! type is known, for its atlas and its stack, and the cache from the scene.
//! A stack that declares
//!
//!     rasterizePath(stack: *Stack, gpa: Allocator, path: Path, paint: Paint, width: u16, height: u16, out: *std.ArrayList(u8)) !void
//!
//! draws paths: it appends `width` times `height` bytes of coverage, row by
//! row from the top, of `path` in device pixels from the raster's top-left
//! corner with y growing downward. A fill covers what the path encloses by
//! its rule. A stroke covers lines along each contour, with a join at each
//! corner, at the start of a closed contour too, and a cap at each end of
//! an open one. Dashes are already cut, each an open contour. A stack that
//! declares no `rasterizePath`, which `text.check` does not ask for, draws
//! no path.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const path = @import("../path.zig");
const scene = @import("../scene.zig");
const Atlas = @import("../text/Atlas.zig");
const Tape = @import("../Tape.zig");
const Cache = @import("Cache.zig");
const Declared = @import("Declared.zig");

const log = std.log.scoped(.path);

/// How far a dash's lines stray from the curves they follow, in device
/// pixels.
const tolerance = 0.1;

/// Appends the records of path `index` of `tape`, which element `n` draws,
/// to `segment`, and returns a rectangle that holds them, or null when it
/// draws nothing. A raster the atlas lacks is made with the stack of
/// `system`, and its texels go to `target.uploads`.
pub fn paint(
    target: *scene.Scene,
    gpa: Allocator,
    system: anytype,
    tape: *Tape,
    index: u32,
    segment: *scene.Segment,
    n: usize,
) Allocator.Error!?Rect {
    if (comptime !@hasDecl(@TypeOf(system.stack), "rasterizePath")) return null;
    const cache = &target.paths;
    const atlas: *Atlas = &system.atlas;
    const declared = tape.paths.?;
    // The paint of a segment starts where its generation moved, and ends
    // with the last path of its tape, as `Cache` says.
    const offset = @intFromPtr(segment) - @intFromPtr(target.segments.items.ptr);
    try cache.enter(gpa, atlas, @intCast(offset / @sizeOf(scene.Segment)), segment.generation);
    defer if (index + 1 == declared.entries.items.len) cache.leave(atlas);
    const drawn = declared.get(index);
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const insets = nodes.items(.layout)[n].padding;
    const content: Rect = .{
        .x = rect.x + insets.left,
        .y = rect.y + insets.top,
        .w = @max(rect.w - insets.left - insets.right, 0),
        .h = @max(rect.h - insets.top - insets.bottom, 0),
    };
    const placement = Placement.init(drawn.look.view_box, content, target.scale) orelse return null;
    // Room for both records, and back for the elements after this one, as
    // `image/element.zig` gives it back.
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 2 + (nodes.len - n) + tape.decors.items.len);

    var shown: ?Rect = null;
    if (drawn.look.fill) |color| {
        const fill: path.Paint = .{ .fill = drawn.look.fill_rule };
        if (try draw(target, gpa, system, drawn, placement, fill, color, segment)) |record| shown = record;
    }
    if (drawn.look.stroke) |stroke| {
        const lines: path.Paint = .{ .stroke = .{ .width = stroke.width, .join = stroke.join, .cap = stroke.cap, .miter_limit = stroke.miter_limit } };
        if (try draw(target, gpa, system, drawn, placement, lines, stroke.color, segment)) |record| {
            shown = if (shown) |fill| hull(fill, record) else record;
        }
    }
    return shown;
}

/// Where a path goes: device pixels from the corner of its box.
const Placement = struct {
    /// The content box's top-left corner, in logical pixels, on a device
    /// pixel.
    corner: Point,
    /// Device pixels for each logical pixel.
    device: f32,
    /// Device pixels for each unit of the path.
    scale: f32,
    /// Where the path's origin lands, in device pixels from `corner`.
    offset: Point,
    /// The content box in device pixels, which cuts the raster.
    width: u16,
    height: u16,

    fn init(view_box: ?Rect, content: Rect, device: f32) ?Placement {
        const width = @round(content.w * device);
        const height = @round(content.h * device);
        if (!(width >= 1 and height >= 1 and width <= std.math.maxInt(u16) and height <= std.math.maxInt(u16))) return null;
        var scale = device;
        var offset: Point = .{};
        if (view_box) |box| {
            if (!(box.w > 0 and box.h > 0)) return null;
            const fit = @min(content.w / box.w, content.h / box.h);
            scale = fit * device;
            offset = .{
                .x = ((content.w - box.w * fit) / 2 - box.x * fit) * device,
                .y = ((content.h - box.h * fit) / 2 - box.y * fit) * device,
            };
        }
        return .{
            .corner = .{ .x = @round(content.x * device) / device, .y = @round(content.y * device) / device },
            .device = device,
            .scale = scale,
            .offset = offset,
            .width = @intFromFloat(width),
            .height = @intFromFloat(height),
        };
    }
};

/// Appends the record of one raster of `drawn`, its fill or its stroke as
/// `how` says, in `color`, and returns its rectangle, or null when it draws
/// nothing.
fn draw(
    target: *scene.Scene,
    gpa: Allocator,
    system: anytype,
    drawn: Declared.Drawn,
    placement: Placement,
    how: path.Paint,
    color: geometry.Color,
    segment: *scene.Segment,
) Allocator.Error!?Rect {
    const cache = &target.paths;
    const atlas: *Atlas = &system.atlas;
    const key: Cache.Key = .{
        .path = drawn.hash,
        .paint = hashPaint(how, drawn.look),
        .scale = @bitCast(placement.scale),
        .x = @bitCast(placement.offset.x),
        .y = @bitCast(placement.offset.y),
        .width = placement.width,
        .height = placement.height,
    };
    if (!cache.contains(atlas, key)) try rasterize(target, gpa, system, drawn, placement, how, key);
    const raster = try cache.hold(gpa, key);
    const cell = raster.cell orelse return null;
    const device = placement.device;
    const record: scene.Record = .glyph(.{
        .x = placement.corner.x + @as(f32, @floatFromInt(raster.x)) / device,
        .y = placement.corner.y + @as(f32, @floatFromInt(raster.y)) / device,
        .w = @as(f32, @floatFromInt(cell.rect.w)) / device,
        .h = @as(f32, @floatFromInt(cell.rect.h)) / device,
    }, cell.rect, cell.page, color);
    segment.records.appendAssumeCapacity(record);
    return record.rect;
}

/// A hash of how a raster draws its path, in the path's units.
fn hashPaint(how: path.Paint, look: path.Look) u64 {
    const Hashed = extern struct {
        kind: u8,
        rule: u8 = 0,
        join: u8 = 0,
        cap: u8 = 0,
        width: f32 = 0,
        miter_limit: f32 = 0,
        dash_offset: f32 = 0,
    };
    var hasher: std.hash.Wyhash = .init(0);
    switch (how) {
        .fill => |rule| hasher.update(std.mem.asBytes(&Hashed{ .kind = 0, .rule = @backingInt(rule) })),
        .stroke => |lines| {
            const stroke = look.stroke.?;
            hasher.update(std.mem.asBytes(&Hashed{
                .kind = 1,
                .join = @backingInt(lines.join),
                .cap = @backingInt(lines.cap),
                .width = lines.width,
                .miter_limit = lines.miter_limit,
                .dash_offset = stroke.dash_offset,
            }));
            hasher.update(std.mem.sliceAsBytes(stroke.dashes));
        },
    }
    return hasher.final();
}

/// How far past the path's points its ink reaches, in device pixels.
fn reach(how: path.Paint, scale: f32) f32 {
    return switch (how) {
        .fill => 0,
        .stroke => |lines| {
            var factor: f32 = 1;
            if (lines.join == .miter) factor = @max(factor, lines.miter_limit);
            if (lines.cap == .square) factor = @max(factor, std.math.sqrt2);
            return lines.width * scale / 2 * factor;
        },
    };
}

/// Makes the raster of `key`, which the cache lacks, and keeps it there.
fn rasterize(
    target: *scene.Scene,
    gpa: Allocator,
    system: anytype,
    drawn: Declared.Drawn,
    placement: Placement,
    how: path.Paint,
    key: Cache.Key,
) Allocator.Error!void {
    const cache = &target.paths;
    const atlas: *Atlas = &system.atlas;
    try cache.ensureUnusedCapacity(gpa);

    // The pixels the path's ink touches, cut by the box.
    const scale = placement.scale;
    const bounds = drawn.path.bounds();
    const margin = reach(how, scale);
    const left = @max(@floor(bounds.x * scale + placement.offset.x - margin), 0);
    const top = @max(@floor(bounds.y * scale + placement.offset.y - margin), 0);
    const right = @min(@ceil((bounds.x + bounds.w) * scale + placement.offset.x + margin), @as(f32, @floatFromInt(placement.width)));
    const bottom = @min(@ceil((bounds.y + bounds.h) * scale + placement.offset.y + margin), @as(f32, @floatFromInt(placement.height)));
    if (drawn.path.points.len == 0 or !(right > left and bottom > top)) {
        return cache.putAssumeCapacity(key, .{ .cell = null, .x = 0, .y = 0 });
    }
    const width: u16 = @intFromFloat(right - left);
    const height: u16 = @intFromFloat(bottom - top);
    const x: u16 = @intFromFloat(left);
    const y: u16 = @intFromFloat(top);
    if (width > Atlas.max_glyph_size or height > Atlas.max_glyph_size) {
        if (!cache.has_warned) log.warn("a path {d} by {d} device pixels is larger than an atlas page, and draws nothing", .{ width, height });
        cache.has_warned = true;
        return cache.putAssumeCapacity(key, .{ .cell = null, .x = 0, .y = 0 });
    }

    var source = drawn.path;
    if (how == .stroke and drawn.look.stroke.?.dashes.len != 0) {
        const stroke = drawn.look.stroke.?;
        cache.dashed.clearRetainingCapacity();
        if (try path.dash(gpa, source, stroke.dashes, stroke.dash_offset, tolerance / scale, &cache.dashed)) source = cache.dashed.path();
    }
    const device = &cache.device;
    device.clearRetainingCapacity();
    try device.verbs.appendSlice(gpa, source.verbs);
    try device.points.ensureTotalCapacity(gpa, source.points.len);
    const shift: Point = .{ .x = placement.offset.x - left, .y = placement.offset.y - top };
    for (source.points) |point| {
        device.points.appendAssumeCapacity(.{ .x = point.x * scale + shift.x, .y = point.y * scale + shift.y });
    }
    const device_paint: path.Paint = switch (how) {
        .fill => how,
        .stroke => |lines| .{ .stroke = .{ .width = lines.width * scale, .join = lines.join, .cap = lines.cap, .miter_limit = lines.miter_limit } },
    };

    cache.coverage.clearRetainingCapacity();
    system.stack.rasterizePath(gpa, device.path(), device_paint, width, height, &cache.coverage) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        log.warn("a path {d} by {d} pixels drew nothing: {t}", .{ width, height, err });
        cache.coverage.clearRetainingCapacity();
        try cache.coverage.appendNTimes(gpa, 0, @as(usize, width) * height);
    };
    const cell = try atlas.addCoverage(gpa, width, height, cache.coverage.items, target) orelse cell: {
        cache.sweep(atlas, target.segments.items);
        if (try atlas.addCoverage(gpa, width, height, cache.coverage.items, target)) |cell| break :cell cell;
        // Every raster left is on screen, so the atlas starts over, as it
        // does for a glyph, and the window paints again what it drew.
        atlas.clear();
        cache.sync(atlas);
        break :cell (try atlas.addCoverage(gpa, width, height, cache.coverage.items, target)).?;
    };
    cache.putAssumeCapacity(key, .{ .cell = cell, .x = x, .y = y });
}

/// The smallest rectangle that holds both.
fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}
