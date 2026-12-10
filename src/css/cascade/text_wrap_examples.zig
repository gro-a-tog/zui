//! How text wraps, as tests of what a user of zui sees: elements declared
//! in a window on the testing backend, styled by a sheet read at run time,
//! and the rows layout gave their texts. The testing font makes every
//! glyph half as wide as the font size, 8 pixels at the initial 16, and a
//! row as high as the size, so each test works its numbers out by hand.
//! The properties are css-text-4's `white-space` and `text-wrap` with their
//! longhands, css-text-3's `overflow-wrap`, `word-break`, `line-break`,
//! `hyphens`, `text-align-last` and `text-justify`, and css-overflow's
//! `text-overflow` and `line-clamp`.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const classes = examples.classes;
const Element = examples.Element;
const Wrapping = style.text_wrap.Wrapping;

/// The wrapping that the element named `id` hands down to its texts.
fn wrapping(window: *const TestWindow, id: Tape.Id) Wrapping {
    return window.core.groups.spacingOf(examples.inherited(window, id).spacing).wrapping;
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

test "word-wrap is overflow-wrap, and -webkit-line-clamp and max-lines are line-clamp" {
    const root = page("a");
    var window = try examples.open(&root,
        \\.p { word-wrap: break-word; word-break: keep-all; line-break: anywhere; hyphens: none;
        \\  text-align-last: center; text-justify: distribute; text-overflow: ellipsis; -webkit-line-clamp: 2 }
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
    // The text declared no wrap, so its 56 pixels stay on one row in the
    // block's 40.
    try testing.expectEqual(16, textRect(&window, .named("p")).h);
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

/// Where the glyphs of `page(words)` styled by `block` and `sheet` end
/// across, as the renderer's records place them.
fn glyphsEnd(comptime words: []const u8, comptime sheet: []const u8) !f32 {
    const root = page(words);
    var window = try examples.open(&root, block ++ sheet);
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

test "a text whose sheet stops wrapping it goes back to what it declared" {
    const root = page("aaa bbb ccc");
    var window = try examples.open(&root, block ++ ".p { width: 40px; white-space: normal; line-clamp: 2 }");
    defer window.deinit();
    try testing.expectEqual(32, textRect(&window, .named("p")).h);
    try window.setSheet(block ++ ".p { width: 40px }", null);
    try window.frame();
    try testing.expectEqual(16, textRect(&window, .named("p")).h);
    const run = window.core.views.items(.tape)[Core.root].texts.items[0];
    try testing.expectEqual(style.Wrap.none, run.wrap);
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
