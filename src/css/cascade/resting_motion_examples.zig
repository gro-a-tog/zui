//! Tests of what an element keeps for a transition while its values stand still.

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");

const cell_count = 100;

/// A column of cells, of which the props turn one on.
const Cells = struct {
    pub const Props = struct { on: *const ?usize };

    pub fn render(_: *Cells, ui: *Ui, props: Props) !void {
        const column = ui.open(.{});
        defer ui.close(column);
        for (0..cell_count) |i| {
            const is_on = props.on.* == i;
            ui.close(ui.open(.{ .id = .index(i), .classes = if (is_on) examples.classes(&.{ "cell", "on" }) else examples.classes(&.{"cell"}) }));
        }
    }
};

/// The bytes that a window of cells at rest holds for each of them, whose
/// transition is `transition`.
fn heldPerCell(transition: []const u8) !usize {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var on: ?usize = null;
    var buffer: [512]u8 = undefined;
    const sheet = try std.mem.print(&buffer, ".cell {{ height: 6px; border: 1px solid #fff; border-radius: 3px; background-color: #e5e7eb; {s} }} .on {{ background-color: #000 }}", .{transition});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Cells, .{ .on = &on }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try window.frame();
    return (failing.allocated_bytes - failing.freed_bytes) / cell_count;
}

test "an element at rest keeps for transition: all about what it does for the properties that its sheet sets" {
    const none = try heldPerCell("");
    const named = try heldPerCell("transition: height 1s, border-width 1s, border-color 1s, border-radius 1s, background-color 1s");
    const all = try heldPerCell("transition: all 1s");
    std.debug.print("DBG none {d} named {d} all {d}\n", .{ none, named, all });
    try testing.expect(all < named + 500);
}
