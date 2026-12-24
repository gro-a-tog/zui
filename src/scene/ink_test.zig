//! Tests that a window which keeps damage knows what the glyphs of a text
//! draw past their line boxes, which are lower than the font where
//! `line-height` is and narrower where `letter-spacing` is under zero.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");
const Window = @import("../testing.zig").Window;
const declared = @import("../text/clamp_test.zig");
const Color = geometry.Color;
const Rect = geometry.Rect;

/// What holds the text of a `Low`.
const Holder = enum {
    /// Nothing but its view.
    view,
    paragraph,
    /// A paragraph whose first line a sheet makes larger.
    first_line,
    /// An element that its view hands to the view around it.
    raised,
    /// Its view, beside an element with a plane of its own.
    beside_plane,
};

/// Glyphs 8 wide and 16 high, on a line that is 4 high and 1 wide for each.
const Low = struct {
    pub const Props = struct { holder: Holder, color: Color };

    pub fn render(_: *Low, ui: *Ui, props: Props) !void {
        const box = ui.open(.{});
        defer ui.close(box);
        ui.styleText(.{ .size = 16, .line_height = 4, .spacing = &.{ .letter_spacing = -7 }, .color = props.color });
        switch (props.holder) {
            .view => ui.write("abc", .{}),
            .paragraph, .first_line => {
                const paragraph = ui.openParagraph(.{ .classes = if (props.holder == .first_line) &.{.named("led")} else &.{} }, .{});
                defer ui.closeParagraph(paragraph);
                ui.write("abc", .{});
            },
            .raised => {
                const raised = ui.open(.{ .position = .relative, .z_index = 1 });
                defer ui.close(raised);
                ui.write("abc", .{});
            },
            .beside_plane => {
                ui.write("abc", .{});
                ui.close(ui.open(.{ .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = .rgb(0x0000ff), .transform = .rotationY(0.3) }));
            },
        }
    }
};

/// A box 60 by 40 at 20, 20 that clips a `Low`, which `margin` moves.
const Page = struct {
    pub const Props = struct { holder: Holder, color: *const Color, margin: style.Margin = .{} };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(page);
        const box = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .clip = true });
        defer ui.close(box);
        _ = ui.mount(Low, .{ .holder = props.holder, .color = props.color.* }, .{ .id = .named("low"), .margin = props.margin });
    }
};

fn open(props: Page.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .has_damage = true, .size = .{ .w = 200, .h = 100 }, .sheet = ".led::first-line { font-size: 24px }" });
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// A rectangle that holds the glyphs `window` draws, or null when it draws
/// none.
fn inkOf(window: *const Window) !?Rect {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var ink: ?Rect = null;
    for (records) |record| {
        if (record.kind == .glyph) ink = if (ink) |so_far| scene.hull(so_far, record.rect) else record.rect;
    }
    return ink;
}

test "damage holds the glyphs of a changed text past its line boxes" {
    for (std.enums.values(Holder)) |holder| {
        errdefer std.debug.print("holder {t}\n", .{holder});
        var color: Color = .rgb(0xff0000);
        var window = try open(.{ .holder = holder, .color = &color, .margin = .{ .left = .{ .fixed = 10 }, .top = .{ .fixed = 10 } } });
        defer window.deinit();
        const ink = (try inkOf(&window)).?;
        try testing.expect(ink.w > 3 and ink.h > 4);
        window.core.scene.damage.clear();
        color = .rgb(0x00ff00);
        window.invalidate();
        try window.frame();
        var damaged: scene.PixelRect = .{};
        for (window.core.scene.damage.rects()) |rect| damaged = if (damaged.isEmpty()) rect else damaged.join(rect);
        try testing.expect(damaged.contains(.of(ink, 1, window.core.scene.pixelSize())));
    }
}

test "a view shows the glyphs that reach into a clip its line boxes are outside" {
    const outside: []const style.Margin = &.{ .{ .top = .{ .fixed = -5 } }, .{ .left = .{ .fixed = -5 } } };
    for (std.enums.values(Holder)) |holder| for (outside) |margin| {
        errdefer std.debug.print("holder {t}, margin {any}\n", .{ holder, margin });
        const color: Color = .rgb(0xff0000);
        var window = try open(.{ .holder = holder, .color = &color, .margin = margin });
        defer window.deinit();
        const ink = (try inkOf(&window)) orelse return error.TestExpectedInk;
        try testing.expect(ink.x + ink.w > 20 and ink.y + ink.h > 20);
    };
}

test "a view keeps the ink of its texts when a plane beside them moves" {
    const color: Color = .rgb(0xff0000);
    var window = try open(.{ .holder = .beside_plane, .color = &color });
    defer window.deinit();
    const drawn = &window.core.scene;
    var texts: usize = 0;
    for (drawn.segments.items, 0..) |*segment, index| {
        try scene.sortPlanes(drawn, @intCast(index));
        for (segment.records.items) |record| {
            if (record.kind != .glyph) continue;
            texts += 1;
            try testing.expectEqual(segment.bounds, scene.hull(segment.bounds, record.rect));
        }
    }
    try testing.expectEqual(3, texts);
}

test "the bounds of a view hold each glyph of its texts, however a sheet puts it past them" {
    const items: []const declared.Item = &.{
        .{ .block = "b" },     .{ .text = "(abc def," },
        .{ .paragraph = "c" }, .{ .text = "(abc " },
        .{ .inside = "i" },    .{ .text = "def" },
        .close,                .{ .text = " ghi\u{ad}jkl," },
        .close,                .close,
    };
    inline for (.{
        ".b { line-height: 4px }",
        ".b { letter-spacing: -12px }",
        ".b { text-indent: -20px }",
        ".b { hanging-punctuation: first last }",
        ".b { hanging-punctuation: force-end; text-align: right }",
        ".b { width: 20px; direction: rtl; white-space: nowrap }",
        ".b { width: 60px; hyphens: manual }",
        ".b { width: 40px; line-height: 4px } .c { overflow: hidden; white-space: nowrap; text-overflow: ellipsis }",
        ".b { line-height: 4px; text-emphasis: dot }",
        ".b { line-height: 4px; text-shadow: 9px 9px red }",
        ".i { position: relative; left: 90px; line-height: 4px }",
        ".i { vertical-align: 20px; font-size: 30px; line-height: 4px }",
        ".c::first-letter { float: left; font-size: 40px; line-height: 4px }",
        ".c::first-line { font-size: 30px; line-height: 4px }",
    }) |sheet| {
        errdefer std.debug.print("sheet {s}\n", .{sheet});
        var window: Window = try .init(testing.allocator, testing.io, declared.Page(items), .{}, .{ .has_damage = true, .size = .{ .w = 400, .h = 200 }, .sheet = ".b { font-size: 16px; padding: 20px }" ++ sheet });
        defer window.deinit();
        try window.frame();
        const segment = window.core.scene.segments.items[0];
        var glyphs: usize = 0;
        for (segment.records.items) |record| {
            if (record.kind != .glyph) continue;
            glyphs += 1;
            try testing.expectEqual(segment.bounds, scene.hull(segment.bounds, record.rect));
        }
        try testing.expect(glyphs > 5);
    }
}
