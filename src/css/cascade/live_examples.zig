//! Frames that move registered custom properties which values read by
//! `var()`, followed by `LiveReaders`: each draws what restyling the moving
//! elements whole draws, the values that read the properties move, what
//! reads none of them is left alone, and no element is restyled.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("examples.zig").classes;
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const Tape = @import("../../Tape.zig");
const Style = @import("Style.zig");

/// Dots whose first layer a length `--r` and a color `--c` draw, which
/// move for 100 seconds once the page is on, over a second layer that reads
/// neither, beside an element that reads neither.
const sheet =
    \\@property --r { syntax: "<length>"; inherits: false; initial-value: 4px }
    \\@property --c { syntax: "<color>"; inherits: false; initial-value: red }
    \\.page { width: 400px; height: 100px; flex-direction: row }
    \\.dot { width: 40px; height: 40px; border-radius: 4px; --r: 4px; --c: #ff0000; transition: --r 100s linear, --c 100s linear; background-image: radial-gradient(circle var(--r) at 50% 50%, var(--c), transparent), linear-gradient(90deg, #00ff00, #0000ff) }
    \\.on .dot { --r: 44px; --c: #0000ff }
    \\.plain { width: 40px; height: 40px; background-image: radial-gradient(circle 10px at 50% 50%, #00ff00, transparent) }
;

/// The same page, whose dots keyframes move: `--r` out and back by two
/// animations, the last of which wins while it runs, and `--c` for as long as
/// the page stands.
const keyframes_sheet =
    \\@property --r { syntax: "<length>"; inherits: false; initial-value: 4px }
    \\@property --c { syntax: "<color>"; inherits: false; initial-value: red }
    \\@keyframes grow { 25% { --r: 44px; animation-timing-function: ease-in } to { --r: 14px } }
    \\@keyframes pulse { from { --r: 8px } to { --r: 30px } }
    \\@keyframes tint { from { --c: #ff0000 } to { --c: #0000ff } }
    \\.page { width: 400px; height: 100px; flex-direction: row }
    \\.dot { width: 40px; height: 40px; border-radius: 4px; --r: 4px; animation: grow 100s linear both, pulse 20s linear 30s, tint 40s linear infinite alternate; background-image: radial-gradient(circle var(--r) at 50% 50%, var(--c), transparent), linear-gradient(90deg, #00ff00, #0000ff) }
    \\.plain { width: 40px; height: 40px; background-image: radial-gradient(circle 10px at 50% 50%, #00ff00, transparent) }
;

const dots = 3;

const Page = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = if (props.is_on.*) classesOf(&.{ "page", "on" }) else classesOf(&.{"page"}) });
        defer ui.close(page);
        for (0..dots) |_| ui.close(ui.open(.{ .classes = classesOf(&.{"dot"}) }));
        ui.close(ui.open(.{ .classes = classesOf(&.{"plain"}) }));
    }
};

/// Opens a page and turns it on, which starts the transitions.
fn open(window: *TestWindow, is_on: *bool) !void {
    try window.frame();
    is_on.* = true;
    window.invalidate();
    try window.frame();
}

/// Moves the window's clock to `seconds` and takes the frame there.
fn frameAt(window: *TestWindow, seconds: f64) !void {
    try window.runTimers(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)));
    try window.runFrameTimers();
    try window.frame();
}

fn decorOf(window: *const TestWindow, node: u32) Tape.Decor {
    const tape = &window.core.views.items(.tape)[0];
    return tape.decors.items[tape.decorOf(node).?];
}

/// The radius and the first color of the first layer of dot `n`.
fn firstLayerOf(window: *const TestWindow, n: u32) struct { f32, [4]u8 } {
    const radial = decorOf(window, 1 + n).effect.backgrounds[0].image.radial;
    const color = radial.stops[0].color;
    return .{ radial.extent.radii.x.px, .{ color.r, color.g, color.b, color.a } };
}

test "each frame of moving registered custom properties draws what restyling the moving elements whole draws" {
    for ([_][]const u8{ sheet, keyframes_sheet }) |moving_sheet| try expectWhole(moving_sheet);
}

/// Checks that each frame of the page under `moving_sheet` draws what one
/// that keeps no reader draws.
fn expectWhole(moving_sheet: []const u8) !void {
    var followed_on = false;
    var whole_on = false;
    var followed: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &followed_on }, .{ .sheet = moving_sheet });
    defer followed.deinit();
    var whole: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &whole_on }, .{ .sheet = moving_sheet });
    defer whole.deinit();
    try open(&followed, &followed_on);
    try open(&whole, &whole_on);
    for (1..40) |second| {
        const at: f64 = @as(f64, @floatFromInt(second)) * 2.5 + 0.125;
        try frameAt(&followed, at);
        // With no reader kept, the cascade restyles each moving element.
        whole.core.styles.?.live_readers.clear();
        try frameAt(&whole, at);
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

test "a frame that moves registered custom properties writes only what reads them, and restyles no element" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, .{ .sheet = sheet });
    defer window.deinit();
    try open(&window, &is_on);
    try frameAt(&window, 1);
    const styles = window.core.styles.?;
    const stats = styles.stats;
    const plain = decorOf(&window, 1 + dots);
    const second_layer = decorOf(&window, 1).effect.backgrounds[1];
    for (2..12) |second| {
        try frameAt(&window, @floatFromInt(second));
        const radius, const color = firstLayerOf(&window, 0);
        // Two fifths of a pixel a second, and a hundredth of the way from
        // red to blue.
        try testing.expectApproxEqAbs(4 + @as(f32, @floatFromInt(second)) * 0.4, radius, 0.001);
        try testing.expect(color[2] > 0 and color[0] < 255);
        for (1..dots) |n| try testing.expectEqual(firstLayerOf(&window, 0), firstLayerOf(&window, @intCast(n)));
        try testing.expect(Style.eqlDeep(second_layer, decorOf(&window, 1).effect.backgrounds[1]));
        try testing.expectEqual(plain.effect.backgrounds.ptr, decorOf(&window, 1 + dots).effect.backgrounds.ptr);
    }
    // Each frame followed the three dots and restyled no element and no
    // view.
    try testing.expectEqual(stats.followed + dots * 10, styles.stats.followed);
    try testing.expectEqual(stats.alone, styles.stats.alone);
    try testing.expectEqual(stats.views, styles.stats.views);
    try testing.expectEqual(stats.elements, styles.stats.elements);
    try testing.expectEqual(0, window.core.stats.views_rendered);
}

test "a followed transition that ends shows its end value, and frames stop" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, .{ .sheet = sheet });
    defer window.deinit();
    try open(&window, &is_on);
    for (1..5) |second| try frameAt(&window, @floatFromInt(second));
    try testing.expect(window.core.styles.?.stats.followed > 0);
    try frameAt(&window, 150);
    const radius, const color = firstLayerOf(&window, 0);
    try testing.expectEqual(44, radius);
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, color);
    try testing.expect(!window.hasFrameTimers());
    try testing.expectEqual(0, window.core.styles.?.live_readers.readers.items.len);
}

test "a warm frame of keyframes that move registered custom properties restyles no element and allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Page, .{ .is_on = &is_on }, .{ .sheet = keyframes_sheet });
    defer window.deinit();
    try open(&window, &is_on);
    for (1..5) |second| try frameAt(&window, @floatFromInt(second));
    const styles = window.core.styles.?;
    const stats = styles.stats;
    for (5..15) |second| {
        const before = failing;
        try frameAt(&window, @floatFromInt(second));
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        // A quarter of the way takes 25 seconds, from 4px to 44px.
        const radius, const color = firstLayerOf(&window, 0);
        try testing.expectApproxEqAbs(4 + @as(f32, @floatFromInt(second)) * 1.6, radius, 0.001);
        try testing.expect(color[2] > 0 and color[0] < 255);
    }
    try testing.expectEqual(stats.followed + dots * 10, styles.stats.followed);
    try testing.expectEqual(stats.alone, styles.stats.alone);
    try testing.expectEqual(stats.views, styles.stats.views);
}

test "an animation of a registered custom property that is over shows the end of its last keyframe, or the element's own value with no fill" {
    for ([_]struct { []const u8, f32 }{ .{ "both", 44 }, .{ "none", 4 } }) |case| {
        const fill, const expected = case;
        const source = try std.mem.concat(testing.allocator, u8, &.{ sheet, "@keyframes grow { to { --r: 44px } } .dot { transition: none; animation: grow 100s linear ", fill, " }" });
        defer testing.allocator.free(source);
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, .{ .sheet = source });
        defer window.deinit();
        try window.frame();
        for (1..5) |second| try frameAt(&window, @floatFromInt(second));
        try testing.expect(window.hasFrameTimers());
        try frameAt(&window, 150);
        const radius, _ = firstLayerOf(&window, 0);
        try testing.expectEqual(expected, radius);
        try testing.expect(!window.hasFrameTimers());
        try testing.expect(window.core.styles.?.stats.followed > 0);
    }
}

test "keyframes move a custom property that no rule declares" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, .{ .sheet =
        \\@property --r { syntax: "<length>"; inherits: false; initial-value: 4px }
        \\@keyframes grow { from { --r: 10px } to { --r: 110px } }
        \\.page { width: 400px; height: 100px; flex-direction: row }
        \\.dot { width: 40px; height: 40px; animation: grow 100s linear; background-image: radial-gradient(circle var(--r) at 50% 50%, #ff0000, transparent) }
        \\.plain { width: 40px; height: 40px }
    });
    defer window.deinit();
    try window.frame();
    for ([_]f32{ 1, 30, 60 }) |second| {
        try frameAt(&window, second);
        const radius, _ = firstLayerOf(&window, 0);
        try testing.expectApproxEqAbs(10 + second, radius, 0.001);
    }
}
