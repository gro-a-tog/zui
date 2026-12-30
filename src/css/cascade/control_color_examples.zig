//! Tests of the motions of `caret-color` and `accent-color` (css-ui-4
//! §caret-color, §widget-accent), which go with the custom properties.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Dial = @import("font_size_examples.zig").Dial;
const stepTo = @import("font_size_examples.zig").stepTo;
const Styles = @import("Styles.zig");
const Core = @import("../../Window.zig");
const Color = geometry.Color;

/// The two colors of the element named `id`, whose text is in `current`.
fn colorsOf(dial: *const Dial, id: Tape.Id, current: Color) Styles.ControlColors {
    const core = &dial.window.core;
    return core.styles.?.controlColorsOf(core, Core.root, examples.find(&dial.window, id), current);
}

fn isMoving(dial: *const Dial) bool {
    return dial.window.core.styles.?.isMovingCustoms();
}

const Way = struct { from: []const u8, to: []const u8, start: ?Color, half: ?Color, end: ?Color };

/// Each on an element whose text is blue.
const ways = [_]Way{
    .{ .from = "#000000", .to = "#ffa500", .start = .rgb(0x000000), .half = .rgb(0x805300), .end = .rgb(0xffa500) },
    .{ .from = "#ff000000", .to = "#0000ff", .start = .transparent, .half = .rgba(0x0000ff80), .end = .rgb(0x0000ff) },
    .{ .from = "currentcolor", .to = "#008000", .start = .rgb(0x0000ff), .half = .rgb(0x004080), .end = .rgb(0x008000) },
    .{ .from = "#008000", .to = "CurrentColor", .start = .rgb(0x008000), .half = .rgb(0x004080), .end = .rgb(0x0000ff) },
    .{ .from = "var(--ink)", .to = "#008000", .start = .rgb(0xff0000), .half = .rgb(0x804000), .end = .rgb(0x008000) },
};

test "a caret and an accent color move in a transition with no body run, and lay out nothing" {
    for (ways) |way| for ([_][]const u8{ "caret-color", "accent-color" }) |css| for ([_][]const u8{ css, "all", "opacity 9s, all" }) |name| {
        errdefer std.debug.print("{s} of {s}: {s}\n", .{ name, css, way.from });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ --ink: #ff0000; {s}: {s}; transition: {s} 1s linear }} .on {{ {s}: {s} }}", .{ css, way.from, name, css, way.to }));
        defer dial.window.deinit();
        const is_caret = css[0] == 'c';
        try dial.turn(true);
        for ([_]i96{ 0, 500, 1001 }, [_]?Color{ way.start, way.half, way.end }) |at, expected| {
            try dial.step(at);
            if (at != 0) try testing.expectEqual(0, dial.window.core.stats.views_rendered);
            try testing.expectEqual(0, dial.window.core.stats.layouts);
            // What is inside inherits it, on its own text.
            for ([_]Tape.Id{ .named("card"), .named("inner") }) |id| {
                const colors = colorsOf(&dial, id, .rgb(0x0000ff));
                try testing.expectEqual(expected, if (is_caret) colors.caret else colors.accent);
                try testing.expectEqual(null, if (is_caret) colors.accent else colors.caret);
            }
        }
        try testing.expect(!isMoving(&dial));
    };
}

test "a transition of a caret color that turns back starts from the color it shows" {
    var dial: Dial = .{};
    try dial.init(".card { caret-color: currentcolor; transition: caret-color 1s linear } .on { caret-color: #008000 }");
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try dial.turn(false);
    for ([_]i96{ 500, 750, 1001 }, [_]u24{ 0x004080, 0x0020bf, 0x0000ff }) |at, expected| {
        try dial.step(at);
        try testing.expectEqual(Color.rgb(expected), colorsOf(&dial, .named("card"), .rgb(0x0000ff)).caret.?);
    }
    try testing.expect(!isMoving(&dial));
}

test "a rule that gives an element a color and its first transition of one starts it from the color it showed (css-transitions-1 §starting)" {
    for ([_][]const u8{
        ".card { caret-color: #ff0000 } .on { caret-color: #0000ff; transition: caret-color 1s linear }",
        ".card { --ink: #ff0000 } .on { --ink: #0000ff; transition: --ink 1s linear } .card, .inner { caret-color: var(--ink) } @property --ink { syntax: '<color>'; inherits: true; initial-value: black }",
        ":root { caret-color: #ff0000 } .on { caret-color: #0000ff; transition: all 1s linear }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var dial: Dial = .{};
        try dial.init(sheet);
        defer dial.window.deinit();
        try dial.turn(true);
        for ([_]i96{ 0, 500, 1001 }, [_]u24{ 0xff0000, 0x800080, 0x0000ff }) |at, expected| {
            try dial.step(at);
            for ([_]Tape.Id{ .named("card"), .named("inner") }) |id| try testing.expectEqual(Color.rgb(expected), colorsOf(&dial, id, .rgb(0)).caret.?);
        }
    }
    // One that shows for the first time starts none.
    var dial: Dial = .{ .is_on = true };
    try dial.init(":root { caret-color: #ff0000 } .on { caret-color: #0000ff; transition: all 1s linear }");
    defer dial.window.deinit();
    try testing.expect(!isMoving(&dial));
}

test "`auto` moves into no color, and flips half way where the transition allows it (css-transitions-2 §transition-behavior)" {
    for ([_]bool{ false, true }) |is_allowed| for ([_][2][]const u8{ .{ "auto", "#008000" }, .{ "#008000", "auto" }, .{ "initial", "#008000" } }) |ends| {
        errdefer std.debug.print("{s} {}\n", .{ ends[0], is_allowed });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ caret-color: {s}; transition: all 1s linear {s} }} .on {{ caret-color: {s} }}", .{ ends[0], if (is_allowed) "allow-discrete" else "", ends[1] }));
        defer dial.window.deinit();
        const green: Color = .rgb(0x008000);
        const start: ?Color = if (ends[0][0] == '#') green else null;
        const end: ?Color = if (start == null) green else null;
        try dial.turn(true);
        try dial.step(400);
        try testing.expectEqual(if (is_allowed) start else end, colorsOf(&dial, .named("card"), .rgb(0)).caret);
        try testing.expectEqual(is_allowed, isMoving(&dial));
        try dial.step(600);
        try testing.expectEqual(end, colorsOf(&dial, .named("card"), .rgb(0)).caret);
    };
}

test "keyframes move a caret and an accent color, past their ends too, and flip `auto` half way (css-animations-1 §3)" {
    for ([_]struct { []const u8, []const u8, []const u8, ?Color }{
        .{ "from { caret-color: #000000 } to { caret-color: #ffa500 }", "-0.3s", "linear", .rgb(0x4d3200) },
        .{ "to { caret-color: #008000 }", "-0.5s", "linear", .rgb(0x800000 + 0x4000) },
        .{ "from { caret-color: inherit } to { caret-color: #008000 }", "-0.5s", "linear", .rgb(0x004080) },
        .{ "from { caret-color: currentcolor } to { caret-color: #008000 }", "-0.5s", "linear", .rgb(0x804000) },
        .{ "from { caret-color: currentcolor } to { caret-color: #008000 }", "-0.5s", "cubic-bezier(0, 3, 1, 3)", .rgb(0x00ff00) },
        .{ "from { caret-color: auto } to { caret-color: #008000 }", "-0.4s", "linear", null },
        .{ "from { caret-color: auto } to { caret-color: #008000 }", "-0.6s", "linear", .rgb(0x008000) },
        // One that is not valid gives the keyframe no value.
        .{ "from { caret-color: 4px } to { caret-color: #008000 }", "-0.5s", "linear", .rgb(0x804000) },
    }) |case| {
        const frames, const delay, const easing, const expected = case;
        errdefer std.debug.print("{s} {s}\n", .{ frames, easing });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ {s} }} .card {{ caret-color: #0000ff }} .inner {{ caret-color: #ff0000; animation: go 1s {s} {s} paused }}", .{ frames, easing, delay }));
        defer dial.window.deinit();
        const colors = colorsOf(&dial, .named("inner"), .rgb(0xff0000));
        try testing.expectEqual(expected, colors.caret);
    }
}

test "`auto` inside an element of a caret color takes none of it where another moves" {
    var dial: Dial = .{};
    try dial.init(".card { caret-color: #ff0000; transition: caret-color 1s linear } .on { caret-color: #0000ff } .inner { caret-color: auto }");
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try testing.expectEqual(Color.rgb(0x800080), colorsOf(&dial, .named("card"), .rgb(0)).caret.?);
    try testing.expectEqual(null, colorsOf(&dial, .named("inner"), .rgb(0)).caret);
}

/// Fifty cells, of which the props turn one on.
const Cells = struct {
    pub const Props = struct { on: *const ?usize };

    pub fn render(_: *Cells, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .classes = examples.classes(&.{"list"}) });
        defer ui.close(column);
        for (0..50) |i| {
            const is_on = props.on.* == i;
            ui.close(ui.open(.{ .id = .index(i), .classes = if (is_on) examples.classes(&.{ "cell", "on" }) else examples.classes(&.{"cell"}) }));
        }
    }
};

test "elements at rest under `transition: all` keep a caret and an accent color with no work, and a frame that moves one allocates nothing" {
    for ([_][]const u8{
        ".cell { height: 6px; accent-color: #ff0000; transition: all 1s linear } .on { accent-color: #0000ff }",
        ":root { caret-color: #ff0000 } .cell { height: 6px; transition: all 1s linear } .on { caret-color: currentcolor }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var on: ?usize = null;
        var window: TestWindow = try .init(failing.allocator(), testing.io, Cells, .{ .on = &on }, .{ .sheet = sheet });
        defer window.deinit();
        try window.frame();
        var ms: i96 = 0;
        for ([_]?usize{ 1, null, 2, null, 1, 1, null, null }, 0..) |cell, round| {
            try stepTo(&window, ms);
            const is_changed = on != cell;
            on = cell;
            window.invalidate();
            try window.frame();
            try testing.expectEqual(is_changed, window.core.styles.?.isMovingCustoms());
            const before = failing;
            for ([_]i96{ 400, 700, 900 }) |after| try stepTo(&window, ms + after);
            if (round >= 4) {
                try testing.expectEqual(before.allocations, failing.allocations);
                try testing.expectEqual(before.deallocations, failing.deallocations);
            }
            for ([_]i96{ 1100, 1200 }) |after| try stepTo(&window, ms + after);
            ms += 2000;
            try testing.expect(!window.core.styles.?.isMovingCustoms());
        }
    }
}

test "a hover works out no transition of an element whose custom properties stay" {
    for ([_][]const u8{ "all", "background-color" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        var buffer: [512]u8 = undefined;
        var on: ?usize = null;
        var window: TestWindow = try .init(testing.allocator, testing.io, Cells, .{ .on = &on }, .{
            .sheet = try std.mem.print(&buffer, "@property --ink {{ syntax: '<color>'; inherits: true; initial-value: black }} .list {{ width: 90px }} .cell {{ height: 6px; caret-color: #ff0000; transition: {s} 1s linear }} .list:hover .cell {{ background-color: #0000ff }}", .{name}),
        });
        defer window.deinit();
        try window.frame();
        const styles = window.core.styles.?;
        // A transition that names other properties leaves the sheet none to move.
        try testing.expectEqual(name[0] == 'a', styles.moves_customs);
        try testing.expectEqual(name[0] == 'a', styles.rules.features.contains(.moved_customs));
        const before = styles.stats;
        for ([_]f32{ 5, 500 }) |y| {
            try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = y } });
            try window.frame();
        }
        try testing.expectEqual(before.alone + 100, styles.stats.alone);
        try testing.expectEqual(before.looked, styles.stats.looked);
    }
}

test "a transition that comes back with a state starts from the color shown without it" {
    var on: ?usize = null;
    var window: TestWindow = try .init(testing.allocator, testing.io, Cells, .{ .on = &on }, .{ .sheet =
        \\.list { width: 90px; height: 400px }
        \\.cell { width: 90px; height: 6px; caret-color: #ff0000; transition: all 1s linear }
        \\.list:hover .cell { caret-color: #0000ff; transition: none }
        \\.list .cell:hover { caret-color: #008000; transition: all 1s linear }
    });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const styles = core.styles.?;
    // Below the cells, and then on the eighth.
    for ([_]f32{ 350, 45 }) |y| {
        try testing.expect(!styles.isMovingCustoms());
        try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = y } });
        try window.frame();
        try testing.expectEqual(Color.rgb(0x0000ff), styles.controlColorsOf(core, Core.root, examples.find(&window, .index(7)), .rgb(0)).caret.?);
    }
    try testing.expect(styles.isMovingCustoms());
}
