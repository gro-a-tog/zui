//! Text in a frame, from `Ui.write` to the records a renderer draws, on the
//! testing backend. Its text stack makes every glyph half as wide as the
//! font size and a line as high as the font size, and it counts the calls
//! made to it, so each test works its numbers out by hand.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Window = @import("../testing.zig").Window;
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
    try testing.expectEqual(geometry.Size{ .w = 40, .h = 16 }, window.text.measure(try window.text.line(gpa, .none, "hello", .{}, 16), null));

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
    // The default color is opaque black.
    try testing.expectEqual(Color.rgb(0x000000), records[0].color);
    try testing.expectEqual(Rect{ .x = 10, .y = 0, .w = 10, .h = 15 }, records[1].rect);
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
    // shapes a line, so the measured frames start after it.
    count = 1;
    window.invalidate();
    try window.frame();
    for ([_]u32{ 0, 1, 0, 0 }) |next| {
        count = next;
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
    try testing.expectEqual(6, window.renderer.draws);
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
