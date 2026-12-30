//! Boxes in the writing modes of css-writing-modes-4, laid out in a window
//! that a sheet styles, with each rectangle where it stands on screen.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const Point = geometry.Point;
const WritingMode = @import("../style/writing_mode.zig").WritingMode;
const examples = @import("../css/cascade/examples.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Element = examples.Element;
const classes = examples.classes;
const TestWindow = @import("../testing.zig").Window;
const Harness = @import("../testing.zig").Harness;

/// Where the element `name` stands from the corner of the page.
fn placeOf(window: anytype, name: Tape.Id) Rect {
    const page = examples.rect(window, .named("page"));
    const own = examples.rect(window, name);
    return .{ .x = own.x - page.x, .y = own.y - page.y, .w = own.w, .h = own.h };
}

fn box(comptime name: []const u8, children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .children = children };
}

fn open(root: *const Element, mode: []const u8, css: []const u8) !TestWindow {
    const sheet = try testing.allocator.printSentinel(".page {{ {s} }}\n{s}", .{ mode, css }, 0);
    defer testing.allocator.free(sheet);
    return examples.open(root, sheet);
}

/// A mode, its direction, and where each of two boxes stands in a page of 400
/// by 300.
const Case = struct { []const u8, Rect, Rect };

test "blocks follow each other from the side where the mode starts its blocks, and shrink from their inline start (css-writing-modes-4 §3.2)" {
    const root = box("page", &.{ box("a", &.{}), box("b", &.{}) });
    // Each is 40 along its lines and 20 across them, 5 in from the start of
    // the line and 3 after what is before it.
    for ([_]Case{
        .{ "", .{ .x = 5, .y = 3, .w = 40, .h = 20 }, .{ .x = 5, .y = 26, .w = 40, .h = 20 } },
        .{ "writing-mode: vertical-rl", .{ .x = 377, .y = 5, .w = 20, .h = 40 }, .{ .x = 354, .y = 5, .w = 20, .h = 40 } },
        .{ "writing-mode: vertical-lr", .{ .x = 3, .y = 5, .w = 20, .h = 40 }, .{ .x = 26, .y = 5, .w = 20, .h = 40 } },
        .{ "writing-mode: sideways-rl", .{ .x = 377, .y = 5, .w = 20, .h = 40 }, .{ .x = 354, .y = 5, .w = 20, .h = 40 } },
        .{ "writing-mode: sideways-lr", .{ .x = 3, .y = 255, .w = 20, .h = 40 }, .{ .x = 26, .y = 255, .w = 20, .h = 40 } },
        .{ "direction: rtl", .{ .x = 355, .y = 3, .w = 40, .h = 20 }, .{ .x = 355, .y = 26, .w = 40, .h = 20 } },
        .{ "writing-mode: vertical-rl; direction: rtl", .{ .x = 377, .y = 255, .w = 20, .h = 40 }, .{ .x = 354, .y = 255, .w = 20, .h = 40 } },
        .{ "writing-mode: vertical-lr; direction: rtl", .{ .x = 3, .y = 255, .w = 20, .h = 40 }, .{ .x = 26, .y = 255, .w = 20, .h = 40 } },
        .{ "writing-mode: sideways-rl; direction: rtl", .{ .x = 377, .y = 255, .w = 20, .h = 40 }, .{ .x = 354, .y = 255, .w = 20, .h = 40 } },
        .{ "writing-mode: sideways-lr; direction: rtl", .{ .x = 3, .y = 5, .w = 20, .h = 40 }, .{ .x = 26, .y = 5, .w = 20, .h = 40 } },
    }) |case| {
        const mode, const a, const b = case;
        errdefer std.debug.print("{s}\n", .{mode});
        var window = try open(&root, mode,
            \\.page { display: flow-root; width: 400px; height: 300px }
            \\.a, .b { display: block; inline-size: 40px; block-size: 20px; margin-block-start: 3px; margin-inline-start: 5px }
        );
        defer window.deinit();
        try testing.expectEqual(a, placeOf(&window, .named("a")));
        try testing.expectEqual(b, placeOf(&window, .named("b")));
    }
}

/// Checks that `page`, an element with the class `page` that `css` sizes along
/// its lines and across them, lays out in each mode and direction as in the
/// horizontal one, turned.
fn expectTurned(page: *const Element, css: []const u8) !void {
    const root = box("root", &.{page.*});
    for ([_][]const u8{ "ltr", "rtl" }) |direction| {
        var flat = try openIn(&root, .horizontal_tb, direction, css);
        defer flat.deinit();
        const expected = flat.core.views.items(.tape)[0].nodes.items(.rect);
        const size: geometry.Size = .{ .w = expected[1].w, .h = expected[1].h };
        for (std.enums.values(WritingMode)[1..]) |mode| {
            errdefer std.debug.print("{t} {s}\n", .{ mode, direction });
            var window = try openIn(&root, mode, direction, css);
            defer window.deinit();
            const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
            for (rects[2..], expected[2..], 2..) |own, flow, n| {
                errdefer std.debug.print("element {d}\n", .{n});
                try testing.expectEqual(
                    mode.rectOf(.{ .x = flow.x - expected[1].x, .y = flow.y - expected[1].y, .w = flow.w, .h = flow.h }, size),
                    Rect{ .x = own.x - rects[1].x, .y = own.y - rects[1].y, .w = own.w, .h = own.h },
                );
            }
        }
    }
}

fn openIn(root: *const Element, mode: WritingMode, direction: []const u8, css: []const u8) !TestWindow {
    const name = try nameOf(mode);
    defer testing.allocator.free(name);
    const sheet = try testing.allocator.printSentinel(".root {{ writing-mode: {s}; direction: {s} }}\n{s}", .{ name, direction, css }, 0);
    defer testing.allocator.free(sheet);
    return examples.open(root, sheet);
}

test "margins collapse along the blocks of each mode (css-writing-modes-4 §7.4)" {
    try expectTurned(&box("page", &.{
        box("a", &.{box("inner", &.{})}),
        box("b", &.{}),
        box("empty", &.{}),
        box("c", &.{box("inner", &.{})}),
    }),
        \\.page { display: flow-root; inline-size: 240px; block-size: 200px }
        \\.page div, .a, .b, .c, .empty, .inner { display: block }
        \\.a { margin-block: 10px 20px; margin-inline: 5px 11px }
        \\.inner { block-size: 12px; margin-block: 16px 24px; margin-inline-start: 25% }
        \\.b { block-size: 30px; inline-size: 50%; margin-block: -8px 6px; margin-inline: auto 0 }
        \\.empty { margin-block: 14px 3px }
        \\.c { padding-block: 5% 1px; padding-inline: 10% 2px; border-block-start: 3px solid; border-inline-end: 7px solid }
    );
}

test "floats stand at the line's ends and clear along the blocks of each mode (css-writing-modes-4 §7.5)" {
    try expectTurned(&box("page", &.{
        box("start", &.{}),
        box("end", &.{}),
        box("left", &.{}),
        box("beside", &.{}),
        box("cleared", &.{}),
        box("right", &.{}),
        box("last", &.{}),
    }),
        \\.page { display: flow-root; inline-size: 240px; block-size: 200px }
        \\.start { float: inline-start; inline-size: 60px; block-size: 40px; margin-inline-end: 4px }
        \\.end { float: inline-end; inline-size: 50px; block-size: 70px; margin-block-start: 6px }
        \\.left { float: left; inline-size: 30px; block-size: 20px }
        \\.right { float: right; clear: left; inline-size: 30px; block-size: 20px }
        \\.beside { display: flow-root; block-size: 15px }
        \\.cleared { display: block; clear: inline-start; block-size: 10px }
        \\.last { display: block; clear: both; block-size: 10px }
    );
}

test "a box out of flow, a relative one and percentages turn with each mode (css-writing-modes-4 §7.1)" {
    try expectTurned(&box("page", &.{
        box("pinned", &.{}),
        box("filled", &.{}),
        box("centered", &.{}),
        box("still", &.{box("static", &.{})}),
        box("moved", &.{box("inside", &.{})}),
    }),
        \\.page { display: block; position: relative; inline-size: 240px; block-size: 200px; border-inline-start: 4px solid; padding-block-start: 6px }
        \\.pinned { position: absolute; inset-block-end: 10px; inset-inline-start: 20px; inline-size: 25%; block-size: 10% }
        \\.filled { position: absolute; inset-block: 5% 20px; inset-inline: 30px 10%; margin-block-start: 3px; padding-inline-end: 8px }
        \\.centered { position: absolute; inset-inline: 0; inset-block-start: 0; margin-inline: auto; inline-size: 100px; block-size: 50px }
        \\.still { display: block; padding-block-start: 12px; padding-inline-start: 9px; min-block-size: 30px; max-inline-size: 150px }
        \\.static { position: absolute; inline-size: 20px; block-size: 10px }
        \\.moved { display: block; position: relative; inset-block-start: 7px; inset-inline-start: -5px; block-size: 50% }
        \\.inside { display: block; min-inline-size: 60%; inline-size: 10px; block-size: 40% }
    );
}

test "atomic boxes stand in the lines of each mode" {
    try expectTurned(&box("page", &.{
        box("atom", &.{}),
        box("atom", &.{}),
        box("wide", &.{box("atom", &.{})}),
        box("atom", &.{}),
    }),
        \\.page { display: block; inline-size: 120px; block-size: 200px; line-height: 0; text-indent: 10%; text-align: end }
        \\.atom, .wide { display: inline-block; vertical-align: top }
        \\.atom { inline-size: 40px; block-size: 20px; margin-inline-start: 3px; margin-block-end: 5px }
        \\.wide { inline-size: 70px; padding-block-start: 11px }
    );
}

test "a sticky box stays where the flow of each mode puts it" {
    const page = box("page", &.{ box("before", &.{}), box("stuck", &.{}), box("after", &.{}) });
    for ([_]struct { []const u8, Rect }{
        // What it holds is 430 pixels wide, and its first block ends there.
        .{ "vertical-rl", .{ .x = 390, .y = 0, .w = 10, .h = 100 } },
        .{ "vertical-lr", .{ .x = 30, .y = 0, .w = 10, .h = 100 } },
    }) |case| {
        const mode, const stuck = case;
        const css = try testing.allocator.print("writing-mode: {s}", .{mode});
        defer testing.allocator.free(css);
        var window = try open(&page, css,
            \\.page { display: block; overflow: auto; inline-size: 100px; block-size: 200px }
            \\.before { display: block; block-size: 30px }
            \\.stuck { display: block; block-size: 10px; position: sticky; inset-block-start: 0 }
            \\.after { display: block; block-size: 390px }
        );
        defer window.deinit();
        const kept = window.core.views.items(.tape)[0].positionScratch().?.stickies.items[0];
        const port = examples.rect(&window, .named("page"));
        try testing.expectEqual(stuck, Rect{ .x = kept.rect.x - port.x, .y = kept.rect.y - port.y, .w = kept.rect.w, .h = kept.rect.h });
    }
}

/// Cards 60 long along the blocks and 130 along the lines of a list 100 by 100
/// that scrolls both ways, and holds a box that does not scroll with it.
const Cards = struct {
    pub const Props = struct { count: *const u32, runs: *u32 };

    pub fn render(_: *Cards, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = ui.open(.{ .id = .named("page"), .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const list = ui.open(.{ .id = .named("list"), .classes = classes(&.{"list"}), .scroll = .both });
        defer ui.close(list);
        for (0..props.count.*) |i| ui.close(ui.open(.{ .id = .index(i), .classes = classes(&.{"card"}) }));
        ui.close(ui.open(.{ .id = .named("still"), .classes = classes(&.{"still"}) }));
    }

    fn sheetOf(gpa: std.mem.Allocator, mode: []const u8, more: []const u8) ![:0]u8 {
        return gpa.printSentinel(
            \\.page {{ display: flow-root; writing-mode: {s}; position: relative; width: 120px; height: 120px }}
            \\.list {{ display: block; width: 100px; height: 100px; {s} }}
            \\.card {{ display: block; block-size: 60px; inline-size: 130px; scroll-snap-align: start none }}
            \\.still {{ position: absolute; top: 3px; left: 7px; width: 5px; height: 5px }}
        , .{ mode, more }, 0);
    }
};

const cards: Harness.Target = .{ .id = .named("list") };

/// Where card `i` shows, from the corner of the list.
fn shown(driver: *const Harness.Driver, i: usize) !Rect {
    const window = &driver.window;
    const list = placeOf(window, .named("list"));
    const card = placeOf(window, .index(i));
    const offset = try driver.scrollOffset(cards);
    return .{ .x = card.x - list.x - offset.x, .y = card.y - list.y - offset.y, .w = card.w, .h = card.h };
}

test "a scroll container shows where its blocks and lines start, and keeps its distance from there while it grows (css-overflow-3 §scroll-origin-position)" {
    for ([_]struct { []const u8, Rect, Point, Point, Rect }{
        // The first card at first and after a scroll of 50 along the blocks and
        // 20 along the lines, and the last of six where the scroll ends.
        .{ "vertical-rl", .{ .x = 40, .w = 60, .h = 130 }, .{ .x = -50, .y = 20 }, .{ .x = -500, .y = 500 }, .{ .x = 0, .y = -30, .w = 60, .h = 130 } },
        .{ "vertical-lr", .{ .w = 60, .h = 130 }, .{ .x = 50, .y = 20 }, .{ .x = 500, .y = 500 }, .{ .x = 40, .y = -30, .w = 60, .h = 130 } },
        .{ "sideways-lr", .{ .y = -30, .w = 60, .h = 130 }, .{ .x = 50, .y = -20 }, .{ .x = 500, .y = -500 }, .{ .x = 40, .y = 0, .w = 60, .h = 130 } },
        .{ "horizontal-tb", .{ .w = 130, .h = 60 }, .{ .x = 20, .y = 50 }, .{ .x = 500, .y = 500 }, .{ .x = -30, .y = 40, .w = 130, .h = 60 } },
    }) |case| {
        const mode, const first, const by, const far, const last = case;
        errdefer std.debug.print("{s}\n", .{mode});
        const sheet = try Cards.sheetOf(testing.allocator, mode, "");
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var count: u32 = 4;
        var runs: u32 = 0;
        const driver = try harness.openWindow(Cards, .{ .count = &count, .runs = &runs }, .{ .sheet = sheet });
        try testing.expectEqual(first, try shown(driver, 0));

        try driver.scroll(cards, by);
        const moved: Rect = .{ .x = first.x - by.x, .y = first.y - by.y, .w = first.w, .h = first.h };
        try testing.expectEqual(moved, try shown(driver, 0));
        try testing.expectEqual(1, runs);

        count = 6;
        driver.window.invalidate();
        try driver.settle();
        try testing.expectEqual(moved, try shown(driver, 0));

        try driver.scroll(cards, far);
        try testing.expectEqual(last, try shown(driver, 5));
        const still = placeOf(&driver.window, .named("still"));
        const page = placeOf(&driver.window, .named("page"));
        try testing.expectEqual(Point{ .x = 7, .y = 3 }, Point{ .x = still.x - page.x, .y = still.y - page.y });
    }
}

test "a container snaps along its blocks and to their starts, whichever way they follow each other (css-scroll-snap-1 §3.1)" {
    for ([_]struct { []const u8, Point, f32 }{
        // The second card then stands where the list starts.
        .{ "vertical-rl", .{ .x = -50 }, 40 },
        .{ "vertical-lr", .{ .x = 50 }, 0 },
    }) |case| {
        const mode, const by, const start = case;
        errdefer std.debug.print("{s}\n", .{mode});
        const sheet = try Cards.sheetOf(testing.allocator, mode, "scroll-snap-type: block mandatory");
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var count: u32 = 4;
        var runs: u32 = 0;
        const driver = try harness.openWindow(Cards, .{ .count = &count, .runs = &runs }, .{ .sheet = sheet });
        try driver.scroll(cards, by);
        // More cards leave it on its way, and later on the one it rests on.
        for ([_]u32{ 6, 9 }) |more| {
            try harness.advance(.fromMilliseconds(30));
            count = more;
            driver.window.invalidate();
            try driver.settle();
            while (driver.window.hasFrameTimers()) try harness.advance(.fromMilliseconds(16));
            try testing.expectEqual(start, (try shown(driver, 1)).x);
        }
    }
}

test "a warm frame of a container that scrolls in a vertical mode allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const sheet = try Cards.sheetOf(testing.allocator, "vertical-rl", "");
    defer testing.allocator.free(sheet);
    var count: u32 = 4;
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Cards, .{ .count = &count, .runs = &runs }, .{ .sheet = sheet });
    defer window.deinit();
    for (0..4) |frame| {
        const before = failing;
        window.invalidate();
        try window.frame();
        if (frame > 1) try testing.expectEqual(before.allocations, failing.allocations);
    }
}

/// Two blocks in a view of their own.
const Inside = struct {
    pub const Props = struct {};

    pub fn render(_: *Inside, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .id = .named("column"), .classes = classes(&.{"column"}) });
        defer ui.close(column);
        ui.close(ui.open(.{ .id = .named("a"), .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .id = .named("b"), .classes = classes(&.{"b"}) }));
    }
};

const Around = struct {
    pub const Props = struct {};

    pub fn render(_: *Around, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = classes(&.{"page"}) });
        defer ui.close(page);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        _ = ui.mount(Inside, .{}, .{ .classes = classes(&.{"slot"}) });
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
};

fn openAround(gpa: std.mem.Allocator, mode: []const u8) !TestWindow {
    const sheet = try testing.allocator.printSentinel(
        \\.page {{ display: flow-root; inline-size: 200px; block-size: 150px; writing-mode: {s} }}
        \\.slot {{ display: block; margin-inline-start: 10px; padding-block-start: 4px }}
        \\.column {{ display: block; box-sizing: border-box; inline-size: 100%; padding-inline: 3px 7px }}
        \\.a {{ display: block; block-size: 20px; inline-size: 50% }}
        \\.b {{ display: block; block-size: 12px; margin-block-start: 5px; margin-inline-start: 9px }}
    , .{mode}, 0);
    defer testing.allocator.free(sheet);
    return .init(gpa, testing.io, Around, .{}, .{ .sheet = sheet });
}

test "a view in a vertical slot lays out in its flow, and a warm frame of it allocates nothing" {
    // The slot, and in it the column and its two blocks.
    for ([_]struct { []const u8, [4]Rect }{
        .{ "horizontal-tb", .{ .{ .x = 10, .y = 20, .w = 190, .h = 41 }, .{ .x = 0, .y = 0, .w = 190, .h = 37 }, .{ .x = 3, .y = 0, .w = 90, .h = 20 }, .{ .x = 12, .y = 25, .w = 171, .h = 12 } } },
        .{ "vertical-rl", .{ .{ .x = 89, .y = 10, .w = 41, .h = 190 }, .{ .x = 0, .y = 0, .w = 37, .h = 190 }, .{ .x = 17, .y = 3, .w = 20, .h = 90 }, .{ .x = 0, .y = 12, .w = 12, .h = 171 } } },
        .{ "vertical-lr", .{ .{ .x = 20, .y = 10, .w = 41, .h = 190 }, .{ .x = 0, .y = 0, .w = 37, .h = 190 }, .{ .x = 0, .y = 3, .w = 20, .h = 90 }, .{ .x = 25, .y = 12, .w = 12, .h = 171 } } },
        .{ "sideways-lr", .{ .{ .x = 20, .y = 0, .w = 41, .h = 190 }, .{ .x = 0, .y = 0, .w = 37, .h = 190 }, .{ .x = 0, .y = 97, .w = 20, .h = 90 }, .{ .x = 25, .y = 7, .w = 12, .h = 171 } } },
    }) |case| {
        const mode, const expected = case;
        errdefer std.debug.print("{s}\n", .{mode});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window = try openAround(failing.allocator(), mode);
        defer window.deinit();
        for (0..4) |frame| {
            const before = failing;
            window.invalidate();
            try window.frame();
            const views = window.core.views.slice();
            const outer = views.items(.tape)[0].nodes.items(.rect);
            const inner = views.items(.tape)[views.items(.children)[0].items[0]].nodes.items(.rect);
            try testing.expectEqual(expected[0], Rect{ .x = outer[2].x - outer[0].x, .y = outer[2].y - outer[0].y, .w = outer[2].w, .h = outer[2].h });
            try testing.expectEqualSlices(Rect, expected[1..], inner[0..3]);
            if (frame > 1) try testing.expectEqual(before.allocations, failing.allocations);
        }
    }
}

test "the mode of the body is that of the page around it (css-writing-modes-4 §8)" {
    const page: Element = .{ .box = .{ .tag = .named("html"), .id = .named("page"), .classes = classes(&.{"html"}) }, .children = &.{
        .{ .box = .{ .tag = .named("head"), .classes = classes(&.{"head"}) } },
        .{ .box = .{ .tag = .named("body"), .id = .named("body"), .classes = classes(&.{"body"}) }, .children = &.{box("a", &.{})} },
    } };
    var window = try examples.open(&page,
        \\.html, .body, .a { display: block } .head { display: none }
        \\.html { height: 100% }
        \\.body { writing-mode: vertical-rl; margin: 8px }
        \\.a { block-size: 20px; inline-size: 40px }
    );
    defer window.deinit();
    const size = window.core.scene.viewport;
    try testing.expectEqual(Rect{ .x = size.w - 36, .y = 0, .w = 36, .h = size.h }, examples.rect(&window, .named("page")));
    try testing.expectEqual(Rect{ .x = size.w - 28, .y = 8, .w = 20, .h = size.h - 16 }, examples.rect(&window, .named("body")));

    // It makes no formatting context of its own then, so the margins of what
    // is in it go through it.
    var collapsed = try examples.open(&page,
        \\.html, .body, .a { display: block } .head { display: none }
        \\.html { height: 100% }
        \\.body { writing-mode: vertical-rl; margin: 8px }
        \\.a { block-size: 20px; margin-block: 20px }
    );
    defer collapsed.deinit();
    try testing.expectEqual(Rect{ .x = size.w - 60, .y = 0, .w = 60, .h = size.h }, examples.rect(&collapsed, .named("page")));
    try testing.expectEqual(Rect{ .x = size.w - 40, .y = 8, .w = 20, .h = size.h - 16 }, examples.rect(&collapsed, .named("body")));
}

test "a flex container lays out along and across the lines of each mode (css-flexbox-1 §3)" {
    try expectTurned(&box("page", &.{
        box("row", &.{ box("fixed", &.{}), box("grown", &.{}), box("end", &.{}), box("late", &.{}) }),
        box("column", &.{ box("fixed", &.{}), box("grown", &.{}), box("pushed", &.{}) }),
        box("lines", &.{ box("wide", &.{}), box("wide", &.{}), box("wide", &.{}) }),
        box("tight", &.{ box("sized", &.{}), box("loose", &.{ box("chip", &.{}), box("chip", &.{}) }) }),
    }),
        \\.page { display: flow-root; inline-size: 240px; block-size: 400px }
        \\.tight { display: flex; inline-size: 80px; block-size: 30px }
        \\.sized { inline-size: 50px; block-size: 8px }
        \\.loose { display: flex; flex-wrap: wrap }
        \\.chip { inline-size: 20px; block-size: 8px }
        \\.row { display: flex; column-gap: 6px; padding-inline: 10px 4px; block-size: 60px; align-items: center }
        \\.fixed { inline-size: 30px; block-size: 20px; order: 1 }
        \\.grown { flex: 1 1 0; block-size: 10%; align-self: stretch; margin-block-start: 5px }
        \\.end { inline-size: 14px; block-size: 8px; align-self: flex-end; margin-inline: 3px 7px }
        \\.late { inline-size: 18px; align-self: stretch; order: 2 }
        \\.column { display: flex; flex-direction: column-reverse; row-gap: 5px; block-size: 120px; align-items: flex-start }
        \\.pushed { inline-size: 60px; block-size: 12px; margin-block-end: auto; align-self: flex-end }
        \\.lines { display: flex; flex-wrap: wrap; justify-content: space-between; align-content: flex-end; row-gap: 4px; block-size: 90px }
        \\.wide { inline-size: 100px; block-size: 24px }
    );
}

test "a grid lays out along and across the lines of each mode (css-grid-2 §1.1)" {
    try expectTurned(&box("page", &.{ box("a", &.{}), box("b", &.{}), box("c", &.{}), box("d", &.{}), box("sub", &.{ box("e", &.{}), box("f", &.{}) }) }),
        \\.page { display: grid; inline-size: 240px; block-size: 300px; grid-template-columns: 40px 1fr [mark] 2fr; grid-template-rows: 30px auto minmax(20px, 1fr); gap: 4px 10px; align-content: start }
        \\.a { grid-column: mark; grid-row: 1 / span 2; justify-self: end; inline-size: 50px; block-size: 70px }
        \\.b { align-self: center; block-size: 10px; margin-inline-start: 5px }
        \\.c { grid-row: 2; padding-block: 3px 9px }
        \\.d { justify-self: center; align-self: end; inline-size: 20px; block-size: 20% }
        \\.sub { grid-column: 1 / -1; grid-row: 3; display: grid; grid-template-columns: subgrid; padding-inline: 6px 2px }
        \\.e { grid-column: 2 / 4; block-size: 22px }
        \\.f { grid-column: 1; grid-row: 1; block-size: 11px }
    );
}

test "a table lays out along and across the lines of each mode (css-writing-modes-4 §7.1)" {
    const page = box("page", &.{box("table", &.{
        box("caption", &.{}),
        box("row", &.{ box("a", &.{}), box("b", &.{box("inner", &.{})}), box("c", &.{}) }),
        box("row", &.{ box("wide", &.{box("inner", &.{})}), box("c", &.{box("inner", &.{})}) }),
    })});
    const css =
        \\.page { display: flow-root; inline-size: 240px; block-size: 300px }
        \\.caption { display: table-caption; block-size: 12px; caption-side: bottom }
        \\.row { display: table-row }
        \\.a, .b, .c, .wide { display: table-cell; padding: 0 }
        \\.a { inline-size: 40px; block-size: 26px; vertical-align: bottom }
        \\.b { padding-block: 4px 2px; padding-inline: 8px 6px; vertical-align: middle }
        \\.c { vertical-align: top }
        \\.wide { grid-column: auto; padding-inline-start: 20px }
        \\.inner { display: block; inline-size: 30px; block-size: 14px }
    ;
    try expectTurned(&page, css ++
        \\.table { display: table; border-spacing: 6px 4px; inline-size: 200px }
    );
    try expectTurned(&page, css ++
        \\.table { display: table; border-collapse: collapse; border-block-start: 4px solid; border-inline-end: 8px solid }
        \\.b { border-inline-start: 6px solid; border-block-end: 4px solid }
    );
}

test "columns stand along the lines of each mode, and break across them (css-multicol-1 §3)" {
    try expectTurned(&box("page", &.{ box("a", &.{}), box("b", &.{}), box("all", &.{}), box("c", &.{}), box("d", &.{}) }),
        \\.page { display: block; inline-size: 230px; block-size: 200px; columns: 3; column-gap: 10px }
        \\.a, .b, .c, .d, .all { display: block }
        \\.a { block-size: 40px; margin-inline-start: 6px }
        \\.b { block-size: 50px }
        \\.all { column-span: all; block-size: 15px }
        \\.c { block-size: 60px; break-inside: avoid }
        \\.d { block-size: 30px; inline-size: 50% }
    );
}

test "a ratio and the sizes of content turn with each mode (css-sizing-4 §5)" {
    try expectTurned(&box("page", &.{
        box("ratio", &.{}),
        box("least", &.{ box("atom", &.{}), box("atom", &.{}) }),
        box("most", &.{ box("atom", &.{}), box("atom", &.{}) }),
        box("fit", &.{ box("atom", &.{}), box("atom", &.{}), box("atom", &.{}) }),
    }),
        \\.page { display: flow-root; inline-size: 100px; block-size: 300px; line-height: 0 }
        \\.ratio { display: block; inline-size: 40px; block-size: 20px }
        \\.least { display: block; inline-size: min-content }
        \\.most { display: block; inline-size: max-content; min-block-size: 35px }
        \\.fit { display: block; inline-size: fit-content; margin-inline-start: 10px }
        \\.atom { display: inline-block; vertical-align: top; inline-size: 40px; block-size: 20px }
    );
}

/// The mode that a box of `inner` has in the flow of `outer`, or null where no
/// mode runs so.
fn within(outer: WritingMode, inner: WritingMode) ?WritingMode {
    const word: Rect = .{ .x = 1, .y = 2, .w = 5, .h = 3 };
    for (std.enums.values(WritingMode)) |mode| {
        if (std.meta.eql(mode.rectOf(word, .{}), outer.flowRect(inner.rectOf(word, .{}), .{}))) return mode;
    }
    return null;
}

fn openMixed(page: *const Element, outer: WritingMode, inner: WritingMode, css: []const u8) !TestWindow {
    const around = try nameOf(outer);
    defer testing.allocator.free(around);
    const inside = try nameOf(inner);
    defer testing.allocator.free(inside);
    const sheet = try testing.allocator.printSentinel(".page {{ writing-mode: {s} }}\n.turned {{ writing-mode: {s} }}\n{s}", .{ around, inside, css }, 0);
    defer testing.allocator.free(sheet);
    return examples.open(page, sheet);
}

/// CSS's name of `mode`, which the caller owns.
fn nameOf(mode: WritingMode) ![]u8 {
    const name = try testing.allocator.dupe(u8, @tagName(mode));
    std.mem.replaceScalar(u8, name, '_', '-');
    return name;
}

/// Checks that `page`, which holds boxes of the class `turned`, lays out in
/// each mode with those in each other one as it does horizontally with those
/// in the mode that they have in its flow.
fn expectMixed(page: *const Element, css: []const u8) !void {
    const root = box("root", &.{page.*});
    for (std.enums.values(WritingMode)[1..]) |outer| for (std.enums.values(WritingMode)) |inner| {
        const seen = within(outer, inner) orelse continue;
        errdefer std.debug.print("{t} in {t}, {t} in its flow\n", .{ inner, outer, seen });
        var flat = try openMixed(&root, .horizontal_tb, seen, css);
        defer flat.deinit();
        const expected = flat.core.views.items(.tape)[0].nodes.items(.rect);
        const size: geometry.Size = .{ .w = expected[1].w, .h = expected[1].h };
        var window = try openMixed(&root, outer, inner, css);
        defer window.deinit();
        const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
        for (rects[2..], expected[2..], 2..) |own, flow, n| {
            errdefer std.debug.print("element {d}\n", .{n});
            try testing.expectEqual(
                outer.rectOf(.{ .x = flow.x - expected[1].x, .y = flow.y - expected[1].y, .w = flow.w, .h = flow.h }, size),
                Rect{ .x = own.x - rects[1].x, .y = own.y - rects[1].y, .w = own.w, .h = own.h },
            );
        }
    };
}

/// The rectangles of `names` in a horizontal page with the boxes of class
/// `turned` in `mode`.
fn expectPlaces(page: *const Element, mode: WritingMode, css: []const u8, names: []const Tape.Id, expected: []const Rect) !void {
    errdefer std.debug.print("{t}\n", .{mode});
    var window = try openMixed(page, .horizontal_tb, mode, css);
    defer window.deinit();
    for (names, expected, 0..) |name, rect, i| {
        errdefer std.debug.print("place {d}\n", .{i});
        try testing.expectEqual(rect, placeOf(&window, name));
    }
}

fn turned(comptime name: []const u8, children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{ name, "turned" }) }, .children = children };
}

test "an orthogonal block is as wide as its blocks and no longer than its content (css-writing-modes-4 §7.3)" {
    const page = box("page", &.{ turned("inner", &.{ box("a", &.{}), box("b", &.{}) }), box("after", &.{}) });
    const css =
        \\.page { display: flow-root; inline-size: 240px; block-size: 200px; padding-block-start: 5px; padding-inline-start: 7px }
        \\.inner { padding-block-start: 4px }
        \\.inner, .a, .b, .after { display: block }
        \\.a { inline-size: 40px; block-size: 20px }
        \\.b { inline-size: 60px; block-size: 30px }
        \\.after { block-size: 10px }
    ;
    const names = [_]Tape.Id{ .named("inner"), .named("a"), .named("b"), .named("after") };
    const inner: Rect = .{ .x = 7, .y = 5, .w = 54, .h = 60 };
    const after: Rect = .{ .x = 7, .y = 65, .w = 233, .h = 10 };
    for ([_]WritingMode{ .vertical_rl, .sideways_rl }) |mode| {
        try expectPlaces(&page, mode, css, &names, &.{ inner, .{ .x = 37, .y = 5, .w = 20, .h = 40 }, .{ .x = 7, .y = 5, .w = 30, .h = 60 }, after });
    }
    try expectPlaces(&page, .vertical_lr, css, &names, &.{ inner, .{ .x = 11, .y = 5, .w = 20, .h = 40 }, .{ .x = 31, .y = 5, .w = 30, .h = 60 }, after });
    try expectPlaces(&page, .sideways_lr, css, &names, &.{ inner, .{ .x = 11, .y = 25, .w = 20, .h = 40 }, .{ .x = 31, .y = 5, .w = 30, .h = 60 }, after });
    try expectMixed(&page, css);
}

test "an orthogonal item of a row, a grid and a table fills what they give it, in each mode" {
    try expectMixed(&box("page", &.{
        box("row", &.{ turned("item", &.{ box("share", &.{}), box("b", &.{}) }), box("grown", &.{turned("item", &.{box("b", &.{})})}) }),
        box("grid", &.{ turned("item", &.{ box("share", &.{}), box("b", &.{}) }), turned("placed", &.{box("b", &.{})}) }),
        box("table", &.{turned("cell", &.{ box("share", &.{}), box("b", &.{}) })}),
    }),
        \\.page { display: flow-root; inline-size: 240px; block-size: 400px }
        \\.row { display: flex; block-size: 90px; column-gap: 5px }
        \\.item { display: block; padding-block: 3px 1px; padding-inline-start: 2px }
        \\.grown { flex: 1; display: block }
        \\.share { display: block; inline-size: 50%; block-size: 12px }
        \\.b { display: block; inline-size: 30px; block-size: 16px }
        \\.grid { display: grid; grid-template-columns: 70px 1fr; grid-auto-rows: 80px }
        \\.placed { display: block; justify-self: end; align-self: center }
        \\.table { display: table; border-spacing: 4px }
        \\.cell { display: table-cell; padding: 0 }
    );
}

/// A paragraph whose line holds a grid of two paragraphs of the class
/// `turned`.
const TurnedInLine = struct {
    pub const Props = struct {};

    pub fn render(_: *TurnedInLine, ui: *Ui, _: Props) !void {
        const line = ui.openParagraph(.{ .id = .named("page"), .classes = classes(&.{"page"}) }, .{});
        defer ui.closeParagraph(line);
        const grid = ui.open(.{ .id = .named("grid"), .classes = classes(&.{"grid"}) });
        defer ui.close(grid);
        for (0..2) |_| {
            const item = ui.openParagraph(.{ .classes = classes(&.{"turned"}) }, .{});
            defer ui.closeParagraph(item);
            ui.write("a a a a", .{});
        }
    }
};

test "a grid in a line is as large as its orthogonal items where they stand within a pixel" {
    for ([_][]const u8{ "horizontal-tb", "vertical-rl" }, [_][]const u8{ "vertical-rl", "horizontal-tb" }, [_]geometry.Size{ .{ .w = 20, .h = 116 }, .{ .w = 116, .h = 20 } }) |outer, inner, size| {
        errdefer std.debug.print("{s} in {s}\n", .{ inner, outer });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.page {{ inline-size: 240px; block-size: 200px; font-size: 16px; line-height: 20px; writing-mode: {s} }}
            \\.grid {{ display: inline-grid; margin: 7.5px; row-gap: 4px }}
            \\.turned {{ display: block; justify-self: start; writing-mode: {s} }}
        , .{ outer, inner });
        var window: TestWindow = try .init(testing.allocator, testing.io, TurnedInLine, .{}, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const grid = placeOf(&window, .named("grid"));
        try testing.expectEqual(size, geometry.Size{ .w = grid.w, .h = grid.h });
    }
}

test "a box of another writing mode stands on whole pixels in a page with columns" {
    const page = box("page", &.{ box("above", &.{}), turned("inner", &.{box("a", &.{})}), box("columns", &.{box("a", &.{})}) });
    const css =
        \\.page { display: flow-root; inline-size: 240px; block-size: 200px }
        \\.above { display: block; block-size: 10.4px }
        \\.inner { display: flow-root; inline-size: 20.3px }
        \\.a { display: block; block-size: 12px }
        \\.columns { display: block; columns: 2; inline-size: 100px }
    ;
    const inner: Rect = .{ .x = 0, .y = 10, .w = 12, .h = 21 };
    try expectPlaces(&page, .vertical_lr, css, &.{.named("inner")}, &.{inner});
    try expectPlaces(&page, .sideways_lr, css, &.{.named("inner")}, &.{inner});
}

test "the captions of an orthogonal table stand where its blocks start and end (CSS 2.2 §17.4)" {
    const page = box("page", &.{ turned("table", &.{ box("over", &.{}), box("row", &.{box("cell", &.{})}), box("under", &.{}) }), box("after", &.{}) });
    const css =
        \\.page { display: flow-root; inline-size: 240px; block-size: 200px }
        \\.over, .under { display: table-caption; block-size: 12px }
        \\.under { caption-side: bottom; block-size: 8px }
        \\.row { display: table-row }
        \\.cell { display: table-cell; padding: 0; inline-size: 30px; block-size: 20px }
        \\.after { display: block; block-size: 10px }
        \\
    ;
    const names = [_]Tape.Id{ .named("table"), .named("over"), .named("cell"), .named("under"), .named("after") };
    const after: Rect = .{ .x = 0, .y = 30, .w = 240, .h = 10 };
    inline for (.{ .{ "", 20 }, .{ "block-size: 50px", 50 } }) |case| {
        const declared, const size = case;
        const sheet = css ++ ".table { display: table; border-spacing: 0; " ++ declared ++ " }";
        const rl: Rect = .{ .x = 8, .y = 0, .w = size, .h = 30 };
        try expectPlaces(&page, .vertical_rl, sheet, &names, &.{ rl, .{ .x = 8 + size, .y = 0, .w = 12, .h = 30 }, rl, .{ .x = 0, .y = 0, .w = 8, .h = 30 }, after });
        const lr: Rect = .{ .x = 12, .y = 0, .w = size, .h = 30 };
        try expectPlaces(&page, .vertical_lr, sheet, &names, &.{ lr, .{ .x = 0, .y = 0, .w = 12, .h = 30 }, lr, .{ .x = 12 + size, .y = 0, .w = 8, .h = 30 }, after });
        try expectMixed(&page, sheet);
    }
}

test "an orthogonal subgrid takes the tracks of the grid it is in (css-grid-2 §9)" {
    const page = box("page", &.{turned("sub", &.{ box("a", &.{}), box("b", &.{}), box("c", &.{}) })});
    const items = [_]Tape.Id{ .named("a"), .named("b"), .named("c") };
    // Its rows are the columns of the page.
    const rows =
        \\.page { display: grid; inline-size: 60px; block-size: 40px; grid-template-columns: 10px 20px 30px; grid-template-rows: 40px }
        \\.sub { display: grid; grid-column: 1 / -1; grid-template-rows: subgrid [x] [y] [z] }
        \\.a { grid-row: x } .b { grid-row: y } .c { grid-row: z }
    ;
    const low: Rect = .{ .x = 0, .y = 0, .w = 10, .h = 40 };
    const middle: Rect = .{ .x = 10, .y = 0, .w = 20, .h = 40 };
    const high: Rect = .{ .x = 30, .y = 0, .w = 30, .h = 40 };
    try expectPlaces(&page, .vertical_lr, rows, &items, &.{ low, middle, high });
    try expectPlaces(&page, .vertical_rl, rows, &items, &.{ high, middle, low });
    try expectMixed(&page, rows);
    // Its columns are the rows of the page, from the bottom up where its lines
    // run so. A name is on the line that has it in the page.
    const columns =
        \\.page { display: grid; inline-size: 40px; block-size: 60px; grid-template-columns: 40px; grid-template-rows: [p] 10px 20px 30px [q] }
        \\.sub { display: grid; grid-row: 1 / -1; grid-template-columns: subgrid }
        \\.a, .b, .c { grid-row: 1 } .a { grid-column: p } .c { grid-column-end: q }
    ;
    const top: Rect = .{ .x = 0, .y = 0, .w = 40, .h = 10 };
    const center: Rect = .{ .x = 0, .y = 10, .w = 40, .h = 20 };
    const bottom: Rect = .{ .x = 0, .y = 30, .w = 40, .h = 30 };
    try expectPlaces(&page, .vertical_rl, columns, &items, &.{ top, center, bottom });
    try expectPlaces(&page, .sideways_lr, columns, &items, &.{ top, center, bottom });
    try expectMixed(&page, columns);
}

/// A paragraph whose line holds a grid with a subgrid of the class `turned`.
const SubgridInLine = struct {
    pub const Props = struct {};

    pub fn render(_: *SubgridInLine, ui: *Ui, _: Props) !void {
        const line = ui.openParagraph(.{ .id = .named("page"), .classes = classes(&.{"page"}) }, .{});
        defer ui.closeParagraph(line);
        const grid = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(grid);
        const sub = ui.open(.{ .id = .named("sub"), .classes = classes(&.{ "sub", "turned" }) });
        defer ui.close(sub);
        for ([_]Tape.Id{ .named("a"), .named("b") }) |id| {
            const item = ui.open(.{ .id = id, .classes = classes(&.{"item"}) });
            defer ui.close(item);
            ui.write("a a a a", .{});
        }
    }
};

const line_grid =
    \\.page { inline-size: 240px; font-size: 16px; line-height: 20px }
    \\.grid { display: inline-grid; vertical-align: top; grid-template-columns: 60px 70px; grid-template-rows: 90px }
    \\.turned { writing-mode: vertical-lr }
    \\.sub { display: grid; grid-column: 1 / -1; grid-template-rows: subgrid; place-items: start }
    \\.item { display: inline }
    \\
;

test "a grid on a line lays out what is in its orthogonal subgrid in the mode of that (css-grid-2 §9)" {
    // The rows of the subgrid are the columns of the grid. Its items are inline
    // elements, which have the mode of what they are in, and its size along
    // those rows has no say.
    for ([_][]const u8{ "", ".sub { width: 5px; max-width: 5px }" }) |more| {
        errdefer std.debug.print("{s}\n", .{more});
        const sheet = try testing.allocator.printSentinel("{s}{s}", .{ line_grid, more }, 0);
        defer testing.allocator.free(sheet);
        var window: TestWindow = try .init(testing.allocator, testing.io, SubgridInLine, .{}, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 130, .h = 90 }, placeOf(&window, .named("sub")));
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 20, .h = 56 }, placeOf(&window, .named("a")));
        try testing.expectEqual(Rect{ .x = 60, .y = 0, .w = 20, .h = 56 }, placeOf(&window, .named("b")));
    }
}

test "a share of a margin shortens the lines of an orthogonal box (css-writing-modes-4 §7.3.1)" {
    const page = box("page", &.{turned("inner", &.{ box("a", &.{}), box("a", &.{}), box("last", &.{}) })});
    const css =
        \\.page { display: flow-root; inline-size: 200px; block-size: 100px }
        \\.inner { display: flow-root; margin-inline-start: 10% }
        \\.a, .last { float: inline-start; inline-size: 40px; block-size: 12px }
    ;
    const names = [_]Tape.Id{ .named("inner"), .named("last") };
    // Two of the three floats fit on a line of 80.
    try expectPlaces(&page, .vertical_lr, css, &names, &.{ .{ .x = 0, .y = 20, .w = 24, .h = 80 }, .{ .x = 12, .y = 20, .w = 12, .h = 40 } });
    try expectPlaces(&page, .vertical_rl, css, &names, &.{ .{ .x = 0, .y = 20, .w = 24, .h = 80 }, .{ .x = 0, .y = 20, .w = 12, .h = 40 } });
    try expectMixed(&page, css);
}

test "an orthogonal cell aligns its content across its own lines (css-writing-modes-4 §7.1)" {
    const page = box("page", &.{box("table", &.{
        turned("middle", &.{box("a", &.{})}),
        turned("low", &.{box("b", &.{})}),
        box("tall", &.{}),
    })});
    const css =
        \\.page { display: flow-root; inline-size: 240px; block-size: 200px }
        \\.table { display: table; border-spacing: 0 }
        \\.middle, .low, .tall { display: table-cell; padding: 0 }
        \\.middle, .low { inline-size: 60px; block-size: 50px }
        \\.middle { vertical-align: middle; padding-inline-start: 4px }
        \\.low { vertical-align: bottom; padding-block-end: 6px }
        \\.a, .b { display: block; inline-size: 30px; block-size: 10px }
        \\.tall { inline-size: 20px; block-size: 90px }
    ;
    const names = [_]Tape.Id{ .named("middle"), .named("a"), .named("low"), .named("b") };
    const middle: Rect = .{ .x = 0, .y = 0, .w = 50, .h = 90 };
    const a: Rect = .{ .x = 20, .y = 4, .w = 10, .h = 30 };
    const low: Rect = .{ .x = 50, .y = 0, .w = 50, .h = 90 };
    try expectPlaces(&page, .vertical_lr, css, &names, &.{ middle, a, low, .{ .x = 84, .y = 0, .w = 10, .h = 30 } });
    try expectPlaces(&page, .vertical_rl, css, &names, &.{ middle, a, low, .{ .x = 56, .y = 0, .w = 10, .h = 30 } });
    try expectMixed(&page, css);
}

fn lettered(comptime name: []const u8) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{ name, "turned" }) }, .text = "a" };
}

test "items share the baselines of their own lines along each axis, at the end their blocks start from (css-align-3 §9.2)" {
    const page = box("page", &.{ lettered("small"), lettered("large") });
    // A letter of 16 stands 12 over its baseline and one of 32 stands 24 over
    // it, or half of each where the baseline is the central one. Each case has
    // the left edges of the two for `baseline` and for `last baseline`, in 100
    // across.
    const Edges = struct { WritingMode, []const u8, [2]f32, [2]f32 };
    for ([_]Edges{
        .{ .vertical_lr, "mixed", .{ 8, 0 }, .{ 76, 68 } },
        .{ .vertical_rl, "mixed", .{ 76, 68 }, .{ 8, 0 } },
        .{ .vertical_lr, "sideways", .{ 4, 0 }, .{ 72, 68 } },
        .{ .vertical_rl, "sideways", .{ 72, 68 }, .{ 4, 0 } },
        .{ .sideways_lr, "mixed", .{ 12, 0 }, .{ 80, 68 } },
        .{ .sideways_rl, "mixed", .{ 72, 68 }, .{ 4, 0 } },
    }) |case| {
        const mode, const orientation, const first, const last = case;
        for ([_]struct { WritingMode, []const u8 }{
            .{ .horizontal_tb, ".page { display: grid; grid-template-columns: 100px; justify-items: var(--shared) }" },
            .{ .horizontal_tb, ".page { display: flex; flex-direction: column; inline-size: 100px; align-items: var(--shared) }" },
            .{ mode, ".page { display: grid; grid-template-rows: 100px; grid-auto-flow: column; align-items: var(--shared) }" },
            .{ mode, ".page { display: flex; flex-direction: row; block-size: 100px; align-items: var(--shared) }" },
        }) |container| for ([_][]const u8{ "baseline", "last baseline" }, [_][2]f32{ first, last }) |shared, expected| {
            const outer, const layout = container;
            errdefer std.debug.print("{t} {s}, {s}: {s}\n", .{ mode, orientation, shared, layout });
            const css = try testing.allocator.printSentinel(
                "{s}\n.page {{ --shared: {s}; text-orientation: {s}; line-height: 1 }}\n.small {{ font-size: 16px }} .large {{ font-size: 32px }}",
                .{ layout, shared, orientation },
                0,
            );
            defer testing.allocator.free(css);
            var window = try openMixed(&page, outer, mode, css);
            defer window.deinit();
            try testing.expectEqual(expected, .{ placeOf(&window, .named("small")).x, placeOf(&window, .named("large")).x });
        };
    }
}

test "a box takes no baseline from one whose lines run across its own, and its border box gives it one (css-align-3 §9.1)" {
    const page = box("page", &.{
        box("small", &.{ lettered("across"), .{ .box = .{ .id = .named("words") }, .text = "a" } }),
        box("large", &.{lettered("across")}),
        .{ .box = .{ .id = .named("letter"), .classes = classes(&.{"letter"}) }, .text = "a" },
    });
    const css =
        \\.page { display: flex; flex-direction: row; align-items: baseline; line-height: 1; font-size: 16px }
        \\.small, .large, .across { display: block }
        \\.across { block-size: 40px; inline-size: 30px }
        \\.letter { font-size: 32px }
    ;
    var window = try openMixed(&page, .horizontal_tb, .vertical_rl, css);
    defer window.deinit();
    // The words under the first are on the line of the letter, and so is the
    // under edge of the second, which holds no other line.
    try testing.expectEqual(0, placeOf(&window, .named("small")).y);
    try testing.expectEqual(30, placeOf(&window, .named("words")).y);
    try testing.expectEqual(12, placeOf(&window, .named("large")).y);
    try testing.expectEqual(18, placeOf(&window, .named("letter")).y);
}

test "an orthogonal item leaves its container no less than its longest word (css-writing-modes-4 §7.3.2)" {
    const words: Element = .{ .box = .{ .id = .named("words"), .classes = classes(&.{ "words", "turned" }) }, .text = "a a a a" };
    const page = box("page", &.{ words, box("after", &.{}) });
    // Its content is seven letters of 8 long, and a word is one.
    for ([_][]const u8{
        ".page { display: grid; height: 64px; grid-template-rows: repeat(4, 1fr) }",
        ".page { display: flex; flex-direction: column; height: 64px; align-items: start } .after { height: 48px; flex: none }",
    }) |layout| {
        errdefer std.debug.print("{s}\n", .{layout});
        const css = try testing.allocator.printSentinel("{s}\n.page {{ font-size: 16px; line-height: 1 }} .words {{ flex: 0 1 auto; justify-self: start }}", .{layout}, 0);
        defer testing.allocator.free(css);
        var window = try openMixed(&page, .horizontal_tb, .vertical_lr, css);
        defer window.deinit();
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 64, .h = 16 }, placeOf(&window, .named("words")));
    }
}

test "a row that takes the largest size of an orthogonal item takes it past the height of its grid (css-grid-2 §12.5)" {
    const words: Element = .{ .box = .{ .id = .named("words"), .classes = classes(&.{ "words", "turned" }) }, .text = "a a a a a" };
    const page = box("page", &.{words});
    // Its content is nine letters of 8 long, and the grid as high as eight.
    for ([_]struct { []const u8, f32 }{ .{ "max-content", 72 }, .{ "minmax(0, max-content)", 64 }, .{ "fit-content(68px)", 64 } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const css = try testing.allocator.printSentinel(".page {{ display: grid; height: 64px; grid-template-rows: {s}; font-size: 16px; line-height: 1 }} .words {{ justify-self: start }}", .{case[0]}, 0);
        defer testing.allocator.free(css);
        var window = try openMixed(&page, .horizontal_tb, .vertical_lr, css);
        defer window.deinit();
        try testing.expectEqual(case[1], placeOf(&window, .named("words")).h);
    }
}

test "self-start and self-end are where an item of another mode starts and ends (css-align-3 §4.1)" {
    const page = box("page", &.{ turned("first", &.{}), turned("last", &.{}) });
    const row = ".page { display: flex; flex-direction: row; inline-size: 100px; block-size: 80px } .first { align-self: self-start } .last { align-self: self-end }\n";
    const column = ".page { display: flex; flex-direction: column; inline-size: 100px; block-size: 80px } .first { align-self: self-start } .last { align-self: self-end }\n";
    const grid = ".page { display: grid; inline-size: 100px; grid-template: 80px / 50px 50px } .first { align-self: self-start; justify-self: self-start } .last { align-self: self-end; justify-self: self-end }\n";
    const sizes = ".turned { inline-size: 20px; block-size: 10px }";
    const names = [_]Tape.Id{ .named("first"), .named("last") };
    const top: Rect = .{ .x = 0, .y = 0, .w = 10, .h = 20 };
    // Its lines run down, or up where it reads from right to left.
    try expectPlaces(&page, .vertical_rl, row ++ sizes, &names, &.{ top, .{ .x = 10, .y = 60, .w = 10, .h = 20 } });
    try expectPlaces(&page, .sideways_lr, row ++ sizes, &names, &.{ .{ .x = 0, .y = 60, .w = 10, .h = 20 }, .{ .x = 10, .y = 0, .w = 10, .h = 20 } });
    try expectPlaces(&page, .vertical_lr, row ++ sizes ++ " .turned { direction: rtl }", &names, &.{ .{ .x = 0, .y = 60, .w = 10, .h = 20 }, .{ .x = 10, .y = 0, .w = 10, .h = 20 } });
    // And its blocks to the left.
    try expectPlaces(&page, .vertical_rl, column ++ sizes, &names, &.{ .{ .x = 90, .y = 0, .w = 10, .h = 20 }, .{ .x = 0, .y = 20, .w = 10, .h = 20 } });
    try expectPlaces(&page, .vertical_lr, column ++ sizes, &names, &.{ top, .{ .x = 90, .y = 20, .w = 10, .h = 20 } });
    try expectPlaces(&page, .vertical_rl, grid ++ sizes, &names, &.{ .{ .x = 40, .y = 0, .w = 10, .h = 20 }, .{ .x = 50, .y = 60, .w = 10, .h = 20 } });
    try expectMixed(&page, row ++ sizes);
    try expectMixed(&page, column ++ sizes);
    try expectMixed(&page, grid ++ sizes);
}

test "left and right are sides of a column whose blocks follow each other across (css-align-3 §4.1)" {
    const page = box("page", &.{box("a", &.{})});
    for ([_]struct { WritingMode, []const u8, f32 }{
        .{ .vertical_rl, "left", 0 },
        .{ .vertical_rl, "right", 80 },
        .{ .vertical_lr, "left", 0 },
        .{ .vertical_lr, "right", 80 },
        .{ .sideways_lr, "right", 80 },
        .{ .sideways_rl, "left", 0 },
    }) |case| {
        const mode, const side, const x = case;
        for ([_][]const u8{ "column", "column-reverse" }) |direction| {
            errdefer std.debug.print("{t} {s} {s}\n", .{ mode, side, direction });
            const css = try testing.allocator.printSentinel(".page {{ display: flex; flex-direction: {s}; width: 100px; height: 50px; justify-content: {s} }} .a {{ width: 20px; height: 10px }}", .{ direction, side }, 0);
            defer testing.allocator.free(css);
            var window = try openMixed(&page, mode, mode, css);
            defer window.deinit();
            try testing.expectEqual(x, placeOf(&window, .named("a")).x);
        }
    }
}

test "the lines of an orthogonal box are no longer than the window in a larger scroll container (css-writing-modes-4 §7.3.1)" {
    const page = box("page", &.{box("around", &.{turned("inner", &.{ box("a", &.{}), box("a", &.{}), box("a", &.{}) })})});
    const css =
        \\.page { display: block; overflow: hidden; height: 5000px }
        \\.around { display: block }
        \\.inner { display: flow-root }
        \\.a { float: inline-start; inline-size: 40vh; block-size: 10px }
    ;
    var window = try openMixed(&page, .horizontal_tb, .vertical_lr, css);
    defer window.deinit();
    try testing.expectEqual(20, placeOf(&window, .named("inner")).w);
}

const KeptModes = struct {
    clicks: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *KeptModes, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}), .width = .fill, .height = .fill });
        defer ui.close(page);
        const grid = ui.open(.{ .id = .named("grid"), .classes = classes(&.{"grid"}), .clickable = true });
        defer ui.close(grid);
        if (ui.wasClicked(grid)) self.clicks += 1;
        const part = ui.open(.{ .classes = classes(&.{"part"}) });
        defer ui.close(part);
        ui.close(ui.open(.{ .id = .named("inside"), .classes = classes(&.{"inside"}) }));
        const lines = ui.open(.{ .id = .named("lines"), .classes = classes(&.{"lines"}) });
        defer ui.close(lines);
        ui.write("縦書き", .{});
    }
};

test "a tape with vertical modes whose body declares what it declared is kept, and lays out nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(KeptModes, .{}, .{ .size = .{ .w = 200, .h = 100 }, .sheet =
        \\.page { display: flow-root; writing-mode: vertical-rl }
        \\.grid { display: grid; grid-template-columns: 30px 40px; grid-template-rows: 20px 50px; padding: 5% }
        \\.part { display: grid; writing-mode: horizontal-tb; grid-area: 1 / 1 / 3 / 3; grid-template: subgrid / subgrid }
        \\.inside { grid-area: 1 / 1 }
        \\.lines { display: block; writing-mode: sideways-lr; grid-area: 2 / 2 }
    });
    const inside = (try driver.find(.{ .id = .named("inside") })).rect;
    const at: geometry.Point = .{ .x = inside.x + 5, .y = inside.y + 5 };
    try driver.act(&.{.{ .pointer_move = at }});
    const undrawn = driver.window.undrawn_frames;
    try driver.act(&.{
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    try testing.expect(driver.window.undrawn_frames > undrawn);
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try testing.expectEqual(inside, (try driver.find(.{ .id = .named("inside") })).rect);
    // The first column of the part is the last row of the grid around it.
    try testing.expectEqual(50, inside.w);
    try testing.expectEqual(30, inside.h);
}
