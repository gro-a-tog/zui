//! `hanging-punctuation` (css-text-3 §8.2) of a sheet, on the testing backend,
//! whose glyphs are half as wide as the font size.

const std = @import("std");
const testing = std.testing;
const clamp_test = @import("clamp_test.zig");
const Record = @import("../scene.zig").Record;

const wrapped = ".c { white-space: normal; width: 80px }";

/// Checks the text of each line of a paragraph of `bytes` under `sheet`, and
/// the left edge of each of its glyphs.
fn expectGlyphs(comptime bytes: []const u8, comptime sheet: []const u8, lines: []const []const u8, xs: []const f32) !void {
    var window = try clamp_test.open(&.{ .{ .paragraph = "c" }, .{ .text = bytes }, .close }, wrapped ++ sheet);
    defer window.deinit();
    try clamp_test.expectLines(&window, 0, lines, .none);
    try expectLefts(&window, xs);
}

fn expectLefts(window: anytype, xs: []const f32) !void {
    var buffer: [64]Record = undefined;
    const glyphs = try clamp_test.glyphsOf(window, &buffer);
    var lefts: [64]f32 = undefined;
    for (glyphs, lefts[0..glyphs.len]) |glyph, *left| left.* = glyph.rect.x;
    try testing.expectEqualSlices(f32, xs, lefts[0..glyphs.len]);
}

test "an opening mark hangs before the first line of its block, and takes no room there" {
    const sheet = ".c { hanging-punctuation: first }";
    try expectGlyphs("(abcdefghij (k", sheet, &.{ "(abcdefghij", "(k" }, &.{ -8, 0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 0, 8 });
    try expectGlyphs("(ab", sheet ++ ".c { text-indent: 16px }", &.{"(ab"}, &.{ 8, 16, 24 });
    try expectGlyphs("a(b", sheet, &.{"a(b"}, &.{ 0, 8, 16 });
}

test "a closing mark hangs after the last line of its block" {
    const sheet = ".c { hanging-punctuation: last }";
    try expectGlyphs("abcdefghi) klmnopqrst)", sheet, &.{ "abcdefghi)", "klmnopqrst)" }, &.{ 0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 80 });
    try expectGlyphs("ab)", sheet ++ ".c { text-align: right }", &.{"ab)"}, &.{ 64, 72, 80 });
}

test "a stop hangs at the end of any line, under allow-end where it does not fit and under force-end always" {
    const right = ".c { text-align: right }";
    try expectGlyphs("abcdefghij, kl,", ".c { hanging-punctuation: allow-end }" ++ right, &.{ "abcdefghij,", "kl," }, &.{ 0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 80, 56, 64, 72 });
    try expectGlyphs("abcdefghij, kl,", ".c { hanging-punctuation: force-end }" ++ right, &.{ "abcdefghij,", "kl," }, &.{ 0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 80, 64, 72, 80 });
}

test "a mark of a paragraph that reads to the left hangs past the edge it reads from" {
    inline for (.{
        .{ "(\u{5d0}\u{5d1}", "first", 64, 80 },
        .{ "\u{5d0}\u{5d1},", "force-end", 56, 72 },
    }) |case| {
        var window = try clamp_test.open(&.{ .{ .paragraph = "c" }, .{ .text = case[0] }, .close }, wrapped ++ ".c { hanging-punctuation: " ++ case[1] ++ "; direction: rtl }");
        defer window.deinit();
        var buffer: [8]Record = undefined;
        var left: f32 = 80;
        var right: f32 = 0;
        for (try clamp_test.glyphsOf(&window, &buffer)) |glyph| {
            left = @min(left, glyph.rect.x);
            right = @max(right, glyph.rect.x);
        }
        try testing.expectEqual(case[2], left);
        try testing.expectEqual(case[3], right);
    }
}

test "a padding between a mark and the edge of its line keeps the mark in the line" {
    const page = [_]clamp_test.Item{ .{ .paragraph = "c" }, .{ .inside = "i" }, .{ .text = "(ab," }, .close, .close };
    const sheet = wrapped ++ ".c { hanging-punctuation: first force-end }";
    {
        var window = try clamp_test.open(&page, sheet);
        defer window.deinit();
        try expectLefts(&window, &.{ -8, 0, 8, 16 });
    }
    var window = try clamp_test.open(&page, sheet ++ ".i { padding: 0 4px } .c { text-align: right }");
    defer window.deinit();
    try expectLefts(&window, &.{ 44, 52, 60, 68 });
}

test "the mark that ends the string of a clamp hangs, and a mark before the string takes its room" {
    {
        var window = try clamp_test.open(&.{ .{ .paragraph = "c" }, .{ .text = "abcdefghij\nk" }, .close }, ".c { width: 80px; hanging-punctuation: last; line-clamp: 1 \")\" }");
        defer window.deinit();
        try clamp_test.expectLines(&window, 0, &.{"abcdefghij"}, .ellipsis);
        try expectLefts(&window, &.{ 80, 0, 8, 16, 24, 32, 40, 48, 56, 64, 72 });
    }
    var window = try clamp_test.open(&.{ .{ .paragraph = "c" }, .{ .text = "abcd fghij,\nk" }, .close }, ".c { width: 80px; white-space: pre-wrap; hanging-punctuation: allow-end; line-clamp: 1 }");
    defer window.deinit();
    try clamp_test.expectLines(&window, 0, &.{"abcd"}, .ellipsis);
}
