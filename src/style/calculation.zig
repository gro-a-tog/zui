//! A size that a math function gives, such as `min(100%, 600px)`, which is
//! no sum of a length and a share, so that layout works it out. Modelled on
//! std/zig/Ast.zig, whose nodes stand in one list and name each other.

const std = @import("std");
const Allocator = std.mem.Allocator;
const deep = @import("deep.zig");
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
    /// A size on its way from one of these to another, as a motion shows it. It
    /// stands beside the keyword of a size of content where a part is over that.
    mix: Mix,
    /// A math function or an anchor function over lengths of anchors. What
    /// resolves it before layout finds them takes that none is found.
    anchored: Anchored,

    /// What the leaf `size` of a tree is.
    pub const Over = enum {
        /// Nothing, since no leaf is one.
        length,
        /// A size of content, beside whose keyword the calculation stands.
        content,
        /// The room in the containing block, as `stretch` fills it.
        stretch,
    };

    /// The size of content that a keyword alone gives.
    pub const content: Calculation = .{ .of_content = &.{.{ .tag = .value, .value = .init(1, .size) }} };
    /// What `stretch` alone gives.
    pub const filled: Calculation = .stretch;

    /// Pixels and a share beside trees of nodes, each as often as its weight
    /// says, since CSS interpolates a math function as the sum of the two ends,
    /// each times how far it counts (css-values-4 §combine-math).
    pub const Mix = struct {
        px: f32,
        percent: f32,
        parts: []const values.Weighted,
        over: Over = .length,
        /// Whether it is of a `calc-size()` nested too deep to move.
        is_nested: bool = false,

        /// Its length where a percentage is of `basis` and `size` comes to
        /// `size`. Out of line, so that the copies of layout stay small.
        pub noinline fn resolve(mix: *const Mix, basis: f32, size: f32) f32 {
            var length: f64 = mix.px + (mix.percent * basis);
            for (mix.parts) |part| length += part.weight * values.inLayout(part.nodes, basis, size);
            return @floatCast(length);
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
    /// them is one of `nodes`.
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
            parts[len] = .{ .nodes = calculation.nodes, .weight = term.weight };
            len += 1;
        }
        return values.weightedSum(base, parts[0..len], buffer);
    }

    /// A length, and how many times it counts in a sum.
    pub const Term = struct { of: AnyDistance, weight: f32 = 1 };

    /// Whether it is a sum of trees, which moves to any other length, and to one
    /// over a size of content where the keywords are the same. A `calc-size()`
    /// nested too deep is none, and jumps.
    pub fn isMovable(calculation: *const Calculation) bool {
        return switch (calculation.*) {
            .nodes, .of_content, .stretch => true,
            .mix => |*mix| !mix.is_nested,
            .limit, .anchored => false,
        };
    }

    /// What it is over.
    pub fn over(calculation: *const Calculation) Over {
        return switch (calculation.*) {
            .of_content => .content,
            .stretch => .stretch,
            .mix => |*mix| mix.over,
            .nodes, .limit, .anchored => .length,
        };
    }

    /// Whether it is over a size of content.
    pub fn isOverContent(calculation: *const Calculation) bool {
        return calculation.over() == .content;
    }

    /// Whether it is what the keyword alone gives, as `content` is.
    pub fn isContent(calculation: *const Calculation) bool {
        return calculation.* == .of_content and deep.eql(calculation.of_content, content.of_content);
    }

    /// The sums that lengths on their way come to, in memory that `ensureRoom`
    /// makes beforehand.
    pub const Sums = struct {
        calculations: std.ArrayList(Calculation) = .empty,
        parts: std.ArrayList(values.Weighted) = .empty,

        /// How many trees a sum adds at most. A length that moves on from where it
        /// is, to another in each frame, would else add one more each time.
        const max_parts = 32;

        pub fn deinit(sums: *Sums, gpa: Allocator) void {
            sums.calculations.deinit(gpa);
            sums.parts.deinit(gpa);
            sums.* = undefined;
        }

        /// Makes room for `len` sums that hold `parts` trees together.
        pub fn ensureRoom(sums: *Sums, gpa: Allocator, len: usize, parts: usize) Allocator.Error!void {
            try sums.calculations.ensureTotalCapacity(gpa, len);
            try sums.parts.ensureTotalCapacity(gpa, parts);
        }

        /// Lets go of every sum, and keeps the memory.
        pub fn clear(sums: *Sums) void {
            sums.calculations.clearRetainingCapacity();
            sums.parts.clearRetainingCapacity();
        }

        /// The sum of `terms`, each times its weight, which none of these sums is
        /// and whose calculations `isMovable`. It lasts as long as their trees,
        /// until `clear`. Asserts that there is room.
        pub fn add(sums: *Sums, terms: []const Term) AnyDistance {
            var base: Distance = .{};
            var is_over: Over = .length;
            const first = sums.parts.items.len;
            for (terms) |term| {
                const others = sums.parts.items.len - first;
                const calculation = term.of.calculation orelse {
                    base.px += term.weight * term.of.distance.px;
                    base.percent += term.weight * term.of.distance.percent;
                    continue;
                };
                if (term.weight != 0 and calculation.over() != .length) is_over = calculation.over();
                switch (calculation.*) {
                    .nodes, .of_content => |nodes| sums.addPart(first, others, .{ .nodes = nodes, .weight = term.weight }),
                    .mix => |*mix| {
                        base.px += term.weight * mix.px;
                        base.percent += term.weight * mix.percent;
                        for (mix.parts) |part| sums.addPart(first, others, .{ .nodes = part.nodes, .weight = term.weight * part.weight });
                    },
                    .stretch => sums.addPart(first, others, .{ .nodes = content.of_content, .weight = term.weight }),
                    .limit, .anchored => unreachable,
                }
            }
            const parts = sums.parts.items[first..];
            if (parts.len == 0) return .{ .distance = base };
            // Where a motion starts or ends, the keyword is alone.
            if (is_over != .length and parts.len == 1 and parts[0].weight == 1 and base.px == 0 and base.percent == 0 and deep.eql(parts[0].nodes, content.of_content)) {
                sums.parts.shrinkRetainingCapacity(first);
                return .{ .calculation = if (is_over == .content) &content else &filled };
            }
            const mixed = sums.calculations.addOneAssumeCapacity();
            mixed.* = .{ .mix = .{ .px = base.px, .percent = base.percent, .parts = parts, .over = is_over } };
            return .{ .calculation = mixed };
        }

        /// Adds `part` to the parts from `first` on, where a tree equal to one of
        /// the `others` first of them, those of the terms before, counts as often
        /// as both say.
        fn addPart(sums: *Sums, first: usize, others: usize, part: values.Weighted) void {
            if (part.weight == 0) return;
            const held = sums.parts.items[first..];
            for (held[0..@min(others, held.len)]) |*other| if (deep.eql(other.nodes, part.nodes)) {
                other.weight += part.weight;
                return;
            };
            if (held.len == max_parts) sums.foldPart(first);
            sums.parts.appendAssumeCapacity(part);
        }

        /// Shares the weight of the lightest part from `first` on among the two beside
        /// it, which a motion left before it and after it.
        fn foldPart(sums: *Sums, first: usize) void {
            const held = sums.parts.items[first..];
            var at: usize = 0;
            for (held[0 .. held.len - 1], 0..) |*part, i| {
                if (@abs(part.weight) < @abs(held[at].weight)) at = i;
            }
            const before = if (at == 0) 0 else held[at].weight / 2;
            if (at != 0) held[at - 1].weight += before;
            held[at + 1].weight += held[at].weight - before;
            _ = sums.parts.orderedRemove(first + at);
        }
    };

    /// The length `t` of the way from `a` to `b`, as `sum` gives it.
    pub fn between(arena: Allocator, a: AnyDistance, b: AnyDistance, t: f32) Allocator.Error!AnyDistance {
        return sum(arena, &.{ .{ .of = a, .weight = 1 - t }, .{ .of = b, .weight = t } });
    }

    /// The sum of `terms`, each times its weight, whose calculations
    /// `isMovable`. What it adds lies in `arena`, beside their trees.
    pub fn sum(arena: Allocator, terms: []const Term) Allocator.Error!AnyDistance {
        var parts: usize = 0;
        for (terms) |term| if (term.of.calculation) |calculation| {
            parts += calculation.countParts();
        };
        var sums: Sums = .{};
        if (parts != 0) try sums.ensureRoom(arena, 1, parts);
        return sums.add(terms);
    }

    /// How many trees one that `isMovable` adds.
    pub fn countParts(calculation: *const Calculation) usize {
        return if (calculation.* == .mix) calculation.mix.parts.len else 1;
    }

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
            .mix => |*mix| mix.resolve(basis, if (mix.over == .stretch) @max(basis - around, 0) else 0),
            .anchored => |*anchored| @floatCast(values.inLayout(anchored.without orelse return 0, basis, 0)),
        };
    }

    /// Its length in pixels where the size of content comes to `size`.
    pub fn resolveContent(calculation: *const Calculation, basis: f32, size: f32) f32 {
        return switch (calculation.*) {
            .stretch, .nodes, .limit, .anchored => size,
            .of_content => |nodes| @floatCast(values.inLayout(nodes, basis, size)),
            .mix => |*mix| if (mix.over != .length) mix.resolve(basis, size) else size,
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

    /// Whether each calculation moves to any other length.
    pub fn isMovable(sides: *const Sides) bool {
        inline for (@typeInfo(Sides).@"struct".field_names) |side| {
            if (@field(sides, side)) |calculation| if (!calculation.isMovable()) return false;
        }
        return true;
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

    /// Whether layout works one of them out over a size that it measures: a
    /// size of content, or `stretch` where nothing says how much room there is.
    pub fn areMeasured(calculations: *const Calculations) bool {
        inline for (@typeInfo(Name).@"enum".field_names) |name| {
            if (@field(calculations, name)) |calculation| if (calculation.* != .stretch and calculation.over() != .length) return true;
        }
        return false;
    }

    /// Whether that of `name` is over a size of content.
    pub fn isOverContent(calculations: *const Calculations, comptime name: Name) bool {
        const calculation = @field(calculations, @tagName(name)) orelse return false;
        return calculation.isOverContent();
    }
};
