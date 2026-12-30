//! Every way to scroll, in containers that start at their bottom or at their
//! right: what a person and a body see of each.

const std = @import("std");
const testing = std.testing;
const examples = @import("../css/cascade/examples.zig");
const geometry = @import("../geometry.zig");
const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");
const Point = geometry.Point;
const classes = examples.classes;

/// Ten items of 60 by 60 in a list of 100 by 100, which a sheet turns.
const List = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        runs: u32 = 0,
        clicked: ?usize = null,
        dragged: ?usize = null,
        is_draggable: bool = false,
    };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const list = ui.open(.{ .id = .named("list"), .classes = classes(&.{"list"}), .scroll = .both });
        defer ui.close(list);
        for (0..10) |i| {
            const item = ui.open(.{ .id = .index(i), .classes = classes(&.{"item"}), .clickable = true, .focusable = true, .draggable = state.is_draggable });
            defer ui.close(item);
            if (ui.wasClicked(item)) state.clicked = i;
            if (ui.dragged(item)) |_| state.dragged = i;
        }
    }
};

const target: Harness.Target = .{ .id = .named("list") };
const over_list: Point = .{ .x = 50, .y = 50 };

/// A flow whose content ends where it starts, and the way that leads from
/// there, for which the list goes 500 at most. `--edge` is the side of an
/// item that is toward the start.
const Side = struct {
    css: []const u8,
    away: Point,

    const all = [_]Side{
        .{ .css = "flex-direction: column-reverse; --edge: end", .away = .{ .y = -1 } },
        .{ .css = "flex-direction: row-reverse; --edge: end", .away = .{ .x = -1 } },
        .{ .css = "flex-direction: row; direction: rtl; --edge: start", .away = .{ .x = -1 } },
        .{ .css = "flex-flow: row wrap-reverse; --edge: end", .away = .{ .y = -1 } },
    };

    fn open(side: Side, harness: *Harness, state: *List.State, comptime more: []const u8) !*Harness.Driver {
        const sheet = try testing.allocator.printSentinel(
            \\.page {{ display: flow-root; width: 300px; height: 300px }}
            \\.list {{ display: flex; width: 100px; height: 100px; {s} }}
            \\.item {{ flex: none; width: 60px; height: 60px }}
            \\{s}
        , .{ side.css, more }, 0);
        defer testing.allocator.free(sheet);
        return harness.openWindow(List, .{ .state = state }, .{ .sheet = sheet });
    }

    fn by(side: Side, length: f32) Point {
        return .{ .x = side.away.x * length, .y = side.away.y * length };
    }

    /// How far the list stands from its start.
    fn distance(side: Side, driver: *const Harness.Driver) !f32 {
        const offset = try driver.scrollOffset(target);
        return 500 - (if (side.away.x != 0) offset.x else offset.y);
    }
};

fn rest(harness: *Harness, driver: *Harness.Driver) !void {
    var frames: u32 = 0;
    while (driver.window.hasFrameTimers()) : (frames += 1) {
        try testing.expect(frames < 1000);
        try harness.advance(.fromMilliseconds(16));
    }
}

/// Fingers scroll by `each` every 10 ms, six times from `start` on the
/// device's clock, and lift while they move.
fn flick(driver: *Harness.Driver, start: u32, each: Point) !void {
    for (0..6) |i| try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = each, .source = .finger, .time = start + @as(u32, @intCast(i * 10)) } }});
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .source = .finger, .has_ended = true, .time = start + 55 } }});
}

test "a flick coasts away from the start and stops at it" {
    for (Side.all) |side| {
        errdefer std.debug.print("{s}\n", .{side.css});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{};
        const driver = try side.open(&harness, &state, "");
        // 10 pixels each 10 ms is 1000 a second, which carries 250.
        try flick(driver, 1000, side.by(10));
        try testing.expectEqual(60, try side.distance(driver));
        try rest(&harness, driver);
        try testing.expectApproxEqAbs(310, try side.distance(driver), 0.01);
        try flick(driver, 9000, side.by(-20));
        try rest(&harness, driver);
        try testing.expectEqual(0, try side.distance(driver));
        try testing.expectEqual(1, state.runs);
    }
}

test "the page keys go up and down, whichever is the start" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: List.State = .{};
    const side = Side.all[0];
    const driver = try side.open(&harness, &state, "");
    try driver.moveTo(over_list);
    try driver.key("page_down");
    try testing.expectEqual(0, try side.distance(driver));
    try driver.key("page_up");
    try testing.expectEqual(87.5, try side.distance(driver));
    try driver.key("page_up");
    try driver.key("page_down");
    try testing.expectEqual(87.5, try side.distance(driver));
    try testing.expectEqual(1, state.runs);
}

test "a list snaps from its start, one item for each notch of a wheel" {
    for (Side.all) |side| {
        errdefer std.debug.print("{s}\n", .{side.css});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{};
        const driver = try side.open(&harness, &state, ".list { scroll-snap-type: both mandatory } .item { scroll-snap-align: var(--edge) }");
        try testing.expectEqual(0, try side.distance(driver));
        for (1..4) |i| {
            try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = side.by(15), .source = .wheel } }});
            try rest(&harness, driver);
            try testing.expectEqual(60 * @as(f32, @floatFromInt(i)), try side.distance(driver));
        }
        try testing.expectEqual(1, state.runs);
    }
}

test "the focus brings its item into view" {
    for (Side.all) |side| {
        errdefer std.debug.print("{s}\n", .{side.css});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{};
        const driver = try side.open(&harness, &state, "");
        for ([_]usize{ 0, 1, 5, 9, 8, 0 }, [_]f32{ 0, 20, 260, 500, 480, 0 }) |i, wanted| {
            try driver.focus(.{ .id = .index(i) });
            try testing.expectEqual(wanted, try side.distance(driver));
        }
    }
}

test "a sticky item stays by the edge of the start as the list scrolls away" {
    for (Side.all) |side| {
        errdefer std.debug.print("{s}\n", .{side.css});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{};
        const driver = try side.open(&harness, &state, ".item:first-child { position: sticky; inset: 5px; background: #7c3aed }");
        for (0..3) |_| {
            const records = try driver.records(testing.allocator);
            defer testing.allocator.free(records);
            const stuck = for (records) |record| {
                if (std.meta.eql(record.color, geometry.Color.rgb(0x7c3aed))) break record.rect;
            } else return error.TestUnexpectedResult;
            // Five from the edge of the start, and five from the other side.
            const at: Point = if (side.away.x != 0) .{ .x = 35, .y = 5 } else .{ .x = 5, .y = 35 };
            try testing.expectEqual(geometry.Rect{ .x = at.x, .y = at.y, .w = 60, .h = 60 }, stuck);
            try driver.scroll(target, side.by(200));
        }
    }
}

test "a click reaches the item that a scroll brought under the pointer" {
    for (Side.all) |side| {
        errdefer std.debug.print("{s}\n", .{side.css});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{};
        const driver = try side.open(&harness, &state, "");
        for ([_]f32{ 0, 120, 120 }, [_]usize{ 0, 2, 4 }) |further, i| {
            try driver.scroll(target, side.by(further));
            // Ten from the edge at which the list starts.
            const at: Point = if (side.away.x != 0) .{ .x = 90, .y = 30 } else .{ .x = 30, .y = 90 };
            try driver.moveTo(at);
            try driver.act(&.{
                .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
                .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
            });
            try testing.expectEqual(i, state.clicked.?);
        }
    }
}

test "a drag at the far edge scrolls the list away from its start, and one at the start leaves it" {
    for (Side.all) |side| {
        errdefer std.debug.print("{s}\n", .{side.css});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{ .is_draggable = true };
        const driver = try side.open(&harness, &state, "");
        const from: Point = if (side.away.x != 0) .{ .x = 60, .y = 30 } else .{ .x = 30, .y = 60 };
        try driver.act(&.{
            .{ .pointer_move = from },
            .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        });
        // Past the edge of the start by 20, where nothing is left to scroll.
        try driver.moveTo(if (side.away.x != 0) .{ .x = 120, .y = 30 } else .{ .x = 30, .y = 120 });
        try harness.advance(.fromMilliseconds(16));
        try harness.advance(.fromMilliseconds(100));
        try testing.expectEqual(0, try side.distance(driver));
        // 24 of the zone and 16 past the edge make 800 a second.
        try driver.moveTo(if (side.away.x != 0) .{ .x = -16, .y = 30 } else .{ .x = 30, .y = -16 });
        try harness.advance(.fromMilliseconds(16));
        try harness.advance(.fromMilliseconds(100));
        try testing.expectApproxEqAbs(80, try side.distance(driver), 0.01);
        try testing.expectEqual(0, state.dragged.?);
        try driver.release();
    }
}

test "what a list at its start does not take goes to the container around it" {
    const Nested = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.scroll(.{ .id = .named("outer"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 200 } });
            defer ui.close(outer);
            {
                const list = ui.open(.{ .id = .named("list"), .direction = .column, .reverse = true, .scroll = .vertical, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 } });
                defer ui.close(list);
                for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 } }));
            }
            ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 600 } }));
        }
    };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Nested, .{}, .{});
    const outer: Harness.Target = .{ .id = .named("outer") };
    try driver.scroll(target, .{ .y = 30 });
    try testing.expectEqual(Point{ .y = 500 }, try driver.scrollOffset(target));
    try testing.expectEqual(Point{ .y = 30 }, try driver.scrollOffset(outer));
    try driver.scroll(target, .{ .y = -30 });
    try testing.expectEqual(Point{ .y = 470 }, try driver.scrollOffset(target));
    try testing.expectEqual(Point{ .y = 30 }, try driver.scrollOffset(outer));
}

test "a list that starts at its bottom keeps its place as a view in it grows that positions nothing any more" {
    const Grown = struct {
        pub const Props = struct { held: *const Held };

        const Held = struct { len: usize = 4, is_positioned: bool = true };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const list = ui.open(.{ .id = .named("list"), .direction = .column, .reverse = true, .scroll = .vertical, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 } });
            defer ui.close(list);
            _ = ui.mount(Inside, props.held.*, .{});
        }

        const Inside = struct {
            pub const Props = Held;

            pub fn render(_: *Inside, ui: *Ui, held: Held) !void {
                const column = ui.open(.{ .direction = .column });
                defer ui.close(column);
                for (0..held.len) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .position = if (held.is_positioned) .relative else .static }));
            }
        };
    };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var held: Grown.Held = .{};
    const driver = try harness.openWindow(Grown, .{ .held = &held }, .{});
    try testing.expectEqual(Point{ .y = 140 }, try driver.scrollOffset(target));
    for ([_]Grown.Held{ .{ .is_positioned = false }, .{ .len = 5, .is_positioned = false }, .{ .len = 9, .is_positioned = false } }) |next| {
        held = next;
        driver.window.invalidate();
        try driver.settle();
        try testing.expectEqual(Point{ .y = @as(f32, @floatFromInt(next.len)) * 60 - 100 }, try driver.scrollOffset(target));
    }
}
