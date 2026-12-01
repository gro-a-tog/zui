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
//! A pure function of rectangles with its test beside it, as `clamp` is in
//! std/math.zig.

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
    const tries = [_]struct { Anchor.Side, Anchor.Alignment }{
        .{ spec.side, spec.alignment },
        .{ spec.side.opposite(), spec.alignment },
        .{ spec.side, spec.alignment.opposite() },
        .{ spec.side.opposite(), spec.alignment.opposite() },
    };
    for (tries) |option| {
        const at = corner(anchor, size, option[0], option[1], spec.gap);
        if (isInside(.{ .x = at.x, .y = at.y, .w = size.w, .h = size.h }, bounds)) return at;
    }
    return corner(anchor, size, spec.side, spec.alignment, spec.gap);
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
