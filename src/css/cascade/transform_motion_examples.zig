//! Tests of a transition of `transform` that comes with the change it moves.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const arrive = @import("shadow_motion_examples.zig").arrive;
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;
const Function = style.TransformFunction;

const inner: Tape.Id = .named("inner");

/// The 3D record of the inner element of `window`.
fn recordOf(window: *const TestWindow) *const Tape.Transform {
    const tape = &window.core.views.items(.tape)[0];
    return &tape.declaredTransforms()[tape.transformOf(examples.find(window, inner)).?];
}

/// Checks that the inner element of `window` shows the transform that
/// `functions` make.
fn expectShown(window: *const TestWindow, functions: []const Function) !void {
    const shown = animation.shownOf(&window.core.scene.animations, &window.core.views.items(.tape)[0], recordOf(window));
    const expected = style.transform_function.matrixOf(functions, .{});
    errdefer std.debug.print("expected {any}, found {any}\n", .{ expected, shown });
    inline for (.{ "r0", "r1", "r2", "r3" }) |row| inline for (.{ "x", "y", "z", "w" }) |column| {
        try testing.expectApproxEqAbs(@field(@field(expected, row), column), @field(@field(shown, row), column), 0.001);
    };
}

fn turned(angle: f32) Function {
    return .{ .rotate = .{ .angle = angle } };
}

test "a transition of transform that comes with the change moves between the functions before it and after it, whether a body ran or a state changed (css-transitions-1 §starting, css-transforms-1 §interpolation-of-transforms)" {
    const cases = [_]struct { []const u8, []const u8, []const Function }{
        // The two ends show the same.
        .{ "rotate(0deg)", "rotate(360deg)", &.{turned(90)} },
        .{ "none", "rotate(360deg)", &.{turned(90)} },
        .{ "rotate(360deg)", "rotate(0deg)", &.{turned(270)} },
        .{ "rotate(360deg)", "none", &.{turned(270)} },
        .{ "rotate(90deg)", "rotate(450deg)", &.{turned(180)} },
        .{ "rotate(-90deg)", "rotate(270deg)", &.{turned(0)} },
        .{ "translate(8px) rotate(0deg)", "translate(16px) rotate(720deg)", &.{ .{ .translate = .{ .x = .{ .px = 10 } } }, turned(180) } },
    };
    for (cases) |case| for ([_]bool{ true, false }) |runs| {
        errdefer std.debug.print("{s} to {s}, a body runs: {}\n", .{ case[0], case[1], runs });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ width: 200px; height: 100px }}
            \\.inner {{ width: 40px; height: 40px; transform: {s} }}
            \\.on .inner, .card:hover .inner {{ transform: {s}; transition: transform 1s linear }}
        , .{ case[0], case[1] }));
        defer dial.window.deinit();
        if (runs) {
            // As the event pass of a click does before the bodies run.
            dial.window.core.allowKeep(0);
            try dial.turn(true);
        } else {
            try dial.window.dispatch(.{ .pointer_move = .{ .x = 150, .y = 90 } });
            try dial.window.frame();
        }
        try dial.step(250);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectShown(&dial.window, case[2]);
        try dial.step(1000);
        try testing.expect(!dial.window.hasFrameTimers());
    };
}

test "a transform that turned with its transition and jumped back without it turns from where it stands each time" {
    var dial: Dial = .{};
    try dial.init(
        \\.inner { width: 40px; height: 40px; transform: rotate(90deg) }
        \\.on .inner { transform: rotate(450deg); transition: transform 1s linear }
    );
    defer dial.window.deinit();
    for (0..2) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        const start: i96 = @intCast(round * 2000);
        dial.window.core.allowKeep(0);
        try dial.turn(true);
        try dial.step(start + 500);
        try expectShown(&dial.window, &.{turned(270)});
        try dial.step(start + 2000);
        dial.window.core.allowKeep(0);
        try dial.turn(false);
        try testing.expect(!dial.window.hasFrameTimers());
        try expectShown(&dial.window, &.{turned(90)});
    }
}

test "a transition of transform that comes with a new sheet or a component's look starts from the functions of the last one" {
    const before = ".inner { width: 40px; height: 40px; transform: rotate(90deg) } .on { transform: rotate(450deg); transition: transform 1s linear }";
    var dial: Dial = .{};
    try dial.init(before);
    defer dial.window.deinit();
    try dial.window.setSheet(".inner { width: 40px; height: 40px; transform: rotate(450deg); transition: transform 1s linear }", null);
    try dial.window.frame();
    try dial.step(500);
    try expectShown(&dial.window, &.{turned(270)});

    var window: TestWindow = undefined;
    var is_on = false;
    try arrive(&window, &is_on, before);
    defer window.deinit();
    try stepTo(&window, 500);
    try expectShown(&window, &.{turned(270)});
}

/// An element whose body turns it a quarter over the sheet's own transform
/// until `is_on`.
const Overruled = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Overruled, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{
            .id = inner,
            .classes = if (props.is_on.*) examples.classes(&.{ "inner", "on" }) else examples.classes(&.{"inner"}),
            .transform = if (props.is_on.*) null else space.Mat4.rotationZ(std.math.pi / 2.0),
        }));
    }
};

test "a transition of transform starts from the matrix a body set over the sheet's functions" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Overruled, .{ .is_on = &is_on }, .{ .sheet =
        \\.inner { width: 40px; height: 40px; transform: rotate(30deg) }
        \\.on { transform: rotate(390deg); transition: transform 1s linear }
    });
    defer window.deinit();
    try window.frame();
    try expectShown(&window, &.{turned(90)});
    window.core.allowKeep(0);
    is_on = true;
    window.invalidate();
    try window.frame();
    try stepTo(&window, 250);
    try expectShown(&window, &.{turned(75)});
}

fn along(px: f32) Function {
    return .{ .translate = .{ .x = .{ .px = px } } };
}

test "a transform whose functions need the element moves them one by one, as one that does not (css-transforms-1 §interpolation-of-transforms)" {
    const turns = "transform: rotate(0deg) translateX(2em)";
    const turns_on = "transform: rotate(360deg) translateX(2em)";
    for ([_]struct { []const u8, []const u8, [2]Function }{
        .{ turns, turns_on, .{ turned(90), along(20) } },
        .{ "--a: 0deg; transform: rotate(var(--a)) translateX(20px)", "--a: 360deg", .{ turned(90), along(20) } },
        .{ "transform: rotate(0deg) translateX(var(--by)); --by: calc(1em + 2px)", "transform: rotate(360deg) translateX(var(--by))", .{ turned(90), along(12) } },
        .{ "transform: rotate(0deg) translateX(10vw)", "transform: rotate(360deg) translateX(10vw)", .{ turned(90), along(80) } },
        .{ "zoom: 2; " ++ turns, turns_on, .{ turned(90), along(40) } },
        // The size moves too, and the turn goes to what its end makes of the list.
        .{ turns, "font-size: 20px; " ++ turns_on, .{ turned(90), along(25) } },
        // Keyframes with no start begin at the functions of the element.
        .{ turns, "transition: none; animation: go 1s linear", .{ turned(90), along(20) } },
    }) |case| {
        errdefer std.debug.print("{s} to {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes go {{ to {{ transform: rotate(360deg) translateX(2em) }} }}
            \\.inner {{ width: 40px; height: 40px; font-size: 10px; transition: all 1s linear; {s} }}
            \\.on .inner {{ {s} }}
        , .{ case[0], case[1] }));
        defer dial.window.deinit();
        try testing.expectEqual(800, dial.window.core.scene.viewport.w);
        try dial.turn(true);
        try dial.step(250);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try expectShown(&dial.window, &case[2]);
        try dial.step(1001);
        try testing.expect(!dial.window.hasFrameTimers());
    }
}

test "a transform keeps no functions while a motion moves what they need" {
    for ([_][]const u8{
        ".card { font-size: 10px; transition: font-size 1s linear } .on { font-size: 20px } .inner { transform: rotate(0deg) translateX(2em) }",
        ".inner { font-size: 10px; transition: font-size 1s linear; transform: rotate(0deg) translateX(2em) } .on .inner { font-size: 20px }",
        "@property --by { syntax: '<length>'; inherits: true; initial-value: 20px } .inner { transition: --by 1s linear; transform: translateX(var(--by)) } .on .inner { --by: 40px }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "{s} .hint {{ transition: transform 1s }}", .{sheet}));
        defer dial.window.deinit();
        const memo = &dial.window.core.styles.?.own_keyframes.memo;
        try testing.expectEqual(1, memo.count());
        for (0..3) |_| {
            dial.window.invalidate();
            try dial.window.frame();
        }
        try testing.expectEqual(1, memo.count());
        try dial.turn(true);
        for ([_]i96{ 250, 500, 750 }) |ms| {
            try dial.step(ms);
            try expectShown(&dial.window, &.{along(20 + 20 * @as(f32, @floatFromInt(ms)) / 1000)});
        }
        try testing.expectEqual(1, memo.count());
    }
}

test "an element keeps the functions of its transform only in a sheet whose transitions may move them" {
    for ([_]struct { []const u8, bool }{
        .{ "transition: opacity 1s", false },
        .{ "transition-property: --a, width", false },
        .{ "animation: fade 1s", false },
        .{ "transition: transform 1s", true },
        .{ "transition: opacity 1s, all 2s", true },
        .{ "transition-duration: 1s", true },
        .{ "transition-delay: 1s", true },
        .{ "transition: var(--moves)", true },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes fade {{ to {{ opacity: 0 }} }}
            \\.inner {{ width: 40px; height: 40px; transform: rotate(90deg) }}
            \\.on {{ {s} }}
        , .{case[0]}));
        defer dial.window.deinit();
        try testing.expectEqual(@intFromBool(case[1]), dial.window.core.styles.?.motionsOf(0).len);
        const functions = recordOf(&dial.window).functions;
        try testing.expectEqual(case[1], functions != null);
        if (functions) |list| try testing.expectEqualDeep(&[_]Function{turned(90)}, list.functions);
    }
}
