//! Which segment breaks a text whose spaces collapse shows as nothing, where
//! it shows another as a space (css-text-4 §4.3.3).

const std = @import("std");
const uucode = @import("uucode");
const utf8 = @import("../edit/utf8.zig");
const Language = @import("../text.zig").Language;

/// Whether the segment break between `before` and `after` goes: beside a
/// zero-width space, between two wide characters neither of which is Hangul,
/// and in Chinese or Japanese writing beside wide punctuation and between a
/// wide character and a mark that is wide in some fonts. The specification
/// leaves the rule to the implementation, and this is Firefox's but for the
/// last, which the specification suggests.
pub fn isRemoved(before: []const u8, after: []const u8, language: Language) bool {
    const left = lastOf(before) orelse return false;
    const right = firstOf(after) orelse return false;
    if (left == .joint or right == .joint) return true;
    if (left.isWide() and right.isWide()) return true;
    if ((left == .other and right != .punctuation) or (right == .other and left != .punctuation)) return false;
    if (left == .ambiguous and right == .ambiguous) return false;
    const writing = language.writing() orelse return false;
    return writing != .korean;
}

const Kind = enum {
    other,
    wide,
    /// A wide punctuation mark, or the ideographic space.
    punctuation,
    /// A punctuation mark or a symbol that is wide only among wide characters,
    /// such as a curved quotation mark, but no currency symbol.
    ambiguous,
    /// The zero-width space.
    joint,

    fn isWide(kind: Kind) bool {
        return kind == .wide or kind == .punctuation;
    }
};

fn lastOf(bytes: []const u8) ?Kind {
    var rest = bytes;
    while (rest.len > 0) {
        const char = utf8.decodeLast(rest);
        if (!isIgnored(char.value)) return kindOf(char.value);
        rest.len -= char.len;
    }
    return null;
}

fn firstOf(bytes: []const u8) ?Kind {
    var rest = bytes;
    while (rest.len > 0) {
        const char = utf8.decodeFirst(rest);
        if (!isIgnored(char.value)) return kindOf(char.value);
        rest = rest[char.len..];
    }
    return null;
}

/// Whether `char` shows nothing of its own beside the character it stands by.
fn isIgnored(char: u21) bool {
    if (char == zero_width_space) return false;
    return switch (uucode.get(.general_category, char)) {
        .other_format, .mark_nonspacing => true,
        else => false,
    };
}

fn kindOf(char: u21) Kind {
    if (char == zero_width_space) return .joint;
    switch (uucode.get(.east_asian_width, char)) {
        .fullwidth, .halfwidth, .wide => {},
        .ambiguous => return switch (uucode.get(.general_category, char)) {
            .punctuation_connector, .punctuation_dash, .punctuation_open, .punctuation_close, .punctuation_initial_quote, .punctuation_final_quote, .punctuation_other, .symbol_math, .symbol_modifier, .symbol_other => .ambiguous,
            else => .other,
        },
        else => return .other,
    }
    if (isHangul(char) or uucode.get(.is_emoji_presentation, char)) return .other;
    return switch (uucode.get(.general_category, char)) {
        .symbol_currency => .other,
        .punctuation_connector, .punctuation_dash, .punctuation_open, .punctuation_close, .punctuation_initial_quote, .punctuation_final_quote, .punctuation_other, .symbol_math, .separator_space => .punctuation,
        else => .wide,
    };
}

fn isHangul(char: u21) bool {
    return switch (char) {
        0x1100...0x11ff, 0x302e...0x302f, 0x3131...0x318e, 0x3200...0x321e, 0x3260...0x327e, 0xa960...0xa97c, 0xac00...0xd7fb, 0xffa0...0xffdc => true,
        else => false,
    };
}

const zero_width_space = 0x200b;

test isRemoved {
    const Case = struct { []const u8, []const u8, []const u8, bool };
    for ([_]Case{
        .{ "中", "文", "", true },
        .{ "ﾃｽﾄ", "Ｆ", "", true },
        .{ "a", "文", "", false },
        .{ "中", "b", "ja", false },
        // A Hangul syllable keeps the space of its writing.
        .{ "中", "언", "", false },
        .{ "\u{200b}", "언", "", true },
        .{ "a", "\u{200b}b", "", true },
        .{ "Edge", "・", "ja", true },
        .{ "Edge", "・", "", false },
        .{ "Edge", "・", "ko", false },
        .{ "！\u{3000}", "English", "ja", true },
        .{ "\u{201c}", "ア", "ain-Kana", true },
        .{ "\u{201c}", "ア", "", false },
        .{ "\u{201c}", "a", "ja", false },
        .{ "\u{201d}", "\u{201c}", "ja", false },
        .{ "\u{201d}", "、", "ja", true },
        .{ "Edge", "・", "ja-Latn", false },
        // An amount stands apart from the text around it.
        .{ "価格は", "₩1500", "ja", false },
        .{ "価格は", "€1.00", "ja", false },
        .{ "葛\u{ad}", "\u{200e}葛", "", true },
        .{ "\u{793e}\u{fe00}", "\u{798f}", "", true },
        .{ "", "文", "", false },
    }) |case| try std.testing.expectEqual(case[3], isRemoved(case[0], case[1], .of(case[2])));
}
