//! Tests of `background-attachment` (css-backgrounds-3
//! §background-attachment), read from the pixels of the software renderer.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);
const green: Color = .rgb(0x00ff00);

/// Red above blue, each half as high as the box they are placed in.
const halves: style.paint.Image = .{ .linear = .{ .angle = 180, .stops = &.{
    .{ .color = red, .at = .share(0) },
    .{ .color = red, .at = .share(0.5) },
    .{ .color = blue, .at = .share(0.5) },
    .{ .color = blue, .at = .share(1) },
} } };

/// A window whose first 100 rows scroll 300 rows, with `box` 40 from their
/// top, in a view of its own when `is_mounted`.
const Page = struct {
    pub const Props = struct {
        box: *const style.Box,
        is_mounted: bool = false,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white });
        defer ui.close(root);
        const list = ui.scroll(.{ .width = .fill, .height = .{ .fixed = 100 } });
        ui.styleScrollbar(.{ .width = .none });
        defer ui.close(list);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .flex = .{ .shrink = 0 } }));
        if (props.is_mounted) {
            _ = ui.mount(Content, .{ .box = props.box }, .{ .width = .fill, .flex = .{ .shrink = 0 } });
        } else ui.close(ui.open(props.box.*));
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 220 }, .flex = .{ .shrink = 0 } }));
    }
};

/// A view of one box.
const Content = struct {
    pub const Props = struct { box: *const style.Box };

    pub fn render(_: *Content, ui: *Ui, props: Props) !void {
        ui.close(ui.open(props.box.*));
    }
};

/// A scroll container 60 square, 10 from the window's corner, that holds a
/// box 120 high.
const Scroller = struct {
    pub const Props = struct { box: *const style.Box };

    pub fn render(_: *Scroller, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white, .padding = .all(10) });
        defer ui.close(root);
        var box = props.box.*;
        box.width = .{ .fixed = 60 };
        box.height = .{ .fixed = 60 };
        const list = if (box.clip) ui.open(box) else ui.scroll(box);
        ui.styleScrollbar(.{ .width = .none });
        defer ui.close(list);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 120 }, .flex = .{ .shrink = 0 } }));
    }
};

fn open(comptime View: type, props: View.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, View, props, .{ .size = .{ .w = 100, .h = 100 } });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

fn at(window: *const Window, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

fn scroll(window: *Window, by: f32) !void {
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 40, .y = 30 }, .delta = .{ .y = by } } });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.segments_painted);
}

test "a layer fixed to the window stays there as a scroll moves its element, with no paint, also in a mounted view" {
    const box: style.Box = .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .flex = .{ .shrink = 0 }, .radius = .all(10), .backgrounds = &.{.{ .image = halves, .attachment = .fixed }} };
    for ([_]bool{ false, true }) |is_mounted| {
        var window = try open(Page, .{ .box = &box, .is_mounted = is_mounted });
        defer window.deinit();
        try testing.expectEqual(red, at(&window, 20, 48));
        try testing.expectEqual(blue, at(&window, 20, 52));
        try testing.expectEqual(white, at(&window, 1, 41));
        try testing.expectEqual(white, at(&window, 20, 39));
        try testing.expectEqual(white, at(&window, 41, 60));
        try scroll(&window, 30);
        try testing.expectEqual(red, at(&window, 20, 12));
        try testing.expectEqual(red, at(&window, 20, 48));
        try testing.expectEqual(white, at(&window, 20, 52));
        // The corners move with the element.
        try testing.expectEqual(white, at(&window, 1, 11));
        try testing.expectEqual(white, at(&window, 1, 48));
        try testing.expectEqual(red, at(&window, 1, 30));
    }
}

/// A row of two cells, 10 apart, 10 from the top of the window.
const Row = struct {
    pub const Props = struct { attachment: style.paint.Attachment };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .border_spacing = .all(10) });
        defer ui.close(table);
        // A list per attachment, made at comptime, since one made here would
        // be gone when the frame paints.
        const layers: []const style.Background = switch (props.attachment) {
            inline else => |attachment| &.{.{ .image = halves, .attachment = attachment }},
        };
        const row = ui.open(.{ .display = .table_row, .backgrounds = layers });
        defer ui.close(row);
        for (0..2) |_| ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 20 }, .height = .{ .fixed = 30 } }));
    }
};

test "a layer of a row that is fixed to the window is placed in it and shows under the cells alone (CSS 2.2 §17.5.1)" {
    for ([_]style.paint.Attachment{ .scroll, .fixed }, [_]Color{ blue, red }) |attachment, below| {
        var window = try open(Row, .{ .attachment = attachment });
        defer window.deinit();
        for ([_]usize{ 20, 50 }) |x| {
            try testing.expectEqual(red, at(&window, x, 12));
            try testing.expectEqual(below, at(&window, x, 38));
        }
        try testing.expectEqual(white, at(&window, 35, 12));
    }
}

test "a layer fixed to the window is placed in it again when the window has another size" {
    const box: style.Box = .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .flex = .{ .shrink = 0 }, .backgrounds = &.{.{ .image = halves, .attachment = .fixed }} };
    var window = try open(Page, .{ .box = &box, .is_mounted = true });
    defer window.deinit();
    try testing.expectEqual(blue, at(&window, 20, 60));
    try window.resize(.{ .w = 100, .h = 140 }, 1);
    try window.frame();
    try testing.expectEqual(red, at(&window, 20, 60));
    try testing.expectEqual(blue, at(&window, 20, 72));
}

test "a local layer is placed in what its element scrolls and moves with it, under the content and inside the border" {
    const box: style.Box = .{ .border = .{ .widths = .all(5), .color = green }, .radius = .all(10), .backgrounds = &.{.{ .image = halves, .attachment = .local }} };
    var window = try open(Scroller, .{ .box = &box });
    defer window.deinit();
    // The content is 120 high from the row 15, so its halves meet at 75,
    // below the padding box, which ends at 65.
    try testing.expectEqual(red, at(&window, 40, 16));
    try testing.expectEqual(red, at(&window, 40, 63));
    try testing.expectEqual(green, at(&window, 40, 12));
    try scroll(&window, 30);
    try testing.expectEqual(red, at(&window, 40, 43));
    try testing.expectEqual(blue, at(&window, 40, 47));
    try testing.expectEqual(green, at(&window, 40, 12));
    try testing.expectEqual(green, at(&window, 40, 67));
    try testing.expectEqual(white, at(&window, 11, 11));
}

test "a layer that scrolls with its element shows over a local one that comes after it" {
    const across: style.paint.Image = .{ .linear = .{ .angle = 90, .stops = &.{
        .{ .color = .transparent, .at = .share(0.5) },
        .{ .color = green, .at = .share(0.5) },
    } } };
    const box: style.Box = .{ .backgrounds = &.{ .{ .image = across }, .{ .image = halves, .attachment = .local } } };
    var window = try open(Scroller, .{ .box = &box });
    defer window.deinit();
    try scroll(&window, 30);
    try testing.expectEqual(red, at(&window, 20, 37));
    try testing.expectEqual(blue, at(&window, 20, 43));
    try testing.expectEqual(green, at(&window, 60, 43));
}

test "a local layer of an element that clips and does not scroll is placed in all that it holds" {
    const box: style.Box = .{ .clip = true, .backgrounds = &.{.{ .image = halves, .attachment = .local }} };
    var window = try open(Scroller, .{ .box = &box });
    defer window.deinit();
    try testing.expectEqual(red, at(&window, 40, 65));
}

test "a color over a local layer that fills nothing keeps out of the border" {
    const box: style.Box = .{ .clip = true, .background = blue, .border = .{ .widths = .all(5), .color = .transparent }, .backgrounds = &.{.{ .image = .none, .attachment = .local }} };
    var window = try open(Scroller, .{ .box = &box });
    defer window.deinit();
    try testing.expectEqual(blue, at(&window, 40, 40));
    try testing.expectEqual(white, at(&window, 12, 40));
}

/// An element of the class `box`, which holds one of the class `long`.
const Classed = struct {
    pub const Props = struct {};

    pub fn render(_: *Classed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = white });
        defer ui.close(root);
        const box = ui.open(.{ .id = .named("box"), .classes = &.{.named("box")} });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = &.{.named("long")} }));
    }
};

/// Expects that the box shows `color` on the rows of the window from `top` to
/// `bottom` and white on the others inside its border.
fn expectFilled(window: *const Window, color: Color, top: usize, bottom: usize) !void {
    for (17..63) |y| {
        errdefer std.debug.print("row {d}\n", .{y});
        try testing.expectEqual(if (y >= top and y < bottom) color else white, at(window, 40, y));
    }
    // The padding beside what it holds shows nothing.
    try testing.expectEqual(white, at(window, 20, 40));
}

test "a color cut to the content box scrolls with what the element holds where the bottom layer is local (css-backgrounds-3 §background-color)" {
    const rules =
        \\.box { display: block; box-sizing: border-box; margin: 10px; width: 60px; height: 60px; padding: 10px; border: 5px solid #0f0; overflow: auto; scrollbar-width: none; background: #f00 local content-box }
        \\.box:hover { background-color: #00f } .long { display: block; height: 120px }
        \\
    ;
    for ([_][:0]const u8{ rules, rules ++ ".box { border-radius: 10px }", rules ++ ".box { corner-shape: bevel; border-radius: 10px }" }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var window: Window = try .init(testing.allocator, testing.io, Classed, .{}, .{ .size = .{ .w = 100, .h = 100 }, .sheet = sheet });
        defer window.deinit();
        window.core.scene.background = white;
        try window.frame();
        try expectFilled(&window, red, 25, 65);
        try window.dispatch(.{ .pointer_move = .{ .x = 40, .y = 30 } });
        try window.frame();
        try expectFilled(&window, blue, 25, 65);
        try scroll(&window, 5);
        try expectFilled(&window, blue, 20, 65);
        try scroll(&window, 85);
        try expectFilled(&window, blue, 15, 55);
        window.invalidate();
        try window.frame();
        try expectFilled(&window, blue, 15, 55);
    }
}

test "a color cut to the content box fills all of that inside the border where the element only clips" {
    const box: style.Box = .{ .clip = true, .background = blue, .padding = .all(10), .backgrounds = &.{.{ .image = .none, .attachment = .local, .clip = .content_box }} };
    var window = try open(Scroller, .{ .box = &box });
    defer window.deinit();
    try testing.expectEqual(white, at(&window, 40, 18));
    try testing.expectEqual(blue, at(&window, 40, 22));
    try testing.expectEqual(blue, at(&window, 40, 68));
}

test "a local layer that ends at the padding edge reaches no pixel under the border" {
    const plain: style.paint.Image = .{ .linear = .{ .angle = 0, .stops = &.{ .{ .color = blue, .at = .share(0) }, .{ .color = blue, .at = .share(1) } } } };
    const edged: style.Box = .{ .border = .{ .widths = .all(5), .color = green }, .radius = .all(30) };
    var local = try open(Scroller, .{ .box = &edged.with(.{ .backgrounds = &.{.{ .image = plain, .attachment = .local, .clip = .padding_box }} }) });
    defer local.deinit();
    var still = try open(Scroller, .{ .box = &edged.with(.{ .backgrounds = &.{.{ .image = plain, .clip = .padding_box }} }) });
    defer still.deinit();
    try testing.expectEqualSlices(u8, still.renderer.pixels(), local.renderer.pixels());
}

test "a warm frame of fixed and local layers allocates nothing" {
    const fixed: style.Box = .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .radius = .all(10), .backgrounds = &.{.{ .image = halves, .attachment = .fixed }} };
    const local: style.Box = .{ .backgrounds = &.{.{ .image = halves, .attachment = .local }} };
    inline for (.{ Page, Scroller }, .{ &fixed, &local }) |View, box| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var window: Window = try .init(failing.allocator(), testing.io, View, .{ .box = box }, .{ .size = .{ .w = 100, .h = 100 } });
        defer window.deinit();
        try window.frame();
        for (0..4) |turn| {
            const before = failing;
            window.invalidate();
            try window.frame();
            if (turn == 0) continue;
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
    }
}
