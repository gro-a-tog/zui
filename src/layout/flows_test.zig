//! Boxes in the writing modes of css-writing-modes-4, laid out in a window
//! that a sheet styles, with each rectangle where it stands on screen.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const WritingMode = @import("../style/writing_mode.zig").WritingMode;
const examples = @import("../css/cascade/examples.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Element = examples.Element;
const classes = examples.classes;
const TestWindow = @import("../testing.zig").Window;

/// Where the element `name` stands from the corner of the page.
fn placeOf(window: *const TestWindow, name: Tape.Id) Rect {
    const page = examples.rect(window, .named("page"));
    const own = examples.rect(window, name);
    return .{ .x = own.x - page.x, .y = own.y - page.y, .w = own.w, .h = own.h };
}

fn box(comptime name: []const u8, children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .children = children };
}

fn open(root: *const Element, mode: []const u8, css: []const u8) !TestWindow {
    const sheet = try std.fmt.allocPrintSentinel(testing.allocator, ".page {{ {s} }}\n{s}", .{ mode, css }, 0);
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
    const name = try testing.allocator.dupe(u8, @tagName(mode));
    defer testing.allocator.free(name);
    std.mem.replaceScalar(u8, name, '_', '-');
    const sheet = try std.fmt.allocPrintSentinel(testing.allocator, ".root {{ writing-mode: {s}; direction: {s} }}\n{s}", .{ name, direction, css }, 0);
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
        \\.a { margin-block: 10px 20px; margin-inline: 5px 9px }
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
        .{ "vertical-rl", .{ .x = 160, .y = 0, .w = 10, .h = 100 } },
        .{ "vertical-lr", .{ .x = 30, .y = 0, .w = 10, .h = 100 } },
    }) |case| {
        const mode, const stuck = case;
        const css = try std.fmt.allocPrint(testing.allocator, "writing-mode: {s}", .{mode});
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
    const sheet = try std.fmt.allocPrintSentinel(testing.allocator,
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
}
