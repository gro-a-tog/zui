//! The style the cascade computes for one element: each property a sheet
//! read at run time can set, as the fields of the tape's columns and
//! records that hold it. `declared` reads what an element's body gave it
//! back from its tape, `agent` is zui's defaults, which are its user agent
//! origin, and `initial` is each property's initial value as CSS defines
//! it, which differs from zui's default for `flex-direction`,
//! `align-items`, `flex-shrink` and `box-sizing`.
//!
//! The properties past rows, columns and paint are CSS's longhands, as
//! `css.Longhands` names them, so that each cascades on its own: the gaps,
//! `flex`, the margins and the grid's are composed into the tape's fields
//! only when the style is written, as `css.compile` composes them into a
//! class. A flex container's gaps follow its computed direction, and a
//! grid's template is made of every longhand of the grid it computed.
//!
//! A `Value` is what one declaration says of one property: a value that
//! the cascade puts in place, or one of the CSS-wide keywords, which it
//! resolves (css-cascade-5 §defaulting-keywords).
//!
//! Modelled on `std.Target.Query` and how `resolveTargetQuery` in
//! std/zig/system.zig puts what a query sets over the native target: a
//! struct of every property with its value, and an overlay of what one
//! declaration sets, field by field, as `style.Look` is put over what an
//! element declared in looks.zig. `eqlDeep` follows `std.meta.eql` in
//! std/meta.zig, and compares what slices hold.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("../classes.zig");
const properties = @import("../properties.zig");
const geometry = @import("../../geometry.zig");
const grid = @import("../../layout/grid.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const text = @import("../../text.zig");
const Rules = @import("Rules.zig");
const Color = geometry.Color;
const Style = @This();

direction: style.Direction = .column,
align_main: style.AlignMain = .start,
align_cross: style.AlignCross = .start,
width: style.Sizing = .auto,
height: style.Sizing = .auto,
/// The padding alone, inside the border.
padding: geometry.Edges = .{},
/// CSS's `row-gap` and `column-gap`, which a flex container's direction
/// makes its `gap` and `line_gap`, and a grid's template its gutters.
row_gap: f32 = 0,
column_gap: f32 = 0,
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
display: classes.Display = .flex,
reverse: bool = false,
wrap: style.FlexWrap = .nowrap,
align_content: style.AlignContent = .stretch,
align_self: style.AlignSelf = .auto,
flex_grow: f32 = 0,
flex_shrink: f32 = 0,
flex_basis: style.Basis = .auto,
order: i32 = 0,
margin_top: style.Length = .zero,
margin_right: style.Length = .zero,
margin_bottom: style.Length = .zero,
margin_left: style.Length = .zero,
min_width: style.Length = .auto,
max_width: style.Length = .auto,
min_height: style.Length = .auto,
max_height: style.Length = .auto,
aspect_ratio: f32 = 0,
box_sizing: style.BoxSizing = .border_box,
grid_template_columns: classes.Tracks = .{},
grid_template_rows: classes.Tracks = .{},
grid_template_areas: []const []const u8 = &.{},
grid_auto_columns: []const grid.TrackSize = &.{grid.TrackSize.auto},
grid_auto_rows: []const grid.TrackSize = &.{grid.TrackSize.auto},
grid_auto_flow: classes.AutoFlow = .{},
justify_items: grid.SelfAlignment = .normal,
grid_align_items: grid.SelfAlignment = .normal,
grid_justify_content: grid.ContentAlignment = .normal,
grid_align_content: grid.ContentAlignment = .normal,
grid_column_start: grid.Line = .auto,
grid_column_end: grid.Line = .auto,
grid_row_start: grid.Line = .auto,
grid_row_end: grid.Line = .auto,
justify_self: grid.SelfAlignment = .auto,
transform: ?space.Mat4 = null,
transform_origin: style.Origin = .{},
transform_style: style.TransformStyle = .flat,
perspective: ?f32 = null,
perspective_origin: style.Origin = .{},
backface_visibility: style.BackfaceVisibility = .visible,
overflow_x: classes.Overflow = .visible,
overflow_y: classes.Overflow = .visible,
position: style.Position = .static,
inset_top: style.Length = .auto,
inset_right: style.Length = .auto,
inset_bottom: style.Length = .auto,
inset_left: style.Length = .auto,
z_index: ?i32 = null,

/// A property the cascade sets, one for each field.
pub const Property = enum(u8) {
    direction,
    align_main,
    align_cross,
    width,
    height,
    padding,
    row_gap,
    column_gap,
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
    display,
    reverse,
    wrap,
    align_content,
    align_self,
    flex_grow,
    flex_shrink,
    flex_basis,
    order,
    margin_top,
    margin_right,
    margin_bottom,
    margin_left,
    min_width,
    max_width,
    min_height,
    max_height,
    aspect_ratio,
    box_sizing,
    grid_template_columns,
    grid_template_rows,
    grid_template_areas,
    grid_auto_columns,
    grid_auto_rows,
    grid_auto_flow,
    justify_items,
    grid_align_items,
    grid_justify_content,
    grid_align_content,
    grid_column_start,
    grid_column_end,
    grid_row_start,
    grid_row_end,
    justify_self,
    transform,
    transform_origin,
    transform_style,
    perspective,
    perspective_origin,
    backface_visibility,
    overflow_x,
    overflow_y,
    position,
    inset_top,
    inset_right,
    inset_bottom,
    inset_left,
    z_index,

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
            .direction, .reverse => "flex-direction",
            .align_main, .grid_justify_content => "justify-content",
            .align_cross, .grid_align_items => "align-items",
            .grid_align_content => "align-content",
            .background => "background-color",
            .gradient => "background-image",
            .border_widths => "border-width",
            .border_color => "border-color",
            .radius => "border-radius",
            .shadow => "box-shadow",
            .wrap => "flex-wrap",
            .inset_top => "top",
            .inset_right => "right",
            .inset_bottom => "bottom",
            .inset_left => "left",
            inline else => |tag| comptime name: {
                var name: [@tagName(tag).len]u8 = @tagName(tag).*;
                std.mem.replaceScalar(u8, &name, '_', '-');
                const final = name;
                break :name &final;
            },
        };
    }
};

comptime {
    for (@typeInfo(Property).@"enum".field_names, @typeInfo(Style).@"struct".field_names) |property, field| {
        std.debug.assert(std.mem.eql(u8, property, field));
    }
}

/// The properties each mapped CSS property sets, by its name as
/// `css.properties.mapped` has it. `cursor` sets the tape's targets, which
/// a restyle does not rebuild, so it sets none.
pub fn propertiesOf(name: []const u8) []const Property {
    const table = [_]struct { []const u8, []const Property }{
        .{ "align-content", &.{ .align_content, .grid_align_content } },
        .{ "align-items", &.{ .align_cross, .grid_align_items } },
        .{ "align-self", &.{.align_self} },
        .{ "aspect-ratio", &.{.aspect_ratio} },
        .{ "backface-visibility", &.{.backface_visibility} },
        .{ "background", &.{ .background, .gradient } },
        .{ "background-color", &.{.background} },
        .{ "background-image", &.{.gradient} },
        .{ "border", &.{ .border_widths, .border_color } },
        .{ "border-color", &.{.border_color} },
        .{ "border-radius", &.{.radius} },
        .{ "border-width", &.{.border_widths} },
        .{ "box-shadow", &.{.shadow} },
        .{ "box-sizing", &.{.box_sizing} },
        .{ "color", &.{.color} },
        .{ "flex-direction", &.{ .direction, .reverse } },
        .{ "flex-flow", &.{ .direction, .reverse, .wrap } },
        .{ "flex-wrap", &.{.wrap} },
        .{ "font-size", &.{.font_size} },
        .{ "font-weight", &.{.font_weight} },
        .{ "height", &.{.height} },
        .{ "justify-content", &.{ .align_main, .grid_justify_content } },
        .{ "justify-self", &.{.justify_self} },
        .{ "line-height", &.{.line_height} },
        .{ "max-height", &.{.max_height} },
        .{ "max-width", &.{.max_width} },
        .{ "min-height", &.{.min_height} },
        .{ "min-width", &.{.min_width} },
        .{ "opacity", &.{.opacity} },
        .{ "order", &.{.order} },
        .{ "padding", &.{.padding} },
        .{ "perspective", &.{.perspective} },
        .{ "perspective-origin", &.{.perspective_origin} },
        .{ "position", &.{.position} },
        .{ "place-content", &.{ .align_content, .grid_align_content, .align_main, .grid_justify_content } },
        .{ "place-items", &.{ .align_cross, .grid_align_items, .justify_items } },
        .{ "place-self", &.{ .align_self, .justify_self } },
        .{ "transform", &.{.transform} },
        .{ "transform-origin", &.{.transform_origin} },
        .{ "transform-style", &.{.transform_style} },
        .{ "width", &.{.width} },
        .{ "z-index", &.{.z_index} },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, entry[0], name)) return entry[1];
    }
    return longhands.get(name) orelse &.{};
}

/// The properties of each CSS property that sets longhands, as
/// `css.longhandsOf` names them, whose names are those of the properties
/// here. `propertiesOf` reads it for a property its own table does not
/// list.
const longhands = std.StaticStringMap([]const Property).initComptime(list: {
    @setEvalBranchQuota(2_000_000);
    var count: usize = 0;
    for (properties.mapped) |entry| {
        if (classes.longhandsOf(entry.property).len != 0) count += 1;
    }
    var entries: [count]struct { []const u8, []const Property } = undefined;
    var at: usize = 0;
    for (properties.mapped) |entry| {
        const of = classes.longhandsOf(entry.property);
        if (of.len == 0) continue;
        var found: [of.len]Property = undefined;
        for (of, &found) |longhand, *property| property.* = @field(Property, @tagName(longhand));
        const final = found;
        entries[at] = .{ entry.property, &final };
        at += 1;
    }
    break :list entries;
});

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
    /// The value as if the declaration's style rule were not there.
    revert_rule,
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
    display: classes.Display,
    flag: bool,
    wrap: style.FlexWrap,
    align_content: style.AlignContent,
    align_self: style.AlignSelf,
    basis: style.Basis,
    integer: i32,
    size: style.Length,
    box_sizing: style.BoxSizing,
    tracks: classes.Tracks,
    areas: []const []const u8,
    track_sizes: []const grid.TrackSize,
    auto_flow: classes.AutoFlow,
    self_alignment: grid.SelfAlignment,
    content_alignment: grid.ContentAlignment,
    line: grid.Line,
    matrix: ?space.Mat4,
    origin: style.Origin,
    transform_style: style.TransformStyle,
    distance: ?f32,
    backface: style.BackfaceVisibility,
    overflow: classes.Overflow,
    position: style.Position,
    level: ?i32,

    /// The CSS-wide keyword `name` is, compared as CSS compares keywords,
    /// or null for any other value.
    pub fn keyword(name: []const u8) ?Value {
        const keywords = [_]struct { []const u8, Value }{
            .{ "initial", .initial },
            .{ "inherit", .inherit },
            .{ "unset", .unset },
            .{ "revert", .revert },
            .{ "revert-layer", .revert_layer },
            .{ "revert-rule", .revert_rule },
        };
        for (keywords) |entry| {
            if (std.ascii.eqlIgnoreCase(entry[0], name)) return entry[1];
        }
        return null;
    }

    /// Whether it is a CSS-wide keyword, which the cascade resolves.
    pub fn isKeyword(value: Value) bool {
        return switch (value) {
            .initial, .inherit, .unset, .revert, .revert_layer, .revert_rule => true,
            else => false,
        };
    }

    /// The value of a field of type `T`, which is not an inherited one.
    pub fn of(comptime T: type, field: T) Value {
        const tag = comptime kindOf(T);
        return @unionInit(Value, @tagName(tag), field);
    }

    /// The field of type `T` that this value, which is no keyword, holds.
    pub fn as(value: Value, comptime T: type) T {
        const tag = comptime kindOf(T);
        return @field(value, @tagName(tag));
    }

    /// The kind of value that a field of type `T` takes.
    fn kindOf(comptime T: type) std.meta.Tag(Value) {
        const kinds = .{
            .{ style.Direction, .direction },               .{ style.AlignMain, .align_main },
            .{ style.AlignCross, .align_cross },            .{ style.Sizing, .sizing },
            .{ geometry.Edges, .edges },                    .{ f32, .length },
            .{ Color, .color },                             .{ ?style.Gradient, .gradient },
            .{ geometry.Corners, .corners },                .{ ?style.Shadow, .shadow },
            .{ classes.Display, .display },                 .{ bool, .flag },
            .{ style.FlexWrap, .wrap },                     .{ style.AlignContent, .align_content },
            .{ style.AlignSelf, .align_self },              .{ style.Basis, .basis },
            .{ i32, .integer },                             .{ style.Length, .size },
            .{ style.BoxSizing, .box_sizing },              .{ classes.Tracks, .tracks },
            .{ []const []const u8, .areas },                .{ []const grid.TrackSize, .track_sizes },
            .{ classes.AutoFlow, .auto_flow },              .{ grid.SelfAlignment, .self_alignment },
            .{ grid.ContentAlignment, .content_alignment }, .{ grid.Line, .line },
            .{ ?space.Mat4, .matrix },                      .{ style.Origin, .origin },
            .{ style.TransformStyle, .transform_style },    .{ ?f32, .distance },
            .{ style.BackfaceVisibility, .backface },       .{ classes.Overflow, .overflow },
            .{ style.Position, .position },                 .{ ?i32, .level },
        };
        inline for (kinds) |kind| {
            if (kind[0] == T) return kind[1];
        }
        @compileError("no kind of value holds " ++ @typeName(T));
    }
};

/// zui's defaults, which are its user agent origin: the fields of a
/// `style.Box` that sets nothing, and no inherited property.
pub const agent: Style = .{};

/// Each property at its initial value, as the specification that defines
/// it says: `row` for `flex-direction`, `normal` for `justify-content` and
/// `align-items`, which in a flex container are `flex-start` and `stretch`,
/// `auto` sizes, 1 for `flex-shrink`, `content-box` for `box-sizing`, and
/// `medium` for `font-size`. zui keeps no `border-style`, so a border's
/// initial width is that of `border-style: none`, which computes to 0
/// (css-backgrounds-3 §border-width), and the initial `currentcolor` of
/// `border-color` is the element's `color` once the cascade knows it, and
/// else black, the initial `color`. The initial `display` is `inline`,
/// which zui lays out as its default until inline flow lands.
pub const initial: Style = .{
    .direction = .row,
    .align_main = .start,
    .align_cross = .stretch,
    .color = .rgb(0x000000),
    .font_size = 16,
    .font_weight = .regular,
    .line_height = 0,
    .flex_shrink = 1,
    .box_sizing = .content_box,
};

/// What the body of an element's view declared for the element at `node`,
/// read back from its tape: the layout and paint columns, its decor and
/// its records.
pub fn declared(tape: *const Tape, node: u32) Style {
    const nodes = tape.nodes.slice();
    const decor: ?Tape.Decor = if (tape.decorOf(node)) |found| tape.decors.items[found] else null;
    return fromColumns(nodes.items(.layout)[node], nodes.items(.paint)[node], decor).withRecords(.of(tape, node));
}

/// The style that an element's layout and paint columns and its decor, or
/// none, hold, with no record.
pub fn fromColumns(layout: Tape.Layout, paint: Tape.Paint, decor: ?Tape.Decor) Style {
    var result: Style = .{
        .direction = layout.direction,
        .align_main = layout.align_main,
        .align_cross = layout.align_cross,
        .width = layout.width,
        .height = layout.height,
        .padding = inside(layout.padding, paint.border_widths),
        .background = paint.background,
        .border_widths = paint.border_widths,
        .border_color = paint.border_color,
        .radius = paint.radius,
    };
    // A gap declared with no gap between lines reads as CSS's `gap`, so
    // that it stays between the children when a sheet turns the direction.
    result.row_gap = layout.gap;
    result.column_gap = layout.gap;
    if (layout.scroll != .none) {
        result.overflow_x = if (layout.scroll.isHorizontal()) .auto else .hidden;
        result.overflow_y = if (layout.scroll.isVertical()) .auto else .hidden;
    }
    if (decor) |found| {
        result.gradient = found.gradient;
        result.shadow = found.shadow;
        result.opacity = found.opacity;
    }
    return result;
}

/// Sets the row and column gaps from a flex container's gap along its
/// direction and between its lines.
fn setGaps(s: *Style, gap: f32, line_gap: f32) void {
    switch (s.direction) {
        .row => {
            s.column_gap = gap;
            s.row_gap = line_gap;
        },
        .column => {
            s.row_gap = gap;
            s.column_gap = line_gap;
        },
    }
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

/// What an element's records hold past its columns and decor: its flexbox,
/// its grid, its 3D record and its clip, each one or none.
pub const Records = struct {
    flexbox: ?Tape.Flexbox = null,
    grid: ?Tape.Grid = null,
    transform: ?Tape.Transform = null,
    clip: ?Tape.Clip = null,
    position: ?Tape.Position = null,

    /// The records of the element at `node`.
    pub fn of(tape: *const Tape, node: u32) Records {
        return .{
            .flexbox = if (find(Tape.Flexbox, tape.flexboxes.items, node)) |i| tape.flexboxes.items[i] else null,
            .grid = if (find(Tape.Grid, tape.grids.items, node)) |i| tape.grids.items[i] else null,
            .transform = if (tape.transformOf(node)) |i| tape.declaredTransforms()[i] else null,
            .clip = if (tape.clipOf(node)) |i| tape.clips.items[i] else null,
            .position = if (find(Tape.Position, tape.declaredPositions(), node)) |i| tape.declaredPositions()[i] else null,
        };
    }

    /// Whether two elements' records declare the same, whatever layout and
    /// paint wrote in them since.
    pub fn eql(a: Records, b: Records) bool {
        return std.meta.eql(a.flexbox, b.flexbox) and eqlGrid(a.grid, b.grid) and
            eqlTransform(a.transform, b.transform) and eqlClip(a.clip, b.clip) and std.meta.eql(a.position, b.position);
    }

    fn eqlGrid(a: ?Tape.Grid, b: ?Tape.Grid) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x.template == y.template and std.meta.eql(x.subgrid, y.subgrid) and std.meta.eql(x.column, y.column) and
            std.meta.eql(x.row, y.row) and x.justify_self == y.justify_self;
    }

    fn eqlTransform(a: ?Tape.Transform, b: ?Tape.Transform) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return std.meta.eql(x.matrix, y.matrix) and std.meta.eql(x.origin, y.origin) and x.style == y.style and
            std.meta.eql(x.perspective, y.perspective) and std.meta.eql(x.perspective_origin, y.perspective_origin) and
            x.backface == y.backface and x.transition == y.transition and x.animation == y.animation;
    }

    fn eqlClip(a: ?Tape.Clip, b: ?Tape.Clip) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x.scroll == y.scroll;
    }
};

/// The index of the record of the element at `node` in `records`, which
/// are in declaration order, or null when it has none.
fn find(comptime T: type, records: []const T, node: u32) ?usize {
    return std.sort.binarySearch(T, records, node, struct {
        fn order(key: u32, record: T) std.math.Order {
            return std.math.order(key, record.node);
        }
    }.order);
}

/// The style with what `records` hold over it.
pub fn withRecords(s: Style, records: Records) Style {
    var result = s;
    if (records.flexbox) |flexbox| {
        result.display = switch (flexbox.display) {
            inline else => |tag| @field(classes.Display, @tagName(tag)),
        };
        result.reverse = flexbox.reverse;
        result.wrap = flexbox.wrap;
        result.align_content = flexbox.align_content;
        result.align_self = flexbox.align_self;
        result.flex_grow = flexbox.flex.grow;
        result.flex_shrink = flexbox.flex.shrink;
        result.flex_basis = flexbox.flex.basis;
        result.order = flexbox.order;
        result.margin_top = flexbox.margin.top;
        result.margin_right = flexbox.margin.right;
        result.margin_bottom = flexbox.margin.bottom;
        result.margin_left = flexbox.margin.left;
        result.min_width = flexbox.min_width;
        result.max_width = flexbox.max_width;
        result.min_height = flexbox.min_height;
        result.max_height = flexbox.max_height;
        result.aspect_ratio = flexbox.aspect_ratio;
        result.box_sizing = flexbox.box_sizing;
        if (flexbox.line_gap != 0) {
            const along = if (s.direction == .row) s.column_gap else s.row_gap;
            result.setGaps(along, flexbox.line_gap);
        }
    }
    if (records.grid) |record| {
        if (record.template) |template| {
            if (result.display == .flex) result.display = .grid;
            result.grid_template_columns = .{ .parts = template.columns, .is_subgrid = record.subgrid.columns };
            result.grid_template_rows = .{ .parts = template.rows, .is_subgrid = record.subgrid.rows };
            result.grid_template_areas = template.areas;
            result.grid_auto_columns = template.auto_columns;
            result.grid_auto_rows = template.auto_rows;
            result.grid_auto_flow = .{ .flow = template.flow, .is_dense = template.is_dense };
            result.justify_items = template.justify_items;
            result.grid_align_items = template.align_items;
            result.grid_justify_content = template.justify_content;
            result.grid_align_content = template.align_content;
            result.row_gap = fixedOf(template.row_gap);
            result.column_gap = fixedOf(template.column_gap);
        }
        result.grid_column_start = record.column.start;
        result.grid_column_end = record.column.end;
        result.grid_row_start = record.row.start;
        result.grid_row_end = record.row.end;
        result.justify_self = record.justify_self;
    }
    if (records.transform) |transform| {
        result.transform = transform.matrix;
        result.transform_origin = transform.origin;
        result.transform_style = transform.style;
        result.perspective = transform.perspective;
        result.perspective_origin = transform.perspective_origin;
        result.backface_visibility = transform.backface;
    }
    if (records.position) |record| {
        result.position = record.position;
        result.inset_top = record.inset.top;
        result.inset_right = record.inset.right;
        result.inset_bottom = record.inset.bottom;
        result.inset_left = record.inset.left;
        result.z_index = record.z_index;
    }
    // The clip of an element whose `display` is `none` keeps the pointer
    // out, and clips nothing that shows.
    if (records.clip) |clip| if (clip.scroll == .none and result.display != .none) {
        result.overflow_x = .hidden;
        result.overflow_y = .hidden;
    };
    return result;
}

/// A gutter of a template as the cascade holds one: in pixels, and 0 for a
/// percentage, which no sheet gives a gap yet.
fn fixedOf(length: grid.Length) f32 {
    return switch (length) {
        .fixed => |pixels| pixels,
        .auto, .percent => 0,
    };
}

/// The value of `property` in this style.
pub fn get(s: *const Style, property: Property) Value {
    return switch (property) {
        // An inherited property no sheet set reads as what it inherits.
        .color => if (s.color) |color| .{ .color = color } else .inherit,
        .font_size => if (s.font_size) |size| .{ .length = size } else .inherit,
        .font_weight => if (s.font_weight) |weight| .{ .weight = weight } else .inherit,
        .line_height => if (s.line_height) |height| .{ .length = height } else .inherit,
        inline else => |tag| .of(@FieldType(Style, @tagName(tag)), @field(s, @tagName(tag))),
    };
}

/// Sets `property` to `value`, which is no keyword and of the kind the
/// property takes. `inherit` sets an inherited property back to what it
/// inherits.
pub fn set(s: *Style, property: Property, value: Value) void {
    switch (property) {
        .color => s.color = if (value == .inherit) null else value.color,
        .font_size => s.font_size = if (value == .inherit) null else value.length,
        .font_weight => s.font_weight = if (value == .inherit) null else value.weight,
        .line_height => s.line_height = if (value == .inherit) null else value.length,
        inline else => |tag| @field(s, @tagName(tag)) = value.as(@FieldType(Style, @tagName(tag))),
    }
}

/// Whether two styles hold the same value of `property`.
pub fn eqlProperty(a: *const Style, b: *const Style, property: Property) bool {
    return eqlDeep(a.get(property), b.get(property));
}

/// Whether `a` and `b` hold the same, with what each slice holds compared,
/// so that a list a sheet read equals the same list declared in Zig.
pub fn eqlDeep(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            inline for (info.field_names) |name| {
                if (!eqlDeep(@field(a, name), @field(b, name))) return false;
            }
            return true;
        },
        .@"union" => {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return switch (a) {
                inline else => |value, tag| eqlDeep(value, @field(b, @tagName(tag))),
            };
        },
        .pointer => |info| switch (info.size) {
            .slice => {
                if (a.len != b.len) return false;
                for (a, b) |x, y| if (!eqlDeep(x, y)) return false;
                return true;
            },
            else => return a == b,
        },
        .optional => {
            const some_a = a orelse return b == null;
            const some_b = b orelse return false;
            return eqlDeep(some_a, some_b);
        },
        else => return std.meta.eql(a, b),
    }
}

/// The layout column of an element of this style, over `base`, which keeps
/// what the cascade does not set.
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
    column.gap = s.flexGaps().gap;
    column.scroll = classes.overflowOf(s.overflow_x, s.overflow_y).scroll;
    return column;
}

/// The gap along the direction and between lines of a flex container of
/// this style. A grid container's gaps are its template's gutters alone.
fn flexGaps(s: *const Style) @TypeOf(classes.gapsOf(.row, 0, 0)) {
    if (s.display == .grid) return .{ .gap = 0, .line_gap = 0 };
    return s.flexGapsAlong(s.direction);
}

/// The gaps of this style along `direction`.
fn flexGapsAlong(s: *const Style, direction: style.Direction) @TypeOf(classes.gapsOf(.row, 0, 0)) {
    return classes.gapsOf(direction, s.row_gap, s.column_gap);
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

/// The longhands of the grid this style computed, for its template.
fn gridLonghands(s: *const Style) classes.Longhands {
    return .{
        .row_gap = s.row_gap,
        .column_gap = s.column_gap,
        .grid_template_columns = s.grid_template_columns,
        .grid_template_rows = s.grid_template_rows,
        .grid_template_areas = s.grid_template_areas,
        .grid_auto_columns = s.grid_auto_columns,
        .grid_auto_rows = s.grid_auto_rows,
        .grid_auto_flow = s.grid_auto_flow,
        .justify_items = s.justify_items,
        .grid_align_items = s.grid_align_items,
        .grid_justify_content = s.grid_justify_content,
        .grid_align_content = s.grid_align_content,
    };
}

/// The records an element of this style keeps, over `declared`, what its
/// body declared, and `current`, what the tape holds now, whose fields
/// that layout and paint write it keeps. A record the element declared
/// stays, at its defaults where this style sets none, so that putting the
/// declared records back never adds one. A grid's template that this
/// style composes anew is one of `rules`, which keeps it while the sheet
/// stands.
pub fn nextRecords(
    s: *const Style,
    gpa: Allocator,
    rules: *Rules,
    tape: *const Tape,
    node: u32,
    declared_style: *const Style,
    declared_records: Records,
    current: Records,
) Allocator.Error!Records {
    var result: Records = .{};
    var gaps = s.flexGaps();
    // A gap between lines that the sheet left as the body declared it is
    // the body's own, which a gap declared alone reads as across too.
    if (s.display != .grid and gaps.line_gap == declared_style.flexGapsAlong(s.direction).line_gap) {
        gaps.line_gap = if (declared_records.flexbox) |own| own.line_gap else 0;
    }
    const flexbox: Tape.Flexbox = .{
        .node = node,
        .display = s.display.box(),
        .reverse = s.reverse,
        .wrap = s.wrap,
        .line_gap = gaps.line_gap,
        .align_content = s.align_content,
        .align_self = s.align_self,
        .flex = .{ .grow = s.flex_grow, .shrink = s.flex_shrink, .basis = s.flex_basis },
        .order = s.order,
        .margin = .{ .top = s.margin_top, .right = s.margin_right, .bottom = s.margin_bottom, .left = s.margin_left },
        .min_width = s.min_width,
        .max_width = s.max_width,
        .min_height = s.min_height,
        .max_height = s.max_height,
        .aspect_ratio = s.aspect_ratio,
        .box_sizing = s.box_sizing,
    };
    if (declared_records.flexbox != null or !std.meta.eql(flexbox, Tape.Flexbox{ .node = node })) result.flexbox = flexbox;

    var record: Tape.Grid = .{
        .node = node,
        .column = .{ .start = s.grid_column_start, .end = s.grid_column_end },
        .row = .{ .start = s.grid_row_start, .end = s.grid_row_end },
        .justify_self = s.justify_self,
    };
    if (s.display == .grid) {
        const l = s.gridLonghands();
        const template = l.template();
        record.subgrid = l.subgrid();
        const own: ?*const grid.Template = if (declared_records.grid) |found| found.template else null;
        record.template = if (own != null and eqlDeep(own.?.*, template)) own else try rules.internTemplate(gpa, template);
    }
    if (current.grid) |held| {
        record.role = held.role;
        record.layout = held.layout;
        record.first = held.first;
        record.last = held.last;
    }
    const is_grid = record.template != null or record.subgrid.isAny() or record.justify_self != .auto or
        record.column.start != .auto or record.column.end != .auto or record.row.start != .auto or record.row.end != .auto;
    if (declared_records.grid != null or is_grid) result.grid = record;

    const has_box = s.display != .contents;
    const used = classes.overflowOf(s.overflow_x, s.overflow_y);
    const clips = used.clip or used.scroll != .none or s.display == .none;
    const groups = clips or s.opacity != 1;
    var transform: Tape.Transform = .{
        .node = node,
        .matrix = s.transform,
        .origin = s.transform_origin,
        .style = if (groups) .flat else s.transform_style,
        .perspective = s.perspective,
        .perspective_origin = s.perspective_origin,
        .backface = s.backface_visibility,
        .transition = if (declared_records.transform) |own| own.transition else null,
        .animation = if (declared_records.transform) |own| own.animation else null,
    };
    if (current.transform) |held| {
        transform.role = held.role;
        transform.outer = held.outer;
        transform.plane = held.plane;
    }
    const is_transformed = s.transform != null or s.transform_style != .flat or s.perspective != null or s.backface_visibility != .visible;
    if (declared_records.transform != null or (is_transformed and has_box)) result.transform = transform;

    if (declared_records.clip != null or (clips and has_box)) {
        const key = tape.nodes.items(.key)[node];
        var clip: Tape.Clip = .{ .node = node, .key = key, .parent = Tape.Clip.none, .scroll = used.scroll };
        // A clip that scrolls keeps its offset across restyles and renders,
        // as `Tape.appendClipAssumeCapacity` keeps it across renders.
        const held: ?Tape.Clip = current.clip orelse if (tape.clipByKey(key)) |_| null else last: {
            for (tape.last_clips.items) |last| if (last.key == key) break :last last;
            break :last null;
        };
        if (held) |found| {
            clip.parent = found.parent;
            clip.offset = found.offset;
            clip.rect = found.rect;
            clip.content = found.content;
            clip.list = found.list;
        }
        result.clip = clip;
    }

    const placed: Tape.Position = .{
        .node = node,
        .position = s.position,
        .inset = .{ .top = s.inset_top, .right = s.inset_right, .bottom = s.inset_bottom, .left = s.inset_left },
        .z_index = s.z_index,
    };
    if (declared_records.position != null or s.position != .static or s.z_index != null) result.position = placed;
    return result;
}

/// Writes `next` into the tape as the records of the element at `node`,
/// whose records are `current`: updates a record in place, adds one in
/// declaration order, and takes one away. The clips find the clip around
/// each again when one comes or goes.
pub fn writeRecords(tape: *Tape, gpa: Allocator, node: u32, next: Records, current: Records) Allocator.Error!void {
    if (next.flexbox) |record| {
        if (find(Tape.Flexbox, tape.flexboxes.items, node)) |i| tape.flexboxes.items[i] = record else {
            try tape.appendFlexbox(gpa, record);
            moveIntoPlace(Tape.Flexbox, tape.flexboxes.items);
        }
    } else if (current.flexbox != null) _ = tape.flexboxes.orderedRemove(find(Tape.Flexbox, tape.flexboxes.items, node).?);

    if (next.grid) |record| {
        if (find(Tape.Grid, tape.grids.items, node)) |i| tape.grids.items[i] = record else {
            try tape.appendGrid(gpa, record);
            moveIntoPlace(Tape.Grid, tape.grids.items);
        }
    } else if (current.grid != null) _ = tape.grids.orderedRemove(find(Tape.Grid, tape.grids.items, node).?);

    if (next.transform) |record| {
        if (tape.transformOf(node)) |i| tape.declaredTransforms()[i] = record else {
            try tape.appendTransform(gpa, record);
            moveIntoPlace(Tape.Transform, tape.declaredTransforms());
        }
    } else if (current.transform != null) _ = tape.transforms.?.orderedRemove(tape.transformOf(node).?);

    if (next.position) |record| {
        if (find(Tape.Position, tape.declaredPositions(), node)) |i| tape.positionScratch().?.records.items[i] = record else {
            try tape.appendPosition(gpa, record);
            moveIntoPlace(Tape.Position, tape.positionScratch().?.records.items);
        }
    } else if (current.position != null) {
        const placed = &tape.positionScratch().?.records;
        _ = placed.orderedRemove(find(Tape.Position, placed.items, node).?);
    }

    if (next.clip) |record| {
        if (tape.clipOf(node)) |i| {
            tape.clips.items[i].scroll = record.scroll;
        } else {
            try tape.clips.ensureUnusedCapacity(gpa, 1);
            tape.clips.appendAssumeCapacity(record);
            moveIntoPlace(Tape.Clip, tape.clips.items);
            findClipParents(tape);
        }
    } else if (current.clip != null) {
        _ = tape.clips.orderedRemove(tape.clipOf(node).?);
        findClipParents(tape);
    }
}

/// Puts back `saved`, what the element at `node` declared, over the
/// records it holds now. The records it declared stayed, so this takes
/// records away and writes others in place, and allocates nothing.
pub fn restoreRecords(tape: *Tape, node: u32, saved: Records) void {
    const current: Records = .of(tape, node);
    writeRecords(tape, undefined, node, saved, current) catch unreachable;
}

/// Moves the record that was just appended to `items`, which are in
/// declaration order before it, to its place in that order.
fn moveIntoPlace(comptime T: type, items: []T) void {
    const added = items[items.len - 1];
    const at = std.sort.lowerBound(T, items[0 .. items.len - 1], added.node, struct {
        fn order(key: u32, record: T) std.math.Order {
            return std.math.order(key, record.node);
        }
    }.order);
    std.mem.rotate(T, items[at..], items.len - 1 - at);
}

/// Finds the innermost clip around each clip again, as `Ui` finds it when
/// the body declares the clip: that of its nearest ancestor that clips.
fn findClipParents(tape: *Tape) void {
    const parents = tape.nodes.items(.parent);
    for (tape.clips.items) |*clip| {
        clip.parent = Tape.Clip.none;
        var at = clip.node;
        while (parents[at] != at) {
            at = parents[at];
            if (tape.clipOf(at)) |found| {
                clip.parent = found;
                break;
            }
        }
    }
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

const testing = std.testing;
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A sheet of every kind of property this lane maps, with no value a class
/// alone cannot compose, so that a class and a run-time rule of it must
/// lay out the same. A class sets a margin whole, so a second class gives
/// all four sides.
const mapped_sheet =
    \\.row { flex-direction: row; flex-wrap: wrap; gap: 4px 6px; align-content: center; width: 200px; padding: 2px }
    \\.item { margin: 3px auto 1px; flex: 1 0 20px; order: 2; align-self: flex-end; min-width: 10px; max-height: 40px; height: 30px; box-sizing: content-box }
    \\.first { order: -1; margin: 3px auto 1px 5px; aspect-ratio: 2 }
    \\.grid { display: grid; grid-template: "a b" 20px "c d" 30px / 1fr 2fr; column-gap: 5px; justify-items: center; width: 150px }
    \\.cell { grid-area: d; justify-self: end; width: 10px; height: 10px }
    \\.spin { transform: rotate(45deg) translateX(3px); transform-origin: left top; perspective: 300px; transform-style: preserve-3d; backface-visibility: hidden; width: 20px; height: 20px }
    \\.box { overflow: hidden; width: 30px; height: 30px; display: flow-root }
    \\.gone { display: none }
    \\.leaf { width: 12px; height: 8px }
    \\.moved { position: relative; top: 4px; left: -3px; z-index: 2 }
    \\.pinned { position: absolute; inset: auto 5px 6px auto }
;

const mapped_classes = classes.sheet(mapped_sheet);

/// The page both ways: each element given its class's box when `compiled`,
/// and its class's name for the window's sheet otherwise.
fn MappedPage(comptime compiled: bool) type {
    return struct {
        pub const Props = struct {};

        fn open(ui: *Ui, comptime names: []const []const u8) Ui.Node {
            if (compiled) {
                var box: style.Box = .{};
                inline for (names) |name| box = box.with(comptime mapped_classes.class(name).box);
                return ui.open(box);
            }
            const atoms = comptime list: {
                var list: [names.len]Tape.Class = undefined;
                for (names, &list) |name, *atom| atom.* = .named(name);
                const final = list;
                break :list &final;
            };
            return ui.open(.{ .classes = atoms });
        }

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{});
            defer ui.close(root);
            {
                const row = open(ui, &.{"row"});
                defer ui.close(row);
                ui.close(open(ui, &.{"item"}));
                ui.close(open(ui, &.{ "item", "first" }));
                ui.close(open(ui, &.{"item"}));
            }
            {
                const cells = open(ui, &.{"grid"});
                defer ui.close(cells);
                ui.close(open(ui, &.{"cell"}));
                ui.close(open(ui, &.{"leaf"}));
            }
            ui.close(open(ui, &.{"spin"}));
            {
                const box = open(ui, &.{"box"});
                defer ui.close(box);
                ui.close(open(ui, &.{"leaf"}));
            }
            {
                const gone = open(ui, &.{"gone"});
                defer ui.close(gone);
                ui.close(open(ui, &.{"leaf"}));
            }
            {
                const moved = open(ui, &.{ "box", "moved" });
                defer ui.close(moved);
                ui.close(open(ui, &.{ "leaf", "pinned" }));
            }
        }
    };
}

test "a run-time sheet sets the fields and lays out as the classes compiled from it" {
    try testing.expectEqual(0, mapped_classes.unmapped.len);
    var compiled: TestWindow = try .init(testing.allocator, testing.io, MappedPage(true), .{}, .{});
    defer compiled.deinit();
    try compiled.frame();
    var cascaded: TestWindow = try .init(testing.allocator, testing.io, MappedPage(false), .{}, .{ .sheet = mapped_sheet });
    defer cascaded.deinit();
    try cascaded.frame();
    const expected = &compiled.core.views.items(.tape)[0];
    const actual = &cascaded.core.views.items(.tape)[0];
    try testing.expectEqual(expected.nodes.len, actual.nodes.len);
    for (0..expected.nodes.len) |i| {
        const node: u32 = @intCast(i);
        const want = declared(expected, node);
        const got = declared(actual, node);
        inline for (@typeInfo(Style).@"struct".field_names) |name| {
            if (!eqlDeep(@field(want, name), @field(got, name))) {
                std.debug.print("element {d}: {s} differs\n", .{ node, name });
                return error.TestExpectedEqual;
            }
        }
        try testing.expectEqual(expected.nodes.items(.rect)[node], actual.nodes.items(.rect)[node]);
        try expectSameRecords(.of(expected, node), .of(actual, node));
    }
    // Margins, order, the grid's areas and display reached layout: the
    // first item went first with its left margin, the cell went to area
    // `d` at the end of its column, and the hidden element took no space.
    const rects = actual.nodes.items(.rect);
    try testing.expectEqual(2 + 5, rects[3].x);
    try testing.expect(rects[2].x > rects[3].x);
    try testing.expectEqual(rects[5].y + 20, rects[6].y);
    try testing.expectEqual(rects[5].x + 150, rects[6].x + rects[6].w);
    try testing.expectEqual(geometry.Rect{}, rects[12]);
    // The sheet gave the records the body never declared.
    try testing.expect(Records.of(actual, 8).transform.?.matrix != null);
    try testing.expectEqual(style.Scroll.none, Records.of(actual, 9).clip.?.scroll);
    try testing.expect(Records.of(actual, 11).clip != null);
    // The relative box moved by its insets, and the absolute leaf stands
    // inside its bottom right corner.
    try testing.expectEqual(rects[9].x - 3, rects[13].x);
    try testing.expectEqual(rects[13].x + 30 - 5 - 12, rects[14].x);
    try testing.expectEqual(rects[13].y + 30 - 6 - 8, rects[14].y);
    try testing.expectEqual(2, Records.of(actual, 13).position.?.z_index);
}

/// Expects records that declare the same, with the names and lists of a
/// grid compared by what they hold, since a class's are constants and a
/// sheet's are read at run time.
fn expectSameRecords(want: Records, got: Records) !void {
    try testing.expectEqual(want.flexbox, got.flexbox);
    try testing.expect(Records.eqlTransform(want.transform, got.transform));
    try testing.expectEqual(want.clip == null, got.clip == null);
    if (want.clip) |clip| try testing.expect(clip.scroll == got.clip.?.scroll and clip.parent == got.clip.?.parent);
    try testing.expectEqual(want.grid == null, got.grid == null);
    const record = want.grid orelse return;
    const other = got.grid.?;
    try testing.expect(eqlDeep(record.column, other.column) and eqlDeep(record.row, other.row));
    try testing.expect(record.justify_self == other.justify_self and std.meta.eql(record.subgrid, other.subgrid));
    try testing.expectEqual(record.template == null, other.template == null);
    if (record.template) |template| try testing.expect(eqlDeep(template.*, other.template.?.*));
}

/// A row whose children's gaps and sizes come from a sheet over what the
/// body declares.
const Declared = struct {
    pub const Props = struct {};

    pub fn render(_: *Declared, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .wrap = .wrap, .width = .{ .fixed = 50 }, .classes = &.{.named("lines")} });
        defer ui.close(row);
        for (0..3) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .classes = &.{.named("cell")} }));
    }
};

test "the cascade composes a gap by the direction the element computes" {
    // The body makes the row, which no class could know.
    var window: TestWindow = try .init(testing.allocator, testing.io, Declared, .{}, .{ .sheet = ".lines { row-gap: 3px; column-gap: 7px }" });
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[0];
    const rects = tape.nodes.items(.rect);
    try testing.expectEqual(7, tape.nodes.items(.layout)[0].gap);
    try testing.expectEqual(20 + 7, rects[2].x);
    // The third wraps to a line 3 below the first.
    try testing.expectEqual(10 + 3, rects[3].y);
    try testing.expectEqual(3, Records.of(tape, 0).flexbox.?.line_gap);
}

test "a sheet's records go when the sheet goes, and a sheet that styles the same lays nothing out" {
    var window: TestWindow = try .init(testing.allocator, testing.io, MappedPage(false), .{}, .{ .sheet = mapped_sheet });
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[0];
    try testing.expect(tape.grids.items.len != 0);
    const template = Records.of(tape, 5).grid.?.template.?;
    try window.setSheet(mapped_sheet, null);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(1, window.core.stats.layouts);
    // Another sheet of the same rules composes a template of its own.
    try testing.expect(Records.of(tape, 5).grid.?.template.? != template);
    try window.setSheet(null, null);
    try window.frame();
    try testing.expectEqual(0, tape.flexboxes.items.len);
    try testing.expectEqual(0, tape.grids.items.len);
    try testing.expectEqual(0, tape.declaredTransforms().len);
    try testing.expectEqual(0, tape.clips.items.len);
    try testing.expectEqual(0, tape.declaredPositions().len);
    try testing.expectEqual(0, tape.nodes.items(.rect)[12].w);
}

test "a warm frame allocates nothing while a sheet sets the grid, margins, transforms and clips" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, MappedPage(false), .{}, .{ .sheet = mapped_sheet });
    defer window.deinit();
    try window.frame();
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
    }
    try testing.expect(Records.of(&window.core.views.items(.tape)[0], 5).grid.?.template != null);
}

/// Two rows whose body declares a gap and no gap between lines.
const OwnGaps = struct {
    pub const Props = struct {};

    pub fn render(_: *OwnGaps, ui: *Ui, _: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        inline for (.{ "turned", "painted" }) |name| {
            const row = ui.open(.{ .gap = 30, .wrap = .wrap, .width = .{ .fixed = 50 }, .classes = &.{.named(name)} });
            defer ui.close(row);
            for (0..2) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } }));
        }
    }
};

test "a gap the body declares stays between the children when a sheet turns the direction" {
    var window: TestWindow = try .init(testing.allocator, testing.io, OwnGaps, .{}, .{ .sheet = ".turned { flex-direction: row; gap: 2px } .painted { background-color: #ff0000 }" });
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[0];
    // The body's gap is its style attribute, which wins over the rule's.
    try testing.expectEqual(30, tape.nodes.items(.layout)[1].gap);
    // A sheet that sets no gap leaves the body's gaps as they were.
    try testing.expectEqual(30, tape.nodes.items(.layout)[4].gap);
    try testing.expectEqual(0, Records.of(tape, 1).flexbox.?.line_gap);
    try testing.expectEqual(0, Records.of(tape, 4).flexbox.?.line_gap);
}
