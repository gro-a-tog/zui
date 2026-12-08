//! The values of the properties that number things, from CSS Lists and
//! Counters 3: the counter styles that `list-style-type`, `counter()` and
//! `counters()` name, as CSS Counter Styles 3 predefines those zui draws,
//! `list-style-position`, the lists of `counter-reset`,
//! `counter-increment` and `counter-set`, and a counter's value written in
//! a style.
//!
//! Each `read` function takes the tokens of one declaration's value, with
//! no `!important` and no white space at either end, as `Sheet` keeps
//! them, and gives null for a value it does not read. A CSS-wide keyword
//! is the caller's to read.
//!
//! `Style.write` writes a representation to a `*std.Io.Writer`, as
//! `printIntAny` in std/Io/Writer.zig writes an integer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Index = @import("match/Index.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;

/// A predefined counter style that zui draws (css-counter-styles-3 §6),
/// or `none`, which gives no marker.
pub const Style = enum(u8) {
    decimal,
    decimal_leading_zero,
    lower_alpha,
    upper_alpha,
    lower_roman,
    upper_roman,
    disc,
    circle,
    square,
    none,

    /// The style a keyword names: one of the tags, with `lower-latin` and
    /// `upper-latin` as the alphabets they alias. Any other name is of a
    /// style that no `@counter-style` defines here, which counts as
    /// `decimal` (css-counter-styles-3 §2).
    pub fn fromKeyword(raw: []const u8) Style {
        const aliases = [_]struct { []const u8, Style }{
            .{ "decimal", .decimal },         .{ "decimal-leading-zero", .decimal_leading_zero },
            .{ "lower-alpha", .lower_alpha }, .{ "upper-alpha", .upper_alpha },
            .{ "lower-latin", .lower_alpha }, .{ "upper-latin", .upper_alpha },
            .{ "lower-roman", .lower_roman }, .{ "upper-roman", .upper_roman },
            .{ "disc", .disc },               .{ "circle", .circle },
            .{ "square", .square },           .{ "none", .none },
        };
        for (aliases) |alias| {
            if (tokenizer.eqlKeyword(raw, alias[0])) return alias[1];
        }
        return .decimal;
    }

    /// What a marker writes after the representation: `. ` after a number
    /// or a letter, and a space after a symbol (css-counter-styles-3 §6.1
    /// to §6.3).
    pub fn suffix(style: Style) []const u8 {
        return switch (style) {
            .disc, .circle, .square => " ",
            .none => "",
            else => ". ",
        };
    }

    /// Writes `value` in this style: its representation with the negative
    /// sign where the style has one, or in `decimal` where the value is out
    /// of the style's range (css-counter-styles-3 §3.1.4 and §6).
    pub fn write(style: Style, value: i32, w: *Writer) Writer.Error!void {
        switch (style) {
            .decimal => try w.printIntAny(value, 10, .lower, .{}),
            .decimal_leading_zero => {
                // A pad of 2 counts the negative sign (§3.1.6).
                if (value >= 0 and value < 10) try w.writeByte('0');
                try w.printIntAny(value, 10, .lower, .{});
            },
            .lower_alpha, .upper_alpha => {
                if (value < 1) return Style.decimal.write(value, w);
                try writeAlphabetic(@intCast(value), if (style == .lower_alpha) 'a' else 'A', w);
            },
            .lower_roman, .upper_roman => {
                if (value < 1 or value > 3999) return Style.decimal.write(value, w);
                try writeRoman(@intCast(value), style == .upper_roman, w);
            },
            .disc => try w.writeAll("\u{2022}"),
            .circle => try w.writeAll("\u{25E6}"),
            .square => try w.writeAll("\u{25AA}"),
            .none => {},
        }
    }

    /// The most bytes `write` gives in any style: a sign and ten digits,
    /// or the fifteen letters of 3888 in Roman numerals.
    pub const longest = 16;
};

/// The alphabetic system of §3.1.4: bijective base 26, so that 26 is `z`
/// and 27 is `aa`.
fn writeAlphabetic(value: u32, first: u8, w: *Writer) Writer.Error!void {
    var letters: [8]u8 = undefined;
    var at: usize = letters.len;
    var left = value;
    while (left != 0) {
        left -= 1;
        at -= 1;
        letters[at] = first + @as(u8, @intCast(left % 26));
        left /= 26;
    }
    try w.writeAll(letters[at..]);
}

/// The additive system of §3.1.5 with the symbols of `lower-roman`.
fn writeRoman(value: u32, is_upper: bool, w: *Writer) Writer.Error!void {
    const weights = [_]struct { u32, []const u8 }{
        .{ 1000, "m" }, .{ 900, "cm" }, .{ 500, "d" }, .{ 400, "cd" },
        .{ 100, "c" },  .{ 90, "xc" },  .{ 50, "l" },  .{ 40, "xl" },
        .{ 10, "x" },   .{ 9, "ix" },   .{ 5, "v" },   .{ 4, "iv" },
        .{ 1, "i" },
    };
    var left = value;
    for (weights) |weight| {
        while (left >= weight[0]) : (left -= weight[0]) {
            for (weight[1]) |c| try w.writeByte(if (is_upper) std.ascii.toUpper(c) else c);
        }
    }
}

/// The name of a counter, as a hash of its name. Names are case-sensitive,
/// as a `<custom-ident>` is.
pub const Name = enum(u64) {
    _,

    /// The counter that every list item increments (css-lists-3 §4.6).
    pub const list_item: Name = .fromName("list-item");

    /// The name of the identifier `raw`, with its escapes decoded.
    pub fn fromName(raw: []const u8) Name {
        var hasher: std.hash.Wyhash = .init(5);
        var points: tokenizer.CodePoints = .{ .raw = raw };
        while (points.next()) |point| {
            var bytes: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(point, &bytes) catch 0;
            hasher.update(bytes[0..len]);
        }
        return @fromBackingInt(hasher.final());
    }
};

/// One counter that `counter-reset`, `counter-increment` or `counter-set`
/// names, and its integer.
pub const Op = struct {
    name: Name,
    value: i32,
    /// Whether `counter-reset` names it as `reversed(name)`, a counter
    /// that counts down (css-lists-3 §4.2).
    is_reversed: bool = false,
    /// Whether a reversed counter came with no integer, whose start the
    /// walk works out from the elements that increment it.
    is_counted: bool = false,
};

/// Which property a list of counters is the value of, which says the
/// integer a counter written alone takes.
pub const Property = enum {
    counter_reset,
    counter_increment,
    counter_set,

    fn default(property: Property) i32 {
        return if (property == .counter_increment) 1 else 0;
    }
};

/// Appends to `ops` the counters that a value of `property` names: `none`,
/// or names each with an optional integer. Gives null, and appends
/// nothing, for a value that is neither.
pub fn readOps(gpa: Allocator, property: Property, source: []const u8, tokens: []const Token, ops: *std.ArrayList(Op)) Allocator.Error!?void {
    const start = ops.items.len;
    if (tokens.len == 1 and tokens[0].tag == .ident and tokenizer.eqlKeyword(tokens[0].loc.slice(source), "none")) return {};
    var i: usize = 0;
    while (i < tokens.len) {
        const token = tokens[i];
        i += 1;
        var op: Op = .{ .name = undefined, .value = property.default() };
        switch (token.tag) {
            .whitespace => continue,
            .ident => {
                const raw = token.loc.slice(source);
                if (isWideKeyword(raw) or tokenizer.eqlKeyword(raw, "none")) return unread(ops, start);
                op.name = .fromName(raw);
            },
            .function => {
                const raw = token.loc.slice(source);
                if (property != .counter_reset or !tokenizer.eqlKeyword(raw[0 .. raw.len - 1], "reversed")) return unread(ops, start);
                const inside = skipSpace(tokens, i);
                if (inside + 1 >= tokens.len or tokens[inside].tag != .ident) return unread(ops, start);
                const close = skipSpace(tokens, inside + 1);
                if (close >= tokens.len or tokens[close].tag != .r_paren) return unread(ops, start);
                op.name = .fromName(tokens[inside].loc.slice(source));
                op.is_reversed = true;
                op.is_counted = true;
                i = close + 1;
            },
            else => return unread(ops, start),
        }
        const next = skipSpace(tokens, i);
        if (next < tokens.len and tokens[next].tag == .number) {
            if (!tokens[next].flags.is_integer) return unread(ops, start);
            const number = tokenizer.numberValue(tokens[next].loc.slice(source));
            op.value = std.math.lossyCast(i32, number);
            op.is_counted = false;
            i = next + 1;
        }
        try ops.append(gpa, op);
    }
    if (ops.items.len == start) return null;
    return {};
}

fn unread(ops: *std.ArrayList(Op), start: usize) ?void {
    ops.shrinkRetainingCapacity(start);
    return null;
}

fn skipSpace(tokens: []const Token, from: usize) usize {
    var i = from;
    while (i < tokens.len and tokens[i].tag == .whitespace) i += 1;
    return i;
}

/// Whether `raw` is a CSS-wide keyword, which no counter may be named.
pub fn isWideKeyword(raw: []const u8) bool {
    for ([_][]const u8{ "initial", "inherit", "unset", "revert", "revert-layer", "default" }) |keyword| {
        if (tokenizer.eqlKeyword(raw, keyword)) return true;
    }
    return false;
}

/// What `list-style-type` gives a list item's marker: a counter style, or
/// a string that the marker shows as it is (css-lists-3 §3.3).
pub const Marker = union(enum) {
    style: Style,
    /// The decoded string, in the bytes the caller keeps.
    string: Sheet.Range,

    pub const initial: Marker = .{ .style = .disc };
};

/// Reads a value of `list-style-type`, with a string's text appended to
/// `bytes`.
pub fn readMarker(gpa: Allocator, source: []const u8, tokens: []const Token, bytes: *std.ArrayList(u8)) Allocator.Error!?Marker {
    if (tokens.len != 1) return null;
    return markerOf(gpa, source, tokens[0], bytes);
}

fn markerOf(gpa: Allocator, source: []const u8, token: Token, bytes: *std.ArrayList(u8)) Allocator.Error!?Marker {
    switch (token.tag) {
        .ident => {
            const raw = token.loc.slice(source);
            if (isWideKeyword(raw)) return null;
            return .{ .style = .fromKeyword(raw) };
        },
        .string => {
            const start: u32 = @intCast(bytes.items.len);
            try Index.decodeValue(gpa, bytes, token.loc.slice(source));
            return .{ .string = .{ .start = start, .end = @intCast(bytes.items.len) } };
        },
        else => return null,
    }
}

/// Where a list item's marker stands: outside its principal box, beside
/// its first line, or as the first inline box of that line (css-lists-3
/// §3.4).
pub const Position = enum(u1) {
    outside,
    inside,

    /// Reads a value of `list-style-position`.
    pub fn read(source: []const u8, tokens: []const Token) ?Position {
        if (tokens.len != 1 or tokens[0].tag != .ident) return null;
        return keywordOf(tokens[0].loc.slice(source));
    }

    fn keywordOf(raw: []const u8) ?Position {
        if (tokenizer.eqlKeyword(raw, "outside")) return .outside;
        if (tokenizer.eqlKeyword(raw, "inside")) return .inside;
        return null;
    }
};

/// What the shorthand `list-style` sets: both longhands zui reads, each to
/// its initial value where the value names none (css-lists-3 §3.5). An
/// image is read and left out, since zui draws no image marker.
pub const ListStyle = struct {
    marker: Marker = .initial,
    position: Position = .outside,

    /// Reads a value of `list-style`: a position, an image and a type, each
    /// at most once and in any order. `none` is the type where no other
    /// type is given, and the image too.
    pub fn read(gpa: Allocator, source: []const u8, tokens: []const Token, bytes: *std.ArrayList(u8)) Allocator.Error!?ListStyle {
        var result: ListStyle = .{};
        var has_position = false;
        var has_marker = false;
        var has_image = false;
        var nones: u32 = 0;
        for (tokens) |token| {
            switch (token.tag) {
                .whitespace => continue,
                .url => {
                    if (has_image) return null;
                    has_image = true;
                },
                .ident => {
                    const raw = token.loc.slice(source);
                    if (tokenizer.eqlKeyword(raw, "none")) {
                        nones += 1;
                    } else if (Position.keywordOf(raw)) |position| {
                        if (has_position) return null;
                        has_position = true;
                        result.position = position;
                    } else {
                        if (has_marker) return null;
                        has_marker = true;
                        result.marker = try markerOf(gpa, source, token, bytes) orelse return null;
                    }
                },
                .string => {
                    if (has_marker) return null;
                    has_marker = true;
                    result.marker = try markerOf(gpa, source, token, bytes) orelse return null;
                },
                else => return null,
            }
        }
        // `none` fills the type, the image or both, whichever the rest left.
        const left = @as(u32, @intFromBool(!has_marker)) + @intFromBool(!has_image);
        if (nones > left) return null;
        if (nones != 0 and !has_marker) result.marker = .{ .style = .none };
        return result;
    }
};

const testing = std.testing;

fn expectWritten(expected: []const u8, style: Style, value: i32) !void {
    var buffer: [Style.longest]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try style.write(value, &w);
    try testing.expectEqualStrings(expected, w.buffered());
}

test "each style writes a value as css-counter-styles-3 defines it, and decimal outside its range" {
    try expectWritten("7", .decimal, 7);
    try expectWritten("-12", .decimal, -12);
    try expectWritten("07", .decimal_leading_zero, 7);
    try expectWritten("12", .decimal_leading_zero, 12);
    try expectWritten("-5", .decimal_leading_zero, -5);
    try expectWritten("a", .lower_alpha, 1);
    try expectWritten("z", .lower_alpha, 26);
    try expectWritten("AA", .upper_alpha, 27);
    try expectWritten("ZZ", .upper_alpha, 702);
    try expectWritten("0", .lower_alpha, 0);
    try expectWritten("iv", .lower_roman, 4);
    try expectWritten("MCMXCIV", .upper_roman, 1994);
    try expectWritten("MMMDCCCLXXXVIII", .upper_roman, 3888);
    try expectWritten("4000", .lower_roman, 4000);
    try expectWritten("-3", .upper_roman, -3);
    try expectWritten("\u{2022}", .disc, 3);
    try expectWritten("", .none, 3);
    var longest: [Style.longest]u8 = undefined;
    var w: Writer = .fixed(&longest);
    try Style.decimal.write(std.math.minInt(i32), &w);
    try testing.expectEqual(11, w.buffered().len);
}

test "a marker writes a number or a letter with a full stop and a space, and a symbol with a space" {
    try testing.expectEqualStrings(". ", Style.decimal.suffix());
    try testing.expectEqualStrings(". ", Style.upper_roman.suffix());
    try testing.expectEqualStrings(" ", Style.square.suffix());
    try testing.expectEqual(Style.lower_alpha, Style.fromKeyword("lower-latin"));
    try testing.expectEqual(Style.decimal, Style.fromKeyword("hebrew"));
}

fn readAll(gpa: Allocator, property: Property, value: [:0]const u8, ops: *std.ArrayList(Op)) !?void {
    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(gpa);
    var it: tokenizer.Tokenizer = .init(value);
    while (true) {
        const token = it.next();
        if (token.tag == .eof) break;
        try tokens.append(gpa, token);
    }
    return readOps(gpa, property, value, tokens.items, ops);
}

test "a list of counters takes each name with its integer, or the property's own" {
    const gpa = testing.allocator;
    var ops: std.ArrayList(Op) = .empty;
    defer ops.deinit(gpa);
    try testing.expect(try readAll(gpa, .counter_increment, "section chapter 2", &ops) != null);
    try testing.expectEqualSlices(Op, &.{
        .{ .name = .fromName("section"), .value = 1 },
        .{ .name = .fromName("chapter"), .value = 2 },
    }, ops.items);
    ops.clearRetainingCapacity();
    try testing.expect(try readAll(gpa, .counter_reset, "list-item -3 reversed(list-item) reversed( x ) 4", &ops) != null);
    try testing.expectEqualSlices(Op, &.{
        .{ .name = .list_item, .value = -3 },
        .{ .name = .list_item, .value = 0, .is_reversed = true, .is_counted = true },
        .{ .name = .fromName("x"), .value = 4, .is_reversed = true },
    }, ops.items);
    ops.clearRetainingCapacity();
    try testing.expect(try readAll(gpa, .counter_set, "none", &ops) != null);
    try testing.expectEqual(0, ops.items.len);
    // No reversed counter outside `counter-reset`, no fraction, and no
    // CSS-wide keyword as a name.
    try testing.expectEqual(null, try readAll(gpa, .counter_increment, "reversed(x)", &ops));
    try testing.expectEqual(null, try readAll(gpa, .counter_set, "x 1.5", &ops));
    try testing.expectEqual(null, try readAll(gpa, .counter_reset, "a inherit", &ops));
    try testing.expectEqual(0, ops.items.len);
}

test "list-style sets the type and the position, and none takes the type where no other is given" {
    const gpa = testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    const cases = [_]struct { [:0]const u8, ?ListStyle }{
        .{ "square inside", .{ .marker = .{ .style = .square }, .position = .inside } },
        .{ "inside", .{ .position = .inside } },
        .{ "none", .{ .marker = .{ .style = .none } } },
        .{ "none none", .{ .marker = .{ .style = .none } } },
        .{ "url(a.png) none", .{ .marker = .{ .style = .none } } },
        .{ "upper-roman none", .{ .marker = .{ .style = .upper_roman } } },
        .{ "inside outside", null },
        .{ "none none none", null },
    };
    for (cases) |case| {
        var tokens: std.ArrayList(Token) = .empty;
        defer tokens.deinit(gpa);
        var it: tokenizer.Tokenizer = .init(case[0]);
        while (true) {
            const token = it.next();
            if (token.tag == .eof) break;
            try tokens.append(gpa, token);
        }
        try testing.expectEqual(case[1], try ListStyle.read(gpa, case[0], tokens.items, &bytes));
    }
    const tokens = [_]Token{.{ .tag = .string, .loc = .{ .start = 0, .end = 7 } }};
    const dash = (try readMarker(gpa, "\"\\2014\"", &tokens, &bytes)).?;
    try testing.expectEqualStrings("\u{2014}", bytes.items[dash.string.start..dash.string.end]);
}
