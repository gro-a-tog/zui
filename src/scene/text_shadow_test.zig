//! Tests of the shadows of css-text-decor-3 §4 that a sheet gives the
//! texts: where paint puts them, how they inherit, and how a look, a
//! state's rule and a transition change them without a body.
//!
//! Modelled on `text_decoration_test.zig`, which drives a view through
//! `testing.Harness`, hovers it, moves the clock and reads the records it
//! paints.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const Harness = @import("../testing/Harness.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;
const Record = scene.Record;

const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);
const blue: Color = .rgb(0x0000ff);
const black: Color = .rgb(0x000000);

/// A link at 10, 10 whose text "abc" is 16 pixels, which the testing font
/// draws as three glyphs 24 wide, inside a page and a box that a sheet
/// may name.
const Link = struct {
    pub const Props = struct {
        renders: *u32,
        /// The classes of the page and of the box between it and the link.
        page_classes: []const Tape.Class = &.{},
        box_classes: []const Tape.Class = &.{},
    };

    pub fn render(_: *Link, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .classes = props.page_classes });
        defer ui.close(page);
        const box = ui.open(.{ .classes = props.box_classes });
        defer ui.close(box);
        const link = ui.open(.{ .id = .named("link"), .classes = &.{.named("link")} });
        defer ui.close(link);
        ui.styleText(.{ .size = 16 });
        ui.write("abc", .{});
    }
};

/// The glyph records and the group marks `driver` draws, in order: what a
/// text and its shadows paint.
fn drawnOf(driver: *const Harness.Driver) ![]Record {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var kept: std.ArrayList(Record) = .empty;
    defer kept.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .glyph or record.groupOf() != null) try kept.append(testing.allocator, record);
    }
    return kept.toOwnedSlice(testing.allocator);
}

fn open(harness: *Harness, renders: *u32, sheet: []const u8, props: Link.Props) !*Harness.Driver {
    var with = props;
    with.renders = renders;
    return harness.openWindow(Link, with, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
}

/// Checks that `records` hold the three glyphs of the link in `color`,
/// moved by `by` from where `text` holds them.
fn expectCopies(records: []const Record, text: []const Record, color: Color, by: geometry.Point) !void {
    try testing.expectEqual(text.len, records.len);
    for (records, text) |copy, glyph| {
        try testing.expectEqual(Record.Kind.glyph, copy.kind);
        try testing.expectEqual(color, copy.color);
        try testing.expectEqual(glyph.rect.x + by.x, copy.rect.x);
        try testing.expectEqual(glyph.rect.y + by.y, copy.rect.y);
    }
}

test "a sheet's text shadows paint under the glyphs, the last of the list lowest" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try open(&harness, &renders, ".link { color: #ff0000; text-shadow: 2px 3px #00ff00, -1px 0 #0000ff }", .{ .renders = &renders });
    const drawn = try drawnOf(driver);
    defer testing.allocator.free(drawn);
    try testing.expectEqual(9, drawn.len);
    const text = drawn[6..9];
    for (text) |glyph| try testing.expectEqual(red, glyph.color);
    try expectCopies(drawn[0..3], text, blue, .{ .x = -1, .y = 0 });
    try expectCopies(drawn[3..6], text, green, .{ .x = 2, .y = 3 });
}

test "a text inherits the shadows of the elements around it, and none stops them" {
    const sheet =
        \\.page { color: #ff0000; text-shadow: 1px 1px #00ff00 }
        \\.plain { text-shadow: none }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const inherited = try open(&harness, &renders, sheet, .{ .renders = &renders, .page_classes = &.{.named("page")} });
    const drawn = try drawnOf(inherited);
    defer testing.allocator.free(drawn);
    try testing.expectEqual(6, drawn.len);
    try expectCopies(drawn[0..3], drawn[3..6], green, .{ .x = 1, .y = 1 });

    const stopped = try open(&harness, &renders, sheet, .{ .renders = &renders, .page_classes = &.{.named("page")}, .box_classes = &.{.named("plain")} });
    const plain = try drawnOf(stopped);
    defer testing.allocator.free(plain);
    try testing.expectEqual(3, plain.len);
}

test "a blurred shadow is an effect group whose Gaussian has half the radius for its standard deviation" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try open(&harness, &renders, ".link { text-shadow: 0 0 4px #000000 }", .{ .renders = &renders });
    const drawn = try drawnOf(driver);
    defer testing.allocator.free(drawn);
    // The group's open mark, the glyphs again in black, its close mark,
    // and the glyphs.
    try testing.expectEqual(8, drawn.len);
    const opened = drawn[0].groupOf().?;
    try testing.expectEqual(.open, opened.part);
    try testing.expectEqual(.close, drawn[4].groupOf().?.part);
    try expectCopies(drawn[1..4], drawn[5..8], black, .{});
    // The open mark holds what the blur reaches: three deviations past the
    // glyphs.
    try testing.expect(drawn[0].rect.x <= drawn[5].rect.x - 6);
    var found: ?scene.Group = null;
    for (driver.window.core.scene.effects.items) |effects| {
        if (opened.index < effects.groups.items.len) found = effects.groups.items[opened.index];
    }
    const group = found.?;
    try testing.expectEqual(1, group.filter.len);
    try testing.expectEqual(2, group.filter[0].blur);
}

test "a shadow in currentcolor takes its text's color, and a hover look that colors the text recolors it and runs no body" {
    const sheet =
        \\.link { color: #ff0000; text-shadow: 1px 1px }
        \\.link:hover { color: #0000ff }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try open(&harness, &renders, sheet, .{ .renders = &renders });
    {
        const drawn = try drawnOf(driver);
        defer testing.allocator.free(drawn);
        try expectCopies(drawn[0..3], drawn[3..6], red, .{ .x = 1, .y = 1 });
    }
    try driver.hover(.{ .id = .named("link") });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    {
        const drawn = try drawnOf(driver);
        defer testing.allocator.free(drawn);
        for (drawn[3..6]) |glyph| try testing.expectEqual(blue, glyph.color);
        try expectCopies(drawn[0..3], drawn[3..6], blue, .{ .x = 1, .y = 1 });
    }
    try driver.leave();
    {
        const drawn = try drawnOf(driver);
        defer testing.allocator.free(drawn);
        try expectCopies(drawn[0..3], drawn[3..6], red, .{ .x = 1, .y = 1 });
    }
    try testing.expectEqual(1, renders);
}

test "a hover look that recolors a shadow past its element damages the shadow" {
    const sheet =
        \\.link { color: #ff0000; text-shadow: 6px 0 }
        \\.link:hover { color: #0000ff }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Link, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet, .has_damage = true });
    const drawn = &driver.window.core.scene;
    drawn.damage.clear();
    try driver.hover(.{ .id = .named("link") });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    // The link's box ends at 34, and the shadow of its last glyph reaches
    // 40, past the record of the element that a look rewrites.
    try testing.expect(drawn.damage.holds(.of(.{ .x = 35, .y = 12, .w = 4, .h = 6 }, drawn.scale, drawn.pixelSize())));
    try testing.expectEqual(1, renders);
}

test "a state's rule that sets a text shadow casts it while the state holds, and runs no body" {
    const sheet =
        \\.link { color: #ff0000 }
        \\.link:hover { text-shadow: 0 2px #00ff00 }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try open(&harness, &renders, sheet, .{ .renders = &renders });
    {
        const drawn = try drawnOf(driver);
        defer testing.allocator.free(drawn);
        try testing.expectEqual(3, drawn.len);
    }
    try driver.hover(.{ .id = .named("link") });
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    {
        const drawn = try drawnOf(driver);
        defer testing.allocator.free(drawn);
        try testing.expectEqual(6, drawn.len);
        try expectCopies(drawn[0..3], drawn[3..6], green, .{ .x = 0, .y = 2 });
    }
    try driver.leave();
    {
        const drawn = try drawnOf(driver);
        defer testing.allocator.free(drawn);
        try testing.expectEqual(3, drawn.len);
    }
    try testing.expectEqual(1, renders);
}

test "a sheet's transition of text-shadow moves the shadow, runs no body, and a warm frame of it allocates nothing" {
    const sheet =
        \\.link { color: #ff0000; text-shadow: 0 0 #00ff00; transition: text-shadow 1s linear }
        \\.link:hover { text-shadow: 4px 2px #0000ff }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try open(&harness, &renders, sheet, .{ .renders = &renders });
    for (0..2) |turn| {
        try driver.hover(.{ .id = .named("link") });
        try harness.advance(.zero);
        try harness.advance(.fromMilliseconds(250));
        try harness.advance(.fromMilliseconds(250));
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        if (turn == 1) try testing.expectEqual(0, driver.lastFrame().allocations);
        {
            // Half way, as css-color-4 §12 mixes the legacy colors in
            // gamma-encoded sRGB.
            const drawn = try drawnOf(driver);
            defer testing.allocator.free(drawn);
            try testing.expectEqual(6, drawn.len);
            try expectCopies(drawn[0..3], drawn[3..6], .rgb(0x008080), .{ .x = 2, .y = 1 });
        }
        try harness.advance(.fromMilliseconds(500));
        {
            const drawn = try drawnOf(driver);
            defer testing.allocator.free(drawn);
            try expectCopies(drawn[0..3], drawn[3..6], blue, .{ .x = 4, .y = 2 });
        }
        try driver.leave();
        try harness.advance(.zero);
        try harness.advance(.fromMilliseconds(1000));
        {
            const drawn = try drawnOf(driver);
            defer testing.allocator.free(drawn);
            try expectCopies(drawn[0..3], drawn[3..6], green, .{});
        }
    }
    try testing.expectEqual(1, renders);
}
