//! Tests of where a drag starts and ends, and of what the ends of a selection
//! do in a list whose rows come and go. Letters are 10 wide and lines 20 tall.

const std = @import("std");
const testing = std.testing;
const Field = @import("../edit.zig").Field;
const geometry = @import("../geometry.zig");
const Harness = @import("../testing.zig").Harness;
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Point = geometry.Point;

const look: style.Text = .{ .size = 20, .line_height = 20 };

fn move(w: *Harness.Driver, to: Point) !void {
    try w.act(&.{.{ .pointer_move = to }});
}

fn button(w: *Harness.Driver, at: Point, pressed: bool) !void {
    try w.act(&.{.{ .pointer_button = .{ .position = at, .button = .left, .pressed = pressed } }});
}

fn drag(w: *Harness.Driver, from: Point, to: Point) !void {
    try move(w, from);
    try button(w, from, true);
    try move(w, .{ .x = (from.x + to.x) / 2, .y = (from.y + to.y) / 2 });
    try move(w, to);
    try button(w, to, false);
}

fn expectCopy(w: *Harness.Driver, expected: []const u8) !void {
    try w.key("ctrl+c");
    const text = w.takeCopy(.clipboard) orelse return error.TestExpectedCopy;
    try testing.expectEqualStrings(expected, text);
}

/// A bar with a name, 20 tall, over a measured list of rows that each show
/// "row" and their id. A click on the bar makes the edit that waits.
const Talk = struct {
    pub const Props = struct { rows: *Rows };

    const Rows = struct {
        ids: std.ArrayList(u32) = .empty,
        edit: ?Edit = null,
        /// What the body read as the selected text.
        read: std.ArrayList(u8) = .empty,

        /// The `len` rows from `start` give their place to `ids`.
        const Edit = struct { start: usize, len: usize = 0, ids: []const u32 = &.{} };

        fn init(count: u32) !Rows {
            var rows: Rows = .{};
            for (0..count) |i| try rows.ids.append(testing.allocator, @intCast(i));
            return rows;
        }

        fn deinit(rows: *Rows) void {
            rows.ids.deinit(testing.allocator);
            rows.read.deinit(testing.allocator);
        }
    };

    pub fn render(_: *Talk, ui: *Ui, props: Props) !void {
        const rows = props.rows;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const bar = ui.open(.{ .direction = .row, .id = .named("bar"), .width = .fill, .height = .{ .fixed = 20 } });
        ui.write("name", look);
        const edit = ui.open(.{ .id = .named("edit"), .width = .{ .fixed = 20 }, .height = .fill, .clickable = true });
        const is_clicked = ui.wasClicked(edit);
        ui.close(edit);
        ui.close(bar);
        rows.read.clearRetainingCapacity();
        try rows.read.appendSlice(testing.allocator, ui.selectedText());
        const list = ui.measuredList(.named("list"), .{ .count = rows.ids.items.len, .estimate = 20, .overscan = 1, .box = .{ .classes = &.{.named("list")}, .width = .fill, .height = .fill } });
        defer ui.close(list.node);
        if (is_clicked) if (rows.edit) |wanted| {
            rows.edit = null;
            try rows.ids.replaceRange(testing.allocator, wanted.start, wanted.len, wanted.ids);
            ui.replaceRows(list, wanted.start, wanted.len, wanted.ids.len);
        };
        var buffer: [16]u8 = undefined;
        for (list.first..list.end) |i| {
            if (i >= rows.ids.items.len) break;
            const id = rows.ids.items[i];
            const row = ui.open(.{ .id = .index(id), .width = .fill });
            defer ui.close(row);
            ui.write(std.mem.print(&buffer, "row {d}", .{id}) catch unreachable, look);
        }
        if (ui.rowsToCopy(list)) |wanted| {
            for (wanted.first..wanted.end) |i| ui.copyRow(list, i, std.mem.print(&buffer, "row {d}", .{rows.ids.items[i]}) catch unreachable);
        }
    }

    fn open(harness: *Harness, rows: *Rows) !*Harness.Driver {
        return harness.openWindow(Talk, .{ .rows = rows }, .{ .size = .{ .w = 200, .h = 120 }, .sheet = ".list { user-select: contain }" });
    }

    fn change(w: *Harness.Driver, rows: *Rows, edit: Rows.Edit) !void {
        rows.edit = edit;
        try w.click(.{ .id = .named("edit") });
        try testing.expectEqual(null, rows.edit);
    }
};

test "a drag that scrolled its first row away stays in the element that contains it (css-ui-4 §6.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var rows: Talk.Rows = try .init(80);
    defer rows.deinit();
    const w = try Talk.open(&harness, &rows);
    try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 9999 });
    try w.expectText("row 79");
    const from = (try w.find(.{ .id = .index(79) })).rect;
    const above: Point = .{ .x = 25, .y = 10 };
    try move(w, .{ .x = 49, .y = from.y + 10 });
    try button(w, .{ .x = 49, .y = from.y + 10 }, true);
    try move(w, above);
    var frames: u32 = 0;
    while (w.find(.{ .id = .index(79) })) |_| : (frames += 1) {
        try testing.expect(frames < 400);
        try harness.advance(.fromMilliseconds(16));
    } else |err| try testing.expectEqual(error.TargetNotFound, err);
    try button(w, above, false);
    const text = w.takeCopy(.primary) orelse return error.TestExpectedCopy;
    try testing.expectStringStartsWith(text, "row ");
    try testing.expectStringEndsWith(text, "\nrow 78\nrow 7");
}

test "the ends of a selection move with their rows when others come in front of them" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var rows: Talk.Rows = try .init(60);
    defer rows.deinit();
    const w = try Talk.open(&harness, &rows);
    // From "w 1" to "row".
    try drag(w, .{ .x = 21, .y = 50 }, .{ .x = 29, .y = 110 });
    try expectCopy(w, "w 1\nrow 2\nrow 3\nrow");
    try testing.expectEqualStrings("w 1\nrow 2\nrow 3\nrow", rows.read.items);
    const pieces = w.window.core.scene.inserted.highlight.?.shown.items.len;
    try Talk.change(w, &rows, .{ .start = 0, .ids = &.{ 100, 101, 102 } });
    try testing.expectEqual(pieces, w.window.core.scene.inserted.highlight.?.shown.items.len);
    try expectCopy(w, "w 1\nrow 2\nrow 3\nrow");
    // Once none of the rows is declared, too.
    try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 700 });
    try w.expectNoText("row 4");
    try Talk.change(w, &rows, .{ .start = 1, .len = 1, .ids = &.{ 200, 201, 202 } });
    try expectCopy(w, "w 1\nrow 2\nrow 3\nrow");
    try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = -9999 });
    try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 120 });
    try w.expectText("row 4");
    try testing.expectEqual(pieces, w.window.core.scene.inserted.highlight.?.shown.items.len);
    try expectCopy(w, "w 1\nrow 2\nrow 3\nrow");
    // Rows past the ends move nothing either.
    try Talk.change(w, &rows, .{ .start = 30, .len = 2 });
    try expectCopy(w, "w 1\nrow 2\nrow 3\nrow");
}

test "an end whose row is replaced goes to the edge there, and rows replaced between the ends change the text" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const Case = struct { edit: Talk.Rows.Edit, copy: ?[]const u8 };
    for ([_]Case{
        // Between the ends.
        .{ .edit = .{ .start = 2, .len = 1, .ids = &.{ 100, 101 } }, .copy = "w 1\nrow 100\nrow 101\nrow 3\nrow" },
        // The row of the start, and that of the end.
        .{ .edit = .{ .start = 1, .len = 1, .ids = &.{100} }, .copy = "row 100\nrow 2\nrow 3\nrow" },
        .{ .edit = .{ .start = 4, .len = 1, .ids = &.{ 100, 101 } }, .copy = "w 1\nrow 2\nrow 3" },
        // A row that is declared again as the element it was.
        .{ .edit = .{ .start = 4, .len = 1, .ids = &.{4} }, .copy = "w 1\nrow 2\nrow 3\nrow" },
        // Both, which leaves nothing.
        .{ .edit = .{ .start = 0, .len = 6, .ids = &.{ 100, 101 } }, .copy = null },
    }) |case| for ([_]bool{ false, true }) |is_scrolled| {
        // An element that is not declared cannot be told from one that went.
        if (is_scrolled and case.edit.ids.len == 1 and case.edit.ids[0] == 4) continue;
        var rows: Talk.Rows = try .init(60);
        defer rows.deinit();
        const w = try Talk.open(&harness, &rows);
        try drag(w, .{ .x = 21, .y = 50 }, .{ .x = 29, .y = 110 });
        if (is_scrolled) try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 700 });
        try Talk.change(w, &rows, case.edit);
        errdefer std.debug.print("{any}, scrolled: {}\n", .{ case.edit, is_scrolled });
        try testing.expectEqualStrings(case.copy orelse "", rows.read.items);
        if (case.copy) |text| {
            try expectCopy(w, text);
        } else {
            try w.key("ctrl+c");
            try testing.expectEqual(null, w.takeCopy(.clipboard));
        }
    };
}

test "a copy of a part of one row holds that part once the row is no longer declared" {
    for ([_][2]f32{ .{ 11, 49 }, .{ 49, 11 } }) |ends| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var rows: Talk.Rows = try .init(60);
        defer rows.deinit();
        const w = try Talk.open(&harness, &rows);
        try drag(w, .{ .x = ends[0], .y = 50 }, .{ .x = ends[1], .y = 50 });
        try expectCopy(w, "ow 1");
        try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 700 });
        try expectCopy(w, "ow 1");
    }
}

/// A side bar with a text on each line, right of a column 200 wide of two
/// boxes: "one" in the first, and "two" in the second, which clips the rest of
/// what holds it. A badge with "on" lies over the end of the second.
const Beside = struct {
    pub const Props = struct {};

    pub fn render(_: *Beside, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        {
            const side = ui.open(.{ .classes = &.{.named("side")} });
            defer ui.close(side);
            for ([_][]const u8{ "s0", "s1", "s2", "s3", "s4", "s5" }) |bytes| ui.write(bytes, look);
        }
        const column = ui.open(.{ .classes = &.{.named("column")} });
        defer ui.close(column);
        {
            const box = ui.open(.{ .width = .fill, .height = .{ .fixed = 60 } });
            defer ui.close(box);
            ui.write("one", look);
        }
        {
            const box = ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .clip = true });
            defer ui.close(box);
            // It reaches past what the box shows.
            const inner = ui.open(.{ .width = .fill, .height = .{ .fixed = 100 } });
            defer ui.close(inner);
            ui.write("two", look);
        }
        const badge = ui.open(.{ .classes = &.{.named("badge")} });
        defer ui.close(badge);
        ui.write("on", look);
    }
};

test "a drag takes the text nearest in the innermost element under the pointer that holds any" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Beside, .{}, .{ .size = .{ .w = 260, .h = 160 }, .sheet =
        \\.side { position: absolute; left: 200px; top: 0 }
        \\.column { position: absolute; left: 0; top: 0; width: 200px; height: 160px }
        \\.badge { position: absolute; left: 150px; top: 84px; width: 40px; height: 30px }
    });
    const Case = struct { from: Point, to: Point, copy: []const u8 };
    for ([_]Case{
        // Beside "one", where "s0" is nearer, up to beside "two".
        .{ .from = .{ .x = 190, .y = 10 }, .to = .{ .x = 100, .y = 70 }, .copy = "two" },
        // From under "one", level with "s2", to its middle.
        .{ .from = .{ .x = 195, .y = 50 }, .to = .{ .x = 11, .y = 10 }, .copy = "ne" },
        // Where the box of "two" clips what holds it, the column is under the
        // pointer, and "on" the nearest in it.
        .{ .from = .{ .x = 190, .y = 130 }, .to = .{ .x = 1, .y = 70 }, .copy = "two\non" },
        // The badge lies over the box of "two".
        .{ .from = .{ .x = 186, .y = 95 }, .to = .{ .x = 151, .y = 88 }, .copy = "on" },
    }) |case| {
        try drag(w, case.from, case.to);
        const text = w.takeCopy(.primary) orelse return error.TestExpectedCopy;
        try testing.expectEqualStrings(case.copy, text);
    }
}

/// Texts at the left edge, and right of them a view with two rows, each of
/// which mounts another view at the right edge of the window.
const Nested = struct {
    pub const Props = struct {};

    pub fn render(_: *Nested, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(page);
        {
            const side = ui.open(.{ .width = .{ .fixed = 20 } });
            defer ui.close(side);
            for ([_][]const u8{ "s0", "s1", "s2", "s3" }) |bytes| ui.write(bytes, look);
        }
        _ = ui.mount(Middle, .{}, .{ .width = .{ .grow = 1 } });
    }

    const Middle = struct {
        pub const Props = struct {};

        pub fn render(_: *Middle, ui: *Ui, _: Middle.Props) !void {
            const column = ui.open(.{ .width = .fill });
            defer ui.close(column);
            for ([_][]const u8{ "first", "second" }, 0..) |bytes, i| {
                const row = ui.open(.{ .id = .index(i), .width = .fill, .align_cross = .end });
                defer ui.close(row);
                _ = ui.mount(Message, .{ .bytes = bytes }, .{ .width = .{ .fixed = 100 } });
            }
        }
    };

    const Message = struct {
        pub const Props = struct { bytes: []const u8 };

        pub fn render(_: *Message, ui: *Ui, props: Message.Props) !void {
            const box = ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .align_cross = .end });
            defer ui.close(box);
            ui.write(props.bytes, look);
        }
    };
};

test "a drag beside the text of a view that a mounted view mounts takes that text" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Nested, .{}, .{ .size = .{ .w = 260, .h = 80 } });
    // Both ends are nearer to a text at the left edge.
    try drag(w, .{ .x = 30, .y = 10 }, .{ .x = 40, .y = 50 });
    try testing.expectEqualStrings("first", w.takeCopy(.primary) orelse return error.TestExpectedCopy);
    try drag(w, .{ .x = 30, .y = 50 }, .{ .x = 230, .y = 50 });
    try testing.expectEqualStrings("sec", w.takeCopy(.primary) orelse return error.TestExpectedCopy);
    // The view around it paints nothing itself.
    try testing.expectEqual(.text, w.cursor());
}

test "a press keeps the place it found through a scroll that comes before the next frame, and a click asks for no frame" {
    // Row 1 stands from 40 to 60, and its words end at 50.
    const on_words: Point = .{ .x = 11, .y = 50 };
    const beside_words: Point = .{ .x = 150, .y = 50 };
    for ([_]Point{ on_words, beside_words }, [_][]const u8{ "ow 1\nrow 2\nr", "row 2\nr" }) |at, expected| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var rows: Talk.Rows = try .init(80);
        defer rows.deinit();
        const w = try Talk.open(&harness, &rows);
        try move(w, at);
        for ([_]bool{ true, false }) |pressed| {
            try w.window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = pressed } });
            try testing.expect(!w.window.core.is_stale);
        }
        // Row 3 comes to stand where row 1 did.
        try w.scroll(.{ .id = .named("list") }, .{ .x = 0, .y = 40 });
        try w.setModifiers(.{ .shift = true });
        try button(w, on_words, true);
        try button(w, on_words, false);
        try w.setModifiers(.{});
        try expectCopy(w, expected);
    }
}

/// A text over a text field and a button, each 20 tall.
const Form = struct {
    pub const Props = struct { model: *Field, text: *std.ArrayList(u8) };

    pub fn render(_: *Form, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.write("words", look);
        _ = ui.textField(.named("field"), props.model, .{ .text = props.text, .gpa = testing.allocator, .width = .{ .fixed = 100 } });
        ui.close(ui.open(.{ .id = .named("button"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true }));
    }
};

test "a press into a text field ends the selection of the page, and one on a button leaves it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var model: Field = .{};
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    const w = try harness.openWindow(Form, .{ .model = &model, .text = &text }, .{ .size = .{ .w = 200, .h = 100 } });
    try drag(w, .{ .x = 1, .y = 10 }, .{ .x = 39, .y = 10 });
    try w.click(.{ .id = .named("button") });
    try expectCopy(w, "word");
    const field = (try w.find(.{ .id = .named("field") })).center();
    try move(w, field);
    try testing.expect(w.window.core.selection.isActive());
    try button(w, field, true);
    try testing.expect(!w.window.core.selection.isActive());
    try testing.expectEqual(0, w.window.core.scene.inserted.highlight.?.shown.items.len);
    try button(w, field, false);
    try testing.expectEqualStrings("", w.window.core.selection.text.items);
}

/// A paragraph of "words and a link" wrapped at 120 over a text in a view of
/// its own, one that nothing selects from, one that keeps the arrow, and a
/// button, each 20 tall.
const Pointed = struct {
    pub const Props = struct {};

    pub fn render(_: *Pointed, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .{ .fixed = 120 }, .height = .fill });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        ui.write("words and ", look);
        const picture = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } });
        ui.close(picture);
        ui.write(" ", look);
        const link = ui.open(.{ .display = .@"inline", .clickable = true, .cursor = .pointer });
        ui.write("link", look);
        ui.close(link);
        ui.closeParagraph(p);
        _ = ui.mount(Inner, .{}, .{ .width = .fill });
        labeled(ui, .{ .classes = &.{.named("off")} }, "off");
        labeled(ui, .{ .cursor = .default }, "arrow");
        labeled(ui, .{ .clickable = true }, "button");
        const covered = ui.open(.{ .width = .fill, .position = .relative });
        labeled(ui, .{}, "covered");
        ui.close(ui.open(.{ .position = .absolute, .inset = &.zero, .clickable = true }));
        ui.close(covered);
        // The window draws these two outside the views that declare them.
        _ = ui.mount(Inner, .{ .classes = &.{.named("raised")} }, .{ .id = .index(1), .width = .fill });
        _ = ui.mount(Inner, .{ .classes = &.{.named("turned")} }, .{ .id = .index(2), .width = .fill });
    }

    const Inner = struct {
        pub const Props = struct { classes: []const Tape.Class = &.{} };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            const around = ui.open(.{ .width = .fill });
            defer ui.close(around);
            labeled(ui, .{ .classes = props.classes }, "inner");
        }
    };

    fn labeled(ui: *Ui, box: style.Box, bytes: []const u8) void {
        var wide = box;
        wide.width = .fill;
        const opened = ui.open(wide);
        defer ui.close(opened);
        ui.write(bytes, look);
    }
};

test "the pointer is an I-beam on the lines of a text that a press selects from, and nowhere else (css-ui-4 §6.1.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const w = try harness.openWindow(Pointed, .{}, .{ .size = .{ .w = 200, .h = 200 }, .sheet = ".off { user-select: none } .raised { position: relative; z-index: 1 } .turned { transform: perspective(200px) rotateY(20deg) }" });
    const Case = struct { at: Point, shape: style.Cursor };
    const cases = [_]Case{
        .{ .at = .{ .x = 25, .y = 10 }, .shape = .text },
        // The picture, and past the end of the first line.
        .{ .at = .{ .x = 105, .y = 10 }, .shape = .default },
        .{ .at = .{ .x = 150, .y = 10 }, .shape = .default },
        .{ .at = .{ .x = 25, .y = 30 }, .shape = .pointer },
        .{ .at = .{ .x = 75, .y = 30 }, .shape = .default },
        .{ .at = .{ .x = 25, .y = 50 }, .shape = .text },
        .{ .at = .{ .x = 75, .y = 50 }, .shape = .default },
        .{ .at = .{ .x = 15, .y = 70 }, .shape = .default },
        .{ .at = .{ .x = 15, .y = 90 }, .shape = .default },
        .{ .at = .{ .x = 15, .y = 110 }, .shape = .default },
        .{ .at = .{ .x = 15, .y = 130 }, .shape = .default },
        .{ .at = .{ .x = 25, .y = 150 }, .shape = .text },
        .{ .at = .{ .x = 75, .y = 150 }, .shape = .default },
        .{ .at = .{ .x = 25, .y = 170 }, .shape = .text },
        .{ .at = .{ .x = 75, .y = 170 }, .shape = .default },
        .{ .at = .{ .x = 15, .y = 190 }, .shape = .default },
    };
    for (cases) |case| {
        errdefer std.debug.print("at {d} {d}\n", .{ case.at.x, case.at.y });
        try move(w, case.at);
        try testing.expectEqual(case.shape, w.cursor());
        // A press that has selected nothing follows what is under it.
        try button(w, case.at, true);
        try testing.expectEqual(case.shape, w.cursor());
        try button(w, case.at, false);
    }
    // A drag that selects keeps the I-beam over what is no text and over an
    // element that takes a press, but not over one with a shape of its own.
    try button(w, .{ .x = 25, .y = 10 }, true);
    for ([_]Case{
        .{ .at = .{ .x = 150, .y = 10 }, .shape = .text },
        .{ .at = .{ .x = 15, .y = 110 }, .shape = .text },
        .{ .at = .{ .x = 25, .y = 30 }, .shape = .pointer },
        .{ .at = .{ .x = 15, .y = 90 }, .shape = .default },
        .{ .at = .{ .x = 15, .y = 190 }, .shape = .text },
    }) |case| {
        errdefer std.debug.print("dragged to {d} {d}\n", .{ case.at.x, case.at.y });
        try move(w, case.at);
        try testing.expectEqual(case.shape, w.cursor());
    }
    try button(w, .{ .x = 15, .y = 190 }, false);
    try testing.expectEqual(.default, w.cursor());
    // A press that a button holds selects no text it moves over.
    try button(w, .{ .x = 15, .y = 110 }, true);
    try move(w, .{ .x = 25, .y = 10 });
    try testing.expectEqual(.default, w.cursor());
    try button(w, .{ .x = 25, .y = 10 }, false);
    try testing.expectEqual(.text, w.cursor());
    try w.leave();
    try testing.expectEqual(.default, w.cursor());
}
