//! Tests that a view knows where it draws the planes inside its planes.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scenes = @import("../scene.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

/// Takes a box 15 right and 15 down.
const moved: space.Mat4 = .translation(.{ .x = 15, .y = 15, .z = 0 });

/// A box that `transform` moves, about its corner, and a blue one inside it
/// that `moved` moves, both 20 by 20.
const Nested = struct {
    pub const Props = struct { transform: space.Mat4 = moved, is_clip: bool = false };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        const box: style.Box = .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .transform_origin = .{ .x = 0, .y = 0 } };
        const outer = ui.open(box.with(.{ .transform = props.transform, .clip = props.is_clip }));
        defer ui.close(outer);
        ui.close(ui.open(box.with(.{ .transform = moved, .background = .rgb(0x0000ff) })));
    }
};

/// A `Nested` in a view of its own.
const Page = struct {
    pub const Props = struct { nested: *const Nested.Props };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        _ = ui.mount(Nested, props.nested.*, .{});
    }
};

fn open(nested: *const Nested.Props) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, .{ .nested = nested }, .{ .size = .{ .w = 100, .h = 80 } });
    errdefer window.deinit();
    try window.frame();
    return window;
}

test "a plane that a clip around it no longer cuts is drawn whole" {
    var nested: Nested.Props = .{ .is_clip = true };
    var window = try open(&nested);
    defer window.deinit();
    nested.is_clip = false;
    window.invalidate();
    try window.frame();
    var renewed = try open(&nested);
    defer renewed.deinit();
    try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
}

test "the bounds of a view hold a plane where the planes around it draw it" {
    // Half a turn brings the inner box from the right of the corner to its
    // left.
    const turned: space.Mat4 = space.Mat4.translation(.{ .x = 60, .y = 60, .z = 0 }).times(.rotationZ(std.math.pi));
    const cases = [_]struct { transform: space.Mat4, at: geometry.Rect }{
        .{ .transform = moved, .at = .{ .x = 30, .y = 30, .w = 20, .h = 20 } },
        .{ .transform = turned, .at = .{ .x = 25, .y = 25, .w = 20, .h = 20 } },
    };
    for (cases) |case| {
        var window = try open(&.{ .transform = case.transform });
        defer window.deinit();
        const bounds = window.core.scene.segments.items[1].bounds;
        try testing.expectEqual(bounds, scenes.hull(bounds, case.at));
    }
}
