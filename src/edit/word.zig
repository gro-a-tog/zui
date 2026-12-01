//! Words, for moving and deleting by word.
//!
//! A word here is a run of grapheme clusters of one kind, and this is not
//! the word boundary algorithm of Unicode Standard Annex #29. It is the
//! simpler rule that code editors follow. A cluster has the kind of its first
//! code point, and `Kind` has the three kinds: `space` is Unicode's
//! White_Space, `punctuation` is every punctuation mark and symbol except the
//! connectors such as the underscore, and `word` is everything else, so
//! letters, digits and marks of every script.
//!
//! So `can't` is three runs, `can`, `'` and `t`, where UAX #29 finds one
//! word, and `snake_case` is one run. A script written without spaces, such
//! as Chinese, gives one run for each stretch between punctuation, where
//! UAX #29 breaks after every ideograph.
//!
//! Moving by word passes any whitespace and then one run. Line endings are
//! whitespace, so the move crosses them.

const std = @import("std");
const uucode = @import("uucode");
const grapheme = @import("grapheme.zig");
const utf8 = @import("utf8.zig");

/// What a code point is to a word. `space` is the White_Space property,
/// `punctuation` is a General_Category of P or S other than Pc, the
/// connectors such as the underscore, and `word` is every other code point.
pub const Kind = enum {
    word,
    space,
    punctuation,
};

/// Returns the kind of `cluster`, which is the kind of its first code point.
/// Asserts that `cluster` is not empty.
pub fn kindOf(cluster: []const u8) Kind {
    const code_point = utf8.decodeFirst(cluster).value;
    return switch (uucode.get(.general_category, code_point)) {
        .separator_space, .separator_line, .separator_paragraph => .space,
        // uucode has no White_Space. The property is the three categories
        // above and six controls: the tab, the line feed, the vertical tab,
        // the form feed, the carriage return, and NEXT LINE.
        .other_control => switch (code_point) {
            '\t'...'\r', 0x85 => .space,
            else => .word,
        },
        .punctuation_dash,
        .punctuation_open,
        .punctuation_close,
        .punctuation_initial_quote,
        .punctuation_final_quote,
        .punctuation_other,
        .symbol_math,
        .symbol_currency,
        .symbol_modifier,
        .symbol_other,
        => .punctuation,
        else => .word,
    };
}

/// Returns the end of the first run that ends after `index`: the offset past
/// any whitespace at `index` and the run that follows it. An index inside a
/// cluster stands for the start of that cluster.
pub fn nextEnd(bytes: []const u8, index: usize) usize {
    var it: grapheme.Iterator = .{ .bytes = bytes, .index = grapheme.alignBackward(bytes, index) };
    var run: ?Kind = null;
    while (it.peek()) |cluster| : (it.index += cluster.len) {
        const kind = kindOf(cluster);
        if (run) |run_kind| {
            if (kind != run_kind) break;
        } else if (kind != .space) {
            run = kind;
        }
    }
    return it.index;
}

/// Returns the start of the last run that starts before `index`: the offset
/// before any whitespace that ends at `index` and the run that precedes it.
/// An index inside a cluster stands for the start of that cluster.
pub fn previousStart(bytes: []const u8, index: usize) usize {
    var end = grapheme.alignBackward(bytes, index);
    var run: ?Kind = null;
    while (end > 0) {
        const start = grapheme.previousBoundary(bytes, end);
        const kind = kindOf(bytes[start..end]);
        if (run) |run_kind| {
            if (kind != run_kind) break;
        } else if (kind != .space) {
            run = kind;
        }
        end = start;
    }
    return end;
}

test kindOf {
    try std.testing.expectEqual(.word, kindOf("a"));
    try std.testing.expectEqual(.word, kindOf("7"));
    try std.testing.expectEqual(.word, kindOf("_"));
    try std.testing.expectEqual(.word, kindOf("é"));
    try std.testing.expectEqual(.word, kindOf("語"));
    // A cluster has the kind of its first code point, here a letter.
    try std.testing.expectEqual(.word, kindOf("e\u{301}"));
    try std.testing.expectEqual(.space, kindOf(" "));
    try std.testing.expectEqual(.space, kindOf("\t"));
    try std.testing.expectEqual(.space, kindOf("\r\n"));
    try std.testing.expectEqual(.space, kindOf("\u{a0}"));
    try std.testing.expectEqual(.space, kindOf("\u{3000}"));
    try std.testing.expectEqual(.punctuation, kindOf("'"));
    try std.testing.expectEqual(.punctuation, kindOf("-"));
    try std.testing.expectEqual(.punctuation, kindOf("+"));
    try std.testing.expectEqual(.punctuation, kindOf("。"));
    try std.testing.expectEqual(.punctuation, kindOf("—"));
    try std.testing.expectEqual(.punctuation, kindOf("👋🏽"));
}

test "a space is a code point with the White_Space property, and no other is" {
    // The ranges that `PropList.txt` of Unicode 18.0.0 gives the property.
    const white_space = [_]struct { u21, u21 }{
        .{ 0x0009, 0x000D }, .{ 0x0020, 0x0020 }, .{ 0x0085, 0x0085 }, .{ 0x00A0, 0x00A0 },
        .{ 0x1680, 0x1680 }, .{ 0x2000, 0x200A }, .{ 0x2028, 0x2029 }, .{ 0x202F, 0x202F },
        .{ 0x205F, 0x205F }, .{ 0x3000, 0x3000 },
    };
    var code_point: u21 = 0;
    while (code_point <= 0x10FFFF) : (code_point += 1) {
        // A surrogate has no encoding to hand to `kindOf`.
        if (!std.unicode.utf8ValidCodepoint(code_point)) continue;
        var buffer: [4]u8 = undefined;
        const len = try std.unicode.utf8Encode(code_point, &buffer);
        const is_white_space = for (white_space) |range| {
            const first, const last = range;
            if (code_point >= first and code_point <= last) break true;
        } else false;
        errdefer std.debug.print("failed on U+{X:0>4}\n", .{code_point});
        try std.testing.expectEqual(is_white_space, kindOf(buffer[0..len]) == .space);
    }
}

/// Checks `nextEnd` against `marked`, which is the text with a `|` at the
/// offset to start from and at every stop that moving forward makes after it.
fn expectStops(marked: []const u8) !void {
    var buffer: [64]u8 = undefined;
    var bytes: std.ArrayList(u8) = .initBuffer(&buffer);
    var stop_buffer: [16]usize = undefined;
    var stops: std.ArrayList(usize) = .initBuffer(&stop_buffer);
    for (marked) |byte| {
        if (byte == '|') {
            try stops.appendBounded(bytes.items.len);
        } else {
            try bytes.appendBounded(byte);
        }
    }
    for (stops.items[0 .. stops.items.len - 1], stops.items[1..]) |start, end| {
        try std.testing.expectEqual(end, nextEnd(bytes.items, start));
    }
    try std.testing.expectEqual(bytes.items.len, nextEnd(bytes.items, bytes.items.len));
}

test "a move forward passes whitespace and then one run" {
    try expectStops("|hello| world|");
    try expectStops("|  hello|,| world|  |");
    try expectStops("|can|'|t| stop|");
    try expectStops("|snake_case| =| 42|;|");
    try expectStops("|one|\r\n  two|");
    try expectStops("|na\u{ef}ve| caf\u{e9}|");
    try expectStops("|日本語|、|テキスト|。|");
    try expectStops("|wave| 👋🏽👩‍👧| ok|");
    try expectStops("||");
}

test "a move backward passes whitespace and then one run" {
    const cases = [_]struct { []const u8, []const usize }{
        .{ "hello world", &.{ 11, 6, 0, 0 } },
        .{ "  hello, world  ", &.{ 16, 9, 7, 2, 0 } },
        .{ "can't stop", &.{ 10, 6, 4, 3, 0 } },
        .{ "one\r\n  two", &.{ 10, 7, 0 } },
        .{ "", &.{ 0, 0 } },
    };
    for (cases) |case| {
        const bytes, const stops = case;
        for (stops[0 .. stops.len - 1], stops[1..]) |end, start| {
            try std.testing.expectEqual(start, previousStart(bytes, end));
        }
    }
}

test "an index inside a cluster stands for the cluster's start" {
    // The offset 2 is between the `e` and its accent.
    const bytes = "\u{e9}e\u{301} x";
    try std.testing.expectEqual(5, nextEnd(bytes, 3));
    try std.testing.expectEqual(0, previousStart(bytes, 3));
    try std.testing.expectEqual(bytes.len, nextEnd(bytes, 99));
    try std.testing.expectEqual(6, previousStart(bytes, 99));
}
