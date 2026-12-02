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
//! - A `unicode_range` token comes only while `has_unicode_ranges` is set,
//!   as the specification's "unicode ranges allowed" flag. The parser sets
//!   it for the value of a `unicode-range` descriptor, section 5.5.11.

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
    /// of a `url` all of `url(...)`, of a `dimension` the number and its
    /// unit, and of a `unicode_range` all of `U+...`, which `unicodeRange`
    /// reads.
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
        unicode_range,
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
    /// Whether `U+` and a hex digit or a `?` start a `unicode_range` token
    /// rather than an ident, as in the value of `unicode-range`.
    has_unicode_ranges: bool = false,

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
                if (t.isIdentAt(1) or isValidEscape(t.at(1), t.at(2))) {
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
            'U', 'u' => if (t.has_unicode_ranges and t.wouldStartUnicodeRange())
                t.consumeUnicodeRange()
            else
                .{ t.consumeIdentLike(), .{} },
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

    /// Whether the code point `offset` places ahead is an ident-start code
    /// point. A NUL inside the buffer is one, since preprocessing makes it
    /// U+FFFD.
    fn isIdentStartAt(t: *const Tokenizer, offset: u32) bool {
        const c = t.at(offset);
        return isIdentStart(c) or (c == 0 and t.index + offset < t.limit);
    }

    /// Whether the code point `offset` places ahead is an ident code point.
    fn isIdentAt(t: *const Tokenizer, offset: u32) bool {
        const c = t.at(offset);
        return isIdent(c) or (c == 0 and t.index + offset < t.limit);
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
        return switch (t.at(offset)) {
            '-' => t.isIdentStartAt(offset + 1) or t.at(offset + 1) == '-' or isValidEscape(t.at(offset + 1), t.at(offset + 2)),
            '\\' => isValidEscape('\\', t.at(offset + 1)),
            else => t.isIdentStartAt(offset),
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

    /// Section 4.3.11.
    fn wouldStartUnicodeRange(t: *const Tokenizer) bool {
        return t.at(1) == '+' and (t.at(2) == '?' or isHex(t.at(2)));
    }

    /// Section 4.3.12. It consumes the name of an ident, a function, an
    /// at-keyword or a hash.
    fn consumeIdentSequence(t: *Tokenizer) void {
        while (true) {
            const c = t.at(0);
            if (t.isIdentAt(0)) {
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

    /// Section 4.3.13. It returns whether the number is an integer.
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
        // The name is compared with its escapes decoded, so `u\72l(` opens a url.
        if (!eqlKeyword(t.buffer[start .. t.index - 1], "url")) return .function;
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

    /// Section 4.3.14. `unicodeRange` reads the range back from the bytes.
    fn consumeUnicodeRange(t: *Tokenizer) struct { Token.Tag, Token.Flags } {
        t.index += 2;
        var digits: u32 = 0;
        while (digits < 6 and isHex(t.at(0))) : (digits += 1) t.index += 1;
        var has_wildcard = false;
        while (digits < 6 and t.at(0) == '?') : (digits += 1) {
            t.index += 1;
            has_wildcard = true;
        }
        if (!has_wildcard and t.at(0) == '-' and isHex(t.at(1))) {
            t.index += 1;
            digits = 0;
            while (digits < 6 and isHex(t.at(0))) : (digits += 1) t.index += 1;
        }
        return .{ .unicode_range, .{} };
    }

    /// Section 4.3.15.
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

/// The length of the number at the start of `source`, by section 4.3.13:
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

/// The value of a number, percentage or dimension token, by the last step
/// of section 4.3.13. `text` is the token's range.
pub fn numberValue(text: []const u8) f64 {
    return std.fmt.parseFloat(f64, text[0..numberLength(text)]) catch unreachable;
}

/// The unit of a dimension token, with any escapes left in. `text` is the
/// token's range.
pub fn unit(text: []const u8) []const u8 {
    return text[numberLength(text)..];
}

/// The code points a `unicode_range` token covers, both ends included. The
/// range is empty when `end` is below `start`.
pub const UnicodeRange = struct {
    start: u32,
    end: u32,
};

/// The range of a `unicode_range` token, by section 4.3.14: a `?` stands
/// for any hex digit. `text` is the token's range.
pub fn unicodeRange(text: []const u8) UnicodeRange {
    var i: usize = 2;
    var low: u32 = 0;
    var high: u32 = 0;
    while (i < text.len and (isHex(text[i]) or text[i] == '?')) : (i += 1) {
        const digit: u32 = if (text[i] == '?') 0 else std.fmt.charToDigit(text[i], 16) catch unreachable;
        low = low * 16 + digit;
        high = high * 16 + (if (text[i] == '?') 0xf else digit);
    }
    if (i < text.len and text[i] == '-') {
        high = std.fmt.parseInt(u32, text[i + 1 ..], 16) catch unreachable;
    }
    return .{ .start = low, .end = high };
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

/// The tokens of a source, in a form the compiler can build, so that a test
/// compares a run in the compiler with one at run time.
const Lexed = struct {
    tags: [max]Token.Tag = undefined,
    flags: [max]Token.Flags = undefined,
    len: usize = 0,
    /// Where the eof token starts, which is the end of the buffer.
    end: u32 = 0,
    problem: ?Problem = null,

    const max = 64;

    fn init(source: [:0]const u8, has_unicode_ranges: bool) Lexed {
        var tokenizer: Tokenizer = .init(source);
        tokenizer.has_unicode_ranges = has_unicode_ranges;
        var lexed: Lexed = .{};
        while (lexed.len < max) {
            const token = tokenizer.next();
            if (token.tag == .eof) {
                lexed.end = token.loc.start;
                break;
            }
            lexed.tags[lexed.len] = token.tag;
            lexed.flags[lexed.len] = token.flags;
            lexed.len += 1;
        }
        lexed.problem = tokenizer.problem;
        return lexed;
    }

    /// Tokenizes `source` in the compiler and at run time.
    fn both(comptime source: [:0]const u8, comptime has_unicode_ranges: bool) [2]Lexed {
        const compiled = comptime compiled: {
            @setEvalBranchQuota(20_000 + 500 * source.len);
            break :compiled Lexed.init(source, has_unicode_ranges);
        };
        return .{ compiled, .init(source, has_unicode_ranges) };
    }
};

/// Checks that `source` gives the tags `expected` and no parse error, in
/// the compiler and at run time.
fn testTokenize(comptime source: [:0]const u8, expected: []const Token.Tag) !void {
    try testTokenizeAs(source, false, expected, null);
}

fn testTokenizeAs(comptime source: [:0]const u8, comptime has_unicode_ranges: bool, expected: []const Token.Tag, problem: ?Problem) !void {
    for (Lexed.both(source, has_unicode_ranges)) |lexed| {
        try std.testing.expectEqualSlices(Token.Tag, expected, lexed.tags[0..lexed.len]);
        try std.testing.expectEqual(source.len, lexed.end);
        try std.testing.expectEqual(problem, lexed.problem);
    }
}

fn expectProblem(tag: Problem.Tag, offset: u32, comptime source: [:0]const u8) !void {
    for (Lexed.both(source, false)) |lexed| {
        try std.testing.expectEqual(Problem{ .tag = tag, .offset = offset }, lexed.problem);
    }
}

/// Checks the flags of the first token of `source`.
fn expectFlags(expected: Token.Flags, comptime source: [:0]const u8) !void {
    for (Lexed.both(source, false)) |lexed| {
        try std.testing.expectEqual(expected, lexed.flags[0]);
    }
}

fn expectNumber(expected: f64, comptime text: []const u8) !void {
    try std.testing.expectEqual(expected, comptime numberValue(text));
    try std.testing.expectEqual(expected, numberValue(text));
}

/// Checks that the name `raw` decodes to `name`, in the compiler and at run time.
fn expectName(comptime name: []const u8, comptime raw: []const u8) !void {
    try std.testing.expect(comptime eqlName(raw, name));
    try std.testing.expect(eqlName(raw, name));
}

fn expectCodePoints(expected: []const u21, comptime raw: []const u8) !void {
    const decode = struct {
        fn decode(text: []const u8) struct { [16]u21, usize } {
            var out: [16]u21 = undefined;
            var len: usize = 0;
            var it: CodePoints = .{ .raw = text };
            while (it.next()) |c| : (len += 1) out[len] = c;
            return .{ out, len };
        }
    }.decode;
    const compiled, const compiled_len = comptime decode(raw);
    const run, const run_len = decode(raw);
    try std.testing.expectEqualSlices(u21, expected, compiled[0..compiled_len]);
    try std.testing.expectEqualSlices(u21, expected, run[0..run_len]);
}

fn expectRange(start: u32, end: u32, comptime text: []const u8) !void {
    try std.testing.expectEqual(UnicodeRange{ .start = start, .end = end }, comptime unicodeRange(text));
    try std.testing.expectEqual(UnicodeRange{ .start = start, .end = end }, unicodeRange(text));
}

test "a rule" {
    try testTokenize(".card:hover{padding:8px 12px}", &.{
        .delim,   .ident, .colon,     .ident,      .l_brace,
        .ident,   .colon, .dimension, .whitespace, .dimension,
        .r_brace,
    });
}

/// One source for each token kind of section 4, and what it gives.
const Sample = struct {
    tag: Token.Tag,
    source: [:0]const u8,
    tags: []const Token.Tag,
    has_unicode_ranges: bool = false,
    problem: ?Problem = null,
};

const samples = [_]Sample{
    .{ .tag = .ident, .source = "a", .tags = &.{.ident} },
    .{ .tag = .function, .source = "f(", .tags = &.{.function} },
    .{ .tag = .at_keyword, .source = "@a", .tags = &.{.at_keyword} },
    .{ .tag = .hash, .source = "#a", .tags = &.{.hash} },
    .{ .tag = .string, .source = "'a'", .tags = &.{.string} },
    .{ .tag = .bad_string, .source = "'a\n", .tags = &.{ .bad_string, .whitespace }, .problem = .{ .tag = .newline_in_string, .offset = 2 } },
    .{ .tag = .url, .source = "url(a)", .tags = &.{.url} },
    .{ .tag = .bad_url, .source = "url(a b)", .tags = &.{.bad_url}, .problem = .{ .tag = .bad_url, .offset = 6 } },
    .{ .tag = .delim, .source = "!", .tags = &.{.delim} },
    .{ .tag = .number, .source = "1", .tags = &.{.number} },
    .{ .tag = .percentage, .source = "1%", .tags = &.{.percentage} },
    .{ .tag = .dimension, .source = "1a", .tags = &.{.dimension} },
    .{ .tag = .unicode_range, .source = "U+1", .tags = &.{.unicode_range}, .has_unicode_ranges = true },
    .{ .tag = .whitespace, .source = " ", .tags = &.{.whitespace} },
    .{ .tag = .cdo, .source = "<!--", .tags = &.{.cdo} },
    .{ .tag = .cdc, .source = "-->", .tags = &.{.cdc} },
    .{ .tag = .colon, .source = ":", .tags = &.{.colon} },
    .{ .tag = .semicolon, .source = ";", .tags = &.{.semicolon} },
    .{ .tag = .comma, .source = ",", .tags = &.{.comma} },
    .{ .tag = .l_bracket, .source = "[", .tags = &.{.l_bracket} },
    .{ .tag = .r_bracket, .source = "]", .tags = &.{.r_bracket} },
    .{ .tag = .l_paren, .source = "(", .tags = &.{.l_paren} },
    .{ .tag = .r_paren, .source = ")", .tags = &.{.r_paren} },
    .{ .tag = .l_brace, .source = "{", .tags = &.{.l_brace} },
    .{ .tag = .r_brace, .source = "}", .tags = &.{.r_brace} },
    .{ .tag = .eof, .source = "", .tags = &.{} },
};

test "every token kind of section 4" {
    inline for (samples) |sample| {
        try testTokenizeAs(sample.source, sample.has_unicode_ranges, sample.tags, sample.problem);
    }
    // A kind added to `Token.Tag` needs a sample here.
    for (std.enums.values(Token.Tag)) |tag| {
        var count: usize = 0;
        for (samples) |sample| count += @intFromBool(sample.tag == tag);
        try std.testing.expectEqual(1, count);
    }
}

test "preprocessing makes CR, FF and CR LF newlines, and NUL U+FFFD (§3.3)" {
    try testTokenize("a\r\nb\rc\x0cd\n\te", &.{ .ident, .whitespace, .ident, .whitespace, .ident, .whitespace, .ident, .whitespace, .ident });
    // CR LF after a hex escape is one whitespace, which the escape takes.
    try testTokenize("\\41\r\nB", &.{.ident});
    try expectName("AB", "\\41\r\nB");
    // An escaped CR LF inside a string continues it.
    try testTokenize("'a\\\r\nb'", &.{.string});
    try expectProblem(.newline_in_string, 2, "'a\r\nb'");
    try expectProblem(.newline_in_string, 2, "'a\x0cb'");
    // A NUL is U+FFFD, an ident code point.
    try testTokenize("a\x00b", &.{.ident});
    try testTokenize("\x00", &.{.ident});
    try testTokenize("-\x00", &.{.ident});
    try testTokenize("#\x00", &.{.hash});
    try expectFlags(.{ .is_id = true }, "#\x00");
    try testTokenize("url(a\x00b)", &.{.url});
    try expectCodePoints(&.{ 'a', 0xfffd, 'b' }, "a\x00b");
    // The decoder drops a UTF-8 byte order mark.
    try testTokenize("\xEF\xBB\xBFa", &.{.ident});
}

test "consume a token starts each kind from its first code point (§4.3.1)" {
    try testTokenize("+1 + +a +.5", &.{ .number, .whitespace, .delim, .whitespace, .delim, .ident, .whitespace, .number });
    try testTokenize("-1 --> -a --a - -\\41", &.{ .number, .whitespace, .cdc, .whitespace, .ident, .whitespace, .ident, .whitespace, .delim, .whitespace, .ident });
    try testTokenize(".5 . .a", &.{ .number, .whitespace, .delim, .whitespace, .delim, .ident });
    try testTokenize("<!-- <!- <", &.{ .cdo, .whitespace, .delim, .delim, .delim, .whitespace, .delim });
    try testTokenize("@a @-a @--a @\\41x @ @1 @-", &.{
        .at_keyword, .whitespace, .at_keyword, .whitespace, .at_keyword, .whitespace, .at_keyword,
        .whitespace, .delim,      .whitespace, .delim,      .number,     .whitespace, .delim,
        .delim,
    });
    try testTokenize("#a #- #\\41x # #", &.{ .hash, .whitespace, .hash, .whitespace, .hash, .whitespace, .delim, .whitespace, .delim });
    try testTokenize("\\41x é日本😀 \xff _a", &.{ .ident, .whitespace, .ident, .whitespace, .ident, .whitespace, .ident });
    try testTokenize("!$%&*/=>?^|~`", &.{ .delim, .delim, .delim, .delim, .delim, .delim, .delim, .delim, .delim, .delim, .delim, .delim, .delim });
    try testTokenize("()[]{},:;", &.{ .l_paren, .r_paren, .l_bracket, .r_bracket, .l_brace, .r_brace, .comma, .colon, .semicolon });
    // A `\` before a newline is no escape outside a string: a delim and an error.
    try testTokenizeAs("\\\n", false, &.{ .delim, .whitespace }, .{ .tag = .invalid_escape, .offset = 0 });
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

test "a number in every form of consume a number (§4.3.13)" {
    try expectNumber(0, "0");
    try expectNumber(0, "+0");
    try expectNumber(-0.0, "-0");
    try expectNumber(12, "+12");
    try expectNumber(-12, "-12");
    try expectNumber(1.5, "1.5");
    try expectNumber(0.5, ".5");
    try expectNumber(0.5, "+.5");
    try expectNumber(-0.5, "-.5");
    try expectNumber(1000, "1e3");
    try expectNumber(1000, "1E3");
    try expectNumber(1000, "1e+3");
    try expectNumber(0.001, "1e-3");
    try expectNumber(1500, "1.5e3");
    try expectNumber(0.05, ".5e-1");
    inline for (.{ "1", "+1", "-1", "01", "1px", "1%" }) |integer| {
        try expectFlags(.{ .is_integer = true }, integer);
    }
    inline for (.{ "1.0", ".5", "1e0", "1E+2", "1e-2", "1.0px", "2e1px", "1.5%" }) |number| {
        try expectFlags(.{}, number);
    }
    // What does not make a fraction or an exponent is left for the next token.
    try testTokenize("1. 1e 1e+ 1..2 1e1.5", &.{
        .number, .delim, .whitespace, .dimension,  .whitespace, .dimension, .delim, .whitespace,
        .number, .delim, .number,     .whitespace, .number,     .number,
    });
}

test "numeric tokens and their units (§4.3.3)" {
    try testTokenize("1px 1% 1%% 1ex 1e-x 1--x 1-x 1\\41x 5-", &.{
        .dimension,  .whitespace, .percentage, .whitespace, .percentage, .delim,      .whitespace,
        .dimension,  .whitespace, .dimension,  .whitespace, .dimension,  .whitespace, .dimension,
        .whitespace, .dimension,  .whitespace, .number,     .delim,
    });
    try std.testing.expectEqualStrings("ex", comptime unit("1ex"));
    try std.testing.expectEqualStrings("ex", unit("1ex"));
    try std.testing.expectEqualStrings("e-x", unit("1e-x"));
    try std.testing.expectEqualStrings("--x", unit("1--x"));
    try std.testing.expectEqualStrings("x", unit("1e3x"));
    try expectNumber(1000, "1e3x");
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

test "a hash is an id when its name would start an ident (§4.3.9)" {
    inline for (.{ "#a", "#_a", "#é", "#-a", "#--", "#--a", "#-\\41", "#\\31" }) |id| {
        try expectFlags(.{ .is_id = true }, id);
    }
    inline for (.{ "#1", "#-1", "#-", "#1a" }) |unrestricted| {
        try expectFlags(.{}, unrestricted);
    }
}

test "ident sequences take every ident code point and escape (§4.3.12)" {
    try testTokenize("a-b_c9 a\\ b a\\:b -\\-x", &.{ .ident, .whitespace, .ident, .whitespace, .ident, .whitespace, .ident });
    try expectName("a b", "a\\ b");
    try expectName("--x", "-\\-x");
    try expectName("日本", "日本");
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

test "an escaped code point in every form (§4.3.7)" {
    try expectCodePoints(&.{'A'}, "\\41");
    try expectCodePoints(&.{'A'}, "\\000041");
    try expectCodePoints(&.{ 'A', '1' }, "\\0000411");
    try expectCodePoints(&.{ 'A', 'B' }, "\\41 B");
    try expectCodePoints(&.{ 'A', 'B' }, "\\41\tB");
    try expectCodePoints(&.{0x10ffff}, "\\10FFFF");
    // Zero, a surrogate and a value past U+10FFFF become U+FFFD.
    try expectCodePoints(&.{0xfffd}, "\\0");
    try expectCodePoints(&.{0xfffd}, "\\D800");
    try expectCodePoints(&.{0xfffd}, "\\110000");
    // A code point that is not a hex digit stands for itself.
    try expectCodePoints(&.{'g'}, "\\g");
    try expectCodePoints(&.{0xe9}, "\\é");
    try expectCodePoints(&.{0xfffd}, "\\");
    // A space after the six digits ends the ident, and a second one too.
    try testTokenize("\\41  B", &.{ .ident, .whitespace, .ident });
    try testTokenizeAs("a\\", false, &.{.ident}, .{ .tag = .eof_in_escape, .offset = 1 });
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

test "url( in any case and with escapes opens a url, and a quote makes it a function (§4.3.4)" {
    inline for (.{ "url(a)", "URL(a)", "uRl(a)", "u\\72l(a)", "\\75 rl(a)", "\\55\\52\\4c(a)" }) |url| {
        try testTokenize(url, &.{.url});
    }
    try testTokenize("url(\"a\")", &.{ .function, .string, .r_paren });
    try testTokenize("url(  'a')", &.{ .function, .whitespace, .string, .r_paren });
    try testTokenize("url(\n\"a\" )", &.{ .function, .whitespace, .string, .whitespace, .r_paren });
    try testTokenize("url-x(a) urlx( url (a)", &.{ .function, .ident, .r_paren, .whitespace, .function, .whitespace, .ident, .whitespace, .l_paren, .ident, .r_paren });
}

test "strings end at their own quote, and a newline makes a bad string (§4.3.5)" {
    try testTokenize("\"a'b\" 'a\"b' \"a\\\"b\" '\\'' \"\\41\" ''", &.{
        .string, .whitespace, .string, .whitespace, .string, .whitespace, .string, .whitespace, .string, .whitespace, .string,
    });
    try testTokenize("'a\\\nb' 'a\\\x0cb'", &.{ .string, .whitespace, .string });
    try testTokenizeAs("'a\nb'", false, &.{ .bad_string, .whitespace, .ident, .string }, .{ .tag = .newline_in_string, .offset = 2 });
    try testTokenizeAs("'a\rb", false, &.{ .bad_string, .whitespace, .ident }, .{ .tag = .newline_in_string, .offset = 2 });
    try testTokenizeAs("\"abc", false, &.{.string}, .{ .tag = .unterminated_string, .offset = 0 });
    // A `\` at the end does nothing, and the end cuts the string off.
    try testTokenizeAs("\"abc\\", false, &.{.string}, .{ .tag = .unterminated_string, .offset = 0 });
}

test "url tokens and the bad forms of section 4.3.6" {
    try testTokenize("url() url( ) url(a ) url(a\\)b) url(a\\ b) url(\\31)", &.{
        .url, .whitespace, .url, .whitespace, .url, .whitespace, .url, .whitespace, .url, .whitespace, .url,
    });
    inline for (.{ "url(a b)", "url(a\"b)", "url(a'b)", "url(a(b)", "url(a\x0bb)", "url(a\x7fb)", "url(a\x01b)" }) |bad| {
        try testTokenizeAs(bad, false, &.{.bad_url}, .{ .tag = .bad_url, .offset = if (bad[5] == ' ') 6 else 5 });
    }
    try testTokenizeAs("url(a\\\nb)", false, &.{.bad_url}, .{ .tag = .invalid_escape, .offset = 5 });
    // The remnants of a bad url run to a `)` that no escape hides (§4.3.15).
    try testTokenizeAs("url(a b\\)c) d", false, &.{ .bad_url, .whitespace, .ident }, .{ .tag = .bad_url, .offset = 6 });
    try testTokenizeAs("url(a b", false, &.{.bad_url}, .{ .tag = .bad_url, .offset = 6 });
    try testTokenizeAs("url(a", false, &.{.url}, .{ .tag = .unterminated_url, .offset = 0 });
    try testTokenizeAs("url(a ", false, &.{.url}, .{ .tag = .unterminated_url, .offset = 0 });
}

test "comments" {
    try testTokenize("/* a */a/**/b /* * / */", &.{ .ident, .ident, .whitespace });
}

test "comments are no tokens and no whitespace (§4.3.2)" {
    try testTokenize("/**//* a *//*/ */", &.{});
    try testTokenize("1/**/px a/**/(", &.{ .number, .ident, .whitespace, .ident, .l_paren });
    try testTokenize("/* /* */ a", &.{ .whitespace, .ident });
    try expectProblem(.unterminated_comment, 2, "a /*/");
}

test "a unicode range only where ranges are allowed (§4.3.11, §4.3.14)" {
    try testTokenizeAs("U+26 u+a5 U+0-7F U+0025-00FF U+4?? U+??????", true, &.{
        .unicode_range, .whitespace, .unicode_range, .whitespace, .unicode_range, .whitespace,
        .unicode_range, .whitespace, .unicode_range, .whitespace, .unicode_range,
    }, null);
    try expectRange(0x26, 0x26, "U+26");
    try expectRange(0xa5, 0xa5, "u+a5");
    try expectRange(0, 0x7f, "U+0-7F");
    try expectRange(0x25, 0xff, "U+0025-00FF");
    try expectRange(0x400, 0x4ff, "U+4??");
    try expectRange(0, 0xffffff, "U+??????");
    try expectRange(0x1f600, 0x1f64f, "U+1F600-1F64F");
    // Six digits at most, no end after a `?`, and `U+` alone is no range.
    try testTokenizeAs("U+1234567 U+4??-50 U+1-2-3 U+ U+-1 Up", true, &.{
        .unicode_range, .number, .whitespace, .unicode_range, .number, .whitespace, .unicode_range, .number, .whitespace,
        .ident,         .delim,  .whitespace, .ident,         .delim,  .number,     .whitespace,    .ident,
    }, null);
    // Elsewhere the same text is an ident and a number.
    try testTokenize("U+26 U+0-7F", &.{ .ident, .number, .whitespace, .ident, .number, .dimension });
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
