//! How text wraps, as tests of what a user of zui sees: elements declared in
//! a window on the testing backend, styled by a sheet read at run time, and
//! the rows layout gave their texts. The testing font makes every glyph half
//! as wide as the font size, 8 pixels at the initial 16, and a row as high as
//! the size, so each test works its numbers out by hand.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Harness = @import("../../testing/Harness.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const tree = @import("../tree.zig");
const classes = examples.classes;
const Element = examples.Element;
const Wrapping = style.text_wrap.Wrapping;

/// The wrapping that the element named `id` hands down to its texts.
fn wrapping(window: *const TestWindow, id: Tape.Id) Wrapping {
    return spacing(window, id).wrapping;
}

/// The spacing that the texts in the element named `id` take.
fn spacing(window: *const TestWindow, id: Tape.Id) style.TextSpacing {
    return window.core.groups.spacingOf(examples.inherited(window, id).spacing);
}

/// Where layout put the text of the element named `id`, which holds only
/// that text.
fn textRect(window: *const TestWindow, id: Tape.Id) geometry.Rect {
    return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[examples.find(window, id) + 1];
}

/// A page of one element of class `p` that holds `words`.
fn page(comptime words: []const u8) Element {
    return .{ .box = .{ .id = .named("p"), .classes = classes(&.{"p"}) }, .text = words };
}

/// The width and the height of `rect`.
fn sizeOf(rect: geometry.Rect) geometry.Size {
    return .{ .w = rect.w, .h = rect.h };
}

/// What every page of rows sets first: a block, inside which a text takes
/// the block's width as CSS gives inline content its line boxes, and the
/// font size the numbers are worked out for.
const block = ".p { display: block; font-size: 16px }\n";

/// The rect of the text of `page(words)` styled by `block` and `sheet`.
fn rowsOf(comptime words: []const u8, comptime sheet: []const u8) !geometry.Rect {
    const root = page(words);
    var window = try examples.open(&root, block ++ sheet);
    defer window.deinit();
    return textRect(&window, .named("p"));
}

test "white-space sets its two longhands by each of its keywords" {
    const Case = struct { []const u8, style.text_wrap.Collapse, style.text_wrap.Mode };
    const cases = [_]Case{
        .{ "normal", .collapse, .wrap },
        .{ "pre", .preserve, .nowrap },
        .{ "pre-wrap", .preserve, .wrap },
        .{ "pre-line", .preserve_breaks, .wrap },
        .{ "nowrap", .collapse, .nowrap },
        .{ "break-spaces", .break_spaces, .wrap },
        .{ "nowrap preserve-spaces", .preserve_spaces, .nowrap },
    };
    inline for (cases) |case| {
        const root = page("a");
        var window = try examples.open(&root, ".p { white-space: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(Wrapping{ .collapse = case[1], .mode = case[2] }, wrapping(&window, .named("p")));
    }
}

test "text-wrap sets its mode and its style, each at its initial value where it is left out" {
    const Case = struct { []const u8, style.text_wrap.Mode, style.text_wrap.Style };
    const cases = [_]Case{
        .{ "balance", .wrap, .balance },
        .{ "nowrap", .nowrap, .auto },
        .{ "pretty nowrap", .nowrap, .pretty },
    };
    inline for (cases) |case| {
        const root = page("a");
        var window = try examples.open(&root, ".p { text-wrap: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(Wrapping{ .mode = case[1], .style = case[2] }, wrapping(&window, .named("p")));
    }
}

test "word-wrap is overflow-wrap, and max-lines is line-clamp" {
    const root = page("a");
    var window = try examples.open(&root,
        \\.p { word-wrap: break-word; word-break: keep-all; line-break: anywhere; hyphens: none;
        \\  text-align-last: center; text-justify: distribute; overflow: hidden; text-overflow: ellipsis; line-clamp: 2 }
    );
    defer window.deinit();
    try testing.expectEqual(Wrapping{
        .overflow_wrap = .break_word,
        .word_break = .keep_all,
        .line_break = .anywhere,
        .hyphens = .none,
        .align_last = .center,
        .justify = .inter_character,
        .overflow = .ellipsis,
        .clamp = .of(2, true),
    }, wrapping(&window, .named("p")));
    try window.setSheet(".p { word-break: manual }", null);
    try window.frame();
    try testing.expectEqual(Wrapping{ .word_break = .manual }, wrapping(&window, .named("p")));
    try window.setSheet(".p { max-lines: 4 }", null);
    try window.frame();
    try testing.expectEqual(Wrapping{ .clamp = .of(4, false) }, wrapping(&window, .named("p")));
    try window.setSheet(".p { line-clamp: none; line-clamp: 0 }", null);
    try window.frame();
    try testing.expectEqual(Wrapping{ .clamp = .none }, wrapping(&window, .named("p")));
}

test "each property inherits on its own, and initial sets one back" {
    const root: Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) }, .text = "a" },
    } };
    var window = try examples.open(&root, ".outer { white-space: pre; overflow-wrap: anywhere; letter-spacing: 1px } .inner { text-wrap-mode: wrap; overflow-wrap: initial }");
    defer window.deinit();
    try testing.expectEqual(Wrapping{ .collapse = .preserve, .mode = .nowrap, .overflow_wrap = .anywhere }, wrapping(&window, .named("outer")));
    try testing.expectEqual(Wrapping{ .collapse = .preserve, .mode = .wrap }, wrapping(&window, .named("inner")));
    try testing.expectEqual(1, window.core.groups.spacingOf(examples.inherited(&window, .named("inner")).spacing).letter_spacing);
}

test "a sheet that sets no wrapping hands down no spacing, and the texts keep the rows they declared" {
    const root = page("aaa bbb");
    var window = try examples.open(&root, block ++ ".p { width: 40px; color: red }");
    defer window.deinit();
    try testing.expectEqual(style.text_spacing.Id.none, examples.inherited(&window, .named("p")).spacing);
    // The text declared no wrap, so it wraps by default, and its 56 pixels
    // take two rows in the block's 40.
    try testing.expectEqual(32, textRect(&window, .named("p")).h);
}

test "a text wraps where the sheet says it wraps, and stays one row where it says nowrap" {
    // "aaa bbb ccc" is 88 wide: three rows of 40, or one.
    try testing.expectEqual(48, (try rowsOf("aaa bbb ccc", ".p { width: 40px; white-space: normal }")).h);
    try testing.expectEqual(48, (try rowsOf("aaa bbb ccc", ".p { width: 40px; text-wrap-mode: wrap }")).h);
    try testing.expectEqual(16, (try rowsOf("aaa bbb ccc", ".p { width: 40px; white-space: nowrap }")).h);
}

test "spaces collapse and segment breaks join their lines as white-space-collapse says" {
    // Three spaces are one under `normal`, and stay three under `pre`.
    try testing.expectEqual(24, (try rowsOf("a   b", ".p { white-space: normal }")).w);
    try testing.expectEqual(40, (try rowsOf("a   b", ".p { white-space: pre }")).w);
    // A segment break is a space under `normal`, and ends the row under
    // `pre-line` and `pre`, where the spaces before it go and stay.
    try testing.expectEqual(geometry.Size{ .w = 24, .h = 16 }, sizeOf(try rowsOf("a \n b", ".p { white-space: normal }")));
    try testing.expectEqual(geometry.Size{ .w = 8, .h = 32 }, sizeOf(try rowsOf("a \n b", ".p { white-space: pre-line }")));
    try testing.expectEqual(geometry.Size{ .w = 16, .h = 32 }, sizeOf(try rowsOf("a \n b", ".p { white-space: pre }")));
}

test "a tab under pre advances to the next stop of tab-size" {
    // A tab of four spaces from 8 ends at 32, and "b" after it at 40.
    try testing.expectEqual(40, (try rowsOf("a\tb", ".p { white-space: pre; tab-size: 4 }")).w);
}

test "overflow-wrap: anywhere counts its breaks in min-content, and break-word does not" {
    try testing.expectEqual(8, (try rowsOf("aaaa", ".p { width: min-content; white-space: normal; overflow-wrap: anywhere }")).w);
    try testing.expectEqual(32, (try rowsOf("aaaa", ".p { width: min-content; white-space: normal; overflow-wrap: break-word }")).w);
    // Both break the word that does not fit a row alone.
    try testing.expectEqual(32, (try rowsOf("aaaaaa", ".p { width: 24px; white-space: normal; overflow-wrap: break-word }")).h);
    try testing.expectEqual(16, (try rowsOf("aaaaaa", ".p { width: 24px; white-space: normal }")).h);
}

test "word-break: break-all breaks between letters, and keep-all keeps CJK together" {
    try testing.expectEqual(32, (try rowsOf("aaaaaa", ".p { width: 40px; white-space: normal; word-break: break-all }")).h);
    try testing.expectEqual(32, (try rowsOf("漢字漢字漢字", ".p { width: 40px; white-space: normal }")).h);
    try testing.expectEqual(16, (try rowsOf("漢字漢字漢字", ".p { width: 40px; white-space: normal; word-break: keep-all }")).h);
}

test "a soft hyphen is a break under hyphens: manual and auto, and none under none" {
    try testing.expectEqual(32, (try rowsOf("aaa\u{ad}bbb", ".p { width: 40px; white-space: normal }")).h);
    try testing.expectEqual(32, (try rowsOf("aaa\u{ad}bbb", ".p { width: 40px; white-space: normal; hyphens: auto }")).h);
    try testing.expectEqual(16, (try rowsOf("aaa\u{ad}bbb", ".p { width: 40px; white-space: normal; hyphens: none }")).h);
}

test "line-clamp shows that many rows" {
    // Five rows of 16 wide, of which three show.
    try testing.expectEqual(48, (try rowsOf("aa bb cc dd ee", ".p { width: 16px; white-space: normal; line-clamp: 3 }")).h);
    try testing.expectEqual(80, (try rowsOf("aa bb cc dd ee", ".p { width: 16px; white-space: normal; line-clamp: none }")).h);
}

/// How many glyphs the paragraph of `words`, 80 wide in a block styled
/// by `sheet`, draws, and where the last one of its last line starts across.
fn lastGlyph(words: []const u8, comptime sheet: []const u8) !struct { usize, f32 } {
    var window: TestWindow = try .init(testing.allocator, testing.io, Prose, .{ .words = words }, .{ .sheet = block ++ ".p { width: 80px }\n" ++ sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    var last: geometry.Rect = .{ .y = -1 };
    for (records) |record| {
        if (record.kind != .glyph) continue;
        count += 1;
        if (record.rect.y > last.y or (record.rect.y == last.y and record.rect.x > last.x)) last = record.rect;
    }
    return .{ count, last.x };
}

test "line-clamp's ellipsis ends the last row shown at its last soft wrap opportunity that leaves room, and overflow-wrap adds none (css-overflow-4 4.2)" {
    // "aa bbbb cc dd" cuts to "aa bbbb cc", 80 wide, and "dd". The first
    // row leaves no room for the ellipsis, 8 wide, so "cc" goes, though
    // overflow-wrap lets a row end between its letters: six letters and
    // the ellipsis after "aa bbbb", at 56.
    const shortened = try lastGlyph("aa bbbb cc dd", ".p { line-clamp: 1; overflow-wrap: anywhere }");
    try testing.expectEqual(6 + 1, shortened[0]);
    try testing.expectEqual(56, shortened[1]);
    // A row with no soft wrap opportunity loses letters until the
    // ellipsis fits: nine and the ellipsis at 72.
    const letters = try lastGlyph("aaaaaaaaaaaa", ".p { line-clamp: 1; overflow-wrap: anywhere }");
    try testing.expectEqual(9 + 1, letters[0]);
    try testing.expectEqual(72, letters[1]);
    // A row that leaves room keeps all its letters: "aa bb" and the
    // ellipsis at 40.
    const kept = try lastGlyph("aa bb cccccccc", ".p { line-clamp: 1 }");
    try testing.expectEqual(4 + 1, kept[0]);
    try testing.expectEqual(40, kept[1]);
    // The start of a row is no such opportunity, though a soft wrap ended
    // the row before it: of "aaaa bbbb", "cccccccccc" and "dd" in 73 the
    // clamp keeps two, and the second loses letters until the ellipsis
    // fits, eight and the ellipsis at 64.
    const second = try lastGlyph("aaaa bbbb cccccccccc dd", ".p { width: 73px; line-clamp: 2 }");
    try testing.expectEqual(8 + 8 + 1, second[0]);
    try testing.expectEqual(64, second[1]);
}

test "the ellipsis of -webkit-line-clamp cuts the last row at any letter, but not before the first letter, as browsers have it" {
    const clamp = ".p { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 1 }\n";
    // "aa bbbb cc" takes all of 80, and its last letter gives way.
    const word = try lastGlyph("aa bbbb cc dd", clamp);
    try testing.expectEqual(7 + 1, word[0]);
    try testing.expectEqual(72, word[1]);
    // The ellipsis stands beside "bbbbb", with no space between.
    const space = try lastGlyph("aa bbbbb c dd", clamp);
    try testing.expectEqual(7 + 1, space[0]);
    try testing.expectEqual(64, space[1]);
    // The ellipsis has no room beside the first letter, which stays.
    const narrow = try lastGlyph("aaaa bb", clamp ++ ".p { width: 10px }");
    try testing.expectEqual(1 + 1, narrow[0]);
    try testing.expectEqual(8, narrow[1]);
}

test "text-wrap-style: balance balances what line-clamp and its ellipsis leave of a paragraph (css-overflow-4 5.3)" {
    // In 73, "1 2 3 4 5", "6 7 8 9", "aa" and "bbbbbbbb" are cut, and the
    // clamp keeps the first three and ends "aa" in the ellipsis. Balanced,
    // what is left takes "1 2 3 4", "5 6 7 8" and "9 aa" with the ellipsis
    // after it, at 32.
    const words = "1 2 3 4 5 6 7 8 9 aa bbbbbbbb";
    const balanced = try lastGlyph(words, ".p { width: 73px; text-wrap-style: balance; line-clamp: 3 }");
    try testing.expectEqual(9 + 2 + 1, balanced[0]);
    try testing.expectEqual(32, balanced[1]);
    // With no balance the ellipsis stands after "aa" alone, at 16.
    const greedy = try lastGlyph(words, ".p { width: 73px; line-clamp: 3 }");
    try testing.expectEqual(9 + 2 + 1, greedy[0]);
    try testing.expectEqual(16, greedy[1]);
    // The ellipsis would cut the word on the third line, so the content before
    // the word takes all three: "1 2 3", "4 5 6" and "7 8 9", and the ellipsis
    // at 40.
    const cut = try lastGlyph("1 2 3 4 5 6 7 8 9 bbbbbbbbbbbb cc", ".p { width: 73px; text-wrap-style: balance; line-clamp: 3 }");
    try testing.expectEqual(9 + 1, cut[0]);
    try testing.expectEqual(40, cut[1]);
    // One word cannot take two lines, so the ellipsis cuts the next one.
    const alone = try lastGlyph("aaaa bbbbbbbbbbbb cc", ".p { width: 73px; text-wrap-style: balance; line-clamp: 2 }");
    try testing.expectEqual(4 + 8 + 1, alone[0]);
    try testing.expectEqual(64, alone[1]);
}

/// Where the glyphs of `page(words)` styled by `block` and `sheet` end
/// across, as the renderer's records place them.
fn glyphsEnd(comptime words: []const u8, comptime sheet: []const u8) !f32 {
    const root = page(words);
    return glyphsEndIn(&root, block ++ sheet);
}

/// Where the glyphs of the page of `root` styled by `sheet` end across.
fn glyphsEndIn(root: *const Element, comptime sheet: []const u8) !f32 {
    var window = try examples.open(root, sheet);
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var end: f32 = 0;
    for (records) |record| {
        if (record.kind == .glyph) end = @max(end, record.rect.x + record.rect.w);
    }
    return end;
}

test "text-overflow: ellipsis ends a row that runs past its element in an ellipsis, and clip lets it run" {
    // "aaa bbb ccc" is 88 wide in an element 40 wide.
    try testing.expect(try glyphsEnd("aaa bbb ccc", ".p { width: 40px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis }") <= 40);
    try testing.expect(try glyphsEnd("aaa bbb ccc", ".p { width: 40px; white-space: nowrap; overflow: hidden; text-overflow: clip }") > 40);
}

/// How many glyphs paint draws of `page(words)` styled by `block` and
/// `sheet`, an ellipsis among them.
fn glyphCount(comptime words: []const u8, comptime sheet: []const u8) !usize {
    const root = page(words);
    var window = try examples.open(&root, block ++ sheet);
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| count += @intFromBool(record.kind == .glyph);
    return count;
}

test "text-overflow's two values are those of the left and the right edge, and a line takes the one at its end (css-overflow-4 4.1)" {
    const root = page("a");
    var window = try examples.open(&root, ".p { overflow: hidden; text-overflow: ellipsis clip }");
    defer window.deinit();
    try testing.expectEqual(.ellipsis_left, wrapping(&window, .named("p")).overflow);
    for ([_]struct { []const u8, style.text_wrap.Overflow }{
        .{ ".p { overflow: hidden; text-overflow: clip ellipsis }", .ellipsis_right },
        .{ ".p { overflow: hidden; text-overflow: ellipsis ellipsis }", .ellipsis },
        .{ ".p { overflow: hidden; text-overflow: clip clip }", .clip },
        .{ ".p { overflow: hidden; text-overflow: clip; text-overflow: ellipsis clip ellipsis }", .clip },
    }) |case| {
        try window.setSheet(case[0], null);
        try window.frame();
        try testing.expectEqual(case[1], wrapping(&window, .named("p")).overflow);
    }

    // "aaa bbb ccc" in 40 is "aaa" and an ellipsis, four glyphs, where
    // the value at the end of its line is `ellipsis`, and all nine where
    // it is `clip`. The end of a line that reads right to left is its
    // left.
    const nowrap = ".p { width: 40px; white-space: nowrap; overflow: hidden; ";
    try testing.expectEqual(4, try glyphCount("aaa bbb ccc", nowrap ++ "text-overflow: clip ellipsis }"));
    try testing.expectEqual(9, try glyphCount("aaa bbb ccc", nowrap ++ "text-overflow: ellipsis clip }"));
    try testing.expectEqual(4, try glyphCount("aaa bbb ccc", nowrap ++ "direction: rtl; text-overflow: ellipsis clip }"));
    try testing.expectEqual(9, try glyphCount("aaa bbb ccc", nowrap ++ "direction: rtl; text-overflow: clip ellipsis }"));
}

test "text-overflow takes a string for either edge, which a line shows in place of its ellipsis (css-overflow-4 4.1)" {
    const nowrap = ".p { width: 48px; white-space: nowrap; overflow: hidden; ";
    // "aaa bbb ccc" in 48 is "aaa" and a string of three glyphs, five and
    // no room for one of six, which leaves no glyph.
    try testing.expectEqual(3 + 3, try glyphCount("aaa bbb ccc", nowrap ++ "text-overflow: '[+]' }"));
    try testing.expectEqual(6, try glyphCount("aaa bbb ccc", nowrap ++ "text-overflow: 'abcdef' }"));
    try testing.expectEqual(3 + 3, try glyphCount("aaa bbb ccc", nowrap ++ "text-overflow: clip '[+]' }"));
    try testing.expectEqual(9, try glyphCount("aaa bbb ccc", nowrap ++ "text-overflow: '[+]' clip }"));
    try testing.expectEqual(3 + 3, try glyphCount("aaa bbb ccc", nowrap ++ "direction: rtl; text-overflow: '[+]' clip }"));
    // A string with nothing in it shows nothing.
    try testing.expectEqual(5, try glyphCount("aaa bbb ccc", nowrap ++ "text-overflow: '' }"));

    const root = page("a");
    var window = try examples.open(&root, ".p { overflow: hidden; text-overflow: 'a\\' \\22 ' }");
    defer window.deinit();
    for ([_]struct { []const u8, style.text_wrap.Overflow, []const u8 }{
        .{ ".p { overflow: hidden; text-overflow: \"a\\\"\\0A b\" }", .strings, "a\" b" },
        .{ ".p { overflow: hidden; text-overflow: 'a' 'b' 'c' }", .unset, "" },
        .{ ".p { overflow: hidden; text-overflow: 'a'; text-overflow: ellipsis }", .ellipsis, "" },
        .{ ".p { overflow: hidden; text-overflow: 'a'; text-overflow: 'b' }", .strings, "b" },
        .{ ".p { overflow: visible; text-overflow: 'a' }", .unset, "" },
    }) |case| {
        try window.setSheet(case[0], null);
        try window.frame();
        const found = spacing(&window, .named("p"));
        try testing.expectEqual(case[1], found.wrapping.overflow);
        if (case[1] == .strings) try testing.expectEqualStrings(case[2], found.overflowAtEnd(false).string);
    }
}

/// A view of a paragraph of class `p` that holds "ab ", the Hebrew letters
/// alef and bet, each a run of its own color, and " cd".
const Mixed = struct {
    const alef: geometry.Color = .rgb(0x0000ff);
    const bet: geometry.Color = .rgb(0xff0000);

    pub const Props = struct {};

    pub fn render(_: *Mixed, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .classes = classes(&.{"p"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("ab ", .{});
        ui.write("\u{5d0}", .{ .color = alef });
        ui.write("\u{5d1}", .{ .color = bet });
        ui.write(" cd", .{});
    }

    /// Where its glyphs start across under `block` and `sheet`: alef and bet,
    /// each null where it is hidden, and the others in the order they paint.
    const Lefts = struct {
        alef: ?f32 = null,
        bet: ?f32 = null,
        others: [6]f32 = @splat(-1),

        fn of(comptime sheet: []const u8) !Lefts {
            var window: TestWindow = try .init(testing.allocator, testing.io, Mixed, .{}, .{ .sheet = block ++ sheet });
            defer window.deinit();
            try window.frame();
            const records = try window.renderer.records(testing.allocator);
            defer testing.allocator.free(records);
            var lefts: Lefts = .{};
            var count: usize = 0;
            for (records) |record| {
                if (record.kind != .glyph) continue;
                if (std.meta.eql(record.color, Mixed.alef)) {
                    lefts.alef = record.rect.x;
                } else if (std.meta.eql(record.color, Mixed.bet)) {
                    lefts.bet = record.rect.x;
                } else {
                    lefts.others[count] = record.rect.x;
                    count += 1;
                }
            }
            return lefts;
        }
    };
};

test "text-overflow hides the glyphs at the end edge of a line in two directions, wherever the text has them (css-overflow-4 4.1)" {
    const nowrap = ".p { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; ";
    // The line reads "ab", bet, alef, "cd", 64 wide. In 40 its last 32
    // give way to the ellipsis, and alef is among them.
    try testing.expectEqual(Mixed.Lefts{ .bet = 24, .others = .{ 32, 0, 8, -1, -1, -1 } }, try Mixed.Lefts.of(nowrap ++ "width: 40px }"));
    // Right to left it reads "cd", bet, alef, "ab", and ends at its left,
    // where the ellipsis stands.
    try testing.expectEqual(Mixed.Lefts{ .alef = 8, .others = .{ 0, 24, 32, -1, -1, -1 } }, try Mixed.Lefts.of(nowrap ++ "width: 40px; direction: rtl }"));
    // The first glyph of a line stays where no room is left for it.
    try testing.expectEqual(Mixed.Lefts{ .others = .{ 8, 0, -1, -1, -1, -1 } }, try Mixed.Lefts.of(nowrap ++ "width: 4px }"));
}

/// A paragraph that can be hovered, of a letter, a run of its own class and an
/// atomic inline.
const Cut = struct {
    pub const Props = struct { before: []const u8 = "a", words: []const u8 = "bbbbbbbb" };

    pub fn render(_: *Cut, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .classes = classes(&.{"p"}), .id = .named("p"), .clickable = true }, .{});
        defer ui.closeParagraph(p);
        ui.write(props.before, .{});
        if (props.words.len != 0) {
            const run = ui.open(.{ .classes = classes(&.{"run"}) });
            defer ui.close(run);
            ui.write(props.words, .{});
        }
        const atomic = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 80 } });
        defer ui.close(atomic);
        ui.write("cc", .{});
    }

    /// The glyphs of `window`, each where it starts across and its red.
    fn glyphs(window: anytype, buffer: *[8][2]f32) ![]const [2]f32 {
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var count: usize = 0;
        for (records) |record| {
            if (record.kind != .glyph or record.rect.w == 0) continue;
            buffer[count] = .{ record.rect.x, @floatFromInt(record.color.r) };
            count += 1;
        }
        return buffer[0..count];
    }
};

test "the ellipsis has the look of its block, whatever run or atomic inline it cuts (css-overflow-4 4.1)" {
    const sheet = block ++ ".p { width: 40px; white-space: pre; overflow: hidden; text-overflow: ellipsis; color: #010000 } .run { color: #020000 } ";
    var buffer: [8][2]f32 = undefined;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Cut, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet ++ ".p:hover { color: #030000 }" });
    try testing.expectEqualSlices([2]f32, &.{ .{ 32, 1 }, .{ 0, 1 }, .{ 8, 2 }, .{ 16, 2 }, .{ 24, 2 } }, try Cut.glyphs(&driver.window, &buffer));
    try driver.moveTo(.{ .x = 4, .y = 4 });
    try harness.advance(.zero);
    try testing.expectEqualSlices([2]f32, &.{ .{ 32, 3 }, .{ 0, 3 }, .{ 8, 2 }, .{ 16, 2 }, .{ 24, 2 } }, try Cut.glyphs(&driver.window, &buffer));

    // The white space before what gives way stays, and a line of nothing else
    // still ends in the ellipsis. An atomic inline that gives way is not shown.
    inline for (.{
        .{ Cut.Props{ .before = "aaaa " }, &[_][2]f32{ .{ 32, 1 }, .{ 0, 1 }, .{ 8, 1 }, .{ 16, 1 }, .{ 24, 1 } } },
        .{ Cut.Props{ .before = "aaa " }, &[_][2]f32{ .{ 32, 1 }, .{ 0, 1 }, .{ 8, 1 }, .{ 16, 1 } } },
        .{ Cut.Props{ .before = "    " }, &[_][2]f32{.{ 32, 1 }} },
        .{ Cut.Props{ .words = "" }, &[_][2]f32{ .{ 8, 1 }, .{ 0, 1 } } },
    }) |case| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Cut, case[0], .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expectEqualSlices([2]f32, case[1], try Cut.glyphs(&window, &buffer));
    }
}

test "a text whose sheet stops wrapping it goes back to what it declared" {
    const root = page("aaa bbb ccc");
    var window = try examples.open(&root, block ++ ".p { width: 40px; white-space: normal; line-clamp: 2 }");
    defer window.deinit();
    try testing.expectEqual(32, textRect(&window, .named("p")).h);
    try window.setSheet(block ++ ".p { width: 40px }", null);
    try window.frame();
    // It declared no wrap, so it wraps by default, unclamped: three rows.
    try testing.expectEqual(48, textRect(&window, .named("p")).h);
    const run = window.core.views.items(.tape)[Core.root].texts.items[0];
    try testing.expectEqual(style.Wrap.auto, run.wrap);
    try testing.expectEqual(null, run.max_lines);
}

test "line-break: anywhere breaks between any two letters" {
    try testing.expectEqual(32, (try rowsOf("aaaaaa", ".p { width: 40px; white-space: normal; line-break: anywhere }")).h);
    try testing.expectEqual(16, (try rowsOf("aaaaaa", ".p { width: 40px; white-space: normal }")).h);
}

/// A view of one paragraph of class `p`.
const Prose = struct {
    pub const Props = struct { words: []const u8 };

    pub fn render(_: *Prose, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .classes = classes(&.{"p"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write(props.words, .{});
    }
};

/// Where the glyphs of the paragraph "aaa bbb ccc ddd" start across, 80
/// wide in a block and styled by `sheet`, each 8 wide. Its rows are "aaa
/// bbb" and "ccc ddd", 56 each, so a row that is justified has 24 to
/// share. A space draws no glyph, so the first `b` is the fourth glyph and
/// the first `d` the tenth.
fn justified(comptime sheet: []const u8) ![12]f32 {
    var window: TestWindow = try .init(testing.allocator, testing.io, Prose, .{ .words = "aaa bbb ccc ddd" }, .{ .sheet = block ++ ".p { width: 80px; text-align: justify }\n" ++ sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var xs: [12]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        xs[count] = record.rect.x;
        count += 1;
    }
    try testing.expectEqual(xs.len, count);
    return xs;
}

/// A view of one paragraph of class `p` whose first child floats to the
/// left, 16 wide and 40 high.
const Beside = struct {
    pub const Props = Prose.Props;

    pub fn render(_: *Beside, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .classes = classes(&.{"p"}) }, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 40 } }));
        ui.write(props.words, .{});
    }
};

/// Where the glyphs of `words`, 8 wide, stand in a paragraph 80 wide
/// under `overflow-wrap: anywhere`, in `View` styled by `sheet`.
fn glyphPoints(comptime View: type, words: []const u8, comptime sheet: []const u8) ![12]geometry.Point {
    var window: TestWindow = try .init(testing.allocator, testing.io, View, .{ .words = words }, .{ .sheet = block ++ ".p { width: 80px; overflow-wrap: anywhere }\n" ++ sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var points: [12]geometry.Point = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        points[count] = .{ .x = record.rect.x, .y = record.rect.y };
        count += 1;
    }
    try testing.expectEqual(points.len, count);
    return points;
}

test "a paragraph under overflow-wrap: anywhere wraps in the room that a float beside it and its text-indent leave" {
    // Beside the float a row has 64 of the 80. "aa" takes the first, eight
    // letters of the long word the second, and the rest the third, which is
    // still beside the float, 40 high.
    const beside = try glyphPoints(Beside, "aa aaaaaaaaaa", "");
    try testing.expectEqual(geometry.Point{ .x = 16, .y = 0 }, beside[0]);
    try testing.expectEqual(geometry.Point{ .x = 16, .y = 16 }, beside[2]);
    try testing.expectEqual(geometry.Point{ .x = 16, .y = 32 }, beside[10]);
    // Under an indent of 16, the first row has 64, which eight letters
    // fill, and the second all 80.
    const indented = try glyphPoints(Prose, "aaaaaaaaaaaa", ".p { text-indent: 16px }");
    try testing.expectEqual(geometry.Point{ .x = 16, .y = 0 }, indented[0]);
    try testing.expectEqual(geometry.Point{ .x = 0, .y = 16 }, indented[8]);
}

test "text-align-last aligns the last row, and justify spreads it too" {
    // The first row shares its 24 at its one space, and the last stays at
    // the start.
    const plain = try justified("");
    try testing.expectEqual(56, plain[3]);
    try testing.expectEqual(32, plain[9]);
    try testing.expectEqual(56, (try justified(".p { text-align-last: justify }"))[9]);
    try testing.expectEqual(24, (try justified(".p { text-align-last: end }"))[6]);
    try testing.expectEqual(44, (try justified(".p { text-align-last: center }"))[9]);
}

test "text-justify: none aligns a justified row to the start, and inter-character spreads its letters" {
    try testing.expectEqual(32, (try justified(".p { text-justify: none }"))[3]);
    const spread = try justified(".p { text-justify: inter-character }");
    try testing.expect(spread[1] > 8);
    try testing.expectEqual(72, spread[5]);
}

/// Where the glyphs on the first row of `page(words)` styled by `block`
/// and `sheet` end across, as the renderer's records place them.
fn firstRowEnd(comptime words: []const u8, comptime sheet: []const u8) !f32 {
    const root = page(words);
    var window = try examples.open(&root, block ++ sheet);
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var top: f32 = std.math.inf(f32);
    for (records) |record| {
        if (record.kind == .glyph) top = @min(top, record.rect.y);
    }
    var end: f32 = 0;
    for (records) |record| {
        if (record.kind == .glyph and record.rect.y == top) end = @max(end, record.rect.x + record.rect.w);
    }
    return end;
}

test "a text that breaks at a soft hyphen ends its row in a hyphen under hyphens: manual" {
    // The testing font draws even the soft hyphen 8 wide, so "aaa" and it
    // end at 32, and the hyphen after them at 40.
    try testing.expectEqual(40, try firstRowEnd("aaa\u{ad}bbb", ".p { width: 40px; white-space: normal; hyphens: manual }"));
    try testing.expectEqual(40, try firstRowEnd("aaa\u{ad}bbb", ".p { width: 40px; white-space: normal; hyphens: auto }"));
    try testing.expectEqual(32, try firstRowEnd("aaa\u{ad}bbb", ".p { width: 40px; white-space: normal }"));
}

/// Where the first `count` glyphs of `words` stand in a paragraph of
/// `View` styled by `block` and `sheet`.
fn pointsOf(comptime count: usize, comptime View: type, words: []const u8, comptime sheet: []const u8) ![count]geometry.Point {
    var window: TestWindow = try .init(testing.allocator, testing.io, View, .{ .words = words }, .{ .sheet = block ++ sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var points: [count]geometry.Point = undefined;
    var found: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph or found == count) continue;
        points[found] = .{ .x = record.rect.x, .y = record.rect.y };
        found += 1;
    }
    try testing.expectEqual(count, found);
    return points;
}

test "a line ends at a soft hyphen only where its hyphen fits too (css-text-3 5.4)" {
    // The testing font draws the soft hyphen 8 wide. In 48, "a bbb" and
    // the soft hyphen fill the first row and leave the hyphen no room, so
    // the row ends after "a", and "bbb" starts the second.
    const wrapped = try pointsOf(2, Prose, "a bbb\u{ad}cc", ".p { width: 48px; hyphens: manual }");
    try testing.expectEqual(geometry.Point{ .x = 0, .y = 16 }, wrapped[1]);
    // In 56 the hyphen fits, and "bbb" stays on the first row.
    const fitted = try pointsOf(2, Prose, "a bbb\u{ad}cc", ".p { width: 56px; hyphens: manual }");
    try testing.expectEqual(geometry.Point{ .x = 16, .y = 0 }, fitted[1]);
    // With no hyphen to show, the row ends at the soft hyphen in 48.
    const bare = try pointsOf(2, Prose, "a bbb\u{ad}cc", ".p { width: 48px; white-space: normal }");
    try testing.expectEqual(geometry.Point{ .x = 16, .y = 0 }, bare[1]);
}

test "a line whose hyphen does not fit beside a float moves below the float (CSS 2.2 9.5)" {
    // Beside the float, 16 wide and 40 high, a row has 32 of the 48. "aa",
    // the soft hyphen and the hyphen fill the first. "bbb" and the soft
    // hyphen fill the second and leave the hyphen no room, and the row has
    // nowhere else to end, so it moves below the float, where "bbb" and
    // "cc" fit the 48 together. The first "b" is the fifth glyph, after
    // the first row's hyphen.
    const beside = try pointsOf(5, Beside, "aa\u{ad}bbb\u{ad}cc", ".p { width: 48px; hyphens: manual }");
    try testing.expectEqual(geometry.Point{ .x = 16, .y = 0 }, beside[0]);
    try testing.expectEqual(geometry.Point{ .x = 40, .y = 0 }, beside[3]);
    try testing.expectEqual(geometry.Point{ .x = 0, .y = 40 }, beside[4]);
}

/// A view of one paragraph of class `p` that holds `words` in an inline
/// box, and "dd" after the box.
const Boxed = struct {
    pub const Props = Prose.Props;

    pub fn render(_: *Boxed, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .classes = classes(&.{"p"}) }, .{});
        defer ui.closeParagraph(p);
        const span = ui.open(.{});
        ui.write(props.words, .{});
        ui.close(span);
        ui.write("dd", .{});
    }
};

test "the spaces at the end of a line hang though an inline box ends after them (css-text-4 4.3.2)" {
    // "aa bb cc" is 64 of the 72, and the three spaces after it hang, so
    // the row holds it, and justified, each of its two spaces takes 4 more:
    // the first "c" stands at 56, and "dd" starts the second row.
    const sheet = ".p { width: 72px; white-space: pre-wrap; text-align: justify }";
    const boxed = try pointsOf(8, Boxed, "aa bb cc   ", sheet);
    try testing.expectEqual(geometry.Point{ .x = 56, .y = 0 }, boxed[4]);
    try testing.expectEqual(geometry.Point{ .x = 0, .y = 16 }, boxed[6]);
    // As with no box around them.
    const plain = try pointsOf(8, Prose, "aa bb cc   dd", sheet);
    try testing.expectEqual(boxed, plain);
}

test "the spaces at the end of a line take room where their text keeps them and does not wrap (css-text-4 4.3.2)" {
    // "bb" and its two spaces are the only row of 40. Under `pre` the
    // spaces are content, so the row is 32 wide and starts at 8 when it is
    // aligned to the right.
    const sheet = ".p { width: 40px; text-align: right }\n";
    const kept = try pointsOf(1, Prose, "bb  ", sheet ++ ".p { white-space: pre }");
    try testing.expectEqual(geometry.Point{ .x = 8, .y = 0 }, kept[0]);
    // Under `pre-wrap` the spaces before a wrap hang, and "bb" starts at
    // 24, with "cc" on the next row.
    const hung = try pointsOf(1, Prose, "bb  cc", sheet ++ ".p { white-space: pre-wrap }");
    try testing.expectEqual(geometry.Point{ .x = 24, .y = 0 }, hung[0]);
    // Before the end of the block, which is a forced break, they hang only
    // where they do not fit, and here they fit.
    const held = try pointsOf(1, Prose, "bb  ", sheet ++ ".p { white-space: pre-wrap }");
    try testing.expectEqual(geometry.Point{ .x = 8, .y = 0 }, held[0]);
}

/// Two blocks of class `inner` inside a block of class `outer`, each
/// holding `words`, and a third holding "ff".
fn nested(comptime words: []const u8) Element {
    return comptime .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("first"), .classes = classes(&.{"inner"}) }, .text = words },
        .{ .box = .{ .id = .named("second"), .classes = classes(&.{"inner"}) }, .text = words },
        .{ .box = .{ .id = .named("third"), .classes = classes(&.{"inner"}) }, .text = "ff" },
    } };
}

test "text-overflow acts on the lines of its own block, and not on those of a block inside it" {
    const root = nested("aaa bbb ccc");
    // The inner blocks set no property of the wrapping, so they take the
    // outer block's `white-space` and not its `text-overflow`.
    var window = try examples.open(&root, ".outer, .inner { display: block; font-size: 16px; width: 40px; overflow: hidden }\n.outer { white-space: nowrap; text-overflow: ellipsis }");
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var end: f32 = 0;
    for (records) |record| {
        if (record.kind == .glyph) end = @max(end, record.rect.x + record.rect.w);
    }
    // The inner blocks' rows run on past 40, where a clip cuts them.
    try testing.expect(end > 40);
}

test "text-overflow has no effect on a block whose overflow is visible" {
    try testing.expect(try glyphsEnd("aaa bbb ccc", ".p { width: 40px; white-space: nowrap; text-overflow: ellipsis }") > 40);
    try testing.expect(try glyphsEnd("aaa bbb ccc", ".p { width: 40px; white-space: nowrap; overflow: clip; text-overflow: ellipsis }") <= 40);
}

test "text-overflow: inherit takes the value of a parent whose own overflow is visible" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"outer"}) }, .children = &.{page("aaa bbb ccc")} };
    const sheet = block ++ ".outer { display: block; text-overflow: ellipsis }\n.p { width: 40px; white-space: nowrap; overflow: hidden";
    try testing.expect(try glyphsEndIn(&root, sheet ++ " }") > 40);
    try testing.expect(try glyphsEndIn(&root, sheet ++ "; text-overflow: inherit }") <= 40);
}

test "the lines of an anonymous block take the text-overflow of its block container, and those of an anonymous flex item do not" {
    const anonymous: Element = .{ .box = .{ .tag = tree.anonymous, .display = .block }, .text = "aaa bbb ccc" };
    const root: Element = .{ .box = .{ .classes = classes(&.{"p"}) }, .children = &.{anonymous} };
    const sheet = ".p { font-size: 16px; width: 40px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis";
    try testing.expect(try glyphsEndIn(&root, sheet ++ "; display: block }") <= 40);
    try testing.expect(try glyphsEndIn(&root, sheet ++ "; display: flex }") > 40);
}

test "line-clamp counts the rows of the blocks inside its block together" {
    // "aa bb" is two rows of 16, so the first block shows both, the second
    // the one left, and the third none.
    const root = nested("aa bb");
    var window = try examples.open(&root, ".outer, .inner { display: block; font-size: 16px; width: 16px; white-space: normal }\n.outer { line-clamp: 3 }");
    defer window.deinit();
    try testing.expectEqual(32, textRect(&window, .named("first")).h);
    try testing.expectEqual(16, textRect(&window, .named("second")).h);
    try testing.expectEqual(0, textRect(&window, .named("third")).h);
    try testing.expectEqual(48, window.core.views.items(.tape)[Core.root].nodes.items(.rect)[examples.find(&window, .named("outer"))].h);
}

/// A view of one element of class `p` holding "aa bb cc dd ee", which
/// declares that it shows at most `max_lines` rows, inside an element of
/// class `outer`.
const Limited = struct {
    pub const Props = struct { max_lines: u32 };

    pub fn render(_: *Limited, ui: *Ui, props: Props) !void {
        const outer = ui.open(.{ .classes = classes(&.{"outer"}) });
        defer ui.close(outer);
        const p = ui.open(.{ .id = .named("p"), .classes = classes(&.{"p"}) });
        defer ui.close(p);
        ui.write("aa bb cc dd ee", .{ .wrap = .words, .max_lines = props.max_lines });
    }
};

/// How many rows of 16 the text of `Limited` shows, with `max_lines`
/// and styled by `sheet`.
fn limitedRows(max_lines: u32, comptime sheet: []const u8) !f32 {
    var window: TestWindow = try .init(testing.allocator, testing.io, Limited, .{ .max_lines = max_lines }, .{ .sheet = ".outer, .p { display: block; font-size: 16px; width: 16px }\n" ++ sheet });
    defer window.deinit();
    try window.frame();
    return textRect(&window, .named("p")).h / 16;
}

test "a text's own max_lines ranks over a normal line-clamp of its block, and under an important one" {
    try testing.expectEqual(4, try limitedRows(4, ".p { line-clamp: 2 }"));
    try testing.expectEqual(2, try limitedRows(4, ".p { line-clamp: 2 !important }"));
    try testing.expectEqual(1, try limitedRows(1, ".p { line-clamp: 3 }"));
}

test "a clamp of a block around a text and the text's own max_lines both hold, and the fewer rows show" {
    try testing.expectEqual(2, try limitedRows(2, ".outer { line-clamp: 3 }"));
    try testing.expectEqual(3, try limitedRows(4, ".outer { line-clamp: 3 }"));
}

test "a flex item of a column that aligns its items to the start fits the column, and a text in it wraps" {
    // "aa bb cc" is 64 wide, so in a column 40 wide it wraps to two rows of
    // 16, where an item as wide as its widest row would keep one. The item
    // shrinks, as CSS's flex items do from the start, which lays the column
    // out as a flexbox.
    const root: Element = .{ .box = .{ .classes = classes(&.{"column"}) }, .children = &.{
        .{ .box = .{ .id = .named("item"), .classes = classes(&.{"item"}) }, .text = "aa bb cc" },
    } };
    var window = try examples.open(&root, ".column { display: flex; flex-direction: column; align-items: flex-start; width: 40px; font-size: 16px }\n.item { white-space: normal; flex-shrink: 1 }");
    defer window.deinit();
    try testing.expectEqual(40, window.core.views.items(.tape)[Core.root].nodes.items(.rect)[examples.find(&window, .named("item"))].w);
    try testing.expectEqual(32, textRect(&window, .named("item")).h);
}
