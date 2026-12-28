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
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const Harness = @import("../../testing/Harness.zig");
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
        const rules = tape.lengthsOf(record).?.gap_rules.?;
        try testing.expectEqual(expected, rules.column.colors.at(0, 1) orelse rules.ink);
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

/// An element that sets a value in `currentcolor`, one inside it that
/// inherits it, and one inside that, each of a color of its own.
const handed: Element = .{ .children = &.{.{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
    .{ .box = .{ .id = .named("middle"), .classes = classes(&.{"middle"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) } },
    } },
} }} };

test "an element that inherits a color of currentcolor takes its own color (css-color-4 §resolving-other-colors)" {
    const cases = [_]struct { value: []const u8, outer: Color, inner: Color }{
        .{ .value = "currentcolor", .outer = .rgb(0xff0000), .inner = .rgb(0x008000) },
        .{ .value = "color-mix(in srgb, currentcolor 50%, #0000ff)", .outer = .rgb(0x800080), .inner = .rgb(0x004080) },
        .{ .value = "rgb(from currentcolor g r b)", .outer = .rgb(0x00ff00), .inner = .rgb(0x800000) },
        // A custom property is the one of the element that names it.
        .{ .value = "var(--ink)", .outer = .rgb(0xff0000), .inner = .rgb(0x008000) },
        .{ .value = "#0000ff", .outer = .rgb(0x0000ff), .inner = .rgb(0x0000ff) },
    };
    for (cases) |case| {
        var buffer: [256]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".outer {{ --ink: currentcolor; color: #ff0000; background-color: {s} }} .middle {{ --ink: #ffffff; background-color: inherit }} .inner {{ color: #008000; background-color: inherit }}", .{case.value});
        var window = try open(&handed, sheet);
        defer window.deinit();
        errdefer std.debug.print("{s}\n", .{case.value});
        try expectColor(case.outer, computed(&window, .named("outer")).background);
        try expectColor(case.outer, computed(&window, .named("middle")).background);
        try expectColor(case.inner, computed(&window, .named("inner")).background);
    }
}

test "a gradient, a shadow and an outline of currentcolor are handed down in it" {
    var window = try open(&handed,
        \\.outer { color: #ff0000; background-image: linear-gradient(currentcolor, currentcolor); box-shadow: 0 0 1em currentcolor; outline: 1px solid; font-size: 10px }
        \\.middle { color: #0000ff; background-image: inherit; box-shadow: inherit; outline: inherit; font-size: 20px }
        \\.inner { color: #008000; background-image: inherit; outline: inherit }
    );
    defer window.deinit();
    for ([_]Tape.Id{ .named("outer"), .named("middle"), .named("inner") }, [_]Color{ .rgb(0xff0000), .rgb(0x0000ff), .rgb(0x008000) }) |id, expected| {
        const found = computed(&window, id);
        try testing.expectEqual(expected, found.gradient.?.from);
        try testing.expectEqual(expected, found.layers.?.outline_color.?);
    }
    // The `em` is of the font of the element that names it.
    const shadow = computed(&window, .named("middle")).shadow.?;
    try testing.expectEqual(Color.rgb(0x0000ff), shadow.color);
    try testing.expectEqual(10, shadow.blur);
}

test "a registered color whose initial value is currentcolor is the color of the element that names it" {
    var window = try open(&handed,
        \\@property --ink { syntax: "<color>"; inherits: true; initial-value: currentcolor }
        \\.outer { color: #ff0000; background-color: var(--ink) }
        \\.inner { color: #008000; background-color: var(--ink) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("outer")).background);
    try testing.expectEqual(Color.rgb(0x008000), computed(&window, .named("inner")).background);
}

/// A view of the page `handed`, whose outer box the pointer can hover.
const Hovered = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Hovered, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page_box = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page_box);
        const outer = ui.open(.{ .id = .named("outer"), .classes = &.{.named("outer")}, .clickable = true });
        defer ui.close(outer);
        const middle = ui.open(.{ .id = .named("middle"), .classes = &.{.named("middle")} });
        defer ui.close(middle);
        const inner = ui.open(.{ .id = .named("inner"), .classes = &.{.named("inner")} });
        ui.close(inner);
    }
};

/// A label with a text, and an empty box inside where `has_mark`.
const Labeled = struct {
    pub const Props = struct { renders: *u32, has_mark: bool = true };

    pub fn render(_: *Labeled, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page_box = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page_box);
        const label = ui.open(.{ .id = .named("label"), .classes = &.{.named("label")} });
        defer ui.close(label);
        ui.write("ok", .{});
        if (!props.has_mark) return;
        const mark = ui.open(.{ .id = .named("mark"), .classes = &.{.named("mark")} });
        ui.close(mark);
    }
};

/// Expects every glyph that the window drew to be in `color`.
fn expectGlyphs(driver: *const Harness.Driver, color: Color) !void {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| if (record.kind == .glyph) {
        try testing.expectEqual(color, record.color);
        count += 1;
    };
    try testing.expectEqual(2, count);
}

/// Expects the inner box of `Hovered` under `sheet` to have the background
/// `rest` while nothing hovers the outer one and `hovered` while the
/// pointer is over it, with no run of the body.
fn expectFollowed(sheet: []const u8, rest: Color, hovered: Color) !void {
    errdefer std.debug.print("{s}\n", .{sheet});
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
    const inner: Tape.Id = .named("inner");
    try testing.expectEqual(rest, computed(&driver.window, inner).background);
    for (0..2) |_| {
        try driver.moveTo(.{ .x = 10, .y = 5 });
        try harness.advance(.zero);
        try testing.expectEqual(hovered, computed(&driver.window, inner).background);
        try driver.moveTo(.{ .x = 300, .y = 200 });
        try harness.advance(.zero);
        try testing.expectEqual(rest, computed(&driver.window, inner).background);
    }
    try testing.expectEqual(1, renders);
}

test "an element that inherits a color follows a state of the one around it" {
    try expectFollowed(
        \\.outer { width: 100px; height: 50px; background-color: #ff0000 }
        \\.outer:hover { background-color: #0000ff }
        \\.middle, .inner { background-color: inherit }
    , .rgb(0xff0000), .rgb(0x0000ff));
}

test "an element that inherits currentcolor follows a state that changes the color of one around it" {
    try expectFollowed(
        \\.outer { width: 100px; height: 50px; color: #ff0000; background-color: currentcolor }
        \\.outer:hover { color: #0000ff }
        \\.middle, .inner { background-color: inherit }
    , .rgb(0xff0000), .rgb(0x0000ff));
}

test "an element follows a state from a color to currentcolor past one that looks the same in both" {
    try expectFollowed(
        \\.outer { width: 100px; height: 50px; color: #ff0000; background-color: #ff0000 }
        \\.outer:hover { background-color: currentcolor }
        \\.middle { background-color: inherit }
        \\.inner { color: #008000; background-color: inherit }
    , .rgb(0xff0000), .rgb(0x008000));
}

test "a box that draws in the color of one around it follows a state that changes the color" {
    const rest: Color = .rgb(0xff0000);
    const hovered: Color = .rgb(0x0000ff);
    try expectFollowed(
        \\.outer { width: 100px; height: 50px; color: #ff0000 }
        \\.outer:hover { color: #0000ff }
        \\.inner { background-color: currentcolor }
    , rest, hovered);
    // The rule that names the color applies only in the state.
    try expectFollowed(
        \\.outer { width: 100px; height: 50px; color: #ff0000 }
        \\.outer:hover { color: #0000ff }
        \\.outer .inner { background-color: #ff0000 }
        \\.outer:hover .inner { background-color: currentcolor }
    , rest, hovered);
    try expectFollowed(
        \\.outer { --ink: currentcolor; width: 100px; height: 50px; color: #ff0000 }
        \\.outer:hover { color: #0000ff }
        \\.inner { background-color: var(--ink) }
    , rest, hovered);
}

test "a transition of the color that a hover sets moves the texts of an element that draws no look" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Labeled, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.label { width: 100px; height: 40px; font-size: 10px; color: #ff0000; transition: color 1s linear }
        \\.label:hover { color: #0000ff }
        \\.mark { width: 5px; height: 5px; background-color: currentcolor }
    });
    try expectGlyphs(driver, .rgb(0xff0000));
    try driver.hover(.{ .id = .named("label") });
    try harness.advance(.zero);
    try expectGlyphs(driver, .rgb(0xff0000));
    try harness.advance(.fromMilliseconds(500));
    try expectGlyphs(driver, .rgb(0x800080));
    try driver.leave();
    try harness.advance(.fromMilliseconds(250));
    try expectGlyphs(driver, .rgb(0xbf0040));
    try harness.advance(.fromMilliseconds(250));
    try expectGlyphs(driver, .rgb(0xff0000));
    try testing.expectEqual(1, renders);
}

/// The quad of the label of `Labeled`.
fn labelQuad(driver: *const Harness.Driver) !@import("../../scene.zig").Record {
    const found = try driver.find(.{ .id = .named("label") });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, found.rect)) return record;
    }
    return error.TestUnexpectedResult;
}

test "a transition of the color moves the background and the border that an element draws in it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const red: Color = .rgb(0xff0000);
    const half: Color = .rgb(0x800080);
    const white: Color = .rgb(0xffffff);
    const cases = [_]struct { rules: []const u8, background: Color, border: Color }{
        .{ .rules = "background-color: #ffffff; border: 2px solid; transition: color 1s linear", .background = white, .border = half },
        .{ .rules = "background-color: currentcolor; border: 2px solid #ff0000; transition: color 1s linear", .background = half, .border = red },
        // `currentcolor` does not change, so its own transition moves nothing.
        .{ .rules = "background-color: #ffffff; border-width: 2px; border-style: solid; transition: border-color 4s linear, color 1s linear", .background = white, .border = half },
    };
    // An element with a box inside follows the state, and one with a text
    // alone draws a look.
    for ([_]bool{ true, false }) |has_mark| for (cases) |case| {
        errdefer std.debug.print("{s} {}\n", .{ case.rules, has_mark });
        var renders: u32 = 0;
        var buffer: [256]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".label {{ width: 100px; height: 40px; font-size: 10px; color: #ff0000; {s} }} .label:hover {{ color: #0000ff }}", .{case.rules});
        const driver = try harness.openWindow(Labeled, .{ .renders = &renders, .has_mark = has_mark }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        try driver.hover(.{ .id = .named("label") });
        try harness.advance(.zero);
        try testing.expectEqual(if (std.meta.eql(case.border, half)) red else case.border, (try labelQuad(driver)).border_color);
        try harness.advance(.fromMilliseconds(500));
        try expectGlyphs(driver, half);
        try testing.expectEqual(case.background, (try labelQuad(driver)).color);
        try testing.expectEqual(case.border, (try labelQuad(driver)).border_color);
        try driver.leave();
        try harness.advance(.fromMilliseconds(500));
        try expectGlyphs(driver, red);
        try testing.expectEqual(if (std.meta.eql(case.background, half)) red else case.background, (try labelQuad(driver)).color);
        try testing.expectEqual(red, (try labelQuad(driver)).border_color);
        try testing.expectEqual(1, renders);
    };
}

test "a look colors the boxes inside an element only in a sheet whose boxes draw in no color of theirs" {
    const cases = [_]struct { sheet: []const u8, is_short: bool }{
        .{ .sheet = ".a:hover { color: red } .b { border: 1px solid blue; box-shadow: 0 0 2px blue; outline: 1px solid blue }", .is_short = false },
        .{ .sheet = ".a:hover { color: red } .b { border: none } .b { color: currentcolor }", .is_short = false },
        .{ .sheet = ".a:hover { color: red } .b { box-shadow: none; outline: none }", .is_short = false },
        .{ .sheet = ".a { color: red } .b { background: currentcolor }", .is_short = false },
        .{ .sheet = ".a:hover { color: red } .b { background: currentcolor }", .is_short = true },
        .{ .sheet = ".a:hover { color: red } .b { border: 1px solid }", .is_short = true },
        .{ .sheet = ".a:hover { color: red } .b { border-width: 1px }", .is_short = true },
        .{ .sheet = ".a:hover { color: red } .b { box-shadow: 0 0 2px }", .is_short = true },
        .{ .sheet = ".a:hover { color: red } .b { outline: 1px solid }", .is_short = true },
        .{ .sheet = ".a:hover { color: red } .b { --ink: currentcolor }", .is_short = true },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.sheet});
        var window = try open(&handed, case.sheet);
        defer window.deinit();
        try testing.expectEqual(case.is_short, window.core.styles.?.rules.states_ink);
    }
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

test "-webkit-text-fill-color colors a text in place of color, which currentcolor still reads (compat §3.6)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inherits"), .classes = classes(&.{"blue"}) }, .text = "a" },
        .{ .box = .{ .id = .named("resets"), .classes = classes(&.{ "blue", "resets" }) }, .text = "b" },
    } };
    const sheet = ".outer { color: #ff0000; -webkit-text-fill-color: #00ff00 } .blue { color: #0000ff; background-color: currentcolor }\n";
    var window = try open(&root, sheet ++ ".resets { -webkit-text-fill-color: currentcolor }");
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x00ff00), textColor(&window, .named("inherits")));
    try testing.expectEqual(Color.rgb(0x0000ff), computed(&window, .named("inherits")).background);
    try testing.expectEqual(Color.rgb(0x0000ff), textColor(&window, .named("resets")));
    // A transition of `color` leaves alone a text whose color is its own.
    const texts = window.core.views.items(.tape)[Core.root].texts.items;
    try testing.expectEqual(Tape.own_color, texts[0].color_source);
    try testing.expect(texts[1].color_source != Tape.own_color);

    try window.setSheet(sheet ++ ".blue { -webkit-text-fill-color: transparent }", null);
    try window.frame();
    try testing.expectEqual(Color.transparent, textColor(&window, .named("inherits")));
    try window.setSheet(".blue { color: #0000ff }", null);
    try window.frame();
    try testing.expectEqual(Color.rgb(0x0000ff), textColor(&window, .named("inherits")));
}
