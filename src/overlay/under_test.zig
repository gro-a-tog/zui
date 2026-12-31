//! What a pop-up with a `backdrop-filter` shows of the window under it, read
//! from the pixels of the software renderer.

const std = @import("std");
const testing = std.testing;
const App = @import("../app.zig").App;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const Layer = @import("Layer.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;
const Point = geometry.Point;

const Popping = @import("popup_test.zig").Software;
const Plain = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = Popping.Renderer;
    pub const Text = Popping.Text;
};
const TestApp = App(Popping);
const Window = @import("../Window.zig").Window(Plain);

const size: geometry.Size = .{ .w = 160, .h = 120 };

/// Lines of words over stripes, boxes that a rounded clip, an effect and a
/// plane draw, and a menu that opens from a button and asks for a pop-up.
const Page = struct {
    pub const Props = struct { state: *const State };
    const State = struct {
        button: Point = .{ .x = 20, .y = 10 },
        stripe: Color = .rgb(0x20c0e0),
        is_open: bool = true,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x102030) });
        defer ui.close(page);
        for (0..10) |line| {
            const row = ui.open(.{ .direction = .row, .width = .fill, .height = .{ .fixed = 12 }, .background = if (line % 2 == 0) props.state.stripe else .rgb(0x804010) });
            defer ui.close(row);
            ui.write("some words of a line as wide as the window", .{ .size = 10, .color = .rgb(0xf0f0f0) });
        }
        placed(ui, .{ .x = 60, .y = 20 }, .{ .clip = true, .radius = .all(9) });
        placed(ui, .{ .x = 12, .y = 44 }, .{ .filter = &.{.{ .blur = 2 }} });
        placed(ui, .{ .x = 30, .y = 60 }, .{ .transform = .rotationZ(0.4) });
        placed(ui, .{ .x = 64, .y = 56 }, .{ .transform = .rotationZ(-0.3), .filter = &.{.{ .brightness = 0.5 }}, .radius = .all(4) });
        placed(ui, .{ .x = 40, .y = 90 }, .{ .opacity = 0.6, .shadow = .{ .blur = 6, .color = .rgb(0x000000) } });
        const button = ui.open(.{
            .position = .absolute,
            .inset = &.{ .left = .{ .fixed = props.state.button.x }, .top = .{ .fixed = props.state.button.y } },
            .width = .{ .fixed = 10 },
            .height = .{ .fixed = 6 },
        });
        ui.close(button);
        if (!props.state.is_open) return;
        const menu = ui.open(.{ .id = .named("menu"), .classes = &.{.named("menu")}, .position = .{ .anchored = .{ .to = button, .side = .bottom } } });
        defer ui.close(menu);
        ui.popOut(menu);
        ui.close(ui.open(.{ .width = .{ .fixed = 8 }, .height = .{ .fixed = 8 }, .background = .rgb(0xff00ff) }));
    }
};

/// A box 34 by 26 at `at`, with a smaller one at its corner.
fn placed(ui: *Ui, at: Point, look: style.Box) void {
    const inset: style.Inset = .{ .left = .{ .fixed = at.x }, .top = .{ .fixed = at.y } };
    const box = ui.open(look.with(.{ .position = .absolute, .inset = &inset, .width = .{ .fixed = 34 }, .height = .{ .fixed = 26 }, .background = .rgb(0x30a040) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 9 }, .background = .rgb(0xf0e020) }));
    ui.close(box);
}

fn envelope(window: u32, event: input.Event) input.Envelope {
    return .{ .window = @fromBackingInt(window), .event = event };
}

fn wake(app: *TestApp, events: []const input.Envelope) !void {
    app.platform.wakes = &.{events};
    try app.poll(.none);
}

fn pixelOf(renderer: *const Popping.Renderer, x: usize, y: usize) [4]u8 {
    return renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4].*;
}

/// `top` over the opaque `under`, as a compositor shows a pop-up.
fn over(top: [4]u8, under: [4]u8) [4]u8 {
    var result: [4]u8 = under;
    const alpha = @as(f32, @floatFromInt(top[3])) / 255;
    for (result[0..3], top[0..3]) |*channel, color| channel.* = @round(@as(f32, @floatFromInt(color)) * alpha + @as(f32, @floatFromInt(channel.*)) * (1 - alpha));
    return result;
}

/// An app whose `Page` has its menu in a pop-up.
const Popped = struct {
    app: TestApp,
    window: *TestApp.Window,

    fn init(popped: *Popped, gpa: std.mem.Allocator, state: *const Page.State, sheet: []const u8, at: Point) !void {
        popped.app = try .init(gpa, testing.io, .{});
        errdefer popped.app.deinit();
        popped.window = try popped.app.openWindow(Page, .{ .state = state }, .{ .size = size });
        try popped.window.content.setSheet(sheet, null);
        try wake(&popped.app, &.{ envelope(0, .{ .resize = .{ .size = size, .scale = 1 } }), envelope(0, .frame_ready) });
        try popped.place(at);
    }

    /// Says that the platform put the pop-up at `at`, and draws it.
    fn place(popped: *Popped, at: Point) !void {
        const popup = popped.app.platform.popups.items[0];
        popup.at = at;
        try wake(&popped.app, &.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = popup.placement.size, .scale = 1 } }), envelope(0, .frame_ready) });
        try popped.ready();
    }

    /// Says that the platform takes a frame of the pop-up and of the window.
    fn ready(popped: *Popped) !void {
        try wake(&popped.app, &.{ envelope(@backingInt(popped.app.platform.popups.items[0].id()), .frame_ready), envelope(0, .frame_ready) });
    }

    fn deinit(popped: *Popped) void {
        popped.app.deinit();
    }

    fn renderer(popped: *const Popped) *const Popping.Renderer {
        return &popped.app.windows.items[0].popups.list.items[0].renderer.?;
    }
};

test "a pop-up shows the window under it as the same element inside the window does, whatever cuts and fades it" {
    const sheets = [_][]const u8{
        ".menu { width: 70px; height: 60px; backdrop-filter: blur(4px); background-color: #20406080 }",
        ".menu { width: 70px; height: 60px; backdrop-filter: blur(3px) saturate(180%); border-radius: 14px }",
        ".menu { width: 70px; height: 60px; backdrop-filter: brightness(0.4); border-radius: 30px; opacity: 0.5; background-color: #f0f0f040 }",
        ".menu { width: 70px; height: 60px; backdrop-filter: blur(4px); border-radius: 20px; corner-shape: bevel; background-color: #20406080 }",
        ".menu { width: 70px; height: 60px; backdrop-filter: blur(4px); clip-path: circle(28px) }",
        ".menu { width: 70px; height: 60px; backdrop-filter: blur(4px); border-shape: polygon(50% 0, 100% 80%, 0 100%) }",
        // Larger than the window, whose edges then cut the menu.
        ".menu { width: 70px; height: 150px; backdrop-filter: blur(4px); background-color: #20406080 }",
        ".menu { width: 190px; height: 150px; backdrop-filter: blur(5px); border-radius: 14px }",
    };
    for (sheets, 0..) |sheet, which| {
        const state: Page.State = .{};
        var window: Window = try .init(testing.allocator, testing.io, Page, .{ .state = &state }, .{ .size = size });
        defer window.deinit();
        try window.setSheet(sheet, null);
        try window.frame();
        const at = Layer.placedAt(&window.core, window.core.overlays.open.items[0]);
        var popped: Popped = undefined;
        try popped.init(testing.allocator, &state, sheet, at);
        defer popped.deinit();
        const popup = popped.renderer();
        var worst: u8 = 0;
        for (0..popup.size[1]) |row| for (0..popup.size[0]) |column| {
            const x = @as(f32, @floatFromInt(column)) + at.x;
            const y = @as(f32, @floatFromInt(row)) + at.y;
            if (x < 0 or y < 0 or x >= size.w or y >= size.h) continue;
            const expected = pixelOf(&window.renderer, @trunc(x), @trunc(y));
            const shown = over(pixelOf(popup, column, row), pixelOf(&popped.window.content.renderer, @trunc(x), @trunc(y)));
            for (expected[0..3], shown[0..3]) |a, b| worst = @max(worst, @max(a, b) - @min(a, b));
        };
        errdefer std.log.err("sheet {d} at {d}, {d}: {d} levels", .{ which, at.x, at.y, worst });
        try testing.expect(worst <= 2);
    }
}

/// How far the pixels `a` and `b` are apart at most, each drawn over black.
fn stepOf(a: [4]u8, b: [4]u8) u8 {
    const black: [4]u8 = .{ 0, 0, 0, 255 };
    var worst: u8 = @max(a[3], b[3]) - @min(a[3], b[3]);
    for (over(a, black)[0..3], over(b, black)[0..3]) |one, other| worst = @max(worst, @max(one, other) - @min(one, other));
    return worst;
}

test "the window under a pop-up is blurred up to its edge and runs out past it with no seam" {
    const state: Page.State = .{};
    var popped: Popped = undefined;
    // The window ends 40 pixels into the pop-up and 50 pixels down.
    try popped.init(testing.allocator, &state, ".menu { width: 100px; height: 110px; backdrop-filter: blur(8px) }", .{ .x = 120, .y = 70 });
    defer popped.deinit();
    const popup = popped.renderer();
    const window = &popped.window.content.renderer;
    var sharpest: u8 = 0;
    for (30..50) |y| for (12..39) |x| {
        try testing.expectEqual(255, pixelOf(popup, x, y)[3]);
        try testing.expect(stepOf(pixelOf(popup, x, y), pixelOf(popup, x + 1, y)) < 24);
        sharpest = @max(sharpest, stepOf(pixelOf(window, x + 120, y + 70), pixelOf(window, x + 121, y + 70)));
    };
    // The words that the last line of the window shows are not in the pop-up.
    try testing.expect(sharpest > 100);
    // The blur runs out by 32 of 255 a pixel where it does fastest.
    for (12..99) |y| for (12..99) |x| {
        const here = pixelOf(popup, x, y);
        try testing.expect(stepOf(here, pixelOf(popup, x + 1, y)) < 40);
        try testing.expect(stepOf(here, pixelOf(popup, x, y + 1)) < 40);
        if (y >= 50 + 24 or (y < 50 and x >= 40 + 24)) try testing.expectEqual(0, here[3]);
    };
    // Along each edge the picture goes on as it was.
    for (12..40) |x| try testing.expect(pixelOf(popup, x, 50)[3] > 220);
    for (12..50) |y| try testing.expect(pixelOf(popup, 40, y)[3] > 220);
}

test "a pop-up follows what changes under it, and one that filters nothing behind it draws nothing of the window" {
    var state: Page.State = .{};
    var popped: Popped = undefined;
    try popped.init(testing.allocator, &state, ".menu { width: 70px; height: 60px; backdrop-filter: blur(4px) }", .{ .x = 20, .y = 16 });
    defer popped.deinit();
    const core = &popped.window.content.core;
    const popups = &popped.app.windows.items[0].popups;
    const before = pixelOf(popped.renderer(), 40, 30);
    state.stripe = .rgb(0xf02020);
    popped.window.invalidate();
    try popped.ready();
    try testing.expect(pixelOf(popped.renderer(), 40, 30)[0] > before[0] + 10);
    try testing.expect(popups.list.items[0].drawn.items.items.len > 4);

    // The pop-up that opens next takes the segment over.
    const segments = core.scene.segments.items.len;
    state.is_open = false;
    popped.window.invalidate();
    try popped.ready();
    try testing.expectEqual(0, popups.list.items.len);
    state.is_open = true;
    popped.window.invalidate();
    try wake(&popped.app, &.{envelope(0, .frame_ready)});
    try popped.place(.{ .x = 20, .y = 16 });
    try testing.expect(pixelOf(popped.renderer(), 40, 30)[0] > before[0] + 10);
    try testing.expectEqual(1, popups.segments.items.len);
    try testing.expectEqual(segments, core.scene.segments.items.len);

    try popped.window.content.setSheet(".menu { width: 70px; height: 60px; background-color: #204060 }", null);
    try popped.ready();
    try testing.expectEqual(1, popups.list.items[0].drawn.items.items.len);
    try testing.expectEqual(segments, core.scene.segments.items.len);
}

test "a warm pop-up that filters what is under it allocates nothing" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    var state: Page.State = .{};
    var popped: Popped = undefined;
    // The window's right and bottom edges cut the menu.
    try popped.init(counting.allocator(), &state, ".menu { width: 70px; height: 60px; backdrop-filter: blur(4px) }", .{ .x = 120, .y = 80 });
    defer popped.deinit();
    const stripes = [_]Color{ .rgb(0xf02020), .rgb(0x20c0e0) };
    for (0..4) |turn| {
        state.stripe = stripes[turn % stripes.len];
        popped.window.invalidate();
        try popped.ready();
    }
    const allocations = counting.allocations;
    const frames = popped.app.platform.popups.items[0].frame_requests;
    for (0..4) |turn| {
        state.stripe = stripes[turn % stripes.len];
        popped.window.invalidate();
        try popped.ready();
    }
    try testing.expectEqual(frames + 4, popped.app.platform.popups.items[0].frame_requests);
    try testing.expectEqual(allocations, counting.allocations);
}

/// Rows that light up under the pointer, and a menu with one more in it, whose
/// place in a pop-up is over the last of the rows.
const Rows = struct {
    pub const Props = struct { is_glass: bool };

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x102030) });
        defer ui.close(page);
        for (0..4) |index| row(ui, .index(index), 30);
        _ = ui.mount(Menu, .{ .is_glass = props.is_glass }, .{});
    }

    fn row(ui: *Ui, id: Tape.Id, height: f32) void {
        ui.close(ui.open(.{ .id = id, .width = .fill, .height = .{ .fixed = height }, .background = .rgb(0x204060), .hover = .{ .background = .rgb(0xf02020) }, .clickable = true }));
    }

    const Menu = struct {
        pub const Props = struct { is_glass: bool };

        pub fn render(_: *Menu, ui: *Ui, props: Menu.Props) !void {
            const anchor = ui.open(.{ .width = .{ .fixed = 10 } });
            defer ui.close(anchor);
            const menu = ui.open(.{
                .id = .named("menu"),
                .position = .{ .anchored = .{ .to = anchor, .side = .bottom } },
                .width = .{ .fixed = 60 },
                .height = .{ .fixed = 60 },
                .backdrop_filter = if (props.is_glass) &.{.{ .brightness = 1.2 }} else &.{},
            });
            defer ui.close(menu);
            ui.popOut(menu);
            row(ui, .named("item"), 20);
        }
    };
};

test "a look that changes in a pop-up shows there, and one that changes under it shows through a pop-up that filters it" {
    for ([_]bool{ false, true }) |is_glass| {
        var app: TestApp = try .init(testing.allocator, testing.io, .{});
        defer app.deinit();
        _ = try app.openWindow(Rows, .{ .is_glass = is_glass }, .{ .size = size });
        try wake(&app, &.{ envelope(0, .{ .resize = .{ .size = size, .scale = 1 } }), envelope(0, .frame_ready) });
        const popup = app.platform.popups.items[0];
        popup.at = .{ .x = 50, .y = 60 };
        try wake(&app, &.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = popup.placement.size, .scale = 1 } }), envelope(0, .frame_ready) });
        const entry = app.windows.items[0].popups.list.items[0];
        const ready = [_]input.Envelope{ envelope(@backingInt(popup.id()), .frame_ready), envelope(0, .frame_ready) };
        try wake(&app, &ready);
        const frames = popup.frame_requests;
        try wake(&app, &ready);
        // Nothing changed, so nothing draws.
        try testing.expectEqual(frames, popup.frame_requests);

        // A video moves on with no frame of the window's core.
        const videos = &app.windows.items[0].content.core.scene.videos;
        videos.has_moved = true;
        try wake(&app, &ready);
        videos.has_moved = false;
        try testing.expectEqual(is_glass, popup.frame_requests != frames);
        try wake(&app, &ready);

        // The last row, whose left end no pop-up covers.
        try wake(&app, &.{ envelope(0, .{ .pointer_move = .{ .x = 10, .y = 100 } }), ready[0], ready[1] });
        try testing.expectEqual(is_glass, pixelOf(&entry.renderer.?, 30, 45)[0] > 200);
        try testing.expectEqual(is_glass, popup.frame_requests != frames);
        try testing.expect(pixelOf(&entry.renderer.?, 30, 10)[0] < 100);

        // The item in the pop-up.
        try wake(&app, &.{ envelope(0, .{ .pointer_move = .{ .x = 80, .y = 70 } }), ready[0], ready[1] });
        try testing.expect(pixelOf(&entry.renderer.?, 30, 10)[0] > 200);
    }
}

/// Two menus, of which the second opens later, each with the same words in it.
const Menus = struct {
    pub const Props = struct { has_second: *const bool };

    pub fn render(_: *Menus, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x102030) });
        defer ui.close(page);
        ui.write("words", .{ .size = 10, .color = .rgb(0xf0f0f0) });
        for (0..2) |index| {
            if (index == 1 and !props.has_second.*) break;
            const menu = ui.open(.{ .id = .index(index), .position = .{ .anchored = .{ .to = page, .side = .bottom } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 } });
            defer ui.close(menu);
            ui.popOut(menu);
            ui.write("words", .{ .size = 10, .color = .rgb(0xf0f0f0) });
        }
    }
};

test "a pop-up that opens while another is open has the letters that the window drew before" {
    var has_second = false;
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Menus, .{ .has_second = &has_second }, .{ .size = size });
    try wake(&app, &.{ envelope(0, .{ .resize = .{ .size = size, .scale = 1 } }), envelope(0, .frame_ready) });
    const popups = &app.windows.items[0].popups;
    for (0..2) |index| {
        const popup = app.platform.popups.items[index];
        try wake(&app, &.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = popup.placement.size, .scale = 1 } }), envelope(0, .frame_ready) });
        try wake(&app, &.{ envelope(@backingInt(popup.id()), .frame_ready), envelope(0, .frame_ready) });
        try testing.expect(pixelOf(&popups.list.items[index].renderer.?, 2, 5)[3] > 200);
        has_second = true;
        window.invalidate();
        try wake(&app, &.{ envelope(@backingInt(popup.id()), .frame_ready), envelope(0, .frame_ready) });
    }
}
