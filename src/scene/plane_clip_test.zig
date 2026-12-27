//! Tests of a rounded clip inside a plane: css-backgrounds-3
//! §corner-clipping cuts what an element holds by the curve of its padding
//! edge, and css-transforms-1 turns the element with what it holds.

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
const blue: Color = .rgb(0x0000ff);
const red: Color = .rgb(0xff0000);

fn colorAt(window: *const Window, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// A blue box as large as the slot that mounts it.
const Fill = struct {
    pub const Props = struct {};

    pub fn render(_: *Fill, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = blue }));
    }
};

/// A card 40 square, turned by a right angle, that clips a blue child twice
/// as tall. Its corner that the turn puts at the top left is `radii`'s
/// bottom left one.
const Card = struct {
    pub const Holds = enum { child, plane, positioned, view, scroll };
    pub const Props = struct {
        holds: Holds,
        radii: geometry.Corners,
        contour: ?style.paint.Contour = null,
        borders: geometry.Edges = .{},
    };

    /// The tape points at it until the next render.
    images: style.Images = .{},

    pub fn render(self: *Card, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        self.images = .{ .contour = props.contour };
        const look: style.Box = .{
            .id = .named("card"),
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 40 },
            .clip = true,
            .radius = props.radii,
            .images = if (props.contour != null) &self.images else null,
            .border = .{ .widths = props.borders, .color = .transparent },
            .transform = .rotationZ(std.math.pi / 2.0),
        };
        const card = if (props.holds == .scroll) ui.scroll(look) else ui.open(look);
        defer ui.close(card);
        const fill: style.Box = .{ .width = .fill, .height = .{ .fixed = 80 }, .background = blue };
        switch (props.holds) {
            .child, .scroll => ui.close(ui.open(fill)),
            .plane => {
                var box = fill;
                box.transform = .translation(.{ .x = 0, .y = 0, .z = 1 });
                ui.close(ui.open(box));
            },
            .positioned => {
                var box = fill;
                box.position = .relative;
                box.z_index = 1;
                ui.close(ui.open(box));
            },
            .view => _ = ui.mount(Fill, .{}, .{ .width = .fill, .height = .fill }),
        }
    }
};

fn openCard(props: Card.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Card, props, .{ .size = .{ .w = 44, .h = 44 } });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

test "a rounded clip inside a turned box cuts what it holds by its curve, which turns with the box" {
    for (std.enums.values(Card.Holds)) |holds| {
        var window = try openCard(.{ .holds = holds, .radii = .{ .bottom_left = 20 } });
        defer window.deinit();
        errdefer std.debug.print("the card holds a {t}\n", .{holds});
        try testing.expectEqual(white, colorAt(&window, 2, 2));
        for ([_][2]usize{ .{ 37, 2 }, .{ 37, 37 }, .{ 2, 37 }, .{ 20, 20 }, .{ 9, 9 } }) |at| {
            try testing.expectEqual(blue, colorAt(&window, at[0], at[1]));
        }
        try testing.expectEqual(white, colorAt(&window, 42, 20));
    }
}

test "a rounded clip inside a turned box keeps its curve as what it holds scrolls" {
    var window = try openCard(.{ .holds = .scroll, .radii = .{ .bottom_left = 20 } });
    defer window.deinit();
    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 20, .y = 20 }, .delta = .{ .x = 0, .y = -20 } } });
    try window.frame();
    try testing.expectEqual(white, colorAt(&window, 2, 2));
    try testing.expectEqual(blue, colorAt(&window, 9, 9));
}

test "a clip inside a turned box cuts by unequal radii and by the shape of a corner" {
    // The border leaves the corner 20 across and 10 down, which the turn
    // makes 10 across and 20 down.
    {
        var window = try openCard(.{ .holds = .child, .radii = .{ .bottom_left = 20 }, .borders = .{ .bottom = 10 } });
        defer window.deinit();
        try testing.expectEqual(white, colorAt(&window, 11, 1));
        try testing.expectEqual(blue, colorAt(&window, 18, 4));
        try testing.expectEqual(blue, colorAt(&window, 12, 17));
    }
    var bevel: style.paint.Contour = .{};
    bevel.shapes[3] = 0;
    var window = try openCard(.{ .holds = .child, .radii = .{ .bottom_left = 20 }, .contour = bevel });
    defer window.deinit();
    try testing.expectEqual(white, colorAt(&window, 8, 8));
    try testing.expectEqual(blue, colorAt(&window, 11, 11));
}

/// A turned card that clips a child which inverts what is behind it.
const Glass = struct {
    pub const Props = struct {};

    pub fn render(_: *Glass, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = red });
        defer ui.close(root);
        const card = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true, .radius = .all(10), .transform = .rotationZ(std.math.pi / 2.0) });
        defer ui.close(card);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .backdrop_filter = &.{.{ .invert = 1 }} }));
    }
};

test "a backdrop filter in a rounded clip of a turned box reads what is behind the box" {
    var window: Window = try .init(testing.allocator, testing.io, Glass, .{}, .{ .size = .{ .w = 44, .h = 44 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try testing.expectEqual(Color.rgb(0x00ffff), colorAt(&window, 20, 20));
}
