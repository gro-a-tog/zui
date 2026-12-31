//! The blocks, functions and parentheses open around a token, which say what a
//! closing bracket closes (css-syntax-3 §5.5.9 and §5.5.10). It holds a limited
//! number of them and needs no memory, so that the compiler walks a sheet as a
//! running program does. `std.json.Scanner` keeps its own in a `BitStack`,
//! whose one bit does not tell three kinds apart.

const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Brackets = @This();

/// How deep blocks, functions and parentheses may nest in a sheet. What nests
/// deeper is invalid. WebKit takes 128 rules inside each other and Blink a
/// calculation 100 deep, and css-values-4 §calc-syntax asks for 32.
pub const max_depth = 256;

closers: [max_depth]Token.Tag = undefined,
len: usize = 0,

/// Takes the next token. A bracket that closes another kind than the innermost
/// open one closes nothing, except past `max_depth`, where any closes it.
pub fn next(brackets: *Brackets, tag: Token.Tag) void {
    if (closerOf(tag)) |closer| {
        if (brackets.len < max_depth) brackets.closers[brackets.len] = closer;
        brackets.len += 1;
        return;
    }
    switch (tag) {
        .r_brace, .r_bracket, .r_paren => {},
        else => return,
    }
    if (brackets.len == 0) return;
    const innermost = brackets.len - 1;
    if (innermost >= max_depth or brackets.closers[innermost] == tag) brackets.len = innermost;
}

/// What closes the block or function that `tag` opens, or null when it opens
/// none.
pub fn closerOf(tag: Token.Tag) ?Token.Tag {
    return switch (tag) {
        .l_brace => .r_brace,
        .l_bracket => .r_bracket,
        .l_paren, .function => .r_paren,
        else => null,
    };
}

/// Whether something in `tokens`, whose brackets are balanced, nests more than
/// `max_depth` deep.
pub noinline fn nestTooDeep(tokens: []const Token) bool {
    var depth: usize = 0;
    for (tokens) |token| {
        if (closerOf(token.tag) != null) {
            depth += 1;
            if (depth > max_depth) return true;
        } else switch (token.tag) {
            .r_brace, .r_bracket, .r_paren => depth -|= 1,
            else => {},
        }
    }
    return false;
}

test next {
    var brackets: Brackets = .{};
    for ([_]Token.Tag{ .function, .l_bracket, .r_paren, .r_brace }) |tag| brackets.next(tag);
    try std.testing.expectEqual(2, brackets.len);
    for ([_]Token.Tag{ .r_bracket, .ident, .r_paren, .r_paren }) |tag| brackets.next(tag);
    try std.testing.expectEqual(0, brackets.len);
    for (0..max_depth + 2) |_| brackets.next(.l_brace);
    for ([_]Token.Tag{ .r_paren, .r_bracket, .r_paren }) |tag| brackets.next(tag);
    try std.testing.expectEqual(max_depth, brackets.len);
    brackets.next(.r_brace);
    try std.testing.expectEqual(max_depth - 1, brackets.len);
}

test nestTooDeep {
    var tokens: [2 * max_depth + 2]Token = undefined;
    for (tokens[0 .. max_depth + 1]) |*token| token.* = .{ .tag = .function, .loc = undefined };
    for (tokens[max_depth + 1 ..]) |*token| token.* = .{ .tag = .r_paren, .loc = undefined };
    try std.testing.expect(nestTooDeep(&tokens));
    try std.testing.expect(!nestTooDeep(tokens[1..]));
}
