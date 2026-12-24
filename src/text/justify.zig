//! Where `text-align: justify` adds room besides after the word separators
//! (css-text-3 §7.4): between each two typographic character units under
//! `text-justify: inter-character`, and beside each ideograph under `auto`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const autospace = @import("autospace.zig");
const geometry = @import("../geometry.zig");
const element = @import("element.zig");
const grapheme = @import("../edit/grapheme.zig");
const inline_layout = @import("../layout/inline.zig");
const spacing = @import("spacing.zig");
const text_wrap = @import("wrapping.zig");
const Tape = @import("../Tape.zig");
const utf8 = @import("../edit/utf8.zig");

/// Which places take room: none, those after a word separator, those beside
/// an ideograph too, or each between two clusters.
pub const Reach = enum { none, separators, ideographs, all };

/// Whether `bytes` hold a character of a script written without spaces,
/// each of which `auto` spreads.
pub fn holdsIdeograph(bytes: []const u8) bool {
    var at: usize = 0;
    while (at < bytes.len) {
        // The first of them, U+2E80, starts with this byte.
        if (bytes[at] < 0xe2) {
            at += 1;
            continue;
        }
        const decoded = utf8.decodeFirst(bytes[at..]);
        if (isIdeographic(decoded.value)) return true;
        at += decoded.len;
    }
    return false;
}

/// Whether `char` is an ideograph, kana, or punctuation of theirs.
fn isIdeographic(char: u21) bool {
    return switch (char) {
        0x3000...0x303f, 0xff01...0xff0f, 0xff1a...0xff20, 0xff3b...0xff40, 0xff5b...0xff65 => true,
        else => autospace.isIdeograph(char),
    };
}

/// Notes in the lines of `kept` which places each run of its paragraph
/// spreads by its own `text-justify`, where one differs from that of the
/// paragraph, which is `own`.
pub noinline fn noteRuns(tape: *const Tape, declared: Tape.Paragraph, kept: *inline_layout.Kept, gpa: Allocator, own: text_wrap.Justify) Allocator.Error!void {
    const reaches = &kept.lines.reaches;
    reaches.clearRetainingCapacity();
    const spacings = tape.spacings orelse return;
    const units = kept.shaped.units.items;
    for (units) |unit| {
        if (spacings.get(element.spacingOfUnit(tape, declared, &kept.shaped, unit)).wrapping.justify != own) break;
    } else return;
    for (units) |unit| {
        try reaches.append(gpa, switch (spacings.get(element.spacingOfUnit(tape, declared, &kept.shaped, unit)).wrapping.justify) {
            .none => .none,
            .inter_word => .separators,
            .auto => .ideographs,
            .inter_character => .all,
        });
    }
}

/// Whether room may go between the glyphs of clusters `before` and `after`
/// of `bytes`, which stand side by side in runs that spread `reaches`.
pub fn opens(bytes: []const u8, before: u32, after: u32, reaches: [2]Reach) bool {
    if (before == after or reaches[0] == .none) return false;
    if (inline_layout.startsSeparator(bytes, before)) return true;
    return switch (reaches[1]) {
        .none, .separators => false,
        .ideographs => reaches[0] != .separators and
            (isIdeographic(utf8.decodeFirst(bytes[before..]).value) or isIdeographic(utf8.decodeFirst(bytes[after..]).value)),
        .all => reaches[0] == .all,
    };
}

/// Spreads the room `line` leaves within `limit` over the places of `reach`
/// between the glyphs up to `end`, where its hanging white space starts. Moves
/// the glyphs that were placed `start` from the line's edge, the units and the
/// fragments of inline boxes from `first_fragment` on with them.
pub noinline fn spread(
    lines: *inline_layout.Lines,
    gpa: Allocator,
    content: *const inline_layout.Content,
    line: inline_layout.Line,
    end: u32,
    limit: f32,
    start: f32,
    reach: Reach,
    first_fragment: usize,
) Allocator.Error!void {
    const count = line.end - line.first;
    try lines.row_xs.resize(gpa, count);
    const shifts = lines.row_xs.items;
    // `placeReordered` left the visual order of a line with levels.
    const order: ?[]const u32 = if (content.levels.len != 0) lines.row_order.items else null;
    const places = countPlaces(lines, content, line, order, end, reach);
    if (places == 0) return;
    const each = (limit - line.width) / @as(f32, @floatFromInt(places));
    var shift = -start;
    for (0..count) |rank| {
        if (rank != 0 and opensAt(lines, content, line, order, rank, end, reach)) shift += each;
        shifts[if (order) |visual| visual[rank] else rank] = shift;
    }
    const positions = lines.positions.items[line.first..line.end];
    for (lines.fragments.items[first_fragment..]) |*fragment| {
        const box = content.boxes[fragment.box];
        const sides: [2]usize = if (fragment.glyphs) |ends| .{ ends[0], ends[1] } else sidesOf(positions, box.first, box.end, line) orelse continue;
        const is_first = std.meta.eql(lines.box_rects.items[fragment.box], fragment.rect);
        fragment.rect.x += shifts[sides[0]];
        fragment.rect.w += shifts[sides[1]] - shifts[sides[0]];
        if (is_first) lines.box_rects.items[fragment.box] = fragment.rect;
    }
    for (content.units, lines.unit_rects.items) |unit, *rect| {
        if (unit.first == unit.end or unit.end <= line.first) continue;
        if (unit.first >= line.end) break;
        const sides = sidesOf(positions, unit.first, unit.end, line).?;
        const is_whole = unit.first >= line.first and unit.end <= line.end;
        if (is_whole) rect.x += shifts[sides[0]];
        rect.w += shifts[sides[1]] - if (is_whole) shifts[sides[0]] else 0;
    }
    for (positions, shifts) |*position, by| position.x += by;
}

/// How many places of `reach` a `line` with no levels has between the glyphs
/// up to `end`.
pub fn placesOn(lines: *const inline_layout.Lines, content: *const inline_layout.Content, line: inline_layout.Line, end: u32, reach: Reach) u32 {
    return countPlaces(lines, content, line, null, end, reach);
}

fn countPlaces(lines: *const inline_layout.Lines, content: *const inline_layout.Content, line: inline_layout.Line, order: ?[]const u32, end: u32, reach: Reach) u32 {
    var places: u32 = 0;
    for (1..@max(line.end - line.first, 1)) |rank| places += @intFromBool(opensAt(lines, content, line, order, rank, end, reach));
    return places;
}

/// Whether room goes before the glyph at `rank` of `line` in `order`, or in
/// the order of the text without one. Only the glyphs up to `end` take room.
/// A format character, such as a bidirectional control, and an outside marker
/// take none on either side, and the glyphs around them stand side by side.
fn opensAt(lines: *const inline_layout.Lines, content: *const inline_layout.Content, line: inline_layout.Line, order: ?[]const u32, rank: usize, end: u32, reach: Reach) bool {
    const after = line.first + if (order) |visual| visual[rank] else rank;
    if (after >= end or isPassed(content, after)) return false;
    var from = rank;
    const before = while (from > 0) {
        from -= 1;
        const g = line.first + if (order) |visual| visual[from] else from;
        if (!isPassed(content, g)) break g;
    } else return false;
    if (before >= end) return false;
    const reaches: [2]Reach = if (lines.reaches.items.len == 0) @splat(reach) else .{ lines.reaches.items[content.owners[before]], lines.reaches.items[content.owners[after]] };
    return opens(content.text, content.glyphs[before].cluster, content.glyphs[after].cluster, reaches);
}

fn isPassed(content: *const inline_layout.Content, g: usize) bool {
    if (content.units[content.owners[g]].hang != 0) return true;
    const at = content.glyphs[g].cluster;
    // Every format character starts with such a byte.
    return content.text[at] >= 0xc2 and spacing.isFormat(content.text[at..grapheme.nextBoundary(content.text, at)]);
}

/// The leftmost and the rightmost of the glyphs from `first` up to `end` that
/// are on `line`, by their places in `positions`, those of its glyphs. The
/// glyph an empty range stands before is both. Null for one past the line.
fn sidesOf(positions: []const geometry.Point, first: u32, end: u32, line: inline_layout.Line) ?[2]usize {
    const from = @max(first, line.first) - line.first;
    const to = @min(end, line.end) -| line.first;
    if (from >= positions.len) return null;
    var sides: [2]usize = @splat(from);
    for (from..@max(to, from)) |g| {
        if (positions[g].x < positions[sides[0]].x) sides[0] = g;
        if (positions[g].x > positions[sides[1]].x) sides[1] = g;
    }
    return sides;
}
