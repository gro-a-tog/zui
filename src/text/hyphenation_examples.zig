//! `hyphens: auto` as a user of zui sees it, on the testing backend, whose
//! glyphs are half as wide as the font size and rows as high. American English
//! breaks "hyphenation" as "hy-phen-ation" and "democracy" as "democ-racy",
//! British English the second as "demo-cracy". A build without those patterns
//! skips the tests that need them.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const style = @import("../style.zig");
const TestWindow = @import("../testing.zig").Window;
const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");
const examples = @import("../css/cascade/examples.zig");
const hyphenation = @import("hyphenation.zig");
const classes = examples.classes;

/// An element with the `lang` of `lang`, and inside it an element of class
/// `p` with the `lang` of `own_lang` that holds `words`, as a text or as a
/// paragraph, which holds `rest` too, after an inline box around `words`,
/// where `rest` is set.
const Page = struct {
    pub const Props = struct {
        words: []const u8,
        lang: ?[]const u8 = "en-US",
        own_lang: ?[]const u8 = null,
        is_paragraph: bool = false,
        rest: ?[]const u8 = null,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        var outer_lang: [1]style.Attribute = undefined;
        var inner_lang: [1]style.Attribute = undefined;
        const outer = ui.open(.{ .classes = classes(&.{"outer"}), .attributes = attributesOf(props.lang, &outer_lang) });
        defer ui.close(outer);
        const box: style.Box = .{ .classes = classes(&.{"p"}), .attributes = attributesOf(props.own_lang, &inner_lang) };
        if (!props.is_paragraph) {
            const p = ui.open(box);
            defer ui.close(p);
            ui.write(props.words, .{});
            return;
        }
        const p = ui.openParagraph(box, .{});
        defer ui.closeParagraph(p);
        if (props.rest) |rest| {
            const span = ui.open(.{});
            ui.write(props.words, .{});
            ui.close(span);
            if (rest.len != 0) ui.write(rest, .{});
        } else ui.write(props.words, .{});
    }

    fn attributesOf(lang: ?[]const u8, buffer: *[1]style.Attribute) []const style.Attribute {
        buffer[0] = .{ .name = .named("lang"), .value = lang orelse return &.{} };
        return buffer;
    }
};

/// What every page sets first: a block, whose text takes its width, and the
/// font size the numbers are worked out for.
const block = ".p { display: block; font-size: 16px; white-space: normal }\n";

/// Where the glyphs of each row of `Page` with `props`, styled by `block`
/// and `sheet`, end across, from the first row down, as the renderer's
/// records place them. A hyphen that a row shows is its last glyph.
fn rowEnds(props: Page.Props, comptime sheet: []const u8, buffer: *[16]f32) ![]const f32 {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, props, .{ .sheet = block ++ sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var tops: [16]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        const row = for (tops[0..count], 0..) |top, index| {
            if (top == record.rect.y) break index;
        } else new: {
            tops[count] = record.rect.y;
            buffer[count] = 0;
            count += 1;
            break :new count - 1;
        };
        buffer[row] = @max(buffer[row], record.rect.x + record.rect.w);
    }
    for (tops[1..count], tops[0 .. count - 1]) |top, above| try testing.expect(top > above);
    return buffer[0..count];
}

/// Whether the build holds the patterns of American and of British
/// English, which the tests below break their words by.
fn hasEnglish() bool {
    const american: hyphenation.Language = .of("en-US");
    const british: hyphenation.Language = .of("en-GB");
    return american != .none and british != .none and american != british;
}

test "hyphens: auto breaks a word where the patterns of its language allow, and shows a hyphen there" {
    if (!hasEnglish()) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    inline for (.{ false, true }) |is_paragraph| {
        const page: Page.Props = .{ .words = "hyphenation", .is_paragraph = is_paragraph };
        // In 56, "hyphen" and its hyphen fill the first row.
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 56px; hyphens: auto }", &buffer));
        // In 48 the hyphen after "hyphen" has no room, so the row ends
        // at "hy-", and "phen-" fills the next.
        try testing.expectEqualSlices(f32, &.{ 24, 40, 40 }, try rowEnds(page, ".p { width: 48px; hyphens: auto }", &buffer));
        try testing.expectEqualSlices(f32, &.{88}, try rowEnds(page, ".p { width: 56px; hyphens: manual }", &buffer));
        try testing.expectEqualSlices(f32, &.{88}, try rowEnds(page, ".p { width: 56px; hyphens: none }", &buffer));
        try testing.expectEqualSlices(f32, &.{88}, try rowEnds(page, ".p { width: 88px; hyphens: auto }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 56px } .outer { hyphens: auto }", &buffer));
    }
}

test "a text breaks by the patterns of the nearest lang around it, and by none without one" {
    if (!hasEnglish()) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    const sheet = ".p { width: 56px; hyphens: auto }";
    inline for (.{ false, true }) |is_paragraph| {
        // "democ-racy" in American English, "demo-cracy" in British.
        try testing.expectEqualSlices(f32, &.{ 48, 32 }, try rowEnds(.{ .words = "democracy", .is_paragraph = is_paragraph }, sheet, &buffer));
        try testing.expectEqualSlices(f32, &.{ 40, 40 }, try rowEnds(.{ .words = "democracy", .lang = "en-GB", .is_paragraph = is_paragraph }, sheet, &buffer));
        // A tag in another case, and one with a region that no patterns
        // are filed under, find the language's patterns.
        try testing.expectEqualSlices(f32, &.{ 40, 40 }, try rowEnds(.{ .words = "democracy", .lang = "EN-gb", .is_paragraph = is_paragraph }, sheet, &buffer));
        try testing.expectEqualSlices(f32, &.{ 48, 32 }, try rowEnds(.{ .words = "democracy", .lang = "en-AU", .is_paragraph = is_paragraph }, sheet, &buffer));
        // The element's own `lang` is nearer than the one around it.
        try testing.expectEqualSlices(f32, &.{ 40, 40 }, try rowEnds(.{ .words = "democracy", .own_lang = "en-GB", .is_paragraph = is_paragraph }, sheet, &buffer));
        try testing.expectEqualSlices(f32, &.{ 40, 40 }, try rowEnds(.{ .words = "democracy", .own_lang = "en-GB", .is_paragraph = is_paragraph }, ".p { width: 56px } .outer { hyphens: auto }", &buffer));
        // No `lang`, an empty one, and a language the build holds no
        // patterns for break the word nowhere.
        try testing.expectEqualSlices(f32, &.{72}, try rowEnds(.{ .words = "democracy", .lang = null, .is_paragraph = is_paragraph }, sheet, &buffer));
        try testing.expectEqualSlices(f32, &.{72}, try rowEnds(.{ .words = "democracy", .own_lang = "", .is_paragraph = is_paragraph }, sheet, &buffer));
        try testing.expectEqualSlices(f32, &.{72}, try rowEnds(.{ .words = "democracy", .lang = "zxx", .is_paragraph = is_paragraph }, sheet, &buffer));
    }
}

test "a word with a soft hyphen breaks only at the soft hyphen under hyphens: auto" {
    if (!hasEnglish()) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    const sheet = ".p { width: 80px; hyphens: auto }";
    inline for (.{ false, true }) |is_paragraph| {
        // Alone, "fragilistic" breaks as "frag-ilis-tic", and "fragilis-"
        // fits the 80.
        try testing.expectEqualSlices(f32, &.{ 72, 24 }, try rowEnds(.{ .words = "fragilistic", .is_paragraph = is_paragraph }, sheet, &buffer));
        // With a soft hyphen after it, 8 wide, the word breaks there and nowhere
        // else, though the row then passes the 80.
        try testing.expectEqualSlices(f32, &.{ 104, 56 }, try rowEnds(.{ .words = "fragilistic\u{ad}expiali", .is_paragraph = is_paragraph }, sheet, &buffer));
    }
}

test "hyphenate-limit-chars sets the fewest letters of a word that breaks and of each side of a break" {
    if (!hasEnglish()) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    inline for (.{ false, true }) |is_paragraph| {
        const page: Page.Props = .{ .words = "hyphenation", .is_paragraph = is_paragraph };
        // The word has eleven letters, so a limit of twelve keeps it
        // whole and one of eleven breaks it.
        try testing.expectEqualSlices(f32, &.{88}, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-limit-chars: 12 }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-limit-chars: 11 }", &buffer));
        // Three letters before a break leave "hy-" out, so in 48 the row
        // ends at "hyphen-", which passes it.
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 48px; hyphens: auto; hyphenate-limit-chars: auto 3 }", &buffer));
        // Six letters after a break leave "hyphen-" out.
        try testing.expectEqualSlices(f32, &.{ 24, 72 }, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-limit-chars: auto auto 6 }", &buffer));
        try testing.expectEqualSlices(f32, &.{88}, try rowEnds(page, ".p { width: 56px; hyphens: auto } .outer { hyphenate-limit-chars: 12 }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-limit-chars: auto } .outer { hyphenate-limit-chars: 12 }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-limit-chars: 1.2 }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-limit-chars: 12 1 2 3 }", &buffer));
        try testing.expectEqualSlices(f32, &.{88}, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-limit-chars: 12 !important } .outer .p { hyphenate-limit-chars: 5 }", &buffer));
    }
}

test "hyphenate-character sets the string a row shows where a word breaks" {
    if (!hasEnglish()) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    inline for (.{ false, true }) |is_paragraph| {
        const page: Page.Props = .{ .words = "hyphenation", .is_paragraph = is_paragraph };
        // Two characters take 16 after "hyphen", which fills 64 and does
        // not fit 56, where the row ends at "hy" with them.
        try testing.expectEqualSlices(f32, &.{ 64, 40 }, try rowEnds(page, ".p { width: 64px; hyphens: auto; hyphenate-character: \"==\" }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 32, 48, 40 }, try rowEnds(page, ".p { width: 56px; hyphens: auto; hyphenate-character: \"==\" }", &buffer));
        // An empty string shows nothing and takes no room.
        try testing.expectEqualSlices(f32, &.{ 48, 40 }, try rowEnds(page, ".p { width: 48px; hyphens: auto; hyphenate-character: \"\" }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 64, 40 }, try rowEnds(page, ".p { width: 64px; hyphens: auto } .outer { hyphenate-character: \"==\" }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 64px; hyphens: auto; hyphenate-character: auto } .outer { hyphenate-character: \"==\" }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 64px; hyphens: auto; hyphenate-character: none }", &buffer));
        // A row that ends at a soft hyphen shows it too, under `manual`
        // as under `auto`: "aaa", the soft hyphen and the two characters.
        const soft: Page.Props = .{ .words = "aaa\u{ad}bbb", .is_paragraph = is_paragraph };
        try testing.expectEqualSlices(f32, &.{ 48, 24 }, try rowEnds(soft, ".p { width: 48px; hyphens: manual; hyphenate-character: \"==\" }", &buffer));
    }
}

test "a hyphen stands after the word it breaks where that reads against its line, spaced as the letters of the word (css-text-4 §5.3)" {
    if (!hasEnglish()) return error.SkipZigTest;
    // Each glyph is 8 wide, so "hyphen" ends at 48, or at 60 with its spacing.
    inline for (.{
        .{ ".p { width: 64px }", 48 },
        .{ ".p { width: 64px; direction: rtl }", 48 },
        .{ ".p { width: 80px; letter-spacing: 2px }", 60 },
        .{ ".p { width: 80px; letter-spacing: 2px; direction: rtl }", 60 },
    }, .{ 8, 8, 10, 10 }) |case, advance| {
        for ([_]bool{ false, true }) |is_paragraph| {
            const page: Page.Props = .{ .words = "hyphenation", .is_paragraph = is_paragraph };
            var window: TestWindow = try .init(testing.allocator, testing.io, Page, page, .{ .sheet = block ++ ".p { hyphens: auto; hyphenate-character: \"==\" }" ++ case[0] });
            defer window.deinit();
            try window.frame();
            const records = try window.renderer.records(testing.allocator);
            defer testing.allocator.free(records);
            // The records of a line's hyphen follow those of its letters.
            var first: ?f32 = null;
            var xs: [8]f32 = undefined;
            var count: usize = 0;
            for (records) |record| {
                if (record.kind != .glyph) continue;
                if (first == null) first = record.rect.y;
                if (record.rect.y != first.?) continue;
                xs[count] = record.rect.x;
                count += 1;
            }
            try testing.expectEqual(8, count);
            std.mem.sort(f32, &xs, {}, std.sort.asc(f32));
            try testing.expectEqualSlices(f32, &.{ 0, case[1], case[1] + advance }, &.{ xs[0], xs[6], xs[7] });
        }
    }
}

test "the hyphen of a Hebrew word stands left of it, before the soft hyphen, in a line that reads left to right" {
    for ([_]bool{ false, true }) |is_paragraph| {
        const page: Page.Props = .{ .words = "\u{5d0}\u{5d1}\u{5d2}\u{ad}\u{5d3}\u{5d4}", .is_paragraph = is_paragraph };
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, page, .{ .sheet = block ++ ".p { hyphens: manual; width: 50px; letter-spacing: 2px }" });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var xs: [7]f32 = undefined;
        var count: usize = 0;
        for (records) |record| {
            if (record.kind != .glyph) continue;
            xs[count] = record.rect.x;
            count += 1;
        }
        // The three letters, the soft hyphen, which the stack of the tests
        // draws, the hyphen, and the two letters of the second line.
        try testing.expectEqualSlices(f32, &.{ 30, 20, 10, 40, 0, 10, 0 }, xs[0..count]);
    }
}

test "a hyphen counts in the width of its row, and a word that an inline box cuts breaks as one word" {
    if (!hasEnglish()) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    // With the row justified, the hyphen of "aa hyphen-" stands at the
    // row's end, 88, and the room that is left goes to the space.
    try testing.expectEqualSlices(f32, &.{ 88, 40 }, try rowEnds(.{ .words = "aa hyphenation", .is_paragraph = true }, ".p { width: 88px; hyphens: auto; text-align: justify }", &buffer));
    // "hyphen" in an inline box and "ation" after it are one word, which
    // breaks as "hy-phen-ation": in 32 the first row is "hy-", and "phen-"
    // passes the second.
    try testing.expectEqualSlices(f32, &.{ 24, 40, 40 }, try rowEnds(.{ .words = "hyphen", .rest = "ation", .is_paragraph = true }, ".p { width: 32px; hyphens: auto }", &buffer));
    inline for (.{ false, true }) |is_paragraph| {
        try testing.expectEqualSlices(f32, &.{ 24, 40, 40 }, try rowEnds(.{ .words = "hyphenation", .is_paragraph = is_paragraph }, ".p { width: min-content; hyphens: auto }", &buffer));
    }
}

test "a hyphen has the size, the string and the baseline of the text that it ends (css-text-4 §5.3)" {
    // The span's "a", its soft hyphen and each character of its hyphen are 16
    // wide and 32 high.
    const page: Page.Props = .{ .words = "a\u{ad}", .rest = "bbbbb", .lang = null, .is_paragraph = true };
    // The span is all that the paragraph holds.
    const sole: Page.Props = .{ .words = "a\u{ad}bbbbb", .rest = "", .lang = null, .is_paragraph = true };
    inline for (.{ page, sole, page, page }, .{
        .{ ".p { width: 48px } .p > * { font-size: 32px }", 3 },
        .{ ".p { width: 48px } .p > * { font-size: 32px }", 3 },
        .{ ".p { width: 48px } .p > * { font-size: 32px; vertical-align: super }", 3 },
        .{ ".p { width: 64px } .p > * { font-size: 32px; hyphenate-character: \"==\" }", 4 },
    }) |props, case| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, props, .{ .sheet = block ++ ".p { hyphens: manual }" ++ case[0] });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var rects: [16]geometry.Rect = undefined;
        var count: usize = 0;
        for (records) |record| {
            if (record.kind != .glyph) continue;
            rects[count] = record.rect;
            count += 1;
        }
        try testing.expectEqual(case[1] + 5, count);
        for (rects[1..case[1]], 1..) |rect, i| {
            try testing.expectEqual(geometry.Rect{ .x = @floatFromInt(16 * i), .y = rects[0].y, .w = rects[0].w, .h = rects[0].h }, rect);
        }
    }
}

test "a row ends at a soft hyphen only where its hyphen fits, in a text as in a paragraph" {
    var buffer: [16]f32 = undefined;
    inline for (.{ false, true }) |is_paragraph| {
        // The soft hyphen is 8 wide too, so "aa", a soft hyphen, "aa" and a soft
        // hyphen end at 48, and their hyphen at 56, which does not fit 50. The rows
        // end at each soft hyphen, and "bbbb" takes the third.
        const page: Page.Props = .{ .words = "aa\u{ad}aa\u{ad}bbbb", .lang = null, .is_paragraph = is_paragraph };
        try testing.expectEqualSlices(f32, &.{ 32, 32, 32 }, try rowEnds(page, ".p { width: 50px; hyphens: manual }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 32, 32, 32 }, try rowEnds(page, ".p { width: 50px; hyphens: auto }", &buffer));
        // In 56 the hyphen fits after the second soft hyphen.
        try testing.expectEqualSlices(f32, &.{ 56, 32 }, try rowEnds(page, ".p { width: 56px; hyphens: manual }", &buffer));
    }
}

test "a break by the patterns ranks before one that overflow-wrap makes" {
    if (!hasEnglish()) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    inline for (.{ false, true }) |is_paragraph| {
        const page: Page.Props = .{ .words = "hyphenation", .is_paragraph = is_paragraph };
        // `anywhere` alone fills each row: seven letters, then four.
        try testing.expectEqualSlices(f32, &.{ 56, 32 }, try rowEnds(page, ".p { width: 56px; overflow-wrap: anywhere }", &buffer));
        // With `auto` the row ends at the patterns' place, with a hyphen.
        try testing.expectEqualSlices(f32, &.{ 56, 40 }, try rowEnds(page, ".p { width: 56px; overflow-wrap: anywhere; hyphens: auto }", &buffer));
        // And where no part fits with its hyphen, the word breaks where
        // it must, and no row passes the 16: "hy-" is 24.
        const narrow = try rowEnds(page, ".p { width: 16px; overflow-wrap: anywhere; hyphens: auto }", &buffer);
        try testing.expect(narrow.len >= 6);
        for (narrow) |end| try testing.expect(end <= 16);
    }
}

test "a build with no language breaks hyphens: auto as manual" {
    if (hyphenation.is_enabled) return error.SkipZigTest;
    var buffer: [16]f32 = undefined;
    inline for (.{ false, true }) |is_paragraph| {
        try testing.expectEqualSlices(f32, &.{88}, try rowEnds(.{ .words = "hyphenation", .is_paragraph = is_paragraph }, ".p { width: 56px; hyphens: auto }", &buffer));
        try testing.expectEqualSlices(f32, &.{ 40, 24 }, try rowEnds(.{ .words = "aaa\u{ad}bbb", .is_paragraph = is_paragraph }, ".p { width: 40px; hyphens: auto }", &buffer));
    }
}

test "a warm frame of a hyphenated text allocates nothing" {
    if (!hasEnglish()) return error.SkipZigTest;
    inline for (.{ false, true }) |is_paragraph| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        const page: Page.Props = .{ .words = "A hyphenation is extraordinary, and so is its democracy.", .is_paragraph = is_paragraph };
        var window: TestWindow = try .init(failing.allocator(), testing.io, Page, page, .{ .sheet = block ++ ".p { width: 80px; hyphens: auto; hyphenate-character: \"=\" }" });
        defer window.deinit();
        const cold = failing;
        try window.frame();
        try testing.expect(failing.allocations > cold.allocations);
        // The second frame of any window still grows its lists.
        window.invalidate();
        try window.frame();
        // The body runs again and declares the same text: its line and
        // the breaks the patterns gave are kept.
        for (0..3) |_| {
            const before = failing;
            window.invalidate();
            try window.frame();
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.deallocations, failing.deallocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
        }
    }
}

/// A text 75 wide with letters 10 wide, which wraps as "hyphen-" and
/// "ation" by the spacing its element declares, with no sheet.
const Declared = struct {
    pub const Props = struct { spacing: *const style.TextSpacing };

    pub fn render(_: *Declared, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const row = ui.open(.{ .id = .named("text") });
        defer ui.close(row);
        ui.styleText(.{ .spacing = props.spacing });
        ui.write("hyphenation", .{ .size = 20, .line_height = 20, .wrap = .words, .width = .{ .fixed = 75 } });
    }
};

test "a selection across a drawn hyphen copies the text with no hyphen" {
    if (!hasEnglish()) return error.SkipZigTest;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const spacing: style.TextSpacing = .{ .wrapping = .{ .hyphens = .auto }, .hyphenation = .{ .language = .of("en-US") } };
    const w = try harness.openWindow(Declared, .{ .spacing = &spacing }, .{ .size = .{ .w = 300, .h = 200 } });
    const rect = (try w.find(.{ .id = .named("text") })).rect;
    // The text takes two rows of 20: "hyphen" with its hyphen, and
    // "ation".
    try testing.expectEqual(40, rect.h);
    const records = try w.records(testing.allocator);
    defer testing.allocator.free(records);
    var glyphs: usize = 0;
    for (records) |record| glyphs += @intFromBool(record.kind == .glyph);
    try testing.expectEqual(12, glyphs);

    // From before the "h" on the first row to after the "n" on the second.
    const from: geometry.Point = .{ .x = rect.x + 1, .y = rect.y + 10 };
    const to: geometry.Point = .{ .x = rect.x + 49, .y = rect.y + 30 };
    try w.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
        .{ .pointer_move = .{ .x = (from.x + to.x) / 2, .y = (from.y + to.y) / 2 } },
        .{ .pointer_move = to },
        .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } },
    });
    try testing.expectEqualStrings("hyphenation", w.takeCopy(input.Selection.primary) orelse return error.TestExpectedCopy);
    try testing.expectEqualStrings("hyphenation", w.window.core.selection.text.items);
}
