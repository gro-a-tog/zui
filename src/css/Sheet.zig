//! A parsed style sheet, in flat lists that index each other: its tokens,
//! its rules as a tree in declaration order, its declarations, and the
//! parts of its selectors. The cascade to come matches the selectors and
//! orders the declarations, and nothing in it needs the text parsed again.
//!
//! `parse` fills it at run time from an allocator, and `parseComptime` in
//! the compiler, where a sheet is a constant. Both run the same parser
//! twice, once to count and once to write, so it allocates nothing of its
//! own. Both are strict: the first error fails them. `parseRecovering` and
//! `parseComptimeRecovering` read a sheet whose author is not the
//! program's as CSS Syntax Level 3 reads one, dropping the declaration or
//! the rule that holds each error and reading on, and keep each error in
//! `errors`. The shape follows `std.zig.Ast`: a source, flat lists, and
//! indices into them, with `parse` and `deinit` and the `errors` of a tree
//! that parsed with them, as `Ast` has them.

const std = @import("std");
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
    var counts: parser.Storage = .{};
    try parser.parse(source, &counts, diagnostics);
    const tokens = try gpa.alloc(Token, counts.tokens.len);
    errdefer gpa.free(tokens);
    const rules = try gpa.alloc(Rule, counts.rules.len);
    errdefer gpa.free(rules);
    const declarations = try gpa.alloc(Declaration, counts.declarations.len);
    errdefer gpa.free(declarations);
    const parts = try gpa.alloc(selector.Part, counts.selectors.len);
    errdefer gpa.free(parts);
    var storage: parser.Storage = .{
        .tokens = .{ .items = tokens },
        .rules = .{ .items = rules },
        .declarations = .{ .items = declarations },
        .selectors = .{ .items = parts },
    };
    parser.parse(source, &storage, null) catch unreachable;
    return .{ .source = source, .tokens = tokens, .rules = rules, .declarations = declarations, .selectors = parts };
}

/// Parses `source` with the error recovery of CSS Syntax Level 3, so
/// that only memory fails it: each error drops the declaration, the rule
/// or the at-rule the specification drops for it, the end of the sheet
/// closes what it cuts off, and `errors` lists each one.
pub fn parseRecovering(gpa: Allocator, source: [:0]const u8) Allocator.Error!Sheet {
    var counts: parser.Storage = .{};
    parser.parseRecovering(source, &counts);
    const tokens = try gpa.alloc(Token, counts.tokens.len);
    errdefer gpa.free(tokens);
    const rules = try gpa.alloc(Rule, counts.rules.len);
    errdefer gpa.free(rules);
    const declarations = try gpa.alloc(Declaration, counts.declarations.len);
    errdefer gpa.free(declarations);
    const parts = try gpa.alloc(selector.Part, counts.selectors.len);
    errdefer gpa.free(parts);
    const errors = try gpa.alloc(Diagnostics.Error, counts.errors.len);
    errdefer gpa.free(errors);
    var storage: parser.Storage = .{
        .tokens = .{ .items = tokens },
        .rules = .{ .items = rules },
        .declarations = .{ .items = declarations },
        .selectors = .{ .items = parts },
        .errors = .{ .items = errors },
    };
    parser.parseRecovering(source, &storage);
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
/// escape, a block or a function, which a parse with recovery closed
/// there and listed. The tokens of such a sheet end where the text ends,
/// with no closing quote or bracket.
pub fn isCutOff(sheet: *const Sheet) bool {
    for (sheet.errors) |err| switch (err.tag) {
        .unterminated_comment, .unterminated_string, .unterminated_url, .eof_in_escape, .eof_in_block => return true,
        else => {},
    };
    return false;
}

/// Parses `source` in the compiler as `parseComptimeRecovering` does, and
/// when its end cut something off, reads it with the text that closes it
/// after it, which `imports.writeClosing` gives, so that every string,
/// url, function and block the sheet keeps is whole for the code that
/// reads its tokens. `errors` stays that of the text as written, and
/// `source` holds the closing text after it.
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
/// Level 3, as `parseRecovering` does at run time, for a sheet that the
/// program's author did not write. No error fails the build: `errors`
/// lists each one, for the program to log, to test, or to refuse with
/// `@compileError`.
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
