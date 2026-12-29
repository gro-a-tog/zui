//! Tests that an element under the pointer shows what a rule for `:hover`
//! gives it, as a new window shows what the same rule gives a class, and what
//! it showed before once the pointer has left.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("examples.zig").classes;
const change_examples = @import("change_examples.zig");
const Ui = @import("../../Ui.zig");
const geometry = @import("../../geometry.zig");
const input = @import("../../input.zig");
const style = @import("../../style.zig");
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

/// A view that holds a box of the class `inner`, which a click runs again.
const Around = struct {
    pub const Props = struct {};

    pub fn render(_: *Around, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        _ = ui.mount(Clicked, .{}, .{ .id = .named("clicked") });
    }

    const Clicked = struct {
        pub const Props = struct {};

        pub fn render(_: *Clicked, ui: *Ui, _: Clicked.Props) !void {
            const box = ui.open(.{ .id = .named("box"), .clickable = true, .width = .fill, .height = .{ .fixed = 100 }, .classes = classesOf(&.{"box"}) });
            defer ui.close(box);
            _ = ui.wasClicked(box);
            inline for (.{ "leaf", "inner", "leaf" }) |name| ui.close(ui.open(.{ .classes = classesOf(&.{name}) }));
        }
    };
};

test "a view that a click runs again or a rule for the pointer colors keeps how a sheet positions each element" {
    for ([_][]const u8{
        ".inner { position: fixed; top: 10px }",
        ".inner { position: fixed; top: 10px } .leaf { position: relative } .box:hover { color: teal }",
        ".inner, .leaf { position: relative } .box:hover, .box:active { color: teal }",
        ".inner { position: absolute } .leaf { position: static }",
        ".box, .leaf { position: relative } .inner { position: sticky; top: 0px }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var window: TestWindow = try .init(testing.allocator, testing.io, Around, .{}, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const scratch = window.core.tapeOf(1).positionScratch().?;
        var placed: [4]style.Position = undefined;
        for (&placed, 0..) |*position, n| position.* = scratch.positionOf(@intCast(n));
        const at: geometry.Point = .{ .x = 50, .y = 50 };
        for ([_]input.Event{
            .{ .pointer_move = at },
            .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
            .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
            .pointer_leave,
        }) |event| {
            errdefer std.debug.print("{t}\n", .{event});
            try window.dispatch(event);
            try window.frame();
            for (placed, 0..) |position, n| try testing.expectEqual(position, scratch.positionOf(@intCast(n)));
        }
        window.core.scene.damageAll();
        window.core.is_stale = true;
        try window.frame();
    }
}

/// A box of the class `list` around two texts of the class `held` until the
/// first click on the box before it, and of `free` from then on.
const LetGo = struct {
    clicks: u8 = 0,

    pub const Props = struct {};

    pub fn render(page: *LetGo, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const button = ui.open(.{ .clickable = true, .width = .fill, .height = .{ .fixed = 50 } });
        page.clicks += @intFromBool(ui.wasClicked(button));
        ui.close(button);
        const list = ui.open(.{ .display = .block, .width = .fill, .height = .{ .fixed = 50 + @as(f32, @floatFromInt(page.clicks)) }, .classes = classesOf(&.{"list"}) });
        defer ui.close(list);
        for (0..2) |_| {
            const row = ui.open(.{ .clickable = true, .width = .fill, .height = .{ .fixed = 20 }, .classes = if (page.clicks == 0) classesOf(&.{"held"}) else classesOf(&.{"free"}) });
            defer ui.close(row);
            ui.write("some words", .{});
        }
    }
};

test "a rule for the pointer that positions an element of a view with no other finds no note of an older layout" {
    // Each lays the view out by other passes.
    inline for (.{ "", ".list { display: grid }", ".list { column-count: 2 }", ".free { display: inline }", ".list { writing-mode: vertical-rl }" }) |own| {
        errdefer std.debug.print("{s}\n", .{own});
        var window: TestWindow = try .init(testing.allocator, testing.io, LetGo, .{}, .{ .sheet = ".held { position: relative } .list:hover { position: relative } " ++ own });
        defer window.deinit();
        try window.frame();
        // The second click lays out the tape that the first frame did.
        for ([_]bool{ true, false, true, false }) |is_pressed| {
            try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 50, .y = 25 }, .button = .left, .pressed = is_pressed } });
            try window.frame();
        }
        try testing.expectEqual(0, window.core.tapeOf(0).declaredPositions().len);
        for (0..2) |_| {
            // The rule is in force and no layout has followed it yet.
            try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 80 } });
            const tape = window.core.tapeOf(0);
            try testing.expectEqual(1, tape.declaredPositions().len);
            for (0..tape.nodes.len) |n| try testing.expectEqual(.static, tape.positionScratch().?.positionOf(@intCast(n)));
            try window.frame();
            try testing.expectEqual(.relative, tape.positionScratch().?.positionOf(2));
            try window.dispatch(.pointer_leave);
            try window.frame();
            try testing.expect(!window.core.tapeOf(0).hasPositions());
        }
    }
}

/// A box of the class `box` around one of the class `inner`, and around many
/// once it was clicked.
const Grown = struct {
    count: u32 = 1,

    pub const Props = struct {};

    pub fn render(page: *Grown, ui: *Ui, _: Props) !void {
        const box = ui.open(.{ .clickable = true, .width = .fill, .height = .fill, .classes = classesOf(&.{"box"}) });
        defer ui.close(box);
        if (ui.wasClicked(box)) page.count = 100;
        for (0..page.count) |_| ui.close(ui.open(.{ .classes = classesOf(&.{"inner"}) }));
    }
};

test "a view has the room to let go of each element that a sheet positions, however many more it declares" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Grown, .{}, .{ .sheet = ".inner { position: relative } .box:hover { color: teal }" });
    defer window.deinit();
    try window.frame();
    const at: geometry.Point = .{ .x = 50, .y = 50 };
    for ([_]bool{ true, false }) |is_pressed| {
        try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = is_pressed } });
        try window.frame();
    }
    const scratch = window.core.tapeOf(0).positionScratch().?;
    try testing.expectEqual(100, scratch.records.items.len);
    try testing.expect(scratch.noted.removed.capacity >= scratch.records.items.len);
    for ([_]input.Event{ .pointer_leave, .{ .pointer_move = at } }) |event| {
        try window.dispatch(event);
        try window.frame();
        for (1..101) |n| try testing.expectEqual(.relative, scratch.positionOf(@intCast(n)));
    }
}

/// A box of the class `first`, and after it one of the class `around` that
/// holds one of the class `turned` before a text.
const PlaneBefore = struct {
    pub const Props = struct {};

    pub fn render(_: *PlaneBefore, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .classes = classesOf(&.{"first"}) }));
        const around = ui.open(.{ .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        ui.close(ui.open(.{ .classes = classesOf(&.{"turned"}) }));
        const words = ui.open(.{ .classes = classesOf(&.{"words"}) });
        defer ui.close(words);
        ui.write("some words", .{});
    }
};

test "each transformed element knows the one around it while a rule for the pointer that gives or takes a transform waits for a paint" {
    const plain = ".first, .turned, .words { width: 50px; height: 20px } .around, .turned { rotate: 1deg } ";
    for ([_][]const u8{
        ".first { rotate: 1deg } .first:hover { rotate: none }",
        ".first:hover { rotate: 1deg }",
        ".first:hover + .around { rotate: none }",
        ".first { rotate: 1deg } .first:hover, .first:hover + .around { rotate: none }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        var buffer: [512]u8 = undefined;
        var window: TestWindow = try .init(testing.allocator, testing.io, PlaneBefore, .{}, .{ .sheet = try std.mem.print(&buffer, "{s}{s}", .{ plain, rules }) });
        defer window.deinit();
        try window.frame();
        try window.dispatch(.{ .pointer_move = .{ .x = 25, .y = 10 } });
        const tape = window.core.tapeOf(0);
        const ends = tape.nodes.items(.end);
        const transforms = tape.declaredTransforms();
        for (transforms, 0..) |transform, i| {
            if (transform.outer == @TypeOf(transform).none) continue;
            try testing.expect(transform.outer < i);
            try testing.expect(transform.node < ends[transforms[transform.outer].node]);
        }
        // Each asks which planes are around the text.
        for ([_]bool{ true, false }) |is_pressed| try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 25, .y = 50 }, .button = .left, .pressed = is_pressed } });
        try window.frame();
    }
}
