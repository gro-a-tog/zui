//! The baselines of css-inline-3 §4, as tests of what a user of zui sees:
//! paragraphs declared in a window on the testing backend, styled by a sheet
//! read at run time, and where their glyphs and their boxes stand. A glyph of the
//! testing font reaches three quarters of its size over its baseline and none
//! below it, the x-height is half the size, and `testing.Text.baselines` has the
//! rest, so each test works its numbers out by hand.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const inline_layout = @import("../../layout/inline.zig");
const VerticalAlign = inline_layout.VerticalAlign;
const TestWindow = @import("../../testing.zig").Window;
const text = @import("../../text.zig");
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const classes = examples.classes;
const computed = examples.computed;
const inherited = examples.inherited;
const rect = examples.rect;

fn box(comptime name: []const u8, comptime children: []const examples.Element) examples.Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .children = children };
}

/// A view whose body is `body`, in a paragraph of class `p`.
fn Page(comptime body: fn (ui: *Ui) void) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .id = .named("p"), .classes = classes(&.{"p"}) }, .{});
            defer ui.closeParagraph(p);
            body(ui);
        }
    };
}

/// A body of "a" and an inline box of class `i` around "b".
fn letterInBox(ui: *Ui) void {
    ui.write("a", .{});
    const inner = ui.open(.{ .classes = classes(&.{"i"}) });
    ui.write("b", .{});
    ui.close(inner);
}

/// A body of "a" and an empty box of class `i`.
fn emptyBox(ui: *Ui) void {
    ui.write("a", .{});
    ui.close(ui.open(.{ .id = .named("i"), .classes = classes(&.{"i"}) }));
}

/// A body of "a" and a paragraph of class `i` with the lines "b", "c" and "d".
fn threeLines(ui: *Ui) void {
    ui.write("a", .{});
    const inner = ui.openParagraph(.{ .classes = classes(&.{"i"}) }, .{});
    ui.write("b\nc\nd", .{});
    ui.closeParagraph(inner);
}

/// A body of "a" and an inline box of class `i` that goes on over two lines.
fn boxOnTwoLines(ui: *Ui) void {
    ui.write("a", .{});
    const inner = ui.open(.{ .classes = classes(&.{"i"}) });
    ui.write("b\nc", .{});
    ui.close(inner);
}

const sheet_of_two = ".p { font-size: 80px; line-height: 100px; white-space: pre } .i { font-size: 40px; line-height: 0px }";

fn openIn(gpa: Allocator, comptime body: fn (ui: *Ui) void, sheet: []const u8) !TestWindow {
    return .init(gpa, testing.io, Page(body), .{}, .{ .sheet = sheet, .size = .{ .w = 400, .h = 400 } });
}

/// How far each glyph of the last frame of `window` stands over the first along
/// `axis`, in the order they paint, written into `out`.
fn raises(window: *TestWindow, comptime axis: enum { up, right }, out: []f32) ![]const f32 {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var first: ?f32 = null;
    var len: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        const at = switch (axis) {
            .up => -record.rect.y - record.rect.h,
            .right => record.rect.x,
        };
        if (first) |start| {
            out[len] = at - start;
            len += 1;
        } else first = at;
    }
    return out[0..len];
}

/// Checks that the glyphs after the first of a page of `body` under `sheet`
/// stand `expected` over the first.
fn expectRaises(comptime body: fn (ui: *Ui) void, sheet: []const u8, expected: []const f32) !void {
    errdefer std.log.err("{s}", .{sheet});
    var window = try openIn(testing.allocator, body, sheet);
    defer window.deinit();
    try window.frame();
    var out: [8]f32 = undefined;
    try testing.expectEqualSlices(f32, expected, try raises(&window, .up, &out));
}

test "an inline box stands with the baseline that alignment-baseline names on that of its parent (css-inline-3 §4.2.2)" {
    // The parent is 80 high and the box 40, so that the two baselines are apart by
    // the share of 40 that the font puts the named one at. CSS 2.2 has the middle
    // of the box, 10 over its baseline, half the x-height over the parent's, 20,
    // and the edges of the box on those of the parent's text.
    inline for (.{
        .{ "baseline", 0 },      .{ "alphabetic", 0 }, .{ "ideographic", -5 }, .{ "central", 15 },
        .{ "mathematical", 12 }, .{ "hanging", 24 },   .{ "middle", 10 },      .{ "text-top", 30 },
        .{ "text-bottom", -10 },
    }) |case| {
        const sheet = ".p { font-size: 80px } .i { font-size: 40px; ";
        try expectRaises(letterInBox, sheet ++ "alignment-baseline: " ++ case[0] ++ " }", &.{case[1]});
        try expectRaises(letterInBox, sheet ++ "vertical-align: " ++ case[0] ++ " }", &.{case[1]});
        // A shift moves it from there.
        try expectRaises(letterInBox, sheet ++ "vertical-align: 3px " ++ case[0] ++ " }", &.{case[1] + 3});
        // The parent's own choice stands in for `baseline`.
        const dominant = if (comptime std.mem.eql(u8, case[0], "baseline")) "auto" else case[0];
        try expectRaises(letterInBox, ".p { font-size: 80px; dominant-baseline: " ++ dominant ++ " } .i { font-size: 40px }", &.{case[1]});
    }
}

test "baseline-shift takes a share of the box's own line height, and the edges and the middle of the line (css-inline-3 §4.2.3)" {
    const sheet = ".p { font-size: 80px } .i { font-size: 40px; line-height: 20px; ";
    try expectRaises(letterInBox, sheet ++ "baseline-shift: 50% }", &.{10});
    try expectRaises(letterInBox, sheet ++ "baseline-shift: calc(50% - 4px) }", &.{6});
    try expectRaises(letterInBox, sheet ++ "baseline-shift: -7px }", &.{-7});
    try expectRaises(letterInBox, sheet ++ "baseline-shift: sub }", &.{-17});
    // The line reaches from 60 over the parent's baseline to 20 below it, and the
    // box from 20 over its own, half of the 20 it leaves of its font, to its own.
    try expectRaises(letterInBox, sheet ++ "baseline-shift: top }", &.{40});
    try expectRaises(letterInBox, sheet ++ "baseline-shift: center }", &.{10});
    try expectRaises(letterInBox, sheet ++ "baseline-shift: bottom }", &.{-20});
}

test "a box with no line has its baselines at its edges and its middle (css-inline-3 §A.3)" {
    // Over the parent's baseline, where the box of 10 starts at its top.
    inline for (.{
        .{ "alphabetic", 10 },      .{ "ideographic", 10 - 10 }, .{ "central", 5 + 30 },  .{ "mathematical", 5 + 24 },
        .{ "hanging", 48 },         .{ "text-top", 60 },         .{ "text-bottom", -10 }, .{ "middle", 5 + 20 },
        .{ "hanging 2px", 48 + 2 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try openIn(testing.allocator, emptyBox, ".p { font-size: 80px } .i { display: inline-block; width: 10px; height: 10px; vertical-align: " ++ case[0] ++ " }");
        defer window.deinit();
        try window.frame();
        // The text reaches 60 over its baseline, and no box here reaches higher.
        try testing.expectEqual(60 - case[1], rect(&window, .named("i")).y);
    }
}

test "an atomic inline stands on the baseline of its line that has the name (css-inline-3 §4.2.1)" {
    const sheet = ".p { font-size: 80px } .i { display: inline-block; font-size: 40px; line-height: 50px; white-space: pre; ";
    // Its last line gives the baselines of an inline block, 24 over the parent's
    // for the hanging one.
    try expectRaises(threeLines, sheet ++ "alignment-baseline: hanging }", &.{ 24 + 100, 24 + 50, 24 });
    try expectRaises(threeLines, sheet ++ "alignment-baseline: hanging; baseline-source: first }", &.{ 24, 24 - 50, 24 - 100 });
}

test "an item with no line gives its container the baselines of its box (css-align-3 §9.1)" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.write("a", .{});
            const flex = ui.open(.{ .id = .named("i"), .classes = classes(&.{"i"}) });
            defer ui.close(flex);
            const item = ui.open(.{ .classes = classes(&.{"item"}) });
            ui.close(item);
        }
    };
    // The item is 20 high and starts 10 below the top of its container, which is
    // 40 high. The text reaches 60 over the parent's baseline.
    inline for (.{ .{ "", 30 }, .{ "alphabetic", 30 }, .{ "ideographic", 30 - 10 }, .{ "central", 20 + 30 }, .{ "hanging", 10 + 48 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try openIn(testing.allocator, Body.body, ".p { font-size: 80px } .i { display: inline-flex; width: 10px; height: 40px; alignment-baseline: " ++ case[0] ++ " } .item { width: 10px; height: 20px; margin-top: 10px }");
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(60 - case[1], rect(&window, .named("i")).y);
    }
    // A line whose writing gives it the central baseline has the middle of the
    // item on it, 20 from the right edge of the container. The font puts it
    // 30 of its 80 to the right of the alphabetic one, 30 from the right edge of
    // the line. One that is sideways has the left edge of the item on the
    // alphabetic one.
    inline for (.{ .{ "mixed", 30 - 20 }, .{ "sideways", 60 - 30 } }) |case| {
        var window = try openIn(testing.allocator, Body.body, ".p { font-size: 80px; line-height: 80px; writing-mode: vertical-rl; text-orientation: " ++ case[0] ++ " } .i { display: inline-flex; width: 40px; height: 10px } .item { width: 20px; height: 10px; margin-right: 10px }");
        defer window.deinit();
        try window.frame();
        const p = rect(&window, .named("p"));
        const i = rect(&window, .named("i"));
        try testing.expectEqual(case[1], p.x + p.w - i.x - i.w);
    }
}

test "baseline-source picks the line of an atomic inline that gives its baseline (css-inline-3 §4.2.1)" {
    const first = [_]f32{ 0, -10, -20 };
    const last = [_]f32{ 20, 10, 0 };
    inline for (.{ "inline-block", "inline-flex", "inline-grid" }) |display| {
        const sheet = ".p { font-size: 10px; line-height: 10px } .i { display: " ++ display ++ "; white-space: pre; ";
        try expectRaises(threeLines, sheet ++ "}", if (comptime std.mem.eql(u8, display, "inline-block")) &last else &first);
        try expectRaises(threeLines, sheet ++ "baseline-source: first }", &first);
        try expectRaises(threeLines, sheet ++ "baseline-source: last }", &last);
        try expectRaises(threeLines, sheet ++ "vertical-align: last 3px }", &.{ 23, 13, 3 });
        // One that hides what overflows keeps the line, and one that scrolls keeps
        // it inside its border edges (css-align-3 §9.1).
        try expectRaises(threeLines, sheet ++ "overflow: clip; baseline-source: first }", &first);
        try expectRaises(threeLines, sheet ++ "overflow: hidden; baseline-source: last }", &last);
    }
    // The last line is out of the box, whose bottom edge stands on the baseline in
    // its place, 35 below its top, where the first stands 15 below it.
    const held = ".p { font-size: 20px; line-height: 20px } .i { display: inline-block; white-space: pre; height: 35px; overflow: hidden; baseline-source: last }";
    var window = try openIn(testing.allocator, threeLines, held);
    defer window.deinit();
    try window.frame();
    var out: [8]f32 = undefined;
    try testing.expectEqual(35 - 15, (try raises(&window, .up, &out))[0]);
}

test "baseline-source: last takes the last row of a table (css-align-3 §9.1)" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.write("a", .{});
            const table = ui.open(.{ .classes = classes(&.{"i"}) });
            defer ui.close(table);
            inline for (.{ "b", "c" }) |letter| {
                const row = ui.open(.{ .classes = classes(&.{"row"}) });
                defer ui.close(row);
                const cell = ui.openParagraph(.{ .classes = classes(&.{"cell"}) }, .{});
                defer ui.closeParagraph(cell);
                ui.write(letter ++ "\ne", .{});
            }
        }
    };
    const sheet = ".p { font-size: 10px; line-height: 10px } .row { display: table-row } .cell { display: table-cell; white-space: pre } .i { display: inline-table; ";
    try expectRaises(Body.body, sheet ++ "}", &.{ 0, -10, -20, -30 });
    try expectRaises(Body.body, sheet ++ "baseline-source: last }", &.{ 20, 10, 0, -10 });
}

test "the columns of an inline block put its baseline where the last line of the lowest stands" {
    // "b" and "c" in one column and "d" in the next.
    const sheet = ".p { font-size: 10px; line-height: 10px } .i { display: inline-block; white-space: pre; width: 40px; columns: 2; orphans: 1; widows: 1; ";
    try expectRaises(threeLines, sheet ++ "}", &.{ 10, 0, 10 });
    try expectRaises(threeLines, sheet ++ "baseline-source: first }", &.{ 0, -10, 0 });
}

test "the three longhands of vertical-align cascade apart, and it resets each (css-inline-3 §4.2)" {
    var window = try examples.open(&box("outer", &.{ box("part", &.{}), box("reset", &.{}), box("taken", &.{}), box("wide", &.{}), box("sum", &.{}), box("zoomed", &.{}) }),
        \\.outer { line-height: 40px; --share: 50%; vertical-align: last hanging 5px }
        \\.part { alignment-baseline: middle; vertical-align: first central 2px }
        \\.outer .part { baseline-shift: top }
        \\.reset { alignment-baseline: middle; baseline-shift: 4px; baseline-source: last; vertical-align: sub }
        \\.taken { vertical-align: text-top 1px; alignment-baseline: inherit; baseline-source: inherit }
        \\.wide { vertical-align: last text-top 1px; alignment-baseline: initial; baseline-shift: unset }
        \\.sum { baseline-shift: calc(var(--share) - 5px); alignment-baseline: text-after-edge }
        \\.zoomed { zoom: 2; baseline-shift: 3px; baseline-source: first }
    );
    defer window.deinit();
    try testing.expectEqual(VerticalAlign{ .alignment = .central, .shift = .top, .source = .first }, computed(&window, .named("part")).vertical_align);
    try testing.expectEqual(VerticalAlign.sub, computed(&window, .named("reset")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(1).with(.alignment, .{ .alignment = .hanging }).with(.source, .{ .source = .last }), computed(&window, .named("taken")).vertical_align);
    try testing.expectEqual(VerticalAlign{ .source = .last }, computed(&window, .named("wide")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(15).with(.alignment, .text_bottom), computed(&window, .named("sum")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(6).with(.source, .{ .source = .first }), computed(&window, .named("zoomed")).vertical_align);
}

test "dominant-baseline inherits, and an element takes its own" {
    var window = try examples.open(&box("outer", &.{ box("inner", &.{}), box("own", &.{}), box("dropped", &.{}), box("spaced", &.{}) }),
        \\.outer { dominant-baseline: hanging }
        \\.own { dominant-baseline: auto }
        \\.dropped { dominant-baseline: top }
        \\.spaced { letter-spacing: 1px }
    );
    defer window.deinit();
    inline for (.{ "outer", "inner", "own", "dropped", "spaced" }, [_]text.Baseline{ .hanging, .hanging, .auto, .hanging, .hanging }) |name, baseline| {
        try testing.expectEqual(baseline, window.core.groups.spacingOf(inherited(&window, .named(name)).spacing).dominant_baseline);
    }
}

test "a box in a line of another font than its paragraph's stands on the baseline of that font" {
    // The first line is 80 high and the second 40, with a box of 20 on each: 36
    // over the parent's baseline by .6 of 60, and 12 by .6 of 20.
    var window = try openIn(testing.allocator, boxOnTwoLines, ".p { font-size: 40px; line-height: 100px; white-space: pre } .p::first-line { font-size: 80px } .i { font-size: 20px; line-height: 0px; alignment-baseline: hanging }");
    defer window.deinit();
    try window.frame();
    var out: [8]f32 = undefined;
    const found = try raises(&window, .up, &out);
    try testing.expectEqual(36, found[0]);
    // The baselines of the two lines are 100 apart, and half of what the font of
    // the first line leaves differently, 80 - 40 of 100, moves its own down by a
    // quarter of that.
    try testing.expectEqual(12 - 90, found[1]);
}

test "a first line has a dominant baseline of its own (css-pseudo-4 §2.1.2)" {
    // Line 1 raises its box by .6 of 40, and line 2 leaves it on the baseline.
    try expectRaises(boxOnTwoLines, sheet_of_two ++ " .p::first-line { dominant-baseline: hanging }", &.{ 24, -100 });
    // One that a box sets is its own, for what stands in it.
    try expectRaises(boxOnTwoLines, sheet_of_two ++ " .p { dominant-baseline: hanging } .p::first-line { dominant-baseline: alphabetic }", &.{ 0, -100 + 24 });
}

test "a first letter stands on the baseline that it names" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.write("ab", .{});
        }
    };
    const sheet = ".p { font-size: 40px } .p::first-letter { font-size: 80px; ";
    // The letter goes down by what the baseline is higher in its font, and the
    // text after it stays.
    try expectRaises(Body.body, sheet ++ "alignment-baseline: hanging }", &.{24});
    try expectRaises(Body.body, sheet ++ "vertical-align: text-top }", &.{30});
    try expectRaises(Body.body, ".p { font-size: 40px; dominant-baseline: mathematical } .p::first-letter { font-size: 80px }", &.{12});
}

test "a text of a vertical line and a box turned on its side stand on one central baseline (css-inline-3 §4.1)" {
    // The font puts the central baseline three eighths of the size to the right of
    // the alphabetic one, 15 apart in the two sizes, and the hanging one three
    // fifths, 24 apart.
    const sheet = ".p { font-size: 80px; writing-mode: vertical-rl } .i { font-size: 40px; ";
    var out: [8]f32 = undefined;
    inline for (.{ .{ "", 15 }, .{ "alignment-baseline: central", 15 }, .{ "alignment-baseline: alphabetic", 0 }, .{ "alignment-baseline: hanging", 24 } }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try openIn(testing.allocator, letterInBox, sheet ++ case[0] ++ " }");
        defer window.deinit();
        try window.frame();
        try testing.expectEqualSlices(f32, &.{case[1]}, try raises(&window, .right, &out));
    }
}

test "a font that puts its alphabetic baseline off the zero of its glyphs stands on it" {
    // A twentieth of the size over the zero: 4 pixels at 80 and 2 at 40.
    var window = try openIn(testing.allocator, letterInBox, ".p { font-size: 80px } .i { font-size: 40px }");
    defer window.deinit();
    window.text.stack.alphabetic = 0.05;
    window.text.stack.raises_alphabetic = true;
    try window.frame();
    var out: [8]f32 = undefined;
    try testing.expectEqualSlices(f32, &.{2}, try raises(&window, .up, &out));
}

test "a paragraph is laid out again once a baseline of it changes, and one that stays costs nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try openIn(failing.allocator(), letterInBox, ".p { font-size: 80px } .p:hover { dominant-baseline: hanging } .p:hover .i { baseline-shift: 1px } .i { font-size: 40px; baseline-shift: center }");
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    for (0..2) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    var out: [8]f32 = undefined;
    // The middle of the box, 10 over its baseline, is that of the line, 20 over it.
    try testing.expectEqual(10, (try raises(&window, .up, &out))[0]);
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try window.frame();
    try testing.expectEqual(25, (try raises(&window, .up, &out))[0]);
}
