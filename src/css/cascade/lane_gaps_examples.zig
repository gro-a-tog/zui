//! The lines in the gaps of containers of `grid-lanes` (css-gaps-1,
//! css-grid-3 §gutters), as tests that cascade a sheet read at run time over a
//! window's tree.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Rect = geometry.Rect;
const Element = examples.Element;
const classes = examples.classes;
const open = examples.open;

const red: geometry.Color = .rgb(0xff0000);
const lime: geometry.Color = .rgb(0x00ff00);
const blue: geometry.Color = .rgb(0x0000ff);

/// Two lanes 50 pixels wide with a gap of 10, whose lines across them are blue
/// and whose line between them is red.
const base =
    \\.page { display: block }
    \\.lanes { display: grid-lanes; width: 110px; grid-template-columns: 50px 50px; gap: 10px; row-rule: 2px solid blue; column-rule: 4px solid red }
    \\.low { grid-column: 1; height: 20px }
    \\.high { grid-column: 2; height: 40px }
    \\.wide { grid-column: 1 / 3; height: 10px }
    \\
;

/// A box of class `name` around `children`.
fn box(comptime name: []const u8, children: []const Element) Element {
    return .{ .box = .{ .classes = classes(&.{name}) }, .children = children };
}

/// Lanes of the boxes whose classes are `names`.
fn lanes(comptime names: []const []const u8) Element {
    const container = comptime container: {
        var items: [names.len]Element = undefined;
        for (names, &items) |name, *item| item.* = box(name, &.{});
        const all = items;
        break :container [1]Element{box("lanes", &all)};
    };
    return box("page", &container);
}

/// Expects the rectangles of what is drawn in `color` to be `expected`, in
/// order.
fn expectDrawn(window: anytype, color: geometry.Color, expected: []const Rect) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var drawn: std.ArrayList(Rect) = .empty;
    defer drawn.deinit(testing.allocator);
    for (records) |record| if (std.meta.eql(record.color, color)) try drawn.append(testing.allocator, record.rect);
    try testing.expectEqualSlices(Rect, expected, drawn.items);
}

/// Expects lanes of the boxes `names` with `rules` after `base` to have the
/// lines `across` before their items and `between` between them.
fn expectLines(comptime names: []const []const u8, comptime rules: []const u8, across: []const Rect, between: []const Rect) !void {
    var window = try open(&lanes(names), base ++ rules);
    defer window.deinit();
    try expectDrawn(&window, blue, across);
    try expectDrawn(&window, red, between);
}

test "each item of a lane but the first has a line before it, css-gaps-1 §3.1" {
    try expectLines(&.{ "low", "high", "low", "high" }, "", &.{
        .{ .x = 0, .y = 24, .w = 50, .h = 2 },
        .{ .x = 60, .y = 44, .w = 50, .h = 2 },
    }, &.{.{ .x = 53, .y = 0, .w = 4, .h = 90 }});
}

test "an item across lanes has a line before it in each, and breaks the one between them, css-gaps-1 §3.2" {
    const names = [_][]const u8{ "low", "high", "wide", "low" };
    const across = [_]Rect{
        .{ .x = 0, .y = 44, .w = 50, .h = 2 },
        .{ .x = 0, .y = 64, .w = 50, .h = 2 },
        .{ .x = 60, .y = 44, .w = 50, .h = 2 },
    };
    try expectLines(&names, "", &across, &.{ .{ .x = 53, .y = 0, .w = 4, .h = 40 }, .{ .x = 53, .y = 70, .w = 4, .h = 20 } });
    try expectLines(&names, ".lanes { column-rule-break: none }", &across, &.{.{ .x = 53, .y = 0, .w = 4, .h = 90 }});
    // The first item of the second lane starts under one of the first.
    try expectLines(&.{ "low", "wide" }, "", &.{
        .{ .x = 0, .y = 24, .w = 50, .h = 2 },
        .{ .x = 60, .y = 24, .w = 50, .h = 2 },
    }, &.{.{ .x = 53, .y = 0, .w = 4, .h = 20 }});
}

test "an item across lanes breaks the line between them where its margins end above it" {
    // Its margin box ends at 30, and the item after it starts at 40.
    try expectLines(&.{ "low", "high", "wide", "low" }, ".wide { margin-bottom: -30px }", &.{
        .{ .x = 0, .y = 34, .w = 50, .h = 2 },
        .{ .x = 0, .y = 44, .w = 50, .h = 2 },
        .{ .x = 60, .y = 44, .w = 50, .h = 2 },
    }, &.{.{ .x = 53, .y = 0, .w = 4, .h = 30 }});
}

test "the gaps of both lanes end the line between them as one where they overlap, css-gaps-1 §3.3" {
    try expectLines(&.{ "low", "high", "low" }, ".high { height: 25px } .low + .low { height: 10px } .lanes { column-rule-break: intersection } .high + .low { height: 30px }", &.{
        .{ .x = 0, .y = 24, .w = 50, .h = 2 },
    }, &.{ .{ .x = 53, .y = 0, .w = 4, .h = 20 }, .{ .x = 53, .y = 30, .w = 4, .h = 30 } });
}

test "the line between lanes shows beside the items that ask for it, css-gaps-1 §3.4" {
    const names = [_][]const u8{ "low", "high" };
    try expectLines(&names, ".lanes { column-rule-visibility-items: around; height: 60px }", &.{}, &.{.{ .x = 53, .y = 0, .w = 4, .h = 60 }});
    try expectLines(&.{"low"}, ".lanes { column-rule-visibility-items: around; width: 170px; grid-template-columns: repeat(3, 50px) }", &.{}, &.{.{ .x = 53, .y = 0, .w = 4, .h = 20 }});
    try expectLines(&names, ".lanes { column-rule-visibility-items: between }", &.{}, &.{.{ .x = 53, .y = 0, .w = 4, .h = 20 }});
    // An item across both that aligns at the start stands in the first alone.
    try expectLines(&.{"wide"}, ".lanes { column-rule-visibility-items: between; column-rule-break: none } .wide { width: 40px; justify-self: start }", &.{}, &.{});
}

test "a list goes from where the items stack, css-gaps-1 §3.6" {
    const rules = ".lanes { row-rule-color: blue, lime; column-rule-style: none } .high { height: 10px } ";
    const names = [_][]const u8{ "high", "high", "high" };
    inline for (.{ "", ".lanes { grid-lanes-direction: column fill-reverse }" }, .{ 14, 34 }, .{ 34, 14 }) |rule, first, second| {
        var window = try open(&lanes(&names), base ++ rules ++ rule);
        defer window.deinit();
        try expectDrawn(&window, blue, &.{.{ .x = 60, .y = first, .w = 50, .h = 2 }});
        try expectDrawn(&window, lime, &.{.{ .x = 60, .y = second, .w = 50, .h = 2 }});
    }
}

test "items that stack across have lines down before them" {
    var window = try open(&lanes(&.{ "first", "first", "second" }), base ++
        \\.lanes { grid-template-columns: none; grid-template-rows: 20px 30px; justify-items: start }
        \\.first { grid-row: 1; width: 30px } .second { grid-row: 2; width: 60px }
    );
    defer window.deinit();
    try expectDrawn(&window, red, &.{.{ .x = 33, .y = 0, .w = 4, .h = 20 }});
    try expectDrawn(&window, blue, &.{.{ .x = 0, .y = 24, .w = 110, .h = 2 }});
}

test "a subgrid that stacks draws lines in the lanes it takes" {
    const items = [_]Element{ box("low", &.{}), box("high", &.{}), box("low", &.{}) };
    var window = try open(&box("grid", &.{ box("empty", &.{}), box("lanes", &items) }), base ++
        \\.grid { display: grid; width: 170px; grid-template-columns: 50px 50px 50px; column-gap: 10px }
        \\.lanes { width: auto; grid-column: 2 / 4; grid-template-columns: subgrid }
    );
    defer window.deinit();
    try expectDrawn(&window, blue, &.{.{ .x = 60, .y = 24, .w = 50, .h = 2 }});
    try expectDrawn(&window, red, &.{.{ .x = 113, .y = 0, .w = 4, .h = 50 }});
}

test "columns break the lines of each lane by itself, css-gaps-1 §3.6" {
    const items = [_]Element{ box("low", &.{}), box("high", &.{}), box("low", &.{}), box("high", &.{}), box("low", &.{}) };
    var window = try open(&box("columns", &.{box("lanes", &items)}), base ++
        \\.columns { display: block; width: 240px; height: 60px; columns: 2; column-gap: 20px; column-fill: auto }
        \\.lanes { row-rule-color: blue, lime }
        \\.low { break-inside: avoid }
    );
    defer window.deinit();
    // The second item of the second lane goes on for 30 pixels, and the last
    // of the first moves to the next column without the line before it.
    try expectDrawn(&window, blue, &.{
        .{ .x = 0, .y = 24, .w = 50, .h = 2 },
        .{ .x = 60, .y = 44, .w = 50, .h = 2 },
    });
    try expectDrawn(&window, lime, &.{});
    try expectDrawn(&window, red, &.{ .{ .x = 53, .y = 0, .w = 4, .h = 60 }, .{ .x = 183, .y = 0, .w = 4, .h = 30 } });
}

/// Lanes of cards with lines in their gaps, by themselves and in columns.
const Lines = struct {
    pub const Props = struct { revision: *const u32 };

    pub fn render(_: *Lines, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        inline for (.{ "lanes", "columns" }) |name| {
            const outer = ui.open(.{ .classes = classes(&.{name}) });
            defer ui.close(outer);
            const container = ui.open(.{ .classes = classes(&.{"lanes"}) });
            defer ui.close(container);
            for (0..4) |_| inline for (.{ "low", "high", "wide" }) |item| {
                ui.close(ui.open(.{ .classes = classes(&.{item}), .background = if (props.revision.* % 2 == 0) red else blue }));
            };
        }
    }
};

test "a warm frame with lines between lanes allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var revision: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Lines, .{ .revision = &revision }, .{ .sheet = base ++ ".columns { display: block; width: 240px; columns: 2; column-gap: 20px }" });
    defer window.deinit();
    for (0..2) |_| {
        revision += 1;
        window.invalidate();
        try window.frame();
    }
    for (0..3) |_| {
        revision += 1;
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
    }
    // The last lanes stand in columns.
    try testing.expect(window.core.views.items(.tape)[Core.root].layout_scratch.?.gaps.?.spots.items.len != 0);
}
