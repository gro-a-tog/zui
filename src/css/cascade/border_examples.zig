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

test "the width of a border, an outline and a column rule is a whole number of device pixels (css-values-4 §snap-a-length-as-a-border-width)" {
    const root = comptime boxes(&.{ "thin", "mixed", "computed", "ruled", "none" });
    var window = try open(&root,
        \\:root { --thin: 0.3px; --wide: 2.9px }
        \\.thin { border: 0.3px solid; outline: 2.5px solid }
        \\.mixed { border-style: solid; border-width: 1px 1.9px 2.1px 3px; padding: 0.5px }
        \\.computed { border: var(--thin) solid; border-left-width: var(--wide); outline: var(--wide) solid }
        \\.ruled { columns: 2; column-rule: 1.7px solid }
        \\.none { border: 0.3px none }
    );
    defer window.deinit();
    const Expected = struct { f32, Edges, Edges, Edges, f32, f32 };
    for ([_]Expected{
        .{ 1, .all(1), .{ .top = 1, .right = 1, .bottom = 2, .left = 3 }, .{ .top = 1, .right = 1, .bottom = 1, .left = 2 }, 2, 1 },
        .{ 2, .all(0.5), .{ .top = 1, .right = 1.5, .bottom = 2, .left = 3 }, .{ .top = 0.5, .right = 0.5, .bottom = 0.5, .left = 2.5 }, 2.5, 1.5 },
        // A pixel and a half of the screen for each pixel takes a line of one
        // pixel to one of the screen's.
        .{ 1.5, .all(2.0 / 3.0), .{ .top = 2.0 / 3.0, .right = 4.0 / 3.0, .bottom = 2, .left = 8.0 / 3.0 }, .{ .top = 2.0 / 3.0, .right = 2.0 / 3.0, .bottom = 2.0 / 3.0, .left = 8.0 / 3.0 }, 2, 4.0 / 3.0 },
        .{ 1, .all(1), .{ .top = 1, .right = 1, .bottom = 2, .left = 3 }, .{ .top = 1, .right = 1, .bottom = 1, .left = 2 }, 2, 1 },
    }) |expected| {
        const scale, const thin, const mixed, const from_customs, const outline, const rule = expected;
        errdefer std.debug.print("at scale {d}\n", .{scale});
        try window.dispatch(.{ .resize = .{ .size = window.core.scene.viewport, .scale = scale } });
        try window.frame();
        const tape = &window.core.views.items(.tape)[Core.root];
        try testing.expectEqual(1, tape.rare_layouts.items.len);
        try expectWidths(thin, computed(&window, .named("thin")).border_widths);
        try expectWidths(mixed, computed(&window, .named("mixed")).border_widths);
        try expectWidths(from_customs, computed(&window, .named("computed")).border_widths);
        try testing.expectApproxEqAbs(outline, computed(&window, .named("thin")).rare(.layers).outline_width, 1e-5);
        try testing.expectApproxEqAbs(rule, tape.lengthsOf(&tape.rare_layouts.items[0]).?.gap_rules.?.column.widths.at(0, 1), 1e-5);
        try testing.expectEqual(Edges{}, computed(&window, .named("none")).border_widths);
    }
}

test "a sheet of whole widths snaps them only at a fractional scale, and those of a custom property at any (css-values-4 §snap-a-length-as-a-border-width)" {
    const root = comptime boxes(&.{ "whole", "custom" });
    var window = try open(&root,
        \\:root { --wide: 1.6px }
        \\.whole { border: 1px solid }
        \\.custom { border: var(--wide) solid }
    );
    defer window.deinit();
    for ([_]struct { f32, f32, f32 }{ .{ 1, 1, 1 }, .{ 1.5, 2.0 / 3.0, 4.0 / 3.0 }, .{ 2, 1, 1.5 } }) |expected| {
        const scale, const whole, const custom = expected;
        errdefer std.debug.print("at scale {d}\n", .{scale});
        try window.dispatch(.{ .resize = .{ .size = window.core.scene.viewport, .scale = scale } });
        try window.frame();
        try testing.expectEqual(scale == 1.5, window.core.styles.?.rules.snaps_lines);
        try expectWidths(.all(whole), computed(&window, .named("whole")).border_widths);
        try expectWidths(.all(custom), computed(&window, .named("custom")).border_widths);
    }
}

/// Compares two sets of widths, which a division by the scale rounds.
fn expectWidths(expected: Edges, actual: Edges) !void {
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        try testing.expectApproxEqAbs(@field(expected, side), @field(actual, side), 1e-5);
    }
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

test "a side inherits the width that a rule gives a side of no style (css-borders-4 §border-width)" {
    const child: Element = .{ .box = .{ .id = .named("child"), .classes = classes(&.{"child"}) } };
    const middle: Element = .{ .box = .{ .classes = classes(&.{"middle"}) }, .children = &.{child} };
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"root"}) }, .children = &.{middle} }} };
    var window = try open(&root,
        \\.root { font-size: 10px; border-style: none; border-width: 2em 7px 0; border-left: 5px dashed }
        \\.middle, .child { border-width: inherit }
        \\.middle { border-style: hidden }
        \\.child { font-size: 20px; border-style: solid; border-bottom-width: 1px }
    );
    defer window.deinit();
    try testing.expectEqual(Edges{ .top = 20, .right = 7, .bottom = 1, .left = 5 }, computed(&window, .named("child")).border_widths);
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

test "a side that names no color resets the one of a weaker border-color (css-backgrounds-3 §border-shorthands)" {
    const names = [_][]const u8{ "px", "em", "start", "initial", "whole", "back" };
    const root = comptime boxes(&names);
    var window = try open(&root,
        \\.px, .em, .start, .initial, .whole, .back { color: green; border: 2px solid red }
        \\.px { border-top: solid 10px }
        \\.em { border-top: solid 1em }
        \\.start { border-block-start: solid 1em }
        \\.initial { border-top-color: initial }
        \\.whole { border: solid 4px }
        \\.back { border-top: solid 10px; border-color: blue }
    );
    defer window.deinit();
    const green: Color = .rgb(0x008000);
    const red: Color = .rgb(0xff0000);
    inline for (names[0..4]) |name| {
        const colors = if (decorOf(&window, .named(name))) |decor| decor.effect.border_colors else null;
        try testing.expectEqual(style.BorderColors{ .top = green, .right = red, .bottom = red, .left = red }, colors);
    }
    // One color for all sides needs no colors of the sides.
    try testing.expectEqual(green, computed(&window, .named("whole")).border_color);
    try testing.expectEqual(null, decorOf(&window, .named("whole")));
    try testing.expectEqual(Color.rgb(0x0000ff), computed(&window, .named("back")).border_color);
    try testing.expectEqual(null, decorOf(&window, .named("back")));
}

test "a side that is none, or whose color is the border's, takes no decor of its own" {
    const names = [_][]const u8{ "left", "wide", "both" };
    const root = comptime boxes(&names);
    var window = try open(&root,
        \\.left, .wide, .both { color: green; border: 1px solid }
        \\.left { border-left: none }
        \\.wide { border-top: 3px solid }
        \\.both { border: solid 1px red; border-left: none; border-right: none }
    );
    defer window.deinit();
    inline for (names) |name| try testing.expectEqual(null, decorOf(&window, .named(name)));
}

test "a border color that the body attaches is every side's, over a side the sheet colors" {
    const attached = comptime fields: {
        var fields: style.Box.Attached = .empty;
        fields.set(style.Box.attachedBit("border.color").?);
        break :fields fields;
    };
    inline for (.{ Color.rgb(0x0000ff), Color.transparent }) |color| {
        const root: Element = .{ .children = &.{
            .{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}), .border = .{ .color = color }, .attached = attached } },
        } };
        var window = try open(&root, ".box { border: 2px solid; border-top: 3px solid; border-left-color: red }");
        defer window.deinit();
        try testing.expectEqual(color, computed(&window, .named("box")).border_color);
        try testing.expectEqual(null, decorOf(&window, .named("box")));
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
