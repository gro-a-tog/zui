//! A renderer that draws nothing and keeps the place of the scene it was
//! handed, so a frame on this backend costs what building the scene costs.
//! The scene lies in the window beside the renderer and moves with it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const Rect = @import("../geometry.zig").Rect;
const Record = @import("../scene.zig").Record;
const Scene = @import("../scene.zig").Scene;
const intersect = @import("../scene.zig").intersect;
const Renderer = @This();

/// How many bytes after the renderer the scene of the last `draw` lies, or 0
/// before the first. No pointer, since a window may move once it has drawn.
scene_offset: isize = 0,
/// The size it was last given, in device pixels.
size: [2]u32,
/// How many scenes it was handed.
draws: u32 = 0,

pub fn init(gpa: Allocator, io: Io, surface: backend.Surface, size: [2]u32) !Renderer {
    _ = gpa;
    _ = io;
    _ = surface;
    return .{ .size = size };
}

pub fn deinit(renderer: *Renderer) void {
    renderer.* = undefined;
}

pub fn resize(renderer: *Renderer, size: [2]u32) !void {
    renderer.size = size;
}

pub fn draw(renderer: *Renderer, scene: *const Scene) !void {
    renderer.scene_offset = @bitCast(@intFromPtr(scene) -% @intFromPtr(renderer));
    renderer.draws += 1;
}

/// The scene of the last `draw`, or null before the first.
fn lastScene(renderer: *const Renderer) ?*const Scene {
    if (renderer.scene_offset == 0) return null;
    return @ptrFromInt(@intFromPtr(renderer) +% @as(usize, @bitCast(renderer.scene_offset)));
}

/// How many records the views of the last scene draw, leaving out the
/// scrollbars that the window draws over them, which `bars` has.
pub fn count(renderer: *const Renderer) usize {
    const scene = renderer.lastScene() orelse return 0;
    var total: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment != scene.bars.segment) total += item.len;
    }
    return total;
}

/// A record as the last scene draws it: its rectangle in window coordinates,
/// the clip of its placement, outside of which nothing of it shows, and how
/// far its placement and the groups around it fade it.
pub const Placed = struct {
    record: Record,
    clip: Rect,
    opacity: f32,

    /// What of the record shows: its rectangle, cut by its clip.
    pub fn shown(drawn: Placed) Rect {
        return intersect(drawn.record.rect, drawn.clip);
    }
};

/// Every record the views of the last scene draw, in the order a renderer
/// draws them, with its rectangle in window coordinates, its clip and its
/// opacity. The caller frees the result.
pub fn placed(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Placed {
    const scene = renderer.lastScene() orelse return &.{};
    const result = try gpa.alloc(Placed, renderer.count());
    errdefer gpa.free(result);
    // The alpha of each group open, times those around it.
    var alphas: std.ArrayList(f32) = .empty;
    defer alphas.deinit(gpa);
    var i: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment == scene.bars.segment) continue;
        const placement = scene.placements.items[item.placement];
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            if (record.groupOf()) |mark| switch (mark.part) {
                .open => try alphas.append(gpa, (alphas.getLastOrNull() orelse 1) * scene.effects.items[item.segment].groups.items[mark.index].alpha),
                .mask => {},
                .close => _ = alphas.pop(),
            };
            result[i] = .{ .record = record, .clip = placement.clip, .opacity = placement.opacity * (alphas.getLastOrNull() orelse 1) };
            result[i].record.rect.x += placement.offset.x;
            result[i].record.rect.y += placement.offset.y;
            i += 1;
        }
    }
    return result;
}

/// Every record the views of the last scene draw, in the order a renderer
/// draws them, with its rectangle in window coordinates. The caller frees
/// the result.
pub fn records(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Record {
    const scene = renderer.lastScene() orelse return &.{};
    const result = try gpa.alloc(Record, renderer.count());
    var i: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment == scene.bars.segment) continue;
        const offset = scene.placements.items[item.placement].offset;
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            result[i] = record;
            result[i].rect.x += offset.x;
            result[i].rect.y += offset.y;
            i += 1;
        }
    }
    return result;
}

/// A record of a scrollbar as the last scene draws it, with the opacity of
/// its placement, which is how far its fade has come.
pub const Bar = struct {
    record: Record,
    clip: Rect,
    opacity: f32,
};

/// Every record of the scrollbars the window draws over the views of the
/// last scene, in the order a renderer draws them, with its rectangle in
/// window coordinates. The caller frees the result.
pub fn bars(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Bar {
    const scene = renderer.lastScene() orelse return &.{};
    var total: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment == scene.bars.segment) total += item.len;
    }
    const result = try gpa.alloc(Bar, total);
    var i: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment != scene.bars.segment) continue;
        const placement = scene.placements.items[item.placement];
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            result[i] = .{ .record = record, .clip = placement.clip, .opacity = placement.opacity };
            result[i].record.rect.x += placement.offset.x;
            result[i].record.rect.y += placement.offset.y;
            i += 1;
        }
    }
    return result;
}

test "the records of a window that moved after it drew are its own" {
    const testing = std.testing;
    const TestWindow = @import("../testing.zig").Window;
    const Box = struct {
        pub const Props = struct { width: f32 };

        pub fn render(_: *@This(), ui: *@import("../Ui.zig"), props: Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = props.width }, .height = .{ .fixed = 10 }, .background = .rgb(0xff0000) }));
        }

        fn drawn(width: f32) !TestWindow {
            var window: TestWindow = try .init(testing.allocator, testing.io, @This(), .{ .width = width }, .{});
            errdefer window.deinit();
            try window.frame();
            return window;
        }
    };
    var narrow = try Box.drawn(20);
    defer narrow.deinit();
    var wide = try Box.drawn(30);
    defer wide.deinit();
    inline for (.{ &narrow, &wide }, .{ 20, 30 }) |window, width| {
        const found = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(found);
        try testing.expectEqual(1, found.len);
        try testing.expectEqual(width, found[0].rect.w);
    }
}
