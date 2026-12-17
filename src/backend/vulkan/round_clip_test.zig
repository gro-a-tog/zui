//! Rounded clips inside effect groups and effect groups inside rounded
//! clips, drawn by this renderer and by `zui.software.Renderer`, and
//! compared pixel by pixel, in the first frame and in each frame after it
//! that a look, a scroll, a view's body or a resize draws.
//!
//! The Matrix client's window is a group, since its shell blurs what is
//! behind it, and its room is a rounded sheet that clips. The software
//! renderer drew its first frame with the sheet's corners round, and this
//! one every frame after with them square: it drew a group's records into
//! the group's texture with no curve, and composited the texture with none
//! (`.audit/probes/round-clip-repaint/README.md`).
//!
//! The two are held to the tolerance of `effects_test.zig`, two steps of
//! 255, as a group's texture is kept in bytes here and in floats there. As
//! there, the root's padding keeps what a backdrop blur reads inside the
//! window, since this renderer blurs in nothing from past the window's
//! edge, and the software renderer blurs in the edge's pixels.
//!
//! Modelled on `effects_test.zig`, which draws a window's scene with both
//! renderers and saves the pictures and their difference.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const style = zui.style;
const Ui = zui.Ui;
const build_options = @import("build_options");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

const tolerance = 2;

const red: Color = .rgb(0xdc2626);
const blue: Color = .rgb(0x2563eb);
const amber: Color = .rgb(0xf59e0b);
const ink: Color = .rgb(0x111827);
const paper: Color = .rgb(0xe5e7eb);
const lit: Color = .rgb(0x60a5fa);

const stripes = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 45, .repeating = true, .stops = &.{
    .{ .color = red, .at = .pixels(0) },  .{ .color = red, .at = .pixels(8) },
    .{ .color = blue, .at = .pixels(8) }, .{ .color = blue, .at = .pixels(16) },
} } } }};
const frost = [_]style.Filter{.{ .blur = 4 }};
const faint = [_]style.Filter{.{ .opacity = 0.8 }};

/// What the body of `Room` paints at its foot, which a test changes and
/// then runs the body again.
var foot_color: Color = amber;

/// A list that scrolls, painted to its edges, as the client's timeline is,
/// in a view of its own.
const List = struct {
    pub const Props = struct {};

    pub fn render(_: *List, ui: *Ui, _: Props) !void {
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .background = paper });
        ui.styleScrollbar(.{ .width = .none });
        for (0..12) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 16 }, .background = if (i % 2 == 0) paper else amber, .hover = .{ .background = lit } }));
        ui.close(list);
    }
};

/// A shell that blurs what is behind it, as the client's glass does,
/// around a sheet rounded by 14 with a border of 1 that clips the list and
/// a foot. With `nested`, the foot is a group that holds a clip of its
/// own, rounded at its top-left corner. In a window 160 by 120 the sheet
/// is from 26 to 134 across and down to 94, its rows start at 27, 16 high,
/// and with `nested` the foot fills 29 to 131 across, 67 to 91 down.
const Room = struct {
    pub const Props = struct { nested: bool = false };

    pub fn render(_: *Room, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(16), .backgrounds = &stripes });
        defer ui.close(root);
        const shell = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .background = .rgba(0xffffff4d), .backdrop_filter = &frost });
        defer ui.close(shell);
        const sheet = ui.open(.{ .id = .named("sheet"), .width = .fill, .height = .fill, .clip = true, .radius = .all(14), .border = .{ .widths = .all(1), .color = .rgba(0x00000000) }, .background = ink });
        defer ui.close(sheet);
        _ = ui.mount(List, .{}, .{ .id = .named("timeline"), .width = .fill, .height = .fill });
        if (!props.nested) {
            ui.close(ui.open(.{ .id = .named("foot"), .width = .fill, .height = .{ .fixed = 24 }, .background = foot_color }));
            return;
        }
        const group = ui.open(.{ .width = .fill, .height = .{ .fixed = 28 }, .padding = .all(2), .background = red, .filter = &faint });
        defer ui.close(group);
        const inner = ui.open(.{ .width = .fill, .height = .fill, .clip = true, .radius = .{ .top_left = 12 } });
        defer ui.close(inner);
        ui.close(ui.open(.{ .id = .named("foot"), .width = .fill, .height = .fill, .background = foot_color }));
    }
};

/// A rounded sheet that clips a child whose filter makes it a group, which
/// fills the sheet, with no group around the sheet.
const Grouped = struct {
    pub const Props = struct {};

    pub fn render(_: *Grouped, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .backgrounds = &stripes });
        defer ui.close(root);
        const sheet = ui.open(.{ .width = .fill, .height = .fill, .clip = true, .radius = .all(16), .background = ink });
        defer ui.close(sheet);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = amber, .filter = &faint }));
    }
};

/// A sheet rounded by 16 that clips a square whose backdrop blurs what is
/// behind it: the sheet's paper and, outside the sheet's top-left curve,
/// the root's stripes, with no group around the sheet. The root's padding
/// keeps what the blur reads inside the window.
const Frosted = struct {
    pub const Props = struct {};

    pub fn render(_: *Frosted, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(16), .backgrounds = &stripes });
        defer ui.close(root);
        const sheet = ui.open(.{ .width = .fill, .height = .fill, .clip = true, .radius = .all(16), .background = paper });
        defer ui.close(sheet);
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .backdrop_filter = &frost }));
    }
};

const Difference = struct {
    largest: u8 = 0,
    x: usize = 0,
    y: usize = 0,
    over: u32 = 0,
    /// Whether the probe's pixel was off its color.
    is_probe_off: bool = false,

    fn isFailure(difference: Difference) bool {
        return difference.over != 0 or difference.is_probe_off;
    }
};

/// A pixel of the Vulkan picture and the color it shows, opaque, when the
/// frame drew what its input changed.
const Probe = struct { x: usize, y: usize, rgb: [3]u8 };

/// Draws the scene of `window` with `vulkan`, which drew its frames before
/// and draws what changed since, and with a software renderer from
/// nothing, saves the pictures as `name`, and returns how far apart they
/// are, and whether the pixel of `probe` shows its color.
fn compare(window: *zui.testing.Window, vulkan: *Renderer, name: []const u8, probe: ?Probe, report: *std.Io.Writer) !Difference {
    const io = testing.io;
    const drawn = &window.core.scene;
    const size = drawn.pixelSize();
    try vulkan.draw(drawn);
    const vulkan_pixels = try vulkan.readPixels(gpa);
    defer gpa.free(vulkan_pixels);
    Renderer.unpremultiply(vulkan_pixels);

    var software: zui.software.Renderer = try .init(gpa, io, .headless, size);
    defer software.deinit();
    try software.draw(drawn);
    const software_pixels = software.pixels();

    var difference: Difference = .{};
    for (0..size[1]) |y| {
        for (0..size[0]) |x| {
            const at = (y * size[0] + x) * 4;
            var largest: u8 = 0;
            for (vulkan_pixels[at..][0..4], software_pixels[at..][0..4]) |a, b| largest = @max(largest, @max(a, b) - @min(a, b));
            if (largest > tolerance) difference.over += 1;
            if (largest > difference.largest) difference = .{ .largest = largest, .x = x, .y = y, .over = difference.over };
        }
    }
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);
    inline for (.{ "vulkan", "software" }, .{ vulkan_pixels, software_pixels }) |kind, pixels| {
        var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try std.mem.print(&path_buffer, "{s}/round-clip-{s}.{s}.png", .{ build_options.images_dir, name, kind });
        try zui.image.writePngFile(gpa, io, cwd, path, size[0], size[1], pixels);
    }
    try report.print("{s}: {d} by {d}, largest difference {d} at {d}, {d}, {d} pixels over {d}\n", .{ name, size[0], size[1], difference.largest, difference.x, difference.y, difference.over, tolerance });
    if (probe) |want| {
        const shown = vulkan_pixels[(want.y * size[0] + want.x) * 4 ..][0..4];
        const wanted: [4]u8 = .{ want.rgb[0], want.rgb[1], want.rgb[2], 255 };
        for (wanted, shown) |a, b| difference.is_probe_off = difference.is_probe_off or @max(a, b) - @min(a, b) > tolerance;
        try report.print("{s}: at {d}, {d} shows {x:0>2}{x:0>2}{x:0>2}{x:0>2}, wants {x:0>2}{x:0>2}{x:0>2}ff\n", .{ name, want.x, want.y, shown[0], shown[1], shown[2], shown[3], want.rgb[0], want.rgb[1], want.rgb[2] });
    }
    return difference;
}

/// Writes `report` beside the pictures as `file`, and fails, printing it,
/// when `failed`.
fn finish(report: []const u8, file: []const u8, failed: bool) !void {
    const cwd = std.Io.Dir.cwd();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/{s}", .{ build_options.images_dir, file });
    try cwd.writeFile(testing.io, .{ .sub_path = path, .data = report });
    if (failed) {
        std.debug.print("{s}", .{report});
        return error.TestUnexpectedResult;
    }
}

test "a rounded clip inside a group that blurs what is behind it cuts by its curve as the software renderer does" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    foot_color = amber;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Room, .{}, .{ .size = .{ .w = 160, .h = 120 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "glass-scale-{d}", .{scale}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-glass-vs-software.txt", failed);
}

test "a group inside a rounded clip is cut by its curve as it composites, as the software renderer cuts it" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Grouped, .{}, .{ .size = .{ .w = 120, .h = 90 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "grouped-scale-{d}", .{scale}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-grouped-vs-software.txt", failed);
}

test "a backdrop filter inside a rounded clip is cut by its curve, as the software renderer cuts it" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Frosted, .{}, .{ .size = .{ .w = 120, .h = 90 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "frosted-scale-{d}", .{scale}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-frosted-vs-software.txt", failed);
}

test "rounded clips and groups nested in each other cut as the software renderer cuts them" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    foot_color = amber;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Room, .{ .nested = true }, .{ .size = .{ .w = 160, .h = 120 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "nested-scale-{d}", .{scale}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-nested-vs-software.txt", failed);
}

test "a rounded clip inside a group keeps its curve through a look, a scroll, a body and a resize, frame by frame" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    foot_color = amber;
    var window: zui.testing.Window = try .init(gpa, testing.io, Room, .{ .nested = true }, .{ .size = .{ .w = 160, .h = 120 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    // A window draws only what changed, as the Vulkan renderer's own does.
    window.core.scene.has_damage = true;
    try window.frame();
    var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
    defer vulkan.deinit();
    var difference = try compare(&window, &vulkan, "frames-first", null, &report.writer);
    failed = failed or difference.isFailure();

    // A look: the pointer over the first row lights it.
    try window.dispatch(.{ .pointer_move = .{ .x = 40, .y = 34 } });
    try window.frame();
    difference = try compare(&window, &vulkan, "frames-look", .{ .x = 40, .y = 34, .rgb = .{ 0x60, 0xa5, 0xfa } }, &report.writer);
    failed = failed or difference.isFailure();

    // A scroll moves the rows under the sheet's top corners: at 56 down
    // the third row, paper, takes the place of the second, amber.
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 40, .y = 40 }, .delta = .{ .y = 12 } } });
    try window.frame();
    difference = try compare(&window, &vulkan, "frames-scroll", .{ .x = 40, .y = 56, .rgb = .{ 0xe5, 0xe7, 0xeb } }, &report.writer);
    failed = failed or difference.isFailure();

    // The body runs again and paints the foot blue, which its group shows
    // at 0.8 over the sheet's ink.
    foot_color = blue;
    window.invalidate();
    try window.frame();
    difference = try compare(&window, &vulkan, "frames-body", .{ .x = 100, .y = 80, .rgb = .{ 0x21, 0x54, 0xc4 } }, &report.writer);
    failed = failed or difference.isFailure();

    try window.resize(.{ .w = 180, .h = 130 }, 1);
    try window.frame();
    try vulkan.resize(window.core.scene.pixelSize());
    difference = try compare(&window, &vulkan, "frames-resize", null, &report.writer);
    failed = failed or difference.isFailure();
    foot_color = amber;
    try finish(report.written(), "round-clip-frames-vs-software.txt", failed);
}
