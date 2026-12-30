//! Tests of a clip whose element rounds its corners, as css-backgrounds-3
//! §corner-clipping asks: what the element holds shows only inside the curve
//! of its padding edge, a clip inside another keeps both curves, and a scroll
//! moves what the container holds and not its curve.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");
const Color = geometry.Color;
const Point = geometry.Point;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);

/// A box 40 square at the window's top-left corner that clips, rounded by
/// `radius` with a red border `border` wide, which a blue child fills,
/// filtered by `filter`.
const Rounded = struct {
    pub const Props = struct {
        radius: geometry.Corners = .all(20),
        border: f32 = 0,
        filter: []const style.Filter = &.{},
    };

    pub fn render(_: *Rounded, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 40 },
            .clip = true,
            .radius = props.radius,
            .border = .{ .widths = .all(props.border), .color = red },
        });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = blue, .filter = props.filter }));
    }
};

fn expectPixel(window: *Window, x: usize, y: usize, expected: Color) !void {
    const renderer = &window.renderer;
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    const actual: [4]u8 = bytes.*;
    const wanted: [4]u8 = .{ expected.r, expected.g, expected.b, expected.a };
    for (wanted, actual) |want, got| {
        if (@max(want, got) - @min(want, got) > 2) {
            std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, wanted, actual });
            return error.TestExpectedEqual;
        }
    }
}

/// How much blue the pixel at `x`, `y` holds over white, from 0 to 255:
/// what blue took from its red.
fn blueShare(window: *Window, x: usize, y: usize) u8 {
    const renderer = &window.renderer;
    return 255 - renderer.pixels()[(y * renderer.size[0] + x) * 4];
}

test "a rounded box that clips shows its child inside its curve and nothing outside it" {
    var window: Window = try .init(testing.allocator, testing.io, Rounded, .{}, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try expectPixel(&window, 20, 20, blue);
    try expectPixel(&window, 0, 20, blue);
    try expectPixel(&window, 39, 20, blue);
    try expectPixel(&window, 20, 39, blue);
    // A corner pixel is six pixels outside the circle, and shows the page.
    try expectPixel(&window, 1, 1, white);
    try expectPixel(&window, 38, 1, white);
    try expectPixel(&window, 38, 38, white);
    try expectPixel(&window, 1, 38, white);
    // The circle crosses the pixel at 6, 5, whose center is 0.19 inside
    // it, and the pixel is shared, as the edge of a rounded background
    // shares it.
    const share = blueShare(&window, 6, 5);
    try testing.expect(share > 0 and share < 255);
}

/// A box 80 high with corners of 20 that clips, in two columns 40 wide and 50
/// high, which a blue child fills.
const Broken = struct {
    pub const Props = struct {};

    pub fn render(_: *Broken, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 80 }, .height = .{ .fixed = 50 }, .lengths = &.{ .columns = .{ .column_count = 2, .column_fill = .auto, .gap = .{ .px = 0 } } } });
        defer ui.close(page);
        const box = ui.open(.{ .classes = comptime &.{.fromName("cut")}, .display = .block, .height = .{ .fixed = 80 }, .radius = .all(20) });
        defer ui.close(box);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 80 }, .background = blue }));
    }
};

test "a rounded clip that columns break cuts each part by the corners that the part has (css-break-3 §5.4)" {
    var window: Window = try .init(testing.allocator, testing.io, Broken, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = ".cut { overflow: clip }" });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    const tape = &window.core.views.items(.tape)[0];
    const clip = &tape.clips.items[0];
    // The top corners are in the first column and the bottom ones in the
    // second, 30 high.
    for ([_][2]usize{ .{ 1, 1 }, .{ 38, 1 }, .{ 41, 28 }, .{ 78, 28 } }) |at| {
        try expectPixel(&window, at[0], at[1], white);
        try testing.expect(!clip.isInCurve(tape, .{ .x = @floatFromInt(at[0]), .y = @floatFromInt(at[1]) }));
    }
    for ([_][2]usize{ .{ 20, 1 }, .{ 1, 48 }, .{ 38, 48 }, .{ 41, 1 }, .{ 78, 1 }, .{ 60, 28 } }) |at| {
        try expectPixel(&window, at[0], at[1], blue);
        try testing.expect(clip.isInCurve(tape, .{ .x = @floatFromInt(at[0]), .y = @floatFromInt(at[1]) }));
    }
}

test "a rounded clip cuts what it holds when its view paints again" {
    var window: Window = try .init(testing.allocator, testing.io, Rounded, .{}, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    const share = blueShare(&window, 6, 5);
    // The paint marked the tape before its walk, so it and the paint that
    // a resize brings take the walk that cuts by curves.
    try testing.expect(window.core.views.items(.tape)[0].hasRoundClip());
    try window.resize(.{ .w = 70, .h = 70 }, 1);
    try window.frame();
    try expectPixel(&window, 20, 20, blue);
    try expectPixel(&window, 1, 1, white);
    try expectPixel(&window, 38, 38, white);
    try testing.expectEqual(share, blueShare(&window, 6, 5));
}

test "a group inside a rounded clip is cut by its curve once" {
    var plain: Window = try .init(testing.allocator, testing.io, Rounded, .{}, .{ .size = .{ .w = 60, .h = 60 } });
    defer plain.deinit();
    plain.core.scene.background = white;
    try plain.frame();
    // A filter that changes no color draws the child into a texture of
    // its own, which the curve cuts as it is composited, and so its
    // records are not cut by the curve again.
    const identity = [_]style.Filter{.{ .brightness = 1 }};
    var grouped: Window = try .init(testing.allocator, testing.io, Rounded, .{ .filter = &identity }, .{ .size = .{ .w = 60, .h = 60 } });
    defer grouped.deinit();
    grouped.core.scene.background = white;
    try grouped.frame();
    const share = blueShare(&plain, 6, 5);
    try testing.expect(share > 0 and share < 255);
    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(share)), @as(f32, @floatFromInt(blueShare(&grouped, 6, 5))), 2);
}

test "a rounded clip cuts by its padding edge, inside the border" {
    var window: Window = try .init(testing.allocator, testing.io, Rounded, .{ .border = 4 }, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    // At 6.5 from each side the center is 19.1 from the circles' center:
    // inside the border's edge, a circle of 20, and outside the padding
    // edge, one of 16, so the border shows and the child does not.
    try expectPixel(&window, 6, 6, red);
    try expectPixel(&window, 20, 20, blue);
    try expectPixel(&window, 1, 1, white);
}

test "a clip with square corners draws its child to its corners" {
    var window: Window = try .init(testing.allocator, testing.io, Rounded, .{ .radius = .{} }, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try expectPixel(&window, 0, 0, blue);
    try expectPixel(&window, 39, 39, blue);
    // No curve came to `compose`, which took the path of a scene with
    // none.
    try testing.expect(!window.core.scene.extras.curves);
    try testing.expectEqual(0, window.core.scene.curves.items.len);
}

test "a border wider than the radius leaves a square padding edge, which no curve cuts" {
    var window: Window = try .init(testing.allocator, testing.io, Rounded, .{ .radius = .all(4), .border = 6 }, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    try window.frame();
    try testing.expect(!window.core.scene.extras.curves);
}

/// A round box 40 square that clips and that nothing positions, around a view
/// whose blue picture is `absolute`, with each edge `past` pixels outside of its
/// containing block's.
const Avatar = struct {
    pub const Props = struct { past: f32 };

    pub fn render(_: *Avatar, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true, .radius = .all(20) });
        defer ui.close(box);
        _ = ui.mount(Picture, .{ .past = props.past }, .{ .width = .fill, .height = .fill });
    }

    const Picture = struct {
        pub const Props = struct { past: f32 };

        pub fn render(_: *Picture, ui: *Ui, props: Picture.Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(root);
            ui.close(ui.open(.{ .position = .absolute, .inset = &.all(-props.past), .background = blue }));
        }
    };
};

// A browser looks past the view for the containing block, and leaves out the clip
// of a box inside that one. A view is laid out without knowing what is around its
// slot, so the slot is the containing block, which is inside of the clip.
test "an absolute box of a view with nothing positioned around it fills the slot, and a clip around the slot cuts it" {
    for ([_]f32{ 0, 15 }) |past| {
        var window: Window = try .init(testing.allocator, testing.io, Avatar, .{ .past = past }, .{ .size = .{ .w = 60, .h = 60 } });
        defer window.deinit();
        window.core.scene.background = white;
        try window.frame();
        try expectPixel(&window, 20, 20, blue);
        try expectPixel(&window, 1, 20, blue);
        try expectPixel(&window, 38, 20, blue);
        for ([_][2]usize{ .{ 2, 2 }, .{ 37, 2 }, .{ 2, 37 }, .{ 37, 37 }, .{ 45, 20 }, .{ 20, 45 } }) |at| try expectPixel(&window, at[0], at[1], white);
    }
}

test "compose hands a renderer the curve of a rounded clip in window coordinates" {
    var window: Window = try .init(testing.allocator, testing.io, Rounded, .{ .border = 4 }, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    try testing.expect(drawn.extras.curves);
    try testing.expectEqual(1, drawn.curves.items.len);
    const curve = drawn.curves.items[0];
    try testing.expectEqual(geometry.Rect{ .w = 40, .h = 40 }, curve.rect);
    try testing.expectEqual(scene.Curve.none, curve.parent);
    try testing.expectEqual(@as(u16, 20 * scene.Record.fixed_steps), curve.radii[0]);
    try testing.expectEqual(@as(u16, 4 * scene.Record.fixed_steps), curve.widths[0]);
    var cut: usize = 0;
    for (drawn.items.items) |item| {
        const records = drawn.segments.items[item.segment].records.items[item.first..][0..item.len];
        for (records) |record| try testing.expect(!record.isCurve());
        if (drawn.curveOf(item.placement) == 0) cut += 1;
    }
    try testing.expect(cut > 0);
}

/// A box rounded at its bottom-right corner that clips, around one rounded
/// at its top-left corner that clips, around a blue child, all 40 square.
const Nested = struct {
    pub const Props = struct {};

    pub fn render(_: *Nested, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const outer = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .clip = true, .radius = .{ .bottom_right = 20 } });
        defer ui.close(outer);
        const inner = ui.open(.{ .width = .fill, .height = .fill, .clip = true, .radius = .{ .top_left = 20 } });
        defer ui.close(inner);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = blue }));
    }
};

test "a rounded clip inside another keeps both curves" {
    var window: Window = try .init(testing.allocator, testing.io, Nested, .{}, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try expectPixel(&window, 20, 20, blue);
    try expectPixel(&window, 1, 1, white);
    try expectPixel(&window, 38, 38, white);
    try expectPixel(&window, 39, 0, blue);
    try expectPixel(&window, 0, 39, blue);
    const drawn = &window.core.scene;
    try testing.expectEqual(2, drawn.curves.items.len);
    try testing.expectEqual(0, drawn.curves.items[1].parent);
}

/// A rounded scroll container 40 square with no bars, which holds rows 20
/// high, blue and red by turns, and scrolls them by `jump` as it renders.
const Scrolled = struct {
    pub const Props = struct { jump: f32 = 0 };

    pub fn render(_: *Scrolled, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.scroll(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .radius = .all(20) });
        ui.styleScrollbar(.{ .width = .none });
        ui.scrollTo(list, .{ .y = props.jump });
        for (0..10) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .background = if (i % 2 == 0) blue else red }));
        ui.close(list);
    }
};

test "a scroll moves what a rounded container holds and not its curve" {
    var window: Window = try .init(testing.allocator, testing.io, Scrolled, .{ .jump = 30 }, .{ .size = .{ .w = 60, .h = 60 } });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    try window.frame();
    // Scrolled by 30, the window's row 5 shows the content's row 35, which
    // is in the second row, red, and its row 20 the content's 50, blue.
    try expectPixel(&window, 20, 5, red);
    try expectPixel(&window, 20, 20, blue);
    try expectPixel(&window, 1, 1, white);
    try expectPixel(&window, 38, 38, white);
    try testing.expectEqual(geometry.Rect{ .w = 40, .h = 40 }, window.core.scene.curves.items[0].rect);
}

/// A scroll container 60 square at the window's top-left corner, rounded
/// by 12, which holds ten rows 20 high.
const RoundedRows = struct {
    pub const Props = struct {};

    pub fn render(_: *RoundedRows, ui: *Ui, _: Props) !void {
        const list = ui.scrollList(.named("list"), .{
            .count = 50,
            .row_height = 20,
            .box = .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .border = .{ .widths = .all(2) }, .radius = .all(8) },
        });
        for (list.first..list.end) |i| {
            const row = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 } });
            ui.print("Row {d}", .{i + 1}, .{ .size = 16 });
            ui.close(row);
        }
        ui.close(list.node);
    }
};

test "a wheel over a rounded scroll container scrolls it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(RoundedRows, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    const list: Harness.Target = .{ .id = .named("list") };
    try driver.scroll(list, .{ .y = 20 });
    try testing.expectEqual(Point{ .y = 20 }, try driver.scrollOffset(list));
}

test "a rounded clip cuts nothing of a rectangle that no corner reaches" {
    // Corners of 20 by 10 and 5 by 5 pixels at the top, square ones below.
    const curve: scene.PaddingCurve = .{ .box = .{ .x = 10, .y = 10, .w = 100, .h = 80 }, .across = .{ 20, 5, 0, 0 }, .down = .{ 10, 5, 0, 0 } };
    const cases = [_]struct { rect: geometry.Rect, is_clear: bool }{
        .{ .rect = .{ .x = 31, .y = 10, .w = 73, .h = 80 }, .is_clear = true },
        .{ .rect = .{ .x = 10, .y = 21, .w = 100, .h = 69 }, .is_clear = true },
        .{ .rect = .{ .x = 29, .y = 10, .w = 20, .h = 20 }, .is_clear = false },
        .{ .rect = .{ .x = 80, .y = 14, .w = 30, .h = 20 }, .is_clear = false },
        .{ .rect = .{ .x = 10, .y = 10, .w = 100, .h = 80 }, .is_clear = false },
        // Within the margin of the first corner.
        .{ .rect = .{ .x = 30.5, .y = 10, .w = 20, .h = 20 }, .is_clear = false },
    };
    for (cases) |case| try testing.expectEqual(case.is_clear, curve.clears(case.rect, 1));
}
