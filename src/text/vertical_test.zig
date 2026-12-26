//! Vertical text in a frame, on the testing backend: a turned glyph is half
//! the font size along its line, and an upright one the font size.

const std = @import("std");
const testing = std.testing;
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Rect = @import("../geometry.zig").Rect;
const Writing = @import("../style/writing_mode.zig").Writing;
const TestWindow = @import("../testing.zig").Window;

/// `words` of 14 pixels, whose lines are 15 high, in a box 45 pixels square at
/// (10, 20), as one text or as the runs of a paragraph.
fn Page(comptime words: []const []const u8, comptime spacing: style.TextSpacing, comptime is_paragraph: bool) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .padding = .{ .left = 10, .top = 20 } });
            defer ui.close(root);
            ui.styleText(.{ .size = 14, .spacing = &spacing });
            if (is_paragraph) {
                const paragraph = ui.openParagraph(.{ .width = .{ .fixed = 45 }, .height = .{ .fixed = 45 } }, .{});
                defer ui.closeParagraph(paragraph);
                for (words) |word| ui.write(word, .{});
            } else {
                const box = ui.open(.{ .width = .{ .fixed = 45 }, .height = .{ .fixed = 45 } });
                defer ui.close(box);
                ui.write(words[0], .{ .wrap = .words, .width = .fill });
            }
        }
    };
}

fn expectGlyphs(window: *const TestWindow, expected: []const Rect) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .glyph) try rects.append(testing.allocator, record.rect);
    }
    try testing.expectEqualSlices(Rect, expected, rects.items);
}

fn expectPage(comptime words: []const []const u8, comptime writing: Writing, expected: []const Rect) !void {
    inline for (.{ false, true }) |is_paragraph| {
        if (is_paragraph or words.len == 1) {
            var window: TestWindow = try .init(testing.allocator, testing.io, Page(words, .{ .writing = writing }, is_paragraph), .{}, .{});
            defer window.deinit();
            try window.frame();
            try expectGlyphs(&window, expected);
        }
    }
}

const three_lines = "ab\u{6f22}\ncd\u{6f22}\nef\u{6f22}";

test "a vertical line turns Latin and stands Han upright on the central baseline" {
    // The first line is 40 to 55, with 8 of its pixels right of the baseline.
    try expectPage(&.{three_lines}, .{ .mode = .vertical_rl }, &.{
        .{ .x = 44, .y = 20, .w = 11, .h = 7 },
        .{ .x = 44, .y = 27, .w = 11, .h = 7 },
        .{ .x = 43, .y = 34, .w = 7, .h = 11 },
        .{ .x = 29, .y = 20, .w = 11, .h = 7 },
        .{ .x = 29, .y = 27, .w = 11, .h = 7 },
        .{ .x = 28, .y = 34, .w = 7, .h = 11 },
        .{ .x = 14, .y = 20, .w = 11, .h = 7 },
        .{ .x = 14, .y = 27, .w = 11, .h = 7 },
        .{ .x = 13, .y = 34, .w = 7, .h = 11 },
    });
}

test "the ascenders of a line of vertical-lr point to the block's end" {
    // The first line is 10 to 25, still with 8 pixels right of the baseline.
    try expectPage(&.{three_lines}, .{ .mode = .vertical_lr }, &.{
        .{ .x = 14, .y = 20, .w = 11, .h = 7 },
        .{ .x = 14, .y = 27, .w = 11, .h = 7 },
        .{ .x = 13, .y = 34, .w = 7, .h = 11 },
        .{ .x = 29, .y = 20, .w = 11, .h = 7 },
        .{ .x = 29, .y = 27, .w = 11, .h = 7 },
        .{ .x = 28, .y = 34, .w = 7, .h = 11 },
        .{ .x = 44, .y = 20, .w = 11, .h = 7 },
        .{ .x = 44, .y = 27, .w = 11, .h = 7 },
        .{ .x = 43, .y = 34, .w = 7, .h = 11 },
    });
}

test "a sideways line turns every glyph on the alphabetic baseline" {
    const turned = [_]Rect{
        .{ .x = 44, .y = 20, .w = 11, .h = 7 },
        .{ .x = 44, .y = 27, .w = 11, .h = 7 },
        .{ .x = 44, .y = 34, .w = 11, .h = 7 },
        .{ .x = 29, .y = 20, .w = 11, .h = 7 },
        .{ .x = 29, .y = 27, .w = 11, .h = 7 },
        .{ .x = 29, .y = 34, .w = 11, .h = 7 },
        .{ .x = 14, .y = 20, .w = 11, .h = 7 },
        .{ .x = 14, .y = 27, .w = 11, .h = 7 },
        .{ .x = 14, .y = 34, .w = 11, .h = 7 },
    };
    try expectPage(&.{three_lines}, .{ .mode = .sideways_rl }, &turned);
    try expectPage(&.{three_lines}, .{ .mode = .vertical_rl, .orientation = .sideways }, &turned);
    // Upward, from the bottom left corner at (10, 65).
    try expectPage(&.{three_lines}, .{ .mode = .sideways_lr }, &.{
        .{ .x = 10, .y = 58, .w = 11, .h = 7 },
        .{ .x = 10, .y = 51, .w = 11, .h = 7 },
        .{ .x = 10, .y = 44, .w = 11, .h = 7 },
        .{ .x = 25, .y = 58, .w = 11, .h = 7 },
        .{ .x = 25, .y = 51, .w = 11, .h = 7 },
        .{ .x = 25, .y = 44, .w = 11, .h = 7 },
        .{ .x = 40, .y = 58, .w = 11, .h = 7 },
        .{ .x = 40, .y = 51, .w = 11, .h = 7 },
        .{ .x = 40, .y = 44, .w = 11, .h = 7 },
    });
}

test "text-orientation: upright stands Latin and Hebrew upright, from the top down (css-writing-modes-4 5.1)" {
    const upright = [_]Rect{
        .{ .x = 43, .y = 20, .w = 7, .h = 11 },
        .{ .x = 43, .y = 34, .w = 7, .h = 11 },
        .{ .x = 43, .y = 48, .w = 7, .h = 11 },
    };
    try expectPage(&.{"abc"}, .{ .mode = .vertical_rl, .orientation = .upright }, &upright);
    try expectPage(&.{"\u{5d0}\u{5d1}\u{5d2}"}, .{ .mode = .vertical_rl, .orientation = .upright }, &upright);
    try expectPage(&.{ "\u{5d0}", "\u{5d1}\u{5d2}" }, .{ .mode = .vertical_rl, .orientation = .upright }, &upright);
}

test "a character of the orientation Tr lies on its side without a glyph for a vertical line (UAX #50 3.1)" {
    // The testing stack has one for the full stop, whose orientation is Tu, and
    // none for the bracket.
    try expectPage(&.{ "\u{3002}", "\u{300c}" }, .{ .mode = .vertical_rl }, &.{
        .{ .x = 43, .y = 20, .w = 7, .h = 11 },
        .{ .x = 44, .y = 34, .w = 11, .h = 7 },
    });
}

test "a warm frame of vertical text allocates nothing" {
    inline for (.{ false, true }) |is_paragraph| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: TestWindow = try .init(failing.allocator(), testing.io, Page(&.{three_lines}, .{ .writing = .{ .mode = .vertical_lr } }, is_paragraph), .{}, .{});
        defer window.deinit();
        for (0..2) |_| {
            window.invalidate();
            try window.frame();
        }
        for (0..2) |_| {
            const before = failing;
            window.invalidate();
            try window.frame();
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.resize_index, failing.resize_index);
        }
    }
}
