//! Tests of the motions of values that have none between two, which show one
//! and then the other (web-animations-1 §discrete).

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Harness = @import("../../testing.zig").Harness;
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const classes = @import("../classes.zig");
const Motions = @import("../Motions.zig");
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const Dial = @import("font_size_examples.zig").Dial;

/// What the card shows of the properties that flip.
const Shown = struct {
    display: classes.Display,
    gradient: ?style.Gradient = null,
    layers: []const style.Background = &.{},
    masks: []const style.Background = &.{},
    /// What the layout reads of it.
    style: Style,
    columns: Style.Columns = .{},

    fn of(window: *const TestWindow, arena: std.mem.Allocator) !Shown {
        const tape = &window.core.views.items(.tape)[Core.root];
        const node = examples.find(window, .named("card"));
        const computed = examples.computed(window, .named("card"));
        var shown: Shown = .{ .display = computed.display, .style = try deep.dupe(arena, computed) };
        if (Style.Records.of(tape, node).lengths) |lengths| shown.columns = .of(&lengths.columns);
        // Read by one with columns alone.
        shown.columns.column_em = 0;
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
    .{ .css = "float", .from = "left", .to = "right" },
    .{ .css = "clear", .from = "none", .to = "both" },
    .{ .css = "position", .from = "static", .to = "absolute" },
    .{ .css = "position", .from = "sticky", .to = "relative" },
    .{ .css = "box-sizing", .from = "content-box", .to = "border-box" },
    .{ .css = "overflow", .from = "hidden", .to = "visible" },
    .{ .css = "overflow", .from = "clip", .to = "scroll" },
    .{ .css = "overflow-x", .from = "auto", .to = "hidden" },
    .{ .css = "table-layout", .from = "auto", .to = "fixed" },
    .{ .css = "column-fill", .from = "balance", .to = "auto" },
    .{ .css = "column-wrap", .from = "wrap", .to = "nowrap" },
    .{ .css = "column-span", .from = "none", .to = "all" },
    .{ .css = "break-before", .from = "auto", .to = "column" },
    .{ .css = "break-after", .from = "avoid", .to = "column" },
    .{ .css = "break-inside", .from = "auto", .to = "avoid" },
    .{ .css = "display: flex; flex-direction", .from = "row", .to = "column-reverse" },
    .{ .css = "display: flex; flex-wrap", .from = "wrap", .to = "wrap-reverse" },
    .{ .css = "display: flex; justify-content", .from = "start", .to = "space-between" },
    .{ .css = "display: flex; align-items", .from = "center", .to = "end" },
    .{ .css = "display: flex; align-content", .from = "center", .to = "end" },
    .{ .css = "align-self", .from = "auto", .to = "center" },
    .{ .css = "display: grid; justify-content", .from = "start", .to = "space-around" },
    .{ .css = "display: grid; place-items", .from = "start", .to = "center" },
    .{ .css = "display: grid; align-content", .from = "center", .to = "stretch" },
    .{ .css = "justify-self", .from = "auto", .to = "end" },
};

test "a value flips half way through keyframes and through a transition that allows it, and at once in another (css-transitions-2 §transition-behavior)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (flips) |flip| for ([_]?i96{ null, 400, 600, 1100 }) |time| for ([_][]const u8{ "transition: all 1s linear allow-discrete", "transition: all 1s linear", "animation: go 1s linear forwards", "animation: go 1s linear forwards; order: 0" }) |way| {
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
        // No rule sets it but the keyframes, which show the other value here.
        const is_alone = std.mem.endsWith(u8, way, "order: 0");
        if (is_alone and time != 600) continue;
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer, "@keyframes go {{ from {{ {[css]s}: {[from]s} }} to {{ {[css]s}: {[to]s} }} }} .card {{ {[own]s}: {[from]s}; {[always]s} }} .on {{ {[own]s}: {[end]s}; {[way]s} }}", .{
            .css = flip.css,
            .own = if (is_alone) "--none" else flip.css,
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

test "keyframes that flip restyle their element where one turns and where they end, and in no frame between" {
    for ([_][]const u8{ "linear", "ease-in-out", "steps(4)" }) |easing| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes go {{ from {{ display: flex; background-image: none }} 50% {{ background-image: conic-gradient(red, blue) }} to {{ display: grid; background-image: none }} }}
            \\.card {{ display: flex }} .on {{ animation: go 1s {s} 100ms }}
        , .{easing}));
        defer dial.window.deinit();
        const styles = dial.window.core.styles.?;
        try dial.turn(true);
        const alone = styles.stats.alone;
        var turns: u64 = 0;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var last: Shown = try .of(&dial.window, arena.allocator());
        for (1..121) |frame| {
            try dial.step(@as(i96, @intCast(frame)) * 10);
            const shown: Shown = try .of(&dial.window, arena.allocator());
            if (!deep.eql(last, shown)) turns += 1;
            last = shown;
        }
        // The image comes and goes and the display turns once, and at the end the
        // element has its own again.
        try testing.expectEqual(4, turns);
        errdefer std.debug.print("{s}: {d} turns, {d} restyles\n", .{ easing, turns, styles.stats.alone - alone });
        // The start and each keyframe take a restyle too.
        try testing.expect(styles.stats.alone - alone <= turns + 3);
        try testing.expect(!dial.window.hasFrameTimers());
    }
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

/// A panel that a sheet takes away, with a button and a view with a timer inside,
/// after a button that stays.
const Panel = struct {
    pub const Props = struct { log: *Log };

    const Log = struct {
        leaves: bool = false,
        is_declared: bool = true,
        is_dialog: bool = false,
        clicks: u32 = 0,
        mounts: u32 = 0,
        ticks: u32 = 0,
    };

    const sheet =
        \\.panel { width: 100px; height: 60px; transition: opacity 1s linear, display 1s allow-discrete }
        \\.gone { opacity: 0; display: none }
        \\@media (prefers-reduced-motion) { .panel { transition-duration: 0s } }
    ;

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        const log = props.log;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        if (ui.wasClicked(button(ui, .named("outside")))) log.clicks += 1;
        if (!log.is_declared) return;
        const names = if (log.leaves) examples.classes(&.{ "panel", "gone" }) else examples.classes(&.{"panel"});
        const panel = if (log.is_dialog) ui.openModal(.{ .id = .named("panel"), .classes = names }, .{}).node else ui.open(.{ .id = .named("panel"), .classes = names });
        defer ui.close(panel);
        _ = button(ui, .named("inside"));
        _ = ui.mount(Clock, .{ .log = log }, .{ .id = .named("clock") });
    }

    fn button(ui: *Ui, id: Tape.Id) Tape.Node {
        const node = ui.open(.{ .id = id, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true, .focusable = true });
        ui.close(node);
        return node;
    }

    const Clock = struct {
        is_mounted: bool = false,

        pub const Props = struct { log: *Log };

        pub fn render(clock: *Clock, ui: *Ui, props: Clock.Props) !void {
            const tick: Tape.Id = .named("tick");
            if (!clock.is_mounted) props.log.mounts += 1;
            clock.is_mounted = true;
            if (ui.isDue(tick)) props.log.ticks += 1;
            ui.runEvery(tick, .fromMilliseconds(100));
        }
    };

    fn open(harness: *Harness, log: *Log) !*Harness.Driver {
        return harness.openWindow(Panel, .{ .log = log }, .{ .size = .{ .w = 300, .h = 200 }, .sheet = sheet });
    }

    fn change(driver: *Harness.Driver) !void {
        driver.window.invalidate();
        try driver.settle();
    }

    fn isShown(driver: *const Harness.Driver) bool {
        const found = driver.find(.{ .id = .named("panel") }) catch return false;
        return found.rect.w > 0;
    }
};

test "a view and the focus inside an element on its way out stay until it goes" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try Panel.open(&harness, &log);
    try driver.key("tab");
    try driver.key("tab");
    try testing.expect(try driver.isFocused(.{ .id = .named("inside") }));
    log.leaves = true;
    try Panel.change(driver);
    for (1..10) |tick| {
        try harness.advance(.fromMilliseconds(100));
        try testing.expect(Panel.isShown(driver));
        try testing.expect(try driver.isFocused(.{ .id = .named("inside") }));
        try testing.expectEqual(tick, log.ticks);
    }
    try harness.advance(.fromMilliseconds(101));
    try testing.expect(!Panel.isShown(driver));
    // As any element without a box, it keeps no focus.
    try testing.expectEqual(null, driver.window.core.focused);
    try testing.expectEqual(1, log.mounts);
}

test "an element that its body leaves out on its way goes at once, with what moves it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]bool{ false, true }) |is_dialog| {
        var log: Panel.Log = .{ .is_dialog = is_dialog };
        const driver = try Panel.open(&harness, &log);
        log.leaves = true;
        try Panel.change(driver);
        try harness.advance(.fromMilliseconds(500));
        try testing.expect(Panel.isShown(driver));
        const motions = &driver.window.core.styles.?.custom_motions;
        try testing.expectEqual(1, motions.under_way);
        log.is_declared = false;
        try Panel.change(driver);
        try testing.expect(!Panel.isShown(driver));
        try testing.expectEqual(0, motions.under_way);
        try testing.expectEqual(0, motions.values.count());
        try testing.expectEqual(null, driver.window.nextDeadline());
    }
}

test "a dialog on its way out keeps the input until its body leaves it out" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{ .is_dialog = true };
    const driver = try Panel.open(&harness, &log);
    log.leaves = true;
    try Panel.change(driver);
    try harness.advance(.fromMilliseconds(500));
    try testing.expect(Panel.isShown(driver));
    try driver.clickAt(.{ .id = .named("outside") }, .{ .x = 10, .y = 10 });
    try testing.expectEqual(0, log.clicks);
    log.is_declared = false;
    try Panel.change(driver);
    try driver.click(.{ .id = .named("outside") });
    try testing.expectEqual(1, log.clicks);
}

test "an element goes at once where the sheet takes the time from its way out for reduced motion" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Panel.Log = .{};
    const driver = try Panel.open(&harness, &log);
    driver.window.setPreferences(.{ .is_motion_reduced = true });
    try driver.settle();
    log.leaves = true;
    try Panel.change(driver);
    try testing.expect(!Panel.isShown(driver));
    try testing.expectEqual(0, driver.window.core.styles.?.custom_motions.under_way);
}

test "an element comes from its @starting-style at once and leaves with its display last (css-transitions-2 §defining-before-change-style)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { display: flex; width: 100px; opacity: 1; transition: opacity 1s linear, width 1s linear, display 1s allow-discrete }
        \\.on { display: none; width: 0; opacity: 0 }
        \\@starting-style { .card { width: 0; opacity: 0 } }
    );
    defer dial.window.deinit();
    // It comes, leaves, and comes again, a second each and one between them.
    for ([_]bool{ false, true, false }, [_]i96{ 0, 2000, 4000 }) |leaves, start| {
        errdefer std.debug.print("from {d}\n", .{start});
        if (start != 0) {
            try dial.step(start);
            try dial.turn(leaves);
        }
        for ([_]i96{ 1, 250, 500, 750 }) |time| {
            try dial.step(start + time);
            const gone = @as(f32, @floatFromInt(time)) / 1000;
            const share = if (leaves) 1 - gone else gone;
            const card = examples.computed(&dial.window, .named("card"));
            try testing.expectEqual(.flex, card.display);
            try testing.expectApproxEqAbs(share, card.opacity, 0.01);
            try testing.expectApproxEqAbs(share * 100, examples.rect(&dial.window, .named("card")).w, 1);
        }
        try dial.step(start + 1001);
        try testing.expectEqual(leaves, examples.computed(&dial.window, .named("card")).display == .none);
    }
}
