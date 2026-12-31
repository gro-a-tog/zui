//! Tests of the text that a copy of a selection gives. Letters are 10 wide
//! and lines 20 tall.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const image = @import("../image.zig");
const input = @import("../input.zig");
const Harness = @import("../testing.zig").Harness;
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Point = geometry.Point;

const look: style.Text = .{ .size = 20, .line_height = 20 };

/// Drags from `from` to `to` and returns what the copy key then copies.
fn copyBetween(w: *Harness.Driver, from: Point, to: Point) ![]const u8 {
    try w.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        .{ .pointer_move = to },
        .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } },
    });
    try w.key("ctrl+c");
    return w.takeCopy(.clipboard) orelse error.TestExpectedCopy;
}

/// A line over three rows of three cells, each 50 wide, some of them empty, and
/// a line under them.
const Grid = struct {
    pub const Props = struct { kind: Kind };

    /// Rows of a table, tables with no row in them, and boxes in a row that
    /// describe themselves as cells.
    const Kind = enum { table, rowless, described };

    const rows = [3][3][]const u8{ .{ "aa", "bb", "" }, .{ "", "cc", "dd" }, .{ "ee", "", "" } };

    pub fn render(_: *Grid, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.write("head", look);
        for (rows, 0..) |row, r| {
            const holder = ui.open(.{
                .id = .index(r),
                .display = switch (props.kind) {
                    .table, .rowless => .table,
                    .described => .flex,
                },
                .direction = .row,
            });
            defer ui.close(holder);
            if (props.kind == .table) {
                const inner = ui.open(.{ .display = .table_row });
                defer ui.close(inner);
                for (row) |bytes| cell(ui, props.kind, bytes);
            } else for (row) |bytes| cell(ui, props.kind, bytes);
            if (props.kind == .described) ui.describe(holder, .{ .role = .row });
        }
        ui.write("tail", look);
    }

    fn cell(ui: *Ui, kind: Kind, bytes: []const u8) void {
        const opened = ui.open(.{ .display = if (kind == .described) .flex else .table_cell, .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 } });
        defer ui.close(opened);
        if (kind == .described) ui.describe(opened, .{ .role = .cell });
        if (bytes.len != 0) ui.write(bytes, look);
    }
};

test "a copy puts a tab between two cells of a row and each row on a line of its own" {
    for (std.enums.values(Grid.Kind)) |kind| {
        errdefer std.debug.print("in a grid of kind {t}\n", .{kind});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const w = try harness.openWindow(Grid, .{ .kind = kind }, .{ .size = .{ .w = 200, .h = 200 } });
        try testing.expectEqualStrings("head\naa\tbb\t\n\tcc\tdd\nee\t\t\ntail", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 41, .y = 90 }));
        // From inside one cell to inside another.
        try testing.expectEqualStrings("a\tb", try copyBetween(w, .{ .x = 11, .y = 30 }, .{ .x = 59, .y = 30 }));
        try testing.expectEqualStrings("b\t\n\tc", try copyBetween(w, .{ .x = 61, .y = 30 }, .{ .x = 59, .y = 50 }));
        try testing.expectEqualStrings("d\nee", try copyBetween(w, .{ .x = 111, .y = 50 }, .{ .x = 45, .y = 70 }));
        // One that ends before the first letter of a cell ends with the text
        // before it.
        try testing.expectEqualStrings("b", try copyBetween(w, .{ .x = 61, .y = 30 }, .{ .x = 51, .y = 50 }));
    }
}

/// A line with a box 20 wide after "a " that shows a picture, with a span
/// around it that names it, and one after it that has no name.
const Pictures = struct {
    pub const Props = struct {};

    pub fn render(_: *Pictures, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.write("a ", look);
        {
            const named = ui.open(.{ .display = .@"inline" });
            defer ui.close(named);
            ui.describe(named, .{ .role = .image, .name = ":cat:" });
            for (0..2) |_| ui.close(ui.open(box));
        }
        ui.write(" b", look);
        const unnamed = ui.open(box);
        ui.describe(unnamed, .{ .role = .image });
        ui.close(unnamed);
        ui.write("c", look);
    }

    const box: style.Box = .{ .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } };
};

test "a copy names the picture in a line where the picture has a name" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Pictures, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try testing.expectEqualStrings("a :cat: bc", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 99, .y = 10 }));
    // The picture stands from 20 to 40.
    try testing.expectEqualStrings("a", std.mem.trimEnd(u8, try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 21, .y = 10 }), " "));
    try testing.expectEqualStrings("b", std.mem.trimStart(u8, try copyBetween(w, .{ .x = 41, .y = 10 }, .{ .x = 59, .y = 10 }), " "));
}

/// Four lines, of which the second is hidden and the third shows in the same
/// hidden element.
const Hidden = struct {
    pub const Props = struct {};

    pub fn render(_: *Hidden, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.write("one", look);
        {
            const hidden = ui.open(.{});
            defer ui.close(hidden);
            ui.styleVisibility(.hidden);
            _ = ui.mount(Line, .{}, .{});
            const shown = ui.open(.{});
            defer ui.close(shown);
            ui.styleVisibility(.visible);
            ui.write("three", look);
        }
        ui.write("four", look);
    }

    const Line = struct {
        pub const Props = struct {};

        pub fn render(_: *Line, ui: *Ui, _: Line.Props) !void {
            ui.write("two", look);
        }
    };
};

test "a hidden text takes no part in a selection, and the pointer is no I-beam on it (CSS 2.2 §11.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Hidden, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try testing.expectEqualStrings("one\nthree\nfour", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 41, .y = 70 }));
    for ([_]style.Cursor{ .text, .default, .text, .text }, 0..) |shape, line| {
        try w.act(&.{.{ .pointer_move = .{ .x = 15, .y = @floatFromInt(10 + (20 * line)) } }});
        try testing.expectEqual(shape, w.cursor());
    }
}

/// The line "one two three" whose second word is in a span that hides, or a
/// hidden line whose second word is in a span that shows.
const HiddenWord = struct {
    pub const Props = struct { shows_word: bool = false };

    pub fn render(_: *HiddenWord, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        if (props.shows_word) ui.styleVisibility(.hidden);
        ui.write("one ", look);
        {
            const span = ui.open(.{ .display = .@"inline" });
            defer ui.close(span);
            ui.styleVisibility(if (props.shows_word) .visible else .hidden);
            ui.write("two", look);
            ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } }));
        }
        ui.write(" three", look);
    }
};

fn widthOfHighlight(w: *Harness.Driver) f32 {
    const lit = w.window.core.scene.inserted.highlight orelse return 0;
    var width: f32 = 0;
    for (lit.shown.items) |shown| width += shown.rect.w;
    return width;
}

test "a selection leaves out the words of a line that are hidden, as in a browser (CSS 2.2 §11.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(HiddenWord, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try testing.expectEqualStrings("one  three", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 199, .y = 10 }));
    try testing.expectEqual(100, widthOfHighlight(w));
    // A drag may start and end on what is hidden.
    try testing.expectEqualStrings(" three", try copyBetween(w, .{ .x = 51, .y = 10 }, .{ .x = 199, .y = 10 }));
    try testing.expectEqualStrings("one ", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 61, .y = 10 }));
    try testing.expectEqual(40, widthOfHighlight(w));
    for ([_]struct { f32, style.Cursor }{ .{ 15, .text }, .{ 55, .default }, .{ 95, .text } }) |case| {
        try w.act(&.{.{ .pointer_move = .{ .x = case[0], .y = 10 } }});
        try testing.expectEqual(case[1], w.cursor());
    }

    const shown = try harness.openWindow(HiddenWord, .{ .shows_word = true }, .{ .size = .{ .w = 200, .h = 100 } });
    try testing.expectEqualStrings("two", try copyBetween(shown, .{ .x = 1, .y = 10 }, .{ .x = 199, .y = 10 }));
    for ([_]struct { f32, style.Cursor }{ .{ 15, .default }, .{ 55, .text } }) |case| {
        try shown.act(&.{.{ .pointer_move = .{ .x = case[0], .y = 10 } }});
        try testing.expectEqual(case[1], shown.cursor());
    }
}

/// A line, a picture 30 by 20, two pictures beside each other in a row before a
/// word, and a last picture, all but the last of the row with a name.
const Standing = struct {
    pub const Props = struct { picture: *const ?image.Handle };

    pub fn render(_: *Standing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.write("before", look);
        const handle = props.picture.* orelse return;
        show(ui, handle, "a cat");
        {
            const row = ui.open(.{ .direction = .row });
            defer ui.close(row);
            show(ui, handle, "Ada");
            show(ui, handle, "Bob");
            show(ui, handle, null);
            ui.write("words", look);
        }
        show(ui, handle, "a dog");
    }

    fn show(ui: *Ui, handle: image.Handle, name: ?[]const u8) void {
        const holder = ui.open(.{});
        defer ui.close(holder);
        ui.describe(holder, .{ .role = .image, .name = name });
        _ = ui.image(.{ .handle = handle }, .{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 } }, .{});
    }
};

test "a selection tints a picture that stands in no line and a copy names it, and no press starts there, as in Chrome" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var picture: ?image.Handle = null;
    const w = try harness.openWindow(Standing, .{ .picture = &picture }, .{ .size = .{ .w = 200, .h = 120 } });
    picture = try w.window.addImage(.{ .width = 1, .height = 1, .pixels = try testing.allocator.dupe(u8, &.{ 255, 160, 0, 255 }) });
    w.window.invalidate();
    try w.settle();

    try testing.expectEqualStrings("before\na cat\nAdaBob\nwor", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 121, .y = 50 }));
    const lit = w.window.core.scene.inserted.highlight.?;
    const expected = [_]geometry.Rect{
        .{ .x = 0, .y = 0, .w = 60, .h = 20 },
        .{ .x = 0, .y = 20, .w = 30, .h = 20 },
        .{ .x = 0, .y = 40, .w = 30, .h = 20 },
        .{ .x = 30, .y = 40, .w = 30, .h = 20 },
        .{ .x = 60, .y = 40, .w = 30, .h = 20 },
        .{ .x = 90, .y = 40, .w = 30, .h = 20 },
    };
    try testing.expectEqual(expected.len, lit.shown.items.len);
    for (expected) |rect| {
        for (lit.shown.items) |shown| {
            if (std.meta.eql(shown.rect, rect)) break;
        } else {
            std.debug.print("nothing shows at {any}\n", .{rect});
            return error.TestExpectedHighlight;
        }
    }

    // The left half of a picture is before it and the right half after it.
    try testing.expectEqualStrings("before", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 5, .y = 30 }));
    try testing.expectEqualStrings("before\na cat", try copyBetween(w, .{ .x = 1, .y = 10 }, .{ .x = 25, .y = 30 }));
    // Below everything is after the last picture.
    try testing.expectEqualStrings("words\na dog", try copyBetween(w, .{ .x = 91, .y = 50 }, .{ .x = 60, .y = 110 }));
}

/// A paragraph "hi " with a box after it, and " bye", over a line "next". Chrome
/// copies the same of each kind, but for the spaces it collapses beside a block
/// and adds beside a table.
const Boxed = struct {
    pub const Props = struct { kind: Kind };

    const Kind = enum { words, nested, blocks, words_and_block, list, items, view, view_of_lines, table, right_to_left, float, absolute, block, empty_block, unselectable };

    const hebrew = "\u{5d0}\u{5d1}\u{5d2}";

    /// What a copy of the paragraph and the line under it gives.
    fn copied(kind: Kind) []const u8 {
        return switch (kind) {
            .words, .view, .float, .absolute => "hi ab bye\nnext",
            .nested => "hi a[c]b bye\nnext",
            .blocks, .list, .items, .view_of_lines => "hi \nab\ncd\n bye\nnext",
            .words_and_block => "hi a\nb\nc bye\nnext",
            .table => "hi \na\tb\nc\n bye\nnext",
            .right_to_left => "hi " ++ hebrew ++ " bye\nnext",
            .block => "hi \nab\n bye\nnext",
            .empty_block => "hi \n bye\nnext",
            .unselectable => "hi  bye\nnext",
        };
    }

    pub fn render(_: *Boxed, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        {
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.write("hi ", look);
            box(ui, props.kind);
            ui.write(" bye", look);
        }
        ui.write("next", look);
    }

    fn box(ui: *Ui, kind: Kind) void {
        switch (kind) {
            .words, .nested, .words_and_block, .right_to_left, .unselectable => {
                const words = ui.openParagraph(.{ .id = .named("box"), .display = .inline_block }, .{});
                defer ui.closeParagraph(words);
                switch (kind) {
                    .nested => {
                        ui.write("a", look);
                        {
                            const inner = ui.openParagraph(.{ .display = .inline_block }, .{});
                            defer ui.closeParagraph(inner);
                            ui.write("[c]", look);
                        }
                        ui.write("b", look);
                    },
                    .words_and_block => {
                        ui.write("a", look);
                        line(ui, .block, "b");
                        ui.write("c", look);
                    },
                    .right_to_left => ui.write(hebrew, look),
                    else => {
                        if (kind == .unselectable) ui.styleUserSelect(.none);
                        ui.write("ab", look);
                    },
                }
            },
            .blocks, .items, .list => {
                const holder = ui.open(.{ .id = .named("box"), .display = if (kind == .items) .inline_flex else .inline_block });
                defer ui.close(holder);
                const list = if (kind == .list) ui.open(.{ .display = .block }) else null;
                defer if (list) |opened| ui.close(opened);
                for ([_][]const u8{ "ab", "cd" }) |bytes| line(ui, if (kind == .items) .flex else .block, bytes);
            },
            .view, .view_of_lines => _ = ui.mount(Word, .{ .has_lines = kind == .view_of_lines }, .{}),
            .table => {
                const table = ui.open(.{ .id = .named("box"), .display = .inline_table });
                defer ui.close(table);
                for ([_][]const []const u8{ &.{ "a", "b" }, &.{"c"} }) |cells| {
                    const row = ui.open(.{ .display = .table_row });
                    defer ui.close(row);
                    for (cells) |bytes| line(ui, .table_cell, bytes);
                }
            },
            .float => {
                const float = ui.openParagraph(.{ .display = .block, .float = .left }, .{});
                defer ui.closeParagraph(float);
                ui.write("ab", look);
            },
            .absolute => {
                const absolute = ui.openParagraph(.{ .display = .block, .position = .absolute, .inset = &.{ .left = .{ .fixed = 150 }, .top = .{ .fixed = 0 } } }, .{});
                defer ui.closeParagraph(absolute);
                ui.write("ab", look);
            },
            .block => line(ui, .block, "ab"),
            .empty_block => ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 5 } })),
        }
    }

    fn line(ui: *Ui, display: style.Display, bytes: []const u8) void {
        const p = ui.openParagraph(.{ .display = display }, .{});
        defer ui.closeParagraph(p);
        ui.write(bytes, look);
    }

    const Word = struct {
        pub const Props = struct { has_lines: bool };

        pub fn render(_: *Word, ui: *Ui, props: Word.Props) !void {
            const word = ui.open(.{});
            defer ui.close(word);
            if (!props.has_lines) return ui.write("ab", look);
            for ([_][]const u8{ "ab", "cd" }) |bytes| line(ui, .block, bytes);
        }
    };
};

test "a copy holds the words of each box in a line where the box stands, as in Chrome" {
    for (std.enums.values(Boxed.Kind)) |kind| {
        errdefer std.debug.print("with a box of kind {t}\n", .{kind});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const w = try harness.openWindow(Boxed, .{ .kind = kind }, .{ .size = .{ .w = 300, .h = 200 } });
        try testing.expectEqualStrings(Boxed.copied(kind), try copyBetween(w, .{ .x = if (kind == .float) 21 else 1, .y = 5 }, .{ .x = 299, .y = 199 }));
    }
}

/// The line "hi ", a box that holds a picture 20 wide with a name, " bye". The
/// box is a row that shows "ab" after the picture, or a line of text that has it
/// between "a" and "b".
const Pill = struct {
    pub const Props = struct { picture: *const ?image.Handle, is_line: bool };

    pub fn render(_: *Pill, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.write("hi ", look);
        const handle = props.picture.* orelse return;
        if (props.is_line) {
            const box = ui.openParagraph(.{ .display = .inline_block }, .{});
            defer ui.closeParagraph(box);
            ui.write("a", look);
            show(ui, handle, .@"inline");
            ui.write("b", look);
        } else {
            const box = ui.open(.{ .display = .inline_flex, .direction = .row });
            defer ui.close(box);
            show(ui, handle, .flex);
            ui.write("ab", look);
        }
        ui.write(" bye", look);
    }

    fn show(ui: *Ui, handle: image.Handle, display: style.Display) void {
        const holder = ui.open(.{ .display = display });
        defer ui.close(holder);
        ui.describe(holder, .{ .role = .image, .name = ":cat:" });
        _ = ui.image(.{ .handle = handle }, .{ .display = .inline_block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } }, .{});
    }
};

test "a picture in a box in a line is copied by its name and washed once" {
    for ([_]bool{ false, true }) |is_line| {
        errdefer std.debug.print("in a line of text: {}\n", .{is_line});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var picture: ?image.Handle = null;
        const w = try harness.openWindow(Pill, .{ .picture = &picture, .is_line = is_line }, .{ .size = .{ .w = 200, .h = 100 } });
        picture = try w.window.addImage(.{ .width = 1, .height = 1, .pixels = try testing.allocator.dupe(u8, &.{ 255, 160, 0, 255 }) });
        w.window.invalidate();
        try w.settle();
        try testing.expectEqualStrings(if (is_line) "hi a:cat:b bye" else "hi \n:cat:\nab bye", try copyBetween(w, .{ .x = 1, .y = 5 }, .{ .x = 199, .y = 99 }));
        // Nine letters of 10 and the picture.
        try testing.expectEqual(110, widthOfHighlight(w));
        // From inside the box to the end of the line, and back to its start.
        try testing.expectEqualStrings("b bye", try copyBetween(w, .{ .x = 61, .y = 10 }, .{ .x = 199, .y = 10 }));
        try testing.expectEqual(50, widthOfHighlight(w));
        try testing.expectEqualStrings(if (is_line) "hi a:cat:" else "hi \n:cat:\na", try copyBetween(w, .{ .x = 61, .y = 10 }, .{ .x = 1, .y = 10 }));
        try testing.expectEqual(60, widthOfHighlight(w));
    }
}

/// The line "hi ", a box with "ab" and a box with "cd" in it, " bye", which goes
/// from right to left with other letters where `is_reversed`, and a line "last".
/// Its letters fill it, from 0 to 110.
const Deep = struct {
    pub const Props = struct { is_reversed: bool = false };

    const start = "\u{5d0}\u{5d1} ";
    const end = " \u{5d2}\u{5d3}\u{5d4}";

    pub fn render(_: *Deep, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        {
            const p = ui.openParagraph(.{ .width = .{ .fixed = 110 } }, .{});
            defer ui.closeParagraph(p);
            if (props.is_reversed) ui.styleDirection(.right_to_left);
            ui.write(if (props.is_reversed) start else "hi ", look);
            {
                const box = ui.openParagraph(.{ .display = .inline_block }, .{});
                defer ui.closeParagraph(box);
                ui.write("ab", look);
                const inner = ui.openParagraph(.{ .display = .inline_block }, .{});
                defer ui.closeParagraph(inner);
                ui.write("cd", look);
            }
            ui.write(if (props.is_reversed) end else " bye", look);
        }
        ui.write("last", look);
    }
};

test "a drag that starts or ends in a box in a line, or in a box in that, takes the words between, as in Chrome" {
    const Case = struct { f32, Point, []const u8 };
    const Set = struct { is_reversed: bool, cases: []const Case };
    for ([_]Set{
        .{ .is_reversed = false, .cases = &.{
            .{ 1, .{ .x = 109, .y = 10 }, "hi abcd bye" },
            .{ 41, .{ .x = 99, .y = 10 }, "bcd by" },
            .{ 99, .{ .x = 41, .y = 10 }, "bcd by" },
            .{ 11, .{ .x = 59, .y = 10 }, "i abc" },
            .{ 31, .{ .x = 59, .y = 10 }, "abc" },
            .{ 51, .{ .x = 69, .y = 10 }, "cd" },
            .{ 1, .{ .x = 29, .y = 10 }, "hi " },
            .{ 71, .{ .x = 109, .y = 10 }, " bye" },
            .{ 61, .{ .x = 19, .y = 30 }, "d bye\nla" },
        } },
        .{ .is_reversed = true, .cases = &.{
            .{ 109, .{ .x = 1, .y = 10 }, Deep.start ++ "abcd" ++ Deep.end },
            .{ 109, .{ .x = 71, .y = 10 }, Deep.start ++ "a" },
            .{ 51, .{ .x = 1, .y = 10 }, "d" ++ Deep.end },
        } },
    }) |set| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const w = try harness.openWindow(Deep, .{ .is_reversed = set.is_reversed }, .{ .size = .{ .w = 200, .h = 100 } });
        for (set.cases) |case| {
            errdefer std.debug.print("from {d} to {any}, reversed: {}\n", .{ case[0], case[1], set.is_reversed });
            try testing.expectEqualStrings(case[2], try copyBetween(w, .{ .x = case[0], .y = 10 }, case[1]));
            const letters = try std.unicode.utf8CountCodepoints(case[2]) - std.mem.countScalar(u8, case[2], '\n');
            try testing.expectEqual(@as(f32, @floatFromInt(10 * letters)), widthOfHighlight(w));
        }
    }
}

test "a double click in a box in a line takes a word of the box, and a triple click the whole line, as in Chrome" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Deep, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    const at: Point = .{ .x = 65, .y = 10 };
    const click = [_]input.Event{
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    };
    try w.act(&(.{input.Event{ .pointer_move = at }} ++ click ++ click));
    try testing.expectEqualStrings("cd", w.takeCopy(.primary) orelse return error.TestExpectedCopy);
    try w.act(click[0..1]);
    try w.act(&.{.{ .pointer_move = .{ .x = 45, .y = 10 } }});
    try w.act(click[1..]);
    try testing.expectEqualStrings("hi abcd bye", w.takeCopy(.primary) orelse return error.TestExpectedCopy);
}

/// "base" under the annotation "annote", whose "no" is under "xx", and " end".
const Annotated = struct {
    pub const Props = struct {};

    pub fn render(_: *Annotated, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .width = .fill, .padding = .{ .top = 40 } }, .{});
        defer ui.closeParagraph(p);
        {
            const ruby = ui.open(.{ .display = .ruby });
            defer ui.close(ruby);
            ui.write("base", look);
            const reading = ui.openParagraph(.{ .display = .ruby_text }, .{});
            defer ui.closeParagraph(reading);
            ui.write("an", look);
            {
                const inner = ui.open(.{ .display = .ruby });
                defer ui.close(inner);
                ui.write("no", look);
                const over = ui.openParagraph(.{ .display = .ruby_text }, .{});
                defer ui.closeParagraph(over);
                ui.write("xx", look);
            }
            ui.write("te", look);
        }
        ui.write(" end", look);
    }
};

test "a copy has an annotation inside another where its base ends, as in Chrome" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Annotated, .{}, .{ .size = .{ .w = 200, .h = 120 } });
    try testing.expectEqualStrings("baseannoxxte end", try copyBetween(w, .{ .x = 0, .y = 119 }, .{ .x = 199, .y = 119 }));
}
