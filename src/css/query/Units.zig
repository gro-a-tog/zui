//! The container query units of css-contain-3 §container-lengths, in a
//! sheet read at run time. `cqw` and `cqi` are a hundredth of the inline
//! size of the nearest query container that answers a query along that
//! axis, `cqh` and `cqb` of its block size, and `cqmin` and `cqmax` the
//! smaller and the larger of the two. An axis with no such container
//! takes the small viewport size, which in zui is the window's.
//!
//! The cascade reads a value only once, from a class compiled when the
//! sheet is read, and a value in these units needs the element's
//! container. Every value of a length that `calc()` can make is affine in
//! the four sizes, so `Scaled` keeps the value with each unit at nothing
//! and, for each size the value has a unit of, the value with that size
//! at 100 pixels, and `resolve` blends them for an element. `writeValue`
//! writes the declarations those classes are compiled from. A value in a
//! math function other than `calc()`, such as `min()`, is not affine, and
//! the cascade leaves it out.
//!
//! Modelled on `values.Numeric.resolve`, which turns a unit that needs
//! context into pixels once the context is known.

const std = @import("std");
const Sheet = @import("../Sheet.zig");
const Style = @import("../cascade/Style.zig");
const tokenizer = @import("../tokenizer.zig");
const values = @import("../values.zig");
const Units = @This();

/// The four sizes, by `Basis`, in logical pixels.
sizes: [4]f32,

/// What one of the units measures.
pub const Basis = enum(u2) {
    inline_size,
    block_size,
    min,
    max,

    /// What `unit` measures, or null for a unit of no container.
    pub fn of(unit: values.Unit) ?Basis {
        return switch (unit) {
            .cqw, .cqi => .inline_size,
            .cqh, .cqb => .block_size,
            .cqmin => .min,
            .cqmax => .max,
            else => null,
        };
    }
};

/// The four sizes from the content box of the container along each axis,
/// zui's inline axis being the horizontal one.
pub fn init(inline_size: f32, block_size: f32) Units {
    return .{ .sizes = .{ inline_size, block_size, @min(inline_size, block_size), @max(inline_size, block_size) } };
}

/// The sizes a value of the tokens in `value` has units of.
pub const Found = struct {
    bases: std.EnumSet(Basis) = .empty,
    /// Whether a unit stands inside a math function other than `calc()`.
    is_affine: bool = true,
};

/// What container query units the tokens of `value` hold, or null for
/// none.
pub fn find(sheet: *const Sheet, value: Sheet.Range) ?Found {
    var found: Found = .{};
    var other_functions: u32 = 0;
    var depth_stack: [16]bool = undefined;
    var depth: usize = 0;
    for (value.start..value.end) |i| {
        const token = sheet.tokens[i];
        switch (token.tag) {
            .function, .l_paren => {
                const is_calc = token.tag == .l_paren or std.ascii.eqlIgnoreCase(sheet.tokenText(@intCast(i)), "calc(");
                if (depth < depth_stack.len) depth_stack[depth] = !is_calc;
                depth += 1;
                if (!is_calc) other_functions += 1;
            },
            .r_paren => if (depth > 0) {
                depth -= 1;
                if (depth < depth_stack.len and depth_stack[depth]) other_functions -= 1;
            },
            .dimension => {
                const numeric = values.Numeric.fromToken(token, sheet.source) orelse continue;
                const basis = Basis.of(numeric.unit) orelse continue;
                found.bases.insert(basis);
                if (other_functions != 0) found.is_affine = false;
            },
            else => {},
        }
    }
    return if (found.bases.count() == 0) null else found;
}

/// Writes the tokens of `value` with each container query unit in pixels:
/// those of `probe` at their number, as if its size were 100 pixels, and
/// the rest at nothing.
pub fn writeValue(writer: *std.Io.Writer, sheet: *const Sheet, value: Sheet.Range, probe: ?Basis) std.Io.Writer.Error!void {
    for (value.start..value.end) |i| {
        const token = sheet.tokens[i];
        const text = sheet.tokenText(@intCast(i));
        if (token.tag == .dimension) {
            if (values.Numeric.fromToken(token, sheet.source)) |numeric| {
                if (Basis.of(numeric.unit)) |basis| {
                    if (probe == basis) {
                        try writer.print("{s}px", .{text[0 .. text.len - tokenizer.unit(text).len]});
                    } else {
                        try writer.writeAll("0px");
                    }
                    continue;
                }
            }
        }
        try writer.writeAll(text);
    }
}

/// A value in container query units: the value with each unit at nothing,
/// and for each size, the value with that size at 100 pixels, or null
/// where it has no unit of that size.
pub const Scaled = struct {
    base: Style.Value,
    probes: [4]?Style.Value,
    /// For a value of `min()` or `max()`, which no blend of the sizes
    /// makes, the function and the values of its arguments, each a blend.
    /// The base and probes of this one are then not read.
    choice: ?Choice = null,

    pub const Choice = struct {
        op: enum { min, max },
        /// How many values of arguments follow this one in its list, which
        /// `args` points at once the list is final.
        count: u8,
        args: []const Scaled = &.{},
    };

    /// The scaled value of `base` and `probes`, or null when they are not
    /// lengths of one shape, which no blend can make one value of.
    pub fn init(base: Style.Value, probes: [4]?Style.Value) ?Scaled {
        _ = numbersOf(base) orelse return null;
        for (probes) |probe| {
            const found = probe orelse continue;
            if (std.meta.activeTag(found) != std.meta.activeTag(base)) return null;
            _ = numbersOf(found) orelse return null;
        }
        return .{ .base = base, .probes = probes };
    }

    /// The value that the arguments `args`, each a blend, give `choice`
    /// for a container whose sizes are `units`: the one that comes out
    /// least for `min()`, or most for `max()` (css-values-4 §comp-func).
    /// Out of line, so that `resolve` of a blend inlines as it did.
    noinline fn choose(choice: Choice, units: Units) Style.Value {
        const args = choice.args;
        var best = args[0].blend(units);
        for (args[1..]) |arg| {
            const value = arg.blend(units);
            const is_better = switch (choice.op) {
                .min => numbersOf(value).?[0] < numbersOf(best).?[0],
                .max => numbersOf(value).?[0] > numbersOf(best).?[0],
            };
            if (is_better) best = value;
        }
        return best;
    }

    /// Whether the blends `args` can be compared as `choose` compares
    /// them: each a single length of one shape.
    pub fn canChoose(args: []const Scaled) bool {
        for (args) |arg| {
            if (std.meta.activeTag(arg.base) != std.meta.activeTag(args[0].base)) return false;
            const numbers = numbersOf(arg.base) orelse return false;
            if (numbers[1] != 0 or numbers[2] != 0 or numbers[3] != 0) return false;
        }
        return true;
    }

    /// The value for a container whose sizes are `units`.
    pub fn resolve(scaled: Scaled, units: Units) Style.Value {
        if (scaled.choice) |choice| return choose(choice, units);
        return scaled.blend(units);
    }

    /// The blend of the base and the probes for a container whose sizes
    /// are `units`.
    fn blend(scaled: Scaled, units: Units) Style.Value {
        const base = numbersOf(scaled.base).?;
        var result = base;
        for (scaled.probes, units.sizes) |probe, size| {
            const at = numbersOf(probe orelse continue).?;
            for (&result, base, at) |*slot, low, high| slot.* += (high - low) * size / 100;
        }
        return withNumbers(scaled.base, result);
    }
};

/// The lengths of a value, by the fields of its shape, or null for a value
/// that holds none a blend can scale.
fn numbersOf(value: Style.Value) ?[4]f32 {
    return switch (value) {
        .length => |length| .{ length, 0, 0, 0 },
        .sizing => |sizing| switch (sizing) {
            .fixed => |length| .{ length, 0, 0, 0 },
            else => null,
        },
        .size => |size| switch (size) {
            .fixed => |length| .{ length, 0, 0, 0 },
            else => null,
        },
        .extent => |extent| if (extent.offset != 0) null else switch (extent.sizing) {
            .fixed => |length| .{ length, 0, 0, 0 },
            else => null,
        },
        .basis => |basis| switch (basis) {
            .fixed => |length| .{ length, 0, 0, 0 },
            else => null,
        },
        .distance => |distance| .{ distance orelse return null, 0, 0, 0 },
        .mixed => |mixed| switch (mixed.length) {
            .fixed => |length| .{ length, 0, 0, 0 },
            else => null,
        },
        .mixed_basis => |mixed| switch (mixed.length) {
            .fixed => |length| .{ length, 0, 0, 0 },
            else => null,
        },
        .gap => |gap| if (gap.percent != 0) null else .{ gap.px, 0, 0, 0 },
        .padding => |padding| if (!std.meta.eql(padding.share, .{})) null else .{ padding.px.top, padding.px.right, padding.px.bottom, padding.px.left },
        .edges => |edges| .{ edges.top, edges.right, edges.bottom, edges.left },
        .corners => |corners| .{ corners.top_left, corners.top_right, corners.bottom_right, corners.bottom_left },
        else => null,
    };
}

/// `value` with the lengths `numbers`, in the order `numbersOf` gives.
fn withNumbers(value: Style.Value, numbers: [4]f32) Style.Value {
    return switch (value) {
        .length => .{ .length = numbers[0] },
        .sizing => .{ .sizing = .{ .fixed = numbers[0] } },
        .size => .{ .size = .{ .fixed = numbers[0] } },
        .extent => .{ .extent = .{ .sizing = .{ .fixed = numbers[0] } } },
        .basis => .{ .basis = .{ .fixed = numbers[0] } },
        .distance => .{ .distance = numbers[0] },
        .mixed => .{ .mixed = .{ .length = .{ .fixed = numbers[0] } } },
        .mixed_basis => .{ .mixed_basis = .{ .length = .{ .fixed = numbers[0] } } },
        .gap => .{ .gap = .pixels(numbers[0]) },
        .padding => .{ .padding = .{ .px = .{ .top = numbers[0], .right = numbers[1], .bottom = numbers[2], .left = numbers[3] } } },
        .edges => .{ .edges = .{ .top = numbers[0], .right = numbers[1], .bottom = numbers[2], .left = numbers[3] } },
        .corners => .{ .corners = .{ .top_left = numbers[0], .top_right = numbers[1], .bottom_right = numbers[2], .bottom_left = numbers[3] } },
        else => unreachable,
    };
}

const testing = std.testing;

test "the sizes each unit measures, css-contain-3 §container-lengths" {
    const units: Units = .init(300, 200);
    try testing.expectEqualSlices(f32, &.{ 300, 200, 200, 300 }, &units.sizes);
    try testing.expectEqual(Basis.inline_size, Basis.of(.cqw).?);
    try testing.expectEqual(Basis.inline_size, Basis.of(.cqi).?);
    try testing.expectEqual(Basis.block_size, Basis.of(.cqb).?);
    try testing.expectEqual(Basis.max, Basis.of(.cqmax).?);
    try testing.expectEqual(null, Basis.of(.vw));
}

test "a value in container units is found, written with each size at 100 pixels, and blended back" {
    var sheet = try Sheet.parse(testing.allocator,
        \\.a { padding: 10cqw calc(4px + 5cqh); width: min(10cqw, 4px); height: 2vw }
    , null);
    defer sheet.deinit(testing.allocator);
    const d = sheet.declarations;
    const found = find(&sheet, d[0].value).?;
    try testing.expect(found.is_affine);
    try testing.expect(found.bases.contains(.inline_size) and found.bases.contains(.block_size));
    try testing.expect(!found.bases.contains(.min));
    try testing.expect(!find(&sheet, d[1].value).?.is_affine);
    try testing.expectEqual(null, find(&sheet, d[2].value));

    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try writeValue(&writer, &sheet, d[0].value, .block_size);
    try testing.expectEqualStrings("0px calc(4px + 5px)", writer.buffered());

    // `padding: 10cqw calc(4px + 5cqh)` in a container 300 by 200.
    const scaled = Scaled.init(.{ .edges = .symmetric(0, 4) }, .{ .{ .edges = .symmetric(10, 4) }, .{ .edges = .symmetric(0, 9) }, null, null }).?;
    try testing.expectEqual(Style.Value{ .edges = .symmetric(30, 14) }, scaled.resolve(.init(300, 200)));
    // A width that is a fraction is no length a blend can scale.
    try testing.expectEqual(null, Scaled.init(.{ .sizing = .{ .percent = 0.5 } }, .{ .{ .sizing = .{ .fixed = 4 } }, null, null, null }));
    try testing.expectEqual(null, Scaled.init(.{ .length = 0 }, .{ .{ .sizing = .{ .fixed = 4 } }, null, null, null }));
}
