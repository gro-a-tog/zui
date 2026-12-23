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

    /// What the fields beside a calculation hold: a percentage of nothing
    /// and this, since a length that adds nothing has no `Lengths`.
    pub const placeholder: f32 = 1;

    /// Its length in pixels where a percentage is of `basis` and the margins,
    /// with the padding where the size leaves that out, take `around`.
    pub fn resolve(calculation: *const Calculation, basis: f32, around: f32) f32 {
        return switch (calculation.*) {
            .stretch => basis - around,
            .nodes => |nodes| @floatCast(values.inLayout(nodes, basis, 0)),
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
};
