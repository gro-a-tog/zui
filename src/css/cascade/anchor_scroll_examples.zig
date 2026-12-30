//! Boxes that follow the anchors they stand against through a scroll, as
//! css-anchor-position-1 §3.3 moves them.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const hit = @import("../../hit.zig");
const scrolling = @import("../../scroll.zig");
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

/// Fails unless the last paint draws the element named `name` at `at`, as high
/// as `h`.
fn expectHigh(driver: *const Harness.Driver, comptime name: []const u8, at: [2]f32, h: f32) !void {
    try expectAt(driver, name, at);
    try testing.expectApproxEqAbs(h, (try driver.find(.{ .id = .named(name) })).rect.h, 1e-2);
}

/// Fails unless the frames since the last action or step of the clock ran as
/// many layouts as `layouts` and no body.
fn expectWork(driver: *const Harness.Driver, layouts: u32) !void {
    const frame = driver.lastFrame();
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(layouts, frame.stats.layouts);
    try testing.expect(frame.frames <= 1);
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

/// Scrolls the element named `name` to `x` and `y`, as a program does.
fn jump(driver: *Harness.Driver, comptime name: []const u8, to: [2]f32, behavior: scrolling.Behavior) !void {
    const core = &driver.window.core;
    const found = try driver.find(.{ .id = .named(name) });
    const view = core.by_key.get(found.view).?;
    const clip = core.views.items(.tape)[view].clipByKey(found.key).?;
    _ = scrolling.to(core, view, clip, .{ .x = to[0], .y = to[1] }, behavior);
    try driver.settle();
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
        try harness.advance(.fromMilliseconds(160));
        try expectWork(driver, 1);
        if (i == 2) try testing.expectEqual(0, driver.lastFrame().allocations);
    }
}

/// The sheet of `pageOf` with a box that is as high as what its anchor leaves
/// free under it.
const filling = sheet ++
    \\.fill { position-area: bottom; align-self: stretch; height: auto }
    \\
;

test "a scroll moves a box with no body or layout, and once nothing scrolls for a while a layout measures it where it stands (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{leaf("menu", &.{ "box", "fill" })});
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = filling ++ ".list { scrollbar-width: none }" });
    try expectHigh(driver, "menu", .{ 70, 80 }, 220);
    // A wheel tells no end, and each notch puts it off.
    for ([_]f32{ 70, 60, 50 }) |y| {
        try scroll(driver, "list", .{ 0, 10 }, 0);
        try expectHigh(driver, "menu", .{ 70, y }, 220);
        try harness.advance(.fromMilliseconds(100));
        try expectWork(driver, 0);
        try expectHigh(driver, "menu", .{ 70, y }, 220);
    }
    // A layout in between leaves it as it is.
    driver.window.core.invalidate(0);
    try driver.settle();
    try expectHigh(driver, "menu", .{ 70, 50 }, 220);
    try harness.advance(.fromMilliseconds(60));
    try expectWork(driver, 1);
    try expectHigh(driver, "menu", .{ 70, 50 }, 250);
    for (0..3) |_| {
        try harness.advance(.fromSeconds(1));
        try testing.expectEqual(0, driver.lastFrame().frames);
    }
    // Where it did not move, nothing is left to do.
    try scroll(driver, "list", .{ 0, 10 }, 0);
    try scroll(driver, "list", .{ 0, -10 }, 0);
    try harness.advance(.fromSeconds(1));
    try testing.expectEqual(0, driver.lastFrame().frames);
}

test "a scroll that tells its end has a box measured anew at once (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{leaf("menu", &.{ "box", "fill" })});
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = filling });
    const over: geometry.Point = .{ .x = 100, .y = 50 };

    // Fingers that rest have not lifted.
    try driver.act(&.{.{ .scroll_from = .{ .position = over, .delta = .{ .y = 20 }, .source = .finger, .time = 1000 } }});
    try expectWork(driver, 0);
    try harness.advance(.fromSeconds(1));
    try expectWork(driver, 0);
    try expectHigh(driver, "menu", .{ 70, 60 }, 220);
    try driver.act(&.{.{ .scroll_from = .{ .position = over, .source = .finger, .has_ended = true, .time = 2000 } }});
    try expectWork(driver, 1);
    try expectHigh(driver, "menu", .{ 70, 60 }, 240);

    // Those that lift while they move leave the list coasting.
    for (0..4) |i| try driver.act(&.{.{ .scroll_from = .{ .position = over, .delta = .{ .y = 1 }, .source = .finger, .time = 3000 + (@as(u32, @intCast(i)) * 10) } }});
    try driver.act(&.{.{ .scroll_from = .{ .position = over, .source = .finger, .has_ended = true, .time = 3035 } }});
    try expectWork(driver, 0);
    try expectCoast(&harness, driver);

    // A program goes there at once or glides.
    try jump(driver, "list", .{ 0, 0 }, .instant);
    try expectWork(driver, 1);
    try expectHigh(driver, "menu", .{ 70, 80 }, 220);
    try jump(driver, "list", .{ 0, 30 }, .smooth);
    try expectWork(driver, 0);
    try expectCoast(&harness, driver);
    try expectHigh(driver, "menu", .{ 70, 50 }, 250);

    // The thumb is held until the button goes up.
    const thumb: geometry.Point = .{ .x = 196, .y = 10 };
    try driver.act(&.{ .{ .pointer_move = thumb }, .{ .pointer_button = .{ .position = thumb, .button = .left, .pressed = true } } });
    try driver.moveTo(.{ .x = 196, .y = 7 });
    try testing.expect(driver.window.core.scrollbars.drag != null);
    try expectWork(driver, 0);
    const y = (try driver.find(.{ .id = .named("menu") })).rect.y;
    try testing.expect(y > 50);
    try harness.advance(.fromSeconds(1));
    try expectHigh(driver, "menu", .{ 70, y }, 250);
    try driver.release();
    try expectWork(driver, 1);
    try expectHigh(driver, "menu", .{ 70, y }, 300 - y);
}

test "a box waits while a drag past an edge scrolls its anchor, and is measured once that rests (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = holding("page", &.{"page"}, &.{
        holding("list", &.{"list"}, &.{holding("long", &.{"long"}, &.{
            leaf("anchor", &.{"anchor"}),
            .{ .box = .{ .id = .named("grip"), .classes = classes(&.{"grip"}), .draggable = true } },
        })}),
        leaf("menu", &.{ "box", "fill" }),
    });
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = filling ++
        \\.grip { display: block; width: 20px; height: 10px }
    });
    const from: geometry.Point = .{ .x = 60, .y = 85 };
    try driver.act(&.{ .{ .pointer_move = from }, .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } } });
    try driver.moveTo(.{ .x = 60, .y = 79 });
    for (0..12) |_| try harness.advance(.fromMilliseconds(16));
    const y = (try driver.find(.{ .id = .named("menu") })).rect.y;
    try testing.expect(y < 75 and y > 40);
    try expectHigh(driver, "menu", .{ 70, y }, 220);
    try driver.release();
    try expectHigh(driver, "menu", .{ 70, y }, 220);
    try harness.advance(.fromMilliseconds(160));
    try testing.expectEqual(1, driver.lastFrame().stats.layouts);
    try expectHigh(driver, "menu", .{ 70, y }, 300 - y);
}

test "a box is measured in the frame in which a program scrolls a box of overflow: hidden around its anchor (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{ leaf("menu", &.{ "box", "fill" }), leaf("chained", &.{ "box", "chained" }) });
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = filling ++
        \\.list { overflow: hidden }
        \\.fill { anchor-name: --m }
        \\.chained { position-anchor: --m; position-area: right span-bottom; align-self: stretch; height: auto }
    });
    for ([_]f32{ 20, 35, 0 }) |y| {
        try jump(driver, "list", .{ 0, y }, .instant);
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        try testing.expectEqual(1, driver.lastFrame().frames);
        try expectHigh(driver, "menu", .{ 70, 80 - y }, 220 + y);
        try expectHigh(driver, "chained", .{ 90, 80 - y }, 220 + y);
        try harness.advance(.fromSeconds(1));
        try testing.expectEqual(0, driver.lastFrame().frames);
    }
}

/// Steps the clock until the list rests, and fails unless the box moved with no
/// layout until then and fills the page after.
fn expectCoast(harness: *Harness, driver: *Harness.Driver) !void {
    const h = (try driver.find(.{ .id = .named("menu") })).rect.h;
    var y = (try driver.find(.{ .id = .named("menu") })).rect.y;
    var steps: u32 = 0;
    while (true) : (steps += 1) {
        try harness.advance(.fromMilliseconds(16));
        const rect = (try driver.find(.{ .id = .named("menu") })).rect;
        try testing.expect(rect.y <= y);
        y = rect.y;
        if (!scrolling.isMoving(&driver.window.core)) break;
        try expectWork(driver, 0);
        try testing.expectApproxEqAbs(h, rect.h, 1e-2);
    }
    try testing.expect(steps > 5);
    try expectWork(driver, 1);
    try expectHigh(driver, "menu", .{ 70, y }, 300 - y);
}

test "only a scroll that moves its anchor keeps a box waiting (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{
        holding("other", &.{"other"}, &.{leaf("tall", &.{"tall"})}),
        leaf("menu", &.{ "box", "fill" }),
        leaf("chained", &.{ "box", "chained" }),
    });
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = filling ++
        \\.other { display: block; position: absolute; left: 250px; top: 0; width: 100px; height: 100px; overflow: scroll }
        \\.tall { display: block; height: 2000px }
        \\.fill { anchor-name: --m }
        \\.chained { position-anchor: --m; position-area: right span-bottom; align-self: stretch; height: auto }
    });
    try expectHigh(driver, "chained", .{ 90, 80 }, 220);
    try scroll(driver, "list", .{ 0, 20 }, 0);
    try jump(driver, "other", .{ 0, 1500 }, .smooth);
    try expectWork(driver, 0);
    try expectHigh(driver, "menu", .{ 70, 60 }, 220);
    try expectHigh(driver, "chained", .{ 90, 60 }, 220);
    try harness.advance(.fromMilliseconds(160));
    try testing.expect(scrolling.isMoving(&driver.window.core));
    try expectWork(driver, 1);
    try expectHigh(driver, "menu", .{ 70, 60 }, 240);
    try expectHigh(driver, "chained", .{ 90, 60 }, 240);
}

test "a box takes its place anew along the axes that it follows, and keeps it along the others (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{
        holding("other", &.{"other"}, &.{ leaf("beside", &.{"beside"}), leaf("tall", &.{"tall"}) }),
        leaf("across", &.{ "box", "across" }),
    });
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.other { display: block; position: absolute; left: 250px; top: 0; width: 100px; height: 100px; overflow: scroll }
        \\.beside { display: block; width: 60px; height: 70px; anchor-name: --b }
        \\.tall { display: block; height: 2000px }
        \\.across { left: anchor(left); right: 0; width: auto; top: anchor(--b bottom); bottom: 0; height: auto }
    });
    const across: Harness.Target = .{ .id = .named("across") };
    try testing.expectEqual(geometry.Rect{ .x = 50, .y = 70, .w = 350, .h = 230 }, (try driver.find(across)).rect);
    // The other list moves nothing that the box follows.
    try scroll(driver, "other", .{ 0, 25 }, 0);
    try harness.advance(.fromMilliseconds(160));
    try expectWork(driver, 0);
    try scroll(driver, "list", .{ 10, 25 }, 0);
    try testing.expectEqual(geometry.Rect{ .x = 40, .y = 70, .w = 350, .h = 230 }, (try driver.find(across)).rect);
    try harness.advance(.fromMilliseconds(160));
    try expectWork(driver, 1);
    try testing.expectEqual(geometry.Rect{ .x = 40, .y = 70, .w = 360, .h = 230 }, (try driver.find(across)).rect);
    try harness.advance(.fromSeconds(1));
    try expectWork(driver, 0);
}

test "a box that turned to its next position stays there once the scroll is over, while it fits (css-anchor-position-1 §6.5.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{leaf("tip", &.{ "box", "above" })});
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = sheet ++
        \\.above { position-area: top; height: 25px; position-try: flip-block }
    });
    try scroll(driver, "list", .{ 0, 20 }, 1);
    try expectAt(driver, "tip", .{ 70, 60 });
    try harness.advance(.fromMilliseconds(160));
    try scroll(driver, "list", .{ 0, -20 }, 0);
    try expectAt(driver, "tip", .{ 70, 80 });
    try harness.advance(.fromMilliseconds(160));
    try expectAt(driver, "tip", .{ 70, 80 });
}

test "a scroll of a page with no anchor starts no timer (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const root = pageOf(&.{leaf("plain", &.{"plain"})});
    const driver = try harness.openWindow(examples.Page, .{ .root = &root }, .{ .size = .{ .w = 400, .h = 300 }, .sheet =
        \\.page { display: block; position: relative; width: 400px; height: 300px }
        \\.list { display: block; width: 200px; height: 100px; overflow: scroll; scrollbar-width: none }
        \\.long { display: block; width: 900px; height: 700px }
        \\.plain { display: block; position: absolute; left: 10px; top: 120px; width: 20px; height: 10px; background: red }
    });
    for (0..3) |_| {
        try scroll(driver, "list", .{ 0, 10 }, 0);
        try testing.expectEqual(null, driver.window.core.scrolling.moved);
        try testing.expectEqual(null, driver.window.nextDeadline());
        try harness.advance(.fromMilliseconds(100));
        try testing.expectEqual(0, driver.lastFrame().frames);
    }
    try harness.advance(.fromSeconds(1));
    try testing.expectEqual(0, driver.lastFrame().frames);
}
