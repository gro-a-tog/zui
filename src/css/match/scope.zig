//! The preludes of `@scope` rules (css-cascade-6 §scope-syntax), parsed
//! into the selector parts of the sheet, so that `Index` files the style
//! rules inside them and `check` reads each against a scoping root.
//!
//! `@scope (<scope-start>) to (<scope-end>)` holds two selector lists, and
//! the parts of each go at the end of the sheet's `selectors`, as a style
//! rule's go where the parser writes them. Without `<scope-start>` the
//! scoping root is the root element: a window's sheet has no owner node
//! whose parent the specification would take. A prelude that does not
//! parse makes the at-rule invalid, so that nothing is in its scope, as
//! css-syntax-3 drops an at-rule whose prelude its grammar rejects.
//!
//! Modelled on std/zig/Ast.zig, whose `parse` hands back lists that the
//! caller frees, with the selector lists parsed in two passes as the
//! sheet's parser does: one that counts the parts and one that writes them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sheet = @import("../Sheet.zig");
const selector = @import("../selector.zig");
const tokenizer = @import("../tokenizer.zig");
const Token = tokenizer.Token;

pub const none = std.math.maxInt(u32);

/// One `@scope` rule of a sheet.
pub const Scope = struct {
    /// The `@scope` rule, an index into the sheet's `rules`.
    rule: u32,
    /// The parts of `<scope-start>` in the sheet's `selectors`, or empty
    /// when the root element is the scoping root.
    start: Sheet.Range = .empty,
    /// The parts of `<scope-end>`, or empty for a scope with no limit.
    limit: Sheet.Range = .empty,
    /// The `@scope` rule this one is inside, as an index into the list
    /// `parse` returns, or `none`.
    outer: u32 = none,
    /// Whether its prelude does not parse, which leaves nothing in scope.
    is_invalid: bool = false,
};

/// The places of the two selector lists of one prelude, as byte ranges of
/// the source, null for a list it leaves out.
const Lists = struct { start: ?Token.Loc, limit: ?Token.Loc };

/// Parses the prelude of each `@scope` rule of `sheet`, puts the parts of
/// its selector lists at the end of `sheet.selectors`, and returns one
/// `Scope` for each, in the order of the rules. The caller owns the list.
pub fn parse(gpa: Allocator, sheet: *Sheet) Allocator.Error![]Scope {
    var scopes: std.ArrayList(Scope) = .empty;
    defer scopes.deinit(gpa);
    var lists: std.ArrayList(Lists) = .empty;
    defer lists.deinit(gpa);
    var open: std.ArrayList(u32) = .empty;
    defer open.deinit(gpa);
    for (sheet.rules, 0..) |rule, i| {
        while (open.items.len > 0 and sheet.rules[scopes.items[open.items[open.items.len - 1]].rule].end <= i) open.items.len -= 1;
        if (rule.kind != .at or rule.at != .scope) continue;
        const outer = if (open.items.len > 0) open.items[open.items.len - 1] else none;
        const found = listsOf(sheet, rule.prelude);
        try scopes.append(gpa, .{ .rule = @intCast(i), .outer = outer, .is_invalid = found == null });
        try lists.append(gpa, found orelse .{ .start = null, .limit = null });
        try open.append(gpa, @intCast(scopes.items.len - 1));
    }
    if (scopes.items.len == 0) return gpa.alloc(Scope, 0);

    // The first pass counts the parts of every list, and drops a scope
    // with a list that does not parse.
    const base: u32 = @intCast(sheet.selectors.len);
    var counting: selector.Buffer(selector.Part) = .{ .items = &.{}, .len = base };
    for (scopes.items, lists.items) |*scope, found| {
        if (scope.is_invalid) continue;
        const before = counting.len;
        if (!parseList(sheet, found.start, &counting) or !parseList(sheet, found.limit, &counting)) {
            scope.is_invalid = true;
            counting.len = before;
        }
    }
    const parts = try gpa.alloc(selector.Part, counting.len);
    @memcpy(parts[0..base], sheet.selectors);
    var writing: selector.Buffer(selector.Part) = .{ .items = parts, .len = base };
    for (scopes.items, lists.items) |*scope, found| {
        if (scope.is_invalid) continue;
        const start = writing.len;
        _ = parseList(sheet, found.start, &writing);
        const middle = writing.len;
        _ = parseList(sheet, found.limit, &writing);
        scope.start = .{ .start = start, .end = middle };
        scope.limit = .{ .start = middle, .end = writing.len };
    }
    gpa.free(sheet.selectors);
    sheet.selectors = parts;
    return scopes.toOwnedSlice(gpa);
}

/// Parses the list at `loc` into `parts`, and returns whether it parsed.
/// A list left out parses as nothing.
fn parseList(sheet: *const Sheet, loc: ?Token.Loc, parts: *selector.Buffer(selector.Part)) bool {
    const at = loc orelse return true;
    _ = selector.parseList(sheet.source, at, .complex, parts, null) catch return false;
    return true;
}

/// Where the selector lists of the prelude `prelude` stand: `(<list>)`,
/// then `to (<list>)`, each of which may be left out, or null for a
/// prelude of another shape.
fn listsOf(sheet: *const Sheet, prelude: Sheet.Range) ?Lists {
    const tokens = sheet.tokens[prelude.start..prelude.end];
    var at: usize = 0;
    var found: Lists = .{ .start = null, .limit = null };
    skipWhitespace(tokens, &at);
    if (at < tokens.len and tokens[at].tag == .l_paren) {
        found.start = parenthesized(tokens, &at) orelse return null;
        skipWhitespace(tokens, &at);
    }
    if (at < tokens.len and tokens[at].tag == .ident and std.ascii.eqlIgnoreCase(tokens[at].loc.slice(sheet.source), "to")) {
        at += 1;
        skipWhitespace(tokens, &at);
        if (at >= tokens.len or tokens[at].tag != .l_paren) return null;
        found.limit = parenthesized(tokens, &at) orelse return null;
        skipWhitespace(tokens, &at);
    }
    if (at != tokens.len) return null;
    return found;
}

fn skipWhitespace(tokens: []const Token, at: *usize) void {
    while (at.* < tokens.len and tokens[at.*].tag == .whitespace) at.* += 1;
}

/// The bytes inside the parentheses that open at `at`, which then stands
/// past them, or null when they do not close.
fn parenthesized(tokens: []const Token, at: *usize) ?Token.Loc {
    const open = tokens[at.*];
    var depth: u32 = 0;
    while (at.* < tokens.len) : (at.* += 1) {
        switch (tokens[at.*].tag) {
            .l_paren, .function => depth += 1,
            .r_paren => {
                depth -= 1;
                if (depth == 0) {
                    const close = tokens[at.*];
                    at.* += 1;
                    return .{ .start = open.loc.end, .end = close.loc.start };
                }
            },
            else => {},
        }
    }
    return null;
}

test "a prelude's lists become selector parts at the end of the sheet" {
    const gpa = std.testing.allocator;
    var sheet = try Sheet.parse(gpa, "a {} @scope (.card, #main) to (.content) { img {} } @scope { b {} } @scope (.x) to { c {} }", null);
    defer sheet.deinit(gpa);
    const before = sheet.selectors.len;
    const scopes = try parse(gpa, &sheet);
    defer gpa.free(scopes);
    try std.testing.expectEqual(3, scopes.len);
    // Two complex selectors in the start, one in the limit.
    const start = scopes[0].start;
    try std.testing.expectEqual(before, start.start);
    try std.testing.expect(sheet.selectors[start.start] == .complex);
    try std.testing.expect(sheet.selectors[start.start].complex.end < start.end);
    try std.testing.expectEqual(start.end, scopes[0].limit.start);
    try std.testing.expect(scopes[0].limit.len() > 0);
    // No prelude scopes to the root, with no limit.
    try std.testing.expect(!scopes[1].is_invalid and scopes[1].start.len() == 0 and scopes[1].limit.len() == 0);
    // `to` with no list is not a prelude of `@scope`.
    try std.testing.expect(scopes[2].is_invalid);
}

test "a scope inside another knows the one around it" {
    const gpa = std.testing.allocator;
    var sheet = try Sheet.parse(gpa, "@scope (.a) { @scope (.b) { c {} } } @scope (.d) {}", null);
    defer sheet.deinit(gpa);
    const scopes = try parse(gpa, &sheet);
    defer gpa.free(scopes);
    try std.testing.expectEqual(none, scopes[0].outer);
    try std.testing.expectEqual(0, scopes[1].outer);
    try std.testing.expectEqual(none, scopes[2].outer);
}
