//! The room CSS's spacing puts between the glyphs of a text, in device pixels:
//! letter and word spacing (css-text-3 §8.2, §8.1) and tab stops (§4.2).
//! `apply` moves a shaped segment's glyphs apart before `wrap.place` measures
//! them, so a row breaks where the spaced text reaches the edge. A stack with
//! `shapeWith` shapes letter-spaced text without optional ligatures.

const std = @import("std");
const uucode = @import("uucode");
const style = @import("../style.zig");
const text = @import("../text.zig");
const bidi = @import("bidi.zig");
const line_break = @import("line_break.zig");
const vertical = @import("vertical.zig");
const wrap = @import("wrap.zig");
const wrapping = @import("wrapping.zig");
const TextAlign = @import("../layout/inline.zig").TextAlign;
const grapheme = @import("../edit/grapheme.zig");
const utf8 = @import("../edit/utf8.zig");

/// A text's spacing as the glyphs take it, in device pixels.
pub const Device = struct {
    /// Added after each typographic character unit.
    letter: f32 = 0,
    /// Whether justification opens room between its letters, which then form
    /// no optional ligature (css-text-3 §8.2).
    is_spread: bool = false,
    /// Added to each word separator.
    word: f32 = 0,
    /// How far apart the tab stops are: in device pixels, or, when
    /// `tab_spaces` is set, in spaces.
    tab: f32 = 8,
    tab_spaces: bool = true,
    /// The variant of the text's font, which chooses its face and the
    /// features it is shaped with.
    variant: text.Variant = .{},
    /// What a sheet's wrapping asks of line breaking, which a spaced line
    /// breaks by.
    breaks: line_break.Rules = .{},
    /// How its rows choose among the breaks, as `text-wrap-style` asks.
    style: wrapping.Style = .auto,
    /// Whether a row that ends at a soft hyphen shows a hyphen.
    hyphen: bool = false,
    /// The language whose patterns break the text's words, which is none
    /// unless its wrapping asks for `hyphens: auto`, the limits of those
    /// breaks, and the string a row shows for its hyphen.
    hyphenation: wrapping.Hyphenation = .none,
    /// For the line of a text that a clamp cuts, a number that no other
    /// line has, so that the line is the text's alone, and 0 otherwise.
    own: u32 = 0,
    /// The strings of `text-overflow`, of which a row shows the one at its
    /// end, or null where it shows none.
    overflow: ?*const wrapping.text_overflow.Sides = null,
    /// Where a text of its own opens room between its characters, and that
    /// room as a share of the advance of an ideograph. An item of a paragraph
    /// opens none, since the room reaches across items.
    autospace: text.autospace.Autospace = .none,
    autospace_size: f32 = 0,
    /// How far in the first line of a text of its own starts, and whether the
    /// line after each forced break does too. An item of a paragraph has none,
    /// whose lines take the paragraph's.
    indent: f32 = 0,
    indents_each: bool = false,
    /// Where its rows go in their box, so that a text whose rows
    /// `LineCache.Line.alignRows` moves shares its line with no other.
    text_align: TextAlign = .start,
    /// The emphasis marks that make the rows taller, or null for none.
    emphasis: ?*const style.Emphasis = null,
    /// How a vertical text sets, and nothing for a horizontal one.
    writing: style.writing_mode.Writing = .{},
    /// The baseline that glyphs of another font than the text's stand on.
    dominant_baseline: text.Baseline = .auto,
    /// Whether the text was shown with another spacing before. What the stack
    /// shaped is then kept, since the spacing may change again. It is no part of
    /// the hash, as it moves no glyph.
    is_respaced: bool = false,

    /// What `spacing` gives a text of `size` logical pixels at `scale`
    /// device pixels to the logical pixel.
    pub fn of(spacing: style.TextSpacing, size: f32, scale: f32) Device {
        const tab = spacing.tab_size;
        return .{
            .letter = spacing.letterSpacing().resolve(size) * scale,
            .word = spacing.word_spacing.resolve(size) * scale,
            .tab = if (tab.is_length) tab.amount * scale else tab.amount,
            .tab_spaces = !tab.is_length,
            .variant = spacing.variant,
            .breaks = spacing.wrapping.rulesIn(spacing.variant.language),
            .style = spacing.wrapping.style,
            .hyphen = spacing.wrapping.hyphens.showsHyphen(),
            .hyphenation = hyphenationOf(spacing),
            .overflow = if (spacing.wrapping.overflow == .strings) spacing.overflow_strings else null,
            .emphasis = if (spacing.emphasis) |emphasis| (if (emphasis.mark.len != 0) emphasis else null) else null,
            .writing = if (spacing.writing.mode.isVertical()) spacing.writing else .{},
            .dominant_baseline = spacing.dominant_baseline,
        };
    }

    /// What `spacing` asks of hyphenation: its own, with the patterns of
    /// its language only where its wrapping asks for `hyphens: auto`.
    pub fn hyphenationOf(spacing: style.TextSpacing) wrapping.Hyphenation {
        var result = spacing.hyphenation;
        if (spacing.wrapping.hyphens != .auto) result.language = .none;
        return result;
    }

    /// It for a text of `bytes`: with the initial tab size where they hold no
    /// tab, so that a tab size that changes leaves the text its line.
    pub fn over(device: Device, bytes: []const u8) Device {
        var result = device;
        const initial: Device = .{};
        if ((device.tab != initial.tab or !device.tab_spaces) and !needsSpace(bytes)) {
            result.tab = initial.tab;
            result.tab_spaces = initial.tab_spaces;
        }
        return result;
    }

    /// Whether it moves no glyph: no letter or word spacing, and tabs of
    /// eight spaces.
    pub fn isNone(device: Device) bool {
        return std.meta.eql(device, Device{});
    }

    /// A hash of it, which the line cache keys a spaced line by beside its
    /// bytes.
    pub fn hash(device: Device) u64 {
        const bits = [_]u32{ @bitCast(device.letter), @bitCast(device.word), @bitCast(device.tab), @intFromBool(device.tab_spaces) | (@as(u32, @as(u16, @bitCast(device.breaks))) << 8) | (@as(u32, @backingInt(device.style)) << 24) | (@as(u32, @intFromBool(device.hyphen)) << 26) | (@as(u32, @intFromBool(device.is_spread)) << 27), device.own };
        var hasher: std.hash.Wyhash = .init(2);
        hasher.update(std.mem.sliceAsBytes(&bits));
        if (!device.variant.isNone()) hasher.update(std.mem.asBytes(&device.variant));
        if (!device.hyphenation.isNone()) hasher.update(std.mem.asBytes(&device.hyphenation));
        if (device.autospace != text.autospace.Autospace.none) {
            hasher.update(std.mem.asBytes(&device.autospace));
            hasher.update(std.mem.asBytes(&device.autospace_size));
        }
        if (device.indent != 0) {
            hasher.update(std.mem.asBytes(&device.indent));
            hasher.update(std.mem.asBytes(&device.indents_each));
        }
        if (device.overflow) |sides| hasher.update(std.mem.asBytes(sides));
        if (device.emphasis) |emphasis| {
            hasher.update(std.mem.asBytes(&emphasis.mark));
            hasher.update(std.mem.asBytes(&emphasis.position));
        }
        if (device.text_align != .start) hasher.update(std.mem.asBytes(&device.text_align));
        const stands = [2]u8{ @bitCast(device.writing), @backingInt(device.dominant_baseline) };
        if (@as(u16, @bitCast(stands)) != 0) hasher.update(&stands);
        return hasher.final();
    }

    /// How far apart the tab stops are in device pixels, where a space is
    /// `space` wide: with its letter and word spacing, as css-text-3 §4.2
    /// counts the spaces of a tab.
    pub fn tabInterval(device: Device, space: f32) f32 {
        if (!device.tab_spaces) return device.tab;
        return device.tab * (space + device.letter + device.word);
    }
};

/// A space of the font a segment is shaped in: its width, which a tab size
/// in spaces reads, and its glyph, which a tab shows, since a font may draw a
/// box for a tab.
pub const Space = struct {
    advance: f32 = 0,
    glyph: u32 = 0,
    font: text.FontId = @fromBackingInt(0),
};

/// Whether `content` holds a character whose advance `apply` reads from a
/// space, which is a tab.
pub fn needsSpace(content: []const u8) bool {
    return std.mem.findScalar(u8, content, '\t') != null;
}

/// Moves apart the glyphs of one segment, `content`, as the stack shaped them,
/// in text order with positions from the segment's start, at `levels`, or none
/// where all read left to right. Each grapheme cluster takes `device.letter` on
/// its right, each word separator its word spacing, and each tab the room to
/// its next stop, with `space`'s glyph.
pub fn apply(content: []const u8, glyphs: []text.ShapedGlyph, levels: []const bidi.Level, device: Device, space_of: Space) void {
    const space = space_of.advance;
    const interval = device.tabInterval(space);
    var shift: f32 = 0;
    var pen: f32 = 0;
    var first: usize = 0;
    const may_combine = vertical.combines(device.writing);
    while (first < glyphs.len) {
        const cluster = glyphs[first].cluster;
        var end = first + 1;
        while (end < glyphs.len and glyphs[end].cluster == cluster) end += 1;
        const next = if (end < glyphs.len and glyphs[end].cluster > cluster) glyphs[end].cluster else unitEnd(content, cluster, glyphs[first + 1 ..]);
        const unit = content[@min(cluster, content.len)..@min(next, content.len)];
        var advance: f32 = 0;
        for (glyphs[first..end]) |*glyph| {
            glyph.x += shift;
            advance += glyph.advance;
        }
        var extra: f32 = 0;
        if (may_combine and vertical.isCombinedAt(device.writing, content, .{}, cluster)) {
            // Characters that share the room of one take no spacing.
        } else if (unit.len != 0 and unit[0] == '\t') {
            // A tab advances to the next stop, and to the one after it
            // when the next is closer than half a space. Stops no distance
            // apart leave it no room.
            var stop = if (interval > 0) (@floor(pen / interval) + 1) * interval else pen;
            if (stop - pen < space / 2) stop += interval;
            extra = (stop - pen) - advance;
            for (glyphs[first..end]) |*glyph| {
                glyph.glyph = space_of.glyph;
                glyph.font = space_of.font;
            }
        } else if (unit.len == 1 and unit[0] < 0x80) {
            // Most units are one such byte, of which only the space separates words.
            extra = device.letter + if (unit[0] == ' ') device.word else 0;
        } else {
            if (device.letter != 0) extra += device.letter * @as(f32, @floatFromInt(unitsIn(unit)));
            const separators = separatorsIn(unit);
            if (separators != 0) extra += @as(f32, @floatFromInt(separators)) * device.word;
        }
        // The room goes on the right of the cluster, whose rightmost glyph is
        // its first where it reads right to left.
        if (levels.len != 0 and levels[first] & 1 == 1) {
            glyphs[first].advance += extra;
            for (glyphs[first + 1 .. end]) |*glyph| glyph.x += extra;
        } else {
            glyphs[end - 1].advance += extra;
        }
        shift += extra;
        pen += advance + extra;
        first = end;
    }
}

/// Starts the lines of a shaped text in as `device` asks (css-text-3 §7.1).
/// In a text with `levels`, whose rows are put in visual order by the
/// advances, the glyph at the edge where a line starts takes the room into
/// its own. Out of line, as few texts have an indent.
pub noinline fn indentLines(device: Device, is_right_to_left: bool, glyphs: []text.ShapedGlyph, levels: []const bidi.Level, breaks: []wrap.Break) void {
    var shift: f32 = 0;
    var first: usize = 0;
    var from: usize = 0;
    for (breaks, 0..) |b, i| {
        if (!b.mandatory) continue;
        const has_room = (from == 0 or device.indents_each) and b.glyph > first;
        // The first glyph that moves with the room.
        var moved = first;
        if (has_room and levels.len != 0) {
            const is_against = (levels[first] & 1 == 1) != is_right_to_left;
            if (is_against) {
                while (moved + 1 < b.glyph and levels[moved + 1] == levels[first]) moved += 1;
            }
            glyphs[moved].advance += device.indent;
            // The room is right of it only where the text reads right to left.
            if (!is_right_to_left) glyphs[moved].x += if (is_against) -device.indent else device.indent;
            moved += 1;
        }
        const after = if (has_room) shift + device.indent else shift;
        for (glyphs[first..b.glyph], first..) |*glyph, g| glyph.x += if (g < moved) shift else after;
        for (breaks[from .. i + 1]) |*inside| {
            const by = if (inside.glyph < moved) shift else after;
            inside.x += by;
            inside.content_end += by;
        }
        shift = after;
        first = b.glyph;
        from = i + 1;
    }
}

/// Where the cluster that starts at byte `cluster` of `content` ends, when
/// no glyph after it starts a later one: at the next cluster any glyph of
/// `after` starts, or at the end of the text.
fn unitEnd(content: []const u8, cluster: u32, after: []const text.ShapedGlyph) u32 {
    var end: u32 = @intCast(content.len);
    for (after) |glyph| {
        if (glyph.cluster > cluster and glyph.cluster < end) end = glyph.cluster;
    }
    return end;
}

/// How many typographic character units `unit` holds: its grapheme
/// clusters, of which a ligature stands for several, without the ones that
/// are a format character alone, which letter spacing ignores (css-text-4
/// §8.2), and those of a cursive script, whose letters stay joined (§8.2.1).
fn unitsIn(unit: []const u8) u32 {
    var count: u32 = 0;
    var clusters = grapheme.iterator(unit);
    while (clusters.next()) |cluster| {
        if (cluster[0] >= 0x80 and (isFormat(cluster) or isCursive(utf8.decodeFirst(cluster).value))) continue;
        count += 1;
    }
    return count;
}

/// Whether `cluster` is one character of the general category Cf, such as a
/// bidirectional control or a zero width space.
pub fn isFormat(cluster: []const u8) bool {
    const first = utf8.decodeFirst(cluster);
    return first.len == cluster.len and uucode.get(.general_category, first.value) == .other_format;
}

/// Whether `char` is of one of the cursive scripts of css-text-4
/// Appendix D, by the blocks that hold their letters.
pub fn isCursive(char: u21) bool {
    return switch (char) {
        // Arabic, Syriac and Arabic Supplement, then N'Ko, Mandaic, and the
        // Syriac Supplement with Arabic Extended-B and -A.
        0x600...0x77f, 0x7c0...0x7ff, 0x840...0x85f, 0x860...0x8ff => true,
        // Mongolian and its supplement, and Phags-pa.
        0x1800...0x18af, 0x11660...0x1167f, 0xa840...0xa87f => true,
        // The presentation forms of Arabic, and its extended blocks.
        0xfb50...0xfdff, 0xfe70...0xfefe, 0x10e60...0x10e7f, 0x10ec0...0x10eff, 0x1ee00...0x1eeff => true,
        // Hanifi Rohingya.
        0x10d00...0x10d3f => true,
        else => false,
    };
}

/// How many word separators `unit` holds.
fn separatorsIn(unit: []const u8) u32 {
    var count: u32 = 0;
    var at: usize = 0;
    while (at < unit.len) {
        const decoded = utf8.decodeFirst(unit[at..]);
        at += decoded.len;
        count += @intFromBool(isWordSeparator(decoded.value));
    }
    return count;
}

/// Whether `char` is a word separator, as css-text-3 §7.1 lists them: the
/// space, the no-break space, the Ethiopic word space, the Aegean word
/// separators, the Ugaritic word divider and the Phoenician word separator.
pub fn isWordSeparator(char: u21) bool {
    return switch (char) {
        ' ', 0xa0, 0x1361, 0x10100, 0x10101, 0x1039f, 0x1091f => true,
        else => false,
    };
}

const testing = std.testing;

/// Glyphs of one byte each, `advance` wide, as a stack with no ligatures
/// shapes ASCII.
fn testGlyphs(comptime content: []const u8, comptime advance: f32) [content.len]text.ShapedGlyph {
    var glyphs: [content.len]text.ShapedGlyph = undefined;
    for (&glyphs, 0..) |*glyph, index| glyph.* = .{
        .glyph = content[index],
        .font = @fromBackingInt(0),
        .x = advance * @as(f32, @floatFromInt(index)),
        .y = 0,
        .advance = advance,
        .cluster = @intCast(index),
    };
    return glyphs;
}

test apply {
    var glyphs = testGlyphs("ab c", 10);
    apply("ab c", &glyphs, &.{}, .{ .letter = 2, .word = 5 }, .{ .advance = 10 });
    // Each unit takes 2 after it, and the space 5 more.
    try testing.expectEqual(12, glyphs[0].advance);
    try testing.expectEqual(12, glyphs[1].x);
    try testing.expectEqual(17, glyphs[2].advance);
    try testing.expectEqual(41, glyphs[3].x);
}

test "a share of a letter or a word spacing is of the font size" {
    const device: Device = .of(.{ .letter_spacing = 1, .letter_share = 0.1, .word_spacing = .share(0.5) }, 20, 2);
    try testing.expectEqual(6, device.letter);
    try testing.expectEqual(20, device.word);
}

test "a letter of a cursive script takes no letter spacing" {
    // Two Arabic letters, two bytes each, a space and a Latin letter.
    const content = "\u{62a}\u{641} a";
    var glyphs = testGlyphs("abcd", 10);
    for (glyphs[1..], [_]u32{ 2, 4, 5 }) |*glyph, cluster| glyph.cluster = cluster;
    apply(content, &glyphs, &.{}, .{ .letter = 3 }, .{ .advance = 10 });
    for (glyphs, [_]f32{ 10, 10, 13, 13 }) |glyph, advance| try testing.expectEqual(advance, glyph.advance);
}

test "a letter that reads right to left keeps its mark over it, and takes its spacing on its right" {
    // A letter with a mark that stands 4 right of it, and another letter.
    const content = "\u{5d0}\u{301}\u{5d1}";
    var glyphs = testGlyphs("abc", 10);
    glyphs[1].advance = 0;
    glyphs[1].x = 10 - 4;
    glyphs[1].cluster = 0;
    glyphs[2].x = 10;
    glyphs[2].cluster = 4;
    apply(content, &glyphs, &.{ 1, 1, 1 }, .{ .letter = 3 }, .{ .advance = 10 });
    try testing.expectEqual(13, glyphs[0].advance);
    try testing.expectEqual(0, glyphs[1].advance);
    // The pen of the mark is 13.
    try testing.expectEqual(13 - 4, glyphs[1].x);
    try testing.expectEqual(13, glyphs[2].x);
}

test "a ligature takes the letter spacing of each unit it stands for" {
    const glyphs = testGlyphs("fix", 10);
    // The stack made one glyph of "fi", whose cluster is 0.
    const shaped = [_]text.ShapedGlyph{ glyphs[0], glyphs[2] };
    var ligature = shaped;
    ligature[1].x = 10;
    ligature[1].cluster = 2;
    apply("fix", &ligature, &.{}, .{ .letter = 3 }, .{ .advance = 10 });
    try testing.expectEqual(16, ligature[0].advance);
    try testing.expectEqual(16, ligature[1].x);
}

test "a format character takes no letter spacing" {
    // A right-to-left override between two letters.
    const content = "a\u{202e}b";
    var glyphs = testGlyphs("abc", 10);
    glyphs[1].advance = 0;
    glyphs[2].x = 10;
    glyphs[2].cluster = 4;
    apply(content, &glyphs, &.{}, .{ .letter = 3 }, .{ .advance = 10 });
    try testing.expectEqual(13, glyphs[0].advance);
    try testing.expectEqual(0, glyphs[1].advance);
    try testing.expectEqual(13, glyphs[2].x);
}

test "a tab advances to the next stop, counted in spaces with their spacing, or in pixels" {
    var spaces = testGlyphs("ab\tc", 10);
    apply("ab\tc", &spaces, &.{}, .{ .tab = 4 }, .{ .advance = 10, .glyph = ' ' });
    try testing.expectEqual(20, spaces[2].advance);
    try testing.expectEqual(40, spaces[3].x);
    try testing.expectEqual(' ', spaces[2].glyph);
    var pixels = testGlyphs("a\tb", 10);
    apply("a\tb", &pixels, &.{}, .{ .tab = 15, .tab_spaces = false }, .{ .advance = 12 });
    // The stop at 15 is closer than half a space of 12 past the pen at 10,
    // so the tab goes on to 30.
    try testing.expectEqual(20, pixels[1].advance);
    try testing.expectEqual(30, pixels[2].x);
}
