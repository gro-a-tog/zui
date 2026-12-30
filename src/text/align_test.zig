//! `text-align` (css-text-3 §6.1) of a sheet for a text that stands in no
//! paragraph, on the testing backend, whose glyphs are half as wide as the
//! font size.

const std = @import("std");
const testing = std.testing;
const clamp_test = @import("clamp_test.zig");
const Core = @import("../Window.zig");
const edit = @import("../edit.zig");
const Harness = @import("../testing.zig").Harness;
const Item = clamp_test.Item;
const Record = @import("../scene.zig").Record;
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Window = @import("../testing.zig").Window;

/// Checks the left edge of each glyph the window painted.
fn expectLefts(window: *const Window, xs: []const f32) !void {
    var buffer: [64]Record = undefined;
    const glyphs = try clamp_test.glyphsOf(window, &buffer);
    var lefts: [64]f32 = undefined;
    for (glyphs, lefts[0..glyphs.len]) |glyph, *left| left.* = glyph.rect.x;
    try testing.expectEqualSlices(f32, xs, lefts[0..glyphs.len]);
}

test "each row of a loose text stands where the alignment around it puts it" {
    const page = [_]Item{ .{ .block = "c" }, .{ .block = "i" }, .{ .text = "aa\nbbbb" }, .close, .close };
    inline for (.{
        .{ "", 0, 0 },
        .{ ".c { text-align: center }", 92, 84 },
        .{ ".c { text-align: right }", 184, 168 },
        .{ ".c { text-align: end } .i { text-align: start }", 0, 0 },
        .{ ".i { text-align: end }", 184, 168 },
        .{ ".c { text-align: justify }", 0, 0 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try clamp_test.open(&page, case[0]);
        defer window.deinit();
        try expectLefts(&window, &.{ case[1], case[1] + 8, case[2], case[2] + 8, case[2] + 16, case[2] + 24 });
    }
}

test "the rows of a text that is an item of a flex container are aligned in the item (css-flexbox-1 §4)" {
    const page = [_]Item{ .{ .inline_kind = .{ "c", .flex } }, .{ .text = "aa\nbbbb" }, .close };
    inline for (.{ .{ "", 8, 0 }, .{ "; flex-direction: column; align-items: stretch", 92, 84 }, .{ "; flex-direction: column; align-items: flex-end", 176, 168 } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try clamp_test.open(&page, ".c { text-align: center" ++ case[0] ++ " }");
        defer window.deinit();
        try expectLefts(&window, &.{ case[1], case[1] + 8, case[2], case[2] + 8, case[2] + 16, case[2] + 24 });
    }
}

test "a loose text beside a float aligns each row in the room beside it" {
    const page = [_]Item{ .{ .block = "c" }, .{ .block = "f" }, .close, .{ .text = "aa\nbb" }, .close };
    inline for (.{ .{ "start", 24, 0 }, .{ "center", 36, 24 }, .{ "end", 48, 48 } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try clamp_test.open(&page, ".c { width: 64px; text-align: " ++ case[0] ++ " } .f { float: left; width: 24px; height: 16px }");
        defer window.deinit();
        try expectLefts(&window, &.{ case[1], case[1] + 8, case[2], case[2] + 8 });
    }
}

/// Checks that a text of `bytes` in a box paints each glyph and each line
/// beside them where a paragraph of them does, under `sheet`.
fn expectAsParagraph(comptime bytes: []const u8, comptime sheet: []const u8) !void {
    errdefer std.debug.print("\"{s}\" {s}\n", .{ bytes, sheet });
    var painted: [2][]Record = @splat(&.{});
    defer for (painted) |records| testing.allocator.free(records);
    inline for (.{ Item{ .paragraph = "c" }, Item{ .block = "c" } }, &painted) |outer, *records| {
        var window = try clamp_test.open(&.{ outer, .{ .text = bytes }, .close }, ".c { white-space: pre-wrap; width: 64px }" ++ sheet);
        defer window.deinit();
        records.* = try window.renderer.records(testing.allocator);
        // An ellipsis paints before a paragraph's glyphs and after a row's.
        std.mem.sortUnstable(Record, records.*, {}, isBefore);
    }
    try testing.expectEqual(painted[0].len, painted[1].len);
    for (painted[0], painted[1]) |expected, actual| {
        try testing.expectEqual(expected.kind, actual.kind);
        try testing.expectEqual(expected.rect, actual.rect);
    }
}

fn isBefore(_: void, a: Record, b: Record) bool {
    if (a.rect.y != b.rect.y) return a.rect.y < b.rect.y;
    return if (a.rect.x != b.rect.x) a.rect.x < b.rect.x else @backingInt(a.kind) < @backingInt(b.kind);
}

test "a loose text stands as the lines of a paragraph do" {
    @setEvalBranchQuota(100_000);
    inline for (.{ "center", "end", "left", "right" }) |text_align| {
        const aligned = ".c { text-align: " ++ text_align ++ " }";
        inline for (.{ "aa bbbb cc\ndd", "\u{5d0}\u{5d1} \u{5d2}\u{5d3}\u{5d4}\u{5d5} ab\n\u{5d6}", "abcdefghijklmnop qr" }) |bytes| {
            inline for (.{
                "",
                "direction: rtl",
                "white-space: normal",
                "text-overflow: ellipsis; overflow: hidden",
                "padding: 0 3px; border: 1px solid red",
                "writing-mode: vertical-rl; height: 64px",
                "text-decoration: underline",
                "text-emphasis: dot",
            }) |declarations| try expectAsParagraph(bytes, aligned ++ ".c { " ++ declarations ++ " }");
        }
        try expectAsParagraph("aa bbbb cc\ndd", aligned ++ ".c { text-indent: 12px }");
    }
}

test "texts that share their glyphs each stand in the box they are in" {
    const page = [_]Item{ .{ .block = "c" }, .{ .text = "aaaa" }, .{ .block = "h" }, .{ .text = "aaaa" }, .close, .{ .block = "s" }, .{ .text = "aaaa" }, .close, .close };
    var window = try clamp_test.open(&page, ".c { text-align: end } .h { width: 100px } .s { width: 100px; text-align: start }");
    defer window.deinit();
    for (0..2) |_| {
        try expectLefts(&window, &.{ 168, 176, 184, 192, 68, 76, 84, 92, 0, 8, 16, 24 });
        window.core.is_stale = true;
        try window.frame();
    }
}

test "a class that changes moves the text of its view and of the views inside" {
    const Outer = struct {
        pub const Props = struct { class: *const []const u8 };

        pub fn render(_: *@This(), ui: *Ui, props: @This().Props) !void {
            const box = ui.open(.{ .classes = &.{ .fromName("c"), .fromName(props.class.*) }, .display = .block });
            defer ui.close(box);
            ui.write("aa", .{});
            _ = ui.mount(Inner, .{}, .{ .id = .named("inner"), .width = .fill });
        }

        const Inner = struct {
            pub const Props = struct {};

            pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
                const box = ui.open(.{ .display = .block, .width = .fill });
                defer ui.close(box);
                ui.write("bbbb", .{});
            }
        };
    };
    var class: []const u8 = "none";
    var window: Window = try .init(testing.allocator, testing.io, Outer, .{ .class = &class }, .{ .sheet = ".c { font-size: 16px; width: 200px } .center { text-align: center } .end { text-align: end }" });
    defer window.deinit();
    for ([_][]const u8{ "none", "center", "end", "none" }, [_]f32{ 0, 0.5, 1, 0 }) |name, share| {
        errdefer std.debug.print("{s}\n", .{name});
        class = name;
        window.core.invalidate(Core.root);
        try window.frame();
        const first = 184 * share;
        const second = 168 * share;
        try expectLefts(&window, &.{ first, first + 8, second, second + 8, second + 16, second + 24 });
    }
}

test "a text field and a text area keep their text and their caret at the start" {
    const Form = struct {
        pub const Props = struct { model: *edit.Field, text: *std.ArrayList(u8) };

        pub fn render(_: *@This(), ui: *Ui, props: @This().Props) !void {
            const box = ui.open(.{ .classes = comptime &.{.fromName("c")}, .display = .block });
            defer ui.close(box);
            _ = ui.textField(.named("name"), props.model, .{ .text = props.text, .gpa = testing.allocator, .width = .{ .fixed = 200 } });
            _ = ui.textArea(.named("message"), props.model, .{ .text = props.text, .gpa = testing.allocator, .width = .{ .fixed = 200 } });
        }
    };
    var held: [2][]const Record = @splat(&.{});
    defer for (held) |records| testing.allocator.free(records);
    for ([_][]const u8{ "", ".c { text-align: center }" }, &held) |sheet, *records| {
        var model: edit.Field = .{};
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const window = try harness.openWindow(Form, .{ .model = &model, .text = &text }, .{ .size = .{ .w = 400, .h = 100 }, .sheet = sheet });
        try text.appendSlice(testing.allocator, "abcdef\ng");
        try window.click(.{ .id = .named("message") });
        records.* = try window.records(testing.allocator);
    }
    try testing.expectEqual(held[0].len, held[1].len);
    for (held[0], held[1]) |expected, actual| try testing.expectEqual(expected.rect, actual.rect);
}

test "a drag selects the letters of a centered text where they stand" {
    const Lines = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: @This().Props) !void {
            const page = ui.open(.{ .display = .block });
            defer ui.close(page);
            // The second shares the glyphs of the first, and cuts them last.
            for ([_]f32{ 100, 180 }) |width| {
                const box = ui.open(.{ .classes = comptime &.{.fromName("c")}, .display = .block, .width = .{ .fixed = width } });
                defer ui.close(box);
                const look: style.Text = .{ .size = 20, .line_height = 20, .wrap = .words };
                ui.write("aaaa bbbbbbbb", look);
            }
        }
    };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const window = try harness.openWindow(Lines, .{}, .{ .size = .{ .w = 200, .h = 100 }, .sheet = ".c { text-align: center }" });
    // From after the second letter of the first row to after the second of the
    // second row, whose rows are 40 and 80 wide.
    try window.act(&.{
        .{ .pointer_move = .{ .x = 51, .y = 10 } },
        .{ .pointer_button = .{ .position = .{ .x = 51, .y = 10 }, .button = .left, .pressed = true } },
        .{ .pointer_move = .{ .x = 40, .y = 25 } },
        .{ .pointer_move = .{ .x = 29, .y = 30 } },
        .{ .pointer_button = .{ .position = .{ .x = 29, .y = 30 }, .button = .left, .pressed = false } },
    });
    try testing.expectEqualStrings("aa bb", window.takeCopy(.primary) orelse return error.TestExpectedCopy);
    const quads = window.window.core.scene.inserted.highlight.?.shown.items;
    try testing.expectEqual(2, quads.len);
    try testing.expectEqual(50, quads[0].rect.x);
    try testing.expectEqual(10, quads[1].rect.x);
    try testing.expectEqual(20, quads[1].rect.w);
}
