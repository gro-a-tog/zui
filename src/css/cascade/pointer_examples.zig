//! Tests that an element under the pointer shows what a rule for `:hover`
//! gives it, as a new window shows what the same rule gives a class, and what
//! it showed before once the pointer has left.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("examples.zig").classes;
const change_examples = @import("change_examples.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A box of the class `box`, and of `held` where a rule for the pointer is to
/// hold without it, around a text and, where `has_view` says so, a view.
const Page = struct {
    pub const Props = struct { is_held: bool, has_view: bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{ .classes = if (props.is_held) classesOf(&.{ "box", "held" }) else classesOf(&.{"box"}) });
        defer ui.close(box);
        ui.write("some words", .{});
        if (props.has_view) _ = ui.mount(Inside, .{}, .{ .id = .named("inside") });
    }
};

const Inside = struct {
    pub const Props = struct {};

    pub fn render(_: *Inside, ui: *Ui, _: Props) !void {
        const box = ui.open(.{ .width = .fill });
        defer ui.close(box);
        ui.write("more", .{});
    }
};

/// Fails unless the box that `rest` styles shows `hovered` while the pointer is
/// over it, and `rest` before and after.
fn expectPointed(comptime rest: []const u8, comptime hovered: []const u8) !void {
    const gpa = testing.allocator;
    const options: TestWindow.Options = .{ .sheet = ".box { width: 100px; height: 100px; " ++ rest ++ " } .box:hover, .box.held { " ++ hovered ++ " }" };
    for ([_]bool{ false, true }) |has_view| {
        var window: TestWindow = try .init(gpa, testing.io, Page, .{ .is_held = false, .has_view = has_view }, options);
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false, true }) |is_over| {
            errdefer std.debug.print("{s} {s}{s}\n", .{ if (is_over) "over" else "past", hovered, if (has_view) ", around a view" else "" });
            try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = 50, .y = 50 } } else .pointer_leave);
            try window.frame();
            var renewed: TestWindow = try .init(gpa, testing.io, Page, .{ .is_held = is_over, .has_view = has_view }, options);
            defer renewed.deinit();
            try renewed.frame();
            try change_examples.expectSameRecords(&renewed, &window);
        }
    }
}

test "a box and the view inside it take the direction of a rule for the pointer" {
    try expectPointed("", "direction: rtl");
    try expectPointed("direction: rtl", "direction: ltr; margin-left: 20px");
}

test "a box gives back the margin of a rule for the pointer that gives it a text shadow" {
    try expectPointed("text-shadow: 1px 1px red", "text-shadow: 2px 2px blue; margin-left: 20px");
}

/// A box of the class `box` before one of the class `inner` around a text.
const Beside = struct {
    pub const Props = struct {};

    pub fn render(_: *Beside, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .classes = classesOf(&.{"box"}) }));
        const inner = ui.open(.{ .classes = classesOf(&.{"inner"}) });
        defer ui.close(inner);
        ui.write("some words", .{});
    }
};

test "a press finds each text where it stands while a rule for the pointer waits for a layout to position a box or to let it go" {
    const plain = ".box { width: 100px; height: 100px } .inner { width: 100px; height: 20px } ";
    for ([_][]const u8{
        ".inner { position: absolute; top: 300px } .box:hover { position: relative; margin-top: 200px }",
        ".inner { position: absolute; top: 300px } .box { position: relative } .box:hover { position: static; margin-top: 200px }",
        ".box { position: relative } .inner { margin-top: 200px } .box:hover { position: static; margin-top: 200px }",
        ".box { position: relative } .box:hover, .inner { position: static; margin-top: 200px }",
        ".inner { height: 100px } .box:hover { display: none } .inner:hover { position: relative }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        var buffer: [512]u8 = undefined;
        var window: TestWindow = try .init(testing.allocator, testing.io, Beside, .{}, .{ .sheet = try std.mem.print(&buffer, "{s}{s}", .{ plain, rules }) });
        defer window.deinit();
        try window.frame();
        // The box moves away from the pointer in the layout that a press asks
        // for, and is styled as before in the same press.
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 50 } });
        for (0..2) |_| {
            try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 50, .y = 50 }, .button = .left, .pressed = true } });
            const is_out = std.mem.find(u8, rules, "absolute") != null;
            try testing.expectEqual(is_out, window.core.tapeOf(0).positionScratch().?.positionOf(2).isOutOfFlow());
            try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 50, .y = 50 }, .button = .left, .pressed = false } });
        }
        try window.frame();
    }
}
