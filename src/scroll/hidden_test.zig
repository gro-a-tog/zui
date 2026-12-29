//! Tests of boxes of `overflow: hidden` that a program scrolls, through a
//! window of the testing backend.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scroll = @import("../scroll.zig");
const style = @import("../style.zig");
const Harness = @import("../testing.zig").Harness;
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Point = geometry.Point;

/// Six items of 60 by 60 in a box of 100 by 100, over a pad whose click
/// scrolls the box. A sheet reaches the box as `.box` and each item as `.item`.
const Boxed = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        /// Whether the body itself has the box clip, and not the sheet.
        clips: bool = false,
        click_to: ?Point = null,
        /// Where the body scrolls the box to while it renders.
        jump: ?Point = null,
        behavior: scroll.Behavior = .auto,
        class: Tape.Class = .named("hidden"),
        /// What the body read as it rendered.
        read: Point = .{},
        runs: u32 = 0,
    };

    pub fn render(_: *Boxed, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{ .id = .named("box"), .classes = &.{ .named("box"), state.class }, .clip = state.clips, .direction = .column, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 } });
        for (0..6) |i| ui.close(ui.open(.{ .id = .index(i), .classes = &.{.named("item")}, .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .focusable = true }));
        ui.close(box);
        const pad = ui.open(.{ .id = .named("pad"), .width = .fill, .height = .{ .fixed = 50 }, .clickable = true });
        defer ui.close(pad);
        if (ui.wasClicked(pad)) if (state.click_to) |to| ui.scrollToWith(box, to, .{ .behavior = state.behavior });
        if (ui.mode != .render) return;
        state.runs += 1;
        if (state.jump) |to| ui.scrollToWith(box, to, .{ .behavior = state.behavior });
        state.read = ui.scrollOffset(box);
    }
};

const boxed: Harness.Target = .{ .id = .named("box") };
const hidden_pad: Harness.Target = .{ .id = .named("pad") };

fn openBoxed(harness: *Harness, state: *Boxed.State, sheet: ?[:0]const u8) !*Harness.Driver {
    return harness.openWindow(Boxed, .{ .state = state }, .{ .size = .{ .w = 120, .h = 200 }, .sheet = sheet });
}

fn renderAgain(driver: *Harness.Driver) !void {
    driver.window.invalidate();
    try driver.settle();
}

fn clickTo(driver: *Harness.Driver, state: *Boxed.State, to: Point) !void {
    state.click_to = to;
    try driver.click(hidden_pad);
}

test "a program scrolls a box of overflow: hidden, which keeps its place, and no wheel and no key moves it (css-overflow-3 §3.1)" {
    for ([_]bool{ false, true }) |clips| {
        errdefer std.debug.print("clips {}\n", .{clips});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Boxed.State = .{ .clips = clips };
        const driver = try openBoxed(&harness, &state, if (clips) null else ".hidden { overflow: hidden }");
        try clickTo(driver, &state, .{ .y = 70 });
        try testing.expectEqual(Point{ .y = 70 }, try driver.scrollOffset(boxed));
        try testing.expectEqual(-10, (try driver.find(.{ .id = .index(1) })).rect.y);
        // The second lays nothing out.
        try clickTo(driver, &state, .{ .y = 90 });
        try testing.expectEqual(0, driver.lastFrame().stats.layouts);
        try testing.expectEqual(Point{ .y = 90 }, try driver.scrollOffset(boxed));

        try driver.scroll(boxed, .{ .y = 30 });
        try driver.key("page_down");
        try testing.expectEqual(Point{ .y = 90 }, try driver.scrollOffset(boxed));

        try renderAgain(driver);
        try testing.expectEqual(Point{ .y = 90 }, try driver.scrollOffset(boxed));
        if (clips) try testing.expectEqual(Point{ .y = 90 }, state.read);
        // As far as what it holds reaches.
        try clickTo(driver, &state, .{ .x = 50, .y = 1000 });
        try testing.expectEqual(Point{ .y = 260 }, try driver.scrollOffset(boxed));
        const bars = try driver.window.renderer.bars(testing.allocator);
        defer testing.allocator.free(bars);
        try testing.expectEqual(0, bars.len);
    }
}

test "a body scrolls a box of overflow: hidden while it renders" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Boxed.State = .{ .clips = true, .jump = .{ .y = 40 } };
    const driver = try openBoxed(&harness, &state, null);
    try testing.expectEqual(Point{ .y = 40 }, state.read);
    try testing.expectEqual(Point{ .y = 40 }, try driver.scrollOffset(boxed));
    state.jump = null;
    try renderAgain(driver);
    try testing.expectEqual(Point{ .y = 40 }, state.read);
    try testing.expectEqual(Point{ .y = 40 }, try driver.scrollOffset(boxed));
    state.jump = .{ .y = 80 };
    try renderAgain(driver);
    try testing.expectEqual(Point{ .y = 80 }, try driver.scrollOffset(boxed));
}

test "a program scrolls a box of overflow: hidden from where its content starts" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Boxed.State = .{};
    const driver = try openBoxed(&harness, &state, ".hidden { overflow: hidden; flex-direction: column-reverse }");
    // Until then the start is at zero.
    try testing.expectEqual(40, (try driver.find(.{ .id = .index(0) })).rect.y);
    try clickTo(driver, &state, .{ .y = -70 });
    try testing.expectEqual(Point{ .y = 190 }, try driver.scrollOffset(boxed));
    try testing.expectEqual(110, (try driver.find(.{ .id = .index(0) })).rect.y);
    try renderAgain(driver);
    try testing.expectEqual(Point{ .y = 190 }, try driver.scrollOffset(boxed));
    try clickTo(driver, &state, .{});
    try testing.expectEqual(Point{}, try driver.scrollOffset(boxed));
    try testing.expectEqual(0, (try driver.find(.{ .id = .index(5) })).rect.y);
}

test "a scroll of a box of overflow: hidden glides where it is asked to" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Boxed.State = .{ .behavior = .smooth };
    const driver = try openBoxed(&harness, &state, ".hidden { overflow: hidden }");
    try clickTo(driver, &state, .{ .y = 100 });
    try harness.advance(.fromMilliseconds(50));
    const offset = (try driver.scrollOffset(boxed)).y;
    try testing.expect(offset > 0 and offset < 100);
    while (driver.window.hasFrameTimers()) try harness.advance(.fromMilliseconds(16));
    try testing.expectEqual(Point{ .y = 100 }, try driver.scrollOffset(boxed));
}

test "a scroll container that turns to overflow: hidden stays where a person scrolled it, and one of overflow: clip scrolls for nobody" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Boxed.State = .{ .class = .named("auto") };
    const driver = try openBoxed(&harness, &state, ".hidden { overflow: hidden } .auto { overflow: auto } .clip { overflow: clip }");
    try driver.scroll(boxed, .{ .y = 80 });
    state.class = .named("hidden");
    try renderAgain(driver);
    try testing.expectEqual(Point{ .y = 80 }, try driver.scrollOffset(boxed));
    try driver.scroll(boxed, .{ .y = 80 });
    try testing.expectEqual(Point{ .y = 80 }, try driver.scrollOffset(boxed));

    state.class = .named("clip");
    try renderAgain(driver);
    try testing.expectEqual(Point{}, try driver.scrollOffset(boxed));
    try clickTo(driver, &state, .{ .y = 30 });
    try testing.expectEqual(Point{}, try driver.scrollOffset(boxed));
}

test "the focus brings its element into view in a box of overflow: hidden" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Boxed.State = .{};
    const driver = try openBoxed(&harness, &state, ".hidden { overflow: hidden }");
    try driver.focus(.{ .id = .index(0) });
    try testing.expectEqual(Point{}, try driver.scrollOffset(boxed));
    for (1..4) |i| {
        try driver.key("tab");
        try testing.expect(try driver.isFocused(.{ .id = .index(i) }));
    }
    try testing.expectEqual(Point{ .y = 140 }, try driver.scrollOffset(boxed));
}
