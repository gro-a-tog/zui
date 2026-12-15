//! The patterns that `hyphens: auto` breaks a word by, and what a text
//! holds of css-text-4's hyphenation: the language whose patterns break
//! its words, `hyphenate-limit-chars` (§6.3.2) and `hyphenate-character`
//! (§6.3.1).
//!
//! The patterns are those of the library hyphenz, for the languages the
//! build names with `-Dhyphenation` (`build/hyphenation.zig`). This is the
//! one file that imports it. A build that names no language has none of
//! the library: `Language.of` then finds no patterns for any tag, and
//! `hyphens: auto` breaks as `manual` does, which css-text-3 §5.4 lets a
//! user agent answer for a language it holds no resource for.
//!
//! Modelled on std/Thread.zig, which chooses its implementation where it
//! is compiled and gives every target one interface, and for `Language` on
//! `std.zig.Ast.Node.OptionalIndex` in std/zig/Ast.zig, an index with one
//! value that stands for none.

const std = @import("std");
const assert = std.lang.assert;
const options = @import("hyphenation_options");
const hyphenz = if (options.enabled) @import("hyphenz") else struct {};

/// Whether the build holds the patterns of any language.
pub const is_enabled = options.enabled;

/// A language whose patterns the build holds, or `none`.
pub const Language = enum(u8) {
    /// No patterns: a word breaks only where the text says it may.
    none = 0,
    _,

    comptime {
        if (is_enabled) assert(@typeInfo(hyphenz.Language).@"enum".field_names.len < std.math.maxInt(u8));
    }

    /// The language whose patterns hyphenate text in `language_tag`, a tag
    /// of BCP 47 in any case, as the attribute `lang` gives one: `en-GB`
    /// finds British English, `en` American, and `de-CH` German. A tag
    /// that the build holds no patterns for gives `none`.
    pub fn of(language_tag: []const u8) Language {
        if (!is_enabled) return .none;
        const found = hyphenz.lookup(language_tag) orelse return .none;
        return @fromBackingInt(@as(u8, @intCast(@backingInt(found))) + 1);
    }

    /// The tag the patterns are filed under, such as `en-us`, or nothing
    /// for `none`.
    pub fn tag(language: Language) []const u8 {
        if (!is_enabled or language == .none) return "";
        return hyphenz.tag(language.unwrap());
    }

    /// Asserts that it is a language.
    fn unwrap(language: Language) hyphenz.Language {
        assert(language != .none);
        return @fromBackingInt(@intCast(@backingInt(language) - 1));
    }
};

/// css-text-4's `hyphenate-limit-chars`: the fewest letters of a word that
/// breaks, and of what a break leaves before and after it. A 0 is `auto`,
/// which takes what the language's patterns were made for.
pub const Limits = extern struct {
    word: u8 = 0,
    before: u8 = 0,
    after: u8 = 0,

    pub const auto: Limits = .{};

    /// The largest number a limit holds. A larger one hyphenates no word
    /// that a line could hold either.
    pub const max = std.math.maxInt(u8);
};

/// css-text-4's `hyphenate-character`: the string a line shows at its end
/// where a word breaks, or `auto` for the hyphen of the text's font.
///
/// Holds a few bytes in place, as `std.Io.net.Interface.Name` in
/// std/Io/net.zig holds its bytes, so that a spacing keeps it with no
/// allocation and the table of spacings keys it by its bytes.
pub const Character = extern struct {
    /// `auto_len` for `auto`.
    len: u8 = auto_len,
    /// The bytes past `len` are 0, so that equal strings are equal bytes.
    bytes: [max_len]u8 = @splat(0),

    pub const auto: Character = .{};

    /// The most bytes it holds, which is three characters of most scripts
    /// and as many glyphs as a line's mark has.
    pub const max_len = 11;
    const auto_len = std.math.maxInt(u8);

    /// The character that shows `string`, which may be empty and then
    /// shows nothing. A string longer than `max_len` keeps the whole code
    /// points that fit.
    pub fn of(string: []const u8) Character {
        var end: usize = @min(string.len, max_len);
        // Not in the middle of a code point.
        while (end < string.len and end > 0 and (string[end] & 0xc0) == 0x80) end -= 1;
        var result: Character = .{ .len = @intCast(end) };
        @memcpy(result.bytes[0..end], string[0..end]);
        return result;
    }

    pub fn isAuto(character: Character) bool {
        return character.len == auto_len;
    }

    /// The string, or null for `auto`.
    pub fn slice(character: *const Character) ?[]const u8 {
        if (character.isAuto()) return null;
        return character.bytes[0..character.len];
    }
};

/// What a text holds of hyphenation, beside the `hyphens` of its wrapping.
/// Bytes with no padding, so that the table of spacings keys it as it is.
pub const Hyphenation = extern struct {
    /// The language whose patterns break the text's words under `hyphens:
    /// auto`, as the `lang` around it names it.
    language: Language = .none,
    limits: Limits = .auto,
    character: Character = .auto,

    pub const none: Hyphenation = .{};

    pub fn isNone(hyphenation: Hyphenation) bool {
        return std.meta.eql(hyphenation, none);
    }
};

/// Iterates over the places where a word may break, each the byte offset
/// of the letter a break stands before, in rising order.
pub const Iterator = struct {
    /// The library's iterator, which a build with no language has none of.
    places: if (is_enabled) hyphenz.Table.Iterator else void,

    pub fn next(iterator: *Iterator) ?usize {
        if (!is_enabled) return null;
        return iterator.places.next();
    }
};

/// Returns an iterator over the places where the patterns of `language`
/// break `word`, under `limits`. A character that is no letter ends a run
/// of letters, and each run breaks as a word of its own, so `word` may
/// hold the punctuation around a word. Asserts that `language` is one.
pub fn breaks(language: Language, word: []const u8, limits: Limits) Iterator {
    if (!is_enabled) unreachable;
    return .{ .places = hyphenz.table(language.unwrap()).hyphenate(word, .{
        .min_letters = limits.word,
        .min_before = if (limits.before == 0) null else limits.before,
        .min_after = if (limits.after == 0) null else limits.after,
    }) };
}

const testing = std.testing;

test {
    _ = @import("hyphenation_examples.zig");
}

test Language {
    try testing.expectEqual(Language.none, Language.of(""));
    try testing.expectEqual(Language.none, Language.of("zxx"));
    try testing.expectEqualStrings("", Language.tag(.none));
    if (!is_enabled) {
        try testing.expectEqual(Language.none, Language.of("en"));
        return;
    }
    const english: Language = .of("en");
    if (english == .none) return error.SkipZigTest;
    // A tag in any case, with a region the patterns are not filed under,
    // finds the language's patterns.
    try testing.expectEqual(english, Language.of("EN"));
    try testing.expectStringStartsWith(english.tag(), "en-");
    try testing.expectEqual(Language.of("en-gb"), Language.of("en-GB"));
}

test breaks {
    if (!is_enabled) return error.SkipZigTest;
    const american: Language = .of("en-US");
    if (american == .none) return error.SkipZigTest;
    var found: [8]usize = undefined;
    try testing.expectEqualSlices(usize, &.{ 2, 6 }, collect(american, "hyphenation", .auto, &found));
    // The punctuation around a word is no letter of it.
    try testing.expectEqualSlices(usize, &.{ 3, 7 }, collect(american, "(hyphenation),", .auto, &found));
    // A word shorter than the first limit breaks nowhere, and the other
    // two keep a break that far from the word's ends.
    try testing.expectEqualSlices(usize, &.{}, collect(american, "hyphenation", .{ .word = 12 }, &found));
    try testing.expectEqualSlices(usize, &.{6}, collect(american, "hyphenation", .{ .before = 3 }, &found));
    try testing.expectEqualSlices(usize, &.{2}, collect(american, "hyphenation", .{ .after = 6 }, &found));
    const british: Language = .of("en-GB");
    if (british == .none or british == american) return error.SkipZigTest;
    try testing.expectEqualSlices(usize, &.{5}, collect(american, "democracy", .auto, &found));
    try testing.expectEqualSlices(usize, &.{4}, collect(british, "democracy", .auto, &found));
}

fn collect(language: Language, word: []const u8, limits: Limits, out: []usize) []usize {
    var it = breaks(language, word, limits);
    var count: usize = 0;
    while (it.next()) |offset| : (count += 1) out[count] = offset;
    return out[0..count];
}

test Character {
    try testing.expect(Character.auto.isAuto());
    try testing.expectEqual(null, Character.auto.slice());
    const empty: Character = .of("");
    try testing.expect(!empty.isAuto());
    try testing.expectEqualStrings("", empty.slice().?);
    try testing.expectEqualStrings("\u{2022}", Character.of("\u{2022}").slice().?);
    // Four characters of three bytes are twelve, and three of them fit.
    try testing.expectEqualStrings("\u{2022}\u{2022}\u{2022}", Character.of("\u{2022}\u{2022}\u{2022}\u{2022}").slice().?);
    try testing.expectEqual(Character.of("="), Character.of("="));
    try testing.expectEqual(16, @sizeOf(Hyphenation));
}
