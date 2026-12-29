//! Tests of the block-level boxes among a paragraph's runs.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Core = @import("../Window.zig");
const Rect = geometry.Rect;
const style = @import("../style.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// Draws what `declare` writes in a block 100 logical pixels wide, in a 16
/// pixel font, whose glyphs the testing stack makes 8 wide on lines 16 apart.
fn Page(comptime declare: fn (ui: *Ui) void) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const page = ui.open(.{ .display = .block, .width = .{ .fixed = 100 } });
            defer ui.close(page);
            ui.styleText(.{ .size = 16 });
            declare(ui);
        }
    };
}

/// Draws two frames of `declare` and compares the rectangle of each element
/// inside the page with `expected`, after the anchor of each paragraph, which
/// `null` passes over.
fn expectRects(comptime declare: fn (ui: *Ui) void, expected: []const ?Rect) !void {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(declare), .{}, .{});
    defer window.deinit();
    for (0..2) |_| {
        window.invalidate();
        try window.frame();
        const rects = window.core.tapeOf(Core.root).nodes.items(.rect)[1..];
        errdefer for (rects, 1..) |rect, n| std.debug.print("{d}: {d} {d} {d} {d}\n", .{ n, rect.x, rect.y, rect.w, rect.h });
        try testing.expectEqual(expected.len, rects.len);
        for (expected, rects, 1..) |wanted, rect, n| {
            errdefer std.debug.print("element {d}\n", .{n});
            try testing.expectEqual(wanted orelse continue, rect);
        }
    }
}

fn block(height: f32, extra: style.Box) style.Box {
    var declared = extra;
    declared.display = .block;
    declared.height = .{ .fixed = height };
    return declared;
}

fn declareInInline(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aa ", .{});
    const span = ui.open(.{ .display = .@"inline" });
    defer ui.close(span);
    ui.write("bb", .{});
    ui.close(ui.open(block(20, .{})));
    ui.write("cc", .{});
}

test "a block inside an inline box breaks the lines around it and fills the paragraph (CSS 2.2 9.2.1.1)" {
    try expectRects(declareInInline, &.{
        .{ .w = 100, .h = 16 + 20 + 16 },
        null,
        .{ .w = 24, .h = 16 },
        // The inline box has a fragment on each side of the block.
        .{ .x = 24, .w = 16, .h = 16 },
        .{ .x = 24, .w = 16, .h = 16 },
        .{ .y = 16, .w = 100, .h = 20 },
        .{ .y = 36, .w = 16, .h = 16 },
    });
}

fn declareAlone(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{ .text_align = .center });
    defer ui.closeParagraph(p);
    const link = ui.open(.{ .display = .@"inline" });
    defer ui.close(link);
    const inner = ui.openParagraph(.{ .display = .block, .padding = .all(4) }, .{});
    defer ui.closeParagraph(inner);
    ui.write("aaaaaaaa bbbbbb", .{});
}

test "a block alone in an inline box makes no empty line, and the inline box has its rectangle" {
    const inner: Rect = .{ .w = 100, .h = 4 + 32 + 4 };
    try expectRects(declareAlone, &.{ .{ .w = 100, .h = 40 }, null, inner, inner, null, .{ .x = 4, .y = 4, .w = 72, .h = 32 } });
}

fn declareEndAfterBlock(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    for (0..2) |i| {
        const span = ui.open(.{ .display = .@"inline", .padding = .{ .right = 6 } });
        ui.write("aa", .{});
        if (i == 0) ui.close(ui.open(block(20, .{}))) else {
            const inner = ui.openParagraph(.{ .display = .block }, .{});
            ui.write("cc", .{});
            ui.closeParagraph(inner);
        }
        ui.close(span);
        ui.write(" b", .{});
        ui.close(ui.open(block(10, .{})));
    }
    const last = ui.open(.{ .display = .@"inline", .padding = .{ .right = 6 } });
    ui.close(ui.open(block(20, .{})));
    ui.close(last);
}

test "the end edge of an inline box stands on a line below the block before it, with the text after the box (CSS 2.2 §9.2.1.1)" {
    try expectRects(declareEndAfterBlock, &.{
        .{ .w = 100, .h = 62 + 58 + 20 + 16 },
        null,
        null,
        .{ .w = 16, .h = 16 },
        .{ .y = 16, .w = 100, .h = 20 },
        .{ .x = 6, .y = 36, .w = 16, .h = 16 },
        .{ .y = 52, .w = 100, .h = 10 },
        null,
        .{ .y = 62, .w = 16, .h = 16 },
        .{ .y = 78, .w = 100, .h = 16 },
        null,
        .{ .y = 78, .w = 16, .h = 16 },
        .{ .x = 6, .y = 94, .w = 16, .h = 16 },
        .{ .y = 110, .w = 100, .h = 10 },
        .{ .y = 140, .w = 6, .h = 16 },
        .{ .y = 120, .w = 100, .h = 20 },
    });
}

fn declareMargins(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    const margin: style.Margin = .{ .top = .{ .fixed = 10 }, .bottom = .{ .fixed = 6 } };
    ui.write("a", .{});
    ui.close(ui.open(block(20, .{ .margin = margin })));
    ui.close(ui.open(block(20, .{ .margin = margin })));
    ui.write("b", .{});
    ui.close(ui.open(block(20, .{ .margin = .{ .left = .auto, .right = .auto }, .width = .{ .fixed = 40 } })));
}

test "the margins of two blocks in a row collapse, those beside a line do not, and auto margins center one" {
    try expectRects(declareMargins, &.{
        .{ .w = 100, .h = 16 + 10 + 20 + 10 + 20 + 6 + 16 + 20 },
        null,
        .{ .w = 8, .h = 16 },
        .{ .y = 26, .w = 100, .h = 20 },
        .{ .y = 56, .w = 100, .h = 20 },
        .{ .y = 82, .w = 8, .h = 16 },
        .{ .x = 30, .y = 98, .w = 40, .h = 20 },
    });
}

fn declareFitting(ui: *Ui) void {
    const p = ui.openParagraph(.{ .float = .left }, .{});
    defer ui.closeParagraph(p);
    ui.write("a", .{});
    const inner = ui.openParagraph(.{ .display = .block }, .{});
    ui.write("bbbb", .{});
    ui.closeParagraph(inner);
    ui.close(ui.open(block(4, .{})));
}

test "a paragraph that shrinks to fit is as wide as the text of its widest block, which the others fill" {
    try expectRects(declareFitting, &.{
        .{ .w = 32, .h = 16 + 16 + 4 },
        null,
        .{ .w = 8, .h = 16 },
        .{ .y = 16, .w = 32, .h = 16 },
        null,
        .{ .y = 16, .w = 32, .h = 16 },
        .{ .y = 32, .w = 32, .h = 4 },
    });
}

fn declareEdges(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    const span = ui.open(.{ .display = .@"inline", .padding = .{ .left = 5, .right = 5 } });
    defer ui.close(span);
    ui.close(ui.open(block(20, .{})));
    ui.write("aa", .{});
}

test "the start edge of an inline box stays on a line of its own before a block that comes first in it" {
    try expectRects(declareEdges, &.{
        .{ .w = 100, .h = 16 + 20 + 16 },
        null,
        .{ .w = 5, .h = 16 },
        .{ .y = 16, .w = 100, .h = 20 },
        .{ .y = 36, .w = 16, .h = 16 },
    });
}

fn declareEmptyBefore(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{ .display = .@"inline", .padding = .{ .right = 5 } }));
    ui.close(ui.open(block(20, .{})));
    ui.close(ui.open(.{ .display = .@"inline" }));
    ui.close(ui.open(block(20, .{})));
}

test "an empty inline box with an edge holds the line before a block, and one without holds none (CSS 2.2 §9.4.2)" {
    try expectRects(declareEmptyBefore, &.{
        .{ .w = 100, .h = 16 + 20 + 20 },
        null,
        .{ .w = 5, .h = 16 },
        .{ .y = 16, .w = 100, .h = 20 },
        null,
        .{ .y = 36, .w = 100, .h = 20 },
    });
}

/// A view that writes `words` in a block of a paragraph that shrinks to fit,
/// or in an inline box of it.
const Changing = struct {
    pub const Props = struct { words: *const []const u8, display: *const style.Display };

    pub fn render(_: *Changing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .direction = .row, .width = .{ .fixed = 100 } });
        defer ui.close(page);
        ui.styleText(.{ .size = 16 });
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("aa", .{});
        const inner = ui.openParagraph(.{ .display = props.display.* }, .{});
        defer ui.closeParagraph(inner);
        ui.write(props.words.*, .{});
    }
};

test "a paragraph follows a block in it that shrinks, wraps or becomes an inline box" {
    var words: []const u8 = "bbbbbbbb";
    var display: style.Display = .block;
    var window: TestWindow = try .init(testing.allocator, testing.io, Changing, .{ .words = &words, .display = &display }, .{});
    defer window.deinit();
    for ([_]struct { []const u8, style.Display, geometry.Size }{
        .{ "bbbbbbbb", .block, .{ .w = 64, .h = 32 } },
        .{ "bbb", .block, .{ .w = 24, .h = 32 } },
        .{ "bbbbbbbb bbbbbbbb", .block, .{ .w = 100, .h = 48 } },
        .{ "bbb", .@"inline", .{ .w = 40, .h = 16 } },
        .{ "bbb", .flow_root, .{ .w = 24, .h = 32 } },
    }) |case| {
        words, display, const size = case;
        window.invalidate();
        try window.frame();
        errdefer std.debug.print("{s} {t}\n", .{ words, display });
        const rect = window.core.tapeOf(Core.root).nodes.items(.rect)[1];
        try testing.expectEqual(size, geometry.Size{ .w = rect.w, .h = rect.h });
    }
}

/// A float and a box of `display` around a paragraph, after it in another.
const Turning = struct {
    pub const Props = struct { display: *const style.Display };

    pub fn render(_: *Turning, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 100 } });
        defer ui.close(page);
        ui.styleText(.{ .size = 16 });
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 } }));
        const outer = ui.open(.{ .display = props.display.* });
        defer ui.close(outer);
        const inner = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(inner);
        ui.write("aa bb", .{});
    }
};

test "a block that becomes an inline block is laid out around no float outside it" {
    var display: style.Display = .block;
    var window: TestWindow = try .init(testing.allocator, testing.io, Turning, .{ .display = &display }, .{});
    defer window.deinit();
    try window.frame();
    for ([_]style.Display{ .inline_block, .block, .inline_block }) |now| {
        display = now;
        window.invalidate();
        try window.frame();
        var fresh: TestWindow = try .init(testing.allocator, testing.io, Turning, .{ .display = &display }, .{});
        defer fresh.deinit();
        try fresh.frame();
        const rects = window.core.tapeOf(Core.root).nodes.items(.rect);
        for (fresh.core.tapeOf(Core.root).nodes.items(.rect), rects, 0..) |expected, rect, n| {
            // The anchor is as high as the float on each frame but the first.
            if (n == 2) continue;
            errdefer std.debug.print("{t}, element {d}\n", .{ now, n });
            try testing.expectEqual(expected, rect);
        }
    }
}

/// A box of `width` around a paragraph whose inline block holds an element
/// that no paint draws.
const Narrowed = struct {
    pub const Props = struct { width: *const style.Sizing };

    pub fn render(_: *Narrowed, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = props.width.* });
        defer ui.close(page);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        const atomic = ui.open(.{ .display = .inline_block });
        defer ui.close(atomic);
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } }));
        ui.close(ui.open(.{ .display = .none }));
    }
};

test "a paragraph asked for its least width after a frame hides nothing for what its inline block hides" {
    var width: style.Sizing = .{ .fixed = 10 };
    var window: TestWindow = try .init(testing.allocator, testing.io, Narrowed, .{ .width = &width }, .{});
    defer window.deinit();
    try window.frame();
    width = .min_content;
    window.invalidate();
    try window.frame();
    const tape = window.core.tapeOf(Core.root);
    try testing.expectEqual(10, tape.nodes.items(.rect)[1].w);
    try testing.expectEqualSlices(u32, &.{}, tape.layout_scratch.?.block.hidden.items);
}

/// A block out of the flow of one 20 wide, three blocks deep around a
/// paragraph with an inline block on its line.
fn declareOutOfFlow(ui: *Ui) void {
    const around = ui.open(.{ .display = .block, .position = .relative, .width = .{ .fixed = 20 } });
    defer ui.close(around);
    const out = ui.open(.{ .display = .block, .position = .absolute });
    defer ui.close(out);
    const outer = ui.open(.{ .display = .block });
    defer ui.close(outer);
    const inner = ui.open(.{ .display = .block });
    defer ui.close(inner);
    const p = ui.openParagraph(.{ .display = .block }, .{});
    defer ui.closeParagraph(p);
    ui.write("bbbb ", .{});
    const box = ui.open(.{ .display = .inline_block });
    defer ui.close(box);
    ui.write("a", .{});
}

test "a block out of flow is no narrower than the longest word of a paragraph deep in it that holds an inline block" {
    try expectRects(declareOutOfFlow, &.{
        .{ .w = 20 },
        .{ .w = 32, .h = 32 },
        .{ .w = 32, .h = 32 },
        .{ .w = 32, .h = 32 },
        .{ .w = 32, .h = 32 },
        null,
        .{ .w = 40, .h = 16 },
        .{ .y = 16, .w = 8, .h = 16 },
        .{ .y = 16, .w = 8, .h = 16 },
    });
}

test "a warm frame of a block inside an inline box allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Page(declareInInline), .{}, .{});
    defer window.deinit();
    // The second frame is the first to fill the second of the tape's two
    // lists of texts, so the third is the first steady one.
    try window.frame();
    window.invalidate();
    try window.frame();
    const before = failing;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

fn declareFloatAtEnd(ui: *Ui) void {
    {
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.write("aa", .{});
        ui.close(ui.open(block(10, .{})));
        ui.close(ui.open(block(30, .{ .float = .left, .width = .{ .fixed = 8 } })));
    }
    ui.close(ui.open(block(5, .{})));
}

test "a line that holds only a float after a block has no height (CSS 2.2 9.4.2)" {
    try expectRects(declareFloatAtEnd, &.{
        .{ .w = 100, .h = 26 },
        null,
        .{ .w = 16, .h = 16 },
        .{ .y = 16, .w = 100, .h = 10 },
        .{ .y = 26, .w = 8, .h = 30 },
        .{ .y = 26, .w = 100, .h = 5 },
    });
}

/// A paragraph that starts and ends with a block, between two blocks.
fn declareEnds(comptime outer: style.Box) fn (ui: *Ui) void {
    return struct {
        fn declare(ui: *Ui) void {
            ui.close(ui.open(block(5, .{ .margin = .{ .bottom = .{ .fixed = 6 } } })));
            {
                const p = ui.openParagraph(outer, .{});
                defer ui.closeParagraph(p);
                ui.close(ui.open(block(10, .{ .margin = .{ .top = .{ .fixed = 20 }, .bottom = .{ .fixed = 7 } } })));
                ui.write("aa", .{});
                ui.close(ui.open(block(10, .{ .margin = .{ .bottom = .{ .fixed = 30 } } })));
            }
            ui.close(ui.open(block(5, .{ .margin = .{ .top = .{ .fixed = 9 } } })));
        }
    }.declare;
}

test "the margins of the first and the last block of a paragraph collapse with its own (CSS 2.2 8.3.1)" {
    try expectRects(declareEnds(.{ .display = .block }), &.{
        .{ .w = 100, .h = 5 },
        .{ .y = 5 + 20, .w = 100, .h = 10 + 7 + 16 + 10 },
        null,
        .{ .y = 25, .w = 100, .h = 10 },
        .{ .y = 25 + 17, .w = 16, .h = 16 },
        .{ .y = 25 + 33, .w = 100, .h = 10 },
        .{ .y = 68 + 30, .w = 100, .h = 5 },
    });
    // A padding, a formatting context and a height each keep them inside.
    try expectRects(declareEnds(.{ .display = .block, .padding = .{ .top = 1 } }), &.{
        .{ .w = 100, .h = 5 },
        .{ .y = 5 + 6, .w = 100, .h = 1 + 20 + 43 },
        null,
        .{ .y = 32, .w = 100, .h = 10 },
        .{ .y = 32 + 17, .w = 16, .h = 16 },
        .{ .y = 32 + 33, .w = 100, .h = 10 },
        .{ .y = 75 + 30, .w = 100, .h = 5 },
    });
    try expectRects(declareEnds(.{ .display = .flow_root }), &.{
        .{ .w = 100, .h = 5 },
        .{ .y = 5 + 6, .w = 100, .h = 20 + 43 + 30 },
        null,
        .{ .y = 31, .w = 100, .h = 10 },
        .{ .y = 31 + 17, .w = 16, .h = 16 },
        .{ .y = 31 + 33, .w = 100, .h = 10 },
        .{ .y = 104 + 9, .w = 100, .h = 5 },
    });
    try expectRects(declareEnds(.{ .display = .block, .height = .{ .fixed = 40 } }), &.{
        .{ .w = 100, .h = 5 },
        .{ .y = 5 + 20, .w = 100, .h = 40 },
        null,
        .{ .y = 25, .w = 100, .h = 10 },
        .{ .y = 25 + 17, .w = 16, .h = 16 },
        .{ .y = 25 + 33, .w = 100, .h = 10 },
        .{ .y = 65 + 9, .w = 100, .h = 5 },
    });
}

/// Boxes with no height, alone in a paragraph or around a box with one.
fn declareThrough(ui: *Ui) void {
    const empty: style.Box = .{ .display = .block, .margin = .{ .top = .{ .fixed = 10 }, .bottom = .{ .fixed = 20 } } };
    ui.close(ui.open(block(5, .{ .margin = .{ .bottom = .{ .fixed = 6 } } })));
    {
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(empty));
        ui.close(ui.open(empty));
    }
    ui.close(ui.open(block(5, .{ .margin = .{ .top = .{ .fixed = 8 }, .bottom = .{ .fixed = 3 } } })));
    const p = ui.openParagraph(.{ .display = .block }, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(empty));
    ui.close(ui.open(block(10, .{ .margin = .{ .top = .{ .fixed = -5 } } })));
    ui.close(ui.open(empty));
    ui.write("aa", .{});
}

test "margins collapse through the empty blocks of a paragraph, and through one that holds nothing else (CSS 2.2 8.3.1)" {
    try expectRects(declareThrough, &.{
        .{ .w = 100, .h = 5 },
        .{ .y = 5 + 20, .w = 100 },
        null,
        .{ .y = 25, .w = 100 },
        .{ .y = 25, .w = 100 },
        .{ .y = 5 + 20, .w = 100, .h = 5 },
        .{ .y = 30 + 20 - 5, .w = 100, .h = 10 + 20 + 16 },
        null,
        .{ .y = 45, .w = 100 },
        .{ .y = 45, .w = 100, .h = 10 },
        .{ .y = 55 + 10, .w = 100 },
        .{ .y = 55 + 20, .w = 16, .h = 16 },
    });
}

/// `declareEnds` beside a float, whose formatting context layout walks.
fn declareEndsAfterFloat(ui: *Ui) void {
    ui.close(ui.open(.{ .display = .block, .float = .right, .width = .{ .fixed = 20 }, .height = .{ .fixed = 4 } }));
    declareEnds(.{ .display = .block })(ui);
}

test "the margins of a paragraph's blocks collapse with its own in a context with a float (CSS 2.2 8.3.1)" {
    try expectRects(declareEndsAfterFloat, &.{
        .{ .x = 80, .w = 20, .h = 4 },
        .{ .w = 100, .h = 5 },
        .{ .y = 25, .w = 100, .h = 43 },
        null,
        .{ .y = 25, .w = 100, .h = 10 },
        .{ .y = 42, .w = 16, .h = 16 },
        .{ .y = 58, .w = 100, .h = 10 },
        .{ .y = 98, .w = 100, .h = 5 },
    });
}

fn declareTrimmed(ui: *Ui) void {
    const empty: style.Box = .{ .display = .block, .margin = .{ .top = .{ .fixed = 5 }, .bottom = .{ .fixed = 40 } } };
    {
        const trims = ui.open(.{ .display = .block, .classes = &.{.fromName("around")} });
        defer ui.close(trims);
        const p = ui.openParagraph(.{ .display = .block, .classes = &.{.fromName("lines")} }, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(empty));
        ui.close(ui.open(block(10, .{ .margin = .{ .top = .{ .fixed = 20 }, .bottom = .{ .fixed = 30 } } })));
        ui.close(ui.open(empty));
    }
    ui.close(ui.open(block(5, .{})));
}

test "`margin-trim` cuts the margins of a paragraph's blocks at its own edges, and at those of a block around it (css-box-4 §margin-trim)" {
    const Case = struct { sheet: []const u8, top: f32, after: f32 };
    for ([_]Case{
        // The margins of 40 of the empty blocks collapse with those outside.
        .{ .sheet = "", .top = 40, .after = 40 + 10 + 40 },
        .{ .sheet = ".around { margin-trim: block-start }", .top = 0, .after = 10 + 40 },
        .{ .sheet = ".around { margin-trim: block-end }", .top = 40, .after = 40 + 10 },
        .{ .sheet = ".around { margin-trim: block }", .top = 0, .after = 10 },
        .{ .sheet = ".lines { margin-trim: block-start }", .top = 0, .after = 10 + 40 },
        .{ .sheet = ".lines { margin-trim: block; padding: 1px 0 }", .top = 1, .after = 12 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.sheet});
        var window: TestWindow = try .init(testing.allocator, testing.io, Page(declareTrimmed), .{}, .{ .sheet = case.sheet });
        defer window.deinit();
        try window.frame();
        const rects = window.core.tapeOf(Core.root).nodes.items(.rect);
        try testing.expectEqual(Rect{ .y = case.top, .w = 100, .h = 10 }, rects[5]);
        try testing.expectEqual(Rect{ .y = case.after, .w = 100, .h = 5 }, rects[7]);
    }
}

fn declareTurned(ui: *Ui) void {
    const p = ui.openParagraph(.{ .display = .block }, .{});
    defer ui.closeParagraph(p);
    const link = ui.open(.{ .display = .@"inline", .classes = &.{.fromName("turned")} });
    defer ui.close(link);
    ui.close(ui.open(block(10, .{ .width = .{ .fixed = 90 }, .margin = .{ .left = .{ .fixed = 20 }, .right = .{ .fixed = 20 } } })));
}

test "a block that is too wide gives up its margin by the direction of its paragraph, not of the inline box around it (CSS 2.2 10.3.3)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(declareTurned), .{}, .{ .sheet = ".turned { direction: rtl }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Rect{ .x = 20, .w = 90, .h = 10 }, window.core.tapeOf(Core.root).nodes.items(.rect)[4]);
}

/// Two links around two tall blocks, the first with no text before them.
fn declareTall(ui: *Ui) void {
    for ([_][]const u8{ "", "aa" }) |before| {
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        const link = ui.open(.{ .classes = &.{.fromName("link")} });
        defer ui.close(link);
        if (before.len != 0) ui.write(before, .{});
        for ([_][]const u8{ "bb", "dd" }) |inside| {
            const inner = ui.openParagraph(.{ .classes = &.{.fromName("tall")} }, .{});
            ui.write(inside, .{});
            ui.closeParagraph(inner);
            ui.write("cc", .{});
        }
    }
}

test "an inline box with a block first in it has the line height of its own text after the block (CSS 2.2 10.8.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(declareTall), .{}, .{ .sheet = ".link { display: inline; color: #1e3a8a } .tall { display: block; line-height: 40px; margin: 10px 0 14px }" });
    defer window.deinit();
    try window.frame();
    const rects = window.core.tapeOf(Core.root).nodes.items(.rect);
    // The texts after the blocks of the first link, then of the second.
    for ([_]usize{ 7, 11, 19, 23 }, [_]f32{ 64, 144, 240, 320 }) |n, y| try testing.expectEqual(Rect{ .y = y, .w = 16, .h = 16 }, rects[n]);
}

/// An empty block that clears a float and one with a height, each before text.
fn declareCleared(ui: *Ui) void {
    for ([_]f32{ 0, 5 }) |height| {
        const p = ui.openParagraph(.{ .display = .block, .clear = .left }, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 50 } }));
        ui.close(ui.open(block(height, .{ .clear = .left, .margin = .{ .top = .{ .fixed = 30 } } })));
        ui.write("aa", .{});
    }
}

test "a block that clears a float in its paragraph keeps its margin from the paragraph's (CSS 2.2 8.3.1, 9.5.2)" {
    try expectRects(declareCleared, &.{
        .{ .w = 100, .h = 50 + 16 },
        null,
        .{ .w = 20, .h = 50 },
        .{ .y = 50, .w = 100 },
        .{ .y = 50, .w = 16, .h = 16 },
        .{ .y = 66, .w = 100, .h = 50 + 5 + 16 },
        null,
        .{ .y = 66, .w = 20, .h = 50 },
        .{ .y = 66 + 50, .w = 100, .h = 5 },
        .{ .y = 66 + 55, .w = 16, .h = 16 },
    });
}

fn declareIndented(ui: *Ui) void {
    ui.styleText(.{ .size = 16, .spacing = &.{ .text_indent = .{ .length = .pixels(8) } } });
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(block(20, .{})));
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 } }));
    ui.close(ui.open(block(20, .{})));
    ui.write("aa", .{});
}

test "an indent moves no block, and a block starts at the top of the float before it" {
    try expectRects(declareIndented, &.{
        .{ .w = 100, .h = 20 + 20 + 16 },
        null,
        .{ .w = 100, .h = 20 },
        .{ .y = 20, .w = 30, .h = 10 },
        .{ .y = 20, .w = 100, .h = 20 },
        .{ .y = 40, .w = 16, .h = 16 },
    });
}

/// Three blocks beside a float: a paragraph, whose lines go around it, a
/// formatting context of its own, which goes beside it, and one too wide to.
fn declareBesideFloat(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 30 }, .height = .{ .fixed = 60 } }));
    {
        const inner = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(inner);
        ui.write("aa bb cc dd", .{});
    }
    ui.close(ui.open(.{ .display = .flow_root, .height = .{ .fixed = 20 } }));
    ui.close(ui.open(.{ .display = .flow_root, .width = .{ .fixed = 80 }, .height = .{ .fixed = 10 } }));
    ui.write("ee", .{});
}

test "the lines of a block go around the float beside it, and a formatting context stands beside the float or below it (CSS 2.2 9.5)" {
    try expectRects(declareBesideFloat, &.{
        .{ .w = 100, .h = 60 + 10 + 16 },
        null,
        .{ .w = 30, .h = 60 },
        .{ .w = 100, .h = 32 },
        null,
        .{ .x = 30, .w = 72, .h = 32 },
        .{ .x = 30, .y = 32, .w = 70, .h = 20 },
        .{ .y = 60, .w = 80, .h = 10 },
        .{ .y = 70, .w = 16, .h = 16 },
    });
}

/// A block whose lines go around a float, which sets the height of the line of
/// the row, then a float half as high as that and a block beside it.
fn declareBesideShare(ui: *Ui) void {
    const row = ui.open(.{ .direction = .row, .align_cross = .stretch, .width = .{ .fixed = 100 } });
    defer ui.close(row);
    const p = ui.openParagraph(.{ .display = .block, .flex = .initial }, .{});
    defer ui.closeParagraph(p);
    for ([_]style.Sizing{ .{ .fixed = 32 }, .{ .percent = 0.5 } }, [_][]const u8{ "aa bb cc dd ee", "ff gg hh" }) |height, text| {
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 40 }, .height = height }));
        const inner = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(inner);
        ui.write(text, .{});
    }
}

test "a float is a share of the height that its paragraph's settled blocks give the line, and the block beside it settles again (CSS 2.2 10.5, css-flexbox-1 9.8)" {
    try expectRects(declareBesideShare, &.{
        .{ .w = 100, .h = 48 + 16 },
        .{ .w = 100, .h = 48 + 16 },
        null,
        .{ .w = 40, .h = 32 },
        .{ .w = 100, .h = 48 },
        null,
        .{ .w = 88, .h = 48 },
        .{ .y = 48, .w = 40, .h = 32 },
        .{ .y = 48, .w = 100, .h = 32 },
        null,
        .{ .x = 40, .y = 48, .w = 48, .h = 32 },
    });
}

fn declareClearing(ui: *Ui) void {
    ui.close(ui.open(.{ .display = .block, .float = .right, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 } }));
    const p = ui.openParagraph(.{ .display = .block }, .{});
    defer ui.closeParagraph(p);
    ui.write("aa", .{});
    {
        const inner = ui.open(.{ .display = .block });
        defer ui.close(inner);
        ui.write("bb cc dd", .{});
    }
    ui.close(ui.open(block(10, .{ .clear = .right })));
}

test "the text of a block goes around a float outside its paragraph, and a block that clears goes below it (CSS 2.2 9.5.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(declareClearing), .{}, .{});
    defer window.deinit();
    for (0..2) |_| {
        window.invalidate();
        try window.frame();
        const rects = window.core.tapeOf(Core.root).nodes.items(.rect);
        try testing.expectEqual(Rect{ .w = 100, .h = 58 }, rects[2]);
        // Only "bb cc" fits beside the float, on the first of its two lines.
        try testing.expectEqual(Rect{ .y = 16, .w = 100, .h = 32 }, rects[5]);
        try testing.expectEqual(Rect{ .y = 48, .w = 100, .h = 10 }, rects[7]);
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var glyphs: std.ArrayList([2]f32) = .empty;
        defer glyphs.deinit(testing.allocator);
        for (records) |record| {
            if (record.kind == .glyph) try glyphs.append(testing.allocator, .{ record.rect.x, record.rect.y });
        }
        try testing.expectEqualSlices([2]f32, &.{ .{ 0, 0 }, .{ 8, 0 }, .{ 0, 16 }, .{ 8, 16 }, .{ 24, 16 }, .{ 32, 16 }, .{ 0, 32 }, .{ 8, 32 } }, glyphs.items);
    }
}

fn declareLayers(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    {
        const link = ui.open(.{ .display = .@"inline", .padding = .all(4) });
        defer ui.close(link);
        ui.write("aa", .{});
        const inner = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(inner);
        ui.write("bb", .{});
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 8 }, .height = .{ .fixed = 8 } }));
    }
    const lifted = ui.open(.{ .display = .@"inline", .position = .relative });
    defer ui.close(lifted);
    ui.write("cc", .{});
    {
        const inner = ui.open(.{ .display = .@"inline" });
        defer ui.close(inner);
        ui.write("dd", .{});
    }
    ui.close(ui.open(block(20, .{})));
}

test "the background of a block paints under the lines around it, and its content in their order (CSS 2.2 Appendix E)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page(declareLayers), .{}, .{});
    defer window.deinit();
    try window.frame();
    const tape = window.core.tapeOf(Core.root);
    const rank = tape.positionScratch().?.rank.items;
    // The paragraph, its anchor, the link, "aa", the block, its anchor, "bb",
    // the float, the lifted box, "cc", the inline box around "dd", "dd" and the
    // block in the lifted box.
    const order: []const u32 = &.{ 1, 5, 8, 2, 3, 4, 6, 7, 9, 13, 10, 11, 12 };
    errdefer std.debug.print("{any}\n", .{rank});
    try testing.expectEqual(14, rank.len);
    for (order[0 .. order.len - 1], order[1..]) |under, over| try testing.expect(rank[under] < rank[over]);
}

fn declareAround(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aa", .{});
    const lifted = ui.open(.{ .display = .@"inline", .position = .relative });
    defer ui.close(lifted);
    ui.close(ui.open(block(20, .{})));
    ui.write("bbb", .{});
    ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .top = .zero, .left = .zero }, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 } }));
    ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .bottom = .zero, .right = .zero }, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 } }));
}

test "an inline box with a block first in it is a containing block from the line before the block (CSS 2.2 10.1)" {
    try expectRects(declareAround, &.{
        .{ .w = 100, .h = 16 + 20 + 16 },
        null,
        .{ .w = 16, .h = 16 },
        .{ .y = 36, .w = 24, .h = 16 },
        .{ .y = 16, .w = 100, .h = 20 },
        .{ .y = 36, .w = 24, .h = 16 },
        .{ .x = 16, .w = 4, .h = 4 },
        // The end of the box is 24 from the left, and its start 16.
        .{ .x = 20, .y = 48, .w = 4, .h = 4 },
    });
}

fn declareAbsoluteInBlock(ui: *Ui) void {
    const p = ui.openParagraph(.{ .display = .block }, .{});
    defer ui.closeParagraph(p);
    const inner = ui.open(block(40, .{ .position = .relative }));
    defer ui.close(inner);
    const away = ui.open(.{ .display = .block, .position = .absolute, .width = .{ .fixed = 50 } });
    defer ui.close(away);
    const lines = ui.openParagraph(.{ .display = .block }, .{});
    defer ui.closeParagraph(lines);
    ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 30 } }));
}

test "the inline blocks of a paragraph inside an absolute box, in a block of a paragraph, are laid out with the absolute box (CSS 2.2 10.6.4)" {
    try expectRects(declareAbsoluteInBlock, &.{
        .{ .x = 0, .y = 0, .w = 100, .h = 40 },
        null,
        .{ .x = 0, .y = 0, .w = 100, .h = 40 },
        null,
        null,
        null,
        null,
    });
}
