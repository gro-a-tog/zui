//! Tests of scrolls that move by themselves, through a window of the
//! testing backend: what a body and a person can see of them.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const scroll = @import("../scroll.zig");
const style = @import("../style.zig");
const Harness = @import("../testing.zig").Harness;
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Point = geometry.Point;

/// A hundred rows 30 high in a container 100 high at the top of a window
/// 120 wide, which scrolls them by 2900 at most, over a box that takes
/// presses. A sheet reaches the container as `.list` and each row as
/// `.row`.
const Rows = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        runs: u32 = 0,
        /// Where the body scrolls the list to while it renders, and how.
        jump: ?f32 = null,
        /// Where a click on the box under the list scrolls the list to.
        click_to: ?f32 = null,
        behavior: scroll.Behavior = .auto,
        /// Whether a row takes the keyboard's focus.
        is_focusable: bool = false,
    };

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.scroll(.{ .id = .named("list"), .classes = &.{.named("list")}, .width = .fill, .height = .{ .fixed = 100 } });
        if (state.jump) |y| ui.scrollToWith(list, .{ .y = y }, .{ .behavior = state.behavior });
        for (0..100) |i| ui.close(ui.open(.{ .id = .index(i), .classes = &.{.named("row")}, .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0x336699), .focusable = state.is_focusable }));
        ui.close(list);
        const button = ui.open(.{ .id = .named("pad"), .width = .fill, .height = .{ .fixed = 50 }, .background = .rgb(0x999999), .clickable = true });
        if (ui.wasClicked(button)) if (state.click_to) |y| ui.scrollToWith(list, .{ .y = y }, .{ .behavior = state.behavior });
        ui.close(button);
    }
};

const rows: Harness.Target = .{ .id = .named("list") };
const pad: Harness.Target = .{ .id = .named("pad") };
const over_list: Point = .{ .x = 60, .y = 50 };

/// Fingers scroll by `each` logical pixels every 10 ms, `count` times, from
/// `start` on the device's clock, and lift 5 ms after the last when
/// `lifts`.
fn pan(driver: *Harness.Driver, start: u32, each: Point, count: u32, lifts: bool) !void {
    for (0..count) |i| {
        try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = each, .source = .finger, .time = start + @as(u32, @intCast(i * 10)) } }});
    }
    if (lifts) try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .source = .finger, .has_ended = true, .time = start + (count * 10) - 5 } }});
}

/// Fingers scroll by `by` in one move at `time` on the device's clock, and
/// lift 300 ms later, long after they stopped.
fn drag(driver: *Harness.Driver, time: u32, by: Point) !void {
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = by, .source = .finger, .time = time } }});
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .source = .finger, .has_ended = true, .time = time + 300 } }});
}

/// A notch of a wheel that scrolls by `delta`.
fn notch(driver: *Harness.Driver, delta: Point) !void {
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = delta, .source = .wheel } }});
}

/// Moves the clock on in frames of `frame` milliseconds until the window
/// asks for no more, and returns how many it took.
fn rest(harness: *Harness, driver: *Harness.Driver, frame: i64) !u32 {
    var frames: u32 = 0;
    while (driver.window.hasFrameTimers()) : (frames += 1) {
        try testing.expect(frames < 10_000);
        try harness.advance(.fromMilliseconds(frame));
    }
    return frames;
}

test "fingers that lift while they move leave the list coasting, and it rests a quarter of their speed on" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    // 20 pixels each 10 ms is 2000 a second, which carries 500.
    try pan(driver, 1000, .{ .y = 20 }, 6, true);
    try testing.expectEqual(Point{ .y = 120 }, try driver.scrollOffset(rows));
    try testing.expect(driver.window.hasFrameTimers());
    const runs = state.runs;
    // By 100 ms it has gone 1 - e^(-0.4) of the way.
    try harness.advance(.fromMilliseconds(100));
    try testing.expectApproxEqAbs(120 + (500 * 0.32968), (try driver.scrollOffset(rows)).y, 0.01);
    const frame = driver.lastFrame();
    try testing.expectEqual(1, frame.frames);
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(0, frame.stats.event_passes);
    try testing.expectEqual(0, frame.stats.layouts);
    _ = try rest(&harness, driver, 16);
    try testing.expectApproxEqAbs(620, (try driver.scrollOffset(rows)).y, 0.01);
    try testing.expectEqual(runs, state.runs);
    try testing.expect(!scroll.isMoving(&driver.window.core));
    try harness.advance(.fromMilliseconds(16));
    try testing.expectEqual(0, driver.lastFrame().frames);
}

test "a flick rests at the same place at 60 and at 144 frames a second, and after a frame that came late" {
    var rested: [3]f32 = undefined;
    var midway: [3]f32 = undefined;
    for (0..3) |round| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Rows.State = .{};
        const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
        try pan(driver, 1000, .{ .y = 13 }, 8, true);
        // Half a second on, by frames of 16 ms and one of 4, by frames of
        // about 7 ms, and by one frame that comes 500 ms late.
        switch (round) {
            0 => {
                for (0..31) |_| try harness.advance(.fromMilliseconds(16));
                try harness.advance(.fromMilliseconds(4));
            },
            1 => {
                for (0..71) |_| try harness.advance(.fromMicroseconds(6944));
                try harness.advance(.fromMicroseconds(500_000 - (71 * 6944)));
            },
            else => try harness.advance(.fromMilliseconds(500)),
        }
        midway[round] = (try driver.scrollOffset(rows)).y;
        _ = try rest(&harness, driver, if (round == 1) 7 else 16);
        rested[round] = (try driver.scrollOffset(rows)).y;
    }
    try testing.expectApproxEqAbs(midway[0], midway[1], 0.001);
    try testing.expectApproxEqAbs(midway[0], midway[2], 0.001);
    try testing.expectEqual(rested[0], rested[1]);
    try testing.expectEqual(rested[0], rested[2]);
    // 1300 a second carries 325 from the 104 the fingers scrolled.
    try testing.expectApproxEqAbs(429, rested[0], 0.01);
}

test "a coasting frame allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    try pan(driver, 1000, .{ .y = 20 }, 6, true);
    _ = try rest(&harness, driver, 16);
    try pan(driver, 5000, .{ .y = -20 }, 6, true);
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    var frames: u32 = 0;
    while (driver.window.hasFrameTimers()) : (frames += 1) {
        try harness.advance(.fromMilliseconds(16));
        try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    }
    try testing.expect(frames > 50);
}

test "a press, a wheel, and fingers that touch again each stop a coast where it is" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });

    try pan(driver, 1000, .{ .y = 20 }, 6, true);
    try harness.advance(.fromMilliseconds(100));
    var at = (try driver.scrollOffset(rows)).y;
    try testing.expect(at > 250 and at < 620);
    try driver.press(pad);
    try testing.expect(!scroll.isMoving(&driver.window.core));
    try driver.release();
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(at, (try driver.scrollOffset(rows)).y);

    try pan(driver, 3000, .{ .y = 20 }, 6, true);
    try harness.advance(.fromMilliseconds(100));
    at = (try driver.scrollOffset(rows)).y;
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = .{ .y = 15 }, .source = .wheel } }});
    try testing.expect(!scroll.isMoving(&driver.window.core));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(at + 15, (try driver.scrollOffset(rows)).y);

    try pan(driver, 5000, .{ .y = 20 }, 6, true);
    try harness.advance(.fromMilliseconds(100));
    at = (try driver.scrollOffset(rows)).y;
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = .{ .y = -2 }, .source = .finger, .time = 5200 } }});
    try testing.expect(!scroll.isMoving(&driver.window.core));
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .source = .finger, .has_ended = true, .time = 5600 } }});
    try testing.expect(!scroll.isMoving(&driver.window.core));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(at - 2, (try driver.scrollOffset(rows)).y);
}

test "a wheel never coasts, and neither do fingers that rested before they lifted or that moved slowly" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    for (0..6) |i| try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = .{ .y = 20 }, .source = .wheel, .time = 1000 + @as(u32, @intCast(i * 10)) } }});
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .source = .wheel, .has_ended = true, .time = 1055 } }});
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(Point{ .y = 120 }, try driver.scrollOffset(rows));
    try pan(driver, 2000, .{ .y = 20 }, 6, false);
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .source = .finger, .has_ended = true, .time = 2250 } }});
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(Point{ .y = 240 }, try driver.scrollOffset(rows));
    try pan(driver, 3000, .{ .y = 0.3 }, 6, true);
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a coast that reaches the end of the content stops there" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    try pan(driver, 1000, .{ .y = 20 }, 6, true);
    _ = try rest(&harness, driver, 16);
    // Back up at 4000 a second, which would carry 1000 from 380.
    try pan(driver, 3000, .{ .y = -40 }, 6, true);
    try testing.expectEqual(Point{ .y = 380 }, try driver.scrollOffset(rows));
    const frames = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{}, try driver.scrollOffset(rows));
    // It ends when it arrives, long before the curve would.
    try testing.expect(frames < 40);
}

test "a window with no clock of the device reads its own for the speed of a flick" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    for (0..6) |_| {
        try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .delta = .{ .y = 10 }, .source = .finger } }});
        try harness.advance(.fromMilliseconds(10));
    }
    try driver.act(&.{.{ .scroll_from = .{ .position = over_list, .source = .finger, .has_ended = true } }});
    try testing.expect(driver.window.hasFrameTimers());
    _ = try rest(&harness, driver, 16);
    // 1000 a second carries 250 from 60.
    try testing.expectApproxEqAbs(310, (try driver.scrollOffset(rows)).y, 0.01);
}

test "a call that asks for it glides the list to its offset, running no body, and jumps for a person who asked for less motion" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{ .click_to = 1000, .behavior = .smooth };
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    try driver.click(pad);
    try testing.expectEqual(Point{}, try driver.scrollOffset(rows));
    try testing.expect(driver.window.hasFrameTimers());
    const runs = state.runs;
    try harness.advance(.fromMilliseconds(100));
    const early = (try driver.scrollOffset(rows)).y;
    try testing.expect(early > 100 and early < 900);
    const frame = driver.lastFrame();
    try testing.expectEqual(1, frame.frames);
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(0, frame.stats.layouts);
    // A thousand pixels take 150 ms times the root of ten.
    const frames = try rest(&harness, driver, 16);
    try testing.expect(frames >= 23 and frames <= 25);
    try testing.expectEqual(Point{ .y = 1000 }, try driver.scrollOffset(rows));
    try testing.expectEqual(runs, state.runs);
    try harness.advance(.fromMilliseconds(16));
    try testing.expectEqual(0, driver.lastFrame().frames);

    driver.window.core.setPreferences(.{ .is_motion_reduced = true });
    state.click_to = 0;
    try driver.click(pad);
    try testing.expectEqual(Point{}, try driver.scrollOffset(rows));
    try testing.expect(!scroll.isMoving(&driver.window.core));
}

test "a body that asks for a glide while it renders starts one, and keeps it while it asks for the same offset" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    state.jump = 600;
    state.behavior = .smooth;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Point{}, try driver.scrollOffset(rows));
    try harness.advance(.fromMilliseconds(100));
    const early = (try driver.scrollOffset(rows)).y;
    try testing.expect(early > 60 and early < 540);
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(early, (try driver.scrollOffset(rows)).y);
    try harness.advance(.fromMilliseconds(100));
    try testing.expect((try driver.scrollOffset(rows)).y > early);
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .y = 600 }, try driver.scrollOffset(rows));
    driver.window.invalidate();
    try driver.settle();
    try testing.expect(!driver.window.hasFrameTimers());
    state.jump = 900;
    state.behavior = .auto;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Point{ .y = 900 }, try driver.scrollOffset(rows));
    try testing.expect(!driver.window.hasFrameTimers());
}

test "scroll-behavior: smooth glides a scroll the program asks for, and a call that refuses jumps" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{ .click_to = 300 };
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".list { scroll-behavior: smooth }" });
    try driver.click(pad);
    try testing.expectEqual(Point{}, try driver.scrollOffset(rows));
    try harness.advance(.fromMilliseconds(100));
    const early = (try driver.scrollOffset(rows)).y;
    try testing.expect(early > 30 and early < 270);
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .y = 300 }, try driver.scrollOffset(rows));

    state.click_to = null;
    state.jump = 900;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Point{ .y = 300 }, try driver.scrollOffset(rows));
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .y = 900 }, try driver.scrollOffset(rows));

    state.jump = null;
    state.click_to = 0;
    state.behavior = .instant;
    try driver.click(pad);
    try testing.expectEqual(Point{}, try driver.scrollOffset(rows));
    try testing.expect(!driver.window.hasFrameTimers());

    try notch(driver, .{ .y = 15 });
    try testing.expectEqual(Point{ .y = 15 }, try driver.scrollOffset(rows));
    try testing.expect(!driver.window.hasFrameTimers());
}

/// Four scrolls of `step` at `at` that a platform sends between two frames.
fn scrollFour(driver: *Harness.Driver, at: Point, step: f32, source: input.Event.Scroll.Source) !void {
    const one: input.Event = .{ .scroll_from = .{ .position = at, .delta = .{ .y = step }, .source = source } };
    try driver.act(&.{ one, one, one, one });
}

test "each notch of a wheel between two frames moves the list where a row that it leaves asks for a layout" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".row:hover { padding-left: 4px }" });
    try driver.act(&.{.{ .pointer_move = over_list }});
    for ([_]input.Event.Scroll.Source{ .wheel, .finger }) |source| for ([_]f32{ 15, -15 }) |step| {
        const at = (try driver.scrollOffset(rows)).y;
        try scrollFour(driver, over_list, step, source);
        try testing.expectEqual(at + (4 * step), (try driver.scrollOffset(rows)).y);
    };
}

/// A bar over a list of fifty rows 30 high in a card, which a sheet reaches
/// as `.bar` and `.card`.
const Card = struct {
    pub const Props = struct {};

    pub fn render(_: *Card, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const card = ui.open(.{ .id = .named("card"), .classes = &.{.named("card")}, .width = .fill, .height = .{ .fixed = 150 } });
        defer ui.close(card);
        ui.close(ui.open(.{ .classes = &.{.named("bar")}, .width = .fill, .height = .{ .fixed = 20 } }));
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 } });
        for (0..50) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 } }));
        ui.close(list);
    }
};

test "a wheel scrolls the list under it where its hover gives an element before the list a cursor" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{}, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".card:hover .bar { cursor: pointer; padding-left: 4px }" });
    try scrollFour(driver, .{ .x = 60, .y = 60 }, 15, .wheel);
    try testing.expectEqual(60, (try driver.scrollOffset(rows)).y);
}

test "a wheel stops a glide where it is" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{ .click_to = 1000, .behavior = .smooth };
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    try driver.click(pad);
    try harness.advance(.fromMilliseconds(100));
    const at = (try driver.scrollOffset(rows)).y;
    try notch(driver, .{ .y = -15 });
    try testing.expect(!scroll.isMoving(&driver.window.core));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(at - 15, (try driver.scrollOffset(rows)).y);
}

test "a page key scrolls the list under the pointer by seven eighths of its height, stops a coast, and glides in a smooth list" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    try driver.moveTo(over_list);
    const runs = state.runs;
    try driver.key("page_down");
    try testing.expectEqual(Point{ .y = 87.5 }, try driver.scrollOffset(rows));
    try driver.key("page_down");
    try driver.key("page_up");
    try testing.expectEqual(Point{ .y = 87.5 }, try driver.scrollOffset(rows));
    try driver.key("page_up");
    try driver.key("page_up");
    try testing.expectEqual(Point{}, try driver.scrollOffset(rows));
    try testing.expectEqual(runs, state.runs);

    try pan(driver, 1000, .{ .y = 20 }, 6, true);
    try harness.advance(.fromMilliseconds(100));
    const at = (try driver.scrollOffset(rows)).y;
    try driver.key("page_down");
    try testing.expect(!scroll.isMoving(&driver.window.core));
    try testing.expectEqual(at + 87.5, (try driver.scrollOffset(rows)).y);

    var smooth: Rows.State = .{};
    const gliding = try harness.openWindow(Rows, .{ .state = &smooth }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".list { scroll-behavior: smooth }" });
    try gliding.moveTo(over_list);
    try gliding.key("page_down");
    try testing.expectEqual(Point{}, try gliding.scrollOffset(rows));
    try gliding.key("page_down");
    _ = try rest(&harness, gliding, 16);
    try testing.expectEqual(Point{ .y = 175 }, try gliding.scrollOffset(rows));
    try testing.expectEqual(1, smooth.runs);
}

test "the focus brings its element into view at once, and in a glide in a smooth list" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{ .is_focusable = true };
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    try driver.focus(.{ .id = .index(20) });
    // The row from 600 to 630 shows whole at the bottom of the 100.
    try testing.expectEqual(Point{ .y = 530 }, try driver.scrollOffset(rows));

    var smooth: Rows.State = .{ .is_focusable = true };
    const gliding = try harness.openWindow(Rows, .{ .state = &smooth }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".list { scroll-behavior: smooth }" });
    try gliding.focus(.{ .id = .index(20) });
    try testing.expectEqual(Point{}, try gliding.scrollOffset(rows));
    try testing.expect(gliding.window.hasFrameTimers());
    _ = try rest(&harness, gliding, 16);
    try testing.expectEqual(Point{ .y = 530 }, try gliding.scrollOffset(rows));
}

/// Ten cards side by side in a container 300 wide and 80 high that scrolls
/// them sideways, over a box that takes presses. A sheet reaches the
/// container as `.cards`, each card as `.card`, and the fifth as `.marked`
/// too.
const Cards = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        runs: u32 = 0,
        /// The width of each card.
        width: f32 = 200,
        jump: ?f32 = null,
        click_to: ?f32 = null,
        /// Whether a box hangs under the third card.
        has_label: bool = false,
    };

    pub fn render(_: *Cards, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const row = ui.scroll(.{ .id = .named("cards"), .classes = &.{.named("cards")}, .direction = .row, .width = .fill, .height = .{ .fixed = 80 } });
        if (state.jump) |x| ui.scrollTo(row, .{ .x = x });
        for (0..10) |i| {
            const classes: []const Tape.Class = if (i == 4) &.{ .named("card"), .named("marked") } else &.{.named("card")};
            const card = ui.open(.{ .id = .index(i), .classes = classes, .width = .{ .fixed = state.width }, .height = .fill, .background = .rgb(0x336699) });
            ui.close(card);
            if (i == 2 and state.has_label) ui.close(ui.open(.{ .id = .named("label"), .position = .{ .anchored = .{ .to = card } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 } }));
        }
        ui.close(row);
        const button = ui.open(.{ .id = .named("pad"), .width = .fill, .height = .{ .fixed = 40 }, .clickable = true });
        if (ui.wasClicked(button)) if (state.click_to) |x| ui.scrollTo(row, .{ .x = x });
        ui.close(button);
    }
};

const cards: Harness.Target = .{ .id = .named("cards") };
const snapping = ".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: start }";

fn openCards(harness: *Harness, state: *Cards.State, sheet: []const u8) !*Harness.Driver {
    return harness.openWindow(Cards, .{ .state = state }, .{ .size = .{ .w = 300, .h = 120 }, .sheet = sheet });
}

/// Where the cards rest under `sheet` after a flick that leaves them at 78
/// with a speed that carries them 325 on, to 403.
fn restAfterFlick(sheet: []const u8) !f32 {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Cards.State = .{};
    const driver = try openCards(&harness, &state, sheet);
    try pan(driver, 1000, .{ .x = 13 }, 6, true);
    try testing.expectEqual(Point{ .x = 78 }, try driver.scrollOffset(cards));
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(1, state.runs);
    return (try driver.scrollOffset(cards)).x;
}

test "a flick in a container that snaps rests on a card, and fingers that lift at rest leave it going to the nearest" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Cards.State = .{};
    const driver = try openCards(&harness, &state, snapping);
    try pan(driver, 1000, .{ .x = 13 }, 6, true);
    try testing.expectEqual(Point{ .x = 78 }, try driver.scrollOffset(cards));
    try harness.advance(.fromMilliseconds(100));
    const frame = driver.lastFrame();
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(0, frame.stats.layouts);
    _ = try rest(&harness, driver, 16);
    // The speed would carry it to 403, and the third card starts at 400.
    try testing.expectEqual(Point{ .x = 400 }, try driver.scrollOffset(cards));

    try drag(driver, 3000, .{ .x = -130 });
    try testing.expectEqual(Point{ .x = 270 }, try driver.scrollOffset(cards));
    try testing.expect(driver.window.hasFrameTimers());
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .x = 200 }, try driver.scrollOffset(cards));
    try testing.expectEqual(1, state.runs);
    try harness.advance(.fromMilliseconds(16));
    try testing.expectEqual(0, driver.lastFrame().frames);

    try pan(driver, 5000, .{ .x = 13 }, 6, true);
    while (driver.window.hasFrameTimers()) {
        try harness.advance(.fromMilliseconds(16));
        try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    }
    try testing.expectEqual(Point{ .x = 600 }, try driver.scrollOffset(cards));
}

test "a notch of a wheel moves a container that snaps one card on, and two notches two" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Cards.State = .{};
    const driver = try openCards(&harness, &state, snapping);
    try notch(driver, .{ .x = 15 });
    try testing.expectEqual(Point{ .x = 15 }, try driver.scrollOffset(cards));
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .x = 200 }, try driver.scrollOffset(cards));
    try notch(driver, .{ .x = -15 });
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{}, try driver.scrollOffset(cards));
    try notch(driver, .{ .x = 15 });
    try harness.advance(.fromMilliseconds(32));
    try notch(driver, .{ .x = 15 });
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .x = 400 }, try driver.scrollOffset(cards));
    try testing.expectEqual(1, state.runs);
}

test "scroll-snap-type names the axis, and by proximity a container snaps only near a position" {
    try testing.expectApproxEqAbs(403, try restAfterFlick(".cards { scroll-snap-type: y mandatory } .card { scroll-snap-align: start }"), 0.01);
    try testing.expectApproxEqAbs(403, try restAfterFlick(".cards { scroll-snap-type: none } .card { scroll-snap-align: start }"), 0.01);
    try testing.expectEqual(400, try restAfterFlick(".cards { scroll-snap-type: both mandatory } .card { scroll-snap-align: start }"));
    try testing.expectEqual(400, try restAfterFlick(".cards { scroll-snap-type: inline mandatory } .card { scroll-snap-align: start }"));
    try testing.expectApproxEqAbs(403, try restAfterFlick(".cards { scroll-snap-type: x mandatory }"), 0.01);

    // Cards 400 wide in a container 300 wide: by proximity, which a type
    // with no strictness is, a position holds within a third of the 300.
    for ([_][]const u8{
        ".cards { scroll-snap-type: x } .card { scroll-snap-align: start }",
        ".cards { scroll-snap-type: x proximity } .card { scroll-snap-align: start }",
    }) |sheet| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Cards.State = .{ .width = 400 };
        const driver = try openCards(&harness, &state, sheet);
        try drag(driver, 1000, .{ .x = 150 });
        try testing.expect(!driver.window.hasFrameTimers());
        try testing.expectEqual(Point{ .x = 150 }, try driver.scrollOffset(cards));
        try drag(driver, 3000, .{ .x = 180 });
        _ = try rest(&harness, driver, 16);
        try testing.expectEqual(Point{ .x = 400 }, try driver.scrollOffset(cards));
    }
}

test "scroll-snap-align, scroll-padding and scroll-margin each say where a card rests" {
    // A card's middle on the container's: 350 and 550 are the nearest.
    try testing.expectEqual(350, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: center }"));
    // A card's end on the container's: 300 and 500.
    try testing.expectEqual(500, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: end }"));
    try testing.expectEqual(500, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: start end }"));
    try testing.expectApproxEqAbs(403, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: start none }"), 0.01);
    try testing.expectEqual(380, try restAfterFlick(".cards { scroll-snap-type: x mandatory; scroll-padding-left: 20px } .card { scroll-snap-align: start }"));
    try testing.expectEqual(380, try restAfterFlick(".cards { scroll-snap-type: x mandatory; scroll-padding: 5px 0 0 20px } .card { scroll-snap-align: start }"));
    try testing.expectEqual(380, try restAfterFlick(".cards { scroll-snap-type: x mandatory; scroll-padding-inline: 20px 0 } .card { scroll-snap-align: start }"));
    try testing.expectEqual(370, try restAfterFlick(".cards { scroll-snap-type: x mandatory; scroll-padding-left: 10% } .card { scroll-snap-align: start }"));
    try testing.expectEqual(365, try restAfterFlick(".cards { scroll-snap-type: x mandatory; scroll-padding-left: calc(10% + 5px) } .card { scroll-snap-align: start }"));
    try testing.expectEqual(380, try restAfterFlick(".cards { scroll-snap-type: x mandatory; scroll-padding-left: min(10%, 20px) } .card { scroll-snap-align: start }"));
    // Ends rest 20 inside the right edge: at 320 and at 520.
    try testing.expectEqual(320, try restAfterFlick(".cards { scroll-snap-type: x mandatory; scroll-padding-right: 20px } .card { scroll-snap-align: end }"));
    try testing.expectEqual(390, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: start; scroll-margin-left: 10px }"));
    try testing.expectEqual(390, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: start; scroll-margin: 0 0 0 10px }"));
    try testing.expectEqual(390, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: start; scroll-margin-inline-start: 10px }"));
    try testing.expectEqual(310, try restAfterFlick(".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: end; scroll-margin-right: 10px }"));
}

test "scroll-snap-stop: always stops a flick at its card, which a flick else passes" {
    for ([_]struct { []const u8, f32 }{
        .{ snapping, 1200 },
        .{ snapping ++ " .marked { scroll-snap-stop: always }", 800 },
        .{ snapping ++ " .marked { scroll-snap-stop: normal }", 1200 },
    }) |case| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Cards.State = .{};
        const driver = try openCards(&harness, &state, case[0]);
        // 4000 a second carries 1000 from the 240 the fingers scrolled.
        try pan(driver, 1000, .{ .x = 40 }, 6, true);
        _ = try rest(&harness, driver, 16);
        try testing.expectEqual(Point{ .x = case[1] }, try driver.scrollOffset(cards));
    }
}

test "a container that snaps keeps to its card when a layout moves the card, and a scroll the program asks for rests on one" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Cards.State = .{ .click_to = 450 };
    const driver = try openCards(&harness, &state, snapping);
    try driver.click(.{ .id = .named("pad") });
    try testing.expectEqual(Point{ .x = 400 }, try driver.scrollOffset(cards));
    try testing.expect(!driver.window.hasFrameTimers());
    // The third card now starts at 500.
    state.width = 250;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Point{ .x = 500 }, try driver.scrollOffset(cards));
    try testing.expect(!driver.window.hasFrameTimers());
    state.jump = 790;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Point{ .x = 750 }, try driver.scrollOffset(cards));
}

test "what hangs on a card goes with it where a layout moves the card and the container keeps to it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Cards.State = .{ .click_to = 450, .has_label = true };
    const driver = try openCards(&harness, &state, snapping);
    try driver.click(.{ .id = .named("pad") });
    const label: Harness.Target = .{ .id = .named("label") };
    const before = (try driver.find(label)).rect;
    // The third card moves from 400 to 500, and so does what shows.
    state.width = 250;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Point{ .x = 500 }, try driver.scrollOffset(cards));
    try testing.expectEqual(before, (try driver.find(label)).rect);
}

test "a list that scrolls up and down snaps to its rows" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const driver = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".list { scroll-snap-type: y mandatory; scroll-padding-top: 10px } .row { scroll-snap-align: start }" });
    // 620 is where the speed carries it, and a row starts 10 under 620.
    try pan(driver, 1000, .{ .y = 20 }, 6, true);
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .y = 620 }, try driver.scrollOffset(rows));
    try notch(driver, .{ .y = 15 });
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .y = 650 }, try driver.scrollOffset(rows));
    try testing.expectEqual(1, state.runs);
}

test "a container that must snap rests on a position from its first frame" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Cards.State = .{};
    // A margin below zero starts each card's area 10 inside the card.
    const driver = try openCards(&harness, &state, ".cards { scroll-snap-type: x mandatory } .card { scroll-snap-align: start; scroll-margin-left: -10px }");
    try testing.expectEqual(Point{ .x = 10 }, try driver.scrollOffset(cards));
    try testing.expect(!driver.window.hasFrameTimers());
}

/// A container 200 high that scrolls a container 100 high, which scrolls
/// ten rows of 30, and twenty more rows under it. A sheet reaches them as
/// `.outer` and `.inner`.
const Nested = struct {
    pub const Props = struct {};

    pub fn render(_: *Nested, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const around = ui.scroll(.{ .id = .named("outer"), .classes = &.{.named("outer")}, .width = .fill, .height = .{ .fixed = 200 } });
        defer ui.close(around);
        {
            const inside = ui.scroll(.{ .id = .named("inner"), .classes = &.{.named("inner")}, .width = .fill, .height = .{ .fixed = 100 } });
            defer ui.close(inside);
            for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 } }));
        }
        for (10..30) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 } }));
    }
};

const outer: Harness.Target = .{ .id = .named("outer") };
const inner: Harness.Target = .{ .id = .named("inner") };

test "a container of overflow: hidden snaps, and no wheel and no key moves it (css-overflow-3 §3.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Nested, .{}, .{
        .size = .{ .w = 300, .h = 300 },
        .sheet = ".outer { overflow: hidden !important; scroll-snap-type: y mandatory } .outer > * { scroll-snap-align: start } .inner { scroll-margin-top: -10px; overflow: hidden !important }",
    });
    try testing.expectEqual(Point{ .y = 10 }, try driver.scrollOffset(outer));
    try driver.act(&.{.{ .scroll_from = .{ .position = .{ .x = 150, .y = 150 }, .delta = .{ .y = 40 }, .source = .wheel } }});
    try driver.act(&.{.{ .scroll = .{ .position = .{ .x = 150, .y = 150 }, .delta = .{ .y = 40 } } }});
    try driver.key("page_down");
    _ = try rest(&harness, driver, 16);
    try testing.expectEqual(Point{ .y = 10 }, try driver.scrollOffset(outer));
}

test "overscroll-behavior keeps a scroll that reached a container's end from the container around it" {
    for ([_]struct { []const u8, bool }{
        .{ "", true },
        .{ ".inner { overscroll-behavior: contain }", false },
        .{ ".inner { overscroll-behavior: none }", false },
        .{ ".inner { overscroll-behavior-y: contain }", false },
        .{ ".inner { overscroll-behavior-block: none }", false },
        .{ ".inner { overscroll-behavior: auto contain }", false },
        .{ ".inner { overscroll-behavior-x: contain }", true },
        .{ ".inner { overscroll-behavior: contain auto }", true },
        .{ ".inner { overscroll-behavior: contain; overscroll-behavior: chain }", true },
        .{ ".outer { overscroll-behavior: contain }", true },
    }) |case| {
        const chains = case[1];
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Nested, .{}, .{ .size = .{ .w = 120, .h = 300 }, .sheet = case[0] });
        // The inner container has 200 to scroll, and takes a scroll whole
        // while it can move.
        try notch(driver, .{ .y = 250 });
        try testing.expectEqual(Point{ .y = 200 }, try driver.scrollOffset(inner));
        try testing.expectEqual(Point{}, try driver.scrollOffset(outer));
        try notch(driver, .{ .y = 30 });
        try testing.expectEqual(Point{ .y = if (chains) 30 else 0 }, try driver.scrollOffset(outer));
        // Fingers are kept as a wheel is, and their flick too: it carries
        // the outer container to its end at 500, or nothing anywhere.
        try pan(driver, 1000, .{ .y = 20 }, 6, true);
        try testing.expectEqual(chains, driver.window.hasFrameTimers());
        _ = try rest(&harness, driver, 16);
        try testing.expectEqual(Point{ .y = 200 }, try driver.scrollOffset(inner));
        try testing.expectEqual(Point{ .y = if (chains) 500 else 0 }, try driver.scrollOffset(outer));
        if (!chains) {
            try notch(driver, .{ .y = -30 });
            try testing.expectEqual(Point{ .y = 170 }, try driver.scrollOffset(inner));
        }
    }
}

test "a scroll that names no source stops a coast, takes a container that snaps a card on, and stays in a container that keeps it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Rows.State = .{};
    const coasting = try harness.openWindow(Rows, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
    try pan(coasting, 1000, .{ .y = 20 }, 6, true);
    try harness.advance(.fromMilliseconds(100));
    try coasting.scroll(rows, .{ .y = 15 });
    const stopped = try coasting.scrollOffset(rows);
    try testing.expectApproxEqAbs(120 + (500 * 0.32968) + 15, stopped.y, 0.01);
    try harness.advance(.fromMilliseconds(16));
    try testing.expect(!coasting.window.hasFrameTimers());
    try testing.expectEqual(stopped, try coasting.scrollOffset(rows));
    try testing.expectEqual(1, state.runs);

    var card_state: Cards.State = .{};
    const snapped = try openCards(&harness, &card_state, snapping);
    try snapped.scroll(cards, .{ .x = 15 });
    try testing.expectEqual(Point{ .x = 15 }, try snapped.scrollOffset(cards));
    try harness.advance(.fromMilliseconds(16));
    try testing.expect(snapped.window.hasFrameTimers());
    _ = try rest(&harness, snapped, 16);
    try testing.expectEqual(Point{ .x = 200 }, try snapped.scrollOffset(cards));
    try snapped.scroll(cards, .{ .x = -15 });
    try harness.advance(.fromMilliseconds(16));
    _ = try rest(&harness, snapped, 16);
    try testing.expectEqual(Point{}, try snapped.scrollOffset(cards));
    try testing.expectEqual(1, card_state.runs);
    try harness.advance(.fromMilliseconds(16));
    try testing.expectEqual(0, snapped.lastFrame().frames);

    for ([_]struct { []const u8, f32 }{ .{ "", 30 }, .{ ".inner { overscroll-behavior: contain }", 0 } }) |case| {
        const nested = try harness.openWindow(Nested, .{}, .{ .size = .{ .w = 120, .h = 300 }, .sheet = case[0] });
        try nested.scroll(inner, .{ .y = 250 });
        try testing.expectEqual(Point{ .y = 200 }, try nested.scrollOffset(inner));
        try nested.scroll(inner, .{ .y = 30 });
        try testing.expectEqual(Point{ .y = case[1] }, try nested.scrollOffset(outer));
    }
}

/// A bar over a virtual list of a hundred rows 30 high in a container 100
/// high: rows of one height, or rows that the list measures. A sheet
/// reaches the list as `.list` and each row as `.row`.
const Listed = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        runs: u32 = 0,
        is_measured: bool = false,
        /// The row that a click on the bar brings into view, and how.
        reveal: usize = 0,
        behavior: scroll.Behavior = .auto,
    };

    pub fn render(_: *Listed, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const button = ui.open(.{ .id = .named("bar"), .width = .fill, .height = .{ .fixed = 20 }, .clickable = true });
        const is_clicked = ui.wasClicked(button);
        ui.close(button);
        const box: style.Box = .{ .width = .fill, .height = .{ .fixed = 100 }, .classes = &.{.named("list")} };
        const list = if (state.is_measured)
            ui.measuredList(.named("list"), .{ .count = 100, .estimate = 30, .box = box })
        else
            ui.scrollList(.named("list"), .{ .count = 100, .row_height = 30, .box = box });
        defer ui.close(list.node);
        if (is_clicked) ui.scrollToRowWith(list, state.reveal, .{ .behavior = state.behavior });
        for (list.first..list.end) |i| ui.close(ui.open(.{ .id = .index(i), .classes = &.{.named("row")}, .width = .fill, .height = .{ .fixed = 30 } }));
    }
};

const bar: Harness.Target = .{ .id = .named("bar") };

test "a virtual list coasts after a flick, glides to a row, and snaps to its rows" {
    for ([_]bool{ false, true }) |is_measured| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Listed.State = .{ .is_measured = is_measured, .reveal = 50, .behavior = .smooth };
        const driver = try harness.openWindow(Listed, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 } });
        try pan(driver, 1000, .{ .y = 20 }, 6, true);
        try testing.expectEqual(Point{ .y = 120 }, try driver.scrollOffset(rows));
        try harness.advance(.fromMilliseconds(100));
        try testing.expectApproxEqAbs(120 + (500 * 0.32968), (try driver.scrollOffset(rows)).y, 0.01);
        _ = try rest(&harness, driver, 16);
        try testing.expectApproxEqAbs(620, (try driver.scrollOffset(rows)).y, 0.01);

        // Row 50 ends at 1530, which shows at the bottom of the 100.
        try driver.click(bar);
        try testing.expect(driver.window.hasFrameTimers());
        try testing.expect((try driver.scrollOffset(rows)).y < 1430);
        try harness.advance(.fromMilliseconds(64));
        const early = (try driver.scrollOffset(rows)).y;
        try testing.expect(early > 620 and early < 1430);
        _ = try rest(&harness, driver, 16);
        try testing.expectApproxEqAbs(1430, (try driver.scrollOffset(rows)).y, 0.01);
        _ = try driver.find(.{ .id = .index(50) });

        state.reveal = 5;
        state.behavior = .instant;
        try driver.click(bar);
        try testing.expect(!driver.window.hasFrameTimers());
        try testing.expectApproxEqAbs(150, (try driver.scrollOffset(rows)).y, 0.01);

        var snapped: Listed.State = .{ .is_measured = is_measured };
        const stepping = try harness.openWindow(Listed, .{ .state = &snapped }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".list { scroll-snap-type: y mandatory; scroll-behavior: smooth } .row { scroll-snap-align: start }" });
        // The speed carries it to 620, and a row starts at 630.
        try pan(stepping, 5000, .{ .y = 20 }, 6, true);
        _ = try rest(&harness, stepping, 16);
        try testing.expectApproxEqAbs(630, (try stepping.scrollOffset(rows)).y, 0.01);
        snapped.reveal = 60;
        try stepping.click(bar);
        try testing.expect(stepping.window.hasFrameTimers());
        _ = try rest(&harness, stepping, 16);
        try testing.expectApproxEqAbs(1740, (try stepping.scrollOffset(rows)).y, 0.01);
    }
}

test "the rows of a virtual list stand from its top though its sheet aligns them to its end" {
    for ([_]bool{ false, true }) |is_measured| {
        errdefer std.debug.print("measured {}\n", .{is_measured});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Listed.State = .{ .is_measured = is_measured };
        const driver = try harness.openWindow(Listed, .{ .state = &state }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = ".list { justify-content: flex-end }" });
        // Under a bar 20 high.
        for ([_]f32{ 0, 45, 1000, 1e6, -15 }, [_]f32{ 0, 45, 1045, 2900, 2885 }, [_]usize{ 0, 1, 34, 97, 96 }) |by, offset, row| {
            try driver.scroll(rows, .{ .y = by });
            try testing.expectEqual(Point{ .y = offset }, try driver.scrollOffset(rows));
            const top = @as(f32, @floatFromInt(row)) * 30;
            try testing.expectEqual(20 + top - offset, (try driver.find(.{ .id = .index(row) })).rect.y);
        }
    }
}
