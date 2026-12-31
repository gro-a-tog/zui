//! Tests of what draws in `currentcolor` inside an element whose `color` moves:
//! each picture is that of a page in which the element has the color that the
//! motion shows then, and nothing moves (css-color-4 §resolving-other-colors).

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const Color = @import("../../geometry.zig").Color;
const Software = @import("../../software/Renderer.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const expectSamePicture = @import("motion_examples.zig").expectSamePicture;

/// A card with boxes inside it, some of them in a view of its own.
const Page = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const card = ui.open(.{ .classes = if (props.is_on.*) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}) });
        defer ui.close(card);
        boxes(ui);
        _ = ui.mount(Inner, .{}, .{ .id = .named("inner") });
    }

    fn boxes(ui: *Ui) void {
        const outer = ui.open(.{ .classes = examples.classes(&.{"outer"}) });
        defer ui.close(outer);
        for (0..2) |_| {
            const box = ui.open(.{ .classes = examples.classes(&.{"box"}) });
            ui.close(box);
        }
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            boxes(ui);
        }
    };
};

/// How the card changes: by a rule of a pointer over the page, or by a class
/// that its body gives it.
const Change = enum { hover, class };

const size = ".page { width: 200px; height: 100px; background: #ffffff } .card { width: 180px; height: 96px; padding: 2px } .outer { width: 90px; height: 40px; padding: 6px } .box { width: 30px; height: 12px; margin: 3px }\n";
const moves = ".card { color: #204060; transition: color 1s linear } .page:hover .card, .on { color: #6080a0 }";
const options: Core.Options = .{ .has_damage = true, .size = .{ .w = 240, .h = 120 } };

/// The picture of the page with the rules `rules` and a card of the color
/// `color`, in memory of the caller.
fn pictureOf(rules: []const u8, color: []const u8) ![]const u8 {
    return pictureUnder(&.{ size, ".card { color: ", color, " }", rules });
}

/// The picture of the page with a sheet of `parts`, in memory of the caller.
fn pictureUnder(parts: []const []const u8) ![]const u8 {
    const sheet = try std.mem.concat(testing.allocator, u8, parts);
    defer testing.allocator.free(sheet);
    var with = options;
    with.sheet = sheet;
    const is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, with);
    defer window.deinit();
    var renderer: Software = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
    defer renderer.deinit();
    _ = try window.core.update(&window.text);
    try renderer.draw(&window.core.scene);
    return testing.allocator.dupe(u8, renderer.pixels());
}

/// A page that moves, with a picture drawn from its damage and a whole one.
const Shown = struct {
    is_on: bool = false,
    window: TestWindow = undefined,
    partial: Software = undefined,
    whole: Software = undefined,

    fn init(shown: *Shown, sheet: []const u8) !void {
        var with = options;
        with.sheet = sheet;
        shown.window = try .init(testing.allocator, testing.io, Page, .{ .is_on = &shown.is_on }, with);
        errdefer shown.window.deinit();
        shown.partial = try .init(testing.allocator, testing.io, .headless, shown.window.core.scene.pixelSize());
        errdefer shown.partial.deinit();
        shown.whole = try .init(testing.allocator, testing.io, .headless, shown.window.core.scene.pixelSize());
        errdefer shown.whole.deinit();
        try shown.draw();
    }

    fn deinit(shown: *Shown) void {
        shown.whole.deinit();
        shown.partial.deinit();
        shown.window.deinit();
    }

    fn draw(shown: *Shown) !void {
        try expectSamePicture(&shown.window, &shown.partial, &shown.whole);
    }

    fn turn(shown: *Shown, change: Change, is_on: bool) !void {
        switch (change) {
            .hover => try shown.window.dispatch(.{ .pointer_move = if (is_on) .{ .x = 190, .y = 98 } else .{ .x = 230, .y = 110 } }),
            .class => {
                shown.is_on = is_on;
                shown.window.invalidate();
            },
        }
        try shown.draw();
    }

    fn stepTo(shown: *Shown, ms: i96) !void {
        try shown.window.runTimers(.fromNanoseconds(ms * std.time.ns_per_ms));
        try shown.window.runFrameTimers();
        try shown.draw();
    }

    /// `expectPicture` for that of a page with a sheet of `parts`.
    fn expectSheet(shown: *const Shown, parts: []const []const u8) !void {
        const wanted = try pictureUnder(parts);
        defer testing.allocator.free(wanted);
        try shown.expectPicture(wanted);
    }

    fn expectPicture(shown: *const Shown, wanted: []const u8) !void {
        const pixels = shown.whole.pixels();
        const at = std.mem.findDiff(u8, wanted, pixels) orelse return;
        const width = shown.whole.size[0];
        std.debug.print("at {d} ms, pixel {d}, {d}: {any} for {any}\n", .{ shown.window.core.scene.animations.now.toMilliseconds(), (at / 4) % width, (at / 4) / width, pixels[at / 4 * 4 ..][0..4], wanted[at / 4 * 4 ..][0..4] });
        return error.TestUnexpectedResult;
    }
};

/// The pictures of a page with a card in each color that `expectFollows` meets.
const Pictures = struct {
    start: []const u8,
    quarter: []const u8,
    half: []const u8,
    end: []const u8,

    fn init(rules: []const u8) !Pictures {
        var made: Pictures = undefined;
        var count: usize = 0;
        errdefer for (0..count) |i| testing.allocator.free(([_]*const []const u8{ &made.start, &made.quarter, &made.half, &made.end })[i].*);
        for ([_]*[]const u8{ &made.start, &made.quarter, &made.half, &made.end }, [_][]const u8{ "#204060", "#305070", "#406080", "#6080a0" }) |held, color| {
            held.* = try pictureOf(rules, color);
            count += 1;
        }
        // The rules draw something in it.
        try testing.expect(!std.mem.eql(u8, made.start, made.quarter));
        return made;
    }

    fn deinit(pictures: *const Pictures) void {
        for ([_][]const u8{ pictures.start, pictures.quarter, pictures.half, pictures.end }) |picture| testing.allocator.free(picture);
    }
};

/// Fails unless the page of `rules` shows them in the color of the card at the
/// start of its motion, on its way, turned back half way, and at rest.
fn expectFollows(rules: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{rules});
    const pictures: Pictures = try .init(rules);
    defer pictures.deinit();
    const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, moves, rules });
    defer testing.allocator.free(sheet);
    for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("by {t}\n", .{change});
        var shown: Shown = .{};
        try shown.init(sheet);
        defer shown.deinit();
        try shown.expectPicture(pictures.start);
        try shown.turn(change, true);
        try shown.expectPicture(pictures.start);
        try shown.stepTo(250);
        try shown.expectPicture(pictures.quarter);
        try shown.stepTo(500);
        try shown.expectPicture(pictures.half);
        try shown.turn(change, false);
        try shown.expectPicture(pictures.half);
        try shown.stepTo(750);
        try shown.expectPicture(pictures.quarter);
        try shown.stepTo(2000);
        try shown.expectPicture(pictures.start);
        try shown.turn(change, true);
        try shown.expectPicture(pictures.start);
        try shown.stepTo(4000);
        try shown.expectPicture(pictures.end);
        // The next take-in lets go of what the motion reached.
        try testing.expect(!animation.isRunning(&shown.window.core.scene.animations));
        shown.window.invalidate();
        try shown.draw();
        try shown.expectPicture(pictures.end);
        try testing.expectEqual(0, shown.window.core.scene.animations.colored.count());
    }
}

test "what draws in currentcolor inside an element shows the color as it moves" {
    for ([_][]const u8{
        ".box { background: currentcolor }",
        ".box { border: 2px solid }",
        ".box { border: 2px solid currentcolor }",
        ".outer { border-left: 3px solid; border-bottom: 2px dashed #ff0000 }",
        ".box { outline: 2px solid; outline-offset: 1px }",
        ".box { box-shadow: 1px 2px }",
        ".box { box-shadow: 1px 2px 3px currentcolor, inset 0 0 2px #00ff00, 0 0 0 1px }",
        ".box { background: linear-gradient(currentcolor, #ffffff) }",
        ".box { background: linear-gradient(90deg, currentcolor, #ffffff, currentcolor), #eeeeee }",
        ".box { background: color-mix(in srgb, currentcolor 50%, #ffffff) }",
        ".outer { display: flex; flex-direction: column; gap: 6px; row-rule: 2px solid }",
        ".box::after { content: \"\"; display: block; width: 6px; height: 6px; background: currentcolor }",
        ".card { --ink: currentcolor } .box { background: var(--ink) }",
        ".box { background: #eeeeee; filter: drop-shadow(1px 1px 0 currentcolor) }",
        ".box { border: 3px solid transparent; border-image: linear-gradient(currentcolor, #ffffff) 1 }",
    }) |rules| try expectFollows(rules);
}

test "what an element draws in its own color moves with it" {
    for ([_][]const u8{
        ".card { border: 2px solid; outline: 1px solid }",
        ".card { background: color-mix(in srgb, currentcolor 50%, #ffffff) }",
        ".card { background: linear-gradient(currentcolor, #ffffff); box-shadow: 0 0 2px color-mix(in srgb, currentcolor 50%, #ffffff) }",
        ".card { background: color-mix(in srgb, currentcolor 50%, #ffffff) } .box, .outer { display: none }",
        ".card { display: flex; flex-direction: column; gap: 8px; row-rule: 2px solid }",
    }) |rules| try expectFollows(rules);
}

test "a transition of an element inside that only the color of its currentcolor starts does not run" {
    for ([_][]const u8{
        ".box { border: 2px solid; transition: border-color 3s linear }",
        ".box { background: currentcolor; transition: background-color 3s linear }",
        ".box { background: currentcolor; transition: background-color 3s linear -1s }",
        ".box { background: color-mix(in srgb, currentcolor 50%, #ffffff); transition: background-color 3s linear }",
        ".box { outline: 2px solid; transition: outline-color 3s linear }",
        ".box { box-shadow: 1px 2px; transition: box-shadow 3s linear }",
        ".box { box-shadow: 1px 2px, 0 0 0 1px #00ff00; transition: box-shadow 3s linear }",
        ".outer { border-left: 3px solid; border-bottom: 2px dashed #ff0000; transition: border-color 3s linear }",
        ".outer { display: flex; flex-direction: column; gap: 6px; row-rule: 2px solid; transition: row-rule-color 3s linear }",
        ".box { border: 3px solid transparent; border-image: linear-gradient(currentcolor, #ffffff) 1; transition: border-image-source 3s linear }",
    }) |rules| try expectFollows(rules);
}

test "a transition of an element inside to currentcolor runs beside the motion of the color, and then follows it" {
    const rules = ".box { background: #ff0000; transition: background-color 0.5s linear }";
    var shown: Shown = .{};
    try shown.init(size ++ moves ++ rules ++ " .page:hover .box { background: currentcolor }");
    defer shown.deinit();
    try shown.turn(.hover, true);
    try shown.expectSheet(&.{ size, rules });
    // It goes to the color that the element comes to inherit.
    try shown.stepTo(250);
    try shown.expectSheet(&.{ size, ".box { background: #b04050 }" });
    try shown.stepTo(750);
    try shown.expectSheet(&.{ size, ".box { background: #507090 }" });
    try shown.stepTo(1000);
    try shown.expectSheet(&.{ size, ".box { background: #6080a0 }" });
}

test "keyframes of a color move what draws in it inside their element" {
    const frames = " @keyframes glow { from { color: #204060 } to { color: #6080a0 } }";
    for ([_]struct { []const u8, []const u8 }{
        .{ ".card { color: #ff0000; animation: glow 1s linear }", "#ff0000" },
        .{ ".card { color: #ff0000; animation: glow 1s linear forwards }", "#6080a0" },
        .{ ".card { color: #204060; animation: glow 1s linear infinite alternate; transition: color 1s }", "#406080" },
    }) |case| for ([_][]const u8{
        ".box { border: 2px solid }",
        ".box { background: color-mix(in srgb, currentcolor 50%, #ffffff) }",
        ".box { background: linear-gradient(90deg, currentcolor, #ffffff, currentcolor), #eeeeee }",
        ".box { background: currentcolor; transition: background-color 1s }",
        ".card { border: 2px solid; background: color-mix(in srgb, currentcolor 50%, #ffffff) }",
        ".card { display: flex; flex-direction: column; gap: 8px; row-rule: 2px solid }",
    }) |rules| {
        errdefer std.debug.print("{s} {s}\n", .{ case[0], rules });
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, frames, case[0], rules });
        defer testing.allocator.free(sheet);
        var shown: Shown = .{};
        try shown.init(sheet);
        defer shown.deinit();
        for ([_]i96{ 0, 250, 500 }, [_][]const u8{ "#204060", "#305070", "#406080" }) |at, color| {
            try shown.stepTo(at);
            try shown.expectSheet(&.{ size, ".card { color: ", color, " }", rules });
        }
        try shown.stepTo(1500);
        try shown.expectSheet(&.{ size, ".card { color: ", case[1], " }", rules });
    };
}

test "a color that moves stays out of an element inside that sets its own" {
    for ([_][]const u8{
        ".outer { color: #00ff00 } .box { background: currentcolor }",
        ".outer { color: inherit } .box { color: #00ff00; border: 2px solid; background: #ffffff }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, moves, rules });
        defer testing.allocator.free(sheet);
        var shown: Shown = .{};
        try shown.init(sheet);
        defer shown.deinit();
        try shown.turn(.hover, true);
        for ([_]i96{ 0, 500, 1000 }) |at| {
            try shown.stepTo(at);
            try shown.expectSheet(&.{ size, rules });
        }
    }
}

test "an element restyled while a color moves around it goes on showing it" {
    const rules = ".box { border: 2px solid; background: #eeeeee } .card:hover .box { border-width: 1px; background: #dddddd }";
    var shown: Shown = .{};
    try shown.init(size ++ moves ++ rules);
    defer shown.deinit();
    try shown.turn(.hover, true);
    try shown.stepTo(250);
    try shown.window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try shown.draw();
    const over = ".card .box { border-width: 1px; background: #dddddd }";
    try shown.expectSheet(&.{ size, ".card { color: #305070 }", ".box { border: 2px solid; background: #eeeeee }", over });
    try shown.stepTo(500);
    try shown.expectSheet(&.{ size, ".card { color: #406080 }", ".box { border: 2px solid; background: #eeeeee }", over });
    // So does a view that runs again.
    for ([_]u32{ 0, 1 }) |row| {
        shown.window.core.invalidate(row);
        try shown.draw();
        try shown.expectSheet(&.{ size, ".card { color: #406080 }", ".box { border: 2px solid; background: #eeeeee }", over });
    }
    try shown.stepTo(1000);
    try shown.expectSheet(&.{ size, ".card { color: #6080a0 }", ".box { border: 2px solid; background: #eeeeee }", over });
}

/// A window over the page with `sheet`, whose frames nothing draws.
const Frames = struct {
    is_on: bool = false,
    window: TestWindow = undefined,

    fn init(frames: *Frames, gpa: std.mem.Allocator, sheet: []const u8) !void {
        var with = options;
        with.sheet = sheet;
        frames.window = try .init(gpa, testing.io, Page, .{ .is_on = &frames.is_on }, with);
        errdefer frames.window.deinit();
        try frames.window.frame();
    }

    fn turn(frames: *Frames, is_on: bool) !void {
        frames.is_on = is_on;
        frames.window.invalidate();
        try frames.window.frame();
    }

    fn stepTo(frames: *Frames, ms: i96) !void {
        try frames.window.runTimers(.fromNanoseconds(ms * std.time.ns_per_ms));
        try frames.window.runFrameTimers();
        try frames.window.frame();
    }
};

/// Keyframes whose color is another in each frame of three milliseconds.
const endless = " @keyframes glow { from { color: #00ff40 } to { color: #ff1080 } } .card { animation: glow 1.001s linear infinite alternate }";

test "a warm frame of a color that moves allocates nothing, and one that changes only colors paints no view" {
    for ([_]struct { rules: []const u8, paints: bool }{
        .{ .rules = ".box { background: currentcolor }", .paints = false },
        .{ .rules = ".box { border: 2px solid; box-shadow: 1px 2px }", .paints = false },
        .{ .rules = ".card { border: 2px solid } .box { background: color-mix(in srgb, currentcolor 50%, #ffffff) }", .paints = false },
        .{ .rules = ".box { background: linear-gradient(currentcolor, #ffffff) }", .paints = false },
        .{ .rules = ".box { outline: 2px solid }", .paints = true },
        .{ .rules = ".box { background: linear-gradient(90deg, currentcolor, #ffffff, currentcolor), #eeeeee }", .paints = true },
        .{ .rules = ".box { background: #eeeeee; filter: drop-shadow(1px 1px 0 currentcolor) }", .paints = true },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.rules});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, endless, case.rules });
        defer testing.allocator.free(sheet);
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var frames: Frames = .{};
        try frames.init(failing.allocator(), sheet);
        defer frames.window.deinit();
        // The lists that hold what each frame shows fill once.
        for (1..700) |i| try frames.stepTo(@intCast(i * 3));
        for (700..800) |i| {
            const allocations = failing.allocations;
            try frames.stepTo(@intCast(i * 3));
            try testing.expectEqual(allocations, failing.allocations);
            try testing.expectEqual(0, frames.window.core.stats.views_rendered);
            try testing.expectEqual(0, frames.window.core.stats.layouts);
            if (!case.paints) try testing.expectEqual(0, frames.window.core.stats.segments_painted);
        }
    }
}

test "a color that moves for many frames keeps the memory of what draws in it bounded" {
    for ([_][]const u8{
        ".box { background: linear-gradient(90deg, currentcolor, #ffffff, currentcolor), #eeeeee }",
        ".box { box-shadow: 1px 2px 3px currentcolor, inset 0 0 2px #00ff00, 0 0 0 1px }",
        ".box { background: #eeeeee; filter: drop-shadow(1px 1px 0 currentcolor) }",
        ".box { border: 3px solid transparent; border-image: linear-gradient(currentcolor, #ffffff) 1 }",
        ".box { text-decoration: underline currentcolor; outline: 1px solid }",
        ".outer { display: flex; flex-direction: column; gap: 6px; row-rule: 2px solid }",
        ".card { --ink: currentcolor } .box { background: linear-gradient(90deg, var(--ink), #ffffff, var(--ink)) }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, endless, rules });
        defer testing.allocator.free(sheet);
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        var frames: Frames = .{};
        try frames.init(counting.allocator(), sheet);
        defer frames.window.deinit();
        var held: usize = 0;
        for (1..1600) |i| {
            try frames.stepTo(@intCast(i * 3));
            if (i == 800) held = counting.allocated_bytes - counting.freed_bytes;
        }
        try testing.expect(counting.allocated_bytes - counting.freed_bytes <= held + 1024);
    }
}

test "a sheet that draws nothing in currentcolor keeps nothing for a color that moves" {
    for ([_][]const u8{
        "",
        ".box { border: 2px solid #ff0000; background: #00ff00; box-shadow: 1px 2px #0000ff }",
    }) |rules| {
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, endless, rules });
        defer testing.allocator.free(sheet);
        var frames: Frames = .{};
        try frames.init(testing.allocator, sheet);
        defer frames.window.deinit();
        try testing.expectEqual(.none, frames.window.core.styles.?.rules.ink);
        var saved: [2]usize = undefined;
        for (frames.window.core.styles.?.views.items, &saved) |view, *count| count.* = view.saved.items.len;
        for (1..4) |i| {
            try frames.stepTo(@intCast(i * 100));
            // The view inside takes it for its texts.
            for (frames.window.core.scene.animations.colored.keys()) |key| try testing.expect(key.is_view);
            try testing.expectEqual(0, frames.window.core.styles.?.resolver.passing.count());
            for (frames.window.core.styles.?.views.items, saved) |view, count| try testing.expectEqual(count, view.saved.items.len);
        }
    }
    // Nor does one that moves no color look for what draws in it.
    var frames: Frames = .{};
    try frames.init(testing.allocator, size ++ ".card { background: #ff0000; border: 2px solid; transition: background-color 1s linear } .on { background: #00ff00 }");
    defer frames.window.deinit();
    try frames.turn(true);
    try frames.stepTo(500);
    try testing.expect(animation.isRunning(&frames.window.core.scene.animations));
    try testing.expectEqual(.unknown, frames.window.core.styles.?.rules.ink);
}

test "an element whose color moves inside another gives its own to what draws in it" {
    const rules = ".box { background: currentcolor; border: 2px solid #ffffff }";
    var shown: Shown = .{};
    try shown.init(size ++ moves ++ rules ++ ".outer { color: #800000; transition: color 0.5s linear } .page:hover .outer { color: #000080 }");
    defer shown.deinit();
    try shown.turn(.hover, true);
    for ([_]i96{ 0, 250, 500, 750 }, [_][]const u8{ "#800000", "#400040", "#000080", "#000080" }) |at, color| {
        try shown.stepTo(at);
        try shown.expectSheet(&.{ size, rules, ".outer { color: ", color, " }" });
    }
}

test "the borders of a table that collapse show a color that moves" {
    for ([_][]const u8{
        ".outer { display: table; border-collapse: collapse } .box { display: table-cell; border: 4px solid }",
        ".outer { display: table; border-collapse: collapse } .box { display: table-cell; border: 4px solid; background: #ff0000 }",
        ".outer { display: table; border-collapse: collapse; border: 4px solid; background: #ff0000 } .box { display: table-cell; border: 2px dotted }",
        ".card { columns: 2; height: 40px } .outer { display: table; border-collapse: collapse; width: 60px; height: 70px } .box { display: table-cell; border: 4px solid; background: #ff0000 }",
    }) |rules| try expectFollows(rules);
}

test "a border shows over what is under it as the color that it takes comes from transparent or goes there" {
    const card = ".card { color: #204060; transition: color 1s linear } .page:hover .card { color: #20406000 } .box { border: 4px solid }";
    const own = ".box { border: 4px solid #204060; transition: border-color 1s linear } .page:hover .box { border-color: #20406000 }";
    for ([_][]const u8{
        " .box { background: linear-gradient(#ff000080, #00ff0080), linear-gradient(90deg, #0000ff, #ffffff) }",
        " .box { background: #ff0000; box-shadow: inset 0 0 0 6px #00ff00 }",
        " .box { background: linear-gradient(#ff0000, #00ff00); border-style: dotted }",
    }) |under| for ([_][]const u8{ card, own }) |rules| {
        errdefer std.debug.print("{s}{s}\n", .{ rules, under });
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, rules, under });
        defer testing.allocator.free(sheet);
        var shown: Shown = .{};
        try shown.init(sheet);
        defer shown.deinit();
        const alphas: [5][]const u8 = .{ "ff", "bf", "80", "40", "00" };
        for ([_]bool{ true, false }) |is_on| {
            try shown.turn(.hover, is_on);
            for (0..alphas.len) |i| {
                try shown.stepTo(@intCast((if (is_on) i else 4 + i) * 250));
                try shown.expectSheet(&.{ size, ".box { border: 4px solid #204060", alphas[if (is_on) i else 4 - i], " }", under });
            }
        }
    };
}

test "a sheet that takes the place of another while a color moves draws in what it shows" {
    const first = size ++ moves ++ ".box { background: currentcolor }";
    var shown: Shown = .{};
    try shown.init(first);
    defer shown.deinit();
    try shown.turn(.hover, true);
    try shown.stepTo(250);
    for ([_][]const u8{ ".box { border: 2px solid }", ".box { background: #ff0000 }", ".box { background: currentcolor }" }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, moves, rules });
        defer testing.allocator.free(sheet);
        try shown.window.core.setSheet(sheet, null);
        try shown.draw();
        try shown.expectSheet(&.{ size, ".card { color: #305070 }", rules });
        try shown.stepTo(shown.window.core.scene.animations.now.toMilliseconds());
        try shown.expectSheet(&.{ size, ".card { color: #305070 }", rules });
    }
    try shown.window.core.setSheet(null, null);
    try shown.draw();
}

/// A card with a text beside what draws in its color, and the same in a view.
const Labeled = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Labeled, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const card = ui.open(.{ .classes = if (props.is_on.*) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}) });
        defer ui.close(card);
        labels(ui);
        _ = ui.mount(Inner, .{}, .{ .id = .named("inner") });
    }

    fn labels(ui: *Ui) void {
        const outer = ui.open(.{ .classes = examples.classes(&.{"outer"}) });
        defer ui.close(outer);
        for (0..2) |_| {
            const box = ui.open(.{ .classes = examples.classes(&.{"box"}) });
            defer ui.close(box);
            ui.write("x", .{});
        }
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            labels(ui);
        }
    };
};

test "what draws in currentcolor has the color of the text beside it in every frame, whichever elements move theirs" {
    const inks = ".box { background: currentcolor; border: 1px solid } ";
    for ([_][]const u8{
        "",
        ".outer { color: #800000; transition: color 0.5s linear } .page:hover .outer { color: #000080 }",
        ".outer { transition: color 0.4s linear }",
        ".outer { transition: color 1.6s linear }",
        ".box { transition: color 0.3s linear }",
        ".box { transition: color 1.6s linear }",
        ".box { transition: all 0.3s linear }",
        ".box { transition: all 1.6s linear }",
        ".outer { animation: glow 0.7s linear infinite alternate }",
        ".on .outer { animation: glow 0.7s linear }",
        ".box { animation: glow 0.7s linear infinite alternate }",
        ".page:hover .outer { color: #00ff00 }",
        ".on .box { color: #00ff00 }",
        ".card { animation: glow 0.7s linear 3 }",
        ".card { animation: glow 0.7s linear 0.3s }",
        ".on .outer { animation: glow 0.4s linear 0.3s }",
        ".on .box { animation: glow 0.4s linear 0.3s }",
        ".on .outer { color: #00ff00; animation: glow 0.4s linear 0.3s }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ size, moves, inks, "@keyframes glow { from { color: #ff0000 } to { color: #0000ff } } ", rules });
        defer testing.allocator.free(sheet);
        for (0..6) |seed| {
            var prng: std.Random.DefaultPrng = .init(seed);
            const random = prng.random();
            var is_on = false;
            var with = options;
            with.sheet = sheet;
            var window: TestWindow = try .init(testing.allocator, testing.io, Labeled, .{ .is_on = &is_on }, with);
            defer window.deinit();
            var now: i96 = 0;
            for (0..40) |frame| {
                errdefer std.debug.print("seed {d}, frame {d}, {d} ms\n", .{ seed, frame, now });
                switch (random.uintLessThan(u8, 8)) {
                    0 => try window.dispatch(.{ .pointer_move = .{ .x = 190, .y = 98 } }),
                    1 => try window.dispatch(.{ .pointer_move = .{ .x = 230, .y = 110 } }),
                    2 => {
                        is_on = !is_on;
                        window.invalidate();
                    },
                    3 => window.core.invalidate(random.uintLessThan(u32, 2)),
                    else => {
                        now += random.uintLessThan(u32, 200);
                        try window.runTimers(.fromNanoseconds(now * std.time.ns_per_ms));
                        try window.runFrameTimers();
                    },
                }
                try window.frame();
                try expectInks(&window);
            }
        }
    }
}

/// Fails unless each box of `window` has the color of its text.
fn expectInks(window: *const TestWindow) !void {
    for (window.core.views.items(.tape), 0..) |*tape, row| {
        const nodes = tape.nodes.slice();
        for (nodes.items(.kind), nodes.items(.payload), nodes.items(.parent), 0..) |kind, payload, parent, n| {
            if (kind != .text) continue;
            errdefer std.debug.print("text {d} of view {d}\n", .{ n, row });
            const color = tape.texts.items[payload].color;
            try testing.expectEqual(color, nodes.items(.paint)[parent].background);
            try testing.expectEqual(color, nodes.items(.paint)[parent].border_color);
        }
    }
}

/// Boxes of which a body leaves out the first ones as it gives the last a class.
const Dropped = struct {
    pub const Props = struct { first: *const usize };

    pub fn render(_: *Dropped, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        for (props.first.*..6) |i| {
            const box = ui.open(.{ .id = .index(i), .classes = if (props.first.* == 0) examples.classes(&.{"card"}) else examples.classes(&.{ "card", "on" }) });
            ui.close(box);
        }
    }
};

test "an element that gains a transition of its color as those before it go is not looked for where it was" {
    for ([_][]const u8{ "color", "all" }) |property| {
        const sheet = try testing.allocator.print(".card {{ border: 1px solid; color: #204060 }} .on {{ color: #6080a0; transition: {s} 1s linear }}", .{property});
        defer testing.allocator.free(sheet);
        var first: usize = 0;
        var with = options;
        with.sheet = sheet;
        var window: TestWindow = try .init(testing.allocator, testing.io, Dropped, .{ .first = &first }, with);
        defer window.deinit();
        try window.frame();
        first = 5;
        window.invalidate();
        try window.frame();
        try window.runTimers(.fromNanoseconds(2000 * std.time.ns_per_ms));
        try window.runFrameTimers();
        try window.frame();
        const tape = &window.core.views.items(.tape)[Core.root];
        try testing.expectEqual(Color.rgb(0x6080a0), tape.nodes.items(.paint)[1].border_color);
    }
}

/// A card with a view of three boxes inside it, which takes the row of a view
/// that went and so one before that of the card.
const Reused = struct {
    pub const Props = struct { stage: *const Stage };

    const Stage = enum { filled, free, whole, on };

    pub fn render(_: *Reused, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const stage = props.stage.*;
        if (stage == .filled) _ = ui.mount(Boxes, .{}, .{ .id = .named("filler") });
        _ = ui.mount(Card, .{ .stage = stage }, .{ .id = .named("card") });
    }

    const Card = struct {
        pub const Props = struct { stage: Stage };

        pub fn render(_: *Card, ui: *Ui, props: Card.Props) !void {
            const card = ui.open(.{ .classes = if (props.stage == .on) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}) });
            defer ui.close(card);
            if (props.stage == .whole or props.stage == .on) _ = ui.mount(Boxes, .{}, .{ .id = .named("boxes") });
        }
    };

    const Boxes = struct {
        pub const Props = struct {};

        pub fn render(_: *Boxes, ui: *Ui, _: Boxes.Props) !void {
            const all = ui.open(.{});
            defer ui.close(all);
            for (0..3) |_| ui.close(ui.open(.{ .classes = examples.classes(&.{"box"}) }));
        }
    };

    /// The view of the boxes of `window`, and that of the card.
    fn rowsOf(window: *const TestWindow) [2]u32 {
        const parents = window.core.views.items(.parent);
        return for (parents, 0..) |parent, row| {
            if (parent != Core.root) break .{ @intCast(row), parent };
        } else unreachable;
    }
};

test "a color that moves ends every transition that it alone started inside it, also those taken in before its own" {
    var stage: Reused.Stage = .filled;
    var with = options;
    with.sheet = ".card { color: #204060; transition: color 1s linear } .on { color: #6080a0 } .box { height: 4px; background: color-mix(in srgb, currentcolor 50%, #ffffff); transition: background-color 3s linear }";
    var window: TestWindow = try .init(testing.allocator, testing.io, Reused, .{ .stage = &stage }, with);
    defer window.deinit();
    for ([_]Reused.Stage{ .filled, .free, .whole, .on }) |next| {
        stage = next;
        window.invalidate();
        try window.frame();
    }
    const boxes, const card = Reused.rowsOf(&window);
    try testing.expect(boxes < card);
    try testing.expectEqual(1, window.core.scene.animations.active.items.len);

    var rest: Reused.Stage = .on;
    var still: TestWindow = try .init(testing.allocator, testing.io, Reused, .{ .stage = &rest }, with);
    defer still.deinit();
    try still.frame();
    for ([_]i96{ 500, 1000 }) |ms| {
        try window.runTimers(.fromNanoseconds(ms * std.time.ns_per_ms));
        try window.runFrameTimers();
        try window.frame();
        const ends = still.core.views.items(.tape)[Reused.rowsOf(&still)[0]].nodes.items(.paint)[1..4];
        for (ends, window.core.views.items(.tape)[boxes].nodes.items(.paint)[1..4]) |*end, *moved| {
            try testing.expectEqual(ms == 1000, std.meta.eql(end.background, moved.background));
        }
    }
}

test "a transition that waits for its delay to end goes on where a color that moves passes its start" {
    const rules = ".box { background: #406080; transition: background-color 1s linear 1s }";
    var shown: Shown = .{};
    try shown.init(size ++ moves ++ rules ++ " .page:hover .box { background: currentcolor }");
    defer shown.deinit();
    try shown.turn(.hover, true);
    for ([_]i96{ 0, 250, 500, 750, 1000 }) |ms| {
        try shown.stepTo(ms);
        try shown.expectSheet(&.{ size, ".box { background: #406080 }" });
    }
    try shown.stepTo(1500);
    try shown.expectSheet(&.{ size, ".box { background: #507090 }" });
}
