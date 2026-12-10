//! What a browser does with a sheet that is not valid CSS, done before zui
//! reads it. zui refuses a whole sheet at its first parse error, a property
//! it does not define, or a selector it cannot read (`src/css/parser.zig`),
//! where CSS Syntax Level 3 drops only the declaration or the rule that
//! holds the error and reads on. Many reference tests put such a rule in on
//! purpose, to show that it changes nothing.
//!
//! `recover` parses the sheet with zui's parser, and at each error cuts out
//! the declaration or rule around it, or closes what the end of the sheet
//! left open, as section 5 of CSS Syntax Level 3 does, then parses again.
//! Each cut is one `Drop`, which the report counts, since a drop of a rule
//! a browser keeps, such as one with a property zui does not know, is a gap
//! of zui's.
//!
//! The search for the item around an error follows `findNextContainerMember`
//! and `findNextStmt` of `std/zig/Parse.zig`: a walk over the tokens that
//! counts the brackets it is inside and stops where an item of the level it
//! started at ends.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Diagnostics = zui.css.Diagnostics;
const tokenizer = zui.css.tokenizer;
const Token = tokenizer.Token;

/// How many errors one sheet may recover from before it is given up, which
/// ends a recovery that would not finish.
pub const max_drops = 512;

/// One error that recovery cut out of a sheet.
pub const Drop = struct {
    tag: Diagnostics.Tag,
    /// The bytes the error was about, which the caller owns once
    /// `recover` returns them.
    lexeme: []const u8,
};

pub const Error = Allocator.Error || error{TooManyErrors};

/// Returns `source` with every error zui's parser finds cut out, as a
/// browser drops it, so that zui reads the rest. Appends a `Drop` to
/// `drops` for each error, whose lexeme it allocates with `gpa`.
pub fn recover(gpa: Allocator, source: []const u8, drops: *std.ArrayList(Drop)) Error![:0]u8 {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.appendSlice(gpa, source);
    for (0..max_drops) |_| {
        try text.append(gpa, 0);
        const sentinel: [:0]const u8 = text.items[0 .. text.items.len - 1 :0];
        var diagnostics: Diagnostics = .{ .source = sentinel };
        var counts: zui.css.parser.Storage = .{};
        const result = zui.css.parser.parse(sentinel, &counts, &diagnostics);
        text.items.len -= 1;
        result catch {
            const loc = clamp(diagnostics.loc, text.items.len);
            const lexeme = try gpa.dupe(u8, text.items[loc.start..loc.end]);
            errdefer gpa.free(lexeme);
            try drops.append(gpa, .{ .tag = diagnostics.tag, .lexeme = lexeme });
            try repair(gpa, &text, diagnostics.tag, loc);
            continue;
        };
        return text.toOwnedSliceSentinel(gpa, 0);
    }
    return error.TooManyErrors;
}

fn clamp(loc: Token.Loc, len: usize) Token.Loc {
    const end: u32 = @intCast(@min(loc.end, len));
    return .{ .start = @min(loc.start, end), .end = end };
}

/// Changes `text` so that the error `tag` at `loc` is gone.
fn repair(gpa: Allocator, text: *std.ArrayList(u8), tag: Diagnostics.Tag, loc: Token.Loc) Allocator.Error!void {
    switch (tag) {
        // The end of the sheet closes a comment, a string, a url, a block
        // or a function that it cuts off (CSS Syntax Level 3 §4.3, §5.4).
        .unterminated_comment => try text.appendSlice(gpa, "*/"),
        .unterminated_string => try text.append(gpa, text.items[loc.start]),
        .unterminated_url => try text.append(gpa, ')'),
        .eof_in_escape => text.items.len -= 1,
        .eof_in_block => try closeOpen(gpa, text),
        // A `}` that closes nothing at the top of a sheet starts a rule
        // whose prelude never ends, which drops it alone.
        .unexpected_r_brace => replace(text, loc),
        // Everything else drops the declaration or the rule it is in.
        else => {
            const item = try itemAround(gpa, text.items, loc.start);
            replace(text, item);
        },
    }
}

/// Replaces the bytes of `loc` with one space, so that the tokens on either
/// side stay apart.
fn replace(text: *std.ArrayList(u8), loc: Token.Loc) void {
    if (loc.end == loc.start) {
        // An error with no bytes, at the end of the sheet: drop the last
        // byte, so that each repair shortens the sheet.
        if (text.items.len != 0) text.items.len -= 1;
        return;
    }
    text.replaceRangeAssumeCapacity(loc.start, loc.end - loc.start, " ");
}

/// Tokenizes `text`, which the tokenizer needs to end in a 0.
fn tokenize(gpa: Allocator, text: []const u8) Allocator.Error!std.ArrayList(Token) {
    const copy = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(copy);
    var tokens: std.ArrayList(Token) = .empty;
    errdefer tokens.deinit(gpa);
    var t: tokenizer.Tokenizer = .init(copy);
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        try tokens.append(gpa, token);
    }
    return tokens;
}

/// Appends the closing bracket of every block and function the end of
/// `text` leaves open, innermost first.
fn closeOpen(gpa: Allocator, text: *std.ArrayList(u8)) Allocator.Error!void {
    var tokens = try tokenize(gpa, text.items);
    defer tokens.deinit(gpa);
    var open: std.ArrayList(u8) = .empty;
    defer open.deinit(gpa);
    for (tokens.items) |token| switch (token.tag) {
        .l_brace => try open.append(gpa, '}'),
        .l_paren, .function => try open.append(gpa, ')'),
        .l_bracket => try open.append(gpa, ']'),
        .r_brace, .r_paren, .r_bracket => {
            if (open.items.len != 0) open.items.len -= 1;
        },
        else => {},
    };
    std.mem.reverse(u8, open.items);
    try text.appendSlice(gpa, open.items);
    // A sheet that ends inside a block with nothing open is cut off inside
    // a rule's prelude, which the parser reports as a block it cannot see.
    if (open.items.len == 0 and text.items.len != 0) text.items.len -= 1;
}

/// A block's place in a walk over the tokens.
const Frame = struct {
    /// The byte that closes it: `}` for a block, `)` or `]` otherwise.
    closer: u8,
    /// Whether the block holds rules alone, as the top of the sheet and
    /// `@media` do, where a `;` ends no style rule.
    is_rules: bool,
    /// The token that starts the item the walk is in, or null between
    /// two items.
    item: ?usize = null,
};

/// The at-rules whose blocks hold rules, not declarations.
const rule_blocks = std.StaticStringMap(void).initComptime(.{
    .{"@media"},          .{"@supports"},       .{"@layer"},
    .{"@container"},      .{"@document"},       .{"@scope"},
    .{"@starting-style"}, .{"@keyframes"},      .{"@-webkit-keyframes"},
    .{"@-moz-document"},  .{"@-moz-keyframes"},
});

/// The bytes of the declaration or rule that holds byte `offset` of
/// `text`: from its first token to the `;` that ends it, or to the `}`
/// that closes its block.
fn itemAround(gpa: Allocator, text: []const u8, offset: u32) Allocator.Error!Token.Loc {
    var tokens = try tokenize(gpa, text);
    defer tokens.deinit(gpa);
    const items = tokens.items;
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .closer = '}', .is_rules = true });

    // The walk to the token at `offset`, which keeps the start of the item
    // of each block it is inside.
    var at: usize = 0;
    while (at < items.len and items[at].loc.end <= offset) : (at += 1) {
        try step(gpa, &stack, text, items, at);
    }
    const block = innermostBlock(stack.items);
    const start = block.item orelse at;
    if (start >= items.len) return .{ .start = @intCast(@min(offset, text.len)), .end = @intCast(text.len) };
    const is_at_rule = items[start].tag == .at_keyword;
    const ends_at_semicolon = !block.is_rules or is_at_rule;

    // The walk from the item's start to its end.
    var depth: u32 = 0;
    var i = start;
    while (i < items.len) : (i += 1) {
        const token = items[i];
        switch (token.tag) {
            .l_brace, .l_paren, .l_bracket, .function => depth += 1,
            .r_paren, .r_bracket => depth -|= 1,
            .r_brace => {
                if (depth == 0) return .{ .start = items[start].loc.start, .end = token.loc.start };
                depth -= 1;
                if (depth == 0) return .{ .start = items[start].loc.start, .end = token.loc.end };
            },
            .semicolon => if (depth == 0 and ends_at_semicolon) {
                return .{ .start = items[start].loc.start, .end = token.loc.end };
            },
            else => {},
        }
    }
    return .{ .start = items[start].loc.start, .end = @intCast(text.len) };
}

fn innermostBlock(stack: []Frame) *Frame {
    var i = stack.len;
    while (i > 1) {
        i -= 1;
        if (stack[i].closer == '}') return &stack[i];
    }
    return &stack[0];
}

/// Moves the walk over token `i`.
fn step(gpa: Allocator, stack: *std.ArrayList(Frame), text: []const u8, items: []const Token, i: usize) Allocator.Error!void {
    const token = items[i];
    const top = &stack.items[stack.items.len - 1];
    const block = innermostBlock(stack.items);
    if (top == block and block.item == null) switch (token.tag) {
        .whitespace, .cdo, .cdc, .semicolon, .r_brace => {},
        else => block.item = i,
    };
    switch (token.tag) {
        .l_brace => {
            const opener = if (top == block) block.item else null;
            const is_rules = if (opener) |o|
                items[o].tag == .at_keyword and isRuleBlock(items[o].loc.slice(text))
            else
                false;
            try stack.append(gpa, .{ .closer = '}', .is_rules = is_rules });
        },
        .l_paren, .function => try stack.append(gpa, .{ .closer = ')', .is_rules = false }),
        .l_bracket => try stack.append(gpa, .{ .closer = ']', .is_rules = false }),
        .r_paren, .r_bracket => {
            if (stack.items.len > 1 and top.closer != '}') stack.items.len -= 1;
        },
        .r_brace => {
            // Pops to the block it closes, and ends the item that opened it.
            while (stack.items.len > 1) {
                const popped = stack.pop().?;
                if (popped.closer == '}') break;
            }
            innermostBlock(stack.items).item = null;
        },
        .semicolon => if (top == block) {
            const is_at_rule = if (block.item) |o| items[o].tag == .at_keyword else false;
            if (!block.is_rules or is_at_rule) block.item = null;
        },
        else => {},
    }
}

/// Whether the at-rule `name` has a block of rules, in any case.
fn isRuleBlock(name: []const u8) bool {
    var buffer: [32]u8 = undefined;
    if (name.len > buffer.len) return false;
    std.ascii.lowerString(buffer[0..name.len], name);
    return rule_blocks.has(buffer[0..name.len]);
}

fn expectRecovered(source: []const u8, expected: []const u8, tags: []const Diagnostics.Tag) !void {
    const gpa = std.testing.allocator;
    var drops: std.ArrayList(Drop) = .empty;
    defer {
        for (drops.items) |drop| gpa.free(drop.lexeme);
        drops.deinit(gpa);
    }
    const recovered = try recover(gpa, source, &drops);
    defer gpa.free(recovered);
    try std.testing.expectEqualStrings(expected, recovered);
    try std.testing.expectEqual(tags.len, drops.items.len);
    for (tags, drops.items) |tag, drop| try std.testing.expectEqual(tag, drop.tag);
}

test "a valid sheet comes back as it is" {
    try expectRecovered("p { color: red }", "p { color: red }", &.{});
}

test "an unknown property drops its declaration alone" {
    try expectRecovered("p { colour: red; color: green }", "p {   color: green }", &.{.unknown_property});
    try expectRecovered("p { color: green; colour: red }", "p { color: green;  }", &.{.unknown_property});
}

test "a selector zui cannot read drops its rule alone" {
    try expectRecovered("p:frobnicate { color: red } div { color: green }", "  div { color: green }", &.{.unknown_pseudo_class});
}

test "a rule nested in an at-rule drops alone" {
    try expectRecovered("@media all { p:frobnicate { color: red } div { color: green } }", "@media all {   div { color: green } }", &.{.unknown_pseudo_class});
}

test "the end of the sheet closes what it left open" {
    try expectRecovered("p { color: green", "p { color: green}", &.{.eof_in_block});
    try expectRecovered("p { color: green } /* end", "p { color: green } /* end*/", &.{.unterminated_comment});
}

test "an unknown at-rule drops with its block" {
    try expectRecovered("@frobnicate x { p { color: red } } div { color: green }", "  div { color: green }", &.{.unknown_at_rule});
}
