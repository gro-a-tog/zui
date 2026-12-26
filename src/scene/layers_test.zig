//! Tests of the background color of an element with layers, read from the
//! software renderer: the color takes the clip of the bottom layer, a `none`
//! layer included (css-backgrounds-3 §background-color), and a look over such
//! an element paints it in the boxes its first paint used.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const violet: Color = .rgb(0x7c3aed);
/// A border that shows what is under it, as a glass card's does.
const see_through: Color = .rgba(0x0f172a66);
/// That border over the white page: 40% of 0f172a and 60% of white.
const border_over_page: Color = .rgb(0x9fa2aa);
/// That border over the violet color.
const border_over_violet: Color = .rgb(0x502c9f);

/// A view of one element, declared from `box`, inside a white page.
const One = struct {
    pub const Props = struct {
        box: *const style.Box,
    };

    pub fn render(_: *One, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(root);
        ui.close(ui.open(props.box.*));
    }
};

const Drawn = struct {
    window: Window,

    fn deinit(drawn: *Drawn) void {
        drawn.window.deinit();
    }

    fn at(drawn: *const Drawn, x: usize, y: usize) Color {
        const renderer = &drawn.window.renderer;
        const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
        return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
    }

    fn expect(drawn: *const Drawn, x: usize, y: usize, expected: Color, tolerance: u8) !void {
        const actual = drawn.at(x, y);
        const pairs = [_][2]u8{ .{ expected.r, actual.r }, .{ expected.g, actual.g }, .{ expected.b, actual.b }, .{ expected.a, actual.a } };
        for (pairs) |pair| {
            if (@max(pair[0], pair[1]) - @min(pair[0], pair[1]) > tolerance) {
                std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, expected, actual });
                return error.TestExpectedEqual;
            }
        }
    }
};

fn draw(box: *const style.Box, sheet: ?[]const u8) !Drawn {
    var drawn: Drawn = .{ .window = try .init(testing.allocator, testing.io, One, .{ .box = box }, .{ .size = .{ .w = 100, .h = 100 }, .sheet = sheet }) };
    errdefer drawn.window.deinit();
    drawn.window.core.scene.background = white;
    try drawn.window.frame();
    return drawn;
}

/// A box 80 pixels square at 10, 10 with a border 12 wide that shows what
/// is under it and a padding of 8 inside that, whose color the sheet's
/// class `classes` clips.
fn veiled(comptime classes: []const []const u8) style.Box {
    return comptime box: {
        var atoms: [classes.len]Tape.Class = undefined;
        for (classes, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :box .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .classes = &final };
    };
}

const veils =
    \\.card { padding: 8px; border: 12px solid #0f172a66; background-color: #7c3aed }
    \\.padding { background-image: none; background-clip: padding-box }
    \\.content { background-image: none; background-clip: content-box }
    \\.short { background: #7c3aed padding-box }
    \\.below { background-image: linear-gradient(#ffffff00, #ffffff00), none; background-clip: border-box, padding-box }
;

test "a color with no image takes the clip of its bottom layer of none" {
    // css-backgrounds-3 §background-color: the color is clipped as the
    // bottom layer is, and `none` is a layer with a clip of its own.
    const declared: style.Box = .{
        .width = .{ .fixed = 80 },
        .height = .{ .fixed = 80 },
        .padding = .all(8),
        .border = .{ .widths = .all(12), .color = see_through },
        .background = violet,
        .backgrounds = &.{.{ .image = .none, .clip = .padding_box }},
    };
    const boxes = [_]style.Box{ declared, veiled(&.{ "card", "padding" }), veiled(&.{ "card", "short" }), veiled(&.{ "card", "below" }) };
    for (&boxes, 0..) |*box, i| {
        errdefer std.debug.print("box {d}\n", .{i});
        var drawn = try draw(box, veils);
        defer drawn.deinit();
        try drawn.expect(50, 15, border_over_page, 3);
        try drawn.expect(15, 50, border_over_page, 3);
        try drawn.expect(50, 25, violet, 0);
        try drawn.expect(50, 50, violet, 0);
    }

    var content = try draw(&veiled(&.{ "card", "content" }), veils);
    defer content.deinit();
    try content.expect(50, 15, border_over_page, 3);
    try content.expect(50, 25, white, 0);
    try content.expect(50, 35, violet, 0);

    var plain = try draw(&veiled(&.{"card"}), veils);
    defer plain.deinit();
    try plain.expect(50, 15, border_over_violet, 3);
}

test "the color shows through what a gradient of two colors leaves of it (css-backgrounds-3 §background-color)" {
    const veil =
        \\.card { width: 80px; height: 80px; background-color: #7c3aed }
        \\.clear { background-image: linear-gradient(transparent, transparent) }
        \\.half { background-image: linear-gradient(#ffffff80, #ffffff80) }
        \\.fade { background-image: linear-gradient(90deg, #ffffff, transparent) }
    ;
    var clear = try draw(&.{ .classes = comptime &.{ .fromName("card"), .fromName("clear") } }, veil);
    defer clear.deinit();
    try clear.expect(50, 50, violet, 0);
    var half = try draw(&.{ .classes = comptime &.{ .fromName("card"), .fromName("half") } }, veil);
    defer half.deinit();
    try half.expect(50, 50, .rgb(0xbe9df6), 1);
    var fade = try draw(&.{ .classes = comptime &.{ .fromName("card"), .fromName("fade") } }, veil);
    defer fade.deinit();
    try fade.expect(10, 50, white, 2);
    try fade.expect(89, 50, violet, 2);
}

/// A box with a layer that the padding box clips, a thick border and round
/// corners, whose hover look gives it `hover`, at rest or under the
/// pointer.
fn layered(rest: style.Look, hover: style.Look) style.Box {
    const veil = comptime [_]style.Background{.{ .image = .{ .linear = .{ .stops = &.{ .{ .color = .rgba(0xffffff99) }, .{ .color = .rgba(0xffffff00) } } } }, .clip = .padding_box }};
    return .{
        .width = .{ .fixed = 80 },
        .height = .{ .fixed = 80 },
        .padding = .all(4),
        .border = .{ .widths = .all(6), .color = rest.border_color.? },
        .radius = .all(16),
        .background = rest.background.?,
        .backgrounds = &veil,
        .hover = hover,
    };
}

test "a look over an element with layers, a border and round corners paints what a first paint of that look does" {
    const rest: style.Look = .{ .background = violet, .border_color = .rgb(0x1e293b) };
    const hovers = [_]style.Look{
        .{ .background = .rgb(0xf97316), .border_color = .rgb(0xdc2626) },
        // A border that shows what is under it moves the color no longer in by a
        // device pixel.
        .{ .background = .rgb(0xf97316), .border_color = see_through },
    };
    for (hovers) |hover| {
        var hovered = try draw(&layered(rest, hover), null);
        defer hovered.deinit();
        try hovered.window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 50 } });
        try hovered.window.frame();
        var first = try draw(&layered(hover, .{}), null);
        defer first.deinit();

        for (0..100) |y| for (0..100) |x| try hovered.expect(x, y, first.at(x, y), 0);
    }
}
