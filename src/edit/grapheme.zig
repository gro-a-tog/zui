//! Extended grapheme clusters, by Unicode Standard Annex #29.
//!
//! A grapheme cluster is what a reader takes for one character: a letter with
//! its accents, an emoji with its skin tone, a flag, a Hangul syllable, a
//! line ending of two bytes. A caret stands only on a boundary between two
//! clusters, and the functions here find those boundaries.
//!
//! The rules are those of Unicode `unicode_version`, and that version's
//! `GraphemeBreakTest.txt` passes in full. The properties of each code point
//! come from uucode, which makes its tables from the Unicode Character
//! Database when zui is built. `build/unicode.zig` names the fields. An
//! offset is a count of bytes from the start of the text. The text need not
//! be well-formed UTF-8, and `utf8.zig` says what ill-formed bytes decode to.

const std = @import("std");
const uucode = @import("uucode");
const utf8 = @import("utf8.zig");

/// The version of Unicode whose rules and data these are. uucode does not
/// say which version its tables hold, so the number is written here, and the
/// test of `GraphemeBreakTest.txt` fails when the tables are of another.
pub const unicode_version: std.SemanticVersion = .{ .major = 18, .minor = 0, .patch = 0 };

/// What the rules read of one code point.
const Properties = struct {
    /// The Grapheme_Cluster_Break property.
    grapheme_break: uucode.types.OriginalGraphemeBreak,
    /// The Extended_Pictographic property.
    is_pictographic: bool,
    /// The Indic_Conjunct_Break property.
    conjunct: uucode.types.IndicConjunctBreak,

    fn of(code_point: u21) Properties {
        // The three fields share one row of uucode's table, and reading the
        // row once walks the stages once.
        const row = uucode.getAll("0", code_point);
        return .{
            .grapheme_break = row.original_grapheme_break,
            .is_pictographic = row.is_extended_pictographic,
            .conjunct = row.indic_conjunct_break,
        };
    }
};

/// Iterates the grapheme clusters of text from first to last.
pub const Iterator = struct {
    bytes: []const u8,
    /// Where the next cluster starts. It must be a boundary.
    index: usize,

    /// Returns the next cluster and moves past it, or null at the end of the
    /// text.
    pub fn next(it: *Iterator) ?[]const u8 {
        const cluster = it.peek() orelse return null;
        it.index += cluster.len;
        return cluster;
    }

    /// Returns the next cluster and stays before it.
    pub fn peek(it: *const Iterator) ?[]const u8 {
        if (it.index >= it.bytes.len) return null;
        return it.bytes[it.index..clusterEnd(it.bytes, it.index)];
    }
};

/// Returns an iterator over the clusters of `bytes`.
pub fn iterator(bytes: []const u8) Iterator {
    return .{ .bytes = bytes, .index = 0 };
}

/// Returns whether a caret may stand at `index`: whether it is the start of
/// the text, its end, or the boundary between two clusters.
pub fn isBoundary(bytes: []const u8, index: usize) bool {
    // GB1 and GB2 break at the start and the end of the text.
    if (index == 0 or index >= bytes.len) return index <= bytes.len;
    if (!utf8.isBoundary(bytes, index)) return false;
    const before: Properties = .of(utf8.decodeLast(bytes[0..index]).value);
    const after: Properties = .of(utf8.decodeFirst(bytes[index..]).value);
    return isBreak(before, after, .lookBehind(bytes[0..index], after));
}

/// Returns the first boundary after `index`, which is the length of the text
/// when `index` is in the last cluster or past it.
pub fn nextBoundary(bytes: []const u8, index: usize) usize {
    if (index >= bytes.len) return bytes.len;
    return clusterEnd(bytes, alignBackward(bytes, index));
}

/// Returns the last boundary before `index`, which is 0 when `index` is in
/// the first cluster.
pub fn previousBoundary(bytes: []const u8, index: usize) usize {
    var boundary = @min(index, bytes.len);
    while (boundary > 0) {
        boundary -= 1;
        if (isBoundary(bytes, boundary)) break;
    }
    return boundary;
}

/// Returns `index` when it is a boundary, and otherwise the first boundary
/// after it. An index past the text gives the length of the text.
pub fn alignForward(bytes: []const u8, index: usize) usize {
    if (index >= bytes.len) return bytes.len;
    if (isBoundary(bytes, index)) return index;
    return clusterEnd(bytes, previousBoundary(bytes, index));
}

/// Returns `index` when it is a boundary, and otherwise the last boundary
/// before it. An index past the text gives the length of the text.
pub fn alignBackward(bytes: []const u8, index: usize) usize {
    if (index >= bytes.len) return bytes.len;
    if (isBoundary(bytes, index)) return index;
    return previousBoundary(bytes, index);
}

/// Returns the end of the cluster that starts at `start`.
/// Asserts that `start` is a boundary before the end of the text.
fn clusterEnd(bytes: []const u8, start: usize) usize {
    var code_point = utf8.decodeFirst(bytes[start..]);
    var before: Properties = .of(code_point.value);
    // Nothing before a boundary reaches past it, so the cluster's first code
    // point is all the context there is.
    var context = Context.start.advance(before);
    var index = start + code_point.len;
    while (index < bytes.len) : (index += code_point.len) {
        code_point = utf8.decodeFirst(bytes[index..]);
        const after: Properties = .of(code_point.value);
        if (isBreak(before, after, context)) break;
        context = context.advance(after);
        before = after;
    }
    return index;
}

/// What the code points before a position say to the rules that look
/// further back than one code point.
const Context = struct {
    /// GB11: how much of an emoji joiner sequence ends here.
    emoji: enum {
        none,
        /// A pictograph, and any extenders after it.
        pictograph,
        /// A pictograph, any extenders, and a joiner.
        joiner,
    },
    /// GB12 and GB13: whether an odd count of regional indicators ends here,
    /// which leaves the last of them without a partner for its flag.
    is_regional_odd: bool,
    /// GB9c: whether a conjunct linker ends here, with only conjunct
    /// extenders after it.
    is_linked: bool,

    const start: Context = .{ .emoji = .none, .is_regional_odd = false, .is_linked = false };

    /// Returns the context after one more code point.
    fn advance(context: Context, code_point: Properties) Context {
        return .{
            .emoji = if (code_point.is_pictographic) .pictograph else switch (code_point.grapheme_break) {
                .extend => if (context.emoji == .pictograph) .pictograph else .none,
                .zwj => if (context.emoji == .pictograph) .joiner else .none,
                else => .none,
            },
            .is_regional_odd = code_point.grapheme_break == .regional_indicator and !context.is_regional_odd,
            .is_linked = switch (code_point.conjunct) {
                .linker => true,
                .extend => context.is_linked,
                .none, .consonant => false,
            },
        };
    }

    /// Returns the context at the end of `prefix`, found by reading backward.
    /// It answers only the questions that `after`, the code point that
    /// follows, makes `isBreak` ask.
    fn lookBehind(prefix: []const u8, after: Properties) Context {
        var context: Context = .start;
        if (after.is_pictographic) {
            var it: ReverseIterator = .{ .bytes = prefix };
            if (it.next().?.grapheme_break == .zwj) {
                while (it.next()) |code_point| {
                    if (code_point.is_pictographic) {
                        context.emoji = .joiner;
                        break;
                    }
                    if (code_point.grapheme_break != .extend) break;
                }
            }
        }
        if (after.grapheme_break == .regional_indicator) {
            var it: ReverseIterator = .{ .bytes = prefix };
            while (it.next()) |code_point| {
                if (code_point.grapheme_break != .regional_indicator) break;
                context.is_regional_odd = !context.is_regional_odd;
            }
        }
        if (after.conjunct == .consonant) {
            var it: ReverseIterator = .{ .bytes = prefix };
            while (it.next()) |code_point| switch (code_point.conjunct) {
                .extend => continue,
                .linker => {
                    context.is_linked = true;
                    break;
                },
                .none, .consonant => break,
            };
        }
        return context;
    }
};

/// Iterates the properties of the code points of text from last to first.
const ReverseIterator = struct {
    /// The text not yet read.
    bytes: []const u8,

    fn next(it: *ReverseIterator) ?Properties {
        if (it.bytes.len == 0) return null;
        const code_point = utf8.decodeLast(it.bytes);
        it.bytes.len -= code_point.len;
        return .of(code_point.value);
    }
};

/// Returns whether a cluster ends between two neighboring code points.
/// `context` is the context after `before`.
fn isBreak(before: Properties, after: Properties, context: Context) bool {
    const b = before.grapheme_break;
    const a = after.grapheme_break;
    // GB3 keeps a carriage return and a line feed together.
    if (b == .cr and a == .lf) return false;
    // GB4 and GB5 break around every other control.
    if (isControl(b) or isControl(a)) return true;
    // Every rule from here on joins, so their order does not matter.
    switch (a) {
        // GB9 and GB9a join an extender, a joiner and a spacing mark to what
        // they follow.
        .extend, .zwj, .spacing_mark => return false,
        // GB6, GB7 and GB8 keep the jamo of a Hangul syllable together.
        .l, .lv, .lvt => if (b == .l) return false,
        .v => if (b == .l or b == .lv or b == .v) return false,
        .t => if (b == .lv or b == .v or b == .lvt or b == .t) return false,
        // GB12 and GB13 pair regional indicators into flags.
        .regional_indicator => if (context.is_regional_odd) return false,
        else => {},
    }
    // GB11 keeps an emoji joiner sequence together.
    if (after.is_pictographic and context.emoji == .joiner) return false;
    // GB9b joins a prepended mark to what follows it.
    if (b == .prepend) return false;
    // GB9c keeps an Indic conjunct together.
    if (after.conjunct == .consonant and context.is_linked) return false;
    // GB999 breaks everywhere else.
    return true;
}

fn isControl(grapheme_break: uucode.types.OriginalGraphemeBreak) bool {
    return switch (grapheme_break) {
        .cr, .lf, .control => true,
        else => false,
    };
}

/// Checks every boundary function against `boundaries`, the offsets where
/// clusters start in `bytes` followed by its length.
fn expectBoundaries(boundaries: []const usize, bytes: []const u8) !void {
    var it = iterator(bytes);
    for (boundaries[0 .. boundaries.len - 1], boundaries[1..]) |start, end| {
        try std.testing.expectEqual(start, it.index);
        try std.testing.expectEqualStrings(bytes[start..end], it.peek().?);
        try std.testing.expectEqualStrings(bytes[start..end], it.next().?);
    }
    try std.testing.expectEqual(null, it.next());

    // `previous` and `next` index the boundaries around each offset in turn.
    var next: usize = 0;
    for (0..bytes.len + 1) |index| {
        const is_boundary = boundaries[next] == index;
        if (is_boundary) next += 1;
        const previous = next - 1;
        try std.testing.expectEqual(is_boundary, isBoundary(bytes, index));
        try std.testing.expectEqual(boundaries[previous], alignBackward(bytes, index));
        try std.testing.expectEqual(boundaries[@min(next, boundaries.len - 1)], nextBoundary(bytes, index));
        try std.testing.expectEqual(if (is_boundary) index else boundaries[next], alignForward(bytes, index));
        try std.testing.expectEqual(
            if (!is_boundary) boundaries[previous] else if (previous > 0) boundaries[previous - 1] else 0,
            previousBoundary(bytes, index),
        );
    }
}

test "every line of GraphemeBreakTest.txt" {
    const gpa = std.testing.allocator;
    const file = @embedFile("GraphemeBreakTest.txt");
    var lines = std.mem.tokenizeScalar(u8, file, '\n');

    // The first line names the file's version, as `# GraphemeBreakTest-18.0.0.txt`.
    const name = std.mem.cutSuffix(u8, lines.next().?, ".txt").?;
    _, const version = std.mem.cutScalarLast(u8, name, '-').?;
    try std.testing.expectEqual(.eq, unicode_version.order(try .parse(version)));

    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    var boundaries: std.ArrayList(usize) = .empty;
    defer boundaries.deinit(gpa);

    var count: usize = 0;
    var declared: ?usize = null;
    while (lines.next()) |line| {
        if (std.mem.cutPrefix(u8, line, "# Lines: ")) |text| declared = try std.fmt.parseInt(usize, text, 10);
        // A line reads `÷ 0061 × 0308 ÷ 0062 ÷ # comment`, where `÷` is a
        // boundary and `×` is none.
        const data, _ = std.mem.cutScalar(u8, line, '#') orelse .{ line, "" };
        bytes.clearRetainingCapacity();
        boundaries.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, data, " \t\r");
        while (tokens.next()) |token| {
            if (std.mem.eql(u8, token, "÷")) {
                try boundaries.append(gpa, bytes.items.len);
            } else if (!std.mem.eql(u8, token, "×")) {
                var buffer: [4]u8 = undefined;
                const len = try std.unicode.utf8Encode(try std.fmt.parseInt(u21, token, 16), &buffer);
                try bytes.appendSlice(gpa, buffer[0..len]);
            }
        }
        if (bytes.items.len == 0) continue;
        errdefer std.debug.print("failed on this line of GraphemeBreakTest.txt:\n{s}\n", .{line});
        try expectBoundaries(boundaries.items, bytes.items);
        count += 1;
    }
    // The file counts its own tests, so a truncated copy cannot pass.
    try std.testing.expectEqual(declared, count);
}

test "what a reader takes for one character is one cluster" {
    const cases = [_]struct { []const u8, []const []const u8 }{
        .{ "", &.{} },
        .{ "abc", &.{ "a", "b", "c" } },
        // A base letter and two combining marks.
        .{ "e\u{301}\u{323}x", &.{ "e\u{301}\u{323}", "x" } },
        // A waving hand with a skin tone.
        .{ "a👋🏽b", &.{ "a", "👋🏽", "b" } },
        // A family of three, joined with zero width joiners.
        .{ "👩‍👩‍👧!", &.{ "👩‍👩‍👧", "!" } },
        // Three regional indicators make one flag and leave one over.
        .{ "🇩🇪🇫", &.{ "🇩🇪", "🇫" } },
        .{ "a\r\nb\n\r", &.{ "a", "\r\n", "b", "\n", "\r" } },
        // Hangul jamo that compose one syllable, then a precomposed one.
        .{ "\u{1100}\u{1161}\u{11a8}각", &.{ "\u{1100}\u{1161}\u{11a8}", "각" } },
        // A Devanagari conjunct: ka, virama, ssa.
        .{ "क्षa", &.{ "क्ष", "a" } },
    };
    for (cases) |case| {
        const bytes, const clusters = case;
        var it = iterator(bytes);
        for (clusters) |cluster| try std.testing.expectEqualStrings(cluster, it.next().?);
        try std.testing.expectEqual(null, it.next());
    }
}

test "an index past the text is no boundary and aligns to the end" {
    try std.testing.expect(isBoundary("", 0));
    try std.testing.expect(!isBoundary("", 1));
    try std.testing.expect(!isBoundary("ab", 3));
    try std.testing.expectEqual(2, alignForward("ab", 9));
    try std.testing.expectEqual(2, alignBackward("ab", 9));
    try std.testing.expectEqual(2, nextBoundary("ab", 9));
    try std.testing.expectEqual(1, previousBoundary("ab", 9));
    try std.testing.expectEqual(0, previousBoundary("", 0));
    try std.testing.expectEqual(0, nextBoundary("", 0));
}

test "ill-formed UTF-8 has boundaries and never crashes" {
    // A lead byte cut short, a stray continuation byte before a combining
    // mark, and a surrogate half, which is three bad bytes.
    const bytes = "a\xe2\x82b\x80\u{301}\xed\xa0\x80";
    try expectBoundaries(&.{ 0, 1, 2, 3, 4, 7, 8, 9, 10 }, bytes);
}

test "reading backward finds the boundaries that reading forward finds" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    // One piece of text for each kind of code point the rules tell apart, and
    // bytes that are ill-formed alone and may form sequences side by side.
    const pieces = [_][]const u8{
        "a",         " ",       "\r",       "\n",       "\x00",     "\u{301}",  "\u{200d}", "\u{1f1e6}",
        "\u{600}",   "\u{903}", "\u{1100}", "\u{1161}", "\u{11a8}", "\u{ac00}", "\u{ac01}", "\u{1f600}",
        "\u{1f3fd}", "\u{915}", "\u{94d}",  "\u{1cf5}", "\u{93c}",  "\u{fe0f}", "\xe2",     "\x82",
        "\xac",      "\xf0",    "\x9f",     "\xff",
    };

    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    var boundaries: std.ArrayList(usize) = .empty;
    defer boundaries.deinit(gpa);

    for (0..3000) |_| {
        bytes.clearRetainingCapacity();
        for (0..random.uintAtMost(usize, 12)) |_| {
            try bytes.appendSlice(gpa, pieces[random.uintLessThan(usize, pieces.len)]);
        }
        boundaries.clearRetainingCapacity();
        var it = iterator(bytes.items);
        try boundaries.append(gpa, 0);
        while (it.next()) |_| try boundaries.append(gpa, it.index);
        errdefer std.debug.print("failed on these bytes: {x}\n", .{bytes.items});
        try expectBoundaries(boundaries.items, bytes.items);
    }
}
