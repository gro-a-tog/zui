//! What a pop-up shows around its element: the shadow, the ring and the arrow
//! that the element has inside the window.

const std = @import("std");
const testing = std.testing;
const App = @import("../app.zig").App;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Edges = geometry.Edges;

const Popping = @import("popup_test.zig").Software;
const TestApp = App(Popping);
/// A window that shows its menu inside.
const Window = @import("../Window.zig").Window(struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = Popping.Renderer;
    pub const Text = Popping.Text;
});

const size: geometry.Size = .{ .w = 240, .h = 200 };
const menu_size: geometry.Size = .{ .w = 80, .h = 60 };
/// Where the button stands, and the menu under it.
const button: geometry.Rect = .{ .x = 72, .y = 40, .w = 20, .h = 12 };
const place: geometry.Point = .{ .x = button.x, .y = button.y + button.h };

const State = struct {
    blur: f16 = 0,
    has_ring: bool = false,
    has_arrow: bool = false,
    is_glass: bool = false,
};

/// Stripes and a menu, which holds a list longer than itself and words for a
/// screen reader alone.
const Page = struct {
    /// What the box points at until the body runs again.
    falling: [1]style.Shadow = undefined,
    more: style.Shadows = undefined,

    pub const Props = struct { state: *const State };

    pub fn render(self: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xd0d8e0) });
        defer ui.close(page);
        for (0..10) |index| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .background = if (index % 2 == 0) .rgb(0xe0c040) else .rgb(0x40a0e0) }));
        const trigger = ui.open(.{
            .position = .absolute,
            .inset = &.{ .left = .{ .fixed = button.x }, .top = .{ .fixed = button.y } },
            .width = .{ .fixed = button.w },
            .height = .{ .fixed = button.h },
        });
        ui.close(trigger);
        self.falling = .{.{ .offset = .{ .x = 0, .y = if (state.blur > 0) 4 else 0 }, .blur = state.blur, .color = .rgba(0x00000090) }};
        self.more = .{ .list = &self.falling };
        const menu = ui.open(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom } },
            .width = .{ .fixed = menu_size.w },
            .height = .{ .fixed = menu_size.h },
            .radius = .all(8),
            .background = if (state.is_glass) .rgba(0xffffff60) else .rgb(0xffffff),
            .shadow = .{ .spread = if (state.has_ring) 1 else 0, .color = .rgb(0x203040) },
            .more_shadows = &self.more,
            .backdrop_filter = if (state.is_glass) &.{.{ .blur = 3 }} else &.{},
        });
        defer ui.close(menu);
        ui.popOut(menu);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill });
        for (0..20) |index| ui.close(ui.open(.{ .id = .index(index), .width = .fill, .height = .{ .fixed = 20 }, .background = .rgba(0x80a0c040) }));
        ui.close(list);
        boxAt(ui, .{ .x = -9999, .y = 0 }, .{});
        if (state.has_arrow) boxAt(ui, .{ .x = 14, .y = -5 }, .{ .transform = .rotationZ(std.math.pi / 4.0) });
    }

    fn boxAt(ui: *Ui, at: geometry.Point, look: style.Box) void {
        const inset: style.Inset = .{ .left = .{ .fixed = at.x }, .top = .{ .fixed = at.y } };
        ui.close(ui.open(look.with(.{ .position = .absolute, .inset = &inset, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0xc03060) })));
    }
};

fn envelope(window: u32, event: input.Event) input.Envelope {
    return .{ .window = @fromBackingInt(window), .event = event };
}

/// An app whose `Page` has its menu in a pop-up at `place`.
const Popped = struct {
    app: TestApp,
    window: *TestApp.Window,

    fn init(popped: *Popped, state: *const State, scale: f32) !void {
        popped.app = try .init(testing.allocator, testing.io, .{ .scale = scale });
        errdefer popped.app.deinit();
        popped.window = try popped.app.openWindow(Page, .{ .state = state }, .{ .size = size });
        try popped.wake(&.{ envelope(0, .{ .resize = .{ .size = size, .scale = scale } }), envelope(0, .frame_ready) });
        const popup = popped.shown();
        popup.at = place;
        try popped.wake(&.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = popup.size(), .scale = scale } }), envelope(0, .frame_ready) });
        try popped.ready();
    }

    fn deinit(popped: *Popped) void {
        popped.app.deinit();
    }

    fn wake(popped: *Popped, events: []const input.Envelope) !void {
        popped.app.platform.wakes = &.{events};
        try popped.app.poll(.none);
    }

    /// Says that the platform takes a frame of the pop-up and of the window.
    fn ready(popped: *Popped) !void {
        try popped.wake(&.{ envelope(@backingInt(popped.shown().id()), .frame_ready), envelope(0, .frame_ready) });
    }

    fn shown(popped: *const Popped) *Popping.Platform.Popup {
        return popped.app.platform.popups.items[0];
    }

    /// Fails unless the pop-up over its window shows what `state` shows with the
    /// menu inside the window.
    fn expectInside(popped: *const Popped, state: *const State, scale: f32) !void {
        var inside: Window = try .init(testing.allocator, testing.io, Page, .{ .state = state }, .{ .size = size, .scale = scale });
        defer inside.deinit();
        try inside.frame();
        const under = &popped.window.content.renderer;
        const popup = &popped.app.windows.items[0].popups.list.items[0].renderer.?;
        const outset = popped.shown().placement.outset;
        const left: usize = @as(usize, @round(place.x * scale)) - @as(usize, @round(outset.left * scale));
        const top: usize = @as(usize, @round(place.y * scale)) - @as(usize, @round(outset.top * scale));
        var worst: u8 = 0;
        for (0..under.size[1]) |y| for (0..under.size[0]) |x| {
            const expected = pixelOf(&inside.renderer, x, y);
            var got = pixelOf(under, x, y);
            if (x >= left and y >= top and x - left < popup.size[0] and y - top < popup.size[1]) got = over(pixelOf(popup, x - left, y - top), got);
            for (expected[0..3], got[0..3]) |a, b| worst = @max(worst, @max(a, b) - @min(a, b));
        };
        errdefer std.log.err("{any} at scale {d}: {d} levels", .{ state.*, scale, worst });
        try testing.expect(worst <= 2);
    }
};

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

test "a pop-up shows the shadow, the ring and the arrow of its element as the window does, and is no larger than one without" {
    const cases = [_]struct { state: State, outset: Edges }{
        .{ .state = .{}, .outset = .{} },
        .{ .state = .{ .is_glass = true }, .outset = .{} },
        .{ .state = .{ .has_ring = true }, .outset = .all(1) },
        // The blur of a shadow reaches one and a half times its length.
        .{ .state = .{ .blur = 12 }, .outset = .{ .top = 14, .right = 18, .bottom = 22, .left = 18 } },
        .{ .state = .{ .blur = 12, .has_ring = true, .has_arrow = true, .is_glass = true }, .outset = .{ .top = 14, .right = 18, .bottom = 22, .left = 18 } },
        .{ .state = .{ .has_arrow = true }, .outset = .{ .top = 8 } },
    };
    for ([_]f32{ 1, 1.25, 2 }) |scale| for (cases) |case| {
        var popped: Popped = undefined;
        try popped.init(&case.state, scale);
        defer popped.deinit();
        inline for (.{ "top", "right", "bottom", "left" }) |side| {
            const wanted = @field(case.outset, side);
            const got = @field(popped.shown().placement.outset, side);
            errdefer std.log.err("{any} at scale {d}: {d} past the {s} side", .{ case.state, scale, got, side });
            // What a transform draws counts with the pixel that smooths its edge,
            // and a scale of 1.25 rounds.
            const is_exact = wanted == 0 or (scale != 1.25 and !case.state.has_arrow);
            try testing.expect(got == wanted or (!is_exact and got > wanted and got <= wanted + 2));
        }
        try testing.expectEqual(menu_size, popped.shown().placement.size);
        try popped.expectInside(&case.state, scale);
    };
}

test "a pop-up grows with the shadow of its element and keeps where it stands" {
    var state: State = .{};
    var popped: Popped = undefined;
    try popped.init(&state, 1);
    defer popped.deinit();
    for ([_]f16{ 6, 20, 0 }) |blur| {
        state.blur = blur;
        popped.window.invalidate();
        try popped.ready();
        try testing.expectEqual(place, popped.shown().position());
        try popped.expectInside(&state, 1);
    }
    try testing.expectEqual(Edges{ .top = 32, .right = 32, .bottom = 48, .left = 32 }, popped.shown().placement.outset);
}
