//! The style the cascade computes for one element: each CSS longhand a
//! sheet read at run time can set, written into the tape's columns and
//! records only when the style is put. Groups that few elements set live
//! behind a pointer, null at zui's defaults, in an arena that `Styles`
//! resets before each restyle.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("../classes.zig");
const corners = @import("../corners.zig");
const logical = @import("../logical.zig");
const properties = @import("../properties.zig");
const geometry = @import("../../geometry.zig");
const grid = @import("../../layout/grid.zig");
const hit = @import("../../hit.zig");
const inline_layout = @import("../../layout/inline.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const text = @import("../../text.zig");
const scene = @import("../../scene.zig");
const text_decoration = @import("../../scene/text_decoration.zig");
const pictures = @import("../../image.zig");
const text_shadow = @import("../../scene/text_shadow.zig");
const fonts = @import("../fonts.zig");
const Rules = @import("Rules.zig");
const scrollbar = @import("../../scrollbar.zig");
const scroll = @import("../../scroll.zig");
pub const Spacing = @import("Spacing.zig");
pub const Wrapping = @import("Wrapping.zig");
pub const Emphasis = @import("Emphasis.zig");
const text_wrap = style.text_wrap;
const OverflowSides = text_wrap.text_overflow.Sides;
const Color = geometry.Color;
const Style = @This();

/// How many bytes a `Style` holds on a 64-bit target. The cascade computes,
/// copies and compares one for each element a sheet styles, so a field kept
/// inline costs every element of every restyle: two one-byte properties
/// here cost 0.51% of a class change through a sheet. A group that most
/// elements leave unset goes out of line. A commit that changes the size
/// sets this number and says why.
const style_size = 368;

comptime {
    if (@sizeOf(usize) == 8 and @sizeOf(Style) != style_size) @compileError(std.fmt.comptimePrint(
        "css.cascade.Style is {d} bytes, and style_size in src/css/cascade/Style.zig records {d}. Keep a group that most elements leave unset out of line, since a feature costs nothing where it is not used (AGENTS.md, \"Speed is the point\"). If the size must change, set style_size to {d} in the commit that changes it, and say why in its message.",
        .{ @sizeOf(Style), style_size, @sizeOf(Style) },
    ));
}

/// How many bytes a `Value` holds on a 64-bit target. Each declaration
/// keeps one, and the cascade resolves, copies and compares one for each
/// property it sets, so a wide kind costs every declaration. Such a kind
/// goes behind a pointer, as `clip_path` does, or into a kind of its own
/// that the rare cascade reads, as `calc_size` does. A commit that changes
/// the size sets this number and says why.
const value_size = 72;

comptime {
    if (@sizeOf(usize) == 8 and @sizeOf(Value) != value_size) @compileError(std.fmt.comptimePrint(
        "css.cascade.Style.Value is {d} bytes, and value_size in src/css/cascade/Style.zig records {d}. A feature costs nothing where it is not used (AGENTS.md, \"Speed is the point\"): put a wide kind of value behind a pointer or into a kind of its own. If the size must change, set value_size to {d} in the commit that changes it, and say why in its message.",
        .{ @sizeOf(Value), value_size, @sizeOf(Value) },
    ));
}

direction: style.Direction = .column,
align_main: style.AlignMain = .start,
align_cross: style.AlignCross = .start,
/// The width and the height, whose `Size` the cascade takes as one value
/// with what a percent adds, which `lengths` holds.
width: style.Sizing = .auto,
height: style.Sizing = .auto,
/// The padding alone, inside the border.
padding: geometry.Edges = .{},
/// CSS's `row-gap` and `column-gap`, which a flex container's direction
/// makes its `gap` and `line_gap`, and a grid's template its gutters.
row_gap: style.Distance = .{},
column_gap: style.Distance = .{},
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
/// What `align-items`, `justify-content` and `align-content` give a grid
/// container, which a flex container's sheet sets too, and the alignments
/// of a grid's items.
justify_items: classes.JustifyItems = .{},
grid_align_items: grid.SelfAlignment = .normal,
grid_justify_content: grid.ContentAlignment = .normal,
grid_align_content: grid.ContentAlignment = .normal,
justify_self: grid.SelfAlignment = .auto,
overflow_x: classes.Overflow = .visible,
overflow_y: classes.Overflow = .visible,
/// The style of each side of a border, and its color, or null where the
/// side takes `border_color`.
border_top_style: style.BorderStyle = .solid,
border_right_style: style.BorderStyle = .solid,
border_bottom_style: style.BorderStyle = .solid,
border_left_style: style.BorderStyle = .solid,
border_top_color: ?Color = null,
border_right_color: ?Color = null,
border_bottom_color: ?Color = null,
border_left_color: ?Color = null,
float: style.Float = .none,
clear: style.Clear = .none,
/// The shape of the pointer over the element, which its target and its
/// element's payload hold.
cursor: style.Cursor = .auto,
/// Where a paragraph puts its lines, which only an element that
/// `Ui.openParagraph` opened reads, and where an element inside a
/// paragraph stands on its line.
text_align: inline_layout.TextAlign = .start,
vertical_align: inline_layout.VerticalAlign = .baseline,
/// What CSS's `direction` gives the texts inside the element, as
/// `Ui.styleDirection` declares it, or null for what the elements around
/// hand down: it inherits, as `color` does.
text_direction: ?text.bidi.Direction = null,
/// What CSS's `unicode-bidi` asks of the paragraph the element opens, or
/// of its inline box when it opens none (css-writing-modes-4 §2.2).
unicode_bidi: text.bidi.UnicodeBidi = .normal,
/// The rare groups, each null while every field of it is at zui's
/// default. `rare` reads one.
grid_template: ?*const GridTemplate = null,
grid_lines: ?*const GridLines = null,
transforms: ?*const Transforms = null,
layers: ?*const Layers = null,
placement: ?*const Placement = null,
table: ?*const Table = null,
text_spacing: ?*const Spacing = null,
/// What a percentage of each margin, limit and the basis adds, and the
/// shares of the padding, as `style.Lengths` holds them, or null while
/// every one is zero. Each part goes with the property whose field holds
/// the rest, which `get` and `set` take together as one `style.Mixed` value
/// or `Size`.
lengths: ?*const style.Lengths = null,

/// The template of a grid container, which its longhands set one by one:
/// CSS's `grid-template-*`, `grid-auto-*`, `grid-lanes-*` and
/// `fit-tolerance`.
pub const GridTemplate = struct {
    grid_template_columns: classes.Tracks = .{},
    grid_template_rows: classes.Tracks = .{},
    grid_template_areas: []const []const u8 = &.{},
    grid_auto_columns: []const grid.TrackSize = &.{grid.TrackSize.auto},
    grid_auto_rows: []const grid.TrackSize = &.{grid.TrackSize.auto},
    grid_auto_flow: classes.AutoFlow = .{},
    grid_lanes_direction: classes.LanesDirection = .{},
    grid_lanes_pack: classes.LanesPack = .normal,
    fit_tolerance: classes.FitTolerance = .normal,
    /// What `fit-tolerance: normal` is.
    lanes_em: f32 = 16,
};

/// Where an item goes in its grid: the lines of CSS's `grid-column` and
/// `grid-row`.
pub const GridLines = struct {
    grid_column_start: grid.Line = .auto,
    grid_column_end: grid.Line = .auto,
    grid_row_start: grid.Line = .auto,
    grid_row_end: grid.Line = .auto,
};

/// The properties of css-transforms-2 that move an element's plane.
pub const Transforms = struct {
    transform: ?space.Mat4 = null,
    /// The whole transform where it takes shares of the element's box, of
    /// which `transform` holds the functions before the first.
    sized_transform: ?*const style.SizedTransform = null,
    transform_origin: style.Pivot = .{},
    transform_style: style.TransformStyle = .flat,
    perspective: ?f32 = null,
    perspective_origin: style.Pivot = .{},
    backface_visibility: style.BackfaceVisibility = .visible,
    /// The individual transforms, null for `none`, and the box their origin
    /// and shares are of, as `style.Individual` holds them.
    translate: ?style.Translate = null,
    rotate: ?style.Rotate = null,
    scale: ?style.Scale = null,
    transform_box: style.TransformBox = .view_box,
    will_change: style.WillChange = .none,
    /// What a name for a view transition makes the element.
    view_transition_name: style.WillChange = .none,
    /// `zoom`, which `zoom.zig` takes up once the cascade computed the element.
    zoom: f32 = 1,
    /// The motion path and where along it, which `style.Offset` and
    /// `style.Individual.distance` hold: null for `none`, `auto` and
    /// `normal`.
    offset_path: ?*const style.Offset.Path = null,
    offset_distance: style.paint.AnyDistance = .{},
    offset_rotate: style.Offset.Rotation = .{},
    offset_anchor: ?style.paint.AnyPosition = null,
    offset_position: style.Offset.Start = .normal,
};

/// The longhands of layers that fewer elements set than set a background:
/// the rest of a mask's lists, a background's attachment, blend mode and
/// position by axis, a border image, the border of a mask, and a picture's
/// look. Kept apart from `Layers`, since copying and comparing them there
/// cost the benchmark's `gradients radius` scene 3.7% more instructions.
pub const MoreLayers = struct {
    mask_clip: []const style.paint.BoxEdge = &.{},
    mask_origin: []const style.paint.BoxEdge = &.{},
    mask_mode: []const style.paint.MaskMode = &.{},
    mask_composite: []const style.paint.Composite = &.{},
    background_attachment: []const style.paint.Attachment = &.{},
    background_blend_mode: []const style.Blend = &.{},
    background_position_x: []const style.paint.AnyDistance = &.{},
    background_position_y: []const style.paint.AnyDistance = &.{},
    border_image_source: style.paint.Image = .none,
    border_image_slice: classes.Slice = .{},
    border_image_width: classes.ImageWidths = @splat(.{ .times = 1 }),
    border_image_outset: classes.ImageWidths = @splat(.{ .times = 0 }),
    border_image_repeat: classes.ImageRepeats = .{},
    mask_border_source: style.paint.Image = .none,
    mask_border_slice: classes.Slice = .none,
    mask_border_width: classes.ImageWidths = @splat(.auto),
    mask_border_outset: classes.ImageWidths = @splat(.{ .times = 0 }),
    mask_border_repeat: classes.ImageRepeats = .{},
    mask_border_mode: style.paint.MaskMode = .alpha,
    /// A picture's look, each null where no sheet sets it and the picture
    /// keeps the look its body declared.
    object_fit: ?pictures.Fit = null,
    object_position: ?style.paint.AnyPosition = null,
    object_view_box: ?*const style.Shape = null,
    image_rendering: ?style.paint.Rendering = null,
    /// `clip`, or null for `auto`.
    clip: ?*const style.ClipPath = null,
    image_orientation: ?pictures.Store.Turn = null,
    /// The superellipse parameter of each corner, 1 for a round one.
    corner_top_left_shape: f32 = 1,
    corner_top_right_shape: f32 = 1,
    corner_bottom_right_shape: f32 = 1,
    corner_bottom_left_shape: f32 = 1,
    border_shape: ?*const style.paint.BorderShape = null,
};

/// The background and mask layers, as their longhands give them, the
/// effects of `style/paint.zig` that draw an element into a texture first,
/// its outline, and the lines and shadows of the text inside, which few
/// elements draw either.
pub const Layers = struct {
    /// The background layers the element's body declared, which no sheet
    /// sets: a sheet's layers come from the longhands after it, and stand
    /// in their place once a sheet gives an image.
    backgrounds: []const style.Background = &.{},
    /// The shadows of `box-shadow` after the first, which `shadow` holds.
    more_shadows: []const style.Shadow = &.{},
    background_image: []const style.paint.Image = &.{},
    background_size: []const style.paint.LayerSize = &.{},
    background_position: []const style.paint.AnyPosition = &.{},
    background_repeat: []const classes.Repeats = &.{},
    background_clip: []const style.paint.BoxEdge = &.{},
    background_origin: []const style.paint.BoxEdge = &.{},
    clip_path: ?*const style.ClipPath = null,
    filter: []const style.Filter = &.{},
    backdrop_filter: []const style.Filter = &.{},
    /// The images the element's body declared, its mask, its border image
    /// and the border of its mask, each of which a sheet's stands in place
    /// of, as `backgrounds` does for layers.
    images: ?*const style.Images = null,
    mask_image: []const style.paint.Image = &.{},
    mask_size: []const style.paint.LayerSize = &.{},
    mask_position: []const style.paint.AnyPosition = &.{},
    mask_repeat: []const classes.Repeats = &.{},
    /// The scrollbars of a scroll container, which few elements set, out of
    /// line.
    scrollbars: ?*const Scrollbars = null,
    /// How a scroll container scrolls and where it rests, out of line.
    scrolling: ?*const Scrolling = null,
    /// The rare group of the rarer longhands, which a group holds as the
    /// style holds this one.
    more_layers: ?*const MoreLayers = null,
    blend: style.Blend = .normal,
    /// `isolate`, or `normal` for `isolation: auto`.
    isolation: style.Blend = .normal,
    /// The parts of an outline, which draws only with a style.
    outline_width: f32 = 3,
    outline_style: style.BorderStyle = .none,
    outline_color: ?Color = null,
    /// Null for `inset`, which draws the outline inside the border box.
    outline_offset: ?f32 = 0,
    /// The lines the element draws across the text inside it, as
    /// `style.TextDecoration` holds them. A null color is `currentcolor`, kept
    /// so that the lines follow the text's color. The three properties CSS
    /// inherits are null where the element takes what its ancestors hand down.
    text_decoration_line: style.text_decoration.Lines = .none,
    text_decoration_style: style.text_decoration.LineStyle = .solid,
    text_decoration_color: ?Color = null,
    text_decoration_thickness: style.text_decoration.Thickness = .auto,
    text_decoration_inset: style.text_decoration.Inset = .zero,
    text_underline_offset: ?style.text_decoration.Offset = null,
    text_underline_position: ?style.text_decoration.UnderlinePosition = null,
    text_decoration_skip_ink: ?style.text_decoration.SkipInk = null,
    /// What css-display-3's `visibility` (§4) gives the element, as
    /// `Ui.styleVisibility` declares it, or null to inherit. It lives here,
    /// since a field more in the style itself slowed the cascade's reads.
    visibility: ?style.Visibility = null,
    /// What css-ui-4's `pointer-events` (§6.2) gives the element, or null to
    /// inherit.
    pointer_events: ?style.PointerEvents = null,
    /// The shadows of css-text-decor-3 §4 that the texts inside the element
    /// cast, null to inherit and empty for `none`. A null color is
    /// `currentcolor`, which paint takes from the text. It shares the group of
    /// the decoration's lines, since a group of its own made each `Style` a
    /// pointer larger.
    text_shadow: ?[]const text_shadow.Shadow = null,

    /// Whether each part of the outline but its style has its initial value.
    pub fn isOutlineInitial(l: *const Layers) bool {
        const initial_layers: Layers = .{};
        const offset = l.outline_offset orelse return false;
        return l.outline_width == initial_layers.outline_width and l.outline_color == null and offset == initial_layers.outline_offset.?;
    }

    /// The field here of each field of `style.TextDecoration`.
    const decoration_fields = .{
        .line = "text_decoration_line",
        .style = "text_decoration_style",
        .color = "text_decoration_color",
        .thickness = "text_decoration_thickness",
        .inset = "text_decoration_inset",
        .underline_offset = "text_underline_offset",
        .underline_position = "text_underline_position",
        .skip_ink = "text_decoration_skip_ink",
    };

    /// The decoration these fields declare, or null when they declare none
    /// and hand down nothing.
    pub fn decoration(l: *const Layers) ?style.TextDecoration {
        var own: style.TextDecoration = .{};
        inline for (@typeInfo(style.TextDecoration).@"struct".field_names) |name| {
            @field(own, name) = @field(l, @field(decoration_fields, name));
        }
        return if (std.meta.eql(own, style.TextDecoration{})) null else own;
    }

    /// Whether `decoration` gives the same for both, without making either.
    pub fn isDecoratedAs(l: *const Layers, other: *const Layers) bool {
        if (l == other) return true;
        inline for (@typeInfo(style.TextDecoration).@"struct".field_names) |name| {
            const field = @field(decoration_fields, name);
            if (!std.meta.eql(@field(l, field), @field(other, field))) return false;
        }
        return true;
    }

    /// Whether these fields paint as `other`'s: all of them are equal but
    /// `pointer_events`, which paints nothing.
    inline fn paintsAs(l: *const Layers, other: *const Layers) bool {
        if (eqlDeep(l.*, other.*)) return true;
        return l.pointer_events != other.pointer_events and l.eqlButPointer(other);
    }

    noinline fn eqlButPointer(l: *const Layers, other: *const Layers) bool {
        var like = l.*;
        like.pointer_events = other.pointer_events;
        return eqlDeep(like, other.*);
    }
};

/// How an element is placed, its insets, and its level: css-position-3's
/// properties and `z-index`.
pub const Placement = struct {
    position: style.Position = .static,
    /// Each inset with what a percentage of it adds.
    inset_top: style.Mixed(style.Length) = .{ .length = .auto },
    inset_right: style.Mixed(style.Length) = .{ .length = .auto },
    inset_bottom: style.Mixed(style.Length) = .{ .length = .auto },
    inset_left: style.Mixed(style.Length) = .{ .length = .auto },
    z_index: ?i32 = null,

    /// What each inset adds to its percentage, as `style.Lengths` holds it.
    fn offsets(p: *const Placement) geometry.Edges {
        return .{ .top = p.inset_top.offset, .right = p.inset_right.offset, .bottom = p.inset_bottom.offset, .left = p.inset_left.offset };
    }

    /// What gives each inset in the place of its percentage.
    fn calculations(p: *const Placement) style.CalculatedSides {
        return .{ .top = p.inset_top.calculation, .right = p.inset_right.calculation, .bottom = p.inset_bottom.calculation, .left = p.inset_left.calculation };
    }

    /// Whether an inset is not `auto`.
    fn hasInset(p: *const Placement) bool {
        return p.inset_top.length != .auto or p.inset_right.length != .auto or p.inset_bottom.length != .auto or p.inset_left.length != .auto;
    }
};

/// What a table, a part of one or a caption reads, as the fields of
/// `style.Box` of the same names say. A cell takes `vertical_align` for
/// where its content sits. A field that CSS inherits is null where the
/// element takes what the element around it hands down. As rare, and so here
/// too, is the size that a box whose size is contained takes for its
/// content, or null for none.
pub const Table = struct {
    table_layout: style.TableLayout = .auto,
    border_collapse: ?style.BorderCollapse = null,
    border_spacing: ?style.BorderSpacing = null,
    caption_side: ?style.CaptionSide = null,
    empty_cells: ?style.EmptyCells = null,
    contain_intrinsic_width: style.IntrinsicSize.Extent = .none,
    contain_intrinsic_height: style.IntrinsicSize.Extent = .none,
    /// The columns and the breaks, which few elements set, out of line. A
    /// style that has them has `lengths` too, which every element looks for.
    columns: ?*const Columns = null,
    /// What the lines beside a float wrap around, out of line as the columns
    /// are, and with `lengths` too.
    float_shape: ?*const FloatShape = null,
    /// The lines in the gaps of a container, out of line as the columns are,
    /// and with `lengths` too.
    gap_rules: ?*const GapRules = null,
    /// What the element declares of its anchors, out of line.
    anchoring: ?*const Anchoring = null,
};

/// The properties of css-shapes-1, as `style.FloatShape` holds them, with
/// null for `none`.
pub const FloatShape = struct {
    shape_outside: ?*const style.FloatShape.Outside = null,
    shape_margin: style.paint.AnyDistance = .{},
    shape_image_threshold: f32 = 0,

    /// What a tape keeps of them for an element of the style `s`, or null for
    /// a float whose lines wrap around its margin box.
    fn declared(group: *const FloatShape, s: *const Style, rules: *const Rules) ?style.FloatShape {
        const outside = group.shape_outside orelse return null;
        var shape: style.FloatShape = .{ .outside = outside.*, .margin = group.shape_margin };
        if (outside.* == .image) shape.threshold = group.shape_image_threshold;
        if (outside.hasCorners()) {
            var contour = contourOf(s.rare(.more_layers), rules, s.radius);
            contour.border_shape = null;
            shape.corners = .{ .radius = s.radius, .contour = contour };
        }
        return shape;
    }
};

/// The properties of css-gaps-1, as `style.gap_rules` holds them. `gap_ink`
/// is the color of a line that names none.
pub const GapRules = struct {
    column_rule_width: gap_rules.List(f32) = initial_rule.widths,
    column_rule_style: gap_rules.List(style.BorderStyle) = initial_rule.styles,
    column_rule_color: gap_rules.List(?Color) = initial_rule.colors,
    column_rule_break: gap_rules.Break = .normal,
    column_rule_visibility_items: gap_rules.Visibility = .normal,
    column_rule_inset_cap_start: gap_rules.Inset = .zero,
    column_rule_inset_cap_end: gap_rules.Inset = .zero,
    column_rule_inset_junction_start: gap_rules.Inset = .zero,
    column_rule_inset_junction_end: gap_rules.Inset = .zero,
    row_rule_width: gap_rules.List(f32) = initial_rule.widths,
    row_rule_style: gap_rules.List(style.BorderStyle) = initial_rule.styles,
    row_rule_color: gap_rules.List(?Color) = initial_rule.colors,
    row_rule_break: gap_rules.Break = .normal,
    row_rule_visibility_items: gap_rules.Visibility = .normal,
    row_rule_inset_cap_start: gap_rules.Inset = .zero,
    row_rule_inset_cap_end: gap_rules.Inset = .zero,
    row_rule_inset_junction_start: gap_rules.Inset = .zero,
    row_rule_inset_junction_end: gap_rules.Inset = .zero,
    rule_overlap: gap_rules.Overlap = .row_over_column,
    gap_ink: Color = .rgb(0x000000),

    const gap_rules = style.gap_rules;
    const initial_rule: gap_rules.Rule = .{};

    /// What a tape keeps of them, or null where no line shows.
    pub fn declared(group: *const GapRules) ?gap_rules.Rules {
        const rules: gap_rules.Rules = .{ .column = group.ruleOf("column"), .row = group.ruleOf("row"), .overlap = group.rule_overlap, .ink = group.gap_ink };
        return if (rules.isShown()) rules else null;
    }

    fn ruleOf(group: *const GapRules, comptime axis: []const u8) gap_rules.Rule {
        return .{
            .widths = @field(group, axis ++ "_rule_width"),
            .styles = @field(group, axis ++ "_rule_style"),
            .colors = @field(group, axis ++ "_rule_color"),
            .breaks = @field(group, axis ++ "_rule_break"),
            .visibility = @field(group, axis ++ "_rule_visibility_items"),
            .insets = .{
                .cap_start = @field(group, axis ++ "_rule_inset_cap_start"),
                .cap_end = @field(group, axis ++ "_rule_inset_cap_end"),
                .junction_start = @field(group, axis ++ "_rule_inset_junction_start"),
                .junction_end = @field(group, axis ++ "_rule_inset_junction_end"),
            },
        };
    }

    /// The properties that make `rules`, which a body declared.
    pub fn of(rules: *const gap_rules.Rules) GapRules {
        var group: GapRules = .{ .rule_overlap = rules.overlap, .gap_ink = rules.ink };
        inline for (.{ "column", "row" }) |axis| {
            const rule = &@field(rules, axis);
            @field(group, axis ++ "_rule_width") = rule.widths;
            @field(group, axis ++ "_rule_style") = rule.styles;
            @field(group, axis ++ "_rule_color") = rule.colors;
            @field(group, axis ++ "_rule_break") = rule.breaks;
            @field(group, axis ++ "_rule_visibility_items") = rule.visibility;
            inline for (@typeInfo(gap_rules.Insets).@"struct".field_names) |end| @field(group, axis ++ "_rule_inset_" ++ end) = @field(rule.insets, end);
        }
        return group;
    }
};

/// The properties of css-multicol-1 and css-break-3, as `style.Columns`
/// holds them. `column_em` is what `column-gap: normal` is.
pub const Columns = struct {
    column_width: ?f32 = null,
    column_count: i32 = 0,
    column_em: f32 = 16,
    column_fill: style.columns.Fill = .balance,
    column_height: ?f32 = null,
    column_wrap: style.columns.Wrap = .auto,
    column_span: style.columns.Span = .none,
    break_before: style.columns.Break = .auto,
    break_after: style.columns.Break = .auto,
    break_inside: style.columns.Inside = .auto,
    orphans: ?i32 = null,
    widows: ?i32 = null,
    box_decoration_break: style.columns.Decoration = .slice,
    flex_line_count: i32 = 1,

    /// What `held`, which a tape keeps, says of them.
    pub fn of(held: *const style.columns.Columns) Columns {
        return .{
            .column_width = held.column_width,
            .column_count = held.column_count,
            .column_em = held.em,
            .column_fill = held.column_fill,
            .column_height = held.column_height,
            .column_wrap = held.column_wrap,
            .column_span = held.column_span,
            .break_before = held.break_before,
            .break_after = held.break_after,
            .break_inside = held.break_inside,
            .orphans = held.orphans,
            .widows = held.widows,
            .box_decoration_break = held.box_decoration_break,
            .flex_line_count = held.flex_line_count,
        };
    }

    /// What a tape keeps of them, for a box whose `column-gap` is `gap` and
    /// whose `row-gap` is `row_gap`.
    fn declared(c: *const Columns, gap: style.Distance, row_gap: style.Distance) style.columns.Columns {
        return .{
            .column_width = c.column_width,
            .column_count = c.column_count,
            .gap = if (style.columns.isNormal(gap)) .{ .px = c.column_em } else gap,
            .column_fill = c.column_fill,
            .column_height = c.column_height,
            .column_wrap = c.column_wrap,
            .row_gap = if (style.columns.isNormal(row_gap)) .{ .px = c.column_em } else row_gap,
            .em = c.column_em,
            .column_span = c.column_span,
            .break_before = c.break_before,
            .break_after = c.break_after,
            .break_inside = c.break_inside,
            .orphans = c.orphans,
            .widows = c.widows,
            .box_decoration_break = c.box_decoration_break,
            .flex_line_count = c.flex_line_count,
        };
    }
};

/// What a box that clips asks of its clip and its scrollbars:
/// css-scrollbars-1's `scrollbar-width` (§2) and `scrollbar-color` (§3), and
/// css-overflow-4's `scrollbar-gutter` (§3.1) and `overflow-clip-margin`
/// (§3.2). Only a box that clips reads them, so the group stays behind a
/// pointer of `Layers`.
pub const Scrollbars = struct {
    scrollbar_width: scrollbar.Width = .auto,
    /// The colors, or null for what the elements around hand down: it
    /// inherits, as `color` does, and the window finds it by walking up
    /// from the container, as `scrollbar.colorsOf` says.
    scrollbar_color: ?scrollbar.Colors = null,
    scrollbar_gutter: scrollbar.Gutter = .auto,
    overflow_clip_margin_top: style.ClipMargin.Side = .{},
    overflow_clip_margin_right: style.ClipMargin.Side = .{},
    overflow_clip_margin_bottom: style.ClipMargin.Side = .{},
    overflow_clip_margin_left: style.ClipMargin.Side = .{},
};

/// How a scroll container scrolls and where it rests: css-overflow-3's
/// `scroll-behavior`, css-overscroll-behavior-1's `overscroll-behavior` and
/// the properties of css-scroll-snap-1. Only a scroll reads them, so the
/// group stays behind a pointer of `Layers`.
pub const Scrolling = scroll.Properties;

/// The names an element has as an anchor, and what it takes from its own:
/// css-anchor-position-1's properties, which only the layout of an element
/// out of flow reads, and so behind a pointer of `Table`.
pub const Anchoring = style.anchor.Properties;

/// The rare groups, by the names of their fields.
pub const Rare = enum { grid_template, grid_lines, transforms, layers, more_layers, scrollbars, scrolling, placement, table, columns, float_shape, gap_rules, anchoring, text_spacing, text_wrap, emphasis };

/// The rare group that holds the pointer to the group `name`, or null
/// where the style holds it.
fn parentOf(comptime name: Rare) ?Rare {
    return switch (name) {
        .more_layers, .scrollbars, .scrolling => .layers,
        .text_wrap, .emphasis => .text_spacing,
        .columns, .float_shape, .gap_rules, .anchoring => .table,
        else => null,
    };
}

/// The struct of the rare group `name`.
pub fn Group(comptime name: Rare) type {
    const Holder = if (parentOf(name)) |parent| Group(parent) else Style;
    return @typeInfo(@typeInfo(@FieldType(Holder, @tagName(name))).optional.child).pointer.child;
}

/// The group that holds `property`, or null for a property of a field of
/// the style's own.
pub fn rareOf(comptime property: Property) ?Rare {
    // The first call resolves the groups' types and their defaults, which
    // counts against this quota.
    @setEvalBranchQuota(100_000);
    for (std.enums.values(Rare)) |name| {
        if (@hasField(Group(name), @tagName(property))) return name;
    }
    return null;
}

/// The type of the field that holds `property`, which is no part of
/// another field.
pub fn FieldOf(comptime property: Property) type {
    const name = @tagName(property);
    return switch (property) {
        .margin_top, .margin_right, .margin_bottom, .margin_left, .min_width, .max_width, .min_height, .max_height => style.Mixed(style.Length),
        .flex_basis => style.Mixed(style.Basis),
        .width, .height => Size,
        .padding => Padding,
        else => if (rareOf(property)) |group| @FieldType(Group(group), name) else @FieldType(Style, name),
    };
}

/// The padding as one declaration gives it: the length of each side, which
/// the field `padding` holds, and the share of the containing block's width
/// that each adds, which `lengths` holds.
pub const Padding = struct {
    px: geometry.Edges = .{},
    share: geometry.Edges = .{},
    /// What gives a side in place of the two, or null where nothing does.
    calculations: ?*const style.CalculatedSides = null,

    /// The padding of the lengths `px` and of what `lengths` hold beside
    /// them, which it points into.
    pub fn init(px: geometry.Edges, lengths: ?*const style.Lengths) Padding {
        const held = lengths orelse return .{ .px = px };
        const sides = &held.calculations.padding;
        return .{ .px = px, .share = held.padding, .calculations = if (sides.isAny()) sides else null };
    }
};

/// The rare group `name` of this style, at zui's defaults where the style
/// sets none of it.
pub inline fn rare(s: *const Style, comptime name: Rare) *const Group(name) {
    const holder = if (comptime parentOf(name)) |parent| (@field(s, @tagName(parent)) orelse return &@as(Group(name), .{})) else s;
    return @field(holder, @tagName(name)) orelse &@as(Group(name), .{});
}

/// Computes a `display` of `-webkit-box` or `-webkit-inline-box`: a block that
/// clamps its lines where `-webkit-box-orient` is vertical and a clamp is
/// set, and a flex container elsewhere. A clamp that does not apply is taken
/// away, as one of `-webkit-line-clamp` in any other box is (css-overflow-4
/// §webkit-line-clamp and §continue).
pub noinline fn settleBox(s: *Style, arena: Allocator) Allocator.Error!void {
    const is_inline = s.display == .webkit_inline_box;
    const is_box = is_inline or s.display == .webkit_box;
    if (!is_box and !s.hasRare(.text_wrap)) return;
    var group = s.rare(.text_wrap).*;
    const orient = group.box_orient orelse .horizontal;
    group.box_orient = null;
    group.settleClamp();
    var applies = false;
    if (group.line_clamp) |*clamp| if (clamp.isCutting()) {
        applies = if (is_box) orient == .vertical else !clamp.is_legacy;
        if (!applies) group.line_clamp = null;
    };
    if (is_box) {
        s.display = if (applies) (if (is_inline) .inline_block else .flow_root) else if (is_inline) .inline_flex else .flex;
        if (!applies) s.direction = if (orient == .vertical) .column else .row;
        // The browsers balance no such box.
        if (s.wrap.isBalanced()) s.wrap = .nowrap;
    }
    try s.setRare(arena, .text_wrap, group);
}

/// The clamp that its `line-clamp` gives it, which starts a formatting context
/// (css-overflow-4 §5.3), or none.
fn clampOf(s: *const Style) text_wrap.Clamp {
    if (!s.hasRare(.text_wrap)) return .unset;
    const clamp = s.rare(.text_wrap).line_clamp orelse return .unset;
    return if (clamp.is_container) clamp else .unset;
}

/// Whether this style holds the rare group `name`, which it leaves out
/// while every value of the group is zui's default.
pub inline fn hasRare(s: *const Style, comptime name: Rare) bool {
    const holder = if (comptime parentOf(name)) |parent| (@field(s, @tagName(parent)) orelse return false) else s;
    return @field(holder, @tagName(name)) != null;
}

/// This style of a marker with only the properties that apply to one, which
/// are those of its text (css-lists-3 §3.1.1), and the rest as `base` has
/// them, copied into `arena`. Where `collapses`, an element around the marker
/// may collapse white space, and the marker keeps its own unless it sets that
/// itself, as the `::marker` of CSS's own style sheet does. Where `indents`,
/// it inherits a `text-indent`, which browsers take from it.
pub fn ofMarker(s: *const Style, arena: Allocator, base: *const Style, collapses: bool, indents: bool) Allocator.Error!Style {
    var result = base.*;
    inline for (.{ "color", "font_size", "font_weight", "line_height", "text_direction", "unicode_bidi", "text_spacing" }) |name| {
        @field(result, name) = @field(s, name);
    }
    try result.set(arena, .text_shadow, s.get(.text_shadow));
    if (collapses and result.rare(.text_wrap).white_space_collapse == null) {
        try result.set(arena, .white_space_collapse, .{ .white_space_collapse = .preserve });
    }
    const sets_indent = if (s.text_spacing) |group| group.text_indent != null else false;
    if (indents or sets_indent) try result.set(arena, .text_indent, .{ .text_indent = .{} });
    return result;
}

/// Gives this style the rare group `name` with the values `group` holds,
/// written into `arena`, or none when they are zui's defaults.
pub fn setRare(s: *Style, arena: Allocator, comptime name: Rare, group: Group(name)) Allocator.Error!void {
    const made: ?*const Group(name) = if (eqlDeep(group, Group(name){})) null else made: {
        const made = try arena.create(Group(name));
        made.* = group;
        break :made made;
    };
    if ((name == .columns or name == .float_shape or name == .gap_rules) and made != null and s.lengths == null) s.lengths = &.{};
    if (comptime parentOf(name)) |parent| {
        if (made == null and !s.hasRare(parent)) return;
        var holder = s.rare(parent).*;
        @field(holder, @tagName(name)) = made;
        return s.setRare(arena, parent, holder);
    }
    @field(s, @tagName(name)) = made;
}

/// A width or a height as the cascade holds it: its sizing, and what a
/// `percent` adds, as `style.Lengths.width` says, which one declaration
/// sets together, as `calc(50% - 20px)` computes to both. Whether it was
/// written as `calc-size()` is the kind of its value, `Value.calc_size`.
pub const Size = struct {
    sizing: style.Sizing = .auto,
    offset: f32 = 0,
    /// What gives the size in place of the two, as `style.Mixed` has it.
    calculation: ?*const style.Calculation = null,
};

/// An aspect ratio as one declaration gives it: the ratio, which the field
/// `aspect_ratio` holds, and whether it came with `auto`, which
/// `style.Lengths` holds (css-sizing-4 §5.1).
pub const Ratio = struct {
    ratio: f32 = 0,
    is_auto: bool = false,
};

/// A property the cascade sets, one for each field.
pub const Property = enum(u16) {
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
    grid_lanes_direction,
    grid_lanes_pack,
    fit_tolerance,
    lanes_em,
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
    translate,
    rotate,
    scale,
    transform_box,
    will_change,
    view_transition_name,
    zoom,
    offset_path,
    offset_distance,
    offset_rotate,
    offset_anchor,
    offset_position,
    overflow_x,
    overflow_y,
    position,
    inset_top,
    inset_right,
    inset_bottom,
    inset_left,
    z_index,
    border_top_style,
    border_right_style,
    border_bottom_style,
    border_left_style,
    border_top_color,
    border_right_color,
    border_bottom_color,
    border_left_color,
    outline_width,
    outline_style,
    outline_color,
    outline_offset,
    backgrounds,
    more_shadows,
    background_image,
    background_size,
    background_position,
    background_repeat,
    background_clip,
    background_origin,
    clip_path,
    filter,
    backdrop_filter,
    images,
    mask_image,
    mask_size,
    mask_position,
    mask_repeat,
    mask_clip,
    mask_origin,
    mask_mode,
    mask_composite,
    background_attachment,
    background_blend_mode,
    background_position_x,
    background_position_y,
    border_image_source,
    border_image_slice,
    border_image_width,
    border_image_outset,
    border_image_repeat,
    mask_border_source,
    mask_border_slice,
    mask_border_width,
    mask_border_outset,
    mask_border_repeat,
    mask_border_mode,
    object_fit,
    object_position,
    object_view_box,
    image_rendering,
    clip,
    image_orientation,
    corner_top_left_shape,
    corner_top_right_shape,
    corner_bottom_right_shape,
    corner_bottom_left_shape,
    border_shape,
    blend,
    isolation,
    float,
    clear,
    cursor,
    text_align,
    vertical_align,
    table_layout,
    border_collapse,
    border_spacing,
    caption_side,
    empty_cells,
    contain_intrinsic_width,
    contain_intrinsic_height,
    text_direction,
    unicode_bidi,
    text_decoration_line,
    text_decoration_style,
    text_decoration_color,
    text_decoration_thickness,
    text_decoration_inset,
    text_underline_offset,
    text_underline_position,
    text_decoration_skip_ink,
    text_shadow,
    letter_spacing,
    word_spacing,
    text_autospace,
    text_autospace_size,
    hanging_punctuation,
    text_fit,
    dominant_baseline,
    ruby_position,
    ruby_align,
    ruby_overhang,
    writing_mode,
    text_orientation,
    text_combine_upright,
    text_indent,
    tab_size,
    text_transform,
    font_family,
    visibility,
    pointer_events,
    font_style,
    font_stretch,
    font_size_adjust,
    font_palette,
    font_feature_settings,
    font_variation_settings,
    font_variant_ligatures,
    font_variant_caps,
    font_variant_numeric,
    font_variant_east_asian,
    font_variant_position,
    font_kerning,
    font_synthesis_weight,
    font_synthesis_style,
    font_synthesis_small_caps,
    font_synthesis_position,
    font_variant_alternates,
    font_variant_emoji,
    font_language_override,
    text_box_trim,
    text_box_edge,
    white_space_collapse,
    text_wrap_mode,
    text_wrap_style,
    overflow_wrap,
    word_break,
    line_break,
    hyphens,
    text_align_last,
    text_justify,
    text_overflow,
    text_overflow_strings,
    line_clamp,
    block_ellipsis,
    continues,
    white_space_trim,
    wrap_inside,
    text_emphasis_style,
    text_emphasis_color,
    text_emphasis_position,
    text_emphasis_skip,
    text_fill_color,
    box_orient,
    scrollbar_width,
    scrollbar_color,
    scrollbar_gutter,
    overflow_clip_margin_top,
    overflow_clip_margin_right,
    overflow_clip_margin_bottom,
    overflow_clip_margin_left,
    scroll_behavior,
    overscroll_behavior_x,
    overscroll_behavior_y,
    scroll_snap_type,
    scroll_snap_align,
    scroll_snap_stop,
    scroll_padding_top,
    scroll_padding_right,
    scroll_padding_bottom,
    scroll_padding_left,
    scroll_margin_top,
    scroll_margin_right,
    scroll_margin_bottom,
    scroll_margin_left,
    column_width,
    column_count,
    column_em,
    column_fill,
    column_height,
    column_wrap,
    column_span,
    break_before,
    break_after,
    break_inside,
    orphans,
    widows,
    box_decoration_break,
    flex_line_count,
    shape_outside,
    shape_margin,
    shape_image_threshold,
    column_rule_width,
    column_rule_style,
    column_rule_color,
    column_rule_break,
    column_rule_visibility_items,
    column_rule_inset_cap_start,
    column_rule_inset_cap_end,
    column_rule_inset_junction_start,
    column_rule_inset_junction_end,
    row_rule_width,
    row_rule_style,
    row_rule_color,
    row_rule_break,
    row_rule_visibility_items,
    row_rule_inset_cap_start,
    row_rule_inset_cap_end,
    row_rule_inset_junction_start,
    row_rule_inset_junction_end,
    rule_overlap,
    gap_ink,
    anchor_name,
    anchor_scope,
    position_anchor,
    position_area,
    align_anchored,
    justify_anchored,
    position_try_fallbacks,
    position_try_order,
    position_visibility,
    // The parts of a field that a longhand sets on its own, one side of the
    // padding or of a border's widths, after the fields. A part cascades on
    // its own, and goes over its field only where it ranks above the
    // declaration that set the field whole.
    padding_top,
    padding_right,
    padding_bottom,
    padding_left,
    border_top_width,
    border_right_width,
    border_bottom_width,
    border_left_width,
    // The corners of the radius, in the order of `geometry.Corners`, which
    // `border-top-left-radius` and the flow-relative corners set.
    radius_top_left,
    radius_top_right,
    radius_bottom_right,
    radius_bottom_left,
    // The longhands of `vertical-align`.
    alignment_baseline,
    baseline_shift,
    baseline_source,

    pub const count = @typeInfo(Property).@"enum".field_names.len;

    /// The property that sets this one whole, of which it is a part, or null
    /// for a property of a field of its own. The parts are the last
    /// properties, so this compares the property with the first of them, as
    /// `Constant.unwrap` of std/zig/llvm/Builder.zig does. A switch over the
    /// parts cost the cascade about a hundred instructions an element.
    pub fn whole(property: Property) ?Property {
        const index = @backingInt(property);
        if (index < @backingInt(Property.padding_top)) return null;
        if (index < @backingInt(Property.border_top_width)) return .padding;
        if (index < @backingInt(Property.radius_top_left)) return .border_widths;
        return if (index < @backingInt(Property.alignment_baseline)) .radius else .vertical_align;
    }

    /// The side or the corner that a part or a side's border style sets,
    /// named as the field of `geometry.Edges` or `geometry.Corners` that holds it.
    fn side(property: Property) enum { top, right, bottom, left, top_left, top_right, bottom_right, bottom_left } {
        return switch (property) {
            .padding_top, .border_top_width, .border_top_style => .top,
            .padding_right, .border_right_width, .border_right_style => .right,
            .padding_bottom, .border_bottom_width, .border_bottom_style => .bottom,
            .padding_left, .border_left_width, .border_left_style => .left,
            .radius_top_left => .top_left,
            .radius_top_right => .top_right,
            .radius_bottom_right => .bottom_right,
            .radius_bottom_left => .bottom_left,
            else => unreachable,
        };
    }

    /// The part of a `vertical-align` that this longhand of it sets.
    fn alignPart(property: Property) inline_layout.VerticalAlign.Part {
        return switch (property) {
            .alignment_baseline => .alignment,
            .baseline_shift => .shift,
            .baseline_source => .source,
            else => unreachable,
        };
    }

    /// Whether CSS inherits it: whether `unset` means `inherit`
    /// (css-cascade-5 §inherit-initial).
    pub fn isInherited(property: Property) bool {
        return switch (property) {
            .color, .font_size, .font_weight, .line_height, .text_direction, .border_collapse, .border_spacing, .caption_side, .empty_cells => true,
            .text_underline_offset, .text_underline_position, .text_decoration_skip_ink, .text_shadow => true,
            .letter_spacing, .word_spacing, .text_indent, .tab_size, .text_transform, .font_family, .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis_weight, .font_synthesis_style, .font_synthesis_small_caps, .font_synthesis_position, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_edge, .text_autospace, .text_autospace_size, .hanging_punctuation, .text_fit, .dominant_baseline, .ruby_position, .ruby_align, .ruby_overhang, .writing_mode, .text_orientation, .text_combine_upright, .visibility, .pointer_events => true,
            .white_space_collapse, .text_wrap_mode, .text_wrap_style, .overflow_wrap, .word_break, .line_break, .hyphens, .text_align_last, .text_justify => true,
            .text_emphasis_style, .text_emphasis_color, .text_emphasis_position, .text_emphasis_skip, .text_fill_color => true,
            .scrollbar_color => true,
            .image_rendering, .image_orientation => true,
            .orphans, .widows => true,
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
            .lanes_em => "display",
            .background => "background-color",
            .gradient => "background-image",
            .border_widths => "border-width",
            .border_color => "border-color",
            .radius => "border-radius",
            .shadow, .more_shadows => "box-shadow",
            .wrap => "flex-wrap",
            .inset_top => "top",
            .inset_right => "right",
            .inset_bottom => "bottom",
            .inset_left => "left",
            .blend => "mix-blend-mode",
            .text_direction => "direction",
            .text_overflow_strings => "text-overflow",
            .box_orient => "-webkit-box-orient",
            .align_anchored => "align-self",
            .justify_anchored => "justify-self",
            .continues => "continue",
            .radius_top_left => "border-top-left-radius",
            .radius_top_right => "border-top-right-radius",
            .radius_bottom_right => "border-bottom-right-radius",
            .radius_bottom_left => "border-bottom-left-radius",
            inline else => |tag| comptime name: {
                var name: [@tagName(tag).len]u8 = @tagName(tag).*;
                std.mem.replaceScalar(u8, &name, '_', '-');
                const final = name;
                break :name &final;
            },
        };
    }
};

// Each property is a field of the style or of one rare group, or a part
// that comes after its field, so that the cascade sets the field first.
// The parts come last, the four sides of each field together, as `whole`
// reads them.
comptime {
    @setEvalBranchQuota(100_000);
    const parts = [_]Property{
        .padding_top,        .padding_right,      .padding_bottom,      .padding_left,
        .border_top_width,   .border_right_width, .border_bottom_width, .border_left_width,
        .radius_top_left,    .radius_top_right,   .radius_bottom_right, .radius_bottom_left,
        .alignment_baseline, .baseline_shift,     .baseline_source,
    };
    for (parts, Property.count - parts.len..) |part, index| std.safety.assert(@backingInt(part) == index);
    for (std.enums.values(Property)) |property| {
        if (property.whole()) |whole| {
            std.safety.assert(@backingInt(whole) < @backingInt(property));
            continue;
        }
        var holders: usize = if (@hasField(Style, @tagName(property))) 1 else 0;
        for (std.enums.values(Rare)) |name| {
            if (@hasField(Group(name), @tagName(property))) holders += 1;
        }
        std.safety.assert(holders == 1);
    }
    for (@typeInfo(Style).@"struct".field_names) |field| {
        std.safety.assert(@hasField(Property, field) or @hasField(Rare, field) or std.mem.eql(u8, field, "lengths"));
    }
    for (std.enums.values(Rare)) |name| {
        if (parentOf(name)) |parent| std.safety.assert(parentOf(parent) == null);
        for (@typeInfo(Group(name)).@"struct".field_names) |field| {
            // The value of `transform` is of two kinds.
            std.safety.assert(@hasField(Property, field) or @hasField(Rare, field) or std.mem.eql(u8, field, "sized_transform"));
        }
    }
}

/// The properties each mapped CSS property sets, by its name as
/// `css.properties.mapped` has it.
pub fn propertiesOf(name: []const u8) []const Property {
    if (logicalPropertiesOf(name)) |found| return found;
    return physicalPropertiesOf(name);
}

/// `propertiesOf` for a physical property.
fn physicalPropertiesOf(name: []const u8) []const Property {
    const table = [_]struct { []const u8, []const Property }{
        .{ "border-top", &.{ .border_top_width, .border_top_style, .border_top_color } },
        .{ "border-right", &.{ .border_right_width, .border_right_style, .border_right_color } },
        .{ "border-bottom", &.{ .border_bottom_width, .border_bottom_style, .border_bottom_color } },
        .{ "border-left", &.{ .border_left_width, .border_left_style, .border_left_color } },
        .{ "border-top-width", &.{.border_top_width} },
        .{ "border-right-width", &.{.border_right_width} },
        .{ "border-bottom-width", &.{.border_bottom_width} },
        .{ "border-left-width", &.{.border_left_width} },
        .{ "clear", &.{.clear} },
        .{ "cursor", &.{.cursor} },
        .{ "float", &.{.float} },
        .{ "padding-top", &.{.padding_top} },
        .{ "padding-right", &.{.padding_right} },
        .{ "padding-bottom", &.{.padding_bottom} },
        .{ "padding-left", &.{.padding_left} },
        .{ "padding-block-start", &.{.padding_top} },
        .{ "padding-inline-end", &.{.padding_right} },
        .{ "padding-block-end", &.{.padding_bottom} },
        .{ "padding-inline-start", &.{.padding_left} },
        .{ "padding-block", &.{ .padding_top, .padding_bottom } },
        .{ "padding-inline", &.{ .padding_left, .padding_right } },
        .{ "text-align", &.{ .text_align, .text_align_last } },
        .{ "text-align-all", &.{.text_align} },
        .{ "direction", &.{.text_direction} },
        .{ "unicode-bidi", &.{.unicode_bidi} },
        .{ "vertical-align", &.{.vertical_align} },
        .{ "alignment-baseline", &.{.alignment_baseline} },
        .{ "baseline-shift", &.{.baseline_shift} },
        .{ "baseline-source", &.{.baseline_source} },
        .{ "table-layout", &.{.table_layout} },
        .{ "border-collapse", &.{.border_collapse} },
        .{ "border-spacing", &.{.border_spacing} },
        .{ "caption-side", &.{.caption_side} },
        .{ "empty-cells", &.{.empty_cells} },
        .{ "align-content", &.{ .align_content, .grid_align_content } },
        .{ "align-items", &.{ .align_cross, .grid_align_items } },
        .{ "align-self", &.{ .align_self, .align_anchored } },
        .{ "aspect-ratio", &.{.aspect_ratio} },
        .{ "backface-visibility", &.{.backface_visibility} },
        .{ "backdrop-filter", &.{.backdrop_filter} },
        .{ "background", &.{ .background, .gradient, .background_image, .background_size, .background_position, .background_repeat, .background_clip, .background_origin, .background_attachment, .background_position_x, .background_position_y } },
        .{ "background-color", &.{.background} },
        .{ "background-image", &.{ .gradient, .background_image } },
        .{ "border", &.{ .border_widths, .border_color, .border_top_style, .border_right_style, .border_bottom_style, .border_left_style, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color } },
        .{ "border-color", &.{ .border_color, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color } },
        .{ "border-radius", &.{.radius} },
        .{ "border-width", &.{.border_widths} },
        .{ "box-shadow", &.{ .shadow, .more_shadows } },
        .{ "box-sizing", &.{.box_sizing} },
        .{ "clip-path", &.{.clip_path} },
        .{ "color", &.{.color} },
        .{ "filter", &.{.filter} },
        .{ "flex-direction", &.{ .direction, .reverse } },
        .{ "flex-flow", &.{ .direction, .reverse, .wrap } },
        .{ "flex-wrap", &.{.wrap} },
        .{ "font-size", &.{.font_size} },
        .{ "font-weight", &.{.font_weight} },
        .{ "height", &.{.height} },
        .{ "justify-content", &.{ .align_main, .grid_justify_content } },
        .{ "justify-self", &.{ .justify_self, .justify_anchored } },
        .{ "line-height", &.{.line_height} },
        .{ "max-height", &.{.max_height} },
        .{ "max-width", &.{.max_width} },
        .{ "min-height", &.{.min_height} },
        .{ "min-width", &.{.min_width} },
        .{ "mix-blend-mode", &.{.blend} },
        .{ "opacity", &.{.opacity} },
        .{ "order", &.{.order} },
        .{ "padding", &.{.padding} },
        .{ "perspective", &.{.perspective} },
        .{ "perspective-origin", &.{.perspective_origin} },
        .{ "position", &.{.position} },
        .{ "place-content", &.{ .align_content, .grid_align_content, .align_main, .grid_justify_content } },
        .{ "place-items", &.{ .align_cross, .grid_align_items, .justify_items } },
        .{ "place-self", &.{ .align_self, .justify_self, .align_anchored, .justify_anchored } },
        .{ "transform", &.{.transform} },
        .{ "transform-origin", &.{.transform_origin} },
        .{ "transform-style", &.{.transform_style} },
        .{ "width", &.{.width} },
        .{ "z-index", &.{.z_index} },
        // What css-fonts-4 §2.7 has `font` set and reset, that zui reads,
        // last, so that no other property compares its name with it.
        .{ "font", &.{ .font_style, .font_variant_caps, .font_weight, .font_stretch, .font_size, .line_height, .font_family, .font_size_adjust, .font_feature_settings, .font_variation_settings, .font_kerning, .font_variant_alternates, .font_variant_east_asian, .font_variant_emoji, .font_language_override, .font_variant_ligatures, .font_variant_numeric, .font_variant_position } },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, entry[0], name)) return entry[1];
    }
    return longhands.get(name) orelse &.{};
}

/// The properties that a flow-relative property sets, or one of `corners`,
/// as `propertiesOf` gives them: those of the physical property it names
/// in the initial flow (`css.logical`), whose sides the cascade turns to the
/// element's own.
/// Null for any other property.
fn logicalPropertiesOf(name: []const u8) ?[]const Property {
    if (logical.physicalOf(name)) |physical| return propertiesOf(physical);
    if (pair_properties.get(name)) |both| return both;
    return corner_properties.get(name);
}

/// The properties of each property of `corners`, radii before shapes.
const corner_properties = std.StaticStringMap([]const Property).initComptime(list: {
    @setEvalBranchQuota(100_000);
    var entries: [corners.list.len]struct { []const u8, []const Property } = undefined;
    for (corners.list, &entries) |property, *entry| {
        const names = property[1];
        var found: [if (names.has_shapes) 2 * names.corners.len else names.corners.len]Property = undefined;
        for (names.corners, 0..) |corner, i| {
            found[i] = @field(Property, "radius_" ++ @tagName(corner));
            if (names.has_shapes) found[names.corners.len + i] = @field(Property, "corner_" ++ @tagName(corner) ++ "_shape");
        }
        const final = found;
        entry.* = .{ property[0], &final };
    }
    break :list entries;
});

/// The properties of the start and then of the end of each flow-relative
/// shorthand of both sides of an axis, such as `border-inline-width`.
const pair_properties = std.StaticStringMap([]const Property).initComptime(list: {
    @setEvalBranchQuota(1_000_000);
    var entries: [logical.pair_list.len]struct { []const u8, []const Property } = undefined;
    for (logical.pair_list, &entries) |pair, *entry| {
        const start = physicalPropertiesOf(pair[1].start);
        const end = physicalPropertiesOf(pair[1].end);
        const both = start[0..start.len].* ++ end[0..end.len].*;
        const final = both;
        entry.* = .{ pair[0], &final };
    }
    break :list entries;
});

/// The property that `property` names in `flow` where it is the side, the
/// corner or the size a flow-relative property names in the initial one
/// (css-logical-1 §box). Any other property is itself.
pub fn flowed(property: Property, flow: logical.Flow) Property {
    if (flow == logical.Flow.initial) return property;
    for (side_groups) |group| {
        const at = std.mem.findScalar(Property, &group, property) orelse continue;
        return group[@backingInt(flow.sideOf(@fromBackingInt(@intCast(at))))];
    }
    for (corner_groups) |group| {
        const at = std.mem.findScalar(Property, &group, property) orelse continue;
        // A corner is where its line's side meets its block's.
        const block_side = flow.sideOf(if (at < 2) .top else .bottom);
        const line_side = flow.sideOf(if (at == 0 or at == 3) .left else .right);
        const is_top = block_side == .top or line_side == .top;
        const is_left = block_side == .left or line_side == .left;
        return if (is_top) if (is_left) group[0] else group[1] else if (is_left) group[3] else group[2];
    }
    if (!flow.mode.isVertical()) return property;
    for (axis_groups) |group| {
        const at = std.mem.findScalar(Property, &group, property) orelse continue;
        return group[1 - at];
    }
    return property;
}

/// The top, right, bottom and left of each property that has sides.
const side_groups = [_][4]Property{
    .{ .margin_top, .margin_right, .margin_bottom, .margin_left },
    .{ .padding_top, .padding_right, .padding_bottom, .padding_left },
    .{ .inset_top, .inset_right, .inset_bottom, .inset_left },
    .{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width },
    .{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style },
    .{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color },
    .{ .overflow_clip_margin_top, .overflow_clip_margin_right, .overflow_clip_margin_bottom, .overflow_clip_margin_left },
    .{ .scroll_margin_top, .scroll_margin_right, .scroll_margin_bottom, .scroll_margin_left },
    .{ .scroll_padding_top, .scroll_padding_right, .scroll_padding_bottom, .scroll_padding_left },
};

/// The top left, top right, bottom right and bottom left of each property
/// that has corners.
const corner_groups = [_][4]Property{
    .{ .radius_top_left, .radius_top_right, .radius_bottom_right, .radius_bottom_left },
    .{ .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape },
};

/// The horizontal and the vertical one of each property that has axes.
const axis_groups = [_][2]Property{
    .{ .width, .height },
    .{ .min_width, .min_height },
    .{ .max_width, .max_height },
    .{ .contain_intrinsic_width, .contain_intrinsic_height },
    .{ .overscroll_behavior_x, .overscroll_behavior_y },
};

/// The properties of each CSS property that sets longhands, as
/// `css.longhandsOf` and `css.gapLonghandsOf` name them, whose names are
/// those of the properties here. `propertiesOf` reads it for a property its
/// own table does not list.
const longhands = std.StaticStringMap([]const Property).initComptime(list: {
    @setEvalBranchQuota(2_000_000);
    var count: usize = 0;
    for (properties.mapped) |entry| {
        if (classes.longhandsOf(entry.property).len + classes.gapLonghandsOf(entry.property).len != 0) count += 1;
    }
    var entries: [count]struct { []const u8, []const Property } = undefined;
    var at: usize = 0;
    for (properties.mapped) |entry| {
        const of = classes.longhandsOf(entry.property);
        const of_gaps = classes.gapLonghandsOf(entry.property);
        if (of.len + of_gaps.len == 0) continue;
        var found: [of.len + of_gaps.len]Property = undefined;
        for (of, found[0..of.len]) |longhand, *property| property.* = @field(Property, @tagName(longhand));
        for (of_gaps, found[of.len..]) |longhand, *property| property.* = @field(Property, @tagName(longhand));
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
    /// The parent's alignment, for a property of `text-align` alone.
    match_parent,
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
    lanes_direction: classes.LanesDirection,
    lanes_pack: classes.LanesPack,
    fit_tolerance: classes.FitTolerance,
    self_alignment: grid.SelfAlignment,
    justify_items: classes.JustifyItems,
    content_alignment: grid.ContentAlignment,
    line: grid.Line,
    matrix: ?space.Mat4,
    sized_transform: *const style.SizedTransform,
    pivot: style.Pivot,
    transform_style: style.TransformStyle,
    distance: ?f32,
    contained_extent: style.IntrinsicSize.Extent,
    backface: style.BackfaceVisibility,
    overflow: classes.Overflow,
    position: style.Position,
    level: ?i32,
    border_style: style.BorderStyle,
    side_color: ?Color,
    layers: []const style.Background,
    shadows: []const style.Shadow,
    images: []const style.paint.Image,
    layer_sizes: []const style.paint.LayerSize,
    positions: []const style.paint.AnyPosition,
    repeats: []const classes.Repeats,
    box_edges: []const style.paint.BoxEdge,
    clip_path: ?*const style.ClipPath,
    border_shape: ?*const style.paint.BorderShape,
    basic_shape: ?*const style.Shape,
    shape_outside: ?*const style.FloatShape.Outside,
    filters: []const style.Filter,
    image_group: ?*const style.Images,
    attachments: []const style.paint.Attachment,
    blends: []const style.Blend,
    layer_offsets: []const style.paint.AnyDistance,
    mask_modes: []const style.paint.MaskMode,
    composites: []const style.paint.Composite,
    image: style.paint.Image,
    slice: classes.Slice,
    image_widths: classes.ImageWidths,
    image_repeats: classes.ImageRepeats,
    mask_mode: style.paint.MaskMode,
    fit: ?pictures.Fit,
    rendering: ?style.paint.Rendering,
    turn: ?pictures.Store.Turn,
    blend: style.Blend,
    float: style.Float,
    clear: style.Clear,
    cursor: style.Cursor,
    text_align: inline_layout.TextAlign,
    vertical_align: inline_layout.VerticalAlign,
    extent: Size,
    /// A width or a height written as `calc-size()`, as
    /// `style.Lengths.is_width_calc_size` marks it. A kind of its own, so
    /// that a size written otherwise carries no mark through the cascade.
    calc_size: Size,
    table_layout: style.TableLayout,
    border_collapse: style.BorderCollapse,
    spacing: style.BorderSpacing,
    caption_side: style.CaptionSide,
    empty_cells: style.EmptyCells,
    text_direction: text.bidi.Direction,
    unicode_bidi: text.bidi.UnicodeBidi,
    /// A gap: a length and a share of the content box. A side of the
    /// padding takes one too, with a share of the containing block's width.
    gap: style.Distance,
    /// A margin, a limit or an inset, with what a percentage adds.
    mixed: style.Mixed(style.Length),
    /// A flex basis, with what a percentage adds.
    mixed_basis: style.Mixed(style.Basis),
    padding: Padding,
    ratio: Ratio,
    decoration_lines: style.text_decoration.Lines,
    decoration_style: style.text_decoration.LineStyle,
    decoration_thickness: style.text_decoration.Thickness,
    decoration_inset: style.text_decoration.Inset,
    underline_offset: ?style.text_decoration.Offset,
    underline_position: ?style.text_decoration.UnderlinePosition,
    skip_ink: ?style.text_decoration.SkipInk,
    /// A list of text shadows, which a parse never leaves null.
    text_shadows: ?[]const text_shadow.Shadow,
    word_spacing: ?style.paint.AnyDistance,
    text_autospace: ?text.autospace.Autospace,
    hanging_punctuation: ?style.text_spacing.Hanging,
    text_fit: ?style.text_spacing.Fit,
    dominant_baseline: ?text.Baseline,
    ruby_position: ?style.text_spacing.Ruby.Position,
    ruby_align: ?style.text_spacing.Ruby.Align,
    ruby_overhang: ?style.text_spacing.Ruby.Overhang,
    writing_mode: ?style.WritingMode,
    text_orientation: ?style.writing_mode.TextOrientation,
    text_combine_upright: ?style.writing_mode.TextCombine,
    text_indent: ?style.text_spacing.Indent,
    tab_size: ?style.text_spacing.TabSize,
    text_transform: ?style.text_spacing.Transform,
    font_family: ?text.Family,
    font_style: ?fonts.Slant,
    font_stretch: ?text.Stretch,
    font_size_adjust: ?text.SizeAdjust,
    font_palette: ?text.Palette,
    font_feature_settings: ?fonts.Settings,
    font_variation_settings: ?fonts.Variations,
    font_variant_ligatures: ?fonts.Ligatures,
    font_variant_caps: ?text.Features.Caps,
    font_variant_numeric: ?fonts.Numeric,
    font_variant_east_asian: ?fonts.EastAsian,
    font_variant_position: ?text.Features.Position,
    font_kerning: ?text.Features.Kerning,
    font_synthesis: ?fonts.Synthesis,
    font_variant_alternates: ?fonts.Alternates,
    font_variant_emoji: ?text.Features.Emoji,
    font_language_override: ?text.LanguageSystem,
    text_box_trim: ?style.text_spacing.TextBox.Trim,
    text_box_edge: ?style.text_spacing.TextBox.Edge,
    white_space_collapse: ?text_wrap.Collapse,
    text_wrap_mode: ?text_wrap.Mode,
    text_wrap_style: ?text_wrap.Style,
    overflow_wrap: ?text_wrap.OverflowWrap,
    word_break: ?text_wrap.WordBreak,
    line_break: ?text_wrap.LineBreak,
    hyphens: ?text_wrap.Hyphens,
    text_align_last: ?text_wrap.AlignLast,
    text_justify: ?text_wrap.Justify,
    text_overflow: ?text_wrap.Overflow,
    text_overflow_strings: ?*const OverflowSides,
    line_clamp: ?text_wrap.Clamp,
    block_ellipsis: ?*const text_wrap.text_overflow.Side,
    continues: ?text_wrap.Continue,
    white_space_trim: ?text.white_space_trim.Trim,
    wrap_inside: ?text_wrap.Inside,
    text_emphasis_style: ?*const text.emphasis.Mark,
    text_emphasis_color: ?Emphasis.Tint,
    text_emphasis_position: ?text.emphasis.Position,
    text_emphasis_skip: ?text.emphasis.Skip,
    box_orient: ?classes.BoxOrient,
    translate: ?style.Translate,
    rotate: ?style.Rotate,
    scale: ?style.Scale,
    transform_box: style.TransformBox,
    will_change: style.WillChange,
    offset_path: ?*const style.Offset.Path,
    offset_rotate: style.Offset.Rotation,
    any_distance: style.paint.AnyDistance,
    place: ?style.paint.AnyPosition,
    offset_position: style.Offset.Start,
    visibility: ?style.Visibility,
    pointer_events: ?style.PointerEvents,
    scrollbar_width: scrollbar.Width,
    scrollbar_colors: ?scrollbar.Colors,
    scrollbar_gutter: scrollbar.Gutter,
    clip_margin: style.ClipMargin.Side,
    scroll_behavior: scroll.Behavior,
    overscroll: scroll.Overscroll,
    snap_type: scroll.SnapType,
    snap_align: scroll.SnapAlign,
    snap_stop: scroll.snap.Stop,
    column_fill: style.columns.Fill,
    column_wrap: style.columns.Wrap,
    column_span: style.columns.Span,
    @"break": style.columns.Break,
    break_inside: style.columns.Inside,
    decoration_break: style.columns.Decoration,
    rule_widths: style.gap_rules.List(f32),
    rule_styles: style.gap_rules.List(style.BorderStyle),
    rule_colors: style.gap_rules.List(?Color),
    rule_break: style.gap_rules.Break,
    rule_visibility: style.gap_rules.Visibility,
    rule_inset: style.gap_rules.Inset,
    rule_overlap: style.gap_rules.Overlap,
    anchor_scope: style.anchor.Scope,
    position_anchor: style.anchor.Default,
    position_area: ?style.anchor.Area,
    anchored_alignment: style.anchor.Alignment,
    position_try_fallbacks: []const style.anchor.Fallback,
    position_try_order: style.anchor.Order,
    position_visibility: style.anchor.Visibility,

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

    /// Whether it is a keyword that the cascade resolves: a CSS-wide one or
    /// `match-parent`.
    pub fn isKeyword(value: Value) bool {
        return switch (value) {
            .initial, .inherit, .unset, .revert, .revert_layer, .revert_rule, .match_parent => true,
            else => false,
        };
    }

    /// The value of a width or a height of `size`, written as
    /// `calc-size()` when `is_calc_size` says so.
    pub fn ofSize(held: Size, is_calc_size: bool) Value {
        return if (is_calc_size) .{ .calc_size = held } else .{ .extent = held };
    }

    /// The size that this value of a width or a height holds.
    pub fn asSize(value: Value) Size {
        return switch (value) {
            .extent, .calc_size => |held| held,
            else => unreachable,
        };
    }

    /// The value of `side` alone of the padding of the lengths `px` and of
    /// what `lengths` hold beside them. One that a calculation gives is a
    /// `mixed` one.
    pub inline fn ofPadding(comptime side: enum { top, right, bottom, left }, px: geometry.Edges, lengths: ?*const style.Lengths) Value {
        const name = @tagName(side);
        const share = if (lengths) |held| @field(held.padding, name) else 0;
        if (share != 0) {
            @branchHint(.unlikely);
            if (@field(lengths.?.calculations.padding, name)) |found| return .{ .mixed = .{ .length = .{ .percent = 0 }, .offset = @field(px, name), .calculation = found } };
        }
        return .{ .gap = .{ .px = @field(px, name), .percent = share } };
    }

    /// The value of a gap. One that a calculation gives is a `mixed` one.
    pub fn ofGap(any: style.paint.AnyDistance) Value {
        const found = any.calculation orelse return .{ .gap = any.distance };
        return .{ .mixed = .{ .length = .{ .percent = 0 }, .offset = any.distance.px, .calculation = found } };
    }

    /// The gap that this value, one of `ofGap`, holds.
    pub fn asGap(value: Value) style.paint.AnyDistance {
        return switch (value) {
            .gap => |distance| .{ .distance = distance },
            .mixed => |held| .{ .distance = .{ .px = held.offset, .percent = style.Calculation.placeholder }, .calculation = held.calculation },
            else => unreachable,
        };
    }

    /// The part of `vertical_align` that `property`, a longhand of it, sets.
    pub fn ofAlign(property: Property, vertical_align: inline_layout.VerticalAlign) Value {
        return .{ .vertical_align = inline_layout.VerticalAlign.baseline.with(property.alignPart(), vertical_align) };
    }

    /// Whether a calculation gives this value of a size, of a side, or of a
    /// side of the padding.
    pub fn isCalculated(value: Value) bool {
        return value.calculation() != null or (value == .padding and value.padding.calculations != null);
    }

    /// Whether this value of an alignment, a size or the padding needs a record,
    /// since no column holds all of it.
    pub fn needsRecord(value: Value) bool {
        return switch (value) {
            .align_main => |alignment| alignment.isRare(),
            .align_cross => |alignment| alignment.isRare(),
            .extent => |size| size.sizing.isIntrinsic() or size.offset != 0 or size.calculation != null,
            .gap => |side| side.percent != 0,
            .padding => |sides| sides.calculations != null or !std.meta.eql(sides.share, geometry.Edges{}),
            .calc_size, .mixed, .inherit => true,
            else => false,
        };
    }

    /// The calculation that gives this value of a size or of a side, or null.
    pub fn calculation(value: Value) ?*const style.Calculation {
        return switch (value) {
            inline .extent, .calc_size, .mixed, .mixed_basis => |held| held.calculation,
            else => null,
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
            .{ style.Direction, .direction },                            .{ style.AlignMain, .align_main },
            .{ style.AlignCross, .align_cross },                         .{ style.Sizing, .sizing },
            .{ geometry.Edges, .edges },                                 .{ f32, .length },
            .{ Color, .color },                                          .{ ?style.Gradient, .gradient },
            .{ geometry.Corners, .corners },                             .{ ?style.Shadow, .shadow },
            .{ classes.Display, .display },                              .{ bool, .flag },
            .{ style.FlexWrap, .wrap },                                  .{ style.AlignContent, .align_content },
            .{ style.AlignSelf, .align_self },                           .{ style.Basis, .basis },
            .{ i32, .integer },                                          .{ style.Length, .size },
            .{ style.BoxSizing, .box_sizing },                           .{ classes.Tracks, .tracks },
            .{ []const []const u8, .areas },                             .{ []const grid.TrackSize, .track_sizes },
            .{ classes.AutoFlow, .auto_flow },                           .{ grid.SelfAlignment, .self_alignment },
            .{ classes.LanesDirection, .lanes_direction },               .{ classes.LanesPack, .lanes_pack },
            .{ grid.ContentAlignment, .content_alignment },              .{ grid.Line, .line },
            .{ ?space.Mat4, .matrix },                                   .{ style.Pivot, .pivot },
            .{ style.TransformStyle, .transform_style },                 .{ ?f32, .distance },
            .{ style.IntrinsicSize.Extent, .contained_extent },          .{ style.BackfaceVisibility, .backface },
            .{ classes.Overflow, .overflow },                            .{ style.Position, .position },
            .{ ?i32, .level },                                           .{ style.BorderStyle, .border_style },
            .{ ?Color, .side_color },                                    .{ []const style.Background, .layers },
            .{ []const style.paint.Image, .images },                     .{ []const style.paint.LayerSize, .layer_sizes },
            .{ []const style.paint.AnyPosition, .positions },            .{ []const classes.Repeats, .repeats },
            .{ []const style.paint.BoxEdge, .box_edges },                .{ ?*const style.ClipPath, .clip_path },
            .{ []const style.Filter, .filters },                         .{ ?*const style.Images, .image_group },
            .{ style.Blend, .blend },                                    .{ []const style.paint.Attachment, .attachments },
            .{ []const style.Blend, .blends },                           .{ []const style.paint.AnyDistance, .layer_offsets },
            .{ []const style.paint.MaskMode, .mask_modes },              .{ []const style.paint.Composite, .composites },
            .{ style.paint.Image, .image },                              .{ classes.Slice, .slice },
            .{ classes.ImageWidths, .image_widths },                     .{ classes.ImageRepeats, .image_repeats },
            .{ style.paint.MaskMode, .mask_mode },                       .{ ?pictures.Fit, .fit },
            .{ ?style.paint.AnyPosition, .place },                       .{ ?style.paint.Rendering, .rendering },
            .{ style.Float, .float },                                    .{ ?pictures.Store.Turn, .turn },
            .{ style.Clear, .clear },                                    .{ style.Cursor, .cursor },
            .{ inline_layout.TextAlign, .text_align },                   .{ inline_layout.VerticalAlign, .vertical_align },
            .{ Size, .extent },                                          .{ style.TableLayout, .table_layout },
            .{ style.BorderCollapse, .border_collapse },                 .{ style.BorderSpacing, .spacing },
            .{ style.CaptionSide, .caption_side },                       .{ style.EmptyCells, .empty_cells },
            .{ text.bidi.UnicodeBidi, .unicode_bidi },                   .{ style.Distance, .gap },
            .{ []const style.Shadow, .shadows },                         .{ style.text_decoration.Lines, .decoration_lines },
            .{ style.text_decoration.LineStyle, .decoration_style },     .{ style.text_decoration.Thickness, .decoration_thickness },
            .{ ?style.text_decoration.Offset, .underline_offset },       .{ ?style.text_decoration.UnderlinePosition, .underline_position },
            .{ ?style.text_decoration.SkipInk, .skip_ink },              .{ ?[]const text_shadow.Shadow, .text_shadows },
            .{ ?style.paint.AnyDistance, .word_spacing },                .{ ?style.text_spacing.Indent, .text_indent },
            .{ ?style.text_spacing.TabSize, .tab_size },                 .{ ?style.text_spacing.Transform, .text_transform },
            .{ ?text.Family, .font_family },                             .{ ?fonts.Slant, .font_style },
            .{ ?text.Stretch, .font_stretch },                           .{ ?fonts.Settings, .font_feature_settings },
            .{ ?fonts.Ligatures, .font_variant_ligatures },              .{ ?text.Features.Caps, .font_variant_caps },
            .{ ?fonts.Numeric, .font_variant_numeric },                  .{ ?fonts.EastAsian, .font_variant_east_asian },
            .{ ?text.Features.Position, .font_variant_position },        .{ ?text.Features.Kerning, .font_kerning },
            .{ ?fonts.Synthesis, .font_synthesis },                      .{ ?fonts.Alternates, .font_variant_alternates },
            .{ ?text.Features.Emoji, .font_variant_emoji },              .{ ?style.Translate, .translate },
            .{ ?text_wrap.Collapse, .white_space_collapse },             .{ ?text_wrap.Mode, .text_wrap_mode },
            .{ ?text_wrap.Style, .text_wrap_style },                     .{ ?text_wrap.OverflowWrap, .overflow_wrap },
            .{ ?text_wrap.WordBreak, .word_break },                      .{ ?text_wrap.LineBreak, .line_break },
            .{ ?text_wrap.Hyphens, .hyphens },                           .{ ?text_wrap.AlignLast, .text_align_last },
            .{ ?text_wrap.Justify, .text_justify },                      .{ ?text_wrap.Overflow, .text_overflow },
            .{ ?text_wrap.Clamp, .line_clamp },                          .{ ?style.Rotate, .rotate },
            .{ ?style.Scale, .scale },                                   .{ style.TransformBox, .transform_box },
            .{ ?*const style.Offset.Path, .offset_path },                .{ style.Offset.Rotation, .offset_rotate },
            .{ style.paint.AnyDistance, .any_distance },                 .{ style.Offset.Start, .offset_position },
            .{ ?style.Visibility, .visibility },                         .{ style.Mixed(style.Length), .mixed },
            .{ style.Mixed(style.Basis), .mixed_basis },                 .{ Padding, .padding },
            .{ Ratio, .ratio },                                          .{ scrollbar.Width, .scrollbar_width },
            .{ ?scrollbar.Colors, .scrollbar_colors },                   .{ scrollbar.Gutter, .scrollbar_gutter },
            .{ ?style.text_spacing.TextBox.Trim, .text_box_trim },       .{ ?style.text_spacing.TextBox.Edge, .text_box_edge },
            .{ scroll.Behavior, .scroll_behavior },                      .{ scroll.Overscroll, .overscroll },
            .{ scroll.SnapType, .snap_type },                            .{ scroll.SnapAlign, .snap_align },
            .{ scroll.snap.Stop, .snap_stop },                           .{ ?text.LanguageSystem, .font_language_override },
            .{ ?*const style.paint.BorderShape, .border_shape },         .{ ?classes.BoxOrient, .box_orient },
            .{ style.ClipMargin.Side, .clip_margin },                    .{ ?text.white_space_trim.Trim, .white_space_trim },
            .{ style.text_decoration.Inset, .decoration_inset },         .{ ?*const OverflowSides, .text_overflow_strings },
            .{ ?*const text.emphasis.Mark, .text_emphasis_style },       .{ ?Emphasis.Tint, .text_emphasis_color },
            .{ ?text.autospace.Autospace, .text_autospace },             .{ ?text.emphasis.Position, .text_emphasis_position },
            .{ style.columns.Fill, .column_fill },                       .{ style.columns.Wrap, .column_wrap },
            .{ style.columns.Span, .column_span },                       .{ style.columns.Break, .@"break" },
            .{ style.columns.Inside, .break_inside },                    .{ style.columns.Decoration, .decoration_break },
            .{ ?text.emphasis.Skip, .text_emphasis_skip },               .{ ?text_wrap.Inside, .wrap_inside },
            .{ ?text_wrap.Continue, .continues },                        .{ ?*const text_wrap.text_overflow.Side, .block_ellipsis },
            .{ ?style.text_spacing.Hanging, .hanging_punctuation },      .{ ?style.text_spacing.Ruby.Position, .ruby_position },
            .{ ?style.text_spacing.Ruby.Align, .ruby_align },            .{ style.WillChange, .will_change },
            .{ ?*const style.Shape, .basic_shape },                      .{ ?fonts.Variations, .font_variation_settings },
            .{ ?*const style.FloatShape.Outside, .shape_outside },       .{ style.anchor.Scope, .anchor_scope },
            .{ style.anchor.Default, .position_anchor },                 .{ ?style.anchor.Area, .position_area },
            .{ style.anchor.Alignment, .anchored_alignment },            .{ []const style.anchor.Fallback, .position_try_fallbacks },
            .{ style.anchor.Order, .position_try_order },                .{ style.anchor.Visibility, .position_visibility },
            .{ ?style.PointerEvents, .pointer_events },                  .{ ?text.SizeAdjust, .font_size_adjust },
            .{ ?text.Palette, .font_palette },                           .{ ?style.text_spacing.Ruby.Overhang, .ruby_overhang },
            .{ ?style.WritingMode, .writing_mode },                      .{ ?style.writing_mode.TextOrientation, .text_orientation },
            .{ ?style.writing_mode.TextCombine, .text_combine_upright }, .{ style.gap_rules.List(f32), .rule_widths },
            .{ style.gap_rules.List(style.BorderStyle), .rule_styles },  .{ style.gap_rules.List(?Color), .rule_colors },
            .{ style.gap_rules.Break, .rule_break },                     .{ style.gap_rules.Visibility, .rule_visibility },
            .{ style.gap_rules.Inset, .rule_inset },                     .{ style.gap_rules.Overlap, .rule_overlap },
            .{ classes.FitTolerance, .fit_tolerance },                   .{ ?style.text_spacing.Fit, .text_fit },
            .{ ?text.Baseline, .dominant_baseline },                     .{ classes.JustifyItems, .justify_items },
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

/// Each property at its initial value in its specification: `row` for
/// `flex-direction`, `normal` for `justify-content` and `align-items`,
/// `auto` sizes, 1 for `flex-shrink`, `content-box` for `box-sizing` and
/// `medium` for `font-size`. Each border style is `none`, so a border's
/// width computes to 0 (css-backgrounds-3 §border-width). `display` keeps
/// zui's default in place of `inline`.
pub const initial: Style = .{
    .table = &.{ .border_collapse = .separate, .border_spacing = .{}, .caption_side = .top, .empty_cells = .show, .columns = &.{ .orphans = 2, .widows = 2 } },
    .lengths = &.{},
    .layers = &.{ .text_underline_offset = .auto, .text_underline_position = .auto, .text_decoration_skip_ink = .auto, .text_shadow = &.{}, .visibility = .visible, .pointer_events = .auto, .scrollbars = &.{ .scrollbar_color = .{} }, .more_layers = &.{ .image_rendering = .auto, .image_orientation = .from_image } },
    .text_spacing = &Spacing.initial,
    .direction = .row,
    .align_main = .start,
    .align_cross = .fill,
    .color = .rgb(0x000000),
    .font_size = 16,
    .font_weight = .regular,
    .line_height = 0,
    .text_direction = .left_to_right,
    .flex_shrink = 1,
    .box_sizing = .content_box,
    .border_top_style = .none,
    .border_right_style = .none,
    .border_bottom_style = .none,
    .border_left_style = .none,
};

/// What the body of an element's view declared for the element at `node`,
/// read back from its tape: the layout and paint columns, its decor and
/// its records. Its rare groups are written into `arena`.
pub fn declared(arena: Allocator, tape: *const Tape, node: u32) Allocator.Error!Style {
    const nodes = tape.nodes.slice();
    const decor: ?Tape.Decor = if (tape.decorOf(node)) |found| tape.decors.items[found] else null;
    var result = try fromColumns(arena, nodes.items(.layout)[node], nodes.items(.paint)[node], decor);
    try result.putRecords(arena, &.of(tape, node));
    result.cursor = hit.handleOf(tape, node).cursor;
    return result;
}

/// The style that an element's layout and paint columns and its decor, or
/// none, hold, with no record. Its rare groups are written into `arena`.
pub fn fromColumns(arena: Allocator, layout: Tape.Layout, paint: Tape.Paint, decor: ?Tape.Decor) Allocator.Error!Style {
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
    result.row_gap = .pixels(layout.gap);
    result.column_gap = .pixels(layout.gap);
    if (layout.scroll != .none) {
        result.overflow_x = if (layout.scroll.isHorizontal()) .auto else .hidden;
        result.overflow_y = if (layout.scroll.isVertical()) .auto else .hidden;
    }
    if (decor) |found| {
        result.gradient = found.gradient;
        result.shadow = found.shadow;
        result.opacity = found.opacity;
        try result.setEffect(arena, found.effect);
    }
    result.setSideColors(if (decor) |found| found.effect.border_colors else null);
    return result;
}

/// Sets the color of each side from `colors`, or from the border's color
/// when the body gave it one: a body that colors its border gives the color
/// to each side, as CSS's `border-color` does, so that the sides are
/// declarations of the element's own too, which no normal rule's side wins
/// over.
fn setSideColors(s: *Style, colors: ?style.BorderColors) void {
    if (colors == null and s.border_color.a == 0) return;
    const each = colors orelse style.BorderColors.all(s.border_color);
    s.border_top_color = each.top;
    s.border_right_color = each.right;
    s.border_bottom_color = each.bottom;
    s.border_left_color = each.left;
}

/// Sets what an element's corners and the shape of its border hold. Out of
/// line, as few elements have a contour.
noinline fn setContour(s: *Style, arena: Allocator, contour: *const style.paint.Contour) Allocator.Error!void {
    var more_layers = s.rare(.more_layers).*;
    more_layers.corner_top_left_shape = contour.shapes[0];
    more_layers.corner_top_right_shape = contour.shapes[1];
    more_layers.corner_bottom_right_shape = contour.shapes[2];
    more_layers.corner_bottom_left_shape = contour.shapes[3];
    more_layers.border_shape = contour.border_shape;
    try s.setRare(arena, .more_layers, more_layers);
}

/// Sets what an element's decor holds of `style/paint.zig`.
fn setEffect(s: *Style, arena: Allocator, effect: Tape.Effect) Allocator.Error!void {
    s.border_top_style = effect.border_styles.top;
    s.border_right_style = effect.border_styles.right;
    s.border_bottom_style = effect.border_styles.bottom;
    s.border_left_style = effect.border_styles.left;
    if (effect.images) |images| if (images.contour) |*contour| try s.setContour(arena, contour);
    if (effect.outline == null and effect.backgrounds.len == 0 and effect.more_shadows_len == 0 and effect.images == null and !effect.isContext()) return;
    var layers = s.rare(.layers).*;
    if (effect.outline) |outline| {
        layers.outline_width = outline.width;
        layers.outline_style = outline.style;
        layers.outline_color = outline.color;
        layers.outline_offset = outline.offset;
    }
    layers.backgrounds = effect.backgrounds;
    layers.more_shadows = effect.moreShadows();
    // `clip` keeps its rectangle where `clip-path` does, and is none.
    if (effect.clip_path) |path| layers.clip_path = if (path.is_clip) null else path;
    layers.filter = effect.filter;
    layers.backdrop_filter = effect.backdrop_filter;
    layers.images = effect.images;
    layers.blend = if (effect.blend == .isolate) .normal else effect.blend;
    layers.isolation = if (effect.blend == .isolate) .isolate else .normal;
    try s.setRare(arena, .layers, layers);
}

/// Has the style say of the border's image and of the mask's what `images`, of
/// a decor that a sheet made, holds of them.
pub fn setBorderImages(s: *Style, arena: Allocator, images: *const style.Images) Allocator.Error!void {
    inline for (.{ .{ images.border, "border_image_" }, .{ images.mask_border, "mask_border_" } }) |each| {
        const held, const name = each;
        if (held) |image| {
            try s.set(arena, @field(Property, name ++ "source"), .{ .image = image.source });
            try s.set(arena, @field(Property, name ++ "slice"), .{ .slice = .{ .sides = image.slice, .shares = image.slice_shares, .fill = image.fill } });
            try s.set(arena, @field(Property, name ++ "width"), .{ .image_widths = image.width });
            try s.set(arena, @field(Property, name ++ "outset"), .{ .image_widths = image.outset });
            try s.set(arena, @field(Property, name ++ "repeat"), .{ .image_repeats = .{ .x = image.repeat_x, .y = image.repeat_y } });
            if (comptime std.mem.eql(u8, name, "mask_border_")) try s.set(arena, .mask_border_mode, .{ .mask_mode = image.mode });
        }
    }
}

/// The decor of the element at `node` that this style computed, which
/// paints otherwise than `declared_style`, what its body declared, or null
/// where only borders that draw nothing make it so. It keeps the picture and
/// the path of `declared_decor`. A sheet's layers are kept in `rules` while
/// the sheet stands. A decoration the sheet gives goes into `tape`'s
/// decorations, with `current_color` beside one in `currentcolor`, which an
/// outline takes too. `has_radii` is what `hasRadii` says of this style.
pub fn nextDecor(computed: *const Style, has_radii: bool, gpa: Allocator, rules: *Rules, tape: *Tape, declared_style: *const Style, node: u32, declared_decor: ?Tape.Decor, current_color: Color) Allocator.Error!?Tape.Decor {
    if (rules.sets_border_style) {
        var drawn: Style = undefined;
        // A border shape reads which sides have a style.
        if (computed.dropUndrawn(declared_style, &drawn) and computed.rare(.more_layers).border_shape == null) {
            if (!has_radii and declared_style.paintsAs(&drawn)) return null;
            return drawn.nextDecor(has_radii, gpa, rules, tape, declared_style, node, declared_decor, current_color);
        }
    }
    var decor: Tape.Decor = .{ .node = node, .shadow = computed.shadow, .gradient = computed.gradient, .opacity = computed.opacity };
    if (declared_decor) |own| {
        decor.image = own.image;
        decor.path = own.path;
    }
    const s = computed;
    const l = s.rare(.layers);
    const p = s.rare(.more_layers);
    decor.effect = .{
        .border_styles = .{ .top = s.border_top_style, .right = s.border_right_style, .bottom = s.border_bottom_style, .left = s.border_left_style },
        .border_colors = classes.sideColors(s.border_color, .{ s.border_top_color, s.border_right_color, s.border_bottom_color, s.border_left_color }),
        // A motion starts from the parts of an outline that draws nothing.
        .outline = if (l.outline_style.isNone() and (!rules.sets_outline_parts or l.isOutlineInitial())) null else .{ .width = l.outline_width, .style = l.outline_style, .color = l.outline_color orelse current_color, .offset = l.outline_offset orelse -l.outline_width },
        .backgrounds = l.backgrounds,
        .more_shadows_ptr = l.more_shadows.ptr,
        .more_shadows_len = @intCast(l.more_shadows.len),
        .clip_path = l.clip_path orelse if (p.clip) |shape| s.clipIfAbsolute(shape) else null,
        .filter = l.filter,
        .backdrop_filter = l.backdrop_filter,
        .images = l.images,
        .blend = classes.isolated(l.blend, l.isolation),
        .text_decoration = try decorationIndex(gpa, rules, tape, node, l, declared_style.rare(.layers), declared_decor, current_color),
    };
    var layers: [16]style.Background = undefined;
    var placed: [layers.len]style.paint.ComposedImage = undefined;
    // What the element paints now, whose lists a motion's next layers take
    // the place of (`MovingLayers`).
    const painting: ?*const Tape.Effect = if (tape.decorOf(node)) |index| &tape.decors.items[index].effect else null;
    const images = backgroundImages(l, p);
    if (images.len != 0) {
        const made = layersFrom(images, l, p, &layers, &placed);
        if (classes.simpleGradient(made)) |gradient| {
            decor.gradient = gradient;
            decor.effect.backgrounds = &.{};
        } else {
            decor.gradient = null;
            const current = if (painting) |effect| effect.backgrounds else &.{};
            decor.effect.backgrounds = try rules.moving.intern(gpa, rules, current, made);
        }
    }
    try composeImages(l, p, gpa, rules, &decor, painting, computed, has_radii);
    if (decor.image) |*picture| {
        if (p.object_fit) |fit| picture.fit = fit;
        if (p.object_position) |place| if (!place.isCalculated()) {
            const at = place.distances();
            picture.position = .{ .x = .{ .percent = at.x.percent, .fixed = at.x.px }, .y = .{ .percent = at.y.percent, .fixed = at.y.px } };
        };
        if (p.image_rendering) |rendering| picture.rendering = rendering;
    }
    // An element of no box has no edge to paint around (css-display-3 §2.5).
    if (computed.display == .contents) {
        decor.shadow = null;
        decor.effect.more_shadows_len = 0;
        decor.effect.outline = null;
    }
    return decor;
}

/// Whether an element of this style that takes the colors of `other`, which
/// differs in nothing else, shows them in more than the records that a look
/// rewrites.
pub fn recolorsMore(computed: *const Style, other: *const Style) bool {
    if (computed.layers == null) return false;
    var layers: [16]style.Background = undefined;
    var placed: [layers.len]style.paint.ComposedImage = undefined;
    const made = computed.backgroundLayers(&layers, &placed);
    // The record of the box draws a simple one.
    if (classes.simpleGradient(made) != null) return false;
    return scene.recolorsMore(
        made,
        .{ .background = computed.background, .border = computed.border_color },
        .{ .background = other.background, .border = other.border_color },
    );
}

/// The background layers that a sheet's longhands give, written to `out`, or
/// those of the body where the sheet sets none. `placed`, as long as `out`,
/// holds the images that a math function places (`classes.layersOf`).
pub fn backgroundLayers(computed: *const Style, out: []style.Background, placed: []style.paint.ComposedImage) []style.Background {
    const l = computed.rare(.layers);
    const p = computed.rare(.more_layers);
    const images = backgroundImages(l, p);
    if (images.len != 0) return layersFrom(images, l, p, out, placed);
    const len = @min(l.backgrounds.len, out.len);
    @memcpy(out[0..len], l.backgrounds[0..len]);
    return out[0..len];
}

/// The images of the layers that a sheet's longhands give, none where it sets
/// none. No image is one layer of `none`, whose clip still clips the color
/// (css-backgrounds-3 §background-image).
inline fn backgroundImages(l: *const Layers, p: *const MoreLayers) []const style.paint.Image {
    return if (l.background_image.len != 0) l.background_image else if (l.background_clip.len != 0 or p.background_attachment.len != 0) classes.blank_images else &.{};
}

inline fn layersFrom(images: []const style.paint.Image, l: *const Layers, p: *const MoreLayers, out: []style.Background, placed: []style.paint.ComposedImage) []style.Background {
    return classes.layersOf(out, placed, .{
        .images = images[0..@min(images.len, out.len)],
        .sizes = l.background_size,
        .positions = l.background_position,
        .positions_x = p.background_position_x,
        .positions_y = p.background_position_y,
        .repeats = l.background_repeat,
        .clips = l.background_clip,
        .origins = l.background_origin,
        .attachments = p.background_attachment,
        .blends = p.background_blend_mode,
    });
}

/// Whether a corner of this style's radius is a number of
/// `Rules.internRadius`.
pub inline fn hasRadii(s: *const Style, rules: *const Rules) bool {
    if (rules.corner_radii.count == 0) return false;
    const radius = s.radius;
    return radius.top_left < 0 or radius.top_right < 0 or radius.bottom_right < 0 or radius.bottom_left < 0;
}

/// The corners that `p` and `radius` give past the lengths of the radius,
/// with the radii that a corner of it is a number of.
inline fn contourOf(p: *const MoreLayers, rules: *const Rules, radius: geometry.Corners) style.paint.Contour {
    var given: style.paint.Contour = .{
        .shapes = .{ p.corner_top_left_shape, p.corner_top_right_shape, p.corner_bottom_right_shape, p.corner_bottom_left_shape },
        .border_shape = p.border_shape,
    };
    for (&given.radii, [4]f32{ radius.top_left, radius.top_right, radius.bottom_right, radius.bottom_left }) |*held, corner| {
        if (corner < 0) held.* = rules.corner_radii.radiusOf(corner);
    }
    return given;
}

/// Puts in `decor` the images that the sheet's longhands of the mask, the
/// border image and the border of the mask give in place of the body's,
/// kept in `rules` while the sheet stands. The mask's layers replace those
/// `painting` paints when a motion moves them. `has_radii` says whether a
/// corner of the radius of `computed` is a number of `Rules.internRadius`.
fn composeImages(l: *const Layers, p: *const MoreLayers, gpa: Allocator, rules: *Rules, decor: *Tape.Decor, painting: ?*const Tape.Effect, computed: *const Style, has_radii: bool) Allocator.Error!void {
    const has_mask = l.mask_image.len != 0;
    if (!has_mask and l.more_layers == null and !has_radii) return;
    const has_border = p.border_image_source != .none;
    const has_mask_border = p.mask_border_source != .none;
    // How the pictures of the layers are drawn goes with the group.
    const has_look = ((p.image_rendering != null or p.image_orientation != null) and (has_mask or has_border or has_mask_border or decor.effect.backgrounds.len != 0)) or
        (p.image_orientation == .none and decor.image != null);
    const given = contourOf(p, rules, if (has_radii) computed.radius else .{});
    const contour: ?style.paint.Contour = if (std.meta.eql(given, .{})) null else given;
    const view_box = if (decor.image != null) p.object_view_box else null;
    const object_position = if (p.object_position) |*at| (if (decor.image != null and at.isCalculated()) at else null) else null;
    if (!has_mask and !has_border and !has_mask_border and !has_look and contour == null and view_box == null and object_position == null) return;
    var group: style.Images = if (l.images) |own| own.* else .{};
    if (has_mask) {
        var layers: [16]style.Background = undefined;
        var placed: [layers.len]style.paint.ComposedImage = undefined;
        const made = classes.layersOf(&layers, &placed, .{
            .images = l.mask_image[0..@min(l.mask_image.len, layers.len)],
            .sizes = l.mask_size,
            .positions = l.mask_position,
            .repeats = l.mask_repeat,
            .clips = p.mask_clip,
            .origins = p.mask_origin,
            .modes = p.mask_mode,
            .composites = p.mask_composite,
            .origin = .border_box,
            .is_mask = true,
        });
        const current: []const style.Background = if (painting) |effect| if (effect.images) |images| images.mask else &.{} else &.{};
        group.mask = if (made.len == 0) &.{} else try rules.moving.intern(gpa, rules, current, made);
    }
    if (has_border) group.border = classes.borderImageOf(p.border_image_source, p.border_image_slice, p.border_image_width, p.border_image_outset, p.border_image_repeat, null, false);
    if (has_mask_border) group.mask_border = classes.borderImageOf(p.mask_border_source, p.mask_border_slice, p.mask_border_width, p.mask_border_outset, p.mask_border_repeat, p.mask_border_mode, true);
    if (contour) |held| group.contour = held;
    if (view_box) |shape| group.view_box = shape;
    if (object_position) |at| group.object_position = at;
    if (p.image_rendering) |rendering| group.rendering = rendering;
    if (p.image_orientation) |turn| group.turn = turn;
    decor.effect.images = if (group.isEmpty()) null else try rules.internImages(gpa, group);
}

/// The index in `tape` of the decoration of element `node`, whose computed
/// layers are `computed` and declared ones `declared_layers`: the body's
/// when no sheet set any part of it, and else the sheet's. A null color is
/// `currentcolor`, with `current`, the element's color, beside it.
fn decorationIndex(gpa: Allocator, rules: *const Rules, tape: *Tape, node: u32, computed: *const Layers, declared_layers: *const Layers, declared_decor: ?Tape.Decor, current: Color) Allocator.Error!u16 {
    if (computed.isDecoratedAs(declared_layers)) return if (declared_decor) |found| found.effect.text_decoration else 0;
    const made = computed.decoration() orelse return 0;
    const entry: text_decoration.Declared.Entry = .{ .declared = made, .color = made.color orelse current };
    if (rules.moving_lines == node) return text_decoration.Declared.internMoving(gpa, tape, node, entry);
    return text_decoration.Declared.intern(gpa, &tape.decorations, node, entry);
}

/// `shape`, which `clip` gives, where the element is absolutely positioned,
/// and none elsewhere (css-masking-1 §clip-property).
fn clipIfAbsolute(s: *const Style, shape: *const style.ClipPath) ?*const style.ClipPath {
    return switch (s.rare(.placement).position) {
        .absolute, .fixed => shape,
        else => null,
    };
}

/// Writes to `drawn` this style without what draws nothing of its border and
/// would only take a decor: the style and the color of a side that is `none`
/// and has no width, and the color of a side that is the whole border's. A
/// color stays where `body`, what the element declared, gave its side one too.
/// Returns whether it has something such, and leaves `drawn` alone where not.
fn dropUndrawn(s: *const Style, body: *const Style, drawn: *Style) bool {
    var has_dropped = false;
    inline for (.{ "top", "right", "bottom", "left" }) |name| {
        const style_name = "border_" ++ name ++ "_style";
        const color_name = "border_" ++ name ++ "_color";
        const is_undrawn = @field(s, style_name) == .none and @field(s.border_widths, name) == 0;
        if (is_undrawn) {
            if (!has_dropped) drawn.* = s.*;
            has_dropped = true;
            @field(drawn, style_name) = .solid;
        }
        if (@field(body, color_name) == null) if (@field(s, color_name)) |color| {
            if (is_undrawn or std.meta.eql(color, s.border_color)) {
                if (!has_dropped) drawn.* = s.*;
                has_dropped = true;
                @field(drawn, color_name) = null;
            }
        };
    }
    return has_dropped;
}

/// Whether an element of this style paints as one of `other`: the same
/// shadow, gradient, opacity and everything of `style/paint.zig`, whose
/// outline the layers hold. The layers compare their rarer group by its
/// pointer, so two styles that hold equal ones apart paint anew, which
/// costs a decor and never a wrong picture. Inlined, as the restyle asks it
/// of every element.
pub inline fn paintsAs(s: *const Style, other: *const Style) bool {
    if (!std.meta.eql(s.shadow, other.shadow) or !std.meta.eql(s.gradient, other.gradient) or s.opacity != other.opacity) return false;
    if (@reduce(.Or, s.borderStyles() != other.borderStyles())) return false;
    inline for (.{ "border_top_color", "border_right_color", "border_bottom_color", "border_left_color" }) |name| {
        if (!eqlDeep(@field(s, name), @field(other, name))) return false;
    }
    return s.layers == other.layers or s.rare(.layers).paintsAs(other.rare(.layers));
}

/// The style of each side of the border, which stand beside each other in a
/// `Style`, so that two styles compare all four at once.
inline fn borderStyles(s: *const Style) @Vector(4, u8) {
    return .{ @backingInt(s.border_top_style), @backingInt(s.border_right_style), @backingInt(s.border_bottom_style), @backingInt(s.border_left_style) };
}

/// Whether the decor `kept` paints what `next` asks for, or none, a
/// picture's look among what they paint, and from the same lists: equal ones
/// of another sheet, or of a value that the resolver forgot, are about to go.
/// An empty one, which a motion gives an element to write in, may stay where
/// `next` is none.
pub fn eqlDecor(kept: ?*const Tape.Decor, next: ?*const Tape.Decor) bool {
    const x = kept orelse return next == null;
    const empty: Tape.Decor = .{ .node = 0, .shadow = null, .gradient = null, .opacity = 1 };
    const y = next orelse &empty;
    return std.meta.eql(x.shadow, y.shadow) and std.meta.eql(x.gradient, y.gradient) and x.opacity == y.opacity and eqlEffect(&x.effect, &y.effect) and std.meta.eql(x.image, y.image);
}

fn eqlEffect(a: *const Tape.Effect, b: *const Tape.Effect) bool {
    inline for (@typeInfo(Tape.Effect).@"struct".field_names) |name| {
        const x = @field(a, name);
        const y = @field(b, name);
        const is_list = comptime switch (@typeInfo(@TypeOf(x))) {
            .pointer => |info| info.size == .slice,
            else => false,
        };
        if (is_list) {
            if (x.len != y.len or (x.len != 0 and x.ptr != y.ptr)) return false;
        } else if (!eqlDeep(x, y)) return false;
    }
    return true;
}

/// Sets the row and column gaps from a flex container's gap along its
/// direction and between its lines.
fn setGaps(s: *Style, gap: style.Distance, line_gap: style.Distance) void {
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

/// What an element's records hold past its columns and decor: its rare
/// layout and lengths, its grid, its 3D record, its clip, its position and
/// its place on a line, each one or none, and the alignment of the
/// paragraph it opens. Of the paragraph it keeps the alignment alone, so
/// that every restyled element copies two bytes and not a record.
pub const Records = struct {
    flexbox: ?Tape.RareLayout = null,
    /// The records few elements hold, each a pointer, so that an element
    /// with none copies and compares eight bytes for each: into the tape
    /// for what an element holds now, which a write of the tape's lists
    /// moves, and into the arena of the restyle, as `kept` leaves them, for
    /// what it declared.
    grid: ?*const Tape.Grid = null,
    transform: ?*const Tape.Transform = null,
    clip: ?*const Tape.Clip = null,
    position: ?*const Tape.Position = null,
    /// Its place on a line: its `vertical-align` and the `unicode-bidi` of its
    /// inline box, which few elements set. Behind a pointer, since in line
    /// every restyled element built and compared them, about 0.1% of the
    /// benchmark's sheet scenes.
    inline_align: ?*const Tape.InlineAlign = null,
    /// What the rare layout record's lengths hold past their fields, which the
    /// tape keeps beside the record, as `Tape.RareLayout.lengths` says, so
    /// that the record's own `lengths` names a place in one tape and
    /// counts for nothing here.
    lengths: ?*const style.Lengths = null,
    text_align: ?inline_layout.TextAlign = null,
    /// The direction, the visibility and the `pointer-events` its record of
    /// `Tape.Inherited` holds, each none where it holds none, which inherits.
    handed: Handed = .{},
    /// The `unicode-bidi` of the paragraph it opens, null when it opens
    /// none.
    paragraph_bidi: ?text.bidi.UnicodeBidi = null,

    /// What an element's record of `Tape.Inherited` hands down beside what it
    /// declared, its direction, visibility and `pointer-events`, in one byte, as
    /// `std.elf.Elf32.Sym.Other` keeps a symbol's visibility. As two optionals
    /// they cost the benchmark's sheet scenes 0.4% in `of`, `isEmpty` and `eql`.
    pub const Handed = bitpack struct(u8) {
        direction: Optional(text.bidi.Direction) = .none,
        visibility: Optional(style.Visibility) = .none,
        skips_contents: bool = false,
        pointer_events: Optional(style.PointerEvents) = .none,

        pub fn of(direction: ?text.bidi.Direction, visibility: ?style.Visibility, pointer_events: ?style.PointerEvents) Handed {
            return .{ .direction = .fromOptional(direction), .visibility = .fromOptional(visibility), .pointer_events = .fromOptional(pointer_events) };
        }
    };

    /// A tag of the enum `T` or none, in one bit more than `T` takes, as
    /// `std.zig.Ast.OptionalTokenIndex` keeps a token or none.
    fn Optional(comptime T: type) type {
        const Int = @Int(.unsigned, @bitSizeOf(T) + 1);
        return enum(Int) {
            none = 0,
            _,

            const Self = @This();

            pub fn unwrap(optional: Self) ?T {
                return if (optional == .none) null else @fromBackingInt(@intCast(@backingInt(optional) - 1));
            }

            pub fn fromOptional(value: ?T) Self {
                return if (value) |found| @fromBackingInt(@as(Int, @backingInt(found)) + 1) else .none;
            }
        };
    }

    /// Whether they give the element `display: none`.
    pub fn isHidden(records: *const Records) bool {
        return if (records.flexbox) |flexbox| flexbox.display == .none else false;
    }

    /// The records of the element at `node`, the rare ones in the tape.
    pub fn of(tape: *const Tape, node: u32) Records {
        // Written in place, so that the records go straight to where the
        // caller keeps them: a result that `of` wrote first and returned
        // took a copy of all of them, which every element restyled paid.
        const paragraphs = tape.paragraphScratch();
        const paragraph: ?*const Tape.Paragraph = if (paragraphs) |found| (if (find(Tape.Paragraph, found.declared.items, node)) |i| &found.declared.items[i] else null) else null;
        const alignment: ?*const Tape.InlineAlign = if (paragraphs) |found| (if (find(Tape.InlineAlign, found.alignments.items, node)) |i| &found.alignments.items[i] else null) else null;
        const inherited: ?*const Tape.Inherited = if (find(Tape.Inherited, tape.inherited.items, node)) |i| &tape.inherited.items[i] else null;
        const flexbox: ?*const Tape.RareLayout = if (find(Tape.RareLayout, tape.rare_layouts.items, node)) |i| &tape.rare_layouts.items[i] else null;
        return .{
            .flexbox = if (flexbox) |found| found.* else null,
            .lengths = if (flexbox) |found| tape.lengthsOf(found) else null,
            .grid = if (find(Tape.Grid, tape.grids.items, node)) |i| &tape.grids.items[i] else null,
            .transform = if (tape.transformOf(node)) |i| &tape.declaredTransforms()[i] else null,
            .clip = if (tape.clipOf(node)) |i| &tape.clips.items[i] else null,
            .position = if (find(Tape.Position, tape.declaredPositions(), node)) |i| &tape.declaredPositions()[i] else null,
            .inline_align = alignment,
            .text_align = if (paragraph) |found| found.text_align else null,
            .handed = if (inherited) |found| handed: {
                var handed: Handed = .of(found.direction, found.visibility, found.pointer_events.unwrap());
                handed.skips_contents = found.skips_contents;
                break :handed handed;
            } else .{},
            .paragraph_bidi = if (paragraph) |found| found.unicode_bidi else null,
        };
    }

    /// The records with each rare one copied into `arena`, so that they
    /// outlive a write of the lists they were in. Inline, so that a caller
    /// copies the records once: out of line, it copied them in and out.
    pub inline fn kept(records: Records, arena: Allocator) Allocator.Error!Records {
        var result = records;
        inline for (rare_names) |name| {
            if (@field(records, name)) |found| @field(result, name) = try copyOne(arena, found.*);
        }
        return result;
    }

    /// The names of the rare records.
    const rare_names = .{ "grid", "transform", "clip", "position", "inline_align", "lengths" };

    /// The records as values, which outlive any restyle: what a view keeps
    /// of what an element declared.
    pub const Values = struct {
        flexbox: ?Tape.RareLayout = null,
        grid: ?Tape.Grid = null,
        transform: ?Tape.Transform = null,
        clip: ?Tape.Clip = null,
        position: ?Tape.Position = null,
        inline_align: ?Tape.InlineAlign = null,
        lengths: ?style.Lengths = null,
        text_align: ?inline_layout.TextAlign = null,
        handed: Handed = .{},
        paragraph_bidi: ?text.bidi.UnicodeBidi = null,

        /// The records these values hold, the rare ones pointing at them,
        /// good while the values stand where they are.
        pub fn borrow(values: *const Values) Records {
            var result: Records = undefined;
            inline for (@typeInfo(Values).@"struct".field_names) |name| {
                if (comptime isRare(name)) {
                    @field(result, name) = if (@field(values, name)) |*found| found else null;
                } else @field(result, name) = @field(values, name);
            }
            return result;
        }

        /// The records these values hold, the rare ones copied into
        /// `arena`.
        pub fn records(values: *const Values, arena: Allocator) Allocator.Error!Records {
            var result: Records = undefined;
            inline for (@typeInfo(Values).@"struct".field_names) |name| {
                if (comptime isRare(name)) {
                    @field(result, name) = if (@field(values, name)) |found| try copyOne(arena, found) else null;
                } else @field(result, name) = @field(values, name);
            }
            return result;
        }
    };

    /// The records as values.
    pub fn toValues(records: *const Records) Values {
        var result: Values = undefined;
        inline for (@typeInfo(Values).@"struct".field_names) |name| {
            if (comptime isRare(name)) {
                @field(result, name) = if (@field(records, name)) |found| found.* else null;
            } else @field(result, name) = @field(records, name);
        }
        return result;
    }

    fn isRare(comptime name: []const u8) bool {
        inline for (rare_names) |rare_name| {
            if (comptime std.mem.eql(u8, name, rare_name)) return true;
        }
        return false;
    }

    fn copyOne(arena: Allocator, value: anytype) Allocator.Error!*const @TypeOf(value) {
        const made = try arena.create(@TypeOf(value));
        made.* = value;
        return made;
    }

    /// Whether the records `b` declare what `a` asks for, whatever layout
    /// and paint wrote in them since. An empty record, which a motion gives
    /// an element to write in, may stay where `a` asks for none, but one
    /// that `a` asks for has to be there, since layout reads that it is.
    pub fn eql(a: *const Records, b: *const Records) bool {
        return eqlRareLayout(&a.flexbox, &b.flexbox) and eqlLengths(a.lengths, b.lengths) and eqlGrid(a.grid, b.grid) and
            eqlTransform(a.transform, b.transform) and eqlClip(a.clip, b.clip) and eqlPosition(a.position, b.position) and
            eqlInlineAlign(a.inline_align, b.inline_align) and a.text_align == b.text_align and
            a.handed == b.handed and a.paragraph_bidi == b.paragraph_bidi;
    }

    /// Whether the element holds no record, nor a direction or a
    /// visibility.
    pub fn isEmpty(records: *const Records) bool {
        return records.flexbox == null and records.grid == null and records.transform == null and records.clip == null and records.position == null and
            records.inline_align == null and records.text_align == null and records.handed == Handed{};
    }

    /// `eql` for the rare layout record, past the place each names in its
    /// tape for its lengths, which `eqlLengths` compares.
    fn eqlRareLayout(a: *const ?Tape.RareLayout, b: *const ?Tape.RareLayout) bool {
        const y = if (b.*) |*found| found else return a.* == null;
        const empty: Tape.RareLayout = .{ .node = y.node };
        const x = if (a.*) |*found| found else &empty;
        inline for (@typeInfo(Tape.RareLayout).@"struct".field_names) |name| {
            if (comptime std.mem.eql(u8, name, "lengths")) continue;
            // A gap that a sheet writes as zero is a negative one, which is not that
            // of an element with none (`style.columns.isNormal`).
            const is_same = if (comptime std.mem.eql(u8, name, "line_gap")) @as(u32, @bitCast(x.line_gap)) == @as(u32, @bitCast(y.line_gap)) else std.meta.eql(@field(x, name), @field(y, name));
            if (!is_same) return false;
        }
        return true;
    }

    /// Whether two records' lengths hold the same past their fields, where
    /// none holds what an empty one does, as layout reads them.
    fn eqlLengths(a: ?*const style.Lengths, b: ?*const style.Lengths) bool {
        if (a == null and b == null) return true;
        const empty: style.Lengths = .{};
        return std.meta.eql((a orelse &empty).*, (b orelse &empty).*);
    }

    fn eqlGrid(a: ?*const Tape.Grid, b: ?*const Tape.Grid) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x.template == y.template and std.meta.eql(x.subgrid, y.subgrid) and std.meta.eql(x.column, y.column) and
            std.meta.eql(x.row, y.row) and x.justify_self == y.justify_self and x.justify_items == y.justify_items;
    }

    fn eqlTransform(a: ?*const Tape.Transform, b: ?*const Tape.Transform) bool {
        const y = b orelse return a == null;
        const empty: Tape.Transform = comptime .init(0, .{});
        const x = a orelse &empty;
        return std.meta.eql(x.matrix, y.matrix) and x.sized == y.sized and std.meta.eql(x.origin, y.origin) and x.style == y.style and
            std.meta.eql(x.perspective, y.perspective) and std.meta.eql(x.perspective_origin, y.perspective_origin) and
            x.backface == y.backface and x.is_contained == y.is_contained and x.transition == y.transition and x.animation == y.animation and
            std.meta.eql(x.individual, y.individual);
    }

    /// Whether two places on a line are the same, wherever each element
    /// is.
    fn eqlInlineAlign(a: ?*const Tape.InlineAlign, b: ?*const Tape.InlineAlign) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x.vertical_align == y.vertical_align and x.unicode_bidi == y.unicode_bidi and x.white_space_trim == y.white_space_trim and x.wrap_inside == y.wrap_inside and x.decoration_break == y.decoration_break and x.clamp == y.clamp;
    }

    fn eqlClip(a: ?*const Tape.Clip, b: ?*const Tape.Clip) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x.scroll == y.scroll and x.scrollbar == y.scrollbar and x.edge == y.edge;
    }

    fn eqlPosition(a: ?*const Tape.Position, b: ?*const Tape.Position) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return std.meta.eql(x.*, y.*);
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

/// Puts what `records` hold over this style, with its rare groups written
/// into `arena`.
pub fn putRecords(result: *Style, arena: Allocator, records: *const Records) Allocator.Error!void {
    const s = result.*;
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
        // A mark of a `calc-size()` is no ratio.
        result.aspect_ratio = @max(flexbox.aspect_ratio, 0);
        result.box_sizing = flexbox.box_sizing;
        result.float = flexbox.float;
        result.clear = flexbox.clear;
        // Layout puts the shares of the padding into the column, which the
        // body declared without them.
        result.padding = inside(result.padding, flexbox.padding_added);
        var contained: [2]style.IntrinsicSize.Extent = @splat(.none);
        if (records.lengths) |found| {
            contained = .{ .of(found.contained.w, found.is_contained_width_auto), .of(found.contained.h, found.is_contained_height_auto) };
            var lengths = found.*;
            lengths.inset = .{};
            lengths.calculations.inset = .{};
            lengths.contained = .{};
            lengths.is_contained_width_auto = false;
            lengths.is_contained_height_auto = false;
            lengths.clip_margin = .{};
            lengths.float_shape = null;
            lengths.gap_rules = null;
            try result.setLengths(arena, lengths);
            if (found.clip_margin.isSet()) try result.setClipMargin(arena, found.clip_margin);
        } else result.lengths = null;
        const own = flexbox.table;
        try result.setRare(arena, .table, .{
            .table_layout = own.layout,
            .border_collapse = if (own.has_border_collapse) own.border_collapse else null,
            .border_spacing = if (own.has_border_spacing) flexbox.border_spacing else null,
            .caption_side = if (own.has_caption_side) own.caption_side else null,
            .empty_cells = if (own.has_empty_cells) own.empty_cells else null,
            .contain_intrinsic_width = contained[0],
            .contain_intrinsic_height = contained[1],
        });
        if (records.lengths) |found| if (found.float_shape) |shape| {
            try result.setRare(arena, .float_shape, .{ .shape_outside = &shape.outside, .shape_margin = shape.margin, .shape_image_threshold = shape.threshold });
        };
        if (records.lengths) |found| if (found.gap_rules) |rules| try result.setRare(arena, .gap_rules, .of(rules));
        if (flexbox.display == .table_cell) result.vertical_align = inlineAlignOf(flexbox.vertical_align);
        if (flexbox.gap_percent != 0) {
            result.row_gap.percent = flexbox.gap_percent;
            result.column_gap.percent = flexbox.gap_percent;
        }
        if (!std.math.isPositiveZero(flexbox.line_gap) or flexbox.line_gap_percent != 0) {
            const along = if (s.direction == .row) result.column_gap else result.row_gap;
            result.setGaps(along, .{ .px = flexbox.line_gap, .percent = flexbox.line_gap_percent });
        }
    }
    if (records.grid) |record| try result.putGrid(arena, record);
    if (records.transform) |transform| try result.putTransform(arena, transform);
    if (records.position) |record| {
        const offsets: geometry.Edges = if (records.lengths) |found| found.inset else .{};
        const calculations: style.CalculatedSides = if (records.lengths) |found| found.calculations.inset else .{};
        try result.setRare(arena, .placement, .{
            .position = record.position,
            .inset_top = .{ .length = record.inset.top, .offset = offsets.top, .calculation = calculations.top },
            .inset_right = .{ .length = record.inset.right, .offset = offsets.right, .calculation = calculations.right },
            .inset_bottom = .{ .length = record.inset.bottom, .offset = offsets.bottom, .calculation = calculations.bottom },
            .inset_left = .{ .length = record.inset.left, .offset = offsets.left, .calculation = calculations.left },
            .z_index = record.z_index,
        });
    }
    if (records.clip) |clip| {
        result.putClip(clip);
        // The width of the bars that `Ui.styleScrollbar` asked of the clip.
        if (clip.scrollbar != .auto) try result.set(arena, .scrollbar_width, .{ .scrollbar_width = clip.scrollbar });
    }
    if (records.text_align) |text_align| result.text_align = text_align;
    if (records.inline_align) |found| result.vertical_align = found.vertical_align;
    if (records.handed.direction.unwrap()) |direction| result.text_direction = direction;
    const inline_bidi: ?text.bidi.UnicodeBidi = if (records.inline_align) |found| found.unicode_bidi else null;
    if (records.paragraph_bidi orelse inline_bidi) |unicode_bidi| result.unicode_bidi = unicode_bidi;
    // One test for the two, as few elements have either.
    if (records.handed.visibility != .none or records.handed.pointer_events != .none) {
        if (records.handed.visibility.unwrap()) |visibility| try result.set(arena, .visibility, .{ .visibility = visibility });
        if (records.handed.pointer_events.unwrap()) |pointer_events| try result.set(arena, .pointer_events, .{ .pointer_events = pointer_events });
    }
}

/// Puts the overflow that `clip` keeps over this style. The clip of an element
/// whose `display` is `none` keeps the pointer out, and clips nothing that shows.
pub inline fn putClip(result: *Style, clip: *const Tape.Clip) void {
    if (clip.scroll != .none or result.display == .none) return;
    result.overflow_x = if (clip.edge.is_open_across) .visible else if (clip.edge.is_fixed_across) .clip else .hidden;
    result.overflow_y = if (clip.edge.is_open_down) .visible else if (clip.edge.is_fixed_down) .clip else .hidden;
}

/// Puts what `record` holds over this style, as `putRecords` does. Out of
/// line, since few elements are grids or items of one, so that `putRecords`
/// needs no register for it.
noinline fn putGrid(result: *Style, arena: Allocator, record: *const Tape.Grid) Allocator.Error!void {
    if (record.template) |template| {
        result.display = result.display.withGrid(template);
        const lanes = template.lanes orelse grid.Lanes{};
        try result.setRare(arena, .grid_template, .{
            .grid_template_columns = .{ .parts = template.columns, .is_subgrid = record.subgrid.columns },
            .grid_template_rows = .{ .parts = template.rows, .is_subgrid = record.subgrid.rows },
            .grid_template_areas = template.areas,
            .grid_auto_columns = template.auto_columns,
            .grid_auto_rows = template.auto_rows,
            .grid_auto_flow = .{ .flow = template.flow, .is_dense = template.is_dense },
            .grid_lanes_direction = .{ .direction = lanes.direction, .is_fill_reversed = lanes.is_fill_reversed, .is_track_reversed = lanes.is_track_reversed },
            .grid_lanes_pack = if (lanes.is_dense) .dense else .normal,
            .fit_tolerance = if (template.lanes == null or lanes.is_tolerance_normal) .normal else if (lanes.tolerance == .auto) .infinite else .{ .distance = lanes.tolerance.toDistance().distance },
            .lanes_em = if (lanes.is_tolerance_normal) lanes.tolerance.fixed else 16,
        });
        result.justify_items = .{ .alignment = template.justify_items };
        result.grid_align_items = template.align_items;
        result.grid_justify_content = template.justify_content;
        result.grid_align_content = template.align_content;
        const row_gap = template.row_gap.toDistance();
        const column_gap = template.column_gap.toDistance();
        result.row_gap = row_gap.distance;
        result.column_gap = column_gap.distance;
        if (row_gap.calculation != null or column_gap.calculation != null) {
            var lengths: style.Lengths = if (result.lengths) |found| found.* else .{};
            lengths.calculations.row_gap = row_gap.calculation;
            lengths.calculations.column_gap = column_gap.calculation;
            try result.setLengths(arena, lengths);
        }
    }
    try result.setRare(arena, .grid_lines, .{
        .grid_column_start = record.column.start,
        .grid_column_end = record.column.end,
        .grid_row_start = record.row.start,
        .grid_row_end = record.row.end,
    });
    result.justify_self = record.justify_self;
    if (record.justify_items != .auto) result.justify_items = .{ .alignment = record.justify_items };
}

/// Puts what `transform` holds over this style, as `putGrid` does for a grid.
noinline fn putTransform(result: *Style, arena: Allocator, transform: *const Tape.Transform) Allocator.Error!void {
    try result.setRare(arena, .transforms, .{
        .transform = transform.matrix,
        .sized_transform = transform.sized,
        .transform_origin = transform.origin,
        .transform_style = transform.style,
        .perspective = transform.perspective,
        .perspective_origin = transform.perspective_origin,
        .backface_visibility = transform.backface,
        .translate = transform.individual.translate,
        .rotate = transform.individual.rotate,
        .scale = transform.individual.scale,
        .transform_box = transform.individual.box,
        .will_change = transform.individual.will_change,
        .offset_path = if (transform.individual.offset) |offset| &offset.path else null,
        .offset_distance = transform.individual.distance,
        .offset_rotate = if (transform.individual.offset) |offset| offset.rotate else .{},
        .offset_anchor = if (transform.individual.offset) |offset| offset.anchor else null,
        .offset_position = if (transform.individual.offset) |offset| offset.position else .normal,
    });
}

/// The `vertical-align` that puts an element on its line where a cell's
/// puts its content.
fn inlineAlignOf(vertical_align: style.VerticalAlign) inline_layout.VerticalAlign {
    return switch (vertical_align) {
        .baseline => .baseline,
        .middle => .middle,
        .top => .top,
        .bottom => .bottom,
    };
}

/// The value of `property`, a property of the text's spacing group, of its
/// wrapping group, `padding`, a side of it or a gap with a calculation, or a
/// longhand of `vertical-align`.
/// Each is built on the stack, so `get` reaches them through this one call: two such
/// arms in `get` made LLVM set up a frame in `get`, six instructions for every
/// property compared.
noinline fn getWide(s: *const Style, property: Property) Value {
    return switch (property) {
        .padding => s.getLength(.padding),
        .padding_top => .ofPadding(.top, s.padding, s.lengths),
        .padding_right => .ofPadding(.right, s.padding, s.lengths),
        .padding_bottom => .ofPadding(.bottom, s.padding, s.lengths),
        .padding_left => .ofPadding(.left, s.padding, s.lengths),
        inline .row_gap, .column_gap => |tag| .ofGap(s.gapOf(tag)),
        .alignment_baseline, .baseline_shift, .baseline_source => .ofAlign(property, s.vertical_align),
        .letter_spacing, .word_spacing, .text_indent, .tab_size, .text_transform, .font_family, .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis_weight, .font_synthesis_style, .font_synthesis_small_caps, .font_synthesis_position, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_trim, .text_box_edge, .text_autospace, .text_autospace_size, .hanging_punctuation, .text_fit, .dominant_baseline, .ruby_position, .ruby_align, .ruby_overhang, .writing_mode, .text_orientation, .text_combine_upright => s.getText(property),
        .white_space_collapse, .text_wrap_mode, .text_wrap_style, .overflow_wrap, .word_break, .line_break, .hyphens, .text_align_last, .text_justify, .text_overflow, .text_overflow_strings, .line_clamp, .block_ellipsis, .continues, .box_orient, .white_space_trim, .wrap_inside => s.getWrap(property),
        .text_emphasis_style, .text_emphasis_color, .text_emphasis_position, .text_emphasis_skip, .text_fill_color => s.getEmphasis(property),
        else => unreachable,
    };
}

/// The value of `property`, a property of the text's spacing group, in
/// this style: what it inherits where the group leaves it null.
fn getText(s: *const Style, property: Property) Value {
    const group = s.text_spacing orelse return .inherit;
    return switch (property) {
        inline .letter_spacing, .word_spacing, .text_indent, .tab_size, .text_transform, .font_family, .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis_weight, .font_synthesis_style, .font_synthesis_small_caps, .font_synthesis_position, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_trim, .text_box_edge, .text_autospace, .text_autospace_size, .hanging_punctuation, .text_fit, .dominant_baseline, .ruby_position, .ruby_align, .ruby_overhang, .writing_mode, .text_orientation, .text_combine_upright => |tag| if (@field(group, @tagName(tag)) == null)
            .inherit
        else
            .of(FieldOf(tag), @field(group, @tagName(tag))),
        else => unreachable,
    };
}

/// The value of `property`, a property of the wrapping group, in this
/// style: what it inherits where the group leaves it null, as `getText`
/// reads the spacing group.
fn getWrap(s: *const Style, property: Property) Value {
    const group = (s.text_spacing orelse return .inherit).text_wrap orelse return .inherit;
    return switch (property) {
        inline .white_space_collapse, .text_wrap_mode, .text_wrap_style, .overflow_wrap, .word_break, .line_break, .hyphens, .text_align_last, .text_justify, .text_overflow, .text_overflow_strings, .line_clamp, .block_ellipsis, .continues, .box_orient, .white_space_trim, .wrap_inside => |tag| if (@field(group, @tagName(tag)) == null)
            .inherit
        else
            .of(FieldOf(tag), @field(group, @tagName(tag))),
        else => unreachable,
    };
}

/// Sets `property`, a property of the wrapping group, to `value`, as
/// `setText` sets one of the spacing group.
noinline fn setWrap(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    switch (property) {
        inline .white_space_collapse, .text_wrap_mode, .text_wrap_style, .overflow_wrap, .word_break, .line_break, .hyphens, .text_align_last, .text_justify, .text_overflow, .text_overflow_strings, .line_clamp, .block_ellipsis, .continues, .box_orient, .white_space_trim, .wrap_inside => |tag| {
            const field: FieldOf(tag) = if (value == .inherit) null else value.as(FieldOf(tag));
            if (!s.hasRare(.text_wrap) and field == null) return;
            var group = s.rare(.text_wrap).*;
            @field(group, @tagName(tag)) = field;
            try s.setRare(arena, .text_wrap, group);
        },
        else => unreachable,
    }
}

/// The value of `property`, a property of the group of emphasis marks, as
/// `getWrap` reads the wrapping group.
fn getEmphasis(s: *const Style, property: Property) Value {
    const group = s.rare(.emphasis);
    return switch (property) {
        inline .text_emphasis_style, .text_emphasis_color, .text_emphasis_position, .text_emphasis_skip, .text_fill_color => |tag| if (@field(group, @tagName(tag)) == null)
            .inherit
        else
            .of(FieldOf(tag), @field(group, @tagName(tag))),
        else => unreachable,
    };
}

/// Sets `property`, a property of the group of emphasis marks, to `value`, as
/// `setWrap` sets one of the wrapping group.
noinline fn setEmphasis(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    switch (property) {
        inline .text_emphasis_style, .text_emphasis_color, .text_emphasis_position, .text_emphasis_skip, .text_fill_color => |tag| {
            var group = s.rare(.emphasis).*;
            @field(group, @tagName(tag)) = if (value == .inherit) null else value.as(FieldOf(tag));
            try s.setRare(arena, .emphasis, group);
        },
        else => unreachable,
    }
}

/// Sets `property`, a property of the text's spacing group, to `value`,
/// as `set` does. Out of line, so that its arms add nothing to `set`.
noinline fn setText(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    switch (property) {
        inline .letter_spacing, .word_spacing, .text_indent, .tab_size, .text_transform, .font_family, .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis_weight, .font_synthesis_style, .font_synthesis_small_caps, .font_synthesis_position, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_trim, .text_box_edge, .text_autospace, .text_autospace_size, .hanging_punctuation, .text_fit, .dominant_baseline, .ruby_position, .ruby_align, .ruby_overhang, .writing_mode, .text_orientation, .text_combine_upright => |tag| {
            const field: FieldOf(tag) = if (value == .inherit) null else value.as(FieldOf(tag));
            if (s.text_spacing == null and field == null) return;
            var group = s.rare(.text_spacing).*;
            @field(group, @tagName(tag)) = field;
            try s.setRare(arena, .text_spacing, group);
        },
        else => unreachable,
    }
}

/// The value of `property`, whose field holds a length and `lengths` what
/// a percentage adds, the padding's share or the ratio's `auto`, as `get`
/// reads it. Inline, so that each arm of `get` reads its field and its part
/// of `lengths` as directly as a plain field is read.
inline fn getLength(s: *const Style, comptime property: Property) Value {
    const lengths: *const style.Lengths = s.lengths orelse &.{};
    return switch (property) {
        .width, .height => .{ .extent = .{ .sizing = @field(s, @tagName(property)), .offset = @field(lengths, @tagName(property)), .calculation = @field(lengths.calculations, @tagName(property)) } },
        .flex_basis => .{ .mixed_basis = .{ .length = s.flex_basis, .offset = lengths.basis, .calculation = lengths.calculations.basis } },
        .padding => .{ .padding = .init(s.padding, s.lengths) },
        .aspect_ratio => .{ .ratio = .{ .ratio = s.aspect_ratio, .is_auto = lengths.is_ratio_auto } },
        .min_width, .max_width, .min_height, .max_height => .{ .mixed = .{
            .length = @field(s, @tagName(property)),
            .offset = @field(lengths, @tagName(property)),
            .calculation = @field(lengths.calculations, @tagName(property)),
        } },
        .margin_top, .margin_right, .margin_bottom, .margin_left => .{ .mixed = .{
            .length = @field(s, @tagName(property)),
            .offset = @field(lengths.margin, sideOf(property)),
            .calculation = @field(lengths.calculations.margin, sideOf(property)),
        } },
        // `get` reads a side with a calculation through `getWide`.
        .padding_top, .padding_right, .padding_bottom, .padding_left => .{ .gap = .{ .px = @field(s.padding, sideOf(property)), .percent = @field(lengths.padding, sideOf(property)) } },
        else => comptime unreachable,
    };
}

/// The gap `property`, with what gives it in place of its length.
pub fn gapOf(s: *const Style, comptime property: Property) style.paint.AnyDistance {
    return .{ .distance = @field(s, @tagName(property)), .calculation = if (s.lengths) |lengths| @field(lengths.calculations, @tagName(property)) else null };
}

/// Sets the gap `property` where its value or `lengths` holds a calculation.
/// Out of line, as few gaps have one.
noinline fn setGap(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    const gap = value.asGap();
    switch (property) {
        inline .row_gap, .column_gap => |tag| {
            @field(s, @tagName(tag)) = gap.distance;
            var lengths: style.Lengths = if (s.lengths) |found| found.* else .{};
            if (@field(lengths.calculations, @tagName(tag)) == gap.calculation) return;
            @field(lengths.calculations, @tagName(tag)) = gap.calculation;
            try s.setLengths(arena, lengths);
        },
        else => unreachable,
    }
}

/// The side of the margin or of the padding that `property` sets alone.
fn sideOf(comptime property: Property) []const u8 {
    const name = @tagName(property);
    return name[std.mem.findScalar(u8, name, '_').? + 1 ..];
}

/// Writes `value` into the field of `property`, whose field holds a length
/// and `lengths` what a percentage adds, and returns whether that was all:
/// the value adds nothing and this style has no `lengths`. `setOffset`
/// writes the rest.
inline fn setLengthField(s: *Style, comptime property: Property, value: Value) bool {
    const adds = switch (property) {
        // A size written as `calc-size()` adds its mark only where this
        // style has `lengths`: elsewhere the rare cascade marks it
        // (`markCalcSize`), so that no other size tests for the mark.
        .width, .height => adds: {
            const size = value.asSize();
            @field(s, @tagName(property)) = size.sizing;
            break :adds size.offset != 0;
        },
        .flex_basis => adds: {
            s.flex_basis = value.mixed_basis.length;
            break :adds value.mixed_basis.offset != 0;
        },
        .padding => adds: {
            s.padding = value.padding.px;
            break :adds !std.meta.eql(value.padding.share, geometry.Edges{});
        },
        .aspect_ratio => adds: {
            s.aspect_ratio = value.ratio.ratio;
            break :adds value.ratio.is_auto;
        },
        .min_width, .max_width, .min_height, .max_height, .margin_top, .margin_right, .margin_bottom, .margin_left => adds: {
            @field(s, @tagName(property)) = value.mixed.length;
            break :adds value.mixed.offset != 0;
        },
        .padding_top, .padding_right, .padding_bottom, .padding_left => adds: {
            if (value == .mixed) {
                @branchHint(.unlikely);
                @field(s.padding, sideOf(property)) = value.mixed.offset;
                break :adds true;
            }
            @field(s.padding, sideOf(property)) = value.gap.px;
            break :adds value.gap.percent != 0;
        },
        else => comptime unreachable,
    };
    return s.lengths == null and !adds;
}

/// Sets `property`, whose field holds a length and `lengths` what a
/// percentage adds, to `value`, as `set` does. Out of line, since inline
/// its arms made `set` move each value into float registers first, five
/// instructions for every property set.
noinline fn setLength(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    const is_done = switch (property) {
        inline .margin_top, .margin_right, .margin_bottom, .margin_left, .min_width, .max_width, .min_height, .max_height => |tag| s.setLengthField(tag, value),
        inline .width, .height, .flex_basis, .padding, .padding_top, .padding_right, .padding_bottom, .padding_left, .aspect_ratio => |tag| s.setLengthField(tag, value),
        else => unreachable,
    };
    if (!is_done) try s.setOffset(arena, property, value);
}

/// Writes what `value` adds to the field of `property` into this style's
/// `lengths`, which `setLengthField` leaves.
noinline fn setOffset(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    var lengths: style.Lengths = if (s.lengths) |found| found.* else .{};
    switch (property) {
        inline .width, .height => |tag| {
            @field(lengths, @tagName(tag)) = value.asSize().offset;
            @field(lengths.calculations, @tagName(tag)) = value.asSize().calculation;
            @field(lengths, "is_" ++ @tagName(tag) ++ "_calc_size") = value == .calc_size;
        },
        .flex_basis => {
            lengths.basis = value.mixed_basis.offset;
            lengths.calculations.basis = value.mixed_basis.calculation;
        },
        .padding => {
            lengths.padding = value.padding.share;
            lengths.calculations.padding = if (value.padding.calculations) |sides| sides.* else .{};
        },
        .aspect_ratio => lengths.is_ratio_auto = value.ratio.is_auto,
        inline .min_width, .max_width, .min_height, .max_height => |tag| {
            @field(lengths, @tagName(tag)) = value.mixed.offset;
            @field(lengths.calculations, @tagName(tag)) = value.mixed.calculation;
        },
        inline .margin_top, .margin_right, .margin_bottom, .margin_left => |tag| {
            @field(lengths.margin, sideOf(tag)) = value.mixed.offset;
            @field(lengths.calculations.margin, sideOf(tag)) = value.mixed.calculation;
        },
        inline .padding_top, .padding_right, .padding_bottom, .padding_left => |tag| {
            @field(lengths.padding, sideOf(tag)) = if (value == .mixed) style.Calculation.placeholder else value.gap.percent;
            @field(lengths.calculations.padding, sideOf(tag)) = value.calculation();
        },
        else => unreachable,
    }
    try s.setLengths(arena, lengths);
}

/// Marks the width or the height `property` as written with `calc-size()`,
/// which `set` leaves to the rare cascade. Out of line, as few sheets
/// write one.
pub noinline fn markCalcSize(s: *Style, arena: Allocator, property: Property) Allocator.Error!void {
    var lengths: style.Lengths = if (s.lengths) |found| found.* else .{};
    switch (property) {
        inline .width, .height => |tag| @field(lengths, "is_" ++ @tagName(tag) ++ "_calc_size") = true,
        else => unreachable,
    }
    try s.setLengths(arena, lengths);
}

/// Gives this style the clip margin that a tape holds, as a parent's.
noinline fn setClipMargin(s: *Style, arena: Allocator, margin: style.ClipMargin) Allocator.Error!void {
    var bars = s.rare(.scrollbars).*;
    inline for (.{ "top", "right", "bottom", "left" }) |side| @field(bars, "overflow_clip_margin_" ++ side) = @field(margin, side);
    try s.setRare(arena, .scrollbars, bars);
}

/// Gives this style `lengths`, written into `arena`, or none when every
/// part of it is zero and the style has no columns, no shape of a float and
/// no lines in its gaps.
fn setLengths(s: *Style, arena: Allocator, lengths: style.Lengths) Allocator.Error!void {
    if (std.meta.eql(lengths, style.Lengths{})) {
        s.lengths = if (s.hasRare(.columns) or s.hasRare(.float_shape) or s.hasRare(.gap_rules)) &.{} else null;
        return;
    }
    if (s.lengths) |found| if (std.meta.eql(found.*, lengths)) return;
    const made = try arena.create(style.Lengths);
    made.* = lengths;
    s.lengths = made;
}

/// The value of `property` in this style.
pub fn get(s: *const Style, property: Property) Value {
    return read: switch (property) {
        // An inherited property no sheet set reads as what it inherits.
        .color => if (s.color) |color| .{ .color = color } else .inherit,
        .font_size => if (s.font_size) |size| .{ .length = size } else .inherit,
        .font_weight => if (s.font_weight) |weight| .{ .weight = weight } else .inherit,
        .line_height => if (s.line_height) |height| .{ .length = height } else .inherit,
        .text_direction => if (s.text_direction) |direction| .{ .text_direction = direction } else .inherit,
        .visibility => if (s.rare(.layers).visibility) |visibility| .{ .visibility = visibility } else .inherit,
        .pointer_events => if (s.rare(.layers).pointer_events) |pointer_events| .{ .pointer_events = pointer_events } else .inherit,
        .border_collapse => if (s.rare(.table).border_collapse) |model| .{ .border_collapse = model } else .inherit,
        .border_spacing => if (s.rare(.table).border_spacing) |spacing| .{ .spacing = spacing } else .inherit,
        .caption_side => if (s.rare(.table).caption_side) |side| .{ .caption_side = side } else .inherit,
        .empty_cells => if (s.rare(.table).empty_cells) |cells| .{ .empty_cells = cells } else .inherit,
        inline .orphans, .widows => |tag| if (@field(s.rare(.columns), @tagName(tag))) |count| .{ .level = count } else .inherit,
        .text_shadow => if (s.rare(.layers).text_shadow) |list| .{ .text_shadows = list } else .inherit,
        .hanging_punctuation, .text_fit, .dominant_baseline, .block_ellipsis, .continues, .wrap_inside, .ruby_position, .ruby_align, .ruby_overhang, .writing_mode, .text_orientation, .text_combine_upright, .letter_spacing, .word_spacing, .text_indent, .tab_size, .text_transform, .font_family, .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis_weight, .font_synthesis_style, .font_synthesis_small_caps, .font_synthesis_position, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_trim, .text_box_edge, .text_autospace, .text_autospace_size, .white_space_collapse, .text_wrap_mode, .text_wrap_style, .overflow_wrap, .word_break, .line_break, .hyphens, .text_align_last, .text_justify, .text_overflow, .text_overflow_strings, .line_clamp, .box_orient, .white_space_trim, .text_emphasis_style, .text_emphasis_color, .text_emphasis_position, .text_emphasis_skip, .text_fill_color, .padding, .alignment_baseline, .baseline_shift, .baseline_source => s.getWide(property),
        .transform => {
            const transforms = s.rare(.transforms);
            if (transforms.transform != null) if (transforms.sized_transform) |sized| return .{ .sized_transform = sized };
            return .{ .matrix = transforms.transform };
        },
        inline .margin_top, .margin_right, .margin_bottom, .margin_left, .min_width, .max_width, .min_height, .max_height => |tag| s.getLength(tag),
        inline .width, .height, .flex_basis, .aspect_ratio => |tag| s.getLength(tag),
        inline .padding_top, .padding_right, .padding_bottom, .padding_left => |tag| {
            if (s.lengths) |lengths| if (@field(lengths.calculations.padding, sideOf(tag)) != null) continue :read .padding;
            return s.getLength(tag);
        },
        inline .row_gap, .column_gap => |tag| {
            if (@field(s, @tagName(tag)).percent == style.Calculation.placeholder) continue :read .padding;
            return .{ .gap = @field(s, @tagName(tag)) };
        },
        // A part is known here, so that it reads its side as directly as a
        // field is read and `get` stays small enough to be inlined.
        inline else => |tag| if (comptime tag.whole() != null)
            .{ .length = @field(@field(s, @tagName(tag.whole().?)), @tagName(tag.side())) }
        else if (comptime rareOf(tag)) |group|
            .of(FieldOf(tag), @field(s.rare(group), @tagName(tag)))
        else
            .of(FieldOf(tag), @field(s, @tagName(tag))),
    };
}

/// What an element that inherits `property` from this style takes: its
/// value, and for a width or a height written as `calc-size()`,
/// `Value.calc_size`. `get` leaves that mark out, so that no comparison of
/// a size reads it, and a size that holds its default with the mark reads
/// as one the element left, as `auto` written out does.
pub fn inheritedOf(s: *const Style, property: Property) Value {
    const lengths = s.lengths orelse return s.get(property);
    return switch (property) {
        inline .width, .height => |tag| .ofSize(s.get(tag).extent, @field(lengths, "is_" ++ @tagName(tag) ++ "_calc_size")),
        else => s.get(property),
    };
}

/// The widths of a border's sides, each of which cascades on its own.
pub const border_parts = [_]Property{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width };

/// The width of the side of a border whose style `property` sets, or null
/// for any other property.
pub fn borderWidthOf(property: Property) ?Property {
    return switch (property) {
        .border_top_style => .border_top_width,
        .border_right_style => .border_right_width,
        .border_bottom_style => .border_bottom_width,
        .border_left_style => .border_left_width,
        else => null,
    };
}

/// Sets `property` to `value`, which is no keyword and of the kind the
/// property takes. `inherit` sets an inherited property back to what it
/// inherits. A property of a rare group writes a copy of the group into
/// `arena`, unless the group stays at zui's defaults.
pub fn set(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    switch (property) {
        .color => s.color = if (value == .inherit) null else value.color,
        .font_size => s.font_size = if (value == .inherit) null else value.length,
        .font_weight => s.font_weight = if (value == .inherit) null else value.weight,
        .line_height => s.line_height = if (value == .inherit) null else value.length,
        .text_direction => s.text_direction = if (value == .inherit) null else value.text_direction,
        .letter_spacing, .word_spacing, .text_indent, .tab_size, .text_transform, .font_family, .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis_weight, .font_synthesis_style, .font_synthesis_small_caps, .font_synthesis_position, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_trim, .text_box_edge, .text_autospace, .text_autospace_size, .hanging_punctuation, .text_fit, .dominant_baseline, .ruby_position, .ruby_align, .ruby_overhang, .writing_mode, .text_orientation, .text_combine_upright => try s.setText(arena, property, value),
        .white_space_collapse, .text_wrap_mode, .text_wrap_style, .overflow_wrap, .word_break, .line_break, .hyphens, .text_align_last, .text_justify, .text_overflow, .text_overflow_strings, .line_clamp, .block_ellipsis, .continues, .box_orient, .white_space_trim, .wrap_inside => try s.setWrap(arena, property, value),
        .text_emphasis_style, .text_emphasis_color, .text_emphasis_position, .text_emphasis_skip, .text_fill_color => try s.setEmphasis(arena, property, value),
        .margin_top, .margin_right, .margin_bottom, .margin_left, .min_width, .max_width, .min_height, .max_height => try s.setLength(arena, property, value),
        .width, .height, .flex_basis, .padding, .padding_top, .padding_right, .padding_bottom, .padding_left, .aspect_ratio => try s.setLength(arena, property, value),
        // `display` comes before these in the order the cascade sets a style.
        inline .overflow_x, .overflow_y => |tag| {
            const scrolls = value.overflow == .auto or value.overflow == .scroll;
            @field(s, @tagName(tag)) = if (s.display.isTableBox() and (scrolls or s.display.isTableTrack())) .visible else value.overflow;
        },
        .transform => try s.setTransform(arena, value),
        .alignment_baseline, .baseline_shift, .baseline_source => try s.setGrouped(arena, property, value),
        inline .row_gap, .column_gap => |tag| {
            if (value != .gap or s.lengths != null) return s.setGap(arena, tag, value);
            @field(s, @tagName(tag)) = value.gap;
        },
        // A side of no style has no width (css-backgrounds-3
        // §border-width). The widths are set whole before the styles, and
        // one by one after them.
        inline .border_top_style, .border_right_style, .border_bottom_style, .border_left_style => |tag| {
            @field(s, @tagName(tag)) = value.border_style;
            if (value.border_style.isNone()) @field(s.border_widths, @tagName(tag.side())) = 0;
        },
        inline .border_top_width, .border_right_width, .border_bottom_width, .border_left_width => |tag| {
            const side = comptime @tagName(tag.side());
            @field(s.border_widths, side) = if (@field(s, "border_" ++ side ++ "_style").isNone()) 0 else value.length;
        },
        inline else => |tag| if (comptime tag.whole() != null) {
            @field(@field(s, @tagName(tag.whole().?)), @tagName(tag.side())) = value.length;
        } else if (comptime rareOf(tag) != null) {
            try s.setGrouped(arena, property, value);
        } else {
            @field(s, @tagName(tag)) = value.as(FieldOf(tag));
        },
    }
}

/// Sets `property`, a property of a rare group that has no function of its
/// own here or a longhand of `vertical-align`, to `value`, as `set` does. Out of
/// line, so that `set` writes a plain field without the room and the registers
/// that a copy of a group takes.
noinline fn setGrouped(s: *Style, arena: Allocator, property: Property, value: Value) Allocator.Error!void {
    switch (property) {
        inline .border_collapse, .border_spacing, .caption_side, .empty_cells => |tag| {
            const field: FieldOf(tag) = if (value == .inherit) null else @field(value, if (tag == .border_spacing) "spacing" else @tagName(tag));
            if (s.table == null and field == null) return;
            var group = s.rare(.table).*;
            @field(group, @tagName(tag)) = field;
            try s.setRare(arena, .table, group);
        },
        .text_shadow => {
            const list: ?[]const text_shadow.Shadow = if (value == .inherit) null else value.text_shadows;
            if (s.layers == null and list == null) return;
            var group = s.rare(.layers).*;
            group.text_shadow = list;
            try s.setRare(arena, .layers, group);
        },
        inline .text_underline_offset, .text_underline_position, .text_decoration_skip_ink, .visibility, .pointer_events, .scrollbar_color, .image_rendering, .image_orientation, .orphans, .widows => |tag| {
            const name = comptime rareOf(tag).?;
            const field: FieldOf(tag) = if (value == .inherit) null else value.as(FieldOf(tag));
            if (!s.hasRare(name) and field == null) return;
            var group = s.rare(name).*;
            @field(group, @tagName(tag)) = field;
            try s.setRare(arena, name, group);
        },
        .transform => unreachable,
        // Here, since a function of their own could not fail: `set` would call it
        // and need room on the stack, where it ends in a jump to one that can.
        .alignment_baseline, .baseline_shift, .baseline_source => s.vertical_align = s.vertical_align.with(property.alignPart(), value.vertical_align),
        inline else => |tag| switch (comptime rareOf(tag) orelse .text_spacing) {
            .text_spacing, .text_wrap, .emphasis => unreachable,
            inline else => |name| {
                const field = value.as(FieldOf(tag));
                // A group at its defaults that keeps its default here stays
                // none, as the `background` shorthand leaves the layers.
                if (!s.hasRare(name) and eqlDeep(field, @field(Group(name){}, @tagName(tag)))) return;
                var group = s.rare(name).*;
                @field(group, @tagName(tag)) = field;
                try s.setRare(arena, name, group);
            },
        },
    }
}

/// `set` for `transform`, whose value is of two kinds. Out of line, since a
/// matrix in the registers of `set` costs every other property an
/// instruction.
noinline fn setTransform(s: *Style, arena: Allocator, value: Value) Allocator.Error!void {
    const sized = if (value == .sized_transform) value.sized_transform else null;
    const matrix = if (sized) |held| held.first else value.matrix;
    if (s.transforms == null and matrix == null) return;
    var group = s.rare(.transforms).*;
    group.transform = matrix;
    group.sized_transform = sized;
    try s.setRare(arena, .transforms, group);
}

/// Whether two styles hold the same value of `property`. The values of a
/// font's variant compare out of line, as few elements set one.
pub fn eqlProperty(a: *const Style, b: *const Style, property: Property) bool {
    const value_a = a.get(property);
    const value_b = b.get(property);
    if (std.meta.activeTag(value_a) != std.meta.activeTag(value_b)) return false;
    return switch (value_a) {
        .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_trim, .text_box_edge, .text_autospace => eqlApart(a, b, property),
        inline else => |value, tag| eqlDeep(value, @field(value_b, @tagName(tag))),
    };
}

/// `eqlProperty` out of line. It takes the styles again rather than the
/// values, since a pointer to a value made both into copies on the stack.
noinline fn eqlApart(a: *const Style, b: *const Style, property: Property) bool {
    return eqlDeep(a.get(property), b.get(property));
}

/// Whether `s` holds the value of `property` that `agent` holds, which is
/// how a property an element left reads. The agent's values come from a
/// table made at compile time, since a second `get` cost about ten
/// instructions a comparison.
pub fn hasAgentValue(s: *const Style, property: Property) bool {
    const value = s.get(property);
    const held = &agent_values[@backingInt(property)];
    if (std.meta.activeTag(value) != std.meta.activeTag(held.*)) return false;
    return switch (value) {
        .font_style, .font_stretch, .font_size_adjust, .font_palette, .font_feature_settings, .font_variation_settings, .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_synthesis, .font_variant_alternates, .font_variant_emoji, .font_language_override, .text_box_trim, .text_box_edge, .text_autospace => eqlApart(s, &agent, property),
        inline else => |own, tag| eqlDeep(own, @field(held.*, @tagName(tag))),
    };
}

/// The value `agent` holds of each property, by its backing integer.
const agent_values: [Property.count]Value = values: {
    @setEvalBranchQuota(1_000_000);
    var values: [Property.count]Value = undefined;
    for (&values, 0..) |*value, index| value.* = agent.get(@fromBackingInt(index));
    break :values values;
};

/// Whether `a` and `b` hold the same, with what each slice holds compared,
/// so that a list a sheet read equals the same list declared in Zig.
pub fn eqlDeep(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    // Two sheets, and an element and its parent, keep calculations apart.
    if (T == *const style.Calculation or T == *const style.CalculatedSides or T == *const style.paint.Contour.CalculatedRadius or T == *const style.paint.AnyPosition or T == *const style.shape.Shape.Calculated) return a == b or eqlDeep(a.*, b.*);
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
/// what the cascade does not set. A sheet that sets `scrollbar-gutter` asks
/// for its `room`. Inline into each restyle that calls it: called, it cost the
/// benchmark's sheet scenes 0.3% more.
pub inline fn layoutColumn(s: *const Style, comptime room: enum { no_gutter, gutter }, base: Tape.Layout) Tape.Layout {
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
    column.gap = s.flexGaps().gap.px;
    column.scroll = classes.overflowOf(s.overflow_x, s.overflow_y).scroll;
    // Two comparisons keep the gutter off the path of a box that does not
    // clip, which most boxes are.
    if (room == .gutter and (s.overflow_x != .visible or s.overflow_y != .visible)) {
        column.padding = s.withGutter(column.padding);
        if (s.box_sizing == .content_box) column.width = s.withoutGutter(column.width);
    }
    return column;
}

/// `padding` with the room of a stable gutter, which `gutter` gives, at the
/// right, and at the left too for `both-edges`, where this style is of a
/// scroll container that holds layers. Out of line, since the restyle
/// calls it only for a box that clips.
noinline fn withGutter(s: *const Style, padding: geometry.Edges) geometry.Edges {
    if (s.layers == null or !classes.hasGutter(s.overflow_x, s.overflow_y)) return padding;
    const room = s.gutter();
    var result = padding;
    result.right += room;
    if (s.rare(.scrollbars).scrollbar_gutter == .stable_both_edges) result.left += room;
    return result;
}

/// `width`, of the content box, without the room that `withGutter` adds to the
/// padding: a scrollbar takes its room from the content box (css-overflow-3
/// §3.2), whose width it is.
noinline fn withoutGutter(s: *const Style, width: style.Sizing) style.Sizing {
    const room = s.withGutter(.{});
    return if (width == .fixed) .{ .fixed = @max(width.fixed - room.left - room.right, 0) } else width;
}

/// The room that css-overflow-4's `scrollbar-gutter: stable` keeps at the
/// right edge of a scroll container for the vertical bar (§3.1), or 0.
/// zui's bars lie over the content, so a stable gutter keeps the room the
/// widened bar takes, which `scrollbar.gutterOf` gives. The room goes into
/// the padding, and `both-edges` keeps it at the left too.
fn gutter(s: *const Style) f32 {
    const bars = s.rare(.scrollbars);
    if (bars.scrollbar_gutter == .auto) return 0;
    return scrollbar.gutterOf(bars.scrollbar_width);
}

/// The gap along the direction and between lines of a flex container of
/// this style. A grid container's gaps are its template's gutters alone.
fn flexGaps(s: *const Style) @TypeOf(classes.gapsOf(.row, .{}, .{})) {
    if (s.display.isGrid()) return .{ .gap = .{}, .line_gap = .{} };
    return s.flexGapsAlong(s.direction);
}

/// The gaps of this style along `direction`.
fn flexGapsAlong(s: *const Style, direction: style.Direction) @TypeOf(classes.gapsOf(.row, .{}, .{})) {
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

/// Whether an element of this style paints a shadow, a gradient, an
/// opacity or anything of `style/paint.zig`, as `style.Box.hasDecor` says
/// of a box.
pub fn hasDecor(s: *const Style) bool {
    return s.shadow != null or s.gradient != null or s.opacity != 1 or !s.paintsAs(&.{ .shadow = s.shadow, .gradient = s.gradient, .opacity = s.opacity });
}

/// The longhands of the grid this style computed, for its template.
fn gridLonghands(s: *const Style) classes.Longhands {
    const t = s.rare(.grid_template);
    return .{
        .display = s.display,
        .row_gap = s.gapOf(.row_gap),
        .column_gap = s.gapOf(.column_gap),
        .grid_template_columns = t.grid_template_columns,
        .grid_template_rows = t.grid_template_rows,
        .grid_template_areas = t.grid_template_areas,
        .grid_auto_columns = t.grid_auto_columns,
        .grid_auto_rows = t.grid_auto_rows,
        .grid_auto_flow = t.grid_auto_flow,
        .grid_lanes_direction = t.grid_lanes_direction,
        .grid_lanes_pack = t.grid_lanes_pack,
        .fit_tolerance = t.fit_tolerance,
        .lanes_em = t.lanes_em,
        .justify_items = s.justify_items,
        .grid_align_items = s.grid_align_items,
        .grid_justify_content = s.grid_justify_content,
        .grid_align_content = s.grid_align_content,
    };
}

/// What the rare layout record of an element of this style holds past its
/// fields but the shape of a float, with the insets of `placement`, written
/// into `arena`, or null for none. Out of line, so that an element with
/// neither keeps no room for it.
pub noinline fn recordLengths(s: *const Style, arena: Allocator, placement: *const Placement) Allocator.Error!?*style.Lengths {
    const inset = placement.offsets();
    if (s.lengths == null and std.meta.eql(inset, geometry.Edges{}) and (s.table == null or (std.meta.eql(s.containedSize(), style.IntrinsicSize{}) and !s.hasFallbacks()))) return null;
    const result = try arena.create(style.Lengths);
    result.* = if (s.lengths) |found| found.* else .{};
    result.inset = inset;
    result.calculations.inset = placement.calculations();
    if (s.table) |table| {
        if (!result.is_replaced) {
            result.contained = s.containedSize();
            result.is_contained_width_auto = table.contain_intrinsic_width.isAuto();
            result.is_contained_height_auto = table.contain_intrinsic_height.isAuto();
        }
        if (table.columns) |columns| result.columns = columns.declared(s.column_gap, s.row_gap);
    }
    return result;
}

/// The shape that an element of this style gives the lines beside it: that of
/// `declared_lengths`, what the body declared, where it is the same, and else
/// one that `rules` keep, or null for none. Out of line, as few elements have
/// one.
noinline fn recordShape(s: *const Style, gpa: Allocator, rules: *Rules, declared_lengths: ?*const style.Lengths) Allocator.Error!?*const style.FloatShape {
    const shape = s.rare(.float_shape).declared(s, rules) orelse return null;
    if (declared_lengths) |found| if (found.float_shape) |own| if (eqlDeep(own.*, shape)) return own;
    if (rules.features.contains(.float_shape_motions) or rules.has_moved_lists) return try rules.float_shapes.internCopy(gpa, shape);
    return try rules.float_shapes.intern(gpa, shape);
}

/// The lines in the gaps of an element of this style: what the body declared,
/// `declared_lengths`, where they are the same, and else those that `rules`
/// keep, or null for none. Out of line, as few elements have any.
noinline fn recordGapRules(s: *const Style, gpa: Allocator, rules: *Rules, declared_lengths: ?*const style.Lengths) Allocator.Error!?*const style.gap_rules.Rules {
    const lines = s.rare(.gap_rules).declared() orelse return null;
    if (declared_lengths) |found| if (found.gap_rules) |own| if (eqlDeep(own.*, lines)) return own;
    return try rules.gap_rules.internCopy(gpa, lines);
}

/// Whether the element tries more than one position, for which layout writes the
/// lengths of each into its records.
fn hasFallbacks(s: *const Style) bool {
    return s.rare(.anchoring).position_try_fallbacks.len != 0;
}

/// The size of content that a box whose size is contained takes. Out of
/// line, as few elements declare one.
noinline fn containedSize(s: *const Style) style.IntrinsicSize {
    const table = s.table orelse return .{};
    return .{ .w = table.contain_intrinsic_width.asLength(), .h = table.contain_intrinsic_height.asLength() };
}

/// The motion path that the longhands of `transforms` give, `own` when that
/// is what the element declared and else one that `rules` keeps, or null for
/// none.
noinline fn offsetOf(gpa: Allocator, rules: *Rules, transforms: *const Transforms, path: *const style.Offset.Path, own: ?*const style.Offset) Allocator.Error!*const style.Offset {
    const offset: style.Offset = .{ .path = path.*, .rotate = transforms.offset_rotate, .anchor = transforms.offset_anchor, .position = transforms.offset_position };
    if (own) |found| if (std.meta.eql(found.*, offset)) return found;
    return if (rules.has_moved_lists) rules.offsets.internCopy(gpa, offset) else rules.offsets.intern(gpa, offset);
}

/// The 3D record of an element of this style, written into `arena`, over
/// `declared_transform`, what its body declared, and `current`, what the tape
/// holds, or null for none. `is_flat` is whether another property flattens what is
/// inside it. Out of line, as few elements have one.
noinline fn nextTransform(
    s: *const Style,
    gpa: Allocator,
    arena: Allocator,
    rules: *Rules,
    node: u32,
    declared_transform: ?*const Tape.Transform,
    current: ?*const Tape.Transform,
    is_flat: bool,
) Allocator.Error!?*const Tape.Transform {
    const transforms = s.rare(.transforms);
    var transform: Tape.Transform = .{
        .node = node,
        .matrix = transforms.transform,
        .sized = transforms.sized_transform,
        .origin = transforms.transform_origin,
        .style = if (is_flat) .flat else transforms.transform_style,
        .perspective = transforms.perspective,
        .perspective_origin = transforms.perspective_origin,
        .backface = transforms.backface_visibility,
        .transition = if (declared_transform) |own| own.transition else null,
        .animation = if (declared_transform) |own| own.animation else null,
        .individual = .{
            .translate = transforms.translate,
            .rotate = transforms.rotate,
            .scale = transforms.scale,
            .box = transforms.transform_box,
            .will_change = transforms.will_change.with(transforms.view_transition_name),
            .offset = if (transforms.offset_path) |path| try offsetOf(gpa, rules, transforms, path, if (declared_transform) |own| own.individual.offset else null) else null,
            .distance = transforms.offset_distance,
        },
    };
    if (current) |held| {
        transform.role = held.role;
        transform.rests = held.rests;
        transform.outer = held.outer;
        transform.plane = held.plane;
    }
    // An origin alone keeps the record too, as `style.Box.hasTransform` keeps
    // it, so that a transition of `transform` to or from `none` turns about
    // the origin the sheet gives (css-transforms-1 §transform-origin-property).
    const is_transformed = transforms.transform != null or transforms.transform_style != .flat or transforms.perspective != null or transforms.backface_visibility != .visible or
        transforms.translate != null or transforms.rotate != null or transforms.scale != null or transforms.transform_box != .view_box or transforms.will_change != style.WillChange.none or transforms.view_transition_name != style.WillChange.none or transforms.offset_path != null or
        !std.meta.eql(transforms.transform_origin, style.Pivot{}) or !std.meta.eql(transforms.perspective_origin, style.Pivot{});
    return if (declared_transform != null or is_transformed) try Records.copyOne(arena, transform) else null;
}

/// Gives `result` the records an element of this style keeps, over `declared_records`, what
/// its body declared, and `current`, what the tape holds now, whose fields
/// that layout and paint write it keeps. `outer_align` is the parent's
/// `text-align`. A declared record stays, at its
/// defaults where this style sets none, so that putting the declared records
/// back never adds one.
pub fn nextRecords(
    s: *const Style,
    result: *Records,
    gpa: Allocator,
    arena: Allocator,
    rules: *Rules,
    tape: *const Tape,
    node: u32,
    declared_style: *const Style,
    declared_records: *const Records,
    current: *const Records,
    outer_align: inline_layout.TextAlign,
) Allocator.Error!void {
    result.* = .{};
    const placement = s.rare(.placement);
    const clamp = s.clampOf();
    var gaps = s.flexGaps();
    if (!s.display.isGrid()) {
        // A gap between lines that the sheet left as the body declared it is
        // the body's own, which a gap declared alone reads as across too. The
        // bits tell a gap written as zero from `normal`.
        const declared_gap = declared_style.flexGapsAlong(s.direction).line_gap;
        if (@as(u32, @bitCast(gaps.line_gap.px)) == @as(u32, @bitCast(declared_gap.px)) and @as(u32, @bitCast(gaps.line_gap.percent)) == @as(u32, @bitCast(declared_gap.percent))) {
            gaps.line_gap = if (declared_records.flexbox) |*own| .{ .px = own.line_gap, .percent = own.line_gap_percent } else .{};
        }
    }
    var flexbox: Tape.RareLayout = .{
        .node = node,
        .display = s.display.box(),
        .reverse = s.reverse,
        .wrap = s.wrap,
        .line_gap = gaps.line_gap.px,
        .line_gap_percent = gaps.line_gap.percent,
        .gap_percent = gaps.gap.percent,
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
        .float = s.float,
        .clear = s.clear,
        .marks = .{ .is_clamped = clamp.is_set },
        .context = if (s.overflow_x.isScrolling() or s.overflow_y.isScrolling()) .scroll_container else if (clamp.isCutting()) .own else .around,
        .table = if (s.table) |table| .init(table.*) else .{},
        .border_spacing = if (s.table) |table| table.border_spacing orelse .{} else .{},
        .column_span = if (declared_records.flexbox) |*own| own.column_span else 1,
        .row_span = if (declared_records.flexbox) |*own| own.row_span else 1,
    };
    // Only a cell reads where its content sits, so no other element keeps a
    // record for it.
    if (s.display == .table_cell) {
        @branchHint(.unlikely);
        flexbox.vertical_align = classes.cellAlignOf(s.vertical_align);
    }
    if (s.lengths) |lengths| {
        flexbox.aspect_ratio = lengths.markRatio(s.aspect_ratio);
        flexbox.has_padding_share = lengths.hasPaddingShare();
    }
    if (s.align_content != .stretch) {
        @branchHint(.unlikely);
        if (!s.display.isGrid() and Tape.RareLayout.alignsLines(s.align_content, flexbox.display, s.wrap)) flexbox.has_padding_share = true;
        flexbox.display = flexbox.display.aligned(s.align_content);
    }
    const lengths = if (s.lengths == null and s.table == null and !s.hasRare(.placement)) null else try s.recordLengths(arena, placement);
    if (declared_records.flexbox != null or lengths != null or s.width.isIntrinsic() or s.height.isIntrinsic() or
        s.align_main.isRare() or s.align_cross.isRare() or !flexbox.isPlain())
    {
        result.flexbox = flexbox;
        if (lengths) |found| {
            result.lengths = found;
            if (s.hasRare(.float_shape)) found.float_shape = try s.recordShape(gpa, rules, declared_records.lengths);
            if (s.hasRare(.gap_rules)) found.gap_rules = try s.recordGapRules(gpa, rules, declared_records.lengths);
            // A container of columns starts a formatting context, as `Tape` has it.
            if (flexbox.display == .block and found.columns.isContainer()) result.flexbox.?.display = .flow_root;
            if (found.is_replaced) {
                result.flexbox.?.contain.is_replaced = true;
                // A picture that is a block stands beside a float as a box of
                // a formatting context of its own does (CSS 2.2 §9.5).
                if (flexbox.context == .around) result.flexbox.?.context = .own;
            }
        }
    }

    // Most elements are no grid and name no line or area of one.
    if (declared_records.grid != null or s.display.isGrid() or s.hasRare(.grid_lines) or s.justify_self != .auto or s.justify_items.alignment != .normal) {
        const lines = s.rare(.grid_lines);
        var record: Tape.Grid = .{
            .node = node,
            .column = .{ .start = lines.grid_column_start, .end = lines.grid_column_end },
            .row = .{ .start = lines.grid_row_start, .end = lines.grid_row_end },
            .justify_self = s.justify_self,
        };
        if (s.justify_items.alignment != .normal and s.display.box().isBlockOrPart()) record.justify_items = s.justify_items.alignment;
        if (s.display.isGrid()) {
            const l = s.gridLonghands();
            const template = l.template();
            record.subgrid = l.subgrid();
            const own: ?*const grid.Template = if (declared_records.grid) |found| found.template else null;
            record.template = if (own != null and eqlDeep(own.?.*, template)) own else if (rules.has_moved_lists) try rules.templates.internCopy(gpa, template) else try rules.templates.intern(gpa, template);
        }
        if (current.grid) |held| {
            record.role = held.role;
            record.layout = held.layout;
            record.first = held.first;
            record.last = held.last;
        }
        const is_grid = record.template != null or record.subgrid.isAny() or record.justify_self != .auto or record.justify_items != .auto or
            record.column.start != .auto or record.column.end != .auto or record.row.start != .auto or record.row.end != .auto;
        if (declared_records.grid != null or is_grid) result.grid = try Records.copyOne(arena, record);
    }

    const has_box = s.display != .contents;
    const used = classes.overflowOf(s.overflow_x, s.overflow_y);
    const clips = used.clip or used.scroll != .none or s.display == .none;
    // Most elements set no property of the group, which transforms nothing.
    if (declared_records.transform != null or (s.transforms != null and has_box)) result.transform = try s.nextTransform(gpa, arena, rules, node, declared_records.transform, current.transform, clips or s.opacity != 1);

    // The insets of a static element do nothing but wait for a child whose
    // own inherit them (CSS 2.2 §6.2.1), which reads them from its record.
    const is_inherited = rules.inherits_inset and placement.hasInset();
    if (declared_records.position != null or placement.position != .static or placement.z_index != null or is_inherited) {
        result.position = try Records.copyOne(arena, Tape.Position{
            .node = node,
            .position = placement.position,
            .inset = .{ .top = placement.inset_top.length, .right = placement.inset_right.length, .bottom = placement.inset_bottom.length, .left = placement.inset_left.length },
            .z_index = placement.z_index,
            .text_align = outer_align,
        });
    }

    // `overflow` applies to no inline box (css-overflow-3 §3.1), which the
    // records above tell.
    if (declared_records.clip != null or (clips and has_box and (s.display == .none or !isInlineBox(tape, node, result)))) {
        var clip = nextClip(tape, node, current);
        const held = clip.scroll;
        clip.scroll = used.scroll;
        clip.scrollbar = s.rare(.scrollbars).scrollbar_width;
        // Nobody can scroll a box of `hidden`, but it snaps, a program scrolls
        // it, and it stays where it was scrolled (css-overflow-3 §3.1).
        if ((s.overflow_x == .hidden or s.overflow_y == .hidden) and s.display != .none) {
            const shown: style.Scroll = if (s.overflow_x != .hidden) .horizontal else if (s.overflow_y != .hidden) .vertical else .none;
            const is_snapping = used.scroll == .none and s.rare(.scrolling).scroll_snap_type.axis != .none;
            clip.scroll = if (is_snapping) .both else used.scroll.with(held.without(shown));
            if (used.scroll == .none and clip.scroll != .none) clip.scrollbar = .none;
        }
        if (s.display != .none) {
            const is_open = !s.overflow_x.isScrolling() and !s.overflow_y.isScrolling();
            clip.edge = .{
                .is_open_across = is_open and s.overflow_x == .visible,
                .is_open_down = is_open and s.overflow_y == .visible,
                .is_fixed_across = s.overflow_x == .clip,
                .is_fixed_down = s.overflow_y == .clip,
                .gutter = if (classes.hasGutter(s.overflow_x, s.overflow_y)) s.rare(.scrollbars).scrollbar_gutter else .auto,
            };
        }
        result.clip = try Records.copyOne(arena, clip);
    }

    // Only an element that its body opened as a paragraph has lines to put
    // in place, and the body keeps the paragraph's record. Such an element
    // takes `unicode-bidi` as the paragraph's, and any other as its inline
    // box's.
    const is_paragraph = current.text_align != null;
    if (is_paragraph) {
        result.text_align = s.text_align;
        result.paragraph_bidi = s.unicode_bidi;
    }
    const inline_bidi = if (is_paragraph) (if (declared_records.inline_align) |own| own.unicode_bidi else .normal) else s.unicode_bidi;
    if (declared_records.inline_align != null or s.vertical_align != inline_layout.VerticalAlign.baseline or inline_bidi != .normal) {
        result.inline_align = try Records.copyOne(arena, Tape.InlineAlign{ .node = node, .vertical_align = s.vertical_align, .unicode_bidi = inline_bidi });
    }
    const layers = s.layers orelse {
        result.handed = .of(s.text_direction, null, null);
        return;
    };
    result.handed = .of(s.text_direction, layers.visibility, layers.pointer_events);
    if (layers.scrollbars) |bars| try s.keepClipMargin(bars, result, arena, node);
}

/// A clip of the element at `node` with what paint and the window wrote in
/// the clip it holds in `current` or held before its last render, or one that
/// scrolls nowhere: a clip that scrolls keeps its offset across restyles and
/// renders, as `Tape.appendClipAssumeCapacity` keeps it across renders.
fn nextClip(tape: *const Tape, node: u32, current: *const Records) Tape.Clip {
    const key = tape.nodes.items(.key)[node];
    var clip: Tape.Clip = .{ .node = node, .key = key, .parent = Tape.Clip.none, .scroll = .none };
    const held: ?Tape.Clip = if (current.clip) |found| found.* else if (tape.clipByKey(key)) |_| null else last: {
        for (tape.last_clips.items) |last| if (last.key == key) break :last last;
        break :last null;
    };
    if (held) |found| {
        clip.parent = found.parent;
        clip.scroll = found.scroll;
        clip.offset = found.offset;
        clip.rect = found.rect;
        clip.content = found.content;
        clip.list = found.list;
    }
    return clip;
}

/// Keeps in `records`, of the element at `node`, the clip margin that this
/// style's `bars` hold, which a child may inherit, and moves the edge of its
/// clip there. A scroll container's stays, and so does that of hidden
/// overflow, which is one (css-overflow-4 §overflow-clip-margin).
noinline fn keepClipMargin(s: *const Style, bars: *const Scrollbars, records: *Records, arena: Allocator, node: u32) Allocator.Error!void {
    const margin: style.ClipMargin = .{
        .top = bars.overflow_clip_margin_top,
        .right = bars.overflow_clip_margin_right,
        .bottom = bars.overflow_clip_margin_bottom,
        .left = bars.overflow_clip_margin_left,
    };
    if (!margin.isSet()) return;
    if (records.flexbox == null) records.flexbox = .{ .node = node };
    var lengths: style.Lengths = if (records.lengths) |found| found.* else .{};
    lengths.clip_margin = margin;
    records.lengths = try Records.copyOne(arena, lengths);
    if (s.overflow_x.isScrolling() or s.overflow_y.isScrolling()) return;
    if (records.clip) |found| {
        var clip = found.*;
        clip.edge.kind = .margin;
        records.clip = try Records.copyOne(arena, clip);
    }
}

/// Adds to `records`, the next ones of the element at `node`, what the
/// `white-space-trim` of this style discards beside and inside it, its
/// `wrap-inside`, its `box-decoration-break` and the clamp of its lines. An
/// element whose lines are cut gets a rare layout record, which sends its view
/// to the layout that settles a clamp.
pub noinline fn alignRecords(s: *const Style, records: *Records, arena: Allocator, node: u32) Allocator.Error!void {
    const group = s.rare(.text_wrap);
    const has_max_lines = if (group.line_clamp) |clamp| clamp.isCutting() else false;
    if (has_max_lines and records.flexbox == null) records.flexbox = .{ .node = node };
    const trim = group.white_space_trim orelse text.white_space_trim.Trim.none;
    const wrap_inside = group.wrap_inside orelse .auto;
    const decoration_break = s.rare(.columns).box_decoration_break;
    const clamp = s.clampOf();
    var record: Tape.InlineAlign = if (records.inline_align) |found| found.* else .{ .node = node };
    if (trim == record.white_space_trim and wrap_inside == record.wrap_inside and decoration_break == record.decoration_break and clamp == record.clamp) return;
    record.white_space_trim = trim;
    record.wrap_inside = wrap_inside;
    record.decoration_break = decoration_break;
    record.clamp = clamp;
    records.inline_align = try Records.copyOne(arena, record);
}

/// Adds to `records`, the next ones of the element at `node`, what `contain`
/// contains of it: its size, a formatting context, a containing block, a
/// stacking context, and a clip (css-contain-2 §3). `current` is what the tape
/// holds of it.
pub noinline fn containRecords(records: *Records, arena: Allocator, tape: *const Tape, node: u32, asked: Tape.RareLayout.Contain, current: *const Records) Allocator.Error!void {
    if (records.flexbox == null) records.flexbox = .{ .node = node };
    const record = &records.flexbox.?;
    const display = record.display;
    const is_replaced = record.contain.is_replaced;
    // A table and what is inside one keep the size their cells give them,
    // and only a cell and a caption are boxes that hold a formatting context.
    // What keeps its size shows what it holds (§content-visibility).
    var contain = asked;
    if (display.isTableKind() and display != .table_caption) {
        contain.size = .none;
        contain.skips_contents = false;
    }
    record.contain = contain;
    record.contain.is_replaced = is_replaced;
    // Nor does containment change an annotation, an internal ruby box.
    const has_no_box = display == .contents or display == .ruby_text or (display.isTablePart() and !display.isBlockContainer());
    if (has_no_box or isInlineBox(tape, node, records)) {
        record.contain = .{ .style = contain.style and display != .contents };
        return;
    }
    if (!contain.context and !contain.layout and !contain.paint) return;
    if (record.context == .around) record.context = .own;
    if (!contain.layout and !contain.paint) return;
    var transform: Tape.Transform = if (records.transform) |found| found.* else .init(node, .{});
    if (records.transform == null) if (current.transform) |held| {
        transform.role = held.role;
        transform.rests = held.rests;
        transform.outer = held.outer;
        transform.plane = held.plane;
    };
    transform.is_contained = true;
    if (contain.paint) transform.style = .flat;
    records.handed.skips_contents = contain.skips_contents;
    records.transform = try Records.copyOne(arena, transform);
    if (!contain.paint) return;
    var clip = nextClip(tape, node, current);
    clip.scroll = .none;
    if (contain.skips_contents) {
        clip.edge = .{ .kind = .nothing, .is_fixed_across = true, .is_fixed_down = true };
    } else {
        // A clip along one axis alone leaves the other to containment.
        if (records.clip) |found| if (!found.edge.isOpen()) return;
        const has_margin = if (records.lengths) |lengths| lengths.clip_margin.isSet() else false;
        clip.edge = .{
            .kind = if (display.isTable()) .table else if (has_margin) .margin else .padding,
            .is_fixed_across = true,
            .is_fixed_down = true,
        };
    }
    records.clip = try Records.copyOne(arena, clip);
}

/// Whether the element at `node`, whose next records are `records`, is an
/// inline box of a paragraph that lines may split.
fn isInlineBox(tape: *const Tape, node: u32, records: *const Records) bool {
    const record = records.flexbox orelse return false;
    if (!record.display.isInlineBox() or record.float != .none) return false;
    if (records.position) |placed| if (placed.position.isOutOfFlow()) return false;
    const paragraphs = tape.paragraphScratch() orelse return false;
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (parents[at] != at) {
        at = parents[at];
        if (find(Tape.Paragraph, paragraphs.declared.items, at) != null) return true;
        const around = find(Tape.RareLayout, tape.rare_layouts.items, at) orelse return false;
        const display = tape.rare_layouts.items[around].display;
        if (!display.isInlineBox() and display != .contents) return false;
    }
    return false;
}

/// Writes `next` into the tape as the records of the element at `node`,
/// whose records are `current`: updates a record in place, adds one in
/// declaration order, and takes one away. The clips find the clip around
/// each again when one comes or goes.
pub fn writeRecords(tape: *Tape, gpa: Allocator, node: u32, next: *const Records, current: *const Records) Allocator.Error!void {
    if (next.flexbox) |*record| {
        if (find(Tape.RareLayout, tape.rare_layouts.items, node)) |i| {
            // The record keeps the place its lengths have in this tape.
            const held = tape.rare_layouts.items[i].lengths;
            tape.rare_layouts.items[i] = record.*;
            tape.rare_layouts.items[i].lengths = held;
            try tape.putLengths(gpa, i, next.lengths);
            if (record.display.mayNeedCopy()) {
                if (record.display.isTableKind()) try tape.noteTable(gpa) else if (record.display == .none) tape.lasting.may_hide = true;
            }
        } else {
            try tape.appendRareLayout(gpa, record.*, next.lengths);
            moveIntoPlace(Tape.RareLayout, tape.rare_layouts.items);
        }
    } else if (current.flexbox != null) _ = tape.rare_layouts.orderedRemove(find(Tape.RareLayout, tape.rare_layouts.items, node).?);

    if (next.grid) |record| {
        if (find(Tape.Grid, tape.grids.items, node)) |i| tape.grids.items[i] = record.* else {
            try tape.appendGrid(gpa, record.*);
            moveIntoPlace(Tape.Grid, tape.grids.items);
        }
    } else if (current.grid != null) _ = tape.grids.orderedRemove(find(Tape.Grid, tape.grids.items, node).?);

    if (next.transform) |record| {
        if (tape.transformOf(node)) |i| tape.declaredTransforms()[i] = record.* else try tape.insertTransform(gpa, record.*);
    } else if (current.transform != null) tape.removeTransform(node);

    if (next.position) |record| {
        if (find(Tape.Position, tape.declaredPositions(), node)) |i| tape.positionScratch().?.records.items[i] = record.* else {
            try tape.appendPosition(gpa, record.*);
            const positions = tape.positionScratch().?;
            moveIntoPlace(Tape.Position, positions.records.items);
            try positions.followRecord(tape, node);
        }
    } else if (current.position != null) {
        const positions = tape.positionScratch().?;
        _ = positions.records.orderedRemove(find(Tape.Position, positions.records.items, node).?);
        try positions.followRecord(tape, node);
    }

    if (next.text_align) |text_align| {
        const paragraphs = tape.paragraphScratch().?;
        const paragraph = &paragraphs.declared.items[find(Tape.Paragraph, paragraphs.declared.items, node).?];
        paragraph.text_align = text_align;
        paragraph.unicode_bidi = next.paragraph_bidi orelse .normal;
    }

    if (next.handed != current.handed) {
        if (next.handed.direction != current.handed.direction) {
            // A record that only a sheet's direction made stays with none,
            // so that putting the declared records back allocates nothing.
            try tape.giveDirection(gpa, node, next.handed.direction.unwrap());
        }
        // A visibility gives the tape the list that keeps it off the
        // inlined paths, which `declareVisibility` makes.
        if (next.handed.visibility != current.handed.visibility) try tape.declareVisibility(gpa, node, next.handed.visibility.unwrap());
        if (next.handed.skips_contents != current.handed.skips_contents) try tape.declareSkipped(gpa, node, next.handed.skips_contents);
        if (next.handed.pointer_events != current.handed.pointer_events) try tape.declarePointerEvents(gpa, node, next.handed.pointer_events.unwrap());
    }

    if (next.inline_align) |own| {
        var record = own.*;
        record.node = node;
        const found = if (tape.paragraphScratch()) |paragraphs| find(Tape.InlineAlign, paragraphs.alignments.items, node) else null;
        if (found) |i| {
            tape.paragraphScratch().?.alignments.items[i] = record;
            tape.paragraphScratch().?.noteAlignment(record);
        } else {
            try tape.appendInlineAlign(gpa, record);
            moveIntoPlace(Tape.InlineAlign, tape.paragraphScratch().?.alignments.items);
        }
    } else if (current.inline_align != null) {
        const alignments = &tape.paragraphScratch().?.alignments;
        _ = alignments.orderedRemove(find(Tape.InlineAlign, alignments.items, node).?);
    }

    if (next.clip) |record| {
        if (record.edge.gutter != .auto) try tape.noteGutters(gpa);
        if (record.scroll != .none) tape.noteScroller();
        if (tape.clipOf(node)) |i| {
            tape.clips.items[i].scroll = record.scroll;
            tape.clips.items[i].scrollbar = record.scrollbar;
            tape.clips.items[i].edge = record.edge;
        } else {
            try tape.clips.ensureUnusedCapacity(gpa, 1);
            tape.clips.appendAssumeCapacity(record.*);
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
pub fn restoreRecords(tape: *Tape, node: u32, saved: *const Records.Values) void {
    const current: Records = .of(tape, node);
    writeRecords(tape, undefined, node, &saved.borrow(), &current) catch unreachable;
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
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try declared(arena.allocator(), &tape, 0);
    try std.testing.expectEqual(geometry.Edges.all(3), found.padding);
    try std.testing.expectEqual(geometry.Edges.all(2), found.border_widths);
    try std.testing.expectEqual(0.5, found.opacity);
    try std.testing.expectEqual(null, found.color);
    try std.testing.expectEqual(tape.nodes.items(.layout)[0], found.layoutColumn(.no_gutter, tape.nodes.items(.layout)[0]));
}

const testing = std.testing;
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A sheet of every kind of property mapped, with no value a class alone
/// cannot compose, so that a class and a run-time rule of it must lay out
/// the same. A class sets a margin whole, so a second class gives all four
/// sides.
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
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const expected = &compiled.core.views.items(.tape)[0];
    const actual = &cascaded.core.views.items(.tape)[0];
    try testing.expectEqual(expected.nodes.len, actual.nodes.len);
    for (0..expected.nodes.len) |i| {
        const node: u32 = @intCast(i);
        try expectSameStyle(node, &try declared(arena.allocator(), expected, node), &try declared(arena.allocator(), actual, node));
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

/// A sheet of every property of `style/paint.zig`, each class composable
/// alone, so that a class and a run-time rule of it must paint the same.
const paint_sheet =
    \\.layers { background: radial-gradient(circle at 30% 40%, #fbbf24, #2563eb 70%) 0 0 / 20px 20px repeat, conic-gradient(from 45deg, red, blue) center / 50% 50% no-repeat; width: 40px; height: 40px }
    \\.sized { background-image: repeating-linear-gradient(45deg, red 0 4px, blue 4px 8px); background-size: 12px 12px; background-position: center; background-repeat: space round; background-clip: padding-box; background-origin: content-box; width: 30px; height: 30px; padding: 2px }
    \\.triangle { clip-path: polygon(50% 0, 100% 100%, 0 100%); width: 20px; height: 20px; background-color: #123456 }
    \\.inset { clip-path: inset(4px 2px round 3px); width: 20px; height: 20px; background-color: #123456 }
    \\.oval { clip-path: ellipse(40% 30% at 50% 50%); width: 20px; height: 20px; background-color: #123456 }
    \\.round { clip-path: circle(40%); width: 20px; height: 20px; background-color: #123456 }
    \\.masked { mask-image: linear-gradient(black, transparent); mask-size: 100% 50%; mask-repeat: no-repeat; width: 20px; height: 20px; background-color: #654321 }
    \\.sides { border-width: 4px; border-style: solid dashed; border-color: red green blue black; width: 30px; height: 30px }
    \\.top { border: 3px solid #111111; border-top-color: #ff0000; border-left-style: dotted; width: 30px; height: 30px }
    \\.effects { filter: blur(2px) drop-shadow(1px 2px 3px #000000) grayscale(0.5); backdrop-filter: blur(4px); mix-blend-mode: multiply; outline: 2px dashed #333333; outline-offset: 3px; width: 20px; height: 20px }
;

const paint_classes = classes.sheet(paint_sheet);

/// The page of `paint_sheet` both ways, as `MappedPage` lays out its own.
fn PaintPage(comptime compiled: bool) type {
    return struct {
        pub const Props = struct {};

        fn element(ui: *Ui, comptime name: []const u8) void {
            if (compiled) return ui.close(ui.open((style.Box{}).with(comptime paint_classes.class(name).box)));
            ui.close(ui.open(.{ .classes = &.{.named(name)} }));
        }

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .direction = .row, .gap = 4 });
            defer ui.close(root);
            inline for (.{ "layers", "sized", "triangle", "inset", "oval", "round", "masked", "sides", "top", "effects" }) |name| element(ui, name);
        }
    };
}

test "a run-time sheet paints every property of style/paint.zig as the classes compiled from it" {
    try testing.expectEqual(0, paint_classes.unmapped.len);
    var compiled: TestWindow = try .init(testing.allocator, testing.io, PaintPage(true), .{}, .{});
    defer compiled.deinit();
    try compiled.frame();
    var cascaded: TestWindow = try .init(testing.allocator, testing.io, PaintPage(false), .{}, .{ .sheet = paint_sheet });
    defer cascaded.deinit();
    try cascaded.frame();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const expected = &compiled.core.views.items(.tape)[0];
    const actual = &cascaded.core.views.items(.tape)[0];
    try testing.expectEqual(expected.nodes.len, actual.nodes.len);
    for (0..expected.nodes.len) |i| {
        const node: u32 = @intCast(i);
        try expectSameStyle(node, &try declared(arena.allocator(), expected, node), &try declared(arena.allocator(), actual, node));
        try testing.expectEqual(expected.nodes.items(.rect)[node], actual.nodes.items(.rect)[node]);
    }
    const decors = actual.decors.items;
    try testing.expectEqual(10, decors.len);
    try testing.expectEqual(2, decors[0].effect.backgrounds.len);
    try testing.expect(decors[2].effect.clip_path.?.shape.? == .polygon);
    try testing.expect(decors[6].effect.images != null);
    try testing.expectEqual(Color.rgb(0x008000), decors[7].effect.border_colors.?.right);
    try testing.expectEqual(style.BorderStyle.dashed, decors[7].effect.border_styles.left);
    try testing.expectEqual(3, decors[9].effect.filter.len);
    try testing.expectEqual(style.Blend.multiply, decors[9].effect.blend);
}

/// Rules that each set part of one rare group, two classes to an element,
/// so that the cascade puts the second part over the first, as classes
/// compose them field by field: the transforms, the placement, the table's
/// fields, the grid's lines and the layers.
const split_sheet =
    \\.page { width: 300px; height: 200px; position: relative }
    \\.turn { transform: rotate(10deg); width: 20px; height: 20px }
    \\.pivot { transform-origin: left top; perspective: 200px }
    \\.placed { position: absolute; width: 10px; height: 10px }
    \\.at { top: 4px; left: 6px; z-index: 3 }
    \\.table { display: table; border-spacing: 3px }
    \\.collapse { border-collapse: collapse; table-layout: fixed }
    \\.grid { display: grid; grid-template-columns: 10px 10px 10px; grid-template-rows: 10px 10px; width: 30px }
    \\.row { grid-row-start: 2; height: 10px }
    \\.column { grid-column-end: 3 }
    \\.blur { filter: blur(2px); width: 10px; height: 10px }
    \\.mix { mix-blend-mode: multiply }
;

const split_classes = classes.sheet(split_sheet);

/// The page of `split_sheet` both ways: each element given the box of its
/// two classes merged when `compiled`, and their names otherwise.
fn SplitPage(comptime compiled: bool) type {
    return struct {
        pub const Props = struct {};

        fn boxOf(comptime names: []const []const u8) style.Box {
            if (compiled) {
                var box: style.Box = .{};
                inline for (names) |name| box = box.with(comptime split_classes.class(name).box);
                return box;
            }
            const atoms = comptime list: {
                var atoms: [names.len]Tape.Class = undefined;
                for (names, &atoms) |name, *atom| atom.* = .named(name);
                const final = atoms;
                break :list &final;
            };
            return .{ .classes = atoms };
        }

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(boxOf(&.{"page"}));
            defer ui.close(page);
            ui.close(ui.open(boxOf(&.{ "turn", "pivot" })));
            ui.close(ui.open(boxOf(&.{ "placed", "at" })));
            ui.close(ui.open(boxOf(&.{ "table", "collapse" })));
            const grid_box = ui.open(boxOf(&.{"grid"}));
            ui.close(ui.open(boxOf(&.{ "row", "column" })));
            ui.close(grid_box);
            ui.close(ui.open(boxOf(&.{ "blur", "mix" })));
        }
    };
}

test "two rules that each set part of a rare group give an element both parts, as the classes compiled from them do" {
    try testing.expectEqual(0, split_classes.unmapped.len);
    var compiled: TestWindow = try .init(testing.allocator, testing.io, SplitPage(true), .{}, .{});
    defer compiled.deinit();
    try compiled.frame();
    var cascaded: TestWindow = try .init(testing.allocator, testing.io, SplitPage(false), .{}, .{ .sheet = split_sheet });
    defer cascaded.deinit();
    try cascaded.frame();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const expected = &compiled.core.views.items(.tape)[0];
    const actual = &cascaded.core.views.items(.tape)[0];
    try testing.expectEqual(expected.nodes.len, actual.nodes.len);
    for (0..expected.nodes.len) |i| {
        const node: u32 = @intCast(i);
        try expectSameStyle(node, &try declared(arena.allocator(), expected, node), &try declared(arena.allocator(), actual, node));
        try expectSameRecords(.of(expected, node), .of(actual, node));
        try testing.expectEqual(expected.nodes.items(.rect)[node], actual.nodes.items(.rect)[node]);
    }
    const turned = try declared(arena.allocator(), actual, 1);
    try testing.expect(turned.rare(.transforms).transform != null);
    try testing.expectEqual(style.Pivot{ .at = .top_left }, turned.rare(.transforms).transform_origin);
    try testing.expectEqual(200, turned.rare(.transforms).perspective.?);
    const placed = Records.of(actual, 2).position.?;
    try testing.expectEqual(style.Position.absolute, placed.position);
    try testing.expectEqual(style.Length{ .fixed = 4 }, placed.inset.top);
    try testing.expectEqual(3, placed.z_index.?);
    const table = Records.of(actual, 3).flexbox.?;
    try testing.expectEqual(style.BorderSpacing.all(3), table.border_spacing);
    try testing.expectEqual(Tape.RareLayout.Table{ .layout = .fixed, .has_border_collapse = true, .border_collapse = .collapse, .has_border_spacing = true }, table.table);
    const lines = Records.of(actual, 5).grid.?;
    try testing.expectEqual(grid.Line{ .nth = .{ .index = 2 } }, lines.row.start);
    try testing.expectEqual(grid.Line{ .nth = .{ .index = 3 } }, lines.column.end);
    const effect = actual.decors.items[actual.decorOf(6).?].effect;
    try testing.expectEqual(1, effect.filter.len);
    try testing.expectEqual(style.Blend.multiply, effect.blend);
}

/// A paragraph that reads right to left, with an inline box that isolates
/// its Hebrew and reads right to left too, and a paragraph that reads in
/// the direction of its first strong character, declared three ways: in
/// Zig, by classes compiled from `bidi_sheet`, and by the sheet at run time.
const bidi_sheet =
    \\.rtl { direction: rtl; width: 200px }
    \\.alone { direction: rtl; unicode-bidi: isolate }
    \\.plain { unicode-bidi: plaintext; width: 200px }
;

const bidi_classes = classes.sheet(bidi_sheet);

const BidiWay = enum { zig, compiled, sheet };

fn BidiPage(comptime way: BidiWay) type {
    return struct {
        pub const Props = struct {};

        fn boxOf(comptime name: []const u8) style.Box {
            return switch (way) {
                .zig => if (comptime std.mem.eql(u8, name, "alone")) .{} else .{ .width = .{ .fixed = 200 } },
                .compiled => (style.Box{}).with(comptime bidi_classes.class(name).box),
                .sheet => .{ .classes = comptime &[_]Tape.Class{.named(name)} },
            };
        }

        /// What the class `name` sets of lines, in Zig as the sheet says
        /// it, from its class compiled, or nothing for the sheet to set.
        fn lineOf(comptime name: []const u8) classes.Line {
            return switch (way) {
                .zig => if (comptime std.mem.eql(u8, name, "rtl"))
                    .{ .direction = .right_to_left }
                else if (comptime std.mem.eql(u8, name, "alone"))
                    .{ .direction = .right_to_left, .unicode_bidi = .isolate }
                else
                    .{ .unicode_bidi = .plaintext },
                .compiled => comptime bidi_classes.class(name).line,
                .sheet => .{},
            };
        }

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(.{});
            defer ui.close(page);
            {
                const line = comptime lineOf("rtl");
                const p = ui.openParagraph(boxOf("rtl"), line.look());
                defer ui.closeParagraph(p);
                if (line.direction) |direction| ui.styleDirection(direction);
                ui.write("abc ", .{});
                const span = ui.open(boxOf("alone"));
                const own = comptime lineOf("alone");
                if (own.unicode_bidi) |embedding| ui.embedInline(embedding);
                if (own.direction) |direction| ui.styleDirection(direction);
                ui.write("\u{5e9}\u{5dc}", .{});
                ui.close(span);
                ui.write(" 3", .{});
            }
            const line = comptime lineOf("plain");
            const p = ui.openParagraph(boxOf("plain"), line.look());
            defer ui.closeParagraph(p);
            ui.write("\u{5d0}\u{5d1} ok", .{});
        }
    };
}

test "direction and unicode-bidi from a sheet read at run time and from classes compiled from it read as declared in Zig" {
    try testing.expectEqual(0, bidi_classes.unmapped.len);
    var windows: [3]TestWindow = undefined;
    inline for (.{ BidiWay.zig, BidiWay.compiled, BidiWay.sheet }, 0..) |way, i| {
        windows[i] = try .init(testing.allocator, testing.io, BidiPage(way), .{}, .{ .sheet = if (way == .sheet) bidi_sheet else null });
    }
    defer for (&windows) |*window| window.deinit();
    for (&windows) |*window| try window.frame();
    const zig = &windows[0].core.views.items(.tape)[0];
    // In Zig: the first paragraph and the inline box read right to left,
    // the box isolates, and the second paragraph reads as its first strong
    // character does.
    try testing.expectEqual(text.bidi.Direction.right_to_left, Records.of(zig, 1).handed.direction.unwrap().?);
    try testing.expectEqual(text.bidi.UnicodeBidi.isolate, Records.of(zig, 4).inline_align.?.unicode_bidi);
    try testing.expectEqual(text.bidi.UnicodeBidi.plaintext, Records.of(zig, 7).paragraph_bidi.?);
    for (windows[1..]) |*window| {
        const tape = &window.core.views.items(.tape)[0];
        try testing.expectEqual(zig.nodes.len, tape.nodes.len);
        for (0..zig.nodes.len) |i| {
            const node: u32 = @intCast(i);
            const want = Records.of(zig, node);
            const got = Records.of(tape, node);
            try testing.expectEqual(want.handed.direction, got.handed.direction);
            try testing.expectEqual(want.paragraph_bidi, got.paragraph_bidi);
            const want_bidi: text.bidi.UnicodeBidi = if (want.inline_align) |found| found.unicode_bidi else .normal;
            const got_bidi: text.bidi.UnicodeBidi = if (got.inline_align) |found| found.unicode_bidi else .normal;
            try testing.expectEqual(want_bidi, got_bidi);
            try testing.expectEqual(zig.nodes.items(.rect)[node], tape.nodes.items(.rect)[node]);
        }
        for (zig.texts.items, tape.texts.items) |want, got| try testing.expectEqual(want.bidi, got.bidi);
    }
}

/// Expects two styles of element `node` that hold the same value of every
/// property, with what a shape or a mask points at compared, since a
/// class's are constants and a sheet's are read at run time.
fn expectSameStyle(node: u32, want: *const Style, got: *const Style) !void {
    for (std.enums.values(Property)) |property| {
        const a = want.get(property);
        const b = got.get(property);
        const is_same = std.meta.activeTag(a) == std.meta.activeTag(b) and same: switch (a) {
            inline .clip_path, .border_shape, .basic_shape, .image_group, .shape_outside => |pointer, tag| {
                const other = @field(b, @tagName(tag));
                break :same if (pointer) |x| (if (other) |y| eqlDeep(x.*, y.*) else false) else other == null;
            },
            else => eqlDeep(a, b),
        };
        if (!is_same) {
            std.debug.print("element {d}: {t} differs\n", .{ node, property });
            return error.TestExpectedEqual;
        }
    }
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
    try testing.expectEqual(0, tape.rare_layouts.items.len);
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
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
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

test "every property a class maps sets a property of the cascade, so that a run-time sheet takes it too" {
    for (properties.mapped) |entry| {
        if (propertiesOf(entry.property).len == 0) {
            std.debug.print("{s} sets nothing at run time\n", .{entry.property});
            return error.TestExpectedEqual;
        }
    }
}

/// A sheet of a side of the padding and of a border, a float and a clear,
/// the alignments of a paragraph and of a box on its line, and a shape of
/// the pointer, each class composable alone.
const coverage_sheet =
    \\.page { width: 300px; display: block }
    \\.sides { padding: 4px; padding-left: 12px; border: 1px solid #000000; border-top: 3px dashed #ff0000; border-right-width: 6px; width: 40px; height: 20px }
    \\.float { float: left; width: 30px; height: 30px; cursor: pointer }
    \\.clear { clear: both; height: 10px; padding-block: 2px 3px; padding-inline: 1px }
    \\.para { width: 200px; text-align: center }
    \\.inline { vertical-align: middle; width: 10px; height: 10px }
;

const coverage_classes = classes.sheet(coverage_sheet);

/// The page of `coverage_sheet` both ways, as `MappedPage` lays out its
/// own: a paragraph takes its class's look and a box on its line its
/// class's alignment when `compiled`.
fn CoveragePage(comptime compiled: bool) type {
    return struct {
        pub const Props = struct {};

        fn boxOf(comptime name: []const u8) style.Box {
            if (compiled) return (style.Box{}).with(comptime coverage_classes.class(name).box);
            const atoms = comptime &[_]Tape.Class{.named(name)};
            return .{ .classes = atoms };
        }

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(boxOf("page"));
            defer ui.close(page);
            ui.close(ui.open(boxOf("sides")));
            ui.close(ui.open(boxOf("float")));
            ui.close(ui.open(boxOf("clear")));
            const line = comptime coverage_classes.class("para").line;
            const paragraph = ui.openParagraph(boxOf("para"), if (compiled) line.look() else .{});
            defer ui.closeParagraph(paragraph);
            ui.write("one two", .{});
            ui.close(ui.open(boxOf("inline")));
            if (compiled) ui.alignInline(comptime coverage_classes.class("inline").line.vertical_align.?);
            ui.write("three", .{});
        }
    };
}

test "a run-time sheet sets a side's padding and border, a float, the alignments and a cursor as the classes compiled from it" {
    try testing.expectEqual(0, coverage_classes.unmapped.len);
    var compiled: TestWindow = try .init(testing.allocator, testing.io, CoveragePage(true), .{}, .{});
    defer compiled.deinit();
    try compiled.frame();
    var cascaded: TestWindow = try .init(testing.allocator, testing.io, CoveragePage(false), .{}, .{ .sheet = coverage_sheet });
    defer cascaded.deinit();
    try cascaded.frame();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const expected = &compiled.core.views.items(.tape)[0];
    const actual = &cascaded.core.views.items(.tape)[0];
    try testing.expectEqual(expected.nodes.len, actual.nodes.len);
    for (0..expected.nodes.len) |i| {
        const node: u32 = @intCast(i);
        try expectSameStyle(node, &try declared(arena.allocator(), expected, node), &try declared(arena.allocator(), actual, node));
        try testing.expectEqual(expected.nodes.items(.rect)[node], actual.nodes.items(.rect)[node]);
    }
    const nodes = actual.nodes.slice();
    const sides = try declared(arena.allocator(), actual, 1);
    try testing.expectEqual(geometry.Edges{ .top = 4, .right = 4, .bottom = 4, .left = 12 }, sides.padding);
    try testing.expectEqual(geometry.Edges{ .top = 3, .right = 6, .bottom = 1, .left = 1 }, sides.border_widths);
    try testing.expectEqual(style.BorderStyle.dashed, sides.border_top_style);
    try testing.expectEqual(Color.rgb(0xff0000), actual.decors.items[0].effect.border_colors.?.top);
    // The content box starts inside the border and the padding of each side.
    try testing.expectEqual(geometry.Edges{ .top = 7, .right = 10, .bottom = 5, .left = 13 }, nodes.items(.layout)[1].padding);
    // The float stands at the left, the clear goes below it.
    try testing.expectEqual(style.Float.left, (try declared(arena.allocator(), actual, 2)).float);
    try testing.expectEqual(nodes.items(.rect)[2].y + 30, nodes.items(.rect)[3].y);
    try testing.expectEqual(hit.Handle{ .cursor = .pointer }, hit.handleOf(actual, 2));
    try testing.expect(actual.targets.items[actual.targetOf(2).?].flags.handle);
    try testing.expectEqual(inline_layout.TextAlign.center, actual.declaredParagraphs()[0].text_align);
    try testing.expectEqual(inline_layout.VerticalAlign.middle, Records.of(actual, 7).inline_align.?.vertical_align);
}

test "a part goes over its field only where it ranks above the declaration that set the field whole" {
    const sheet =
        \\.a { padding-left: 9px; border-top-width: 5px }
        \\.b.c { padding: 2px; border-width: 1px }
        \\.d { padding: 2px; border: 1px solid #000000 }
        \\.d.e { padding-right: 7px; border-bottom: 4px solid #000000 }
    ;
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{});
            defer ui.close(root);
            ui.close(ui.open(.{ .classes = &.{ .named("a"), .named("b"), .named("c") } }));
            ui.close(ui.open(.{ .classes = &.{ .named("d"), .named("e") } }));
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[0];
    const styles = window.core.styles.?;
    // The whole of `.b.c` outranks the sides of `.a`.
    try testing.expectEqual(geometry.Edges.all(2), (try styles.declaredOf(tape, 1)).padding);
    try testing.expectEqual(geometry.Edges.all(1), (try styles.declaredOf(tape, 1)).border_widths);
    // The sides of `.d.e` outrank the whole of `.d`.
    try testing.expectEqual(geometry.Edges{ .top = 2, .right = 7, .bottom = 2, .left = 2 }, (try styles.declaredOf(tape, 2)).padding);
    try testing.expectEqual(geometry.Edges{ .top = 1, .right = 1, .bottom = 4, .left = 1 }, (try styles.declaredOf(tape, 2)).border_widths);
}

/// A list whose sheet makes it a scroll container with a pointer's shape,
/// in a window 100 by 100: five rows 20 high in a list 50 high.
const SheetList = struct {
    pub const Props = struct {};

    pub fn render(_: *SheetList, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .id = .named("list"), .classes = &.{.named("list")} });
        defer ui.close(list);
        for (0..5) |i| ui.close(ui.open(.{ .id = .index(i), .classes = &.{.named("row")} }));
    }
};

const SheetClips = struct {
    pub const Props = struct {};

    pub fn render(_: *SheetClips, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = &.{.named("row")} });
        defer ui.close(root);
        inline for (.{ "clip", "hide" }) |name| {
            const item = ui.open(.{ .id = .named(name), .classes = &.{.named(name)} });
            defer ui.close(item);
            ui.close(ui.open(.{ .classes = &.{.named("wide")} }));
        }
    }
};

const Harness = @import("../../testing/Harness.zig");

test "an item with overflow: clip keeps its automatic minimum size, and one that hides its content has none (css-overflow-3 §3.1, css-flexbox-1 §4.5)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try harness.openWindow(SheetClips, .{}, .{
        .size = .{ .w = 100, .h = 100 },
        .sheet = ".row { display: flex; flex-direction: row; width: 50px } .clip { overflow: clip; flex-shrink: 1 } .hide { overflow: hidden; flex-shrink: 1 } .wide { width: 80px; height: 10px; flex-shrink: 0 }",
    });
    try testing.expectEqual(80, (try window.find(.{ .id = .named("clip") })).rect.w);
    try testing.expectEqual(0, (try window.find(.{ .id = .named("hide") })).rect.w);
}

test "a sheet's overflow makes a scroll container that the wheel scrolls, and its cursor shapes the pointer over it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try harness.openWindow(SheetList, .{}, .{
        .size = .{ .w = 100, .h = 100 },
        .sheet = ".list { overflow: auto; height: 50px; width: 100px; cursor: pointer } .row { height: 20px; width: 100px; flex-shrink: 0 }",
    });
    const list: Harness.Target = .{ .id = .named("list") };
    try window.scroll(list, .{ .y = 30 });
    try testing.expectEqual(geometry.Point{ .y = 30 }, try window.scrollOffset(list));
    try window.scroll(list, .{ .y = 100 });
    try testing.expectEqual(geometry.Point{ .y = 50 }, try window.scrollOffset(list));
    try window.hover(list);
    try testing.expectEqual(.pointer, window.cursor());
    try window.window.setSheet(null, null);
    try window.settle();
    try window.moveTo(.{ .x = 1, .y = 1 });
    try window.hover(list);
    try testing.expectEqual(.default, window.cursor());
    const tape = &window.window.core.views.items(.tape)[0];
    try testing.expectEqual(null, tape.targetOf(0));
    try testing.expectEqual(0, tape.nodes.items(.payload)[0]);
}
