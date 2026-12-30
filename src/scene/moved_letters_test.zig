//! Tests of the letters of an element that a transform moves by a part of a
//! device pixel: at rest they stand on whole device pixels, as in Chrome and
//! WebKitGTK, and while a motion is under way they go exactly with their
//! element, as in Chrome.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const text = @import("../text.zig");
const Solid = @import("../testing/Text.zig");
const Ui = @import("../Ui.zig");
const classes = @import("../css/cascade/examples.zig").classes;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = Edged;
};
const Window = @import("../Window.zig").Window(Software);

/// The testing stack with the first and the last row of each letter empty, so
/// that one drawn between two rows of pixels is soft at both.
const Edged = struct {
    solid: Solid,

    pub const Options = Solid.Options;

    pub fn init(gpa: Allocator, io: Io, options: Options) !Edged {
        return .{ .solid = try .init(gpa, io, options) };
    }

    pub fn deinit(stack: *Edged) void {
        stack.solid.deinit();
    }

    pub fn matchFont(stack: *Edged, font: text.Font) !text.FontId {
        return stack.solid.matchFont(font);
    }

    pub fn metrics(stack: *Edged, font: text.FontId, px: f32) text.Metrics {
        return stack.solid.metrics(font, px);
    }

    pub fn shape(stack: *Edged, gpa: Allocator, bytes: []const u8, font: text.FontId, px: f32, direction: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) !void {
        return stack.solid.shape(gpa, bytes, font, px, direction, out);
    }

    pub fn rasterize(stack: *Edged, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) !text.GlyphImage {
        const first = out.items.len;
        const image = try stack.solid.rasterize(gpa, key, out);
        const texels = out.items[first..];
        if (image.height == 0) return image;
        const across = texels.len / image.height;
        @memset(texels[0..across], 0);
        @memset(texels[texels.len - across ..], 0);
        return image;
    }
};

/// A page with the box `outer` around the box `inner`, whose text is a letter
/// in the color of the text and one in colors of its own.
const Page = struct {
    pub const Props = struct {
        /// Whether the boxes have the class `on` too.
        is_on: *const bool,
        /// Whether a view of its own declares the inner box.
        is_mounted: bool = false,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const outer = ui.open(.{ .classes = if (props.is_on.*) classes(&.{ "outer", "on" }) else classes(&.{"outer"}) });
        defer ui.close(outer);
        if (props.is_mounted) {
            _ = ui.mount(Inner, .{ .is_on = props.is_on.* }, .{ .width = .fill, .height = .fill });
        } else {
            Inner.declare(ui, props.is_on.*);
        }
    }

    const Inner = struct {
        pub const Props = struct { is_on: bool };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            declare(ui, props.is_on);
        }

        fn declare(ui: *Ui, is_on: bool) void {
            const slot = ui.open(.{ .width = .fill, .height = .fill, .classes = classes(&.{"slot"}) });
            defer ui.close(slot);
            const inner = ui.open(.{ .classes = if (is_on) classes(&.{ "inner", "on" }) else classes(&.{"inner"}) });
            defer ui.close(inner);
            ui.write("a\u{1F600}", .{});
        }
    };
};

/// The rules of every page of these tests. The letters stand at the corner of
/// the inner box, whose own is at 10, 10.
const base =
    \\.page { background: #808080; color: #000000 }
    \\.outer { position: absolute; left: 0; top: 0; width: 80px; height: 50px }
    \\.inner { position: absolute; left: 10px; top: 10px; width: 41px; height: 21px }
    \\
;

const still = false;

/// A window of `rules` that drew its first frame.
fn open(comptime rules: []const u8, props: Page.Props, scale: f32) !Window {
    return openSheet(base ++ rules, props, scale);
}

fn openSheet(sheet: []const u8, props: Page.Props, scale: f32) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .size = .{ .w = 80, .h = 50 }, .scale = scale, .sheet = sheet });
    errdefer window.deinit();
    try window.runTimers(.zero);
    try window.frame();
    return window;
}

/// Runs the timers of `window` at `at` after the first frame, and draws what
/// they ask for.
fn runTo(window: *Window, at: Io.Duration) !void {
    try window.runTimers(Io.Timestamp.zero.addDuration(at));
    try window.runFrameTimers();
    while (window.needsFrame()) try window.frame();
}

fn isSamePicture(a: *const Window, b: *const Window) bool {
    return std.mem.eql(u8, a.renderer.pixels(), b.renderer.pixels());
}

/// Fails unless the two windows show the same picture, and names the first
/// pixel that differs. A channel may differ by one step, as two groups that
/// fade round it apart.
fn expectSamePicture(expected: *const Window, actual: *const Window) !void {
    try testing.expectEqual(expected.renderer.size, actual.renderer.size);
    const across = expected.renderer.size[0];
    for (expected.renderer.pixels(), actual.renderer.pixels(), 0..) |wanted, shown, at| {
        if (@max(wanted, shown) - @min(wanted, shown) <= 1) continue;
        std.debug.print("at {d}, {d}: expected {d}, found {d}\n", .{ (at / 4) % across, at / 4 / across, wanted, shown });
        return error.TestExpectedEqual;
    }
}

/// How far down the inner box's black letter starts in `window`, in device
/// pixels, by how much of its first row of pixels it covers.
fn letterTop(window: *const Window) !f32 {
    const across = window.renderer.size[0];
    const paper = 0x80;
    const x: usize = @intFromFloat(14 * window.core.scene.scale);
    for (0..window.renderer.size[1]) |y| {
        const red = window.renderer.pixels()[(y * across + x) * 4];
        if (red < paper) return @as(f32, @floatFromInt(y)) + @as(f32, @floatFromInt(red)) / paper;
    }
    return error.TestExpectedLetter;
}

/// Fails unless the letter starts where the letter of a box at 10 does when
/// the box moves to `down`.
fn expectLetterAt(window: *const Window, down: f32) !void {
    try testing.expectApproxEqAbs(down + letter_drop, try letterTop(window), 0.02);
}

/// How far below the corner of its box a letter starts, for its empty row.
const letter_drop = 1;

test "the letters of a box that a percent moves by half a pixel are those of the same box at whole pixels, at each scale" {
    for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| {
        errdefer std.debug.print("at the scale {d}\n", .{scale});
        var centered = try open(".inner { left: 40px; top: 40px; transform: translate(-50%, -50%) }", .{ .is_on = &still }, scale);
        defer centered.deinit();
        // Half of 41 and half of 21 back, to the nearest device pixel.
        const left = @floor((40 - 20.5) * scale + 0.5) / scale;
        const top = @floor((40 - 10.5) * scale + 0.5) / scale;
        var buffer: [base.len + 64]u8 = undefined;
        const sheet = try std.mem.print(&buffer, "{s}.inner {{ left: {d}px; top: {d}px }}", .{ base, left, top });
        var placed = try openSheet(sheet, .{ .is_on = &still }, scale);
        defer placed.deinit();
        try expectSamePicture(&placed, &centered);
    }
}

test "a move at rest puts letters on the nearest device pixels, a half going right and down, and rounds the sum of nested moves once" {
    const cases = .{
        .{ ".inner { transform: translate(0.4px, 0.4px) }", 0, 0 },
        .{ ".inner { transform: translate(0.5px, 0.5px) }", 1, 1 },
        .{ ".inner { transform: translate(-0.5px, -0.5px) }", 0, 0 },
        .{ ".inner { transform: translate(-0.6px, -0.6px) }", -1, -1 },
        .{ ".inner { translate: 3.5px 2.6px }", 4, 3 },
        .{ ".inner { transform: translate(0.3px, 0.3px) } .outer { transform: translate(0.3px, 0.3px) }", 1, 1 },
        .{ ".inner { transform: translate(0.3px, 0.3px); opacity: 0.999 } .outer { transform: translate(0.3px, 0.3px); opacity: 0.999 }", 1, 1 },
    };
    inline for (cases) |case| for ([_]bool{ false, true }) |is_mounted| {
        errdefer std.debug.print("{s} {any}\n", .{ case[0], is_mounted });
        var moved = try open(case[0], .{ .is_on = &still, .is_mounted = is_mounted }, 1);
        defer moved.deinit();
        const faded = comptime if (std.mem.find(u8, case[0], "opacity") != null) "; opacity: 0.999 } .outer { opacity: 0.999" else "";
        var placed = try open(std.fmt.comptimePrint(".inner {{ left: {d}px; top: {d}px{s} }}", .{ 10 + case[1], 10 + case[2], faded }), .{ .is_on = &still, .is_mounted = is_mounted }, 1);
        defer placed.deinit();
        try expectSamePicture(&placed, &moved);
    };
}

test "letters go exactly with a box that scales or turns" {
    inline for (.{ "scale(2)", "rotate(10deg)" }) |more| {
        var windows: [3]Window = undefined;
        var count: usize = 0;
        defer for (windows[0..count]) |*window| window.deinit();
        inline for (.{ "0", "0.5px", "1px" }, &windows) |down, *window| {
            window.* = try open(".inner { transform: translate(0, " ++ down ++ ") " ++ more ++ " }", .{ .is_on = &still }, 1);
            count += 1;
        }
        try testing.expect(!isSamePicture(&windows[0], &windows[1]));
        try testing.expect(!isSamePicture(&windows[1], &windows[2]));
    }
}

/// What moves the inner box down by 10.5 pixels in a second once it is `on`,
/// as steps that a transition or an animation takes.
const motions = [_][]const u8{
    ".inner { transition: transform 1s linear } .inner.on { transform: translateY(10.5px) }",
    ".inner { transition: translate 1s linear } .inner.on { translate: 0 10.5px }",
    "@keyframes sink { to { transform: translateY(10.5px) } } .inner.on { animation: sink 1s linear forwards }",
    "@keyframes sink { to { translate: 0 10.5px } } .inner.on { animation: sink 1s linear forwards }",
};

test "letters go exactly with their box while it moves, and the frame that ends the motion puts them on whole device pixels" {
    inline for (motions) |rules| for ([_]bool{ false, true }) |is_mounted| {
        errdefer std.debug.print("{s} {any}\n", .{ rules, is_mounted });
        var is_on = false;
        var window = try open(rules, .{ .is_on = &is_on, .is_mounted = is_mounted }, 1);
        defer window.deinit();
        try expectLetterAt(&window, 10);
        is_on = true;
        window.invalidate();
        try runTo(&window, .zero);
        for ([_]i64{ 250, 500, 750 }) |milliseconds| {
            try runTo(&window, .fromMilliseconds(milliseconds));
            try expectLetterAt(&window, 10 + 10.5 * @as(f32, @floatFromInt(milliseconds)) / 1000);
        }
        try runTo(&window, .fromMilliseconds(1000));
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try expectLetterAt(&window, 21);
        var rested = try open(".inner { transform: translateY(10.5px) }", .{ .is_on = &still, .is_mounted = is_mounted }, 1);
        defer rested.deinit();
        try expectSamePicture(&rested, &window);
    };
}

test "the letters of a box at rest go exactly with a box around it that moves" {
    const motion = ".outer { transition: transform 1s linear } .outer.on { transform: translateY(10.5px) } .inner { transform: translateY(0.2px) }";
    inline for (.{ "", ".outer, .slot { transform-style: preserve-3d }" }) |space| for ([_]bool{ false, true }) |is_mounted| {
        errdefer std.debug.print("{s} {any}\n", .{ space, is_mounted });
        var is_on = false;
        var window = try open(motion ++ space, .{ .is_on = &is_on, .is_mounted = is_mounted }, 1);
        defer window.deinit();
        is_on = true;
        window.invalidate();
        try runTo(&window, .zero);
        try runTo(&window, .fromMilliseconds(500));
        try expectLetterAt(&window, 15.45);
        try runTo(&window, .fromMilliseconds(1000));
        try expectLetterAt(&window, 21);
    };
}

test "letters stand on whole device pixels while an animation waits, is paused or holds its end" {
    const cases = [_][]const u8{
        "@keyframes sink { from { transform: translateY(0.4px) } to { transform: translateY(9px) } } .inner { animation: sink 1s linear 60s backwards }",
        "@keyframes sink { to { transform: translateY(0.8px) } } .inner { animation: sink 1s linear -0.5s paused }",
        "@keyframes sink { to { transform: translateY(0.4px) } } .inner { animation: sink 1ms linear forwards }",
    };
    inline for (cases) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        var window = try open(rules, .{ .is_on = &still }, 1);
        defer window.deinit();
        try runTo(&window, .fromMilliseconds(100));
        try expectLetterAt(&window, 10);
    }
    // One that pauses on its way puts them there too, and moves them exactly
    // again once it goes on.
    var is_on = false;
    var window = try open("@keyframes sink { to { transform: translateY(10px) } } .inner { animation: sink 1s linear } .inner.on { animation-play-state: paused }", .{ .is_on = &is_on }, 1);
    defer window.deinit();
    try runTo(&window, .fromMilliseconds(240));
    try expectLetterAt(&window, 12.4);
    is_on = true;
    window.invalidate();
    try runTo(&window, .fromMilliseconds(240));
    try expectLetterAt(&window, 12);
    is_on = false;
    window.invalidate();
    try runTo(&window, .fromMilliseconds(260));
    try runTo(&window, .fromMilliseconds(300));
    try testing.expect(@mod(try letterTop(&window), 1) != 0);
}

test "letters stand on whole device pixels while a transition waits in its delay" {
    var is_on = false;
    var window = try open(".inner { transform: translateY(0.4px); transition: transform 1s linear 1s } .inner.on { transform: translateY(10.4px) }", .{ .is_on = &is_on }, 1);
    defer window.deinit();
    is_on = true;
    window.invalidate();
    try runTo(&window, .zero);
    try runTo(&window, .fromMilliseconds(900));
    try expectLetterAt(&window, 10);
    try runTo(&window, .fromMilliseconds(1500));
    try expectLetterAt(&window, 15.4);
}

test "a group that keeps its picture shows the letters of a plane inside it on whole device pixels once its motion ends, though its transform stays" {
    // The inner box is where it ends from the start of the motion on.
    const motion = ".inner { transition: transform 1s steps(1, start) } .inner.on { transform: translateY(10.5px) }";
    inline for (.{
        ".page { filter: brightness(50%) } .outer { transform: translateX(1px) }",
        ".outer { filter: brightness(50%); transform: translateX(1px) }",
    }) |group| for ([_]bool{ false, true }) |is_mounted| {
        errdefer std.debug.print("{s} {any}\n", .{ group, is_mounted });
        var is_on = false;
        var window = try open(group ++ motion, .{ .is_on = &is_on, .is_mounted = is_mounted }, 1);
        defer window.deinit();
        is_on = true;
        window.invalidate();
        try runTo(&window, .zero);
        try runTo(&window, .fromMilliseconds(500));
        var rested = try open(group ++ ".inner { transform: translateY(10.5px) }", .{ .is_on = &still, .is_mounted = is_mounted }, 1);
        defer rested.deinit();
        try testing.expect(!isSamePicture(&rested, &window));
        try runTo(&window, .fromMilliseconds(1000));
        try expectSamePicture(&rested, &window);
    };
}

test "a percent of a translation is of the width before the box's edges moved to device pixels, wherever the box starts" {
    inline for (.{ "10px", "10.3px", "10.7px" }) |left| {
        var window = try open(".inner { left: " ++ left ++ "; width: 20.4px; height: 10.6px; transform: translate(-50%, 100%) }", .{ .is_on = &still }, 1);
        defer window.deinit();
        const scene = &window.core.scene;
        const transform = scene.spatial.items[window.core.views.items(.segment)[0]].planes.items[0].transform;
        try testing.expectApproxEqAbs(-10.2, transform.r0.w, 1e-3);
        try testing.expectApproxEqAbs(10.6, transform.r1.w, 1e-3);
    }
}
