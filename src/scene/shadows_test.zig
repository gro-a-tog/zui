//! Tests of the records an element's shadows paint, as css-backgrounds-3
//! §shadow-layers orders them: outer shadows under the background, inset
//! shadows over it and under the border, and the first shadow of the list on
//! top of the others of its kind.

const std = @import("std");
const testing = std.testing;
const animation = @import("../animation.zig");
const classesOf = @import("../css/cascade/examples.zig").classes;
const expectSamePicture = @import("../css/cascade/motion_examples.zig").expectSamePicture;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const Software = @import("../software/Renderer.zig");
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

/// A box in a page, which shows `box`.
const Boxed = struct {
    pub const Props = struct { box: style.Box };

    pub fn render(_: *Boxed, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(15), .background = white });
        defer ui.close(page);
        ui.close(ui.open(props.box.with(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 }, .radius = .all(6) })));
    }
};

test "a look whose background hides what the one at rest shows, or shows what it hides, cuts every outer shadow for it" {
    const clear: Color = .rgba(0x00800040);
    const shadows = [_]style.Shadow{
        .{ .offset = .{ .x = 4, .y = 5 }, .color = blue },
        .{ .offset = .{ .x = -3 }, .blur = 3, .spread = 2, .color = red },
        .{ .offset = .{ .y = -4 }, .spread = -1, .color = green },
        .{ .blur = 2, .color = red, .inset = true },
    };
    const cases = [_]struct { rest: style.Box, look: style.Look }{
        .{ .rest = .{ .background = gray }, .look = .{ .background = clear } },
        .{ .rest = .{ .background = clear }, .look = .{ .background = gray } },
        .{ .rest = .{ .background = clear, .opacity = 0.5 }, .look = .{ .background = gray } },
        .{ .rest = .{ .gradient = .{ .from = red, .to = blue } }, .look = .{ .gradient = .{ .from = red, .to = clear } } },
        .{ .rest = .{ .background = gray, .border = .{ .widths = .all(3), .color = dark, .styles = .all(.dashed) } }, .look = .{ .background = clear, .border_color = green } },
    };
    for (cases, 0..) |case, i| for ([_]style.Shadow{ shadows[0], shadows[3] }, [_][]const style.Shadow{ shadows[1..4], shadows[0..3] }) |first, later| {
        errdefer std.debug.print("case {d}, the first inset {}\n", .{ i, first.inset });
        var rest = case.rest;
        rest.shadow = first;
        rest.more_shadows = &.{ .list = later };
        var looked = rest;
        looked.hover = case.look;
        var declared = rest;
        declared.background = case.look.background orelse rest.background;
        declared.border.color = case.look.border_color orelse rest.border.color;
        declared.gradient = case.look.gradient orelse rest.gradient;
        // Each shows its look from the start or takes it from the pointer.
        var pictures: [3][]const u8 = undefined;
        defer for (pictures) |picture| testing.allocator.free(picture);
        for (&pictures, [_]style.Box{ declared, rest, looked }, 0..) |*picture, box, which| {
            var window: TestWindow = try .init(testing.allocator, testing.io, Boxed, .{ .box = box }, .{ .has_damage = true, .size = .{ .w = 70, .h = 60 } });
            defer window.deinit();
            var partial: Software = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
            defer partial.deinit();
            var whole: Software = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
            defer whole.deinit();
            try expectSamePicture(&window, &partial, &whole);
            picture.* = try testing.allocator.dupe(u8, whole.pixels());
            if (which != 2) continue;
            try testing.expectEqualSlices(u8, pictures[1], picture.*);
            for ([_]geometry.Point{ .{ .x = 30, .y = 30 }, .{ .x = 1, .y = 1 }, .{ .x = 30, .y = 30 } }, [_]usize{ 0, 1, 0 }) |at, shown| {
                try window.dispatch(.{ .pointer_move = at });
                try expectSamePicture(&window, &partial, &whole);
                try testing.expectEqualSlices(u8, pictures[shown], whole.pixels());
                try testing.expectEqual(0, window.core.stats.segments_painted);
                try animation.repaint(&window.core, 0);
                try expectSamePicture(&window, &partial, &whole);
                try testing.expectEqualSlices(u8, pictures[shown], whole.pixels());
            }
        }
    };
}

/// Three boxes inside one another, of the classes `a`, `b` and `c`, the last with a
/// text and one of class `d` after it. A sheet tells what they are, and `is_on` gives
/// the outer one the class `on`. With `are_lines`, `b` is a paragraph.
const Nested = struct {
    pub const Props = struct { is_on: bool, are_lines: bool };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        const a = ui.open(.{ .classes = if (props.is_on) classesOf(&.{ "a", "on" }) else classesOf(&.{"a"}) });
        defer ui.close(a);
        const b = if (props.are_lines) ui.openParagraph(.{ .classes = classesOf(&.{"b"}) }, .{}) else ui.open(.{ .classes = classesOf(&.{"b"}) });
        defer if (props.are_lines) ui.closeParagraph(b) else ui.close(b);
        inline for (.{ "c", "d" }) |class| {
            const inside = ui.open(.{ .classes = classesOf(&.{class}) });
            defer ui.close(inside);
            ui.write("ab cd", .{});
        }
    }
};

/// A sheet for `Nested` in which lines, columns or a table part the box of `class`,
/// which also has `box`.
const Parted = struct {
    class: []const u8,
    box: []const u8 = "",
    sheet: []const u8,
    are_lines: bool = false,

    const lines = ".b { width: 26px }";
    const columns = ".b { columns: 2; column-gap: 10px; height: 25px }";
    const table = ".a { display: table } .b { display: table-row } .c, .d { display: table-cell; border: 2px solid #202020; padding: 3px }";
    const collapsed = table ++ " .a { border-collapse: collapse }";
    const broken = ".a { columns: 2; column-gap: 10px; height: 35px } .b { display: table; border-collapse: collapse } .c, .d { display: table-cell; height: 40px; border: 2px solid #202020; padding: 3px }";

    const all = [_]Parted{
        .{ .class = "c", .sheet = lines, .are_lines = true },
        .{ .class = "c", .sheet = lines, .are_lines = true, .box = "box-decoration-break: clone; padding: 2px" },
        .{ .class = "c", .sheet = columns, .box = "height: 40px" },
        .{ .class = "c", .sheet = columns, .box = "height: 40px; box-decoration-break: clone" },
        .{ .class = "a", .sheet = table },
        .{ .class = "b", .sheet = table },
        .{ .class = "a", .sheet = collapsed },
        .{ .class = "b", .sheet = collapsed },
        .{ .class = "c", .sheet = collapsed },
        .{ .class = "b", .sheet = broken },
        .{ .class = "b", .sheet = broken, .box = "box-decoration-break: clone" },
        .{ .class = "c", .sheet = broken },
    };
};

test "a look shows in each part of a box that lines, columns or a table part as it does at rest" {
    const changes = [_][2][]const u8{
        .{ "background-color: #808080; box-shadow: 4px 5px #0000ff", "background-color: #00800040" },
        .{ "background-color: #808080; box-shadow: 4px 5px #0000ff, 6px -3px 2px #ff0000", "background-color: #00800040" },
        .{ "background-color: #00800040; box-shadow: 4px 5px #0000ff, 6px -3px 2px #ff0000", "background-color: #808080" },
        .{ "background-color: #808080; box-shadow: inset 4px 5px #0000ff, 6px -3px 2px #ff0000", "background-color: #00800040" },
        .{ "background-color: #808080; opacity: 0.5; border-radius: 5px; box-shadow: 4px 5px #0000ff", "background-color: #00800040; box-shadow: 4px 5px #00ff00" },
        .{ "background-color: #808080; border: 3px dashed #202020; box-shadow: 4px 5px #0000ff, 6px -3px 2px #ff0000", "background-color: #00800040; border-color: #00ff00" },
    };
    for (Parted.all, 0..) |parted, i| for (changes) |change| {
        errdefer std.debug.print("box {d} of {s} | {s} | {s}\n", .{ i, parted.class, change[0], change[1] });
        var buffer: [1024]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.a {{ width: 60px; height: 50px; margin: 10px; font-size: 10px; color: #000000; background-color: #ffffff }}
            \\{s}
            \\.{s} {{ {s}; {s} }}
            \\.on.{s}, .on .{s}, .{s}:hover {{ {s} }}
        , .{ parted.sheet, parted.class, parted.box, change[0], parted.class, parted.class, parted.class, change[1] });
        // Each shows its look from the start or takes it from the pointer.
        var pictures: [2][]const u8 = undefined;
        for (&pictures, [_]bool{ true, false }) |*picture, is_on| {
            var window: TestWindow = try .init(testing.allocator, testing.io, Nested, .{ .is_on = is_on, .are_lines = parted.are_lines }, .{ .sheet = sheet, .has_damage = true, .size = .{ .w = 90, .h = 70 } });
            defer window.deinit();
            var partial: Software = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
            defer partial.deinit();
            var whole: Software = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
            defer whole.deinit();
            try expectSamePicture(&window, &partial, &whole);
            picture.* = try testing.allocator.dupe(u8, whole.pixels());
            if (is_on) continue;
            defer for (pictures) |drawn| testing.allocator.free(drawn);
            try testing.expect(!std.mem.eql(u8, pictures[0], pictures[1]));
            for ([_]geometry.Point{ .{ .x = 14, .y = 16 }, .{ .x = 89, .y = 69 }, .{ .x = 14, .y = 16 } }, [_]usize{ 0, 1, 0 }) |at, shown| {
                try window.dispatch(.{ .pointer_move = at });
                try expectSamePicture(&window, &partial, &whole);
                try testing.expectEqualSlices(u8, pictures[shown], whole.pixels());
                const is_painted = std.mem.find(u8, parted.sheet, "table") != null and std.mem.find(u8, change[1], "border-color") != null;
                try testing.expectEqual(@intFromBool(is_painted), window.core.stats.segments_painted);
            }
        }
    };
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
