//! An element that draws a video: its record for paint, fit to the content
//! box as `Tape.Image.fit` and `.position` say. The record names an entry
//! of the scene's `videos` and holds nothing of the picture, so a new
//! picture changes no record and runs no paint.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const style = @import("../style.zig");
const fit = @import("../image/fit.zig");

/// Appends the record of the video that element `n` of `tape` draws to
/// `segment`, and returns its rectangle, or null when it draws nothing:
/// `entry` names no video of `target.videos`, or nothing of the video
/// shows in its box. `view_box` is the part of the video that shows, or null
/// for all of it.
pub fn paint(
    target: *scene.Scene,
    gpa: Allocator,
    entry: Tape.Image,
    tape: *Tape,
    segment: *scene.Segment,
    n: usize,
    view_box: ?*const style.ClipPath,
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
    const size: geometry.Size = .{ .w = @floatFromInt(width), .h = @floatFromInt(height) };
    var placed: Rect = undefined;
    var cut = content;
    if (view_box) |shape| {
        const viewed = fit.placeView(entry.fit, entry.position, size, shape.viewOf(size), content);
        placed = viewed.whole;
        cut = scene.intersect(viewed.view, content);
    } else placed = fit.place(entry.fit, entry.position, size, content);
    const shown = scene.intersect(placed, cut);
    if (!(shown.w > 0 and shown.h > 0)) return null;

    // Room for the record, and back for the elements after this one.
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1 + (nodes.len - n) + tape.decors.items.len);
    if (segmentOf(target, segment)) |at| try table.noteDrawn(gpa, index, at, @intCast(segment.records.items.len));
    const radii = cornersIn(shown, content, contentRadii(nodes.items(.paint)[n].radius, insets));
    const record: scene.Record = .video(index, shown, .{
        part(shown.x - placed.x, placed.w),
        part(shown.y - placed.y, placed.h),
        part(shown.x + shown.w - placed.x, placed.w),
        part(shown.y + shown.h - placed.y, placed.h),
    }, .{
        scene.Record.fixed(radii.top_left),
        scene.Record.fixed(radii.top_right),
        scene.Record.fixed(radii.bottom_right),
        scene.Record.fixed(radii.bottom_left),
    });
    const is_round = radii.top_left > 0 or radii.top_right > 0 or radii.bottom_right > 0 or radii.bottom_left > 0;
    segment.records.appendAssumeCapacity(if (is_round) record.videoCutBy(content) else record);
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
/// `radii` and whose content box is `insets` inside it.
fn contentRadii(radii: geometry.Corners, insets: geometry.Edges) geometry.Corners {
    return .{
        .top_left = @max(radii.top_left - (insets.top + insets.left) / 2, 0),
        .top_right = @max(radii.top_right - (insets.top + insets.right) / 2, 0),
        .bottom_right = @max(radii.bottom_right - (insets.bottom + insets.right) / 2, 0),
        .bottom_left = @max(radii.bottom_left - (insets.bottom + insets.left) / 2, 0),
    };
}

/// The corners of `box`, with `radii`, whose curve can cut `shown`, the
/// video cut to it (css-images-3 §object-fit clips what overflows to the
/// content box, and css-backgrounds-3 §corner-clipping rounds that). A curve
/// ends within its radius of the corner, and the corners `shown` starts
/// farther from are square.
fn cornersIn(shown: Rect, box: Rect, radii: geometry.Corners) geometry.Corners {
    const left = shown.x - box.x;
    const top = shown.y - box.y;
    const right = box.x + box.w - shown.x - shown.w;
    const bottom = box.y + box.h - shown.y - shown.h;
    return .{
        .top_left = if (left < radii.top_left and top < radii.top_left) radii.top_left else 0,
        .top_right = if (right < radii.top_right and top < radii.top_right) radii.top_right else 0,
        .bottom_right = if (right < radii.bottom_right and bottom < radii.bottom_right) radii.bottom_right else 0,
        .bottom_left = if (left < radii.bottom_left and bottom < radii.bottom_left) radii.bottom_left else 0,
    };
}

test cornersIn {
    const box: Rect = .{ .x = 10, .y = 10, .w = 100, .h = 80 };
    const radii: geometry.Corners = .{ .top_left = 30, .top_right = 20, .bottom_right = 8, .bottom_left = 0 };
    try std.testing.expectEqual(radii, cornersIn(box, box, radii));
    // A picture that leaves 20 above and below it is clear of the curves
    // that end there or before.
    const low: Rect = .{ .x = 10, .y = 30, .w = 100, .h = 40 };
    try std.testing.expectEqual(geometry.Corners{ .top_left = 30 }, cornersIn(low, box, radii));
}

test part {
    try std.testing.expectEqual(0, part(0, 200));
    try std.testing.expectEqual(65535, part(200, 200));
    try std.testing.expectEqual(32768, part(100, 200));
    try std.testing.expectEqual(0, part(-5, 200));
}
