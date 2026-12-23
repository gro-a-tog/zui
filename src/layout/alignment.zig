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
        return .{ .fits = share, .over = flowStart(way) };
    }

    fn unsafe(share: f32) Shares {
        return .{ .fits = share, .over = share };
    }
};

fn flowStart(way: Way) f32 {
    return if (way.is_reversed) 1 else 0;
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

/// CSS's `align-self` as a grid reads it, where `start` and `flex-start` are
/// one (css-align-3 §4.1).
pub fn inGrid(alignment: style.AlignSelf) grid.SelfAlignment {
    return switch (alignment) {
        .auto => .auto,
        .stretch, .fill => .stretch,
        .start, .start_safe, .flow_start => .start,
        .center => .center_safe,
        .center_unsafe => .center,
        .end, .flow_end => .end_safe,
        .end_unsafe, .flow_end_unsafe => .end,
        .baseline => .baseline,
        .last_baseline => .last_baseline,
        .self_start => .self_start,
        .self_start_unsafe => .self_start_unsafe,
        .self_end => .self_end,
        .self_end_unsafe => .self_end_unsafe,
    };
}

/// Of `justify-self` and `align-self` in a grid area.
pub fn ofItem(alignment: grid.SelfAlignment, way: Way) Shares {
    return switch (alignment) {
        .auto, .normal, .stretch, .start => .unsafe(flowStart(way)),
        .center => .unsafe(0.5),
        .center_safe => .safe(0.5, way),
        .end => .unsafe(1 - flowStart(way)),
        .end_safe => .safe(1 - flowStart(way), way),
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

/// Of `justify-content` and `align-content` in a grid, for all its tracks as
/// one box.
pub fn ofTracks(alignment: grid.ContentAlignment, way: Way) Shares {
    return switch (alignment) {
        .normal, .stretch, .start, .space_between => .{},
        .center => .unsafe(0.5),
        .center_safe, .space_around, .space_evenly => .safe(0.5, way),
        .end => .unsafe(1),
        .end_safe => .safe(1, way),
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
