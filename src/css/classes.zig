//! A sheet compiled into zui's styles: each class a rule names, alone or with
//! one state such as `:hover`, becomes a `style.Partial(style.Box)` and a
//! `style.Inherited`, folded into one constant in the compiler. Every other
//! rule stays in `Compiled.sheet` for the cascade, and a declaration zui
//! cannot map is listed in `Compiled.unmapped` with its reason.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const css_alignment = @import("../layout/alignment.zig");
const grid = @import("../layout/grid.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const inline_layout = @import("../layout/inline.zig");
const colors = @import("color.zig");
const corners = @import("corners.zig");
const Corner = corners.Corner;
const logical = @import("logical.zig");
const properties = @import("properties.zig");
const query = @import("query.zig");
const selector = @import("selector.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const css_anchor = @import("anchor.zig");
const path_data = @import("path_data.zig");
const css_values = @import("values.zig");
const pictures = @import("../image.zig");
const scrollbar = @import("../scrollbar.zig");
const scrolling = @import("../scroll.zig");
const TextShadow = @import("../scene/text_shadow.zig").Shadow;
const fonts = @import("fonts.zig");
const Index = @import("match/Index.zig");
const EmphasisTint = @import("cascade/Emphasis.zig").Tint;
const text_wrap = style.text_wrap;
const Color = geometry.Color;
const Token = tokenizer.Token;

/// What one class sets: the fields of an element's box, the text
/// properties the texts inside it inherit, and where it puts its lines or
/// stands on one.
pub const Class = struct {
    box: style.Partial(style.Box) = .{},
    text: style.Inherited = .{},
    line: Line = .{},
    /// The sides and parts of the box's fields that the class's
    /// declarations set, each of which is a longhand of CSS: a class that
    /// sets `margin-top` alone goes over another class's margin on that
    /// side alone.
    parts: Parts = .empty,
    /// The inherited properties the class gives back to the element's
    /// parent, as a `var()` that fails does to an inherited property: null
    /// in `text` or `line`, and still over a class under it.
    inherits: Inherits = .empty,

    /// A side or a part of a field of the box that a longhand
    /// of CSS sets on its own.
    pub const Part = enum {
        padding_top,
        padding_right,
        padding_bottom,
        padding_left,
        margin_top,
        margin_right,
        margin_bottom,
        margin_left,
        border_top_width,
        border_right_width,
        border_bottom_width,
        border_left_width,
        flex_grow,
        flex_shrink,
        flex_basis,
        radius_top_left,
        radius_top_right,
        radius_bottom_right,
        radius_bottom_left,
        // Those of `line.vertical_align`.
        alignment_baseline,
        baseline_shift,
        baseline_source,
    };
    pub const Parts = std.EnumSet(Part);

    /// An inherited property, of `text` or of `line`.
    pub const Inheritable = enum { font, weight, size, line_height, color, text_align, direction, spacing };
    pub const Inherits = std.EnumSet(Inheritable);

    /// The class with `over` put over it, field by field, as `style.merge`
    /// puts one partial over another, and side by side inside a field that
    /// `over` set some sides of, as CSS cascades each longhand on its own.
    pub inline fn with(class: Class, over: Class) Class {
        var result: Class = .{
            .box = style.merge(style.Box, class.box, over.box),
            .text = class.text,
            .line = class.line,
            .parts = class.parts.unionWith(over.parts),
            .inherits = class.inherits,
        };
        const sides = .{ "top", "right", "bottom", "left" };
        result.box.padding = mergeParts(geometry.Edges, class.box.padding, over.box.padding, over.parts, sides, .{ .padding_top, .padding_right, .padding_bottom, .padding_left });
        result.box.margin = mergeParts(style.Margin, class.box.margin, over.box.margin, over.parts, sides, .{ .margin_top, .margin_right, .margin_bottom, .margin_left });
        result.box.border.widths = mergeParts(geometry.Edges, class.box.border.widths, over.box.border.widths, over.parts, sides, .{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width });
        result.box.flex = mergeParts(style.Flex, class.box.flex, over.box.flex, over.parts, .{ "grow", "shrink", "basis" }, .{ .flex_grow, .flex_shrink, .flex_basis });
        result.box.radius = mergeParts(geometry.Corners, class.box.radius, over.box.radius, over.parts, .{ "top_left", "top_right", "bottom_right", "bottom_left" }, .{ .radius_top_left, .radius_top_right, .radius_bottom_right, .radius_bottom_left });
        result.box.lengths = mergeLengths(class.box, over.box, over.parts);
        // Radii that `over` gives in the box stand over those `class` gives
        // in its images.
        if (over.box.radius != null and over.box.images == null) {
            if (class.box.images) |held| if (held) |images| if (images.isRadiiAlone()) {
                result.box.images = @as(?*const style.Images, null);
            };
        }
        inline for (@typeInfo(style.Inherited).@"struct".field_names) |name| {
            const property = @field(Inheritable, name);
            if (@field(over.text, name)) |value| {
                @field(result.text, name) = value;
                result.inherits.remove(property);
            } else if (over.inherits.contains(property)) {
                @field(result.text, name) = null;
                result.inherits.insert(property);
            }
        }
        inline for (@typeInfo(Line).@"struct".field_names) |name| {
            const property = std.meta.stringToEnum(Inheritable, name);
            if (@field(over.line, name)) |value| {
                @field(result.line, name) = value;
                if (property) |inherited| result.inherits.remove(inherited);
            } else if (property) |inherited| if (over.inherits.contains(inherited)) {
                @field(result.line, name) = null;
                result.inherits.insert(inherited);
            };
        }
        const align_parts = over.parts.intersectWith(all_align_parts);
        if (align_parts.count() != 0 and !align_parts.eql(all_align_parts)) {
            const merged = mergeAlign(class.line.vertical_align orelse .baseline, over.line.vertical_align orelse .baseline, align_parts);
            result.line.vertical_align = merged;
            result.box.vertical_align = cellAlignOf(merged);
        }
        return result;
    }

    const all_align_parts: Parts = .initMany(&.{ .alignment_baseline, .baseline_shift, .baseline_source });

    /// `under` with the longhands of `parts` that `over` sets.
    fn mergeAlign(under: inline_layout.VerticalAlign, over: inline_layout.VerticalAlign, parts: Parts) inline_layout.VerticalAlign {
        var result = under;
        inline for (.{ .alignment_baseline, .baseline_shift, .baseline_source }, .{ .alignment, .shift, .source }) |part, held| {
            if (parts.contains(part)) result = result.with(held, over);
        }
        return result;
    }

    /// The class with `over` put over it, as `with` puts it, with the merged
    /// lengths group written into `arena`, so that each part of the group that
    /// `over` leaves unset is kept, as a merge in the compiler keeps it.
    pub fn withIn(class: Class, arena: Allocator, over: Class) Allocator.Error!Class {
        var result = class.with(over);
        const bottom = (class.box.lengths orelse return result) orelse return result;
        if (over.box.lengths == null) return result;
        const merged = mergedLengths(class.box, bottom.*, over.box, over.parts);
        if (std.meta.eql(merged, style.Lengths{})) {
            result.box.lengths = @as(?*const style.Lengths, null);
            return result;
        }
        const made = try arena.create(style.Lengths);
        made.* = merged;
        result.box.lengths = made;
        return result;
    }

    /// The lengths group of `under` with each part that a field `over` sets
    /// taken from `over`'s group, or 0 where it holds none, so a later size
    /// takes away what an earlier sum added. At run time, with nowhere to keep
    /// a new group, `over`'s group goes over `under`'s whole, unless one of the
    /// two is the merge already.
    inline fn mergeLengths(under: style.Partial(style.Box), over: style.Partial(style.Box), set: Parts) ??*const style.Lengths {
        const bottom = (under.lengths orelse return over.lengths) orelse return over.lengths;
        if (!@inComptime()) {
            const top = over.lengths orelse return under.lengths;
            return if (top == null and bottom.isLeftBy(over)) under.lengths else top;
        }
        const merged = mergedLengths(under, bottom.*, over, set);
        if (std.meta.eql(merged, style.Lengths{})) return @as(?*const style.Lengths, null);
        const frozen = merged;
        return &frozen;
    }

    /// The lengths `bottom` of `under` with each part that a field `over`
    /// sets taken from `over`'s group, which `mergeLengths` and `withIn` keep.
    fn mergedLengths(under: style.Partial(style.Box), bottom: style.Lengths, over: style.Partial(style.Box), set: Parts) style.Lengths {
        const top = lengthsOf(over);
        var merged = bottom;
        if (over.width != null) {
            merged.width = top.width;
            merged.calculations.width = top.calculations.width;
            merged.is_width_calc_size = top.is_width_calc_size;
        }
        if (over.height != null) {
            merged.height = top.height;
            merged.calculations.height = top.calculations.height;
            merged.is_height_calc_size = top.is_height_calc_size;
        }
        if (over.inset != null) {
            merged.inset = top.inset;
            merged.calculations.inset = top.calculations.inset;
        }
        if (over.aspect_ratio != null) merged.is_ratio_auto = top.is_ratio_auto;
        inline for (.{ "min_width", "max_width", "min_height", "max_height", "transform_origin", "perspective_origin" }) |name| {
            if (@field(over, name) != null) {
                @field(merged, name) = @field(top, name);
                if (comptime @hasField(style.Calculations, name)) @field(merged.calculations, name) = @field(top.calculations, name);
            }
        }
        const sides = .{ "top", "right", "bottom", "left" };
        if (over.margin != null) {
            const tags = .{ .margin_top, .margin_right, .margin_bottom, .margin_left };
            merged.margin = mergeParts(geometry.Edges, merged.margin, top.margin, set, sides, tags).?;
            merged.calculations.margin = mergeParts(style.CalculatedSides, merged.calculations.margin, top.calculations.margin, set, sides, tags).?;
        }
        if (over.padding != null) {
            const tags = .{ .padding_top, .padding_right, .padding_bottom, .padding_left };
            merged.padding = mergeParts(geometry.Edges, merged.padding, top.padding, set, sides, tags).?;
            merged.calculations.padding = mergeParts(style.CalculatedSides, merged.calculations.padding, top.calculations.padding, set, sides, tags).?;
        }
        if (over.flex != null) {
            const flex_parts: Parts = .initMany(&.{ .flex_grow, .flex_shrink, .flex_basis });
            if (set.contains(.flex_basis) or set.intersectWith(flex_parts).count() == 0) {
                merged.basis = top.basis;
                merged.calculations.basis = top.calculations.basis;
            }
        }
        const was: style.Direction = under.direction orelse .column;
        const direction = over.direction orelse was;
        // A gap that `over` leaves stays along the direction, which may turn.
        if (was != direction) std.mem.swap(?*const style.Calculation, &merged.calculations.row_gap, &merged.calculations.column_gap);
        if (if (direction == .row) over.line_gap else over.gap) |_| merged.calculations.row_gap = top.calculations.row_gap;
        if (if (direction == .row) over.gap else over.line_gap) |_| merged.calculations.column_gap = top.calculations.column_gap;
        return merged;
    }

    /// The field `over` with the parts it does not set taken from `under`,
    /// or `over` whole when it sets every part or names none, as a
    /// shorthand or a value set in Zig does.
    inline fn mergeParts(comptime T: type, under: ?T, over: ?T, set: Parts, comptime names: anytype, comptime tags: anytype) ?T {
        const top = over orelse return under;
        const bottom = under orelse return over;
        const all: Parts = comptime parts: {
            var each: Parts = .empty;
            for (tags) |tag| each.insert(tag);
            break :parts each;
        };
        const named = set.intersectWith(all);
        if (named.count() == 0 or named.eql(all)) return top;
        var result = bottom;
        inline for (names, tags) |name, tag| {
            if (set.contains(tag)) @field(result, name) = @field(top, name);
        }
        return result;
    }
};

/// A box of CSS's initial values where they differ from zui's defaults
/// (css-flexbox-1 §flex-direction-property, §align-items-property,
/// §flex-shrink-property, css-sizing-3 §box-sizing), which a class gives a
/// property whose `var()` fails.
const initial_box: style.Box = .{ .direction = .row, .align_cross = .fill, .flex = .{ .shrink = 1 }, .box_sizing = .content_box };

/// The initial value of longhand `name`, or null for one that keeps no
/// value of its own here, such as a grid's template, which the class then
/// leaves to what lies under it.
fn initialLonghand(comptime name: Longhands.Name) @FieldType(Longhands, @tagName(name)) {
    return switch (name) {
        .row_gap, .column_gap => .{},
        .flex_grow => 0,
        .flex_shrink => 1,
        .flex_basis => .{ .length = .auto },
        .margin_top, .margin_right, .margin_bottom, .margin_left => .{ .length = .zero },
        .inset_top, .inset_right, .inset_bottom, .inset_left => .{ .length = .auto },
        .min_width, .max_width, .min_height, .max_height => .{ .length = .auto },
        .overflow_x, .overflow_y => .visible,
        .border_top_style, .border_right_style, .border_bottom_style, .border_left_style => .none,
        .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => @as(?Color, null),
        .text_decoration_line => .none,
        .text_decoration_style => .solid,
        .text_decoration_color => @as(?Color, null),
        .text_decoration_thickness => .auto,
        .contain_intrinsic_width, .contain_intrinsic_height => @as(?f32, null),
        .text_decoration_inset => .zero,
        else => null,
    };
}

/// `edges` with the sides of `parts` that `tags` name, top, right, bottom
/// and left, at 0.
fn zeroParts(edges: geometry.Edges, parts: Class.Parts, tags: [4]Class.Part) geometry.Edges {
    var result = edges;
    inline for (.{ "top", "right", "bottom", "left" }, tags) |side, tag| {
        if (parts.contains(tag)) @field(result, side) = 0;
    }
    return result;
}

/// The parts of the box's fields that a declaration of `property` sets, in a
/// horizontal writing mode that reads left to right, where a logical side is a
/// physical one (css-logical-1 §box). `setAlign` notes those of `vertical-align`.
fn partsOf(property: []const u8) Class.Parts {
    const eql = std.mem.eql;
    if (logicalPartsOf(property)) |parts| return parts;
    if (eql(u8, property, "flex")) return .initMany(&.{ .flex_grow, .flex_shrink, .flex_basis });
    if (eql(u8, property, "flex-grow")) return .initOne(.flex_grow);
    if (eql(u8, property, "flex-shrink")) return .initOne(.flex_shrink);
    if (eql(u8, property, "flex-basis")) return .initOne(.flex_basis);
    if (eql(u8, property, "border") or eql(u8, property, "border-width")) return sidesOf("", .{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width });
    if (std.mem.startsWith(u8, property, "border-") and std.mem.endsWith(u8, property, "-width")) {
        return sidesOf(property["border-".len .. property.len - "-width".len], .{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width });
    }
    for ([_]struct { []const u8, [4]Class.Part }{
        .{ "padding", .{ .padding_top, .padding_right, .padding_bottom, .padding_left } },
        .{ "margin", .{ .margin_top, .margin_right, .margin_bottom, .margin_left } },
    }) |field| {
        if (eql(u8, property, field[0])) return sidesOf("", field[1]);
        if (std.mem.startsWith(u8, property, field[0]) and property.len > field[0].len and property[field[0].len] == '-') return sidesOf(property[field[0].len + 1 ..], field[1]);
    }
    return .empty;
}

/// The parts that a flow-relative property sets, those of the physical
/// property it names under `ltr`, and the corners whose radii a property of
/// `corners` sets. Null for any other property.
fn logicalPartsOf(property: []const u8) ?Class.Parts {
    if (logical.physicalOf(property)) |physical| return partsOf(physical);
    if (logical.pairOf(property)) |pair| return partsOf(pair.start).unionWith(partsOf(pair.end));
    const set = corners.of(property) orelse return null;
    var parts: Class.Parts = .empty;
    for (set.corners) |corner| parts.insert(radiusPart(corner));
    return parts;
}

/// The part that holds the radius of `corner`.
fn radiusPart(corner: Corner) Class.Part {
    return switch (corner) {
        inline else => |tag| @field(Class.Part, "radius_" ++ @tagName(tag)),
    };
}

/// Gives `corner` of `entry` the radius `radius`, which its box holds where it
/// is one length and `Longhands.corner_radii` elsewhere.
fn setRadius(entry: *Entry, corner: Corner, radius: style.paint.Contour.AnyRadius) void {
    const length: ?f32 = switch (radius) {
        .box => 0,
        .radius => |both| if (both.x.percent == 0 and std.meta.eql(both.x, both.y)) both.x.px else null,
        .calculated => null,
    };
    var radii = entry.class.box.radius orelse geometry.Corners{};
    switch (corner) {
        inline else => |tag| @field(radii, @tagName(tag)) = length orelse 0,
    }
    entry.class.box.radius = radii;
    const longhands = &entry.longhands;
    if (length != null and longhands.corner_radii == null) return;
    var held: [4]style.paint.Contour.AnyRadius = longhands.corner_radii orelse @splat(.box);
    held[@backingInt(corner)] = if (length == null) radius else .box;
    longhands.corner_radii = held;
}

/// The parts of `parts`, top, right, bottom and left, that the sides
/// `name` names: every side for an empty name, two for `block` or
/// `inline`, and one for a side or a logical side.
fn sidesOf(name: []const u8, parts: [4]Class.Part) Class.Parts {
    const eql = std.mem.eql;
    if (name.len == 0) return .initMany(&parts);
    if (eql(u8, name, "block")) return .initMany(&.{ parts[0], parts[2] });
    if (eql(u8, name, "inline")) return .initMany(&.{ parts[3], parts[1] });
    const side = sideOf(name) orelse return .empty;
    return .initOne(parts[@backingInt(side)]);
}

/// What a class says of lines, null where it says nothing: where a
/// paragraph puts each of its lines, which `Ui.openParagraph` takes in its
/// look, and where an element inside a paragraph stands on its line, which
/// `Ui.alignInline` takes (css-text-3 §text-align-property, css-inline-3
/// §transverse-alignment).
pub const Line = struct {
    text_align: ?inline_layout.TextAlign = null,
    vertical_align: ?inline_layout.VerticalAlign = null,
    /// Which way the texts inside read, which `Ui.styleDirection` takes:
    /// CSS's `direction` (css-writing-modes-4 §2.1).
    direction: ?text.bidi.Direction = null,
    /// What a paragraph's look takes as its `unicode_bidi`, and what an
    /// inline box gives `Ui.embedInline`: CSS's `unicode-bidi` (§2.2).
    unicode_bidi: ?text.bidi.UnicodeBidi = null,

    /// The look of a paragraph that this class styles.
    pub fn look(line: Line) inline_layout.Look {
        return .{ .text_align = line.text_align orelse .start, .unicode_bidi = line.unicode_bidi orelse .normal };
    }
};

/// What box a rule asks for, as CSS's `display` names it: the values of
/// `style.Display`, those that `isListItem` names, which make a marker, and
/// `grid`, `grid_lanes` and their inline kin, which zui makes as a box of its
/// default display, or of `inline_flex`, with a grid template (css-display-3
/// §the-display-properties, css-grid-3 §grid-lanes-containers).
pub const Display = enum(u6) {
    flex,
    block,
    flow_root,
    table_cell,
    table_caption,
    @"inline",
    inline_block,
    contents,
    none,
    inline_flex,
    table,
    inline_table,
    ruby,
    ruby_base,
    ruby_text,
    ruby_base_container,
    ruby_text_container,
    table_row_group,
    table_header_group,
    table_footer_group,
    table_row,
    table_column_group,
    table_column,
    /// A block container that is a list item: it makes a `::marker` box
    /// and increments the `list-item` counter (css-display-3 §2.3,
    /// css-lists-3 §3).
    list_item,
    /// The list items whose inside starts a formatting context, that are an
    /// inline box, and that are an atomic inline: `flow-root list-item`,
    /// `inline list-item` and `inline flow-root list-item`.
    flow_root_list_item,
    inline_list_item,
    inline_block_list_item,
    /// `-webkit-box` and `-webkit-inline-box`, which the cascade computes to a
    /// block that clamps its lines or to a flex container
    /// (css-overflow-4 §webkit-line-clamp).
    webkit_box,
    webkit_inline_box,
    grid,
    inline_grid,
    grid_lanes,
    inline_grid_lanes,

    /// The `display` of a box of this display.
    pub fn box(display: Display) style.Display {
        return switch (display) {
            .webkit_box => .flex,
            .webkit_inline_box => .inline_flex,
            .grid, .grid_lanes => .flex,
            .inline_grid, .inline_grid_lanes => .inline_flex,
            .list_item => .block,
            .flow_root_list_item => .flow_root,
            .inline_list_item => .@"inline",
            .inline_block_list_item => .inline_block,
            inline else => |tag| @field(style.Display, @tagName(tag)),
        };
    }

    /// Whether it makes a grid container, block-level or inline, or a
    /// container of `grid-lanes`. The four come last, so that the cascade,
    /// which asks it of every element, pays one compare.
    pub fn isGrid(display: Display) bool {
        return @backingInt(display) >= @backingInt(Display.grid);
    }

    /// Whether it makes a container of `grid-lanes`.
    pub fn isLanes(display: Display) bool {
        return @backingInt(display) >= @backingInt(Display.grid_lanes);
    }

    /// Whether it makes a list item, whatever box that is.
    pub fn isListItem(display: Display) bool {
        return switch (display) {
            .list_item, .flow_root_list_item, .inline_list_item, .inline_block_list_item => true,
            else => false,
        };
    }

    /// Whether it is a table or the columns, rows and groups of one, which
    /// scroll nowhere (css-tables-3 §global-style-overrides).
    pub fn isTableBox(display: Display) bool {
        return @backingInt(display) >= @backingInt(Display.table) and @backingInt(display) <= @backingInt(Display.table_column);
    }

    /// Whether it is a row, a column or a group of either, which take no
    /// `overflow` (css-overflow-3 §overflow-control).
    pub fn isTableTrack(display: Display) bool {
        return @backingInt(display) >= @backingInt(Display.table_row_group) and @backingInt(display) <= @backingInt(Display.table_column);
    }

    /// The display a box of `display` takes once it holds `template`.
    pub fn withGrid(display: Display, template: *const grid.Template) Display {
        const is_lanes = template.lanes != null;
        return switch (display) {
            .flex => if (is_lanes) .grid_lanes else .grid,
            .inline_flex => if (is_lanes) .inline_grid_lanes else .inline_grid,
            else => display,
        };
    }
};

/// The axis that `-webkit-box-orient` lays the children of a `-webkit-box`
/// along.
pub const BoxOrient = enum(u1) { horizontal, vertical };

/// The value of `grid-template-columns` or `grid-template-rows`: its parts,
/// and whether it is `subgrid`, whose parts are then the names of its lines
/// alone (css-grid-2 §subgrid-listing).
pub const Tracks = struct {
    parts: []const grid.TrackPart = &.{},
    is_subgrid: bool = false,
};

/// The value of `grid-auto-flow`.
pub const AutoFlow = struct {
    flow: grid.Flow = .row,
    is_dense: bool = false,
};

/// The value of `justify-items`. An element inside that sets none takes one
/// with `legacy` (css-align-3 §justify-items-property).
pub const JustifyItems = struct {
    alignment: grid.SelfAlignment = .normal,
    is_legacy: bool = false,
};

/// The value of `grid-lanes-direction`.
pub const LanesDirection = struct {
    direction: grid.Lanes.Direction = .normal,
    is_fill_reversed: bool = false,
    is_track_reversed: bool = false,
};

/// The value of `grid-lanes-pack`.
pub const LanesPack = enum(u1) { normal, dense };

/// The value of `fit-tolerance`.
pub const FitTolerance = union(enum) {
    /// The font size of the container.
    normal,
    infinite,
    distance: style.Distance,
};

/// What `overflow-x` or `overflow-y` does along its axis (css-overflow-3
/// §overflow-control).
pub const Overflow = enum(u3) {
    visible,
    clip,
    hidden,
    scroll,
    auto,

    /// Whether it makes its box a scroll container (css-overflow-3 §3.1).
    pub fn isScrolling(overflow: Overflow) bool {
        return @backingInt(overflow) > @backingInt(Overflow.clip);
    }
};

/// The longhands of the properties whose fields of `style.Box` depend on
/// each other, as a rule declares them, null where it declares none. A
/// class composes them into its box once every rule is read, and the
/// run-time cascade takes each as its own property.
///
/// Modelled on `std.Target.Query`.
pub const Longhands = struct {
    display: ?Display = null,
    /// `row-gap` and `column-gap`, which are a flex container's `gap` and
    /// `line_gap` by its direction, and a grid's gutters, each a length and
    /// a share of the container's content box, as css-align-3 §8.1 takes a
    /// percentage.
    row_gap: ?style.paint.AnyDistance = null,
    column_gap: ?style.paint.AnyDistance = null,
    flex_grow: ?f32 = null,
    flex_shrink: ?f32 = null,
    /// The basis and the margins, each with what a percentage of it adds,
    /// as a `calc()` of a length and a percentage computes.
    flex_basis: ?style.Mixed(style.Basis) = null,
    margin_top: ?style.Mixed(style.Length) = null,
    margin_right: ?style.Mixed(style.Length) = null,
    margin_bottom: ?style.Mixed(style.Length) = null,
    margin_left: ?style.Mixed(style.Length) = null,
    /// `min-width` and its kin, with what a percentage adds, which the
    /// cascade takes one by one as it takes the margins.
    min_width: ?style.Mixed(style.Length) = null,
    max_width: ?style.Mixed(style.Length) = null,
    min_height: ?style.Mixed(style.Length) = null,
    max_height: ?style.Mixed(style.Length) = null,
    grid_template_columns: ?Tracks = null,
    grid_template_rows: ?Tracks = null,
    grid_template_areas: ?[]const []const u8 = null,
    grid_auto_columns: ?[]const grid.TrackSize = null,
    grid_auto_rows: ?[]const grid.TrackSize = null,
    grid_auto_flow: ?AutoFlow = null,
    grid_lanes_direction: ?LanesDirection = null,
    grid_lanes_pack: ?LanesPack = null,
    fit_tolerance: ?FitTolerance = null,
    /// The font size that `fit-tolerance: normal` is, which a declaration
    /// that makes a container of `grid-lanes` reads for it.
    lanes_em: ?f32 = null,
    justify_items: ?JustifyItems = null,
    /// What `align-items`, `justify-content` and `align-content` give a
    /// grid container, beside what they give a flex container.
    grid_align_items: ?grid.SelfAlignment = null,
    grid_justify_content: ?grid.ContentAlignment = null,
    grid_align_content: ?grid.ContentAlignment = null,
    grid_column_start: ?grid.Line = null,
    grid_column_end: ?grid.Line = null,
    grid_row_start: ?grid.Line = null,
    grid_row_end: ?grid.Line = null,
    overflow_x: ?Overflow = null,
    overflow_y: ?Overflow = null,
    /// `top`, `right`, `bottom` and `left`, which a positioned element's
    /// edges stand at inside its containing block's.
    inset_top: ?style.Mixed(style.Length) = null,
    inset_right: ?style.Mixed(style.Length) = null,
    inset_bottom: ?style.Mixed(style.Length) = null,
    inset_left: ?style.Mixed(style.Length) = null,
    /// The style and the color of each side of a border, which
    /// `border-style`, `border-color` and `border` set together and
    /// `border-top-style` and the like one by one (css-backgrounds-3
    /// §borders).
    border_top_style: ?style.BorderStyle = null,
    border_right_style: ?style.BorderStyle = null,
    border_bottom_style: ?style.BorderStyle = null,
    border_left_style: ?style.BorderStyle = null,
    /// A side's color, or null in it for the border's own color, which
    /// `border-color` of one color and `border` give every side.
    border_top_color: ??Color = null,
    border_right_color: ??Color = null,
    border_bottom_color: ??Color = null,
    border_left_color: ??Color = null,
    /// The parts of an outline (css-ui-4 §outline-props), which `outline`
    /// sets but its offset.
    outline_width: ?f32 = null,
    outline_style: ?style.BorderStyle = null,
    outline_color: ??Color = null,
    /// Null inside is `inset`.
    outline_offset: ??f32 = null,
    /// The lists of css-backgrounds-3 §backgrounds that make the layers of
    /// `style.Box.backgrounds`: an image for each layer, and the sizes,
    /// places, tiling and boxes that the layers take in turn.
    background_image: ?[]const style.paint.Image = null,
    background_size: ?[]const style.paint.LayerSize = null,
    background_position: ?[]const style.paint.AnyPosition = null,
    background_repeat: ?[]const Repeats = null,
    background_clip: ?[]const style.paint.BoxEdge = null,
    background_origin: ?[]const style.paint.BoxEdge = null,
    /// The parts of css-masking-1's mask that make `style.Box.mask`, whose
    /// first image is the mask.
    mask_image: ?[]const style.paint.Image = null,
    mask_size: ?[]const style.paint.LayerSize = null,
    mask_position: ?[]const style.paint.AnyPosition = null,
    mask_repeat: ?[]const Repeats = null,
    /// The lists of css-masking-1's mask that the background has none of,
    /// and of css-backgrounds-3's background that the mask has none of.
    /// A list of places across or down takes the place of that part of
    /// `background_position` where it is not empty, and
    /// `background-position` empties both, so that the later declaration
    /// wins.
    mask_clip: ?[]const style.paint.BoxEdge = null,
    mask_origin: ?[]const style.paint.BoxEdge = null,
    mask_mode: ?[]const style.paint.MaskMode = null,
    mask_composite: ?[]const style.paint.Composite = null,
    background_attachment: ?[]const style.paint.Attachment = null,
    background_blend_mode: ?[]const style.Blend = null,
    background_position_x: ?[]const style.paint.AnyDistance = null,
    background_position_y: ?[]const style.paint.AnyDistance = null,
    /// The longhands of css-backgrounds-3's `border-image` and of
    /// css-masking-1's `mask-border`, which make the border images of
    /// `style.Box.images`.
    border_image_source: ?style.paint.Image = null,
    border_image_slice: ?Slice = null,
    border_image_width: ?ImageWidths = null,
    border_image_outset: ?ImageWidths = null,
    border_image_repeat: ?ImageRepeats = null,
    mask_border_source: ?style.paint.Image = null,
    mask_border_slice: ?Slice = null,
    mask_border_width: ?ImageWidths = null,
    mask_border_outset: ?ImageWidths = null,
    mask_border_repeat: ?ImageRepeats = null,
    mask_border_mode: ?style.paint.MaskMode = null,
    /// css-images-5's `object-fit`, `object-position`, `object-view-box`,
    /// `image-rendering` and `image-orientation`, which an element that draws
    /// a picture takes. No
    /// field of the box holds them, since `Ui.image` takes its picture's
    /// look apart from its box, so the cascade composes them.
    object_fit: ?pictures.Fit = null,
    object_position: ?style.paint.AnyPosition = null,
    object_view_box: ??*const style.Shape = null,
    image_rendering: ?style.paint.Rendering = null,
    /// `clip`, null within for `auto`, which applies to an absolutely
    /// positioned element. No field of the box holds it, so only the
    /// cascade composes it.
    clip: ??*const style.ClipPath = null,
    image_orientation: ?pictures.Store.Turn = null,
    /// compositing-1's `isolation`: `isolate`, or `normal` for `auto`.
    isolation: ?style.Blend = null,
    /// css-borders-4's shape of each corner, and the radii of the corners
    /// that `Box.radius` cannot say, null for each it says: the parts of
    /// `style.paint.Contour`.
    corner_top_left_shape: ?f32 = null,
    corner_top_right_shape: ?f32 = null,
    corner_bottom_right_shape: ?f32 = null,
    corner_bottom_left_shape: ?f32 = null,
    corner_radii: ?[4]style.paint.Contour.AnyRadius = null,
    /// css-borders-4's `border-shape`, null within for `none`.
    border_shape: ??*const style.paint.BorderShape = null,
    /// The longhands of css-text-decor-4's `text-decoration`, and the three
    /// properties of an underline that CSS inherits. No field of the box
    /// holds a decoration, which `Ui.decorateText` declares, so the
    /// cascade composes them. A color that is null is `currentcolor`.
    text_decoration_line: ?style.text_decoration.Lines = null,
    text_decoration_style: ?style.text_decoration.LineStyle = null,
    text_decoration_color: ??Color = null,
    text_decoration_thickness: ?style.text_decoration.Thickness = null,
    text_decoration_inset: ?style.text_decoration.Inset = null,
    text_underline_offset: ?style.text_decoration.Offset = null,
    text_underline_position: ?style.text_decoration.UnderlinePosition = null,
    text_decoration_skip_ink: ?style.text_decoration.SkipInk = null,
    /// The shadows of css-text-decor-3's `text-shadow`, which no field of
    /// the box holds, so the cascade takes them, as it composes a
    /// decoration. A list is empty for `none`, and a shadow's color is null
    /// for `currentcolor`.
    text_shadow: ??[]const TextShadow = null,
    /// The spacing and the case of text, which CSS inherits: css-text-3's
    /// `letter-spacing` (§8.2), `word-spacing` (§8.1), `text-indent`
    /// (§9.1), `tab-size` (§4.2) and `text-transform` (§2.1). No field of
    /// the box holds them, and `style.TextSpacing` holds them whole, so the
    /// cascade composes them, as it composes a decoration.
    letter_spacing: ?style.paint.AnyDistance = null,
    word_spacing: ?style.paint.AnyDistance = null,
    /// css-text-4's `text-autospace` (§8.4) and `text-autospace-size` (§8.5).
    text_autospace: ?text.autospace.Autospace = null,
    text_autospace_size: ?f32 = null,
    /// css-text-3's `hanging-punctuation` (§8.2).
    hanging_punctuation: ?style.text_spacing.Hanging = null,
    /// css-text-5's `text-fit` (§1.1).
    text_fit: ?style.text_spacing.Fit = null,
    /// css-inline-3's `dominant-baseline` (§4.1).
    dominant_baseline: ?text.Baseline = null,
    ruby_position: ?style.text_spacing.Ruby.Position = null,
    ruby_align: ?style.text_spacing.Ruby.Align = null,
    ruby_overhang: ?style.text_spacing.Ruby.Overhang = null,
    /// css-writing-modes-4's `writing-mode` (§3.2), `text-orientation` (§5.1)
    /// and `text-combine-upright` (§9.1).
    writing_mode: ?style.WritingMode = null,
    text_orientation: ?style.writing_mode.TextOrientation = null,
    text_combine_upright: ?style.writing_mode.TextCombine = null,
    text_indent: ?style.text_spacing.Indent = null,
    tab_size: ?style.text_spacing.TabSize = null,
    text_transform: ?style.text_spacing.Transform = null,
    /// The family of a font, css-fonts-4's `font-family` (§2.1), which the
    /// cascade keeps beside the spacing, since no field of the box holds it
    /// either.
    font_family: ?text.Family = null,
    /// The rest of a font that no field of the box holds, as `fonts.zig`
    /// reads them: css-fonts-4's `font-style` (§2.3), `font-width` (§2.4),
    /// css-fonts-5's `font-size-adjust` (§3.4),
    /// `font-feature-settings` (§7.1), `font-variation-settings` (§8.2), the
    /// `font-variant-*` properties (§6), `font-kerning` (§6.5) and
    /// `font-synthesis` (§2.8), among the variant properties
    /// `font-variant-alternates` (§6.8) and `font-variant-emoji` (§9.3),
    /// `font-palette` (§9.1), and
    /// `font-language-override`.
    font_style: ?fonts.Slant = null,
    font_stretch: ?text.Stretch = null,
    font_size_adjust: ?text.SizeAdjust = null,
    font_palette: ?text.Palette = null,
    font_feature_settings: ?fonts.Settings = null,
    font_variation_settings: ?fonts.Variations = null,
    font_variant_ligatures: ?fonts.Ligatures = null,
    font_variant_caps: ?text.Features.Caps = null,
    font_variant_numeric: ?fonts.Numeric = null,
    font_variant_east_asian: ?fonts.EastAsian = null,
    font_variant_position: ?text.Features.Position = null,
    font_kerning: ?text.Features.Kerning = null,
    font_synthesis_weight: ?fonts.Synthesis = null,
    font_synthesis_style: ?fonts.Synthesis = null,
    font_synthesis_small_caps: ?fonts.Synthesis = null,
    font_synthesis_position: ?fonts.Synthesis = null,
    font_variant_alternates: ?fonts.Alternates = null,
    font_variant_emoji: ?text.Features.Emoji = null,
    font_language_override: ?text.LanguageSystem = null,
    /// The edges of a text's block, which the cascade keeps with the
    /// spacing: css-inline-3's `text-box-trim` (§5.3) and `text-box-edge`
    /// (§5.2).
    text_box_trim: ?style.text_spacing.TextBox.Trim = null,
    text_box_edge: ?style.text_spacing.TextBox.Edge = null,
    /// How text wraps, which no field of the box holds either: css-text-4's
    /// `white-space-collapse`, `text-wrap-mode` and `text-wrap-style`,
    /// css-text-3's `overflow-wrap`, `word-break`, `line-break`, `hyphens`,
    /// `text-align-last` and `text-justify`, and css-overflow's `text-overflow`
    /// and `line-clamp`, which `max-lines` and `-webkit-line-clamp` set too, and
    /// `-webkit-box-orient`, which says whether the latter applies. The
    /// cascade keeps them in `css.cascade.Style.Wrapping`.
    white_space_collapse: ?text_wrap.Collapse = null,
    text_wrap_mode: ?text_wrap.Mode = null,
    text_wrap_style: ?text_wrap.Style = null,
    overflow_wrap: ?text_wrap.OverflowWrap = null,
    word_break: ?text_wrap.WordBreak = null,
    line_break: ?text_wrap.LineBreak = null,
    hyphens: ?text_wrap.Hyphens = null,
    text_align_last: ?text_wrap.AlignLast = null,
    text_justify: ?text_wrap.Justify = null,
    text_overflow: ?text_wrap.Overflow = null,
    text_overflow_strings: ?*const text_wrap.text_overflow.Sides = null,
    line_clamp: ?text_wrap.Clamp = null,
    block_ellipsis: ?*const text_wrap.text_overflow.Side = null,
    continues: ?text_wrap.Continue = null,
    white_space_trim: ?text.white_space_trim.Trim = null,
    wrap_inside: ?text_wrap.Inside = null,
    text_emphasis_style: ?*const text.emphasis.Mark = null,
    text_emphasis_color: ?EmphasisTint = null,
    text_emphasis_position: ?text.emphasis.Position = null,
    text_emphasis_skip: ?text.emphasis.Skip = null,
    text_fill_color: ?EmphasisTint = null,
    box_orient: ?BoxOrient = null,
    /// The individual transforms of css-transforms-2 §individual-transforms,
    /// each null within for `none`, and css-transforms-1's `transform-box`.
    /// No field of the box holds them, so the cascade composes them into
    /// the element's 3D record, where each moves on its own.
    translate: ??style.Translate = null,
    /// A `transform` that takes shares of the element's box, which
    /// `Box.transform` cannot hold.
    sized_transform: ?*const style.SizedTransform = null,
    rotate: ??style.Rotate = null,
    scale: ??style.Scale = null,
    transform_box: ?style.TransformBox = null,
    will_change: ?style.WillChange = null,
    view_transition_name: ?style.WillChange = null,
    zoom: ?f32 = null,
    offset_path: ??*const style.Offset.Path = null,
    offset_distance: ?style.paint.AnyDistance = null,
    offset_rotate: ?style.Offset.Rotation = null,
    offset_anchor: ??style.paint.AnyPosition = null,
    offset_position: ?style.Offset.Start = null,
    /// The properties of css-anchor-position-1, and what `align-self` and
    /// `justify-self` say word for word, which `align_self` and
    /// `justify_self` of the box round. No field of the box holds them, so
    /// the cascade gives them to layout.
    anchor_name: ?[]const []const u8 = null,
    anchor_scope: ?style.anchor.Scope = null,
    position_anchor: ?style.anchor.Default = null,
    position_area: ??style.anchor.Area = null,
    align_anchored: ?style.anchor.Alignment = null,
    justify_anchored: ?style.anchor.Alignment = null,
    position_try_fallbacks: ?[]const style.anchor.Fallback = null,
    position_try_order: ?style.anchor.Order = null,
    position_visibility: ?style.anchor.Visibility = null,
    /// css-display-3's `visibility` (§4), which CSS inherits. No field of
    /// the box holds it, since most elements never set it: the cascade
    /// writes it into the tape's inherited records, as `Ui.styleVisibility`
    /// declares it.
    visibility: ?style.Visibility = null,
    /// css-ui-4's `pointer-events` (§6.2), which CSS inherits, and which the
    /// cascade writes beside the visibility.
    pointer_events: ?style.PointerEvents = null,
    /// css-scrollbars-1's `scrollbar-width` (§2) and `scrollbar-color`
    /// (§3), whose `auto` is the colors with neither set, and
    /// css-overflow-4's `scrollbar-gutter` (§3.1). No field of the box holds
    /// them, since a body asks with `Ui.styleScrollbar`: the cascade writes
    /// the width into the element's clip, keeps the gutter's room in its
    /// padding, and gives the window the colors.
    scrollbar_width: ?scrollbar.Width = null,
    scrollbar_color: ?scrollbar.Colors = null,
    scrollbar_gutter: ?scrollbar.Gutter = null,
    /// `contain-intrinsic-width` and `contain-intrinsic-height`, each null
    /// in it for `none`, which layout reads where `contain` leaves the
    /// content out.
    contain_intrinsic_width: ??f32 = null,
    contain_intrinsic_height: ??f32 = null,
    /// css-overflow-4's `overflow-clip-margin` (§3.2), by side. No field of
    /// the box holds it: the cascade writes it beside the element's clip.
    overflow_clip_margin_top: ?style.ClipMargin.Side = null,
    overflow_clip_margin_right: ?style.ClipMargin.Side = null,
    overflow_clip_margin_bottom: ?style.ClipMargin.Side = null,
    overflow_clip_margin_left: ?style.ClipMargin.Side = null,
    /// How a scroll container scrolls and where it rests: `scroll-behavior`,
    /// `overscroll-behavior` by axis, and css-scroll-snap-1's
    /// `scroll-snap-type`, `scroll-snap-align`, `scroll-snap-stop`,
    /// `scroll-padding` and `scroll-margin`. No field of the box holds them:
    /// the cascade gives them to the window, where a scroll reads them.
    scroll_behavior: ?scrolling.Behavior = null,
    overscroll_behavior_x: ?scrolling.Overscroll = null,
    overscroll_behavior_y: ?scrolling.Overscroll = null,
    scroll_snap_type: ?scrolling.SnapType = null,
    scroll_snap_align: ?scrolling.SnapAlign = null,
    scroll_snap_stop: ?scrolling.snap.Stop = null,
    scroll_padding_top: ?style.Mixed(style.Length) = null,
    scroll_padding_right: ?style.Mixed(style.Length) = null,
    scroll_padding_bottom: ?style.Mixed(style.Length) = null,
    scroll_padding_left: ?style.Mixed(style.Length) = null,
    scroll_margin_top: ?f32 = null,
    scroll_margin_right: ?f32 = null,
    scroll_margin_bottom: ?f32 = null,
    scroll_margin_left: ?f32 = null,
    /// The columns of css-multicol-1 and the breaks of css-break-3 and -4,
    /// which `style.Columns` holds, each named as its field. `column_em` is
    /// the font size that `column-gap: normal` is, which a declaration that
    /// makes a container reads for it.
    column_width: ??f32 = null,
    column_count: ?i32 = null,
    column_em: ?f32 = null,
    column_fill: ?style.columns.Fill = null,
    column_height: ??f32 = null,
    column_wrap: ?style.columns.Wrap = null,
    column_span: ?style.columns.Span = null,
    break_before: ?style.columns.Break = null,
    break_after: ?style.columns.Break = null,
    break_inside: ?style.columns.Inside = null,
    orphans: ??i32 = null,
    widows: ??i32 = null,
    box_decoration_break: ?style.columns.Decoration = null,
    flex_line_count: ?i32 = null,
    /// What the lines beside a float wrap around, as css-shapes-1 has it,
    /// null for `none`. No field of the box holds them alone: the cascade
    /// writes them beside the element's lengths.
    shape_outside: ??*const style.FloatShape.Outside = null,
    shape_margin: ?style.paint.AnyDistance = null,
    shape_image_threshold: ?f32 = null,
    /// The longhands of css-gaps-1, null where the class sets none. Behind a
    /// pointer, as few classes set one.
    gap_rules: ?*const GapRules = null,

    pub const Name = std.meta.FieldEnum(Longhands);

    /// The longhands of a decoration, which no class composes.
    pub const of_decoration = [_]Name{ .text_decoration_line, .text_decoration_style, .text_decoration_color, .text_decoration_thickness, .text_decoration_inset, .text_underline_offset, .text_underline_position, .text_decoration_skip_ink };

    /// The longhands of the spacing and the case of text, which no class
    /// composes.
    pub const of_spacing = [_]Name{
        .letter_spacing,        .word_spacing,          .text_indent,               .tab_size,                .text_transform,
        .font_family,           .font_style,            .font_stretch,              .font_feature_settings,   .font_variant_ligatures,
        .font_variant_caps,     .font_variant_numeric,  .font_variant_east_asian,   .font_variant_position,   .font_kerning,
        .font_synthesis_weight, .font_synthesis_style,  .font_synthesis_small_caps, .font_synthesis_position, .font_variant_alternates,
        .font_variant_emoji,    .white_space_collapse,  .text_wrap_mode,            .text_wrap_style,         .overflow_wrap,
        .word_break,            .line_break,            .hyphens,                   .text_align_last,         .text_justify,
        .text_overflow,         .line_clamp,            .text_box_trim,             .text_box_edge,           .font_language_override,
        .white_space_trim,      .text_overflow_strings, .text_emphasis_style,       .text_emphasis_color,     .text_emphasis_position,
        .text_emphasis_skip,    .text_fill_color,       .text_autospace,            .text_autospace_size,     .font_variation_settings,
        .block_ellipsis,        .continues,             .hanging_punctuation,       .ruby_position,           .ruby_align,
        .wrap_inside,           .box_orient,            .font_size_adjust,          .font_palette,            .ruby_overhang,
        .writing_mode,          .text_orientation,      .text_combine_upright,      .text_fit,                .dominant_baseline,
    };

    /// The longhands of the individual transforms and the motion path,
    /// which no class composes.
    pub const of_motion = [_]Name{ .sized_transform, .translate, .rotate, .scale, .transform_box, .will_change, .view_transition_name, .zoom, .offset_path, .offset_distance, .offset_rotate, .offset_anchor, .offset_position };
    /// The longhands of anchors, which no class composes.
    pub const of_anchors = [_]Name{ .anchor_name, .anchor_scope, .position_anchor, .position_area, .position_try_fallbacks, .position_try_order, .position_visibility };
    /// The longhands that the cascade writes as records of the tape, which
    /// no class composes.
    pub const of_records = [_]Name{ .visibility, .pointer_events, .scrollbar_width, .scrollbar_color, .scrollbar_gutter, .contain_intrinsic_width, .contain_intrinsic_height } ++ of_clip_margin ++ of_float_shape;
    /// The sides of `overflow-clip-margin`.
    pub const of_clip_margin = [_]Name{ .overflow_clip_margin_top, .overflow_clip_margin_right, .overflow_clip_margin_bottom, .overflow_clip_margin_left };
    /// The longhands of the shape that the lines beside a float wrap around.
    pub const of_float_shape = [_]Name{ .shape_outside, .shape_margin, .shape_image_threshold };
    /// The longhands of scrolling, which the cascade gives the window and
    /// no class composes.
    pub const of_scrolling = [_]Name{
        .scroll_behavior,   .overscroll_behavior_x, .overscroll_behavior_y, .scroll_snap_type,      .scroll_snap_align,
        .scroll_snap_stop,  .scroll_padding_top,    .scroll_padding_right,  .scroll_padding_bottom, .scroll_padding_left,
        .scroll_margin_top, .scroll_margin_right,   .scroll_margin_bottom,  .scroll_margin_left,
    };

    /// The longhands of columns and breaks, which no class composes.
    pub const of_columns = [_]Name{
        .column_width, .column_count, .column_em,    .column_fill, .column_span, .column_height,        .column_wrap,
        .break_before, .break_after,  .break_inside, .orphans,     .widows,      .box_decoration_break, .flex_line_count,
    };

    /// The lists of a background past its images, which a class composes
    /// only with an image.
    pub const of_background = [_]Name{ .background_size, .background_position, .background_repeat, .background_clip, .background_origin, .background_attachment, .background_blend_mode, .background_position_x, .background_position_y };

    /// The lists of a mask past its images, which a class composes only
    /// with an image.
    pub const of_mask = [_]Name{ .mask_size, .mask_position, .mask_repeat, .mask_clip, .mask_origin, .mask_mode, .mask_composite };

    /// The longhands of a border image past its source, and of the border
    /// of a mask past its own, which a class composes only with a source.
    pub const of_border_image = [_]Name{ .border_image_slice, .border_image_width, .border_image_outset, .border_image_repeat };
    pub const of_mask_border = [_]Name{ .mask_border_slice, .mask_border_width, .mask_border_outset, .mask_border_repeat, .mask_border_mode };

    /// The longhands of a picture's look, which no class composes.
    pub const of_picture = [_]Name{ .object_fit, .object_position, .object_view_box, .image_rendering, .image_orientation, .clip };

    /// The longhands that a class composes in no field of its box, or only
    /// beside another, which leaves them to the cascade.
    pub const of_cascade = of_decoration ++ of_spacing ++ of_motion ++ of_records ++ of_scrolling ++ of_columns ++ of_anchors ++ of_background ++ of_mask ++ of_border_image ++ of_mask_border ++ of_picture;

    /// The longhands that only a grid container reads.
    pub const of_grid = [_]Name{ .grid_template_columns, .grid_template_rows, .grid_template_areas, .grid_auto_columns, .grid_auto_rows, .grid_auto_flow, .grid_lanes_direction, .grid_lanes_pack, .fit_tolerance, .justify_items };

    /// The grid template these longhands give a grid container, each one
    /// not set at its initial value.
    pub fn template(l: Longhands) grid.Template {
        const flow = l.grid_auto_flow orelse AutoFlow{};
        return .{
            .columns = if (l.grid_template_columns) |tracks| tracks.parts else &.{},
            .rows = if (l.grid_template_rows) |tracks| tracks.parts else &.{},
            .areas = l.grid_template_areas orelse &.{},
            .auto_columns = l.grid_auto_columns orelse &.{grid.TrackSize.auto},
            .auto_rows = l.grid_auto_rows orelse &.{grid.TrackSize.auto},
            .flow = flow.flow,
            .is_dense = flow.is_dense,
            .column_gap = .ofGap(l.column_gap orelse .{}),
            .row_gap = .ofGap(l.row_gap orelse .{}),
            .justify_items = if (l.justify_items) |items| items.alignment else .normal,
            .align_items = l.grid_align_items orelse .normal,
            .justify_content = l.grid_justify_content orelse .normal,
            .align_content = l.grid_align_content orelse .normal,
            .lanes = if (l.display != null and l.display.?.isLanes()) l.lanes() else null,
        };
    }

    /// What these longhands give a container of `grid-lanes` past its
    /// template, each one not set at its initial value.
    noinline fn lanes(l: Longhands) grid.Lanes {
        const direction = l.grid_lanes_direction orelse LanesDirection{};
        return .{
            .direction = direction.direction,
            .is_fill_reversed = direction.is_fill_reversed,
            .is_track_reversed = direction.is_track_reversed,
            .is_dense = l.grid_lanes_pack == .dense,
            .is_tolerance_normal = l.fit_tolerance == null or l.fit_tolerance.? == .normal,
            .tolerance = switch (l.fit_tolerance orelse FitTolerance.normal) {
                .normal => .{ .fixed = l.lanes_em orelse 16 },
                .infinite => .auto,
                .distance => |distance| .of(distance),
            },
        };
    }

    /// The axes a grid container of these templates takes from its parent.
    pub fn subgrid(l: Longhands) grid.Axes {
        return .{
            .columns = if (l.grid_template_columns) |tracks| tracks.is_subgrid else false,
            .rows = if (l.grid_template_rows) |tracks| tracks.is_subgrid else false,
        };
    }
};

/// The lines in the gaps of a container, as css-gaps-1 has them, each null
/// where the class does not set it. `gap_ink` is the text color, which a
/// declaration that draws a line reads for a line of no color.
pub const GapLonghands = struct {
    column_rule_width: ?style.gap_rules.List(f32) = null,
    column_rule_style: ?style.gap_rules.List(style.BorderStyle) = null,
    column_rule_color: ?style.gap_rules.List(?Color) = null,
    column_rule_break: ?style.gap_rules.Break = null,
    column_rule_visibility_items: ?style.gap_rules.Visibility = null,
    column_rule_inset_cap_start: ?style.gap_rules.Inset = null,
    column_rule_inset_cap_end: ?style.gap_rules.Inset = null,
    column_rule_inset_junction_start: ?style.gap_rules.Inset = null,
    column_rule_inset_junction_end: ?style.gap_rules.Inset = null,
    row_rule_width: ?style.gap_rules.List(f32) = null,
    row_rule_style: ?style.gap_rules.List(style.BorderStyle) = null,
    row_rule_color: ?style.gap_rules.List(?Color) = null,
    row_rule_break: ?style.gap_rules.Break = null,
    row_rule_visibility_items: ?style.gap_rules.Visibility = null,
    row_rule_inset_cap_start: ?style.gap_rules.Inset = null,
    row_rule_inset_cap_end: ?style.gap_rules.Inset = null,
    row_rule_inset_junction_start: ?style.gap_rules.Inset = null,
    row_rule_inset_junction_end: ?style.gap_rules.Inset = null,
    rule_overlap: ?style.gap_rules.Overlap = null,
    gap_ink: ?Color = null,

    pub const Name = std.meta.FieldEnum(GapLonghands);
};

/// What a class sets of `GapLonghands`, and the declaration that set each of
/// them last.
pub const GapRules = struct {
    longhands: GapLonghands = .{},
    sources: [@typeInfo(GapLonghands).@"struct".field_names.len]u32 = @splat(0),

    fn set(rules: *GapRules, comptime name: GapLonghands.Name, value: @FieldType(GapLonghands, @tagName(name)), declaration: u32) void {
        @field(rules.longhands, @tagName(name)) = value;
        rules.sources[@backingInt(name)] = declaration;
    }

    /// Sets the longhand `end` of the lines in the gaps of `axes`.
    fn setAxes(rules: *GapRules, axes: GapRule.Axes, comptime end: []const u8, value: anytype, declaration: u32) void {
        inline for (GapRule.Axes.all) |axis| {
            if (axes.holds(axis)) rules.set(@field(GapLonghands.Name, @tagName(axis) ++ "_rule_" ++ end), value, declaration);
        }
    }
};

/// Where the four lines of a border image cut it, top, right, bottom and
/// left, and whether its middle fills, as `border-image-slice` gives them.
pub const Slice = struct {
    sides: [4]style.Distance = @splat(.share(1)),
    /// Which sides are a percentage, of which one of 0 tells nothing.
    shares: std.bit_set.Integer(4) = .full,
    fill: bool = false,

    /// What `mask-border-slice` is where nothing says.
    pub const none: Slice = .{ .sides = @splat(.{}), .shares = .empty };

    /// Whether a motion between `a` and `b` goes through slices of their kind,
    /// and not from one to the other half way.
    pub fn isMovable(a: *const Slice, b: *const Slice) bool {
        return a.fill == b.fill and a.shares == b.shares;
    }

    /// The sum of `a` and `b`, which `isMovable` says are of one kind, each as
    /// often as its weight says. No side is below zero (css-values-4
    /// §combining-range).
    pub fn sum(a: *const Slice, a_weight: f32, b: *const Slice, b_weight: f32) Slice {
        var result = a.*;
        for (&result.sides, a.sides, b.sides) |*side, x, y| side.* = .{
            .px = @max(a_weight * x.px + b_weight * y.px, 0),
            .percent = @max(a_weight * x.percent + b_weight * y.percent, 0),
        };
        return result;
    }
};

/// The four widths of a border image or of its outset, top, right, bottom
/// and left, as `border-image-width` and `border-image-outset` give them.
pub const ImageWidths = [4]style.paint.ImageWidth;

/// How a border image tiles across and down, as `border-image-repeat`
/// gives it.
pub const ImageRepeats = struct {
    x: style.paint.ImageRepeat = .stretch,
    y: style.paint.ImageRepeat = .stretch,
};

/// How a layer tiles across and down, as `background-repeat` gives it.
pub const Repeats = struct {
    x: style.paint.Repeat = .repeat,
    y: style.paint.Repeat = .repeat,
};

/// The lists of css-backgrounds-3 §layering and of css-masking-1 §layering
/// that make the layers of a background or a mask, each but the images
/// empty where no list says.
pub const LayerLists = struct {
    images: []const style.paint.Image,
    sizes: []const style.paint.LayerSize = &.{},
    positions: []const style.paint.AnyPosition = &.{},
    positions_x: []const style.paint.AnyDistance = &.{},
    positions_y: []const style.paint.AnyDistance = &.{},
    repeats: []const Repeats = &.{},
    clips: []const style.paint.BoxEdge = &.{},
    origins: []const style.paint.BoxEdge = &.{},
    attachments: []const style.paint.Attachment = &.{},
    blends: []const style.Blend = &.{},
    modes: []const style.paint.MaskMode = &.{},
    composites: []const style.paint.Composite = &.{},
    /// The box a layer is placed in and paints in where no list says,
    /// which for a mask is the border box.
    origin: style.paint.BoxEdge = .padding_box,
    /// Whether the layers are a mask's, whose layers of `none` each count,
    /// since a composite reads them, unless every layer is one.
    is_mask: bool = false,
};

/// The images of a background that names none, one layer of `none`.
pub const blank_images: []const style.paint.Image = &.{.none};

/// The layers that `lists` make, one for each image, each taking the next
/// of each other list, which repeats as often as the images need, written
/// into `out`, which has room for them. Only the bottom layer of `none`
/// stays, for its clip (`withoutBlankLayers`). A mask of `none` alone has
/// no layers. `placed`, as long as `out`, holds the images that a math
/// function places, which their layers point at.
pub fn layersOf(out: []style.Background, placed: []style.paint.ComposedImage, lists: LayerLists) []style.Background {
    const has_places = lists.positions.len != 0 or lists.positions_x.len != 0 or lists.positions_y.len != 0;
    for (lists.images, out[0..lists.images.len], 0..) |image, *layer, i| {
        const repeat: Repeats = if (lists.repeats.len != 0) lists.repeats[i % lists.repeats.len] else .{};
        layer.* = .{
            .image = image,
            .size = if (lists.sizes.len != 0) lists.sizes[i % lists.sizes.len] else .auto,
            .repeat_x = repeat.x,
            .repeat_y = repeat.y,
            .clip = if (lists.clips.len != 0) lists.clips[i % lists.clips.len] else if (lists.is_mask) lists.origin else .border_box,
            .origin = if (lists.origins.len != 0) lists.origins[i % lists.origins.len] else lists.origin,
            .attachment = if (lists.attachments.len != 0) lists.attachments[i % lists.attachments.len] else .scroll,
            .blend = if (lists.blends.len != 0) lists.blends[i % lists.blends.len] else .normal,
            .mode = if (lists.modes.len != 0) lists.modes[i % lists.modes.len] else .match_source,
            .composite = if (lists.composites.len != 0) lists.composites[i % lists.composites.len] else .add,
        };
        if (has_places) placeLayer(layer, &placed[i], lists, i);
    }
    const made = out[0..lists.images.len];
    if (lists.is_mask) {
        for (made) |layer| {
            if (layer.image != .none) return made;
        }
        return made[0..0];
    }
    return withoutBlankLayers(made);
}

/// Gives `layer`, the one of index `i` that `lists` make, its place, as
/// `Background.placeAt` does.
fn placeLayer(layer: *style.Background, placed: *style.paint.ComposedImage, lists: LayerLists, i: usize) void {
    var position: style.paint.AnyPosition = if (lists.positions.len != 0) lists.positions[i % lists.positions.len] else .top_left;
    if (lists.positions_x.len != 0) position.x = lists.positions_x[i % lists.positions_x.len];
    if (lists.positions_y.len != 0) position.y = lists.positions_y[i % lists.positions_y.len];
    layer.placeAt(placed, position);
}

/// The lists of a background whose images are `images` from the class's
/// longhands `l`.
pub fn backgroundLists(images: []const style.paint.Image, l: Longhands) LayerLists {
    return .{
        .images = images,
        .sizes = l.background_size orelse &.{},
        .positions = l.background_position orelse &.{},
        .positions_x = l.background_position_x orelse &.{},
        .positions_y = l.background_position_y orelse &.{},
        .repeats = l.background_repeat orelse &.{},
        .clips = l.background_clip orelse &.{},
        .origins = l.background_origin orelse &.{},
        .attachments = l.background_attachment orelse &.{},
        .blends = l.background_blend_mode orelse &.{},
    };
}

/// The lists of a mask whose images are `images` from the class's
/// longhands `l`.
pub fn maskLists(images: []const style.paint.Image, l: Longhands) LayerLists {
    return .{
        .images = images,
        .sizes = l.mask_size orelse &.{},
        .positions = l.mask_position orelse &.{},
        .repeats = l.mask_repeat orelse &.{},
        .clips = l.mask_clip orelse &.{},
        .origins = l.mask_origin orelse &.{},
        .modes = l.mask_mode orelse &.{},
        .composites = l.mask_composite orelse &.{},
        .origin = .border_box,
        .is_mask = true,
    };
}

/// The border image of `source` that the longhands of `border-image` or
/// of `mask-border` give, each that is null at its initial value. A border
/// of a mask takes `mode`, whose initial value is `alpha`.
pub fn borderImageOf(source: style.paint.Image, slice: ?Slice, width: ?ImageWidths, outset: ?ImageWidths, repeat: ?ImageRepeats, mode: ?style.paint.MaskMode, is_mask: bool) style.BorderImage {
    // css-masking-1 §the-mask-border: a border of a mask is sliced at none
    // and as wide as its slices where nothing says.
    const cut = slice orelse if (is_mask) Slice.none else Slice{};
    const tiling = repeat orelse ImageRepeats{};
    return .{
        .source = source,
        .slice = cut.sides,
        .slice_shares = cut.shares,
        .fill = cut.fill,
        .width = width orelse if (is_mask) @as(ImageWidths, @splat(.auto)) else @splat(.{ .times = 1 }),
        .outset = outset orelse @splat(.{ .times = 0 }),
        .repeat_x = tiling.x,
        .repeat_y = tiling.y,
        .mode = mode orelse .alpha,
    };
}

/// The corners that `l` gives past `Box.radius`, or null where it gives
/// none.
pub fn contourOf(l: Longhands) ?style.paint.Contour {
    const contour: style.paint.Contour = .{
        .radii = l.corner_radii orelse @splat(.box),
        .shapes = .{
            l.corner_top_left_shape orelse style.paint.Contour.round,
            l.corner_top_right_shape orelse style.paint.Contour.round,
            l.corner_bottom_right_shape orelse style.paint.Contour.round,
            l.corner_bottom_left_shape orelse style.paint.Contour.round,
        },
        .border_shape = l.border_shape orelse null,
    };
    return if (std.meta.eql(contour, style.paint.Contour{})) null else contour;
}

/// `layers` less each layer of `none` that changes nothing, moved to its
/// front: a layer of `none` draws nothing, and only the bottom one counts,
/// since the background color takes its clip (css-backgrounds-3
/// §background-color). That one stays unless it is the only layer left and
/// clips to the border box, where the color goes with no layer, which a
/// `local` one does only in an element that scrolls nothing.
fn withoutBlankLayers(layers: []style.Background) []style.Background {
    if (layers.len == 0) return layers;
    const bottom = layers[layers.len - 1];
    var kept: usize = 0;
    for (layers[0 .. layers.len - 1]) |layer| {
        if (layer.image == .none) continue;
        layers[kept] = layer;
        kept += 1;
    }
    if (bottom.image == .none and kept == 0 and bottom.clip == .border_box and bottom.attachment != .local) return layers[0..0];
    layers[kept] = bottom;
    return layers[0 .. kept + 1];
}

/// The gradient record of `style.Box.gradient` that draws `layers`, when
/// they are one linear gradient of two opaque colors at its ends that fills
/// the border box once.
pub fn simpleGradient(layers: []const style.Background) ?style.Gradient {
    if (layers.len != 1) return null;
    const layer = layers[0];
    const linear = switch (layer.image) {
        .linear => |line| line,
        else => return null,
    };
    if (linear.repeating or linear.stops.len != 2 or linear.to_corner != null or linear.interpolation.space != .srgb) return null;
    if (!std.meta.eql(layer.size, style.paint.LayerSize.auto) or !std.meta.eql(layer.position, style.paint.Position.top_left) or
        layer.repeat_x != .repeat or layer.repeat_y != .repeat or layer.clip != .border_box or layer.origin != .padding_box or
        layer.attachment != .scroll or layer.blend != .normal) return null;
    const first = linear.stops[0];
    const last = linear.stops[1];
    if (first.exact != null or last.exact != null) return null;
    // The record takes the place of the background color, which shows
    // through any other gradient (css-backgrounds-3 §background-color).
    if (first.color.a != 255 or last.color.a != 255) return null;
    if (first.at) |at| if (!std.meta.eql(at, style.Distance{})) return null;
    if (last.at) |at| if (!std.meta.eql(at, style.Distance.share(1))) return null;
    return .{ .angle = linear.angle, .from = first.color, .to = last.color };
}

/// The colors of a border's sides from their longhands, each that is null
/// taking `color`, or null when every side takes `color`.
pub fn sideColors(color: Color, sides: [4]?Color) ?style.BorderColors {
    const each: style.BorderColors = .{ .top = sides[0] orelse color, .right = sides[1] orelse color, .bottom = sides[2] orelse color, .left = sides[3] orelse color };
    if (each.isUniform() and std.meta.eql(each.top, color)) return null;
    return each;
}

/// A flex container's `gap` and `line_gap` from CSS's `row-gap` and
/// `column-gap`: along a row, the gap between two children is the column
/// gap, and the gap between two lines is the row gap.
pub fn gapsOf(direction: style.Direction, row_gap: style.Distance, column_gap: style.Distance) struct { gap: style.Distance, line_gap: style.Distance } {
    return switch (direction) {
        .row => .{ .gap = column_gap, .line_gap = row_gap },
        .column => .{ .gap = row_gap, .line_gap = column_gap },
    };
}

/// How a box clips and scrolls for `overflow-x` and `overflow-y`. One that
/// clips or scrolls on one axis makes `visible` on the other `auto` and
/// `clip` there `hidden`, as css-overflow-3 computes them. A box holds one
/// `clip` for both axes, so of a `clip` beside `visible` the cascade opens the
/// other axis (`Tape.Clip.Edge`), which a class cannot.
pub fn overflowOf(x: Overflow, y: Overflow) struct { clip: bool, scroll: style.Scroll } {
    const scrolls = x.isScrolling() or y.isScrolling();
    const used_x = if (scrolls) computedOverflow(x) else x;
    const used_y = if (scrolls) computedOverflow(y) else y;
    const horizontal = used_x == .scroll or used_x == .auto;
    const vertical = used_y == .scroll or used_y == .auto;
    const scroll: style.Scroll = if (horizontal and vertical) .both else if (horizontal) .horizontal else if (vertical) .vertical else .none;
    return .{ .clip = used_x != .visible or used_y != .visible, .scroll = scroll };
}

/// Whether a box with these overflows keeps css-overflow-4's scrollbar
/// gutter at its inline edges when `scrollbar-gutter` asks for one: when its
/// vertical overflow, once used, is `hidden`, `scroll` or `auto` (§3.1).
pub fn hasGutter(x: Overflow, y: Overflow) bool {
    const used_y = if (x.isScrolling() or y.isScrolling()) computedOverflow(y) else y;
    return used_y.isScrolling();
}

fn computedOverflow(overflow: Overflow) Overflow {
    return switch (overflow) {
        .visible => .auto,
        .clip => .hidden,
        else => overflow,
    };
}

/// The states a rule may style, each the field of `style.Box` that holds
/// its look.
pub const State = enum { hover, active, focus, disabled };

/// A declaration of a class's rule that zui does not map yet.
pub const Unmapped = struct {
    /// Its index in `Sheet.declarations`.
    declaration: u32,
    reason: Reason,

    pub const Reason = enum {
        /// zui maps no field from the property yet.
        property,
        /// zui maps the property, but not this value of it, such as
        /// `max-content`.
        value,
        /// A state's look cannot set the property or this value of it,
        /// since a look runs no layout and keeps what it does not set: a
        /// padding, an opacity, a shadow or a border of another size than
        /// the class's own, or an image taken away.
        look,
        /// zui reads the value, but it needs what only the cascade knows,
        /// such as the root's font size for `rem`, the window for `vw`, or
        /// a custom property another rule sets.
        context,
    };
};

pub const Compiled = struct {
    sheet: Sheet,
    classes: []const Named,
    unmapped: []const Unmapped,
    /// The name of every class, end to end, which `classes` slices.
    names: []const u8,
    /// The side table of math functions that wait for context, each listed
    /// with the reason `context` too, simplified as far as the compiler
    /// could. Their nodes are in `calc_nodes`.
    calcs: []const Calc,
    calc_nodes: []const css_values.Node,
    /// What `compile` allocated for the grid's lists and templates, which
    /// the classes point into. Nothing in the compiler.
    data: std.heap.ArenaAllocator.State = .init,

    pub const Named = struct {
        name: []const u8,
        class: Class,
        /// The longhands it declares of the properties that `class`
        /// composes, for the run-time cascade.
        longhands: Longhands = .{},
        /// The widths of its border as declared, which count for nothing in
        /// `class` on a side whose style is `none`.
        border_widths: ?geometry.Edges = null,
    };

    /// A math function of a class's declaration.
    pub const Calc = struct {
        /// Its declaration's index in `Sheet.declarations`.
        declaration: u32,
        value: css_values.Calc,
    };

    /// The class `name`. A name the sheet does not define is a compile
    /// error.
    pub fn class(comptime compiled: Compiled, comptime name: []const u8) Class {
        const found = comptime compiled.find(name) orelse @compileError("the sheet has no class '." ++ name ++ "'");
        return found;
    }

    /// The class `name` for an element whose direction is `direction`: its
    /// flow-relative properties set the inline sides that the direction
    /// names, the right ones under `rtl` (css-logical-1 §box), where
    /// `class` reads them as under `ltr`. The class for each direction
    /// is a constant folded in the compiler, so a body that knows the
    /// element's direction picks one at no cost:
    /// `if (is_rtl) app.classIn("card", .right_to_left) else app.class("card")`.
    pub fn classIn(comptime compiled: Compiled, comptime name: []const u8, comptime direction: text.bidi.Direction) Class {
        return compiled.classFlowing(name, .{ .is_rtl = direction == .right_to_left });
    }

    /// `classIn` for an element whose writing mode and direction are those
    /// of `flow` (css-writing-modes-4 §6.4).
    pub fn classFlowing(comptime compiled: Compiled, comptime name: []const u8, comptime flow: logical.Flow) Class {
        if (flow == logical.Flow.initial) return compiled.class(name);
        const found = comptime compileIn(compiled.sheet, .{ .flow = flow }).find(name) orelse @compileError("the sheet has no class '." ++ name ++ "'");
        return found;
    }

    fn find(compiled: Compiled, name: []const u8) ?Class {
        for (compiled.classes) |named| {
            if (std.mem.eql(u8, named.name, name)) return named.class;
        }
        return null;
    }

    /// The class `name` with its `@media` rules as conditions: a constant
    /// for each outcome of them, folded in the compiler from the sheet of
    /// a compile-time `sheet`. A name that no rule, inside a condition or
    /// out, defines is a compile error, and so is a class under more than
    /// `Queried.max_conditions` conditions.
    pub fn queried(comptime compiled: Compiled, comptime name: []const u8) Queried {
        comptime {
            const parsed = compiled.sheet;
            const rules = conditionsOf(&parsed, name);
            if (rules.len > Queried.max_conditions) @compileError(std.fmt.comptimePrint("the class '.{s}' is under {d} @media rules, more than {d}", .{ name, rules.len, Queried.max_conditions }));
            var outcomes: [@as(usize, 1) << rules.len]Class = undefined;
            var is_defined = false;
            for (&outcomes, 0..) |*outcome, holds| {
                const found = compileIn(parsed, .{ .rules = rules, .holds = holds }).find(name);
                if (found != null) is_defined = true;
                outcome.* = found orelse .{};
            }
            if (!is_defined) @compileError("the sheet has no class '." ++ name ++ "'");
            var conditions: [rules.len]Queried.Condition = undefined;
            for (&conditions, rules) |*condition, rule| {
                var room: [Queried.max_nodes]query.Node = undefined;
                var nodes: query.parse.Buffer = .{ .items = &room };
                const root = query.parse.media(&parsed, parsed.rules[rule].prelude, &nodes);
                if (nodes.len > room.len) @compileError("a @media rule of the class '." ++ name ++ "' has too long a condition");
                const final_nodes = room[0..nodes.len].*;
                condition.* = .{ .nodes = &final_nodes, .root = root };
            }
            const final_outcomes = outcomes;
            const final_conditions = conditions;
            return .{ .conditions = &final_conditions, .outcomes = &final_outcomes };
        }
    }

    /// Frees what `compile` allocated. The sheet stays its owner's.
    pub fn deinit(compiled: *Compiled, gpa: Allocator) void {
        gpa.free(compiled.classes);
        gpa.free(compiled.unmapped);
        gpa.free(compiled.names);
        gpa.free(compiled.calcs);
        gpa.free(compiled.calc_nodes);
        compiled.data.promote(gpa).deinit();
        compiled.* = undefined;
    }
};

/// A class whose `@media` rules are conditions beside it, with a constant
/// for each outcome of them, which `Compiled.queried` folds in the
/// compiler.
pub const Queried = struct {
    conditions: []const Condition,
    /// The class of each outcome: bit `i` of an outcome's index says
    /// whether condition `i` holds.
    outcomes: []const Class,

    /// The most conditions one class is under, which make 16 outcomes.
    pub const max_conditions = 4;
    /// The most nodes one condition parses into.
    const max_nodes = 64;

    /// The media query list of one `@media` rule.
    pub const Condition = struct {
        nodes: []const query.Node,
        root: u32,
    };

    /// The class of the outcome that holds for a window that is
    /// `environment`. A body picks with `query.pick` instead, which runs
    /// it again when its window crosses one of the conditions.
    pub fn pick(queried_class: Queried, environment: query.Environment) Class {
        var index: usize = 0;
        for (queried_class.conditions, 0..) |condition, i| {
            if (query.evaluate.media(condition.nodes, condition.root, environment)) index |= @as(usize, 1) << @intCast(i);
        }
        return queried_class.outcomes[index];
    }
};

/// The `@media` rules that the rules of class `name` sit in, or that sit in
/// a rule of the class, in the sheet's order.
fn conditionsOf(parsed: *const Sheet, name: []const u8) []const u32 {
    var found: []const u32 = &.{};
    var open: []const u32 = &.{};
    for (parsed.rules, 0..) |r, i| {
        const index: u32 = @intCast(i);
        while (open.len > 0 and parsed.rules[open[open.len - 1]].end <= index) open = open[0 .. open.len - 1];
        if (r.kind == .style and namesClass(parsed, r, name)) {
            // The conditions around the class's rule, and those inside it.
            for (open) |around| {
                if (parsed.rules[around].kind == .at and std.mem.findScalar(u32, found, around) == null) found = found ++ .{around};
            }
            for (index + 1..r.end) |inside| {
                const rule = parsed.rules[inside];
                if (rule.kind == .at and rule.at == .media and std.mem.findScalar(u32, found, @intCast(inside)) == null) found = found ++ .{@as(u32, @intCast(inside))};
            }
        }
        if (r.kind == .at and r.at == .media) open = open ++ .{index};
    }
    var sorted = found[0..found.len].*;
    std.mem.sort(u32, &sorted, {}, std.sort.asc(u32));
    const final = sorted;
    return &final;
}

/// Whether a selector of the style rule `r` is the class `name`, alone or
/// with a state.
fn namesClass(parsed: *const Sheet, r: Sheet.Rule, name: []const u8) bool {
    var parts = r.selectors.start;
    while (parts < r.selectors.end) {
        const complex = parsed.selectors[parts].complex;
        if (classSelector(parsed, parts + 1, complex.end)) |target| {
            var buffer: [256]u8 = undefined;
            const len = decode(target.name.slice(parsed.source), &buffer);
            if (std.mem.eql(u8, buffer[0..len], name)) return true;
        }
        parts = complex.end;
    }
    return false;
}

/// Which `@media` rules a walk over a sheet reads as holding: none, as a
/// sheet's classes compile, or those that one outcome of a class's
/// conditions says hold.
const Outcome = struct {
    /// The `@media` rules it decides, by index into the sheet's rules.
    rules: []const u32 = &.{},
    /// Bit `i` says whether `rules[i]` holds.
    holds: usize = 0,
    /// Whether every `@media` rule holds, which `Bounds` sizes room by.
    is_all: bool = false,
    /// The flow of the element the class is for, which the sides of its
    /// flow-relative properties follow.
    flow: logical.Flow = .initial,

    fn isHeld(outcome: Outcome, rule: u32) bool {
        if (outcome.is_all) return true;
        const at = std.mem.findScalar(u32, outcome.rules, rule) orelse return false;
        return (outcome.holds >> @intCast(at)) & 1 != 0;
    }
};

/// Parses `source` and compiles its classes, in the compiler. Text that is
/// not valid CSS is a compile error that names the line and the column.
pub fn sheet(comptime source: [:0]const u8) Compiled {
    return comptime compileIn(Sheet.parseComptime(source), .{});
}

/// Parses `source` and compiles its classes, in the compiler, as `sheet`
/// does, but with the error recovery of CSS Syntax Level 3, for a sheet
/// the program's author did not write, such as a theme taken from
/// elsewhere. No error fails the build: an error drops the declaration or
/// the rule that CSS drops for it, and the result's `sheet.errors` lists
/// each one, which `sheet.diagnose()` formats, for the program to log, to
/// test, or to refuse with `@compileError`. A declaration that parsed and
/// that zui does not map is in `unmapped`, as `sheet` lists it.
pub fn sheetRecovering(comptime source: [:0]const u8) Compiled {
    return comptime compileIn(Sheet.parseComptimeClosed(source), .{});
}

/// Compiles the classes of `parsed_sheet` in the compiler, with the
/// `@media` rules that `outcome` says hold read as if their rules stood in
/// their place.
fn compileIn(comptime parsed_sheet: Sheet, comptime outcome: Outcome) Compiled {
    comptime {
        const parsed = parsed_sheet;
        @setEvalBranchQuota(200_000 + 100_000 * parsed.declarations.len);
        const bounds: Bounds = .of(&parsed);
        var calc_room = bounds.calc_nodes;
        while (true) {
            var entries: [bounds.classes]Entry = undefined;
            var names: [bounds.name_bytes]u8 = undefined;
            var unmapped: [bounds.unmapped]Unmapped = undefined;
            var pending: [bounds.unmapped]Pending = undefined;
            var customs: [bounds.customs]Custom = undefined;
            var seen: [bounds.customs]css_values.Custom = undefined;
            var memo: [bounds.customs]css_values.Substitution.Memo = undefined;
            var substituted: [max_substituted]Token = undefined;
            var calcs: [bounds.unmapped]Compiled.Calc = undefined;
            var calc_nodes: [calc_room]css_values.Node = undefined;
            var builder: Builder = .{
                .sheet = &parsed,
                .entries = &entries,
                .names = &names,
                .unmapped = &unmapped,
                .pending = &pending,
                .customs = &customs,
                .seen = &seen,
                .memo = &memo,
                .substituted = &substituted,
                .calcs = &calcs,
                .calc_nodes = &calc_nodes,
                .outcome = outcome,
            };
            builder.run();
            if (builder.calc_nodes_len > calc_room) {
                calc_room = builder.calc_nodes_len;
                continue;
            }
            const final_names = names[0..builder.names_len].*;
            var classes: [builder.len]Compiled.Named = undefined;
            for (&classes, entries[0..builder.len]) |*named, entry| {
                named.* = .{ .name = final_names[entry.name_start..][0..entry.name_len], .class = entry.class, .longhands = entry.longhands, .border_widths = entry.border_widths };
            }
            const final_classes = classes;
            const final_unmapped = unmapped[0..builder.unmapped_len].*;
            const final_calcs = calcs[0..builder.calcs_len].*;
            const final_nodes = calc_nodes[0..builder.calc_nodes_len].*;
            return .{
                .sheet = parsed,
                .classes = &final_classes,
                .unmapped = &final_unmapped,
                .names = &final_names,
                .calcs = &final_calcs,
                .calc_nodes = &final_nodes,
            };
        }
    }
}

/// Compiles the classes of `parsed`, a sheet that `Sheet.parse` read at
/// run time, into what `sheet` makes of the same text in the compiler, so
/// that a tool or a test can read what a sheet asks for that zui does not
/// draw. The result holds slices of `parsed`, which must outlive it, and
/// `Compiled.deinit` frees it.
pub fn compile(gpa: Allocator, parsed: *const Sheet) Allocator.Error!Compiled {
    return compileFlowing(gpa, parsed, .initial);
}

/// `compile` for elements whose writing mode and direction are those of `flow`,
/// as `Compiled.classFlowing` reads a class.
pub fn compileFlowing(gpa: Allocator, parsed: *const Sheet, flow: logical.Flow) Allocator.Error!Compiled {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    return compileUsing(gpa, arena_state.allocator(), parsed, flow);
}

/// Compiles as `compileFlowing` does with `arena` for what it needs only while
/// it works, whose room a caller that compiles often can keep.
pub fn compileUsing(gpa: Allocator, arena: Allocator, parsed: *const Sheet, flow: logical.Flow) Allocator.Error!Compiled {
    var data: std.heap.ArenaAllocator = .init(gpa);
    errdefer data.deinit();
    const bounds: Bounds = .of(parsed);
    var builder: Builder = try .init(arena, parsed, bounds, bounds.calc_nodes);
    builder.data = data.allocator();
    builder.outcome.flow = flow;
    builder.run();
    if (builder.calc_nodes_len > builder.calc_nodes.len) {
        _ = data.reset(.retain_capacity);
        builder = try .init(arena, parsed, bounds, builder.calc_nodes_len);
        builder.data = data.allocator();
        builder.outcome.flow = flow;
        builder.run();
    }
    if (builder.is_out_of_memory) return error.OutOfMemory;

    const final_names = try gpa.dupe(u8, builder.names[0..builder.names_len]);
    errdefer gpa.free(final_names);
    const final_unmapped = try gpa.dupe(Unmapped, builder.unmapped[0..builder.unmapped_len]);
    errdefer gpa.free(final_unmapped);
    const final_calcs = try gpa.dupe(Compiled.Calc, builder.calcs[0..builder.calcs_len]);
    errdefer gpa.free(final_calcs);
    const final_nodes = try gpa.dupe(css_values.Node, builder.calc_nodes[0..builder.calc_nodes_len]);
    errdefer gpa.free(final_nodes);
    const classes = try gpa.alloc(Compiled.Named, builder.len);
    for (classes, builder.entries[0..builder.len]) |*named, entry| {
        named.* = .{ .name = final_names[entry.name_start..][0..entry.name_len], .class = entry.class, .longhands = entry.longhands, .border_widths = entry.border_widths };
    }
    return .{
        .sheet = parsed.*,
        .classes = classes,
        .unmapped = final_unmapped,
        .names = final_names,
        .calcs = final_calcs,
        .calc_nodes = final_nodes,
        .data = data.state,
    };
}

/// Calls `visitor.visit(name, state, declarations)` for each run of
/// declarations of a rule that makes a class: a rule whose selector is a
/// class alone or a class and a state, with `name` the class's name token
/// and `state` null or that state, the declarations that follow a rule
/// nested in it, and a state's rule nested in a class's own as `&:hover`
/// is.
///
/// A rule inside a `@media` rule that `visitor.outcome` says holds counts
/// as one in its place.
fn walk(parsed: *const Sheet, visitor: anytype) void {
    walkRules(parsed, parsed.topLevel(), visitor);
}

fn walkRules(parsed: *const Sheet, rules: Sheet.Children, visitor: anytype) void {
    var it = rules;
    while (it.next()) |index| {
        const r = parsed.rules[index];
        switch (r.kind) {
            .style => {},
            .at => if (r.at == .media and visitor.outcome.isHeld(index)) walkRules(parsed, parsed.children(index), visitor),
            else => {},
        }
        if (r.kind != .style) continue;
        var parts = r.selectors.start;
        while (parts < r.selectors.end) {
            const complex = parsed.selectors[parts].complex;
            if (classSelector(parsed, parts + 1, complex.end)) |target| visitRule(parsed, index, target, visitor);
            parts = complex.end;
        }
    }
}

/// Visits the declarations of the rule at `index`, which styles `target`,
/// and those of the rules inside it that style it too.
fn visitRule(parsed: *const Sheet, index: u32, target: Target, visitor: anytype) void {
    visitor.visit(target.name, target.state, parsed.rules[index].declarations);
    var inside = parsed.children(index);
    while (inside.next()) |child| {
        const r = parsed.rules[child];
        switch (r.kind) {
            .nested_declarations => visitor.visit(target.name, target.state, r.declarations),
            // `&:active` inside `.a:hover` styles both states at once, which
            // no look of zui does.
            .style => if (target.state == null) {
                var parts = r.selectors.start;
                while (parts < r.selectors.end) {
                    const complex = parsed.selectors[parts].complex;
                    if (nestedState(parsed, parts + 1, complex.end)) |state| {
                        visitRule(parsed, child, .{ .name = target.name, .state = state }, visitor);
                    }
                    parts = complex.end;
                }
            },
            // The declarations of a `@media` rule in a class's rule are the
            // class's while it holds (css-nesting-1 §conditionals).
            .at => if (r.at == .media and visitor.outcome.isHeld(child)) visitRule(parsed, child, target, visitor),
            .keyframe => {},
        }
    }
}

/// The state that the parts `start..end` of a nested rule's complex
/// selector style, if they are `&` and a state.
fn nestedState(parsed: *const Sheet, start: u32, end: u32) ?State {
    const parts = parsed.selectors[start..end];
    if (parts.len != 2 or parts[0] != .nesting or parts[1] != .pseudo_class) return null;
    return stateOf(parts[1].pseudo_class.kind);
}

/// A class a selector names, and the state it styles.
const Target = struct { name: Token.Loc, state: ?State };

/// The class that the parts `start..end` of one complex selector name,
/// if they are a class alone or a class and a state.
fn classSelector(parsed: *const Sheet, start: u32, end: u32) ?Target {
    const parts = parsed.selectors[start..end];
    if (parts.len == 0 or parts.len > 2 or parts[0] != .class) return null;
    var state: ?State = null;
    if (parts.len == 2) {
        if (parts[1] != .pseudo_class) return null;
        state = stateOf(parts[1].pseudo_class.kind) orelse return null;
    }
    return .{ .name = parts[0].class, .state = state };
}

/// Whether one of the selectors of the style rule `r` is `:root` alone.
fn namesRoot(parsed: *const Sheet, r: Sheet.Rule) bool {
    var parts = r.selectors.start;
    while (parts < r.selectors.end) {
        const complex = parsed.selectors[parts].complex;
        const body = parsed.selectors[parts + 1 .. complex.end];
        if (body.len == 1 and body[0] == .pseudo_class and body[0].pseudo_class.kind == .root) return true;
        parts = complex.end;
    }
    return false;
}

/// The most room compiling a sheet's classes takes: a class for each run
/// of declarations, with room for its name as long as four bytes for each
/// byte the sheet spells it with, and an unmapped declaration for each
/// declaration of a run. `walk` counts them.
const Bounds = struct {
    sheet: *const Sheet,
    classes: usize = 0,
    name_bytes: usize = 0,
    unmapped: usize = 0,
    /// Every custom property the sheet declares, and those of the runs
    /// once more, which a class records as its own.
    customs: usize = 0,
    /// A guess at the nodes of the math functions that wait for context:
    /// `calc_nodes_guess` for each declaration of a run that holds a
    /// function.
    calc_nodes: usize = 0,
    /// Room for every outcome: the rules of every `@media` rule count.
    outcome: Outcome = .{ .is_all = true },

    const calc_nodes_guess = 16;

    fn of(parsed: *const Sheet) Bounds {
        var bounds: Bounds = .{ .sheet = parsed };
        for (parsed.declarations) |d| {
            if (d.property == .custom) bounds.customs += 1;
        }
        walk(parsed, &bounds);
        return bounds;
    }

    fn visit(bounds: *Bounds, name: Token.Loc, _: ?State, declarations: Sheet.Range) void {
        bounds.classes += 1;
        bounds.name_bytes += 4 * (name.end - name.start);
        bounds.unmapped += declarations.len();
        for (bounds.sheet.declarations[declarations.start..declarations.end]) |d| {
            if (d.property == .custom) bounds.customs += 1;
            for (bounds.sheet.tokens[d.value.start..d.value.end]) |token| {
                if (token.tag != .function) continue;
                bounds.calc_nodes += calc_nodes_guess;
                break;
            }
        }
    }
};

/// A class while the sheet compiles.
const Entry = struct {
    class: Class = .{},
    /// Where its name is in `Builder.names`.
    name_start: u32,
    name_len: u32,
    longhands: Longhands = .{},
    /// The declaration that set each longhand last, which is listed when
    /// the class cannot compose it.
    sources: [longhand_count]u32 = @splat(0),
    /// Whether it set a longhand that only a grid container reads.
    has_grid_longhands: bool = false,
    /// Whether it set a longhand of `Longhands.of_cascade`.
    has_cascade_longhands: bool = false,
    /// `Compiled.Named.border_widths`.
    border_widths: ?geometry.Edges = null,
    /// The parts of its lengths that no field of the box has room for,
    /// which its declarations of a width, a height, the padding and an
    /// aspect ratio set as they come, and `compose` completes from the
    /// longhands and puts behind `style.Box.lengths`.
    lengths: style.Lengths = .{},
};

const longhand_count = @typeInfo(Longhands).@"struct".field_names.len;

/// A declaration of a class's rule, which `Builder.finish` applies once
/// every rule is read.
const Pending = struct { class: u32, state: ?State, declaration: u32 };

/// A custom property the sheet declares, and whose it is.
const Custom = struct { owner: Owner, declaration: u32 };

/// Whose a custom property is: the root's, a class's in a state, or
/// another rule's, which depends on where an element sits.
const Owner = union(enum) {
    root,
    other,
    class: struct { index: u32, state: ?State },
};

/// The tokens a value may hold once its `var()` are substituted. A longer
/// one is invalid, as css-values-5 §long-substitution allows.
const max_substituted = 4096;

/// Compiles the classes of a sheet into room that `Bounds` sized, in the
/// compiler or at run time.
const Builder = struct {
    sheet: *const Sheet,
    entries: []Entry,
    len: usize = 0,
    /// The decoded name of every class, end to end.
    names: []u8,
    names_len: usize = 0,
    /// Each class's name, at the index of its entry. In the compiler, which
    /// has no allocator for it, it stays empty and `find` reads `entries`.
    by_name: std.array_hash_map.String(void) = .empty,
    unmapped: []Unmapped,
    unmapped_len: usize = 0,
    /// The declarations of the classes' rules, in the order `walk` visits
    /// them.
    pending: []Pending,
    pending_len: usize = 0,
    customs: []Custom,
    customs_len: usize = 0,
    /// Where `substitute` lists the custom properties one class sees, and
    /// what their substitution finds.
    seen: []css_values.Custom,
    memo: []css_values.Substitution.Memo,
    /// Where `var()` writes a value it substitutes. At run time the first
    /// value that holds one allocates it.
    substituted: []Token = &.{},
    /// The side table of math functions that wait for context. It writes
    /// nodes while it has room and counts them always, as
    /// `css_values.Table` does, so that a sheet that needs more compiles
    /// again with the room it counted.
    calcs: []Compiled.Calc,
    calcs_len: usize = 0,
    calc_nodes: []css_values.Node,
    calc_nodes_len: usize = 0,
    /// Where `substitute` allocates at run time.
    scratch: Allocator = undefined,
    /// Where `keep` copies the grid's lists and templates at run time. In
    /// the compiler it makes them constants instead.
    data: Allocator = undefined,
    is_out_of_memory: bool = false,
    /// The `@media` rules whose rules count as the class's.
    outcome: Outcome = .{},

    /// A builder whose room `bounds` sized, with room for `calc_room` nodes
    /// in the side table, allocated from `arena`, which frees it.
    fn init(arena: Allocator, parsed: *const Sheet, bounds: Bounds, calc_room: usize) Allocator.Error!Builder {
        var by_name: std.array_hash_map.String(void) = .empty;
        try by_name.ensureTotalCapacity(arena, bounds.classes);
        return .{
            .sheet = parsed,
            .entries = try arena.alloc(Entry, bounds.classes),
            .names = try arena.alloc(u8, bounds.name_bytes),
            .by_name = by_name,
            .unmapped = try arena.alloc(Unmapped, bounds.unmapped),
            .pending = try arena.alloc(Pending, bounds.unmapped),
            .customs = try arena.alloc(Custom, bounds.customs),
            .seen = try arena.alloc(css_values.Custom, bounds.customs),
            .memo = try arena.alloc(css_values.Substitution.Memo, bounds.customs),
            .calcs = try arena.alloc(Compiled.Calc, bounds.unmapped),
            .calc_nodes = try arena.alloc(css_values.Node, calc_room),
            .scratch = arena,
        };
    }

    fn run(b: *Builder) void {
        walk(b.sheet, b);
        b.collectCustom();
        b.finish();
    }

    /// Records the declarations of a class's rule: its custom properties
    /// for `var()`, and the rest for `finish` to apply.
    fn visit(b: *Builder, name: Token.Loc, state: ?State, declarations: Sheet.Range) void {
        const class: u32 = @intCast(b.find(name));
        for (declarations.start..declarations.end) |i| {
            const index: u32 = @intCast(i);
            if (b.sheet.declarations[i].property == .custom) {
                b.addCustom(.{ .class = .{ .index = class, .state = state } }, index);
                continue;
            }
            b.pending[b.pending_len] = .{ .class = class, .state = state, .declaration = index };
            b.pending_len += 1;
        }
    }

    /// The index of the class named at `loc`, added if it is new.
    fn find(b: *Builder, loc: Token.Loc) usize {
        const start = b.names_len;
        // In line, since every class of every rule comes here.
        const len = @call(.always_inline, decode, .{ loc.slice(b.sheet.source), b.names[start..] });
        const name = b.names[start..][0..len];
        if (@inComptime()) {
            for (b.entries[0..b.len], 0..) |entry, i| {
                if (std.mem.eql(u8, b.names[entry.name_start..][0..entry.name_len], name)) return i;
            }
        } else {
            const result = b.by_name.getOrPutAssumeCapacity(name);
            if (result.found_existing) return result.index;
            std.safety.assert(result.index == b.len);
        }
        b.names_len += len;
        b.entries[b.len] = .{ .name_start = @intCast(start), .name_len = @intCast(len) };
        b.len += 1;
        return b.len - 1;
    }

    fn addCustom(b: *Builder, owner: Owner, index: u32) void {
        b.customs[b.customs_len] = .{ .owner = owner, .declaration = index };
        b.customs_len += 1;
    }

    /// Keeps a math function of the declaration at `index` that waits for
    /// context, whose tree is `nodes`, in the side table. It keeps the first
    /// alone, as a value may be read in more than one way.
    fn keepCalc(b: *Builder, index: u32, calc: css_values.Calc, nodes: []const css_values.Node) void {
        if (b.calcs_len != 0 and b.calcs[b.calcs_len - 1].declaration == index) return;
        const start = b.calc_nodes_len;
        if (start + nodes.len <= b.calc_nodes.len) @memcpy(b.calc_nodes[start..][0..nodes.len], nodes);
        b.calc_nodes_len += nodes.len;
        var kept = calc;
        kept.start = @intCast(start);
        b.calcs[b.calcs_len] = .{ .declaration = index, .value = kept };
        b.calcs_len += 1;
    }

    /// Records the custom properties of the rules that `walk` gave no
    /// class: those of a rule at the top whose selectors include `:root`
    /// alone as the root's, and the others as another rule's, which a
    /// class cannot know. The walk has recorded a class's own already.
    fn collectCustom(b: *Builder) void {
        const own = b.customs_len;
        var top = b.sheet.topLevel();
        var next_top = top.next();
        for (b.sheet.rules, 0..) |r, i| {
            const index: u32 = @intCast(i);
            const at_top = next_top == index;
            if (at_top) next_top = top.next();
            if (r.kind != .style and r.kind != .nested_declarations) continue;
            const first = for (r.declarations.start..r.declarations.end) |d| {
                if (b.sheet.declarations[d].property == .custom) break d;
            } else continue;
            // The walk gives a class all of a rule's declarations or none.
            const visited = for (b.customs[0..own]) |custom| {
                if (custom.declaration == first) break true;
            } else false;
            if (visited) continue;
            const owner: Owner = if (at_top and r.kind == .style and namesRoot(b.sheet, r)) .root else .other;
            for (first..r.declarations.end) |d| {
                if (b.sheet.declarations[d].property == .custom) b.addCustom(owner, @intCast(d));
            }
        }
    }

    /// Substitutes each `var()` in a value of the class: with the custom
    /// properties of the sheet's `:root`, those other rules declare, which
    /// make the value wait, and the class's own, of its state last, so that
    /// the later of a name wins.
    fn substitute(b: *Builder, class: usize, state: ?State, range: Sheet.Range) css_values.Substitution.Result {
        if (!@inComptime() and b.substituted.len == 0) b.substituted = b.scratch.alloc(Token, max_substituted) catch {
            b.is_out_of_memory = true;
            return .invalid;
        };
        var len: usize = 0;
        for (0..4) |pass| {
            for (b.customs[0..b.customs_len]) |custom| {
                const included = switch (custom.owner) {
                    .root => pass == 0,
                    .other => pass == 1,
                    .class => |own| if (own.index != class) pass == 1 else if (own.state == null) pass == 2 else own.state == state and pass == 3,
                };
                if (!included) continue;
                const d = b.sheet.declarations[custom.declaration];
                const elsewhere = custom.owner == .other or (custom.owner == .class and custom.owner.class.index != class);
                b.seen[len] = .{ .name = b.sheet.tokenText(d.name), .value = if (elsewhere) null else b.sheet.tokens[d.value.start..d.value.end] };
                len += 1;
            }
        }
        @memset(b.memo[0..len], .{});
        var substitution: css_values.Substitution = .{ .source = b.sheet.source, .properties = b.seen[0..len], .memo = b.memo[0..len], .buffer = b.substituted };
        return substitution.substitute(b.sheet.tokens[range.start..range.end]);
    }

    /// What a declaration that is invalid at computed-value time does. CSS
    /// makes it `unset` (css-variables-1 §invalid-variables): an inherited
    /// property takes its parent's value, which the class gives back with
    /// `Class.inherits`, and any other takes its initial value, which the
    /// class sets over what lies under it. A state's look leaves the field
    /// to the element's look at rest.
    fn unset(b: *Builder, class: usize, state: ?State, mapping: *const properties.Mapping) void {
        @setEvalBranchQuota(20_000);
        const eql = std.mem.eql;
        if (logical.physicalOf(mapping.property)) |physical| return b.unset(class, state, mappingOf(physical));
        if (logical.pairOf(mapping.property)) |pair| {
            b.unset(class, state, mappingOf(pair.start));
            return b.unset(class, state, mappingOf(pair.end));
        }
        const entry = &b.entries[class];
        const box = &entry.class.box;
        if (state) |s| {
            const look = lookOf(box, s);
            for (mapping.fields) |field| {
                if (eql(u8, field, "background")) look.background = null;
                if (eql(u8, field, "gradient")) look.gradient = null;
                if (eql(u8, field, "border")) look.border_color = null;
                if (eql(u8, field, "shadow")) look.shadow_color = null;
                if (eql(u8, field, "color")) look.color = null;
            }
            return;
        }
        const parts = partsOf(mapping.property);
        entry.class.parts.setUnion(parts);
        // A composed field takes its value from the longhands in `finish`.
        for (longhandsOf(mapping.property)) |name| switch (name) {
            inline else => |tag| @field(entry.longhands, @tagName(tag)) = initialLonghand(tag),
        };
        if (entry.longhands.gap_rules) |held| if (GapRule.parse(mapping.property)) |rule| {
            var rules = held.*;
            for (rule.longhands()) |name| switch (name) {
                inline else => |tag| @field(rules.longhands, @tagName(tag)) = null,
            };
            entry.longhands.gap_rules = b.keepOne(GapRules, rules) orelse return;
        };
        entry.has_grid_longhands = true;
        entry.has_cascade_longhands = true;
        // The sides of the padding and of a border's widths that the
        // declaration names go to 0, and the rest stay.
        if (std.mem.startsWith(u8, mapping.property, "padding")) {
            box.padding = zeroParts(box.padding orelse .{}, parts, .{ .padding_top, .padding_right, .padding_bottom, .padding_left });
            return;
        }
        if ((std.mem.startsWith(u8, mapping.property, "border-") and std.mem.endsWith(u8, mapping.property, "-width")) or eql(u8, mapping.property, "border-width")) {
            box.border.widths = zeroParts(box.border.widths orelse .{}, parts, .{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width });
            return;
        }
        // The corners that the declaration names go to 0, and the rest stay.
        if (corners.of(mapping.property)) |set| {
            for (set.corners) |corner| setRadius(entry, corner, .box);
            return;
        }
        // zui keeps no field for the initial `currentcolor` of a border,
        // and a side's style or color is a longhand, set above.
        if (eql(u8, mapping.property, "border-color")) {
            box.border.color = null;
            return;
        }
        if (std.mem.startsWith(u8, mapping.property, "border-") and
            (std.mem.endsWith(u8, mapping.property, "-style") or std.mem.endsWith(u8, mapping.property, "-color") or
                sideOf(mapping.property["border-".len..]) != null)) return;
        // A longhand of `vertical-align` leaves what the others set.
        if (alignPartsOf(mapping.property)) |align_parts| return setAlign(entry, .baseline, align_parts);
        for (mapping.fields) |name| switch (mapping.target) {
            .box => inline for (@typeInfo(style.Box).@"struct".field_names, @typeInfo(style.Box).@"struct".field_types) |field, Field| {
                // These are composed from their longhands, and `grid`
                // holds what other properties give a grid container too.
                const is_composed = comptime for ([_][]const u8{ "grid", "grid_column", "grid_row", "inset", "margin", "flex" }) |composed| {
                    if (std.mem.eql(u8, field, composed)) break true;
                } else false;
                if (!is_composed and eql(u8, name, field)) {
                    const slot = &@field(box, field);
                    if (comptime @typeInfo(@TypeOf(slot.*)) == .optional) {
                        slot.* = @field(initial_box, field);
                    } else inline for (@typeInfo(Field).@"struct".field_names) |part| {
                        @field(slot.*, part) = @field(@field(initial_box, field), part);
                    }
                }
            },
            .inherited => inline for (@typeInfo(style.Inherited).@"struct".field_names) |field| {
                if (eql(u8, name, field)) {
                    @field(entry.class.text, field) = null;
                    entry.class.inherits.insert(@field(Class.Inheritable, field));
                }
            },
            .line => inline for (@typeInfo(Line).@"struct".field_names) |field| {
                if (eql(u8, name, field)) {
                    @field(entry.class.line, field) = null;
                    if (comptime std.meta.stringToEnum(Class.Inheritable, field)) |inherited| entry.class.inherits.insert(inherited);
                }
            },
        };
        // A line's properties that do not inherit start at their initial
        // values.
        if (mapping.target == .line) {
            if (eql(u8, mapping.property, "unicode-bidi")) entry.class.line.unicode_bidi = .normal;
        }
    }

    fn skip(b: *Builder, index: u32, reason: Unmapped.Reason) void {
        b.unmapped[b.unmapped_len] = .{ .declaration = index, .reason = reason };
        b.unmapped_len += 1;
    }

    fn declaration(b: *Builder, class: usize, state: ?State, index: u32) void {
        const d = b.sheet.declarations[index];
        const mapping = properties.mapping(d.property) orelse return b.skip(index, .property);
        if (state != null and !mapping.in_look) return b.skip(index, .look);
        var values: Values = .{ .sheet = b.sheet, .index = d.value.start, .end = d.value.end, .builder = b, .declaration = index };
        b.prepare(&values, class, state, mapping.property);
        if (css_values.hasVar(b.sheet.tokens[d.value.start..d.value.end], b.sheet.source)) {
            switch (b.substitute(class, state, d.value)) {
                .tokens => |tokens| {
                    values.tokens = tokens;
                    values.index = 0;
                    values.end = @intCast(tokens.len);
                },
                .invalid => return b.unset(class, state, mapping),
                .context => return b.skip(index, .context),
            }
        }
        const box = &b.entries[class].class.box;
        if (state) |s| {
            if (applyLook(box, lookOf(box, s), mapping.property, &values)) |reason| b.skip(index, reason);
            return;
        }
        if (!b.applyFlowed(class, mapping.property, &values) or !values.isEnd()) {
            const reason = values.reason();
            if (reason == .value) takeBack(&b.entries[class], values.declaration);
            return b.skip(index, reason);
        }
        const property = if (b.outcome.flow == logical.Flow.initial) mapping.property else logical.turned(mapping.property, b.outcome.flow).property;
        b.entries[class].class.parts.setUnion(partsOf(property));
    }

    /// Applies `property` as the flow of the element the class is for reads
    /// it: one that names a side, a corner or a size of the flow sets the one
    /// on screen (css-logical-1 §box).
    fn applyFlowed(b: *Builder, class: usize, property: []const u8, values: *Values) bool {
        if (b.outcome.flow == logical.Flow.initial) return b.apply(class, property, values);
        const turned = logical.turned(property, b.outcome.flow);
        if (!b.apply(class, turned.property, values)) return false;
        if (turned.is_reversed) swapSides(&b.entries[class], turned.property);
        return true;
    }

    /// Gives a value's reader what the class knows: its own font size and
    /// line height for `em` and `lh`, and its color for `currentcolor`, as
    /// far as the property's value may take them (§font-relative-lengths,
    /// css-color-4 §resolving-other-colors), and whether the property
    /// takes a percentage that zui's field has no room for.
    fn prepare(b: *Builder, values: *Values, class: usize, state: ?State, property: []const u8) void {
        const eql = std.mem.eql;
        const entry = &b.entries[class];
        const own = entry.class.text;
        if (!eql(u8, property, "font-size")) if (own.size) |size| {
            const line_height: ?f64 = if (own.line_height) |lh| (if (lh != 0) style.line_height.of(lh, size) else null) else null;
            values.font = .{ .size = size, .line_height = if (eql(u8, property, "line-height")) null else line_height };
        };
        if (!eql(u8, property, "color")) {
            values.current = own.color;
            // A state's text color is its `currentcolor`.
            if (state) |s| {
                if (lookOf(&entry.class.box, s).color) |set| values.current = set orelse values.current;
            }
        }
        // A percentage of these is of a size that only layout knows.
        for ([_][]const u8{ "gap", "row-gap", "column-gap", "font-size" }) |name| {
            if (eql(u8, property, name)) values.percentages = true;
        }
    }

    /// Reads the value of `property` in a state's rule and sets what it maps
    /// to in `look`, a look of the class whose box is `box`. Returns why zui
    /// cannot, having set nothing, or null when it did.
    ///
    /// A look changes colors and a gradient and runs no layout, so a state
    /// colors a shadow or a border only when it is the size of the class's
    /// own, as the sheet has declared it so far.
    fn applyLook(box: *const style.Partial(style.Box), look: *style.Partial(style.Look), property: []const u8, values: *Values) ?Unmapped.Reason {
        const eql = std.mem.eql;
        if (eql(u8, property, "background-color") or eql(u8, property, "border-color") or eql(u8, property, "color")) {
            const color = values.color() orelse return values.reason();
            if (!values.isEnd()) return .value;
            if (eql(u8, property, "background-color")) {
                look.background = color;
            } else if (eql(u8, property, "border-color")) {
                look.border_color = color;
            } else look.color = color;
        } else if (eql(u8, property, "background") or eql(u8, property, "background-image")) {
            switch (values.background() orelse return values.reason()) {
                .color => |color| {
                    if (eql(u8, property, "background-image")) return .value;
                    look.background = color;
                },
                .gradient => |gradient| look.gradient = gradient,
                // A look keeps what it does not set, so it cannot take an
                // image away.
                .none => return .look,
            }
        } else if (eql(u8, property, "box-shadow")) {
            // A look colors the first shadow alone.
            const shadow = switch (values.shadow() orelse return values.reason()) {
                .shadows => |list| if (list.more.len == 0) list.first else return .look,
                .none => return .look,
            };
            const own = (box.shadow orelse return .look) orelse return .look;
            if (box.more_shadows) |more| if (more != null) return .look;
            if (!std.meta.eql(own.offset, shadow.offset) or own.blur != shadow.blur or own.spread != shadow.spread or own.inset != shadow.inset) return .look;
            look.shadow_color = shadow.color;
        } else if (eql(u8, property, "border")) {
            const parts = values.border() orelse return values.reason();
            const widths = box.border.widths orelse return .look;
            if (parts.width) |width| {
                if (!std.meta.eql(widths, geometry.Edges.all(width))) return .look;
            }
            if (parts.styleOr().isNone()) return .look;
            look.border_color = parts.color orelse return .look;
        } else unreachable;
        return null;
    }

    /// Reads the value of `property` and sets what it maps to. Returns
    /// false when zui cannot read the value, having set nothing.
    fn apply(b: *Builder, class: usize, property: []const u8, values: *Values) bool {
        const entry = &b.entries[class];
        const box = &entry.class.box;
        const inherited = &entry.class.text;
        const eql = std.mem.eql;
        if (b.applyLogical(class, property, values)) |done| return done;
        if (std.meta.stringToEnum(Layout, property)) |layout| return applyLayout(entry, layout, values);
        if (b.applyPaint(entry, property, values)) |done| return done;
        if (b.applyImages(entry, property, values)) |done| return done;
        if (eql(u8, property, "padding")) {
            const sides = values.paddings() orelse return false;
            if (!values.isEnd()) return false;
            box.padding = sides.px;
            entry.lengths.padding = sides.share;
            entry.lengths.calculations.padding = sides.calculations;
        } else if (eql(u8, property, "width") or eql(u8, property, "height")) {
            // What a percent adds goes with it, and any other size adds
            // nothing, so that a later size takes away an earlier sum.
            const is_calc_size = values.opens("calc-size(");
            const read = values.boxSize() orelse return false;
            if (eql(u8, property, "width")) {
                box.width = read.length;
                entry.lengths.width = read.offset;
                entry.lengths.calculations.width = read.calculation;
                entry.lengths.is_width_calc_size = is_calc_size;
            } else {
                box.height = read.length;
                entry.lengths.height = read.offset;
                entry.lengths.calculations.height = read.calculation;
                entry.lengths.is_height_calc_size = is_calc_size;
            }
        } else if (eql(u8, property, "background-color")) {
            box.background = values.color() orelse return false;
        } else if (eql(u8, property, "background")) {
            // The shorthand sets the color and the layers both, and resets whichever
            // it does not name. Its layers go to the longhands. A color alone leaves
            // them unset, so that the cascade applies only the color and the
            // gradient.
            const parsed = values.backgroundShorthand() orelse return false;
            box.background = parsed.color;
            box.gradient = @as(?style.Gradient, null);
            box.backgrounds = &.{};
            inline for (.{ "background_image", "background_size", "background_position", "background_repeat", "background_clip", "background_origin", "background_attachment", "background_position_x", "background_position_y" }) |name| {
                @field(entry.longhands, name) = null;
            }
            if (parsed.images.len != 0) {
                const at = values.declaration;
                setLonghand(entry, .background_image, parsed.images, at);
                setLonghand(entry, .background_size, parsed.sizes, at);
                setLonghand(entry, .background_position, parsed.positions, at);
                setLonghand(entry, .background_repeat, parsed.repeats, at);
                setLonghand(entry, .background_clip, parsed.clips, at);
                setLonghand(entry, .background_origin, parsed.origins, at);
                setLonghand(entry, .background_attachment, parsed.attachments, at);
                resetPositionAxes(entry, at);
            }
        } else if (eql(u8, property, "background-image")) {
            setLonghand(entry, .background_image, values.images(true) orelse return false, values.declaration);
        } else if (eql(u8, property, "box-shadow")) {
            switch (values.shadow() orelse return false) {
                .shadows => |list| {
                    box.shadow = @as(?style.Shadow, list.first);
                    // The group outlives the build as its list does: a
                    // constant in the compiler, and in the class's memory
                    // for a sheet read at run time.
                    box.more_shadows = if (list.more.len == 0) @as(?*const style.Shadows, null) else b.keepOne(style.Shadows, .{ .list = list.more }) orelse return false;
                },
                .none => {
                    box.shadow = @as(?style.Shadow, null);
                    box.more_shadows = @as(?*const style.Shadows, null);
                },
            }
        } else if (eql(u8, property, "opacity")) {
            box.opacity = values.fraction() orelse return false;
        } else if (eql(u8, property, "border")) {
            const parts = values.border() orelse return false;
            box.border.widths = .all(parts.widthOr());
            const at = values.declaration;
            if (parts.color) |color| box.border.color = color;
            inline for (.{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color }) |name| setLonghand(entry, name, @as(?Color, null), at);
            const named = parts.styleOr();
            inline for (.{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style }) |name| setLonghand(entry, name, named, at);
        } else if (eql(u8, property, "border-width")) {
            const widths = values.lineWidths() orelse return false;
            if (!values.isEnd()) return false;
            box.border.widths = widths;
        } else if (eql(u8, property, "border-radius")) {
            const radii = values.cornerRadii() orelse return false;
            if (!values.isEnd()) return false;
            for (std.enums.values(Corner), radii) |corner, radius| setRadius(entry, corner, values.keepRadius(radius) orelse return false);
        } else if (std.mem.startsWith(u8, property, "padding-")) {
            var sides: Paddings = .{ .px = box.padding orelse .{}, .share = entry.lengths.padding, .calculations = entry.lengths.calculations.padding };
            if (!values.paddingSides(&sides, property["padding-".len..]) or !values.isEnd()) return false;
            box.padding = sides.px;
            entry.lengths.padding = sides.share;
            entry.lengths.calculations.padding = sides.calculations;
        } else if (std.mem.startsWith(u8, property, "border-") and std.mem.endsWith(u8, property, "-width")) {
            const side = sideOf(property["border-".len .. property.len - "-width".len]).?;
            var widths = box.border.widths orelse geometry.Edges{};
            side.set(&widths, values.lineWidth() orelse return false);
            if (!values.isEnd()) return false;
            box.border.widths = widths;
        } else if (std.mem.startsWith(u8, property, "border-") and sideOf(property["border-".len..]) != null) {
            // A side's shorthand gives what it leaves out what `border`
            // gives it. A color it leaves out is the border's own here, and
            // the cascade, which finds the longhand missing, makes it the
            // initial `currentcolor`.
            const side = sideOf(property["border-".len..]).?;
            const parts = values.border() orelse return false;
            var widths = box.border.widths orelse geometry.Edges{};
            side.set(&widths, parts.widthOr());
            box.border.widths = widths;
            const at = values.declaration;
            const named = parts.styleOr();
            switch (side) {
                inline else => |tag| {
                    setLonghand(entry, @field(Longhands.Name, "border_" ++ @tagName(tag) ++ "_style"), named, at);
                    const color = "border_" ++ @tagName(tag) ++ "_color";
                    if (parts.color != null or @field(entry.longhands, color) != null) setLonghand(entry, @field(Longhands.Name, color), @as(?Color, parts.color), at);
                },
            }
        } else if (eql(u8, property, "text-align") or eql(u8, property, "text-align-all")) {
            // `justify-all` sets the longhand of the last line too, which
            // each other value resets (css-text-3 §6.1).
            const is_all = eql(u8, property, "text-align") and values.isKeyword("justify-all");
            if (is_all) setLonghand(entry, .text_align_last, .justify, values.declaration);
            entry.class.line.text_align = if (is_all) .justify else values.keyword(inline_layout.TextAlign, &.{
                .{ "start", .start }, .{ "left", .left },     .{ "end", .end },
                .{ "right", .right }, .{ "center", .center }, .{ "justify", .justify },
            }) orelse return false;
        } else if (eql(u8, property, "direction")) {
            entry.class.line.direction = values.keyword(text.bidi.Direction, &.{ .{ "ltr", .left_to_right }, .{ "rtl", .right_to_left } }) orelse return false;
        } else if (eql(u8, property, "unicode-bidi")) {
            entry.class.line.unicode_bidi = values.keyword(text.bidi.UnicodeBidi, &.{
                .{ "normal", .normal },               .{ "embed", .embed },                       .{ "isolate", .isolate },
                .{ "bidi-override", .bidi_override }, .{ "isolate-override", .isolate_override }, .{ "plaintext", .plaintext },
            }) orelse return false;
        } else if (eql(u8, property, "vertical-align")) {
            setAlign(entry, values.verticalAlign() orelse return false, Class.all_align_parts);
        } else if (eql(u8, property, "cursor")) {
            box.cursor = values.cursor() orelse return false;
        } else if (eql(u8, property, "color")) {
            // `currentcolor` in `color` is the inherited color.
            inherited.color = if (values.isKeyword("currentcolor")) null else values.color() orelse return false;
        } else if (eql(u8, property, "font-size")) {
            inherited.size = values.fontSize() orelse return false;
        } else if (eql(u8, property, "font-weight")) {
            // `bolder` and `lighter` step from the inherited weight, which
            // the cascade resolves for each element.
            var r = values.fontReader();
            defer {
                values.index = r.index;
                values.context = values.context or r.waits;
            }
            inherited.weight = switch (fonts.readWeight(&r) orelse return false) {
                .weight => |weight| weight,
                .bolder, .lighter => {
                    values.context = true;
                    return false;
                },
            };
        } else if (eql(u8, property, "line-height")) {
            inherited.line_height = if (values.isKeyword("normal")) 0 else values.lineHeight() orelse return false;
        } else if (applySpacing(entry, property, values)) |done| {
            return done;
        } else if (applyMotion(entry, property, values)) |done| {
            return done;
        } else if (applyAnchor(b, entry, property, values)) |done| {
            return done;
        } else if (eql(u8, property, "visibility")) {
            // css-display-3 §4.
            setLonghand(entry, .visibility, values.keyword(style.Visibility, &.{
                .{ "visible", .visible }, .{ "hidden", .hidden }, .{ "collapse", .collapse },
            }) orelse return false, values.declaration);
        } else if (eql(u8, property, "pointer-events")) {
            // css-ui-4 §6.2: outside SVG each of SVG's values is `auto`.
            setLonghand(entry, .pointer_events, values.keyword(style.PointerEvents, &.{
                .{ "auto", .auto },           .{ "none", .none },        .{ "bounding-box", .auto },
                .{ "visiblepainted", .auto }, .{ "visiblefill", .auto }, .{ "visiblestroke", .auto },
                .{ "visible", .auto },        .{ "painted", .auto },     .{ "fill", .auto },
                .{ "stroke", .auto },         .{ "all", .auto },
            }) orelse return false, values.declaration);
        } else if (eql(u8, property, "scrollbar-width")) {
            setLonghand(entry, .scrollbar_width, values.keyword(scrollbar.Width, &.{
                .{ "auto", .auto }, .{ "thin", .thin }, .{ "none", .none },
            }) orelse return false, values.declaration);
        } else if (eql(u8, property, "scrollbar-color")) {
            setLonghand(entry, .scrollbar_color, values.scrollbarColor() orelse return false, values.declaration);
        } else if (eql(u8, property, "scrollbar-gutter")) {
            setLonghand(entry, .scrollbar_gutter, values.scrollbarGutter() orelse return false, values.declaration);
        } else if (std.mem.startsWith(u8, property, "overflow-clip-margin")) {
            const side = values.clipMarginSide() orelse return false;
            inline for (Longhands.of_clip_margin) |name| {
                if (std.mem.findScalar(Longhands.Name, longhandsOf(property), name) != null) setLonghand(entry, name, side, values.declaration);
            }
        } else if (applyFloatShape(entry, property, values)) |done| {
            return done;
        } else if (applyScrolling(entry, property, values)) |done| {
            return done;
        } else if (applyColumns(entry, property, values)) |done| {
            return done;
        } else if (applyGapRules(b, entry, property, values)) |done| {
            return done;
        } else if (eql(u8, property, "font")) {
            // After the rest, so that they do not compare their names with it.
            return applyFontShorthand(entry, values);
        } else return applyAlign(entry, property, values);
        return true;
    }

    /// Reads `property`, a longhand of `vertical-align`, and returns false when
    /// zui cannot read the value.
    fn applyAlign(entry: *Entry, property: []const u8, values: *Values) bool {
        const vertical_align: inline_layout.VerticalAlign = if (std.mem.eql(u8, property, "baseline-shift"))
            values.baselineShift() orelse return false
        else if (std.mem.eql(u8, property, "alignment-baseline"))
            .{ .alignment = values.alignmentBaseline(.longhand) orelse return false }
        else
            .{ .source = values.keyword(inline_layout.VerticalAlign.Source, &.{ .{ "auto", .auto }, .{ "first", .first }, .{ "last", .last } }) orelse return false };
        if (!values.isEnd()) return false;
        setAlign(entry, vertical_align, alignPartsOf(property).?);
        return true;
    }

    /// Reads a property of css-multicol-1 or css-break-3 into the
    /// longhands. Returns null when `property` is none of them, and false
    /// when zui cannot read the value.
    fn applyColumns(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const at = values.declaration;
        const name = std.meta.stringToEnum(Columnar, property) orelse return null;
        const Named = struct { []const u8, style.columns.Break };
        const breaks = [_]Named{
            .{ "auto", .auto },          .{ "avoid", .avoid }, .{ "avoid-column", .avoid }, .{ "avoid-page", .other },
            .{ "avoid-region", .other }, .{ "page", .other },  .{ "left", .other },         .{ "right", .other },
            .{ "recto", .other },        .{ "verso", .other }, .{ "column", .column },      .{ "region", .other },
            .{ "all", .column },
        };
        // css-break-4 §3.1 takes `always` as a break of the nearest kind,
        // which `page-break-before` has only of pages (css-break-3 §3.4).
        const own = breaks ++ [_]Named{.{ "always", .column }};
        const of_page = breaks ++ [_]Named{.{ "always", .other }};
        switch (name) {
            .@"column-width", .@"column-count", .columns => {
                var width: ?f32 = null;
                var count: i32 = 0;
                var autos: u2 = 0;
                const most: u2 = if (name == .columns) 2 else 1;
                var read: u2 = 0;
                while (read < most and !values.isEnd() and !values.isAtDelim('/')) : (read += 1) {
                    if (values.isKeyword("auto")) {
                        autos += 1;
                        continue;
                    }
                    const start = values.index;
                    if (name != .@"column-width" and count == 0) {
                        if (values.positiveInteger()) |found| {
                            count = found;
                            continue;
                        }
                        // The 0 of `columns` is a length.
                        values.index = start;
                    }
                    if (name == .@"column-count" or width != null) return false;
                    width = values.length() orelse return false;
                    if (width.? < 0) return false;
                }
                if (read == 0) return false;
                if (name == .columns) {
                    var height: ?f32 = null;
                    if (values.isDelim('/')) height = values.columnHeight() orelse return false;
                    setLonghand(entry, .column_height, height, at);
                }
                if (!values.isEnd()) return false;
                if (name != .@"column-count") setLonghand(entry, .column_width, width, at);
                if (name != .@"column-width") setLonghand(entry, .column_count, count, at);
                if (width != null or count != 0) setLonghand(entry, .column_em, values.em() orelse return false, at);
            },
            .@"column-fill" => setLonghand(entry, .column_fill, values.keyword(style.columns.Fill, &.{
                .{ "balance", .balance }, .{ "balance-all", .balance }, .{ "auto", .auto },
            }) orelse return false, at),
            .@"column-height" => setLonghand(entry, .column_height, values.columnHeight() orelse return false, at),
            .@"column-wrap" => setLonghand(entry, .column_wrap, values.keyword(style.columns.Wrap, &.{
                .{ "auto", .auto }, .{ "nowrap", .nowrap }, .{ "wrap", .wrap },
            }) orelse return false, at),
            .@"column-span" => setLonghand(entry, .column_span, values.keyword(style.columns.Span, &.{
                .{ "none", .none }, .{ "all", .all },
            }) orelse return false, at),
            .@"break-before" => setLonghand(entry, .break_before, values.keyword(style.columns.Break, &own) orelse return false, at),
            .@"break-after" => setLonghand(entry, .break_after, values.keyword(style.columns.Break, &own) orelse return false, at),
            .@"page-break-before" => setLonghand(entry, .break_before, values.keyword(style.columns.Break, &of_page) orelse return false, at),
            .@"page-break-after" => setLonghand(entry, .break_after, values.keyword(style.columns.Break, &of_page) orelse return false, at),
            .@"break-inside", .@"page-break-inside" => setLonghand(entry, .break_inside, values.keyword(style.columns.Inside, &.{
                .{ "auto", .auto }, .{ "avoid", .avoid }, .{ "avoid-column", .avoid }, .{ "avoid-page", .other }, .{ "avoid-region", .other },
            }) orelse return false, at),
            .orphans, .widows, .@"flex-line-count" => {
                const count = values.positiveInteger() orelse return false;
                switch (name) {
                    .orphans => setLonghand(entry, .orphans, count, at),
                    .widows => setLonghand(entry, .widows, count, at),
                    else => setLonghand(entry, .flex_line_count, count, at),
                }
            },
            .@"box-decoration-break" => setLonghand(entry, .box_decoration_break, values.keyword(style.columns.Decoration, &.{
                .{ "slice", .slice }, .{ "clone", .clone },
            }) orelse return false, at),
        }
        return values.isEnd();
    }

    /// Reads a property of css-gaps-1 into the longhands. Returns null when
    /// `property` is none of them, and false when zui cannot read the value.
    fn applyGapRules(b: *Builder, entry: *Entry, property: []const u8, values: *Values) ?bool {
        const rule = GapRule.parse(property) orelse return null;
        const at = values.declaration;
        var set: GapRules = if (entry.longhands.gap_rules) |held| held.* else .{};
        switch (rule.part) {
            .overlap => set.set(.rule_overlap, values.keyword(style.gap_rules.Overlap, &.{
                .{ "row-over-column", .row_over_column }, .{ "column-over-row", .column_over_row },
            }) orelse return false, at),
            .line => {
                const lines = values.ruleList(b, Values.RuleLine, Values.ruleLine) orelse return false;
                set.setAxes(rule.axes, "width", b.partOf(f32, lines, "width") orelse return false, at);
                set.setAxes(rule.axes, "style", b.partOf(style.BorderStyle, lines, "drawn") orelse return false, at);
                set.setAxes(rule.axes, "color", b.partOf(?Color, lines, "color") orelse return false, at);
            },
            .width => set.setAxes(rule.axes, "width", values.ruleList(b, f32, Values.lineWidth) orelse return false, at),
            .style => set.setAxes(rule.axes, "style", values.ruleList(b, style.BorderStyle, Values.borderStyle) orelse return false, at),
            .color => set.setAxes(rule.axes, "color", values.ruleList(b, ?Color, Values.ruleColor) orelse return false, at),
            .@"break" => set.setAxes(rule.axes, "break", values.keyword(style.gap_rules.Break, &.{
                .{ "none", .none }, .{ "normal", .normal }, .{ "intersection", .intersection },
            }) orelse return false, at),
            .@"visibility-items" => set.setAxes(rule.axes, "visibility_items", values.keyword(style.gap_rules.Visibility, &.{
                .{ "all", .all }, .{ "around", .around }, .{ "between", .between }, .{ "normal", .normal },
            }) orelse return false, at),
            inline .inset, .@"inset-cap", .@"inset-junction" => |part| {
                const first = values.ruleInsets() orelse return false;
                var insets = first ++ first;
                if (part == .inset and values.isDelim('/')) insets[2..4].* = values.ruleInsets() orelse return false;
                inline for (comptime part.ends(), 0..) |end, i| set.setAxes(rule.axes, end, insets[i], at);
            },
            inline .@"inset-start", .@"inset-end", .@"inset-cap-start", .@"inset-cap-end", .@"inset-junction-start", .@"inset-junction-end" => |part| {
                const inset = values.ruleInset() orelse return false;
                inline for (comptime part.ends()) |end| set.setAxes(rule.axes, end, inset, at);
            },
        }
        if (!values.isEnd()) return false;
        // A line of no color takes the element's, which the class may not
        // know. The rest of the declaration counts even so.
        const takes_ink = rule.part == .line or rule.part == .style;
        const ink = if (takes_ink) values.ink() else null;
        if (ink) |color| set.set(.gap_ink, color, at);
        setLonghand(entry, .gap_rules, b.keepOne(GapRules, set) orelse return false, at);
        return !takes_ink or ink != null;
    }

    /// The field `name` of each of `lines`, kept past the build.
    fn partOf(b: *Builder, comptime T: type, lines: style.gap_rules.List(Values.RuleLine), comptime name: []const u8) ?style.gap_rules.List(T) {
        var list: style.gap_rules.List(T) = .{ .leading = &.{} };
        inline for (@typeInfo(style.gap_rules.List(T)).@"struct".field_names) |part| {
            var values: [style.gap_rules.max_len]T = undefined;
            const held = @field(lines, part);
            for (held, values[0..held.len]) |line, *value| value.* = @field(line, name);
            @field(list, part) = b.keep(T, values[0..held.len]) orelse return null;
        }
        return list;
    }

    /// Reads a flow-relative property as the physical property it names
    /// in the initial flow, which the run-time cascade turns to the
    /// element's own (`css.logical`), and a property of `corners`. Returns null when
    /// `property` is none of them, and false when zui cannot read the value.
    fn applyLogical(b: *Builder, class: usize, property: []const u8, values: *Values) ?bool {
        if (logical.physicalOf(property)) |physical| return b.apply(class, physical, values);
        const entry = &b.entries[class];
        if (logical.pairOf(property)) |pair| {
            if (pair.is_one_value) {
                // One value for both sides, read once for each.
                var again = values.*;
                const done = b.apply(class, pair.start, values) and b.apply(class, pair.end, &again);
                values.context = values.context or again.context;
                return done;
            }
            return applyPair(entry, pair, values);
        }
        const set = corners.of(property) orelse return null;
        if (!set.has_shapes) {
            const radii = values.radiiOf(set.corners.len) orelse return false;
            if (!values.isEnd()) return false;
            for (set.corners, radii[0..set.corners.len]) |corner, radius| setRadius(entry, corner, values.keepRadius(radius) orelse return false);
            return true;
        }
        // The radii and the shapes come in either order, and one that is left
        // out goes back to its initial value.
        const at = values.declaration;
        const names = longhandsOf(property);
        const is_shape_first = values.isAtCornerShape();
        if (is_shape_first and !applyCornerShapes(entry, names, values)) return false;
        const has_radii = !values.isEnd();
        const radii = if (has_radii) values.radiiOf(set.corners.len) orelse return false else @as([4]style.paint.Contour.CalculatedRadius, @splat(.{}));
        const has_shapes = is_shape_first or !values.isEnd();
        if (!is_shape_first and has_shapes and !applyCornerShapes(entry, names, values)) return false;
        if (!values.isEnd()) return false;
        for (set.corners, radii[0..set.corners.len]) |corner, radius| setRadius(entry, corner, values.keepRadius(radius) orelse return false);
        if (!has_shapes) for (names) |name| setCornerShape(entry, name, style.paint.Contour.round, at);
        return true;
    }

    /// Reads one to four shapes, at most one for each of `names`, spread over
    /// them as `margin` spreads its sides. Returns false when zui cannot read
    /// them.
    fn applyCornerShapes(entry: *Entry, names: []const Longhands.Name, values: *Values) bool {
        const at = values.declaration;
        var shapes: [4]f32 = undefined;
        var len: usize = 0;
        while (len < names.len and values.isAtCornerShape()) : (len += 1) shapes[len] = values.cornerShape() orelse return false;
        if (len == 0) return false;
        for (names, 0..) |name, i| setCornerShape(entry, name, shapes[if (i < len) i else if (i == 3 and len > 1) 1 else 0], at);
        return true;
    }

    fn setCornerShape(entry: *Entry, name: Longhands.Name, shape: f32, at: u32) void {
        switch (name) {
            inline .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape => |tag| setLonghand(entry, tag, shape, at),
            else => unreachable,
        }
    }

    /// Reads a property of `style/paint.zig` and sets what it maps to or
    /// its longhands: `border-style`, `border-color` and the style and the
    /// color of each side, `outline` and its longhands, the lists of the
    /// background layers past their images, the parts of the mask,
    /// `clip-path`, `mix-blend-mode`, `filter` and `backdrop-filter`.
    /// Returns null when `property` is none of them, and false when zui
    /// cannot read the value, having set nothing.
    fn applyPaint(b: *Builder, entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const box = &entry.class.box;
        const at = values.declaration;
        if (eql(u8, property, "border-style")) {
            var named: [4]style.BorderStyle = undefined;
            var len: usize = 0;
            while (!values.isEnd()) : (len += 1) {
                if (len == named.len) return false;
                named[len] = values.borderStyle() orelse return false;
            }
            if (len == 0) return false;
            // One to four values, as `margin` takes them.
            const right = if (len > 1) named[1] else named[0];
            setLonghand(entry, .border_top_style, named[0], at);
            setLonghand(entry, .border_right_style, right, at);
            setLonghand(entry, .border_bottom_style, if (len > 2) named[2] else named[0], at);
            setLonghand(entry, .border_left_style, if (len > 3) named[3] else right, at);
            return true;
        }
        if (eql(u8, property, "border-color")) {
            var named: [4]Color = undefined;
            var len: usize = 0;
            while (!values.isEnd()) : (len += 1) {
                if (len == named.len) return false;
                named[len] = values.color() orelse return false;
            }
            if (len == 0) return false;
            box.border.color = named[0];
            // One color is the border's own, which every side follows.
            if (len == 1) {
                inline for (.{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color }) |name| setLonghand(entry, name, @as(?Color, null), at);
                return true;
            }
            const right = if (len > 1) named[1] else named[0];
            setLonghand(entry, .border_top_color, named[0], at);
            setLonghand(entry, .border_right_color, right, at);
            setLonghand(entry, .border_bottom_color, if (len > 2) named[2] else named[0], at);
            setLonghand(entry, .border_left_color, if (len > 3) named[3] else right, at);
            return true;
        }
        const sides = .{ "top", "right", "bottom", "left" };
        inline for (sides) |side| {
            if (eql(u8, property, "border-" ++ side ++ "-style")) {
                const named = values.borderStyle() orelse return false;
                if (!values.isEnd()) return false;
                setLonghand(entry, @field(Longhands.Name, "border_" ++ side ++ "_style"), named, at);
                return true;
            }
            if (eql(u8, property, "border-" ++ side ++ "-color")) {
                const color = values.color() orelse return false;
                if (!values.isEnd()) return false;
                setLonghand(entry, @field(Longhands.Name, "border_" ++ side ++ "_color"), @as(?Color, color), at);
                return true;
            }
        }
        inline for (.{ "background", "mask" }) |owner| {
            const is_background = comptime std.mem.eql(u8, owner, "background");
            if (eql(u8, property, owner ++ "-size")) {
                setLonghand(entry, @field(Longhands.Name, owner ++ "_size"), values.list(style.paint.LayerSize, Values.layerSize) orelse return false, at);
                return true;
            }
            if (eql(u8, property, owner ++ "-position")) {
                setLonghand(entry, @field(Longhands.Name, owner ++ "_position"), values.list(style.paint.AnyPosition, if (is_background) Values.layerPosition else Values.anyPosition) orelse return false, at);
                if (is_background) resetPositionAxes(entry, at);
                return true;
            }
            if (eql(u8, property, owner ++ "-repeat")) {
                setLonghand(entry, @field(Longhands.Name, owner ++ "_repeat"), values.list(Repeats, Values.repeats) orelse return false, at);
                return true;
            }
        }
        if (eql(u8, property, "background-clip") or eql(u8, property, "background-origin")) {
            if (eql(u8, property, "background-clip")) {
                setLonghand(entry, .background_clip, values.list(style.paint.BoxEdge, Values.backgroundClip) orelse return false, at);
            } else {
                setLonghand(entry, .background_origin, values.list(style.paint.BoxEdge, Values.boxEdge) orelse return false, at);
            }
            return true;
        }
        if (eql(u8, property, "mask-image")) {
            setLonghand(entry, .mask_image, values.images(true) orelse return false, at);
            return true;
        }
        if (eql(u8, property, "clip-path")) {
            box.clip_path = values.clipPath() orelse return false;
            return true;
        }
        if (eql(u8, property, "outline")) {
            // A shorthand gives what it leaves out its initial value: a
            // medium width, no style, and the color of the text. zui draws
            // one that names a width alone solid, as `border` does.
            const parts = values.lineParts(.outline) orelse return false;
            if (!values.isEnd()) return false;
            const named = if (parts.width != null and parts.width.? == 0) parts.border_style orelse .none else parts.styleOr();
            setLonghand(entry, .outline_width, parts.widthOr(), at);
            setLonghand(entry, .outline_style, named, at);
            setLonghand(entry, .outline_color, parts.color orelse values.current, at);
            return true;
        }
        if (eql(u8, property, "outline-width")) {
            setLonghand(entry, .outline_width, values.lineWidth() orelse return false, at);
            return values.isEnd();
        }
        if (eql(u8, property, "outline-style")) {
            setLonghand(entry, .outline_style, values.lineStyle(.outline) orelse return false, at);
            return values.isEnd();
        }
        if (eql(u8, property, "outline-color")) {
            setLonghand(entry, .outline_color, if (values.isKeyword("auto")) null else values.color() orelse return false, at);
            return values.isEnd();
        }
        if (eql(u8, property, "outline-offset")) {
            const offset: ?f32 = if (values.isKeyword("inset")) null else values.signedLengthOf(values.next() orelse return false) orelse return false;
            setLonghand(entry, .outline_offset, offset, at);
            return values.isEnd();
        }
        if (eql(u8, property, "mix-blend-mode")) {
            // `plus-lighter` is no blend mode of a background layer.
            const blend = values.keyword(style.Blend, &(blend_keywords ++ .{.{ "plus-lighter", .plus_lighter }})) orelse return false;
            box.blend = isolated(blend, entry.longhands.isolation orelse .normal);
            return values.isEnd();
        }
        if (eql(u8, property, "isolation")) {
            const isolation = values.keyword(style.Blend, &.{ .{ "auto", .normal }, .{ "isolate", .isolate } }) orelse return false;
            setLonghand(entry, .isolation, isolation, at);
            const blend = box.blend orelse .normal;
            box.blend = isolated(if (blend == .isolate) .normal else blend, isolation);
            return values.isEnd();
        }
        if (eql(u8, property, "filter") or eql(u8, property, "backdrop-filter")) {
            var read: [16]style.Filter = undefined;
            const functions: []const style.Filter = if (values.isKeyword("none"))
                &.{}
            else
                b.keep(style.Filter, values.filters(&read) orelse return false) orelse return false;
            if (!values.isEnd()) return false;
            if (eql(u8, property, "filter")) box.filter = functions else box.backdrop_filter = functions;
            return true;
        }
        if (applyDecoration(entry, property, values)) |done| return done;
        if (b.applyTextShadow(entry, property, values)) |done| return done;
        if (b.applyTextOverflow(entry, property, values)) |done| return done;
        return b.applyEmphasis(entry, property, values);
    }

    /// Reads `text-shadow`, as css-text-decor-3 §4.1 writes it, into its
    /// longhand: `none`, or a list of shadows apart by commas. Returns null
    /// when `property` is not `text-shadow`, and false when zui cannot read
    /// the value.
    fn applyTextShadow(b: *Builder, entry: *Entry, property: []const u8, values: *Values) ?bool {
        if (!std.mem.eql(u8, property, "text-shadow")) return null;
        const at = values.declaration;
        if (values.isKeyword("none")) {
            if (!values.isEnd()) return false;
            setLonghand(entry, .text_shadow, @as(?[]const TextShadow, &.{}), at);
            return true;
        }
        var read: [16]TextShadow = undefined;
        var len: usize = 0;
        while (true) {
            if (len == read.len) return false;
            read[len] = values.textShadow() orelse return false;
            len += 1;
            if (values.isEnd()) break;
            if (!values.isDelim(',')) return false;
        }
        setLonghand(entry, .text_shadow, @as(?[]const TextShadow, b.keep(TextShadow, read[0..len]) orelse return false), at);
        return true;
    }

    /// Sets the longhands of `line-clamp` to what `read` holds, and returns
    /// false when it runs out of room.
    fn setClamp(b: *Builder, entry: *Entry, read: Values.LineClamp, at: u32) bool {
        setLonghand(entry, .line_clamp, read.clamp, at);
        setLonghand(entry, .block_ellipsis, b.keepOne(text_wrap.text_overflow.Side, read.ellipsis) orelse return false, at);
        setLonghand(entry, .continues, read.continues, at);
        return true;
    }

    /// Reads a property that may name a string a line ends in: `text-overflow`
    /// into the value as a line takes it and the strings of one that names any,
    /// `block-ellipsis`, and the shorthands `line-clamp` and
    /// `-webkit-line-clamp`. Returns null for another property, and false when
    /// zui cannot read the value.
    fn applyTextOverflow(b: *Builder, entry: *Entry, property: []const u8, values: *Values) ?bool {
        const at = values.declaration;
        if (std.mem.eql(u8, property, "line-clamp")) return b.setClamp(entry, values.lineClamp() orelse return false, at);
        if (std.mem.eql(u8, property, "-webkit-line-clamp")) return b.setClamp(entry, values.legacyLineClamp() orelse return false, at);
        if (std.mem.eql(u8, property, "block-ellipsis")) {
            const side = values.blockEllipsis() orelse return false;
            if (!values.isEnd()) return false;
            setLonghand(entry, .block_ellipsis, b.keepOne(text_wrap.text_overflow.Side, side) orelse return false, at);
            return true;
        }
        if (!std.mem.eql(u8, property, "text-overflow")) return null;
        const sides = values.textOverflow() orelse return false;
        const Sides = text_wrap.text_overflow.Sides;
        const left = sides.left.kind;
        const right = sides.right.kind;
        if (left == .string or right == .string) {
            setLonghand(entry, .text_overflow_strings, b.keepOne(Sides, sides) orelse return false, at);
            setLonghand(entry, .text_overflow, .strings, at);
        } else if (left == right) {
            setLonghand(entry, .text_overflow, if (left == .ellipsis) .ellipsis else .clip, at);
        } else {
            setLonghand(entry, .text_overflow, if (left == .ellipsis) .ellipsis_left else .ellipsis_right, at);
        }
        return true;
    }

    /// Reads `text-emphasis` and its longhands, `text-emphasis-position` and
    /// `text-emphasis-skip` (css-text-decor-4 §3) and `-webkit-text-fill-color`
    /// into the longhands. Returns null when `property` is none of them, and
    /// false when zui cannot read the value.
    fn applyEmphasis(b: *Builder, entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "text-emphasis")) {
            var mark: ?text.emphasis.Mark = null;
            var tint: ?EmphasisTint = null;
            while (!values.isEnd()) {
                if (mark == null) if (values.emphasisMark()) |read| {
                    mark = read;
                    continue;
                };
                if (tint != null) return false;
                tint = values.emphasisTint() orelse return false;
            }
            if (mark == null and tint == null) return false;
            setLonghand(entry, .text_emphasis_style, b.keepOne(text.emphasis.Mark, mark orelse .none) orelse return false, at);
            setLonghand(entry, .text_emphasis_color, tint orelse .{}, at);
            return true;
        }
        if (eql(u8, property, "text-emphasis-style")) {
            const mark = values.emphasisMark() orelse return false;
            if (!values.isEnd()) return false;
            setLonghand(entry, .text_emphasis_style, b.keepOne(text.emphasis.Mark, mark) orelse return false, at);
        } else if (eql(u8, property, "text-emphasis-color")) {
            const tint = values.emphasisTint() orelse return false;
            if (!values.isEnd()) return false;
            setLonghand(entry, .text_emphasis_color, tint, at);
        } else if (eql(u8, property, "-webkit-text-fill-color")) {
            const tint = values.emphasisTint() orelse return false;
            if (!values.isEnd()) return false;
            setLonghand(entry, .text_fill_color, tint, at);
        } else if (eql(u8, property, "text-emphasis-position")) {
            const position = values.emphasisPosition() orelse return false;
            if (!values.isEnd()) return false;
            setLonghand(entry, .text_emphasis_position, position, at);
        } else if (eql(u8, property, "text-emphasis-skip")) {
            setLonghand(entry, .text_emphasis_skip, values.emphasisSkip() orelse return false, at);
        } else return null;
        return true;
    }

    /// Reads `text-decoration`, its longhands, and the properties of an
    /// underline, as css-text-decor-4 §2 and §3 write them, into the
    /// longhands. Returns null when `property` is none of them, and false
    /// when zui cannot read the value.
    fn applyDecoration(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "text-decoration")) {
            // Each part at most once, in any order, and what it leaves out
            // at its initial value (css-text-decor-4 §2.4).
            var drawn: ?style.text_decoration.Lines = null;
            var line_style: ?style.text_decoration.LineStyle = null;
            var color: ??Color = null;
            var thickness: ?style.text_decoration.Thickness = null;
            while (!values.isEnd()) {
                if (drawn == null) if (values.decorationLines()) |read| {
                    drawn = read;
                    continue;
                };
                if (line_style == null) if (values.maybeKeyword(style.text_decoration.LineStyle, &decoration_styles)) |read| {
                    line_style = read;
                    continue;
                };
                if (thickness == null and (values.isAtDistance() or values.isAtKeyword("auto") or values.isAtKeyword("from-font"))) {
                    thickness = values.decorationThickness() orelse return false;
                    continue;
                }
                if (color != null) return false;
                color = if (values.isKeyword("currentcolor")) @as(?Color, null) else values.color() orelse return false;
            }
            if (drawn == null and line_style == null and color == null and thickness == null) return false;
            setLonghand(entry, .text_decoration_line, drawn orelse .none, at);
            setLonghand(entry, .text_decoration_style, line_style orelse .solid, at);
            setLonghand(entry, .text_decoration_color, color orelse @as(?Color, null), at);
            setLonghand(entry, .text_decoration_thickness, thickness orelse .auto, at);
            return true;
        }
        if (eql(u8, property, "text-decoration-line")) {
            setLonghand(entry, .text_decoration_line, values.decorationLines() orelse return false, at);
        } else if (eql(u8, property, "text-decoration-style")) {
            setLonghand(entry, .text_decoration_style, values.keyword(style.text_decoration.LineStyle, &decoration_styles) orelse return false, at);
        } else if (eql(u8, property, "text-decoration-color")) {
            setLonghand(entry, .text_decoration_color, if (values.isKeyword("currentcolor")) null else values.color() orelse return false, at);
        } else if (eql(u8, property, "text-decoration-thickness")) {
            setLonghand(entry, .text_decoration_thickness, values.decorationThickness() orelse return false, at);
        } else if (eql(u8, property, "text-decoration-inset")) {
            const inset: style.text_decoration.Inset = if (values.isKeyword("auto")) .auto else inset: {
                const start = values.anyDistance() orelse return false;
                const end = if (values.isEnd()) start else values.anyDistance() orelse return false;
                break :inset .{ .ends = .{ .start = start, .end = end } };
            };
            setLonghand(entry, .text_decoration_inset, inset, at);
        } else if (eql(u8, property, "text-underline-offset")) {
            setLonghand(entry, .text_underline_offset, values.underlineOffset() orelse return false, at);
        } else if (eql(u8, property, "text-underline-position")) {
            setLonghand(entry, .text_underline_position, values.underlinePosition() orelse return false, at);
        } else if (eql(u8, property, "text-decoration-skip-ink")) {
            setLonghand(entry, .text_decoration_skip_ink, values.keyword(style.text_decoration.SkipInk, &.{
                .{ "auto", .auto }, .{ "none", .none }, .{ "all", .all },
            }) orelse return false, at);
        } else return null;
        return values.isEnd();
    }

    /// Reads an individual transform of css-transforms-2
    /// §individual-transforms, `translate`, `rotate` or `scale`,
    /// css-transforms-1's `transform-box`, a property of css-motion-1 or
    /// `will-change` or `zoom`, into the longhands. Returns null when
    /// `property` is none of them, and false when zui cannot read the value.
    fn applyMotion(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "translate")) {
            setLonghand(entry, .translate, if (values.isKeyword("none")) null else values.translate() orelse return false, at);
        } else if (eql(u8, property, "rotate")) {
            setLonghand(entry, .rotate, if (values.isKeyword("none")) null else values.rotate() orelse return false, at);
        } else if (eql(u8, property, "scale")) {
            setLonghand(entry, .scale, if (values.isKeyword("none")) null else values.scale() orelse return false, at);
        } else if (eql(u8, property, "transform-box")) {
            setLonghand(entry, .transform_box, values.keyword(style.TransformBox, &.{
                .{ "content-box", .content_box }, .{ "border-box", .border_box }, .{ "fill-box", .fill_box },
                .{ "stroke-box", .stroke_box },   .{ "view-box", .view_box },
            }) orelse return false, at);
        } else if (eql(u8, property, "will-change")) {
            setLonghand(entry, .will_change, values.willChange() orelse return false, at);
        } else if (eql(u8, property, "view-transition-name")) {
            setLonghand(entry, .view_transition_name, values.transitionName() orelse return false, at);
        } else if (eql(u8, property, "zoom")) {
            setLonghand(entry, .zoom, values.zoom() orelse return false, at);
        } else if (eql(u8, property, "offset")) {
            const motion = values.motion() orelse return false;
            setLonghand(entry, .offset_position, motion.position, at);
            setLonghand(entry, .offset_path, motion.path, at);
            setLonghand(entry, .offset_distance, motion.distance, at);
            setLonghand(entry, .offset_rotate, motion.rotate, at);
            setLonghand(entry, .offset_anchor, motion.anchor, at);
        } else if (eql(u8, property, "offset-path")) {
            setLonghand(entry, .offset_path, if (values.isKeyword("none")) null else values.offsetPath() orelse return false, at);
        } else if (eql(u8, property, "offset-distance")) {
            setLonghand(entry, .offset_distance, values.anyDistance() orelse return false, at);
        } else if (eql(u8, property, "offset-rotate")) {
            setLonghand(entry, .offset_rotate, values.offsetRotate() orelse return false, at);
        } else if (eql(u8, property, "offset-anchor")) {
            setLonghand(entry, .offset_anchor, if (values.isKeyword("auto")) null else values.anyPosition() orelse return false, at);
        } else if (eql(u8, property, "offset-position")) {
            setLonghand(entry, .offset_position, values.offsetPosition() orelse return false, at);
        } else return null;
        return values.isEnd();
    }

    /// Reads a property of css-shapes-1 into the longhands. Returns null when
    /// `property` is none of them, and false when zui cannot read the value.
    fn applyFloatShape(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "shape-outside")) {
            setLonghand(entry, .shape_outside, values.shapeOutside() orelse return false, at);
        } else if (eql(u8, property, "shape-margin")) {
            setLonghand(entry, .shape_margin, values.paddingLength() orelse return false, at);
        } else if (eql(u8, property, "shape-image-threshold")) {
            setLonghand(entry, .shape_image_threshold, values.fraction() orelse return false, at);
        } else return null;
        return values.isEnd();
    }

    /// Reads a property of css-anchor-position-1 into the longhands. Returns
    /// null when `property` is none of them, and false when zui cannot read
    /// the value.
    fn applyAnchor(b: *Builder, entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "anchor-name")) {
            setLonghand(entry, .anchor_name, if (values.isKeyword("none")) &.{} else values.anchorNames(b) orelse return false, at);
        } else if (eql(u8, property, "anchor-scope")) {
            setLonghand(entry, .anchor_scope, if (values.isKeyword("none")) .none else if (values.isKeyword("all")) .all else .{ .names = values.anchorNames(b) orelse return false }, at);
        } else if (eql(u8, property, "position-anchor")) {
            var reader = values.readerAt(values.index);
            setLonghand(entry, .position_anchor, css_anchor.readDefault(&reader) orelse return false, at);
            values.index = @intCast(reader.index);
        } else if (eql(u8, property, "position-area")) {
            if (values.isKeyword("none")) {
                setLonghand(entry, .position_area, @as(?style.anchor.Area, null), at);
            } else {
                var reader = values.readerAt(values.index);
                setLonghand(entry, .position_area, css_anchor.readArea(&reader) orelse return false, at);
                values.index = @intCast(reader.index);
            }
        } else if (eql(u8, property, "position-try-fallbacks")) {
            setLonghand(entry, .position_try_fallbacks, values.fallbacks(b) orelse return false, at);
        } else if (eql(u8, property, "position-try-order")) {
            var reader = values.readerAt(values.index);
            setLonghand(entry, .position_try_order, css_anchor.readOrder(&reader) orelse return false, at);
            values.index = @intCast(reader.index);
        } else if (eql(u8, property, "position-try")) {
            var reader = values.readerAt(values.index);
            const order = css_anchor.readOrder(&reader) orelse .normal;
            values.index = @intCast(reader.index);
            setLonghand(entry, .position_try_order, order, at);
            setLonghand(entry, .position_try_fallbacks, values.fallbacks(b) orelse return false, at);
        } else if (eql(u8, property, "position-visibility")) {
            var reader = values.readerAt(values.index);
            setLonghand(entry, .position_visibility, css_anchor.readVisibility(&reader) orelse return false, at);
            values.index = @intCast(reader.index);
        } else return null;
        return values.isEnd();
    }

    /// Reads a property of scrolling into the longhands: css-overflow-3's
    /// `scroll-behavior`, css-overscroll-behavior-1's `overscroll-behavior`
    /// and its axes, and css-scroll-snap-1's `scroll-snap-type`,
    /// `scroll-snap-align`, `scroll-snap-stop`, `scroll-padding` and
    /// `scroll-margin` with their sides. A flow-relative side reads as the
    /// physical side it names where text runs from left to right and lines
    /// from top to bottom. Returns null when `property` is none of them,
    /// and false when zui cannot read the value.
    fn applyScrolling(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const at = values.declaration;
        const name = std.meta.stringToEnum(Scrolling, property) orelse return null;
        const overscroll = [_]struct { []const u8, scrolling.Overscroll }{ .{ "auto", .auto }, .{ "contain", .contain }, .{ "none", .none }, .{ "chain", .chain } };
        switch (name) {
            .@"scroll-behavior" => setLonghand(entry, .scroll_behavior, values.keyword(scrolling.Behavior, &.{
                .{ "auto", .auto }, .{ "smooth", .smooth },
            }) orelse return false, at),
            .@"overscroll-behavior" => {
                const x = values.keyword(scrolling.Overscroll, &overscroll) orelse return false;
                const y = values.maybeKeyword(scrolling.Overscroll, &overscroll) orelse x;
                setLonghand(entry, .overscroll_behavior_x, x, at);
                setLonghand(entry, .overscroll_behavior_y, y, at);
            },
            .@"overscroll-behavior-x", .@"overscroll-behavior-inline" => setLonghand(entry, .overscroll_behavior_x, values.keyword(scrolling.Overscroll, &overscroll) orelse return false, at),
            .@"overscroll-behavior-y", .@"overscroll-behavior-block" => setLonghand(entry, .overscroll_behavior_y, values.keyword(scrolling.Overscroll, &overscroll) orelse return false, at),
            .@"scroll-snap-type" => setLonghand(entry, .scroll_snap_type, values.scrollSnapType() orelse return false, at),
            .@"scroll-snap-align" => setLonghand(entry, .scroll_snap_align, values.scrollSnapAlign() orelse return false, at),
            .@"scroll-snap-stop" => setLonghand(entry, .scroll_snap_stop, values.keyword(scrolling.snap.Stop, &.{
                .{ "normal", .normal }, .{ "always", .always },
            }) orelse return false, at),
            .@"scroll-padding" => {
                const sides = values.scrollPaddings() orelse return false;
                setLonghand(entry, .scroll_padding_top, sides[0], at);
                setLonghand(entry, .scroll_padding_right, sides[1], at);
                setLonghand(entry, .scroll_padding_bottom, sides[2], at);
                setLonghand(entry, .scroll_padding_left, sides[3], at);
            },
            .@"scroll-padding-block", .@"scroll-padding-inline" => {
                const start = values.scrollPadding() orelse return false;
                const end = if (values.isEnd()) start else values.scrollPadding() orelse return false;
                if (name == .@"scroll-padding-block") {
                    setLonghand(entry, .scroll_padding_top, start, at);
                    setLonghand(entry, .scroll_padding_bottom, end, at);
                } else {
                    setLonghand(entry, .scroll_padding_left, start, at);
                    setLonghand(entry, .scroll_padding_right, end, at);
                }
            },
            .@"scroll-padding-top", .@"scroll-padding-block-start" => setLonghand(entry, .scroll_padding_top, values.scrollPadding() orelse return false, at),
            .@"scroll-padding-right", .@"scroll-padding-inline-end" => setLonghand(entry, .scroll_padding_right, values.scrollPadding() orelse return false, at),
            .@"scroll-padding-bottom", .@"scroll-padding-block-end" => setLonghand(entry, .scroll_padding_bottom, values.scrollPadding() orelse return false, at),
            .@"scroll-padding-left", .@"scroll-padding-inline-start" => setLonghand(entry, .scroll_padding_left, values.scrollPadding() orelse return false, at),
            .@"scroll-margin" => {
                const sides = values.scrollMargins() orelse return false;
                setLonghand(entry, .scroll_margin_top, sides[0], at);
                setLonghand(entry, .scroll_margin_right, sides[1], at);
                setLonghand(entry, .scroll_margin_bottom, sides[2], at);
                setLonghand(entry, .scroll_margin_left, sides[3], at);
            },
            .@"scroll-margin-block", .@"scroll-margin-inline" => {
                const start = values.signedLength() orelse return false;
                const end = if (values.isEnd()) start else values.signedLength() orelse return false;
                if (name == .@"scroll-margin-block") {
                    setLonghand(entry, .scroll_margin_top, start, at);
                    setLonghand(entry, .scroll_margin_bottom, end, at);
                } else {
                    setLonghand(entry, .scroll_margin_left, start, at);
                    setLonghand(entry, .scroll_margin_right, end, at);
                }
            },
            .@"scroll-margin-top", .@"scroll-margin-block-start" => setLonghand(entry, .scroll_margin_top, values.signedLength() orelse return false, at),
            .@"scroll-margin-right", .@"scroll-margin-inline-end" => setLonghand(entry, .scroll_margin_right, values.signedLength() orelse return false, at),
            .@"scroll-margin-bottom", .@"scroll-margin-block-end" => setLonghand(entry, .scroll_margin_bottom, values.signedLength() orelse return false, at),
            .@"scroll-margin-left", .@"scroll-margin-inline-start" => setLonghand(entry, .scroll_margin_left, values.signedLength() orelse return false, at),
        }
        return values.isEnd();
    }

    /// Reads a property of the spacing and the case of text, as css-text-3
    /// writes them, into the longhands: `letter-spacing` (§8.2),
    /// `word-spacing` (§8.1), `text-indent` (§9.1), `tab-size` (§4.2) and
    /// `text-transform` (§2.1), and css-fonts-4's `font-family` (§2.1),
    /// which the cascade keeps with them. Returns null when `property` is
    /// none of them, and false when zui cannot read the value.
    fn applySpacing(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "letter-spacing")) {
            setLonghand(entry, .letter_spacing, if (values.isKeyword("normal")) .{} else values.anyDistance() orelse return false, at);
        } else if (eql(u8, property, "word-spacing")) {
            setLonghand(entry, .word_spacing, if (values.isKeyword("normal")) .{} else values.anyDistance() orelse return false, at);
        } else if (eql(u8, property, "text-autospace")) {
            setLonghand(entry, .text_autospace, values.textAutospace() orelse return false, at);
        } else if (eql(u8, property, "text-autospace-size")) {
            const size = values.number() orelse return false;
            if (size < 0) return false;
            setLonghand(entry, .text_autospace_size, size, at);
        } else if (eql(u8, property, "hanging-punctuation")) {
            setLonghand(entry, .hanging_punctuation, values.hangingPunctuation() orelse return false, at);
        } else if (eql(u8, property, "text-fit")) {
            setLonghand(entry, .text_fit, values.textFit() orelse return false, at);
        } else if (eql(u8, property, "dominant-baseline")) {
            setLonghand(entry, .dominant_baseline, if (values.isKeyword("auto")) .auto else values.baselineMetric() orelse return false, at);
        } else if (eql(u8, property, "ruby-position")) {
            setLonghand(entry, .ruby_position, values.keyword(style.text_spacing.Ruby.Position, &.{ .{ "over", .over }, .{ "under", .under } }) orelse return false, at);
        } else if (eql(u8, property, "ruby-align")) {
            setLonghand(entry, .ruby_align, values.keyword(style.text_spacing.Ruby.Align, &.{ .{ "start", .start }, .{ "center", .center }, .{ "space-between", .space_between }, .{ "space-around", .space_around } }) orelse return false, at);
        } else if (eql(u8, property, "ruby-overhang")) {
            setLonghand(entry, .ruby_overhang, values.keyword(style.text_spacing.Ruby.Overhang, &.{ .{ "auto", .auto }, .{ "spaces", .spaces }, .{ "none", .spaces } }) orelse return false, at);
        } else if (eql(u8, property, "writing-mode")) {
            setLonghand(entry, .writing_mode, values.writingMode() orelse return false, at);
        } else if (eql(u8, property, "text-orientation")) {
            setLonghand(entry, .text_orientation, values.keyword(style.writing_mode.TextOrientation, &.{ .{ "mixed", .mixed }, .{ "upright", .upright }, .{ "sideways", .sideways }, .{ "sideways-right", .sideways } }) orelse return false, at);
        } else if (eql(u8, property, "text-combine-upright")) {
            setLonghand(entry, .text_combine_upright, values.textCombine() orelse return false, at);
        } else if (eql(u8, property, "text-indent")) {
            setLonghand(entry, .text_indent, values.textIndent() orelse return false, at);
        } else if (eql(u8, property, "tab-size")) {
            setLonghand(entry, .tab_size, values.tabSize() orelse return false, at);
        } else if (eql(u8, property, "text-transform")) {
            setLonghand(entry, .text_transform, values.textTransform() orelse return false, at);
        } else if (eql(u8, property, "font-family")) {
            setLonghand(entry, .font_family, values.fontFamily() orelse return false, at);
        } else if (eql(u8, property, "text-box-trim")) {
            setLonghand(entry, .text_box_trim, values.textBoxTrim() orelse return false, at);
        } else if (eql(u8, property, "text-box-edge")) {
            setLonghand(entry, .text_box_edge, values.textBoxEdge() orelse return false, at);
        } else if (eql(u8, property, "text-box")) {
            // `normal | <'text-box-trim'> || <'text-box-edge'>`: a trim
            // left out is `trim-both`, and an edge left out is `auto`
            // (css-inline-3 §5.1).
            var trim: ?style.text_spacing.TextBox.Trim = null;
            var edge: ?style.text_spacing.TextBox.Edge = null;
            if (values.isKeyword("normal")) {
                trim = .{};
            } else while (!values.isEnd()) {
                if (trim == null) if (values.textBoxTrim()) |found| {
                    trim = found;
                    continue;
                };
                if (edge == null) if (values.textBoxEdge()) |found| {
                    edge = found;
                    continue;
                };
                return false;
            }
            if (trim == null and edge == null) return false;
            setLonghand(entry, .text_box_trim, trim orelse .{ .start = true, .end = true }, at);
            setLonghand(entry, .text_box_edge, edge orelse .{}, at);
        } else if (applyFont(entry, property, values)) |done| {
            return done;
        } else if (applyWrap(entry, property, values)) |done| {
            return done;
        } else return null;
        return values.isEnd();
    }

    /// Reads a property of how text wraps into the longhands, as
    /// css-text-3, css-text-4 and css-overflow write them: `white-space`
    /// and `text-wrap` as shorthands of their longhands, `word-wrap` as the
    /// alias of `overflow-wrap` that `properties.lookup` makes it, and
    /// `-webkit-line-clamp` and `max-lines` into `line-clamp`, with
    /// `-webkit-box-orient`, which the first asks of its box. Returns null
    /// when `property` is none of them, and false when zui cannot read the
    /// value.
    fn applyWrap(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "white-space")) {
            const collapse: text_wrap.Collapse, const mode: text_wrap.Mode, const trim: text.white_space_trim.Trim = values.whiteSpace() orelse return false;
            setLonghand(entry, .white_space_collapse, collapse, at);
            setLonghand(entry, .text_wrap_mode, mode, at);
            setLonghand(entry, .white_space_trim, trim, at);
        } else if (eql(u8, property, "white-space-trim")) {
            setLonghand(entry, .white_space_trim, values.whiteSpaceTrim() orelse return false, at);
        } else if (eql(u8, property, "wrap-inside")) {
            setLonghand(entry, .wrap_inside, values.keyword(text_wrap.Inside, &.{ .{ "auto", .auto }, .{ "avoid", .avoid } }) orelse return false, at);
        } else if (eql(u8, property, "white-space-collapse")) {
            setLonghand(entry, .white_space_collapse, values.keyword(text_wrap.Collapse, &collapse_names) orelse return false, at);
        } else if (eql(u8, property, "text-wrap-mode")) {
            setLonghand(entry, .text_wrap_mode, values.keyword(text_wrap.Mode, &mode_names) orelse return false, at);
        } else if (eql(u8, property, "text-wrap-style")) {
            setLonghand(entry, .text_wrap_style, values.keyword(text_wrap.Style, &wrap_style_names) orelse return false, at);
        } else if (eql(u8, property, "text-wrap")) {
            // `<text-wrap-mode> || <text-wrap-style>`, each at its initial
            // value where it is left out (css-text-4 §6.3).
            var mode: ?text_wrap.Mode = null;
            var wrap_style: ?text_wrap.Style = null;
            while (!values.isEnd()) {
                if (mode == null) if (values.maybeKeyword(text_wrap.Mode, &mode_names)) |found| {
                    mode = found;
                    continue;
                };
                if (wrap_style == null) if (values.maybeKeyword(text_wrap.Style, &wrap_style_names)) |found| {
                    wrap_style = found;
                    continue;
                };
                return false;
            }
            if (mode == null and wrap_style == null) return false;
            setLonghand(entry, .text_wrap_mode, mode orelse .wrap, at);
            setLonghand(entry, .text_wrap_style, wrap_style orelse .auto, at);
        } else if (eql(u8, property, "overflow-wrap")) {
            setLonghand(entry, .overflow_wrap, values.keyword(text_wrap.OverflowWrap, &.{
                .{ "normal", .normal }, .{ "break-word", .break_word }, .{ "anywhere", .anywhere },
            }) orelse return false, at);
        } else if (eql(u8, property, "word-break")) {
            setLonghand(entry, .word_break, values.keyword(text_wrap.WordBreak, &.{
                .{ "normal", .normal },         .{ "break-all", .break_all }, .{ "keep-all", .keep_all },
                .{ "break-word", .break_word }, .{ "auto-phrase", .normal },  .{ "manual", .manual },
            }) orelse return false, at);
        } else if (eql(u8, property, "line-break")) {
            setLonghand(entry, .line_break, values.keyword(text_wrap.LineBreak, &.{
                .{ "auto", .auto },     .{ "loose", .loose },       .{ "normal", .normal },
                .{ "strict", .strict }, .{ "anywhere", .anywhere },
            }) orelse return false, at);
        } else if (eql(u8, property, "hyphens")) {
            setLonghand(entry, .hyphens, values.keyword(text_wrap.Hyphens, &.{
                .{ "none", .none }, .{ "manual", .manual }, .{ "auto", .auto },
            }) orelse return false, at);
        } else if (eql(u8, property, "text-align-last")) {
            setLonghand(entry, .text_align_last, values.keyword(text_wrap.AlignLast, &.{
                .{ "auto", .auto },   .{ "start", .start },   .{ "end", .end },         .{ "left", .left },
                .{ "right", .right }, .{ "center", .center }, .{ "justify", .justify }, .{ "match-parent", .auto },
            }) orelse return false, at);
        } else if (eql(u8, property, "text-justify")) {
            setLonghand(entry, .text_justify, values.keyword(text_wrap.Justify, &.{
                .{ "auto", .auto },                       .{ "none", .none },                  .{ "inter-word", .inter_word },
                .{ "inter-character", .inter_character }, .{ "distribute", .inter_character },
            }) orelse return false, at);
        } else if (eql(u8, property, "continue")) {
            setLonghand(entry, .continues, values.keyword(text_wrap.Continue, &.{
                .{ "normal", .normal },    .{ "collapse", .collapse },
                .{ "discard", .collapse }, .{ "-webkit-legacy", .legacy },
            }) orelse return false, at);
        } else if (eql(u8, property, "-webkit-box-orient")) {
            setLonghand(entry, .box_orient, values.keyword(BoxOrient, &.{
                .{ "horizontal", .horizontal }, .{ "inline-axis", .horizontal },
                .{ "vertical", .vertical },     .{ "block-axis", .vertical },
            }) orelse return false, at);
        } else if (eql(u8, property, "max-lines")) {
            setLonghand(entry, .line_clamp, values.maxLines() orelse return false, at);
        } else if (eql(u8, property, "font-size-adjust")) {
            setLonghand(entry, .font_size_adjust, values.sizeAdjust() orelse return false, at);
        } else return null;
        return values.isEnd();
    }

    const collapse_names = [_]struct { []const u8, text_wrap.Collapse }{
        .{ "collapse", .collapse },               .{ "preserve", .preserve },         .{ "preserve-breaks", .preserve_breaks },
        .{ "preserve-spaces", .preserve_spaces }, .{ "break-spaces", .break_spaces },
    };
    const mode_names = [_]struct { []const u8, text_wrap.Mode }{ .{ "wrap", .wrap }, .{ "nowrap", .nowrap } };
    const wrap_style_names = [_]struct { []const u8, text_wrap.Style }{
        .{ "auto", .auto }, .{ "balance", .balance }, .{ "stable", .stable }, .{ "pretty", .pretty },
    };

    /// Reads a property of a font past its family, size and weight, as
    /// `fonts.zig` reads it, into the longhands. Returns null when
    /// `property` is none of them, and false when zui cannot read the
    /// value.
    fn applyFont(entry: *Entry, property: []const u8, values: *Values) ?bool {
        const eql = std.mem.eql;
        const at = values.declaration;
        var r = values.fontReader();
        defer values.index = r.index;
        if (eql(u8, property, "font-style")) {
            defer values.context = values.context or r.waits;
            setLonghand(entry, .font_style, fonts.readStyle(&r) orelse return false, at);
        } else if (eql(u8, property, "font-stretch") or eql(u8, property, "font-width")) {
            defer values.context = values.context or r.waits;
            setLonghand(entry, .font_stretch, fonts.readStretch(&r) orelse return false, at);
        } else if (eql(u8, property, "font-feature-settings")) {
            defer values.context = values.context or r.waits;
            setLonghand(entry, .font_feature_settings, fonts.readSettings(&r) orelse return false, at);
        } else if (eql(u8, property, "font-palette")) {
            setLonghand(entry, .font_palette, fonts.readPalette(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variation-settings")) {
            defer values.context = values.context or r.waits;
            setLonghand(entry, .font_variation_settings, fonts.readVariations(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variant")) {
            const variants = fonts.readVariants(&r) orelse return false;
            setLonghand(entry, .font_variant_ligatures, variants.ligatures, at);
            setLonghand(entry, .font_variant_caps, variants.caps, at);
            setLonghand(entry, .font_variant_numeric, variants.numeric, at);
            setLonghand(entry, .font_variant_east_asian, variants.east_asian, at);
            setLonghand(entry, .font_variant_position, variants.position, at);
            setLonghand(entry, .font_variant_alternates, variants.alternates, at);
            setLonghand(entry, .font_variant_emoji, variants.emoji, at);
        } else if (eql(u8, property, "font-variant-ligatures")) {
            setLonghand(entry, .font_variant_ligatures, fonts.readLigatures(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variant-caps")) {
            setLonghand(entry, .font_variant_caps, fonts.readCaps(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variant-numeric")) {
            setLonghand(entry, .font_variant_numeric, fonts.readNumeric(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variant-east-asian")) {
            setLonghand(entry, .font_variant_east_asian, fonts.readEastAsian(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variant-position")) {
            setLonghand(entry, .font_variant_position, fonts.readPosition(&r) orelse return false, at);
        } else if (eql(u8, property, "font-kerning")) {
            setLonghand(entry, .font_kerning, fonts.readKerning(&r) orelse return false, at);
        } else if (eql(u8, property, "font-synthesis")) {
            const synthesis = fonts.readSynthesis(&r) orelse return false;
            setLonghand(entry, .font_synthesis_weight, .of(synthesis.no_weight), at);
            setLonghand(entry, .font_synthesis_style, .ofStyle(synthesis), at);
            setLonghand(entry, .font_synthesis_small_caps, .of(synthesis.no_small_caps), at);
            setLonghand(entry, .font_synthesis_position, .of(synthesis.no_position), at);
        } else if (eql(u8, property, "font-synthesis-weight")) {
            setLonghand(entry, .font_synthesis_weight, fonts.Synthesis.read(&r) orelse return false, at);
        } else if (eql(u8, property, "font-synthesis-style")) {
            setLonghand(entry, .font_synthesis_style, fonts.Synthesis.readStyle(&r) orelse return false, at);
        } else if (eql(u8, property, "font-synthesis-small-caps")) {
            setLonghand(entry, .font_synthesis_small_caps, fonts.Synthesis.read(&r) orelse return false, at);
        } else if (eql(u8, property, "font-synthesis-position")) {
            setLonghand(entry, .font_synthesis_position, fonts.Synthesis.read(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variant-alternates")) {
            setLonghand(entry, .font_variant_alternates, fonts.readAlternates(&r) orelse return false, at);
        } else if (eql(u8, property, "font-variant-emoji")) {
            setLonghand(entry, .font_variant_emoji, fonts.readEmoji(&r) orelse return false, at);
        } else if (eql(u8, property, "font-language-override")) {
            setLonghand(entry, .font_language_override, fonts.readLanguageOverride(&r) orelse return false, at);
        } else return null;
        return r.isEnd();
    }

    /// Reads css-fonts-4's `font` shorthand (§2.7) into the text and the
    /// longhands, after resetting to its initial value each subproperty that
    /// §2.7 lists and zui reads. `font-palette` and `font-synthesis` cascade
    /// independently and stay. A system font (§2.1.3) sets the font of zui's
    /// own text, `style.Inherited.Resolved`, as WebKitGTK gives every system
    /// keyword the font of GTK's `gtk-font-name`.
    ///
    /// Sets nothing and returns false when the value breaks the grammar. When
    /// the size or the line height waits for the cascade, it sets the rest and
    /// returns false with the value waiting for context.
    fn applyFontShorthand(entry: *Entry, values: *Values) bool {
        const inherited = &entry.class.text;
        const at = values.declaration;
        const end = values.end;
        defer values.end = end;
        var r = values.fontReader();
        const parts = switch (fonts.readShorthand(&r) orelse return false) {
            .system => {
                const interface: style.Inherited.Resolved = .{};
                values.index = r.index;
                inherited.size = interface.size;
                inherited.weight = interface.font.weight;
                inherited.line_height = 0;
                resetFont(entry, .{ .family = interface.font.family }, at);
                return true;
            },
            .parts => |parts| parts,
        };
        const families_at = r.index;
        // A percentage and `em` of the size are of the parent's font.
        values.index = parts.size.start;
        values.end = parts.size.end;
        values.percentages = true;
        values.font = null;
        const size = values.fontSize();
        if (size != null and !values.isEnd()) return false;
        const is_size_waiting = size == null and values.context;
        if (size == null and !is_size_waiting) return false;
        // The line height's percentage and `em` are of the size.
        var line_height: ?f32 = 0;
        if (parts.line_height) |range| {
            values.index = range.start;
            values.end = range.end;
            values.percentages = false;
            values.font = if (size) |known| .{ .size = known } else null;
            values.context = false;
            // The side table keeps one math function that waits for each
            // declaration, which a size that waits may have taken, so a
            // function after it waits unread.
            if (is_size_waiting and values.all()[range.start].tag == .function) {
                line_height = null;
            } else {
                line_height = if (values.isKeyword("normal")) 0 else values.lineHeight();
                if (line_height != null and !values.isEnd()) return false;
                if (line_height == null and !values.context) return false;
            }
        }
        values.index = families_at;
        values.end = end;
        const read_family = values.fontFamily();
        if (read_family == null or !values.isEnd()) {
            // No element makes a value of it, whatever its size waits for.
            values.context = false;
            return false;
        }
        const family = read_family.?;
        const weight: ?text.Font.Weight = switch (parts.weight) {
            .weight => |weight| weight,
            .bolder, .lighter => null,
        };
        if (size) |known| inherited.size = known;
        if (weight) |known| inherited.weight = known;
        if (line_height) |known| inherited.line_height = known;
        resetFont(entry, .{ .family = family, .style = parts.style, .stretch = parts.stretch, .caps = parts.caps }, at);
        values.context = is_size_waiting or line_height == null or weight == null;
        return !values.context;
    }

    /// The longhands of a font that `font` sets, and the rest of what it
    /// resets, which it sets to their initial values.
    const FontLonghands = struct {
        family: text.Family,
        style: fonts.Slant = .normal,
        stretch: text.Stretch = .normal,
        caps: text.Features.Caps = .normal,
    };

    /// Sets the longhands of a font that `font` names to `set`, and the
    /// other longhands it resets that zui reads to their initial values,
    /// from the declaration at `at`.
    fn resetFont(entry: *Entry, set: FontLonghands, at: u32) void {
        setLonghand(entry, .font_family, set.family, at);
        setLonghand(entry, .font_style, set.style, at);
        setLonghand(entry, .font_stretch, set.stretch, at);
        setLonghand(entry, .font_variant_caps, set.caps, at);
        setLonghand(entry, .font_size_adjust, .none, at);
        setLonghand(entry, .font_feature_settings, .none, at);
        setLonghand(entry, .font_variation_settings, .normal, at);
        setLonghand(entry, .font_kerning, .auto, at);
        setLonghand(entry, .font_variant_alternates, .normal, at);
        setLonghand(entry, .font_variant_east_asian, .normal, at);
        setLonghand(entry, .font_variant_emoji, .normal, at);
        setLonghand(entry, .font_variant_ligatures, .normal, at);
        setLonghand(entry, .font_variant_numeric, .normal, at);
        setLonghand(entry, .font_variant_position, .normal, at);
        setLonghand(entry, .font_language_override, .normal, at);
    }

    /// Reads a property of layout, 3D or overflow, and sets the fields or
    /// the longhands it maps to. Returns false when zui cannot read the
    /// value, having set nothing.
    fn applyLayout(entry: *Entry, property: Layout, values: *Values) bool {
        const box = &entry.class.box;
        const at = values.declaration;
        switch (property) {
            .display => {
                const display = values.display() orelse return false;
                setLonghand(entry, .display, display, at);
                if (display.isLanes() and values.isEnd()) setLonghand(entry, .lanes_em, values.em() orelse return false, at);
            },
            .@"flex-direction" => {
                const flow = values.flexDirection() orelse return false;
                box.direction = flow.direction;
                box.reverse = flow.reverse;
            },
            .@"flex-wrap" => box.wrap = values.flexWrap() orelse return false,
            .@"flex-flow" => {
                // A shorthand gives what it leaves out its initial value.
                var flow: ?FlexDirection = null;
                var wrap: ?style.FlexWrap = null;
                while (!values.isEnd()) {
                    const start = values.index;
                    if (values.flexDirection()) |read| {
                        if (flow != null) return false;
                        flow = read;
                        continue;
                    }
                    if (wrap != null) return false;
                    values.index = start;
                    wrap = values.flexWrap() orelse return false;
                }
                if (flow == null and wrap == null) return false;
                const way: FlexDirection = flow orelse .{ .direction = .row, .reverse = false };
                box.direction = way.direction;
                box.reverse = way.reverse;
                box.wrap = wrap orelse .nowrap;
            },
            .order => box.order = values.integer() orelse return false,
            .@"flex-grow", .@"flex-shrink" => {
                const weight = values.flexFactor() orelse return false;
                if (property == .@"flex-grow") setLonghand(entry, .flex_grow, weight, at) else setLonghand(entry, .flex_shrink, weight, at);
            },
            .@"flex-basis" => setLonghand(entry, .flex_basis, values.flexBasis() orelse return false, at),
            .flex => {
                const flex = values.flex() orelse return false;
                setLonghand(entry, .flex_grow, flex.grow, at);
                setLonghand(entry, .flex_shrink, flex.shrink, at);
                setLonghand(entry, .flex_basis, flex.basis, at);
            },
            .gap => {
                const row = values.gapLength() orelse return false;
                const column = if (values.isEnd()) row else values.gapLength() orelse return false;
                setLonghand(entry, .row_gap, row, at);
                setLonghand(entry, .column_gap, column, at);
            },
            .@"row-gap" => setLonghand(entry, .row_gap, values.gapLength() orelse return false, at),
            .@"column-gap" => setLonghand(entry, .column_gap, values.gapLength() orelse return false, at),
            .@"align-items" => {
                const items = itemsAlignment(values.alignment() orelse return false) orelse return false;
                box.align_cross = items.flex;
                setLonghand(entry, .grid_align_items, items.grid, at);
            },
            .@"justify-items" => setLonghand(entry, .justify_items, values.alignmentOfItems() orelse return false, at),
            .@"place-items" => {
                const first = values.alignment() orelse return false;
                const justify: JustifyItems = if (values.isEnd()) .{ .alignment = justifyItems(first) orelse return false } else values.alignmentOfItems() orelse return false;
                const items = itemsAlignment(first) orelse return false;
                box.align_cross = items.flex;
                setLonghand(entry, .grid_align_items, items.grid, at);
                setLonghand(entry, .justify_items, justify, at);
            },
            .@"align-self" => {
                const own = values.selfAlignment() orelse return false;
                box.align_self = alignSelf(own) orelse return false;
                setLonghand(entry, .align_anchored, own.anchored(), at);
            },
            .@"justify-self" => {
                const own = values.selfAlignment() orelse return false;
                box.justify_self = justifySelf(own) orelse return false;
                setLonghand(entry, .justify_anchored, own.anchored(), at);
            },
            .@"place-self" => {
                const first = values.selfAlignment() orelse return false;
                const second = if (values.isEnd()) first else values.selfAlignment() orelse return false;
                const self = alignSelf(first) orelse return false;
                box.justify_self = justifySelf(second) orelse return false;
                box.align_self = self;
                setLonghand(entry, .align_anchored, first.anchored(), at);
                setLonghand(entry, .justify_anchored, second.anchored(), at);
            },
            .@"justify-content" => {
                const content = justifyContent(values.alignment() orelse return false) orelse return false;
                box.align_main = content.flex;
                setLonghand(entry, .grid_justify_content, content.grid, at);
            },
            .@"align-content" => {
                const content = alignContent(values.alignment() orelse return false) orelse return false;
                box.align_content = content.flex;
                setLonghand(entry, .grid_align_content, content.grid, at);
            },
            .@"place-content" => {
                const first = values.alignment() orelse return false;
                const second = if (!values.isEnd())
                    values.alignment() orelse return false
                else if (first.keyword == .baseline or first.keyword == .last_baseline)
                    // `justify-content` has no baseline (css-align-3 §place-content).
                    Alignment{ .keyword = .start }
                else
                    first;
                const block = alignContent(first) orelse return false;
                const inline_axis = justifyContent(second) orelse return false;
                box.align_content = block.flex;
                setLonghand(entry, .grid_align_content, block.grid, at);
                box.align_main = inline_axis.flex;
                setLonghand(entry, .grid_justify_content, inline_axis.grid, at);
            },
            .margin => {
                const sides = values.margins() orelse return false;
                setLonghand(entry, .margin_top, sides[0], at);
                setLonghand(entry, .margin_right, sides[1], at);
                setLonghand(entry, .margin_bottom, sides[2], at);
                setLonghand(entry, .margin_left, sides[3], at);
            },
            // A logical side is the physical side it names under `ltr`,
            // which the run-time cascade turns to the flow (`css.logical`).
            .@"margin-top", .@"margin-block-start" => setLonghand(entry, .margin_top, values.margin() orelse return false, at),
            .@"margin-right", .@"margin-inline-end" => setLonghand(entry, .margin_right, values.margin() orelse return false, at),
            .@"margin-bottom", .@"margin-block-end" => setLonghand(entry, .margin_bottom, values.margin() orelse return false, at),
            .@"margin-left", .@"margin-inline-start" => setLonghand(entry, .margin_left, values.margin() orelse return false, at),
            .@"margin-block", .@"margin-inline" => {
                const start = values.margin() orelse return false;
                const end = if (values.isEnd()) start else values.margin() orelse return false;
                if (property == .@"margin-block") {
                    setLonghand(entry, .margin_top, start, at);
                    setLonghand(entry, .margin_bottom, end, at);
                } else {
                    setLonghand(entry, .margin_left, start, at);
                    setLonghand(entry, .margin_right, end, at);
                }
            },
            .@"min-width" => setLonghand(entry, .min_width, values.sizeLength(.minimum) orelse return false, at),
            .@"min-height" => setLonghand(entry, .min_height, values.sizeLength(.minimum) orelse return false, at),
            .@"max-width" => setLonghand(entry, .max_width, values.sizeLength(.maximum) orelse return false, at),
            .@"max-height" => setLonghand(entry, .max_height, values.sizeLength(.maximum) orelse return false, at),
            .@"aspect-ratio" => {
                const ratio = values.aspectRatio() orelse return false;
                box.aspect_ratio = ratio.ratio;
                entry.lengths.is_ratio_auto = ratio.is_auto and ratio.ratio != 0;
            },
            .@"contain-intrinsic-width" => setLonghand(entry, .contain_intrinsic_width, values.containIntrinsic() orelse return false, at),
            .@"contain-intrinsic-height" => setLonghand(entry, .contain_intrinsic_height, values.containIntrinsic() orelse return false, at),
            .@"contain-intrinsic-size" => {
                const width = values.containIntrinsic() orelse return false;
                const height = if (values.isEnd()) width else values.containIntrinsic() orelse return false;
                setLonghand(entry, .contain_intrinsic_width, width, at);
                setLonghand(entry, .contain_intrinsic_height, height, at);
            },
            .@"box-sizing" => box.box_sizing = values.keyword(style.BoxSizing, &.{ .{ "border-box", .border_box }, .{ "content-box", .content_box } }) orelse return false,
            .@"grid-template-columns" => setLonghand(entry, .grid_template_columns, values.tracks(.{ .subgrid = true }) orelse return false, at),
            .@"grid-template-rows" => setLonghand(entry, .grid_template_rows, values.tracks(.{ .subgrid = true }) orelse return false, at),
            .@"grid-template-areas" => setLonghand(entry, .grid_template_areas, values.areas() orelse return false, at),
            .@"grid-template" => {
                const template = values.gridTemplate() orelse return false;
                setLonghand(entry, .grid_template_rows, template.rows, at);
                setLonghand(entry, .grid_template_columns, template.columns, at);
                setLonghand(entry, .grid_template_areas, template.areas, at);
            },
            .grid => {
                const whole = values.gridShorthand() orelse return false;
                setLonghand(entry, .grid_template_rows, whole.template.rows, at);
                setLonghand(entry, .grid_template_columns, whole.template.columns, at);
                setLonghand(entry, .grid_template_areas, whole.template.areas, at);
                setLonghand(entry, .grid_auto_flow, whole.flow, at);
                setLonghand(entry, .grid_auto_rows, whole.auto_rows, at);
                setLonghand(entry, .grid_auto_columns, whole.auto_columns, at);
            },
            .@"grid-auto-columns" => setLonghand(entry, .grid_auto_columns, values.trackSizes() orelse return false, at),
            .@"grid-auto-rows" => setLonghand(entry, .grid_auto_rows, values.trackSizes() orelse return false, at),
            .@"grid-auto-flow" => setLonghand(entry, .grid_auto_flow, values.autoFlow() orelse return false, at),
            .@"grid-lanes-direction" => setLonghand(entry, .grid_lanes_direction, values.lanesDirection() orelse return false, at),
            .@"grid-lanes-pack" => setLonghand(entry, .grid_lanes_pack, values.keyword(LanesPack, &.{ .{ "normal", .normal }, .{ "dense", .dense } }) orelse return false, at),
            .@"fit-tolerance" => setLonghand(entry, .fit_tolerance, values.fitTolerance() orelse return false, at),
            .@"grid-lanes" => {
                const whole = values.lanesShorthand() orelse return false;
                setLonghand(entry, .grid_template_rows, whole.template.rows, at);
                setLonghand(entry, .grid_template_columns, whole.template.columns, at);
                setLonghand(entry, .grid_template_areas, whole.template.areas, at);
                setLonghand(entry, .grid_lanes_direction, whole.direction, at);
            },
            .@"grid-column-start" => setLonghand(entry, .grid_column_start, values.line() orelse return false, at),
            .@"grid-column-end" => setLonghand(entry, .grid_column_end, values.line() orelse return false, at),
            .@"grid-row-start" => setLonghand(entry, .grid_row_start, values.line() orelse return false, at),
            .@"grid-row-end" => setLonghand(entry, .grid_row_end, values.line() orelse return false, at),
            .@"grid-column", .@"grid-row" => {
                const lines = values.lines(2) orelse return false;
                const end = if (lines.len > 1) lines.items[1] else otherEdge(lines.items[0]);
                if (property == .@"grid-column") {
                    setLonghand(entry, .grid_column_start, lines.items[0], at);
                    setLonghand(entry, .grid_column_end, end, at);
                } else {
                    setLonghand(entry, .grid_row_start, lines.items[0], at);
                    setLonghand(entry, .grid_row_end, end, at);
                }
            },
            .@"grid-area" => {
                // Each edge left out takes the name of the edge across from
                // it when that is a name, and `auto` otherwise (css-grid-2
                // §placement-shorthands).
                const lines = values.lines(4) orelse return false;
                const row_start = lines.items[0];
                const column_start = if (lines.len > 1) lines.items[1] else otherEdge(row_start);
                const row_end = if (lines.len > 2) lines.items[2] else otherEdge(row_start);
                const column_end = if (lines.len > 3) lines.items[3] else otherEdge(column_start);
                setLonghand(entry, .grid_row_start, row_start, at);
                setLonghand(entry, .grid_column_start, column_start, at);
                setLonghand(entry, .grid_row_end, row_end, at);
                setLonghand(entry, .grid_column_end, column_end, at);
            },
            .overflow => {
                const x = values.overflow() orelse return false;
                const y = if (values.isEnd()) x else values.overflow() orelse return false;
                setLonghand(entry, .overflow_x, x, at);
                setLonghand(entry, .overflow_y, y, at);
            },
            .@"overflow-x" => setLonghand(entry, .overflow_x, values.overflow() orelse return false, at),
            .@"overflow-y" => setLonghand(entry, .overflow_y, values.overflow() orelse return false, at),
            .transform => {
                entry.longhands.sized_transform = null;
                switch (values.transform() orelse return false) {
                    .none => box.transform = @as(?space.Mat4, null),
                    .matrix => |matrix| box.transform = matrix,
                    .sized => |sized| {
                        box.transform = null;
                        setLonghand(entry, .sized_transform, sized, at);
                    },
                }
            },
            .@"transform-origin" => {
                var origin: style.Origin = .{};
                entry.lengths.transform_origin = values.origin(&origin) orelse return false;
                box.transform_origin = origin;
            },
            .@"perspective-origin" => {
                var origin: style.Origin = .{};
                entry.lengths.perspective_origin = values.originAt(values.anyPosition() orelse return false, &origin) orelse return false;
                box.perspective_origin = origin;
            },
            .@"transform-style" => box.transform_style = values.keyword(style.TransformStyle, &.{ .{ "flat", .flat }, .{ "preserve-3d", .preserve_3d } }) orelse return false,
            .@"backface-visibility" => box.backface_visibility = values.keyword(style.BackfaceVisibility, &.{ .{ "visible", .visible }, .{ "hidden", .hidden } }) orelse return false,
            .perspective => box.perspective = values.perspective() orelse return false,
            .position => box.position = values.keyword(style.Position, &.{
                .{ "static", .static }, .{ "relative", .relative }, .{ "absolute", .absolute },
                .{ "fixed", .fixed },   .{ "sticky", .sticky },
            }) orelse return false,
            .@"z-index" => box.z_index = if (values.isKeyword("auto")) @as(?i32, null) else values.integer() orelse return false,
            // The start of a line is its left under `ltr`, which the run-time
            // cascade mirrors where the containing block is `rtl`
            // (`css.logical`).
            .float => box.float = values.keyword(style.Float, &.{
                .{ "none", .none },         .{ "left", .left },        .{ "right", .right },
                .{ "inline-start", .left }, .{ "inline-end", .right },
            }) orelse return false,
            .clear => box.clear = values.keyword(style.Clear, &.{
                .{ "none", .none }, .{ "left", .left },         .{ "right", .right },
                .{ "both", .both }, .{ "inline-start", .left }, .{ "inline-end", .right },
            }) orelse return false,
            .@"table-layout" => box.table_layout = values.keyword(style.TableLayout, &.{ .{ "auto", .auto }, .{ "fixed", .fixed } }) orelse return false,
            .@"border-collapse" => box.border_collapse = values.keyword(style.BorderCollapse, &.{ .{ "separate", .separate }, .{ "collapse", .collapse } }) orelse return false,
            .@"border-spacing" => box.border_spacing = values.borderSpacing() orelse return false,
            .@"caption-side" => box.caption_side = values.keyword(style.CaptionSide, &.{
                .{ "top", .top },         .{ "bottom", .bottom },
                .{ "block-start", .top }, .{ "block-end", .bottom },
            }) orelse return false,
            .@"empty-cells" => box.empty_cells = values.keyword(style.EmptyCells, &.{ .{ "show", .show }, .{ "hide", .hide } }) orelse return false,
            .top, .@"inset-block-start" => setLonghand(entry, .inset_top, values.insetLength() orelse return false, at),
            .right, .@"inset-inline-end" => setLonghand(entry, .inset_right, values.insetLength() orelse return false, at),
            .bottom, .@"inset-block-end" => setLonghand(entry, .inset_bottom, values.insetLength() orelse return false, at),
            .left, .@"inset-inline-start" => setLonghand(entry, .inset_left, values.insetLength() orelse return false, at),
            .inset => {
                var sides: [4]style.Mixed(style.Length) = undefined;
                var len: usize = 0;
                while (len < 4 and !values.isEnd()) : (len += 1) sides[len] = values.insetLength() orelse return false;
                const spread: [4]style.Mixed(style.Length) = switch (len) {
                    0 => return false,
                    1 => @splat(sides[0]),
                    2 => .{ sides[0], sides[1], sides[0], sides[1] },
                    3 => .{ sides[0], sides[1], sides[2], sides[1] },
                    else => sides,
                };
                setLonghand(entry, .inset_top, spread[0], at);
                setLonghand(entry, .inset_right, spread[1], at);
                setLonghand(entry, .inset_bottom, spread[2], at);
                setLonghand(entry, .inset_left, spread[3], at);
            },
            .@"inset-block", .@"inset-inline" => {
                const start = values.insetLength() orelse return false;
                const end = if (values.isEnd()) start else values.insetLength() orelse return false;
                if (property == .@"inset-block") {
                    setLonghand(entry, .inset_top, start, at);
                    setLonghand(entry, .inset_bottom, end, at);
                } else {
                    setLonghand(entry, .inset_left, start, at);
                    setLonghand(entry, .inset_right, end, at);
                }
            },
        }
        return true;
    }

    /// Composes the longhands of each class into its box: `display` and
    /// the grid's template, the gaps by the class's direction, `flex`, the
    /// margins, the grid placements and `overflow`. Lists a longhand whose
    /// field depends on what the class does not set with the reason
    /// `context`.
    fn compose(b: *Builder, entry: *Entry) void {
        b.composePaint(entry);
        const box = &entry.class.box;
        const l = &entry.longhands;
        if (l.flex_grow != null or l.flex_shrink != null or l.flex_basis != null) {
            const basis: style.Mixed(style.Basis) = l.flex_basis orelse .{ .length = .auto };
            box.flex = .{ .grow = l.flex_grow orelse 0, .shrink = l.flex_shrink orelse 0, .basis = basis.length };
            entry.lengths.basis = basis.offset;
            entry.lengths.calculations.basis = basis.calculation;
        }
        if (l.margin_top != null or l.margin_right != null or l.margin_bottom != null or l.margin_left != null) {
            const zero: style.Mixed(style.Length) = .{ .length = .zero };
            const sides = [4]style.Mixed(style.Length){ l.margin_top orelse zero, l.margin_right orelse zero, l.margin_bottom orelse zero, l.margin_left orelse zero };
            box.margin = .{ .top = sides[0].length, .right = sides[1].length, .bottom = sides[2].length, .left = sides[3].length };
            entry.lengths.margin = offsetsOf(sides);
            entry.lengths.calculations.margin = calculationsOf(sides);
        }
        inline for (.{ "min_width", "max_width", "min_height", "max_height" }) |name| {
            if (@field(l, name)) |limit| {
                @field(box, name) = limit.length;
                @field(entry.lengths, name) = limit.offset;
                @field(entry.lengths.calculations, name) = limit.calculation;
            }
        }
        if (l.grid_column_start != null or l.grid_column_end != null) {
            box.grid_column = b.keepOne(grid.Placement, .{ .start = l.grid_column_start orelse .auto, .end = l.grid_column_end orelse .auto }) orelse return;
        }
        if (l.grid_row_start != null or l.grid_row_end != null) {
            box.grid_row = b.keepOne(grid.Placement, .{ .start = l.grid_row_start orelse .auto, .end = l.grid_row_end orelse .auto }) orelse return;
        }
        if (l.inset_top != null or l.inset_right != null or l.inset_bottom != null or l.inset_left != null) {
            const auto: style.Mixed(style.Length) = .{ .length = .auto };
            const sides = [4]style.Mixed(style.Length){ l.inset_top orelse auto, l.inset_right orelse auto, l.inset_bottom orelse auto, l.inset_left orelse auto };
            box.inset = b.keepOne(style.Inset, .{ .top = sides[0].length, .right = sides[1].length, .bottom = sides[2].length, .left = sides[3].length }) orelse return;
            entry.lengths.inset = offsetsOf(sides);
            entry.lengths.calculations.inset = calculationsOf(sides);
        }
        // A grid container's gaps are its template's gutters alone.
        const is_grid = if (l.display) |display| display.isGrid() else false;
        if (!is_grid and (l.row_gap != null or l.column_gap != null)) b.composeGaps(entry);
        if (!std.meta.eql(entry.lengths, style.Lengths{})) {
            box.lengths = b.keepOne(style.Lengths, entry.lengths) orelse return;
        } else if (setsLengths(box.*)) {
            // A field with no sum takes away what a sum under it added, as
            // a gap's length sets its percentage.
            box.lengths = @as(?*const style.Lengths, null);
        }
        if (l.overflow_x != null or l.overflow_y != null) {
            const used = overflowOf(l.overflow_x orelse .visible, l.overflow_y orelse .visible);
            box.clip = used.clip;
            box.scroll = used.scroll;
        }
        if (l.display) |display| {
            box.display = display.box();
            if (is_grid) {
                box.grid = b.keepOne(grid.Template, l.template()) orelse return;
                box.subgrid = l.subgrid();
            } else box.grid = @as(?*const grid.Template, null);
        }
        if (entry.has_grid_longhands and !is_grid) for (Longhands.of_grid) |name| switch (name) {
            // Whether the element is a grid container is the cascade's to
            // know. `place-items` aligns a flex container's items as well,
            // and is not listed for its part that only a grid reads.
            inline else => |tag| if (@field(l, @tagName(tag)) != null and !b.isPlaceItems(entry.sources[@backingInt(tag)])) b.skipLonghand(entry, tag),
        };
    }

    /// Composes the gaps of a flex container by the class's direction.
    fn composeGaps(b: *Builder, entry: *Entry) void {
        const box = &entry.class.box;
        const l = &entry.longhands;
        const row = l.row_gap orelse style.paint.AnyDistance{};
        const column = l.column_gap orelse style.paint.AnyDistance{};
        entry.lengths.calculations.row_gap = row.calculation;
        entry.lengths.calculations.column_gap = column.calculation;
        if (box.direction) |direction| {
            const gaps = gapsOf(direction, row.distance, column.distance);
            const along = if (direction == .row) l.column_gap else l.row_gap;
            const across = if (direction == .row) l.row_gap else l.column_gap;
            if (along != null) {
                box.gap = gaps.gap.px;
                box.gap_percent = @floatCast(gaps.gap.percent);
            }
            if (across != null) {
                box.line_gap = gaps.line_gap.px;
                box.line_gap_percent = @floatCast(gaps.line_gap.percent);
            }
        } else if (l.row_gap != null and l.column_gap != null and std.meta.eql(row, column)) {
            box.gap = row.distance.px;
            box.gap_percent = @floatCast(row.distance.percent);
            box.line_gap = row.distance.px;
            box.line_gap_percent = @floatCast(row.distance.percent);
        } else {
            // Which of the two is along the direction is the cascade's to
            // know.
            entry.lengths.calculations.row_gap = null;
            entry.lengths.calculations.column_gap = null;
            if (l.row_gap != null) b.skipLonghand(entry, .row_gap);
            if (l.column_gap != null) b.skipLonghand(entry, .column_gap);
        }
    }

    /// Composes the longhands of paint into the box: the styles and the
    /// colors of a border's sides, the background layers, or the gradient
    /// they are when they are one of two colors, and the mask. A side's
    /// color that names none of its own waits for the cascade unless the
    /// class gives the border a color, as do the lists of the layers past
    /// their images when the class gives no image.
    fn composePaint(b: *Builder, entry: *Entry) void {
        const box = &entry.class.box;
        const l = &entry.longhands;
        entry.border_widths = box.border.widths;
        const styles = [_]?style.BorderStyle{ l.border_top_style, l.border_right_style, l.border_bottom_style, l.border_left_style };
        if (styles[0] != null or styles[1] != null or styles[2] != null or styles[3] != null) {
            const composed: style.BorderStyles = .{ .top = styles[0] orelse .solid, .right = styles[1] orelse .solid, .bottom = styles[2] orelse .solid, .left = styles[3] orelse .solid };
            // Solid on every side is zui's default, which a class leaves
            // unset, as a box written in Zig does.
            if (!composed.isSolid() or box.border.styles != null) box.border.styles = composed;
            if (box.border.widths) |*widths| inline for (.{ "top", "right", "bottom", "left" }) |side| {
                if (@field(composed, side).isNone()) @field(widths, side) = 0;
            };
        }
        if (l.outline_width != null or l.outline_style != null or l.outline_color != null or l.outline_offset != null) {
            if (l.outline_style) |named| {
                const width = l.outline_width orelse 3;
                const outline: style.Outline = .{ .width = width, .style = named, .color = (l.outline_color orelse null) orelse (style.Outline{}).color, .offset = (l.outline_offset orelse 0) orelse -width };
                box.outline = if (named.isNone()) @as(?*const style.Outline, null) else b.keepOne(style.Outline, outline) orelse return;
            } else for ([_]Longhands.Name{ .outline_width, .outline_color, .outline_offset }) |name| switch (name) {
                // Whether the element draws an outline is the cascade's to
                // know.
                inline else => |tag| if (@field(l, @tagName(tag)) != null) b.skipLonghand(entry, tag),
            };
        }
        const sides = [_]?Color{ l.border_top_color orelse null, l.border_right_color orelse null, l.border_bottom_color orelse null, l.border_left_color orelse null };
        const side_names = [_]Longhands.Name{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color };
        if (sides[0] != null or sides[1] != null or sides[2] != null or sides[3] != null) {
            // Sides of the border's own color leave the field unset, as a
            // box written in Zig does.
            if (box.border.color) |own| {
                if (sideColors(own, sides)) |each| box.border.colors = each;
            } else if (sides[0] != null and sides[1] != null and sides[2] != null and sides[3] != null) {
                box.border.color = sides[0].?;
                if (sideColors(sides[0].?, sides)) |each| box.border.colors = each;
            } else for (sides, side_names) |side, name| {
                if (side != null) b.skipLonghand(entry, name);
            }
        }
        // css-backgrounds-3 §background-image: no image is one layer of
        // `none`, whose clip still clips the color.
        const background_images: ?[]const style.paint.Image = l.background_image orelse if (l.background_clip != null or l.background_attachment != null) blank_images else null;
        if (background_images) |images| {
            var layers: [16]style.Background = undefined;
            var placed: [layers.len]style.paint.ComposedImage = undefined;
            const made = layersOf(&layers, &placed, backgroundLists(images, l.*));
            if (simpleGradient(made)) |gradient| {
                box.gradient = gradient;
                box.backgrounds = &.{};
            } else {
                box.gradient = @as(?style.Gradient, null);
                box.backgrounds = b.keepLayers(made) orelse return;
            }
        } else b.skipLonghands(entry, &Longhands.of_background);
        b.composeImages(entry);
        // No field of the box holds a decoration, so the cascade composes
        // it, as `Ui.decorateText` declares one.
        b.skipLonghands(entry, &(Longhands.of_decoration ++ Longhands.of_spacing ++ Longhands.of_motion ++ Longhands.of_records ++ Longhands.of_scrolling ++ Longhands.of_columns ++ Longhands.of_anchors));
        if (l.gap_rules) |rules| b.skipGapRules(rules);
        // Nor a text's shadows.
        if (l.text_shadow != null) b.skipLonghand(entry, .text_shadow);
    }

    /// Composes `style.Box.images` from the longhands of a class's mask,
    /// its border image and the border of its mask, each only with its
    /// image. A class that names an image of none of them leaves the field
    /// unset. A picture's look is the cascade's to compose.
    fn composeImages(b: *Builder, entry: *Entry) void {
        const box = &entry.class.box;
        const l = &entry.longhands;
        var group: style.Images = .{};
        var is_set = false;
        if (l.mask_image) |images| {
            var layers: [16]style.Background = undefined;
            var placed: [layers.len]style.paint.ComposedImage = undefined;
            group.mask = b.keepLayers(layersOf(&layers, &placed, maskLists(images, l.*))) orelse return;
            is_set = true;
        } else b.skipLonghands(entry, &Longhands.of_mask);
        if (l.border_image_source) |source| {
            if (source != .none) group.border = borderImageOf(source, l.border_image_slice, l.border_image_width, l.border_image_outset, l.border_image_repeat, null, false);
            is_set = true;
        } else b.skipLonghands(entry, &Longhands.of_border_image);
        if (l.mask_border_source) |source| {
            if (source != .none) group.mask_border = borderImageOf(source, l.mask_border_slice, l.mask_border_width, l.mask_border_outset, l.mask_border_repeat, l.mask_border_mode, true);
            is_set = true;
        } else b.skipLonghands(entry, &Longhands.of_mask_border);
        b.skipLonghands(entry, &Longhands.of_picture);
        if (contourOf(l.*)) |contour| {
            group.contour = contour;
            is_set = true;
        }
        if (!is_set) return;
        const has_any = group.border != null or group.hasMask() or group.contour != null;
        box.images = if (has_any) (b.keepOne(style.Images, group) orelse return) else @as(?*const style.Images, null);
    }

    /// Sets the longhands that css-masking-1's mask, css-backgrounds-3's
    /// border image and the parts of a background past `applyPaint`'s
    /// give, and a picture's look of css-images-3, or returns null for any
    /// other property. A shorthand sets each of its longhands, those it
    /// leaves out at their initial values.
    fn applyImages(b: *Builder, entry: *Entry, property: []const u8, values: *Values) ?bool {
        _ = b;
        const eql = std.mem.eql;
        const at = values.declaration;
        if (eql(u8, property, "mask")) {
            const parsed = values.maskShorthand() orelse return false;
            setLonghand(entry, .mask_image, parsed.images, at);
            setLonghand(entry, .mask_size, parsed.sizes, at);
            setLonghand(entry, .mask_position, parsed.positions, at);
            setLonghand(entry, .mask_repeat, parsed.repeats, at);
            setLonghand(entry, .mask_clip, parsed.clips, at);
            setLonghand(entry, .mask_origin, parsed.origins, at);
            setLonghand(entry, .mask_mode, parsed.modes, at);
            setLonghand(entry, .mask_composite, parsed.composites, at);
            return true;
        }
        if (eql(u8, property, "mask-clip")) {
            setLonghand(entry, .mask_clip, values.list(style.paint.BoxEdge, Values.maskClip) orelse return false, at);
        } else if (eql(u8, property, "mask-origin")) {
            setLonghand(entry, .mask_origin, values.list(style.paint.BoxEdge, Values.maskOrigin) orelse return false, at);
        } else if (eql(u8, property, "mask-mode")) {
            setLonghand(entry, .mask_mode, values.list(style.paint.MaskMode, Values.maskMode) orelse return false, at);
        } else if (eql(u8, property, "mask-composite")) {
            setLonghand(entry, .mask_composite, values.list(style.paint.Composite, Values.composite) orelse return false, at);
        } else if (eql(u8, property, "background-attachment")) {
            setLonghand(entry, .background_attachment, values.list(style.paint.Attachment, Values.attachment) orelse return false, at);
        } else if (eql(u8, property, "background-blend-mode")) {
            setLonghand(entry, .background_blend_mode, values.list(style.Blend, Values.blendMode) orelse return false, at);
        } else if (eql(u8, property, "background-position-x")) {
            setLonghand(entry, .background_position_x, values.list(style.paint.AnyDistance, Values.positionAcross) orelse return false, at);
        } else if (eql(u8, property, "background-position-y")) {
            setLonghand(entry, .background_position_y, values.list(style.paint.AnyDistance, Values.positionDown) orelse return false, at);
        } else if (eql(u8, property, "border-image") or eql(u8, property, "mask-border")) {
            const parsed = values.borderImageShorthand(eql(u8, property, "mask-border")) orelse return false;
            if (eql(u8, property, "border-image")) {
                setLonghand(entry, .border_image_source, parsed.source, at);
                setLonghand(entry, .border_image_slice, parsed.slice, at);
                setLonghand(entry, .border_image_width, parsed.width, at);
                setLonghand(entry, .border_image_outset, parsed.outset, at);
                setLonghand(entry, .border_image_repeat, parsed.repeat, at);
            } else {
                setLonghand(entry, .mask_border_source, parsed.source, at);
                setLonghand(entry, .mask_border_slice, parsed.slice, at);
                setLonghand(entry, .mask_border_width, parsed.width, at);
                setLonghand(entry, .mask_border_outset, parsed.outset, at);
                setLonghand(entry, .mask_border_repeat, parsed.repeat, at);
                setLonghand(entry, .mask_border_mode, parsed.mode, at);
            }
        } else {
            inline for (.{ "border-image", "mask-border" }) |owner| {
                const prefix = comptime underscored(owner);
                if (eql(u8, property, owner ++ "-source")) {
                    setLonghand(entry, @field(Longhands.Name, prefix ++ "_source"), values.borderSource() orelse return false, at);
                    return values.isEnd();
                }
                if (eql(u8, property, owner ++ "-slice")) {
                    setLonghand(entry, @field(Longhands.Name, prefix ++ "_slice"), values.slice() orelse return false, at);
                    return values.isEnd();
                }
                if (eql(u8, property, owner ++ "-width")) {
                    setLonghand(entry, @field(Longhands.Name, prefix ++ "_width"), values.imageWidths(true) orelse return false, at);
                    return values.isEnd();
                }
                if (eql(u8, property, owner ++ "-outset")) {
                    setLonghand(entry, @field(Longhands.Name, prefix ++ "_outset"), values.imageWidths(false) orelse return false, at);
                    return values.isEnd();
                }
                if (eql(u8, property, owner ++ "-repeat")) {
                    setLonghand(entry, @field(Longhands.Name, prefix ++ "_repeat"), values.imageRepeats() orelse return false, at);
                    return values.isEnd();
                }
            }
            if (eql(u8, property, "mask-border-mode")) {
                setLonghand(entry, .mask_border_mode, values.maybeKeyword(style.paint.MaskMode, &.{ .{ "alpha", .alpha }, .{ "luminance", .luminance } }) orelse return false, at);
            } else if (eql(u8, property, "object-fit")) {
                setLonghand(entry, .object_fit, values.maybeKeyword(pictures.Fit, &.{ .{ "fill", .fill }, .{ "contain", .contain }, .{ "cover", .cover }, .{ "none", .none }, .{ "scale-down", .scale_down } }) orelse return false, at);
            } else if (eql(u8, property, "object-position")) {
                setLonghand(entry, .object_position, values.anyPosition() orelse return false, at);
            } else if (eql(u8, property, "object-view-box")) {
                setLonghand(entry, .object_view_box, values.viewBox() orelse return false, at);
            } else if (eql(u8, property, "image-rendering")) {
                setLonghand(entry, .image_rendering, values.maybeKeyword(style.paint.Rendering, &.{
                    .{ "auto", .auto }, .{ "smooth", .smooth }, .{ "high-quality", .smooth }, .{ "pixelated", .pixelated }, .{ "crisp-edges", .crisp_edges },
                }) orelse return false, at);
            } else if (eql(u8, property, "clip")) {
                setLonghand(entry, .clip, values.clip() orelse return false, at);
            } else if (eql(u8, property, "image-orientation")) {
                setLonghand(entry, .image_orientation, values.maybeKeyword(pictures.Store.Turn, &.{ .{ "from-image", .from_image }, .{ "none", .none } }) orelse return false, at);
            } else if (eql(u8, property, "border-shape")) {
                setLonghand(entry, .border_shape, values.borderShape() orelse return false, at);
            } else if (std.mem.startsWith(u8, property, "corner-")) {
                if (!applyCornerShapes(entry, longhandsOf(property), values)) return false;
            } else return null;
        }
        return values.isEnd();
    }

    fn isPlaceItems(b: *const Builder, declaration_index: u32) bool {
        const name = b.sheet.declarations[declaration_index].property.text() orelse return false;
        return std.mem.eql(u8, name, "place-items");
    }

    /// `skipLonghand` for each of `names`, all of `Longhands.of_cascade`, that
    /// `entry` sets. A test of its own for each name, which a run-time class
    /// that sets one of them goes through in two instructions.
    inline fn skipLonghands(b: *Builder, entry: *const Entry, comptime names: []const Longhands.Name) void {
        comptime for (names) |name| {
            @setEvalBranchQuota(10 * names.len * Longhands.of_cascade.len);
            std.safety.assert(std.mem.findScalar(Longhands.Name, &Longhands.of_cascade, name) != null);
        };
        if (!entry.has_cascade_longhands) return;
        inline for (names) |name| {
            if (@field(entry.longhands, @tagName(name)) != null) b.skipLonghand(entry, name);
        }
    }

    /// Lists the declaration that set longhand `name` of `entry` last as
    /// waiting for context, once. Out of line, as few classes set one.
    noinline fn skipLonghand(b: *Builder, entry: *const Entry, name: Longhands.Name) void {
        b.skipOnce(entry.sources[@backingInt(name)]);
    }

    /// `skipLonghand` for each longhand that `rules` sets.
    noinline fn skipGapRules(b: *Builder, rules: *const GapRules) void {
        inline for (@typeInfo(GapLonghands).@"struct".field_names, rules.sources) |name, source| {
            if (@field(rules.longhands, name) != null) b.skipOnce(source);
        }
    }

    fn skipOnce(b: *Builder, source: u32) void {
        for (b.unmapped[0..b.unmapped_len]) |listed| {
            if (listed.declaration == source) return;
        }
        b.skip(source, .context);
    }

    /// `items` as a list that outlives the build: a constant in the
    /// compiler, and a copy in `data` at run time.
    fn keep(b: *Builder, comptime T: type, items: []const T) ?[]const T {
        if (@inComptime()) {
            const frozen = items[0..items.len].*;
            return &frozen;
        }
        return b.data.dupe(T, items) catch {
            b.is_out_of_memory = true;
            return null;
        };
    }

    /// `layers`, which `layersOf` made, with the images that it placed.
    fn keepLayers(b: *Builder, layers: []style.Background) ?[]const style.Background {
        for (layers) |*layer| {
            if (layer.image != .composed or layer.image.composed.* != .placed) continue;
            const kept = b.keepOne(style.paint.ComposedImage, layer.image.composed.*) orelse return null;
            layer.image = .{ .composed = kept };
        }
        return b.keep(style.Background, layers);
    }

    /// `value` as one that outlives the build, as `keep` keeps a list.
    fn keepOne(b: *Builder, comptime T: type, value: T) ?*const T {
        if (@inComptime()) {
            const frozen = value;
            return &frozen;
        }
        const made = b.data.create(T) catch {
            b.is_out_of_memory = true;
            return null;
        };
        made.* = value;
        return made;
    }

    /// Applies the declarations of the classes, then composes the longhands
    /// of each.
    fn finish(b: *Builder) void {
        // A class's font size first, with `font`, then its line height,
        // then its color, then the rest, each in the sheet's order, as the
        // cascade computes values, so that `em`, `lh` and `currentcolor`
        // see its own.
        const has_font = for (b.pending[0..b.pending_len]) |p| {
            if (b.isFont(p)) break true;
        } else false;
        for ([_]?[]const u8{ "font-size", "line-height", "color", null }) |phase| {
            for (b.pending[0..b.pending_len]) |p| {
                const name = b.sheet.declarations[p.declaration].property.text() orelse "";
                const phased = if (has_font and std.mem.eql(u8, name, "font")) "font-size" else name;
                const in_phase = if (phase) |early| std.mem.eql(u8, phased, early) else for ([_][]const u8{ "font-size", "line-height", "color" }) |early| {
                    if (std.mem.eql(u8, phased, early)) break false;
                } else true;
                if (!in_phase) continue;
                if (has_font and b.isBeforeFont(p, name)) continue;
                b.declaration(p.class, p.state, p.declaration);
            }
        }
        for (b.entries[0..b.len]) |*entry| b.compose(entry);
        std.mem.sort(Unmapped, b.unmapped[0..b.unmapped_len], {}, unmappedBefore);
    }

    fn unmappedBefore(_: void, a: Unmapped, c: Unmapped) bool {
        return a.declaration < c.declaration;
    }

    /// Whether the declaration of `p` is of `font`.
    fn isFont(b: *const Builder, p: Pending) bool {
        return b.sheet.declarations[p.declaration].property == comptime properties.lookup("font").?;
    }

    /// Whether the declaration of `p`, of the property `name`, sets what a
    /// later `font` of the same class and state sets again, which wins
    /// over it as a later declaration does. `font` applies with the font
    /// size, before the phases of the properties it sets past the size.
    fn isBeforeFont(b: *const Builder, p: Pending, name: []const u8) bool {
        const is_reset = for (reset_by_font) |reset| {
            if (std.mem.eql(u8, name, reset)) break true;
        } else false;
        if (!is_reset) return false;
        for (b.pending[0..b.pending_len]) |q| {
            if (q.declaration > p.declaration and q.class == p.class and q.state == p.state and b.isFont(q)) return true;
        }
        return false;
    }

    /// The properties that `font` sets past its size, by their names, as
    /// `applyFontShorthand` sets them.
    const reset_by_font = [_][]const u8{
        "line-height",             "font-family",          "font-style",              "font-weight",
        "font-stretch",            "font-width",           "font-variant",            "font-variant-caps",
        "font-variant-ligatures",  "font-variant-numeric", "font-variant-east-asian", "font-variant-position",
        "font-variant-alternates", "font-variant-emoji",   "font-feature-settings",   "font-variation-settings",
        "font-language-override",  "font-kerning",         "font-size-adjust",
    };
};

/// The properties of layout, 3D and overflow, which `Builder.applyLayout`
/// reads, by their names.
const Layout = enum {
    display,
    @"flex-direction",
    @"flex-wrap",
    @"flex-flow",
    order,
    @"flex-grow",
    @"flex-shrink",
    @"flex-basis",
    flex,
    gap,
    @"row-gap",
    @"column-gap",
    @"align-items",
    @"justify-items",
    @"place-items",
    @"align-self",
    @"justify-self",
    @"place-self",
    @"justify-content",
    @"align-content",
    @"place-content",
    margin,
    @"margin-top",
    @"margin-right",
    @"margin-bottom",
    @"margin-left",
    @"margin-block",
    @"margin-block-start",
    @"margin-block-end",
    @"margin-inline",
    @"margin-inline-start",
    @"margin-inline-end",
    @"min-width",
    @"min-height",
    @"max-width",
    @"max-height",
    @"aspect-ratio",
    @"contain-intrinsic-width",
    @"contain-intrinsic-height",
    @"contain-intrinsic-size",
    @"box-sizing",
    @"grid-template-columns",
    @"grid-template-rows",
    @"grid-template-areas",
    @"grid-template",
    grid,
    @"grid-auto-columns",
    @"grid-auto-rows",
    @"grid-auto-flow",
    @"grid-lanes",
    @"grid-lanes-direction",
    @"grid-lanes-pack",
    @"fit-tolerance",
    @"grid-column-start",
    @"grid-column-end",
    @"grid-row-start",
    @"grid-row-end",
    @"grid-column",
    @"grid-row",
    @"grid-area",
    overflow,
    @"overflow-x",
    @"overflow-y",
    transform,
    @"transform-origin",
    @"perspective-origin",
    @"transform-style",
    @"backface-visibility",
    perspective,
    position,
    top,
    right,
    bottom,
    left,
    inset,
    @"inset-block",
    @"inset-block-start",
    @"inset-block-end",
    @"inset-inline",
    @"inset-inline-start",
    @"inset-inline-end",
    @"z-index",
    float,
    clear,
    @"table-layout",
    @"border-collapse",
    @"border-spacing",
    @"caption-side",
    @"empty-cells",
};

/// Where a table cell's content sits for a `vertical-align` that places an
/// element on its line.
pub fn cellAlignOf(vertical_align: inline_layout.VerticalAlign) style.VerticalAlign {
    return switch (vertical_align.shift) {
        .top => .top,
        .bottom => .bottom,
        // A cell reads each other value but `middle` as `baseline`, as CSS 2.2
        // §17.5.3 says.
        else => if (vertical_align.alignment == .middle) .middle else .baseline,
    };
}

/// The longhands of `vertical-align` that `property` sets, or null for a
/// property that sets none.
fn alignPartsOf(property: []const u8) ?Class.Parts {
    const eql = std.mem.eql;
    if (eql(u8, property, "vertical-align")) return Class.all_align_parts;
    if (eql(u8, property, "alignment-baseline")) return .initOne(.alignment_baseline);
    if (eql(u8, property, "baseline-shift")) return .initOne(.baseline_shift);
    return if (eql(u8, property, "baseline-source")) .initOne(.baseline_source) else null;
}

/// Gives the class of `entry` the longhands of `parts` that `vertical_align`
/// holds, notes that it sets them, and gives a table cell of it where its
/// content sits by them.
fn setAlign(entry: *Entry, vertical_align: inline_layout.VerticalAlign, parts: Class.Parts) void {
    entry.class.parts.setUnion(parts);
    const merged = Class.mergeAlign(entry.class.line.vertical_align orelse .baseline, vertical_align, parts);
    entry.class.line.vertical_align = merged;
    entry.class.box.vertical_align = cellAlignOf(merged);
}

/// The mapping of `property`, a physical property zui maps.
fn mappingOf(property: []const u8) *const properties.Mapping {
    return properties.mapping(properties.lookup(property).?).?;
}

/// The longhands each property sets, by its name as
/// `properties.mapped` has it, or none for a property that sets fields of
/// the box alone.
pub fn longhandsOf(property: []const u8) []const Longhands.Name {
    if (logical.physicalOf(property)) |physical| return longhandsOf(physical);
    if (pair_longhands.get(property)) |names| return names;
    if (paint_longhands.get(property)) |names| return names;
    if (spacing_longhands.get(property)) |names| return names;
    if (motion_longhands.get(property)) |names| return names;
    if (std.mem.eql(u8, property, "visibility")) return &.{.visibility};
    if (std.mem.eql(u8, property, "pointer-events")) return &.{.pointer_events};
    if (std.mem.eql(u8, property, "scrollbar-width")) return &.{.scrollbar_width};
    if (std.mem.eql(u8, property, "scrollbar-color")) return &.{.scrollbar_color};
    if (std.mem.eql(u8, property, "scrollbar-gutter")) return &.{.scrollbar_gutter};
    if (clip_margin_longhands.get(property)) |names| return names;
    if (std.mem.eql(u8, property, "shape-outside")) return &.{.shape_outside};
    if (std.mem.eql(u8, property, "shape-margin")) return &.{.shape_margin};
    if (std.mem.eql(u8, property, "shape-image-threshold")) return &.{.shape_image_threshold};
    if (std.meta.stringToEnum(Scrolling, property)) |name| return name.longhands();
    if (std.meta.stringToEnum(Columnar, property)) |name| return name.longhands();
    const layout = std.meta.stringToEnum(Layout, property) orelse return &.{};
    return switch (layout) {
        .display => &.{ .display, .lanes_em },
        .@"flex-grow" => &.{.flex_grow},
        .@"flex-shrink" => &.{.flex_shrink},
        .@"flex-basis" => &.{.flex_basis},
        .flex => &.{ .flex_grow, .flex_shrink, .flex_basis },
        .gap => &.{ .row_gap, .column_gap },
        .@"row-gap" => &.{.row_gap},
        .@"column-gap" => &.{.column_gap},
        .@"align-items" => &.{.grid_align_items},
        .@"justify-items" => &.{.justify_items},
        .@"place-items" => &.{ .grid_align_items, .justify_items },
        .@"justify-content" => &.{.grid_justify_content},
        .@"align-content" => &.{.grid_align_content},
        .@"place-content" => &.{ .grid_align_content, .grid_justify_content },
        .margin => &.{ .margin_top, .margin_right, .margin_bottom, .margin_left },
        .@"margin-top", .@"margin-block-start" => &.{.margin_top},
        .@"margin-right", .@"margin-inline-end" => &.{.margin_right},
        .@"margin-bottom", .@"margin-block-end" => &.{.margin_bottom},
        .@"margin-left", .@"margin-inline-start" => &.{.margin_left},
        .@"margin-block" => &.{ .margin_top, .margin_bottom },
        .@"margin-inline" => &.{ .margin_left, .margin_right },
        .@"min-width" => &.{.min_width},
        .@"max-width" => &.{.max_width},
        .@"min-height" => &.{.min_height},
        .@"max-height" => &.{.max_height},
        .@"contain-intrinsic-width" => &.{.contain_intrinsic_width},
        .@"contain-intrinsic-height" => &.{.contain_intrinsic_height},
        .@"contain-intrinsic-size" => &.{ .contain_intrinsic_width, .contain_intrinsic_height },
        .@"grid-template-columns" => &.{.grid_template_columns},
        .@"grid-template-rows" => &.{.grid_template_rows},
        .@"grid-template-areas" => &.{.grid_template_areas},
        .@"grid-template" => &.{ .grid_template_rows, .grid_template_columns, .grid_template_areas },
        .grid => &.{ .grid_template_rows, .grid_template_columns, .grid_template_areas, .grid_auto_flow, .grid_auto_rows, .grid_auto_columns },
        .@"grid-auto-columns" => &.{.grid_auto_columns},
        .@"grid-auto-rows" => &.{.grid_auto_rows},
        .@"grid-auto-flow" => &.{.grid_auto_flow},
        .@"grid-lanes" => &.{ .grid_template_rows, .grid_template_columns, .grid_template_areas, .grid_lanes_direction },
        .@"grid-lanes-direction" => &.{.grid_lanes_direction},
        .@"grid-lanes-pack" => &.{.grid_lanes_pack},
        .@"fit-tolerance" => &.{.fit_tolerance},
        .@"grid-column-start" => &.{.grid_column_start},
        .@"grid-column-end" => &.{.grid_column_end},
        .@"grid-row-start" => &.{.grid_row_start},
        .@"grid-row-end" => &.{.grid_row_end},
        .@"grid-column" => &.{ .grid_column_start, .grid_column_end },
        .@"grid-row" => &.{ .grid_row_start, .grid_row_end },
        .@"grid-area" => &.{ .grid_row_start, .grid_column_start, .grid_row_end, .grid_column_end },
        .overflow => &.{ .overflow_x, .overflow_y },
        .@"overflow-x" => &.{.overflow_x},
        .@"overflow-y" => &.{.overflow_y},
        .top, .@"inset-block-start" => &.{.inset_top},
        .right, .@"inset-inline-end" => &.{.inset_right},
        .bottom, .@"inset-block-end" => &.{.inset_bottom},
        .left, .@"inset-inline-start" => &.{.inset_left},
        .inset => &.{ .inset_top, .inset_right, .inset_bottom, .inset_left },
        .@"inset-block" => &.{ .inset_top, .inset_bottom },
        .@"inset-inline" => &.{ .inset_left, .inset_right },
        else => &.{},
    };
}

/// The longhands of css-gaps-1 that a declaration of `property` sets, none for
/// a property of another specification.
pub fn gapLonghandsOf(property: []const u8) []const GapLonghands.Name {
    const rule = GapRule.parse(property) orelse return &.{};
    return rule.longhands();
}

/// The longhands that the flow-relative shorthands of both sides of an
/// axis set, those of their two sides under `ltr`, as `longhandsOf` reads
/// them. The widths are parts of a field, which no longhand holds.
const pair_longhands = std.StaticStringMap([]const Longhands.Name).initComptime(.{
    .{ "border-block", &[_]Longhands.Name{ .border_top_style, .border_top_color, .border_bottom_style, .border_bottom_color } },
    .{ "border-inline", &[_]Longhands.Name{ .border_left_style, .border_left_color, .border_right_style, .border_right_color } },
    .{ "border-block-style", &[_]Longhands.Name{ .border_top_style, .border_bottom_style } },
    .{ "border-inline-style", &[_]Longhands.Name{ .border_left_style, .border_right_style } },
    .{ "border-block-color", &[_]Longhands.Name{ .border_top_color, .border_bottom_color } },
    .{ "border-inline-color", &[_]Longhands.Name{ .border_left_color, .border_right_color } },
    .{ "overflow-clip-margin-block", &[_]Longhands.Name{ .overflow_clip_margin_top, .overflow_clip_margin_bottom } },
    .{ "overflow-clip-margin-inline", &[_]Longhands.Name{ .overflow_clip_margin_left, .overflow_clip_margin_right } },
});

/// The longhands of `overflow-clip-margin` and of its physical sides, as
/// `longhandsOf` reads them.
const clip_margin_longhands = std.StaticStringMap([]const Longhands.Name).initComptime(.{
    .{ "overflow-clip-margin", &Longhands.of_clip_margin },
    .{ "overflow-clip-margin-top", &[_]Longhands.Name{.overflow_clip_margin_top} },
    .{ "overflow-clip-margin-right", &[_]Longhands.Name{.overflow_clip_margin_right} },
    .{ "overflow-clip-margin-bottom", &[_]Longhands.Name{.overflow_clip_margin_bottom} },
    .{ "overflow-clip-margin-left", &[_]Longhands.Name{.overflow_clip_margin_left} },
});

/// The longhands that the properties of paint set, as `longhandsOf` reads
/// them.
const paint_longhands = std.StaticStringMap([]const Longhands.Name).initComptime(.{
    .{ "border", &[_]Longhands.Name{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color } },
    .{ "border-style", &[_]Longhands.Name{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style } },
    .{ "border-top", &[_]Longhands.Name{ .border_top_style, .border_top_color } },
    .{ "border-right", &[_]Longhands.Name{ .border_right_style, .border_right_color } },
    .{ "border-bottom", &[_]Longhands.Name{ .border_bottom_style, .border_bottom_color } },
    .{ "border-left", &[_]Longhands.Name{ .border_left_style, .border_left_color } },
    .{ "border-top-style", &[_]Longhands.Name{.border_top_style} },
    .{ "border-right-style", &[_]Longhands.Name{.border_right_style} },
    .{ "border-bottom-style", &[_]Longhands.Name{.border_bottom_style} },
    .{ "border-left-style", &[_]Longhands.Name{.border_left_style} },
    .{ "border-color", &[_]Longhands.Name{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color } },
    .{ "border-top-color", &[_]Longhands.Name{.border_top_color} },
    .{ "border-right-color", &[_]Longhands.Name{.border_right_color} },
    .{ "border-bottom-color", &[_]Longhands.Name{.border_bottom_color} },
    .{ "border-left-color", &[_]Longhands.Name{.border_left_color} },
    .{ "background", &[_]Longhands.Name{ .background_image, .background_size, .background_position, .background_repeat, .background_clip, .background_origin, .background_attachment, .background_position_x, .background_position_y } },
    .{ "background-image", &[_]Longhands.Name{.background_image} },
    .{ "background-size", &[_]Longhands.Name{.background_size} },
    .{ "background-position", &[_]Longhands.Name{ .background_position, .background_position_x, .background_position_y } },
    .{ "background-repeat", &[_]Longhands.Name{.background_repeat} },
    .{ "background-clip", &[_]Longhands.Name{.background_clip} },
    .{ "background-origin", &[_]Longhands.Name{.background_origin} },
    .{ "outline", &[_]Longhands.Name{ .outline_width, .outline_style, .outline_color } },
    .{ "outline-width", &[_]Longhands.Name{.outline_width} },
    .{ "outline-style", &[_]Longhands.Name{.outline_style} },
    .{ "outline-color", &[_]Longhands.Name{.outline_color} },
    .{ "outline-offset", &[_]Longhands.Name{.outline_offset} },
    .{ "mask-image", &[_]Longhands.Name{.mask_image} },
    .{ "mask-size", &[_]Longhands.Name{.mask_size} },
    .{ "mask-position", &[_]Longhands.Name{.mask_position} },
    .{ "mask-repeat", &[_]Longhands.Name{.mask_repeat} },
    .{ "mask", &[_]Longhands.Name{ .mask_image, .mask_size, .mask_position, .mask_repeat, .mask_clip, .mask_origin, .mask_mode, .mask_composite } },
    .{ "mask-clip", &[_]Longhands.Name{.mask_clip} },
    .{ "mask-origin", &[_]Longhands.Name{.mask_origin} },
    .{ "mask-mode", &[_]Longhands.Name{.mask_mode} },
    .{ "mask-composite", &[_]Longhands.Name{.mask_composite} },
    .{ "background-attachment", &[_]Longhands.Name{.background_attachment} },
    .{ "background-blend-mode", &[_]Longhands.Name{.background_blend_mode} },
    .{ "background-position-x", &[_]Longhands.Name{.background_position_x} },
    .{ "background-position-y", &[_]Longhands.Name{.background_position_y} },
    .{ "border-image", &[_]Longhands.Name{ .border_image_source, .border_image_slice, .border_image_width, .border_image_outset, .border_image_repeat } },
    .{ "border-image-source", &[_]Longhands.Name{.border_image_source} },
    .{ "border-image-slice", &[_]Longhands.Name{.border_image_slice} },
    .{ "border-image-width", &[_]Longhands.Name{.border_image_width} },
    .{ "border-image-outset", &[_]Longhands.Name{.border_image_outset} },
    .{ "border-image-repeat", &[_]Longhands.Name{.border_image_repeat} },
    .{ "mask-border", &[_]Longhands.Name{ .mask_border_source, .mask_border_slice, .mask_border_width, .mask_border_outset, .mask_border_repeat, .mask_border_mode } },
    .{ "mask-border-source", &[_]Longhands.Name{.mask_border_source} },
    .{ "mask-border-slice", &[_]Longhands.Name{.mask_border_slice} },
    .{ "mask-border-width", &[_]Longhands.Name{.mask_border_width} },
    .{ "mask-border-outset", &[_]Longhands.Name{.mask_border_outset} },
    .{ "mask-border-repeat", &[_]Longhands.Name{.mask_border_repeat} },
    .{ "mask-border-mode", &[_]Longhands.Name{.mask_border_mode} },
    .{ "object-fit", &[_]Longhands.Name{.object_fit} },
    .{ "object-position", &[_]Longhands.Name{.object_position} },
    .{ "object-view-box", &[_]Longhands.Name{.object_view_box} },
    .{ "image-rendering", &[_]Longhands.Name{.image_rendering} },
    .{ "clip", &[_]Longhands.Name{.clip} },
    .{ "image-orientation", &[_]Longhands.Name{.image_orientation} },
    .{ "isolation", &[_]Longhands.Name{.isolation} },
    .{ "corner-shape", &[_]Longhands.Name{ .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape } },
    .{ "border-shape", &[_]Longhands.Name{.border_shape} },
    .{ "corner", &[_]Longhands.Name{ .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape } },
    .{ "corner-top", &[_]Longhands.Name{ .corner_top_left_shape, .corner_top_right_shape } },
    .{ "corner-right", &[_]Longhands.Name{ .corner_top_right_shape, .corner_bottom_right_shape } },
    .{ "corner-bottom", &[_]Longhands.Name{ .corner_bottom_left_shape, .corner_bottom_right_shape } },
    .{ "corner-left", &[_]Longhands.Name{ .corner_top_left_shape, .corner_bottom_left_shape } },
    .{ "corner-top-left", &[_]Longhands.Name{.corner_top_left_shape} },
    .{ "corner-top-right", &[_]Longhands.Name{.corner_top_right_shape} },
    .{ "corner-bottom-right", &[_]Longhands.Name{.corner_bottom_right_shape} },
    .{ "corner-bottom-left", &[_]Longhands.Name{.corner_bottom_left_shape} },
    .{ "corner-top-shape", &[_]Longhands.Name{ .corner_top_left_shape, .corner_top_right_shape } },
    .{ "corner-right-shape", &[_]Longhands.Name{ .corner_top_right_shape, .corner_bottom_right_shape } },
    .{ "corner-bottom-shape", &[_]Longhands.Name{ .corner_bottom_left_shape, .corner_bottom_right_shape } },
    .{ "corner-left-shape", &[_]Longhands.Name{ .corner_top_left_shape, .corner_bottom_left_shape } },
    .{ "corner-top-left-shape", &[_]Longhands.Name{.corner_top_left_shape} },
    .{ "corner-top-right-shape", &[_]Longhands.Name{.corner_top_right_shape} },
    .{ "corner-bottom-right-shape", &[_]Longhands.Name{.corner_bottom_right_shape} },
    .{ "corner-bottom-left-shape", &[_]Longhands.Name{.corner_bottom_left_shape} },
    .{ "text-decoration", &[_]Longhands.Name{ .text_decoration_line, .text_decoration_style, .text_decoration_color, .text_decoration_thickness } },
    .{ "text-decoration-line", &[_]Longhands.Name{.text_decoration_line} },
    .{ "text-decoration-style", &[_]Longhands.Name{.text_decoration_style} },
    .{ "text-decoration-color", &[_]Longhands.Name{.text_decoration_color} },
    .{ "text-decoration-thickness", &[_]Longhands.Name{.text_decoration_thickness} },
    .{ "text-decoration-inset", &[_]Longhands.Name{.text_decoration_inset} },
    .{ "text-underline-offset", &[_]Longhands.Name{.text_underline_offset} },
    .{ "text-underline-position", &[_]Longhands.Name{.text_underline_position} },
    .{ "text-decoration-skip-ink", &[_]Longhands.Name{.text_decoration_skip_ink} },
    .{ "text-shadow", &[_]Longhands.Name{.text_shadow} },
});

/// The properties of scrolling, by their names in CSS, shorthands and
/// flow-relative sides among them, as `Layout` names those of layout.
const Scrolling = enum {
    @"scroll-behavior",
    @"overscroll-behavior",
    @"overscroll-behavior-x",
    @"overscroll-behavior-y",
    @"overscroll-behavior-inline",
    @"overscroll-behavior-block",
    @"scroll-snap-type",
    @"scroll-snap-align",
    @"scroll-snap-stop",
    @"scroll-padding",
    @"scroll-padding-top",
    @"scroll-padding-right",
    @"scroll-padding-bottom",
    @"scroll-padding-left",
    @"scroll-padding-block",
    @"scroll-padding-block-start",
    @"scroll-padding-block-end",
    @"scroll-padding-inline",
    @"scroll-padding-inline-start",
    @"scroll-padding-inline-end",
    @"scroll-margin",
    @"scroll-margin-top",
    @"scroll-margin-right",
    @"scroll-margin-bottom",
    @"scroll-margin-left",
    @"scroll-margin-block",
    @"scroll-margin-block-start",
    @"scroll-margin-block-end",
    @"scroll-margin-inline",
    @"scroll-margin-inline-start",
    @"scroll-margin-inline-end",

    /// The longhands the property sets, as `longhandsOf` reads them.
    fn longhands(name: Scrolling) []const Longhands.Name {
        return switch (name) {
            .@"scroll-behavior" => &.{.scroll_behavior},
            .@"overscroll-behavior" => &.{ .overscroll_behavior_x, .overscroll_behavior_y },
            .@"overscroll-behavior-x", .@"overscroll-behavior-inline" => &.{.overscroll_behavior_x},
            .@"overscroll-behavior-y", .@"overscroll-behavior-block" => &.{.overscroll_behavior_y},
            .@"scroll-snap-type" => &.{.scroll_snap_type},
            .@"scroll-snap-align" => &.{.scroll_snap_align},
            .@"scroll-snap-stop" => &.{.scroll_snap_stop},
            .@"scroll-padding" => &.{ .scroll_padding_top, .scroll_padding_right, .scroll_padding_bottom, .scroll_padding_left },
            .@"scroll-padding-block" => &.{ .scroll_padding_top, .scroll_padding_bottom },
            .@"scroll-padding-inline" => &.{ .scroll_padding_left, .scroll_padding_right },
            .@"scroll-padding-top", .@"scroll-padding-block-start" => &.{.scroll_padding_top},
            .@"scroll-padding-right", .@"scroll-padding-inline-end" => &.{.scroll_padding_right},
            .@"scroll-padding-bottom", .@"scroll-padding-block-end" => &.{.scroll_padding_bottom},
            .@"scroll-padding-left", .@"scroll-padding-inline-start" => &.{.scroll_padding_left},
            .@"scroll-margin" => &.{ .scroll_margin_top, .scroll_margin_right, .scroll_margin_bottom, .scroll_margin_left },
            .@"scroll-margin-block" => &.{ .scroll_margin_top, .scroll_margin_bottom },
            .@"scroll-margin-inline" => &.{ .scroll_margin_left, .scroll_margin_right },
            .@"scroll-margin-top", .@"scroll-margin-block-start" => &.{.scroll_margin_top},
            .@"scroll-margin-right", .@"scroll-margin-inline-end" => &.{.scroll_margin_right},
            .@"scroll-margin-bottom", .@"scroll-margin-block-end" => &.{.scroll_margin_bottom},
            .@"scroll-margin-left", .@"scroll-margin-inline-start" => &.{.scroll_margin_left},
        };
    }
};

/// The properties of columns, breaks and the lines of a flex container, by
/// their names in CSS, as `Layout` names those of layout. css-break-3 §3.4 keeps the `page-break-*` names
/// as shorthands of the others.
const Columnar = enum {
    @"column-width",
    @"column-count",
    columns,
    @"column-fill",
    @"column-height",
    @"column-wrap",
    @"column-span",
    @"break-before",
    @"break-after",
    @"break-inside",
    @"page-break-before",
    @"page-break-after",
    @"page-break-inside",
    orphans,
    widows,
    @"box-decoration-break",
    @"flex-line-count",

    /// The longhands the property sets, as `longhandsOf` reads them.
    fn longhands(name: Columnar) []const Longhands.Name {
        return switch (name) {
            .@"column-width" => &.{ .column_width, .column_em },
            .@"column-count" => &.{ .column_count, .column_em },
            .columns => &.{ .column_width, .column_count, .column_em, .column_height },
            .@"column-fill" => &.{.column_fill},
            .@"column-height" => &.{.column_height},
            .@"column-wrap" => &.{.column_wrap},
            .@"column-span" => &.{.column_span},
            .@"break-before", .@"page-break-before" => &.{.break_before},
            .@"break-after", .@"page-break-after" => &.{.break_after},
            .@"break-inside", .@"page-break-inside" => &.{.break_inside},
            .orphans => &.{.orphans},
            .widows => &.{.widows},
            .@"box-decoration-break" => &.{.box_decoration_break},
            .@"flex-line-count" => &.{.flex_line_count},
        };
    }
};

/// A property of css-gaps-1: which axes it sets, and which part of their
/// lines.
const GapRule = struct {
    axes: Axes,
    part: Part,

    const Axes = enum {
        column,
        row,
        both,

        const all = [_]Axes{ .column, .row };

        fn holds(axes: Axes, axis: Axes) bool {
            return axes == .both or axes == axis;
        }
    };

    /// Named as the property is after `column-rule-`, `row-rule-` or `rule-`.
    const Part = enum {
        /// The shorthand of the width, the style and the color.
        line,
        width,
        style,
        color,
        @"break",
        @"visibility-items",
        inset,
        @"inset-cap",
        @"inset-junction",
        @"inset-start",
        @"inset-end",
        @"inset-cap-start",
        @"inset-cap-end",
        @"inset-junction-start",
        @"inset-junction-end",
        overlap,

        /// The longhands of an axis that it sets, after `column_rule_` or
        /// `row_rule_`.
        fn ends(comptime part: Part) []const []const u8 {
            return switch (part) {
                .line => &.{ "width", "style", "color" },
                .@"visibility-items" => &.{"visibility_items"},
                .inset => &.{ "inset_cap_start", "inset_cap_end", "inset_junction_start", "inset_junction_end" },
                .@"inset-cap" => &.{ "inset_cap_start", "inset_cap_end" },
                .@"inset-junction" => &.{ "inset_junction_start", "inset_junction_end" },
                .@"inset-start" => &.{ "inset_cap_start", "inset_junction_start" },
                .@"inset-end" => &.{ "inset_cap_end", "inset_junction_end" },
                .overlap => &.{},
                else => &.{underscored(@tagName(part))},
            };
        }
    };

    fn parse(property: []const u8) ?GapRule {
        const prefixes = [_]struct { []const u8, Axes }{ .{ "column-rule", .column }, .{ "row-rule", .row }, .{ "rule", .both } };
        for (prefixes) |prefix| {
            const rest = std.mem.cutPrefix(u8, property, prefix[0]) orelse continue;
            if (rest.len == 0) return .{ .axes = prefix[1], .part = .line };
            if (rest[0] != '-') return null;
            const part = std.meta.stringToEnum(Part, rest[1..]) orelse return null;
            if (part == .line or (part == .overlap and prefix[1] != .both)) return null;
            return .{ .axes = prefix[1], .part = part };
        }
        return null;
    }

    fn longhands(rule: GapRule) []const GapLonghands.Name {
        switch (rule.part) {
            .overlap => return &.{.rule_overlap},
            inline else => |part| switch (rule.axes) {
                inline else => |axes| return comptime names: {
                    var found: []const GapLonghands.Name = if (part == .line or part == .style) &.{.gap_ink} else &.{};
                    for (Axes.all) |axis| {
                        if (!axes.holds(axis)) continue;
                        for (part.ends()) |end| found = found ++ [_]GapLonghands.Name{@field(GapLonghands.Name, @tagName(axis) ++ "_rule_" ++ end)};
                    }
                    break :names found;
                },
            },
        }
    }
};

/// The longhands that the individual transforms, the motion path and the
/// anchors set, as `longhandsOf` reads them.
const motion_longhands = std.StaticStringMap([]const Longhands.Name).initComptime(.{
    .{ "translate", &[_]Longhands.Name{.translate} },
    .{ "rotate", &[_]Longhands.Name{.rotate} },
    .{ "scale", &[_]Longhands.Name{.scale} },
    .{ "transform-box", &[_]Longhands.Name{.transform_box} },
    .{ "will-change", &[_]Longhands.Name{.will_change} },
    .{ "view-transition-name", &[_]Longhands.Name{.view_transition_name} },
    .{ "zoom", &[_]Longhands.Name{.zoom} },
    .{ "offset", &[_]Longhands.Name{ .offset_position, .offset_path, .offset_distance, .offset_rotate, .offset_anchor } },
    .{ "offset-path", &[_]Longhands.Name{.offset_path} },
    .{ "offset-distance", &[_]Longhands.Name{.offset_distance} },
    .{ "offset-rotate", &[_]Longhands.Name{.offset_rotate} },
    .{ "offset-anchor", &[_]Longhands.Name{.offset_anchor} },
    .{ "offset-position", &[_]Longhands.Name{.offset_position} },
    .{ "anchor-name", &[_]Longhands.Name{.anchor_name} },
    .{ "anchor-scope", &[_]Longhands.Name{.anchor_scope} },
    .{ "position-anchor", &[_]Longhands.Name{.position_anchor} },
    .{ "position-area", &[_]Longhands.Name{.position_area} },
    .{ "position-try", &[_]Longhands.Name{ .position_try_fallbacks, .position_try_order } },
    .{ "position-try-fallbacks", &[_]Longhands.Name{.position_try_fallbacks} },
    .{ "position-try-order", &[_]Longhands.Name{.position_try_order} },
    .{ "position-visibility", &[_]Longhands.Name{.position_visibility} },
});

/// The longhands that the properties of the spacing and the case of text
/// set, as `longhandsOf` reads them.
const spacing_longhands = std.StaticStringMap([]const Longhands.Name).initComptime(.{
    .{ "letter-spacing", &[_]Longhands.Name{.letter_spacing} },
    .{ "word-spacing", &[_]Longhands.Name{.word_spacing} },
    .{ "text-autospace", &[_]Longhands.Name{.text_autospace} },
    .{ "text-autospace-size", &[_]Longhands.Name{.text_autospace_size} },
    .{ "hanging-punctuation", &[_]Longhands.Name{.hanging_punctuation} },
    .{ "text-fit", &[_]Longhands.Name{.text_fit} },
    .{ "dominant-baseline", &[_]Longhands.Name{.dominant_baseline} },
    .{ "ruby-position", &[_]Longhands.Name{.ruby_position} },
    .{ "ruby-align", &[_]Longhands.Name{.ruby_align} },
    .{ "ruby-overhang", &[_]Longhands.Name{.ruby_overhang} },
    .{ "writing-mode", &[_]Longhands.Name{.writing_mode} },
    .{ "text-orientation", &[_]Longhands.Name{.text_orientation} },
    .{ "text-combine-upright", &[_]Longhands.Name{.text_combine_upright} },
    .{ "text-indent", &[_]Longhands.Name{.text_indent} },
    .{ "tab-size", &[_]Longhands.Name{.tab_size} },
    .{ "text-transform", &[_]Longhands.Name{.text_transform} },
    .{ "font", &[_]Longhands.Name{ .font_family, .font_style, .font_stretch, .font_variant_caps, .font_feature_settings, .font_variation_settings, .font_size_adjust, .font_kerning, .font_variant_alternates, .font_variant_east_asian, .font_variant_emoji, .font_variant_ligatures, .font_variant_numeric, .font_variant_position, .font_language_override } },
    .{ "font-family", &[_]Longhands.Name{.font_family} },
    .{ "font-style", &[_]Longhands.Name{.font_style} },
    .{ "font-stretch", &[_]Longhands.Name{.font_stretch} },
    .{ "font-width", &[_]Longhands.Name{.font_stretch} },
    .{ "font-palette", &[_]Longhands.Name{.font_palette} },
    .{ "font-size-adjust", &[_]Longhands.Name{.font_size_adjust} },
    .{ "font-feature-settings", &[_]Longhands.Name{.font_feature_settings} },
    .{ "font-variation-settings", &[_]Longhands.Name{.font_variation_settings} },
    .{ "font-variant", &[_]Longhands.Name{ .font_variant_ligatures, .font_variant_caps, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_variant_alternates, .font_variant_emoji } },
    .{ "font-variant-ligatures", &[_]Longhands.Name{.font_variant_ligatures} },
    .{ "font-variant-caps", &[_]Longhands.Name{.font_variant_caps} },
    .{ "font-variant-numeric", &[_]Longhands.Name{.font_variant_numeric} },
    .{ "font-variant-east-asian", &[_]Longhands.Name{.font_variant_east_asian} },
    .{ "font-variant-position", &[_]Longhands.Name{.font_variant_position} },
    .{ "font-kerning", &[_]Longhands.Name{.font_kerning} },
    .{ "font-synthesis", &[_]Longhands.Name{ .font_synthesis_weight, .font_synthesis_style, .font_synthesis_small_caps, .font_synthesis_position } },
    .{ "font-synthesis-weight", &[_]Longhands.Name{.font_synthesis_weight} },
    .{ "font-synthesis-style", &[_]Longhands.Name{.font_synthesis_style} },
    .{ "font-synthesis-small-caps", &[_]Longhands.Name{.font_synthesis_small_caps} },
    .{ "font-synthesis-position", &[_]Longhands.Name{.font_synthesis_position} },
    .{ "font-variant-alternates", &[_]Longhands.Name{.font_variant_alternates} },
    .{ "font-variant-emoji", &[_]Longhands.Name{.font_variant_emoji} },
    .{ "font-language-override", &[_]Longhands.Name{.font_language_override} },
    .{ "text-box", &[_]Longhands.Name{ .text_box_trim, .text_box_edge } },
    .{ "text-box-trim", &[_]Longhands.Name{.text_box_trim} },
    .{ "text-box-edge", &[_]Longhands.Name{.text_box_edge} },
    .{ "white-space", &[_]Longhands.Name{ .white_space_collapse, .text_wrap_mode, .white_space_trim } },
    .{ "white-space-trim", &[_]Longhands.Name{.white_space_trim} },
    .{ "wrap-inside", &[_]Longhands.Name{.wrap_inside} },
    .{ "white-space-collapse", &[_]Longhands.Name{.white_space_collapse} },
    .{ "text-wrap", &[_]Longhands.Name{ .text_wrap_mode, .text_wrap_style } },
    .{ "text-wrap-mode", &[_]Longhands.Name{.text_wrap_mode} },
    .{ "text-wrap-style", &[_]Longhands.Name{.text_wrap_style} },
    .{ "overflow-wrap", &[_]Longhands.Name{.overflow_wrap} },
    .{ "word-break", &[_]Longhands.Name{.word_break} },
    .{ "line-break", &[_]Longhands.Name{.line_break} },
    .{ "hyphens", &[_]Longhands.Name{.hyphens} },
    .{ "text-align", &[_]Longhands.Name{.text_align_last} },
    .{ "text-align-last", &[_]Longhands.Name{.text_align_last} },
    .{ "text-justify", &[_]Longhands.Name{.text_justify} },
    .{ "text-overflow", &[_]Longhands.Name{ .text_overflow, .text_overflow_strings } },
    .{ "text-emphasis", &[_]Longhands.Name{ .text_emphasis_style, .text_emphasis_color } },
    .{ "text-emphasis-style", &[_]Longhands.Name{.text_emphasis_style} },
    .{ "text-emphasis-color", &[_]Longhands.Name{.text_emphasis_color} },
    .{ "text-emphasis-position", &[_]Longhands.Name{.text_emphasis_position} },
    .{ "text-emphasis-skip", &[_]Longhands.Name{.text_emphasis_skip} },
    .{ "-webkit-text-fill-color", &[_]Longhands.Name{.text_fill_color} },
    .{ "line-clamp", &[_]Longhands.Name{ .line_clamp, .block_ellipsis, .continues } },
    .{ "-webkit-line-clamp", &[_]Longhands.Name{ .line_clamp, .block_ellipsis, .continues } },
    .{ "block-ellipsis", &[_]Longhands.Name{.block_ellipsis} },
    .{ "continue", &[_]Longhands.Name{.continues} },
    .{ "-webkit-box-orient", &[_]Longhands.Name{.box_orient} },
    .{ "max-lines", &[_]Longhands.Name{.line_clamp} },
});

/// Swaps the two sides or corners that `property`, a flow-relative property
/// of both, set in the initial flow, for one whose values go the other way
/// round (`logical.Turned.is_reversed`).
fn swapSides(entry: *Entry, property: []const u8) void {
    if (logical.physicalOf(property)) |physical| {
        if (corners.of(physical)) |set| swapRadii(entry, set.corners);
    } else if (std.mem.startsWith(u8, property, "padding-")) {
        if (entry.class.box.padding) |*padding| swapEdges(f32, padding, property);
        swapEdges(f32, &entry.lengths.padding, property);
        swapEdges(?*const style.Calculation, &entry.lengths.calculations.padding, property);
    } else if (std.mem.startsWith(u8, property, "border-") and std.mem.endsWith(u8, property, "-width")) {
        if (entry.class.box.border.widths) |*widths| swapEdges(f32, widths, property);
    }
    const names = longhandsOf(property);
    if (names.len != 2) return;
    const l = &entry.longhands;
    inline for (side_pairs) |pair| {
        if (names[0] == pair[0] and names[1] == pair[1]) {
            std.mem.swap(@FieldType(Longhands, @tagName(pair[0])), &@field(l, @tagName(pair[0])), &@field(l, @tagName(pair[1])));
            std.mem.swap(u32, &entry.sources[@backingInt(pair[0])], &entry.sources[@backingInt(pair[1])]);
        }
    }
}

/// Swaps the two sides of `edges`, whose sides are of `T`, along the axis
/// that `property` names.
fn swapEdges(comptime T: type, edges: anytype, property: []const u8) void {
    if (std.mem.endsWith(u8, property, "inline") or std.mem.find(u8, property, "-inline-") != null)
        std.mem.swap(T, &edges.left, &edges.right)
    else
        std.mem.swap(T, &edges.top, &edges.bottom);
}

/// The two longhands that a flow-relative property of two sides or corners
/// sets, in the order it sets them.
const side_pairs = pairs: {
    const families = [_][4]Longhands.Name{
        .{ .margin_top, .margin_bottom, .margin_left, .margin_right },
        .{ .inset_top, .inset_bottom, .inset_left, .inset_right },
        .{ .border_top_style, .border_bottom_style, .border_left_style, .border_right_style },
        .{ .border_top_color, .border_bottom_color, .border_left_color, .border_right_color },
        .{ .scroll_margin_top, .scroll_margin_bottom, .scroll_margin_left, .scroll_margin_right },
        .{ .scroll_padding_top, .scroll_padding_bottom, .scroll_padding_left, .scroll_padding_right },
        .{ .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_left_shape, .corner_bottom_right_shape },
        .{ .corner_top_left_shape, .corner_bottom_left_shape, .corner_top_right_shape, .corner_bottom_right_shape },
    };
    var pairs: [2 * families.len][2]Longhands.Name = undefined;
    for (families, 0..) |family, i| {
        pairs[2 * i] = family[0..2].*;
        pairs[2 * i + 1] = family[2..4].*;
    }
    break :pairs pairs;
};

fn swapRadii(entry: *Entry, pair: []const Corner) void {
    const a = @backingInt(pair[0]);
    const b = @backingInt(pair[1]);
    if (entry.longhands.corner_radii) |*held| std.mem.swap(style.paint.Contour.AnyRadius, &held[a], &held[b]);
    const radii = &(entry.class.box.radius orelse return);
    var lengths = [4]f32{ radii.top_left, radii.top_right, radii.bottom_right, radii.bottom_left };
    std.mem.swap(f32, &lengths[a], &lengths[b]);
    radii.* = .{ .top_left = lengths[0], .top_right = lengths[1], .bottom_right = lengths[2], .bottom_left = lengths[3] };
}

fn applyPair(entry: *Entry, pair: logical.Pair, values: *Values) bool {
    const prefix = "border-";
    const start = sideOf(pair.start[prefix.len..std.mem.findScalarLast(u8, pair.start, '-').?]).?;
    const end = sideOf(pair.end[prefix.len..std.mem.findScalarLast(u8, pair.end, '-').?]).?;
    const at = values.declaration;
    if (std.mem.endsWith(u8, pair.start, "-width")) {
        const first = values.lineWidth() orelse return false;
        const second = if (values.isEnd()) first else values.lineWidth() orelse return false;
        if (!values.isEnd()) return false;
        var widths = entry.class.box.border.widths orelse geometry.Edges{};
        start.set(&widths, first);
        end.set(&widths, second);
        entry.class.box.border.widths = widths;
        return true;
    }
    if (std.mem.endsWith(u8, pair.start, "-style")) {
        const first = values.borderStyle() orelse return false;
        const second = if (values.isEnd()) first else values.borderStyle() orelse return false;
        for ([_]Side{ start, end }, [_]style.BorderStyle{ first, second }) |side, named| switch (side) {
            inline else => |tag| setLonghand(entry, @field(Longhands.Name, "border_" ++ @tagName(tag) ++ "_style"), named, at),
        };
        return true;
    }
    const first = values.color() orelse return false;
    const second = if (values.isEnd()) first else values.color() orelse return false;
    for ([_]Side{ start, end }, [_]Color{ first, second }) |side, color| switch (side) {
        inline else => |tag| setLonghand(entry, @field(Longhands.Name, "border_" ++ @tagName(tag) ++ "_color"), @as(?Color, color), at),
    };
    return true;
}

/// Sets longhand `name` of `entry` from the declaration at `declaration`.
fn setLonghand(entry: *Entry, comptime name: Longhands.Name, value: @typeInfo(@FieldType(Longhands, @tagName(name))).optional.child, declaration: u32) void {
    @field(entry.longhands, @tagName(name)) = value;
    entry.sources[@backingInt(name)] = declaration;
    if (comptime std.mem.findScalar(Longhands.Name, &Longhands.of_grid, name) != null) entry.has_grid_longhands = true;
    if (comptime std.mem.findScalar(Longhands.Name, &Longhands.of_cascade, name) != null) entry.has_cascade_longhands = true;
}

/// Unsets the longhands that `declaration` set before the end of its value
/// turned out not to read.
fn takeBack(entry: *Entry, declaration: u32) void {
    inline for (@typeInfo(Longhands).@"struct".field_names, 0..) |name, i| {
        if (entry.sources[i] == declaration) @field(entry.longhands, name) = null;
    }
}

/// Empties the lists of places across and down of a background, which
/// `background-position` sets with the pair of each place.
fn resetPositionAxes(entry: *Entry, declaration: u32) void {
    setLonghand(entry, .background_position_x, &.{}, declaration);
    setLonghand(entry, .background_position_y, &.{}, declaration);
}

/// A property's name with `_` for `-`, as the names of `Longhands` have it.
fn underscored(comptime name: []const u8) []const u8 {
    comptime {
        var result: [name.len]u8 = name[0..name.len].*;
        std.mem.replaceScalar(u8, &result, '-', '_');
        const final = result;
        return &final;
    }
}

/// The keywords of `background-attachment`.
const attachment_keywords = [_]struct { []const u8, style.paint.Attachment }{ .{ "scroll", .scroll }, .{ "fixed", .fixed }, .{ "local", .local } };

/// The keywords of `mask-mode`.
const mask_mode_keywords = [_]struct { []const u8, style.paint.MaskMode }{ .{ "match-source", .match_source }, .{ "alpha", .alpha }, .{ "luminance", .luminance } };

/// The keywords of `mask-composite`.
const composite_keywords = [_]struct { []const u8, style.paint.Composite }{ .{ "add", .add }, .{ "subtract", .subtract }, .{ "intersect", .intersect }, .{ "exclude", .exclude } };

/// How an element of `mix-blend-mode: blend` and `isolation: isolation`
/// mixes: a mode other than `normal` isolates by itself.
pub fn isolated(blend: style.Blend, isolation: style.Blend) style.Blend {
    return if (blend == .normal) isolation else blend;
}

/// The keywords of a blend mode of compositing-1.
const blend_keywords = [_]struct { []const u8, style.Blend }{
    .{ "normal", .normal },           .{ "multiply", .multiply },     .{ "screen", .screen },
    .{ "overlay", .overlay },         .{ "darken", .darken },         .{ "lighten", .lighten },
    .{ "color-dodge", .color_dodge }, .{ "color-burn", .color_burn }, .{ "hard-light", .hard_light },
    .{ "soft-light", .soft_light },   .{ "difference", .difference }, .{ "exclusion", .exclusion },
    .{ "hue", .hue },                 .{ "saturation", .saturation }, .{ "color", .color },
    .{ "luminosity", .luminosity },
};

/// The keywords of `border-image-repeat`.
const image_repeat_keywords = [_]struct { []const u8, style.paint.ImageRepeat }{ .{ "stretch", .stretch }, .{ "repeat", .repeat }, .{ "round", .round }, .{ "space", .space } };

/// The keywords of `text-decoration-style`.
const decoration_styles = [_]struct { []const u8, style.text_decoration.LineStyle }{
    .{ "solid", .solid }, .{ "double", .double }, .{ "dotted", .dotted }, .{ "dashed", .dashed }, .{ "wavy", .wavy },
};

/// The edge of a grid area that a placement shorthand leaves out: the name
/// of the edge it gives, or `auto`.
fn otherEdge(line: grid.Line) grid.Line {
    return if (line == .ident) line else .auto;
}

/// The value of `flex-direction`.
const FlexDirection = struct { direction: style.Direction, reverse: bool };

/// The keywords of CSS Box Alignment, as the alignment properties take them
/// (css-align-3 §typedef-self-position and its kin).
const AlignKeyword = enum { auto, normal, stretch, start, end, center, anchor_center, flex_start, flex_end, self_start, self_end, left, right, baseline, last_baseline, space_between, space_around, space_evenly };

/// A keyword of an alignment, and the overflow keyword before it. A
/// position alone is `unsafe`, as browsers have it (css-align-3 §4.4), but
/// for the content of a block container.
const Alignment = struct {
    keyword: AlignKeyword,
    overflow: enum { auto, safe, unsafe } = .auto,

    /// `safe` or `unsafe` by the overflow keyword.
    fn pick(alignment: Alignment, comptime T: type, safe: T, unsafe: T) T {
        return if (alignment.overflow == .safe) safe else unsafe;
    }

    /// The alignment as a box against an anchor takes it. A baseline takes
    /// its fallback (css-align-3 §4.2).
    fn anchored(alignment: Alignment) style.anchor.Alignment {
        return .{
            .keyword = switch (alignment.keyword) {
                .flex_start, .baseline => .start,
                .flex_end, .last_baseline => .end,
                .space_between, .space_around, .space_evenly => .normal,
                inline else => |tag| @field(style.anchor.Alignment.Keyword, @tagName(tag)),
            },
            .overflow = switch (alignment.overflow) {
                inline else => |tag| @field(style.anchor.Alignment.Overflow, @tagName(tag)),
            },
        };
    }

    /// The `align-content` of lines and of blocks by the overflow keyword.
    fn pickContent(alignment: Alignment, safe: style.AlignContent, unsafe: style.AlignContent, auto: style.AlignContent) style.AlignContent {
        return switch (alignment.overflow) {
            .auto => auto,
            .safe => safe,
            .unsafe => unsafe,
        };
    }
};

/// What `align-items` gives a flex container and a grid container.
fn itemsAlignment(alignment: Alignment) ?struct { flex: style.AlignCross, grid: grid.SelfAlignment } {
    const own = alignSelf(alignment) orelse return null;
    return switch (alignment.keyword) {
        .auto => null,
        .normal => .{ .flex = .fill, .grid = .normal },
        else => .{ .flex = own.over(.start), .grid = css_alignment.inGrid(own) },
    };
}

/// What `justify-items` gives a grid container.
fn justifyItems(alignment: Alignment) ?grid.SelfAlignment {
    return switch (alignment.keyword) {
        .normal => .normal,
        .stretch => .stretch,
        .start => .start,
        .flex_start => .flow_start,
        .end => alignment.pick(grid.SelfAlignment, .end_safe, .end),
        .flex_end => alignment.pick(grid.SelfAlignment, .flow_end_safe, .flow_end),
        .center, .anchor_center => alignment.pick(grid.SelfAlignment, .center_safe, .center),
        .self_start => alignment.pick(grid.SelfAlignment, .self_start, .self_start_unsafe),
        .self_end => alignment.pick(grid.SelfAlignment, .self_end, .self_end_unsafe),
        .left => alignment.pick(grid.SelfAlignment, .left, .left_unsafe),
        .right => alignment.pick(grid.SelfAlignment, .right, .right_unsafe),
        .baseline => .baseline,
        .last_baseline => .last_baseline,
        .auto, .space_between, .space_around, .space_evenly => null,
    };
}

/// What `align-self` gives an item. `normal` stretches, as it does in a
/// flex and a grid container.
fn alignSelf(alignment: Alignment) ?style.AlignSelf {
    return switch (alignment.keyword) {
        .auto => .auto,
        .normal, .stretch => .fill,
        .start => .flow_start,
        .end => alignment.pick(style.AlignSelf, .flow_end, .flow_end_unsafe),
        .flex_start => alignment.pick(style.AlignSelf, .start_safe, .start),
        .flex_end => alignment.pick(style.AlignSelf, .end, .end_unsafe),
        // Without an anchor it is `center` (css-anchor-position-1 §4.2).
        .center, .anchor_center => alignment.pick(style.AlignSelf, .center, .center_unsafe),
        .self_start => alignment.pick(style.AlignSelf, .self_start, .self_start_unsafe),
        .self_end => alignment.pick(style.AlignSelf, .self_end, .self_end_unsafe),
        .baseline => .baseline,
        .last_baseline => .last_baseline,
        .left, .right, .space_between, .space_around, .space_evenly => null,
    };
}

/// What `justify-self` gives a grid item.
fn justifySelf(alignment: Alignment) ?grid.SelfAlignment {
    return switch (alignment.keyword) {
        .auto => .auto,
        else => justifyItems(alignment),
    };
}

/// What `justify-content` gives a flex container and a grid container. A
/// flex container's `normal` and `stretch` are `flex-start`.
fn justifyContent(alignment: Alignment) ?struct { flex: style.AlignMain, grid: grid.ContentAlignment } {
    return switch (alignment.keyword) {
        .normal => .{ .flex = .start, .grid = .normal },
        .stretch => .{ .flex = .start, .grid = .stretch },
        .start => .{ .flex = .flow_start, .grid = alignment.pick(grid.ContentAlignment, .start_safe, .start) },
        .flex_start => .{ .flex = alignment.pick(style.AlignMain, .start_safe, .start), .grid = .flow_start },
        .left => .{ .flex = alignment.pick(style.AlignMain, .left, .left_unsafe), .grid = alignment.pick(grid.ContentAlignment, .left, .left_unsafe) },
        .right => .{ .flex = alignment.pick(style.AlignMain, .right, .right_unsafe), .grid = alignment.pick(grid.ContentAlignment, .right, .right_unsafe) },
        .end => .{ .flex = alignment.pick(style.AlignMain, .flow_end, .flow_end_unsafe), .grid = alignment.pick(grid.ContentAlignment, .end_safe, .end) },
        .flex_end => .{ .flex = alignment.pick(style.AlignMain, .end, .end_unsafe), .grid = alignment.pick(grid.ContentAlignment, .flow_end_safe, .flow_end) },
        .center => .{ .flex = alignment.pick(style.AlignMain, .center, .center_unsafe), .grid = alignment.pick(grid.ContentAlignment, .center_safe, .center) },
        .space_between => .{ .flex = .space_between, .grid = .space_between },
        .space_around => .{ .flex = .space_around, .grid = .space_around },
        .space_evenly => .{ .flex = .space_evenly, .grid = .space_evenly },
        .auto, .anchor_center, .self_start, .self_end, .baseline, .last_baseline => null,
    };
}

/// What `align-content` gives a flex container and a grid container. A
/// flex container's `normal` is `stretch`, and a baseline takes its
/// fallback, `start` or `safe end` (css-align-3 §5.2).
fn alignContent(alignment: Alignment) ?struct { flex: style.AlignContent, grid: grid.ContentAlignment } {
    return switch (alignment.keyword) {
        .normal => .{ .flex = .stretch, .grid = .normal },
        .stretch => .{ .flex = .stretch, .grid = .stretch },
        .start => .{ .flex = .flow_start, .grid = alignment.pick(grid.ContentAlignment, .start_safe, .start) },
        .baseline => .{ .flex = .flow_start, .grid = .start_safe },
        .last_baseline => .{ .flex = .flow_end, .grid = .end_safe },
        .flex_start => .{ .flex = alignment.pick(style.AlignContent, .start_safe, .start), .grid = .flow_start },
        .end => .{ .flex = alignment.pickContent(.flow_end, .flow_end_unsafe, .flow_end_auto), .grid = alignment.pick(grid.ContentAlignment, .end_safe, .end) },
        .flex_end => .{ .flex = alignment.pickContent(.end, .end_unsafe, .end_auto), .grid = alignment.pick(grid.ContentAlignment, .flow_end_safe, .flow_end) },
        .center => .{ .flex = alignment.pickContent(.center, .center_unsafe, .center_auto), .grid = alignment.pick(grid.ContentAlignment, .center_safe, .center) },
        .space_between => .{ .flex = .space_between, .grid = .space_between },
        .space_around => .{ .flex = .space_around, .grid = .space_around },
        .space_evenly => .{ .flex = .space_evenly, .grid = .space_evenly },
        .auto, .anchor_center, .self_start, .self_end, .left, .right => null,
    };
}

/// What a string token says inside its quotes, as a slice of the sheet, or
/// null for one that holds an escape or ends at the end of the sheet.
fn unquoted(raw: []const u8) ?[]const u8 {
    if (raw.len < 2 or raw[raw.len - 1] != raw[0] or std.mem.findScalar(u8, raw, '\\') != null) return null;
    return raw[1 .. raw.len - 1];
}

/// A side of a box, as the longhands of `padding` and of a border name it.
const Side = enum {
    top,
    right,
    bottom,
    left,

    fn set(side: Side, edges: *geometry.Edges, length: f32) void {
        switch (side) {
            inline else => |tag| @field(edges, @tagName(tag)) = length,
        }
    }
};

/// The padding a declaration gives: the length of each side, which
/// `style.Box.padding` holds, and the share of the containing block's width
/// that each side adds, which `style.Lengths.padding` holds.
const Paddings = struct {
    px: geometry.Edges = .{},
    share: geometry.Edges = .{},
    calculations: style.CalculatedSides = .{},

    fn set(sides: *Paddings, side: Side, padding: style.paint.AnyDistance) void {
        side.set(&sides.px, padding.distance.px);
        side.set(&sides.share, padding.distance.percent);
        switch (side) {
            inline else => |tag| @field(sides.calculations, @tagName(tag)) = padding.calculation,
        }
    }
};

/// What each of four lengths, top, right, bottom and left, adds to its
/// percentage, as `style.Lengths` holds it for the margins and the insets.
fn offsetsOf(sides: [4]style.Mixed(style.Length)) geometry.Edges {
    return .{ .top = sides[0].offset, .right = sides[1].offset, .bottom = sides[2].offset, .left = sides[3].offset };
}

/// What gives each of four lengths, top, right, bottom and left, in the
/// place of its percentage.
fn calculationsOf(sides: [4]style.Mixed(style.Length)) style.CalculatedSides {
    return .{ .top = sides[0].calculation, .right = sides[1].calculation, .bottom = sides[2].calculation, .left = sides[3].calculation };
}

/// Whether `box` sets a field whose sum `style.Lengths` holds.
fn setsLengths(box: style.Partial(style.Box)) bool {
    return box.width != null or box.height != null or box.margin != null or box.inset != null or box.padding != null or
        box.min_width != null or box.max_width != null or box.min_height != null or box.max_height != null or
        box.flex != null or box.aspect_ratio != null or box.transform_origin != null or box.perspective_origin != null or
        isStandIn(box.gap_percent) or isStandIn(box.line_gap_percent);
}

/// Whether the share `percent` of a gap reads as one that a calculation
/// stands beside.
fn isStandIn(percent: ?f16) bool {
    return (percent orelse return false) == style.Calculation.placeholder;
}

/// The lengths group that a class's box holds, at zui's defaults where it
/// holds none, which the cascade reads beside the class's fields.
pub fn lengthsOf(box: style.Partial(style.Box)) style.Lengths {
    const set = box.lengths orelse return .{};
    const lengths = set orelse return .{};
    return lengths.*;
}

/// The side that `name` names, physically or as the start or the end of a
/// line or of the block, or null for any other name.
fn sideOf(name: []const u8) ?Side {
    const names = [_]struct { []const u8, Side }{
        .{ "top", .top },         .{ "right", .right },      .{ "bottom", .bottom },    .{ "left", .left },
        .{ "block-start", .top }, .{ "inline-end", .right }, .{ "block-end", .bottom }, .{ "inline-start", .left },
    };
    for (names) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return null;
}

/// Which line a style is of. An outline takes `auto`, which draws as `solid`,
/// and no `hidden` (css-ui-4 §outline-style).
const Stroke = enum { border, outline };

fn borderStyleOf(raw: []const u8, stroke: Stroke) ?style.BorderStyle {
    const names = [_]struct { []const u8, style.BorderStyle }{
        .{ "none", .none },     .{ "hidden", .hidden }, .{ "solid", .solid },   .{ "dashed", .dashed },
        .{ "dotted", .dotted }, .{ "double", .double }, .{ "groove", .groove }, .{ "ridge", .ridge },
        .{ "inset", .inset },   .{ "outset", .outset }, .{ "auto", .solid },
    };
    const own: Stroke = if (tokenizer.eqlKeyword(raw, "auto")) .outline else if (tokenizer.eqlKeyword(raw, "hidden")) .border else stroke;
    if (own != stroke) return null;
    for (names) |entry| {
        if (tokenizer.eqlKeyword(raw, entry[0])) return entry[1];
    }
    return null;
}

/// The member of `T` that the keyword `raw` names in any case, with `_` for
/// each `-`, or null.
pub fn keywordEnum(comptime T: type, raw: []const u8) ?T {
    var buffer: [32]u8 = undefined;
    if (raw.len > buffer.len) return null;
    for (raw, buffer[0..raw.len]) |c, *slot| slot.* = if (c == '-') '_' else std.ascii.toLower(c);
    return std.meta.stringToEnum(T, buffer[0..raw.len]);
}

/// A grid's template as `grid-template` sets it.
const Template = struct {
    rows: Tracks = .{},
    columns: Tracks = .{},
    areas: []const []const u8 = &.{},
};

/// What the `grid` shorthand sets.
const GridShorthand = struct {
    template: Template = .{},
    flow: AutoFlow = .{},
    auto_rows: []const grid.TrackSize = &.{grid.TrackSize.auto},
    auto_columns: []const grid.TrackSize = &.{grid.TrackSize.auto},
};

/// What the `grid-lanes` shorthand sets.
const LanesShorthand = struct {
    template: Template = .{},
    direction: LanesDirection = .{ .direction = .column },
};

/// The value of `transform`.
const Transformed = union(enum) {
    none,
    matrix: space.Mat4,
    sized: *const style.SizedTransform,
};

/// Up to four grid lines of a placement shorthand, split by `/`.
const Lines = struct {
    items: [4]grid.Line = undefined,
    len: usize = 0,
};

/// The most parts a track list, names in a line or rows of a template may
/// hold. A longer one reads as a value zui does not map.
const max_parts = 64;

/// CSS's `skew(ax, ay)`, with the angles in radians.
fn skewing(ax: f32, ay: f32) space.Mat4 {
    var m: space.Mat4 = .identity;
    m.r0.y = @tan(ax);
    m.r1.x = @tan(ay);
    return m;
}

/// The look of `box` for `state`.
fn lookOf(box: *style.Partial(style.Box), state: State) *style.Partial(style.Look) {
    return switch (state) {
        inline else => |tag| &@field(box, @tagName(tag)),
    };
}

fn stateOf(kind: selector.PseudoClass) ?State {
    return switch (kind) {
        .hover => .hover,
        .active => .active,
        .focus => .focus,
        .disabled => .disabled,
        else => null,
    };
}

/// Writes a class's name with its escapes decoded to `out`, which has room
/// for four bytes for each byte of `raw`, and returns how many it wrote.
fn decode(raw: []const u8, out: []u8) usize {
    var len: usize = 0;
    var it: tokenizer.CodePoints = .{ .raw = raw };
    while (it.next()) |c| len += std.unicode.utf8Encode(c, out[len..]) catch unreachable;
    return len;
}

/// What a `calc-size()` comes to once its basis is simplified
/// (css-sizing-4 §7.2.1): the size that `keyword` lays out at, times
/// `scale`, plus `sum`, or what `calculation` makes of that size where it
/// is no such sum. A basis of `any`, a length or a percentage keeps no
/// keyword, and `sum` is then the whole size.
const CalcSize = struct {
    /// How deep a `calc-size()` over a keyword may be nested and still move. One
    /// that interpolates writes its basis out for each `size`, so CSS lets a
    /// program stop at a depth (css-values-5 §interp-calc-size).
    const max_depth = 16;

    keyword: ?style.Sizing = null,
    scale: f64 = 0,
    sum: css_values.LengthPercentage = .{ .length = 0, .fraction = 0 },
    calculation: ?*const style.Calculation = null,
    /// How many `calc-size()` stand around the basis.
    depth: usize = 1,

    /// The width or the height it gives, as `Values.boxSize` reads one. For
    /// sizing it resolves to its calculation (css-sizing-4 §7), so one that
    /// does not name `size` is that calculation. Null when `b` has no
    /// memory left for a calculation.
    fn resolved(size: CalcSize, b: *Builder) ?style.Mixed(style.Sizing) {
        if (size.calculation) |found| return size.over(b, found.of_content);
        if (size.keyword != null and size.scale != 0) {
            if (size.isKeyword() and size.depth <= max_depth) return if (size.isOverStretch()) .calculated(&.stretch) else .{ .length = size.keyword.? };
            const nodes = b.keep(css_values.Node, &css_values.sumOf(&.{
                .init(size.scale, .size), .init(size.sum.length, .px), .init(size.sum.fraction * 100, .percent),
            })) orelse return null;
            return size.over(b, nodes);
        }
        return size.known(style.Sizing);
    }

    /// The basis of a flex item it gives, or null for a calculation over the
    /// item's own size, which layout takes for no basis.
    fn basis(size: CalcSize) ?style.Mixed(style.Basis) {
        const keyword = size.keyword orelse return size.known(style.Basis);
        if (size.calculation != null) return null;
        if (size.scale == 0) return size.known(style.Basis);
        if (!size.isKeyword()) return null;
        return .{ .length = switch (keyword) {
            .fit => .auto,
            .min_content => .min_content,
            .max_content => .max_content,
            .fit_content => |limit| if (limit.px == std.math.inf(f32)) .fit_content else return null,
            .grow, .fixed, .percent => return null,
        } };
    }

    /// Whether it is the size that `keyword` lays out at, and no more.
    fn isKeyword(size: CalcSize) bool {
        return std.math.approxEqAbs(f64, size.scale, 1, 1e-9) and size.sum.length == 0 and size.sum.fraction == 0;
    }

    /// `sum` as a `Length`.
    fn known(size: CalcSize, comptime Length: type) style.Mixed(Length) {
        if (size.sum.fraction == 0) return .{ .length = .{ .fixed = @floatCast(@max(size.sum.length, 0)) } };
        return .{ .length = .{ .percent = @floatCast(size.sum.fraction) }, .offset = @floatCast(size.sum.length) };
    }

    /// Whether its keyword is `stretch`, which a percentage stands for as it
    /// does in `style.Mixed.calculated`.
    fn isOverStretch(size: *const CalcSize) bool {
        return size.keyword.? == .percent;
    }

    /// The size that the tree `nodes` gives over its keyword.
    fn over(size: *const CalcSize, b: *Builder, nodes: []const css_values.Node) ?style.Mixed(style.Sizing) {
        const is_nested = size.depth > max_depth;
        const calculation: style.Calculation = if (size.isOverStretch() or is_nested) .{ .mix = .{
            .px = 0,
            .percent = 0,
            .parts = b.keep(css_values.Weighted, &.{.{ .nodes = nodes, .weight = 1 }}) orelse return null,
            .over = if (size.isOverStretch()) .stretch else .content,
            .is_nested = is_nested,
        } } else .{ .of_content = nodes };
        return .calculatedOf(size.keyword.?, b.keepOne(style.Calculation, calculation) orelse return null);
    }
};

const Values = struct {
    sheet: *const Sheet,
    index: u32,
    end: u32,
    /// The builder whose side table keeps a math function that waits, and
    /// the declaration the value is of.
    builder: *Builder,
    declaration: u32,
    /// The tokens it reads: the sheet's, or a value whose `var()` were
    /// substituted, whose tokens still point into the sheet's source.
    tokens: ?[]const Token = null,
    /// Set when a value read needed context that the class does not have.
    context: bool = false,
    /// What the class knows that a value may need: its font size and line
    /// height, and its color.
    font: ?css_values.Font = null,
    current: ?Color = null,
    /// Whether the property takes percentages, which wait for layout where
    /// zui's field holds only pixels.
    percentages: bool = false,

    fn all(v: *const Values) []const Token {
        return v.tokens orelse v.sheet.tokens;
    }

    fn peek(v: *Values) ?Token {
        const tokens = v.all();
        while (v.index < v.end and tokens[v.index].tag == .whitespace) v.index += 1;
        return if (v.index < v.end) tokens[v.index] else null;
    }

    fn next(v: *Values) ?Token {
        const token = v.peek() orelse return null;
        v.index += 1;
        return token;
    }

    fn isEnd(v: *Values) bool {
        return v.peek() == null;
    }

    /// Why a value that did not read is unmapped.
    fn reason(v: *const Values) Unmapped.Reason {
        return if (v.context) .context else .value;
    }

    /// A reader of `values.zig` from the token at `index`.
    fn readerAt(v: *const Values, index: u32) css_values.Reader {
        return .{ .tokens = v.all()[0..v.end], .source = v.sheet.source, .index = index };
    }

    /// The numeric value that `accepts` takes from the token just read,
    /// resolved with what the class knows: in its canonical unit, or a
    /// percentage. Null when it is not one, or when it waits for context,
    /// which sets `context` and keeps a math function in the side table.
    /// A percentage resolves against `basis` when there is one.
    fn numericOf(v: *Values, accepts: css_values.Accepts, basis: ?f64) ?css_values.Numeric {
        var reader = v.readerAt(v.index - 1);
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parse(&reader, accepts, &table) orelse return null;
        if (value == .numeric and value.numeric.unit == .percent and basis == null) {
            v.index = @intCast(reader.index);
            return value.numeric;
        }
        const resolved = value.resolve(nodes[0..table.len], .{ .font = v.font, .percent_basis = basis }, accepts) orelse {
            v.context = true;
            if (value == .calc) v.builder.keepCalc(v.declaration, value.calc, value.calc.nodes(&nodes));
            return null;
        };
        v.index = @intCast(reader.index);
        return resolved;
    }

    /// A calculation of lengths and a percentage that the token just read
    /// starts, as the sum of a length and a fraction that layout resolves,
    /// which it reads past. Null, with nothing read past the token, for any
    /// other value and for a sum that names no percentage. One whose
    /// percentages come to 0% still computes to a percentage
    /// (css-values-4 §mixed-percentages).
    fn calcSum(v: *Values) ?css_values.LengthPercentage {
        var reader = v.readerAt(v.index - 1);
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parse(&reader, .length_percentage, &table) orelse return null;
        const tree = nodes[0..@min(table.len, nodes.len)];
        const sum = value.lengthPercentage(tree, .{ .font = v.font }) orelse return null;
        if (sum.fraction == 0) for (value.calc.nodes(tree)) |node| {
            if (node.tag == .value and node.value.unit == .percent) break;
        } else return null;
        v.index = @intCast(reader.index);
        return sum;
    }

    fn textOf(v: *const Values, token: Token) []const u8 {
        return token.loc.slice(v.sheet.source);
    }

    /// A reader of `fonts.zig` from where this one stands, whose place the
    /// caller copies back.
    fn fontReader(v: *const Values) fonts.Reader {
        return .{ .tokens = v.all(), .source = v.sheet.source, .index = v.index, .end = v.end };
    }

    /// The URL of an unquoted `url(...)` token: what lies between its
    /// parentheses, past the whitespace at each end, as a slice of the
    /// sheet, or null for one that holds an escape, which only a copy
    /// could decode.
    fn urlOf(v: *const Values, token: Token) ?[]const u8 {
        const raw = v.textOf(token);
        const open = std.mem.findScalar(u8, raw, '(') orelse return null;
        const inner = std.mem.trim(u8, raw[open + 1 ..], " \t\n\r\x0c");
        const url = if (std.mem.endsWith(u8, inner, ")")) std.mem.trimEnd(u8, inner[0 .. inner.len - 1], " \t\n\r\x0c") else inner;
        if (std.mem.findScalar(u8, url, '\\') != null) return null;
        return url;
    }

    /// Whether the next token starts an `image-set()` of urls alone, which it
    /// then reads past.
    fn isUrlSet(v: *Values) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .function) return false;
        for ([_][]const u8{ "image-set(", "-webkit-image-set(" }) |name| {
            if (!tokenizer.eqlKeyword(v.textOf(token), name)) continue;
            const read = v.image() orelse return false;
            return for (read.set) |option| {
                if (option.image != .url) break false;
            } else true;
        }
        return false;
    }

    /// Whether the next token starts a `light-dark()` of urls alone, which it
    /// then reads past (css-color-5 §light-dark).
    fn isUrlPair(v: *Values) bool {
        const start = v.index;
        if (v.opens("light-dark(")) {
            v.index += 1;
            const has_light = v.isUrl() or v.isUrlSet();
            if (has_light and v.isComma() and (v.isUrl() or v.isUrlSet()) and v.isClose()) return true;
        }
        v.index = start;
        return false;
    }

    /// Whether the next token starts a `url()`, which it then reads past.
    fn isUrl(v: *Values) bool {
        const start = v.index;
        const token = v.next() orelse return false;
        if (token.tag == .url) return true;
        if (token.tag == .function and tokenizer.eqlKeyword(v.textOf(token), "url(")) {
            const string = v.next() orelse return false;
            if (string.tag == .string and v.isClose()) return true;
        }
        v.index = start;
        return false;
    }

    fn isKeyword(v: *Values, word: []const u8) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .ident or !tokenizer.eqlKeyword(v.textOf(token), word)) return false;
        v.index += 1;
        return true;
    }

    /// A length that is not negative, in pixels: in any unit, a bare 0, or
    /// a math function. `token` is the one just read. A percentage, where
    /// the property takes one, waits for layout.
    fn lengthOf(v: *Values, token: Token) ?f32 {
        _ = token;
        const accepts: css_values.Accepts = if (v.percentages) .length_percentage else .length;
        const numeric = v.numericOf(accepts.nonNegative(), null) orelse return null;
        if (numeric.unit == .percent) {
            v.context = true;
            return null;
        }
        return @floatCast(numeric.value);
    }

    /// A length of either sign, in pixels, as `lengthOf` reads one.
    fn signedLengthOf(v: *Values, token: Token) ?f32 {
        _ = token;
        const numeric = v.numericOf(.length, null) orelse return null;
        return @floatCast(numeric.value);
    }

    fn length(v: *Values) ?f32 {
        const token = v.next() orelse return null;
        return v.lengthOf(token);
    }

    /// A value of `column-height`, with null for `auto`.
    fn columnHeight(v: *Values) ??f32 {
        if (v.isKeyword("auto")) return @as(?f32, null);
        const height = v.length() orelse return null;
        return if (height < 0) null else height;
    }

    /// The color of a line in a gap, null inside for `currentcolor`.
    fn ruleColor(v: *Values) ??Color {
        if (v.isKeyword("currentcolor")) return @as(?Color, null);
        return v.color() orelse return null;
    }

    /// One line of `column-rule`, `row-rule` or `rule`.
    const RuleLine = struct { width: f32 = style.gap_rules.Rule.medium, drawn: style.BorderStyle = .none, color: ?Color = null };

    /// A `<gap-rule>` of css-gaps-1 §4.4: a width, a style and a color, in any
    /// order and each at most once.
    fn ruleLine(v: *Values) ?RuleLine {
        var made: RuleLine = .{};
        var has: struct { width: bool = false, drawn: bool = false, color: bool = false } = .{};
        while (!v.isAtDelimOrClose()) {
            const start = v.index;
            if (!has.drawn) {
                if (v.borderStyle()) |found| {
                    made.drawn = found;
                    has.drawn = true;
                    continue;
                }
                v.index = start;
            }
            if (!has.width) {
                if (v.lineWidth()) |found| {
                    made.width = found;
                    has.width = true;
                    continue;
                }
                v.index = start;
            }
            if (has.color) return null;
            made.color = v.ruleColor() orelse return null;
            has.color = true;
        }
        return if (has.width or has.drawn or has.color) made else null;
    }

    /// A list of what `read` reads, with its integer repeaters written out and
    /// at most one that is `auto` (css-gaps-1 §4.5), kept past the build by
    /// `b`.
    fn ruleList(v: *Values, b: *Builder, comptime T: type, comptime read: fn (*Values) ?T) ?style.gap_rules.List(T) {
        var items: [style.gap_rules.max_len]T = undefined;
        var len: usize = 0;
        var auto: ?[2]usize = null;
        while (true) {
            const start = len;
            var times: usize = 1;
            var is_auto = false;
            const is_repeated = v.opens("repeat(");
            if (is_repeated) {
                v.index += 1;
                is_auto = v.isKeyword("auto");
                if (is_auto and auto != null) return null;
                if (!is_auto) times = std.math.cast(usize, v.integer() orelse return null) orelse return null;
                if (times == 0 or !v.isComma()) return null;
            }
            while (true) {
                const item = read(v) orelse return null;
                if (len < items.len) {
                    items[len] = item;
                    len += 1;
                }
                if (!is_repeated or !v.isComma()) break;
            }
            if (is_repeated and !v.isClose()) return null;
            const end = len;
            if (is_auto) auto = .{ start, end };
            for (1..@min(times, items.len)) |_| for (start..end) |i| {
                if (len == items.len) break;
                items[len] = items[i];
                len += 1;
            };
            if (!v.isComma()) break;
        }
        const first, const last = auto orelse .{ len, len };
        return .{
            .leading = b.keep(T, items[0..first]) orelse return null,
            .auto = b.keep(T, items[first..last]) orelse return null,
            .trailing = b.keep(T, items[last..len]) orelse return null,
        };
    }

    /// An `<inset-value>` of css-gaps-1 §3.3.
    fn ruleInset(v: *Values) ?style.gap_rules.Inset {
        if (v.isKeyword("overlap-join")) return .overlap_join;
        return .{ .distance = v.anyDistance() orelse return null };
    }

    /// The inset of a start and that of an end, which is the same where only
    /// one is given.
    fn ruleInsets(v: *Values) ?[2]style.gap_rules.Inset {
        const start = v.ruleInset() orelse return null;
        if (v.isEnd() or v.isAtDelim('/')) return .{ start, start };
        return .{ start, v.ruleInset() orelse return null };
    }

    /// The text color of the element, or null where only the cascade knows
    /// it.
    fn ink(v: *Values) ?Color {
        if (v.current == null) v.context = true;
        return v.current;
    }

    /// The font size of the element, or null where only the cascade knows
    /// it.
    fn em(v: *Values) ?f32 {
        const font = v.font orelse {
            v.context = true;
            return null;
        };
        return @floatCast(font.size);
    }

    /// A `<'font-size'>` of css-fonts-4 §2.5, in pixels: an `<absolute-size>`
    /// keyword or a length. A `<relative-size>` keyword waits for the
    /// parent's size, which only the cascade knows, and so does a percentage
    /// where `percentages` is set.
    fn fontSize(v: *Values) ?f32 {
        const token = v.peek() orelse return null;
        if (token.tag != .ident) return v.length();
        if (v.maybeKeyword(f32, &absolute_sizes)) |size| return size;
        if (v.isKeyword("larger") or v.isKeyword("smaller")) v.context = true;
        return null;
    }

    /// A `font-size-adjust` (css-fonts-5 §3.4): `none`, or the aspect of the
    /// metric that the value names, the x-height where it names none.
    /// `from-font` waits for what the element's font measures.
    fn sizeAdjust(v: *Values) ?text.SizeAdjust {
        if (v.isKeyword("none")) return .none;
        const metric = v.maybeKeyword(text.SizeAdjust.Metric, &.{
            .{ "ex-height", .ex_height }, .{ "cap-height", .cap_height }, .{ "ch-width", .ch_width },
            .{ "ic-width", .ic_width },   .{ "ic-height", .ic_height },
        }) orelse .ex_height;
        if (v.isKeyword("from-font")) {
            v.context = v.isEnd();
            return null;
        }
        const aspect = v.number() orelse return null;
        return if (v.isEnd()) .of(metric, aspect) else null;
    }

    /// The size of each `<absolute-size>` keyword under a `medium` of 16px,
    /// zui's initial `font-size`. css-fonts-4 §2.5 suggests the ratios 3/5,
    /// 3/4, 8/9, 1, 6/5, 3/2, 2 and 3, and these are the whole pixels WebKitGTK
    /// computes from them.
    const absolute_sizes = [_]struct { []const u8, f32 }{
        .{ "xx-small", 9 }, .{ "x-small", 10 }, .{ "small", 13 },    .{ "medium", 16 },
        .{ "large", 18 },   .{ "x-large", 24 }, .{ "xx-large", 32 }, .{ "xxx-large", 48 },
    };

    /// A `vertical-align` (css-inline-3 §4.2): the value of each of its
    /// longhands at most once, in any order, and at least one.
    fn verticalAlign(v: *Values) ?inline_layout.VerticalAlign {
        const VerticalAlign = inline_layout.VerticalAlign;
        var result: VerticalAlign = .baseline;
        var read: std.EnumSet(VerticalAlign.Part) = .empty;
        while (!v.isEnd()) {
            const part: VerticalAlign.Part = if (v.maybeKeyword(VerticalAlign.Source, &.{ .{ "first", .first }, .{ "last", .last } })) |source| part: {
                result.source = source;
                break :part .source;
            } else if (v.alignmentBaseline(.shorthand)) |metric| part: {
                result.alignment = metric;
                break :part .alignment;
            } else part: {
                result = result.with(.shift, v.baselineShift() orelse return null);
                break :part .shift;
            };
            if (read.contains(part)) return null;
            read.insert(part);
        }
        return if (read.count() == 0) null else result;
    }

    /// An `alignment-baseline` (css-inline-3 §4.2.2), or null, with nothing
    /// read, where no keyword of it comes next. The longhand alone takes the
    /// names that SVG gave two of them (§4.2.2.1).
    fn alignmentBaseline(v: *Values, taken: enum { longhand, shorthand }) ?text.Baseline {
        if (v.isKeyword("baseline")) return .auto;
        if (taken == .longhand) if (v.maybeKeyword(text.Baseline, &.{ .{ "text-before-edge", .text_top }, .{ "text-after-edge", .text_bottom } })) |found| return found;
        return v.baselineMetric();
    }

    /// A `<baseline-metric>` (css-inline-3 §4.1), or null with nothing read.
    fn baselineMetric(v: *Values) ?text.Baseline {
        return v.maybeKeyword(text.Baseline, &.{
            .{ "text-bottom", .text_bottom },   .{ "alphabetic", .alphabetic }, .{ "ideographic", .ideographic }, .{ "middle", .middle }, .{ "central", .central },
            .{ "mathematical", .mathematical }, .{ "hanging", .hanging },       .{ "text-top", .text_top },
        });
    }

    /// A `baseline-shift` (css-inline-3 §4.2.3): one of its keywords, a length
    /// of either sign in pixels, a percentage of the element's line height,
    /// which layout resolves, or a math function of the two.
    fn baselineShift(v: *Values) ?inline_layout.VerticalAlign {
        const token = v.peek() orelse return null;
        if (token.tag == .ident) return v.keyword(inline_layout.VerticalAlign, &.{
            .{ "sub", .sub },       .{ "super", .super },   .{ "top", .top },
            .{ "center", .center }, .{ "bottom", .bottom },
        });
        const is_function = (v.next() orelse return null).tag == .function;
        // `VerticalAlign` has room for one of the two, so the class or
        // the cascade gives the line height that the percentage is of.
        const line_height = if (v.font) |font| font.line_height else null;
        if (v.calcSum()) |sum| {
            if (sum.length == 0) return .percent(@floatCast(sum.fraction * 100));
            if (sum.fraction == 0) return .length(@floatCast(sum.length));
            return .length(@floatCast(sum.length + sum.fraction * (line_height orelse {
                v.context = true;
                return null;
            })));
        }
        const numeric = v.numericOf(.length_percentage, if (is_function) line_height else null) orelse return null;
        return switch (numeric.unit) {
            .percent => .percent(@floatCast(numeric.value)),
            else => .length(@floatCast(numeric.value)),
        };
    }

    fn number(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(css_values.Accepts.number.nonNegative(), null) orelse return null;
        return @floatCast(numeric.value);
    }

    /// A `line-height` that is a length or a percentage of the class's own
    /// font size, in pixels, or a number, which inherits as the number and
    /// which `style.line_height` holds below 0 (CSS 2.2 §10.8.1).
    fn lineHeight(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const basis: ?f64 = if (v.font) |font| font.size else null;
        const accepts: css_values.Accepts = .{ .numbers = true, .dimension = .length, .percentages = .dimension, .min = 0 };
        const numeric = v.numericOf(accepts, basis) orelse return null;
        if (numeric.unit == .percent) {
            v.context = true;
            return null;
        }
        // A line of no height is a number whatever its unit, the smallest
        // that is not 0, since 0 is `normal`.
        const height: f32 = @floatCast(numeric.value);
        if (height == 0) return style.line_height.times(std.math.floatTrueMin(f32));
        return if (numeric.unit == .number) style.line_height.times(height) else height;
    }

    /// 1 to 4 lengths, spread over the four sides in CSS's order: top,
    /// right, bottom, left. Radii take the same pattern from the top left.
    fn lengths(v: *Values) ?[4]f32 {
        var found: [4]f32 = undefined;
        var len: usize = 0;
        while (len < 4 and !v.isEnd()) : (len += 1) found[len] = v.length() orelse return null;
        return switch (len) {
            0 => null,
            1 => @splat(found[0]),
            2 => .{ found[0], found[1], found[0], found[1] },
            3 => .{ found[0], found[1], found[2], found[1] },
            else => found,
        };
    }

    /// The radii of `border-radius` (css-backgrounds-3 §border-radius), in
    /// the order of `Corner`: one to four across, and after a slash as many
    /// down.
    fn cornerRadii(v: *Values) ?[4]style.paint.Contour.CalculatedRadius {
        return v.radiiOf(4);
    }

    /// The radii of `count` corners, 1, 2 or 4, up to the end or a shape: the
    /// two radii of one corner, or up to `count` horizontal ones and, after a
    /// slash, as many vertical ones. Only the first `count` are set.
    fn radiiOf(v: *Values, count: usize) ?[4]style.paint.Contour.CalculatedRadius {
        if (count == 1) {
            const x = v.cornerLength() orelse return null;
            const y = if (v.isEnd() or v.isAtCornerShape()) x else v.cornerLength() orelse return null;
            return @splat(.{ .x = x, .y = y });
        }
        const across = v.cornerLengths(count) orelse return null;
        const down = if (v.isDelim('/')) v.cornerLengths(count) orelse return null else across;
        var radii: [4]style.paint.Contour.CalculatedRadius = undefined;
        for (&radii, across, down) |*radius, x, y| radius.* = .{ .x = x, .y = y };
        return radii;
    }

    /// One radius of a corner, across or down. One that a function gives is
    /// zero where that comes to less.
    fn cornerLength(v: *Values) ?style.paint.AnyDistance {
        if (v.calculation()) |found| return .{ .calculation = found };
        return .{ .distance = v.padding() orelse return null };
    }

    /// `both` as a contour holds it, kept where a function gives a side.
    fn keepRadius(v: *Values, both: style.paint.Contour.CalculatedRadius) ?style.paint.Contour.AnyRadius {
        if (both.x.calculation == null and both.y.calculation == null) return .{ .radius = .{ .x = both.x.distance, .y = both.y.distance } };
        return .{ .calculated = v.builder.keepOne(style.paint.Contour.CalculatedRadius, both) orelse return null };
    }

    fn cornerLengths(v: *Values, count: usize) ?[4]style.paint.AnyDistance {
        var found: [4]style.paint.AnyDistance = undefined;
        var len: usize = 0;
        while (len < count and !v.isEnd() and !v.isAtDelim('/') and !v.isAt(.r_paren) and !v.isAtCornerShape()) : (len += 1) found[len] = v.cornerLength() orelse return null;
        return switch (len) {
            0 => null,
            1 => @splat(found[0]),
            2 => .{ found[0], found[1], found[0], found[1] },
            3 => .{ found[0], found[1], found[2], found[1] },
            else => found,
        };
    }

    /// Whether the next token starts a shape rather than a radius.
    fn isAtCornerShape(v: *Values) bool {
        const token = v.peek() orelse return false;
        return token.tag == .ident or (token.tag == .function and tokenizer.eqlKeyword(v.textOf(token), "superellipse("));
    }

    /// A `<corner-shape-value>` of css-borders-4 §corner-shape-value, as its
    /// superellipse parameter.
    fn cornerShape(v: *Values) ?f32 {
        const Contour = style.paint.Contour;
        if (v.maybeKeyword(f32, &.{
            .{ "round", Contour.round }, .{ "squircle", Contour.squircle }, .{ "square", Contour.square },
            .{ "bevel", Contour.bevel }, .{ "scoop", Contour.scoop },       .{ "notch", Contour.notch },
        })) |shape| return shape;
        const token = v.next() orelse return null;
        if (token.tag != .function or !tokenizer.eqlKeyword(v.textOf(token), "superellipse(")) return null;
        const shape = v.maybeKeyword(f32, &.{ .{ "infinity", Contour.square }, .{ "-infinity", Contour.notch } }) orelse parsed: {
            _ = v.next() orelse return null;
            const numeric = v.numericOf(.number, null) orelse return null;
            break :parsed @as(f32, @floatCast(numeric.value));
        };
        return if (v.isClose()) shape else null;
    }

    /// `sides` with the sides that the longhand `padding-<name>` sets put
    /// over them: one side, or the two of `block` or `inline`, which take
    /// one length for both or one each. Text runs from left to right and
    /// lines from top to bottom, so the start of a line is its left.
    /// Returns false, having set nothing, when the value does not read.
    fn paddingSides(v: *Values, sides: *Paddings, name: []const u8) bool {
        var result = sides.*;
        if (std.mem.eql(u8, name, "block") or std.mem.eql(u8, name, "inline")) {
            const first = v.paddingSide() orelse return false;
            const second = if (v.isEnd()) first else v.paddingSide() orelse return false;
            if (std.mem.eql(u8, name, "block")) {
                result.set(.top, first);
                result.set(.bottom, second);
            } else {
                result.set(.left, first);
                result.set(.right, second);
            }
        } else {
            const side = sideOf(name) orelse return false;
            result.set(side, v.paddingSide() orelse return false);
        }
        sides.* = result;
        return true;
    }

    /// One side of the padding: a length, a percentage of the containing
    /// block's width (CSS 2.2 §8.4), or a calculation of both, none of
    /// them negative.
    fn padding(v: *Values) ?style.Distance {
        const read = v.mixed(style.Length, .non_negative) orelse return null;
        return switch (read.length) {
            .fixed => |px| .pixels(px),
            .percent => |share| .{ .px = read.offset, .percent = share },
            else => null,
        };
    }

    /// One side of the padding or a `shape-margin`, as `padding` reads it, or a
    /// calculation of which only layout knows the length.
    fn paddingLength(v: *Values) ?style.paint.AnyDistance {
        if (v.calculation()) |found| return .{ .distance = found.standIn(), .calculation = found };
        return .{ .distance = v.padding() orelse return null };
    }

    /// One side of the padding. A sum with a part below zero is a calculation,
    /// which layout holds at zero (css-values-4 §calc-range), since it adds a
    /// plain share to its length unseen.
    inline fn paddingSide(v: *Values) ?style.paint.AnyDistance {
        const read = v.paddingLength() orelse return null;
        if (read.calculation != null or (read.distance.px >= 0 and read.distance.percent >= 0)) return read;
        return v.heldPadding(read);
    }

    /// `sum`, which has a part below zero, as a calculation. Out of line, for
    /// the room that its terms take.
    noinline fn heldPadding(v: *Values, sum: style.paint.AnyDistance) ?style.paint.AnyDistance {
        var buffer: [css_values.max_nodes]css_values.Node = undefined;
        const nodes = style.Calculation.sumOf(&.{.{ .of = sum }}, &buffer) orelse return null;
        const found = v.builder.keepOne(style.Calculation, .{ .nodes = v.builder.keep(css_values.Node, nodes) orelse return null }) orelse return null;
        return .{ .distance = found.standIn(), .calculation = found };
    }

    /// 1 to 4 sides of the padding, spread over the four sides as
    /// `lengths` spreads them.
    fn paddings(v: *Values) ?Paddings {
        var found: [4]style.paint.AnyDistance = undefined;
        var len: usize = 0;
        while (len < 4 and !v.isEnd()) : (len += 1) found[len] = v.paddingSide() orelse return null;
        const spread: [4]style.paint.AnyDistance = switch (len) {
            0 => return null,
            1 => @splat(found[0]),
            2 => .{ found[0], found[1], found[0], found[1] },
            3 => .{ found[0], found[1], found[2], found[1] },
            else => found,
        };
        var result: Paddings = .{};
        for (spread, [_]Side{ .top, .right, .bottom, .left }) |padding_side, side| result.set(side, padding_side);
        return result;
    }

    /// Which numbers a property takes.
    const Sign = enum { any, non_negative };

    /// A length or a percentage, or a calculation that mixes the two, as a
    /// `T` that holds either and the length that a percentage adds, as
    /// css-values-4 §10.9 computes `calc(50% - 20px)`. A sum is clamped to
    /// what the property allows once layout resolves it (§10.12).
    fn mixed(v: *Values, comptime T: type, sign: Sign) ?style.Mixed(T) {
        _ = v.next() orelse return null;
        if (v.calcSum()) |sum| return .{ .length = .{ .percent = @floatCast(sum.fraction) }, .offset = @floatCast(sum.length) };
        const accepts: css_values.Accepts = if (sign == .any) .length_percentage else css_values.Accepts.length_percentage.nonNegative();
        const numeric = v.numericOf(accepts, null) orelse return null;
        if (numeric.unit == .percent) return .{ .length = .{ .percent = @floatCast(numeric.value / 100) } };
        return .{ .length = .{ .fixed = @floatCast(numeric.value) } };
    }

    /// Whether the next token is `stretch`, by its own name or WebKit's older
    /// one, which it reads.
    fn isStretch(v: *Values) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .ident) return false;
        return v.isKeyword("stretch") or v.isKeyword("-webkit-fill-available");
    }

    /// A size that is not negative, as `mixed` reads one, or a calculation
    /// that no sum of a length and a percentage is, or `stretch`.
    fn resolvedSize(v: *Values, comptime T: type) ?style.Mixed(T) {
        if (v.isStretch()) return .calculated(&.stretch);
        if (v.calculation()) |found| return .calculated(found);
        if (v.anchored(.size)) |found| return .calculated(found orelse return null);
        return v.mixed(T, .non_negative);
    }

    /// The calculation that the next token starts, where only layout
    /// resolves it and it is no sum of a length and a percentage, as
    /// `min(100%, 40rem)` is none. Null, with nothing read, for any other
    /// value.
    fn calculation(v: *Values) ?*const style.Calculation {
        const token = v.peek() orelse return null;
        if (token.tag != .function) return null;
        var reader = v.readerAt(v.index);
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parse(&reader, .length_percentage, &table) orelse return null;
        const tree = nodes[0..@min(table.len, nodes.len)];
        if (value == .numeric or value.lengthPercentage(tree, .{ .font = v.font }) != null) return null;
        const lasting = v.keepTree(value, tree) orelse return null;
        const found = v.builder.keepOne(style.Calculation, .{ .nodes = lasting }) orelse return null;
        v.index = @intCast(reader.index);
        return found;
    }

    /// A length, a percentage, or a function of both.
    fn anyDistance(v: *Values) ?style.paint.AnyDistance {
        if (v.calculation()) |found| return .{ .calculation = found };
        return .{ .distance = v.lengthPercentage() orelse return null };
    }

    /// The calculation that the next token starts, where a function in it takes
    /// a length from an anchor for a property of the kind `property`, or null,
    /// with nothing read, for any other value. The inner null is one that does
    /// not read, or that waits for what only the element knows.
    fn anchored(v: *Values, property: css_anchor.Functions.Property) ??*const style.Calculation {
        const token = v.peek() orelse return null;
        if (token.tag != .function or !css_anchor.holdsFunction(v.all()[v.index..v.end], v.sheet.source)) return null;
        var functions: css_anchor.Functions = .{ .property = property };
        var reader = v.readerAt(v.index);
        reader.anchors = &functions;
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const is_bare = css_anchor.holdsFunction((&token)[0..1], v.sheet.source);
        const none: ?*const style.Calculation = null;
        const value = (if (is_bare) css_values.parseAnchor(&reader, .length_percentage, &table) else css_values.parse(&reader, .length_percentage, &table)) orelse return if (is_bare) none else null;
        if (functions.len == 0) return null;
        // A class finds no anchor, so that one of a program's waits for the
        // cascade.
        if (@inComptime()) {
            v.context = true;
            return none;
        }
        const lasting = v.keepTree(value, nodes[0..@min(table.len, nodes.len)]) orelse {
            v.context = true;
            return none;
        };
        const missing: [css_anchor.Functions.max]?f32 = @splat(null);
        var buffer: [css_values.max_nodes]css_values.Node = undefined;
        const without = css_values.withAnchors(lasting, missing[0..functions.len], &buffer);
        const b = v.builder;
        const found = b.keepOne(style.Calculation, .{ .anchored = .{
            .nodes = lasting,
            .functions = b.keep(style.anchor.Function, functions.items()) orelse return none,
            .without = if (without) |tree| b.keep(css_values.Node, tree) orelse return none else null,
        } }) orelse return none;
        v.index = @intCast(reader.index);
        return found;
    }

    /// The names of `anchor-name` or `anchor-scope`, kept past the build by
    /// `b`.
    fn anchorNames(v: *Values, b: *Builder) ?[]const []const u8 {
        var reader = v.readerAt(v.index);
        var names: [32][]const u8 = undefined;
        const found = css_anchor.readNames(&reader, &names) orelse return null;
        v.index = @intCast(reader.index);
        return b.keep([]const u8, found);
    }

    /// The value of `position-try-fallbacks`, kept past the build by `b`.
    fn fallbacks(v: *Values, b: *Builder) ?[]const style.anchor.Fallback {
        if (v.isKeyword("none")) return &.{};
        var reader = v.readerAt(v.index);
        var read: [style.anchor.max_fallbacks]style.anchor.Fallback = undefined;
        const found = css_anchor.readFallbacks(&reader, &read) orelse return null;
        v.index = @intCast(reader.index);
        return b.keep(style.anchor.Fallback, found);
    }

    /// A distance as `lengthPercentage` reads one, whose sign is `sign`.
    fn signedDistance(v: *Values, sign: Sign) ?style.Distance {
        const read = v.mixed(style.Length, sign) orelse return null;
        return switch (read.length) {
            .fixed => |px| .pixels(px),
            .percent => |share| .{ .px = read.offset, .percent = share },
            else => null,
        };
    }

    /// A width or a height: its sizing, with what a percent adds, which a
    /// calculation of a length and a percentage gives, one of the sizes of
    /// content of css-sizing-3 §3.2, or a `calc-size()` of css-sizing-4 §7
    /// that resolves to one of those.
    fn boxSize(v: *Values) ?style.Mixed(style.Sizing) {
        if (v.calculatedFit()) |found| return found;
        if (v.sizeKeyword()) |found| return .{ .length = found orelse return null };
        if (v.opens("calc-size(")) {
            v.index += 1;
            const size = v.calcSize() orelse return null;
            return size.resolved(v.builder);
        }
        return v.resolvedSize(style.Sizing);
    }

    /// A `fit-content(limit)` whose limit is a calculation, or null, with
    /// nothing read, for any other value.
    fn calculatedFit(v: *Values) ?style.Mixed(style.Sizing) {
        if (!v.opens("fit-content(")) return null;
        const start = v.index;
        v.index += 1;
        if (v.calculation()) |limit| if (v.isClose()) {
            return .calculatedOf(.{ .fit_content = .share(style.Calculation.placeholder) }, v.builder.keepOne(style.Calculation, .{ .limit = limit.nodes }) orelse return null);
        };
        v.index = start;
        return null;
    }

    /// A keyword of a size of content, or `fit-content(limit)`, when the
    /// next token is one, which it reads, or null with nothing read. The
    /// inner null is a limit that does not read.
    fn sizeKeyword(v: *Values) ??style.Sizing {
        if (v.isKeyword("auto")) return @as(style.Sizing, .auto);
        if (v.isKeyword("min-content")) return @as(style.Sizing, .min_content);
        if (v.isKeyword("max-content")) return @as(style.Sizing, .max_content);
        if (v.isKeyword("fit-content")) return @as(style.Sizing, .fit_content_stretch);
        const found = v.fitContentLimit() orelse return null;
        const limit = found orelse return @as(?style.Sizing, null);
        return @as(style.Sizing, .{ .fit_content = limit });
    }

    /// Whether the next token opens the function `name`, given with its
    /// `(`, which it leaves unread.
    fn opens(v: *Values, name: []const u8) bool {
        const token = v.peek() orelse return false;
        return token.tag == .function and tokenizer.eqlKeyword(v.textOf(token), name);
    }

    /// What the arguments of a `calc-size()` come to, read after its name
    /// up to its `)`, which it reads too: its basis simplified as
    /// css-sizing-4 §7.2.1 says, and its calculation with the basis put in
    /// for `size`. Null when it does not read, and when its calculation is
    /// no line in a `size` that another calculation gives.
    fn calcSize(v: *Values) ?CalcSize {
        var depth: usize = 1;
        while (v.opens("calc-size(")) : (depth += 1) v.index += 1;
        var left = depth;
        var size: CalcSize = basis: {
            if (v.isKeyword("any")) {
                // The calculation cannot name `size`, which then reads as
                // no value.
                if (!v.isComma()) return null;
                const sum = v.sizeSum(null) orelse return null;
                if (!v.isClose()) return null;
                left -= 1;
                break :basis .{ .sum = sum };
            }
            if (v.sizeKeyword()) |found| break :basis .{ .keyword = found orelse return null, .scale = 1 };
            // `calculatedOf` keeps the percentage that a `stretch` stands beside.
            if (v.isStretch()) break :basis .{ .keyword = .{ .percent = 0 }, .scale = 1 };
            break :basis .{ .sum = v.sizeSum(null) orelse return null };
        };
        while (left != 0) : (left -= 1) {
            if (!v.isComma()) return null;
            size = v.substituted(size) orelse return null;
            if (!v.isClose()) return null;
        }
        size.depth = depth;
        return size;
    }

    /// The calculation of a `calc-size()` that the next token starts, with
    /// `size` standing for what `basis` comes to: as it is when that is a
    /// length, as a line in it unless a function other than `calc()` holds
    /// `size`, and otherwise as a tree over the keyword that `basis` is.
    fn substituted(v: *Values, basis: CalcSize) ?CalcSize {
        if (basis.keyword == null and basis.sum.fraction == 0) {
            return .{ .sum = v.sizeSum(basis.sum.length) orelse return null };
        }
        if (!v.isLinear()) {
            if (basis.keyword == null or basis.scale != 1 or basis.sum.length != 0 or basis.sum.fraction != 0 or basis.calculation != null) return null;
            return .{ .keyword = basis.keyword, .calculation = v.contentTree() orelse return null };
        }
        if (basis.calculation != null) return null;
        const start = v.index;
        const at_zero = v.sizeSum(0) orelse return null;
        v.index = start;
        const at_one = v.sizeSum(1) orelse return null;
        const slope = at_one.length - at_zero.length;
        return .{
            .keyword = basis.keyword,
            .scale = slope * basis.scale,
            .sum = .{
                .length = slope * basis.sum.length + at_zero.length,
                .fraction = slope * basis.sum.fraction + at_zero.fraction,
            },
        };
    }

    /// The calculation that the next token starts, as an argument of
    /// `calc-size()`, over a size of content that `size` names.
    fn contentTree(v: *Values) ?*const style.Calculation {
        var reader = v.readerAt(v.index);
        reader.keywords = &.{.{ .name = "size", .value = 1, .unit = .size }};
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parseSum(&reader, .length_percentage, &table) orelse return null;
        const lasting = v.keepTree(value, nodes[0..@min(table.len, nodes.len)]) orelse {
            v.context = v.context or v.font == null;
            return null;
        };
        v.index = @intCast(reader.index);
        return v.builder.keepOne(style.Calculation, .{ .of_content = lasting });
    }

    /// The tree of `value`, a calculation under `nodes`, as layout takes
    /// one, kept past the build, or null when it needs more than layout
    /// knows.
    fn keepTree(v: *Values, value: css_values.Value, nodes: []const css_values.Node) ?[]const css_values.Node {
        var kept: [css_values.max_nodes]css_values.Node = undefined;
        var room: css_values.Table = .{ .nodes = &kept };
        const calc = css_values.beforeLayout(value, nodes, .{ .font = v.font }, &room) orelse return null;
        return v.builder.keep(css_values.Node, calc.nodes(&kept));
    }

    /// Whether the calculation that the next token starts is a line in
    /// `size`, which a calculation of sums, products and `calc()` is in
    /// each length it holds (css-values-4 §10.9): whether it names no
    /// other function, or does not name `size`.
    fn isLinear(v: *Values) bool {
        var names_size = false;
        var has_function = false;
        var depth: u32 = 0;
        for (v.all()[v.index..v.end]) |token| switch (token.tag) {
            .function => {
                depth += 1;
                if (!tokenizer.eqlKeyword(v.textOf(token), "calc(")) has_function = true;
            },
            .l_paren => depth += 1,
            .r_paren => {
                if (depth == 0) break;
                depth -= 1;
            },
            .comma => if (depth == 0) break,
            .ident => if (tokenizer.eqlKeyword(v.textOf(token), "size")) {
                names_size = true;
            },
            else => {},
        };
        return !(names_size and has_function);
    }

    /// A `<calc-sum>` that the next token starts, as an argument of
    /// `calc-size()` stands, in which `size` is `size` pixels, or names
    /// nothing where `size` is null: the sum of a length and a fraction,
    /// with the reader past it. Null when it does not read.
    fn sizeSum(v: *Values, size: ?f64) ?css_values.LengthPercentage {
        var reader = v.readerAt(v.index);
        const keywords = [_]css_values.Reader.Keyword{.{ .name = "size", .value = size orelse 0, .unit = .px }};
        if (size != null) reader.keywords = &keywords;
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parseSum(&reader, .length_percentage, &table) orelse return null;
        const sum: ?css_values.LengthPercentage = switch (value) {
            .numeric => |numeric| if (numeric.unit == .percent)
                .{ .length = 0, .fraction = numeric.value / 100 }
            else if (value.resolve(&.{}, .{ .font = v.font }, .length_percentage)) |known|
                .{ .length = known.value, .fraction = 0 }
            else
                null,
            .calc => value.lengthPercentage(nodes[0..@min(table.len, nodes.len)], .{ .font = v.font }),
        };
        if (sum == null) v.context = v.context or v.font == null else v.index = @intCast(reader.index);
        return sum;
    }

    /// Whether the next token is a comma, which it reads.
    fn isComma(v: *Values) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .comma) return false;
        v.index += 1;
        return true;
    }

    /// The limit of `fit-content(limit)` when the next token opens one,
    /// which it reads, or null with nothing read. The inner null is a
    /// limit that does not read.
    fn fitContentLimit(v: *Values) ??style.Distance {
        const token = v.peek() orelse return null;
        if (token.tag != .function or !tokenizer.eqlKeyword(v.textOf(token), "fit-content(")) return null;
        v.index += 1;
        const read = v.mixed(style.Length, .non_negative) orelse return @as(?style.Distance, null);
        if (!v.isClose()) return @as(?style.Distance, null);
        return switch (read.length) {
            .fixed => |px| style.Distance.pixels(px),
            .percent => |share| .{ .px = read.offset, .percent = share },
            else => @as(?style.Distance, null),
        };
    }

    fn keyword(v: *Values, T: type, comptime names: []const struct { []const u8, T }) ?T {
        const token = v.next() orelse return null;
        if (token.tag != .ident and token.tag != .number) return null;
        for (names) |entry| {
            if (tokenizer.eqlKeyword(v.textOf(token), entry[0])) return entry[1];
        }
        return null;
    }

    /// One of `names` when the next token is one, which it reads, or null
    /// with nothing read.
    fn maybeKeyword(v: *Values, T: type, comptime names: []const struct { []const u8, T }) ?T {
        const token = v.peek() orelse return null;
        if (token.tag != .ident) return null;
        for (names) |entry| {
            if (tokenizer.eqlKeyword(v.textOf(token), entry[0])) {
                v.index += 1;
                return entry[1];
            }
        }
        return null;
    }

    /// A value of `text-overflow`: one of `clip`, `ellipsis` and a string, for a
    /// line's end edge, which gives two sides alike, or two, for its line-left
    /// edge and then its line-right edge (css-overflow-4 §4.1). Null for
    /// anything after them too, so that a declaration of more sets nothing.
    fn textOverflow(v: *Values) ?text_wrap.text_overflow.Sides {
        const left = v.overflowSide() orelse return null;
        const right = v.overflowSide() orelse left;
        return if (v.isEnd()) .{ .left = left, .right = right } else null;
    }

    fn overflowSide(v: *Values) ?text_wrap.text_overflow.Side {
        const token = v.peek() orelse return null;
        if (token.tag != .string) return v.maybeKeyword(text_wrap.text_overflow.Side, &.{ .{ "clip", .clip }, .{ "ellipsis", .ellipsis } });
        var room: [256]u8 = undefined;
        return .of(v.stringOf(token, &room));
    }

    /// The characters of the string `token`, the next one, which it passes over,
    /// written into `room`: as many as it has room for.
    fn stringOf(v: *Values, token: Token, room: []u8) []const u8 {
        v.index += 1;
        var decoded: std.ArrayList(u8) = .initBuffer(room);
        Index.decodeValue(.failing, &decoded, v.textOf(token)) catch {};
        return decoded.items;
    }

    /// A value of `text-emphasis-style`: `none`, a string, or a shape, a fill or
    /// both (css-text-decor-4 §3.1). The writing mode chooses the shape of a fill
    /// alone.
    fn emphasisMark(v: *Values) ?text.emphasis.Mark {
        const Mark = text.emphasis.Mark;
        const fills = [_]struct { []const u8, Mark.Fill }{ .{ "filled", .filled }, .{ "open", .open } };
        const token = v.peek() orelse return null;
        if (token.tag == .string) {
            var room: [256]u8 = undefined;
            return .of(v.stringOf(token, &room));
        }
        if (v.maybeKeyword(Mark, &.{.{ "none", .none }})) |none| return none;
        var fill = v.maybeKeyword(Mark.Fill, &fills);
        const shape = v.maybeKeyword(Mark.Shape, &.{
            .{ "dot", .dot },           .{ "circle", .circle }, .{ "double-circle", .double_circle },
            .{ "triangle", .triangle }, .{ "sesame", .sesame },
        });
        if (fill == null) fill = v.maybeKeyword(Mark.Fill, &fills);
        if (fill == null and shape == null) return null;
        const chosen = shape orelse return if (fill == .open) .open else .filled;
        return .ofShape(chosen, fill orelse .filled);
    }

    fn emphasisTint(v: *Values) ?EmphasisTint {
        if (v.maybeKeyword(EmphasisTint, &.{.{ "currentcolor", .{} }})) |current| return current;
        return .{ .color = v.color() orelse return null };
    }

    /// A value of `text-emphasis-position`: `auto`, or `over` or `under` with
    /// `right` or `left`, or `right` when it is left out (§3.4).
    fn emphasisPosition(v: *Values) ?text.emphasis.Position {
        const Position = text.emphasis.Position;
        const Vertical = @FieldType(Position, "vertical");
        const sides = [_]struct { []const u8, text.emphasis.Side }{ .{ "over", .over }, .{ "under", .under } };
        const verticals = [_]struct { []const u8, Vertical }{ .{ "right", .right }, .{ "left", .left } };
        if (v.isKeyword("auto")) return .{ .side = .auto };
        const before = v.maybeKeyword(Vertical, &verticals);
        const side = v.maybeKeyword(text.emphasis.Side, &sides) orelse return null;
        return .{ .side = side, .vertical = before orelse v.maybeKeyword(Vertical, &verticals) orelse .right };
    }

    /// A value of `text-emphasis-skip`: one or more of its keywords, each once
    /// (§3.5).
    fn emphasisSkip(v: *Values) ?text.emphasis.Skip {
        const Field = enum { spaces, punctuation, symbols, narrow };
        var skip: text.emphasis.Skip = .{ .spaces = false, .punctuation = false };
        while (!v.isEnd()) {
            const field = v.maybeKeyword(Field, &.{
                .{ "spaces", .spaces }, .{ "punctuation", .punctuation }, .{ "symbols", .symbols }, .{ "narrow", .narrow },
            }) orelse return null;
            switch (field) {
                inline else => |tag| {
                    if (@field(skip, @tagName(tag))) return null;
                    @field(skip, @tagName(tag)) = true;
                },
            }
        }
        return if (std.meta.eql(skip, .{ .spaces = false, .punctuation = false })) null else skip;
    }

    /// A value of `scrollbar-color`: `auto`, which leaves both colors to
    /// the platform, or the thumb's color and then the track's
    /// (css-scrollbars-1 §3).
    fn scrollbarColor(v: *Values) ?scrollbar.Colors {
        if (v.isKeyword("auto")) return .{};
        const thumb = v.color() orelse return null;
        const track = v.color() orelse return null;
        return .{ .thumb = thumb, .track = track };
    }

    /// A value of `scroll-snap-type`: `none`, or an axis with `mandatory`
    /// or `proximity` after it or neither, which is `proximity`
    /// (css-scroll-snap-1 §3.1). `block` is the vertical axis and `inline`
    /// the horizontal one, as zui lays text out.
    fn scrollSnapType(v: *Values) ?scrolling.SnapType {
        if (v.isKeyword("none")) return .{};
        const axis = v.keyword(scrolling.SnapType.Axis, &.{
            .{ "x", .x }, .{ "y", .y }, .{ "block", .block }, .{ "inline", .in_line }, .{ "both", .both },
        }) orelse return null;
        const strictness = v.maybeKeyword(scrolling.snap.Strictness, &.{ .{ "mandatory", .mandatory }, .{ "proximity", .proximity } }) orelse .proximity;
        return .{ .axis = axis, .strictness = strictness };
    }

    /// A value of `scroll-snap-align`: one or two of `none`, `start`,
    /// `end` and `center`, the first for the block axis and the second for
    /// the inline axis, which takes the first where it is left out
    /// (css-scroll-snap-1 §5.1).
    fn scrollSnapAlign(v: *Values) ?scrolling.SnapAlign {
        const names = [_]struct { []const u8, scrolling.snap.Align }{ .{ "none", .none }, .{ "start", .start }, .{ "end", .end }, .{ "center", .center } };
        const block = v.keyword(scrolling.snap.Align, &names) orelse return null;
        const in_line = v.maybeKeyword(scrolling.snap.Align, &names) orelse block;
        return .{ .in_line = in_line, .block = block };
    }

    /// A side of `scroll-padding`: `auto`, or a length or a percentage
    /// that is not negative, or a function of both (css-scroll-snap-1
    /// §4.2).
    fn scrollPadding(v: *Values) ?style.Mixed(style.Length) {
        if (v.isKeyword("auto")) return .{ .length = .auto };
        if (v.calculation()) |found| return .calculated(found);
        return v.mixed(style.Length, .non_negative);
    }

    /// One to four sides of `scroll-padding`, spread over the four sides
    /// as `margins` spreads them.
    fn scrollPaddings(v: *Values) ?[4]style.Mixed(style.Length) {
        var found: [4]style.Mixed(style.Length) = undefined;
        var len: usize = 0;
        while (len < 4 and !v.isEnd()) : (len += 1) found[len] = v.scrollPadding() orelse return null;
        return if (len == 0) null else fourSides(style.Mixed(style.Length), found[0..len]);
    }

    /// One to four sides of `scroll-margin`, each a length of either sign.
    fn scrollMargins(v: *Values) ?[4]f32 {
        var found: [4]f32 = undefined;
        var len: usize = 0;
        while (len < 4 and !v.isEnd()) : (len += 1) found[len] = v.signedLength() orelse return null;
        return if (len == 0) null else fourSides(f32, found[0..len]);
    }

    /// A value of `scrollbar-gutter`: `auto`, or `stable` with
    /// `both-edges` before or after it (css-overflow-4 §3.1).
    fn scrollbarGutter(v: *Values) ?scrollbar.Gutter {
        if (v.isKeyword("auto")) return .auto;
        if (v.isKeyword("both-edges")) return if (v.isKeyword("stable")) .stable_both_edges else null;
        if (!v.isKeyword("stable")) return null;
        return if (v.isKeyword("both-edges")) .stable_both_edges else .stable;
    }

    /// `<visual-box> || <length>`.
    fn clipMarginSide(v: *Values) ?style.ClipMargin.Side {
        var read: style.ClipMargin.Side = .{};
        var has_box = false;
        var has_length = false;
        while (v.peek()) |token| {
            if (token.tag == .ident) {
                if (has_box) return null;
                has_box = true;
                read.box = v.keyword(@FieldType(style.ClipMargin.Side, "box"), &.{
                    .{ "padding-box", .padding }, .{ "content-box", .content }, .{ "border-box", .border },
                }) orelse return null;
            } else {
                if (has_length) return null;
                has_length = true;
                read.length = v.signedLength() orelse return null;
            }
        }
        return if (has_box or has_length) read else null;
    }

    /// The shape that a value of `cursor` ends with, to which each image
    /// before it falls, since no platform of zui's shows one (css-ui-4 §cursor).
    fn cursor(v: *Values) ?style.Cursor {
        while (v.isUrl() or v.isUrlSet() or v.isUrlPair()) {
            if (!v.isAt(.comma)) for (0..2) |_| {
                _ = v.next() orelse return null;
                _ = v.numericOf(.number, null) orelse return null;
            };
            if (!v.isComma()) return null;
        }
        const token = v.next() orelse return null;
        if (token.tag != .ident) return null;
        const raw = v.textOf(token);
        var buffer: [32]u8 = undefined;
        if (raw.len > buffer.len) return null;
        for (raw, buffer[0..raw.len]) |c, *slot| slot.* = if (c == '-') '_' else std.ascii.toLower(c);
        return std.meta.stringToEnum(style.Cursor, buffer[0..raw.len]);
    }

    fn color(v: *Values) ?Color {
        const token = v.next() orelse return null;
        return v.colorOf(token);
    }

    /// Any color css-color-4 writes, and `color-mix()`, from `token`, the
    /// one just read, converted to sRGB. `currentcolor` takes the class's
    /// own color; a system color, or `currentcolor` when the class sets no
    /// color, waits for context.
    fn colorOf(v: *Values, token: Token) ?Color {
        _ = token;
        v.index -= 1;
        return (v.absoluteColor() orelse return null).toColor();
    }

    /// The next color as it is written, in its own space, as `color` reads one.
    fn absoluteColor(v: *Values) ?colors.Absolute {
        _ = v.next() orelse return null;
        var reader = v.readerAt(v.index - 1);
        const current: ?colors.Absolute = if (v.current) |c| .fromColor(c) else null;
        switch (colors.parse(&reader, .{ .current = current }) orelse return null) {
            .absolute => |parsed| {
                v.index = @intCast(reader.index);
                return parsed;
            },
            .current, .context => {
                v.context = true;
                return null;
            },
        }
    }

    /// The lines of `text-decoration-line`: `none`, or each of
    /// `underline`, `overline` and `line-through` at most once, in any
    /// order, with `blink`, which zui does not draw, or the mark of a mistake
    /// (css-text-decor-4 §2.1). Null, with nothing read, when the next token
    /// is none of them.
    fn decorationLines(v: *Values) ?style.text_decoration.Lines {
        if (v.isKeyword("none")) return .none;
        if (v.isKeyword("spelling-error")) return .{ .mistake = .spelling };
        if (v.isKeyword("grammar-error")) return .{ .mistake = .grammar };
        const Name = enum { underline, overline, line_through, blink };
        var drawn: style.text_decoration.Lines = .none;
        var seen: std.EnumSet(Name) = .empty;
        while (v.maybeKeyword(Name, &.{ .{ "underline", .underline }, .{ "overline", .overline }, .{ "line-through", .line_through }, .{ "blink", .blink } })) |name| {
            if (seen.contains(name)) return null;
            seen.insert(name);
            switch (name) {
                .underline => drawn.underline = true,
                .overline => drawn.overline = true,
                .line_through => drawn.line_through = true,
                .blink => {},
            }
        }
        return if (seen.count() == 0) null else drawn;
    }

    /// A `text-decoration-thickness`: `auto`, `from-font`, or a length or
    /// a percentage of the font size.
    fn decorationThickness(v: *Values) ?style.text_decoration.Thickness {
        if (v.isKeyword("auto")) return .auto;
        if (v.isKeyword("from-font")) return .from_font;
        if (v.calculation()) |found| return .{ .calculation = found };
        return decorationLength(style.text_decoration.Thickness, v.lengthPercentage() orelse return null);
    }

    /// A `text-underline-offset`: `auto`, or a length or a percentage of the
    /// font size (css-text-decor-4 §2.8).
    fn underlineOffset(v: *Values) ?style.text_decoration.Offset {
        if (v.isKeyword("auto")) return .auto;
        if (v.calculation()) |found| return .{ .calculation = found };
        return decorationLength(style.text_decoration.Offset, v.lengthPercentage() orelse return null);
    }

    fn decorationLength(comptime T: type, distance: style.Distance) T {
        if (distance.percent == 0) return .{ .length = distance.px };
        return if (distance.px == 0) .{ .percent = distance.percent } else .{ .sum = distance };
    }

    /// A `text-underline-position`: `auto`, or `from-font` or `under` and
    /// `left` or `right` in any order, or one of them (css-text-decor-4 §2.7).
    fn underlinePosition(v: *Values) ?style.text_decoration.UnderlinePosition {
        const Position = style.text_decoration.UnderlinePosition;
        const baselines = [_]struct { []const u8, Position.Line }{ .{ "from-font", .from_font }, .{ "under", .under } };
        const sides = [_]struct { []const u8, Position.Side }{ .{ "left", .left }, .{ "right", .right } };
        if (v.isKeyword("auto")) return .auto;
        const before = v.maybeKeyword(Position.Side, &sides);
        const by = v.maybeKeyword(Position.Line, &baselines);
        const side = before orelse v.maybeKeyword(Position.Side, &sides);
        if (by == null and side == null) return null;
        return .{ .line = by orelse .auto, .side = side orelse .auto };
    }

    fn isDelim(v: *Values, c: u8) bool {
        const token = v.peek() orelse return false;
        const matches = switch (token.tag) {
            .comma => c == ',',
            .delim => v.textOf(token)[0] == c,
            else => false,
        };
        if (matches) v.index += 1;
        return matches;
    }

    /// The width of `medium` (css-backgrounds-3 §border-width).
    const medium_line: f32 = 3;

    /// What a `border`, a side's shorthand or an `outline` names.
    const Border = struct {
        width: ?f32 = null,
        color: ?Color = null,
        border_style: ?style.BorderStyle = null,

        /// The width, `medium` where none is named.
        fn widthOr(border_parts: Border) f32 {
            return border_parts.width orelse medium_line;
        }

        /// The style, `none` where none is named (css-backgrounds-3
        /// §border-shorthands), but `solid` beside a width, as zui draws a
        /// box that sets no style.
        fn styleOr(border_parts: Border) style.BorderStyle {
            return border_parts.border_style orelse if (border_parts.width != null) .solid else .none;
        }
    };

    /// The parts of `border` in any order: a width, a style, and a color,
    /// each at most once.
    fn border(v: *Values) ?Border {
        return v.lineParts(.border);
    }

    /// What `border` reads, for a border or for an outline.
    fn lineParts(v: *Values, stroke: Stroke) ?Border {
        var parts: Border = .{};
        while (v.peek()) |token| {
            if (token.tag == .ident and parts.border_style == null) if (borderStyleOf(v.textOf(token), stroke)) |named| {
                v.index += 1;
                parts.border_style = named;
                continue;
            };
            if (parts.width == null) if (v.lineKeyword()) |width| {
                parts.width = width;
                continue;
            };
            v.index += 1;
            if (parts.width == null) if (v.lengthOf(token)) |width| {
                parts.width = width;
                continue;
            };
            if (parts.color != null) return null;
            parts.color = v.colorOf(token) orelse return null;
        }
        if (parts.width == null and parts.color == null and parts.border_style == null) return null;
        return parts;
    }

    /// A width of a border's side or of an outline, `<line-width>` of
    /// css-backgrounds-3 §border-width: `thin`, `medium`, `thick` or a
    /// length that is not negative.
    fn lineWidth(v: *Values) ?f32 {
        return v.lineKeyword() orelse v.length();
    }

    fn lineKeyword(v: *Values) ?f32 {
        return v.maybeKeyword(f32, &.{ .{ "thin", 1 }, .{ "medium", medium_line }, .{ "thick", 5 } });
    }

    /// 1 to 4 widths, spread over the four sides as `lengths` spreads them.
    fn lineWidths(v: *Values) ?geometry.Edges {
        var found: [4]f32 = undefined;
        var len: usize = 0;
        while (len < 4 and !v.isEnd()) : (len += 1) found[len] = v.lineWidth() orelse return null;
        if (len == 0) return null;
        const right = if (len > 1) found[1] else found[0];
        return .{ .top = found[0], .right = right, .bottom = if (len > 2) found[2] else found[0], .left = if (len > 3) found[3] else right };
    }

    /// A style of a border's side, as css-backgrounds-3 §border-style names
    /// them.
    fn borderStyle(v: *Values) ?style.BorderStyle {
        return v.lineStyle(.border);
    }

    /// What `borderStyle` reads, for a border or for an outline.
    fn lineStyle(v: *Values, stroke: Stroke) ?style.BorderStyle {
        const token = v.next() orelse return null;
        if (token.tag != .ident) return null;
        return borderStyleOf(v.textOf(token), stroke);
    }

    /// A number or a percentage of one, as a filter function's amount, which
    /// is never below zero.
    fn amount(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(css_values.Accepts.number_percentage.nonNegative(), null) orelse return null;
        return @floatCast(if (numeric.unit == .percent) numeric.value / 100 else numeric.value);
    }

    /// The id of the filter element that `url(#id)` names, as a slice of
    /// the sheet, from an unquoted `url` token or a quoted `url(` function.
    /// Empty, which no element has, for a URL that names a document.
    fn filterUrl(v: *Values, token: Token) ?[]const u8 {
        const url = if (token.tag == .url) v.urlOf(token) orelse return null else quoted: {
            const string = v.next() orelse return null;
            if (string.tag != .string or !v.isClose()) return null;
            break :quoted unquoted(v.textOf(string)) orelse return null;
        };
        return if (url.len > 1 and url[0] == '#') url[1..] else "";
    }

    /// The functions of a `filter`, a `backdrop-filter` or the `filter()` of
    /// an image, up to the end or a closing parenthesis, into `out`, in order
    /// (filter-effects-1 §filter-functions), or null for a function zui does
    /// not read. One with no argument takes its initial amount.
    fn filters(v: *Values, out: []style.Filter) ?[]style.Filter {
        var len: usize = 0;
        while (v.peek()) |token| {
            if (token.tag == .r_paren) break;
            v.index += 1;
            if ((token.tag != .function and token.tag != .url) or len == out.len) return null;
            const name = v.textOf(token);
            if (tokenizer.eqlKeyword(name, "drop-shadow(")) {
                out[len] = .{ .drop_shadow = v.dropShadow() orelse return null };
                len += 1;
                continue;
            }
            if (token.tag == .url or tokenizer.eqlKeyword(name, "url(")) {
                out[len] = .{ .url = v.filterUrl(token) orelse return null };
                len += 1;
                continue;
            }
            const Kind = enum { blur, brightness, contrast, grayscale, hue_rotate, invert, opacity, saturate, sepia };
            const kinds = [_]struct { []const u8, Kind }{
                .{ "blur(", .blur },           .{ "brightness(", .brightness }, .{ "contrast(", .contrast },
                .{ "grayscale(", .grayscale }, .{ "hue-rotate(", .hue_rotate }, .{ "invert(", .invert },
                .{ "opacity(", .opacity },     .{ "saturate(", .saturate },     .{ "sepia(", .sepia },
            };
            const kind = for (kinds) |entry| {
                if (tokenizer.eqlKeyword(name, entry[0])) break entry[1];
            } else return null;
            const empty = v.isClose();
            out[len] = switch (kind) {
                .blur => .{ .blur = if (empty) 0 else (v.length() orelse return null) },
                .hue_rotate => .{ .hue_rotate = if (empty) 0 else (v.angle() orelse return null) },
                // More than the whole of these four is the whole
                // (filter-effects-1 §supported-filter-functions).
                inline .grayscale, .invert, .opacity, .sepia => |tag| @unionInit(style.Filter, @tagName(tag), if (empty) 1 else @min(v.amount() orelse return null, 1)),
                inline else => |tag| @unionInit(style.Filter, @tagName(tag), if (empty) 1 else (v.amount() orelse return null)),
            };
            if (!empty and !v.isClose()) return null;
            len += 1;
        }
        return out[0..len];
    }

    /// A length or a percentage, or a calculation that mixes the two, as
    /// `style.Distance` holds one: a percentage is a share of what the
    /// property measures against.
    fn lengthPercentage(v: *Values) ?style.Distance {
        return v.signedDistance(.any);
    }

    /// A `text-autospace` (css-text-4 §8.4): `normal`, `auto`, which zui
    /// takes for `normal`, or `no-autospace`, each alone, or the places that
    /// take room with `insert` or `replace`, each at most once in any order.
    /// `writing-mode`, with the values of SVG 1.1 that css-writing-modes-4
    /// §3.2.1 keeps.
    fn writingMode(v: *Values) ?style.WritingMode {
        return v.keyword(style.WritingMode, &.{
            .{ "horizontal-tb", .horizontal_tb }, .{ "vertical-rl", .vertical_rl }, .{ "vertical-lr", .vertical_lr },
            .{ "sideways-rl", .sideways_rl },     .{ "sideways-lr", .sideways_lr }, .{ "lr", .horizontal_tb },
            .{ "lr-tb", .horizontal_tb },         .{ "rl", .horizontal_tb },        .{ "rl-tb", .horizontal_tb },
            .{ "tb", .vertical_rl },              .{ "tb-rl", .vertical_rl },
        });
    }

    /// `text-combine-upright`: `none`, `all`, or `digits` with the most digits
    /// that share the room of one character, 2 where it names none.
    fn textCombine(v: *Values) ?style.writing_mode.TextCombine {
        const combine = v.keyword(style.writing_mode.TextCombine, &.{ .{ "none", .none }, .{ "all", .all }, .{ "digits", .digits_2 } }) orelse return null;
        if (combine != .digits_2 or v.isEnd()) return combine;
        return switch (v.integer() orelse return null) {
            2 => .digits_2,
            3 => .digits_3,
            4 => .digits_4,
            else => null,
        };
    }

    /// `hanging-punctuation`: `none`, or any of `first`, `last` and one of
    /// `force-end` and `allow-end`.
    fn hangingPunctuation(v: *Values) ?style.text_spacing.Hanging {
        if (v.isKeyword("none")) return if (v.isEnd()) .none else null;
        const Keyword = enum { first, last, force_end, allow_end };
        const keywords: []const struct { []const u8, Keyword } = &.{
            .{ "first", .first },         .{ "last", .last },
            .{ "force-end", .force_end }, .{ "allow-end", .allow_end },
        };
        var read: std.EnumSet(Keyword) = .empty;
        while (!v.isEnd()) {
            const found = v.maybeKeyword(Keyword, keywords) orelse return null;
            if (read.contains(found)) return null;
            read.insert(found);
        }
        if (read.eql(.empty) or (read.contains(.force_end) and read.contains(.allow_end))) return null;
        return .{
            .first = read.contains(.first),
            .last = read.contains(.last),
            .end = if (read.contains(.force_end)) .force else if (read.contains(.allow_end)) .allow else .none,
        };
    }

    /// `text-fit`: `none`, `grow` or `shrink`, then which lines scale and then
    /// the percentage that limits them, each at most once (css-text-5 §1.1).
    fn textFit(v: *Values) ?style.text_spacing.Fit {
        const Fit = style.text_spacing.Fit;
        return .{
            .kind = v.maybeKeyword(Fit.Kind, &.{ .{ "none", .none }, .{ "grow", .grow }, .{ "shrink", .shrink } }) orelse return null,
            .lines = v.maybeKeyword(Fit.Lines, &.{ .{ "consistent", .consistent }, .{ "per-line", .per_line }, .{ "per-line-all", .per_line_all } }) orelse .consistent,
            .limit = if (v.isEnd()) Fit.unlimited else v.percentage() orelse return null,
        };
    }

    fn textAutospace(v: *Values) ?text.autospace.Autospace {
        if (v.isKeyword("no-autospace")) return if (v.isEnd()) .none else null;
        if (v.isKeyword("normal") or v.isKeyword("auto")) return if (v.isEnd()) .normal else null;
        const Keyword = enum { alpha, numeric, punctuation, insert, replace };
        const keywords: []const struct { []const u8, Keyword } = &.{
            .{ "ideograph-alpha", .alpha },   .{ "ideograph-numeric", .numeric },
            .{ "punctuation", .punctuation }, .{ "insert", .insert },
            .{ "replace", .replace },
        };
        var read: std.EnumSet(Keyword) = .empty;
        while (!v.isEnd()) {
            const found = v.maybeKeyword(Keyword, keywords) orelse return null;
            if (read.contains(found)) return null;
            read.insert(found);
        }
        if (read.contains(.insert) and read.contains(.replace)) return null;
        const has_place = read.contains(.alpha) or read.contains(.numeric) or read.contains(.punctuation);
        var autospace: text.autospace.Autospace = if (has_place) .{
            .alpha = read.contains(.alpha),
            .numeric = read.contains(.numeric),
            .punctuation = read.contains(.punctuation),
        } else .normal;
        autospace.replaces = read.contains(.replace);
        return autospace;
    }

    /// A `text-indent`: a length or a percentage, with `hanging` and
    /// `each-line` before or after it, each at most once (css-text-3
    /// §9.1).
    fn textIndent(v: *Values) ?style.text_spacing.Indent {
        var indent: style.text_spacing.Indent = .{};
        var has_length = false;
        while (!v.isEnd()) {
            if (!indent.hanging and v.isKeyword("hanging")) {
                indent.hanging = true;
            } else if (!indent.each_line and v.isKeyword("each-line")) {
                indent.each_line = true;
            } else {
                if (has_length) return null;
                indent.length = v.anyDistance() orelse return null;
                has_length = true;
            }
        }
        return if (has_length) indent else null;
    }

    /// A `text-box-trim`: which edges of a block are cut to its text
    /// (css-inline-3 §5.3).
    fn textBoxTrim(v: *Values) ?style.text_spacing.TextBox.Trim {
        return v.maybeKeyword(style.text_spacing.TextBox.Trim, &.{
            .{ "none", .{} },                  .{ "trim-start", .{ .start = true } },
            .{ "trim-end", .{ .end = true } }, .{ "trim-both", .{ .start = true, .end = true } },
        });
    }

    /// A `text-box-edge`: `auto`, one keyword that both edges take, or
    /// the over edge and then the under edge (css-inline-3 §5.2). `cap`
    /// and `ex` name an over edge alone, so the under edge follows them.
    /// zui reads no ideographic baseline from a font, and takes
    /// `ideographic` and `ideographic-ink` as `text`.
    fn textBoxEdge(v: *Values) ?style.text_spacing.TextBox.Edge {
        const Over = style.text_spacing.TextBox.Over;
        const Under = style.text_spacing.TextBox.Under;
        if (v.isKeyword("auto")) return .{};
        const over = v.maybeKeyword(Over, &.{
            .{ "text", .text }, .{ "ideographic", .text }, .{ "ideographic-ink", .text }, .{ "cap", .cap }, .{ "ex", .ex },
        });
        const under = v.maybeKeyword(Under, &.{
            .{ "text", .text }, .{ "ideographic", .text }, .{ "ideographic-ink", .text }, .{ "alphabetic", .alphabetic },
        });
        if (over == null and under == null) return null;
        return .{ .over = over orelse .text, .under = under orelse .text };
    }

    /// A value of `white-space`: one of its five keywords as css-text-4 §4.2
    /// maps them, or `<white-space-collapse> || <text-wrap-mode> ||
    /// <white-space-trim>`, each at its initial value where it is left out.
    fn whiteSpace(v: *Values) ?struct { text_wrap.Collapse, text_wrap.Mode, text.white_space_trim.Trim } {
        const Pair = struct { text_wrap.Collapse, text_wrap.Mode };
        if (v.maybeKeyword(Pair, &.{
            .{ "normal", .{ .collapse, .wrap } },
            .{ "pre", .{ .preserve, .nowrap } },
            .{ "pre-wrap", .{ .preserve, .wrap } },
            .{ "pre-line", .{ .preserve_breaks, .wrap } },
        })) |pair| return .{ pair[0], pair[1], .none };
        var collapse: ?text_wrap.Collapse = null;
        var mode: ?text_wrap.Mode = null;
        var trim: text.white_space_trim.Trim = .none;
        while (!v.isEnd()) {
            if (collapse == null) if (v.maybeKeyword(text_wrap.Collapse, &Builder.collapse_names)) |found| {
                collapse = found;
                continue;
            };
            if (mode == null) if (v.maybeKeyword(text_wrap.Mode, &Builder.mode_names)) |found| {
                mode = found;
                continue;
            };
            if (trim != text.white_space_trim.Trim.none) return null;
            trim = v.trims();
            if (trim == text.white_space_trim.Trim.none) return null;
        }
        if (collapse == null and mode == null and trim == text.white_space_trim.Trim.none) return null;
        return .{ collapse orelse .collapse, mode orelse .wrap, trim };
    }

    /// A value of `white-space-trim`: `none`, or its other keywords, each at
    /// most once and in any order (css-text-4 §4.2).
    fn whiteSpaceTrim(v: *Values) ?text.white_space_trim.Trim {
        if (v.isKeyword("none")) return .none;
        const read = v.trims();
        return if (read == text.white_space_trim.Trim.none or !v.isEnd()) null else read;
    }

    /// The keywords of `white-space-trim` that come next, or none of them.
    fn trims(v: *Values) text.white_space_trim.Trim {
        var read: text.white_space_trim.Trim = .none;
        while (!v.isEnd()) {
            if (!read.before and v.isKeyword("discard-before")) {
                read.before = true;
            } else if (!read.after and v.isKeyword("discard-after")) {
                read.after = true;
            } else if (!read.inner and v.isKeyword("discard-inner")) {
                read.inner = true;
            } else break;
        }
        return read;
    }

    /// A `max-lines`: a number of lines and `auto`, each at most once and in
    /// either order (css-overflow-4 §5.2).
    fn maxLines(v: *Values) ?text_wrap.Clamp {
        const is_first = v.isKeyword("auto");
        if (is_first and v.isEnd()) return .{ .is_set = true, .is_auto = true };
        const count = v.integer() orelse return null;
        if (count < 1) return null;
        var read: text_wrap.Clamp = .of(@intCast(count), false);
        read.is_auto = is_first or v.isKeyword("auto");
        return read;
    }

    /// A `block-ellipsis`: `no-ellipsis`, `ellipsis`, or a string
    /// (css-overflow-4 §4.2).
    fn blockEllipsis(v: *Values) ?text_wrap.text_overflow.Side {
        const token = v.peek() orelse return null;
        if (token.tag != .string) return v.maybeKeyword(text_wrap.text_overflow.Side, &.{ .{ "no-ellipsis", .clip }, .{ "ellipsis", .ellipsis } });
        var room: [256]u8 = undefined;
        return .of(v.stringOf(token, &room));
    }

    /// What `line-clamp` sets: `max-lines`, `block-ellipsis` and `continue`.
    const LineClamp = struct {
        clamp: text_wrap.Clamp,
        ellipsis: text_wrap.text_overflow.Side,
        continues: text_wrap.Continue,

        const none: LineClamp = .{ .clamp = .none, .ellipsis = .clip, .continues = .normal };
    };

    /// A `line-clamp`: `none`, or a number of lines, `auto` and an ellipsis,
    /// each at most once and in any order, and `-webkit-legacy` after them
    /// (css-overflow-4 §5.1). One with no number is `auto`.
    fn lineClamp(v: *Values) ?LineClamp {
        if (v.isKeyword("none")) return if (v.isEnd()) .none else null;
        var clamp: text_wrap.Clamp = .{ .is_set = true };
        var ellipsis: ?text_wrap.text_overflow.Side = null;
        while (!v.isEnd()) {
            if (!clamp.is_auto and v.isKeyword("auto")) {
                clamp.is_auto = true;
            } else if (clamp.lines == 0 and v.peek().?.tag == .number) {
                const count = v.integer() orelse return null;
                if (count < 1) return null;
                clamp.lines = @intCast(@min(count, text_wrap.Clamp.max_lines));
            } else if (ellipsis == null) {
                ellipsis = v.blockEllipsis() orelse break;
            } else break;
        }
        if (!clamp.is_auto and ellipsis == null and clamp.lines == 0) return null;
        if (clamp.lines == 0) clamp.is_auto = true;
        const is_legacy = !v.isEnd() and v.isKeyword("-webkit-legacy");
        if (!v.isEnd()) return null;
        return .{ .clamp = clamp, .ellipsis = ellipsis orelse .ellipsis, .continues = if (is_legacy) .legacy else .collapse };
    }

    /// A `-webkit-line-clamp`: `none` or a number of lines (css-overflow-4
    /// §5.1.1).
    fn legacyLineClamp(v: *Values) ?LineClamp {
        if (v.isKeyword("none")) return if (v.isEnd()) .none else null;
        const count = v.integer() orelse return null;
        if (count < 1 or !v.isEnd()) return null;
        return .{ .clamp = .of(@intCast(count), false), .ellipsis = .ellipsis, .continues = .legacy };
    }

    fn tabSize(v: *Values) ?style.text_spacing.TabSize {
        _ = v.next() orelse return null;
        const accepts: css_values.Accepts = .{ .numbers = true, .dimension = .length, .min = 0 };
        const numeric = v.numericOf(accepts, null) orelse return null;
        return .{ .amount = @floatCast(numeric.value), .is_length = numeric.unit != .number };
    }

    /// A `text-transform`: `none`, `math-auto`, or a case, `full-width` and
    /// `full-size-kana`, each at most once and in any order (css-text-4 §2.1).
    fn textTransform(v: *Values) ?style.text_spacing.Transform {
        if (v.isKeyword("none")) return .{};
        if (v.isKeyword("math-auto")) return .{ .math_auto = true };
        var read: style.text_spacing.Transform = .{};
        while (!v.isEnd()) {
            if (read.case == .none) if (v.maybeKeyword(style.text_spacing.Case, &.{
                .{ "uppercase", .uppercase }, .{ "lowercase", .lowercase }, .{ "capitalize", .capitalize },
            })) |case| {
                read.case = case;
                continue;
            };
            if (!read.full_width and v.isKeyword("full-width")) {
                read.full_width = true;
            } else if (!read.full_size_kana and v.isKeyword("full-size-kana")) {
                read.full_size_kana = true;
            } else return null;
        }
        return if (read.isNone()) null else read;
    }

    /// The family that a list of `font-family` (css-fonts-4 §2.1) gives a
    /// text: the list itself, by the hash of its names, as `fonts.zig`
    /// reads it, which the window tells its text stack when it takes the
    /// sheet. A list of one generic family is that family. Null when the
    /// list does not read: a name of no identifiers and no string, or no
    /// comma between two names.
    fn fontFamily(v: *Values) ?text.Family {
        var r = v.fontReader();
        var families: fonts.FamilyList = .{};
        if (!fonts.readFamilies(&r, &families)) return null;
        v.index = r.index;
        return families.family();
    }

    /// Whether the next token is a length, a percentage or a math function,
    /// which `lengthPercentage` reads.
    fn isAtDistance(v: *Values) bool {
        const token = v.peek() orelse return false;
        return switch (token.tag) {
            .percentage => true,
            .dimension => if (css_values.Unit.parse(tokenizer.unit(v.textOf(token)))) |unit| unit.baseType() == .length else false,
            .function => css_values.isMathFunction(&v.readerAt(v.index), token),
            .number => tokenizer.numberValue(v.textOf(token)) == 0,
            else => false,
        };
    }

    fn isImageFunction(name: []const u8) bool {
        for ([_][]const u8{ "linear-gradient(", "repeating-linear-gradient(", "radial-gradient(", "repeating-radial-gradient(", "conic-gradient(", "repeating-conic-gradient(", "url(", "image-set(", "-webkit-image-set(", "image(", "light-dark(", "filter(", "cross-fade(" }) |function| {
            if (tokenizer.eqlKeyword(name, function)) return true;
        }
        return false;
    }

    /// A list of `background-image` or `mask-image`, kept: `none`, or
    /// images apart by commas, each `none`, a gradient of css-images-3 or
    /// css-images-4 that zui draws, or a picture that `url()` names. A
    /// layer that is `none` draws nothing. With `keeps_none`, the list
    /// keeps it, since a background layer of `none` still has a clip
    /// (css-backgrounds-3 §3.3), and otherwise leaves it out.
    fn images(v: *Values, keeps_none: bool) ?[]const style.paint.Image {
        var read: [16]style.paint.Image = undefined;
        var len: usize = 0;
        while (true) {
            if (len == read.len) return null;
            if (!v.isKeyword("none")) {
                read[len] = v.image() orelse return null;
                len += 1;
            } else if (keeps_none) {
                read[len] = .none;
                len += 1;
            }
            if (v.isEnd()) break;
            if (!v.isDelim(',')) return null;
        }
        return v.builder.keep(style.paint.Image, read[0..len]);
    }

    /// One gradient function and its arguments, a picture that `url()` names,
    /// or an `image-set()`, an `image()`, a `filter()` or a `cross-fade()`. The
    /// images of a `light-dark()` wait for the element's color scheme
    /// (css-color-5 §light-dark).
    fn image(v: *Values) ?style.paint.Image {
        const token = v.next() orelse return null;
        if (token.tag == .url) return .{ .url = v.urlOf(token) orelse return null };
        if (token.tag != .function) return null;
        const name = v.textOf(token);
        const Kind = enum { linear, radial, conic };
        const functions = [_]struct { []const u8, Kind, bool }{
            .{ "linear-gradient(", .linear, false }, .{ "repeating-linear-gradient(", .linear, true },
            .{ "radial-gradient(", .radial, false }, .{ "repeating-radial-gradient(", .radial, true },
            .{ "conic-gradient(", .conic, false },   .{ "repeating-conic-gradient(", .conic, true },
        };
        // A gradient is asked first, since a value with a `var()` in it is read
        // again whenever the property changes.
        const kind, const repeating = for (functions) |entry| {
            if (tokenizer.eqlKeyword(name, entry[0])) break .{ entry[1], entry[2] };
        } else return v.otherImage(name);
        switch (kind) {
            .linear => {
                var linear: style.paint.Linear = .{ .stops = &.{}, .repeating = repeating };
                var method: ?style.paint.Interpolation = null;
                var said_direction = false;
                while (true) {
                    if (method == null and v.isKeyword("in")) {
                        method = v.interpolationMethod() orelse return null;
                    } else if (!said_direction and v.lineDirection(&linear)) {
                        said_direction = true;
                    } else break;
                }
                if ((method != null or said_direction) and !v.isDelim(',')) return null;
                var is_modern = false;
                var calculated: style.paint.CalculatedGradient = .{ .image = undefined };
                linear.stops = v.stops(.length, &is_modern, &calculated) orelse return null;
                linear.interpolation = method orelse if (is_modern) .oklab else .srgb;
                return v.gradient(.{ .linear = linear }, &calculated);
            },
            .radial => {
                var radial: style.paint.Radial = .{ .stops = &.{}, .repeating = repeating };
                var calculated: style.paint.CalculatedGradient = .{ .image = undefined };
                var said = false;
                var sized = false;
                var is_circle: ?bool = null;
                // How many radii it gives: one for a circle, which is no
                // share of the box, and two for an ellipse (css-images-3
                // §radial-size).
                var radii: usize = 0;
                var method: ?style.paint.Interpolation = null;
                while (true) {
                    if (method == null and v.isKeyword("in")) {
                        method = v.interpolationMethod() orelse return null;
                    } else if (is_circle == null and v.isKeyword("circle")) {
                        is_circle = true;
                    } else if (is_circle == null and v.isKeyword("ellipse")) {
                        is_circle = false;
                    } else if (sized) {
                        break;
                    } else if (v.maybeKeyword(style.paint.Extent, &.{
                        .{ "closest-side", .closest_side },     .{ "farthest-side", .farthest_side },
                        .{ "closest-corner", .closest_corner }, .{ "farthest-corner", .farthest_corner },
                    })) |extent| {
                        radial.extent = extent;
                        sized = true;
                    } else if (v.isAtDistance()) {
                        const x = v.cornerLength() orelse return null;
                        radii = if (v.isAtDistance()) 2 else 1;
                        if (radii == 1 and (x.calculation != null or x.distance.percent != 0)) return null;
                        const y = if (radii == 2) v.cornerLength() orelse return null else x;
                        radial.extent = .{ .radii = .{ .x = x.distance, .y = y.distance } };
                        calculated.radii = .{ x.calculation, y.calculation };
                        sized = true;
                    } else break;
                    said = true;
                }
                if (is_circle) |circle| {
                    if (radii == @as(usize, if (circle) 2 else 1)) return null;
                    radial.circle = circle;
                }
                if (v.isKeyword("at")) {
                    const center = v.anyPosition() orelse return null;
                    radial.center = center.distances();
                    calculated.center = .{ center.x.calculation, center.y.calculation };
                    said = true;
                }
                if (method == null and v.isKeyword("in")) method = v.interpolationMethod() orelse return null;
                if ((said or method != null) and !v.isDelim(',')) return null;
                var is_modern = false;
                radial.stops = v.stops(.length, &is_modern, &calculated) orelse return null;
                radial.interpolation = method orelse if (is_modern) .oklab else .srgb;
                return v.gradient(.{ .radial = radial }, &calculated);
            },
            .conic => {
                var conic: style.paint.Conic = .{ .stops = &.{}, .repeating = repeating };
                var calculated: style.paint.CalculatedGradient = .{ .image = undefined };
                var said = false;
                var method: ?style.paint.Interpolation = null;
                if (v.isKeyword("in")) method = v.interpolationMethod() orelse return null;
                if (v.isKeyword("from")) {
                    conic.from = v.angle() orelse return null;
                    said = true;
                }
                if (v.isKeyword("at")) {
                    const center = v.anyPosition() orelse return null;
                    conic.center = center.distances();
                    calculated.center = .{ center.x.calculation, center.y.calculation };
                    said = true;
                }
                if (method == null and v.isKeyword("in")) method = v.interpolationMethod() orelse return null;
                if ((said or method != null) and !v.isDelim(',')) return null;
                var is_modern = false;
                conic.stops = v.stops(.angle, &is_modern, &calculated) orelse return null;
                conic.interpolation = method orelse if (is_modern) .oklab else .srgb;
                return v.gradient(.{ .conic = conic }, &calculated);
            },
        }
    }

    /// The gradient `plain`, with the functions of `calculated` where it has
    /// any.
    fn gradient(v: *Values, plain: style.paint.Image, calculated: *const style.paint.CalculatedGradient) ?style.paint.Image {
        const functions = calculated.radii ++ calculated.center;
        const is_calculated = for (functions) |function| {
            if (function != null) break true;
        } else calculated.stops.len > 0;
        if (!is_calculated) return plain;
        var whole = calculated.*;
        whole.image = plain;
        return v.composed(.{ .calculated = whole });
    }

    /// Reads the rest of an image that is the function `name` and no gradient.
    fn otherImage(v: *Values, name: []const u8) ?style.paint.Image {
        if (tokenizer.eqlKeyword(name, "url(")) {
            // A quoted URL is a function whose one argument is a string.
            const string = v.next() orelse return null;
            if (string.tag != .string or !v.isClose()) return null;
            return .{ .url = unquoted(v.textOf(string)) orelse return null };
        }
        if (tokenizer.eqlKeyword(name, "image-set(") or tokenizer.eqlKeyword(name, "-webkit-image-set(")) return v.imageSet();
        if (tokenizer.eqlKeyword(name, "image(")) return v.plainImage();
        if (tokenizer.eqlKeyword(name, "filter(")) return v.filteredImage();
        if (tokenizer.eqlKeyword(name, "cross-fade(")) return v.crossFade();
        if (tokenizer.eqlKeyword(name, "light-dark(")) {
            v.context = v.isImagePair();
            return null;
        }
        return null;
    }

    /// Whether neither argument of the `light-dark()` just opened is a string,
    /// which is no image, even where a string stands for a `url()`
    /// (css-color-5 §light-dark).
    fn isImagePair(v: *const Values) bool {
        var rest = v.fontReader();
        if ((rest.peek() orelse return false).tag == .string) return false;
        rest.index += @intCast((css_values.atTop(rest.tokens[rest.index..rest.end], .comma) orelse return false) + 1);
        return (rest.peek() orelse return false).tag != .string;
    }

    /// An image, or the string of a `url()`.
    fn imageOrString(v: *Values) ?style.paint.Image {
        const token = v.peek() orelse return null;
        if (token.tag != .string) return v.image();
        v.index += 1;
        return .{ .url = unquoted(v.textOf(token)) orelse return null };
    }

    /// The image of the one color `fill`: a gradient of one stop.
    fn solid(v: *Values, fill: Color) ?style.paint.Image {
        return .{ .linear = .{ .stops = v.builder.keep(style.Stop, &.{.{ .color = fill }}) orelse return null } };
    }

    /// The image that `made` makes of others, kept.
    fn composed(v: *Values, made: style.paint.ComposedImage) ?style.paint.Image {
        return .{ .composed = v.builder.keepOne(style.paint.ComposedImage, made) orelse return null };
    }

    /// What an `image()` holds, up to its closing parenthesis: a picture by its
    /// URL, a color, or both (css-images-4 §image-notation).
    fn plainImage(v: *Values) ?style.paint.Image {
        const token = v.peek() orelse return null;
        const is_picture = token.tag == .string or token.tag == .url or (token.tag == .function and tokenizer.eqlKeyword(v.textOf(token), "url("));
        const picture: ?style.paint.Image = if (is_picture) v.imageOrString() orelse return null else null;
        if (picture) |named| {
            if (v.isClose()) return named;
            if (!v.isDelim(',')) return null;
        }
        const fill = v.color() orelse return null;
        if (!v.isClose()) return null;
        const named = picture orelse return v.solid(fill);
        return v.composed(.{ .fallback = .{ .image = named, .color = .{.{ .color = fill }} } });
    }

    /// The image and the filters of a `filter()`, up to its closing
    /// parenthesis (filter-effects-1 §FilterCSSImageValue).
    fn filteredImage(v: *Values) ?style.paint.Image {
        const filtered = v.imageOrString() orelse return null;
        if (!v.isDelim(',')) return null;
        var read: [16]style.Filter = undefined;
        const functions = v.filters(&read) orelse return null;
        if (functions.len == 0 or !v.isClose()) return null;
        const filter = v.builder.keep(style.Filter, functions) orelse return null;
        return v.composed(.{ .filter = .{ .image = filtered, .filter = filter } });
    }

    /// The images and the colors of a `cross-fade()`, up to its closing
    /// parenthesis, with the share of the whole that css-images-4
    /// §cross-fade-function gives each.
    fn crossFade(v: *Values) ?style.paint.Image {
        var read: [16]style.paint.FadedImage = undefined;
        var is_given: [16]bool = undefined;
        var len: usize = 0;
        var given: f32 = 0;
        var missing: f32 = 0;
        while (true) {
            if (len == read.len) return null;
            var share: ?f32 = null;
            if (v.isAtShare()) share = v.fadeShare() orelse return null;
            const token = v.peek() orelse return null;
            const is_image = token.tag == .url or (token.tag == .function and isImageFunction(v.textOf(token)));
            const one = if (is_image) v.image() orelse return null else v.solid(v.color() orelse return null) orelse return null;
            if (share == null and v.isAtShare()) share = v.fadeShare() orelse return null;
            is_given[len] = share != null;
            read[len] = .of(one, share orelse 0);
            if (share) |of| given += of else missing += 1;
            len += 1;
            if (v.isClose()) break;
            if (!v.isDelim(',')) return null;
        }
        for (read[0..len], is_given[0..len]) |*faded, has_share| {
            const share = if (has_share) faded.share() / @max(given, 1) else @max(1 - given, 0) / missing;
            faded.* = .of(faded.image, share);
        }
        return v.composed(.{ .cross_fade = v.builder.keep(style.paint.FadedImage, read[0..len]) orelse return null });
    }

    fn isAtShare(v: *Values) bool {
        const token = v.peek() orelse return false;
        return token.tag == .percentage or (token.tag == .function and css_values.isMathFunction(&v.readerAt(v.index), token));
    }

    /// A percentage of either sign, as a share of 1.
    fn percentage(v: *Values) ?f32 {
        if (!v.isAtShare()) return null;
        v.index += 1;
        const share = v.numericOf(.{ .percentages = .raw }, null) orelse return null;
        return @floatCast(share.value / 100);
    }

    /// The percentage that `isAtShare` found, from 0 to 100, as a share of 1.
    fn fadeShare(v: *Values) ?f32 {
        v.index += 1;
        const share = v.numericOf(.{ .percentages = .raw, .min = 0, .max = 100 }, null) orelse return null;
        return @floatCast(share.value / 100);
    }

    /// The options of `image-set()` up to its closing parenthesis, kept: each
    /// an image or the string of a `url()`, with a resolution and a `type()`
    /// after it in either order (css-images-4 §image-set-notation). An option
    /// of a type zui does not decode is left out, and so is one whose
    /// resolution an option before it has.
    fn imageSet(v: *Values) ?style.paint.Image {
        var read: [16]style.paint.SetOption = undefined;
        var len: usize = 0;
        while (true) {
            var option: style.paint.SetOption = .{ .image = v.imageOrString() orelse return null };
            if (option.image == .set) return null;
            var is_decoded = true;
            var has_resolution = false;
            var has_type = false;
            while (!v.isAtDelimOrClose()) {
                const part = v.next() orelse return null;
                if (part.tag == .function and tokenizer.eqlKeyword(v.textOf(part), "type(")) {
                    const string = v.next() orelse return null;
                    if (has_type or string.tag != .string or !v.isClose()) return null;
                    has_type = true;
                    is_decoded = pictures.isDecoded(unquoted(v.textOf(string)) orelse "");
                } else {
                    if (has_resolution) return null;
                    has_resolution = true;
                    option.resolution = @floatCast((v.numericOf(.resolution, null) orelse return null).value);
                }
            }
            const is_repeated = for (read[0..len]) |earlier| {
                if (earlier.resolution == option.resolution) break true;
            } else false;
            if (is_decoded and !is_repeated) {
                if (len == read.len) return null;
                read[len] = option;
                len += 1;
            }
            if (v.isClose()) break;
            if (!v.isDelim(',')) return null;
        }
        return .{ .set = v.builder.keep(style.paint.SetOption, read[0..len]) orelse return null };
    }

    /// The color stops of a gradient up to its closing parenthesis, kept:
    /// each a color and up to two places, as css-images-3
    /// §color-stop-syntax reads them, a place a length or a percentage of a
    /// line, a `calc()` of both, or an angle or a percentage of a turn, and
    /// between two of them a transition hint of css-images-4
    /// §color-transition-hint, a place alone. Sets `is_modern` when a color
    /// is written in a syntax past sRGB's legacy ones, which mixes the
    /// gradient's colors in Oklab by default, and keeps in `calculated` the
    /// functions that give a place.
    fn stops(v: *Values, places: StopPlaces, is_modern: *bool, calculated: *style.paint.CalculatedGradient) ?[]const style.Stop {
        var read: [32]style.Stop = undefined;
        var functions: [read.len]?*const style.Calculation = @splat(null);
        var is_calculated = false;
        var len: usize = 0;
        while (true) {
            if (len == read.len) return null;
            // A hint stands between two color stops, alone.
            if (len != 0 and !read[len - 1].is_hint and v.isAtStopPlace(places)) {
                const place = v.stopPlace(places) orelse return null;
                read[len] = .hint(place.distance);
                functions[len] = place.calculation;
                if (place.calculation != null) is_calculated = true;
                len += 1;
                if (!v.isDelim(',')) return null;
                continue;
            }
            if (v.isModernColor()) is_modern.* = true;
            const read_color = v.absoluteColor() orelse return null;
            const stop_color = read_color.toColor();
            const exact = v.exactColor(read_color);
            // sRGB's legacy syntax has no `none`.
            if (read_color.missing[0] or read_color.missing[1] or read_color.missing[2] or read_color.missing[3]) is_modern.* = true;
            var count: usize = 0;
            while (count < 2 and !v.isAtDelimOrClose()) : (count += 1) {
                if (len == read.len) return null;
                const place = v.stopPlace(places) orelse return null;
                read[len] = .{ .color = stop_color, .exact = exact, .at = place.distance };
                functions[len] = place.calculation;
                if (place.calculation != null) is_calculated = true;
                len += 1;
            }
            if (count == 0) {
                if (len == read.len) return null;
                read[len] = .{ .color = stop_color, .exact = exact };
                len += 1;
            }
            if (v.isClose()) break;
            if (!v.isDelim(',')) return null;
        }
        if (read[len - 1].is_hint) return null;
        if (is_calculated) calculated.stops = v.builder.keep(?*const style.Calculation, functions[0..len]) orelse return null;
        return v.builder.keep(style.Stop, read[0..len]);
    }

    /// `parsed` as a gradient mixes it, kept, or null when zui's color holds
    /// it: one of sRGB's legacy syntax with no component missing.
    fn exactColor(v: *Values, parsed: colors.Absolute) ?*const style.paint.ExactColor {
        const is_missing = std.mem.findScalar(bool, &parsed.missing, true) != null;
        switch (parsed.space) {
            .hsl, .hwb => if (!is_missing) return null,
            .srgb => {
                const c = parsed.components;
                if (!is_missing and @min(c[0], c[1], c[2]) >= 0 and @max(c[0], c[1], c[2]) <= 1) return null;
            },
            else => {},
        }
        return v.builder.keepOne(style.paint.ExactColor, .{
            .space = switch (parsed.space) {
                inline else => |tag| @field(style.paint.ColorSpace, @tagName(tag)),
            },
            .components = .{ @floatCast(parsed.components[0]), @floatCast(parsed.components[1]), @floatCast(parsed.components[2]) },
            .alpha = @floatCast(parsed.alpha),
            .missing = parsed.missing,
        });
    }

    /// What a stop's place is: a length-percentage along a line, or an
    /// angle-percentage around a conic gradient.
    const StopPlaces = enum { length, angle };

    /// Whether the next token starts a stop's place: a length, a
    /// percentage or a math function, or for a conic gradient an angle.
    fn isAtStopPlace(v: *Values, places: StopPlaces) bool {
        if (v.isAtDistance()) return true;
        if (places == .length) return false;
        const token = v.peek() orelse return false;
        return token.tag == .dimension;
    }

    /// The place of a stop or a hint: a length-percentage along a line, or
    /// an angle or a percentage of a turn around a conic gradient.
    fn stopPlace(v: *Values, places: StopPlaces) ?style.paint.AnyDistance {
        switch (places) {
            .length => return v.anyDistance(),
            .angle => {
                if (v.peek()) |token| if (token.tag == .percentage) {
                    v.index += 1;
                    return .share(@floatCast(tokenizer.numberValue(v.textOf(token)) / 100));
                };
                const token = v.next() orelse return null;
                if (token.tag == .number and tokenizer.numberValue(v.textOf(token)) == 0) return .{};
                // A math function may add a percentage, of a turn, to an angle.
                const accepts: css_values.Accepts = .{ .dimension = .angle, .percentages = .dimension };
                return .pixels(@floatCast((v.numericOf(accepts, 360) orelse return null).value));
            },
        }
    }

    /// Whether the next token is a color written in a syntax past the
    /// legacy ones of sRGB, which css-color-4 §12.1 names: hex, a name,
    /// `rgb()`, `hsl()` and `hwb()`, none of them relative to another color.
    fn isModernColor(v: *Values) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .function) return false;
        v.index += 1;
        const is_relative = v.isAtKeyword("from");
        v.index -= 1;
        if (is_relative) return true;
        for ([_][]const u8{ "lab(", "lch(", "oklab(", "oklch(", "color(", "color-mix(" }) |name| {
            if (tokenizer.eqlKeyword(v.textOf(token), name)) return true;
        }
        return false;
    }

    /// The rest of a `<color-interpolation-method>` after `in`: a color
    /// space, and for a polar one a way round for its hue (css-color-4
    /// §12.1).
    fn interpolationMethod(v: *Values) ?style.paint.Interpolation {
        const token = v.next() orelse return null;
        if (token.tag != .ident) return null;
        const named = colors.Space.parse(v.textOf(token)) orelse return null;
        var method: style.paint.Interpolation = .{ .space = switch (named) {
            inline else => |tag| @field(style.paint.ColorSpace, @tagName(tag)),
        } };
        if (method.space.isPolar()) {
            if (v.maybeKeyword(style.paint.HueMethod, &.{ .{ "shorter", .shorter }, .{ "longer", .longer }, .{ "increasing", .increasing }, .{ "decreasing", .decreasing } })) |hue| {
                if (!v.isKeyword("hue")) return null;
                method.hue = hue;
            }
        }
        return method;
    }

    /// The direction of a linear gradient's line, an angle or `to` and a
    /// side or a corner, into `linear`. False, with nothing read, when the
    /// next token starts none.
    fn lineDirection(v: *Values, linear: *style.paint.Linear) bool {
        if (v.angle()) |degrees| {
            linear.angle = degrees;
            return true;
        }
        if (!v.isAtKeyword("to")) return false;
        const start = v.index;
        v.index += 1;
        const sides = [_]struct { []const u8, Side }{ .{ "top", .top }, .{ "right", .right }, .{ "bottom", .bottom }, .{ "left", .left } };
        const first = v.maybeKeyword(Side, &sides) orelse {
            v.index = start;
            return false;
        };
        const second = v.maybeKeyword(Side, &sides);
        const is_vertical = struct {
            fn of(side: Side) bool {
                return side == .top or side == .bottom;
            }
        }.of;
        if (second) |other| {
            if (is_vertical(first) == is_vertical(other)) {
                v.index = start;
                return false;
            }
            const vertical = if (is_vertical(first)) first else other;
            const horizontal = if (is_vertical(first)) other else first;
            linear.to_corner = if (vertical == .top)
                (if (horizontal == .left) .top_left else .top_right)
            else
                (if (horizontal == .left) .bottom_left else .bottom_right);
            return true;
        }
        linear.angle = switch (first) {
            .top => 0,
            .right => 90,
            .bottom => 180,
            .left => 270,
        };
        return true;
    }

    /// Whether the next token is a comma or the closing parenthesis, which
    /// it leaves.
    fn isAtDelimOrClose(v: *Values) bool {
        const token = v.peek() orelse return true;
        if (token.tag == .r_paren) return true;
        return token.tag == .comma or (token.tag == .delim and v.textOf(token)[0] == ',');
    }

    /// A place of a box, as the `at` of a gradient or a shape gives one:
    /// one keyword or distance, or two, the first across unless it says
    /// otherwise, or two edges with a distance from each after it, as
    /// css-values-4 §position reads them.
    fn position(v: *Values) ?style.paint.Position {
        return (v.placeIn(false, false) orelse return null).distances();
    }

    /// What `position` reads, or one that math functions give.
    fn anyPosition(v: *Values) ?style.paint.AnyPosition {
        return v.placeIn(true, false);
    }

    /// A place of `background-position`, which is what `anyPosition` reads or
    /// two edges with a distance after one of them (css-backgrounds-3
    /// §background-position).
    fn layerPosition(v: *Values) ?style.paint.AnyPosition {
        return v.placeIn(true, true);
    }

    /// What `position` reads, with the calculations that only the layer
    /// resolves where it `is_layer`, and what `layerPosition` reads beside it
    /// where it `takes_three`.
    fn placeIn(v: *Values, comptime is_layer: bool, takes_three: bool) ?style.paint.AnyPosition {
        var parts: [4]PositionPart = undefined;
        var len: usize = 0;
        while (len < parts.len and (len == 0 or v.isAtPositionPart())) : (len += 1) parts[len] = v.positionPart(is_layer) orelse return null;
        if (len > 2) return if (len == 4 or takes_three) v.edgePosition(parts[0..len]) else null;
        return placeOf(parts[0], if (len > 1) parts[1] else null);
    }

    /// The place that one or two parts give, or null when both are of one
    /// axis or a distance stands on the axis of the other.
    fn placeOf(first: PositionPart, second: ?PositionPart) ?style.paint.AnyPosition {
        var result: style.paint.AnyPosition = .center;
        if (second) |down| {
            // A vertical keyword first turns the pair around, and a
            // distance keeps the axis of where it stands.
            const swapped = first.axis == .y or down.axis == .x;
            if (swapped and (first.edge == .none or down.edge == .none)) return null;
            const x = if (swapped) down else first;
            const y = if (swapped) first else down;
            if (x.axis == .y or y.axis == .x) return null;
            result.x = x.distance;
            result.y = y.distance;
        } else switch (first.axis) {
            .y => result.y = first.distance,
            .x, .either => result.x = first.distance,
        }
        return result;
    }

    const PositionPart = struct {
        distance: style.paint.AnyDistance,
        axis: enum { x, y, either },
        /// The edge a keyword names, from which a distance after it
        /// measures in a place of three or four values: the near one for
        /// `left` and `top`, the far one for `right` and `bottom`.
        edge: enum { none, near, far, center } = .none,
    };

    /// The place that three or four parts give, each edge keyword with a
    /// distance from that edge after it or none, or null when they do not
    /// make one across and one down.
    fn edgePosition(v: *Values, parts: []const PositionPart) ?style.paint.AnyPosition {
        var places: [2]PositionPart = undefined;
        var count: usize = 0;
        var i: usize = 0;
        while (i < parts.len) {
            var named = parts[i];
            i += 1;
            if (named.edge == .none or count == places.len) return null;
            if (i < parts.len and parts[i].edge == .none) {
                if (named.edge == .center) return null;
                const offset = parts[i].distance;
                i += 1;
                named.distance = if (named.edge == .far) v.fromFarEdge(style.paint.AnyDistance, offset) orelse return null else offset;
            }
            places[count] = named;
            count += 1;
        }
        if (count != 2) return null;
        const swapped = places[0].axis == .y or places[1].axis == .x;
        const x = if (swapped) places[1] else places[0];
        const y = if (swapped) places[0] else places[1];
        if (x.axis == .y or y.axis == .x) return null;
        return .{ .x = x.distance, .y = y.distance };
    }

    fn isAtPositionPart(v: *Values) bool {
        if (v.isAtDistance()) return true;
        const token = v.peek() orelse return false;
        if (token.tag != .ident) return false;
        for ([_][]const u8{ "left", "right", "top", "bottom", "center" }) |word| {
            if (tokenizer.eqlKeyword(v.textOf(token), word)) return true;
        }
        return false;
    }

    fn positionPart(v: *Values, comptime is_layer: bool) ?PositionPart {
        if (v.isKeyword("left")) return .{ .distance = .share(0), .axis = .x, .edge = .near };
        if (v.isKeyword("right")) return .{ .distance = .share(1), .axis = .x, .edge = .far };
        if (v.isKeyword("top")) return .{ .distance = .share(0), .axis = .y, .edge = .near };
        if (v.isKeyword("bottom")) return .{ .distance = .share(1), .axis = .y, .edge = .far };
        if (v.isKeyword("center")) return .{ .distance = .share(0.5), .axis = .either, .edge = .center };
        if (!v.isAtDistance()) return null;
        if (is_layer) return .{ .distance = v.anyDistance() orelse return null, .axis = .either };
        return .{ .distance = .{ .distance = v.lengthPercentage() orelse return null }, .axis = .either };
    }

    /// A list apart by commas of what `one` reads, kept.
    fn list(v: *Values, comptime T: type, comptime one: fn (*Values) ?T) ?[]const T {
        var read: [16]T = undefined;
        var len: usize = 0;
        while (true) {
            if (len == read.len) return null;
            read[len] = one(v) orelse return null;
            len += 1;
            if (v.isEnd()) break;
            if (!v.isDelim(',')) return null;
        }
        return v.builder.keep(T, read[0..len]);
    }

    /// A size of a layer, as `background-size` gives one.
    fn layerSize(v: *Values) ?style.paint.LayerSize {
        if (v.isKeyword("cover")) return .cover;
        if (v.isKeyword("contain")) return .contain;
        const width = v.layerLength() orelse return null;
        const height = if (v.isAtDistance() or v.isAtKeyword("auto")) v.layerLength() orelse return null else style.paint.LayerLength.auto;
        return .{ .size = .{ .width = width, .height = height } };
    }

    fn layerLength(v: *Values) ?style.paint.LayerLength {
        if (v.isKeyword("auto")) return .auto;
        if (v.calculation()) |found| return .{ .calculation = found };
        return .{ .length = v.signedDistance(.non_negative) orelse return null };
    }

    fn isAtKeyword(v: *Values, word: []const u8) bool {
        const token = v.peek() orelse return false;
        return token.tag == .ident and tokenizer.eqlKeyword(v.textOf(token), word);
    }

    /// How a layer tiles, as `background-repeat` gives it.
    fn repeats(v: *Values) ?Repeats {
        if (v.isKeyword("repeat-x")) return .{ .x = .repeat, .y = .no_repeat };
        if (v.isKeyword("repeat-y")) return .{ .x = .no_repeat, .y = .repeat };
        const names = [_]struct { []const u8, style.paint.Repeat }{ .{ "repeat", .repeat }, .{ "no-repeat", .no_repeat }, .{ "space", .space }, .{ "round", .round } };
        const x = v.maybeKeyword(style.paint.Repeat, &names) orelse return null;
        const y = v.maybeKeyword(style.paint.Repeat, &names) orelse x;
        return .{ .x = x, .y = y };
    }

    /// One of an element's boxes, as `background-clip` names it.
    fn boxEdge(v: *Values) ?style.paint.BoxEdge {
        return v.maybeKeyword(style.paint.BoxEdge, &.{ .{ "border-box", .border_box }, .{ "padding-box", .padding_box }, .{ "content-box", .content_box } });
    }

    /// A box, or `border-area` and `text` in either order or one alone, as
    /// `background-clip` names a clip (css-backgrounds-4 §2.8).
    fn backgroundClip(v: *Values) ?style.paint.BoxEdge {
        if (v.isKeyword("text")) return if (v.isKeyword("border-area")) .border_area_text else .text;
        if (v.isKeyword("border-area")) return if (v.isKeyword("text")) .border_area_text else .border_area;
        return v.boxEdge();
    }

    /// A `<geometry-box>`, as `mask-origin` names one. An element with a
    /// CSS box takes the border box for `fill-box`, `stroke-box` and
    /// `view-box`, as css-masking-1 §the-mask-origin computes them.
    fn maskOrigin(v: *Values) ?style.paint.BoxEdge {
        return v.maybeKeyword(style.paint.BoxEdge, &.{
            .{ "border-box", .border_box }, .{ "padding-box", .padding_box }, .{ "content-box", .content_box },
            .{ "fill-box", .border_box },   .{ "stroke-box", .border_box },   .{ "view-box", .border_box },
        });
    }

    /// A `<geometry-box>` or `no-clip`, as `mask-clip` names one.
    fn maskClip(v: *Values) ?style.paint.BoxEdge {
        if (v.isKeyword("no-clip")) return .no_clip;
        return v.maskOrigin();
    }

    fn maskMode(v: *Values) ?style.paint.MaskMode {
        return v.maybeKeyword(style.paint.MaskMode, &mask_mode_keywords);
    }

    fn composite(v: *Values) ?style.paint.Composite {
        return v.maybeKeyword(style.paint.Composite, &composite_keywords);
    }

    fn attachment(v: *Values) ?style.paint.Attachment {
        return v.maybeKeyword(style.paint.Attachment, &attachment_keywords);
    }

    fn blendMode(v: *Values) ?style.Blend {
        return v.maybeKeyword(style.Blend, &blend_keywords);
    }

    /// A place across, as `background-position-x` gives one.
    fn positionAcross(v: *Values) ?style.paint.AnyDistance {
        return v.positionAlong("left", "right", .x);
    }

    /// A place down, as `background-position-y` gives one.
    fn positionDown(v: *Values) ?style.paint.AnyDistance {
        return v.positionAlong("top", "bottom", .y);
    }

    /// A place along `axis`, whose near edge is `near` and far edge `far`:
    /// `center`, a distance, or an edge, which may be where the axis starts
    /// or ends, with a distance from it after it, as css-backgrounds-4
    /// §background-position-longhands reads one.
    fn positionAlong(v: *Values, comptime near: []const u8, comptime far: []const u8, comptime axis: logical.ScreenAxis) ?style.paint.AnyDistance {
        if (v.isKeyword("center")) return .share(0.5);
        const is_start = v.isKeyword(@tagName(axis) ++ "-start");
        const is_end = !is_start and v.isKeyword(@tagName(axis) ++ "-end");
        const is_far = if (is_start or is_end) is_start == v.builder.outcome.flow.startsFar(axis) else v.isKeyword(far);
        const is_near = !is_far and (is_start or is_end or v.isKeyword(near));
        if (!v.isAtDistance()) return if (is_far) .share(1) else if (is_near) .{} else null;
        const offset = v.anyDistance() orelse return null;
        return if (is_far) v.fromFarEdge(style.paint.AnyDistance, offset) else offset;
    }

    /// The sum of `terms`, one of which a function gives, or null where no
    /// tree holds it.
    fn weighed(v: *Values, terms: []const style.Calculation.Term) ?style.paint.AnyDistance {
        var buffer: [css_values.max_nodes]css_values.Node = undefined;
        const nodes = style.Calculation.sumOf(terms, &buffer) orelse return null;
        const kept = v.builder.keep(css_values.Node, nodes) orelse return null;
        return .{ .calculation = v.builder.keepOne(style.Calculation, .{ .nodes = kept }) orelse return null };
    }

    /// The sum of two lengths of the type `Length`, a `Distance` or an
    /// `AnyDistance`, each times its weight, or null where no tree holds it.
    fn sumIn(v: *Values, comptime Length: type, terms: [2]Length, weights: [2]f32) ?Length {
        var sum: style.Distance = .{};
        var weighted: [2]style.Calculation.Term = undefined;
        for (&weighted, terms, weights) |*to, term, weight| {
            const any: style.paint.AnyDistance = if (Length == style.Distance) .{ .distance = term } else term;
            sum.px += weight * any.distance.px;
            sum.percent += weight * any.distance.percent;
            to.* = .{ .of = any, .weight = weight };
        }
        if (Length == style.Distance) return sum;
        if (terms[0].calculation == null and terms[1].calculation == null) return .{ .distance = sum };
        return v.weighed(&weighted);
    }

    /// The distance from the other edge of a box of a place `offset` from one.
    fn fromFarEdge(v: *Values, comptime Length: type, offset: Length) ?Length {
        return v.sumIn(Length, .{ .share(1), offset }, .{ 1, -1 });
    }

    /// The image of `border-image-source` or `mask-border-source`, `none`
    /// or one image.
    fn borderSource(v: *Values) ?style.paint.Image {
        if (v.isKeyword("none")) return .none;
        return v.image();
    }

    /// A `border-image-slice`: one to four numbers of the image's pixels
    /// or percentages of its size, none of them negative, as `margin` takes
    /// its sides, and `fill` before or after them.
    fn slice(v: *Values) ?Slice {
        var result: Slice = .{};
        if (v.isKeyword("fill")) result.fill = true;
        var read: [4]style.Distance = undefined;
        var shares: [4]bool = undefined;
        var len: usize = 0;
        while (len < 4) : (len += 1) {
            if (!v.isAtShareOrNumber()) break;
            v.index += 1;
            const numeric = v.numericOf(css_values.Accepts.number_percentage.nonNegative(), null) orelse return null;
            shares[len] = numeric.unit == .percent;
            read[len] = if (shares[len]) .{ .percent = @floatCast(numeric.value / 100) } else .pixels(@floatCast(numeric.value));
        }
        if (len == 0) return null;
        if (!result.fill and v.isKeyword("fill")) result.fill = true;
        result.sides = fourSides(style.Distance, read[0..len]);
        for (fourSides(bool, shares[0..len]), 0..) |is_share, side| result.shares.setValue(side, is_share);
        return result;
    }

    /// Whether a number, a percentage or a math function comes next.
    fn isAtShareOrNumber(v: *Values) bool {
        const token = v.peek() orelse return false;
        return switch (token.tag) {
            .number, .percentage => true,
            .function => css_values.isMathFunction(&v.readerAt(v.index), token),
            else => false,
        };
    }

    /// A `border-image-width`, or an outset where `allows_auto` is false:
    /// one to four sides, each a number of the border's width, a length,
    /// or for a width a percentage or `auto`.
    fn imageWidths(v: *Values, allows_auto: bool) ?ImageWidths {
        var read: [4]style.paint.ImageWidth = undefined;
        var len: usize = 0;
        while (len < 4) : (len += 1) {
            if (allows_auto and v.isKeyword("auto")) {
                read[len] = .auto;
                continue;
            }
            if (v.calculation()) |found| {
                if (!allows_auto) return null;
                read[len] = .{ .calculated = found };
                continue;
            }
            const token = v.peek() orelse break;
            if (token.tag == .number or token.tag == .function) {
                const start = v.index;
                if (v.number()) |times| {
                    read[len] = .{ .times = times };
                    continue;
                }
                v.index = start;
            }
            read[len] = switch (token.tag) {
                .dimension, .percentage, .function => .{ .length = v.signedDistance(.non_negative) orelse return null },
                else => break,
            };
            if (!allows_auto and read[len] == .length and read[len].length.percent != 0) return null;
        }
        if (len == 0) return null;
        return fourSides(style.paint.ImageWidth, read[0..len]);
    }

    /// A `border-image-repeat`: how it tiles across, and down, which takes
    /// the same where it is left out.
    fn imageRepeats(v: *Values) ?ImageRepeats {
        const x = v.maybeKeyword(style.paint.ImageRepeat, &image_repeat_keywords) orelse return null;
        const y = v.maybeKeyword(style.paint.ImageRepeat, &image_repeat_keywords) orelse x;
        return .{ .x = x, .y = y };
    }

    /// The four sides of one to four values, top, right, bottom and left,
    /// as `margin` takes them.
    fn fourSides(comptime T: type, read: []const T) [4]T {
        const right = if (read.len > 1) read[1] else read[0];
        return .{ read[0], right, if (read.len > 2) read[2] else read[0], if (read.len > 3) read[3] else right };
    }

    const BorderImageParts = struct {
        source: style.paint.Image = .none,
        slice: Slice,
        width: ImageWidths,
        outset: ImageWidths = @splat(.{ .times = 0 }),
        repeat: ImageRepeats = .{},
        mode: style.paint.MaskMode = .alpha,
    };

    /// A value of `border-image`, or of `mask-border` where `is_mask`
    /// says: a source, a slice with a width after a slash and an outset
    /// after another, and a tiling, in any order, as css-backgrounds-3
    /// §border-image-shorthand reads them, and for the border of a mask
    /// its mode. What it leaves out takes its initial value, which for a
    /// border of a mask is a slice of none and widths of `auto`.
    fn borderImageShorthand(v: *Values, is_mask: bool) ?BorderImageParts {
        var parts: BorderImageParts = if (is_mask) .{ .slice = .none, .width = @splat(.auto) } else .{ .slice = .{}, .width = @splat(.{ .times = 1 }) };
        var has_source = false;
        var has_slice = false;
        var has_repeat = false;
        var has_mode = false;
        if (v.isEnd()) return null;
        while (!v.isEnd()) {
            const token = v.peek().?;
            if (!has_source and (v.isAtKeyword("none") or (token.tag == .function and isImageFunction(v.textOf(token))) or token.tag == .url)) {
                parts.source = v.borderSource() orelse return null;
                has_source = true;
            } else if (!has_slice and (v.isAtShareOrNumber() or v.isAtKeyword("fill"))) {
                parts.slice = v.slice() orelse return null;
                has_slice = true;
                if (v.isDelim('/')) {
                    if (!v.isAtDelim('/')) parts.width = v.imageWidths(true) orelse return null;
                    if (v.isDelim('/')) parts.outset = v.imageWidths(false) orelse return null;
                }
            } else if (!has_repeat and v.isAtImageRepeat()) {
                parts.repeat = v.imageRepeats() orelse return null;
                has_repeat = true;
            } else if (is_mask and !has_mode and (v.isAtKeyword("alpha") or v.isAtKeyword("luminance"))) {
                parts.mode = if (v.isKeyword("alpha")) .alpha else blk: {
                    _ = v.next();
                    break :blk .luminance;
                };
                has_mode = true;
            } else return null;
        }
        return parts;
    }

    fn isAtDelim(v: *Values, delim: u8) bool {
        const token = v.peek() orelse return false;
        return token.tag == .delim and v.textOf(token)[0] == delim;
    }

    fn isAtImageRepeat(v: *Values) bool {
        for (image_repeat_keywords) |entry| {
            if (v.isAtKeyword(entry[0])) return true;
        }
        return false;
    }

    const MaskParts = struct {
        images: []const style.paint.Image,
        sizes: []const style.paint.LayerSize,
        positions: []const style.paint.AnyPosition,
        repeats: []const Repeats,
        clips: []const style.paint.BoxEdge,
        origins: []const style.paint.BoxEdge,
        modes: []const style.paint.MaskMode,
        composites: []const style.paint.Composite,
    };

    /// A value of the `mask` shorthand, its lists kept: layers apart by
    /// commas, each an image, a place with a size after a slash, a tiling,
    /// up to two boxes or a box and `no-clip`, an operator and a mode, in
    /// any order, as css-masking-1 §the-mask reads them. One box is the
    /// origin and the clip both, and two are the origin and then the clip.
    fn maskShorthand(v: *Values) ?MaskParts {
        const most = 16;
        var images_read: [most]style.paint.Image = undefined;
        var sizes: [most]style.paint.LayerSize = undefined;
        var positions: [most]style.paint.AnyPosition = undefined;
        var repeat_list: [most]Repeats = undefined;
        var clips: [most]style.paint.BoxEdge = undefined;
        var origins: [most]style.paint.BoxEdge = undefined;
        var modes: [most]style.paint.MaskMode = undefined;
        var composites: [most]style.paint.Composite = undefined;
        if (v.isEnd()) return null;
        var len: usize = 0;
        while (true) {
            if (len == most) return null;
            var layer_image: ?style.paint.Image = null;
            var size: style.paint.LayerSize = .auto;
            var place: ?style.paint.AnyPosition = null;
            var tiling: ?Repeats = null;
            var boxes: [2]style.paint.BoxEdge = undefined;
            var box_count: usize = 0;
            var is_unclipped = false;
            var mode: ?style.paint.MaskMode = null;
            var operator: ?style.paint.Composite = null;
            while (!v.isEnd() and !v.isAtComma()) {
                const token = v.peek().?;
                if (v.isAtKeyword("none") or (token.tag == .function and isImageFunction(v.textOf(token))) or token.tag == .url) {
                    if (layer_image != null) return null;
                    layer_image = v.borderSource() orelse return null;
                } else if (v.isAtPositionPart()) {
                    if (place != null) return null;
                    place = v.anyPosition() orelse return null;
                    if (v.isDelim('/')) size = v.layerSize() orelse return null;
                } else if (v.isAtRepeat()) {
                    if (tiling != null) return null;
                    tiling = v.repeats() orelse return null;
                } else if (v.isKeyword("no-clip")) {
                    if (is_unclipped or box_count == boxes.len) return null;
                    is_unclipped = true;
                } else if (v.maskOrigin()) |edge| {
                    if (box_count == @as(usize, if (is_unclipped) 1 else boxes.len)) return null;
                    boxes[box_count] = edge;
                    box_count += 1;
                } else if (v.maskMode()) |named| {
                    if (mode != null) return null;
                    mode = named;
                } else if (v.composite()) |named| {
                    if (operator != null) return null;
                    operator = named;
                } else return null;
            }
            images_read[len] = layer_image orelse .none;
            sizes[len] = size;
            positions[len] = place orelse .top_left;
            repeat_list[len] = tiling orelse .{};
            origins[len] = if (box_count > 0) boxes[0] else .border_box;
            clips[len] = if (is_unclipped) .no_clip else if (box_count > 1) boxes[1] else if (box_count > 0) boxes[0] else .border_box;
            modes[len] = mode orelse .match_source;
            composites[len] = operator orelse .add;
            len += 1;
            if (v.isEnd()) break;
            if (!v.isDelim(',')) return null;
        }
        const b = v.builder;
        return .{
            .images = b.keep(style.paint.Image, images_read[0..len]) orelse return null,
            .sizes = b.keep(style.paint.LayerSize, sizes[0..len]) orelse return null,
            .positions = b.keep(style.paint.AnyPosition, positions[0..len]) orelse return null,
            .repeats = b.keep(Repeats, repeat_list[0..len]) orelse return null,
            .clips = b.keep(style.paint.BoxEdge, clips[0..len]) orelse return null,
            .origins = b.keep(style.paint.BoxEdge, origins[0..len]) orelse return null,
            .modes = b.keep(style.paint.MaskMode, modes[0..len]) orelse return null,
            .composites = b.keep(style.paint.Composite, composites[0..len]) orelse return null,
        };
    }

    /// A value of `clip`, kept as the inset of the border box it leaves:
    /// `auto`, or `rect()` of four lengths or `auto`s, all with commas
    /// between them or none, the first and the third from the top edge and
    /// the others from the left one (css-masking-1 §clip-property).
    fn clip(v: *Values) ??*const style.ClipPath {
        if (v.isKeyword("auto")) return @as(?*const style.ClipPath, null);
        const token = v.next() orelse return null;
        if (token.tag != .function or !tokenizer.eqlKeyword(v.textOf(token), "rect(")) return null;
        var edges: [4]?f32 = undefined;
        var has_commas = false;
        for (&edges, 0..) |*edge, i| {
            if (i != 0) {
                const has_comma = v.isComma();
                if (i == 1) has_commas = has_comma else if (has_comma != has_commas) return null;
            }
            edge.* = if (v.isKeyword("auto")) null else v.signedLength() orelse return null;
        }
        if (!v.isClose()) return null;
        return v.builder.keepOne(style.ClipPath, .{ .shape = .{ .inset = .{
            .top = .pixels(edges[0] orelse 0),
            .right = if (edges[1]) |right| .{ .px = -right, .percent = 1 } else .{},
            .bottom = if (edges[2]) |bottom| .{ .px = -bottom, .percent = 1 } else .{},
            .left = .pixels(edges[3] orelse 0),
        } }, .is_clip = true }) orelse null;
    }

    /// A value of `clip-path`, kept: `none`, or one basic shape, one box or
    /// both in either order (css-masking-1 §the-clip-path). A `url()` clips
    /// nothing, since no window holds the element it names.
    fn clipPath(v: *Values) ??*const style.ClipPath {
        if (v.isKeyword("none") or v.isUrl()) return @as(?*const style.ClipPath, null);
        const before = v.shapeBox();
        const shape: ?style.Shape = if (v.isEnd()) null else v.basicShape(.all) orelse return null;
        const after: ?style.shape.Box = if (before == null) v.shapeBox() else null;
        if (!v.isEnd() or (shape == null and before == null)) return null;
        const box: ?style.shape.Box = before orelse after;
        return v.builder.keepOne(style.ClipPath, .{ .shape = shape, .box = box orelse .border_box }) orelse null;
    }

    /// A value of `shape-outside`, kept: `none`, one image alone, or one basic
    /// shape, one box or both in either order (css-shapes-1
    /// §shape-outside-property).
    fn shapeOutside(v: *Values) ??*const style.FloatShape.Outside {
        const Outside = style.FloatShape.Outside;
        if (v.isKeyword("none")) return @as(?*const Outside, null);
        const start = v.index;
        const before = v.floatBox();
        const shape: ?style.Shape = if (v.isEnd()) null else v.basicShape(.all) orelse {
            if (before != null) return null;
            v.index = start;
            const drawn = v.image() orelse return null;
            if (!v.isEnd()) return null;
            return v.builder.keepOne(Outside, .{ .image = drawn }) orelse null;
        };
        const after = if (before == null) v.floatBox() else null;
        if (!v.isEnd() or (shape == null and before == null)) return null;
        return v.builder.keepOne(Outside, .{ .shape = .{ .shape = shape, .box = before orelse after orelse .margin_box } }) orelse null;
    }

    /// The box that a shape of a float is measured in, which has a margin and
    /// is none of SVG's.
    fn floatBox(v: *Values) ?style.shape.Box {
        return v.maybeKeyword(style.shape.Box, &.{
            .{ "margin-box", .margin_box },   .{ "border-box", .border_box },           .{ "padding-box", .padding_box },
            .{ "content-box", .content_box }, .{ "half-border-box", .half_border_box },
        });
    }

    /// A value of `object-view-box`, kept: `none`, or a rectangle, whose radii
    /// nothing reads (css-images-5 §object-view-box).
    fn viewBox(v: *Values) ??*const style.Shape {
        if (v.isKeyword("none")) return @as(?*const style.Shape, null);
        const shape = v.basicShape(.all) orelse return null;
        const is_inset = switch (shape) {
            .inset => true,
            .calculated => |calculated| calculated.* == .inset,
            .circle, .ellipse, .polygon, .path => false,
        };
        if (!is_inset or !v.isEnd()) return null;
        return v.builder.keepOne(style.Shape, shape) orelse null;
    }

    /// A value of `border-shape`, kept: `none`, or one basic shape or two,
    /// each before the box it is measured in (css-borders-4
    /// §border-shape-func).
    fn borderShape(v: *Values) ??*const style.paint.BorderShape {
        if (v.isKeyword("none")) return @as(?*const style.paint.BorderShape, null);
        const outer = v.basicShape(.all) orelse return null;
        const outer_box = v.shapeBox();
        if (v.isEnd()) return v.builder.keepOne(style.paint.BorderShape, .{ .outer = .{ .shape = outer, .box = outer_box orelse .half_border_box } }) orelse null;
        const inner = v.basicShape(.all) orelse return null;
        const inner_box = v.shapeBox();
        if (!v.isEnd()) return null;
        return v.builder.keepOne(style.paint.BorderShape, .{
            .outer = .{ .shape = outer, .box = outer_box orelse .border_box },
            .inner = .{ .shape = inner, .box = inner_box orelse .padding_box },
        }) orelse null;
    }

    /// The box that a shape is measured in. The three boxes of SVG stand for
    /// boxes of CSS on an element that has some (css-masking-1
    /// §typedef-geometry-box).
    fn shapeBox(v: *Values) ?style.shape.Box {
        return v.maybeKeyword(style.shape.Box, &.{
            .{ "border-box", .border_box }, .{ "padding-box", .padding_box },         .{ "content-box", .content_box },
            .{ "margin-box", .margin_box }, .{ "half-border-box", .half_border_box }, .{ "fill-box", .content_box },
            .{ "stroke-box", .border_box }, .{ "view-box", .border_box },
        });
    }

    /// One basic shape of css-shapes-1, whose lists `Builder` keeps. A path
    /// that takes no fill rule is that of `offset-path`.
    fn basicShape(v: *Values, takes: ShapeSyntax) ?style.Shape {
        const start = v.index;
        const context = v.context;
        if (v.shapeOf(style.Shape, takes)) |shape| return shape;
        // One with a function in it reads as this kind alone, so that every
        // other is held and drawn without its trees.
        v.index = start;
        v.context = context;
        const shape = v.shapeOf(style.Shape.Calculated, takes) orelse return null;
        return .{ .calculated = v.builder.keepOne(style.Shape.Calculated, shape) orelse return null };
    }

    const ShapeSyntax = enum { all, no_path_rule };

    /// `basicShape` as `Kind`, `style.Shape` or `style.Shape.Calculated`.
    fn shapeOf(v: *Values, comptime Kind: type, takes: ShapeSyntax) ?Kind {
        const Length = LengthOf(Kind);
        const token = v.next() orelse return null;
        if (token.tag != .function) return null;
        const name = v.textOf(token);
        const shape: Kind = if (tokenizer.eqlKeyword(name, "inset("))
            .{ .inset = v.insetShape(Kind) orelse return null }
        else if (tokenizer.eqlKeyword(name, "rect("))
            .{ .inset = v.rectangle(Kind) orelse return null }
        else if (tokenizer.eqlKeyword(name, "xywh("))
            .{ .inset = v.placedRectangle(Kind) orelse return null }
        else if (tokenizer.eqlKeyword(name, "circle(")) circle: {
            const radius = if (v.isAtKeyword("at") or v.isAt(.r_paren)) .closest_side else v.shapeRadius(Length) orelse return null;
            break :circle .{ .circle = .{ .radius = radius, .center = if (v.isKeyword("at")) v.placeOfShape(Kind) orelse return null else null } };
        } else if (tokenizer.eqlKeyword(name, "ellipse(")) ellipse: {
            const has_radii = !v.isAtKeyword("at") and !v.isAt(.r_paren);
            const x: style.shape.RadiusOf(Length) = if (has_radii) v.shapeRadius(Length) orelse return null else .closest_side;
            const y = if (has_radii and !v.isAtKeyword("at") and !v.isAt(.r_paren)) v.shapeRadius(Length) orelse return null else x;
            break :ellipse .{ .ellipse = .{ .x = x, .y = y, .center = if (v.isKeyword("at")) v.placeOfShape(Kind) orelse return null else null } };
        } else if (tokenizer.eqlKeyword(name, "polygon("))
            .{ .polygon = v.polygon(Kind) orelse return null }
        else if (Kind == style.Shape and tokenizer.eqlKeyword(name, "path("))
            .{ .path = v.pathString(takes == .all) orelse return null }
        else if (tokenizer.eqlKeyword(name, "shape("))
            .{ .path = v.shapeCommands(Kind) orelse return null }
        else
            return null;
        return if (v.isClose()) shape else null;
    }

    /// The type of the lengths of `Kind`.
    fn LengthOf(comptime Kind: type) type {
        return if (Kind == style.Shape) style.Distance else style.paint.AnyDistance;
    }

    /// A length of a shape.
    fn lengthOfShape(v: *Values, comptime Length: type) ?Length {
        return if (Length == style.Distance) v.lengthPercentage() else v.anyDistance();
    }

    /// The place that `at` or a command gives a shape of `Kind`.
    fn placeOfShape(v: *Values, comptime Kind: type) ?Kind.Place {
        return if (Kind == style.Shape) v.position() else v.anyPosition();
    }

    fn insetShape(v: *Values, comptime Kind: type) ?Kind.Inset {
        const Length = LengthOf(Kind);
        var sides: [4]Length = undefined;
        var len: usize = 0;
        while (len < 4 and v.isAtDistance()) : (len += 1) sides[len] = v.lengthOfShape(Length) orelse return null;
        if (len == 0) return null;
        const right = if (len > 1) sides[1] else sides[0];
        return .{
            .top = sides[0],
            .right = right,
            .bottom = if (len > 2) sides[2] else sides[0],
            .left = if (len > 3) sides[3] else right,
            .radii = v.roundedCorners(Kind) orelse return null,
        };
    }

    /// The four edges of `rect()`, from the top edge of the box and from its
    /// left one.
    fn rectangle(v: *Values, comptime Kind: type) ?Kind.Inset {
        const Length = LengthOf(Kind);
        var edges: [4]?Length = undefined;
        for (&edges) |*edge| edge.* = if (v.isKeyword("auto")) null else v.lengthOfShape(Length) orelse return null;
        return .{
            .top = edges[0] orelse .{},
            .right = if (edges[1]) |right| v.fromFarEdge(Length, right) orelse return null else .{},
            .bottom = if (edges[2]) |bottom| v.fromFarEdge(Length, bottom) orelse return null else .{},
            .left = edges[3] orelse .{},
            .radii = v.roundedCorners(Kind) orelse return null,
        };
    }

    /// The corner and the size of `xywh()`.
    fn placedRectangle(v: *Values, comptime Kind: type) ?Kind.Inset {
        const Length = LengthOf(Kind);
        const left = v.lengthOfShape(Length) orelse return null;
        const top = v.lengthOfShape(Length) orelse return null;
        const width = v.extentOfShape(Length) orelse return null;
        const height = v.extentOfShape(Length) orelse return null;
        return .{
            .top = top,
            .right = v.fromFarEdge(Length, v.sumIn(Length, .{ left, width }, .{ 1, 1 }) orelse return null) orelse return null,
            .bottom = v.fromFarEdge(Length, v.sumIn(Length, .{ top, height }, .{ 1, 1 }) orelse return null) orelse return null,
            .left = left,
            .radii = v.roundedCorners(Kind) orelse return null,
        };
    }

    /// A length of a shape that is not negative. What a function gives is zero
    /// where it comes to less.
    fn extentOfShape(v: *Values, comptime Length: type) ?Length {
        if (Length == style.Distance) return v.padding();
        const found = v.calculation() orelse return .{ .distance = v.padding() orelse return null };
        var buffer: [css_values.max_nodes]css_values.Node = undefined;
        const nodes = css_values.notNegative(found.nodes, &buffer) orelse return null;
        return .{ .calculation = v.builder.keepOne(style.Calculation, .{ .nodes = v.builder.keep(css_values.Node, nodes) orelse return null }) orelse return null };
    }

    /// `round` and the radii after it as `border-radius` gives them, or square
    /// corners where a rectangle names none.
    fn roundedCorners(v: *Values, comptime Kind: type) ?[4]Kind.CornerRadius {
        var radii: [4]Kind.CornerRadius = @splat(.{});
        if (!v.isKeyword("round")) return radii;
        const read = v.cornerRadii() orelse return null;
        if (Kind != style.Shape) return read;
        for (&radii, read) |*to, from| {
            if (from.x.calculation != null or from.y.calculation != null) return null;
            to.* = .{ .x = from.x.distance, .y = from.y.distance };
        }
        return radii;
    }

    /// The fill rule that a polygon or a path starts with, or null with
    /// nothing read.
    fn fillRule(v: *Values) ?style.shape.FillRule {
        return v.maybeKeyword(style.shape.FillRule, &.{ .{ "nonzero", .nonzero }, .{ "evenodd", .even_odd } });
    }

    fn polygon(v: *Values, comptime Kind: type) ?Kind.Polygon {
        const rule = v.fillRule();
        const is_round = v.isKeyword("round");
        const round = if (is_round) v.length() orelse return null else 0;
        if ((rule != null or is_round) and !v.isComma()) return null;
        var buffer: [most_parts]Kind.Place = undefined;
        var points = v.listOf(Kind.Place, &buffer) orelse return null;
        while (true) {
            points.appendBounded(v.twoDistances(Kind) orelse return null) catch return null;
            if (!v.isComma()) break;
        }
        return .{ .points = v.finished(Kind.Place, points) orelse return null, .rule = rule orelse .nonzero, .round = .pixels(round) };
    }

    /// Two distances, across and down.
    fn twoDistances(v: *Values, comptime Kind: type) ?Kind.Place {
        const x = v.lengthOfShape(LengthOf(Kind)) orelse return null;
        return .{ .x = x, .y = v.lengthOfShape(LengthOf(Kind)) orelse return null };
    }

    /// How many points or commands a shape that the compiler reads has room
    /// for. One read at run time has room for all.
    const most_parts = 256;

    /// A list with room for the parts from here to the end of the value,
    /// which commas part, in `buffer` in the compiler.
    fn listOf(v: *Values, comptime T: type, buffer: *[most_parts]T) ?std.ArrayList(T) {
        if (@inComptime()) return .initBuffer(buffer);
        var count: usize = 1;
        for (v.all()[v.index..v.end]) |token| count += @intFromBool(token.tag == .comma);
        return std.ArrayList(T).initCapacity(v.builder.data, count) catch {
            v.builder.is_out_of_memory = true;
            return null;
        };
    }

    /// The items of a list of `listOf`, which outlive the build.
    fn finished(v: *Values, comptime T: type, found: std.ArrayList(T)) ?[]const T {
        return if (@inComptime()) v.builder.keep(T, found.items) else found.items;
    }

    /// What `path()` holds: a fill rule, where it `takes_rule`, and SVG's path
    /// data. The compiler reads none.
    fn pathString(v: *Values, takes_rule: bool) ?style.Shape.Path {
        if (@inComptime()) return null;
        const rule = if (takes_rule) v.fillRule() else null;
        if (rule != null and !v.isComma()) return null;
        const token = v.next() orelse return null;
        if (token.tag != .string) return null;
        var arena: std.heap.ArenaAllocator = .init(v.builder.data);
        defer arena.deinit();
        const read = readPath(arena.allocator(), v.textOf(token)) catch {
            v.builder.is_out_of_memory = true;
            return null;
        };
        const path = read orelse return null;
        return .{ .commands = v.builder.keep(style.Shape.Command, path.commands) orelse return null, .rule = rule orelse .nonzero, .forms = path.forms };
    }

    fn readPath(arena: Allocator, quoted: []const u8) Allocator.Error!?style.Shape.Path {
        var data: std.ArrayList(u8) = .empty;
        try Index.decodeValue(arena, &data, quoted);
        return path_data.read(arena, data.items);
    }

    /// What `shape()` holds: a fill rule, where it starts, and its commands
    /// (css-shapes-1 §shape-function).
    fn shapeCommands(v: *Values, comptime Kind: type) ?Kind.Path {
        const rule = v.fillRule() orelse .nonzero;
        if (!v.isKeyword("from")) return null;
        const start = v.placeOfShape(Kind) orelse return null;
        var buffer: [most_parts]Kind.Command = undefined;
        var pen: path_data.PenOf(Kind) = .{ .commands = v.listOf(Kind.Command, &buffer) orelse return null };
        pen.note(.move, .origin);
        pen.move(start);
        if (!v.isComma()) return null;
        while (true) {
            if (pen.commands.items.len == pen.commands.capacity) return null;
            v.shapeCommand(Kind, &pen) orelse return null;
            if (!v.isComma()) break;
        }
        return .{ .commands = v.finished(Kind.Command, pen.commands) orelse return null, .rule = rule, .forms = pen.forms(false) };
    }

    /// Reads one command of `shape()` and puts it down with `pen`.
    fn shapeCommand(v: *Values, comptime Kind: type, pen: *path_data.PenOf(Kind)) ?void {
        const Length = LengthOf(Kind);
        const Name = enum { move, line, hline, vline, curve, smooth, arc, close };
        const name = v.keyword(Name, &.{
            .{ "move", .move },   .{ "line", .line },     .{ "hline", .hline }, .{ "vline", .vline },
            .{ "curve", .curve }, .{ "smooth", .smooth }, .{ "arc", .arc },     .{ "close", .close },
        }) orelse return null;
        if (name == .close) {
            pen.note(.close, .origin);
            return pen.close();
        }
        const is_by = v.isKeyword("by");
        if (!is_by and !v.isKeyword("to")) return null;
        const base: path_data.Origin = if (is_by) .start else .origin;
        const from = pen.at;
        if (name == .hline or name == .vline) {
            const distance = v.lineEnd(Length, name == .hline, is_by) orelse return null;
            var to = from;
            const along = if (name == .hline) &to.x else &to.y;
            along.* = if (is_by) v.sumIn(Length, .{ along.*, distance }, .{ 1, 1 }) orelse return null else distance;
            pen.note(if (name == .hline) .hline else .vline, base);
            return pen.line(to);
        }
        const to = (if (is_by) v.movedBy(Kind, from, v.twoDistances(Kind) orelse return null) else v.placeOfShape(Kind)) orelse return null;
        switch (name) {
            .move => {
                pen.note(.move, base);
                pen.move(to);
            },
            .line => {
                pen.note(.line, base);
                pen.line(to);
            },
            .curve => {
                if (!v.isKeyword("with")) return null;
                const first = v.controlPoint(Kind, pen, is_by, to) orelse return null;
                if (!v.isDelim('/')) {
                    pen.note(.quad, base);
                    return pen.quad(first, to);
                }
                const second = v.controlPoint(Kind, pen, is_by, to) orelse return null;
                pen.note(.cubic, base);
                pen.cubic(first, second, to);
            },
            .smooth => {
                if (!v.isKeyword("with")) {
                    pen.note(.smooth_quad, base);
                    return pen.quad(v.reflected(Kind, from, pen.lastControl(.quad)) orelse return null, to);
                }
                const second = v.controlPoint(Kind, pen, is_by, to) orelse return null;
                pen.note(.smooth_cubic, base);
                pen.cubic(v.reflected(Kind, from, pen.lastControl(.cubic)) orelse return null, second, to);
            },
            .arc => {
                pen.note(.arc, base);
                pen.arc(v.shapeArc(Kind, to) orelse return null);
            },
            .hline, .vline, .close => unreachable,
        }
    }

    fn movedBy(v: *Values, comptime Kind: type, from: Kind.Place, by: Kind.Place) ?Kind.Place {
        return v.placeBetween(Kind, from, by, .{ 1, 1 });
    }

    /// `control` mirrored about `at`, the pen, or the pen where it is null.
    fn reflected(v: *Values, comptime Kind: type, at: Kind.Place, control: ?Kind.Place) ?Kind.Place {
        return v.placeBetween(Kind, at, control orelse return at, .{ 2, -1 });
    }

    /// The sum of two places, each times its weight.
    fn placeBetween(v: *Values, comptime Kind: type, a: Kind.Place, b: Kind.Place, weights: [2]f32) ?Kind.Place {
        const Length = LengthOf(Kind);
        return .{ .x = v.sumIn(Length, .{ a.x, b.x }, weights) orelse return null, .y = v.sumIn(Length, .{ a.y, b.y }, weights) orelse return null };
    }

    /// Where `hline` or `vline` goes: a distance, or the name of a place on
    /// its axis.
    fn lineEnd(v: *Values, comptime Length: type, is_across: bool, is_by: bool) ?Length {
        if (v.isAtDistance()) return v.lengthOfShape(Length);
        if (is_by) return null;
        return if (is_across) v.keyword(Length, &.{
            .{ "left", .share(0) },    .{ "center", .share(0.5) }, .{ "right", .share(1) },
            .{ "x-start", .share(0) }, .{ "x-end", .share(1) },
        }) else v.keyword(Length, &.{
            .{ "top", .share(0) },     .{ "center", .share(0.5) }, .{ "bottom", .share(1) },
            .{ "y-start", .share(0) }, .{ "y-end", .share(1) },
        });
    }

    /// A control point of a curve from `pen` to `end`: a place of the box, or two
    /// distances from an end or from the corner of the box, which a curve
    /// `is_by` counts from its start where they say no other.
    fn controlPoint(v: *Values, comptime Kind: type, pen: *path_data.PenOf(Kind), is_by: bool, end: Kind.Place) ?Kind.Place {
        const is_pair = v.isAtDistance();
        const given = (if (is_by) v.twoDistances(Kind) else v.placeOfShape(Kind)) orelse return null;
        var base: path_data.Origin = if (is_by) .start else .origin;
        if (v.isKeyword("from")) {
            if (!is_pair) return null;
            base = v.keyword(path_data.Origin, &.{ .{ "start", .start }, .{ "end", .end }, .{ "origin", .origin } }) orelse return null;
        }
        pen.noteOrigin(base);
        return switch (base) {
            .start => v.movedBy(Kind, pen.at, given),
            .end => v.movedBy(Kind, end, given),
            .origin => given,
        };
    }

    /// What follows the end of an arc: `of` and its radii, and its sweep, its
    /// size and its turn, in any order.
    fn shapeArc(v: *Values, comptime Kind: type, to: Kind.Place) ?Kind.Command.Arc {
        const Length = LengthOf(Kind);
        var radii: ?Kind.CornerRadius = null;
        var is_shared = false;
        var is_clockwise: ?bool = null;
        var is_large: ?bool = null;
        var degrees: ?f32 = null;
        while (!v.isAtDelimOrClose()) {
            if (radii == null and v.isKeyword("of")) {
                const x = v.lengthOfShape(Length) orelse return null;
                is_shared = !v.isAtDistance();
                radii = .{ .x = x, .y = if (is_shared) x else v.lengthOfShape(Length) orelse return null };
            } else if (degrees == null and v.isKeyword("rotate")) {
                degrees = v.angle() orelse return null;
            } else if (is_clockwise == null and (v.isAtKeyword("cw") or v.isAtKeyword("ccw"))) {
                is_clockwise = v.keyword(bool, &.{ .{ "cw", true }, .{ "ccw", false } });
            } else if (is_large == null) {
                is_large = v.keyword(bool, &.{ .{ "large", true }, .{ "small", false } }) orelse return null;
            } else return null;
        }
        return .{
            .to = to,
            .radii = radii orelse return null,
            .is_shared = is_shared,
            .degrees = degrees orelse 0,
            .is_large = is_large orelse false,
            .is_clockwise = is_clockwise orelse false,
        };
    }

    const Motion = struct {
        position: style.Offset.Start = .normal,
        path: ?*const style.Offset.Path = null,
        distance: style.paint.AnyDistance = .{},
        rotate: style.Offset.Rotation = .{},
        anchor: ?style.paint.AnyPosition = null,
    };

    /// A value of `offset`: a position, a path with a distance and a
    /// rotation, or both, and an anchor after a slash (motion-1
    /// §offset-shorthand).
    fn motion(v: *Values) ?Motion {
        var read: Motion = .{};
        const has_path_first = v.isAtOffsetPath();
        if (!has_path_first) read.position = v.offsetPosition() orelse return null;
        if (has_path_first or v.isAtOffsetPath()) {
            if (!v.isKeyword("none")) read.path = v.offsetPath() orelse return null;
            var has_distance = false;
            var has_rotation = false;
            while (!v.isEnd() and !v.isAtDelim('/')) {
                if (!has_rotation and v.isAtRotation()) {
                    read.rotate = v.offsetRotate() orelse return null;
                    has_rotation = true;
                } else if (!has_distance) {
                    read.distance = v.anyDistance() orelse return null;
                    has_distance = true;
                } else return null;
            }
        }
        if (v.isDelim('/') and !v.isKeyword("auto")) read.anchor = v.anyPosition() orelse return null;
        return if (v.isEnd()) read else null;
    }

    fn offsetPosition(v: *Values) ?style.Offset.Start {
        if (v.isKeyword("normal")) return .normal;
        if (v.isKeyword("auto")) return .auto;
        return .{ .at = v.anyPosition() orelse return null };
    }

    /// Whether a value of `offset-path` comes next.
    fn isAtOffsetPath(v: *Values) bool {
        const token = v.peek() orelse return false;
        const names: []const []const u8 = switch (token.tag) {
            .url => return true,
            .ident => &.{ "none", "border-box", "padding-box", "content-box", "fill-box", "stroke-box", "view-box" },
            else => &offset_lines,
        };
        for (names) |name| if (tokenizer.eqlKeyword(v.textOf(token), name)) return true;
        return false;
    }

    /// The functions that name an offset path.
    const offset_lines = [_][]const u8{ "ray(", "url(", "inset(", "xywh(", "rect(", "circle(", "ellipse(", "polygon(", "path(", "shape(" };

    /// Whether an angle or a keyword of `offset-rotate` comes next.
    fn isAtRotation(v: *Values) bool {
        const start = v.index;
        defer v.index = start;
        return v.isKeyword("auto") or v.isKeyword("reverse") or v.turn() != null;
    }

    /// An angle with a unit. A bare 0 is a distance.
    fn turn(v: *Values) ?f32 {
        const token = v.peek() orelse return null;
        return if (token.tag == .number) null else v.angle();
    }

    /// A value of `offset-path` but `none`: `ray()`, a basic shape or a
    /// `url()`, or a box, or one of the first and a box in either order
    /// (motion-1 §offset-path-property).
    fn offsetPath(v: *Values) ?*const style.Offset.Path {
        const before = v.shapeBox();
        var path: style.Offset.Path = .{ .line = .edge };
        if (before == null or v.isAtOffsetPath()) path.line = v.offsetLine() orelse return null;
        const after: ?style.shape.Box = if (before == null) v.shapeBox() else null;
        const box: ?style.shape.Box = before orelse after;
        path.box = box orelse .border_box;
        // These two are no `<coord-box>`.
        if (path.box == .margin_box or path.box == .half_border_box) return null;
        return v.builder.keepOne(style.Offset.Path, path);
    }

    fn offsetLine(v: *Values) ?style.Offset.Path.Line {
        const token = v.peek() orelse return null;
        const name = v.textOf(token);
        if (token.tag == .function and tokenizer.eqlKeyword(name, "ray(")) {
            v.index += 1;
            return .{ .ray = v.ray() orelse return null };
        }
        if (token.tag == .url or (token.tag == .function and tokenizer.eqlKeyword(name, "url("))) {
            _ = v.image() orelse return null;
            // No element that a view holds is a shape of SVG, and one that is
            // none stands for this path (motion-1 §offset-path-property).
            return .{ .path = .{ .commands = &.{.{ .move = .top_left }} } };
        }
        const shape = v.basicShape(.no_path_rule) orelse return null;
        const is_path = token.tag == .function and tokenizer.eqlKeyword(name, "path(");
        return if (is_path) .{ .path = shape.path } else .{ .shape = shape };
    }

    /// What `ray()` holds: an angle, a size, `contain` and a place, each at
    /// most once, in any order.
    fn ray(v: *Values) ?style.Offset.Ray {
        var angle_read: ?f32 = null;
        var size: ?style.Offset.Ray.Size = null;
        var is_contained = false;
        var at: ?style.paint.AnyPosition = null;
        while (!v.isClose()) {
            // A bare 0 is no angle here.
            if (angle_read == null and !v.isAt(.number)) if (v.angle()) |found| {
                angle_read = found;
                continue;
            };
            if (!is_contained and v.isKeyword("contain")) {
                is_contained = true;
            } else if (at == null and v.isKeyword("at")) {
                at = v.anyPosition() orelse return null;
            } else if (size == null) {
                size = v.keyword(style.Offset.Ray.Size, &.{
                    .{ "closest-side", .closest_side },       .{ "closest-corner", .closest_corner }, .{ "farthest-side", .farthest_side },
                    .{ "farthest-corner", .farthest_corner }, .{ "sides", .sides },
                }) orelse return null;
            } else return null;
        }
        return .{ .angle = angle_read orelse return null, .size = size orelse .closest_side, .is_contained = is_contained, .at = at };
    }

    /// A value of `offset-rotate`: `auto` or `reverse`, with an angle or
    /// not, or an angle alone (css-motion-1 §offset-rotate-property).
    fn offsetRotate(v: *Values) ?style.Offset.Rotation {
        var result: style.Offset.Rotation = .{ .follows = .fixed };
        var has_follows = false;
        var has_angle = false;
        while (true) {
            if (!has_angle) if (v.turn()) |degrees| {
                result.angle = degrees;
                has_angle = true;
                continue;
            };
            if (has_follows) break;
            result.follows = v.maybeKeyword(style.Offset.Rotation.Follows, &.{ .{ "auto", .auto }, .{ "reverse", .reverse } }) orelse break;
            has_follows = true;
        }
        if (!has_angle and !has_follows) return null;
        return result;
    }

    /// A radius of a circle or an ellipse of a shape.
    fn shapeRadius(v: *Values, comptime Length: type) ?style.shape.RadiusOf(Length) {
        if (v.isKeyword("closest-side")) return .closest_side;
        if (v.isKeyword("farthest-side")) return .farthest_side;
        if (v.isKeyword("closest-corner")) return .closest_corner;
        if (v.isKeyword("farthest-corner")) return .farthest_corner;
        if (Length == style.Distance) return .{ .length = v.padding() orelse return null };
        return .{ .length = v.cornerLength() orelse return null };
    }

    const BackgroundParts = struct {
        color: Color = .transparent,
        images: []const style.paint.Image = &.{},
        sizes: []const style.paint.LayerSize = &.{},
        positions: []const style.paint.AnyPosition = &.{},
        repeats: []const Repeats = &.{},
        clips: []const style.paint.BoxEdge = &.{},
        origins: []const style.paint.BoxEdge = &.{},
        attachments: []const style.paint.Attachment = &.{},
    };

    /// A value of the `background` shorthand, its lists kept: layers apart
    /// by commas, each an image, a place with a size after a slash, a
    /// tiling and up to two boxes, in any order, and a color in the last,
    /// as css-backgrounds-3 §background reads them. One box is the origin
    /// and the clip both, and two are the origin and then the clip. The
    /// lists are empty where every layer is `none` or a color alone.
    fn backgroundShorthand(v: *Values) ?BackgroundParts {
        const most = 16;
        var images_read: [most]style.paint.Image = undefined;
        var sizes: [most]style.paint.LayerSize = undefined;
        var positions: [most]style.paint.AnyPosition = undefined;
        var repeat_list: [most]Repeats = undefined;
        var clips: [most]style.paint.BoxEdge = undefined;
        var origins: [most]style.paint.BoxEdge = undefined;
        var attachments: [most]style.paint.Attachment = undefined;
        if (v.isEnd()) return null;
        var len: usize = 0;
        // Whether a layer says more than `none` and a color. The shorthand
        // sets no layers where none does.
        var has_layers = false;
        var final: ?Color = null;
        while (true) {
            var layer_image: ?style.paint.Image = null;
            var size: style.paint.LayerSize = .auto;
            var place: ?style.paint.AnyPosition = null;
            var tiling: ?Repeats = null;
            var boxes: [2]style.paint.BoxEdge = undefined;
            var box_count: usize = 0;
            var attached: ?style.paint.Attachment = null;
            var is_text_clip = false;
            var is_area_clip = false;
            var has_part = false;
            while (!v.isEnd() and !v.isAtComma()) {
                if (v.isAtKeyword("none")) {
                    if (layer_image != null) return null;
                    layer_image = v.borderSource();
                    continue;
                }
                const token = v.peek().?;
                if ((token.tag == .function and isImageFunction(v.textOf(token))) or token.tag == .url) {
                    if (layer_image != null) return null;
                    layer_image = v.image() orelse return null;
                } else if (v.isAtPositionPart()) {
                    if (place != null) return null;
                    place = v.layerPosition() orelse return null;
                    if (v.isDelim('/')) size = v.layerSize() orelse return null;
                } else if (v.isAtRepeat()) {
                    if (tiling != null) return null;
                    tiling = v.repeats() orelse return null;
                } else if (v.boxEdge()) |edge| {
                    if (box_count == boxes.len) return null;
                    boxes[box_count] = edge;
                    box_count += 1;
                } else if (v.maybeKeyword(style.paint.Attachment, &attachment_keywords)) |named| {
                    if (attached != null) return null;
                    attached = named;
                } else if (v.isKeyword("text")) {
                    // css-backgrounds-4 §background: `text` is a clip alone.
                    if (is_text_clip) return null;
                    is_text_clip = true;
                } else if (v.isKeyword("border-area")) {
                    // And so is `border-area`, beside `text` or without.
                    if (is_area_clip) return null;
                    is_area_clip = true;
                } else {
                    // The color goes anywhere in the last layer, once.
                    if (final != null) return null;
                    final = v.color() orelse return null;
                    continue;
                }
                has_part = true;
            }
            // A layer with no image is `none`, which keeps the rest for an
            // image that a longhand gives it.
            if (len == most) return null;
            has_layers = has_layers or has_part;
            images_read[len] = layer_image orelse .none;
            sizes[len] = size;
            positions[len] = place orelse .top_left;
            repeat_list[len] = tiling orelse .{};
            origins[len] = if (box_count > 0) boxes[0] else if (is_area_clip) .border_box else .padding_box;
            clips[len] = if (is_area_clip) (if (is_text_clip) .border_area_text else .border_area) else if (is_text_clip) .text else if (box_count > 1) boxes[1] else if (box_count > 0) boxes[0] else .border_box;
            attachments[len] = attached orelse .scroll;
            len += 1;
            if (v.isEnd()) break;
            if (final != null or !v.isDelim(',')) return null;
        }
        if (!has_layers) len = 0;
        const b = v.builder;
        return .{
            .color = final orelse .transparent,
            .images = b.keep(style.paint.Image, images_read[0..len]) orelse return null,
            .sizes = b.keep(style.paint.LayerSize, sizes[0..len]) orelse return null,
            .positions = b.keep(style.paint.AnyPosition, positions[0..len]) orelse return null,
            .repeats = b.keep(Repeats, repeat_list[0..len]) orelse return null,
            .clips = b.keep(style.paint.BoxEdge, clips[0..len]) orelse return null,
            .origins = b.keep(style.paint.BoxEdge, origins[0..len]) orelse return null,
            .attachments = b.keep(style.paint.Attachment, attachments[0..len]) orelse return null,
        };
    }

    fn isAtComma(v: *Values) bool {
        const token = v.peek() orelse return false;
        return token.tag == .comma or (token.tag == .delim and v.textOf(token)[0] == ',');
    }

    fn isAtRepeat(v: *Values) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .ident) return false;
        for ([_][]const u8{ "repeat", "repeat-x", "repeat-y", "no-repeat", "space", "round" }) |word| {
            if (tokenizer.eqlKeyword(v.textOf(token), word)) return true;
        }
        return false;
    }

    /// The arguments of `drop-shadow()` up to its closing parenthesis: two
    /// offsets and a blur, and a color before or after them, which is the
    /// class's `currentcolor` when it gives none (filter-effects-1
    /// §funcdef-filter-drop-shadow).
    fn dropShadow(v: *Values) ?style.DropShadow {
        var cast: style.DropShadow = .{};
        var tint: ?Color = null;
        if (!v.isAtDistance()) tint = v.color() orelse return null;
        cast.offset.x = v.signedLength() orelse return null;
        cast.offset.y = v.signedLength() orelse return null;
        if (v.isAtDistance()) cast.blur = v.length() orelse return null;
        if (tint == null and !v.isAtDelimOrClose()) tint = v.color() orelse return null;
        if (!v.isClose()) return null;
        cast.color = tint orelse (v.current orelse {
            v.context = true;
            return null;
        });
        return cast;
    }

    /// A value of `background` or `background-image` that zui draws:
    /// `none`, one color, or one `linear-gradient()`, and nothing after it.
    fn background(v: *Values) ?Layer {
        const token = v.next() orelse return null;
        const source = v.textOf(token);
        const layer: Layer = if (token.tag == .ident and tokenizer.eqlKeyword(source, "none"))
            .none
        else if (token.tag == .function and tokenizer.eqlKeyword(source, "linear-gradient("))
            .{ .gradient = v.linearGradient() orelse return null }
        else
            .{ .color = v.colorOf(token) orelse return null };
        return if (v.isEnd()) layer else null;
    }

    /// The arguments of `linear-gradient()` when zui draws them: an angle or
    /// a side to go to, then two colors, each placed at most at its own end
    /// of the line. A corner, a third stop, a hint between the stops, and a
    /// space to mix the colors in read as null.
    fn linearGradient(v: *Values) ?style.Gradient {
        var direction: f32 = 180;
        if (v.angle()) |degrees| {
            direction = degrees;
            if (!v.isDelim(',')) return null;
        } else if (v.isKeyword("to")) {
            direction = v.keyword(f32, &.{ .{ "top", 0 }, .{ "right", 90 }, .{ "bottom", 180 }, .{ "left", 270 } }) orelse return null;
            if (!v.isDelim(',')) return null;
        }
        const from = v.stop(0) orelse return null;
        if (!v.isDelim(',')) return null;
        const to = v.stop(100) orelse return null;
        const close = v.next() orelse return null;
        if (close.tag != .r_paren) return null;
        return .{ .angle = direction, .from = from, .to = to };
    }

    /// An angle in degrees, in any unit of §angles, as a math function, or
    /// as a bare 0, which css-images-3 lets a gradient write. Reads nothing
    /// when the next token is none of these.
    fn angle(v: *Values) ?f32 {
        const token = v.peek() orelse return null;
        if (token.tag == .number and tokenizer.numberValue(v.textOf(token)) == 0) {
            v.index += 1;
            return 0;
        }
        const start = v.index;
        v.index += 1;
        const numeric = v.numericOf(.angle, null) orelse {
            v.index = start;
            return null;
        };
        return @floatCast(numeric.value);
    }

    /// A color stop at `end` percent along the line: a color, and at most
    /// that position.
    fn stop(v: *Values, end: f64) ?Color {
        const found = v.color() orelse return null;
        const token = v.peek() orelse return found;
        if (token.tag != .percentage) return found;
        if (tokenizer.numberValue(v.textOf(token)) != end) return null;
        v.index += 1;
        return found;
    }

    /// A value of `box-shadow`: `none`, or a list of shadows apart by
    /// commas, each of two to four lengths, a color and the keyword
    /// `inset`, in any order with the lengths together (css-backgrounds-3
    /// §box-shadow). A shadow with no color takes `currentcolor`, which is
    /// the class's own color, and waits for context when the class sets
    /// none.
    fn shadow(v: *Values) ?Shadowed {
        if (v.isKeyword("none")) return if (v.isEnd()) .none else null;
        var read: [16]style.Shadow = undefined;
        var len: usize = 0;
        while (true) {
            if (len == read.len) return null;
            read[len] = v.oneShadow() orelse return null;
            len += 1;
            if (v.isEnd()) break;
            if (!v.isDelim(',')) return null;
        }
        return .{ .shadows = .{ .first = read[0], .more = v.builder.keep(style.Shadow, read[1..len]) orelse return null } };
    }

    /// One shadow of a `box-shadow` list, up to the comma after it or the
    /// end.
    fn oneShadow(v: *Values) ?style.Shadow {
        var measures: [4]f32 = undefined;
        var count: usize = 0;
        var found_color: ?Color = null;
        var inset = false;
        // Whether a color or `inset` came after the lengths, which no
        // length may follow.
        var is_closed = false;
        while (v.peek()) |token| {
            if (token.tag == .comma) break;
            v.index += 1;
            if (v.signedLengthOf(token)) |measure| {
                if (count == measures.len or is_closed) return null;
                // A blur below 0 that a function gives is 0 (css-values-4
                // §calc-range).
                measures[count] = if (count == 2 and token.tag == .function) @max(measure, 0) else measure;
                count += 1;
            } else if (token.tag == .ident and tokenizer.eqlKeyword(v.textOf(token), "inset")) {
                if (inset) return null;
                inset = true;
                is_closed = count != 0;
            } else {
                if (found_color != null) return null;
                found_color = v.colorOf(token) orelse return null;
                is_closed = count != 0;
            }
        }
        if (count < 2) return null;
        const blur = if (count > 2) measures[2] else 0;
        if (blur < 0) return null;
        const shadow_color = found_color orelse (v.current orelse {
            v.context = true;
            return null;
        });
        return .{
            .offset = .{ .x = measures[0], .y = measures[1] },
            .blur = @floatCast(blur),
            .spread = @floatCast(if (count > 3) measures[3] else 0),
            .color = shadow_color,
            .inset = inset,
        };
    }

    /// One shadow of a `text-shadow` list, up to the comma after it or the
    /// end: two offsets and a blur radius that is not negative, and a color
    /// before or after them. A shadow with no color, or with
    /// `currentcolor`, keeps none, so that it takes the color of the text
    /// it shadows, which CSS computes `currentcolor` to where it uses it
    /// (css-color-4 §currentcolor-color).
    fn textShadow(v: *Values) ?TextShadow {
        var measures: [3]f32 = undefined;
        var count: usize = 0;
        var tint: ?Color = null;
        var has_color = false;
        // Whether a color came after the lengths, which no length may
        // follow.
        var is_closed = false;
        while (v.peek()) |token| {
            if (token.tag == .comma) break;
            v.index += 1;
            if (token.tag == .ident and tokenizer.eqlKeyword(v.textOf(token), "currentcolor")) {
                if (has_color) return null;
                has_color = true;
                is_closed = count != 0;
            } else if (v.signedLengthOf(token)) |measure| {
                if (count == measures.len or is_closed) return null;
                // As the blur of a `box-shadow`.
                measures[count] = if (count == 2 and token.tag == .function) @max(measure, 0) else measure;
                count += 1;
            } else {
                if (has_color) return null;
                tint = v.colorOf(token) orelse return null;
                has_color = true;
                is_closed = count != 0;
            }
        }
        if (count < 2) return null;
        const blur = if (count > 2) measures[2] else 0;
        if (blur < 0) return null;
        return .{ .offset = .{ .x = measures[0], .y = measures[1] }, .blur = blur, .color = tint };
    }

    /// A value of `display` zui lays out: one keyword, or the two of
    /// css-display-3 §the-display-properties, an outer display of `block`
    /// or `inline` and an inner one, in either order, or a list item as
    /// `listItem` reads it. `run-in` reads as null.
    fn display(v: *Values) ?Display {
        if (v.isListItem()) return listItem(v);
        const outer = v.next() orelse return null;
        if (outer.tag != .ident) return null;
        const first = keywordEnum(DisplayKeyword, v.textOf(outer)) orelse {
            if (!v.isEnd()) return null;
            // The last two are those of the Compatibility Standard §3.4.5.
            const legacy = [_]struct { []const u8, Display }{
                .{ "-webkit-box", .webkit_box }, .{ "-webkit-inline-box", .webkit_inline_box },
                .{ "-webkit-flex", .flex },      .{ "-webkit-inline-flex", .inline_flex },
            };
            for (legacy) |pair| if (tokenizer.eqlKeyword(v.textOf(outer), pair[0])) return pair[1];
            return null;
        };
        if (v.isEnd()) return switch (first) {
            .list_item => unreachable,
            .flex => .flex,
            .block => .block,
            .flow_root => .flow_root,
            .grid => .grid,
            .grid_lanes => .grid_lanes,
            .contents => .contents,
            .none => .none,
            .flow => .block,
            .math => .@"inline",
            inline .@"inline", .inline_block, .inline_flex, .inline_grid, .inline_grid_lanes, .table, .inline_table, .ruby, .ruby_base, .ruby_text, .ruby_base_container, .ruby_text_container, .table_row_group, .table_header_group, .table_footer_group, .table_row, .table_column_group, .table_column, .table_cell, .table_caption => |tag| @field(Display, @tagName(tag)),
        };
        const inner = v.next() orelse return null;
        if (inner.tag != .ident) return null;
        const second = keywordEnum(DisplayKeyword, v.textOf(inner)) orelse return null;
        if (first == .@"inline" or second == .@"inline") {
            const inside = if (first == .@"inline") second else first;
            return switch (inside) {
                .flow, .math => .@"inline",
                .flow_root => .inline_block,
                .flex => .inline_flex,
                .grid => .inline_grid,
                .grid_lanes => .inline_grid_lanes,
                .table => .inline_table,
                .ruby => .ruby,
                else => null,
            };
        }
        const inside = if (first == .block) second else if (second == .block) first else return null;
        return switch (inside) {
            .flex => .flex,
            .flow, .math => .block,
            .flow_root => .flow_root,
            .grid => .grid,
            .grid_lanes => .grid_lanes,
            .table => .table,
            else => null,
        };
    }

    /// Whether a value of `display` names `list-item` among its keywords.
    fn isListItem(v: *const Values) bool {
        var copy = v.*;
        while (copy.next()) |token| {
            if (token.tag == .ident and keywordEnum(DisplayKeyword, copy.textOf(token)) == .list_item) return true;
        }
        return false;
    }

    /// Reads a value of `display` that names `list-item`: with it, at most
    /// one outer display of `block` or `inline` and one inner display of
    /// `flow` or `flow-root`, in any order (css-display-3 §2.3).
    fn listItem(v: *Values) ?Display {
        var has_item = false;
        var outer: ?DisplayKeyword = null;
        var inner: ?DisplayKeyword = null;
        while (v.next()) |token| {
            if (token.tag != .ident) return null;
            const word = keywordEnum(DisplayKeyword, v.textOf(token)) orelse return null;
            switch (word) {
                .list_item => {
                    if (has_item) return null;
                    has_item = true;
                },
                .block, .@"inline" => {
                    if (outer != null) return null;
                    outer = word;
                },
                .flow, .flow_root => {
                    if (inner != null) return null;
                    inner = word;
                },
                else => return null,
            }
        }
        if (!has_item) return null;
        const is_root = inner == .flow_root;
        if (outer == .@"inline") return if (is_root) .inline_block_list_item else .inline_list_item;
        return if (is_root) .flow_root_list_item else .list_item;
    }

    const DisplayKeyword = enum {
        list_item,
        flex,
        block,
        flow,
        flow_root,
        grid,
        grid_lanes,
        contents,
        none,
        @"inline",
        inline_block,
        inline_flex,
        inline_grid,
        inline_grid_lanes,
        table,
        inline_table,
        ruby,
        ruby_base,
        ruby_text,
        ruby_base_container,
        ruby_text_container,
        table_row_group,
        table_header_group,
        table_footer_group,
        table_row,
        table_column_group,
        table_column,
        table_cell,
        table_caption,
        /// On an element that is none of MathML's, `flow` (mathml-core
        /// §2.1).
        math,
    };

    /// A value of `border-spacing`: one length for both directions, or the
    /// horizontal and then the vertical.
    fn borderSpacing(v: *Values) ?style.BorderSpacing {
        const horizontal = v.length() orelse return null;
        if (v.isEnd()) return .all(horizontal);
        const vertical = v.length() orelse return null;
        return .{ .horizontal = horizontal, .vertical = vertical };
    }

    fn flexDirection(v: *Values) ?FlexDirection {
        return v.keyword(FlexDirection, &.{
            .{ "row", .{ .direction = .row, .reverse = false } },
            .{ "row-reverse", .{ .direction = .row, .reverse = true } },
            .{ "column", .{ .direction = .column, .reverse = false } },
            .{ "column-reverse", .{ .direction = .column, .reverse = true } },
        });
    }

    /// A value of `flex-wrap`, whose `balance` stands before or after `wrap` or
    /// `wrap-reverse`, or alone for the first (css-flexbox-2 §5.2).
    fn flexWrap(v: *Values) ?style.FlexWrap {
        const keywords = [_]struct { []const u8, style.FlexWrap }{ .{ "nowrap", .nowrap }, .{ "wrap", .wrap }, .{ "wrap-reverse", .wrap_reverse }, .{ "balance", .balance } };
        const first = v.keyword(style.FlexWrap, &keywords) orelse return null;
        if (first == .nowrap) return first;
        const second = v.maybeKeyword(style.FlexWrap, &keywords) orelse return first;
        if (second == .nowrap or first.isBalanced() == second.isBalanced()) return null;
        return if (first.isReversed() or second.isReversed()) .balance_reverse else .balance;
    }

    /// An integer, or a math function that rounds to one. One past the range
    /// of an `i32` is the end of the range nearest to it (css-values-4 §5.1).
    fn integer(v: *Values) ?i32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(.{ .numbers = true, .integer = true }, null) orelse return null;
        return std.math.lossyCast(i32, numeric.value);
    }

    /// An integer from 1 on, which a math function under it comes to
    /// (css-values-4 §calc-range).
    fn positiveInteger(v: *Values) ?i32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(.{ .numbers = true, .integer = true, .min = 1 }, null) orelse return null;
        return std.math.lossyCast(i32, numeric.value);
    }

    /// A value of `flex-basis`: `auto`, `content`, or a length or a
    /// percentage that is not negative.
    fn flexBasis(v: *Values) ?style.Mixed(style.Basis) {
        if (v.isKeyword("auto")) return .{ .length = .auto };
        if (v.isKeyword("content")) return .{ .length = .content };
        if (v.isKeyword("min-content")) return .{ .length = .min_content };
        if (v.isKeyword("max-content")) return .{ .length = .max_content };
        if (v.isKeyword("fit-content")) return .{ .length = .fit_content };
        const token = v.peek() orelse return null;
        if (token.tag == .function and css_anchor.holdsFunction(v.all()[v.index..v.end], v.sheet.source)) return null;
        if (v.opens("calc-size(")) {
            v.index += 1;
            const size = v.calcSize() orelse return null;
            return size.basis();
        }
        return v.resolvedSize(style.Basis);
    }

    /// A flex factor, held where the sum of the factors of a line and the
    /// product of a factor and a size stay finite, so that an infinite one
    /// takes all of the space.
    fn flexFactor(v: *Values) ?f32 {
        return @min(v.number() orelse return null, 1e20);
    }

    /// A value of the `flex` shorthand, with what it leaves out as
    /// css-flexbox-1 §flex-common gives it: a factor left out is 1 and a
    /// basis left out is 0. That is 0%, as every browser has it, which in a
    /// column of no definite height is the content. A bare zero after the
    /// factors is the basis.
    fn flex(v: *Values) ?struct { grow: f32, shrink: f32, basis: style.Mixed(style.Basis) } {
        if (v.isKeyword("none")) return if (v.isEnd()) .{ .grow = 0, .shrink = 0, .basis = .{ .length = .auto } } else null;
        var grow: ?f32 = null;
        var shrink: ?f32 = null;
        var found_basis: ?style.Mixed(style.Basis) = null;
        // Whether the token before was the grow factor, which a shrink
        // factor must follow.
        var after_grow = false;
        while (!v.isEnd()) {
            if (grow == null or after_grow) {
                const start = v.index;
                if (v.flexFactor()) |factor| {
                    if (after_grow) shrink = factor else grow = factor;
                    after_grow = !after_grow;
                    continue;
                }
                v.index = start;
            }
            if (found_basis != null) return null;
            found_basis = v.flexBasis() orelse return null;
            after_grow = false;
        }
        if (grow == null and found_basis == null) return null;
        return .{ .grow = grow orelse 1, .shrink = shrink orelse 1, .basis = found_basis orelse .{ .length = .{ .percent = 0 } } };
    }

    /// A gap: `normal`, which is none, a keyword of `<line-width>` (css-gaps-1
    /// §2.1), or a length or a percentage that is not negative, or a
    /// calculation of both, which layout clamps. A gap written as zero is the
    /// negative zero, by which `style.columns.isNormal` tells it from `normal`.
    fn gapLength(v: *Values) ?style.paint.AnyDistance {
        if (v.isKeyword("normal")) return .{};
        if (v.lineKeyword()) |width| return .pixels(width);
        const start = v.index;
        const gap = v.signedDistance(.non_negative) orelse {
            v.index = start;
            const found = v.calculation() orelse return null;
            return .{ .distance = found.standIn(), .calculation = found };
        };
        return .{ .distance = if (gap.isNothing()) .{ .px = -0.0 } else gap };
    }

    /// One value of CSS Box Alignment: a keyword, `first baseline`, `last
    /// baseline`, or a position after `safe` or `unsafe`.
    fn alignment(v: *Values) ?Alignment {
        if (v.isKeyword("first")) return if (v.isKeyword("baseline")) .{ .keyword = .baseline } else null;
        if (v.isKeyword("last")) return if (v.isKeyword("baseline")) .{ .keyword = .last_baseline } else null;
        const is_safe = v.isKeyword("safe");
        const is_unsafe = !is_safe and v.isKeyword("unsafe");
        const token = v.next() orelse return null;
        if (token.tag != .ident) return null;
        const word = v.textOf(token);
        const found = keywordEnum(AlignKeyword, word) orelse
            // `flex-start` is the older name of it (css-align-3 §4.1).
            if (tokenizer.eqlKeyword(word, "flow-start")) AlignKeyword.flex_start else if (tokenizer.eqlKeyword(word, "flow-end")) AlignKeyword.flex_end else return null;
        return switch (found) {
            .start, .end, .center, .anchor_center, .flex_start, .flex_end, .self_start, .self_end, .left, .right => .{ .keyword = found, .overflow = if (is_safe) .safe else if (is_unsafe) .unsafe else .auto },
            .auto, .normal, .stretch, .baseline, .last_baseline, .space_between, .space_around, .space_evenly => if (is_safe or is_unsafe) null else .{ .keyword = found },
        };
    }

    /// The value of `justify-items`: an alignment, or `legacy` before or after
    /// a side or `center`, or alone (css-align-3 §justify-items-property).
    fn alignmentOfItems(v: *Values) ?JustifyItems {
        const is_legacy = v.isKeyword("legacy");
        if (is_legacy and v.isEnd()) return .{ .is_legacy = true };
        const found = v.alignment() orelse return null;
        const items: JustifyItems = .{ .alignment = justifyItems(found) orelse return null, .is_legacy = is_legacy or v.isKeyword("legacy") };
        if (!items.is_legacy) return items;
        return switch (found.keyword) {
            .left, .right, .center => if (found.overflow == .auto) items else null,
            else => null,
        };
    }

    /// The alignment of one box, whose `normal` takes an overflow position too
    /// (css-align-3 §6.1).
    fn selfAlignment(v: *Values) ?Alignment {
        const start = v.index;
        const is_safe = v.isKeyword("safe");
        if ((is_safe or v.isKeyword("unsafe")) and v.isKeyword("normal")) return .{ .keyword = .normal, .overflow = if (is_safe) .safe else .unsafe };
        v.index = start;
        return v.alignment();
    }

    /// A margin: `auto`, or a length or a percentage of either sign, or a
    /// calculation of both.
    fn margin(v: *Values) ?style.Mixed(style.Length) {
        if (v.anchored(.size)) |found| return .calculatedSide(found orelse return null);
        return v.sideLength();
    }

    /// A side of a margin or an inset that takes nothing from an anchor.
    fn sideLength(v: *Values) ?style.Mixed(style.Length) {
        if (v.isKeyword("auto")) return .{ .length = .auto };
        if (v.calculation()) |found| return .calculatedSide(found);
        return v.mixed(style.Length, .any);
    }

    /// An inset: `auto`, or a length or a percentage of either sign, or a
    /// calculation of both.
    fn insetLength(v: *Values) ?style.Mixed(style.Length) {
        if (v.anchored(.inset)) |found| return .calculatedSide(found orelse return null);
        return v.sideLength();
    }

    /// 1 to 4 margins, spread over the four sides as `lengths` spreads them.
    fn margins(v: *Values) ?[4]style.Mixed(style.Length) {
        var found: [4]style.Mixed(style.Length) = undefined;
        var len: usize = 0;
        while (len < 4 and !v.isEnd()) : (len += 1) found[len] = v.margin() orelse return null;
        return switch (len) {
            0 => null,
            1 => @splat(found[0]),
            2 => .{ found[0], found[1], found[0], found[1] },
            3 => .{ found[0], found[1], found[2], found[1] },
            else => found,
        };
    }

    /// The limit that a `calc-size()` gives, which the next token opens.
    /// The basis of a maximum is no `auto`.
    fn calcLimit(v: *Values, is_minimum: bool) ?style.Mixed(style.Length) {
        v.index += 1;
        const size = v.calcSize() orelse return null;
        const read = size.resolved(v.builder) orelse return null;
        return .{
            .length = switch (read.length) {
                .fit => if (is_minimum) .auto else return null,
                .fixed => |px| .{ .fixed = px },
                .percent => |share| .{ .percent = share },
                .min_content => .min_content,
                .max_content => .max_content,
                .fit_content => |limit| if (std.math.isInf(limit.px)) .fit_content else return null,
                .grow => unreachable,
            },
            .offset = read.offset,
            .calculation = read.calculation,
        };
    }

    /// A minimum, whose `auto` is the automatic minimum, or a maximum,
    /// whose `none` is no maximum, as a length or a percentage that is not
    /// negative, a calculation of both, or a size of content
    /// (css-sizing-3 §3.2). `fit-content()` with a limit reads as null.
    fn sizeLength(v: *Values, bound: enum { minimum, maximum }) ?style.Mixed(style.Length) {
        if (v.isKeyword(if (bound == .minimum) "auto" else "none")) return .{ .length = .auto };
        if (v.opens("calc-size(")) return v.calcLimit(bound == .minimum);
        if (v.isKeyword("min-content")) return .{ .length = .min_content };
        if (v.isKeyword("max-content")) return .{ .length = .max_content };
        if (v.isKeyword("fit-content")) return .{ .length = .fit_content };
        return v.resolvedSize(style.Length);
    }

    /// A value of `aspect-ratio` as width over height, 0 for `auto`, and
    /// whether `auto` came with a ratio. A ratio of a zero or an infinity
    /// is `auto` (css-sizing-4 §aspect-ratio).
    fn aspectRatio(v: *Values) ?struct { ratio: f32, is_auto: bool } {
        var ratio: f32 = 0;
        var parts: u2 = 0;
        var has_ratio = false;
        var is_auto = false;
        while (!v.isEnd()) : (parts += 1) {
            if (parts == 2) return null;
            if (v.isKeyword("auto")) {
                is_auto = true;
                continue;
            }
            if (has_ratio) return null;
            const width = v.number() orelse return null;
            const height: f32 = if (v.isDelim('/')) v.number() orelse return null else 1;
            ratio = if (width == 0 or height == 0 or std.math.isInf(width) or std.math.isInf(height)) 0 else width / height;
            has_ratio = true;
        }
        return if (parts == 0) null else .{ .ratio = ratio, .is_auto = is_auto };
    }

    /// A value of `contain-intrinsic-width`: a length, or null in it for
    /// `none`, after an `auto` that adds the size remembered from when the
    /// content was not skipped (css-sizing-4 §5), which zui never skips.
    fn containIntrinsic(v: *Values) ??f32 {
        _ = v.isKeyword("auto");
        if (v.isKeyword("none")) return @as(?f32, null);
        const extent = v.length() orelse return null;
        return if (extent < 0) null else extent;
    }

    fn overflow(v: *Values) ?Overflow {
        return v.keyword(Overflow, &.{
            .{ "visible", .visible }, .{ "hidden", .hidden }, .{ "clip", .clip },
            .{ "scroll", .scroll },   .{ "auto", .auto },     .{ "overlay", .auto },
        });
    }

    fn isAt(v: *Values, tag: Token.Tag) bool {
        const token = v.peek() orelse return false;
        return token.tag == tag;
    }

    /// A `<custom-ident>` as a grid line names one, decoded: an identifier
    /// that is not `span` nor `auto`, nor a CSS-wide keyword.
    fn customIdent(v: *Values) ?[]const u8 {
        const token = v.peek() orelse return null;
        if (token.tag != .ident) return null;
        const raw = v.textOf(token);
        if (tokenizer.isReserved(raw) or tokenizer.eqlKeyword(raw, "span") or tokenizer.eqlKeyword(raw, "auto")) return null;
        v.index += 1;
        if (std.mem.findScalar(u8, raw, '\\') == null) return raw;
        var buffer: [256]u8 = undefined;
        if (raw.len > buffer.len / 4) return null;
        return v.builder.keep(u8, buffer[0..decode(raw, &buffer)]);
    }

    /// The names of one line, `[a b]`, kept.
    fn lineNames(v: *Values) ?[]const []const u8 {
        const open = v.next() orelse return null;
        if (open.tag != .l_bracket) return null;
        var names: [max_parts][]const u8 = undefined;
        var len: usize = 0;
        while (!v.isAt(.r_bracket)) : (len += 1) {
            if (len == max_parts) return null;
            names[len] = v.customIdent() orelse return null;
        }
        v.index += 1;
        return v.builder.keep([]const u8, names[0..len]);
    }

    /// One bound of a track's size. A `fr` only where `flexible`.
    fn breadth(v: *Values, flexible: bool) ?grid.Breadth {
        if (v.isKeyword("auto")) return .auto;
        if (v.isKeyword("min-content")) return .min_content;
        if (v.isKeyword("max-content")) return .max_content;
        if (v.calculation()) |found| return .{ .mixed = .{ .percent = 0, .px = 0, .calculation = found } };
        _ = v.next() orelse return null;
        if (flexible) {
            if (v.numericOf(css_values.Accepts.flex.nonNegative(), null)) |factor| return .{ .fr = @floatCast(factor.value) };
        }
        // A calculation of a length and a percentage resolves against the
        // container's content box once it is known (css-grid-2 §7.2.1).
        if (v.calcSum()) |sum| return .{ .mixed = .{ .percent = @floatCast(sum.fraction), .px = @floatCast(sum.length) } };
        const numeric = v.numericOf(css_values.Accepts.length_percentage.nonNegative(), null) orelse return null;
        if (numeric.unit == .percent) return .{ .percent = @floatCast(numeric.value / 100) };
        return .{ .fixed = @floatCast(numeric.value) };
    }

    /// A `<track-size>` (css-grid-2 §track-sizing).
    fn trackSize(v: *Values) ?grid.TrackSize {
        const token = v.peek() orelse return null;
        if (token.tag == .function) {
            const name = v.textOf(token);
            if (tokenizer.eqlKeyword(name, "minmax(")) {
                v.index += 1;
                const min = v.breadth(false) orelse return null;
                if (!v.isDelim(',')) return null;
                const max = v.breadth(true) orelse return null;
                if (!v.isClose()) return null;
                return .minmax(min, max);
            }
            if (tokenizer.eqlKeyword(name, "fit-content(")) {
                v.index += 1;
                const limit = v.breadth(false) orelse return null;
                if (!v.isClose()) return null;
                return switch (limit) {
                    .fixed => |pixels| .fitContent(.{ .fixed = pixels }),
                    .percent => |part| .fitContent(.{ .percent = part }),
                    .mixed => |sum| .fitContent(.{ .mixed = sum }),
                    else => null,
                };
            }
        }
        return .{ .breadth = v.breadth(true) orelse return null };
    }

    fn isClose(v: *Values) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .r_paren) return false;
        v.index += 1;
        return true;
    }

    /// One part of a track list: the names of a line, a track where it
    /// `takes_tracks`, or `repeat()`, which holds the same and at least one
    /// track. `auto-fit` drops tracks, so only a list with tracks takes it
    /// (css-grid-2 §subgrid-listing).
    fn trackPart(v: *Values, takes: struct { repeat: bool, tracks: bool }) ?grid.TrackPart {
        if (v.isAt(.l_bracket)) return .{ .names = v.lineNames() orelse return null };
        const token = v.peek() orelse return null;
        if (takes.repeat and token.tag == .function and tokenizer.eqlKeyword(v.textOf(token), "repeat(")) {
            v.index += 1;
            const count: grid.Repeat.Count = if (v.isKeyword("auto-fill")) .auto_fill else if (takes.tracks and v.isKeyword("auto-fit")) .auto_fit else count: {
                const times = v.integer() orelse return null;
                if (times < 1) return null;
                break :count .{ .times = @intCast(times) };
            };
            if (!v.isDelim(',')) return null;
            var parts: [max_parts]grid.TrackPart = undefined;
            var len: usize = 0;
            while (!v.isClose()) : (len += 1) {
                if (len == max_parts or v.isEnd()) return null;
                parts[len] = v.trackPart(.{ .repeat = false, .tracks = takes.tracks }) orelse return null;
            }
            if (len == 0 or (takes.tracks and !grid.hasTracks(parts[0..len]))) return null;
            return .{ .repeat = .{ .count = count, .parts = v.builder.keep(grid.TrackPart, parts[0..len]) orelse return null } };
        }
        if (!takes.tracks) return null;
        return .{ .track = v.trackSize() orelse return null };
    }

    /// A value of `grid-template-columns` or `grid-template-rows`, up to a
    /// `/` or the end: `none`, a track list, or, where it takes one,
    /// `subgrid` with the names of its lines, of which one `repeat()` may
    /// fill the lines it spans.
    fn tracks(v: *Values, options: struct { subgrid: bool }) ?Tracks {
        if (v.isKeyword("none")) return .{};
        const is_subgrid = options.subgrid and v.isKeyword("subgrid");
        var parts: [max_parts]grid.TrackPart = undefined;
        var len: usize = 0;
        var has_fill = false;
        while (!v.isEnd() and !v.isAtSlash()) : (len += 1) {
            if (len == max_parts) return null;
            parts[len] = v.trackPart(.{ .repeat = true, .tracks = !is_subgrid }) orelse return null;
            if (parts[len] == .repeat and parts[len].repeat.count != .times) {
                if (has_fill) return null;
                has_fill = true;
            }
            if (is_subgrid) continue;
            // Two lists of names in a row name one line, which CSS writes
            // as one list.
            if (len > 0 and parts[len] == .names and parts[len - 1] == .names) return null;
        }
        if (!is_subgrid and !grid.hasTracks(parts[0..len])) return null;
        if (has_fill and !grid.isFixedAround(parts[0..len])) return null;
        return .{ .parts = v.builder.keep(grid.TrackPart, parts[0..len]) orelse return null, .is_subgrid = is_subgrid };
    }

    fn isAtSlash(v: *Values) bool {
        const token = v.peek() orelse return false;
        return token.tag == .delim and v.textOf(token)[0] == '/';
    }

    /// One row of `grid-template-areas`: a string of at least one cell
    /// (css-grid-2 §grid-template-areas-property), written with no escape.
    fn areaRow(v: *Values) ?[]const u8 {
        const token = v.peek() orelse return null;
        if (token.tag != .string) return null;
        const raw = v.textOf(token);
        if (raw.len < 2 or raw[raw.len - 1] != raw[0] or std.mem.findScalar(u8, raw, '\\') != null) return null;
        const cells = raw[1 .. raw.len - 1];
        if (std.mem.trim(u8, cells, " \t\n\r\x0c").len == 0) return null;
        v.index += 1;
        return cells;
    }

    /// A value of `grid-template-areas`: `none`, or one string for each row.
    fn areas(v: *Values) ?[]const []const u8 {
        if (v.isKeyword("none")) return &.{};
        var rows: [max_parts][]const u8 = undefined;
        var len: usize = 0;
        while (!v.isEnd()) : (len += 1) {
            if (len == max_parts) return null;
            rows[len] = v.areaRow() orelse return null;
        }
        if (len == 0) return null;
        return v.builder.keep([]const u8, rows[0..len]);
    }

    /// A value of `grid-template` (css-grid-2 §explicit-grid-shorthand):
    /// `none`, rows and columns split by `/`, or rows of areas, each with
    /// its size and the names of its lines, and the columns after a `/`.
    fn gridTemplate(v: *Values) ?Template {
        const start = v.index;
        if (v.isKeyword("none")) {
            if (v.isEnd()) return .{};
            v.index = start;
        }
        if (!v.isAt(.string) and !v.isAtAreaNames()) {
            const rows = v.tracks(.{ .subgrid = true }) orelse return null;
            if (!v.isDelim('/')) return null;
            const columns = v.tracks(.{ .subgrid = true }) orelse return null;
            return .{ .rows = rows, .columns = columns };
        }
        v.index = start;
        var parts: [max_parts]grid.TrackPart = undefined;
        var len: usize = 0;
        var rows: [max_parts][]const u8 = undefined;
        var rows_len: usize = 0;
        while (!v.isEnd() and !v.isAtSlash()) {
            if (len + 3 > max_parts or rows_len == max_parts) return null;
            // The names after one row and those before the next name one
            // line.
            if (v.isAt(.l_bracket)) {
                const names = v.lineNames() orelse return null;
                if (len > 0 and parts[len - 1] == .names) {
                    if (!v.isAt(.string)) return null;
                    const before = parts[len - 1].names;
                    var joined: [max_parts][]const u8 = undefined;
                    if (before.len + names.len > max_parts) return null;
                    @memcpy(joined[0..before.len], before);
                    @memcpy(joined[before.len..][0..names.len], names);
                    parts[len - 1] = .{ .names = v.builder.keep([]const u8, joined[0 .. before.len + names.len]) orelse return null };
                } else {
                    parts[len] = .{ .names = names };
                    len += 1;
                }
                continue;
            }
            rows[rows_len] = v.areaRow() orelse return null;
            rows_len += 1;
            const size: grid.TrackSize = if (v.isEnd() or v.isAt(.l_bracket) or v.isAt(.string) or v.isAtSlash()) .auto else v.trackSize() orelse return null;
            parts[len] = .{ .track = size };
            len += 1;
        }
        if (rows_len == 0) return null;
        var columns: Tracks = .{};
        if (v.isDelim('/')) {
            if (v.isAtKeyword("none")) return null;
            columns = v.tracks(.{ .subgrid = false }) orelse return null;
            for (columns.parts) |part| if (part == .repeat and part.repeat.count != .times) return null;
        }
        return .{
            .rows = .{ .parts = v.builder.keep(grid.TrackPart, parts[0..len]) orelse return null },
            .columns = columns,
            .areas = v.builder.keep([]const u8, rows[0..rows_len]) orelse return null,
        };
    }

    /// Whether the value starts with names and then a string, as a row of
    /// areas in `grid-template` does.
    fn isAtAreaNames(v: *Values) bool {
        if (!v.isAt(.l_bracket)) return false;
        const start = v.index;
        defer v.index = start;
        _ = v.lineNames() orelse return false;
        return v.isAt(.string);
    }

    /// One or more track sizes, as `grid-auto-columns` takes them.
    fn trackSizes(v: *Values) ?[]const grid.TrackSize {
        var sizes: [max_parts]grid.TrackSize = undefined;
        var len: usize = 0;
        while (!v.isEnd() and !v.isAtSlash()) : (len += 1) {
            if (len == max_parts) return null;
            sizes[len] = v.trackSize() orelse return null;
        }
        if (len == 0) return null;
        return v.builder.keep(grid.TrackSize, sizes[0..len]);
    }

    /// A value of `grid-auto-flow`: `row` or `column`, and `dense`, in
    /// either order.
    fn autoFlow(v: *Values) ?AutoFlow {
        var flow: AutoFlow = .{};
        var has_axis = false;
        var parts: u2 = 0;
        while (!v.isEnd() and !v.isAtSlash()) : (parts += 1) {
            if (parts == 2) return null;
            if (!flow.is_dense and v.isKeyword("dense")) {
                flow.is_dense = true;
            } else if (!has_axis and v.isKeyword("row")) {
                has_axis = true;
            } else if (!has_axis and v.isKeyword("column")) {
                flow.flow = .column;
                has_axis = true;
            } else return null;
        }
        return if (parts == 0) null else flow;
    }

    /// A value of `grid-lanes-direction`: `normal`, or `row` or `column`
    /// with the parts it reverses after it (css-grid-3
    /// §grid-lanes-direction-property).
    fn lanesDirection(v: *Values) ?LanesDirection {
        if (v.isKeyword("normal")) return .{};
        var found: LanesDirection = .{ .direction = if (v.isKeyword("row")) .row else if (v.isKeyword("column")) .column else return null };
        for (0..2) |_| {
            if (!found.is_fill_reversed and v.isKeyword("fill-reverse")) {
                found.is_fill_reversed = true;
            } else if (!found.is_track_reversed and v.isKeyword("track-reverse")) {
                found.is_track_reversed = true;
            }
        }
        return found;
    }

    /// A value of `fit-tolerance` (css-grid-3 §placement-tolerance).
    fn fitTolerance(v: *Values) ?FitTolerance {
        if (v.isKeyword("normal")) return .normal;
        if (v.isKeyword("infinite")) return .infinite;
        return .{ .distance = v.signedDistance(.non_negative) orelse return null };
    }

    /// A value of the `grid-lanes` shorthand (css-grid-3
    /// §grid-lanes-shorthand): the areas as one string, the tracks and the
    /// direction in any order, or `none`.
    fn lanesShorthand(v: *Values) ?LanesShorthand {
        if (v.isKeyword("none")) return if (v.isEnd()) .{} else null;
        var direction: ?LanesDirection = null;
        var areas_row: ?[]const u8 = null;
        var tracks_of: ?Tracks = null;
        while (!v.isEnd()) {
            if (v.isAt(.string)) {
                if (areas_row != null) return null;
                areas_row = v.areaRow() orelse return null;
                continue;
            }
            const start = v.index;
            if (v.isAt(.ident)) if (v.lanesDirection()) |found| {
                if (direction != null) return null;
                direction = found;
                continue;
            };
            v.index = start;
            if (tracks_of != null) return null;
            tracks_of = v.lanesTracks() orelse return null;
        }
        const way = direction orelse LanesDirection{ .direction = .column };
        const listed = tracks_of orelse Tracks{};
        const row = if (areas_row) |row| v.builder.keep([]const u8, &.{row}) orelse return null else &.{};
        if (way.direction != .row) return .{ .template = .{ .columns = listed, .areas = row }, .direction = way };
        return .{ .template = .{ .rows = listed, .areas = if (areas_row) |cells| v.areaColumn(cells) orelse return null else &.{} }, .direction = way };
    }

    /// The track list of `grid-lanes`, up to its string or its direction.
    fn lanesTracks(v: *Values) ?Tracks {
        const all_end = v.end;
        defer v.end = all_end;
        var depth: u32 = 0;
        for (v.all()[v.index..v.end], v.index..) |token, i| {
            const is_past = switch (token.tag) {
                .function, .l_paren, .l_bracket => open: {
                    depth += 1;
                    break :open false;
                },
                .r_paren, .r_bracket => close: {
                    depth -|= 1;
                    break :close false;
                },
                .string => depth == 0,
                .ident => depth == 0 and for ([_][]const u8{ "normal", "row", "column" }) |word| {
                    if (tokenizer.eqlKeyword(v.textOf(token), word)) break true;
                } else false,
                else => false,
            };
            if (!is_past) continue;
            v.end = @intCast(i);
            break;
        }
        return v.tracks(.{ .subgrid = false });
    }

    /// The areas that `row` names, each as a row of its own.
    fn areaColumn(v: *Values, row: []const u8) ?[]const []const u8 {
        var rows: [max_parts][]const u8 = undefined;
        var len: usize = 0;
        var it = std.mem.tokenizeAny(u8, row, " \t\n\r\x0c");
        while (it.next()) |name| : (len += 1) {
            if (len == max_parts) return null;
            rows[len] = name;
        }
        return v.builder.keep([]const u8, rows[0..len]);
    }

    /// The `auto-flow` of the `grid` shorthand and `dense`, in either
    /// order, along `axis`.
    fn shorthandFlow(v: *Values, axis: grid.Flow) ?AutoFlow {
        var flow: AutoFlow = .{ .flow = axis };
        var has_auto_flow = false;
        for (0..2) |_| {
            if (!has_auto_flow and v.isKeyword("auto-flow")) {
                has_auto_flow = true;
            } else if (!flow.is_dense and v.isKeyword("dense")) {
                flow.is_dense = true;
            }
        }
        return if (has_auto_flow) flow else null;
    }

    /// A value of the `grid` shorthand (css-grid-2 §grid-shorthand): a
    /// template, or one axis's templates and the other's auto-flow and
    /// auto tracks.
    fn gridShorthand(v: *Values) ?GridShorthand {
        const start = v.index;
        if (v.isAt(.ident) and (v.isKeyword("auto-flow") or v.isKeyword("dense"))) {
            v.index = start;
            const flow = v.shorthandFlow(.row) orelse return null;
            const auto_rows = if (v.isAtSlash()) &.{grid.TrackSize.auto} else v.trackSizes() orelse return null;
            if (!v.isDelim('/')) return null;
            const columns = v.tracks(.{ .subgrid = false }) orelse return null;
            if (!v.isEnd()) return null;
            return .{ .template = .{ .columns = columns }, .flow = flow, .auto_rows = auto_rows };
        }
        v.index = start;
        if (v.gridTemplate()) |template| if (v.isEnd()) return .{ .template = template };
        v.index = start;
        const rows = v.tracks(.{ .subgrid = false }) orelse return null;
        if (!v.isDelim('/')) return null;
        const flow = v.shorthandFlow(.column) orelse return null;
        const auto_columns = if (v.isEnd()) &.{grid.TrackSize.auto} else v.trackSizes() orelse return null;
        if (!v.isEnd()) return null;
        return .{ .template = .{ .rows = rows }, .flow = flow, .auto_columns = auto_columns };
    }

    /// A `<grid-line>` (css-grid-2 §line-placement), up to a `/` or the end.
    fn line(v: *Values) ?grid.Line {
        if (v.isKeyword("auto")) return .auto;
        var span: ?u2 = null;
        var count: ?i32 = null;
        var is_function = false;
        var name: ?[]const u8 = null;
        var parts: u2 = 0;
        while (!v.isEnd() and !v.isAtSlash()) : (parts += 1) {
            if (parts == 3) return null;
            if (span == null and v.isKeyword("span")) {
                span = parts;
                continue;
            }
            const token = v.peek().?;
            if (count == null and token.tag != .ident) {
                count = v.integer() orelse return null;
                is_function = token.tag == .function;
                continue;
            }
            if (name != null) return null;
            name = v.customIdent() orelse return null;
        }
        if (span) |at| {
            // `span` stands before or after both of the others, and a
            // function gives at least 1 (css-values-4 §calc-range).
            if (at != 0 and at + 1 != parts) return null;
            const n = if (is_function) @max(count.?, 1) else count orelse 1;
            if (n < 1 or (count == null and name == null)) return null;
            return .{ .span = .{ .count = @intCast(n), .name = name } };
        }
        if (count) |index| {
            if (index == 0) return null;
            return .{ .nth = .{ .index = std.math.clamp(index, -grid.line_limit, grid.line_limit), .name = name } };
        }
        return .{ .ident = name orelse return null };
    }

    /// Up to `most` grid lines split by `/`.
    fn lines(v: *Values, most: usize) ?Lines {
        var found: Lines = .{};
        while (true) {
            if (found.len == most) return null;
            found.items[found.len] = v.line() orelse return null;
            found.len += 1;
            if (v.isEnd()) return found;
            if (!v.isDelim('/')) return null;
        }
    }

    /// A value of `perspective`: `none`, or a length that is not negative,
    /// held at 1px at least, as css-transforms-2 draws one.
    fn perspective(v: *Values) ??f32 {
        if (v.isKeyword("none")) return @as(?f32, null);
        const distance = v.length() orelse return null;
        return @max(distance, 1);
    }

    /// A value of `transform-origin`: one or two parts of a position, and a
    /// length toward the viewer after two (css-transforms-1
    /// §transform-origin-property). Its shares and its length go into
    /// `shares`, and the result is what `style.Lengths` holds for it.
    fn origin(v: *Values, shares: *style.Origin) ??*const style.paint.AnyPosition {
        const first = v.positionPart(true) orelse return null;
        const second: ?PositionPart = if (v.isAtPositionPart()) v.positionPart(true) orelse return null else null;
        const placed = v.originAt(placeOf(first, second) orelse return null, shares) orelse return null;
        if (second != null and !v.isEnd()) shares.z = v.signedLength() orelse return null;
        return placed;
    }

    /// `at` as an origin holds it: its shares in `shares`, and the whole of it
    /// as the result where a length or a function is part of it.
    fn originAt(v: *Values, at: style.paint.AnyPosition, shares: *style.Origin) ??*const style.paint.AnyPosition {
        shares.* = .{ .x = at.x.distance.percent, .y = at.y.distance.percent };
        if (!at.isCalculated() and at.x.distance.px == 0 and at.y.distance.px == 0) return @as(?*const style.paint.AnyPosition, null);
        return v.builder.keepOne(style.paint.AnyPosition, at) orelse return null;
    }

    /// A value of `translate` but `none`: a length or a percentage along x,
    /// then along y, then a length along z (css-transforms-2 §propdef-translate).
    fn translate(v: *Values) ?style.Translate {
        const x = v.anyDistance() orelse return null;
        const y: style.paint.AnyDistance = if (v.isEnd()) .{} else v.anyDistance() orelse return null;
        const z = if (v.isEnd()) 0 else v.signedLength() orelse return null;
        return v.translationOf(.{ .x = x, .y = y }, z);
    }

    /// The translation by `by` and by `z` toward the viewer.
    fn translationOf(v: *Values, by: style.paint.AnyPosition, z: f32) ?style.Translate {
        return .init(if (by.isCalculated()) v.builder.keepOne(style.paint.AnyPosition, by) orelse return null else &by, z);
    }

    /// A value of `will-change`: `auto`, or a list of properties with
    /// `scroll-position` and `contents` among them, all that they make an
    /// element (css-will-change-1 §will-change).
    fn willChange(v: *Values) ?style.WillChange {
        if (v.isKeyword("auto")) return .none;
        var result: style.WillChange = .none;
        while (true) {
            const token = v.next() orelse return null;
            if (token.tag != .ident) return null;
            const raw = v.textOf(token);
            if (tokenizer.isReserved(raw)) return null;
            for ([_][]const u8{ "auto", "none", "all", "will-change" }) |reserved| {
                if (tokenizer.eqlKeyword(raw, reserved)) return null;
            }
            result = result.with(.of(raw));
            if (v.isEnd()) return result;
            const comma = v.next() orelse return null;
            if (comma.tag != .comma) return null;
        }
    }

    /// What a value of `view-transition-name` makes its element: nothing for
    /// `none`, and what `will-change` with that property makes one for a name
    /// (css-view-transitions-1 §view-transition-name).
    fn transitionName(v: *Values) ?style.WillChange {
        if (v.isKeyword("none")) return .none;
        const token = v.next() orelse return null;
        return if (token.tag == .ident and !tokenizer.isReserved(v.textOf(token)) and v.isEnd()) .of("view-transition-name") else null;
    }

    /// A value of `zoom`: `normal`, a number or a percentage, none negative,
    /// where 0 is `normal` (css-viewport-1 §zoom-property).
    fn zoom(v: *Values) ?f32 {
        if (v.isKeyword("normal")) return 1;
        const factor = v.scaleFactor() orelse return null;
        if (factor < 0) return null;
        return if (factor == 0) 1 else factor;
    }

    /// A value of `rotate` but `none`: an angle about z, or an axis, as `x`,
    /// `y`, `z` or three numbers, and an angle, in either order
    /// (css-transforms-2 §propdef-rotate).
    fn rotate(v: *Values) ?style.Rotate {
        var result: style.Rotate = .{};
        var has_axis = false;
        var has_angle = false;
        while (!v.isEnd()) {
            // A number is part of the axis, 0 too, which `angle` reads.
            if (!has_angle and v.peek().?.tag != .number) if (v.angle()) |degrees| {
                result.angle = degrees;
                has_angle = true;
                continue;
            };
            if (has_axis) return null;
            has_axis = true;
            if (v.isKeyword("x")) {
                result.axis = .{ .x = 1, .y = 0, .z = 0 };
            } else if (v.isKeyword("y")) {
                result.axis = .{ .x = 0, .y = 1, .z = 0 };
            } else if (v.isKeyword("z")) {
                result.axis = .{ .x = 0, .y = 0, .z = 1 };
            } else {
                result.axis = .{ .x = v.signedNumber() orelse return null, .y = v.signedNumber() orelse return null, .z = v.signedNumber() orelse return null };
            }
        }
        return if (has_angle) result else null;
    }

    /// A value of `scale` but `none`: one, two or three numbers or
    /// percentages, x then y then z, with y as x where it is left out
    /// (css-transforms-2 §propdef-scale).
    fn scale(v: *Values) ?style.Scale {
        const x = v.scaleFactor() orelse return null;
        if (v.isEnd()) return .{ .x = x, .y = x };
        const y = v.scaleFactor() orelse return null;
        if (v.isEnd()) return .{ .x = x, .y = y };
        return .{ .x = x, .y = y, .z = v.scaleFactor() orelse return null };
    }

    /// A number of either sign, or a math function of one.
    fn signedNumber(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(.number, null) orelse return null;
        return @floatCast(numeric.value);
    }

    /// A number or a percentage as a factor, of either sign, where 100% is 1.
    fn scaleFactor(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(.number_percentage, null) orelse return null;
        return @floatCast(if (numeric.unit == .percent) numeric.value / 100 else numeric.value);
    }

    fn signedLength(v: *Values) ?f32 {
        const token = v.next() orelse return null;
        return v.signedLengthOf(token);
    }

    /// A value of `transform`: `none`, or a list of transform functions,
    /// composed into one matrix, the first applied last, as
    /// css-transforms-2 §transform-rendering multiplies them from the left,
    /// or into a `style.SizedTransform` where one takes a percentage.
    fn transform(v: *Values) ?Transformed {
        if (v.isKeyword("none")) return if (v.isEnd()) .none else null;
        var first: space.Mat4 = .identity;
        var steps: [16]style.SizedTransform.Step = undefined;
        var len: usize = 0;
        var count: usize = 0;
        while (v.next()) |token| : (count += 1) {
            if (token.tag != .function) return null;
            const raw = v.textOf(token);
            const function = keywordEnum(TransformFunction, raw[0 .. raw.len - 1]) orelse return null;
            var by: style.paint.AnyPosition = .top_left;
            const made = v.transformFunction(function, &by) orelse return null;
            if (!by.x.isNothing() or !by.y.isNothing()) {
                if (len == steps.len) return null;
                steps[len] = .{ .by = by, .next = .identity };
                len += 1;
            }
            const into = if (len == 0) &first else &steps[len - 1].next;
            into.* = into.times(made);
        }
        if (count == 0) return null;
        if (len == 0) return .{ .matrix = first };
        const kept = v.builder.keep(style.SizedTransform.Step, steps[0..len]) orelse return null;
        return .{ .sized = v.builder.keepOne(style.SizedTransform, .{ .first = first, .steps = kept }) orelse return null };
    }

    const TransformFunction = enum { matrix, matrix3d, translate, translatex, translatey, translatez, translate3d, scale, scalex, scaley, scalez, scale3d, rotate, rotatex, rotatey, rotatez, rotate3d, skew, skewx, skewy, perspective };

    /// The matrix of one transform function whose name was just read, with
    /// its arguments and its `)`. What a translation takes of the box, which
    /// comes first in it, goes into `by`.
    fn transformFunction(v: *Values, function: TransformFunction, by: *style.paint.AnyPosition) ?space.Mat4 {
        const radians = std.math.pi / 180.0;
        const Mat4 = space.Mat4;
        const result: Mat4 = switch (function) {
            .matrix => matrix: {
                var a: [6]f32 = undefined;
                for (&a, 0..) |*slot, i| slot.* = v.argument(i, .number) orelse return null;
                var m: Mat4 = .identity;
                m.r0 = .{ .x = a[0], .y = a[2], .z = 0, .w = a[4] };
                m.r1 = .{ .x = a[1], .y = a[3], .z = 0, .w = a[5] };
                break :matrix m;
            },
            .matrix3d => matrix: {
                // The arguments go down each column in turn.
                var a: [16]f32 = undefined;
                for (&a, 0..) |*slot, i| slot.* = v.argument(i, .number) orelse return null;
                break :matrix .{
                    .r0 = .{ .x = a[0], .y = a[4], .z = a[8], .w = a[12] },
                    .r1 = .{ .x = a[1], .y = a[5], .z = a[9], .w = a[13] },
                    .r2 = .{ .x = a[2], .y = a[6], .z = a[10], .w = a[14] },
                    .r3 = .{ .x = a[3], .y = a[7], .z = a[11], .w = a[15] },
                };
            },
            .translate => translate: {
                const x = v.distanceArgument(0, &by.x) orelse return null;
                const y = if (v.isAt(.comma)) v.distanceArgument(1, &by.y) orelse return null else 0;
                break :translate .translation(.{ .x = x, .y = y, .z = 0 });
            },
            .translatex => .translation(.{ .x = v.distanceArgument(0, &by.x) orelse return null, .y = 0, .z = 0 }),
            .translatey => .translation(.{ .x = 0, .y = v.distanceArgument(0, &by.y) orelse return null, .z = 0 }),
            .translatez => .translation(.{ .x = 0, .y = 0, .z = v.argument(0, .length) orelse return null }),
            .translate3d => .translation(.{
                .x = v.distanceArgument(0, &by.x) orelse return null,
                .y = v.distanceArgument(1, &by.y) orelse return null,
                .z = v.argument(2, .length) orelse return null,
            }),
            .scale => scale: {
                const x = v.argument(0, .number_percentage) orelse return null;
                const y = if (v.isAt(.comma)) v.argument(1, .number_percentage) orelse return null else x;
                break :scale .scaling(.{ .x = x, .y = y, .z = 1 });
            },
            .scalex => .scaling(.{ .x = v.argument(0, .number_percentage) orelse return null, .y = 1, .z = 1 }),
            .scaley => .scaling(.{ .x = 1, .y = v.argument(0, .number_percentage) orelse return null, .z = 1 }),
            .scalez => .scaling(.{ .x = 1, .y = 1, .z = v.argument(0, .number_percentage) orelse return null }),
            .scale3d => .scaling(.{
                .x = v.argument(0, .number_percentage) orelse return null,
                .y = v.argument(1, .number_percentage) orelse return null,
                .z = v.argument(2, .number_percentage) orelse return null,
            }),
            .rotate, .rotatez => .rotationZ((v.angle() orelse return null) * radians),
            .rotatex => .rotationX((v.angle() orelse return null) * radians),
            .rotatey => .rotationY((v.angle() orelse return null) * radians),
            .rotate3d => rotate: {
                const x = v.argument(0, .number) orelse return null;
                const y = v.argument(1, .number) orelse return null;
                const z = v.argument(2, .number) orelse return null;
                if (!v.isDelim(',')) return null;
                const a = (v.angle() orelse return null) * radians;
                break :rotate .rotation(.{ .x = x, .y = y, .z = z }, a);
            },
            .skew => skew: {
                const ax = v.angle() orelse return null;
                const ay = if (v.isDelim(',')) v.angle() orelse return null else 0;
                break :skew skewing(ax * radians, ay * radians);
            },
            .skewx => skewing((v.angle() orelse return null) * radians, 0),
            .skewy => skewing(0, (v.angle() orelse return null) * radians),
            .perspective => perspective: {
                if (v.isKeyword("none")) break :perspective .identity;
                const distance = v.length() orelse return null;
                break :perspective .perspective(@max(distance, 1));
            },
        };
        if (!v.isClose()) return null;
        return result;
    }

    /// The length in the argument at `index` of a translation, after its
    /// comma, with its percentage, or the function that gives it, in `rest`.
    fn distanceArgument(v: *Values, index: usize, rest: *style.paint.AnyDistance) ?f32 {
        if (index > 0 and !v.isDelim(',')) return null;
        const any = v.anyDistance() orelse return null;
        rest.* = .{ .distance = .{ .percent = any.distance.percent }, .calculation = any.calculation };
        return any.distance.px;
    }

    /// The argument at `index` of a transform function, after its comma,
    /// as a number, a scale whose percentage is a hundredth, or a length.
    fn argument(v: *Values, index: usize, kind: enum { number, number_percentage, length }) ?f32 {
        if (index > 0 and !v.isDelim(',')) return null;
        _ = v.next() orelse return null;
        const accepts: css_values.Accepts = switch (kind) {
            .number => .number,
            .number_percentage => .number_percentage,
            .length => .length,
        };
        const numeric = v.numericOf(accepts, null) orelse return null;
        return @floatCast(if (numeric.unit == .percent) numeric.value / 100 else numeric.value);
    }

    /// A number or a percentage, or a math function of one, clamped to 0
    /// to 1 as CSS clamps an opacity.
    fn fraction(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(.number_percentage, null) orelse return null;
        const value = if (numeric.unit == .percent) numeric.value / 100 else numeric.value;
        return @floatCast(std.math.clamp(value, 0, 1));
    }
};

/// One layer of `background` or `background-image`, as zui draws it.
const Layer = union(enum) {
    none,
    color: Color,
    gradient: style.Gradient,
};

/// The value of `box-shadow`: no shadow, or the first of the list and
/// those after it, as `style.Box.shadow` and `more_shadows` hold them.
const Shadowed = union(enum) {
    none,
    shadows: struct { first: style.Shadow, more: []const style.Shadow },
};

test "a sheet compiled in the compiler equals the same styles written in Zig" {
    const app = comptime sheet(
        \\.card {
        \\  padding: 8px 12px;
        \\  gap: 4px;
        \\  flex-direction: row;
        \\  align-items: center;
        \\  justify-content: space-between;
        \\  background-color: #1e2a3b;
        \\  border: 1px solid rgb(255 255 255 / 50%);
        \\  border-radius: 6px;
        \\  width: 50%;
        \\  height: auto;
        \\  color: white;
        \\  font-size: 18px;
        \\  font-weight: 600;
        \\  line-height: 24px;
        \\  &:active { background-color: rgba(0, 0, 0, 1); }
        \\}
        \\.card:hover { background-color: #234; border-color: red }
        \\.card:focus { border-color: #fff }
    );
    const written: Class = .{
        .box = .{
            .padding = .symmetric(12, 8),
            .gap = 4,
            .line_gap = 4,
            .direction = .row,
            .reverse = false,
            .align_cross = .center_unsafe,
            .align_main = .space_between,
            .background = .rgb(0x1e2a3b),
            .border = .{ .widths = .all(1), .color = .rgba(0xffffff80) },
            .radius = .all(6),
            .width = .{ .percent = 0.5 },
            // A size with no sum sets the group of sums to none, so that it takes away
            // a sum of a class under it.
            .lengths = @as(?*const style.Lengths, null),
            // So does a gap, whose percentage it sets with its length.
            .gap_percent = 0,
            .line_gap_percent = 0,
            .height = .auto,
            .hover = .{ .background = .rgb(0x223344), .border_color = .rgb(0xff0000) },
            .active = .{ .background = .rgb(0x000000) },
            .focus = .{ .border_color = .rgb(0xffffff) },
        },
        .text = .{ .color = .rgb(0xffffff), .size = 18, .weight = .semibold, .line_height = 24 },
        // `padding` and `border` set every side of their fields.
        .parts = .initMany(&.{ .padding_top, .padding_right, .padding_bottom, .padding_left, .border_top_width, .border_right_width, .border_bottom_width, .border_left_width }),
    };
    try std.testing.expectEqualDeep(written, app.class("card"));
    try std.testing.expectEqual(0, app.unmapped.len);
    // Known in the compiler, so a constant in the binary.
    const card = comptime app.class("card");
    comptime std.safety.assert(card.box.gap.? == 4);
}

test "a box built from a class equals the box written out" {
    const app = comptime sheet(".button { padding: 6px 12px; border-radius: 6px; background: #333 } .button:hover { background: #444 }");
    var from_css = (style.Box{ .clickable = true }).with(app.class("button").box);
    // What the class set is the element's own, which `attached` names.
    from_css.attached = .empty;
    const written: style.Box = .{
        .clickable = true,
        .padding = .symmetric(12, 6),
        .radius = .all(6),
        .background = .rgb(0x333333),
        .hover = .{ .background = .rgb(0x444444) },
    };
    try std.testing.expectEqualDeep(written, from_css);
}

test "flex and its longhands set how an item grows and shrinks" {
    const app = comptime sheet(
        \\.grow { flex-grow: 2 }
        \\.parts { flex-grow: 1; flex-shrink: 3; flex-basis: 40px }
        \\.one { flex: 1 }
        \\.two { flex: 2 0 }
        \\.sized { flex: 3 2 25% }
        \\.basis { flex: 10px }
        \\.zero { flex: 1 1 0 }
        \\.auto { flex: auto }
        \\.none { flex: none }
        \\.content { flex-basis: content }
        \\.late { flex: 1; flex-grow: 4 }
        \\.bad { flex: 1 2 3 }
    );
    // A longhand alone leaves the other parts at zui's defaults, which
    // shrink nothing.
    try expectSome(style.Flex, .{ .grow = 2 }, app.class("grow").box.flex);
    try expectSome(style.Flex, .{ .grow = 1, .shrink = 3, .basis = .{ .fixed = 40 } }, app.class("parts").box.flex);
    // The shorthand gives what it leaves out 1 and a basis of 0%, which is
    // `content` in a container of no definite size (css-flexbox-1 §7.2.1).
    try expectSome(style.Flex, .weight(1), app.class("one").box.flex);
    try expectSome(style.Flex, .{ .grow = 2, .basis = .{ .percent = 0 } }, app.class("two").box.flex);
    try expectSome(style.Flex, .{ .grow = 3, .shrink = 2, .basis = .{ .percent = 0.25 } }, app.class("sized").box.flex);
    try expectSome(style.Flex, .{ .grow = 1, .shrink = 1, .basis = .{ .fixed = 10 } }, app.class("basis").box.flex);
    try expectSome(style.Flex, .{ .grow = 1, .shrink = 1, .basis = .{ .fixed = 0 } }, app.class("zero").box.flex);
    try expectSome(style.Flex, .auto, app.class("auto").box.flex);
    try expectSome(style.Flex, .{}, app.class("none").box.flex);
    try expectSome(style.Flex, .{ .basis = .content }, app.class("content").box.flex);
    try expectSome(style.Flex, .weight(4), app.class("late").box.flex);
    // A size stays the item's own.
    try std.testing.expectEqual(null, app.class("one").box.width);
    try expectReasons(app, &.{.value});
    try std.testing.expectEqualStrings("one", app.classes[2].name);
    try std.testing.expectEqual(1, app.classes[2].longhands.flex_grow);
}

test "a sheet compiled with recovery keeps what CSS keeps of it and lists each error, in the compiler" {
    const compiled = comptime sheetRecovering(
        \\.card { colour: red; gap: 4px }
        \\.card:frob { gap: 9px }
        \\@frob { .card { gap: 9px } }
        \\.pill { gap: 2px
    );
    try std.testing.expectEqual(4, compiled.class("card").box.gap.?);
    try std.testing.expectEqual(2, compiled.class("pill").box.gap.?);
    const expected = [_]@import("Diagnostics.zig").Tag{ .unknown_property, .unknown_pseudo_class, .unknown_at_rule, .eof_in_block };
    try std.testing.expectEqual(expected.len, compiled.sheet.errors.len);
    for (expected, compiled.sheet.errors) |tag, err| try std.testing.expectEqual(tag, err.tag);
    // A program reads the errors in the compiler, to refuse the sheet or
    // to keep their text for a log.
    const first = comptime std.fmt.comptimePrint("{f}", .{compiled.sheet.diagnose().fmt(compiled.sheet.errors[0])});
    try std.testing.expectEqualStrings("1:9: 'colour' is not a property CSS defines, nor a descriptor of the at-rule around it, which drops the declaration", first);
}

test "what zui does not map stays in the sheet and is listed" {
    const app = comptime sheet(
        \\.a { initial-letter: 3; padding: 1em; width: dashed; gap: 4px; }
        \\.a:hover { padding: 2px }
        \\.list > .item { color: red }
        \\@media (width > 600px) { .a { gap: 8px } }
    );
    // `1em` waits for the font size, which the class does not set.
    try expectReasons(app, &.{ .property, .context, .value, .look });
    try std.testing.expectEqualStrings("initial-letter", app.sheet.propertyName(app.sheet.declarations[app.unmapped[0].declaration]));
    try std.testing.expectEqual(4, app.class("a").box.gap.?);
    try std.testing.expectEqual(1, app.classes.len);
    try std.testing.expectEqual(5, app.sheet.rules.len);
}

test "cursor names a pointer shape" {
    const app = comptime sheet(".link { cursor: pointer } .split { cursor: col-resize } .odd { cursor: url(hand.png), auto }");
    try std.testing.expectEqual(style.Cursor.pointer, app.class("link").box.cursor.?);
    try std.testing.expectEqual(style.Cursor.col_resize, app.class("split").box.cursor.?);
    try std.testing.expectEqual(style.Cursor.auto, app.class("odd").box.cursor.?);
    try std.testing.expectEqual(0, app.unmapped.len);
}

test "classes compose" {
    const app = comptime sheet(".button { padding: 4px; color: black } .danger { background: red; color: white }");
    const both = app.class("button").with(app.class("danger"));
    try std.testing.expectEqual(geometry.Edges.all(4), both.box.padding.?);
    try std.testing.expectEqual(Color.rgb(0xff0000), both.box.background.?);
    try std.testing.expectEqual(Color.rgb(0xffffff), both.text.color.?);
}

test "an escaped class name" {
    const app = comptime sheet(".sm\\:p-4 { padding: 16px }");
    try std.testing.expectEqual(geometry.Edges.all(16), app.class("sm:p-4").box.padding.?);
}

test "a sheet compiled at run time equals the same sheet compiled in the compiler" {
    const source =
        \\:root { --gap: 3px }
        \\.card { padding: 8px; border: 1px solid red; display: grid; &:hover { background: #222 } }
        \\.card:focus { border-color: blue; padding: 2px }
        \\.sm\:p-4 { padding: 16px }
        \\.grow { flex-grow: 1 }
        \\.list > .item { color: red }
        \\.fluid { gap: var(--gap); width: calc(100% - 2em); color: oklch(70% 0.1 200); height: 2rem }
    ;
    const at_compile_time = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    try std.testing.expectEqual(4, at_run_time.classes.len);
    try std.testing.expectEqual(at_compile_time.classes.len, at_run_time.classes.len);
    for (at_compile_time.classes, at_run_time.classes) |expected, actual| {
        try std.testing.expectEqualStrings(expected.name, actual.name);
        try std.testing.expectEqualDeep(expected.class, actual.class);
    }
    try std.testing.expectEqualStrings("sm:p-4", at_run_time.classes[1].name);
    try std.testing.expectEqualSlices(Unmapped, at_compile_time.unmapped, at_run_time.unmapped);
    try std.testing.expectEqual(3, at_run_time.unmapped.len);
    // `display: grid` gives the class a template, which the compiler keeps
    // as a constant and `compile` in its own memory.
    try std.testing.expect(at_run_time.classes[0].class.box.grid.? != at_compile_time.classes[0].class.box.grid.?);
    try std.testing.expectEqualDeep(at_compile_time.calcs, at_run_time.calcs);
    try std.testing.expectEqualDeep(at_compile_time.calc_nodes, at_run_time.calc_nodes);
    try std.testing.expectEqual(1, at_run_time.calcs.len);
}

test "each of many classes keeps its own declarations, however its name is written, in the compiler and at run time" {
    const source = comptime source: {
        var written: []const u8 = "";
        for (0..20) |i| written = written ++ std.fmt.comptimePrint(".c{d} {{ width: {d}px }} ", .{ i, i });
        // `\63` is the letter c.
        for (0..20) |i| written = written ++ std.fmt.comptimePrint(".\\63 {d} {{ height: {d}px }} ", .{ 19 - i, 19 - i });
        break :source written ++ "";
    };
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    const at_compile_time = comptime sheet(source);
    for ([_]Compiled{ at_compile_time, at_run_time }) |compiled| {
        try std.testing.expectEqual(20, compiled.classes.len);
        for (compiled.classes, 0..) |named, i| {
            var name: [3]u8 = undefined;
            try std.testing.expectEqualStrings(try std.mem.print(&name, "c{d}", .{i}), named.name);
            const size: ?style.Sizing = .{ .fixed = @floatFromInt(i) };
            try std.testing.expectEqual(size, named.class.box.width);
            try std.testing.expectEqual(size, named.class.box.height);
        }
    }
}

test "compiling classes at run time fails with no memory at every allocation, and leaks none" {
    var parsed = try Sheet.parse(std.testing.allocator, ":root { --gap: 3px } .a { gap: var(--gap) } .b { display: grid } .c { width: calc(1em + 1px) }", null);
    defer parsed.deinit(std.testing.allocator);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(gpa: Allocator, of: *const Sheet) !void {
            var compiled = try compile(gpa, of);
            defer compiled.deinit(gpa);
            try std.testing.expectEqual(3, compiled.classes[0].class.box.gap.?);
        }
    }.run, .{&parsed});
}

test "a sheet with no var() allocates no room for a substituted value" {
    var parsed = try Sheet.parse(std.testing.allocator, ".a { width: 1px }", null);
    defer parsed.deinit(std.testing.allocator);
    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var compiled = try compile(counting.allocator(), &parsed);
    defer compiled.deinit(counting.allocator());
    try std.testing.expect(counting.allocated_bytes < max_substituted * @sizeOf(Token));
}

test "a side table that outgrows its first guess compiles again with the room it counted" {
    // A sum of 17 units, no two of which add before the cascade, keeps
    // 18 nodes, more than the first walk guesses for one declaration.
    const source =
        \\.a { padding: calc(1rem + 1em + 1vw + 1vh + 1vmin + 1vmax + 1ex + 1ch + 1cap + 1ic + 1lh + 1rlh + 1rex + 1rch + 1rcap + 1ric + 1px) }
    ;
    const at_compile_time = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    try std.testing.expectEqual(1, at_run_time.calcs.len);
    try std.testing.expectEqual(18, at_run_time.calc_nodes.len);
    try std.testing.expectEqualDeep(at_compile_time.calc_nodes, at_run_time.calc_nodes);
    const padding: css_values.Value = .{ .calc = at_run_time.calcs[0].value };
    const accepts = css_values.Accepts.length_percentage.nonNegative();
    const at_restyle: css_values.Context = .{
        .font = .fallback(10, 8, 12),
        .root = .fallback(20, 16, 24),
        .viewport = .init(.{ .width = 1000, .height = 500 }),
    };
    // 20 + 10 + 10 + 5 + 5 + 10 + 5 + 5 + 8 + 10 + 12 + 24 + 10 + 10 + 16 + 20 + 1.
    try std.testing.expectEqual(css_values.Numeric.init(181, .px), padding.resolve(at_run_time.calc_nodes, at_restyle, accepts));
}

test "a value that is read in more than one way keeps one function of its declaration" {
    var parsed = try Sheet.parse(std.testing.allocator, ".a { clip-path: ellipse(20px max(10%, 9px) at 0 max(2em, 5%)) }", null);
    defer parsed.deinit(std.testing.allocator);
    var compiled = try compile(std.testing.allocator, &parsed);
    defer compiled.deinit(std.testing.allocator);
    try std.testing.expectEqual(1, compiled.calcs.len);
}

test "a disabled rule sets the look of a disabled element" {
    const app = comptime sheet(".button { background: #333; &:disabled { border-color: #999 } } .button:disabled { background: #999 }");
    const look: style.Partial(style.Look) = .{ .background = .rgb(0x999999), .border_color = .rgb(0x999999) };
    try std.testing.expectEqualDeep(look, app.class("button").box.disabled);
    try std.testing.expectEqual(0, app.unmapped.len);
}

test "a class that sets only a border's color keeps the widths of the class under it" {
    const app = comptime sheet(".edged { border: 3px solid #111 } .red { border-color: red } .wide { border-width: 1px 2px }");
    const box = (style.Box{}).with(app.class("edged").with(app.class("red")).box);
    try std.testing.expectEqual(style.Border{ .widths = .all(3), .color = .rgb(0xff0000) }, box.border);
    try std.testing.expectEqual(box, (style.Box{}).with(app.class("edged").box).with(app.class("red").box));
    const wide = (style.Box{}).with(app.class("red").box).with(app.class("wide").box);
    try std.testing.expectEqual(style.Border{ .widths = .{ .top = 1, .right = 2, .bottom = 1, .left = 2 }, .color = .rgb(0xff0000) }, wide.border);
}

test "a list of box shadows read at run time keeps its group past the build" {
    const source =
        \\.two { box-shadow: 0 1px 2px black, 2px 2px 4px 1px red inset }
        \\.three { box-shadow: 1px 1px blue, 2px 2px green, 3px 3px white }
    ;
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    const at_compile_time = comptime sheet(source);
    for (at_compile_time.classes, at_run_time.classes) |expected, actual| {
        try std.testing.expectEqualSlices(style.Shadow, expected.class.box.more_shadows.?.?.list, actual.class.box.more_shadows.?.?.list);
    }
}

test "box-shadow maps a list of outer and inset shadows with their colors, and lists what zui cannot draw" {
    const app = comptime sheet(
        \\.raised { box-shadow: 0 4px 12px -2px rgba(0, 0, 0, 0.25) }
        \\.left { box-shadow: #123456 -3px 2px }
        \\.flat { box-shadow: none }
        \\.inset { box-shadow: inset 0 1px 2px black }
        \\.two { box-shadow: 0 1px 2px black, 2px 2px 4px 1px red inset }
        \\.plain { box-shadow: 0 1px 2px }
        \\.split { box-shadow: 1px red 2px }
        \\.inked { color: #654321; box-shadow: 0 1px 2px }
        \\.twice { box-shadow: inset inset 0 1px }
    );
    const raised: style.Shadow = .{ .offset = .{ .y = 4 }, .blur = 12, .spread = -2, .color = .rgba(0x00000040) };
    try std.testing.expectEqual(raised, app.class("raised").box.shadow.?.?);
    const left: style.Shadow = .{ .offset = .{ .x = -3, .y = 2 }, .color = .rgb(0x123456) };
    try std.testing.expectEqual(left, app.class("left").box.shadow.?.?);
    // `none` takes away a shadow that a class under it gives.
    try std.testing.expectEqual(@as(?style.Shadow, null), app.class("flat").box.shadow.?);
    try std.testing.expectEqual(null, (style.Box{}).with(app.class("raised").with(app.class("flat")).box).shadow);
    const inset: style.Shadow = .{ .offset = .{ .y = 1 }, .blur = 2, .color = .rgb(0x000000), .inset = true };
    try std.testing.expectEqual(inset, app.class("inset").box.shadow.?.?);
    const two = app.class("two").box;
    try std.testing.expectEqual(style.Shadow{ .offset = .{ .y = 1 }, .blur = 2, .color = .rgb(0x000000) }, two.shadow.?.?);
    try std.testing.expectEqualSlices(style.Shadow, &.{.{ .offset = .{ .x = 2, .y = 2 }, .blur = 4, .spread = 1, .color = .rgb(0xff0000), .inset = true }}, two.more_shadows.?.?.list);
    // A shadow with no color takes the class's own, and waits for the
    // cascade in a class that sets none.
    const inked: style.Shadow = .{ .offset = .{ .y = 1 }, .blur = 2, .color = .rgb(0x654321) };
    try expectSome(?style.Shadow, inked, app.class("inked").box.shadow);
    try expectReasons(app, &.{ .context, .value, .value });
}

test "linear-gradient maps two stops at any angle or side as a background, more as layers, and lists the rest" {
    const app = comptime sheet(
        \\.down { background: linear-gradient(#000, #fff) }
        \\.right { background-image: linear-gradient(to right, red 0%, blue 100%) }
        \\.turn { background: linear-gradient(0.25turn, red, blue) }
        \\.rad { background: linear-gradient(3.14159265rad, red, blue) }
        \\.grad { background: linear-gradient(100grad, red, blue) }
        \\.zero { background: linear-gradient(0, red, blue) }
        \\.three { background: linear-gradient(red, white, blue) }
        \\.corner { background: linear-gradient(to top right, red, blue) }
        \\.hint { background: linear-gradient(red, 30%, blue) }
        \\.placed { background: linear-gradient(red 10%, blue) }
        \\.oklab { background: linear-gradient(in oklab, red, blue) }
        \\.repeat { background: repeating-linear-gradient(red, blue 10px) }
        \\.fade { background: linear-gradient(red, transparent) }
    );
    const down = app.class("down").box;
    try std.testing.expectEqual(style.Gradient{ .angle = 180, .from = .rgb(0x000000), .to = .rgb(0xffffff) }, down.gradient.?.?);
    // The shorthand resets the color under the image.
    try std.testing.expectEqual(Color.transparent, down.background.?);
    try std.testing.expectEqual(style.Gradient{ .angle = 90, .from = .rgb(0xff0000), .to = .rgb(0x0000ff) }, app.class("right").box.gradient.?.?);
    try std.testing.expectEqual(null, app.class("right").box.background);
    try std.testing.expectEqual(90, app.class("turn").box.gradient.?.?.angle);
    try std.testing.expectApproxEqAbs(180, app.class("rad").box.gradient.?.?.angle, 0.001);
    try std.testing.expectEqual(90, app.class("grad").box.gradient.?.?.angle);
    try std.testing.expectEqual(0, app.class("zero").box.gradient.?.?.angle);
    // A third stop, a stop placed inside the line, a repeating line and a
    // color that shows what is behind are layers, and leave no gradient.
    for ([_][]const u8{ "three", "placed", "repeat", "fade" }) |name| {
        const box = app.find(name).?.box;
        try std.testing.expectEqual(1, box.backgrounds.?.len);
        try std.testing.expectEqual(null, box.gradient.?);
    }
    try std.testing.expectEqual(3, app.class("three").box.backgrounds.?[0].image.linear.stops.len);
    try std.testing.expect(app.class("repeat").box.backgrounds.?[0].image.linear.repeating);
    // A corner, a hint and a space to mix in are layers too
    // (css-images-4 §linear-gradients), and nothing stays unmapped.
    try std.testing.expectEqual(style.paint.Corner.top_right, app.class("corner").box.backgrounds.?[0].image.linear.to_corner.?);
    try std.testing.expect(app.class("hint").box.backgrounds.?[0].image.linear.stops[1].is_hint);
    try std.testing.expectEqual(style.paint.ColorSpace.oklab, app.class("oklab").box.backgrounds.?[0].image.linear.interpolation.space);
    try std.testing.expectEqual(0, app.unmapped.len);
}

test "a gradient reads its color space and hue, corners, hints and stops of a calc() as css-images-4 writes them" {
    const app = comptime sheet(
        \\.hue { background-image: linear-gradient(to bottom left in oklch longer hue, red, blue) }
        \\.after { background-image: linear-gradient(45deg in hsl, red, blue) }
        \\.modern { background-image: linear-gradient(oklch(70% 0.1 30), blue) }
        \\.legacy { background-image: linear-gradient(90deg, hsl(0 100% 50%), rgb(0 0 255), #fff) }
        \\.calc { background-image: linear-gradient(red calc(50% - 10px), blue calc(10px + 25%)) }
        \\.radial { background-image: radial-gradient(circle in lab, red, 20%, blue) }
        \\.conic { background-image: conic-gradient(in srgb-linear from 90deg, red, 25%, blue) }
        \\.turned { background-image: conic-gradient(red calc(10deg + 25%), lime calc(1turn / 2) calc(infinity * 0%), blue) }
        \\.bad { background-image: linear-gradient(in oklab longer hue, red, blue) }
        \\.twohints { background-image: linear-gradient(red, 20%, 30%, blue) }
        \\.lasthint { background-image: linear-gradient(red, blue, 30%) }
    );
    const hue = app.class("hue").box.backgrounds.?[0].image.linear;
    try std.testing.expectEqual(style.paint.Corner.bottom_left, hue.to_corner.?);
    try std.testing.expectEqual(style.paint.Interpolation{ .space = .oklch, .hue = .longer }, hue.interpolation);
    try std.testing.expectEqual(45, app.class("after").box.backgrounds.?[0].image.linear.angle);
    try std.testing.expectEqual(style.paint.ColorSpace.hsl, app.class("after").box.backgrounds.?[0].image.linear.interpolation.space);
    // A color past sRGB's legacy syntax mixes in Oklab by default, and
    // legacy colors in sRGB.
    try std.testing.expectEqual(style.paint.Interpolation.oklab, app.class("modern").box.backgrounds.?[0].image.linear.interpolation);
    try std.testing.expectEqual(style.paint.Interpolation.srgb, app.class("legacy").box.backgrounds.?[0].image.linear.interpolation);
    const calc = app.class("calc").box.backgrounds.?[0].image.linear.stops;
    try std.testing.expectEqual(style.Distance{ .px = -10, .percent = 0.5 }, calc[0].at.?);
    try std.testing.expectEqual(style.Distance{ .px = 10, .percent = 0.25 }, calc[1].at.?);
    const radial = app.class("radial").box.backgrounds.?[0].image.radial;
    try std.testing.expectEqual(style.paint.ColorSpace.lab, radial.interpolation.space);
    try std.testing.expectEqual(style.Stop.hint(.share(0.2)), radial.stops[1]);
    const conic = app.class("conic").box.backgrounds.?[0].image.conic;
    try std.testing.expectEqual(90, conic.from);
    try std.testing.expectEqual(style.paint.ColorSpace.srgb_linear, conic.interpolation.space);
    try std.testing.expect(conic.stops[1].is_hint);
    const turned = app.class("turned").box.backgrounds.?[0].image.conic.stops;
    for ([_]f32{ 100, 180, 0 }, turned[0..3]) |degrees, stop| try std.testing.expectEqual(style.Distance{ .px = degrees }, stop.at.?);
    // A hue method needs a polar space, a hint stands alone between two
    // color stops, and none comes last.
    try std.testing.expectEqual(3, app.unmapped.len);
}

test "background takes a color or none, and resets a gradient under it" {
    const app = comptime sheet(
        \\.fade { background: linear-gradient(red, blue) }
        \\.red { background: red }
        \\.tint { background-color: green }
        \\.none { background: none }
        \\.bare { background-image: none }
    );
    const fade = app.class("fade");
    try std.testing.expectEqual(null, (style.Box{}).with(fade.with(app.class("red")).box).gradient);
    try std.testing.expectEqual(Color.rgb(0xff0000), (style.Box{}).with(fade.with(app.class("red")).box).background);
    // A color alone leaves the image, which paints over it.
    const tinted = (style.Box{}).with(fade.with(app.class("tint")).box);
    try std.testing.expect(tinted.gradient != null);
    try std.testing.expectEqual(Color.rgb(0x008000), tinted.background);
    const none = (style.Box{ .background = .rgb(0x111111) }).with(fade.with(app.class("none")).box);
    try std.testing.expectEqual(null, none.gradient);
    try std.testing.expectEqual(Color.transparent, none.background);
    try std.testing.expectEqual(null, (style.Box{}).with(fade.with(app.class("bare")).box).gradient);
    try std.testing.expectEqual(0, app.unmapped.len);
}

test "opacity takes a number or a percentage, clamped to 0 to 1" {
    const app = comptime sheet(".half { opacity: 0.5 } .most { opacity: 80% } .over { opacity: 2 } .under { opacity: -1 } .word { opacity: auto }");
    try std.testing.expectEqual(0.5, app.class("half").box.opacity.?);
    try std.testing.expectApproxEqAbs(0.8, app.class("most").box.opacity.?, 0.0001);
    try std.testing.expectEqual(1, app.class("over").box.opacity.?);
    try std.testing.expectEqual(0, app.class("under").box.opacity.?);
    try std.testing.expectEqual(1, app.unmapped.len);
    try std.testing.expectEqual(Unmapped.Reason.value, app.unmapped[0].reason);
}

test "a state's rule sets a gradient, a text color, and the color of a shadow or a border of the class's size" {
    const app = comptime sheet(
        \\.go {
        \\  border: 2px solid #111;
        \\  box-shadow: 0 2px 4px rgba(0, 0, 0, 0.5);
        \\  background: linear-gradient(to right, #222, #333);
        \\  &:hover {
        \\    background: linear-gradient(to right, #444, #555);
        \\    box-shadow: 0 2px 4px #666;
        \\    border: 2px solid #777;
        \\    color: #888;
        \\  }
        \\  &:active { box-shadow: 0 8px 16px black; border: 4px solid black; background: none }
        \\  &:focus { border-color: #999; padding: 2px }
        \\}
        \\.go:disabled { color: #aaa; background-color: #bbb }
        \\.bare:hover { box-shadow: 0 1px 2px black; border: 1px solid black }
    );
    const box = app.class("go").box;
    const hover: style.Partial(style.Look) = .{
        .gradient = style.Gradient{ .angle = 90, .from = .rgb(0x444444), .to = .rgb(0x555555) },
        .shadow_color = .rgb(0x666666),
        .border_color = .rgb(0x777777),
        .color = .rgb(0x888888),
    };
    try std.testing.expectEqualDeep(hover, box.hover);
    try std.testing.expectEqualDeep(style.Partial(style.Look){}, box.active);
    try std.testing.expectEqualDeep(style.Partial(style.Look){ .border_color = .rgb(0x999999) }, box.focus);
    try std.testing.expectEqualDeep(style.Partial(style.Look){ .color = .rgb(0xaaaaaa), .background = .rgb(0xbbbbbb) }, box.disabled);
    // A shadow or a border of another size, an image taken away, a padding,
    // and a shadow or a border over a class that declares none need layout
    // or a record that a look does not have.
    const reasons = [_]Unmapped.Reason{ .look, .look, .look, .look, .look, .look };
    try std.testing.expectEqual(reasons.len, app.unmapped.len);
    for (app.unmapped, reasons) |entry, reason| try std.testing.expectEqual(reason, entry.reason);
}

test "declarations after a nested rule belong to the class, and a state inside a state makes no look" {
    const app = comptime sheet(
        \\.card { padding: 4px; &:hover { background: red } gap: 2px; @media (width > 1px) { gap: 9px } border-radius: 3px }
        \\.card:focus { border-color: blue; &:hover { background: green } }
    );
    const box = app.class("card").box;
    try std.testing.expectEqual(@as(?f32, 2), box.gap);
    try std.testing.expectEqual(@as(?geometry.Corners, .all(3)), box.radius);
    try std.testing.expectEqual(@as(??Color, .rgb(0xff0000)), box.hover.background);
    try std.testing.expectEqual(@as(??Color, .rgb(0x0000ff)), box.focus.border_color);
    try std.testing.expectEqual(0, app.unmapped.len);
}

test {
    _ = colors;
    _ = css_values;
    _ = logical;
}

test "a class keeps its @media rules as conditions, with a constant folded for each outcome" {
    const styles = comptime sheet(
        \\.card { padding: 4px; gap: 2px }
        \\@media (width >= 600px) { .card { padding: 8px } .other { gap: 1px } }
        \\.card { @media (prefers-color-scheme: dark) { background-color: #000000 } }
        \\@media print { .note { gap: 3px } }
    );
    try expectSome(geometry.Edges, .all(4), styles.class("card").box.padding);
    try std.testing.expectEqual(null, styles.class("card").box.background);
    const card = comptime styles.queried("card");
    try std.testing.expectEqual(2, card.conditions.len);
    try std.testing.expectEqual(4, card.outcomes.len);
    const narrow: query.Environment = .{ .width = 400, .height = 300 };
    const wide: query.Environment = .{ .width = 800, .height = 300 };
    const dark: query.Preferences = .{ .color_scheme = .dark };
    try expectSome(geometry.Edges, .all(4), card.pick(narrow).box.padding);
    try expectSome(geometry.Edges, .all(8), card.pick(wide).box.padding);
    try std.testing.expectEqual(null, card.pick(wide).box.background);
    var wide_dark = wide;
    wide_dark.preferences = dark;
    try expectSome(geometry.Edges, .all(8), card.pick(wide_dark).box.padding);
    try expectSome(Color, .rgb(0x000000), card.pick(wide_dark).box.background);
    var narrow_dark = narrow;
    narrow_dark.preferences = dark;
    try expectSome(geometry.Edges, .all(4), card.pick(narrow_dark).box.padding);
    try expectSome(Color, .rgb(0x000000), card.pick(narrow_dark).box.background);
    // Each outcome is a constant the compiler folded.
    comptime std.safety.assert(card.outcomes[1].box.padding.?.top == 8);
    const note = comptime styles.queried("note");
    try std.testing.expectEqual(null, note.pick(wide).box.gap);
}

/// Expects the reasons `compiled` lists, in order. The compiled sheet is a
/// value here, so that a sheet that compiled otherwise fails the test.
fn expectReasons(compiled: Compiled, expected: []const Unmapped.Reason) !void {
    try std.testing.expectEqual(expected.len, compiled.unmapped.len);
    for (compiled.unmapped, expected) |entry, reason| try std.testing.expectEqual(reason, entry.reason);
}

/// Expects a value whose slices hold what `expected`'s hold.
fn expectSomeDeep(comptime T: type, expected: T, actual: ?T) !void {
    try std.testing.expectEqualDeep(@as(?T, expected), actual);
}

fn expectSome(comptime T: type, expected: T, actual: ?T) !void {
    try std.testing.expectEqual(@as(?T, expected), actual);
}

test "units and math functions fold to constants" {
    const app = comptime sheet(
        \\.a {
        \\  padding: 0.25in 2.54cm 5mm 3pt;
        \\  gap: calc(2px * 3);
        \\  border-radius: max(2px, 1mm) 0 0 0;
        \\  width: calc(50%);
        \\  height: clamp(10px, 1in, 20px);
        \\  font-size: 12pt;
        \\  flex-grow: calc(1 / 2);
        \\}
    );
    try expectReasons(app, &.{});
    const box = app.class("a").box;
    try expectSome(geometry.Edges, .{ .top = 24, .right = 96, .bottom = 96.0 / 25.4 * 5.0, .left = 4 }, box.padding);
    try expectSome(f32, 6, box.gap);
    try expectSome(geometry.Corners, .{ .top_left = 96.0 / 25.4 }, box.radius);
    try expectSome(style.Sizing, .{ .percent = 0.5 }, box.width);
    try expectSome(style.Sizing, .{ .fixed = 20 }, box.height);
    try expectSome(f32, 16, app.class("a").text.size);
    // A negative math function clamps to the range, where a literal is invalid.
    const clamped = comptime sheet(".b { padding: calc(2px - 5px) } .c { padding: -3px }");
    try expectSome(geometry.Edges, .all(0), clamped.class("b").box.padding);
    try expectReasons(clamped, &.{.value});
}

test "em, lh and currentcolor see the font size, line height and color the class sets" {
    const app = comptime sheet(
        \\.a { padding: 1em 0.5em; border: 0.1em solid currentcolor; color: red; font-size: 20px; line-height: 150%; gap: 1lh }
        \\.b { padding: 1em; background: currentColor; color: currentcolor; font-size: 2em; width: 50vw }
    );
    const a = app.class("a");
    try expectSome(geometry.Edges, .symmetric(10, 20), a.box.padding);
    try std.testing.expectEqual(style.Partial(style.Border){ .widths = .all(2), .color = .rgb(0xff0000) }, a.box.border);
    try expectSome(f32, 30, a.text.line_height);
    try expectSome(f32, 30, a.box.gap);
    // `.b` sets no font size or color of its own, so these wait: `currentcolor`
    // in `color` is the inherited color, which the class leaves alone.
    try std.testing.expectEqual(null, app.class("b").text.color);
    try expectReasons(app, &.{ .context, .context, .context, .context });
}

test "every color of css-color-4 folds, in looks too" {
    const app = comptime sheet(
        \\.a {
        \\  background: oklch(62.8% 0.2577 29.23);
        \\  color: hsl(120 100% 25%);
        \\  border-color: color-mix(in srgb, red, blue);
        \\  &:hover { background: lab(29.2345% 39.3825 20.0664) }
        \\}
        \\.a:focus { border-color: color(display-p3 1 1 1) }
        \\.b { background: Canvas }
    );
    const a = app.class("a");
    try expectSome(Color, .rgb(0xff0000), a.box.background);
    try expectSome(Color, .rgb(0x008000), a.text.color);
    try expectSome(Color, .rgb(0x800080), a.box.border.color);
    try expectSome(?Color, .rgb(0x7d2329), a.box.hover.background);
    try expectSome(?Color, .rgb(0xffffff), a.box.focus.border_color);
    // A system color depends on the color scheme.
    try expectReasons(app, &.{.context});
}

test "var() reads the custom properties of the class, then those of :root" {
    const app = comptime sheet(
        \\:root { --gap: 4px; --accent: #2563eb; --shared: 1px }
        \\.dark .card { --shared: 9px }
        \\.card {
        \\  --pad: calc(var(--gap) * 2);
        \\  padding: var(--pad);
        \\  background: var(--accent);
        \\  gap: var(--missing, 3px);
        \\  border-width: var(--shared);
        \\  &:hover { --accent: red; background: var(--accent) }
        \\}
        \\.card { color: var(--ink) }
        \\.card { --ink: rgb(var(--channels)); --channels: 1 2 3 }
    );
    const card = app.class("card");
    try expectSome(geometry.Edges, .all(8), card.box.padding);
    try expectSome(Color, .rgb(0x2563eb), card.box.background);
    try expectSome(f32, 3, card.box.gap);
    try expectSome(?Color, .rgb(0xff0000), card.box.hover.background);
    // A custom property is the computed value of the class's last one,
    // whichever rule declares it.
    try expectSome(Color, .rgb(0x010203), card.text.color);
    // `.dark .card` may set `--shared` above any card.
    try expectReasons(app, &.{.context});
    try std.testing.expectEqualStrings("border-width", app.sheet.propertyName(app.sheet.declarations[app.unmapped[0].declaration]));
}

test "a cycle or a missing custom property gives the property its initial value" {
    // css-variables-1 §using-variables and css-values-5 §substitution: every
    // custom property in a cycle is guaranteed-invalid, a fallback or not.
    const app = comptime sheet(
        \\.a {
        \\  padding: 2px; padding: var(--one);
        \\  --one: var(--two); --two: var(--three, baz); --three: var(--one);
        \\  gap: 4px; gap: var(--nowhere);
        \\  background: red; background: var(--empty, blue);
        \\  --empty:;
        \\}
        \\.b { border: 2px solid red; border-color: var(--nowhere); &:hover { background: blue; background: var(--nowhere) } }
    );
    const a = app.class("a");
    try std.testing.expectEqual(geometry.Edges{}, a.box.padding.?);
    try std.testing.expectEqual(0, a.box.gap.?);
    // A border's color goes back to what lies under the class and leaves
    // its widths, and a look's background goes back to the element's own.
    const b = app.class("b").box;
    try std.testing.expectEqual(style.Partial(style.Border){ .widths = .all(2) }, b.border);
    try std.testing.expectEqualDeep(style.Partial(style.Look){}, b.hover);
    // An empty custom property is a value: an empty one, which `background` does not take.
    try expectReasons(app, &.{.value});
}

test "a math function that waits keeps its tree in the side table" {
    const app = comptime sheet(".a { width: calc(100% - 2em); height: calc(10vh + 4px) }");
    try expectReasons(app, &.{ .context, .context });
    // The side table at run time, so that a table of another length fails
    // here and not in the compiler.
    var calcs: []const Compiled.Calc = app.calcs;
    _ = &calcs;
    try std.testing.expectEqual(2, calcs.len);
    const accepts = css_values.Accepts.length_percentage.nonNegative();
    const at_layout: css_values.Context = .{ .font = .{ .size = 16 }, .percent_basis = 200 };
    const width: css_values.Value = .{ .calc = calcs[0].value };
    try std.testing.expectEqual(css_values.Numeric.init(168, .px), width.resolve(app.calc_nodes, at_layout, accepts));
    try std.testing.expectEqual(null, width.resolve(app.calc_nodes, .{ .font = .{ .size = 16 } }, accepts));
    const height: css_values.Value = .{ .calc = calcs[1].value };
    try std.testing.expectEqual(css_values.Numeric.init(64, .px), height.resolve(app.calc_nodes, .{ .viewport = .init(.{ .width = 800, .height = 600 }) }, accepts));
}

test "a calculation of a length and a percentage is a size of both, and one that only its basis resolves waits" {
    const app = comptime sheet(
        \\.a { width: calc(500px + 50%); height: calc(100% - 10px) } .b { width: calc(10px + 5px) } .c { width: calc(50% + 0px) }
        \\.d { width: calc((25% - 4px) * 2) } .e { width: min(50%, 20px) }
        \\.f { width: calc(40px + 10% - 20% / 2) } .g { width: calc(5px - 0%) }
    );
    try expectSome(style.Sizing, .{ .percent = 0.5 }, app.class("a").box.width);
    try std.testing.expectEqual(500, lengthsOf(app.class("a").box).width);
    try expectSome(style.Sizing, .{ .percent = 1 }, app.class("a").box.height);
    try std.testing.expectEqual(-10, lengthsOf(app.class("a").box).height);
    try expectSome(style.Sizing, .{ .fixed = 15 }, app.class("b").box.width);
    try std.testing.expectEqual(0, lengthsOf(app.class("b").box).width);
    try expectSome(style.Sizing, .{ .percent = 0.5 }, app.class("c").box.width);
    try std.testing.expectEqual(0, lengthsOf(app.class("c").box).width);
    try expectSome(style.Sizing, .{ .percent = 0.5 }, app.class("d").box.width);
    try std.testing.expectEqual(-8, lengthsOf(app.class("d").box).width);
    // Percentages that come to none still make a percentage of the size.
    inline for (.{ .{ "f", 40 }, .{ "g", 5 } }) |case| {
        try expectSome(style.Sizing, .{ .percent = 0 }, app.class(case[0]).box.width);
        try std.testing.expectEqual(case[1], lengthsOf(app.class(case[0]).box).width);
    }
    // A later percent takes away what the sum added, in a class and on a
    // box.
    try std.testing.expectEqual(0, lengthsOf(app.class("a").with(app.class("c")).box).width);
    try std.testing.expectEqual(null, (style.Box{}).with(app.class("a").box).with(app.class("c").box).lengths);
    // `min()` of a length and a percentage keeps its tree until layout
    // knows the basis.
    try expectSome(style.Sizing, .{ .percent = 0 }, app.class("e").box.width);
    try std.testing.expectEqual(style.Calculation.nodes, std.meta.activeTag(lengthsOf(app.class("e").box).calculations.width.?.*));
    try expectReasons(app, &.{});
}

test "a percentage waits for layout where zui's field holds pixels" {
    // A percentage of `font-size` is of the parent's font size, which the
    // class does not know. `border-width` takes no percentage at all.
    // Padding keeps its share in the box's lengths, and a radius in the
    // box's contour.
    const app = comptime sheet(".p { padding: 5%; border-radius: 50%; font-size: 120%; border-width: 5%; width: 25% }");
    try expectReasons(app, &.{ .context, .value });
    const p = app.class("p").box;
    try expectSome(style.Sizing, .{ .percent = 0.25 }, p.width);
    try std.testing.expectEqual(geometry.Edges.all(0.05), lengthsOf(p).padding);
    try std.testing.expectEqual(style.paint.Contour.Radius{ .x = .share(0.5), .y = .share(0.5) }, p.images.?.?.contour.?.radii[0].radius);
}

test "border-radius gives each corner a radius across and down, and a later one takes the corner back (css-backgrounds-3 §border-radius)" {
    const Radius = style.paint.Contour.AnyRadius;
    const app = comptime sheet(
        \\.slash { border-radius: 10px 20% / 5px 6px 7px }
        \\.even { border-radius: 4px / 4px }
        \\.corner { border-top-left-radius: 10px 20px; border-bottom-right-radius: calc(50% - 2px) }
        \\.back { border-radius: 50%; border-top-left-radius: 3px }
        \\.plain { border-radius: 2px }
        \\.bad { border-radius: 1px /; border-radius: -1px; border-radius: 1px 2px 3px 4px 5px }
    );
    try expectReasons(app, &.{ .value, .value, .value });
    try std.testing.expectEqual([4]Radius{
        .{ .radius = .{ .x = .pixels(10), .y = .pixels(5) } },
        .{ .radius = .{ .x = .share(0.2), .y = .pixels(6) } },
        .{ .radius = .{ .x = .pixels(10), .y = .pixels(7) } },
        .{ .radius = .{ .x = .share(0.2), .y = .pixels(6) } },
    }, app.class("slash").box.images.?.?.contour.?.radii);
    try expectSome(geometry.Corners, .all(4), app.class("even").box.radius);
    try std.testing.expectEqual(null, app.class("even").box.images);
    const corner = app.class("corner").box.images.?.?.contour.?.radii;
    try std.testing.expectEqual([4]Radius{ .{ .radius = .{ .x = .pixels(10), .y = .pixels(20) } }, .box, .{ .radius = .{ .x = .{ .px = -2, .percent = 0.5 }, .y = .{ .px = -2, .percent = 0.5 } } }, .box }, corner);
    const back = app.class("back").box;
    try expectSome(geometry.Corners, .{ .top_left = 3 }, back.radius);
    try std.testing.expectEqual(.box, back.images.?.?.contour.?.radii[0]);
    try std.testing.expect(back.images.?.?.contour.?.radii[1] != .box);
    // A class of plain radii over one of percentages takes every corner.
    const both = app.class("slash").with(app.class("plain")).box;
    try std.testing.expectEqual(@as(?*const style.Images, null), both.images.?);
}

test "corner-shape reads its keywords and superellipse(), for all corners, a side or one (css-borders-4 §corner-shaping)" {
    const Contour = style.paint.Contour;
    const app = comptime sheet(
        \\.all { corner-shape: squircle bevel scoop }
        \\.side { corner-bottom-shape: notch square }
        \\.one { corner-top-right-shape: superellipse(0.5); corner-end-start-shape: superellipse(-infinity) }
        \\.start { corner-block-start-shape: bevel scoop }
        \\.bad { corner-shape: superellipse(); corner-shape: oval; corner-top-shape: bevel bevel bevel }
    );
    try expectReasons(app, &.{ .value, .value, .value });
    const shapesOf = struct {
        fn shapesOf(class: Class) [4]f32 {
            return class.box.images.?.?.contour.?.shapes;
        }
    }.shapesOf;
    try std.testing.expectEqual([4]f32{ Contour.squircle, Contour.bevel, Contour.scoop, Contour.bevel }, shapesOf(app.class("all")));
    try std.testing.expectEqual([4]f32{ Contour.round, Contour.round, Contour.square, Contour.notch }, shapesOf(app.class("side")));
    try std.testing.expectEqual([4]f32{ Contour.round, 0.5, Contour.round, Contour.notch }, shapesOf(app.class("one")));
    try std.testing.expectEqual([4]f32{ Contour.bevel, Contour.scoop, Contour.round, Contour.round }, shapesOf(app.class("start")));
    try std.testing.expectEqual([4]f32{ Contour.scoop, Contour.bevel, Contour.round, Contour.round }, shapesOf(comptime app.classIn("start", .right_to_left)));
}

test "border-shape reads one basic shape or two, each with its box (css-borders-4 §border-shape-func)" {
    const app = comptime sheet(
        \\.stroke { border-shape: inset(4px round 10px) }
        \\.ring { border-shape: circle(50%) circle(closest-side) }
        \\.boxes { border-shape: ellipse(50% 40%) padding-box ellipse(40% 30%) content-box }
        \\.none { border-shape: none }
        \\.tab { border-shape: polygon(evenodd, 0 100%, 10px 0, calc(100% - 10px) 0, 100% 100%) margin-box }
        \\.nub { border-shape: shape(from 0 0, hline to 100%, vline to 100%, curve to 0 100% with 50% 80%, close) xywh(0 0 100% 100%) border-box }
        \\.bad { border-shape: padding-box circle(50%); border-shape: circle(50%) circle(40%) circle(30%); border-shape: circle(50%) none; border-shape: padding-box }
    );
    try expectReasons(app, &.{ .value, .value, .value, .value });
    const shapeOf = struct {
        fn shapeOf(class: Class) style.paint.BorderShape {
            return class.box.images.?.?.contour.?.border_shape.?.*;
        }
    }.shapeOf;
    const stroke = shapeOf(app.class("stroke"));
    try std.testing.expectEqual(.half_border_box, stroke.outer.box);
    try std.testing.expectEqual(10, stroke.outer.shape.?.inset.radii[0].x.px);
    try std.testing.expectEqual(null, stroke.inner);
    const ring = shapeOf(app.class("ring"));
    try std.testing.expectEqual(.border_box, ring.outer.box);
    try std.testing.expectEqual(.padding_box, ring.inner.?.box);
    const boxes = shapeOf(app.class("boxes"));
    try std.testing.expectEqual(.padding_box, boxes.outer.box);
    try std.testing.expectEqual(.content_box, boxes.inner.?.box);
    const tab = shapeOf(app.class("tab"));
    try std.testing.expectEqual(.margin_box, tab.outer.box);
    try std.testing.expectEqual(4, tab.outer.shape.?.polygon.points.len);
    try std.testing.expectEqual(.even_odd, tab.outer.shape.?.polygon.rule);
    const nub = shapeOf(app.class("nub"));
    try std.testing.expectEqual(.border_box, nub.outer.box);
    try std.testing.expectEqual(.close, std.meta.activeTag(nub.outer.shape.?.path.commands[4]));
    try std.testing.expectEqual(.border_box, nub.inner.?.box);
    try std.testing.expect(nub.inner.?.shape.? == .inset);
    try std.testing.expectEqual(null, app.class("none").box.images);
}

test "padding and margins in percent and in sums keep both parts, on each side (CSS 2.2 §8.3 and §8.4)" {
    const app = comptime sheet(
        \\.p { padding: 5% 10px calc(2% + 3px) }
        \\.m { margin: calc(10% + 4px) auto 0 5%; padding-left: 8% }
        \\.i { position: absolute; inset: calc(50% - 10px) 0 auto calc(20% + 1px) }
        \\.l { min-width: calc(25% + 5px); max-height: calc(100% - 2em); font-size: 10px }
        \\.b { flex: 1 1 calc(30% - 14px) }
        \\.u { padding: 4px; padding: 10% }
    );
    try expectReasons(app, &.{});
    const p = app.class("p").box;
    try expectSome(geometry.Edges, .{ .top = 0, .right = 10, .bottom = 3, .left = 10 }, p.padding);
    try std.testing.expectEqual(geometry.Edges{ .top = 0.05, .right = 0, .bottom = 0.02, .left = 0 }, lengthsOf(p).padding);
    const m = app.class("m").box;
    try std.testing.expectEqual(style.Length{ .percent = 0.1 }, m.margin.?.top);
    try std.testing.expectEqual(style.Length.auto, m.margin.?.right);
    try std.testing.expectEqual(style.Length{ .percent = 0.05 }, m.margin.?.left);
    try std.testing.expectEqual(4, lengthsOf(m).margin.top);
    try std.testing.expectEqual(0.08, lengthsOf(m).padding.left);
    const i = app.class("i").box;
    try std.testing.expectEqual(style.Length{ .percent = 0.5 }, i.inset.?.?.top);
    try std.testing.expectEqual(geometry.Edges{ .top = -10, .right = 0, .bottom = 0, .left = 1 }, lengthsOf(i).inset);
    try expectSome(style.Length, .{ .percent = 0.25 }, app.class("l").box.min_width);
    try std.testing.expectEqual(5, lengthsOf(app.class("l").box).min_width);
    try std.testing.expectEqual(-20, lengthsOf(app.class("l").box).max_height);
    try std.testing.expectEqual(style.Basis{ .percent = 0.3 }, app.class("b").box.flex.?.basis);
    try std.testing.expectEqual(-14, lengthsOf(app.class("b").box).basis);
    // A later padding in pixels takes away the share of an earlier one.
    try expectSome(geometry.Edges, .all(0), app.class("u").box.padding);
    try std.testing.expectEqual(geometry.Edges.all(0.1), lengthsOf(app.class("u").box).padding);
}

test "sizes of content, a ratio with auto, and the legacy names of the gaps" {
    const app = comptime sheet(
        \\.min { width: min-content; height: max-content }
        \\.fit { width: fit-content; min-width: min-content; max-width: fit-content }
        \\.limit { width: fit-content(120px); height: fit-content(50%) }
        \\.basis { flex-basis: max-content }
        \\.ratio { aspect-ratio: auto 2 / 1 }
        \\.plain { aspect-ratio: 3 }
        \\.gaps { flex-direction: row; grid-gap: 4px 8px }
        \\.same { flex-direction: row; gap: 4px 8px }
        \\.legacy { flex-direction: row; grid-row-gap: 6px; grid-column-gap: 2px }
        \\.longhands { flex-direction: row; row-gap: 6px; column-gap: 2px }
    );
    try expectReasons(app, &.{});
    try expectSome(style.Sizing, .min_content, app.class("min").box.width);
    try expectSome(style.Sizing, .max_content, app.class("min").box.height);
    try expectSome(style.Sizing, style.Sizing.fit_content_stretch, app.class("fit").box.width);
    try expectSome(style.Length, .min_content, app.class("fit").box.min_width);
    try expectSome(style.Length, .fit_content, app.class("fit").box.max_width);
    try expectSome(style.Sizing, .{ .fit_content = .{ .px = 120 } }, app.class("limit").box.width);
    try expectSome(style.Sizing, .{ .fit_content = .{ .percent = 0.5 } }, app.class("limit").box.height);
    try std.testing.expectEqual(style.Basis.max_content, app.class("basis").box.flex.?.basis);
    try expectSome(f32, 2, app.class("ratio").box.aspect_ratio);
    try std.testing.expect(lengthsOf(app.class("ratio").box).is_ratio_auto);
    try std.testing.expect(!lengthsOf(app.class("plain").box).is_ratio_auto);
    inline for (.{ .{ "gaps", "same" }, .{ "legacy", "longhands" } }) |names| {
        try std.testing.expectEqual(app.class(names[1]).box.gap, app.class(names[0]).box.gap);
        try std.testing.expectEqual(app.class(names[1]).box.line_gap, app.class(names[0]).box.line_gap);
    }
    try std.testing.expect(app.class("gaps").box.gap != null);
}

test "a percentage gap is a share of the content box, along the direction and between lines (css-align-3 §8.1)" {
    const app = comptime sheet(
        \\.row { display: flex; flex-direction: row; gap: 10% 4px }
        \\.column { flex-direction: column; row-gap: 5% }
        \\.grid { display: grid; gap: 20% }
    );
    try expectReasons(app, &.{});
    const row = app.class("row").box;
    try expectSome(f32, 4, row.gap);
    try expectSome(f16, 0, row.gap_percent);
    try expectSome(f32, 0, row.line_gap);
    try expectSome(f16, 0.1, row.line_gap_percent);
    const column = app.class("column").box;
    try expectSome(f32, 0, column.gap);
    try expectSome(f16, 0.05, column.gap_percent);
    const template = app.class("grid").box.grid.?.?;
    try std.testing.expectEqual(grid.Length{ .percent = 0.2 }, template.row_gap);
    try std.testing.expectEqual(grid.Length{ .percent = 0.2 }, template.column_gap);
}

test "a sum of a share and a negative length is a gap, and an infinite flex factor is finite (css-values-4 §10.12, css-flexbox-1 §9.7)" {
    const app = comptime sheet(
        \\.row { display: flex; gap: calc(10% - 8px) }
        \\.least { display: flex; gap: calc(-8px) }
        \\.whole { flex: calc(infinity) 0 0px }
        \\.shrink { flex-shrink: calc(infinity) }
        \\.sums { flex: calc(1 + 1) calc(3) calc(10% + 4px) }
    );
    try expectReasons(app, &.{});
    const row = app.class("row").box;
    try expectSome(f32, -8, row.gap);
    try expectSome(f16, 0.1, row.gap_percent);
    try expectSome(f32, -8, row.line_gap);
    try expectSome(f16, 0.1, row.line_gap_percent);
    try expectSome(f32, 0, app.class("least").box.gap);
    try std.testing.expectEqual(1e20, app.class("whole").box.flex.?.grow);
    try std.testing.expectEqual(1e20, app.class("shrink").box.flex.?.shrink);
    try std.testing.expectEqual(style.Flex{ .grow = 2, .shrink = 3, .basis = .{ .percent = 0.1 } }, app.class("sums").box.flex.?);
}

test "display maps each box zui lays out, the inline kinds and the list items among them" {
    const app = comptime sheet(
        \\.a { display: flex } .b { display: block } .c { display: flow-root } .d { display: contents }
        \\.e { display: none } .f { display: block flex } .g { display: flow-root block } .h { display: block flow }
        \\.i { display: inline } .j { display: inline-block } .k { display: table } .l { display: list-item }
        \\.m { display: block; display: grid } .n { display: grid; display: block }
        \\.o { display: inline-flex } .p { display: inline flow-root } .q { display: flex inline } .r { display: inline table }
        \\.s { display: inline-grid } .t { display: inline flow } .u { display: flow list-item block } .v { display: inline list-item }
        \\.w { display: -webkit-flex } .x { display: -WebKit-inline-flex } .y { display: -webkit-box } .z { display: -webkit-inline-box }
        \\.aa { display: math } .ab { display: block math }
        \\.ac { display: list-item flow-root } .ad { display: flow-root inline list-item } .ae { display: inline list-item block }
        \\.af { display: list-item flex }
    );
    const expected = [_]style.Display{ .flex, .block, .flow_root, .contents, .none, .flex, .flow_root, .block, .@"inline", .inline_block, .table, .block, .inline_flex, .inline_block, .inline_flex, .inline_table, .inline_flex, .@"inline", .block, .flex, .inline_flex, .flex, .inline_flex };
    inline for (expected, "abcdefghijklopqrstuwxyz") |display, name| try expectSome(style.Display, display, app.class(&.{name}).box.display);
    try expectSome(style.Display, .@"inline", app.class("v").box.display);
    try expectSome(style.Display, .flow_root, app.class("ac").box.display);
    try expectSome(style.Display, .inline_block, app.class("ad").box.display);
    try expectSome(style.Display, .@"inline", app.class("aa").box.display);
    try expectSome(style.Display, .block, app.class("ab").box.display);
    // A list item has one outer display, and flow layout inside.
    try expectReasons(app, &.{ .value, .value });
    // `inline-grid` is an inline flex box with a template.
    try std.testing.expectEqualDeep(grid.Template{ .column_gap = .auto, .row_gap = .auto }, app.class("s").box.grid.?.?.*);
    // `grid` is a flex box with a template, and a later display takes the
    // template away from a class under it.
    try expectSome(style.Display, .flex, app.class("m").box.display);
    try std.testing.expectEqualDeep(grid.Template{ .column_gap = .auto, .row_gap = .auto }, app.class("m").box.grid.?.?.*);
    try std.testing.expectEqual(@as(?*const grid.Template, null), app.class("n").box.grid.?);
}

test "flex-direction, flex-wrap and flex-flow set the direction, its reverse and the wrap" {
    const app = comptime sheet(
        \\.a { flex-direction: row-reverse } .b { flex-direction: column } .c { flex-wrap: wrap-reverse }
        \\.d { flex-flow: column wrap } .e { flex-flow: wrap } .f { flex-flow: row-reverse nowrap } .g { flex-flow: wrap row wrap }
        \\.h { flex-wrap: balance } .i { flex-flow: wrap-reverse balance column } .j { flex-wrap: nowrap balance } .k { flex-flow: wrap row balance }
    );
    try expectSome(style.Direction, .row, app.class("a").box.direction);
    try expectSome(bool, true, app.class("a").box.reverse);
    try expectSome(bool, false, app.class("b").box.reverse);
    try expectSome(style.FlexWrap, .wrap_reverse, app.class("c").box.wrap);
    try expectSome(style.Direction, .column, app.class("d").box.direction);
    try expectSome(style.FlexWrap, .wrap, app.class("d").box.wrap);
    // The shorthand gives the part it leaves out its initial value.
    try expectSome(style.Direction, .row, app.class("e").box.direction);
    try expectSome(style.FlexWrap, .nowrap, app.class("f").box.wrap);
    try expectSome(bool, true, app.class("f").box.reverse);
    try expectSome(style.FlexWrap, .balance, app.class("h").box.wrap);
    try expectSome(style.FlexWrap, .balance_reverse, app.class("i").box.wrap);
    try expectSome(style.Direction, .column, app.class("i").box.direction);
    try expectReasons(app, &.{ .value, .value, .value });
}

test "order and the alignment of one item, of the lines and of the content" {
    const app = comptime sheet(
        \\.a { order: -2; align-self: flex-end; justify-self: center; align-content: space-around; justify-content: space-evenly; align-items: last baseline }
        \\.b { order: 1.5; align-self: normal; justify-self: left; align-content: normal; justify-content: normal; align-items: normal }
        \\.c { place-self: start end; place-items: center; place-content: end space-between }
        \\.d { align-self: space-between }
        \\.e { place-self: anchor-center; justify-content: anchor-center }
    );
    const a = app.class("a").box;
    try expectSome(i32, -2, a.order);
    try expectSome(style.AlignSelf, .end_unsafe, a.align_self);
    try expectSome(grid.SelfAlignment, .center, a.justify_self);
    try expectSome(style.AlignContent, .space_around, a.align_content);
    try expectSome(style.AlignMain, .space_evenly, a.align_main);
    try expectSome(style.AlignCross, .last_baseline, a.align_cross);
    // `normal` is what each container makes of it: a flex container
    // stretches its items and lines and starts its content.
    const b = app.class("b").box;
    try expectSome(style.AlignSelf, .fill, b.align_self);
    try expectSome(grid.SelfAlignment, .left_unsafe, b.justify_self);
    try expectSome(style.AlignContent, .stretch, b.align_content);
    try expectSome(style.AlignMain, .start, b.align_main);
    try expectSome(style.AlignCross, .fill, b.align_cross);
    try std.testing.expectEqual(grid.SelfAlignment.normal, app.classes[1].longhands.grid_align_items.?);
    try std.testing.expectEqual(grid.ContentAlignment.normal, app.classes[1].longhands.grid_justify_content.?);
    const c = app.class("c").box;
    try expectSome(style.AlignSelf, .flow_start, c.align_self);
    try expectSome(grid.SelfAlignment, .end, c.justify_self);
    try expectSome(style.AlignCross, .center_unsafe, c.align_cross);
    try std.testing.expectEqual(grid.SelfAlignment.center, app.classes[2].longhands.justify_items.?.alignment);
    try expectSome(style.AlignContent, .flow_end_auto, c.align_content);
    try expectSome(style.AlignMain, .space_between, c.align_main);
    const e = app.class("e").box;
    try expectSome(style.AlignSelf, .center_unsafe, e.align_self);
    try expectSome(grid.SelfAlignment, .center, e.justify_self);
    // An order that is not an integer, a distribution of one item, and
    // content that has no anchor.
    try expectReasons(app, &.{ .value, .value, .value });
}

test "an overflow keyword before a position (css-align-3 4.4)" {
    const app = comptime sheet(
        \\.a { align-self: safe center; justify-self: safe end; align-content: safe flex-end; justify-content: safe right; align-items: unsafe self-end }
        \\.b { justify-content: safe flex-start; align-items: safe start; align-self: safe self-start }
        \\.c { align-self: safe stretch; justify-content: safe space-between; align-items: safe }
    );
    const a = app.class("a").box;
    try expectSome(style.AlignSelf, .center, a.align_self);
    try expectSome(grid.SelfAlignment, .end_safe, a.justify_self);
    try expectSome(style.AlignContent, .end, a.align_content);
    try expectSome(style.AlignMain, .right, a.align_main);
    try expectSome(style.AlignCross, .self_end_unsafe, a.align_cross);
    try std.testing.expectEqual(grid.ContentAlignment.right, app.classes[0].longhands.grid_justify_content.?);
    const b = app.class("b").box;
    try expectSome(style.AlignMain, .start_safe, b.align_main);
    try expectSome(style.AlignCross, .flow_start, b.align_cross);
    try expectSome(style.AlignSelf, .self_start, b.align_self);
    // The keyword stands before a position alone.
    try expectReasons(app, &.{ .value, .value, .value });
}

test "gap and its longhands follow the class's direction" {
    const app = comptime sheet(
        \\.row { flex-direction: row; row-gap: 4px; column-gap: 8px }
        \\.column { flex-direction: column; gap: 4px 8px }
        \\.both { gap: 6px }
        \\.unsure { row-gap: 4px }
        \\.split { gap: 4px 8px }
        \\.normal { flex-direction: row; gap: normal }
        \\.grid { display: grid; gap: 4px 8px }
    );
    try expectSome(f32, 8, app.class("row").box.gap);
    try expectSome(f32, 4, app.class("row").box.line_gap);
    try expectSome(f32, 4, app.class("column").box.gap);
    try expectSome(f32, 8, app.class("column").box.line_gap);
    try expectSome(f32, 6, app.class("both").box.gap);
    try expectSome(f32, 6, app.class("both").box.line_gap);
    try expectSome(f32, 0, app.class("normal").box.gap);
    const template = app.class("grid").box.grid.?.?;
    try std.testing.expectEqual(grid.Length{ .fixed = 4 }, template.row_gap);
    try std.testing.expectEqual(grid.Length{ .fixed = 8 }, template.column_gap);
    // Which gap is along the direction waits for the cascade where the
    // class sets no direction.
    try std.testing.expectEqual(null, app.class("unsure").box.gap);
    try expectReasons(app, &.{ .context, .context });
}

test "margin and its longhands, physical and logical" {
    const app = comptime sheet(
        \\.one { margin: 4px } .two { margin: 1px auto } .three { margin: 1px 2px -3px } .four { margin: 1px 2px 3px 10% }
        \\.top { margin-top: 5px } .late { margin: 1px; margin-left: auto }
        \\.block { margin-block: 2px 3px } .inline { margin-inline: auto } .start { margin-inline-start: 7px; margin-block-end: 8px }
    );
    try expectSome(style.Margin, .all(4), app.class("one").box.margin);
    try expectSome(style.Margin, .{ .top = .{ .fixed = 1 }, .right = .auto, .bottom = .{ .fixed = 1 }, .left = .auto }, app.class("two").box.margin);
    try expectSome(style.Margin, .{ .top = .{ .fixed = 1 }, .right = .{ .fixed = 2 }, .bottom = .{ .fixed = -3 }, .left = .{ .fixed = 2 } }, app.class("three").box.margin);
    try expectSome(style.Margin, .{ .top = .{ .fixed = 1 }, .right = .{ .fixed = 2 }, .bottom = .{ .fixed = 3 }, .left = .{ .percent = 0.1 } }, app.class("four").box.margin);
    // A longhand alone gives the other sides zui's defaults.
    try expectSome(style.Margin, .{ .top = .{ .fixed = 5 } }, app.class("top").box.margin);
    try expectSome(style.Margin, .{ .top = .{ .fixed = 1 }, .right = .{ .fixed = 1 }, .bottom = .{ .fixed = 1 }, .left = .auto }, app.class("late").box.margin);
    try expectSome(style.Margin, .{ .top = .{ .fixed = 2 }, .bottom = .{ .fixed = 3 } }, app.class("block").box.margin);
    try expectSome(style.Margin, .{ .left = .auto, .right = .auto }, app.class("inline").box.margin);
    try expectSome(style.Margin, .{ .left = .{ .fixed = 7 }, .bottom = .{ .fixed = 8 } }, app.class("start").box.margin);
    try expectReasons(app, &.{});
}

test "padding's longhands, physical and logical, go over the sides the class set before them" {
    const app = comptime sheet(
        \\.left { padding-left: 7px } .late { padding: 4px; padding-left: 10px } .early { padding-left: 10px; padding: 4px }
        \\.block { padding-block: 2px 3px } .inline { padding-inline: 5px } .ends { padding-inline-start: 1px; padding-block-end: 2px; padding-top: 3px; padding-right: 4px }
        \\.share { padding-bottom: 10% }
    );
    try expectSome(geometry.Edges, .{ .left = 7 }, app.class("left").box.padding);
    try expectSome(geometry.Edges, .{ .top = 4, .right = 4, .bottom = 4, .left = 10 }, app.class("late").box.padding);
    try expectSome(geometry.Edges, .all(4), app.class("early").box.padding);
    try expectSome(geometry.Edges, .{ .top = 2, .bottom = 3 }, app.class("block").box.padding);
    try expectSome(geometry.Edges, .{ .left = 5, .right = 5 }, app.class("inline").box.padding);
    try expectSome(geometry.Edges, .{ .top = 3, .right = 4, .bottom = 2, .left = 1 }, app.class("ends").box.padding);
    // A percentage is a share of the containing block's width, which the
    // box's lengths keep for layout.
    try expectReasons(app, &.{});
    try std.testing.expectEqual(geometry.Edges{ .bottom = 0.1 }, lengthsOf(app.class("share").box).padding);
}

test "a border's sides and their widths, with each side's style and color" {
    const app = comptime sheet(
        \\.top { border-top: 2px dashed #ff0000 } .right { border: 1px solid #000000; border-right-width: 5px }
        \\.bottom { border-bottom: 3px } .left { border-left-width: 4px; border-left: solid #00ff00 }
    );
    const top = app.class("top").box;
    try expectSome(geometry.Edges, .{ .top = 2 }, top.border.widths);
    try std.testing.expectEqual(style.BorderStyle.dashed, top.border.styles.?.top);
    try std.testing.expectEqual(style.BorderStyle.solid, top.border.styles.?.left);
    try expectSome(geometry.Edges, .{ .top = 1, .right = 5, .bottom = 1, .left = 1 }, app.class("right").box.border.widths);
    try expectSome(geometry.Edges, .{ .bottom = 3 }, app.class("bottom").box.border.widths);
    // The side's shorthand gives what it leaves out its initial value, which
    // is `medium` for the width.
    try expectSome(geometry.Edges, .{ .left = 3 }, app.class("left").box.border.widths);
    // A side's own color over a border that the class gives none waits
    // for the cascade, as `border-top-color` does.
    try expectReasons(app, &.{ .context, .context });
}

test "direction and unicode-bidi set which way a class's texts read and what its box opens" {
    const app = comptime sheet(
        \\.rtl { direction: rtl } .ltr { direction: ltr; unicode-bidi: embed } .alone { unicode-bidi: isolate }
        \\.plain { unicode-bidi: plaintext } .over { unicode-bidi: bidi-override } .both { unicode-bidi: isolate-override }
        \\.bad { direction: up; unicode-bidi: sideways }
    );
    try std.testing.expectEqual(text.bidi.Direction.right_to_left, app.class("rtl").line.direction.?);
    try std.testing.expectEqual(text.bidi.Direction.left_to_right, app.class("ltr").line.direction.?);
    try std.testing.expectEqual(text.bidi.UnicodeBidi.embed, app.class("ltr").line.unicode_bidi.?);
    try std.testing.expectEqual(text.bidi.UnicodeBidi.isolate, app.class("alone").line.unicode_bidi.?);
    try std.testing.expectEqual(text.bidi.UnicodeBidi.bidi_override, app.class("over").line.unicode_bidi.?);
    try std.testing.expectEqual(text.bidi.UnicodeBidi.isolate_override, app.class("both").line.unicode_bidi.?);
    try std.testing.expectEqual(inline_layout.Look{ .unicode_bidi = .plaintext }, app.class("plain").line.look());
    const merged = app.class("rtl").with(app.class("alone")).line;
    try std.testing.expectEqual(text.bidi.Direction.right_to_left, merged.direction.?);
    try std.testing.expectEqual(text.bidi.UnicodeBidi.isolate, merged.unicode_bidi.?);
    try std.testing.expectEqual(null, app.class("bad").line.direction);
    try expectReasons(app, &.{ .value, .value });
}

test "text-align and vertical-align set where a paragraph puts its lines and where an element stands on one" {
    const app = comptime sheet(
        \\.a { text-align: center; vertical-align: middle } .b { text-align: right; vertical-align: text-bottom } .c { text-align: justify }
        \\.d { text-align: start; vertical-align: top } .e { text-align: match-parent; vertical-align: 3px }
    );
    try std.testing.expectEqual(inline_layout.TextAlign.center, app.class("a").line.text_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.middle, app.class("a").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.TextAlign.right, app.class("b").line.text_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.text_bottom, app.class("b").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.Look{ .text_align = .justify }, app.class("c").line.look());
    try std.testing.expectEqual(inline_layout.Look{}, app.class("d").line.look());
    try std.testing.expectEqual(inline_layout.VerticalAlign.top, app.class("a").with(app.class("d")).line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.TextAlign.center, app.class("a").with(app.class("e")).line.text_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.length(3), app.class("e").line.vertical_align.?);
    try expectReasons(app, &.{.value});
}

test "vertical-align takes every keyword, a length of either sign and a percentage" {
    const app = comptime sheet(
        \\.a { vertical-align: sub } .b { vertical-align: super } .c { vertical-align: text-top }
        \\.d { vertical-align: -2.5px } .e { vertical-align: 40% } .f { vertical-align: -0.5em; font-size: 20px }
        \\.g { vertical-align: calc(25px + 50%); font-size: 20px; line-height: 100px } .h { vertical-align: calc(40px + 10% - 20% / 2) }
        \\.i { vertical-align: calc(0px + 30%) } .j { vertical-align: calc(25px + 50%) } .k { vertical-align: min(25px, 50%); font: 20px/40px serif }
    );
    try std.testing.expectEqual(inline_layout.VerticalAlign.sub, app.class("a").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.super, app.class("b").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.text_top, app.class("c").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.length(-2.5), app.class("d").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.percent(40), app.class("e").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.length(-10), app.class("f").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.length(75), app.class("g").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.length(40), app.class("h").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.percent(30), app.class("i").line.vertical_align.?);
    try std.testing.expectEqual(inline_layout.VerticalAlign.length(20), app.class("k").line.vertical_align.?);
    // A class that does not say its line height cannot sum the two.
    try std.testing.expectEqual(null, app.class("j").line.vertical_align);
    // A cell puts its content at its top only for `top`.
    try std.testing.expectEqual(style.VerticalAlign.baseline, app.class("c").box.vertical_align);
}

test "vertical-align takes the value of each of its longhands once, in any order (css-inline-3 §4.2)" {
    @setEvalBranchQuota(400_000);
    const VerticalAlign = inline_layout.VerticalAlign;
    const app = comptime sheet(
        \\.a { vertical-align: super middle first } .b { vertical-align: 1px last } .c { vertical-align: text-top first 10% }
        \\.d { vertical-align: baseline 0 } .e { vertical-align: center } .f { vertical-align: hanging }
        \\.g { alignment-baseline: text-before-edge; baseline-shift: -2px; baseline-source: last }
    );
    try std.testing.expectEqual(VerticalAlign{ .alignment = .middle, .shift = .super, .source = .first }, app.class("a").line.vertical_align.?);
    try std.testing.expectEqual(VerticalAlign.length(1).with(.source, .{ .source = .last }), app.class("b").line.vertical_align.?);
    try std.testing.expectEqual(VerticalAlign.percent(10).with(.alignment, .text_top).with(.source, .{ .source = .first }), app.class("c").line.vertical_align.?);
    try std.testing.expectEqual(VerticalAlign.baseline, app.class("d").line.vertical_align.?);
    try std.testing.expectEqual(VerticalAlign.center, app.class("e").line.vertical_align.?);
    try std.testing.expectEqual(VerticalAlign{ .alignment = .hanging }, app.class("f").line.vertical_align.?);
    try std.testing.expectEqual(VerticalAlign.length(-2).with(.alignment, .text_top).with(.source, .{ .source = .last }), app.class("g").line.vertical_align.?);
    const invalid = comptime sheet(
        \\.a { vertical-align: first last } .b { vertical-align: super 10px } .c { vertical-align: baseline middle } .d { vertical-align: auto }
        \\.e { vertical-align: text-before-edge } .f { alignment-baseline: top } .g { alignment-baseline: middle central } .h { baseline-shift: baseline }
        \\.i { baseline-shift: 1px 2px } .j { baseline-source: first last } .k { dominant-baseline: baseline } .l { vertical-align: 3 }
    );
    try expectReasons(invalid, &@as([12]Unmapped.Reason, @splat(.value)));
}

test "a class goes over another's vertical-align by the longhands it sets, and a cell sits by the two" {
    const VerticalAlign = inline_layout.VerticalAlign;
    const app = comptime sheet(
        \\.a { vertical-align: last middle 3px } .top { baseline-shift: top } .hanging { alignment-baseline: hanging } .first { baseline-source: first } .whole { vertical-align: sub }
        \\.apart { alignment-baseline: middle; baseline-source: first } .unset { vertical-align: last middle top; baseline-shift: var(--none) }
    );
    const top = app.class("a").with(app.class("top"));
    try std.testing.expectEqual(VerticalAlign{ .alignment = .middle, .shift = .top, .source = .last }, top.line.vertical_align.?);
    try std.testing.expectEqual(style.VerticalAlign.middle, app.class("a").box.vertical_align);
    try std.testing.expectEqual(style.VerticalAlign.top, top.box.vertical_align);
    try std.testing.expectEqual(style.VerticalAlign.middle, app.class("a").with(app.class("first")).box.vertical_align);
    try std.testing.expectEqual(VerticalAlign{ .alignment = .hanging, .source = .first }, app.class("hanging").with(app.class("first")).line.vertical_align.?);
    try std.testing.expectEqual(VerticalAlign.sub, top.with(app.class("whole")).line.vertical_align.?);
    // A cell reads what the class set before its last longhand too.
    try std.testing.expectEqual(style.VerticalAlign.middle, app.class("apart").box.vertical_align);
    try std.testing.expectEqual(VerticalAlign{ .alignment = .middle, .source = .last }, app.class("unset").line.vertical_align.?);
}

test "minimums, maximums, aspect-ratio and box-sizing" {
    const app = comptime sheet(
        \\.a { min-width: 10px; max-width: 50%; min-height: auto; max-height: none; aspect-ratio: 16 / 9; box-sizing: content-box }
        \\.b { aspect-ratio: auto 2; box-sizing: border-box; min-width: 0 }
        \\.c { aspect-ratio: auto } .d { aspect-ratio: 0 / 1 }
        \\.e { min-width: -1px; max-width: auto; min-height: min-content; aspect-ratio: 1 / 2 / 3 }
    );
    const a = app.class("a").box;
    try expectSome(style.Length, .{ .fixed = 10 }, a.min_width);
    try expectSome(style.Length, .{ .percent = 0.5 }, a.max_width);
    try expectSome(style.Length, .auto, a.min_height);
    try expectSome(style.Length, .auto, a.max_height);
    try std.testing.expectApproxEqAbs(16.0 / 9.0, a.aspect_ratio.?, 1e-6);
    try expectSome(style.BoxSizing, .content_box, a.box_sizing);
    try expectSome(f32, 2, app.class("b").box.aspect_ratio);
    try expectSome(style.BoxSizing, .border_box, app.class("b").box.box_sizing);
    try expectSome(style.Length, .{ .fixed = 0 }, app.class("b").box.min_width);
    try expectSome(f32, 0, app.class("c").box.aspect_ratio);
    try expectSome(f32, 0, app.class("d").box.aspect_ratio);
    try expectSome(style.Length, .min_content, app.class("e").box.min_height);
    try expectReasons(app, &.{ .value, .value, .value });
}

test "a grid's templates, auto tracks and gutters compose into its template" {
    const app = comptime sheet(
        \\.g {
        \\  display: grid;
        \\  grid-template-columns: [full-start] 80px repeat(2, [col] minmax(10px, 1fr)) fit-content(30%) [full-end];
        \\  grid-template-rows: auto 20% min-content;
        \\  grid-template-areas: "head head" "nav main";
        \\  grid-auto-columns: 10px max-content;
        \\  grid-auto-rows: 1fr;
        \\  grid-auto-flow: dense column;
        \\  gap: 4px 6px;
        \\  justify-items: end;
        \\  align-items: center;
        \\  justify-content: space-between;
        \\  align-content: stretch;
        \\}
        \\.fill { display: grid; grid-template-columns: repeat(auto-fill, 50px) }
        \\.sub { display: grid; grid-template-columns: subgrid [a] [b c] }
    );
    const written: grid.Template = .{
        .columns = &.{
            .{ .names = &.{"full-start"} },
            .{ .track = .fixed(80) },
            .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{ .{ .names = &.{"col"} }, .{ .track = .minmax(.{ .fixed = 10 }, .{ .fr = 1 }) } } } },
            .{ .track = .fitContent(.{ .percent = 0.3 }) },
            .{ .names = &.{"full-end"} },
        },
        .rows = &.{ .{ .track = .auto }, .{ .track = .percent(0.2) }, .{ .track = .min_content } },
        .areas = &.{ "head head", "nav main" },
        .auto_columns = &.{ .fixed(10), .max_content },
        .auto_rows = &.{.fr(1)},
        .flow = .column,
        .is_dense = true,
        .row_gap = .{ .fixed = 4 },
        .column_gap = .{ .fixed = 6 },
        .justify_items = .end,
        .align_items = .center,
        .justify_content = .space_between,
        .align_content = .stretch,
    };
    try std.testing.expectEqualDeep(written, app.class("g").box.grid.?.?.*);
    try expectSome(style.Display, .flex, app.class("g").box.display);
    const fill = app.class("fill").box.grid.?.?.columns;
    try std.testing.expectEqual(grid.Repeat.Count.auto_fill, fill[0].repeat.count);
    const sub = app.class("sub").box;
    try expectSome(grid.Axes, .{ .columns = true }, sub.subgrid);
    try std.testing.expectEqualDeep(&[_]grid.TrackPart{ .{ .names = &.{"a"} }, .{ .names = &.{ "b", "c" } } }, sub.grid.?.?.columns);
    try expectReasons(app, &.{});
}

test "repeat() names the lines of a subgrid, and a track list holds a track (css-grid-2 §subgrid-listing, §track-sizing)" {
    const app = comptime sheet(
        \\.sub { display: grid; grid-template-columns: subgrid [a] repeat(auto-fill, [b] [c d]) repeat(2, [z]) }
        \\.fit { display: grid; grid-template-columns: subgrid repeat(auto-fit, [a]) }
        \\.twice { display: grid; grid-template-columns: subgrid repeat(auto-fill, [a]) repeat(auto-fill, [b]) }
        \\.track { display: grid; grid-template-columns: subgrid repeat(2, [a] 10px) }
        \\.names { display: grid; grid-template-columns: [a] [b] }
        \\.repeated { display: grid; grid-template-columns: 10px repeat(2, [a]) }
        \\.filled { display: grid; grid-template-columns: repeat(auto-fill, 10px) repeat(auto-fit, 20px) }
        \\.beside { display: grid; grid-template-columns: minmax(auto, 10px) repeat(auto-fill, auto) repeat(2, 1fr) }
        \\.fixed { display: grid; grid-template-columns: minmax(10px, 1fr) repeat(auto-fill, auto) minmax(auto, 10px) }
    );
    const sub = app.class("sub").box;
    try expectSome(grid.Axes, .{ .columns = true }, sub.subgrid);
    try std.testing.expectEqualDeep(&[_]grid.TrackPart{
        .{ .names = &.{"a"} },
        .{ .repeat = .{ .count = .auto_fill, .parts = &.{ .{ .names = &.{"b"} }, .{ .names = &.{ "c", "d" } } } } },
        .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{.{ .names = &.{"z"} }} } },
    }, sub.grid.?.?.columns);
    try std.testing.expectEqual(3, app.class("fixed").box.grid.?.?.columns.len);
    try expectReasons(app, &.{ .value, .value, .value, .value, .value, .value, .value });
}

test "a grid tells normal from a gap of zero, and keeps a length beside a share (css-align-3 §8.1, css-grid-2 §9)" {
    const app = comptime sheet(
        \\.normal { display: grid }
        \\.zero { display: grid; gap: 0 }
        \\.share { display: grid; gap: 10% }
        \\.mixed { display: grid; gap: calc(10% + 5px) }
    );
    const expected = [_]struct { []const u8, grid.Length }{
        .{ "normal", .auto },
        .{ "zero", .zero },
        .{ "share", .{ .percent = 0.1 } },
        .{ "mixed", .{ .mixed = .{ .percent = 0.1, .px = 5 } } },
    };
    inline for (expected) |case| {
        const template = app.class(case[0]).box.grid.?.?;
        try std.testing.expectEqual(case[1], template.column_gap);
        try std.testing.expectEqual(case[1], template.row_gap);
    }
}

test "grid-template and grid set what their longhands set" {
    const app = comptime sheet(
        \\.long { display: grid; grid-template-rows: [top] 30px [mid] auto [bottom]; grid-template-columns: 1fr 2fr; grid-template-areas: "a b" "c d" }
        \\.short { display: grid; grid-template: [top] "a b" 30px [mid] "c d" [bottom] / 1fr 2fr }
        \\.split { display: grid; grid-template: 10px 20px / 1fr }
        \\.none { display: grid; grid-template: none }
        \\.whole { display: grid; grid: 10px / auto-flow dense 40px }
        \\.columns { display: grid; grid: auto-flow / 1fr 1fr }
        \\.areas { display: grid; grid: "x" 5px / 7px }
    );
    try std.testing.expectEqualDeep(app.class("long").box.grid.?.?.*, app.class("short").box.grid.?.?.*);
    const split = app.class("split").box.grid.?.?;
    try std.testing.expectEqualDeep(&[_]grid.TrackPart{ .{ .track = .fixed(10) }, .{ .track = .fixed(20) } }, split.rows);
    try std.testing.expectEqualDeep(&[_]grid.TrackPart{.{ .track = .fr(1) }}, split.columns);
    try std.testing.expectEqualDeep(grid.Template{ .column_gap = .auto, .row_gap = .auto }, app.class("none").box.grid.?.?.*);
    const whole = app.class("whole").box.grid.?.?;
    try std.testing.expectEqual(grid.Flow.column, whole.flow);
    try std.testing.expect(whole.is_dense);
    try std.testing.expectEqualDeep(&[_]grid.TrackSize{.fixed(40)}, whole.auto_columns);
    const columns = app.class("columns").box.grid.?.?;
    try std.testing.expectEqual(grid.Flow.row, columns.flow);
    try std.testing.expectEqual(2, columns.columns.len);
    try std.testing.expectEqualDeep(&[_][]const u8{"x"}, app.class("areas").box.grid.?.?.areas);
    try expectReasons(app, &.{});
}

test "a container of grid-lanes takes its direction, packing and tolerance (css-grid-3 §grid-lanes-direction-property)" {
    const app = comptime sheet(
        \\.plain { font-size: 20px; display: grid-lanes; grid-template-rows: 10px }
        \\.whole { display: inline grid-lanes; grid-lanes-direction: row track-reverse fill-reverse; grid-lanes-pack: dense; fit-tolerance: calc(10% + 4px) }
        \\.infinite { display: inline-grid-lanes; grid-lanes-direction: column; fit-tolerance: infinite; align-items: flow-end; justify-items: safe flow-end; align-content: flow-start }
        \\.grid { display: grid; grid-lanes-pack: dense }
    );
    // The size of a font that the class does not know is the cascade's.
    try expectReasons(app, &.{ .context, .context });
    const plain = app.class("plain").box.grid.?.?;
    try std.testing.expectEqualDeep(grid.Lanes{ .tolerance = .{ .fixed = 20 }, .is_tolerance_normal = true }, plain.lanes.?);
    try std.testing.expectEqual(grid.Axis.horizontal, plain.stackingAxis(.{}).?);
    try std.testing.expectEqual(grid.Axis.vertical, plain.stackingAxis(.{ .columns = true }).?);
    const turned = plain.turned(.{}, false);
    try std.testing.expectEqual(grid.Axis.vertical, turned.stackingAxis(.{}).?);
    const whole = app.class("whole").box;
    try std.testing.expectEqual(style.Display.inline_flex, whole.display.?);
    try std.testing.expectEqualDeep(grid.Lanes{
        .direction = .row,
        .is_fill_reversed = true,
        .is_track_reversed = true,
        .is_dense = true,
        .tolerance = .{ .mixed = .{ .percent = 0.1, .px = 4 } },
    }, whole.grid.?.?.lanes.?);
    const infinite = app.class("infinite").box.grid.?.?;
    try std.testing.expectEqualDeep(grid.Lanes{ .direction = .column, .tolerance = .auto }, infinite.lanes.?);
    try std.testing.expectEqual(grid.SelfAlignment.flow_end, infinite.align_items);
    try std.testing.expectEqual(grid.SelfAlignment.flow_end_safe, infinite.justify_items);
    try std.testing.expectEqual(grid.ContentAlignment.flow_start, infinite.align_content);
    try std.testing.expectEqual(null, app.class("grid").box.grid.?.?.lanes);
}

test "the grid-lanes shorthand puts its tracks along the grid axis (css-grid-3 §grid-lanes-shorthand)" {
    const app = comptime sheet(
        \\.rows { display: grid; grid-lanes: "b b a" 1fr repeat(2, [x] 2fr) row fill-reverse }
        \\.columns { display: grid; grid-lanes: column 10px minmax(1px, auto) "b a" }
        \\.tracks { display: grid; grid-template-rows: 5px; grid-lanes: 10px }
        \\.none { display: grid; grid-lanes: none }
        \\.two { grid-lanes: "a a" "b b" 10px 20px }
        \\.normal { grid-lanes: 1px normal fill-reverse }
        \\.lines { grid-lanes: [] normal }
        \\.twice { grid-lanes-direction: row fill-reverse fill-reverse }
        \\.less { fit-tolerance: -1px }
        \\.auto { fit-tolerance: auto }
    );
    try expectReasons(app, &.{ .value, .value, .value, .value, .value, .value });
    const rows = app.classes[0].longhands;
    try std.testing.expectEqualDeep(LanesDirection{ .direction = .row, .is_fill_reversed = true }, rows.grid_lanes_direction.?);
    try std.testing.expectEqual(2, rows.grid_template_rows.?.parts.len);
    try std.testing.expectEqual(0, rows.grid_template_columns.?.parts.len);
    try std.testing.expectEqualDeep(&[_][]const u8{ "b", "b", "a" }, rows.grid_template_areas.?);
    const columns = app.classes[1].longhands;
    try std.testing.expectEqualDeep(&[_]grid.TrackPart{ .{ .track = .fixed(10) }, .{ .track = .minmax(.{ .fixed = 1 }, .auto) } }, columns.grid_template_columns.?.parts);
    try std.testing.expectEqualDeep(&[_][]const u8{"b a"}, columns.grid_template_areas.?);
    const tracks = app.classes[2].longhands;
    try std.testing.expectEqualDeep(LanesDirection{ .direction = .column }, tracks.grid_lanes_direction.?);
    try std.testing.expectEqual(0, tracks.grid_template_rows.?.parts.len);
    try std.testing.expectEqualDeep(LanesDirection{ .direction = .column }, app.classes[3].longhands.grid_lanes_direction.?);
}

test "a grid item's placement and its shorthands" {
    const app = comptime sheet(
        \\.a { grid-column: 1 / 3; grid-row: span 2 / -1 }
        \\.b { grid-area: main } .c { grid-area: 2 / side / auto / span 3 }
        \\.d { grid-column-start: 2 col; grid-column-end: span col; grid-row-start: head }
        \\.e { grid-column: 0 } .f { grid-row: span 0 } .g { grid-column: auto / auto / auto }
    );
    try expectSomeDeep(grid.Placement, .lines(1, 3), app.class("a").box.grid_column.?.?.*);
    try expectSomeDeep(grid.Placement, .{ .start = .{ .span = .{ .count = 2 } }, .end = .{ .nth = .{ .index = -1 } } }, app.class("a").box.grid_row.?.?.*);
    // A name left out of `grid-area` repeats the name across from it.
    try expectSomeDeep(grid.Placement, .named("main"), app.class("b").box.grid_row.?.?.*);
    try expectSomeDeep(grid.Placement, .named("main"), app.class("b").box.grid_column.?.?.*);
    try expectSomeDeep(grid.Placement, .{ .start = .{ .nth = .{ .index = 2 } } }, app.class("c").box.grid_row.?.?.*);
    try expectSomeDeep(grid.Placement, .{ .start = .{ .ident = "side" }, .end = .{ .span = .{ .count = 3 } } }, app.class("c").box.grid_column.?.?.*);
    try std.testing.expectEqualDeep(grid.Placement{ .start = .{ .nth = .{ .index = 2, .name = "col" } }, .end = .{ .span = .{ .name = "col" } } }, app.class("d").box.grid_column.?.?.*);
    try std.testing.expectEqualDeep(grid.Placement{ .start = .{ .ident = "head" } }, app.class("d").box.grid_row.?.?.*);
    try expectReasons(app, &.{ .value, .value, .value });
}

test "a grid's longhands wait for a class that makes a grid" {
    const app = comptime sheet(
        \\.cols { grid-template-columns: 1fr 1fr; justify-items: center }
        \\.flat { display: block; grid-auto-flow: column }
        \\.items { align-items: center; justify-content: center }
    );
    try std.testing.expectEqual(null, app.class("cols").box.grid);
    try expectReasons(app, &.{ .context, .context, .context });
    // What a flex container reads of the alignment applies, and the grid's
    // part waits in the longhands.
    try expectSome(style.AlignCross, .center_unsafe, app.class("items").box.align_cross);
    try std.testing.expectEqual(grid.SelfAlignment.center, app.classes[2].longhands.grid_align_items.?);
}

test "columns takes a count and a width in either order, and its 0 is a width (css-multicol-1 §3.3)" {
    const app = comptime sheet(
        \\.a { columns: 3 100px } .b { columns: 100px 3 } .c { columns: 0 } .d { columns: auto }
        \\.e { columns: calc(0) } .f { column-count: 0 } .g { columns: -1 }
    );
    const Case = struct { ?f32, i32 };
    // A math function comes to the least count (css-values-4 §calc-range).
    for ([_]Case{ .{ 100, 3 }, .{ 100, 3 }, .{ 0, 0 }, .{ null, 0 }, .{ null, 1 } }, app.classes[0..5]) |expected, class| {
        try std.testing.expectEqual(expected, .{ class.longhands.column_width.?, class.longhands.column_count.? });
    }
    // The first five wait for a class that makes a block.
    try expectReasons(app, &.{ .context, .context, .context, .context, .context, .value, .value });
}

test "transform composes its functions into the box's matrix" {
    const app = comptime sheet(
        \\.list { transform: translate(10px, 20px) rotate(90deg) scale(2) }
        \\.three { transform: perspective(400px) rotateY(45deg) translateZ(1in) }
        \\.matrix { transform: matrix(1, 2, 3, 4, 5, 6) }
        \\.cube { transform: matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 7, 8, 9, 1) }
        \\.axis { transform: rotate3d(0, 0, 2, 0.25turn) skewX(45deg) scaleY(50%) }
        \\.none { transform: none }
        \\.percent { transform: scale(2) translateX(50%) rotate(90deg) translate(10px, calc(5px - 100%)) }
        \\.bad { transform: rotate(10px) }
    );
    const Mat4 = space.Mat4;
    const radians = std.math.pi / 180.0;
    const list = Mat4.translation(.{ .x = 10, .y = 20, .z = 0 }).times(.rotationZ(90 * radians)).times(.scaling(.{ .x = 2, .y = 2, .z = 1 }));
    try expectMatrix(list, app.class("list").box.transform.?.?);
    const three = Mat4.perspective(400).times(.rotationY(45 * radians)).times(.translation(.{ .x = 0, .y = 0, .z = 96 }));
    try expectMatrix(three, app.class("three").box.transform.?.?);
    var matrix: Mat4 = .identity;
    matrix.r0 = .{ .x = 1, .y = 3, .z = 0, .w = 5 };
    matrix.r1 = .{ .x = 2, .y = 4, .z = 0, .w = 6 };
    try expectMatrix(matrix, app.class("matrix").box.transform.?.?);
    try expectMatrix(Mat4.translation(.{ .x = 7, .y = 8, .z = 9 }), app.class("cube").box.transform.?.?);
    var skew: Mat4 = .identity;
    skew.r0.y = 1;
    const axis = Mat4.rotationZ(90 * radians).times(skew).times(.scaling(.{ .x = 1, .y = 0.5, .z = 1 }));
    try expectMatrix(axis, app.class("axis").box.transform.?.?);
    try std.testing.expectEqual(@as(?Mat4, null), app.class("none").box.transform.?);
    // A percentage of a translation is of the box's size.
    const percent = app.classes[6].longhands.sized_transform.?;
    const turned = Mat4.scaling(.{ .x = 2, .y = 2, .z = 1 }).times(.translation(.{ .x = 40, .y = 0, .z = 0 })).times(.rotationZ(90 * radians)).times(.translation(.{ .x = 10, .y = -25, .z = 0 }));
    try expectMatrix(turned, percent.matrix(.{ .w = 80, .h = 30 }));
    try expectReasons(app, &.{ .context, .value });
}

test "the origins, the perspective, the transform style and the back face" {
    const app = comptime sheet(
        \\.a { transform-origin: left top; perspective-origin: 25% 75%; perspective: 500px; transform-style: preserve-3d; backface-visibility: hidden }
        \\.b { transform-origin: bottom right 10px; perspective-origin: top; perspective: none }
        \\.c { transform-origin: 30% center 2px; perspective: 0 }
        \\.d { transform-origin: 10px 20px; perspective-origin: right 10px top 20% }
        \\.e { transform-origin: calc(50% + 4px) bottom; transform-origin: top 5px }
        \\.f { transform-origin: left }
    );
    const a = app.class("a").box;
    try expectSome(style.Origin, .{ .x = 0, .y = 0 }, a.transform_origin);
    try expectSome(style.Origin, .{ .x = 0.25, .y = 0.75 }, a.perspective_origin);
    try expectSome(?f32, 500, a.perspective);
    try expectSome(style.TransformStyle, .preserve_3d, a.transform_style);
    try expectSome(style.BackfaceVisibility, .hidden, a.backface_visibility);
    const b = app.class("b").box;
    try expectSome(style.Origin, .{ .x = 1, .y = 1, .z = 10 }, b.transform_origin);
    try expectSome(style.Origin, .{ .x = 0.5, .y = 0 }, b.perspective_origin);
    try expectSome(?f32, null, b.perspective);
    try expectSome(style.Origin, .{ .x = 0.3, .y = 0.5, .z = 2 }, app.class("c").box.transform_origin);
    // A perspective is 1px at least.
    try expectSome(?f32, 1, app.class("c").box.perspective);
    // Lengths go beside the shares of the box, and a value that does not
    // read, as a length on the axis of `top`, leaves the one before it.
    const d = app.class("d").box;
    try expectSome(style.Origin, .{ .x = 0, .y = 0 }, d.transform_origin);
    try std.testing.expectEqual(style.paint.AnyPosition{ .x = .pixels(10), .y = .pixels(20) }, lengthsOf(d).transform_origin.?.*);
    try expectSome(style.Origin, .{ .x = 1, .y = 0.2 }, d.perspective_origin);
    try std.testing.expectEqual(style.paint.Distance{ .px = -10, .percent = 1 }, lengthsOf(d).perspective_origin.?.x.distance);
    const e = app.class("e").box;
    try expectSome(style.Origin, .{ .x = 0.5, .y = 1 }, e.transform_origin);
    try std.testing.expectEqual(style.paint.Distance{ .px = 4, .percent = 0.5 }, lengthsOf(e).transform_origin.?.x.distance);
    const merged = comptime lengthsOf(app.class("d").with(app.class("f")).box);
    try std.testing.expectEqual(null, merged.transform_origin);
    try std.testing.expectEqual(-10, merged.perspective_origin.?.x.distance.px);
    try expectReasons(app, &.{.value});
}

test "overflow maps onto clip and scroll" {
    const app = comptime sheet(
        \\.hidden { overflow: hidden } .auto { overflow: auto } .x { overflow-x: scroll } .y { overflow: clip scroll }
        \\.visible { overflow: visible } .clip { overflow: clip } .half { overflow-x: clip }
    );
    const Expected = struct { []const u8, bool, style.Scroll };
    inline for ([_]Expected{
        .{ "hidden", true, .none },   .{ "auto", true, .both }, .{ "x", true, .both },    .{ "y", true, .vertical },
        .{ "visible", false, .none }, .{ "clip", true, .none }, .{ "half", true, .none },
    }) |expected| {
        try expectSome(bool, expected[1], app.class(expected[0]).box.clip);
        try expectSome(style.Scroll, expected[2], app.class(expected[0]).box.scroll);
    }
    // `visible` beside a scroll container scrolls as `auto`.
    try expectReasons(app, &.{});
}

test "a sheet of layout compiled at run time equals the same sheet compiled in the compiler" {
    const source =
        \\.g { display: grid; grid-template: "a b" 20px / 1fr repeat(2, [x] 10px); gap: 3px; grid-auto-flow: dense }
        \\.i { grid-area: a; margin: 1px auto; flex: 2; transform: rotate(30deg) translate(1em, 2px); font-size: 10px; overflow: hidden auto }
    ;
    const at_compile_time = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    for (at_compile_time.classes, at_run_time.classes) |expected, actual| {
        try std.testing.expectEqualDeep(expected.class, actual.class);
        try std.testing.expectEqualDeep(expected.longhands, actual.longhands);
    }
    try std.testing.expectEqual(0, at_run_time.unmapped.len);
}

fn expectMatrix(expected: space.Mat4, actual: space.Mat4) !void {
    const rows = [_][2]space.Vec4{ .{ expected.r0, actual.r0 }, .{ expected.r1, actual.r1 }, .{ expected.r2, actual.r2 }, .{ expected.r3, actual.r3 } };
    for (rows) |row| {
        inline for (.{ "x", "y", "z", "w" }) |name| try std.testing.expectApproxEqAbs(@field(row[0], name), @field(row[1], name), 1e-5);
    }
}

test "position, the insets and their shorthands, and z-index" {
    const app = comptime sheet(
        \\.a { position: relative; top: 4px; left: -10% } .b { position: absolute; inset: 0 } .c { position: sticky; inset: 1px 2px }
        \\.d { position: fixed; inset-block: 5px auto; inset-inline-start: 3px; z-index: -2 } .e { z-index: auto; inset: 1px 2px 3px }
        \\.f { position: float; z-index: 1.5; top: none }
    );
    try expectSome(style.Position, .relative, app.class("a").box.position);
    try expectSome(style.Inset, .{ .top = .{ .fixed = 4 }, .left = .{ .percent = -0.1 } }, app.class("a").box.inset.?.?.*);
    try expectSome(style.Position, .absolute, app.class("b").box.position);
    try expectSome(style.Inset, .zero, app.class("b").box.inset.?.?.*);
    try expectSome(style.Position, .sticky, app.class("c").box.position);
    try expectSome(style.Inset, .{ .top = .{ .fixed = 1 }, .right = .{ .fixed = 2 }, .bottom = .{ .fixed = 1 }, .left = .{ .fixed = 2 } }, app.class("c").box.inset.?.?.*);
    try expectSome(style.Position, .fixed, app.class("d").box.position);
    try expectSome(style.Inset, .{ .top = .{ .fixed = 5 }, .left = .{ .fixed = 3 } }, app.class("d").box.inset.?.?.*);
    try expectSome(?i32, -2, app.class("d").box.z_index);
    try expectSome(?i32, null, app.class("e").box.z_index);
    try expectSome(style.Inset, .{ .top = .{ .fixed = 1 }, .right = .{ .fixed = 2 }, .bottom = .{ .fixed = 3 }, .left = .{ .fixed = 2 } }, app.class("e").box.inset.?.?.*);
    try expectReasons(app, &.{ .value, .value, .value });
}

test "an integer past 32 bits is the nearest one that fits (css-values-4 §5.1)" {
    const app = comptime sheet(
        \\.a { z-index: -2147483649 } .b { z-index: 2147483648 } .c { z-index: 99999999999 } .d { order: -99999999999 }
    );
    try expectSome(?i32, std.math.minInt(i32), app.class("a").box.z_index);
    try expectSome(?i32, std.math.maxInt(i32), app.class("b").box.z_index);
    try expectSome(?i32, std.math.maxInt(i32), app.class("c").box.z_index);
    try expectSome(i32, std.math.minInt(i32), app.class("d").box.order);
    try expectReasons(app, &.{});
}

test "float and clear, with the logical keywords of css-logical-1" {
    const app = comptime sheet(
        \\.a { float: left; clear: both } .b { float: inline-end; clear: inline-start } .c { float: none; clear: right }
        \\.d { float: center; clear: top }
    );
    try expectSome(style.Float, .left, app.class("a").box.float);
    try expectSome(style.Clear, .both, app.class("a").box.clear);
    try expectSome(style.Float, .right, app.class("b").box.float);
    try expectSome(style.Clear, .left, app.class("b").box.clear);
    try expectSome(style.Float, .none, app.class("c").box.float);
    try expectSome(style.Clear, .right, app.class("c").box.clear);
    try expectReasons(app, &.{ .value, .value });
}

test "a calc() of a length and a percentage places and sizes a layer and centers a gradient" {
    const compiled = comptime sheet(
        \\.layer { background: linear-gradient(red, blue) calc(50px + 50%) calc(100% - 30px) / calc(10px - 50%) auto }
        \\.center { background: radial-gradient(circle at calc(50px + 50%) 10px, red, blue) }
    );
    const layer = compiled.class("layer").box.backgrounds.?[0];
    try std.testing.expectEqual(style.paint.Position{ .x = .{ .px = 50, .percent = 0.5 }, .y = .{ .px = -30, .percent = 1 } }, layer.position);
    try std.testing.expectEqual(style.paint.LayerLength{ .length = .{ .px = 10, .percent = -0.5 } }, layer.size.size.width);
    try std.testing.expectEqual(style.Distance{ .px = 50, .percent = 0.5 }, compiled.class("center").box.backgrounds.?[0].image.radial.center.x);
    try expectReasons(compiled, &.{});
}

test "a math function that is no sum sizes a layer, in the shorthand too (css-values-4 §10.9)" {
    const compiled = comptime sheet(
        \\.size { background-image: linear-gradient(red, blue), linear-gradient(red, blue); background-size: min(100%, 300px) max(50%, 20px), clamp(10px, 50%, 90px) }
        \\.short { background: linear-gradient(red, blue) 0 0 / auto calc(100% / round(up, 100% / 110px)) no-repeat }
        \\.sum { background-image: linear-gradient(red, blue); background-size: min(10px, 20px) calc(100% - 30px) }
    );
    try expectReasons(compiled, &.{});
    const layers = compiled.class("size").box.backgrounds.?;
    const first = layers[0].size.size;
    try std.testing.expectEqual(.{ 200, 300 }, .{ first.width.resolve(200).?, first.width.resolve(400).? });
    try std.testing.expectEqual(.{ 20, 50 }, .{ first.height.resolve(30).?, first.height.resolve(100).? });
    try std.testing.expectEqual(90, layers[1].size.size.width.resolve(400).?);
    try std.testing.expectEqual(null, layers[1].size.size.height.resolve(400));
    const short = compiled.class("short").box.backgrounds.?[0].size.size;
    try std.testing.expectEqual(style.paint.LayerLength.auto, short.width);
    try std.testing.expectEqual(100, short.height.resolve(400).?);
    const sum = compiled.class("sum").box.backgrounds.?[0].size.size;
    try std.testing.expectEqual(style.paint.LayerLength{ .length = .pixels(10) }, sum.width);
    try std.testing.expectEqual(style.paint.LayerLength{ .length = .{ .px = -30, .percent = 1 } }, sum.height);
}

test "a class places a background by where the axes of its flow start (css-backgrounds-4 §background-position-longhands)" {
    const app = comptime sheet(".a { background-image: linear-gradient(red, blue); background-position-x: x-start 4px; background-position-y: y-end }");
    try std.testing.expectEqual(0, app.unmapped.len);
    const ltr = app.class("a").box.backgrounds.?[0].position;
    try std.testing.expectEqual(style.paint.Position{ .x = .pixels(4), .y = .share(1) }, ltr);
    const rtl = app.classIn("a", .right_to_left).box.backgrounds.?[0].position;
    try std.testing.expectEqual(style.paint.Position{ .x = .{ .px = -4, .percent = 1 }, .y = .share(1) }, rtl);
    const far = app.classFlowing("a", .far).box.backgrounds.?[0].position;
    try std.testing.expectEqual(style.paint.Position{ .x = .{ .px = -4, .percent = 1 }, .y = .{} }, far);
}

test "a math function that is no sum places a layer, by how much its area is larger or smaller (css-backgrounds-3 §background-position)" {
    const compiled = comptime sheet(
        \\.both { background-image: linear-gradient(red, blue), linear-gradient(red, blue); background-position: min(0%, 100%) 4px, max(10%, 20px) bottom }
        \\.axes { background-image: linear-gradient(red, blue); background-position-x: left max(0%, 100%); background-position-y: min(0%, 100%) }
        \\.short { background: linear-gradient(red, blue) center min(50%, 30px) / 20px 20px no-repeat }
        \\.edge { background-image: linear-gradient(red, blue); background-position: right min(10%, 20px) bottom max(50%, 30px) }
        \\.far { background-image: linear-gradient(red, blue); background-position-x: right min(10%, 20px); background-position-y: 0 }
        \\.sum { background-image: linear-gradient(red, blue); background-position: min(10px, 20px) 0 }
        \\.blank { background-image: none; background-position: min(0%, 100%) 0; background-clip: content-box }
    );
    try std.testing.expectEqual(0, compiled.unmapped.len);
    const both = compiled.class("both").box.backgrounds.?;
    const first = both[0].image.composed.placed;
    try std.testing.expectEqual(2, first.image.linear.stops.len);
    try std.testing.expectEqual(.{ 0, -50, 4 }, .{ first.position.x.resolve(50), first.position.x.resolve(-50), first.position.y.resolve(-50) });
    const second = both[1].image.composed.placed.position;
    try std.testing.expectEqual(.{ 40, 20, 100 }, .{ second.x.resolve(400), second.x.resolve(100), second.y.resolve(100) });
    const axes = compiled.class("axes").box.backgrounds.?[0].image.composed.placed.position;
    try std.testing.expectEqual(.{ 0, -50 }, .{ axes.x.resolve(-50), axes.y.resolve(-50) });
    const short = compiled.class("short").box.backgrounds.?[0].image.composed.placed.position;
    try std.testing.expectEqual(.{ 20, 30 }, .{ short.x.resolve(40), short.y.resolve(100) });
    const edge = compiled.class("edge").box.backgrounds.?[0].image.composed.placed.position;
    try std.testing.expectEqual(.{ 90, 380, 50, 10 }, .{ edge.x.resolve(100), edge.x.resolve(400), edge.y.resolve(100), edge.y.resolve(40) });
    try std.testing.expectEqual(90, compiled.class("far").box.backgrounds.?[0].image.composed.placed.position.x.resolve(100));
    const sum = compiled.class("sum").box.backgrounds.?[0];
    try std.testing.expectEqual(style.paint.Position{ .x = .pixels(10), .y = .{} }, sum.position);
    try std.testing.expect(sum.image == .linear);
    try std.testing.expect(compiled.class("blank").box.backgrounds.?[0].image == .none);
}

test "background layers, clip paths, masks, a border's sides and drop shadows map as css-backgrounds-3, css-images-3, css-masking-1 and filter-effects-1 read them" {
    const compiled = comptime sheet(
        \\.layers { background: radial-gradient(circle at 30% 40%, #ff0000, #0000ff 70%) 10px 20% / 20px auto repeat-x, conic-gradient(from 45deg, red, blue 25%) center no-repeat padding-box #00ff00 }
        \\.sized { background-image: linear-gradient(90deg, red, white 30%, blue); background-size: cover; background-position: right bottom; background-repeat: space round; background-clip: content-box; background-origin: border-box }
        \\.triangle { clip-path: polygon(50% 0, 100% 100%, 0 100%) }
        \\.inset { clip-path: inset(4px 2px round 3px) }
        \\.rect { clip-path: rect(1px 75% auto 10%) }
        \\.placed { clip-path: xywh(1px 20% 30% 4px round 2px) }
        \\.later { background: repeat-x content-box #00ff00; background-image: radial-gradient(red, blue) }
        \\.oval { clip-path: ellipse(40% 30% at left top) }
        \\.round { clip-path: circle(farthest-side) }
        \\.masked { mask-image: linear-gradient(black, transparent); mask-size: 100% 50%; mask-repeat: no-repeat; mask-position: 0 100% }
        \\.sides { border-color: red green blue }
        \\.top { border: 3px solid #111111; border-top-color: #ff0000 }
        \\.shadow { filter: drop-shadow(2px -3px 4px #00000080) drop-shadow(#ff0000 1px 1px) }
    );
    try std.testing.expectEqual(0, compiled.unmapped.len);
    const layers = compiled.class("layers").box;
    try std.testing.expectEqual(Color.rgb(0x00ff00), layers.background.?);
    const two = layers.backgrounds.?;
    try std.testing.expectEqual(2, two.len);
    const radial = two[0].image.radial;
    try std.testing.expect(radial.circle);
    try std.testing.expectEqual(style.paint.Position{ .x = .share(0.3), .y = .share(0.4) }, radial.center);
    try std.testing.expectEqual(style.Distance.share(0.7), radial.stops[1].at.?);
    try std.testing.expectEqual(style.paint.Position{ .x = .pixels(10), .y = .share(0.2) }, two[0].position);
    try std.testing.expectEqual(style.paint.LayerSize{ .size = .{ .width = .{ .length = .pixels(20) }, .height = .auto } }, two[0].size);
    try std.testing.expectEqual(style.paint.Repeat.repeat, two[0].repeat_x);
    try std.testing.expectEqual(style.paint.Repeat.no_repeat, two[0].repeat_y);
    const conic = two[1].image.conic;
    try std.testing.expectEqual(45, conic.from);
    try std.testing.expectEqual(style.Distance.share(0.25), conic.stops[1].at.?);
    try std.testing.expectEqual(style.paint.BoxEdge.padding_box, two[1].clip);
    try std.testing.expectEqual(style.paint.Position.center, two[1].position);
    const sized = compiled.class("sized").box.backgrounds.?[0];
    try std.testing.expectEqual(3, sized.image.linear.stops.len);
    try std.testing.expectEqual(style.paint.LayerSize.cover, sized.size);
    try std.testing.expectEqual(style.paint.Position{ .x = .share(1), .y = .share(1) }, sized.position);
    try std.testing.expectEqual(style.paint.Repeat.space, sized.repeat_x);
    try std.testing.expectEqual(style.paint.Repeat.round, sized.repeat_y);
    try std.testing.expectEqual(style.paint.BoxEdge.content_box, sized.clip);
    try std.testing.expectEqual(style.paint.BoxEdge.border_box, sized.origin);
    try std.testing.expectEqual(3, compiled.class("triangle").box.clip_path.?.?.shape.?.polygon.points.len);
    const inset = compiled.class("inset").box.clip_path.?.?.shape.?.inset;
    try std.testing.expectEqual(style.Distance.pixels(2), inset.left);
    for (inset.radii) |radius| try std.testing.expectEqual(style.shape.Shape.CornerRadius{ .x = .pixels(3), .y = .pixels(3) }, radius);
    const rect = compiled.class("rect").box.clip_path.?.?.shape.?.inset;
    try std.testing.expectEqual([4]style.Distance{ .pixels(1), .share(0.25), .{}, .share(0.1) }, .{ rect.top, rect.right, rect.bottom, rect.left });
    const placed = compiled.class("placed").box.clip_path.?.?.shape.?.inset;
    try std.testing.expectEqual([4]style.Distance{ .share(0.2), .{ .px = -1, .percent = 0.7 }, .{ .px = -4, .percent = 0.8 }, .pixels(1) }, .{ placed.top, placed.right, placed.bottom, placed.left });
    for (placed.radii) |radius| try std.testing.expectEqual(style.shape.Shape.CornerRadius{ .x = .pixels(2), .y = .pixels(2) }, radius);
    const later = compiled.class("later").box.backgrounds.?[0];
    try std.testing.expectEqual(style.paint.Repeat.repeat, later.repeat_x);
    try std.testing.expectEqual(style.paint.Repeat.no_repeat, later.repeat_y);
    try std.testing.expectEqual(style.paint.BoxEdge.content_box, later.clip);
    const oval = compiled.class("oval").box.clip_path.?.?.shape.?.ellipse;
    try std.testing.expectEqual(style.shape.Radius{ .length = .share(0.4) }, oval.x);
    try std.testing.expectEqual(style.paint.Position.top_left, oval.center.?);
    try std.testing.expectEqual(style.shape.Radius.farthest_side, compiled.class("round").box.clip_path.?.?.shape.?.circle.radius);
    const mask = compiled.class("masked").box.images.?.?.mask[0];
    try std.testing.expectEqual(style.paint.Repeat.no_repeat, mask.repeat_y);
    try std.testing.expectEqual(style.paint.Position{ .x = .share(0), .y = .share(1) }, mask.position);
    try std.testing.expectEqual(style.paint.BoxEdge.border_box, mask.origin);
    // Three colors give the left side the right's, as `margin` does.
    const sides = compiled.class("sides").box.border;
    try std.testing.expectEqual(Color.rgb(0xff0000), sides.color.?);
    try std.testing.expectEqual(style.BorderColors{ .top = .rgb(0xff0000), .right = .rgb(0x008000), .bottom = .rgb(0x0000ff), .left = .rgb(0x008000) }, sides.colors.?.?);
    const top = compiled.class("top").box.border;
    try std.testing.expectEqual(Color.rgb(0x111111), top.color.?);
    try std.testing.expectEqual(Color.rgb(0xff0000), top.colors.?.?.top);
    try std.testing.expectEqual(Color.rgb(0x111111), top.colors.?.?.right);
    try std.testing.expectEqualSlices(style.Filter, &.{
        .{ .drop_shadow = .{ .offset = .{ .x = 2, .y = -3 }, .blur = 4, .color = .rgba(0x00000080) } },
        .{ .drop_shadow = .{ .offset = .{ .x = 1, .y = 1 }, .color = .rgb(0xff0000) } },
    }, compiled.class("shadow").box.filter.?);
}

test "image-set() keeps an option for each resolution, without those of a type zui does not decode (css-images-4 §image-set-notation)" {
    const compiled = comptime sheet(
        \\.a { background-image: image-set("a.png" 1x, url(b.png) type("image/png") calc(1x * 2), linear-gradient(red, blue) 192dpi) }
        \\.b { background-image: image-set("a.svg" type("image/svg+xml")) }
        \\.c { background: -webkit-image-set(url(c.png) 96dpi) no-repeat }
        \\.d { background-image: image-set("a.png" -1x) }
        \\.e { background-image: image-set("a.png" 1x 2x) }
        \\.f { background-image: image-set(image-set("a.png")) }
    );
    const options = compiled.class("a").box.backgrounds.?[0].image.set;
    try std.testing.expectEqual(2, options.len);
    try std.testing.expectEqualStrings("a.png", options[0].image.url);
    try std.testing.expectEqualStrings("b.png", options[1].image.url);
    try std.testing.expectEqual(2, options[1].resolution);
    try std.testing.expectEqual(0, compiled.class("b").box.backgrounds.?[0].image.set.len);
    try std.testing.expectEqualStrings("c.png", compiled.class("c").box.backgrounds.?[0].image.set[0].image.url);
    try expectReasons(compiled, &.{ .value, .value, .value });
}

test "a gradient of one stop and image() are one color, and a stop keeps a color that sRGB cannot hold" {
    const compiled = comptime sheet(
        \\.a { background-image: linear-gradient(to right, green 90%) } .b { background-image: image(rgb(0 128 0)) }
        \\.c { background-image: linear-gradient(red, lch(60% 60 170), rgb(none 255 0)) }
        \\.d { background-image: conic-gradient(red calc(90deg + 25%), blue) }
        \\.e { background-image: linear-gradient(red, 20%) }
    );
    const green: Color = .rgb(0x008000);
    try std.testing.expectEqualDeep(&[_]style.Stop{.{ .color = green, .at = .share(0.9) }}, compiled.class("a").box.backgrounds.?[0].image.linear.stops);
    try std.testing.expectEqualDeep(&[_]style.Stop{.{ .color = green }}, compiled.class("b").box.backgrounds.?[0].image.linear.stops);
    const mixed = compiled.class("c").box.backgrounds.?[0].image.linear;
    try std.testing.expectEqual(style.paint.Interpolation.oklab, mixed.interpolation);
    try std.testing.expectEqual(null, mixed.stops[0].exact);
    try std.testing.expectEqual(style.paint.ExactColor{ .space = .lch, .components = .{ 60, 60, 170 } }, mixed.stops[1].exact.?.*);
    try std.testing.expect(mixed.stops[2].exact.?.missing[0]);
    const conic = compiled.class("d").box.backgrounds.?[0].image.conic;
    try std.testing.expectEqual(style.Distance.pixels(180), conic.stops[0].at.?);
    try expectReasons(compiled, &.{.value});
}

test "a relative color among a gradient's stops mixes them in Oklab" {
    var parsed = try Sheet.parse(std.testing.allocator, ".a { background-image: linear-gradient(red, rgb(from lime r g b)) }", null);
    defer parsed.deinit(std.testing.allocator);
    var compiled = try compile(std.testing.allocator, &parsed);
    defer compiled.deinit(std.testing.allocator);
    try std.testing.expectEqual(style.paint.Interpolation.oklab, compiled.classes[0].class.box.backgrounds.?[0].image.linear.interpolation);
}

test "url() names a picture as a layer's image, quoted or not, and an escape in it waits for no copy" {
    const app = comptime sheet(
        \\.a { background-image: url(pictures/a.png), linear-gradient(red, blue) } .b { background: url( "b c.png" ) center / cover no-repeat #102030 }
        \\.c { mask-image: url('m.png') } .d { background-image: url(a\\62.png) }
    );
    const a = app.class("a").box.backgrounds.?;
    try std.testing.expectEqual(2, a.len);
    try std.testing.expectEqualStrings("pictures/a.png", a[0].image.url);
    const b = app.class("b").box;
    try std.testing.expectEqualStrings("b c.png", b.backgrounds.?[0].image.url);
    try std.testing.expectEqual(style.paint.LayerSize.cover, b.backgrounds.?[0].size);
    try expectSome(Color, .rgb(0x102030), b.background);
    try std.testing.expectEqualStrings("m.png", app.class("c").box.images.?.?.mask[0].image.url);
    try expectReasons(app, &.{.value});
}

test "border styles, outlines, blend modes and filters map as css-backgrounds-3, css-ui-4, compositing-1 and filter-effects-1 read them" {
    const compiled = comptime sheet(
        \\.dashed { border: 2px dashed #ff0000 }
        \\.sides { border-style: solid dotted double groove }
        \\.top { border-top-style: inset }
        \\.ring { outline: 3px dashed #00ff00; outline-offset: -2px }
        \\.mix { mix-blend-mode: color-dodge }
        \\.add { mix-blend-mode: plus-lighter }
        \\.gray { mix-blend-mode: luminosity }
        \\.apart { isolation: isolate }
        \\.both { isolation: isolate; mix-blend-mode: normal }
        \\.mixed { mix-blend-mode: multiply; isolation: isolate }
        \\.joined { isolation: isolate; isolation: auto }
        \\.soft { filter: blur(4px) brightness(150%) hue-rotate(0.25turn) grayscale() }
        \\.frost { backdrop-filter: blur(6px) saturate(2) }
        \\.plain { filter: none }
        \\.neck { filter: url(#neck) blur(2px) }
        \\.quoted { filter: url("#neck") }
    );
    try std.testing.expectEqual(0, compiled.unmapped.len);
    try std.testing.expectEqual(style.BorderStyles.all(.dashed), compiled.class("dashed").box.border.styles.?);
    try std.testing.expectEqual(style.BorderStyles{ .top = .solid, .right = .dotted, .bottom = .double, .left = .groove }, compiled.class("sides").box.border.styles.?);
    try std.testing.expectEqual(style.BorderStyles{ .top = .inset }, compiled.class("top").box.border.styles.?);
    try std.testing.expectEqual(style.Outline{ .width = 3, .style = .dashed, .color = .rgb(0x00ff00), .offset = -2 }, compiled.class("ring").box.outline.?.?.*);
    try std.testing.expectEqual(style.Blend.color_dodge, compiled.class("mix").box.blend.?);
    try std.testing.expectEqual(style.Blend.plus_lighter, compiled.class("add").box.blend.?);
    try std.testing.expectEqual(style.Blend.luminosity, compiled.class("gray").box.blend.?);
    try std.testing.expectEqual(style.Blend.isolate, compiled.class("apart").box.blend.?);
    try std.testing.expectEqual(style.Blend.isolate, compiled.class("both").box.blend.?);
    try std.testing.expectEqual(style.Blend.multiply, compiled.class("mixed").box.blend.?);
    try std.testing.expectEqual(style.Blend.normal, compiled.class("joined").box.blend.?);
    try std.testing.expectEqualSlices(style.Filter, &.{ .{ .blur = 4 }, .{ .brightness = 1.5 }, .{ .hue_rotate = 90 }, .{ .grayscale = 1 } }, compiled.class("soft").box.filter.?);
    try std.testing.expectEqualSlices(style.Filter, &.{ .{ .blur = 6 }, .{ .saturate = 2 } }, compiled.class("frost").box.backdrop_filter.?);
    try std.testing.expectEqual(0, compiled.class("plain").box.filter.?.len);
    const neck = compiled.class("neck").box.filter.?;
    try std.testing.expectEqualStrings("neck", neck[0].url);
    try std.testing.expectEqual(style.Filter{ .blur = 2 }, neck[1]);
    try std.testing.expectEqualStrings("neck", compiled.class("quoted").box.filter.?[0].url);
    // A URL of another document names no element of the window.
    const far = comptime sheet(".far { filter: url(filters.svg#neck) }");
    try std.testing.expectEqual(0, far.unmapped.len);
    try std.testing.expectEqualStrings("", far.class("far").box.filter.?[0].url);
    const amounts = comptime sheet(".whole { filter: invert(30%) contrast(calc(1.5 * 2)) sepia(calc(50% / 2)) saturate(calc(-1)) } .over { filter: grayscale(150%) invert(2) opacity(300%) sepia(calc(2)) contrast(2) } .below { filter: grayscale(-1) }");
    try std.testing.expectEqualSlices(style.Filter, &.{ .{ .invert = 0.3 }, .{ .contrast = 3 }, .{ .sepia = 0.25 }, .{ .saturate = 0 } }, amounts.class("whole").box.filter.?);
    try std.testing.expectEqualSlices(style.Filter, &.{ .{ .grayscale = 1 }, .{ .invert = 1 }, .{ .opacity = 1 }, .{ .sepia = 1 }, .{ .contrast = 2 } }, amounts.class("over").box.filter.?);
    try expectReasons(amounts, &.{.value});
}

/// Checks a class of `.a` with `.b` over it, as the test below compiles
/// them: each side and part that `.b` sets is its own, and the rest
/// stay `.a`'s.
fn expectSidesMerged(merged: Class) !void {
    const box = merged.box;
    try std.testing.expectEqual(style.Margin{ .top = .{ .fixed = 4 }, .right = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 }, .left = .{ .fixed = 10 } }, box.margin.?);
    try std.testing.expectEqual(geometry.Edges{ .top = 10, .right = 10, .bottom = 10, .left = 2 }, box.padding.?);
    try std.testing.expectEqual(geometry.Edges{ .top = 3, .right = 3, .bottom = 1, .left = 3 }, box.border.widths.?);
    try std.testing.expectEqual(style.Flex{ .grow = 2, .shrink = 0, .basis = .{ .fixed = 4 } }, box.flex.?);
}

test "a class that sets one side goes over another class on that side alone, at compile time and at run time" {
    const source =
        \\.a { margin: 10px; padding: 10px; border-width: 3px; flex: 2 3 4px }
        \\.b { margin-top: 4px; padding-inline-start: 2px; border-bottom-width: 1px; flex-shrink: 0 }
    ;
    const app = comptime sheet(source);
    try expectSidesMerged(comptime app.class("a").with(app.class("b")));
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    try expectSidesMerged(at_run_time.classes[0].class.with(at_run_time.classes[1].class));
    // A shorthand over a side sets every side.
    const whole = comptime sheet(".s { margin-top: 4px } .w { margin: 1px }");
    try std.testing.expectEqual(style.Margin.all(1), (comptime whole.class("s").with(whole.class("w"))).box.margin.?);
}

test "a var() that fails gives a class's property its initial value, or its inherited value for an inherited property (css-variables-1 §invalid-variables)" {
    const source =
        \\.a { padding: 10px; flex-direction: row; color: red; font-size: 20px }
        \\.b { padding: var(--none); flex-direction: var(--none); color: var(--none); font-size: var(--none) }
    ;
    const app = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    for ([_]Class{ comptime app.class("a").with(app.class("b")), at_run_time.classes[0].class.with(at_run_time.classes[1].class) }) |merged| {
        // `padding` and `flex-direction` are not inherited: their initial
        // values, 0 and `row`.
        try std.testing.expectEqual(geometry.Edges{}, merged.box.padding.?);
        try std.testing.expectEqual(style.Direction.row, merged.box.direction.?);
        // `color` and `font-size` inherit, so the class leaves them to the
        // element's parent, over `.a`'s.
        try std.testing.expectEqual(null, merged.text.color);
        try std.testing.expectEqual(null, merged.text.size);
    }
}

test "translate, rotate, scale and transform-box read into their longhands, each with none, and a value of none of them reads as nothing (css-transforms-2 §individual-transforms)" {
    const source =
        \\.t { translate: 10px 50% 2px; rotate: y 0.25turn; scale: 2 50%; transform-box: content-box }
        \\.a { translate: -16px; rotate: 0 1 0 45deg; scale: 3 }
        \\.b { rotate: 30deg z; translate: none; rotate: none; scale: none }
        \\.bad { translate: 1px 2px 3%; rotate: x y 10deg; scale: 1px; transform-box: padding-box }
    ;
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var compiled = try compile(std.testing.allocator, &parsed);
    defer compiled.deinit(std.testing.allocator);
    const t = compiled.classes[0].longhands;
    try std.testing.expectEqual(style.Translate{ .x = .pixels(10), .y = .share(0.5), .z = 2 }, t.translate.?.?);
    try std.testing.expectEqual(style.Rotate{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 90 }, t.rotate.?.?);
    try std.testing.expectEqual(style.Scale{ .x = 2, .y = 0.5 }, t.scale.?.?);
    try std.testing.expectEqual(style.TransformBox.content_box, t.transform_box.?);
    const a = compiled.classes[1].longhands;
    try std.testing.expectEqual(style.Translate{ .x = .pixels(-16) }, a.translate.?.?);
    try std.testing.expectEqual(style.Rotate{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 45 }, a.rotate.?.?);
    try std.testing.expectEqual(style.Scale{ .x = 3, .y = 3 }, a.scale.?.?);
    const b = compiled.classes[2].longhands;
    try std.testing.expectEqual(@as(?style.Translate, null), b.translate.?);
    try std.testing.expectEqual(@as(?style.Rotate, null), b.rotate.?);
    try std.testing.expectEqual(@as(?style.Scale, null), b.scale.?);
    const bad = compiled.classes[3].longhands;
    try std.testing.expectEqual(null, bad.translate);
    try std.testing.expectEqual(null, bad.rotate);
    try std.testing.expectEqual(null, bad.scale);
    try std.testing.expectEqual(null, bad.transform_box);
}

test "clip-path reads each basic shape with a box on either side of it, and a box alone (css-masking-1 §the-clip-path)" {
    const app = comptime sheet(
        \\.box { clip-path: content-box }
        \\.after { clip-path: xywh(1px 2px 50% 10px round 4px) margin-box }
        \\.before { clip-path: stroke-box rect(auto 90% 40px 10%) }
        \\.even { clip-path: polygon(evenodd round 2px, 0 0, 100% 0, 0 100%) }
        \\.shape { clip-path: shape(from 0 0, line to 100% 0, arc by -10px 5px of 20px cw, close) }
        \\.none { clip-path: none }
        \\.bad { clip-path: content-box padding-box; clip-path: circle(-1px); clip-path: path("10 10"); clip-path: rect(0 0 0); clip-path: xywh(0 0 -1px 0); clip-path: ray(0deg) }
    );
    try expectReasons(app, &.{ .value, .value, .value, .value, .value, .value });
    const clipOf = struct {
        fn clipOf(class: Class) style.ClipPath {
            return class.box.clip_path.?.?.*;
        }
    }.clipOf;
    const box = clipOf(app.class("box"));
    try std.testing.expectEqual(null, box.shape);
    try std.testing.expectEqual(.content_box, box.box);
    const after = clipOf(app.class("after"));
    try std.testing.expectEqual(.margin_box, after.box);
    try std.testing.expectEqual(style.Distance.pixels(1), after.shape.?.inset.left);
    try std.testing.expectEqual(style.Distance{ .px = -1, .percent = 0.5 }, after.shape.?.inset.right);
    try std.testing.expectEqual(4, after.shape.?.inset.radii[2].x.px);
    const before = clipOf(app.class("before"));
    try std.testing.expectEqual(.border_box, before.box);
    try std.testing.expectApproxEqAbs(0.1, before.shape.?.inset.right.percent, 1e-6);
    try std.testing.expectEqual(style.Distance.share(0.1), before.shape.?.inset.left);
    const even = clipOf(app.class("even")).shape.?.polygon;
    try std.testing.expectEqual(.even_odd, even.rule);
    try std.testing.expectEqual(style.Distance.pixels(2), even.round);
    const shape = clipOf(app.class("shape")).shape.?.path.commands;
    try std.testing.expectEqual(style.paint.Position{ .x = .{ .px = -10, .percent = 1 }, .y = .pixels(5) }, shape[2].arc.to);
    try std.testing.expect(shape[2].arc.is_clockwise);
    try std.testing.expectEqual(null, app.class("none").box.clip_path.?);

    // The compiler reads no path data.
    var parsed = try Sheet.parse(std.testing.allocator,
        \\.path { clip-path: path(evenodd, "\
        \\  m 10 10 \68  5 v 5 z") }
    , null);
    defer parsed.deinit(std.testing.allocator);
    var compiled = try compile(std.testing.allocator, &parsed);
    defer compiled.deinit(std.testing.allocator);
    const path = clipOf(compiled.classes[0].class).shape.?.path;
    try std.testing.expectEqual(.even_odd, path.rule);
    try std.testing.expectEqual(style.paint.Position{ .x = .pixels(15), .y = .pixels(15) }, path.commands[2].line);
    try std.testing.expect(path.commands[path.commands.len - 1] == .close);
}

test "offset gives each longhand of a motion path its value or its initial one (motion-1 §offset-shorthand)" {
    const source =
        \\.all { offset: 10px 20% ray(45deg sides contain at left top) content-box 30px reverse 10deg / 0 100% }
        \\.place { offset: auto }
        \\.path { offset: path("m 0 0 h 100") 90deg 50% }
        \\.box { offset: padding-box }
        \\.none { offset: none 0 }
        \\.long { offset-path: circle(10px) border-box; offset-rotate: 20deg auto; offset-position: normal; offset-anchor: auto }
        \\.bad { offset: 10px 10px 10px path("m 0 0"); offset: ray(sides); offset: none / none; offset: auto 10px; offset-path: ray(0deg) margin-box; offset-rotate: 0 }
    ;
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var compiled = try compile(std.testing.allocator, &parsed);
    defer compiled.deinit(std.testing.allocator);
    const all = compiled.classes[0].longhands;
    try std.testing.expectEqual(style.Offset.Start{ .at = .{ .x = .pixels(10), .y = .share(0.2) } }, all.offset_position.?);
    try std.testing.expectEqual(.content_box, all.offset_path.?.?.box);
    try std.testing.expectEqual(style.Offset.Ray{ .angle = 45, .size = .sides, .is_contained = true, .at = .top_left }, all.offset_path.?.?.line.ray);
    try std.testing.expectEqual(style.paint.AnyDistance.pixels(30), all.offset_distance.?);
    try std.testing.expectEqual(style.Offset.Rotation{ .follows = .reverse, .angle = 10 }, all.offset_rotate.?);
    try std.testing.expectEqual(style.paint.AnyPosition{ .x = .{}, .y = .share(1) }, all.offset_anchor.?.?);
    const place = compiled.classes[1].longhands;
    try std.testing.expectEqual(.auto, place.offset_position.?);
    try std.testing.expectEqual(null, place.offset_path.?);
    try std.testing.expectEqual(style.paint.AnyDistance{}, place.offset_distance.?);
    try std.testing.expectEqual(null, place.offset_anchor.?);
    const path = compiled.classes[2].longhands;
    try std.testing.expectEqual(2, path.offset_path.?.?.line.path.commands.len);
    try std.testing.expectEqual(style.Offset.Rotation{ .follows = .fixed, .angle = 90 }, path.offset_rotate.?);
    try std.testing.expectEqual(style.paint.AnyDistance.share(0.5), path.offset_distance.?);
    const box = compiled.classes[3].longhands.offset_path.?.?;
    try std.testing.expect(box.line == .edge and box.box == .padding_box);
    try std.testing.expectEqual(null, compiled.classes[4].longhands.offset_path.?);
    const long = compiled.classes[5].longhands;
    try std.testing.expectEqual(style.Offset.Rotation{ .angle = 20 }, long.offset_rotate.?);
    try std.testing.expect(long.offset_path.?.?.line.shape == .circle);
    const bad = compiled.classes[6].longhands;
    try std.testing.expectEqual(null, bad.offset_path);
    try std.testing.expectEqual(null, bad.offset_rotate);
}

test "a class merged at run time with withIn keeps each length the later class leaves unset, as a merge in the compiler does" {
    const source =
        \\.a { padding: 10%; width: calc(50% - 10px); min-height: calc(20% + 3px) }
        \\.b { width: 100px }
        \\.c { padding: 10% }
        \\.d { width: calc(50% + 1px) }
    ;
    const app = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const classes = at_run_time.classes;
    for ([_][2]usize{ .{ 0, 1 }, .{ 2, 3 }, .{ 3, 2 } }, [_]Class{ comptime app.class("a").with(app.class("b")), comptime app.class("c").with(app.class("d")), comptime app.class("d").with(app.class("c")) }) |pair, in_compiler| {
        const merged = try classes[pair[0]].class.withIn(arena.allocator(), classes[pair[1]].class);
        try std.testing.expectEqual(lengthsOf(in_compiler.box), lengthsOf(merged.box));
        try std.testing.expectEqual(in_compiler.box.width, merged.box.width);
    }
    // The size that `.b` sets takes away what `.a`'s sum added, and the
    // share of the padding and the minimum stay.
    const kept = lengthsOf((try classes[0].class.withIn(arena.allocator(), classes[1].class)).box);
    try std.testing.expectEqual(0, kept.width);
    try std.testing.expectEqual(geometry.Edges{ .top = 0.1, .right = 0.1, .bottom = 0.1, .left = 0.1 }, kept.padding);
    try std.testing.expectEqual(3, kept.min_height);
}

test "a grid track's calc() of a length and a percentage resolves against the container's content box (css-grid-2 §7.2.1)" {
    const app = comptime sheet(
        \\.g { display: grid; grid-template-columns: calc(50% - 10px) minmax(calc(10% + 4px), 1fr) fit-content(calc(20% + 2px)) }
    );
    const template = app.class("g").box.grid orelse null;
    try std.testing.expect(template != null);
    const columns = template.?.columns;
    try std.testing.expectEqual(3, columns.len);
    try std.testing.expectEqualDeep(grid.TrackSize{ .breadth = .{ .mixed = .{ .percent = 0.5, .px = -10 } } }, columns[0].track);
    try std.testing.expectEqualDeep(grid.TrackSize.minmax(.{ .mixed = .{ .percent = 0.1, .px = 4 } }, .{ .fr = 1 }), columns[1].track);
    try std.testing.expectEqualDeep(grid.TrackSize.fitContent(.{ .mixed = .{ .percent = 0.2, .px = 2 } }), columns[2].track);

    const Grid = struct {
        pub const Props = struct {};
        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const g = ui.open((style.Box{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 20 } }).with(comptime app.class("g").box));
            defer ui.close(g);
            for (0..3) |i| ui.close(ui.open(.{ .id = .index(i) }));
        }
    };
    var harness: Harness = .init(std.testing.allocator, std.testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Grid, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    // Half of 200 less 10, then the rest less the empty third track.
    try std.testing.expectEqual(90, (try driver.find(.{ .id = .index(0) })).rect.w);
    try std.testing.expectEqual(110, (try driver.find(.{ .id = .index(1) })).rect.w);
}

test "a calc-size() resolves its calculation with its basis put in for size, and marks the size it was written as (css-sizing-4 §7)" {
    const app = comptime sheet(
        \\.a { width: calc-size(auto, size); height: calc-size(min-content, size) }
        \\.b { width: calc-size(100px, size * 2); height: calc-size(50%, size - 10px) }
        \\.c { width: calc-size(any, 30px); height: calc-size(calc-size(40px, size + 10px), size * 2) }
        \\.d { width: calc-size(auto, 0px); height: calc-size(auto, 25%) }
        \\.e { width: calc-size(50%, (size + 4px) / 2); height: calc-size(calc-size(max-content, size), size) }
        \\.p { width: 10px }
        \\.f { width: calc-size(auto, size + 10px); height: calc-size(calc-size(auto, size * 2), size - 25%) }
        \\.g { width: calc-size(fit-content, min(size, 10px)); min-height: calc-size(auto, size / 2) }
        \\.x { width: calc-size(any, size) } .y { width: calc-size(calc-size(auto, size + 1px), min(size, 9px)) } .z { max-width: calc-size(auto, size) }
    );
    try expectSome(style.Sizing, .auto, app.class("a").box.width);
    try expectSome(style.Sizing, .min_content, app.class("a").box.height);
    try std.testing.expect(lengthsOf(app.class("a").box).is_width_calc_size);
    try std.testing.expect(lengthsOf(app.class("a").box).is_height_calc_size);
    try expectSome(style.Sizing, .{ .fixed = 200 }, app.class("b").box.width);
    try expectSome(style.Sizing, .{ .percent = 0.5 }, app.class("b").box.height);
    try std.testing.expectEqual(-10, lengthsOf(app.class("b").box).height);
    try expectSome(style.Sizing, .{ .fixed = 30 }, app.class("c").box.width);
    try expectSome(style.Sizing, .{ .fixed = 100 }, app.class("c").box.height);
    // A calculation that does not name `size` is the size, whatever the
    // basis.
    try expectSome(style.Sizing, .{ .fixed = 0 }, app.class("d").box.width);
    try expectSome(style.Sizing, .{ .percent = 0.25 }, app.class("d").box.height);
    try expectSome(style.Sizing, .{ .percent = 0.25 }, app.class("e").box.width);
    try std.testing.expectEqual(2, lengthsOf(app.class("e").box).width);
    try expectSome(style.Sizing, .max_content, app.class("e").box.height);
    // A plain size is not marked, and takes the mark away from an earlier
    // one.
    try std.testing.expect(!lengthsOf(app.class("p").box).is_width_calc_size);
    try std.testing.expect(!lengthsOf(app.class("a").with(app.class("p")).box).is_width_calc_size);
    // A calculation over a size of content keeps the keyword beside it.
    const f = lengthsOf(app.class("f").box).calculations;
    try expectSome(style.Sizing, .auto, app.class("f").box.width);
    try std.testing.expectEqual(60, f.width.?.resolveContent(100, 50));
    try std.testing.expectEqual(75, f.height.?.resolveContent(100, 50));
    const g = lengthsOf(app.class("g").box).calculations;
    try expectSome(style.Sizing, .fit_content_stretch, app.class("g").box.width);
    try std.testing.expectEqual(10, g.width.?.resolveContent(100, 50));
    try std.testing.expectEqual(25, g.min_height.?.resolveContent(100, 50));
    // `size` with a basis of `any`, a function of a size that another
    // calculation gives, and an `auto` that is no maximum.
    try expectReasons(app, &.{ .value, .value, .value });
}

const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");

test "a class compiled for an element that reads right to left sets the other inline side of each flow-relative property (css-logical-1 §box)" {
    const app = comptime sheet(
        \\.c { margin-inline-start: 7px; margin-top: 1px; padding-inline: 1px 2px; border-start-start-radius: 4px; border-inline-end-width: 3px }
        \\.d { margin-inline-start: 7px; margin-left: 3px; inset-inline: 5px 6px; position: relative }
    );
    const ltr = app.class("c").box;
    try std.testing.expectEqual(style.Margin{ .top = .{ .fixed = 1 }, .left = .{ .fixed = 7 } }, ltr.margin.?);
    try std.testing.expectEqual(geometry.Edges{ .left = 1, .right = 2 }, ltr.padding.?);
    try std.testing.expectEqual(geometry.Corners{ .top_left = 4 }, ltr.radius.?);
    try std.testing.expectEqual(geometry.Edges{ .right = 3 }, ltr.border.widths.?);
    const rtl = app.classIn("c", .right_to_left).box;
    try std.testing.expectEqual(style.Margin{ .top = .{ .fixed = 1 }, .right = .{ .fixed = 7 } }, rtl.margin.?);
    try std.testing.expectEqual(geometry.Edges{ .left = 2, .right = 1 }, rtl.padding.?);
    try std.testing.expectEqual(geometry.Corners{ .top_right = 4 }, rtl.radius.?);
    try std.testing.expectEqual(geometry.Edges{ .left = 3 }, rtl.border.widths.?);
    try std.testing.expect(app.classIn("c", .right_to_left).parts.contains(.margin_right));
    // A physical side declared later still wins its side, and a pair of
    // both inline sides takes its values the other way round.
    const d = app.classIn("d", .right_to_left).box;
    try std.testing.expectEqual(style.Margin{ .right = .{ .fixed = 7 }, .left = .{ .fixed = 3 } }, d.margin.?);
    try std.testing.expectEqual(style.Length{ .fixed = 6 }, d.inset.?.?.left);
    try std.testing.expectEqual(style.Length{ .fixed = 5 }, d.inset.?.?.right);
    try std.testing.expectEqual(app.class("d"), app.classIn("d", .left_to_right));
}

test "a class compiled for an element with a writing mode sets the side of the screen that each flow-relative property names in it (css-writing-modes-4 §6.4)" {
    const app = comptime sheet(
        \\.c { margin-inline-start: 7px; margin-block: 1px 2px; padding-block: 3px 4px; border-start-start-radius: 4px; border-inline-width: 5px 6px; inline-size: 40px; max-block-size: 9px }
        \\.d { border-block-start-radius: 4px 8px; scroll-margin-block: 1px 2px; margin-block-start: 5px; margin-right: 6px }
    );
    const Case = struct { style.WritingMode, bool, style.Margin, geometry.Edges, geometry.Corners, geometry.Edges };
    inline for ([_]Case{
        .{ .vertical_rl, false, .{ .right = .{ .fixed = 1 }, .left = .{ .fixed = 2 }, .top = .{ .fixed = 7 } }, .{ .right = 3, .left = 4 }, .{ .top_right = 4 }, .{ .top = 5, .bottom = 6 } },
        .{ .vertical_rl, true, .{ .right = .{ .fixed = 1 }, .left = .{ .fixed = 2 }, .bottom = .{ .fixed = 7 } }, .{ .right = 3, .left = 4 }, .{ .bottom_right = 4 }, .{ .bottom = 5, .top = 6 } },
        .{ .vertical_lr, false, .{ .left = .{ .fixed = 1 }, .right = .{ .fixed = 2 }, .top = .{ .fixed = 7 } }, .{ .left = 3, .right = 4 }, .{ .top_left = 4 }, .{ .top = 5, .bottom = 6 } },
        .{ .sideways_lr, false, .{ .left = .{ .fixed = 1 }, .right = .{ .fixed = 2 }, .bottom = .{ .fixed = 7 } }, .{ .left = 3, .right = 4 }, .{ .bottom_left = 4 }, .{ .bottom = 5, .top = 6 } },
    }) |case| {
        const mode, const is_rtl, const margin, const padding, const radius, const widths = case;
        const box = app.classFlowing("c", .{ .mode = mode, .is_rtl = is_rtl }).box;
        try std.testing.expectEqual(margin, box.margin.?);
        try std.testing.expectEqual(padding, box.padding.?);
        try std.testing.expectEqual(radius, box.radius.?);
        try std.testing.expectEqual(widths, box.border.widths.?);
        try std.testing.expectEqual(style.Sizing{ .fixed = 40 }, box.height.?);
        try std.testing.expectEqual(style.Length{ .fixed = 9 }, box.max_width.?);
    }
    // The first corner of the block's start is where the line starts, and a
    // physical side declared later wins its side.
    const d = app.classFlowing("d", .{ .mode = .vertical_rl, .is_rtl = true }).box;
    try std.testing.expectEqual(geometry.Corners{ .bottom_right = 4, .top_right = 8 }, d.radius.?);
    try std.testing.expectEqual(style.Margin{ .right = .{ .fixed = 6 } }, d.margin.?);
}
