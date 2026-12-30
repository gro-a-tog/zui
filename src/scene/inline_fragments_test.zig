//! Tests of an inline box that lines cut, read from the pixels of the
//! software renderer.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const bidi = @import("../text/bidi.zig");
const Ui = @import("../Ui.zig");
const clamp_test = @import("../text/clamp_test.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const width = 80;
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);
const white: Color = .rgb(0xffffff);

/// A paragraph 40 wide at (10, 10), whose lines are 20 high and whose
/// letters are 10 wide, of one inline box: four letters stand on its first
/// line and two on its second.
const Broken = struct {
    pub const Props = struct { box: *const style.Box, renders: *u32, direction: bidi.Direction = .left_to_right };

    pub fn render(_: *Broken, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(10) });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 40 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleDirection(props.direction);
        const box = ui.open(props.box.*);
        defer ui.close(box);
        ui.write("aaaa bb", .{ .size = 20, .line_height = 20, .color = .transparent });
    }
};

fn open(gpa: std.mem.Allocator, box: *const style.Box, renders: *u32) !Window {
    return openOf(gpa, .{ .box = box, .renders = renders });
}

fn openOf(gpa: std.mem.Allocator, props: Broken.Props) !Window {
    var window: Window = try .init(gpa, testing.io, Broken, props, .{ .size = .{ .w = width, .h = 60 } });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

fn at(window: *const Window, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

const ramp = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = .rgb(0x000000) }, .{ .color = .rgb(0xf0f0f0) } } } } }};

test "the background of a broken inline box goes on from one line to the next (css-break-3 §5.4)" {
    var renders: u32 = 0;
    var window = try open(testing.allocator, &.{ .backgrounds = &ramp }, &renders);
    defer window.deinit();
    // The box is 60 long, so its image gains 4 at each pixel.
    for ([_]struct { usize, usize, f32 }{ .{ 10, 20, 0 }, .{ 49, 20, 39 }, .{ 10, 40, 40 }, .{ 29, 40, 59 } }) |case| {
        const x, const y, const along = case;
        try testing.expectApproxEqAbs((along + 0.5) * 4, @as(f32, @floatFromInt(at(&window, x, y).r)), 1.5);
    }
    try testing.expectEqual(white, at(&window, 50, 20));
    try testing.expectEqual(white, at(&window, 30, 40));
}

test "a broken inline box that reads right to left goes on from the right end of its background (css-break-3 §5.4)" {
    var renders: u32 = 0;
    var window = try openOf(testing.allocator, .{ .box = &.{ .backgrounds = &ramp }, .renders = &renders, .direction = .right_to_left });
    defer window.deinit();
    for ([_]struct { usize, usize, f32 }{ .{ 10, 20, 20 }, .{ 49, 20, 59 }, .{ 30, 40, 0 }, .{ 49, 40, 19 } }) |case| {
        const x, const y, const along = case;
        try testing.expectApproxEqAbs((along + 0.5) * 4, @as(f32, @floatFromInt(at(&window, x, y).r)), 1.5);
    }
    try testing.expectEqual(white, at(&window, 28, 40));
}

test "a shadow of a broken inline box stands past the edges that are its own" {
    var renders: u32 = 0;
    var window = try open(testing.allocator, &.{ .background = blue, .shadow = .{ .offset = .{ .x = 0, .y = 0 }, .spread = 4, .color = red }, .more_shadows = &.{ .list = &.{.{ .offset = .{}, .blur = 0, .spread = 2, .color = red }} } }, &renders);
    defer window.deinit();
    try testing.expectEqual(red, at(&window, 7, 20));
    try testing.expectEqual(white, at(&window, 51, 20));
    try testing.expectEqual(white, at(&window, 8, 45));
    try testing.expectEqual(red, at(&window, 32, 45));
    try testing.expectEqual(red, at(&window, 20, 52));
}

test "each fragment of a broken inline box has an outline of its own, closed where the line cut it" {
    var renders: u32 = 0;
    var window = try open(testing.allocator, &.{ .outline = &.{ .width = 2, .color = red } }, &renders);
    defer window.deinit();
    for ([_]struct { usize, usize, Color }{ .{ 9, 20, red }, .{ 11, 20, white }, .{ 49, 20, white }, .{ 51, 20, red }, .{ 9, 40, red }, .{ 11, 40, white }, .{ 31, 40, red } }) |case| {
        const x, const y, const color = case;
        try testing.expectEqual(color, at(&window, x, y));
    }
}

test "the mask of a broken inline box goes on from one line to the next" {
    var renders: u32 = 0;
    const half: style.Images = .{ .mask = &.{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = red, .at = .share(0.5) }, .{ .color = .transparent, .at = .share(0.5) } } } } }} };
    var window = try open(testing.allocator, &.{ .background = blue, .images = &half }, &renders);
    defer window.deinit();
    try testing.expectEqual(blue, at(&window, 10, 20));
    try testing.expectEqual(blue, at(&window, 38, 20));
    try testing.expectEqual(white, at(&window, 41, 20));
    try testing.expectEqual(white, at(&window, 12, 40));
}

test "the mask of an inline box that a block breaks goes on over the block (css-masking-1 §mask-image)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(10) });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .width = .{ .fixed = 40 } }, .{});
            defer ui.closeParagraph(p);
            const half: style.Images = comptime .{ .mask = &.{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = red, .at = .share(0.5) }, .{ .color = .transparent, .at = .share(0.5) } } } } }} };
            const box = ui.open(.{ .background = blue, .images = comptime &half });
            defer ui.close(box);
            ui.write("aa", .{ .size = 20, .line_height = 20, .color = .transparent });
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .background = blue }));
            ui.write("aa", .{ .size = 20, .line_height = 20, .color = .transparent });
        }
    };
    var window: Window = try .init(testing.allocator, testing.io, Page, .{}, .{ .size = .{ .w = width, .h = 80 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    // The box is 80 long: 20 on the first line, the 40 of the block, and 20 on
    // the last line.
    for ([_]struct { usize, usize, Color }{ .{ 11, 20, blue }, .{ 28, 20, blue }, .{ 11, 40, blue }, .{ 28, 40, blue }, .{ 31, 40, white }, .{ 48, 40, white }, .{ 11, 60, white } }) |case| {
        const x, const y, const color = case;
        errdefer std.debug.print("at {d}, {d}\n", .{ x, y });
        try testing.expectEqual(color, at(&window, x, y));
    }
}

test "each fragment of a broken inline box that is cloned paints as a box of its own (css-break-3 §5.4)" {
    const framed: style.Images = .{ .border = .{ .source = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = blue }, .{ .color = blue } } } }, .slice = @splat(.pixels(1)), .width = @splat(.{ .length = .pixels(2) }) } };
    for ([_]style.Lengths{ .{}, .{ .columns = .{ .box_decoration_break = .clone } } }, [_]Color{ white, blue }) |lengths, cut_edge| {
        var renders: u32 = 0;
        var window = try open(testing.allocator, &.{ .images = &framed, .lengths = &lengths }, &renders);
        defer window.deinit();
        for ([_]struct { usize, usize, Color }{ .{ 10, 20, blue }, .{ 15, 20, white }, .{ 49, 20, cut_edge }, .{ 10, 40, cut_edge }, .{ 15, 40, white }, .{ 29, 40, blue } }) |case| {
            const x, const y, const color = case;
            try testing.expectEqual(color, at(&window, x, y));
        }
        // A border of a color alone takes the same edges, and each line of the
        // cloned box has room for both of them.
        var plain = try open(testing.allocator, &.{ .border = .{ .widths = .all(2), .color = blue }, .lengths = &lengths }, &renders);
        defer plain.deinit();
        try testing.expectEqual(cut_edge, at(&plain, 53, 20));
        try testing.expectEqual(cut_edge, at(&plain, 10, 40));
    }
}

test "a look repaints every fragment of a broken inline box, and a steady frame allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var renders: u32 = 0;
    var window = try open(failing.allocator(), &.{ .background = blue, .more_shadows = &.{ .list = &.{.{ .offset = .{}, .spread = 2, .color = white }} }, .hover = .{ .background = red } }, &renders);
    defer window.deinit();
    for ([_]Color{ red, blue }, [_]geometry.Point{ .{ .x = 20, .y = 20 }, .{ .x = 70, .y = 50 } }) |color, pointer| {
        const before = renders;
        try window.dispatch(.{ .pointer_move = pointer });
        try window.frame();
        try testing.expectEqual(before, renders);
        try testing.expectEqual(color, at(&window, 30, 20));
        try testing.expectEqual(color, at(&window, 20, 40));
    }
    for (0..3) |_| {
        window.invalidate();
        try window.frame();
    }
    const before = failing.allocations + failing.resize_index;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before, failing.allocations + failing.resize_index);
}

/// A window on a paragraph, 10 from each edge, of one inline box of class `b`
/// around `written`, under `sheet`, whose letters are 10 wide.
fn openSheet(comptime written: []const u8, comptime sheet: []const u8) !Window {
    return openItems(&.{ .{ .paragraph = "c" }, .{ .inside = "b" }, .{ .text = written }, .close, .close }, sheet);
}

/// `openSheet` for a page of `items`, whose paragraph is of class `c`.
fn openItems(comptime items: []const clamp_test.Item, comptime sheet: []const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, clamp_test.Page(items), .{}, .{ .sheet = ".c { padding: 10px; width: 80px; font-size: 20px; line-height: 20px; color: transparent; white-space: pre-line } " ++ sheet, .size = .{ .w = width, .h = 60 } });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

test "a broken inline box that reads right to left starts at the right of its first line (css-break-3 §5.4)" {
    var window = try openSheet("aaaa\nbb", ".c { direction: rtl } .b { background-image: linear-gradient(90deg, #000000, #f0f0f0); box-shadow: 0 0 0 4px #ff0000 }");
    defer window.deinit();
    for ([_]struct { usize, usize, f32 }{ .{ 30, 20, 20 }, .{ 69, 20, 59 }, .{ 50, 40, 0 }, .{ 69, 40, 19 } }) |case| {
        const x, const y, const along = case;
        try testing.expectApproxEqAbs((along + 0.5) * 4, @as(f32, @floatFromInt(at(&window, x, y).g)), 1.5);
    }
    for ([_]struct { usize, usize, Color }{ .{ 28, 20, white }, .{ 71, 20, red }, .{ 48, 45, red }, .{ 71, 45, white } }) |case| {
        const x, const y, const color = case;
        try testing.expectEqual(color, at(&window, x, y));
    }
}

test "the fragments of a broken inline box go where its relative offset takes it (CSS 2.2 §9.4.3)" {
    var window = try openSheet("aa\nbb", ".b { position: relative; left: 30px; top: 5px; background-color: #0000ff; box-shadow: 0 0 0 2px #ff0000 }");
    defer window.deinit();
    for ([_]struct { usize, usize, Color }{ .{ 15, 20, white }, .{ 45, 20, blue }, .{ 39, 20, red }, .{ 61, 20, white }, .{ 45, 45, blue }, .{ 61, 45, red } }) |case| {
        const x, const y, const color = case;
        try testing.expectEqual(color, at(&window, x, y));
    }
}

test "each part of an inline box that bidi reordering cuts on one line has its shadow (css-writing-modes-4 §2.4.5)" {
    const items: []const clamp_test.Item = &.{ .{ .paragraph = "c" }, .{ .inside = "b" }, .{ .text = "a\u{5d0}" }, .close, .{ .text = "\u{5d1}b" }, .close };
    var window = try openItems(items, ".b { box-shadow: 0 0 0 4px #ff0000 }");
    defer window.deinit();
    // The letters are a, bet, alef and b.
    for ([_]struct { usize, usize, Color }{ .{ 8, 20, red }, .{ 15, 8, red }, .{ 25, 8, white }, .{ 35, 8, red }, .{ 42, 20, red }, .{ 45, 8, white } }) |case| {
        const x, const y, const color = case;
        try testing.expectEqual(color, at(&window, x, y));
    }
}

test "an inline box that goes on past a clamp has no end on its last line" {
    inline for (.{ "", ".b { border-radius: 4px }" }) |corners| {
        var window = try openSheet("aa\nbb", ".c { line-clamp: 1 } .b { border: 2px solid #0000ff; box-shadow: 0 0 0 4px #ff0000 }" ++ corners);
        defer window.deinit();
        for ([_]struct { usize, usize, Color }{ .{ 7, 20, red }, .{ 11, 20, blue }, .{ 20, 20, white }, .{ 31, 20, white }, .{ 33, 20, white }, .{ 31, 6, red }, .{ 31, 9, blue } }) |case| {
            const x, const y, const color = case;
            try testing.expectEqual(color, at(&window, x, y));
        }
    }
}

test "a cloned inline box that text-overflow cuts has no end on that line, and both edges on the next" {
    inline for (.{ "", ".b { box-shadow: 0 0 0 2px #ff0000 }" }, .{ white, red }) |shadow, around| {
        var window = try openSheet("aaaaaa\nbb", ".c { white-space: pre; width: 68px; overflow: hidden; text-overflow: ellipsis } .b { box-decoration-break: clone; border: 2px solid #0000ff } " ++ shadow);
        defer window.deinit();
        for ([_]struct { usize, usize, Color }{ .{ 9, 20, around }, .{ 11, 20, blue }, .{ 39, 20, white }, .{ 41, 20, white }, .{ 43, 20, white }, .{ 9, 45, around }, .{ 11, 45, blue }, .{ 33, 45, blue }, .{ 35, 45, around } }) |case| {
            const x, const y, const color = case;
            try testing.expectEqual(color, at(&window, x, y));
        }
    }
}

/// An inline box of class `b` around `written`.
fn boxed(comptime written: []const u8) []const clamp_test.Item {
    return &.{ .{ .inside = "b" }, .{ .text = written }, .close };
}

/// Lines of which `boxed` holds all, and ones of which it holds the third.
const held = [_][]const clamp_test.Item{
    boxed("aaaa\nbb\nccc\nd"),
    [_]clamp_test.Item{.{ .text = "aaaa\nbb\n" }} ++ boxed("ccc") ++ [_]clamp_test.Item{.{ .text = "\nd" }},
};

/// Four lines, on the first of which `boxed` stands whole.
const tall = boxed("aa") ++ [_]clamp_test.Item{.{ .text = "\n\n\nb" }};

/// A paragraph of class `c` that holds `inside`, whose lines are 20 high, after
/// a block of class `before`. The page around them has two
/// columns 40 high where `are_cut`, and none where not.
fn openLines(gpa: std.mem.Allocator, comptime inside: []const clamp_test.Item, comptime sheet: []const u8, comptime are_cut: bool) !Window {
    const items: []const clamp_test.Item = [_]clamp_test.Item{ .{ .block = "page" }, .{ .block = "before" }, .close, .{ .paragraph = "c" } } ++ inside ++ [_]clamp_test.Item{ .close, .close };
    const page = if (are_cut) ".page { width: 180px; height: 40px; columns: 2; column-gap: 20px; column-fill: auto } " else ".page { width: 80px } ";
    const lines = page ++ ".c { orphans: 1; widows: 1; font-size: 20px; line-height: 20px; color: transparent; white-space: pre-line } ";
    var window: Window = try .init(gpa, testing.io, clamp_test.Page(items), .{}, .{ .sheet = lines ++ sheet, .size = .{ .w = 180, .h = 110 } });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

/// The bytes of the 80 pixels from (`x`, `y`) to the right.
fn rowOf(window: *const Window, x: usize, y: usize) []const u8 {
    return window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0 .. 80 * 4];
}

test "an inline box paints in the columns that take its lines what it paints on lines that none takes (css-break-3 §5.4)" {
    inline for (.{
        "background-color: #0000ff",
        "background-image: linear-gradient(90deg, #000000, #f0f0f0)",
        "background-color: #0000ff; box-shadow: 0 0 0 4px #ff0000",
        "background-color: #0000ff; outline: 2px solid #ff0000",
        "background-color: #0000ff; border: solid #ff0000; border-width: 0 3px",
        "background-color: #0000ff; border-radius: 6px",
        "background-color: #0000ff; box-decoration-break: clone; border-radius: 6px; padding: 0 3px",
        "background-color: #0000ff; opacity: 0.5",
        "background-color: #0000ff; mask-image: linear-gradient(90deg, #000 50%, transparent 50%)",
        "background-image: linear-gradient(90deg, #ff0000, #0000ff); background-clip: text",
        "background-color: #0000ff; position: relative; left: 7px; top: 3px",
        "color: #ff0000; text-decoration: underline",
        "color: #0000ff; text-shadow: 2px 2px #ff0000",
    }) |declared| {
        errdefer std.debug.print("with {s}\n", .{declared});
        const sheet = ".page { height: 60px } .before { height: 20px } .b { " ++ declared ++ " }";
        inline for (held) |inside| {
            var whole = try openLines(testing.allocator, inside, sheet, false);
            defer whole.deinit();
            var cut = try openLines(testing.allocator, inside, sheet, true);
            defer cut.deinit();
            var is_painted = false;
            // What a line paints past its own edges goes over the break in one of them alone.
            for (0..2, [_]usize{ 60, 40 }) |column, end| for (5..end - 5) |y| {
                const expected = rowOf(&whole, 0, 60 * column + y);
                errdefer std.debug.print("in row {d} of column {d}\n", .{ y, column });
                try testing.expectEqualSlices(u8, expected, rowOf(&cut, 100 * column, y));
                is_painted = is_painted or !std.mem.allEqual(u8, expected, 255);
            };
            try testing.expect(is_painted);
        }
    }
}

test "what an inline box paints far from its line stays with the column of that line (css-break-3 §5.4)" {
    inline for (comptime .{
        // The second line, whose shadow falls below the first column.
        .{ boxed("\naa\n\nb"), ".b { color: #0000ff; text-shadow: 0 20px #ff0000 }" },
        .{ boxed("\naa\n\nb"), ".b { color: #0000ff; text-shadow: 0 20px 4px #ff0000 }" },
        .{ boxed("\naa\n\nb"), ".b { box-shadow: 0 20px #ff0000 }" },
        // The first line, whose background reaches below both.
        .{ tall, ".b { background-color: #ff0000; padding-bottom: 90px }" },
        .{ tall, ".b { background-image: linear-gradient(#ff0000, #ff0000); padding-bottom: 90px }" },
        .{ tall, ".b { background-color: #ff0000; mask-image: linear-gradient(#000 50%, transparent 50%); padding-bottom: 90px }" },
        // A block among the lines has the mask look for the blocks that it goes on over.
        .{ tall ++ [_]clamp_test.Item{ .{ .block = "before" }, .close }, ".b { background-color: #ff0000; mask-image: linear-gradient(#000 50%, transparent 50%); padding-bottom: 90px }" },
    }) |case| {
        errdefer std.debug.print("with {s}\n", .{case[1]});
        var window = try openLines(testing.allocator, case[0], case[1], true);
        defer window.deinit();
        for ([_]struct { usize, usize, bool }{ .{ 10, 50, true }, .{ 5, 50, true }, .{ 110, 10, false }, .{ 105, 5, false } }) |spot| {
            const x, const y, const is_red = spot;
            errdefer std.debug.print("at {d}, {d}\n", .{ x, y });
            const color = at(&window, x, y);
            try testing.expectEqual(is_red, color.r > color.g);
        }
    }
}

test "the lines of a paragraph that starts at half a pixel stand on whole ones in each column (css-break-3 §5.1)" {
    const sheet = ".page { height: 46px } .b { color: #ff0000; background-color: #0000ff; text-decoration: underline } ";
    inline for (held, .{ true, false }) |inside, is_first_held| {
        var whole = try openLines(testing.allocator, inside, sheet ++ ".c { margin-top: 6px }", true);
        defer whole.deinit();
        var between = try openLines(testing.allocator, inside, sheet ++ ".c { margin-top: 5.5px }", true);
        defer between.deinit();
        for ([_]struct { usize, usize, bool }{ .{ 5, 5, false }, .{ 5, 6, is_first_held }, .{ 105, 0, true }, .{ 105, 19, true }, .{ 105, 40, false } }) |spot| {
            const x, const y, const is_painted = spot;
            errdefer std.debug.print("at {d}, {d}\n", .{ x, y });
            try testing.expectEqual(is_painted, !std.meta.eql(at(&whole, x, y), white));
        }
        try testing.expectEqualSlices(u8, whole.renderer.pixels(), between.renderer.pixels());
    }
}

test "a look repaints an inline box in each column that takes its lines, and a steady frame allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try openLines(failing.allocator(), held[0], ".b { background-color: #0000ff } .b:hover { background-color: #ff0000 }", true);
    defer window.deinit();
    for ([_]Color{ red, blue }, [_]geometry.Point{ .{ .x = 110, .y = 10 }, .{ .x = 60, .y = 60 } }) |color, pointer| {
        try window.dispatch(.{ .pointer_move = pointer });
        try window.frame();
        for ([_][2]usize{ .{ 35, 10 }, .{ 15, 30 }, .{ 125, 10 }, .{ 105, 30 } }) |spot| try testing.expectEqual(color, at(&window, spot[0], spot[1]));
        for ([_][2]usize{ .{ 45, 10 }, .{ 25, 30 }, .{ 135, 10 }, .{ 115, 30 } }) |spot| try testing.expectEqual(white, at(&window, spot[0], spot[1]));
    }
    for (0..3) |_| {
        window.invalidate();
        try window.frame();
    }
    const before = failing.allocations + failing.resize_index;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before, failing.allocations + failing.resize_index);
}

test "the pointer is on a tall inline box in the column of its line (css-break-3 §5.4)" {
    var window = try openLines(testing.allocator, tall, ".b { background-color: #0000ff; padding-bottom: 90px } .b:hover { background-color: #ff0000 }", true);
    defer window.deinit();
    for ([_]Color{ red, blue }, [_]geometry.Point{ .{ .x = 10, .y = 30 }, .{ .x = 110, .y = 10 } }) |color, pointer| {
        try window.dispatch(.{ .pointer_move = pointer });
        try window.frame();
        try testing.expectEqual(color, at(&window, 10, 30));
    }
}

/// `Broken` with a block in place of the letters.
const Alone = struct {
    pub const Props = struct { box: *const style.Box };

    pub fn render(_: *Alone, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(10) });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 40 } }, .{});
        defer ui.closeParagraph(p);
        const box = ui.open(props.box.*);
        defer ui.close(box);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 } }));
    }
};

test "an inline box that holds only a block paints nothing (CSS 2.2 §9.2.1.1)" {
    for ([_]style.Box{ .{ .background = red }, .{ .backgrounds = &ramp }, .{ .background = red, .outline = &.{ .width = 2, .color = blue } } }) |box| {
        var window: Window = try .init(testing.allocator, testing.io, Alone, .{ .box = &box }, .{ .size = .{ .w = width, .h = 60 } });
        defer window.deinit();
        window.core.scene.background = white;
        try window.frame();
        for ([_][2]usize{ .{ 11, 11 }, .{ 30, 20 }, .{ 48, 28 }, .{ 9, 20 } }) |point| try testing.expectEqual(white, at(&window, point[0], point[1]));
    }
}
