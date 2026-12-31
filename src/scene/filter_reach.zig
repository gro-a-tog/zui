//! The groups whose filter spreads what they draw. A blur or a drop shadow
//! shows paint past where it lies, and filter-effects-1 §FilterProperty
//! filters an element before anything around it clips it, so such a group
//! reads what a clip or the window's edge hides of its element too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const Rect = geometry.Rect;

/// Opens the run that holds what a group of `segment` draws, right after
/// the group's open record, and returns its index. The group's element has
/// the border box `box`, and its filter reaches `reach` past what it reads.
pub fn open(target: *scene.Scene, gpa: Allocator, segment: *scene.Segment, box: Rect, reach: f32) Allocator.Error!u32 {
    try segment.clips.ensureUnusedCapacity(gpa, 1);
    try segment.stacking.sources.ensureUnusedCapacity(gpa, 1);
    try segment.records.ensureUnusedCapacity(gpa, 1);
    scene.openRun(segment, .{}, scene.everywhere);
    segment.stacking.sources.appendAssumeCapacity(position.none);
    segment.records.appendAssumeCapacity(.filterRun(box, reach));
    target.extras.curves = true;
    return @intCast(segment.clips.items.len - 1);
}

/// Ends run `run` of `segment`, which `open` opened, before the records of
/// the group's mask and its close record.
pub fn close(segment: *scene.Segment, run: u32) void {
    const opened = &segment.clips.items[run];
    opened.end = @intCast(segment.records.items.len);
    opened.end_child = @intCast(segment.children.items.len);
    opened.end_clip = @intCast(segment.clips.items.len);
}

/// `rect` with every edge moved outward by `distance`, or `rect` when it is
/// empty.
pub fn grown(rect: Rect, distance: f32) Rect {
    if (!(rect.w > 0 and rect.h > 0)) return rect;
    return .{ .x = rect.x - distance, .y = rect.y - distance, .w = rect.w + 2 * distance, .h = rect.h + 2 * distance };
}

/// Device pixels that may lie outside the window.
pub const Extent = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    /// All of a window `size` device pixels large.
    pub fn ofWindow(size: [2]u32) Extent {
        return .{ .w = size[0], .h = size[1] };
    }

    /// The pixels of `rect`, which lie inside the window.
    pub fn ofPixels(rect: scene.PixelRect) Extent {
        return .{ .x = @intCast(rect.x), .y = @intCast(rect.y), .w = rect.w, .h = rect.h };
    }

    /// The device pixels that `rect` reaches into, in logical pixels at
    /// `scale`, as `scene.PixelRect.of` finds them.
    pub fn of(rect: Rect, scale: f32) Extent {
        const left = @floor(rect.x * scale);
        const top = @floor(rect.y * scale);
        const right = @ceil((rect.x + rect.w) * scale);
        const bottom = @ceil((rect.y + rect.h) * scale);
        return .between(left, top, right, bottom);
    }

    /// The device pixels that `clip`, in logical pixels at `scale`, lets
    /// through: an edge between two pixels moves to the nearer pixel
    /// boundary, as a scissor's does.
    pub fn scissored(clip: Rect, scale: f32) Extent {
        const left = @round(clip.x * scale);
        const top = @round(clip.y * scale);
        const right = @round((clip.x + clip.w) * scale);
        const bottom = @round((clip.y + clip.h) * scale);
        return .between(left, top, right, bottom);
    }

    fn between(left: f32, top: f32, right: f32, bottom: f32) Extent {
        // Written so that a NaN, which compares false, reaches no pixel.
        if (!(right > left and bottom > top)) return .{};
        // Far enough past any window, and small enough to subtract.
        const far = 1 << 24;
        const x = std.math.clamp(left, -far, far);
        const y = std.math.clamp(top, -far, far);
        return .{ .x = @trunc(x), .y = @trunc(y), .w = @trunc(std.math.clamp(right, -far, far) - x), .h = @trunc(std.math.clamp(bottom, -far, far) - y) };
    }

    pub fn isEmpty(extent: Extent) bool {
        return extent.w == 0 or extent.h == 0;
    }

    /// The pixels both hold, which is empty when they share none.
    pub fn intersect(a: Extent, b: Extent) Extent {
        const x = @max(a.x, b.x);
        const y = @max(a.y, b.y);
        const right = @min(a.x + @as(i32, @intCast(a.w)), b.x + @as(i32, @intCast(b.w)));
        const bottom = @min(a.y + @as(i32, @intCast(a.h)), b.y + @as(i32, @intCast(b.h)));
        if (right <= x or bottom <= y) return .{};
        return .{ .x = x, .y = y, .w = @intCast(right - x), .h = @intCast(bottom - y) };
    }

    /// The smallest extent that holds both, neither of which is empty.
    pub fn join(a: Extent, b: Extent) Extent {
        const x = @min(a.x, b.x);
        const y = @min(a.y, b.y);
        const right = @max(a.x + @as(i32, @intCast(a.w)), b.x + @as(i32, @intCast(b.w)));
        const bottom = @max(a.y + @as(i32, @intCast(a.h)), b.y + @as(i32, @intCast(b.h)));
        return .{ .x = x, .y = y, .w = @intCast(right - x), .h = @intCast(bottom - y) };
    }

    /// The part of the extent inside a window `size` device pixels large.
    pub fn inWindow(extent: Extent, size: [2]u32) scene.PixelRect {
        const inside = extent.intersect(.ofWindow(size));
        return .{ .x = @intCast(inside.x), .y = @intCast(inside.y), .w = inside.w, .h = inside.h };
    }

    /// The extent in logical pixels of a scene at `scale`.
    pub fn logical(extent: Extent, scale: f32) Rect {
        return .{
            .x = @as(f32, @floatFromInt(extent.x)) / scale,
            .y = @as(f32, @floatFromInt(extent.y)) / scale,
            .w = @as(f32, @floatFromInt(extent.w)) / scale,
            .h = @as(f32, @floatFromInt(extent.h)) / scale,
        };
    }
};

/// The pixels of a group's texture.
pub const Texture = struct {
    /// Those it composites.
    shown: Extent,
    /// Those it holds: `shown`, and around it what its filter reads.
    held: Extent,

    /// The texture of `group`, whose open record has the rectangle `drawn`
    /// and stands in `placement`, in a scene at `scale`. `around` is what
    /// the texture of the group around it holds, or the window.
    pub fn of(group: *const scene.Group, drawn: Rect, placement: scene.Placement, scale: f32, around: Extent) Texture {
        const shown = Extent.of(scene.intersect(placed(drawn, placement), placement.clip), scale).intersect(around);
        if (!(group.reach > 0) or shown.isEmpty()) return .{ .shown = shown, .held = shown };
        const visible = scene.intersect(placement.clip, around.logical(scale));
        const read = Extent.of(scene.intersect(placed(group.source, placement), grown(visible, group.reach)), scale);
        return .{ .shown = shown, .held = if (read.isEmpty()) shown else shown.join(read) };
    }

    fn placed(rect: Rect, placement: scene.Placement) Rect {
        return .{ .x = rect.x + placement.offset.x, .y = rect.y + placement.offset.y, .w = rect.w, .h = rect.h };
    }
};
