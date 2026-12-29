//! CSS's `text-fit` (css-text-5 §1.1): how the text of a paragraph scales to
//! fill its lines.

const std = @import("std");

/// How the font sizes of a paragraph's lines scale to its width.
pub const Fit = struct {
    kind: Kind = .none,
    lines: Lines = .consistent,
    /// The percentage as a factor, or `unlimited`.
    limit: f32 = unlimited,

    pub const none: Fit = .{};

    /// The limit of a value that names no percentage.
    pub const unlimited = std.math.inf(f32);

    pub const Kind = enum(u8) {
        none,
        /// Lines that leave room grow.
        grow,
        /// Lines that are too wide shrink.
        shrink,
    };

    /// Which lines scale, and by what.
    pub const Lines = enum(u8) {
        /// Every line, by the smallest factor that one of them has.
        consistent,
        /// Each by its own, but for the last line and one that a forced break
        /// ends.
        per_line,
        /// Each by its own.
        per_line_all,
    };

    /// The smallest and the largest factor that keep a font drawable.
    const least: f32 = 1.0 / 256.0;
    const most: f32 = 256;

    /// `factor` within what the kind and the limit allow (css-text-5 §1.1.1).
    pub fn hold(fit: Fit, factor: f32) f32 {
        const limit = fit.limit;
        return switch (fit.kind) {
            .none => 1,
            .grow => std.math.clamp(factor, 1, if (limit >= 1) @min(limit, most) else most),
            .shrink => std.math.clamp(factor, if (limit >= 0 and limit <= 1) @max(limit, least) else least, 1),
        };
    }
};

test "a fit holds a factor on its side of 1 and within its limit (css-text-5 §1.1)" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(1, Fit.none.hold(2));
    const grow: Fit = .{ .kind = .grow };
    try expectEqual(2, grow.hold(2));
    try expectEqual(1, grow.hold(0.5));
    try expectEqual(1.5, (Fit{ .kind = .grow, .limit = 1.5 }).hold(2));
    // A limit on the other side of 100% is none.
    try expectEqual(2, (Fit{ .kind = .grow, .limit = 0.5 }).hold(2));
    const shrink: Fit = .{ .kind = .shrink };
    try expectEqual(0.5, shrink.hold(0.5));
    try expectEqual(1, shrink.hold(2));
    try expectEqual(0.75, (Fit{ .kind = .shrink, .limit = 0.75 }).hold(0.5));
    try expectEqual(0.5, (Fit{ .kind = .shrink, .limit = 1.5 }).hold(0.5));
    try expectEqual(0.5, (Fit{ .kind = .shrink, .limit = -0.5 }).hold(0.5));
    // A line with no room for its text keeps a font of some size.
    try std.testing.expect(shrink.hold(-1) > 0);
}
