//! Greek capitals as css-text-3 §2.1.2 asks for them in a text of the language
//! `el`: with no accent, with a dialytika where an accent that went told two
//! vowels apart, and with the tonos of the word "ή", which means "or".

const std = @import("std");
const uucode = @import("uucode");
const utf8 = @import("../../edit/utf8.zig");

/// What the letters before one leave for it.
pub const State = struct {
    /// Whether a cased letter came before, with nothing but what case ignores
    /// between.
    is_after_cased: bool = false,
    /// Whether the letter before is a vowel whose accent went and that has no
    /// dialytika.
    is_after_accent: bool = false,
};

/// The most code points a letter shows as.
pub const max_mapped = 3;

/// A Greek letter with what its marks say.
const Letter = struct {
    capital: u21,
    has_accent: bool = false,
    has_dialytika: bool = false,
    /// Whether it has an iota below, which a capital writes beside it.
    has_iota: bool = false,

    fn isVowel(letter: Letter) bool {
        return switch (letter.capital) {
            'Α', 'Ε', 'Η', 'Ι', 'Ο', 'Υ', 'Ω' => true,
            else => false,
        };
    }
};

/// The capital of the code point at byte `start` of `bytes`, written into
/// `out`, or null for one that is neither a Greek letter nor a mark on one. A
/// mark shows as nothing, since its letter took it in. Leaves in `state` what
/// the next code point reads.
pub fn capital(bytes: []const u8, start: usize, state: *State, out: *[max_mapped]u21) ?[]const u21 {
    const decoded = utf8.decodeFirst(bytes[start..]);
    const before = state.*;
    const is_ignorable = uucode.get(.is_case_ignorable, decoded.value);
    state.* = .{ .is_after_cased = if (is_ignorable) before.is_after_cased else uucode.get(.is_cased, decoded.value) };
    if (isMark(decoded.value)) {
        state.is_after_accent = before.is_after_accent;
        return if (hasLetterBefore(bytes, start)) out[0..0] else null;
    }
    var letter = letterOf(decoded.value) orelse return null;
    var end = start + decoded.len;
    while (end < bytes.len) {
        const mark = utf8.decodeFirst(bytes[end..]);
        if (!isMark(mark.value)) break;
        switch (mark.value) {
            0x300, 0x301, 0x303, 0x342 => letter.has_accent = true,
            0x308 => letter.has_dialytika = true,
            0x344 => {
                letter.has_accent = true;
                letter.has_dialytika = true;
            },
            0x345 => letter.has_iota = true,
            else => {},
        }
        end += mark.len;
    }
    const is_second_vowel = letter.capital == 'Ι' or letter.capital == 'Υ';
    if (before.is_after_accent and is_second_vowel) letter.has_dialytika = true;
    state.is_after_accent = letter.isVowel() and letter.has_accent and !letter.has_dialytika;
    var len: usize = 1;
    out[0] = letter.capital;
    if (letter.capital == 'Η' and letter.has_accent and !letter.has_iota and !before.is_after_cased and !isBeforeCased(bytes[end..])) {
        out[0] = 'Ή';
    } else if (letter.has_dialytika) {
        switch (letter.capital) {
            'Ι' => out[0] = 'Ϊ',
            'Υ' => out[0] = 'Ϋ',
            else => {
                out[len] = 0x308;
                len += 1;
            },
        }
    }
    if (letter.has_iota) {
        out[len] = 'Ι';
        len += 1;
    }
    return out[0..len];
}

/// Whether a cased letter comes first in `bytes`, past what case ignores.
fn isBeforeCased(bytes: []const u8) bool {
    var at: usize = 0;
    while (at < bytes.len) {
        const decoded = utf8.decodeFirst(bytes[at..]);
        at += decoded.len;
        if (uucode.get(.is_case_ignorable, decoded.value)) continue;
        return uucode.get(.is_cased, decoded.value);
    }
    return false;
}

/// Whether the mark at byte `start` of `bytes` stands on a Greek letter.
fn hasLetterBefore(bytes: []const u8, start: usize) bool {
    var at = start;
    while (at > 0) {
        const decoded = utf8.decodeLast(bytes[0..at]);
        if (!isMark(decoded.value)) return letterOf(decoded.value) != null;
        at -= decoded.len;
    }
    return false;
}

/// Whether `code_point` is a combining mark that Greek writes on a letter.
fn isMark(code_point: u21) bool {
    return switch (code_point) {
        0x300, 0x301, 0x303, 0x304, 0x306, 0x308, 0x313, 0x314, 0x342...0x345 => true,
        else => false,
    };
}

fn letterOf(code_point: u21) ?Letter {
    return switch (code_point) {
        0x391, 0x3b1, 0x1f00...0x1f01, 0x1f08...0x1f09, 0x1fb0...0x1fb1, 0x1fb8...0x1fb9 => .{ .capital = 'Α' },
        0x1f80...0x1f81, 0x1f88...0x1f89, 0x1fb3, 0x1fbc => .{ .capital = 'Α', .has_iota = true },
        0x386, 0x3ac, 0x1f02...0x1f07, 0x1f0a...0x1f0f, 0x1f70...0x1f71, 0x1fb6, 0x1fba...0x1fbb => .{ .capital = 'Α', .has_accent = true },
        0x1f82...0x1f87, 0x1f8a...0x1f8f, 0x1fb2, 0x1fb4, 0x1fb7 => .{ .capital = 'Α', .has_accent = true, .has_iota = true },
        0x392, 0x3b2, 0x3d0 => .{ .capital = 'Β' },
        0x393, 0x3b3 => .{ .capital = 'Γ' },
        0x394, 0x3b4 => .{ .capital = 'Δ' },
        0x395, 0x3b5, 0x3f5, 0x1f10...0x1f11, 0x1f18...0x1f19 => .{ .capital = 'Ε' },
        0x388, 0x3ad, 0x1f12...0x1f15, 0x1f1a...0x1f1d, 0x1f72...0x1f73, 0x1fc8...0x1fc9 => .{ .capital = 'Ε', .has_accent = true },
        0x396, 0x3b6 => .{ .capital = 'Ζ' },
        0x397, 0x3b7, 0x1f20...0x1f21, 0x1f28...0x1f29 => .{ .capital = 'Η' },
        0x1f90...0x1f91, 0x1f98...0x1f99, 0x1fc3, 0x1fcc => .{ .capital = 'Η', .has_iota = true },
        0x389, 0x3ae, 0x1f22...0x1f27, 0x1f2a...0x1f2f, 0x1f74...0x1f75, 0x1fc6, 0x1fca...0x1fcb => .{ .capital = 'Η', .has_accent = true },
        0x1f92...0x1f97, 0x1f9a...0x1f9f, 0x1fc2, 0x1fc4, 0x1fc7 => .{ .capital = 'Η', .has_accent = true, .has_iota = true },
        0x398, 0x3b8, 0x3d1 => .{ .capital = 'Θ' },
        0x399, 0x3b9, 0x1f30...0x1f31, 0x1f38...0x1f39, 0x1fbe, 0x1fd0...0x1fd1, 0x1fd8...0x1fd9 => .{ .capital = 'Ι' },
        0x3aa, 0x3ca => .{ .capital = 'Ι', .has_dialytika = true },
        0x38a, 0x3af, 0x1f32...0x1f37, 0x1f3a...0x1f3f, 0x1f76...0x1f77, 0x1fd6, 0x1fda...0x1fdb => .{ .capital = 'Ι', .has_accent = true },
        0x390, 0x1fd2...0x1fd3, 0x1fd7 => .{ .capital = 'Ι', .has_accent = true, .has_dialytika = true },
        0x39a, 0x3ba, 0x3f0 => .{ .capital = 'Κ' },
        0x39b, 0x3bb => .{ .capital = 'Λ' },
        0x39c, 0x3bc => .{ .capital = 'Μ' },
        0x39d, 0x3bd => .{ .capital = 'Ν' },
        0x39e, 0x3be => .{ .capital = 'Ξ' },
        0x39f, 0x3bf, 0x1f40...0x1f41, 0x1f48...0x1f49 => .{ .capital = 'Ο' },
        0x38c, 0x3cc, 0x1f42...0x1f45, 0x1f4a...0x1f4d, 0x1f78...0x1f79, 0x1ff8...0x1ff9 => .{ .capital = 'Ο', .has_accent = true },
        0x3a0, 0x3c0, 0x3d6 => .{ .capital = 'Π' },
        0x3a1, 0x3c1, 0x3f1, 0x1fe4...0x1fe5, 0x1fec => .{ .capital = 'Ρ' },
        0x3a3, 0x3c2...0x3c3 => .{ .capital = 'Σ' },
        0x3a4, 0x3c4 => .{ .capital = 'Τ' },
        0x3a5, 0x3c5, 0x1f50...0x1f51, 0x1f59, 0x1fe0...0x1fe1, 0x1fe8...0x1fe9 => .{ .capital = 'Υ' },
        0x3ab, 0x3cb => .{ .capital = 'Υ', .has_dialytika = true },
        0x38e, 0x3cd, 0x1f52...0x1f57, 0x1f5b, 0x1f5d, 0x1f5f, 0x1f7a...0x1f7b, 0x1fe6, 0x1fea...0x1feb => .{ .capital = 'Υ', .has_accent = true },
        0x3b0, 0x1fe2...0x1fe3, 0x1fe7 => .{ .capital = 'Υ', .has_accent = true, .has_dialytika = true },
        0x3a6, 0x3c6, 0x3d5 => .{ .capital = 'Φ' },
        0x3a7, 0x3c7 => .{ .capital = 'Χ' },
        0x3a8, 0x3c8 => .{ .capital = 'Ψ' },
        0x3a9, 0x3c9, 0x1f60...0x1f61, 0x1f68...0x1f69 => .{ .capital = 'Ω' },
        0x1fa0...0x1fa1, 0x1fa8...0x1fa9, 0x1ff3, 0x1ffc => .{ .capital = 'Ω', .has_iota = true },
        0x38f, 0x3ce, 0x1f62...0x1f67, 0x1f6a...0x1f6f, 0x1f7c...0x1f7d, 0x1ff6, 0x1ffa...0x1ffb => .{ .capital = 'Ω', .has_accent = true },
        0x1fa2...0x1fa7, 0x1faa...0x1faf, 0x1ff2, 0x1ff4, 0x1ff7 => .{ .capital = 'Ω', .has_accent = true, .has_iota = true },
        else => null,
    };
}

const testing = std.testing;

fn expectCapitals(expected: []const u8, bytes: []const u8) !void {
    var buffer: [64]u8 = undefined;
    var shown: std.ArrayList(u8) = .initBuffer(&buffer);
    var state: State = .{};
    var at: usize = 0;
    while (at < bytes.len) {
        const len = utf8.decodeFirst(bytes[at..]).len;
        var out: [max_mapped]u21 = undefined;
        const mapped = capital(bytes, at, &state, &out) orelse &[_]u21{utf8.decodeFirst(bytes[at..]).value};
        for (mapped) |code_point| shown.items.len += try std.unicode.utf8Encode(code_point, buffer[shown.items.len..]);
        at += len;
    }
    try testing.expectEqualStrings(expected, shown.items);
}

test capital {
    try expectCapitals("ΚΑΛΗΜΕΡΑ ΑΥΡΙΟ", "καλημέρα αύριο");
    try expectCapitals("ΘΕΪΚΟ", "θεϊκό");
    // The accent that went kept the two vowels apart.
    try expectCapitals("ΕΥΦΥΪΑ ΝΕΡΑΪΔΑ", "ευφυΐα Νεράιδα");
    try expectCapitals("ΗΣΟΥΝ Ή ΕΓΩ Ή ΕΣΥ", "ήσουν ή εγώ ή εσύ");
    try expectCapitals("ΑΙ", "ᾳ");
    // A mark of its own on the letter goes as one that is part of it does.
    try expectCapitals("ΑΒ", "α\u{301}β");
}
