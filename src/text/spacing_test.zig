//! The spacing and case of text in a frame, on the testing backend, whose
//! glyphs are half as wide as the font size and lines as high: letter and word
//! spacing, tab stops, transforms, indents, and carets on the declared text.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const bidi = @import("bidi.zig");
const caret = @import("caret.zig");
const text_element = @import("element.zig");
const Core = @import("../Window.zig");
const Window = @import("../testing.zig").Window;
const Rect = geometry.Rect;

/// One text in a box `width` wide, with a spacing.
fn Spaced(comptime width: f32, comptime words: []const u8, comptime spacing: style.TextSpacing, comptime wraps: bool) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const box = ui.open(.{ .width = .{ .fixed = width } });
            defer ui.close(box);
            ui.styleText(.{ .size = 16, .spacing = &spacing });
            ui.write(words, .{ .wrap = if (wraps) .words else .none, .width = if (wraps) .fill else .auto });
        }
    };
}

/// The rectangle layout gave the text of a `Spaced` page.
fn textRect(window: *const Window) Rect {
    return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[1];
}

fn open(comptime Page: type) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, .{}, .{});
    errdefer window.deinit();
    try window.frame();
    return window;
}

test "letter spacing goes after each character, in the measure" {
    var window = try open(Spaced(200, "abc", .{ .letter_spacing = 2 }, false));
    defer window.deinit();
    try testing.expectEqual(Rect{ .w = 3 * (8 + 2), .h = 16 }, textRect(&window));
}

test "a text with letter spacing wraps where the spaced text reaches the edge" {
    // "aaaa aaaa" is 72 wide and fits 80 on one row, and with 2 after each
    // of its nine characters it is 90 wide and takes two.
    var plain = try open(Spaced(80, "aaaa aaaa", .{}, true));
    defer plain.deinit();
    try testing.expectEqual(16, textRect(&plain).h);
    var spaced = try open(Spaced(80, "aaaa aaaa", .{ .letter_spacing = 2 }, true));
    defer spaced.deinit();
    try testing.expectEqual(32, textRect(&spaced).h);
}

test "word and letter spacing go on in pixels and as a share of the font size" {
    var pixels = try open(Spaced(200, "a b c", .{ .word_spacing = .pixels(5) }, false));
    defer pixels.deinit();
    try testing.expectEqual(5 * 8 + 2 * 5, textRect(&pixels).w);
    var share = try open(Spaced(200, "a b", .{ .word_spacing = .share(0.5) }, false));
    defer share.deinit();
    try testing.expectEqual(3 * 8 + 8, textRect(&share).w);
    var letters = try open(Spaced(200, "abc", .{ .letter_spacing = 1, .letter_share = 0.25 }, false));
    defer letters.deinit();
    try testing.expectEqual(3 * (8 + 1 + 4), textRect(&letters).w);
}

/// The room of `text-autospace` in the tests, half of an ideograph's 8.
const autospaced: style.TextSpacing = .{ .autospace = .normal, .autospace_size = 0.5 };

test "an ideograph takes room beside a letter or a digit, which a line that ends there leaves out (css-text-4 §8.4)" {
    var row = try open(Spaced(200, "国a1国", autospaced, false));
    defer row.deinit();
    try testing.expectEqual(4 * 8 + 2 * 4, textRect(&row).w);
    // A space between them is room enough, unless the room replaces it.
    var apart = try open(Spaced(200, "国 a", autospaced, false));
    defer apart.deinit();
    try testing.expectEqual(3 * 8, textRect(&apart).w);
    const replacing: style.TextSpacing = .{ .autospace = .{ .alpha = true, .replaces = true }, .autospace_size = 0.5 };
    var replaced = try open(Spaced(200, "国 a1国", replacing, false));
    defer replaced.deinit();
    try testing.expectEqual(4 * 8 + 4, textRect(&replaced).w);

    var fits = try open(Spaced(28, "国国a", autospaced, true));
    defer fits.deinit();
    try testing.expectEqual(16, textRect(&fits).h);
    var wrapped = try open(Spaced(27, "国国a", autospaced, true));
    defer wrapped.deinit();
    const corners = try glyphCorners(&wrapped);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{ .{ 0, 0 }, .{ 8, 0 }, .{ 0, 16 } }, corners);
}

test "the room beside an ideograph crosses the edge of an inline box, and stays beside it in a line of two directions (css-text-4 §8.4.2)" {
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .{ .fixed = 100 }, .direction = .column });
            defer ui.close(root);
            {
                const p = ui.openParagraph(.{ .width = .fill }, .{});
                defer ui.closeParagraph(p);
                ui.styleText(.{ .size = 16, .spacing = &autospaced });
                ui.write("国", .{});
                const box = ui.open(.{});
                ui.styleText(.{ .size = 16, .spacing = &.{ .autospace = .none } });
                ui.write("a国", .{});
                ui.close(box);
                ui.write("1", .{});
            }
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.styleText(.{ .size = 16, .spacing = &autospaced });
            ui.write("אב国", .{});
        }
    };
    var window = try open(Page);
    defer window.deinit();
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{
        .{ 0, 0 },  .{ 12, 0 }, .{ 20, 0 },  .{ 32, 0 },
        .{ 8, 16 }, .{ 0, 16 }, .{ 20, 16 },
    }, corners);
}

test "the string of text-overflow takes the room of an ideograph beside a letter" {
    const Page = struct {
        pub const Props = struct {};

        const spacing: style.TextSpacing = .{
            .autospace = .normal,
            .autospace_size = 0.5,
            .overflow_strings = &.{ .left = .clip, .right = .of("国") },
            .wrapping = .{ .overflow = .strings },
        };

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .{ .fixed = 36 } });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.styleText(.{ .size = 16, .spacing = &spacing });
            ui.write("aaaaaaaa", .{});
        }
    };
    var window = try open(Page);
    defer window.deinit();
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    // Three letters, the room of 4 and the string, which paints first, fill
    // the 36.
    try testing.expectEqualSlices([2]f32, &.{ .{ 28, 0 }, .{ 0, 0 }, .{ 8, 0 }, .{ 16, 0 } }, corners);
}

test "a tab advances to the next stop of its tab size" {
    // Stops four spaces of 8 apart: the tab after "a" goes on to 32.
    var window = try open(Spaced(200, "a\tb", .{ .tab_size = .{ .amount = 4 } }, false));
    defer window.deinit();
    try testing.expectEqual(32 + 8, textRect(&window).w);
}

test "a transform is shaped in place of the text, and may change its length" {
    var window = try open(Spaced(200, "straße", .{ .text_transform = .{ .case = .uppercase } }, false));
    defer window.deinit();
    // "STRASSE" has seven glyphs where "straße" has six characters.
    try testing.expectEqual(7 * 8, textRect(&window).w);
}

test "a caret of a transformed text stands on the offsets of the text the body declared" {
    var window = try open(Spaced(200, "aßb", .{ .text_transform = .{ .case = .uppercase } }, false));
    defer window.deinit();
    const gpa = testing.allocator;
    var clusters: std.ArrayList(caret.Cluster) = .empty;
    defer clusters.deinit(gpa);
    var edges: std.ArrayList(caret.Edge) = .empty;
    defer edges.deinit(gpa);
    const tape = &window.core.views.items(.tape)[Core.root];
    const payload = tape.nodes.items(.payload)[1];
    _ = try text_element.caretEdges(&window.text, gpa, tape, payload, 1, window.core.frame, &clusters, &edges);
    // "ASSB" shows ß as two glyphs, and no caret stands between them.
    try testing.expectEqualSlices(caret.Edge, &.{
        .{ .offset = 0, .x = 0 },
        .{ .offset = 1, .x = 8 },
        .{ .offset = 3, .x = 24 },
        .{ .offset = 4, .x = 32 },
    }, edges.items);
}

/// A paragraph 100 wide with an indent.
fn Indented(comptime indent: style.text_spacing.Indent, comptime words: []const u8) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .{ .fixed = 100 } });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.styleText(.{ .size = 16, .spacing = &.{ .text_indent = indent } });
            ui.write(words, .{});
        }
    };
}

/// Where the glyphs of the window were drawn, by their top-left corners.
fn glyphCorners(window: *Window) ![][2]f32 {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var corners: std.ArrayList([2]f32) = .empty;
    errdefer corners.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .glyph) try corners.append(testing.allocator, .{ record.rect.x, record.rect.y });
    }
    return corners.toOwnedSlice(testing.allocator);
}

test "a paragraph's first line starts in by its indent, and has less room" {
    // "aaa bbb ccc" is 88 wide and fits 100, but not the 80 the indent
    // leaves the first line.
    var window = try open(Indented(.{ .length = .pixels(20) }, "aaa bbb ccc"));
    defer window.deinit();
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{
        .{ 20, 0 }, .{ 28, 0 }, .{ 36, 0 },  .{ 52, 0 }, .{ 60, 0 }, .{ 68, 0 },
        .{ 0, 16 }, .{ 8, 16 }, .{ 16, 16 },
    }, corners);
}

test "a hanging indent moves every line but the first, and each-line the first after a forced break" {
    var hanging = try open(Indented(.{ .length = .share(0.1), .hanging = true }, "aaa bbb ccc ddd"));
    defer hanging.deinit();
    const hung = try glyphCorners(&hanging);
    defer testing.allocator.free(hung);
    // The first line holds "aaa bbb ccc" from 0, and "ddd" starts in by a
    // tenth of 100.
    try testing.expectEqual([2]f32{ 0, 0 }, hung[0]);
    try testing.expectEqual([2]f32{ 10, 16 }, hung[9]);

    var each = try open(Indented(.{ .length = .pixels(8), .each_line = true }, "aa\nbb"));
    defer each.deinit();
    const lines = try glyphCorners(&each);
    defer testing.allocator.free(lines);
    try testing.expectEqualSlices([2]f32, &.{ .{ 8, 0 }, .{ 16, 0 }, .{ 8, 16 }, .{ 16, 16 } }, lines);
}

/// A text of its own in a box 100 wide with an indent, or a paragraph.
fn Starting(comptime indent: style.text_spacing.Indent, comptime direction: bidi.Direction, comptime words: []const u8, comptime is_paragraph: bool) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .{ .fixed = 100 } });
            defer ui.close(root);
            ui.styleDirection(direction);
            ui.styleText(.{ .size = 16, .spacing = &.{ .text_indent = indent } });
            if (!is_paragraph) return ui.write(words, .{ .wrap = .words });
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.write(words, .{});
        }
    };
}

test "a text that is no paragraph starts in by its indent as one does, in either direction (css-text-3 §7.1)" {
    const Case = struct { indent: f32 = 20, each_line: bool = false, direction: bidi.Direction = .left_to_right, words: []const u8 };
    const cases = [_]Case{
        .{ .words = "aaa bbb ccc" },
        .{ .indent = -4, .words = "aaa bbb ccc ddd" },
        .{ .each_line = true, .words = "aa\nbb cc" },
        .{ .words = "aa\nbb cc" },
        .{ .direction = .right_to_left, .words = "\u{5e9}\u{5dc}\u{5d5} \u{5dd} ab" },
        .{ .direction = .right_to_left, .words = "12 \u{5e9}\u{5dc}" },
        .{ .words = "\u{5e9}\u{5dc} ab" },
        .{ .words = "ab \u{5e9}\u{5dc}" },
    };
    inline for (cases) |case| {
        const indent: style.text_spacing.Indent = comptime .{ .length = .pixels(case.indent), .each_line = case.each_line };
        var corners: [2][][2]f32 = undefined;
        inline for (&corners, .{ true, false }) |*found, is_paragraph| {
            var window = try open(Starting(indent, case.direction, case.words, is_paragraph));
            defer window.deinit();
            found.* = try glyphCorners(&window);
            // A text of its own is as wide as its rows, and a paragraph
            // fills the box, at whose right end it starts.
            if (case.direction == .right_to_left) {
                var left = std.math.inf(f32);
                for (found.*) |corner| left = @min(left, corner[0]);
                for (found.*) |*corner| corner[0] -= left;
            }
        }
        defer for (corners) |found| testing.allocator.free(found);
        testing.expectEqualSlices([2]f32, corners[0], corners[1]) catch |err| {
            std.debug.print("{s}\n", .{case.words});
            return err;
        };
    }
}

test "an indent longer than any window puts its line's glyphs out of sight, and leaves the texts beside it in place" {
    // A sheet's `text-indent: -1000000000000em` at 16 pixels, and as far
    // the other way.
    inline for (.{ -1.6e13, 1.6e13 }) |length| {
        const Page = struct {
            pub const Props = struct {};

            pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
                const root = ui.open(.{ .width = .{ .fixed = 100 }, .direction = .column });
                defer ui.close(root);
                ui.styleText(.{ .size = 16 });
                ui.write("b", .{});
                const p = ui.openParagraph(.{ .width = .fill }, .{});
                defer ui.closeParagraph(p);
                ui.styleText(.{ .size = 16, .spacing = &.{ .text_indent = .{ .length = .pixels(length) } } });
                ui.write("aaa", .{});
            }
        };
        var window = try open(Page);
        defer window.deinit();
        // The paragraph makes a record of each glyph, far along the side
        // the indent moves it to.
        const tape = &window.core.views.items(.tape)[Core.root];
        const records = tape.paragraphScratch().?.kept.items[0].records.items;
        try testing.expectEqual(3, records.len);
        for (records) |record| {
            try testing.expect(@abs(record.rect.x) > 1e8);
            try testing.expect(std.math.sign(record.rect.x) == std.math.sign(@as(f32, length)));
        }
        // The box around both keeps its near edge, and so does what the view
        // draws, which a window cuts away where it is out of sight.
        const root = tape.nodes.items(.rect)[0];
        try testing.expectEqual(Rect{ .w = 100, .h = 32 }, root);
        const bounds = window.core.scene.segments.items[0].bounds;
        try testing.expect(bounds.x <= 0 and bounds.x + bounds.w >= 100);
    }
}

/// A paragraph 100 wide whose run takes the spacing `spacing` holds, or
/// none while it is null.
const Respaced = struct {
    pub const Props = struct { spacing: *const ?style.TextSpacing };

    pub fn render(_: *Respaced, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .{ .fixed = 100 } });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16, .spacing = if (props.spacing.*) |*spacing| spacing else null });
        ui.write("abc", .{});
    }
};

test "a paragraph whose run takes another spacing is shaped again" {
    var spacing: ?style.TextSpacing = null;
    var window: Window = try .init(testing.allocator, testing.io, Respaced, .{ .spacing = &spacing }, .{});
    defer window.deinit();
    const steps = [_]struct { ?style.TextSpacing, f32 }{
        // The first spacing of the window makes its table of spacings.
        .{ .{ .letter_spacing = 2 }, 10 },
        .{ .{ .letter_spacing = 4 }, 12 },
        .{ null, 8 },
    };
    try window.frame();
    for (steps) |step| {
        spacing, const apart = step;
        window.invalidate();
        try window.frame();
        const corners = try glyphCorners(&window);
        defer testing.allocator.free(corners);
        try testing.expectEqualSlices([2]f32, &.{ .{ 0, 0 }, .{ apart, 0 }, .{ 2 * apart, 0 } }, corners);
    }
}

test "a frame of a spaced text that did not change allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const Page = Spaced(80, "straße aaa", .{ .letter_spacing = 2, .text_transform = .{ .case = .uppercase } }, true);
    var window: Window = try .init(failing.allocator(), testing.io, Page, .{}, .{});
    defer window.deinit();
    const cold = failing;
    try window.frame();
    try testing.expect(failing.allocations > cold.allocations);
    // The second frame gives the lists their capacity, so the measured frames
    // start after it, and each takes the spaced line from the cache.
    window.invalidate();
    try window.frame();
    for (0..10) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
    }
}

/// A paragraph `width` wide whose runs take `spacing`: `words`, and then
/// `boxed` in an inline box with `padding` on its left. The paragraph
/// stands as far from the left as the page's `nudge` says.
fn Far(comptime width: f32, comptime text_align: @import("../layout/inline.zig").TextAlign, comptime spacing: style.TextSpacing, comptime words: []const u8, comptime padding: f32, comptime boxed: []const u8) type {
    return struct {
        pub const Props = struct { nudge: *const f32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .{ .fixed = width }, .padding = .{ .left = props.nudge.* } });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .width = .fill }, .{ .text_align = text_align });
            defer ui.closeParagraph(p);
            ui.styleText(.{ .size = 16, .spacing = &spacing });
            ui.write(words, .{});
            if (boxed.len == 0) return;
            const span = ui.open(.{ .padding = .{ .left = padding } });
            defer ui.close(span);
            ui.write(boxed, .{});
        }
    };
}

/// A window on a `Far` page after its first frame, which makes the
/// paragraph's first records.
fn openFar(comptime Page: type, nudge: *const f32) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, .{ .nudge = nudge }, .{});
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// Moves the paragraph of a `Far` page a quarter of a pixel, so that the
/// next frame makes its records again from the content it has, with the
/// corner's fraction added to each pen before it is held.
fn makeAgain(window: *Window, nudge: *f32) !void {
    const kept = keptOf(window);
    const contents = kept.contents;
    const corner = kept.records_corner;
    nudge.* += 0.25;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(contents, kept.contents);
    try testing.expect(!corner.eql(kept.records_corner));
}

/// What the window keeps of the paragraph of a `Far` page.
fn keptOf(window: *const Window) *@import("../layout/inline.zig").Kept {
    return &window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[0];
}

/// The x of each glyph record the paragraph of a `Far` page keeps.
fn recordXs(window: *const Window, buffer: []f32) []f32 {
    const records = keptOf(window).records.items;
    for (records, buffer[0..records.len]) |record, *x| x.* = record.rect.x;
    return buffer[0..records.len];
}

test "a pen that a spacing brings back from a far indent is held where a record can name it, and the next one stands in place" {
    // An indent of a thousand million pixels puts `a` there, and a letter
    // spacing as far the other way brings `b` back to the paragraph's
    // start. Neither the least pen of the run nor its right edge is far,
    // and `a` is, so no rectangle around the run tells that a pen is far:
    // each pen is held on its own.
    var nudge: f32 = 0;
    var window = try openFar(Far(100, .start, .{ .text_indent = .{ .length = .pixels(1e9) }, .letter_spacing = -1e9 }, "ab", 0, ""), &nudge);
    defer window.deinit();
    var buffer: [8]f32 = undefined;
    for (0..3) |_| {
        const xs = recordXs(&window, &buffer);
        try testing.expectEqual(2, xs.len);
        try testing.expect(xs[0] > 1e8);
        try testing.expect(@abs(xs[1]) < 100);
        try makeAgain(&window, &nudge);
    }
}

test "a pen past an inline box's far edge and one past a far stretch between words are each held where a record can name them" {
    var buffer: [8]f32 = undefined;
    // The box's padding puts `b` a million million pixels along.
    var edged_nudge: f32 = 0;
    var edged = try openFar(Far(100, .start, .{}, "a", 1e12, "b"), &edged_nudge);
    defer edged.deinit();
    for (0..3) |_| {
        const past_edge = recordXs(&edged, &buffer);
        try testing.expectEqual(2, past_edge.len);
        // The first letter stands at the paragraph's corner, which the
        // nudge puts up to half a pixel before its device pixel.
        try testing.expect(@abs(past_edge[0]) <= 1);
        try testing.expect(past_edge[1] > 1e8);
        try makeAgain(&edged, &edged_nudge);
    }

    // A last line justified in a paragraph that wide puts its second word
    // at the far end.
    var justified_nudge: f32 = 0;
    var justified = try openFar(Far(1e12, .justify, .{ .wrapping = .{ .align_last = .justify } }, "a b", 0, ""), &justified_nudge);
    defer justified.deinit();
    for (0..3) |_| {
        const stretched = recordXs(&justified, &buffer);
        try testing.expect(@abs(stretched[0]) <= 1);
        try testing.expect(stretched[stretched.len - 1] > 1e8);
        try makeAgain(&justified, &justified_nudge);
    }
}

test "a paragraph that reads right to left holds a far pen too" {
    inline for (.{ -1.6e13, 1.6e13 }) |length| {
        var nudge: f32 = 0;
        var window = try openFar(Far(100, .start, .{ .text_indent = .{ .length = .pixels(length) } }, "\u{5e9}\u{5dc}\u{5d5}\u{5dd}", 0, ""), &nudge);
        defer window.deinit();
        var buffer: [8]f32 = undefined;
        for (0..3) |_| {
            const xs = recordXs(&window, &buffer);
            try testing.expectEqual(4, xs.len);
            for (xs) |x| try testing.expect(@abs(x) > 1e8);
            try makeAgain(&window, &nudge);
        }
    }
}
