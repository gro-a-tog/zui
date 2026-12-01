//! The style the cascade computes for one element: each property a sheet
//! read at run time can set, as the fields of the tape's columns that hold
//! it. `declared` reads what an element's body gave it back from its tape,
//! `agent` is zui's defaults, which are its user agent origin, and
//! `initial` is each property's initial value as CSS defines it, which
//! differs from zui's default for `flex-direction` and `align-items`.
//!
//! A `Value` is what one declaration says of one property: a value that
//! the cascade puts in place, or one of the CSS-wide keywords, which it
//! resolves (css-cascade-5 §defaulting-keywords).
//!
//! Modelled on `std.Target.Query` and how `resolveTargetQuery` in
//! std/zig/system.zig puts what a query sets over the native target: a
//! struct of every property with its value, and an overlay of what one
//! declaration sets, field by field, as `style.Look` is put over what an
//! element declared in looks.zig.

const std = @import("std");
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const text = @import("../../text.zig");
const Color = geometry.Color;
const Style = @This();

direction: style.Direction = .column,
align_main: style.AlignMain = .start,
align_cross: style.AlignCross = .start,
width: style.Sizing = .auto,
height: style.Sizing = .auto,
/// The padding alone, inside the border.
padding: geometry.Edges = .{},
gap: f32 = 0,
/// The weight of `flex-grow`, which grows the axes the cascade leaves
/// unsized, as `css.compile` maps it. Zero grows nothing.
grow: f32 = 0,
background: Color = .transparent,
gradient: ?style.Gradient = null,
border_widths: geometry.Edges = .{},
border_color: Color = .transparent,
radius: geometry.Corners = .{},
shadow: ?style.Shadow = null,
opacity: f32 = 1,
/// The inherited properties, null where no declaration of a sheet set
/// them, so that what the text scopes hand down stands.
color: ?Color = null,
font_size: ?f32 = null,
font_weight: ?text.Font.Weight = null,
line_height: ?f32 = null,

/// A property the cascade sets, one for each field.
pub const Property = enum(u8) {
    direction,
    align_main,
    align_cross,
    width,
    height,
    padding,
    gap,
    grow,
    background,
    gradient,
    border_widths,
    border_color,
    radius,
    shadow,
    opacity,
    color,
    font_size,
    font_weight,
    line_height,

    pub const count = @typeInfo(Property).@"enum".field_names.len;

    /// Whether CSS inherits it: whether `unset` means `inherit`
    /// (css-cascade-5 §inherit-initial).
    pub fn isInherited(property: Property) bool {
        return switch (property) {
            .color, .font_size, .font_weight, .line_height => true,
            else => false,
        };
    }

    /// The CSS property, or the properties, whose longhand it is, for a
    /// person reading what a sheet set.
    pub fn cssName(property: Property) []const u8 {
        return switch (property) {
            .direction => "flex-direction",
            .align_main => "justify-content",
            .align_cross => "align-items",
            .width => "width",
            .height => "height",
            .padding => "padding",
            .gap => "gap",
            .grow => "flex-grow",
            .background => "background-color",
            .gradient => "background-image",
            .border_widths => "border-width",
            .border_color => "border-color",
            .radius => "border-radius",
            .shadow => "box-shadow",
            .opacity => "opacity",
            .color => "color",
            .font_size => "font-size",
            .font_weight => "font-weight",
            .line_height => "line-height",
        };
    }
};

/// The properties each mapped CSS property sets, by its name as
/// `css.properties.mapped` has it. `cursor` sets the tape's targets, which
/// a restyle does not rebuild, so it sets none.
pub fn propertiesOf(name: []const u8) []const Property {
    const table = [_]struct { []const u8, []const Property }{
        .{ "align-items", &.{.align_cross} },
        .{ "background", &.{ .background, .gradient } },
        .{ "background-color", &.{.background} },
        .{ "background-image", &.{.gradient} },
        .{ "border", &.{ .border_widths, .border_color } },
        .{ "border-color", &.{.border_color} },
        .{ "border-radius", &.{.radius} },
        .{ "border-width", &.{.border_widths} },
        .{ "box-shadow", &.{.shadow} },
        .{ "color", &.{.color} },
        .{ "flex-direction", &.{.direction} },
        .{ "flex-grow", &.{.grow} },
        .{ "font-size", &.{.font_size} },
        .{ "font-weight", &.{.font_weight} },
        .{ "gap", &.{.gap} },
        .{ "height", &.{.height} },
        .{ "justify-content", &.{.align_main} },
        .{ "line-height", &.{.line_height} },
        .{ "opacity", &.{.opacity} },
        .{ "padding", &.{.padding} },
        .{ "width", &.{.width} },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, entry[0], name)) return entry[1];
    }
    return &.{};
}

/// What one declaration says of one property.
pub const Value = union(enum) {
    /// The property's initial value.
    initial,
    /// The parent's computed value.
    inherit,
    /// `inherit` for an inherited property, `initial` for the rest.
    unset,
    /// The value of the user agent origin, which is zui's default.
    revert,
    /// The value of the layers before the declaration's own.
    revert_layer,
    direction: style.Direction,
    align_main: style.AlignMain,
    align_cross: style.AlignCross,
    sizing: style.Sizing,
    edges: geometry.Edges,
    length: f32,
    color: Color,
    gradient: ?style.Gradient,
    corners: geometry.Corners,
    shadow: ?style.Shadow,
    weight: text.Font.Weight,

    /// The CSS-wide keyword `name` is, compared as CSS compares keywords,
    /// or null for any other value.
    pub fn keyword(name: []const u8) ?Value {
        const keywords = [_]struct { []const u8, Value }{
            .{ "initial", .initial },
            .{ "inherit", .inherit },
            .{ "unset", .unset },
            .{ "revert", .revert },
            .{ "revert-layer", .revert_layer },
        };
        for (keywords) |entry| {
            if (std.ascii.eqlIgnoreCase(entry[0], name)) return entry[1];
        }
        return null;
    }

    /// Whether it is a CSS-wide keyword, which the cascade resolves.
    pub fn isKeyword(value: Value) bool {
        return switch (value) {
            .initial, .inherit, .unset, .revert, .revert_layer => true,
            else => false,
        };
    }
};

/// zui's defaults, which are its user agent origin: the fields of a
/// `style.Box` that sets nothing, and no inherited property.
pub const agent: Style = .{};

/// Each property at its initial value, as the specification that defines
/// it says: `row` for `flex-direction`, `normal` for `justify-content` and
/// `align-items`, which in a flex container are `flex-start` and `stretch`,
/// `auto` sizes, and `medium` for `font-size`. zui keeps no `border-style`,
/// so a border's initial width is that of `border-style: none`, which
/// computes to 0 (css-backgrounds-3 §border-width), and the initial
/// `currentcolor` of `border-color` is the element's `color` once the
/// cascade knows it, and else black, the initial `color`.
pub const initial: Style = .{
    .direction = .row,
    .align_main = .start,
    .align_cross = .stretch,
    .color = .rgb(0x000000),
    .font_size = 16,
    .font_weight = .regular,
    .line_height = 0,
};

/// What the body of an element's view declared for the element at `node`,
/// read back from its tape: the layout and paint columns and its decor.
pub fn declared(tape: *const Tape, node: u32) Style {
    const nodes = tape.nodes.slice();
    const decor: ?Tape.Decor = if (tape.decorOf(node)) |found| tape.decors.items[found] else null;
    return fromColumns(nodes.items(.layout)[node], nodes.items(.paint)[node], decor);
}

/// The style that an element's layout and paint columns and its decor, or
/// none, hold.
pub fn fromColumns(layout: Tape.Layout, paint: Tape.Paint, decor: ?Tape.Decor) Style {
    var result: Style = .{
        .direction = layout.direction,
        .align_main = layout.align_main,
        .align_cross = layout.align_cross,
        .width = layout.width,
        .height = layout.height,
        .padding = inside(layout.padding, paint.border_widths),
        .gap = layout.gap,
        .background = paint.background,
        .border_widths = paint.border_widths,
        .border_color = paint.border_color,
        .radius = paint.radius,
    };
    if (decor) |found| {
        result.gradient = found.gradient;
        result.shadow = found.shadow;
        result.opacity = found.opacity;
    }
    return result;
}

/// The padding of an element whose content box is `insets` inside its edge
/// and whose border is `border` wide, which is what `style.Box.insets`
/// added the border to.
fn inside(insets: geometry.Edges, border: geometry.Edges) geometry.Edges {
    return .{
        .top = insets.top - border.top,
        .right = insets.right - border.right,
        .bottom = insets.bottom - border.bottom,
        .left = insets.left - border.left,
    };
}

/// The value of `property` in this style.
pub fn get(s: *const Style, property: Property) Value {
    return switch (property) {
        .direction => .{ .direction = s.direction },
        .align_main => .{ .align_main = s.align_main },
        .align_cross => .{ .align_cross = s.align_cross },
        .width => .{ .sizing = s.width },
        .height => .{ .sizing = s.height },
        .padding => .{ .edges = s.padding },
        .gap => .{ .length = s.gap },
        .grow => .{ .length = s.grow },
        .background => .{ .color = s.background },
        .gradient => .{ .gradient = s.gradient },
        .border_widths => .{ .edges = s.border_widths },
        .border_color => .{ .color = s.border_color },
        .radius => .{ .corners = s.radius },
        .shadow => .{ .shadow = s.shadow },
        .opacity => .{ .length = s.opacity },
        // An inherited property no sheet set reads as what it inherits.
        .color => if (s.color) |color| .{ .color = color } else .inherit,
        .font_size => if (s.font_size) |size| .{ .length = size } else .inherit,
        .font_weight => if (s.font_weight) |weight| .{ .weight = weight } else .inherit,
        .line_height => if (s.line_height) |height| .{ .length = height } else .inherit,
    };
}

/// Sets `property` to `value`, which is no keyword and of the kind the
/// property takes. `inherit` sets an inherited property back to what it
/// inherits.
pub fn set(s: *Style, property: Property, value: Value) void {
    switch (property) {
        .direction => s.direction = value.direction,
        .align_main => s.align_main = value.align_main,
        .align_cross => s.align_cross = value.align_cross,
        .width => s.width = value.sizing,
        .height => s.height = value.sizing,
        .padding => s.padding = value.edges,
        .gap => s.gap = value.length,
        .grow => s.grow = value.length,
        .background => s.background = value.color,
        .gradient => s.gradient = value.gradient,
        .border_widths => s.border_widths = value.edges,
        .border_color => s.border_color = value.color,
        .radius => s.radius = value.corners,
        .shadow => s.shadow = value.shadow,
        .opacity => s.opacity = value.length,
        .color => s.color = if (value == .inherit) null else value.color,
        .font_size => s.font_size = if (value == .inherit) null else value.length,
        .font_weight => s.font_weight = if (value == .inherit) null else value.weight,
        .line_height => s.line_height = if (value == .inherit) null else value.length,
    }
}

/// Whether two styles hold the same value of `property`.
pub fn eqlProperty(a: *const Style, b: *const Style, property: Property) bool {
    return std.meta.eql(a.get(property), b.get(property));
}

/// The layout column of an element of this style, over `base`, which keeps
/// what the cascade does not set: whether it scrolls.
pub fn layoutColumn(s: *const Style, base: Tape.Layout) Tape.Layout {
    var column = base;
    column.direction = s.direction;
    column.align_main = s.align_main;
    column.align_cross = s.align_cross;
    column.width = s.width;
    column.height = s.height;
    column.padding = .{
        .top = s.border_widths.top + s.padding.top,
        .right = s.border_widths.right + s.padding.right,
        .bottom = s.border_widths.bottom + s.padding.bottom,
        .left = s.border_widths.left + s.padding.left,
    };
    column.gap = s.gap;
    return column;
}

/// The paint column of an element of this style.
pub fn paintColumn(s: *const Style) Tape.Paint {
    return .{
        .background = s.background,
        .border_color = s.border_color,
        .border_widths = s.border_widths,
        .radius = s.radius,
    };
}

/// Whether an element of this style paints a shadow, a gradient or an
/// opacity, as `style.Box.hasDecor` says of a box.
pub fn hasDecor(s: *const Style) bool {
    return s.shadow != null or s.gradient != null or s.opacity != 1;
}

test declared {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const box: style.Box = .{ .padding = .all(3), .border = .{ .widths = .all(2), .color = .rgb(0x112233) }, .opacity = 0.5 };
    try tape.nodes.append(std.testing.allocator, .{
        .kind = .box,
        .parent = 0,
        .end = 1,
        .key = @fromBackingInt(1),
        .layout = .{ .direction = box.direction, .align_main = box.align_main, .align_cross = box.align_cross, .width = box.width, .height = box.height, .padding = box.insets(), .gap = box.gap, .scroll = box.scroll },
        .paint = .{ .background = box.background, .border_color = box.border.color, .border_widths = box.border.widths, .radius = box.radius },
        .payload = 0,
        .rect = undefined,
    });
    try tape.decors.append(std.testing.allocator, .init(0, box));
    const found = declared(&tape, 0);
    try std.testing.expectEqual(geometry.Edges.all(3), found.padding);
    try std.testing.expectEqual(geometry.Edges.all(2), found.border_widths);
    try std.testing.expectEqual(0.5, found.opacity);
    try std.testing.expectEqual(null, found.color);
    // What it declared, read back, lays out as it did.
    try std.testing.expectEqual(tape.nodes.items(.layout)[0], found.layoutColumn(tape.nodes.items(.layout)[0]));
}
