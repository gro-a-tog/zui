//! Where an anchored element goes beside its anchor, by
//! css-anchor-position-1: on one side of it, a gap away, lined up along
//! that side. When it would leave the bounds it tries `Anchor.fallbacks` in
//! order (§6.1), and keeps the position it asked for when none fits. A sheet
//! that places it goes through src/layout/anchor.zig instead.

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

    /// The spacing turned by `flips`, as `Anchor.flipped` turns the side.
    fn flipped(spacing: Spacing, flips: style.anchor.Flips) Spacing {
        var made = spacing;
        for (flips.items) |flip| {
            const is_down = (flip orelse break) == .block;
            for ([_]*geometry.Edges{ &made.inset, &made.margin }) |edges| {
                if (is_down) std.mem.swap(f32, &edges.top, &edges.bottom) else std.mem.swap(f32, &edges.left, &edges.right);
            }
        }
        return made;
    }
};

/// `place` for an element that keeps `spacing` from its anchor: the
/// top-left corner of its border box, whose size is `size`.
pub fn placeSpaced(anchor: Rect, size: Size, spec: Anchor, bounds: Rect, spacing: Spacing) Point {
    for ([_]style.anchor.Flips{.none} ++ spec.fallbacks()) |flips| {
        const turned = spec.flipped(flips);
        const own = spacing.flipped(flips);
        const at = cornerSpaced(anchor, size, turned.side, turned.alignment, spec.gap, own);
        if (isInside(.{ .x = at.x, .y = at.y, .w = size.w, .h = size.h }, inner(bounds, turned.side, turned.alignment, own))) return at;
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

/// The rectangle to give a system in the place of `anchor`, where the system
/// places the box and knows neither insets nor margins: against it a box stands
/// where `placeSpaced` puts one that keeps `spacing` from `anchor`. Its opposite
/// edges move alike, so that this holds where the system flips the box. Neither
/// length goes under one pixel, or under that of an `anchor` smaller than one.
pub fn spaced(anchor: Rect, spec: Anchor, spacing: Spacing) Rect {
    const inset = spacing.inset;
    const margin = spacing.margin;
    const kept: geometry.Edges = .{
        .top = inset.top + margin.top,
        .right = inset.right + margin.right,
        .bottom = inset.bottom + margin.bottom,
        .left = inset.left + margin.left,
    };
    const across: Span = .{ .start = anchor.x, .length = anchor.w };
    const down: Span = .{ .start = anchor.y, .length = anchor.h };
    const x: Span, const y: Span = switch (spec.side) {
        .top => .{ across.within(kept.left, kept.right, spec.alignment), down.within(-kept.bottom, -kept.bottom, .start) },
        .bottom => .{ across.within(kept.left, kept.right, spec.alignment), down.within(-kept.top, -kept.top, .end) },
        .left => .{ across.within(-kept.right, -kept.right, .start), down.within(kept.top, kept.bottom, spec.alignment) },
        .right => .{ across.within(-kept.left, -kept.left, .end), down.within(kept.top, kept.bottom, spec.alignment) },
    };
    return .{ .x = x.start, .y = y.start, .w = x.length, .h = y.length };
}

/// One axis of a rectangle.
const Span = struct {
    start: f32,
    length: f32,

    /// The part of it that a box lines up with by `alignment` when it keeps
    /// `lead` from its start or `trail` from its end.
    fn within(span: Span, lead: f32, trail: f32, alignment: Anchor.Alignment) Span {
        const least = @min(span.length, 1);
        switch (alignment) {
            .start => return .{ .start = span.start + lead, .length = @max(least, span.length - 2 * lead) },
            .center => {
                const length = @max(least, span.length - lead - trail);
                return .{ .start = span.start + (span.length + lead - trail - length) / 2, .length = length };
            },
            .end => {
                const length = @max(least, span.length - 2 * trail);
                return .{ .start = span.start + (span.length - trail - length), .length = length };
            },
        }
    }
};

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

    try testing.expectEqual(Point{ .x = 100, .y = 124 }, place(button, menu, on(.bottom, .start), window));
    try testing.expectEqual(Point{ .x = 100, .y = 66 }, place(button, menu, on(.top, .start), window));
    try testing.expectEqual(Point{ .x = 144, .y = 100 }, place(button, menu, on(.right, .start), window));
    try testing.expectEqual(Point{ .x = 36, .y = 100 }, place(button, menu, on(.left, .start), window));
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
    const corner_button: Rect = .{ .x = 350, .y = 270, .w = 40, .h = 20 };
    try testing.expectEqual(Point{ .x = 330, .y = 236 }, place(corner_button, menu, below, window));
    const left: Anchor = .{ .to = .root, .side = .left, .gap = 4 };
    try testing.expectEqual(Point{ .x = 34, .y = 100 }, place(.{ .x = 10, .y = 100, .w = 20, .h = 20 }, menu, left, window));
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
    try testing.expectEqual(place(button, menu, below, window), placeSpaced(button, menu, below, window, .{}));
}

test spaced {
    const button: Rect = .{ .x = 100, .y = 100, .w = 40, .h = 20 };
    const menu: Size = .{ .w = 60, .h = 30 };
    const spacings = [_]Spacing{
        .{},
        .{ .margin = .{ .right = -12 } },
        .{ .margin = .{ .left = -12, .bottom = 3 } },
        .{ .margin = .{ .top = 3, .right = 2, .bottom = 5, .left = 1 }, .inset = .{ .top = 1, .right = 4, .bottom = 2, .left = 6 } },
        // What keeps more than the button is long, and what takes as much away.
        .{ .margin = .{ .top = 50, .right = 50, .bottom = 40, .left = 30 } },
        .{ .margin = .{ .top = -30, .right = -30, .bottom = -40, .left = -50 } },
    };
    for (spacings, 0..) |spacing, index| for (std.enums.values(Anchor.Side)) |side| for (std.enums.values(Anchor.Alignment)) |alignment| {
        const spec: Anchor = .{ .to = .root, .side = side, .alignment = alignment, .gap = 4 };
        const rect = spaced(button, spec, spacing);
        try testing.expect(rect.w >= 1 and rect.h >= 1);
        try testing.expectEqual(cornerSpaced(button, menu, side, alignment, spec.gap, spacing), corner(rect, menu, side, alignment, spec.gap));
        // A flip finds the opposite edges as far away, unless nothing was left
        // between them.
        if (index >= 4) continue;
        const flips: style.anchor.Flips = .of(if (alignment == .center) &.{if (side == .top or side == .bottom) .block else .@"inline"} else &.{ .block, .@"inline" });
        const turned = spec.flipped(flips);
        try testing.expectEqual(
            cornerSpaced(button, menu, turned.side, turned.alignment, spec.gap, spacing.flipped(flips)),
            corner(rect, menu, turned.side, turned.alignment, spec.gap),
        );
    };
    try testing.expectEqual(button, spaced(button, .{ .to = .root, .side = .left, .alignment = .end }, .{}));
    const point: Rect = .{ .x = 7, .y = 9 };
    try testing.expectEqual(point, spaced(point, .{ .to = .root }, .{}));
}
