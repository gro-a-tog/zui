//! An element that draws a video, between a tape and the scene: its record
//! for paint.
//!
//! The video fits the element's content box as `Tape.Image.fit` and
//! `.position` say, as `image/element.zig` fits a picture, and what of it
//! reaches past the box is cut away, rounded where the element's `radius`
//! rounds its content box. The element is one record, `scene.Record.video`,
//! which holds where the video shows, which part of it shows there, and
//! which entry of the scene's `videos` it is. It holds nothing of the
//! picture, so a new picture changes no record, and no paint runs for it.
//!
//! It takes the element's entry from its decor, as `image/element.zig`
//! does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const fit = @import("../image/fit.zig");

/// Appends the record of the video that element `n` of `tape` draws to
/// `segment`, and returns its rectangle, or null when it draws nothing:
/// `entry` names no video of `target.videos`, or nothing of the video
/// shows in its box.
pub fn paint(
    target: *scene.Scene,
    gpa: Allocator,
    entry: Tape.Image,
    tape: *Tape,
    segment: *scene.Segment,
    n: usize,
) Allocator.Error!?Rect {
    const table = &target.videos;
    const index = table.find(entry.picture) orelse return null;
    const player = table.playerAt(index).?;

    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const insets = nodes.items(.layout)[n].padding;
    const content: Rect = .{
        .x = rect.x + insets.left,
        .y = rect.y + insets.top,
        .w = @max(rect.w - insets.left - insets.right, 0),
        .h = @max(rect.h - insets.top - insets.bottom, 0),
    };
    const width, const height = player.size();
    const placed = fit.place(entry.fit, entry.position, .{ .w = @floatFromInt(width), .h = @floatFromInt(height) }, content);
    const shown = scene.intersect(placed, content);
    if (!(shown.w > 0 and shown.h > 0)) return null;

    // Room for the record, and back for the elements after this one, as
    // `image/element.zig` gives it back.
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1 + (nodes.len - n) + tape.decors.items.len);
    if (segmentOf(target, segment)) |at| try table.noteDrawn(gpa, index, at, @intCast(segment.records.items.len));
    const radii = cornersAt(shown, content, contentRadii(nodes.items(.paint)[n].radius, insets));
    segment.records.appendAssumeCapacity(.video(index, shown, .{
        part(shown.x - placed.x, placed.w),
        part(shown.y - placed.y, placed.h),
        part(shown.x + shown.w - placed.x, placed.w),
        part(shown.y + shown.h - placed.y, placed.h),
    }, .{
        scene.Record.fixed(radii.top_left),
        scene.Record.fixed(radii.top_right),
        scene.Record.fixed(radii.bottom_right),
        scene.Record.fixed(radii.bottom_left),
    }));
    return shown;
}

/// `length` of `whole` as a record's `videoPart` holds a part of the
/// video: 0 its start and 65535 its end.
fn part(length: f32, whole: f32) u16 {
    return @intFromFloat(@round(std.math.clamp(length / whole, 0, 1) * 65535));
}

/// The index of `segment` among the segments of `target`, or null when it
/// is some other segment, such as one a group paints into before the scene
/// has it. `Table.step` finds a video's records by it.
fn segmentOf(target: *const scene.Scene, segment: *const scene.Segment) ?u32 {
    const segments = target.segments.items;
    const first = @intFromPtr(segments.ptr);
    const address = @intFromPtr(segment);
    if (address < first or (address - first) % @sizeOf(scene.Segment) != 0) return null;
    const index = (address - first) / @sizeOf(scene.Segment);
    return if (index < segments.len) @intCast(index) else null;
}

/// The radii of the content box of an element whose border box has
/// `radii` and whose content box is `insets` inside it, as
/// `image/element.zig` works them out.
fn contentRadii(radii: geometry.Corners, insets: geometry.Edges) geometry.Corners {
    return .{
        .top_left = @max(radii.top_left - (insets.top + insets.left) / 2, 0),
        .top_right = @max(radii.top_right - (insets.top + insets.right) / 2, 0),
        .bottom_right = @max(radii.bottom_right - (insets.bottom + insets.right) / 2, 0),
        .bottom_left = @max(radii.bottom_left - (insets.bottom + insets.left) / 2, 0),
    };
}

/// The corners of `box`, with `radii`, that `shown`, the video cut to it,
/// shares: those keep their radius, and the others are square.
fn cornersAt(shown: Rect, box: Rect, radii: geometry.Corners) geometry.Corners {
    const left = shown.x <= box.x + 0.01;
    const top = shown.y <= box.y + 0.01;
    const right = shown.x + shown.w >= box.x + box.w - 0.01;
    const bottom = shown.y + shown.h >= box.y + box.h - 0.01;
    return .{
        .top_left = if (top and left) radii.top_left else 0,
        .top_right = if (top and right) radii.top_right else 0,
        .bottom_right = if (bottom and right) radii.bottom_right else 0,
        .bottom_left = if (bottom and left) radii.bottom_left else 0,
    };
}

test part {
    try std.testing.expectEqual(0, part(0, 200));
    try std.testing.expectEqual(65535, part(200, 200));
    try std.testing.expectEqual(32768, part(100, 200));
    try std.testing.expectEqual(0, part(-5, 200));
}
