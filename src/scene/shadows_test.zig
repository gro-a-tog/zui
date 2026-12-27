//! Tests of the records an element's shadows paint, as css-backgrounds-3
//! §shadow-layers orders them: outer shadows under the background, inset
//! shadows over it and under the border, and the first shadow of the list on
//! top of the others of its kind.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const style = @import("../style.zig");
const Color = geometry.Color;
const Record = scene.Record;

const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);
const blue: Color = .rgb(0x0000ff);
const gray: Color = .rgb(0x808080);
const dark: Color = .rgb(0x202020);
const white: Color = .rgb(0xffffff);

/// A box with a border and three shadows: an outer one first, then an
/// inset one and an outer one after it. It turns its first shadow white
/// while the pointer is over it.
const Shadowed = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Shadowed, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.close(ui.open(.{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 30 },
            .background = gray,
            .border = .{ .widths = .all(2), .color = dark },
            .radius = .all(6),
            .shadow = .{ .offset = .{ .y = 2 }, .blur = 4, .color = red },
            .more_shadows = &.{ .list = &.{
                .{ .offset = .{ .x = 1, .y = -1 }, .blur = 3, .spread = 1, .color = green, .inset = true },
                .{ .offset = .{ .x = 3 }, .color = blue },
            } },
            .hover = .{ .background = dark, .shadow_color = white },
        }));
    }
};

test "outer shadows paint under the background and inset ones over it, each list from the last to the first" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Shadowed, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    const box: geometry.Rect = .{ .x = 10, .y = 10, .w = 40, .h = 30 };

    var later_outer: Record = .shadow(.{ .rect = .{ .x = 13, .y = 10, .w = 40, .h = 30 }, .corner_radii = .all(6), .color = blue });
    later_outer.padding = Record.later_flag;
    var later_inset: Record = .insetShadow(.{ .rect = box, .corner_radii = .all(6), .border_widths = .all(2), .offset = .{ .x = 1, .y = -1 }, .blur = 3, .spread = 1, .color = green });
    later_inset.padding |= Record.later_flag;
    try testing.expectEqualSlices(Record, &.{
        later_outer,
        .shadow(.{ .rect = .{ .x = 10, .y = 12, .w = 40, .h = 30 }, .corner_radii = .all(6), .blur = 4, .color = red }),
        // The background, with its border left to a quad of its own over
        // the inset shadow.
        .quad(.{ .rect = box, .background = gray, .border_widths = .all(2), .corner_radii = .all(6) }),
        later_inset,
        .quad(.{ .rect = box, .border_color = dark, .border_widths = .all(2), .corner_radii = .all(6) }),
    }, records);
    try testing.expect(records[3].isInset());
    const inset = records[3].insetOf();
    try testing.expectEqual(geometry.Point{ .x = 1, .y = -1 }, inset.offset);
    try testing.expectEqual(1, inset.spread);
    try testing.expectEqual(3, inset.blur);
}

test "a look recolors the first shadow and the background and leaves the later shadows as they are" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Shadowed, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const rest = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(rest);

    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try window.frame();
    try testing.expectEqual(1, runs);
    const hovered = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(hovered);
    try testing.expectEqual(rest.len, hovered.len);
    try testing.expectEqual(rest[0], hovered[0]);
    try testing.expectEqual(white, hovered[1].color);
    try testing.expectEqual(rest[1].rect, hovered[1].rect);
    try testing.expectEqual(dark, hovered[2].color);
    try testing.expectEqualSlices(Record, rest[3..], hovered[3..]);
}

/// A box of an opaque color under a background layer, with an outer shadow
/// and a look.
const Layered = struct {
    pub const Props = struct {};

    const layers = [_]style.Background{.{ .image = .{ .linear = .{ .stops = &.{ .{ .color = .rgba(0xffffff40) }, .{ .color = .rgba(0xffffff00) } } } } }};

    pub fn render(_: *Layered, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.close(ui.open(.{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 30 },
            .background = gray,
            .backgrounds = &layers,
            .border = .{ .widths = .all(1), .color = dark },
            .radius = .all(6),
            .shadow = .{ .offset = .{ .y = 2 }, .blur = 4, .color = red },
            .hover = .{ .background = dark },
        }));
    }
};

test "a look leaves the shadow of a box with background layers cut by the box" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Layered, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const rest = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(rest);
    try testing.expectEqual(geometry.Rect{ .x = 10, .y = 10, .w = 40, .h = 30 }, rest[0].casterOf().?.rect);
    for ([_]geometry.Point{ .{ .x = 20, .y = 20 }, .{ .x = 90, .y = 50 } }, [_]Color{ dark, gray }) |pointer, color| {
        try window.dispatch(.{ .pointer_move = pointer });
        try window.frame();
        const shown = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(shown);
        try testing.expectEqual(rest[0], shown[0]);
        try testing.expectEqual(color, shown[1].color);
    }
}

/// How far the layer of `Lifted` stands inside the page.
const layer_inset: style.Inset = .all(10);

/// A box with two outer shadows and a look, inside a box placed
/// absolutely in a relative page, so that paint reaches it on the path that
/// paints each element of a stacking context on its own (`paintOwn`).
const Lifted = struct {
    pub const Props = struct {};

    pub fn render(_: *Lifted, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(page);
        const layer = ui.open(.{ .position = .absolute, .inset = &layer_inset });
        defer ui.close(layer);
        ui.close(ui.open(.{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 30 },
            .background = gray,
            .shadow = .{ .offset = .{ .y = 2 }, .blur = 4, .color = red },
            .more_shadows = &.{ .list = &.{.{ .offset = .{ .x = 3 }, .color = blue }} },
            .hover = .{ .background = dark, .shadow_color = white },
        }));
    }
};

test "a look on a positioned element with later shadows recolors its own records" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Lifted, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const rest = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(rest);
    try testing.expectEqual(3, rest.len);
    try testing.expectEqual(blue, rest[0].color);
    try testing.expectEqual(red, rest[1].color);

    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try window.frame();
    const hovered = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(hovered);
    try testing.expectEqual(rest[0], hovered[0]);
    try testing.expectEqual(white, hovered[1].color);
    try testing.expectEqual(rest[1].rect, hovered[1].rect);
    try testing.expectEqual(dark, hovered[2].color);
}

/// A box whose one shadow is an inset one, which turns white while the
/// pointer is over it.
const Sunken = struct {
    pub const Props = struct {};

    pub fn render(_: *Sunken, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.close(ui.open(.{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 30 },
            .background = gray,
            .shadow = .{ .offset = .{ .y = 1 }, .blur = 2, .color = dark, .inset = true },
            .hover = .{ .shadow_color = white },
        }));
    }
};

test "an inset shadow alone paints over its background, and a look recolors it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Sunken, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const rest = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(rest);
    const box: geometry.Rect = .{ .x = 10, .y = 10, .w = 40, .h = 30 };
    try testing.expectEqualSlices(Record, &.{
        .quad(.{ .rect = box, .background = gray }),
        .insetShadow(.{ .rect = box, .offset = .{ .y = 1 }, .blur = 2, .color = dark }),
    }, rest);
    try testing.expectEqual(box, scene.drawnRect(rest[1]));

    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try window.frame();
    const hovered = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(hovered);
    try testing.expectEqual(rest[0], hovered[0]);
    try testing.expectEqual(white, hovered[1].color);
    try testing.expectEqual(rest[1].border_color, hovered[1].border_color);
    try testing.expectEqual(rest[1].page, hovered[1].page);
}

test "fading an inset shadow keeps its offset and spread" {
    const record: Record = .insetShadow(.{ .rect = .{ .w = 10, .h = 10 }, .offset = .{ .x = -2.5, .y = 3 }, .spread = -1.5, .blur = 2, .color = .rgba(0x000000ff) });
    const faded = record.faded(0.5);
    try testing.expectEqual(@as(u8, 128), faded.color.a);
    try testing.expectEqual(record.insetOf().offset, faded.insetOf().offset);
    try testing.expectEqual(record.insetOf().spread, faded.insetOf().spread);
}

test "a warm frame with several shadows allocates nothing" {
    var runs: u32 = 0;
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Shadowed, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    for (0..2) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
