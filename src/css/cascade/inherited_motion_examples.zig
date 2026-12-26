//! Tests of the transition of an element that inherits what it moves, when an
//! element around it changes it, in the view of that element and in a view
//! mounted inside.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const hit = @import("../../hit.zig");
const visibility = @import("../../visibility.zig");
const Software = @import("../../software/Renderer.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const expectSamePicture = @import("motion_examples.zig").expectSamePicture;
const stepTo = @import("font_size_examples.zig").stepTo;
const Color = geometry.Color;

/// A card with two boxes inside it, one of them in a view of its own.
const Page = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const card = ui.open(.{ .classes = if (props.is_on.*) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}) });
        defer ui.close(card);
        box(ui);
        _ = ui.mount(Inner, .{}, .{ .id = .named("inner") });
    }

    fn box(ui: *Ui) void {
        const outer = ui.open(.{ .classes = examples.classes(&.{"box"}) });
        defer ui.close(outer);
        ui.write("text", .{});
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            box(ui);
        }
    };
};

/// How the card changes: by a rule of a pointer over the page, which restyles
/// it alone, or by a class that its body gives it.
const Change = enum { hover, class };

const Shown = struct {
    is_on: bool = false,
    window: TestWindow = undefined,

    fn init(shown: *Shown, sheet: []const u8) !void {
        shown.window = try .init(testing.allocator, testing.io, Page, .{ .is_on = &shown.is_on }, .{ .sheet = sheet });
        errdefer shown.window.deinit();
        try shown.window.frame();
    }

    fn turn(shown: *Shown, change: Change, is_on: bool) !void {
        switch (change) {
            .hover => try shown.window.dispatch(.{ .pointer_move = if (is_on) .{ .x = 150, .y = 90 } else .{ .x = 350, .y = 190 } }),
            .class => {
                shown.is_on = is_on;
                shown.window.invalidate();
            },
        }
        try shown.window.frame();
    }

    /// The text of each box.
    fn texts(shown: *const Shown) [2]struct { row: u32, node: u32 } {
        const page = &shown.window.core.views.items(.tape)[Core.root];
        const inner = &shown.window.core.views.items(.tape)[1];
        const of = struct {
            fn text(tape: *const Tape) u32 {
                return @intCast(std.mem.findScalar(Tape.Kind, tape.nodes.items(.kind), .text).?);
            }
        };
        return .{ .{ .row = Core.root, .node = of.text(page) }, .{ .row = 1, .node = of.text(inner) } };
    }

    fn expectVisible(shown: *const Shown, is_visible: bool) !void {
        for (shown.texts()) |text| try testing.expectEqual(is_visible, !visibility.isHiddenIn(&shown.window.core, text.row, text.node));
    }

    fn expectPointerEvents(shown: *const Shown, wanted: hit.PointerEvents) !void {
        const core = &shown.window.core;
        for (shown.texts()) |text| {
            const tape = &core.views.items(.tape)[text.row];
            try testing.expectEqual(wanted == .none, hit.isPassedOver(tape, text.node, hit.inheritedBy(core, text.row)));
        }
    }

    fn expectColor(shown: *const Shown, color: Color) !void {
        for (shown.texts()) |text| {
            const tape = &shown.window.core.views.items(.tape)[text.row];
            try testing.expectEqual(color, tape.texts.items[tape.nodes.items(.payload)[text.node]].color);
        }
    }

    fn expectShadow(shown: *const Shown, y: f32) !void {
        for (shown.texts()) |text| {
            const tape = &shown.window.core.views.items(.tape)[text.row];
            const list = tape.text_shadows.?.around(tape, text.node).list();
            try testing.expectApproxEqAbs(y, if (list.len == 0) 0 else list[0].offset.y, 0.01);
        }
    }
};

const size = ".page { width: 200px; height: 100px } .card { width: 100px; height: 80px } .box { width: 50px; height: 20px }\n";

test "an element whose transition moves visibility hides once its time is over when one around it hides, and shows as soon as that one does" {
    for ([_][]const u8{
        ".box { transition: all 1s linear }",
        ".box { transition: visibility 1s linear }",
        ".box { transition: visibility 1s linear; filter: blur(1px); opacity: 0.5 }",
    }) |moves| for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{s} by {t}\n", .{ moves, change });
        var shown: Shown = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, ".page:hover .card, .on { visibility: hidden }", moves });
        defer testing.allocator.free(sheet);
        try shown.init(sheet);
        defer shown.window.deinit();
        for ([_]i96{ 0, 4000 }) |start| {
            try shown.turn(change, true);
            try shown.expectVisible(true);
            try stepTo(&shown.window, start + 900);
            try shown.expectVisible(true);
            try stepTo(&shown.window, start + 1100);
            try shown.expectVisible(false);
            try testing.expect(!animation.isRunning(&shown.window.core.scene.animations));
            try stepTo(&shown.window, start + 2000);
            try shown.expectVisible(false);
            try shown.turn(change, false);
            try stepTo(&shown.window, start + 2016);
            try shown.expectVisible(true);
            try stepTo(&shown.window, start + 4000);
            try shown.expectVisible(true);
        }
    };
}

test "an element that hides goes back to visible when one around it does before its time is over" {
    for (std.enums.values(Change)) |change| {
        var shown: Shown = .{};
        try shown.init(size ++ ".page:hover .card, .on { visibility: hidden } .box { transition: visibility 1s linear }");
        defer shown.window.deinit();
        try shown.turn(change, true);
        try stepTo(&shown.window, 500);
        try shown.turn(change, false);
        try stepTo(&shown.window, 5000);
        try shown.expectVisible(true);
        try testing.expect(!animation.isRunning(&shown.window.core.scene.animations));
    }
}

test "a transition of visibility runs for its own time inside an element that moves its own" {
    for ([_]struct { []const u8, i96 }{
        .{ ".card { transition: visibility 2s linear } .box { transition: visibility 1s linear }", 1000 },
        .{ ".card { transition: visibility 1s linear } .box { transition: visibility 2s linear }", 2000 },
        // One with no transition follows the element around it.
        .{ ".card { transition: visibility 2s linear }", 2000 },
    }) |case| for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{s} by {t}\n", .{ case[0], change });
        var shown: Shown = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, ".page:hover .card, .on { visibility: hidden }", case[0] });
        defer testing.allocator.free(sheet);
        try shown.init(sheet);
        defer shown.window.deinit();
        try shown.turn(change, true);
        try stepTo(&shown.window, case[1] - 100);
        try shown.expectVisible(true);
        try stepTo(&shown.window, case[1] + 100);
        try shown.expectVisible(false);
        try stepTo(&shown.window, 3000);
        try shown.expectVisible(false);
        try testing.expect(!animation.isRunning(&shown.window.core.scene.animations));
        try shown.turn(change, false);
        try stepTo(&shown.window, 3016);
        try shown.expectVisible(true);
        try stepTo(&shown.window, 6000);
        try shown.expectVisible(true);
    };
}

test "a transition of pointer-events that allows it flips half way when an element around changes them, in a view mounted inside too" {
    for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("by {t}\n", .{change});
        var shown: Shown = .{};
        try shown.init(size ++ ".page:hover .card, .on { pointer-events: none } .box { transition: all 1s linear allow-discrete }");
        defer shown.window.deinit();
        for ([_]i96{ 0, 4000 }) |start| {
            try shown.turn(change, true);
            try stepTo(&shown.window, start + 400);
            try shown.expectPointerEvents(.auto);
            try stepTo(&shown.window, start + 600);
            try shown.expectPointerEvents(.none);
            try stepTo(&shown.window, start + 2000);
            try shown.expectPointerEvents(.none);
            try shown.turn(change, false);
            try stepTo(&shown.window, start + 2400);
            try shown.expectPointerEvents(.none);
            try stepTo(&shown.window, start + 4000);
            try shown.expectPointerEvents(.auto);
        }
    }
}

test "an element's transition moves the color and the shadow of its texts when one around it changes them" {
    for ([_][]const u8{
        ".box { transition: all 1s linear }",
        ".box { transition: color 1s linear, text-shadow 1s linear }",
        ".card, .box { transition: color 1s linear, text-shadow 1s linear }",
    }) |moves| for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{s} by {t}\n", .{ moves, change });
        var shown: Shown = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{
            size,
            ".card { color: #ff0000; text-shadow: 0 2px black } .page:hover .card, .on { color: #0000ff; text-shadow: 0 4px black }",
            moves,
        });
        defer testing.allocator.free(sheet);
        try shown.init(sheet);
        defer shown.window.deinit();
        try shown.turn(change, true);
        try shown.expectShadow(2);
        try shown.expectColor(.rgb(0xff0000));
        try stepTo(&shown.window, 500);
        try shown.expectShadow(3);
        try shown.expectColor(.rgb(0x800080));
        try stepTo(&shown.window, 1000);
        try shown.expectShadow(4);
        try shown.expectColor(.rgb(0x0000ff));
        try shown.turn(change, false);
        try stepTo(&shown.window, 1500);
        try shown.expectShadow(3);
        try shown.expectColor(.rgb(0x800080));
        try stepTo(&shown.window, 2500);
        try shown.expectShadow(2);
        try shown.expectColor(.rgb(0xff0000));
        try testing.expect(!animation.isRunning(&shown.window.core.scene.animations));
    };
}

test "a shadow that a transition or keyframes move reaches the texts of a view mounted inside the element" {
    var shown: Shown = .{};
    try shown.init(size ++ "@keyframes fall { from { text-shadow: 0 10px black } to { text-shadow: 0 20px black } } .card { text-shadow: 0 2px black; transition: text-shadow 1s linear } .page:hover .card { text-shadow: 0 4px black } .on { animation: fall 1s linear }");
    defer shown.window.deinit();
    try shown.turn(.hover, true);
    try shown.expectShadow(2);
    try stepTo(&shown.window, 500);
    try shown.expectShadow(3);
    try stepTo(&shown.window, 1000);
    try shown.expectShadow(4);
    try shown.turn(.class, true);
    try shown.expectShadow(10);
    try stepTo(&shown.window, 1500);
    try shown.expectShadow(15);
    try stepTo(&shown.window, 2100);
    try shown.expectShadow(4);
}

test "a shadow of the text that an element brings or takes away starts from none and ends there" {
    var shown: Shown = .{};
    try shown.init(size ++ ".page:hover .card { text-shadow: 0 4px black } .box { transition: text-shadow 1s linear }");
    defer shown.window.deinit();
    try shown.turn(.hover, true);
    try shown.expectShadow(0);
    try stepTo(&shown.window, 500);
    try shown.expectShadow(2);
    try stepTo(&shown.window, 1000);
    try shown.expectShadow(4);
    try shown.turn(.hover, false);
    try shown.expectShadow(4);
    try stepTo(&shown.window, 1500);
    try shown.expectShadow(2);
    try stepTo(&shown.window, 2000);
    try shown.expectShadow(0);
}

test "keyframes move a shadow that an element inherits after a delay, and hold it past the end of a transition" {
    const fall = size ++ "@keyframes fall { from { text-shadow: 0 10px black } to { text-shadow: 0 20px black } } .card { text-shadow: 0 2px black } ";
    var delayed: Shown = .{};
    try delayed.init(fall ++ ".box { animation: fall 1s linear 500ms }");
    defer delayed.window.deinit();
    for ([_][2]f32{ .{ 200, 2 }, .{ 400, 2 }, .{ 1000, 15 }, .{ 1600, 2 } }) |step| {
        try stepTo(&delayed.window, @trunc(step[0]));
        try delayed.expectShadow(step[1]);
    }
    var held: Shown = .{};
    try held.init(fall ++ ".page:hover .card { text-shadow: 0 4px black } .box { transition: text-shadow 2s linear; animation: fall 1s linear forwards }");
    defer held.window.deinit();
    try held.turn(.hover, true);
    for ([_][2]f32{ .{ 500, 15 }, .{ 1100, 20 }, .{ 2100, 20 }, .{ 2500, 20 } }) |step| {
        try stepTo(&held.window, @trunc(step[0]));
        try held.expectShadow(step[1]);
    }
}

test "an element whose keyframes of visibility are over or go hides and shows with the one around it" {
    for ([_][]const u8{ "", "both" }) |fill| for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{s} by {t}\n", .{ fill, change });
        var shown: Shown = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, "@keyframes hide { from { visibility: hidden } to { visibility: visible } } .page:hover .card, .on { visibility: hidden } .box { animation: hide 1s linear ", fill, " }" });
        defer testing.allocator.free(sheet);
        try shown.init(sheet);
        defer shown.window.deinit();
        try stepTo(&shown.window, 1200);
        try shown.expectVisible(true);
        try shown.turn(change, true);
        // Keyframes that hold their end win over what the element inherits.
        try shown.expectVisible(fill.len != 0);
        try shown.turn(change, false);
        try shown.expectVisible(true);
    };
}

/// A card with nothing inside but a view, whose root holds another view with
/// a text for its root.
const Nest = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Nest, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const card = ui.open(.{ .classes = if (props.is_on.*) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}) });
        defer ui.close(card);
        const holder = ui.open(.{ .classes = examples.classes(&.{"holder"}) });
        defer ui.close(holder);
        _ = ui.mount(Middle, .{}, .{});
    }

    const Middle = struct {
        pub const Props = struct {};

        pub fn render(_: *Middle, ui: *Ui, _: Middle.Props) !void {
            const middle = ui.open(.{ .classes = examples.classes(&.{"middle"}) });
            defer ui.close(middle);
            ui.write("one", .{});
            _ = ui.mount(Leaf, .{}, .{});
        }
    };

    const Leaf = struct {
        pub const Props = struct {};

        pub fn render(_: *Leaf, ui: *Ui, _: Leaf.Props) !void {
            const leaf = ui.open(.{ .classes = examples.classes(&.{"leaf"}) });
            defer ui.close(leaf);
            ui.write("two", .{});
        }
    };

    /// The colors of the two texts.
    fn colors(window: *const TestWindow) [2]Color {
        const tapes = window.core.views.items(.tape);
        return .{ tapes[1].texts.items[0].color, tapes[2].texts.items[0].color };
    }
};

test "a color that moves reaches the texts of the views mounted inside the element that inherit it" {
    const red: Color = .rgb(0xff0000);
    const half: Color = .rgb(0x800080);
    const blue: Color = .rgb(0x0000ff);
    const green: Color = .rgb(0x00ff00);
    const Case = struct { sheet: []const u8, start: [2]Color, middle: [2]Color, end: [2]Color, back: [2]Color };
    for ([_]Case{
        .{ .sheet = ".card { transition: color 1s linear }", .start = @splat(red), .middle = @splat(half), .end = @splat(blue), .back = @splat(half) },
        // An element between that sets a color keeps it, the one it had too.
        .{ .sheet = ".card { transition: color 1s linear } .holder { color: red }", .start = @splat(red), .middle = @splat(red), .end = @splat(red), .back = @splat(red) },
        .{ .sheet = ".card { transition: color 1s linear } .middle { color: blue }", .start = @splat(blue), .middle = @splat(blue), .end = @splat(blue), .back = @splat(blue) },
        .{ .sheet = ".card { transition: color 1s linear } .leaf { color: #00ff00 }", .start = .{ red, green }, .middle = .{ half, green }, .end = .{ blue, green }, .back = .{ half, green } },
        .{ .sheet = ".card { transition: color 1s linear } .leaf, .middle { color: blue } .middle, .leaf { color: inherit }", .start = @splat(red), .middle = @splat(half), .end = @splat(blue), .back = @splat(half) },
        // One that moves its own takes its own time.
        .{ .sheet = ".card { transition: color 1s linear } .leaf { transition: color 2s linear }", .start = @splat(red), .middle = .{ half, .rgb(0xbf0040) }, .end = .{ blue, half }, .back = .{ half, .rgb(0xbf0040) } },
        .{ .sheet = ".card { transition: color 2s linear } .middle { transition: color 1s linear }", .start = @splat(red), .middle = @splat(half), .end = @splat(blue), .back = @splat(half) },
        // Keyframes that end leave the color of the card.
        .{ .sheet = "@keyframes turn { from { color: #000000 } to { color: #00ff00 } } .on, .page:hover .card { animation: turn 1s linear }", .start = @splat(.rgb(0x000000)), .middle = @splat(.rgb(0x008000)), .end = @splat(blue), .back = @splat(red) },
    }) |case| for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{s} by {t}\n", .{ case.sheet, change });
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, ".card { color: red } .page:hover .card, .on { color: blue }\n", case.sheet });
        defer testing.allocator.free(sheet);
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Nest, .{ .is_on = &is_on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for ([_]bool{ true, false }) |turn| {
            switch (change) {
                .hover => try window.dispatch(.{ .pointer_move = if (turn) .{ .x = 150, .y = 90 } else .{ .x = 350, .y = 190 } }),
                .class => {
                    is_on = turn;
                    window.invalidate();
                },
            }
            try window.frame();
            if (!turn) break;
            try testing.expectEqual(case.start, Nest.colors(&window));
            try stepTo(&window, 500);
            try testing.expectEqual(case.middle, Nest.colors(&window));
            // A view that runs again shows the color where it is.
            for ([_]u32{ 1, 2 }) |row| window.core.invalidate(row);
            try window.frame();
            try testing.expectEqual(case.middle, Nest.colors(&window));
            try stepTo(&window, 1000);
            try testing.expectEqual(case.end, Nest.colors(&window));
        }
        try stepTo(&window, 1500);
        try testing.expectEqual(case.back, Nest.colors(&window));
        try stepTo(&window, 5000);
        try testing.expect(!animation.isRunning(&window.core.scene.animations));
        for (window.core.views.items(.tape)[1..], 1..) |*tape, row| {
            const declared = window.core.groups.get(window.core.styles.?.groupOf(@intCast(row), 0).?).color;
            try testing.expectEqual(declared, tape.texts.items[0].color);
        }
        // The next take-in lets go of the views.
        window.invalidate();
        try window.frame();
        try testing.expectEqual(0, window.core.scene.animations.colored.count());
    };
}

test "a step of a color that moves draws the texts of a mounted view from its damage, and paints no view and allocates nothing" {
    const sheet = size ++ ".card { color: #ff0000; transition: color 1s linear } .page:hover .card { color: #0000ff }";
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Nest, .{ .is_on = &is_on }, .{ .sheet = sheet, .has_damage = true, .size = .{ .w = 240, .h = 120 } });
    defer window.deinit();
    const core = &window.core;
    var partial: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
    defer partial.deinit();
    var whole: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
    defer whole.deinit();
    try expectSamePicture(&window, &partial, &whole);
    try window.dispatch(.{ .pointer_move = .{ .x = 150, .y = 90 } });
    try expectSamePicture(&window, &partial, &whole);
    for (1..10) |step| {
        const allocations = failing.allocations;
        try window.runTimers(.fromNanoseconds(@as(i96, step) * 100 * std.time.ns_per_ms));
        try window.runFrameTimers();
        try expectSamePicture(&window, &partial, &whole);
        try testing.expectEqual(0, core.stats.segments_painted);
        const shown = Nest.colors(&window);
        for (shown, core.views.items(.tape)[1..], core.views.items(.segment)[1..]) |color, *tape, segment| {
            try testing.expectEqual(shown[0], color);
            try testing.expectEqual(color, core.scene.segments.items[segment].records.items[tape.texts.items[0].first_record].color);
        }
        if (step > 2) try testing.expectEqual(allocations, failing.allocations);
    }
}

test "a color that moves around a mounted view stays out of an element that sets its own, wherever a weaker rule stands" {
    for ([_][]const u8{
        ".box { color: #00ff00 } * { color: inherit }",
        ".card * { color: inherit } .box.box.box { color: #00ff00 }",
    }) |sets| {
        errdefer std.debug.print("{s}\n", .{sets});
        var shown: Shown = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, ".card { color: #ff0000; transition: color 1s linear } .page:hover .card { color: #0000ff }", sets });
        defer testing.allocator.free(sheet);
        try shown.init(sheet);
        defer shown.window.deinit();
        const green: Color = .rgb(0x00ff00);
        try shown.expectColor(green);
        try shown.turn(.hover, true);
        for ([_]i96{ 500, 1500 }) |at| {
            try stepTo(&shown.window, at);
            try shown.expectColor(green);
        }
    }
}

test "a color that moves shows on the texts and icons that a plane or a filter holds" {
    const plane = ".box { transform: translateX(2px) }";
    const filter = ".box { filter: blur(1px) }";
    for ([_][]const u8{
        ".card { transition: color 1s linear }",
        ".box { transition: color 1s linear }",
    }) |moves| for ([_][]const u8{ plane, filter, plane ++ filter }) |holds| {
        errdefer std.debug.print("{s} {s}\n", .{ moves, holds });
        var shown: Shown = .{};
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, ".card { color: #ff0000 } .page:hover .card { color: #0000ff }", moves, holds });
        defer testing.allocator.free(sheet);
        try shown.init(sheet);
        defer shown.window.deinit();
        for ([_]i96{ 0, 1500 }, [_]bool{ true, false }) |start, is_on| {
            try shown.turn(.hover, is_on);
            try stepTo(&shown.window, start + 500);
            try expectGlyphs(&shown.window, .rgb(0x800080), 1);
            try testing.expectEqual(0, shown.window.core.stats.views_rendered);
            try stepTo(&shown.window, start + 1500);
            try expectGlyphs(&shown.window, if (is_on) .rgb(0x0000ff) else .rgb(0xff0000), 0);
        }
    };
}

/// Expects `color` of every glyph that the scene of `window` holds, each
/// channel within `tolerance`.
fn expectGlyphs(window: *const TestWindow, color: Color, tolerance: u8) !void {
    var count: usize = 0;
    for (window.core.scene.segments.items) |segment| for (segment.records.items) |record| {
        if (record.kind != .glyph) continue;
        count += 1;
        for ([_][2]u8{ .{ color.r, record.color.r }, .{ color.g, record.color.g }, .{ color.b, record.color.b } }) |pair| {
            if (@max(pair[0], pair[1]) - @min(pair[0], pair[1]) > tolerance) return testing.expectEqual(color, record.color);
        }
    };
    try testing.expectEqual(8, count);
}
