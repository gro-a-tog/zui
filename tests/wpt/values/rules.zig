//! What zui's parser makes of a selector or of an at-rule that a page asks
//! about: whether it takes it, and whether two of them are the same, by the
//! names they hold and not by where those stand. Modelled on std/zig/Ast/Render.zig,
//! which writes a tree again without the spaces it was read with.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const zui = @import("zui");
const css = zui.css;
const selector = css.selector;
const Token = css.tokenizer.Token;
const Tokenizer = css.tokenizer.Tokenizer;

/// What zui does with a selector.
pub const Taken = union(enum) {
    refused,
    /// The name of the part that zui reads and that no element has.
    unanswered: []const u8,
    answered,
};

/// What zui does with `text` as the selector list of a rule.
pub fn takes(arena: Allocator, text: []const u8) Allocator.Error!Taken {
    const source = try arena.dupeSentinel(u8, text, 0);
    var unanswered: ?[]const u8 = null;
    for (try partsOf(arena, source) orelse return .refused) |part| switch (part) {
        .pseudo_class => |pseudo| {
            // A vendor's name that zui keeps is one that it does not know.
            if (pseudo.kind == .vendor) return .refused;
            if (!css.match.Index.isAnswered(pseudo.kind)) unanswered = pseudo.name.slice(source);
        },
        .pseudo_element => |pseudo| switch (pseudo.kind) {
            .vendor => return .refused,
            .before, .after, .marker, .first_line, .first_letter, .placeholder, .selection, .backdrop => {},
            else => unanswered = pseudo.name.slice(source),
        },
        else => {},
    };
    return if (unanswered) |name| .{ .unanswered = name } else .answered;
}

/// Whether two texts that zui takes are one selector list.
pub fn isSameSelector(arena: Allocator, a: []const u8, b: []const u8) Allocator.Error!bool {
    const x = try words(arena, a) orelse return false;
    return std.mem.eql(u8, x, try words(arena, b) orelse return false);
}

fn partsOf(arena: Allocator, source: [:0]const u8) Allocator.Error!?[]const selector.Part {
    var parts: selector.Buffer(selector.Part) = .{ .items = try arena.alloc(selector.Part, source.len + 8) };
    const loc: Token.Loc = .{ .start = 0, .end = @intCast(source.len) };
    _ = selector.parseList(source, loc, .complex, &parts, null) catch return null;
    return parts.items[0..parts.len];
}

/// The selector list `text` in words, or null where zui takes no such one.
fn words(arena: Allocator, text: []const u8) Allocator.Error!?[]const u8 {
    const source = try arena.dupeSentinel(u8, text, 0);
    const parts = try partsOf(arena, source) orelse return null;
    var out: Writer.Allocating = .init(arena);
    for (parts, 0..) |part, i| {
        // `*.a` is `.a` (selectors-4 §universal-selector).
        if (part == .type and part.type.name.start == part.type.name.end and part.type.namespace != .none and part.type.namespace != .prefix and i + 1 < parts.len) switch (parts[i + 1]) {
            .id, .class, .attribute, .pseudo_class, .pseudo_element => continue,
            else => {},
        };
        writePart(&out.writer, arena, source, part) catch return error.OutOfMemory;
    }
    return out.written();
}

fn writePart(out: *Writer, arena: Allocator, source: [:0]const u8, part: selector.Part) error{ WriteFailed, OutOfMemory }!void {
    try out.print("{t}", .{part});
    switch (part) {
        // What a forgiving list drops it leaves out of its text too.
        .complex, .nesting => {},
        .combinator => |combinator| try out.print(" {t}", .{combinator}),
        .type => |of| {
            // The page of a check names no default namespace, so that no prefix
            // is every one (selectors-4 §type-nmsp).
            if (of.namespace != .any) try writeNamespace(out, source, of.namespace);
            try writeName(out, of.name.slice(source));
        },
        .id, .class => |name| try writeName(out, name.slice(source)),
        .attribute => |attribute| {
            // No prefix and an empty one are the same for an attribute.
            if (attribute.namespace != .none) try writeNamespace(out, source, attribute.namespace);
            try writeName(out, attribute.name.slice(source));
            try out.print(" {t} {t}", .{ attribute.matcher, attribute.case });
            try writeName(out, std.mem.trim(u8, attribute.value.slice(source), "\"'"));
        },
        inline .pseudo_class, .pseudo_element => |pseudo| {
            try out.print(" {t} {d} {d}", .{ pseudo.kind, pseudo.nth.a, pseudo.nth.b });
            // The parts that follow say what a list holds.
            if (pseudo.kind.argument()) |argument| if (argument == .raw) try writeTokens(out, arena, pseudo.argument.slice(source));
        },
    }
    try out.writeAll(";");
}

fn writeNamespace(out: *Writer, source: [:0]const u8, namespace: selector.Namespace) Writer.Error!void {
    switch (namespace) {
        .default => {},
        .any, .none => try out.print(" {t}|", .{namespace}),
        .prefix => |prefix| {
            try writeName(out, prefix.slice(source));
            try out.writeAll("|");
        },
    }
}

/// Writes `name` with its escapes undone (CSS Syntax Level 3
/// §consume-escaped-code-point).
fn writeName(out: *Writer, name: []const u8) Writer.Error!void {
    try out.writeAll(" ");
    var i: usize = 0;
    while (i < name.len) {
        if (name[i] != '\\' or i + 1 == name.len) {
            try out.writeByte(name[i]);
            i += 1;
            continue;
        }
        i += 1;
        const start = i;
        while (i < name.len and i - start < 6 and std.ascii.isHex(name[i])) i += 1;
        if (i == start) {
            try out.writeByte(name[i]);
            i += 1;
            continue;
        }
        const code = std.fmt.parseInt(u21, name[start..i], 16) catch 0xfffd;
        var bytes: [4]u8 = undefined;
        const valid: u21 = if (code == 0 or !std.unicode.utf8ValidCodepoint(code)) 0xfffd else code;
        try out.writeAll(bytes[0 .. std.unicode.utf8Encode(valid, &bytes) catch unreachable]);
        if (i < name.len and std.ascii.isWhitespace(name[i])) i += 1;
    }
}

/// Writes the tokens of `text`, with no space where it says nothing.
fn writeTokens(out: *Writer, arena: Allocator, text: []const u8) error{ WriteFailed, OutOfMemory }!void {
    var tokenizer: Tokenizer = .init(try arena.dupeSentinel(u8, text, 0));
    while (true) {
        const token = nextToken(&tokenizer);
        if (token.tag == .eof) return;
        if (token.tag != .comma) try writeName(out, std.mem.trim(u8, token.loc.slice(text), "\"'"));
    }
}

/// Whether zui keeps the rule that `text` is, whatever it drops inside it.
pub fn isRule(arena: Allocator, text: []const u8) Allocator.Error!bool {
    const sheet: css.Sheet = try .parseRecovering(arena, try arena.dupeSentinel(u8, text, 0));
    return sheet.rules.len != 0;
}

/// Whether two texts are the same tokens, but for spaces and the case of
/// letters.
pub fn isSameRule(arena: Allocator, a: []const u8, b: []const u8) Allocator.Error!bool {
    var x: Tokenizer = .init(try arena.dupeSentinel(u8, a, 0));
    var y: Tokenizer = .init(try arena.dupeSentinel(u8, b, 0));
    while (true) {
        const p = nextToken(&x);
        const q = nextToken(&y);
        if (p.tag != q.tag) return false;
        if (p.tag == .eof) return true;
        if (!std.ascii.eqlIgnoreCase(p.loc.slice(a), q.loc.slice(b))) return false;
    }
}

fn nextToken(tokenizer: *Tokenizer) Token {
    while (true) {
        const token = tokenizer.next();
        if (token.tag != .whitespace) return token;
    }
}

test takes {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ "a > .b", ":is(a, b)", "::before", "[a|='b' i]", ":nth-child(2n + 1 of p)" }) |text| try std.testing.expectEqual(.answered, try takes(arena, text));
    for ([_][]const u8{ "a >", ":zui-none", "a..b", ":not()", "::-webkit-scrollbar" }) |text| try std.testing.expectEqual(.refused, try takes(arena, text));
    try std.testing.expectEqualStrings("stalled", (try takes(arena, "video:stalled")).unanswered);
}

test isRule {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expect(try isRule(arena, "@layer a, b;"));
    try std.testing.expect(!try isRule(arena, "@layer a b;"));
    try std.testing.expect(try isRule(arena, "@position-try --a { none }"));
    try std.testing.expect(try isSameRule(arena, "@layer a,b;", "@layer a, b;"));
    try std.testing.expect(!try isSameRule(arena, "@layer a;", "@layer a, b;"));
}

test isSameSelector {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expect(try isSameSelector(arena, "a>b", "a > b"));
    try std.testing.expect(try isSameSelector(arena, ":nth-child(even)", ":nth-child(2n)"));
    try std.testing.expect(try isSameSelector(arena, "[a=b]", "[a=\"b\"]"));
    try std.testing.expect(try isSameSelector(arena, "*::before", "::before"));
    try std.testing.expect(try isSameSelector(arena, ":has(*|*)", ":has(*)"));
    try std.testing.expect(!try isSameSelector(arena, ":has(|*)", ":has(*)"));
    try std.testing.expect(!try isSameSelector(arena, "[*|a]", "[a]"));
    try std.testing.expect(try isSameSelector(arena, "::highlight(\\31\\32)", "::highlight(\\31 2)"));
    try std.testing.expect(!try isSameSelector(arena, "a b", "a > b"));
    try std.testing.expect(!try isSameSelector(arena, ".a", "#a"));
    try std.testing.expect(!try isSameSelector(arena, ":is(a, b)", ":is(a)"));
}
