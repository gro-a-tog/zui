//! Tests of where a scroll puts what is seen through the perspective of the
//! element that scrolls, read from the pixels of the software renderer.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scroll = @import("../scroll.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = Core.Window(Software);

const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);

/// A scroll container of 40 by 40 at (20, 20) that holds a red box twice as
/// high and a green one of a quarter of its size, which its perspective shows
/// at twice that.
const Page = struct {
    pub const Props = struct { is_green_first: bool = false, around_green: []const []const Tape.Class = &.{} };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .classes = &.{.named("root")} });
        defer ui.close(root);
        const holder = ui.open(.{ .id = .named("holder"), .classes = &.{.named("holder")} });
        defer ui.close(holder);
        if (props.is_green_first) declareGreen(ui, props.around_green);
        ui.close(ui.open(.{ .classes = &.{.named("red")} }));
        if (!props.is_green_first) declareGreen(ui, props.around_green);
    }

    /// The green box, in a box of each of the classes `around`.
    fn declareGreen(ui: *Ui, around: []const []const Tape.Class) void {
        if (around.len == 0) return ui.close(ui.open(.{ .classes = &.{.named("green")} }));
        const outer = ui.open(.{ .classes = around[0] });
        defer ui.close(outer);
        declareGreen(ui, around[1..]);
    }
};

const rules =
    \\.root { width: 100%; height: 100%; padding: 20px; background-color: #fff }
    \\.holder { display: block; width: 40px; height: 40px; overflow: hidden; perspective: 2px; perspective-origin: 0 0 }
    \\.red { display: block; height: 80px; background-color: #f00 }
    \\.green { display: block; width: 20px; height: 20px; background-color: #0f0; transform: translateZ(1px) }
    \\
;

const at_top = ".green { margin-top: -40px } ";
const positioned = ".holder { position: relative } .green { position: absolute; top: 40px; left: 0 } ";

fn open(comptime rest: []const u8, props: Page.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .size = .{ .w = 80, .h = 80 }, .sheet = rules ++ rest });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn at(window: *const Window, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// Expects that the green box shows from `top` to `bottom` in the scroll
/// container, over its whole width, and the red one in the rest of it.
fn expectShown(window: *const Window, top: usize, bottom: usize) !void {
    for (0..40) |y| for ([_]usize{ 1, 38 }) |x| {
        errdefer std.debug.print("at {d}, {d}\n", .{ x, y });
        try testing.expectEqual(if (y >= top and y < bottom) green else red, at(window, 20 + x, 20 + y));
    };
}

test "the perspective of an element that scrolls stays where the element is (css-transforms-2 §perspective-matrix-computation)" {
    inline for (.{ at_top, positioned, positioned ++ ".holder { overflow: auto; scrollbar-width: none } " }) |rest| {
        var window = try open(rest, .{});
        defer window.deinit();
        // The box is 40 down, which twice the size puts at 80.
        try expectShown(&window, 40, 40);
        for ([_]f32{ 40, 30, 0, 40 }, [_]usize{ 0, 20, 40, 0 }) |scrolled, top| {
            _ = scroll.to(&window.core, Core.root, 0, .{ .y = scrolled }, .instant);
            try window.frame();
            try expectShown(&window, top, 40);
            window.core.invalidate(Core.root);
            try window.frame();
            try expectShown(&window, top, 40);
        }
    }
}

test "a motion of the perspective origin starts from where the element is, wherever it scrolled" {
    var window = try open(positioned ++ ".holder { animation: down 4s linear } @keyframes down { from { perspective-origin: 0 0 } to { perspective-origin: 0 40px } }", .{});
    defer window.deinit();
    _ = scroll.to(&window.core, Core.root, 0, .{ .y = 40 }, .instant);
    try window.frame();
    try expectShown(&window, 0, 40);
    // Half way the origin is 20 down.
    try window.runTimers(.fromNanoseconds(2 * std.time.ns_per_s));
    try window.runFrameTimers();
    try window.frame();
    try expectShown(&window, 0, 20);
    _ = scroll.to(&window.core, Core.root, 0, .{ .y = 20 }, .instant);
    try window.frame();
    try expectShown(&window, 20, 40);
}

test "what a perspective shows over an element after it once it has scrolled goes over that" {
    // Unscrolled, the green box shows from 60 on, below the red one at 30.
    var window = try open(".holder { display: flex; flex-direction: column; perspective-origin: 0 20px } .red, .green { display: flex; flex: none } .green { margin-top: 40px } .red { margin-top: -30px; width: 40px; height: 9px; margin-bottom: 60px }", .{ .is_green_first = true });
    defer window.deinit();
    for (0..2) |_| {
        _ = scroll.to(&window.core, Core.root, 0, .{ .y = 30 }, .instant);
        try window.frame();
        try expectShown(&window, 0, 40);
        window.core.invalidate(Core.root);
        try window.frame();
        try expectShown(&window, 0, 40);
        _ = scroll.to(&window.core, Core.root, 0, .{}, .instant);
        try window.frame();
    }
}

test "a box that sticks stays where it does under the perspective of what scrolls it (css-transforms-2 §perspective-matrix-computation)" {
    const sticks = ".holder { background-color: #f00 } .green { position: sticky; top: 5px } .context, .turned { display: block; height: 100px } .context { transform-style: preserve-3d } ";
    const Case = struct { []const u8, []const []const Tape.Class, bool };
    const context: []const Tape.Class = comptime &.{.named("context")};
    const turned: []const Tape.Class = comptime &.{.named("turned")};
    // Twice the size puts what is 5 down at 10, from the start of what has the
    // perspective, which the content of the last two has.
    inline for (comptime [_]Case{
        .{ "", &.{}, false },
        .{ "", &.{context}, false },
        .{ ".context { perspective: 2px; perspective-origin: 0 0 } .holder { perspective: none }", &.{context}, true },
        .{ ".context { perspective: 2px; perspective-origin: 0 0 } .turned { transform: scaleX(1.5); transform-origin: 0 0 }", &.{ turned, context }, true },
    }) |case| {
        const rest = case[0];
        const around, const is_moved = .{ case[1], case[2] };
        errdefer std.debug.print("{s}\n", .{rest});
        var window = try open(sticks ++ rest, .{ .is_green_first = true, .around_green = around });
        defer window.deinit();
        for ([_]usize{ 0, 20, 20, 10 }, 0..) |scrolled, i| {
            errdefer std.debug.print("step {d}\n", .{i});
            _ = scroll.to(&window.core, Core.root, 0, .{ .y = @floatFromInt(scrolled) }, .instant);
            // The third frame paints it all again.
            if (i == 2) window.core.invalidate(Core.root);
            try window.frame();
            try expectShown(&window, if (is_moved) 10 + scrolled else 10, 40);
        }
    }
}
