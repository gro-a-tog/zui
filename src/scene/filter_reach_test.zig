//! Tests of filters whose element a clip or the window's edge cuts:
//! filter-effects-1 §FilterProperty filters the element whole, and what is
//! around it clips the result.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const filter_reach = @import("filter_reach.zig");
const style = @import("../style.zig");
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const blue: Color = .rgb(0x0000ff);
const green: Color = .rgb(0x00ff00);

fn colorAt(window: *const Window, x: usize, y: usize) Color {
    const bytes = window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// How wide the hidden box of `Hidden` is, which a test changes and then
/// runs its body again.
var hidden_width: f32 = 10;

/// A box as tall as its view, in a view of its own.
const Hidden = struct {
    pub const Props = struct { width: f32 };

    pub fn render(_: *Hidden, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = props.width }, .height = .fill, .background = blue }));
    }
};

/// A clip 40 by 40 that shows none of the box in it, 50 further right, but
/// the shadow the box casts 50 to the left.
const Cast = struct {
    pub const Props = struct { mounts: bool = false };

    pub fn render(_: *Cast, ui: *Ui, props: Props) !void {
        const clip = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true });
        defer ui.close(clip);
        const box = ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .position = .relative, .inset = &.{ .left = .{ .fixed = 50 } }, .filter = &.{.{ .drop_shadow = .{ .offset = .{ .x = -50, .y = 0 }, .color = green } }} });
        defer ui.close(box);
        if (props.mounts) {
            _ = ui.mount(Hidden, .{ .width = hidden_width }, .{ .width = .fill, .height = .fill });
        } else {
            ui.close(ui.open(.{ .width = .{ .fixed = hidden_width }, .height = .fill, .background = blue }));
        }
    }
};

test "a drop shadow shows of an element that a clip hides, and follows what changes there" {
    for ([_]bool{ false, true }) |mounts| {
        hidden_width = 10;
        var window: Window = try .init(testing.allocator, testing.io, Cast, .{ .mounts = mounts }, .{ .size = .{ .w = 44, .h = 40 } });
        defer window.deinit();
        window.core.scene.background = white;
        try window.frame();
        try testing.expectEqual(green, colorAt(&window, 5, 10));
        try testing.expectEqual(white, colorAt(&window, 15, 10));
        // The box changes where nothing shows it.
        hidden_width = 20;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(green, colorAt(&window, 15, 10));
        try testing.expectEqual(white, colorAt(&window, 25, 10));
    }
}

test "a change that a clip hides damages what the filter around it shows" {
    for ([_]bool{ false, true }) |mounts| {
        hidden_width = 10;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Cast, .{ .mounts = mounts }, .{ .size = .{ .w = 44, .h = 40 }, .has_damage = true });
        const drawn = &driver.window.core.scene;
        drawn.damage.clear();
        hidden_width = 20;
        driver.window.invalidate();
        try driver.settle();
        try testing.expect(drawn.damage.holds(.of(.{ .x = 10, .y = 0, .w = 10, .h = 20 }, drawn.scale, drawn.pixelSize())));
        // A frame that changes nothing damages nothing.
        drawn.damage.clear();
        driver.window.invalidate();
        try driver.settle();
        try testing.expect(drawn.damage.isEmpty());
    }
}

/// A blurred box that fills its window and reaches 20 past each edge.
const Bleed = struct {
    pub const Props = struct { inner: ?*const style.Box = null };

    pub fn render(_: *Bleed, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(root);
        const box = ui.open(.{ .position = .absolute, .inset = &.all(-20), .background = blue, .filter = &.{.{ .blur = 4 }} });
        defer ui.close(box);
        if (props.inner) |inner| ui.close(ui.open(inner.*));
    }
};

test "a blur reads what the window's edge cuts, and so do the groups inside it" {
    const faded: style.Box = .{ .width = .fill, .height = .fill, .background = green, .clip_path = &.{ .shape = .{ .inset = .{} } } };
    for ([_]?*const style.Box{ null, &faded }) |inner| {
        var window: Window = try .init(testing.allocator, testing.io, Bleed, .{ .inner = inner }, .{ .size = .{ .w = 30, .h = 30 } });
        defer window.deinit();
        window.core.scene.background = white;
        try window.frame();
        const filled = if (inner == null) blue else green;
        for ([_]usize{ 0, 15, 29 }) |at| {
            try testing.expectEqual(filled, colorAt(&window, at, 0));
            try testing.expectEqual(filled, colorAt(&window, 29, at));
        }
    }
}

/// A box of two colors with a hole, which `filter` spreads, whose left and top
/// edges are at `at`.
const Spread = struct {
    pub const Props = struct { filter: []const style.Filter, at: f32 };

    const size = 300;

    pub fn render(_: *Spread, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(root);
        const box = ui.open(.{ .position = .absolute, .inset = &.{ .left = .{ .fixed = props.at }, .top = .{ .fixed = props.at } }, .width = .{ .fixed = size }, .height = .{ .fixed = size }, .filter = props.filter });
        defer ui.close(box);
        for ([_]geometry.Rect{ .{ .w = 150, .h = 170 }, .{ .x = 150, .y = 20, .w = 130, .h = 280 }, .{ .y = 210, .w = 90, .h = 90 } }, [_]Color{ blue, .rgb(0x000000), white }) |rect, color| {
            ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .left = .{ .fixed = rect.x }, .top = .{ .fixed = rect.y } }, .width = .{ .fixed = rect.w }, .height = .{ .fixed = rect.h }, .background = color }));
        }
    }
};

test "a wide blur and the blur of a shadow draw at the window's edge what they draw of the element inside" {
    for ([_]f32{ 6, 8, 15.99, 16, 17, 39.99, 40, 42 }) |deviation| {
        for ([_]style.Filter{ .{ .blur = deviation }, .{ .drop_shadow = .{ .offset = .{ .x = 9, .y = -7 }, .blur = deviation, .color = green } } }) |filter| {
            errdefer std.debug.print("{any}\n", .{filter});
            const half = Spread.size / 2;
            var cut: Window = try .init(testing.allocator, testing.io, Spread, .{ .filter = &.{filter}, .at = -half }, .{ .size = .{ .w = half, .h = half } });
            defer cut.deinit();
            var inside: Window = try .init(testing.allocator, testing.io, Spread, .{ .filter = &.{filter}, .at = 2 * half }, .{ .size = .{ .w = 6 * half, .h = 6 * half } });
            defer inside.deinit();
            for ([_]*Window{ &cut, &inside }) |window| {
                window.core.scene.background = white;
                try window.frame();
            }
            var most: u8 = 0;
            for (0..half) |y| for (0..half) |x| {
                const a = colorAt(&cut, x, y);
                const b = colorAt(&inside, x + 3 * half, y + 3 * half);
                inline for (.{ "r", "g", "b" }) |channel| most = @max(most, @max(@field(a, channel), @field(b, channel)) - @min(@field(a, channel), @field(b, channel)));
            };
            errdefer std.debug.print("{d} of 255\n", .{most});
            try testing.expect(most <= 1);
        }
    }
}

test "an extent holds the pixels a rectangle reaches into, in the window or past it" {
    const reached: filter_reach.Extent = .of(.{ .x = -10.5, .y = 3, .w = 20, .h = 1.25 }, 2);
    try testing.expectEqual(filter_reach.Extent{ .x = -21, .y = 6, .w = 40, .h = 3 }, reached);
    try testing.expectEqual(filter_reach.Extent{ .y = 6, .w = 8, .h = 3 }, reached.intersect(.ofWindow(.{ 8, 20 })));
    try testing.expect(reached.intersect(.{ .x = 19, .w = 5, .h = 20 }).isEmpty());
    try testing.expectEqual(filter_reach.Extent{ .x = -21, .y = 0, .w = 45, .h = 20 }, reached.join(.{ .x = 19, .w = 5, .h = 20 }));
    try testing.expect(filter_reach.Extent.of(.{ .w = std.math.nan(f32), .h = 4 }, 1).isEmpty());
}
