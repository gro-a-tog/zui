//! Boxes that stand against an element of another view, and those that a body
//! opens in the top layer and a sheet places, by css-anchor-position-1.

const std = @import("std");
const testing = std.testing;
const Ui = @import("../../Ui.zig");
const Harness = @import("../../testing/Harness.zig");
const classes = @import("examples.zig").classes;

/// Fails unless the last paint draws the element named `name` at `at`.
fn expectAt(driver: *const Harness.Driver, comptime name: []const u8, at: [2]f32) !void {
    const rect = (try driver.find(.{ .id = .named(name) })).rect;
    errdefer std.debug.print("{s} is at {d}, {d}\n", .{ name, rect.x, rect.y });
    try testing.expectApproxEqAbs(at[0], rect.x, 1e-2);
    try testing.expectApproxEqAbs(at[1], rect.y, 1e-2);
}

fn leaf(ui: *Ui, comptime name: []const u8, comptime list: []const []const u8) Ui.Node {
    const node = ui.open(.{ .id = .named(name), .classes = classes(list) });
    ui.close(node);
    return node;
}

/// How often each view of a test ran its body.
const Runs = struct { page: u32 = 0, button: u32 = 0 };

/// A list that scrolls and holds a view with a button in it, a tip beside the
/// list, and two more such views.
const Page = struct {
    pub const Props = struct { runs: *Runs };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        props.runs.page += 1;
        const page = ui.open(.{ .id = .named("page"), .classes = classes(&.{"page"}) });
        defer ui.close(page);
        _ = leaf(ui, "early", &.{ "tip", "early" });
        {
            const list = ui.open(.{ .id = .named("list"), .classes = classes(&.{"list"}) });
            defer ui.close(list);
            const long = ui.open(.{ .classes = classes(&.{"long"}) });
            defer ui.close(long);
            _ = ui.mount(Button, .{ .runs = props.runs, .which = .first }, .{ .id = .named("first"), .classes = classes(&.{"slot"}) });
            const row = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(row);
            _ = ui.mount(Button, .{ .runs = props.runs, .which = .second }, .{ .id = .named("second"), .classes = classes(&.{"slot"}) });
            _ = leaf(ui, "beside", &.{ "tip", "beside" });
        }
        _ = leaf(ui, "tip", &.{ "tip", "late" });
        _ = ui.mount(Button, .{ .runs = props.runs, .which = .third }, .{ .id = .named("third"), .classes = classes(&.{ "slot", "aside" }) });
    }
};

const Button = struct {
    pub const Props = struct { runs: *Runs, which: enum { first, second, third } };

    pub fn render(_: *Button, ui: *Ui, props: Props) !void {
        props.runs.button += 1;
        const around = ui.open(.{ .classes = classes(&.{"around"}) });
        defer ui.close(around);
        switch (props.which) {
            .first => _ = leaf(ui, "button", &.{ "button", "first" }),
            .second => _ = leaf(ui, "other", &.{ "button", "second" }),
            .third => _ = leaf(ui, "inner", &.{ "tip", "inner" }),
        }
    }
};

const page_sheet =
    \\.page { display: block; position: relative; width: 400px; height: 300px }
    \\.list { display: block; width: 200px; height: 100px; overflow: scroll }
    \\.long { display: block; width: 900px; height: 700px; padding: 20px 0 0 30px }
    \\.row { display: block; position: relative; width: 300px; height: 60px }
    \\.slot { display: block; width: 100px; height: 40px }
    \\.aside { position: absolute; left: 300px; top: 100px }
    \\.around { display: block; padding: 5px; width: 100% }
    \\.button { display: block; width: 40px; height: 20px }
    \\.first { anchor-name: --first, --any }
    \\.second { anchor-name: --second, --any }
    \\.tip { display: block; position: absolute; width: 20px; height: 10px; background: red; position-area: right; position-anchor: --first }
    \\
;

test "a box stands against an element of another view, and follows it through a scroll with no body and no layout (css-anchor-position-1 §2.3 and §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: Runs = .{};
    const driver = try harness.openWindow(Page, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page_sheet ++
        \\.beside { position-anchor: --second }
        \\.inner { position: fixed; position-area: bottom }
        \\.list:hover .button { width: 50px }
    });
    try expectAt(driver, "button", .{ 35, 25 });
    // Right of the first button, 40 by 20, wherever the box is declared.
    try expectAt(driver, "tip", .{ 75, 30 });
    try expectAt(driver, "early", .{ 75, 30 });
    try expectAt(driver, "inner", .{ 45, 45 });
    // The second button is 40 down, in the row that holds the box too.
    try expectAt(driver, "beside", .{ 75, 70 });
    try testing.expectEqual(Runs{ .page = 1, .button = 3 }, runs);

    // The pointer over the list makes each button 10 wider, with no body.
    try driver.moveTo(.{ .x = 150, .y = 50 });
    try expectAt(driver, "tip", .{ 85, 30 });
    try expectAt(driver, "beside", .{ 85, 70 });
    for (0..3) |i| {
        try driver.scroll(.{ .id = .named("list") }, .{ .x = 2, .y = 5 });
        const by: f32 = @floatFromInt(i + 1);
        try expectAt(driver, "tip", .{ 85 - 2 * by, 30 - 5 * by });
        try expectAt(driver, "early", .{ 85 - 2 * by, 30 - 5 * by });
        try expectAt(driver, "beside", .{ 85 - 2 * by, 70 - 5 * by });
        try testing.expectEqual(0, driver.lastFrame().stats.layouts);
        try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    }
    driver.window.invalidate();
    try driver.settle();
    try expectAt(driver, "tip", .{ 79, 15 });
    try expectAt(driver, "beside", .{ 79, 55 });
}

test "a name means the anchor of the nearest view around that has one, the last of these, and only in its scope (css-anchor-position-1 §2.2 and §2.3)" {
    inline for (.{
        .{ "", .{ 75, 65 }, .{ 75, 65 } },
        .{ ".row { anchor-scope: --any }", .{ 75, 25 }, .{ 75, 65 } },
        .{ ".around { anchor-scope: all }", .{ 7, 9 }, .{ 37, 69 } },
    }) |case| {
        const rules, const tip, const beside = case;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var runs: Runs = .{};
        const driver = try harness.openWindow(Page, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page_sheet ++
            \\.tip { position-anchor: --any; position-area: none; left: anchor(right, 7px); top: anchor(top, 9px) }
            \\
        ++ rules });
        try expectAt(driver, "tip", tip);
        try expectAt(driver, "beside", beside);
    }
}

test "a box hides while its anchor in another view is scrolled out of sight (css-anchor-position-1 §6.6)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: Runs = .{};
    const driver = try harness.openWindow(Page, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page_sheet ++
        \\.early, .beside, .inner { display: none }
    });
    for ([_]struct { f32, usize }{ .{ 44, 1 }, .{ 2, 0 }, .{ -2, 1 }, .{ -44, 1 } }) |step| {
        try driver.scroll(.{ .id = .named("list") }, .{ .y = step[0] });
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(step[1], records.len);
    }
    try testing.expectEqual(1, runs.page);
}

test "a box does not stand against an element of another view that has no box (css-anchor-position-1 §2.4)" {
    // The element, one around it in its view, and one around that view.
    inline for (.{ ".first", ".around", ".long > .slot" }) |hidden| {
        errdefer std.debug.print("with {s} hidden\n", .{hidden});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var runs: Runs = .{};
        const driver = try harness.openWindow(Page, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page_sheet ++
            ".early, .beside, .inner, .page:hover " ++ hidden ++ " { display: none }" });
        for (0..2) |_| {
            try expectAt(driver, "tip", .{ 75, 30 });
            try driver.act(&.{.{ .pointer_move = .{ .x = 350, .y = 250 } }});
            // With no anchor, `position-area` does nothing, and the box stays where
            // it stands in the flow, below the list.
            try expectAt(driver, "tip", .{ 0, 100 });
            try driver.act(&.{.pointer_leave});
        }
        try testing.expectEqual(Runs{ .page = 1, .button = 3 }, runs);
    }
}

/// A view of 200 by 100 inside a larger window, whose body opens a menu below
/// a button in a list that scrolls.
const Opened = struct {
    pub const Props = struct { runs: *Runs };

    pub fn render(_: *Opened, ui: *Ui, props: Props) !void {
        props.runs.button += 1;
        const around = ui.open(.{ .id = .named("around"), .classes = classes(&.{"opened"}) });
        defer ui.close(around);
        const list = ui.open(.{ .id = .named("list"), .classes = classes(&.{"scroller"}) });
        defer ui.close(list);
        const long = ui.open(.{ .classes = classes(&.{"long"}) });
        defer ui.close(long);
        const button = leaf(ui, "button", &.{"button"});
        ui.close(ui.open(.{
            .id = .named("menu"),
            .classes = classes(&.{"menu"}),
            .position = .{ .anchored = .{ .to = button, .side = .bottom, .alignment = .start, .gap = 4 } },
        }));
    }
};

const Around = struct {
    pub const Props = struct { runs: *Runs };

    pub fn render(_: *Around, ui: *Ui, props: Props) !void {
        props.runs.page += 1;
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        _ = ui.mount(Opened, .{ .runs = props.runs }, .{ .id = .named("opened"), .classes = classes(&.{"mounted"}) });
    }
};

/// The view stands at 100, 150, and its button at 130, 170, 40 by 20.
const opened_sheet =
    \\.page { display: block; width: 400px; height: 300px }
    \\.mounted { display: block; width: 200px; height: 100px; margin: 150px 0 0 100px }
    \\.opened { display: block; width: 100%; height: 100% }
    \\.scroller { display: block; width: 200px; height: 100px; overflow: scroll }
    \\.long { display: block; width: 900px; height: 700px; padding: 20px 0 0 30px }
    \\.button { display: block; width: 40px; height: 20px }
    \\.menu { display: block; width: 60px; height: 30px; background: red }
    \\
;

test "a sheet places what a body opens in the top layer against the element that this opens beside, in the window (css-anchor-position-1 §2.4.1)" {
    inline for (.{
        .{ "", .{ 130, 194 } },
        .{ "height: 110px", .{ 130, 56 } },
        .{ "position-area: top", .{ 120, 140 } },
        .{ "position-area: right; margin-left: 3px", .{ 173, 165 } },
        .{ "position-area: bottom span-right; height: 130px; position-try: flip-block", .{ 130, 40 } },
        .{ "position-anchor: auto; top: anchor(bottom); left: anchor(right); width: anchor-size(height)", .{ 170, 190 } },
        // The body says where, with the gap, and the sheet which way first.
        .{ "position-try-order: most-height", .{ 130, 136 } },
        .{ "position-visibility: no-overflow; margin-top: 2px; height: 110px", .{ 130, 54 } },
    }) |case| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var runs: Runs = .{};
        const driver = try harness.openWindow(Around, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = opened_sheet ++ ".menu { " ++ case[0] ++ " }" });
        errdefer std.debug.print("with {s}\n", .{case[0]});
        try expectAt(driver, "menu", case[1]);
        try testing.expectEqual(Runs{ .page = 1, .button = 1 }, runs);
    }
}

test "what a sheet places in the top layer follows its anchor through a scroll with no layout, flips where it no longer fits and hides with it (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: Runs = .{};
    const driver = try harness.openWindow(Around, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = opened_sheet ++
        \\.menu { position-area: top span-right; height: 160px; position-try: flip-block; min-height: 5px }
    });
    try expectAt(driver, "menu", .{ 130, 10 });
    try driver.scroll(.{ .id = .named("list") }, .{ .x = 5, .y = 8 });
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try expectAt(driver, "menu", .{ 125, 2 });
    // No side holds it now, and it stays.
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 8 });
    try expectAt(driver, "menu", .{ 125, -6 });
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 22 });
    try expectAt(driver, "menu", .{ 125, -28 });
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 5 });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(0, records.len);
    try testing.expectEqual(Runs{ .page = 1, .button = 1 }, runs);
}

test "what a sheet places in the top layer follows an anchor in a list that scrolls from its right side (css-anchor-position-1 §3.3 and css-overflow-3 §scroll-origin-position)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: Runs = .{};
    // At its start the list shows the button where the others have it.
    const driver = try harness.openWindow(Around, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = opened_sheet ++
        \\.scroller { writing-mode: vertical-rl }
        \\.long { padding-right: 130px }
        \\.menu { position-area: top span-right; height: 130px; position-try: flip-block }
    });
    try expectAt(driver, "menu", .{ 130, 40 });
    try driver.scroll(.{ .id = .named("list") }, .{ .x = -5, .y = 8 });
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try expectAt(driver, "menu", .{ 135, 32 });
    driver.window.invalidate();
    try driver.settle();
    try expectAt(driver, "menu", .{ 135, 32 });
}

test "a warm frame and a scroll of boxes that stand against another view and of a menu that a sheet places allocate nothing (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: Runs = .{};
    const drivers = .{
        try harness.openWindow(Page, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = page_sheet ++ ".beside { position-anchor: --second }" }),
        try harness.openWindow(Around, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = opened_sheet ++ ".menu { position-area: bottom; position-try: flip-block }" }),
    };
    inline for (drivers) |driver| {
        for (0..3) |i| {
            try driver.scroll(.{ .id = .named("list") }, .{ .y = 5 });
            if (i == 2) try testing.expectEqual(0, driver.lastFrame().allocations);
            driver.window.invalidate();
            try driver.settle();
            if (i == 2) try testing.expectEqual(0, driver.lastFrame().allocations);
        }
    }
}

test "what stands against another view, and what a sheet places in the top layer, is measured where it stands once a scroll is over (css-anchor-position-1 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: Runs = .{};
    const cases = .{
        .{ Page, "tip", page_sheet ++ ".late { position-area: bottom span-right; align-self: stretch; height: auto }", 35, 45, 2 },
        .{ Around, "menu", opened_sheet ++ ".menu { position-area: bottom span-right; align-self: stretch; height: auto }", 130, 190, 3 },
    };
    inline for (cases) |case| {
        _, const name, const rules, const x, const y, const layouts = case;
        runs = .{};
        const driver = try harness.openWindow(case[0], .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 }, .sheet = rules });
        const before = runs;
        const box: Harness.Target = .{ .id = .named(name) };
        try expectAt(driver, name, .{ x, y });
        try testing.expectEqual(300 - y, (try driver.find(box)).rect.h);
        for ([_]f32{ 6, 12 }) |by| {
            try driver.scroll(.{ .id = .named("list") }, .{ .x = 2, .y = 6 });
            try testing.expectEqual(0, driver.lastFrame().stats.layouts);
            try expectAt(driver, name, .{ x - by / 3, y - by });
            try testing.expectEqual(300 - y, (try driver.find(box)).rect.h);
        }
        try harness.advance(.fromMilliseconds(160));
        // A layout of the box's view lays out those around it too.
        try testing.expectEqual(layouts, driver.lastFrame().stats.layouts);
        try testing.expectEqual(1, driver.lastFrame().frames);
        try expectAt(driver, name, .{ x - 4, y - 12 });
        try testing.expectEqual(300 - y + 12, (try driver.find(box)).rect.h);
        driver.window.invalidate();
        try driver.settle();
        try expectAt(driver, name, .{ x - 4, y - 12 });
        try testing.expectEqual(300 - y + 12, (try driver.find(box)).rect.h);
        try testing.expectEqual(before.page + 1, runs.page);
        try harness.advance(.fromSeconds(1));
        try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    }
}
