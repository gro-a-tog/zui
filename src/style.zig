//! What one element declares: how it sizes and arranges its children, and
//! what it paints. An options struct with its defaults in place, as
//! `std.json.ParseOptions` is.

const std = @import("std");
const geometry = @import("geometry.zig");
const Tape = @import("Tape.zig");
const text = @import("text.zig");
const Color = geometry.Color;

/// How an element sizes along one axis.
pub const Sizing = union(enum) {
    /// As large as its content and padding, between `min` and `max`.
    fit: struct { min: f32 = 0, max: f32 = std.math.inf(f32) },
    /// Along its parent's direction, a share of the parent's free space by
    /// weight. Across it, the whole of the parent's content box.
    grow: f32,
    /// A length in logical pixels.
    fixed: f32,
    /// A fraction of the parent's content box, from 0 to 1.
    percent: f32,

    pub const auto: Sizing = .{ .fit = .{} };
    pub const fill: Sizing = .{ .grow = 1 };
};

/// The axis an element's children follow.
pub const Direction = enum(u1) { column, row };

/// Where children go along the direction when free space is left over.
pub const AlignMain = enum(u2) { start, center, end, space_between };

/// Where a child goes across the direction. `stretch` gives a child that
/// fits its content the whole of the parent's content box.
pub const AlignCross = enum(u2) { start, center, end, stretch };

/// A border is painted inside the element's edge and takes no layout space.
pub const Border = struct {
    widths: geometry.Edges = .{},
    color: Color = .transparent,
};

/// One element. Layout fields first, then paint.
pub const Box = struct {
    /// Tells this element from its siblings across frames. A stateful
    /// element, a mounted view, and an element declared in a loop need one.
    id: Tape.Id = .none,

    direction: Direction = .column,
    width: Sizing = .auto,
    height: Sizing = .auto,
    padding: geometry.Edges = .{},
    /// The space between two children, along the direction.
    gap: f32 = 0,
    align_main: AlignMain = .start,
    align_cross: AlignCross = .start,

    background: Color = .transparent,
    border: Border = .{},
    radius: geometry.Corners = .{},
};

/// Where a text may start a new row besides its hard line breaks.
pub const Wrap = enum(u8) {
    /// Nowhere. A text wider than its element runs past the far edge.
    none,
    /// Where Unicode's line breaking algorithm allows, which in most scripts
    /// is between words. A word wider than the element runs past the edge.
    words,
};

/// One text element: what `Ui.write` and `Ui.print` take beside the text.
pub const Text = struct {
    /// Tells this element from its siblings across frames.
    id: Tape.Id = .none,

    font: text.Font = .{},
    /// The font size in logical pixels.
    size: f32 = 14,
    /// The distance from one baseline to the next in logical pixels, or null
    /// for what the font's metrics give. Whatever it has beyond the font's
    /// ascent and descent goes half above the text and half below.
    line_height: ?f32 = null,
    color: Color = .rgb(0x000000),
    wrap: Wrap = .none,
    /// The element is as high as its rows. A text that wraps does so at the
    /// width this gives it, so it needs one that its content does not set:
    /// `fill`, `fixed`, `percent`, or a `fit` with a `max`.
    width: Sizing = .auto,
};

test Sizing {
    const box: Box = .{ .width = .fill };
    try std.testing.expectEqual(Sizing{ .grow = 1 }, box.width);
    try std.testing.expectEqual(Sizing{ .fit = .{} }, box.height);
}

test Text {
    const label: Text = .{ .size = 18 };
    try std.testing.expectEqual(Wrap.none, label.wrap);
    try std.testing.expectEqual(text.Font{ .family = .sans }, label.font);
    try std.testing.expectEqual(Sizing{ .fit = .{} }, label.width);
}
