//! Tests of the records that a walk for effect groups stops at.

const std = @import("std");
const testing = std.testing;
const scenes = @import("../scene.zig");
const Stops = @import("Stops.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// Rows of text and planes, inside a pane of glass and after it.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const glass = ui.open(.{ .width = .fill, .background = .rgba(0xffffff40), .backdrop_filter = &.{.{ .blur = 3 }} });
        for (0..2) |row| _ = ui.mount(Row, .{}, .{ .id = .index(row), .width = .fill });
        ui.close(glass);
        _ = ui.mount(Row, .{}, .{ .id = .index(2), .width = .fill });
    }
};

const Row = struct {
    pub const Props = struct {};

    pub fn render(_: *Row, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill });
        defer ui.close(row);
        for (0..3) |_| {
            ui.write("words", .{});
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0xff0000), .transform = .rotationZ(0.3) }));
        }
        // It draws nothing.
        ui.close(ui.open(.{ .transform = .rotationZ(0.3) }));
    }
};

test "a walk stops at every group's mark and at every context that draws inside a group, and at no glyph of a segment with no group" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    defer window.deinit();
    try window.frame();
    const scene = &window.core.scene;
    var depth: usize = 0;
    var marks: usize = 0;
    var contexts: usize = 0;
    var passed: usize = 0;
    for (scene.items.items) |item| {
        const records = scene.segments.items[item.segment].records.items;
        const is_inside = depth != 0;
        var stops: Stops = .init(scene, item, is_inside);
        for (records[item.first..][0..item.len], item.first..) |record, index| {
            const mark = record.groupOf();
            const is_wanted = mark != null or (is_inside and record.contextIndex() != null and record.rect.w > 0);
            if (!stops.is_every) {
                passed += @intFromBool(!is_wanted);
                if (!is_wanted) continue;
            }
            try testing.expectEqual(index, stops.next().?);
            contexts += @intFromBool(is_wanted and mark == null);
            marks += @intFromBool(mark != null);
            if (mark) |found| switch (found.part) {
                .open => depth += 1,
                .mask => {},
                .close => depth -= 1,
            };
        }
        try testing.expectEqual(null, stops.next());
    }
    try testing.expectEqual(2, marks);
    try testing.expectEqual(6, contexts);
    // The letters of each text, the context of each row that draws nothing,
    // and the others of the row outside.
    try testing.expectEqual(3 * (3 * 5 + 1) + 3, passed);
}
