//! The places css-text-3 §5.3 lets a line break at under `line-break:
//! normal` and `loose` where the Unicode Line Breaking Algorithm allows none.

const std = @import("std");
const Class = @import("table.zig").Class;

/// How strictly the rules of Chinese and Japanese typography hold, as
/// `line-break` says.
pub const Strictness = enum(u2) {
    /// Unicode's default rules, which are those of `strict`.
    auto,
    strict,
    normal,
    loose,
};

/// A character beside a place, with its line breaking class.
pub const Side = struct {
    code_point: u21,
    class: Class,
};

/// Whether a line may break between `before` and `after`, which Unicode's
/// rules keep together, under `strictness`. `is_cj` says whether the text
/// is written in Chinese or Japanese, and `is_break_all` whether `word-break`
/// has a letter before the place count as an ideograph.
pub fn allows(strictness: Strictness, is_cj: bool, is_break_all: bool, before: Side, after: Side) bool {
    if (strictness == .auto or strictness == .strict) return false;
    if (isKana(after.code_point)) return keepsNothing(before.class);
    switch (after.code_point) {
        // Wave dash and double hyphen.
        0x301C, 0x30A0 => return is_cj and keepsNothing(before.class),
        else => {},
    }
    if (strictness != .loose) return false;
    if (before.class == .in and after.class == .in) return true;
    if (is_cj and isWidePrefix(before.code_point) and startsWord(after.class)) return true;
    return switch (after.code_point) {
        // Hyphens.
        0x2010, 0x2013 => ideographs.contains(before.class) or (is_break_all and startsWord(before.class)),
        // Iteration marks.
        0x3005, 0x303B, 0x309D, 0x309E, 0x30FD, 0x30FE => keepsNothing(before.class),
        // Centered punctuation marks.
        0x30FB, 0xFF1A, 0xFF1B, 0xFF65, 0x203C, 0x2047...0x2049, 0xFF01, 0xFF1F => is_cj and keepsNothing(before.class),
        else => is_cj and isWideSuffix(after.code_point) and keepsNothing(before.class),
    };
}

/// The characters of the class CJ, which UAX #14's rule LB1 resolves to NS:
/// the small kana and the prolonged sound marks.
fn isKana(code_point: u21) bool {
    return switch (code_point) {
        0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3063, 0x3083, 0x3085, 0x3087, 0x308E, 0x3095, 0x3096 => true,
        0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30C3, 0x30E3, 0x30E5, 0x30E7, 0x30EE, 0x30F5, 0x30F6, 0x30FC => true,
        0x31F0...0x31FF, 0xFF67...0xFF70, 0x1B132, 0x1B150...0x1B152, 0x1B155, 0x1B164...0x1B167 => true,
        else => false,
    };
}

/// The characters of the class PO whose East_Asian_Width is Ambiguous,
/// Fullwidth or Wide.
fn isWideSuffix(code_point: u21) bool {
    return switch (code_point) {
        0xB0, 0x2030, 0x2032, 0x2033, 0x2035, 0x2103, 0x2109, 0xFE6A, 0xFF05, 0xFFE0 => true,
        else => false,
    };
}

/// The characters of the class PR whose East_Asian_Width is Ambiguous,
/// Fullwidth or Wide.
fn isWidePrefix(code_point: u21) bool {
    return switch (code_point) {
        0xA4, 0xB1, 0x20AC, 0x2116, 0xFE69, 0xFF04, 0xFFE1, 0xFFE5, 0xFFE6 => true,
        else => false,
    };
}

const ideographs: std.EnumSet(Class) = .initMany(&.{ .id, .eb, .em });

/// Whether a character of `class` lets a line break before an ideograph
/// that follows it.
fn keepsNothing(class: Class) bool {
    return switch (class) {
        .op, .gl, .wj, .zwj, .qu, .qu_pi, .qu_pf, .pr, .bb => false,
        else => true,
    };
}

/// Whether `class` is one of a letter, a digit, an ideograph or an opening
/// bracket.
fn startsWord(class: Class) bool {
    return switch (class) {
        .al, .al_dotted_circle, .hl, .nu, .id, .eb, .em, .jl, .jv, .jt, .h2, .h3, .ak, .as, .op => true,
        else => false,
    };
}

test allows {
    const han: Side = .{ .code_point = 0x6587, .class = .id };
    const small_a: Side = .{ .code_point = 0x3041, .class = .ns };
    try std.testing.expect(!allows(.auto, true, false, han, small_a));
    try std.testing.expect(!allows(.strict, true, false, han, small_a));
    try std.testing.expect(allows(.normal, false, false, han, small_a));
    // An opening bracket keeps what follows it.
    try std.testing.expect(!allows(.loose, true, false, .{ .code_point = 0x300C, .class = .op }, small_a));

    const wave: Side = .{ .code_point = 0x301C, .class = .ns };
    try std.testing.expect(allows(.normal, true, false, han, wave));
    try std.testing.expect(!allows(.normal, false, false, han, wave));

    const leader: Side = .{ .code_point = 0x2026, .class = .in };
    try std.testing.expect(allows(.loose, false, false, leader, leader));
    try std.testing.expect(!allows(.normal, false, false, leader, leader));

    // A hyphen follows an ideograph, and a letter that counts as one.
    const hyphen: Side = .{ .code_point = 0x2010, .class = .hh };
    const letter: Side = .{ .code_point = 'a', .class = .al };
    try std.testing.expect(allows(.loose, false, false, han, hyphen));
    try std.testing.expect(!allows(.loose, false, false, letter, hyphen));
    try std.testing.expect(allows(.loose, false, true, letter, hyphen));

    const question: Side = .{ .code_point = 0xFF1F, .class = .ex };
    try std.testing.expect(allows(.loose, true, false, han, question));
    try std.testing.expect(!allows(.loose, false, false, han, question));
    try std.testing.expect(allows(.loose, true, false, han, .{ .code_point = 0x2103, .class = .po }));
    try std.testing.expect(allows(.loose, true, false, .{ .code_point = 0xFFE5, .class = .pr }, han));
    try std.testing.expect(!allows(.loose, true, false, .{ .code_point = '$', .class = .pr }, han));
}
