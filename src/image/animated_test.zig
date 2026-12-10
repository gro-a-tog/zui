//! Tests of animated pictures through the whole frame: a body that names
//! one, the window's clock and frame timers, the store, the atlas, and the
//! software renderer's image, read pixel by pixel.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const image = @import("../image.zig");
const scene = @import("../scene.zig");
const software = @import("../software/root.zig");
const style = @import("../style.zig");
const TestBackend = @import("../testing.zig").Backend;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const WindowOf = @import("../Window.zig").Window;

const red = [4]u8{ 0xff, 0x00, 0x00, 0xff };
const green = [4]u8{ 0x00, 0xff, 0x00, 0xff };
const blue = [4]u8{ 0x00, 0x00, 0xff, 0xff };
const white = [4]u8{ 0xff, 0xff, 0xff, 0xff };

/// An animated picture `width` by `height` texels whose frames are each one
/// of `colors`, every one shown for `milliseconds`, with pixels from `gpa`
/// for a window to take.
fn makeAnimated(gpa: Allocator, width: u32, height: u32, colors: []const [4]u8, milliseconds: i64, plays: ?u32) Allocator.Error!image.Image {
    const frames = try gpa.alloc(image.Frame, colors.len);
    for (frames, colors) |*frame, color| {
        const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
        for (0..pixels.len / 4) |texel| pixels[texel * 4 ..][0..4].* = color;
        frame.* = .{ .pixels = pixels, .duration = .fromMilliseconds(milliseconds) };
    }
    return .{ .width = width, .height = height, .pixels = frames[0].pixels, .animation = .{ .frames = frames, .plays = plays } };
}

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

/// A column of boxes, each of which holds a picture or hides one, in a
/// scroll container when `props.scrolls`.
const Reel = struct {
    pub const Props = struct {
        sources: *const []const image.Source,
        looks: []const image.Look = &.{},
        /// What the box around every picture declares.
        around: *const style.Box,
        /// Whether that box hides what it holds.
        is_hidden: *const bool = &false,
        scrolls: bool = false,
        runs: *u32,
    };

    pub fn render(_: *Reel, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = if (props.scrolls)
            ui.scroll(.{ .id = .named("page"), .width = .fill, .height = .fill })
        else
            ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        for (props.sources.*, 0..) |source, i| {
            const around = ui.open(props.around.*);
            defer ui.close(around);
            if (props.is_hidden.*) ui.styleVisibility(.hidden);
            const look: image.Look = if (i < props.looks.len) props.looks[i] else .{};
            _ = ui.image(source, .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } }, look);
        }
        // What a scroll moves the pictures out of the window over.
        if (props.scrolls) ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 400 } }));
    }
};

/// A window that the software renderer draws, which draws only the damage.
const DrawnWindow = WindowOf(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});

fn pixelAt(renderer: *const software.Renderer, x: usize, y: usize) [4]u8 {
    return renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4].*;
}

/// What the platform does when it takes a frame at `now`: the clock, the
/// frame timers, and a frame when the window needs one. Returns whether it
/// drew.
fn frameAt(window: anytype, now: Io.Timestamp) !bool {
    try window.runTimers(now);
    try window.runFrameTimers();
    if (!window.needsFrame()) return false;
    const undrawn = window.undrawn_frames;
    try window.frame();
    return window.undrawn_frames == undrawn;
}

const plain: style.Box = .{};

test "an animated picture moves on when its frame has shown for its time, and runs no body" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    const handle = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green, blue }, 100, null));
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try testing.expect(try frameAt(&window, at(0)));
    try testing.expectEqual(red, pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(1, runs);

    // The window's loop sleeps until the frame has shown for its time.
    try testing.expectEqual(@as(?Io.Timestamp, at(100)), window.nextDeadline());
    try testing.expect(!try frameAt(&window, at(99)));
    try testing.expectEqual(red, pixelAt(&window.renderer, 5, 5));

    for ([_][4]u8{ green, blue, red, green }, 1..) |color, turn| {
        try testing.expect(try frameAt(&window, at(@intCast(turn * 100))));
        try testing.expectEqual(color, pixelAt(&window.renderer, 5, 5));
        try testing.expectEqual(white, pixelAt(&window.renderer, 25, 5));
        try testing.expectEqual(@as(?Io.Timestamp, at(@intCast((turn + 1) * 100))), window.nextDeadline());
        // The frame ran no body, laid nothing out, and painted no segment.
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, window.core.stats.layouts);
        try testing.expectEqual(0, window.core.stats.segments_painted);
    }
    try testing.expectEqual(1, runs);
}

test "a frame that moves a picture on damages the picture's rectangle and nothing else" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: TestWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .has_damage = true });
    defer window.deinit();
    const moving = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green }, 100, null));
    const slower = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ blue, white }, 250, null));
    const both = [_]image.Source{ .{ .handle = moving }, .{ .handle = slower } };
    sources = &both;
    try testing.expect(try frameAt(&window, at(0)));
    window.core.scene.damage.clear();

    // The first picture is at the window's corner, and the second under it.
    try testing.expect(try frameAt(&window, at(100)));
    try testing.expectEqualSlices(scene.PixelRect, &.{.{ .x = 0, .y = 0, .w = 20, .h = 10 }}, window.core.scene.damage.rects());
    window.core.scene.damage.clear();
    // Both are due, and the damage holds the two rectangles as one.
    try testing.expect(try frameAt(&window, at(250)));
    try testing.expectEqualSlices(scene.PixelRect, &.{.{ .x = 0, .y = 0, .w = 20, .h = 20 }}, window.core.scene.damage.rects());
    window.core.scene.damage.clear();
    try testing.expectEqual(1, runs);
}

test "an animated picture that a scroll moves out of its container stays on its frame, and goes on when it shows again" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .scrolls = true, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    const handle = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green, blue }, 100, null));
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try testing.expect(try frameAt(&window, at(0)));
    try testing.expect(try frameAt(&window, at(100)));
    try testing.expectEqual(green, pixelAt(&window.renderer, 5, 5));

    // The scroll moves the picture above the window.
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 50, .y = 30 }, .delta = .{ .x = 0, .y = 50 } } });
    try testing.expect(try frameAt(&window, at(150)));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 5));
    // Its time comes, and nothing is drawn and no picture is due on the
    // clock, on which the container's scrollbar still waits to fade.
    const store = &window.core.scene.images;
    for ([_]i64{ 200, 300, 900 }) |now| {
        _ = try frameAt(&window, at(now));
        try testing.expectEqual(white, pixelAt(&window.renderer, 5, 5));
        try testing.expectEqual(null, store.nextDue(window.core.now));
        try testing.expect(!store.hasMoved(&window.core.scene));
    }
    try testing.expectEqual(1, store.at(0).playback.?.frame);

    // Back in the window, its time has long come, so the frame that shows
    // it again shows the frame after the one it reached, and no later one.
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 50, .y = 30 }, .delta = .{ .x = 0, .y = -50 } } });
    try testing.expect(try frameAt(&window, at(1000)));
    try testing.expectEqual(blue, pixelAt(&window.renderer, 5, 5));
    // Late by more than its frame's time, it goes on from now.
    try testing.expectEqual(at(1100), store.nextDue(window.core.now).?);
    try testing.expectEqual(1, runs);
}

test "an animated picture in an element that is not drawn stays on its frame" {
    const gpa = testing.allocator;
    for ([_]bool{ false, true }) |by_visibility| {
        var runs: u32 = 0;
        var sources: []const image.Source = &.{};
        var around: style.Box = .{};
        var is_hidden = false;
        var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &around, .is_hidden = &is_hidden, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
        defer window.deinit();
        const handle = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green, blue }, 100, null));
        const one = [_]image.Source{.{ .handle = handle }};
        sources = &one;
        try testing.expect(try frameAt(&window, at(0)));
        try testing.expect(try frameAt(&window, at(100)));
        try testing.expectEqual(green, pixelAt(&window.renderer, 5, 5));

        // `visibility: hidden` in one turn, and `display: none` in the other.
        if (by_visibility) is_hidden = true else around = .{ .display = .none };
        window.invalidate();
        try testing.expect(try frameAt(&window, at(150)));
        try testing.expectEqual(white, pixelAt(&window.renderer, 5, 5));
        for ([_]i64{ 200, 300, 900 }) |now| {
            try testing.expect(!try frameAt(&window, at(now)));
            try testing.expectEqual(null, window.nextDeadline());
        }
        try testing.expectEqual(0, window.core.scene.images.playing.items.len);

        // Drawn again, it shows the frame it reached, for that frame's time.
        is_hidden = false;
        around = .{};
        window.invalidate();
        try testing.expect(try frameAt(&window, at(1000)));
        try testing.expectEqual(green, pixelAt(&window.renderer, 5, 5));
        try testing.expectEqual(@as(?Io.Timestamp, at(1100)), window.nextDeadline());
        try testing.expect(try frameAt(&window, at(1100)));
        try testing.expectEqual(blue, pixelAt(&window.renderer, 5, 5));
    }
}

test "an animated picture waits for the platform to take a frame, and asks nothing of the clock meanwhile" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    const handle = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green, blue }, 100, null));
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try testing.expect(try frameAt(&window, at(0)));

    // The clock moves, as a loop's does, and the platform takes no frame,
    // as a compositor takes none of a covered window.
    for ([_]i64{ 100, 200, 5000 }) |now| {
        try window.runTimers(at(now));
        try testing.expect(!window.needsFrame());
        try testing.expectEqual(null, window.nextDeadline());
    }
    try testing.expectEqual(red, pixelAt(&window.renderer, 5, 5));

    // The frame the platform then takes shows the next frame and no later
    // one.
    try testing.expect(try frameAt(&window, at(5000)));
    try testing.expectEqual(green, pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(@as(?Io.Timestamp, at(5100)), window.nextDeadline());
}

test "a picture plays as often as its file says and then stays on its last frame" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    const handle = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green, blue }, 100, 2));
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try testing.expect(try frameAt(&window, at(0)));
    for ([_][4]u8{ green, blue, red, green, blue }, 1..) |color, turn| {
        try testing.expect(try frameAt(&window, at(@intCast(turn * 100))));
        try testing.expectEqual(color, pixelAt(&window.renderer, 5, 5));
    }
    try testing.expectEqual(null, window.nextDeadline());
    try testing.expect(!try frameAt(&window, at(600)));
    try testing.expectEqual(blue, pixelAt(&window.renderer, 5, 5));
    // A body that runs again draws the last frame and starts nothing.
    window.invalidate();
    _ = try frameAt(&window, at(700));
    try testing.expectEqual(blue, pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(null, window.nextDeadline());
    try testing.expectEqual(0, window.core.scene.images.playing.items.len);
}

test "the still look shows an animated picture's first frame beside the picture as it plays" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    const looks = [_]image.Look{ .{ .is_still = true }, .{} };
    var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .looks = &looks, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    const handle = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green, blue }, 100, null));

    // Alone, the still picture asks nothing of the clock.
    const still = [_]image.Source{.{ .handle = handle }};
    sources = &still;
    try testing.expect(try frameAt(&window, at(0)));
    try testing.expectEqual(red, pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(null, window.nextDeadline());
    try testing.expectEqual(0, window.core.scene.images.playing.items.len);
    try testing.expect(!try frameAt(&window, at(100)));

    const twice = [_]image.Source{ .{ .handle = handle }, .{ .handle = handle } };
    sources = &twice;
    window.invalidate();
    try testing.expect(try frameAt(&window, at(200)));
    try testing.expect(try frameAt(&window, at(300)));
    try testing.expectEqual(red, pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(green, pixelAt(&window.renderer, 5, 15));

    // Removed, both go, and the window draws neither.
    window.removeImage(handle);
    try testing.expectEqual(0, window.core.scene.images.playing.items.len);
    window.invalidate();
    _ = try frameAt(&window, at(400));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 15));
}

/// Two frames of 3 by 2 pixels, the first shown for no time and the second
/// for a tenth of a second, played without end: red, green and blue above
/// white, black and yellow, and then stripes of black and white.
const striped_gif = "\x47\x49\x46\x38\x39\x61\x03\x00\x02\x00\xf2\x05\x00\x00\x00\x00\xff\x00\x00\x00" ++
    "\xff\x00\xff\xff\x00\x00\x00\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x21\xff\x0b" ++
    "\x4e\x45\x54\x53\x43\x41\x50\x45\x32\x2e\x30\x03\x01\x00\x00\x00\x21\xf9\x04\x00" ++
    "\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x03\x00\x02\x00\x00\x03\x04\x18\x42\x05\x93" ++
    "\x00\x21\xf9\x04\x00\x0a\x00\x00\x00\x2c\x00\x00\x00\x00\x03\x00\x02\x00\x80\x00" ++
    "\x00\x00\xff\xff\xff\x02\x03\x44\x6c\x05\x00\x3b";

/// One box that a sheet gives a background.
const Backed = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Backed, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        ui.close(ui.open(.{ .classes = &.{.named("backed")} }));
    }
};

test "a sheet's animated background-image plays as a picture of a body does" {
    const gpa = testing.allocator;
    const encoder = std.base64.standard.Encoder;
    var encoded: [encoder.calcSize(striped_gif.len)]u8 = undefined;
    const sheet = try gpa.print(".backed {{ width: 3px; height: 2px; background-image: url(data:image/gif;base64,{s}) }}", .{encoder.encode(&encoded, striped_gif)});
    defer gpa.free(sheet);
    var runs: u32 = 0;
    var window: DrawnWindow = try .init(gpa, testing.io, Backed, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0x808080), .sheet = sheet });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    try testing.expectEqual(red, pixelAt(&window.renderer, 0, 0));
    try testing.expectEqual(green, pixelAt(&window.renderer, 1, 0));
    try testing.expectEqual(white, pixelAt(&window.renderer, 0, 1));

    // The first frame asks for no time, and shows for a tenth of a second.
    try testing.expectEqual(@as(?Io.Timestamp, at(100)), window.nextDeadline());
    try testing.expect(try frameAt(&window, at(100)));
    // Stripes of black and white, which hold neither red nor green.
    for ([_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 0 }, .{ 0, 1 } }) |place| {
        const pixel = pixelAt(&window.renderer, place[0], place[1]);
        try testing.expect(pixel[0] == pixel[1] and pixel[1] == pixel[2]);
    }
    try testing.expectEqual(@as(?Io.Timestamp, at(200)), window.nextDeadline());
    try testing.expect(try frameAt(&window, at(200)));
    try testing.expectEqual(red, pixelAt(&window.renderer, 0, 0));
    try testing.expectEqual(1, runs);
    try testing.expectEqual(0, window.core.stats.segments_painted);
}

/// Shows a box whose sheet names the striped GIF in `declarations`, which
/// holds `{s}` where the file's URL goes, and expects the picture to play:
/// due a tenth of a second after the first frame, and on its second frame
/// after a frame of the window then, with one run of the body.
fn expectSheetPlays(comptime declarations: []const u8) !void {
    const gpa = testing.allocator;
    const encoder = std.base64.standard.Encoder;
    var encoded: [encoder.calcSize(striped_gif.len)]u8 = undefined;
    const sheet = try gpa.print(".backed {{ width: 6px; height: 4px; " ++ declarations ++ " }}", .{encoder.encode(&encoded, striped_gif)});
    defer gpa.free(sheet);
    var runs: u32 = 0;
    var window: DrawnWindow = try .init(gpa, testing.io, Backed, .{ .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0x808080), .sheet = sheet });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    const store = &window.core.scene.images;
    try testing.expectEqual(1, store.playing.items.len);
    try testing.expectEqual(@as(?Io.Timestamp, at(100)), window.nextDeadline());
    try testing.expect(try frameAt(&window, at(100)));
    try testing.expectEqual(1, store.playing.items.len);
    const playback = store.at(store.playing.items[0]).playback orelse return error.NotAnimated;
    try testing.expectEqual(1, playback.frame);
    try testing.expectEqual(@as(?Io.Timestamp, at(200)), window.nextDeadline());
    try testing.expectEqual(1, runs);
}

test "a sheet's animated mask-image plays" {
    try expectSheetPlays("background: #ff0000; mask-image: url(data:image/gif;base64,{s})");
}

test "a sheet's animated border-image plays" {
    try expectSheetPlays("border: 1px solid; border-image: url(data:image/gif;base64,{s}) 1");
}

test "a picture drawn at a quarter of its size moves on at the level it draws" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    const handle = try window.addImage(try makeAnimated(gpa, 80, 40, &.{ red, green, blue }, 100, null));
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try testing.expect(try frameAt(&window, at(0)));
    const picture = window.core.scene.images.at(0);
    try testing.expectEqual(2, picture.mips.items.len);
    try testing.expect(!picture.is_resident);
    for ([_][4]u8{ green, blue, red, green, blue, red }, 1..) |color, turn| {
        try testing.expect(try frameAt(&window, at(@intCast(turn * 100))));
        try testing.expectEqual(color, pixelAt(&window.renderer, 5, 5));
    }
}

test "a frame that moves a picture on allocates nothing once each frame has shown" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: DrawnWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    const small = try window.addImage(try makeAnimated(gpa, 20, 10, &.{ red, green, blue }, 100, null));
    const large = try window.addImage(try makeAnimated(gpa, 80, 40, &.{ blue, red }, 100, null));
    const both = [_]image.Source{ .{ .handle = small }, .{ .handle = large } };
    sources = &both;
    try testing.expect(try frameAt(&window, at(0)));
    try testing.expect(try frameAt(&window, at(100)));

    for (2..12) |turn| {
        const before = failing;
        try testing.expect(try frameAt(&window, at(@intCast(turn * 100))));
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

test "a window that shows no moving picture has nothing due and steps nothing" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: TestWindow = try .init(gpa, testing.io, Reel, .{ .sources = &sources, .around = &plain, .runs = &runs }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    const pixels = try gpa.alloc(u8, 20 * 10 * 4);
    @memset(pixels, 0x80);
    const handle = try window.addImage(.{ .width = 20, .height = 10, .pixels = pixels });
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try testing.expect(try frameAt(&window, at(0)));
    try testing.expectEqual(0, window.core.scene.images.playing.items.len);
    try testing.expectEqual(null, window.core.scene.images.at(0).playback);
    try testing.expectEqual(null, window.nextDeadline());
    try testing.expect(!try frameAt(&window, at(1000)));
}
