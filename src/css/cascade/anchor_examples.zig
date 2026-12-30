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
    return comptime .{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = &([_]Element{leaf("anchor", &.{"anchor"})} ++ children[0..children.len].*) };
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
        leaf("alone", &.{ "box", "alone" }),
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
        \\.alone { left: 0; top: 0; position-anchor: --none; width: anchor-size(14px); height: calc(anchor-size(5px) + 1px) }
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
    try expectRect(&window, "alone", .{ 0, 0, 14, 6 });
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

test "a box that does not fit takes the first of its fallbacks that does (css-anchor-position-1 §6.1 and §6.5)" {
    const root = pageOf(&.{
        leaf("fits", &.{ "box", "above" }),
        leaf("flipped", &.{ "box", "above", "tall" }),
        leaf("named", &.{ "box", "above", "tall", "named" }),
        leaf("turned", &.{ "box", "above", "tall", "turned" }),
        leaf("area", &.{ "box", "above", "tall", "area" }),
        leaf("insets", &.{ "box", "insets" }),
        leaf("diagonal", &.{ "box", "diagonal" }),
        leaf("shares", &.{ "box", "shares" }),
        leaf("aligned", &.{ "box", "aligned" }),
        leaf("none", &.{ "box", "above", "huge" }),
        leaf("order", &.{ "box", "above", "order" }),
    });
    var window = try examples.open(&root, page ++
        \\.above { position-area: top; position-try-fallbacks: flip-block }
        \\.tall { height: 100px }
        \\.huge { height: 290px }
        \\.named { position-try-fallbacks: --none, --side }
        \\.turned { position-try: --side flip-x }
        \\.area { position-try: flip-inline, bottom right }
        \\.insets { bottom: anchor(top); left: anchor(25%); height: 77px; margin-bottom: 4px; position-try: flip-y flip-x }
        \\.diagonal { right: anchor(left); top: anchor(top); width: 110px; position-try: flip-start flip-y }
        \\.shares { top: 90%; left: 10%; height: 35px; position-try: flip-start }
        \\.aligned { left: 1000px; position-try: --middle }
        \\.order { position-try: most-height flip-block }
        \\@position-try --side { position-area: left; width: 30px }
        \\@position-try --side { position-area: right; width: 30px; height: 60px !important; color: red }
        \\@position-try --middle { inset: 0; place-self: end center }
    );
    defer window.deinit();
    try expectRect(&window, "fits", .{ 120, 70, 20, 10 });
    try expectRect(&window, "flipped", .{ 120, 120, 20, 100 });
    // The later of two rules of a name is the one, and it takes only what
    // `@position-try` accepts.
    try expectRect(&window, "named", .{ 160, 50, 30, 100 });
    try expectRect(&window, "turned", .{ 70, 50, 30, 100 });
    try expectRect(&window, "area", .{ 160, 120, 20, 100 });
    // A flip takes the margin and the share of a side along.
    try expectRect(&window, "insets", .{ 125, 124, 20, 77 });
    try expectRect(&window, "diagonal", .{ 100, 120, 10, 110 });
    try expectRect(&window, "shares", .{ 360, 30, 35, 20 });
    try expectRect(&window, "aligned", .{ 190, 290, 20, 10 });
    // One that fits nowhere stays as it declares.
    try expectRect(&window, "none", .{ 120, 0, 20, 290 });
    // One sorted by its space goes where that is largest.
    try expectRect(&window, "order", .{ 120, 120, 20, 10 });
}

test "a fallback takes its size from an anchor where nothing else calculates one (css-anchor-position-1 §6.4)" {
    const root = pageOf(&.{ leaf("sized", &.{"sized"}), leaf("content", &.{ "sized", "content" }) });
    var window = try examples.open(&root, page ++
        \\.sized { position: absolute; position-anchor: --a; left: 1000px; position-try: --sized }
        \\@position-try --sized { top: anchor(bottom); left: anchor(left); width: anchor-size(width); height: calc(anchor-size(height) / 2) }
        \\.content { position-try: --content }
        \\@position-try --content { inset: 0; width: calc-size(auto, 30px); height: calc-size(max-content, size + 7px) }
    );
    defer window.deinit();
    try expectRect(&window, "sized", .{ 100, 120, 60, 20 });
    try expectRect(&window, "content", .{ 0, 0, 30, 7 });
}

test "a box keeps the position it took while it fits and declares the same (css-anchor-position-1 §6.5.1)" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page ++
        \\.box { position-area: top; height: 50px; position-try: flip-block; background: red }
        \\.anchor:hover { top: 10px; height: 110px }
        \\.page:hover .box { background: blue }
    });
    try expectRect(&driver.window, "tip", .{ 120, 30, 20, 50 });
    try driver.moveTo(.{ .x = 110, .y = 90 });
    try harness.advance(.zero);
    try expectRect(&driver.window, "tip", .{ 120, 120, 20, 50 });
    try driver.moveTo(.{ .x = 300, .y = 200 });
    try harness.advance(.zero);
    try expectRect(&driver.window, "tip", .{ 120, 120, 20, 50 });
    try testing.expectEqual(1, renders);
}

test "a fallback follows the layers and the media of its rule, the size of the window and the direction of the page (css-anchor-position-1 §6.4)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        leaf("anchor", &.{"anchor"}),
        leaf("layered", &.{ "box", "tried", "layered" }),
        leaf("wide", &.{ "box", "tried", "wide" }),
        leaf("sized", &.{ "box", "tried", "sized" }),
        .{ .box = .{ .id = .named("mirrored"), .classes = classes(&.{"mirrored"}) }, .children = &.{leaf("turned", &.{ "box", "turned" })} },
    } };
    var window = try examples.open(&root, page ++
        \\.page { width: 100%; height: 100% }
        \\.tried { left: 5000px }
        \\.layered { position-try: --layered }
        \\.wide { position-try: --wide, --narrow }
        \\.sized { position-try: --sized }
        \\.mirrored { position: absolute; left: 0; top: 0; width: 100px; height: 300px; direction: rtl }
        \\.turned { left: 90px; top: 10px; position-try: flip-start }
        \\@layer low, high;
        \\@layer high { @position-try --layered { left: 2px } }
        \\@layer low { @position-try --layered { left: 1px } }
        \\@media (min-width: 500px) { @position-try --wide { left: 3px } }
        \\@position-try --narrow { left: 4px }
        \\@position-try --sized { left: 10vw; width: calc(1vw + 1px) }
    );
    defer window.deinit();
    try window.resize(.{ .w = 600, .h = 300 }, 1);
    try window.frame();
    try expectRect(&window, "layered", .{ 2, 0, 20, 10 });
    try expectRect(&window, "wide", .{ 3, 0, 20, 10 });
    try expectRect(&window, "sized", .{ 60, 0, 7, 10 });
    // The lines both start at the top right, so what kept it from the left
    // keeps it from the bottom.
    try expectRect(&window, "turned", .{ 80, 190, 10, 20 });
    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try expectRect(&window, "wide", .{ 4, 0, 20, 10 });
    try expectRect(&window, "sized", .{ 40, 0, 5, 10 });
}

test "a state that changes only the fallbacks of a box lays it out anew with no body (css-anchor-position-1 §6.5.1)" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page ++
        \\.box { position-area: top; height: 100px; position-try: flip-block }
        \\.page:hover .box { position-try: --right }
        \\@position-try --right { position-area: right }
    });
    for (0..2) |_| {
        try driver.moveTo(.{ .x = 500, .y = 500 });
        try harness.advance(.zero);
        try expectRect(&driver.window, "tip", .{ 120, 120, 20, 100 });
        try driver.moveTo(.{ .x = 300, .y = 200 });
        try harness.advance(.zero);
        try expectRect(&driver.window, "tip", .{ 160, 50, 20, 100 });
    }
    try testing.expectEqual(1, renders);
}

test "a state that changes only the order of the fallbacks chooses anew (css-anchor-position-1 §6.5.1)" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{ .renders = &renders }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page ++
        \\.box { position-area: top; height: 50px; position-try: flip-block }
        \\.page:hover .box { position-try-order: most-height }
    });
    for (0..2) |_| {
        try driver.moveTo(.{ .x = 500, .y = 500 });
        try harness.advance(.zero);
        try expectRect(&driver.window, "tip", .{ 120, 30, 20, 50 });
        try driver.moveTo(.{ .x = 300, .y = 200 });
        try harness.advance(.zero);
        try expectRect(&driver.window, "tip", .{ 120, 120, 20, 50 });
    }
    try testing.expectEqual(1, renders);
}

/// Whether paint passes over the element named `name` of `window`.
fn isHidden(window: anytype, comptime name: []const u8) bool {
    const tape = &window.core.views.items(.tape)[Core.root];
    return tape.positionScratch().?.isHidden(tape.nodes.items(.end), examples.find(window, .named(name)));
}

test "position-visibility hides a box whose anchor or position gives it no place (css-anchor-position-1 §6.6)" {
    const root = pageOf(&.{
        leaf("ghost", &.{ "anchor", "ghost" }),
        leaf("above", &.{ "box", "above" }),
        leaf("kept", &.{ "box", "above", "always" }),
        leaf("flipped", &.{ "box", "above", "flipped" }),
        leaf("overflowing", &.{ "box", "overflowing" }),
        leaf("missing", &.{ "box", "missing" }),
        leaf("unasked", &.{ "box", "missing", "unasked" }),
        leaf("haunted", &.{ "box", "haunted" }),
        leaf("chained", &.{ "box", "chained" }),
        leaf("shown", &.{ "box", "haunted", "always" }),
    });
    var window = try examples.open(&root, page ++
        \\.ghost { anchor-name: --ghost; visibility: hidden }
        \\.above { position-area: top; height: 100px; position-visibility: no-overflow }
        \\.always { position-visibility: always }
        \\.flipped { position-try: flip-block }
        \\.overflowing { position-anchor: none; left: 390px; position-visibility: no-overflow }
        \\.missing { position-anchor: --none; top: anchor(bottom, 5px); position-visibility: anchor-valid }
        \\.unasked { top: anchor(--a bottom) }
        \\.haunted { position-anchor: --ghost; position-area: bottom; anchor-name: --haunted }
        \\.chained { position-anchor: --haunted; position-area: bottom }
    );
    defer window.deinit();
    try testing.expect(isHidden(&window, "above"));
    try testing.expect(!isHidden(&window, "kept"));
    try testing.expect(!isHidden(&window, "flipped"));
    try testing.expect(isHidden(&window, "overflowing"));
    try testing.expect(isHidden(&window, "missing"));
    try testing.expect(!isHidden(&window, "unasked"));
    try testing.expect(isHidden(&window, "haunted"));
    // What stands against a hidden box is hidden too.
    try testing.expect(isHidden(&window, "chained"));
    try testing.expect(!isHidden(&window, "shown"));
}

test "an anchor in columns is unbroken to a box in them and the box around its fragments to one outside (css-anchor-position-1 §3.2)" {
    const columns: Element = .{ .box = .{ .id = .named("columns"), .classes = classes(&.{"columns"}) }, .children = &.{
        .{ .box = .{ .id = .named("held"), .classes = classes(&.{"held"}) }, .children = &.{
            leaf("lead", &.{"lead"}),
            leaf("broken", &.{"broken"}),
            leaf("inside", &.{"beside"}),
        } },
    } };
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{ columns, leaf("outside", &.{"beside"}), leaf("under", &.{"under"}) } };
    var window = try examples.open(&root, page ++
        \\.columns { display: block; columns: 3; column-gap: 10px; column-fill: auto; width: 320px; height: 100px; overflow: hidden }
        \\.held { display: block; position: relative }
        \\.lead { display: block; height: 150px }
        \\.broken { display: block; height: 100px; margin-left: 20px; anchor-name: --broken }
        \\.beside { display: block; position: absolute; left: anchor(--broken left); top: anchor(--broken top); width: 7px; height: anchor-size(--broken height) }
        \\.under { display: block; position: absolute; position-anchor: --broken; position-area: bottom; width: 10px; height: 9px }
    );
    defer window.deinit();
    // From half down the second column to half down the third.
    try expectRect(&window, "broken", .{ 130, 0, 190, 100 });
    try expectRect(&window, "outside", .{ 130, 0, 7, 100 });
    try expectRect(&window, "under", .{ 220, 100, 10, 9 });
    // It breaks where the anchor does.
    try expectRect(&window, "inside", .{ 130, 0, 117, 100 });
    // The clip around the columns shows the anchor.
    try testing.expect(!isHidden(&window, "outside"));
}

/// A paragraph of four lines in what a sheet may give columns, with an
/// inline box from its second line to its third and one on its fourth, and
/// boxes in that and after it that stand against the two.
const BrokenLines = struct {
    pub const Props = struct {};

    pub fn render(_: *BrokenLines, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(root);
        {
            const columns = ui.open(.{ .classes = classes(&.{"columns"}) });
            defer ui.close(columns);
            const held = ui.open(.{ .classes = classes(&.{"held"}) });
            defer ui.close(held);
            const paragraph = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
            ui.write("a\n", .{});
            const broken = ui.open(.{ .classes = classes(&.{ "word", "broken" }) });
            ui.write("b\nc", .{});
            ui.close(broken);
            ui.write("\n", .{});
            const last = ui.open(.{ .classes = classes(&.{ "word", "last" }) });
            ui.write("d", .{});
            ui.close(last);
            ui.closeParagraph(paragraph);
            ui.close(ui.open(.{ .id = .named("inside"), .classes = classes(&.{"beside"}) }));
            ui.close(ui.open(.{ .id = .named("inside-last"), .classes = classes(&.{ "beside", "by-last" }) }));
        }
        ui.close(ui.open(.{ .id = .named("outside"), .classes = classes(&.{"beside"}) }));
        ui.close(ui.open(.{ .id = .named("outside-last"), .classes = classes(&.{ "beside", "by-last" }) }));
    }
};

const lines_sheet =
    \\.columns { display: block }
    \\.held { display: block; position: relative }
    \\.lines { display: block; line-height: 20px; orphans: 1; widows: 1 }
    \\.word { display: inline }
    \\.broken { anchor-name: --broken }
    \\.last { anchor-name: --last }
    \\.beside { display: block; position: absolute; left: 0; top: anchor(--broken top); width: 7px; height: anchor-size(--broken height) }
    \\.by-last { top: anchor(--last top); height: anchor-size(--last height) }
;

test "an anchor that lines break is the box around its parts (css-anchor-position-1 §3.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(BrokenLines, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page ++ lines_sheet });
    const height = heightOf(driver.window, "inside-last");
    const over = @floor((20 - height) / 2 + 0.5);
    inline for (.{ "inside", "outside" }) |name| try expectRect(driver.window, name, .{ 0, 20 + over, 7, 20 + height });
    inline for (.{ "inside-last", "outside-last" }) |name| try expectRect(driver.window, name, .{ 0, 60 + over, 7, height });
}

test "an inline anchor in columns stands where they take its lines (css-anchor-position-1 §3.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(BrokenLines, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page ++
        \\.columns { columns: 3; column-gap: 10px; column-fill: auto; width: 320px; height: 40px }
        \\
    ++ lines_sheet });
    const window = driver.window;
    const height = heightOf(window, "outside-last");
    // The glyphs' box is centered on its line.
    const over = @floor((20 - height) / 2 + 0.5);
    try expectRect(window, "outside-last", .{ 0, 20 + over, 7, height });
    try expectRect(window, "inside-last", .{ 110, 20 + over, 7, height });
    // The second line ends the first column and the third starts the second.
    try expectRect(window, "outside", .{ 0, over, 7, 20 + height });
    // It goes over the break as the lines do.
    try expectRect(window, "inside", .{ 0, 0, 117, 40 });
}

const BlockInside = struct {
    pub const Props = struct {};

    pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = classes(&.{"root"}) });
        defer ui.close(root);
        const paragraph = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
        defer ui.closeParagraph(paragraph);
        ui.write("a ", .{});
        const broken = ui.open(.{ .classes = classes(&.{ "word", "broken" }) });
        ui.write("b", .{});
        ui.close(ui.open(.{ .classes = classes(&.{"narrow"}) }));
        ui.close(broken);
        ui.close(ui.open(.{ .id = .named("over"), .classes = classes(&.{"over"}) }));
    }
};

test "an inline anchor reaches over the block it holds, whose anonymous box fills the paragraph (css-anchor-position-1 §3.2, CSS 2.2 §9.2.1.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(BlockInside, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page ++
        \\.lines { display: block; width: 200px; padding: 0 10px; line-height: 20px }
        \\.word { display: inline }
        \\.broken { anchor-name: --broken }
        \\.narrow { display: block; width: 50px; height: 30px }
        \\.over { display: block; position: absolute; left: anchor(--broken left); bottom: anchor(--broken bottom); width: anchor-size(--broken width); height: 7px }
    });
    try expectRect(driver.window, "over", .{ 10, 43, 180, 7 });
}

test "the lines of a centered box that run down are no longer than its insets leave them (css-anchor-position-1 §4.2, css-sizing-3 §5.1)" {
    const over: Element = comptime .{
        .box = .{ .id = .named("over"), .classes = classes(&.{"over"}) },
        .is_paragraph = true,
        .children = &.{ leaf("one", &.{"part"}), leaf("two", &.{"part"}), leaf("three", &.{"part"}), leaf("four", &.{"part"}) },
    };
    const root = comptime pageOf(&.{over});
    inline for (.{ .{ "top: 20px", 20, 280 }, .{ "bottom: 50px", 0, 250 }, .{ "top: 10px; bottom: 20px", 10, 270 }, .{ "bottom: -20px", 0, 320 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, page ++ ".part { display: inline-block; height: 100px; width: 5px } .over { display: block; position: absolute; position-anchor: --a; align-self: anchor-center; writing-mode: vertical-rl; width: 20px; " ++ case[0] ++ " }");
        defer window.deinit();
        try expectRect(&window, "over", .{ 0, case[1], 20, case[2] });
    }
    // A limit that is a share is of all of the containing block.
    var window = try examples.open(&root, page ++ ".part { display: inline-block; height: 100px; width: 5px } .over { display: block; position: absolute; position-anchor: --a; align-self: anchor-center; writing-mode: vertical-rl; width: 20px; top: 100px; max-height: 50% }");
    defer window.deinit();
    try testing.expectEqual(150, examples.rect(&window, .named("over")).h);
}

fn heightOf(window: anytype, comptime name: []const u8) f32 {
    return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[examples.find(window, .named(name))].h;
}
