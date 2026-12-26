//! Tests of what `style/paint.zig` draws, against the specifications, read
//! pixel by pixel from the software renderer. The expected numbers are worked
//! out by hand from the rules the comments name.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

/// A view of one element, declared from `box`, over a background of
/// `under` the window's size, with `child` inside it when it has one.
const One = struct {
    pub const Props = struct {
        box: *const style.Box,
        under: ?*const style.Box = null,
        child: ?*const style.Box = null,
    };

    pub fn render(_: *One, ui: *Ui, props: Props) !void {
        const root = ui.open(if (props.under) |under| under.* else .{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const node = ui.open(props.box.*);
        defer ui.close(node);
        if (props.child) |child| ui.close(ui.open(child.*));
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

    fn expect(drawn: *const Drawn, x: usize, y: usize, expected: Color) !void {
        try expectNear(expected, drawn.at(x, y), 2);
    }
};

fn draw(props: One.Props, size: geometry.Size) !Drawn {
    var drawn: Drawn = .{ .window = try .init(testing.allocator, testing.io, One, props, .{ .size = size }) };
    errdefer drawn.window.deinit();
    drawn.window.core.scene.background = .rgb(0xffffff);
    try drawn.window.frame();
    return drawn;
}

fn expectNear(expected: Color, actual: Color, tolerance: u8) !void {
    const pairs = [_][2]u8{ .{ expected.r, actual.r }, .{ expected.g, actual.g }, .{ expected.b, actual.b }, .{ expected.a, actual.a } };
    for (pairs) |pair| {
        const difference = @max(pair[0], pair[1]) - @min(pair[0], pair[1]);
        if (difference > tolerance) {
            std.debug.print("expected {any}, found {any}\n", .{ expected, actual });
            return error.TestExpectedEqual;
        }
    }
}

const white: Color = .rgb(0xffffff);
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);
const green: Color = .rgb(0x00ff00);
const black: Color = .rgb(0x000000);

fn sized(w: f32, h: f32, box: style.Box) style.Box {
    var result = box;
    result.width = .{ .fixed = w };
    result.height = .{ .fixed = h };
    return result;
}

test "a dashed side lays whole dashes at its corners and dashes and gaps three widths long between them" {
    // A top side 100 long and 4 wide: corners of 8, then 84 of pattern 12,
    // seven pieces, which start with a gap after each corner.
    const box = sized(100, 40, .{ .background = white, .border = .{ .widths = .all(4), .color = red, .styles = .all(.dashed) } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 100, .h = 40 });
    defer drawn.deinit();
    try drawn.expect(4, 1, red);
    try drawn.expect(14, 1, white);
    try drawn.expect(26, 1, red);
    try drawn.expect(38, 1, white);
    try drawn.expect(86, 1, white);
    try drawn.expect(96, 1, red);
    try drawn.expect(14, 10, white);
}

test "a dotted side lays dots as long as it is wide, a dot at each corner" {
    const box = sized(40, 20, .{ .background = white, .border = .{ .widths = .all(2), .color = blue, .styles = .all(.dotted) } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 20 });
    defer drawn.deinit();
    try drawn.expect(0, 0, blue);
    try drawn.expect(39, 0, blue);
    // 36 between the corner dots holds 18 pieces of 2, balanced: the dots
    // and the gaps alternate from a gap after the corner.
    try drawn.expect(2, 0, white);
    try drawn.expect(4, 0, blue);
    try drawn.expect(6, 0, white);
}

test "a border turned with its box draws the styles of its sides" {
    // Each pixel of a square turned by a right angle is one of the square
    // that stands as it was declared.
    for ([_]style.BorderStyle{ .dashed, .dotted, .double, .groove, .ridge, .inset, .outset }) |look| {
        errdefer std.debug.print("the style is {t}\n", .{look});
        var box = sized(40, 40, .{ .background = green, .radius = .all(12), .border = .{ .widths = .{ .top = 3, .right = 6, .bottom = 9, .left = 4 }, .color = red, .styles = .all(look) } });
        var standing = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
        defer standing.deinit();
        box.transform = .rotationZ(std.math.pi / 2.0);
        var turned = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
        defer turned.deinit();
        for ([_]usize{ 1, 13, 16, 19, 22, 25, 28, 38 }) |along| {
            for ([_]usize{ 1, 4, 7, 20, 32, 35, 38 }) |across| {
                if (@max(along, 39 - along) > 27 and @max(across, 39 - across) > 27) continue;
                try expectNear(standing.at(along, across), turned.at(39 - across, along), 2);
            }
        }
    }
}

test "a double side draws two lines, a third of its width each, the outer one rounded down and the gap rounded up" {
    // Nine wide: lines 0 to 3 and 6 to 9 from the edge.
    const box = sized(60, 40, .{ .background = white, .border = .{ .widths = .all(9), .color = black, .styles = .all(.double) } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 60, .h = 40 });
    defer drawn.deinit();
    try drawn.expect(30, 1, black);
    try drawn.expect(30, 4, white);
    try drawn.expect(30, 7, black);
    try drawn.expect(30, 10, white);
}

test "an inset border darkens its top and left and lightens its bottom and right, as WebKit shades them" {
    // WebKit's `Color::darkened` scales #808080 by (0.502 - 0.33) / 0.502,
    // and `lightened` by (0.502 + 0.33) / 0.502.
    const gray: Color = .rgb(0x808080);
    const box = sized(40, 40, .{ .background = white, .border = .{ .widths = .all(4), .color = gray, .styles = .all(.inset) } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
    defer drawn.deinit();
    try drawn.expect(20, 1, .rgb(0x2c2c2c));
    try drawn.expect(1, 20, .rgb(0x2c2c2c));
    try drawn.expect(20, 38, .rgb(0xd4d4d4));
    try drawn.expect(38, 20, .rgb(0xd4d4d4));
}

test "a groove draws its outer half as inset and its inner half as outset" {
    const gray: Color = .rgb(0x808080);
    const box = sized(40, 40, .{ .background = white, .border = .{ .widths = .all(8), .color = gray, .styles = .all(.groove) } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
    defer drawn.deinit();
    try drawn.expect(20, 1, .rgb(0x2c2c2c));
    try drawn.expect(20, 6, .rgb(0xd4d4d4));
    try drawn.expect(20, 38, .rgb(0xd4d4d4));
    try drawn.expect(20, 33, .rgb(0x2c2c2c));
}

test "a border with a color for each side draws each side in its color, the left before the top and the bottom on a corner's diagonal" {
    // css-backgrounds-3 §border-color gives each side its own color.
    const gray: Color = .rgb(0x808080);
    const box = sized(40, 40, .{ .background = white, .border = .{ .widths = .all(6), .color = red, .colors = .{ .top = red, .right = green, .bottom = blue, .left = gray } } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
    defer drawn.deinit();
    try drawn.expect(20, 2, red);
    try drawn.expect(37, 20, green);
    try drawn.expect(20, 37, blue);
    try drawn.expect(2, 20, gray);
    try drawn.expect(20, 20, white);
    // On the diagonals the left takes a pixel from the top and the bottom,
    // and they take one from the right, as WebKit draws sides of different
    // colors.
    try drawn.expect(2, 2, gray);
    try drawn.expect(2, 37, gray);
    try drawn.expect(37, 2, red);
    try drawn.expect(37, 37, blue);
}

test "a side beside a transparent one ends in a smooth edge, as the triangle such a border draws has" {
    // A box of no size, 20 by 20 with its border, whose diagonals halve the
    // pixels they cross. Each case shows one side, in the pixel on the edge
    // before it, on it and after it.
    const clear: Color = .transparent;
    const half: Color = .{ .r = 255, .g = 128, .b = 128, .a = 255 };
    for ([_]style.BorderColors{
        .{ .top = red, .right = clear, .bottom = clear, .left = clear },
        .{ .top = clear, .right = red, .bottom = clear, .left = clear },
        .{ .top = clear, .right = clear, .bottom = red, .left = clear },
        .{ .top = clear, .right = clear, .bottom = clear, .left = red },
    }, [_][2]usize{ .{ 4, 3 }, .{ 16, 4 }, .{ 4, 16 }, .{ 3, 4 } }) |colors, inner| {
        const corner: [2]usize = .{ if (inner[0] < 10) 4 else 15, if (inner[1] < 10) 4 else 15 };
        for ([_]f32{ 0, 1 }) |radius| {
            var drawn = try draw(.{ .box = &.{ .border = .{ .widths = .all(10), .color = .transparent, .colors = colors }, .radius = .all(radius) } }, .{ .w = 24, .h = 24 });
            defer drawn.deinit();
            try expectNear(red, drawn.at(inner[0], inner[1]), 2);
            try expectNear(half, drawn.at(corner[0], corner[1]), 2);
        }
    }
    // Two sides alone make one line across the box.
    var drawn = try draw(.{ .box = &.{ .border = .{ .widths = .{ .right = 20, .bottom = 20 }, .color = .transparent, .colors = .{ .top = clear, .right = clear, .bottom = red, .left = clear } } } }, .{ .w = 24, .h = 24 });
    defer drawn.deinit();
    for ([_]usize{ 2, 9, 11, 17 }) |along| try expectNear(half, drawn.at(along, along), 2);
}

test "an outline draws outside the border box by its offset and takes no space" {
    const outline: style.Box = sized(20, 20, .{ .background = blue, .outline = &.{ .width = 2, .color = red, .offset = 3 } });
    const under: style.Box = .{ .width = .fill, .height = .fill, .padding = .all(10) };
    var drawn = try draw(.{ .box = &outline, .under = &under }, .{ .w = 40, .h = 40 });
    defer drawn.deinit();
    // The box is at 10 to 30. The outline is 3 out, 2 wide: 5 to 7.
    try drawn.expect(20, 15, blue);
    try drawn.expect(20, 8, white);
    try drawn.expect(20, 6, red);
    try drawn.expect(20, 4, white);
}

test "an outline of a large negative offset keeps twice its width on each axis (css-ui-4 §outline-offset)" {
    const under: style.Box = .{ .width = .fill, .height = .fill, .padding = .all(10) };
    {
        // The box is at 10 to 30 across and 10 to 50 down. The outline is
        // at its least across and follows its offset down.
        const outline: style.Box = sized(20, 40, .{ .background = blue, .outline = &.{ .width = 4, .color = red, .offset = -14 } });
        var drawn = try draw(.{ .box = &outline, .under = &under }, .{ .w = 40, .h = 60 });
        defer drawn.deinit();
        for ([_]usize{ 16, 23 }) |x| for ([_]usize{ 20, 30, 39 }) |y| try drawn.expect(x, y, red);
        for ([_][2]usize{ .{ 15, 30 }, .{ 24, 30 }, .{ 20, 19 }, .{ 20, 40 } }) |at| try drawn.expect(at[0], at[1], blue);
    }
    {
        // A circle's stays one.
        const outline: style.Box = sized(20, 20, .{ .background = blue, .radius = .all(10), .outline = &.{ .width = 5, .color = red, .offset = -100 } });
        var drawn = try draw(.{ .box = &outline, .under = &under }, .{ .w = 40, .h = 40 });
        defer drawn.deinit();
        for ([_][2]usize{ .{ 20, 20 }, .{ 16, 20 }, .{ 20, 23 } }) |at| try drawn.expect(at[0], at[1], red);
        for ([_][2]usize{ .{ 15, 15 }, .{ 14, 20 }, .{ 20, 25 } }) |at| try drawn.expect(at[0], at[1], blue);
    }
}

test "a linear gradient of three stops takes each stop's color at its place" {
    const layers = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = red }, .{ .color = green }, .{ .color = blue } } } } }};
    const box = sized(101, 10, .{ .backgrounds = &layers });
    var drawn = try draw(.{ .box = &box }, .{ .w = 101, .h = 10 });
    defer drawn.deinit();
    try drawn.expect(0, 5, .rgb(0xfc0300));
    try drawn.expect(50, 5, .rgb(0x00ff00));
    // A quarter along, half way from red to green.
    try expectNear(.rgb(0x808000), drawn.at(25, 5), 3);
    try drawn.expect(100, 5, .rgb(0x0003fc));
}

test "a radial gradient goes from its center to its farthest corner by default" {
    const layers = [_]style.Background{.{ .image = .{ .radial = .{ .circle = true, .stops = &.{ .{ .color = white }, .{ .color = black } } } } }};
    const box = sized(60, 60, .{ .backgrounds = &layers });
    var drawn = try draw(.{ .box = &box }, .{ .w = 60, .h = 60 });
    defer drawn.deinit();
    try expectNear(white, drawn.at(29, 29), 6);
    try expectNear(black, drawn.at(0, 0), 6);
    // Half way to a corner, which is 42.4 away.
    const mid = drawn.at(15, 15);
    try testing.expect(mid.r > 0x68 and mid.r < 0x98);
}

test "a gradient centered at infinity shows the color that its center would" {
    const far = std.math.floatMax(f32);
    const layers = [_]style.Background{.{ .image = .{ .radial = .{ .circle = true, .center = .{ .x = .{ .percent = 0 }, .y = .{ .px = far } }, .stops = &.{ .{ .color = blue, .at = .{ .px = far } }, .{ .color = red, .at = .{} } } } } }};
    const box = sized(20, 20, .{ .backgrounds = &layers });
    var drawn = try draw(.{ .box = &box }, .{ .w = 20, .h = 20 });
    defer drawn.deinit();
    try drawn.expect(10, 10, blue);
}

test "the pieces of a gradient that round corners cut take each pixel once at every size of the box" {
    // The border has the corners cut the tile, and the center of the box,
    // where the pieces meet, is a pixel's center.
    const stops = [_]style.Stop{ .{ .color = .rgba(0x00000080) }, .{ .color = .rgba(0x00000080) } };
    const layers = [_]style.Background{.{ .image = .{ .radial = .{ .stops = &stops } } }};
    const page: style.Box = .{ .padding = .all(3) };
    for ([_]f32{ 1, 1.1, 1.5 }) |scale| for (0..10) |depth| {
        const size = 1 - @as(f32, @floatFromInt(depth)) / 100;
        errdefer std.debug.print("at {d} of its size at a scale of {d}\n", .{ size, scale });
        const box = sized(45 / scale, 37 / scale, .{ .radius = .all(12), .border = .{ .widths = .all(1), .color = .transparent }, .backgrounds = &layers, .transform = .scaling(.{ .x = size, .y = size, .z = 1 }) });
        var drawn: Drawn = .{ .window = try .init(testing.allocator, testing.io, One, .{ .box = &page, .child = &box }, .{ .size = .{ .w = 60, .h = 60 }, .scale = scale }) };
        defer drawn.deinit();
        drawn.window.core.scene.background = white;
        try drawn.window.frame();
        const from: usize = @intFromFloat(@round(3 * scale));
        for (from + 5..from + 40) |x| try drawn.expect(x, from + 18, .rgb(0x7f7f7f));
        for (from + 5..from + 32) |y| try drawn.expect(from + 22, y, .rgb(0x7f7f7f));
    };
}

test "a conic gradient turns clockwise from up" {
    const layers = [_]style.Background{.{ .image = .{ .conic = .{ .stops = &.{ .{ .color = red }, .{ .color = blue } } } } }};
    const box = sized(40, 40, .{ .backgrounds = &layers });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
    defer drawn.deinit();
    // Just right of up is the start, a quarter turn is a quarter of the
    // way, and just left of up is the end.
    try expectNear(red, drawn.at(21, 2), 12);
    try expectNear(.rgb(0xbf0040), drawn.at(38, 20), 8);
    try expectNear(blue, drawn.at(18, 2), 12);
}

test "a repeating gradient takes its stops again past its last" {
    const layers = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .repeating = true, .stops = &.{
        .{ .color = red, .at = .pixels(0) },
        .{ .color = red, .at = .pixels(10) },
        .{ .color = blue, .at = .pixels(10) },
        .{ .color = blue, .at = .pixels(20) },
    } } } }};
    const box = sized(80, 10, .{ .backgrounds = &layers });
    var drawn = try draw(.{ .box = &box }, .{ .w = 80, .h = 10 });
    defer drawn.deinit();
    try drawn.expect(5, 5, red);
    try drawn.expect(15, 5, blue);
    try drawn.expect(45, 5, red);
    try drawn.expect(75, 5, blue);
}

test "a layer sized and placed tiles from its position, and layers paint the first on top" {
    const layers = [_]style.Background{
        .{ .image = .{ .linear = .{ .stops = &.{ .{ .color = red }, .{ .color = red } } } }, .size = .{ .size = .{ .width = .{ .length = .pixels(10) }, .height = .{ .length = .pixels(10) } } }, .position = .{ .x = .pixels(5), .y = .pixels(5) }, .repeat_x = .repeat, .repeat_y = .no_repeat },
        .{ .image = .{ .linear = .{ .stops = &.{ .{ .color = blue }, .{ .color = blue } } } } },
    };
    const box = sized(40, 30, .{ .backgrounds = &layers });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 30 });
    defer drawn.deinit();
    // Red tiles across rows 5 to 15 at every 10 pixels, over the blue.
    try drawn.expect(1, 8, red);
    try drawn.expect(37, 8, red);
    try drawn.expect(20, 20, blue);
    try drawn.expect(20, 2, blue);
}

test "a blur spreads an element past its edges as a Gaussian" {
    const filters = [_]style.Filter{.{ .blur = 3 }};
    const under: style.Box = .{ .width = .fill, .height = .fill, .padding = .all(20) };
    const box = sized(40, 40, .{ .background = black, .filter = &filters });
    var drawn = try draw(.{ .box = &box, .under = &under }, .{ .w = 80, .h = 80 });
    defer drawn.deinit();
    try drawn.expect(40, 40, black);
    // Half a pixel outside the edge, a Gaussian of deviation 3 covers
    // Φ(-0.5 / 3), 0.434, of the pixel.
    try expectNear(.rgb(0x909090), drawn.at(19, 40), 3);
    try drawn.expect(2, 40, white);
}

test "grayscale, sepia and the other color filters change each pixel as their matrices say" {
    const filters = [_]style.Filter{.{ .grayscale = 1 }};
    const box = sized(10, 10, .{ .background = red, .filter = &filters });
    var drawn = try draw(.{ .box = &box }, .{ .w = 10, .h = 10 });
    defer drawn.deinit();
    // Red's share of the luminance, 0.2126 of 255.
    try drawn.expect(5, 5, .rgb(0x363636));
}

test "a backdrop blur filters what is behind the element inside its rounded border box" {
    // Stripes of red and blue a pixel wide behind a box with a backdrop
    // blur: inside the box they mix to purple, outside they stay.
    const stripes = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .repeating = true, .stops = &.{
        .{ .color = red, .at = .pixels(0) },
        .{ .color = red, .at = .pixels(1) },
        .{ .color = blue, .at = .pixels(1) },
        .{ .color = blue, .at = .pixels(2) },
    } } } }};
    const filters = [_]style.Filter{.{ .blur = 2 }};
    const under: style.Box = .{ .width = .fill, .height = .fill, .padding = .all(10), .backgrounds = &stripes };
    const box = sized(30, 30, .{ .backdrop_filter = &filters });
    var drawn = try draw(.{ .box = &box, .under = &under }, .{ .w = 50, .h = 50 });
    defer drawn.deinit();
    try expectNear(.rgb(0x800080), drawn.at(25, 25), 10);
    try drawn.expect(4, 25, red);
    try drawn.expect(5, 25, blue);
}

test "a backdrop's picture fades with its element, takes the element's other effects, and reads nothing past the box (filter-effects-2 §backdrop-filter-operation)" {
    // Red up to 10 pixels, and blue from there on, where each box starts.
    const halves = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = red }, .{ .color = red, .at = .pixels(10) }, .{ .color = blue, .at = .pixels(10) } } } } }};
    const under: style.Box = .{ .width = .fill, .height = .fill, .padding = .all(10), .backgrounds = &halves };
    const invert = [_]style.Filter{.{ .invert = 1 }};
    const cut: style.ClipPath = .{ .shape = .{ .inset = .{ .right = .pixels(15) } } };
    // What each box shows at its left end and at its right end.
    const cases = [_]struct { style.Box, Color, Color }{
        .{ .{ .backdrop_filter = &invert }, .rgb(0xffff00), .rgb(0xffff00) },
        .{ .{ .backdrop_filter = &invert, .opacity = 0.5 }, .rgb(0x808080), .rgb(0x808080) },
        .{ .{ .backdrop_filter = &invert, .filter = &.{.{ .brightness = 0.5 }} }, .rgb(0x808000), .rgb(0x808000) },
        .{ .{ .backdrop_filter = &invert, .clip_path = &cut }, .rgb(0xffff00), blue },
        .{ .{ .backdrop_filter = &.{.{ .blur = 4 }} }, blue, blue },
    };
    for (cases) |case| {
        const base, const left, const right = case;
        const box = sized(30, 30, base);
        var drawn = try draw(.{ .box = &box, .under = &under }, .{ .w = 50, .h = 50 });
        defer drawn.deinit();
        try drawn.expect(11, 25, left);
        try drawn.expect(38, 25, right);
        try drawn.expect(8, 25, red);
        try drawn.expect(42, 25, blue);
    }
}

test "a mask's alpha multiplies what the element draws" {
    const mask: style.Background = .{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = .rgba(0x000000ff) }, .{ .color = .rgba(0x00000000) } } } } };
    const box = sized(101, 10, .{ .background = blue, .images = &.{ .mask = &.{mask} } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 101, .h = 10 });
    defer drawn.deinit();
    try drawn.expect(0, 5, .rgb(0x0303ff));
    try expectNear(.rgb(0x8080ff), drawn.at(50, 5), 3);
    try drawn.expect(100, 5, .rgb(0xfcfcff));
}

test "multiply and screen mix an element with what is under it as compositing-1 defines them" {
    const under: style.Box = .{ .width = .fill, .height = .fill, .background = .rgb(0x8040c0) };
    const multiply = sized(10, 10, .{ .background = .rgb(0x808080), .blend = .multiply });
    var drawn = try draw(.{ .box = &multiply, .under = &under }, .{ .w = 20, .h = 10 });
    defer drawn.deinit();
    try drawn.expect(5, 5, .rgb(0x402060));
    try drawn.expect(15, 5, .rgb(0x8040c0));
    const screen = sized(10, 10, .{ .background = .rgb(0x808080), .blend = .screen });
    var screened = try draw(.{ .box = &screen, .under = &under }, .{ .w = 20, .h = 10 });
    defer screened.deinit();
    try screened.expect(5, 5, .rgb(0xc0a0e0));
}

test "an element mixes with its stacking context alone, which isolation makes too (compositing-1 §csscompositingrules_CSS)" {
    const under: style.Box = .{ .width = .fill, .height = .fill, .background = green };
    const child = sized(40, 10, .{ .background = .rgb(0x808080), .blend = .multiply });
    const parents = [_]struct { style.Box, Color }{
        // No stacking context: past its parent, it mixes with the root.
        .{ .{}, .rgb(0x008000) },
        .{ .{ .position = .relative, .z_index = 0 }, .rgb(0x808080) },
        .{ .{ .blend = .isolate }, .rgb(0x808080) },
    };
    for (parents) |parent| {
        const base, const past = parent;
        var box = sized(20, 10, base);
        box.background = .rgb(0x8040c0);
        var drawn = try draw(.{ .box = &box, .under = &under, .child = &child }, .{ .w = 60, .h = 20 });
        defer drawn.deinit();
        try drawn.expect(5, 5, .rgb(0x402060));
        try drawn.expect(30, 5, past);
        try drawn.expect(50, 5, green);
    }
    // The root makes one, so nothing mixes with the window's background.
    var alone = try draw(.{ .box = &sized(20, 10, .{ .background = .rgba(0xff000080), .blend = .multiply }) }, .{ .w = 60, .h = 20 });
    defer alone.deinit();
    try alone.expect(5, 5, .rgb(0xff7f7f));
}

test "a clip path cuts the element and what is inside it to its shape" {
    const circle: style.ClipPath = .{ .shape = .{ .circle = .{} } };
    const child: style.Box = sized(60, 60, .{ .background = red });
    const box = sized(40, 40, .{ .background = blue, .clip_path = &circle });
    var drawn = try draw(.{ .box = &box, .child = &child }, .{ .w = 60, .h = 60 });
    defer drawn.deinit();
    // The child is red over the element, cut to a circle of radius 20: 14
    // from the center it shows.
    try drawn.expect(20, 20, red);
    try drawn.expect(34, 20, red);
    try drawn.expect(2, 2, white);
    try drawn.expect(45, 20, white);
}

test "a clip path shows what its element and a child paint outside the border box, as far as the shape reaches" {
    const inset: style.ClipPath = .{ .shape = .{ .inset = .{ .left = .pixels(-10), .right = .pixels(-10) } } };
    const circle: style.ClipPath = .{ .shape = .{ .circle = .{ .radius = .{ .length = .pixels(20) } } } };
    const child: style.Box = sized(40, 10, .{ .background = red });
    for ([_]style.ClipPath{ inset, circle }) |shape| {
        const box = sized(20, 20, .{ .margin = .all(20), .shadow = .{ .spread = 15, .color = blue }, .clip_path = &shape });
        var drawn = try draw(.{ .box = &box, .child = &child }, .{ .w = 60, .h = 60 });
        defer drawn.deinit();
        try drawn.expect(12, 30, blue);
        try drawn.expect(47, 26, red);
        try drawn.expect(7, 30, white);
        try drawn.expect(52, 26, white);
    }
}

test "a clip path cuts in a tape that positions an element, the positioned element inside it too" {
    // css-masking-1 makes the element a stacking context, so its
    // positioned child paints inside its group.
    const circle: style.ClipPath = .{ .shape = .{ .circle = .{} } };
    const child: style.Box = sized(60, 60, .{ .background = red, .position = .relative });
    const box = sized(40, 40, .{ .background = blue, .clip_path = &circle, .position = .relative });
    var drawn = try draw(.{ .box = &box, .child = &child }, .{ .w = 60, .h = 60 });
    defer drawn.deinit();
    try drawn.expect(20, 20, red);
    try drawn.expect(34, 20, red);
    try drawn.expect(2, 2, white);
    try drawn.expect(45, 20, white);
}

/// A view of an element that clips its child to a circle, beside an element
/// with a 3D transform, so that its tape walks its planes.
const Spatial = struct {
    pub const Props = struct {};

    const circle: style.ClipPath = .{ .shape = .{ .circle = .{} } };

    pub fn render(_: *Spatial, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(root);
        const clipped = ui.open(sized(40, 40, .{ .background = blue, .clip_path = &circle }));
        ui.close(ui.open(sized(60, 60, .{ .background = red })));
        ui.close(clipped);
        ui.close(ui.open(sized(10, 10, .{ .background = green, .transform = .rotationY(0.5) })));
    }
};

test "a clip path cuts in a tape with a 3D transform" {
    var window: Window = try .init(testing.allocator, testing.io, Spatial, .{}, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    window.core.scene.background = .rgb(0xffffff);
    try window.frame();
    const drawn: Drawn = .{ .window = window };
    try drawn.expect(20, 20, red);
    try drawn.expect(2, 2, white);
    try drawn.expect(38, 38, white);
}

test "a group whose records did not change composites its kept texture" {
    const filters = [_]style.Filter{.{ .blur = 2 }};
    const box = sized(20, 20, .{ .background = black, .filter = &filters });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
    defer drawn.deinit();
    try testing.expectEqual(1, drawn.window.renderer.groups_drawn);
    drawn.window.core.scene.damageAll();
    try drawn.window.renderer.draw(&drawn.window.core.scene);
    try testing.expectEqual(0, drawn.window.renderer.groups_drawn);
    try testing.expectEqual(1, drawn.window.renderer.groups_kept);
    try drawn.expect(10, 10, black);
}

test "a small corner of a shadow, an outline or a hole grows by less than its distance (css-borders-4 §corner-shaping)" {
    // From a radius of 2, 16 out of a box of 28: a radius of 7.31, whose
    // curve passes 2.1 from both edges on the diagonal and not 5.3.
    const under: style.Box = .{ .width = .fill, .height = .fill, .padding = .all(26) };
    const box = sized(28, 28, .{ .background = white, .radius = .all(2) });
    const cases = [_]style.Box{
        box.with(.{ .shadow = .{ .spread = 16, .color = black } }),
        box.with(.{ .outline = @as(?*const style.Outline, &.{ .width = 4, .offset = 12, .style = .solid, .color = black }) }),
    };
    for (cases) |cast| {
        var drawn = try draw(.{ .box = &cast, .under = &under }, .{ .w = 80, .h = 80 });
        defer drawn.deinit();
        try drawn.expect(10, 10, white);
        try drawn.expect(13, 13, black);
        try drawn.expect(66, 66, black);
    }
    // A hole of the same size and radius, out of a padding box.
    const hole = sized(28, 28, .{ .background = white, .radius = .all(2), .shadow = .{ .offset = .{ .x = 26, .y = 26 }, .spread = -16, .color = black, .inset = true } });
    var drawn = try draw(.{ .box = &hole, .under = &under }, .{ .w = 80, .h = 80 });
    defer drawn.deinit();
    try drawn.expect(34, 34, black);
    try drawn.expect(39, 39, white);
}

test "an inset shadow fills its padding box outside a hole moved by its offset and shrunk by its spread" {
    // css-backgrounds-3 §shadow-shape: with no blur, the shadow is the
    // padding box less the hole, and nothing outside the padding box.
    const gray: Color = .rgb(0x808080);
    const box = sized(60, 40, .{ .background = white, .border = .{ .widths = .all(4), .color = gray }, .shadow = .{ .offset = .{ .y = 6 }, .spread = 3, .color = black, .inset = true } });
    const under: style.Box = .{ .width = .fill, .height = .fill, .padding = .all(10) };
    var drawn = try draw(.{ .box = &box, .under = &under }, .{ .w = 80, .h = 60 });
    defer drawn.deinit();
    // The padding box runs from 14 to 66 across and from 14 to 46 down.
    // The hole runs from 17 to 63 across and from 23 to 49 down.
    try drawn.expect(40, 15, black);
    try drawn.expect(40, 22, black);
    try drawn.expect(15, 30, black);
    try drawn.expect(64, 30, black);
    try drawn.expect(40, 30, white);
    // Moved down, the hole reaches past the padding box's bottom.
    try drawn.expect(40, 44, white);
    // The border and the outside take none of it.
    try drawn.expect(40, 11, gray);
    try drawn.expect(40, 5, white);
}

test "a blurred inset shadow fades into the padding box from its edges" {
    const box = sized(60, 40, .{ .background = white, .shadow = .{ .blur = 8, .color = black, .inset = true } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 60, .h = 40 });
    defer drawn.deinit();
    // Half the blur at the edge, as one less a blurred hole's half there,
    // and nothing in the middle, three standard deviations in.
    try expectNear(.rgb(0x808080), drawn.at(30, 0), 12);
    try drawn.expect(30, 20, white);
    const near = drawn.at(30, 2).r;
    const far = drawn.at(30, 6).r;
    try testing.expect(near < far);
}

test "an outer shadow shows nothing under a box, though its background lets it through" {
    // css-backgrounds-3 §shadow-shape: the shadow is clipped inside the
    // border box.
    for ([_]?Color{ null, .rgba(0xff000080) }) |background| {
        const box = sized(20, 20, .{ .background = background orelse .transparent, .shadow = .{ .offset = .{ .x = 6, .y = 4 }, .color = blue } });
        var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
        defer drawn.deinit();
        try drawn.expect(15, 15, if (background == null) white else .rgb(0xff7f7f));
        try drawn.expect(23, 15, blue);
        try drawn.expect(15, 22, blue);
        try drawn.expect(3, 22, white);
    }
}

test "of two outer shadows the first paints over the second" {
    // css-backgrounds-3 §shadow-layers: the first shadow is on top.
    const box = sized(20, 20, .{ .background = white, .shadow = .{ .offset = .{ .x = 10, .y = 10 }, .color = red }, .more_shadows = &.{ .list = &.{.{ .offset = .{ .x = 5, .y = 15 }, .color = blue }} } });
    var drawn = try draw(.{ .box = &box }, .{ .w = 40, .h = 40 });
    defer drawn.deinit();
    try drawn.expect(25, 25, red);
    try drawn.expect(8, 32, blue);
    try drawn.expect(27, 15, red);
    try drawn.expect(10, 10, white);
}

test "a rounded corner between two colors blends them along the line from its outer corner to its inner one" {
    // WebKit's `BorderPainter` clips each side to its half of a rounded
    // corner with an antialiased edge and draws the top before the right.
    // The center of pixel (33, 6) lies on the line from the outer corner
    // (40, 0) to the inner one (34, 6), so each side covers half of it:
    // half of the top over white, then half of the right over that.
    const blended: Color = .rgb(0x8040bf);
    const own_top = sized(40, 40, .{ .background = white, .radius = .all(14), .border = .{ .widths = .all(6), .color = red, .colors = .{ .top = red, .right = blue, .bottom = red, .left = red } } });
    var first = try draw(.{ .box = &own_top }, .{ .w = 40, .h = 40 });
    defer first.deinit();
    try first.expect(33, 6, blended);
    try first.expect(20, 2, red);
    try first.expect(37, 20, blue);
    // With the right's color the border's own, the right's record draws
    // first, and each side takes the share that gives the same pixel.
    const own_right = sized(40, 40, .{ .background = white, .radius = .all(14), .border = .{ .widths = .all(6), .color = blue, .colors = .{ .top = red, .right = blue, .bottom = blue, .left = blue } } });
    var second = try draw(.{ .box = &own_right }, .{ .w = 40, .h = 40 });
    defer second.deinit();
    try second.expect(33, 6, blended);
    // A square corner between two colors stays hard, as WebKit draws it.
    const square = sized(40, 40, .{ .background = white, .border = .{ .widths = .all(6), .color = red, .colors = .{ .top = red, .right = blue, .bottom = red, .left = red } } });
    var third = try draw(.{ .box = &square }, .{ .w = 40, .h = 40 });
    defer third.deinit();
    try third.expect(37, 2, red);
}

/// A picture of `width` by `height` texels, every texel `color`, that a
/// window takes.
fn solidPicture(width: u32, height: u32, color: Color) !@import("../image.zig").Image {
    const pixels = try testing.allocator.alloc(u8, @as(usize, width) * height * 4);
    var i: usize = 0;
    while (i < pixels.len) : (i += 4) pixels[i..][0..4].* = .{ color.r, color.g, color.b, color.a };
    return .{ .width = width, .height = height, .pixels = pixels };
}

test "a background picture is cut by its box's rounded corners, whatever the size of its tiles" {
    // css-backgrounds-3 §corner-clipping clips the background to the
    // curve of the box it paints in. With tiles of 8 texels and corners of
    // 18, a corner reaches past the tile under it.
    var box = sized(60, 40, .{ .background = white, .radius = .all(18) });
    var drawn = try draw(.{ .box = &box }, .{ .w = 60, .h = 40 });
    defer drawn.deinit();
    const handle = try drawn.window.addImage(try solidPicture(8, 8, red));
    const layer = [_]style.Background{.{ .image = .{ .picture = handle } }};
    box.backgrounds = &layer;
    drawn.window.invalidate();
    try drawn.window.frame();
    try drawn.expect(30, 20, red);
    try drawn.expect(4, 20, red);
    // Outside each corner's arc, nothing of the picture.
    try drawn.expect(1, 1, white);
    try drawn.expect(58, 1, white);
    try drawn.expect(58, 38, white);
    try drawn.expect(2, 37, white);
    // Inside the arc, all of it.
    try drawn.expect(7, 7, red);
}
