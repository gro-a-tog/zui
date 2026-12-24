//! What a style sheet shows as the pointer moves and as bodies run under it
//! (selectors-4 §the-hover-pseudo), read back from
//! the tapes of a window as `examples.zig` does.

const testing = @import("std").testing;
const examples = @import("examples.zig");
const geometry = @import("../../geometry.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Element = examples.Element;

/// Where the pointer rests over the first element of a page, and off it.
const over: geometry.Point = .{ .x = 30, .y = 30 };
const off: geometry.Point = .{ .x = 500, .y = 400 };

fn move(window: *TestWindow, to: geometry.Point) !void {
    try window.dispatch(.{ .pointer_move = to });
    try window.frame();
}

/// The padding of the first element of view `row`.
fn paddingOf(window: *const TestWindow, row: u32, node: u32) f32 {
    return window.core.views.items(.tape)[row].nodes.items(.layout)[node].padding.top;
}

test "an element that only a rule makes hoverable stays hovered when its body runs under a still pointer" {
    for ([_]bool{ true, false }) |is_clickable| {
        const root: Element = .{ .box = .{ .classes = examples.classes(&.{"button"}), .clickable = is_clickable } };
        var window = try examples.open(&root, ".button { width: 50px; height: 50px; padding: 1px } .button:hover { padding: 4px }");
        defer window.deinit();
        try move(&window, over);
        try testing.expectEqual(4, paddingOf(&window, Core.root, 0));
        window.invalidate();
        try window.frame();
        try testing.expectEqual(4, paddingOf(&window, Core.root, 0));
        try move(&window, off);
        try testing.expectEqual(1, paddingOf(&window, Core.root, 0));
    }
}
