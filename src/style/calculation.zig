//! A size that a math function gives, such as `min(100%, 600px)`, which is
//! no sum of a length and a share, so that layout works it out. Modelled on
//! std/zig/Ast.zig, whose nodes stand in one list and name each other.

const std = @import("std");
const geometry = @import("../geometry.zig");
const values = @import("../css/values.zig");
const Distance = @import("paint.zig").Distance;
const AnyDistance = @import("paint.zig").AnyDistance;
const Anchored = @import("anchor.zig").Anchored;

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
    /// The limit of a `fit-content()`, which stands beside that size.
    limit: []const values.Node,
    /// A size on its way from one of these to another, as a motion shows it.
    mix: Mix,
    /// A math function or an anchor function over lengths of anchors. What
    /// resolves it before layout finds them takes that none is found.
    anchored: Anchored,

    /// Pixels and a share beside a part of each of two trees of nodes, since
    /// CSS interpolates a math function as the sum of the two ends, each times
    /// how far it counts (css-values-4 §combine-math).
    pub const Mix = struct {
        px: f32,
        percent: f32,
        weights: [2]f32,
        parts: [2][]const values.Node,

        /// Out of line, so that the copies of layout stay small.
        noinline fn resolve(mix: *const Mix, basis: f32) f32 {
            var length = mix.px + (mix.percent * basis);
            for (mix.parts, mix.weights) |nodes, weight| {
                if (weight != 0) length += weight * @as(f32, @floatCast(values.inLayout(nodes, basis, 0)));
            }
            return length;
        }
    };

    /// What the fields beside a calculation hold: a percentage of nothing
    /// and this, since a length that adds nothing has no `Lengths`.
    pub const placeholder: f32 = 1;

    /// What a length and a share, neither negative, hold beside a
    /// calculation: the length it gives where a percentage is of nothing, and
    /// the placeholder.
    pub fn standIn(calculation: *const Calculation) Distance {
        return .{ .px = @max(calculation.resolve(0, 0), 0), .percent = placeholder };
    }

    /// The tree in `buffer` of the sum of `terms`, each times its weight, or
    /// null where that takes more nodes than a tree has. A calculation among
    /// them is one of `nodes` or a `mix` of two.
    pub fn sumOf(terms: []const Term, buffer: *[values.max_nodes]values.Node) ?[]const values.Node {
        var base: values.LengthPercentage = .{ .length = 0, .fraction = 0 };
        var parts: [8]values.Weighted = undefined;
        var len: usize = 0;
        for (terms) |term| {
            const calculation = term.of.calculation orelse {
                base.length += term.weight * term.of.distance.px;
                base.fraction += term.weight * term.of.distance.percent;
                continue;
            };
            switch (calculation.*) {
                .nodes => |nodes| {
                    parts[len] = .{ .nodes = nodes, .weight = term.weight };
                    len += 1;
                },
                .mix => |*mix| {
                    base.length += term.weight * mix.px;
                    base.fraction += term.weight * mix.percent;
                    for (mix.parts, mix.weights) |nodes, weight| {
                        parts[len] = .{ .nodes = nodes, .weight = term.weight * weight };
                        len += 1;
                    }
                },
                .stretch, .of_content, .limit, .anchored => unreachable,
            }
        }
        return values.weightedSum(base, parts[0..len], buffer);
    }

    /// A length, and how many times it counts in a sum.
    pub const Term = struct { of: AnyDistance, weight: f32 = 1 };

    /// What a side of a margin or an inset adds while its containing block is
    /// not known, where a percentage counts for nothing (css-sizing-3
    /// §5.2.1). Never 0, for the reason of `placeholder`.
    pub fn unresolved(calculation: *const Calculation) f32 {
        const length = calculation.resolve(0, 0);
        return if (length == 0) std.math.floatMin(f32) else length;
    }

    /// Its length in pixels where a percentage is of `basis` and the margins,
    /// with the padding where the size leaves that out, take `around`.
    pub fn resolve(calculation: *const Calculation, basis: f32, around: f32) f32 {
        return switch (calculation.*) {
            .stretch => basis - around,
            .nodes, .of_content, .limit => |nodes| @floatCast(values.inLayout(nodes, basis, 0)),
            .mix => |*mix| mix.resolve(basis),
            .anchored => |*anchored| @floatCast(values.inLayout(anchored.without orelse return 0, basis, 0)),
        };
    }

    /// Its length in pixels where the size of content comes to `size`.
    pub fn resolveContent(calculation: *const Calculation, basis: f32, size: f32) f32 {
        return switch (calculation.*) {
            .stretch, .nodes, .limit, .mix, .anchored => size,
            .of_content => |nodes| @floatCast(values.inLayout(nodes, basis, size)),
        };
    }
};

/// The calculations of the sides of a margin, an inset or a padding.
pub const Sides = struct {
    top: ?*const Calculation = null,
    right: ?*const Calculation = null,
    bottom: ?*const Calculation = null,
    left: ?*const Calculation = null,

    /// Whether a side has a calculation.
    pub fn isAny(sides: *const Sides) bool {
        return sides.top != null or sides.right != null or sides.bottom != null or sides.left != null;
    }

    /// `edges` with each side that has a calculation at what it comes to,
    /// where a percentage of `top` and `bottom` is of `basis.h` and one of
    /// `left` and `right` of `basis.w`. Out of line, as few sides have one.
    pub noinline fn resolve(sides: *const Sides, edges: geometry.Edges, basis: geometry.Size) geometry.Edges {
        var result = edges;
        inline for (@typeInfo(Sides).@"struct".field_names, .{ "h", "w", "h", "w" }) |side, along| {
            if (@field(sides, side)) |calculation| @field(result, side) = calculation.resolve(@field(basis, along), 0);
        }
        return result;
    }
};

/// The calculations of an element's lengths. That of a size has the name of
/// the field in `style.Lengths` that it stands in for.
pub const Calculations = struct {
    width: ?*const Calculation = null,
    height: ?*const Calculation = null,
    min_width: ?*const Calculation = null,
    max_width: ?*const Calculation = null,
    min_height: ?*const Calculation = null,
    max_height: ?*const Calculation = null,
    basis: ?*const Calculation = null,
    margin: Sides = .{},
    inset: Sides = .{},
    padding: Sides = .{},
    /// Those of `row-gap` and `column-gap`. The gap that the box declares
    /// then holds what `Calculation.standIn` gives.
    row_gap: ?*const Calculation = null,
    column_gap: ?*const Calculation = null,

    /// The sizes that may have one.
    pub const Name = enum { width, height, min_width, max_width, min_height, max_height, basis };

    /// Whether a size, a side or a gap has a calculation.
    pub fn isAny(calculations: *const Calculations) bool {
        inline for (@typeInfo(Name).@"enum".field_names) |name| {
            if (@field(calculations, name) != null) return true;
        }
        return calculations.margin.isAny() or calculations.inset.isAny() or calculations.padding.isAny() or calculations.row_gap != null or calculations.column_gap != null;
    }

    /// Whether one of them is over a size of content.
    pub fn areOverContent(calculations: *const Calculations) bool {
        inline for (@typeInfo(Name).@"enum".field_names) |name| {
            if (@field(calculations, name)) |calculation| if (calculation.* == .of_content) return true;
        }
        return false;
    }
};
