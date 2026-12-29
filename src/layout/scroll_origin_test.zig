//! Where a scroll container starts, how far it goes from there and what keeps
//! its place, in a window that a sheet styles.

const std = @import("std");
const testing = std.testing;
const examples = @import("../css/cascade/examples.zig");
const geometry = @import("../geometry.zig");
const scroll_origin = @import("scroll_origin.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Harness = @import("../testing.zig").Harness;
const Size = geometry.Size;
const Point = geometry.Point;
const Rect = geometry.Rect;
const TestWindow = @import("../testing.zig").Window;
const classes = examples.classes;

/// A list of items, which its body may scroll.
const List = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        items: u32 = 6,
        class: []const Tape.Class = classes(&.{"list"}),
        /// Where the body scrolls to, or null for a body that leaves it.
        to: ?To = null,
        runs: u32 = 0,
    };

    const To = union(enum) { start, offset: Point };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const page = ui.open(.{ .id = .named("page"), .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const box = ui.open(.{ .id = .named("list"), .classes = state.class, .scroll = .both });
        defer ui.close(box);
        for (0..state.items) |i| ui.close(ui.open(.{ .id = .index(i), .classes = classes(&.{"item"}) }));
        if (state.to) |to| ui.scrollTo(box, if (to == .start) ui.scrollStart(box) else to.offset);
    }
};

const list: Harness.Target = .{ .id = .named("list") };

/// The six items make a line of 360 by 60, or a stack of 60 by 360.
fn sheetOf(gpa: std.mem.Allocator, css: []const u8) ![:0]u8 {
    return gpa.printSentinel(
        \\.page {{ display: flow-root; width: 300px; height: 300px }}
        \\.list {{ width: 100px; height: 100px; {s} }}
        \\.plain {{ display: block; width: 100px; height: 100px }}
        \\.item {{ flex: none; width: 60px; height: 60px; scroll-snap-align: start }}
    , .{css}, 0);
}

fn startOf(window: anytype) Point {
    const tape = &window.core.views.items(.tape)[0];
    return scroll_origin.startOf(tape, tape.clips.items[0].key);
}

/// Where item `i` shows, from the corner of the list.
fn shown(driver: *const Harness.Driver, i: usize) !Point {
    const around = examples.rect(&driver.window, .named("list"));
    const item = examples.rect(&driver.window, .index(i));
    const offset = try driver.scrollOffset(list);
    return .{ .x = item.x - around.x - offset.x, .y = item.y - around.y - offset.y };
}

test "a scroll container starts where its lines and items do, past which its content alignment reaches (css-overflow-3 §scroll-origin-position, css-align-3 §5.3)" {
    for ([_]struct { []const u8, Point, Size, Point }{
        // The offset of the start, the size of the content, and where the
        // first item then shows.
        .{ "display: flex; flex-direction: row", .{}, .{ .w = 360, .h = 100 }, .{} },
        .{ "display: flex; flex-direction: row-reverse", .{ .x = 260 }, .{ .w = 360, .h = 100 }, .{ .x = 40 } },
        .{ "display: flex; flex-direction: row; direction: rtl", .{ .x = 260 }, .{ .w = 360, .h = 100 }, .{ .x = 40 } },
        .{ "display: flex; direction: rtl; flex-direction: row-reverse", .{}, .{ .w = 360, .h = 100 }, .{} },
        .{ "display: flex; flex-direction: column-reverse", .{ .y = 260 }, .{ .w = 100, .h = 360 }, .{ .y = 40 } },
        .{ "display: flex; flex-flow: row wrap-reverse", .{ .y = 260 }, .{ .w = 100, .h = 360 }, .{ .y = 40 } },
        .{ "display: flex; flex-flow: row wrap-reverse balance", .{ .y = 260 }, .{ .w = 100, .h = 360 }, .{ .y = 40 } },
        .{ "display: flex; flex-direction: row; justify-content: center", .{ .x = 130 }, .{ .w = 360, .h = 100 }, .{ .x = -130 } },
        .{ "display: flex; flex-direction: row; justify-content: safe center", .{}, .{ .w = 360, .h = 100 }, .{} },
        .{ "display: flex; flex-direction: column; justify-content: flex-end", .{ .y = 260 }, .{ .w = 100, .h = 360 }, .{ .y = -260 } },
        .{ "display: flex; flex-direction: column-reverse; justify-content: flex-end", .{}, .{ .w = 100, .h = 360 }, .{ .y = 300 } },
        .{ "display: grid; grid: none / auto-flow 60px; direction: rtl; justify-content: start", .{ .x = 260 }, .{ .w = 360, .h = 100 }, .{ .x = 40 } },
        .{ "display: grid; grid-template-columns: 130px; place-content: center", .{ .x = 15, .y = 130 }, .{ .w = 130, .h = 360 }, .{ .x = -15, .y = -130 } },
        .{ "display: grid; grid: 500px / 130px", .{}, .{ .w = 130, .h = 800 }, .{} },
        .{ "display: block; align-content: end", .{ .y = 260 }, .{ .w = 100, .h = 360 }, .{ .y = -260 } },
        .{ "display: block; align-content: safe end", .{}, .{ .w = 100, .h = 360 }, .{} },
        .{ "display: block; direction: rtl; padding: 1px 2px 3px 80px; box-sizing: border-box", .{ .x = 42 }, .{ .w = 142, .h = 364 }, .{ .x = 38, .y = 1 } },
    }) |case| {
        const css, const start, const content, const first = case;
        errdefer std.debug.print("{s}\n", .{css});
        const sheet = try sheetOf(testing.allocator, css);
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{};
        const driver = try harness.openWindow(List, .{ .state = &state }, .{ .sheet = sheet });
        const tape = &driver.window.core.views.items(.tape)[0];
        try testing.expectEqual(start, startOf(&driver.window));
        try testing.expectEqual(start, try driver.scrollOffset(list));
        try testing.expectEqual(content, tape.clips.items[0].content);
        try testing.expectEqual(first, try shown(driver, 0));

        // A wheel goes to either end of it, and runs no body.
        try driver.scroll(list, .{ .x = -1000, .y = -1000 });
        try testing.expectEqual(Point{}, try driver.scrollOffset(list));
        try driver.scroll(list, .{ .x = 1000, .y = 1000 });
        try testing.expectEqual(tape.clips.items[0].limit(), try driver.scrollOffset(list));
        try testing.expectEqual(1, state.runs);
    }
}

test "a box out of flow larger than its container runs past it where that scrolls to (css-align-3 §4.4.1.2)" {
    for ([_]struct { []const u8, []const u8, Size, Point }{
        // The size of the content, and where the box shows from the start.
        .{ "display: block", "start", .{ .w = 200, .h = 200 }, .{ .x = 50, .y = 50 } },
        .{ "display: block", "center", .{ .w = 150, .h = 150 }, .{} },
        .{ "display: block", "end", .{ .w = 150, .h = 150 }, .{} },
        .{ "display: block; direction: rtl", "start", .{ .w = 200, .h = 200 }, .{ .x = -100, .y = 50 } },
        .{ "display: block; direction: rtl", "end", .{ .w = 150, .h = 150 }, .{ .x = -50 } },
        .{ "display: block; writing-mode: vertical-rl", "start", .{ .w = 200, .h = 200 }, .{ .x = -100, .y = 50 } },
        .{ "display: flex; flex-direction: column-reverse", "end", .{ .w = 150, .h = 200 }, .{ .y = -100 } },
        .{ "display: flex; flex-direction: column-reverse", "start", .{ .w = 200, .h = 150 }, .{ .x = 50, .y = -50 } },
    }) |case| {
        const css, const place, const content, const first = case;
        errdefer std.debug.print("{s} {s}\n", .{ css, place });
        const declared = try testing.allocator.print("position: relative; {s} }} .list .item {{ position: absolute; inset: 50px; width: 150px; height: 150px; place-self: {s}", .{ css, place });
        defer testing.allocator.free(declared);
        const sheet = try sheetOf(testing.allocator, declared);
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: List.State = .{ .items = 1 };
        const driver = try harness.openWindow(List, .{ .state = &state }, .{ .sheet = sheet });
        try testing.expectEqual(content, driver.window.core.views.items(.tape)[0].clips.items[0].content);
        try testing.expectEqual(first, try shown(driver, 0));
    }
}

test "a scroll container keeps its distance from its start as it grows, shrinks and changes its flow" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const sheet = try sheetOf(testing.allocator, "display: flex; flex-direction: column-reverse");
    defer testing.allocator.free(sheet);
    var state: List.State = .{};
    const driver = try harness.openWindow(List, .{ .state = &state }, .{ .sheet = sheet });
    for ([_]f32{ 0, 50 }) |away| {
        try driver.scroll(list, .{ .y = -away });
        for ([_]u32{ 9, 3, 6 }) |items| {
            state.items = items;
            driver.window.invalidate();
            try driver.settle();
            const over = (60 * @as(f32, @floatFromInt(items))) - 100;
            try testing.expectEqual(Point{ .y = over - away }, try driver.scrollOffset(list));
            try testing.expectEqual(Point{ .y = 40 + away }, try shown(driver, 0));
        }
    }
    // As far from the start of blocks, which is the top, and back.
    state.class = classes(&.{"plain"});
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Point{}, startOf(&driver.window));
    try testing.expectEqual(Point{}, try driver.scrollOffset(list));
}

/// Messages of 40 each, the newest first in a list that stacks them upward,
/// which a view of its own or an element around them may hold.
const Chat = struct {
    pub const Props = struct { state: *State };

    const State = struct {
        /// The number of the newest message and of the oldest.
        newest: u32 = 8,
        oldest: u32 = 1,
        /// A message that is taller than the others, and its height.
        tall: struct { u32, f32 } = .{ 0, 40 },
        around: enum { nothing, element, view } = .nothing,
        runs: u32 = 0,
    };

    pub fn render(_: *Chat, ui: *Ui, props: Props) !void {
        props.state.runs += 1;
        const page = ui.open(.{ .id = .named("page"), .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const box = ui.open(.{ .id = .named("list"), .classes = classes(&.{"list"}), .scroll = .vertical });
        defer ui.close(box);
        switch (props.state.around) {
            .nothing => declare(ui, props.state),
            .element => {
                const around = ui.open(.{ .id = .named("around"), .classes = classes(&.{"around"}) });
                defer ui.close(around);
                declare(ui, props.state);
            },
            .view => _ = ui.mount(Messages, .{ .state = props.state.* }, .{ .id = .named("around"), .classes = classes(&.{"slot"}) }),
        }
    }

    const Messages = struct {
        pub const Props = struct { state: State };

        pub fn render(_: *Messages, ui: *Ui, props: Messages.Props) !void {
            const around = ui.open(.{ .classes = classes(&.{"around"}) });
            defer ui.close(around);
            declare(ui, &props.state);
        }
    };

    fn declare(ui: *Ui, state: *const State) void {
        var number = state.newest;
        while (number >= state.oldest) : (number -= 1) {
            const height = if (number == state.tall[0]) state.tall[1] else 40;
            ui.close(ui.open(.{ .id = .index(number), .classes = classes(&.{"message"}), .height = .{ .fixed = height } }));
        }
    }
};

test "what shows in a list away from its start stays while messages come in, grow and go (css-scroll-anchoring-1)" {
    const sheet = try testing.allocator.printSentinel(
        \\.page {{ display: flow-root; width: 300px; height: 300px }}
        \\.list {{ display: flex; flex-direction: column-reverse; width: 100px; height: 100px }}
        \\.around {{ display: flex; flex-direction: column-reverse; flex: none }}
        \\.slot {{ display: block; flex: none; padding: 3px 0 }}
        \\.message {{ flex: none }}
    , .{}, 0);
    defer testing.allocator.free(sheet);
    for (std.enums.values(@FieldType(Chat.State, "around"))) |around| {
        errdefer std.debug.print("{t}\n", .{around});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var state: Chat.State = .{ .around = around };
        const driver = try harness.openWindow(Chat, .{ .state = &state }, .{ .sheet = sheet });

        // At its start the newest shows, whatever comes.
        const newest = try rowOf(driver, 8);
        state.newest = 9;
        try renderAgain(driver);
        try testing.expectEqual(newest, try rowOf(driver, 9));
        state.newest = 8;
        try renderAgain(driver);

        // The first that shows whole is the third newest.
        try driver.scroll(list, .{ .y = -70 });
        const read = try rowOf(driver, 6);
        for ([_]Chat.State{
            .{ .newest = 9 },
            .{ .newest = 12, .oldest = 3 },
            .{ .newest = 12, .tall = .{ 12, 90 } },
            .{ .newest = 12, .tall = .{ 2, 90 } },
            .{ .newest = 8 },
        }) |next| {
            state = next;
            state.around = around;
            try renderAgain(driver);
            try testing.expectEqual(read, try rowOf(driver, 6));
        }
        // One that goes leaves its place to the next that shows.
        const next = try rowOf(driver, 5);
        state.newest = 5;
        try renderAgain(driver);
        try testing.expect(try rowOf(driver, 5) >= next);
        try testing.expectEqual(startOf(&driver.window), try driver.scrollOffset(list));
    }
}

/// How far below the top of the list message `number` shows.
fn rowOf(driver: *const Harness.Driver, number: u32) !f32 {
    return (try driver.find(.{ .id = .index(number) })).rect.y - (try driver.find(list)).rect.y;
}

fn renderAgain(driver: *Harness.Driver) !void {
    driver.window.invalidate();
    try driver.settle();
}

test "the offset of a container whose start turns back to the left and the top starts there too" {
    const Turning = struct {
        pub const Props = struct { is_reversed: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const node = ui.open(.{ .id = .named("list"), .direction = .column, .reverse = props.is_reversed.*, .scroll = .vertical, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 } });
            defer ui.close(node);
            for (0..6) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 } }));
        }
    };
    var is_reversed = true;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Turning, .{ .is_reversed = &is_reversed }, .{});
    for ([_]f32{ 260, 0, 260 }) |start| {
        is_reversed = start != 0;
        driver.window.invalidate();
        try driver.settle();
        try testing.expectEqual(Point{ .y = start }, try driver.scrollOffset(list));
        try testing.expectEqual(Point{ .y = start }, startOf(&driver.window));
    }
}

test "a body scrolls a container to its start and to any other place" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const sheet = try sheetOf(testing.allocator, "display: flex; flex-direction: column-reverse");
    defer testing.allocator.free(sheet);
    var state: List.State = .{};
    const driver = try harness.openWindow(List, .{ .state = &state }, .{ .sheet = sheet });
    for ([_]List.To{ .{ .offset = .{ .y = 10 } }, .start, .{ .offset = .{} } }) |to| {
        state.to = to;
        driver.window.invalidate();
        try driver.settle();
        const wanted: Point = if (to == .start) .{ .y = 260 } else to.offset;
        try testing.expectEqual(wanted, try driver.scrollOffset(list));
    }
}

test "the bar of a container that starts at its bottom stands there, and a drag of its thumb scrolls up" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const sheet = try sheetOf(testing.allocator, "display: flex; flex-direction: column-reverse");
    defer testing.allocator.free(sheet);
    var state: List.State = .{};
    const driver = try harness.openWindow(List, .{ .state = &state }, .{ .sheet = sheet });
    const on_thumb: Point = .{ .x = 96, .y = 80 };
    try driver.moveTo(on_thumb);
    {
        const bars = try driver.window.renderer.bars(testing.allocator);
        defer testing.allocator.free(bars);
        try testing.expectEqual(Rect{ .x = 90, .y = 58, .w = 8, .h = 40 }, bars[bars.len - 1].record.rect);
    }
    // The thumb has 56 to move along, and the list 260.
    try driver.dragAt(list, on_thumb, .{ .y = -28 }, 2);
    try testing.expectEqual(Point{ .y = 130 }, try driver.scrollOffset(list));
    try driver.dragAt(list, .{ .x = 96, .y = 50 }, .{ .y = -200 }, 2);
    try testing.expectEqual(Point{}, try driver.scrollOffset(list));
    try testing.expectEqual(1, state.runs);
}

test "a warm frame of a container that starts elsewhere allocates nothing, and a scroll of it lays nothing out" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const sheet = try sheetOf(testing.allocator, "display: flex; flex-direction: column-reverse; justify-content: center");
    defer testing.allocator.free(sheet);
    var state: List.State = .{};
    var window: TestWindow = try .init(failing.allocator(), testing.io, List, .{ .state = &state }, .{ .sheet = sheet });
    defer window.deinit();
    for (0..4) |frame| {
        const before = failing;
        window.invalidate();
        try window.frame();
        if (frame > 1) try testing.expectEqual(before.allocations, failing.allocations);
    }
    const runs = state.runs;
    for (0..6) |frame| {
        const before = failing;
        try window.dispatch(.{ .scroll = .{ .position = .{ .x = 20, .y = 20 }, .delta = .{ .y = -11 } } });
        try window.frame();
        try testing.expectEqual(0, window.core.stats.layouts);
        // The first shows the bar.
        if (frame > 1) try testing.expectEqual(before.allocations, failing.allocations);
    }
    try testing.expectEqual(runs, state.runs);
}

/// A box out of flow in a box in a scroll container.
const Nested = struct {
    pub const Props = struct {};

    pub fn render(_: *Nested, ui: *Ui, _: Props) !void {
        const outer = ui.open(.{ .classes = classes(&.{"outer"}) });
        defer ui.close(outer);
        const inner = ui.open(.{ .classes = classes(&.{"inner"}) });
        defer ui.close(inner);
        ui.close(ui.open(.{ .classes = classes(&.{"out"}) }));
    }
};

test "a scroll container scrolls to a box out of flow as far as no box between the two cuts it (css-overflow-3 §scrollable)" {
    for ([_]struct { []const u8, []const u8, f32, ?f32 }{
        // How high the content of the outer and of the inner box is.
        .{ "", "position: relative", 1010, null },
        .{ "", "position: relative; overflow: auto", 100, 1010 },
        .{ "", "position: relative; overflow: auto; transform: translate(0px, 10px)", 110, 1010 },
        .{ "", "position: relative; overflow: clip", 100, null },
        .{ "", "position: relative; overflow: clip; overflow-clip-margin: 20px", 120, null },
        .{ "", "position: relative; overflow-x: clip", 1010, null },
        .{ "position: relative", "overflow: auto", 1010, 100 },
        .{ "position: relative", "overflow: clip", 1010, null },
    }) |case| {
        const outer, const inner, const around, const inside = case;
        errdefer std.debug.print("{s} | {s}\n", .{ outer, inner });
        const sheet = try testing.allocator.printSentinel(
            \\.outer {{ display: block; width: 100px; height: 100px; overflow: auto; {s} }}
            \\.inner {{ display: block; height: 100px; {s} }}
            \\.out {{ display: block; position: absolute; top: 1000px; width: 10px; height: 10px }}
        , .{ outer, inner }, 0);
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Nested, .{}, .{ .sheet = sheet });
        const clips = driver.window.core.views.items(.tape)[0].clips.items;
        try testing.expectEqual(around, clips[0].content.h);
        if (inside) |height| try testing.expectEqual(height, clips[1].content.h);
    }
}
