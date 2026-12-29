//! Margins, paddings and insets that only layout resolves: math functions
//! that compare a length with a percentage (css-values-4 §10.9).

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const position = @import("../../layout/position.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const compiled_classes = @import("../classes.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;

/// An element named `name` of the classes `list` that holds `children`.
fn node(comptime name: []const u8, comptime list: []const []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(list) }, .children = children };
}

fn expectRect(window: *const TestWindow, comptime name: []const u8, expected: [4]f32) !void {
    const rect = examples.rect(window, .named(name));
    errdefer std.debug.print("{s} is at {d}, {d}, {d} by {d}\n", .{ name, rect.x, rect.y, rect.w, rect.h });
    for (expected, [_]f32{ rect.x, rect.y, rect.w, rect.h }) |wanted, found| try testing.expectApproxEqAbs(wanted, found, 1e-3);
}

test "a margin of max() resolves against the width of the containing block and collapses (css-values-4 §10.9, css-box-3 §3.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        node("start", &.{"start"}, &.{}),
        node("after", &.{"after"}, &.{}),
        node("below", &.{"below"}, &.{}),
        node("negative", &.{"negative"}, &.{}),
        node("center", &.{"center"}, &.{}),
        .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{ node("item", &.{"item"}, &.{}), node("next", &.{"next"}, &.{}) } },
        .{ .box = .{ .classes = classes(&.{"grid"}) }, .children = &.{node("cell", &.{"cell"}, &.{})} },
        node("floated", &.{"floated"}, &.{}),
        node("placed", &.{"placed"}, &.{}),
    } };
    const sheet =
        \\.page { display: flow-root; position: relative; width: 400px; height: 400px }
        \\.page > * { height: 10px }
        \\.start { margin-left: max(10px, 25% - 20px); margin-right: min(10%, 30px) }
        \\.after { margin-top: max(5%, 4px); margin-bottom: min(5%, 12px) }
        \\.below { margin-top: 8px }
        \\.negative { margin-left: min(-10%, -10px); width: 100px }
        \\.center { margin: max(1%, 6px) auto 0; width: 100px }
        \\.page > .row { display: flex; flex-direction: row; height: 40px }
        \\.item { margin: max(2%, 3px) max(5%, 3px); height: 10px; flex: 0 0 50px }
        \\.next { height: 40px; flex: 1 1 0 }
        \\.page > .grid { display: grid; grid-template-columns: 200px 200px; grid-template-rows: 40px; height: 40px }
        \\.cell { margin: max(5%, 2px) }
        \\.floated { float: right; width: 50px; margin-right: max(10%, 5px) }
        \\.placed { position: absolute; top: 300px; left: 0; width: 50px; margin-top: max(10%, 5px) }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectRect(&window, "start", .{ 80, 0, 290, 10 });
    try expectRect(&window, "after", .{ 0, 30, 400, 10 });
    // The two margins between them collapse to the larger.
    try expectRect(&window, "below", .{ 0, 52, 400, 10 });
    try expectRect(&window, "negative", .{ -40, 62, 100, 10 });
    try expectRect(&window, "center", .{ 150, 78, 100, 10 });
    try expectRect(&window, "item", .{ 20, 96, 50, 10 });
    try expectRect(&window, "next", .{ 90, 88, 310, 40 });
    try expectRect(&window, "cell", .{ 10, 138, 180, 20 });
    try expectRect(&window, "floated", .{ 310, 168, 50, 10 });
    try expectRect(&window, "placed", .{ 0, 340, 50, 10 });
}

test "a padding of max() resolves against the width of the containing block and counts in both box sizings (css-values-4 §10.9, css-box-3 §4.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        node("gutter", &.{"gutter"}, &.{node("inner", &.{"inner"}, &.{})}),
        node("outer", &.{"outer"}, &.{}),
        node("content", &.{"content"}, &.{}),
        node("row", &.{"row"}, &.{node("item", &.{"item"}, &.{})}),
        node("fit", &.{"fit"}, &.{node("held", &.{"held"}, &.{})}),
        node("placed", &.{"placed"}, &.{node("filling", &.{"filling"}, &.{})}),
        node("logical", &.{"logical"}, &.{node("turned", &.{"inner"}, &.{})}),
    } };
    const sheet =
        \\.page { display: flow-root; position: relative; width: 400px; height: 400px }
        \\.gutter, .fit, .placed, .logical { display: block }
        \\.gutter { padding-inline: max(16px, 50% - 150px); padding-block: min(5%, 7px) }
        \\.inner { height: 10px }
        \\.outer { box-sizing: border-box; width: 100px; height: 60px; padding: max(5%, 3px) }
        \\.content { box-sizing: content-box; width: 100px; height: 10px; padding: max(5%, 3px) 0 0 clamp(1px, 10%, 30px) }
        \\.row { display: flex; flex-direction: row; padding: 0 max(10%, 5px); height: 30px }
        \\.item { height: 30px; flex: 1 1 0 }
        \\.fit { width: fit-content; padding-left: max(10%, 5px) }
        \\.held { width: 50px; height: 10px }
        \\.placed { position: absolute; top: 300px; left: 0; width: 200px; height: 60px; padding: max(5%, 3px) }
        \\.filling { width: 100%; height: 100% }
        \\.logical { direction: rtl; padding-inline: max(5%, 1px) max(10%, 1px) }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectRect(&window, "gutter", .{ 0, 0, 400, 24 });
    try expectRect(&window, "inner", .{ 50, 7, 300, 10 });
    try expectRect(&window, "outer", .{ 0, 24, 100, 60 });
    try expectRect(&window, "content", .{ 0, 84, 130, 30 });
    try expectRect(&window, "row", .{ 0, 114, 400, 30 });
    try expectRect(&window, "item", .{ 40, 114, 320, 30 });
    try expectRect(&window, "held", .{ 40, 144, 50, 10 });
    try expectRect(&window, "filling", .{ 20, 320, 160, 20 });
    try expectRect(&window, "turned", .{ 40, 154, 340, 10 });
}

test "a margin and a padding of an inline box resolve max() against the width of its paragraph (css-values-4 §10.9, CSS 2.2 §8.3 and §8.4)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("a", .{});
            inline for (.{ "part", "after" }) |name| {
                const box = ui.open(.{ .id = .named(name), .classes = classes(&.{name}) });
                defer ui.close(box);
                ui.write("b", .{});
            }
        }
    };
    // A letter is 8px wide.
    const plain =
        \\.lines { display: block; font-size: 16px }
        \\.part { margin: 0 max(1%, 3px) 0 max(10%, 5px); padding: 0 min(10%, 12px) 0 max(5%, 6px) }
        \\
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = plain });
    defer window.deinit();
    for ([_]struct { []const u8, f32, f32, f32 }{
        .{ ".lines { width: 200px }", 28, 30, 61 },
        .{ ".lines { width: 400px }", 48, 40, 92 },
        .{ ".lines { width: 40px }", 13, 18, 34 },
    }) |case| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ plain, case[0] });
        defer testing.allocator.free(sheet);
        try window.setSheet(sheet, null);
        try window.frame();
        errdefer std.log.err("{s}", .{case[0]});
        const part = examples.rect(&window, .named("part"));
        try testing.expectApproxEqAbs(case[1], part.x, 1e-3);
        try testing.expectApproxEqAbs(case[2], part.w, 1e-3);
        try testing.expectApproxEqAbs(case[3], examples.rect(&window, .named("after")).x, 1e-3);
    }
}

test "an inset of max() resolves against its side of the containing block (css-values-4 §10.9, css-position-3 §3.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        node("corner", &.{"corner"}, &.{}),
        node("far", &.{"far"}, &.{}),
        node("stretched", &.{"stretched"}, &.{}),
        node("moved", &.{"moved"}, &.{}),
        node("pulled", &.{"pulled"}, &.{}),
    } };
    const sheet =
        \\.page { display: flow-root; position: relative; width: 400px; height: 200px }
        \\.page > * { width: 50px; height: 10px }
        \\.corner { position: absolute; top: max(10%, 5px); left: max(10%, 5px) }
        \\.far { position: absolute; bottom: min(10%, 5px); right: min(-10%, 5px) }
        \\.page > .stretched { position: absolute; inset: max(25%, 1px) max(5%, 30px); width: auto; height: auto }
        \\.moved { position: relative; top: max(10%, 5px); left: calc(max(10%, 5px) - 60px) }
        \\.pulled { position: relative; bottom: max(5%, 5px); right: max(5%, 5px) }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectRect(&window, "corner", .{ 40, 20, 50, 10 });
    try expectRect(&window, "far", .{ 390, 185, 50, 10 });
    try expectRect(&window, "stretched", .{ 30, 50, 340, 100 });
    try expectRect(&window, "moved", .{ -20, 20, 50, 10 });
    try expectRect(&window, "pulled", .{ -20, 0, 50, 10 });
}

test "a sticky box stays within an inset of max() (css-position-3 §3.4)" {
    const root: Element = .{ .box = .{ .id = .named("scroller"), .classes = classes(&.{"scroller"}), .scroll = .vertical }, .children = &.{
        node("stuck", &.{"stuck"}, &.{}),
        node("long", &.{"long"}, &.{}),
    } };
    const sheet =
        \\.scroller { display: block; width: 400px; height: 100px }
        \\.stuck { position: sticky; top: max(10%, 5px); height: 10px }
        \\.long { height: 500px }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    const moved = position.stickyShift(window.core.tapeOf(0), examples.find(&window, .named("stuck")), 1);
    try testing.expectEqual(geometry.Point{ .y = 10 }, moved);
}

test "a side takes a calculation by inherit, zoom scales its lengths, and a window of another size works it out again" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        node("outer", &.{"outer"}, &.{node("inner", &.{"inner"}, &.{node("leaf", &.{"leaf"}, &.{})})}),
        node("zoomed", &.{"zoomed"}, &.{node("large", &.{"leaf"}, &.{})}),
        node("placed", &.{"placed"}, &.{node("taking", &.{"taking"}, &.{})}),
    } };
    const sheet =
        \\.page { display: flow-root; position: relative; width: 100vw; height: 200px }
        \\.outer, .inner, .zoomed, .placed { display: block }
        \\.outer { padding: 0 max(10%, 30px); margin-left: max(10%, 15px) }
        \\.inner { padding-left: inherit; margin: inherit }
        \\.leaf { height: 10px }
        \\.zoomed { zoom: 2; padding-left: min(50%, 20px); margin-left: min(50%, 10px) }
        \\.placed { position: absolute; left: max(10%, 5px); top: 100px; width: 200px; height: 50px }
        \\.taking { position: absolute; left: inherit; top: 0; width: 10px; height: 10px }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try window.resize(.{ .w = 400, .h = 200 }, 1);
    try window.frame();
    // 400: the outer margin is 40 and its padding 40, which leave 280 to
    // the inner one, whose margin is 28 and whose padding is 30.
    try expectRect(&window, "outer", .{ 40, 0, 360, 10 });
    try expectRect(&window, "inner", .{ 108, 0, 252, 10 });
    try expectRect(&window, "leaf", .{ 138, 0, 222, 10 });
    try expectRect(&window, "large", .{ 60, 10, 340, 20 });
    try expectRect(&window, "taking", .{ 60, 100, 10, 10 });
    try window.resize(.{ .w = 1000, .h = 200 }, 1);
    try window.frame();
    try expectRect(&window, "outer", .{ 100, 0, 900, 10 });
    try expectRect(&window, "leaf", .{ 340, 0, 560, 10 });
    try expectRect(&window, "taking", .{ 120, 100, 10, 10 });
}

test "a class keeps the calculation of each side, and a class over it replaces only the sides it sets" {
    const app = comptime compiled_classes.sheet(
        \\.sides { margin: max(10%, 5px) 3px; padding: 1px max(10%, 5px); inset: 0 max(10%, 5px) }
        \\.left { margin-left: 4px; margin-top: 2px; padding-left: 3px; inset: 1px }
        \\.right { padding-right: max(20%, 7px) }
    );
    const sides = app.class("sides").box;
    const held = sides.lengths.?.?;
    try testing.expect(held.calculations.margin.top != null and held.calculations.margin.bottom != null and held.calculations.margin.left == null);
    try testing.expect(held.calculations.inset.left != null and held.calculations.inset.top == null);
    try testing.expectEqual(5, sides.padding.?.left);

    const over = comptime app.class("sides").with(app.class("left")).box;
    const merged = over.lengths.?.?;
    try testing.expect(merged.calculations.margin.top == null and merged.calculations.margin.bottom != null);
    try testing.expect(merged.calculations.padding.left == null and merged.calculations.padding.right != null);
    try testing.expect(!merged.calculations.inset.isAny());
    try testing.expectEqual(3, over.padding.?.left);
    try testing.expectEqual(0, merged.padding.left);

    const right = comptime app.class("left").with(app.class("right")).box;
    try testing.expect(right.lengths.?.?.calculations.padding.right != null);
    try testing.expectEqual(3, right.padding.?.left);
}

/// A page of three boxes, whose class `on` is a value behind a pointer.
const Moving = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Moving, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        inline for (.{ "from", "framed", "placed" }) |name| {
            const both: []const Tape.Class = &.{ .named(name), .named("on") };
            ui.close(ui.open(.{ .id = .named(name), .classes = both[0..if (props.is_on.*) 2 else 1] }));
        }
    }
};

test "a side that a function gives moves to a length, one that an anchor gives moves to no other, and a motion over one shows its own value" {
    const sheet =
        \\.page { display: flow-root; position: relative; width: 400px; height: 300px }
        \\.page > * { height: 10px; transition: margin 1s linear allow-discrete, left 1s linear allow-discrete }
        \\.from { margin-left: max(10%, 5px) }
        \\.from.on { margin-left: 100px }
        \\.framed { margin-left: max(10%, 5px) }
        \\.framed.on { animation: slide 1s linear }
        \\.placed { position: absolute; width: 10px; left: anchor(--none right, 40px) }
        \\.placed.on { left: 0 }
        \\@keyframes slide { from { margin-left: 0px } to { margin-left: 100px } }
    ;
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Moving, .{ .is_on = &is_on }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try expectRect(&window, "from", .{ 40, 0, 360, 10 });
    try expectRect(&window, "placed", .{ 40, 20, 10, 10 });
    is_on = true;
    window.invalidate();
    try window.frame();
    try expectRect(&window, "framed", .{ 0, 10, 400, 10 });
    try window.runTimers(.fromNanoseconds(std.time.ns_per_s / 4));
    try window.runFrameTimers();
    try window.frame();
    try expectRect(&window, "from", .{ 55, 0, 345, 10 });
    try expectRect(&window, "framed", .{ 25, 10, 375, 10 });
    try expectRect(&window, "placed", .{ 0, 20, 10, 10 });
}
