//! The boxes on a line that `text-overflow` or `-webkit-line-clamp` cuts, on the
//! testing backend, whose glyphs are half as wide as the font size.

const std = @import("std");
const testing = std.testing;
const clamp_test = @import("clamp_test.zig");
const Color = @import("../geometry.zig").Color;
const Item = clamp_test.Item;
const Ui = @import("../Ui.zig");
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

test "an ellipsis goes above a box whose letters have a shadow" {
    var window = try clamp_test.open(&page, cut ++ ".c { text-shadow: 100px 0 blue }");
    defer window.deinit();
    // Each text comes after its shadow.
    try expectDrawn(&window, &.{
        .{ .glyph = 148 },
        .{ .glyph = 100 },
        .{ .glyph = 108 },
        .{ .glyph = 0 },
        .{ .glyph = 8 },
        .{ .box = .{ 24, 80 } },
        .{ .glyph = 48 },
        .{ .glyph = 124 },
        .{ .glyph = 132 },
        .{ .glyph = 140 },
        .{ .glyph = 24 },
        .{ .glyph = 32 },
        .{ .glyph = 40 },
    });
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

    const letters = [_]Item{ .{ .paragraph = "c" }, .{ .text = "bb aaaaaaaa" }, .close };
    var lettered = try clamp_test.open(&letters, cut ++ ".c { direction: rtl } .c::first-letter { padding: 0 6px; background-color: red }");
    defer lettered.deinit();
    try expectDrawn(&lettered, &.{ .{ .glyph = 4 }, .{ .box = .{ -40, 20 } }, .{ .glyph = 12 }, .{ .glyph = 20 }, .{ .glyph = 28 }, .{ .glyph = 36 }, .{ .glyph = 44 }, .{ .glyph = 52 } });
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

test "a link in a cut title whose background appears on hover has the ellipsis above it" {
    var window = try clamp_test.open(&page, cut ++ ".i { background-color: transparent } .i:hover { background-color: red }");
    defer window.deinit();
    const glyphs = [_]Drawn{ .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .glyph = 48 }, .{ .glyph = 24 }, .{ .glyph = 32 }, .{ .glyph = 40 } };
    try expectDrawn(&window, &glyphs);
    try window.dispatch(.{ .pointer_move = .{ .x = 30, .y = 5 } });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try expectDrawn(&window, glyphs[0..2] ++ [_]Drawn{.{ .box = .{ 24, 80 } }} ++ glyphs[2..]);
    try window.dispatch(.{ .pointer_move = .{ .x = 200, .y = 200 } });
    try window.frame();
    try expectDrawn(&window, &glyphs);
}

test "a cut line's box that reaches into the line before covers its letters, under the ellipses" {
    const lines = [_]Item{
        .{ .paragraph = "c" },
        .{ .inside = "i" },
        .{ .text = "aaaaaaaa" },
        .close,
        .{ .text = "\n" },
        .{ .inside = "i" },
        .{ .text = "bbbbbbbb" },
        .close,
        .close,
    };
    var window = try clamp_test.open(&lines, cut ++ ".c { width: 24px } .i { padding: 2px 0 }");
    defer window.deinit();
    const line = [_]Drawn{ .{ .box = .{ 0, 64 } }, .{ .glyph = 0 }, .{ .glyph = 8 } };
    try expectDrawn(&window, &(line ++ line ++ [_]Drawn{ .{ .glyph = 16 }, .{ .glyph = 16 } }));
}

/// A paragraph of lines that are each too wide and end in a box each.
const Listing = struct {
    pub const Props = struct { lines: u32 };

    pub fn render(_: *Listing, ui: *Ui, props: Props) !void {
        fill(ui, props.lines);
    }

    fn fill(ui: *Ui, lines: u32) void {
        const paragraph = ui.openParagraph(.{ .classes = comptime &.{.fromName("c")}, .display = .block }, .{});
        defer ui.closeParagraph(paragraph);
        for (0..lines) |line| {
            ui.write(if (line == 0) "aaaa " else "\naaaa ", .{});
            const inside = ui.open(.{ .classes = comptime &.{.fromName("i")}, .display = .@"inline" });
            defer ui.close(inside);
            ui.write("bbbbbb", .{});
        }
    }
};

const listing_options: Window.Options = .{ .sheet = ".c { font-size: 16px; white-space: pre }" ++ cut, .size = .{ .w = 800, .h = 4000 } };

test "the marks of a paragraph are drawn again once, however many of its boxes they cut" {
    var counts: [2]usize = undefined;
    for (&counts, [_]u32{ 40, 80 }) |*count, lines| {
        var window: Window = try .init(testing.allocator, testing.io, Listing, .{ .lines = lines }, listing_options);
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        count.* = records.len;
    }
    // Five letters, a box, an ellipsis and what is left where the ellipsis was.
    try testing.expectEqual([2]usize{ 40 * 8, 80 * 8 }, counts);
}

test "a warm frame of a paragraph whose lines are cut in their boxes allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: Window = try .init(failing.allocator(), testing.io, Listing, .{ .lines = 40 }, listing_options);
    defer window.deinit();
    for (0..2) |_| {
        window.invalidate();
        try window.frame();
    }
    const allocated_bytes = failing.allocated_bytes;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
}

/// A positioned box or `boxes` that are not, before a paragraph of one line that is cut
/// in a box.
const Pinned = struct {
    pub const Props = struct { boxes: *const u32 };

    pub fn render(_: *Pinned, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        if (props.boxes.* == 0) ui.close(ui.open(.{ .position = .relative }));
        for (0..props.boxes.*) |_| ui.close(ui.open(.{}));
        Listing.fill(ui, 1);
    }
};

test "the ellipsis of a cut line is above its box in a view that positioned an element once and has grown since" {
    var boxes: u32 = 0;
    var window: Window = try .init(testing.allocator, testing.io, Pinned, .{ .boxes = &boxes }, listing_options);
    defer window.deinit();
    for ([_]u32{ 0, 1, 8 }) |next| {
        boxes = next;
        window.invalidate();
        try window.frame();
        try expectDrawn(&window, &.{ .{ .glyph = 0 }, .{ .glyph = 8 }, .{ .glyph = 16 }, .{ .glyph = 24 }, .{ .box = .{ 40, 48 } }, .{ .glyph = 48 }, .{ .glyph = 40 } });
    }
}
