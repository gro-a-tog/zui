//! Boxes that follow the anchors they stand against through a scroll, as
//! css-anchor-position-1 §3.3 moves them.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const hit = @import("../../hit.zig");
const Harness = @import("../../testing/Harness.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;

fn leaf(comptime name: []const u8, comptime list: []const []const u8) Element {
    return holding(name, list, &.{});
}

fn holding(comptime name: []const u8, comptime list: []const []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(list) }, .children = children };
}

/// A page of 400 by 300 with a list of 200 by 100 at its corner that scrolls
/// both ways, in which an anchor of 60 by 40 stands at 50, 40.
const sheet =
    \\.page { display: block; position: relative; width: 400px; height: 300px }
    \\.list { display: block; width: 200px; height: 100px; overflow: scroll }
    \\.long { display: block; width: 900px; height: 700px; padding: 40px 0 0 50px }
    \\.anchor { display: block; width: 60px; height: 40px; anchor-name: --a }
    \\.box { display: block; position: absolute; position-anchor: --a; width: 20px; height: 10px; background: red }
    \\
;

fn pageOf(comptime children: []const Element) Element {
    return holding("page", &.{"page"}, &([_]Element{holding("list", &.{"list"}, &.{holding("long", &.{"long"}, &.{leaf("anchor", &.{"anchor"})})})} ++ children[0..children.len].*));
}

/// Fails unless the last paint draws the element named `name` at `at`.
fn expectAt(driver: *const Harness.Driver, comptime name: []const u8, at: [2]f32) !void {
    const rect = (try driver.find(.{ .id = .named(name) })).rect;
    errdefer std.debug.print("{s} is at {d}, {d}\n", .{ name, rect.x, rect.y });
    try testing.expectApproxEqAbs(at[0], rect.x, 1e-2);
    try testing.expectApproxEqAbs(at[1], rect.y, 1e-2);
}

/// Scrolls the element named `name` by `x` and `y`, and fails unless that ran
/// as many layouts as `layouts` and no body.
fn scroll(driver: *Harness.Driver, comptime name: []const u8, by: [2]f32, layouts: u32) !void {
    try driver.scroll(.{ .id = .named(name) }, .{ .x = by[0], .y = by[1] });
    const stats = driver.lastFrame().stats;
    try testing.expectEqual(0, stats.views_rendered);
    try testing.expectEqual(layouts, stats.layouts);
    if (layouts == 0) try testing.expectEqual(0, stats.segments_painted);
}

test "a box outside the scroll container of its anchor follows that with no body, layout or paint (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{
        leaf("area", &.{ "box", "area" }),
        leaf("sides", &.{ "box", "sides" }),
        leaf("across", &.{ "box", "across" }),
        leaf("center", &.{ "box", "center" }),
        leaf("still", &.{ "box", "still" }),
    });
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.area { position-area: bottom }
        \\.sides { left: anchor(right); top: anchor(top) }
        \\.across { left: anchor(left); top: 200px }
        \\.center { justify-self: anchor-center; top: 220px }
        \\.still { left: 5px; top: 240px; width: anchor-size(width) }
    });
    try expectAt(driver, "area", .{ 70, 80 });
    try expectAt(driver, "sides", .{ 110, 40 });
    try scroll(driver, "list", .{ 10, 25 }, 0);
    try expectAt(driver, "anchor", .{ 40, 15 });
    try expectAt(driver, "area", .{ 60, 55 });
    try expectAt(driver, "sides", .{ 100, 15 });
    try expectAt(driver, "across", .{ 40, 200 });
    try expectAt(driver, "center", .{ 60, 220 });
    try expectAt(driver, "still", .{ 5, 240 });

    // A layout keeps them there.
    driver.window.invalidate();
    try driver.settle();
    try expectAt(driver, "area", .{ 60, 55 });
    try expectAt(driver, "sides", .{ 100, 15 });
    try expectAt(driver, "center", .{ 60, 220 });
    try scroll(driver, "list", .{ -10, -25 }, 0);
    try expectAt(driver, "area", .{ 70, 80 });
    try expectAt(driver, "sides", .{ 110, 40 });
}

test "what paint draws of a box that follows its anchor and what a click there meets (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{.{ .box = .{ .id = .named("tip"), .classes = classes(&.{ "box", "area" }), .clickable = true }, .children = &.{
        leaf("part", &.{"part"}),
        leaf("raised", &.{"raised"}),
    } }});
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.area { position-area: bottom }
        \\.part { display: block; width: 4px; height: 4px; background: lime }
        \\.raised { display: block; position: absolute; left: 6px; top: 6px; width: 4px; height: 4px; background: blue }
    });
    try scroll(driver, "list", .{ 10, 25 }, 0);
    for (0..2) |_| {
        const placed = try driver.window.renderer.placed(testing.allocator);
        defer testing.allocator.free(placed);
        const drawn = placed[placed.len - 3 ..];
        try testing.expectEqual(geometry.Rect{ .x = 60, .y = 55, .w = 20, .h = 10 }, drawn[0].shown());
        try testing.expectEqual(geometry.Rect{ .x = 60, .y = 55, .w = 4, .h = 4 }, drawn[1].shown());
        try testing.expectEqual(geometry.Rect{ .x = 66, .y = 61, .w = 4, .h = 4 }, drawn[2].shown());
        const core = &driver.window.core;
        const met = hit.find(core, .{ .x = 78, .y = 57 }, .{ .clickable = true }).?;
        try testing.expectEqual((try driver.find(.{ .id = .named("tip") })).key, hit.keyOf(core, met));
        try testing.expectEqual(null, hit.find(core, .{ .x = 72, .y = 85 }, .{ .clickable = true }));
        // Painted anew, it is there too.
        driver.window.invalidate();
        try driver.settle();
    }
}

test "a box follows through every scroll container and sticky element around its anchor, and through a box its anchor is in (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = holding("page", &.{"page"}, &.{
        holding("list", &.{"list"}, &.{holding("long", &.{ "long", "plain" }, &.{
            holding("inner", &.{"inner"}, &.{holding("tall", &.{"tall"}, &.{leaf("anchor", &.{ "anchor", "stuck" })})}),
        })}),
        holding("first", &.{ "box", "below" }, &.{leaf("mark", &.{"mark"})}),
        leaf("second", &.{ "box", "chained" }),
        leaf("third", &.{ "box", "marked" }),
    });
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.plain { padding: 0 }
        \\.inner { display: block; width: 150px; height: 80px; overflow: scroll }
        \\.tall { display: block; height: 500px; padding-top: 20px }
        \\.stuck { position: sticky; top: 5px }
        \\.below { position-area: bottom; anchor-name: --b }
        \\.chained { position-anchor: --b; position-area: right }
        \\.mark { display: block; width: 6px; height: 6px; anchor-name: --m }
        \\.marked { position-anchor: --m; position-area: bottom }
    });
    try expectAt(driver, "first", .{ 20, 60 });
    try expectAt(driver, "second", .{ 40, 60 });
    try expectAt(driver, "third", .{ 13, 66 });
    // The first 15 move the anchor, and then it sticks.
    try scroll(driver, "inner", .{ 0, 10 }, 0);
    try expectAt(driver, "first", .{ 20, 50 });
    try expectAt(driver, "second", .{ 40, 50 });
    try expectAt(driver, "third", .{ 13, 56 });
    try scroll(driver, "inner", .{ 0, 30 }, 0);
    try expectAt(driver, "anchor", .{ 0, 5 });
    try expectAt(driver, "first", .{ 20, 45 });
    // Under the pointer the inner one has no more to scroll across.
    try scroll(driver, "inner", .{ 7, 0 }, 0);
    try expectAt(driver, "anchor", .{ -7, 5 });
    try expectAt(driver, "first", .{ 13, 45 });
    try expectAt(driver, "second", .{ 33, 45 });
    try expectAt(driver, "third", .{ 6, 51 });
    driver.window.invalidate();
    try driver.settle();
    try expectAt(driver, "first", .{ 13, 45 });
    try expectAt(driver, "second", .{ 33, 45 });
    try expectAt(driver, "third", .{ 6, 51 });
}

test "an inset follows where its anchor scrolls with the default one, and one of another keeps where it was (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{
        leaf("other", &.{"other"}),
        leaf("across", &.{ "box", "across" }),
        leaf("named", &.{ "box", "named" }),
        leaf("still", &.{ "box", "still" }),
    });
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.other { display: block; position: absolute; left: 250px; top: 150px; width: 30px; height: 30px; anchor-name: --o }
        \\.across { left: anchor(left); top: anchor(--o bottom) }
        \\.named { position-anchor: --o; left: anchor(--o right); top: anchor(--a bottom) }
        \\.still { position-anchor: none; left: anchor(--a right); top: anchor(--a top) }
    });
    try expectAt(driver, "across", .{ 50, 180 });
    try expectAt(driver, "named", .{ 280, 80 });
    try expectAt(driver, "still", .{ 110, 40 });
    try scroll(driver, "list", .{ 10, 25 }, 0);
    try expectAt(driver, "across", .{ 40, 180 });
    try expectAt(driver, "named", .{ 280, 80 });
    try expectAt(driver, "still", .{ 110, 40 });
    driver.window.invalidate();
    try driver.settle();
    try expectAt(driver, "across", .{ 40, 180 });
    try expectAt(driver, "named", .{ 280, 80 });
    try expectAt(driver, "still", .{ 110, 40 });
}

test "a scroll after which a box no longer fits lays it out in its next position, and no other one lays anything out (css-anchor-position-1 §6.5.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{leaf("tip", &.{ "box", "above" })});
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.above { position-area: top; height: 25px; position-try: flip-block }
    });
    try expectAt(driver, "tip", .{ 70, 15 });
    try scroll(driver, "list", .{ 0, 10 }, 0);
    try expectAt(driver, "tip", .{ 70, 5 });
    // Its top would be above the page, so it turns to the other side.
    try scroll(driver, "list", .{ 0, 10 }, 1);
    try expectAt(driver, "tip", .{ 70, 60 });
    // Back, it stays there while it fits.
    try scroll(driver, "list", .{ 0, -20 }, 0);
    try expectAt(driver, "tip", .{ 70, 80 });
    try scroll(driver, "list", .{ 10, 15 }, 0);
    try expectAt(driver, "tip", .{ 60, 65 });
    driver.window.invalidate();
    try driver.settle();
    try expectAt(driver, "tip", .{ 60, 65 });
}

/// Whether the last paint drew something red.
fn isShown(driver: *const Harness.Driver) !bool {
    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    for (placed) |one| {
        const shown = one.shown();
        if (std.meta.eql(one.record.color, geometry.Color.rgb(0xff0000)) and shown.w > 0 and shown.h > 0) return true;
    }
    return false;
}

test "a box hides while its anchor is scrolled out of sight, or while it overflows (css-anchor-position-1 §6.6)" {
    const root = pageOf(&.{leaf("tip", &.{ "box", "hiding" })});
    inline for (.{
        // The anchor ends 80 down the list, and the box starts 30 down the
        // page.
        .{ "position-area: bottom", 75 },
        .{ "position-area: top; position-visibility: no-overflow", 25 },
    }) |case| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++ ".hiding { " ++ case[0] ++ " }" });
        for (0..2) |_| {
            try testing.expect(try isShown(driver));
            try scroll(driver, "list", .{ 0, case[1] }, 0);
            try testing.expect(try isShown(driver));
            try scroll(driver, "list", .{ 0, 10 }, 1);
            try testing.expect(!try isShown(driver));
            try scroll(driver, "list", .{ 0, 10 }, 0);
            driver.window.invalidate();
            try driver.settle();
            try testing.expect(!try isShown(driver));
            try scroll(driver, "list", .{ 0, -20 }, 1);
            try testing.expect(try isShown(driver));
            try scroll(driver, "list", .{ 0, -case[1] }, 0);
        }
    }
}

test "a box follows an anchor in a list that scrolls from its right side, and hides with it (css-anchor-position-1 §3.3 and css-overflow-3 §scroll-origin-position)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{ leaf("tip", &.{ "box", "area" }), leaf("sides", &.{ "box", "sides" }) });
    // At its start the anchor is where the page of the others has it.
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.list { writing-mode: vertical-rl }
        \\.long { padding-right: 90px }
        \\.area { position-area: bottom }
        \\.sides { left: anchor(right); top: anchor(top); background: blue }
    });
    for (0..2) |_| {
        try expectAt(driver, "anchor", .{ 50, 40 });
        try expectAt(driver, "tip", .{ 70, 80 });
        try expectAt(driver, "sides", .{ 110, 40 });
        try scroll(driver, "list", .{ -40, 25 }, 0);
        try expectAt(driver, "anchor", .{ 90, 15 });
        try expectAt(driver, "tip", .{ 110, 55 });
        try expectAt(driver, "sides", .{ 150, 15 });
        driver.window.invalidate();
        try driver.settle();
        try expectAt(driver, "tip", .{ 110, 55 });
        try expectAt(driver, "sides", .{ 150, 15 });
        try testing.expect(try isShown(driver));
        try scroll(driver, "list", .{ -115, 0 }, 1);
        try testing.expect(!try isShown(driver));
        driver.window.invalidate();
        try driver.settle();
        try testing.expect(!try isShown(driver));
        try scroll(driver, "list", .{ 155, -25 }, 1);
        try testing.expect(try isShown(driver));
    }
}

test "a warm frame and a scroll of a page with a box that follows its anchor allocate nothing (css-anchor-position-1 §3.3)" {
    const root = pageOf(&.{leaf("tip", &.{ "box", "above" })});
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.above { position-area: top; height: 25px; position-try: flip-block }
    });
    for (0..3) |i| {
        try scroll(driver, "list", .{ 0, 5 }, 0);
        if (i == 2) try testing.expectEqual(0, driver.lastFrame().allocations);
        driver.window.invalidate();
        try driver.settle();
        if (i == 2) try testing.expectEqual(0, driver.lastFrame().allocations);
    }
}
