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

/// The first page, whose first layer also reads two properties of no typed
/// syntax, one of which a dot takes from another, and whose dots move their
/// background color, for a time that a `var()` gives, beside it.
const mixed_sheet =
    \\@property --r { syntax: "<length>"; inherits: false; initial-value: 4px }
    \\@property --c { syntax: "<color>"; inherits: false; initial-value: red }
    \\@keyframes tint { from { --c: #ff0000 } to { --c: #0000ff } }
    \\.page { width: 400px; height: 100px; flex-direction: row; --time: 90s; --green: rgb(0 128 0 / 40%); --where: 50% 25% }
    \\.dot { width: 40px; height: 40px; --r: 4px; --edge: var(--green); background-color: #ffffff; transition: --r 100s linear, background-color var(--time) linear; animation: tint var(--time) linear both; background-image: radial-gradient(circle var(--r) at var(--where), var(--c), var(--edge)), linear-gradient(90deg, #00ff00, #0000ff) }
    \\.on .dot { --r: 44px; background-color: #000000 }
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
    for ([_][]const u8{ sheet, keyframes_sheet, mixed_sheet }) |moving_sheet| try expectWhole(moving_sheet);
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

test "a followed element may move its background color, for a time that var() gives, and read properties of no typed syntax" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, .{ .sheet = mixed_sheet });
    defer window.deinit();
    try open(&window, &is_on);
    try frameAt(&window, 1);
    const styles = window.core.styles.?;
    const stats = styles.stats;
    for (2..12) |second| {
        try frameAt(&window, @floatFromInt(second));
        const radius, _ = firstLayerOf(&window, 0);
        try testing.expectApproxEqAbs(4 + @as(f32, @floatFromInt(second)) * 0.4, radius, 0.001);
        const edge = decorOf(&window, 1).effect.backgrounds[0].image.radial.stops[1].color;
        try testing.expectEqual([4]u8{ 0, 128, 0, 102 }, [4]u8{ edge.r, edge.g, edge.b, edge.a });
    }
    try testing.expectEqual(stats.followed + dots * 10, styles.stats.followed);
    try testing.expectEqual(stats.alone, styles.stats.alone);
    try testing.expectEqual(0, window.core.stats.views_rendered);
}

/// Dots whose page declares a property of no typed syntax itself.
const Edged = struct {
    pub const Props = struct { is_on: *const bool, edge: *const []const u8 };

    pub fn render(_: *Edged, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = if (props.is_on.*) classesOf(&.{ "page", "on" }) else classesOf(&.{"page"}) });
        defer ui.close(page);
        ui.setCustom(page, "--green", props.edge.*);
        ui.close(ui.open(.{ .classes = classesOf(&.{"dot"}) }));
    }
};

test "a change of a property of no typed syntax reaches a value that reads a moving one, also one that names currentcolor or a length in em" {
    var is_on = false;
    var edge: []const u8 = "#010203";
    var window: TestWindow = try .init(testing.allocator, testing.io, Edged, .{ .is_on = &is_on, .edge = &edge }, .{ .sheet = mixed_sheet ++ ".dot { color: #0a0b0c }" });
    defer window.deinit();
    try open(&window, &is_on);
    for ([_][]const u8{ "#010203", "#040506", "currentcolor", "#070809 2em", "#010203" }, [_][3]u8{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 10, 11, 12 }, .{ 7, 8, 9 }, .{ 1, 2, 3 } }, 1..) |next, rgb, second| {
        edge = next;
        window.invalidate();
        for (0..2) |half| {
            try frameAt(&window, @as(f64, @floatFromInt(second)) + @as(f64, @floatFromInt(half)) / 2);
            const color = decorOf(&window, 1).effect.backgrounds[0].image.radial.stops[1].color;
            try testing.expectEqual(rgb, [3]u8{ color.r, color.g, color.b });
        }
    }
}

test "an element whose own custom property reads a moving one, also through another, draws it in each frame" {
    for ([_][]const u8{ "--shown: var(--r)", "--shown: var(--between); --between: calc(var(--r) * 1)" }) |own| {
        var buffer: [1024]u8 = undefined;
        var is_on = false;
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, .{ .sheet = try std.mem.print(&buffer,
            \\@property --r {{ syntax: "<length>"; inherits: false; initial-value: 4px }}
            \\.dot {{ width: 40px; height: 40px; --r: 4px; --c: #ff0000; {s}; transition: --r 100s linear; background-image: radial-gradient(circle var(--shown) at 50% 50%, #ff0000, transparent) }}
            \\.on .dot {{ --r: 44px }}
        , .{own}) });
        defer window.deinit();
        try open(&window, &is_on);
        for (1..5) |second| {
            try frameAt(&window, @floatFromInt(second));
            const radius, _ = firstLayerOf(&window, 0);
            try testing.expectApproxEqAbs(4 + @as(f32, @floatFromInt(second)) * 0.4, radius, 0.001);
        }
    }
}

/// A cue that shows a shadow while the pointer is over it, before a dot.
const Cued = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Cued, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = if (props.is_on.*) classesOf(&.{ "page", "on" }) else classesOf(&.{"page"}) });
        defer ui.close(page);
        ui.close(ui.open(.{ .classes = classesOf(&.{"cue"}) }));
        ui.close(ui.open(.{ .classes = classesOf(&.{"dot"}) }));
    }
};

test "a followed element keeps moving when an element before it gains and loses the decor of a shadow" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Cued, .{ .is_on = &is_on }, .{ .sheet = sheet ++ ".cue { width: 40px; height: 40px } .cue:hover { box-shadow: 0 0 4px #000000 }" });
    defer window.deinit();
    try open(&window, &is_on);
    for (1..4) |second| try frameAt(&window, @floatFromInt(second));
    const styles = window.core.styles.?;
    const tape = &window.core.views.items(.tape)[0];
    const first = tape.decorOf(2).?;
    for ([_]f32{ 20, 300 }, [_]u32{ first + 1, first }, 0..) |x, expected, i| {
        try window.dispatch(.{ .pointer_move = .{ .x = x, .y = 20 } });
        for (0..3) |step| {
            const stats = styles.stats;
            const second = 4 + 3 * i + step;
            try frameAt(&window, @floatFromInt(second));
            try testing.expectEqual(expected, tape.decorOf(2).?);
            try testing.expectEqual(stats.followed + 1, styles.stats.followed);
            const radius, _ = firstLayerOf(&window, 1);
            try testing.expectApproxEqAbs(4 + @as(f32, @floatFromInt(second)) * 0.4, radius, 0.001);
        }
    }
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

test "a step that finds a property of no animation restyles the element" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .is_on = &is_on }, .{ .sheet = keyframes_sheet });
    defer window.deinit();
    try window.frame();
    // Every animation of the dots runs from 30 to 50 seconds.
    try frameAt(&window, 31);
    const styles = window.core.styles.?;
    const alone = styles.stats.alone;
    try frameAt(&window, 32);
    try testing.expectEqual(alone, styles.stats.alone);
    styles.custom_motions.animating.items[0].place = 9;
    try frameAt(&window, 33);
    try testing.expect(styles.stats.alone > alone);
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

/// A page whose dot lies in a view of its own, there while `has_card` is.
/// The dot is another element for each `epoch`.
const Shelf = struct {
    pub const Props = struct { has_card: *const bool, is_on: *const bool, epoch: *const u32 };

    pub fn render(_: *Shelf, ui: *Ui, props: Props) !void {
        if (props.has_card.*) _ = ui.mount(Card, .{ .is_on = props.is_on.*, .epoch = props.epoch.* }, .{});
    }

    const Card = struct {
        pub const Props = struct { is_on: bool, epoch: u32 };

        pub fn render(_: *Card, ui: *Ui, props: Card.Props) !void {
            const page = ui.open(.{ .classes = if (props.is_on) classesOf(&.{ "page", "on" }) else classesOf(&.{"page"}) });
            defer ui.close(page);
            ui.close(ui.open(.{ .id = .index(props.epoch), .classes = classesOf(&.{"dot"}) }));
        }
    };

    /// The radius of the dot's gradient and the dot's width, or null while
    /// it is not there.
    fn dotOf(window: *const TestWindow) ?[2]f32 {
        for (window.core.views.items(.tape)) |*tape| {
            if (tape.decors.items.len == 0) continue;
            const radial = tape.decors.items[0].effect.backgrounds[0].image.radial;
            return .{ radial.extent.radii.x.px, tape.nodes.items(.rect)[1].w };
        }
        return null;
    }
};

test "an element whose view went and came back starts its animation again, and shows its values with no transition" {
    const shared =
        \\@property --r { syntax: "<length>"; inherits: false; initial-value: 4px }
        \\@keyframes grow { from { --r: 10px } to { --r: 110px } }
        \\@keyframes zoom { from { font-size: 10px } to { font-size: 110px } }
        \\.page { width: 400px; height: 100px; flex-direction: row }
        \\.dot { width: 1em; height: 40px; background-image: radial-gradient(circle var(--r) at 50% 50%, #ff0000, transparent) }
        \\
    ;
    for ([_]struct { []const u8, [2]f32, [2]f32 }{
        .{ shared ++ ".dot { --r: 10px; font-size: 10px; transition: --r 10s linear, font-size 10s linear } .on .dot { --r: 110px; font-size: 110px }", .{ 110, 110 }, .{ 110, 110 } },
        .{ shared ++ ".dot { animation: grow 10s linear both, zoom 10s linear both }", .{ 10, 10 }, .{ 60, 60 } },
    }) |case| {
        const source, const first, const later = case;
        errdefer std.debug.print("{s}\n", .{source});
        var has_card = true;
        var is_on = false;
        const epoch: u32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Shelf, .{ .has_card = &has_card, .is_on = &is_on, .epoch = &epoch }, .{ .sheet = source });
        defer window.deinit();
        try window.frame();
        is_on = true;
        window.invalidate();
        try frameAt(&window, 0);
        for (1..5) |second| try frameAt(&window, @floatFromInt(second));
        try testing.expectEqual([2]f32{ 50, 50 }, Shelf.dotOf(&window).?);
        const styles = window.core.styles.?;
        // Once with the motions under way, and once with them over.
        for ([_]f64{ 20, 60 }) |second| {
            has_card = false;
            window.invalidate();
            try frameAt(&window, second);
            try testing.expectEqual(null, Shelf.dotOf(&window));
            try testing.expectEqual(0, styles.live_readers.readers.items.len);
            try testing.expect(!styles.custom_motions.hasPlaces());
            try testing.expect(!window.hasFrameTimers());
            has_card = true;
            window.invalidate();
            try frameAt(&window, second + 10);
            try testing.expectEqual(first, Shelf.dotOf(&window).?);
            try frameAt(&window, second + 15);
            try testing.expectEqual(later, Shelf.dotOf(&window).?);
            try frameAt(&window, second + 30);
            try testing.expectEqual([2]f32{ 110, 110 }, Shelf.dotOf(&window).?);
        }
    }
}

test "a body that gives its elements other ids leaves no reader of those that went" {
    const has_card = true;
    const is_on = false;
    var epoch: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Shelf, .{ .has_card = &has_card, .is_on = &is_on, .epoch = &epoch }, .{ .sheet = keyframes_sheet });
    defer window.deinit();
    const styles = window.core.styles.?;
    var followed: usize = 0;
    for (0..20) |round| {
        epoch += 1;
        window.invalidate();
        for (0..3) |step| try frameAt(&window, @floatFromInt(3 * round + step));
        try testing.expectEqual(1, styles.live_readers.readers.items.len);
        try testing.expect(styles.live_readers.reads.items.len <= 2);
        try testing.expect(styles.stats.followed > followed);
        followed = styles.stats.followed;
    }
}
