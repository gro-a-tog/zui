//! The text that CSS's `text-transform` shows (css-text-3 §2.1), by Unicode's
//! full case mappings, which may change its length, and full-width forms.
//! `mapOffset` and `sourceOffset` carry a caret's offsets between the declared
//! and the shown text. uucode keeps one conditional mapping a code point, the
//! last in SpecialCasing.txt, so Turkic wins where it and Lithuanian both map.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const style = @import("../style.zig");
const utf8 = @import("../edit/utf8.zig");
const forms = @import("transform/forms.zig");
const greek = @import("transform/greek.zig");
const Transform = style.text_spacing.Transform;
const Language = style.text_spacing.Language;
const Condition: type = uucode.types.SpecialCasingCondition;

/// The most code points one code point maps to.
const max_mapped = 3;

/// What one code point of the source maps to.
pub const Mapped = struct {
    /// Where the code point starts in the source, and its bytes there.
    start: usize,
    len: usize,
    /// The code points it shows as, of which there may be none, as a dot
    /// above that a Turkic lowercase I takes in.
    code_points: [max_mapped]u21 = undefined,
    count: u8 = 0,

    pub fn slice(mapped: *const Mapped) []const u21 {
        return mapped.code_points[0..mapped.count];
    }

    /// How many bytes it takes in UTF-8.
    pub fn encodedLen(mapped: *const Mapped) usize {
        var len: usize = 0;
        for (mapped.slice()) |code_point| len += std.unicode.utf8CodepointSequenceLength(code_point) catch 3;
        return len;
    }
};

/// Walks a text code point by code point, and gives what each shows as.
pub const Iterator = struct {
    bytes: []const u8,
    transform: Transform,
    index: usize = 0,
    /// Whether the last code point was inside a word, which a capitalized
    /// letter starts.
    is_in_word: bool = false,
    /// Whether the last letter was the i of a Dutch word that starts with
    /// "ij", whose j it capitalizes too.
    is_after_dutch_i: bool = false,
    greek: greek.State = .{},

    pub fn init(bytes: []const u8, transform: Transform) Iterator {
        return .{ .bytes = bytes, .transform = transform };
    }

    /// `init` for a text that stands right after `before` in its paragraph, as
    /// that shows, whose word may go on into it (css-text-3 §2.1).
    pub fn initAfter(before: []const u8, bytes: []const u8, transform: Transform) Iterator {
        return .{
            .bytes = bytes,
            .transform = transform,
            .is_in_word = transform.case == .capitalize and endsInWord(before),
            .greek = .{ .is_after_cased = transform.language == .greek and endsInWord(before) },
        };
    }

    /// Returns what the next code point shows as, or null at the end of
    /// the text.
    pub fn next(it: *Iterator) ?Mapped {
        if (it.index >= it.bytes.len) return null;
        const decoded = utf8.decodeFirst(it.bytes[it.index..]);
        var mapped: Mapped = .{ .start = it.index, .len = decoded.len };
        const code_point = decoded.value;
        const case: Case = switch (it.transform.case) {
            .none => .none,
            .uppercase => .upper,
            .lowercase => .lower,
            .capitalize => if ((!it.is_in_word and isLetter(code_point)) or it.is_after_dutch_i) .title else .none,
        };
        const context: Context = .{ .bytes = it.bytes, .start = it.index, .end = it.index + decoded.len, .language = it.transform.language };
        it.is_after_dutch_i = case == .title and context.language == .dutch and !it.is_in_word and
            (code_point | 0x20) == 'i' and if (context.after()) |c| (c | 0x20) == 'j' else false;
        if (case == .none) {
            mapped.code_points[0] = code_point;
            mapped.count = 1;
        } else if (case == .upper and context.language == .greek) {
            const shown = greek.capital(it.bytes, it.index, &it.greek, &mapped.code_points) orelse mapCase(code_point, case, context, &mapped.code_points);
            mapped.count = @intCast(shown.len);
        } else {
            const shown = mapCase(code_point, case, context, &mapped.code_points);
            mapped.count = @intCast(shown.len);
        }
        // The full-size kana comes first, since a half-width small one has a
        // full-width form of its own.
        if (it.transform.full_size_kana) {
            for (mapped.code_points[0..mapped.count]) |*shown| shown.* = forms.fullSizeKana(shown.*);
        }
        if (it.transform.full_width) {
            for (mapped.code_points[0..mapped.count]) |*shown| shown.* = fullWidth(shown.*);
        }
        // Only a text of one character is a variable of a formula.
        if (it.transform.math_auto and decoded.len == it.bytes.len) mapped.code_points[0] = forms.mathItalic(mapped.code_points[0]);
        it.is_in_word = continuesWord(code_point, context.after(), it.is_in_word);
        it.index += decoded.len;
        return mapped;
    }
};

/// Appends to `out` the text `bytes` shows with `transform`.
pub fn append(gpa: Allocator, out: *std.ArrayList(u8), bytes: []const u8, transform: Transform) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, bytes.len);
    var it: Iterator = .init(bytes, transform);
    while (it.next()) |mapped| try appendMapped(gpa, out, &mapped);
}

/// `append` for a text that stands right after the first `before` bytes of
/// `out` in its paragraph, as `Iterator.initAfter` reads them.
pub fn appendAfter(gpa: Allocator, out: *std.ArrayList(u8), before: usize, bytes: []const u8, transform: Transform) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, bytes.len);
    var it: Iterator = .initAfter(out.items[0..before], bytes, transform);
    while (it.next()) |mapped| try appendMapped(gpa, out, &mapped);
}

/// Appends to `out` what one code point maps to, as `Iterator.next` gave
/// it.
pub fn appendMapped(gpa: Allocator, out: *std.ArrayList(u8), mapped: *const Mapped) Allocator.Error!void {
    for (mapped.slice()) |code_point| {
        var encoded: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(code_point, &encoded) catch blk: {
            encoded[0..3].* = "\u{fffd}".*;
            break :blk 3;
        };
        try out.appendSlice(gpa, encoded[0..len]);
    }
}

/// The offset in the text `bytes` shows with `transform` of byte `offset`
/// of `bytes`, which starts a code point or is its end.
pub fn mapOffset(bytes: []const u8, transform: Transform, offset: usize) usize {
    var shown: usize = 0;
    var it: Iterator = .init(bytes, transform);
    while (it.next()) |mapped| {
        if (mapped.start >= offset) break;
        shown += mapped.encodedLen();
    }
    return shown;
}

/// The offset in `bytes` of the code point whose transformed text holds
/// byte `shown` of the text `bytes` shows with `transform`, or the length
/// of `bytes` past its end. An offset inside what one code point maps to,
/// as the second S of the SS of ß, is the start of that code point.
pub fn sourceOffset(bytes: []const u8, transform: Transform, shown: usize) usize {
    var at: usize = 0;
    var it: Iterator = .init(bytes, transform);
    while (it.next()) |mapped| {
        const len = mapped.encodedLen();
        if (shown < at + len or (len == 0 and shown == at)) return mapped.start;
        at += len;
    }
    return bytes.len;
}

const Case = enum { none, upper, lower, title };

/// Where a code point stands in its text, which a conditional mapping
/// reads.
const Context = struct {
    bytes: []const u8,
    start: usize,
    end: usize,
    language: Language,

    fn before(context: Context) ?u21 {
        if (context.start == 0) return null;
        return utf8.decodeLast(context.bytes[0..context.start]).value;
    }

    fn after(context: Context) ?u21 {
        if (context.end >= context.bytes.len) return null;
        return utf8.decodeFirst(context.bytes[context.end..]).value;
    }

    /// Whether every condition of SpecialCasing.txt in `conditions` holds
    /// here.
    fn holds(context: Context, conditions: []const Condition) bool {
        for (conditions) |condition| {
            const is_met = switch (condition) {
                .none => true,
                .tr, .az => context.language == .turkic,
                .lt => context.language == .lithuanian,
                .final_sigma => context.isFinal(),
                .after_soft_dotted => if (context.before()) |c| isSoftDotted(c) else false,
                .more_above => if (context.after()) |c| isAbove(c) else false,
                .after_i => context.before() == 'I',
                .not_before_dot => context.after() != 0x307,
            };
            if (!is_met) return false;
        }
        return true;
    }

    /// Whether a cased letter comes before, and none after, with what
    /// case ignores passed over: the Final_Sigma condition of Unicode
    /// §3.13.
    fn isFinal(context: Context) bool {
        var back = context.start;
        const has_cased_before = while (back > 0) {
            const decoded = utf8.decodeLast(context.bytes[0..back]);
            back -= decoded.len;
            if (uucode.get(.is_case_ignorable, decoded.value)) continue;
            break uucode.get(.is_cased, decoded.value);
        } else false;
        if (!has_cased_before) return false;
        var ahead = context.end;
        while (ahead < context.bytes.len) {
            const decoded = utf8.decodeFirst(context.bytes[ahead..]);
            ahead += decoded.len;
            if (uucode.get(.is_case_ignorable, decoded.value)) continue;
            return !uucode.get(.is_cased, decoded.value);
        }
        return true;
    }
};

/// What `code_point` shows as in `case`, written into `out`.
fn mapCase(code_point: u21, case: Case, context: Context, out: *[max_mapped]u21) []const u21 {
    if (context.language == .lithuanian) {
        // SpecialCasing.txt keeps the dot of a small i and j under an accent,
        // and drops it from their capitals.
        const has_dot = context.after() != null and isAbove(context.after().?);
        if (case == .lower and code_point == 'I' and has_dot) {
            out[0..2].* = .{ 'i', 0x307 };
            return out[0..2];
        }
        if (case != .lower and code_point == 0x307) if (context.before()) |before| {
            if (isSoftDotted(before)) return out[0..0];
        };
    }
    const conditions = uucode.get(.special_casing_condition, code_point);
    var buffer: [1]u21 = undefined;
    const found: []const u21 = if (conditions.len != 0 and context.holds(conditions)) switch (case) {
        .none => unreachable,
        .upper => uucode.get(.special_uppercase_mapping_conditional, code_point).with(&buffer, code_point),
        .lower => uucode.get(.special_lowercase_mapping_conditional, code_point).with(&buffer, code_point),
        .title => uucode.get(.special_titlecase_mapping_conditional, code_point).with(&buffer, code_point),
    } else switch (case) {
        .none => unreachable,
        .upper => uucode.get(.uppercase_mapping, code_point).with(&buffer, code_point),
        .lower => found: {
            // `lowercase_mapping` leaves out the row without a condition of
            // a code point that has one with a condition too, as U+0130 has.
            if (conditions.len != 0) {
                const special = uucode.get(.special_lowercase_mapping, code_point).with(&buffer, code_point);
                if (special.len != 0) break :found special;
            }
            break :found uucode.get(.lowercase_mapping, code_point).with(&buffer, code_point);
        },
        .title => uucode.get(.titlecase_mapping, code_point).with(&buffer, code_point),
    };
    const len = @min(found.len, max_mapped);
    @memcpy(out[0..len], found[0..len]);
    return out[0..len];
}

/// The full-width form of `code_point`, or itself when it has none: the
/// forms that Unicode decomposes to ASCII, the Latin-1 signs, the won sign and
/// the white parentheses with `<wide>`, what it decomposes half-width forms to
/// with `<narrow>`, and the ideographic space for a space.
fn fullWidth(code_point: u21) u21 {
    return switch (code_point) {
        ' ' => 0x3000,
        0x21...0x7e => code_point + (0xff01 - 0x21),
        0xa2 => 0xffe0,
        0xa3 => 0xffe1,
        0xac => 0xffe2,
        0xaf => 0xffe3,
        0xa6 => 0xffe4,
        0xa5 => 0xffe5,
        0x20a9 => 0xffe6,
        0x2985 => 0xff5f,
        0x2986 => 0xff60,
        0xff61...0xff9f => half_width_katakana[code_point - 0xff61],
        0xffa0 => 0x3164,
        0xffa1...0xffbe => code_point - 0xffa1 + 0x3131,
        0xffc2...0xffc7 => code_point - 0xffc2 + 0x314f,
        0xffca...0xffcf => code_point - 0xffca + 0x3155,
        0xffd2...0xffd7 => code_point - 0xffd2 + 0x315b,
        0xffda...0xffdc => code_point - 0xffda + 0x3161,
        0xffe8 => 0x2502,
        0xffe9...0xffec => code_point - 0xffe9 + 0x2190,
        0xffed => 0x25a0,
        0xffee => 0x25cb,
        else => code_point,
    };
}

/// What each code point from U+FF61 to U+FF9F, the half-width katakana with
/// their punctuation and marks, decomposes to.
const half_width_katakana = blk: {
    const shown = "。「」、・ヲァィゥェォャュョッーアイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワン\u{3099}\u{309a}";
    var table: [0xffa0 - 0xff61]u21 = undefined;
    for (&table, 0..) |*to, i| to.* = std.unicode.utf8Decode3(shown[i * 3 ..][0..3].*) catch unreachable;
    break :blk table;
};

/// Whether `code_point` is a typographic letter unit of css-text-3 §1.3: a
/// letter or a number.
fn isLetter(code_point: u21) bool {
    return switch (uucode.get(.general_category, code_point)) {
        .letter_uppercase, .letter_lowercase, .letter_titlecase, .letter_modifier, .letter_other => true,
        .number_decimal_digit, .number_letter, .number_other => true,
        else => false,
    };
}

/// Whether a word goes on past `code_point`, which stands before `after`,
/// after code points that left it inside one when `was_in_word`: a letter, a
/// digit or a mark goes on with one, an apostrophe inside one keeps it, as in
/// "don't", so does what UAX #29 lets stand between two letters, as the dot of
/// "cancel·lar", and every other character ends it, as a space and a hyphen do.
fn continuesWord(code_point: u21, after: ?u21, was_in_word: bool) bool {
    return switch (uucode.get(.general_category, code_point)) {
        .letter_uppercase, .letter_lowercase, .letter_titlecase, .letter_modifier, .letter_other => true,
        .number_decimal_digit, .number_letter, .number_other => true,
        .mark_nonspacing, .mark_spacing_combining, .mark_enclosing => was_in_word,
        else => was_in_word and switch (code_point) {
            '\'', 0x2019 => true,
            '.', ':', 0xb7, 0x5f4, 0x2018, 0x2024, 0x2027, 0xfe13, 0xfe52, 0xfe55, 0xff07, 0xff0e, 0xff1a => after != null and isLetter(after.?),
            else => false,
        },
    };
}

/// Whether `bytes` ends inside a word, which a letter after it goes on with.
fn endsInWord(bytes: []const u8) bool {
    var end = bytes.len;
    while (end > 0) {
        const decoded = utf8.decodeLast(bytes[0..end]);
        if (isLetter(decoded.value)) return true;
        if (!continuesWord(decoded.value, 'a', true)) return false;
        end -= decoded.len;
    }
    return false;
}

/// Whether `code_point` is Soft_Dotted, of the letters Lithuanian keeps a
/// dot above on: the Latin i and j and their kin with an ogonek or a
/// stroke, and the Cyrillic і and ј.
fn isSoftDotted(code_point: u21) bool {
    return switch (code_point) {
        'i', 'j', 0x12f, 0x249, 0x268, 0x456, 0x458, 0x1e2d, 0x1ecb => true,
        else => false,
    };
}

/// Whether `code_point` is a combining mark above, of canonical combining
/// class 230, as the More_Above condition reads it: the marks above of the
/// Combining Diacritical Marks block.
fn isAbove(code_point: u21) bool {
    return switch (code_point) {
        0x300...0x314, 0x33d...0x344, 0x346, 0x34a...0x34c, 0x350...0x352, 0x357, 0x35b, 0x363...0x36f => true,
        else => false,
    };
}

const testing = std.testing;

fn expectTransformed(expected: []const u8, bytes: []const u8, transform: Transform) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try append(testing.allocator, &out, bytes, transform);
    try testing.expectEqualStrings(expected, out.items);
}

test append {
    try expectTransformed("STRASSE", "straße", .{ .case = .uppercase });
    try expectTransformed("hello world", "HeLLo World", .{ .case = .lowercase });
    try expectTransformed("Hello World-Wide Don't (Go) 3rd", "hello world-wide don't (go) 3rd", .{ .case = .capitalize });
    try expectTransformed("ＡＢ　１２", "AB 12", .{ .full_width = true });
    try expectTransformed("ＡＢ", "ab", .{ .case = .uppercase, .full_width = true });
    try expectTransformed("。カ\u{3099}ㄱ→", "｡ｶﾞﾡ￫", .{ .full_width = true });
    try expectTransformed("\u{ff5f}ａ\u{ff60}", "\u{2985}a\u{2986}", .{ .full_width = true });
}

test "a word goes on across the texts of a paragraph and the dot between its letters" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try out.appendSlice(testing.allocator, "P");
    try appendAfter(testing.allocator, &out, 1, "ass it", .{ .case = .capitalize });
    try testing.expectEqualStrings("Pass It", out.items);
    try expectTransformed("Cancel·lar Example.com. A", "cancel·lar example.com. a", .{ .case = .capitalize });
    // A number that has a capital takes it, as a letter does.
    try expectTransformed("Ⅰⅰ", "ⅰⅰ", .{ .case = .capitalize });
}

test "Dutch, Greek and Lithuanian have rules of their own" {
    try expectTransformed("IJsland Mijn", "ijsland mijn", .{ .case = .capitalize, .language = .dutch });
    try expectTransformed("ΕΥΦΥΪΑ Ή", "ευφυΐα ή", .{ .case = .uppercase, .language = .greek });
    try expectTransformed("i\u{307}\u{300} i", "I\u{300} I", .{ .case = .lowercase, .language = .lithuanian });
    try expectTransformed("I\u{300}", "i\u{307}\u{300}", .{ .case = .uppercase, .language = .lithuanian });
}

test "small kana show full-size, and a lone letter of a formula in italics" {
    try expectTransformed("アア", "ァｧ", .{ .full_size_kana = true, .full_width = true });
    try expectTransformed("\u{1d465}", "x", .{ .math_auto = true });
    try expectTransformed("xy", "xy", .{ .math_auto = true });
}

test "a capital dotted I keeps its dot in lowercase outside Turkic text" {
    try expectTransformed("i\u{307}i", "İI", .{ .case = .lowercase });
    try expectTransformed("ii", "İİ", .{ .case = .lowercase, .language = .turkic });
    try expectTransformed("İ", "İ", .{ .case = .uppercase });
    try testing.expectEqual(3, mapOffset("İx", .{ .case = .lowercase }, 2));
}

test "a final sigma lowercases to the final form" {
    try expectTransformed("σοφος οδος", "ΣΟΦΟΣ ΟΔΟΣ", .{ .case = .lowercase });
}

test "a Turkic text maps the dotted and the dotless i" {
    try expectTransformed("İSTANBUL", "istanbul", .{ .case = .uppercase, .language = .turkic });
    try expectTransformed("ISTANBUL", "istanbul", .{ .case = .uppercase });
    try expectTransformed("ıi", "Iİ", .{ .case = .lowercase, .language = .turkic });
    try expectTransformed("i", "I\u{307}", .{ .case = .lowercase, .language = .turkic });
}

test "offsets carry between the text and what it shows" {
    const upper: Transform = .{ .case = .uppercase };
    // "aßb" shows as "ASSB".
    try testing.expectEqual(1, mapOffset("aßb", upper, 1));
    try testing.expectEqual(3, mapOffset("aßb", upper, 3));
    try testing.expectEqual(4, mapOffset("aßb", upper, 4));
    try testing.expectEqual(1, sourceOffset("aßb", upper, 1));
    try testing.expectEqual(1, sourceOffset("aßb", upper, 2));
    try testing.expectEqual(3, sourceOffset("aßb", upper, 3));
    try testing.expectEqual(4, sourceOffset("aßb", upper, 4));
}
