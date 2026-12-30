//! The lengths that values come to once their box is laid out. A page reads the
//! used value of a size, a margin or an origin where it reads the computed value
//! of any other (CSSOM §resolved-values), so a share of a box and the pixels it
//! comes to are one answer. Modelled on std/math/float.zig, small functions of
//! one number.

const std = @import("std");
const zui = @import("zui");
const Style = zui.css.cascade.Style;
const Size = zui.geometry.Size;

/// What the shares of a value are of.
pub const Basis = struct {
    /// The content box of the parent.
    around: Size,
    /// The border box.
    own: Size,
    font_size: f32,
};

/// The lengths of `value`, the value of `property`, in pixels, or null for one
/// that is no length or that nothing here resolves.
pub fn lengthsOf(property: Style.Property, value: Style.Value, basis: Basis) ?[4]f32 {
    const around = if (isDown(property)) basis.around.h else basis.around.w;
    // Every share of an empty box is 0, which would make all of them one.
    const along = if (around == 0) 100 else around;
    return switch (value) {
        .length => |length| if (property != .line_height or length == 0) null else one(if (length < 0) -length * basis.font_size else length),
        .mixed => |mixed| one(if (mixed.calculation) |calculation| calculation.resolve(along, 0) else switch (mixed.length) {
            .fixed => |px| px,
            .percent => |share| share * along + mixed.offset,
            // Of all but an item of a flexbox or a grid.
            .auto => if (property == .min_width or property == .min_height) 0 else return null,
            else => return null,
        }),
        .extent, .calc_size => |extent| one(if (extent.calculation) |calculation| calculation.resolve(along, 0) else switch (extent.sizing) {
            .fixed => |px| px,
            .percent => |share| share * along + extent.offset,
            else => return null,
        }),
        .gap => |distance| one(distance.resolve(along)),
        .padding => |padding| sides: {
            const calculations: zui.style.CalculatedSides = if (padding.calculations) |sides| sides.* else .{};
            var found: [4]f32 = undefined;
            inline for (&found, .{ "top", "right", "bottom", "left" }) |*side, name| side.* = if (@field(calculations, name)) |calculation|
                calculation.resolve(along, 0)
            else
                @field(padding.px, name) + @field(padding.share, name) * along;
            break :sides found;
        },
        .pivot => |pivot| point: {
            const at = pivot.in(.{ .w = basis.own.w, .h = basis.own.h });
            break :point .{ at.x, at.y, at.z, 0 };
        },
        else => null,
    };
}

/// Whether a length of `property` may be below zero.
pub fn isSigned(property: Style.Property) bool {
    return switch (property) {
        .width, .height, .min_width, .max_width, .min_height, .max_height, .flex_basis, .line_height, .row_gap, .column_gap, .padding, .padding_top, .padding_right, .padding_bottom, .padding_left => false,
        else => true,
    };
}

fn one(length: f32) [4]f32 {
    return .{ length, 0, 0, 0 };
}

/// Whether a share that `property` takes is of the height.
fn isDown(property: Style.Property) bool {
    return switch (property) {
        .height, .min_height, .max_height, .inset_top, .inset_bottom => true,
        else => false,
    };
}

test lengthsOf {
    const basis: Basis = .{ .around = .{ .w = 200, .h = 80 }, .own = .{ .w = 50, .h = 20 }, .font_size = 40 };
    const expectEqual = std.testing.expectEqual;
    try expectEqual(one(80), lengthsOf(.line_height, .{ .length = -2 }, basis).?);
    try expectEqual(one(41), lengthsOf(.inset_left, .{ .mixed = .{ .length = .{ .percent = 0.2 }, .offset = 1 } }, basis).?);
    try expectEqual(one(16), lengthsOf(.inset_top, .{ .mixed = .{ .length = .{ .percent = 0.2 } } }, basis).?);
    try expectEqual(one(20), lengthsOf(.inset_top, .{ .mixed = .{ .length = .{ .percent = 0.2 } } }, .{ .around = .{ .w = 200 }, .own = .{}, .font_size = 40 }).?);
    try expectEqual([4]f32{ 25, 10, 0, 0 }, lengthsOf(.transform_origin, .{ .pivot = .{} }, basis).?);
    const calculations: zui.style.CalculatedSides = .{ .right = &.{ .nodes = &.{.{ .tag = .value, .value = .init(25, .percent) }} } };
    try expectEqual([4]f32{ 21, 50, 0, 3 }, lengthsOf(.padding, .{ .padding = .{ .px = .{ .top = 1, .left = 3 }, .share = .{ .top = 0.1, .right = 1 }, .calculations = &calculations } }, basis).?);
    try expectEqual(null, lengthsOf(.opacity, .{ .length = 1 }, basis));
}
