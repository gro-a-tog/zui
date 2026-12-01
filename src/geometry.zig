//! Plain values in logical pixels: points, sizes, rectangles, edges, corners
//! and colors.
//!
//! The layouts are `extern` because scene records embed these values byte for
//! byte, and a renderer reads them from a GPU buffer.

const std = @import("std");

/// A position, or an offset between two positions.
pub const Point = extern struct {
    x: f32 = 0,
    y: f32 = 0,
};

/// A width and a height.
pub const Size = extern struct {
    w: f32 = 0,
    h: f32 = 0,
};

/// An axis-aligned rectangle: its top-left corner and its size.
pub const Rect = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
};

/// One length for each side of a rectangle.
pub const Edges = extern struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    /// The same length on every side.
    pub fn all(length: f32) Edges {
        return .{ .top = length, .right = length, .bottom = length, .left = length };
    }

    /// One length for the left and right sides, and one for the top and bottom.
    pub fn symmetric(horizontal: f32, vertical: f32) Edges {
        return .{ .top = vertical, .right = horizontal, .bottom = vertical, .left = horizontal };
    }
};

/// One radius for each corner of a rectangle.
pub const Corners = extern struct {
    top_left: f32 = 0,
    top_right: f32 = 0,
    bottom_right: f32 = 0,
    bottom_left: f32 = 0,

    /// The same radius on every corner.
    pub fn all(radius: f32) Corners {
        return .{ .top_left = radius, .top_right = radius, .bottom_right = radius, .bottom_left = radius };
    }
};

/// A color in sRGB with straight alpha, 8 bits for each channel.
pub const Color = extern struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8,

    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

    /// An opaque color from `0xRRGGBB`.
    pub fn rgb(hex: u24) Color {
        return .{ .r = @truncate(hex >> 16), .g = @truncate(hex >> 8), .b = @truncate(hex), .a = 255 };
    }

    /// A color from `0xRRGGBBAA`.
    pub fn rgba(hex: u32) Color {
        return .{ .r = @truncate(hex >> 24), .g = @truncate(hex >> 16), .b = @truncate(hex >> 8), .a = @truncate(hex) };
    }
};

test Color {
    try std.testing.expectEqual(Color{ .r = 0x11, .g = 0x22, .b = 0x33, .a = 0xff }, Color.rgb(0x112233));
    try std.testing.expectEqual(Color{ .r = 0x11, .g = 0x22, .b = 0x33, .a = 0x44 }, Color.rgba(0x11223344));
}

test Edges {
    try std.testing.expectEqual(Edges{ .top = 2, .right = 2, .bottom = 2, .left = 2 }, Edges.all(2));
    try std.testing.expectEqual(Edges{ .top = 4, .right = 8, .bottom = 4, .left = 8 }, Edges.symmetric(8, 4));
}
