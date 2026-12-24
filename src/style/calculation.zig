//! A size that a math function gives, such as `min(100%, 600px)`, which is
//! no sum of a length and a share, so that layout works it out. Modelled on
//! std/zig/Ast.zig, whose nodes stand in one list and name each other.

const std = @import("std");
const values = @import("../css/values.zig");

/// A length that only layout knows. It stands where a percentage stands,
/// and is `auto` where a percentage is.
pub const Calculation = union(enum) {
    /// CSS's `stretch` (css-sizing-4 §6.1): the containing block's size, less
    /// the margins of the element.
    stretch,
    /// The tree of a math function, its root first, whose leaves are
    /// percentages and lengths in pixels.
    nodes: []const values.Node,
    /// The calculation of a `calc-size()` (css-sizing-4 §7) over a size of
    /// content, which stands beside the keyword of that size. A leaf of the
    /// unit `size` is what the keyword alone gives.
    of_content: []const values.Node,

    /// What the fields beside a calculation hold: a percentage of nothing
    /// and this, since a length that adds nothing has no `Lengths`.
    pub const placeholder: f32 = 1;

    /// Its length in pixels where a percentage is of `basis` and the margins,
    /// with the padding where the size leaves that out, take `around`.
    pub fn resolve(calculation: *const Calculation, basis: f32, around: f32) f32 {
        return switch (calculation.*) {
            .stretch => basis - around,
            .nodes, .of_content => |nodes| @floatCast(values.inLayout(nodes, basis, 0)),
        };
    }

    /// Its length in pixels where the size of content comes to `size`.
    pub fn resolveContent(calculation: *const Calculation, basis: f32, size: f32) f32 {
        return switch (calculation.*) {
            .stretch, .nodes => size,
            .of_content => |nodes| @floatCast(values.inLayout(nodes, basis, size)),
        };
    }
};

/// The calculations of an element's sizes, by the name of the field in
/// `style.Lengths` that each stands in for.
pub const Calculations = struct {
    width: ?*const Calculation = null,
    height: ?*const Calculation = null,
    min_width: ?*const Calculation = null,
    max_width: ?*const Calculation = null,
    min_height: ?*const Calculation = null,
    max_height: ?*const Calculation = null,
    basis: ?*const Calculation = null,

    pub const Name = std.meta.FieldEnum(Calculations);

    /// Whether a size has a calculation.
    pub fn isAny(calculations: *const Calculations) bool {
        inline for (@typeInfo(Calculations).@"struct".field_names) |name| {
            if (@field(calculations, name) != null) return true;
        }
        return false;
    }

    /// Whether one of them is over a size of content.
    pub fn areOverContent(calculations: *const Calculations) bool {
        inline for (@typeInfo(Calculations).@"struct".field_names) |name| {
            if (@field(calculations, name)) |calculation| if (calculation.* == .of_content) return true;
        }
        return false;
    }
};
