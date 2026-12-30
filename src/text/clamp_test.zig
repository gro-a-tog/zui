//! The clamps of a sheet, `line-clamp`, `max-lines`, `block-ellipsis` and
//! `continue` (css-overflow-4 §5), on the testing backend, whose glyphs are
//! half as wide as the font size and lines as high.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const css_clamp = @import("../layout/clamp.zig");
const inline_layout = @import("../layout/inline.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const Window = @import("../testing.zig").Window;
const Record = @import("../scene.zig").Record;

/// What `Page` declares, in order. Each that opens is of a class, and holds
/// what follows it up to its `close`.
pub const Item = union(enum) {
    block: []const u8,
    paragraph: []const u8,
    /// A paragraph that declares no `display`.
    bare: []const u8,
    inside: []const u8,
    /// An inline box and a paragraph of a class and a `display`.
    inline_kind: struct { []const u8, style.Display },
    paragraph_kind: struct { []const u8, style.Display },
    text: []const u8,
    close,
};

pub fn Page(comptime items: []const Item) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const Opened = union(enum) { node: Tape.Node, paragraph: @TypeOf(ui.openParagraph(.{}, .{})) };
            var opened: [6]Opened = undefined;
            var depth: usize = 0;
            inline for (items) |item| switch (item) {
                .block, .inside => |class| {
                    opened[depth] = .{ .node = ui.open(.{ .classes = comptime &.{.fromName(class)}, .display = if (item == .block) .block else .@"inline" }) };
                    depth += 1;
                },
                .paragraph => |class| {
                    opened[depth] = .{ .paragraph = ui.openParagraph(.{ .classes = comptime &.{.fromName(class)}, .display = .block }, .{}) };
                    depth += 1;
                },
                .bare => |class| {
                    opened[depth] = .{ .paragraph = ui.openParagraph(.{ .classes = comptime &.{.fromName(class)} }, .{}) };
                    depth += 1;
                },
                .inline_kind => |kind| {
                    opened[depth] = .{ .node = ui.open(.{ .classes = comptime &.{.fromName(kind[0])}, .display = kind[1] }) };
                    depth += 1;
                },
                .paragraph_kind => |kind| {
                    opened[depth] = .{ .paragraph = ui.openParagraph(.{ .classes = comptime &.{.fromName(kind[0])}, .display = kind[1] }, .{}) };
                    depth += 1;
                },
                .text => |bytes| ui.write(bytes, .{}),
                .close => {
                    depth -= 1;
                    switch (opened[depth]) {
                        .node => |node| ui.close(node),
                        .paragraph => |node| ui.closeParagraph(node),
                    }
                },
            };
        }
    };
}

fn sizeOf(window: *const Window, n: u32) geometry.Size {
    const rect = rectOf(window, n);
    return .{ .w = rect.w, .h = rect.h };
}

/// A window of `items` under `sheet`, with a font of 16 pixels that keeps the
/// line breaks of its text.
pub fn open(comptime items: []const Item, comptime sheet: []const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page(items), .{}, .{ .sheet = ".c { font-size: 16px; white-space: pre; width: 200px }" ++ sheet, .size = .{ .w = 800, .h = 600 } });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn tapeOf(window: *const Window) *const Tape {
    return &window.core.views.items(.tape)[Core.root];
}

/// The rectangle layout gave element `n` of the page.
pub fn rectOf(window: *const Window, n: u32) geometry.Rect {
    return tapeOf(window).nodes.items(.rect)[n];
}

fn linesOf(window: *const Window, p: usize) []const inline_layout.Line {
    return tapeOf(window).paragraphScratch().?.kept.items[p].lines.lines.items;
}

/// Checks the text of each line of paragraph `p`, and the mark its last one
/// ends in.
pub fn expectLines(window: *const Window, p: usize, expected: []const []const u8, mark: inline_layout.Marks.Kind) !void {
    const content = tapeOf(window).paragraphScratch().?.kept.items[p].shaped.content();
    const lines = linesOf(window, p);
    try testing.expectEqual(expected.len, lines.len);
    for (expected, lines) |bytes, line| {
        const start = if (line.first < content.glyphs.len) content.glyphs[line.first].cluster else content.text.len;
        const end = if (line.end < content.glyphs.len) content.glyphs[line.end].cluster else content.text.len;
        try testing.expectEqualStrings(bytes, std.mem.trimEnd(u8, content.text[start..end], " \n"));
    }
    try testing.expectEqual(mark, lines[lines.len - 1].mark);
}

/// The left edge of each glyph the window painted, in the order of the paint.
pub fn glyphsOf(window: *const Window, buffer: []Record) ![]const Record {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var glyphs: std.ArrayList(Record) = .initBuffer(buffer);
    for (records) |record| {
        if (record.kind == .glyph) glyphs.appendAssumeCapacity(record);
    }
    return glyphs.items;
}

test "an auto clamp shows the lines that fit in the most height of its block, with the margins after them (css-overflow-4 §5.2)" {
    const items: []const Item = &.{ .{ .block = "c" }, .{ .block = "m" }, .{ .paragraph = "p" }, .{ .text = "aa\nbb\ncc\ndd" }, .close, .close, .close };
    var window = try open(items, ".c { line-clamp: auto; max-height: 56px }");
    defer window.deinit();
    try expectLines(&window, 0, &.{ "aa", "bb", "cc" }, .ellipsis);
    try testing.expectEqual(48, rectOf(&window, 0).h);

    inline for (.{ "10px", "5%", "max(5%, 1px)" }) |value| {
        errdefer std.debug.print("margin-bottom: {s}\n", .{value});
        var margin = try open(items, ".c { line-clamp: auto; max-height: 56px } .m { margin-bottom: " ++ value ++ " }");
        defer margin.deinit();
        try expectLines(&margin, 0, &.{ "aa", "bb" }, .ellipsis);
        try testing.expectEqual(42, rectOf(&margin, 0).h);
    }

    // The content of a box with a height of its own takes that much.
    var fixed = try open(items, ".c { line-clamp: auto; max-height: 56px } .m { height: 20px }");
    defer fixed.deinit();
    try expectLines(&fixed, 0, &.{ "aa", "bb", "cc", "dd" }, .none);

    // With no limit there is no point.
    var none = try open(items, ".c { line-clamp: auto }");
    defer none.deinit();
    try expectLines(&none, 0, &.{ "aa", "bb", "cc", "dd" }, .none);
}

test "a box out of flow after the clamp point shows where no hidden box contains it (css-overflow-4 §5.3.1)" {
    var window = try open(&.{
        .{ .block = "c" },
        .{ .paragraph = "p" },
        .{ .text = "aa\nbb" },
        .close,
        .{ .block = "plain" },
        .{ .block = "out" },
        .close,
        .close,
        .{ .block = "around" },
        .{ .block = "out" },
        .close,
        .close,
        .{ .block = "float" },
        .close,
        .{ .block = "out" },
        .close,
        .close,
    }, ".c { position: relative; line-clamp: 1 } .plain, .around { height: 10px } .around { position: relative } .out { position: absolute; top: 5px; width: 6px; height: 7px } .float { float: left; width: 8px; height: 9px }");
    defer window.deinit();
    try testing.expectEqual(16, rectOf(&window, 0).h);
    try testing.expectEqual(0, rectOf(&window, 4).h);
    for ([_]u32{ 5, 9 }) |n| try testing.expectEqual(geometry.Rect{ .x = 0, .y = 5, .w = 6, .h = 7 }, rectOf(&window, n));
    for ([_]u32{ 6, 7, 8 }) |n| try testing.expectEqual(0, rectOf(&window, n).h);
}

test "a float before the clamp point makes the block no taller and shows no farther than its content (css-overflow-4 §5.3.1)" {
    var window = try open(&.{
        .{ .block = "c" },
        .{ .block = "float" },
        .close,
        .{ .paragraph = "p" },
        .{ .text = "aa\nbb" },
        .close,
        .close,
    }, ".c { line-clamp: 1; padding: 3px } .float { float: left; width: 8px; height: 100px; background: red }");
    defer window.deinit();
    try testing.expectEqual(22, rectOf(&window, 0).h);
    try testing.expectEqual(100, rectOf(&window, 1).h);
    const shown = css_clamp.shownOf(tapeOf(&window), 1).?;
    try testing.expectEqual(19, shown.y + shown.h);
}

test "a block whose lines are vertical on a horizontal page clamps them as a horizontal one does" {
    const items: []const Item = &.{ .{ .block = "c" }, .{ .paragraph = "p" }, .{ .text = "aa" }, .close, .{ .paragraph = "p" }, .{ .text = "bb\ncc\ndd" }, .close, .{ .block = "last" }, .close, .close };
    inline for (.{ "line-clamp: 2", "line-clamp: auto; max-block-size: 40px" }) |clamp| {
        inline for (.{ "vertical-rl", "vertical-lr", "sideways-lr" }) |mode| {
            errdefer std.log.err("{s} {s}", .{ clamp, mode });
            var window = try open(items, ".last { block-size: 5px } .c { width: auto; writing-mode: " ++ mode ++ "; inline-size: 100px; " ++ clamp ++ " }");
            defer window.deinit();
            try testing.expectEqual(geometry.Size{ .w = 32, .h = 100 }, sizeOf(&window, 0));
            try expectLines(&window, 0, &.{"aa"}, .none);
            try expectLines(&window, 1, &.{"bb"}, .ellipsis);
        }
    }
}

test "the content that a clamp hides and its ellipsis leave the width that the content gives alone (css-overflow-4 §4.2, §5.3)" {
    const items: []const Item = &.{ .{ .block = "c" }, .{ .paragraph = "p" }, .{ .text = "aa\nbbbbbb" }, .close, .{ .paragraph = "p" }, .{ .text = "cccccccc" }, .close, .close };
    var window = try open(items, ".c { width: max-content; line-clamp: 1 }");
    defer window.deinit();
    try testing.expectEqual(64, rectOf(&window, 0).w);
    var short = try open(&.{ .{ .paragraph = "c" }, .{ .text = "aa\nb" }, .close }, ".c { width: max-content; line-clamp: 1 }");
    defer short.deinit();
    try testing.expectEqual(16, rectOf(&short, 0).w);
}

test "a clamp ends in the string of block-ellipsis, and continue: collapse alone makes max-lines hide (css-overflow-4 §4.2, §5.3)" {
    const items: []const Item = &.{ .{ .block = "c" }, .{ .paragraph = "p" }, .{ .text = "aa\nbb" }, .close, .{ .block = "last" }, .close, .close };
    const Case = struct { sheet: []const u8, height: f32, mark: inline_layout.Marks.Kind, width: f32 };
    inline for ([_]Case{
        .{ .sheet = "line-clamp: 1", .height = 16, .mark = .ellipsis, .width = 24 },
        .{ .sheet = "line-clamp: 1 'xyz'", .height = 16, .mark = .ellipsis, .width = 40 },
        .{ .sheet = "line-clamp: 1 no-ellipsis", .height = 16, .mark = .none, .width = 16 },
        .{ .sheet = "line-clamp: 1; block-ellipsis: 'xyz'", .height = 16, .mark = .ellipsis, .width = 40 },
        .{ .sheet = "continue: collapse; max-lines: 1", .height = 16, .mark = .none, .width = 16 },
        .{ .sheet = "continue: collapse; max-lines: 1; block-ellipsis: ellipsis", .height = 16, .mark = .ellipsis, .width = 24 },
    }) |case| {
        var window = try open(items, ".last { height: 5px } .c { " ++ case.sheet ++ " }");
        defer window.deinit();
        errdefer std.log.err("{s}", .{case.sheet});
        try testing.expectEqual(case.height, rectOf(&window, 0).h);
        try expectLines(&window, 0, &.{"aa"}, case.mark);
        try testing.expectEqual(case.width, linesOf(&window, 0)[0].width);
    }
    var normal = try open(items, ".last { height: 5px } .c { line-clamp: 1; continue: normal }");
    defer normal.deinit();
    try testing.expectEqual(37, rectOf(&normal, 0).h);
}

test "text-overflow cuts the string of a clamp that is wider than its block, whichever way the block reads (css-overflow-4 §4.1, §4.2)" {
    const items: []const Item = &.{ .{ .paragraph = "c" }, .{ .text = "aa\nbb" }, .close };
    inline for (.{ "ltr", "rtl" }, .{ 32, 0 }) |direction, mark| {
        var window = try open(items, ".c { width: 40.4px; overflow: hidden; text-overflow: ellipsis; line-clamp: 1 'abcdefgh'; direction: " ++ direction ++ " }");
        defer window.deinit();
        var buffer: [16]Record = undefined;
        const glyphs = try glyphsOf(&window, &buffer);
        // Four letters of the string, and the ellipsis on the side it goes on.
        try testing.expectEqual(5, glyphs.len);
        try testing.expectEqual(mark, @round(glyphs[4].rect.x));
        for (glyphs) |glyph| try testing.expect(glyph.rect.x >= 0 and glyph.rect.x < 40);
    }
}

test "the lines of a box contained in size are none of the clamp around it (css-contain-3 §3.1)" {
    var window = try open(&.{
        .{ .block = "c" },
        .{ .block = "size" },
        .{ .paragraph = "p" },
        .{ .text = "aa\nbb" },
        .close,
        .close,
        .{ .paragraph = "p" },
        .{ .text = "cc\ndd" },
        .close,
        .close,
    }, ".c { line-clamp: 1 } .size { contain: size; height: 20px }");
    defer window.deinit();
    try expectLines(&window, 0, &.{ "aa", "bb" }, .none);
    try expectLines(&window, 1, &.{"cc"}, .ellipsis);
    try testing.expectEqual(36, rectOf(&window, 0).h);
}

test "a rule for the pointer that makes a formatting context of a box takes its lines out of the clamp around it, and one that makes none puts them back (css-overflow-4 §max-lines)" {
    const items = &[_]Item{ .{ .block = "c" }, .{ .bare = "p" }, .{ .text = "1\n2\n3\n4\n5" }, .close, .close };
    inline for ([_]struct { []const u8, []const u8 }{
        .{ "overflow: hidden", "overflow: clip" },
        .{ "overflow: scroll", "overflow: visible" },
        .{ "display: flow-root", "display: block" },
        .{ "float: left", "float: none" },
        .{ "contain: size; height: 80px", "contain: none; height: auto" },
    }) |case| inline for ([_]bool{ false, true }) |is_swapped| {
        const own, const pointed = if (is_swapped) .{ case[1], case[0] } else case;
        errdefer std.debug.print("{s}, and under the pointer {s}\n", .{ own, pointed });
        var window = try open(items, ".c { line-clamp: 3 } .p { " ++ own ++ " } .p:hover { " ++ pointed ++ " }");
        defer window.deinit();
        for ([_]?bool{ null, true, false, true }) |is_over| {
            if (is_over) |over| try window.dispatch(if (over) .{ .pointer_move = .{ .x = 5, .y = 5 } } else .pointer_leave);
            try window.frame();
            const height: f32 = if (is_swapped != (is_over orelse false)) 48 else 80;
            try testing.expectEqual(height, rectOf(&window, 1).h);
        }
    };
}

test "a clamp balances the lines before the point that it finds in lines not balanced (css-overflow-4 §5.3)" {
    // Unbalanced, the lines are "aa bb cc dd", "ee ff gg hh" and "ii", and
    // balanced they are three of three words.
    const items: []const Item = &.{ .{ .paragraph = "c" }, .{ .text = "aa bb cc dd ee ff gg hh ii" }, .close };
    const wraps = ".c { width: 88px; white-space: normal; text-wrap: balance; ";
    var window = try open(items, wraps ++ "line-clamp: 2 no-ellipsis }");
    defer window.deinit();
    try expectLines(&window, 0, &.{ "aa bb cc dd", "ee ff gg hh" }, .none);
    var auto = try open(items, wraps ++ "line-clamp: auto no-ellipsis; max-height: 40px }");
    defer auto.deinit();
    try expectLines(&auto, 0, &.{ "aa bb cc dd", "ee ff gg hh" }, .none);
    // The first two lines fit in 50 pixels as they are. Balanced with the third,
    // the second big word goes to the second line, and one line fits alone.
    const big = [_]Item{ .{ .inside = "big" }, .{ .text = "BB" }, .close };
    const tall = [_]Item{.{ .paragraph = "c" }} ++ big ++ [_]Item{.{ .text = " a " }} ++ big ++ [_]Item{ .{ .text = " cccc cccccc d" }, .close };
    var kept = try open(&tall, wraps ++ "line-clamp: auto no-ellipsis; max-height: 50px } .big { font-size: 32px }");
    defer kept.deinit();
    try expectLines(&kept, 0, &.{ "BB a BB", "cccc cccccc" }, .none);
    // A layout after the first finds the same point.
    try kept.resize(.{ .w = 800, .h = 600 }, 2);
    try kept.frame();
    try expectLines(&kept, 0, &.{ "BB a BB", "cccc cccccc" }, .none);
}

test "an auto clamp moves up where balancing left its last line no room (css-overflow-4 §5.3)" {
    // Unbalanced, "a a BB" is above "c", 32 and 16 high. Balanced, "BB" goes to
    // the second line, and the two are 48 high.
    const items: []const Item = &.{ .{ .paragraph = "c" }, .{ .text = "a a " }, .{ .inside = "big" }, .{ .text = "B" }, .close, .{ .text = " " }, .{ .inside = "big" }, .{ .text = "B" }, .close, .{ .text = " c" }, .close };
    const sheet = ".c { width: 84px; white-space: normal; line-clamp: auto; max-height: 50px; ";
    const big = " } .big { font-size: 32px }";
    var stable = try open(items, sheet ++ big);
    defer stable.deinit();
    try expectLines(&stable, 0, &.{ "a a B B", "c" }, .none);
    var window = try open(items, sheet ++ "text-wrap: balance" ++ big);
    defer window.deinit();
    try expectLines(&window, 0, &.{"a a B B"}, .ellipsis);
    try testing.expectEqual(32, rectOf(&window, 0).h);
}

test "a line that a clamp ends breaks a word at a soft hyphen, and shows the hyphen before the ellipsis (css-overflow-4 §4.2)" {
    var window = try open(&.{ .{ .paragraph = "c" }, .{ .text = "aa bbb\u{ad}ccc ddd" }, .close }, ".c { width: 76px; white-space: normal; hyphens: manual; line-clamp: 1 }");
    defer window.deinit();
    try expectLines(&window, 0, &.{"aa bbb\u{ad}"}, .hyphen_ellipsis);
    var buffer: [16]Record = undefined;
    const glyphs = try glyphsOf(&window, &buffer);
    // The stack of the tests draws the soft hyphen too.
    try testing.expectEqual(8, glyphs.len);
    const width = linesOf(&window, 0)[0].width;
    for ([_]f32{ width - 16, width - 8 }) |x| {
        for (glyphs) |glyph| {
            if (glyph.rect.x == x) break;
        } else return error.TestExpectedEqual;
    }
}

test "an inline box that goes on past the clamp point has no end edge, and one that ends before it has (css-break-3 §5.4)" {
    const items: []const Item = &.{ .{ .paragraph = "c" }, .{ .inside = "b" }, .{ .text = "aa " }, .close, .{ .inside = "b" }, .{ .text = "bb\ncc" }, .close, .close };
    var window = try open(items, ".c { line-clamp: 1; white-space: pre-line } .b { border: 2px solid red }");
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var rights: [2]bool = undefined;
    var count: usize = 0;
    for (records) |record| if (record.kind == .quad) {
        rights[count] = record.b[1] != 0;
        count += 1;
    };
    try testing.expectEqual(2, count);
    try testing.expectEqual([2]bool{ true, false }, rights);
}

test "the ellipsis of a clamp takes the color of the block and not of its first line (css-overflow-4 §4.2)" {
    var window = try open(&.{ .{ .paragraph = "c" }, .{ .text = "a\nb" }, .close }, ".c { line-clamp: 1; color: #010203 } .c::first-line { color: #040506 }");
    defer window.deinit();
    var buffer: [4]Record = undefined;
    const glyphs = try glyphsOf(&window, &buffer);
    try testing.expectEqual(2, glyphs.len);
    for (glyphs) |glyph| try testing.expectEqual(geometry.Color.rgb(if (glyph.rect.x == 0) 0x040506 else 0x010203), glyph.color);
}

test "a frame that starts the transition of a height still hides what follows a clamp point" {
    const Toggle = struct {
        pub const Props = struct { is_tall: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{ .display = .block });
            defer ui.close(page);
            {
                const c = ui.open(.{ .classes = comptime &.{.fromName("c")}, .display = .block });
                defer ui.close(c);
                inline for (.{ "first", "second" }) |name| {
                    const p = ui.openParagraph(.{ .id = .named(name), .display = .block, .padding = .{ .top = 5 } }, .{});
                    defer ui.closeParagraph(p);
                    ui.write("aa", .{});
                }
            }
            const names: []const Tape.Class = if (props.is_tall.*) comptime &.{ .fromName("panel"), .fromName("tall") } else comptime &.{.fromName("panel")};
            const panel = ui.open(.{ .classes = names, .display = .block });
            defer ui.close(panel);
            ui.write("aa", .{});
        }
    };
    var is_tall = false;
    var window: Window = try .init(testing.allocator, testing.io, Toggle, .{ .is_tall = &is_tall }, .{ .sheet = ".c { font-size: 16px; line-clamp: 1; interpolate-size: allow-keywords } .panel { height: 0; interpolate-size: allow-keywords; transition: height 1s linear } .panel.tall { height: auto }" });
    defer window.deinit();
    try window.frame();
    is_tall = true;
    window.invalidate();
    try window.frame();
    try testing.expect(window.hasFrameTimers());
    try testing.expectEqual(21, rectOf(&window, 1).h);
    try testing.expectEqual(0, rectOf(&window, 5).h);
}

test "an auto clamp counts the lines of a paragraph whatever its display" {
    var inside = try open(&.{ .{ .block = "c" }, .{ .bare = "p" }, .{ .text = "aa" }, .close, .{ .bare = "p" }, .{ .text = "bb\ncc\ndd" }, .close, .close }, ".c { line-clamp: auto; max-height: 56px }");
    defer inside.deinit();
    try testing.expectEqual(48, rectOf(&inside, 0).h);
    try expectLines(&inside, 1, &.{ "bb", "cc" }, .ellipsis);

    var alone = try open(&.{ .{ .bare = "c" }, .{ .text = "aa\nbb\ncc\ndd" }, .close }, ".c { line-clamp: auto; max-height: 40px }");
    defer alone.deinit();
    try testing.expectEqual(32, rectOf(&alone, 0).h);
    try expectLines(&alone, 0, &.{ "aa", "bb" }, .ellipsis);
}

/// A view whose block of class `c` holds `blocks` paragraphs of `text`, or is
/// itself the paragraph where there are none.
const Quote = struct {
    pub const Props = struct { text: *const []const u8, blocks: u32 };

    pub fn render(_: *Quote, ui: *Ui, props: Props) !void {
        if (props.blocks == 0) {
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("c")}, .width = .fill }, .{});
            defer ui.closeParagraph(p);
            return ui.write(props.text.*, .{});
        }
        const c = ui.open(.{ .classes = comptime &.{.fromName("c")}, .display = .block });
        defer ui.close(c);
        for (0..props.blocks) |i| {
            const p = ui.openParagraph(.{ .id = .index(i), .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write(props.text.*, .{});
        }
    }
};

test "a clamp lays out the view it is in and no other, and only when that view changes" {
    const Pane = struct {
        pub const Props = struct { quote: Quote.Props, typed: *const []const u8 };

        pub fn render(_: *@This(), ui: *Ui, props: @This().Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(page);
            _ = ui.mount(Quote, props.quote, .{ .id = .named("quote"), .width = .fill });
            _ = ui.mount(Field, .{ .typed = props.typed }, .{ .id = .named("field"), .width = .fill });
        }

        const Field = struct {
            pub const Props = struct { typed: *const []const u8 };

            pub fn render(_: *Field, ui: *Ui, props: Field.Props) !void {
                const box = ui.open(.{ .width = .fill, .margin = .{ .top = .{ .fixed = 1 } } });
                defer ui.close(box);
                ui.write(props.typed.*, .{});
            }
        };
    };
    // How often the view is laid out when it changes: once with all of its
    // content, and once without what the clamp hides, where that is a block.
    for ([_]u32{ 0, 1, 3 }, [_]u32{ 1, 1, 2 }) |blocks, own_layouts| {
        var text: []const u8 = "aa\nbb\ncc";
        var typed: []const u8 = "a";
        var window: Window = try .init(testing.allocator, testing.io, Pane, .{ .quote = .{ .text = &text, .blocks = blocks }, .typed = &typed }, .{ .sheet = ".c { font-size: 16px; line-height: 24px; white-space: pre; line-clamp: 2 }" });
        defer window.deinit();
        try window.frame();
        const views = window.core.views.slice();
        const quote, const field = views.items(.children)[Core.root].items[0..2].*;
        try testing.expectEqual(48, views.items(.size)[quote].h);
        try testing.expect(!views.items(.tape)[field].layout_scratch.?.apart.has_clamp);

        typed = "ab";
        window.core.invalidate(field);
        try window.frame();
        try testing.expectEqual(2, window.core.stats.layouts);

        text = "aa\ndd\ncc";
        window.core.invalidate(quote);
        try window.frame();
        try testing.expectEqual(1 + own_layouts, window.core.stats.layouts);
        try testing.expectEqual(48, views.items(.size)[quote].h);
    }
}

test "a clamp counts no rows at a width that no layout wrote" {
    var text: []const u8 = "aa\nbb\ncc";
    var window: Window = try .init(testing.allocator, testing.io, Quote, .{ .text = &text, .blocks = 3 }, .{ .sheet = ".c { font-size: 16px; line-height: 24px; white-space: pre; line-clamp: 2 }" });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const rects = core.tapeOf(Core.root).nodes.items(.rect);
    const placed = try testing.allocator.dupe(@TypeOf(rects[0]), rects);
    defer testing.allocator.free(placed);
    // What the memory of an element holds that a body just declared.
    for ([_]f32{ 0, 1e-40, 1000 }) |garbage| {
        @memset(rects, .{ .w = garbage, .h = garbage });
        core.views.items(.dirty)[Core.root].layout = true;
        core.is_stale = true;
        try window.frame();
        try testing.expectEqual(2, core.stats.layouts);
        try testing.expectEqualSlices(@TypeOf(rects[0]), placed, rects);
    }
}

test "a clamp in an atomic inline counts the lines at the width before its edges move to device pixels" {
    // Five letters are 32.5 pixels wide, which are 33 from the corner that the
    // atomic inline is laid out from, and 32 after the 6.5 of the letter before.
    const sheet = ".o { font-size: 13px; white-space: pre-wrap } .d { line-clamp: 2 }";
    var alone = try open(&.{ .{ .bare = "o" }, .{ .text = "x" }, .{ .paragraph_kind = .{ "d", .inline_block } }, .{ .text = "aa bb\ncc dd\nee ff" }, .close, .close }, sheet);
    defer alone.deinit();
    try testing.expectEqual(32, rectOf(&alone, 4).w);
    try expectLines(&alone, 1, &.{ "aa bb", "cc" }, .ellipsis);

    var after = try open(&.{ .{ .bare = "o" }, .{ .text = "x" }, .{ .inline_kind = .{ "d", .inline_block } }, .{ .paragraph = "p" }, .{ .text = "aa bb" }, .close, .{ .paragraph = "p" }, .{ .text = "cc\ndd" }, .close, .close, .close }, sheet);
    defer after.deinit();
    try expectLines(&after, 1, &.{"aa bb"}, .none);
    try expectLines(&after, 2, &.{"cc"}, .ellipsis);
}

test "max-lines alone counts the lines of the paragraph before, which has no width until it is placed" {
    const Texts = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const c = ui.open(.{ .classes = comptime &.{.fromName("c")} });
            defer ui.close(c);
            for ([_][]const u8{ "aa\nbb", "cc\ndd\nee" }, 0..) |bytes, i| {
                const p = ui.openParagraph(.{ .id = .index(i) }, .{});
                defer ui.closeParagraph(p);
                ui.write(bytes, .{});
            }
        }
    };
    var window: Window = try .init(testing.allocator, testing.io, Texts, .{}, .{ .sheet = ".c { font-size: 16px; line-height: 24px; white-space: pre; max-lines: 3 }" });
    defer window.deinit();
    try window.frame();
    const tape = tapeOf(&window);
    try testing.expectEqual(48, rectOf(&window, 1).h);
    try testing.expectEqual(24, rectOf(&window, tape.nodes.items(.end)[1]).h);
}

test "a row that a list adds once it knows how high its rows are shows what its clamp leaves" {
    const List = struct {
        pub const Props = struct { quote: Quote.Props };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const list = ui.measuredList(.named("list"), .{ .count = 100, .estimate = 300 });
            defer ui.close(list.node);
            for (list.first..list.end) |row| _ = ui.mount(Quote, props.quote, .{ .id = .index(row), .width = .fill });
        }
    };
    const text: []const u8 = "aa";
    var window: Window = try .init(testing.allocator, testing.io, List, .{ .quote = .{ .text = &text, .blocks = 3 } }, .{ .sheet = ".c { font-size: 16px; line-height: 24px; line-clamp: 2 }", .size = .{ .w = 800, .h = 600 } });
    defer window.deinit();
    try window.frame();
    const views = window.core.views.slice();
    const rows = views.items(.children)[Core.root].items;
    try testing.expect(rows.len >= 600 / 48);
    for (rows) |row| try testing.expectEqual(48, views.items(.size)[row].h);
}
