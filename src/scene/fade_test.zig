//! Tests of elements that draw as one picture, drawn by the software renderer
//! from a sheet: which an opacity fades so, which root what a backdrop filter
//! inside them sees, and what each picture shows.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);

/// A box of the class `box`, 40 pixels square, 20 from the top left of the
/// window, around two children of the classes `first` and `second`, the
/// left and the right half of it, with a word in the second.
const Page = struct {
    pub const Props = struct { word: []const u8 = "ab" };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(root);
        const box = ui.open(.{ .id = .named("box"), .direction = .row, .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("box")} });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .fill, .classes = &.{.fromName("first")} }));
        const second = ui.open(.{ .width = .{ .fixed = 20 }, .height = .fill, .classes = &.{.fromName("second")} });
        defer ui.close(second);
        ui.write(props.word, .{});
    }
};

fn open(sheet: []const u8, word: []const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, .{ .word = word }, .{ .size = .{ .w = 80, .h = 80 }, .sheet = sheet });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

/// How many effect groups paint opened.
fn groupsOf(window: *const Window) usize {
    var count: usize = 0;
    for (window.core.scene.effects.items) |effects| count += effects.groups.items.len;
    return count;
}

/// Draws `sheet` and checks that `groups` elements fade as one picture, and
/// the pixel at each place, from the top left of the box, within one step
/// of a channel.
fn expectFade(sheet: []const u8, groups: usize, expected: []const struct { usize, usize, Color }) !void {
    var window = try open(sheet, "ab");
    defer window.deinit();
    errdefer std.debug.print("{s}\n", .{sheet});
    try testing.expectEqual(groups, groupsOf(&window));
    const renderer = &window.renderer;
    for (expected) |place| {
        const x, const y, const color = place;
        const actual = renderer.pixels()[((20 + y) * renderer.size[0] + 20 + x) * 4 ..][0..4];
        for ([_]u8{ color.r, color.g, color.b }, actual[0..3]) |channel, found| {
            if (@abs(@as(i16, channel) - found) <= 1) continue;
            std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, color, actual });
            return error.TestExpectedEqual;
        }
    }
}

test "an element with a part over another fades as one picture (css-color-4 §3.3)" {
    // The red of the box shows through none of the blue.
    const faded_red: Color = .rgb(0xff8080);
    const faded_blue: Color = .rgb(0x8080ff);
    try expectFade(".box { background: red; opacity: 0.5 } .first { background: blue }", 1, &.{ .{ 5, 5, faded_blue }, .{ 35, 35, faded_red } });
    // A border lies over the background, and so does an outline drawn in.
    try expectFade(".box { background: red; border: 4px solid blue; opacity: 0.5 }", 1, &.{ .{ 1, 20, faded_blue }, .{ 20, 35, faded_red } });
    try expectFade(".box { background: red; outline: 4px solid blue; outline-offset: -4px; opacity: 0.5 }", 1, &.{ .{ 1, 20, faded_blue }, .{ 20, 35, faded_red } });
    // Letters that stand closer than the font has them lie over each other.
    try expectFade(".box { opacity: 0.5; font-size: 10px; letter-spacing: -6px }", 1, &.{});
    // A child that a margin moves lies over the one before it.
    try expectFade(".box { opacity: 0.5 } .first { background: red } .second { background: blue; margin-left: -10px }", 1, &.{ .{ 5, 5, faded_red }, .{ 15, 35, faded_blue } });
}

test "an element whose parts lie beside each other fades each of them, with no texture" {
    const faded_red: Color = .rgb(0xff8080);
    const faded_blue: Color = .rgb(0x8080ff);
    try expectFade(".box { opacity: 0.5 } .first { background: red } .second { font-size: 0 }", 0, &.{ .{ 5, 5, faded_red }, .{ 35, 35, white } });
    try expectFade(".box { opacity: 0.5 } .first { background: red } .second { background: blue; font-size: 0 }", 0, &.{ .{ 5, 5, faded_red }, .{ 35, 35, faded_blue } });
    // Nor do letters that stand a little closer.
    try expectFade(".box { opacity: 0.5; font-size: 10px; letter-spacing: -0.02em }", 0, &.{});
    // A border around what it holds lies over none of it.
    try expectFade(".box { border: 4px solid red; opacity: 0.5 } .first { background: blue } .second { font-size: 0 }", 0, &.{ .{ 1, 20, faded_red }, .{ 8, 20, faded_blue } });
}

test "a text that has lost its line, its shadow or its marks, or stands upright again, fades with no texture" {
    const looks = [_][]const u8{
        "text-decoration-line: underline",
        "text-shadow: 1px 1px red",
        "text-emphasis: dot",
        "writing-mode: vertical-rl",
    };
    inline for (looks) |look| {
        errdefer std.debug.print("{s}\n", .{look});
        const faded = ".box { opacity: 0.5 }";
        var window = try open(faded ++ " .second { " ++ look ++ " }", "ab");
        defer window.deinit();
        try testing.expectEqual(1, groupsOf(&window));
        try window.setSheet(faded, null);
        try window.frame();
        try testing.expectEqual(0, groupsOf(&window));
    }
    // Nor does another text's line reach it.
    try expectFade(".first { text-decoration-line: underline } .second { opacity: 0.5 }", 0, &.{});
}

test "an opacity of 0 or of 1 makes no picture" {
    try expectFade(".box { background: red; opacity: 1 } .first { background: blue }", 0, &.{ .{ 5, 5, .rgb(0x0000ff) }, .{ 35, 35, .rgb(0xff0000) } });
    try expectFade(".box { background: red; opacity: 0 } .first { background: blue }", 0, &.{ .{ 5, 5, white }, .{ 35, 35, white } });
}

test "an opacity inside a picture fades what the picture holds, and one around it fades the picture" {
    // A quarter of the blue over red, half of which shows.
    try expectFade(".box { background: red; opacity: 0.5 } .first { background: blue; opacity: 0.25 }", 1, &.{ .{ 5, 5, .rgb(0xdf809f) }, .{ 35, 35, .rgb(0xff8080) } });
    // The first half fades as one picture inside the box, which fades too.
    try expectFade(".box { background: red; opacity: 0.5 } .first { background: blue; border-left: 4px solid lime; opacity: 0.5 }", 2, &.{ .{ 1, 5, .rgb(0xbfbf80) }, .{ 10, 5, .rgb(0xbf80bf) }, .{ 35, 35, .rgb(0xff8080) } });
}

test "an element with another effect fades with it in one group" {
    try expectFade(".box { background: red; opacity: 0.5; filter: hue-rotate(0deg) } .first { background: blue }", 1, &.{ .{ 5, 5, .rgb(0x8080ff) }, .{ 35, 35, .rgb(0xff8080) } });
    // The stacking context around the blended box is a group of its own.
    try expectFade(".box { background: red; opacity: 0.5; mix-blend-mode: multiply } .first { background: blue }", 2, &.{ .{ 5, 5, .rgb(0x8080ff) }, .{ 35, 35, .rgb(0xff8080) } });
}

test "the backdrop filter of an element that fades shows as far as the element does" {
    // White inverts to black, and half of it over white is gray.
    try expectFade(".box { backdrop-filter: invert(1); opacity: 0.5 }", 1, &.{.{ 5, 5, .rgb(0x808080) }});
}

test "an element whose will-change names an effect roots what a backdrop filter inside it sees (filter-effects-2 §BackdropRoot)" {
    // A filter turns the red of the element's left half cyan, and one sees
    // the white of the page behind its right half where nothing roots it.
    const rules = ".box { background: linear-gradient(90deg, red 50%, transparent 50%); will-change: VALUE } .first, .second { backdrop-filter: invert(1) }";
    const cases = [_]struct { []const u8, bool }{
        .{ "opacity", true },    .{ "filter", true },     .{ "backdrop-filter", true }, .{ "mix-blend-mode", true },
        .{ "clip-path", true },  .{ "mask-image", true }, .{ "transform", false },      .{ "isolation", false },
        .{ "left, mask", true }, .{ "auto", false },
    };
    for (cases) |case| {
        const names, const is_root = case;
        const sheet = try std.mem.replaceOwned(u8, testing.allocator, rules, "VALUE", names);
        defer testing.allocator.free(sheet);
        try expectFade(sheet, if (is_root) 3 else 2, &.{ .{ 5, 5, .rgb(0x00ffff) }, .{ 35, 35, if (is_root) white else .rgb(0x000000) } });
    }
    // So does one with a name for a view transition
    // (css-view-transitions-1 §view-transition-name).
    try expectFade(".box { view-transition-name: card } .second { backdrop-filter: invert(1) }", 2, &.{.{ 35, 35, white }});
    // An element that draws into a texture for its own effect takes no other.
    try expectFade(".box { will-change: filter; filter: grayscale(1) } .second { backdrop-filter: invert(1) }", 2, &.{.{ 35, 35, white }});
    // With no filter inside, it takes no texture.
    try expectFade(".box { will-change: opacity; background: red }", 0, &.{.{ 5, 5, .rgb(0xff0000) }});
}

test "a shadow that its box covers fades with the box, and one cut by it beside it" {
    try expectFade(".box { background: red; box-shadow: 4px 4px blue; opacity: 0.5 }", 1, &.{ .{ 35, 35, .rgb(0xff8080) }, .{ 42, 30, .rgb(0x8080ff) } });
    try expectFade(".box { box-shadow: 4px 4px blue; opacity: 0.5 }", 0, &.{ .{ 35, 35, white }, .{ 42, 30, .rgb(0x8080ff) } });
}

/// A box that moves to the second of `boxes` as `on` turns, around a blue one
/// of the margin `margin`, or around nothing. The blue one has a look, so that
/// a frame finds its record to fade it.
const Mover = struct {
    pub const Props = struct { on: *const bool, boxes: *const [2]style.Box, margin: ?f32 };

    const transition: style.Transition = .{
        .properties = .initMany(&.{ .opacity, .background, .border_color, .radius }),
        .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } },
    };

    pub fn render(_: *Mover, ui: *Ui, props: Props) !void {
        var look = props.boxes[@intFromBool(props.on.*)];
        look.id = .named("box");
        look.width = .{ .fixed = 40 };
        look.height = .{ .fixed = 40 };
        look.opacity = if (props.on.*) 0.2 else 0.8;
        look.transition = &transition;
        const box = ui.open(look);
        defer ui.close(box);
        if (props.margin) |margin| ui.close(ui.open(.{ .width = .fill, .height = .fill, .margin = .all(margin), .background = .rgb(0x0000ff), .hover = .{ .background = .rgb(0x000080) } }));
    }
};

test "a fade becomes one picture in the frame that brings a part over another, and moves the rest in its records" {
    const red: Color = .rgb(0xff0000);
    const lime: Color = .rgb(0x00ff00);
    const cases = [_]struct { [2]style.Box, ?f32, bool }{
        // A background and a border that did not show, and corners whose curve
        // reaches the box inside.
        .{ .{ .{}, .{ .background = red } }, 0, true },
        .{ .{ .{ .border = .{ .widths = .all(4) } }, .{ .border = .{ .widths = .all(4), .color = red } } }, -4, true },
        .{ .{ .{ .border = .{ .widths = .all(4), .color = red } }, .{ .border = .{ .widths = .all(4), .color = red }, .radius = .all(20) } }, 0, true },
        .{ .{ .{ .border = .{ .widths = .all(4), .color = red } }, .{ .border = .{ .widths = .all(4), .color = lime } } }, 0, false },
        .{ .{ .{ .background = red }, .{ .background = lime } }, null, false },
        .{ .{ .{}, .{ .background = lime } }, null, false },
    };
    for (&cases, 0..) |*case, at| {
        const boxes, const margin, const is_whole = case.*;
        errdefer std.debug.print("case {d}\n", .{at});
        var on = false;
        var window: Window = try .init(testing.allocator, testing.io, Mover, .{ .on = &on, .boxes = &boxes, .margin = margin }, .{ .size = .{ .w = 80, .h = 80 } });
        defer window.deinit();
        try window.frame();
        on = true;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(0, groupsOf(&window));
        var paints: usize = 0;
        for (1..10) |step| {
            try window.runTimers(.fromNanoseconds(@as(i96, step) * 100 * std.time.ns_per_ms));
            try window.runFrameTimers();
            try window.frame();
            paints += window.core.stats.segments_painted;
        }
        try testing.expectEqual(@intFromBool(is_whole), groupsOf(&window));
        try testing.expectEqual(@intFromBool(is_whole), paints);
    }
}

/// How `window` draws its whole scene anew.
fn drawAnew(window: *const Window) ![]u8 {
    const renderer = &window.renderer;
    var anew: Software.Renderer = try .init(testing.allocator, testing.io, .headless, renderer.size);
    defer anew.deinit();
    try anew.draw(&window.core.scene);
    return testing.allocator.dupe(u8, anew.pixels());
}

test "each frame of a fade draws what a whole new one does, inside another group, with a backdrop filter and with a filter" {
    const sheets = [_][]const u8{
        ".box { background: red; opacity: 0.8; transition: opacity 1s linear } .box:hover { opacity: 0.2 } .first { background: blue }",
        ".box { background: red; filter: grayscale(0.5) } .first { background: blue; border: 4px solid lime; opacity: 0.8; transition: opacity 1s linear } .first:hover { opacity: 0.2 }",
        ".box { background: #ff000080; backdrop-filter: invert(1); opacity: 0.8; transition: opacity 1s linear } .box:hover { opacity: 0.2 } .first { background: blue }",
        ".box { background: #ff000080; backdrop-filter: invert(1); filter: grayscale(0.5); opacity: 0.8; transition: opacity 1s linear } .box:hover { opacity: 0.2 } .first { background: blue }",
    };
    for (sheets) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        // Only the window's own renderer has its glyphs.
        var window = try open(sheet, "");
        defer window.deinit();
        try window.dispatch(.{ .pointer_move = .{ .x = 30, .y = 50 } });
        var last: Color = white;
        for (1..12) |step| {
            try window.runTimers(.fromNanoseconds(@as(i96, step) * 100 * std.time.ns_per_ms));
            try window.runFrameTimers();
            const generation = window.core.scene.segments.items[0].generation;
            try window.frame();
            if (step > 2) try testing.expectEqual(generation, window.core.scene.segments.items[0].generation);
            const expected = try drawAnew(&window);
            defer testing.allocator.free(expected);
            try testing.expectEqualSlices(u8, expected, window.renderer.pixels());
            const shown = window.renderer.pixels()[(50 * window.renderer.size[0] + 30) * 4 ..][0..4];
            const color: Color = .{ .r = shown[0], .g = shown[1], .b = shown[2], .a = shown[3] };
            if (step > 2 and step < 10) try testing.expect(!std.meta.eql(last, color));
            last = color;
        }
    }
}
