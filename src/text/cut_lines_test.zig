//! The boxes on a line that `text-overflow` or `-webkit-line-clamp` cuts, on the
//! testing backend, whose glyphs are half as wide as the font size.

const std = @import("std");
const testing = std.testing;
const clamp_test = @import("clamp_test.zig");
const Color = @import("../geometry.zig").Color;
const Item = clamp_test.Item;
const Window = @import("../testing.zig").Window;

const cut = ".c { width: 60px; overflow: hidden; text-overflow: ellipsis } .i { background-color: red } ";

/// A paragraph of two letters, ten in a box and two more, that `cut` ends after
/// the third letter in the box.
const page = [_]Item{ .{ .paragraph = "c" }, .{ .text = "aa " }, .{ .inside = "i" }, .{ .text = "bbbbbb bbb" }, .close, .{ .text = " cc" }, .close };

const Drawn = union(enum) {
    /// The left edge of a glyph.
    glyph: f32,
    /// The left edge and the width of a box.
    box: [2]f32,
};

/// Checks what `window` painted, in its order.
fn expectDrawn(window: *const Window, expected: []const Drawn) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var drawn: std.ArrayList(Drawn) = .empty;
    defer drawn.deinit(testing.allocator);
    for (records) |record| switch (record.kind) {
        .quad => if (record.color.a != 0 and record.rect.w > 0) try drawn.append(testing.allocator, .{ .box = .{ record.rect.x, record.rect.w } }),
        .glyph => try drawn.append(testing.allocator, .{ .glyph = record.rect.x }),
        else => {},
    };
    try testing.expectEqualSlices(Drawn, expected, drawn.items);
}

test "a box on a line that text-overflow cuts goes on as it was, under the ellipsis" {
    const expected = [_]Drawn{ .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .box = .{ 24, 80 } }, .{ .glyph = 48 }, .{ .glyph = 24 }, .{ .glyph = 32 }, .{ .glyph = 40 } };
    inline for (.{ "start", "center", "right", "justify" }) |side| {
        errdefer std.debug.print("{s}\n", .{side});
        var window = try clamp_test.open(&page, cut ++ ".c { text-align: " ++ side ++ " }");
        defer window.deinit();
        try expectDrawn(&window, &expected);
    }

    // Two letters are left beside the edge of the box, whose other edge stays
    // where it was.
    var edged = try clamp_test.open(&page, cut ++ ".i { margin-left: 2px; padding: 0 4px 0 8px }");
    defer edged.deinit();
    try expectDrawn(&edged, &.{ .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .box = .{ 26, 92 } }, .{ .glyph = 50 }, .{ .glyph = 34 }, .{ .glyph = 42 } });
}

test "a box that starts after the ellipsis shows where the block has room for it" {
    const after = [_]Item{ .{ .paragraph = "c" }, .{ .text = "aaaaaaaa " }, .{ .inside = "i" }, .{ .text = "bb" }, .close, .close };
    var window = try clamp_test.open(&after, cut ++ ".c { box-sizing: border-box; width: 100px; padding-right: 40px }");
    defer window.deinit();
    try expectDrawn(&window, &.{ .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .glyph = 16 }, .{ .glyph = 24 }, .{ .glyph = 32 }, .{ .glyph = 40 }, .{ .box = .{ 72, 16 } }, .{ .glyph = 48 } });
}

test "a box in a layer of its own covers the ellipsis" {
    var window = try clamp_test.open(&page, cut ++ ".i { position: relative }");
    defer window.deinit();
    try expectDrawn(&window, &.{ .{ .glyph = 48 }, .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .box = .{ 24, 80 } }, .{ .glyph = 24 }, .{ .glyph = 32 }, .{ .glyph = 40 } });
}

test "a line that is cut at its left keeps its right end, and a box there goes on to the left" {
    var window = try clamp_test.open(&page, cut ++ ".c { direction: rtl }");
    defer window.deinit();
    // The line is 128 wide, so it starts at -68.
    try expectDrawn(&window, &.{ .{ .box = .{ -44, 80 } }, .{ .glyph = 4 }, .{ .glyph = 12 }, .{ .glyph = 20 }, .{ .glyph = 28 }, .{ .glyph = 44 }, .{ .glyph = 52 } });

    // The edges of a box that the ellipsis takes the place of take no room.
    const words = [_]Item{ .{ .paragraph = "c" }, .{ .inside = "i" }, .{ .text = "bb" }, .close, .{ .text = " aaaaaaaa" }, .close };
    var hidden = try clamp_test.open(&words, cut ++ ".c { direction: rtl } .i { padding: 0 6px }");
    defer hidden.deinit();
    try expectDrawn(&hidden, &.{ .{ .box = .{ -40, 28 } }, .{ .glyph = 4 }, .{ .glyph = 12 }, .{ .glyph = 20 }, .{ .glyph = 28 }, .{ .glyph = 36 }, .{ .glyph = 44 }, .{ .glyph = 52 } });
}

test "the last line of -webkit-line-clamp keeps its boxes as they were, and line-clamp ends them before the ellipsis" {
    const words = [_]Item{ .{ .bare = "c" }, .{ .text = "aa " }, .{ .inside = "i" }, .{ .text = "b bbb bbbb" }, .close, .close };
    const wrapped = ".c { white-space: normal; width: 74px; display: -webkit-box; -webkit-box-orient: vertical } .i { background-color: red } ";
    // The line is "aa b bbb", 64 wide, and the ellipsis leaves room for all of it.
    var fits = try clamp_test.open(&words, wrapped ++ ".c { -webkit-line-clamp: 1 }");
    defer fits.deinit();
    try expectDrawn(&fits, &.{ .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .box = .{ 24, 40 } }, .{ .glyph = 64 }, .{ .glyph = 24 }, .{ .glyph = 40 }, .{ .glyph = 48 }, .{ .glyph = 56 } });

    var legacy = try clamp_test.open(&words, wrapped ++ ".c { width: 66px; -webkit-line-clamp: 1 }");
    defer legacy.deinit();
    try expectDrawn(&legacy, &.{ .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .box = .{ 24, 40 } }, .{ .glyph = 56 }, .{ .glyph = 24 }, .{ .glyph = 40 }, .{ .glyph = 48 } });

    var clamped = try clamp_test.open(&words, wrapped ++ ".c { display: block; width: 66px; line-clamp: 1 }");
    defer clamped.deinit();
    try expectDrawn(&clamped, &.{ .{ .glyph = 32 }, .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .box = .{ 24, 8 } }, .{ .glyph = 24 } });
}

test "a hover look colors an ellipsis that is drawn above a box" {
    var window = try clamp_test.open(&page, cut ++ ".c { color: #ff0000 } .c:hover { color: #0000ff }");
    defer window.deinit();
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| if (record.kind == .glyph) {
        try testing.expectEqual(Color.rgb(0x0000ff), record.color);
        count += 1;
    };
    try testing.expectEqual(6, count);
}
