//! Tests of the style that the transitions of an element start from where it had
//! none before (css-transitions-2 §defining-before-change-style).

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const examples = @import("examples.zig");
const stepTo = @import("font_size_examples.zig").stepTo;
const expectShown = @import("value_motion_examples.zig").expectShown;
const Style = @import("Style.zig");
const Color = geometry.Color;
const Element = examples.Element;

/// A box named `name` with the classes of `names`, which holds a text beside
/// `children`.
fn box(comptime name: []const u8, comptime names: []const []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(names) }, .children = children, .text = "x" };
}

/// A window over a page that a test declares anew between two frames.
const Stage = struct {
    root: Element,
    /// Whether an event runs the body, before which the window keeps what the last
    /// one declared.
    is_event: bool = false,
    window: TestWindow = undefined,

    fn open(stage: *Stage, sheet: []const u8) !void {
        stage.window = try examples.open(&stage.root, sheet);
    }

    fn show(stage: *Stage, root: Element) !void {
        stage.root = root;
        if (stage.is_event) stage.window.core.allowKeep(Core.root);
        stage.window.invalidate();
        try stage.window.frame();
    }

    fn expectText(stage: *Stage, comptime name: []const u8, rgb: u24) !void {
        errdefer std.debug.print("the text of {s}\n", .{name});
        try expectColor(rgb, examples.textColor(&stage.window, .named(name)));
    }

    fn expectBackground(stage: *Stage, comptime name: []const u8, rgb: u24) !void {
        errdefer std.debug.print("the background of {s}\n", .{name});
        try expectColor(rgb, examples.computed(&stage.window, .named(name)).background);
    }

    fn expect(stage: *Stage, comptime name: []const u8, property: Style.Property, value: Style.Value) !void {
        errdefer std.debug.print("{t} of {s}\n", .{ property, name });
        try expectShown(&stage.window, .named(name), property, value);
    }

    fn isMoving(stage: *const Stage) bool {
        return stage.window.core.styles.?.isMovingCustoms();
    }
};

fn expectColor(rgb: u24, shown: Color) !void {
    const expected: Color = .rgb(rgb);
    errdefer std.debug.print("{any} is not {any}\n", .{ shown, expected });
    inline for (.{ "r", "g", "b", "a" }) |channel| {
        try testing.expect(@abs(@as(i16, @field(expected, channel)) - @field(shown, channel)) <= 1);
    }
}

/// Half way in its first frame, and there for as long as a test looks.
const half = "100s steps(2, start)";

test "@starting-style cascades as other rules do, and inherits from the after-change style around it (WPT starting-style-cascade)" {
    @setEvalBranchQuota(20_000);
    const sheet = ".moves { transition: color " ++ half ++ " }" ++
        \\.hidden { display: none }
        \\@starting-style { #t1 { color: red } }
        \\#t1 { color: green }
        \\@starting-style { .moves#t2 { color: lime } }
        \\#t2 { color: green }
        \\#t3 { color: green }
        \\@starting-style { #t3 { color: red } }
        \\#t3 > .in { color: green }
        \\#t4 { color: green }
        \\#t4.hidden { color: red }
        \\#t4 > .in { color: lime }
        \\@starting-style { #t4 > .in { color: inherit } }
        \\#t5 { color: green }
        \\@starting-style { #t5 { color: black } }
        \\#t5 > .in { color: lime }
        \\@starting-style { #t5 > .in { color: inherit } }
        \\#t6 { color: green }
        \\@starting-style { #t6 { color: black } }
        \\#t6 .in { color: lime }
        \\@starting-style { #t6 .in { color: inherit } }
    ;
    for ([_]bool{ false, true }) |is_event| {
        errdefer std.debug.print("event {}\n", .{is_event});
        var stage: Stage = .{ .is_event = is_event, .root = comptime .{ .children = &.{
            box("t1", &.{ "hidden", "moves" }, &.{}),
            box("t2", &.{ "hidden", "moves" }, &.{}),
            box("t3", &.{"hidden"}, &.{box("t3-in", &.{ "in", "moves" }, &.{})}),
            box("t4", &.{"hidden"}, &.{box("t4-in", &.{ "in", "moves" }, &.{})}),
            box("t5", &.{ "hidden", "moves" }, &.{box("t5-in", &.{ "in", "moves" }, &.{})}),
            box("t6", &.{ "hidden", "moves" }, &.{box("t6-mid", &.{}, &.{box("t6-in", &.{ "in", "moves" }, &.{})})}),
        } } };
        try stage.open(sheet);
        defer stage.window.deinit();
        try stage.show(comptime .{ .children = &.{
            box("t1", &.{"moves"}, &.{}),
            box("t2", &.{"moves"}, &.{}),
            box("t3", &.{}, &.{box("t3-in", &.{ "in", "moves" }, &.{})}),
            box("t4", &.{}, &.{box("t4-in", &.{ "in", "moves" }, &.{})}),
            box("t5", &.{"moves"}, &.{box("t5-in", &.{ "in", "moves" }, &.{})}),
            box("t6", &.{"moves"}, &.{box("t6-mid", &.{}, &.{box("t6-in", &.{ "in", "moves" }, &.{})})}),
        } });
        try stage.expectText("t1", 0x008000);
        try stage.expectText("t2", 0x00c000);
        try stage.expectText("t3-in", 0x008000);
        try stage.expectText("t4", 0x008000);
        try stage.expectText("t4-in", 0x00c000);
        try stage.expectText("t5", 0x004000);
        try stage.expectText("t5-in", 0x00c000);
        try stage.expectText("t6", 0x004000);
        try stage.expectText("t6-mid", 0x004000);
        try stage.expectText("t6-in", 0x00c000);
    }
}

test "revert-layer in @starting-style rolls back to what such a rule declares in a layer below (WPT starting-style-revert-layer-cascade)" {
    var stage: Stage = .{ .root = comptime .{ .children = &.{ box("t1", &.{ "hidden", "moves" }, &.{}), box("t2", &.{ "hidden", "moves" }, &.{}) } } };
    try stage.open(".moves { transition: color " ++ half ++ " }" ++
        \\.hidden { display: none }
        \\@layer t1-base, t1-override;
        \\@layer t1-base { @starting-style { #t1 { color: rgb(0, 0, 255) } } }
        \\@layer t1-override { #t1 { color: rgb(0, 128, 0) } @starting-style { #t1 { color: revert-layer } } }
        \\@layer t2-base, t2-mid, t2-top;
        \\@layer t2-base { @starting-style { #t2 { color: rgb(0, 0, 255) } } }
        \\@layer t2-mid { @starting-style { #t2 { color: revert-layer } } }
        \\@layer t2-top { #t2 { color: rgb(0, 128, 0) } @starting-style { #t2 { color: revert-layer } } }
    );
    defer stage.window.deinit();
    try stage.show(comptime .{ .children = &.{ box("t1", &.{"moves"}, &.{}), box("t2", &.{"moves"}, &.{}) } });
    try stage.expectText("t1", 0x004080);
    try stage.expectText("t2", 0x004080);
}

test "an element and its ::before start from @starting-style at first, out of display: none and put in again (WPT starting-style-rule-basic, starting-style-rule-pseudo-elements)" {
    for ([_][]const u8{ "", "::before" }) |pseudo| {
        errdefer std.debug.print("#target{s}\n", .{pseudo});
        var buffer: [512]u8 = undefined;
        var stage: Stage = .{ .root = comptime .{ .children = &.{box("target", &.{}, &.{})} } };
        try stage.open(try std.mem.print(&buffer,
            \\#target{0s} {{ transition: background-color {1s}, color {1s}; color: green; background-color: white; content: ""; display: block }}
            \\@starting-style {{ #target{0s} {{ background-color: black }} }}
            \\#target.red{0s} {{ background-color: red }}
            \\#target.hidden {{ display: none }}
        , .{ pseudo, half }));
        defer stage.window.deinit();
        const Shown = struct {
            fn expect(window: *TestWindow, is_inside: bool, rgb: u24) !void {
                const tape = &window.core.views.items(.tape)[Core.root];
                const target = examples.find(window, .named("target"));
                // An element that is not displayed makes no box.
                const node = if (is_inside) Tape.generatedBoxes(tape.nodes.slice(), target)[0] orelse return else target;
                try expectColor(rgb, (try window.core.styles.?.declaredOf(tape, node)).background);
            }
        };
        const is_inside = pseudo.len != 0;
        try Shown.expect(&stage.window, is_inside, 0x808080);
        try stage.show(comptime .{ .children = &.{box("target", &.{ "red", "hidden" }, &.{})} });
        try Shown.expect(&stage.window, is_inside, 0xff0000);
        try stage.show(comptime .{ .children = &.{box("target", &.{"hidden"}, &.{})} });
        try Shown.expect(&stage.window, is_inside, 0xffffff);
        try stage.show(comptime .{ .children = &.{box("target", &.{}, &.{})} });
        try Shown.expect(&stage.window, is_inside, 0x808080);
        try stage.show(.{});
        try stage.show(comptime .{ .children = &.{box("target", &.{}, &.{})} });
        try Shown.expect(&stage.window, is_inside, 0x808080);
        if (!is_inside) try stage.expectText("target", 0x008000);
    }
}

test "a starting style with no display starts nothing (WPT starting-style-rule-none)" {
    var stage: Stage = .{ .root = comptime .{ .children = &.{box("target", &.{}, &.{})} } };
    try stage.open("@property --size { syntax: '<number>'; inherits: false; initial-value: 0 }" ++
        "#target { transition: background-color " ++ half ++ ", order " ++ half ++ ", font-size " ++ half ++ ", --size " ++ half ++ "; background-color: green; order: 4; font-size: 20px; --size: 4; flex-grow: var(--size) }" ++
        "@starting-style { #target { display: none; background-color: red; order: 0; font-size: 10px; --size: 0 } }");
    defer stage.window.deinit();
    try stage.expectBackground("target", 0x008000);
    try stage.expect("target", .order, .{ .integer = 4 });
    try stage.expect("target", .flex_grow, .{ .length = 4 });
    try testing.expectEqual(20, examples.inherited(&stage.window, .named("target")).size);
}

test "a rule of a size container starts an element by the size of the same frame (WPT starting-style-size-container)" {
    const sheet = "#target { transition: background-color " ++ half ++ "; background-color: lime; display: none }" ++
        \\#container { display: block; container-type: inline-size; width: 100px }
        \\#container.w250 { width: 250px }
        \\#container.w400 { width: 400px }
        \\#target.shown { display: block }
        \\@container (width > 300px) { @starting-style { #target { background-color: white } } }
        \\@container ((width > 200px) and (width < 300px)) {
        \\  #target { display: block }
        \\  @starting-style { #target { background-color: white } }
        \\}
        \\@container (width < 200px) { @starting-style { #target { background-color: red } } }
    ;
    const ends = comptime [_]Element{
        .{ .children = &.{box("container", &.{"w400"}, &.{box("target", &.{"shown"}, &.{})})} },
        .{ .children = &.{box("container", &.{"w250"}, &.{box("target", &.{}, &.{})})} },
    };
    for (ends, 0..) |end, i| {
        errdefer std.debug.print("test {d}\n", .{i});
        var stage: Stage = .{ .root = comptime .{ .children = &.{box("container", &.{}, &.{box("target", &.{}, &.{})})} } };
        try stage.open(sheet);
        defer stage.window.deinit();
        try stage.expectBackground("target", 0x00ff00);
        try stage.show(end);
        try stage.window.frame();
        try stage.expectBackground("target", 0x80ff80);
    }
}

test "a starting display is adjusted as another is, so that a part of a table that floats starts none (WPT starting-style-adjustment)" {
    var stage: Stage = .{ .root = comptime .{ .children = &.{box("target", &.{}, &.{})} } };
    try stage.open(
        \\#target { float: left; display: block; transition: display 1s step-end allow-discrete }
        \\@starting-style { #target { display: table-cell } }
    );
    defer stage.window.deinit();
    try testing.expect(!stage.window.core.styles.?.isMovingCustoms());
    try stage.expect("target", .display, .{ .display = .block });
}

test "keyframes and layers named inside @starting-style hold outside it (WPT starting-style-name-defining-rules)" {
    var stage: Stage = .{ .root = comptime .{ .children = &.{box("target", &.{}, &.{})} } };
    try stage.open(
        \\@starting-style { @keyframes anim { from { color: green } to { color: red } } @layer first; }
        \\@layer second { #target.not_start { background-color: green } }
        \\@layer first { #target.not_start { background-color: red } }
        \\#target.not_start { animation: anim 60s step-end }
    );
    defer stage.window.deinit();
    try stage.show(comptime .{ .children = &.{box("target", &.{"not_start"}, &.{})} });
    try stage.expectText("target", 0x008000);
    try stage.expectBackground("target", 0x008000);
}

/// Pages with one element, one that holds another, and none.
const one: Element = .{ .children = &.{box("a", &.{"a"}, &.{})} };
const two: Element = .{ .children = &.{box("up", &.{"up"}, &.{box("in", &.{"in"}, &.{})})} };
const nothing: Element = .{};

test "a rule inside @starting-style wins as its layer, its specificity, its order and its importance say, and no more (css-transitions-2 §defining-before-change-style)" {
    // What the element shows of `order` and `opacity` half way from 0, or at its
    // end where the starting rule loses.
    const cases = [_]struct { []const u8, bool }{
        .{ ".a { order: 8; opacity: 1 } @starting-style { .a { order: 0; opacity: 0 } }", true },
        .{ "@starting-style { .a { order: 0; opacity: 0 } } .a { order: 8; opacity: 1 }", false },
        .{ "@starting-style { .a { order: 0; opacity: 0 } } #a { order: 8; opacity: 1 }", false },
        .{ "@starting-style { #a { order: 0; opacity: 0 } } .a { order: 8; opacity: 1 }", true },
        .{ "@layer low { @starting-style { #a { order: 0; opacity: 0 } } } @layer high { .a { order: 8; opacity: 1 } }", false },
        .{ "@layer low { #a { order: 8; opacity: 1 } } @layer high { @starting-style { .a { order: 0; opacity: 0 } } }", true },
        .{ "@starting-style { .a { order: 0 !important; opacity: 0 !important } } #a { order: 8; opacity: 1 }", true },
        .{ ".a { order: 8 !important; opacity: 1 !important } @starting-style { #a { order: 0; opacity: 0 } }", false },
        // One that rolls back finds the rules inside `@starting-style` too.
        .{ ".a { order: 8; opacity: 1 } @starting-style { .a { order: 0; opacity: 0 } .a { order: revert-rule; opacity: revert-rule } }", true },
        .{ ".a { order: 8; opacity: 1 } @starting-style { .a { order: revert-rule; opacity: revert-rule } }", false },
        // The lowest layer wins among important ones (css-cascade-5 §layering).
        .{ "@layer low, high; @layer high { @starting-style { .a { order: 0 !important; opacity: 0 !important } } } @layer low { .a { order: 8 !important; opacity: 1 !important } }", false },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var stage: Stage = .{ .root = one };
        try stage.open(try std.mem.print(&buffer, "{s} .a {{ transition: order 1s linear, opacity 1s linear }}", .{case[0]}));
        defer stage.window.deinit();
        try stepTo(&stage.window, 500);
        try stage.expect("a", .order, .{ .integer = if (case[1]) 4 else 8 });
        try testing.expectApproxEqAbs(@as(f32, if (case[1]) 0.5 else 1), examples.computed(&stage.window, .named("a")).opacity, 0.001);
        try testing.expectEqual(case[1], stage.isMoving());
    }
}

test "a starting style inherits from where the element around it ends, one that comes with a starting style of its own too (css-transitions-2 §defining-before-change-style)" {
    const sheet =
        \\@property --size { syntax: "<number>"; inherits: true; initial-value: 0 }
        \\.up { font-size: 20px; line-height: 40px; order: 8; word-spacing: 6px; --share: 8; --size: 8; transition: all 1s linear }
        \\.in { font-size: 10px; order: 0; letter-spacing: 0px; word-spacing: 0px; line-height: 0px; flex-grow: 0; flex-shrink: 0; transition: all 1s linear }
        \\.gone { display: none }
        \\@starting-style {
        \\  .up { font-size: 0px; line-height: 0px; order: 0; word-spacing: 0px; --share: 0; --size: 0 }
        \\  .in { font-size: 1lh; line-height: inherit; order: inherit; letter-spacing: 1em; word-spacing: inherit; flex-grow: var(--share); flex-shrink: var(--size) }
        \\}
    ;
    // Both are new, or both leave `display: none` with the one around.
    for ([_]Element{ nothing, comptime .{ .children = &.{box("up", &.{ "up", "gone" }, &.{box("in", &.{"in"}, &.{})})} } }) |first| for ([_]bool{ false, true }) |is_event| {
        errdefer std.debug.print("{d} children, event {}\n", .{ first.children.len, is_event });
        var stage: Stage = .{ .root = first, .is_event = is_event };
        try stage.open(sheet);
        defer stage.window.deinit();
        try stage.show(two);
        try stepTo(&stage.window, 500);
        try stage.expect("up", .order, .{ .integer = 4 });
        try testing.expectApproxEqAbs(10, examples.inherited(&stage.window, .named("up")).size, 0.001);
        // From 40px, 40px, 8, 40px, 6px, 8 and 8.
        try testing.expectApproxEqAbs(25, examples.inherited(&stage.window, .named("in")).size, 0.001);
        try stage.expect("in", .line_height, .{ .length = 20 });
        try stage.expect("in", .order, .{ .integer = 4 });
        try stage.expect("in", .letter_spacing, .{ .word_spacing = .pixels(20) });
        try stage.expect("in", .word_spacing, .{ .word_spacing = .pixels(3) });
        try stage.expect("in", .flex_grow, .{ .length = 4 });
        try stage.expect("in", .flex_shrink, .{ .length = 4 });
    };
}

test "a starting style reads what the rules around it hand down, and none of theirs inside @starting-style" {
    var stage: Stage = .{ .root = two };
    try stage.open(
        \\.up, .in { display: grid }
        \\.up { justify-items: legacy left }
        \\.in { order: 8; justify-items: legacy; transition: order 1s linear, justify-items 1s allow-discrete }
        \\@starting-style { .up { justify-items: legacy right } .in { order: 0 } }
    );
    defer stage.window.deinit();
    try stage.expect("in", .order, .{ .integer = 0 });
    const shown = examples.computed(&stage.window, .named("in")).get(.justify_items);
    try stepTo(&stage.window, 1000);
    try stage.expect("in", .order, .{ .integer = 8 });
    try stage.expect("in", .justify_items, shown);
}

test "an element that was there starts from what it showed, also where a rule inside @starting-style comes to match it (css-transitions-2 §defining-before-change-style)" {
    for ([_]bool{ false, true }) |is_event| {
        errdefer std.debug.print("event {}\n", .{is_event});
        var stage: Stage = .{ .root = one, .is_event = is_event };
        try stage.open(
            \\.a { order: 0; opacity: 0; font-size: 0px; transition: all 1s linear }
            \\.on { order: 8; opacity: 1; font-size: 8px }
            \\@starting-style { .on { order: 4; opacity: 0.5; font-size: 4px } }
        );
        defer stage.window.deinit();
        try stage.show(comptime .{ .children = &.{box("a", &.{ "a", "on" }, &.{})} });
        try stepTo(&stage.window, 500);
        try stage.expect("a", .order, .{ .integer = 4 });
        try testing.expectApproxEqAbs(0.5, examples.computed(&stage.window, .named("a")).opacity, 0.001);
        try testing.expectApproxEqAbs(4, examples.inherited(&stage.window, .named("a")).size, 0.001);
        try testing.expectEqual(0, stage.window.core.styles.?.starting.count);
        // A sheet read anew changes nothing of that.
        try stepTo(&stage.window, 1000);
        _ = try stage.window.setSheet(".a { order: 2; transition: order 1s linear } @starting-style { .a { order: 0 } }", null);
        try stage.window.frame();
        try stepTo(&stage.window, 1500);
        try stage.expect("a", .order, .{ .integer = 5 });
    }
}

test "an element that was there and gains its first transition in a render starts nothing from @starting-style" {
    for ([_]bool{ false, true }) |is_event| {
        errdefer std.debug.print("event {}\n", .{is_event});
        var stage: Stage = .{ .root = one, .is_event = is_event };
        try stage.open(
            \\.a { order: 0; opacity: 0; font-size: 0px }
            \\.on { order: 8; opacity: 1; font-size: 8px; transition: all 1s linear }
            \\@starting-style { .on { order: 4; opacity: 0.5; font-size: 4px } }
        );
        defer stage.window.deinit();
        try stage.show(comptime .{ .children = &.{box("a", &.{ "a", "on" }, &.{})} });
        try stepTo(&stage.window, 500);
        try stage.expect("a", .order, .{ .integer = 4 });
        try testing.expectApproxEqAbs(0.5, examples.computed(&stage.window, .named("a")).opacity, 0.001);
        try testing.expectApproxEqAbs(4, examples.inherited(&stage.window, .named("a")).size, 0.001);
    }
}

test "every property starts anew each time an element comes back, in the middle of its way out of sight too" {
    var stage: Stage = .{ .root = one };
    try stage.open(
        \\@property --size { syntax: "<number>"; inherits: false; initial-value: 0 }
        \\.a { order: 8; font-size: 20px; float: left; shape-outside: circle(); shape-margin: 20px; --size: 8; flex-grow: var(--size); transition: order 1s linear, font-size 1s linear, shape-margin 1s linear, --size 1s linear }
        \\.gone { display: none }
        \\@starting-style { .a { order: 0; font-size: 10px; shape-margin: 0px; --size: 0 } }
    );
    defer stage.window.deinit();
    for (0..3) |turn| {
        errdefer std.debug.print("turn {d}\n", .{turn});
        const start: i96 = @intCast(1000 * turn);
        try stepTo(&stage.window, start + 500);
        try stage.expect("a", .order, .{ .integer = 4 });
        try stage.expect("a", .flex_grow, .{ .length = 4 });
        try testing.expectApproxEqAbs(15, examples.inherited(&stage.window, .named("a")).size, 0.001);
        try testing.expectApproxEqAbs(10, examples.computed(&stage.window, .named("a")).rare(.float_shape).shape_margin.distance.px, 0.001);
        try stage.show(comptime .{ .children = &.{box("a", &.{ "a", "gone" }, &.{})} });
        const motions = &stage.window.core.styles.?.custom_motions;
        try testing.expectEqual(0, motions.running.items.len);
        try testing.expectEqual(0, motions.under_way);
        try stepTo(&stage.window, start + 1000);
        try stage.show(one);
    }
}

test "a starting style measures by a font size and hides by a display that it rolls back (css-cascade-5 §revert-rule-keyword)" {
    for ([_][]const u8{ "", "@starting-style { .a { display: none } .a { display: revert-rule } }" }, [_]bool{ true, false }) |more, starts| {
        errdefer std.debug.print("{s}\n", .{more});
        var buffer: [512]u8 = undefined;
        var stage: Stage = .{ .root = one };
        try stage.open(try std.mem.print(&buffer,
            \\@property --size {{ syntax: "<number>"; inherits: false; initial-value: 0 }}
            \\.a {{ font-size: 20px; padding: 0px; --size: 8; flex-grow: var(--size); transition: padding 1s linear, --size 1s linear }}
            \\@starting-style {{ .a {{ font-size: revert-rule; padding: 2em; --size: 0 }} }} {s}
        , .{more}));
        defer stage.window.deinit();
        try stepTo(&stage.window, 500);
        try testing.expectApproxEqAbs(@as(f32, if (starts) 20 else 0), examples.computed(&stage.window, .named("a")).padding.left, 0.001);
        try stage.expect("a", .flex_grow, .{ .length = if (starts) 4 else 8 });
    }
}

test "all and line-height of a starting style are read there, and it takes no transition from them" {
    // With a font size and a line that start there too, and with those that rest.
    for ([_][]const u8{ "all", "letter-spacing, padding, opacity" }, [_]bool{ true, false }) |names, is_all| {
        errdefer std.debug.print("transition: {s}\n", .{names});
        var buffer: [512]u8 = undefined;
        var stage: Stage = .{ .root = one };
        try stage.open(try std.mem.print(&buffer,
            \\.a {{ order: 8; opacity: 1; font-size: 20px; padding: 0px; letter-spacing: 0px; line-height: 40px; transition: {s}; transition-duration: 1s; transition-timing-function: linear }}
            \\@starting-style {{ .a {{ all: initial; line-height: 10px; letter-spacing: 1lh; padding-left: 1lh; padding-right: 2em; opacity: 0 }} }}
        , .{names}));
        defer stage.window.deinit();
        try stepTo(&stage.window, 500);
        try stage.expect("a", .order, .{ .integer = if (is_all) 4 else 8 });
        try stage.expect("a", .line_height, .{ .length = if (is_all) 25 else 40 });
        try stage.expect("a", .letter_spacing, .{ .word_spacing = .pixels(5) });
        const padding = examples.computed(&stage.window, .named("a")).padding;
        try testing.expectApproxEqAbs(5, padding.left, 0.001);
        // From twice 16px, the initial size.
        try testing.expectApproxEqAbs(16, padding.right, 0.001);
        try testing.expectApproxEqAbs(0.5, examples.computed(&stage.window, .named("a")).opacity, 0.001);
    }
}

test "a starting style reads a custom property as an animation shows it" {
    for ([_][]const u8{ "", "--other: 1;" }) |beside| {
        errdefer std.debug.print("beside '{s}'\n", .{beside});
        var buffer: [512]u8 = undefined;
        var stage: Stage = .{ .root = one };
        try stage.open(try std.mem.print(&buffer,
            \\@property --size {{ syntax: "<integer>"; inherits: false; initial-value: 0 }}
            \\@keyframes hold {{ from, to {{ --size: 4 }} }}
            \\.a {{ --size: 2; animation: hold 9s; order: 8; opacity: 1; transition: order 1s linear, opacity 1s linear }}
            \\@starting-style {{ .a {{ {s} order: var(--size); opacity: calc(var(--size) / 8) }} }}
        , .{beside}));
        defer stage.window.deinit();
        try stepTo(&stage.window, 500);
        try stage.expect("a", .order, .{ .integer = 6 });
        try testing.expectApproxEqAbs(0.75, examples.computed(&stage.window, .named("a")).opacity, 0.001);
    }
}

test "the cascade computes a starting style for the elements that come and that such a rule matches, and for no other" {
    const rows = 1000;
    const Rows = struct {
        pub const Props = struct { shown: *const usize, name: *const []const u8 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{});
            defer ui.close(page);
            for (0..props.shown.*) |i| ui.close(ui.open(.{ .id = .index(i), .classes = &.{ .named("row"), .fromName(props.name.*) } }));
        }
    };
    for ([_][]const u8{ "plain", "starts" }, [_]u32{ 0, 1 }) |name, share| {
        errdefer std.debug.print("{s}\n", .{name});
        var shown: usize = 1;
        var window: TestWindow = try .init(testing.allocator, testing.io, Rows, .{ .shown = &shown, .name = &name }, .{ .sheet =
            \\.row { order: 8; transition: order 1s linear }
            \\@starting-style { .starts { order: 0 } }
        });
        defer window.deinit();
        try window.frame();
        const kept = &window.core.styles.?.starting;
        try testing.expectEqual(share, kept.count);
        // Those that declare the same after one another share one.
        shown = rows;
        window.invalidate();
        try stepTo(&window, 500);
        try testing.expect(kept.count - share <= (rows - 1) * share);
        try testing.expect((kept.count != share) == (share != 0));
        for (0..rows) |i| try expectShown(&window, .index(i), .order, .{ .integer = if (share == 0) 8 else if (i == 0) 4 else 0 });
        // None comes.
        const before = kept.count;
        window.invalidate();
        try stepTo(&window, 1000);
        try testing.expectEqual(before, kept.count);
        for (1..rows) |i| try expectShown(&window, .index(i), .order, .{ .integer = if (share == 0) 8 else 4 });
    }
}

test "a state that shows a box starts what is inside it anew each time, and one that only brings a starting rule starts nothing" {
    var stage: Stage = .{ .root = comptime .{ .children = &.{
        box("card", &.{"card"}, &.{ box("tip", &.{"tip"}, &.{box("in", &.{"in"}, &.{})}), box("beside", &.{"beside"}, &.{}) }),
    } } };
    try stage.open(
        \\.card { width: 40px; height: 40px }
        \\.tip { display: none; order: 8 }
        \\.card:hover .tip { display: block }
        \\.in, .beside { order: 8; --size: 8; flex-grow: var(--size); transition: order 1s linear, --size 1s linear }
        \\@property --size { syntax: "<number>"; inherits: false; initial-value: 0 }
        \\@starting-style { .in, .card:hover .beside { order: 0; --size: 0 } }
    );
    defer stage.window.deinit();
    const styles = stage.window.core.styles.?;
    for (0..3) |turn| {
        errdefer std.debug.print("turn {d}\n", .{turn});
        const start: i96 = @intCast(1000 * turn);
        const count = styles.starting.count;
        try stage.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
        try stage.window.frame();
        try testing.expectEqual(count + 1, styles.starting.count);
        try stepTo(&stage.window, start + 500);
        try stage.expect("in", .order, .{ .integer = 4 });
        try stage.expect("in", .flex_grow, .{ .length = 4 });
        try stage.expect("beside", .order, .{ .integer = 8 });
        try stage.expect("beside", .flex_grow, .{ .length = 8 });
        try stage.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 400 } });
        try stage.window.frame();
        try stepTo(&stage.window, start + 1000);
    }
    try testing.expectEqual(0, stage.window.core.stats.views_rendered);
}

test "a view that comes starts from what the element around it ends at, in the view that shows it" {
    const Inside = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const in = ui.open(.{ .id = .named("in"), .classes = &.{.named("in")} });
            defer ui.close(in);
            ui.write("x", .{});
        }
    };
    const Outside = struct {
        pub const Props = struct { is_shown: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{});
            defer ui.close(page);
            if (!props.is_shown.*) return;
            const up = ui.open(.{ .id = .named("up"), .classes = &.{.named("up")} });
            defer ui.close(up);
            _ = ui.mount(Inside, .{}, .{});
        }
    };
    var is_shown = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Outside, .{ .is_shown = &is_shown }, .{ .sheet =
        \\@property --size { syntax: "<number>"; inherits: true; initial-value: 0 }
        \\.up { font-size: 20px; --size: 8; transition: font-size 1s linear, --size 1s linear }
        \\.in { font-size: 10px; flex-grow: 0; order: 8; transition: font-size 1s linear, flex-grow 1s linear, order 1s linear }
        \\@starting-style { .up { font-size: 0px; --size: 0 } .in { font-size: 1em; flex-grow: var(--size); order: 0 } }
    });
    defer window.deinit();
    try window.frame();
    for (0..2) |turn| {
        errdefer std.debug.print("turn {d}\n", .{turn});
        const start: i96 = @intCast(1000 * turn);
        is_shown = true;
        window.invalidate();
        try window.frame();
        try stepTo(&window, start + 500);
        try testing.expectApproxEqAbs(10, examples.inherited(&window, .named("up")).size, 0.001);
        const core = &window.core;
        const styles = core.styles.?;
        const inside = for (1..core.views.len) |row| {
            if (core.views.items(.tape)[row].nodes.len != 0) break row;
        } else return error.NoView;
        const computed = try styles.declaredOf(&core.views.items(.tape)[inside], 0);
        try testing.expectApproxEqAbs(4, computed.get(.flex_grow).length, 0.001);
        try testing.expectEqual(4, computed.get(.order).integer);
        try testing.expectApproxEqAbs(15, core.groups.get(styles.views.items[inside].groups.items[0]).size, 0.001);
        is_shown = false;
        window.invalidate();
        try window.frame();
        try stepTo(&window, start + 1000);
    }
}

test "an element inside one that comes reads what that shows of a custom property on its way from the starting style" {
    var stage: Stage = .{ .root = two };
    try stage.open(
        \\@property --size { syntax: "<number>"; inherits: true; initial-value: 0 }
        \\.up { --size: 8; transition: --size 1s linear }
        \\.in { flex-grow: var(--size) }
        \\@starting-style { .up { --size: 0 } }
    );
    defer stage.window.deinit();
    try stage.expect("in", .flex_grow, .{ .length = 0 });
    try stepTo(&stage.window, 500);
    try stage.expect("in", .flex_grow, .{ .length = 4 });
}

test "a warm frame on the way from a starting style allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(.{});
            defer ui.close(page);
            const a = ui.open(.{ .classes = &.{.named("a")} });
            defer ui.close(a);
            ui.write("x", .{});
        }
    };
    var window: TestWindow = try .init(failing.allocator(), testing.io, Page, .{}, .{ .sheet =
        \\@property --size { syntax: "<number>"; inherits: true; initial-value: 0 }
        \\.a { --size: 8; order: 8; opacity: 1; width: calc(var(--size) * 10px); transition: --size 1s linear, order 1s linear, opacity 1s linear }
        \\@starting-style { .a { --size: 0; order: 0; opacity: 0 } }
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, window.core.styles.?.starting.count);
    for (1..10) |i| {
        const allocations = failing.allocations;
        try stepTo(&window, @as(i96, i) * 100);
        try testing.expect(window.core.styles.?.isMovingCustoms());
        if (i > 3) try testing.expectEqual(allocations, failing.allocations);
    }
    try testing.expectEqual(1, window.core.styles.?.starting.count);
}

test "an element inside one with no display is as still as another, though a rule inside @starting-style matches it" {
    const page: Element = comptime .{ .children = &.{box("a", &.{"gone"}, &.{box("in", &.{"a"}, &.{})})} };
    var stage: Stage = .{ .root = page };
    try stage.open(
        \\@property --size { syntax: "<number>"; inherits: false; initial-value: 0; }
        \\.gone { display: none } .a { --size: 8; transition: --size 1s linear } @starting-style { .a { --size: 0 } }
    );
    defer stage.window.deinit();
    const styles = stage.window.core.styles.?;
    const looked = styles.stats.looked;
    styles.pass +%= 1;
    try styles.restyleAll(&stage.window.core);
    try testing.expectEqual(looked, styles.stats.looked);
    try testing.expect(!stage.isMoving());
}

test "a sheet without @starting-style keeps nothing for it, and an element with no display starts nothing" {
    const page: Element = comptime .{ .children = &.{box("a", &.{ "a", "gone" }, &.{box("in", &.{"a"}, &.{})})} };
    const sheet = ".a { order: 8; --size: 8; transition: all 1s linear } .gone { display: none }";
    for ([_][]const u8{ sheet, sheet ++ "@starting-style { .a { order: 0; --size: 0 } }" }, [_]bool{ false, true }) |source, starts| {
        errdefer std.debug.print("{s}\n", .{source});
        var stage: Stage = .{ .root = page };
        try stage.open(source);
        defer stage.window.deinit();
        const kept = &stage.window.core.styles.?.starting;
        try testing.expectEqual(0, kept.count);
        try testing.expect(!stage.isMoving());
        try stage.show(comptime .{ .children = &.{box("a", &.{"a"}, &.{box("in", &.{"a"}, &.{})})} });
        try testing.expectEqual(@as(u32, if (starts) 2 else 0), kept.count);
        try testing.expectEqual(starts, stage.isMoving());
        try testing.expectEqual(0, kept.came.capacity());
    }
}
