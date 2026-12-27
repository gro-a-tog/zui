//! Reads the values of css-anchor-position-1. Modelled on
//! std/Target/Query.zig, which takes the words of a query apart one by one, and
//! on std/static_string_map.zig for the words.

const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const css_values = @import("values.zig");
const style = @import("../style.zig");
const Token = tokenizer.Token;
const Reader = css_values.Reader;
const Area = style.anchor.Area;

/// The functions that one value takes lengths from anchors with, in the order
/// a `Reader` meets them.
pub const Functions = struct {
    /// The property the value is of.
    property: Property,
    buffer: [max]style.anchor.Function = undefined,
    len: usize = 0,

    /// Which of the functions a property takes, and along which axis.
    pub const Property = enum { inset, size };

    /// The most functions a value holds. A longer one reads as no value.
    pub const max = 32;

    pub fn items(functions: *const Functions) []const style.anchor.Function {
        return functions.buffer[0..functions.len];
    }

    /// Reads the arguments of the function `name` up to its fallback, and
    /// returns its index, or null when it is no such function or does not
    /// read.
    pub fn read(functions: *Functions, reader: *Reader, name: []const u8) ?usize {
        const function = if (tokenizer.eqlKeyword(name, "anchor"))
            (if (functions.property == .inset) readSide(reader) else null)
        else if (tokenizer.eqlKeyword(name, "anchor-size"))
            readSize(reader)
        else
            null;
        if (functions.len == max) return null;
        functions.buffer[functions.len] = function orelse return null;
        defer functions.len += 1;
        return functions.len;
    }
};

/// Whether one of `tokens` opens a function that takes a length from an
/// anchor.
pub fn holdsFunction(tokens: []const Token, source: []const u8) bool {
    for (tokens) |token| {
        if (token.tag != .function) continue;
        const raw = token.loc.slice(source);
        if (tokenizer.eqlKeyword(raw, "anchor(") or tokenizer.eqlKeyword(raw, "anchor-size(")) return true;
    }
    return false;
}

/// Whether one of `tokens` is a value of an anchor in a property of another
/// module: such a function, or `anchor-center`.
pub fn holdsValue(tokens: []const Token, source: []const u8) bool {
    if (holdsFunction(tokens, source)) return true;
    for (tokens) |token| {
        if (token.tag == .ident and tokenizer.eqlKeyword(token.loc.slice(source), "anchor-center")) return true;
    }
    return false;
}

/// `<anchor-name>? && <anchor-side>` (§3.2).
fn readSide(reader: *Reader) ?style.anchor.Function {
    var name = readName(reader);
    const side = readEdge(reader) orelse return null;
    if (name == null) name = readName(reader);
    return .{ .name = name, .takes = .{ .side = side } };
}

fn readEdge(reader: *Reader) ?style.anchor.Side {
    const words = .{
        .{ "inside", .inside }, .{ "outside", .outside },       .{ "top", .top },           .{ "right", .right },
        .{ "bottom", .bottom }, .{ "left", .left },             .{ "start", .start },       .{ "end", .end },
        .{ "center", .center }, .{ "self-start", .self_start }, .{ "self-end", .self_end },
    };
    inline for (words) |word| {
        if (reader.isKeyword(word[0])) return if (word[1] == .center) .{ .share = 0.5 } else word[1];
    }
    var nodes: [css_values.max_nodes]css_values.Node = undefined;
    var table: css_values.Table = .{ .nodes = &nodes };
    const value = css_values.parse(reader, .{ .percentages = .raw }, &table) orelse return null;
    return if (value == .numeric) .{ .share = @floatCast(value.numeric.value / 100) } else null;
}

/// `[ <anchor-name> || <anchor-size> ]?` (§5.1).
fn readSize(reader: *Reader) ?style.anchor.Function {
    var name = readName(reader);
    const dimension = readDimension(reader);
    if (name == null) name = readName(reader);
    return .{ .name = name, .takes = .{ .size = dimension } };
}

fn readDimension(reader: *Reader) style.anchor.Dimension {
    const words = .{
        .{ "width", .width },      .{ "height", .height },         .{ "block", .block },
        .{ "inline", .@"inline" }, .{ "self-block", .self_block }, .{ "self-inline", .self_inline },
    };
    inline for (words) |word| if (reader.isKeyword(word[0])) return word[1];
    return .own;
}

/// A dashed identifier when one is next, which it reads.
pub fn readName(reader: *Reader) ?[]const u8 {
    const token = reader.peek() orelse return null;
    if (token.tag != .ident) return null;
    const raw = reader.text(token);
    var points: tokenizer.CodePoints = .{ .raw = raw };
    if (points.next() != '-' or points.next() != '-') return null;
    reader.index += 1;
    return raw;
}

/// The names of a list with a comma between each two, written into `buffer`,
/// or null when it does not read or has no room.
pub fn readNames(reader: *Reader, buffer: [][]const u8) ?[]const []const u8 {
    var len: usize = 0;
    while (true) {
        if (len == buffer.len) return null;
        buffer[len] = readName(reader) orelse return null;
        len += 1;
        if (!reader.isComma()) return buffer[0..len];
    }
}

/// `position-anchor` (§2.4).
pub fn readDefault(reader: *Reader) ?style.anchor.Default {
    const words = .{ .{ "normal", .normal }, .{ "none", .none }, .{ "auto", .auto }, .{ "match-parent", .match_parent } };
    inline for (words) |word| if (reader.isKeyword(word[0])) return word[1];
    return .{ .name = readName(reader) orelse return null };
}

/// A keyword of `<position-area>`.
const Word = struct {
    kind: Kind,
    tracks: Area.Tracks,

    /// Which keywords one goes with, and the axis it says.
    const Kind = enum {
        x,
        y,
        @"inline",
        block,
        self_inline,
        self_block,
        /// `start` and its kin, and those of `self-start`.
        plain,
        self_plain,
        /// `center` and `span-all`.
        any,

        /// Whether it is of the axis that runs across or down, or null for
        /// neither.
        fn isAcross(kind: Kind) ?bool {
            return switch (kind) {
                .x, .@"inline", .self_inline => true,
                .y, .block, .self_block => false,
                .plain, .self_plain, .any => null,
            };
        }

        /// Whose lines the axis of the keyword runs along or across.
        fn along(kind: Kind) Area.By {
            return switch (kind) {
                .x, .y, .any => .physical,
                .@"inline", .block, .plain => .container,
                .self_inline, .self_block, .self_plain => .self,
            };
        }

        /// Whether `other` may stand beside it (§3.1.2).
        fn goesWith(kind: Kind, other: Kind) bool {
            if (kind == .any or other == .any) return true;
            return other == @as(Kind, switch (kind) {
                .x => .y,
                .y => .x,
                .@"inline" => .block,
                .block => .@"inline",
                .self_inline => .self_block,
                .self_block => .self_inline,
                .plain => .plain,
                .self_plain => .self_plain,
                .any => unreachable,
            });
        }
    };
};

const words_of_area = std.StaticStringMapWithEql(Word, std.static_string_map.eqlAsciiIgnoreCase).initComptime(list: {
    @setEvalBranchQuota(100_000);
    const Side = struct { []const u8, Word.Kind, Area.By, enum { start, end } };
    const sides = [_]Side{
        .{ "left", .x, .physical, .start },                    .{ "right", .x, .physical, .end },
        .{ "top", .y, .physical, .start },                     .{ "bottom", .y, .physical, .end },
        .{ "x-start", .x, .container, .start },                .{ "x-end", .x, .container, .end },
        .{ "y-start", .y, .container, .start },                .{ "y-end", .y, .container, .end },
        .{ "self-x-start", .x, .self, .start },                .{ "self-x-end", .x, .self, .end },
        .{ "self-y-start", .y, .self, .start },                .{ "self-y-end", .y, .self, .end },
        .{ "inline-start", .@"inline", .container, .start },   .{ "inline-end", .@"inline", .container, .end },
        .{ "block-start", .block, .container, .start },        .{ "block-end", .block, .container, .end },
        .{ "self-inline-start", .self_inline, .self, .start }, .{ "self-inline-end", .self_inline, .self, .end },
        .{ "self-block-start", .self_block, .self, .start },   .{ "self-block-end", .self_block, .self, .end },
        .{ "start", .plain, .container, .start },              .{ "end", .plain, .container, .end },
        .{ "self-start", .self_plain, .self, .start },         .{ "self-end", .self_plain, .self, .end },
    };
    var entries: [sides.len * 2 + 2]struct { []const u8, Word } = undefined;
    for (sides, 0..) |side, i| {
        const is_start = side[3] == .start;
        entries[i * 2] = .{ side[0], .{ .kind = side[1], .tracks = .{ .span = if (is_start) .start else .end, .by = side[2] } } };
        entries[i * 2 + 1] = .{ "span-" ++ side[0], .{ .kind = side[1], .tracks = .{ .span = if (is_start) .to_start else .to_end, .by = side[2] } } };
    }
    entries[sides.len * 2] = .{ "center", .{ .kind = .any, .tracks = .{ .span = .center } } };
    entries[sides.len * 2 + 1] = .{ "span-all", .{ .kind = .any, .tracks = .all } };
    const final = entries;
    break :list final;
});

fn readWord(reader: *Reader) ?Word {
    const token = reader.peek() orelse return null;
    if (token.tag != .ident) return null;
    const found = words_of_area.get(reader.text(token)) orelse return null;
    reader.index += 1;
    return found;
}

/// `<position-area>`, of which each row runs across and each column down
/// (§3.1.2). Two keywords that say no axis are of the rows and then of the
/// columns, and one alone that says its axis leaves the other whole.
pub fn readArea(reader: *Reader) ?Area {
    const first = readWord(reader) orelse return null;
    const second = readWord(reader) orelse {
        const is_across = first.kind.isAcross() orelse return .{ .across = first.tracks, .down = first.tracks, .along = first.kind.along() };
        return if (is_across) .{ .across = first.tracks, .down = .all, .along = first.kind.along() } else .{ .across = .all, .down = first.tracks, .along = first.kind.along() };
    };
    if (!first.kind.goesWith(second.kind)) return null;
    const is_across = first.kind.isAcross() orelse if (second.kind.isAcross()) |other| !other else false;
    // `center span-all` is of the blocks and then of the lines.
    const along: Area.By = if (first.kind != .any) first.kind.along() else if (second.kind != .any) second.kind.along() else .container;
    return if (is_across) .{ .across = first.tracks, .down = second.tracks, .along = along } else .{ .across = second.tracks, .down = first.tracks, .along = along };
}

/// `position-try-fallbacks` past `none` (§6.1), written into `buffer`, which
/// keeps the first ones where it has no room for all of them, as the draft
/// allows. Null when it does not read.
pub fn readFallbacks(reader: *Reader, buffer: []style.anchor.Fallback) ?[]const style.anchor.Fallback {
    var len: usize = 0;
    while (true) {
        const fallback = readFallback(reader) orelse return null;
        if (len < buffer.len) {
            buffer[len] = fallback;
            len += 1;
        }
        if (!reader.isComma()) return buffer[0..len];
    }
}

/// `[<dashed-ident> || <try-tactic>] | <position-area>`.
fn readFallback(reader: *Reader) ?style.anchor.Fallback {
    var name = readName(reader);
    const flips = readFlips(reader) orelse return null;
    if (name == null) name = readName(reader);
    if (name != null or flips.items[0] != null) return .{ .option = .{ .name = name, .flips = flips } };
    return .{ .area = readArea(reader) orelse return null };
}

/// The flips that come next, which may be none, or null where one comes twice.
fn readFlips(reader: *Reader) ?style.anchor.Flips {
    const words = .{
        .{ "flip-block", .block }, .{ "flip-inline", .@"inline" }, .{ "flip-start", .start }, .{ "flip-x", .x }, .{ "flip-y", .y },
    };
    var flips: style.anchor.Flips = .none;
    var len: usize = 0;
    next: while (true) {
        inline for (words) |word| if (reader.isKeyword(word[0])) {
            const flip: style.anchor.Flip = word[1];
            for (flips.items[0..len]) |before| if (before == flip) return null;
            flips.items[len] = flip;
            len += 1;
            continue :next;
        };
        return flips;
    }
}

/// `position-try-order` (§6.2).
pub fn readOrder(reader: *Reader) ?style.anchor.Order {
    const words = .{
        .{ "normal", .normal },                   .{ "most-width", .most_width },             .{ "most-height", .most_height },
        .{ "most-block-size", .most_block_size }, .{ "most-inline-size", .most_inline_size },
    };
    inline for (words) |word| if (reader.isKeyword(word[0])) return word[1];
    return null;
}

/// `position-visibility` (§6.6), whose two first conditions also have an older
/// name.
pub fn readVisibility(reader: *Reader) ?style.anchor.Visibility {
    if (reader.isKeyword("always")) return .{};
    const words = .{
        .{ "anchor-valid", "anchor_valid" },     .{ "anchors-valid", "anchor_valid" },
        .{ "anchor-visible", "anchor_visible" }, .{ "anchors-visible", "anchor_visible" },
        .{ "no-overflow", "no_overflow" },
    };
    var visibility: style.anchor.Visibility = .{};
    var is_any = false;
    next: while (true) {
        inline for (words) |word| if (reader.isKeyword(word[0])) {
            const condition = &@field(visibility, word[1]);
            if (condition.*) return null;
            condition.* = true;
            is_any = true;
            continue :next;
        };
        return if (is_any) visibility else null;
    }
}

/// Reads `source` by `readFn` up to its end, for the tests.
fn testRead(comptime T: type, comptime readFn: fn (*Reader) ?T, source: [:0]const u8, buffer: []Token) ?T {
    var it: tokenizer.Tokenizer = .init(source);
    var len: usize = 0;
    while (true) : (len += 1) {
        const token = it.next();
        if (token.tag == .eof) break;
        buffer[len] = token;
    }
    var reader: Reader = .{ .tokens = buffer[0..len], .source = source };
    const found = readFn(&reader) orelse return null;
    return if (reader.isEnd()) found else null;
}

test readArea {
    var buffer: [16]Token = undefined;
    const Case = struct { [:0]const u8, ?Area };
    const cases = [_]Case{
        .{ "top", .{ .across = .all, .down = .{ .span = .start, .by = .physical } } },
        .{ "center", .{ .across = .{ .span = .center }, .down = .{ .span = .center } } },
        .{ "span-right top", .{ .across = .{ .span = .to_end, .by = .physical }, .down = .{ .span = .start, .by = .physical } } },
        .{ "center left", .{ .across = .{ .span = .start, .by = .physical }, .down = .{ .span = .center } } },
        .{ "start end", .{ .across = .{ .span = .end }, .down = .{ .span = .start }, .along = .container } },
        .{ "center span-all", .{ .across = .all, .down = .{ .span = .center }, .along = .container } },
        .{ "self-block-end center", .{ .across = .{ .span = .center }, .down = .{ .span = .end, .by = .self }, .along = .self } },
        .{ "SPAN-ALL inline-start", .{ .across = .{ .span = .start }, .down = .all, .along = .container } },
        .{ "self-x-end y-start", .{ .across = .{ .span = .end, .by = .self }, .down = .{ .span = .start } } },
        .{ "span-self-end", .{ .across = .{ .span = .to_end, .by = .self }, .down = .{ .span = .to_end, .by = .self }, .along = .self } },
        .{ "top bottom", null },
        .{ "left block-start", null },
        .{ "start self-start", null },
        .{ "top left center", null },
        .{ "none", null },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], testRead(Area, readArea, case[0], &buffer));
}

test readDefault {
    var buffer: [16]Token = undefined;
    try std.testing.expectEqual(style.anchor.Default.auto, testRead(style.anchor.Default, readDefault, "auto", &buffer).?);
    try std.testing.expectEqualStrings("--a", testRead(style.anchor.Default, readDefault, "--a", &buffer).?.name);
    try std.testing.expectEqual(null, testRead(style.anchor.Default, readDefault, "a", &buffer));
}

test readFallbacks {
    const Fallback = style.anchor.Fallback;
    const Case = struct { [:0]const u8, ?[]const Fallback };
    const top: Area = .{ .across = .all, .down = .{ .span = .start, .by = .physical } };
    const cases = [_]Case{
        .{ "--a", &.{.{ .option = .{ .name = "--a" } }} },
        .{ "flip-block flip-x, top", &.{ .{ .option = .{ .flips = .{ .items = .{ .block, .x, null, null, null } } } }, .{ .area = top } } },
        .{ "--a flip-start, flip-y --b", &.{
            .{ .option = .{ .name = "--a", .flips = .{ .items = .{ .start, null, null, null, null } } } },
            .{ .option = .{ .name = "--b", .flips = .{ .items = .{ .y, null, null, null, null } } } },
        } },
        // A list longer than there is room for keeps the first ones.
        .{ "--a, --b, --c, --d", &.{ .{ .option = .{ .name = "--a" } }, .{ .option = .{ .name = "--b" } }, .{ .option = .{ .name = "--c" } } } },
        .{ "flip-x flip-x", null },
        .{ "flip-x top", null },
        .{ "--a --b", null },
        .{ "--a,", null },
        .{ "none", null },
    };
    var tokens: [16]Token = undefined;
    for (cases) |case| {
        const read = struct {
            var room: [3]Fallback = undefined;
            fn all(reader: *Reader) ?[]const Fallback {
                return readFallbacks(reader, &room);
            }
        }.all;
        const found = testRead([]const Fallback, read, case[0], &tokens);
        if (case[1]) |expected| try std.testing.expectEqualDeep(expected, found.?) else try std.testing.expectEqual(null, found);
    }
}

test readVisibility {
    const Visibility = style.anchor.Visibility;
    var tokens: [16]Token = undefined;
    try std.testing.expectEqual(Visibility{}, testRead(Visibility, readVisibility, "always", &tokens));
    try std.testing.expectEqual(Visibility{ .anchor_valid = true, .no_overflow = true }, testRead(Visibility, readVisibility, "no-overflow anchors-valid", &tokens));
    try std.testing.expectEqual(null, testRead(Visibility, readVisibility, "anchor-valid anchors-valid", &tokens));
    try std.testing.expectEqual(null, testRead(Visibility, readVisibility, "always no-overflow", &tokens));
    try std.testing.expectEqual(null, testRead(Visibility, readVisibility, "none", &tokens));
}
