//! What a style sheet shows as the pointer moves and as bodies run under
//! it (selectors-4 §the-hover-pseudo, css-cascade-5 §inherit), read back
//! from the tapes of a window as `examples.zig` does.

const std = @import("std");
const testing = std.testing;
const examples = @import("examples.zig");
const geometry = @import("../../geometry.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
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

test "what an element takes by inherit from one whose rules follow the pointer follows it too" {
    // The value in the innermost element, without the pointer and with it.
    const Case = struct { []const u8, f32, f32 };
    for ([_]Case{
        .{ ".inner { padding: inherit }", 4, 1 },
        .{ ".inner { padding: var(--missing, inherit) }", 4, 1 },
        .{ ".inner { padding: 7px }", 7, 7 },
        // An element with a value of its own between them hands that on.
        .{ ".inner { padding: inherit } .middle { padding: 2px }", 2, 2 },
        .{ ".inner { padding: inherit } .middle { padding: initial }", 0, 0 },
    }) |case| {
        const rules, const hovered, const plain = case;
        const root: Element = .{ .box = .{ .classes = examples.classes(&.{"outer"}) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{ "inner", "middle" }) }, .children = &.{
                .{ .box = .{ .classes = examples.classes(&.{"inner"}) } },
            } },
        } };
        var buffer: [256]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".outer {{ width: 50px; height: 50px; padding: 1px }} .outer:hover {{ padding: 4px }} {s}", .{rules});
        var window = try examples.open(&root, sheet);
        defer window.deinit();
        for (0..2) |_| {
            try testing.expectEqual(plain, paddingOf(&window, Core.root, 2));
            try move(&window, over);
            try testing.expectEqual(hovered, paddingOf(&window, Core.root, 2));
            window.invalidate();
            try window.frame();
            try testing.expectEqual(hovered, paddingOf(&window, Core.root, 2));
            try move(&window, off);
        }
    }
}

test "an inset taken by inherit from a static element follows the pointer" {
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"outer"}) }, .children = &.{
        .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{"inner"}) } },
    } };
    var window = try examples.open(&root,
        \\.outer { width: 50px; height: 50px; left: 1px }
        \\.outer:hover { left: 4px }
        \\.inner { position: relative; left: inherit; width: 5px; height: 5px }
    );
    defer window.deinit();
    for ([_]geometry.Point{ over, off, over }, [_]f32{ 4, 1, 4 }) |to, left| {
        try move(&window, to);
        try testing.expectEqual(left, examples.rect(&window, .named("inner")).x);
    }
}

test "a pointer that changes nothing an element takes by inherit restyles no element inside" {
    const root: Element = .{ .box = .{ .classes = examples.classes(&.{"outer"}) }, .children = &.{ .{}, .{ .children = &.{.{}} }, .{} } };
    var window = try examples.open(&root,
        \\* { box-sizing: inherit }
        \\.outer { box-sizing: border-box; width: 50px; height: 50px }
        \\.outer:hover { padding: 4px }
    );
    defer window.deinit();
    try window.dispatch(.{ .pointer_move = over });
    try testing.expectEqual(1, window.core.styles.?.stats.alone);
}

/// A page of class `class` that mounts a view in a slot, where the slot and
/// the view's first element take the padding around them.
const Nested = struct {
    pub const Props = struct { class: *const Tape.Class, runs: *u32 };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = (props.class)[0..1] });
        defer ui.close(page);
        _ = ui.mount(Inner, .{ .runs = props.runs }, .{ .classes = examples.classes(&.{"inner"}) });
    }

    const Inner = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            props.runs.* += 1;
            ui.close(ui.open(.{ .classes = examples.classes(&.{"inner"}) }));
        }
    };
};

test "inherit reaches from an element into a view it mounts, whose body does not run" {
    var class: Tape.Class = .named("outer");
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Nested, .{ .class = &class, .runs = &runs }, .{
        .sheet = ".outer { width: 50px; height: 50px; padding: 1px } .outer:hover { padding: 4px } .other { padding: 9px } .inner { padding: inherit }",
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(1, paddingOf(&window, 1, 0));
    try move(&window, over);
    try testing.expectEqual(4, paddingOf(&window, 1, 0));
    // The page's body runs and gives the page another class.
    class = .named("other");
    window.invalidate();
    try window.frame();
    try testing.expectEqual(9, paddingOf(&window, 1, 0));
    try testing.expectEqual(1, runs);
}
