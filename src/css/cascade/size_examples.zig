//! Sizes that only layout resolves: math functions that compare a length
//! with a percentage (css-values-4 §10.9), and `stretch` (css-sizing-4 §6.1).

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const image = @import("../../image.zig");
const Core = @import("../../Window.zig");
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

test "a box that is laid out as a root adds its padding once to a size that stretches, a share and a basis (css-sizing-3 §3.3, css-sizing-4 §6.1)" {
    const items = [_]Element{ leaf("stretched", &.{ "inline", "stretched" }), leaf("half", &.{ "inline", "half" }), leaf("least", &.{ "inline", "least" }) };
    const root: Element = .{ .box = .{ .id = .named("root"), .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"line"}) }, .children = &items },
    } };
    const sheet =
        \\.page { display: block; width: 400px; height: 10px; padding: 5px 0; flex: none }
        \\.line { display: block; width: 100px }
        \\.inline { display: inline-block; height: 10px; margin: 0 5px; padding: 0 3px }
        \\.stretched { width: stretch }
        \\.half { width: min(50%, 1000px) }
        \\.least { width: 0; min-width: stretch }
        \\
    ;
    inline for (.{
        .{ "* { box-sizing: border-box } .page { flex-basis: 60px }", 50, 60 },
        .{ "* { box-sizing: content-box } .page { flex-basis: 60px }", 56, 70 },
        .{ "* { box-sizing: content-box } .page { flex-basis: min(50%, 60px) }", 56, 70 },
        .{ "* { box-sizing: content-box } .page { flex-basis: stretch }", 56, 600 },
    }) |case| {
        errdefer std.debug.print("under {s}\n", .{case[0]});
        var window = try examples.open(&root, sheet ++ case[0]);
        defer window.deinit();
        try expectSize(&window, "stretched", 90, 10);
        try expectSize(&window, "half", case[1], 10);
        try expectSize(&window, "least", 90, 10);
        try testing.expectEqual(case[2], examples.rect(&window, .named("root")).h);
    }
}

test "a height that stretches counts no margin that could collapse with its containing block's (css-sizing-4 §6.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"high"}) }, .children = &.{leaf("both", &.{"tall"})} },
        .{ .box = .{ .classes = classes(&.{ "high", "padded" }) }, .children = &.{leaf("below", &.{"tall"})} },
        .{ .box = .{ .classes = classes(&.{ "high", "root" }) }, .children = &.{leaf("neither", &.{"tall"})} },
        .{ .box = .{ .classes = classes(&.{"high"}) }, .children = &.{leaf("floated", &.{ "tall", "floated" })} },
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
        \\.floated { float: left; width: 10px }
        \\.least { min-height: stretch }
        \\.most { height: 500px; max-height: stretch }
        \\.after { height: 10px }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "both", 400, 100);
    try expectSize(&window, "below", 400, 80);
    try expectSize(&window, "neither", 400, 50);
    try expectSize(&window, "floated", 10, 50);
    try expectSize(&window, "least", 400, 100);
    try expectSize(&window, "most", 400, 100);
    // No margin collapses through a box with a least height, though it is
    // empty: 20 stand above it and not 30.
    try testing.expectEqual(20, examples.rect(&window, .named("least")).y - examples.rect(&window, .named("floated")).y - 50 - 30);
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

/// An element named `name` of the classes `list` that holds two words, each
/// 40 pixels wide, which break after the first where there is no room: its
/// min-content width is 40 and its max-content width 80.
fn words(comptime name: []const u8, comptime list: []const []const u8) Element {
    return comptime .{ .box = .{ .id = .named(name), .classes = classes(list) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"words"}) }, .children = &.{ leaf(name ++ " one", &.{"word"}), leaf(name ++ " two", &.{"word"}) } },
    } };
}

const word_sheet =
    \\.words { display: flex; flex-flow: wrap }
    \\.word { width: 40px; height: 10px }
    \\
;

test "a flex item whose size across stretches is as large as its line, and as its content while the line sizes to it (css-sizing-4 §6.1, css-flexbox-1 §9.4)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"lines"}) }, .children = &.{ leaf("beside", &.{"down"}), leaf("tall", &.{"tall"}), leaf("alone", &.{"down"}), leaf("held", &.{ "down", "held" }) } },
        .{ .box = .{ .classes = classes(&.{"columns"}) }, .children = &.{ leaf("above", &.{"across"}), leaf("wide", &.{"wide"}), leaf("next", &.{"across"}) } },
    } };
    const sheet =
        \\.page { display: block; width: 400px }
        \\.page > * { display: flex; align-items: start }
        \\.lines { flex-flow: wrap; width: 100px }
        \\.down { width: 40px; height: stretch; padding: 2px; margin: 3px 0 4px; box-sizing: border-box }
        \\.tall { width: 60px; height: 50px }
        \\.held { max-height: 30px }
        \\.columns { flex-flow: column wrap; align-content: start; width: 100px; height: 60px }
        \\.across { width: stretch; height: 30px; margin: 0 5px }
        \\.wide { width: 150px; height: 30px }
    ;
    var window = try examples.open(&root, sheet);
    defer window.deinit();
    try expectSize(&window, "beside", 40, 43);
    // Its line holds nothing higher than its padding.
    try expectSize(&window, "alone", 40, 4);
    try expectSize(&window, "held", 40, 4);
    // The first line of the column is as wide as its widest item, and the
    // second as its container.
    try expectSize(&window, "above", 140, 30);
    try expectSize(&window, "next", 90, 30);
}

test "a share of a height that nothing makes definite is no minimum and no maximum of a flex item (CSS 2.2 §10.7, css-sizing-4 §6.1)" {
    const items = [_]Element{ leaf("least", &.{ "low", "least" }), leaf("most", &.{ "high", "most" }), leaf("stretched", &.{ "low", "stretched" }), leaf("capped", &.{ "high", "capped" }) };
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"column"}) }, .children = &items },
    } };
    const sheet =
        \\.page { display: block; width: 400px }
        \\.column { display: flex; flex-flow: column; align-items: stretch }
        \\.column > * { flex-shrink: 0 }
        \\.low { height: 10px }
        \\.high { height: 90px }
        \\.least { min-height: 50% }
        \\.most { max-height: 25% }
        \\.stretched { min-height: stretch }
        \\.capped { max-height: stretch }
        \\
    ;
    inline for (.{
        .{ "", 10, 90, 10, 90 },
        // A limit cuts the column and makes no height definite.
        .{ ".column { max-height: 60px }", 10, 90, 10, 90 },
        .{ ".column { height: 60px }", 30, 15, 60, 60 },
    }) |case| {
        errdefer std.debug.print("under {s}\n", .{case[0]});
        var window = try examples.open(&root, sheet ++ case[0]);
        defer window.deinit();
        try expectSize(&window, "least", 400, case[1]);
        try expectSize(&window, "most", 400, case[2]);
        try expectSize(&window, "stretched", 400, case[3]);
        try expectSize(&window, "capped", 400, case[4]);
    }
}

test "a fit-content limit fits the content in what its margins leave, over a length and a share (css-sizing-3 §3.2, §5.1)" {
    const items = [_]Element{
        words("least", &.{ "none", "least" }),
        words("most", &.{ "large", "most" }),
        words("half", &.{ "half", "least" }),
        words("double", &.{ "double", "most" }),
    };
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .classes = classes(&.{"around"}) }, .children = &items },
    } };
    const sheet = word_sheet ++
        \\.page { display: block; width: 400px }
        \\.around { width: 70px }
        \\.around > * { margin: 0 5px }
        \\.none { width: 0 }
        \\.large { width: 300px }
        \\.half { width: 10% }
        \\.double { width: 200% }
        \\.least { min-width: fit-content }
        \\.most { max-width: fit-content }
        \\
    ;
    inline for (.{
        ".around { display: flex; flex-direction: column }",
        ".around { display: flex; flex-direction: column; align-items: stretch }",
        ".around { display: flex; flex-flow: column wrap }",
        ".around { display: flex; flex-flow: column wrap; align-items: stretch }",
        ".around { display: block }",
        ".around { display: block } .around > * { float: left }",
        ".around { display: grid }",
        ".around { display: block } .around > * { display: inline-block }",
    }) |display| {
        errdefer std.debug.print("under {s}\n", .{display});
        var window = try examples.open(&root, sheet ++ display);
        defer window.deinit();
        inline for (.{ "least", "most", "half", "double" }) |name| try expectSize(&window, name, 60, 20);
    }
}

test "a paragraph with a width contributes the size of its content where a limit of it says so (css-sizing-3 §5.2)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .classes = classes(&.{"page"}) });
            defer ui.close(root);
            inline for (.{ "least", "raised", "cut", "plain" }) |name| {
                const float = ui.open(.{ .id = .named(name), .classes = classes(&.{"float"}) });
                defer ui.close(float);
                const p = ui.openParagraph(.{ .classes = classes(&.{name}) }, .{});
                defer ui.closeParagraph(p);
                ui.write("some words", .{});
            }
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet =
        \\.page { display: block; width: 0; font-size: 10px; line-height: 10px }
        \\.float { display: block; float: left; clear: both }
        \\.float > * { display: block }
        \\.least { width: min-content }
        \\.raised { width: 0; min-width: min-content }
        \\.cut { width: 300px; max-width: min-content }
        \\.plain { width: 0 }
    });
    defer window.deinit();
    try window.frame();
    // The longer word has five letters, each half as wide as the font is high.
    inline for (.{ "least", "raised", "cut" }) |name| try expectSize(&window, name, 25, 20);
    try expectSize(&window, "plain", 0, 20);
}

test "a fit-content grid item contributes its min-content size, whatever its track is held to (css-grid-2 §12.5)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("grid"), .classes = classes(&.{"grid"}) }, .children = &.{words("item", &.{"item"})} },
    } };
    const sheet = word_sheet ++
        \\.page { display: block; width: 400px }
        \\.grid { display: grid; width: max-content; grid-template-columns: minmax(auto, 25px) }
        \\
    ;
    inline for (.{ .{ "auto", 25 }, .{ "fit-content", 40 }, .{ "min-content", 40 }, .{ "fit-content(50%)", 25 } }) |case| {
        errdefer std.debug.print("width: {s}\n", .{case[0]});
        var window = try examples.open(&root, sheet ++ ".item { width: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[1], examples.rect(&window, .named("grid")).w);
    }
}

/// A page of one element of the class `around` that holds a clear picture 20
/// by 20 of the class `shown`, styled by `sheet`.
fn openPicture(sheet: []const u8, comptime is_paragraph: bool) !TestWindow {
    const texels: [20 * 20 * 4]u8 = @splat(0);
    const bytes = try image.encodePng(testing.allocator, 20, 20, &texels);
    defer testing.allocator.free(bytes);
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{.{
        .box = .{ .id = .named("around"), .classes = classes(&.{"around"}) },
        .is_paragraph = is_paragraph,
        .children = &.{.{ .box = .{ .id = .named("shown"), .classes = classes(&.{"shown"}) }, .picture = bytes }},
    }} };
    return examples.open(&root, sheet);
}

test "a picture that a column flexes takes the width that goes with its new height, unless the column stretches it (css-flexbox-1 §9.4)" {
    inline for (.{
        .{ "align-self: flex-start", 0, 60 },
        .{ "align-self: center", 20, 60 },
        .{ "align-self: flex-end", 40, 60 },
        .{ "margin: 0 auto", 20, 60 },
        .{ "margin-left: auto", 40, 60 },
        .{ "align-self: flex-start; max-width: 50%", 0, 50 },
        .{ "align-self: stretch", 0, 100 },
        .{ "align-self: flex-start; width: 30px", 0, 30 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try openPicture(".page { display: block } .around { display: flex; flex-direction: column; width: 100px; height: 60px } .shown { flex: 1; min-height: 0; " ++ case[0] ++ " }", false);
        defer window.deinit();
        const rect = examples.rect(&window, .named("shown"));
        try testing.expectEqual(60, rect.h);
        try testing.expectEqual(case[1], rect.x);
        try testing.expectEqual(case[2], rect.w);
    }
}

test "a column looks again for a picture only where its new height gives it another width" {
    inline for (.{
        .{ "align-self: flex-start", true },
        .{ "align-self: flex-start; width: max-content", true },
        .{ "margin-left: auto", true },
        .{ "width: 100%", false },
        .{ "align-self: flex-start; width: 100%", false },
        .{ "align-self: flex-start; width: 40px", false },
        .{ "align-self: stretch", false },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try openPicture(".page { display: block } .around { display: flex; flex-direction: column; width: 100px; height: 60px } .shown { flex: 1 1 0; min-height: 0; " ++ case[0] ++ " }", false);
        defer window.deinit();
        const scratch = window.core.views.items(.tape)[Core.root].layout_scratch.?;
        try testing.expectEqual(case[1], scratch.ratio_container != .none);
    }
}

test "a picture is as wide as the limits of its height make it, whatever room it has (CSS 2.2 §10.3.6, §10.4)" {
    inline for (.{ "display: inline", "display: block", "float: left" }) |display| inline for (.{ true, false }) |is_paragraph| {
        errdefer std.log.err("{s} in a paragraph {}", .{ display, is_paragraph });
        var window = try openPicture(".page, .around { display: block } .around { width: 50px } .shown { min-height: 80px; max-width: max-content; " ++ display ++ " }", is_paragraph);
        defer window.deinit();
        const rect = examples.rect(&window, .named("shown"));
        try testing.expectEqual(80, rect.w);
        try testing.expectEqual(80, rect.h);
    };
}

test "a limit of content of a picture whose height is a share is what goes with that height (css-sizing-3 §5.1, CSS 2.2 §10.4)" {
    inline for (.{ true, false }) |is_paragraph| {
        errdefer std.log.err("in a paragraph {}", .{is_paragraph});
        var window = try openPicture(".page, .around, .shown { display: block } .around { width: 200px; height: 100px } .shown { height: 50%; max-width: max-content }", is_paragraph);
        defer window.deinit();
        const rect = examples.rect(&window, .named("shown"));
        try testing.expectEqual(.{ 50, 50 }, .{ rect.w, rect.h });
    }
}

test "the limits of a height hold the sizes of content of a box with a ratio, and are no less than its padding (css-sizing-4 §5.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{
        .{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}) }, .children = &.{.{ .box = .{ .classes = classes(&.{"inner"}) } }} },
    } };
    inline for (.{
        .{ "float: left; aspect-ratio: 1; min-height: 80px; max-width: min-content", 80, 80 },
        .{ "float: left; aspect-ratio: 1; min-height: 80px; max-width: max-content", 80, 80 },
        .{ "float: left; aspect-ratio: 1; min-height: 80px; max-width: 30px", 30, 80 },
        .{ "box-sizing: border-box; padding: 20px; aspect-ratio: 2; max-height: 20px", 80, 40 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try examples.open(&root, ".page { display: block; width: 300px } .inner { width: 10px } .box, .inner { display: block } .box { " ++ case[0] ++ " }");
        defer window.deinit();
        const rect = examples.rect(&window, .named("box"));
        try testing.expectEqual(case[1], rect.w);
        try testing.expectEqual(case[2], rect.h);
    }
}

test "a share of the width of a box that shrinks to fit is of its widest line with no share in it (css-sizing-3 §5.2.1)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{.{
        .box = .{ .id = .named("around"), .classes = classes(&.{"around"}) },
        .is_paragraph = true,
        .children = &.{.{ .box = .{ .id = .named("share"), .classes = classes(&.{"share"}) }, .children = &.{.{ .box = .{ .classes = classes(&.{"inner"}) } }} }},
    }} };
    inline for (.{ "float: left", "position: absolute", "width: min-content" }) |shrinks| {
        errdefer std.log.err("{s}", .{shrinks});
        var window = try examples.open(&root, ".page, .around, .inner { display: block } .share { display: inline-block; width: 50% } .inner { width: 80px; height: 9px } .around { " ++ shrinks ++ " }");
        defer window.deinit();
        try testing.expectEqual(80, examples.rect(&window, .named("around")).w);
        try testing.expectEqual(40, examples.rect(&window, .named("share")).w);
    }
}

test "a basis takes the place of the height of an item in a column, which its content has shares of once it is flexed (css-flexbox-1 §7.2, §9.8)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"column"}) }, .children = &.{
        .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) }, .children = &.{.{ .box = .{ .id = .named("share"), .classes = classes(&.{"share"}) } }} },
    } };
    // No share of it is of the height that the basis hides, so that none holds
    // the item to more than its basis.
    inline for (.{ "horizontal-tb", "vertical-rl" }) |mode| {
        inline for (.{ .{ "", 100 }, .{ ".item { min-height: 120px }", 120 }, .{ ".share { display: grid }", 100 }, .{ ".share { display: table }", 100 } }) |case| {
            errdefer std.log.err("{s} {s}", .{ mode, case[0] });
            var window = try examples.open(&root, ".column { display: flex; flex-direction: column; width: 100px } .item, .share { display: block } .item { flex-basis: 100px; width: 100px; height: 200px; writing-mode: " ++ mode ++ " } .share { height: 100% } " ++ case[0]);
            defer window.deinit();
            inline for (.{ "item", "share" }) |name| try testing.expectEqual(case[1], examples.rect(&window, .named(name)).h);
        }
    }
}

test "a share of the height of an item in a column is of the length that the item flexes to, where the column or the basis is a length, and `auto` elsewhere (css-flexbox-1 §9.8)" {
    const box: Element = .{ .box = .{ .classes = classes(&.{"page"}) }, .children = &.{.{
        .box = .{ .classes = classes(&.{"around"}) },
        .children = &.{.{ .box = .{ .id = .named("shown"), .classes = classes(&.{"shown"}) } }},
    }} };
    // A picture falls back on its own 20px, and a box on the width of the
    // item. The width of a box is not asked for where it waits for the column.
    inline for (.{
        .{ "auto", "1 1 100px", 100, 100 },
        .{ "auto", "1 1 content", 20, 80 },
        .{ "auto", "1 1 0%", 20, 80 },
        .{ "150px", "1 1 100px", 150, null },
        .{ "150px", "1 1 0%", 150, null },
        .{ "150px", "0 0 100px", 100, 100 },
    }) |case| {
        errdefer std.log.err("{s} in {s}", .{ case[1], case[0] });
        const sheet = ".page { display: flex; flex-direction: column; height: " ++ case[0] ++ " } .around, .shown { display: block } .around { width: 80px; height: 200px; min-height: 0; flex: " ++ case[1] ++ " } .shown { height: 100%; aspect-ratio: 1 }";
        var pictured = try openPicture(sheet, false);
        defer pictured.deinit();
        const picture = examples.rect(&pictured, .named("shown"));
        try testing.expectEqual(.{ case[2], case[2] }, .{ picture.w, picture.h });
        const side: f32 = @as(?f32, case[3]) orelse continue;
        var window = try examples.open(&box, sheet);
        defer window.deinit();
        const rect = examples.rect(&window, .named("shown"));
        try testing.expectEqual(.{ side, side }, .{ rect.w, rect.h });
    }
}

test "an item whose lines run across those of its container takes a basis that is a size of its content (css-flexbox-1 §7.2)" {
    const root: Element = .{ .box = .{ .id = .named("around"), .classes = classes(&.{"around"}) }, .children = &.{.{
        .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) },
        .is_paragraph = true,
        .children = &.{ .{ .box = .{ .id = .named("one"), .classes = classes(&.{"part"}) } }, .{ .box = .{ .id = .named("two"), .classes = classes(&.{"part"}) } } },
    }} };
    inline for (.{
        .{ "row", "min-content", 100, 75 },
        .{ "row", "max-content; width: 300px", 100, 75 },
        .{ "column", "min-content", 75, 50 },
        .{ "column", "max-content", 75, 100 },
    }) |case| {
        errdefer std.log.err("{s} {s}", .{ case[0], case[1] });
        var window = try examples.open(&root, ".around { display: flex; align-items: stretch; width: 75px; height: 75px; flex-direction: " ++ case[0] ++ " } .item { display: block; flex-shrink: 0; min-width: 0; min-height: 0; writing-mode: vertical-rl; flex-basis: " ++ case[1] ++ " } .part { display: block; float: left; width: 50px; height: 50px }");
        defer window.deinit();
        const rect = examples.rect(&window, .named("item"));
        try testing.expectEqual(case[2], rect.w);
        try testing.expectEqual(case[3], rect.h);
    }
}

test "the least width of a paragraph holds its widest float, by the least width of the float's content (css-sizing-3 §2.1)" {
    const root: Element = .{ .box = .{ .id = .named("around"), .classes = classes(&.{"around"}) }, .children = &.{.{
        .box = .{ .id = .named("lines"), .classes = classes(&.{"lines"}) },
        .is_paragraph = true,
        .children = &.{
            .{ .box = .{ .classes = classes(&.{"word"}) } },
            .{ .box = .{ .id = .named("float"), .classes = classes(&.{"float"}) }, .is_paragraph = true, .children = &.{ .{ .box = .{ .classes = classes(&.{"part"}) } }, .{ .box = .{ .classes = classes(&.{"part"}) } } } },
        },
    }} };
    inline for (.{
        .{ "width: min-content", "", 50 },
        .{ "width: min-content", "width: 60px", 60 },
        .{ "width: min-content", "margin-left: 5px; padding-right: 50%", 55 },
        .{ "width: max-content", "", 110 },
        .{ "float: left", "", 50 },
        .{ "position: absolute", "", 50 },
    }) |case| {
        errdefer std.log.err("{s}, {s}", .{ case[0], case[1] });
        var window = try examples.open(&root, ".around, .lines { display: block } .around { position: relative; width: 20px } .word { display: inline-block; width: 10px; height: 9px } .float { float: left; display: block } .part { display: inline-block; width: 50px; height: 9px } .lines { " ++ case[0] ++ " } .float { " ++ case[1] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[2], examples.rect(&window, .named("lines")).w);
    }
}
