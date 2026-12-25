//! `wrap-inside: avoid` (css-text-4 §5.2) of a sheet, on the testing backend,
//! whose glyphs are half as wide as the font size.

const clamp_test = @import("clamp_test.zig");
const Item = clamp_test.Item;

const avoid = ".c { white-space: normal; width: 56px } .i { wrap-inside: avoid }";

fn expectLines(comptime items: []const Item, comptime sheet: []const u8, lines: []const []const u8) !void {
    var window = try clamp_test.open([_]Item{.{ .paragraph = "c" }} ++ items ++ [_]Item{.close}, sheet);
    defer window.deinit();
    try clamp_test.expectLines(&window, 0, lines, .none);
}

test "a line ends before an inline box that avoids a break, and inside it only where nothing else fits" {
    const page = [_]Item{ .{ .text = "aa " }, .{ .inside = "i" }, .{ .text = "bb cc" }, .close, .{ .text = " dd" } };
    try expectLines(&page, ".c { white-space: normal; width: 56px }", &.{ "aa bb", "cc dd" });
    try expectLines(&page, avoid, &.{ "aa", "bb cc", "dd" });
    try expectLines(&page, avoid ++ ".c { width: 32px }", &.{ "aa", "bb", "cc", "dd" });
}

test "a line ends inside the outer of two boxes that avoid a break before it ends inside the inner" {
    try expectLines(&.{ .{ .inside = "i" }, .{ .text = "aa " }, .{ .inside = "i" }, .{ .text = "bb cc" }, .close, .close }, avoid, &.{ "aa", "bb cc" });
    try expectLines(&.{ .{ .inside = "i" }, .{ .text = "aa " }, .{ .inside = "j" }, .{ .text = "bb cc" }, .close, .close }, avoid, &.{ "aa bb", "cc" });
}

test "a break after a solidus outside a box that avoids one goes before a space inside" {
    const page = [_]Item{ .{ .text = "a/" }, .{ .inside = "i" }, .{ .text = "bb cc" }, .close };
    try expectLines(&page, avoid ++ ".c { width: 48px }", &.{ "a/", "bb cc" });
    try expectLines(&page, ".c { white-space: normal; width: 48px } .i { wrap-inside: auto }", &.{ "a/bb", "cc" });
    // Of two places outside the box, the one after a solidus ranks last.
    const ranked = [_]Item{ .{ .text = "aa b/" }, .{ .inside = "i" }, .{ .text = "bb cc" }, .close };
    try expectLines(&ranked, avoid ++ ".c { width: 64px }", &.{ "aa", "b/bb cc" });
}
