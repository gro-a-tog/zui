//! Tests of the motions of the lines in the gaps of a container.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const examples = @import("examples.zig");
const Dial = @import("font_size_examples.zig").Dial;
const Color = geometry.Color;
const Rules = style.gap_rules.Rules;

const blue: Color = .rgb(0x0000ff);

/// The lines that the card of `dial` shows in its gaps.
fn linesOf(dial: *const Dial) !*const Rules {
    const tape = &dial.window.core.views.items(.tape)[Core.root];
    for (tape.rare_layouts.items) |*record| {
        const lengths = tape.lengthsOf(record) orelse continue;
        if (lengths.gap_rules) |rules| return rules;
    }
    return error.TestExpectedLines;
}

fn isMoving(dial: *const Dial) bool {
    return dial.window.core.styles.?.isMovingCustoms();
}

fn expectWidths(dial: *const Dial, expected: []const f32) !void {
    const shown = (try linesOf(dial)).row.widths.leading;
    errdefer std.debug.print("{any}\n", .{shown});
    try testing.expectEqual(expected.len, shown.len);
    for (expected, shown) |wanted, width| try testing.expectApproxEqAbs(wanted, width, 0.01);
}

test "a transition moves the widths, the colors and the insets of lines with no body run, css-gaps-1 §4.7" {
    for ([_][]const u8{ "all", "row-rule, RULE-inset", "row-rule-width, rule-color, row-rule-inset-cap" }) |names| {
        errdefer std.debug.print("{s}\n", .{names});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ display: grid; row-rule: 10px solid red; row-rule-inset-cap: 4px 10%; transition: 1s linear; transition-property: {s} }}
            \\.on {{ row-rule-width: 20px, 40px; row-rule-color: blue; row-rule-inset-cap: 8px 30% }}
        , .{names}));
        defer dial.window.deinit();
        try dial.turn(true);
        try expectWidths(&dial, &.{ 10, 10 });
        try dial.step(500);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectWidths(&dial, &.{ 15, 25 });
        const row = &(try linesOf(&dial)).row;
        try testing.expectEqualDeep(&[_]?Color{Color.rgb(0x800080)}, row.colors.leading);
        try testing.expectApproxEqAbs(6, row.insets.cap_start.distance.distance.px, 0.01);
        try testing.expectApproxEqAbs(0.2, row.insets.cap_end.distance.distance.percent, 0.001);
        try dial.step(1001);
        try expectWidths(&dial, &.{ 20, 40 });
        try testing.expect(!isMoving(&dial));
    }
}

test "the width of a line that moves is a whole number of device pixels (css-values-4 §snap-a-length-as-a-border-width)" {
    for ([_][]const u8{
        ".card { transition: row-rule-width 1s linear } .on { row-rule-width: 4px }",
        "@keyframes grow { to { row-rule-width: 4px } } .on { animation: grow 1s linear }",
    }) |moves| {
        errdefer std.debug.print("{s}\n", .{moves});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ display: grid; row-rule: 1px solid red }} {s}", .{moves}));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(500);
        try expectWidths(&dial, &.{2});
        try dial.step(750);
        try expectWidths(&dial, &.{3});
    }
}

test "an inset of a line moves between functions as between what they come to (css-values-4 §combine-math)" {
    for ([_][]const u8{
        ".card { transition: row-rule-inset 1s linear } .on { row-rule-inset-cap: 5px max(10%, 1em) }",
        "@keyframes grow { to { row-rule-inset-cap: 5px max(10%, 1em) } } .on { animation: grow 1s linear infinite alternate }",
    }) |moves| {
        errdefer std.debug.print("{s}\n", .{moves});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ font-size: 20px; display: grid; row-rule: 10px solid red; row-rule-inset-cap: 1px min(50%, 30px) }} {s}", .{moves}));
        defer dial.window.deinit();
        try dial.turn(true);
        for ([_]i96{ 0, 250, 750 }, [_]f32{ 0, 0.25, 0.75 }) |milliseconds, t| {
            try dial.step(milliseconds);
            try testing.expectEqual(0, dial.window.core.stats.views_rendered);
            const insets = &(try linesOf(&dial)).row.insets;
            try testing.expectApproxEqAbs(1 + 4 * t, insets.cap_start.resolve(400, null), 0.01);
            for ([_][3]f32{ .{ 40, 20, 20 }, .{ 400, 30, 40 } }) |against| {
                try testing.expectApproxEqAbs(std.math.lerp(against[1], against[2], t), insets.cap_end.resolve(against[0], null), 0.01);
            }
        }
        try dial.turn(false);
        try dial.step(1500);
        try testing.expectApproxEqAbs(30, (try linesOf(&dial)).row.insets.cap_end.resolve(400, null), 0.01);
        try testing.expect(!isMoving(&dial));
    }
}

test "a line of no color goes with the text's, css-color-4 §resolving-other-colors" {
    for ([_][]const u8{ "color", "all", "rule-color" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        var buffer: [256]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ display: grid; color: red; rule: 2px solid; transition: {s} 1s linear }}
            \\.on {{ color: blue }}
        , .{name}));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(500);
        const moves = !std.mem.eql(u8, name, "rule-color");
        try testing.expectEqual(if (moves) Color.rgb(0x800080) else blue, (try linesOf(&dial)).ink);
    }
}

test "a line of the text's color moves from it to one of its own, mixed in sRGB (css-color-4 §12)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { display: grid; color: red; row-rule: 2px solid; transition: row-rule-color 1s linear }
        \\.on { row-rule-color: lime }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(250);
    try testing.expectEqualDeep(&[_]?Color{.rgb(0xbf4000)}, (try linesOf(&dial)).row.colors.leading);
}

test "an animation of lines starts from what those before it show (web-animations-1 §the-effect-stack)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes under { from, to { row-rule-width: 20px } }
        \\@keyframes over { to { row-rule-width: 40px } }
        \\.card { display: grid; row-rule: 10px solid red; animation: under 1s linear -0.5s paused, over 1s linear -0.5s paused }
    );
    defer dial.window.deinit();
    try expectWidths(&dial, &.{30});
}

test "a change of lines under way turns them back or goes on from where they show, css-transitions-1 §reversing" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { display: grid; rule: 10px solid; transition: all 1s linear }
        \\.on { rule-width: 50px }
        \\.card:hover { rule-width: 110px }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try expectWidths(&dial, &.{30});
    try dial.turn(false);
    try expectWidths(&dial, &.{30});
    try dial.step(750);
    try expectWidths(&dial, &.{20});
    try dial.turn(true);
    try dial.step(1000);
    try expectWidths(&dial, &.{30});
    const card = examples.rect(&dial.window, .named("card"));
    try dial.window.dispatch(.{ .pointer_move = .{ .x = card.x + 1, .y = card.y + 1 } });
    try dial.window.frame();
    try dial.step(1500);
    try expectWidths(&dial, &.{70});
    try dial.step(2001);
    try expectWidths(&dial, &.{110});
    try testing.expect(!isMoving(&dial));
}

test "lists of two kinds change half way where the transition allows it, and else at once, css-gaps-1 §4.7" {
    for ([_]struct { []const u8, []const u8, usize }{
        .{ "", "repeat(auto, 4px)", 1 },
        .{ "allow-discrete", "repeat(auto, 4px)", 0 },
        .{ "", "8px, repeat(auto, 2px, 4px)", 2 },
    }) |case| {
        const behavior, const to, const auto = case;
        errdefer std.debug.print("{s} {s}\n", .{ behavior, to });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ display: grid; rule: 2px solid; transition: rule-width 1s linear {s} }}
            \\.on {{ rule-width: {s} }}
        , .{ behavior, to }));
        defer dial.window.deinit();
        try dial.turn(true);
        try dial.step(400);
        try testing.expectEqual(auto, (try linesOf(&dial)).row.widths.auto.len);
        try testing.expectEqual(behavior.len != 0, isMoving(&dial));
        try dial.step(600);
        try testing.expect((try linesOf(&dial)).row.widths.auto.len != 0);
    }
}

test "keyframes move lines over the element's own, in the color of its text, css-animations-1 §3" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grow {
        \\  50% { rule-width: 2em; rule-break: none; column-rule: 6px dashed }
        \\}
        \\.card { display: grid; color: blue; font-size: 10px; row-rule: 40px solid red }
        \\.on { animation: grow 4s linear }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(1000);
    try testing.expectEqual(0, dial.window.core.stats.views_rendered);
    try expectWidths(&dial, &.{30});
    try testing.expectEqual(.none, (try linesOf(&dial)).row.breaks);
    try testing.expectEqual(style.BorderStyle.dashed, (try linesOf(&dial)).column.styles.leading[0]);
    try testing.expectEqual(blue, (try linesOf(&dial)).ink);
    try dial.step(4001);
    try expectWidths(&dial, &.{40});
    try testing.expectEqual(.normal, (try linesOf(&dial)).row.breaks);
    try testing.expect(!isMoving(&dial));
}

test "a container that is not drawn, one that goes and a sheet that moves none end the motion of lines" {
    const sheet =
        \\.card { display: grid; rule: 10px solid; transition: rule 1s linear }
        \\.on { rule-width: 50px }
    ;
    var dial: Dial = .{};
    try dial.init(sheet);
    defer dial.window.deinit();
    const motions = &dial.window.core.styles.?.custom_motions;
    try testing.expectEqual(1, motions.gap_rules.count());
    try dial.turn(true);
    try dial.step(500);
    try testing.expectEqual(1, motions.under_way);
    try dial.window.setSheet(sheet ++ ".on { display: none }", null);
    try dial.window.frame();
    try testing.expectEqual(0, motions.under_way);
    try dial.window.setSheet(sheet, null);
    try dial.window.frame();
    try dial.turn(false);
    try dial.step(700);
    try testing.expectEqual(1, motions.under_way);
    try dial.window.setSheet(".card { display: grid; rule: 10px solid }", null);
    try dial.window.frame();
    try expectWidths(&dial, &.{10});
    try testing.expectEqual(0, motions.gap_rules.count());
    try testing.expectEqual(0, motions.under_way);
}

test "a sheet that moves no line asks nothing of an element" {
    for ([_]struct { []const u8, bool }{
        .{ ".card { transition: width 1s; rule: 1px solid }", false },
        .{ ".card { transition: all 1s; font-size: 10px }", false },
        .{ ".card { transition: all 1s; rule-overlap: column-over-row }", true },
        .{ ".card { transition: column-rule-color 1s }", true },
        .{ "@keyframes grow { to { width: 10px } } .card { animation: grow 1s; rule: 1px solid }", false },
        .{ "@keyframes grow { to { rule: 1px solid } } .card { animation: grow 1s }", true },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var dial: Dial = .{};
        try dial.init(case[0]);
        defer dial.window.deinit();
        try testing.expectEqual(case[1], dial.window.core.styles.?.rules.features.contains(.gap_rule_motions));
    }
}
