//! css-text-4's `hyphenate-limit-chars` (§6.3.2) and `hyphenate-character`
//! (§6.3.1), and the language that `hyphens: auto` (css-text-3 §5.4) breaks
//! a word by.
//!
//! The cascade maps neither property to a field, so no element pays for
//! one. A sheet that sets `hyphens: auto` or declares either has the
//! feature `hyphenation` (`cascade.Rules.Feature`), and only then does the
//! extended copy of the restyle call `over` for each element. `over` reads
//! the two properties from the rules that apply to the element, each by
//! the rank of its declaration as the cascade ranks them, finds the
//! language of the nearest `lang` attribute, and puts them into the
//! `style.TextSpacing` the element hands the texts inside it, so that they
//! inherit as the spacing does.
//!
//! Modelled on `view_transition/names.zig`, which reads from the matched
//! rules a property that `style.Box` has no field for, and for the parsers
//! on `color_scheme.zig` beside this file.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../Window.zig");
const Tape = @import("../Tape.zig");
const inherit = @import("../inherit.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const Index = @import("match/Index.zig");
const properties = @import("properties.zig");
const Rules = @import("cascade/Rules.zig");
const Styles = @import("cascade/Styles.zig");
const tokenizer = @import("tokenizer.zig");
const tree = @import("tree.zig");
const Declarations = @import("../view_transition/names.zig").Declarations;
const Token = tokenizer.Token;
const hyphenation = style.text_wrap.hyphenation;
const Limits = hyphenation.Limits;
const Character = hyphenation.Character;

/// What a declaration of either property says: a value, or to take what
/// the element inherits, as `inherit`, `unset` and both `revert` keywords
/// say of a property that inherits.
pub fn Declared(comptime T: type) type {
    return union(enum) {
        inherit,
        value: T,
    };
}

/// The value of `hyphenate-limit-chars`, `[ auto | <integer> ]{1,3}`, or
/// null where `tokens` are none. The numbers are the fewest characters of
/// a word that breaks, of what stands before a break, and of what stands
/// after it. A second one left out is `auto`, and a third left out is the
/// second.
pub fn parseLimits(tokens: []const Token, source: []const u8) ?Declared(Limits) {
    var found: [3]u8 = undefined;
    var count: usize = 0;
    for (tokens) |token| switch (token.tag) {
        .whitespace => {},
        .ident => {
            const raw = token.loc.slice(source);
            if (!tokenizer.eqlKeyword(raw, "auto")) {
                if (count != 0 or !isAlone(tokens)) return null;
                return wide(Limits, raw, .auto);
            }
            if (count == found.len) return null;
            found[count] = 0;
            count += 1;
        },
        .number => {
            if (!token.flags.is_integer or count == found.len) return null;
            const number = tokenizer.numberValue(token.loc.slice(source));
            if (number < 0) return null;
            // A 0 is `auto` in a `Limits`, so no limit is 1, which limits
            // nothing either.
            found[count] = @intFromFloat(std.math.clamp(number, 1, Limits.max));
            count += 1;
        },
        else => return null,
    };
    return switch (count) {
        0 => null,
        1 => .{ .value = .{ .word = found[0] } },
        2 => .{ .value = .{ .word = found[0], .before = found[1], .after = found[1] } },
        else => .{ .value = .{ .word = found[0], .before = found[1], .after = found[2] } },
    };
}

/// The value of `hyphenate-character`, `auto | <string>`, or null where
/// `tokens` are none.
pub fn parseCharacter(tokens: []const Token, source: []const u8) ?Declared(Character) {
    if (!isAlone(tokens)) return null;
    for (tokens) |token| switch (token.tag) {
        .whitespace => {},
        .ident => {
            const raw = token.loc.slice(source);
            if (tokenizer.eqlKeyword(raw, "auto")) return .{ .value = .auto };
            return wide(Character, raw, .auto);
        },
        .string => {
            // Decoded on the stack, as `std.heap.FixedBufferAllocator` in
            // std/heap/FixedBufferAllocator.zig serves a few bytes. A
            // string too long for the room stops where the room ends,
            // which is past what a character keeps.
            var room: [256]u8 = undefined;
            var fixed: std.heap.FixedBufferAllocator = .init(&room);
            var decoded: std.ArrayList(u8) = .empty;
            Index.decodeValue(fixed.allocator(), &decoded, token.loc.slice(source)) catch {};
            return .{ .value = .of(decoded.items) };
        },
        else => return null,
    };
    return null;
}

/// Whether `tokens` hold one token that is no white space.
fn isAlone(tokens: []const Token) bool {
    var count: usize = 0;
    for (tokens) |token| count += @intFromBool(token.tag != .whitespace);
    return count == 1;
}

/// What the CSS-wide keyword `raw` gives a property that inherits and
/// whose initial value is `initial`, or null where `raw` is none.
fn wide(comptime T: type, raw: []const u8, initial: T) ?Declared(T) {
    if (tokenizer.eqlKeyword(raw, "initial")) return .{ .value = initial };
    for ([_][]const u8{ "inherit", "unset", "revert", "revert-layer" }) |keyword| {
        if (tokenizer.eqlKeyword(raw, keyword)) return .inherit;
    }
    return null;
}

/// Whether `tokens` are a value that property `which` takes.
pub fn isValid(which: properties.Hyphenation, tokens: []const Token, source: []const u8) bool {
    return switch (which) {
        .limit_chars => parseLimits(tokens, source) != null,
        .character => parseCharacter(tokens, source) != null,
    };
}

/// Whether the sheet of `rules` asks anything of hyphenation: whether a
/// rule sets `hyphens` to `auto`, or to a value that only an element
/// decides, or declares `hyphenate-limit-chars` or `hyphenate-character`
/// with a value it takes.
pub fn isUsedBy(rules: *const Rules) bool {
    if (rules.sets.contains(.hyphens)) for (rules.applications) |application| {
        if (application.property != .hyphens) continue;
        // A value that only an element decides, such as a `var()`, names
        // one of `contextual` and none of `values`.
        if (application.value & Rules.contextual_value != 0) return true;
        switch (rules.values[application.value]) {
            .hyphens => |hyphens| if (hyphens == .auto) return true,
            else => {},
        }
    };
    // The cascade skips a declaration of either as a custom one where it
    // takes the value (`Rules.Builder.skipOfHyphenation`).
    for (rules.skipped) |skipped| {
        if (skipped.reason == .custom and properties.Hyphenation.of(rules.sheet.declarations[skipped.declaration].property) != null) return true;
    }
    return false;
}

/// The spacing that `element` hands the texts inside it, with what the
/// sheet asks of hyphenation and the language of its `lang` put over it:
/// `own`, the spacing the cascade computed for it, or else what it
/// inherits from the group `outer`. Where `hyphenates`, the sheet uses
/// hyphenation, and it takes the `hyphenate-limit-chars` and the
/// `hyphenate-character` that the rules of `applicable`, the entries that
/// apply to it, declare, and under `hyphens: auto` the language of the
/// nearest `lang` attribute for the patterns, where the element computed a
/// spacing or has a `lang` itself. Any other element inherits that
/// language with the spacing.
///
/// The `lang` of the element itself also gives its texts their language,
/// which their variant shapes them in and chooses their faces by, whatever
/// the sheet asks of hyphenation. Every element inside inherits it with the
/// spacing, as a spacing the cascade computes keeps the variant's language
/// that it inherits, so no element walks to the nearest `lang` for it.
///
/// Returns `own` where nothing differs, and else a spacing written into
/// the arena of the rare groups. Out of line, as only the extended copy of
/// the restyle asks, for a sheet whose `isUsedBy` says so or a tape that
/// declares a `lang` (`Tape.hasLanguage`).
pub noinline fn over(
    styles: *Styles,
    core: *const Core,
    element: tree.Element,
    outer: inherit.Group,
    applicable: []const u32,
    own: ?*const style.TextSpacing,
    hyphenates: bool,
) Allocator.Error!?*const style.TextSpacing {
    const inherited = core.groups.spacingOf(core.groups.get(outer).spacing);
    const base = if (own) |spacing| spacing.* else inherited;
    const lang = tree.declaredBy(core, element).attribute(lang_name);
    var made = base.hyphenation;
    if (hyphenates) {
        if (applicable.len != 0) declaredOver(&styles.rules, applicable, &made);
        if (base.wrapping.hyphens == .auto) {
            if (lang) |tag| {
                made.language = .of(tag);
            } else if (own != null) {
                // What the element around it hands down under `auto` is the
                // language of the nearest `lang` already.
                made.language = if (inherited.wrapping.hyphens == .auto) inherited.hyphenation.language else languageOf(core, element);
            }
        } else if (own != null) made.language = .none;
    }
    const language: text.Language = if (lang) |tag| .of(tag) else base.variant.language;
    if (std.meta.eql(made, base.hyphenation) and std.meta.eql(language, base.variant.language)) return own;
    const result = try styles.rare.allocator().create(style.TextSpacing);
    result.* = base;
    result.hyphenation = made;
    result.variant.language = language;
    return result;
}

const lang_name: Tape.Attribute.Name = .fromName("lang");

/// The language of the patterns for the text of `element`: that of the
/// `lang` attribute of the nearest element around it that has one, as
/// HTML gives an element its language, or none.
fn languageOf(core: *const Core, element: tree.Element) hyphenation.Language {
    var ancestors: tree.Ancestors = .init(core, element);
    while (ancestors.next()) |found| {
        if (tree.declaredBy(core, found).attribute(lang_name)) |tag| return .of(tag);
    }
    return .none;
}

/// Puts into `made` the value of each of the two properties that the
/// declaration of the highest rank among the rules of `applicable` gives
/// it.
fn declaredOver(rules: *const Rules, applicable: []const u32, made: *hyphenation.Hyphenation) void {
    const sheet = &rules.sheet;
    var limits_rank: ?Rules.Rank = null;
    var character_rank: ?Rules.Rank = null;
    const inherited = made.*;
    for (applicable) |entry| {
        const ranks = rules.ranks[entry];
        var declarations: Declarations = .init(sheet, rules.index.entries[entry].rule);
        while (declarations.next()) |d| {
            const declaration = sheet.declarations[d];
            const which = properties.Hyphenation.of(declaration.property) orelse continue;
            if (!isLive(rules, d)) continue;
            const value = sheet.tokens[declaration.value.start..declaration.value.end];
            var rank = if (declaration.important) ranks.important else ranks.normal;
            rank.order = @intCast(@min(d, std.math.maxInt(u22)));
            switch (which) {
                .limit_chars => {
                    const parsed = parseLimits(value, sheet.source) orelse continue;
                    if (limits_rank != null and !limits_rank.?.isBelow(rank)) continue;
                    limits_rank = rank;
                    made.limits = switch (parsed) {
                        .inherit => inherited.limits,
                        .value => |limits| limits,
                    };
                },
                .character => {
                    const parsed = parseCharacter(value, sheet.source) orelse continue;
                    if (character_rank != null and !character_rank.?.isBelow(rank)) continue;
                    character_rank = rank;
                    made.character = switch (parsed) {
                        .inherit => inherited.character,
                        .value => |character| character,
                    };
                },
            }
        }
    }
}

/// Whether declaration `d`, of one of the two properties, applies where
/// its rule does: `Rules` lists it as skipped for being read here, and
/// for its condition where its rule sits behind one that is false.
fn isLive(rules: *const Rules, d: u32) bool {
    const at = std.sort.binarySearch(Rules.Skipped, rules.skipped, d, orderSkipped) orelse return false;
    return rules.skipped[at].reason == .custom;
}

fn orderSkipped(d: u32, skipped: Rules.Skipped) std.math.Order {
    return std.math.order(d, skipped.declaration);
}

const testing = std.testing;

fn tokensOf(source: [:0]const u8, buffer: []Token) []const Token {
    var t: tokenizer.Tokenizer = .init(source);
    var len: usize = 0;
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        buffer[len] = token;
        len += 1;
    }
    return buffer[0..len];
}

fn limitsOf(comptime source: [:0]const u8) ?Declared(Limits) {
    var buffer: [16]Token = undefined;
    return parseLimits(tokensOf(source, &buffer), source);
}

fn characterOf(comptime source: [:0]const u8) ?Declared(Character) {
    var buffer: [16]Token = undefined;
    return parseCharacter(tokensOf(source, &buffer), source);
}

test parseLimits {
    // Each value of css/css-text/parsing/hyphenate-limit-chars-valid.html.
    try testing.expectEqual(Limits.auto, limitsOf("auto").?.value);
    try testing.expectEqual(Limits{ .word = 5 }, limitsOf("5").?.value);
    try testing.expectEqual(Limits{ .word = 5, .before = 2, .after = 2 }, limitsOf("5 2").?.value);
    try testing.expectEqual(Limits{ .word = 5, .before = 2, .after = 3 }, limitsOf("5 2 3").?.value);
    try testing.expectEqual(Limits{ .before = 2, .after = 2 }, limitsOf("auto 2").?.value);
    try testing.expectEqual(Limits{ .before = 2 }, limitsOf("auto 2 auto").?.value);
    try testing.expectEqual(Limits{ .after = 2 }, limitsOf(" auto auto 2 ").?.value);
    // A number past what a limit holds is the largest it holds.
    try testing.expectEqual(Limits{ .word = 255 }, limitsOf("1000").?.value);
    try testing.expectEqual(Limits{ .word = 1 }, limitsOf("0").?.value);
    // The CSS-wide keywords.
    try testing.expectEqual(Limits.auto, limitsOf("initial").?.value);
    try testing.expectEqual(.inherit, limitsOf("inherit").?);
    try testing.expectEqual(.inherit, limitsOf("unset").?);
    // Each value of hyphenate-limit-chars-invalid.html, and a few more.
    for ([_][:0]const u8{ "normal", "none", "1.2", "1 2 3 4", "", "-1", "5px", "50%", "auto inherit", "inherit 2", "5, 2" }) |bad| {
        var buffer: [16]Token = undefined;
        try testing.expectEqual(null, parseLimits(tokensOf(bad, &buffer), bad));
    }
}

test parseCharacter {
    // Each value of css/css-text/parsing/hyphenate-character-valid.html.
    try testing.expect(characterOf("auto").?.value.isAuto());
    try testing.expectEqualStrings("=", characterOf("\"=\"").?.value.slice().?);
    try testing.expectEqualStrings("/-/", characterOf("'/-/'").?.value.slice().?);
    try testing.expectEqualStrings("\u{1400}", characterOf("\"\\1400\"").?.value.slice().?);
    try testing.expectEqualStrings("", characterOf("\"\"").?.value.slice().?);
    // A string longer than a character holds keeps the code points that
    // fit whole.
    try testing.expectEqualStrings("\u{2022}\u{2022}\u{2022}", characterOf("\"\\2022\\2022\\2022\\2022\"").?.value.slice().?);
    try testing.expect(characterOf("initial").?.value.isAuto());
    try testing.expectEqual(.inherit, characterOf("inherit").?);
    // Each value of hyphenate-character-invalid.html.
    for ([_][:0]const u8{ "normal", "manual", "none", "auto auto", "\"-\" \"=\"", "1400", "U+1400", "" }) |bad| {
        var buffer: [16]Token = undefined;
        try testing.expectEqual(null, parseCharacter(tokensOf(bad, &buffer), bad));
    }
}

test isUsedBy {
    const cases = [_]struct {
        source: []const u8,
        is_used: bool,
    }{
        .{ .source = "p { color: red }", .is_used = false },
        .{ .source = "p { hyphens: manual }", .is_used = false },
        .{ .source = "p { hyphens: manual } a { hyphens: auto }", .is_used = true },
        // A `var()` may take `auto` from a custom property.
        .{ .source = "p { hyphens: var(--h) }", .is_used = true },
        .{ .source = "p { --h: auto; hyphens: manual } a { hyphens: var(--h) }", .is_used = true },
        .{ .source = "p { hyphenate-character: \"=\" }", .is_used = true },
        .{ .source = "p { hyphenate-limit-chars: 6 3 2 }", .is_used = true },
        // A value the property does not take declares nothing.
        .{ .source = "p { hyphenate-character: 6; hyphenate-limit-chars: \"=\" }", .is_used = false },
        .{ .source = "p { --hyphenate-character: \"=\"; user-select: none; hyphenate-limit-zone: 10% }", .is_used = false },
    };
    for (cases) |case| {
        var rules: Rules = undefined;
        try rules.init(testing.allocator, case.source, null);
        defer rules.deinit(testing.allocator);
        testing.expectEqual(case.is_used, isUsedBy(&rules)) catch |err| {
            std.log.err("isUsedBy of `{s}`", .{case.source});
            return err;
        };
    }
}

test isValid {
    var buffer: [16]Token = undefined;
    try testing.expect(isValid(.limit_chars, tokensOf("6 3 2", &buffer), "6 3 2"));
    try testing.expect(!isValid(.limit_chars, tokensOf("\"=\"", &buffer), "\"=\""));
    try testing.expect(isValid(.character, tokensOf("\"=\"", &buffer), "\"=\""));
    try testing.expect(!isValid(.character, tokensOf("6", &buffer), "6"));
}
