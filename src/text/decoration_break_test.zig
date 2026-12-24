//! `box-decoration-break: clone` (css-break-3 §5.4) of an inline box, on the
//! testing backend, whose glyphs are half as wide as the font size and lines
//! as high.

const std = @import("std");
const testing = std.testing;
const clamp_test = @import("clamp_test.zig");
const Item = clamp_test.Item;
const Record = @import("../scene.zig").Record;
const Window = @import("../testing.zig").Window;

const boxed = ".c { white-space: normal; width: 56px } .i { background-color: red; padding: 0 4px 0 8px; box-decoration-break: clone }";

/// A page of one paragraph of class `c` that holds `items`.
fn open(comptime items: []const Item, comptime sheet: []const u8) !Window {
    return clamp_test.open([_]Item{.{ .paragraph = "c" }} ++ items ++ [_]Item{.close}, sheet);
}

/// Checks the left edge and the width of each fragment the window painted, and
/// the left edge of each glyph, in the order of the paint.
fn expectPainted(window: *const Window, fragments: []const [2]f32, glyphs: []const f32) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var quads: std.ArrayList([2]f32) = .empty;
    defer quads.deinit(testing.allocator);
    var pens: std.ArrayList(f32) = .empty;
    defer pens.deinit(testing.allocator);
    for (records) |record| switch (record.kind) {
        .quad => if (record.color.a != 0) try quads.append(testing.allocator, .{ record.rect.x, record.rect.w }),
        .glyph => try pens.append(testing.allocator, record.rect.x),
        else => {},
    };
    try testing.expectEqualSlices([2]f32, fragments, quads.items);
    try testing.expectEqualSlices(f32, glyphs, pens.items);
}

/// Checks which fragments the window painted have a right border.
fn expectRightBorders(window: *const Window, expected: []const bool) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var at: usize = 0;
    for (records) |record| if (record.kind == .quad and record.color.a != 0) {
        try testing.expectEqual(expected[at], record.b[1] != 0);
        at += 1;
    };
    try testing.expectEqual(expected.len, at);
}

test "each line of a cloned inline box has both its edges, and ends where they fit" {
    const page = [_]Item{ .{ .inside = "i" }, .{ .text = "aa bb cc" }, .close };
    var window = try open(&page, boxed);
    defer window.deinit();
    try clamp_test.expectLines(&window, 0, &.{ "aa bb", "cc" }, .none);
    try expectPainted(&window, &.{ .{ 0, 52 }, .{ 0, 28 } }, &.{ 8, 16, 32, 40, 8, 16 });

    var narrow = try open(&page, boxed ++ ".c { width: 50px }");
    defer narrow.deinit();
    try clamp_test.expectLines(&narrow, 0, &.{ "aa", "bb", "cc" }, .none);
}

test "a line repeats the edges of each cloned box around its break, the outer one's outside" {
    const page = [_]Item{ .{ .inside = "o" }, .{ .text = "x" }, .{ .inside = "i" }, .{ .text = "aa bb" }, .close, .{ .text = "y" }, .close };
    const nested = boxed ++ ".c { width: 48px } .o { background-color: blue; padding: 0 2px 0 3px; margin: 0 1px 0 5px; box-decoration-break: clone }";
    var window = try open(&page, nested);
    defer window.deinit();
    try clamp_test.expectLines(&window, 0, &.{ "xaa", "bby" }, .none);
    // The first line is 5 + 3 + 8 + 8 + 16 + 4 + 2 + 1 wide, and so is the second.
    try expectPainted(&window, &.{ .{ 5, 41 }, .{ 5, 41 }, .{ 16, 28 }, .{ 8, 28 } }, &.{ 8, 24, 32, 16, 24, 36 });

    // An outer box that is not cloned goes on behind the edge that is.
    var sliced = try open(&page, nested ++ ".o { box-decoration-break: slice }");
    defer sliced.deinit();
    try clamp_test.expectLines(&sliced, 0, &.{ "xaa", "bby" }, .none);
    try expectPainted(&sliced, &.{ .{ 5, 39 }, .{ 0, 38 }, .{ 16, 28 }, .{ 0, 28 } }, &.{ 8, 24, 32, 8, 16, 28 });
}

test "the lines of a cloned box align with the edges they repeat" {
    const page = [_]Item{ .{ .inside = "i" }, .{ .text = "aa bb cc" }, .close };
    var right = try open(&page, boxed ++ ".c { text-align: right }");
    defer right.deinit();
    try expectPainted(&right, &.{ .{ 4, 52 }, .{ 28, 28 } }, &.{ 12, 20, 36, 44, 36, 44 });

    var justified = try open(&page, boxed ++ ".c { text-align: justify }");
    defer justified.deinit();
    try expectPainted(&justified, &.{ .{ 0, 56 }, .{ 0, 28 } }, &.{ 8, 16, 36, 44, 8, 16 });
}

test "the hyphen of a line stands inside the edge that a cloned box repeats after it" {
    const page = [_]Item{ .{ .inside = "i" }, .{ .text = "aa bb\u{ad}cc" }, .close };
    var window = try open(&page, boxed ++ ".c { width: 60px }");
    defer window.deinit();
    try expectPainted(&window, &.{ .{ 0, 60 }, .{ 0, 28 } }, &.{ 8, 16, 32, 40, 48, 8, 16 });

    // With the edge, the hyphen does not fit.
    var narrow = try open(&page, boxed ++ ".c { width: 59px }");
    defer narrow.deinit();
    try expectPainted(&narrow, &.{ .{ 0, 28 }, .{ 0, 52 } }, &.{ 8, 16, 8, 16, 24, 32, 40 });
}

test "the ellipsis of a clamp stands after the edge that a cloned box repeats, and that of text-overflow in its place" {
    const page = [_]Item{ .{ .inside = "i" }, .{ .text = "aa bb cc" }, .close };
    var window = try open(&page, boxed ++ ".c { width: 60px; line-clamp: 1 }");
    defer window.deinit();
    try expectPainted(&window, &.{.{ 0, 52 }}, &.{ 52, 8, 16, 32, 40 });

    // With the edge, the second word leaves the ellipsis no room.
    var narrow = try open(&page, boxed ++ ".c { width: 59px; line-clamp: 1 }");
    defer narrow.deinit();
    try expectPainted(&narrow, &.{.{ 0, 28 }}, &.{ 28, 8, 16 });

    const border = ".c { white-space: pre; width: 48px; overflow: hidden; text-overflow: ellipsis } .i { border-right: 2px solid blue; padding-right: 2px }";
    var cut = try open(&.{ .{ .inside = "i" }, .{ .text = "aa bb\ncc" }, .close }, boxed ++ border);
    defer cut.deinit();
    try clamp_test.expectLines(&cut, 0, &.{ "aa b", "cc" }, .none);
    try expectPainted(&cut, &.{ .{ 0, 40 }, .{ 0, 28 } }, &.{ 40, 8, 16, 32, 8, 16 });
    try expectRightBorders(&cut, &.{ false, true });
}

test "a cloned box in a right-to-left paragraph repeats its right edge at the start of a line" {
    const page = [_]Item{ .{ .inside = "i" }, .{ .text = "אב גד הו" }, .close };
    var window = try open(&page, boxed ++ ".c { direction: rtl }");
    defer window.deinit();
    try expectPainted(&window, &.{ .{ 4, 52 }, .{ 28, 28 } }, &.{ 44, 36, 20, 12, 44, 36 });
}

test "the narrowest a paragraph gets counts the edges that a cloned box repeats" {
    const page = [_]Item{ .{ .inside = "i" }, .{ .text = "aa bbb cc" }, .close };
    const narrowest = ".c { width: min-content; background-color: blue }";
    var window = try open(&page, boxed ++ narrowest);
    defer window.deinit();
    try clamp_test.expectLines(&window, 0, &.{ "aa", "bbb", "cc" }, .none);
    try expectPainted(&window, &.{ .{ 0, 36 }, .{ 0, 28 }, .{ 0, 36 }, .{ 0, 28 } }, &.{ 8, 16, 8, 16, 24, 8, 16 });
}

test "text-decoration-inset insets each line of a cloned box, by a share of that line (css-text-decor-4 §2.9.1)" {
    const page = [_]Item{ .{ .inside = "u" }, .{ .text = "aa bb cc" }, .close };
    const wrapped = ".c { white-space: normal; width: 56px }";
    const lined = "{ text-decoration: underline; text-decoration-inset: 25%; box-decoration-break: clone }";
    inline for (.{ ".u ", ".c " }) |class| {
        var window = try open(&page, wrapped ++ class ++ lined);
        defer window.deinit();
        try expectPainted(&window, &.{ .{ 10, 20 }, .{ 4, 8 } }, &.{ 0, 8, 24, 32, 0, 8 });
    }
    // A share of a sliced box is of all of it.
    var sliced = try open(&page, wrapped ++ ".u " ++ lined ++ ".u { box-decoration-break: slice }");
    defer sliced.deinit();
    try expectPainted(&sliced, &.{ .{ 14, 26 }, .{ 0, 2 } }, &.{ 0, 8, 24, 32, 0, 8 });
}
