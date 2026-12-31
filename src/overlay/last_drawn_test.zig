//! What a pop-up draws of a change: its pixels, against those of a pop-up that
//! opens after the change, and how many of them it drew.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const App = @import("../app.zig").App;
const geometry = @import("../geometry.zig");
const image = @import("../image.zig");
const input = @import("../input.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const video = @import("../video.zig");
const Color = geometry.Color;
const Point = geometry.Point;

const Popping = @import("popup_test.zig").Software;

/// The platform of `Popping` with a renderer that presents what it draws.
const Presenting = struct {
    pub const Platform = Popping.Platform;
    pub const Renderer = @import("../testing/PresentingRenderer.zig");
    pub const Text = Popping.Text;
};

const size: geometry.Size = .{ .w = 200, .h = 160 };
const menu_size: geometry.Size = .{ .w = 120, .h = 100 };
/// Where the pop-up goes, past the window's right and bottom edges.
const place: Point = .{ .x = 100, .y = 80 };

/// Lines of words with a view for each, and a menu in a pop-up that holds a
/// line, words, and boxes that an effect and a rotation draw.
const Page = struct {
    pub const Props = struct { state: *const State };
    const State = struct {
        /// The color of a line that the pop-up is over, and of one that it is
        /// not.
        under: Color = blue,
        beside: Color = blue,
        /// The color of what is in the menu.
        caret: Color = blue,
        blurred: Color = blue,
        turned: Color = blue,
        /// The color of a box past the menu's edge, of which a clip leaves what
        /// its blur carries into the menu.
        hidden: Color = blue,
        words: []const u8 = "words",
        has_more: bool = false,
        opacity: f32 = 1,
        /// A picture in the menu and one under it.
        inside: ?image.Source = null,
        behind: ?image.Source = null,
        /// A video in the menu, or under it.
        player: ?*video.Player = null,
        is_playing_inside: bool = false,
        look: style.Box = glass,
        /// The filters around the words of a `Letter`.
        around: []const style.Filter = &.{},
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x102030) });
        defer ui.close(page);
        for (0..8) |index| _ = ui.mount(Line, .{ .color = if (index == 1) state.beside else if (index == 5) state.under else .rgb(0x804010) }, .{ .id = .index(index), .width = .fill });
        if (state.behind) |source| _ = ui.image(source, placed(110, 90, 20, 10), .{});
        if (state.player) |player| if (!state.is_playing_inside) ui.video(player, placed(140, 130, 40, 20), .{});
        const menu = ui.open(state.look.with(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = page, .side = .bottom } },
            .width = .{ .fixed = menu_size.w },
            .height = .{ .fixed = menu_size.h },
            .opacity = state.opacity,
        }));
        defer ui.close(menu);
        ui.popOut(menu);
        ui.close(ui.open(placed(6, 6, 2, 12).with(.{ .background = state.caret })));
        ui.close(ui.open(placed(10, 24, 30, 10).with(.{ .background = .rgb(0x204060), .hover = .{ .background = red }, .clickable = true })));
        const blurred = ui.open(placed(50, 30, 30, 20).with(.{ .filter = &.{.{ .blur = 3 }} }));
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = state.blurred }));
        ui.close(blurred);
        ui.close(ui.open(placed(86, 40, 20, 14).with(.{ .transform = .rotationZ(0.5), .background = state.turned })));
        const clip = ui.open(placed(menu_size.w - 20, 60, 20, 20).with(.{ .clip = true }));
        ui.close(ui.open(placed(21, 0, 10, 20).with(.{ .filter = &.{.{ .blur = 3 }}, .background = state.hidden })));
        ui.close(clip);
        if (state.inside) |source| _ = ui.image(source, placed(10, 40, 20, 10), .{});
        if (state.player) |player| if (state.is_playing_inside) ui.video(player, placed(40, 40, 40, 20), .{});
        const words = ui.open(placed(10, 70, 90, 20));
        defer ui.close(words);
        if (state.has_more) ui.write("more", .{ .size = 10, .color = .rgb(0xf0f0f0) });
        ui.write(state.words, .{ .size = 10, .color = .rgb(0xf0f0f0) });
    }

    const Line = struct {
        pub const Props = struct { color: Color };

        pub fn render(_: *Line, ui: *Ui, props: Line.Props) !void {
            const line = ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = props.color });
            defer ui.close(line);
            ui.write("some words of a line as wide as the window", .{ .size = 10, .color = .rgb(0xf0f0f0) });
        }
    };
};

const blue: Color = .rgb(0x20c0e0);
const red: Color = .rgb(0xf02020);
const glass: style.Box = .{ .backdrop_filter = &.{.{ .blur = 4 }}, .background = .rgba(0x20406080), .radius = .all(12) };
const opaque_menu: style.Box = .{ .background = .rgb(0x204060) };

fn placed(comptime x: f32, comptime y: f32, w: f32, h: f32) style.Box {
    return .{ .position = .absolute, .inset = &.{ .left = .{ .fixed = x }, .top = .{ .fixed = y } }, .width = .{ .fixed = w }, .height = .{ .fixed = h } };
}

fn envelope(window: u32, event: input.Event) input.Envelope {
    return .{ .window = @fromBackingInt(window), .event = event };
}

const Popped = PoppedOn(Popping);

/// An app on `Backend` whose `Page` has its menu in a pop-up.
fn PoppedOn(comptime Backend: type) type {
    return PoppedOf(Backend, Page);
}

/// As `PoppedOn`, for a `View` that has a menu as `Page` has.
fn PoppedOf(comptime Backend: type, comptime View: type) type {
    return struct {
        app: TestApp,
        window: *TestApp.Window,

        const Self = @This();
        const TestApp = App(Backend);

        fn init(popped: *Self, state: *const Page.State) !void {
            popped.app = try .init(testing.allocator, testing.io, .{});
            errdefer popped.app.deinit();
            popped.window = try popped.app.openWindow(View, .{ .state = state }, .{ .size = size });
            try popped.wake(&.{ envelope(0, .{ .resize = .{ .size = size, .scale = 1 } }), envelope(0, .frame_ready) });
            const popup = popped.app.platform.popups.items[0];
            popup.at = place;
            try popped.wake(&.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = menu_size, .scale = 1 } }), envelope(0, .frame_ready) });
            try popped.ready();
        }

        fn deinit(popped: *Self) void {
            popped.app.deinit();
        }

        fn wake(popped: *Self, events: []const input.Envelope) !void {
            popped.app.platform.wakes = &.{events};
            try popped.app.poll(.none);
        }

        /// Says that the platform takes a frame of the pop-up and of the window.
        fn ready(popped: *Self) !void {
            try popped.wake(&.{ envelope(@backingInt(popped.app.platform.popups.items[0].id()), .frame_ready), envelope(0, .frame_ready) });
        }

        fn renderer(popped: *const Self) *Backend.Renderer {
            return &popped.app.windows.items[0].popups.list.items[0].renderer.?;
        }

        /// How often the pop-up drew.
        fn draws(popped: *const Self) u32 {
            return popped.app.platform.popups.items[0].frame_requests;
        }

        /// Fails unless the pop-up shows what one that opens now does.
        fn expectFresh(popped: *const Self, state: *const Page.State) !void {
            var fresh: Self = undefined;
            try fresh.init(state);
            defer fresh.deinit();
            try testing.expectEqualSlices(u8, fresh.renderer().pixels(), popped.renderer().pixels());
        }
    };
}

test "a pop-up draws what changed and shows what a new one does, with and without the window blurred under it" {
    for ([_]style.Box{ glass, opaque_menu }) |look| {
        const is_glass = look.backdrop_filter.len != 0;
        var state: Page.State = .{ .look = look };
        const start = state;
        var popped: Popped = undefined;
        try popped.init(&state);
        defer popped.deinit();
        const all = menu_size.w * menu_size.h;
        // What each change draws at most, and nothing for 0.
        const changes = [_]struct { name: []const u8, state: Page.State, most: f32 }{
            .{ .name = "caret", .state = blk: {
                var next = start;
                next.caret = red;
                break :blk next;
            }, .most = 4 * 14 },
            .{ .name = "beside", .state = blk: {
                var next = start;
                next.caret = red;
                next.beside = red;
                break :blk next;
            }, .most = 0 },
            .{ .name = "under", .state = blk: {
                var next = start;
                next.caret = red;
                next.under = red;
                break :blk next;
            }, .most = if (is_glass) 112 * 68 else 0 },
            .{ .name = "words", .state = blk: {
                var next = start;
                next.words = "other words";
                break :blk next;
            }, .most = all },
            .{ .name = "more", .state = blk: {
                var next = start;
                next.has_more = true;
                break :blk next;
            }, .most = all },
            .{ .name = "blurred", .state = blk: {
                var next = start;
                next.blurred = red;
                break :blk next;
            }, .most = all },
            .{ .name = "turned", .state = blk: {
                var next = start;
                next.turned = red;
                break :blk next;
            }, .most = all },
            .{ .name = "faded", .state = blk: {
                var next = start;
                next.opacity = 0.5;
                break :blk next;
            }, .most = all },
            .{ .name = "back", .state = start, .most = all },
            .{ .name = "hidden", .state = blk: {
                var next = start;
                next.hidden = red;
                break :blk next;
            }, .most = all },
        };
        for (changes) |change| {
            errdefer std.debug.print("{s}, glass {}: drew {any}\n", .{ change.name, is_glass, popped.renderer().areas_drawn.rects() });
            state = change.state;
            popped.window.invalidate();
            const draws = popped.draws();
            try popped.ready();
            try testing.expectEqual(change.most != 0, popped.draws() != draws);
            if (change.most != 0) try testing.expect(@as(f32, @floatFromInt(popped.renderer().pixels_drawn)) <= change.most);
            try popped.expectFresh(&state);
            try popped.ready();
            // A body that says the same again asks for nothing.
            const drawn = popped.draws();
            popped.window.invalidate();
            try popped.ready();
            try testing.expectEqual(drawn, popped.draws());
        }
    }
}

test "a look inside a pop-up draws its element alone" {
    const state: Page.State = .{};
    var popped: Popped = undefined;
    try popped.init(&state);
    defer popped.deinit();
    try popped.wake(&.{envelope(0, .{ .pointer_move = .{ .x = place.x + 20, .y = place.y + 28 } })});
    try popped.ready();
    try testing.expect(popped.renderer().pixels_drawn > 0 and popped.renderer().pixels_drawn <= 32 * 12);
}

/// Two frames of one color each.
fn makeBlinking() !image.Image {
    const gpa = testing.allocator;
    const frames = try gpa.alloc(image.Frame, 2);
    for (frames, [2]u8{ 0, 255 }) |*frame, level| {
        const pixels = try gpa.alloc(u8, 20 * 10 * 4);
        for (0..pixels.len / 4) |texel| pixels[texel * 4 ..][0..4].* = .{ level, 128, 128, 255 };
        frame.* = .{ .pixels = pixels, .duration = .fromMilliseconds(40) };
    }
    return .{ .width = 20, .height = 10, .pixels = frames[0].pixels, .animation = .{ .frames = frames, .plays = null } };
}

test "a picture that moves on under a pop-up or in it draws there alone" {
    for ([_]bool{ false, true }) |is_inside| {
        var state: Page.State = .{};
        var popped: Popped = undefined;
        try popped.init(&state);
        defer popped.deinit();
        popped.app.now = .fromNanoseconds(0);
        const handle = try popped.window.content.addImage(try makeBlinking());
        if (is_inside) state.inside = .{ .handle = handle } else state.behind = .{ .handle = handle };
        popped.window.invalidate();
        try popped.ready();
        const at: usize = if (is_inside) (45 * 120 + 20) * 4 else (15 * 120 + 20) * 4;
        var levels: [4]u8 = undefined;
        for (&levels, 1..) |*level, turn| {
            popped.app.now = .fromNanoseconds(@as(i96, @intCast(turn)) * 50 * std.time.ns_per_ms);
            const draws = popped.draws();
            try popped.ready();
            try testing.expectEqual(draws + 1, popped.draws());
            const most: u64 = if (is_inside) 22 * 12 else 56 * 46;
            try testing.expect(popped.renderer().pixels_drawn <= most);
            level.* = popped.renderer().pixels()[at];
        }
        try testing.expect(@max(levels[0], levels[1]) - @min(levels[0], levels[1]) > 40);
        try testing.expectEqual(levels[0..2].*, levels[2..4].*);
    }
}

test "a video that plays under a pop-up or in it draws there alone" {
    for ([_]bool{ false, true }) |is_inside| {
        const player = try video.Player.createMade(testing.allocator, testing.io, .{ .width = 40, .height = 20, .count = 10 });
        defer player.destroy();
        const state: Page.State = .{ .player = player, .is_playing_inside = is_inside };
        var popped: Popped = undefined;
        try popped.init(&state);
        defer popped.deinit();
        popped.app.now = .fromNanoseconds(0);
        player.play();
        try popped.ready();
        for (1..4) |turn| {
            player.waitQueued(1);
            popped.app.now = .fromNanoseconds(@as(i96, @intCast(turn)) * 40 * std.time.ns_per_ms);
            const draws = popped.draws();
            try popped.ready();
            errdefer std.debug.print("turn {d}, inside {}: {d} draws after {d}, drew {any}\n", .{ turn, is_inside, popped.draws(), draws, popped.renderer().areas_drawn.rects() });
            // Twice where the decoder's wake came before the frame.
            try testing.expect(popped.draws() > draws);
            const most: u64 = if (is_inside) 42 * 22 else 88 * 68;
            try testing.expect(popped.renderer().pixels_drawn <= most);
        }
    }
}

test "a pop-up takes its next frame with its present, and draws all of it again where that failed" {
    var state: Page.State = .{};
    var popped: PoppedOn(Presenting) = undefined;
    try popped.init(&state);
    defer popped.deinit();
    const popup = popped.app.platform.popups.items[0];
    const renderer = popped.renderer();
    // An event that changes nothing, for a turn of the loop.
    const turn: input.Envelope = envelope(0, .{ .pointer_move = .{ .x = 1, .y = 1 } });
    state.caret = red;
    popped.window.invalidate();
    const draws = renderer.draws();
    try popped.wake(&.{turn});
    try testing.expectEqual(draws + 1, renderer.draws());
    try testing.expectEqual(0, popup.frame_requests);

    renderer.has_missed = true;
    try popped.wake(&.{turn});
    try testing.expectEqual(1, popup.frame_requests);
    try testing.expectEqual(draws + 1, renderer.draws());
    try popped.ready();
    try testing.expectEqual(draws + 2, renderer.draws());
    const drawn = &popped.app.windows.items[0].popups.list.items[0].drawn;
    try testing.expect(drawn.damage.holds(.{ .w = menu_size.w, .h = menu_size.h }));
}

/// Lines that scroll under a menu in a pop-up.
const Lines = struct {
    pub const Props = Page.Props;

    pub fn render(_: *Lines, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x102030) });
        defer ui.close(page);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill });
        for (0..60) |index| ui.close(ui.open(.{ .id = .index(index), .width = .fill, .height = .{ .fixed = 20 }, .background = if (index % 2 == 0) red else blue }));
        ui.close(list);
        const menu = ui.open(props.state.look.with(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = page, .side = .bottom } },
            .width = .{ .fixed = menu_size.w },
            .height = .{ .fixed = menu_size.h },
        }));
        ui.close(menu);
        ui.popOut(menu);
    }
};

test "a pop-up draws nothing in a frame where a scroll moves the lines under it by less than a pixel" {
    const state: Page.State = .{};
    var popped: PoppedOf(Popping, Lines) = undefined;
    try popped.init(&state);
    defer popped.deinit();
    const window = &popped.app.windows.items[0].content;
    const at: Point = .{ .x = 40, .y = 40 };
    var now: Io.Timestamp = .fromNanoseconds(0);
    popped.app.now = now;
    try popped.ready();
    for (0..6) |index| {
        now = now.addDuration(.fromMilliseconds(10));
        popped.app.now = now;
        try popped.wake(&.{envelope(0, .{ .scroll_from = .{ .position = at, .delta = .{ .y = 9 }, .source = .finger, .time = @intCast(10 * index) } })});
        try popped.ready();
    }
    // The fingers lift, and the list coasts to rest.
    try popped.wake(&.{envelope(0, .{ .scroll_from = .{ .position = at, .source = .finger, .has_ended = true, .time = 55 } })});
    var moved: u32 = 0;
    var stood: u32 = 0;
    while (window.hasFrameTimers()) {
        try testing.expect(moved + stood < 1000);
        now = now.addDuration(.fromMilliseconds(16));
        popped.app.now = now;
        const draws = popped.draws();
        try popped.ready();
        // Where no line moves by a pixel, the window draws its bar at most.
        const is_moved = window.renderer.pixels_drawn > size.w * size.h / 2;
        try testing.expectEqual(draws + @intFromBool(is_moved), popped.draws());
        if (is_moved) moved += 1 else stood += 1;
    }
    try testing.expect(moved > 10 and stood > 10);
}

/// A page with no text but the words of its menu in a pop-up.
const Letter = struct {
    pub const Props = Page.Props;

    pub fn render(_: *Letter, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x102030) });
        defer ui.close(page);
        const menu = ui.open(props.state.look.with(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = page, .side = .bottom } },
            .width = .{ .fixed = menu_size.w },
            .height = .{ .fixed = menu_size.h },
        }));
        defer ui.close(menu);
        ui.popOut(menu);
        const around = ui.open(.{ .filter = props.state.around });
        defer ui.close(around);
        ui.write(props.state.words, .{ .size = 40, .color = .rgb(0xf0f0f0) });
    }
};

test "a pop-up shows a glyph where the atlas held another" {
    const Shaded = struct {
        pub const Platform = Popping.Platform;
        pub const Renderer = Popping.Renderer;
        pub const Text = @import("../testing/FallbackText.zig");
    };
    for ([_]Page.State{
        .{ .look = opaque_menu },
        .{ .look = opaque_menu, .around = &.{.{ .brightness = 1 }} },
        .{ .look = glass },
    }) |start| {
        var state = start;
        state.words = "x";
        var popped: PoppedOf(Shaded, Letter) = undefined;
        try popped.init(&state);
        defer popped.deinit();
        const last = &popped.app.windows.items[0].popups.list.items[0].last;
        for ([_][]const u8{ "y", "x" }) |words| {
            const was = last.lists[0].records.getLast();
            // The next glyph takes the first place, where the last one is.
            popped.app.windows.items[0].content.text.atlas.clear();
            state.words = words;
            popped.window.invalidate();
            try popped.ready();
            if (start.around.len == 0) try testing.expectEqual(was, last.lists[0].records.getLast());
            try popped.expectFresh(&state);
        }
    }
}
