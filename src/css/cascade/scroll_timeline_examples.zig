//! Animations that follow a scroll container (scroll-animations-1), in windows
//! that a sheet styles. The numbers are those of web-platform-tests under
//! scroll-animations/, named beside each.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");

/// What the sheets of these tests start with: a scroll container of 200 by
/// 200 pixels inside a border, and an animation from an opacity of 0 to 0.8,
/// so that an element that shows 1, its own, has one that gives no value.
const base =
    \\@keyframes fade { from { opacity: 0 } to { opacity: 0.8 } }
    \\.port { display: block; width: 200px; height: 200px; border: 10px solid; overflow: scroll; box-sizing: content-box }
    \\.row { display: flex; flex-direction: row; width: 1800px; height: 200px }
    \\.space { width: 800px; height: 100px; flex: none } .tall { display: block; height: 1200px }
    \\.target { width: 100px; height: 100px; flex: none; animation: fade linear }
;

const target: examples.Element = .{ .box = .{ .id = .named("target"), .classes = examples.classes(&.{"target"}) } };

fn block(comptime name: []const u8, comptime children: []const examples.Element) examples.Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

fn open(root: *const examples.Element, sheet: []const u8) !TestWindow {
    var buffer: [4096]u8 = undefined;
    return examples.open(root, try std.mem.print(&buffer, "{s} {s}", .{ base, sheet }));
}

/// The clip of the element named `id`.
fn clipOf(window: *TestWindow, id: Tape.Id) u32 {
    const node = examples.find(window, id);
    return window.core.views.items(.tape)[Core.root].clipOf(node).?;
}

/// Scrolls the container named `id` to `offset` and draws the frame after it,
/// which runs no body and lays nothing out.
fn scrollTo(window: *TestWindow, id: Tape.Id, offset: geometry.Point) !void {
    _ = window.core.scrollTo(Core.root, clipOf(window, id), offset);
    try window.runFrameTimers();
    if (window.needsFrame()) {
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, window.core.stats.layouts);
    }
    try testing.expect(!window.hasFrameTimers());
}

/// How far through `fade` the element named `id` is, or null while its
/// animation gives no value.
fn progressOf(window: *const TestWindow, id: Tape.Id) ?f32 {
    const tape = &window.core.views.items(.tape)[Core.root];
    const opacity = if (tape.decorOf(examples.find(window, id))) |at| tape.decors.items[at].opacity else 1;
    return if (opacity == 1) null else opacity / 0.8;
}

fn expectProgress(expected: ?f32, window: *const TestWindow, id: Tape.Id) !void {
    const progress = progressOf(window, id);
    errdefer std.debug.print("expected {?d}, found {?d}\n", .{ expected, progress });
    if (expected == null or progress == null) return testing.expect(expected == null and progress == null);
    try testing.expectApproxEqAbs(expected.?, progress.?, 0.0005);
}

/// Checks that the animation of `target` runs from the offset `start` of the
/// container `port` to the offset `end`, down or across it, by three offsets
/// between them.
fn expectExtent(start: f32, end: f32, window: *TestWindow, way: enum { down, across }) !void {
    errdefer std.debug.print("expected {d} to {d}\n", .{ start, end });
    for ([_]f32{ 0.25, 0.5, 0.75 }) |share| {
        const offset = start + share * (end - start);
        try scrollTo(window, .named("port"), if (way == .down) .{ .y = offset } else .{ .x = offset });
        try expectProgress(share, window, .named("target"));
    }
}

const space = block("space", &.{});
/// A subject at 800 of a content 1700 wide.
const across = block("port", &.{block("row", &.{ space, target, space })});

test "a scroll moves an animation from the start of the scroll to its end, along the axis that scroll() names (§2.2.1)" {
    // The content is 1800 by 1500 pixels.
    const page = block("page", &.{block("port", &.{ target, block("row", &.{}), block("tall", &.{}) })});
    for ([_]struct { []const u8, geometry.Point, ?f32 }{
        .{ "scroll()", .{ .x = 0, .y = 0 }, 0 },
        .{ "scroll()", .{ .x = 0, .y = 325 }, 0.25 },
        .{ "scroll(block)", .{ .x = 400, .y = 650 }, 0.5 },
        .{ "scroll(y nearest)", .{ .x = 0, .y = 1300 }, 1 },
        .{ "scroll(inline)", .{ .x = 400, .y = 0 }, 0.25 },
        .{ "scroll(x)", .{ .x = 1600, .y = 0 }, 1 },
        .{ "scroll(self)", .{ .x = 400, .y = 400 }, null },
        // The root element scrolls nothing.
        .{ "scroll(root)", .{ .x = 400, .y = 400 }, null },
    }) |case| {
        errdefer std.debug.print("{s} at {any}\n", .{ case[0], case[1] });
        var buffer: [256]u8 = undefined;
        var window = try open(&page, try std.mem.print(&buffer, ".target {{ animation-timeline: {s} }}", .{case[0]}));
        defer window.deinit();
        try scrollTo(&window, .named("port"), case[1]);
        try expectProgress(case[2], &window, .named("target"));
    }
}

test "animation-range says where along a scroll an animation starts and ends, as web-platform-tests has it" {
    // scroll-timelines/scroll-timeline-range.html, whose container scrolls by
    // 1000 pixels, and relative lengths of an element whose font is 10 high.
    const page = block("port", &.{ target, block("tall", &.{}) });
    for ([_]struct { []const u8, f32, f32 }{
        .{ "25% 75%", 250, 750 },
        .{ "40px 700px", 40, 700 },
        .{ "calc(30% + 40px) calc(70% - 20px)", 340, 680 },
        .{ "5em calc(100% - 5em)", 50, 950 },
        .{ "2rem 50vw", 32, 160 },
        .{ "10vh calc(100% - 10vmin)", 24, 976 },
        .{ "10cqw calc(90cqh + 10cqi)", 32, 248 },
        .{ "min(20%, 5em) max(10px, 40%)", 50, 400 },
        .{ "clamp(1em, 40%, 300px) 900px", 300, 900 },
        .{ "100px", 100, 1000 },
        .{ "normal 500px", 0, 500 },
        .{ "normal", 0, 1000 },
        .{ "-20% 120%", -200, 1200 },
        // A scroll timeline has no ranges with names, and the whole stands in
        // their place.
        .{ "entry 20% exit 80%", 200, 800 },
        .{ "contain", 0, 1000 },
    }) |case| {
        errdefer std.debug.print("animation-range: {s}\n", .{case[0]});
        var buffer: [4096]u8 = undefined;
        var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &page }, .{
            .size = .{ .w = 320, .h = 240 },
            .sheet = try std.mem.print(&buffer, "{s} .port {{ font-size: 16px }} .tall {{ height: 1100px }} .target {{ font-size: 10px; animation-timeline: scroll(); animation-range: {s} }}", .{ base, case[0] }),
        });
        defer window.deinit();
        try window.frame();
        try expectExtent(case[1], case[2], &window, .down);
    }
}

test "the named ranges of a view timeline are where its subject comes into the scrollport and leaves it (§3.1)" {
    const large = ".target { width: 400px } ";
    for ([_]struct { []const u8, []const u8, f32, f32 }{
        // view-timelines/view-timeline-range.html
        .{ "", "cover 0% cover 100%", 600, 900 },
        .{ "", "contain 0% contain 100%", 700, 800 },
        .{ "", "entry 0% entry 100%", 600, 700 },
        .{ "", "entry-crossing 0% entry-crossing 100%", 600, 700 },
        .{ "", "exit 0% exit 100%", 800, 900 },
        .{ "", "exit-crossing 0% exit-crossing 100%", 800, 900 },
        .{ "", "contain -50% entry 200%", 650, 800 },
        .{ "", "entry exit", 600, 900 },
        .{ "", "0% 100%", 600, 900 },
        .{ "", "cover 20px cover 100px", 620, 700 },
        .{ "", "contain 20px contain 100px", 720, 800 },
        .{ "", "entry 20px entry 100px", 620, 700 },
        .{ "", "exit 20px exit 80px", 820, 880 },
        .{ "", "contain calc(0% + 2em) contain calc(100% - 20px)", 720, 780 },
        .{ "", "entry", 600, 700 },
        .{ "", "entry 25% 50%", 625, 750 },
        .{ "", "scroll", 0, 1600 },
        .{ "", "scroll 25% cover 100%", 400, 900 },
        .{ "", "normal", 600, 900 },
        // view-timelines/view-timeline-range-large-subject.html
        .{ large, "cover", 600, 1200 },
        .{ large, "contain", 800, 1000 },
        .{ large, "entry", 600, 800 },
        .{ large, "entry-crossing", 600, 1000 },
        .{ large, "exit", 1000, 1200 },
        .{ large, "exit-crossing", 800, 1200 },
        .{ large, "contain -50% entry 200%", 700, 1000 },
    }) |case| {
        errdefer std.debug.print("{s}animation-range: {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var window = try open(&across, try std.mem.print(&buffer, ".target {{ font-size: 10px; animation-timeline: view(inline); animation-range: {s} }} {s}", .{ case[1], case[0] }));
        defer window.deinit();
        try expectExtent(case[2], case[3], &window, .across);
    }
}

test "the insets of a view timeline move the edges its subject is seen between, and auto takes the scroll padding (§3.4.3)" {
    const named = "animation-timeline: --t; view-timeline: --t inline; view-timeline-inset: ";
    // view-timelines/view-timeline-inset.html and view-timeline-snapport.html
    for ([_]struct { []const u8, []const u8, f32, f32 }{
        .{ named, "0px 0px", 600, 900 },
        .{ named, "10px 20px", 620, 890 },
        .{ named, "10px", 610, 890 },
        .{ named, "0% 0%", 600, 900 },
        .{ named, "10% 20%", 640, 880 },
        .{ named, "10%", 620, 880 },
        .{ named, "auto", 600, 900 },
        .{ named, "1em 2em", 640, 880 },
        .{ named, "calc(10% + 1em) auto", 600, 860 },
        .{ named, "-10px auto", 600, 910 },
        .{ named, "auto } .port { scroll-padding-inline: 10px 20px", 620, 890 },
        .{ named, "auto 0px } .port { scroll-padding: 10%", 600, 880 },
        .{ "animation-timeline: ", "view(inline 10px 20px)", 620, 890 },
        .{ "animation-timeline: ", "view(1em x)", 620, 880 },
        .{ "animation-timeline: --t; view-timeline: ", "--t 10% 20% inline", 640, 880 },
        .{ "animation-timeline: --t; view-timeline: ", "--u inline 90px, --t x 10px", 610, 890 },
        .{ "animation-timeline: --t; view-timeline-axis: x; view-timeline-name: --u, --t; view-timeline-inset: ", "90px, auto 20px", 620, 900 },
    }) |case| {
        errdefer std.debug.print("{s}{s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var window = try open(&across, try std.mem.print(&buffer, ".target {{ font-size: 20px; {s}{s} }}", .{ case[0], case[1] }));
        defer window.deinit();
        try expectExtent(case[2], case[3], &window, .across);
    }
}

/// The names of the ranges of a view timeline, in the order `expectRanges`
/// takes them.
const range_names = "cover, contain, entry, entry-crossing, exit, exit-crossing";

/// Checks where the ranges of `range_names` start and end for `target`, which
/// `sheet` places in `root` and which has an animation over each.
fn expectRanges(expected: [6][2]f64, root: *const examples.Element, sheet: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = root }, .{
        .size = .{ .w = 600, .h = 600 },
        .sheet = try std.mem.print(&buffer,
            \\@keyframes fade {{ from {{ opacity: 0 }} to {{ opacity: 0.8 }} }}
            \\.port {{ display: block; width: 500px; height: 500px; overflow: auto }} .space {{ display: block; height: 550px }}
            \\.lead {{ display: block; height: 150px }} .holder {{ display: block }}
            \\.target {{ height: 100px; animation: fade linear, fade, fade, fade, fade, fade; animation-timeline: view(); animation-range: {s} }}
            \\{s}
        , .{ range_names, sheet }),
    });
    defer window.deinit();
    try window.frame();
    try expectRangesIn(expected, &window);
}

fn expectRangesIn(expected: [6][2]f64, window: *const TestWindow) !void {
    const tape = &window.core.views.items(.tape)[Core.root];
    const key = tape.nodes.items(.key)[examples.find(window, .named("target"))];
    var names = std.mem.tokenizeSequence(u8, range_names, ", ");
    for (expected, 1..) |extent, i| {
        const entry = window.core.scene.animations.entries.getPtr(.{ .element = key, .property = .transform, .animation = @intCast(i) }).?;
        const found = &entry.value.keyframes.timeline.?.measured.?.port.extent;
        errdefer std.debug.print("{s}: expected {d} to {d}, found {d} to {d}\n", .{ names.peek().?, extent[0], extent[1], found.start, found.end });
        try testing.expectApproxEqAbs(extent[0], found.start, 0.01);
        try testing.expectApproxEqAbs(extent[1], found.end, 0.01);
        _ = names.next();
    }
}

test "a subject that is positioned is where that puts it, and one that sticks stays in its ranges for as long" {
    const page = comptime block("port", &.{ space, block("around", &.{ block("lead", &.{}), block("holder", &.{target}) }), space });
    const sticky = ".around { display: block; height: 550px } .holder { position: sticky; height: 200px } .target { position: relative; top: 50px } ";
    const large = sticky ++ ".around { height: 1050px } .holder { height: 700px } .target { height: 600px } ";
    // view-timelines/view-timeline-relative-subject.html and those of
    // view-timeline-abspos-* and sticky/, by the test's name
    for ([_]struct { []const u8, []const u8, [6][2]f64 }{
        .{ "in flow", ".around { display: block; height: 550px }", .{ .{ 200, 800 }, .{ 300, 700 }, .{ 200, 300 }, .{ 200, 300 }, .{ 700, 800 }, .{ 700, 800 } } },
        .{ "relative-subject", ".around { display: block; height: 550px } .target { position: relative; top: 300px; left: 40px }", .{ .{ 500, 1100 }, .{ 600, 1000 }, .{ 500, 600 }, .{ 500, 600 }, .{ 1000, 1100 }, .{ 1000, 1100 } } },
        .{ "relative-ancestor", ".around { display: block; height: 550px } .holder { position: relative; top: 300px }", .{ .{ 500, 1100 }, .{ 600, 1000 }, .{ 500, 600 }, .{ 500, 600 }, .{ 1000, 1100 }, .{ 1000, 1100 } } },
        .{ "abspos-subject", ".around { display: block; height: 550px; position: relative } .target { position: absolute; top: 450px }", .{ .{ 500, 1100 }, .{ 600, 1000 }, .{ 500, 600 }, .{ 500, 600 }, .{ 1000, 1100 }, .{ 1000, 1100 } } },
        .{ "abspos-outside-scroll-range", ".around { display: block; height: 550px } .port { position: relative } .target { position: absolute; top: -100px; height: 700px }", .{ .{ -600, 600 }, .{ -100, 100 }, .{ -600, -100 }, .{ -600, 100 }, .{ 100, 600 }, .{ -100, 600 } } },
        // The holder scrolls, and its scroll does not move the subject.
        .{ "abspos-containing-block-outside-scroller", ".port { position: relative } .around { display: block } .holder { height: 200px; overflow: auto } .target { position: absolute; top: 600px }", .{ .{ 100, 700 }, .{ 200, 600 }, .{ 100, 200 }, .{ 100, 200 }, .{ 600, 700 }, .{ 600, 700 } } },
        .{ "sticky-offscreen-1", sticky ++ ".holder { top: 400px }", .{ .{ 250, 1050 }, .{ 550, 950 }, .{ 250, 550 }, .{ 250, 550 }, .{ 950, 1050 }, .{ 950, 1050 } } },
        .{ "sticky-offscreen-2", sticky ++ ".holder { top: -100px; bottom: -100px }", .{ .{ 100, 1050 }, .{ 350, 750 }, .{ 100, 350 }, .{ 100, 350 }, .{ 750, 1050 }, .{ 750, 1050 } } },
        .{ "sticky-offscreen-3", sticky ++ ".holder { top: 375px; bottom: -125px }", .{ .{ 100, 1050 }, .{ 550, 950 }, .{ 100, 550 }, .{ 100, 550 }, .{ 950, 1050 }, .{ 950, 1050 } } },
        .{ "sticky-offscreen-4", sticky ++ ".holder { top: 600px }", .{ .{ 450, 1050 }, .{ 550, 950 }, .{ 450, 550 }, .{ 450, 550 }, .{ 950, 1050 }, .{ 950, 1050 } } },
        .{ "sticky-offscreen-5", sticky ++ ".holder { top: -200px; bottom: -200px }", .{ .{ 250, 850 }, .{ 350, 750 }, .{ 250, 350 }, .{ 250, 350 }, .{ 750, 850 }, .{ 750, 850 } } },
        .{ "sticky-offscreen-6", large ++ ".holder { top: -200px; bottom: -200px }", .{ .{ 100, 1550 }, .{ 750, 850 }, .{ 100, 750 }, .{ 100, 850 }, .{ 850, 1550 }, .{ 750, 1550 } } },
        .{ "sticky-offscreen-7", large ++ ".holder { top: -100px; bottom: -100px }", .{ .{ 100, 1550 }, .{ 600, 1050 }, .{ 100, 600 }, .{ 100, 1050 }, .{ 1050, 1550 }, .{ 600, 1550 } } },
        .{ "sticky-containing-block-clamp", sticky ++ ".around { height: 400px } .holder { top: 300px; bottom: -100px }", .{ .{ 100, 900 }, .{ 350, 800 }, .{ 100, 350 }, .{ 100, 350 }, .{ 800, 900 }, .{ 800, 900 } } },
        // It sticks along the other axis alone.
        .{ "sticky-orthogonal-axis-only", sticky ++ ".holder { left: 0 }", .{ .{ 250, 850 }, .{ 350, 750 }, .{ 250, 350 }, .{ 250, 350 }, .{ 750, 850 }, .{ 750, 850 } } },
        .{ "intermediate-transform", ".around { display: block; height: 550px } .holder { transform: translateY(90px) scale(2) }", .{ .{ 200, 800 }, .{ 300, 700 }, .{ 200, 300 }, .{ 200, 300 }, .{ 700, 800 }, .{ 700, 800 } } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try expectRanges(case[2], &page, case[1]);
    }
}
