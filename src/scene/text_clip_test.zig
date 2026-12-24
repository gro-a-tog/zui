//! Tests of a background clipped to its element's text (css-backgrounds-4
//! `background-clip: text`). The testing stack draws each glyph as a solid box
//! half the font size wide and three quarters tall on the baseline, and a
//! space as nothing, so "A B" at 20 pixels covers x 0 to 10 and 20 to 30, and
//! y 0 to 15.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const layers = @import("layers.zig");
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

const ramp = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = red }, .{ .color = blue } } } }, .clip = .text }};

/// A box whose gradient clips to its text, inside a page with `opacity`,
/// and below it a box with a transform when `has_turned`.
const Clipped = struct {
    pub const Props = struct { opacity: f32 = 1, has_turned: bool = false };

    pub fn render(_: *Clipped, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .opacity = props.opacity });
        defer ui.close(root);
        {
            const box = ui.open(.{ .backgrounds = &ramp });
            defer ui.close(box);
            ui.write("A B", .{ .size = 20, .color = .transparent });
        }
        if (props.has_turned) ui.close(ui.open(.{ .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = blue, .transform = .translation(.{ .x = 30, .y = 0, .z = 0 }) }));
    }
};

fn expectPixel(window: *Window, x: usize, y: usize, expected: Color) !void {
    const renderer = &window.renderer;
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    const actual: [4]u8 = bytes.*;
    const wanted: [4]u8 = .{ expected.r, expected.g, expected.b, expected.a };
    for (wanted, actual) |want, got| {
        if (@max(want, got) - @min(want, got) > 2) {
            std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, wanted, actual });
            return error.TestExpectedEqual;
        }
    }
}

test "a gradient clipped to the text shows inside its glyphs and nowhere else in the box" {
    var window: Window = try .init(testing.allocator, testing.io, Clipped, .{}, .{ .size = .{ .w = 40, .h = 24 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    // 5.5 and 25.5 of the line's 30 pixels along, from red to blue.
    try expectPixel(&window, 5, 7, .rgb(0xd0002f));
    try expectPixel(&window, 25, 7, .rgb(0x2600d9));
    try expectPixel(&window, 15, 7, white);
    try expectPixel(&window, 5, 17, white);
}

test "a gradient clipped to the text shows beside an element that a transform moves" {
    var window: Window = try .init(testing.allocator, testing.io, Clipped, .{ .has_turned = true }, .{ .size = .{ .w = 40, .h = 24 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try expectPixel(&window, 5, 7, .rgb(0xd0002f));
    try expectPixel(&window, 15, 7, white);
    try expectPixel(&window, 32, 22, blue);
}

test "an opacity around a gradient clipped to the text fades it once" {
    var window: Window = try .init(testing.allocator, testing.io, Clipped, .{ .opacity = 0.5 }, .{ .size = .{ .w = 40, .h = 24 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    // Half of the gradient's color over the white page.
    try expectPixel(&window, 5, 7, .rgb(0xe88097));
}

test "the glyphs that cut a layer take its color, by which a renderer corrects their coverage" {
    const over = [_]style.Background{ .{ .image = .none, .clip = .text }, ramp[0] };
    for ([_][]const style.Background{ &ramp, &over, &.{.{ .image = .none, .clip = .text }}, &.{.{ .image = .{ .url = "missing" }, .clip = .text }} }, [_]?Color{ .rgb(0x7f007f), .rgb(0x7f007f), blue, null }) |run, color| {
        try testing.expectEqual(color, layers.tintOf(run, blue));
    }
    try testing.expectEqual(null, layers.tintOf(&.{.{ .image = .none, .clip = .text }}, .transparent));
    var window: Window = try .init(testing.allocator, testing.io, Clipped, .{}, .{ .size = .{ .w = 40, .h = 24 } });
    defer window.deinit();
    try window.frame();
    var glyphs: u32 = 0;
    for (window.core.scene.segments.items) |segment| for (segment.records.items) |record| {
        if (record.kind != .glyph or record.color.a == 0) continue;
        try testing.expectEqual(Color.rgb(0x7f007f), record.color);
        glyphs += 1;
    };
    try testing.expectEqual(2, glyphs);
}

/// The box of `Clipped` styled by a sheet.
const Styled = struct {
    pub const Props = struct {};

    pub fn render(_: *Styled, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{ .classes = &.{.named("clipped")} });
        defer ui.close(box);
        ui.write("A B", .{});
    }
};

test "a sheet clips a gradient to the text" {
    var window: Window = try .init(testing.allocator, testing.io, Styled, .{}, .{ .size = .{ .w = 40, .h = 24 }, .sheet =
        \\.clipped { font-size: 20px; background-image: linear-gradient(90deg, #ff0000, #0000ff); background-clip: text; color: transparent; }
    });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try expectPixel(&window, 5, 7, .rgb(0xd0002f));
    try expectPixel(&window, 15, 7, white);
}

test "the lines across a text are part of what cuts a layer to it" {
    for ([_][]const u8{ "underline", "line-through", "overline" }) |line| {
        const sheet = try testing.allocator.printSentinel(".clipped {{ font-size: 20px; background: #0000ff; background-clip: text; color: transparent; text-decoration: {s} }}", .{line}, 0);
        defer testing.allocator.free(sheet);
        var window: Window = try .init(testing.allocator, testing.io, Styled, .{}, .{ .size = .{ .w = 40, .h = 24 }, .sheet = sheet });
        defer window.deinit();
        window.core.scene.background = white;
        try window.frame();
        errdefer std.log.err("{s}", .{line});
        // The space between the letters, where the line alone is.
        var covered: usize = 0;
        for (0..24) |at| {
            const bytes = window.renderer.pixels()[(at * window.renderer.size[0] + 15) * 4 ..][0..4];
            if (std.mem.eql(u8, bytes, &.{ 0, 0, 255, 255 })) covered += 1;
        }
        try testing.expect(covered != 0 and covered < 4);
    }
}

/// A row of a table, styled by a sheet, whose first cell holds a letter and
/// whose second is empty.
const StyledRow = struct {
    pub const Props = struct {};

    pub fn render(_: *StyledRow, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        const row = ui.open(.{ .classes = &.{.named("row")}, .display = .table_row });
        defer ui.close(row);
        const cell = ui.openParagraph(.{ .display = .table_cell }, .{});
        ui.write("A", .{});
        ui.closeParagraph(cell);
        ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 10 } }));
    }
};

test "a sheet clips a gradient of a row to the text of its cells" {
    var window: Window = try .init(testing.allocator, testing.io, StyledRow, .{}, .{ .size = .{ .w = 40, .h = 24 }, .sheet =
        \\.row { font-size: 20px; background-image: linear-gradient(90deg, #ff0000, #0000ff); background-clip: text; color: transparent; }
    });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try expectPixel(&window, 5, 7, .rgb(0xba0045));
    try expectPixel(&window, 5, 20, white);
    try expectPixel(&window, 15, 7, white);
}
