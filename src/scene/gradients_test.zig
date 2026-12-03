//! Tests of what a box's background draws where a transform turns it and
//! where its border's rounded corners clip it, from a window on the
//! software renderer: a radial gradient follows the turn, each layer and
//! the color keep inside the curve of the box `background-clip` names, as
//! css-backgrounds-3 §corner-clipping says, and a plain gradient spans the
//! padding box and starts again under the border, as §background-origin
//! and §background-repeat place an image.
//!
//! Modelled on `../software/paint_test.zig`, which declares one element and
//! reads the pixels the renderer drew, and on `shadows_test.zig` for the
//! warm frame.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const TestWindow = @import("../testing.zig").Window;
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
const slate: Color = .rgb(0x1e293b);
/// A border that shows what is under it, as a glass card's does.
const see_through: Color = .rgba(0x0f172a66);

/// A view of one element, declared from `box`, inside `under`.
const One = struct {
    pub const Props = struct {
        box: *const style.Box,
        under: style.Box = .{ .width = .fill, .height = .fill },
    };

    pub fn render(_: *One, ui: *Ui, props: Props) !void {
        const root = ui.open(props.under);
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

fn draw(props: One.Props, size: geometry.Size) !Drawn {
    var drawn: Drawn = .{ .window = try .init(testing.allocator, testing.io, One, props, .{ .size = size }) };
    errdefer drawn.window.deinit();
    drawn.window.core.scene.background = white;
    try drawn.window.frame();
    return drawn;
}

test "a radial gradient in a turned box is brightest at the box's center and fades toward its sides" {
    // css-images-3 §radial-gradients: `closest-side` reaches the nearer
    // side along each axis of the box, which the turn carries with it.
    const glint = [_]style.Background{.{ .image = .{ .radial = .{ .extent = .closest_side, .stops = &.{ .{ .color = white }, .{ .color = .rgba(0xffffff00) } } } } }};
    const box: style.Box = .{ .width = .{ .fixed = 140 }, .height = .{ .fixed = 60 }, .backgrounds = &glint, .transform = .rotationZ(-10.0 * std.math.pi / 180.0) };
    var drawn = try draw(.{ .box = &box, .under = .{ .width = .fill, .height = .fill, .padding = .all(30), .background = slate } }, .{ .w = 200, .h = 120 });
    defer drawn.deinit();
    // The center of the box, at 100, 60, takes the first stop.
    try drawn.expect(100, 60, white, 6);
    // Half way to the near side along the turned short axis, the gradient
    // is half way, half white over the page, and half way to the far side
    // along the turned long axis it is as bright.
    const turn = -10.0 * std.math.pi / 180.0;
    const across = drawn.at(@intFromFloat(@round(100 - 15 * @sin(turn))), @intFromFloat(@round(60 + 15 * @cos(turn))));
    const along = drawn.at(@intFromFloat(@round(100 + 35 * @cos(turn))), @intFromFloat(@round(60 + 35 * @sin(turn))));
    for ([_]Color{ across, along }) |color| {
        try testing.expect(color.r > 0x7a and color.r < 0xa2);
    }
    try testing.expect(@max(across.r, along.r) - @min(across.r, along.r) < 12);
    // Past the near side, nothing of the gradient is left.
    try drawn.expect(@intFromFloat(@round(100 - 29 * @sin(turn))), @intFromFloat(@round(60 + 29 * @cos(turn))), slate, 16);
}

test "a layer under a border that shows through stays inside the border box's rounded corners" {
    // css-backgrounds-3 §corner-clipping: the layer, clipped to the border
    // box by default, takes its outer curve, though its tiles start at the
    // padding box and those under the border are smaller than the radius.
    const fill = [_]style.Background{.{ .image = .{ .linear = .{ .stops = &.{ .{ .color = red }, .{ .color = red } } } } }};
    const box: style.Box = .{
        .width = .{ .fixed = 80 },
        .height = .{ .fixed = 80 },
        .border = .{ .widths = .all(12), .color = see_through },
        .radius = .all(30),
        .backgrounds = &fill,
    };
    var drawn = try draw(.{ .box = &box }, .{ .w = 100, .h = 100 });
    defer drawn.deinit();
    // Each corner pixel lies outside the curve, which is 39.6 pixels from
    // the center of its circle against a radius of 30.
    for ([_][2]usize{ .{ 2, 2 }, .{ 77, 2 }, .{ 77, 77 }, .{ 2, 77 } }) |corner| {
        try drawn.expect(corner[0], corner[1], white, 3);
    }
    // The middle of a side shows the layer under the border.
    // The layer under the border, 40% of 0f172a and 60% of red.
    const under: Color = .rgb(0x9f0911);
    try drawn.expect(40, 4, under, 3);
    try drawn.expect(4, 40, under, 3);
}

test "an element's color takes the box that its bottom layer's background-clip names" {
    // css-backgrounds-3 §background-color: the color is clipped as the
    // bottom layer is, here to the padding box, so the border shows the
    // page under it.
    const veil = [_]style.Background{.{ .image = .{ .linear = .{ .stops = &.{ .{ .color = .rgba(0xffffff99) }, .{ .color = .rgba(0xffffff00) } } } }, .clip = .padding_box }};
    const box: style.Box = .{
        .width = .{ .fixed = 80 },
        .height = .{ .fixed = 80 },
        .border = .{ .widths = .all(12), .color = see_through },
        .radius = .all(30),
        .background = .rgb(0x7c3aed),
        .backgrounds = &veil,
    };
    var drawn = try draw(.{ .box = &box }, .{ .w = 100, .h = 100 });
    defer drawn.deinit();
    // The border over white, 40% of 0f172a and 60% of white.
    const border_over_page: Color = .rgb(0x9fa2aa);
    try drawn.expect(40, 5, border_over_page, 3);
    try drawn.expect(5, 40, border_over_page, 3);
    // The bottom of the padding box shows the color, which the veil has
    // faded to nothing over.
    try drawn.expect(40, 66, .rgb(0x7c3aed), 4);
}

test "a plain gradient spans what the border surrounds and starts again under the border" {
    // css-backgrounds-3 §background-origin: the gradient is placed in the
    // padding box, 80 pixels wide here, and §background-repeat repeats it
    // into the border. A border with no color shows it there.
    const box: style.Box = .{
        .width = .{ .fixed = 100 },
        .height = .{ .fixed = 20 },
        .border = .{ .widths = .{ .left = 10, .right = 10 }, .color = .transparent },
        .gradient = .{ .angle = 90, .from = red, .to = blue },
    };
    var drawn = try draw(.{ .box = &box }, .{ .w = 100, .h = 20 });
    defer drawn.deinit();
    // At a pixel's center x + 0.5 the gradient is at (x + 0.5 - 10) / 80
    // of its line in the padding box, and a tile further on under the
    // border.
    try drawn.expect(10, 10, .rgb(0xfd0002), 3);
    try drawn.expect(89, 10, .rgb(0x0200fd), 3);
    try drawn.expect(95, 10, .rgb(0xed0012), 3);
    try drawn.expect(5, 10, .rgb(0x0e00f1), 3);
}

/// Rounded boxes with a thick border, whose layers start at the padding
/// box and are clipped to each box `background-clip` names, so that their
/// tiles split at the corners.
const Clipped = struct {
    pub const Props = struct {};

    pub fn render(_: *Clipped, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 8 });
        defer ui.close(page);
        const fill = style.paint.Image{ .linear = .{ .stops = &.{ .{ .color = red }, .{ .color = blue } } } };
        const cases = comptime [_][1]style.Background{
            .{.{ .image = fill }},
            .{.{ .image = fill, .clip = .padding_box }},
            .{.{ .image = fill, .clip = .content_box }},
        };
        inline for (&cases) |*layers| {
            ui.close(ui.open(.{
                .width = .{ .fixed = 80 },
                .height = .{ .fixed = 60 },
                .padding = .all(6),
                .border = .{ .widths = .all(12), .color = see_through },
                .radius = .all(30),
                .background = slate,
                .backgrounds = layers,
            }));
        }
    }
};

test "a warm frame with layers split at rounded corners allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Clipped, .{}, .{ .size = .{ .w = 280, .h = 80 } });
    defer window.deinit();
    try window.frame();
    for (0..2) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
