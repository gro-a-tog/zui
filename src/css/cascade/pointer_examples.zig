//! Tests that an element under the pointer shows what a rule for `:hover`
//! gives it, as a new window shows what the same rule gives a class, and what
//! it showed before once the pointer has left.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("examples.zig").classes;
const rect = @import("examples.zig").rect;
const change_examples = @import("change_examples.zig");
const stepTo = @import("font_size_examples.zig").stepTo;
const Ui = @import("../../Ui.zig");
const geometry = @import("../../geometry.zig");
const input = @import("../../input.zig");
const style = @import("../../style.zig");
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
        ui.close(ui.open(.{ .id = .named("inner"), .classes = classesOf(&.{"inner"}) }));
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

test ":dir() in a rule for the pointer reads no direction that a sheet gives the element around (selectors-4 §7.1)" {
    const sizes = ".box { width: 100px; height: 100px } .inner { width: 20px; height: 10px } .box:hover .inner:dir(rtl) { width: 60px }";
    for ([_][]const u8{ ".box { direction: rtl }", ".box:hover { direction: rtl }" }) |rule| {
        errdefer std.debug.print("{s}\n", .{rule});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ sizes, rule });
        defer testing.allocator.free(sheet);
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_held = false, .has_view = false }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false, true }) |is_over| {
            try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = 50, .y = 50 } } else .pointer_leave);
            try window.frame();
            try testing.expectEqual(20, rect(&window, .named("inner")).w);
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

test "a box that fades inside a transformed one shows the color of a rule for the pointer" {
    try expectPointed("transform: rotate(0.1deg); opacity: 0.5", "background-color: teal");
}

test "a box keeps its bullet through a rule for the pointer on a sheet that has a picture for another marker and inherits a border's color" {
    try expectHeld(
        \\.box { width: 100px; height: 100px }
        \\.box:hover, .box.held { color: teal }
        \\.inner { display: list-item; margin-left: 40px }
        \\.pictured { list-style-image: url(data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGMQaDD4D8IMMAYAOfQG/UzXkzcAAAAASUVORK5CYII=) }
        \\.cell { border-color: inherit }
    );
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

test "a box out of flow goes to the box around it for as long as a rule for the pointer gives that a filter (filter-effects-1 §5)" {
    inline for (.{ "filter", "backdrop-filter" }) |property| {
        inline for (.{ "", "position: relative; " }) |position| {
            try expectHeld(
                \\.box { width: 100px; height: 100px; margin: 20px 40px;
            ++ position ++ "}\n" ++
                \\.inner { position: absolute; left: 0; top: 0; width: 20px; height: 10px; background-color: red }
                \\.box:hover, .box.held {
            ++ property ++ ": brightness(0.5) }");
        }
        try expectPointed(property ++ ": brightness(0.5); position: absolute", property ++ ": brightness(0.8)");
        try expectPointed(property ++ ": brightness(0.5); position: absolute", property ++ ": none");
    }
}

test "a box out of flow stays with the box around it while a filter goes from it over time, and only its start and its end lay out" {
    const sheet = ".box { width: 100px; height: 100px; margin: 20px 40px } .inner { width: 20px; height: 10px; background-color: red }\n";
    // An animation shows no filter on the frame that starts it, and lays its view
    // out in any case when it goes.
    const Step = struct { i96, ?bool, f32, ?u32 };
    inline for (.{
        ".box { transition: filter 1s linear } .box:hover { filter: brightness(0.5) }",
        ".box { transition: backdrop-filter 1s linear } .box:hover { backdrop-filter: brightness(0.5) }",
        "@keyframes dim { to { filter: brightness(0.5) } } .box:hover { animation: dim 1s linear forwards }",
    }, .{ [3]Step{ .{ 1100, false, 40, 1 }, .{ 1600, null, 40, 0 }, .{ 2100, null, 0, 1 } }, [3]Step{ .{ 1100, false, 40, 1 }, .{ 1600, null, 40, 0 }, .{ 2100, null, 0, 1 } }, [3]Step{ .{ 1100, false, 0, null }, .{ 1600, null, 0, 0 }, .{ 2100, null, 0, 0 } } }, .{ false, false, true }) |rules, gone, starts_late| {
        errdefer std.debug.print("{s}\n", .{rules});
        for ([_][]const u8{ "", ".inner { position: absolute; left: 0; top: 0 }" }) |position| {
            var buffer: [512]u8 = undefined;
            var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_held = false, .has_view = false }, .{ .sheet = try std.mem.print(&buffer, "{s}{s}{s}", .{ sheet, rules, position }) });
            defer window.deinit();
            try window.frame();
            for ([_]Step{ .{ 0, true, if (starts_late) 0 else 40, @intFromBool(!starts_late) }, .{ 400, null, 40, @intFromBool(starts_late) }, .{ 700, null, 40, 0 }, .{ 1000, null, 40, 0 } } ++ gone) |step| {
                const ms, const is_over, const left, const layouts = step;
                errdefer std.debug.print("at {d} ms {s}\n", .{ ms, position });
                if (is_over) |over| try window.dispatch(if (over) .{ .pointer_move = .{ .x = 90, .y = 90 } } else .pointer_leave);
                try stepTo(&window, ms);
                try testing.expectEqual(if (position.len == 0) 40 else left, rect(&window, .named("inner")).x);
                if (layouts) |count| try testing.expectEqual(if (position.len == 0) 0 else count, window.core.stats.layouts);
            }
        }
    }
}

test "a box that a rule for the pointer moves over the next one is over it, and under the pointer there (CSS 2.2 Appendix E)" {
    const plain = ".box, .inner { width: 100px; height: 100px } .box { background-color: teal } .inner { background-color: red }";
    for ([_][]const u8{ "transform: translateY(20px)", "scale: 1.4", "transform: perspective(200px) rotateX(40deg) translateY(20px)", "transform: translateY(20px); transition: transform 1s linear" }) |hovered| {
        errdefer std.debug.print("{s}\n", .{hovered});
        var buffer: [512]u8 = undefined;
        var window: TestWindow = try .init(testing.allocator, testing.io, Beside, .{}, .{ .sheet = try std.mem.print(&buffer, "{s} .box:hover {{ {s} }}", .{ plain, hovered }) });
        defer window.deinit();
        try window.frame();
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 90 } });
        try window.frame();
        const scratch = window.core.tapeOf(0).positionScratch() orelse return error.TestExpectedOrder;
        try testing.expect(scratch.rank.items[1] > scratch.rank.items[2]);
        try stepTo(&window, 1000);
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 105 } });
        try window.frame();
        try testing.expect(window.core.tapeOf(0).transformOf(1) != null);
    }
}

test "a box that moves back over a transition stays over the next one until it is there, though its body runs on the way" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Beside, .{}, .{ .sheet = ".box, .inner { width: 100px; height: 100px } .box { transition: transform 1s linear } .box:hover { transform: translateY(20px) }" });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 90 } });
    try window.frame();
    try stepTo(&window, 1000);
    try window.dispatch(.pointer_leave);
    try window.frame();
    for ([_]struct { u32, bool }{ .{ 1500, true }, .{ 2000, false } }) |step| {
        try stepTo(&window, step[0]);
        window.invalidate();
        try window.frame();
        const scratch = window.core.tapeOf(0).positionScratch().?;
        try testing.expectEqual(step[1], scratch.is_planned and scratch.rank.items[1] > scratch.rank.items[2]);
    }
}

test "a first line and a first letter keep the colors of their own while the pointer comes and goes over text whose color a transition follows (css-pseudo-4 §2)" {
    for ([_][]const u8{
        ".inner::first-letter { color: teal }",
        ".inner::first-letter { color: teal; float: left }",
        ".inner::first-letter { opacity: 0.5 }",
        ".inner::first-letter { color: teal; background-color: yellow }",
        ".inner::first-line { color: teal }",
        ".inner::first-line { color: teal } .inner::first-letter { color: blue; opacity: 0.5 }",
        ".inner::first-line { background-color: yellow }",
        ".inner { text-emphasis: dot } .inner::first-letter { color: teal }",
        ".inner { white-space: nowrap; overflow: hidden; text-overflow: ellipsis } .inner::first-line { color: teal }",
    }) |firsts| try expectFirstsRecolored(firsts);
}

test "the pictures of a first line and a first letter stay, and their lines take the color of their text, while the pointer recolors the paragraph (css-pseudo-4 §2.1.2, §2.2.3)" {
    const picture = "url(data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGMQaDD4D8IMMAYAOfQG/UzXkzcAAAAASUVORK5CYII=)";
    inline for (.{
        ".inner::first-letter { background: " ++ picture ++ "; text-decoration: underline }",
        ".inner::first-letter { background: " ++ picture ++ "; text-decoration: underline; float: left; color: teal }",
        ".inner::first-letter { background: " ++ picture ++ ", linear-gradient(red, blue); text-decoration: line-through; opacity: 0.5 }",
        ".inner::first-letter { text-decoration: underline; opacity: 0.5 }",
        ".inner::first-letter { text-decoration: underline orange; float: left }",
        ".inner::first-line { background: linear-gradient(red, blue); text-decoration: underline }",
        ".inner::first-line { text-decoration: underline } .inner::first-letter { color: teal; text-decoration: line-through }",
        ".inner { text-decoration: line-through } .inner::first-line { color: teal; text-decoration: underline }",
    }) |firsts| try expectFirstsRecolored(firsts);
}

/// Fails unless a paragraph whose first line and first letter have the rules
/// `firsts` draws the same while the pointer is over a box that changes it, and
/// after it left, as a window that starts so.
fn expectFirstsRecolored(firsts: []const u8) !void {
    const gpa = testing.allocator;
    for ([_][]const u8{ "color: red", "opacity: 0.5", "text-align: right", "color: red; opacity: 0.5" }) |moved| {
        errdefer std.debug.print("{s} over {s}\n", .{ moved, firsts });
        const sheet = try gpa.print(".box, .inner {{ width: 60px; height: 100px }} .inner {{ transition: all 1s linear }} .box:hover + .inner {{ {s} }} .inner:hover > .box {{ color: red }} {s}", .{ moved, firsts });
        defer gpa.free(sheet);
        var window: TestWindow = try .init(gpa, testing.io, Prose, .{}, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        // One with the change and one without.
        var renewed: [2]TestWindow = undefined;
        var opened: usize = 0;
        defer for (renewed[0..opened]) |*other| other.deinit();
        for (&renewed, [_][]const u8{ moved, "" }) |*other, own| {
            const still = try gpa.print("{s} .inner {{ transition: none; {s} }}", .{ sheet, own });
            defer gpa.free(still);
            other.* = try .init(gpa, testing.io, Prose, .{}, .{ .sheet = still });
            opened += 1;
            try other.frame();
        }
        var now: i96 = 0;
        for ([_]?geometry.Point{ .{ .x = 30, .y = 50 }, .{ .x = 30, .y = 150 }, null }, 0..) |point, i| {
            errdefer std.debug.print("after move {d}\n", .{i});
            try window.dispatch(if (point) |at| .{ .pointer_move = at } else .pointer_leave);
            try window.frame();
            for (0..3) |_| {
                now += 500;
                try stepTo(&window, now);
            }
            try change_examples.expectSameRecords(&renewed[@min(i, 1)], &window);
        }
    }
}

/// A box of the class `box` before a paragraph of the class `inner`.
const Prose = struct {
    pub const Props = struct {};

    pub fn render(_: *Prose, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .classes = classesOf(&.{"box"}) }));
        const inner = ui.openParagraph(.{ .classes = classesOf(&.{"inner"}) }, .{});
        defer ui.closeParagraph(inner);
        ui.write("some words", .{});
    }
};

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

/// A line of text with an inline box of the class `box`, which holds letters
/// and one of the class `inner`, which holds letters and one of the class
/// `leaf`. The box has the class `held` as in `Page`.
const Line = struct {
    pub const Props = struct { is_held: bool };

    pub fn render(_: *Line, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const paragraph = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(paragraph);
        const box = ui.open(.{ .classes = if (props.is_held) classesOf(&.{ "box", "held" }) else classesOf(&.{"box"}) });
        defer ui.close(box);
        ui.write("before", .{});
        const inner = ui.open(.{ .classes = classesOf(&.{"inner"}) });
        defer ui.close(inner);
        ui.write("inside", .{});
        const leaf = ui.open(.{ .id = .named("leaf"), .classes = classesOf(&.{"leaf"}) });
        defer ui.close(leaf);
        ui.write("innermost", .{});
    }
};

test "a rule for the pointer that reaches an element that makes no box in a line leaves each letter and colors those inside it (css-display-3 §2.5)" {
    for ([_][]const u8{
        ".inner:has(> .leaf:hover), .held .inner { background-color: aqua }",
        ".inner:has(> .leaf:hover), .held .inner { color: teal; border-color: red }",
        ".inner:hover, .held .inner { background-color: aqua; color: teal } .leaf:hover, .held .leaf { background-color: lime }",
        ".inner { background-color: red } .inner:has(> .leaf:hover), .held .inner { background-color: aqua; color: teal }",
        ".box:has(> .inner:hover), .box.held { color: teal } .inner:has(> .leaf:hover), .held .inner { container-type: size }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        var buffer: [512]u8 = undefined;
        const options: TestWindow.Options = .{ .sheet = try std.mem.print(&buffer, ".box, .leaf {{ display: inline }} .inner {{ display: contents }} {s}", .{rules}) };
        var window: TestWindow = try .init(testing.allocator, testing.io, Line, .{ .is_held = false }, options);
        defer window.deinit();
        try window.frame();
        const leaf = rect(&window, .named("leaf"));
        for ([_]bool{ true, false, true }) |is_over| {
            errdefer std.debug.print("{s} the letters\n", .{if (is_over) "over" else "past"});
            try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = leaf.x + 1, .y = leaf.y + 1 } } else .pointer_leave);
            try window.frame();
            var renewed: TestWindow = try .init(testing.allocator, testing.io, Line, .{ .is_held = is_over }, options);
            defer renewed.deinit();
            try renewed.frame();
            try change_examples.expectSameRecords(&renewed, &window);
        }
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

/// A box of the class `box` around a clickable one of the class `inner`.
const Pressed = struct {
    pub const Props = struct {};

    pub fn render(_: *Pressed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.openParagraph(.{ .classes = classesOf(&.{"box"}) }, .{});
        defer ui.closeParagraph(box);
        const inner = ui.open(.{ .display = .@"inline", .classes = classesOf(&.{"inner"}), .clickable = true });
        defer ui.close(inner);
        ui.write("words", .{});
    }
};

test "a box that lights up under the pointer is drawn again though a press restyles what is inside it before the next frame" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Pressed, .{}, .{ .sheet = ".box:hover { background-color: aqua } .inner:active { color: teal }", .has_damage = true });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    drawn.damage.clear();
    const at: geometry.Point = .{ .x = 10, .y = 10 };
    try window.dispatch(.{ .pointer_move = at });
    try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } });
    try window.frame();
    const box = drawn.segments.items[0].records.items[0];
    try testing.expectEqual(geometry.Color.rgb(0x00ffff), box.color);
    try testing.expect(drawn.damage.holds(.of(box.rect, drawn.scale, drawn.pixelSize())));
}

/// A box of the class `box`, and of `held` where a rule for the pointer is to
/// hold without it, around a clickable box in a view of its own.
const Hidden = struct {
    pub const Props = struct { is_held: bool };

    pub fn render(_: *Hidden, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{ .display = .block, .classes = if (props.is_held) classesOf(&.{ "box", "held" }) else classesOf(&.{"box"}) });
        defer ui.close(box);
        _ = ui.mount(Target, .{}, .{ .id = .named("target") });
    }

    const Target = struct {
        pub const Props = struct {};

        pub fn render(_: *Target, ui: *Ui, _: Target.Props) !void {
            const root = ui.open(.{ .display = .block });
            defer ui.close(root);
            ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .classes = classesOf(&.{"inner"}), .clickable = true }));
        }
    };
};

test "a box hides what is inside it for as long as the pointer is over it, where a view of its own, a plane or the page holds that" {
    const gpa = testing.allocator;
    for ([_][]const u8{ "", "position: absolute", "transform: translateX(0)" }) |inner| {
        errdefer std.debug.print("{s}\n", .{inner});
        const sheet = try gpa.print(
            \\.box {{ position: relative; width: 100px; height: 100px }}
            \\.inner {{ background-color: green; {s} }}
            \\.inner:active {{ background-color: lime }}
            \\.box:hover *, .box.held * {{ visibility: hidden }}
        , .{inner});
        defer gpa.free(sheet);
        var window: TestWindow = try .init(gpa, testing.io, Hidden, .{ .is_held = false }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false, true }) |is_over| {
            errdefer std.debug.print("{s} the box\n", .{if (is_over) "over" else "past"});
            try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = 50, .y = 50 } } else .pointer_leave);
            try window.frame();
            var renewed: TestWindow = try .init(gpa, testing.io, Hidden, .{ .is_held = is_over }, .{ .sheet = sheet });
            defer renewed.deinit();
            try renewed.frame();
            try change_examples.expectSameRecords(&renewed, &window);
        }
    }
}

/// A box of the class `box` in a view of its own, around what `has_table`
/// chooses: a row of two cells, or words that break over lines. Each has the
/// class `part`, and `held` where a rule for the pointer is to hold without it.
const InParts = struct {
    pub const Props = struct { is_held: bool, has_table: bool };

    pub fn render(_: *InParts, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        _ = ui.mount(Placed, props, .{ .id = .named("placed") });
    }

    const Placed = struct {
        pub const Props = InParts.Props;

        pub fn render(_: *@This(), ui: *Ui, props: InParts.Props) !void {
            const classes = if (props.is_held) classesOf(&.{ "part", "held" }) else classesOf(&.{"part"});
            const root = ui.open(.{ .display = .block });
            defer ui.close(root);
            const box = ui.open(.{ .display = .block, .classes = classesOf(&.{"box"}) });
            defer ui.close(box);
            if (props.has_table) {
                const table = ui.open(.{ .display = .table });
                defer ui.close(table);
                const row = ui.open(.{ .display = .table_row, .classes = classes });
                defer ui.close(row);
                for (0..2) |_| ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 } }));
                return;
            }
            const lines = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(lines);
            const link = ui.open(.{ .display = .@"inline", .classes = classes });
            defer ui.close(link);
            ui.write("some words", .{ .size = 20, .line_height = 30, .wrap = .words });
        }
    };
};

test "each part of a row and of an inline box takes the look of a rule for the pointer, at once and over time, whatever holds the box around it" {
    const gpa = testing.allocator;
    for ([_][]const u8{ "", "position: absolute", "transform: translateX(0)" }) |box| for ([_][]const u8{ "", "transition: background-color 1s linear", "box-shadow: 1px 1px red", "transition: background-color 1s linear; box-shadow: 1px 1px red" }) |part| for ([_]bool{ false, true }) |has_table| {
        errdefer std.debug.print("{s}; {s}; {s}\n", .{ box, part, if (has_table) "a row" else "words" });
        const sheet = try gpa.print(
            \\.box {{ width: 80px; {s} }}
            \\.part {{ border: 2px solid red; background-color: white; {s} }}
            \\.part:hover, .part.held {{ background-color: blue }}
        , .{ box, part });
        defer gpa.free(sheet);
        var window: TestWindow = try .init(gpa, testing.io, InParts, .{ .is_held = false, .has_table = has_table }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false }, [_]i96{ 0, 2000 }) |is_over, start| {
            errdefer std.debug.print("{s} the part\n", .{if (is_over) "over" else "past"});
            try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = 15, .y = 15 } } else .pointer_leave);
            try window.frame();
            for ([_]i96{ 500, 1000, 1500 }) |ms| try stepTo(&window, start + ms);
            var renewed: TestWindow = try .init(gpa, testing.io, InParts, .{ .is_held = is_over, .has_table = has_table }, .{ .sheet = sheet });
            defer renewed.deinit();
            try renewed.frame();
            try change_examples.expectSameRecords(&renewed, &window);
        }
    };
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

/// A box, and a box after it that a margin pulls back over it, in a view of its
/// own where `has_view` says so.
const Pulled = struct {
    pub const Props = struct { is_held: bool, has_view: bool };

    pub fn render(_: *Pulled, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const classes = if (props.is_held) classesOf(&.{ "box", "held" }) else classesOf(&.{"box"});
        ui.close(ui.open(.{ .id = .named("box"), .classes = classes }));
        if (props.has_view) _ = ui.mount(Next, .{}, .{}) else ui.close(ui.open(.{ .classes = classesOf(&.{"next"}) }));
    }

    const Next = struct {
        pub const Props = struct {};

        pub fn render(_: *Next, ui: *Ui, _: Next.Props) !void {
            ui.close(ui.open(.{ .classes = classesOf(&.{"next"}) }));
        }
    };
};

test "a view that a rule for the pointer puts over or under what is beside it is drawn again (CSS 2.2 Appendix E)" {
    const plain = ".box { width: 120px; height: 40px; background-color: teal } .next { width: 100px; height: 60px; margin-top: -40px; background-color: red } ";
    for ([_][]const u8{ "position: relative", "isolation: isolate", "opacity: 0.99" }) |hovered| {
        errdefer std.debug.print("{s}\n", .{hovered});
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer, "{s}.box, .next {{ display: block }} .box:hover {{ {s} }}", .{ plain, hovered });
        var window: TestWindow = try .init(testing.allocator, testing.io, Pulled, .{ .is_held = false, .has_view = true }, .{ .has_damage = true, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false }) |is_over| {
            window.core.scene.damage.clear();
            try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = 110, .y = 20 } } else .pointer_leave);
            try window.frame();
            try testing.expect(window.core.scene.damage.holds(.{ .x = 0, .y = 0, .w = 100, .h = 40 }));
        }
    }
}

/// A card of the class `card` around words, a box of the class `word`, a button
/// that takes clicks and one that is disabled, each 20 pixels high and in that
/// order from the top, with a box of the class `next` after the card. It counts
/// its runs.
const Activated = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Activated, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const card = ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .classes = classesOf(&.{"card"}) });
            defer ui.close(card);
            ui.write("some words", .{ .size = 16, .line_height = 20 });
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .classes = classesOf(&.{"word"}) }));
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .classes = classesOf(&.{"button"}), .clickable = true }));
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .classes = classesOf(&.{"button"}), .states = .init(.{ .disabled = true }) }));
        }
        ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .classes = classesOf(&.{"next"}) }));
    }

    const sheet =
        \\.card, .word, .button, .next { background-color: #101010 }
        \\.card:active { background-color: #202020 }
        \\.word:active { background-color: #303030 }
        \\.button:active { background-color: #404040 }
        \\.card:active + .next { background-color: #505050 }
    ;

    /// Expects the colors of the card, the word, the two buttons and the box after
    /// them, in a window with no body left to run.
    fn expect(window: *TestWindow, colors: [5]u24) !void {
        try window.frame();
        var shown: [5]geometry.Color = undefined;
        var len: usize = 0;
        for (window.core.scene.segments.items[0].records.items) |record| if (record.kind == .quad) {
            shown[len] = record.color;
            len += 1;
        };
        try testing.expectEqual(shown.len, len);
        for (colors, shown) |color, actual| try testing.expectEqual(geometry.Color.rgb(color), actual);
    }

    fn button(window: *TestWindow, y: f32, pressed: bool) !void {
        try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 50, .y = y }, .button = .left, .pressed = pressed } });
    }
};

test "a press activates what it lands on and the elements around it, which nothing need click, and runs no body" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Activated, .{ .runs = &runs }, .{ .sheet = Activated.sheet });
    defer window.deinit();
    const rest: [5]u24 = @splat(0x101010);
    try Activated.expect(&window, rest);
    const cases = [_]struct { y: f32, colors: [5]u24 }{
        // The words, which the press begins to select.
        .{ .y = 10, .colors = .{ 0x202020, 0x101010, 0x101010, 0x101010, 0x505050 } },
        .{ .y = 30, .colors = .{ 0x202020, 0x303030, 0x101010, 0x101010, 0x505050 } },
        .{ .y = 50, .colors = .{ 0x202020, 0x101010, 0x404040, 0x101010, 0x505050 } },
        // The disabled button, and what is around it.
        .{ .y = 70, .colors = .{ 0x202020, 0x101010, 0x101010, 0x101010, 0x505050 } },
        // The box after the card.
        .{ .y = 90, .colors = rest },
    };
    for (cases) |case| {
        errdefer std.debug.print("at {d}\n", .{case.y});
        const before = runs;
        try Activated.button(&window, case.y, true);
        try Activated.expect(&window, case.colors);
        // The pointer leaves everything, and comes to another box.
        for ([_]f32{ 150, 30 }) |y| {
            try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = y } });
            try Activated.expect(&window, case.colors);
        }
        try testing.expectEqual(before, runs);
        try Activated.button(&window, 150, false);
        try Activated.expect(&window, rest);
        try testing.expectEqual(before, runs);
    }
}

test "a press whose rule moves the element from under the pointer holds until the release" {
    var runs: u32 = 0;
    for ([_][]const u8{ "position: relative; left: 120px", "transform: translateX(120px)", "margin-top: 100px", "pointer-events: none" }) |moved| {
        const sheet = try testing.allocator.print(".word:active, .button:active {{ background-color: #404040; {s} }}", .{moved});
        defer testing.allocator.free(sheet);
        for ([_]f32{ 30, 50 }) |y| {
            errdefer std.debug.print("{s} at {d}\n", .{ moved, y });
            var window: TestWindow = try .init(testing.allocator, testing.io, Activated, .{ .runs = &runs }, .{ .sheet = sheet });
            defer window.deinit();
            try window.frame();
            try Activated.button(&window, y, true);
            for (0..3) |_| {
                try window.frame();
                try testing.expect(showsActive(&window));
            }
            try testing.expect(!window.needsFrame());
            try Activated.button(&window, y, false);
            try window.frame();
            try testing.expect(!showsActive(&window));
        }
    }
}

/// A box of the class `card` around one of the class `word`, in a view of its own
/// where `has_view` says so, which goes once `has_word` is false.
const Leaving = struct {
    pub const Props = struct { has_word: *const bool, has_view: bool = false };

    pub fn render(_: *Leaving, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const card = ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .classes = classesOf(&.{"card"}) });
        defer ui.close(card);
        if (!props.has_word.*) return;
        if (props.has_view) _ = ui.mount(Word, .{}, .{}) else writeWord(ui);
    }

    const Word = struct {
        pub const Props = struct {};

        pub fn render(_: *Word, ui: *Ui, _: Word.Props) !void {
            writeWord(ui);
        }
    };

    fn writeWord(ui: *Ui) void {
        ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .classes = classesOf(&.{"word"}) }));
    }
};

test "a press that the window loses, or whose element goes, leaves nothing active" {
    const Ending = enum { release, leave };
    for ([_][]const u8{ ".card:active", ".word:active", ".card:active, .word:active" }) |selector| for ([_]bool{ false, true }) |has_view| for (std.enums.values(Ending)) |ending| for ([_]enum { stays, goes_before, goes_with, goes_after }{ .stays, .goes_before, .goes_with, .goes_after }) |word| {
        errdefer std.debug.print("{s}{s}, {t}, {t}\n", .{ selector, if (has_view) " in a view" else "", ending, word });
        const sheet = try testing.allocator.print("{s} {{ background-color: #404040 }}", .{selector});
        defer testing.allocator.free(sheet);
        var has_word = true;
        var window: TestWindow = try .init(testing.allocator, testing.io, Leaving, .{ .has_word = &has_word, .has_view = has_view }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try Activated.button(&window, 10, true);
        try window.frame();
        try testing.expect(showsActive(&window));
        if (word == .goes_before or word == .goes_with) {
            has_word = false;
            window.invalidate();
            if (word == .goes_before) try window.frame();
        }
        switch (ending) {
            .release => try Activated.button(&window, 10, false),
            .leave => try window.dispatch(.pointer_leave),
        }
        if (word == .goes_after) {
            has_word = false;
            window.invalidate();
        }
        try window.frame();
        try testing.expect(!showsActive(&window));
        try testing.expect(!window.needsFrame());
        // Nothing holds the press for the next element that comes there.
        has_word = true;
        window.invalidate();
        try window.frame();
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 10 } });
        try window.frame();
        try testing.expect(!showsActive(&window));
    };
}

test "a button pressed and let go of outside clicks nothing, and rests in the frame of the release" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Activated, .{ .runs = &runs }, .{ .sheet = Activated.sheet });
    defer window.deinit();
    const rest: [5]u24 = @splat(0x101010);
    try Activated.expect(&window, rest);
    const before = runs;
    // Past every element, on what takes no click, and past the window.
    for ([_]f32{ 150, 30, -20 }) |y| {
        try Activated.button(&window, 50, true);
        try Activated.expect(&window, .{ 0x202020, 0x101010, 0x404040, 0x101010, 0x505050 });
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = y } });
        try Activated.button(&window, y, false);
        try Activated.expect(&window, rest);
        try testing.expectEqual(before, runs);
    }
}

/// Whether a record of `window`, in a plane or not, has the background that a
/// press gives an element.
fn showsActive(window: *const TestWindow) bool {
    return for (window.core.scene.segments.items) |segment| {
        for (segment.records.items) |record| {
            if (std.meta.eql(record.color, geometry.Color.rgb(0x404040))) return true;
        }
    } else false;
}
