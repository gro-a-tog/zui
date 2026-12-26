//! Registered custom properties and font sizes that keyframes move along a
//! timeline (css-animations-2 §animation-timeline): a light that follows the
//! pointer over a card, whose gradient reads its center by `var()`.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");

/// A card of 200 by 100 pixels at the corner of the window, with a light
/// where `--x` and `--y` say, over another layer.
const lit_sheet =
    \\@property --x { syntax: "<percentage>"; inherits: false; initial-value: 50% }
    \\@property --y { syntax: "<length>"; inherits: false; initial-value: 7px }
    \\@keyframes across { from { --x: 0% } to { --x: 100% } }
    \\@keyframes down { from { --y: 0px } to { --y: 100px } }
    \\.card { width: 200px; height: 100px; animation: across linear both, down linear both; animation-timeline: pointer(x), pointer(y);
    \\  background-image: radial-gradient(circle 80px at var(--x) var(--y), #ffffff, transparent), linear-gradient(90deg, #00ff00, #0000ff) }
;

const card: examples.Element = .{ .box = .{ .id = .named("card"), .classes = examples.classes(&.{"card"}) } };
const paged: examples.Element = .{ .box = .{ .id = .named("page"), .classes = examples.classes(&.{"page"}) }, .children = &.{card} };

/// Moves the pointer to `at` and draws the frame that follows, if any.
/// Returns whether one did.
fn movePointer(window: *TestWindow, at: geometry.Point) !bool {
    try window.dispatch(.{ .pointer_move = at });
    try window.runFrameTimers();
    if (!window.needsFrame()) return false;
    try window.frame();
    return true;
}

fn cardSize(window: *const TestWindow) geometry.Size {
    const rect = examples.rect(window, .named("card"));
    return .{ .w = rect.w, .h = rect.h };
}

/// Checks that the center of the light of `lit_sheet` is at (`x`, `y`).
fn expectLight(x: f32, y: f32, window: *const TestWindow) !void {
    const tape = &window.core.views.items(.tape)[0];
    const decor = &tape.decors.items[tape.decorOf(examples.find(window, .named("card"))).?];
    const center = decor.effect.backgrounds[0].image.radial.center;
    try testing.expectApproxEqAbs(x, center.x.resolve(200), 0.001);
    try testing.expectApproxEqAbs(y, center.y.resolve(100), 0.001);
}

test "a gradient whose center reads custom properties by var() follows the pointer, which restyles no element and allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, examples.Page, .{ .root = &card }, .{ .sheet = lit_sheet });
    defer window.deinit();
    try window.frame();
    // No pointer has entered the window, so the card has its own values.
    try expectLight(100, 7, &window);
    try testing.expect(!window.hasFrameTimers());
    const styles = window.core.styles.?;
    for (0..4) |i| try testing.expect(try movePointer(&window, .{ .x = @floatFromInt(5 + i), .y = 5 }));
    const stats = styles.stats;
    for (0..20) |i| {
        const at: geometry.Point = .{ .x = @floatFromInt(10 + 9 * i), .y = @floatFromInt(5 + 4 * i) };
        const before = failing;
        try testing.expect(try movePointer(&window, at));
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try expectLight(at.x, at.y, &window);
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, window.core.stats.layouts);
        try testing.expect(!window.hasFrameTimers());
    }
    try testing.expectEqual(stats.followed + 20, styles.stats.followed);
    try testing.expectEqual(stats.alone, styles.stats.alone);
    try testing.expectEqual(stats.views, styles.stats.views);

    // Past the card each fill holds the light at the edge, one that leaves
    // the window leaves it where it was, and one at rest moves nothing.
    try testing.expect(try movePointer(&window, .{ .x = 300, .y = 40 }));
    try expectLight(200, 40, &window);
    try testing.expect(!try movePointer(&window, .{ .x = 310, .y = 40 }));
    try window.dispatch(.pointer_leave);
    try window.runFrameTimers();
    try expectLight(200, 40, &window);
}

test "each place of a light that follows the pointer draws what restyling its element whole draws" {
    var followed = try examples.open(&card, lit_sheet);
    defer followed.deinit();
    var whole = try examples.open(&card, lit_sheet);
    defer whole.deinit();
    for (0..24) |i| {
        const at: geometry.Point = .{ .x = @floatFromInt(230 - 9 * i), .y = @floatFromInt(4 * i) };
        _ = try movePointer(&followed, at);
        // With no reader kept, the cascade restyles the element.
        whole.core.styles.?.live_readers.clear();
        _ = try movePointer(&whole, at);
        const a = try followed.renderer.records(testing.allocator);
        defer testing.allocator.free(a);
        const b = try whole.renderer.records(testing.allocator);
        defer testing.allocator.free(b);
        try testing.expectEqual(b.len, a.len);
        for (a, b) |left, right| try testing.expectEqual(right, left);
    }
    try testing.expect(followed.core.styles.?.stats.followed > 0);
    try testing.expectEqual(0, whole.core.styles.?.stats.followed);
}

test "a light stays where it is while its animation is paused, and a card that comes under a pointer at rest is lit in its first frame" {
    var window = try examples.open(&paged, lit_sheet ++ ".page { padding: 300px } .page:hover .card { animation-play-state: paused }");
    defer window.deinit();
    _ = try movePointer(&window, .{ .x = 350, .y = 320 });
    // The hover that pauses the light and the light come in one frame.
    try expectLight(50, 20, &window);
    _ = try movePointer(&window, .{ .x = 400, .y = 330 });
    try expectLight(50, 20, &window);
    try window.setSheet(lit_sheet ++ ".page { padding: 380px 320px }", null);
    try window.frame();
    try expectLight(80, 0, &window);
    try testing.expect(!window.hasFrameTimers());
}

test "a sheet that asks for less motion takes a light off its timeline until it no longer does, and a pointer that moves meanwhile draws nothing" {
    for ([_][]const u8{
        "@media (prefers-reduced-motion: reduce) { .card { animation: none } }",
        "@media (prefers-reduced-motion: reduce) { .card { animation-timeline: none } }",
        ".card { animation: none } @media (prefers-reduced-motion: no-preference) { .card { animation: across linear both, down linear both; animation-timeline: pointer(x), pointer(y) } }",
    }) |limits| {
        errdefer std.debug.print("{s}\n", .{limits});
        var buffer: [2048]u8 = undefined;
        var window = try examples.open(&paged, try std.mem.print(&buffer, "{s} {s}", .{ lit_sheet, limits }));
        defer window.deinit();
        _ = try movePointer(&window, .{ .x = 150, .y = 40 });
        try expectLight(150, 40, &window);
        window.setPreferences(.{ .is_motion_reduced = true });
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
        // Where the element's own values have it.
        try expectLight(100, 7, &window);
        try testing.expect(!try movePointer(&window, .{ .x = 50, .y = 60 }));
        try testing.expect(!window.hasFrameTimers());
        // Back on the pointer, which moved on meanwhile.
        window.setPreferences(.{});
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try expectLight(50, 60, &window);
    }
}

test "a custom property that lays its element out, and one that is not registered, follow a timeline that another element names" {
    var window = try examples.open(&paged,
        \\@property --w { syntax: "<length>"; inherits: false; initial-value: 10px }
        \\@keyframes grow { from { --w: 100px; --side: 20px } to { --w: 300px; --side: 40px } }
        \\.page { width: 400px; height: 200px; pointer-timeline: --page x }
        \\.card { width: var(--w); height: var(--side, 5px); animation: grow linear; animation-timeline: --page }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Size{ .w = 10, .h = 5 }, cardSize(&window));
    for ([_]struct { f32, geometry.Size }{
        .{ 0, .{ .w = 100, .h = 20 } },
        .{ 100, .{ .w = 150, .h = 20 } },
        .{ 200, .{ .w = 200, .h = 40 } },
        .{ 400, .{ .w = 300, .h = 40 } },
        // It fills neither way, so past the page the card has its own size.
        .{ 401, .{ .w = 10, .h = 5 } },
        .{ 300, .{ .w = 250, .h = 40 } },
    }) |case| {
        errdefer std.debug.print("at {d}\n", .{case[0]});
        try testing.expect(try movePointer(&window, .{ .x = case[0], .y = 10 }));
        try testing.expectEqual(case[1], cardSize(&window));
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expect(!window.hasFrameTimers());
    }
}

test "a font size follows a timeline, and every em of its element with it" {
    var window = try examples.open(&paged,
        \\@keyframes zoom { from { font-size: 10px } to { font-size: 30px } }
        \\.page { width: 400px; height: 200px; pointer-timeline: --page x }
        \\.card { width: 10em; height: 1em; font-size: 12px; animation: zoom linear; animation-timeline: --page }
    );
    defer window.deinit();
    try testing.expectEqual(120, examples.rect(&window, .named("card")).w);
    for ([_][2]f32{ .{ 0, 100 }, .{ 200, 200 }, .{ 400, 300 }, .{ 500, 120 } }) |case| {
        try testing.expect(try movePointer(&window, .{ .x = case[0], .y = 10 }));
        try testing.expectApproxEqAbs(case[1], examples.rect(&window, .named("card")).w, 0.001);
        try testing.expect(!window.hasFrameTimers());
    }
}

/// A page of 400 by 200 pixels, whose card of 200 by 20 grows from 40 to 80
/// pixels tall, by its height or by a custom property that its height reads.
const growing_sheets = [_][]const u8{
    \\@keyframes grow { from { height: 40px } to { height: 80px } }
    \\.page { width: 400px; height: 200px }
    \\.card { width: 200px; height: 20px; animation: grow linear both }
    \\
    ,
    \\@property --h { syntax: "<length>"; inherits: false; initial-value: 20px }
    \\@keyframes grow { from { --h: 40px } to { --h: 80px } }
    \\.page { width: 400px; height: 200px }
    \\.card { width: 200px; height: var(--h); animation: grow linear both }
    \\
};

test "a rule for :hover that sets nothing but a timeline has the animation follow the pointer while it matches" {
    for (growing_sheets) |growing| for ([_]struct { []const u8, [3]f32 }{
        // On the clock the animation, which takes no time, is over.
        .{ ".card:hover { animation-timeline: pointer(x) }", .{ 80, 50, 60 } },
        .{ ".page:hover .card { animation-timeline: pointer(x) }", .{ 80, 50, 60 } },
        // With no timeline of the name the animation has no effect.
        .{ ".card { animation-timeline: --page } .page:hover { pointer-timeline: --page x }", .{ 20, 45, 50 } },
    }) |case| {
        const rule, const heights = case;
        errdefer std.debug.print("{s}{s}\n", .{ growing, rule });
        var buffer: [1024]u8 = undefined;
        var window = try examples.open(&paged, try std.mem.print(&buffer, "{s}{s}", .{ growing, rule }));
        defer window.deinit();
        for (0..2) |_| {
            try testing.expectEqual(heights[0], cardSize(&window).h);
            for ([_]f32{ 50, 100 }, heights[1..]) |x, height| {
                try testing.expect(try movePointer(&window, .{ .x = x, .y = 10 }));
                try testing.expectEqual(height, cardSize(&window).h);
                try testing.expectEqual(0, window.core.stats.views_rendered);
                try testing.expect(!window.hasFrameTimers());
            }
            try testing.expect(try movePointer(&window, .{ .x = 500, .y = 300 }));
            try testing.expectEqual(0, window.core.stats.views_rendered);
        }
    };
}

test "a rule for :hover that gives an animation or a transition of a custom property leaves the element alone while it does not match" {
    for (growing_sheets) |growing| {
        errdefer std.debug.print("{s}\n", .{growing});
        var buffer: [1024]u8 = undefined;
        var window = try examples.open(&paged, try std.mem.print(&buffer, "{s}.card {{ animation: none }} .card:hover {{ animation: grow 10s linear both }}", .{growing}));
        defer window.deinit();
        try testing.expectEqual(20, cardSize(&window).h);
        try testing.expect(!window.hasFrameTimers());
        try testing.expect(try movePointer(&window, .{ .x = 50, .y = 10 }));
        try testing.expectEqual(40, cardSize(&window).h);
        try passTo(&window, 5);
        try testing.expectEqual(60, cardSize(&window).h);
        try testing.expect(try movePointer(&window, .{ .x = 500, .y = 300 }));
        try testing.expectEqual(20, cardSize(&window).h);
        try testing.expect(!window.hasFrameTimers());
    }
    // The rule for the state times the way in, and the other the way out
    // (css-transitions-1 §3).
    var window = try examples.open(&paged,
        \\@property --h { syntax: "<length>"; inherits: false; initial-value: 20px }
        \\.card { width: 200px; height: var(--h); --h: 20px; transition: --h 10s linear }
        \\.card:hover { --h: 40px; transition: --h 2s linear }
    );
    defer window.deinit();
    _ = try movePointer(&window, .{ .x = 50, .y = 10 });
    try passTo(&window, 1);
    try testing.expectEqual(30, cardSize(&window).h);
    try passTo(&window, 2);
    try testing.expectEqual(40, cardSize(&window).h);
    _ = try movePointer(&window, .{ .x = 500, .y = 300 });
    try passTo(&window, 7);
    try testing.expectEqual(30, cardSize(&window).h);
}

test "an animation that a media query took away starts again once the query no longer holds" {
    for (growing_sheets) |growing| for ([_]struct { []const u8, [3]f32 }{
        .{ ".card { animation-duration: 10s }", .{ 60, 40, 60 } },
        .{ ".card { animation-timeline: pointer(x) }", .{ 60, 60, 60 } },
    }) |case| {
        const rule, const heights = case;
        errdefer std.debug.print("{s}{s}\n", .{ growing, rule });
        var buffer: [1024]u8 = undefined;
        var window = try examples.open(&paged, try std.mem.print(&buffer, "{s}{s} @media (prefers-reduced-motion: reduce) {{ .card {{ animation: none }} }}", .{ growing, rule }));
        defer window.deinit();
        _ = try movePointer(&window, .{ .x = 100, .y = 10 });
        try passTo(&window, 5);
        try testing.expectEqual(heights[0], cardSize(&window).h);
        window.setPreferences(.{ .is_motion_reduced = true });
        try passTo(&window, 6);
        try testing.expectEqual(20, cardSize(&window).h);
        try testing.expect(!window.hasFrameTimers());
        // The program's loop reads the clock before it hands one over.
        try window.runTimers(.fromNanoseconds(20 * std.time.ns_per_s));
        window.setPreferences(.{});
        try passTo(&window, 20);
        try testing.expectEqual(heights[1], cardSize(&window).h);
        try passTo(&window, 25);
        try testing.expectEqual(heights[2], cardSize(&window).h);
        try testing.expectEqual(0, window.core.stats.views_rendered);
    };
}

/// Moves the window's clock to `seconds` and takes the frame there.
fn passTo(window: *TestWindow, seconds: f64) !void {
    try window.runTimers(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)));
    try window.runFrameTimers();
    try window.frame();
}
