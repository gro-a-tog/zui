//! Sizes that only layout resolves: math functions that compare a length
//! with a percentage (css-values-4 §10.9), and `stretch` (css-sizing-4 §6.1).

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const compiled_classes = @import("../classes.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;

/// An element named `name` of the classes `list` that holds nothing.
fn leaf(comptime name: []const u8, comptime list: []const []const u8) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(list) } };
}

fn expectSize(window: *const TestWindow, comptime name: []const u8, w: f32, h: f32) !void {
    const rect = examples.rect(window, .named(name));
    errdefer std.debug.print("{s} is {d} by {d}\n", .{ name, rect.w, rect.h });
    try testing.expectApproxEqAbs(w, rect.w, 1e-3);
    try testing.expectApproxEqAbs(h, rect.h, 1e-3);
}

test "min(), max(), clamp() and round() of a length and a percentage size a block, an item and an absolute box in layout (css-values-4 §10.9)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        leaf("min", &.{"min"}),
        leaf("max", &.{"max"}),
        leaf("clamp", &.{"clamp"}),
        leaf("round", &.{"round"}),
        leaf("limits", &.{"limits"}),
        .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{ leaf("item", &.{"item"}), leaf("basis", &.{"basis"}) } },
        .{ .box = .{ .classes = classes(&.{"grid"}) }, .children = &.{leaf("cell", &.{ "min", "tall" })} },
        leaf("placed", &.{ "min", "placed" }),
    } };
    const sheet =
        \\.page { display: block; position: relative; width: 400px; height: 300px }
        \\.page > * { height: 10px }
        \\.min { width: min(100%, 250px) }
        \\.max { width: max(25%, 5em, 60px); font-size: 10px }
        \\.clamp { width: clamp(50px, 50% - 20px, 300px); height: max(5%, 3px) }
        \\.round { width: round(down, 33%, 50px) }
        \\.limits { min-width: max(50px, 20%); max-width: min(40%, 1000px) }
        \\.row { display: flex; flex-direction: row; height: 40px }
        \\.item { box-sizing: content-box; width: min(50%, 1000px); padding: 5px; height: min(50%, 15px) }
        \\.basis { flex: 0 0 min(10%, 30px) }
        \\.grid { display: grid; grid-template-columns: 200px 200px; grid-template-rows: 100px; height: 100px }
        \\.tall { height: max(30%, 20px) }
        \\.placed { position: absolute; top: 0; left: 0; height: min(100%, 77px) }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "min", 250, 10);
    try expectSize(&window, "max", 100, 10);
    try expectSize(&window, "clamp", 180, 15);
    try expectSize(&window, "round", 100, 10);
    try expectSize(&window, "limits", 160, 10);
    try expectSize(&window, "item", 210, 25);
    try expectSize(&window, "basis", 30, 0);
    try expectSize(&window, "cell", 200, 30);
    try expectSize(&window, "placed", 250, 77);

    // The compiler reads the same sizes into a class.
    const app = comptime compiled_classes.sheet(".min { width: min(100%, 250px) } .over { width: 50% }");
    try testing.expect(app.class("min").box.lengths.?.?.calculations.width != null);
    try testing.expectEqual(null, app.class("min").with(app.class("over")).box.lengths.?);
}

test "a row aligns the last baseline of a row whose item has a height that only layout works out (css-flexbox-1 §8.5)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        leaf("high", &.{"high"}),
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .children = &.{leaf("item", &.{"item"})} },
    } };
    const sheet =
        \\.page { display: flex; flex-direction: row; align-items: last baseline; width: min(50%, 200px); height: min(50%, 150px) }
        \\.high { width: 10px; height: 40px }
        \\.inner { display: flex; flex-direction: row; align-items: flex-start; height: 100px }
        \\.item { width: 10px; height: 5px; min-height: max(10%, 30px) }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "item", 10, 30);
    try testing.expectEqual(examples.rect(&window, .named("high")).y + 10, examples.rect(&window, .named("inner")).y);
}

test "a size that stretches is its containing block's less its margins (css-sizing-4 §6.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        leaf("block", &.{"block"}),
        .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{leaf("item", &.{"item"})} },
        leaf("placed", &.{"placed"}),
        leaf("inset", &.{"inset"}),
        .{ .box = .{ .classes = classes(&.{"inner"}) }, .children = &.{leaf("static", &.{"static"})} },
        .{ .box = .{ .classes = classes(&.{"open"}) }, .children = &.{.{ .box = .{ .id = .named("auto"), .classes = classes(&.{"high"}) }, .children = &.{leaf("inside", &.{"block"})} }} },
        leaf("limited", &.{"limited"}),
    } };
    const sheet =
        \\.page { display: block; position: relative; width: 400px; height: 300px }
        \\.block { box-sizing: content-box; width: stretch; height: 20px; margin: 0 10px 0 5%; padding: 3px }
        \\.row { display: flex; flex-direction: row; height: 50px; width: 200px }
        \\.item { box-sizing: content-box; width: 10px; height: -webkit-fill-available; margin: 5px 0 10px; align-self: start; border: 2px solid; padding: 1px }
        \\.placed { position: absolute; width: stretch; height: stretch; margin: 20px }
        \\.inset { position: absolute; width: stretch; height: stretch; left: 30px; bottom: 100px; margin-top: 10px }
        \\.inner { display: block; height: 0; margin-left: 40px }
        \\.static { position: absolute; width: stretch; height: 1px }
        \\.open { display: block }
        \\.high { display: block; height: stretch }
        \\.limited { width: 1000px; max-width: stretch; margin: 0 50px; height: 5px }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "block", 370, 26);
    try expectSize(&window, "item", 16, 35);
    try expectSize(&window, "placed", 360, 260);
    // Between its insets, or from its static position.
    try expectSize(&window, "inset", 370, 190);
    try expectSize(&window, "static", 360, 1);
    // Of a height that is `auto`, it is `auto`.
    try expectSize(&window, "auto", 400, 26);
    try expectSize(&window, "limited", 300, 5);
}

test "a height that stretches counts no margin that could collapse with its containing block's (css-sizing-4 §6.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"high"}) }, .children = &.{leaf("both", &.{"tall"})} },
        .{ .box = .{ .classes = classes(&.{ "high", "padded" }) }, .children = &.{leaf("below", &.{"tall"})} },
        .{ .box = .{ .classes = classes(&.{ "high", "root" }) }, .children = &.{leaf("neither", &.{"tall"})} },
        .{ .box = .{ .classes = classes(&.{"high"}) }, .children = &.{leaf("least", &.{"least"})} },
        .{ .box = .{ .classes = classes(&.{"high"}) }, .children = &.{leaf("most", &.{"most"})} },
        leaf("after", &.{"after"}),
    } };
    const sheet =
        \\.page { display: block; width: 400px; height: 900px }
        \\.high { display: block; height: 100px }
        \\.high > * { display: block; margin: 20px 0 30px }
        \\.padded { box-sizing: content-box; padding-top: 1px }
        \\.root { display: flow-root }
        \\.tall { height: stretch }
        \\.least { min-height: stretch }
        \\.most { height: 500px; max-height: stretch }
        \\.after { height: 10px }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "both", 400, 100);
    try expectSize(&window, "below", 400, 80);
    try expectSize(&window, "neither", 400, 50);
    try expectSize(&window, "least", 400, 100);
    try expectSize(&window, "most", 400, 100);
    // No margin collapses through a box with a least height, though it is
    // empty: 20 stand above it and not 30.
    try testing.expectEqual(20, examples.rect(&window, .named("least")).y - examples.rect(&window, .named("neither")).y - 50 - 30);
}

test "a flex item whose size across stretches fills its line, and a limit that is a share of no definite height is none (css-sizing-4 §6.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{ "row", "wraps" }) }, .children = &.{ leaf("long", &.{"tall"}), leaf("other", &.{"block"}), leaf("alone", &.{"tall"}) } },
        .{ .box = .{ .classes = classes(&.{ "row", "wraps", "definite" }) }, .children = &.{ leaf("held", &.{ "tall", "margins" }), leaf("beside", &.{"block"}) } },
        .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{ leaf("most", &.{ "tall", "limited" }), leaf("single", &.{"block"}) } },
        .{ .box = .{ .classes = classes(&.{"tower"}) }, .children = &.{ leaf("wide", &.{"across"}), leaf("wider", &.{"block"}), leaf("second", &.{"across"}) } },
        .{ .box = .{ .classes = classes(&.{"open"}) }, .children = &.{.{ .box = .{ .id = .named("least"), .classes = classes(&.{"least"}) }, .children = &.{leaf("inside", &.{"block"})} }} },
        .{ .box = .{ .classes = classes(&.{"open"}) }, .children = &.{leaf("most of none", &.{"capped"})} },
        .{ .box = .{ .classes = classes(&.{ "open", "definite" }) }, .children = &.{leaf("most of some", &.{"capped"})} },
    } };
    const sheet =
        \\.page { display: block; width: 400px; height: 900px }
        \\.row { display: flex; flex-direction: row; align-items: flex-start; align-content: flex-start; flex-shrink: 0; width: 100px }
        \\.wraps { flex-wrap: wrap }
        \\.definite { height: 200px }
        \\.block { flex-shrink: 0; width: 25px; height: 150px }
        \\.tall { flex-shrink: 0; width: 75px; height: stretch; border: 3px solid }
        \\.margins { margin: 5px 0 10px }
        \\.limited { max-height: 40px; align-self: flex-end }
        \\.tower { display: flex; flex-flow: column wrap; align-content: flex-start; width: 20px; height: 160px; flex-shrink: 0 }
        \\.across { flex-shrink: 0; width: stretch; height: 10px }
        \\.open { display: flex; flex-direction: column; flex-shrink: 0; min-height: 100px; width: 50px }
        \\.least { display: block; min-height: stretch; flex: 0 1 0px; border: 3px solid }
        \\.capped { width: 10px; height: 150px; max-height: 50% }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "long", 75, 150);
    try expectSize(&window, "alone", 75, 6);
    try expectSize(&window, "held", 75, 185);
    try expectSize(&window, "most", 75, 40);
    try expectSize(&window, "wide", 25, 10);
    try expectSize(&window, "second", 20, 10);
    try expectSize(&window, "least", 31, 6);
    try expectSize(&window, "most of none", 10, 150);
    try expectSize(&window, "most of some", 10, 100);
}

test "a box that stretches beside a float takes the room that the float leaves" {
    const float: Element = .{ .box = .{ .classes = classes(&.{"float"}) } };
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        float,
        leaf("width", &.{ "beside", "width" }),
        leaf("least", &.{ "beside", "least" }),
        leaf("most", &.{ "beside", "most" }),
    } };
    const sheet =
        \\.page { display: block; width: 400px; height: 300px }
        \\.float { float: left; width: 100px; height: 90px }
        \\.beside { display: flow-root; height: 10px }
        \\.width { width: stretch; margin-right: 20px }
        \\.least { width: 0; min-width: stretch }
        \\.most { width: 1000px; max-width: stretch }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "width", 280, 10);
    try expectSize(&window, "least", 300, 10);
    try expectSize(&window, "most", 300, 10);
}

/// A paragraph 200 pixels high with an inline block for each class.
const Lines = struct {
    pub const Props = struct {};

    pub fn render(_: *Lines, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
        defer ui.closeParagraph(p);
        inline for (.{ "size", "least", "most", "stretch" }) |name| {
            ui.close(ui.open(.{ .id = .named(name), .classes = classes(&.{ "part", name }) }));
        }
    }
};

test "a height that only layout works out sizes an inline block in a paragraph of a definite height (css-values-4 §10.9, css-sizing-4 §6.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Lines, .{}, .{ .sheet =
        \\.lines { display: block; width: 300px; height: 200px }
        \\.part { display: inline-block; box-sizing: content-box; width: 10px; padding: 1px 0 }
        \\.size { height: min(50%, 40px) }
        \\.least { min-height: max(10%, 30px) }
        \\.most { height: 1000px; max-height: min(25%, 90px) }
        \\.stretch { height: stretch; margin: 5px 0 }
    });
    defer window.deinit();
    try window.frame();
    try expectSize(&window, "size", 10, 42);
    try expectSize(&window, "least", 10, 32);
    try expectSize(&window, "most", 10, 52);
    try expectSize(&window, "stretch", 10, 190);
}

test "a calc-size() over a size of content sizes the element by its calculation (css-sizing-4 §7)" {
    const inside: Element = .{ .box = .{ .classes = classes(&.{"inside"}) } };
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("twice"), .classes = classes(&.{"twice"}) }, .children = &.{inside} },
        .{ .box = .{ .id = .named("half"), .classes = classes(&.{"half"}) }, .children = &.{inside} },
        .{ .box = .{ .id = .named("most"), .classes = classes(&.{"most"}) }, .children = &.{inside} },
        .{ .box = .{ .classes = classes(&.{"outer"}), .id = .named("outer") }, .children = &.{
            .{ .box = .{ .classes = classes(&.{"added"}) }, .children = &.{inside} },
        } },
        .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{
            .{ .box = .{ .id = .named("least"), .classes = classes(&.{"least"}) }, .children = &.{inside} },
        } },
        .{ .box = .{ .id = .named("ratio"), .classes = classes(&.{"ratio"}) } },
        .{ .box = .{ .id = .named("column"), .classes = classes(&.{"column"}) }, .children = &.{ leaf("first", &.{"inside"}), leaf("second", &.{"inside"}) } },
    } };
    const sheet =
        \\.page { display: block; width: 400px; height: 300px }
        \\.page * { display: block }
        \\.inside { width: 50px; height: 20px }
        \\.twice { height: calc-size(auto, size * 2 + 1px); box-sizing: content-box; padding: 5px 0 }
        \\.half { width: calc-size(auto, size / 2); height: calc-size(min-content, min(size, 15px)) }
        \\.most { width: calc-size(max-content, size + 10%) }
        \\.outer { width: max-content }
        \\.added { width: calc-size(auto, size + 30px) }
        \\.page .row { display: flex; flex-direction: row; width: 0 }
        \\.least { min-width: calc-size(auto, size + 20px) }
        \\.ratio { aspect-ratio: 1 / 2; height: 100px; width: calc-size(auto, size + 50px) }
        \\.page .column { display: flex; flex-flow: column wrap; height: calc-size(auto, min(size, 30px)) }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "twice", 400, 51);
    try expectSize(&window, "half", 200, 15);
    try expectSize(&window, "most", 90, 20);
    try expectSize(&window, "outer", 80, 20);
    try expectSize(&window, "least", 70, 20);
    try expectSize(&window, "ratio", 100, 100);
    // The height is no end of the column's one line.
    try expectSize(&window, "column", 400, 30);
    try testing.expectEqual(examples.rect(&window, .named("first")).x, examples.rect(&window, .named("second")).x);
}

test "a calc-size() gives a flex item that does not shrink a minimum past its content (css-sizing-4 §7, css-flexbox-1 §4.5)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{
        .{ .box = .{ .id = .named("rigid"), .classes = classes(&.{"rigid"}) }, .children = &.{leaf("inside", &.{"inside"})} },
    } };
    const sheet =
        \\.row { display: flex; flex-direction: row; width: 10px; height: 20px }
        \\.rigid { flex-shrink: 0; min-width: calc-size(auto, size + 20px) }
        \\.inside { width: 50px; height: 20px }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "rigid", 70, 20);
}

test "zoom multiplies the lengths of a calculation and no percentage, and a window of another size works it out again" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{ leaf("zoomed", &.{"zoomed"}), leaf("wide", &.{"wide"}) } };
    const sheet =
        \\.page { display: block; width: 100vw; height: 100px }
        \\.page > * { height: 10px }
        \\.zoomed { width: min(100%, 100px); zoom: 2 }
        \\.wide { width: min(50%, 210px) }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "zoomed", 200, 20);
    try window.resize(.{ .w = 1000, .h = 200 }, 1);
    try window.frame();
    try expectSize(&window, "wide", 210, 10);
    try window.resize(.{ .w = 300, .h = 200 }, 1);
    try window.frame();
    try expectSize(&window, "wide", 150, 10);
}

/// A page of four boxes, whose class `on` is a value behind a pointer.
const Moving = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Moving, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        inline for (.{ "from", "to", "limit", "framed" }) |name| {
            const both: []const Tape.Class = &.{ .named(name), .named("on") };
            ui.close(ui.open(.{ .id = .named(name), .classes = both[0..if (props.is_on.*) 2 else 1] }));
        }
    }
};

test "a size that only layout works out moves as the sum of its two ends (css-values-4 §combine-math)" {
    const sheet =
        \\.page { display: block; width: 400px; height: 300px }
        \\.page > * { height: 10px; transition: width 1s linear, min-width 1s linear }
        \\.from { width: min(100%, 200px) }
        \\.from.on { width: 100% }
        \\.to { width: 100% }
        \\.to.on { width: min(100%, 200px) }
        \\.limit { width: 0; min-width: min(100%, 200px) }
        \\.limit.on { min-width: 50px }
        \\.framed { width: min(100%, 200px) }
        \\.framed.on { animation: grow 1s linear }
        \\@keyframes grow { from { width: max(5%, 40px); min-width: min(10%, 7px) } to { width: min(100%, 240px) } }
    ;
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Moving, .{ .is_on = &is_on }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try expectSize(&window, "from", 200, 10);
    try expectSize(&window, "to", 400, 10);
    try expectSize(&window, "limit", 200, 10);
    is_on = true;
    window.invalidate();
    try window.frame();
    try expectSize(&window, "from", 200, 10);
    try expectSize(&window, "framed", 40, 10);
    try window.runTimers(.fromNanoseconds(std.time.ns_per_s / 4));
    try window.runFrameTimers();
    try window.frame();
    try expectSize(&window, "from", 250, 10);
    try expectSize(&window, "to", 350, 10);
    try expectSize(&window, "limit", 163, 10);
    try expectSize(&window, "framed", 90, 10);
}
