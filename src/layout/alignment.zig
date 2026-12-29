//! What the alignments of CSS Box Alignment come to along an axis: the share
//! of the free space that goes before a box, or before all the tracks or
//! lines of a container. Containers measure along their own axis, which
//! `reverse`, `wrap_reverse` and a right-to-left direction turn around, and
//! `start`, `left` and `self-start` do not turn with it.
//!
//! Pure functions from an enum to a value, as `std.math.Order` has them.

const std = @import("std");
const style = @import("../style.zig");
const grid = @import("grid.zig");

/// Which way an axis of a container runs.
pub const Way = struct {
    /// Whether it runs against the text or the blocks, as the axis of a
    /// `row-reverse` does.
    is_reversed: bool = false,
    /// Whether it runs from right to left. `left` and `right` are `start`
    /// on an axis that runs up or down (css-align-3 §4.1), which is null.
    is_leftward: ?bool = null,
    /// Whether the text or the blocks of the aligned box run against it.
    is_self_reversed: bool = false,
    /// Whether the items of `grid-lanes` stack from its end, or take its last
    /// tracks first, which turns `flow-start` around alone.
    is_flow_reversed: bool = false,
};

/// The part of the free space that goes before a box.
pub const Shares = struct {
    /// Of the space that is left over.
    fits: f32 = 0,
    /// Of the space that is missing, which is negative (css-align-3 §4.4).
    over: f32 = 0,

    pub fn offset(shares: Shares, free: f32) f32 {
        return free * if (free >= 0) shares.fits else shares.over;
    }

    /// `share` of the space, and for a box that does not fit the start of
    /// `way`, where its content starts.
    fn safe(share: f32, way: Way) Shares {
        return .{ .fits = share, .over = stackStart(way) };
    }

    fn unsafe(share: f32) Shares {
        return .{ .fits = share, .over = share };
    }
};

fn flowStart(way: Way) f32 {
    return if (way.is_reversed) 1 else 0;
}

/// Where the first item goes in a container of `grid-lanes`, and `flowStart`
/// elsewhere.
fn stackStart(way: Way) f32 {
    return if (way.is_reversed != way.is_flow_reversed) 1 else 0;
}

fn selfStart(way: Way) f32 {
    return if (way.is_self_reversed) 1 else 0;
}

/// Where the left edge lies along an axis that runs across.
fn leftEdge(way: Way) f32 {
    return if (way.is_leftward orelse way.is_reversed) 1 else 0;
}

fn rightEdge(way: Way) f32 {
    return if (way.is_leftward) |is_leftward| (if (is_leftward) 0 else 1) else flowStart(way);
}

/// Of `justify-content` in a flexbox, for all the children of a line as one
/// box. The alignments that spread children give what they fall back to
/// (css-align-3 §5.3).
pub fn ofMain(alignment: style.AlignMain, way: Way) Shares {
    return switch (alignment) {
        .start, .space_between => .{},
        .start_safe => .safe(0, way),
        .center, .space_around, .space_evenly => .safe(0.5, way),
        .center_unsafe => .unsafe(0.5),
        .end => .safe(1, way),
        .end_unsafe => .unsafe(1),
        .flow_start => .safe(flowStart(way), way),
        .flow_end => .safe(1 - flowStart(way), way),
        .flow_end_unsafe => .unsafe(1 - flowStart(way)),
        .left => .safe(leftEdge(way), way),
        .left_unsafe => .unsafe(leftEdge(way)),
        .right => .safe(rightEdge(way), way),
        .right_unsafe => .unsafe(rightEdge(way)),
    };
}

/// Of `align-items` and `align-self` in a flexbox. A baseline that finds
/// none to align by is `flex-start`, and a last one `flex-end`
/// (css-flexbox-1 §8.3).
pub fn ofCross(alignment: style.AlignCross, way: Way) Shares {
    return switch (alignment) {
        .start, .stretch, .fill, .baseline => .{},
        .start_safe => .safe(0, way),
        .center => .safe(0.5, way),
        .center_unsafe => .unsafe(0.5),
        .end, .last_baseline => .safe(1, way),
        .end_unsafe => .unsafe(1),
        .flow_start => .safe(flowStart(way), way),
        .flow_end => .safe(1 - flowStart(way), way),
        .flow_end_unsafe => .unsafe(1 - flowStart(way)),
        .self_start => .safe(selfStart(way), way),
        .self_start_unsafe => .unsafe(selfStart(way)),
        .self_end => .safe(1 - selfStart(way), way),
        .self_end_unsafe => .unsafe(1 - selfStart(way)),
    };
}

/// Of `align-content` in a flexbox that wraps, for all its lines as one box.
pub fn ofLines(alignment: style.AlignContent, way: Way) Shares {
    return switch (alignment) {
        .start, .stretch, .space_between => .{},
        .start_safe => .safe(0, way),
        .center, .space_around, .space_evenly => .safe(0.5, way),
        .center_unsafe, .center_auto => .unsafe(0.5),
        .end => .safe(1, way),
        .end_unsafe, .end_auto => .unsafe(1),
        .flow_start => .safe(flowStart(way), way),
        .flow_end => .safe(1 - flowStart(way), way),
        .flow_end_unsafe, .flow_end_auto => .unsafe(1 - flowStart(way)),
    };
}

/// Of `align-content` in a block container, for all its content as one box,
/// which starts at the top where it does not fit unless it is `unsafe`
/// (css-align-3 §4.4).
pub fn ofBlocks(alignment: style.AlignContent) Shares {
    return switch (alignment) {
        .start, .stretch, .space_between, .start_safe, .flow_start => .{},
        .center, .center_auto, .space_around, .space_evenly => .safe(0.5, .{}),
        .center_unsafe => .unsafe(0.5),
        .end, .end_auto, .flow_end, .flow_end_auto => .safe(1, .{}),
        .end_unsafe, .flow_end_unsafe => .unsafe(1),
    };
}

/// `ofBlocks` for a scroll container, which scrolls to content that starts
/// above it, so that only `safe` keeps the start at the top (css-align-3 §5.3).
pub fn ofScrolledBlocks(alignment: style.AlignContent) Shares {
    return switch (alignment) {
        .center_auto => .unsafe(0.5),
        .end_auto, .flow_end_auto => .unsafe(1),
        else => ofBlocks(alignment),
    };
}

/// CSS's `align-self` as a grid reads it.
pub fn inGrid(alignment: style.AlignSelf) grid.SelfAlignment {
    return switch (alignment) {
        .auto => .auto,
        .stretch, .fill => .stretch,
        .start, .start_safe => .flow_start,
        .flow_start => .start,
        .center => .center_safe,
        .center_unsafe => .center,
        .end => .flow_end_safe,
        .end_unsafe => .flow_end,
        .flow_end => .end_safe,
        .flow_end_unsafe => .end,
        .baseline => .baseline,
        .last_baseline => .last_baseline,
        .self_start => .self_start,
        .self_start_unsafe => .self_start_unsafe,
        .self_end => .self_end,
        .self_end_unsafe => .self_end_unsafe,
    };
}

/// Of `justify-self` and `align-self` in a grid area, where `flow-start` is
/// `start` (css-align-3 §4.1).
pub fn ofItem(alignment: grid.SelfAlignment, way: Way) Shares {
    return switch (alignment) {
        .start => .unsafe(flowStart(way)),
        .auto, .normal, .stretch, .flow_start => .unsafe(stackStart(way)),
        .center => .unsafe(0.5),
        .center_safe => .safe(0.5, way),
        .end => .unsafe(1 - flowStart(way)),
        .end_safe => .safe(1 - flowStart(way), way),
        .flow_end => .unsafe(1 - stackStart(way)),
        .flow_end_safe => .safe(1 - stackStart(way), way),
        .self_start, .baseline => .safe(selfStart(way), way),
        .self_start_unsafe => .unsafe(selfStart(way)),
        .self_end => .safe(1 - selfStart(way), way),
        .self_end_unsafe, .last_baseline => .unsafe(1 - selfStart(way)),
        .left => .safe(leftEdge(way), way),
        .left_unsafe => .unsafe(leftEdge(way)),
        .right => .safe(rightEdge(way), way),
        .right_unsafe => .unsafe(rightEdge(way)),
    };
}

/// `alignment`, a `style.AlignSelf` or a `grid.SelfAlignment`, of an item whose
/// own content starts from the end that the content of its container starts
/// from, or from the other where `is_opposed` is true.
pub fn ofOwnFlow(alignment: anytype, is_opposed: bool) @TypeOf(alignment) {
    const is_flow = @TypeOf(alignment) == style.AlignSelf;
    const start: @TypeOf(alignment) = if (is_flow) .flow_start else .start;
    return switch (alignment) {
        .self_start => if (!is_opposed) start else if (is_flow) .flow_end else .end_safe,
        .self_start_unsafe => if (!is_opposed) start else if (is_flow) .flow_end_unsafe else .end,
        .self_end => if (is_opposed) start else if (is_flow) .flow_end else .end_safe,
        .self_end_unsafe => if (is_opposed) start else if (is_flow) .flow_end_unsafe else .end,
        else => alignment,
    };
}

/// `alignment`, a `grid.SelfAlignment` or a `grid.ContentAlignment`, along text
/// that runs up or down the container, whose line-left edge is its start
/// unless it reads right to left (css-align-3 §4.1).
pub fn alongText(alignment: anytype, is_right_to_left: bool) @TypeOf(alignment) {
    // `start` alone keeps a box that does not fit at the start of an area.
    const start_safe: @TypeOf(alignment) = if (@TypeOf(alignment) == grid.ContentAlignment) .start_safe else .start;
    return switch (alignment) {
        .left => if (is_right_to_left) .end_safe else start_safe,
        .left_unsafe => if (is_right_to_left) .end else .start,
        .right => if (is_right_to_left) start_safe else .end_safe,
        .right_unsafe => if (is_right_to_left) .start else .end,
        else => alignment,
    };
}

/// `alignment` for a box that shares no baseline with others, as one out of
/// flow or among blocks does not (css-align-3 §4.2).
pub fn alone(alignment: grid.SelfAlignment) grid.SelfAlignment {
    return switch (alignment) {
        .baseline => .start,
        .last_baseline => .end,
        else => alignment,
    };
}

/// Whether a box whose size is `auto` fills what it is aligned in, as it
/// does by `justify-self` and `align-self` of these alone (css-align-3 §6.1).
pub fn isFilling(alignment: grid.SelfAlignment) bool {
    return switch (alignment) {
        .auto, .normal, .stretch => true,
        else => false,
    };
}

/// An axis of the containing block of a box out of flow that is `size`
/// long, between the box's insets.
pub const Between = struct {
    size: f32,
    leading: f32,
    trailing: f32,
    /// Which end of the containing block scrolls to what runs past it.
    reach: enum { neither, low, high } = .neither,

    /// How far from the start of the containing block a border box of
    /// `extent` goes by `shares`, with these margins, where null is `auto`.
    /// Margins that are `auto` take the space that is left over. A box that
    /// is larger than the space between its insets keeps inside the
    /// containing block where it fits it (css-align-3 §4.4.1.2), or runs past
    /// it at the end of `reach`, unless its alignment is `safe`, and covers
    /// the start of one it is larger than, which is its high end where
    /// `is_reversed`.
    pub fn place(between: Between, extent: f32, margins: [2]?f32, shares: Shares, is_reversed: bool) f32 {
        const before = margins[0] orelse 0;
        const outer = before + extent + (margins[1] orelse 0);
        const free = between.size - between.leading - between.trailing - outer;
        if (free >= 0) {
            if (margins[0] == null) return between.leading + if (margins[1] == null) free / 2 else free;
            if (margins[1] == null) return between.leading + before;
        }
        const start = between.leading + shares.offset(free);
        if (free >= 0 or shares.fits != shares.over) return start + before;
        const least = if (between.reach == .low) -std.math.inf(f32) else @min(between.leading, 0);
        const most = if (between.reach == .high) std.math.inf(f32) else between.size - @min(between.trailing, 0) - outer;
        return (if (is_reversed) @min(@max(start, least), most) else @max(@min(start, most), least)) + before;
    }
};

/// How much of a containing block `size` long is out of reach of a box that
/// `shares` aligns at its static position, in a rectangle from `start` that
/// is `extent` long: what is before it, after it, or, for one at the middle,
/// both sides of the largest room with the same middle (css-position-3 §3.5.1).
pub fn outOfReach(shares: Shares, size: f32, start: f32, extent: f32) f32 {
    if (shares.fits == 0) return start;
    const end = start + extent;
    if (shares.fits == 1) return size - end;
    const middle = (start + end) / 2;
    return size - 2 * @min(middle, size - middle);
}

/// Of `justify-content` and `align-content` in a grid, for all its tracks as
/// one box.
pub fn ofTracks(alignment: grid.ContentAlignment, way: Way) Shares {
    return switch (alignment) {
        .normal, .stretch, .start, .start_safe, .space_between => .{},
        .center => .unsafe(0.5),
        .center_safe, .space_around, .space_evenly => .safe(0.5, way),
        .end => .unsafe(1),
        .end_safe => .safe(1, way),
        .flow_start => .unsafe(stackStart(way)),
        .flow_end => .unsafe(1 - stackStart(way)),
        .flow_end_safe => .safe(1 - stackStart(way), way),
        .left => .safe(leftEdge(way), way),
        .left_unsafe => .unsafe(leftEdge(way)),
        .right => .safe(rightEdge(way), way),
        .right_unsafe => .unsafe(rightEdge(way)),
    };
}

/// Of `justify-content` and `align-content` along the axis that the items of
/// `grid-lanes` stack along, for all of them as one box. The alignments that
/// spread tracks give what they fall back to (css-grid-3 §6.3).
pub fn ofStack(alignment: grid.ContentAlignment, way: Way) Shares {
    return switch (alignment) {
        .normal, .stretch, .space_between, .flow_start => .unsafe(stackStart(way)),
        .start => .unsafe(flowStart(way)),
        .start_safe => .safe(flowStart(way), way),
        .center => .unsafe(0.5),
        .center_safe, .space_around, .space_evenly => .safe(0.5, way),
        .end => .unsafe(1 - flowStart(way)),
        .end_safe => .safe(1 - flowStart(way), way),
        .flow_end => .unsafe(1 - stackStart(way)),
        .flow_end_safe => .safe(1 - stackStart(way), way),
        .left => .safe(leftEdge(way), way),
        .left_unsafe => .unsafe(leftEdge(way)),
        .right => .safe(rightEdge(way), way),
        .right_unsafe => .unsafe(rightEdge(way)),
    };
}

test "a box that does not fit starts where its text does when its alignment is safe (css-align-3 4.4)" {
    const reversed: Way = .{ .is_reversed = true, .is_leftward = true };
    try std.testing.expectEqual(-5, ofMain(.center_unsafe, .{}).offset(-10));
    try std.testing.expectEqual(0, ofMain(.center, .{}).offset(-10));
    try std.testing.expectEqual(-10, ofMain(.center, reversed).offset(-10));
    try std.testing.expectEqual(-10, ofMain(.start_safe, reversed).offset(-10));
    try std.testing.expectEqual(0, ofMain(.start, reversed).offset(-10));
    try std.testing.expectEqual(5, ofMain(.center, reversed).offset(10));
}

test "start and left do not turn with the axis (css-align-3 4.1)" {
    const reversed: Way = .{ .is_reversed = true, .is_leftward = true };
    const leftward: Way = .{ .is_leftward = true };
    const upward: Way = .{ .is_reversed = true };
    try std.testing.expectEqual(10, ofMain(.flow_start, reversed).offset(10));
    try std.testing.expectEqual(0, ofMain(.flow_start, leftward).offset(10));
    try std.testing.expectEqual(10, ofMain(.left_unsafe, leftward).offset(10));
    try std.testing.expectEqual(0, ofMain(.right_unsafe, leftward).offset(10));
    // Up and down there is no left, so both are `start`.
    try std.testing.expectEqual(10, ofMain(.left_unsafe, upward).offset(10));
    try std.testing.expectEqual(10, ofMain(.right_unsafe, upward).offset(10));
    try std.testing.expectEqual(10, ofCross(.self_start, .{ .is_self_reversed = true }).offset(10));
}
