//! The frame overlay, a panel that a window draws over itself to show what
//! its last frames cost, and the clock that times a frame's stages.
//!
//! A window whose renderer presents to a screen shows it when a person
//! presses `toggle` and hides it at the next press, or when its program
//! calls `Window.setOverlay`. It costs a frame nothing until it is first
//! shown, and a window whose renderer presents nothing, as the testing
//! backend's does, compiles it out. `Overlay.zig` says what it shows and
//! how it draws itself.

const input = @import("../input.zig");

pub const Overlay = @import("Overlay.zig");
pub const panel = @import("panel.zig");
pub const Stages = @import("Stages.zig");

/// The keystroke that shows the overlay and hides it again.
pub const toggle: input.Keystroke = .{ .key = .f12, .mods = .{ .ctrl = true, .shift = true } };

test {
    _ = Overlay;
    _ = panel;
    _ = Stages;
}

const std = @import("std");
const testing = std.testing;
const backend = @import("../backend.zig");
const Scene = @import("../scene.zig").Scene;
const Ui = @import("../Ui.zig");
const testing_backend = @import("../testing.zig");

/// The testing backend with a renderer that presents, as a window's on a
/// screen does, so that its window can show the overlay. A wrapper over
/// `internal_renderer`, as `std.testing.FailingAllocator` wraps its
/// `internal_allocator` (std/testing/FailingAllocator.zig).
const Presenting = struct {
    pub const Text = testing_backend.Backend.Text;
    pub const Renderer = struct {
        internal_renderer: testing_backend.Backend.Renderer,

        pub fn init(gpa: std.mem.Allocator, io: std.Io, surface: backend.Surface, size: [2]u32) !Renderer {
            return .{ .internal_renderer = try .init(gpa, io, surface, size) };
        }

        pub fn deinit(renderer: *Renderer) void {
            renderer.internal_renderer.deinit();
        }

        pub fn resize(renderer: *Renderer, size: [2]u32) !void {
            try renderer.internal_renderer.resize(size);
        }

        pub fn draw(renderer: *Renderer, drawn: *const Scene) !void {
            try renderer.internal_renderer.draw(drawn);
        }

        pub fn takePresent(_: *Renderer) bool {
            return true;
        }
    };
};

const PresentingWindow = @import("../Window.zig").Window(Presenting);

/// Rows whose labels and heights follow their revisions, so that a frame
/// in which one changes runs a body, lays out, shapes and paints.
const Rows = struct {
    /// `runs` counts the bodies that ran.
    pub const Props = struct { revisions: *const [3]u32, runs: *u32 };

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const list = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(8), .gap = 2 });
        defer ui.close(list);
        for (props.revisions) |revision| {
            const row = ui.open(.{ .direction = .row, .height = .{ .fixed = 20 + @as(f32, @floatFromInt(revision)) }, .background = .rgb(0x202020) });
            defer ui.close(row);
            ui.print("row {d}", .{revision}, .{});
        }
    }
};

test "a window whose renderer presents nothing has no overlay" {
    try testing.expect(@FieldType(testing_backend.Window, "hud") == void);
    try testing.expect(@FieldType(PresentingWindow, "hud") == ?*Overlay);
}

test "the toggle shows the overlay over a frame that runs no body, and hides it again" {
    var revisions: [3]u32 = @splat(0);
    var runs: u32 = 0;
    var window: PresentingWindow = try .init(testing.allocator, testing.io, Rows, .{ .revisions = &revisions, .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    const items = window.core.scene.items.items.len;
    try testing.expectEqual(1, runs);

    try window.dispatch(.{ .key = .{ .keystroke = toggle, .pressed = true, .repeat = false } });
    try window.dispatch(.{ .key = .{ .keystroke = toggle, .pressed = false, .repeat = false } });
    try testing.expect(window.isOverlayShown());
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(0, window.core.stats.layouts);
    const overlay = window.hud.?;
    try testing.expect(window.core.scene.items.items.len > items);
    try testing.expectEqual(overlay.segment, window.core.scene.items.getLast().segment);
    try testing.expect(!window.needsFrame());
    // The panel opens on that frame, which it measured.
    try testing.expectEqual(1, overlay.count);
    try testing.expectEqual(0, overlay.last().?.bodies);
    try testing.expectEqual(0, overlay.last().?.laid_out);

    // A frame that runs a body is measured, and the panel stays last.
    revisions[1] = 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, runs);
    try testing.expectEqual(2, overlay.count);
    try testing.expectEqual(1, overlay.last().?.bodies);
    try testing.expect(overlay.last().?.laid_out > 0);
    try testing.expectEqual(overlay.segment, window.core.scene.items.getLast().segment);

    try window.setOverlay(false);
    try window.frame();
    try testing.expectEqual(items, window.core.scene.items.items.len);
    try testing.expectEqual(2, runs);
}

test "a warm frame with the overlay shown allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var revisions: [3]u32 = @splat(0);
    var runs: u32 = 0;
    var window: PresentingWindow = try .init(failing.allocator(), testing.io, Rows, .{ .revisions = &revisions, .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.setOverlay(true);
    // Warm up: each row's label meets each digit, and the panel each
    // character of its numbers.
    for (0..12) |i| {
        revisions = .{ @intCast(i % 10), @intCast((i + 3) % 10), @intCast((i + 7) % 10) };
        window.invalidate();
        try window.frame();
    }
    const panel_before = window.hud.?.counter.allocations;

    for ([_][3]u32{ .{ 0, 1, 0 }, .{ 1, 2, 1 }, .{ 1, 2, 1 }, .{ 9, 8, 7 } }) |next| {
        revisions = next;
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, failing.freed_bytes);
        try testing.expectEqual(0, window.hud.?.last().?.allocations);
    }
    try testing.expectEqual(panel_before, window.hud.?.counter.allocations);
    try testing.expectEqual(12 + 4, runs);
}
