//! What a pop-up with a `backdrop-filter` shows of the window under it on the
//! GPU, compared with the same element inside the window.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const input = zui.input;
const style = zui.style;
const Ui = zui.Ui;
const test_context = @import("test_context.zig");

const OnGpu = struct {
    pub const Platform = zui.testing.PopupPlatform;
    pub const Renderer = @import("Renderer.zig");
    pub const Text = zui.testing.Backend.Text;
};
const OnCpu = struct {
    pub const Platform = zui.testing.PopupPlatform;
    pub const Renderer = zui.software.Renderer;
    pub const Text = zui.testing.Backend.Text;
};
/// A window that shows its menu inside.
const Window = zui.Window(struct {
    pub const Platform = zui.testing.Backend.Platform;
    pub const Renderer = OnGpu.Renderer;
    pub const Text = zui.testing.Backend.Text;
});

const window_size: zui.geometry.Size = .{ .w = 240, .h = 160 };
/// Where the button stands, and so the menu under it.
const button: zui.geometry.Rect = .{ .x = 30, .y = 14, .w = 12, .h = 6 };
const menu_size: zui.geometry.Size = .{ .w = 150, .h = 110 };

const State = struct {
    stripe: Color = .rgb(0x20c0e0),
    /// The color of the last line, which the menu is not over.
    last: Color = .rgb(0x804010),
    /// The color of a caret in the menu.
    caret: Color = .rgb(0xffffff),
    look: *const style.Box,
};

/// Where the caret stands in the menu, and a box that lights up there.
const caret: zui.geometry.Rect = .{ .x = 60, .y = 30, .w = 2, .h = 12 };
const lit: zui.geometry.Rect = .{ .x = 20, .y = 60, .w = 40, .h = 14 };

/// Lines of words over stripes, a turned box, one with a filter of its own,
/// and a menu that asks for a pop-up.
const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x102030) });
        defer ui.close(page);
        for (0..10) |line| {
            const row = ui.open(.{ .direction = .row, .width = .fill, .height = .{ .fixed = 16 }, .background = if (line == 9) props.state.last else if (line % 2 == 0) props.state.stripe else .rgb(0x804010) });
            defer ui.close(row);
            ui.write("some words of a line as wide as the window", .{ .size = 12, .color = .rgb(0xf0f0f0) });
        }
        placed(ui, .{ .x = 50, .y = 40 }, .{ .transform = .rotationZ(0.4) });
        placed(ui, .{ .x = 110, .y = 70 }, .{ .filter = &.{.{ .blur = 2 }}, .radius = .all(8) });
        const trigger = ui.open(.{
            .position = .absolute,
            .inset = &.{ .left = .{ .fixed = button.x }, .top = .{ .fixed = button.y } },
            .width = .{ .fixed = button.w },
            .height = .{ .fixed = button.h },
        });
        ui.close(trigger);
        const menu = ui.open(props.state.look.with(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom } },
            .width = .{ .fixed = menu_size.w },
            .height = .{ .fixed = menu_size.h },
        }));
        defer ui.close(menu);
        ui.popOut(menu);
        ui.write("a menu", .{ .size = 12, .color = .rgb(0xffffff) });
        placedIn(ui, caret, .{ .background = props.state.caret });
        placedIn(ui, lit, .{ .background = .rgb(0x204060), .hover = .{ .background = .rgb(0x40a060) }, .clickable = true });
    }

    fn placed(ui: *Ui, at: zui.geometry.Point, look: style.Box) void {
        placedIn(ui, .{ .x = at.x, .y = at.y, .w = 50, .h = 30 }, look.with(.{ .background = .rgb(0x30a040) }));
    }

    fn placedIn(ui: *Ui, at: zui.geometry.Rect, look: style.Box) void {
        const inset: style.Inset = .{ .left = .{ .fixed = at.x }, .top = .{ .fixed = at.y } };
        ui.close(ui.open(look.with(.{ .position = .absolute, .inset = &inset, .width = .{ .fixed = at.w }, .height = .{ .fixed = at.h } })));
    }
};

const looks = [_]style.Box{
    .{ .backdrop_filter = &.{.{ .blur = 5 }}, .background = .rgba(0x20406080) },
    .{ .backdrop_filter = &.{ .{ .blur = 8 }, .{ .saturate = 1.8 } }, .radius = .all(14) },
    .{ .backdrop_filter = &.{.{ .brightness = 0.5 }}, .radius = .all(30), .opacity = 0.6, .background = .rgba(0xf0f0f040) },
};

fn envelope(window: u32, event: input.Event) input.Envelope {
    return .{ .window = @fromBackingInt(window), .event = event };
}

/// An app of `Backend` that has the menu of its `Page` in a pop-up.
fn Popped(comptime Backend: type) type {
    return struct {
        const Self = @This();

        app: zui.App(Backend),

        /// The pop-up stands at `at`.
        fn init(popped: *Self, state: *const State, at: zui.geometry.Point, scale: f32) !void {
            popped.app = try .init(gpa, testing.io, .{ .scale = scale });
            errdefer popped.app.deinit();
            _ = try popped.app.openWindow(Page, .{ .state = state }, .{ .size = window_size });
            try popped.wake(&.{ envelope(0, .{ .resize = .{ .size = window_size, .scale = scale } }), envelope(0, .frame_ready) });
            const popup = popped.app.platform.popups.items[0];
            popup.at = at;
            try popped.wake(&.{ envelope(@backingInt(popup.id()), .{ .resize = .{ .size = menu_size, .scale = scale } }), envelope(0, .frame_ready) });
            try popped.draw();
        }

        fn deinit(popped: *Self) void {
            popped.app.deinit();
        }

        fn wake(popped: *Self, events: []const input.Envelope) !void {
            popped.app.platform.wakes = &.{events};
            try popped.app.poll(.none);
        }

        fn draw(popped: *Self) !void {
            popped.app.windows.items[0].invalidate();
            try popped.wake(&.{ envelope(@backingInt(popped.app.platform.popups.items[0].id()), .frame_ready), envelope(0, .frame_ready) });
        }

        /// Fails unless the pop-up shows what one that opens now at `at` does.
        fn expectFresh(popped: *Self, state: *const State, at: zui.geometry.Point) !void {
            var fresh: Self = undefined;
            try fresh.init(state, at, 1);
            defer fresh.deinit();
            const expected = try fresh.popupRenderer().readPixels(gpa);
            defer gpa.free(expected);
            const pixels = try popped.popupRenderer().readPixels(gpa);
            defer gpa.free(pixels);
            try testing.expectEqualSlices(u8, expected, pixels);
        }

        fn windowRenderer(popped: *Self) *Backend.Renderer {
            return &popped.app.windows.items[0].content.renderer;
        }

        fn popupRenderer(popped: *Self) *Backend.Renderer {
            return &popped.app.windows.items[0].popups.list.items[0].renderer.?;
        }
    };
}

/// The most that a channel of the pop-up over its window is apart from `state`
/// drawn with the menu inside the window.
fn worstOf(popped: *Popped(OnGpu), state: *const State, scale: f32) !u8 {
    var inside: Window = try .initShared(gpa, testing.io, try test_context.get(), Page, .{ .state = state }, .{ .size = window_size, .scale = scale }, .{});
    defer inside.deinit();
    try inside.frame();
    const expected = try inside.renderer.readPixels(gpa);
    defer gpa.free(expected);
    const under = try popped.windowRenderer().readPixels(gpa);
    defer gpa.free(under);
    const popup = try popped.popupRenderer().readPixels(gpa);
    defer gpa.free(popup);
    const width: usize = @trunc(menu_size.w * scale);
    const height: usize = @trunc(menu_size.h * scale);
    const stride: usize = @trunc(window_size.w * scale);
    const left: usize = @trunc(button.x * scale);
    const top: usize = @trunc((button.y + button.h) * scale);
    try testing.expectEqual(width * height * 4, popup.len);
    var worst: u8 = 0;
    for (0..height) |y| for (0..width) |x| {
        const over = popup[(y * width + x) * 4 ..][0..4];
        const at = ((y + top) * stride + x + left) * 4;
        for (expected[at..][0..3], under[at..][0..3], over[0..3]) |wanted, behind, color| {
            const shown = @min(255, color + (@as(u32, behind) * (255 - over[3]) + 127) / 255);
            worst = @max(worst, @as(u8, @intCast(@max(wanted, shown) - @min(wanted, shown))));
        }
    };
    return worst;
}

test "a pop-up with a backdrop filter shows on the GPU what the element shows inside the window, also after a change under it" {
    _ = try test_context.get();
    for ([_]f32{ 1, 2 }) |scale| for (&looks, 0..) |*look, which| {
        var state: State = .{ .look = look };
        var popped: Popped(OnGpu) = undefined;
        try popped.init(&state, .{ .x = button.x, .y = button.y + button.h }, scale);
        defer popped.deinit();
        for ([_]Color{ state.stripe, .rgb(0xf02020) }) |stripe| {
            state.stripe = stripe;
            try popped.draw();
            const worst = try worstOf(&popped, &state, scale);
            errdefer std.debug.print("look {d} at scale {d}: {d} levels apart\n", .{ which, scale, worst });
            try testing.expect(worst <= 3);
        }
    };
}

/// The pixels of `rect` and of one pixel around it.
fn pixelsAround(rect: zui.geometry.Rect) u64 {
    return @trunc((rect.w + 2) * (rect.h + 2));
}

test "a pop-up on the GPU draws what changed and shows what a new one does" {
    _ = try test_context.get();
    const plain: style.Box = .{ .background = .rgb(0x204060) };
    const at: zui.geometry.Point = .{ .x = button.x, .y = button.y + button.h };
    for ([_]*const style.Box{ &plain, &looks[0], &looks[1] }) |look| {
        var state: State = .{ .look = look };
        var popped: Popped(OnGpu) = undefined;
        try popped.init(&state, at, 1);
        defer popped.deinit();
        const popup = popped.app.platform.popups.items[0];

        state.caret = .rgb(0xf02020);
        try popped.draw();
        try testing.expect(try popped.popupRenderer().pixelsDrawn() <= pixelsAround(caret));
        try popped.expectFresh(&state, at);

        // A line beside the menu, and a body that says the same again.
        const draws = popup.frame_requests;
        state.last = .rgb(0xf02020);
        try popped.draw();
        try popped.draw();
        try testing.expectEqual(draws, popup.frame_requests);

        state.stripe = .rgb(0xf02020);
        try popped.draw();
        try testing.expectEqual(draws + @intFromBool(look != &plain), popup.frame_requests);
        try popped.expectFresh(&state, at);

        try popped.wake(&.{envelope(0, .{ .pointer_move = .{ .x = at.x + lit.x + 4, .y = at.y + lit.y + 4 } })});
        try popped.wake(&.{ envelope(@backingInt(popup.id()), .frame_ready), envelope(0, .frame_ready) });
        try testing.expectEqual(draws + 1 + @intFromBool(look != &plain), popup.frame_requests);
        try testing.expect(try popped.popupRenderer().pixelsDrawn() <= pixelsAround(lit));
    }
}

test "a pop-up past the edges of its window blurs on the GPU as on the CPU" {
    _ = try test_context.get();
    for (&looks, 0..) |*look, which| {
        const state: State = .{ .look = look };
        // The window ends 80 pixels into the pop-up and 60 pixels down.
        const at: zui.geometry.Point = .{ .x = window_size.w - 80, .y = window_size.h - 60 };
        var on_gpu: Popped(OnGpu) = undefined;
        try on_gpu.init(&state, at, 1);
        defer on_gpu.deinit();
        var on_cpu: Popped(OnCpu) = undefined;
        try on_cpu.init(&state, at, 1);
        defer on_cpu.deinit();
        const pixels = try on_gpu.popupRenderer().readPixels(gpa);
        defer gpa.free(pixels);
        OnGpu.Renderer.unpremultiply(pixels);
        const expected = on_cpu.popupRenderer().pixels();
        try testing.expectEqual(expected.len, pixels.len);
        var worst: u8 = 0;
        var pixel: usize = 0;
        while (pixel < pixels.len) : (pixel += 4) {
            const a = pixels[pixel..][0..4];
            const b = expected[pixel..][0..4];
            worst = @max(worst, @max(a[3], b[3]) - @min(a[3], b[3]));
            // A color of a pixel that is nearly clear has few levels.
            if (b[3] > 200) for (a[0..3], b[0..3]) |one, other| {
                worst = @max(worst, @max(one, other) - @min(one, other));
            };
        }
        errdefer std.debug.print("look {d} past the edges: {d} levels apart\n", .{ which, worst });
        // The matrix of a filter multiplies the level that each rounds away.
        try testing.expect(worst <= 6);
    }
}
