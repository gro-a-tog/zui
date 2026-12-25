//! The selectors by which a script picks elements of a page, as
//! `document.querySelectorAll` reads them (DOM §interface-parentnode), as far
//! as the tests that compare positions use them: a type, `*`, a class, an id,
//! an attribute and `:not()`, joined by combinators into lists. A selector
//! with anything else is unread. zui's own matcher stays out of it, since a
//! fault in that one could make a test compare less than it asks for.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("Document.zig");

const whitespace = " \t\n\r\x0c";

/// A list of selectors, one of which an element must match.
pub const Selector = struct {
    list: []const Complex,

    pub const ParseError = Allocator.Error || error{Unread};

    /// Reads `source`. What it returns lives in `arena` and in `source`.
    pub fn parse(arena: Allocator, source: []const u8) ParseError!Selector {
        var parser: Parser = .{ .arena = arena, .source = source };
        var list: std.ArrayList(Complex) = .empty;
        while (true) {
            try list.append(arena, try parser.complex());
            if (parser.at == source.len) return .{ .list = list.items };
            // `complex` stops at the end or at a comma.
            parser.at += 1;
        }
    }

    /// Whether element `node` of `document` matches.
    pub fn matches(selector: Selector, document: *const Document, node: Document.Index) bool {
        return for (selector.list) |complex| {
            if (complex.matchesUpTo(document, node, complex.compounds.len)) break true;
        } else false;
    }
};

/// Compounds joined by combinators, the subject last.
const Complex = struct {
    compounds: []const Compound,

    /// Whether `node` matches the first `count` compounds, the last of them
    /// itself.
    fn matchesUpTo(complex: Complex, document: *const Document, node: Document.Index, count: usize) bool {
        const compound = complex.compounds[count - 1];
        if (!compound.matches(document, node)) return false;
        if (count == 1) return true;
        var at = node;
        switch (compound.combinator) {
            .child => return complex.matchesUpTo(document, document.parent(node) orelse return false, count - 1),
            .descendant => while (document.parent(at)) |parent| : (at = parent) {
                if (complex.matchesUpTo(document, parent, count - 1)) return true;
            },
            .next => return complex.matchesUpTo(document, siblingBefore(document, node) orelse return false, count - 1),
            .later => while (siblingBefore(document, at)) |sibling| : (at = sibling) {
                if (complex.matchesUpTo(document, sibling, count - 1)) return true;
            },
        }
        return false;
    }
};

const Compound = struct {
    /// How it joins the compound before it.
    combinator: Combinator = .descendant,
    parts: []const Part,

    const Combinator = enum { descendant, child, next, later };

    const Part = union(enum) {
        any,
        type: []const u8,
        class: []const u8,
        id: []const u8,
        attribute: struct { name: []const u8, value: ?[]const u8 },
        not: []const Part,
    };

    fn matches(compound: Compound, document: *const Document, node: Document.Index) bool {
        return matchesAll(compound.parts, document, node);
    }

    fn matchesAll(parts: []const Part, document: *const Document, node: Document.Index) bool {
        for (parts) |part| {
            const is_match = switch (part) {
                .any => true,
                .type => |name| if (document.is_xml or document.namespace(node) != .html)
                    std.mem.eql(u8, document.name(node), name)
                else
                    std.ascii.eqlIgnoreCase(document.name(node), name),
                .class => |name| hasClass(document, node, name),
                .id => |name| eqlName(document, document.attribute(node, "id") orelse "", name),
                .attribute => |wanted| if (document.attribute(node, wanted.name)) |value|
                    wanted.value == null or std.mem.eql(u8, wanted.value.?, value)
                else
                    false,
                .not => |inner| !matchesAll(inner, document, node),
            };
            if (!is_match) return false;
        }
        return true;
    }

    fn hasClass(document: *const Document, node: Document.Index, name: []const u8) bool {
        var classes = std.mem.tokenizeAny(u8, document.attribute(node, "class") orelse return false, whitespace);
        while (classes.next()) |class| if (eqlName(document, class, name)) return true;
        return false;
    }

    /// Whether two classes or ids are the same, whose case counts except in
    /// quirks mode (Selectors Level 4 §class-html, §id-selectors).
    fn eqlName(document: *const Document, a: []const u8, b: []const u8) bool {
        return if (document.is_quirks) std.ascii.eqlIgnoreCase(a, b) else std.mem.eql(u8, a, b);
    }
};

/// The element before `node` among the children of its parent, or null.
fn siblingBefore(document: *const Document, node: Document.Index) ?Document.Index {
    var result: ?Document.Index = null;
    var children = document.children(document.parent(node) orelse return null);
    while (children.next()) |child| {
        if (child == node) return result;
        if (document.kind(child) == .element) result = child;
    }
    unreachable;
}

const Parser = struct {
    arena: Allocator,
    source: []const u8,
    at: usize = 0,

    const Error = Selector.ParseError;

    fn complex(parser: *Parser) Error!Complex {
        var compounds: std.ArrayList(Compound) = .empty;
        _ = parser.skipSpace();
        var combinator: Compound.Combinator = .descendant;
        while (true) {
            try compounds.append(parser.arena, .{ .combinator = combinator, .parts = try parser.compound() });
            const has_space = parser.skipSpace();
            const next = parser.peek() orelse break;
            combinator = switch (next) {
                ',' => break,
                '>' => .child,
                '+' => .next,
                '~' => .later,
                else => {
                    if (!has_space) return error.Unread;
                    combinator = .descendant;
                    continue;
                },
            };
            parser.at += 1;
            _ = parser.skipSpace();
        }
        return .{ .compounds = compounds.items };
    }

    /// Reads simple selectors that stand together, of which there is one at
    /// least.
    fn compound(parser: *Parser) Error![]const Compound.Part {
        var parts: std.ArrayList(Compound.Part) = .empty;
        while (parser.peek()) |c| {
            const part: Compound.Part = switch (c) {
                '*' => any: {
                    if (parts.items.len != 0) return error.Unread;
                    parser.at += 1;
                    break :any .any;
                },
                '.' => .{ .class = try parser.nameAfter() },
                '#' => .{ .id = try parser.nameAfter() },
                '[' => try parser.attribute(),
                ':' => not: {
                    const start = ":not(";
                    if (!std.ascii.startsWithIgnoreCase(parser.source[parser.at..], start)) return error.Unread;
                    parser.at += start.len;
                    _ = parser.skipSpace();
                    const inner = try parser.compound();
                    _ = parser.skipSpace();
                    try parser.expect(')');
                    break :not .{ .not = inner };
                },
                else => type: {
                    if (!isNameByte(c)) break;
                    if (parts.items.len != 0) return error.Unread;
                    break :type .{ .type = try parser.name() };
                },
            };
            try parts.append(parser.arena, part);
        }
        if (parts.items.len == 0) return error.Unread;
        return parts.items;
    }

    fn attribute(parser: *Parser) Error!Compound.Part {
        parser.at += 1;
        _ = parser.skipSpace();
        const attribute_name = try parser.name();
        _ = parser.skipSpace();
        var value: ?[]const u8 = null;
        if (parser.peek() == '=') {
            parser.at += 1;
            _ = parser.skipSpace();
            const quote = parser.peek() orelse return error.Unread;
            if (quote == '"' or quote == '\'') {
                const start = parser.at + 1;
                const end = std.mem.findScalarPos(u8, parser.source, start, quote) orelse return error.Unread;
                value = parser.source[start..end];
                parser.at = end + 1;
            } else value = try parser.name();
            _ = parser.skipSpace();
        }
        try parser.expect(']');
        return .{ .attribute = .{ .name = attribute_name, .value = value } };
    }

    fn nameAfter(parser: *Parser) Error![]const u8 {
        parser.at += 1;
        return parser.name();
    }

    /// Reads an identifier without escapes (CSS Syntax Level 3 §4.3.11).
    fn name(parser: *Parser) Error![]const u8 {
        const start = parser.at;
        while (parser.peek()) |c| : (parser.at += 1) if (!isNameByte(c)) break;
        const found = parser.source[start..parser.at];
        const first = std.mem.trimStart(u8, found, "-");
        if (first.len == 0 or (std.ascii.isDigit(first[0]) and found.len - first.len < 2)) return error.Unread;
        return found;
    }

    fn expect(parser: *Parser, c: u8) Error!void {
        if (parser.peek() != c) return error.Unread;
        parser.at += 1;
    }

    fn peek(parser: *const Parser) ?u8 {
        return if (parser.at < parser.source.len) parser.source[parser.at] else null;
    }

    /// Skips white space, and returns whether there was any.
    fn skipSpace(parser: *Parser) bool {
        const start = parser.at;
        parser.at = std.mem.findNonePos(u8, parser.source, start, whitespace) orelse parser.source.len;
        return parser.at != start;
    }

    fn isNameByte(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c >= 0x80;
    }
};

test Selector {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var builder: Document.Builder = .init(gpa);
    defer builder.deinit();
    const attributes = struct {
        fn class(names: []const u8) [1]Document.Raw {
            return .{.{ .name = "class", .value = names }};
        }
    };
    _ = try builder.open("html", .html, &.{});
    const outer = try builder.open("div", .html, &attributes.class("grid wide"));
    const first = try builder.open("p", .html, &.{ .{ .name = "id", .value = "one" }, .{ .name = "data-x", .value = "5" } });
    builder.close();
    try builder.appendText("text");
    const second = try builder.open("p", .html, &attributes.class("item"));
    const inner = try builder.open("b", .html, &attributes.class("grid"));
    builder.closeThrough(0);
    var document = try builder.finish(false);
    defer document.deinit(gpa);

    const Case = struct { []const u8, []const Document.Index };
    for ([_]Case{
        .{ ".grid", &.{ outer, inner } },
        .{ "DIV.wide", &.{outer} },
        .{ "body > .grid, html > .grid", &.{outer} },
        .{ "html b", &.{inner} },
        .{ "html > b", &.{} },
        .{ "p + p", &.{second} },
        .{ "#one ~ .item , #one", &.{ first, second } },
        .{ "[data-x]", &.{first} },
        .{ "p[data-x='5']", &.{first} },
        .{ "p[data-x=\"6\"]", &.{} },
        .{ "p:not(.item)", &.{first} },
        .{ "div *:not(p)", &.{inner} },
    }) |case| {
        const source, const expected = case;
        const selector = try Selector.parse(arena, source);
        var found: std.ArrayList(Document.Index) = .empty;
        for (0..document.len()) |i| {
            const node: Document.Index = @intCast(i);
            if (document.kind(node) == .element and selector.matches(&document, node)) try found.append(arena, node);
        }
        try std.testing.expectEqualSlices(Document.Index, expected, found.items);
    }
    for ([_][]const u8{ "", ".a,", "p:first-child", ".a >", "p::before", ".a\\:b", "[a^=b]", ".5", "a|b", "> p" }) |source| {
        try std.testing.expectError(error.Unread, Selector.parse(arena, source));
    }
}
