//! The examples of css-color-4 on computed colors, numbered by their place
//! among the `example` blocks of `Overview.bs` in `w3c/csswg-drafts` at
//! commit `000c02cea947cebdde12450a7532e349636e75ae`, as computed-style
//! tests. zui keeps a computed color as 8-bit sRGB, so a color computed in
//! another space is compared converted, within one step of each channel.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const classes_compiled = @import("../classes.zig");
const examples = @import("examples.zig");
const Core = @import("../../Window.zig");
const Color = geometry.Color;
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;
const textColor = examples.textColor;

/// Whether each channel of `actual` is within one step of `expected`'s.
fn expectColor(expected: Color, actual: Color) !void {
    const pairs = [_][2]u8{ .{ expected.r, actual.r }, .{ expected.g, actual.g }, .{ expected.b, actual.b }, .{ expected.a, actual.a } };
    for (pairs) |pair| {
        if (@abs(@as(i16, pair[0]) - pair[1]) > 1) {
            std.debug.print("expected {any}, found {any}\n", .{ expected, actual });
            return error.TestExpectedEqual;
        }
    }
}

/// The page every color test styles: one element for each class.
const names = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l" };

const page: Element = .{ .children = &list: {
    var children: [names.len]Element = undefined;
    for (&children, names) |*child, name| child.* = .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) } };
    const final = children;
    break :list final;
} };

test "a comment keeps the numbers of a color apart, as white space does (css-syntax-3 §4.3.2)" {
    var window = try open(&page,
        \\.a { background-color: hsla(120/* */75%/* */50%/1.0) }
        \\.b { --g: 255; background-color: rgb(0/**/var(--g)/**/0) }
        \\.c { background-color: rgb(0/**/255/**/0) }
    );
    defer window.deinit();
    try expectColor(.rgb(0x20df20), computed(&window, .named("a")).background);
    try expectColor(.rgb(0x00ff00), computed(&window, .named("b")).background);
    try expectColor(.rgb(0x00ff00), computed(&window, .named("c")).background);
}

test "a color keyword, rgb() in numbers and percentages, and color(sRGB) give lime alike (css-color-4 example 7)" {
    const sheet =
        \\.a { background-color: lime }
        \\.b { background-color: rgb(0 255 0) }
        \\.c { background-color: rgb(0% 100% 0%) }
        \\.d { background-color: color(sRGB 0 1 0) }
    ;
    var window = try open(&page, sheet);
    defer window.deinit();
    inline for (.{ "a", "b", "c", "d" }) |name| try testing.expectEqual(Color.rgb(0x00ff00), computed(&window, .named(name)).background);
    const app = comptime classes_compiled.sheet(sheet);
    inline for (.{ "a", "b", "c", "d" }) |name| try testing.expectEqual(Color.rgb(0x00ff00), app.class(name).box.background.?);
}

test "currentcolor is the element's color, wherever the color comes from (css-color-4 examples 18 and 19, css-cascade-5 example 18)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"p"}) }, .children = &.{
        .{ .box = .{ .id = .named("foo"), .classes = classes(&.{"foo"}) } },
        .{ .box = .{ .id = .named("em"), .tag = .named("em") }, .children = &.{
            .{ .box = .{ .id = .named("strong"), .tag = .named("strong") }, .text = "really" },
        } },
        .{ .box = .{ .id = .named("div"), .tag = .named("div") }, .children = &.{
            .{ .box = .{ .id = .named("span"), .tag = .named("span") }, .text = "First line" },
        } },
    } };
    var window = try open(&root,
        \\.foo { color: red; background-color: currentcolor; }
        \\.p { color: black; }
        \\em { border-width: 1px }
        \\strong { color: red; border-width: 1px }
        \\div { color: blue; }
        \\span { border: 1px solid currentcolor; }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("foo")).background);
    // The initial `currentcolor` of `border-color` follows the color as it
    // changes across elements, as `text-emphasis-color` does in example 19.
    try testing.expectEqual(Color.rgb(0x000000), computed(&window, .named("em")).border_color);
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("strong")).border_color);
    // A `span` that inherits blue draws its border blue.
    try testing.expectEqual(Color.rgb(0x0000ff), computed(&window, .named("span")).border_color);

    const app = comptime classes_compiled.sheet(".foo { color: red; background-color: currentcolor; }");
    try testing.expectEqual(Color.rgb(0xff0000), app.class("foo").box.background.?);
}

test "currentcolor inherits as itself in every property but color, inside another color too (css-color-4 §resolving-other-colors)" {
    const sheets = [_][]const u8{
        ".outer { color: red; background-color: currentcolor } .middle, .inner { background-color: inherit }",
        ".outer { color: red; background: currentcolor } .middle, .inner { background: inherit }",
        ".outer { background-color: currentcolor } .middle, .inner { background: inherit }",
        ".outer { background-color: rgb(from currentcolor r g b) } .middle, .inner { background-color: inherit }",
    };
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("middle"), .classes = classes(&.{"middle"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "a" },
        } },
    } };
    inline for (sheets) |sheet| {
        var window = try open(&root, sheet ++ " .inner { color: green }");
        defer window.deinit();
        const outer = computed(&window, .named("outer")).background;
        try testing.expectEqual(outer, computed(&window, .named("middle")).background);
        try testing.expectEqual(Color.rgb(0x008000), computed(&window, .named("inner")).background);
    }
    // A background that names its color inherits it, and so does `color`.
    var window = try open(&root, ".outer { color: red } .middle { color: color-mix(in srgb, currentcolor, blue); background-color: lime } .inner { color: inherit; background-color: inherit; border: 1px solid currentcolor }");
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x800080), computed(&window, .named("inner")).border_color);
    try testing.expectEqual(Color.rgb(0x00ff00), computed(&window, .named("inner")).background);
}

test "a column rule and an outline that name no color take the element's (css-multicol-1 §column-rule-color, css-ui-4 §outline-color)" {
    var window = try open(&page,
        \\.a { color: red; column-count: 2; column-rule: 2px solid; outline: 2px solid }
        \\.b { color: red; column-count: 2; column-rule: 2px solid lime; outline: 2px solid lime }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[Core.root];
    inline for (.{ "a", "b" }, [_]Color{ .rgb(0xff0000), .rgb(0x00ff00) }) |name, expected| {
        const n = examples.find(&window, .named(name));
        const record = for (tape.rare_layouts.items) |*found| {
            if (found.node == n) break found;
        } else return error.TestUnexpectedResult;
        try testing.expectEqual(expected, tape.lengthsOf(record).?.columns.column_rule_color);
        try testing.expectEqual(expected, tape.decors.items[tape.decorOf(n).?].effect.outline.?.color);
    }
}

test "names and functions compare in any case, and calc() and clamping resolve in the declared value (css-color-4 examples 80 to 85)" {
    const sheet =
        \\.a { background-color: pUrPlE }
        \\.b { background-color: HsL(39 100% 50%) }
        \\.c { background-color: rgb(calc(64 * 2) 127 255) }
        \\.d { background-color: hsl(38.82 calc(2 * 50%) 50%) }
        \\.e { background-color: rgb(calc(100 * 4) 127 calc(20 - 35)) }
        \\.f { background-color: hsl(38.824 100% 50%) }
    ;
    var window = try open(&page, sheet);
    defer window.deinit();
    const expected = [_]Color{ .rgb(0x800080), .rgb(0xffa600), .rgb(0x807fff), .rgb(0xffa500), .rgb(0xff7f00), .rgb(0xffa500) };
    inline for (expected, names[0..expected.len]) |color, name| try expectColor(color, computed(&window, .named(name)).background);
    const app = comptime classes_compiled.sheet(sheet);
    inline for (expected, names[0..expected.len]) |color, name| try expectColor(color, app.class(name).box.background.?);
}

test "lch(), oklch(), color(display-p3) and color(xyz) compute to the colors their examples show (css-color-4 examples 86 to 89)" {
    const sheet =
        \\.a { background-color: lch(52.2345% 72.2 56.2 / 1) }
        \\.b { background-color: oklch(42.1% 0.192 328.6 / 1) }
        \\.c { background-color: color(display-p3 0.823 0.6554 0.2537 /1) }
        \\.d { background-color: color(xyz 0.472 0.372 0.131) }
        \\.e { background-color: color(xyz-d65 0.472 0.372 0.131) }
    ;
    var window = try open(&page, sheet);
    defer window.deinit();
    // rgb(77.61% 36.34% 2.45%), rgb(50.2% 0.7% 49.9%), goldenrod, and
    // rgb(95.1% 53.3% 33%) twice, since `xyz` is `xyz-d65`.
    const expected = [_]Color{ .rgb(0xc65d06), .rgb(0x80027f), .rgb(0xdaa520), .rgb(0xf38854), .rgb(0xf38854) };
    inline for (expected, names[0..expected.len]) |color, name| try expectColor(color, computed(&window, .named(name)).background);
    const app = comptime classes_compiled.sheet(sheet);
    inline for (expected, names[0..expected.len]) |color, name| try expectColor(color, app.class(name).box.background.?);
}

test "a missing hue takes the other color's, so white mixes with green as a lighter green (css-color-4 examples 11 and 12)" {
    const sheet =
        \\.a { background-color: color-mix(in hsl, white 30%, green 70%) }
        \\.b { background-color: color-mix(in oklch, oklch(none 0 none), oklch(60% 0.2 30)) }
    ;
    var window = try open(&page, sheet);
    defer window.deinit();
    // hsl(120deg 70% 47.5%), and not a color toward red.
    const mixed = computed(&window, .named("a")).background;
    try testing.expect(mixed.g > mixed.r and mixed.g > mixed.b);
    try expectColor(.rgb(0x24ce24), mixed);
    // The gray end takes the lightness and hue of the other, so the mix
    // keeps the hue with half the chroma.
    const gray = computed(&window, .named("b")).background;
    try testing.expect(gray.r > gray.g and gray.r > gray.b);
    const app = comptime classes_compiled.sheet(sheet);
    try expectColor(.rgb(0x24ce24), app.class("a").box.background.?);
}

test "a text's color is the element's computed color, and color: currentcolor is the parent's" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("same"), .classes = classes(&.{"same"}) }, .text = "a" },
    } };
    var window = try open(&root, ".outer { color: rgb(10 20 30) } .same { color: currentcolor; background-color: currentColor }");
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x0a141e), textColor(&window, .named("same")));
    try testing.expectEqual(Color.rgb(0x0a141e), computed(&window, .named("same")).background);
}
