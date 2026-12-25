//! The widths and styles of a border as css-backgrounds-3 §borders computes
//! them, as computed-style tests through a window styled by a sheet read at
//! run time.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Color = geometry.Color;
const Edges = geometry.Edges;
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;

/// A root with one child of each class of `names`, whose id is its name.
fn boxes(comptime names: []const []const u8) Element {
    comptime var children: [names.len]Element = undefined;
    inline for (&children, names) |*child, name| child.* = .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) } };
    const all = children;
    return .{ .children = &all };
}

/// The decor that the sheet left the element named `id`, or null for none.
fn decorOf(window: *const TestWindow, id: Tape.Id) ?Tape.Decor {
    const tape = &window.core.views.items(.tape)[Core.root];
    return tape.decors.items[tape.decorOf(examples.find(window, id)) orelse return null];
}

test "thin, medium and thick are widths, and medium is the one left out (css-backgrounds-3 §border-width)" {
    const root = comptime boxes(&.{ "thin", "thick", "widths", "side", "plain", "bare", "color" });
    var window = try open(&root,
        \\.thin { border: thin solid }
        \\.thick { border: solid THICK blue }
        \\.widths { border-width: thin medium thick 2px }
        \\.side { border-left: dotted; border-top: 2px none; border-right-width: thick }
        \\.plain { border: solid }
        \\.bare { border: none }
        \\.color { border: blue }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(1), computed(&window, .named("thin")).border_widths);
    try testing.expectEqual(Edges.all(5), computed(&window, .named("thick")).border_widths);
    try testing.expectEqual(Color.rgb(0x0000ff), computed(&window, .named("thick")).border_color);
    try testing.expectEqual(Edges{ .top = 1, .right = 3, .bottom = 5, .left = 2 }, computed(&window, .named("widths")).border_widths);
    try testing.expectEqual(Edges{ .top = 0, .right = 5, .bottom = 0, .left = 3 }, computed(&window, .named("side")).border_widths);
    try testing.expectEqual(Edges.all(3), computed(&window, .named("plain")).border_widths);
    try testing.expectEqual(Edges.all(0), computed(&window, .named("bare")).border_widths);
    try testing.expectEqual(Edges.all(0), computed(&window, .named("color")).border_widths);
}

test "a side of no style has no width, and takes its width back with a style (css-backgrounds-3 §border-width)" {
    const root = comptime boxes(&.{ "none", "hidden", "back", "kept", "shorthand" });
    var window = try open(&root,
        \\.none { border-width: 4px; border-style: none solid }
        \\.hidden { border-left-style: hidden; border-left-width: 4px }
        \\#back { border: none } #back { border-top-style: dashed }
        \\#kept { border: 7px none } #kept { border-style: solid }
        \\#shorthand { border: none } #shorthand { border-width: 2px }
    );
    defer window.deinit();
    try testing.expectEqual(Edges{ .right = 4, .left = 4 }, computed(&window, .named("none")).border_widths);
    try testing.expectEqual(Edges{}, computed(&window, .named("hidden")).border_widths);
    try testing.expectEqual(Edges{ .top = 3 }, computed(&window, .named("back")).border_widths);
    try testing.expectEqual(Edges.all(7), computed(&window, .named("kept")).border_widths);
    try testing.expectEqual(Edges.all(0), computed(&window, .named("shorthand")).border_widths);
}

test "a style whose width no rule sets draws medium, and an explicit 0 stays 0 (css-backgrounds-3 §border-width)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("alone"), .classes = classes(&.{"alone"}) } },
        .{ .box = .{ .id = .named("zero"), .classes = classes(&.{"zero"}) } },
        .{ .box = .{ .id = .named("other"), .classes = classes(&.{ "narrow", "alone" }) } },
        .{ .box = .{ .id = .named("initial"), .classes = classes(&.{"initial"}) } },
        .{ .box = .{ .id = .named("own"), .classes = classes(&.{"alone"}), .border = .{ .widths = .all(1) } } },
        .{ .box = .{ .id = .named("off"), .classes = classes(&.{"off"}) } },
    } };
    var window = try open(&root,
        \\.alone { border-style: dashed }
        \\.zero { border-width: 0; border-style: solid }
        \\.narrow { border-width: 2px }
        \\.initial { border-width: 9px; border-top-style: solid; border-top-width: initial }
        \\.off { border-style: none }
    );
    defer window.deinit();
    try testing.expectEqual(Edges.all(3), computed(&window, .named("alone")).border_widths);
    try testing.expectEqual(style.BorderStyle.dashed, computed(&window, .named("alone")).border_top_style);
    try testing.expectEqual(Edges.all(0), computed(&window, .named("zero")).border_widths);
    try testing.expectEqual(Edges.all(2), computed(&window, .named("other")).border_widths);
    try testing.expectEqual(3, computed(&window, .named("initial")).border_widths.top);
    try testing.expectEqual(Edges.all(1), computed(&window, .named("own")).border_widths);
    try testing.expectEqual(Edges.all(0), computed(&window, .named("off")).border_widths);
}

test "a side of no style draws nothing, so an element whose sides have none keeps no decor" {
    const root = comptime boxes(&.{ "none", "dashed" });
    var window = try open(&root,
        \\.none { border: none }
        \\.dashed { border: 2px dashed; border-top: none }
    );
    defer window.deinit();
    try testing.expect(decorOf(&window, .named("none")) == null);
    const styles = decorOf(&window, .named("dashed")).?.effect.border_styles;
    try testing.expectEqual(style.BorderStyle.solid, styles.top);
    try testing.expectEqual(style.BorderStyle.dashed, styles.left);
}

test "an outline that names no color takes the element's own (css-ui-4 §outline-color)" {
    const root = comptime boxes(&.{ "plain", "auto", "clear", "blue" });
    var window = try open(&root,
        \\div, .plain, .auto { color: #ff0000 }
        \\.plain { outline: solid }
        \\.auto { outline: 2px solid blue; outline-color: auto }
        \\.clear { color: transparent; outline: solid }
        \\.blue { outline: solid #0000ff }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0xff0000), decorOf(&window, .named("plain")).?.effect.outline.?.color);
    try testing.expectEqual(Color.rgb(0xff0000), decorOf(&window, .named("auto")).?.effect.outline.?.color);
    try testing.expectEqual(0, decorOf(&window, .named("clear")).?.effect.outline.?.color.a);
    try testing.expectEqual(Color.rgb(0x0000ff), decorOf(&window, .named("blue")).?.effect.outline.?.color);
}

test "an outline inset by its own width follows the width that wins (css-ui-4 §outline-offset)" {
    const root = comptime boxes(&.{ "inset", "wide", "child", "back" });
    var window = try open(&root,
        \\div, .inset, .wide, .child, .back { outline: 3px solid; outline-offset: inset }
        \\.wide { outline-width: 8px }
        \\.child { outline-offset: inherit; outline-width: 5px }
        \\.back { outline-offset: -1em; font-size: 10px }
    );
    defer window.deinit();
    inline for (.{ "inset", "wide", "child", "back" }, [_]f32{ -3, -8, 0, -10 }) |name, offset| {
        try testing.expectEqual(offset, decorOf(&window, .named(name)).?.effect.outline.?.offset);
    }
}

test "a border that inherits currentcolor takes the element's own color (css-color-4 §resolving-other-colors)" {
    const inner: Element = .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) } };
    const other: Element = .{ .box = .{ .id = .named("other"), .classes = classes(&.{"inner"}) } };
    const unset: Element = .{ .box = .{ .id = .named("unset"), .classes = classes(&.{"inner"}) } };
    const one: Element = .{ .box = .{ .id = .named("one"), .classes = classes(&.{"inner"}) } };
    const reset: Element = .{ .box = .{ .id = .named("reset"), .classes = classes(&.{"inner"}) } };
    const stated: Element = .{ .box = .{ .id = .named("stated"), .classes = classes(&.{"inner"}) } };
    const root: Element = .{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"current"}) }, .children = &.{inner} },
        .{ .box = .{ .classes = classes(&.{"red"}) }, .children = &.{other} },
        .{ .box = .{ .classes = classes(&.{"text"}) }, .children = &.{unset} },
        .{ .box = .{ .classes = classes(&.{ "red", "reset" }) }, .children = &.{reset} },
        .{ .box = .{ .classes = classes(&.{"one"}) }, .children = &.{one} },
        .{ .box = .{ .classes = classes(&.{"stated"}) }, .children = &.{stated} },
    } };
    var window = try open(&root,
        \\.current { color: #ff0000; border: 1px solid currentcolor }
        \\.red { color: #ff0000; border: 1px solid #ff0000 }
        \\.text { color: #ff0000 }
        \\.reset { border: none }
        \\.one { color: #ff0000; border: 1px solid }
        \\.stated { color: #ff0000; border: 1px solid }
        \\.stated:hover { border-color: #0000ff }
        \\.inner { color: #008000; border-style: solid; border-color: inherit }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x008000), computed(&window, .named("inner")).border_color);
    try testing.expectEqual(Color.rgb(0xff0000), computed(&window, .named("other")).border_color);
    try testing.expectEqual(Color.rgb(0x008000), computed(&window, .named("unset")).border_color);
    try testing.expectEqual(Color.rgb(0x008000), computed(&window, .named("reset")).border_color);
    try testing.expectEqual(Color.rgb(0x008000), computed(&window, .named("one")).border_color);
    // The rule of a state that the element around it is not in names none.
    try testing.expectEqual(Color.rgb(0x008000), computed(&window, .named("stated")).border_color);
    // A side that inherits holds a color of its own, which draws over the
    // element's.
    for ([_]Tape.Id{ .named("inner"), .named("unset"), .named("reset"), .named("one") }) |id| {
        const inherited = computed(&window, id);
        try testing.expectEqual(Color.rgb(0x008000), inherited.border_top_color orelse inherited.border_color);
    }
}
