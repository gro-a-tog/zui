//! How wide a text declared in Zig is and where it wraps, on the testing
//! backend, whose glyphs are half as wide as the font size and rows as high. A
//! text that fits its content takes `min(max-content, max(min-content, room))`
//! of css-sizing-3 §5.1 in a stack, a flexbox and a grid.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const css_grid = @import("../layout/grid.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const Window = @import("../testing.zig").Window;
const Rect = geometry.Rect;

/// "aaa bbb ccc", 88 wide: in 60 it takes the rows "aaa bbb" and "ccc".
const words = "aaa bbb ccc";

/// The class a sheet styles the root of `Column` by.
const p_class = [_]Tape.Class{.fromName("p")};

/// The rectangle layout gave element `node` of the root view.
fn rectOf(window: *const Window, node: usize) Rect {
    return window.core.views.items(.tape)[Core.root].nodes.items(.rect)[node];
}

/// A window of `Page` with `props` and `sheet`, after its first frame.
fn open(comptime Page: type, props: Page.Props, sheet: ?[]const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// A text that looks as `look` says in a plain column `width` wide, the
/// root, of class `p` for a sheet. The text is element 1.
const Column = struct {
    pub const Props = struct {
        width: f32 = 60,
        text: []const u8 = words,
        look: style.Text = .{ .size = 16 },
        align_cross: style.AlignCross = .start,
    };

    pub fn render(_: *Column, ui: *Ui, props: Props) !void {
        const column = ui.open(.{
            .width = .{ .fixed = props.width },
            .align_cross = props.align_cross,
            .classes = &p_class,
        });
        defer ui.close(column);
        ui.write(props.text, props.look);
    }
};

test "a text that sets no wrap wraps in a plain column narrower than it" {
    var window = try open(Column, .{}, null);
    defer window.deinit();
    try testing.expectEqual(style.Wrap.auto, (style.Text{}).wrap);
    // Its 88 pixels take the column's 60, in two rows.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 32 }, rectOf(&window, 1));
}

test "a text that fits its content takes its widest row where the column holds it" {
    var window = try open(Column, .{ .width = 200 }, null);
    defer window.deinit();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 88, .h = 16 }, rectOf(&window, 1));
}

test "a text that fits its content is no narrower than its longest word" {
    // "aaaa" is 32 wide, more than the column's 20, and "bb" takes a row
    // of its own.
    var window = try open(Column, .{ .width = 20, .text = "aaaa bb" }, null);
    defer window.deinit();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 32, .h = 32 }, rectOf(&window, 1));
}

test "a text that a column stretches keeps at least its longest word and wraps in the column" {
    var window = try open(Column, .{ .align_cross = .stretch }, null);
    defer window.deinit();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 32 }, rectOf(&window, 1));
    var narrow = try open(Column, .{ .width = 20, .text = "aaaa bb", .align_cross = .stretch }, null);
    defer narrow.deinit();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 32, .h = 32 }, rectOf(&narrow, 1));
}

test "a text whose wrap is none keeps one row in a plain column" {
    var window = try open(Column, .{ .look = .{ .size = 16, .wrap = .none } }, null);
    defer window.deinit();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 88, .h = 16 }, rectOf(&window, 1));
}

test "a sheet's nowrap on an ancestor keeps a text that sets no wrap on one row" {
    inline for (.{ ".p { white-space: nowrap }", ".p { white-space: pre }", ".p { text-wrap-mode: nowrap }" }) |sheet| {
        var window = try open(Column, .{}, sheet);
        defer window.deinit();
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 88, .h = 16 }, rectOf(&window, 1));
    }
}

test "a text's own wrap ranks over a sheet's normal declaration" {
    var wraps = try open(Column, .{ .look = .{ .size = 16, .wrap = .words } }, ".p { white-space: nowrap }");
    defer wraps.deinit();
    try testing.expectEqual(32, rectOf(&wraps, 1).h);
    var stays = try open(Column, .{ .look = .{ .size = 16, .wrap = .none } }, ".p { white-space: normal }");
    defer stays.deinit();
    try testing.expectEqual(16, rectOf(&stays, 1).h);
}

test "a sheet's important declaration ranks over a text's own wrap" {
    var stays = try open(Column, .{ .look = .{ .size = 16, .wrap = .words } }, ".p { white-space: nowrap !important }");
    defer stays.deinit();
    try testing.expectEqual(16, rectOf(&stays, 1).h);
    var wraps = try open(Column, .{ .look = .{ .size = 16, .wrap = .none } }, ".p { text-wrap-mode: wrap !important }");
    defer wraps.deinit();
    try testing.expectEqual(32, rectOf(&wraps, 1).h);
}

/// A text after a box 40 wide, in a row 100 wide: a plain row, or one laid
/// out as a flexbox, which a field of the row's flexbox asks for. The text
/// is element 2.
fn Row(comptime is_flexbox: bool) type {
    return struct {
        pub const Props = struct { look: style.Text = .{ .size = 16 } };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const row = ui.open(.{
                .direction = .row,
                .width = .{ .fixed = 100 },
                .align_content = if (is_flexbox) .start else .stretch,
            });
            defer ui.close(row);
            const box = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 } });
            ui.close(box);
            ui.write(words, props.look);
        }
    };
}

test "a text that sets no wrap takes the room its siblings leave in a plain row" {
    var window = try open(Row(false), .{}, null);
    defer window.deinit();
    try testing.expectEqual(Rect{ .x = 40, .y = 0, .w = 60, .h = 32 }, rectOf(&window, 2));
    var stays = try open(Row(false), .{ .look = .{ .size = 16, .wrap = .none } }, null);
    defer stays.deinit();
    try testing.expectEqual(Rect{ .x = 40, .y = 0, .w = 88, .h = 16 }, rectOf(&stays, 2));
}

test "a text that sets no wrap takes the room its siblings leave in a flexbox row" {
    var window = try open(Row(true), .{}, null);
    defer window.deinit();
    try testing.expectEqual(Rect{ .x = 40, .y = 0, .w = 60, .h = 32 }, rectOf(&window, 2));
    var stays = try open(Row(true), .{ .look = .{ .size = 16, .wrap = .none } }, null);
    defer stays.deinit();
    try testing.expectEqual(Rect{ .x = 40, .y = 0, .w = 88, .h = 16 }, rectOf(&stays, 2));
}

/// A text in the one column of a grid, 60 wide. The text is element 1.
const Grid = struct {
    pub const Props = struct { look: style.Text = .{ .size = 16 } };

    const template: css_grid.Template = .{ .columns = &.{.{ .track = .fixed(60) }} };

    pub fn render(_: *Grid, ui: *Ui, props: Props) !void {
        const grid = ui.open(.{ .grid = &template });
        defer ui.close(grid);
        ui.write(words, props.look);
    }
};

test "a text that sets no wrap wraps in a grid cell narrower than it" {
    var window = try open(Grid, .{}, null);
    defer window.deinit();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 32 }, rectOf(&window, 1));
    var stays = try open(Grid, .{ .look = .{ .size = 16, .wrap = .none } }, null);
    defer stays.deinit();
    try testing.expectEqual(16, rectOf(&stays, 1).h);
}

/// A text in a box with padding, in a plain column 60 wide: the box fits
/// its content, so it shrinks to the column and the text wraps in it. The
/// box is element 1 and the text element 2.
const Card = struct {
    pub const Props = struct {};

    pub fn render(_: *Card, ui: *Ui, _: Props) !void {
        const column = ui.open(.{ .width = .{ .fixed = 60 } });
        defer ui.close(column);
        const card = ui.open(.{ .padding = .all(5) });
        defer ui.close(card);
        ui.write(words, .{ .size = 16 });
    }
};

test "a box that fits its content shrinks to its column, and a text in it wraps" {
    var window = try open(Card, .{}, null);
    defer window.deinit();
    // The card takes the column's 60, and the text the 50 inside it, where
    // no two words share a row: three rows.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 58 }, rectOf(&window, 1));
    try testing.expectEqual(Rect{ .x = 5, .y = 5, .w = 50, .h = 48 }, rectOf(&window, 2));
}

/// A text stack that draws "W" in a face of its own, which reaches 16 above
/// the baseline and 8 below at 16 pixels where the font reaches 12 and 4, and
/// counts each glyph it draws so. Every other call passes to the testing stack.
const FallbackText = struct {
    inner: TestText,
    runs: u32 = 0,

    const TestText = @import("../testing.zig").Backend.Text;
    const face: text.FontId = @fromBackingInt(std.math.maxInt(u16));

    pub const Options = TestText.Options;

    pub fn init(gpa: std.mem.Allocator, io: std.Io, options: Options) !FallbackText {
        return .{ .inner = try .init(gpa, io, options) };
    }

    pub fn deinit(stack: *FallbackText) void {
        stack.inner.deinit();
    }

    pub fn matchFont(stack: *FallbackText, font: text.Font) !text.FontId {
        return stack.inner.matchFont(font);
    }

    pub fn metrics(stack: *FallbackText, font: text.FontId, px: f32) text.Metrics {
        if (font == face) return .{ .ascent = px, .descent = px / 2, .line_gap = 0 };
        return stack.inner.metrics(font, px);
    }

    pub fn shape(stack: *FallbackText, gpa: std.mem.Allocator, bytes: []const u8, font: text.FontId, px: f32, direction: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) !void {
        const first = out.items.len;
        try stack.inner.shape(gpa, bytes, font, px, direction, out);
        for (out.items[first..]) |*glyph| {
            if (glyph.glyph != 'W') continue;
            glyph.font = face;
            stack.runs +%= 1;
        }
    }

    pub fn rasterize(stack: *FallbackText, gpa: std.mem.Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) !text.GlyphImage {
        return stack.inner.rasterize(gpa, key, out);
    }

    pub fn fallbacks(stack: *const FallbackText) u32 {
        return stack.runs;
    }
};

/// The testing backend with `FallbackText` for its text stack.
const FallbackBackend = struct {
    pub const Platform = @import("../testing.zig").Backend.Platform;
    pub const Renderer = @import("../testing.zig").Backend.Renderer;
    pub const Text = FallbackText;
};

test "only the rows of a text that a fallback face draws in grow (CSS 2.2 §10.8)" {
    var window: Core.Window(FallbackBackend) = try .init(testing.allocator, testing.io, Column, .{ .width = 64, .text = "aaa W aaa aaa" }, .{});
    defer window.deinit();
    try window.frame();
    // The rows are "aaa W" and "aaa aaa". The face of "W" makes the first
    // 24 tall with its baseline 16 down, and the second keeps the font's
    // 16 with its baseline 12 below its top.
    try testing.expectEqual(40, window.core.views.items(.tape)[Core.root].nodes.items(.rect)[1].h);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var bottoms: std.ArrayList(f32) = .empty;
    defer bottoms.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .glyph) try bottoms.append(testing.allocator, record.rect.y + record.rect.h);
    }
    // Every glyph's bottom is its row's baseline: "aaa" and "W", then
    // "aaa" and "aaa".
    try testing.expectEqualSlices(f32, &.{ 16, 16, 16, 16, 36, 36, 36, 36, 36, 36 }, bottoms.items);
}

/// A paragraph of "a" and an inline box that holds "W", whose text has
/// `line_height`.
const Beside = struct {
    pub const Props = struct { outer: f32, inner: f32 };

    pub fn render(_: *Beside, ui: *Ui, props: Props) !void {
        const outer = ui.open(.{ .display = .block });
        defer ui.close(outer);
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.write("a", .{ .size = 16, .line_height = props.outer });
        const inside = ui.open(.{});
        defer ui.close(inside);
        ui.write("W", .{ .size = 16, .line_height = props.inner });
    }
};

test "a line grows to a fallback face only where the text it draws has the line height of its font (CSS 2.2 §10.8)" {
    const tiny = style.line_height.times(0.01);
    for ([_][3]f32{ .{ 0, 0, 24 }, .{ 0, tiny, 16 }, .{ 16, 0, 24 } }) |case| {
        var window: Core.Window(FallbackBackend) = try .init(testing.allocator, testing.io, Beside, .{ .outer = case[0], .inner = case[1] }, .{});
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(case[2], window.core.views.items(.tape)[Core.root].nodes.items(.rect)[1].h);
    }
}

/// A paragraph 16 wide of "WW" and "aa" under an annotation "1" 8 tall.
const Annotated = struct {
    pub const Props = struct {};

    pub fn render(_: *Annotated, ui: *Ui, _: Props) !void {
        const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 16 } });
        defer ui.close(outer);
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("WW ", .{});
        const ruby = ui.open(.{ .display = .ruby });
        defer ui.close(ruby);
        ui.write("aa", .{});
        const annotation = ui.openParagraph(.{ .display = .ruby_text }, .{});
        defer ui.closeParagraph(annotation);
        ui.styleText(.{ .size = 8 });
        ui.write("1", .{});
    }
};

test "an annotation takes no room that a fallback face of the line before fills (css-ruby-1 §3.4)" {
    var window: Core.Window(FallbackBackend) = try .init(testing.allocator, testing.io, Annotated, .{}, .{});
    defer window.deinit();
    try window.frame();
    // 24 for the face of "W", 8 for the annotation and 16 for the font.
    try testing.expectEqual(48, window.core.views.items(.tape)[Core.root].nodes.items(.rect)[1].h);
}

/// A paragraph 160 wide that a float 100 wide and 8 tall starts, then
/// "aaaaaaaaaaaa bb", whose first word is 96 wide: too wide for the 60
/// beside the float. The paragraph is element 1, the float element 2.
const FloatFirst = struct {
    pub const Props = struct {};

    pub fn render(_: *FloatFirst, ui: *Ui, _: Props) !void {
        const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 160 } });
        defer ui.close(outer);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = 8 } }));
        ui.write("aaaaaaaaaaaa bb", .{ .size = 16 });
    }
};

test "a float at the start of a paragraph brings no break before its first word (css-text-3 §5.1)" {
    var window = try open(FloatFirst, .{}, null);
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    // The first word moves down past the float, to 8, as CSS 2.2 §9.5
    // moves a line with no room for its content, and no empty row of 16
    // stands beside the float before it.
    for (records) |record| {
        if (record.kind != .glyph) continue;
        try testing.expectEqual(8, record.rect.y);
        break;
    } else return error.TestExpectedGlyph;
}

/// A paragraph 100 wide, of class `p` for a sheet, that holds a space, a
/// float at the left 100 wide and 50 tall, a space, a float at the right
/// 100 wide and 10 tall, a space and an inline-block 100 wide and 40 tall,
/// as floats-placement-004 of web-platform-tests holds them. The float at
/// the right is element 6 and the inline-block element 8.
const SpacedFloats = struct {
    pub const Props = struct {};

    pub fn render(_: *SpacedFloats, ui: *Ui, _: Props) !void {
        const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
        defer ui.close(outer);
        const p = ui.openParagraph(.{ .classes = &p_class }, .{});
        defer ui.closeParagraph(p);
        ui.write(" ", .{ .size = 16 });
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 } }));
        ui.write(" ", .{ .size = 16 });
        ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 100 }, .height = .{ .fixed = 10 } }));
        ui.write(" ", .{ .size = 16 });
        ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } }));
    }
};

test "a collapsible space after a float at the start of a line goes, as the one before it does (css-text-3 §4.1.1)" {
    var window = try open(SpacedFloats, .{}, ".p { line-height: 0; white-space: normal }");
    defer window.deinit();
    // Every space stands at the start of the first line, with only floats
    // between them, so the line holds nothing and is no taller than 0. The
    // float at the right finds no room beside the one at the left and goes
    // under it, at 50, and the inline-block finds none beside either until
    // 60.
    try testing.expectEqual(Rect{ .x = 0, .y = 50, .w = 100, .h = 10 }, rectOf(&window, 6));
    try testing.expectEqual(Rect{ .x = 0, .y = 60, .w = 100, .h = 40 }, rectOf(&window, 8));
}

test "a line height of no length is as low as the number 0, and not normal (CSS 2.2 §10.8.1)" {
    inline for (.{ "0", "0px", "0em", "0%", "calc(4px - 4px)" }) |height| {
        var window = try open(SpacedFloats, .{}, ".p { line-height: " ++ height ++ "; white-space: normal }");
        defer window.deinit();
        try testing.expectEqual(Rect{ .x = 0, .y = 50, .w = 100, .h = 10 }, rectOf(&window, 6));
    }
}

/// A paragraph 100 wide of "x " and an inline-block that holds
/// "aaa bbb ccc ddd", 120 wide. The inline-block is element 4 and its text
/// element 5.
const InlineBlock = struct {
    pub const Props = struct {};

    pub fn render(_: *InlineBlock, ui: *Ui, _: Props) !void {
        const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
        defer ui.close(outer);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("x ", .{ .size = 16 });
        const block = ui.open(.{ .display = .inline_block });
        defer ui.close(block);
        ui.write("aaa bbb ccc ddd", .{ .size = 16 });
    }
};

test "an inline-block takes the paragraph's width and a text in it wraps" {
    var window = try open(InlineBlock, .{}, null);
    defer window.deinit();
    // The inline-block takes min(max-content, max(min-content, 100)), 100,
    // where its text takes the rows "aaa bbb ccc" and "ddd", and it starts
    // the second line, as it does not fit after "x ".
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 100, .h = 32 }, rectOf(&window, 4));
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 100, .h = 32 }, rectOf(&window, 5));
}

/// A row as wide as the window that lines up the first baselines of a text and
/// of a view, whose text stands 10 lower. With `is_table`, each stands in a
/// cell of a table's row.
const Aligned = struct {
    pub const Props = struct { is_table: bool = false };

    pub fn render(_: *Aligned, ui: *Ui, props: Props) !void {
        if (!props.is_table) {
            const row = ui.open(.{ .direction = .row, .width = .fill, .align_cross = .baseline });
            defer ui.close(row);
            ui.write("ab", .{ .size = 16 });
            _ = ui.mount(Padded, .{}, .{});
            return;
        }
        const table = ui.open(.{ .display = .table, .width = .fill });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        {
            const cell = ui.open(.{ .display = .table_cell });
            defer ui.close(cell);
            ui.write("ab", .{ .size = 16 });
        }
        const cell = ui.open(.{ .display = .table_cell, .width = .{ .fixed = 60 } });
        defer ui.close(cell);
        _ = ui.mount(Padded, .{}, .{});
    }

    const Padded = struct {
        pub const Props = struct {};

        pub fn render(_: *Padded, ui: *Ui, _: Padded.Props) !void {
            const box = ui.open(.{ .padding = .{ .top = 10, .bottom = 3 } });
            defer ui.close(box);
            ui.write("cd", .{ .size = 16 });
        }
    };
};

test "a view that a resize leaves as it was keeps its baseline, also where the cache dropped its line" {
    for ([_]bool{ false, true }, [_]usize{ 1, 3 }, [_]usize{ 2, 5 }) |is_table, beside, view| {
        var window = try open(Aligned, .{ .is_table = is_table }, null);
        defer window.deinit();
        try testing.expectEqual(10, rectOf(&window, beside).y);
        for ([_]bool{ false, true }, [_]f32{ 500, 510 }) |is_dropped, width| {
            if (is_dropped) window.text.lines.clearRetainingCapacity(testing.allocator);
            try window.resize(.{ .w = width, .h = 300 }, 1);
            try window.frame();
            try testing.expectEqual(10, rectOf(&window, beside).y);
            try testing.expectEqual(0, rectOf(&window, view).y);
        }
    }
}
