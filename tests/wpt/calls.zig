//! What the scripts of a test of positions ask for: a page that loads
//! `resources/check-layout-th.js` and only calls its `checkLayout`, which
//! compares where layout put each element with the numbers its `data-*`
//! attributes declare. A script that holds anything else is unread, and
//! `positions.zig` makes the comparisons of one that is read.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("Document.zig");

/// The scripts from files that a test of positions may load, by the end of
/// their address.
const known_files = [_][]const u8{ "/resources/testharness.js", "/resources/testharnessreport.js", "/resources/check-layout-th.js", "support/test-common.js" };

/// What the scripts of a page ask for.
pub const Calls = struct {
    /// The selector of each call of `checkLayout`, in order.
    selectors: []const []const u8 = &.{},
    /// The first thing in the scripts that is not such a call, for the
    /// report, or null where there is none.
    unread: ?[]const u8 = null,

    /// Whether `document` is a test that loads the harness and the script that
    /// compares positions.
    pub fn isTest(document: *const Document) bool {
        var has_harness = false;
        var has_layout = false;
        for (0..document.len()) |i| {
            const node: Document.Index = @intCast(i);
            if (!document.isHtml(node, "script")) continue;
            const src = document.attribute(node, "src") orelse continue;
            if (std.mem.endsWith(u8, src, known_files[0])) has_harness = true;
            if (std.mem.endsWith(u8, src, known_files[2])) has_layout = true;
        }
        return has_harness and has_layout;
    }

    /// Reads the scripts of `document` and the handler that its body or its
    /// root has for the end of loading. What it returns lives in `arena`.
    pub fn of(arena: Allocator, document: *const Document) Allocator.Error!Calls {
        var selectors: std.ArrayList([]const u8) = .empty;
        for (0..document.len()) |i| {
            const node: Document.Index = @intCast(i);
            if (document.kind(node) != .element) continue;
            for (document.attributesOf(node)) |attribute| {
                const name = attribute.name.of(document.bytes);
                if (name.len < 3 or !std.ascii.startsWithIgnoreCase(name, "on")) continue;
                if (!std.ascii.eqlIgnoreCase(name, "onload") or !(node == 0 or document.isHtml(node, "body"))) return .{ .unread = name };
                var script: Script = .{ .arena = arena, .source = attribute.value.of(document.bytes), .selectors = &selectors, .is_loaded = true };
                if (try script.read()) |unread| return .{ .unread = unread };
            }
            if (!document.isHtml(node, "script")) continue;
            if (document.attribute(node, "src")) |src| {
                for (known_files) |known| {
                    if (std.mem.endsWith(u8, src, known)) break;
                } else return .{ .unread = src };
                continue;
            }
            var source: std.ArrayList(u8) = .empty;
            var children = document.children(node);
            while (children.next()) |child| if (document.kind(child) == .text) try source.appendSlice(arena, document.text(child));
            var script: Script = .{ .arena = arena, .source = source.items, .selectors = &selectors, .is_loaded = !hasContentAfter(document, node) };
            if (try script.read()) |unread| return .{ .unread = unread };
        }
        return .{ .selectors = selectors.items };
    }

    /// Whether an element or a text that a page shows comes after `script`,
    /// which that script then runs without.
    fn hasContentAfter(document: *const Document, script: Document.Index) bool {
        var node = document.end(script);
        while (node < document.len()) : (node += 1) switch (document.kind(node)) {
            .text => if (std.mem.trim(u8, document.text(node), &std.ascii.whitespace).len != 0) return true,
            .element => {
                if (!document.isHtml(node, "script")) return true;
                node = document.end(node) - 1;
            },
        };
        return false;
    }
};

/// A reader of the little JavaScript such a page holds: calls of
/// `checkLayout` and `done`, a `setup` that only asks for an explicit end, and
/// each of them in a function that runs once the page or its fonts are loaded.
/// `checkLayoutForAnchorPos` of css-anchor-position's tests is `checkLayout`
/// where no polyfill asks for a delay.
const Script = struct {
    arena: Allocator,
    source: []const u8,
    selectors: *std.ArrayList([]const u8),
    /// Whether the whole page is there when the statement being read runs.
    is_loaded: bool,
    at: usize = 0,

    const Token = struct {
        tag: enum { word, string, symbol, end },
        /// Its text, without the quotes of a string.
        text: []const u8,

        fn isSymbol(token: Token, symbol: []const u8) bool {
            return token.tag == .symbol and std.mem.eql(u8, token.text, symbol);
        }

        fn isWord(token: Token, word: []const u8) bool {
            return token.tag == .word and std.mem.eql(u8, token.text, word);
        }
    };

    const Error = Allocator.Error || error{Unread};

    /// Reads the whole script. Returns the statement it cannot read, or null.
    fn read(script: *Script) Allocator.Error!?[]const u8 {
        while (script.peek().tag != .end) {
            script.skipSpace();
            const start = script.at;
            script.statement() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unread => {
                    const rest = std.mem.trimStart(u8, script.source[start..], &std.ascii.whitespace);
                    const line = rest[0 .. std.mem.findAny(u8, rest, "\r\n") orelse rest.len];
                    return try script.arena.dupe(u8, line[0..@min(line.len, 60)]);
                },
            };
        }
        return null;
    }

    fn statement(script: *Script) Error!void {
        const token = script.next();
        if (token.isSymbol(";")) return;
        if (token.tag == .string) return if (std.mem.eql(u8, token.text, "use strict")) {} else error.Unread;
        if (token.tag != .word) return error.Unread;
        if (token.isWord("checkLayout") or token.isWord("checkLayoutForAnchorPos")) return script.checkLayout();
        if (token.isWord("done")) return script.expect("()");
        if (token.isWord("setup")) return script.expect("({explicit_done:true})");
        // A function of this name is the handler of the window, and a call of
        // it by the body asks for nothing more.
        if (token.isWord("onload")) return if (script.peek().isSymbol("(")) script.expect("()") else script.handler("=", "");
        if (token.isWord("function")) {
            if (!script.next().isWord("onload")) return error.Unread;
            return script.body("()", "");
        }
        if (token.isWord("addEventListener")) return script.listener("(");
        if (token.isWord("document")) return script.handler(".fonts.ready.then(", ")");
        if (!token.isWord("window")) return error.Unread;
        const start = script.at;
        script.handler(".onload=", "") catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unread => {
                script.at = start;
                try script.listener(".addEventListener(");
            },
        };
    }

    /// Reads `before` and the rest of a call that listens for the end of
    /// loading.
    fn listener(script: *Script, before: []const u8) Error!void {
        try script.expect(before);
        const event = script.next();
        if (event.tag != .string or !std.mem.eql(u8, event.text, "load")) return error.Unread;
        try script.handler(",", ")");
    }

    fn checkLayout(script: *Script) Error!void {
        try script.expect("(");
        const selector = script.next();
        // A page asked before it is read whole has only a part to compare.
        if (selector.tag != .string or !script.is_loaded) return error.Unread;
        if (std.mem.findScalar(u8, selector.text, '\\') != null) return error.Unread;
        if (script.peek().isSymbol(",")) {
            try script.expect(",");
            const calls_done = script.next();
            if (!calls_done.isWord("true") and !calls_done.isWord("false")) return error.Unread;
        }
        try script.expect(")");
        try script.selectors.append(script.arena, try script.arena.dupe(u8, selector.text));
    }

    /// Reads `before`, a function that takes nothing and runs once the page is
    /// loaded, and `after`.
    fn handler(script: *Script, before: []const u8, after: []const u8) Error!void {
        try script.expect(before);
        if (script.peek().isWord("function")) {
            _ = script.next();
            if (script.peek().tag == .word) _ = script.next();
            return script.body("()", after);
        }
        try script.expect("()=>");
        if (script.peek().isSymbol("{")) return script.body("", after);
        const was_loaded = script.is_loaded;
        defer script.is_loaded = was_loaded;
        script.is_loaded = true;
        try script.statement();
        try script.expect(after);
    }

    /// Reads `before`, the statements between braces of a function that runs
    /// once the page is loaded, and `after`.
    fn body(script: *Script, before: []const u8, after: []const u8) Error!void {
        const was_loaded = script.is_loaded;
        defer script.is_loaded = was_loaded;
        script.is_loaded = true;
        try script.expect(before);
        try script.expect("{");
        while (!script.peek().isSymbol("}")) try script.statement();
        try script.expect("}");
        try script.expect(after);
    }

    /// Reads the tokens of `code`, which holds no string and no space.
    fn expect(script: *Script, code: []const u8) error{Unread}!void {
        var wanted: Script = .{ .arena = script.arena, .source = code, .selectors = script.selectors, .is_loaded = script.is_loaded };
        while (true) {
            const token = wanted.next();
            if (token.tag == .end) return;
            const found = script.next();
            if (found.tag != token.tag or !std.mem.eql(u8, found.text, token.text)) return error.Unread;
        }
    }

    fn peek(script: *Script) Token {
        const start = script.at;
        defer script.at = start;
        return script.next();
    }

    fn next(script: *Script) Token {
        script.skipSpace();
        const source = script.source;
        const start = script.at;
        if (start == source.len) return .{ .tag = .end, .text = "" };
        const first = source[start];
        if (std.ascii.isAlphabetic(first) or first == '_' or first == '$') {
            while (script.at < source.len and (std.ascii.isAlphanumeric(source[script.at]) or source[script.at] == '_' or source[script.at] == '$')) script.at += 1;
            return .{ .tag = .word, .text = source[start..script.at] };
        }
        if (first == '"' or first == '\'' or first == '`') {
            const end = std.mem.findScalarPos(u8, source, start + 1, first) orelse source.len;
            script.at = @min(end + 1, source.len);
            return .{ .tag = .string, .text = source[start + 1 .. end] };
        }
        script.at += if (std.mem.startsWith(u8, source[start..], "=>")) 2 else 1;
        return .{ .tag = .symbol, .text = source[start..script.at] };
    }

    /// Skips white space and comments, those of HTML among them, which hide a
    /// script from readers that know none.
    fn skipSpace(script: *Script) void {
        const source = script.source;
        while (script.at < source.len) {
            const rest = source[script.at..];
            if (std.ascii.isWhitespace(rest[0])) {
                script.at += 1;
            } else if (std.mem.startsWith(u8, rest, "/*")) {
                script.at = if (std.mem.findPos(u8, source, script.at + 2, "*/")) |end| end + 2 else source.len;
            } else if (std.mem.startsWith(u8, rest, "//") or std.mem.startsWith(u8, rest, "<!--") or std.mem.startsWith(u8, rest, "-->")) {
                script.at = std.mem.findScalarPos(u8, source, script.at, '\n') orelse source.len;
            } else return;
        }
    }
};
