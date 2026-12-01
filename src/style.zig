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

/// What an element paints differently while the pointer or the keyboard is
/// on it. A null field keeps what the element declared. zui applies a look
/// by rewriting the element's record, so a look runs no body and no layout,
/// and so it has no field that layout reads.
pub const Look = struct {
    background: ?Color = null,
    border_color: ?Color = null,

    /// Whether the look changes anything.
    pub inline fn isSet(look: Look) bool {
        return look.background != null or look.border_color != null;
    }
};

/// One element. Layout fields first, then paint, then input.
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
    /// What it paints while the pointer is over it or over an element
    /// inside it.
    hover: Look = .{},
    /// What it paints from a press of the left button on it until the
    /// release, while the pointer stays on it. Only a `clickable` element
    /// is pressed. Where `hover` sets the same field, `active` wins.
    active: Look = .{},
    /// What it paints while it has the keyboard's focus. Where `hover` or
    /// `active` sets the same field, they win.
    focus: Look = .{},

    /// A press and a release of the pointer's left button on it are a click,
    /// which `Ui.wasClicked` reports.
    clickable: bool = false,
    /// It takes the keyboard's focus: from a press of the pointer's left
    /// button on it, and from the actions `focus_next` and `focus_prev`,
    /// which go through focusable elements in declaration order.
    focusable: bool = false,
    /// A wheel or a touchpad that scrolls over it reaches it, unless an
    /// element over it asks for scrolling too. `Ui.scrollDelta` reports it.
    scrollable: bool = false,
    /// While the focused element is this one or is inside it, the bindings
    /// of the keymap that name this context apply.
    key_context: Tape.Id = .none,

    /// Whether the element asks for anything past layout and paint, which is
    /// whether the tape keeps a `Tape.Target` for it.
    pub inline fn isTarget(box: Box) bool {
        return box.clickable or box.focusable or box.scrollable or box.key_context != .none or
            box.hover.isSet() or box.active.isSet() or box.focus.isSet();
    }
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
    /// What a row wider than the element does.
    overflow: Overflow = .visible,
    /// The most rows the text shows, or null for as many as it has. The
    /// rows past it are dropped, and with `overflow` set to `ellipsis` the
    /// last row shown ends in an ellipsis.
    max_lines: ?u32 = null,
    /// The element is as high as its rows. A text that wraps does so at the
    /// width this gives it, so it needs one that its content does not set:
    /// `fill`, `fixed`, `percent`, or a `fit` with a `max`.
    width: Sizing = .auto,

    /// What a row of text wider than its element does. A new width cuts the
    /// row again in layout, and runs no body.
    pub const Overflow = enum(u8) {
        /// It runs past the far edge.
        visible,
        /// It keeps the glyphs that fit with an ellipsis after them, from
        /// the text's own font.
        ellipsis,
    };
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
    try std.testing.expectEqual(Text.Overflow.visible, label.overflow);
    try std.testing.expectEqual(null, label.max_lines);
}
