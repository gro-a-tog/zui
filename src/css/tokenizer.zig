//! Splits CSS into tokens by the algorithm of CSS Syntax Level 3, section
//! 4, "Tokenization". The shape is `std/zig/tokenizer.zig`'s: a `Token` is
//! a tag and a byte range, and `Tokenizer.next` walks a sentinel-terminated
//! buffer, so it runs at compile time as well as at run time.
//!
//! Where it departs from the specification, and why:
//!
//! - It does not preprocess the input. The specification first turns CR,
//!   CR LF and FF into LF and NUL into U+FFFD. Here every test for a newline
//!   accepts all four, and a NUL inside the buffer counts as an ident code
//!   point, which U+FFFD is. Nothing is copied.
//! - It does not decode UTF-8. Every code point from U+0080 up is an ident
//!   code point, and so is the U+FFFD a decoder would make of a bad byte, so
//!   a byte from 0x80 up is one too and the tokens come out the same.
//! - A token keeps its byte range, not its value. A name with an escape in
//!   it, such as `.a\:b`, is decoded by `CodePoints` when someone reads it,
//!   and a number by `numberValue`.
//! - A parse error does not change the tokens, as the specification says,
//!   and the first one is kept in `Tokenizer.problem` for the parser to
//!   report, since zui refuses a sheet that is not valid CSS.

const std = @import("std");

pub const Token = struct {
    tag: Tag,
    flags: Flags = .{},
    loc: Loc,

    /// A byte range into the source. A sheet is at most 4 GiB, so that a
    /// token stays 12 bytes in a parsed sheet.
    pub const Loc = struct {
        start: u32,
        end: u32,

        pub fn slice(loc: Loc, source: []const u8) []const u8 {
            return source[loc.start..loc.end];
        }
    };

    pub const Flags = bitpack struct(u8) {
        /// A hash token whose name would start an ident, which an id
        /// selector needs: `#main` but not `#1e2`.
        is_id: bool = false,
        /// A numeric token written with no fraction and no exponent.
        is_integer: bool = false,
        _: u6 = 0,
    };

    /// The token types of CSS Syntax Level 3, section 4. The range of a
    /// `function` holds its name and the `(`, of an `at_keyword` the `@` and
    /// the name, of a `hash` the `#` and the name, of a `string` the quotes,
    /// of a `url` all of `url(...)`, and of a `dimension` the number and its
    /// unit.
    pub const Tag = enum(u8) {
        ident,
        function,
        at_keyword,
        hash,
        string,
        bad_string,
        url,
        bad_url,
        delim,
        number,
        percentage,
        dimension,
        whitespace,
        cdo,
        cdc,
        colon,
        semicolon,
        comma,
        l_bracket,
        r_bracket,
        l_paren,
        r_paren,
        l_brace,
        r_brace,
        eof,
    };
};

/// A parse error of section 4, which `Tokenizer.problem` keeps.
pub const Problem = struct {
    tag: Tag,
    /// Where the error is in the source.
    offset: u32,

    pub const Tag = enum(u8) {
        /// A `/*` with no `*/` after it.
        unterminated_comment,
        /// A string that the end of the sheet cuts off.
        unterminated_string,
        /// A newline inside a string, which makes it a bad string.
        newline_in_string,
        /// A `url(` that the end of the sheet cuts off.
        unterminated_url,
        /// A quote, a `(`, a control character or a space inside an
        /// unquoted `url(...)`, which makes it a bad url.
        bad_url,
        /// A `\` followed by a newline outside a string.
        invalid_escape,
        /// A `\` at the end of the sheet.
        eof_in_escape,
    };
};

pub const Tokenizer = struct {
    buffer: [:0]const u8,
    index: u32,
    /// Where the tokens end, which is the end of the buffer unless
    /// `initRange` set it.
    limit: u32,
    /// The first parse error, if any.
    problem: ?Problem = null,

    pub fn init(buffer: [:0]const u8) Tokenizer {
        std.debug.assert(buffer.len <= std.math.maxInt(u32));
        // Skip the UTF-8 BOM if present, as the specification's decoding does.
        return .{
            .buffer = buffer,
            .index = if (std.mem.startsWith(u8, buffer, "\xEF\xBB\xBF")) 3 else 0,
            .limit = @intCast(buffer.len),
        };
    }

    /// Tokenizes only `loc` of the buffer, which must start and end between
    /// two tokens, as the prelude of a rule does.
    pub fn initRange(buffer: [:0]const u8, loc: Token.Loc) Tokenizer {
        return .{ .buffer = buffer, .index = loc.start, .limit = loc.end };
    }

    /// Returns the next token: section 4.3.1, "Consume a token". An eof
    /// token is returned at the end, and on every call after it.
    pub fn next(t: *Tokenizer) Token {
        t.consumeComments();
        const start = t.index;
        const tag: Token.Tag, const flags: Token.Flags = tag: switch (t.at(0)) {
            0 => if (t.index >= t.limit) {
                break :tag .{ .eof, .{} };
            } else {
                break :tag .{ t.consumeIdentLike(), .{} };
            },
            ' ', '\t', '\n', '\r', '\x0c' => {
                while (isWhitespace(t.at(0))) t.index += 1;
                break :tag .{ .whitespace, .{} };
            },
            '"', '\'' => .{ t.consumeString(), .{} },
            '#' => {
                if (isIdent(t.at(1)) or isValidEscape(t.at(1), t.at(2))) {
                    t.index += 1;
                    const is_id = t.wouldStartIdent(0);
                    t.consumeIdentSequence();
                    break :tag .{ .hash, .{ .is_id = is_id } };
                }
                t.index += 1;
                break :tag .{ .delim, .{} };
            },
            '(' => t.single(.l_paren),
            ')' => t.single(.r_paren),
            ',' => t.single(.comma),
            ':' => t.single(.colon),
            ';' => t.single(.semicolon),
            '[' => t.single(.l_bracket),
            ']' => t.single(.r_bracket),
            '{' => t.single(.l_brace),
            '}' => t.single(.r_brace),
            '+', '.' => if (t.wouldStartNumber()) t.consumeNumeric() else t.single(.delim),
            '-' => if (t.wouldStartNumber())
                t.consumeNumeric()
            else if (t.at(1) == '-' and t.at(2) == '>') {
                t.index += 3;
                break :tag .{ .cdc, .{} };
            } else if (t.wouldStartIdent(0))
                .{ t.consumeIdentLike(), .{} }
            else
                t.single(.delim),
            '<' => if (t.at(1) == '!' and t.at(2) == '-' and t.at(3) == '-') {
                t.index += 4;
                break :tag .{ .cdo, .{} };
            } else t.single(.delim),
            '@' => if (t.wouldStartIdent(1)) {
                t.index += 1;
                t.consumeIdentSequence();
                break :tag .{ .at_keyword, .{} };
            } else t.single(.delim),
            '\\' => if (isValidEscape(t.at(0), t.at(1)))
                .{ t.consumeIdentLike(), .{} }
            else {
                t.fail(.invalid_escape, t.index);
                break :tag t.single(.delim);
            },
            '0'...'9' => t.consumeNumeric(),
            else => |c| if (isIdentStart(c)) .{ t.consumeIdentLike(), .{} } else t.single(.delim),
        };
        return .{ .tag = tag, .flags = flags, .loc = .{ .start = start, .end = t.index } };
    }

    /// The byte `offset` places ahead, or 0 past the end.
    fn at(t: *const Tokenizer, offset: u32) u8 {
        const i = t.index + offset;
        return if (i < t.limit) t.buffer[i] else 0;
    }

    fn isEof(t: *const Tokenizer) bool {
        return t.index >= t.limit;
    }

    fn single(t: *Tokenizer, tag: Token.Tag) struct { Token.Tag, Token.Flags } {
        t.index += 1;
        return .{ tag, .{} };
    }

    fn fail(t: *Tokenizer, tag: Problem.Tag, offset: u32) void {
        if (t.problem == null) t.problem = .{ .tag = tag, .offset = offset };
    }

    /// Section 4.3.2.
    fn consumeComments(t: *Tokenizer) void {
        while (t.at(0) == '/' and t.at(1) == '*') {
            const start = t.index;
            t.index += 2;
            while (true) {
                if (t.isEof()) return t.fail(.unterminated_comment, start);
                if (t.at(0) == '*' and t.at(1) == '/') {
                    t.index += 2;
                    break;
                }
                t.index += 1;
            }
        }
    }

    /// Section 4.3.8 and 4.3.9: whether the code points `offset` places
    /// ahead and after would start an ident sequence.
    fn wouldStartIdent(t: *const Tokenizer, offset: u32) bool {
        const first = t.at(offset);
        return switch (first) {
            '-' => isIdentStart(t.at(offset + 1)) or t.at(offset + 1) == '-' or isValidEscape(t.at(offset + 1), t.at(offset + 2)),
            '\\' => isValidEscape(first, t.at(offset + 1)),
            0 => t.index + offset < t.limit,
            else => isIdentStart(first),
        };
    }

    /// Section 4.3.10.
    fn wouldStartNumber(t: *const Tokenizer) bool {
        return switch (t.at(0)) {
            '+', '-' => isDigit(t.at(1)) or (t.at(1) == '.' and isDigit(t.at(2))),
            '.' => isDigit(t.at(1)),
            else => isDigit(t.at(0)),
        };
    }

    /// Section 4.3.11. It consumes the name of an ident, a function, an
    /// at-keyword or a hash.
    fn consumeIdentSequence(t: *Tokenizer) void {
        while (true) {
            const c = t.at(0);
            if (isIdent(c) or (c == 0 and !t.isEof())) {
                t.index += 1;
            } else if (isValidEscape(c, t.at(1))) {
                t.index += 1;
                t.consumeEscape();
            } else return;
        }
    }

    /// Section 4.3.7, after the `\`.
    fn consumeEscape(t: *Tokenizer) void {
        if (t.isEof()) return t.fail(.eof_in_escape, t.index - 1);
        if (isHex(t.at(0))) {
            var digits: u32 = 0;
            while (digits < 6 and isHex(t.at(0))) : (digits += 1) t.index += 1;
            if (t.at(0) == '\r' and t.at(1) == '\n') {
                t.index += 2;
            } else if (isWhitespace(t.at(0))) t.index += 1;
        } else t.index += 1;
    }

    /// Section 4.3.3.
    fn consumeNumeric(t: *Tokenizer) struct { Token.Tag, Token.Flags } {
        const is_integer = t.consumeNumber();
        const flags: Token.Flags = .{ .is_integer = is_integer };
        if (t.wouldStartIdent(0)) {
            t.consumeIdentSequence();
            return .{ .dimension, flags };
        }
        if (t.at(0) == '%') {
            t.index += 1;
            return .{ .percentage, flags };
        }
        return .{ .number, flags };
    }

    /// Section 4.3.12. It returns whether the number is an integer.
    fn consumeNumber(t: *Tokenizer) bool {
        const len = numberLength(t.buffer[t.index..]);
        const is_integer = std.mem.findAny(u8, t.buffer[t.index..][0..len], ".eE") == null;
        t.index += @intCast(len);
        return is_integer;
    }

    /// Section 4.3.4.
    fn consumeIdentLike(t: *Tokenizer) Token.Tag {
        const start = t.index;
        t.consumeIdentSequence();
        if (t.at(0) != '(') return .ident;
        t.index += 1;
        if (!std.ascii.eqlIgnoreCase(t.buffer[start .. t.index - 1], "url")) return .function;
        var look: u32 = 0;
        while (isWhitespace(t.at(look))) look += 1;
        if (t.at(look) == '"' or t.at(look) == '\'') return .function;
        return t.consumeUrl(start);
    }

    /// Section 4.3.5.
    fn consumeString(t: *Tokenizer) Token.Tag {
        const start = t.index;
        const ending = t.at(0);
        t.index += 1;
        while (true) {
            if (t.isEof()) {
                t.fail(.unterminated_string, start);
                return .string;
            }
            const c = t.at(0);
            if (c == ending) {
                t.index += 1;
                return .string;
            }
            switch (c) {
                '\n', '\r', '\x0c' => {
                    t.fail(.newline_in_string, t.index);
                    return .bad_string;
                },
                '\\' => {
                    t.index += 1;
                    if (t.isEof()) continue;
                    if (t.at(0) == '\r' and t.at(1) == '\n') {
                        t.index += 2;
                    } else if (isNewline(t.at(0))) {
                        t.index += 1;
                    } else t.consumeEscape();
                },
                else => t.index += 1,
            }
        }
    }

    /// Section 4.3.6, after `url(`.
    fn consumeUrl(t: *Tokenizer, start: u32) Token.Tag {
        while (isWhitespace(t.at(0))) t.index += 1;
        while (true) {
            if (t.isEof()) {
                t.fail(.unterminated_url, start);
                return .url;
            }
            const c = t.at(0);
            switch (c) {
                ')' => {
                    t.index += 1;
                    return .url;
                },
                ' ', '\t', '\n', '\r', '\x0c' => {
                    while (isWhitespace(t.at(0))) t.index += 1;
                    if (t.at(0) == ')' or t.isEof()) continue;
                    t.fail(.bad_url, t.index);
                    t.consumeBadUrl();
                    return .bad_url;
                },
                '"', '\'', '(', 0x00...0x08, 0x0b, 0x0e...0x1f, 0x7f => {
                    if (c == 0 and !t.isEof()) {
                        t.index += 1;
                        continue;
                    }
                    t.fail(.bad_url, t.index);
                    t.consumeBadUrl();
                    return .bad_url;
                },
                '\\' => if (isValidEscape(c, t.at(1))) {
                    t.index += 1;
                    t.consumeEscape();
                } else {
                    t.fail(.invalid_escape, t.index);
                    t.consumeBadUrl();
                    return .bad_url;
                },
                else => t.index += 1,
            }
        }
    }

    /// Section 4.3.14.
    fn consumeBadUrl(t: *Tokenizer) void {
        while (!t.isEof()) {
            const c = t.at(0);
            if (c == ')') {
                t.index += 1;
                return;
            }
            if (isValidEscape(c, t.at(1))) {
                t.index += 1;
                t.consumeEscape();
            } else t.index += 1;
        }
    }
};

fn byteAt(source: []const u8, index: usize) u8 {
    return if (index < source.len) source[index] else 0;
}

/// The length of the number at the start of `source`, by section 4.3.12:
/// a sign, digits, a fraction, and an exponent.
pub fn numberLength(source: []const u8) usize {
    var i: usize = 0;
    if (byteAt(source, i) == '+' or byteAt(source, i) == '-') i += 1;
    while (isDigit(byteAt(source, i))) i += 1;
    if (byteAt(source, i) == '.' and isDigit(byteAt(source, i + 1))) {
        i += 2;
        while (isDigit(byteAt(source, i))) i += 1;
    }
    if (byteAt(source, i) == 'e' or byteAt(source, i) == 'E') {
        const sign: usize = if (byteAt(source, i + 1) == '+' or byteAt(source, i + 1) == '-') 1 else 0;
        if (isDigit(byteAt(source, i + 1 + sign))) {
            i += 2 + sign;
            while (isDigit(byteAt(source, i))) i += 1;
        }
    }
    return i;
}

/// The value of a number, percentage or dimension token, by section
/// 4.3.13. `text` is the token's range.
pub fn numberValue(text: []const u8) f64 {
    return std.fmt.parseFloat(f64, text[0..numberLength(text)]) catch unreachable;
}

/// The unit of a dimension token, with any escapes left in. `text` is the
/// token's range.
pub fn unit(text: []const u8) []const u8 {
    return text[numberLength(text)..];
}

/// The code points of a name with its escapes decoded, by section 4.3.7.
/// `raw` is an ident sequence as the tokenizer found it.
pub const CodePoints = struct {
    raw: []const u8,
    index: usize = 0,

    pub fn next(it: *CodePoints) ?u21 {
        if (it.index >= it.raw.len) return null;
        const c = it.raw[it.index];
        if (c == '\\') {
            it.index += 1;
            if (it.index >= it.raw.len) return 0xfffd;
            const start = it.index;
            while (it.index < it.raw.len and it.index - start < 6 and isHex(it.raw[it.index])) it.index += 1;
            if (it.index == start) return it.decodeOne();
            const value = std.fmt.parseInt(u32, it.raw[start..it.index], 16) catch unreachable;
            if (it.index < it.raw.len and isWhitespace(it.raw[it.index])) {
                const crlf = it.raw[it.index] == '\r' and byteAt(it.raw, it.index + 1) == '\n';
                it.index += if (crlf) 2 else 1;
            }
            if (value == 0 or value > 0x10ffff or (value >= 0xd800 and value <= 0xdfff)) return 0xfffd;
            return @intCast(value);
        }
        if (c == 0) {
            it.index += 1;
            return 0xfffd;
        }
        return it.decodeOne();
    }

    fn decodeOne(it: *CodePoints) u21 {
        const len = std.unicode.utf8ByteSequenceLength(it.raw[it.index]) catch {
            it.index += 1;
            return 0xfffd;
        };
        if (it.index + len > it.raw.len) {
            it.index = it.raw.len;
            return 0xfffd;
        }
        const bytes = it.raw[it.index..];
        defer it.index += len;
        return switch (len) {
            1 => bytes[0],
            2 => std.unicode.utf8Decode2(bytes[0..2].*) catch 0xfffd,
            3 => std.unicode.utf8Decode3(bytes[0..3].*) catch 0xfffd,
            else => std.unicode.utf8Decode4(bytes[0..4].*) catch 0xfffd,
        };
    }
};

fn isPlain(raw: []const u8) bool {
    return std.mem.findAny(u8, raw, "\\\x00") == null;
}

/// Whether the name `raw`, decoded, equals `keyword` in ASCII case-insensitive
/// comparison, as CSS compares its keywords. `keyword` is lowercase ASCII.
pub fn eqlKeyword(raw: []const u8, keyword: []const u8) bool {
    if (isPlain(raw)) return std.ascii.eqlIgnoreCase(raw, keyword);
    var it: CodePoints = .{ .raw = raw };
    for (keyword) |k| {
        const c = it.next() orelse return false;
        if (c > 0x7f or std.ascii.toLower(@intCast(c)) != k) return false;
    }
    return it.next() == null;
}

/// Whether the name `raw`, decoded, equals `name` exactly, as CSS compares
/// class names and ids.
pub fn eqlName(raw: []const u8, name: []const u8) bool {
    if (isPlain(raw)) return std.mem.eql(u8, raw, name);
    var it: CodePoints = .{ .raw = raw };
    var view = std.unicode.Utf8View.initUnchecked(name).iterator();
    while (view.nextCodepoint()) |expected| {
        if (it.next() != expected) return false;
    }
    return it.next() == null;
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isHex(c: u8) bool {
    return std.ascii.isHex(c);
}

fn isNewline(c: u8) bool {
    return c == '\n' or c == '\r' or c == '\x0c';
}

fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or isNewline(c);
}

/// An ident-start code point, with every byte from 0x80 up standing for a
/// non-ASCII code point.
fn isIdentStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_' or c >= 0x80;
}

fn isIdent(c: u8) bool {
    return isIdentStart(c) or isDigit(c) or c == '-';
}

/// Section 4.3.8: whether two code points are a valid escape.
fn isValidEscape(first: u8, second: u8) bool {
    return first == '\\' and !isNewline(second);
}

fn testTokenize(source: [:0]const u8, expected: []const Token.Tag) !void {
    var tokenizer: Tokenizer = .init(source);
    for (expected) |tag| {
        try std.testing.expectEqual(tag, tokenizer.next().tag);
    }
    const last = tokenizer.next();
    try std.testing.expectEqual(Token.Tag.eof, last.tag);
    try std.testing.expectEqual(source.len, last.loc.start);
    try std.testing.expectEqual(null, tokenizer.problem);
}

fn expectProblem(tag: Problem.Tag, offset: u32, source: [:0]const u8) !void {
    var tokenizer: Tokenizer = .init(source);
    while (tokenizer.next().tag != .eof) {}
    try std.testing.expectEqual(Problem{ .tag = tag, .offset = offset }, tokenizer.problem);
}

test "a rule" {
    try testTokenize(".card:hover{padding:8px 12px}", &.{
        .delim,   .ident, .colon,     .ident,      .l_brace,
        .ident,   .colon, .dimension, .whitespace, .dimension,
        .r_brace,
    });
}

test "numbers" {
    try testTokenize("1 +2 -3.5 .5 1e3 1E-2 4px 50% -.5em 1.e2", &.{
        .number,    .whitespace, .number,     .whitespace, .number,    .whitespace,
        .number,    .whitespace, .number,     .whitespace, .number,    .whitespace,
        .dimension, .whitespace, .percentage, .whitespace, .dimension, .whitespace,
        .number,    .delim,      .ident,
    });
    try std.testing.expectEqual(-0.5, numberValue("-.5em"));
    try std.testing.expectEqual(1000, numberValue("1e3"));
    try std.testing.expectEqualStrings("em", unit("-.5em"));
    // An `e` with no digit after it starts the unit.
    try std.testing.expectEqualStrings("em", unit("2em"));
    var tokenizer: Tokenizer = .init("7 7.0 7e0");
    try std.testing.expect(tokenizer.next().flags.is_integer);
    _ = tokenizer.next();
    try std.testing.expect(!tokenizer.next().flags.is_integer);
    _ = tokenizer.next();
    try std.testing.expect(!tokenizer.next().flags.is_integer);
}

test "names" {
    try testTokenize("fit-content -webkit-box --custom -- a\\:b \\31 0 é", &.{
        .ident,      .whitespace, .ident,      .whitespace, .ident,      .whitespace, .ident,
        .whitespace, .ident,      .whitespace, .ident,      .whitespace, .ident,
    });
    try testTokenize("- -1 --> <!-- @media @ @-x", &.{
        .delim,      .whitespace, .number, .whitespace, .cdc,        .whitespace, .cdo, .whitespace,
        .at_keyword, .whitespace, .delim,  .whitespace, .at_keyword,
    });
    var tokenizer: Tokenizer = .init("#main #1e2 #-");
    try std.testing.expect(tokenizer.next().flags.is_id);
    _ = tokenizer.next();
    const hash = tokenizer.next();
    try std.testing.expectEqual(Token.Tag.hash, hash.tag);
    try std.testing.expect(!hash.flags.is_id);
    _ = tokenizer.next();
    const dash = tokenizer.next();
    try std.testing.expectEqual(Token.Tag.hash, dash.tag);
    try std.testing.expect(!dash.flags.is_id);
}

test "escapes decode when read" {
    try std.testing.expect(eqlName("a\\:b", "a:b"));
    try std.testing.expect(eqlName("\\31 0", "10"));
    try std.testing.expect(eqlName("caf\\e9", "café"));
    try std.testing.expect(!eqlName("a\\:b", "a:c"));
    try std.testing.expect(eqlKeyword("MEDIA", "media"));
    try std.testing.expect(eqlKeyword("m\\65 dia", "media"));
    try std.testing.expect(!eqlKeyword("medias", "media"));
}

test "functions, strings and urls" {
    try testTokenize("rgb(1,2) url(a.png) url( \"b\" ) URL(c) 'it''s' \"a\\\"b\"", &.{
        .function,   .number,     .comma,    .number,     .r_paren, .whitespace,
        .url,        .whitespace, .function, .whitespace, .string,  .whitespace,
        .r_paren,    .whitespace, .url,      .whitespace, .string,  .string,
        .whitespace, .string,
    });
    try testTokenize("\"line\\\ncontinued\" [a] (b)", &.{
        .string, .whitespace, .l_bracket, .ident, .r_bracket, .whitespace, .l_paren, .ident, .r_paren,
    });
}

test "comments" {
    try testTokenize("/* a */a/**/b /* * / */", &.{ .ident, .ident, .whitespace });
}

test "parse errors" {
    try expectProblem(.unterminated_comment, 2, "a /* never ends");
    try expectProblem(.unterminated_string, 0, "\"never");
    try expectProblem(.newline_in_string, 2, "'a\nb'");
    try expectProblem(.unterminated_url, 0, "url(a");
    try expectProblem(.bad_url, 6, "url(a b)");
    try expectProblem(.bad_url, 5, "url(a\"b)");
    try expectProblem(.invalid_escape, 1, "a\\\nb");
    try expectProblem(.eof_in_escape, 1, "a\\");
    var tokenizer: Tokenizer = .init("url(a b) c");
    try std.testing.expectEqual(Token.Tag.bad_url, tokenizer.next().tag);
    try std.testing.expectEqual(Token.Tag.whitespace, tokenizer.next().tag);
    try std.testing.expectEqual(Token.Tag.ident, tokenizer.next().tag);
}

test "a range of the buffer" {
    var tokenizer: Tokenizer = .initRange(".a b{", .{ .start = 1, .end = 4 });
    try std.testing.expectEqual(Token.Tag.ident, tokenizer.next().tag);
    try std.testing.expectEqual(Token.Tag.whitespace, tokenizer.next().tag);
    try std.testing.expectEqual(Token.Tag.ident, tokenizer.next().tag);
    try std.testing.expectEqual(Token.Tag.eof, tokenizer.next().tag);
}

test "ranges" {
    var tokenizer: Tokenizer = .init("\xEF\xBB\xBF  @a-b{");
    _ = tokenizer.next();
    const name = tokenizer.next();
    try std.testing.expectEqualStrings("@a-b", name.loc.slice(tokenizer.buffer));
}
