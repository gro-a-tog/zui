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

/// Where children go along the direction when free space is left over:
/// CSS's `justify-content`. `start` is the start of the direction, which
/// `reverse` turns around, as CSS's `flex-start` is. Children that do not
/// fit start at the start whatever the alignment, as CSS's `safe` keyword
/// has it.
pub const AlignMain = enum(u3) {
    start,
    center,
    end,
    /// The free space goes between children, and a lone child starts at
    /// the start.
    space_between,
    /// Each child gets the same space on both its sides, so the space at
    /// either end is half of that between two children.
    space_around,
    /// The space at either end and between any two children is the same.
    space_evenly,
};

/// Where a child goes across the direction: CSS's `align-items`. `stretch`
/// gives a child that fits its content the whole of its line, and never
/// makes it smaller than its content.
pub const AlignCross = enum(u3) {
    start,
    center,
    end,
    stretch,
    /// The first baselines of the children that ask for it line up. Only a
    /// row has baselines across it, so in a column this is `start`.
    baseline,
    /// The last baselines line up, and the children go to the end of the
    /// line.
    last_baseline,
};

/// Where one child goes across the direction, over its parent's
/// `align_cross`: CSS's `align-self`.
pub const AlignSelf = enum(u3) {
    /// As its parent's `align_cross` says.
    auto,
    start,
    center,
    end,
    stretch,
    baseline,
    last_baseline,
};

/// Where the lines of a container that wraps go across the direction when
/// free space is left over: CSS's `align-content`. A container with one
/// line, or that does not wrap, gives the line the whole of its content box.
pub const AlignContent = enum(u3) {
    start,
    center,
    end,
    space_between,
    space_around,
    space_evenly,
    /// The free space goes to the lines in equal shares.
    stretch,
};

/// Whether children that do not fit along the direction start a new line:
/// CSS's `flex-wrap`.
pub const FlexWrap = enum(u2) {
    /// Every child stays on one line.
    nowrap,
    /// Lines follow each other from the start across the direction.
    wrap,
    /// Lines follow each other from the end across the direction.
    wrap_reverse,
};

/// What a fixed or percent size, a minimum and a maximum measure: CSS's
/// `box-sizing`.
pub const BoxSizing = enum(u1) {
    /// The border and the padding are inside the size.
    border_box,
    /// The border and the padding come on top of the size.
    content_box,
};

/// A length that may be a fraction of the parent's, or that layout settles.
pub const Length = union(enum) {
    /// What each field that takes a `Length` says.
    auto,
    /// In logical pixels.
    fixed: f32,
    /// A fraction of the parent's content box along the same axis, from 0
    /// to 1. A margin's is of the width, along both axes, as CSS has it.
    percent: f32,

    pub const zero: Length = .{ .fixed = 0 };

    /// Whether it is a length of zero, fixed or percent.
    pub inline fn isZero(length: Length) bool {
        return switch (length) {
            .auto => false,
            .fixed, .percent => |value| value == 0,
        };
    }
};

/// The space around an element's edge that its parent keeps clear of its
/// siblings: CSS's `margin`. A margin may be negative. An `auto` margin
/// takes what free space is left, in equal shares with the others.
pub const Margin = struct {
    top: Length = .zero,
    right: Length = .zero,
    bottom: Length = .zero,
    left: Length = .zero,

    /// The same length on every side.
    pub fn all(length: f32) Margin {
        return .{ .top = .{ .fixed = length }, .right = .{ .fixed = length }, .bottom = .{ .fixed = length }, .left = .{ .fixed = length } };
    }

    /// One length for the left and right sides, and one for the top and
    /// bottom.
    pub fn symmetric(horizontal: f32, vertical: f32) Margin {
        return .{ .top = .{ .fixed = vertical }, .right = .{ .fixed = horizontal }, .bottom = .{ .fixed = vertical }, .left = .{ .fixed = horizontal } };
    }

    /// Margins that take every bit of free space, which centers the element
    /// along both axes.
    pub const auto: Margin = .{ .top = .auto, .right = .auto, .bottom = .auto, .left = .auto };

    /// Whether every side is zero.
    pub inline fn isZero(margin: Margin) bool {
        return margin.top.isZero() and margin.right.isZero() and margin.bottom.isZero() and margin.left.isZero();
    }
};

/// What a child starts from along its parent's direction before it grows or
/// shrinks: CSS's `flex-basis`.
pub const Basis = union(enum) {
    /// The child's size along the direction, as `width` or `height` gives
    /// it, and its content where that is `fit`. A child that grows starts
    /// from nothing.
    auto,
    /// Its content, whatever its size says.
    content,
    /// In logical pixels.
    fixed: f32,
    /// A fraction of the parent's content box, from 0 to 1.
    percent: f32,
};

/// How a child grows into free space along its parent's direction and
/// shrinks when there is too little: CSS's `flex` shorthand. A child grows
/// and shrinks by these weights from its `basis`, between its minimum and
/// its maximum.
pub const Flex = struct {
    /// Its share of the free space by weight.
    grow: f32 = 0,
    /// How much of the space that is missing it gives up, by weight times
    /// its basis.
    shrink: f32 = 0,
    basis: Basis = .auto,

    /// CSS's `flex: auto`: grows and shrinks from its size.
    pub const auto: Flex = .{ .grow = 1, .shrink = 1 };
    /// CSS's initial `flex`: shrinks from its size and does not grow.
    pub const initial: Flex = .{ .shrink = 1 };

    /// CSS's `flex: <weight>`: grows and shrinks from nothing.
    pub fn weight(grow: f32) Flex {
        return .{ .grow = grow, .shrink = 1, .basis = .{ .fixed = 0 } };
    }
};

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

/// A border is painted inside the element's edge, and takes layout space
/// between that edge and the padding, as CSS lays a border out.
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

    /// Children run from the end of the direction: CSS's `row-reverse` and
    /// `column-reverse`.
    reverse: bool = false,
    wrap: FlexWrap = .nowrap,
    /// The space between two lines of a container that wraps.
    line_gap: f32 = 0,
    align_content: AlignContent = .stretch,
    /// Where it goes across its parent's direction, over the parent's
    /// `align_cross`.
    align_self: AlignSelf = .auto,
    /// How it grows and shrinks along its parent's direction. A `grow`
    /// size along the direction is `.weight` of its weight with no shrink,
    /// and it never gets smaller than its content.
    flex: Flex = .{},
    /// Where it goes among its siblings, which go in ascending order and,
    /// within one, in declaration order: CSS's `order`. Paint keeps
    /// declaration order.
    order: i32 = 0,
    margin: Margin = .{},
    /// Bounds on its size, which win over the size and, where they
    /// disagree, the minimum wins: CSS's `min-width` and its kin. `auto` is
    /// no maximum, and as a minimum, the content of a child that shrinks or
    /// grows from a basis below it, and nothing otherwise.
    min_width: Length = .auto,
    max_width: Length = .auto,
    min_height: Length = .auto,
    max_height: Length = .auto,
    /// Width over height, which gives a `fit` height from the width, or a
    /// `fit` width from a `fixed` height, never smaller than the content.
    /// Zero is none.
    aspect_ratio: f32 = 0,
    box_sizing: BoxSizing = .border_box,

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

    /// How far its content box is inside its edge on each side: its border
    /// and then its padding.
    pub inline fn insets(box: Box) geometry.Edges {
        const widths = box.border.widths;
        return .{
            .top = widths.top + box.padding.top,
            .right = widths.right + box.padding.right,
            .bottom = widths.bottom + box.padding.bottom,
            .left = widths.left + box.padding.left,
        };
    }

    /// Whether the element declares anything past rows and columns, which
    /// is whether the tape keeps a `Tape.Flexbox` for it.
    pub inline fn isFlexbox(box: Box) bool {
        return box.reverse or box.wrap != .nowrap or box.line_gap != 0 or box.align_content != .stretch or
            box.align_self != .auto or box.flex.grow != 0 or box.flex.shrink != 0 or box.flex.basis != .auto or
            box.order != 0 or !box.margin.isZero() or box.min_width != .auto or box.max_width != .auto or
            box.min_height != .auto or box.max_height != .auto or box.aspect_ratio != 0 or box.box_sizing != .border_box;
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
