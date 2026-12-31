//! Which values a property takes and what they compute to, where the checks
//! of values of web-platform-tests found zui apart from the browsers. Each
//! example is a window styled by a sheet.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const examples = @import("examples.zig");
const Color = geometry.Color;
const Element = examples.Element;
const classes = examples.classes;
const grid = @import("../../layout/grid.zig");
const computed = examples.computed;
const open = examples.open;
const textColor = examples.textColor;
const Rules = @import("Rules.zig");
const Sheet = @import("../Sheet.zig");
const Style = @import("Style.zig");
const style = @import("../../style.zig");
const text = @import("../../text.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Harness = @import("../../testing/Harness.zig");

/// Whether `@supports` takes `declaration`.
fn isSupported(declaration: []const u8) !bool {
    const gpa = testing.allocator;
    const source = try std.mem.concatWithSentinel(gpa, u8, &.{ "@supports (", declaration, ") { a { top: 0 } }" }, 0);
    defer gpa.free(source);
    var sheet: Sheet = try .parseRecovering(gpa, source);
    defer sheet.deinit(gpa);
    return Rules.Supports.decide(gpa, &sheet, 0);
}

fn expectTaken(declarations: []const []const u8) !void {
    for (declarations) |declaration| {
        errdefer std.debug.print("refused: {s}\n", .{declaration});
        try testing.expect(try isSupported(declaration));
    }
}

fn expectRefused(declarations: []const []const u8) !void {
    for (declarations) |declaration| {
        errdefer std.debug.print("taken: {s}\n", .{declaration});
        try testing.expect(!try isSupported(declaration));
    }
}

/// Expects the elements of `window` named `a` and `b` to compute to the same and
/// to hand down the same.
fn expectAlike(window: *const TestWindow) !void {
    const a = computed(window, .named("a"));
    const b = computed(window, .named("b"));
    for (std.enums.values(Style.Property)) |property| {
        errdefer std.debug.print("in {t}\n", .{property});
        try testing.expect(Style.eqlProperty(&a, &b, property));
    }
    const from_a = examples.inherited(window, .named("a"));
    var from_b = examples.inherited(window, .named("b"));
    const spacing = window.core.groups.spacingOf(from_a.spacing);
    var other = window.core.groups.spacingOf(from_b.spacing);
    // Each is the element that trims its own text box.
    other.text_box.start_owner = spacing.text_box.start_owner;
    other.text_box.end_owner = spacing.text_box.end_owner;
    try testing.expectEqualDeep(spacing, other);
    from_b.spacing = from_a.spacing;
    try testing.expectEqualDeep(from_a, from_b);
}

/// Expects the two declarations of each pair to compute to the same.
fn expectSame(pairs: []const [2][]const u8) !void {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) } },
    } };
    for (pairs) |pair| {
        errdefer std.debug.print("apart: {s} and {s}\n", .{ pair[0], pair[1] });
        const source = try testing.allocator.print(".a {{ {s} }} .b {{ {s} }}", .{ pair[0], pair[1] });
        defer testing.allocator.free(source);
        var window = try open(&root, source);
        defer window.deinit();
        try expectAlike(&window);
    }
}

/// The layers of the background that the element named `id` draws.
fn layersOf(window: *const TestWindow, id: Tape.Id) []const style.Background {
    const tape = &window.core.views.items(.tape)[0];
    return tape.decors.items[tape.decorOf(examples.find(window, id)).?].effect.backgrounds;
}

test "@supports takes a declaration that another part of zui than the cascade reads (css-conditional-3 §support-definition)" {
    const holds = [_][]const u8{
        "(transition: opacity 1s ease-in)",   "(transition-property: --a)",   "(animation: var(--a))",     "(animation-duration: 2s)",
        "(interpolate-size: allow-keywords)", "(content: \"a\" / \"b\")",     "(quotes: none)",            "(counter-reset: a 1)",
        "(list-style-type: square)",          "(color-scheme: only dark)",    "(caret-color: red)",        "(accent-color: auto)",
        "(user-select: none)",                "(hyphenate-character: \"-\")", "(view-transition-name: a)", "(quotes: inherit)",
    };
    const fails = [_][]const u8{
        "(transition: opacity 1s 1s 1s)", "(transition-property: 1px)", "(animation-duration: -1s)", "(interpolate-size: all)",
        "(content: 1px)",                 "(quotes: \"a\")",            "(counter-reset: 1)",        "(list-style-type: 1px)",
        "(color-scheme: 1)",              "(caret-color: 1px)",         "(user-select: 1px)",        "(hyphenate-character: 1px)",
        "(fill: red)",                    "(fill: inherit)",
    };
    @setEvalBranchQuota(10_000);
    inline for (holds ++ fails, 0..) |condition, i| {
        const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) }, .text = "a" }} };
        var window = try open(&root, "@supports " ++ condition ++ " { .a { color: #008000 } }");
        defer window.deinit();
        errdefer std.debug.print("wrong truth: {s}\n", .{condition});
        try testing.expectEqual(i < holds.len, std.meta.eql(Color.rgb(0x008000), textColor(&window, .named("a"))));
    }
}

test "a value that waits for the element is none where no element could compute it" {
    try expectTaken(&.{ "border-radius: 1em / 2em", "width: calc(sibling-index() * 1px)", "font: larger serif", "font-family: Menu", "font-weight: bolder", "outline: 1px solid", "filter: drop-shadow(1px 1px)", "color: light-dark(red, blue)" });
    try expectRefused(&.{ "border-radius: 1em /", "width: 1em 2em", "padding: 1em 1em 1em 1em 1em", "color: currentcolor currentcolor", "margin: 1em 1", "width: calc(sibling-index())" });
}

test "a var() and an attr() have an argument, which one block may hold (css-values-5 §component-function-commas)" {
    try expectTaken(&.{ "width: var(--a)", "width: var( --a , )", "width: var(--a, {})", "width: var(--a ())", "width: var({--a, --b})", "width: attr(a px, 1px)", "content: attr(a)", "content: attr(a type(<length>)) \"b\"" });
    try expectRefused(&.{ "width: var()", "width: var({})", "width: var(, 1px)", "width: var(--a {--b})", "width: var({--a} --b)", "width: var(--a, {1px}, 2px)", "width: calc(1px + var())", "content: attr()", "content: \"a\" attr(, \"b\")" });
    try expectSame(&.{
        .{ "width: var({--none}, 7px)", "width: 7px" },
        .{ "width: var(--none ( ), { 7px } )", "width: 7px" },
        .{ "width: attr(none px, {7px})", "width: 7px" },
        .{ "font-family: var(--none, {a, serif})", "font-family: a, serif" },
        .{ "width: var( { --none } , {{ 7px }})", "width: 1px; width: var(--none)" },
        // A custom property whose value is none keeps the one before.
        .{ "--b: 7px; --b: var(--none, 1px {2px}); width: var(--b)", "width: 7px" },
        .{ "--b: 7px; --b: var(); width: var(--b)", "width: 7px" },
        .{ "--b: 7px; --b: var({--none} --none, 1px); width: var(--b)", "width: 7px" },
        .{ "--b: var({--none}, {7px}); width: var(--b)", "width: 7px" },
    });
}

test "an env() is 0px for an inset of the safe area, and otherwise its fallback (css-env-1 §env-function)" {
    try expectTaken(&.{ "width: env(a)", "width: env(safe-area-inset-top,)", "width: env(a ())", "width: env(a -1, green)", "width: env(10px)", "width: env(env(a))", "width: env(a, {})", "width: calc(1px + env(a, 1px))", "transition: env(a)", "content: env(a)" });
    try expectRefused(&.{ "width: env()", "width: env({})", "width: env({}, 1px)", "width: env(, 1px)", "width: env(a {b})", "width: env({a} b)", "width: env(a {0})", "width: env(a {b}, 1px)", "color: env(a, {red} blue)", "content: env()" });
    try expectSame(&.{
        .{ "padding: 4px; padding: env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)", "padding: 0" },
        .{ "margin-left: calc(100px + env(safe-area-inset-left, 50px))", "margin-left: 100px" },
        .{ "margin-left: calc(100px + ENV( safe-area-inset-left 0 , 50px ))", "margin-left: 150px" },
        .{ "margin-left: 4px; margin-left: calc(100px + env(safe-area-inset-left 0))", "margin-left: 0" },
        .{ "padding: max(12px, env(safe-area-inset-bottom))", "padding: 12px" },
        .{ "margin: env(none, 1px 2px)", "margin: 1px 2px" },
        .{ "color: red; color: env(none)", "color: inherit" },
        .{ "--w: env(safe-area-inset-top); width: calc(var(--w) + 7px)", "width: 7px" },
        .{ "--w: env(none); width: var(--w, 7px)", "width: 7px" },
        .{ "--w: env(var(--name)); --name: safe-area-inset-top; width: calc(1px - var(--w))", "width: 1px" },
        .{ "width: attr(none px, env(none, 7px))", "width: 7px" },
        .{ "width: env(none, attr(none px, 7px))", "width: 7px" },
        .{ "font-family: env(none, {a, serif})", "font-family: a, serif" },
        .{ "width: 7px; width: env(none, revert-rule)", "width: auto" },
        .{ "width: if(style(--none): 8px; else: env(none, 7px))", "width: 7px" },
    });
    const root: Element = .{ .children = &.{.{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } }} };
    var window = try open(&root, "@keyframes grow { from { width: env(none, 20px) } to { width: calc(60px + env(safe-area-inset-top)) } } .a { animation: grow 4s linear -1s paused }");
    defer window.deinit();
    try testing.expectEqual(style.Sizing{ .fixed = 30 }, computed(&window, .named("a")).width);
}

test "the alternative text of content holds text (css-content-3 §alt)" {
    try expectTaken(&.{ "content: open-quote / \"a\"", "content: url(a.png) / \"a\" attr(b) counter(c)" });
    try expectRefused(&.{ "content: \"a\" /", "content: \"a\" / open-quote", "content: \"a\" / \"b\" no-close-quote", "content: \"a\" / url(a.png)", "content: / \"a\"" });
}

test "a list of transitions or of animations holds no word that CSS keeps, and none alone (css-transitions-1 §transition-property-property)" {
    try expectTaken(&.{ "transition-property: none", "transition-property: --a, opacity", "transition: none 1s", "transition-duration: inherit", "animation-name: none, a" });
    try expectRefused(&.{
        "transition-property: none, opacity", "transition-property: opacity, none", "transition-property: initial, opacity",    "transition-property: opacity, default",
        "transition: initial 1s",             "transition: none, opacity 1s",       "transition: opacity 1s, none",             "transition-duration: initial, 1s",
        "animation-name: revert, a",          "animation-delay: inherit, 1s",       "animation-timing-function: initial, ease",
    });
}

test "keyframes take no name that CSS keeps (css-animations-1 §keyframes)" {
    inline for (.{ .{ "a", true }, .{ "\"none\"", true }, .{ "none", false }, .{ "default", false }, .{ "initial", false }, .{ "revert-rule", false }, .{ "\"\"", false } }) |case| {
        var sheet: Sheet = try .parseRecovering(testing.allocator, "@keyframes " ++ case[0] ++ " { to { opacity: 0 } }");
        defer sheet.deinit(testing.allocator);
        try testing.expectEqual(case[1], sheet.errors.len == 0);
    }
}

test "a cursor is one shape of css-ui-4, to which its images fall (§cursor)" {
    try expectTaken(&.{ "cursor: none", "cursor: cell", "cursor: vertical-text", "cursor: no-drop", "cursor: all-scroll", "cursor: zoom-in", "cursor: zoom-out" });
    try expectSame(&.{
        .{ "cursor: url(a.png), alias", "cursor: alias" },
        .{ "cursor: url(\"a.png\") 1 calc(2 + 0), url(b.png) 3 -4, move", "cursor: move" },
        .{ "cursor: image-set(\"a.png\" 1x) 1 2, grab", "cursor: grab" },
        .{ "cursor: light-dark(url(a.png), image-set(\"b.png\" 1x)) 1 2, move", "cursor: move" },
    });
    try expectRefused(&.{ "cursor: url(a.png)", "cursor: url(a.png) 1, move", "cursor: url(a.png) 1px 2px, move", "cursor: url(a.png) move", "cursor: move, url(a.png)", "cursor: hand", "cursor: light-dark(url(a.png), move)", "cursor: light-dark(url(a.png)), move" });
}

test "the names of counters, the points of linear() and the limits of hyphens" {
    try expectTaken(&.{ "counter-reset: reversed(a)", "animation-timing-function: linear(0, 1)", "hyphenate-limit-chars: 5 2 calc(3.1)", "hyphenate-limit-chars: calc(-1)", "background-image: image-set(\"a\" 1x type(\"a\\\"\"))" });
    try expectRefused(&.{ "counter-reset: reversed(none)", "counter-reset: reversed(default)", "animation-timing-function: linear(0)", "transition-timing-function: linear(0 0% 100%)", "hyphenate-limit-chars: -1", "hyphenate-limit-chars: 1.5", "hyphenate-limit-chars: 1 2 3 4" });
}

test "a shadow's blur below 0 that a function gives is 0 (css-values-4 §calc-range)" {
    try expectSame(&.{
        .{ "box-shadow: 1px 1px calc(-1px) red", "box-shadow: 1px 1px 0 red" },
        .{ "text-shadow: 1px 1px calc(1px - 1em) red", "text-shadow: 1px 1px 0 red" },
    });
    try expectRefused(&.{ "box-shadow: 1px 1px -1px red", "text-shadow: 1px 1px -1px red", "box-shadow: 1px 1px 1px 1px 1px" });
}

test "a value with something after it sets nothing" {
    try expectSame(&.{
        .{ "padding: 1px 2px; padding: 3px 3px 3px 3px 3px; padding-left: 4px 4px", "padding: 1px 2px" },
        .{ "border: 1px solid; border-width: 2px 2px 2px 2px 2px; border-top-width: 3px 3px", "border: 1px solid" },
        .{ "border-radius: 1px; border-radius: 2px / 2px / 2px; border-top-left-radius: 3px 3px 3px", "border-radius: 1px" },
    });
}

test "the words CSS keeps name nothing of an author's (css-values-4 §custom-idents)" {
    try expectRefused(&.{
        "color-scheme: default",         "color-scheme: revert-rule light", "color-scheme: light only dark", "list-style-type: default",
        "view-transition-name: default", "will-change: default",            "grid-area: revert-rule / a",    "font-family: default",
        "font-family: a, revert-rule",   "font-family: serif, initial",
    });
    try expectTaken(&.{ "color-scheme: only light", "color-scheme: light dark only", "font-family: initial serif", "font-family: \"default\"" });
}

test "a font's values take math functions, held in their ranges (css-values-4 §calc-range)" {
    try expectSame(&.{
        .{ "font-weight: calc(100 + 250)", "font-weight: 350" },
        .{ "font-weight: calc(2000)", "font-weight: 1000" },
        .{ "font-style: oblique calc(20deg + 5deg)", "font-style: oblique 25deg" },
        .{ "font-style: oblique calc(100deg)", "font-style: oblique 90deg" },
        .{ "font-stretch: calc(50% + 25%)", "font-stretch: 75%" },
        .{ "font-stretch: calc(-50%)", "font-stretch: 0%" },
        .{ "font-size: 20px; font-weight: calc(300 + sign(1em - 10px))", "font-size: 20px; font-weight: 301" },
        .{ "font-feature-settings: \"smcp\" calc(1 + 1)", "font-feature-settings: \"smcp\" 2" },
        .{ "font-variation-settings: \"wght\" calc(100 * 3)", "font-variation-settings: \"wght\" 300" },
    });
    try expectRefused(&.{ "font-weight: 1001", "font-weight: 0", "font-style: oblique 91deg", "font-stretch: -1%", "font-feature-settings: \"smcp\" -1", "font-feature-settings: \"smcp\" 1.5" });
}

test "a group of font-variant and a generic family come once (css-fonts-4 §font-variant-prop)" {
    try expectTaken(&.{ "font-variant: small-caps ordinal slashed-zero ruby", "font-variant: no-contextual historical-ligatures", "font-family: cursive, serif" });
    try expectRefused(&.{ "font-family: cursive serif", "font-family: a, serif b", "font-variant: ordinal ordinal", "font-variant: lining-nums oldstyle-nums", "font-variant: ruby jis78 ruby", "font-variant: contextual no-contextual", "font-variant: none ordinal" });
}

test "flex reads auto as the basis beside its factors (css-flexbox-1 §flex-property)" {
    try expectSame(&.{ .{ "flex: auto 5.25", "flex: 5.25 1 auto" }, .{ "flex: auto 1 2", "flex: 1 2 auto" }, .{ "flex: auto", "flex: 1 1 auto" } });
    try expectRefused(&.{ "flex: auto auto", "flex: 1 anchor-size(width)", "display: block block" });
}

test "three values place a background and nothing else (css-backgrounds-3 §background-position)" {
    try expectTaken(&.{ "background-position: left 10px top", "background: url(a.png) right 10px bottom", "object-position: left 10px top 5px" });
    try expectRefused(&.{ "object-position: left 10px top", "background-image: radial-gradient(at left 10px top, red, blue)", "clip-path: circle(at left 10px top)" });
}

test "a background goes from where its axis starts in the flow of its element (css-backgrounds-4 §background-position-longhands)" {
    try expectRefused(&.{ "background-position-x: x-start center", "background-position-x: 10px x-start", "background-position-x: x-start x-end", "background-position-x: y-start", "background-position-y: x-end", "background-position-y: y-end top" });
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "", "background-position-x: x-start 1px", "background-position-x: left 1px" },
        .{ "", "background-position-x: 0.5em, x-start, x-end", "background-position-x: 0.5em, left, right" },
        .{ "", "background-position-y: Y-End 1em", "background-position-y: bottom 1em" },
        .{ "direction: rtl", "background-position-x: x-start", "background-position-x: right" },
        .{ "direction: rtl", "background-position-x: x-end 10px, x-start 1em", "background-position-x: left 10px, right 1em" },
        .{ "direction: rtl", "background-position-y: y-start 1px", "background-position-y: top 1px" },
        .{ "writing-mode: vertical-rl", "background-position-x: x-start; background-position-y: y-start 1px", "background-position-x: right; background-position-y: top 1px" },
        .{ "writing-mode: vertical-lr; direction: rtl", "background-position-x: x-start 1px; background-position-y: y-start 5%", "background-position-x: left 1px; background-position-y: bottom 5%" },
        .{ "writing-mode: sideways-lr", "background-position-y: y-start", "background-position-y: bottom" },
        .{ "--side: x-end; direction: rtl", "background-position-x: var(--side) 10%", "background-position-x: left 10%" },
        .{ "direction: rtl", "background-position-x: x-start !important; background-position-x: 1px", "background-position-x: right" },
    };
    const pair: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{ "flow", "a" }) } },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{ "flow", "b" }) } },
    } };
    inline for (cases) |case| {
        errdefer std.debug.print("apart: {s}; {s}\n", .{ case[0], case[1] });
        var window = try open(&pair, ".flow { background-image: linear-gradient(red, blue), linear-gradient(red, blue), linear-gradient(red, blue); " ++ case[0] ++ " } .a { " ++ case[1] ++ " } .b { " ++ case[2] ++ " }");
        defer window.deinit();
        const layers = layersOf(&window, .named("a"));
        try testing.expectEqual(3, layers.len);
        for (layers, layersOf(&window, .named("b"))) |a, b| try testing.expectEqual(b.position, a.position);
    }
    // The direction that an element inherits is its own.
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"rtl"}) }, .children = &.{
        .{ .box = .{ .id = .named("rtl"), .classes = classes(&.{"start"}) } },
        .{ .box = .{ .id = .named("ltr"), .classes = classes(&.{ "start", "ltr" }) } },
    } }} };
    var window = try open(&root, ".rtl { direction: rtl } .ltr { direction: ltr } .start { background-image: linear-gradient(red, blue); background-size: 9px 9px; background-position-x: x-start }");
    defer window.deinit();
    try testing.expectEqual(1, layersOf(&window, .named("rtl"))[0].position.x.percent);
    try testing.expectEqual(0, layersOf(&window, .named("ltr"))[0].position.x.percent);
}

test "a radial gradient names its shape and its size once (css-images-3 §radial-gradients)" {
    try expectTaken(&.{ "background-image: radial-gradient(10px circle, red, blue)", "background-image: radial-gradient(ellipse 10% 20px, red, blue)" });
    try expectRefused(&.{
        "background-image: radial-gradient(circle circle, red, blue)", "background-image: radial-gradient(circle ellipse, red, blue)",
        "background-image: radial-gradient(10%, red, blue)",           "background-image: radial-gradient(circle 10px 20px, red, blue)",
        "background-image: radial-gradient(ellipse 10px, red, blue)",  "background-image: radial-gradient(closest-side 10px, red, blue)",
        "background-image: radial-gradient(-10px, red, blue)",
    });
}

test "a layer's shorthand takes each part once (css-backgrounds-3 §background, css-masking-1 §the-mask)" {
    try expectRefused(&.{
        "background: none none",        "background: repeat-x repeat-y",                 "background: fixed scroll", "background: none url(a.png)",
        "background: left red left",    "mask: url(a.png) none",                         "mask: alpha luminance",    "mask: add subtract",
        "mask: repeat-x none repeat-y", "mask: content-box fill-box no-clip border-box",
    });
    try expectSame(&.{.{ "background: border-area red", "background: border-box border-area red" }});
}

test "an outline has a style of its own, and a border may be hidden (css-ui-4 §outline-style)" {
    try expectTaken(&.{ "outline: auto red", "outline-style: auto", "border-style: hidden" });
    try expectRefused(&.{ "outline: hidden", "outline-style: hidden", "border-style: auto", "border-top: auto" });
}

test "a filter in another document filters, and a clip path in one clips nothing" {
    try expectTaken(&.{ "filter: url(a.svg#b)", "filter: url(\"a.svg\")", "clip-path: url(#a)", "clip-path: url(\"a.svg#b\")" });
    try expectSame(&.{.{ "color: red; filter: drop-shadow(1px 2px)", "color: red; filter: drop-shadow(red 1px 2px)" }});
}

test "the slices and the widths of a border's image are none of them negative (css-backgrounds-3 §border-images)" {
    try expectSame(&.{
        .{ "border-image-slice: calc(1 + 1) calc(10% + 5%)", "border-image-slice: 2 15%" },
        .{ "border-image-slice: calc(-1)", "border-image-slice: 0" },
        .{ "border-image-width: calc(1 + 2)", "border-image-width: 3" },
        .{ "border-image-width: calc(-1px)", "border-image-width: 0px" },
    });
    try expectSame(&.{
        .{ "border-image: linear-gradient(red, blue) 3 / 2 / 1 round; border: 1px solid red", "border: 1px solid red; border-image: none" },
        .{ "border-image: linear-gradient(red, blue) 3; border: 1em solid red", "border: 1em solid red; border-image-source: none" },
        .{ "border-image: linear-gradient(red, blue) 3; border: unset", "border: unset; border-image: unset" },
    });
    try expectRefused(&.{ "border-image-slice: -1", "border-image-slice: -10%", "border-image-width: -1", "border-image-width: -1px" });
}

test "mask resets the mask's border, which it can not set (css-masking-1 §the-mask)" {
    try expectSame(&.{
        .{ "mask-border: linear-gradient(red, blue) 3 / 2 / 1 round luminance; mask: none", "mask: none" },
        .{ "mask-border-source: linear-gradient(red, blue); mask: linear-gradient(red, blue)", "mask: linear-gradient(red, blue)" },
        .{ "mask-border: linear-gradient(red, blue) 3; mask: linear-gradient(red, blue 1em)", "mask: linear-gradient(red, blue 1em)" },
        .{ "mask-border: linear-gradient(red, blue) 3; mask: unset", "mask: unset" },
        // A longhand of `mask` resets nothing, nor does a value it refuses.
        .{ "mask-border: linear-gradient(red, blue) 3; mask-image: none; mask: 3", "mask-border: linear-gradient(red, blue) 3" },
    });
}

test "the lines of a grid and the rows of its areas (css-grid-2 §line-placement, §grid-template-areas-property)" {
    try expectSame(&.{
        .{ "grid-row-start: span calc(-1)", "grid-row-start: span 1" },
        .{ "grid-row-start: a 2 span", "grid-row-start: span 2 a" },
        .{ "grid-row-start: \\61", "grid-row-start: a" },
        .{ "grid-template: none / 10px", "grid-template-columns: 10px" },
    });
    try expectRefused(&.{ "grid-row-start: 2 span a", "grid-row-start: a span 2", "grid-template-areas: \"\"", "grid-template-areas: \"a\" \" \"", "grid-template: [a] [a] 10px / 10px", "grid-template: 10px / none none", "grid-template: \"a\" / none" });
}

test "a decoration may be thinner than none, and a ray has an angle with a unit" {
    try expectTaken(&.{ "text-decoration-thickness: -1px", "text-decoration-thickness: calc(1em - 50%)", "offset-path: ray(0deg)" });
    try expectRefused(&.{"offset-path: ray(0)"});
}

test "a size of an anchor, a clamp and a picture of content as CSS writes them" {
    try expectTaken(&.{ "width: anchor-size(width, 10px)", "width: anchor-size()", "width: anchor-size(10px)", "width: anchor-size(calc(1px + 10%))", "margin-left: anchor-size(anchor-size(5px))", "content: -webkit-image-set(\"a.png\" 1x)", "max-lines: 2 auto" });
    try expectRefused(&.{ "width: anchor-size(, 10px)", "width: anchor-size(10px,)", "width: anchor-size(10px width)", "width: anchor-size(--a 10px)", "width: anchor-size(1)", "left: anchor(10px)", "max-lines: auto auto" });
}

test "a basis that flex leaves out is the content where the height is not definite (css-flexbox-1 §7.2)" {
    const root: Element = .{ .box = .{ .id = .named("column"), .classes = classes(&.{"column"}) }, .children = &.{
        .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) }, .children = &.{.{ .box = .{ .classes = classes(&.{"inner"}) } }} },
    } };
    for ([_]struct { []const u8, f32 }{
        .{ ".item { flex: 1; min-height: 0 }", 40 },
        .{ ".item { flex: 1; overflow: hidden }", 40 },
        .{ ".item { flex: 1 1 0px; min-height: 0 }", 0 },
        .{ ".item { flex: 1; min-height: 0 } .column { height: 100px }", 100 },
        .{ ".item { flex: 0; min-height: 0 } .column { height: 100px }", 0 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const source = try testing.allocator.print(".column {{ display: flex; flex-direction: column; align-self: flex-start }} .inner {{ height: 40px }} {s}", .{case[0]});
        defer testing.allocator.free(source);
        var window = try open(&root, source);
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("item")).h);
    }
}

test "a color takes the sign of a length, and what is between two" {
    try expectSame(&.{
        .{ "font-size: 20px; color: rgb(calc(100 + 50 * sign(1em - 10px)) 0 0)", "font-size: 20px; color: rgb(150 0 0)" },
        .{ "font-size: 8px; background: rgb(calc(50% + (sign(1em - 10px) * 10%)), 0%, 0%, 50%)", "font-size: 8px; background: rgb(40% 0% 0% / 50%)" },
        .{ "color: red; background: alpha(from currentcolor / 0.5)", "color: red; background: rgb(255 0 0 / 0.5)" },
        .{ "font-size: 20px; opacity: progress(1em, 10px, 50px)", "font-size: 20px; opacity: 0.25" },
        .{ "font-size: 20px; border-color: color-mix(in srgb, red calc(50% + (sign(1em - 10px) * 50%)), blue)", "font-size: 20px; border-color: red" },
    });
    try expectTaken(&.{ "color: rgb(sign(1em) 0 0)", "width: calc(progress(50%, 0px, 100px) * 10px)", "box-shadow: 0 0 1px alpha(from red / 0.5)" });
    try expectRefused(&.{ "color: alpha(from red)", "color: rgb(1em 0 0)", "opacity: progress(1em, 0, 1)" });
}

test "a shorthand gives what it leaves out (css-inline-3 §text-box-edge, css-align-3 §place-content)" {
    try expectSame(&.{
        .{ "text-box: cap", "text-box: trim-both cap text" },
        .{ "text-box: trim-end alphabetic", "text-box: trim-end text alphabetic" },
        .{ "place-content: first baseline", "place-content: first baseline start" },
        .{ "place-content: center", "place-content: center center" },
    });
    try expectRefused(&.{ "text-box: text cap", "text-box: alphabetic text", "text-box-edge: auto text" });
}

test "a value that breaks its grammar is none, whatever a part of it waits for" {
    try expectTaken(&.{ "font: larger / 2 fantasy", "font: 100% serif", "content: counter(a, disc)" });
    try expectRefused(&.{ "font: 100% larger / 2 fantasy", "font: larger", "font: 100% inherit", "content: counter(a, none)", "content: counters(a, '', none)" });
}

test "a calc-size() takes the lengths of a font and is a basis of flex (css-sizing-4 §7)" {
    try expectSame(&.{
        .{ "font-size: 10px; width: calc-size(any, 2em)", "font-size: 10px; width: calc-size(any, 20px)" },
        .{ "font-size: 10px; width: calc-size(auto, size + 2em)", "font-size: 10px; width: calc-size(auto, size + 20px)" },
        .{ "font-size: 10px; height: calc-size(auto, max(size, 2em))", "font-size: 10px; height: calc-size(auto, max(size, 20px))" },
        .{ "flex-basis: calc-size(any, 50px)", "flex-basis: 50px" },
        .{ "flex-basis: calc-size(max-content, size)", "flex-basis: max-content" },
        .{ "flex: 1 calc-size(10%, size)", "flex: 1 10%" },
    });
    try expectRefused(&.{ "width: calc-size(any, size)", "flex-basis: calc-size(any, 2deg)" });
}

test "justify-items with legacy goes to the elements inside that set none (css-align-3 §justify-items-property)" {
    try expectSame(&.{
        .{ "display: grid; justify-items: legacy center", "display: grid; justify-items: center" },
        .{ "display: grid; justify-items: right legacy", "display: grid; justify-items: right" },
        .{ "display: grid; place-items: flex-end legacy left", "display: grid; place-items: flex-end left" },
        .{ "display: grid; place-items: stretch legacy", "display: grid; place-items: stretch normal" },
    });
    try expectRefused(&.{
        "justify-items: legacy start",       "justify-items: legacy safe center", "justify-items: unsafe left legacy",
        "justify-items: legacy left legacy", "justify-items: legacy legacy",      "place-items: legacy center",
        "place-items: left legacy",          "justify-self: legacy center",       "align-items: legacy",
    });
    const root: Element = .{ .box = .{ .id = .named("root"), .classes = classes(&.{"root"}) }, .children = &.{
        .{ .children = &.{
            .{ .box = .{ .id = .named("none"), .classes = classes(&.{"none"}) } },
            .{ .box = .{ .id = .named("alone"), .classes = classes(&.{"alone"}) } },
            .{ .box = .{ .id = .named("initial"), .classes = classes(&.{"initial"}) } },
            .{ .box = .{ .id = .named("normal"), .classes = classes(&.{"normal"}) }, .children = &.{
                .{ .box = .{ .id = .named("under"), .classes = classes(&.{"none"}) } },
            } },
        } },
    } };
    for ([_]struct { []const u8, grid.SelfAlignment, grid.SelfAlignment }{
        .{ "legacy center", .center, .center },
        .{ "var(--a)", .right_unsafe, .right_unsafe },
        .{ "center", .center, .normal },
        .{ "legacy", .normal, .normal },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const source = try testing.allocator.print(
            \\.root, .none, .alone, .initial, .normal {{ display: grid }}
            \\.root {{ --a: right legacy; width: 100px; height: 100px }}
            \\.root:hover {{ justify-items: {s} }}
            \\.none {{ width: 40px }}
            \\.alone {{ justify-items: legacy }}
            \\.initial {{ justify-items: initial }}
            \\.normal {{ justify-items: normal }}
        , .{case[0]});
        defer testing.allocator.free(source);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 400 }, .sheet = source });
        const window = &driver.window;
        for ([_]bool{ true, false }) |is_hovered| {
            try driver.moveTo(if (is_hovered) .{ .x = 50, .y = 90 } else .{ .x = 300, .y = 300 });
            try harness.advance(.zero);
            if (is_hovered) try testing.expectEqual(case[1], computed(window, .named("root")).justify_items.alignment);
            for ([_]Tape.Id{ .named("none"), .named("alone"), .named("initial") }) |id| {
                try testing.expectEqual(if (is_hovered) case[2] else grid.SelfAlignment.normal, computed(window, id).justify_items.alignment);
            }
            for ([_]Tape.Id{ .named("normal"), .named("under") }) |id| try testing.expectEqual(grid.SelfAlignment.normal, computed(window, id).justify_items.alignment);
        }
    }
}

test "a number of a font's settings waits for the font and the container, and the text stack learns the list" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) }, .children = &.{.{ .box = .{ .id = .named("c"), .classes = classes(&.{"c"}) } }} },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) } },
    } };
    var window = try open(&root,
        \\.a { container-type: inline-size; width: 400px; height: 10px; font-size: 20px; font-variation-settings: "wght" calc(10 * sign(1em - 1px)) }
        \\.b { font-size: 20px; font-variation-settings: "wght" calc(10 * sign(1em - 30px)) }
        \\.c { font-feature-settings: "ss01" calc(3 + 2 * sign(2cqw - 7px)) }
    );
    defer window.deinit();
    const groups = &window.core.groups;
    var expected = [_]text.FeatureList.Entry{
        .{ .variation = .{ .tag = "wght".*, .value = 10 } },
        .{ .variation = .{ .tag = "wght".*, .value = -10 } },
        .{ .setting = .{ .tag = "ss01".*, .value = 5 } },
    };
    try testing.expectEqual(text.FeatureList.of(expected[0..1]), groups.spacingOf(examples.inherited(&window, .named("a")).spacing).variant.variations);
    try testing.expectEqual(text.FeatureList.of(expected[1..2]), groups.spacingOf(examples.inherited(&window, .named("b")).spacing).variant.variations);
    try testing.expectEqual(text.FeatureList.of(expected[2..3]), groups.spacingOf(examples.inherited(&window, .named("c")).spacing).variant.settings);
    const told = window.core.styles.?.resolver.named.?.feature_lists.items;
    for (&expected) |entry| for (told) |listed| {
        if (std.meta.eql(listed.entries[0], entry)) break;
    } else return error.TestUnexpectedResult;
}

test "a length in what affects a font measures the font around (css-values-4 §font-affecting-property)" {
    const root: Element = .{ .box = .{ .id = .named("around"), .classes = classes(&.{"around"}) }, .children = &.{
        .{ .box = .{ .id = .named("a"), .classes = classes(&.{"a"}) } },
        .{ .box = .{ .id = .named("b"), .classes = classes(&.{"b"}) } },
    } };
    // `cap` has the sheet measure the glyphs of its fonts.
    for ([_][]const u8{ "", ".around { padding-left: 1cap }" }) |more| for ([_][2][]const u8{
        .{ "font-weight: calc(10em / 1px)", "font-weight: 200" },
        .{ "font-stretch: calc(5em / 1px * 1%)", "font-stretch: 100%" },
        .{ "font-size-adjust: calc(1em / 40px)", "font-size-adjust: 0.5" },
        .{ "font-feature-settings: \"swsh\" calc(1em / 1px)", "font-feature-settings: \"swsh\" 20" },
        .{ "font-variation-settings: \"wght\" calc(20em / 1px)", "font-variation-settings: \"wght\" 400" },
        .{ "font-feature-settings: \"swsh\" calc(1lh / 1px)", "font-feature-settings: \"swsh\" 30" },
    }) |pair| {
        errdefer std.debug.print("apart: {s} and {s} {s}\n", .{ pair[0], pair[1], more });
        const source = try testing.allocator.print(".around {{ font-size: 20px; line-height: 30px }} .a, .b {{ font-size: 100px; line-height: 7px }} .a {{ {s} }} .b {{ {s} }} {s}", .{ pair[0], pair[1], more });
        defer testing.allocator.free(source);
        var window = try open(&root, source);
        defer window.deinit();
        try expectAlike(&window);
    };
}

test "a mark of a mistake stands alone (css-text-decor-4 §text-decoration-line-property)" {
    try expectTaken(&.{ "text-decoration-line: grammar-error", "text-decoration: spelling-error 3px blue" });
    try expectRefused(&.{ "text-decoration-line: spelling-error underline", "text-decoration-line: grammar-error spelling-error" });
}

test "the first names of the clamp are no values (css-overflow-4 §5)" {
    try expectRefused(&.{ "block-ellipsis: auto", "block-ellipsis: none", "continue: auto", "max-lines: none", "line-clamp: 3 none" });
}

test "light-dark() takes images and no string for one (css-color-5 §light-dark)" {
    try expectRefused(&.{ "background-image: light-dark(\"a.png\", \"b.png\")", "background-image: image-set(light-dark(\"a.png\", \"b.png\") 1x)" });
    try expectTaken(&.{ "background-image: image-set(light-dark(url(a.png), url(b.png)) 1x)", "background-image: light-dark(none, linear-gradient(red, blue))" });
}

test "a time that counts siblings is a time (css-values-5 §tree-counting)" {
    try expectTaken(&.{ "animation-duration: calc(1s * sibling-index())", "animation: turn calc(1s * sibling-count()) calc(1s * sibling-index())", "transition-timing-function: steps(sibling-index(), jump-none)" });
    try expectRefused(&.{ "animation-duration: calc(1px * sibling-index())", "transition-delay: calc(1deg * sibling-index())", "transition: opacity calc(1px * sibling-count())" });
}

test "a negative share that a function gives is zero where no value is below it (css-values-4 §calc-range)" {
    try expectSame(&.{
        .{ "width: 7px; width: calc(-10%)", "width: 0%" },
        .{ "min-height: 7px; min-height: calc(-1 * 10%)", "min-height: 0%" },
        .{ "padding: 7px; padding: calc(-10%)", "padding: 0" },
        .{ "border-radius: 7px; border-radius: calc(5% - 10%)", "border-radius: 0" },
        .{ "margin-left: calc(-10%)", "margin-left: -10%" },
    });
}

test "a side of the padding that a share does not lift over zero is zero (css-values-4 §calc-range)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"around"}) }, .children = &.{
        .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) }, .children = &.{.{ .box = .{ .classes = classes(&.{"inner"}) } }} },
    } };
    for ([_]struct { []const u8, [2]f32 }{
        .{ "padding: calc(10% - 40px)", .{ 30, 10 } },
        .{ "padding: calc(50% - 40px)", .{ 150, 130 } },
        .{ "padding-left: calc(40px - 50%); padding-block: calc(40px - 10%)", .{ 30, 50 } },
        .{ "padding-inline: 5px calc(-10%); padding-top: calc(10% - 19px)", .{ 35, 11 } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const source = try testing.allocator.print(".around {{ width: 200px; align-items: flex-start }} .inner {{ width: 30px; height: 10px }} .item {{ {s} }}", .{case[0]});
        defer testing.allocator.free(source);
        var window = try open(&root, source);
        defer window.deinit();
        const rect = examples.rect(&window, .named("item"));
        try testing.expectEqual(case[1], .{ rect.w, rect.h });
    }
}
