//! The lines CSS Text Decoration 3 and 4 draw with text, which
//! `Ui.decorateText` or a sheet's `text-decoration` declares. A decoration
//! does not inherit: the element that declares it draws its lines across
//! the text of every run and inline box inside it, and no element inside
//! can take them away (css-text-decor-3 §2.1).

const std = @import("std");
const geometry = @import("../geometry.zig");
const Color = geometry.Color;
const paint = @import("paint.zig");
const Distance = paint.Distance;
const Calculation = @import("calculation.zig").Calculation;

/// Which lines an element draws: CSS's `text-decoration-line`, whose
/// `none` is no line at all.
pub const Lines = bitpack struct(u8) {
    underline: bool = false,
    overline: bool = false,
    line_through: bool = false,
    mistake: Mistake = .none,
    _: u3 = 0,

    pub const none: Lines = .{};

    /// The line that marks a mistake, which takes the place of the three
    /// (css-text-decor-4 §2.1).
    pub const Mistake = enum(u2) { none, spelling, grammar };

    /// Whether it draws no line.
    pub fn isNone(lines: Lines) bool {
        return !lines.underline and !lines.overline and !lines.line_through and lines.mistake == .none;
    }

    /// The lines of both, as an element inside a decorating box adds its
    /// own to those it takes.
    pub fn with(lines: Lines, more: Lines) Lines {
        return .{
            .underline = lines.underline or more.underline,
            .overline = lines.overline or more.overline,
            .line_through = lines.line_through or more.line_through,
            .mistake = if (more.mistake == .none) lines.mistake else more.mistake,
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
    /// Both, as a `calc()` adds them.
    sum: Distance,
    /// What a math function of the two gives.
    calculation: *const Calculation,

    /// The thickness that `distance` gives.
    pub fn ofDistance(distance: paint.AnyDistance) Thickness {
        return made(Thickness, distance);
    }

    /// Its length, or null for a keyword.
    pub fn asDistance(thickness: Thickness) ?paint.AnyDistance {
        return lengthOf(thickness);
    }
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
    /// Both, as a `calc()` adds them.
    sum: Distance,
    /// What a math function of the two gives.
    calculation: *const Calculation,

    /// The offset that `distance` gives.
    pub fn ofDistance(distance: paint.AnyDistance) Offset {
        return made(Offset, distance);
    }

    /// Its length, or null for a keyword.
    pub fn asDistance(offset: Offset) ?paint.AnyDistance {
        return lengthOf(offset);
    }
};

fn made(comptime T: type, any: paint.AnyDistance) T {
    if (any.calculation) |calculation| return .{ .calculation = calculation };
    const distance = any.distance;
    if (distance.percent == 0) return .{ .length = distance.px };
    return if (distance.px == 0) .{ .percent = distance.percent } else .{ .sum = distance };
}

fn lengthOf(value: anytype) ?paint.AnyDistance {
    return switch (value) {
        .length => |length| .pixels(length),
        .percent => |share| .share(share),
        .sum => |distance| .{ .distance = distance },
        .calculation => |calculation| .{ .calculation = calculation },
        else => null,
    };
}

/// Where an underline goes: CSS's `text-underline-position`
/// (css-text-decor-4 §2.7).
pub const UnderlinePosition = bitpack struct(u8) {
    line: Line = .auto,
    side: Side = .auto,
    _: u4 = 0,

    pub const auto: UnderlinePosition = .{};
    pub const from_font: UnderlinePosition = .{ .line = .from_font };
    pub const under: UnderlinePosition = .{ .line = .under };

    /// Beside the alphabetic baseline.
    pub const Line = enum(u2) {
        /// Below the baseline, by a gap that follows the font size, as WebKit
        /// puts it.
        auto,
        /// Where the font's underline metrics put it.
        from_font,
        /// Below the lowest descent of the text, clear of every descender.
        under,
    };

    /// Beside a vertical line, which text that reads horizontally ignores.
    pub const Side = enum(u2) {
        /// The one that the language of the text has.
        auto,
        left,
        right,
    };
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

/// How far the ends of each line move inward from those of the text it is
/// drawn with: CSS's `text-decoration-inset`. A negative distance moves an
/// end outward, and a percentage is of the width of the decorating box.
pub const Inset = union(enum) {
    /// So far that the lines of two elements side by side stay apart.
    auto,
    ends: struct { start: paint.AnyDistance = .{}, end: paint.AnyDistance = .{} },

    pub const zero: Inset = .{ .ends = .{} };
};

/// What an element declares of the decoration of the text inside it.
pub const TextDecoration = struct {
    line: Lines = .{},
    style: LineStyle = .solid,
    /// The color of its lines, or null for the color the element gives its
    /// text: CSS's `currentcolor`.
    color: ?Color = null,
    thickness: Thickness = .auto,
    inset: Inset = .zero,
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

    /// What the lines draw that mark `mistake`: a red wave for one of spelling
    /// and a green one for one of grammar, whatever else the element declares
    /// (css-text-decor-4 §2.1).
    pub fn marking(mistake: Lines.Mistake) TextDecoration {
        return .{ .line = .{ .underline = true, .mistake = mistake }, .style = .wavy, .color = if (mistake == .spelling) .rgb(0xff0000) else .rgb(0x008000) };
    }
};

test Lines {
    try std.testing.expect(Lines.none.isNone());
    const both = (Lines{ .underline = true }).with(.{ .line_through = true });
    try std.testing.expect(both.underline and both.line_through and !both.overline);
    try std.testing.expectEqual(1, @sizeOf(Lines));
}
