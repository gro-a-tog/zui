//! Splits the subset of CSS that zui reads into tokens. Modelled on
//! `std/zig/tokenizer.zig`: a `Token` is a tag and a byte range, and
//! `Tokenizer.next` walks a sentinel-terminated buffer with a labeled switch
//! over its states, so it runs at compile time as well as at run time.

const std = @import("std");

pub const Token = struct {
    tag: Tag,
    loc: Loc,

    pub const Loc = struct {
        start: usize,
        end: usize,
    };

    pub const Tag = enum {
        /// A name such as `card`, `flex-grow` or `space-between`.
        ident,
        /// A name followed at once by `(`, such as `rgb(`. The range holds
        /// the name and the parenthesis.
        function,
        /// `#` and the name after it, such as `#1e2a3b`.
        hash,
        /// A number with no unit, such as `0` or `1.5`.
        number,
        /// A number followed by `%`.
        percentage,
        /// A number followed by a unit, such as `12px`.
        dimension,
        period,
        colon,
        semicolon,
        comma,
        slash,
        l_brace,
        r_brace,
        r_paren,
        /// Any other single character, such as `>`, `*` or `[`. The parser
        /// names it in the error it reports.
        delim,
        /// A comment that never ends, or a byte that is not ASCII outside a
        /// comment.
        invalid,
        eof,
    };
};

pub const Tokenizer = struct {
    buffer: [:0]const u8,
    index: usize,

    pub fn init(buffer: [:0]const u8) Tokenizer {
        // Skip the UTF-8 BOM if present.
        return .{
            .buffer = buffer,
            .index = if (std.mem.startsWith(u8, buffer, "\xEF\xBB\xBF")) 3 else 0,
        };
    }

    const State = enum {
        start,
        slash,
        comment,
        comment_asterisk,
        minus,
        ident,
        hash,
        number,
        number_fraction,
        unit,
    };

    /// Returns the next token. An eof token is returned at the end, and on
    /// every call after it.
    pub fn next(self: *Tokenizer) Token {
        var result: Token = .{
            .tag = undefined,
            .loc = .{
                .start = self.index,
                .end = undefined,
            },
        };
        state: switch (State.start) {
            .start => switch (self.buffer[self.index]) {
                0 => {
                    if (self.index == self.buffer.len) {
                        return .{
                            .tag = .eof,
                            .loc = .{ .start = self.index, .end = self.index },
                        };
                    }
                    result.tag = .invalid;
                    self.index += 1;
                },
                ' ', '\n', '\t', '\r', '\x0c' => {
                    self.index += 1;
                    result.loc.start = self.index;
                    continue :state .start;
                },
                'a'...'z', 'A'...'Z', '_' => {
                    result.tag = .ident;
                    continue :state .ident;
                },
                '0'...'9' => {
                    result.tag = .number;
                    continue :state .number;
                },
                '-', '+' => {
                    self.index += 1;
                    continue :state .minus;
                },
                '#' => {
                    result.tag = .hash;
                    self.index += 1;
                    continue :state .hash;
                },
                '/' => {
                    self.index += 1;
                    continue :state .slash;
                },
                '.' => switch (self.buffer[self.index + 1]) {
                    '0'...'9' => {
                        result.tag = .number;
                        self.index += 1;
                        continue :state .number_fraction;
                    },
                    else => {
                        result.tag = .period;
                        self.index += 1;
                    },
                },
                ':' => {
                    result.tag = .colon;
                    self.index += 1;
                },
                ';' => {
                    result.tag = .semicolon;
                    self.index += 1;
                },
                ',' => {
                    result.tag = .comma;
                    self.index += 1;
                },
                '{' => {
                    result.tag = .l_brace;
                    self.index += 1;
                },
                '}' => {
                    result.tag = .r_brace;
                    self.index += 1;
                },
                ')' => {
                    result.tag = .r_paren;
                    self.index += 1;
                },
                0x80...0xff => {
                    result.tag = .invalid;
                    self.index += 1;
                },
                else => {
                    result.tag = .delim;
                    self.index += 1;
                },
            },
            .slash => switch (self.buffer[self.index]) {
                '*' => {
                    self.index += 1;
                    continue :state .comment;
                },
                else => result.tag = .slash,
            },
            .comment => switch (self.buffer[self.index]) {
                0 => if (self.index == self.buffer.len) {
                    result.tag = .invalid;
                } else {
                    self.index += 1;
                    continue :state .comment;
                },
                '*' => {
                    self.index += 1;
                    continue :state .comment_asterisk;
                },
                else => {
                    self.index += 1;
                    continue :state .comment;
                },
            },
            .comment_asterisk => switch (self.buffer[self.index]) {
                '/' => {
                    self.index += 1;
                    result.loc.start = self.index;
                    continue :state .start;
                },
                '*' => {
                    self.index += 1;
                    continue :state .comment_asterisk;
                },
                else => continue :state .comment,
            },
            // A sign starts a number when a digit follows it, and `-` starts
            // a name when a letter follows it, as in `-webkit-`.
            .minus => switch (self.buffer[self.index]) {
                '0'...'9' => {
                    result.tag = .number;
                    continue :state .number;
                },
                '.' => switch (self.buffer[self.index + 1]) {
                    '0'...'9' => {
                        result.tag = .number;
                        self.index += 1;
                        continue :state .number_fraction;
                    },
                    else => result.tag = .delim,
                },
                'a'...'z', 'A'...'Z', '_', '-' => if (self.buffer[result.loc.start] == '-') {
                    result.tag = .ident;
                    continue :state .ident;
                } else {
                    result.tag = .delim;
                },
                else => result.tag = .delim,
            },
            .ident => switch (self.buffer[self.index]) {
                'a'...'z', 'A'...'Z', '0'...'9', '_', '-' => {
                    self.index += 1;
                    continue :state .ident;
                },
                '(' => {
                    result.tag = .function;
                    self.index += 1;
                },
                else => {},
            },
            .hash => switch (self.buffer[self.index]) {
                'a'...'z', 'A'...'Z', '0'...'9', '_', '-' => {
                    self.index += 1;
                    continue :state .hash;
                },
                else => {},
            },
            .number => switch (self.buffer[self.index]) {
                '0'...'9' => {
                    self.index += 1;
                    continue :state .number;
                },
                '.' => switch (self.buffer[self.index + 1]) {
                    '0'...'9' => {
                        self.index += 1;
                        continue :state .number_fraction;
                    },
                    else => {},
                },
                '%' => {
                    result.tag = .percentage;
                    self.index += 1;
                },
                'a'...'z', 'A'...'Z' => {
                    result.tag = .dimension;
                    continue :state .unit;
                },
                else => {},
            },
            .number_fraction => switch (self.buffer[self.index]) {
                '0'...'9' => {
                    self.index += 1;
                    continue :state .number_fraction;
                },
                '%' => {
                    result.tag = .percentage;
                    self.index += 1;
                },
                'a'...'z', 'A'...'Z' => {
                    result.tag = .dimension;
                    continue :state .unit;
                },
                else => {},
            },
            .unit => switch (self.buffer[self.index]) {
                'a'...'z', 'A'...'Z' => {
                    self.index += 1;
                    continue :state .unit;
                },
                else => {},
            },
        }
        result.loc.end = self.index;
        return result;
    }
};

fn testTokenize(source: [:0]const u8, expected: []const Token.Tag) !void {
    var tokenizer: Tokenizer = .init(source);
    for (expected) |tag| {
        try std.testing.expectEqual(tag, tokenizer.next().tag);
    }
    const last = tokenizer.next();
    try std.testing.expectEqual(Token.Tag.eof, last.tag);
    try std.testing.expectEqual(source.len, last.loc.start);
}

test "a rule" {
    try testTokenize(".card:hover { padding: 8px 12px; width: 50%; }", &.{
        .period, .ident, .colon,      .ident,     .l_brace,
        .ident,  .colon, .dimension,  .dimension, .semicolon,
        .ident,  .colon, .percentage, .semicolon, .r_brace,
    });
}

test "colors" {
    try testTokenize("#fff rgba(1, 2, 3, .5) rgb(1 2 3 / 50%)", &.{
        .hash,     .function, .number, .comma,  .number, .comma,      .number,  .comma, .number, .r_paren,
        .function, .number,   .number, .number, .slash,  .percentage, .r_paren,
    });
}

test "names and signs" {
    try testTokenize("fit-content -webkit-box -4px +2 -.5 - > +.a", &.{ .ident, .ident, .dimension, .number, .number, .delim, .delim, .delim, .period, .ident });
}

test "comments" {
    try testTokenize("/* a */ a /* b * / */ b", &.{ .ident, .ident });
    try testTokenize("a /* never ends", &.{ .ident, .invalid });
}

test "ranges" {
    var tokenizer: Tokenizer = .init("  .a-b{");
    _ = tokenizer.next();
    const name = tokenizer.next();
    try std.testing.expectEqualStrings("a-b", tokenizer.buffer[name.loc.start..name.loc.end]);
}
