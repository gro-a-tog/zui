//! The strings of css-overflow-4's `text-overflow` (§4.1), which a line shows
//! at an edge in place of the content that does not fit, and of its
//! `block-ellipsis` (§4.2), which the last line of a clamp ends in.

const std = @import("std");

/// What a line shows at its end edge where its content does not fit.
pub const Mark = union(enum) {
    /// What the text itself declares.
    unset,
    clip,
    ellipsis,
    string: []const u8,
};

/// What `text-overflow` shows at one edge of a line. Bytes with no padding,
/// so that the table of spacings keys it as it is.
pub const Side = extern struct {
    kind: enum(u8) { clip, ellipsis, string } = .clip,
    len: u8 = 0,
    /// The bytes past `len` are 0, so that equal strings are equal bytes.
    bytes: [max_len]u8 = @splat(0),

    pub const clip: Side = .{};
    pub const ellipsis: Side = .{ .kind = .ellipsis };

    /// The most bytes of a string it holds.
    pub const max_len = 62;

    /// The side that shows `string`, with each run of forced line breaks in it
    /// as one space, as §4.1 collapses them. A string longer than `max_len`
    /// keeps the whole code points that fit.
    pub fn of(string: []const u8) Side {
        var result: Side = .{ .kind = .string };
        var is_after_break = false;
        var at: usize = 0;
        while (at < string.len) {
            const len = std.unicode.utf8ByteSequenceLength(string[at]) catch 1;
            const character = string[at..@min(at + len, string.len)];
            at += character.len;
            const is_break = isForcedBreak(character);
            defer is_after_break = is_break;
            if (is_break and is_after_break) continue;
            const shown = if (is_break) " " else character;
            if (result.len + shown.len > max_len) break;
            @memcpy(result.bytes[result.len..][0..shown.len], shown);
            result.len += @intCast(shown.len);
        }
        return result;
    }

    pub fn mark(side: *const Side) Mark {
        return switch (side.kind) {
            .clip => .clip,
            .ellipsis => .ellipsis,
            .string => .{ .string = side.bytes[0..side.len] },
        };
    }

    /// Whether it shows anything, as an empty string does not.
    pub fn isShown(side: *const Side) bool {
        return side.kind == .ellipsis or side.len != 0;
    }
};

/// The strings a text's lines may end in: the two sides of a `text-overflow`
/// that names one, alike where one value is for both edges, and the
/// `block-ellipsis`, or `clip` where that is no string.
pub const Sides = extern struct {
    left: Side = .clip,
    right: Side = .clip,
    block: Side = .clip,

    /// The side at the end edge of a line that reads right to left where
    /// `is_right_to_left`.
    pub fn atEnd(sides: *const Sides, is_right_to_left: bool) *const Side {
        return if (is_right_to_left) &sides.left else &sides.right;
    }
};

/// Whether `character` ends a line wherever white space is preserved: a
/// segment break, or a character of the line breaking class BK or NL.
fn isForcedBreak(character: []const u8) bool {
    if (character.len == 1) return character[0] >= '\n' and character[0] <= '\r';
    for ([_][]const u8{ "\u{85}", "\u{2028}", "\u{2029}" }) |other| {
        if (std.mem.eql(u8, character, other)) return true;
    }
    return false;
}

test Side {
    try std.testing.expectEqual(Mark.clip, Side.clip.mark());
    try std.testing.expectEqual(Mark.ellipsis, Side.ellipsis.mark());
    try std.testing.expectEqualStrings("", Side.of("").mark().string);
    try std.testing.expectEqualStrings("a b", Side.of("a b").mark().string);
    for ([_][]const u8{ "\n", "\r\n", "\x0b", "\x0c", "\u{85}", "\u{2028}", "\u{2029}", "\n\n\u{2028}\u{2029}" }) |breaks| {
        var room: [64]u8 = undefined;
        const string = try std.mem.print(&room, "Hi{s}Hi", .{breaks});
        try std.testing.expectEqualStrings("Hi Hi", Side.of(string).mark().string);
    }
    // A character that does not fit goes whole.
    const long: [21][3]u8 = @splat("…".*);
    try std.testing.expectEqual(60, Side.of(std.mem.sliceAsBytes(&long)).len);
}

test Sides {
    const sides: Sides = .{ .left = .of("<"), .right = .clip };
    try std.testing.expectEqualStrings("<", sides.atEnd(true).mark().string);
    try std.testing.expectEqual(Mark.clip, sides.atEnd(false).mark());
}
