//! Rounded clips and effect groups nested in each other, drawn by this
//! renderer and by `zui.software.Renderer` and compared pixel by pixel in
//! the first frame and each frame after. They are held to two steps of 255,
//! since a group's texture is bytes here and floats there. The root's
//! padding keeps what a backdrop blur reads inside the window.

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

/// Two sheets rounded by 16 that each clip a child scaled past its edges,
/// which draws through a plane. The second child is inside a group, whose
/// sheet has a clip of its own.
const Scaled = struct {
    pub const Props = struct {};

    pub fn render(_: *Scaled, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 10, .direction = .row, .backgrounds = &stripes });
        defer ui.close(root);
        const sheet = ui.open(.{ .width = .{ .fixed = 60 }, .height = .fill, .clip = true, .radius = .all(16), .background = ink });
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = amber, .transform = .scaling(.{ .x = 1.5, .y = 1.5, .z = 1 }) }));
        ui.close(sheet);
        const group = ui.open(.{ .width = .{ .fixed = 60 }, .height = .fill, .padding = .all(5), .background = red, .filter = &faint });
        defer ui.close(group);
        const inner = ui.open(.{ .width = .fill, .height = .fill, .clip = true, .radius = .{ .top_left = 20, .bottom_right = 12 }, .background = ink });
        defer ui.close(inner);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = paper, .transform = .scaling(.{ .x = 1.5, .y = 1.5, .z = 1 }) }));
    }
};

/// How many rows of disks the body of `Dotted` declares, as `foot_color` is
/// for `Room`.
var dotted_rows: usize = 1;

/// Rows of 16 disks that each clip a child scaled past its edges, which
/// draws through a plane.
const Dotted = struct {
    pub const Props = struct {};

    pub fn render(_: *Dotted, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = paper });
        defer ui.close(root);
        for (0..dotted_rows) |_| {
            const row = ui.open(.{ .direction = .row });
            defer ui.close(row);
            for (0..16) |_| {
                const disk = ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .clip = true, .radius = .all(5) });
                defer ui.close(disk);
                ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = blue, .transform = .scaling(.{ .x = 1.5, .y = 1.5, .z = 1 }) }));
            }
        }
    }
};

/// Two turned cards that each clip a child by round corners, with borders
/// of gaps and of two lines. The second child has a plane of its own.
const Turned = struct {
    pub const Props = struct {};

    pub fn render(_: *Turned, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(16), .gap = 20, .direction = .row, .backgrounds = &stripes });
        defer ui.close(root);
        for ([_]style.BorderStyle{ .dashed, .double }, [_]f32{ 0, 4 }) |look, lift| {
            const card = ui.open(.{
                .width = .{ .fixed = 50 },
                .height = .fill,
                .clip = true,
                .radius = .{ .top_left = 18, .top_right = 10, .bottom_right = 24 },
                .border = .{ .widths = .all(4), .color = ink, .styles = .all(look) },
                .transform = .rotationZ(0.37),
            });
            defer ui.close(card);
            var child: style.Box = .{ .width = .fill, .height = .fill, .background = amber };
            if (lift != 0) child.transform = .translation(.{ .x = lift, .y = 0, .z = 0 });
            ui.close(ui.open(child));
        }
    }
};

/// Boxes whose corners a contour gives: one with shadows, a border, an
/// outline and a clip, one with a border of gaps inside a group, an
/// ellipse with a double border, and one between two border shapes, the
/// inner of which clips.
const Contoured = struct {
    pub const Props = struct {};

    const shaped: style.Images = .{ .contour = .{ .shapes = .{ style.paint.Contour.squircle, style.paint.Contour.scoop, style.paint.Contour.notch, style.paint.Contour.bevel } } };
    const half: style.paint.Contour.Radius = .{ .x = .share(0.5), .y = .share(0.5) };
    const round: style.Images = .{ .contour = .{ .radii = @splat(.{ .radius = half }) } };
    const held: style.paint.BorderShape = .{
        .outer = .{ .shape = .{ .circle = .{} }, .box = .border_box },
        .inner = .{ .shape = .{ .inset = .{ .top = .pixels(14), .right = .pixels(10), .bottom = .pixels(12), .left = .pixels(11), .radii = .{ .{ .x = .pixels(8), .y = .pixels(8) }, .{}, .{ .x = .pixels(14), .y = .pixels(14) }, .{} } } }, .box = .padding_box },
    };
    const between: style.Images = .{ .contour = .{ .border_shape = &held } };

    pub fn render(_: *Contoured, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(12), .gap = 12, .direction = .row, .backgrounds = &stripes });
        defer ui.close(root);
        const box = ui.open(.{
            .width = .{ .fixed = 50 },
            .height = .{ .fixed = 60 },
            .clip = true,
            .radius = .all(14),
            .images = &shaped,
            .background = paper,
            .border = .{ .widths = .{ .top = 2, .right = 5, .bottom = 3, .left = 4 }, .colors = .{ .top = red, .right = blue, .bottom = ink, .left = amber } },
            .shadow = .{ .offset = .{ .x = 1, .y = 2 }, .blur = 6, .color = ink },
            .more_shadows = &.{ .list = &.{.{ .inset = true, .spread = 3, .blur = 4, .color = blue }} },
            .outline = &.{ .width = 1, .style = .solid, .color = red, .offset = 2 },
        });
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgba(0xf59e0b80) }));
        ui.close(box);
        const group = ui.open(.{ .filter = &faint, .padding = .all(4), .background = amber });
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .radius = .all(12), .images = &shaped, .background = blue, .border = .{ .widths = .all(4), .color = ink, .styles = .all(.dashed) } }));
        ui.close(group);
        ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 30 }, .images = &round, .background = paper, .border = .{ .widths = .all(6), .color = red, .styles = .all(.double) } }));
        const shape = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .clip = true, .images = &between, .background = paper, .border = .{ .widths = .all(2), .color = blue } });
        defer ui.close(shape);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = amber }));
    }
};

/// Boxes whose edges a border shape gives: a tab whose bottom is open and
/// whose feet curve out, with a shadow, a polygon with an inset shadow, a
/// dashed outline and a clip, the area between two paths inside a group, and
/// a rounded box with a dotted outline.
const Shaped = struct {
    pub const Props = struct {};

    const sheet =
        \\.tab { width: 60px; height: 40px; border: 1.5px solid #dc2626; background: #e5e7eb; box-shadow: 1px 3px 5px 1px #111827; border-shape: shape(from 0 100%, arc by 8px -8px of 8px ccw, vline to 8px, arc by 8px -8px of 8px cw, hline to calc(100% - 16px), arc by 8px 8px of 8px cw, vline to calc(100% - 8px), arc by 8px 8px of 8px ccw) }
        \\.sign { width: 50px; height: 60px; border: 4px solid #2563eb; background: #f59e0b; overflow: clip; box-shadow: inset 2px 3px 4px 2px #111827; outline: 3px dashed #dc2626; outline-offset: 3px; border-shape: polygon(0 20%, 50% 0, 100% 20%, 100% 100%, 50% 80%, 0 100%) }
        \\.child { width: 60px; height: 14px; margin: 14px 0 0 -8px; background: #60a5facc }
        \\.group { opacity: 0.8 }
        \\.ring { width: 50px; height: 50px; border: 1px solid #111827; background: #60a5fa; border-shape: path(evenodd, "M25 0 C40 0 50 12 50 25 S40 50 25 50 S0 40 0 25 S10 0 25 0 z M8 20 h6 v8 h-6 z") path("M25 12 Q38 16 36 26 T25 40 Q12 36 14 26 T25 12 z") }
        \\.round { width: 40px; height: 40px; border-radius: 14px; background: #e5e7eb; outline: 5px dotted #2563eb; outline-offset: 1px }
        \\.nub { width: 70px; height: 60px; border: 1px solid #111827; background: #ffffff; box-shadow: 0 3px 6px #111827; border-shape: shape(from 8px 12px, hline to calc(50% - 10px), line to 50% 0, line to calc(50% + 10px) 12px, hline to calc(100% - 8px), arc by 8px 8px of 8px cw, vline to calc(100% - 8px), arc by -8px 8px of 8px cw, hline to 8px, arc by -8px -8px of 8px cw, vline to 20px, arc by 8px -8px of 8px cw, close) }
    ;

    /// Gives each of the boxes a plane of its own.
    const turned = sheet ++
        \\
        \\.tab { transform: rotate(8deg) }
        \\.sign { transform: rotate(-90deg) scale(0.9) }
        \\.group { transform: scale(1.2, 0.8) }
        \\.round { transform: translate(2px, 3px) }
        \\.nub { transform: perspective(200px) rotateY(25deg) }
    ;

    pub fn render(_: *Shaped, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(14), .gap = 16, .direction = .row, .backgrounds = &stripes });
        defer ui.close(root);
        ui.close(ui.open(.{ .classes = &.{.fromName("tab")} }));
        const sign = ui.open(.{ .classes = &.{.fromName("sign")} });
        ui.close(ui.open(.{ .classes = &.{.fromName("child")} }));
        ui.close(sign);
        const group = ui.open(.{ .classes = &.{.fromName("group")} });
        ui.close(ui.open(.{ .classes = &.{.fromName("ring")} }));
        ui.close(group);
        ui.close(ui.open(.{ .classes = &.{.fromName("round")} }));
        ui.close(ui.open(.{ .classes = &.{.fromName("nub")} }));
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

test "a rounded clip cuts what a transform draws through a plane, as the software renderer cuts it" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Scaled, .{}, .{ .size = .{ .w = 150, .h = 80 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "scaled-scale-{d}", .{scale}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-scaled-vs-software.txt", failed);
}

test "a frame that needs a larger buffer for its planes, and a larger one again for its curves, cuts by them" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    var window: zui.testing.Window = try .init(gpa, testing.io, Dotted, .{}, .{ .size = .{ .w = 160, .h = 120 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    window.core.scene.has_damage = true;
    try window.frame();
    // The driver's own handles, since it may give the second buffer the one
    // of the buffer before the first.
    var context: Renderer.Context = try .initOptions(gpa, testing.io, .{ .validate = false });
    defer context.deinit();
    var vulkan: Renderer = try .init(gpa, testing.io, &context, .headless, window.core.scene.pixelSize());
    defer vulkan.deinit();
    // Each of the renderer's frames keeps a buffer of its own.
    defer dotted_rows = 1;
    for ([_]usize{ 1, 1, 10, 10 }, 0..) |rows, i| {
        dotted_rows = rows;
        window.invalidate();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "outgrown-{d}", .{i}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-outgrown-vs-software.txt", failed);
}

test "a turned box cuts by its round corners and draws its border as the software renderer does" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Turned, .{}, .{ .size = .{ .w = 150, .h = 90 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "turned-scale-{d}", .{scale}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-turned-vs-software.txt", failed);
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

test "the traced edges of a contour cut a border, shadows, an outline and a clip as the software renderer cuts them" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Contoured, .{}, .{ .size = .{ .w = 272, .h = 90 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "contour-scale-{d}", .{scale}), null, &report.writer);
        failed = failed or difference.isFailure();
    }
    try finish(report.written(), "round-clip-contour-vs-software.txt", failed);
}

test "border shapes and dashed outlines are drawn as the software renderer draws them" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_][]const u8{ Shaped.sheet, Shaped.turned }, [_][]const u8{ "shaped", "shaped-turned" }) |sheet, name| for ([_]f32{ 1, 1.5, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Shaped, .{}, .{ .size = .{ .w = 370, .h = 90 }, .scale = scale, .background = .rgb(0xffffff), .sheet = sheet });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, &vulkan, try std.mem.print(&name_buffer, "{s}-scale-{d}", .{ name, scale }), null, &report.writer);
        // A shadow, a background and a border meet at the edge of a shape,
        // and the GPU rounds the color and the alpha of each in 8 bits
        // before it blends them.
        failed = failed or difference.largest > tolerance + 1;
    };
    try finish(report.written(), "round-clip-shaped-vs-software.txt", failed);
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
