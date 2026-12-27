//! The examples of Selectors Level 4 (`w3c/csswg-drafts`, commit
//! `5bed33621bd61e5bee7bc963a704d9e942a44358`, `selectors-4/Overview.bs`),
//! each matched against a window built from its fragment. zui has no HTML, so
//! it compares names and values exactly, as XML does, and an example that
//! relies on HTML's folding of case is written in the case of its fragment.

const std = @import("std");
const testing = std.testing;
const Outline = @import("Outline.zig");
const Line = Outline.Line;

fn expectOn(lines: []const Line, source: [:0]const u8, expected: []const []const u8) !void {
    var outline: Outline = try .init(testing.allocator, lines);
    defer outline.deinit(testing.allocator);
    try outline.expect(source, expected);
}

test "the combinators match as the examples of Selectors Level 4 say" {
    // §descendant-combinators, Overview.bs:4288: `h1 em` over
    // `<h1>This <span class="myclass">headline is <em>very</em> important</span></h1>`.
    try expectOn(&.{
        .{ .depth = 0, .tag = "h1", .name = "h1" },
        .{ .depth = 1, .text = "This " },
        .{ .depth = 1, .tag = "span", .classes = &.{"myclass"}, .name = "span" },
        .{ .depth = 2, .text = "headline is " },
        .{ .depth = 2, .tag = "em", .name = "em" },
        .{ .depth = 3, .text = "very" },
        .{ .depth = 2, .text = " important" },
    }, "h1 em {}", &.{"em"});

    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body", .name = "body" },
        .{ .depth = 1, .tag = "div", .name = "div" },
        .{ .depth = 2, .tag = "p", .name = "child" },
        .{ .depth = 3, .tag = "a", .attributes = &.{.{ "href", "#" }}, .name = "link" },
        .{ .depth = 2, .tag = "section", .name = "section" },
        .{ .depth = 3, .tag = "p", .name = "grandchild" },
        .{ .depth = 2, .tag = "span", .attributes = &.{.{ "href", "#" }}, .name = "loose" },
        .{ .depth = 2, .tag = "ol", .name = "ol" },
        .{ .depth = 3, .tag = "li", .name = "li" },
        .{ .depth = 4, .tag = "p", .name = "in-li" },
        .{ .depth = 1, .tag = "p", .name = "outside" },
        .{ .depth = 2, .tag = "a", .attributes = &.{.{ "href", "#" }}, .name = "far" },
    });
    defer outline.deinit(testing.allocator);
    // Overview.bs:4303: a `p` that is a grandchild or later descendant of
    // a `div`.
    try outline.expect("div * p {}", &.{ "grandchild", "in-li" });
    // Overview.bs:4314: an element with `href` inside a `p` inside a `div`.
    try outline.expect("div p *[href] {}", &.{"link"});
    // §child-combinators, Overview.bs:4335 and :4340.
    try outline.expect("body > p {}", &.{"outside"});
    try outline.expect("div ol>li p {}", &.{"in-li"});

    var siblings: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body" },
        .{ .depth = 1, .tag = "pre", .name = "pre-before" },
        .{ .depth = 1, .tag = "math", .name = "math" },
        .{ .depth = 1, .text = "between" },
        .{ .depth = 1, .tag = "p", .name = "after-math" },
        .{ .depth = 1, .tag = "p", .name = "later" },
        .{ .depth = 1, .tag = "h1", .classes = &.{"opener"}, .name = "opener" },
        .{ .depth = 1, .tag = "h2", .name = "after-opener" },
        .{ .depth = 1, .tag = "h1", .name = "plain" },
        .{ .depth = 1, .tag = "h2", .name = "after-plain" },
        .{ .depth = 1, .tag = "p", .name = "function" },
        .{ .depth = 1, .tag = "pre", .name = "pre-after" },
    });
    defer siblings.deinit(testing.allocator);
    // §adjacent-sibling-combinators, Overview.bs:4378 and :4384: the text
    // between `math` and `p` is passed over.
    try siblings.expect("math + p {}", &.{"after-math"});
    try siblings.expect("h1.opener + h2 {}", &.{"after-opener"});
    // §general-sibling-combinators, Overview.bs:4406.
    try siblings.expect("h1 ~ pre {}", &.{"pre-after"});
}

/// Twenty items with texts between some, and a list of rows some of which
/// are hidden or important.
const items = items: {
    var lines: [25]Line = undefined;
    lines[0] = .{ .depth = 0, .tag = "html" };
    lines[1] = .{ .depth = 1, .tag = "body" };
    var len = 2;
    for (1..21) |i| {
        if (i % 6 == 0) {
            lines[len] = .{ .depth = 2, .text = "between" };
            len += 1;
        }
        lines[len] = .{ .depth = 2, .tag = "li", .name = std.fmt.comptimePrint("{d}", .{i}) };
        len += 1;
    }
    break :items lines;
};

test "the child-indexed pseudo-classes match as the examples of Selectors Level 4 say" {
    var outline: Outline = try .init(testing.allocator, &items);
    defer outline.deinit(testing.allocator);
    // §the-nth-child-pseudo, Overview.bs:3937: the texts between the items
    // are not counted.
    try outline.expect(":nth-child(even) {}", &.{ "2", "4", "6", "8", "10", "12", "14", "16", "18", "20" });
    try outline.expect(":nth-child(10n-1) {}", &.{ "9", "19" });
    try outline.expect(":nth-child(10n+9) {}", &.{ "9", "19" });
    // §the-nth-last-child-pseudo, Overview.bs:4029.
    try outline.expect("li:nth-last-child(-n+2) {}", &.{ "19", "20" });
    try outline.expect("li:nth-last-child(odd) {}", &.{ "2", "4", "6", "8", "10", "12", "14", "16", "18", "20" });

    var list: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "ul" },
        .{ .depth = 1, .tag = "li", .name = "plain" },
        .{ .depth = 1, .tag = "li", .classes = &.{"important"}, .name = "a" },
        .{ .depth = 1, .tag = "li", .classes = &.{"important"}, .name = "b" },
        .{ .depth = 1, .tag = "li", .name = "plain2" },
        .{ .depth = 1, .tag = "li", .classes = &.{"important"}, .name = "c" },
        .{ .depth = 1, .tag = "li", .classes = &.{"important"}, .name = "d" },
    });
    defer list.deinit(testing.allocator);
    // Overview.bs:3955 and :3959: the first three important items, against
    // the important ones among the first three items.
    try list.expect(":nth-child(-n+3 of li.important) {}", &.{ "a", "b", "c" });
    try list.expect("li.important:nth-child(-n+3) {}", &.{ "a", "b" });

    var table: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "table" },
        .{ .depth = 1, .tag = "tr", .name = "1" },
        .{ .depth = 1, .tag = "tr", .name = "2" },
        .{ .depth = 1, .tag = "tr", .attributes = &.{.{ "hidden", "" }}, .name = "hidden" },
        .{ .depth = 1, .tag = "tr", .name = "3" },
        .{ .depth = 1, .tag = "tr", .name = "4" },
    });
    defer table.deinit(testing.allocator);
    // Overview.bs:3990: zebra stripes that pass over hidden rows.
    try table.expect("tr:nth-child(even of :not([hidden])) {}", &.{ "2", "4" });
    try table.expect("tr:nth-child(even) {}", &.{ "2", "3" });

    // §the-first-child-pseudo, Overview.bs:4055, over its two fragments.
    var first: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body" },
        .{ .depth = 1, .tag = "p", .name = "before-note" },
        .{ .depth = 1, .tag = "div", .classes = &.{"note"} },
        .{ .depth = 2, .text = " " },
        .{ .depth = 2, .tag = "p", .name = "first-in-note" },
        .{ .depth = 1, .tag = "div", .classes = &.{"note"} },
        .{ .depth = 2, .tag = "h2", .name = "heading" },
        .{ .depth = 2, .tag = "p", .name = "second-in-note" },
        .{ .depth = 1, .tag = "ol" },
        .{ .depth = 2, .tag = "li", .name = "only" },
        .{ .depth = 1, .tag = "a", .name = "last" },
    });
    defer first.deinit(testing.allocator);
    try first.expect("div > p:first-child {}", &.{"first-in-note"});
    // Overview.bs:4082: the same, since no `a` is the root.
    try first.expect("* > a:first-child {}", &.{});
    try first.expect("a:first-child {}", &.{});
    // §the-last-child-pseudo, Overview.bs:4101, and §the-only-child-pseudo.
    try first.expect("ol > li:last-child {}", &.{"only"});
    try first.expect("body > :last-child {}", &.{"last"});
    try first.expect(":only-child {}", &.{ "?", "first-in-note", "only" });
}

test "the typed child-indexed pseudo-classes match as the examples of Selectors Level 4 say" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body", .name = "body" },
        .{ .depth = 1, .tag = "h2", .name = "h2-1" },
        .{ .depth = 1, .tag = "img", .name = "img-1" },
        .{ .depth = 1, .tag = "p", .name = "p" },
        .{ .depth = 1, .tag = "h2", .name = "h2-2" },
        .{ .depth = 1, .tag = "img", .name = "img-2" },
        .{ .depth = 1, .tag = "h2", .name = "h2-3" },
        .{ .depth = 1, .tag = "img", .name = "img-3" },
        .{ .depth = 1, .tag = "h2", .name = "h2-4" },
    });
    defer outline.deinit(testing.allocator);
    // §the-nth-of-type-pseudo, Overview.bs:4144: floated images alternate.
    try outline.expect("img:nth-of-type(2n+1) {}", &.{ "img-1", "img-3" });
    try outline.expect("img:nth-of-type(2n) {}", &.{"img-2"});
    // Overview.bs:4153: `img:nth-of-type(2)` is `*:nth-child(2 of img)`.
    try outline.expect("img:nth-of-type(2) {}", &.{"img-2"});
    try outline.expect("*:nth-child(2 of img) {}", &.{"img-2"});
    // §the-nth-last-of-type-pseudo, Overview.bs:4177 and :4181.
    try outline.expect("body > h2:nth-of-type(n+2):nth-last-of-type(n+2) {}", &.{ "h2-2", "h2-3" });
    try outline.expect("body > h2:not(:first-of-type):not(:last-of-type) {}", &.{ "h2-2", "h2-3" });
    try outline.expect(":only-of-type {}", &.{ "body", "p" });

    // §the-first-of-type-pseudo, Overview.bs:4201: the first two `dt` and
    // not the third.
    try expectOn(&.{
        .{ .depth = 0, .tag = "dl" },
        .{ .depth = 1, .tag = "dt", .name = "gigogne" },
        .{ .depth = 1, .tag = "dd" },
        .{ .depth = 2, .tag = "dl" },
        .{ .depth = 3, .tag = "dt", .name = "fusee" },
        .{ .depth = 3, .tag = "dd" },
        .{ .depth = 3, .tag = "dt", .name = "table" },
        .{ .depth = 3, .tag = "dd" },
    }, "dl dt:first-of-type {}", &.{ "gigogne", "fusee" });

    // §the-last-of-type-pseudo, Overview.bs:4246.
    try expectOn(&.{
        .{ .depth = 0, .tag = "tr" },
        .{ .depth = 1, .tag = "td", .name = "1" },
        .{ .depth = 1, .tag = "td", .name = "2" },
        .{ .depth = 1, .tag = "th", .name = "head" },
    }, "tr > td:last-of-type {}", &.{"2"});
}

test ":root and :scope match as Selectors Level 4 says, and white space keeps an element from :empty as Level 3 says" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "html", .name = "html" },
        .{ .depth = 1, .tag = "p", .name = "bare" },
        .{ .depth = 1, .tag = "p", .name = "no-bytes" },
        .{ .depth = 2, .text = "" },
        .{ .depth = 1, .tag = "p", .name = "space" },
        .{ .depth = 2, .text = " " },
        .{ .depth = 1, .tag = "p", .name = "spaces" },
        .{ .depth = 2, .text = " \n\t" },
        .{ .depth = 1, .tag = "div", .name = "text" },
        .{ .depth = 2, .text = "text" },
        .{ .depth = 1, .tag = "div", .name = "element" },
        .{ .depth = 2, .tag = "p", .name = "inner" },
        .{ .depth = 1, .tag = "div", .name = "nbsp" },
        .{ .depth = 2, .text = "\u{a0}" },
        .{ .depth = 1, .tag = "div", .name = "slot", .is_slot = true },
        .{ .depth = 2, .tag = "p", .name = "mounted" },
    });
    defer outline.deinit(testing.allocator);
    // §the-root-pseudo, Overview.bs:3745, and §the-scope-pseudo,
    // Overview.bs:2917: with no scoping root, `:scope` is `:root`.
    try outline.expect(":root {}", &.{"html"});
    try outline.expect(":scope > div {}", &.{ "text", "element", "nbsp", "slot" });
    // selectors-3 §empty-pseudo: a `p` with nothing in it is empty, and one
    // with white space, or a `div` with text or an element, is not. A slot
    // holds the first element of its view.
    try outline.expect("p:empty {}", &.{ "bare", "no-bytes", "inner", "mounted" });
    try outline.expect("p:not(:empty) {}", &.{ "space", "spaces" });
    try outline.expect("div:empty {}", &.{});
}

test "attribute selectors match as the examples of Selectors Level 4 say" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body" },
        .{ .depth = 1, .tag = "h1", .attributes = &.{.{ "title", "" }}, .name = "titled" },
        .{ .depth = 1, .tag = "h1", .name = "untitled" },
        .{ .depth = 1, .tag = "span", .attributes = &.{.{ "class", "example" }}, .name = "example" },
        .{ .depth = 1, .tag = "span", .attributes = &.{ .{ "hello", "Cleveland" }, .{ "goodbye", "Columbus" } }, .name = "ohio" },
        .{ .depth = 1, .tag = "span", .attributes = &.{.{ "hello", "Cleveland" }}, .name = "half" },
        .{ .depth = 1, .tag = "a", .attributes = &.{ .{ "rel", "copyright copyleft copyeditor" }, .{ "hreflang", "fr" } }, .name = "rel" },
        .{ .depth = 1, .tag = "a", .attributes = &.{ .{ "href", "http://www.w3.org/" }, .{ "hreflang", "en" } }, .name = "w3c" },
        .{ .depth = 1, .tag = "a", .attributes = &.{ .{ "href", "page.html" }, .{ "hreflang", "en-US" } }, .name = "html" },
        .{ .depth = 1, .tag = "a", .attributes = &.{.{ "hreflang", "en-scouse" }}, .name = "scouse" },
        .{ .depth = 1, .tag = "a", .attributes = &.{.{ "hreflang", "english" }}, .name = "english" },
        .{ .depth = 1, .tag = "DIALOGUE", .attributes = &.{.{ "character", "romeo" }}, .name = "romeo" },
        .{ .depth = 1, .tag = "DIALOGUE", .attributes = &.{.{ "character", "juliet" }}, .name = "juliet" },
        .{ .depth = 1, .tag = "object", .attributes = &.{.{ "type", "image/png" }}, .name = "image" },
        .{ .depth = 1, .tag = "p", .attributes = &.{.{ "title", "oh hello there" }}, .name = "hello" },
        .{ .depth = 1, .tag = "frame", .attributes = &.{.{ "frame", "hsides" }}, .name = "lower" },
        .{ .depth = 1, .tag = "frame", .attributes = &.{.{ "frame", "HSIDES" }}, .name = "upper" },
        .{ .depth = 1, .tag = "frame", .attributes = &.{.{ "frame", "hSides" }}, .name = "mixed" },
        .{ .depth = 1, .tag = "ol", .attributes = &.{.{ "type", "a" }}, .name = "alpha" },
        .{ .depth = 1, .tag = "ol", .attributes = &.{.{ "type", "A" }}, .name = "ALPHA" },
        .{ .depth = 1, .tag = "i", .attributes = &.{.{ "color", "grün" }}, .name = "grün" },
    });
    defer outline.deinit(testing.allocator);
    // §attribute-representation, Overview.bs:2052 to :2090.
    try outline.expect("h1[title] {}", &.{"titled"});
    try outline.expect("span[class=\"example\"] {}", &.{"example"});
    try outline.expect("span[hello=\"Cleveland\"][goodbye=\"Columbus\"] {}", &.{"ohio"});
    try outline.expect("a[rel~=\"copyright\"] {}", &.{"rel"});
    try outline.expect("a[href=\"http://www.w3.org/\"] {}", &.{"w3c"});
    try outline.expect("a[hreflang=fr] {}", &.{"rel"});
    try outline.expect("a[hreflang|=\"en\"] {}", &.{ "w3c", "html", "scouse" });
    try outline.expect("DIALOGUE[character=romeo] {}", &.{"romeo"});
    try outline.expect("DIALOGUE[character=juliet] {}", &.{"juliet"});
    // §attribute-substrings, Overview.bs:2147 to :2153, and an empty
    // substring, which represents nothing.
    try outline.expect("object[type^=\"image/\"] {}", &.{"image"});
    try outline.expect("a[href$=\".html\"] {}", &.{"html"});
    try outline.expect("p[title*=\"hello\"] {}", &.{"hello"});
    try outline.expect("[title^=\"\"] {}", &.{});
    try outline.expect("[rel~=\"copyright copyleft\"] {}", &.{});
    // §attribute-case, Overview.bs:2190 to :2214: `i` folds ASCII only.
    try outline.expect("[frame=hsides i] {}", &.{ "lower", "upper", "mixed" });
    try outline.expect("[type=\"a\" s] {}", &.{"alpha"});
    try outline.expect("[type=\"A\" s] {}", &.{"ALPHA"});
    try outline.expect("[color=\"GRÜN\" i] {}", &.{});
    try outline.expect("[color=\"GRüN\" i] {}", &.{"grün"});
}

test "class and id selectors match as the examples of Selectors Level 4 say" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body" },
        .{ .depth = 1, .tag = "H1", .name = "not-green" },
        .{ .depth = 1, .tag = "H1", .classes = &.{"pastoral"}, .name = "very-green" },
        .{ .depth = 1, .tag = "p", .classes = &.{ "pastoral", "blue", "aqua", "marine" }, .name = "marine" },
        .{ .depth = 1, .tag = "p", .classes = &.{ "pastoral", "blue", "pastoral" }, .name = "blue" },
        .{ .depth = 1, .tag = "h1", .id = "chapter1", .name = "chapter1" },
        .{ .depth = 1, .tag = "h2", .id = "chapter1", .name = "h2-chapter1" },
        .{ .depth = 1, .tag = "div", .id = "z98y", .name = "z98y" },
    });
    defer outline.deinit(testing.allocator);
    // §class-html, Overview.bs:2398 to :2414.
    try outline.expect("*.pastoral {}", &.{ "very-green", "marine", "blue" });
    try outline.expect(".pastoral {}", &.{ "very-green", "marine", "blue" });
    try outline.expect("H1.pastoral {}", &.{"very-green"});
    try outline.expect("p.pastoral.marine {}", &.{"marine"});
    // §id-selectors, Overview.bs:2459 to :2468.
    try outline.expect("h1#chapter1 {}", &.{"chapter1"});
    try outline.expect("#chapter1 {}", &.{ "chapter1", "h2-chapter1" });
    try outline.expect("*#z98y {}", &.{"z98y"});
}

test "logical combinations and :has() match as the examples of Selectors Level 4 say" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body", .name = "body" },
        .{ .depth = 1, .tag = "ol", .name = "ol" },
        .{ .depth = 2, .tag = "li", .attributes = &.{.{ "hidden", "" }}, .name = "hidden-in-ol" },
        .{ .depth = 1, .tag = "div", .classes = &.{"list"}, .name = "list" },
        .{ .depth = 2, .tag = "span", .attributes = &.{.{ "hidden", "" }}, .name = "hidden-in-list" },
        .{ .depth = 2, .tag = "div", .name = "deep" },
        .{ .depth = 3, .tag = "b", .attributes = &.{.{ "hidden", "" }}, .name = "hidden-deep" },
        .{ .depth = 1, .tag = "button", .attributes = &.{.{ "disabled", "" }}, .name = "disabled" },
        .{ .depth = 1, .tag = "button", .name = "button" },
        .{ .depth = 1, .tag = "FOO", .name = "foo" },
        .{ .depth = 1, .tag = "a", .name = "a-img" },
        .{ .depth = 2, .tag = "img", .name = "img" },
        .{ .depth = 1, .tag = "a", .name = "a-span" },
        .{ .depth = 2, .tag = "span", .name = "span" },
        .{ .depth = 3, .tag = "img", .name = "deep-img" },
        .{ .depth = 1, .tag = "dl", .name = "dl" },
        .{ .depth = 2, .tag = "dt", .name = "dt-1" },
        .{ .depth = 2, .tag = "dt", .name = "dt-2" },
        .{ .depth = 2, .tag = "dd", .name = "dd" },
        .{ .depth = 1, .tag = "section", .name = "with-heading" },
        .{ .depth = 2, .tag = "h2", .name = "h2" },
        .{ .depth = 1, .tag = "section", .name = "without" },
        .{ .depth = 2, .tag = "p", .name = "p" },
        .{ .depth = 1, .tag = "section", .name = "empty-section" },
        .{ .depth = 1, .tag = "nav", .name = "nav" },
        .{ .depth = 2, .tag = "a", .name = "a-nav" },
    });
    defer outline.deinit(testing.allocator);
    // §matches, Overview.bs:1505.
    try outline.expect(":is(ul, ol, .list) > [hidden] {}", &.{ "hidden-in-ol", "hidden-in-list" });
    // §negation, Overview.bs:1583 to :1590. The example writes
    // `[DISABLED]`, which HTML folds and zui does not.
    try outline.expect("button:not([disabled]) {}", &.{"button"});
    try outline.expect("*:not(FOO) {}", &.{ "body", "ol", "hidden-in-ol", "list", "hidden-in-list", "deep", "hidden-deep", "disabled", "button", "a-img", "img", "a-span", "span", "deep-img", "dl", "dt-1", "dt-2", "dd", "with-heading", "h2", "without", "p", "empty-section", "nav", "a-nav" });
    // §zero-matches, Overview.bs:1650: `:hover` matches nothing yet, so
    // every `a` is not hovered.
    try outline.expect("a:where(:not(:hover)) {}", &.{ "a-img", "a-span", "a-nav" });
    try outline.expect("nav a {}", &.{"a-nav"});
    // §relational, Overview.bs:1710 to :1726.
    try outline.expect("a:has(> img) {}", &.{"a-img"});
    try outline.expect("dt:has(+ dt) {}", &.{"dt-1"});
    try outline.expect("section:not(:has(h1, h2, h3, h4, h5, h6)) {}", &.{ "without", "empty-section" });
    try outline.expect("section:has(:not(h1, h2, h3, h4, h5, h6)) {}", &.{"without"});
    try outline.expect("a:has(img) {}", &.{ "a-img", "a-span" });
    try outline.expect("dt:has(~ dd) {}", &.{ "dt-1", "dt-2" });
    try outline.expect("ol:has(~ .list > span) {}", &.{"ol"});
}

test "declared states match as the input pseudo-classes of Selectors Level 4 say" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "form", .name = "form" },
        .{ .depth = 1, .tag = "button", .states = .init(.{ .disabled = true }), .name = "disabled" },
        .{ .depth = 1, .tag = "input", .states = .init(.{ .checked = true, .invalid = true }), .name = "checked" },
        .{ .depth = 1, .tag = "details", .states = .init(.{ .open = true }), .name = "open" },
        .{ .depth = 1, .tag = "input", .states = .init(.{ .read_only = true, .placeholder_shown = true }), .name = "read-only" },
    });
    defer outline.deinit(testing.allocator);
    // §enableddisabled, Overview.bs:3451, §checked, §open-state,
    // §rw-pseudos, §placeholder and §validity-pseudos. zui knows no element
    // that lacks a state, so the negative of each matches every element
    // that does not declare it.
    try outline.expect(":disabled {}", &.{"disabled"});
    try outline.expect("button:enabled, input:enabled {}", &.{ "checked", "read-only" });
    try outline.expect(":checked {}", &.{"checked"});
    try outline.expect(":open {}", &.{"open"});
    try outline.expect("details:closed, button:closed {}", &.{"disabled"});
    try outline.expect(":read-only {}", &.{"read-only"});
    try outline.expect("input:read-write {}", &.{"checked"});
    try outline.expect(":placeholder-shown {}", &.{"read-only"});
    try outline.expect(":invalid {}", &.{"checked"});
    try outline.expect("input:valid {}", &.{"read-only"});
    // §the-defined-pseudo, Overview.bs:1961: built-in elements are
    // defined.
    try outline.expect("input:defined {}", &.{ "checked", "read-only" });
}

test "pseudo-classes the tree cannot answer, pseudo-elements, namespaces and columns match nothing, and user actions with no input" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "table", .attributes = &.{.{ "lang", "en" }} },
        .{ .depth = 1, .tag = "col", .name = "col" },
        .{ .depth = 1, .tag = "td", .name = "td" },
    });
    defer outline.deinit(testing.allocator);
    // No pointer and no key reached the window, so no element is hovered,
    // active or focused.
    const never = [_][:0]const u8{
        ":hover {}",                                                 ":active {}",                                                    ":focus {}",         ":focus-visible {}",         ":focus-within {}",
        ":lang(fr) {}",                                              ":dir(rtl) {}",                                                  ":link {}",          ":visited {}",               ":any-link {}",
        ":target {}",                                                ":modal {}",                                                     ":playing {}",       ":required {}",              ":nth-col(1) {}",
        ":host {}",                                                  ":state(on) {}",                                                 ":-moz-any {}",      "td::before {}",             "td::part(x) {}",
        "@namespace svg url(http://www.w3.org/2000/svg); svg|td {}", "@namespace svg url(http://www.w3.org/2000/svg); [svg|lang] {}", "col || td {}",      "td:indeterminate {}",       ":local-link {}",
        ":user-invalid {}",                                          ":popover-open {}",                                              ":target-within {}", "@namespace url(a); |td {}", "@namespace url(a); @namespace b url(b); b|td {}",
    };
    for (never) |source| try outline.expect(source, &.{});
    try outline.expect("*|td, |td {}", &.{"td"});
    // selectors-4 §type-nmsp: every element is in the default namespace,
    // which a prefix names when it stands for the same name.
    try outline.expect("@namespace url(x); @namespace x url(\"x\"); :is(x|td, *|col) {}", &.{ "col", "td" });
    try outline.expect("@namespace url(a); :is([*|lang], [|lang]) {}", &.{"?"});
    try outline.expect(":optional:dir(ltr):lang(en) {}", &.{ "?", "col", "td" });
    try outline.expect(":not(:hover) > td {}", &.{"td"});
}

test "a prefix, a default namespace and *| pick elements and attributes by namespace (css-namespaces-3 §css-qnames)" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "p", .name = "program", .attributes = &.{.{ "n", "1" }} },
        .{ .depth = 1, .tag = "p", .name = "a", .namespace = "a", .classes = &.{"c"} },
        .{ .depth = 1, .tag = "q", .name = "aq", .namespace = "a", .namespaced_attributes = &.{.{ "b", "n", "1" }} },
        .{ .depth = 1, .tag = "p", .name = "b", .namespace = "b", .classes = &.{"c"} },
        .{ .depth = 1, .tag = "p", .name = "none", .namespace = "", .attributes = &.{.{ "n", "2" }} },
    });
    defer outline.deinit(testing.allocator);
    // With no default, a type selector names every namespace, and an element
    // that declares none is in the default one.
    try outline.expect("p {}", &.{ "program", "a", "b", "none" });
    try outline.expect("|p {}", &.{ "program", "none" });
    try outline.expect("@namespace url(a); p {}", &.{ "program", "a" });
    try outline.expect("@namespace url(a); *|p {}", &.{ "program", "a", "b", "none" });
    try outline.expect("@namespace url(a); |p {}", &.{"none"});
    // The default reaches a compound with no type selector.
    try outline.expect("@namespace url(a); .c {}", &.{"a"});
    try outline.expect("@namespace \"b\"; .c {}", &.{"b"});
    try outline.expect("@namespace b url(b); b|p {}", &.{"b"});
    try outline.expect("@namespace b url(b); b|* {}", &.{"b"});
    // A name is compared exactly, a prefix that is not declared makes the
    // selector invalid, and the last of two rules for one prefix holds.
    try outline.expect("@namespace b url(B); b|p {}", &.{});
    try testing.expectError(error.ParseCss, outline.expect("@namespace b url(b); B|p {}", &.{}));
    try outline.expect("@namespace x url(a); @namespace x url(b); x|p {}", &.{"b"});
    // The default is not for attributes (§prefixes).
    try outline.expect("@namespace url(b); *|*[n] {}", &.{ "program", "none" });
    try outline.expect("@namespace b url(b); [b|n] {}", &.{"aq"});
    try outline.expect("[*|n=\"1\"] {}", &.{ "program", "aq" });
    // One inside :is() or :not() takes the default only where it names a
    // type (selectors-4 §type-nmsp).
    try outline.expect("@namespace url(a); *|*:is(.c) {}", &.{ "a", "b" });
    try outline.expect("@namespace url(a); *|*:not(*) {}", &.{ "b", "none" });
}

test "elements of one name in two namespaces are of two types (selectors-4 §typed-child-index)" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "div", .name = "div" },
        .{ .depth = 1, .tag = "p", .name = "a-1", .namespace = "a" },
        .{ .depth = 1, .tag = "p", .name = "b", .namespace = "b" },
        .{ .depth = 1, .tag = "p", .name = "a-2", .namespace = "a", .classes = &.{"c"} },
        .{ .depth = 1, .tag = "p", .name = "none", .namespace = "" },
    });
    defer outline.deinit(testing.allocator);
    try outline.expect("p:first-of-type {}", &.{ "a-1", "b", "none" });
    try outline.expect("p:nth-of-type(2) {}", &.{"a-2"});
    try outline.expect("p:last-of-type {}", &.{ "b", "a-2", "none" });
    try outline.expect("p:only-of-type {}", &.{ "b", "none" });
}

test "each sheet inside a window's text has the namespaces of its own rules (css-namespaces-3 §scope)" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "p", .name = "a", .namespace = "a" },
        .{ .depth = 1, .tag = "p", .name = "b", .namespace = "b" },
    });
    defer outline.deinit(testing.allocator);
    try outline.expect("@-zui-sheet { @namespace url(a); } @-zui-sheet { @namespace url(b); p {} }", &.{"b"});
    try outline.expect("@-zui-sheet { @namespace url(a); } p {}", &.{ "a", "b" });
}

test ":lang() and :dir() read the language and the direction an element takes from the elements around it" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .name = "root" },
        .{ .depth = 1, .attributes = &.{.{ "lang", "de-Latn-CH" }}, .name = "swiss" },
        .{ .depth = 2, .name = "inside-swiss" },
        .{ .depth = 2, .attributes = &.{.{ "lang", "fr" }}, .name = "french" },
        .{ .depth = 1, .attributes = &.{.{ "lang", "" }}, .name = "unknown" },
        .{ .depth = 1, .attributes = &.{.{ "dir", "rtl" }}, .name = "rtl" },
        .{ .depth = 2, .name = "inside-rtl" },
        .{ .depth = 2, .attributes = &.{.{ "dir", "ltr" }}, .name = "back" },
        .{ .depth = 2, .attributes = &.{.{ "dir", "auto" }}, .name = "auto-latin" },
        .{ .depth = 3, .text = "123 abc" },
        .{ .depth = 1, .attributes = &.{.{ "dir", "auto" }}, .name = "auto-hebrew" },
        .{ .depth = 2, .text = "1 \u{5e9}\u{5dc}\u{5d5}\u{5dd}" },
        .{ .depth = 1, .attributes = &.{.{ "dir", "sideways" }}, .name = "bad-dir" },
    });
    defer outline.deinit(testing.allocator);
    // selectors-4 §the-lang-pseudo: extended filtering, with an implicit
    // wildcard after the first subtag, and the inherited language.
    try outline.expect(":lang(de) {}", &.{ "swiss", "inside-swiss" });
    try outline.expect(":lang(de-CH) {}", &.{ "swiss", "inside-swiss" });
    try outline.expect(":lang(\\*-CH) {}", &.{ "swiss", "inside-swiss" });
    try outline.expect(":lang(\"*-Latn\") {}", &.{ "swiss", "inside-swiss" });
    try outline.expect(":lang(fr, en) {}", &.{"french"});
    try outline.expect(":lang(\"\") {}", &.{"unknown"});
    try outline.expect(":not(:lang(de)) {}", &.{ "root", "french", "unknown", "rtl", "inside-rtl", "back", "auto-latin", "auto-hebrew", "bad-dir" });
    // selectors-4 §the-dir-pseudo, with HTML's `dir`: inherited, `auto`
    // from the first strong character, and a value it does not know read
    // as none.
    try outline.expect(":dir(rtl) {}", &.{ "rtl", "inside-rtl", "auto-hebrew" });
    try outline.expect(":dir(ltr) {}", &.{ "root", "swiss", "inside-swiss", "french", "unknown", "back", "auto-latin", "bad-dir" });
    try outline.expect(":dir(up) {}", &.{});
}

test "the declared states answer the input, display and location pseudo-classes" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .name = "form" },
        .{ .depth = 1, .states = .init(.{ .required = true, .blank = true, .invalid = true }), .name = "untouched" },
        .{ .depth = 1, .states = .init(.{ .required = true, .invalid = true, .interacted = true }), .name = "left-empty" },
        .{ .depth = 1, .states = .init(.{ .interacted = true }), .name = "filled" },
        .{ .depth = 1, .states = .init(.{ .indeterminate = true, .default = true }), .name = "mixed" },
        .{ .depth = 1, .states = .initOne(.out_of_range), .name = "too-big" },
        .{ .depth = 1, .states = .initOne(.in_range), .name = "fits" },
        .{ .depth = 1, .states = .initOne(.link), .name = "link" },
        .{ .depth = 1, .states = .initOne(.visited), .name = "visited" },
        .{ .depth = 1, .name = "section" },
        .{ .depth = 2, .states = .initOne(.target), .name = "target" },
        .{ .depth = 1, .states = .init(.{ .modal = true, .popover_open = true }), .name = "dialog" },
        .{ .depth = 1, .classes = &.{"switch"}, .name = "plain-switch" },
    });
    defer outline.deinit(testing.allocator);
    try outline.expect(":required {}", &.{ "untouched", "left-empty" });
    try outline.expect(":optional:not(:root) {}", &.{ "filled", "mixed", "too-big", "fits", "link", "visited", "section", "target", "dialog", "plain-switch" });
    try outline.expect(":invalid {}", &.{ "untouched", "left-empty" });
    // HTML §selector-user-invalid: only once the user has interacted.
    try outline.expect(":user-invalid {}", &.{"left-empty"});
    try outline.expect(":user-valid {}", &.{"filled"});
    try outline.expect(":blank {}", &.{"untouched"});
    try outline.expect(":indeterminate:default {}", &.{"mixed"});
    try outline.expect(":in-range {}", &.{"fits"});
    try outline.expect(":out-of-range {}", &.{"too-big"});
    try outline.expect(":link {}", &.{"link"});
    try outline.expect(":visited {}", &.{"visited"});
    try outline.expect(":any-link {}", &.{ "link", "visited" });
    // selectors-4 §relational says nothing of links. In a browser each is one
    // not visited there.
    try outline.expect(":has(+ :link) {}", &.{ "fits", "link" });
    try outline.expect(":has(+ :visited) {}", &.{});
    try outline.expect(":has(+ :link:not(:visited)) {}", &.{ "fits", "link" });
    try outline.expect(":target {}", &.{"target"});
    try outline.expect(":target-within {}", &.{ "form", "section", "target" });
    try outline.expect(":modal:popover-open {}", &.{"dialog"});
}

test ":state() matches a custom state, which no class selector names" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .name = "root" },
        .{ .depth = 1, .classes = &.{"loading"}, .name = "class" },
        .{ .depth = 1, .custom_states = &.{"loading"}, .name = "state" },
        .{ .depth = 2, .name = "inside" },
    });
    defer outline.deinit(testing.allocator);
    try outline.expect(":state(loading) {}", &.{"state"});
    try outline.expect(".loading {}", &.{"class"});
    try outline.expect(":state(loading) > * {}", &.{"inside"});
    try outline.expect(":state(done) {}", &.{});
}

test "a nested rule matches through the rule around it, as CSS Nesting reads it" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .tag = "body", .name = "body" },
        .{ .depth = 1, .classes = &.{"card"}, .name = "card" },
        .{ .depth = 2, .classes = &.{"title"}, .name = "child-title" },
        .{ .depth = 2, .tag = "div", .name = "div" },
        .{ .depth = 3, .classes = &.{"title"}, .name = "deep-title" },
        .{ .depth = 1, .classes = &.{ "card", "raised" }, .name = "raised" },
        .{ .depth = 1, .classes = &.{"list"}, .name = "list" },
        .{ .depth = 2, .classes = &.{"card"}, .name = "listed-card" },
        .{ .depth = 1, .classes = &.{"title"}, .name = "loose-title" },
    });
    defer outline.deinit(testing.allocator);
    try outline.expect(".card { & > .title {} }", &.{"child-title"});
    try outline.expect(".card { > .title {} }", &.{"child-title"});
    try outline.expect(".card { .title {} }", &.{ "child-title", "deep-title" });
    try outline.expect(".card { &.raised {} }", &.{"raised"});
    try outline.expect(".card { .list & {} }", &.{"listed-card"});
    try outline.expect(".card { + .card {} }", &.{"raised"});
    try outline.expect(".card, .list { @media (width > 1px) { & > .card {} } }", &.{"listed-card"});
    try outline.expect(".card { .x, & .title { } }", &.{ "child-title", "deep-title" });
    // An `&` in what a forgiving list drops still says where the rule
    // around it goes (CSS Nesting §syntax).
    try outline.expect(".card { :is(.list, !&) {} }", &.{"list"});
    try outline.expect(".card { :is(.list, :unknown(div, &)) {} }", &.{"list"});
    try outline.expect(".card { :is(.title, !) {} }", &.{ "child-title", "deep-title" });
    // `:has()` does not nest (selectors-4 §relational), and `&` brings one
    // into another only as what never matches.
    try outline.expect("div:has(.title) { :has(> &) {} }", &.{});
    try outline.expect("div:has(.title), .card { :has(> &) {} }", &.{ "body", "list" });
    try outline.expect("div:not(:has(.card)) { :has(> &) {} }", &.{"card"});
    try outline.expect("div:has(.title) { .card > & {} }", &.{"div"});
    // At the top, `&` is `:scope`.
    try outline.expect("& > .title {}", &.{"loose-title"});
    try outline.expect("& > * > .title {}", &.{"child-title"});
}

test "combinators and :has() reach across views through their slots" {
    var outline: Outline = try .init(testing.allocator, &.{
        .{ .depth = 0, .classes = &.{"app"}, .name = "app" },
        .{ .depth = 1, .classes = &.{"dark"}, .name = "panel" },
        .{ .depth = 2, .tag = "slot", .classes = &.{"pane"}, .is_slot = true, .name = "slot" },
        .{ .depth = 3, .classes = &.{"first"}, .name = "first" },
        .{ .depth = 4, .tag = "label", .name = "label" },
        .{ .depth = 4, .tag = "slot", .is_slot = true, .name = "inner-slot" },
        .{ .depth = 5, .tag = "label", .name = "inner-label" },
        .{ .depth = 2, .tag = "label", .name = "after-slot" },
    });
    defer outline.deinit(testing.allocator);
    try outline.expect(".dark label {}", &.{ "label", "inner-label", "after-slot" });
    try outline.expect(".app > .dark > .pane > .first > label {}", &.{"label"});
    try outline.expect("slot > label {}", &.{"inner-label"});
    try outline.expect(".first:first-child:last-child:only-child {}", &.{"first"});
    try outline.expect(".pane + label {}", &.{"after-slot"});
    try outline.expect(":has(> .first) {}", &.{"slot"});
    try outline.expect(".dark:has(slot label) {}", &.{"panel"});
    try outline.expect(":root {}", &.{"app"});
    try outline.expect("label:only-of-type {}", &.{ "label", "inner-label", "after-slot" });
}

const Input = @import("Input.zig");

test "the user action pseudo-classes match what the pointer and the keyboard do" {
    const gpa = testing.allocator;
    var outline: Outline = try .init(gpa, &.{
        .{ .depth = 0, .tag = "form", .name = "form" },
        .{ .depth = 1, .classes = &.{"row"}, .name = "row" },
        .{ .depth = 2, .tag = "button", .name = "button" },
        .{ .depth = 2, .tag = "label", .name = "label" },
        .{ .depth = 1, .tag = "input", .name = "input" },
    });
    defer outline.deinit(gpa);
    const form = outline.find("form");
    const row = outline.find("row");
    const button = outline.find("button");
    // §useraction-pseudos, Overview.bs:2949: the pointer is on the button,
    // which the left button holds down, so it and every element around it
    // are hovered and active. The input has the focus, which Tab gave it.
    var input: Input = .{};
    defer input.deinit(gpa);
    try input.hovered.appendSlice(gpa, &.{ button, row, form });
    try input.active.appendSlice(gpa, &.{ button, row, form });
    try input.focused.appendSlice(gpa, &.{ outline.find("input"), form });
    input.is_focus_visible = true;
    try outline.expectInput(":hover {}", &input, &.{ "form", "row", "button" });
    try outline.expectInput("button:active {}", &input, &.{"button"});
    try outline.expectInput(".row:hover > label {}", &input, &.{"label"});
    try outline.expectInput(":focus {}", &input, &.{"input"});
    try outline.expectInput(":focus-visible {}", &input, &.{"input"});
    try outline.expectInput(":focus-within {}", &input, &.{ "form", "input" });
    try outline.expectInput(":not(:hover) {}", &input, &.{ "label", "input" });
    try outline.expectInput("form:focus-within :hover:not(:focus) {}", &input, &.{ "row", "button" });
    // A focus that a click gave an element that is no field shows no ring.
    input.is_focus_visible = false;
    try outline.expectInput(":focus-visible {}", &input, &.{});
}

test "a change of the language, the direction or the validity reaches what reads it" {
    const Sheet = @import("../Sheet.zig");
    const Index = @import("Index.zig");
    const Sets = @import("../invalidate/Sets.zig");
    const Tape = @import("../../Tape.zig");
    const gpa = testing.allocator;
    var sheet = try Sheet.parse(gpa, ".a:lang(fr) { } .b:dir(rtl) { } .c:user-invalid { } .d:target-within { }", null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    var sets: Sets = try .init(gpa, &index);
    defer sets.deinit(gpa);
    const lang = sets.get(.{ .kind = .attribute, .atom = @backingInt(Tape.Attribute.Name.fromName("lang")) }).?;
    try testing.expect(lang.is_self);
    try testing.expectEqual(1, lang.descendants.keys.len());
    const dir = sets.get(.{ .kind = .attribute, .atom = @backingInt(Tape.Attribute.Name.fromName("dir")) }).?;
    try testing.expect(dir.is_self);
    try testing.expectEqual(1, dir.descendants.keys.len());
    try testing.expect(sets.get(.declaredState(.interacted)).?.is_self);
    try testing.expect(sets.get(.declaredState(.invalid)).?.is_self);
    try testing.expectEqual(1, sets.get(.declaredState(.target)).?.everywhere.keys.len());
}
