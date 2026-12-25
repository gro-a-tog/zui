//! The properties of css-borders-4 that size corners, and those that size and
//! shape them at once: the corners each names.

const std = @import("std");

/// A corner of a box, named as the field of `geometry.Corners` that holds its
/// radius.
pub const Corner = enum { top_left, top_right, bottom_right, bottom_left };

/// What a property sets.
pub const Set = struct {
    /// The corners, in the order its values name them.
    corners: []const Corner,
    /// Whether it sets their shapes too, as `corner` and its kin do.
    has_shapes: bool,
};

/// What the physical property `name` sets, or null for one that sets the
/// radius of no single side or corner.
pub fn of(name: []const u8) ?Set {
    return sets.get(name);
}

/// Each property by its name. `border-radius` is not among them.
pub const list = entries: {
    const names = [_]struct { []const u8, []const Corner }{
        .{ "top-left", &.{.top_left} },
        .{ "top-right", &.{.top_right} },
        .{ "bottom-right", &.{.bottom_right} },
        .{ "bottom-left", &.{.bottom_left} },
        .{ "top", &.{ .top_left, .top_right } },
        .{ "right", &.{ .top_right, .bottom_right } },
        .{ "bottom", &.{ .bottom_left, .bottom_right } },
        .{ "left", &.{ .top_left, .bottom_left } },
    };
    var entries: [2 * names.len + 1]struct { []const u8, Set } = undefined;
    for (names, 0..) |name, i| {
        entries[2 * i] = .{ "border-" ++ name[0] ++ "-radius", .{ .corners = name[1], .has_shapes = false } };
        entries[2 * i + 1] = .{ "corner-" ++ name[0], .{ .corners = name[1], .has_shapes = true } };
    }
    entries[2 * names.len] = .{ "corner", .{ .corners = &.{ .top_left, .top_right, .bottom_right, .bottom_left }, .has_shapes = true } };
    break :entries entries;
};

const sets = std.StaticStringMap(Set).initComptime(list);

test of {
    try std.testing.expectEqualSlices(Corner, &.{ .bottom_left, .bottom_right }, of("border-bottom-radius").?.corners);
    try std.testing.expect(!of("border-top-left-radius").?.has_shapes);
    try std.testing.expect(of("corner-left").?.has_shapes);
    try std.testing.expectEqual(4, of("corner").?.corners.len);
    try std.testing.expectEqual(null, of("border-radius"));
    try std.testing.expectEqual(null, of("corner-top-shape"));
}
