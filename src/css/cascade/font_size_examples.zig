//! Tests of the motions of `font-size`.

const std = @import("std");
const testing = std.testing;
const Color = @import("../../geometry.zig").Color;
const Tape = @import("../../Tape.zig");
const style = @import("../../style.zig");
const Ui = @import("../../Ui.zig");
const Harness = @import("../../testing.zig").Harness;
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Style = @import("Style.zig");

/// A card whose class the props turn on, with a box and a text inside.
pub const Card = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        const card = ui.open(.{ .id = .named("card"), .classes = if (props.is_on.*) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}) });
        defer ui.close(card);
        const inner = ui.open(.{ .id = .named("inner"), .classes = examples.classes(&.{"inner"}) });
        defer ui.close(inner);
        ui.write("card", .{});
    }
};

/// As many of two bars as `shown` says, each of whose class the props turn on.
const Pair = struct {
    pub const Props = struct { on: *const [2]bool, shown: *const usize };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        const row = ui.open(.{});
        defer ui.close(row);
        for ([_]Tape.Id{ .named("a"), .named("b") }, props.on, 0..) |id, is_on, i| {
            if (i < props.shown.*) ui.close(ui.open(.{ .id = id, .classes = if (is_on) examples.classes(&.{ "bar", "on" }) else examples.classes(&.{"bar"}) }));
        }
    }
};

/// Draws the frame of `window` `ms` milliseconds after it opened.
pub fn stepTo(window: *TestWindow, ms: i96) !void {
    try window.runTimers(.fromNanoseconds(ms * std.time.ns_per_ms));
    try window.runFrameTimers();
    try window.frame();
}

/// A window over a `Card`, with a sheet.
pub const Dial = struct {
    is_on: bool = false,
    window: TestWindow = undefined,

    pub fn init(dial: *Dial, sheet: []const u8) !void {
        dial.window = try .init(testing.allocator, testing.io, Card, .{ .is_on = &dial.is_on }, .{ .sheet = sheet });
        errdefer dial.window.deinit();
        try dial.window.frame();
    }

    /// Turns the class on or off and draws the frame that shows it.
    pub fn turn(dial: *Dial, is_on: bool) !void {
        dial.is_on = is_on;
        dial.window.invalidate();
        try dial.window.frame();
    }

    /// Draws the frame `ms` milliseconds after the window opened.
    pub fn step(dial: *Dial, ms: i96) !void {
        try stepTo(&dial.window, ms);
    }

    fn expect(dial: *Dial, size: f32, card: f32, inner: f32) !void {
        try testing.expectApproxEqAbs(size, examples.inherited(&dial.window, .named("card")).size, 0.01);
        try testing.expectApproxEqAbs(card, examples.rect(&dial.window, .named("card")).w, 0.01);
        try testing.expectApproxEqAbs(inner, examples.rect(&dial.window, .named("inner")).w, 0.01);
    }
};

test "a transition of font-size moves the em of an element and of what is inside it with no body run (css-transitions-1 §3)" {
    for ([_][]const u8{ "font-size", "all", "font", "opacity 9s, font-size" }) |name| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ font-size: 10px; width: 10em; padding: 0; transition: {s} 1s linear }}
            \\.on {{ font-size: 20px }}
            \\.inner {{ width: 2em; height: 10px }}
        , .{name}));
        defer dial.window.deinit();
        try dial.expect(10, 100, 20);
        try dial.turn(true);
        try dial.expect(10, 100, 20);
        try dial.step(250);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try dial.expect(12.5, 125, 25);
        try dial.step(500);
        try dial.expect(15, 150, 30);
        // Back to where it came from, it takes as long as it went
        // (css-transitions-1 §reversing).
        try dial.turn(false);
        try dial.step(750);
        try dial.expect(12.5, 125, 25);
        try dial.step(1001);
        try dial.expect(10, 100, 20);
        try testing.expect(!dial.window.core.styles.?.isMovingCustoms());
    }
}

test "a font size that an easing takes past its end stops at none" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { font-size: 10px; width: 10em; padding: 0; transition: font-size 1s cubic-bezier(0, 2, 1, 2) }
        \\.on { font-size: 0px }
        \\.inner { width: 2em; height: 10px }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try dial.expect(0, 0, 0);
    try dial.step(1000);
    try dial.expect(0, 0, 0);
}

test "a frame that moves a font size alone takes in no transition" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { font-size: 10px; width: 10em; padding: 0; transition: font-size 1s linear }
        \\.on { font-size: 20px }
        \\.inner { width: 2em; height: 10px }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    dial.window.core.scene.animations.stats = .{};
    try dial.step(500);
    try dial.expect(15, 150, 30);
    try testing.expectEqual(0, dial.window.core.scene.animations.stats.elements);
}

test "a length in em that a transition moves goes to what the end size makes it, beside the size" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { font-size: 10px; width: 10em; transition: all 1s linear }
        \\.on { font-size: 20px; width: 20em }
        \\.inner { width: 2em; height: 10px }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try dial.expect(15, 250, 30);
    try dial.step(1000);
    try dial.expect(20, 400, 40);
}

test "keyframes move the font size through what each needs, over the element's own (css-animations-1 §3)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grow { 50% { font-size: 2em } to { font-size: calc(var(--to) * 1px) } }
        \\.card { --to: 60; font-size: 10px; width: 10em }
        \\.on { animation: grow 4s linear }
        \\.inner { width: 2em; height: 10px }
    );
    defer dial.window.deinit();
    // The size that the root of the window hands down.
    const around = (style.Inherited.Resolved{}).size;
    try dial.expect(10, 100, 20);
    try dial.turn(true);
    try dial.expect(10, 100, 20);
    try dial.step(1000);
    try dial.expect((10 + 2 * around) / 2.0, 5 * (10 + 2 * around), 10 + 2 * around);
    try dial.step(3000);
    try dial.expect((60 + 2 * around) / 2.0, 5 * (60 + 2 * around), 60 + 2 * around);
    try dial.step(4001);
    try dial.expect(10, 100, 20);
    try testing.expect(!dial.window.core.styles.?.isMovingCustoms());
}

test "an important font size holds against an animation and not against a transition (css-cascade-5 §cascade-sort)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grow { from, to { font-size: 50px } }
        \\.card { font-size: 10px !important; width: 10em; transition: font-size 1s linear; animation: grow 4s }
        \\.card.on { font-size: 20px !important }
        \\.inner { font-size: 5px; animation: grow 4s; width: 2em; height: 10px }
    );
    defer dial.window.deinit();
    try dial.expect(10, 100, 100);
    try dial.turn(true);
    try dial.step(500);
    try dial.expect(15, 150, 100);
}

test "a font size that the transition of an element around it carries starts no transition of its own (css-transitions-1 §3)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { font-size: 10px; width: 10em; transition: all 1s linear }
        \\.on { font-size: 20px }
        \\.inner { font-size: 2em; width: 1em; height: 10px; transition: font-size 1s linear }
    );
    defer dial.window.deinit();
    try dial.expect(10, 100, 20);
    try dial.turn(true);
    try dial.expect(10, 100, 20);
    for ([_]f32{ 0.25, 0.5, 0.75, 1 }) |at| {
        try dial.step(@intFromFloat(at * 1000));
        try dial.expect(10 + 10 * at, 100 + 100 * at, 20 + 20 * at);
    }
    try dial.step(1100);
    try dial.expect(20, 200, 40);
    try testing.expect(!dial.window.core.styles.?.isMovingCustoms());
}

test "a sheet that moves no font size forgets those that the sheet before it moved" {
    const sheet =
        \\.card { font-size: 10px; width: 10em; transition: font-size 1s linear }
        \\.on { font-size: 20px }
        \\.inner { width: 2em; height: 10px }
    ;
    var dial: Dial = .{};
    try dial.init(sheet);
    defer dial.window.deinit();
    const motions = &dial.window.core.styles.?.custom_motions;
    try testing.expectEqual(1, motions.sizes.count());
    try dial.turn(true);
    try dial.step(500);
    try dial.expect(15, 150, 30);
    try testing.expectEqual(1, motions.under_way);
    try dial.window.setSheet(".card { font-size: 10px; width: 10em } .inner { width: 2em; height: 10px }", null);
    try dial.window.frame();
    try dial.expect(10, 100, 20);
    try testing.expectEqual(0, motions.sizes.count());
    try testing.expectEqual(0, motions.under_way);
}

test "a sheet that moves no font size asks nothing of an element, and one that moves every property does where it sets one" {
    for ([_]struct { []const u8, bool }{
        .{ ".card { transition: width 1s; font-size: 10px }", false },
        .{ ".card { transition: all 1s; width: 10px }", false },
        .{ ".card { transition: all 1s; font-size: 10px }", true },
        .{ ".card { transition-duration: 1s; font: 10px serif }", true },
        .{ ".card { transition: font-size 1s }", true },
        .{ "@keyframes grow { to { width: 10px } } .card { animation: grow 1s; font-size: 10px }", false },
        .{ "@keyframes grow { to { font: 10px serif } } .card { animation: grow 1s }", true },
    }) |case| {
        var dial: Dial = .{};
        try dial.init(case[0]);
        defer dial.window.deinit();
        try testing.expectEqual(case[1], dial.window.core.styles.?.rules.features.contains(.font_sizes));
    }
}

test "of two elements with the same rules, each shows the size of its own transition, which ends with its element" {
    var on: [2]bool = @splat(false);
    var shown: usize = 2;
    var window: TestWindow = try .init(testing.allocator, testing.io, Pair, .{ .on = &on, .shown = &shown }, .{ .sheet =
        \\.bar { font-size: 10px; width: 10em; height: 10px; transition: font-size 1s linear }
        \\.on { font-size: 20px }
    });
    defer window.deinit();
    const motions = &window.core.styles.?.custom_motions;
    try window.frame();
    for ([_]struct { i96, [2]bool, [2]f32 }{
        .{ 0, .{ true, false }, .{ 100, 100 } },
        .{ 500, .{ true, true }, .{ 150, 100 } },
        .{ 750, .{ true, true }, .{ 175, 125 } },
    }) |moment| {
        try stepTo(&window, moment[0]);
        on = moment[1];
        window.invalidate();
        try window.frame();
        try testing.expectApproxEqAbs(moment[2][0], examples.rect(&window, .named("a")).w, 0.01);
        try testing.expectApproxEqAbs(moment[2][1], examples.rect(&window, .named("b")).w, 0.01);
    }
    try testing.expectEqual(2, motions.under_way);
    shown = 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, motions.under_way);
    try testing.expectEqual(1, motions.sizes.count());
}

test "a state moves the font size with no body run, and a look goes over the size under way" {
    var on: [2]bool = @splat(false);
    const shown: usize = 1;
    var window: TestWindow = try .init(testing.allocator, testing.io, Pair, .{ .on = &on, .shown = &shown }, .{ .sheet =
        \\.bar { font-size: 10px; width: 10em; height: 10px; background-color: #0000ff; transition: font-size 1s linear }
        \\.bar:hover { font-size: 20px }
        \\.on { font-size: 40px }
        \\.on:hover { font-size: 40px; background-color: #ff0000 }
    });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try window.frame();
    try testing.expectEqual(100, examples.rect(&window, .named("a")).w);
    try stepTo(&window, 500);
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(150, examples.rect(&window, .named("a")).w);
    on[0] = true;
    window.invalidate();
    try window.frame();
    try stepTo(&window, 1000);
    try testing.expectApproxEqAbs(275, examples.rect(&window, .named("a")).w, 0.01);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectApproxEqAbs(275, records[0].rect.w, 0.01);
    try testing.expectEqual(Color.rgb(0xff0000), records[0].color);
    // Out of the state, the element shows none of its look in the same frame.
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 200 } });
    try window.frame();
    const left = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(left);
    try testing.expectApproxEqAbs(275, left[0].rect.w, 0.01);
    try testing.expectEqual(Color.rgb(0x0000ff), left[0].color);
}

test "a motion that the rule of a state declares ends with the state" {
    for ([_][]const u8{ "font-size: 30px", "shape-outside: circle(50px)" }) |moved| {
        for ([_][]const u8{ "transition: all 1s linear", "animation: move 1s linear infinite" }) |motion| {
            errdefer std.debug.print("{s}; {s}\n", .{ moved, motion });
            const is_transition = std.mem.startsWith(u8, motion, "transition");
            var buffer: [512]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer,
                \\@keyframes move {{ to {{ {s} }} }}
                \\.card {{ float: left; font-size: 10px; width: 100px; height: 10px; shape-outside: circle(10px) }}
                \\.card:hover {{ {s}; {s} }}
            , .{ moved, if (is_transition) moved else "", motion }));
            defer dial.window.deinit();
            const styles = dial.window.core.styles.?;
            try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
            try dial.window.frame();
            try dial.step(500);
            try testing.expect(styles.isMovingCustoms());
            try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 400 } });
            try dial.window.frame();
            try testing.expectEqual(0, dial.window.core.stats.views_rendered);
            try testing.expect(!styles.isMovingCustoms());
            try testing.expectEqual(10, examples.inherited(&dial.window, .named("card")).size);
            const motions = &styles.custom_motions;
            try testing.expectEqual(0, motions.sizes.count() + motions.shapes.count() + motions.animated.items.len);
        }
    }
}

test "keyframes that declare a custom property and a font size step both once a frame" {
    var dial: Dial = .{};
    try dial.init(
        \\@property --w { syntax: "<length>"; inherits: true; initial-value: 0px }
        \\@keyframes grow { to { --w: 100px; font: 20px serif } }
        \\.card { --w: 20px; font-size: 10px; width: 10em }
        \\.on { animation: grow 1s linear }
        \\.inner { width: var(--w); height: 10px }
    );
    defer dial.window.deinit();
    try dial.expect(10, 100, 20);
    try dial.turn(true);
    try dial.step(500);
    try dial.expect(15, 150, 60);
    try testing.expectEqual(1, dial.window.core.styles.?.custom_motions.animated.items.len);
    try dial.step(1001);
    try dial.expect(10, 100, 20);
}

test "a font size that reads a custom property in a transition goes along with it" {
    var dial: Dial = .{};
    try dial.init(
        \\@property --size { syntax: "<length>"; inherits: true; initial-value: 0px }
        \\.card { --size: 10px; font-size: var(--size); width: 10em; transition: all 1s linear }
        \\.on { --size: 20px }
        \\.inner { width: 2em; height: 10px }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    for ([_]f32{ 0.25, 0.5, 1 }) |at| {
        try dial.step(@intFromFloat(at * 1000));
        try testing.expectApproxEqAbs(10 + 10 * at, examples.inherited(&dial.window, .named("card")).size, 0.01);
    }
    try dial.step(1100);
    try testing.expect(!dial.window.core.styles.?.isMovingCustoms());
}

test "a transition that comes with a change of the size starts from what zoom multiplied once" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { zoom: 2; font-size: 10px; width: 10em }
        \\.inner { width: 1em; height: 10px }
        \\.on { font-size: 20px; transition: font-size 1s linear }
    );
    defer dial.window.deinit();
    dial.window.core.allowKeep(0);
    try dial.turn(true);
    try dial.expect(20, 200, 20);
    try dial.step(500);
    try dial.expect(30, 300, 30);
}

test "zoom multiplies the size under way, and the root's moves what rem measures" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { zoom: 2; font-size: 10px; width: 10em; transition: font-size 1s linear }
        \\.on { font-size: 20px }
        \\.inner { width: 2rem; height: 10px }
    );
    defer dial.window.deinit();
    try dial.expect(20, 200, 40);
    try dial.turn(true);
    try dial.step(500);
    try dial.expect(30, 300, 60);
}

test "a font size of a keyframe adds to the one under it, and an animation goes over those before it (css-animations-2 §animation-composition)" {
    for ([_]struct { []const u8, []const u8, f32 }{
        .{ "from { font-size: 20px } to { font-size: 40px }", "animation-composition: add", 40 },
        .{ "from { font-size: 20px } to { font-size: 40px; animation-composition: accumulate }", "", 35 },
        .{ "from { font-size: 20px; animation-composition: replace } to { font-size: 40px }", "animation-composition: add", 35 },
        .{ "to { font-size: 40px }", "animation: base 1s linear -0.5s paused, grow 1s linear -0.5s paused", 35 },
    }) |case| {
        errdefer std.debug.print("{s} | {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes base {{ from, to {{ font-size: 30px }} }}
            \\@keyframes grow {{ {s} }}
            \\.card {{ font-size: 10px; width: 1em; animation: grow 1s linear -0.5s paused; {s} }}
            \\.inner {{ width: 1em }}
        , .{ case[0], case[1] }));
        defer dial.window.deinit();
        try dial.expect(case[2], case[2], case[2]);
    }
}

test "a font size of a keyframe that is a CSS-wide keyword takes what the keyword names (css-cascade-5 §defaulting-keywords)" {
    for ([_]struct { []const u8, f32 }{
        .{ "initial", Style.initial.font_size.? },
        .{ "inherit", (style.Inherited.Resolved{}).size },
        .{ "revert-layer", 10 },
        .{ "var(--none)", (style.Inherited.Resolved{}).size },
        .{ "bogus", 10 },
    }) |case| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes hold {{ from, to {{ font-size: {s} }} }}
            \\.card {{ font-size: 10px; animation: hold 1s; width: 100px }}
            \\.inner {{ width: 2em; height: 10px }}
        , .{case[0]}));
        defer dial.window.deinit();
        try dial.expect(case[1], 100, 2 * case[1]);
    }
}

/// A tab whose `:open` state a click turns on and off, with a box after it
/// that only the open one has.
const Tab = struct {
    is_open: bool = false,

    pub const Props = struct {};

    pub fn render(tab: *Tab, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill });
        defer ui.close(page);
        if (tab.is_open) ui.close(ui.open(.{ .id = .named("mark") }));
        const box = ui.open(.{ .id = .named("tab"), .classes = examples.classes(&.{"tab"}), .states = .init(.{ .open = tab.is_open }), .clickable = true });
        if (ui.wasClicked(box)) tab.is_open = !tab.is_open;
        ui.close(box);
    }
};

test "a rule that gives an element a font size and its first transition of one starts it from the size the element showed (css-transitions-1 §starting)" {
    // A state that no body reads, and a click whose body moves the element to
    // another place among the elements.
    for ([_][]const u8{
        ".tab { font-size: 10px; width: 10em; height: 10px } .tab:hover { font-size: 20px; transition: font-size 1s linear }",
        ".tab { font-size: 10px; width: 10em; height: 10px } .tab:open { font-size: 20px; transition: font-size 1s linear }",
    }, 0..) |sheet, i| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Tab, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        if (i == 0) try driver.hover(.{ .id = .named("tab") }) else try driver.click(.{ .id = .named("tab") });
        try harness.advance(.zero);
        for ([_]f32{ 125, 150, 175, 200 }) |width| {
            try harness.advance(.fromMilliseconds(250));
            try testing.expectApproxEqAbs(width, (try driver.find(.{ .id = .named("tab") })).rect.w, 0.01);
        }
    }
}

test "an element that shows for the first time starts no transition of its font size (css-transitions-1 §starting)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Tab, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\* { font-size: 10px } #mark { font-size: 20px; width: 10em; height: 10px; transition: font-size 1s linear }
        \\.tab { width: 100px; height: 10px }
    });
    try driver.click(.{ .id = .named("tab") });
    try harness.advance(.zero);
    try testing.expectEqual(200, (try driver.find(.{ .id = .named("mark") })).rect.w);

    // One that a sheet hid made no box either.
    const hidden = try harness.openWindow(Tab, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.tab { display: none; font-size: 10px; width: 10em; height: 10px }
        \\#page:hover .tab { display: block; font-size: 20px; transition: font-size 1s linear }
    });
    try hidden.hover(.{ .id = .named("page") });
    try harness.advance(.zero);
    try testing.expectEqual(200, (try hidden.find(.{ .id = .named("tab") })).rect.w);
}
