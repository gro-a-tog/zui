//! Background layers that a transform turns and rounded corners clip, drawn
//! by this renderer and by `zui.software.Renderer` and compared pixel by
//! pixel: a radial gradient in turned, skewed and 3D-turned boxes, and the
//! layers of rounded boxes with a border, clipped to each `background-clip`
//! box. Each comparison saves three pictures under `.verify/vulkan`.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Mat4 = zui.space.Mat4;
const paint = zui.style.paint;
const build_options = @import("build_options");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

/// The most the two pictures may differ in any channel of any pixel.
const tolerance = 2;

/// The most the two pictures may differ where a turned box with a border
/// smooths its edge. Its color, its two layers and its border each smooth
/// the same edge in the plane, each within `tolerance` of the software
/// renderer, as `space_test.zig` holds a plane's records, and the four
/// differences add up to five steps of 255 at most.
const turned_tolerance = 6;

const paper: Color = .rgb(0x1e293b);

const glint_stops = [_]zui.style.Stop{ .{ .color = .rgba(0xfffffff2) }, .{ .color = .rgba(0xffffff00) } };
const glint = [_]zui.style.Background{.{ .image = .{ .radial = .{ .extent = .closest_side, .stops = &glint_stops } } }};
const spot_stops = [_]zui.style.Stop{ .{ .color = .rgb(0xfbbf24) }, .{ .color = .rgb(0xef4444), .at = .share(0.4) }, .{ .color = .rgb(0x1e3a8a), .at = .share(0.75) } };
const spot = [_]zui.style.Background{.{ .image = .{ .radial = .{ .circle = true, .center = .{ .x = .share(0.3), .y = .share(0.4) }, .stops = &spot_stops } } }};

/// A radial gradient in boxes turned by a flat turn, a skew, and a turn
/// about the vertical axis, and a circle off center in a turned box.
const Turned = struct {
    pub const Props = struct {};

    pub fn render(_: *Turned, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .wrap = .wrap, .gap = 30, .padding = .all(30) });
        defer ui.close(page);
        // CSS's `skewX(25deg)`.
        const skew: Mat4 = .{
            .r0 = .{ .x = 1, .y = @tan(25.0 * std.math.pi / 180.0), .z = 0, .w = 0 },
            .r1 = .{ .x = 0, .y = 1, .z = 0, .w = 0 },
            .r2 = .{ .x = 0, .y = 0, .z = 1, .w = 0 },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        };
        for ([_]Mat4{ .rotationZ(-10.0 * std.math.pi / 180.0), skew, .rotationY(55.0 * std.math.pi / 180.0) }) |turn| {
            ui.close(ui.open(.{ .width = .{ .fixed = 140 }, .height = .{ .fixed = 60 }, .backgrounds = &glint, .transform = turn }));
        }
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 90 }, .backgrounds = &spot, .transform = .rotationZ(30.0 * std.math.pi / 180.0) }));
    }
};

const sheen_stops = [_]zui.style.Stop{ .{ .color = .rgba(0xffffff9e) }, .{ .color = .rgba(0xffffff00), .at = .share(0.5) } };
const body_stops = [_]zui.style.Stop{ .{ .color = .rgba(0xffffffe0) }, .{ .color = .rgba(0xffffff85) } };
const wheel_stops = [_]zui.style.Stop{ .{ .color = .rgb(0xef4444) }, .{ .color = .rgb(0x22c55e) }, .{ .color = .rgb(0x3b82f6) }, .{ .color = .rgb(0xef4444) } };
// Stripes with soft edges. A pixel's center on a sharp edge takes either
// color by a rounding, which the two renderers do not share.
const stripe_stops = [_]zui.style.Stop{
    .{ .color = .rgb(0x0f172a), .at = .pixels(0.4) },
    .{ .color = .rgb(0x0f172a), .at = .pixels(5) },
    .{ .color = .rgb(0xf8fafc), .at = .pixels(5.8) },
    .{ .color = .rgb(0xf8fafc), .at = .pixels(11.4) },
};

fn layered(comptime image: paint.Image, comptime clip: paint.BoxEdge) [2]zui.style.Background {
    return .{ .{ .image = image, .clip = clip }, .{ .image = .{ .linear = .{ .stops = &body_stops } }, .clip = clip } };
}

/// Rounded boxes with a thick border that shows what is under it, whose
/// layers are clipped to each box `background-clip` names: two linear
/// gradients, a conic and a repeating one, and a plain gradient, which
/// spans what the border surrounds and starts again under the border,
/// turned flat and not.
const Clipped = struct {
    pub const Props = struct { turn: f32 };

    pub fn render(_: *Clipped, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .wrap = .wrap, .gap = 16, .padding = .all(20), .background = .rgb(0x1a5fb4) });
        defer ui.close(page);
        const cases = comptime [_][2]zui.style.Background{
            layered(.{ .linear = .{ .stops = &sheen_stops } }, .border_box),
            layered(.{ .linear = .{ .stops = &sheen_stops } }, .padding_box),
            layered(.{ .linear = .{ .stops = &sheen_stops } }, .content_box),
            layered(.{ .conic = .{ .from = 30, .stops = &wheel_stops } }, .border_box),
            layered(.{ .linear = .{ .angle = 45, .stops = &stripe_stops, .repeating = true } }, .border_box),
        };
        const turn: ?Mat4 = if (props.turn != 0) .rotationZ(props.turn) else null;
        inline for (&cases) |*layers| {
            ui.close(ui.open(.{
                .width = .{ .fixed = 96 },
                .height = .{ .fixed = 64 },
                .padding = .all(14),
                .border = .{ .widths = .all(9), .color = .rgba(0x0f172a66) },
                .radius = .all(28),
                .background = .rgba(0xfde68a80),
                .backgrounds = layers,
                .transform = turn,
            }));
        }
        ui.close(ui.open(.{
            .width = .{ .fixed = 96 },
            .height = .{ .fixed = 64 },
            .border = .{ .widths = .{ .top = 6, .right = 14, .bottom = 10, .left = 9 }, .color = .rgba(0x0f172a66) },
            .radius = .all(28),
            .gradient = .{ .angle = 135, .from = .rgb(0xef4444), .to = .rgb(0x3b82f6) },
            .transform = turn,
        }));
    }
};

/// How far this renderer's picture strays from the software renderer's.
const Difference = struct {
    largest: u8 = 0,
    over: usize = 0,
    x: usize = 0,
    y: usize = 0,
};

/// Draws the window's scene with this renderer and with the software
/// renderer, saves the pictures as `name`, adds a line to the report, and
/// returns how far apart the two are.
fn compare(window: *zui.testing.Window, name: []const u8, allowed: u8, report: *std.Io.Writer) !Difference {
    const io = testing.io;
    const drawn = &window.core.scene;
    const size = drawn.pixelSize();

    var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
    defer vulkan.deinit();
    try vulkan.draw(drawn);
    const vulkan_pixels = try vulkan.readPixels(gpa);
    defer gpa.free(vulkan_pixels);
    Renderer.unpremultiply(vulkan_pixels);

    var software: zui.software.Renderer = try .init(gpa, io, .headless, size);
    defer software.deinit();
    try software.draw(drawn);
    const software_pixels = software.pixels();

    const difference_pixels = try gpa.alloc(u8, vulkan_pixels.len);
    defer gpa.free(difference_pixels);
    @memset(std.mem.bytesAsSlice([4]u8, difference_pixels), .{ 0, 0, 0, 255 });
    var difference: Difference = .{};
    for (0..size[1]) |y| {
        for (0..size[0]) |x| {
            const at = (y * size[0] + x) * 4;
            var largest: u8 = 0;
            for (vulkan_pixels[at..][0..4], software_pixels[at..][0..4]) |a, b| largest = @max(largest, @max(a, b) - @min(a, b));
            if (largest > allowed) {
                difference.over += 1;
                difference_pixels[at..][0..3].* = @splat(@intCast(@min(255, 63 + @as(u32, largest) * 4)));
            }
            if (largest > difference.largest) {
                difference.largest = largest;
                difference.x = x;
                difference.y = y;
            }
        }
    }

    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);
    inline for (.{ "vulkan", "software", "difference" }, .{ vulkan_pixels, software_pixels, difference_pixels }) |kind, pixels| {
        var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try std.mem.print(&path_buffer, "{s}/gradient-{s}.{s}.png", .{ build_options.images_dir, name, kind });
        try zui.image.writePngFile(gpa, io, cwd, path, size[0], size[1], pixels);
    }
    try report.print("{s}: {d} by {d}, largest difference {d} at {d}, {d}, {d} pixels over {d}\n", .{
        name, size[0], size[1], difference.largest, difference.x, difference.y, difference.over, allowed,
    });
    return difference;
}

/// Writes the report of the comparisons under `name`.
fn saveReport(name: []const u8, report: []const u8) !void {
    const io = testing.io;
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/{s}.txt", .{ build_options.images_dir, name });
    try cwd.writeFile(io, .{ .sub_path = path, .data = report });
}

test "a radial gradient under a turn, a skew and a turn about an axis, and layers clipped to rounded corners, match the software renderer's pictures" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    var name_buffer: [32]u8 = undefined;
    for ([_]f32{ 1, 1.5 }) |scale| {
        var turned: zui.testing.Window = try .init(gpa, testing.io, Turned, .{}, .{ .size = .{ .w = 400, .h = 240 }, .scale = scale, .background = paper });
        defer turned.deinit();
        try turned.frame();
        const turn_difference = try compare(&turned, try std.mem.print(&name_buffer, "turned-{d}", .{scale}), tolerance, &report.writer);
        failed = failed or turn_difference.over != 0;

        for ([_]f32{ 0, 0.2 }) |turn| {
            var clipped: zui.testing.Window = try .init(gpa, testing.io, Clipped, .{ .turn = turn }, .{ .size = .{ .w = 420, .h = 240 }, .scale = scale, .background = paper });
            defer clipped.deinit();
            try clipped.frame();
            const clip_difference = try compare(&clipped, try std.mem.print(&name_buffer, "clipped-{d}-{d}", .{ turn, scale }), if (turn != 0) turned_tolerance else tolerance, &report.writer);
            failed = failed or clip_difference.over != 0;
        }
    }
    try saveReport("gradient-vs-software", report.written());
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestExpectedEqual;
    }
}

/// How much of its size the box of `Pressed` keeps.
var pressed: f32 = 1;

/// Half of white, which a pixel painted once shows as 128 over black.
const half_white = [_]zui.style.Stop{ .{ .color = .rgba(0xffffff80) }, .{ .color = .rgba(0xffffff80) } };

/// A box of 89 by 37 device pixels, whose border has its round corners cut
/// the tile into four pieces, scaled about its center, which a pixel's center
/// is.
const Pressed = struct {
    pub const Props = struct { scale: f32 };

    const layers = [_]zui.style.Background{.{ .image = .{ .radial = .{ .stops = &half_white } } }};

    pub fn render(_: *Pressed, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(3) });
        defer ui.close(page);
        ui.close(ui.open(.{
            .width = .{ .fixed = 89 / props.scale },
            .height = .{ .fixed = 37 / props.scale },
            .radius = .all(12),
            .border = .{ .widths = .all(1), .color = .transparent },
            .backgrounds = &layers,
            .transform = .scaling(.{ .x = pressed, .y = pressed, .z = 1 }),
        }));
    }
};

/// Checks that each pixel of `pixels`, `width` across, on the lines through
/// the middle of a `Pressed` box at `from` and well inside it was painted
/// once.
fn expectOnce(pixels: []const u8, width: usize, from: usize) !void {
    for (from + 10..from + 80) |x| try expectHalf(pixels[((from + 18) * width + x) * 4], x, from + 18);
    for (from + 8..from + 29) |y| try expectHalf(pixels[(y * width + from + 44) * 4], from + 44, y);
}

fn expectHalf(shown: u8, x: usize, y: usize) !void {
    if (shown >= 126 and shown <= 130) return;
    std.debug.print("at {d} of its size, the pixel at {d}, {d} shows {d} and not 128\n", .{ pressed, x, y, shown });
    return error.TestExpectedEqual;
}

test "the pieces of a gradient that round corners cut take each pixel once at every size of the box" {
    defer pressed = 1;
    for ([_]f32{ 1, 1.1, 1.5 }) |scale| {
        errdefer std.debug.print("at a scale of {d}\n", .{scale});
        pressed = 1;
        var window: zui.testing.Window = try .init(gpa, testing.io, Pressed, .{ .scale = scale }, .{ .size = .{ .w = 100, .h = 50 }, .scale = scale, .background = .rgb(0) });
        defer window.deinit();
        try window.frame();
        const drawn = &window.core.scene;
        drawn.has_damage = true;
        const size = drawn.pixelSize();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
        defer vulkan.deinit();
        for (0..73) |depth| {
            pressed = 1 - @as(f32, @floatFromInt(depth)) / 720;
            window.invalidate();
            try window.frame();
            try vulkan.draw(drawn);
            const pixels = try vulkan.readPixels(gpa);
            defer gpa.free(pixels);
            try expectOnce(pixels, size[0], @intFromFloat(@round(3 * scale)));
        }
    }
}
