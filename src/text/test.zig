//! Text in a frame, from `Ui.write` to the records a renderer draws, on the
//! testing backend. Its text stack makes every glyph half as wide as the
//! font size and a line as high as the font size, and it counts the calls
//! made to it, so each test works its numbers out by hand.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const backend = @import("../backend.zig");
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const software = @import("../software/root.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const TestBackend = @import("../testing.zig").Backend;
const Ui = @import("../Ui.zig");
const FallbackText = @import("../testing.zig").FallbackBackend.Text;
const Window = @import("../testing.zig").Window;
const WindowOf = @import("../Window.zig").Window;
const Color = geometry.Color;
const Rect = geometry.Rect;
const Record = scene.Record;

const ink: Color = .rgb(0x102030);

/// One text in a box with padding, so that the text does not start at the
/// origin.
const Label = struct {
    pub const Props = struct { text: []const u8, look: style.Text = .{ .size = 16, .color = ink } };

    pub fn render(_: *Label, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .padding = .all(10), .background = .rgb(0xeeeeee) });
        defer ui.close(box);
        ui.write(props.text, props.look);
    }
};

/// The rectangle layout gave element `node` of the root view.
fn rectOf(window: *const Window, node: usize) Rect {
    return window.core.views.items(.tape)[0].nodes.items(.rect)[node];
}

/// What the text stack was asked to do so far.
const Calls = struct {
    match: usize,
    shape: usize,
    rasterize: usize,

    fn of(window: *const Window) Calls {
        const stack = &window.text.stack;
        return .{ .match = stack.match_calls, .shape = stack.shape_calls, .rasterize = stack.rasterize_calls };
    }
};

test "a label's rectangle is the measured size of its text, and its glyphs are painted there" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Label, .{ .text = "hello" }, .{});
    defer window.deinit();
    try window.frame();

    // Five glyphs of 8 by a line of 16, inside a padding of 10.
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 40, .h = 16 }, rectOf(&window, 1));
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 36 }, rectOf(&window, 0));
    try testing.expectEqual(geometry.Size{ .w = 40, .h = 16 }, window.text.measure(try window.text.line(gpa, .none, "hello", .{}, 16, null, .{}), null, .{}));

    // The box, then a glyph for each letter: a box of 8 by 12 that stands on
    // the baseline, 12 below the top of the line. The two "l" share texels.
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(6, records.len);
    try testing.expectEqual(Record.Kind.quad, records[0].kind);
    for (records[1..], 0..) |record, index| {
        try testing.expectEqual(Record.Kind.glyph, record.kind);
        try testing.expectEqual(Rect{ .x = 10 + 8 * @as(f32, @floatFromInt(index)), .y = 10, .w = 8, .h = 12 }, record.rect);
        try testing.expectEqual(ink, record.color);
    }
    try testing.expectEqual(records[3].a, records[4].a);
    try testing.expect(!std.meta.eql(records[1].a, records[2].a));
    try testing.expectEqual(Calls{ .match = 1, .shape = 1, .rasterize = 4 }, Calls.of(&window));
}

test "a view that declares only text is placed and drawn" {
    const Bare = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            ui.write("ab", .{ .size = 20 });
        }
    };
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Bare, .{}, .{});
    defer window.deinit();
    try window.frame();

    try testing.expectEqual(1, window.core.stats.placements);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 20, .h = 20 }, rectOf(&window, 0));
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 20, .h = 20 }, window.core.scene.segments.items[0].bounds);
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(2, records.len);
    try testing.expectEqual(Color.rgb(0x000000), records[0].color);
    try testing.expectEqual(Rect{ .x = 10, .y = 0, .w = 10, .h = 15 }, records[1].rect);
}

test "a line height sets how high each row is, and the text sits in the middle of its row" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Label, .{
        .text = "ab\ncd",
        .look = .{ .size = 16, .line_height = 24, .color = ink },
    }, .{ .scale = 2 });
    defer window.deinit();
    try window.frame();

    // Two rows of 24 where the font alone gives 16, with 4 above the glyphs
    // of each.
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 16, .h = 48 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(Rect{ .x = 10, .y = 14, .w = 8, .h = 12 }, records[1].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 38, .w = 8, .h = 12 }, records[3].rect);
}

/// A counter, as the design's first example declares it: a formatted text
/// that changes and a label that does not.
const Counter = struct {
    pub const Props = struct { count: *const u32 };

    pub fn render(_: *Counter, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .gap = 4 });
        defer ui.close(column);
        ui.print("Clicked {d} times", .{props.count.*}, .{ .size = 16 });
        ui.write("Increment", .{ .size = 16 });
    }
};

test "print formats its arguments into the tape" {
    const gpa = testing.allocator;
    var count: u32 = 7;
    var window: Window = try .init(gpa, testing.io, Counter, .{ .count = &count }, .{});
    defer window.deinit();
    try window.frame();

    const tape = &window.core.views.items(.tape)[0];
    try testing.expectEqualStrings("Clicked 7 timesIncrement", tape.bytes.items);
    try testing.expectEqualStrings("Clicked 7 times", tape.textBytes(tape.texts.items[0]));
    try testing.expectEqualStrings("Increment", tape.textBytes(tape.texts.items[1]));
    // Fifteen glyphs of 8, and under them, 4 lower than one line, nine.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 120, .h = 16 }, rectOf(&window, 1));
    try testing.expectEqual(Rect{ .x = 0, .y = 20, .w = 72, .h = 16 }, rectOf(&window, 2));
}

test "a text that changes is shaped again alone, and a text that does not costs no call to the stack" {
    const gpa = testing.allocator;
    var count: u32 = 7;
    var window: Window = try .init(gpa, testing.io, Counter, .{ .count = &count }, .{});
    defer window.deinit();
    try window.frame();
    const cold = Calls.of(&window);
    try testing.expectEqual(1, cold.match);
    try testing.expectEqual(2, cold.shape);

    // The body runs again and declares the same two texts.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqual(cold, Calls.of(&window));

    // One text changes. It is shaped, and its one new glyph is rasterized.
    count = 8;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(Calls{ .match = 1, .shape = 3, .rasterize = cold.rasterize + 1 }, Calls.of(&window));

    // A count that was shown before is found again.
    count = 7;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(Calls{ .match = 1, .shape = 3, .rasterize = cold.rasterize + 1 }, Calls.of(&window));
    const tape = &window.core.views.items(.tape)[0];
    try testing.expectEqualStrings("Clicked 7 times", tape.textBytes(tape.texts.items[0]));
}

test "a warm frame with text allocates nothing and looks up no glyph" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var count: u32 = 0;
    var window: Window = try .init(failing.allocator(), testing.io, Counter, .{ .count = &count }, .{});
    defer window.deinit();
    const cold = failing;
    try window.frame();
    try testing.expect(failing.allocations > cold.allocations);

    // Counts of the same length, then a count shown before: each frame
    // declares no more than a frame before it did. The first new count
    // shapes a line, so the measured frames start after it. A hundred
    // frames show that nothing grows a little in each.
    count = 1;
    window.invalidate();
    try window.frame();
    for (0..100) |frame| {
        count = @intFromBool(frame % 3 == 1);
        const before = failing;
        const lookups = window.text.atlas.lookups;
        const calls = Calls.of(&window);
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
        try testing.expectEqual(lookups, window.text.atlas.lookups);
        try testing.expectEqual(calls, Calls.of(&window));
    }
    try testing.expectEqual(102, window.renderer.draws);
}

test "the tape keeps the text, so a body may format it into a buffer of its own" {
    const Scratch = struct {
        pub const Props = struct { value: u32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            var buffer: [16]u8 = undefined;
            ui.write(std.mem.print(&buffer, "n={d}", .{props.value}) catch unreachable, .{ .size = 16 });
            @memset(&buffer, 'x');
        }
    };
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Scratch, .{ .value = 42 }, .{});
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    // "n=42" and no "x": four glyphs, of which none repeats.
    try testing.expectEqual(4, records.len);
    try testing.expectEqual(4, window.text.stack.rasterize_calls);
    const tape = &window.core.views.items(.tape)[0];
    try testing.expectEqualStrings("n=42", tape.bytes.items);
}

/// Rows that are views, each a background with a text over it.
const List = struct {
    pub const Props = struct { names: []const []const u8, revision: u32 = 0 };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill });
        defer ui.close(column);
        for (props.names, 0..) |name, index| {
            _ = ui.mount(Item, .{ .name = name }, .{ .id = .index(index), .width = .fill });
        }
    }

    const Item = struct {
        pub const Props = struct { name: []const u8 };

        pub fn render(_: *Item, ui: *Ui, props: Item.Props) !void {
            const row = ui.open(.{ .width = .fill, .padding = .all(2), .background = .rgb(0x202020) });
            defer ui.close(row);
            ui.write(props.name, .{ .size = 16, .color = .rgb(0xffffff) });
        }
    };
};

test "a text is painted after the box it is declared in, in the segment of its view" {
    const gpa = testing.allocator;
    var names = [_][]const u8{ "ab", "cde" };
    var window: Window = try .init(gpa, testing.io, List, .{ .names = &names }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const kinds = [_]Record.Kind{ .quad, .glyph, .glyph, .quad, .glyph, .glyph, .glyph };
    try testing.expectEqual(kinds.len, records.len);
    for (kinds, records) |kind, record| try testing.expectEqual(kind, record.kind);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 100, .h = 20 }, records[0].rect);
    try testing.expectEqual(Rect{ .x = 2, .y = 2, .w = 8, .h = 12 }, records[1].rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 20, .w = 100, .h = 20 }, records[3].rect);
    try testing.expectEqual(Rect{ .x = 18, .y = 22, .w = 8, .h = 12 }, records[6].rect);

    // A row whose name changes runs, is shaped and painted alone.
    const segments = window.core.scene.segments.items;
    const generations = .{ segments[1].generation, segments[2].generation };
    names[1] = "cdf";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, window.core.stats.views_rendered);
    try testing.expectEqual(2, window.core.stats.segments_painted);
    try testing.expectEqual(3, window.text.stack.shape_calls);
    try testing.expectEqual(generations[0], segments[1].generation);
    try testing.expect(generations[1] != segments[2].generation);
}

test "text is shaped at its size in device pixels and laid out in logical ones" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Label, .{ .text = "ab" }, .{ .scale = 2 });
    defer window.deinit();
    try window.frame();

    // The same rectangles as at scale 1, from glyphs twice as large.
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 16, .h = 16 }, rectOf(&window, 1));
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(Rect{ .x = 18, .y = 10, .w = 8, .h = 12 }, records[2].rect);
        try testing.expectEqual([2]u16{ 16, 24 }, records[2].a[2..4].*);
    }
    try testing.expectEqual(1, window.text.stack.shape_calls);

    // A new scale shapes the text again, at the new size, and runs no body.
    try window.resize(.{ .w = 800, .h = 600 }, 1.5);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(2, window.text.stack.shape_calls);
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 16, .h = 16 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual([2]u16{ 12, 18 }, records[2].a[2..4].*);
    for (records) |record| {
        const right = (record.rect.x + record.rect.w) * 1.5;
        try testing.expectEqual(@round(right), right);
    }
}

test "a frame that runs out of memory while it declares or shapes text fails, and the next one is whole" {
    const gpa = testing.allocator;
    var count: u32 = 3;

    var whole: Window = try .init(gpa, testing.io, Counter, .{ .count = &count }, .{});
    defer whole.deinit();
    try whole.frame();
    const expected = try whole.renderer.records(gpa);
    defer gpa.free(expected);

    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing: testing.FailingAllocator = .init(gpa, .{ .fail_index = fail_index });
        var window = Window.init(failing.allocator(), testing.io, Counter, .{ .count = &count }, .{}) catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            continue;
        };
        defer window.deinit();
        if (window.frame()) |_| break else |err| try testing.expectEqual(error.OutOfMemory, err);
        try testing.expectEqual(0, window.renderer.draws);

        failing.fail_index = std.math.maxInt(usize);
        try window.frame();
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expectEqualSlices(Record, expected, records);
    }
    try testing.expect(fail_index > 20);
}

const pangram = "the quick brown fox jumps over the lazy dog and then it naps in the warm sun";

/// A paragraph that wraps in a column, with a box under it.
const Page = struct {
    pub const Props = struct {
        /// The width of the column, or null to fill the window.
        column: ?f32 = null,
        look: style.Text = .{ .size = 16, .width = .fill, .wrap = .words },
        text: []const u8 = pangram,
        /// Counts the runs of the body.
        runs: ?*u32 = null,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        if (props.runs) |runs| runs.* += 1;
        const column = ui.open(.{ .width = if (props.column) |width| .{ .fixed = width } else .fill });
        defer ui.close(column);
        ui.write(props.text, props.look);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 }, .background = .rgb(0x336699) }));
    }
};

/// The glyph records among `records`.
fn glyphsOf(records: []const Record) []const Record {
    var end = records.len;
    while (end > 0 and records[end - 1].kind != .glyph) end -= 1;
    var start: usize = 0;
    while (start < end and records[start].kind != .glyph) start += 1;
    return records[start..end];
}

test "a paragraph in a column of 200 wraps to rows no wider than 200, and is as high as its rows" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Page, .{ .column = 200 }, .{});
    defer window.deinit();
    try window.frame();

    // A row holds 25 glyphs of 8. The rows are "the quick brown fox jumps",
    // "over the lazy dog and", "then it naps in the warm" and "sun".
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 200, .h = 4 * 16 }, rectOf(&window, 1));
    try testing.expectEqual(Rect{ .x = 0, .y = 64, .w = 200, .h = 10 }, rectOf(&window, 2));

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    // Every letter, and no space.
    try testing.expectEqual(60, glyphs.len);
    var widths: [4]f32 = @splat(0);
    for (glyphs) |glyph| {
        const row: usize = @trunc(glyph.rect.y / 16);
        try testing.expectEqual(@as(f32, @floatFromInt(row)) * 16, glyph.rect.y);
        try testing.expect(glyph.rect.x >= 0);
        widths[row] = @max(widths[row], glyph.rect.x + glyph.rect.w);
    }
    try testing.expectEqual([4]f32{ 200, 21 * 8, 24 * 8, 3 * 8 }, widths);
    // Wrapping shapes nothing: the text was shaped once, on one long line.
    try testing.expectEqual(1, window.text.stack.shape_calls);
}

test "a resize that narrows a paragraph wraps it again and runs no body" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var window: Window = try .init(gpa, testing.io, Page, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, runs);
    // Fifty glyphs fit a row: "… dog and" is 47, and the rest is 28.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 400, .h = 2 * 16 }, rectOf(&window, 1));
    try testing.expectEqual(Rect{ .x = 0, .y = 32, .w = 400, .h = 10 }, rectOf(&window, 2));
    const calls = Calls.of(&window);

    try window.resize(.{ .w = 200, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(1, runs);
    try testing.expectEqual(1, window.core.stats.segments_painted);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 200, .h = 4 * 16 }, rectOf(&window, 1));
    try testing.expectEqual(Rect{ .x = 0, .y = 64, .w = 200, .h = 10 }, rectOf(&window, 2));
    // The stack is asked nothing: the rows are cut from the shaped line and
    // every glyph is in the atlas.
    try testing.expectEqual(calls, Calls.of(&window));
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        const glyphs = glyphsOf(records);
        try testing.expectEqual(60, glyphs.len);
        for (glyphs) |glyph| try testing.expect(glyph.rect.x + glyph.rect.w <= 200);
        // "sun" is the fourth row.
        try testing.expectEqual(Rect{ .x = 0, .y = 48, .w = 8, .h = 12 }, glyphs[57].rect);
    }

    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 400, .h = 2 * 16 }, rectOf(&window, 1));
    try testing.expectEqual(calls, Calls.of(&window));
}

test "a text that does not wrap stays on one row and runs past a box that is too narrow" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Page, .{
        .column = 80,
        .look = .{ .size = 16, .width = .fill, .wrap = .none },
        .text = "aaaa bbbb cccc",
    }, .{});
    defer window.deinit();
    try window.frame();

    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 80, .h = 16 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    try testing.expectEqual(12, glyphs.len);
    try testing.expectEqual(Rect{ .x = 13 * 8, .y = 0, .w = 8, .h = 12 }, glyphs[11].rect);
    // The segment's bounds hold the text that runs past its element.
    try testing.expectEqual(14 * 8, window.core.scene.segments.items[0].bounds.w);
}

test "a text that fits its content wraps at its max" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Page, .{
        .look = .{ .size = 16, .width = .{ .fit = .{ .max = 60 } }, .wrap = .words },
        .text = "aaa bbb ccc",
    }, .{});
    defer window.deinit();
    try window.frame();

    // Seven glyphs fit in 60: "aaa bbb", then "ccc".
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 2 * 16 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    try testing.expectEqual(9, glyphs.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 8, .h = 12 }, glyphs[6].rect);
}

test "a text that fits its content takes no more than its column and wraps in it" {
    var window: Window = try .init(testing.allocator, testing.io, Page, .{
        .column = 60,
        .look = .{ .size = 16, .wrap = .words },
        .text = "aaa bbb ccc",
    }, .{});
    defer window.deinit();
    try window.frame();
    // Its 88 pixels shrink to the column's 60, which holds "aaa bbb" and
    // then "ccc" (css-sizing-3 §5.1).
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 2 * 16 }, rectOf(&window, 1));
}

test "a hard line break starts a row whether the text wraps or not" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Page, .{ .look = .{ .size = 16 }, .text = "ab\ncde" }, .{});
    defer window.deinit();
    try window.frame();

    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 3 * 8, .h = 2 * 16 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    try testing.expectEqual(5, glyphs.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 8, .h = 12 }, glyphs[2].rect);
}

test "a word wider than its box runs past it on a row of its own" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Page, .{ .column = 40, .text = "abcdefghij kl" }, .{});
    defer window.deinit();
    try window.frame();

    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 40, .h = 2 * 16 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    try testing.expectEqual(Rect{ .x = 9 * 8, .y = 0, .w = 8, .h = 12 }, glyphs[9].rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 8, .h = 12 }, glyphs[10].rect);
    try testing.expectEqual(10 * 8, window.core.scene.segments.items[0].bounds.w);
}

/// Labels in a column, each filling its width and ending in an ellipsis
/// where it does not fit, and a paragraph cut to two rows under them.
const Cuts = struct {
    pub const Props = struct {
        /// The width of the column, or null to fill the window.
        column: ?f32 = null,
        paragraph: bool = false,
        /// Counts the runs of the body.
        runs: ?*u32 = null,
        /// Where the labels show their ellipsis.
        overflow: style.Text.Overflow = .ellipsis,
        /// How far right of the window's left the column stands, or null
        /// for at its left.
        shift: ?*const f32 = null,
    };

    /// Fourteen glyphs, nine, and two: 112, 72 and 16 wide.
    const labels = [_][]const u8{ "aaaa bbbb cccc", "dddd eeee", "ff" };

    pub fn render(_: *Cuts, ui: *Ui, props: Props) !void {
        if (props.runs) |runs| runs.* += 1;
        const column = ui.open(.{ .width = if (props.column) |width| .{ .fixed = width } else .fill, .margin = .{ .left = .{ .fixed = if (props.shift) |shift| shift.* else 0 } } });
        defer ui.close(column);
        for (labels) |label| ui.write(label, .{ .size = 16, .color = ink, .wrap = .none, .width = .fill, .overflow = props.overflow });
        if (props.paragraph) {
            ui.write(pangram, .{ .size = 16, .color = ink, .width = .fill, .wrap = .words, .overflow = .ellipsis, .max_lines = 2 });
        }
    }
};

/// The atlas's rectangle for the ellipsis of the testing stack at 16 pixels,
/// as a record holds it.
fn ellipsisSource(window: *const Window) [4]u16 {
    const glyph = window.text.atlas.glyphs.get(.{ .font = @fromBackingInt(0), .glyph = 0x2026, .size = 16 * 64, .subpixel_x = 0 }).?;
    return .{ glyph.rect.x, glyph.rect.y, glyph.rect.w, glyph.rect.h };
}

/// Fails unless every one of `glyphs` lies inside `box`.
fn expectInside(box: Rect, glyphs: []const Record) !void {
    for (glyphs) |glyph| {
        try testing.expect(glyph.rect.x >= box.x and glyph.rect.y >= box.y);
        try testing.expect(glyph.rect.x + glyph.rect.w <= box.x + box.w);
        try testing.expect(glyph.rect.y + glyph.rect.h <= box.y + box.h);
    }
}

test "a label in a box too narrow for it ends in an ellipsis, and its glyphs stay inside the box" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Cuts, .{ .column = 80 }, .{});
    defer window.deinit();
    try window.frame();

    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 80, .h = 16 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    // "aaaa bbbb" and the ellipsis fill 80, then "dddd eeee" fits as it is,
    // and so does "ff".
    try testing.expectEqual(8 + 1 + 8 + 2, glyphs.len);
    try expectInside(rectOf(&window, 1), glyphs[0..9]);
    try expectInside(rectOf(&window, 2), glyphs[9..17]);
    try testing.expectEqual(Rect{ .x = 72, .y = 0, .w = 8, .h = 12 }, glyphs[8].rect);
    try testing.expectEqual(ellipsisSource(&window), glyphs[8].a);
    for (glyphs[9..]) |glyph| try testing.expect(!std.meta.eql(ellipsisSource(&window), glyph.a));
    try testing.expectEqual(80, window.core.scene.segments.items[0].bounds.w);
    // Three lines and one ellipsis, which every label of the font shares.
    try testing.expectEqual(4, window.text.stack.shape_calls);
}

test "a paragraph cut to three lines has three rows, and the third ends in an ellipsis" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Page, .{
        .column = 200,
        .look = .{ .size = 16, .width = .fill, .wrap = .words, .overflow = .ellipsis, .max_lines = 3 },
    }, .{});
    defer window.deinit();
    try window.frame();

    // Of "the quick brown fox jumps", "over the lazy dog and", "then it naps
    // in the warm" and "sun", the first three stay. The third is 192 wide
    // and leaves room for the ellipsis in 200.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 200, .h = 3 * 16 }, rectOf(&window, 1));
    try testing.expectEqual(Rect{ .x = 0, .y = 48, .w = 200, .h = 10 }, rectOf(&window, 2));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    try testing.expectEqual(21 + 17 + 19 + 1, glyphs.len);
    try expectInside(rectOf(&window, 1), glyphs);
    try testing.expectEqual(Rect{ .x = 192, .y = 32, .w = 8, .h = 12 }, glyphs[glyphs.len - 1].rect);
    try testing.expectEqual(ellipsisSource(&window), glyphs[glyphs.len - 1].a);
}

test "a resize that narrows a label cuts it again and runs no body" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var window: Window = try .init(gpa, testing.io, Cuts, .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(12 + 8 + 2, glyphsOf(records).len);
    }
    const calls = Calls.of(&window);

    try window.resize(.{ .w = 80, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 80, .h = 16 }, rectOf(&window, 1));
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        const glyphs = glyphsOf(records);
        try testing.expectEqual(8 + 1 + 8 + 2, glyphs.len);
        try expectInside(rectOf(&window, 1), glyphs[0..9]);
        try testing.expectEqual(ellipsisSource(&window), glyphs[8].a);
    }
    // The cut shapes nothing. Only the ellipsis's bitmap is new.
    try testing.expectEqual(calls.shape, window.text.stack.shape_calls);
    try testing.expectEqual(calls.match, window.text.stack.match_calls);
    try testing.expectEqual(calls.rasterize + 1, window.text.stack.rasterize_calls);

    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(1, runs);
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(12 + 8 + 2, glyphsOf(records).len);
}

test "a desktop's text scale lays a label out at that scale and runs no body" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Label, .{ .text = "hello" }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 40, .h = 16 }, rectOf(&window, 1));

    // Five glyphs of 12 by a line of 24, while the padding stays 10.
    window.setDesktopPreferences(.{ .text_scale = 1.5 });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 60, .h = 24 }, rectOf(&window, 1));

    // An app's choice holds over the desktop's.
    window.setPreferences(.{ .text_scale = 1 });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 40, .h = 16 }, rectOf(&window, 1));
}

test "a desktop's text scale shapes a paragraph again at that scale, with its line height, and runs no body" {
    const Prose = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .width = .{ .fixed = 300 } }, .{});
            defer ui.closeParagraph(p);
            ui.write("aaaa bbbb", .{ .size = 10, .line_height = 20, .color = ink });
        }
    };
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Prose, .{}, .{});
    defer window.deinit();
    try window.frame();
    const before = try window.renderer.records(gpa);
    defer gpa.free(before);
    try testing.expectEqual(20, rectOf(&window, 0).h);
    // Nine glyphs of 5, the space among them.
    try testing.expectEqual(40, glyphsOf(before)[glyphsOf(before).len - 1].rect.x);

    window.setDesktopPreferences(.{ .text_scale = 1.5 });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(30, rectOf(&window, 0).h);
    const after = try window.renderer.records(gpa);
    defer gpa.free(after);
    try testing.expectEqual(60, glyphsOf(after)[glyphsOf(after).len - 1].rect.x);
    // Each glyph draws at the scaled size: a glyph three quarters of the
    // size high is 8 at 10 pixels and 11 at 15.
    try testing.expectEqual(8, glyphsOf(before)[0].rect.h);
    try testing.expectEqual(11, glyphsOf(after)[0].rect.h);
}

test "a warm frame with cut text allocates nothing and looks up no glyph" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: Window = try .init(failing.allocator(), testing.io, Cuts, .{ .column = 80, .paragraph = true }, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    for (0..100) |_| {
        const before = failing;
        const lookups = window.text.atlas.lookups;
        const calls = Calls.of(&window);
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
        try testing.expectEqual(lookups, window.text.atlas.lookups);
        try testing.expectEqual(calls, Calls.of(&window));
    }
    // The paragraph keeps two rows: "the quick", and "brown fox" with the
    // ellipsis after it.
    try testing.expectEqual(Rect{ .x = 0, .y = 48, .w = 80, .h = 2 * 16 }, rectOf(&window, 4));
}

test "a label too narrow for its box keeps its end, or its two ends, around the ellipsis inside the box" {
    const gpa = testing.allocator;
    for ([_]style.Text.Overflow{ .ellipsis_start, .ellipsis_middle }, [_][9]f32{
        // "…bbbb cccc": the ellipsis, then nine glyphs from the end.
        .{ 8, 16, 24, 32, 48, 56, 64, 72, 0 },
        // "aaaa…cccc": the blanks beside the ellipsis go too.
        .{ 0, 8, 16, 24, 40, 48, 56, 64, 32 },
    }) |overflow, lefts| {
        var window: Window = try .init(gpa, testing.io, Cuts, .{ .column = 80, .overflow = overflow }, .{});
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        const glyphs = glyphsOf(records);
        // The first label's eight glyphs and its ellipsis, then the two
        // that fit as they are.
        try testing.expectEqual(8 + 1 + 8 + 2, glyphs.len);
        try expectInside(rectOf(&window, 1), glyphs[0..9]);
        for (glyphs[0..9], lefts) |glyph, x| try testing.expectEqual(x, glyph.rect.x);
        try testing.expectEqual(ellipsisSource(&window), glyphs[8].a);
    }
}

test "a warm frame that draws text cut at its start or in its middle again allocates nothing" {
    for ([_]style.Text.Overflow{ .ellipsis_start, .ellipsis_middle }) |overflow| {
        // The column moves by half a pixel each frame, so that each frame
        // makes the records of the rows again from where they stand, and
        // looks their glyphs up in the atlas again.
        var shift: f32 = 0;
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: Window = try .init(failing.allocator(), testing.io, Cuts, .{ .column = 80, .overflow = overflow, .shift = &shift }, .{});
        defer window.deinit();
        try window.frame();
        for (0..2) |_| {
            shift = 0.5 - shift;
            window.invalidate();
            try window.frame();
        }
        for (0..100) |_| {
            const before = failing;
            const calls = Calls.of(&window);
            shift = 0.5 - shift;
            window.invalidate();
            try window.frame();
            try testing.expectEqual(1, window.core.stats.views_rendered);
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.deallocations, failing.deallocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
            try testing.expectEqual(calls, Calls.of(&window));
        }
    }
}

test "a paragraph wraps to its width in device pixels at a scale of 2" {
    const gpa = testing.allocator;
    var window: Window = try .init(gpa, testing.io, Page, .{ .column = 100, .text = "aaaa bbbb cccc dddd" }, .{ .scale = 2 });
    defer window.deinit();
    try window.frame();

    // 100 logical pixels hold twelve and a half glyphs of 8: "aaaa bbbb",
    // then "cccc dddd".
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 100, .h = 2 * 16 }, rectOf(&window, 1));
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const glyphs = glyphsOf(records);
    try testing.expectEqual(16, glyphs.len);
    try testing.expectEqual(Rect{ .x = 8 * 8, .y = 0, .w = 8, .h = 12 }, glyphs[7].rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 8, .h = 12 }, glyphs[8].rect);
}

/// A renderer that draws nothing and counts the atlas uploads it is handed.
const UploadCounter = struct {
    /// The uploads of the last `draw`, and their texels.
    uploads: usize = 0,
    texels: usize = 0,
    draws: usize = 0,

    pub fn init(gpa: Allocator, io: std.Io, surface: backend.Surface, size: [2]u32) error{}!UploadCounter {
        _ = gpa;
        _ = io;
        _ = surface;
        _ = size;
        return .{};
    }

    pub fn deinit(renderer: *UploadCounter) void {
        renderer.* = undefined;
    }

    pub fn resize(renderer: *UploadCounter, size: [2]u32) error{}!void {
        _ = renderer;
        _ = size;
    }

    pub fn draw(renderer: *UploadCounter, drawn: *const scene.Scene) error{}!void {
        renderer.uploads = drawn.uploads.items.len;
        renderer.texels = 0;
        for (drawn.uploads.items) |upload| {
            const len = @as(usize, upload.rect.w) * upload.rect.h;
            // Every upload names texels that are there to copy.
            std.safety.assert(upload.start + len <= drawn.upload_bytes.items.len);
            renderer.texels += len;
        }
        renderer.draws += 1;
    }
};

test "a new glyph's bitmap reaches the renderer once, with the frame that first shows it" {
    const Counted = WindowOf(struct {
        pub const Platform = TestBackend.Platform;
        pub const Renderer = UploadCounter;
        pub const Text = TestBackend.Text;
    });
    var count: u32 = 7;
    var window: Counted = try .init(testing.allocator, testing.io, Counter, .{ .count = &count }, .{});
    defer window.deinit();

    // "Clicked 7 times" has eleven different glyphs that draw, and
    // "Increment" three more. Each is 8 by 12 inside a border of one texel.
    try window.frame();
    try testing.expectEqual(14, window.renderer.uploads);
    try testing.expectEqual(14 * 10 * 14, window.renderer.texels);
    // The window empties the lists once the renderer has drawn.
    try testing.expectEqual(0, window.core.scene.uploads.items.len);
    try testing.expectEqual(0, window.core.scene.upload_bytes.items.len);

    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, window.renderer.uploads);

    count = 8;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.renderer.uploads);
    try testing.expectEqual(3, window.renderer.draws);
}

/// The color of the pixel at `x`, `y` of an image of the software renderer.
fn pixelAt(renderer: *const software.Renderer, x: usize, y: usize) Color {
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

test "the software renderer draws a frame's text from the uploads of that frame" {
    const Drawn = WindowOf(struct {
        pub const Platform = TestBackend.Platform;
        pub const Renderer = software.Renderer;
        pub const Text = TestBackend.Text;
    });
    var window: Drawn = try .init(testing.allocator, testing.io, Label, .{ .text = "a b" }, .{
        .size = .{ .w = 48, .h = 40 },
        .background = .rgb(0xffffff),
    });
    defer window.deinit();
    try window.frame();

    // The box is 44 by 36. The glyphs are boxes of 8 by 12 at 10 and at 26,
    // from 10 down to 22, and the space between them draws nothing.
    const paper: Color = .rgb(0xeeeeee);
    const renderer = &window.renderer;
    try testing.expectEqual(ink, pixelAt(renderer, 10, 10));
    try testing.expectEqual(ink, pixelAt(renderer, 17, 21));
    try testing.expectEqual(paper, pixelAt(renderer, 18, 10));
    try testing.expectEqual(paper, pixelAt(renderer, 25, 21));
    try testing.expectEqual(ink, pixelAt(renderer, 26, 10));
    try testing.expectEqual(ink, pixelAt(renderer, 33, 21));
    try testing.expectEqual(paper, pixelAt(renderer, 34, 21));
    try testing.expectEqual(paper, pixelAt(renderer, 10, 9));
    try testing.expectEqual(paper, pixelAt(renderer, 10, 22));
    try testing.expectEqual(Color.rgb(0xffffff), pixelAt(renderer, 46, 38));

    // A second frame brings no upload, and the picture stays.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(ink, pixelAt(renderer, 10, 10));
    try testing.expectEqual(ink, pixelAt(renderer, 33, 21));
    try testing.expectEqual(paper, pixelAt(renderer, 18, 10));
}

/// Two views side by side, each one line of glyphs so large that eight fill
/// the atlas: at 2,000 pixels a glyph is 1,000 by 1,500, and a page holds
/// two.
const Giants = struct {
    /// `around` is the box around the second line.
    pub const Props = struct { second: *const []const u8, first_runs: *u32, around: *const style.Box = &.{} };

    pub fn render(_: *Giants, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        _ = ui.mount(Line, .{ .text = "abcdef", .runs = props.first_runs }, .{ .id = .named("first") });
        const around = ui.open(props.around.*);
        defer ui.close(around);
        _ = ui.mount(Line, .{ .text = props.second.* }, .{ .id = .named("second") });
    }

    const Line = struct {
        pub const Props = struct { text: []const u8, runs: ?*u32 = null };

        pub fn render(_: *Line, ui: *Ui, props: Line.Props) !void {
            if (props.runs) |runs| runs.* += 1;
            ui.write(props.text, .{ .size = 2000, .color = .rgb(0xffffff) });
        }
    };

    const Shaded = WindowOf(struct {
        pub const Platform = TestBackend.Platform;
        pub const Renderer = software.Renderer;
        pub const Text = FallbackText;
    });

    /// A strip across the tops of the glyphs: every glyph shows, 1,000
    /// pixels each, and the picture stays small.
    const options: Shaded.Options = .{ .size = .{ .w = 9000, .h = 2 }, .background = .rgb(0x000000) };

    /// The shade the strip shows at glyph number `index` from the left.
    fn shadeAt(window: *const Shaded, index: usize) u8 {
        return pixelAt(&window.renderer, index * 1000 + 500, 1).r;
    }

    fn expectShades(window: *const Shaded, expected: []const u8) !void {
        for (expected, 0..) |glyph, index| try testing.expectEqual(FallbackText.shadeOf(glyph), shadeAt(window, index));
        try testing.expectEqual(0, shadeAt(window, expected.len));
    }
};

test "an atlas that fills and starts over repaints every segment that holds glyphs, and the picture is right" {
    const gpa = testing.allocator;
    var second: []const u8 = "gh";
    var first_runs: u32 = 0;
    var window: Giants.Shaded = try .init(gpa, testing.io, Giants, .{ .second = &second, .first_runs = &first_runs }, Giants.options);
    defer window.deinit();
    try window.frame();
    // Eight glyphs fill the four pages.
    try testing.expectEqual(0, window.text.atlas.generation);
    try Giants.expectShades(&window, "abcdefgh");

    // "x" finds no room, so the atlas starts over with "x" where "a" was.
    // The first view did not change, and its records point at the old
    // places, so its segment is painted again.
    const segments = window.core.scene.segments.items;
    const first_segment = window.core.views.items(.segment)[1];
    const generation = segments[first_segment].generation;
    second = "x";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.text.atlas.generation);
    try testing.expectEqual(1, window.core.atlas_generation);
    try testing.expectEqual(1, first_runs);
    try testing.expectEqual(2, window.core.stats.views_rendered);
    try testing.expect(segments[first_segment].generation != generation);
    try Giants.expectShades(&window, "abcdefx");

    // The picture is the one a window draws that showed "x" from the start.
    var fresh_runs: u32 = 0;
    var fresh: Giants.Shaded = try .init(gpa, testing.io, Giants, .{ .second = &second, .first_runs = &fresh_runs }, Giants.options);
    defer fresh.deinit();
    try fresh.frame();
    try testing.expectEqual(0, fresh.text.atlas.generation);
    try testing.expectEqualSlices(u8, fresh.renderer.pixels(), window.renderer.pixels());

    // Every glyph record names the place the atlas holds its glyph at now.
    for (segments[first_segment].records.items, "abcdef") |record, glyph| {
        const held = window.text.atlas.glyphs.get(.{
            .font = try window.text.stack.matchFont(.{}),
            .glyph = glyph,
            .size = text.GlyphKey.sizeFromPixels(2000),
            .subpixel_x = 0,
        }).?;
        try testing.expectEqual(held.page, record.page);
        try testing.expectEqual([4]u16{ held.rect.x, held.rect.y, held.rect.w, held.rect.h }, record.a);
    }

    // "y" takes the last free place, and the frame paints only what ran:
    // the root and the second view.
    const repainted = segments[first_segment].generation;
    second = "y";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.text.atlas.generation);
    try testing.expectEqual(2, window.core.stats.segments_painted);
    try testing.expectEqual(repainted, segments[first_segment].generation);
    try Giants.expectShades(&window, "abcdefy");

    // "z" starts it over again and gets the place that "x" had, so that the
    // record of the one is that of the other.
    second = "xy";
    window.invalidate();
    try window.frame();
    try Giants.expectShades(&window, "abcdefxy");
    const second_segment = window.core.views.items(.segment)[2];
    const was = segments[second_segment].records.items[0];
    second = "zy";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, window.text.atlas.generation);
    try testing.expectEqual(was, segments[second_segment].records.items[0]);
    try Giants.expectShades(&window, "abcdefzy");
}

test "a glyph where the atlas held another shows in an effect group, in a plane there, and before glass" {
    const effects: []const style.Filter = &.{.{ .brightness = 1 }};
    const arounds = [_]style.Box{
        .{ .filter = effects },
        .{ .filter = effects, .transform = .translation(.{ .x = 0, .y = 0, .z = 1 }) },
        .{ .backdrop_filter = effects },
    };
    for (&arounds) |*around| {
        var second: []const u8 = "gh";
        var first_runs: u32 = 0;
        var window: Giants.Shaded = try .init(testing.allocator, testing.io, Giants, .{ .second = &second, .first_runs = &first_runs, .around = around }, Giants.options);
        defer window.deinit();
        try window.frame();
        const line = window.core.views.items(.segment)[2];
        var was: Record = undefined;
        // "x" finds no room and starts the atlas over in its first place. "y"
        // takes the last place, so "z" does what "x" did.
        for ([_][]const u8{ "x", "y", "x", "z" }) |shown| {
            second = shown;
            window.invalidate();
            try window.frame();
            var buffer: [7]u8 = undefined;
            try Giants.expectShades(&window, try std.fmt.bufPrint(&buffer, "abcdef{s}", .{shown}));
            const record = window.core.scene.segments.items[line].records.items[0];
            if (shown[0] == 'z') try testing.expectEqual(was, record);
            was = record;
        }
        try testing.expectEqual(2, window.text.atlas.generation);
    }
}

test "a window whose text does not fit the atlas fails the frame, and draws whole once it fits" {
    const gpa = testing.allocator;
    // Nine glyphs, and the atlas holds eight.
    var second: []const u8 = "ghi";
    var first_runs: u32 = 0;
    var window: Giants.Shaded = try .init(gpa, testing.io, Giants, .{ .second = &second, .first_runs = &first_runs }, Giants.options);
    defer window.deinit();
    try testing.expectError(error.AtlasFull, window.frame());
    try testing.expectError(error.AtlasFull, window.frame());

    // The atlas still holds glyphs of the frames that failed. The next
    // frame starts it over and fits.
    second = "x";
    window.invalidate();
    try window.frame();
    try Giants.expectShades(&window, "abcdefx");
    try testing.expectEqual(window.text.atlas.generation, window.core.atlas_generation);
}

test {
    _ = @import("limits_test.zig");
}
