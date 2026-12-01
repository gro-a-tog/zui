//! Decoding UTF-8 that may be ill-formed, from either end of the text.
//!
//! The text of a field comes from files, clipboards and input methods, and
//! none of them promises well-formed UTF-8. Here every byte that does not
//! begin a well-formed sequence is a code point of its own, and reads as the
//! replacement character.
//!
//! `std.unicode` replaces the longest ill-formed prefix of a sequence with
//! one replacement character. This module replaces each byte instead, because
//! the caret walks text in both directions: with one code point for each bad
//! byte, a sequence is found from its last byte as surely as from its first,
//! so reading backward gives the code points that reading forward gives.

const std = @import("std");

/// A decoded code point, and the number of bytes it takes in the text.
pub const CodePoint = struct {
    value: u21,
    len: u3,

    /// What a byte that begins no well-formed sequence decodes to.
    pub const ill_formed: CodePoint = .{ .value = std.unicode.replacement_character, .len = 1 };
};

/// Decodes the code point at the start of `bytes`.
/// Asserts that `bytes` is not empty.
pub fn decodeFirst(bytes: []const u8) CodePoint {
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return .ill_formed;
    if (len > bytes.len) return .ill_formed;
    const value: u21 = switch (len) {
        1 => bytes[0],
        2 => std.unicode.utf8Decode2(bytes[0..2].*) catch return .ill_formed,
        3 => std.unicode.utf8Decode3(bytes[0..3].*) catch return .ill_formed,
        4 => std.unicode.utf8Decode4(bytes[0..4].*) catch return .ill_formed,
        else => unreachable,
    };
    return .{ .value = value, .len = len };
}

/// Decodes the code point at the end of `bytes`.
/// Asserts that `bytes` is not empty.
pub fn decodeLast(bytes: []const u8) CodePoint {
    // A sequence that ends the text begins at the last byte that is not a
    // continuation byte, and that byte is at most three back.
    var len: usize = 1;
    while (len <= 4 and len <= bytes.len) : (len += 1) {
        const start = bytes.len - len;
        if (isContinuation(bytes[start])) continue;
        const code_point = decodeFirst(bytes[start..]);
        if (code_point.len == len) return code_point;
        break;
    }
    return .ill_formed;
}

/// Returns whether a code point begins at `index`, or the text ends there.
pub fn isBoundary(bytes: []const u8, index: usize) bool {
    if (index == 0 or index >= bytes.len) return index <= bytes.len;
    if (!isContinuation(bytes[index])) return true;
    var back: usize = 1;
    while (back <= 3 and back <= index) : (back += 1) {
        const start = index - back;
        if (isContinuation(bytes[start])) continue;
        return decodeFirst(bytes[start..]).len <= back;
    }
    return true;
}

fn isContinuation(byte: u8) bool {
    return (byte & 0b1100_0000) == 0b1000_0000;
}

/// The offsets where code points begin in `bytes`, found by reading forward,
/// followed by the length of the text.
fn forwardBoundaries(gpa: std.mem.Allocator, bytes: []const u8) ![]usize {
    var boundaries: std.ArrayList(usize) = .empty;
    errdefer boundaries.deinit(gpa);
    var index: usize = 0;
    while (index < bytes.len) : (index += decodeFirst(bytes[index..]).len) {
        try boundaries.append(gpa, index);
    }
    try boundaries.append(gpa, bytes.len);
    return boundaries.toOwnedSlice(gpa);
}

test decodeFirst {
    try std.testing.expectEqual(CodePoint{ .value = 'a', .len = 1 }, decodeFirst("ab"));
    try std.testing.expectEqual(CodePoint{ .value = 0xe9, .len = 2 }, decodeFirst("é"));
    try std.testing.expectEqual(CodePoint{ .value = 0x20ac, .len = 3 }, decodeFirst("€"));
    try std.testing.expectEqual(CodePoint{ .value = 0x1f600, .len = 4 }, decodeFirst("😀"));
}

test "a byte that begins no well-formed sequence is one code point" {
    const cases = [_][]const u8{
        "\x80", // a continuation byte alone
        "\xc3", // a sequence cut short
        "\xe2\x82", // a sequence cut short
        "\xc0\xaf", // an overlong encoding
        "\xed\xa0\x80", // a surrogate half
        "\xf4\x90\x80\x80", // past the last code point
        "\xff",
    };
    for (cases) |bytes| {
        try std.testing.expectEqual(CodePoint.ill_formed, decodeFirst(bytes));
        try std.testing.expectEqual(CodePoint.ill_formed, decodeLast(bytes));
    }
}

test decodeLast {
    try std.testing.expectEqual(CodePoint{ .value = 'b', .len = 1 }, decodeLast("ab"));
    try std.testing.expectEqual(CodePoint{ .value = 0xe9, .len = 2 }, decodeLast("aé"));
    try std.testing.expectEqual(CodePoint{ .value = 0x20ac, .len = 3 }, decodeLast("a€"));
    try std.testing.expectEqual(CodePoint{ .value = 0x1f600, .len = 4 }, decodeLast("a😀"));
    // A continuation byte too many belongs to no sequence.
    try std.testing.expectEqual(CodePoint.ill_formed, decodeLast("é\x80"));
}

test isBoundary {
    const bytes = "a€b";
    const expected = [_]bool{ true, true, false, false, true, true, false };
    for (expected, 0..) |is_boundary, index| {
        try std.testing.expectEqual(is_boundary, isBoundary(bytes, index));
    }
    try std.testing.expect(isBoundary("", 0));
    // The lead byte of a sequence cut short stands alone, and so does each
    // byte after it.
    try std.testing.expect(isBoundary("\xe2\x82", 1));
    try std.testing.expect(isBoundary("\x80\x80\x80\x80\x80", 4));
}

test "reading backward finds the code points that reading forward finds" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    // Lead and continuation bytes are common in this alphabet, so that
    // sequences form, break off and overlap.
    const alphabet = "a\x80\x80\xbf\xc3\xe2\xed\xa0\xf0\x9f\xf4\x90\xc0\xff";

    var buffer: [24]u8 = undefined;
    for (0..2000) |_| {
        const bytes = buffer[0..random.uintAtMost(usize, buffer.len)];
        for (bytes) |*byte| byte.* = alphabet[random.uintLessThan(usize, alphabet.len)];

        const boundaries = try forwardBoundaries(gpa, bytes);
        defer gpa.free(boundaries);

        var next: usize = 0;
        for (0..bytes.len + 1) |index| {
            const is_boundary = boundaries[next] == index;
            if (is_boundary) next += 1;
            try std.testing.expectEqual(is_boundary, isBoundary(bytes, index));
        }
        for (boundaries[0 .. boundaries.len - 1], boundaries[1..]) |start, end| {
            try std.testing.expectEqual(end - start, decodeLast(bytes[0..end]).len);
            try std.testing.expectEqual(decodeFirst(bytes[start..]), decodeLast(bytes[0..end]));
        }
    }
}
