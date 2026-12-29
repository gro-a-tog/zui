//! How the lines of one paragraph scale to its width, as `text-fit` asks
//! (css-text-5 §1.1). The lines are cut at the fonts' own sizes first, each
//! factor comes from the room its line leaves, and the content is built again
//! with every run at its line's factor and laid out at the same line ends. Two
//! layouts of a line tell how much of it scales, so a line that holds lengths
//! beside its text takes a third.

const std = @import("std");
const Allocator = std.mem.Allocator;
const inline_layout = @import("inline.zig");
const wrap = @import("../text/wrap.zig");
const Fit = @import("../style/text_fit.zig").Fit;
const Box = inline_layout.Box;

/// What a paragraph keeps of how its lines scale.
pub const Fits = struct {
    state: State = .off,
    fit: Fit = .none,
    /// The byte where a first line in a look of its own size ends, whose forced
    /// break is none of the text's.
    first_end: u32 = whole,
    /// The lines as the first layout cut them, or none where nothing scales.
    lines: std.ArrayList(Line) = .empty,
    /// The metrics of the paragraph's boxes on each line that `Line.boxes`
    /// names, one after another.
    boxes: std.ArrayList(Box) = .empty,
    /// Whether the content is built with a factor other than 1.
    is_scaled: bool = false,
    /// Whether a clamp dropped lines after the last.
    is_clamped: bool = false,
    /// What `lines` was found for.
    found: Key = .{},

    /// The state of a paragraph that scales no line.
    pub const none: Fits = .{};

    pub const whole = std.math.maxInt(u32);

    pub const State = enum(u8) {
        /// The paragraph scales no line.
        off,
        /// The next layout cuts the lines and notes them.
        finding,
        /// The lines are laid out at the factors that their widths gave, and
        /// at those that a layout at others gave.
        guessed,
        solved,
        /// The factors stand while `found` does.
        found,
    };

    /// What the factors follow besides the content's own bytes and styles.
    pub const Key = struct {
        contents: u32 = 0,
        limit: f32 = 0,
        can_fit: bool = false,
        max_lines: u32 = 0,
        goes_on: bool = false,
        is_unbalanced: bool = false,
    };

    pub const Line = struct {
        /// The byte of the first glyph after it.
        end: u32,
        /// The byte where the ellipsis of a clamp goes, or `whole`.
        shown_end: u32 = whole,
        is_soft: bool,
        /// Whether a glyph of a text stands on it.
        holds_text: bool,
        /// The room it has, and what it holds without the white space at its
        /// end, at a factor of 1 and at `factor`.
        room: f32,
        own_width: f32,
        width: f32,
        factor: f32 = 1,
        /// Where its boxes start in `Fits.boxes`, or `whole` where the content
        /// has them.
        boxes: u32 = whole,

        /// The factor at which it fills its room, from its width at the
        /// factor it has.
        fn solve(line: Line) f32 {
            if (line.factor == 1) return if (line.own_width > 0) line.room / line.own_width else 1;
            // What scales, and what does not.
            const scalable = (line.width - line.own_width) / (line.factor - 1);
            if (!(scalable > 0)) return line.factor;
            return (line.room - (line.own_width - scalable)) / scalable;
        }

        /// Whether it fills its room closely enough at a factor of 1.
        fn isFilled(line: Line) bool {
            return @abs(line.room - line.own_width) <= wrap.tolerance;
        }
    };

    pub fn deinit(fits: *Fits, gpa: Allocator) void {
        fits.lines.deinit(gpa);
        fits.boxes.deinit(gpa);
        fits.* = undefined;
    }

    /// Readies the paragraph to scale its lines as `fit` asks, whose content is
    /// being built. Factors that stood go, since what they followed changed.
    pub fn open(fits: *Fits, fit: Fit, first_end: u32) void {
        fits.fit = fit;
        fits.first_end = first_end;
        fits.boxes.clearRetainingCapacity();
        if (fit.kind == .none) fits.close() else if (fits.state == .off or fits.state == .found) fits.restart();
    }

    /// Whether the next layout cuts the lines for their factors, or at them.
    pub fn isActive(fits: *const Fits) bool {
        return fits.state == .finding or fits.is_scaled;
    }

    /// Scales no line.
    pub fn close(fits: *Fits) void {
        fits.state = .off;
        fits.is_scaled = false;
    }

    fn restart(fits: *Fits) void {
        fits.state = .finding;
        fits.is_scaled = false;
        fits.lines.clearRetainingCapacity();
    }

    /// The index of the line that the byte at `offset` is on.
    pub fn lineAt(fits: *const Fits, offset: u32) usize {
        return @min(std.sort.upperBound(Line, fits.lines.items, offset, order), fits.lines.items.len - 1);
    }

    fn order(offset: u32, line: Line) std.math.Order {
        return std.math.order(offset, line.end);
    }

    /// The factor of the text at byte `offset`.
    pub fn factorAt(fits: *const Fits, offset: u32) f32 {
        return if (fits.is_scaled) fits.lines.items[fits.lineAt(offset)].factor else 1;
    }

    /// The factor of every line where one scales them all, or 1.
    pub fn commonFactor(fits: *const Fits) f32 {
        return if (fits.fit.lines == .consistent) fits.factorAt(0) else 1;
    }

    /// The factor of line `index` where the lines scale apart, or 1.
    pub fn ownFactor(fits: *const Fits, index: usize) f32 {
        return if (fits.is_scaled and fits.fit.lines != .consistent) fits.lines.items[index].factor else 1;
    }

    /// The factor of the last line, or 1.
    pub fn lastFactor(fits: *const Fits) f32 {
        return if (fits.is_scaled) fits.lines.items[fits.lines.items.len - 1].factor else 1;
    }

    /// The factor of the mark that a clamp ends the last line in, where
    /// `ends_clamp`, or of those of the lines that are too wide at the least
    /// factor.
    pub fn markFactor(fits: *const Fits, ends_clamp: bool) f32 {
        if (ends_clamp or !fits.is_scaled) return fits.lastFactor();
        var least = std.math.inf(f32);
        for (fits.lines.items) |line| least = @min(least, line.factor);
        return least;
    }

    /// The metrics of the boxes on line `index`, `base` with the font of the
    /// line's factor, or `base` where that is the line's.
    pub fn boxesOf(fits: *const Fits, index: usize, base: []const Box) []const Box {
        const start = fits.lines.items[index].boxes;
        if (start == whole) return base;
        const own = fits.boxes.items[start..][0..base.len];
        for (own, base) |*box, from| box.* = measured(from, box.*);
        return own;
    }

    /// `base`, box `index` of the paragraph, with the font it has on the line of
    /// the byte at `offset`.
    pub fn boxAt(fits: *const Fits, offset: u32, index: u32, base: Box) Box {
        if (!fits.is_scaled) return base;
        const start = fits.lines.items[fits.lineAt(offset)].boxes;
        return if (start == whole) base else measured(base, fits.boxes.items[start + index]);
    }

    /// `base` where it stands, with what `other` takes from its font.
    fn measured(base: Box, other: Box) Box {
        var made = base;
        made.vertical_align = other.vertical_align;
        made.ascent = other.ascent;
        made.descent = other.descent;
        made.line_height = other.line_height;
        made.is_normal = other.is_normal;
        made.x_height = other.x_height;
        made.size = other.size;
        made.padding.top = other.padding.top;
        made.padding.bottom = other.padding.bottom;
        return made;
    }

    /// Goes on from the layout just made, for what `key` holds. Returns whether
    /// the paragraph is to be laid out again, and built again where its factors
    /// changed.
    pub fn step(fits: *Fits, key: Key) bool {
        switch (fits.state) {
            .off => return false,
            .finding => {
                if (fits.scale()) {
                    fits.state = .guessed;
                    return true;
                }
                // The lines were cut and not placed.
                fits.state = .found;
                fits.found = key;
                return fits.lines.items.len != 0;
            },
            .guessed, .solved => {
                if (fits.state == .guessed and fits.scale()) {
                    fits.state = .solved;
                    return true;
                }
                fits.state = .found;
                fits.found = key;
                return false;
            },
            .found => {
                if (std.meta.eql(fits.found, key)) return false;
                fits.restart();
                return true;
            },
        }
    }

    /// Gives each line its factor (css-text-5 §1.1.1), and returns whether one
    /// changed by more than what rounding leaves.
    fn scale(fits: *Fits) bool {
        const lines = fits.lines.items;
        const fit = fits.fit;
        var is_changed = false;
        var least = std.math.inf(f32);
        for (lines) |line| {
            if (line.holds_text) least = @min(least, if (line.factor == 1 and line.isFilled()) 1 else line.solve());
        }
        for (lines) |*line| {
            const factor = switch (fit.lines) {
                .consistent => if (std.math.isInf(least)) 1 else fit.hold(least),
                .per_line, .per_line_all => if (!line.holds_text or (fit.lines == .per_line and !line.is_soft) or (line.factor == 1 and line.isFilled())) 1 else fit.hold(line.solve()),
            };
            if (@abs(factor - line.factor) * line.own_width > wrap.tolerance) {
                line.factor = factor;
                is_changed = true;
            }
        }
        if (is_changed) fits.is_scaled = true;
        return is_changed;
    }
};

const testing = std.testing;

fn lineOf(room: f32, width: f32) Fits.Line {
    return .{ .end = 0, .is_soft = true, .holds_text = true, .room = room, .own_width = width, .width = width };
}

test "the smallest factor of the lines that hold text scales every line (css-text-5 §1.1)" {
    var fits: Fits = .{ .state = .finding, .fit = .{ .kind = .grow } };
    defer fits.deinit(testing.allocator);
    try fits.lines.appendSlice(testing.allocator, &.{ lineOf(120, 60), lineOf(120, 30), lineOf(120, 120) });
    // A picture alone fills the last.
    fits.lines.items[2].holds_text = false;
    try testing.expect(fits.step(.{}));
    for (fits.lines.items) |*line| {
        try testing.expectEqual(2, line.factor);
        line.width *= 2;
    }
    try testing.expect(!fits.step(.{}));
    try testing.expectEqual(.found, fits.state);
    try testing.expect(!fits.step(.{}));
    // Another width starts again.
    try testing.expect(fits.step(.{ .limit = 7 }));
    try testing.expectEqual(.finding, fits.state);
}

test "a line whose spacing keeps its length takes the factor that a second layout gives (css-text-5 §1.1.1)" {
    var fits: Fits = .{ .state = .finding, .fit = .{ .kind = .grow, .lines = .per_line } };
    defer fits.deinit(testing.allocator);
    // 40 pixels of text and 10 of spacing in 110, and a last line.
    try fits.lines.appendSlice(testing.allocator, &.{ lineOf(110, 50), lineOf(110, 50) });
    fits.lines.items[1].is_soft = false;
    try testing.expect(fits.step(.{}));
    const line = &fits.lines.items[0];
    line.width = 40 * line.factor + 10;
    try testing.expect(fits.step(.{}));
    try testing.expectApproxEqAbs(2.5, line.factor, 1e-5);
    try testing.expectEqual(1, fits.lines.items[1].factor);
    try testing.expect(!fits.step(.{}));
}
