//! Tests of decoration lines that a sheet's motions move: a transition or
//! an animation of `color` moves lines in `currentcolor` with the glyphs,
//! and one of `text-decoration-color` moves the lines alone, and neither
//! runs a body (css-text-decor-3 §2.3, css-transitions-1 §2).
//!
//! Modelled on `text_decoration_test.zig`, which drives a view through
//! `testing.Harness`, hovers it, moves the clock and reads the records it
//! paints.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;
const Rect = geometry.Rect;

const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);
/// Half way from red to blue, as css-color-4 §12 mixes the legacy colors
/// in gamma-encoded sRGB.
const purple: Color = .rgb(0x800080);

/// A link at 10, 10 whose text "abc" is 16 pixels, which the testing font
/// draws 24 wide with its baseline at 22, so that an underline lies at 23.
/// The sheet gives it its color, its line and its motions.
const Link = struct {
    pub const Props = struct {
        renders: *u32,
    };

    pub fn render(_: *Link, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const link = ui.open(.{ .id = .named("link"), .classes = &.{.named("link")} });
        defer ui.close(link);
        ui.styleText(.{ .size = 16 });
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

test "a sheet's transition of color moves an underline in currentcolor with the glyphs, and runs no body" {
    const sheet =
        \\.link { color: #ff0000; text-decoration: underline; transition: color 1s linear }
        \\.link:hover { color: #0000ff }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Link, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
    try testing.expectEqual(red, try underlineColor(driver));

    try driver.hover(.{ .id = .named("link") });
    try harness.advance(.zero);
    try testing.expectEqual(red, try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(purple, try glyphColor(driver));
    try testing.expectEqual(purple, try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(blue, try glyphColor(driver));
    try testing.expectEqual(blue, try underlineColor(driver));

    try driver.leave();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(purple, try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(red, try underlineColor(driver));
    try testing.expectEqual(1, renders);
}

test "a sheet's transition of text-decoration-color moves the underline and leaves the glyphs, and runs no body" {
    const sheet =
        \\.link { color: #ff0000; text-decoration: underline; transition: text-decoration-color 1s linear }
        \\.link:hover { text-decoration-color: #0000ff }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Link, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
    try driver.hover(.{ .id = .named("link") });
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(red, try glyphColor(driver));
    try testing.expectEqual(purple, try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(blue, try underlineColor(driver));

    try driver.leave();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(purple, try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(red, try underlineColor(driver));
    try testing.expectEqual(1, renders);
}

test "@keyframes move text-decoration-color, and run no body" {
    const sheet =
        \\@keyframes lines { from { text-decoration-color: #ff0000 } to { text-decoration-color: #0000ff } }
        \\.link { color: #000000; text-decoration: underline; animation: lines 1s linear }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Link, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
    try harness.advance(.zero);
    try testing.expectEqual(red, try underlineColor(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(purple, try underlineColor(driver));
    try testing.expectEqual(Color.rgb(0x000000), try glyphColor(driver));
    try testing.expectEqual(1, renders);
}
