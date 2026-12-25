//! Boxes out of flow that stand against other elements, as
//! css-anchor-position-1 places them.

const std = @import("std");
const testing = std.testing;
const Core = @import("../../Window.zig");
const Ui = @import("../../Ui.zig");
const Harness = @import("../../testing/Harness.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;

/// An element named `name` of the classes `list` that holds nothing.
fn leaf(comptime name: []const u8, comptime list: []const []const u8) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(list) } };
}

/// Fails unless the element named `name` of `window`, a `*const Core.Window` of
/// any backend, is at `expected`: its corner and its size.
fn expectRect(window: anytype, comptime name: []const u8, expected: [4]f32) !void {
    const rect = window.core.views.items(.tape)[Core.root].nodes.items(.rect)[examples.find(window, .named(name))];
    const actual: [4]f32 = .{ rect.x, rect.y, rect.w, rect.h };
    errdefer std.debug.print("{s} is at {any}\n", .{ name, actual });
    for (expected, actual) |wanted, found| try testing.expectApproxEqAbs(wanted, found, 1e-2);
}

/// A page of 400 by 300 with an anchor named `--a` at 100, 80 that is 60 by
/// 40, before the boxes of a test.
const page =
    \\.page { display: block; position: relative; width: 400px; height: 300px }
    \\.anchor { display: block; position: absolute; left: 100px; top: 80px; width: 60px; height: 40px; anchor-name: --a }
    \\.box { display: block; position: absolute; position-anchor: --a; width: 20px; height: 10px }
    \\
;

fn pageOf(comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = &([_]Element{leaf("anchor", &.{"anchor"})} ++ children[0..children.len].*) };
}

test "position-area makes the tracks around the anchor the containing block and aligns towards it (css-anchor-position-1 §3.1 and §4.1)" {
    const root = pageOf(&.{
        leaf("above", &.{ "box", "above" }),
        leaf("below", &.{ "box", "below" }),
        leaf("left", &.{ "box", "left" }),
        leaf("corner", &.{ "box", "corner" }),
        leaf("over", &.{ "box", "over" }),
        leaf("start", &.{ "box", "below", "start" }),
        leaf("filled", &.{ "filled", "below" }),
        leaf("inset", &.{ "box", "above", "inset" }),
        leaf("alone", &.{ "box", "alone" }),
    });
    var window = try examples.open(&root, page ++
        \\.above { position-area: top }
        \\.below { position-area: bottom center }
        \\.left { position-area: center left }
        \\.corner { position-area: bottom right }
        \\.over { position-area: center }
        \\.start { justify-self: start; margin-top: 5px; margin-left: auto }
        \\.filled { display: block; position: absolute; position-anchor: --a; place-self: stretch; margin: 3px }
        \\.inset { bottom: 4px }
        \\.alone { position-area: bottom right; position-anchor: --none; left: 7px; top: 9px }
    );
    defer window.deinit();
    try expectRect(&window, "above", .{ 120, 70, 20, 10 });
    try expectRect(&window, "below", .{ 120, 120, 20, 10 });
    try expectRect(&window, "left", .{ 80, 95, 20, 10 });
    try expectRect(&window, "corner", .{ 160, 120, 20, 10 });
    try expectRect(&window, "over", .{ 120, 95, 20, 10 });
    try expectRect(&window, "start", .{ 100, 125, 20, 10 });
    try expectRect(&window, "filled", .{ 103, 123, 54, 174 });
    try expectRect(&window, "inset", .{ 120, 66, 20, 10 });
    // An area with no anchor is none.
    try expectRect(&window, "alone", .{ 7, 9, 20, 10 });
}

test "a box that does not fit its area stays in its containing block, but for an unsafe alignment (css-align-3 §4.4.1.2)" {
    const root = pageOf(&.{
        leaf("wide", &.{ "box", "wide" }),
        leaf("high", &.{ "box", "high" }),
        leaf("unsafe", &.{ "box", "wide", "unsafe" }),
    });
    var window = try examples.open(&root, page ++
        \\.wide { position-area: top center; width: 300px }
        \\.high { position-area: center right; height: 500px }
        \\.unsafe { justify-self: unsafe center }
    );
    defer window.deinit();
    try expectRect(&window, "wide", .{ 0, 70, 300, 10 });
    try expectRect(&window, "high", .{ 160, 0, 20, 500 });
    try expectRect(&window, "unsafe", .{ -20, 70, 300, 10 });
}

test "anchor() gives an inset the side of an anchor, and anchor-size() a size its length (css-anchor-position-1 §3.2 and §5.1)" {
    const root = pageOf(&.{
        leaf("sides", &.{ "box", "sides" }),
        leaf("across", &.{ "box", "across" }),
        leaf("share", &.{ "box", "share" }),
        leaf("sized", &.{ "box", "sized" }),
        leaf("fallback", &.{ "box", "fallback" }),
        leaf("invalid", &.{ "box", "invalid" }),
        leaf("sum", &.{ "box", "sum" }),
        leaf("centered", &.{ "box", "centered" }),
    });
    var window = try examples.open(&root, page ++
        \\.sides { left: anchor(right); top: anchor(--a bottom) }
        \\.across { right: anchor(outside); bottom: anchor(inside) }
        \\.share { left: anchor(25%); top: anchor(center) }
        \\.sized { left: 0; top: 0; width: anchor-size(); height: anchor-size(width); max-width: anchor-size(--a height) }
        \\.fallback { left: anchor(--none left, 11px); top: anchor(top, 12px); width: anchor-size(--none width, 13px) }
        \\.invalid { left: anchor(--none left); top: 5px; margin-left: 3px }
        \\.sum { left: calc(anchor(right) + 10px); top: min(anchor(bottom), 50%); margin-left: anchor-size(height) }
        \\.centered { justify-self: anchor-center; top: anchor(bottom); left: 0; right: 0 }
    );
    defer window.deinit();
    try expectRect(&window, "sides", .{ 160, 120, 20, 10 });
    try expectRect(&window, "across", .{ 80, 110, 20, 10 });
    try expectRect(&window, "share", .{ 115, 100, 20, 10 });
    try expectRect(&window, "sized", .{ 0, 0, 40, 60 });
    try expectRect(&window, "fallback", .{ 11, 80, 13, 10 });
    // A side that finds no anchor is `auto`.
    try expectRect(&window, "invalid", .{ 3, 5, 20, 10 });
    try expectRect(&window, "sum", .{ 210, 120, 20, 10 });
    try expectRect(&window, "centered", .{ 120, 120, 20, 10 });
}

test "a name means the last element that has it in the scope of the box and is laid out before it (css-anchor-position-1 §2.2 and §2.3)" {
    const list = [_]Element{
        .{ .box = .{ .id = .named("first"), .classes = classes(&.{"item"}) }, .children = &.{leaf("first-tip", &.{"tip"})} },
        .{ .box = .{ .id = .named("second"), .classes = classes(&.{"item"}) }, .children = &.{leaf("second-tip", &.{"tip"})} },
        leaf("last-tip", &.{"tip"}),
        leaf("late", &.{ "tip", "late" }),
    };
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &list };
    const sheet = page ++
        \\.item { display: block; width: 50px; height: 30px; anchor-name: --item, --other }
        \\.tip { display: block; position: absolute; position-anchor: --item; position-area: center right; width: 10px; height: 10px }
        \\.late { anchor-name: --item }
        \\
    ;
    {
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        try expectRect(&window, "first-tip", .{ 50, 40, 10, 10 });
        try expectRect(&window, "second-tip", .{ 50, 40, 10, 10 });
        // A box out of flow that comes later is no anchor of one before it.
        try expectRect(&window, "last-tip", .{ 50, 40, 10, 10 });
    }
    {
        var window = try examples.open(&root, sheet ++ ".item { anchor-scope: --item }");
        defer window.deinit();
        try expectRect(&window, "first-tip", .{ 50, 10, 10, 10 });
        try expectRect(&window, "second-tip", .{ 50, 40, 10, 10 });
        // Nothing outside the items finds the name.
        try expectRect(&window, "last-tip", .{ 0, 60, 10, 10 });
    }
}

test "a pseudo-element stands against its element, and boxes against boxes laid out before them (css-anchor-position-1 §2.4.1)" {
    const root = pageOf(&.{
        leaf("one", &.{ "box", "chain" }),
        leaf("two", &.{ "box", "chain" }),
        leaf("three", &.{ "box", "chain" }),
        leaf("mark", &.{"mark"}),
    });
    var window = try examples.open(&root, page ++
        \\.chain { position-area: center right; anchor-name: --a; margin-left: 2px }
        \\.mark { display: block; width: 40px; height: 40px; background: red }
        \\.mark::after { content: ""; position: absolute; position-area: bottom right; width: 6px; height: 6px; anchor-name: --mark }
        \\
    );
    defer window.deinit();
    try expectRect(&window, "one", .{ 162, 95, 20, 10 });
    try expectRect(&window, "two", .{ 184, 95, 20, 10 });
    try expectRect(&window, "three", .{ 206, 95, 20, 10 });
    const tape = (&window.core.views.items(.tape)[Core.root]);
    const rects = tape.nodes.items(.rect);
    const mark = tape.anchors().?.entries.getLast();
    try testing.expectEqual(@as(f32, 40), rects[mark.node].x);
    try testing.expectEqual(@as(f32, 40), rects[mark.node].y);
}

test "an anchor in a transform stands where that draws it (css-anchor-position-1 §3.2)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"moved"}) }, .children = &.{leaf("anchor", &.{"twice"})} },
        leaf("tip", &.{ "box", "tip" }),
    } };
    var window = try examples.open(&root, page ++
        \\.moved { display: block; width: 100px; height: 50px; transform: translate(30px, 20px); transform-origin: 0 0 }
        \\.twice { display: block; width: 10px; height: 10px; anchor-name: --a; transform: scale(2); transform-origin: 0 0 }
        \\.tip { position-area: bottom right; width: anchor-size(width) }
    );
    defer window.deinit();
    try expectRect(&window, "tip", .{ 50, 40, 20, 10 });
}

test "a box with a default anchor stands in all that its scroll container scrolls over (css-position-4 §scrollable-containing-block)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{ "page", "port" }) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"long"}) }, .children = &.{leaf("anchor", &.{"deep"})} },
        leaf("below", &.{ "box", "below" }),
        leaf("whole", &.{ "box", "whole" }),
        leaf("plain", &.{"plain"}),
    } };
    var window = try examples.open(&root, page ++
        \\.port { overflow: auto; height: 100px; padding: 5px; box-sizing: border-box }
        \\.long { display: block; height: 400px; padding-top: 200px; position: relative; top: 30px }
        \\.deep { display: block; width: 50px; height: 20px; anchor-name: --a }
        \\.below { position-area: bottom center }
        \\.whole { inset: 0; place-self: stretch; width: auto; height: auto }
        \\.plain { display: block; position: absolute; inset: 0 }
    );
    defer window.deinit();
    try expectRect(&window, "below", .{ 20, 255, 20, 10 });
    try expectRect(&window, "whole", .{ 0, 0, 400, 410 });
    try expectRect(&window, "plain", .{ 0, 0, 400, 100 });
}

test "a sheet that names no anchor gives a tape none (css-anchor-position-1 §2)" {
    const root = pageOf(&.{leaf("tip", &.{"box"})});
    var window = try examples.open(&root,
        \\.page { display: block; position: relative; width: 400px; height: 300px }
        \\.box { position: absolute; align-self: center; inset: 0; height: 10px }
    );
    defer window.deinit();
    try testing.expectEqual(null, window.core.views.items(.tape)[Core.root].anchors());
}

/// A page with an anchor and a box, which counts how often its body runs.
const Hovered = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Hovered, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const around = ui.open(.{ .id = .named("page"), .classes = &.{.named("page")} });
        defer ui.close(around);
        ui.close(ui.open(.{ .id = .named("anchor"), .classes = &.{.named("anchor")}, .clickable = true }));
        ui.close(ui.open(.{ .id = .named("tip"), .classes = &.{.named("box")} }));
    }
};

test "a state that changes what a box takes from its anchor, or where that stands, lays out with no body" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page ++
        \\.box { position-area: top }
        \\.anchor:hover { width: 80px }
        \\.page:has(.anchor:hover) .box { position-area: bottom }
    });
    for (0..2) |_| {
        try expectRect(&driver.window, "tip", .{ 120, 70, 20, 10 });
        try driver.moveTo(.{ .x = 110, .y = 90 });
        try harness.advance(.zero);
        try expectRect(&driver.window, "tip", .{ 130, 120, 20, 10 });
        try driver.moveTo(.{ .x = 300, .y = 200 });
        try harness.advance(.zero);
    }
    try testing.expectEqual(1, renders);
}
