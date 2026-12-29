//! `attr()` in the value of any property (css-values-5 §attr-notation): what
//! an element's attribute puts in its place, written as CSS text that the
//! cascade then reads as it reads a declared one. `content` alone shows an
//! attribute as text by itself where it can (`cascade/Generated.zig`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const registered = @import("../registered.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const css_values = @import("../values.zig");
const Index = @import("../match/Index.zig");
const namespaces = @import("../match/namespaces.zig");
const Tape = @import("../../Tape.zig");
const Customs = @import("Customs.zig");
const Token = tokenizer.Token;

/// A `var()` of no name, whose value is guaranteed-invalid.
const invalid = "var(--)";

/// How deep one `attr()` may lie in the fallback of another.
const max_depth = 32;

/// Keeps in `customs` the value `tokens`, each `attr()` replaced by what
/// `declared` gives it, and returns its run, or null when the text is no
/// value. `arena` holds the text until the caller resets it.
pub noinline fn substitute(gpa: Allocator, arena: Allocator, customs: *Customs, sheet: *const Sheet, declared: Tape.Declared, tokens: []const Token) Allocator.Error!?Sheet.Range {
    var out: Writer.Allocating = .init(arena);
    const substitution: Substitution = .{
        .arena = arena,
        .sheet = sheet,
        .source = customs.sourceOf(sheet.source),
        .declared = declared,
        .w = &out.writer,
    };
    substitution.write(tokens, 0) catch return error.OutOfMemory;
    return customs.declare(gpa, sheet.source, out.written());
}

/// Whether a function of `tokens` is an `attr()`.
pub fn holdsAttr(tokens: []const Token, source: []const u8) bool {
    for (tokens) |token| {
        if (token.tag == .function and isAttr(token.loc.slice(source))) return true;
    }
    return false;
}

fn isAttr(raw: []const u8) bool {
    return tokenizer.eqlKeyword(raw[0 .. raw.len - 1], "attr");
}

const Substitution = struct {
    arena: Allocator,
    sheet: *const Sheet,
    source: []const u8,
    declared: Tape.Declared,
    w: *Writer,

    const Error = Writer.Error || Allocator.Error;

    /// Writes `tokens`, an empty comment between two that no source holds
    /// side by side (css-syntax-3 §9).
    fn write(s: Substitution, tokens: []const Token, depth: u32) Error!void {
        var i: usize = 0;
        while (i < tokens.len) : (i += 1) {
            const raw = tokens[i].loc.slice(s.source);
            if (i != 0 and tokens[i - 1].loc.end != tokens[i].loc.start) try s.w.writeAll("/**/");
            if (tokens[i].tag != .function or !isAttr(raw)) {
                try s.w.writeAll(raw);
                continue;
            }
            const end = css_values.closing(tokens, i);
            if (depth == max_depth) try s.w.writeAll(invalid) else try s.replace(tokens[i + 1 .. end], depth);
            i = end;
        }
    }

    /// "Replace an attr() function", given its arguments: the attribute read
    /// as the type says, or the fallback after the first comma.
    fn replace(s: Substitution, arguments: []const Token, depth: u32) Error!void {
        const comma = css_values.atTop(arguments, .comma);
        const notation = Notation.read(css_values.freeForm(arguments[0 .. comma orelse arguments.len]) orelse &.{}, s.source) orelse return s.w.writeAll(invalid);
        const name = try notation.attributeName(s.arena, s.sheet, s.source);
        const value = if (name) |known| s.declared.attribute(known) else null;
        if (value) |text| if (try s.writeAs(notation.kind, text)) return;
        if (comma) |at| return s.write(css_values.freeForm(arguments[at + 1 ..]) orelse &.{}, depth + 1);
        try s.w.writeAll(if (value == null and notation.kind == .omitted) "\"\"" else invalid);
    }

    /// Writes the attribute's value `text` as `kind` reads it. Returns false,
    /// and writes nothing, when it does not read as one.
    fn writeAs(s: Substitution, kind: Notation.Kind, text: []const u8) Error!bool {
        const trimmed = std.mem.trim(u8, text, Index.whitespace);
        switch (kind) {
            .omitted, .raw_string => {
                try s.w.writeByte('"');
                for (text) |byte| switch (byte) {
                    '"', '\\' => try s.w.print("\\{c}", .{byte}),
                    // A newline ends a string, so its code point stands for it.
                    '\n', '\r', 0x0c => try s.w.print("\\{x} ", .{byte}),
                    else => try s.w.writeByte(byte),
                };
                try s.w.writeByte('"');
                return true;
            },
            .unit => |unit| {
                const source = try s.arena.dupeSentinel(u8, trimmed, 0);
                var t: tokenizer.Tokenizer = .init(source);
                if (t.next().tag != .number or t.next().tag != .eof) return false;
                try s.w.print("{s}{s}", .{ trimmed, unit.slice(s.source) });
                return true;
            },
            .syntax => |syntax| {
                const source = try s.arena.dupeSentinel(u8, trimmed, 0);
                const tokens = try tokensOf(s.arena, source) orelse return false;
                // What the attribute's own functions stand for is known only
                // once they are substituted.
                if (!css_values.hasVar(tokens, source) and registered.compute(syntax, tokens, source) == .invalid) return false;
                try s.w.writeAll(trimmed);
                return true;
            },
        }
    }
};

/// The name and the type that open the arguments of an `attr()`.
pub const Notation = struct {
    /// Null for a name in no namespace, and empty for one after a bare `|`.
    prefix: ?Token.Loc = null,
    name: Token.Loc,
    kind: Kind = .omitted,

    pub const Kind = union(enum) {
        omitted,
        raw_string,
        /// `px`, `%`: the unit that follows the number the attribute is.
        unit: Token.Loc,
        syntax: registered.Syntax,
    };

    /// `<attr-name> <attr-type>?`, or null.
    pub fn read(tokens: []const Token, source: []const u8) ?Notation {
        var reader: css_values.Reader = .{ .tokens = tokens, .source = source };
        var first = reader.next() orelse return null;
        var notation: Notation = .{ .name = first.loc };
        const is_bare = isBar(first, source);
        if (is_bare or (reader.index < tokens.len and isBar(tokens[reader.index], source))) {
            notation.prefix = if (is_bare) .{ .start = first.loc.start, .end = first.loc.start } else first.loc;
            if (!is_bare) {
                if (first.tag != .ident) return null;
                reader.index += 1;
            }
            if (reader.index == tokens.len) return null;
            first = tokens[reader.index];
            reader.index += 1;
            notation.name = first.loc;
        }
        if (first.tag != .ident) return null;
        const kind = reader.next() orelse return notation;
        const raw = kind.loc.slice(source);
        switch (kind.tag) {
            .ident => notation.kind = if (tokenizer.eqlKeyword(raw, "raw-string"))
                .raw_string
            else if (css_values.Unit.parse(raw) != null) .{ .unit = kind.loc } else return null,
            .delim => if (raw[0] == '%') {
                notation.kind = .{ .unit = kind.loc };
            } else return null,
            .function => {
                if (!tokenizer.eqlKeyword(raw[0 .. raw.len - 1], "type")) return null;
                const open = reader.index;
                const close = css_values.closing(tokens, open - 1);
                notation.kind = .{ .syntax = registered.Syntax.parseText(source[kind.loc.end..tokens[close].loc.start]) orelse return null };
                reader.index = @intCast(close + 1);
            },
            else => return null,
        }
        return if (reader.isEnd()) notation else null;
    }

    /// The name under which an element declares the attribute, or null for a
    /// prefix that the sheet does not declare. `arena` holds what it reads
    /// on the way.
    pub fn attributeName(notation: Notation, arena: Allocator, sheet: *const Sheet, source: []const u8) Allocator.Error!?Tape.Attribute.Name {
        var local: std.ArrayList(u8) = .empty;
        try Index.decodeValue(arena, &local, notation.name.slice(source));
        const written = notation.prefix orelse return .fromName(local.items);
        var prefix: std.ArrayList(u8) = .empty;
        try Index.decodeValue(arena, &prefix, written.slice(source));
        const namespace = try namespaces.find(arena, sheet, written.start, prefix.items) orelse return null;
        return if (namespace.len == 0) .fromName(local.items) else namespaces.attributeName(namespace, local.items);
    }

    fn isBar(token: Token, source: []const u8) bool {
        return token.tag == .delim and source[token.loc.start] == '|';
    }
};

/// The tokens of `source`, or null when they are no `<declaration-value>`.
fn tokensOf(arena: Allocator, source: [:0]const u8) Allocator.Error!?[]const Token {
    var tokens: std.ArrayList(Token) = .empty;
    var t: tokenizer.Tokenizer = .init(source);
    var depth: u32 = 0;
    while (true) {
        const token = t.next();
        switch (token.tag) {
            .eof => return if (depth == 0 and t.problem == null) tokens.items else null,
            .bad_string, .bad_url => return null,
            .function, .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => depth = std.math.sub(u32, depth, 1) catch return null,
            else => {},
        }
        try tokens.append(arena, token);
    }
}
