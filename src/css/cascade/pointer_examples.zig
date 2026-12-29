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
/// hold without it, around a text, a box of the class `inner` and, where
/// `has_view` says so, a view.
const Page = struct {
    pub const Props = struct { is_held: bool, has_view: bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{ .classes = if (props.is_held) classesOf(&.{ "box", "held" }) else classesOf(&.{"box"}) });
        defer ui.close(box);
        ui.write("some words", .{});
        ui.close(ui.open(.{ .classes = classesOf(&.{"inner"}) }));
        if (props.has_view) _ = ui.mount(Inside, .{}, .{ .id = .named("inside") });
    }
};

const Inside = struct {
    pub const Props = struct {};

    pub fn render(_: *Inside, ui: *Ui, _: Props) !void {
        const box = ui.open(.{ .width = .fill });
        defer ui.close(box);
        ui.write("more", .{});
        ui.close(ui.open(.{ .classes = classesOf(&.{"inner"}) }));
    }
};

/// Fails unless the box that `rest` styles shows `hovered` while the pointer is
/// over it, and `rest` before and after.
fn expectPointed(comptime rest: []const u8, comptime hovered: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{hovered});
    try expectHeld(".box { width: 100px; height: 100px; " ++ rest ++ " } .box:hover, .box.held { " ++ hovered ++ " } .inner { width: 20px; height: 10px; background-color: red }");
}

/// Fails unless a page that `sheet` styles shows with the pointer in the middle
/// of the box what it shows where the box has the class `held`, and before and
/// after what it shows without.
fn expectHeld(sheet: []const u8) !void {
    const gpa = testing.allocator;
    const options: TestWindow.Options = .{ .sheet = sheet };
    for ([_]bool{ false, true }) |has_view| {
        var window: TestWindow = try .init(gpa, testing.io, Page, .{ .is_held = false, .has_view = has_view }, options);
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false, true }) |is_over| {
            errdefer std.debug.print("{s} the box{s}\n", .{ if (is_over) "over" else "past", if (has_view) ", which holds a view" else "" });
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

test "what is inside a box, a view among it, takes the zoom of a rule for the pointer" {
    try expectPointed("font-size: 0", "zoom: 1.5");
    try expectPointed("zoom: 2; font-size: 0", "zoom: 1");
}

test "a box with a border image keeps the border under it away once the pointer has left" {
    try expectPointed("border: 10px solid red; border-image: linear-gradient(blue, blue) 10", "background-color: aqua");
    try expectPointed("border: 10px solid red; border-image: linear-gradient(blue, blue) 10; box-shadow: 0 0 2px black", "border-color: green");
}

test "a box takes and gives back the borders and the shadows of a rule for the pointer" {
    try expectPointed("border: 4px dashed red", "background-color: aqua");
    try expectPointed("border: 4px solid; border-color: red green blue teal", "border-radius: 9px");
    try expectPointed("border: 4px double red; background-image: linear-gradient(red, blue)", "background-color: aqua");
    try expectPointed("border: 4px solid red; box-shadow: inset 0 0 2px black", "border-color: green");
    try expectPointed("outline: 2px solid red", "outline-color: green; background-color: aqua");
    try expectPointed("background-image: linear-gradient(red, blue); background-clip: content-box; padding: 3px", "background-color: aqua; padding: 5px");
}

test "the markers inside a box take the list style of a rule that the pointer over one of them reaches" {
    const items = " .box { width: 100px; height: 100px } .inner { display: list-item; width: 90px; height: 70px }";
    for ([_][]const u8{
        ".box:hover, .box.held { list-style: square inside }",
        ".box:has(> .inner:hover), .box.held { list-style: square inside }",
        ".box { list-style: decimal } .box:has(> .inner:hover), .box.held { list-style-type: lower-roman; color: red }",
        ".box { display: contents } .box:has(> .inner:hover), .box.held { list-style: \"x\" inside }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        var buffer: [512]u8 = undefined;
        try expectHeld(try std.mem.print(&buffer, "{s}{s}", .{ items, rules }));
    }
}

test "a box shows the background of a rule for the pointer while another gives a box inside a color that shows nowhere" {
    try expectHeld(
        \\.box { width: 100px; height: 100px }
        \\.inner { width: 20px; height: 10px; border-color: gray }
        \\.box:hover, .box.held { background-color: aqua }
        \\.box:hover > .inner, .box.held > .inner { color: teal }
    );
}

test "a box shows the background of a rule for the pointer that also gives it a list style or a counter" {
    try expectPointed("counter-reset: a", "background-color: aqua; counter-reset: a 1");
    try expectPointed("", "background-color: aqua; pointer-events: auto; cursor: pointer");
    try expectPointed("border-color: gray", "background-color: aqua; color: teal; list-style-type: square");
}

test "a box shows a marker while a rule for the pointer makes it a list item, and no longer (css-lists-3 §2.1)" {
    try expectPointed("", "display: list-item; list-style: decimal inside");
    try expectPointed("display: list-item; list-style: decimal inside", "display: block");
    try expectHeld(
        \\.box { width: 100px; height: 100px; list-style: square inside }
        \\.inner { width: 90px; height: 70px }
        \\.box:has(> .inner:hover), .box.held { display: list-item }
    );
}
