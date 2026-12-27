//! The emphasis marks of css-text-decor-4 §3, which a text draws beside each
//! of its characters: what a mark is, which characters take one, and the room
//! the marks take on a line. `scene/emphasis.zig` paints them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const grapheme = @import("../edit/grapheme.zig");
const utf8 = @import("../edit/utf8.zig");
const Color = @import("../geometry.zig").Color;
const inline_layout = @import("../layout/inline.zig");
const ruby = @import("../layout/ruby.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const vertical = @import("vertical.zig");
const writing_mode = @import("../style/writing_mode.zig");
const Writing = writing_mode.Writing;
const typographic = @import("typographic.zig");

/// The marks of a text: the four longhands of CSS's `text-emphasis` and
/// `text-emphasis-position`. The color that fills the letters is here too,
/// since few texts set either.
pub const Emphasis = struct {
    mark: Mark = .none,
    /// Null is the color of the text.
    color: ?Color = null,
    position: Position = .{},
    skip: Skip = .{},
    /// CSS's `-webkit-text-fill-color`. Null is the color of the text.
    fill: ?Color = null,
};

/// What a mark shows: CSS's `text-emphasis-style`. Bytes with no padding, so
/// that a table keys it as it is.
pub const Mark = extern struct {
    len: u8 = 0,
    /// The bytes past `len` are 0, so that equal marks are equal bytes.
    bytes: [max_len]u8 = @splat(0),

    pub const none: Mark = .{};
    /// A fill without a shape, whose shape `in` gives.
    pub const filled: Mark = .{ .len = max_len + 1 };
    pub const open: Mark = .{ .len = max_len + 2 };

    /// The most bytes of a mark it holds.
    pub const max_len = 31;

    pub const Shape = enum { dot, circle, double_circle, triangle, sesame };
    pub const Fill = enum { filled, open };

    /// The mark that shows the first grapheme cluster of `string`, since §3.1
    /// lets the rest go, with the whole code points of it that fit.
    pub fn of(string: []const u8) Mark {
        var clusters = grapheme.iterator(string);
        return .ofCluster(clusters.next() orelse return .none);
    }

    fn ofCluster(cluster: []const u8) Mark {
        var result: Mark = .none;
        var at: usize = 0;
        while (at < cluster.len) {
            const len = utf8.decodeFirst(cluster[at..]).len;
            if (at + len > max_len) break;
            @memcpy(result.bytes[at..][0..len], cluster[at..][0..len]);
            at += len;
            result.len = @intCast(at);
        }
        return result;
    }

    pub fn ofShape(shape: Shape, fill: Fill) Mark {
        const characters: [2][]const u8 = switch (shape) {
            .dot => .{ "\u{2022}", "\u{25e6}" },
            .circle => .{ "\u{25cf}", "\u{25cb}" },
            .double_circle => .{ "\u{25c9}", "\u{25ce}" },
            .triangle => .{ "\u{25b2}", "\u{25b3}" },
            .sesame => .{ "\u{fe45}", "\u{fe46}" },
        };
        return .ofCluster(characters[@backingInt(fill)]);
    }

    /// The mark in a line of `mode`, where a fill without a shape is a circle,
    /// or a sesame beside text that reads vertically (§3.1).
    pub fn in(mark: Mark, mode: style.WritingMode) Mark {
        const shape: Shape = if (isVertical(mode)) .sesame else .circle;
        return switch (mark.len) {
            filled.len => .ofShape(shape, .filled),
            open.len => .ofShape(shape, .open),
            else => mark,
        };
    }

    pub fn slice(mark: *const Mark) []const u8 {
        return mark.bytes[0..mark.len];
    }
};

pub const Side = enum(u2) {
    over,
    under,
    /// Under Chinese, and over any other language.
    auto,

    /// The side of a text in `language`, `over` or `under`.
    pub fn of(side: Side, language: text.Language) Side {
        if (side != .auto) return side;
        return switch (language.han() orelse .japanese) {
            .simplified_chinese, .traditional_chinese, .hong_kong_chinese => .under,
            .japanese, .korean => .over,
        };
    }

    /// The same side of ruby. Not for `auto`.
    pub fn ofRuby(side: Side) ruby.Ruby.Position {
        return switch (side) {
            .over => .over,
            .under => .under,
            .auto => unreachable,
        };
    }
};

/// Where the marks stand: CSS's `text-emphasis-position`.
pub const Position = bitpack struct(u8) {
    /// Beside a horizontal line.
    side: Side = .over,
    /// Beside a vertical one.
    vertical: enum(u1) { right, left } = .right,
    _: u5 = 0,
};

/// Whether text of `mode` reads vertically, and so has its marks upright beside
/// it, at its right or its left.
fn isVertical(mode: style.WritingMode) bool {
    return switch (mode) {
        .vertical_rl, .vertical_lr => true,
        .horizontal_tb, .sideways_rl, .sideways_lr => false,
    };
}

/// How the marks of a text of `writing` set: upright in a vertical typographic
/// mode (§3.1), and as the text does elsewhere.
pub fn writingOf(writing: Writing) Writing {
    return .{ .mode = writing.mode, .orientation = if (vertical.isCentral(writing)) .upright else writing.orientation };
}

/// Which characters take no mark: CSS's `text-emphasis-skip`.
pub const Skip = bitpack struct(u8) {
    spaces: bool = true,
    punctuation: bool = true,
    symbols: bool = false,
    narrow: bool = false,
    _: u4 = 0,

    /// Whether `cluster`, a grapheme cluster, takes no mark. Control
    /// characters and characters Unicode assigns to nothing never do.
    pub fn takes(skip: Skip, cluster: []const u8) bool {
        const first = utf8.decodeFirst(cluster);
        return switch (uucode.get(.general_category, first.value)) {
            .other_control, .other_format, .other_not_assigned => true,
            // A space that carries a combining character shows it.
            .separator_space, .separator_line, .separator_paragraph => skip.spaces and first.len == cluster.len,
            .punctuation_connector,
            .punctuation_dash,
            .punctuation_open,
            .punctuation_close,
            .punctuation_initial_quote,
            .punctuation_final_quote,
            .punctuation_other,
            => if (isSymbol(first.value)) skip.symbols else skip.punctuation,
            .symbol_math, .symbol_currency, .symbol_modifier, .symbol_other => skip.symbols,
            else => false,
        } or (skip.narrow and !isWide(first.value));
    }
};

/// Whether `cluster`, a grapheme cluster, takes a part of the width of the glyph
/// it is in, as a line break at the end of it does not.
pub fn takesRoom(cluster: []const u8) bool {
    return switch (uucode.get(.general_category, utf8.decodeFirst(cluster).value)) {
        .other_control, .other_format, .separator_line, .separator_paragraph => false,
        else => true,
    };
}

/// Whether css-text-decor-4 §3.5 counts `code_point`, which Unicode calls
/// punctuation, as a symbol, for itself or for the character it is a form of.
fn isSymbol(code_point: u21) bool {
    return switch (code_point) {
        '#', '%', '&', '@', 0xa7, 0xb6, 0x609, 0x60a, 0x66a => true,
        0x2030, 0x2031, 0x204a, 0x204b, 0x2053, 0x303d => true,
        // The small and the full-width forms of the first four.
        0xfe5f, 0xfe60, 0xfe6a, 0xfe6b, 0xff03, 0xff05, 0xff06, 0xff20 => true,
        else => false,
    };
}

/// Whether `code_point` stands in a block of characters whose East Asian width
/// is wide or full-width.
fn isWide(code_point: u21) bool {
    return switch (code_point) {
        0x1100...0x115f,
        0x2e80...0x303e,
        0x3041...0x4dbf,
        0x4e00...0xa4cf,
        0xa960...0xa97f,
        0xac00...0xd7a3,
        0xf900...0xfaff,
        0xfe10...0xfe19,
        0xfe30...0xfe6f,
        0xff01...0xff60,
        0xffe0...0xffe6,
        0x16fe0...0x18dff,
        0x1aff0...0x1b2ff,
        0x1f200...0x1f2ff,
        0x1f300...0x1f64f,
        0x1f900...0x1f9ff,
        0x20000...0x3fffd,
        => true,
        else => false,
    };
}

/// A mark as `System.shapeEmphasis` shapes it, in device pixels. The glyphs are
/// the system's.
pub const Shaped = struct {
    /// Each where it stands from the mark's left.
    glyphs: []const text.ShapedGlyph = &.{},
    /// The size they rasterize at.
    size: u32 = 0,
    width: f32 = 0,
    ascent: f32 = 0,
    descent: f32 = 0,

    /// How much higher than the font of its text a line with the mark is.
    pub fn height(shaped: Shaped) f32 {
        return shaped.ascent + shaped.descent;
    }
};

/// Whether a text of the tape's window may have marks, so that a tape of any
/// other window asks no text for them.
pub fn isOn(tape: *const Tape) bool {
    return if (tape.spacings) |table| table.emphases.count() != 0 else false;
}

/// The marks that `run` shows, or null for none.
pub fn of(tape: *const Tape, run: Tape.Text) ?Emphasis {
    return if (run.spacing == .none) null else ofSpacing(tape.spacings.?.get(run.spacing));
}

/// The marks that a text of `spacing` shows, at the side that its language
/// takes, or null for none.
pub fn ofSpacing(spacing: style.TextSpacing) ?Emphasis {
    var emphasis = (spacing.emphasis orelse return null).*;
    if (emphasis.mark.len == 0) return null;
    emphasis.mark = emphasis.mark.in(spacing.writing.mode);
    emphasis.position.side = if (!isVertical(spacing.writing.mode))
        emphasis.position.side.of(spacing.variant.language)
    else switch (emphasis.position.vertical) {
        .right => .over,
        .left => .under,
    };
    return emphasis;
}

/// How far a font of `ascent` and `descent` reaches above and below its
/// baseline with `mark` at `side`.
fn reachOf(ascent: f32, descent: f32, mark: Shaped, side: Side) [2]f32 {
    return switch (side) {
        .over => .{ ascent + mark.height(), descent },
        .under => .{ ascent, descent + mark.height() },
        .auto => unreachable,
    };
}

/// Has the rows of the text of `writing` that stands on `ref` make room for its
/// marks, as `makeRoom` has the lines of a paragraph.
pub noinline fn growRows(system: anytype, gpa: Allocator, ref: text.LineRef, writing: Writing, emphasis: Emphasis) @TypeOf(system.*).Error!void {
    const key = system.lines.at(ref).key;
    const px = @as(f32, @floatFromInt(key.size)) / system.key_scale;
    const mark = try system.shapeEmphasis(gpa, &emphasis.mark, key.font, px, writing);
    if (mark.glyphs.len == 0) return;
    const own = system.fontMetrics(try system.matchFont(gpa, key.font), px);
    const metrics = if (vertical.isCentral(writing)) vertical.centered(own) else own;
    const is_central = vertical.isCentral(writing);
    const above, const below = reachOf(vertical.rounded(metrics.ascent, is_central), vertical.rounded(metrics.descent, is_central), mark, emphasis.position.side);
    system.lines.at(ref).reach(above, below);
}

/// Has the lines of paragraph `p` make room for the marks of its runs, as they
/// do for ruby (css-text-decor-4 §3.4): each run then reaches as far from its
/// baseline as its marks do. Out of line, as few texts have marks.
pub noinline fn makeRoom(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    firsts: ?inline_layout.Firsts,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const declared = paragraphs.declared.items[p];
    const shaped = &paragraphs.kept.items[p].shaped;
    const payloads = tape.nodes.items(.payload);
    for (shaped.units.items) |unit| {
        if (unit.is_atomic or unit.first == unit.end) continue;
        const run = if (unit.pseudo != .none) typographic.runOf(tape, declared, firsts.?, unit) else tape.texts.items[payloads[declared.node + unit.element]];
        const emphasis = of(tape, run) orelse continue;
        const writing = tape.spacings.?.writingOf(run.spacing);
        const mark = try system.shapeEmphasis(gpa, &emphasis.mark, run.font, run.size * scale, writing);
        const above, const below = reachOf(unit.ascent, unit.descent, mark, emphasis.position.side);
        try shaped.fallbacks.append(paragraphs.gpa, .{ .first = unit.first, .end = unit.end, .box = unit.box, .bounds = .{ -above, below } });
        const columns = paragraphs.kept.items[p].lines.rubies.items;
        if (columns.len != 0) ruby.noteMarks(columns, unit.element, emphasis.position.side.ofRuby(), mark.height());
    }
}

const testing = std.testing;

test Side {
    try testing.expectEqual(.under, Side.auto.of(.of("zh-Hant")));
    try testing.expectEqual(.over, Side.auto.of(.of("ja")));
    try testing.expectEqual(.over, Side.auto.of(.none));
    try testing.expectEqual(.over, Side.over.of(.of("zh")));
}

test Mark {
    try testing.expectEqualStrings("\u{25cb}", Mark.ofShape(.circle, .open).slice());
    try testing.expectEqualStrings("\u{fe45}", Mark.ofShape(.sesame, .filled).slice());
    try testing.expectEqual(Mark.none, Mark.of(""));
    try testing.expectEqualStrings("e\u{301}", Mark.of("e\u{301}x").slice());
    // What does not fit goes, a whole code point at a time.
    const marks: [20][2]u8 = @splat("\u{301}".*);
    try testing.expectEqual(30, Mark.of(std.mem.sliceAsBytes(&marks)).len);
}

test "a mark of a fill alone is a circle, and a sesame beside text that reads vertically (css-text-decor-4 3.1)" {
    try testing.expectEqual(Mark.ofShape(.circle, .filled), Mark.filled.in(.horizontal_tb));
    try testing.expectEqual(Mark.ofShape(.circle, .open), Mark.open.in(.sideways_lr));
    try testing.expectEqual(Mark.ofShape(.sesame, .open), Mark.open.in(.vertical_lr));
    try testing.expectEqual(Mark.of("x"), Mark.of("x").in(.vertical_lr));
}

test Skip {
    const initial: Skip = .{};
    for ([_][]const u8{ " ", "\u{3000}", "\u{a0}", "\u{2028}", ".", "\u{3001}", "\u{300c}", "-", "_", "\n", "\u{200b}", "\u{378}" }) |cluster| {
        try testing.expect(initial.takes(cluster));
    }
    for ([_][]const u8{ "a", "\u{6f22}", "+", "$", "#", "\u{ff20}", "\u{303d}", " \u{301}", "e\u{301}" }) |cluster| {
        try testing.expect(!initial.takes(cluster));
    }
    const symbols: Skip = .{ .spaces = false, .punctuation = false, .symbols = true };
    try testing.expect(!symbols.takes(" ") and !symbols.takes("."));
    try testing.expect(symbols.takes("+") and symbols.takes("&") and symbols.takes("\u{ff05}"));
    const narrow: Skip = .{ .narrow = true };
    try testing.expect(narrow.takes("a") and !narrow.takes("\u{6f22}") and !narrow.takes("\u{ff21}"));
}
