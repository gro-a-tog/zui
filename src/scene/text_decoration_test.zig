//! Tests of the lines of a text decoration that follow their color: a look
//! that changes the decorating element's `color` or `text-decoration-color`
//! recolors its lines with its text and runs no body, and a transition of
//! the color that its body declares moves the lines with the glyphs
//! (css-text-decor-3 §2.3).
//!
//! Modelled on the window tests at the end of `../animation.zig`, which
//! drive a view through `testing.Harness`, hover it, move the clock and
//! read the records it paints.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;
const Rect = geometry.Rect;
const TextDecoration = style.TextDecoration;

const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);
const blue: Color = .rgb(0x0000ff);

/// A link at 10, 10 whose text "abc" is 16 pixels and red, which the
/// testing font draws 24 wide with its baseline at 22, so that an underline
/// lies at 23.
const Link = struct {
    pub const Props = struct {
        renders: *u32,
        decoration: ?TextDecoration = null,
        hover: style.Look = .{},
        /// The color the body gives the text, or null to leave it to the
        /// sheet, which a color the body sets wins over.
        color: ?Color = red,
        transition: ?*const style.Transition = null,
    };

    pub fn render(_: *Link, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const link = ui.open(.{ .id = .named("link"), .classes = &.{.named("link")}, .hover = props.hover, .transition = props.transition });
        defer ui.close(link);
        ui.styleText(.{ .size = 16, .color = props.color });
        if (props.decoration) |declared| ui.decorateText(declared);
        ui.write("abc", .{});
    }
};

const underline_rect: Rect = .{ .x = 10, .y = 23, .w = 24, .h = 1 };

/// The color of the underline of `driver`'s link, found by its rectangle.
fn underlineColor(driver: *const Harness.Driver) !Color {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, underline_rect)) return record.color;
    }
    return error.TestExpectedUnderline;
}

/// The color of the first glyph of `driver`'s link.
fn glyphColor(driver: *const Harness.Driver) !Color {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .glyph) return record.color;
    }
    return error.TestExpectedGlyph;
}

/// Checks that the last frame of `driver` ran no body, no layout and no
/// paint of a segment.
fn expectNoWork(driver: *const Harness.Driver) !void {
    const stats = driver.lastFrame().stats;
    try testing.expectEqual(0, stats.views_rendered);
    try testing.expectEqual(0, stats.layouts);
    try testing.expectEqual(0, stats.segments_painted);
}

test "a look that colors the text of an element its body decorates recolors the underline in its color, and leaves an underline of its own color" {
    const underline: TextDecoration = .{ .line = .{ .underline = true } };
    const colored: TextDecoration = .{ .line = .{ .underline = true }, .color = green };
    for ([_]TextDecoration{ underline, colored }) |declared| {
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Link, .{ .renders = &renders, .decoration = declared, .hover = .{ .color = blue } }, .{ .size = .{ .w = 100, .h = 60 } });
        const rest = declared.color orelse red;
        try testing.expectEqual(rest, try underlineColor(driver));

        try driver.hover(.{ .id = .named("link") });
        try expectNoWork(driver);
        try testing.expectEqual(blue, try glyphColor(driver));
        try testing.expectEqual(declared.color orelse blue, try underlineColor(driver));

        try driver.leave();
        try expectNoWork(driver);
        try testing.expectEqual(red, try glyphColor(driver));
        try testing.expectEqual(rest, try underlineColor(driver));
        try testing.expectEqual(1, renders);
    }
}

test "a sheet's hover rule that colors a link or its decoration recolors the underline and runs no body" {
    const sheets = [_][]const u8{
        \\.link { color: #ff0000; text-decoration: underline }
        \\.link:hover { color: #0000ff }
        ,
        \\.link { color: #ff0000; text-decoration: underline }
        \\.link:hover { text-decoration-color: #0000ff }
        ,
    };
    for (sheets, [_]Color{ blue, red }) |sheet, glyph| {
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Link, .{ .renders = &renders, .color = null }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
        try testing.expectEqual(red, try underlineColor(driver));

        try driver.hover(.{ .id = .named("link") });
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        try testing.expectEqual(glyph, try glyphColor(driver));
        try testing.expectEqual(blue, try underlineColor(driver));

        try driver.leave();
        try testing.expectEqual(red, try glyphColor(driver));
        try testing.expectEqual(red, try underlineColor(driver));
        try testing.expectEqual(1, renders);
    }
}

/// A transition of the color over a second, at an even pace.
const color_second: style.Transition = .{ .properties = .initOne(.color), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

test "a transition of the color that a look gives a link moves its underline with its glyphs, and runs no body, no layout and no paint" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const underline: TextDecoration = .{ .line = .{ .underline = true } };
    const driver = try harness.openWindow(Link, .{ .renders = &renders, .decoration = underline, .hover = .{ .color = blue }, .transition = &color_second }, .{ .size = .{ .w = 100, .h = 60 } });
    try driver.hover(.{ .id = .named("link") });
    try harness.advance(.zero);
    try testing.expectEqual(red, try underlineColor(driver));
    // css-color-4 §12 mixes the legacy colors in gamma-encoded sRGB.
    try harness.advance(.fromMilliseconds(500));
    try expectNoWork(driver);
    try testing.expectEqual(Color.rgb(0x800080), try glyphColor(driver));
    try testing.expectEqual(Color.rgb(0x800080), try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(blue, try glyphColor(driver));
    try testing.expectEqual(blue, try underlineColor(driver));

    try driver.leave();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try expectNoWork(driver);
    try testing.expectEqual(Color.rgb(0x800080), try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(red, try underlineColor(driver));
    try testing.expectEqual(1, renders);
}
