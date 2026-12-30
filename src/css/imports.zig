//! `@import` (css-cascade-5 §at-import): a sheet with each import in its
//! head replaced by the text it names, inside the rules its conditions and
//! layer call for, so the cascade reads one sheet. A sheet that declares
//! namespaces stands in an `@-zui-sheet` rule, which keeps them to it, an
//! imported sheet's `@charset` goes, `appendClosing` closes what its end cuts
//! off, and an escape in an import's URL is not decoded.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Brackets = @import("Brackets.zig");
const parser = @import("parser.zig");
const selector = @import("selector.zig");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Tokenizer = tokenizer.Tokenizer;

/// How deep imports may nest before an import loads nothing, which ends a
/// cycle of imports that `load` did not see as one.
pub const max_depth = 32;

/// How large a sheet `load` reads.
pub const max_bytes = 64 << 20;

/// The text that opens the rule around a sheet with namespaces of its own,
/// and that closes it.
pub const sheet_opening = "@-zui-sheet {\n";
pub const sheet_closing = "\n}\n";

/// One item of a sheet's head, the part before its first rule that is no
/// `@charset`, `@import`, `@namespace` or `@layer` statement.
pub const Item = union(enum) {
    /// Text that stays where it stands: whitespace, comments and `@layer`
    /// statements.
    text: Token.Loc,
    /// A `@charset` rule.
    charset: Token.Loc,
    /// A `@namespace` rule.
    namespace: Token.Loc,
    /// An `@import` rule.
    import: Import,
    /// The rest of the sheet.
    body: Token.Loc,
};

/// What an `@import` rule says.
pub const Import = struct {
    /// The text of its URL string, or what `url()` holds, its escapes as they
    /// are written.
    url: []const u8,
    layer: Layer = .none,
    /// The condition of `supports()`, or empty for none.
    supports: []const u8 = "",
    /// Whether `supports()` holds a declaration, which `@supports` takes
    /// in parentheses.
    is_declaration: bool = false,
    /// The media query list, or empty for none.
    media: []const u8 = "",

    pub const Layer = union(enum) {
        none,
        anonymous,
        named: []const u8,
    };

    /// The URL with its escapes decoded (css-syntax-3 §4.3.7), which the
    /// caller owns.
    pub fn urlAlloc(import: Import, gpa: Allocator) Allocator.Error![]u8 {
        var url: std.ArrayList(u8) = .empty;
        defer url.deinit(gpa);
        var points: tokenizer.CodePoints = .{ .raw = import.url };
        while (points.next()) |point| {
            var bytes: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(point, &bytes) catch unreachable;
            try url.appendSlice(gpa, bytes[0..len]);
        }
        return url.toOwnedSlice(gpa);
    }

    /// The text that opens the rules the import puts its sheet inside, in
    /// parts, the unused ones empty.
    pub fn openingParts(import: Import) [11][]const u8 {
        var parts: [11][]const u8 = @splat("");
        if (import.media.len != 0) parts[0..3].* = .{ "@media ", import.media, " {\n" };
        if (import.supports.len != 0) {
            parts[3..8].* = .{ "@supports ", if (import.is_declaration) "(" else "", import.supports, if (import.is_declaration) ")" else "", " {\n" };
        }
        switch (import.layer) {
            .none => {},
            .anonymous => parts[8] = "@layer {\n",
            .named => |name| parts[8..11].* = .{ "@layer ", name, " {\n" },
        }
        return parts;
    }

    /// The text that closes what `openingParts` opens.
    pub fn closing(import: Import) []const u8 {
        const count = @as(u2, @intFromBool(import.media.len != 0)) + @intFromBool(import.supports.len != 0) + @intFromBool(import.layer != .none);
        return ([_][]const u8{ "\n", "\n}\n", "\n}}\n", "\n}}}\n" })[count];
    }
};

/// The items of a sheet's head, in the sheet's order.
pub const Head = struct {
    source: [:0]const u8,
    tokens: Tokenizer,
    /// Where the next item starts.
    at: u32,
    is_done: bool = false,

    pub fn init(source: [:0]const u8) Head {
        const tokens: Tokenizer = .init(source);
        // A byte order mark goes with the sheet it starts.
        return .{ .source = source, .tokens = tokens, .at = tokens.index };
    }

    /// The next item, or null after the body.
    pub fn next(head: *Head) ?Item {
        if (head.is_done) return null;
        const start = head.at;
        const before = head.tokens;
        const token = head.tokens.next();
        switch (token.tag) {
            .eof => {
                head.is_done = true;
                return if (start == head.source.len) null else .{ .text = .{ .start = start, .end = @intCast(head.source.len) } };
            },
            .whitespace, .cdo, .cdc => return head.take(start, token.loc.end, .text),
            .at_keyword => {
                const at = parser.lookupAtRule(head.source[token.loc.start..token.loc.end]);
                var reading = head.tokens;
                const end, const has_block = head.ruleEnd(true);
                // The parser drops a rule that is not valid, such as an
                // import that names no URL, one that wants a block and has
                // none, or one that CSS does not define, and the head goes
                // on after it.
                if (has_block) return switch (at orelse .import) {
                    .charset, .import, .namespace => head.take(start, end, .text),
                    else => head.bodyFrom(start, before),
                };
                return switch (at orelse .layer) {
                    .charset => head.take(start, end, .charset),
                    .namespace => head.take(start, end, .namespace),
                    .import => {
                        const import = importOf(head.source, &reading) orelse return head.take(start, end, .text);
                        head.at = end;
                        return .{ .import = import };
                    },
                    else => head.take(start, end, .text),
                };
            },
            else => {
                head.tokens = before;
                const end, const has_block = head.ruleEnd(false);
                if (!has_block or head.isStyleRule(start)) return head.bodyFrom(start, before);
                return head.take(start, end, .text);
            },
        }
    }

    /// Whether the qualified rule at `start` has a selector list that CSS
    /// reads, without which it is no valid rule.
    fn isStyleRule(head: *const Head, start: u32) bool {
        var tokens = head.tokens;
        tokens.index = start;
        var brackets: Brackets = .{};
        const open: u32 = while (true) {
            const token = tokens.next();
            switch (token.tag) {
                .eof => return true,
                .l_brace => if (brackets.len == 0) break token.loc.start else return false,
                else => brackets.next(token.tag),
            }
            if (brackets.len > Brackets.max_depth) return false;
        };
        var parts: selector.Buffer(selector.Part) = .{ .items = &.{} };
        _ = selector.parseList(head.source, .{ .start = start, .end = open }, .complex, &parts, null) catch return false;
        return true;
    }

    fn take(head: *Head, start: u32, end: u32, comptime tag: std.meta.Tag(Item)) Item {
        head.at = end;
        return @unionInit(Item, @tagName(tag), .{ .start = start, .end = end });
    }

    fn bodyFrom(head: *Head, start: u32, before: Tokenizer) Item {
        head.tokens = before;
        head.is_done = true;
        return .{ .body = .{ .start = start, .end = @intCast(head.source.len) } };
    }

    /// Reads to the end of the rule whose first token was just read: past
    /// the block that ends it, past the `;` that ends an at-rule, as
    /// `is_at_rule` says it is, or to the end of the sheet. Returns where it
    /// ends and whether it has a block.
    fn ruleEnd(head: *Head, is_at_rule: bool) struct { u32, bool } {
        var depth: u32 = 0;
        var has_block = false;
        while (true) {
            const token = head.tokens.next();
            switch (token.tag) {
                .eof => return .{ @intCast(head.source.len), has_block },
                .function, .l_paren, .l_bracket => depth += 1,
                .r_paren, .r_bracket => depth -|= 1,
                .l_brace => {
                    if (depth == 0) has_block = true;
                    depth += 1;
                },
                .r_brace => {
                    depth -|= 1;
                    if (depth == 0 and has_block) return .{ token.loc.end, true };
                },
                .semicolon => if (depth == 0 and is_at_rule) return .{ token.loc.end, false },
                else => {},
            }
        }
    }
};

/// What the prelude of an `@import` read from `tokens` says, or null when
/// it names no URL.
fn importOf(source: [:0]const u8, tokens: *Tokenizer) ?Import {
    var first = nextSolid(tokens);
    var import: Import = .{
        .url = switch (first.tag) {
            .string => stringText(source, first),
            .url => url: {
                const text = source[first.loc.start + 4 .. first.loc.end];
                // The end of the sheet may stand where the `)` would.
                const inner = if (std.mem.endsWith(u8, text, ")")) text[0 .. text.len - 1] else text;
                break :url std.mem.trim(u8, inner, " \t\n\r\x0c");
            },
            .function => url: {
                if (!std.ascii.eqlIgnoreCase(source[first.loc.start .. first.loc.end - 1], "url")) return null;
                const string = nextSolid(tokens);
                if (string.tag != .string) return null;
                const close = nextSolid(tokens);
                if (close.tag != .r_paren and close.tag != .eof) return null;
                break :url stringText(source, string);
            },
            else => return null,
        },
    };
    first = nextSolid(tokens);
    if (first.tag == .ident and std.ascii.eqlIgnoreCase(first.loc.slice(source), "layer")) {
        import.layer = .anonymous;
        first = nextSolid(tokens);
    } else if (first.tag == .function and std.ascii.eqlIgnoreCase(first.loc.slice(source), "layer(")) {
        import.layer = .{ .named = argumentOf(source, tokens) orelse return null };
        first = nextSolid(tokens);
    }
    if (first.tag == .function and std.ascii.eqlIgnoreCase(first.loc.slice(source), "supports(")) {
        var probe = tokens.*;
        const name = nextSolid(&probe);
        import.is_declaration = name.tag == .ident and nextSolid(&probe).tag == .colon;
        import.supports = argumentOf(source, tokens) orelse return null;
        first = nextSolid(tokens);
    }
    if (first.tag != .semicolon) {
        var last = first;
        while (true) {
            const token = tokens.next();
            if (token.tag == .semicolon or token.tag == .eof) break;
            if (token.tag != .whitespace) last = token;
        }
        import.media = source[first.loc.start..last.loc.end];
    }
    return import;
}

/// What a string token holds between its quotes. The end of the sheet may
/// stand where the closing quote would.
fn stringText(source: [:0]const u8, token: Token) []const u8 {
    const text = token.loc.slice(source);
    const is_closed = text.len >= 2 and text[text.len - 1] == text[0] and trailingBackslashes(text[0 .. text.len - 1]) % 2 == 0;
    return text[1 .. text.len - @intFromBool(is_closed)];
}

/// How many `\` end `text`.
fn trailingBackslashes(text: []const u8) usize {
    var count: usize = 0;
    while (count < text.len and text[text.len - 1 - count] == '\\') count += 1;
    return count;
}

/// Appends to `out` the text that closes what the end of `source` cuts off, as
/// the end of a sheet closes it in CSS Syntax Level 3: a comment (§4.3.2), a
/// string (§4.3.5), a url (§4.3.6), an escape (§4.3.7), each open block and
/// function innermost first (§5.5.4, §5.5.9, §5.5.10), an at-rule's prelude
/// with a `;` (§5.5.2), and a qualified rule's prelude with an empty block
/// (§5.5.3). Appends nothing for a sheet that ends between two rules.
pub fn appendClosing(gpa: Allocator, out: *std.ArrayList(u8), source: [:0]const u8) Allocator.Error!void {
    var walk: Walk = .{ .tokens = .init(source) };
    var prelude: enum { none, at_rule, qualified } = .none;
    // Whether the token the end cut off is closed, with the brackets
    // around it.
    var is_tail_written = false;
    while (true) {
        const token = walk.next();
        const opens: ?u8 = switch (token.tag) {
            .eof => break,
            .whitespace, .cdo, .cdc => continue,
            .at_keyword => {
                if (prelude == .none) prelude = .at_rule;
                continue;
            },
            .semicolon => {
                // A `;` ends an at-rule, and is one more token of a
                // qualified rule's prelude, which it may even start.
                prelude = if (prelude == .at_rule) .none else .qualified;
                continue;
            },
            .l_brace => '}',
            .l_paren, .function => ')',
            .l_bracket => ']',
            else => null,
        };
        if (opens) |close| {
            const is_cut = try walk.skipBlock(gpa, out, close);
            // A `{}` block ends the rule it belongs to.
            if (close == '}') {
                if (is_cut) return;
                prelude = .none;
                continue;
            }
            // Brackets the end cut off are closed, and the prelude they
            // stand in is still to end.
            if (is_cut) {
                if (prelude == .none) prelude = .qualified;
                is_tail_written = true;
                break;
            }
        }
        if (prelude == .none) prelude = .qualified;
    }
    if (!is_tail_written) try walk.appendTail(gpa, out);
    switch (prelude) {
        .none => {},
        .at_rule => try out.append(gpa, ';'),
        .qualified => try out.appendSlice(gpa, "{}"),
    }
}

/// A walk over the tokens of a sheet that knows which token the end of
/// the sheet cut off.
const Walk = struct {
    tokens: Tokenizer,
    /// The token before the end of the sheet, and the parse error it was
    /// read with, if any.
    last: ?Token = null,
    last_problem: ?tokenizer.Problem = null,
    /// The parse error the end of the sheet itself was read with: a
    /// comment it cut off.
    end_problem: ?tokenizer.Problem = null,

    fn next(walk: *Walk) Token {
        walk.tokens.problem = null;
        const token = walk.tokens.next();
        if (token.tag == .eof) {
            walk.end_problem = walk.tokens.problem;
        } else {
            walk.last = token;
            walk.last_problem = walk.tokens.problem;
        }
        return token;
    }

    /// Reads to the `close` of the block or function just opened. Returns
    /// whether the sheet ended first, having appended what closes it. `out`
    /// keeps what closes each open bracket meanwhile, so that a sheet may nest
    /// as deep as it is long.
    fn skipBlock(walk: *Walk, gpa: Allocator, out: *std.ArrayList(u8), close: u8) Allocator.Error!bool {
        const start = out.items.len;
        try out.append(gpa, close);
        while (out.items.len > start) {
            const token = walk.next();
            switch (token.tag) {
                .eof => {
                    const closers = out.items.len - start;
                    try walk.appendTail(gpa, out);
                    std.mem.reverse(u8, out.items[start..][0..closers]);
                    std.mem.rotate(u8, out.items[start..], closers);
                    return true;
                },
                .l_brace => try out.append(gpa, '}'),
                .l_paren, .function => try out.append(gpa, ')'),
                .l_bracket => try out.append(gpa, ']'),
                // One that closes another kind is a token of the block.
                .r_brace, .r_paren, .r_bracket => if (walk.tokens.buffer[token.loc.start] == out.getLast()) {
                    out.items.len -= 1;
                },
                else => {},
            }
        }
        return false;
    }

    /// Appends what ends the token that the end of the sheet cut off.
    fn appendTail(walk: *const Walk, gpa: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (walk.end_problem != null) return out.appendSlice(gpa, "*/");
        const token = walk.last orelse return;
        if (walk.last_problem == null) return;
        if (token.loc.end != walk.tokens.buffer.len) return;
        const text = token.loc.slice(walk.tokens.buffer);
        const is_escaping = trailingBackslashes(text) % 2 == 1;
        switch (token.tag) {
            .string => {
                // A `\` before the end of the sheet holds nothing in a
                // string, and a newline after it is a continuation.
                if (is_escaping) try out.append(gpa, '\n');
                try out.append(gpa, text[0]);
            },
            .url, .bad_url => {
                // A bad url may have ended at its `)`. A `)` after a `\`
                // is an escaped one, which ends nothing.
                const ends = std.mem.endsWith(u8, text, ")") and trailingBackslashes(text[0 .. text.len - 1]) % 2 == 0;
                if (token.tag == .bad_url and ends) return;
                if (is_escaping) try out.appendSlice(gpa, "FFFD ");
                try out.append(gpa, ')');
            },
            // An escape that the end of the sheet cuts off is U+FFFD.
            else => if (is_escaping) try out.appendSlice(gpa, "FFFD "),
        }
    }
};

/// The longest text that closes a rule and the token before its end.
const max_tail = "FFFD ){}".len;

/// What `appendClosing` appends for `source`, in the compiler.
pub fn closingOf(comptime source: [:0]const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(10_000 + 400 * source.len);
        // Each bracket that needs closing is a byte of the source.
        var buffer: [source.len + max_tail]u8 = undefined;
        var out: std.ArrayList(u8) = .initBuffer(&buffer);
        appendClosing(.failing, &out, source) catch unreachable;
        const final = out.items[0..].*;
        return &final;
    }
}

/// The next token that is no whitespace.
fn nextSolid(tokens: *Tokenizer) Token {
    while (true) {
        const token = tokens.next();
        if (token.tag != .whitespace) return token;
    }
}

/// The text inside the function whose name was just read, trimmed, up to
/// its `)`, or null when the sheet ends first.
fn argumentOf(source: [:0]const u8, tokens: *Tokenizer) ?[]const u8 {
    const start = tokens.index;
    var depth: u32 = 0;
    while (true) {
        const token = tokens.next();
        switch (token.tag) {
            .eof => return null,
            .function, .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_bracket, .r_brace => depth -|= 1,
            .r_paren => if (depth == 0) return std.mem.trim(u8, source[start..token.loc.start], " \t\n\r\x0c") else {
                depth -= 1;
            },
            else => {},
        }
    }
}

/// The directory that `url` in the sheet at `importer` is relative to, or
/// null for the directory the outermost sheet is read from.
fn dirOf(importer: []const u8, url: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, url, "/")) null else std.Io.Dir.path.dirnamePosix(importer);
}

/// The path of the sheet that `url` names in the sheet at `importer`,
/// which the caller owns.
fn pathIn(gpa: Allocator, importer: []const u8, url: []const u8) Allocator.Error![]u8 {
    const found = dirOf(importer, url) orelse return gpa.dupe(u8, std.mem.trimStart(u8, url, "/"));
    return std.mem.concat(gpa, u8, &.{ found, "/", url });
}

/// What `load` could not read, for an app to report.
pub const Diagnostics = struct {
    failures: std.ArrayList(Failure) = .empty,

    pub const Failure = struct {
        /// The path of the imported sheet, relative to the directory.
        path: []const u8,
        err: anyerror,
    };

    pub fn deinit(diagnostics: *Diagnostics, gpa: Allocator) void {
        for (diagnostics.failures.items) |failure| gpa.free(failure.path);
        diagnostics.failures.deinit(gpa);
        diagnostics.* = undefined;
    }
};

pub const LoadError = Io.Dir.ReadFileAllocError;

/// The text of the sheet at `path` in `dir`, with each import in its head
/// replaced by the text of the sheet it names, read relative to the sheet
/// that imports it. An imported sheet that cannot be read, or that imports
/// a sheet that imports it, loads nothing and is noted in `diagnostics`.
/// The caller owns the text.
pub fn load(gpa: Allocator, io: Io, dir: Io.Dir, path: []const u8, diagnostics: ?*Diagnostics) LoadError![:0]u8 {
    const source = try dir.readFileAllocOptions(io, path, gpa, .limited(max_bytes), .of(u8), 0);
    defer gpa.free(source);
    var loader: Loader = .{ .gpa = gpa, .io = io, .dir = dir, .diagnostics = diagnostics };
    defer loader.out.deinit(gpa);
    try loader.write(path, source, false);
    return loader.out.toOwnedSliceSentinel(gpa, 0);
}

const Loader = struct {
    gpa: Allocator,
    io: Io,
    dir: Io.Dir,
    diagnostics: ?*Diagnostics,
    out: std.ArrayList(u8) = .empty,
    /// The paths of the sheets being written, the outermost first.
    stack: [max_depth][]const u8 = undefined,
    depth: u32 = 0,

    fn write(loader: *Loader, path: []const u8, source: [:0]const u8, is_imported: bool) Allocator.Error!void {
        const gpa = loader.gpa;
        loader.stack[loader.depth] = path;
        loader.depth += 1;
        defer loader.depth -= 1;
        // A sheet alone in the text keeps its namespaces with no rule
        // around it.
        var is_alone = !is_imported;
        var has_namespace = false;
        var head: Head = .init(source);
        while (head.next()) |item| switch (item) {
            .text, .body => |loc| try loader.out.appendSlice(gpa, loc.slice(source)),
            .charset => {},
            .namespace => |loc| {
                if (!has_namespace and !is_alone) try loader.out.appendSlice(gpa, sheet_opening);
                has_namespace = true;
                try loader.out.appendSlice(gpa, loc.slice(source));
            },
            // One after a `@namespace` rule is misplaced and imports
            // nothing (css-cascade-5 §at-import).
            .import => |import| if (!has_namespace) {
                is_alone = false;
                try loader.writeImport(path, import);
            },
        };
        // A sheet that is not alone ends where its own text ends.
        if (!is_alone) try appendClosing(gpa, &loader.out, source);
        if (!is_alone and has_namespace) try loader.out.appendSlice(gpa, sheet_closing);
    }

    fn writeImport(loader: *Loader, importer: []const u8, import: Import) Allocator.Error!void {
        const gpa = loader.gpa;
        for (import.openingParts()) |part| try loader.out.appendSlice(gpa, part);
        try loader.writeImported(importer, import);
        try loader.out.appendSlice(gpa, import.closing());
    }

    fn writeImported(loader: *Loader, importer: []const u8, import: Import) Allocator.Error!void {
        const gpa = loader.gpa;
        const url = try import.urlAlloc(gpa);
        defer gpa.free(url);
        const path = try pathIn(gpa, importer, url);
        defer gpa.free(path);
        const is_cycle = for (loader.stack[0..loader.depth]) |outer| {
            if (std.mem.eql(u8, outer, path)) break true;
        } else false;
        if (is_cycle or loader.depth == max_depth) return loader.fail(path, error.ImportCycle);
        const source = loader.dir.readFileAllocOptions(loader.io, path, gpa, .limited(max_bytes), .of(u8), 0) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return loader.fail(path, err),
        };
        defer gpa.free(source);
        try loader.write(path, source, true);
    }

    fn fail(loader: *Loader, path: []const u8, err: anyerror) Allocator.Error!void {
        const diagnostics = loader.diagnostics orelse return;
        const owned = try loader.gpa.dupe(u8, path);
        errdefer loader.gpa.free(owned);
        try diagnostics.failures.append(loader.gpa, .{ .path = owned, .err = err });
    }
};

/// The text of the sheet at `path`, with each import in its head replaced
/// by the text of the sheet it names, as `load` does, in the compiler.
/// `Files.embed(path)` gives the text of the sheet at `path`, relative to
/// the app's file that declares `Files`:
///
///     const Files = struct {
///         pub fn embed(comptime path: []const u8) [:0]const u8 {
///             return @embedFile(path);
///         }
///     };
///     const compiled = zui.css.sheet(zui.css.imports.embed(Files, "app.css"));
///
/// A sheet that cannot be read is a compile error, as `@embedFile` makes
/// it, and so is a cycle of imports.
pub fn embed(comptime Files: type, comptime path: []const u8) [:0]const u8 {
    comptime {
        const text = embedIn(Files, path, Files.embed(path), false, &.{});
        var terminated: [text.len:0]u8 = undefined;
        @memcpy(&terminated, text);
        const final = terminated;
        return &final;
    }
}

fn embedIn(comptime Files: type, comptime path: []const u8, comptime source: [:0]const u8, comptime is_imported: bool, comptime outer: []const []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000 + 200 * source.len);
        for (outer) |known| {
            if (std.mem.eql(u8, known, path)) @compileError("the import of '" ++ path ++ "' makes a cycle");
        }
        var out: []const u8 = "";
        var is_alone = !is_imported;
        var has_namespace = false;
        var head: Head = .init(source);
        while (head.next()) |item| switch (item) {
            .text, .body => |loc| out = out ++ loc.slice(source),
            .charset => {},
            .namespace => |loc| {
                if (!has_namespace and !is_alone) out = out ++ sheet_opening;
                has_namespace = true;
                out = out ++ loc.slice(source);
            },
            .import => |import| if (!has_namespace) {
                is_alone = false;
                for (import.openingParts()) |part| out = out ++ part;
                const imported = if (dirOf(path, import.url)) |found| found ++ "/" ++ import.url else std.mem.trimStart(u8, import.url, "/");
                out = out ++ embedIn(Files, imported, Files.embed(imported), true, outer ++ .{path}) ++ import.closing();
            },
        };
        if (!is_alone) out = out ++ closingOf(source);
        if (!is_alone and has_namespace) out = out ++ sheet_closing;
        return out;
    }
}

const testing = std.testing;

test "the head of a sheet reads as its imports, its namespaces and the text around them" {
    const source =
        \\@charset "utf-8";
        \\@layer a, b;
        \\@import url(one.css) layer;
        \\@import url("two.css") layer(b.c) supports(display: grid) screen and (width > 1px);
        \\@import "three.css" supports(selector(a) and (color: red));
        \\@namespace url(x);
        \\.a { padding: 1px }
        \\@import "late.css";
    ;
    var head: Head = .init(source);
    var imports: [3]Import = undefined;
    var count: usize = 0;
    var body: []const u8 = "";
    var namespaces: usize = 0;
    while (head.next()) |item| switch (item) {
        .import => |import| {
            imports[count] = import;
            count += 1;
        },
        .namespace => namespaces += 1,
        .body => |loc| body = loc.slice(source),
        .text, .charset => {},
    };
    try testing.expectEqual(3, count);
    try testing.expectEqual(1, namespaces);
    try testing.expectEqualStrings("one.css", imports[0].url);
    try testing.expectEqual(Import.Layer.anonymous, imports[0].layer);
    try testing.expectEqualStrings("two.css", imports[1].url);
    try testing.expectEqualStrings("b.c", imports[1].layer.named);
    try testing.expectEqualStrings("display: grid", imports[1].supports);
    try testing.expect(imports[1].is_declaration);
    try testing.expectEqualStrings("screen and (width > 1px)", imports[1].media);
    try testing.expectEqualStrings("selector(a) and (color: red)", imports[2].supports);
    try testing.expect(!imports[2].is_declaration);
    try testing.expectEqualStrings("", imports[2].media);
    // An import after a style rule is the body's, which the parser refuses.
    try testing.expectEqualStrings(".a { padding: 1px }\n@import \"late.css\";", body);
}

/// Writes the files of `files` into `dir`, each a path and its text.
fn writeFiles(dir: Io.Dir, files: []const [2][]const u8) !void {
    for (files) |file| {
        if (std.Io.Dir.path.dirnamePosix(file[0])) |sub| try dir.createDirPath(testing.io, sub);
        try dir.writeFile(testing.io, .{ .sub_path = file[0], .data = file[1] });
    }
}

test "load puts each imported sheet in the place of its import, read relative to the sheet that imports it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFiles(tmp.dir, &.{
        .{ "app.css", "@import \"theme/base.css\" layer(base);\n@import url(missing.css);\n@namespace url(x);\n.a { padding: 1px }\n" },
        .{ "theme/base.css", "@charset \"utf-8\";\n@import \"colors.css\" supports(display: grid) (min-width: 1px);\n@namespace y url(y);\n.a { margin: 2px }\n" },
        .{ "theme/colors.css", ".b { color: red }\n" },
    });
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit(testing.allocator);
    const text = try load(testing.allocator, testing.io, tmp.dir, "app.css", &diagnostics);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(
        \\@layer base {
        \\
        \\@media (min-width: 1px) {
        \\@supports (display: grid) {
        \\.b { color: red }
        \\
        \\}}
        \\
        \\@-zui-sheet {
        \\@namespace y url(y);
        \\.a { margin: 2px }
        \\
        \\}
        \\
        \\}
        \\
        \\
        \\
        \\@-zui-sheet {
        \\@namespace url(x);
        \\.a { padding: 1px }
        \\
        \\}
        \\
    , text);
    try testing.expectEqual(1, diagnostics.failures.items.len);
    try testing.expectEqualStrings("missing.css", diagnostics.failures.items[0].path);
    try testing.expectEqual(error.FileNotFound, diagnostics.failures.items[0].err);
}

test "load decodes the escapes of an import's URL" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFiles(tmp.dir, &.{
        .{ "app.css", "@import url(a\\(b.css);\n@import \"\\63 .css\";\n" },
        .{ "a(b.css", ".a { margin: 2px }\n" },
        .{ "c.css", ".c { margin: 3px }\n" },
    });
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit(testing.allocator);
    const text = try load(testing.allocator, testing.io, tmp.dir, "app.css", &diagnostics);
    defer testing.allocator.free(text);
    try testing.expectEqual(0, diagnostics.failures.items.len);
    try testing.expect(std.mem.find(u8, text, ".a { margin: 2px }") != null);
    try testing.expect(std.mem.find(u8, text, ".c { margin: 3px }") != null);
}

test "an import of a sheet that imports it loads nothing the second time" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFiles(tmp.dir, &.{
        .{ "a.css", "@import \"b.css\";\n.a { padding: 1px }\n" },
        .{ "b.css", "@import \"a.css\";\n.b { padding: 2px }\n" },
    });
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit(testing.allocator);
    const text = try load(testing.allocator, testing.io, tmp.dir, "a.css", &diagnostics);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("\n\n.b { padding: 2px }\n\n\n.a { padding: 1px }\n", text);
    try testing.expectEqual(error.ImportCycle, diagnostics.failures.items[0].err);
}

test "embed puts the imported sheets in place in the compiler" {
    const Files = struct {
        pub fn embed(comptime path: []const u8) [:0]const u8 {
            if (comptime std.mem.eql(u8, path, "app.css")) return "@import \"parts/card.css\" layer(parts);\n.card { padding: 1px }\n";
            if (comptime std.mem.eql(u8, path, "parts/card.css")) return ".card { margin: 2px }\n";
            @compileError("no file " ++ path);
        }
    };
    const text = comptime embed(Files, "app.css");
    try testing.expectEqualStrings("@layer parts {\n.card { margin: 2px }\n\n}\n\n.card { padding: 1px }\n", text);
    try testing.expectEqual(0, text[text.len]);
}

test appendClosing {
    const cases = [_][2][:0]const u8{
        // Between two rules nothing is open.
        .{ "", "" },
        .{ ".a { color: red }\n", "" },
        .{ "@import 'a.css';", "" },
        // Blocks and functions close innermost first.
        .{ ".a { color: red", "}" },
        .{ "@media print { .a { width: calc(1px + (2px", "))}}" },
        .{ ".a[b", "]{}" },
        .{ "@media (width > 1px", ");" },
        // A prelude ends as its rule ends it.
        .{ ".a", "{}" },
        .{ "@import 'a.css'", ";" },
        .{ "@media print", ";" },
        .{ ".a {} }", "{}" },
        // A token the end cuts off closes first.
        .{ ".a {} /* b", "*/" },
        .{ ".a { content: \"x", "\"}" },
        .{ ".a { content: 'x\\", "\n'}" },
        .{ ".a { background: url(x", ")}" },
        .{ ".a { background: url(x\\", "FFFD )}" },
        .{ ".a { background: url( x\\)", ")}" },
        .{ ".a { background: url(x y)", "}" },
        .{ ".a { background: url(x y\\)", ")}" },
        .{ ".a\\", "FFFD {}" },
        .{ "@import \"a.css", "\";" },
    };
    inline for (cases) |case| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        try appendClosing(testing.allocator, &out, case[0]);
        try testing.expectEqualStrings(case[1], out.items);
        try testing.expectEqualStrings(case[1], comptime closingOf(case[0]));
    }
}

test "an imported sheet that its end cuts off ends where its text ends, at run time and in the compiler" {
    const app = "@import \"cut.css\";\n@import \"string.css\" layer(x);\n.a { padding: 1px }\n";
    const cut = ".b { color: red; .c { margin: calc(1px + 2px";
    const string = ".d { content: \"x";
    const expected = ".b { color: red; .c { margin: calc(1px + 2px)}}\n\n@layer x {\n.d { content: \"x\"}\n}\n\n.a { padding: 1px }\n";

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFiles(tmp.dir, &.{ .{ "app.css", app }, .{ "cut.css", cut }, .{ "string.css", string } });
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit(testing.allocator);
    const text = try load(testing.allocator, testing.io, tmp.dir, "app.css", &diagnostics);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
    try testing.expectEqual(0, diagnostics.failures.items.len);

    const Files = struct {
        pub fn embed(comptime path: []const u8) [:0]const u8 {
            if (comptime std.mem.eql(u8, path, "app.css")) return app;
            if (comptime std.mem.eql(u8, path, "cut.css")) return cut;
            if (comptime std.mem.eql(u8, path, "string.css")) return string;
            @compileError("no file " ++ path);
        }
    };
    try testing.expectEqualStrings(expected, comptime embed(Files, "app.css"));
}

test "the head reads past a rule CSS drops, and ends at the first it keeps" {
    const source =
        \\@media print; @import url(a.css) { b {} } @frob { c {} } 1bad { color: red } p:frob {}
        \\@\69mport url(b.css);
        \\@n\61mespace url(x);
        \\a { color: red }
        \\@import url(c.css);
    ;
    var head: Head = .init(source);
    var imports: u32 = 0;
    var namespaces: u32 = 0;
    while (head.next()) |item| switch (item) {
        .import => |import| {
            imports += 1;
            try testing.expectEqualStrings("b.css", import.url);
        },
        .namespace => |loc| {
            namespaces += 1;
            try testing.expectEqualStrings("@n\\61mespace url(x);", loc.slice(source));
        },
        .body => |loc| try testing.expectStringStartsWith(loc.slice(source), "a { color: red }"),
        .text => {},
        .charset => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(1, imports);
    try testing.expectEqual(1, namespaces);
}

test "the head reads past a rule that nests past the limit" {
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    for (0..40 * Brackets.max_depth) |_| try source.appendSlice(testing.allocator, ":is(");
    try source.append(testing.allocator, 'a');
    try source.appendNTimes(testing.allocator, ')', 40 * Brackets.max_depth);
    try source.appendSlice(testing.allocator, " { }\n@import \"one.css\";");
    const text = try source.toOwnedSliceSentinel(testing.allocator, 0);
    defer testing.allocator.free(text);
    var head: Head = .init(text);
    var imports: u32 = 0;
    while (head.next()) |item| if (item == .import) {
        imports += 1;
    };
    try testing.expectEqual(1, imports);
}

test "the head reads past a statement CSS drops, and an import the end of the sheet cuts off" {
    // An at-rule no one defines and an import with no url are dropped by
    // the parser and end no head, so the import after them loads.
    const source = "@frob x;\n@import;\n@import \"one.css\";\n@import url(two.css";
    var head: Head = .init(source);
    var urls: [2][]const u8 = undefined;
    var count: usize = 0;
    var body: ?Token.Loc = null;
    while (head.next()) |item| switch (item) {
        .import => |import| {
            urls[count] = import.url;
            count += 1;
        },
        .body => |loc| body = loc,
        .text, .charset, .namespace => {},
    };
    try testing.expectEqual(2, count);
    try testing.expectEqualStrings("one.css", urls[0]);
    try testing.expectEqualStrings("two.css", urls[1]);
    if (body) |loc| try testing.expectEqualStrings("", loc.slice(source));
}
