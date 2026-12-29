//! Animations that follow a scroll container (scroll-animations-1), in windows
//! that a sheet styles. The numbers are those of web-platform-tests under
//! scroll-animations/, named beside each.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const inherit = @import("../../inherit.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const Harness = @import("../../testing.zig").Harness;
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
    try testing.expectEqual(0, try layoutsAt(window, id, offset));
}

/// How often the frame lays out that shows the container named `id` scrolled
/// to `offset`. It runs no body, and none follows it.
fn layoutsAt(window: *TestWindow, id: Tape.Id, offset: geometry.Point) !u64 {
    _ = window.core.scrollTo(Core.root, clipOf(window, id), offset);
    try window.runFrameTimers();
    if (!window.needsFrame()) return 0;
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    const layouts = window.core.stats.layouts;
    try window.runFrameTimers();
    try testing.expect(!window.needsFrame() and !window.hasFrameTimers());
    return layouts;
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
        // Each range of a scroll timeline is the whole.
        .{ "entry 20% exit 80%", 200, 800 },
        .{ "contain", 0, 1000 },
        // A zoom of the element multiplies its lengths, and no percentage.
        .{ "40px 350px } .target { zoom: 2; margin-bottom: -50px", 80, 700 },
        .{ "2em 50% } .target { zoom: 2; margin-bottom: -50px", 40, 500 },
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
        .{ "", "entry min(50%, 20px) entry max(10%, 9em)", 620, 690 },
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
        .{ named, "min(10%, 15px) max(10%, 1.5em)", 630, 885 },
        .{ named, "auto } .port { scroll-padding-inline: min(10%, 10px) max(5%, 20px)", 620, 890 },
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
fn expectRanges(expected: [6][2]f64, root: *const examples.Element, scale: f32, sheet: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = root }, .{
        .size = .{ .w = 600, .h = 600 },
        .scale = scale,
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
        const found = &entry.value.keyframes.timeline.?.extent;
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
        for ([_]f32{ 1, 1.5 }) |scale| try expectRanges(case[2], &page, scale, case[1]);
    }
}

test "a timeline across a container that runs right to left starts at its right (§2.1)" {
    // One that lays out from the right and scrolls to the right of where it
    // stands unscrolled, as the row fills it from the left.
    const reversed = ".port { direction: rtl; display: flex; flex-direction: row; justify-content: flex-end; width: 200px } .row { flex: none; width: 1700px } ";
    const page = comptime block("port", &.{block("row", &.{ space, target, block("rest", &.{}) })});
    for ([_]struct { []const u8, f32, f32 }{
        // scroll-timelines/current-time-writing-modes.html
        .{ "scroll(inline)", 1500, 0 },
        .{ "scroll(x)", 1500, 0 },
        .{ "scroll(inline); animation-range: 300px 100%", 1200, 0 },
        // The subject is 800 from the right, and 1500 is where the port shows
        // that end.
        .{ "view(inline)", 900, 600 },
        .{ "view(x)", 900, 600 },
        .{ "view(inline); animation-range: entry", 900, 800 },
        .{ "view(inline 10px 20px)", 880, 610 },
        // css/view-timeline-inset-animation.html, auto, inline, rtl
        .{ "view(inline) } .port { scroll-padding-right: 10px; scroll-padding-left: 20px", 880, 610 },
        .{ "view(inline) } .port { scroll-padding-right: 10px", 900, 610 },
        // A target that runs the other way in it changes nothing.
        .{ "view(inline 10px 20px); direction: ltr", 880, 610 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var window = try open(&page, try std.mem.print(&buffer, "{s} .rest {{ width: 800px; flex: none }} .target {{ animation-timeline: {s} }}", .{ reversed, case[0] }));
        defer window.deinit();
        try expectExtent(case[1], case[2], &window, .across);
    }
    // The ranges of one that sticks are those of its mirror image.
    const sticky = comptime block("port", &.{block("row", &.{ space, block("around", &.{block("holder", &.{target})}), space })});
    const across_ranges = ".space { width: 550px; height: 100px } .around { width: 550px; padding-inline-start: 150px } .holder { position: sticky; inset-inline-start: 400px; width: 200px } .target { width: 100px; position: relative; inset-inline-start: 50px; animation-timeline: view(inline) } .port { flex-direction: row; display: flex } .row { flex: none; display: flex; flex-direction: row; width: 1650px } ";
    const expected: [6][2]f64 = .{ .{ 250, 1050 }, .{ 550, 950 }, .{ 250, 550 }, .{ 250, 550 }, .{ 950, 1050 }, .{ 950, 1050 } };
    for ([_]f32{ 1, 1.5 }) |scale| {
        try expectRanges(expected, &sticky, scale, across_ranges);
        try expectRanges(expected, &sticky, scale, across_ranges ++ ".port { direction: rtl; justify-content: flex-end }");
    }
    // In one that does not scroll, and in the window, a view starts there too.
    const still = comptime block("port", &.{target});
    for ([_]struct { []const u8, f32 }{
        .{ ".port { direction: rtl }", 2.0 / 3.0 },
        .{ ".port { direction: rtl } .target { margin-inline-start: 50px }", 0.5 },
        .{ ".port { direction: rtl; overflow: clip; width: 100%; border: none }", 8.0 / 9.0 },
        .{ ".port { direction: ltr; overflow: clip; width: 100%; border: none }", 8.0 / 9.0 },
        .{ ".port { direction: ltr; overflow: clip; width: 100%; border: none } .target { margin-inline-start: 350px }", 0.5 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var window = try open(&still, try std.mem.print(&buffer, ".target {{ animation-timeline: view(inline) }} {s}", .{case[0]}));
        defer window.deinit();
        try expectProgress(case[1], &window, .named("target"));
    }
}

test "a sticky box moves the ranges of its subject by whole device pixels, as it is drawn" {
    // view-timelines/view-timeline-sticky-subpixel-adjustment.html
    const page = comptime block("port", &.{ space, block("around", &.{ block("lead", &.{}), block("holder", &.{target}) }), space });
    const sticky = ".around { display: block; height: 550px } .holder { position: sticky; height: 200px } .target { position: relative; top: 50px } ";
    try expectRanges(.{ .{ 250, 1050.5 }, .{ 550.5, 950.5 }, .{ 250, 550.5 }, .{ 250, 550.5 }, .{ 950.5, 1050.5 }, .{ 950.5, 1050.5 } }, &page, 2, sticky ++ ".around { height: 550.5px } .holder { top: 400px }");
    try expectRanges(.{ .{ 100, 850.5 }, .{ 350.5, 750.5 }, .{ 100, 350.5 }, .{ 100, 350.5 }, .{ 750.5, 850.5 }, .{ 750.5, 850.5 } }, &page, 2, sticky ++ ".lead { height: 150.5px } .holder { bottom: -100px }");
}

test "a keyframe stands at a point of a named range of the timeline, and follows the range when a layout moves it (appendix A)" {
    // css/timeline-range-name-offset-in-keyframes.tentative.html
    const page = comptime block("port", &.{ block("lead", &.{}), target, block("lead", &.{}) });
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &page }, .{
        .size = .{ .w = 400, .h = 400 },
        .sheet =
        \\@keyframes fade { entry 0%, exit 100% { opacity: 0 } entry 100%, exit 0% { opacity: 0.8 } }
        \\.port { display: block; width: 100%; height: 100%; overflow-y: scroll } .lead { display: block; height: 600px }
        \\.target { height: 200px; animation: linear 1s both fade; animation-timeline: --foo; view-timeline-name: --foo }
        ,
    });
    defer window.deinit();
    try window.frame();
    for ([_][2]f32{ .{ 200, 0 }, .{ 300, 0.5 }, .{ 400, 1 }, .{ 500, 1 }, .{ 600, 1 }, .{ 700, 0.5 }, .{ 800, 0 }, .{ 400, 1 } }) |step| {
        try scrollTo(&window, .named("port"), .{ .y = step[0] });
        try testing.expectApproxEqAbs(0.8 * step[1], opacityOf(&window), 0.0005);
    }
    // The port is 100 shorter, so the subject comes in 100 later.
    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try testing.expectApproxEqAbs(0.4, opacityOf(&window), 0.0005);
    try scrollTo(&window, .named("port"), .{ .y = 700 });
    try testing.expectApproxEqAbs(0.4, opacityOf(&window), 0.0005);
}

fn opacityOf(window: *const TestWindow) f32 {
    const tape = &window.core.views.items(.tape)[Core.root];
    return if (tape.decorOf(examples.find(window, .named("target")))) |at| tape.decors.items[at].opacity else 1;
}

test "keyframes that stand outside the animation move it too, and only a property with none at or past an end takes its own value there" {
    // css/view-timeline-keyframe-boundary-interpolation.html, with a width and
    // a gap in the place of two sides of a margin, which zui moves as one.
    const page = comptime block("port", &.{target});
    var window = try open(&page,
        \\@keyframes anim { cover 0% { opacity: 0; width: 0px } cover 100% { opacity: 1; gap: 0px } }
        \\.port { width: 300px } .target { margin: 800px 10px; width: 20px; gap: 10px; animation: anim auto both linear; animation-timeline: --t1; animation-range: contain; view-timeline: --t1 block }
    );
    defer window.deinit();
    for ([_][4]f32{ .{ 700, 1.0 / 3.0, 10, 10 }, .{ 750, 0.5, 15, 7.5 }, .{ 800, 2.0 / 3.0, 20, 5 } }) |step| {
        try testing.expectEqual(1, try layoutsAt(&window, .named("port"), .{ .y = step[0] }));
        try testing.expectApproxEqAbs(step[1], opacityOf(&window), 0.0005);
        const node = examples.find(&window, .named("target"));
        const nodes = window.core.views.items(.tape)[Core.root].nodes.slice();
        try testing.expectApproxEqAbs(step[2], nodes.items(.rect)[node].w, 0.001);
        try testing.expectApproxEqAbs(step[3], nodes.items(.layout)[node].gap, 0.001);
    }
}

test "which keyframes an animation runs through: all on a scroll, those of a range its timeline has, and none that name one on the clock" {
    // The subject is 100 long in a port of 200, so it covers 600 to 900, its
    // contain range is 700 to 800, and 750 is half way through both.
    const view = ".target { animation-timeline: view(inline) } ";
    const cases = [_]struct { []const u8, []const u8, f32, f32 }{
        .{ "cover 0% { opacity: 0 } cover 100% { opacity: 0.8 }", view, 675, 0.2 },
        .{ "contain 0% { opacity: 0 } contain 100% { opacity: 0.8 }", view, 725, 0.2 },
        // Those with a percentage come first at one offset, and a range that
        // comes later in the rule wins past it.
        .{ "0% { opacity: 0 } entry 100% { opacity: 0.4 } contain 0% { opacity: 0.8 } to { opacity: 0.8 }", view, 650, 0.2 },
        .{ "0% { opacity: 0 } entry 100% { opacity: 0.4 } contain 0% { opacity: 0.8 } to { opacity: 0.8 }", view, 750, 0.8 },
        // css/merge-timeline-offset-keyframes.html: the second `entry 100%`
        // takes the place of the first, after `contain 0%`.
        .{ "entry 0% { opacity: 0 } entry 100% { opacity: 1 } contain 0% { opacity: 0.8 } entry 100% { opacity: 0.5 }", view, 650, 0.4 },
        .{ "entry 0% { opacity: 0 } entry 100% { opacity: 1 } contain 0% { opacity: 0.8 } entry 100% { opacity: 0.5 }", view, 750, 0.5 + (0.5 * 0.25) },
        // A delay takes its share of the timeline before the first iteration.
        .{ "cover 0% { opacity: 0 } cover 100% { opacity: 0.8 }", view ++ ".target { animation-duration: 1s; animation-delay: 1s }", 825, 0.6 },
        .{ "entry 0% { opacity: 0.2 } exit 100% { opacity: 0.6 }", view ++ ".target { animation-range: contain }", 725, 0.2 + (0.4 * 125.0 / 300.0) },
        // timeline-offset-keyframes-zero-length-attachment-range.html
        .{ "from { opacity: 0.2 } cover 0% { opacity: 0.4 } to { opacity: 0.6 }", view ++ ".target { animation-range: contain 50% contain 50% }", 850, 0.6 },
        // A timeline of a view has no `fill`.
        .{ "0% { opacity: 0 } fill 0% { opacity: 0.6 } fill 100% { opacity: 0.6 } 100% { opacity: 0.8 }", view, 675, 0.2 },
        // css/timeline-offset-keyframes-with-scroll-timeline.html
        .{ "cover 100% { opacity: 0.8 } cover 0% { opacity: 0 } 50% { opacity: 0.4 }", ".target { animation-timeline: scroll(inline) } ", 400, 0.2 },
        // css/timeline-offset-keyframes-with-document-timeline.html
        .{ "from { opacity: 0.2 } cover 0% { opacity: 0.9 } cover 100% { opacity: 0.9 } to { opacity: 0.6 }", ".target { animation-duration: 1s; animation-delay: -0.5s; animation-play-state: paused } ", 0, 0.4 },
        // css/named-range-keyframes-with-document-timeline.tentative.html:
        // `enter` is the name of no range, and its keyframe is invalid.
        .{ "from { opacity: 0 } enter 0% { opacity: 0.8 } to { opacity: 0.8 }", view, 750, 0.4 },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case[0], case[1] });
        var buffer: [2048]u8 = undefined;
        var window = try open(&across, try std.mem.print(&buffer, "@keyframes own {{ {s} }} .target {{ animation: own linear both }} {s}", .{ case[0], case[1] }));
        defer window.deinit();
        try scrollTo(&window, .named("port"), .{ .x = case[2] });
        try testing.expectApproxEqAbs(case[3], opacityOf(&window), 0.0005);
    }
}

test "custom properties, font sizes and lengths of a font in keyframes stand at the points of a range too" {
    for ([_][]const u8{
        "@keyframes own { entry 100% { --o: 0.2 } exit 0% { --o: 0.6 } } .target { opacity: var(--o) }",
        "@keyframes own { exit 0% { font-size: 60px } entry 100% { font-size: 20px } } .target { opacity: calc(1em / 100px) }",
        "@keyframes own { entry 100% { opacity: calc(2em / 100px) } exit 0% { opacity: calc(6em / 100px) } } .target { font-size: 10px }",
        "@keyframes own { entry 100% { --s: 20px; } exit 0% { --s: 60px; } } @property --s { syntax: '<length>'; inherits: false; initial-value: 0px } .target { opacity: calc(var(--s) / 100px) }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var buffer: [2048]u8 = undefined;
        var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &across }, .{
            .size = .{ .w = 800, .h = 600 },
            .sheet = try std.mem.print(&buffer,
                \\@property --o {{ syntax: '<number>'; inherits: false; initial-value: 1 }}
                \\.port {{ width: 25%; height: 200px; overflow: scroll }} .row {{ display: flex; flex-direction: row; width: 1800px; height: 100px }} .space {{ width: 800px; flex: none }}
                \\.target {{ width: 100px; flex: none; animation: own linear both; animation-timeline: view(inline) }} {s}
            , .{sheet}),
        });
        defer window.deinit();
        try window.frame();
        for ([_][2]f32{ .{ 700, 0.2 }, .{ 725, 0.3 }, .{ 750, 0.4 }, .{ 800, 0.6 } }) |step| {
            _ = try layoutsAt(&window, .named("port"), .{ .x = step[0] });
            try testing.expectApproxEqAbs(step[1], opacityOf(&window), 0.0005);
        }
        // A port of 300 has the subject inside it from 600 on.
        try window.resize(.{ .w = 1200, .h = 600 }, 1);
        try window.frame();
        for ([_][2]f32{ .{ 600, 0.2 }, .{ 700, 0.4 }, .{ 750, 0.5 } }) |step| {
            _ = try layoutsAt(&window, .named("port"), .{ .x = step[0] });
            try testing.expectApproxEqAbs(step[1], opacityOf(&window), 0.0005);
        }
    }
}

test "a timeline is of the nearest container that scrolls along its axis and moves the element" {
    // The outer port scrolls down by 1000 and the inner one across by 600.
    const page = comptime block("page", &.{block("outer", &.{
        block("inner", &.{ target, block("wide", &.{}) }), block("tall", &.{}),
    })});
    const layout = ".page { width: 400px; height: 400px } .outer { display: block; width: 300px; height: 300px; overflow: clip scroll } " ++
        ".inner { display: block; width: 200px; height: 200px; overflow: scroll clip } .wide { width: 800px; height: 10px } .tall { height: 1100px } ";
    for ([_]struct { []const u8, Tape.Id, geometry.Point, ?f32 }{
        // view-timelines/view-timeline-source-single-axis-inner.html and -outer
        .{ "scroll(inline)", .named("inner"), .{ .x = 150 }, 0.25 },
        .{ "scroll(block)", .named("outer"), .{ .y = 250 }, 0.25 },
        .{ "scroll(inline)", .named("outer"), .{ .y = 250 }, 0 },
        .{ "view(x)", .named("inner"), .{ .x = 25 }, 0.75 },
        .{ "view(y)", .named("outer"), .{ .y = 25 }, 0.8125 },
        // css/scroll-timeline-nearest-with-absolute-positioned-element.html
        .{ "scroll(inline) } .target { position: absolute", .named("inner"), .{ .x = 300 }, null },
        .{ "scroll(inline) } .target { position: absolute } .inner { position: relative", .named("inner"), .{ .x = 300 }, 0.5 },
        .{ "scroll(block) } .target { position: absolute } .outer { position: relative", .named("outer"), .{ .y = 500 }, 0.5 },
        // Nothing scrolls it but the window, 600 pixels high, which stands still.
        .{ "view(block) } .target { position: absolute", .named("outer"), .{ .y = 500 }, 6.0 / 7.0 },
        .{ "view(block 500px 0px) } .target { position: absolute", .named("outer"), .{ .y = 500 }, null },
        // One that has nothing to scroll is found all the same, and its
        // timeline is inactive (§2.1).
        .{ "scroll(block) } .inner { overflow-y: scroll", .named("outer"), .{ .y = 500 }, null },
        // A view is through it wherever it is.
        .{ "view(block) } .inner { overflow-y: scroll", .named("outer"), .{ .y = 500 }, 2.0 / 3.0 },
        // Hidden overflow makes a container that no person scrolls, and
        // `clip` and paint containment make none (css-overflow-3 §3.1).
        .{ "scroll(block) } .inner { overflow: hidden", .named("outer"), .{ .y = 500 }, null },
        .{ "scroll(block) } .inner { overflow: hidden; height: 50px", .named("outer"), .{ .y = 500 }, 0 },
        .{ "scroll(block) } .inner { overflow: scroll hidden; height: 50px", .named("outer"), .{ .y = 500 }, 0 },
        .{ "scroll(block) } .inner { overflow: hidden; height: 50px; contain: paint", .named("outer"), .{ .y = 500 }, 0 },
        .{ "scroll(block) } .inner { overflow: clip; height: 50px", .named("outer"), .{ .y = 500 }, 500.0 / 850.0 },
        .{ "scroll(block) } .inner { overflow: visible clip; height: 50px", .named("outer"), .{ .y = 500 }, 500.0 / 850.0 },
        .{ "scroll(block) } .inner { overflow: visible; height: 50px; contain: paint", .named("outer"), .{ .y = 500 }, 500.0 / 850.0 },
        // It could scroll by 100, its last margin among them.
        .{ "scroll(block); animation-range: -100px 100% } .wide { margin-bottom: 40px } .inner { overflow: hidden; height: 50px", .named("outer"), .{ .y = 500 }, 0.5 },
        .{ "view(block) } .inner { overflow: hidden", .named("outer"), .{ .y = 500 }, 2.0 / 3.0 },
        .{ "scroll(root)", .named("outer"), .{ .y = 500 }, null },
        .{ "scroll(root) } .page { overflow: scroll; height: 200px", .named("page"), .{ .y = 25 }, 0.25 },
        .{ "scroll(self) } .target { overflow: scroll", .named("outer"), .{ .y = 500 }, null },
    }) |case| {
        errdefer std.debug.print("animation-timeline: {s}, {any}\n", .{ case[0], case[2] });
        var buffer: [4096]u8 = undefined;
        var window = try open(&page, try std.mem.print(&buffer, "{s} .target {{ animation-timeline: {s} }}", .{ layout, case[0] }));
        defer window.deinit();
        try scrollTo(&window, case[1], case[2]);
        try expectProgress(case[3], &window, .named("target"));
    }
}

test "a name is a timeline of the element itself, of the nearest around it or of the last that has it, and a scroll before a view before the pointer (§4.2)" {
    // Each port scrolls by 1000, and the pointer is at 100 of its 200.
    const page = comptime block("page", &.{
        block("first", &.{block("tall", &.{})}),
        block("port", &.{ block("lead", &.{target}), block("tall", &.{}) }),
        block("last", &.{ block("lead", &.{}), block("tall", &.{}) }),
    });
    const layout = ".page { display: flex; flex-direction: row } .first, .last { display: block; width: 200px; height: 200px; overflow: scroll } .tall { height: 1100px } .first .tall { height: 1200px } .port { border: none } .lead { display: block; height: 100px } .target { height: 50px } ";
    // The first is at 100, the port at 200 and the last at 300.
    for ([_]struct { []const u8, ?f32 }{
        .{ ".port { scroll-timeline: --t }", 0.2 },
        .{ ".first { scroll-timeline: --t }", 0.1 },
        .{ ".first, .last { scroll-timeline: --t }", 0.3 },
        .{ ".first, .port, .last { scroll-timeline: --t }", 0.2 },
        .{ ".first { scroll-timeline: --t } .last { scroll-timeline: --t x }", null },
        // The lead of the last comes after it in tree order, and left it at 100.
        .{ ".last .lead { view-timeline: --t } .last { scroll-timeline: --t y } .target { animation-fill-mode: both }", 1 },
        // The nearest is the target's own, which left the port at 50.
        .{ ".port { scroll-timeline: --t } .target { view-timeline: --t; animation-fill-mode: both }", 1 },
        .{ ".port { scroll-timeline: --t; view-timeline: --t; pointer-timeline: --t x }", 0.2 },
        // The window is 600 pixels high, and the port at its top.
        .{ ".port { view-timeline: --t; pointer-timeline: --t x }", 0.75 },
        .{ ".port { pointer-timeline: --t x }", 0.5 },
        // An element with a name that scrolls nothing has one that is inactive.
        .{ ".lead { scroll-timeline: --t } .port { scroll-timeline: --t }", null },
        .{ ".port { scroll-timeline: --other }", null },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [2048]u8 = undefined;
        var window = try open(&page, try std.mem.print(&buffer, "{s} .target {{ animation-timeline: --t }} {s}", .{ layout, case[0] }));
        defer window.deinit();
        try window.dispatch(.{ .pointer_move = .{ .x = 300, .y = 100 } });
        inline for (.{ "first", "port", "last" }, 1..) |name, i| try scrollTo(&window, .named(name), .{ .y = 100 * i });
        try expectProgress(case[1], &window, .named("target"));
    }
}

/// Three containers that scroll by 1000 each, the second inside the first:
/// `target` stands beside the first, and `leaf` beside the second in `inner`,
/// which has an animation of its own.
const scoped = block("page", &.{
    block("first", &.{ target, block("one", &.{ block("inner", &.{ block("leaf", &.{}), block("two", &.{block("tall", &.{})}) }), block("tall", &.{}) }) }),
    block("second", &.{block("three", &.{block("tall", &.{})})}),
});

const scoped_sheet =
    \\.page, .first, .second { display: block } .one, .two, .three { display: block; width: 200px; height: 100px; overflow: scroll; border: none }
    \\.tall { height: 1100px } .one .tall { height: 900px } .two .tall { height: 1100px } .inner { display: block; height: 200px }
    \\.target, .leaf, .inner { animation: fade linear; animation-timeline: --t } .leaf { display: block; height: 100px }
;

/// Opens `scoped` with the containers scrolled by a tenth, two and three.
fn openScoped(sheet: []const u8) !TestWindow {
    var buffer: [2048]u8 = undefined;
    var window = try open(&scoped, try std.mem.print(&buffer, "{s} {s}", .{ scoped_sheet, sheet }));
    errdefer window.deinit();
    inline for (.{ "one", "two", "three" }, 1..) |name, i| try scrollTo(&window, .named(name), .{ .y = 100 * i });
    return window;
}

test "timeline-scope keeps a name inside an element, for a timeline in it and for an animation in it (§4.2)" {
    // css/timeline-scope.html and the pages beside it. What `target`, `leaf`
    // and `inner` show.
    for ([_]struct { []const u8, [3]?f32 }{
        .{ ".three { scroll-timeline: --t }", @splat(0.3) },
        .{ ".first { timeline-scope: --t } .one { scroll-timeline: --t }", @splat(0.1) },
        .{ ".first { timeline-scope: --t } .three { scroll-timeline: --t }", @splat(null) },
        .{ ".first { timeline-scope: --u } .three { scroll-timeline: --t }", @splat(0.3) },
        .{ ".first { timeline-scope: --u, --t } .three { scroll-timeline: --t }", @splat(null) },
        .{ ".first { timeline-scope: --t; timeline-scope: none } .three { scroll-timeline: --t }", @splat(0.3) },
        .{ ".first { --s: --t; timeline-scope: var(--s) } .three { scroll-timeline: --t }", @splat(null) },
        // It does not inherit, and with `inherit` the parent's stands.
        .{ ".page { timeline-scope: --t } .three { scroll-timeline: --t }", @splat(0.3) },
        .{ ".page { timeline-scope: --t } .first { timeline-scope: inherit } .three { scroll-timeline: --t }", @splat(null) },
        // One in the scope of another element, or of its own, is not found.
        .{ ".one, .three { scroll-timeline: --t } .second { timeline-scope: --t }", @splat(0.1) },
        .{ ".one, .three { scroll-timeline: --t } .three { timeline-scope: --t }", @splat(0.1) },
        .{ ".one { scroll-timeline: --t; timeline-scope: --t } .first { timeline-scope: --t }", .{ null, 0.1, 0.1 } },
        // The last in tree order, and the nearest around before it.
        .{ ".first { timeline-scope: --t } .two, .three { scroll-timeline: --t }", @splat(0.2) },
        .{ ".first { timeline-scope: --t } .one, .two, .three { scroll-timeline: --t }", .{ 0.2, 0.1, 0.1 } },
        // An element is in its own scope.
        .{ ".inner { timeline-scope: --t } .one, .two { scroll-timeline: --t }", .{ 0.1, 0.2, 0.2 } },
        .{ ".inner { timeline-scope: --t } .one, .three { scroll-timeline: --t }", .{ 0.3, null, null } },
        .{ ".first { timeline-scope: all } .three { scroll-timeline: --t }", @splat(null) },
        .{ ".first, .inner { timeline-scope: all } .one, .two { scroll-timeline: --t }", .{ 0.1, 0.2, 0.2 } },
        // One with nothing to scroll is found, whatever is around and inside
        // it (css/timeline-scope-nested-self-declared.html).
        .{ ".page { timeline-scope: --t } .inner { timeline-scope: --t; scroll-timeline: --t; overflow: auto } .two { view-timeline: --t }", @splat(null) },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try openScoped(case[0]);
        defer window.deinit();
        inline for (.{ "target", "leaf", "inner" }, case[1]) |name, expected| {
            errdefer std.debug.print("{s}: ", .{name});
            try expectProgress(expected, &window, .named(name));
        }
    }
}

test "a scope that comes and goes moves an animation to another timeline in the same frame" {
    var window = try openScoped(".one, .three { scroll-timeline: --t } @media (prefers-reduced-motion) { .second { timeline-scope: --t } }");
    defer window.deinit();
    try expectProgress(0.3, &window, .named("target"));
    for ([_]bool{ true, false, true }) |is_scoped| {
        window.setPreferences(.{ .is_motion_reduced = is_scoped });
        try window.frame();
        try expectProgress(if (is_scoped) 0.1 else 0.3, &window, .named("target"));
        try testing.expectEqual(0, window.core.stats.views_rendered);
    }

    var hovered = try openScoped(".one, .three { scroll-timeline: --t } .second:hover { timeline-scope: --t }");
    defer hovered.deinit();
    const second = examples.rect(&hovered, .named("second"));
    for ([_]bool{ true, false, true }) |is_scoped| {
        try hovered.dispatch(.{ .pointer_move = .{ .x = 5, .y = if (is_scoped) second.y + 5 else second.y - 5 } });
        try hovered.runFrameTimers();
        try hovered.frame();
        try expectProgress(if (is_scoped) 0.1 else 0.3, &hovered, .named("target"));
        try testing.expectEqual(0, hovered.core.stats.views_rendered);
    }
}

/// How far through `fade` the box is that `which` generates for the element
/// named `id`.
fn generatedProgress(window: *const TestWindow, id: Tape.Id, which: Tape.Generated) ?f32 {
    const tape = &window.core.views.items(.tape)[Core.root];
    const box = Tape.generatedBoxes(tape.nodes.slice(), examples.find(window, id))[@backingInt(which)].?;
    const opacity = if (tape.decorOf(box)) |at| tape.decors.items[at].opacity else 1;
    return if (opacity == 1) null else opacity / 0.8;
}

test "a generated box names a timeline, scopes a name for itself alone, and follows its element's scroll" {
    for ([_]struct { []const u8, ?f32 }{
        // css/timeline-scope-on-pseudo.html
        .{ ".one { scroll-timeline: --t } .one::before { content: ''; timeline-scope: --t }", 0.1 },
        .{ ".one { scroll-timeline: --t; timeline-scope: --t } .one::before { content: ''; timeline-scope: --u }", null },
        // css/scroll-timeline-on-pseudo-002.html and
        // css/view-timeline-pseudo-on-scroller-002.html
        .{ ".second { timeline-scope: --u } .second::after { display: block; width: 20px; height: 20px; overflow: hidden; content: 'a a a a a a a a'; scroll-timeline: --t }", 0 },
        .{ ".second::after { display: block; width: 20px; height: 200px; overflow: hidden; content: 'a a a a a a a a'; scroll-timeline: --t }", null },
        .{ ".three::before { display: block; height: 150px; content: ''; view-timeline: --t }", null },
        .{ ".three::before { display: block; height: 400px; content: ''; view-timeline: --t }", 0.8 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var window = try openScoped(case[0]);
        defer window.deinit();
        try expectProgress(case[1], &window, .named("target"));
    }
    for ([_]struct { []const u8, ?f32 }{
        // css/pseudo-on-scroller.html and those beside it. Three is at 300,
        // and its box makes what it scrolls 100 longer.
        .{ "display: block; height: 100px; animation-timeline: scroll()", 300.0 / 1100.0 },
        .{ "display: block; height: 100px; animation-timeline: --t", 300.0 / 1100.0 },
        .{ "display: block; height: 400px; animation-timeline: view()", 0.8 },
        .{ "display: block; height: 100px; animation-timeline: --t; timeline-scope: --t", null },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var window = try openScoped(try std.mem.print(&buffer, ".three {{ scroll-timeline: --t }} .three::before {{ content: ''; animation: fade linear; {s} }}", .{case[0]}));
        defer window.deinit();
        const found = generatedProgress(&window, .named("three"), .before);
        errdefer std.debug.print("expected {?d}, found {?d}\n", .{ case[1], found });
        try testing.expectEqual(case[1] == null, found == null);
        if (case[1]) |expected| try testing.expectApproxEqAbs(expected, found.?, 0.0005);
    }
}

test "an animation with no fill shows at both ends of its range where the scroll goes no further, and before the end where it does (web-animations-2 §2.4.4)" {
    // view-timelines/range-boundary.tentative.html, whose animation follows
    // the entry of one subject and the time that the other is contained.
    const top = comptime block("port", &.{ target, block("second", &.{}), block("tall", &.{}) });
    const bottom = comptime block("port", &.{ block("tall", &.{}), target, block("second", &.{}) });
    const middle = comptime block("port", &.{ block("tall", &.{}), target, block("second", &.{}), block("tall", &.{}) });
    const layout = ".port { width: 100px; height: 100px } .tall { height: 300px } .target, .second { display: block; height: 50px } .target { animation-timeline: view(); animation-range: ";
    for ([_]struct { *const examples.Element, []const u8, f32, ?f32 }{
        .{ &bottom, "entry", 300, null },
        .{ &bottom, "contain", 300, 1 },
        .{ &bottom, "entry } .second { display: none", 250, 1 },
        .{ &bottom, "contain } .second { display: none", 250, 0 },
        .{ &top, "entry", 0, null },
        .{ &top, "contain", 0, null },
        .{ &top, "exit", 0, 0 },
        .{ &top, "exit", 25, 0.5 },
        .{ &middle, "entry", 300, null },
        .{ &middle, "contain", 300, null },
        .{ &middle, "contain", 250, 0 },
        // The end of the timeline itself is in it.
        .{ &middle, "normal", 350, 1 },
        .{ &middle, "normal", 351, null },
        .{ &middle, "normal", 199, null },
        .{ &middle, "normal", 200, 0 },
        .{ &middle, "normal } .target { animation-fill-mode: both", 351, 1 },
        .{ &middle, "normal } .target { animation-fill-mode: both", 199, 0 },
    }) |case| {
        errdefer std.debug.print("animation-range: {s} at {d}\n", .{ case[1], case[2] });
        var buffer: [1024]u8 = undefined;
        var window = try open(case[0], try std.mem.print(&buffer, "{s}{s} }}", .{ layout, case[1] }));
        defer window.deinit();
        try scrollTo(&window, .named("port"), .{ .y = case[2] });
        try expectProgress(case[3], &window, .named("target"));
    }
}

test "a subject with no box has no timeline, and one with no length has one with no range turned around" {
    // view-timelines/view-timeline-on-display-none-element.html
    for ([_][]const u8{ "display: none", "display: contents" }) |display| {
        var buffer: [512]u8 = undefined;
        const page = comptime block("port", &.{block("row", &.{ space, block("subject", &.{target}), space })});
        var window = try open(&page, try std.mem.print(&buffer, ".subject {{ view-timeline: --t inline; {s} }} .target {{ animation: fade linear both; animation-timeline: --t; animation-range: 10px normal }}", .{display}));
        defer window.deinit();
        try scrollTo(&window, .named("port"), .{ .x = 750 });
        try testing.expectEqual(1, opacityOf(&window));
    }
    // view-timelines/sticky/view-timeline-sticky-zero-size-subject.tentative.html
    const page = comptime block("port", &.{ space, block("around", &.{ block("lead", &.{}), block("holder", &.{target}) }), space });
    try expectRanges(.{ .{ 250, 950 }, .{ 250, 950 }, .{ 250, 250 }, .{ 250, 250 }, .{ 950, 950 }, .{ 950, 950 } }, &page, 1, ".around { display: block; height: 550px } .holder { position: sticky; top: 400px; height: 200px } .target { position: relative; top: 50px; height: 0px }");
}

test "a layout that moves the ends of a scroll or the box of a subject moves the animation in the same frame, and one that takes its timeline away leaves it without a value" {
    var children = [_]examples.Element{ block("tall", &.{}), target, block("tall", &.{}) };
    const root: examples.Element = .{ .box = .{ .id = .named("port"), .classes = examples.classes(&.{"port"}) }, .children = &children };
    // The numbers of view-timelines/view-timeline-subject-size-changes.html and
    // css/view-timeline-scroll-range-source-content-resize.html
    var buffer: [4096]u8 = undefined;
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{ .sheet = try std.mem.print(&buffer,
        \\{s} .port {{ width: 400px; height: 400px }} .tall {{ height: 500px }} .longer {{ display: block; height: 1000px }} .half {{ height: 50px }} .gone {{ display: none }}
        \\.target {{ animation: fade linear both; animation-timeline: view(); animation-range: entry }} .scrolled {{ animation-timeline: scroll() }} .timeless {{ animation-timeline: none }} .clocked {{ animation: none }}
    , .{base}) });
    defer window.deinit();
    try window.frame();
    try scrollTo(&window, .named("port"), .{ .y = 150 });
    try expectProgress(0.5, &window, .named("target"));
    const Step = struct { usize, []const Tape.Class, ?f32 };
    for ([_]Step{
        .{ 1, examples.classes(&.{ "target", "half" }), 1 },
        .{ 1, examples.classes(&.{"target"}), 0.5 },
        // The subject is 500 lower.
        .{ 0, examples.classes(&.{"longer"}), 0 },
        .{ 0, examples.classes(&.{"tall"}), 0.5 },
        // The port scrolls by 700, then by 1200.
        .{ 1, examples.classes(&.{ "target", "scrolled" }), 150.0 / 700.0 },
        .{ 2, examples.classes(&.{"longer"}), 150.0 / 1200.0 },
        .{ 1, examples.classes(&.{ "target", "gone" }), null },
        .{ 1, examples.classes(&.{ "target", "timeless" }), null },
        .{ 1, examples.classes(&.{"target"}), 0.5 },
        .{ 1, examples.classes(&.{ "target", "clocked" }), null },
        .{ 1, examples.classes(&.{"target"}), 0.5 },
    }, 0..) |step, i| {
        errdefer std.debug.print("step {d}\n", .{i});
        children[step[0]].box.classes = step[1];
        window.invalidate();
        try window.frame();
        try expectProgress(step[2], &window, .named("target"));
        try window.runFrameTimers();
        try testing.expect(!window.needsFrame() and !window.hasFrameTimers());
    }
    // A port that shows all it holds has nothing to scroll.
    children[2].box.classes = examples.classes(&.{"gone"});
    children[0].box.classes = examples.classes(&.{"gone"});
    children[1].box.classes = examples.classes(&.{ "target", "scrolled" });
    window.invalidate();
    try window.frame();
    try expectProgress(null, &window, .named("target"));
}

test "an animation that goes from one timeline to another takes its keyframes there, and on the clock runs without them" {
    // css/timeline-offset-in-keyframe-change-timeline.tentative.html, whose
    // `cover` range is -1 to 2 of the animation on one subject and -1/3 to 4/3
    // on the other.
    var children = [_]examples.Element{ block("sibling", &.{}), target };
    const root: examples.Element = .{ .box = .{ .id = .named("port"), .classes = examples.classes(&.{"port"}) }, .children = &children };
    var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{ .sheet =
        \\@keyframes anim { cover 0% { opacity: 0 } cover 100% { opacity: 1 } }
        \\.port { display: block; border: 10px solid; box-sizing: content-box; overflow-y: scroll; width: 300px; height: 200px }
        \\.sibling { display: block; margin-top: 800px; height: 50px; view-timeline: --sibling block }
        \\.target { margin-bottom: 800px; width: 100px; height: 100px; opacity: 0.9; animation: anim auto both linear; animation-range: contain; view-timeline: --target block }
        \\.own { animation-timeline: --target } .other { animation-timeline: --sibling }
    });
    defer window.deinit();
    try window.frame();
    const Way = struct { []const Tape.Class, ?[2]f32 };
    for ([_]Way{
        .{ examples.classes(&.{"target"}), null },
        .{ examples.classes(&.{ "target", "own" }), .{ -1, 2 } },
        .{ examples.classes(&.{ "target", "other" }), .{ -1.0 / 3.0, 4.0 / 3.0 } },
        .{ examples.classes(&.{ "target", "own" }), .{ -1, 2 } },
        .{ examples.classes(&.{"target"}), null },
        .{ examples.classes(&.{ "target", "other" }), .{ -1.0 / 3.0, 4.0 / 3.0 } },
    }, 0..) |way, i| {
        errdefer std.debug.print("way {d}\n", .{i});
        children[1].box.classes = way[0];
        window.invalidate();
        try window.frame();
        const ends = way[1] orelse {
            try testing.expectApproxEqAbs(0.9, opacityOf(&window), 0.0001);
            continue;
        };
        // The target is at 850 of the port and its sibling at 800, each inside
        // it from its end at the bottom edge to its start at the top one.
        const start: f32, const end: f32 = if (ends[0] == -1) .{ 750, 850 } else .{ 650, 800 };
        for ([_]f32{ 0, 0.25, 1 }) |share| {
            try scrollTo(&window, .named("port"), .{ .y = start + (end - start) * share });
            try testing.expectApproxEqAbs((share - ends[0]) / (ends[1] - ends[0]), opacityOf(&window), 0.0005);
        }
    }
}

/// A port that scrolls a view of its own around the target, which fades in
/// and lights up as it comes in from below and fades out as it leaves.
const Mounted = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Mounted, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const port = ui.scroll(.{ .id = .named("port"), .classes = examples.classes(&.{"port"}) });
        defer ui.close(port);
        _ = ui.mount(Row, .{ .renders = props.renders }, .{ .classes = examples.classes(&.{"slot"}) });
    }

    const Row = struct {
        pub const Props = struct { renders: *u32 };

        pub fn render(_: *Row, ui: *Ui, props: Row.Props) !void {
            props.renders.* += 1;
            const row = ui.open(.{ .classes = examples.classes(&.{"inner"}) });
            defer ui.close(row);
            ui.close(ui.open(.{ .id = .named("target"), .classes = examples.classes(&.{"target"}) }));
        }
    };

    /// The target is at 600 of the port, which its scroll comes to at 400.
    const sheet =
        \\@property --light { syntax: '<percentage>'; inherits: false; initial-value: 0% }
        \\@keyframes pass { entry 0% { opacity: 0; transform: translateY(40px); --light: 0% } entry 100% { opacity: 0.8; --light: 100% } exit 0% { opacity: 0.8 } exit 100% { opacity: 0 } }
        \\.port { width: 200px; height: 200px } .slot { padding: 500px 10px 1000px; flex: none } .inner { padding-top: 100px }
        \\.target { height: 100px; background-image: radial-gradient(circle 50px at var(--light) 20px, #ffffff, #000000); animation: pass linear both; animation-timeline: view() }
    ;

    /// The opacity that the target shows, and the one it has with the port
    /// scrolled to `offset`.
    fn opacities(core: *const Core, offset: f32) [2]f32 {
        const tape = &core.views.items(.tape)[Core.root + 1];
        const target_node: u32 = @intCast(tape.nodes.len - 1);
        const shown = if (tape.decorOf(target_node)) |at| tape.decors.items[at].opacity else 1;
        return .{ shown, 0.8 * std.math.clamp(@min(offset - 400, 700 - offset) / 100, 0, 1) };
    }
};

test "a scroll that coasts moves an animation of a view it scrolls in each frame, runs no body, and then the window sleeps" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Mounted, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = Mounted.sheet });
    const at: geometry.Point = .{ .x = 50, .y = 50 };
    for (0..10) |i| {
        try driver.act(&.{.{ .scroll_from = .{ .position = at, .delta = .{ .y = 38 }, .source = .finger, .time = @intCast(1000 + (10 * i)) } }});
        try harness.advance(.fromMilliseconds(10));
    }
    try driver.act(&.{.{ .scroll_from = .{ .position = at, .source = .finger, .has_ended = true, .time = 1095 } }});
    var frames: u32 = 0;
    while (driver.window.hasFrameTimers() and frames < 1000) : (frames += 1) {
        try harness.advance(.fromMilliseconds(16));
        const offset = (try driver.scrollOffset(.{ .id = .named("port") })).y;
        const shown, const expected = Mounted.opacities(&driver.window.core, offset);
        try testing.expectApproxEqAbs(expected, shown, 0.0005);
        try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    }
    try testing.expect(frames > 20 and frames < 1000);
    try testing.expect((try driver.scrollOffset(.{ .id = .named("port") })).y > 700);
    try testing.expectEqual(2, renders);
    try harness.advance(.fromSeconds(1));
    try testing.expectEqual(0, driver.lastFrame().frames);
}

test "a frame in which a scroll moves an animation, its custom property and its keyframes at a range allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var renders: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Mounted, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = Mounted.sheet });
    defer window.deinit();
    try window.frame();
    var alone = window.core.styles.?.stats.alone;
    for (0..32) |i| {
        const before = failing;
        const offset: f32 = @floatFromInt(405 + (9 * i));
        try scrollTo(&window, .named("port"), .{ .y = offset });
        const shown, const expected = Mounted.opacities(&window.core, offset);
        try testing.expectApproxEqAbs(expected, shown, 0.0005);
        if (i < 4) {
            alone = window.core.styles.?.stats.alone;
            continue;
        }
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try testing.expectEqual(alone, window.core.styles.?.stats.alone);
    }
    // A layout that moves no range places no keyframe again.
    for (0..8) |i| {
        const before = failing;
        inherit.markLayout(&window.core, Core.root);
        try window.frame();
        if (i < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
    }
    try testing.expectEqual(2, renders);
}
