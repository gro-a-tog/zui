//! Where a line of text may break, by the Unicode Line Breaking Algorithm
//! (UAX #14) with its default rules, reading each code point's properties
//! from `line_break/table.zig`, which `tools/unicode/generate_line_break.zig`
//! writes from the Unicode Character Database.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const table = @import("line_break/table.zig");
const grapheme = @import("../edit/grapheme.zig");
const utf8 = @import("../edit/utf8.zig");
const hyphenation = @import("hyphenation.zig");
const white_space = @import("white_space.zig");
const strictness = @import("line_break/strictness.zig");
const southeast = @import("line_break/southeast.zig");

pub const Strictness = strictness.Strictness;

/// The version of Unicode whose rules and data this follows.
pub const unicode_version = table.unicode_version;

/// A place in a text where a new line may start.
pub const Break = struct {
    /// The byte offset of the first code point of the new line.
    offset: u32,
    /// Whether a new line must start here, as it must after a line feed.
    mandatory: bool,
    /// Whether a line may start here only when the word it is in does not
    /// fit a line alone, as `overflow-wrap` breaks one (css-text-3 §5.5).
    is_emergency: bool = false,
    /// Whether the place is inside a word, where the patterns of its
    /// language let it break under `hyphens: auto` (css-text-3 §5.4), so
    /// that a line that ends here shows a hyphen.
    is_hyphen: bool = false,
    /// Whether the place follows a solidus, which UAX #14 allows as "an
    /// additional, limited break opportunity to improve layout of Web
    /// addresses". css-text-3 §5.1 asks a user agent that breaks there to
    /// rank the break below the others, so a line ends here only where no
    /// other soft wrap opportunity since its start keeps it within its
    /// width.
    is_after_solidus: bool = false,
};

/// Appends, in rising order, each byte offset in `text` where a new line may
/// start. The start is never one, and the end only after a hard line break,
/// as a mandatory break at `text.len`. A byte that starts no valid UTF-8
/// sequence counts as a code point that allows no break, as a word joiner.
/// A script that `southeast` holds breaks between its letters.
/// Returns whether a place follows a solidus, so that a caller ranks the
/// breaks of only a text that holds one. Asserts that `text.len` fits a `u32`.
pub fn opportunities(gpa: Allocator, text: []const u8, out: *std.ArrayList(Break)) Allocator.Error!bool {
    const first = out.items.len;
    if (try appendByRules(gpa, text, out)) {
        @branchHint(.unlikely);
        try southeast.add(gpa, text, out, first);
    }
    // The solidus is the one character of class SY, and its byte stands in no
    // other character's UTF-8, so a text without it pays one search: a test of
    // each place in the loop cost a paragraph of 1,000 words 0.3% more.
    if (std.mem.findScalar(u8, text, '/') == null) return false;
    return markAfterSolidus(text, out.items[first..]);
}

/// Appends the places that the rules of UAX #14 give, and returns whether
/// `text` holds a character of `southeast`.
inline fn appendByRules(gpa: Allocator, text: []const u8, out: *std.ArrayList(Break)) Allocator.Error!bool {
    assert(text.len <= std.math.maxInt(u32));
    var units: Units = .init(text);
    var state: State = .start_of_text;
    // LB2: never break at the start of text.
    state.advance(units.next() orelse return false);
    while (units.next()) |unit| {
        switch (state.decide(unit, &units)) {
            .prohibited => {},
            .allowed => try appendPlace(gpa, out, .{ .offset = unit.offset, .mandatory = false }),
            .mandatory => try appendPlace(gpa, out, .{ .offset = unit.offset, .mandatory = true }),
        }
        state.advance(unit);
    }
    // LB3 breaks at the end of every text. A caller knows where the text
    // ends, so only the line that a hard break opens there is news.
    if (hard_breaks.contains(state.before.properties.class)) {
        try appendPlace(gpa, out, .{ .offset = @intCast(text.len), .mandatory = true });
    }
    return units.has_southeast;
}

/// Marks each place in `places` that follows a solidus, with the combining
/// marks and joiners that LB9 folds into it, and returns whether it marked
/// any. Out of line, as few texts hold a solidus.
noinline fn markAfterSolidus(text: []const u8, places: []Break) bool {
    var has_any = false;
    for (places) |*place| {
        if (place.mandatory) continue;
        var end: usize = place.offset;
        const is_after_solidus = while (end > 0) {
            const last = utf8.decodeLast(text[0..end]);
            if (last.value == '/') break true;
            const class = lookup(last.value).class;
            if (class != .cm and class != .zwj) break false;
            end -= last.len;
        } else false;
        if (is_after_solidus) {
            place.is_after_solidus = true;
            has_any = true;
        }
    }
    return has_any;
}

/// Appends `place` to `out` with the test for room in line: a list that keeps
/// its capacity from frame to frame nearly always has room, so most places
/// cost a compare and a store, not a call.
inline fn appendPlace(gpa: Allocator, out: *std.ArrayList(Break), place: Break) Allocator.Error!void {
    if (out.items.len == out.capacity) {
        @branchHint(.unlikely);
        try out.ensureUnusedCapacity(gpa, 1);
    }
    out.appendAssumeCapacity(place);
}

/// What `word-break` asks of the places between two letters (css-text-3
/// §5.2).
pub const WordBreak = enum(u2) { normal, break_all, keep_all, manual };

/// Which places inside a word that does not fit a line alone may start a
/// new line, as `overflow-wrap` asks (css-text-3 §5.5): none, each place
/// between two grapheme clusters, or each such place that min-content does
/// not count.
pub const Emergency = enum(u2) { none, anywhere, break_word };

/// What a sheet asks of line breaking past Unicode's rules: css-text-3's
/// `word-break` (§5.2), `line-break` (§5.3), `hyphens: none` (§5.4),
/// `overflow-wrap` (§5.5), and of css-text-4 the breaks after the spaces of
/// `white-space-collapse: break-spaces` (§4.1) and none at all under
/// `text-wrap-mode: nowrap` (§6.1). Every field at its default asks nothing,
/// and `opportunitiesUnder` gives what `opportunities` gives.
pub const Rules = bitpack struct(u16) {
    word_break: WordBreak = .normal,
    /// Whether a line may start at every place between two grapheme
    /// clusters, as `line-break: anywhere` lets it.
    is_any: bool = false,
    /// Whether a line may not start after a soft hyphen.
    is_soft_hyphen_off: bool = false,
    emergency: Emergency = .none,
    /// Whether a line may start after each space, each tab and each other
    /// space separator, and between two of them.
    is_space_breaking: bool = false,
    /// Whether a line may start only where it must.
    is_nowrap: bool = false,
    strictness: Strictness = .auto,
    /// Whether the text is written in Chinese or Japanese, which only
    /// `normal` and `loose` read.
    is_cj: bool = false,
    _: u5 = 0,

    /// Whether a place after a solidus keeps the rank that
    /// `Break.is_after_solidus` gives it: not under `word-break:
    /// break-all`, where css-text-3 §5.1 expects no break ranked below
    /// another, and not under `line-break: anywhere`, which forbids it.
    pub fn isRanked(rules: Rules) bool {
        return rules.word_break != .break_all and !rules.is_any;
    }
};

/// Appends each place where a new line may start, as `opportunities` does,
/// with `rules` applied to them, and returns whether a place follows a
/// solidus and keeps its rank.
pub fn opportunitiesUnder(gpa: Allocator, text: []const u8, rules: Rules, out: *std.ArrayList(Break)) Allocator.Error!bool {
    const first = out.items.len;
    const has_after_solidus = try opportunities(gpa, text, out);
    if (rules != Rules{}) try tailor(gpa, text, 0, @intCast(text.len), rules, out, first);
    return has_after_solidus and rules.isRanked() and !rules.is_nowrap;
}

/// Applies `rules` to the places in `out`, from index `first` on, that end a
/// stretch of `text` from byte `start` to `end`, as `opportunities` gave them
/// for all of `text`. A place between two grapheme clusters that the rules
/// allow is added, one they forbid is dropped, and a mandatory one stays.
pub fn tailor(gpa: Allocator, text: []const u8, start: u32, end: u32, rules: Rules, out: *std.ArrayList(Break), first: usize) Allocator.Error!void {
    var from = first;
    while (from < out.items.len and out.items[from].offset <= start) from += 1;
    var to = from;
    while (to < out.items.len and out.items[to].offset <= end) to += 1;
    var made: std.ArrayList(Break) = .empty;
    defer made.deinit(gpa);
    var next = from;
    var at: u32 = start;
    while (at < end) {
        const boundary: u32 = @intCast(grapheme.nextBoundary(text, at));
        // A place `opportunities` gave inside a cluster stays as it was.
        while (next < to and out.items[next].offset < boundary) : (next += 1) try made.append(gpa, out.items[next]);
        const given: ?Break = if (next < to and out.items[next].offset == boundary) given: {
            next += 1;
            break :given out.items[next - 1];
        } else null;
        at = boundary;
        if (given) |found| if (found.mandatory) {
            try made.append(gpa, found);
            continue;
        };
        if (boundary >= text.len) continue;
        if (decided(text, boundary, boundary, given, rules)) |opportunity| try made.append(gpa, opportunity);
    }
    while (next < to) : (next += 1) try made.append(gpa, out.items[next]);
    try out.replaceRange(gpa, from, to - from, made.items);
}

/// Decides again the place at byte `offset` of `text`, where Unicode's rules
/// allow `given`, in `out`, a list in rising order: a line may break there
/// where either of `sides` lets it, the rules of the texts before and after
/// it. The text before it ends at `end`, ahead of what stands there out of the
/// flow. A mandatory one stays, and one inside a grapheme cluster too. Returns
/// whether the place is an emergency one.
pub fn retailor(gpa: Allocator, text: []const u8, end: u32, offset: u32, given: ?Break, sides: [2]Rules, out: *std.ArrayList(Break)) Allocator.Error!bool {
    if (offset == 0 or offset >= text.len or !grapheme.isBoundary(text, offset)) return false;
    const index = std.sort.partitionPoint(Break, out.items, offset, isBefore);
    const holds = index < out.items.len and out.items[index].offset == offset;
    if (holds and out.items[index].mandatory) return false;
    var place = decided(text, end, offset, given, sides[0]);
    if (place == null or place.?.is_emergency) place = decided(text, end, offset, given, sides[1]) orelse place;
    const found = place orelse {
        if (holds) _ = out.orderedRemove(index);
        return false;
    };
    if (holds) out.items[index] = found else try out.insert(gpa, index, found);
    return found.is_emergency;
}

/// Whether a line may start at an atomic inline that follows `text`, as it
/// may after any character but one of the classes GL, WJ and ZWJ, and after
/// a no-break space (css-text-3 §5.1).
pub fn isOpenBeforeAtomic(text: []const u8) bool {
    return isOpenBesideAtomic(utf8.decodeLast(text).value);
}

/// Whether a line may start at `text` after an atomic inline, as
/// `isOpenBeforeAtomic` has it. White space stays on the line it ends.
pub fn isOpenAfterAtomic(text: []const u8) bool {
    if (white_space.isHanging(text, 0)) return false;
    const code_point = utf8.decodeFirst(text).value;
    return switch (lookup(code_point).class) {
        .bk, .cr, .lf, .nl, .sp, .zw => false,
        else => isOpenBesideAtomic(code_point),
    };
}

fn isOpenBesideAtomic(code_point: u21) bool {
    if (code_point == 0xa0) return true;
    return switch (lookup(code_point).class) {
        .gl, .wj, .zwj => false,
        else => true,
    };
}

fn isBefore(offset: u32, place: Break) bool {
    return place.offset < offset;
}

/// The place to break at byte `offset` of `text`, between two grapheme
/// clusters, that `rules` leave, where Unicode's rules allow `given` there and
/// the text before it ends at `end`, or null for none. A place after a solidus keeps its rank, but under
/// `word-break: break-all`, which css-text-3 §5.1 expects to rank no
/// break below another, and `line-break: anywhere`, which forbids it.
fn decided(text: []const u8, end: u32, offset: u32, given: ?Break, rules: Rules) ?Break {
    if (rules.is_nowrap) return null;
    const before_point = utf8.decodeLast(text[0..end]).value;
    const before = lookup(before_point).class;
    const after_point = utf8.decodeFirst(text[offset..]).value;
    const after = lookup(after_point).class;
    var is_soft = given != null;
    const is_letters = word_letters.contains(before) and word_letters.contains(after);
    if (rules.word_break == .keep_all and is_letters) is_soft = false;
    if ((rules.word_break == .keep_all or rules.word_break == .manual) and southeast.isBetween(before_point, after_point)) is_soft = false;
    if (rules.word_break == .break_all and (is_letters or isBreakOfIdeographs(before, after))) is_soft = true;
    if (rules.is_soft_hyphen_off and std.mem.endsWith(u8, text[0..end], "\u{ad}")) is_soft = false;
    if (rules.is_any) is_soft = true;
    if (!is_soft and strictness.allows(rules.strictness, rules.is_cj, rules.word_break == .break_all, .{ .code_point = before_point, .class = before }, .{ .code_point = after_point, .class = after })) is_soft = true;
    // A tab is a preserved white space as a space is (css-text-4 §4.1),
    // and Unicode's rules give it a class of its own.
    // U+2007 and U+202F are of the class GL, which no value tailors.
    if (rules.is_space_breaking and before != .gl and white_space.isHanging(text, end - utf8.decodeLast(text[0..end]).len)) is_soft = true;
    if (is_soft) {
        const is_after_solidus = if (given) |found| found.is_after_solidus and rules.isRanked() else false;
        return .{ .offset = offset, .mandatory = false, .is_after_solidus = is_after_solidus };
    }
    if (rules.emergency == .none or hard_breaks.contains(after)) return null;
    // A space that hangs leaves its word no wider, so only one that takes
    // room starts a line of its own.
    if (after == .sp and !rules.is_space_breaking) return null;
    return .{ .offset = offset, .mandatory = false, .is_emergency = true };
}

/// Whether a line may break between `before` and `after` once `word-break:
/// break-all` has each letter among them count as an ideograph (css-text-3
/// §5.2), where Unicode's rules LB24, LB25, LB29 and LB30 keep a letter
/// beside the other.
fn isBreakOfIdeographs(before: Class, after: Class) bool {
    if (word_letters.contains(before)) return after == .pr or after == .op;
    return word_letters.contains(after) and (before == .po or before == .is or before == .cp);
}

/// Adds to the places in `out`, from index `first` on, each place inside a
/// word of `text` from byte `start` to `end` where the patterns of `language`
/// break the word under `limits` (css-text-3 §5.4), and returns whether it
/// added any. `out` holds the places as `tailor` leaves them. A word that
/// holds a soft hyphen or U+2010 breaks only there, as §5.4 asks. A place
/// that only an overlong word takes becomes the patterns', which rank before
/// `overflow-wrap`. The caller asks for no text that does not wrap. Asserts
/// that `language` is one.
pub fn hyphenate(
    gpa: Allocator,
    text: []const u8,
    start: u32,
    end: u32,
    language: hyphenation.Language,
    limits: hyphenation.Limits,
    out: *std.ArrayList(Break),
    first: usize,
) Allocator.Error!bool {
    assert(language != .none);
    if (!hyphenation.is_enabled) return false;
    var from = first;
    while (from < out.items.len and out.items[from].offset <= start) from += 1;
    var to = from;
    while (to < out.items.len and out.items[to].offset <= end) to += 1;
    var made: std.ArrayList(Break) = .empty;
    defer made.deinit(gpa);
    var has_any = false;
    var next = from;
    var at: u32 = start;
    var is_joined = false;
    while (at < end) {
        var stop = next;
        while (stop < to and out.items[stop].is_emergency) stop += 1;
        const stretch_end = if (stop < to) out.items[stop].offset else end;
        const stretch = text[at..stretch_end];
        if (!is_joined and !hasConditionalHyphen(stretch)) {
            var places = hyphenation.breaks(language, stretch, limits);
            while (places.next()) |offset| {
                const place = at + @as(u32, @intCast(offset));
                while (next < stop and out.items[next].offset < place) : (next += 1) try made.append(gpa, out.items[next]);
                if (next < stop and out.items[next].offset == place) next += 1;
                try made.append(gpa, .{ .offset = place, .mandatory = false, .is_hyphen = true });
                has_any = true;
            }
        }
        while (next < stop) : (next += 1) try made.append(gpa, out.items[next]);
        is_joined = false;
        if (stop < to) {
            try made.append(gpa, out.items[stop]);
            next = stop + 1;
            is_joined = !out.items[stop].mandatory and endsInConditionalHyphen(stretch);
        }
        at = stretch_end;
    }
    if (has_any) try out.replaceRange(gpa, from, to - from, made.items);
    return has_any;
}

/// U+00AD and U+2010, the conditional hyphenation characters of css-text-3
/// §5.4: a word that holds either breaks only at them.
const conditional_hyphens = [_][]const u8{ "\u{ad}", "\u{2010}" };

fn hasConditionalHyphen(stretch: []const u8) bool {
    // Both start with a byte that no ASCII text holds.
    if (std.mem.findAny(u8, stretch, "\xc2\xe2") == null) return false;
    for (conditional_hyphens) |hyphen| {
        if (std.mem.find(u8, stretch, hyphen) != null) return true;
    }
    return false;
}

fn endsInConditionalHyphen(stretch: []const u8) bool {
    for (conditional_hyphens) |hyphen| {
        if (std.mem.endsWith(u8, stretch, hyphen)) return true;
    }
    return false;
}

/// The classes of the units that css-text-3 §5.2 counts as the letters of a
/// word, which `word-break` reads: typographic letter units and the units
/// of NU, AL, AI and ID, the last three of which the table folds into AL
/// and the ideographs.
const word_letters: Set = .initMany(&.{ .al, .al_dotted_circle, .hl, .nu, .id, .eb, .em, .jl, .jv, .jt, .h2, .h3, .ak, .as });

const Class = table.Class;
const Properties = table.Properties;
const Set = std.EnumSet(Class);

const hard_breaks: Set = .initMany(&.{ .bk, .cr, .lf, .nl });
const quotes: Set = .initMany(&.{ .qu, .qu_pi, .qu_pf });
const hyphens: Set = .initMany(&.{ .hy, .hh });
/// What the rules write as (AL | HL).
const letters: Set = .initMany(&.{ .al, .al_dotted_circle, .hl });
/// What the rules write as (PR | PO).
const affixes: Set = .initMany(&.{ .pr, .po });
/// What the rules write as (ID | EB | EM).
const ideographs: Set = .initMany(&.{ .id, .eb, .em });
/// What the rules write as (JL | JV | JT | H2 | H3).
const hangul: Set = .initMany(&.{ .jl, .jv, .jt, .h2, .h3 });
/// What rule LB28a writes as (AK | ◌ | AS).
const aksaras: Set = .initMany(&.{ .ak, .al_dotted_circle, .as });
/// What may stand before the initial quotation mark of rule LB15a, besides
/// the start of text.
const before_initial_quote: Set = .initMany(&.{ .bk, .cr, .lf, .nl, .op, .qu, .qu_pi, .qu_pf, .gl, .sp, .zw });
/// What may stand after the final quotation mark of rule LB15b, besides the
/// end of text.
const after_final_quote: Set = .initMany(&.{ .sp, .gl, .wj, .cl, .qu, .qu_pi, .qu_pf, .cp, .ex, .is, .sy, .bk, .cr, .lf, .nl, .zw });
/// What may stand before the word-initial hyphen of rule LB20a, besides the
/// start of text.
const before_initial_hyphen: Set = .initMany(&.{ .bk, .cr, .lf, .nl, .sp, .zw, .cb, .gl });

/// What rule LB10 makes of a combining mark or a joiner with no base: the
/// properties of U+0041.
const baseless_mark: Properties = .{ .class = .al, .is_east_asian = false, .is_unassigned_pictographic = false };

/// What a byte that starts no valid sequence counts as.
const invalid_byte: Properties = .{ .class = .wj, .is_east_asian = false, .is_unassigned_pictographic = false };

/// The properties of `code_point` that the rules read.
pub fn lookup(code_point: u21) Properties {
    const block: usize = table.stage1[code_point >> table.block_bits];
    const offset = code_point & ((1 << table.block_bits) - 1);
    return @bitCast(table.stage2[(block << table.block_bits) | offset]);
}

/// A code point together with the combining marks and joiners that rule LB9
/// folds into it. The rules from LB9 on see it as one code point.
const Unit = struct {
    /// The byte offset of its first code point.
    offset: u32,
    properties: Properties,
    /// Whether its last code point is a zero width joiner, which rule LB8a
    /// reads before LB9 folds the joiner away.
    ends_with_joiner: bool,
};

/// Iterates over the units of a text, with a look ahead of two.
const Units = struct {
    text: []const u8,
    /// The offset of the first code point that no unit holds yet.
    index: usize,
    /// The properties of that code point and its length in bytes, decoded
    /// ahead so that each code point is decoded once. The length is 0 at the
    /// end of the text.
    upcoming: Properties,
    upcoming_len: u3,
    /// The units that `peek` took before `next` asked for them.
    ahead: [2]Unit,
    ahead_len: u2,
    /// Whether a code point so far is one of `southeast`.
    has_southeast: bool,

    fn init(text: []const u8) Units {
        var units: Units = .{
            .text = text,
            .index = 0,
            .upcoming = undefined,
            .upcoming_len = 0,
            .ahead = undefined,
            .ahead_len = 0,
            .has_southeast = false,
        };
        units.decode();
        return units;
    }

    fn next(units: *Units) ?Unit {
        if (units.ahead_len == 0) return units.take();
        const unit = units.ahead[0];
        units.ahead_len -= 1;
        if (units.ahead_len != 0) units.ahead[0] = units.ahead[1];
        return unit;
    }

    /// Looks ahead at the unit that the call after `n` calls of `next` would
    /// return, without advancing the iterator. Null stands for the end of
    /// the text.
    fn peek(units: *Units, n: u1) ?Unit {
        while (units.ahead_len <= n) {
            units.ahead[units.ahead_len] = units.take() orelse return null;
            units.ahead_len += 1;
        }
        return units.ahead[n];
    }

    fn take(units: *Units) ?Unit {
        if (units.upcoming_len == 0) return null;
        var unit: Unit = .{
            .offset = @intCast(units.index),
            .properties = units.upcoming,
            .ends_with_joiner = units.upcoming.class == .zwj,
        };
        units.skip();
        switch (unit.properties.class) {
            // LB9 folds nothing into these.
            .bk, .cr, .lf, .nl, .sp, .zw => return unit,
            // LB10: no base came before this one.
            .cm, .zwj => unit.properties = baseless_mark,
            else => {},
        }
        while (units.upcoming_len != 0) : (units.skip()) {
            switch (units.upcoming.class) {
                .cm => unit.ends_with_joiner = false,
                .zwj => unit.ends_with_joiner = true,
                else => break,
            }
        }
        return unit;
    }

    /// Steps over the upcoming code point.
    fn skip(units: *Units) void {
        units.index += units.upcoming_len;
        units.decode();
    }

    /// Decodes the code point at `index` into `upcoming`.
    fn decode(units: *Units) void {
        const bytes = units.text[units.index..];
        if (bytes.len == 0) {
            units.upcoming_len = 0;
        } else if (bytes[0] < 0x80) {
            units.upcoming_len = 1;
            units.upcoming = lookup(bytes[0]);
        } else if (decodeFirst(bytes)) |decoded| {
            const code_point, units.upcoming_len = decoded;
            units.upcoming = lookup(code_point);
            if (units.upcoming_len >= 3 and southeast.contains(code_point)) units.has_southeast = true;
        } else {
            units.upcoming = invalid_byte;
            units.upcoming_len = 1;
        }
    }
};

/// Decodes the code point that `bytes` starts with, and gives its length in
/// bytes. Returns null when `bytes` starts with no valid sequence. Asserts
/// that `bytes` is not empty.
fn decodeFirst(bytes: []const u8) ?struct { u21, u3 } {
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return null;
    if (len > bytes.len) return null;
    const code_point: u21 = switch (len) {
        1 => bytes[0],
        2 => std.unicode.utf8Decode2(bytes[0..2].*) catch return null,
        3 => std.unicode.utf8Decode3(bytes[0..3].*) catch return null,
        4 => std.unicode.utf8Decode4(bytes[0..4].*) catch return null,
        else => unreachable,
    };
    return .{ code_point, len };
}

/// What the rules decide about the position between two units.
const Verdict = enum { prohibited, allowed, mandatory };

/// What the rules remember of the units before a position.
const State = struct {
    /// The unit right before the position.
    before: Unit,
    /// The class that an `X SP*` in a rule matches: of the unit before the
    /// position, or of the unit before the spaces that end there. It stays
    /// BK, which no such rule names, while the text has had spaces only.
    before_spaces: Class,
    /// Whether the unit before `before` is East Asian, for LB19a.
    is_east_asian_two_before: bool,
    /// Whether `before_spaces` is an initial quotation mark that follows
    /// what LB15a asks for.
    is_after_initial_quote: bool,
    /// Whether `before` is a hyphen that begins a word, for LB20a.
    is_after_initial_hyphen: bool,
    /// Whether `before` is a hyphen that follows a Hebrew letter, for LB21a.
    is_after_hebrew_hyphen: bool,
    /// Whether `before` is a virama that follows an aksara, for LB28a.
    is_after_aksara_virama: bool,
    /// Whether the regional indicators that end at `before` are odd in
    /// number, for LB30a.
    is_after_odd_indicators: bool,
    /// How much of a number ends at `before`, for LB25.
    number: enum {
        none,
        /// NU ( SY | IS )*
        digits,
        /// NU ( SY | IS )* ( CL | CP )
        closed,
    },

    /// Where a rule names the start of text, it treats it as it treats BK:
    /// it stands in the sets of LB15a and LB20a beside BK, and it is neither
    /// East Asian nor a regional indicator.
    const start_of_text: State = .{
        .before = .{
            .offset = 0,
            .properties = .{ .class = .bk, .is_east_asian = false, .is_unassigned_pictographic = false },
            .ends_with_joiner = false,
        },
        .before_spaces = .bk,
        .is_east_asian_two_before = false,
        .is_after_initial_quote = false,
        .is_after_initial_hyphen = false,
        .is_after_hebrew_hyphen = false,
        .is_after_aksara_virama = false,
        .is_after_odd_indicators = false,
        .number = .none,
    };

    /// Moves the position to the other side of `unit`.
    fn advance(state: *State, unit: Unit) void {
        const a = state.before.properties.class;
        const b = unit.properties.class;
        if (b != .sp) {
            state.before_spaces = b;
            state.is_after_initial_quote = b == .qu_pi and before_initial_quote.contains(a);
        }
        state.is_east_asian_two_before = state.before.properties.is_east_asian;
        state.is_after_initial_hyphen = hyphens.contains(b) and before_initial_hyphen.contains(a);
        state.is_after_hebrew_hyphen = hyphens.contains(b) and a == .hl;
        state.is_after_aksara_virama = b == .vi and aksaras.contains(a);
        state.is_after_odd_indicators = b == .ri and !state.is_after_odd_indicators;
        state.number = switch (b) {
            .nu => .digits,
            .sy, .is => if (state.number == .digits) .digits else .none,
            .cl, .cp => if (state.number == .digits) .closed else .none,
            else => .none,
        };
        state.before = unit;
    }

    /// Decides the position between the units before and `unit`, by the
    /// first rule that matches. `units` has just returned `unit`.
    fn decide(state: *const State, unit: Unit, units: *Units) Verdict {
        const before = state.before.properties;
        const after = unit.properties;
        const a = before.class;
        const b = after.class;

        // LB4, LB5: break after hard line breaks, and keep CR LF together.
        switch (a) {
            .bk, .lf, .nl => return .mandatory,
            .cr => return if (b == .lf) .prohibited else .mandatory,
            else => {},
        }
        switch (b) {
            // LB6: do not break before hard line breaks.
            .bk, .cr, .lf, .nl => return .prohibited,
            // LB7: do not break before spaces or zero width space.
            .sp, .zw => return .prohibited,
            else => {},
        }
        // LB8: ZW SP* ÷
        if (state.before_spaces == .zw) return .allowed;
        // LB8a: ZWJ ×
        if (state.before.ends_with_joiner) return .prohibited;
        // Most positions lie inside a word or between two ideographs, and the
        // rules below take the longest to say so: none before LB28 matches
        // two AL, and none before LB31 matches two ID.
        if (a == .al and b == .al) return .prohibited;
        if (a == .id and b == .id) return .allowed;
        // LB11: × WJ, WJ ×
        if (a == .wj or b == .wj) return .prohibited;
        // LB12: GL ×
        if (a == .gl) return .prohibited;
        // LB12a: [^SP HY HH] × GL
        if (b == .gl and a != .sp and !hyphens.contains(a)) return .prohibited;
        // LB13: × CL, × CP, × EX, × SY
        switch (b) {
            .cl, .cp, .ex, .sy => return .prohibited,
            else => {},
        }
        // LB14: OP SP* ×
        if (state.before_spaces == .op) return .prohibited;
        // LB15a: (sot | BK | CR | LF | NL | OP | QU | GL | SP | ZW) [\p{Pi}&QU] SP* ×
        if (state.is_after_initial_quote) return .prohibited;
        // LB15b: × [\p{Pf}&QU] (SP | GL | WJ | CL | QU | CP | EX | IS | SY | BK | CR | LF | NL | ZW | eot)
        if (b == .qu_pf) {
            const next = units.peek(0) orelse return .prohibited;
            if (after_final_quote.contains(next.properties.class)) return .prohibited;
        }
        if (b == .is) {
            // LB15c: SP ÷ IS NU
            if (a == .sp) {
                if (units.peek(0)) |next| {
                    if (next.properties.class == .nu) return .allowed;
                }
            }
            // LB15d: × IS
            return .prohibited;
        }
        // LB16: (CL | CP) SP* × NS
        if (b == .ns and (state.before_spaces == .cl or state.before_spaces == .cp)) return .prohibited;
        // LB17: B2 SP* × B2
        if (b == .b2 and state.before_spaces == .b2) return .prohibited;
        // LB18: SP ÷
        if (a == .sp) return .allowed;
        // LB19: × [QU - \p{Pi}], [QU - \p{Pf}] ×
        if (b == .qu or b == .qu_pf) return .prohibited;
        if (a == .qu or a == .qu_pi) return .prohibited;
        // LB19a: [^$EastAsian] × QU, × QU ([^$EastAsian] | eot)
        if (quotes.contains(b)) {
            if (!before.is_east_asian) return .prohibited;
            const next = units.peek(0) orelse return .prohibited;
            if (!next.properties.is_east_asian) return .prohibited;
        }
        // LB19a: QU × [^$EastAsian], (sot | [^$EastAsian]) QU ×
        if (quotes.contains(a)) {
            if (!after.is_east_asian) return .prohibited;
            if (!state.is_east_asian_two_before) return .prohibited;
        }
        // LB20: ÷ CB, CB ÷
        if (a == .cb or b == .cb) return .allowed;
        // LB20a: (sot | BK | CR | LF | NL | SP | ZW | CB | GL) (HY | HH) × (AL | HL)
        if (state.is_after_initial_hyphen and letters.contains(b)) return .prohibited;
        // LB21: × BA, × HH, × HY, × NS, BB ×
        switch (b) {
            .ba, .hh, .hy, .ns => return .prohibited,
            else => {},
        }
        if (a == .bb) return .prohibited;
        // LB21a: HL (HY | HH) × [^HL]
        if (state.is_after_hebrew_hyphen and b != .hl) return .prohibited;
        // LB21b: SY × HL
        if (a == .sy and b == .hl) return .prohibited;
        // LB22: × IN
        if (b == .in) return .prohibited;
        // LB23: (AL | HL) × NU, NU × (AL | HL)
        if (letters.contains(a) and b == .nu) return .prohibited;
        if (a == .nu and letters.contains(b)) return .prohibited;
        // LB23a: PR × (ID | EB | EM), (ID | EB | EM) × PO
        if (a == .pr and ideographs.contains(b)) return .prohibited;
        if (ideographs.contains(a) and b == .po) return .prohibited;
        // LB24: (PR | PO) × (AL | HL), (AL | HL) × (PR | PO)
        if (affixes.contains(a) and letters.contains(b)) return .prohibited;
        if (letters.contains(a) and affixes.contains(b)) return .prohibited;
        // LB25: NU (SY | IS)* (CL | CP)? × (PO | PR)
        if (state.number != .none and affixes.contains(b)) return .prohibited;
        if (affixes.contains(a)) {
            // LB25: (PO | PR) × NU
            if (b == .nu) return .prohibited;
            // LB25: (PO | PR) × OP NU, (PO | PR) × OP IS NU
            if (b == .op) {
                if (units.peek(0)) |next| switch (next.properties.class) {
                    .nu => return .prohibited,
                    .is => if (units.peek(1)) |second| {
                        if (second.properties.class == .nu) return .prohibited;
                    },
                    else => {},
                };
            }
        }
        if (b == .nu) {
            // LB25: HY × NU, IS × NU
            if (a == .hy or a == .is) return .prohibited;
            // LB25: NU (SY | IS)* × NU
            if (state.number == .digits) return .prohibited;
        }
        // LB26: JL × (JL | JV | H2 | H3), (JV | H2) × (JV | JT), (JT | H3) × JT
        switch (a) {
            .jl => switch (b) {
                .jl, .jv, .h2, .h3 => return .prohibited,
                else => {},
            },
            .jv, .h2 => switch (b) {
                .jv, .jt => return .prohibited,
                else => {},
            },
            .jt, .h3 => if (b == .jt) return .prohibited,
            else => {},
        }
        // LB27: (JL | JV | JT | H2 | H3) × PO, PR × (JL | JV | JT | H2 | H3)
        if (hangul.contains(a) and b == .po) return .prohibited;
        if (a == .pr and hangul.contains(b)) return .prohibited;
        // LB28: (AL | HL) × (AL | HL)
        if (letters.contains(a) and letters.contains(b)) return .prohibited;
        // LB28a: AP × (AK | ◌ | AS)
        if (a == .ap and aksaras.contains(b)) return .prohibited;
        if (aksaras.contains(a)) {
            // LB28a: (AK | ◌ | AS) × (VF | VI)
            if (b == .vf or b == .vi) return .prohibited;
            // LB28a: (AK | ◌ | AS) × (AK | ◌ | AS) VF
            if (aksaras.contains(b)) {
                if (units.peek(0)) |next| {
                    if (next.properties.class == .vf) return .prohibited;
                }
            }
        }
        // LB28a: (AK | ◌ | AS) VI × (AK | ◌)
        if (state.is_after_aksara_virama and (b == .ak or b == .al_dotted_circle)) return .prohibited;
        // LB29: IS × (AL | HL)
        if (a == .is and letters.contains(b)) return .prohibited;
        // LB30: (AL | HL | NU) × [OP-$EastAsian], [CP-$EastAsian] × (AL | HL | NU)
        if (b == .op and !after.is_east_asian and (a == .nu or letters.contains(a))) return .prohibited;
        if (a == .cp and !before.is_east_asian and (b == .nu or letters.contains(b))) return .prohibited;
        // LB30a: (sot | [^RI]) (RI RI)* RI × RI
        if (b == .ri and state.is_after_odd_indicators) return .prohibited;
        // LB30b: EB × EM, [\p{Extended_Pictographic}&\p{Cn}] × EM
        if (b == .em and (a == .eb or before.is_unassigned_pictographic)) return .prohibited;
        // LB31: break everywhere else.
        return .allowed;
    }
};

fn expectBreaks(text: []const u8, expected: []const Break) !void {
    const gpa = std.testing.allocator;
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);
    const has_after_solidus = try opportunities(gpa, text, &breaks);
    try std.testing.expectEqualSlices(Break, expected, breaks.items);
    const is_expected = for (expected) |b| {
        if (b.is_after_solidus) break true;
    } else false;
    try std.testing.expectEqual(is_expected, has_after_solidus);
}

test opportunities {
    // A space allows a break after it.
    try expectBreaks("aaa bbb", &.{.{ .offset = 4, .mandatory = false }});
    // A no-break space allows none.
    try expectBreaks("aaa\u{A0}bbb", &.{});
    // A hyphen allows one after it.
    try expectBreaks("aaa-bbb", &.{.{ .offset = 4, .mandatory = false }});
    // A line feed forces one.
    try expectBreaks("aaa\nbbb", &.{.{ .offset = 4, .mandatory = true }});
}

/// Expects the places `opportunitiesUnder` gives `text` under `rules`.
fn expectTailored(text: []const u8, rules: Rules, expected: []const Break) !void {
    const gpa = std.testing.allocator;
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);
    const has_after_solidus = try opportunitiesUnder(gpa, text, rules, &breaks);
    try std.testing.expectEqualSlices(Break, expected, breaks.items);
    const is_expected = for (expected) |b| {
        if (b.is_after_solidus) break true;
    } else false;
    try std.testing.expectEqual(is_expected, has_after_solidus);
}

test opportunitiesUnder {
    // `word-break: break-all` breaks between two letters too.
    try expectTailored("ab cd", .{ .word_break = .break_all }, &.{
        .{ .offset = 1, .mandatory = false },
        .{ .offset = 3, .mandatory = false },
        .{ .offset = 4, .mandatory = false },
    });
    // `keep-all` keeps ideographs together, and breaks after the space.
    try expectTailored("日本 語", .{ .word_break = .keep_all }, &.{.{ .offset = 7, .mandatory = false }});
    // `nowrap` keeps only the breaks a row must end at.
    try expectTailored("a b\nc", .{ .is_nowrap = true }, &.{.{ .offset = 4, .mandatory = true }});
    // `hyphens: none` takes the break after a soft hyphen away.
    try expectTailored("aa\u{ad}bb", .{}, &.{.{ .offset = 4, .mandatory = false }});
    try expectTailored("aa\u{ad}bb", .{ .is_soft_hyphen_off = true }, &.{});
    // `overflow-wrap: anywhere` marks a place between each two letters as
    // one for a word that fits no row alone.
    try expectTailored("ab cd", .{ .emergency = .anywhere }, &.{
        .{ .offset = 1, .mandatory = false, .is_emergency = true },
        .{ .offset = 3, .mandatory = false },
        .{ .offset = 4, .mandatory = false, .is_emergency = true },
    });
    // `break-spaces` breaks after each space, and `line-break: anywhere`
    // around every character.
    try expectTailored("a  b", .{ .is_space_breaking = true }, &.{
        .{ .offset = 2, .mandatory = false },
        .{ .offset = 3, .mandatory = false },
    });
    try expectTailored("a\t\tb", .{ .is_space_breaking = true }, &.{
        .{ .offset = 2, .mandatory = false },
        .{ .offset = 3, .mandatory = false },
    });
    try expectTailored("a,b", .{ .is_any = true }, &.{
        .{ .offset = 1, .mandatory = false },
        .{ .offset = 2, .mandatory = false },
    });
}

test "break-spaces breaks after each other space separator" {
    try expectTailored("a\u{3000}\u{3000}b", .{}, &.{.{ .offset = 7, .mandatory = false }});
    try expectTailored("a\u{3000}\u{3000}b", .{ .is_space_breaking = true }, &.{
        .{ .offset = 4, .mandatory = false },
        .{ .offset = 7, .mandatory = false },
    });
    try expectTailored("a\u{2007}b", .{ .is_space_breaking = true }, &.{});
}

test "a word too long for its line breaks before a space that takes room" {
    try expectTailored("a b", .{ .emergency = .anywhere }, &.{.{ .offset = 2, .mandatory = false }});
    try expectTailored("a b", .{ .emergency = .anywhere, .is_space_breaking = true }, &.{
        .{ .offset = 1, .mandatory = false, .is_emergency = true },
        .{ .offset = 2, .mandatory = false },
    });
    // Unicode's rules keep a closing bracket with the space before it.
    try expectTailored(" )", .{}, &.{});
    try expectTailored(" )", .{ .emergency = .anywhere }, &.{.{ .offset = 1, .mandatory = false, .is_emergency = true }});
}

test "break-all has a letter beside a prefix or a bracket break as an ideograph does" {
    try expectTailored("a\\b", .{}, &.{});
    try expectTailored("a\\b", .{ .word_break = .break_all }, &.{.{ .offset = 1, .mandatory = false }});
    try expectTailored("a(b)c", .{ .word_break = .break_all }, &.{
        .{ .offset = 1, .mandatory = false },
        .{ .offset = 4, .mandatory = false },
    });
}

test "line-break: normal and loose break before a small kana" {
    try expectTailored("\u{6587}\u{3041}", .{}, &.{});
    try expectTailored("\u{6587}\u{3041}", .{ .strictness = .strict }, &.{});
    try expectTailored("\u{6587}\u{3041}", .{ .strictness = .normal }, &.{.{ .offset = 3, .mandatory = false }});
    try expectTailored("\u{6587}\u{ff01}", .{ .strictness = .loose }, &.{});
    try expectTailored("\u{6587}\u{ff01}", .{ .strictness = .loose, .is_cj = true }, &.{.{ .offset = 3, .mandatory = false }});
}

test retailor {
    const gpa = std.testing.allocator;
    var places: std.ArrayList(Break) = .empty;
    defer places.deinit(gpa);
    try places.appendSlice(gpa, &.{ .{ .offset = 1, .mandatory = false }, .{ .offset = 3, .mandatory = false } });
    const text = "abcd";
    const none: Rules = .{};
    const break_all: Rules = .{ .word_break = .break_all };
    // Either side lets a line break.
    try std.testing.expect(!try retailor(gpa, text, 2, 2, null, .{ none, break_all }, &places));
    try std.testing.expectEqualSlices(Break, &.{ .{ .offset = 1, .mandatory = false }, .{ .offset = 2, .mandatory = false }, .{ .offset = 3, .mandatory = false } }, places.items);
    try std.testing.expect(!try retailor(gpa, text, 3, 3, null, .{ none, none }, &places));
    try std.testing.expect(try retailor(gpa, text, 1, 1, null, .{ .{ .emergency = .anywhere }, none }, &places));
    try std.testing.expectEqualSlices(Break, &.{ .{ .offset = 1, .mandatory = false, .is_emergency = true }, .{ .offset = 2, .mandatory = false } }, places.items);
}

test "opportunities appends to what the list holds" {
    const gpa = std.testing.allocator;
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);
    _ = try opportunities(gpa, "a b", &breaks);
    _ = try opportunities(gpa, "c\nd e", &breaks);
    try std.testing.expectEqualSlices(Break, &.{
        .{ .offset = 2, .mandatory = false },
        .{ .offset = 2, .mandatory = true },
        .{ .offset = 4, .mandatory = false },
    }, breaks.items);
}

test "hard line breaks" {
    try expectBreaks("", &.{});
    try expectBreaks("a", &.{});
    // CR LF is one hard break.
    try expectBreaks("a\r\nb", &.{.{ .offset = 3, .mandatory = true }});
    try expectBreaks("a\rb", &.{.{ .offset = 2, .mandatory = true }});
    try expectBreaks("a\n\nb", &.{
        .{ .offset = 2, .mandatory = true },
        .{ .offset = 3, .mandatory = true },
    });
    // NEXT LINE and LINE SEPARATOR.
    try expectBreaks("a\u{85}b", &.{.{ .offset = 3, .mandatory = true }});
    try expectBreaks("a\u{2028}b", &.{.{ .offset = 4, .mandatory = true }});
    // A hard break at the end opens an empty last line.
    try expectBreaks("a\n", &.{.{ .offset = 2, .mandatory = true }});
    try expectBreaks("\n", &.{.{ .offset = 1, .mandatory = true }});
    // Spaces at the end of the text open none.
    try expectBreaks("a ", &.{});
}

test "spaces, punctuation and numbers" {
    // The break comes after a run of spaces, never inside it.
    try expectBreaks("a   b", &.{.{ .offset = 4, .mandatory = false }});
    try expectBreaks("Hello, world. (Yes!)", &.{
        .{ .offset = 7, .mandatory = false },
        .{ .offset = 14, .mandatory = false },
    });
    // A number keeps its sign, its separators and its currency.
    try expectBreaks("costs $1,234.50 or -3", &.{
        .{ .offset = 6, .mandatory = false },
        .{ .offset = 16, .mandatory = false },
        .{ .offset = 19, .mandatory = false },
    });
    // A hyphen before a digit does not break, and a path breaks after a slash.
    try expectBreaks("a-1", &.{});
    try expectBreaks("usr/lib", &.{.{ .offset = 4, .mandatory = false, .is_after_solidus = true }});
}

test "a web address breaks after each slash but the two of its scheme, and each such break ranks below the others" {
    // UAX #14 keeps "://" with the scheme by LB13, "example.org" whole by
    // LB15d and LB29, and "412" whole by LB25, and breaks after a slash
    // before a letter, and before a digit that no number comes before,
    // by LB31.
    try expectBreaks("see https://example.org/patches/412", &.{
        .{ .offset = 4, .mandatory = false },
        .{ .offset = 12, .mandatory = false, .is_after_solidus = true },
        .{ .offset = 24, .mandatory = false, .is_after_solidus = true },
        .{ .offset = 32, .mandatory = false, .is_after_solidus = true },
    });
    // A combining mark joins the slash before it (LB9), so the break
    // after the mark follows the slash.
    try expectBreaks("a/\u{301}b", &.{.{ .offset = 4, .mandatory = false, .is_after_solidus = true }});
    // A date breaks nowhere (LB25).
    try expectBreaks("06/07/99", &.{});
}

test "a break after a slash keeps its rank under overflow-wrap and loses it under break-all and line-break: anywhere" {
    const slash: Break = .{ .offset = 2, .mandatory = false, .is_after_solidus = true };
    try expectTailored("a/b", .{ .emergency = .anywhere }, &.{
        .{ .offset = 1, .mandatory = false, .is_emergency = true },
        slash,
    });
    try expectTailored("a/b", .{ .word_break = .keep_all }, &.{slash});
    // css-text-3 §5.1 expects no rank under `break-all` and forbids one
    // under `line-break: anywhere`.
    try expectTailored("a/b", .{ .word_break = .break_all }, &.{.{ .offset = 2, .mandatory = false }});
    try expectTailored("a/b", .{ .is_any = true }, &.{
        .{ .offset = 1, .mandatory = false },
        .{ .offset = 2, .mandatory = false },
    });
}

test "ideographs, marks and emoji" {
    // Ideographs break between each other, and not before closing punctuation.
    try expectBreaks("日本語。", &.{
        .{ .offset = 3, .mandatory = false },
        .{ .offset = 6, .mandatory = false },
    });
    // A combining mark stays with its base.
    try expectBreaks("e\u{301} e\u{301}", &.{.{ .offset = 4, .mandatory = false }});
    // A zero width space breaks, and a word joiner does not.
    try expectBreaks("a\u{200B}b", &.{.{ .offset = 4, .mandatory = false }});
    try expectBreaks("日\u{2060}本", &.{});
    // A joined emoji sequence, an emoji with a modifier, and a flag stay whole.
    try expectBreaks("👩\u{200D}👧👍🏽", &.{.{ .offset = 11, .mandatory = false }});
    try expectBreaks("🇩🇪🇫🇷", &.{.{ .offset = 8, .mandatory = false }});
}

test "Thai, Khmer and Burmese break between two letters of a word" {
    // A vowel that stands before its consonant starts a line with it, and one
    // that stands after it ends the line with it.
    try expectBreaks("ไทยภาษา", &.{
        .{ .offset = 6, .mandatory = false },
        .{ .offset = 9, .mandatory = false },
        .{ .offset = 15, .mandatory = false },
    });
    // A mark stays with its letter, and the sign that sets the next consonant
    // below keeps the two together.
    try expectBreaks("\u{e01}\u{e31}\u{e01}", &.{.{ .offset = 6, .mandatory = false }});
    try expectBreaks("\u{1780}\u{17d2}\u{1781}\u{1782}", &.{.{ .offset = 9, .mandatory = false }});
    try expectBreaks("\u{1000}\u{1039}\u{1000}\u{1001}", &.{.{ .offset = 9, .mandatory = false }});
    // So does a vowel sign that UAX #29 leaves a cluster of its own.
    try expectBreaks("\u{1000}\u{102c}\u{1000}", &.{.{ .offset = 6, .mandatory = false }});
    // Between such a letter and one of another script the word goes on.
    try expectBreaks("a\u{e01}b \u{e01}\u{e02}\n", &.{
        .{ .offset = 6, .mandatory = false },
        .{ .offset = 9, .mandatory = false },
        .{ .offset = 13, .mandatory = true },
    });
}

test "word-break: manual and keep-all break Thai only where the author says" {
    const text = "\u{e01}\u{e02}\u{200b}\u{e03}日本";
    try expectTailored(text, .{ .word_break = .manual }, &.{
        .{ .offset = 9, .mandatory = false },
        .{ .offset = 12, .mandatory = false },
        .{ .offset = 15, .mandatory = false },
    });
    try expectTailored(text, .{ .word_break = .keep_all }, &.{.{ .offset = 9, .mandatory = false }});
}

test "a letter of southeast has the class that UAX #14 resolves SA to" {
    for (0..0x110000) |index| {
        const code_point: u21 = @intCast(index);
        if (!southeast.contains(code_point)) continue;
        const class = lookup(code_point).class;
        try std.testing.expect(class == .al or class == .cm);
    }
}

test "invalid UTF-8 allows no break around the bad byte" {
    // Ideographs break on both sides of a letter, and on neither side of a
    // byte that starts no sequence.
    try expectBreaks("日a日", &.{
        .{ .offset = 3, .mandatory = false },
        .{ .offset = 4, .mandatory = false },
    });
    try expectBreaks("日\xff日", &.{});
    // Not even after a space, as with a word joiner.
    try expectBreaks("a \xff b", &.{.{ .offset = 4, .mandatory = false }});
    // A hard break still breaks.
    try expectBreaks("\xff\n\xff", &.{.{ .offset = 2, .mandatory = true }});
    // A sequence cut short, a stray continuation byte, an overlong form and a
    // surrogate are each bad bytes.
    try expectBreaks("日\xe6\x97", &.{});
    try expectBreaks("日\x80日", &.{});
    try expectBreaks("日\xc0\x80日", &.{});
    try expectBreaks("日\xed\xa0\x80日", &.{});
    // What follows a bad byte decodes as usual.
    try expectBreaks("\xe6a b", &.{.{ .offset = 3, .mandatory = false }});
}

test "any bytes give rising offsets inside the text" {
    const gpa = std.testing.allocator;
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(0x14);
    const random = prng.random();
    var buffer: [64]u8 = undefined;
    for (0..20_000) |_| {
        const text = buffer[0..random.uintLessThan(usize, buffer.len + 1)];
        random.bytes(text);
        // Half of the texts are mostly ASCII, so that valid runs occur.
        if (random.boolean()) {
            for (text) |*byte| {
                if (random.uintLessThan(u8, 4) != 0) byte.* &= 0x7f;
            }
        }
        breaks.clearRetainingCapacity();
        _ = try opportunities(gpa, text, &breaks);
        var last: u32 = 0;
        for (breaks.items) |found| {
            try std.testing.expect(found.offset > last);
            try std.testing.expect(found.offset <= text.len);
            last = found.offset;
        }
    }
}

test "allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var breaks: std.ArrayList(Break) = .empty;
            defer breaks.deinit(gpa);
            _ = try opportunities(gpa, "one two\nthree four five six seven eight nine ten", &breaks);
        }
    }.run, .{});
}

test lookup {
    try std.testing.expectEqual(.sp, lookup(' ').class);
    try std.testing.expectEqual(.al, lookup('a').class);
    try std.testing.expectEqual(.al_dotted_circle, lookup(0x25CC).class);
    try std.testing.expectEqual(.qu_pi, lookup(0x201C).class);
    try std.testing.expectEqual(.qu_pf, lookup(0x201D).class);
    try std.testing.expect(lookup(0x65E5).is_east_asian);
    try std.testing.expect(!lookup('a').is_east_asian);
    // The last code point, which is unassigned.
    try std.testing.expectEqual(.al, lookup(0x10FFFF).class);
}

// Unicode's own test, `LineBreakTest.txt`, for the version of the table. Each
// test is a line of code points with `÷` where a break is allowed and `×`
// where it is not.
test "LineBreakTest.txt" {
    const gpa = std.testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var expected: std.ArrayList(Break) = .empty;
    defer expected.deinit(gpa);
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);

    var tests: usize = 0;
    var failures: usize = 0;
    var declared: ?usize = null;
    var lines = std.mem.splitScalar(u8, @embedFile("line_break/LineBreakTest.txt"), '\n');
    var line_number: usize = 0;
    while (lines.next()) |line| {
        line_number += 1;
        if (std.mem.cutPrefix(u8, line, "# Lines: ")) |count| declared = try std.fmt.parseInt(usize, count, 10);
        if (line.len == 0 or line[0] == '#') continue;
        tests += 1;

        text.clearRetainingCapacity();
        expected.clearRetainingCapacity();
        var is_break = false;
        // The file marks a break and does not say which kind. LB4 and LB5 do:
        // a break is mandatory when a hard line break comes right before it.
        var is_after_hard_break = false;
        var tokens = std.mem.tokenizeAny(u8, line, " \t");
        while (tokens.next()) |token| {
            if (std.mem.eql(u8, token, "÷")) {
                is_break = true;
            } else if (std.mem.eql(u8, token, "×")) {
                is_break = false;
            } else {
                if (is_break) try expected.append(gpa, .{ .offset = @intCast(text.items.len), .mandatory = is_after_hard_break });
                const code_point = try std.fmt.parseInt(u21, token, 16);
                var encoded: [4]u8 = undefined;
                const len = try std.unicode.utf8Encode(code_point, &encoded);
                try text.appendSlice(gpa, encoded[0..len]);
                is_after_hard_break = hard_breaks.contains(lookup(code_point).class);
            }
        }
        // Every test ends in `÷`, which is LB3 at the end of text.
        // `opportunities` reports the end only after a hard line break.
        try std.testing.expect(is_break);
        if (is_after_hard_break) try expected.append(gpa, .{ .offset = @intCast(text.items.len), .mandatory = true });

        breaks.clearRetainingCapacity();
        _ = try appendByRules(gpa, text.items, &breaks);
        // The file says where a line may break and not how a break ranks.
        const is_equal = breaks.items.len == expected.items.len and for (breaks.items, expected.items) |found, wanted| {
            if (found.offset != wanted.offset or found.mandatory != wanted.mandatory) break false;
        } else true;
        if (!is_equal) {
            failures += 1;
            if (failures <= 20) std.debug.print("LineBreakTest.txt:{d}: {s}\n", .{ line_number, line });
        }
    }
    if (failures != 0) {
        std.debug.print("LineBreakTest.txt: {d} of {d} tests fail\n", .{ failures, tests });
        return error.TestUnexpectedResult;
    }
    // The file counts its own tests, so a truncated copy cannot pass.
    try std.testing.expectEqual(declared, tests);
}

/// The offsets of the places in `places` that the patterns gave, written
/// into `out`.
fn hyphenOffsets(places: []const Break, out: []u32) []u32 {
    var count: usize = 0;
    for (places) |place| {
        if (!place.is_hyphen) continue;
        out[count] = place.offset;
        count += 1;
    }
    return out[0..count];
}

test hyphenate {
    const gpa = std.testing.allocator;
    const american: hyphenation.Language = .of("en-US");
    if (american == .none) return error.SkipZigTest;
    var places: std.ArrayList(Break) = .empty;
    defer places.deinit(gpa);
    var buffer: [16]u32 = undefined;

    // "hy-phen-ation" and "ex-tra-or-di-nary": each word breaks at every
    // place the patterns give and at no other, and the places between the
    // words stay.
    const sentence = "A hyphenation is extraordinary.";
    _ = try opportunities(gpa, sentence, &places);
    const before = places.items.len;
    try std.testing.expect(try hyphenate(gpa, sentence, 0, sentence.len, american, .auto, &places, 0));
    try std.testing.expectEqualSlices(u32, &.{ 4, 8, 19, 22, 24, 26 }, hyphenOffsets(places.items, &buffer));
    try std.testing.expectEqual(before + 6, places.items.len);
    for (places.items[1..], places.items[0 .. places.items.len - 1]) |place, earlier| try std.testing.expect(place.offset > earlier.offset);

    // Only the stretch asked for breaks.
    places.clearRetainingCapacity();
    _ = try opportunities(gpa, sentence, &places);
    try std.testing.expect(try hyphenate(gpa, sentence, 14, sentence.len, american, .auto, &places, 0));
    try std.testing.expectEqualSlices(u32, &.{ 19, 22, 24, 26 }, hyphenOffsets(places.items, &buffer));

    // The limits of `hyphenate-limit-chars` reach the patterns.
    places.clearRetainingCapacity();
    _ = try opportunities(gpa, sentence, &places);
    try std.testing.expect(try hyphenate(gpa, sentence, 0, sentence.len, american, .{ .word = 13 }, &places, 0));
    try std.testing.expectEqualSlices(u32, &.{ 19, 22, 24, 26 }, hyphenOffsets(places.items, &buffer));

    // A text with nothing to break stays as it is.
    places.clearRetainingCapacity();
    _ = try opportunities(gpa, "an old cat", &places);
    try std.testing.expect(!try hyphenate(gpa, "an old cat", 0, 10, american, .auto, &places, 0));
    try std.testing.expectEqual(2, places.items.len);
}

test "a word with a soft hyphen or a hyphen breaks only there" {
    const gpa = std.testing.allocator;
    const american: hyphenation.Language = .of("en-US");
    if (american == .none) return error.SkipZigTest;
    var places: std.ArrayList(Break) = .empty;
    defer places.deinit(gpa);
    var buffer: [16]u32 = undefined;
    // "fragilistic" breaks as "frag-ilis-tic" alone, and nowhere with a
    // soft hyphen after it or before it, while the word after the space
    // breaks as ever.
    for ([_][]const u8{ "fragilistic\u{ad}expiali hyphenation", "expiali\u{2010}fragilistic hyphenation" }) |text| {
        places.clearRetainingCapacity();
        _ = try opportunities(gpa, text, &places);
        try std.testing.expect(try hyphenate(gpa, text, 0, @intCast(text.len), american, .auto, &places, 0));
        const word: u32 = @intCast(std.mem.find(u8, text, "hyphenation").?);
        try std.testing.expectEqualSlices(u32, &.{ word + 2, word + 6 }, hyphenOffsets(places.items, &buffer));
    }
}

test "a break by the patterns ranks before one that overflow-wrap makes" {
    const gpa = std.testing.allocator;
    const american: hyphenation.Language = .of("en-US");
    if (american == .none) return error.SkipZigTest;
    var places: std.ArrayList(Break) = .empty;
    defer places.deinit(gpa);
    _ = try opportunitiesUnder(gpa, "hyphenation", .{ .emergency = .anywhere }, &places);
    try std.testing.expectEqual(10, places.items.len);
    try std.testing.expect(try hyphenate(gpa, "hyphenation", 0, 11, american, .auto, &places, 0));
    try std.testing.expectEqual(10, places.items.len);
    for (places.items) |place| {
        const is_pattern = place.offset == 2 or place.offset == 6;
        try std.testing.expectEqual(is_pattern, place.is_hyphen);
        try std.testing.expectEqual(!is_pattern, place.is_emergency);
    }
}
