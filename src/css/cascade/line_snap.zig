//! The widths of borders, outlines and column rules, which compute to whole
//! device pixels (css-values-4 §snap-a-length-as-a-border-width), so that a
//! line draws as sharp at a fractional scale as at a whole one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../../geometry.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");

/// What widths the rules of a sheet give lines.
pub const Kind = enum {
    /// No rule sets one.
    none,
    /// Each is a whole number of logical pixels, or waits for its element.
    whole,
    /// One lies between two logical pixels.
    split,

    /// What the declarations of `rules` give.
    pub fn of(rules: *const Rules) Kind {
        var kind: Kind = .none;
        for (rules.applications) |application| {
            if (!isWidth(application.property)) continue;
            if (application.value & Rules.contextual_value == 0) {
                if (application.value & Rules.scaled_value != 0) return .split;
                const is_whole = switch (rules.values[application.value]) {
                    .length => |length| length == @floor(length),
                    .edges => |edges| for ([_]f32{ edges.top, edges.right, edges.bottom, edges.left }) |length| {
                        if (length != @floor(length)) break false;
                    } else true,
                    else => true,
                };
                if (!is_whole) return .split;
            }
            kind = .whole;
        }
        return kind;
    }
};

/// Whether `property` is the width of a line.
pub fn isWidth(property: Style.Property) bool {
    return switch (property) {
        .border_widths, .border_top_width, .border_right_width, .border_bottom_width, .border_left_width, .outline_width, .column_rule_width => true,
        else => false,
    };
}

/// `width` as a line draws it at `scale`, in logical pixels: the whole device
/// pixels in it, and one where it is thinner than that.
pub fn snapped(width: f32, scale: f32) f32 {
    const pixels = width * scale;
    const whole = @floor(pixels + tolerance);
    if (pixels <= 0 or (whole != 0 and pixels - whole <= tolerance)) return width;
    return @max(whole, 1) / scale;
}

/// How far a product with the scale may lie from the whole number it stands
/// for, in device pixels.
const tolerance = 1.0 / 1024.0;

/// `value` of `property` with each width of it snapped at `scale`.
pub fn snappedValue(property: Style.Property, value: Style.Value, scale: f32) Style.Value {
    if (!isWidth(property)) return value;
    return switch (value) {
        .length => |length| .{ .length = snapped(length, scale) },
        .edges => |edges| .{ .edges = snappedEdges(edges, scale) },
        else => value,
    };
}

fn snappedEdges(edges: geometry.Edges, scale: f32) geometry.Edges {
    return .{
        .top = snapped(edges.top, scale),
        .right = snapped(edges.right, scale),
        .bottom = snapped(edges.bottom, scale),
        .left = snapped(edges.left, scale),
    };
}

/// Snaps the width of each line of `computed` at `scale`. Out of line, as few
/// sheets set a width between two device pixels.
pub noinline fn snap(arena: Allocator, computed: *Style, scale: f32) Allocator.Error!void {
    computed.border_widths = snappedEdges(computed.border_widths, scale);
    // These start above 0, which would give each element an outline's group.
    if (computed.hasRare(.layers)) try snapOne(arena, computed, .outline_width, scale);
    if (computed.hasRare(.columns)) try snapOne(arena, computed, .column_rule_width, scale);
}

fn snapOne(arena: Allocator, computed: *Style, property: Style.Property, scale: f32) Allocator.Error!void {
    const width = computed.get(property).length;
    const whole = snapped(width, scale);
    if (whole != width) try computed.set(arena, property, .{ .length = whole });
}

test snapped {
    const Case = struct { f32, f32, f32 };
    for ([_]Case{
        .{ 0, 1, 0 },         .{ 0.3, 1, 1 },    .{ 1, 1, 1 },              .{ 1.9, 1, 1 },         .{ 2.1, 1, 2 },
        .{ 1, 2, 1 },         .{ 0.5, 2, 0.5 },  .{ 0.7, 2, 0.5 },          .{ 1, 1.5, 2.0 / 3.0 }, .{ 2, 1.5, 2 },
        .{ 3, 4.0 / 3.0, 3 }, .{ 1, 1.25, 0.8 }, .{ 0.25, 1.5, 2.0 / 3.0 },
    }) |case| {
        const width, const scale, const expected = case;
        try std.testing.expectApproxEqAbs(expected, snapped(width, scale), 1e-6);
    }
}
