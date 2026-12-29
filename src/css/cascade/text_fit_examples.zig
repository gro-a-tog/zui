//! `text-fit` (css-text-5 §1.1), as tests of what a user of zui sees: paragraphs
//! declared in a window on the testing backend, styled by a sheet read at run
//! time, and the lines that layout gave them. The testing font makes every
//! glyph half as wide as the font size, 5 pixels at 10, with an ascent of three
//! quarters of it, so each test works its numbers out by hand.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const inline_layout = @import("../../layout/inline.zig");
const Kept = inline_layout.Kept;
const Record = @import("../../scene.zig").Record;
const style = @import("../../style.zig");
const TestWindow = @import("../../testing.zig").Window;
const text = @import("../../text.zig");
const text_element = @import("../../text/element.zig");
const Ui = @import("../../Ui.zig");
const Core = @import("../../Window.zig");
const examples = @import("examples.zig");
const classes = examples.classes;

const para = classes(&.{"p"});

/// A view whose body is `body`, in a paragraph of class `p` in a column.
fn Page(comptime body: fn (ui: *Ui) void) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const column = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column);
            const p = ui.openParagraph(.{ .id = .named("p"), .classes = para }, .{});
            defer ui.closeParagraph(p);
            body(ui);
        }
    };
}

/// A body of `words` alone.
fn wordsOf(comptime words: []const u8) fn (ui: *Ui) void {
    return struct {
        fn body(ui: *Ui) void {
            ui.write(words, .{});
        }
    }.body;
}

/// What every page sets first.
const block = ".column { display: block } .p { display: block; font-size: 10px }\n";

fn openIn(gpa: Allocator, comptime body: fn (ui: *Ui) void, comptime sheet: []const u8) !TestWindow {
    var window: TestWindow = try .init(gpa, testing.io, Page(body), .{}, .{ .sheet = block ++ sheet, .size = .{ .w = 400, .h = 300 } });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn open(comptime body: fn (ui: *Ui) void, comptime sheet: []const u8) !TestWindow {
    return openIn(testing.allocator, body, sheet);
}

fn keptOf(window: *TestWindow) *Kept {
    return &window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[0];
}

/// Checks that the lines of `window`'s paragraph start at the bytes `starts` and
/// hold content of `widths`.
fn expectLines(window: *TestWindow, starts: []const u32, widths: []const f32) !void {
    const kept = keptOf(window);
    const lines = kept.lines.lines.items;
    try testing.expectEqual(starts.len, lines.len);
    for (lines, starts, widths) |line, start, width| {
        try testing.expectEqual(start, kept.shaped.glyphs.items[line.first].cluster);
        // A font size rounds down to a 64th of a pixel.
        try testing.expectApproxEqAbs(width - 0.05, line.width, 0.06);
    }
}

/// The font size of the glyph at byte `offset`, by its advance.
fn sizeAt(window: *TestWindow, offset: u32) f32 {
    for (keptOf(window).shaped.glyphs.items) |glyph| {
        if (glyph.cluster == offset) return glyph.advance * 2;
    }
    unreachable;
}

test "text-fit inherits, and a value that is no text-fit is dropped" {
    const Fit = style.text_spacing.Fit;
    inline for ([_]struct { []const u8, Fit }{
        .{ "none", .none },
        .{ "grow", .{ .kind = .grow } },
        .{ "grow consistent", .{ .kind = .grow } },
        .{ "shrink per-line", .{ .kind = .shrink, .lines = .per_line } },
        .{ "grow per-line-all 150%", .{ .kind = .grow, .lines = .per_line_all, .limit = 1.5 } },
        .{ "shrink 40%", .{ .kind = .shrink, .limit = 0.4 } },
        .{ "150% grow", .none },
        .{ "grow 150% per-line", .none },
        .{ "per-line", .none },
        .{ "grow 1.5", .none },
        .{ "grow shrink", .none },
    }) |case| {
        const root: examples.Element = .{ .box = .{ .id = .named("outer"), .classes = classes(&.{"outer"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner") }, .text = "a" },
        } };
        var window = try examples.open(&root, ".outer { text-fit: " ++ case[0] ++ " }");
        defer window.deinit();
        errdefer std.debug.print("text-fit: {s}\n", .{case[0]});
        try testing.expectEqual(case[1], window.core.groups.spacingOf(examples.inherited(&window, .named("inner")).spacing).fit);
    }
}

test "text-fit: grow scales every line by the factor that fills the widest, and moves no break (css-text-5 §1.1)" {
    // "aaaa bbbb" is 45 wide in 60, and "cccc dd" 35.
    var window = try open(wordsOf("aaaa bbbb cccc dd"), ".p { width: 60px; text-fit: grow }");
    defer window.deinit();
    try expectLines(&window, &.{ 0, 10 }, &.{ 60, 35.0 * 4.0 / 3.0 });
    const kept = keptOf(&window);
    // The boxes of the lines grow with their font: 13.33 pixels round to an
    // ascent of 10 and a descent of 3.
    try testing.expectEqual(13, kept.lines.lines.items[0].height);
    try testing.expectEqual(26, examples.rect(&window, .named("p")).h);
}

test "text-fit: per-line leaves the last line and one that a forced break ends, and per-line-all does not" {
    const words = "aaaa bbbb cccc\ndd";
    const sheet = ".p { width: 60px; white-space: pre-line; text-fit: grow ";
    var window = try open(wordsOf(words), sheet ++ "per-line }");
    defer window.deinit();
    try expectLines(&window, &.{ 0, 10, 15 }, &.{ 60, 20, 10 });
    try testing.expectEqual(10, sizeAt(&window, 15));
    var all = try open(wordsOf(words), sheet ++ "per-line-all }");
    defer all.deinit();
    try expectLines(&all, &.{ 0, 10, 15 }, &.{ 60, 60, 60 });
    try testing.expectApproxEqAbs(60, sizeAt(&all, 15), 0.01);
    // Each line has the height of its own font.
    try testing.expectEqual(60, keptOf(&all).lines.lines.items[2].height);
}

test "text-fit: shrink scales lines that are too wide down to its limit (css-text-5 §1.1)" {
    var window = try open(wordsOf("aaaaaaaaaaaaaaaa\nbbbb"), ".p { width: 60px; white-space: pre; text-fit: shrink }");
    defer window.deinit();
    try expectLines(&window, &.{ 0, 17 }, &.{ 60, 15 });
    var limited = try open(wordsOf("aaaaaaaaaaaaaaaa\nbbbb"), ".p { width: 60px; white-space: pre; text-fit: shrink per-line 90% }");
    defer limited.deinit();
    // A forced break ends the first line, which `per-line` leaves.
    try expectLines(&limited, &.{ 0, 17 }, &.{ 80, 20 });
    var all = try open(wordsOf("aaaaaaaaaaaaaaaa\nbbbb"), ".p { width: 60px; white-space: pre; text-fit: shrink per-line-all 90% }");
    defer all.deinit();
    try expectLines(&all, &.{ 0, 17 }, &.{ 72, 20 });
}

test "lengths, atomic inlines and the edges of inline boxes keep their size, and the text beside them fills the line (css-text-5 §1.1.1)" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.write("aa", .{});
            const inner = ui.open(.{ .classes = classes(&.{"inner"}) });
            ui.write("bb", .{});
            ui.close(inner);
            ui.close(ui.open(.{ .classes = classes(&.{"atomic"}) }));
        }
    };
    // 20 pixels of text, 4 of letter spacing, 6 of padding, a box of 10, and an
    // indent of 8 in 128 leave a factor of 5.
    var window = try open(Body.body, ".p { width: 128px; letter-spacing: 1px; text-indent: 8px; text-fit: grow } .inner { padding: 0 3px } .atomic { display: inline-block; width: 10px; height: 10px }");
    defer window.deinit();
    const kept = keptOf(&window);
    try testing.expectApproxEqAbs(120, kept.lines.lines.items[0].width, 0.02);
    try testing.expectApproxEqAbs(26, kept.shaped.glyphs.items[0].advance, 0.02);
    // The inline box is as tall as its own scaled font, whose ascent and
    // descent round to 38 and 13.
    try testing.expectEqual(51, kept.shaped.boxes.items[1].ascent + kept.shaped.boxes.items[1].descent);
    try testing.expectEqual(3, kept.shaped.boxes.items[1].padding.left);
}

test "a line height that is a number or normal scales with the text, and a length or a percentage does not (css-text-5 §1.1)" {
    inline for (.{ .{ "2", 60 }, .{ "normal", 31 }, .{ "20px", 20 }, .{ "200%", 20 } }) |case| {
        var window = try open(wordsOf("aaaa"), ".p { width: 60px; text-fit: grow; line-height: " ++ case[0] ++ " }");
        defer window.deinit();
        try testing.expectEqual(case[1], keptOf(&window).lines.size.h);
    }
}

test "a float among the lines turns text-fit off (css-text-5 §1.1)" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
            ui.write("aaaa", .{});
        }
    };
    var window = try open(Body.body, ".p { width: 60px; text-fit: grow } .float { float: left; width: 10px; height: 10px }");
    defer window.deinit();
    try testing.expectEqual(10, sizeAt(&window, keptOf(&window).shaped.glyphs.items[1].cluster));
}

test "lines beside a float that comes keep their size, and fit again once it goes (css-text-5 §1.1)" {
    const Beside = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const column = ui.open(.{ .classes = classes(&.{"column"}) });
            defer ui.close(column);
            ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
            const p = ui.openParagraph(.{ .classes = para }, .{});
            defer ui.closeParagraph(p);
            ui.write("aaaa", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Beside, .{}, .{ .sheet = block ++
        \\.column { width: 60px; height: 100px }
        \\.p { text-fit: grow }
        \\.float { display: none; float: left; width: 10px; height: 10px }
        \\.column:hover .float { display: block }
    , .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    try testing.expectApproxEqAbs(30, sizeAt(&window, 0), 0.02);
    for ([_]f32{ 50, 200 }, [_]f32{ 10, 30 }) |x, size| {
        try window.dispatch(.{ .pointer_move = .{ .x = x, .y = 50 } });
        try window.frame();
        try testing.expectApproxEqAbs(size, sizeAt(&window, 0), 0.02);
    }
}

test "a paragraph as wide as its content keeps its size, and one that takes another width fits it" {
    var window = try open(wordsOf("aaaa"), ".p { width: max-content; text-fit: grow }");
    defer window.deinit();
    try expectLines(&window, &.{0}, &.{20});
    try testing.expectEqual(20, examples.rect(&window, .named("p")).w);
    try window.setSheet(block ++ ".column { width: 100% } .p { width: 100%; text-fit: grow }", null);
    try window.frame();
    try expectLines(&window, &.{0}, &.{400});
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 200, .h = 300 }, .scale = 1 } });
    try window.frame();
    try expectLines(&window, &.{0}, &.{200});
    // It has its own size again under a sheet that does not scale it.
    try window.setSheet(block ++ ".column { width: 100% } .p { width: 100% }", null);
    try window.frame();
    try expectLines(&window, &.{0}, &.{20});
}

test "a clamp's ellipsis scales with the last line, which it fills (css-overflow-4 §5, css-text-5 §1.1)" {
    // "bbbb" and the ellipsis are 25 wide in 40.
    var window = try open(wordsOf("aaaaaaaa bbbb cccc dddd"), ".p { width: 42px; line-clamp: 2; text-fit: grow per-line-all }");
    defer window.deinit();
    const kept = keptOf(&window);
    try testing.expectEqual(2, kept.lines.lines.items.len);
    const line = kept.lines.lines.items[1];
    try testing.expectEqual(.ellipsis, line.mark);
    try testing.expectApproxEqAbs(42, line.width, 0.02);
    const size = sizeAt(&window, 9);
    try testing.expect(size > 10);
    try testing.expectEqual(text.GlyphKey.sizeFromPixels(size), kept.marks.size);
    // The words that the ellipsis replaced stay away.
    try testing.expectEqual(13, kept.shaped.glyphs.items[line.end - 1].cluster + 1);
}

test "a hyphen scales with the line it ends (css-text-4 §5.3)" {
    var window = try open(wordsOf("aaaa\u{ad}bbbb"), ".p { width: 36px; hyphens: manual; text-fit: grow per-line-all }");
    defer window.deinit();
    const kept = keptOf(&window);
    try testing.expectEqual(.hyphen, kept.lines.lines.items[0].mark);
    // Four letters, the soft hyphen, which the testing font draws, and the
    // hyphen are 6 wide each in 36.
    try testing.expectApproxEqAbs(12, sizeAt(&window, 0), 0.02);
    try testing.expectApproxEqAbs(36, kept.lines.lines.items[0].width, 0.02);
    try testing.expectEqual(text.GlyphKey.sizeFromPixels(12), kept.marks.own_hyphens.items[0].size);
}

test "the stops of a tab scale with its line (css-text-3 §4.2)" {
    // A stop every 4 spaces is at 20, so the line is 30 wide in 60.
    var window = try open(wordsOf("a\tbb"), ".p { width: 60px; white-space: pre; tab-size: 4; text-fit: grow }");
    defer window.deinit();
    try expectLines(&window, &.{0}, &.{60});
    try testing.expectApproxEqAbs(40, keptOf(&window).shaped.glyphs.items[2].x, 0.02);
}

test "text-box-trim cuts the lines to the edges of their scaled fonts (css-inline-3 §5.3)" {
    var window = try open(wordsOf("aa bbbb"), ".p { width: 20px; line-height: 2; text-box: trim-both text; text-fit: grow per-line-all }");
    defer window.deinit();
    const kept = keptOf(&window);
    // "aa" is 20 pixels high in 40, and "bbbb" 11 in 20, whose ascent and
    // descent round to 8 and 3 with 4.5 around them.
    try testing.expectEqual(-10, kept.lines.lines.items[0].top);
    try testing.expectEqual(60 - 10 - 4.5, kept.lines.size.h);
}

test "a first line in a size of its own scales from that size, and breaks where it breaks alone (css-pseudo-4 §2.1)" {
    // At 20 pixels "aaaa" is 40 wide and leaves "bbbb" to the next line.
    var window = try open(wordsOf("aaaa bbbb cc dd"), ".p { width: 60px; text-fit: grow per-line-all } .p::first-line { font-size: 20px }");
    defer window.deinit();
    try expectLines(&window, &.{ 0, 5 }, &.{ 60, 60 });
    try testing.expectApproxEqAbs(30, sizeAt(&window, 0), 0.02);
    try testing.expectApproxEqAbs(12, sizeAt(&window, 5), 0.02);
}

test "a pointer finds the text of a scaled line where it is drawn" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.write("aaaa ", .{});
            const inner = ui.open(.{ .id = .named("inner"), .classes = classes(&.{"inner"}) });
            ui.write("bb", .{});
            ui.close(inner);
        }
    };
    var window = try open(Body.body, ".p { width: 20px; text-fit: grow per-line-all } .inner:hover { color: #ff0000 }");
    defer window.deinit();
    // "bb" is 20 wide on the second line, 20 high under one of 11.
    const rect = examples.rect(&window, .named("inner"));
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 11, .w = 20, .h = 20 }, rect);
    try window.dispatch(.{ .pointer_move = .{ .x = 18, .y = 28 } });
    try window.frame();
    try testing.expectEqual(2, try countGlyphs(&window, .rgb(0xff0000)));
}

/// The records of `window`'s last frame, which the caller frees. The renderer
/// points to the scene it was handed, where the window stood before `open`
/// returned it.
fn recordsOf(window: *TestWindow) ![]Record {
    window.renderer.scene = &window.core.scene;
    return window.renderer.records(testing.allocator);
}

/// How many glyph records of `window`'s last frame are in `color`.
fn countGlyphs(window: *TestWindow, color: geometry.Color) !usize {
    const records = try recordsOf(window);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| count += @intFromBool(record.kind == .glyph and std.meta.eql(record.color, color));
    return count;
}

test "a line that shrinks is no taller than its text, with an empty box on it (css-inline-3 §2.1)" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.write("aaaaaaaa", .{});
            ui.close(ui.open(.{ .classes = classes(&.{"empty"}) }));
        }
    };
    var window = try open(Body.body, ".p { width: 20px; text-fit: shrink } .empty { padding: 0 }");
    defer window.deinit();
    try testing.expectEqual(5, keptOf(&window).lines.size.h);
}

test "a base scales with its line, and the annotation over it keeps its size (css-ruby-1 §4)" {
    const Body = struct {
        fn body(ui: *Ui) void {
            ui.write("aaaaaaaa ", .{});
            const ruby = ui.open(.{ .classes = classes(&.{"ruby"}) });
            defer ui.close(ruby);
            {
                const base = ui.open(.{ .classes = classes(&.{"base"}) });
                defer ui.close(base);
                ui.write("bbbbbbbb", .{});
            }
            const annotation = ui.openParagraph(.{ .classes = classes(&.{"over"}) }, .{});
            defer ui.closeParagraph(annotation);
            ui.write("cc", .{});
        }
    };
    var window = try open(Body.body, ".p { width: 20px; line-height: 1; text-fit: shrink per-line-all } .ruby { display: ruby } .base { display: ruby-base } .over { display: ruby-text; font-size: 4px; line-height: 1 }");
    defer window.deinit();
    const lines = keptOf(&window).lines.lines.items;
    try testing.expectEqual(2, lines.len);
    // Each line is 5 high at half its size, and the second is over it by the
    // annotation.
    try testing.expectEqual(5, lines[0].height);
    try testing.expectApproxEqAbs(5, sizeAt(&window, 9), 0.02);
    try testing.expectEqual(9, lines[1].height);
}

test "counting the lines of a paragraph at a width it was not cut for fits them to that width" {
    var window = try open(wordsOf("aaaa bbbb cccc dd"), ".p { width: 60px; text-fit: grow }");
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[Core.root];
    const anchor = tape.paragraphScratch().?.declared.items[0].node + 1;
    tape.nodes.items(.rect)[anchor].w = 80;
    try testing.expectEqual(2, try text_element.rowsOf(&window.text, testing.allocator, tape, anchor, 1, window.core.frame, true));
    // "aaaa bbbb cccc" is 70 wide, and "dd" 10.
    try expectLines(&window, &.{ 0, 15 }, &.{ 80, 80.0 / 7.0 });
}

/// A paragraph with an inline box of class `inner` on its line, 20 pixels wide at
/// 10 pixels.
fn boxed(ui: *Ui) void {
    ui.write("aa", .{});
    const inner = ui.open(.{ .classes = classes(&.{"inner"}) });
    defer ui.close(inner);
    ui.write("bb", .{});
}

test "a line at twice its size draws what a font of twice the size does" {
    inline for ([_]struct { (fn (ui: *Ui) void), []const u8 }{
        // The thickness and the place of a line under the text.
        .{ boxed, ".p { width: 40px; text-decoration: underline }" },
        .{ boxed, ".p { width: 40px } .inner { text-decoration: line-through }" },
        // The edges of an inline box, and those its own `text-box-trim` cuts.
        .{ boxed, ".p { width: 40px } .inner { background: #ff0000 }" },
        .{ boxed, ".p { width: 40px } .inner { background: #ff0000; text-box: trim-both ex alphabetic }" },
        .{ boxed, ".p { width: 80px } .p::first-line { font-size: 2em } .inner { background: #ff0000; text-box: trim-both ex alphabetic }" },
        // A baseline of the other kind than that of the line around it.
        .{ boxed, ".p { height: 40px; writing-mode: vertical-rl } .inner { text-orientation: sideways }" },
        .{ boxed, ".p { height: 40px; writing-mode: vertical-rl } .inner { background: #ff0000; text-orientation: sideways; text-box: trim-start ex alphabetic }" },
        // The lines at both edges of each column.
        .{ wordsOf("aaaa bbbb"), ".column { columns: 2; column-gap: 0; width: 80px; text-box: trim-both ex alphabetic } .p { line-height: 2; orphans: 1; widows: 1 }" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[1]});
        inline for (.{ "grow", "grow per-line-all" }) |fit| {
            var fitted = try open(case[0], case[1] ++ " .p { text-fit: " ++ fit ++ " }");
            defer fitted.deinit();
            var large = try open(case[0], case[1] ++ " .p { font-size: 20px }");
            defer large.deinit();
            const found = try recordsOf(&fitted);
            defer testing.allocator.free(found);
            const expected = try recordsOf(&large);
            defer testing.allocator.free(expected);
            try testing.expectEqual(expected.len, found.len);
            for (expected, found) |want, record| {
                try testing.expectEqual(want.kind, record.kind);
                try testing.expectEqual(want.rect, record.rect);
            }
        }
    }
}

test "each line of a decoration is as thick as the font of its text (css-text-decor-4 §2.4)" {
    var window = try open(wordsOf("aa\nbbbbbbbb"), ".p { width: 40px; white-space: pre-line; text-decoration: underline #ff0000; text-fit: grow per-line-all }");
    defer window.deinit();
    const records = try recordsOf(&window);
    defer testing.allocator.free(records);
    var heights: [2]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .quad or !std.meta.eql(record.color, geometry.Color.rgb(0xff0000))) continue;
        heights[count] = record.rect.h;
        count += 1;
    }
    // A sixteenth of 40 pixels, and of 10.
    try testing.expectEqual(2, count);
    try testing.expectEqual([2]f32{ 3, 1 }, heights);
}

test "a warm frame of a paragraph that text-fit scales allocates nothing and shapes nothing" {
    inline for (.{ "grow", "grow per-line-all", "shrink" }) |fit| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window = try openIn(failing.allocator(), wordsOf("Once upon a time a paragraph ran on and on"), ".p { width: 100px; letter-spacing: 1px; text-fit: " ++ fit ++ " }");
        defer window.deinit();
        // The first render after the first frame grows lists to hold what the
        // render before held, as it does under any sheet.
        window.invalidate();
        try window.frame();
        const kept = keptOf(&window);
        const contents = kept.contents;
        const layouts = kept.layouts;
        for (0..2) |_| {
            const before = failing;
            window.invalidate();
            try window.frame();
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
        try testing.expectEqual(contents, keptOf(&window).contents);
        try testing.expectEqual(layouts, keptOf(&window).layouts);
    }
}

test "a warm frame of a flexible paragraph that text-fit scales, which is measured with no width too, allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try openIn(failing.allocator(), wordsOf("Once upon a time a paragraph ran on and on"), ".column { display: flex; width: 100px } .p { flex: 1; text-fit: grow per-line-all }");
    defer window.deinit();
    window.invalidate();
    try window.frame();
    for (keptOf(&window).lines.lines.items) |line| try testing.expectApproxEqAbs(99.9, line.width, 0.11);
    for (0..2) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
