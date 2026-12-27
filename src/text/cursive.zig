//! Which letters of a cursive script, such as Arabic, Syriac and N'Ko, join
//! across the edge of a run. css-text-3 §7.3 has a letter take the form it
//! takes beside the letter in the run next to it, though each run shapes by
//! itself.

const std = @import("std");
const uucode = @import("uucode");
const utf8 = @import("../edit/utf8.zig");
const bidi = @import("bidi.zig");

/// U+200D, beside which a letter takes the form that joins on that side.
pub const joiner = "\u{200d}";

/// What a stretch of text shapes beside, for something in the run next to it.
pub const Neighbor = enum {
    none,
    /// A letter that joins with it.
    letter,
    /// Digits that go on with its own: more than ever share the room of one
    /// character (css-writing-modes-4 §9.1.1).
    digits,

    /// The bytes that stand in for it.
    pub fn bytes(neighbor: Neighbor) []const u8 {
        return switch (neighbor) {
            .none => "",
            .letter => joiner,
            .digits => "00000",
        };
    }
};

/// What stands at the two ends of a stretch of text.
pub const Joins = struct {
    before: Neighbor = .none,
    after: Neighbor = .none,

    pub fn isNone(joins: Joins) bool {
        return joins.before == .none and joins.after == .none;
    }
};

/// Whether the last letter of `bytes[0..at]` joins with the first of
/// `bytes[at..]`, which read in one direction by `levels`, one for each byte.
/// The marks between the two do not count, as in Unicode's rules of joining.
pub fn joinsAt(bytes: []const u8, levels: []const bidi.Level, at: usize) bool {
    if (at == 0 or at >= bytes.len or levels[at - 1] != levels[at]) return false;
    var before = bytes[0..at];
    const joins_next = while (before.len > 0) {
        const char = utf8.decodeLast(before);
        switch (uucode.get(.joining_type, char.value)) {
            .transparent => before.len -= char.len,
            .dual_joining, .left_joining, .join_causing => break true,
            .right_joining, .non_joining => break false,
        }
    } else false;
    if (!joins_next) return false;
    var after = bytes[at..];
    while (after.len > 0) {
        const char = utf8.decodeFirst(after);
        switch (uucode.get(.joining_type, char.value)) {
            .transparent => after = after[char.len..],
            .dual_joining, .right_joining, .join_causing => return true,
            .left_joining, .non_joining => return false,
        }
    }
    return false;
}

test joinsAt {
    // Ain joins on both sides, and dal only with the letter before it.
    const ain = "\u{639}";
    const dal = "\u{62f}";
    const cases = [_]struct { []const u8, []const u8, bool }{
        .{ ain, ain, true },
        .{ ain, dal, true },
        .{ dal, ain, false },
        .{ ain ++ "\u{64e}", ain, true },
        .{ ain ++ "\u{ad}", dal, true },
        .{ ain ++ "\u{200c}", ain, false },
        .{ ain, " " ++ ain, false },
        .{ "a", ain, false },
        .{ "", ain, false },
    };
    const levels: [16]bidi.Level = @splat(1);
    inline for (cases) |case| {
        const bytes = case[0] ++ case[1];
        try std.testing.expectEqual(case[2], joinsAt(bytes, levels[0..bytes.len], case[0].len));
    }
    // A letter in another direction stands apart.
    try std.testing.expect(!joinsAt(ain ++ ain, &.{ 1, 1, 3, 3 }, 2));
}
