//! White space, line breaking and alignment of paragraphs under a sheet
//! (css-text-3 §4 to §7), on the testing backend, whose glyphs are half as wide
//! as the font size and lines as high.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const inline_layout = @import("../layout/inline.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const Window = @import("../testing.zig").Window;
const joiner = @import("cursive.zig").joiner;

/// What a paragraph of `Page` holds, in order.
const Item = union(enum) {
    text: []const u8,
    /// An inline box of a class, up to the next `close`.
    open: []const u8,
    /// A block 10 pixels square of a class.
    atomic: []const u8,
    close,
};

/// A block of class `outer` that holds a paragraph of class `p`, and after
/// it a block 10 pixels high.
fn Page(comptime items: []const Item) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = comptime &.{.fromName("outer")}, .display = .block });
            defer ui.close(outer);
            {
                const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")}, .display = .block }, .{});
                defer ui.closeParagraph(p);
                var opened: [4]Tape.Node = undefined;
                var depth: usize = 0;
                inline for (items) |item| switch (item) {
                    .text => |bytes| ui.write(bytes, .{}),
                    .open => |class| {
                        opened[depth] = ui.open(.{ .classes = comptime &.{.fromName(class)} });
                        depth += 1;
                    },
                    .atomic => |class| ui.close(ui.open(.{ .classes = comptime &.{.fromName(class)}, .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } })),
                    .close => {
                        depth -= 1;
                        ui.close(opened[depth]);
                    },
                };
            }
            ui.close(ui.open(.{ .classes = comptime &.{.fromName("after")}, .display = .block, .height = .{ .fixed = 10 } }));
        }
    };
}

/// A window whose only paragraph `items` makes, laid out under `sheet` with a
/// font of 16 pixels.
fn open(comptime items: []const Item, comptime sheet: []const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page(items), .{}, .{ .sheet = ".p { font-size: 16px }" ++ sheet, .size = .{ .w = 800, .h = 600 } });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn keptOf(window: *const Window) *const inline_layout.Kept {
    return &window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[0];
}

/// The rectangle layout gave element `n` of the page.
fn rectOf(window: *const Window, n: u32) geometry.Rect {
    return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[n];
}

/// Checks the text of each line of the paragraph, whose spaces that go at the
/// end of a line stay in it.
fn expectLines(window: *const Window, expected: []const []const u8) !void {
    const kept = keptOf(window);
    const content = kept.shaped.content();
    const lines = kept.lines.lines.items;
    for (expected, 0..) |bytes, index| {
        try testing.expect(index < lines.len);
        const line = lines[index];
        const start = if (line.first < content.glyphs.len) content.glyphs[line.first].cluster else content.text.len;
        const end = if (line.end < content.glyphs.len) content.glyphs[line.end].cluster else content.text.len;
        try testing.expectEqualStrings(bytes, std.mem.trimEnd(u8, content.text[start..end], "\n"));
    }
    try testing.expectEqual(expected.len, lines.len);
}

/// The pen of the glyph that byte `offset` of the paragraph's text starts.
fn penOf(window: *const Window, offset: u32) geometry.Point {
    const kept = keptOf(window);
    for (kept.shaped.glyphs.items, kept.lines.positions.items) |glyph, position| {
        if (glyph.cluster == offset) return position;
    }
    unreachable;
}

test "a preserved tab goes on to a stop of the block, whatever inline boxes stand before it" {
    // Stops 32 apart from the edge of the block: the box's padding moves the
    // tab's own pen and no stop.
    var window = try open(&.{ .{ .text = "a" }, .{ .open = "b" }, .{ .text = "\tb" }, .close }, ".p { white-space: pre; tab-size: 4 } .b { padding-left: 10px }");
    defer window.deinit();
    try testing.expectEqual(32, penOf(&window, 2).x);
}

test "a tab whose size is 0 takes no room, and one closer than half a digit to its stop is passed over" {
    var none = try open(&.{.{ .text = "a\tb" }}, ".p { white-space: pre; tab-size: 0 }");
    defer none.deinit();
    try testing.expectEqual(8, penOf(&none, 2).x);
    // The stop at 10 is 2 from the pen at 8, less than half of a digit's 8.
    var close = try open(&.{.{ .text = "a\tb" }}, ".p { white-space: pre; tab-size: 10px }");
    defer close.deinit();
    try testing.expectEqual(20, penOf(&close, 2).x);
}

test "a tab goes to a stop of the line it stands on, and to the next line where it does not fit (css-text-3 §4.2)" {
    // The tab of "a a" is one space wide on the second line, and would be four
    // where the paragraph stands on one line.
    var window = try open(&.{ .{ .text = "aaaa a a" }, .{ .open = "tab" }, .{ .text = "\t" }, .close }, ".p { width: 32px; white-space: normal; tab-size: 4 } .tab { white-space: pre }");
    defer window.deinit();
    try expectLines(&window, &.{ "aaaa ", "a a\t" });
    var next = try open(&.{ .{ .text = "aa aa" }, .{ .open = "tab" }, .{ .text = "\tb" }, .close }, ".p { width: 48px; white-space: normal; tab-size: 4 } .tab { white-space: pre }");
    defer next.deinit();
    try expectLines(&next, &.{ "aa ", "aa\tb" });
    try testing.expectEqual(32, penOf(&next, 6).x);
}

test "a collapsible space that goes at the end of a line leaves its inline box no room for it" {
    var window = try open(&.{ .{ .open = "b" }, .{ .text = "aaa " }, .close, .{ .text = "bbb" } }, ".p { width: 40px; white-space: normal }");
    defer window.deinit();
    try expectLines(&window, &.{ "aaa ", "bbb" });
    try testing.expectEqual(3 * 8, keptOf(&window).lines.fragments.items[0].rect.w);
}

test "a line that justify spreads adds no room in the white space that hangs at its end" {
    var window = try open(&.{.{ .text = "a b   ccccc" }}, ".p { width: 40px; white-space: pre-wrap; text-align: justify }");
    defer window.deinit();
    try expectLines(&window, &.{ "a b   ", "ccccc" });
    // The one separator inside the line takes the 16 that are left.
    try testing.expectEqual(40 - 8, penOf(&window, 2).x);
}

test "letters that justification spreads form no ligature (css-text-3 §8.2)" {
    inline for (.{
        .{ "text-align: justify", 3 },
        .{ "text-justify: inter-character", 3 },
        .{ "text-align: justify; text-justify: inter-character", 4 },
        .{ "text-align-last: justify; text-justify: inter-character", 4 },
    }) |case| {
        var window = try open(&.{.{ .text = "a<=b" }}, ".p { white-space: normal; " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[1], keptOf(&window).shaped.glyphs.items.len);
    }
}

test "a line that justify spreads keeps its tab stops, and adds room past the last tab alone (css-text-3 §7.3)" {
    var window = try open(&.{.{ .text = "a b\tc d eeee" }}, ".p { width: 64px; white-space: pre-wrap; tab-size: 4; text-align: justify }");
    defer window.deinit();
    try expectLines(&window, &.{ "a b\tc d ", "eeee" });
    // The line is 56 wide, and its last separator takes the 8 that are left.
    for ([_]u32{ 0, 2, 4, 6 }, [_]f32{ 0, 16, 32, 56 }) |offset, x| try testing.expectEqual(x, penOf(&window, offset).x);
}

test "an ogham space mark at the end of a line goes as a space does, and is not drawn (css-text-3 §4.1.2)" {
    const words: []const Item = &.{.{ .text = "aaa \u{1680}bbb\u{1680}b" }};
    var window = try open(words, ".p { width: 40px; white-space: normal }");
    defer window.deinit();
    try expectLines(&window, &.{ "aaa \u{1680}", "bbb\u{1680}b" });
    try testing.expectEqual(3 * 8, keptOf(&window).lines.lines.items[0].width);
    // The one inside the second line is drawn.
    try testing.expectEqualSlices(u32, &.{4}, keptOf(&window).lines.hidden.items);
    // One that hangs is drawn too.
    var kept = try open(words, ".p { width: 40px; white-space: pre-wrap }");
    defer kept.deinit();
    try testing.expectEqual(0, keptOf(&kept).lines.hidden.items.len);
}

test "a space before a zero width space at the end of a line hangs with it" {
    var window = try open(&.{.{ .text = "aaaa \u{200b}bbb" }}, ".p { width: 32px; white-space: pre-wrap }");
    defer window.deinit();
    try expectLines(&window, &.{ "aaaa \u{200b}", "bbb" });
    try testing.expectEqual(4 * 8, keptOf(&window).lines.lines.items[0].width);
}

test "a space after a float goes where one stands before the float (css-text-3 §4.1.1)" {
    var window = try open(&.{ .{ .text = "a " }, .{ .open = "f" }, .close, .{ .text = " b" } }, ".p { width: 200px; white-space: normal } .f { float: right; width: 8px; height: 4px }");
    defer window.deinit();
    try expectLines(&window, &.{"a \u{fffc}b"});
}

test "a collapsible space after a preserved one stays (css-text-3 §4.1.1)" {
    var window = try open(&.{ .{ .open = "kept" }, .{ .text = "a " }, .close, .{ .text = " b" } }, ".p { width: 200px; white-space: normal } .kept { white-space: pre }");
    defer window.deinit();
    try expectLines(&window, &.{"a  b"});
}

test "a box out of flow alone in its paragraph stands behind the indent of the line it would start (CSS 2.2 §10.3.7)" {
    var window = try open(&.{.{ .atomic = "out" }}, ".p { width: 200px; text-indent: 30px } .out { position: absolute }");
    defer window.deinit();
    try testing.expectEqual(geometry.Rect{ .x = 30, .w = 10, .h = 10 }, rectOf(&window, 3));
}

test "a segment break after a zero width space goes, though a float stands between them (css-text-3 §4.1.3)" {
    var window = try open(&.{ .{ .text = "a\u{200b}" }, .{ .open = "f" }, .close, .{ .text = "\nb" } }, ".p { width: 200px; white-space: normal } .f { float: right; width: 8px; height: 4px }");
    defer window.deinit();
    try expectLines(&window, &.{"a\u{200b}\u{fffc}b"});
}

test "a segment break at the start of a box goes with the text before it, however long that text grew" {
    const letters: [40][3]u8 = comptime @splat("\u{4e00}".*);
    const more: []const Item = comptime &.{ .{ .open = "b" }, .{ .text = "\n" ++ std.mem.asBytes(&letters) }, .close };
    var window = try open(comptime &[_]Item{.{ .text = "\u{4e00}" }} ++ more ++ more ++ more ++ more ++ more ++ more ++ more ++ more ++ more ++ more ++ more ++ more, ".p { white-space: normal }");
    defer window.deinit();
    try testing.expectEqual(3 + 12 * 40 * 3, keptOf(&window).shaped.text.items.len);
}

test "under plaintext each forced break starts a bidi paragraph with a direction of its own" {
    var window = try open(&.{.{ .text = "ab\n\u{5d0}\u{5d1}" }}, ".p { width: 80px; white-space: pre; unicode-bidi: plaintext; text-align: start }");
    defer window.deinit();
    try testing.expectEqual(0, penOf(&window, 0).x);
    try testing.expectEqual(80 - 16, penOf(&window, 5).x);
}

test "under plaintext a block among the runs starts a bidi paragraph with a direction of its own (css-writing-modes-4 §2.4.2)" {
    const runs: []const Item = &.{ .{ .text = "ab" }, .{ .open = "b" }, .{ .open = "block" }, .close, .close, .{ .text = "\u{5d0}\u{5d1}" } };
    var window = try open(runs, ".p { width: 80px; unicode-bidi: plaintext; text-align: start } .block { display: block; height: 4px }");
    defer window.deinit();
    try testing.expectEqual(0, penOf(&window, 0).x);
    try testing.expectEqual(80 - 16, penOf(&window, 9).x);
}

/// Text on both sides of a block in one of class `outer`, each side the lines
/// of an anonymous block.
const Around = struct {
    pub const Props = struct {};

    pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
        const outer = ui.open(.{ .classes = comptime &.{.fromName("outer")}, .display = .block });
        defer ui.close(outer);
        for (0..2) |index| {
            const lines = ui.openParagraph(.{ .display = .block, .id = .index(index) }, .{ .is_anonymous = true });
            defer ui.closeParagraph(lines);
            ui.write("\u{5d0} a", .{});
        }
    }
};

test "the lines of an anonymous block take the unicode-bidi of the block container around it, and take it again when it changes" {
    var window: Window = try .init(testing.allocator, testing.io, Around, .{}, .{
        .sheet = ".outer { font-size: 16px; width: 80px; unicode-bidi: plaintext } @media (width < 400px) { .outer { unicode-bidi: normal } }",
        .size = .{ .w = 800, .h = 600 },
    });
    defer window.deinit();
    try window.frame();
    const paragraphs = &window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items;
    for (paragraphs.*) |*kept| try testing.expectEqual(1, kept.shaped.base_level);
    try window.resize(.{ .w = 300, .h = 600 }, 1);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    for (paragraphs.*) |*kept| try testing.expectEqual(0, kept.shaped.base_level);
}

test "the place between two inline boxes takes the white-space of the box around both, and breaks where either side allows it" {
    // The words are 32 wide.
    const words: []const Item = &.{ .{ .open = "b" }, .{ .text = "aaaa" }, .close, .{ .open = "c" }, .{ .text = "bbbb" }, .close };
    var kept = try open(words, ".p { width: 40px }");
    defer kept.deinit();
    try expectLines(&kept, &.{"aaaabbbb"});
    var broken = try open(words, ".p { width: 36px } .c { word-break: break-all }");
    defer broken.deinit();
    try expectLines(&broken, &.{ "aaaa", "bbbb" });
    // A space at the end of a box stays with the box.
    const spaced: []const Item = &.{ .{ .open = "b" }, .{ .text = "aaaa " }, .close, .{ .text = "bbbb" } };
    var nowrap = try open(spaced, ".p { width: 40px } .b { white-space: nowrap }");
    defer nowrap.deinit();
    try expectLines(&nowrap, &.{"aaaa bbbb"});
}

test "a collapsible space that went after another leaves its place to break, and one at the start of the paragraph none" {
    var window = try open(&.{ .{ .open = "b" }, .{ .text = "aaaa " }, .close, .{ .text = " bbbb" } }, ".p { width: 40px; white-space: normal } .b { white-space: nowrap }");
    defer window.deinit();
    try expectLines(&window, &.{ "aaaa ", "bbbb" });
    var start = try open(&.{ .{ .text = " " }, .{ .open = "b" }, .{ .text = " bbbb" }, .close }, ".p { width: 40px; white-space: normal }");
    defer start.deinit();
    try expectLines(&start, &.{"bbbb"});
}

test "a paragraph whose lines hold nothing has no height, and the margins around it collapse through it" {
    // The page is the block, the paragraph, its anchor, the inline box, and
    // the block after.
    const empty: []const Item = &.{ .{ .open = "b" }, .close };
    const sheet = ".p { margin: 20px 0; white-space: normal } .after { margin-top: 5px }";
    var window = try open(empty, sheet);
    defer window.deinit();
    const count: u32 = @intCast(window.core.views.items(.tape)[Core.root].nodes.len);
    try testing.expectEqual(0, rectOf(&window, 1).h);
    try testing.expectEqual(20, rectOf(&window, count - 1).y);
    try testing.expectEqual(20 + 10, rectOf(&window, 0).h);
    // An edge on its left keeps the line.
    var edged = try open(empty, sheet ++ ".b { padding-left: 1px }");
    defer edged.deinit();
    try testing.expectEqual(16, rectOf(&edged, 1).h);
}

test "an inline box on a line that holds nothing stands at the top of the line, with no height (css-inline-3 §2.3)" {
    var window = try open(&.{ .{ .open = "r" }, .{ .open = "o" }, .close, .close }, ".p { line-height: 40px; white-space: normal } .r { position: relative } .o { position: absolute; top: 0; width: 5px; height: 5px }");
    defer window.deinit();
    try testing.expectEqual(0, rectOf(&window, 1).h);
    const box = rectOf(&window, 3);
    try testing.expectEqual([2]f32{ 0, 0 }, .{ box.y, box.h });
    try testing.expectEqual(0, rectOf(&window, 4).y);
}

test "a paragraph holds its own float only where it starts a formatting context (CSS 2.2 §10.6.3, §10.6.7)" {
    const sheet = ".f { float: left; width: 30px; height: 40px }";
    inline for (.{ .{ "", 16 }, .{ ".p { white-space: normal }", 0 } }) |case| {
        var window = try open(&.{ .{ .open = "f" }, .close }, sheet ++ case[0] ++ ".p { overflow: hidden }");
        defer window.deinit();
        try testing.expectEqual(40, rectOf(&window, 1).h);
        // One that is lower than its float keeps the float from the root.
        var low = try open(&.{ .{ .open = "f" }, .close }, sheet ++ case[0] ++ ".p { overflow: hidden; height: 10px }");
        defer low.deinit();
        try testing.expectEqual(20, rectOf(&low, 0).h);
        // The root starts one too, and the float reaches past the block after.
        var plain = try open(&.{ .{ .open = "f" }, .close }, sheet ++ case[0]);
        defer plain.deinit();
        for (0..2) |_| {
            try testing.expectEqual(case[1], rectOf(&plain, 1).h);
            try testing.expectEqual(40, rectOf(&plain, 0).h);
            try plain.frame();
        }
    }
}

test "the lines of the block after a paragraph go around the float that hangs out of it (CSS 2.2 §9.5)" {
    const Following = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .display = .block });
            defer ui.close(root);
            {
                const first = ui.openParagraph(.{ .display = .block }, .{});
                defer ui.closeParagraph(first);
                ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 30 }, .height = .{ .fixed = 24 } }));
                ui.write("a", .{});
            }
            const second = ui.openParagraph(.{ .display = .block, .width = .{ .fixed = 80 } }, .{});
            defer ui.closeParagraph(second);
            ui.write("bbbb cccc", .{});
        }
    };
    var window: Window = try .init(testing.allocator, testing.io, Following, .{}, .{});
    defer window.deinit();
    try window.frame();
    const lines = &window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[1].lines;
    try testing.expectEqual(2, lines.lines.items.len);
    try testing.expectEqual(30, lines.positions.items[0].x);
    try testing.expectEqual(0, lines.positions.items[5].x);
}

test "an atomic inline out of flow takes no room on the line, and stands where the pen was (CSS 2.2 §9.7)" {
    var window = try open(&.{ .{ .text = "aa" }, .{ .atomic = "o" }, .{ .text = "bb" } }, ".o { position: absolute }");
    defer window.deinit();
    try testing.expectEqual(0, keptOf(&window).atomics.items.len);
    try testing.expectEqual(16, penOf(&window, 2).x);
    try testing.expectEqual(16, rectOf(&window, 4).x);
}

test "a box out of flow that stands by its right edge has its lines end there, where its exact width puts them (CSS 2.2 §10.3.7)" {
    const Held = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")}, .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write("a", .{});
            const o = ui.openParagraph(.{ .classes = comptime &.{.fromName("o")}, .display = .block }, .{});
            defer ui.closeParagraph(o);
            ui.write("bbb", .{});
        }
    };
    // The letters are 24.75 wide, and the box is drawn 25.
    const sheet = ".p { width: 100px } .o { position: absolute; font-size: 16.5px; direction: rtl";
    inline for (.{ .{ " } .p { direction: rtl }", 75, 0.25 }, .{ "; right: 700px }", 75, 0.25 }, .{ " }", 0, 0 } }) |case| {
        var window: Window = try .init(testing.allocator, testing.io, Held, .{}, .{ .sheet = sheet ++ case[0], .size = .{ .w = 800, .h = 600 } });
        defer window.deinit();
        try window.frame();
        const inner = window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[1];
        try testing.expectEqual(25, rectOf(&window, 3).w);
        try testing.expectEqual(case[1], rectOf(&window, 3).x);
        try testing.expectEqual(case[2], inner.corner.offset().x + inner.lines.positions.items[0].x);
    }
}

test "a box out of flow after a forced break that nothing follows stands at the start of the next line" {
    var window = try open(&.{ .{ .text = "aa\n" }, .{ .open = "o" }, .close }, ".p { white-space: pre-line } .o { position: absolute; width: 5px; height: 5px }");
    defer window.deinit();
    try testing.expectEqual(16, rectOf(&window, 1).h);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 16, .w = 5, .h = 5 }, rectOf(&window, 4));
}

test "the text of an element of `display: contents` is a run of the box around it (css-display-3 §2.5)" {
    var window = try open(&.{ .{ .text = "aa" }, .{ .open = "c" }, .{ .text = "bb" }, .close, .{ .text = "cc" } }, ".c { display: contents; padding: 0 20px }");
    defer window.deinit();
    try testing.expectEqual(1, keptOf(&window).shaped.boxes.items.len);
    try testing.expectEqual(32, penOf(&window, 4).x);
}

test "an empty inline box at the end of a paragraph has a fragment on its last line, and one a clamp cut away has none" {
    const items: []const Item = &.{ .{ .text = "aaaa bbbb" }, .{ .open = "b" }, .close };
    var window = try open(items, ".p { width: 40px } .b { padding-left: 6px }");
    defer window.deinit();
    try testing.expectEqual(1, keptOf(&window).lines.fragments.items.len);
    try testing.expectEqual(geometry.Rect{ .x = 32, .y = 16, .w = 6, .h = 16 }, keptOf(&window).lines.fragments.items[0].rect);
    var clamped = try open(items, ".p { width: 40px; line-clamp: 1 } .b { padding-left: 6px }");
    defer clamped.deinit();
    try testing.expectEqual(0, keptOf(&clamped).lines.fragments.items.len);
}

test "the end edge of an inline box stays on its line where an empty box ends it" {
    var window = try open(&.{ .{ .open = "b" }, .{ .text = "aa" }, .{ .open = "c" }, .close, .close, .{ .text = "\nbb" } }, ".p { white-space: pre } .b { padding-right: 6px }");
    defer window.deinit();
    try testing.expectEqual(0, penOf(&window, 3).x);
}

test "the edges of nested inline boxes stand around their own content on a line read right to left" {
    // The Hebrew box stands left of the letter it comes after, with its own
    // padding on its left and on its right.
    var window = try open(&.{ .{ .open = "b" }, .{ .text = "\u{5d0}" }, .{ .open = "c" }, .{ .text = "\u{5d1}" }, .close, .close }, ".p { direction: rtl; width: 100px } .b { padding: 0 3px } .c { padding: 0 5px }");
    defer window.deinit();
    const fragments = keptOf(&window).lines.fragments.items;
    try testing.expectEqual(2, fragments.len);
    try testing.expectEqual(2 * 8 + 2 * 3 + 2 * 5, fragments[0].rect.w);
    try testing.expectEqual(100 - 32, fragments[0].rect.x);
    try testing.expectEqual(8 + 2 * 5, fragments[1].rect.w);
    try testing.expectEqual(100 - 32 + 3, fragments[1].rect.x);
}

test "balanced lines are no narrower than the widest word where a break inside one is the last resort" {
    var window = try open(&.{.{ .text = "aa bbbbbbbbbb" }}, ".p { width: 88px; text-wrap: balance; overflow-wrap: anywhere }");
    defer window.deinit();
    try expectLines(&window, &.{ "aa ", "bbbbbbbbbb" });
}

test "lines beside a float are balanced as the paragraph narrows with the room beside it (css-text-4 §5.4)" {
    const words = "abc de fg hij klm nop qrst uvw xyz!";
    const sheet = ".p { white-space: normal; width: 188px; text-wrap: balance } .f { float: left; width: 56px; height: 32px }";
    const rest = [_][]const u8{ "hij klm ", "nop qrst uvw xyz!" };
    // A float of the paragraph itself, at its start and among its words.
    inline for (.{ .{ "", words, "\u{fffc}abc de fg " }, .{ "abc de ", words["abc de ".len..], "abc de \u{fffc}fg " } }) |parts| {
        var window = try open(&.{ .{ .text = parts[0] }, .{ .open = "f" }, .close, .{ .text = parts[1] } }, sheet);
        defer window.deinit();
        try expectLines(&window, &([_][]const u8{parts[2]} ++ rest));
    }
    const Beside = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .display = .block });
            defer ui.close(root);
            ui.close(ui.open(.{ .classes = comptime &.{.fromName("f")} }));
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")}, .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write(words, .{});
        }
    };
    var window: Window = try .init(testing.allocator, testing.io, Beside, .{}, .{ .sheet = ".p { font-size: 16px }" ++ sheet });
    defer window.deinit();
    try window.frame();
    try expectLines(&window, &([_][]const u8{"abc de fg "} ++ rest));
    try testing.expectEqual(56, penOf(&window, 0).x);
}

test "balanced lines beside floats on both sides leave the rooms that deviate least (css-text-4 §text-wrap-style)" {
    // The rooms are 156, 100 and 156 wide. Lines that all leave as much of
    // theirs hold "abcde fghi jklm", "nop qrst" and "uvw xyz!", and leave 36, 36
    // and 92.
    var window = try open(&.{ .{ .open = "f" }, .close, .{ .text = "abcde fghi jklm nop" }, .{ .open = "g" }, .close, .{ .text = " qrst uvw xyz!" } }, ".p { white-space: normal; width: 212px; text-wrap: balance } .f, .g { float: left; width: 56px; height: 32px } .g { float: right }");
    defer window.deinit();
    try expectLines(&window, &.{ "\u{fffc}abcde fghi ", "jklm nop\u{fffc} ", "qrst uvw xyz!" });
}

test "a word that fits beside a float stays whole in balanced lines, though a break inside it is allowed" {
    var window = try open(&.{ .{ .open = "f" }, .close, .{ .text = "bbbbbbbbbb aa" } }, ".p { white-space: normal; width: 104px; text-wrap: balance; overflow-wrap: anywhere } .f { float: left; width: 24px; height: 16px }");
    defer window.deinit();
    try expectLines(&window, &.{ "\u{fffc}bbbbbbbbbb ", "aa" });
}

test "a line breaks after a space that a joiner follows" {
    var window = try open(&.{.{ .text = "aaaa \u{200d}bbbb" }}, ".p { width: 40px }");
    defer window.deinit();
    try testing.expectEqual(2, keptOf(&window).lines.lines.items.len);
}

test "an inline box that reads right to left starts at its right edge in a paragraph that reads left to right (CSS 2.2 §8.6)" {
    const box: []const Item = &.{ .{ .open = "b" }, .{ .text = "aa\nbb" }, .close };
    const within: []const Item = &.{ .{ .open = "a" }, .{ .open = "b" }, .{ .text = "aa\nbb" }, .close, .close };
    const sheet = ".p { white-space: pre-line } .b { direction: rtl; margin: 0 40px 0 20px; padding: 0 8px 0 4px }";
    var window = try open(box, sheet);
    defer window.deinit();
    const fragments = keptOf(&window).lines.fragments.items;
    try testing.expectEqual(2, fragments.len);
    try testing.expectEqual([2]f32{ 0, 24 }, .{ fragments[0].rect.x, fragments[0].rect.w });
    try testing.expectEqual([2]f32{ 20, 20 }, .{ fragments[1].rect.x, fragments[1].rect.w });
    try testing.expectEqual(24, penOf(&window, 3).x);
    // A box takes its own direction, and not that of the box its text is in.
    var nested = try open(within, sheet ++ ".a { padding-left: 10px }");
    defer nested.deinit();
    try testing.expectEqual(10, penOf(&nested, 0).x);
    try testing.expectEqual(24, penOf(&nested, 3).x);
}

test "what text-overflow hides at the end of a line leaves the line as high as it was (css-overflow-4 §4.1)" {
    const words: []const Item = &.{ .{ .text = "aaaaaa" }, .{ .open = "b" }, .{ .text = "bbbb" }, .close };
    var window = try open(words, ".p { width: 40px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis } .b { font-size: 32px; background-color: #ff0000 }");
    defer window.deinit();
    const lines = &keptOf(&window).lines;
    try testing.expectEqual(32, lines.lines.items[0].height);
    try testing.expectEqual(32, rectOf(&window, 1).h);
    // The box stays where it was, though all of its text is hidden.
    try testing.expectEqual(1, lines.fragments.items.len);
    try testing.expectEqual(48, lines.fragments.items[0].rect.x);
    try testing.expectEqual(64, lines.fragments.items[0].rect.w);
}

test "white-space-trim takes the collapsible white space around a box, across the edges of other boxes and up to an atomic inline (css-text-4 §4.2)" {
    const sheet = ".p { white-space: normal } .b { white-space-trim: discard-before } .a { white-space-trim: discard-after }";
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .open = "b" }, .{ .text = " b" }, .close, .{ .text = " c" } }, sheet, "a b c");
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .open = "i" }, .close, .{ .text = " " }, .{ .open = "b" }, .{ .text = "b" }, .close }, sheet, "ab");
    try expectTrimmed(&.{ .{ .open = "a" }, .{ .text = "a " }, .close, .{ .text = " " }, .{ .open = "i" }, .{ .text = " b" }, .close }, sheet, "a b");
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .atomic = "i" }, .{ .open = "b" }, .{ .text = "b" }, .close }, sheet, "a \u{fffc}b");
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .atomic = "b" }, .{ .text = " b" } }, sheet, "a\u{fffc} b");
    // White space that is kept is not collapsible, and the text around the
    // box says so, not the box.
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .open = "b" }, .{ .text = "b" }, .close }, ".p { white-space: pre } .b { white-space-trim: discard-before }", "a b");
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .open = "b" }, .{ .text = "b" }, .close }, ".b { white-space: pre; white-space-trim: discard-before } .p { white-space: normal }", "ab");
}

test "white-space-trim: discard-inner takes the white space at the ends of an inline box, kept or not" {
    const sheet = ".p { white-space: pre } .i { white-space-trim: discard-inner }";
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .open = "i" }, .{ .text = " \n b c\t" }, .close, .{ .text = " d" } }, sheet, "a b c d");
    try expectTrimmed(&.{ .{ .text = "a " }, .{ .open = "i" }, .{ .text = " " }, .close, .{ .text = "b" } }, sheet, "a b");
    try expectTrimmed(&.{ .{ .open = "i" }, .{ .open = "i" }, .{ .text = " " }, .close, .{ .text = " a " }, .close }, sheet, "a");
}

test "white-space-trim: discard-inner on a block takes its first and last segment breaks and the white space outside them" {
    const sheet = ".p { white-space: pre; white-space-trim: discard-inner }";
    try expectTrimmed(&.{.{ .text = "\n \n  a\n\n b \n \n" }}, sheet, "  a\n\n b ");
    try expectTrimmed(&.{.{ .text = "  a  " }}, sheet, "  a  ");
    try expectTrimmed(&.{ .{ .open = "i" }, .{ .text = " \n" }, .close, .{ .text = " a" }, .{ .open = "i" }, .{ .text = " " }, .close, .{ .text = "\n" } }, sheet, " a ");
    // `white-space` resets it, and takes its keywords.
    try expectTrimmed(&.{.{ .text = "\na\n" }}, ".p { white-space-trim: discard-inner; white-space: pre }", "\na\n");
    try expectTrimmed(&.{.{ .text = "\na\n" }}, ".p { white-space: preserve nowrap discard-inner }", "a");
}

fn expectTrimmed(comptime items: []const Item, comptime sheet: []const u8, shown: []const u8) !void {
    var window = try open(items, sheet);
    defer window.deinit();
    try testing.expectEqualStrings(shown, keptOf(&window).shaped.text.items);
}

test "a line may break before and after an atomic inline beside any character but a glue or a joiner (css-text-3 §5.1)" {
    // An atomic inline is 3 bytes of the text, U+FFFC.
    const box = "\u{fffc}";
    var before = try open(&.{ .{ .text = "a (" }, .{ .atomic = "o" } }, ".p { width: 26px; white-space: normal }");
    defer before.deinit();
    try expectLines(&before, &.{ "a (", box });
    var after = try open(&.{ .{ .atomic = "o" }, .{ .text = ":bb" } }, ".p { width: 30px; white-space: normal }");
    defer after.deinit();
    try expectLines(&after, &.{ box, ":bb" });
    var joined = try open(&.{ .{ .atomic = "o" }, .{ .text = "\u{2060}bb" } }, ".p { width: 20px; white-space: normal }");
    defer joined.deinit();
    try expectLines(&joined, &.{box ++ "\u{2060}bb"});
}

test "the lines of a block are cut at its exact width, and align within it" {
    const words: []const Item = &.{.{ .text = "aaa bb" }};
    // The words are 48 wide, and the box from 0 to 47.6 is drawn to 48.
    var narrow = try open(words, ".outer { width: 47.6px } .p { white-space: normal }");
    defer narrow.deinit();
    try expectLines(&narrow, &.{ "aaa ", "bb" });
    // They are 48.3 wide in a box of 48.4 that is drawn to 48.
    var wide = try open(words, ".outer { width: 48.4px } .p { white-space: normal; letter-spacing: 0.05px }");
    defer wide.deinit();
    try expectLines(&wide, &.{"aaa bb"});
    inline for (.{ "", "; white-space: normal" }) |rest| {
        var right = try open(words, ".outer { width: 100.4px } .p { text-align: right" ++ rest ++ " }");
        defer right.deinit();
        try testing.expectApproxEqAbs(100.4 - 48, penOf(&right, 0).x, 0.001);
    }
}

test "the lines of an item that a flex container stretches are cut at the exact width of the container (css-flexbox-1 §9.4)" {
    const Stretched = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .display = .block, .width = .fill });
            defer ui.close(root);
            const column = ui.open(.{ .classes = comptime &.{.fromName("column")} });
            defer ui.close(column);
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")}, .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write("aaa bb", .{});
        }
    };
    var window: Window = try .init(testing.allocator, testing.io, Stretched, .{}, .{ .sheet = ".column { display: flex; flex-direction: column; width: 47.6px; font-size: 16px } .p { white-space: normal }" });
    defer window.deinit();
    try window.frame();
    try expectLines(&window, &.{ "aaa ", "bb" });
}

test "a view as wide as its lines holds them whole, whether or not it has a grid" {
    const Label = struct {
        pub const Props = struct { has_grid: bool };

        const template: @import("../layout/grid.zig").Template = .{ .columns = &.{.{ .track = .auto }} };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill, .grid = if (props.has_grid) &template else null });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")}, .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write("aaa bb", .{});
        }
    };
    const Row = struct {
        pub const Props = struct { has_grid: bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const row = ui.open(.{ .direction = .row });
            defer ui.close(row);
            _ = ui.mount(Label, .{ .has_grid = props.has_grid }, .{ .id = .named("label") });
        }
    };
    inline for (.{ false, true }) |has_grid| {
        // The words are 48.3 wide, which the slot of the view is drawn 48 or
        // 49 wide for.
        var window: Window = try .init(testing.allocator, testing.io, Row, .{ .has_grid = has_grid }, .{ .sheet = ".p { font-size: 16px; white-space: normal; letter-spacing: 0.05px }" });
        defer window.deinit();
        try window.frame();
        const kept = &window.core.views.items(.tape)[Core.root + 1].paragraphScratch().?.kept.items[0];
        try testing.expectEqual(1, kept.lines.lines.items.len);
    }
}

test "a plain text is cut at the exact width of its block, and not at its whole pixels" {
    const Plain = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = comptime &.{.fromName("outer")}, .display = .block });
            defer ui.close(outer);
            // A line that fits whole within a pixel is cut nowhere.
            ui.write("aaa bb aaa bb", .{});
        }
    };
    const sheet = ".outer { font-size: 16px; white-space: normal; letter-spacing: 0.05px; width: ";
    inline for (.{ .{ "48.4px }", 2 }, .{ "48.2px }", 4 } }) |case| {
        var window: Window = try .init(testing.allocator, testing.io, Plain, .{}, .{ .sheet = sheet ++ case[0] });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(case[1] * 16, rectOf(&window, 0).h);
    }
}

test "a line that leaves less than a pixel stays at the start" {
    inline for (.{ "center", "right" }) |side| {
        var window = try open(&.{.{ .text = "aaa" }}, ".p { width: 24.6px; white-space: normal; text-align: " ++ side ++ " }");
        defer window.deinit();
        try testing.expectEqual(0, penOf(&window, 0).x);
    }
}

test "match-parent takes the side the parent aligns to, by the direction of the parent (css-text-3 §6.1)" {
    const words: []const Item = &.{.{ .text = "ab" }};
    const p = " .p { width: 80px; direction: ltr; text-align: match-parent }";
    inline for (.{
        .{ ".outer { direction: rtl }", 64 },
        .{ ".outer { direction: rtl; text-align: end }", 0 },
        .{ ".outer { text-align: center }", 32 },
        // The last line alone takes the parent's own last line.
        .{ ".outer { direction: rtl; text-align: justify }", 64 },
        .{ ".outer { direction: rtl; text-align: justify; text-align-last: end }", 0 },
        .{ ".outer { text-align: justify; text-align-last: center }", 32 },
    }) |case| {
        var window = try open(words, case[0] ++ p);
        defer window.deinit();
        try testing.expectEqual(case[1], penOf(&window, 0).x);
    }
}

test "text-align sets the last line too, and text-align-all leaves it (css-text-3 §6.1, §6.2)" {
    inline for (.{
        .{ "text-align: justify-all", 32 },
        .{ "text-align: justify", 16 },
        .{ "text-align-last: justify; text-align: justify", 16 },
        .{ "text-align-last: justify; text-align-all: justify", 32 },
        .{ "text-align: justify; text-align-last: justify", 32 },
    }) |case| {
        var window = try open(&.{.{ .text = "a b" }}, ".p { width: 40px; white-space: normal; " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[1], penOf(&window, 2).x);
    }
}

test "justify adds room beside each ideograph, and none between two letters (css-text-3 §7.4)" {
    var window = try open(&.{ .{ .text = "国国" }, .{ .open = "b" }, .{ .text = "国a" }, .close, .{ .text = "b国国国" } }, ".p { width: 61px; white-space: normal; text-align: justify }");
    defer window.deinit();
    try expectLines(&window, &.{ "国国国ab国国", "国" });
    // The 5 that the line leaves go to its five places, one to each.
    for ([_]u32{ 0, 3, 6, 9, 10, 11, 14 }, [_]f32{ 0, 9, 18, 27, 35, 44, 53 }) |offset, x| {
        try testing.expectEqual(x, penOf(&window, offset).x);
    }
    const fragment = keptOf(&window).lines.fragments.items[0].rect;
    try testing.expectEqual(18, fragment.x);
    try testing.expectEqual(17, fragment.w);
    // A control among them, 8 wide on this backend, takes no room of its own.
    var isolated = try open(&.{.{ .text = "国\u{2066}国国国\u{2069}" }}, ".p { width: 34px; white-space: normal; text-align: justify }");
    defer isolated.deinit();
    for ([_]u32{ 0, 6, 9 }, [_]f32{ 0, 17, 26 }) |offset, x| try testing.expectEqual(x, penOf(&isolated, offset).x);
}

test "justify moves each part of a box that bidi reordering cut" {
    var window = try open(&.{ .{ .open = "b" }, .{ .text = "a\u{5d0}" }, .close, .{ .text = "\u{5d1}b" } }, ".p { width: 56px; text-align: justify; text-align-last: justify; text-justify: inter-character }");
    defer window.deinit();
    // The line is 32 wide, so 8 go to each of its three places.
    for (keptOf(&window).lines.fragments.items, [_][2]f32{ .{ 0, 8 }, .{ 32, 8 } }) |fragment, across| {
        try testing.expectEqual(across, .{ fragment.rect.x, fragment.rect.w });
    }
}

test "each run spreads by its own text-justify" {
    const words: []const Item = &.{ .{ .text = "a b " }, .{ .open = "b" }, .{ .text = "c d" }, .close, .{ .text = " eeee" } };
    const p = ".p { width: 64px; white-space: normal; text-align: justify }";
    // The line is 56 wide, so 8 are left for the places after its spaces.
    var window = try open(words, p ++ ".b { text-justify: none }");
    defer window.deinit();
    try testing.expectEqual(32 + 8, penOf(&window, 4).x);
    try testing.expectEqual(48 + 8, penOf(&window, 6).x);
}

test "inter-character opens no gap between two letters of a cursive script (css-text-3 §6.4.4) and between two atomic inlines (§7.2)" {
    const p = ".p { width: 56px; text-align-last: justify; text-justify: inter-character }";
    // The line is 32 wide, and its two other places take 12 each.
    var letters = try open(&.{.{ .text = "\u{645}\u{631}ab" }}, p);
    defer letters.deinit();
    for ([_]u32{ 0, 2, 4, 5 }, [_]f32{ 8, 0, 28, 48 }) |offset, x| try testing.expectEqual(x, penOf(&letters, offset).x);
    // This one is 36 wide, which leaves 10 to each.
    var blocks = try open(&.{ .{ .text = "a" }, .{ .atomic = "i" }, .{ .atomic = "i" }, .{ .text = "b" } }, p);
    defer blocks.deinit();
    for ([_]u32{ 0, 1, 4, 7 }, [_]f32{ 0, 18, 28, 48 }) |offset, x| try testing.expectEqual(x, penOf(&blocks, offset).x);
}

test "the innermost box around two letters says whether justify parts them (css-text-3 §6.4.1)" {
    var window = try open(&.{ .{ .open = "b" }, .{ .text = "ab" }, .close, .{ .text = "cd" } }, ".p { width: 48px; text-align-last: justify; text-justify: inter-character } .b { text-justify: none }");
    defer window.deinit();
    // The line is 32 wide, and its other two places take 8 each.
    for ([_]f32{ 0, 8, 24, 40 }, 0..) |x, offset| try testing.expectEqual(x, penOf(&window, @intCast(offset)).x);
}

test "justify adds room after a word separator of any script (css-text-3 §7.1)" {
    var window = try open(&.{.{ .text = "a\u{1361}b cccc" }}, ".p { width: 40px; white-space: normal; text-align: justify }");
    defer window.deinit();
    try testing.expectEqual(40 - 8, penOf(&window, 4).x);
}

test "a vertical tab and a form feed end a line and show a glyph (css-text-3 §4)" {
    inline for (.{ "a\x0bb", "a\x0cb" }) |words| {
        var window = try open(&.{ .{ .open = "b" }, .{ .text = words }, .close }, ".p { white-space: normal }");
        defer window.deinit();
        try expectLines(&window, &.{ words[0..2], "b" });
        try testing.expectEqual(3, keptOf(&window).shaped.glyphs.items.len);
    }
}

/// A list item that holds one text, and whose display is the sheet's.
fn ListItem(comptime words: []const u8) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = comptime &.{.fromName("outer")}, .display = .block });
            defer ui.close(outer);
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("item")} }, .{});
            defer ui.closeParagraph(p);
            ui.write(words, .{});
        }
    };
}

test "an outside marker hangs before the border box, wherever padding, text-align and text-indent put the text (css-lists-3 §3.4)" {
    // The marker follows the anchor of the paragraph, and its text is 24 wide.
    const marker = 3;
    const sheet = ".outer { width: 200px } .item { display: list-item; list-style-type: decimal; font-size: 16px; ";
    inline for (.{
        "text-align: right }",
        "text-indent: 30px }",
        "text-align: justify; width: 26px; white-space: pre-wrap }",
        "padding: 0 10px; border-left: 2px solid }",
    }) |rest| {
        var window: Window = try .init(testing.allocator, testing.io, ListItem("国国国国"), .{}, .{ .sheet = sheet ++ rest });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(.marker, Tape.generatedOf(window.core.views.items(.tape)[Core.root].nodes.slice(), marker));
        try testing.expectEqual(-24, rectOf(&window, marker).x);
        try testing.expectEqual(24, rectOf(&window, marker).w);
    }
    var reversed: Window = try .init(testing.allocator, testing.io, ListItem("ab"), .{}, .{ .sheet = sheet ++ "direction: rtl; text-align: left; padding-right: 10px }" });
    defer reversed.deinit();
    try reversed.frame();
    try testing.expectEqual(200, rectOf(&reversed, marker).x);

    // An item that holds a block is no paragraph, and its marker is its first
    // child.
    const Holder = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = comptime &.{.fromName("outer")}, .display = .block });
            defer ui.close(outer);
            const item = ui.open(.{ .classes = comptime &.{.fromName("item")} });
            defer ui.close(item);
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 } }));
        }
    };
    inline for (.{ .{ "}", -24 }, .{ "padding: 0 10px }", -24 }, .{ "direction: rtl }", 200 }, .{ "direction: rtl; padding: 0 10px }", 200 } }) |case| {
        var held: Window = try .init(testing.allocator, testing.io, Holder, .{}, .{ .sheet = sheet ++ case[0] });
        defer held.deinit();
        try held.frame();
        try testing.expectEqual(case[1], rectOf(&held, 2).x);
    }
}

test "the space at the start of a list item goes, since an outside marker before it is out of the line (css-text-3 §4.1.1)" {
    const sheet = ".outer { width: 200px } .item { display: list-item; list-style-type: decimal; font-size: 16px; white-space: normal }";
    // The text's node, whose glyphs are 8 wide.
    const run = 5;
    inline for (.{ "ab", " ab", "\n  ab" }) |words| {
        var window: Window = try .init(testing.allocator, testing.io, ListItem(words), .{}, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(16, rectOf(&window, run).w);
    }
}

test "an outside marker draws its text on the baseline of its item's, whatever part of a pixel each line starts at (css-lists-3 §3.4)" {
    const BlockItem = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const item = ui.open(.{ .classes = comptime &.{.fromName("item")} });
            defer ui.close(item);
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")}, .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write("a", .{});
        }
    };
    // Half a pixel is above the marker's text, whose baseline goes to 13
    // pixels from its top, and none above the item's, whose baseline is at 12.
    var window: Window = try .init(testing.allocator, testing.io, BlockItem, .{}, .{ .sheet = ".item { display: list-item; list-style-type: decimal; font-size: 16px; line-height: 17px } .p { line-height: 16px }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(-1, rectOf(&window, 1).y);
}

test "an outside marker stays before the border box when the padding alone changes" {
    var window: Window = try .init(testing.allocator, testing.io, ListItem("ab"), .{}, .{ .sheet = ".outer { width: 200px } .item { display: list-item; list-style-type: decimal; font-size: 16px; width: 50px; box-sizing: content-box; padding-left: 10px } .item:hover { padding-left: 30px }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(-24, rectOf(&window, 3).x);
    try testing.expectEqual(10, rectOf(&window, 5).x);
    try window.dispatch(.{ .pointer_move = .{ .x = 12, .y = 4 } });
    try window.frame();
    try testing.expectEqual(-24, rectOf(&window, 3).x);
    try testing.expectEqual(30, rectOf(&window, 5).x);
}

test "a bullet stands as far from the right edge of an item that reads right to left as from the left edge of another" {
    const sheet = ".outer { margin-left: 40px; width: 100px } .item { display: list-item; list-style-type: square; font-size: 16px; padding: 0 10px }";
    // The ascent is 12, so that the side of the square is 4.5 and the
    // square hangs 15 before the item.
    inline for (.{
        .{ "", 25 },
        .{ " .item { direction: rtl }", 140 + 15 - 4 },
        .{ " .item { list-style-position: inside }", 50 },
        .{ " .item { list-style-position: inside; direction: rtl }", 130 - 4 },
    }) |case| {
        var window: Window = try .init(testing.allocator, testing.io, ListItem("ab"), .{}, .{ .sheet = sheet ++ case[0] });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        for (records) |record| {
            if (record.kind != .quad or record.rect.w != 4.5) continue;
            try testing.expectEqual(case[1], record.rect.x);
            break;
        } else return error.TestExpectedBullet;
    }
}

test "an outside marker makes its item no taller, whatever part of a pixel the line height has" {
    // A marker aligned from a whole line height would make it 20.6.
    inline for (.{ "decimal", "disc" }) |kind| {
        var window: Window = try .init(testing.allocator, testing.io, ListItem("ab"), .{}, .{ .sheet = ".item { display: list-item; font-size: 16px; line-height: 20.4px; list-style-type: " ++ kind ++ " }" });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(20, rectOf(&window, 1).h);
    }
}

test "a bullet stands where its line does before the line rounds to a device pixel, as WebKit places it" {
    // Half of the leading is 1.5, and the square is 6 below that.
    const sheet = ".item { display: list-item; list-style-type: square; font-size: 16px; line-height: 19px; margin-left: 40.5px";
    inline for (.{
        .{ " }", 25.5, 7.5 },
        .{ "; list-style-position: inside }", 40.5, 7.5 },
        .{ "; width: 50px; direction: rtl }", 101.5, 7.5 },
        .{ "; line-height: 20.4px }", 25.5, 8.2 },
        .{ "; font-size: 16.3px }", 25.5, 7.5 },
    }) |case| {
        var window: Window = try .init(testing.allocator, testing.io, ListItem("ab"), .{}, .{ .sheet = sheet ++ case[0] });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        for (records) |record| {
            if (record.kind != .quad or record.rect.w != 4.5) continue;
            try testing.expectApproxEqAbs(case[1], record.rect.x, 0.01);
            try testing.expectApproxEqAbs(case[2], record.rect.y, 0.01);
            break;
        } else return error.TestExpectedBullet;
    }
}

test "a bullet stands before the start of a vertical line, and a triangle points along it or to the block's end (css-counter-styles-3 6.1)" {
    // The item is 16 square at (40, 40). Its square hangs 15 before it, and the
    // box of a triangle reaches past its point as far again.
    inline for (.{
        .{ "square", "horizontal-tb", Rect{ .x = 25, .y = 46, .w = 4.5, .h = 4.5 }, null },
        .{ "square", "vertical-rl", Rect{ .x = 45.5, .y = 25, .w = 4.5, .h = 4.5 }, null },
        .{ "square", "vertical-lr", Rect{ .x = 45.5, .y = 25, .w = 4.5, .h = 4.5 }, null },
        .{ "square", "sideways-lr", Rect{ .x = 46, .y = 66.5, .w = 4.5, .h = 4.5 }, null },
        .{ "disclosure-closed", "horizontal-tb", Rect{ .x = 23.05, .y = 41.72, .w = 24.42, .h = 12.25 }, "left" },
        .{ "disclosure-closed", "vertical-rl", Rect{ .x = 42.03, .y = 23.05, .w = 12.25, .h = 24.42 }, "top" },
        .{ "disclosure-closed", "vertical-lr", Rect{ .x = 42.03, .y = 23.05, .w = 12.25, .h = 24.42 }, "top" },
        .{ "disclosure-closed", "sideways-lr", Rect{ .x = 41.72, .y = 48.53, .w = 12.25, .h = 24.42 }, "bottom" },
        .{ "disclosure-open", "horizontal-tb", Rect{ .x = 23.23, .y = 42.85, .w = 9.36, .h = 18.72 }, "top" },
        .{ "disclosure-open", "vertical-rl", Rect{ .x = 34.43, .y = 23.23, .w = 18.72, .h = 9.36 }, "right" },
        .{ "disclosure-open", "vertical-lr", Rect{ .x = 43.79, .y = 23.23, .w = 18.72, .h = 9.36 }, "left" },
        .{ "disclosure-open", "sideways-lr", Rect{ .x = 42.85, .y = 63.41, .w = 18.72, .h = 9.36 }, "left" },
    }) |case| {
        errdefer std.log.err("{s} {s}", .{ case[0], case[1] });
        var window: Window = try .init(testing.allocator, testing.io, ListItem("ab"), .{}, .{ .sheet = ".outer { margin: 40px; width: 100px; height: 100px } .item { display: list-item; list-style-type: " ++ case[0] ++ "; writing-mode: " ++ case[1] ++ "; font-size: 16px }" });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        for (records) |record| {
            if (record.kind != .quad or record.rect.w == 0) continue;
            inline for (.{ "x", "y", "w", "h" }) |field| try testing.expectApproxEqAbs(@field(case[2], field), @field(record.rect, field), 0.01);
            // The flat side of a triangle is the one border that shows.
            const flat: ?[]const u8 = case[3];
            const styles = record.stylesOf();
            inline for (.{ "top", "right", "bottom", "left" }) |side| {
                try testing.expectEqual(flat == null or std.mem.eql(u8, flat.?, side), !@field(styles, side).isNone());
            }
            break;
        } else return error.TestExpectedBullet;
    }
}

test "an inline box and an inline block that no paragraph holds stack their blocks as wide as the block around them (CSS 2.2 §9.2.1.1)" {
    const Split = struct {
        pub const Props = struct { display: style.Display };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .display = .block, .width = .{ .fixed = 100 } });
            defer ui.close(root);
            {
                const outer = ui.open(.{ .display = props.display });
                defer ui.close(outer);
                for (0..2) |_| ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 5 } }));
            }
            const p = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write("a", .{});
        }
    };
    for ([_]style.Display{ .@"inline", .inline_block }) |display| {
        var window: Window = try .init(testing.allocator, testing.io, Split, .{ .display = display }, .{});
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(geometry.Rect{ .x = 0, .y = 5, .w = 100, .h = 5 }, rectOf(&window, 3));
    }
}

test "an inline box whose display is none leaves its text out of the lines (css-display-3 §2.5)" {
    const items: []const Item = &.{ .{ .text = "a" }, .{ .open = "b" }, .{ .text = "bb" }, .{ .open = "c" }, .{ .text = "b" }, .close, .close, .{ .text = "c" } };
    inline for (.{ "", ".p { white-space-trim: discard-inner }" }) |rest| {
        var window = try open(items, ".b { display: none }" ++ rest);
        defer window.deinit();
        try expectLines(&window, &.{"ac"});
        try testing.expectEqual(8, penOf(&window, 1).x);
    }
}

test "a float after a forced break stands on the line that the break starts (CSS 2.2 §9.5.1)" {
    var window = try open(&.{ .{ .text = "a\n" }, .{ .open = "f" }, .close, .{ .text = "b" } }, ".p { white-space: pre } .f { float: left; width: 8px; height: 4px }");
    defer window.deinit();
    try expectLines(&window, &.{ "a", "\u{fffc}b" });
    try testing.expectEqual(16, rectOf(&window, 4).y);
}

test "a line that holds a float alone after a forced break has no height (CSS 2.2 §9.4.2)" {
    const items: []const Item = &.{ .{ .text = "a\n" }, .{ .open = "f" }, .close };
    const sheet = ".p { white-space: pre } .f { float: left; width: 8px; height: 4px }";
    var window = try open(items, sheet);
    defer window.deinit();
    try testing.expectEqual(16, rectOf(&window, 4).y);
    try testing.expectEqual(16, rectOf(&window, 1).h);
    try testing.expectEqual(26, rectOf(&window, 0).h);
    // A paragraph that starts a context of its own holds the float.
    var held = try open(items, sheet ++ ".p { overflow: hidden }");
    defer held.deinit();
    try testing.expectEqual(20, rectOf(&held, 1).h);
    // A forced break in an inline box of its own, as `<br>` is, makes a line.
    const broken: []const Item = &.{ .{ .text = "a\n" }, .{ .open = "f" }, .close, .{ .text = "b\n" }, .{ .open = "b" }, .{ .text = "\n" }, .close };
    var three = try open(broken, sheet);
    defer three.deinit();
    try testing.expectEqual(48, rectOf(&three, 1).h);
}

test "an inline box makes a line that holds a float alone a line box only where its edges take room (CSS 2.2 §9.4.2)" {
    inline for (.{ "", ".e { padding-right: 1px }" }, .{ 20, 32 }) |edge, height| {
        var window = try open(&.{ .{ .text = "a" }, .{ .open = "e" }, .{ .text = "\n" }, .{ .open = "f" }, .close, .close }, ".p { white-space: pre } .f { float: left; width: 8px; height: 4px }" ++ edge);
        defer window.deinit();
        try testing.expectEqual(height, rectOf(&window, 1).h);
    }
}

test "an inline block stands on its last line box, which a line of floats alone is not (CSS 2.2 §9.4.2, §10.8.1)" {
    const Floated = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")}, .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write("a", .{});
            const block = ui.openParagraph(.{ .display = .inline_block, .width = .{ .fixed = 40 } }, .{});
            defer ui.closeParagraph(block);
            ui.write("b\n", .{});
            ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } }));
        }
    };
    var window: Window = try .init(testing.allocator, testing.io, Floated, .{}, .{ .sheet = ".p { font-size: 16px; white-space: pre }" });
    defer window.deinit();
    try window.frame();
    // The box holds the line of "b" and the float below it, and "a" stands
    // on the baseline of "b".
    const kept = window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items;
    const outer = kept[0].lines.lines.items[0];
    try testing.expectEqual(26, outer.height);
    const inner = kept[1].lines.lines.items;
    try testing.expectEqual(2, inner.len);
    try testing.expectEqual(inner[0].top + inner[0].baseline, outer.top + outer.baseline);
}

test "the lines after a paragraph that loses its float take the room it had" {
    const Toggled = struct {
        pub const Props = struct { has_float: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
            defer ui.close(root);
            // A float that is a child of the block has the walk of its
            // formatting context ask each paragraph for its floats.
            ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } }));
            {
                const p = ui.openParagraph(.{ .display = .block }, .{});
                defer ui.closeParagraph(p);
                if (props.has_float.*) ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 30 }, .height = .{ .fixed = 40 } }));
                ui.write("a", .{});
            }
            const p = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(p);
            ui.write("b", .{});
        }
    };
    var has_float = true;
    var window: Window = try .init(testing.allocator, testing.io, Toggled, .{ .has_float = &has_float }, .{});
    defer window.deinit();
    for ([_]f32{ 30, 0 }) |offset| {
        try window.frame();
        const kept = window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[1];
        try testing.expectEqual(offset, kept.lines.lines.items[0].offset);
        has_float = false;
        window.invalidate();
    }
}

test "a paragraph out of flow in an inline-block holds none of the elements of the one that had its place" {
    const Swapped = struct {
        pub const Props = struct { is_inside: *const bool };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .display = .block }, .{});
            // The box after it stands between two device pixels.
            ui.write("a", .{ .size = 15 });
            if (!props.is_inside.*) {
                ui.closeParagraph(p);
                const other = ui.openParagraph(.{ .display = .block, .width = .{ .fixed = 0 } }, .{});
                defer ui.closeParagraph(other);
                for ("bcd") |letter| ui.write(&.{letter}, .{});
                return;
            }
            defer ui.closeParagraph(p);
            const block = ui.open(.{ .display = .inline_block, .position = .relative, .width = .{ .fixed = 0 }, .height = .{ .fixed = 20 } });
            defer ui.close(block);
            const inner = ui.openParagraph(.{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .bottom = .{ .fixed = 0 } } }, .{});
            defer ui.closeParagraph(inner);
            ui.write("b", .{});
        }
    };
    var is_inside = false;
    var window: Window = try .init(testing.allocator, testing.io, Swapped, .{ .is_inside = &is_inside }, .{});
    defer window.deinit();
    try window.frame();
    is_inside = true;
    window.invalidate();
    try window.frame();
    const kept = window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[1];
    try testing.expectEqual(2, kept.placed.items.len);
}

test "a float in a paragraph leaves the height of its line alone (CSS 2.2 §9.5)" {
    // The line reaches from 6 above the baseline to 2 above it.
    var window = try open(&.{ .{ .open = "f" }, .close, .{ .text = "aaa" } }, ".p { line-height: 4px } .f { float: left; width: 8px; height: 2px }");
    defer window.deinit();
    try testing.expectEqual(4, rectOf(&window, 1).h);
}

test "a float after text goes below the line where the floats before it left it no room (CSS 2.2 §9.5.1)" {
    var window = try open(&.{ .{ .open = "f" }, .close, .{ .text = "a" }, .{ .open = "f" }, .close }, ".p { width: 60px } .f { float: left; width: 30px; height: 20px }");
    defer window.deinit();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 30, .h = 20 }, rectOf(&window, 3));
    try testing.expectEqual(30, penOf(&window, "\u{fffc}".len).x);
    try testing.expectEqual(geometry.Rect{ .x = 30, .y = 16, .w = 30, .h = 20 }, rectOf(&window, 5));
}

test "a float among text goes below the floats it clears, and follows its `clear` and its side as they change (CSS 2.2 §9.5.2)" {
    const Placed = struct {
        pub const Props = struct { box: *const style.Box };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 100 } });
            defer ui.close(outer);
            // The first layout sizes the floats again once it has the height
            // that a share of it would be of.
            const p = ui.openParagraph(.{ .display = .block, .height = .{ .fixed = 50 } }, .{});
            defer ui.closeParagraph(p);
            ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 } }));
            ui.close(ui.open(props.box.*));
            ui.write("a", .{});
        }
    };
    const size: style.Box = .{ .float = .left, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } };
    var box = size;
    var window: Window = try .init(testing.allocator, testing.io, Placed, .{ .box = &box }, .{});
    defer window.deinit();
    for ([_]style.Box{
        size.with(.{ .clear = .left }),
        size.with(.{ .clear = .right }),
        size.with(.{ .clear = .both }),
        size,
        size.with(.{ .float = .right }),
    }, [_][2]f32{ .{ 0, 20 }, .{ 30, 0 }, .{ 0, 20 }, .{ 30, 0 }, .{ 90, 0 } }) |next, at| {
        box = next;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(geometry.Rect{ .x = at[0], .y = at[1], .w = 10, .h = 10 }, rectOf(&window, 4));
    }
}

test "a line of a block that does not wrap stays beside a float it has no room beside, and any other goes below" {
    const items: []const Item = &.{ .{ .open = "f" }, .close, .{ .text = "aaa" } };
    inline for (.{ .{ "nowrap", 24, 0 }, .{ "normal", 0, 10 } }) |case| {
        var window = try open(items, ".p { width: 40px; white-space: " ++ case[0] ++ " } .f { float: left; width: 24px; height: 10px }");
        defer window.deinit();
        const at = penOf(&window, "\u{fffc}".len);
        try testing.expectEqual(case[1], at.x);
        try testing.expectEqual(case[2], keptOf(&window).lines.lines.items[0].top);
    }
}

test "a line breaks around a float as it breaks with the float left out (css-text-3 §5.1)" {
    const float = "\u{fffc}";
    const sheet = " .f { float: left; width: 1px; height: 1px }";
    const spaced: []const Item = &.{ .{ .text = "aaa " }, .{ .open = "f" }, .close, .{ .text = "bb" } };
    var kept = try open(spaced, ".p { width: 30px; white-space: nowrap }" ++ sheet);
    defer kept.deinit();
    try expectLines(&kept, &.{"aaa " ++ float ++ "bb"});
    var wrapped = try open(spaced, ".p { width: 40px; white-space: normal }" ++ sheet);
    defer wrapped.deinit();
    try expectLines(&wrapped, &.{ "aaa " ++ float, "bb" });
    // Two letters that a line may break between keep that place too.
    var word = try open(&.{ .{ .text = "aaa" }, .{ .open = "f" }, .close, .{ .text = "bb" } }, ".p { width: 30px; white-space: normal; word-break: break-all }" ++ sheet);
    defer word.deinit();
    try expectLines(&word, &.{ "aaa" ++ float, "bb" });
}

test "white space before a float that ends its line is at the line's end (css-text-3 §4.1.2)" {
    const Case = struct { []const Item, []const u8, f32, f32 };
    const floated = " .f { float: left; width: 8px; height: 1px; clear: both } .r { padding: 0 4px }";
    inline for ([_]Case{
        // The float leaves 72, of which the letters take 16.
        .{ &.{ .{ .text = "aa " }, .{ .open = "f" }, .close }, "text-align: center", 16, 36 },
        .{ &.{ .{ .text = "aa " }, .{ .open = "f" }, .close, .{ .open = "f" }, .close }, "text-align: center", 16, 36 },
        .{ &.{ .{ .text = "aa " }, .{ .open = "f" }, .close, .{ .text = " " } }, "text-align: center", 16, 36 },
        .{ &.{ .{ .open = "r" }, .{ .text = "aa " }, .{ .open = "f" }, .close, .close }, "text-align: center", 24, 32 },
        // A space that a sheet preserves takes the room it fits in, and hangs
        // where the line wraps.
        .{ &.{ .{ .text = "aa " }, .{ .open = "f" }, .close }, "text-align: center; white-space: pre-wrap", 24, 32 },
        .{ &.{ .{ .text = "aa " }, .{ .open = "f" }, .close, .{ .text = "bbbbbbbb" } }, "text-align: center; white-space: pre-wrap", 16, 36 },
        // The space at the end is none that `justify` adds room after.
        .{ &.{ .{ .text = "aa bb " }, .{ .open = "f" }, .close, .{ .text = "cccccccc" } }, "text-align: justify", 40, 8 },
        .{ &.{ .{ .text = "aa. " }, .{ .open = "f" }, .close }, "text-align: right; hanging-punctuation: force-end", 16, 64 },
    }) |case| {
        const items, const declared, const width, const offset = case;
        var window = try open(items, ".p { width: 80px; white-space: normal; " ++ declared ++ " }" ++ floated);
        defer window.deinit();
        const line = keptOf(&window).lines.lines.items[0];
        if (std.mem.eql(u8, declared, "text-align: justify")) try testing.expectEqual(32, line.stretch);
        errdefer std.debug.print("{s}: {d} {d}\n", .{ declared, line.width, line.offset });
        try testing.expectEqual(width, line.width);
        try testing.expectEqual(offset, line.offset);
    }
}

test "a float fits beside text whose space it would leave at the line's end (CSS 2.2 §9.5.1)" {
    var window = try open(&.{ .{ .text = "aaa " }, .{ .open = "f" }, .close, .{ .text = "bb" } }, ".p { width: 32px; white-space: normal } .f { float: left; width: 8px; height: 10px }");
    defer window.deinit();
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 8, .h = 10 }, rectOf(&window, 4));
    try testing.expectEqual(8, penOf(&window, 0).x);
}

test "a forced break in an inline box gives the line it ends the height of the box, and no other (CSS 2.2 §10.8)" {
    const Case = struct { []const Item, []const f32 };
    inline for ([_]Case{
        .{ &.{ .{ .text = "a" }, .{ .open = "i" }, .{ .text = "\n" }, .close, .{ .text = "b" } }, &.{ 40, 16 } },
        .{ &.{ .{ .open = "i" }, .{ .text = "\n" }, .close, .{ .open = "j" }, .{ .text = "\n" }, .close, .{ .text = "b" } }, &.{ 40, 60, 16 } },
        .{ &.{ .{ .text = "a" }, .{ .open = "i" }, .{ .text = "\nb\n\nc" }, .close }, &.{ 40, 40, 40, 40 } },
        .{ &.{ .{ .open = "i" }, .{ .open = "j" }, .{ .text = "\n" }, .close, .close }, &.{60} },
        .{ &.{ .{ .text = "a\n" }, .{ .open = "i" }, .{ .text = "b" }, .close }, &.{ 16, 40 } },
    }) |case| {
        var window = try open(case[0], ".p { white-space: pre; line-height: 16px } .i { line-height: 40px } .j { line-height: 60px }");
        defer window.deinit();
        const lines = keptOf(&window).lines.lines.items;
        try testing.expectEqual(case[1].len, lines.len);
        for (case[1], lines) |height, line| try testing.expectEqual(height, line.height);
    }
}

test "an inline box that holds a forced break alone stands on the line the break ends, and one with text after the break on that line and the next" {
    const sheet = ".p { white-space: pre } .i { padding: 0 2px 0 3px }";
    var alone = try open(&.{ .{ .text = "a" }, .{ .open = "i" }, .{ .text = "\n" }, .close, .{ .text = "b" } }, sheet);
    defer alone.deinit();
    try testing.expectEqual(1, keptOf(&alone).lines.fragments.items.len);
    try testing.expectEqual(geometry.Rect{ .x = 8, .y = 0, .w = 5, .h = 16 }, keptOf(&alone).lines.box_rects.items[1]);
    try testing.expectEqual(8, keptOf(&alone).lines.lines.items[1].width);
    var before = try open(&.{ .{ .text = "a" }, .{ .open = "i" }, .{ .text = "\nb" }, .close }, sheet);
    defer before.deinit();
    try testing.expectEqual(2, keptOf(&before).lines.fragments.items.len);
    try testing.expectEqual(geometry.Rect{ .x = 8, .y = 0, .w = 3, .h = 16 }, keptOf(&before).lines.box_rects.items[1]);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 16, .w = 10, .h = 16 }, keptOf(&before).lines.fragments.items[1].rect);
    var inside = try open(&.{ .{ .text = "a" }, .{ .open = "i" }, .{ .open = "i" }, .{ .text = "\n" }, .close, .{ .text = "b" }, .close }, sheet ++ " .p { direction: rtl }");
    defer inside.deinit();
    const fragments = keptOf(&inside).lines.fragments.items;
    try testing.expectEqual(3, fragments.len);
    for ([_]u32{ 1, 2, 1 }, [_]f32{ 0, 0, 16 }, fragments) |box, y, fragment| {
        try testing.expectEqual(box, fragment.box);
        try testing.expectEqual(y, fragment.rect.y);
    }
}

test "an empty inline box before a forced break stands on the line the break ends, with the boxes around it" {
    const Case = struct { []const Item, []const struct { u32, f32 } };
    inline for ([_]Case{
        .{ &.{ .{ .open = "i" }, .{ .text = "a" }, .{ .open = "j" }, .close, .close, .{ .text = "\nb" } }, &.{ .{ 1, 0 }, .{ 2, 0 } } },
        .{ &.{ .{ .open = "i" }, .{ .open = "j" }, .close, .close, .{ .text = "\nb" } }, &.{ .{ 1, 0 }, .{ 2, 0 } } },
        .{ &.{ .{ .text = "a\n" }, .{ .open = "i" }, .close, .{ .text = "\nb" } }, &.{.{ 1, 16 }} },
        .{ &.{ .{ .text = "a\n" }, .{ .open = "i" }, .close, .{ .text = "b" } }, &.{.{ 1, 16 }} },
        .{ &.{ .{ .text = "a" }, .{ .open = "i" }, .close, .{ .text = "\n" } }, &.{.{ 1, 0 }} },
    }) |case| {
        const items, const expected = case;
        var window = try open(items, ".p { white-space: pre }");
        defer window.deinit();
        const fragments = keptOf(&window).lines.fragments.items;
        try testing.expectEqual(expected.len, fragments.len);
        for (expected, fragments) |of, fragment| {
            try testing.expectEqual(of[0], fragment.box);
            try testing.expectEqual(of[1], fragment.rect.y);
        }
    }
}

test "the edges of an inline box that ends before a forced break leave the next line none of their room" {
    const sheet = ".p { white-space: pre } .i { padding: 0 2px 0 3px }";
    var empty = try open(&.{ .{ .text = "a" }, .{ .open = "i" }, .close, .{ .text = "\nb" } }, sheet);
    defer empty.deinit();
    for ([_]f32{ 13, 8 }, keptOf(&empty).lines.lines.items) |width, line| try testing.expectEqual(width, line.width);
    var inside = try open(&.{ .{ .text = "a" }, .{ .open = "i" }, .{ .text = "\n" }, .close, .{ .open = "i" }, .{ .text = "b" }, .close }, sheet);
    defer inside.deinit();
    for ([_]f32{ 13, 13 }, keptOf(&inside).lines.lines.items) |width, line| try testing.expectEqual(width, line.width);
}

test "a block out of flow at the start of a line stands below it where the edge of an inline box comes before (CSS 2.2 §10.6.4)" {
    const inside: []const Item = &.{ .{ .open = "i" }, .{ .open = "o" }, .close, .{ .text = "a" }, .close };
    const after: []const Item = &.{ .{ .open = "i" }, .close, .{ .open = "o" }, .close, .{ .text = "a" } };
    inline for (.{
        .{ inside, "", 0 },
        .{ inside, "padding-right: 3px", 0 },
        .{ inside, "padding-left: 3px", 16 },
        .{ inside, "padding-left: 3px; margin-left: -3px", 16 },
        .{ after, "", 0 },
        .{ after, "padding-right: 3px", 16 },
    }) |case| {
        var window = try open(case[0], ".o { display: block; position: absolute; width: 10px; height: 10px } .i { " ++ case[1] ++ " }");
        defer window.deinit();
        try testing.expectEqual(geometry.Rect{ .x = 0, .y = case[2], .w = 10, .h = 10 }, rectOf(&window, 4));
    }
}

test "inline blocks whose widths add up to that of their box stand on one line" {
    const two: []const Item = &.{ .{ .open = "i" }, .close, .{ .open = "i" }, .close };
    inline for (.{
        .{ "width: 101px", "50%", 1 },
        .{ "width: 101px", "calc(50% - 0.25px)", 1 },
        .{ "width: 101px", "51px", 2 },
        .{ "width: 115.2px", "57.6px", 1 },
        .{ "width: 115.2px; position: absolute", "57.6px", 1 },
        .{ "width: 115.2px; float: left", "57.6px", 1 },
        .{ "width: 115.2px; position: absolute; box-sizing: border-box; padding: 0 5px", "52.6px", 1 },
        .{ "width: 115.2px; position: absolute", "57.7px", 2 },
    }) |case| {
        var window = try open(two, ".p { " ++ case[0] ++ " } .i { display: inline-block; height: 4px; width: " ++ case[1] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[2], keptOf(&window).lines.lines.items.len);
    }
}

test "a paragraph that is an item of a flex or a grid container cuts its lines at the width it declares" {
    const Held = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = comptime &.{.fromName("outer")} });
            defer ui.close(outer);
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("p")} }, .{});
            defer ui.closeParagraph(p);
            for (0..2) |_| ui.close(ui.open(.{ .classes = comptime &.{.fromName("i")} }));
        }
    };
    const sheet = ".p { font-size: 16px; width: 115.2px } .i { display: inline-block; width: 57.6px; height: 4px } .outer { ";
    inline for (.{
        .{ "display: flex }", 1 },
        .{ "display: flex } .i { width: 57.7px }", 2 },
        .{ "display: grid }", 1 },
    }) |case| {
        var window: Window = try .init(testing.allocator, testing.io, Held, .{}, .{ .sheet = sheet ++ case[0] });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(case[1], keptOf(&window).lines.lines.items.len);
    }
}

test "a paragraph that a clamp leaves no line has a first line that changes its font (css-overflow-4 §5)" {
    const Clamped = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const outer = ui.open(.{ .classes = comptime &.{.fromName("outer")}, .display = .block });
            defer ui.close(outer);
            inline for (.{ "p", "last" }) |class| {
                const p = ui.openParagraph(.{ .classes = comptime &.{.fromName(class)}, .display = .block }, .{});
                defer ui.closeParagraph(p);
                ui.write("aa", .{});
            }
        }
    };
    var window: Window = try .init(testing.allocator, testing.io, Clamped, .{}, .{ .sheet = ".outer { line-clamp: 1; font-size: 16px } .last::first-line { font-size: 32px }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(16, rectOf(&window, 1).h);
}

test "a run shapes with the one before it where what differs moves no glyph (css-text-3 §7.3)" {
    const items: []const Item = &.{ .{ .text = "a" }, .{ .open = "b" }, .{ .text = "b" }, .close, .{ .text = "c" } };
    inline for (.{
        .{ "text-transform: uppercase", "aBc" },
        .{ "white-space: nowrap", "abc" },
        .{ "letter-spacing: 1px", "a" },
        .{ "font-variant-caps: small-caps", "a" },
        .{ "vertical-align: 1px", "a" },
    }) |case| {
        var window = try open(items, ".p { white-space: normal } .b { " ++ case[0] ++ " }");
        defer window.deinit();
        for (window.text.lines.slots.items) |line| {
            if (std.mem.eql(u8, line.text, case[1])) break;
        } else return error.TestExpectedShapedText;
    }
}

test "letters of a cursive script join across the edge of an inline box, and not across room between them (css-text-3 §7.3)" {
    const ain = "\u{639}";
    const dal = "\u{62f}";
    // The last space collapses, and leaves a text of nothing.
    const items: []const Item = &.{ .{ .text = ain }, .{ .open = "b" }, .{ .text = ain }, .close, .{ .text = dal ++ " " }, .{ .open = "c" }, .{ .text = " " }, .close };
    inline for (.{
        // The text that each of the three letters is shaped as.
        .{ ".b { font-weight: 700 }", [_][]const u8{ ain ++ joiner, joiner ++ ain ++ joiner, joiner ++ dal ++ " " } },
        .{ ".b { font-weight: 700; margin-left: 1px }", [_][]const u8{ ain ++ joiner, joiner ++ ain, dal ++ " " } },
        // The side of the box that the letters stand on, whichever way it reads.
        .{ ".b { font-weight: 700; margin-left: 1px; direction: ltr }", [_][]const u8{ ain ++ joiner, joiner ++ ain, dal ++ " " } },
    }) |case| {
        var window = try open(items, ".p { direction: rtl; white-space: normal }" ++ case[0]);
        defer window.deinit();
        for (case[1]) |shaped| {
            for (window.text.lines.slots.items) |line| {
                if (std.mem.eql(u8, line.text, shaped)) break;
            } else return error.TestExpectedShapedText;
        }
        // A joiner takes no room and has no glyph of its own.
        const glyphs = keptOf(&window).shaped.glyphs.items;
        try testing.expectEqual(4, glyphs.len);
        for (glyphs) |glyph| try testing.expectEqual(8, glyph.advance);
        try testing.expectEqual(penOf(&window, 0).x - 8, penOf(&window, 2).x);
    }
}

test "a line spread between its letters is painted anew when its room or its alignment changes" {
    inline for (.{ "text-align: justify; text-align-last: justify", "text-align-last: justify; text-justify: inter-character", "text-align: justify" }) |declared| {
        var window = try open(&.{.{ .text = "\u{4e00}\u{4e01}" }}, ".p { white-space: normal; " ++ declared ++ " } .outer { width: 100% }");
        defer window.deinit();
        const kept = keptOf(&window);
        for ([_]f32{ 500, 600 }) |width| {
            try window.resize(.{ .w = width, .h = 600 }, 1);
            window.invalidate();
            try window.frame();
            try expectPainted(kept);
        }
        try window.setSheet(".p { font-size: 16px } .outer { width: 100% }", null);
        try window.frame();
        try testing.expectEqual(8, kept.lines.positions.items[1].x);
        try expectPainted(kept);
    }
}

/// Fails unless the records of the two glyphs of `kept` stand as far apart as
/// its lines put them.
fn expectPainted(kept: *const inline_layout.Kept) !void {
    const records = kept.records.items;
    try testing.expectEqual(2, records.len);
    try testing.expectEqual(kept.lines.positions.items[1].x, records[1].rect.x - records[0].rect.x);
}
