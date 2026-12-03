//! The lines CSS Text Decoration 3 and 4 draw with text: under it, over it
//! and through it, in a style, a color and a thickness, and where an
//! underline goes and whether it skips the ink of the glyphs it crosses.
//! `Ui.decorateText` declares one for an element, and a sheet's
//! `text-decoration` and its longhands do too.
//!
//! A decoration does not inherit. The element that declares its lines is
//! the decorating box, and they are drawn across the text of every run and
//! inline box inside it, in its color, and no element inside can take them
//! away, though it adds lines of its own (css-text-decor-3 §2.1). They stop
//! at an atomic inline and at a box out of flow. The three properties CSS
//! inherits, `text-underline-offset`, `text-underline-position` and
//! `text-decoration-skip-ink`, are null here where the element leaves them
//! to the elements around it, as `style.Box.caption_side` is.
//!
//! The unions follow `std.json.Value` (std/json/dynamic.zig), a tagged
//! union of the kinds a value takes, and the struct follows
//! `std.json.ParseOptions` (std/json/static.zig), with its defaults in
//! place, as `style/paint.zig` does.

const std = @import("std");
const geometry = @import("../geometry.zig");
const Color = geometry.Color;

/// Which lines an element draws: CSS's `text-decoration-line`, whose
/// `none` is no line at all.
pub const Lines = bitpack struct(u8) {
    underline: bool = false,
    overline: bool = false,
    line_through: bool = false,
    _: u5 = 0,

    pub const none: Lines = .{};

    /// Whether it draws no line.
    pub fn isNone(lines: Lines) bool {
        return !lines.underline and !lines.overline and !lines.line_through;
    }

    /// The lines of both, as an element inside a decorating box adds its
    /// own to those it takes.
    pub fn with(lines: Lines, more: Lines) Lines {
        return .{
            .underline = lines.underline or more.underline,
            .overline = lines.overline or more.overline,
            .line_through = lines.line_through or more.line_through,
        };
    }
};

/// How each line is drawn: CSS's `text-decoration-style`.
pub const LineStyle = enum(u3) {
    solid,
    /// Two lines, each as thick as the decoration, with as much space
    /// between them.
    double,
    /// Round dots as wide as the line is thick, with gaps as long.
    dotted,
    /// Dashes twice as long as the line is thick, with gaps as long.
    dashed,
    /// A wave whose height and length follow the thickness.
    wavy,
};

/// How thick each line is: CSS's `text-decoration-thickness`.
pub const Thickness = union(enum) {
    /// What zui chooses: a sixteenth of the font size, as WebKit takes it.
    auto,
    /// What the font says of its underline, or `auto` where it says
    /// nothing.
    from_font,
    /// Logical pixels.
    length: f32,
    /// A share of the font size of the text the line is drawn with, as
    /// `10%` is 0.1.
    percent: f32,
};

/// How far an underline moves down from where it would go: CSS's
/// `text-underline-offset`.
pub const Offset = union(enum) {
    /// Where the font and `text-underline-position` put it.
    auto,
    /// Logical pixels, down from the font's underline position, or from
    /// the bottom of the text with `under`.
    length: f32,
    /// A share of the font size of the text the line is drawn with.
    percent: f32,
};

/// Where an underline goes: CSS's `text-underline-position` in a
/// horizontal writing mode, where `left` and `right` read as `auto`.
pub const UnderlinePosition = enum(u2) {
    /// Below the baseline, by a gap that follows the font size, as WebKit
    /// puts it.
    auto,
    /// Where the font's underline metrics put it.
    from_font,
    /// Below the lowest descent of the text, clear of every descender.
    under,
};

/// Whether an underline or an overline leaves gaps where it crosses the
/// glyphs: CSS's `text-decoration-skip-ink`. A line through never does.
pub const SkipInk = enum(u2) {
    /// Leaves gaps around the ink it crosses.
    auto,
    /// Crosses the ink.
    none,
    /// As `auto` for every script, which zui does not tell apart.
    all,
};

/// What an element declares of the decoration of the text inside it.
pub const TextDecoration = struct {
    line: Lines = .{},
    style: LineStyle = .solid,
    /// The color of its lines, or null for the color the element gives its
    /// text: CSS's `currentcolor`.
    color: ?Color = null,
    thickness: Thickness = .auto,
    /// The inherited properties, null where the element takes what the
    /// element around it hands down.
    underline_offset: ?Offset = null,
    underline_position: ?UnderlinePosition = null,
    skip_ink: ?SkipInk = null,

    /// A solid underline in the color of the text, as a link draws.
    pub const underline: TextDecoration = .{ .line = .{ .underline = true } };
    /// A solid line over the text.
    pub const overline: TextDecoration = .{ .line = .{ .overline = true } };
    /// A solid line through the text, as deleted text draws.
    pub const line_through: TextDecoration = .{ .line = .{ .line_through = true } };
};

test Lines {
    try std.testing.expect(Lines.none.isNone());
    const both = (Lines{ .underline = true }).with(.{ .line_through = true });
    try std.testing.expect(both.underline and both.line_through and !both.overline);
    try std.testing.expectEqual(1, @sizeOf(Lines));
}
