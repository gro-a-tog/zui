//! Tests of the motions of values that have none between two, which show one
//! and then the other (web-animations-1 §discrete).

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const classes = @import("../classes.zig");
const Motions = @import("../Motions.zig");
const examples = @import("examples.zig");
const Dial = @import("font_size_examples.zig").Dial;

/// What the card shows of the properties that flip.
const Shown = struct {
    display: classes.Display,
    gradient: ?style.Gradient = null,
    layers: []const style.Background = &.{},
    masks: []const style.Background = &.{},

    fn of(window: *const TestWindow, arena: std.mem.Allocator) !Shown {
        const tape = &window.core.views.items(.tape)[Core.root];
        const node = examples.find(window, .named("card"));
        var shown: Shown = .{ .display = examples.computed(window, .named("card")).display };
        const decor = &tape.decors.items[tape.decorOf(node) orelse return shown];
        shown.gradient = decor.gradient;
        shown.layers = try deep.dupe(arena, decor.effect.backgrounds);
        if (decor.effect.images) |images| shown.masks = try deep.dupe(arena, images.mask);
        return shown;
    }
};

const Flip = struct { css: []const u8, from: []const u8, to: []const u8 };

const flips = [_]Flip{
    .{ .css = "background-image", .from = "linear-gradient(red, blue)", .to = "linear-gradient(90deg, lime, blue)" },
    .{ .css = "background-image", .from = "linear-gradient(red, blue)", .to = "none" },
    .{ .css = "background-image", .from = "none", .to = "radial-gradient(red, blue)" },
    .{ .css = "background-image", .from = "radial-gradient(red, blue)", .to = "linear-gradient(red, blue)" },
    .{ .css = "background-image", .from = "radial-gradient(red, blue), conic-gradient(red, blue)", .to = "conic-gradient(red, blue)" },
    .{ .css = "background", .from = "radial-gradient(red, blue)", .to = "conic-gradient(red, blue)" },
    .{ .css = "mask-image", .from = "none", .to = "radial-gradient(red, transparent)" },
    .{ .css = "mask-image", .from = "linear-gradient(red, transparent)", .to = "radial-gradient(red, transparent)" },
    .{ .css = "mask", .from = "radial-gradient(red, transparent)", .to = "none" },
    .{ .css = "display", .from = "block", .to = "grid" },
    .{ .css = "display", .from = "flex", .to = "inline-block" },
};

test "a value flips half way through keyframes and through a transition that allows it, and at once in another (css-transitions-2 §transition-behavior)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (flips) |flip| for ([_]?i96{ null, 400, 600, 1100 }) |time| for ([_][]const u8{ "transition: all 1s linear allow-discrete", "transition: all 1s linear", "animation: go 1s linear forwards" }) |way| {
        errdefer std.debug.print("{s}: {s} to {s}, {s} at {?d}\n", .{ flip.css, flip.from, flip.to, way, time });
        var ends: [2]Shown = undefined;
        for (&ends, [_][]const u8{ flip.from, flip.to }) |*end, value| {
            var buffer: [512]u8 = undefined;
            var dial: Dial = .{};
            try dial.init(try std.mem.print(&buffer, ".card {{ {s}: {s} }}", .{ flip.css, value }));
            defer dial.window.deinit();
            end.* = try .of(&dial.window, arena.allocator());
        }
        const is_animated = std.mem.startsWith(u8, way, "animation");
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from {{ {[css]s}: {[from]s} }} to {{ {[css]s}: {[to]s} }} }} .card {{ {[css]s}: {[from]s}; {[always]s} }} .on {{ {[css]s}: {[end]s}; {[way]s} }}", .{
            .css = flip.css,
            .from = flip.from,
            .to = flip.to,
            .end = if (is_animated) flip.from else flip.to,
            .always = if (is_animated) "" else way,
            .way = if (is_animated) way else "",
        }));
        defer dial.window.deinit();
        try dial.turn(true);
        // What a frame shows outlives the lists of the one before it.
        if (time) |at| for (0..3) |i| try dial.step(at + @as(i96, @intCast(i)));
        const waits = is_animated or std.mem.endsWith(u8, way, "allow-discrete");
        const has_turned = !waits or (time orelse 0) >= 500;
        try testing.expectEqualDeep(ends[@intFromBool(has_turned)], try Shown.of(&dial.window, arena.allocator()));
    };
}

test "an element on its way to no display shows until the end, beside the opacity that fades it (css-display-4 §display-animation)" {
    for ([_][]const u8{ "transition: opacity 1s linear, display 1s linear allow-discrete", "transition: all 1s linear allow-discrete" }) |way| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, ".card {{ display: flex; order: 0; {s} }} .on {{ display: none; opacity: 0; order: 10 }}", .{way}));
        defer dial.window.deinit();
        try dial.turn(true);
        for ([_]i96{ 1, 400, 600, 999 }) |time| {
            errdefer std.debug.print("{s} at {d}\n", .{ way, time });
            try dial.step(time);
            const card = examples.computed(&dial.window, .named("card"));
            try testing.expectEqual(.flex, card.display);
            try testing.expectApproxEqAbs(1 - @as(f32, @floatFromInt(time)) / 1000, card.opacity, 0.01);
        }
        try dial.step(1001);
        try testing.expectEqual(.none, examples.computed(&dial.window, .named("card")).display);
        // It comes back at once, since it had no style to start from.
        try dial.turn(false);
        try testing.expectEqual(.flex, examples.computed(&dial.window, .named("card")).display);
        // Turned back on its way, it stays, and the opacity goes back from there.
        try dial.turn(true);
        try dial.step(1500);
        try dial.turn(false);
        try dial.step(1501);
        const card = examples.computed(&dial.window, .named("card"));
        try testing.expectEqual(.flex, card.display);
        try testing.expect(card.opacity > 0.4 and card.opacity < 0.6);
        try dial.step(2600);
        try testing.expectEqual(.flex, examples.computed(&dial.window, .named("card")).display);
        try testing.expectEqual(1, examples.computed(&dial.window, .named("card")).opacity);
    }
}

test "keyframes from no display show the other from their first moment on, and those to none until their last" {
    for ([_]struct { []const u8, []const u8, [3]classes.Display }{
        .{ "none", "grid", .{ .grid, .grid, .grid } },
        .{ "grid", "none", .{ .grid, .grid, .none } },
    }) |case| {
        const from, const to, const shown = case;
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from {{ display: {s} }} to {{ display: {s} }} }} .card {{ display: flex }} .on {{ animation: go 1s linear forwards }}", .{ from, to }));
        defer dial.window.deinit();
        try dial.turn(true);
        for (shown, [_]i96{ 100, 900, 1100 }) |display, time| {
            try dial.step(time);
            try testing.expectEqual(display, examples.computed(&dial.window, .named("card")).display);
        }
    }
}

test "a part of a table that keyframes bring to an element that floats is a block (css-display-3 §2.7)" {
    var dial: Dial = .{};
    try dial.init("@keyframes go { from { display: table-cell } to { display: table-cell } } .card { float: left } .on { animation: go 1s linear }");
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try testing.expectEqual(.block, examples.computed(&dial.window, .named("card")).display);
}

test "a sheet whose transitions allow no flip keeps none of an element" {
    var dial: Dial = .{};
    try dial.init(".card { display: flex; background-image: radial-gradient(red, blue); mask-image: linear-gradient(red, blue); transition: all 1s linear } .on { display: grid; background-image: none; mask-image: none }");
    defer dial.window.deinit();
    const styles = dial.window.core.styles.?;
    try testing.expectEqual(0, styles.motions.value_steps.intersectWith(Motions.Stepped.flips).count());
    try dial.turn(true);
    try testing.expectEqual(0, styles.custom_motions.under_way);
    try testing.expectEqual(0, styles.custom_motions.values.count());
}

test "a flip restyles its element where it turns and where it ends, and in no frame between" {
    var dial: Dial = .{};
    try dial.init(".card { background-image: radial-gradient(red, blue); transition: background-image 1s linear allow-discrete } .on { background-image: conic-gradient(red, blue) }");
    defer dial.window.deinit();
    const styles = dial.window.core.styles.?;
    try dial.turn(true);
    for ([_]i96{ 100, 300, 499, 501, 700, 999, 1001 }, [_]u32{ 0, 0, 0, 1, 0, 0, 1 }) |time, restyled| {
        errdefer std.debug.print("{d}\n", .{time});
        const alone = styles.stats.alone;
        try dial.step(time);
        try testing.expectEqual(restyled, styles.stats.alone - alone);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
    }
    try testing.expectEqual(0, styles.custom_motions.under_way);
}
