//! Tests of what a highlight shows, pixel by pixel, against a page that
//! declares the look of the selected part itself. The testing stack draws
//! each letter as a solid box 10 wide and 15 tall at a size of 20, so a line
//! of text stands on a grid of 10.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const image = @import("../image.zig");
const input = @import("../input.zig");
const software = @import("../software/root.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const TestBackend = @import("../testing.zig").Backend;
const Ui = @import("../Ui.zig");
const Window = @import("../Window.zig").Window(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});
const Point = geometry.Point;
const Color = geometry.Color;

/// The line "ab cdef gh * ij" in a paragraph inside a box, where the star is a
/// gray picture 10 wide and 10 tall, and "cdef" has a line under it and one
/// through it.
const Page = struct {
    pub const Props = struct { line: Line.Props, is_mounted: bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const around = ui.open(.{ .classes = &.{.named("around")} });
        defer ui.close(around);
        if (props.is_mounted) _ = ui.mount(Line, props.line, .{ .width = .fill }) else Line.write(ui, props.line);
    }
};

const Line = struct {
    /// With `is_declared` the part from "e" to "i" has the class that gives it
    /// the look of a selection. With `is_nested` the picture is in another box
    /// of the line. With `has_root` a view with the line has a box around it.
    pub const Props = struct { is_declared: bool, is_nested: bool = false, has_root: bool = false };

    /// A gray picture of 10 by 10 as a QOI file: one color, and 99 times the
    /// color before.
    const picture: image.Source = .{ .bytes = "qoif" ++ "\x00\x00\x00\x0a" ++ "\x00\x00\x00\x0a" ++ "\x04\x00" ++ "\xfe\x80\x80\x80" ++ "\xfd\xe4" ++ "\x00\x00\x00\x00\x00\x00\x00\x01" };

    const box: style.Box = .{ .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } };

    pub fn render(_: *Line, ui: *Ui, props: Props) !void {
        if (!props.has_root) return write(ui, props);
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        write(ui, props);
    }

    fn write(ui: *Ui, props: Props) void {
        const p = ui.openParagraph(.{ .classes = &.{.named("p")} }, .{});
        defer ui.closeParagraph(p);
        ui.write("ab ", .{});
        if (!props.is_declared) {
            span(ui, &.{.named("struck")}, "cdef");
            ui.write(" gh ", .{});
            const holder = if (props.is_nested) ui.open(.{ .display = .inline_block }) else null;
            _ = ui.image(picture, box, .{});
            if (holder) |opened| ui.close(opened);
            ui.write(" ij", .{});
            return;
        }
        span(ui, &.{.named("struck")}, "cd");
        span(ui, &.{ .named("struck"), .named("selected") }, "ef");
        {
            const selected = ui.open(.{ .classes = &.{.named("selected")} });
            defer ui.close(selected);
            ui.write(" gh ", .{});
            _ = ui.image(picture, box, .{});
            ui.write(" i", .{});
        }
        ui.write("j", .{});
    }

    fn span(ui: *Ui, classes: []const Tape.Class, bytes: []const u8) void {
        const opened = ui.open(.{ .classes = classes });
        defer ui.close(opened);
        ui.write(bytes, .{});
    }
};

const base =
    \\.p { width: 180px; font-size: 20px; line-height: 20px; color: #101010; white-space: pre }
    \\.struck { text-decoration: underline line-through #0000ff }
    \\
;

const line_size: geometry.Size = .{ .w = 200, .h = 40 };

/// A place for the line, and where a drag from "e" to "i" starts and ends.
const Place = struct {
    css: []const u8 = "",
    from: Point = .{ .x = 61, .y = 20 },
    to: Point = .{ .x = 149, .y = 20 },
    is_mounted: bool = false,
    has_root: bool = false,
};

const places = [_]Place{
    .{},
    .{ .is_mounted = true },
    .{ .css = ".around { opacity: 0.5 }" },
    .{ .css = ".around { overflow: clip; height: 12px }", .from = .{ .x = 61, .y = 15 }, .to = .{ .x = 149, .y = 15 } },
    .{ .css = ".around { position: relative; z-index: 1 }" },
    // The view hands it to the stacking context around its slot.
    .{ .css = ".p { position: relative; z-index: 1 }", .is_mounted = true },
    // It hands on the line, and each part of a word apart from it.
    .{ .css = ".p, .struck { position: relative }", .is_mounted = true, .has_root = true },
    .{ .css = ".around { filter: opacity(0.5) }" },
    .{ .css = ".around { transform: translate(8px, 6px) }", .from = .{ .x = 69, .y = 26 }, .to = .{ .x = 157, .y = 26 } },
    .{ .css = rotated, .from = .{ .x = 40, .y = 61 }, .to = .{ .x = 40, .y = 149 } },
    .{ .css = rotated, .from = .{ .x = 40, .y = 61 }, .to = .{ .x = 40, .y = 149 }, .is_mounted = true },
    // The view draws it in a plane of its own.
    .{ .css = ".p { transform-origin: 0 0; transform: translate(40px, 0) rotate(90deg) }", .from = .{ .x = 40, .y = 61 }, .to = .{ .x = 40, .y = 149 }, .is_mounted = true },
    .{ .css = ".around { writing-mode: vertical-lr } .p { width: auto; height: 180px }", .from = .{ .x = 20, .y = 61 }, .to = .{ .x = 20, .y = 149 } },
};

const rotated = ".around { transform-origin: 0 0; transform: translate(40px, 0) rotate(90deg) }";

/// The page with `sheet` in a window of `size`, drawn once.
fn open(sheet: []const u8, size: geometry.Size, props: Page.Props) !Window {
    return openWith(testing.allocator, sheet, size, props);
}

fn openWith(gpa: std.mem.Allocator, sheet: []const u8, size: geometry.Size, props: Page.Props) !Window {
    var window: Window = try .init(gpa, testing.io, Page, props, .{ .size = size, .background = .rgb(0xffffff), .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn send(window: *Window, events: []const input.Event) !void {
    for (events) |event| {
        try window.dispatch(event);
        try window.frame();
    }
}

fn select(window: *Window, place: Place) !void {
    try send(window, &.{
        .{ .pointer_move = place.from },
        .{ .pointer_button = .{ .position = place.from, .button = .left, .pressed = true } },
        .{ .pointer_move = place.to },
        .{ .pointer_button = .{ .position = place.to, .button = .left, .pressed = false } },
    });
}

fn concat(slices: []const []const u8) ![]u8 {
    return std.mem.concat(testing.allocator, u8, slices);
}

fn pixelAt(window: *const Window, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// Whether each part of `a` is that of `b`, but for the rounding of colors
/// that are translucent and mix in another order.
fn isNear(a: Color, b: Color) bool {
    const Parts = @Vector(3, i32);
    return @reduce(.Max, @abs(Parts{ a.r, a.g, a.b } - Parts{ b.r, b.g, b.b })) <= 1;
}

/// Fails where `selected` shows other pixels than `declared` anywhere but
/// between `gap` and 10 past it along the line, where the picture is.
fn expectSame(selected: *const Window, declared: *const Window, gap: usize, is_down: bool) !void {
    var differing: usize = 0;
    var painted: usize = 0;
    const width, const height = declared.renderer.size;
    for (0..height) |y| for (0..width) |x| {
        const along = if (is_down) y else x;
        if (along >= gap and along < gap + 10) continue;
        const want = pixelAt(declared, x, y);
        painted += @intFromBool(!std.meta.eql(want, .rgb(0xffffff)));
        differing += @intFromBool(!isNear(pixelAt(selected, x, y), want));
    };
    try testing.expect(painted > 500);
    try testing.expectEqual(0, differing);
}

test "a selected part shows as if its element had the look, wherever the line stands (css-pseudo-4 §3.6)" {
    const looks = [_][]const u8{
        "background-color: rgb(0 128 0 / 0.4)",
        "background-color: #ffe000; color: #c00000",
        "background-color: #ffe000",
        "background-color: transparent; color: #c00000",
        "background-color: #303030; color: rgb(255 255 255 / 0.5)",
    };
    for (places, 0..) |place, p| for (looks[0..if (p == 0) looks.len else 2]) |look| {
        errdefer std.debug.print("{s} {s}, mounted: {}\n", .{ place.css, look, place.is_mounted });
        const is_down = place.from.x == place.to.x;
        const size: geometry.Size = if (is_down) .{ .w = 60, .h = 200 } else line_size;
        const line_color = if (std.mem.cut(u8, look, "; color: ")) |cut| cut[1] else "#0000ff";
        const selected_sheet = try concat(&.{ base, place.css, ".p::selection { ", look, " }" });
        defer testing.allocator.free(selected_sheet);
        const declared_sheet = try concat(&.{ base, place.css, ".selected { ", look, " } .struck.selected { text-decoration-color: ", line_color, " }" });
        defer testing.allocator.free(declared_sheet);
        var selected = try open(selected_sheet, size, .{ .line = .{ .is_declared = false, .has_root = place.has_root }, .is_mounted = place.is_mounted });
        defer selected.deinit();
        try testing.expectEqual(null, selected.core.scene.inserted.highlight);
        try select(&selected, place);
        // On the last letter that a press there selects from.
        try testing.expectEqual(.text, selected.cursor());
        var declared = try open(declared_sheet, size, .{ .line = .{ .is_declared = true, .has_root = place.has_root }, .is_mounted = place.is_mounted });
        defer declared.deinit();
        const gap: usize = @trunc((if (is_down) place.to.y else place.to.x) - 29);
        try expectSame(&selected, &declared, gap, is_down);
    };
}

test "a look of an element under the pointer shows in the part that keeps its color, and fades both" {
    const hovered = ".p:hover { color: #00a000 } .around:hover { opacity: 0.6 } ";
    var selected = try open(base ++ hovered ++ ".p::selection { background-color: #ffe000; color: #c00000 }", line_size, .{ .line = .{ .is_declared = false }, .is_mounted = false });
    defer selected.deinit();
    var declared = try open(base ++ hovered ++ ".selected { background-color: #ffe000; color: #c00000 } .struck.selected { text-decoration-color: #c00000 }", line_size, .{ .line = .{ .is_declared = true }, .is_mounted = false });
    defer declared.deinit();
    const place: Place = .{};
    try select(&selected, place);
    try send(&declared, &.{.{ .pointer_move = place.to }});
    try expectSame(&selected, &declared, 120, false);
    const away: Point = .{ .x = 195, .y = 37 };
    for ([_]*Window{ &selected, &declared }) |window| try send(window, &.{.{ .pointer_move = away }});
    try expectSame(&selected, &declared, 120, false);
}

/// "abcd" with letters that reach 4 past their cells, in a box whose text turns
/// green under the pointer.
const Hovered = struct {
    pub const Props = struct {};

    pub fn render(_: *Hovered, ui: *Ui, _: Props) !void {
        const box = ui.open(.{ .classes = &.{.named("p")}, .hover = .{ .color = .rgb(0x00a000) } });
        defer ui.close(box);
        ui.write("abcd", .{});
    }
};

test "a frame that changes a look alone shows it in the part of a letter that a selection leaves out" {
    var window: Window = try .init(testing.allocator, testing.io, Hovered, .{}, .{ .size = line_size, .background = .rgb(0xffffff), .sheet = ".p { font-size: 20px; line-height: 20px; letter-spacing: -4px } .p::selection { background-color: #ffe000; color: #c00000 }" });
    defer window.deinit();
    try window.frame();
    const over: Point = .{ .x = 11, .y = 10 };
    const away: Point = .{ .x = 195, .y = 37 };
    try select(&window, .{ .from = over, .to = .{ .x = 23, .y = 10 } });
    try testing.expectEqual(Color.rgb(0xc00000), pixelAt(&window, 14, 10));
    try testing.expectEqual(Color.rgb(0x00a000), pixelAt(&window, 8, 10));
    try send(&window, &.{.{ .pointer_move = away }});
    try testing.expectEqual(Color.rgb(0x000000), pixelAt(&window, 8, 10));
    try send(&window, &.{.{ .pointer_move = over }});
    try testing.expectEqual(Color.rgb(0x00a000), pixelAt(&window, 8, 10));
}

test "a selected picture shows through a wash of its color, an opaque one too (css-pseudo-4 §3.6.4)" {
    const Case = struct { look: []const u8, shown: Color, is_nested: bool = false };
    for ([_]Case{
        // Over gray: 0.8 of the color that looks like red over white.
        .{ .look = "background-color: #ff0000", .shown = .rgb(0xe61a1a) },
        .{ .look = "background-color: rgb(0 0 255 / 0.5)", .shown = .rgb(0x4040c0) },
        // With no background, of the color of the text.
        .{ .look = "background-color: transparent; color: #ff0000", .shown = .rgb(0xe61a1a) },
        .{ .look = "background-color: #ff0000", .shown = .rgb(0xe61a1a), .is_nested = true },
    }) |case| {
        const sheet = try concat(&.{ base, ".p::selection { ", case.look, " }" });
        defer testing.allocator.free(sheet);
        var window = try open(sheet, line_size, .{ .line = .{ .is_declared = false, .is_nested = case.is_nested }, .is_mounted = false });
        defer window.deinit();
        try testing.expectEqual(Color.rgb(0x808080), pixelAt(&window, 125, 20));
        try select(&window, .{});
        const shown = pixelAt(&window, 125, 20);
        errdefer std.debug.print("{s}: {any}\n", .{ case.look, shown });
        try testing.expect(isNear(shown, case.shown));
        // A drag that ends before it leaves the picture as it was.
        try select(&window, .{ .to = .{ .x = 109, .y = 20 } });
        try testing.expectEqual(Color.rgb(0x808080), pixelAt(&window, 125, 20));
    }
}

/// The line "ab", a gray picture 30 wide and 20 tall, and the line "cd", each
/// under the one before in a box with a padding of 10.
const Standing = struct {
    pub const Props = struct { is_mounted: bool = false };

    pub fn render(_: *Standing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const around = ui.open(.{ .classes = &.{.named("around")} });
        defer ui.close(around);
        if (props.is_mounted) _ = ui.mount(Column, .{}, .{ .width = .fill }) else Column.write(ui);
    }

    const Column = struct {
        pub const Props = struct {};

        pub fn render(_: *Column, ui: *Ui, _: @This().Props) !void {
            write(ui);
        }

        fn write(ui: *Ui) void {
            const column = ui.open(.{ .classes = &.{.named("column")} });
            defer ui.close(column);
            ui.write("ab", .{});
            _ = ui.image(Line.picture, .{ .classes = &.{.named("picture")}, .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 } }, .{ .fit = .fill });
            ui.write("cd", .{});
        }
    };

    const sheet = ".column { font-size: 20px; line-height: 20px; color: #101010 } .column::selection { background-color: #ff0000 } ";
};

test "a selected picture that stands in no line shows through a wash, wherever it stands" {
    const Case = struct {
        const gray: Color = .rgb(0x808080);
        const washed: Color = .rgb(0xe61a1a);

        css: []const u8 = "",
        from: Point = .{ .x = 11, .y = 20 },
        to: Point = .{ .x = 21, .y = 60 },
        /// A place in the picture, and what it shows there before and after.
        at: Point = .{ .x = 25, .y = 40 },
        before: Color = gray,
        after: Color = washed,
        is_mounted: bool = false,
    };
    for ([_]Case{
        .{},
        .{ .is_mounted = true },
        // The wash covers the whole box, round corners too, as in Chrome.
        .{ .css = ".picture { border-radius: 10px }", .at = .{ .x = 11, .y = 31 }, .before = .rgb(0xffffff), .after = .rgb(0xff3333) },
        .{ .css = ".around { overflow: clip; height: 25px }", .to = .{ .x = 35, .y = 33 }, .at = .{ .x = 25, .y = 33 } },
        .{ .css = ".around { overflow: clip; height: 25px }", .to = .{ .x = 35, .y = 33 }, .at = .{ .x = 25, .y = 38 }, .before = .rgb(0xffffff), .after = .rgb(0xffffff) },
        .{ .css = ".around { position: relative; z-index: 1 }" },
        .{ .css = ".around { filter: opacity(1) }" },
        .{ .css = ".picture { position: relative; z-index: 1 }", .is_mounted = true },
        .{ .css = ".around { transform: translate(8px, 6px) }", .from = .{ .x = 19, .y = 26 }, .to = .{ .x = 29, .y = 66 }, .at = .{ .x = 33, .y = 46 } },
        .{ .css = rotated, .from = .{ .x = 40, .y = 11 }, .to = .{ .x = 1, .y = 21 }, .at = .{ .x = 20, .y = 25 } },
        .{ .css = rotated, .from = .{ .x = 40, .y = 11 }, .to = .{ .x = 1, .y = 21 }, .at = .{ .x = 20, .y = 25 }, .is_mounted = true },
        .{ .css = ".picture { transform: translate(8px, 0) }", .at = .{ .x = 45, .y = 40 } },
        .{ .css = ".picture { visibility: hidden }", .before = .rgb(0xffffff), .after = .rgb(0xffffff) },
        .{ .css = ".picture { user-select: none }", .after = Case.gray },
    }) |case| {
        const sheet = try concat(&.{ Standing.sheet, case.css });
        defer testing.allocator.free(sheet);
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: Window = try .init(failing.allocator(), testing.io, Standing, .{ .is_mounted = case.is_mounted }, .{ .size = .{ .w = 60, .h = 80 }, .background = .rgb(0xffffff), .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const x: usize = @trunc(case.at.x);
        const y: usize = @trunc(case.at.y);
        errdefer std.debug.print("{s} mounted: {}, shows {any}\n", .{ case.css, case.is_mounted, pixelAt(&window, x, y) });
        try testing.expect(isNear(pixelAt(&window, x, y), case.before));
        const place: Place = .{ .from = case.from, .to = case.to };
        try select(&window, place);
        try testing.expect(isNear(pixelAt(&window, x, y), case.after));
        for (0..2) |_| try select(&window, place);
        const allocated = failing.allocated_bytes;
        try select(&window, place);
        try testing.expectEqual(allocated, failing.allocated_bytes);
        // A drag that ends in the first line leaves the picture as it was.
        try select(&window, .{ .from = case.from, .to = .{ .x = case.from.x + 1, .y = case.from.y } });
        try testing.expect(isNear(pixelAt(&window, x, y), case.before));
    }
}

test "the background of a selection covers the shadows of its text" {
    var window = try open(base ++ ".p { text-shadow: 0 4px #00ff00 } .p::selection { background-color: #ffe000 }", line_size, .{ .line = .{ .is_declared = false }, .is_mounted = false });
    defer window.deinit();
    // Under "a" and under "i", in the shadow of each.
    try testing.expectEqual(Color.rgb(0x00ff00), pixelAt(&window, 15, 27));
    try testing.expectEqual(Color.rgb(0x00ff00), pixelAt(&window, 145, 27));
    try select(&window, .{});
    try testing.expectEqual(Color.rgb(0x00ff00), pixelAt(&window, 15, 27));
    try testing.expectEqual(Color.rgb(0xffe000), pixelAt(&window, 145, 27));
    try testing.expectEqual(Color.rgb(0x101010), pixelAt(&window, 145, 20));
}

test "the color of a selection reaches emphasis marks" {
    var marked = try open(base ++ ".p { line-height: 40px; text-emphasis: filled dot #0000ff } .p::selection { background-color: #ffe000; color: #c00000 }", line_size, .{ .line = .{ .is_declared = false }, .is_mounted = false });
    defer marked.deinit();
    // The marks stand over the letters, and the first and the last letter keep
    // theirs.
    const Count = struct {
        fn of(window: *const Window, color: Color, first: usize, end: usize) usize {
            var count: usize = 0;
            for (0..40) |y| for (first..end) |x| {
                count += @intFromBool(std.meta.eql(pixelAt(window, x, y), color));
            };
            return count;
        }
    };
    const place: Place = .{ .from = .{ .x = 61, .y = 30 }, .to = .{ .x = 149, .y = 30 } };
    try testing.expect(Count.of(&marked, .rgb(0x0000ff), 90, 110) != 0);
    try select(&marked, place);
    try testing.expectEqual(0, Count.of(&marked, .rgb(0x0000ff), 60, 150));
    try testing.expect(Count.of(&marked, .rgb(0x0000ff), 10, 30) != 0);
    try testing.expect(Count.of(&marked, .rgb(0x0000ff), 150, 160) != 0);
}

test "a warm frame under a selection that gives a color, and the shape of the pointer over it, allocate nothing" {
    // The look of the second comes through the slot of the view.
    for ([_][]const u8{ ".p", ".around" }, [_]bool{ false, true }) |selector, is_mounted| {
        errdefer std.debug.print("{s}\n", .{selector});
        const sheet = try concat(&.{ base, ".p { text-emphasis: filled dot } ", selector, "::selection { background-color: #ffe000; color: #c00000 }" });
        defer testing.allocator.free(sheet);
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window = try openWith(failing.allocator(), sheet, line_size, .{ .line = .{ .is_declared = false }, .is_mounted = is_mounted });
        defer window.deinit();
        for (0..3) |_| {
            try select(&window, .{});
            try testing.expectEqual(.text, window.cursor());
        }
        try testing.expectEqual(Color.rgb(0xffe000), pixelAt(&window, 111, 11));
        const before = failing.allocated_bytes;
        try select(&window, .{});
        window.core.is_stale = true;
        const frames = window.core.frame;
        try window.frame();
        try testing.expect(window.core.frame != frames);
        try testing.expectEqual(.text, window.cursor());
        try testing.expectEqual(before, failing.allocated_bytes);
        try testing.expect(window.core.scene.extras.highlight);
    }
}

test "the color of a selection reaches the part of a letter outside its cell" {
    // The last letter ends past the row.
    var window = try open(base ++ ".struck { text-decoration: none } .p { letter-spacing: -4px } .p::selection { background-color: #ffe000; color: #c00000 }", line_size, .{ .line = .{ .is_declared = false }, .is_mounted = false });
    defer window.deinit();
    const Own = struct {
        fn count(shown: *const Window) usize {
            var own: usize = 0;
            for (0..40) |y| for (0..200) |x| {
                own += @intFromBool(std.meta.eql(pixelAt(shown, x, y), .rgb(0x101010)));
            };
            return own;
        }
    };
    const letters = Own.count(&window);
    try testing.expect(letters > 500);
    try select(&window, .{ .from = .{ .x = 11, .y = 20 }, .to = .{ .x = 195, .y = 20 } });
    try testing.expectEqual(0, Own.count(&window));
    // An unselected letter before the first selected one keeps its own color.
    try select(&window, .{ .from = .{ .x = 17, .y = 20 }, .to = .{ .x = 195, .y = 20 } });
    const kept = Own.count(&window);
    try testing.expect(kept > 50 and kept < 200);
}
