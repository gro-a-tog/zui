//! Where an anchored element goes beside its anchor, from
//! css-anchor-position-1.
//!
//! The element stands on one side of its anchor, a gap away, lined up with
//! it along that side. When it would leave the bounds there, it tries the
//! position options that `position-try-fallbacks: flip-block, flip-inline,
//! flip-block flip-inline` lists, in that order (section 5.1), and takes
//! the first that stays inside. When none does, it keeps the position it
//! asked for, as section 5.3 has an element do once its options run out.
//! zui reads the side's axis as the block axis, so flipping the block axis
//! flips the side, and flipping the inline axis flips the alignment.
//!
//! The element's insets and margins keep it from its anchor as
//! `position-area` has them (section 3.1). The area is the space on the
//! element's side of the anchor, as wide as the anchor along that side. Its
//! insets shrink it, the inset on the anchor's side moving it away by as
//! much, and its margin box lines up in what is left. A flip mirrors them
//! with the rest, as `flip-block` and `flip-inline` swap the insets and the
//! margins of the axis they flip (section 5.1.1).
//!
//! A pure function of rectangles with its test beside it, as `clamp` is in
//! std/math.zig, and a variant of it that takes one more argument, as
//! `indexOfPos` is of `indexOf` in std/mem.zig.

const std = @import("std");
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Size = geometry.Size;
const Anchor = style.Anchor;

/// The top-left corner of a box of `size` placed against the rectangle
/// `anchor` as `spec` says, inside `bounds`. All three are in the same
/// coordinates.
pub fn place(anchor: Rect, size: Size, spec: Anchor, bounds: Rect) Point {
    return placeSpaced(anchor, size, spec, bounds, .{});
}

/// The insets and the margins of an anchored element, in logical pixels,
/// as it declares them for the side and the alignment it asks for. An
/// `auto` one is zero.
pub const Spacing = struct {
    inset: geometry.Edges = .{},
    margin: geometry.Edges = .{},

    /// The spacing mirrored along the axis that `side` stands across when
    /// `is_side_flipped`, and along the other one when `is_lined_flipped`.
    fn flipped(spacing: Spacing, side: Anchor.Side, is_side_flipped: bool, is_lined_flipped: bool) Spacing {
        const is_vertical = side == .top or side == .bottom;
        return .{
            .inset = mirror(spacing.inset, is_vertical, is_side_flipped, is_lined_flipped),
            .margin = mirror(spacing.margin, is_vertical, is_side_flipped, is_lined_flipped),
        };
    }

    fn mirror(edges: geometry.Edges, is_vertical: bool, is_side_flipped: bool, is_lined_flipped: bool) geometry.Edges {
        const swap_rows = if (is_vertical) is_side_flipped else is_lined_flipped;
        const swap_columns = if (is_vertical) is_lined_flipped else is_side_flipped;
        return .{
            .top = if (swap_rows) edges.bottom else edges.top,
            .bottom = if (swap_rows) edges.top else edges.bottom,
            .left = if (swap_columns) edges.right else edges.left,
            .right = if (swap_columns) edges.left else edges.right,
        };
    }
};

/// `place` for an element that keeps `spacing` from its anchor: the
/// top-left corner of its border box, whose size is `size`.
pub fn placeSpaced(anchor: Rect, size: Size, spec: Anchor, bounds: Rect, spacing: Spacing) Point {
    const tries = [_]struct { Anchor.Side, Anchor.Alignment, bool, bool }{
        .{ spec.side, spec.alignment, false, false },
        .{ spec.side.opposite(), spec.alignment, true, false },
        .{ spec.side, spec.alignment.opposite(), false, true },
        .{ spec.side.opposite(), spec.alignment.opposite(), true, true },
    };
    for (tries) |option| {
        const own = spacing.flipped(spec.side, option[2], option[3]);
        const at = cornerSpaced(anchor, size, option[0], option[1], spec.gap, own);
        if (isInside(.{ .x = at.x, .y = at.y, .w = size.w, .h = size.h }, inner(bounds, option[0], option[1], own))) return at;
    }
    return cornerSpaced(anchor, size, spec.side, spec.alignment, spec.gap, spacing);
}

/// The corner of the border box of a box of `size` that keeps `spacing`
/// from `anchor`, on `side` of it, `gap` away, lined up with it by
/// `alignment`: its margin box lines up with the anchor shrunk by the
/// insets along the side, a gap and the inset on the anchor's side away.
fn cornerSpaced(anchor: Rect, size: Size, side: Anchor.Side, alignment: Anchor.Alignment, gap: f32, spacing: Spacing) Point {
    const inset = spacing.inset;
    const margin = spacing.margin;
    const outer: Size = .{ .w = size.w + margin.left + margin.right, .h = size.h + margin.top + margin.bottom };
    const area: Rect, const away: f32 = switch (side) {
        .top => .{ .{ .x = anchor.x + inset.left, .y = anchor.y, .w = anchor.w - inset.left - inset.right, .h = anchor.h }, inset.bottom },
        .bottom => .{ .{ .x = anchor.x + inset.left, .y = anchor.y, .w = anchor.w - inset.left - inset.right, .h = anchor.h }, inset.top },
        .left => .{ .{ .x = anchor.x, .y = anchor.y + inset.top, .w = anchor.w, .h = anchor.h - inset.top - inset.bottom }, inset.right },
        .right => .{ .{ .x = anchor.x, .y = anchor.y + inset.top, .w = anchor.w, .h = anchor.h - inset.top - inset.bottom }, inset.left },
    };
    const at = corner(area, outer, side, alignment, gap + away);
    return .{ .x = at.x + margin.left, .y = at.y + margin.top };
}

/// `bounds` shrunk by the insets on the far side of the area that `side`
/// and `alignment` give: the edge of the window across from the anchor,
/// and along the side, the edge the box lines up away from.
fn inner(bounds: Rect, side: Anchor.Side, alignment: Anchor.Alignment, spacing: Spacing) Rect {
    const inset = spacing.inset;
    var edges: geometry.Edges = .{};
    switch (side) {
        .top => edges.top = inset.top,
        .bottom => edges.bottom = inset.bottom,
        .left => edges.left = inset.left,
        .right => edges.right = inset.right,
    }
    const is_vertical = side == .top or side == .bottom;
    switch (alignment) {
        .start => if (is_vertical) {
            edges.right = inset.right;
        } else {
            edges.bottom = inset.bottom;
        },
        .end => if (is_vertical) {
            edges.left = inset.left;
        } else {
            edges.top = inset.top;
        },
        .center => {},
    }
    return .{ .x = bounds.x + edges.left, .y = bounds.y + edges.top, .w = bounds.w - edges.left - edges.right, .h = bounds.h - edges.top - edges.bottom };
}

/// The corner of a box of `size` on `side` of `anchor`, `gap` away, lined
/// up with it by `alignment`.
fn corner(anchor: Rect, size: Size, side: Anchor.Side, alignment: Anchor.Alignment, gap: f32) Point {
    return switch (side) {
        .top => .{ .x = lineUp(anchor.x, anchor.w, size.w, alignment), .y = anchor.y - gap - size.h },
        .bottom => .{ .x = lineUp(anchor.x, anchor.w, size.w, alignment), .y = anchor.y + anchor.h + gap },
        .left => .{ .x = anchor.x - gap - size.w, .y = lineUp(anchor.y, anchor.h, size.h, alignment) },
        .right => .{ .x = anchor.x + anchor.w + gap, .y = lineUp(anchor.y, anchor.h, size.h, alignment) },
    };
}

/// Where a length `length` starts when it lines up by `alignment` with the
/// span from `start` that is `span` long.
fn lineUp(start: f32, span: f32, length: f32, alignment: Anchor.Alignment) f32 {
    return switch (alignment) {
        .start => start,
        .center => start + ((span - length) / 2),
        .end => start + span - length,
    };
}

/// Whether `rect` lies wholly inside `bounds`.
fn isInside(rect: Rect, bounds: Rect) bool {
    return rect.x >= bounds.x and rect.y >= bounds.y and
        rect.x + rect.w <= bounds.x + bounds.w and rect.y + rect.h <= bounds.y + bounds.h;
}

const testing = std.testing;

test place {
    // A button 40 by 20 at 100,100 in a window 400 by 300, and a menu 60 by
    // 30 four away from it.
    const button: Rect = .{ .x = 100, .y = 100, .w = 40, .h = 20 };
    const menu: Size = .{ .w = 60, .h = 30 };
    const window: Rect = .{ .w = 400, .h = 300 };
    const on = struct {
        fn spec(side: Anchor.Side, alignment: Anchor.Alignment) Anchor {
            return .{ .to = .root, .side = side, .alignment = alignment, .gap = 4 };
        }
    }.spec;

    // Each side, with its leading edges lined up.
    try testing.expectEqual(Point{ .x = 100, .y = 124 }, place(button, menu, on(.bottom, .start), window));
    try testing.expectEqual(Point{ .x = 100, .y = 66 }, place(button, menu, on(.top, .start), window));
    try testing.expectEqual(Point{ .x = 144, .y = 100 }, place(button, menu, on(.right, .start), window));
    try testing.expectEqual(Point{ .x = 36, .y = 100 }, place(button, menu, on(.left, .start), window));
    // Each alignment along a side: centers, then trailing edges.
    try testing.expectEqual(Point{ .x = 90, .y = 124 }, place(button, menu, on(.bottom, .center), window));
    try testing.expectEqual(Point{ .x = 80, .y = 124 }, place(button, menu, on(.bottom, .end), window));
    try testing.expectEqual(Point{ .x = 144, .y = 95 }, place(button, menu, on(.right, .center), window));
    try testing.expectEqual(Point{ .x = 144, .y = 90 }, place(button, menu, on(.right, .end), window));
}

test "an anchored box that would leave the window takes the other side, then the other alignment, then both" {
    const menu: Size = .{ .w = 60, .h = 30 };
    const window: Rect = .{ .w = 400, .h = 300 };
    const below: Anchor = .{ .to = .root, .side = .bottom, .alignment = .start, .gap = 4 };
    // Near the bottom edge, below would end at 304, so it goes above.
    const low: Rect = .{ .x = 100, .y = 270, .w = 40, .h = 20 };
    try testing.expectEqual(Point{ .x = 100, .y = 236 }, place(low, menu, below, window));
    // Near the right edge, starting at the button's left would end at 410,
    // so it ends at the button's right instead.
    const right: Rect = .{ .x = 350, .y = 100, .w = 40, .h = 20 };
    try testing.expectEqual(Point{ .x = 330, .y = 124 }, place(right, menu, below, window));
    // In the bottom-right corner, it flips both.
    const corner_button: Rect = .{ .x = 350, .y = 270, .w = 40, .h = 20 };
    try testing.expectEqual(Point{ .x = 330, .y = 236 }, place(corner_button, menu, below, window));
    // To the left with no room there, it goes to the right.
    const left: Anchor = .{ .to = .root, .side = .left, .gap = 4 };
    try testing.expectEqual(Point{ .x = 34, .y = 100 }, place(.{ .x = 10, .y = 100, .w = 20, .h = 20 }, menu, left, window));
    // With room nowhere, it keeps the side it asked for.
    const tall: Size = .{ .w = 60, .h = 290 };
    try testing.expectEqual(Point{ .x = 100, .y = 124 }, place(.{ .x = 100, .y = 100, .w = 40, .h = 20 }, tall, below, window));
}

test placeSpaced {
    const button: Rect = .{ .x = 100, .y = 100, .w = 40, .h = 20 };
    const menu: Size = .{ .w = 60, .h = 30 };
    const window: Rect = .{ .w = 400, .h = 300 };
    const below: Anchor = .{ .to = .root, .side = .bottom, .alignment = .start, .gap = 4 };
    const spacing: Spacing = .{ .inset = .{ .top = 5, .left = 6 }, .margin = .{ .top = 3, .left = 2, .right = 1 } };
    // Below the button, the gap, the top inset and the top margin add up,
    // and the left inset and margin move it along.
    try testing.expectEqual(Point{ .x = 108, .y = 132 }, placeSpaced(button, menu, below, window, spacing));
    // Lined up by its end, the right inset and margin hold it in from the
    // button's right edge, and the left ones do nothing.
    const ending: Spacing = .{ .inset = .{ .right = 5, .left = 50 }, .margin = .{ .right = 3, .left = 50 } };
    try testing.expectEqual(Point{ .x = 72, .y = 124 }, placeSpaced(button, menu, .{ .to = .root, .side = .bottom, .alignment = .end, .gap = 4 }, window, ending));
    // Near the bottom edge it flips above, and the inset and the margin
    // flip with it: the 8 they keep below the button they keep above it.
    const low: Rect = .{ .x = 100, .y = 260, .w = 40, .h = 20 };
    try testing.expectEqual(Point{ .x = 108, .y = 218 }, placeSpaced(low, menu, below, window, spacing));
    // With no spacing it places as `place` does.
    try testing.expectEqual(place(button, menu, below, window), placeSpaced(button, menu, below, window, .{}));
}
