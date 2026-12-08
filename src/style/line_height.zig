//! A line height as zui's text fields hold it: one `f32` for the three
//! kinds of value CSS's `line-height` takes (CSS 2.2 §10.8.1).
//!
//! - A positive value is a length in logical pixels, which a length or a
//!   percentage computes to, and which inherits as that length.
//! - 0 is `normal`: the distance the font's metrics give.
//! - A negative value −n is the number n, which multiplies the font size of
//!   each element that takes it, and which inherits as the number, so that
//!   a text of another size inside takes its own size times n.
//!
//! The text styles hold this, from `style.Text` and `style.Inherited`
//! through the cascade's `Style` to the tape's text rows, and `of` gives
//! the distance once the font size is known, where layout turns a text into
//! device pixels. Free functions over a float, as std/math/float.zig keeps
//! its helpers.

const std = @import("std");

/// `normal`: the distance the font's metrics give.
pub const normal: f32 = 0;

/// The line height `n` times the font size, as CSS's unitless
/// `line-height: n`: `.line_height = style.line_height.times(1.5)`.
pub inline fn times(n: f32) f32 {
    return -n;
}

/// Whether `line_height` is a number, which multiplies the font size.
pub inline fn isNumber(line_height: f32) bool {
    return line_height < 0;
}

/// The distance from one baseline to the next of a text whose font size is
/// `size` and whose line height is `line_height`, in the unit of `size`,
/// or 0 for what the font's metrics give.
pub inline fn of(line_height: f32, size: f32) f32 {
    return if (line_height < 0) -line_height * size else line_height;
}

test of {
    try std.testing.expectEqual(24, of(24, 16));
    try std.testing.expectEqual(normal, of(normal, 16));
    try std.testing.expectEqual(24, of(times(1.5), 16));
    try std.testing.expectEqual(30, of(times(1.5), 20));
    try std.testing.expect(isNumber(times(1)));
    try std.testing.expect(!isNumber(20));
}
