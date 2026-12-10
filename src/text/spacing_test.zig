//! The spacing and the case of text in a frame, on the testing backend,
//! whose text stack makes every glyph half as wide as the font size and a
//! line as high as it, so each test works its numbers out by hand: letter
//! and word spacing in the measure and the wrap, tab stops, a transform
//! shaped in place of the text, a paragraph's indent, and a caret on the
//! offsets of the text the body declared.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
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

test "word spacing goes on each space, in pixels and as a share of the space" {
    var pixels = try open(Spaced(200, "a b c", .{ .word_spacing = .pixels(5) }, false));
    defer pixels.deinit();
    try testing.expectEqual(5 * 8 + 2 * 5, textRect(&pixels).w);
    var share = try open(Spaced(200, "a b", .{ .word_spacing = .share(0.5) }, false));
    defer share.deinit();
    try testing.expectEqual(3 * 8 + 4, textRect(&share).w);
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

test "an indent longer than any window puts its line's glyphs out of sight, at the closest pen zui holds (css-values-4 §5.1)" {
    // A sheet's `text-indent: -1000000000000em` at 16 pixels, and as far
    // the other way.
    inline for (.{ -1.6e13, 1.6e13 }) |length| {
        var window = try open(Indented(.{ .length = .pixels(length) }, "aaa"));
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
    // The second frame gives the lists of the last frame their capacity,
    // as it does for a text with no spacing, so the measured frames start
    // after it. Each runs the body again, which declares what it declared
    // before, so the spaced line comes from the cache.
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
