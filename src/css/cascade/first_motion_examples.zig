//! Tests of the first transition of a value, which a rule brings with the value
//! that it moves (css-transitions-1 §starting).

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const animation = @import("../../animation.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const tree = @import("../tree.zig");
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const stepTo = @import("font_size_examples.zig").stepTo;

/// Why the body that declares the box runs again.
const Cause = enum {
    /// The program asks the window for it.
    invalidate,
    /// The body around gives it other props.
    props,
    /// A timer of its own is due.
    timer,
    /// A timer of the body around is.
    timer_around,
};

const State = struct {
    cause: Cause,
    is_on: bool = false,
    /// Whether the body of `Inner` reads the text style around it, and declares the
    /// box otherwise while that is small.
    inherits: bool = false,
    has_between: bool = false,
};

/// A page with a box, in a view of its own but for `Cause.invalidate`.
const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        switch (state.cause) {
            .invalidate => box(ui, if (state.is_on) .on else .off),
            .props => _ = ui.mount(Inner, .{ .is_on = state.is_on, .inherits = state.inherits, .has_between = state.has_between }, .{ .id = .named("inner") }),
            .timer, .timer_around => _ = ui.mount(Timed, .{ .has_inner = state.cause == .timer_around }, .{ .id = .named("inner") }),
        }
    }
};

/// How a body declares the box.
const Look = enum { off, between, on };

fn box(ui: *Ui, look: Look) void {
    const outer = ui.open(.{ .id = .named("box"), .classes = switch (look) {
        .off => examples.classes(&.{"box"}),
        .between => examples.classes(&.{ "box", "between" }),
        .on => examples.classes(&.{ "box", "on" }),
    } });
    defer ui.close(outer);
    ui.write("text", .{});
}

const Inner = struct {
    pub const Props = struct { is_on: bool, inherits: bool = false, has_between: bool = false };

    pub fn render(_: *Inner, ui: *Ui, props: Props) !void {
        const is_small = props.inherits and ui.inherited().size < 30;
        box(ui, if (!props.is_on) .off else if (is_small and props.has_between) .between else .on);
    }
};

const Timed = struct {
    is_on: bool = false,
    pub const Props = struct { has_inner: bool };

    pub fn render(timed: *Timed, ui: *Ui, props: Props) !void {
        ui.runAfter(.named("later"), .fromMilliseconds(100));
        if (ui.isDue(.named("later"))) timed.is_on = true;
        if (props.has_inner) _ = ui.mount(Inner, .{ .is_on = timed.is_on }, .{ .id = .named("inmost") }) else box(ui, if (timed.is_on) .on else .off);
    }
};

fn open(state: *const State, gpa: std.mem.Allocator, sheet: []const u8) !TestWindow {
    var window: TestWindow = try .init(gpa, testing.io, Page, .{ .state = state }, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn turn(window: *TestWindow, state: *State, is_on: bool) !void {
    state.is_on = is_on;
    switch (state.cause) {
        .invalidate, .props => window.invalidate(),
        .timer, .timer_around => try window.runTimers(Io.Timestamp.zero.addDuration(.fromMilliseconds(100))),
    }
    try window.frame();
}

/// The box, whichever view of `window` holds it.
fn boxIn(window: *const TestWindow) tree.Element {
    const views = window.core.views.slice();
    for (views.items(.tape), views.items(.key), 0..) |*tape, view_key, row| {
        const keys = tape.nodes.items(.key);
        for (keys, tape.nodes.items(.parent), 0..) |key, parent, node| {
            const around = if (parent != node) keys[parent] else view_key;
            if (key == Tape.hashKey(around, .named("box"), 0)) return .{ .view = @intCast(row), .node = @intCast(node) };
        }
    }
    unreachable;
}

fn widthOf(window: *const TestWindow) f32 {
    const element = boxIn(window);
    return window.core.views.items(.tape)[element.view].nodes.items(.rect)[element.node].w;
}

fn shownBy(window: *TestWindow) !Style {
    const element = boxIn(window);
    return window.core.styles.?.declaredOf(&window.core.views.items(.tape)[element.view], element.node);
}

fn isMoving(window: *const TestWindow) bool {
    return animation.isRunning(&window.core.scene.animations) or window.core.styles.?.isMovingCustoms();
}

test "a value that no rule gave before moves from what the element showed, whatever runs the body" {
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "opacity", "0", "" },
        .{ "transform", "translateX(100px)", "" },
        .{ "color", "#ffffff", "" },
        .{ "background-color", "#ffffff", "" },
        .{ "box-shadow", "0px 0px 10px #ff0000", "" },
        .{ "width", "120px", "" },
        .{ "order", "100", "" },
        .{ "font-size", "34px", "" },
        .{ "shape-margin", "100px", "" },
        .{ "--n", "100", ".box { order: var(--n) }" },
    };
    for (cases) |case| for (std.enums.values(Cause)) |cause| {
        errdefer std.debug.print("{s}, {t}\n", .{ case[0], cause });
        const sheet = try testing.allocator.print(
            \\@property --n {{ syntax: "<integer>"; inherits: false; initial-value: 0 }}
            \\.page {{ width: 200px; height: 100px }}
            \\.box {{ width: 20px; height: 20px }}
            \\{s}
            \\.on {{ {s}: {s}; transition: {s} 1s linear }}
        , .{ case[2], case[0], case[1], case[0] });
        defer testing.allocator.free(sheet);
        var state: State = .{ .cause = cause };
        var window = try open(&state, testing.allocator, sheet);
        defer window.deinit();
        try window.frame();
        try turn(&window, &state, true);
        try testing.expect(isMoving(&window));
        const start: i96 = if (cause == .timer or cause == .timer_around) 100 else 0;
        try stepTo(&window, start + 500);
        const shown = try shownBy(&window);
        if (std.mem.eql(u8, case[0], "opacity")) try testing.expectApproxEqAbs(0.5, shown.opacity, 0.001);
        if (std.mem.eql(u8, case[0], "order") or std.mem.eql(u8, case[0], "--n")) try testing.expectEqual(50, shown.order);
        if (std.mem.eql(u8, case[0], "width")) try testing.expectApproxEqAbs(70, widthOf(&window), 0.001);
        try stepTo(&window, start + 1001);
        try testing.expect(!isMoving(&window));
    };
}

test "an element of a body that runs twice in the frame that brings it starts from its starting style" {
    var state: State = .{ .cause = .props, .inherits = true, .is_on = true };
    var window = try open(&state, testing.allocator,
        \\.page { font-size: 30px }
        \\.box { width: 20px; height: 20px }
        \\.on { order: 100; opacity: 1; transition: all 1s linear }
        \\@starting-style { .on { order: 0; opacity: 0 } }
    );
    defer window.deinit();
    // The sheet gave the view another text style than its first run read.
    try testing.expectEqual(2, window.core.views.items(.renders)[1]);
    try stepTo(&window, 500);
    const shown = try shownBy(&window);
    try testing.expectEqual(50, shown.order);
    try testing.expectApproxEqAbs(0.5, shown.opacity, 0.001);
}

test "an element of a body that runs twice in a frame starts from nothing that the first run declared" {
    var state: State = .{ .cause = .props, .inherits = true, .has_between = true };
    var window = try open(&state, testing.allocator,
        \\.box { width: 20px; height: 20px; opacity: 0.2 }
        \\.between { opacity: 0.5 }
        \\.on { opacity: 0.8; transition: opacity 1s linear }
        \\:has(.between, .on) { font-size: 30px }
    );
    defer window.deinit();
    const runs = window.core.views.items(.renders)[1];
    try turn(&window, &state, true);
    try testing.expectEqual(runs + 2, window.core.views.items(.renders)[1]);
    try testing.expectApproxEqAbs(0.8, (try shownBy(&window)).opacity, 0.001);
}

test "a view keeps what it declared last only for a sheet with a transition, and a warm frame of it allocates nothing" {
    const rules = ".box { width: 20px; height: 20px } .on { opacity: 0.5; order: 4 }";
    for ([_][]const u8{ rules, rules ++ " .on { transition: opacity 1ms }" }, [_]bool{ false, true }) |sheet, keeps| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var state: State = .{ .cause = .props };
        var window = try open(&state, failing.allocator(), sheet);
        defer window.deinit();
        var allocations: usize = 0;
        for (0..40) |i| {
            if (i == 20) allocations = failing.allocations;
            try turn(&window, &state, i % 2 == 0);
            try stepTo(&window, 100 * @as(i96, @intCast(i + 1)));
        }
        try testing.expectEqual(allocations, failing.allocations);
        for (window.core.spares.items) |spare| try testing.expectEqual(keeps, spare.tape != null);
        try window.setSheet(rules, null);
        try testing.expect(!window.core.keeping.is_for_motions);
    }
}

/// A list whose rows are views, each with a box that its flag turns on.
const Rows = struct {
    pub const Props = struct { on: *const [row_count]bool };

    const row_count = 300;

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        const list = ui.open(.{ .direction = .column });
        defer ui.close(list);
        for (props.on, 0..) |is_on, i| _ = ui.mount(Inner, .{ .is_on = is_on }, .{ .id = .index(i) });
    }

    /// Turns `turned` of the rows, and has the window show it at `ms`.
    fn turn(window: *TestWindow, on: *[row_count]bool, turned: []const u32, ms: i96) !void {
        for (turned) |i| on[i] = !on[i];
        window.invalidate();
        try window.frame();
        try stepTo(window, ms);
    }

    /// How many views have a tape of what they declared last, and how many bytes
    /// those take.
    fn keptBy(window: *const TestWindow) struct { usize, usize } {
        var views: usize = 0;
        var bytes: usize = 0;
        for (window.core.spares.items) |*spare| if (spare.tape) |tape| {
            views += 1;
            bytes += tape.queryCapacity();
        };
        return .{ views, bytes };
    }
};

test "rows whose bodies all run once leave no tapes behind, and those that run in every frame allocate nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var on: [Rows.row_count]bool = @splat(false);
    var window: TestWindow = try .init(failing.allocator(), testing.io, Rows, .{ .on = &on }, .{ .sheet = ".box { width: 20px; height: 20px } .on { opacity: 0.5; transition: opacity 1ms }" });
    defer window.deinit();
    try window.frame();
    var every: [Rows.row_count]u32 = undefined;
    for (&every, 0..) |*row, i| row.* = @intCast(i);
    var ms: i96 = 100;
    // The rows turn twice, with a frame of one row between.
    for (0..2) |_| {
        try Rows.turn(&window, &on, &every, ms);
        try testing.expectEqual(.{ 0, 0 }, Rows.keptBy(&window));
        try Rows.turn(&window, &on, every[0..1], ms + 100);
        const views, const bytes = Rows.keptBy(&window);
        try testing.expectEqual(2, views);
        try testing.expect(bytes < 128 * 1024);
        ms += 200;
    }
    for ([_][]const []const u32{ &.{&every}, &.{ every[0..1], every[1..2], every[2..5] } }) |turns| {
        var allocations: usize = 0;
        for (0..40) |i| {
            if (i == 20) allocations = failing.allocations;
            try Rows.turn(&window, &on, turns[i % turns.len], ms);
            ms += 100;
        }
        try testing.expectEqual(allocations, failing.allocations);
        const views, _ = Rows.keptBy(&window);
        try testing.expectEqual(@as(usize, if (turns.len == 1) Rows.row_count + 1 else 6), views);
    }
}
