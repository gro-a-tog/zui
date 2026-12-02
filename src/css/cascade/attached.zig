//! Which of the cascade's properties an element declared itself through
//! `style.Box.with`, from the fields of its box that `style.Box.attached`
//! names. The cascade takes each as one of the element's own declarations,
//! which rank between the normal and the important declarations of a sheet
//! (css-cascade-5 §style-attr), even where it holds zui's default.
//!
//! The table from a field to its properties is built in the compiler, as
//! `std.enums.EnumIndexer` in std/enums.zig builds its table of keys, and
//! a property named as a field of the box needs no entry.

const std = @import("std");
const style = @import("../../style.zig");
const Style = @import("Style.zig");

/// A set of the cascade's properties, one bit each.
pub const Properties = std.EnumSet(Style.Property);

/// The properties that the fields `fields` hold, but for the gaps. The
/// gaps of a flex container follow the direction the cascade computes:
/// `gap` is the gap along it and `line_gap` the gap across it (css-align-3
/// §gaps), so `keepsGap` and `keepsLineGap` name them apart. Out of line,
/// since few elements put fields over their boxes and the cascade that
/// calls it runs for every element a sheet styles.
pub noinline fn propertiesOf(fields: style.Box.Attached) Properties {
    var result: Properties = .empty;
    var bits = fields.iterator(.{});
    while (bits.next()) |bit| result.setUnion(table[bit]);
    return result;
}

/// Whether `fields` hold the gap along the element's direction.
pub fn keepsGap(fields: style.Box.Attached) bool {
    return fields.isSet(style.Box.attachedBit("gap").?);
}

/// Whether `fields` hold the gap across the element's direction.
pub fn keepsLineGap(fields: style.Box.Attached) bool {
    return fields.isSet(style.Box.attachedBit("line_gap").?);
}

/// The fields of a box, or parts of its border, that hold properties no
/// field is named after, and those properties.
const extras = [_]struct { path: []const u8, properties: []const Style.Property }{
    .{ .path = "padding", .properties = &.{ .padding_top, .padding_right, .padding_bottom, .padding_left } },
    .{ .path = "border.widths", .properties = &.{ .border_widths, .border_top_width, .border_right_width, .border_bottom_width, .border_left_width } },
    .{ .path = "border.color", .properties = &.{.border_color} },
    .{ .path = "border.styles", .properties = &.{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style } },
    .{ .path = "border.colors", .properties = &.{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color } },
    .{ .path = "flex", .properties = &.{ .flex_grow, .flex_shrink, .flex_basis } },
    .{ .path = "margin", .properties = &.{ .margin_top, .margin_right, .margin_bottom, .margin_left } },
    .{ .path = "grid", .properties = &.{ .grid_template_columns, .grid_template_rows, .grid_template_areas, .grid_auto_columns, .grid_auto_rows, .grid_auto_flow, .justify_items, .grid_align_items, .grid_justify_content, .grid_align_content } },
    .{ .path = "grid_column", .properties = &.{ .grid_column_start, .grid_column_end } },
    .{ .path = "grid_row", .properties = &.{ .grid_row_start, .grid_row_end } },
    .{ .path = "clip", .properties = &.{ .overflow_x, .overflow_y } },
    .{ .path = "inset", .properties = &.{ .inset_top, .inset_right, .inset_bottom, .inset_left } },
    .{ .path = "outline", .properties = &.{ .outline_width, .outline_style, .outline_color, .outline_offset } },
    .{ .path = "backgrounds", .properties = &.{ .background_image, .background_size, .background_position, .background_repeat, .background_clip, .background_origin } },
    .{ .path = "mask", .properties = &.{ .mask_image, .mask_size, .mask_position, .mask_repeat } },
};

const table: [style.Box.Attached.bit_length]Properties = built: {
    @setEvalBranchQuota(1_000_000);
    var result: [style.Box.Attached.bit_length]Properties = @splat(.empty);
    for (@typeInfo(Style.Property).@"enum".field_names) |name| {
        if (style.Box.attachedBit(name)) |bit| result[bit].insert(@field(Style.Property, name));
    }
    for (extras) |extra| {
        for (extra.properties) |property| result[style.Box.attachedBit(extra.path).?].insert(property);
    }
    break :built result;
};

test "a field holds the properties named after it and those its parts set" {
    var fields: style.Box.Attached = .empty;
    fields.set(style.Box.attachedBit("padding").?);
    fields.set(style.Box.attachedBit("border.color").?);
    fields.set(style.Box.attachedBit("gap").?);
    const properties = propertiesOf(fields);
    try std.testing.expect(properties.contains(.padding) and properties.contains(.padding_left));
    try std.testing.expect(properties.contains(.border_color) and !properties.contains(.border_widths));
    try std.testing.expect(!properties.contains(.column_gap) and !properties.contains(.row_gap));
    try std.testing.expect(keepsGap(fields) and !keepsLineGap(fields));
    try std.testing.expectEqual(Properties.empty, propertiesOf(.empty));
}
