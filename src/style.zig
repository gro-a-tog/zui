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

/// The axes along which a scroll container moves its children.
pub const Scroll = enum(u2) {
    none,
    vertical,
    horizontal,
    both,

    /// Whether it moves its children up and down.
    pub inline fn isVertical(scroll: Scroll) bool {
        return (@backingInt(scroll) & @backingInt(Scroll.vertical)) != 0;
    }

    /// Whether it moves its children left and right.
    pub inline fn isHorizontal(scroll: Scroll) bool {
        return (@backingInt(scroll) & @backingInt(Scroll.horizontal)) != 0;
    }
};

/// A border is painted inside the element's edge and takes no layout space.
pub const Border = struct {
    widths: geometry.Edges = .{},
    color: Color = .transparent,
};

/// A shadow under an element: the element's rounded rectangle, moved, grown
/// and blurred, as `box-shadow` is in CSS. It is drawn under the element
/// and is not cut away there, so a translucent background shows it.
pub const Shadow = struct {
    /// How far the shadow is moved from the element, in logical pixels.
    offset: geometry.Point = .{},
    /// How far the shadow fades past its edge, in logical pixels. The blur
    /// is a Gaussian whose standard deviation is half of this, as in CSS.
    blur: f32 = 0,
    /// How far the shadow's rectangle reaches past the element's on every
    /// side before the blur, in logical pixels. A rounded corner grows by
    /// as much. A negative spread shrinks the rectangle.
    spread: f32 = 0,
    color: Color = .rgba(0x00000040),
};

/// A background that changes from one color to another along a line, as
/// `linear-gradient` with two stops is in CSS. The line runs through the
/// element's center and is as long as it must be for the corners farthest
/// along it to take the two colors. Between them the colors mix with their
/// alpha multiplied in.
pub const Gradient = struct {
    /// Where the line points, in degrees clockwise from up: 0 runs from the
    /// bottom edge to the top, 90 from the left edge to the right, and 180
    /// from the top down.
    angle: f32 = 180,
    /// The color where the line starts.
    from: Color,
    /// The color where the line ends.
    to: Color,
};

/// What an element paints differently while the pointer or the keyboard is
/// on it. A null field keeps what the element declared. zui applies a look
/// by rewriting the element's record, so a look runs no body and no layout,
/// and so it has no field that layout reads.
pub const Look = struct {
    background: ?Color = null,
    border_color: ?Color = null,
    /// The color of the element's shadow. An element that declared no
    /// shadow gets none.
    shadow_color: ?Color = null,
    /// A gradient in place of the element's own gradient or background.
    gradient: ?Gradient = null,

    /// Whether the look changes anything.
    pub inline fn isSet(look: Look) bool {
        return look.background != null or look.border_color != null or
            look.shadow_color != null or look.gradient != null;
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
    /// A shadow under it, or none.
    shadow: ?Shadow = null,
    /// A background that changes along a line, drawn in place of
    /// `background`.
    gradient: ?Gradient = null,
    /// Multiplies the alpha of everything it and its children paint, from 0
    /// to 1. Each record takes it on its own, so where two children overlap,
    /// the one below shows through the one above.
    opacity: f32 = 1,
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
    /// A wheel or a touchpad that scrolls over it reaches its body, which
    /// `Ui.scrollDelta` reports, and zui moves nothing. An element over it
    /// that asks for scrolling too, or a scroll container inside it that
    /// can move along an axis of the scroll, takes that part first.
    scrollable: bool = false,
    /// While the focused element is this one or is inside it, the bindings
    /// of the keymap that name this context apply.
    key_context: Tape.Id = .none,

    /// Nothing its children paint shows outside its border, and the pointer
    /// reaches none of them there. On a slot, this clips the mounted view.
    clip: bool = false,
    /// Makes it a scroll container, which `Ui.scroll` opens: it clips its
    /// children, and a wheel or a touchpad that scrolls over it moves them
    /// along these axes. zui keeps how far, and no body runs for it. Along
    /// such an axis its content gives it no size unless it fits its content,
    /// so that `grow` makes it as large as its parent allows and no larger.
    /// A slot does not scroll.
    scroll: Scroll = .none,

    /// Whether the element asks for anything past layout and paint, which is
    /// whether the tape keeps a `Tape.Target` for it.
    pub inline fn isTarget(box: Box) bool {
        return box.clickable or box.focusable or box.scrollable or box.key_context != .none or
            box.hover.isSet() or box.active.isSet() or box.focus.isSet() or box.scroll != .none;
    }

    /// Whether the element paints a shadow, a gradient or an opacity, which
    /// is whether the tape keeps a `Tape.Decor` for it.
    pub inline fn hasDecor(box: Box) bool {
        return box.shadow != null or box.gradient != null or box.opacity != 1;
    }

    /// Whether the element clips its children, which is whether the tape
    /// keeps a `Tape.Clip` for it.
    pub inline fn isClip(box: Box) bool {
        return box.clip or box.scroll != .none;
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
