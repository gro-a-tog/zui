//! The shadow trees a page declares with `<template shadowrootmode>` (HTML
//! §4.12.3). `flatten` puts each in the place of its host's children, as
//! the flat tree has it (css-shadow-1 §flattening), and marks every element
//! with its tree, and `scope` limits the selectors of a sheet to the tree
//! the sheet is in. Modelled on std/zig/Ast/Render.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Document = @import("Document.zig");
const Token = zui.css.tokenizer.Token;

/// The number of the tree an element is in, which one of the page's own
/// tree has none of.
pub const tree_attribute = "zui-tree";

/// The number of the tree an element is the host of. A tree inside another
/// has the higher number.
pub const host_attribute = "zui-host";

/// Takes each shadow tree of `document` out of its template and puts it in
/// its host, or returns null when the page declares none. The caller owns
/// the result.
pub fn flatten(gpa: Allocator, document: *const Document) Allocator.Error!?Document {
    for (0..document.len()) |node| {
        if (templateOf(document, @intCast(node)) != null) break;
    } else return null;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var flattener: Flattener = .{ .arena = arena.allocator(), .document = document, .builder = .init(gpa) };
    defer flattener.builder.deinit();
    try flattener.append(0, null, "");
    var flat = try flattener.builder.finish(document.is_xml);
    flat.is_quirks = document.is_quirks;
    return flat;
}

/// The template that holds the shadow tree of element `host`, or null.
fn templateOf(document: *const Document, host: Document.Index) ?Document.Index {
    if (document.kind(host) != .element) return null;
    var children = document.children(host);
    return while (children.next()) |child| {
        if (!document.isHtml(child, "template")) continue;
        const mode = document.attribute(child, "shadowrootmode") orelse continue;
        if (std.ascii.eqlIgnoreCase(mode, "open") or std.ascii.eqlIgnoreCase(mode, "closed")) break child;
    } else null;
}

const Flattener = struct {
    arena: Allocator,
    document: *const Document,
    builder: Document.Builder,
    /// How many shadow trees were met.
    count: u32 = 0,

    const Tree = struct {
        number: u32,
        host: Document.Index,
        /// The tree the host is in, or null for the page's own.
        outer: ?*const Tree,
    };

    /// Appends `node`, which is in `tree`, with what the flat tree has
    /// inside it. `slots` are the numbers of the trees whose slots hold it.
    fn append(f: *Flattener, node: Document.Index, tree: ?*const Tree, slots: []const u8) Allocator.Error!void {
        const document = f.document;
        if (document.kind(node) == .text) return f.builder.appendText(document.text(node));
        var raw: std.ArrayList(Document.Raw) = .empty;
        for (document.attributesOf(node)) |item| {
            try raw.append(f.arena, .{ .name = item.name.of(document.bytes), .value = item.value.of(document.bytes), .uri = item.uri.of(document.bytes) });
        }
        if (tree) |in| {
            try raw.append(f.arena, .{ .name = tree_attribute, .value = try f.print("{d}", .{in.number}) });
            try raw.append(f.arena, .{ .name = "zui-outer", .value = try f.print("{d}", .{if (in.outer) |outer| outer.number else 0}) });
        }
        const is_slot = tree != null and document.isHtml(node, "slot");
        if (slots.len != 0 and !is_slot) try raw.append(f.arena, .{ .name = "zui-slotted", .value = slots });
        if (is_slot and f.isFilled(node, tree.?)) try raw.append(f.arena, .{ .name = "zui-has-slotted", .value = "" });
        const template = templateOf(document, node);
        if (template != null) {
            f.count += 1;
            try raw.append(f.arena, .{ .name = host_attribute, .value = try f.print("{d}", .{f.count}) });
        }
        const inside: Tree = .{ .number = f.count, .host = node, .outer = tree };

        const opened = try f.builder.open(document.name(node), document.namespace(node), raw.items);
        if (document.namespace(node) == .other) try f.builder.setUri(opened, document.uri(node));
        if (document.origin(node)) |from| f.builder.setOrigin(opened, from);
        defer f.builder.closeThrough(opened);
        if (template) |found| {
            var children = document.children(found);
            while (children.next()) |child| try f.append(child, &inside, "");
            return;
        }
        if (is_slot) {
            const words = try f.print("{s} {d}", .{ slots, tree.?.number });
            var has_assigned = false;
            var assigned: Assigned = .init(document, node, tree.?);
            while (assigned.next()) |child| {
                has_assigned = true;
                try f.append(child, tree.?.outer, words);
            }
            if (has_assigned) return;
        }
        var children = document.children(node);
        while (children.next()) |child| try f.append(child, tree, if (is_slot) slots else "");
    }

    fn print(f: *Flattener, comptime format: []const u8, args: anytype) Allocator.Error![]const u8 {
        return f.arena.print(format, args);
    }

    /// Whether `slot` of `tree` shows a node: one assigned to it, or its own
    /// content where none is, with a slot among them counted by what it
    /// shows (css-shadow-1 §the-has-slotted-pseudo).
    fn isFilled(f: *const Flattener, slot: Document.Index, tree: *const Tree) bool {
        var assigned: Assigned = .init(f.document, slot, tree);
        while (assigned.next()) |child| if (f.shows(child, tree.outer)) return true;
        return false;
    }

    fn shows(f: *const Flattener, node: Document.Index, tree: ?*const Tree) bool {
        const in = tree orelse return true;
        if (!(f.document.kind(node) == .element and f.document.isHtml(node, "slot"))) return true;
        var assigned: Assigned = .init(f.document, node, in);
        var has_assigned = false;
        while (assigned.next()) |child| {
            has_assigned = true;
            if (f.shows(child, in.outer)) return true;
        }
        if (has_assigned) return false;
        var children = f.document.children(node);
        while (children.next()) |child| if (f.shows(child, tree)) return true;
        return false;
    }
};

/// A walk over the children of a host that a slot of its shadow tree takes:
/// those that name the slot, or for a slot with no name, those that name
/// none and the texts (HTML §4.2.2.3).
const Assigned = struct {
    document: *const Document,
    children: Document.Children,
    name: []const u8,
    template: Document.Index,

    fn init(document: *const Document, slot: Document.Index, tree: *const Flattener.Tree) Assigned {
        return .{
            .document = document,
            .children = document.children(tree.host),
            .name = document.attribute(slot, "name") orelse "",
            .template = templateOf(document, tree.host).?,
        };
    }

    fn next(it: *Assigned) ?Document.Index {
        return while (it.children.next()) |child| {
            if (child == it.template) continue;
            const wanted = it.document.attribute(child, "slot") orelse "";
            if (std.mem.eql(u8, wanted, it.name)) break child;
        } else null;
    }
};

/// `source`, the text of whole rules, with each selector limited to the
/// elements of `tree`, the value of a `tree_attribute`, or of the page's own
/// tree for null. `arena` holds the text.
pub fn scope(arena: Allocator, source: []const u8, tree: ?[]const u8) Allocator.Error![]const u8 {
    const text = try arena.dupeSentinel(u8, source, 0);
    var tokens: std.ArrayList(Token) = .empty;
    var tokenizer: zui.css.tokenizer.Tokenizer = .init(text);
    while (true) {
        const token = tokenizer.next();
        try tokens.append(arena, token);
        if (token.tag == .eof) break;
    }
    var out: std.Io.Writer.Allocating = .init(arena);
    var render: Render = .{
        .text = text,
        .tokens = tokens.items,
        .tree = tree orelse "0",
        .inside = if (tree) |number| try arena.print("[" ++ tree_attribute ++ "=\"{s}\"]", .{number}) else ":not([" ++ tree_attribute ++ "])",
        .w = &out.writer,
    };
    if (tree != null) for (tokens.items, 0..) |token, i| {
        if (token.tag == .at_keyword and render.isNamed(i, "@keyframes")) try render.names.append(arena, render.nameAfter(i) orelse continue);
    };
    render.contents(0, render.tokens.len - 1) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

const Render = struct {
    text: [:0]const u8,
    tokens: []const Token,
    /// The number of the sheet's tree.
    tree: []const u8,
    /// The compound selector that every element of the tree matches.
    inside: []const u8,
    /// The names of the keyframes that a shadow tree's sheet holds, which
    /// only that tree knows (css-shadow-1 §shadow-names).
    names: std.ArrayList([]const u8) = .empty,
    w: *std.Io.Writer,

    const Error = std.Io.Writer.Error;

    /// The rules that hold rules, whose blocks are read as this one is.
    const groups: std.StaticStringMapWithEql(void, std.ascii.eqlIgnoreCase) = .initComptime(.{ .{"@media"}, .{"@supports"}, .{"@container"}, .{"@layer"}, .{"@scope"}, .{"@starting-style"} });

    fn of(r: *const Render, token: usize) []const u8 {
        return r.tokens[token].loc.slice(r.text);
    }

    /// Writes the tokens from `start` to `end` as they stand.
    fn copy(r: *Render, start: usize, end: usize) Error!void {
        if (start >= end) return;
        try r.w.writeAll(r.text[r.tokens[start].loc.start..r.tokens[end - 1].loc.end]);
    }

    /// The name an at-rule at `at` gives what it declares, or null.
    fn nameAfter(r: *const Render, at: usize) ?[]const u8 {
        const name = if (r.tokens[at + 1].tag == .whitespace) at + 2 else return null;
        return if (r.tokens[name].tag == .ident) r.of(name) else null;
    }

    /// Writes the declaration or the keyframes from `start` to `end`, with
    /// each name of `names` as this tree's own.
    fn named(r: *Render, start: usize, end: usize) Error!void {
        const is_naming = r.isNamed(start, "@keyframes") or r.isNamed(start, "animation") or r.isNamed(start, "animation-name");
        if (!is_naming or r.names.items.len == 0) return r.copy(start, end);
        const stop = r.find(start, end, &.{.l_brace});
        var from = start;
        for (start + 1..stop) |i| {
            const is_own = r.tokens[i].tag == .ident and for (r.names.items) |name| {
                if (std.mem.eql(u8, name, r.of(i))) break true;
            } else false;
            if (!is_own) continue;
            try r.copy(from, i + 1);
            try r.w.print("-{s}-{s}", .{ tree_attribute, r.tree });
            from = i + 1;
        }
        try r.copy(from, end);
    }

    /// The first token at or after `start` with one of `tags` that no block
    /// holds, or `end`.
    fn find(r: *const Render, start: usize, end: usize, comptime tags: []const Token.Tag) usize {
        var at = start;
        while (at < end) : (at = r.past(at, end)) {
            inline for (tags) |tag| if (r.tokens[at].tag == tag) return at;
        }
        return end;
    }

    /// The token after the one at `at` and the block it opens.
    fn past(r: *const Render, at: usize, end: usize) usize {
        const closing: Token.Tag = switch (r.tokens[at].tag) {
            .function, .l_paren => .r_paren,
            .l_bracket => .r_bracket,
            .l_brace => .r_brace,
            else => return at + 1,
        };
        var i = at + 1;
        while (i < end) : (i = r.past(i, end)) if (r.tokens[i].tag == closing) return i + 1;
        return end;
    }

    /// Writes the rules and declarations from `start` to `end`.
    fn contents(r: *Render, start: usize, end: usize) Error!void {
        var at = start;
        while (at < end) {
            switch (r.tokens[at].tag) {
                .whitespace, .semicolon, .cdo, .cdc => {
                    try r.copy(at, at + 1);
                    at += 1;
                    continue;
                },
                else => {},
            }
            const stop = r.find(at, end, &.{ .l_brace, .semicolon });
            if (stop == end or r.tokens[stop].tag == .semicolon or r.isCustomProperty(at)) {
                const after = if (r.isCustomProperty(at)) r.find(at, end, &.{.semicolon}) else stop;
                try r.named(at, after);
                at = after;
                continue;
            }
            const after = r.past(stop, end);
            const closes = after - 1 > stop and r.tokens[after - 1].tag == .r_brace;
            if (r.tokens[at].tag == .at_keyword) {
                if (!groups.has(r.of(at))) {
                    try r.named(at, after);
                    at = after;
                    continue;
                }
                try r.copy(at, stop);
            } else {
                try r.list(at, stop);
            }
            try r.w.writeByte('{');
            try r.contents(stop + 1, if (closes) after - 1 else after);
            if (closes) try r.w.writeByte('}');
            at = after;
        }
    }

    fn isCustomProperty(r: *const Render, at: usize) bool {
        if (r.tokens[at].tag != .ident or !std.mem.startsWith(u8, r.of(at), "--")) return false;
        const after = if (r.tokens[at + 1].tag == .whitespace) at + 2 else at + 1;
        return r.tokens[after].tag == .colon;
    }

    /// Writes the list of selectors from `start` to `end`.
    fn list(r: *Render, start: usize, end: usize) Error!void {
        var at = start;
        while (true) {
            const comma = r.find(at, end, &.{.comma});
            try r.complex(at, comma);
            if (comma == end) return;
            try r.w.writeByte(',');
            at = comma + 1;
        }
    }

    /// Writes one complex or relative selector.
    fn complex(r: *Render, start: usize, end: usize) Error!void {
        var at = start;
        while (at < end) {
            if (r.isCombinator(at)) {
                try r.copy(at, at + 1);
                at += 1;
                continue;
            }
            const stop = r.endOfCompound(at, end);
            try r.compound(at, stop);
            at = stop;
        }
    }

    fn isCombinator(r: *const Render, at: usize) bool {
        return switch (r.tokens[at].tag) {
            .whitespace => true,
            .delim => std.mem.findScalar(u8, ">+~", r.of(at)[0]) != null,
            else => false,
        };
    }

    fn endOfCompound(r: *const Render, start: usize, end: usize) usize {
        var at = start;
        while (at < end and !r.isCombinator(at)) at = r.past(at, end);
        return at;
    }

    /// What a compound selector says of a shadow host, which has no
    /// feature inside its own tree (css-shadow-1 §host-selector).
    const Hosting = enum {
        /// Nothing of it.
        neutral,
        /// It may match the host.
        host,
        /// It asks for a feature, so it cannot.
        featured,

        fn with(a: Hosting, b: Hosting) Hosting {
            return if (@backingInt(a) > @backingInt(b)) a else b;
        }
    };

    /// Writes one compound selector, whose pseudo-elements stay at its end.
    fn compound(r: *Render, start: usize, end: usize) Error!void {
        var at = start;
        while (at < end and !r.isElement(at, end)) at = try r.simple(at, end);
        const has_nesting = for (start..at) |i| {
            if (r.tokens[i].tag == .delim and r.of(i)[0] == '&') break true;
        } else false;
        if (has_nesting and at == start + 1) {
            // `&` alone is what the rule around it matches, which is scoped.
        } else if (has_nesting or r.hosting(start, at) == .host) {
            try r.w.print(":where({s}, [" ++ host_attribute ++ "=\"{s}\"])", .{ r.inside, r.tree });
        } else {
            try r.w.print(":where({s})", .{r.inside});
        }
        while (at < end) {
            const name = at + @as(usize, if (r.tokens[at + 1].tag == .colon) 2 else 1);
            const after = r.past(name, end);
            if (r.isNamed(name, "slotted(")) {
                try r.w.writeAll(" :is(");
                try r.copy(name + 1, after - 1);
                try r.w.print("):where([zui-slotted~=\"{s}\"])", .{r.tree});
            } else if (r.isNamed(name, "part(")) {
                try r.w.writeByte(' ');
                for (r.tokens[name + 1 .. after - 1]) |token| {
                    if (token.tag == .ident) try r.w.print("[part~=\"{s}\"]", .{token.loc.slice(r.text)});
                }
                try r.w.print(":where([zui-outer=\"{s}\"])", .{r.tree});
            } else {
                try r.copy(at, after);
            }
            at = after;
            while (at < end and !r.isElement(at, end)) {
                const next = r.past(at, end);
                try r.copy(at, next);
                at = next;
            }
        }
    }

    /// Whether the token at `at` starts a pseudo-element, one of the four
    /// that a single colon names among them.
    fn isElement(r: *const Render, at: usize, end: usize) bool {
        if (r.tokens[at].tag != .colon or at + 1 >= end) return false;
        if (r.tokens[at + 1].tag == .colon) return at + 2 < end;
        return for ([_][]const u8{ "before", "after", "first-line", "first-letter" }) |name| {
            if (r.isNamed(at + 1, name)) break true;
        } else false;
    }

    fn isNamed(r: *const Render, at: usize, name: []const u8) bool {
        return std.ascii.eqlIgnoreCase(r.of(at), name);
    }

    /// Writes the simple selector at `at` and returns the token after it.
    fn simple(r: *Render, at: usize, end: usize) Error!usize {
        if (r.tokens[at].tag != .colon or at + 1 >= end) {
            const after = r.past(at, end);
            try r.copy(at, after);
            return after;
        }
        const name = at + 1;
        const after = r.past(name, end);
        if (r.isNamed(name, "host")) {
            try r.w.print("[" ++ host_attribute ++ "=\"{s}\"]", .{r.tree});
        } else if (r.isNamed(name, "host(")) {
            try r.w.print("[" ++ host_attribute ++ "=\"{s}\"]:is(", .{r.tree});
            try r.copy(name + 1, after);
        } else if (r.isNamed(name, "host-context(")) {
            try r.w.print("[" ++ host_attribute ++ "=\"{s}\"]:is(", .{r.tree});
            try r.copy(name + 1, after - 1);
            try r.w.writeAll(", :is(");
            try r.copy(name + 1, after - 1);
            try r.w.writeAll(") *)");
        } else if (r.isNamed(name, "has-slotted")) {
            try r.w.writeAll("[zui-has-slotted]");
        } else if (r.isNamed(name, "has-slotted(")) {
            try r.w.writeAll("[zui-has-slotted]:has(");
            try r.copy(name + 1, after);
        } else if (r.isLogical(name) or r.isNamed(name, "has(")) {
            try r.copy(at, name + 1);
            try r.list(name + 1, after - 1);
            try r.w.writeByte(')');
        } else {
            try r.copy(at, after);
        }
        return after;
    }

    fn isLogical(r: *const Render, name: usize) bool {
        return r.isNamed(name, "is(") or r.isNamed(name, "where(") or r.isNamed(name, "not(");
    }

    /// What the simple selectors from `start` to `end` say of the host.
    fn hosting(r: *const Render, start: usize, end: usize) Hosting {
        var found: Hosting = .neutral;
        var at = start;
        while (at < end) {
            if (r.tokens[at].tag != .colon or at + 1 >= end) return .featured;
            const name = at + 1;
            const after = r.past(name, end);
            at = after;
            if (r.isNamed(name, "host") or r.isNamed(name, "host(") or r.isNamed(name, "host-context(")) {
                found = found.with(.host);
            } else if (r.isLogical(name)) {
                found = found.with(r.hostingOfList(name + 1, after - 1, r.isNamed(name, "not(")));
            } else if (!r.isNamed(name, "has(")) return .featured;
            if (found == .featured) return found;
        }
        return found;
    }

    /// What a list of selectors says of the host: that it may match when
    /// one of them does, or each for the argument of `:not()`.
    fn hostingOfList(r: *const Render, start: usize, end: usize, is_every: bool) Hosting {
        var at = start;
        while (true) {
            const comma = r.find(at, end, &.{.comma});
            // The last compound is the subject.
            var subject = at;
            var i = at;
            while (i < comma) {
                if (r.isCombinator(i)) {
                    i += 1;
                    continue;
                }
                subject = i;
                i = r.endOfCompound(i, comma);
            }
            const is_host = r.hosting(subject, r.endOfCompound(subject, comma)) == .host;
            if (is_host != is_every) return if (is_host) .host else .featured;
            if (comma == end) return if (is_every) .host else .featured;
            at = comma + 1;
        }
    }
};

fn expectScoped(expected: []const u8, source: []const u8, tree: ?[]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(expected, try scope(arena.allocator(), source, tree));
}

test "a sheet's selectors are limited to its tree" {
    const in = ":where([zui-tree=\"1\"])";
    try expectScoped("a" ++ in ++ " > .b" ++ in ++ "::before { color: red }", "a > .b::before { color: red }", "1");
    try expectScoped("p:where(:not([zui-tree])),q:where(:not([zui-tree])):before{}", "p,q:before{}", null);
    try expectScoped("@media print { a" ++ in ++ "{ --x: { b {} }; & { c: d } }}@font-face { e: f }", "@media print { a{ --x: { b {} }; & { c: d } }}@font-face { e: f }", "1");
}

test "a selector reaches the host, what a slot holds and a part only as css-shadow-1 and css-shadow-parts-1 say" {
    const in = ":where([zui-tree=\"1\"])";
    const either = ":where([zui-tree=\"1\"], [zui-host=\"1\"])";
    try expectScoped("[zui-host=\"1\"]" ++ either ++ " a" ++ in ++ "{}", ":host a{}", "1");
    try expectScoped("[zui-host=\"1\"]:is(.x)" ++ either ++ "{}", ":host(.x){}", "1");
    // A host has no class inside its tree, and `:not()` of one says nothing
    // of it.
    try expectScoped(".h[zui-host=\"1\"]" ++ in ++ "{}", ".h:host{}", "1");
    try expectScoped(":not(.h" ++ in ++ ")" ++ in ++ "{}", ":not(.h){}", "1");
    try expectScoped(":is([zui-host=\"1\"]" ++ either ++ ",b" ++ in ++ ")" ++ either ++ "{}", ":is(:host,b){}", "1");
    try expectScoped(in ++ " :is(.x):where([zui-slotted~=\"1\"]){}", "::slotted(.x){}", "1");
    try expectScoped("i:where(:not([zui-tree])) [part~=\"k\"]:where([zui-outer=\"0\"]):hover{}", "i::part(k):hover{}", null);
}

test "a host shows its shadow tree, and a slot what is assigned to it" {
    const gpa = std.testing.allocator;
    var document = try @import("html.zig").parse(gpa,
        \\<!DOCTYPE html><body><div><template shadowrootmode=open><b><slot></slot></b><slot name=n>none</slot></template><i>in</i><u slot=other></u></div>
    );
    defer document.deinit(gpa);
    var flat = (try flatten(gpa, &document)).?;
    defer flat.deinit(gpa);
    const host = flat.find("div").?;
    try std.testing.expectEqualStrings("1", flat.attribute(host, "zui-host").?);
    const slot = flat.find("slot").?;
    try std.testing.expect(flat.attribute(slot, "zui-has-slotted") != null);
    const shown = flat.find("i").?;
    try std.testing.expectEqual(slot, flat.parent(shown).?);
    try std.testing.expectEqual(null, flat.attribute(shown, tree_attribute));
    // Nothing takes `u`, and the named slot shows its own content.
    try std.testing.expectEqual(null, flat.find("u"));
    try std.testing.expectEqualStrings("none", flat.text(flat.len() - 1));
    try std.testing.expectEqual(null, try flatten(gpa, &flat));
}

test "a shadow tree's keyframes are its own" {
    const source = "@keyframes a { to { top: 0 } }*{ animation: a 1s, b 2s; top: a }";
    try expectScoped("@keyframes a-zui-tree-1 { to { top: 0 } }*:where([zui-tree=\"1\"]){ animation: a-zui-tree-1 1s, b 2s; top: a }", source, "1");
    try expectScoped("@keyframes a { to { top: 0 } }*:where(:not([zui-tree])){ animation: a 1s, b 2s; top: a }", source, null);
}
