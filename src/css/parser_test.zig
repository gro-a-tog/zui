//! The tests of `parser.zig` against CSS Syntax Level 3, sections 5, 7 and
//! 8, and CSS Nesting Level 1: each algorithm of section 5.5 and what it
//! does with a parse error, the contents each kind of block takes, the
//! at-rules with and without blocks, `!important`, and the examples of CSS
//! Nesting. Where the specification recovers from an error and drops what
//! it cannot read, a strict parse refuses the sheet, so each such test
//! names the error and its line and column. The tests of the second half
//! read the same errors with recovery, one test for each rule of error
//! handling in the specification, and say what the sheet keeps, what it
//! drops and what it lists. Each test parses its sheet in the compiler and
//! at run time and checks that both agree. `std/zig/Parse.zig` keeps its
//! tests in `parser_test.zig` the same way, imported from a test of the
//! parser.

const std = @import("std");
const Diagnostics = @import("Diagnostics.zig");
const imports = @import("imports.zig");
const parser = @import("parser.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const testing = std.testing;

/// Whether a sheet parsed, and where it failed if not, in a form the
/// compiler can build.
const Outcome = struct {
    tag: ?Diagnostics.Tag = null,
    line: usize = 0,
    column: usize = 0,

    fn init(source: [:0]const u8) Outcome {
        var diagnostics: Diagnostics = .{};
        var storage: parser.Storage = .{};
        parser.parse(source, &storage, &diagnostics) catch {
            const where = diagnostics.location();
            return .{ .tag = diagnostics.tag, .line = where.line, .column = where.column };
        };
        return .{};
    }

    /// Parses `source` in the compiler.
    fn compiled(comptime source: [:0]const u8) Outcome {
        return comptime compiled: {
            @setEvalBranchQuota(200_000 + 4_000 * source.len);
            break :compiled Outcome.init(source);
        };
    }

    /// Parses `source` in the compiler and at run time.
    fn both(comptime source: [:0]const u8) [2]Outcome {
        return .{ compiled(source), .init(source) };
    }
};

fn expectValid(comptime source: [:0]const u8) !void {
    for (Outcome.both(source)) |outcome| {
        if (outcome.tag) |tag| std.debug.print("{t} at {d}:{d}\n", .{ tag, outcome.line, outcome.column });
        try testing.expectEqual(Outcome{}, outcome);
    }
}

fn expectFailure(tag: Diagnostics.Tag, line: usize, column: usize, comptime source: [:0]const u8) !void {
    for (Outcome.both(source)) |outcome| {
        try testing.expectEqual(Outcome{ .tag = tag, .line = line, .column = column }, outcome);
    }
}

/// Parses `source` in the compiler and at run time, checks that both give
/// the same sheet, and returns the one parsed at run time, which the caller
/// frees. A sheet the compiler cannot parse fails the test rather than the
/// build, so that a fault in the parser shows as the test it breaks.
fn parseBoth(comptime source: [:0]const u8) !Sheet {
    const outcome = comptime Outcome.compiled(source);
    const maybe_compiled: ?Sheet = comptime if (outcome.tag == null) Sheet.parseComptime(source) else null;
    const compiled = maybe_compiled orelse {
        std.debug.print("{t} at {d}:{d}\n", .{ outcome.tag.?, outcome.line, outcome.column });
        return error.TestUnexpectedError;
    };
    var sheet = try Sheet.parse(testing.allocator, source, null);
    errdefer sheet.deinit(testing.allocator);
    try testing.expectEqualDeep(compiled.tokens, sheet.tokens);
    try testing.expectEqualDeep(compiled.rules, sheet.rules);
    try testing.expectEqualDeep(compiled.declarations, sheet.declarations);
    try testing.expectEqualDeep(compiled.selectors, sheet.selectors);
    return sheet;
}

/// Writes the rules of `children` as their kinds, each with the count of
/// its own declarations and the rules inside it in braces, such as
/// `style 1 { style 1 nested_declarations 1 }`.
fn writeOutline(sheet: *const Sheet, w: *std.Io.Writer, children: Sheet.Children) std.Io.Writer.Error!void {
    var it = children;
    var is_first = true;
    while (it.next()) |index| {
        if (!is_first) try w.writeByte(' ');
        is_first = false;
        const rule = sheet.rules[index];
        if (rule.kind == .at) try w.print("@{t}", .{rule.at}) else try w.print("{t}", .{rule.kind});
        try w.print(" {d}", .{rule.declarations.len()});
        if (rule.end > index + 1) {
            try w.writeAll(" { ");
            try writeOutline(sheet, w, sheet.children(index));
            try w.writeAll(" }");
        }
    }
}

fn expectOutline(expected: []const u8, comptime source: [:0]const u8) !void {
    var sheet = try parseBoth(source);
    defer sheet.deinit(testing.allocator);
    var buffer: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try writeOutline(&sheet, &w, sheet.topLevel());
    try testing.expectEqualStrings(expected, w.buffered());
}

/// The declarations of `source` as `name: value` with `!` after an
/// important one, joined by `; `.
fn expectDeclarations(expected: []const u8, comptime source: [:0]const u8) !void {
    var sheet = try parseBoth(source);
    defer sheet.deinit(testing.allocator);
    var buffer: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    for (sheet.declarations, 0..) |declaration, i| {
        if (i > 0) try w.writeAll("; ");
        try w.print("{s}: {s}", .{ sheet.propertyName(declaration), sheet.rangeText(declaration.value) });
        if (declaration.important) try w.writeByte('!');
    }
    try testing.expectEqualStrings(expected, w.buffered());
}

test "consume a stylesheet's contents passes whitespace, CDO and CDC at the top (§5.5.1)" {
    try expectOutline("style 1 @media 0 { style 1 }",
        \\  <!--
        \\.a { color: red }
        \\-->  @media print { .b { color: blue } } <!-- -->
    );
    try expectOutline("", " \t\n<!---->");
    try expectFailure(.invalid_block_item, 1, 6, ".a { <!-- }");
    try expectFailure(.invalid_block_item, 1, 6, ".a { --> }");
}

test "consume an at-rule ends at ';', at a block, or at the '}' around it (§5.5.2)" {
    try expectOutline("@import 0 @media 0 { style 1 }", "@import 'a.css'; @media print { .a { gap: 0 } }");
    // A `}` around a statement at-rule ends it, with no `;`.
    try expectOutline("style 0 { @layer 0 }", ".a { @layer x }");
    // A `}` at the top joins the prelude, where no grammar allows it.
    try expectFailure(.unexpected_r_brace, 1, 8, "@media } { }");
    try expectFailure(.unmatched_bracket, 1, 8, "@media ) { }");
    // zui refuses an at-rule that the end of the sheet cuts off.
    try expectFailure(.eof_in_prelude, 1, 16, "@import 'a.css'");
    try expectFailure(.eof_in_block, 1, 15, "@media print {");
}

test "an at-rule's name is a keyword: any case, any escape (§5.5.2, §8.2)" {
    try expectOutline("@media 0 @media 0 @font_face 1", "@MEDIA print {} @m\\65 dia print {} @Font-Face { font-family: x }");
    try expectFailure(.unknown_at_rule, 1, 1, "@medias print {}");
    // A vendor's at-rule this list does not know keeps its block unread.
    try expectOutline("@vendor 0 @vendor 0", "@-x-thing { anything: { } [ ] ( ) } @-y-rule a b;");
}

test "consume a qualified rule ends at '{', and refuses the end of the sheet and a stray '}' (§5.5.3)" {
    try expectOutline("style 1", "a b > c { color: red }");
    try expectFailure(.eof_in_prelude, 1, 3, ".a");
    try expectFailure(.unexpected_r_brace, 1, 4, ".a } { }");
    try expectFailure(.invalid_block_item, 1, 6, ".a { .b } }");
    // Nested, the `;` is a stop token, and the rule is a parse error.
    try expectFailure(.invalid_block_item, 1, 6, ".a { .b; }");
    try expectFailure(.invalid_block_item, 1, 6, ".a { color red; }");
    // At the top, the `;` joins the prelude, where a selector cannot hold it.
    try expectFailure(.unexpected_token, 1, 2, "a; b { }");
    try expectFailure(.expected_selector, 1, 1, "{ color: red }");
}

test "a qualified rule whose prelude starts like a custom property is no rule (§5.5.3)" {
    try expectFailure(.custom_property_prelude, 1, 1, "--x: y { }");
    try expectFailure(.custom_property_prelude, 1, 2, " --x:hover { color: red }");
    // Nested, it is a custom property whose value holds a block.
    try expectDeclarations("--foo: hover {color: red}", ".a { --foo:hover {color: red} }");
}

test "consume a block's contents: declarations, rules, and the runs between (§5.5.4, §5.5.5)" {
    try expectOutline("style 1", ".a { ; ; color: red;; }");
    try expectOutline("style 1 { style 1 style 1 nested_declarations 1 }", ".a { color: red; &:hover { color: blue } b { gap: 0 } padding: 1px; }");
    try expectOutline("style 1 { @media 1 nested_declarations 2 }", ".a { color: red; @media print { gap: 0 } gap: 1px; margin: 0 }");
    try expectOutline("style 0 { style 0 }", ".a { .b { } }");
    // An ident and a colon start a declaration, which a block makes a rule.
    try expectOutline("style 0 { style 1 }", ".a { a:hover { color: red } }");
    try expectFailure(.unknown_pseudo_class, 1, 11, ".a { font:bold { } }");
}

test "each kind of block holds what its grammar names (§7.1)" {
    // <declaration-list>
    try expectOutline("@font_face 2", "@font-face { font-family: x; src: url(x.woff2) }");
    try expectFailure(.invalid_block_item, 1, 22, "@font-face { src: x; .b { } }");
    try expectFailure(.not_allowed_here, 1, 14, "@font-face { @media print { } }");
    // <qualified-rule-list>
    try expectOutline("@keyframes 0 { keyframe 1 keyframe 1 }", "@keyframes spin { from { opacity: 0 } TO { opacity: 1 } }");
    try expectFailure(.invalid_block_item, 1, 19, "@keyframes spin { gap: 0; }");
    // <declaration-rule-list>
    try expectOutline("@page 1 { @top_left 1 }", "@page { margin: 1in; @top-left { content: 'x' } }");
    try expectFailure(.invalid_block_item, 1, 9, "@page { .a { } }");
    // <rule-list> at the top, and <block-contents> nested.
    try expectOutline("@media 0 { style 1 }", "@media print { .a { gap: 0 } }");
    try expectFailure(.invalid_block_item, 1, 16, "@media print { gap: 0; }");
    try expectOutline("style 0 { @media 1 }", ".a { @media print { gap: 0; } }");
    // <block-contents>
    try expectOutline("style 1 { style 0 @supports 0 }", ".a { gap: 0; .b { } @supports (gap: 0) { } }");
}

test "consume a declaration: name, colon, value, and !important (§5.5.6)" {
    try expectDeclarations("color: red", ".a { color : red }");
    try expectDeclarations("color: red!", ".a { color: red !important }");
    try expectDeclarations("color: red!", ".a { color: red ! important }");
    try expectDeclarations("color: red!", ".a { color: red !IMPORTANT; }");
    try expectDeclarations("color: red!", ".a { color: red !/**/important }");
    try expectDeclarations("color: red!", ".a { color: red !\\69mportant }");
    try expectDeclarations("margin: 0 auto", ".a{margin:0 auto}");
    try expectDeclarations("COLOR: red; co\\lor: blue", ".a { COLOR: red; co\\lor: blue }");
    try expectDeclarations("-webkit-appearance: none", ".a { -webkit-appearance: none }");
    try expectFailure(.invalid_important, 1, 17, ".a { color: red !important blue }");
    try expectFailure(.invalid_important, 1, 17, ".a { color: red !ie }");
    try expectFailure(.invalid_important, 1, 13, ".a { color: !important !important }");
    try expectFailure(.empty_value, 1, 6, ".a { color: ; }");
    try expectFailure(.empty_value, 1, 6, ".a { color: !important }");
    try expectFailure(.unknown_property, 1, 6, ".a { colour: red }");
    // The remnants of a bad declaration are a rule, which fails.
    try expectFailure(.invalid_block_item, 1, 6, ".a { 4px; }");
    // A block is a whole value or no value of a property.
    try expectDeclarations("color: {}", ".a { color: {} }");
}

test "a custom property takes any value but a '!' at its top (§5.5.6, §7.2)" {
    try expectDeclarations("--empty: ; --space: ; --block: { a: b; c: [d] }; --list: [ ( { } ) ]; --bang: (a ! b) { ! }; --x: y!; --i: !",
        \\.a {
        \\  --empty:;
        \\  --space: ;
        \\  --block: { a: b; c: [d] };
        \\  --list: [ ( { } ) ];
        \\  --bang: (a ! b) { ! };
        \\  --x: y !important;
        \\  --i: !important;
        \\}
    );
    try expectFailure(.invalid_important, 1, 13, ".a { --x: a ! b }");
    try expectFailure(.invalid_important, 1, 13, ".a { --x: a !important !important }");
    try expectFailure(.unmatched_bracket, 1, 11, ".a { --x: ) }");
    try expectFailure(.bad_url, 1, 17, ".a { --x: url(a b) }");
    try expectFailure(.newline_in_string, 1, 13, ".a { --x: 'a\nb' }");
    // `--` alone is reserved.
    try expectFailure(.unknown_property, 1, 6, ".a { --: x }");
}

test "component values: simple blocks and functions nest and must close (§5.5.8 to §5.5.10)" {
    try expectDeclarations(
        "grid-template-columns: [a] repeat(2, [b] minmax(0, 1fr)); width: calc(100% - (2 * var(--g, 4px)))",
        ".a { grid-template-columns: [a] repeat(2, [b] minmax(0, 1fr)); width: calc(100% - (2 * var(--g, 4px))) }",
    );
    try expectFailure(.unmatched_bracket, 1, 16, ".a { color: red) }");
    try expectFailure(.unmatched_bracket, 1, 16, ".a { color: red] }");
    // A `}` inside a function closes nothing there, and no grammar allows it.
    try expectFailure(.unmatched_bracket, 1, 19, ".a { color: rgb(1 } 2) }");
    try expectFailure(.unmatched_bracket, 1, 13, "@supports (a] { }");
    // zui refuses a block or a function that the end of the sheet cuts off.
    try expectFailure(.eof_in_block, 1, 16, ".a { color: red");
    try expectFailure(.eof_in_block, 1, 22, ".a { color: rgb(1 2 3");
    try expectFailure(.eof_in_block, 1, 15, ".a { --x: [ ( ");
}

test "the value of unicode-range holds unicode ranges (§5.5.11)" {
    const source = "@font-face { font-family: x; unicode-range: U+0025-00FF, u+4??, U+26; src: url(x.woff2) }";
    var sheet = try parseBoth(source);
    defer sheet.deinit(testing.allocator);
    const value = sheet.declarations[1].value;
    var ranges: [3]tokenizer.UnicodeRange = undefined;
    var len: usize = 0;
    for (sheet.tokens[value.start..value.end]) |token| if (token.tag == .unicode_range) {
        ranges[len] = tokenizer.unicodeRange(token.loc.slice(source));
        len += 1;
    };
    try testing.expectEqualSlices(tokenizer.UnicodeRange, &.{ .{ .start = 0x25, .end = 0xff }, .{ .start = 0x400, .end = 0x4ff }, .{ .start = 0x26, .end = 0x26 } }, ranges[0..len]);
    // The next declaration's tokens are read as usual.
    try testing.expectEqual(tokenizer.Token.Tag.url, sheet.tokens[sheet.declarations[2].value.start].tag);
}

test "a style rule's prelude is a selector list, and its names are those CSS defines (§8.1)" {
    try expectFailure(.unknown_pseudo_class, 1, 3, "a:hovr { }");
    try expectFailure(.unexpected_token, 1, 2, "a'b' { }");
    try expectFailure(.unknown_property, 2, 3, ".a {\n  colour: red;\n}");
    try expectFailure(.unknown_property, 1, 14, "@font-face { color: red }");
}

test "@charset is the bytes of section 3.2 at the very start, naming UTF-8 (§8.3)" {
    try expectOutline("@charset 0 style 1", "@charset \"utf-8\";\n.a { color: red }");
    try expectOutline("@charset 0", "@charset \"UTF-16LE\";");
    try expectOutline("@charset 0", "\xEF\xBB\xBF@charset \"iso-8859-1\";");
    try expectFailure(.misplaced_at_rule, 1, 2, " @charset \"utf-8\";");
    try expectFailure(.misplaced_at_rule, 1, 20, "@import 'a.css';   @charset \"utf-8\";");
    try expectFailure(.misplaced_at_rule, 1, 18, "@charset \"utf-8\";@charset \"utf-8\";");
    try expectFailure(.invalid_prelude, 1, 10, "@charset 'utf-8';");
    try expectFailure(.invalid_prelude, 1, 11, "@charset  \"utf-8\";");
    try expectFailure(.invalid_prelude, 1, 10, "@charset \"utf-8\" ;");
    try expectFailure(.invalid_prelude, 1, 10, "@charset \"iso-8859-1\";");
    try expectFailure(.invalid_prelude, 1, 10, "@charset utf-8;");
    try expectFailure(.invalid_prelude, 1, 10, "@CHARSET \"utf-8\";");
}

test "@import comes before every rule but @charset and @layer statements, and @namespace after it" {
    try expectOutline("@charset 0 @layer 0 @import 0 @layer 0 @import 0 @namespace 0 @layer 0 @namespace 0 style 0", "@charset \"utf-8\"; @layer a; @import 'a.css'; @layer b; @import 'b.css'; @namespace svg url(x); @layer c; @namespace url(y); a {}");
    try expectFailure(.misplaced_at_rule, 2, 1, ".a {}\n@import url(a.css);");
    try expectFailure(.misplaced_at_rule, 1, 25, "@namespace url(x);      @import 'a.css';");
    try expectFailure(.misplaced_at_rule, 1, 14, "@layer a { } @import 'a.css';");
    try expectFailure(.misplaced_at_rule, 1, 17, "@media print {} @namespace url(x);");
    try expectFailure(.not_allowed_here, 1, 16, "@media print { @import url(a.css); }");
}

test "the preludes of the at-rules whose grammar is short" {
    try expectValid(
        \\@layer reset, base.colors, a./**/b, c/**/.d;
        \\@import url(a.css);
        \\@import "b.css" layer(base) supports(display: grid) screen and (min-width: 600px);
        \\@namespace svg url(http://www.w3.org/2000/svg);
        \\@namespace "http://www.w3.org/1999/xhtml";
        \\@namespace math url("http://www.w3.org/1998/Math/MathML");
        \\@layer base { .a { color: red } }
        \\@layer { .b { color: blue } }
        \\@media { .c { color: red } }
        \\@scope { .d { color: red } }
        \\@property --angle { syntax: '<angle>'; inherits: false; initial-value: 0deg; }
        \\@custom-media --narrow (width < 600px);
    );
    try expectFailure(.invalid_prelude, 1, 15, "@layer a.b, c d;");
    try expectFailure(.invalid_prelude, 1, 10, "@layer a .b;");
    try expectFailure(.invalid_prelude, 1, 9, "@layer a, b { }");
    try expectFailure(.invalid_prelude, 1, 1, "@layer;");
    try expectFailure(.invalid_prelude, 1, 9, "@import 1;");
    try expectFailure(.invalid_prelude, 1, 16, "@namespace svg x y;");
    try expectFailure(.invalid_prelude, 1, 20, "@namespace svg url(\"x\" y);");
    try expectFailure(.invalid_prelude, 1, 19, "@keyframes spin { 50 { } }");
    try expectFailure(.invalid_prelude, 1, 11, "@property angle { }");
    try expectFailure(.invalid_prelude, 1, 12, "@font-face x { }");
    try expectFailure(.invalid_prelude, 1, 1, "@supports { }");
    try expectFailure(.invalid_prelude, 1, 15, "@custom-media x (width < 1px);");
    try expectFailure(.unexpected_block, 1, 1, "@import url(a.css) { }");
    try expectFailure(.missing_block, 1, 1, "@media screen;");
}

test "the examples of CSS Nesting §3.2" {
    try expectOutline("style 1 { style 1 style 1 }", ".foo { color: blue; & > .bar { color: red; } > .baz { color: green; } }");
    try expectOutline("style 1 { style 1 }", ".foo { color: blue; &.bar { color: red; } }");
    try expectOutline("style 1 { style 1 }", ".foo, .bar { color: blue; + .baz, &.qux { color: red; } }");
    try expectOutline("style 1 { style 1 }", ".foo { color: blue; & .bar & .baz & .qux { color: red; } }");
    try expectOutline("style 1 { style 1 }", ".foo { color: red; .parent & { color: blue; } }");
    try expectOutline("style 1 { style 1 }", ".foo { color: red; :not(&) { color: blue; } }");
    try expectOutline("style 1 { style 1 }", ".foo { color: red; + .bar + & { color: blue; } }");
    try expectOutline("style 1 { style 1 }", ".foo { color: blue; & { padding: 2ch; } }");
    try expectOutline("style 1 { style 1 }", ".foo { color: blue; && { padding: 2ch; } }");
    try expectOutline("style 0 { style 1 }", ".error, #e404 { &:hover > .baz { color: red; } }");
    try expectOutline("style 0 { style 1 }", ".ancestor .el { .other-ancestor & { color: red; } }");
    try expectOutline("style 0 { style 1 }", ".foo { & :is(.bar, &.baz) { color: red; } }");
    try expectOutline("style 1 { style 1 { style 1 } }",
        \\figure {
        \\  margin: 0;
        \\  > figcaption {
        \\    background: hsl(0 0% 0% / 50%);
        \\    > p { font-size: .9rem; }
        \\  }
        \\}
    );
    try expectOutline("@layer 0 { style 1 { style 1 } }", "@layer base { html { block-size: 100%; body { min-block-size: 100%; } } }");
    try expectOutline("@layer 0 { style 1 { @layer 0 { style 1 } } }", "@layer base { html { block-size: 100%; @layer support { body { min-block-size: 100%; } } } }");
    try expectOutline("@scope 0 { style 2 { style 1 } }", "@scope (.card) to (> header) { :scope { inline-size: 40ch; aspect-ratio: 3/4; > header { border-block-end: 1px solid white; } } }");
    try expectOutline("style 2 { @scope 0 { style 1 } }", ".card { inline-size: 40ch; aspect-ratio: 3/4; @scope (&) to (> header > *) { :scope > header { border-block-end: 1px solid white; } } }");
}

test "the examples of CSS Nesting §3.3 and §3.4" {
    try expectOutline("style 1 { @media 1 }", ".foo { display: grid; @media (orientation: landscape) { grid-auto-flow: column; } }");
    try expectOutline("style 1 { @media 1 { @media 1 } }", ".foo { display: grid; @media (orientation: landscape) { grid-auto-flow: column; @media (min-width > 1024px) { max-inline-size: 1024px; } } }");
    try expectOutline("style 0 { @layer 1 { @layer 0 { style 1 } } }", "html { @layer base { block-size: 100%; @layer support { & body { min-block-size: 100%; } } } }");
    try expectOutline("style 2 { @scope 0 { style 1 } }", ".card { inline-size: 40ch; aspect-ratio: 3/4; @scope (&) { :scope { border: 1px solid white; } } }");
    try expectOutline("style 1 { @scope 0 { style 1 } }", ".parent { color: blue; @scope (& > .scope) to (& .limit) { & .content { color: red; } } }");
    try expectOutline("style 1 { style 1 nested_declarations 1 }", "article { color: green; & { color: blue; } color: red; }");
    try expectOutline("style 1 { style 1 }", "article { color: blue; :where(&) { color: red; } }");
    // Only group rules nest in a style rule.
    try expectFailure(.not_allowed_here, 1, 6, ".a { @font-face { } }");
    try expectFailure(.not_allowed_here, 1, 6, ".a { @keyframes x { } }");
}

/// A sheet with every at-rule CSS defines.
const every_at_rule =
    \\@charset "utf-8";
    \\@layer reset, base.colors;
    \\@import url(a.css);
    \\@media screen and (min-width: 600px) { @media (hover) { .c { color: red } } }
    \\@supports (display: grid) and (not (display: inline-grid)) { .d { display: grid } }
    \\@container sidebar (min-width: 400px) { .e { width: 50% } }
    \\@scope (.card) to (.content) { img { border: 1px solid } }
    \\@starting-style { .f { opacity: 0 } }
    \\@font-face { font-family: "Inter"; src: url(inter.woff2) format("woff2"); unicode-range: U+0000-00FF, U+0131; }
    \\@font-feature-values Font One { font-display: swap; @styleset { nice-style: 12; } @swash { fancy: 1 } }
    \\@font-palette-values --identifier { font-family: Bixa; override-colors: 0 red; }
    \\@counter-style thumbs { system: cyclic; symbols: "👍"; suffix: " "; }
    \\@keyframes spin { from { transform: rotate(0) } 50%, 75% { opacity: .5 } to { transform: rotate(1turn) } }
    \\@keyframes "quoted name" { 0% { top: 0 } }
    \\@-webkit-keyframes spin { from { opacity: 0 } }
    \\@page :first { margin: 1in; @top-left { content: "x" } @bottom-right-corner { content: counter(page) } }
    \\@view-transition { navigation: auto; }
    \\@position-try --custom-bottom { top: anchor(bottom); }
    \\@-moz-document url-prefix() { .g { color: red } }
    \\@-ms-viewport { width: device-width; }
;

test "a sheet parsed whole: every at-rule CSS defines (§5.4.3)" {
    try expectValid(every_at_rule);
    // A byte order mark starts the sheet, and the tokens start after it.
    try expectOutline("style 1", "\xEF\xBB\xBF.a { color: red }");
}

test "the tokenizer's errors stop the parse where they are (§4)" {
    try expectFailure(.unterminated_comment, 1, 6, ".a {}/* a");
    try expectFailure(.newline_in_string, 1, 20, ".a { content: \"line\nbreak\" }");
    try expectFailure(.unterminated_string, 1, 15, ".a { content: \"x");
    try expectFailure(.bad_url, 1, 24, ".a { background: url(a b) }");
    try expectFailure(.unterminated_url, 1, 18, ".a { background: url(a");
    try expectFailure(.invalid_escape, 1, 6, ".a { \\\n }");
    try expectFailure(.eof_in_escape, 1, 3, ".a\\");
}

/// Parses `source` with recovery in the compiler and at run time, checks
/// that both give the same sheet and list the same errors, and returns the
/// one parsed at run time, which the caller frees.
fn recoverBoth(comptime source: [:0]const u8) !Sheet {
    const compiled = comptime Sheet.parseComptimeRecovering(source);
    var sheet = try Sheet.parseRecovering(testing.allocator, source);
    errdefer sheet.deinit(testing.allocator);
    try testing.expectEqualDeep(compiled.tokens, sheet.tokens);
    try testing.expectEqualDeep(compiled.rules, sheet.rules);
    try testing.expectEqualDeep(compiled.declarations, sheet.declarations);
    try testing.expectEqualDeep(compiled.selectors, sheet.selectors);
    try testing.expectEqualDeep(compiled.errors, sheet.errors);
    return sheet;
}

/// What a parse with recovery makes of `source`: on the first line the
/// declarations it keeps as `expectDeclarations` writes them, on the
/// second the outline of its rules as `expectOutline` writes it, and then
/// a line for each error: its tag, its line and column, and for one that
/// dropped something, what was dropped and the text that went.
fn expectRecovered(expected: []const u8, comptime source: [:0]const u8) !void {
    var sheet = try recoverBoth(source);
    defer sheet.deinit(testing.allocator);
    var buffer: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    for (sheet.declarations, 0..) |declaration, i| {
        if (i > 0) try w.writeAll("; ");
        try w.print("{s}: {s}", .{ sheet.propertyName(declaration), sheet.rangeText(declaration.value) });
        if (declaration.important) try w.writeByte('!');
    }
    try w.writeByte('\n');
    try writeOutline(&sheet, &w, sheet.topLevel());
    const diagnostics = sheet.diagnose();
    for (sheet.errors) |err| {
        const where = diagnostics.locationOf(err.loc);
        try w.print("\n{t} {d}:{d}", .{ err.tag, where.line, where.column });
        if (err.dropped != .nothing) try w.print(" {t} `{s}`", .{ err.dropped, err.extent.slice(sheet.source) });
    }
    try testing.expectEqualStrings(expected, w.buffered());
}

test "recovery: a valid sheet lists nothing and parses as a strict parse does" {
    const source =
        \\@import 'a.css';
        \\.a { color: red; &:hover { color: blue } gap: 0 }
        \\@media print { .b { margin: 0 !important } }
    ;
    var strict = try parseBoth(source);
    defer strict.deinit(testing.allocator);
    var sheet = try recoverBoth(source);
    defer sheet.deinit(testing.allocator);
    try testing.expectEqual(0, sheet.errors.len);
    try testing.expectEqualDeep(strict.tokens, sheet.tokens);
    try testing.expectEqualDeep(strict.rules, sheet.rules);
    try testing.expectEqualDeep(strict.declarations, sheet.declarations);
    try testing.expectEqualDeep(strict.selectors, sheet.selectors);
}

test "recovery: a declaration with an unknown property is ignored, and its rule stays (§8.1)" {
    try expectRecovered(
        \\color: green; gap: 0
        \\style 2
        \\unknown_property 1:6 declaration `colour: red`
    , ".a { colour: red; color: green; gap: 0 }");
    // The last declaration of a block needs no `;`.
    try expectRecovered(
        \\color: green
        \\style 1
        \\unknown_property 1:20 declaration `colour: red `
    , ".a { color: green; colour: red }");
    // A descriptor is known only in its own at-rule.
    try expectRecovered(
        \\font-family: x
        \\@font_face 1
        \\unknown_property 1:30 declaration `color: red `
    , "@font-face { font-family: x; color: red }");
}

test "recovery: a declaration whose value the grammar of declarations refuses is ignored (§5.5.6, §7.2, §8.1)" {
    // Nothing after the colon.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\empty_value 1:6 declaration `color:`
    , ".a { color:; gap: 0 }");
    // A `!` that is not `!important` at the end.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\invalid_important 1:17 declaration `color: red !x`
        \\invalid_important 1:28 declaration `color: ! important red`
    , ".a { color: red !x; color: ! important red; gap: 0 }");
    // A `{}` block beside anything else, outside a custom property.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unknown_pseudo_class 1:12 rule `color:red {}`
    , ".a { color:red {} gap: 0 }");
}

test "recovery: a bad declaration ends at its ';', at the '}' of its block, or at the end of the sheet (§5.5.5, §5.5.6)" {
    // No colon: read as a rule, which stops at the `;`.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\invalid_block_item 1:6 declaration `color red`
    , ".a { color red; gap: 0 }");
    // Brackets before the `;` belong to what is dropped, with each `;`
    // and `}` inside them, though the `}` is what makes the value invalid.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unmatched_bracket 1:26 declaration `colour: f(a; b) [c; }]`
    , ".a { colour: f(a; b) [c; }]; gap: 0 }");
    // A `{}` block ends it as a rule's block does, and what follows is a
    // declaration of the same run, since the run before it was empty.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\expected_selector 1:13 rule `colour: f(a; b) {e; f}`
    , ".a { colour: f(a; b) {e; f}; gap: 0 }");
    // The `}` of the block ends it, and the rule after it is read.
    try expectRecovered(
        \\gap: 0
        \\style 0 style 1
        \\unknown_property 1:6 declaration `colour: red `
    , ".a { colour: red } .b { gap: 0 }");
    // The end of the sheet ends it, and closes the block.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unknown_property 1:14 declaration `colour: red`
        \\eof_in_block 1:25
    , ".a { gap: 0; colour: red");
    // What starts with no ident is no declaration.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\invalid_block_item 1:6 declaration `1px: red`
        \\invalid_block_item 1:16 declaration `<!-- `
    , ".a { 1px: red; <!-- ; gap: 0 }");
}

test "recovery: a style rule whose selector list is invalid is dropped with its block (§5.5.3, §8.1)" {
    try expectRecovered(
        \\color: green
        \\style 1
        \\unknown_pseudo_class 1:2 rule `:frob { color: red; .x { gap: 0 } }`
    , ":frob { color: red; .x { gap: 0 } } .a { color: green }");
    // One bad selector of the list drops the rule.
    try expectRecovered(
        \\color: green
        \\style 1
        \\expected_selector 1:5 rule `.a, 1 { color: red }`
    , ".a, 1 { color: red } .a { color: green }");
    // No prelude at all.
    try expectRecovered(
        \\color: green
        \\style 1
        \\expected_selector 1:1 rule `{ color: red }`
    , "{ color: red } .a { color: green }");
    // A list that forgives drops only the selector it cannot read.
    try expectRecovered(
        \\color: green
        \\style 1
    , ":is(.a, :frob) { color: green }");
}

test "recovery: a qualified rule that the end of the sheet cuts off before its block is dropped (§5.5.3)" {
    try expectRecovered(
        \\color: green
        \\style 1
        \\eof_in_prelude 1:27 rule `.b > c`
    , ".a { color: green } .b > c");
}

test "recovery: a '}' at the top of the sheet joins the prelude of the rule after it (§5.5.3)" {
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unexpected_r_brace 1:20 rule `} .b { color: red }`
    , ".a { gap: 0 }      } .b { color: red }");
}

test "recovery: a rule whose prelude starts as a custom property does is no rule (§5.5.3)" {
    // At the top its block goes with it.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\custom_property_prelude 1:1 rule `--x:hover { color: red }`
    , "--x:hover { color: red } .a { gap: 0 }");
    // Nested, it is a custom property, whose value may hold a block.
    try expectRecovered(
        \\--x: hover { color: red }; gap: 0
        \\style 2
    , ".a { --x:hover { color: red }; gap: 0 }");
}

test "recovery: a nested rule that is invalid is dropped, and declarations after its block start a new run (§5.5.5)" {
    try expectRecovered(
        \\color: red; gap: 0
        \\style 1 { nested_declarations 1 }
        \\unknown_pseudo_class 1:20 rule `&:frob { margin: 0 }`
    , ".a { color: red; &:frob { margin: 0 } gap: 0 }");
    // A nested rule cut off by the `}` of the block around it.
    try expectRecovered(
        \\color: red
        \\style 1
        \\invalid_block_item 1:18 declaration `.b `
    , ".a { color: red; .b }");
    // A rule where the block's grammar takes only declarations.
    try expectRecovered(
        \\font-family: x; src: local(x)
        \\@font_face 2
        \\invalid_block_item 1:30 rule `.b { color: red }`
    , "@font-face { font-family: x; .b { color: red } src: local(x) }");
}

test "recovery: the end of the sheet closes each open block and function, and keeps what they hold (§5.5.4, §5.5.9, §5.5.10)" {
    try expectRecovered(
        \\color: red
        \\style 1
        \\eof_in_block 1:16
    , ".a { color: red");
    try expectRecovered(
        \\transform: translate(50px
        \\style 1
        \\eof_in_block 1:33
    , ".foo { transform: translate(50px");
    try expectRecovered(
        \\gap: 0
        \\@media 0 { style 0 { style 1 } }
        \\eof_in_block 1:32
    , "@media print { .a { .b { gap: 0");
    try expectRecovered(
        \\grid-template-columns: [a
        \\style 1
        \\eof_in_block 1:31
    , ".a { grid-template-columns: [a");
    // A `[` in a prelude is closed only by its `]`, so the `{}` after it
    // is inside it, and the selector it makes is invalid.
    try expectRecovered(
        \\
        \\
        \\invalid_attribute 1:8 rule `.a[b=c { color: red } ]{ color: red`
    , ".a[b=c { color: red } ]{ color: red");
}

test "recovery: an at-rule ends at its ';', its block, the '}' around it or the end of the sheet (§5.5.2)" {
    try expectRecovered(
        \\
        \\@import 0
    , "@import 'a.css'");
    try expectRecovered(
        \\
        \\style 0 { @layer 0 }
    , ".a { @layer x }");
    try expectRecovered(
        \\gap: 0
        \\@media 0 { style 1 }
        \\eof_in_block 1:27
    , "@media print { .a { gap: 0");
}

test "recovery: an at-rule CSS does not define is dropped, to its ';' or with its block (§8)" {
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unknown_at_rule 1:1 at_rule `@frob a b c;`
        \\unknown_at_rule 1:14 at_rule `@frob { .x { color: red } ; }`
    , "@frob a b c; @frob { .x { color: red } ; } .a { gap: 0 }");
    // Nested, the `}` of the block around it ends it. An at-rule ends the
    // run of declarations before it, dropped or not (section 5.5.5).
    try expectRecovered(
        \\gap: 0; margin: 0
        \\style 1 { nested_declarations 1 }
        \\unknown_at_rule 1:14 at_rule `@frob x;`
        \\unknown_at_rule 1:34 at_rule `@frob y `
    , ".a { gap: 0; @frob x; margin: 0; @frob y }");
    // The end of the sheet ends it.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unknown_at_rule 1:14 at_rule `@frob (a`
    , ".a { gap: 0 }@frob (a");
}

test "recovery: an at-rule that its grammar or its place refuses is dropped (§8)" {
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\invalid_prelude 1:12 at_rule `@keyframes 1 { from { gap: 0 } }`
        \\unexpected_block 1:34 at_rule `@import 'a.css' { }`
        \\missing_block 1:54 at_rule `@media print;`
        \\not_allowed_here 1:73 at_rule `@import 'b.css';`
    , "@keyframes 1 { from { gap: 0 } } @import 'a.css' { } @media print; .a { @import 'b.css'; gap: 0 }");
    // `@import` after a rule, and `@charset` anywhere but at the start.
    try expectRecovered(
        \\gap: 0
        \\style 1 @media 0
        \\misplaced_at_rule 1:14 at_rule `@import 'a.css';`
        \\misplaced_at_rule 1:31 at_rule `@charset "utf-8";`
    , ".a { gap: 0 }@import 'a.css'; @charset \"utf-8\"; @media print {}");
    // A rule that was dropped does not end the imports.
    try expectRecovered(
        \\
        \\@import 0
        \\unknown_at_rule 1:1 at_rule `@frob;`
        \\unknown_pseudo_class 1:9 rule `:frob { }`
    , "@frob; :frob { } @import 'a.css';");
    // A keyframe whose selector is no offset goes, and the others stay.
    try expectRecovered(
        \\gap: 0
        \\@keyframes 0 { keyframe 1 }
        \\invalid_prelude 1:16 rule `middle { gap: 1px }`
    , "@keyframes k { middle { gap: 1px } to { gap: 0 } }");
}

test "recovery: a ')' or a ']' that closes nothing drops what holds it (§5.5.7, §7.2)" {
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unmatched_bracket 1:16 declaration `color: red) blue`
        \\unmatched_bracket 1:40 declaration `margin: ] `
    , ".a { color: red) blue; gap: 0; margin: ] }");
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unmatched_bracket 1:3 rule `.a) { color: red }`
    , ".a) { color: red } .b { gap: 0 }");
    // In a media query it is a query that matches nothing, by the query's
    // own grammar, and the rule stays.
    try expectRecovered(
        \\gap: 0
        \\@media 0 { style 1 }
    , "@media print, ) { .a { gap: 0 } }");
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unmatched_bracket 1:11 at_rule `@supports ) { .a { color: red } }`
    , "@supports ) { .a { color: red } } .b { gap: 0 }");
}

test "recovery: a string that a newline ends is a bad string, which drops what holds it (§4.3.5)" {
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\newline_in_string 1:15 declaration `content: "line
        \\`
    , ".a { content: \"line\n; gap: 0 }");
    // The rest of the line is read as tokens of its own, so the quote
    // that was to close the string opens one that takes in the rest of
    // the sheet.
    try expectRecovered(
        \\
        \\style 0
        \\newline_in_string 1:15 declaration `content: "line
        \\break"; gap: 0 }`
        \\unterminated_string 2:6
        \\eof_in_block 2:17
    , ".a { content: \"line\nbreak\"; gap: 0 }");
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\newline_in_string 1:5 rule `a[b="c
        \\] { color: red }`
    , "a[b=\"c\n] { color: red } .b { gap: 0 }");
}

test "recovery: the end of the sheet closes a string, a url, a comment and an escape (§4.3.2, §4.3.5, §4.3.6, §4.3.7)" {
    try expectRecovered(
        \\content: "x
        \\style 1
        \\unterminated_string 1:15
        \\eof_in_block 1:17
    , ".a { content: \"x");
    try expectRecovered(
        \\background: url(a
        \\style 1
        \\unterminated_url 1:18
        \\eof_in_block 1:23
    , ".a { background: url(a");
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\unterminated_comment 1:14
    , ".a { gap: 0 }/* a");
    try expectRecovered(
        \\gap: 0 \
        \\style 1
        \\eof_in_escape 1:13
        \\eof_in_block 1:14
    , ".a { gap: 0 \\");
}

test "recovery: a url that holds what no url may is a bad url, which drops what holds it (§4.3.6, §4.3.15)" {
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\bad_url 1:18 declaration `background: url(a b) `
    , ".a { background: url(a b) ; gap: 0 }");
    // The bad url ends at its `)`, so a `;` and a `}` inside it are its
    // own.
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\bad_url 1:18 declaration `background: url(a"; } b)`
    , ".a { background: url(a\"; } b); gap: 0 }");
}

test "recovery: a '\\' before a newline is a delimiter, which the grammar around it decides (§4.3.1)" {
    try expectRecovered(
        \\gap: 0
        \\style 1
        \\invalid_escape 1:3
        \\unexpected_token 1:3 rule `.a\
        \\ { color: red }`
    , ".a\\\n { color: red } .b { gap: 0 }");
}

test "recovery: a sheet with every kind of error keeps each rule beside one" {
    try expectRecovered(
        \\color: green; gap: 0; margin: 0; padding: 0
        \\style 1 @media 0 { style 1 } style 2
        \\unknown_property 2:3 declaration `colour: red`
        \\unknown_pseudo_class 5:2 rule `:frob { color: red }`
        \\unknown_at_rule 6:1 at_rule `@frob { .x { color: red } }`
        \\invalid_block_item 8:6 declaration `*zoom: 1`
        \\eof_in_block 9:13
    ,
        \\.a {
        \\  colour: red;
        \\  color: green;
        \\}
        \\:frob { color: red }
        \\@frob { .x { color: red } }
        \\@media print { .b { gap: 0 } }
        \\.c { *zoom: 1; margin: 0;
        \\  padding: 0
    );
}

/// A sheet of the values the cascade reads, for the classes `board` and
/// `card`: functions, lists, shorthands, nesting and each group rule.
const cascade_sheet =
    \\:root { --gap: 4px; --tone: oklch(60% 0.1 240 / 80%); color-scheme: light dark }
    \\.board { display: flex; gap: var(--gap, 2px); padding: calc(1px + 2 * var(--gap)); counter-reset: item 1 }
    \\.board > .card:nth-child(2n + 1):not(.x, [data-a="b" i]) { margin: 0 auto; width: min(50%, 20em); transform: translate(10px, -5%) rotate(0.25turn) }
    \\.card {
    \\  color: light-dark(#102030, rgb(200 210 220 / 0.5));
    \\  background: linear-gradient(to right in oklab, red 10%, var(--tone)) no-repeat, url("a b.png") center / cover;
    \\  border: 1px solid currentcolor; border-radius: 4px 8px / 2px;
    \\  box-shadow: 0 1px 2px #0008, inset 0 0 0 1px blue;
    \\  font: italic 600 12px/1.5 "Inter", sans-serif;
    \\  transition: opacity 0.2s cubic-bezier(0.2, 0, 0, 1) 50ms, transform 1s steps(4, jump-end);
    \\  animation: pulse 2s infinite alternate;
    \\  grid-template-columns: [a] repeat(2, minmax(0, 1fr)) [b];
    \\  &:hover { opacity: 0.5 !important }
    \\  &::before { content: "\201C" counter(item) "\A" attr(title); quotes: "«" "»" }
    \\  @media (width >= 600px) { padding: 1e1px }
    \\}
    \\@keyframes pulse { from { opacity: 0 } 50% { opacity: .5 } to { opacity: 1 } }
    \\@media screen and (min-width: 40em), not print { .card { text-decoration: underline wavy red 2px; text-shadow: 1px 1px 2px black } }
    \\@supports (display: grid) and (not (selector(:frob))) { .card { display: grid } }
    \\@container (min-width: 300px) { .card { font-size: clamp(10px, 2cqw, 20px) } }
    \\@layer base { .card { line-height: 1.2 } }
    \\@scope (.board) to (.card) { :scope > * { z-index: 1 } }
    \\@font-face { font-family: "X"; src: url(x.woff2) format("woff2"); unicode-range: U+0-7F, U+4?? }
    \\@property --gap { syntax: "<length>"; inherits: false; initial-value: 0px }
;

/// A sheet of the tokens section 4 reads in their odd forms, and of each
/// error the parser recovers from.
const odd_sheet =
    \\/* a comment */ <!-- .a\62 c, #id\ 1, a[title="x\"y\
    \\z" s], *|b, |c { content: 'it''s' "a\00e9 b"; width: +1.5e+3px; height: -.5E-2em; margin: 100% }
    \\--> é日本 { background: url( a\)b.png ) URL("q") url(); --x: {[(])} \; ; --empty:; }
    \\.card { colour: red; color: green; padding: 1 2 3 4 5; *zoom: 1; margin: ]; width: f(a; b) [c; }]; top: 1px !x }
    \\.card:frob { padding: 9px } } .card { opacity: 0.5 }
    \\@frob a b { .x { color: red } } @import "late.css"; @media ) , print { .card { gap: 0 } }
    \\.card { content: "line
    \\break; background: url(a b); height: 2px\
    \\ ; --y: a /* c */ b; .x }
    \\@keyframes k { middle { gap: 1px } to { gap: 0 } }
    \\.board { &:frob { margin: 0 } gap: 1px; @frob x; padding: 2px; color red
;

/// Sheets that hold between them every construct the parser reads and
/// every error it recovers from, for the tests that read each prefix of a
/// sheet: with recovery no text is an error, so a sheet cut at any byte
/// must parse.
pub const corpus = [_][:0]const u8{ every_at_rule, cascade_sheet, odd_sheet };

/// Fails unless every index and every place `sheet` holds lies inside it.
fn expectSound(sheet: *const Sheet) !void {
    const len = sheet.source.len;
    var place: u32 = 0;
    for (sheet.tokens) |token| {
        try testing.expect(place <= token.loc.start and token.loc.start <= token.loc.end and token.loc.end <= len);
        place = token.loc.start;
    }
    for (sheet.rules, 0..) |rule, index| {
        try testing.expect(rule.end > index and rule.end <= sheet.rules.len);
        try testing.expect(rule.prelude.start <= rule.prelude.end and rule.prelude.end <= sheet.tokens.len);
        try testing.expect(rule.declarations.start <= rule.declarations.end and rule.declarations.end <= sheet.declarations.len);
        try testing.expect(rule.selectors.start <= rule.selectors.end and rule.selectors.end <= sheet.selectors.len);
        if (rule.block) |block| try testing.expect(block.start <= block.end and block.end <= sheet.tokens.len);
    }
    for (sheet.declarations) |declaration| {
        try testing.expect(declaration.name < sheet.tokens.len);
        try testing.expect(declaration.value.start <= declaration.value.end and declaration.value.end <= sheet.tokens.len);
    }
    place = 0;
    for (sheet.errors) |err| {
        try testing.expect(place <= err.loc.start and err.loc.start <= err.loc.end and err.loc.end <= len);
        try testing.expect(err.extent.start <= err.loc.start and err.loc.start <= err.extent.end and err.extent.end <= len);
        place = err.loc.start;
    }
}

test "recovery: every prefix of a sheet parses, with nothing out of bounds and no leak" {
    const gpa = testing.allocator;
    for (corpus) |whole| {
        for (0..whole.len + 1) |len| {
            const source = try gpa.dupeSentinel(u8, whole[0..len], 0);
            defer gpa.free(source);
            var sheet = try Sheet.parseRecovering(gpa, source);
            defer sheet.deinit(gpa);
            expectSound(&sheet) catch |err| {
                std.debug.print("after {d} bytes: {s}\n", .{ len, source });
                return err;
            };
            // The head of the sheet reads to its body.
            var head: imports.Head = .init(source);
            var end: u32 = 0;
            while (head.next()) |item| switch (item) {
                .text, .charset, .namespace, .body => |loc| end = loc.end,
                .import => {},
            };
            try testing.expect(end <= len);
        }
    }
}

test "recovery: what closes a sheet cut at any byte leaves the rule after it whole" {
    const gpa = testing.allocator;
    const after = "\n.after { gap: 0 }";
    for (corpus) |whole| {
        for (0..whole.len + 1) |len| {
            const prefix = try gpa.dupeSentinel(u8, whole[0..len], 0);
            defer gpa.free(prefix);
            var joined: std.ArrayList(u8) = .empty;
            defer joined.deinit(gpa);
            try joined.appendSlice(gpa, prefix);
            try imports.appendClosing(gpa, &joined, prefix);
            try joined.appendSlice(gpa, after);
            const source = try gpa.dupeSentinel(u8, joined.items, 0);
            defer gpa.free(source);
            var sheet = try Sheet.parseRecovering(gpa, source);
            defer sheet.deinit(gpa);
            // The closed sheet keeps the declarations the cut one keeps,
            // and nothing in it is cut off.
            var cut = try Sheet.parseRecovering(gpa, prefix);
            defer cut.deinit(gpa);
            errdefer std.debug.print("after {d} bytes: {s}\n", .{ len, source });
            try testing.expect(!sheet.isCutOff());
            try testing.expectEqual(cut.declarations.len + 1, sheet.declarations.len);
            for (cut.declarations, sheet.declarations[0..cut.declarations.len]) |a, b| {
                try testing.expectEqual(a.property, b.property);
                try testing.expectEqual(a.name, b.name);
                try testing.expectEqual(a.important, b.important);
                try testing.expectEqual(a.value.start, b.value.start);
            }
            var last: ?u32 = null;
            var top = sheet.topLevel();
            while (top.next()) |index| last = index;
            const rule = sheet.rules[last orelse return error.TestExpectedEqual];
            const is_whole = rule.kind == .style and rule.declarations.len() == 1 and
                std.mem.eql(u8, sheet.rangeText(rule.prelude), ".after");
            if (!is_whole) {
                std.debug.print("after {d} bytes: {s}\n", .{ len, source });
                return error.TestExpectedEqual;
            }
        }
    }
}
