//! Tests of a view transition in a window on the software renderer: the
//! pixels at the start, in the middle and at the end, an element that
//! leaves and one that enters, a transition that a second one skips, the
//! sheet's rules for the pseudo-elements, and what a transition costs.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const geometry = @import("../geometry.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);

/// What the page shows, which a click on its button changes.
const State = struct {
    /// What a click changes.
    change: enum { move, hide } = .move,
    is_moved: bool = false,
    is_shown: bool = true,
    /// How often the body ran, to render or for an event.
    runs: u32 = 0,
};

/// A button 20 pixels square in the corner, and a card 40 pixels square
/// beside it: red at x = 20, or blue at x = 120 once it moved.
const Page = struct {
    pub const Props = struct { state: *State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.runs += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(page);
        const toggle = ui.open(.{ .id = .named("toggle"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true });
        ui.close(toggle);
        if (ui.wasClicked(toggle)) {
            switch (state.change) {
                .move => state.is_moved = !state.is_moved,
                .hide => state.is_shown = !state.is_shown,
            }
            ui.startViewTransition();
        }
        if (state.is_moved) ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 } }));
        if (state.is_shown) ui.close(ui.open(.{
            .classes = &.{.fromName("card")},
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 40 },
            .background = if (state.is_moved) blue else red,
        }));
    }
};

const named = ".card { view-transition-name: card }\n";

const Shown = struct {
    window: Window,
    now: Io.Timestamp = .zero,

    fn init(gpa: std.mem.Allocator, state: *State, sheet: []const u8) !Shown {
        var shown: Shown = .{ .window = try .init(gpa, testing.io, Page, .{ .state = state }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = sheet }) };
        errdefer shown.window.deinit();
        shown.window.core.scene.background = white;
        try shown.settle();
        return shown;
    }

    fn deinit(shown: *Shown) void {
        shown.window.deinit();
    }

    fn settle(shown: *Shown) !void {
        var frames: u32 = 0;
        while (shown.window.needsFrame()) : (frames += 1) {
            if (frames == 64) return error.FrameLoop;
            try shown.window.frame();
        }
    }

    /// Presses and releases the left button on the page's button, and
    /// takes the frames in which a transition starts: the one that marks
    /// the old state, the one that runs the bodies, and, at the next frame
    /// the platform takes, the one that shows the pictures at their start.
    fn click(shown: *Shown) !void {
        const point: geometry.Point = .{ .x = 10, .y = 10 };
        try shown.window.dispatch(.{ .pointer_move = point });
        try shown.window.dispatch(.{ .pointer_button = .{ .position = point, .button = .left, .pressed = true } });
        try shown.window.dispatch(.{ .pointer_button = .{ .position = point, .button = .left, .pressed = false } });
        try shown.settle();
        try shown.window.runFrameTimers();
        try shown.settle();
    }

    /// Moves the window's clock on and takes the frames that follow.
    fn advance(shown: *Shown, milliseconds: i64) !void {
        shown.now = shown.now.addDuration(.fromMilliseconds(milliseconds));
        try shown.window.runTimers(shown.now);
        try shown.window.runFrameTimers();
        try shown.settle();
    }

    fn at(shown: *const Shown, x: usize, y: usize) Color {
        const renderer = &shown.window.renderer;
        const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
        return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
    }

    fn expect(shown: *const Shown, x: usize, y: usize, expected: Color, tolerance: u8) !void {
        const actual = shown.at(x, y);
        const pairs = [_][2]u8{ .{ expected.r, actual.r }, .{ expected.g, actual.g }, .{ expected.b, actual.b }, .{ expected.a, actual.a } };
        for (pairs) |pair| {
            if (@max(pair[0], pair[1]) - @min(pair[0], pair[1]) > tolerance) {
                std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, expected, actual });
                return error.TestExpectedEqual;
            }
        }
    }

    fn isPlaying(shown: *const Shown) bool {
        const transition = shown.window.core.transition orelse return false;
        return transition.phase == .playing;
    }
};

/// How far `ease` has come at half its time.
const half_eased = 0.8024;

/// `a` and `b` mixed, with `fraction` of `b`.
fn mix(a: Color, b: Color, fraction: f32) Color {
    const channels = [_][2]u8{ .{ a.r, b.r }, .{ a.g, b.g }, .{ a.b, b.b } };
    var mixed: [3]u8 = undefined;
    for (&mixed, channels) |*out, pair| {
        const from: f32 = @floatFromInt(pair[0]);
        const to: f32 = @floatFromInt(pair[1]);
        out.* = @round(from + (to - from) * fraction);
    }
    return .{ .r = mixed[0], .g = mixed[1], .b = mixed[2], .a = 255 };
}

test "a named element moves from where it was to where it is and fades into what it draws, and no body runs meanwhile" {
    var state: State = .{};
    var shown: Shown = try .init(testing.allocator, &state, named);
    defer shown.deinit();
    try shown.expect(40, 20, red, 0);
    try shown.expect(140, 20, white, 0);

    try shown.click();
    try testing.expect(shown.isPlaying());
    try shown.expect(40, 20, red, 2);
    try shown.expect(140, 20, white, 2);
    const runs = state.runs;

    // Half way, the group has come 80% of the way from x = 20 to x = 120,
    // and the picture is 80% of the new one and 20% of the old one.
    try shown.advance(125);
    try shown.expect(120, 20, mix(red, blue, half_eased), 6);
    try shown.expect(40, 20, white, 2);
    try shown.expect(150, 20, white, 2);

    try shown.advance(125);
    try testing.expect(!shown.isPlaying());
    try shown.expect(140, 20, blue, 0);
    try shown.expect(40, 20, white, 0);
    try testing.expectEqual(runs, state.runs);
}

test "a picture keeps the shape of a corner and the rounded clip around what an element holds" {
    var state: State = .{};
    const sheet = named ++
        \\.card { border-radius: 16px; corner-shape: notch round round round; overflow: hidden }
        \\.card::before { content: ""; width: 40px; height: 40px; background: #00ff00 }
    ;
    var shown: Shown = try .init(testing.allocator, &state, sheet);
    defer shown.deinit();
    const green: Color = .rgb(0x00ff00);
    for (0..2) |_| {
        // The first corner is cut square and the others are round, for the
        // element and for the child that covers it.
        try shown.expect(40, 20, green, 2);
        try shown.expect(34, 14, white, 2);
        try shown.expect(37, 1, green, 2);
        try shown.expect(58, 1, white, 2);
        try shown.expect(58, 38, white, 2);
        try shown.expect(54, 6, green, 2);
        if (shown.isPlaying()) break;
        try shown.click();
    }
    try testing.expect(shown.isPlaying());
}

test "a picture of an element that an opacity fades as one picture shows it as faded" {
    var state: State = .{};
    const sheet = named ++
        \\.card { opacity: 0.5 }
        \\.card::before { content: ""; width: 20px; height: 20px; background: #00ff00 }
    ;
    var shown: Shown = try .init(testing.allocator, &state, sheet);
    defer shown.deinit();
    for (0..2) |_| {
        try shown.expect(30, 10, mix(white, .rgb(0x00ff00), 0.5), 2);
        try shown.expect(50, 30, mix(white, red, 0.5), 2);
        if (shown.isPlaying()) break;
        try shown.click();
    }
    try testing.expect(shown.isPlaying());
}

test "an element only in the old state fades out where it was, and one only in the new state fades in" {
    var state: State = .{ .change = .hide };
    var shown: Shown = try .init(testing.allocator, &state, named);
    defer shown.deinit();

    try shown.click();
    try shown.expect(40, 20, red, 2);
    try shown.advance(125);
    try shown.expect(40, 20, mix(red, white, half_eased), 6);
    try shown.advance(125);
    try shown.expect(40, 20, white, 0);

    try shown.click();
    try shown.expect(40, 20, white, 2);
    try shown.advance(125);
    try shown.expect(40, 20, mix(white, red, half_eased), 6);
    try shown.advance(125);
    try shown.expect(40, 20, red, 0);
}

test "a second transition ends the first at once and starts from the state the first changed to" {
    var state: State = .{};
    var shown: Shown = try .init(testing.allocator, &state, named);
    defer shown.deinit();

    try shown.click();
    try shown.advance(100);
    // The second starts from the first one's new state, not from where
    // the first one's pictures were.
    try shown.click();
    try testing.expect(shown.isPlaying());
    try shown.expect(140, 20, blue, 2);
    try shown.expect(40, 20, white, 2);
    try shown.advance(125);
    try shown.expect(60, 20, mix(blue, red, half_eased), 6);
    try shown.advance(125);
    try testing.expect(!shown.isPlaying());
    try shown.expect(40, 20, red, 0);
}

test "the sheet's rules for the pseudo-elements replace the cross-fade and the timing" {
    var state: State = .{};
    var shown: Shown = try .init(testing.allocator, &state, named ++
        \\::view-transition-group(card) { animation-duration: 1s; animation-timing-function: linear }
        \\::view-transition-old(card) { display: none }
        \\::view-transition-new(card) { animation: none }
    );
    defer shown.deinit();

    try shown.click();
    // The new picture alone, with no fade, where the old element was.
    try shown.expect(40, 20, blue, 2);
    try shown.advance(500);
    try shown.expect(90, 20, blue, 2);
    try shown.expect(60, 20, white, 2);
    try shown.expect(120, 20, white, 2);
    try testing.expect(shown.isPlaying());
    try shown.advance(500);
    try testing.expect(!shown.isPlaying());
    try shown.expect(140, 20, blue, 0);
}

test "the times of the pseudo-elements take the custom properties of the root (css-variables-1 §using-variables)" {
    var state: State = .{};
    var shown: Shown = try .init(testing.allocator, &state, named ++
        \\:root { --time: 1s }
        \\::view-transition-group(card) { animation-duration: var(--time); animation-timing-function: var(--none, linear(0, 1)) }
        \\::view-transition-image-pair(card) { animation-delay: calc(var(--time) * 0) }
        \\::view-transition-old(card) { display: none }
        \\::view-transition-new(card) { animation: none }
    );
    defer shown.deinit();

    try shown.click();
    try shown.advance(500);
    try shown.expect(90, 20, blue, 2);
    try testing.expect(shown.isPlaying());
    try shown.advance(500);
    try testing.expect(!shown.isPlaying());
    try shown.expect(140, 20, blue, 0);
}

test "a rule with :only-child gives its animation to the picture of an element that enters, and to no picture of a pair" {
    var state: State = .{ .change = .hide, .is_shown = false };
    var shown: Shown = try .init(testing.allocator, &state, named ++
        \\::view-transition-new(card):only-child { animation: slide 0.5s linear }
        \\@keyframes slide { from { translate: 0 40px } }
    );
    defer shown.deinit();

    // The card enters: its picture starts 40 pixels down and is half way
    // up after a quarter of a second, with no fade.
    try shown.click();
    try shown.expect(40, 45, red, 2);
    try shown.expect(40, 35, white, 2);
    try shown.advance(250);
    try shown.expect(40, 25, red, 2);
    try shown.expect(40, 15, white, 2);
    try shown.advance(250);
    try testing.expect(!shown.isPlaying());

    // The card moves: it has a pair of pictures, and the rule gives
    // neither its animation.
    state.change = .move;
    try shown.click();
    try shown.advance(125);
    try shown.expect(120, 20, mix(red, blue, half_eased), 6);
    try shown.expect(120, 45, white, 2);
}

test "a sheet that comes as a transition starts, or while it plays, gives its pseudo-elements their styles" {
    const still = named ++ "::view-transition-old(card) { display: none } ::view-transition-new(card) { animation: none }\n";
    const slow = still ++ "::view-transition-group(card) { animation-duration: 1s; animation-timing-function: linear }";
    const slide = "@keyframes slide { from { translate: 0 40px } }\n" ++ still ++ "::view-transition-group(card) { animation: slide 1s linear }";
    var state: State = .{};
    // It unmaps what it frees, so that a read of what went with a sheet
    // crashes.
    var shown: Shown = try .init(std.heap.page_allocator, &state, slide);
    defer shown.deinit();

    const point: geometry.Point = .{ .x = 10, .y = 10 };
    for ([_]bool{ true, false }) |is_pressed| {
        try shown.window.dispatch(.{ .pointer_button = .{ .position = point, .button = .left, .pressed = is_pressed } });
    }
    try shown.window.setSheet(slow, null);
    try shown.settle();
    try shown.window.runFrameTimers();
    try shown.settle();
    try shown.expect(40, 20, blue, 2);
    try shown.advance(500);
    try shown.expect(90, 20, blue, 2);
    try shown.expect(140, 20, white, 2);

    try shown.window.setSheet(slide, null);
    try shown.settle();
    try shown.advance(0);
    try shown.expect(140, 50, blue, 2);
    try shown.expect(140, 10, white, 2);

    try shown.window.setSheet(null, null);
    try shown.settle();
    try shown.advance(10);
    try testing.expect(!shown.isPlaying());
    try shown.expect(140, 20, blue, 0);
}

test "a user who asked for less motion sees the new state at once, unless the sheet says what a transition does then" {
    var state: State = .{};
    var shown: Shown = try .init(testing.allocator, &state, named);
    defer shown.deinit();
    shown.window.setPreferences(.{ .is_motion_reduced = true });
    try shown.settle();
    try shown.click();
    try testing.expect(!shown.isPlaying());
    try shown.expect(140, 20, blue, 0);
    try shown.expect(40, 20, white, 0);

    var other: State = .{};
    var told: Shown = try .init(testing.allocator, &other, named ++
        \\@media (prefers-reduced-motion) { ::view-transition-group(*) { animation-duration: 0.125s } }
    );
    defer told.deinit();
    told.window.setPreferences(.{ .is_motion_reduced = true });
    try told.settle();
    try told.click();
    try testing.expect(told.isPlaying());
    try told.advance(125);
    try testing.expect(!told.isPlaying());
    try told.expect(140, 20, blue, 0);
}

test "a frame of a transition allocates nothing once it is warm, and a window that starts none keeps no transition" {
    var counter: testing.FailingAllocator = .init(testing.allocator, .{});
    var state: State = .{};
    var shown: Shown = try .init(counter.allocator(), &state, named);
    defer shown.deinit();
    try testing.expectEqual(null, shown.window.core.transition);

    try shown.click();
    try shown.advance(16);
    try shown.advance(16);
    const allocated_bytes = counter.allocated_bytes;
    const runs = state.runs;
    for (0..8) |_| try shown.advance(16);
    try testing.expect(shown.isPlaying());
    try testing.expectEqual(allocated_bytes, counter.allocated_bytes);
    try testing.expectEqual(runs, state.runs);
}
