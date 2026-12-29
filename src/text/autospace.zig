//! The room that CSS's `text-autospace` opens between an ideograph and a
//! letter or a numeral beside it (css-text-4 §8.4), and in French before and
//! after its punctuation. The room is no character of the text, and a line
//! that ends at it leaves it out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const grapheme = @import("../edit/grapheme.zig");
const utf8 = @import("../edit/utf8.zig");
const inline_layout = @import("../layout/inline.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const bidi = @import("bidi.zig");
const element = @import("element.zig");
const typographic = @import("typographic.zig");
const wrap = @import("wrap.zig");

/// Where a text opens room: CSS's `text-autospace`.
pub const Autospace = bitpack struct(u8) {
    /// Between an ideograph and a letter of another script.
    alpha: bool = false,
    /// Between an ideograph and a decimal digit.
    numeric: bool = false,
    /// Around the punctuation of a French text.
    punctuation: bool = false,
    /// Also where one space stands, whose room it takes the place of.
    replaces: bool = false,
    _: u4 = 0,

    pub const none: Autospace = .{};
    pub const normal: Autospace = .{ .alpha = true, .numeric = true };

    fn opens(autospace: Autospace, boundary: Boundary) bool {
        return switch (boundary.kind) {
            .alpha => autospace.alpha and (autospace.replaces or !boundary.has_space),
            .numeric => autospace.numeric and (autospace.replaces or !boundary.has_space),
            .narrow, .wide => autospace.punctuation,
        };
    }
};

/// The room before one glyph, in device pixels.
pub const Gap = struct {
    glyph: u32,
    room: f32,
    /// The rooms of the gaps before it, summed.
    before: f32,
    /// Whether the glyph before it is the space that it takes the place of,
    /// whose advance then is the room.
    has_space: bool,
    /// Whether the ideograph, which the room stays beside once a line is in
    /// visual order, is after it.
    is_ideograph_after: bool,
};

/// A place between two characters that may take room.
const Boundary = struct {
    /// The first glyph after it.
    glyph: u32,
    kind: Kind,
    /// Whether one space stands before it, between the two characters.
    has_space: bool = false,
    /// Whether the ideograph is the character after it.
    is_ideograph_after: bool = false,

    const Kind = enum {
        alpha,
        numeric,
        /// French sets a narrow no-break space here.
        narrow,
        /// French sets a no-break space here.
        wide,
    };
};

/// The classes of css-text-4 §8.4.1, with the space, which `replace` takes
/// the place of.
const Class = enum {
    ideograph,
    letter,
    numeral,
    space,
    other,

    fn of(char: u21) Class {
        if (char < 0x80) return switch (@as(u8, @intCast(char))) {
            'a'...'z', 'A'...'Z' => .letter,
            '0'...'9' => .numeral,
            ' ' => .space,
            else => .other,
        };
        return switch (uucode.get(.general_category, char)) {
            .letter_uppercase, .letter_lowercase, .letter_titlecase, .letter_modifier, .letter_other, .mark_nonspacing, .mark_spacing_combining, .mark_enclosing => if (isIdeograph(char)) .ideograph else if (isWide(char)) .other else .letter,
            .number_decimal_digit => if (isWide(char)) .other else .numeral,
            // The punctuation that Han shares is no ideograph here: no
            // browser opens room beside a full stop of its own width.
            .number_letter, .number_other, .symbol_math, .symbol_currency, .symbol_modifier, .symbol_other => if (isIdeograph(char)) .ideograph else .other,
            else => .other,
        };
    }

    fn between(before: Class, after: Class) ?Boundary.Kind {
        const other = if (before == .ideograph) after else if (after == .ideograph) before else return null;
        return switch (other) {
            .letter => .alpha,
            .numeral => .numeric,
            .ideograph, .space, .other => null,
        };
    }
};

/// Whether `char`, which is no punctuation, is kana, a CJK stroke, or of the
/// Han script by its script extensions.
pub fn isIdeograph(char: u21) bool {
    return switch (char) {
        0x3041...0x30ff, 0x31c0...0x31ff => true,
        0x2e80...0x2fd5, 0x3005...0x3007, 0x3013, 0x3021...0x302d, 0x3030, 0x3037...0x303f => true,
        0x3190...0x319f, 0x3220...0x3247, 0x3280...0x32b0, 0x32c0...0x32cb, 0x32ff, 0x3358...0x3370, 0x337b...0x337f, 0x33e0...0x33fe => true,
        0x3400...0x4dbf, 0x4e00...0x9fff, 0xf900...0xfad9 => true,
        0x16fe2...0x16fe3, 0x16ff0...0x16ff1, 0x1d360...0x1d371, 0x1f250...0x1f251, 0x20000...0x3fffd => true,
        else => false,
    };
}

/// Whether the letter or the digit `char`, which is no ideograph, is wide or
/// full-width by UAX #11.
fn isWide(char: u21) bool {
    return switch (char) {
        0x1100...0x115f, 0x3105...0x318e, 0x31a0...0x31bf, 0xa000...0xa48c, 0xa960...0xa97c, 0xac00...0xd7a3 => true,
        0xff01...0xff60, 0x16fe0...0x18d08, 0x1aff0...0x1b2fb => true,
        else => false,
    };
}

/// Finds the places in `bytes` that may take room, by the glyphs that show
/// it, in logical order with clusters into it.
const Boundaries = struct {
    bytes: []const u8,
    glyphs: []const text.ShapedGlyph,
    /// Whether to find those of French punctuation.
    finds_punctuation: bool,
    /// Whether the glyphs stand in a vertical line.
    is_vertical: bool,
    at: usize = 1,
    /// The class of the character before the space at `at - 1`.
    before_space: Class = .other,

    fn next(boundaries: *Boundaries) ?Boundary {
        const glyphs = boundaries.glyphs;
        while (boundaries.at < glyphs.len) {
            const g = boundaries.at;
            boundaries.at += 1;
            const start = glyphs[g - 1].cluster;
            const cluster = glyphs[g].cluster;
            if (cluster <= start) continue;
            const before = lastIn(boundaries.bytes[start..cluster]);
            const after = utf8.decodeFirst(boundaries.bytes[cluster..]).value;
            const class: Class = boundaries.classOf(before, glyphs[g - 1]);
            const class_after: Class = boundaries.classOf(after, glyphs[g]);
            const before_space = boundaries.before_space;
            if (class_after == .space) boundaries.before_space = class;
            const around = if (class == .space) before_space else class;
            if (Class.between(around, class_after)) |kind| return .{ .glyph = @intCast(g), .kind = kind, .has_space = class == .space, .is_ideograph_after = class_after == .ideograph };
            if (!boundaries.finds_punctuation) continue;
            if (boundaries.punctuation(before, cluster)) |kind| return .{ .glyph = @intCast(g), .kind = kind };
        }
        return null;
    }

    /// The class of `char`, whose glyph is `glyph`. One that stands upright in a
    /// vertical line is no letter and no numeral here (css-text-4 §8.4.1).
    fn classOf(boundaries: *const Boundaries, char: u21, glyph: text.ShapedGlyph) Class {
        const class: Class = .of(char);
        if (!boundaries.is_vertical or (class != .letter and class != .numeral)) return class;
        return switch (glyph.font.turn()) {
            .none, .upright => .other,
            .clockwise, .counterclockwise => class,
        };
    }

    /// The space that French sets between `before` and the character at
    /// `offset`, or null for none. A mark that the word after it touches, as
    /// in a time or an address, takes none, nor does one that follows a space
    /// or another mark.
    fn punctuation(boundaries: *const Boundaries, before: u21, offset: u32) ?Boundary.Kind {
        const after = utf8.decodeFirst(boundaries.bytes[offset..]);
        if (uucode.get(.general_category, before) == .separator_space) return null;
        if (before == '«') return if (uucode.get(.general_category, after.value) == .separator_space) null else .wide;
        const kind: Boundary.Kind = switch (after.value) {
            '!', '?', ';' => .narrow,
            ':', '»' => .wide,
            else => return null,
        };
        switch (before) {
            '!', '?', ';', ':', '\n' => return null,
            else => {},
        }
        const rest = boundaries.bytes[offset + after.len ..];
        if (after.value == '»' or rest.len == 0) return kind;
        return switch (Class.of(utf8.decodeFirst(rest).value)) {
            .letter, .numeral => null,
            else => if (rest[0] == '/') null else kind,
        };
    }

    /// The first code point of the last typographic character unit of `bytes`,
    /// which names its class.
    fn lastIn(bytes: []const u8) u21 {
        if (bytes.len == 1) return bytes[0];
        var clusters = grapheme.iterator(bytes);
        var last = bytes;
        while (clusters.next()) |cluster| last = cluster;
        return utf8.decodeFirst(last).value;
    }
};

/// Moves the glyphs of a long line, and the places `breaks` it may end, by
/// `gaps`. A line that ends at a gap ends before it, and the next starts
/// after. The advance of the glyph before each takes its room when
/// `in_advances` is set.
fn open(gaps: []const Gap, glyphs: []text.ShapedGlyph, breaks: []wrap.Break, in_advances: bool) void {
    var shift: f32 = 0;
    var next: usize = 0;
    for (glyphs, 0..) |*glyph, g| {
        if (next < gaps.len and gaps[next].glyph == g) {
            shift += gaps[next].room;
            if (in_advances or gaps[next].has_space) glyphs[g - 1].advance += gaps[next].room;
            next += 1;
        }
        glyph.x += shift;
    }
    for (breaks) |*b| {
        b.x += shiftAt(gaps, b.glyph, true);
        b.content_end += shiftAt(gaps, b.glyph, false);
    }
}

/// Adds to the room `sides` on the left and on the right of each glyph of a
/// line, those from `first` up to `end` at `levels`, the gaps between them,
/// which css-text-4 §8.4.2 opens once the line is in visual order.
pub noinline fn openRow(gaps: []const Gap, first: u32, end: u32, levels: []const bidi.Level, sides: [][2]f32) void {
    for (gaps[std.sort.partitionPoint(Gap, gaps, first + 1, startsBefore)..]) |gap| {
        if (gap.glyph >= end) return;
        // The advance of a space holds its own.
        if (gap.has_space) continue;
        const beside = if (gap.is_ideograph_after) gap.glyph - first else gap.glyph - 1 - first;
        const reads_left = levels[beside] & 1 == 1;
        sides[beside][@intFromBool(gap.is_ideograph_after == reads_left)] += gap.room;
    }
}

/// Adds `room` to the gap before glyph `glyph`, which stays beside the glyph
/// after it when `is_after` is set and else beside the one before. The caller
/// moves the glyphs.
pub fn widen(gpa: Allocator, gaps: *std.ArrayList(Gap), glyph: u32, room: f32, is_after: bool) Allocator.Error!void {
    const at = std.sort.partitionPoint(Gap, gaps.items, glyph, startsBefore);
    if (at < gaps.items.len and gaps.items[at].glyph == glyph) {
        gaps.items[at].room += room;
    } else {
        const before = if (at == 0) 0 else gaps.items[at - 1].before + gaps.items[at - 1].room;
        try gaps.insert(gpa, at, .{ .glyph = glyph, .room = room, .before = before, .has_space = false, .is_ideograph_after = is_after });
    }
    for (gaps.items[at + 1 ..]) |*gap| gap.before += room;
}

/// How far `gaps` move what stands at glyph `glyph`: after the gap before it,
/// or before that gap.
fn shiftAt(gaps: []const Gap, glyph: u32, is_after: bool) f32 {
    const count = std.sort.partitionPoint(Gap, gaps, glyph, startsBefore);
    if (is_after and count < gaps.len and gaps[count].glyph == glyph) return gaps[count].before + gaps[count].room;
    return if (count == 0) 0 else gaps[count - 1].before + gaps[count - 1].room;
}

fn startsBefore(glyph: u32, gap: Gap) bool {
    return gap.glyph < glyph;
}

fn append(gpa: Allocator, gaps: *std.ArrayList(Gap), boundary: Boundary, room: f32) Allocator.Error!void {
    if (room == 0) return;
    const before = if (gaps.getLastOrNull()) |last| last.before + last.room else 0;
    try gaps.append(gpa, .{ .glyph = boundary.glyph, .room = room, .before = before, .has_space = boundary.has_space, .is_ideograph_after = boundary.is_ideograph_after });
}

/// Whether `bytes` holds a character that may take room beside another.
fn mayTakeRoom(bytes: []const u8, has_punctuation: bool) bool {
    if (has_punctuation) return true;
    // An ideograph starts with a byte past those of every character before
    // U+2000.
    for (bytes) |byte| if (byte >= 0xe2) return true;
    return false;
}

/// The room of each kind of boundary in one font, in device pixels.
pub const Rooms = struct {
    ideograph: f32 = 0,
    /// Beside an ideograph where it takes the place of a space, less the
    /// advance of the space, which keeps what word and letter spacing add.
    replaced: f32 = 0,
    narrow: f32 = 0,
    wide: f32 = 0,

    /// The rooms that `autospace` opens in `font` at `px` device pixels, with
    /// `size` of the advance of an ideograph beside one.
    fn of(system: anytype, gpa: Allocator, autospace: Autospace, size: f32, font: text.Font, px: f32) @TypeOf(system.*).Error!Rooms {
        var rooms: Rooms = .{ .ideograph = size * try element.advanceOf(system, gpa, "水", font, px) };
        if (autospace.replaces) rooms.replaced = rooms.ideograph - try element.advanceOf(system, gpa, " ", font, px);
        if (autospace.punctuation) {
            rooms.narrow = try element.advanceOf(system, gpa, "\u{202f}", font, px);
            rooms.wide = try element.advanceOf(system, gpa, "\u{a0}", font, px);
        }
        return rooms;
    }

    fn at(rooms: Rooms, boundary: Boundary) f32 {
        return switch (boundary.kind) {
            .alpha, .numeric => if (boundary.has_space) rooms.replaced else rooms.ideograph,
            .narrow => rooms.narrow,
            .wide => rooms.wide,
        };
    }
};

/// The rooms that `openLine` opens in a text of its own, `bytes`, or null
/// where it opens none. It shapes, so a caller asks before it shapes the text.
pub noinline fn roomsOf(system: anytype, gpa: Allocator, bytes: []const u8, autospace: Autospace, size: f32, font: text.Font, px: f32) @TypeOf(system.*).Error!?Rooms {
    if (!mayTakeRoom(bytes, autospace.punctuation)) return null;
    return try .of(system, gpa, autospace, size, font, px);
}

/// The room before the string that a line ends in where its content does not
/// fit, by the class of the character it stands beside.
pub const BeforeString = struct {
    letter: f32 = 0,
    numeral: f32 = 0,
    ideograph: f32 = 0,

    pub const none: BeforeString = .{};

    /// The rooms before `string` in `font` at `px` device pixels, under
    /// `autospace` and its `size`.
    pub fn of(system: anytype, gpa: Allocator, string: []const u8, autospace: Autospace, size: f32, font: text.Font, px: f32) @TypeOf(system.*).Error!BeforeString {
        if (string.len == 0) return .none;
        const class: Class = .of(utf8.decodeFirst(string).value);
        const has_alpha = autospace.alpha and (class == .ideograph or class == .letter);
        const has_numeric = autospace.numeric and (class == .ideograph or class == .numeral);
        if (!has_alpha and !has_numeric) return .none;
        const room = size * try element.advanceOf(system, gpa, "水", font, px);
        if (class != .ideograph) return .{ .ideograph = room };
        return .{ .letter = if (has_alpha) room else 0, .numeral = if (has_numeric) room else 0 };
    }

    /// The room after `cluster`, the last one the line shows.
    pub fn after(before: BeforeString, cluster: []const u8) f32 {
        if (cluster.len == 0) return 0;
        return switch (Class.of(utf8.decodeFirst(cluster).value)) {
            .letter => before.letter,
            .numeral => before.numeral,
            .ideograph => before.ideograph,
            .space, .other => 0,
        };
    }
};

/// Opens `rooms` between the glyphs of a text of its own, where `autospace`
/// asks for them. The advance of the glyph before each takes its room, since a
/// line in two directions is laid out by the advances. `is_vertical` says that
/// the text stands in a vertical line.
pub noinline fn openLine(gpa: Allocator, bytes: []const u8, autospace: Autospace, rooms: Rooms, is_vertical: bool, glyphs: []text.ShapedGlyph, breaks: []wrap.Break) Allocator.Error!void {
    var gaps: std.ArrayList(Gap) = .empty;
    defer gaps.deinit(gpa);
    var boundaries: Boundaries = .{ .bytes = bytes, .glyphs = glyphs, .finds_punctuation = autospace.punctuation, .is_vertical = is_vertical };
    while (boundaries.next()) |boundary| {
        if (autospace.opens(boundary)) try append(gpa, &gaps, boundary, rooms.at(boundary));
    }
    open(gaps.items, glyphs, breaks, true);
}

/// Whether a text of the tape's window may take room, so that a tape of any
/// other window asks no text for it.
pub fn isOn(tape: *const Tape) bool {
    return if (tape.spacings) |table| table.has_autospace else false;
}

/// Opens the room between the glyphs of paragraph `p`, across its inline boxes
/// too, and keeps each gap in its `Lines`. A boundary between two elements
/// takes what the innermost element around both asks for, in its font (§8.4).
/// Out of line, as few windows set the property.
pub noinline fn openParagraph(system: anytype, gpa: Allocator, tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, firsts: ?inline_layout.Firsts, scale: f32) @TypeOf(system.*).Error!void {
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const shaped = &kept.shaped;
    const gaps = &kept.lines.gaps;
    if (!mayTakeRoom(shaped.text.items, tape.spacings.?.has_autospaced_punctuation)) return;
    var rooms: Rooms = .{};
    var last: ?struct { spacing: style.text_spacing.Id, size: f32, font: text.Font } = null;
    var boundaries: Boundaries = .{ .bytes = shaped.text.items, .glyphs = shaped.glyphs.items, .finds_punctuation = tape.spacings.?.has_autospaced_punctuation, .is_vertical = element.writingOf(tape, tape.texts.items[declared.anchor]).mode.isVertical() };
    while (boundaries.next()) |boundary| {
        const a = shaped.owners.items[boundary.glyph - 1];
        const b = shaped.owners.items[boundary.glyph];
        if (a != b and hasEdgeAt(shaped, boundary.glyph)) continue;
        const run = runAround(tape, declared, firsts, shaped, a, b);
        if (run.spacing == .none) continue;
        const spacing = tape.spacings.?.get(run.spacing);
        const autospace = spacing.autospaceIn();
        if (!autospace.opens(boundary)) continue;
        if (last == null or last.?.spacing != run.spacing or last.?.size != run.size or !std.meta.eql(last.?.font, run.font)) {
            rooms = try .of(system, gpa, autospace, spacing.autospace_size, run.font, run.size * scale);
            last = .{ .spacing = run.spacing, .size = run.size, .font = run.font };
        }
        try append(paragraphs.gpa, gaps, boundary, rooms.at(boundary));
    }
    if (gaps.items.len == 0) return;
    open(gaps.items, shaped.glyphs.items, shaped.breaks.items, false);
    for (shaped.boxes.items) |*box| {
        const is_empty = box.first == box.end;
        box.start_x += shiftAt(gaps.items, box.first, true);
        box.end_x += shiftAt(gaps.items, box.end, is_empty or hasSpaceAt(gaps.items, box.end));
    }
}

/// Whether a margin, a border or padding of an inline box stands right before
/// glyph `glyph`, where the characters on both sides of it do not adjoin.
fn hasEdgeAt(shaped: *const inline_layout.Shaped, glyph: u32) bool {
    for (shaped.boxes.items[1..]) |box| {
        if (box.first != glyph and box.end != glyph) continue;
        const is_left = (box.first == glyph) == (box.direction == .left_to_right);
        const left = box.margin_left + box.padding.left;
        const right = box.padding.right + box.margin_right;
        if (box.first == box.end and (left != 0 or right != 0)) return true;
        if ((if (is_left) left else right) != 0) return true;
    }
    return false;
}

/// Whether the gap before glyph `glyph` holds a space, which the box around
/// that space holds too.
pub fn hasSpaceAt(gaps: []const Gap, glyph: u32) bool {
    const at = std.sort.partitionPoint(Gap, gaps, glyph, startsBefore);
    return at < gaps.len and gaps[at].glyph == glyph and gaps[at].has_space;
}

/// The run that stands for the innermost element around units `a` and `b`: a
/// text right inside it, or its anchor for the paragraph's own element.
fn runAround(tape: *const Tape, declared: Tape.Paragraph, firsts: ?inline_layout.Firsts, shaped: *const inline_layout.Shaped, a: u32, b: u32) Tape.Text {
    const units = shaped.units.items;
    const box = inline_layout.commonBox(shaped.boxes.items, units[a].box, units[b].box);
    for ([_]u32{ b, a }) |u| {
        const unit = units[u];
        if (unit.box != box or unit.is_atomic) continue;
        if (unit.pseudo != .none) return typographic.runOf(tape, declared, firsts.?, unit);
        return tape.texts.items[tape.nodes.items(.payload)[declared.node + unit.element]];
    }
    const anchor = tape.texts.items[declared.anchor];
    if (box == 0) return anchor;
    return element.boxRun(tape, declared.node + shaped.boxes.items[box].element) orelse anchor;
}

const testing = std.testing;

fn expectBoundaries(expected: []const Boundary, bytes: []const u8) !void {
    return expectBoundariesOf(@fromBackingInt(0), false, expected, bytes);
}

/// Expects the boundaries of `bytes`, set in `face`, to be `expected`.
fn expectBoundariesOf(face: text.FontId, is_vertical: bool, expected: []const Boundary, bytes: []const u8) !void {
    var glyphs: [32]text.ShapedGlyph = undefined;
    var len: usize = 0;
    var clusters = grapheme.iterator(bytes);
    var offset: usize = 0;
    while (clusters.next()) |cluster| : (len += 1) {
        glyphs[len] = .{ .glyph = 1, .font = face, .x = 0, .y = 0, .advance = 0, .cluster = @intCast(offset) };
        offset += cluster.len;
    }
    var boundaries: Boundaries = .{ .bytes = bytes, .glyphs = glyphs[0..len], .finds_punctuation = true, .is_vertical = is_vertical };
    for (expected) |boundary| try testing.expectEqual(boundary, boundaries.next());
    try testing.expectEqual(null, boundaries.next());
}

test Boundaries {
    try expectBoundaries(&.{ .{ .glyph = 2, .kind = .alpha }, .{ .glyph = 4, .kind = .alpha, .is_ideograph_after = true } }, "国国XX国");
    try expectBoundaries(&.{ .{ .glyph = 1, .kind = .numeric }, .{ .glyph = 2, .kind = .numeric, .is_ideograph_after = true } }, "年1年");
    // The full stop of Chinese and a mark on its own open none, and a letter
    // with a mark counts as the letter, a kana as an ideograph.
    try expectBoundaries(&.{}, "国。X");
    try expectBoundaries(&.{.{ .glyph = 1, .kind = .alpha, .is_ideograph_after = true }}, "e\u{301}の");
    try expectBoundaries(&.{.{ .glyph = 1, .kind = .alpha }}, "\u{20000}\u{fe00}A");
    // Hangul and a full-width letter are wide themselves.
    try expectBoundaries(&.{}, "国한Ａ");
    try expectBoundaries(&.{.{ .glyph = 2, .kind = .alpha, .has_space = true }}, "国 X");
    try expectBoundaries(&.{}, "国  X");
}

test "a letter that stands upright in a vertical line takes no space beside an ideograph, and a turned one does (css-text-4 8.4.1)" {
    const face: text.FontId = @fromBackingInt(0);
    try expectBoundariesOf(face, true, &.{}, "国X国1");
    try expectBoundariesOf(face.narrowed(), true, &.{}, "国X国1");
    try expectBoundariesOf(face.turned(.clockwise), true, &.{.{ .glyph = 1, .kind = .alpha }}, "国X");
}

test "French sets a space before a mark and inside its quotes" {
    try expectBoundaries(&.{ .{ .glyph = 1, .kind = .narrow }, .{ .glyph = 4, .kind = .wide } }, "a! b: ");
    try expectBoundaries(&.{ .{ .glyph = 1, .kind = .wide }, .{ .glyph = 2, .kind = .wide } }, "«a»");
    try expectBoundaries(&.{.{ .glyph = 1, .kind = .narrow }}, "a?!");
    try expectBoundaries(&.{}, "12:30 http://a b !");
}
