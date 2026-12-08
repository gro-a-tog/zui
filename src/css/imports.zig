//! `@import` (css-cascade-5 §at-import): a sheet with each import in its
//! head replaced by the text of the sheet it names, so that the cascade
//! reads one sheet. The imported text goes inside the rules that the
//! import's conditions and layer call for, outermost first:
//!
//!     @import "theme.css" layer(base) supports(display: grid) screen;
//!
//! becomes
//!
//!     @media screen {
//!     @supports (display: grid) {
//!     @layer base {
//!     ...the text of theme.css...
//!     }}}
//!
//! which applies the imported rules where the conditions hold, in the
//! layer, at the place of the import, as the specification puts them. An
//! imported sheet's own imports are put in its text the same way, relative
//! to it. Its `@charset` goes, and so do its `@namespace` rules, since a
//! namespace prefix belongs to the sheet that declares it and every zui
//! element is in the default namespace of the sheet that matches it. The
//! importing sheet's `@namespace` rules go before the imported text, as the
//! grammar of a sheet asks.
//!
//! `load` reads the sheets through `std.Io` at run time, relative to a
//! directory, and `embed` in the compiler, through a namespace of the app
//! that embeds each file, for `css.sheet`. An escape in an import's URL is
//! not decoded.
//!
//! `Head` reads a sheet's head as `std.mem.TokenIterator` reads tokens, one
//! item for each `next`, and `load` reads a file as
//! `std.Io.Dir.readFileAlloc` does, relative to the directory it is given.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Tokenizer = tokenizer.Tokenizer;

/// How deep imports may nest before an import loads nothing, which ends a
/// cycle of imports that `load` did not see as one.
pub const max_depth = 32;

/// How large a sheet `load` reads.
pub const max_bytes = 64 << 20;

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
    /// The text of its URL string, or what `url()` holds.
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
                const name = head.source[token.loc.start + 1 .. token.loc.end];
                const prelude = head.tokens;
                if (head.statementEnd()) |end| {
                    if (std.ascii.eqlIgnoreCase(name, "charset")) return head.take(start, end, .charset);
                    if (std.ascii.eqlIgnoreCase(name, "namespace")) return head.take(start, end, .namespace);
                    if (std.ascii.eqlIgnoreCase(name, "layer")) return head.take(start, end, .text);
                    if (std.ascii.eqlIgnoreCase(name, "import")) {
                        head.at = end;
                        var reading = prelude;
                        return .{ .import = importOf(head.source, &reading) orelse return head.bodyFrom(start, before) };
                    }
                }
                return head.bodyFrom(start, before);
            },
            else => return head.bodyFrom(start, before),
        }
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

    /// Reads to the `;` that ends the rule whose name was just read, and
    /// returns where the rule ends, or null when it has a block or the
    /// sheet ends first.
    fn statementEnd(head: *Head) ?u32 {
        var depth: u32 = 0;
        while (true) {
            const token = head.tokens.next();
            switch (token.tag) {
                .eof => return null,
                .function, .l_paren, .l_bracket => depth += 1,
                .r_paren, .r_bracket => depth -|= 1,
                .l_brace => if (depth == 0) return null else {
                    depth += 1;
                },
                .r_brace => depth -|= 1,
                .semicolon => if (depth == 0) return token.loc.end,
                else => {},
            }
        }
    }
};

/// What the prelude of an `@import` read from `tokens` says, or null when
/// it names no URL.
fn importOf(source: [:0]const u8, tokens: *Tokenizer) ?Import {
    var first = nextSolid(tokens);
    var import: Import = .{ .url = switch (first.tag) {
        .string => source[first.loc.start + 1 .. first.loc.end - 1],
        .url => std.mem.trim(u8, source[first.loc.start + 4 .. first.loc.end - 1], " \t\n\r\x0c"),
        .function => url: {
            if (!std.ascii.eqlIgnoreCase(source[first.loc.start .. first.loc.end - 1], "url")) return null;
            const string = nextSolid(tokens);
            if (string.tag != .string or nextSolid(tokens).tag != .r_paren) return null;
            break :url source[string.loc.start + 1 .. string.loc.end - 1];
        },
        else => return null,
    } };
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
/// that imports it, as the file comment says. An imported sheet that
/// cannot be read, or that imports a sheet that imports it, loads nothing
/// and is noted in `diagnostics`. The caller owns the text, which
/// `Window.setSheet` takes.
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
        if (!is_imported) {
            var namespaces: Head = .init(source);
            while (namespaces.next()) |item| if (item == .namespace) {
                try loader.out.appendSlice(gpa, item.namespace.slice(source));
                try loader.out.append(gpa, '\n');
            };
        }
        loader.stack[loader.depth] = path;
        loader.depth += 1;
        defer loader.depth -= 1;
        var head: Head = .init(source);
        while (head.next()) |item| switch (item) {
            .text, .body => |loc| try loader.out.appendSlice(gpa, loc.slice(source)),
            .charset, .namespace => {},
            .import => |import| try loader.writeImport(path, import),
        };
    }

    fn writeImport(loader: *Loader, importer: []const u8, import: Import) Allocator.Error!void {
        const gpa = loader.gpa;
        for (import.openingParts()) |part| try loader.out.appendSlice(gpa, part);
        try loader.writeImported(importer, import);
        try loader.out.appendSlice(gpa, import.closing());
    }

    fn writeImported(loader: *Loader, importer: []const u8, import: Import) Allocator.Error!void {
        const gpa = loader.gpa;
        const path = try pathIn(gpa, importer, import.url);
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
        if (!is_imported) {
            var namespaces: Head = .init(source);
            while (namespaces.next()) |item| if (item == .namespace) {
                out = out ++ item.namespace.slice(source) ++ "\n";
            };
        }
        var head: Head = .init(source);
        while (head.next()) |item| switch (item) {
            .text, .body => |loc| out = out ++ loc.slice(source),
            .charset, .namespace => {},
            .import => |import| {
                for (import.openingParts()) |part| out = out ++ part;
                const imported = if (dirOf(path, import.url)) |found| found ++ "/" ++ import.url else std.mem.trimStart(u8, import.url, "/");
                out = out ++ embedIn(Files, imported, Files.embed(imported), true, outer ++ .{path}) ++ import.closing();
            },
        };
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
        .{ "theme/base.css", "@charset \"utf-8\";\n@namespace y url(y);\n@import \"colors.css\" supports(display: grid) (min-width: 1px);\n.a { margin: 2px }\n" },
        .{ "theme/colors.css", ".b { color: red }\n" },
    });
    var diagnostics: Diagnostics = .{};
    defer diagnostics.deinit(testing.allocator);
    const text = try load(testing.allocator, testing.io, tmp.dir, "app.css", &diagnostics);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(
        \\@namespace url(x);
        \\@layer base {
        \\
        \\
        \\@media (min-width: 1px) {
        \\@supports (display: grid) {
        \\.b { color: red }
        \\
        \\}}
        \\
        \\.a { margin: 2px }
        \\
        \\}
        \\
        \\
        \\
        \\
        \\.a { padding: 1px }
        \\
    , text);
    try testing.expectEqual(1, diagnostics.failures.items.len);
    try testing.expectEqualStrings("missing.css", diagnostics.failures.items[0].path);
    try testing.expectEqual(error.FileNotFound, diagnostics.failures.items[0].err);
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
