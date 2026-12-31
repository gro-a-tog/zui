//! A parsed style sheet, in flat lists that index each other as `std.zig.Ast`
//! does: its tokens, its rules as a tree in declaration order, its
//! declarations and its selectors' parts. `parse` and `parseComptime` fail on
//! the first error, and `parseRecovering` and `parseComptimeRecovering` drop
//! what CSS Syntax Level 3 drops, read on, and keep each error in `errors`.

const std = @import("std");
const Brackets = @import("Brackets.zig");
const Allocator = std.mem.Allocator;
const Diagnostics = @import("Diagnostics.zig");
const imports = @import("imports.zig");
const parser = @import("parser.zig");
const properties = @import("properties.zig");
const selector = @import("selector.zig");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const Sheet = @This();

source: [:0]const u8,
/// Every token outside a comment, whitespace included, in order.
tokens: []const Token,
/// The rules in declaration order, each followed by those inside it.
rules: []const Rule,
declarations: []const Declaration,
/// The parts of every style rule's selector list.
selectors: []const selector.Part,
/// What a parse with recovery dropped and why, in the sheet's order. A
/// strict parse leaves it empty, since its first error fails it.
errors: []const Diagnostics.Error = &.{},

pub const Error = error{ParseCss};

/// A range of indices into one of the lists.
pub const Range = struct {
    start: u32,
    end: u32,

    pub const empty: Range = .{ .start = 0, .end = 0 };

    pub fn len(range: Range) u32 {
        return range.end - range.start;
    }
};

pub const Rule = struct {
    kind: Kind,
    /// One past its last descendant in `rules`.
    end: u32,
    /// The tokens of its prelude with the whitespace at either end left
    /// out: a style rule's selectors, a keyframe's offsets, or what follows
    /// an at-rule's name.
    prelude: Range,
    /// Which at-rule, for an `at` rule.
    at: AtRule = .vendor,
    /// The token of an at-rule's name.
    name: u32 = 0,
    /// A style rule's parts in `selectors`.
    selectors: Range = .empty,
    /// The declarations at the start of its block, before any rule inside
    /// it. Those after a rule inside it are a `nested_declarations` rule, as
    /// CSS Syntax Level 3 and the CSSOM have it.
    declarations: Range = .empty,
    /// The tokens inside its braces, or null when it has no block.
    block: ?Range = null,

    pub const Kind = enum(u8) {
        style,
        at,
        /// A rule of `@keyframes`, such as `50% { ... }`.
        keyframe,
        /// Declarations that follow a rule nested in a style rule.
        nested_declarations,
    };
};

pub const Declaration = struct {
    property: properties.Name,
    /// The token of its name.
    name: u32,
    /// The tokens of its value with `!important` and the whitespace at
    /// either end left out.
    value: Range,
    important: bool,
};

/// The at-rules CSS defines, named as written with `_` for `-`.
pub const AtRule = enum(u8) {
    charset,
    import,
    namespace,
    /// `@custom-media`, of Media Queries Level 5.
    custom_media,
    layer,
    media,
    supports,
    container,
    scope,
    starting_style,
    document,
    /// `@-zui-sheet`, which holds the text of a whole sheet inside another,
    /// as an import's, with `@namespace` rules of its own. Its `block` is
    /// the tokens of that sheet, whose rules follow it as its siblings.
    sheet,
    font_face,
    font_feature_values,
    font_palette_values,
    counter_style,
    property,
    keyframes,
    page,
    view_transition,
    position_try,
    // The margin rules of `@page`.
    top_left_corner,
    top_left,
    top_center,
    top_right,
    top_right_corner,
    bottom_left_corner,
    bottom_left,
    bottom_center,
    bottom_right,
    bottom_right_corner,
    left_top,
    left_middle,
    left_bottom,
    right_top,
    right_middle,
    right_bottom,
    // The blocks of `@font-feature-values`.
    stylistic,
    historical_forms,
    styleset,
    character_variant,
    swash,
    ornaments,
    annotation,
    /// A vendor's at-rule this list does not know, kept with its block's
    /// tokens unread.
    vendor,
};

/// Parses `source` strictly: text that is not valid CSS fails with
/// `error.ParseCss`, and `diagnostics` says why.
pub fn parse(gpa: Allocator, source: [:0]const u8, diagnostics: ?*Diagnostics) (Allocator.Error || Error)!Sheet {
    var buffer: [scratch_size]u8 = undefined;
    var bfa_state: std.heap.BufferFirstAllocator = .init(&buffer, gpa);
    const bfa = bfa_state.allocator();
    var storage = try initStorage(bfa, source);
    defer freeStorage(bfa, &storage);
    try parser.parse(source, &storage, diagnostics);
    if (try growStorage(bfa, &storage)) parser.parse(source, &storage, null) catch unreachable;
    return dupeStorage(gpa, source, &storage);
}

/// Parses `source` with the error recovery of CSS Syntax Level 3, so only
/// memory fails it: each error drops what the specification drops for it,
/// the end of the sheet closes what it cuts off, and `errors` lists each.
pub fn parseRecovering(gpa: Allocator, source: [:0]const u8) Allocator.Error!Sheet {
    var buffer: [scratch_size]u8 = undefined;
    var bfa_state: std.heap.BufferFirstAllocator = .init(&buffer, gpa);
    const bfa = bfa_state.allocator();
    var storage = try initStorage(bfa, source);
    defer freeStorage(bfa, &storage);
    parser.parseRecovering(source, &storage);
    if (try growStorage(bfa, &storage)) parser.parseRecovering(source, &storage);
    return dupeStorage(gpa, source, &storage);
}

/// The stack room for the lists of a short sheet, such as one of a single
/// class.
const scratch_size = 4096;

/// Lists with room for what a sheet of this length most likely holds, so that
/// one parse writes it all.
fn initStorage(gpa: Allocator, source: []const u8) Allocator.Error!parser.Storage {
    var storage: parser.Storage = .{};
    errdefer freeStorage(gpa, &storage);
    // Empirically, a sheet has more than 2 bytes to a token, 16 to a rule and
    // to a declaration, 12 to a part of a selector and 256 to an error.
    storage.tokens.items = try gpa.alloc(Token, source.len / 2 + 8);
    storage.rules.items = try gpa.alloc(Rule, source.len / 16 + 2);
    storage.declarations.items = try gpa.alloc(Declaration, source.len / 16 + 2);
    storage.selectors.items = try gpa.alloc(selector.Part, source.len / 12 + 4);
    storage.errors.items = try gpa.alloc(Diagnostics.Error, source.len / 256 + 4);
    return storage;
}

/// Empties the lists for another parse when one of them had too little room,
/// and gives that one the room it counted. Returns whether one had.
fn growStorage(gpa: Allocator, storage: *parser.Storage) Allocator.Error!bool {
    const names = @typeInfo(parser.Storage).@"struct".field_names;
    var has_grown = false;
    inline for (names) |name| {
        const list = &@field(storage, name);
        if (list.len > list.items.len) {
            const Item = std.meta.Child(@TypeOf(list.items));
            gpa.free(list.items);
            list.items = &.{};
            list.items = try gpa.alloc(Item, list.len);
            has_grown = true;
        }
    }
    if (has_grown) inline for (names) |name| {
        @field(storage, name).len = 0;
    };
    return has_grown;
}

fn freeStorage(gpa: Allocator, storage: *parser.Storage) void {
    inline for (@typeInfo(parser.Storage).@"struct".field_names) |name| gpa.free(@field(storage, name).items);
    storage.* = undefined;
}

/// The sheet that `storage` holds, in lists of their exact length, since
/// libc's allocator keeps what a shrunk allocation gives up.
fn dupeStorage(gpa: Allocator, source: [:0]const u8, storage: *const parser.Storage) Allocator.Error!Sheet {
    const tokens = try gpa.dupe(Token, storage.tokens.items[0..storage.tokens.len]);
    errdefer gpa.free(tokens);
    const rules = try gpa.dupe(Rule, storage.rules.items[0..storage.rules.len]);
    errdefer gpa.free(rules);
    const declarations = try gpa.dupe(Declaration, storage.declarations.items[0..storage.declarations.len]);
    errdefer gpa.free(declarations);
    const parts = try gpa.dupe(selector.Part, storage.selectors.items[0..storage.selectors.len]);
    errdefer gpa.free(parts);
    const errors = try gpa.dupe(Diagnostics.Error, storage.errors.items[0..storage.errors.len]);
    return .{ .source = source, .tokens = tokens, .rules = rules, .declarations = declarations, .selectors = parts, .errors = errors };
}

pub fn deinit(sheet: *Sheet, gpa: Allocator) void {
    gpa.free(sheet.tokens);
    gpa.free(sheet.rules);
    gpa.free(sheet.declarations);
    gpa.free(sheet.selectors);
    gpa.free(sheet.errors);
    sheet.* = undefined;
}

/// Whether the end of the sheet cut off a comment, a string, a url, an
/// escape, a block or a function, which a parse with recovery closed there.
/// The tokens of such a sheet end with no closing quote or bracket.
pub fn isCutOff(sheet: *const Sheet) bool {
    for (sheet.errors) |err| switch (err.tag) {
        .unterminated_comment, .unterminated_string, .unterminated_url, .eof_in_escape, .eof_in_block => return true,
        else => {},
    };
    return false;
}

/// Parses `source` in the compiler as `parseComptimeRecovering` does, and
/// when its end cut something off, appends the text that closes it
/// (`imports.appendClosing`), so every token the sheet keeps is whole.
/// `errors` stays that of the text as written.
pub fn parseComptimeClosed(comptime source: [:0]const u8) Sheet {
    comptime {
        const written = parseComptimeRecovering(source);
        if (!written.isCutOff()) return written;
        const closed_text: [:0]const u8 = source ++ imports.closingOf(source);
        var closed = parseComptimeRecovering(closed_text);
        closed.errors = written.errors;
        return closed;
    }
}

/// The errors of a sheet read with recovery, with the text they are in,
/// for `Diagnostics.fmt` to write each one.
pub fn diagnose(sheet: *const Sheet) Diagnostics {
    return .{ .source = sheet.source, .errors = sheet.errors };
}

/// Parses `source` in the compiler. A sheet that is not valid CSS is a
/// compile error that names the line and the column.
pub fn parseComptime(comptime source: [:0]const u8) Sheet {
    comptime {
        @setEvalBranchQuota(200_000 + 2_000 * source.len);
        var diagnostics: Diagnostics = .{};
        var counts: parser.Storage = .{};
        parser.parse(source, &counts, &diagnostics) catch
            @compileError(std.fmt.comptimePrint("CSS {f}", .{diagnostics}));
        var tokens: [counts.tokens.len]Token = undefined;
        var rules: [counts.rules.len]Rule = undefined;
        var declarations: [counts.declarations.len]Declaration = undefined;
        var parts: [counts.selectors.len]selector.Part = undefined;
        var storage: parser.Storage = .{
            .tokens = .{ .items = &tokens },
            .rules = .{ .items = &rules },
            .declarations = .{ .items = &declarations },
            .selectors = .{ .items = &parts },
        };
        parser.parse(source, &storage, null) catch unreachable;
        const final_tokens = tokens;
        const final_rules = rules;
        const final_declarations = declarations;
        const final_parts = parts;
        return .{
            .source = source,
            .tokens = &final_tokens,
            .rules = &final_rules,
            .declarations = &final_declarations,
            .selectors = &final_parts,
        };
    }
}

/// Parses `source` in the compiler with the error recovery of CSS Syntax
/// Level 3, as `parseRecovering` does at run time. No error fails the
/// build: `errors` lists each one.
pub fn parseComptimeRecovering(comptime source: [:0]const u8) Sheet {
    comptime {
        @setEvalBranchQuota(400_000 + 4_000 * source.len);
        var counts: parser.Storage = .{};
        parser.parseRecovering(source, &counts);
        var tokens: [counts.tokens.len]Token = undefined;
        var rules: [counts.rules.len]Rule = undefined;
        var declarations: [counts.declarations.len]Declaration = undefined;
        var parts: [counts.selectors.len]selector.Part = undefined;
        var errors: [counts.errors.len]Diagnostics.Error = undefined;
        var storage: parser.Storage = .{
            .tokens = .{ .items = &tokens },
            .rules = .{ .items = &rules },
            .declarations = .{ .items = &declarations },
            .selectors = .{ .items = &parts },
            .errors = .{ .items = &errors },
        };
        parser.parseRecovering(source, &storage);
        const final_tokens = tokens;
        const final_rules = rules;
        const final_declarations = declarations;
        const final_parts = parts;
        const final_errors = errors;
        return .{
            .source = source,
            .tokens = &final_tokens,
            .rules = &final_rules,
            .declarations = &final_declarations,
            .selectors = &final_parts,
            .errors = &final_errors,
        };
    }
}

/// The text of a token.
pub fn tokenText(sheet: *const Sheet, index: u32) []const u8 {
    return sheet.tokens[index].loc.slice(sheet.source);
}

/// The name of a declaration's property as written.
pub fn propertyName(sheet: *const Sheet, declaration: Declaration) []const u8 {
    return sheet.tokenText(declaration.name);
}

/// The bytes of a range of tokens, such as a value or a prelude.
pub fn rangeText(sheet: *const Sheet, range: Range) []const u8 {
    if (range.len() == 0) return "";
    return sheet.source[sheet.tokens[range.start].loc.start..sheet.tokens[range.end - 1].loc.end];
}

/// The rules directly inside the rule at `index`, in order.
pub fn children(sheet: *const Sheet, index: u32) Children {
    return .{ .rules = sheet.rules, .index = index + 1, .end = sheet.rules[index].end };
}

/// The rules at the top of the sheet, in order.
pub fn topLevel(sheet: *const Sheet) Children {
    return .{ .rules = sheet.rules, .index = 0, .end = @intCast(sheet.rules.len) };
}

pub const Children = struct {
    rules: []const Rule,
    index: u32,
    end: u32,

    pub fn next(it: *Children) ?u32 {
        if (it.index >= it.end) return null;
        defer it.index = it.rules[it.index].end;
        return it.index;
    }
};

test "a sheet denser than its length suggests parses again, to the sheet that the compiler makes of it" {
    // One list of each sheet passes the room for it: tokens, rules,
    // declarations, parts of selectors and errors.
    const repeated = struct {
        fn repeated(comptime text: []const u8) [:0]const u8 {
            var all: [:0]const u8 = "";
            for (0..40) |_| all = all ++ text;
            return all;
        }
    }.repeated;
    const sources = comptime [_][:0]const u8{
        ".a { --x: " ++ repeated(",+") ++ " }",
        repeated("a{}"),
        "a{" ++ repeated("gap:0;") ++ "}",
        "a" ++ repeated(">a") ++ "{gap:0}",
        ".b { " ++ repeated("gap 1px; ") ++ "}",
    };
    inline for (sources, .{ "tokens", "rules", "declarations", "selectors", "errors" }) |source, name| {
        const expected = comptime parseComptimeRecovering(source);
        {
            var storage = try initStorage(std.testing.allocator, source);
            defer freeStorage(std.testing.allocator, &storage);
            try std.testing.expect(@field(expected, name).len > @field(storage, name).items.len);
        }
        try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
            fn run(gpa: Allocator) !void {
                var sheet = try parseRecovering(gpa, source);
                defer sheet.deinit(gpa);
                try std.testing.expectEqualDeep(expected, sheet);
            }
        }.run, .{});
        if (expected.errors.len != 0) continue;
        var sheet = try parse(std.testing.allocator, source, null);
        defer sheet.deinit(std.testing.allocator);
        try std.testing.expectEqualDeep(expected, sheet);
    }
}

test "the compiler reads a sheet that nests past the limit as a program does" {
    const nested = struct {
        fn nested(comptime before: []const u8, comptime open: []const u8, comptime inside: []const u8, comptime close: []const u8) [:0]const u8 {
            @setEvalBranchQuota(100 * Brackets.max_depth);
            var all: []const u8 = before;
            for (0..Brackets.max_depth + 1) |_| all = all ++ open;
            all = all ++ inside;
            for (0..Brackets.max_depth + 1) |_| all = all ++ close;
            return all ++ " { } .b { gap: 1px }";
        }
    }.nested;
    const sources = comptime [_][:0]const u8{
        nested("a { width: calc", "(", "1px", ")"),
        nested("", ":is(", "a", ")"),
        nested("", "a {", "gap: 0", "}"),
        nested("@media ", "(", "width", ")"),
        nested("a { width: calc", "(", "1px", ""),
    };
    inline for (sources) |source| {
        const compiled = comptime parseComptimeRecovering(source);
        var sheet = try parseRecovering(std.testing.allocator, source);
        defer sheet.deinit(std.testing.allocator);
        try std.testing.expectEqualDeep(sheet, compiled);
        try std.testing.expectEqual(.nested_too_deep, sheet.errors[0].tag);
    }
}

test "a sheet at run time and in the compiler" {
    const source =
        \\@import url(base.css) layer(base);
        \\.card { padding: 4px; &:hover { color: red } gap: 2px }
        \\@media (width > 600px) { .card { padding: 8px !important } }
    ;
    var sheet = try parse(std.testing.allocator, source, null);
    defer sheet.deinit(std.testing.allocator);
    const compiled = comptime parseComptime(source);
    inline for (.{ sheet, compiled }) |s| {
        try std.testing.expectEqual(6, s.rules.len);
        var top = s.topLevel();
        const import = top.next().?;
        try std.testing.expectEqual(AtRule.import, s.rules[import].at);
        try std.testing.expectEqualStrings("url(base.css) layer(base)", s.rangeText(s.rules[import].prelude));
        const card = top.next().?;
        try std.testing.expectEqual(Rule.Kind.style, s.rules[card].kind);
        try std.testing.expectEqual(1, s.rules[card].declarations.len());
        var inside = s.children(card);
        try std.testing.expectEqual(Rule.Kind.style, s.rules[inside.next().?].kind);
        const later = inside.next().?;
        try std.testing.expectEqual(Rule.Kind.nested_declarations, s.rules[later].kind);
        try std.testing.expectEqualStrings("gap", s.propertyName(s.declarations[s.rules[later].declarations.start]));
        try std.testing.expectEqual(null, inside.next());
        const media = top.next().?;
        try std.testing.expectEqualStrings("(width > 600px)", s.rangeText(s.rules[media].prelude));
        const inner = s.children(media).index;
        const padding = s.declarations[s.rules[inner].declarations.start];
        try std.testing.expect(padding.important);
        try std.testing.expectEqualStrings("8px", s.rangeText(padding.value));
        try std.testing.expectEqual(null, top.next());
    }
}
