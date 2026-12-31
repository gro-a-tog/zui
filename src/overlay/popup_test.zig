//! The pop-up windows of an app, on a platform that a test speaks for: it
//! opens pop-ups, says where it placed them when the test says so, and
//! hands out the events the test scripts.

const std = @import("std");
const testing = std.testing;
const anchor = @import("anchor.zig");
const App = @import("../app.zig").App;
const Core = @import("../Window.zig");
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const Layer = @import("Layer.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const TestBackend = @import("../testing.zig").Backend;
const Ui = @import("../Ui.zig");
const Color = geometry.Color;
const Point = geometry.Point;

const Fake = struct {
    pub const Platform = @import("../testing.zig").PopupPlatform;
    pub const Renderer = TestBackend.Renderer;
    pub const Text = TestBackend.Text;
};

/// The platform of `Fake` with the renderer that draws on the CPU.
pub const Software = struct {
    pub const Platform = @import("../testing.zig").PopupPlatform;
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = TestBackend.Text;
};

const trigger_color: Color = .rgb(0x808080);
const menu_color: Color = .rgb(0x204060);
const selected_color: Color = .rgb(0xf0c030);
const item_color: Color = .rgb(0x40a060);

/// A window of 400 by 300 with a button at its bottom left, 80 by 30 at
/// 10,260, that opens a menu 200 wide under it, 4 below, with one item.
const Menus = struct {
    is_open: bool = false,

    pub const Props = struct { log: *Log, height: f32, asks: bool };

    const Log = struct {
        chosen: u32 = 0,
        dismissed: u32 = 0,
    };

    pub fn render(self: *Menus, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .end, .padding = .all(10) });
        defer ui.close(page);
        const trigger = ui.open(.{ .id = .named("trigger"), .width = .{ .fixed = 80 }, .height = .{ .fixed = 30 }, .background = trigger_color, .clickable = true });
        ui.close(trigger);
        if (ui.wasClicked(trigger)) self.is_open = !self.is_open;
        if (!self.is_open) return;
        const menu = ui.open(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .gap = 4 } },
            .dismiss = .outside_press,
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = props.height },
            .background = menu_color,
        });
        defer ui.close(menu);
        if (props.asks) ui.popOut(menu);
        if (ui.wasDismissed(menu)) {
            self.is_open = false;
            props.log.dismissed += 1;
        }
        const item = ui.open(.{ .id = .named("item"), .width = .fill, .height = .{ .fixed = 30 }, .background = item_color, .clickable = true });
        ui.close(item);
        if (ui.wasClicked(item)) {
            self.is_open = false;
            props.log.chosen += 1;
        }
    }
};

const TestApp = App(Fake);

fn envelope(window: u32, event: input.Event) input.Envelope {
    return .{ .window = @fromBackingInt(window), .event = event };
}

fn wake(app: *TestApp, events: []const input.Envelope) !void {
    app.platform.wakes = &.{events};
    try app.poll(.none);
}

fn click(app: *TestApp, at: Point) !void {
    try wake(app, &.{
        envelope(0, .{ .pointer_move = at }),
        envelope(0, .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } }),
        envelope(0, .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } }),
        envelope(0, .frame_ready),
    });
}

/// Whether a record of the last scene `renderer` drew has `color`, and
/// where it is.
fn findColor(renderer: *const Fake.Renderer, color: Color) !?geometry.Rect {
    const records = try renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (std.meta.eql(record.color, color)) return record.rect;
    }
    return null;
}

fn openMenus(app: *TestApp, log: *Menus.Log, height: f32, asks: bool) !*TestApp.Window {
    const window = try app.openWindow(Menus, .{ .log = log, .height = height, .asks = asks }, .{ .size = .{ .w = 400, .h = 300 } });
    try wake(app, &.{ envelope(0, .{ .resize = .{ .size = .{ .w = 400, .h = 300 }, .scale = 1 } }), envelope(0, .frame_ready) });
    return window;
}

test "a menu that asks for a pop-up opens in one that the platform places, draws there and not in the window, and takes clicks where it was put" {
    var log: Menus.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try openMenus(&app, &log, 120, true);
    try testing.expect(window.content.core.overlays.has_popups);

    try click(&app, .{ .x = 50, .y = 275 });
    try testing.expectEqual(1, app.platform.popups.items.len);
    const popup = app.platform.popups.items[0];
    try testing.expectEqual(geometry.Rect{ .x = 10, .y = 260, .w = 80, .h = 30 }, popup.placement.anchor);
    try testing.expectEqual(geometry.Size{ .w = 200, .h = 120 }, popup.placement.size);
    try testing.expectEqual(4, popup.placement.gap);
    try testing.expectEqual(null, try findColor(&window.content.renderer, menu_color));

    // The platform flips it above the button, as a compositor does to keep
    // it on the display.
    popup.at = .{ .x = 10, .y = 136 };
    try wake(&app, &.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = .{ .w = 200, .h = 120 }, .scale = 1 } }), envelope(0, .frame_ready) });
    const drawn = &app.windows.items[0].popups.list.items[0].renderer.?;
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 200, .h = 120 }, (try findColor(drawn, menu_color)).?);
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 200, .h = 30 }, (try findColor(drawn, item_color)).?);
    try testing.expectEqual(null, try findColor(&window.content.renderer, menu_color));

    // Its item is where the platform put the menu, in the window's
    // coordinates, as the pointer's events on the pop-up come.
    try click(&app, .{ .x = 50, .y = 150 });
    try testing.expectEqual(1, log.chosen);
    try testing.expectEqual(0, app.platform.popups.items.len);
    try testing.expectEqual(1, app.platform.closed_popups);
}

test "a menu that fits on no side inside its window becomes a pop-up without asking, and the system's dismissal closes it" {
    var log: Menus.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    _ = try openMenus(&app, &log, 320, false);
    try click(&app, .{ .x = 50, .y = 275 });
    try testing.expectEqual(1, app.platform.popups.items.len);
    const popup = app.platform.popups.items[0];
    try wake(&app, &.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = .{ .w = 200, .h = 320 }, .scale = 1 } }), envelope(0, .frame_ready) });

    // popup_done of the compositor, as the platform reports it.
    try wake(&app, &.{ envelope(@backingInt(popup.id()), .close_requested), envelope(0, .frame_ready) });
    try testing.expectEqual(1, log.dismissed);
    try testing.expectEqual(0, app.platform.popups.items.len);
}

test "a menu that fits inside its window and does not ask stays in the window" {
    var log: Menus.Log = .{};
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try openMenus(&app, &log, 120, false);
    try click(&app, .{ .x = 50, .y = 275 });
    try testing.expectEqual(0, app.platform.popups.items.len);
    try testing.expectEqual(geometry.Rect{ .x = 10, .y = 136, .w = 200, .h = 120 }, (try findColor(&window.content.renderer, menu_color)).?);
    _ = scene;
}

/// A `Menus` whose menu holds a line of text, which its class gives a color to
/// select in.
const Texts = struct {
    pub const Props = struct {};
    const sheet = ".menu::selection { background-color: #f0c030 }";

    pub fn render(_: *Texts, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .end, .padding = .all(10) });
        defer ui.close(page);
        const trigger = ui.open(.{ .id = .named("trigger"), .width = .{ .fixed = 80 }, .height = .{ .fixed = 30 } });
        ui.close(trigger);
        const menu = ui.open(.{
            .id = .named("menu"),
            .classes = &.{.named("menu")},
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .gap = 4 } },
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 120 },
            .background = menu_color,
        });
        defer ui.close(menu);
        ui.popOut(menu);
        ui.write("copy me", .{ .size = 20 });
    }
};

test "a selection in a pop-up shows in the pop-up's window, also where that reaches past the app's window" {
    var app: TestApp = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const window = try app.openWindow(Texts, .{}, .{ .size = .{ .w = 400, .h = 300 } });
    try window.content.setSheet(Texts.sheet, null);
    try wake(&app, &.{ envelope(0, .{ .resize = .{ .size = .{ .w = 400, .h = 300 }, .scale = 1 } }), envelope(0, .frame_ready) });
    const popup = app.platform.popups.items[0];
    // One pop-up is under the window, and one over it.
    for ([_]Point{ .{ .x = 10, .y = 320 }, .{ .x = 10, .y = 136 } }) |at| {
        popup.at = at;
        try wake(&app, &.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = .{ .w = 200, .h = 120 }, .scale = 1 } }), envelope(0, .frame_ready) });
        const from: Point = .{ .x = at.x + 1, .y = at.y + 10 };
        const to: Point = .{ .x = at.x + 41, .y = at.y + 10 };
        try wake(&app, &.{
            envelope(0, .{ .pointer_move = from }),
            envelope(0, .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } }),
            envelope(0, .{ .pointer_move = to }),
            envelope(0, .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } }),
            envelope(0, .frame_ready),
        });
        try wake(&app, &.{ envelope(@backingInt(popup.id()), .frame_ready), envelope(0, .frame_ready) });
        const drawn = &app.windows.items[0].popups.list.items[0].renderer.?;
        try testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 40, .h = 20 }, (try findColor(drawn, selected_color)).?);
        try testing.expectEqual(null, try findColor(&window.content.renderer, selected_color));
    }
}

/// A menu in a pop-up that holds a turned box with an effect, in a window with no
/// other.
const Turned = struct {
    pub const Props = struct {};

    pub fn render(_: *Turned, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const menu = ui.open(.{ .id = .named("menu"), .position = .{ .anchored = .{ .to = page, .side = .bottom } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 } });
        defer ui.close(menu);
        ui.popOut(menu);
        ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .background = .rgb(0x3060a0), .transform = .rotationZ(0.3), .filter = &.{.{ .brightness = 0.5 }} }));
    }
};

test "a pop-up draws the effect of a turned box in it, also when nothing else in the window has one" {
    var app: App(Software) = try .init(testing.allocator, testing.io, .{});
    defer app.deinit();
    const size: geometry.Size = .{ .w = 100, .h = 80 };
    const window = try app.openWindow(Turned, .{}, .{ .size = size });
    app.platform.wakes = &.{&.{ envelope(0, .{ .resize = .{ .size = size, .scale = 1 } }), envelope(0, .frame_ready) }};
    try app.poll(.none);
    const popup = app.platform.popups.items[0];
    app.platform.wakes = &.{&.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = popup.placement.size, .scale = 1 } }), envelope(0, .frame_ready) }};
    try app.poll(.none);
    for (0..3) |_| {
        const renderer = &app.windows.items[0].popups.list.items[0].renderer.?;
        const middle = (20 * renderer.size[0] + 30) * 4;
        try testing.expectEqualSlices(u8, &.{ 0x18, 0x30, 0x50, 0xff }, renderer.pixels()[middle..][0..4]);
        window.invalidate();
        app.platform.wakes = &.{&.{ envelope(@backingInt(popup.id()), .frame_ready), envelope(0, .frame_ready) }};
        try app.poll(.none);
    }
}

/// A trigger with a menu that keeps `margin` from it.
const Spaced = struct {
    pub const Props = struct { trigger: geometry.Rect, side: style.Anchor.Side, alignment: style.Anchor.Alignment, margin: style.Margin, is_popup: bool };

    pub fn render(_: *Spaced, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const trigger = ui.open(.{
            .position = .absolute,
            .inset = &.{ .left = .{ .fixed = props.trigger.x }, .top = .{ .fixed = props.trigger.y } },
            .width = .{ .fixed = props.trigger.w },
            .height = .{ .fixed = props.trigger.h },
        });
        ui.close(trigger);
        const menu = ui.open(.{
            .position = .{ .anchored = .{ .to = trigger, .side = props.side, .alignment = props.alignment, .gap = 4 } },
            .margin = props.margin,
            .width = .{ .fixed = 60 },
            .height = .{ .fixed = 40 },
        });
        defer ui.close(menu);
        if (props.is_popup) ui.popOut(menu);
    }

    fn open(app: *TestApp, props: Props, size: geometry.Size, scale: f32) !*const Core {
        const window = try app.openWindow(Spaced, props, .{ .size = size });
        try wake(app, &.{ envelope(0, .{ .resize = .{ .size = size, .scale = scale } }), envelope(0, .frame_ready) });
        return &window.content.core;
    }
};

test "a system that knows no margins places a pop-up where the element goes inside a larger window" {
    const margins = [_]style.Margin{
        .{},
        .auto,
        .{ .left = .{ .fixed = -12 } },
        .{ .right = .{ .fixed = -12 } },
        .{ .top = .{ .fixed = 8 }, .bottom = .{ .fixed = 4 } },
        // Less than nothing is left of the trigger.
        .{ .top = .{ .fixed = -30 }, .right = .{ .fixed = 50 }, .bottom = .{ .fixed = -30 }, .left = .{ .fixed = 50 } },
    };
    const window: geometry.Size = .{ .w = 200, .h = 120 };
    // One at each edge of the window. Every place is a whole device pixel at
    // both scales, where the window moves the element to the nearest one.
    const triggers = [_]Point{ .{ .x = 0, .y = 50 }, .{ .x = 160, .y = 50 }, .{ .x = 80, .y = 0 }, .{ .x = 80, .y = 100 } };
    const spots = [_]struct { style.Anchor.Side, style.Anchor.Alignment }{ .{ .bottom, .start }, .{ .top, .end }, .{ .right, .center }, .{ .left, .end } };
    const larger: Point = .{ .x = 300, .y = 200 };
    for ([_]f32{ 1, 1.5 }) |scale| for (margins) |margin| for (triggers) |at| for (spots) |spot| {
        const side, const alignment = spot;
        var popped: TestApp = try .init(testing.allocator, testing.io, .{ .scale = scale });
        defer popped.deinit();
        _ = try Spaced.open(&popped, .{ .trigger = .{ .x = at.x, .y = at.y, .w = 40, .h = 20 }, .side = side, .alignment = alignment, .margin = margin, .is_popup = true }, window, scale);
        const placement = popped.platform.popups.items[0].placement;
        const everywhere: geometry.Rect = .{ .x = -10_000, .y = -10_000, .w = 20_000, .h = 20_000 };
        const placed = anchor.place(placement.anchor, placement.size, .{ .to = .root, .side = placement.side, .alignment = placement.alignment, .gap = placement.gap }, everywhere);

        var inside: TestApp = try .init(testing.allocator, testing.io, .{ .scale = scale });
        defer inside.deinit();
        const core = try Spaced.open(&inside, .{ .trigger = .{ .x = larger.x + at.x, .y = larger.y + at.y, .w = 40, .h = 20 }, .side = side, .alignment = alignment, .margin = margin, .is_popup = false }, .{ .w = 800, .h = 600 }, scale);
        try testing.expectEqual(0, inside.platform.popups.items.len);
        const wanted = Layer.placedAt(core, core.overlays.open.items[0]);
        errdefer std.log.err("{any} {t} {t} at {any}, scale {d}", .{ margin, side, alignment, at, scale });
        try testing.expectEqual(Point{ .x = wanted.x - larger.x, .y = wanted.y - larger.y }, placed);
        try testing.expect(placement.anchor.w >= 1 and placement.anchor.h >= 1);
    };
}
