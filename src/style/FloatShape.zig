//! What the lines beside a float wrap around, as css-shapes-1 gives it with
//! `shape-outside`, `shape-margin` and `shape-image-threshold`.

const std = @import("std");
const geometry = @import("../geometry.zig");
const paint = @import("paint.zig");
const shapes = @import("shape.zig");

const FloatShape = @This();

outside: Outside,
/// How far the shape grows on every side. A share is of the width of the
/// float's containing block.
margin: paint.Distance = .{},
/// The alpha past which a pixel of an image is part of the shape.
threshold: f32 = 0,
/// The corners of the float's border box, which the edge of each of its boxes
/// follows. The cascade takes them from the element's own.
corners: Corners = .{},

/// The value of `shape-outside` past `none`.
pub const Outside = union(enum) {
    /// A basic shape in a box of the float, or the edge of the box.
    shape: shapes.ClipPath,
    /// The pixels of an image as large as the content box that are more opaque
    /// than `threshold`.
    image: paint.Image,

    /// Whether the corners of the float are part of it.
    pub fn hasCorners(outside: *const Outside) bool {
        return outside.* == .shape and outside.shape.shape == null;
    }
};

pub const Corners = struct {
    radius: geometry.Corners = .{},
    contour: paint.Contour = .{},
};

test "only the edge of a box takes the corners of the float" {
    const edge: Outside = .{ .shape = .{ .box = .margin_box } };
    const circle: Outside = .{ .shape = .{ .shape = .{ .circle = .{} } } };
    try std.testing.expect(edge.hasCorners());
    try std.testing.expect(!circle.hasCorners());
    try std.testing.expect(!(Outside{ .image = .none }).hasCorners());
}
