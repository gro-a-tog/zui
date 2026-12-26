//! Tests of the outlines that paint draws over what is in flow around them
//! (CSS 2.2 Appendix E, step 10), read from the pixels of the software
//! renderer.

const std = @import("std");
const testing = std.testing;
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
const lime: Color = .rgb(0x00ff00);

const Leaf = struct {
    pub const Props = struct {};

    pub fn render(_: *Leaf, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.fromName("leaf")} }));
    }
};

/// Boxes of the classes `box` and `after`, 20 pixels square, side by side in a
/// box of the class `around` that is 20 from the top left of the window. The
/// first is around a view that fills it with an element of the class `leaf`,
/// inside an element of the class `child`.
const Page = struct {
    renders: u32 = 0,

    pub const Props = struct {};

    pub fn render(page: *Page, ui: *Ui, _: Props) !void {
        page.renders += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(root);
        const around = ui.open(.{ .direction = .row, .classes = &.{.fromName("around")} });
        defer ui.close(around);
        {
            const box = ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .classes = &.{.fromName("box")} });
            defer ui.close(box);
            const child = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.fromName("child")} });
            defer ui.close(child);
            _ = ui.mount(Leaf, .{}, .{ .width = .fill, .height = .fill });
        }
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .classes = &.{.fromName("after")} }));
    }
};

fn open(gpa: std.mem.Allocator, sheet: []const u8) !Window {
    var window: Window = try .init(gpa, testing.io, Page, .{}, .{ .size = .{ .w = 80, .h = 60 }, .sheet = sheet });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

fn pixel(window: *const Window, x: i32, y: i32) Color {
    const renderer = &window.renderer;
    const at: usize = @intCast((20 + y) * @as(i32, @intCast(renderer.size[0])) + 20 + x);
    const bytes = renderer.pixels()[at * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// Draws `sheet` and compares the pixel at each place, from the top left of
/// the first box.
fn expectPixels(sheet: []const u8, expected: []const struct { i32, i32, Color }) !void {
    var window = try open(testing.allocator, sheet);
    defer window.deinit();
    for (expected) |place| {
        const x, const y, const color = place;
        const actual = pixel(&window, x, y);
        if (std.meta.eql(color, actual)) continue;
        std.debug.print("{s}\nat {d}, {d}: expected {any}, found {any}\n", .{ sheet, x, y, color, actual });
        return error.TestExpectedEqual;
    }
}

test "an outline goes over the children of its element and over the view in it" {
    try expectPixels(".box { outline: 4px solid red; outline-offset: -4px } .child { background: blue }", &.{ .{ 1, 10, red }, .{ 18, 10, red }, .{ 10, 10, blue } });
    try expectPixels(".box { outline: 4px solid red; outline-offset: -4px } .leaf { background: blue }", &.{ .{ 1, 10, red }, .{ 10, 10, blue } });
    // Of two that meet, the outer one is over the inner one.
    try expectPixels(".box { outline: 4px solid red; outline-offset: -4px } .child { background: blue; outline: 6px solid lime; outline-offset: -6px }", &.{ .{ 1, 10, red }, .{ 5, 10, lime }, .{ 10, 10, blue } });
}

test "an outline goes over the blocks after its element, and not over what follows an element that paints whole (CSS 2.2 Appendix E)" {
    try expectPixels(".around { display: block } .box { outline: 4px solid red } .after { background: blue }", &.{ .{ -2, 10, red }, .{ 10, 22, red }, .{ 10, 26, blue }, .{ 10, 10, white } });
    // An item of a flex container paints whole, and so does a float.
    try expectPixels(".box { outline: 4px solid red } .after { background: blue }", &.{ .{ -2, 10, red }, .{ 22, 10, blue } });
    try expectPixels(".box { order: 1; outline: 4px solid red } .after { background: blue }", &.{ .{ 18, 10, red }, .{ 14, 10, blue } });
    try expectPixels(".around { display: block } .box, .after { float: left } .box { outline: 4px solid red } .after { background: blue }", &.{ .{ -2, 10, red }, .{ 22, 10, blue } });
    try expectPixels(".around { display: block } .box { overflow: hidden } .child { outline: 4px solid lime } .box { outline: 4px solid red } .after { background: blue }", &.{ .{ 10, 22, red }, .{ 1, 10, white } });
}

test "an outline far inside its element keeps twice its width across (css-ui-4 §outline-offset)" {
    try expectPixels(".box { background: blue; outline: 4px solid red; outline-offset: -40px }", &.{ .{ 6, 6, red }, .{ 13, 13, red }, .{ 10, 10, red }, .{ 5, 10, blue }, .{ 10, 14, blue } });
    try expectPixels(".around { background: blue; outline: 4px solid red; outline-offset: -12px }", &.{ .{ 8, 10, red }, .{ 31, 6, red }, .{ 20, 5, blue }, .{ 7, 10, blue }, .{ 20, 10, red } });
}

test "what is positioned goes over an outline of its stacking context, and has its own over itself" {
    try expectPixels(".around { display: block } .box { outline: 4px solid red } .after { background: blue; position: relative }", &.{ .{ -2, 10, red }, .{ 10, 22, blue } });
    try expectPixels(".box { outline: 4px solid red; outline-offset: -4px } .child { background: blue; position: relative }", &.{ .{ 1, 10, blue }, .{ 10, 10, blue } });
    try expectPixels(".box { position: relative; outline: 4px solid red; outline-offset: -4px } .child { background: blue }", &.{ .{ 1, 10, red }, .{ 10, 10, blue } });
    try expectPixels(".box { position: relative; z-index: 1; outline: 4px solid red } .after { background: blue; position: relative; z-index: 1 }", &.{ .{ -2, 10, red }, .{ 22, 10, blue } });
}

test "an outline is outside the clip of its element and inside the clips around it" {
    try expectPixels(".box { overflow: hidden; outline: 4px solid red; outline-offset: -2px } .child { background: blue }", &.{ .{ -1, 10, red }, .{ 1, 10, red }, .{ 10, 10, blue } });
    try expectPixels(".around { display: block; overflow: hidden } .box { outline: 4px solid red } .after { background: blue }", &.{ .{ -2, 10, white }, .{ 10, 22, red }, .{ 10, 26, blue } });
    try expectPixels(".around { display: block; overflow: hidden; outline: 2px solid lime } .box { outline: 4px solid red } .after { background: blue }", &.{ .{ -1, 10, lime }, .{ -3, 10, white }, .{ 10, 22, red } });
}

test "the opacity and the filter of an element apply to its outline, over its children" {
    try expectPixels(".box { opacity: 0.6; outline: 4px solid red; outline-offset: -4px } .child { background: blue }", &.{ .{ 10, 10, .rgb(0x6666ff) }, .{ -2, 10, white } });
    try expectPixels(".box { filter: invert(1); outline: 4px solid red; outline-offset: -4px } .child { background: blue }", &.{ .{ 1, 10, .rgb(0x00ffff) }, .{ 10, 10, .rgb(0xffff00) } });
    try expectPixels(".box { filter: invert(1); overflow: hidden; outline: 4px solid red } .child { background: blue }", &.{ .{ -2, 10, .rgb(0x00ffff) }, .{ 10, 10, .rgb(0xffff00) }, .{ 10, 22, .rgb(0x00ffff) } });
}

test "an outline goes over the children of its element inside a transform" {
    try expectPixels(".around { transform: translateX(4px) } .box { outline: 4px solid red; outline-offset: -4px } .child { background: blue }", &.{ .{ 5, 10, red }, .{ 14, 10, blue }, .{ 2, 10, white } });
}

test "an outline that a hover gives goes over what its element holds, and goes with the hover" {
    var window = try open(testing.allocator, ".box:hover { outline: 4px solid red; outline-offset: -4px } .child { background: blue }");
    defer window.deinit();
    try testing.expectEqual(blue, pixel(&window, 1, 10));
    try window.dispatch(.{ .pointer_move = .{ .x = 30, .y = 30 } });
    try window.frame();
    try testing.expectEqual(red, pixel(&window, 1, 10));
    try window.dispatch(.{ .pointer_move = .{ .x = 70, .y = 50 } });
    try window.frame();
    try testing.expectEqual(blue, pixel(&window, 1, 10));
}

test "a warm frame of an element with an outline allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try open(failing.allocator(), ".box { outline: 4px solid red; overflow: hidden } .child { outline: 1px solid lime } .after { background: blue }");
    defer window.deinit();
    for (0..4) |turn| {
        const before = failing;
        window.invalidate();
        try window.frame();
        if (turn < 2) continue;
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.resize_index, failing.resize_index);
    }
    try testing.expectEqual(red, pixel(&window, -2, 10));
}
