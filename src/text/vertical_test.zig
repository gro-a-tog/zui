//! Vertical text in a frame, on the testing backend: a turned glyph is half
//! the font size along its line, and an upright one the font size.

const std = @import("std");
const testing = std.testing;
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Emphasis = style.Emphasis;
const Ui = @import("../Ui.zig");
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const Size = geometry.Size;
const Writing = @import("../style/writing_mode.zig").Writing;
const Core = @import("../Window.zig");
const Tape = @import("../Tape.zig");
const TestWindow = @import("../testing.zig").Window;
const clamp_test = @import("clamp_test.zig");

/// The window of a page, whose right edge is that of the box.
const page_size: Size = .{ .w = 55, .h = 65 };

/// `words` of 14 pixels, whose lines are 15 high, in a box 45 pixels square at
/// (10, 20), as one text or as the runs of a paragraph.
fn Page(comptime words: []const []const u8, comptime spacing: style.TextSpacing, comptime is_paragraph: bool) type {
    return DecoratedPage(words, spacing, is_paragraph, null);
}

/// `Page` whose box draws `decoration`.
fn DecoratedPage(comptime words: []const []const u8, comptime spacing: style.TextSpacing, comptime is_paragraph: bool, comptime decoration: ?style.TextDecoration) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .padding = .{ .left = 10, .top = 20 } });
            defer ui.close(root);
            ui.styleText(.{ .size = 14, .spacing = &spacing });
            if (is_paragraph) {
                const paragraph = ui.openParagraph(.{ .width = .{ .fixed = 45 }, .height = .{ .fixed = 45 } }, .{});
                defer ui.closeParagraph(paragraph);
                if (decoration) |declared| ui.decorateText(declared);
                for (words) |word| ui.write(word, .{});
            } else {
                const box = ui.open(.{ .width = .{ .fixed = 45 }, .height = .{ .fixed = 45 } });
                defer ui.close(box);
                if (decoration) |declared| ui.decorateText(declared);
                ui.write(words[0], .{ .wrap = .words, .width = .fill });
            }
        }
    };
}

fn expectGlyphs(window: *const TestWindow, expected: []const Rect) !void {
    return expectRecords(window, .glyph, expected);
}

fn expectRecords(window: *const TestWindow, kind: scene.Record.Kind, expected: []const Rect) !void {
    const places = try placesOf(window, kind);
    defer testing.allocator.free(places);
    try testing.expectEqualSlices(Rect, expected, places);
}

/// The places on the screen of the records of `kind`, in the order they paint,
/// which the caller frees with `testing.allocator`.
fn placesOf(window: *const TestWindow, kind: scene.Record.Kind) ![]Rect {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var rects: std.ArrayList(Rect) = .empty;
    errdefer rects.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == kind) try rects.append(testing.allocator, record.rect);
    }
    return rects.toOwnedSlice(testing.allocator);
}

fn expectPage(comptime words: []const []const u8, comptime spacing: style.TextSpacing, expected: []const Rect) !void {
    inline for (.{ false, true }) |is_paragraph| {
        if (is_paragraph or words.len == 1) {
            var window: TestWindow = try .init(testing.allocator, testing.io, Page(words, spacing, is_paragraph), .{}, .{ .size = page_size });
            defer window.deinit();
            try window.frame();
            try expectGlyphs(&window, expected);
        }
    }
}

const three_lines = "ab\u{6f22}\ncd\u{6f22}\nef\u{6f22}";

test "a vertical line turns Latin and stands Han upright on the central baseline" {
    // The first line is 40 to 55, and its baseline is in the middle of it.
    try expectPage(&.{three_lines}, .{ .writing = .{ .mode = .vertical_rl } }, &.{
        .{ .x = 44, .y = 20, .w = 11, .h = 7 },
        .{ .x = 44, .y = 27, .w = 11, .h = 7 },
        .{ .x = 44, .y = 34, .w = 7, .h = 11 },
        .{ .x = 29, .y = 20, .w = 11, .h = 7 },
        .{ .x = 29, .y = 27, .w = 11, .h = 7 },
        .{ .x = 29, .y = 34, .w = 7, .h = 11 },
        .{ .x = 14, .y = 20, .w = 11, .h = 7 },
        .{ .x = 14, .y = 27, .w = 11, .h = 7 },
        .{ .x = 14, .y = 34, .w = 7, .h = 11 },
    });
}

test "the ascenders of a line of vertical-lr point to the block's end" {
    // The first line is 10 to 25, and its baseline is in the middle of it too.
    try expectPage(&.{three_lines}, .{ .writing = .{ .mode = .vertical_lr } }, &.{
        .{ .x = 14, .y = 20, .w = 11, .h = 7 },
        .{ .x = 14, .y = 27, .w = 11, .h = 7 },
        .{ .x = 14, .y = 34, .w = 7, .h = 11 },
        .{ .x = 29, .y = 20, .w = 11, .h = 7 },
        .{ .x = 29, .y = 27, .w = 11, .h = 7 },
        .{ .x = 29, .y = 34, .w = 7, .h = 11 },
        .{ .x = 44, .y = 20, .w = 11, .h = 7 },
        .{ .x = 44, .y = 27, .w = 11, .h = 7 },
        .{ .x = 44, .y = 34, .w = 7, .h = 11 },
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
    try expectPage(&.{three_lines}, .{ .writing = .{ .mode = .sideways_rl } }, &turned);
    try expectPage(&.{three_lines}, .{ .writing = .{ .mode = .vertical_rl, .orientation = .sideways } }, &turned);
    // Upward, from the bottom left corner at (10, 65).
    try expectPage(&.{three_lines}, .{ .writing = .{ .mode = .sideways_lr } }, &.{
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
        .{ .x = 44, .y = 20, .w = 7, .h = 11 },
        .{ .x = 44, .y = 34, .w = 7, .h = 11 },
        .{ .x = 44, .y = 48, .w = 7, .h = 11 },
    };
    try expectPage(&.{"abc"}, .{ .writing = .{ .mode = .vertical_rl, .orientation = .upright } }, &upright);
    try expectPage(&.{"\u{5d0}\u{5d1}\u{5d2}"}, .{ .writing = .{ .mode = .vertical_rl, .orientation = .upright } }, &upright);
    try expectPage(&.{ "\u{5d0}", "\u{5d1}\u{5d2}" }, .{ .writing = .{ .mode = .vertical_rl, .orientation = .upright } }, &upright);
}

test "a character of the orientation Tr lies on its side without a glyph for a vertical line (UAX #50 3.1)" {
    // The testing stack has one for the full stop, whose orientation is Tu, and
    // none for the bracket.
    try expectPage(&.{ "\u{3002}", "\u{300c}" }, .{ .writing = .{ .mode = .vertical_rl } }, &.{
        .{ .x = 44, .y = 20, .w = 7, .h = 11 },
        .{ .x = 44, .y = 34, .w = 11, .h = 7 },
    });
}

fn expectLines(comptime word: []const u8, comptime spacing: style.TextSpacing, comptime decoration: style.TextDecoration, expected: []const Rect) !void {
    var window: TestWindow = try .init(testing.allocator, testing.io, DecoratedPage(&.{word}, spacing, true, decoration), .{}, .{ .size = page_size });
    defer window.deinit();
    try window.frame();
    try expectRecords(&window, .quad, expected);
}

test "an underline of a vertical line goes on the side that its position or its language says, and the overline on the other (css-text-decor-4 2.7)" {
    // The text of the first line is 40 to 55 in vertical-rl, and 10 to 25 in
    // vertical-lr, whose ascenders point the same way.
    const left: Rect = .{ .x = 38, .y = 20, .w = 1, .h = 28 };
    // An underline on the right stands where an overline does.
    const right: Rect = .{ .x = 55, .y = 20, .w = 1, .h = 28 };
    const word = "ab\u{6f22}";
    const vertical_rl: Writing = .{ .mode = .vertical_rl };
    try expectLines(word, .{ .writing = vertical_rl }, .underline, &.{left});
    try expectLines(word, .{ .writing = .{ .mode = .vertical_lr } }, .underline, &.{.{ .x = 8, .y = 20, .w = 1, .h = 28 }});
    try expectLines(word, .{ .writing = vertical_rl, .variant = .{ .language = .of("ja") } }, .underline, &.{right});
    try expectLines(word, .{ .writing = vertical_rl, .variant = .{ .language = .of("ja") } }, .{ .line = .{ .underline = true }, .underline_position = .{ .side = .left } }, &.{left});
    try expectLines(word, .{ .writing = vertical_rl }, .{ .line = .{ .underline = true }, .underline_position = .{ .side = .right }, .underline_offset = .{ .length = 4 } }, &.{.{ .x = 58, .y = 20, .w = 1, .h = 28 }});
    // The overline crosses the text from inside, and moves over when the
    // underline takes its side.
    try expectLines(word, .{ .writing = vertical_rl }, .{ .line = .{ .overline = true }, .skip_ink = .none }, &.{right});
    try expectLines(word, .{ .writing = vertical_rl }, .{ .line = .{ .overline = true }, .underline_position = .{ .side = .right } }, &.{left});
}

test "an underline of a sideways line stands beside the alphabetic baseline" {
    // The baseline is at 44, and at 21 where the lines run up from (10, 65).
    try expectLines("abc", .{ .writing = .{ .mode = .sideways_rl } }, .underline, &.{.{ .x = 42, .y = 20, .w = 1, .h = 21 }});
    try expectLines("abc", .{ .writing = .{ .mode = .vertical_rl, .orientation = .sideways } }, .underline, &.{.{ .x = 42, .y = 20, .w = 1, .h = 21 }});
    try expectLines("abc", .{ .writing = .{ .mode = .sideways_lr } }, .underline, &.{.{ .x = 22, .y = 44, .w = 1, .h = 21 }});
}

test "an underline of a vertical line skips the ink of the turned glyphs it crosses" {
    // The boxes of the letters fill 7 of 7 pixels, and leave no line. The
    // upright glyph cuts none.
    const raised: style.TextDecoration = .{ .line = .{ .underline = true }, .underline_offset = .{ .length = -8 } };
    try expectLines("ab\u{6f22}", .{ .writing = .{ .mode = .vertical_rl } }, raised, &.{.{ .x = 47, .y = 35, .w = 1, .h = 13 }});
}

const dotted: Emphasis = .{ .mark = .of("x") };
const dotted_left: Emphasis = .{ .mark = .of("x"), .position = .{ .vertical = .left } };

test "the marks of a vertical line stand upright at its right or its left, each beside the middle of its character (css-text-decor-4 3.4)" {
    try expectPage(&.{"a\u{6f22}"}, .{ .writing = .{ .mode = .vertical_rl }, .emphasis = &dotted }, &.{
        .{ .x = 37, .y = 20, .w = 11, .h = 7 },
        .{ .x = 37, .y = 27, .w = 7, .h = 11 },
        .{ .x = 49, .y = 20, .w = 4, .h = 5 },
        .{ .x = 49, .y = 31, .w = 4, .h = 5 },
    });
    try expectPage(&.{"a\u{6f22}"}, .{ .writing = .{ .mode = .vertical_rl }, .emphasis = &dotted_left }, &.{
        .{ .x = 44, .y = 20, .w = 11, .h = 7 },
        .{ .x = 44, .y = 27, .w = 7, .h = 11 },
        .{ .x = 34, .y = 20, .w = 4, .h = 5 },
        .{ .x = 34, .y = 31, .w = 4, .h = 5 },
    });
    try expectPage(&.{"a\u{6f22}"}, .{ .writing = .{ .mode = .vertical_lr }, .emphasis = &dotted }, &.{
        .{ .x = 14, .y = 20, .w = 11, .h = 7 },
        .{ .x = 14, .y = 27, .w = 7, .h = 11 },
        .{ .x = 26, .y = 20, .w = 4, .h = 5 },
        .{ .x = 26, .y = 31, .w = 4, .h = 5 },
    });
    try expectPage(&.{"a\u{6f22}"}, .{ .writing = .{ .mode = .sideways_lr }, .emphasis = &dotted }, &.{
        .{ .x = 17, .y = 58, .w = 11, .h = 7 },
        .{ .x = 17, .y = 51, .w = 11, .h = 7 },
        .{ .x = 10, .y = 59, .w = 5, .h = 4 },
        .{ .x = 10, .y = 52, .w = 5, .h = 4 },
    });
}

const all_combined: Writing = .{ .mode = .vertical_rl, .combine = .all };

test "characters that share the room of one stand in the middle of its square, narrowed where they are wider (css-writing-modes-4 9.1.2)" {
    // Two are as wide as the square. Three are half as wide again, and each has
    // two thirds of its width.
    try expectPage(&.{"12"}, .{ .writing = all_combined }, &.{
        .{ .x = 40, .y = 20, .w = 7, .h = 11 },
        .{ .x = 47, .y = 20, .w = 7, .h = 11 },
    });
    try expectPage(&.{"123"}, .{ .writing = all_combined }, &.{
        .{ .x = 40, .y = 20, .w = 5, .h = 11 },
        .{ .x = 45, .y = 20, .w = 5, .h = 11 },
        .{ .x = 49, .y = 20, .w = 5, .h = 11 },
    });
    try expectPage(&.{"\u{6f22}12\u{6f22}"}, .{ .writing = .{ .mode = .vertical_rl, .combine = .digits_2 } }, &.{
        .{ .x = 44, .y = 20, .w = 7, .h = 11 },
        .{ .x = 40, .y = 34, .w = 7, .h = 11 },
        .{ .x = 47, .y = 34, .w = 7, .h = 11 },
        .{ .x = 44, .y = 48, .w = 7, .h = 11 },
    });
}

test "characters that share the room of one take no letter spacing, and have one mark over them" {
    try expectPage(&.{"12\u{6f22}"}, .{ .writing = .{ .mode = .vertical_rl, .combine = .digits_2 }, .letter_spacing = 3, .emphasis = &dotted }, &.{
        .{ .x = 33, .y = 20, .w = 7, .h = 11 },
        .{ .x = 40, .y = 20, .w = 7, .h = 11 },
        .{ .x = 37, .y = 34, .w = 7, .h = 11 },
        .{ .x = 49, .y = 24, .w = 4, .h = 5 },
        .{ .x = 49, .y = 38, .w = 4, .h = 5 },
    });
}

/// Checks which glyphs of a vertical paragraph in class `c` that holds `items`
/// stand upright, as those that share the room of one do and no other digit:
/// a letter for each, `u` for one that does.
fn expectUpright(comptime items: []const clamp_test.Item, comptime sheet: []const u8, expected: []const u8) !void {
    const page = comptime [_]clamp_test.Item{.{ .paragraph = "c" }} ++ items[0..].* ++ [_]clamp_test.Item{.close};
    var window: TestWindow = try .init(testing.allocator, testing.io, clamp_test.Page(&page), .{}, .{
        .sheet = ".c { writing-mode: vertical-rl; font-size: 16px; white-space: pre; height: 200px }" ++ sheet,
        .size = .{ .w = 100, .h = 200 },
    });
    defer window.deinit();
    try window.frame();
    const places = try placesOf(&window, .glyph);
    defer testing.allocator.free(places);
    var found: std.ArrayList(u8) = .empty;
    defer found.deinit(testing.allocator);
    for (places) |place| try found.append(testing.allocator, if (place.w < place.h) 'u' else '-');
    try testing.expectEqualStrings(expected, found.items);
}

/// The glyphs of a paragraph that `items` make, whose elements in class `t` share
/// the room of one character.
fn combinedPlaces(comptime items: []const clamp_test.Item) ![]Rect {
    const page = comptime [_]clamp_test.Item{.{ .paragraph = "c" }} ++ items[0..].* ++ [_]clamp_test.Item{.close};
    var window: TestWindow = try .init(testing.allocator, testing.io, clamp_test.Page(&page), .{}, .{
        .sheet = ".c { writing-mode: vertical-rl; font-size: 16px; white-space: normal; height: 200px } .t { text-combine-upright: all }",
        .size = .{ .w = 100, .h = 200 },
    });
    defer window.deinit();
    try window.frame();
    return placesOf(&window, .glyph);
}

test "characters that share the room of one collapse their spaces apart from the text around them (css-writing-modes-4 9.1.2)" {
    const expected = try combinedPlaces(&.{ .{ .text = "a " }, .{ .inside = "t" }, .{ .text = "12" }, .close, .{ .text = " b" } });
    defer testing.allocator.free(expected);
    try testing.expectEqual(4, expected.len);
    try testing.expect(expected[3].y > expected[2].y + 16);
    inline for (.{ "12 ", " 12", " 12 " }) |spaced| {
        const places = try combinedPlaces(&.{ .{ .text = "a " }, .{ .inside = "t" }, .{ .text = spaced }, .close, .{ .text = " b" } });
        defer testing.allocator.free(places);
        try testing.expectEqualSlices(Rect, expected, places);
    }
}

test "digits that the edge of a box cuts share no room, unless what is past it combines none (css-writing-modes-4 9.1.1)" {
    const four = ".t { text-combine-upright: digits 4 }";
    // The specification's own examples.
    try expectUpright(&.{ .{ .inside = "t" }, .{ .text = "12" }, .{ .inside = "s" }, .{ .text = "34" }, .close, .close }, four, "----");
    try expectUpright(&.{ .{ .text = "12" }, .{ .inside = "t" }, .{ .inside = "s" }, .{ .text = "34" }, .close, .close, .{ .text = "12" } }, four, "--uu--");
    try expectUpright(&.{ .{ .text = "12" }, .{ .inside = "t" }, .{ .inside = "s" }, .close, .{ .text = "34" }, .close }, four, "--uu");
    try expectUpright(&.{ .{ .text = "12" }, .{ .inside = "t" }, .{ .text = "34" }, .{ .inside = "s" }, .close, .close }, four, "--uu");
    // Those a box cuts off from no digit still share theirs.
    const two = ".c { text-combine-upright: digits 2 }";
    try expectUpright(&.{ .{ .text = "a12 34" }, .{ .inside = "s" }, .{ .text = "5 6" }, .close, .{ .text = "\u{6f22}7" } }, two, "-uu---uuu");
    // An element of another number of digits starts anew.
    try expectUpright(&.{ .{ .text = "12" }, .{ .inside = "t" }, .{ .text = "34" }, .close }, two ++ four, "uuuu");
    // Each that shares no room has a mark of its own, after the run.
    const marked = ".c { text-emphasis: dot }";
    try expectUpright(&.{ .{ .text = "12" }, .{ .inside = "s" }, .{ .text = "3" }, .close }, two ++ marked, "--uu" ++ "-u");
    try expectUpright(&.{ .{ .text = "12" }, .{ .inside = "s" }, .{ .text = "a" }, .close }, two ++ marked, "uuu" ++ "-u");
}

test "white space alone in an inline box of its own keeps the room of one, and none beside a character there" {
    const Blank = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const collapsing: @FieldType(style.TextSpacing, "wrapping") = .{ .collapse = .collapse };
            const root = ui.open(.{ .padding = .{ .left = 10, .top = 20 } });
            defer ui.close(root);
            ui.styleText(.{ .size = 14, .spacing = &.{ .writing = .{ .mode = .vertical_rl }, .wrapping = collapsing } });
            const paragraph = ui.openParagraph(.{ .width = .{ .fixed = 45 }, .height = .{ .fixed = 45 } }, .{});
            defer ui.closeParagraph(paragraph);
            for ([_][]const u8{ " ", " 1 " }) |word| {
                const box = ui.open(.{ .display = .@"inline" });
                defer ui.close(box);
                ui.styleText(.{ .spacing = &.{ .writing = all_combined, .wrapping = collapsing } });
                ui.write(word, .{});
            }
            ui.write("\u{6f22}", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Blank, .{}, .{ .size = page_size });
    defer window.deinit();
    try window.frame();
    try expectGlyphs(&window, &.{
        .{ .x = 44, .y = 34, .w = 7, .h = 11 },
        .{ .x = 44, .y = 48, .w = 7, .h = 11 },
    });
}

test "a line cut short ends in an ellipsis that turns with it" {
    var turned: [6]Rect = undefined;
    for (&turned, 0..) |*rect, i| rect.* = .{ .x = 44, .y = 20 + 7 * @as(f32, @floatFromInt(i)), .w = 11, .h = 7 };
    try expectCut(.{ .mode = .vertical_rl }, &turned);
    try expectCut(.{ .mode = .vertical_rl, .orientation = .upright }, &.{
        .{ .x = 44, .y = 20, .w = 7, .h = 11 },
        .{ .x = 44, .y = 34, .w = 7, .h = 11 },
        .{ .x = 44, .y = 48, .w = 7, .h = 11 },
    });
}

/// Expects a text of one row in a page of `writing`, which does not fit it, and
/// a paragraph of one, to show their glyphs and their ellipsis at `expected`.
fn expectCut(comptime writing: Writing, expected: []const Rect) !void {
    inline for (.{ false, true }) |is_paragraph| {
        const Cut = struct {
            pub const Props = struct {};

            pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
                const root = ui.open(.{ .padding = .{ .left = 10, .top = 20 } });
                defer ui.close(root);
                ui.styleText(.{ .size = 14, .spacing = &.{ .writing = writing } });
                const box: style.Box = .{ .width = .{ .fixed = 45 }, .height = .{ .fixed = 45 }, .classes = &.{.fromName("cut")} };
                if (is_paragraph) {
                    const paragraph = ui.openParagraph(box, .{});
                    defer ui.closeParagraph(paragraph);
                    ui.write("abcdefghij", .{});
                } else {
                    const element = ui.open(box);
                    defer ui.close(element);
                    ui.write("abcdefghij", .{ .width = .fill, .overflow = .ellipsis });
                }
            }
        };
        var window: TestWindow = try .init(testing.allocator, testing.io, Cut, .{}, .{ .size = page_size, .sheet = ".cut { overflow: hidden; text-overflow: ellipsis; white-space: nowrap }" });
        defer window.deinit();
        try window.frame();
        const painted = try testing.allocator.dupe(Rect, expected);
        defer testing.allocator.free(painted);
        // A paragraph paints its ellipsis before its runs.
        if (is_paragraph) std.mem.rotate(Rect, painted, painted.len - 1);
        try expectGlyphs(&window, painted);
    }
}

test "a first letter that floats starts the lines beside it, in a box with its padding on the sides of the screen (css-pseudo-4 2.2)" {
    // The letter is 7 along a line 15 high, and its box starts at the line's
    // start and the block's.
    try expectFirstLetter(.{ .mode = .vertical_rl }, .{ .x = 34, .y = 20, .w = 21, .h = 11 }, &.{
        .{ .x = 42, .y = 21, .w = 11, .h = 7 },
        .{ .x = 44, .y = 31, .w = 11, .h = 7 },
    });
    try expectFirstLetter(.{ .mode = .vertical_lr }, .{ .x = 10, .y = 20, .w = 21, .h = 11 }, &.{
        .{ .x = 18, .y = 21, .w = 11, .h = 7 },
        .{ .x = 14, .y = 31, .w = 11, .h = 7 },
    });
    try expectFirstLetter(.{ .mode = .sideways_lr }, .{ .x = 10, .y = 54, .w = 21, .h = 11 }, &.{
        .{ .x = 14, .y = 55, .w = 11, .h = 7 },
        .{ .x = 10, .y = 47, .w = 11, .h = 7 },
    });
}

/// Expects the box of the first letter of "ab" in a page of `writing` at `box`
/// and the glyphs at `glyphs`, in the order of the text.
fn expectFirstLetter(comptime writing: Writing, box: Rect, glyphs: []const Rect) !void {
    const Letter = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .padding = .{ .left = 10, .top = 20 } });
            defer ui.close(root);
            ui.styleText(.{ .size = 14, .spacing = &.{ .writing = writing } });
            const paragraph = ui.openParagraph(.{ .width = .{ .fixed = 45 }, .height = .{ .fixed = 45 }, .classes = &.{.fromName("letter")} }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("ab", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Letter, .{}, .{ .size = page_size, .sheet = ".letter::first-letter { float: left; padding: 1px 2px 3px 4px; background: #ff0000 }" });
    defer window.deinit();
    try window.frame();
    try expectRecords(&window, .quad, &.{box});
    try expectGlyphs(&window, glyphs);
}

/// A window of a paragraph "a" of 14 pixels in class `line` at (10, 20), with an
/// element "b" of `display` in class `box` after it, where that is not null.
/// The caller has it draw once it stands where it stays.
fn openStyled(comptime display: ?style.Display, sheet: []const u8) !TestWindow {
    const Styled = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .padding = .{ .left = 10, .top = 20 } });
            defer ui.close(root);
            const paragraph = ui.openParagraph(.{ .display = .block, .classes = &.{.fromName("line")} }, .{});
            defer ui.closeParagraph(paragraph);
            ui.write("a", .{});
            if (display) |inner| {
                const box = ui.open(.{ .display = inner, .classes = &.{.fromName("box")} });
                defer ui.close(box);
                ui.write("b", .{});
            }
        }
    };
    return .init(testing.allocator, testing.io, Styled, .{}, .{ .size = page_size, .sheet = sheet });
}

test "the text of an orthogonal box stands off its device pixel as the box does, across its own lines" {
    // The box stands 7.5 along the line, on pixel 8.
    inline for (.{
        .{ "vertical-lr", -0.5 },
        .{ "vertical-rl", 0.5 },
        .{ "sideways-lr", -0.5 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try openStyled(.inline_block, ".line { font-size: 15px; white-space: normal } .box { writing-mode: " ++ case[0] ++ " }");
        defer window.deinit();
        try window.frame();
        const tape = window.core.tapeOf(Core.root);
        const text = std.mem.findScalarLast(Tape.Kind, tape.nodes.items(.kind), .text).?;
        // Along lines that run up an edge leans a little, so that half a pixel goes down.
        const corner = tape.cornerOf(text).offset();
        try testing.expectApproxEqAbs(0, corner.x, 0.01);
        try testing.expectApproxEqAbs(case[1], corner.y, 0.01);
    }
}

test "text-box-trim cuts a vertical line at the block's start, which is line-under in vertical-lr (css-inline-3 5.3)" {
    // The line is 35 wide, and the font 8 over its baseline and 7 under it.
    inline for (.{
        .{ "vertical-lr; text-box: trim-start text", 25, 14 },
        .{ "vertical-lr; text-box: trim-end text", 25, 24 },
        .{ "vertical-rl; text-box: trim-start text", 25, 24 },
        .{ "vertical-lr; text-box: trim-start text alphabetic", 21, 10 },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var window = try openStyled(null, ".line { font-size: 14px; line-height: 35px; writing-mode: " ++ case[0] ++ "; background: #ff0000 }");
        defer window.deinit();
        try window.frame();
        try expectRecords(&window, .quad, &.{.{ .x = 10, .y = 20, .w = case[1], .h = 7 }});
        try expectGlyphs(&window, &.{.{ .x = case[2], .y = 20, .w = 11, .h = 7 }});
    }
}

test "an inline block whose lines are horizontal stands with its middle on the central baseline of a vertical line (css-inline-3 4.1)" {
    // The font has that baseline 5.25 over the alphabetic one, and the middle of
    // its ascent and descent 3.5 over it, so that the letter stands 1.75 further
    // left than one centered on the box, 2 in whole pixels.
    var window = try openStyled(.inline_block, ".line { font-size: 14px; writing-mode: vertical-rl } .box { writing-mode: horizontal-tb; width: 30px; height: 15px; background: #ff0000 }");
    defer window.deinit();
    try window.frame();
    try expectRecords(&window, .quad, &.{.{ .x = 10, .y = 27, .w = 30, .h = 15 }});
    try expectGlyphs(&window, &.{
        .{ .x = 20, .y = 20, .w = 11, .h = 7 },
        .{ .x = 10, .y = 27, .w = 7, .h = 11 },
    });
}

test "vertical-align: middle centers a box half an x-height over the central baseline (CSS 2.2 10.8.1)" {
    // The baseline is in the middle of a line 15 wide, and the x-height is 7,
    // so that the box starts 2 across the line.
    var window = try openStyled(.inline_block, ".line { font-size: 14px; writing-mode: vertical-rl } .box { width: 4px; height: 4px; font-size: 0; vertical-align: middle; background: #ff0000 }");
    defer window.deinit();
    try window.frame();
    try expectRecords(&window, .quad, &.{.{ .x = 10 + 15 - 2 - 4, .y = 27, .w = 4, .h = 4 }});
}

test "the edges of an inline box on the top and the bottom of the screen take room along a vertical line, and those on its left and right none" {
    var window = try openStyled(.@"inline", ".line { font-size: 14px; margin-left: 10px; writing-mode: vertical-rl } .box { margin: 1px 9px 0; padding: 3px 4px 5px 6px; background: #ff0000 }");
    defer window.deinit();
    try window.frame();
    try expectRecords(&window, .quad, &.{.{ .x = 14, .y = 28, .w = 25, .h = 15 }});
    try expectGlyphs(&window, &.{
        .{ .x = 24, .y = 20, .w = 11, .h = 7 },
        .{ .x = 24, .y = 31, .w = 11, .h = 7 },
    });
}

test "an inline box of another text-orientation keeps the baseline of its paragraph (css-inline-3 4.2.1)" {
    // A letter lies on its side in both, so that only the baseline differs.
    inline for (.{ "vertical-rl", "vertical-lr" }) |mode| {
        inline for (.{ "", "vertical-align: 3px;", "vertical-align: 20%;", "vertical-align: middle;", "vertical-align: top;", "font-size: 28px;" }) |look| {
            inline for (.{ .{ "mixed", "sideways" }, .{ "sideways", "mixed" } }) |case| {
                errdefer std.log.err("{s}: {s} in {s}, {s}", .{ mode, case[1], case[0], look });
                const line = ".line { font-size: 14px; line-height: 30px; background: #ff0000; writing-mode: " ++ mode ++ "; text-orientation: " ++ case[0] ++ " }";
                var alike = try openStyled(.@"inline", line ++ ".box {" ++ look ++ "}");
                defer alike.deinit();
                try alike.frame();
                var other = try openStyled(.@"inline", line ++ ".box {" ++ look ++ "text-orientation: " ++ case[1] ++ "}");
                defer other.deinit();
                try other.frame();
                inline for (.{ .quad, .glyph }) |kind| {
                    const expected = try placesOf(&alike, kind);
                    defer testing.allocator.free(expected);
                    try expectRecords(&other, kind, expected);
                }
            }
        }
    }
}

test "a warm frame of vertical text allocates nothing" {
    inline for (.{ false, true }) |is_paragraph| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: TestWindow = try .init(failing.allocator(), testing.io, Page(&.{three_lines}, .{ .writing = .{ .mode = .vertical_lr } }, is_paragraph), .{}, .{ .size = page_size });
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
