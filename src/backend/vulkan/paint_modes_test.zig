//! What lane paint-modes taught both renderers, drawn by this renderer and
//! by `zui.software.Renderer` and compared pixel by pixel: corners that
//! overlap along a side and scale as css-backgrounds-3 §corner-overlap
//! says, and a corner rounder than half a side that keeps its curve past
//! the middle of it, each in one window at two scales.
//!
//! The two are held to the tolerance of `effects_test.zig`, two steps of
//! 255, and each comparison saves both pictures and a line of its report
//! under `-Dvulkan-images`.
//!
//! Modelled on `effects_test.zig`, which draws a window's scene with both
//! renderers and saves the pictures and their difference.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Ui = zui.Ui;
const build_options = @import("build_options");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

const tolerance = 2;

const Difference = struct { largest: u8 = 0, x: usize = 0, y: usize = 0, over: u32 = 0 };

/// Draws `drawn` with both renderers, saves the pictures as `name`, writes
/// a line of `report`, and returns how far apart the two are.
fn compare(drawn: *const zui.scene.Scene, name: []const u8, report: *std.Io.Writer) !Difference {
    const io = testing.io;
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
        const path = try std.mem.print(&path_buffer, "{s}/modes-{s}.{s}.png", .{ build_options.images_dir, name, kind });
        try zui.image.writePngFile(gpa, io, cwd, path, size[0], size[1], pixels);
    }
    try report.print("{s}: {d} by {d}, largest difference {d} at {d}, {d}, {d} pixels over {d}\n", .{ name, size[0], size[1], difference.largest, difference.x, difference.y, difference.over, tolerance });
    return difference;
}

/// Saves `report` as `name` beside the pictures, and fails with it printed
/// when `failed`.
fn finish(report: []const u8, name: []const u8, failed: bool) !void {
    const cwd = std.Io.Dir.cwd();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/{s}.txt", .{ build_options.images_dir, name });
    try cwd.writeFile(testing.io, .{ .sub_path = path, .data = report });
    if (failed) {
        std.debug.print("{s}", .{report});
        return error.TestUnexpectedResult;
    }
}

/// Draws a frame of `View` from `sheet` at scales 1 and 2, compares each,
/// and saves the report as `name`.
fn compareWindow(comptime View: type, sheet: []const u8, name: []const u8, size: zui.geometry.Size) !void {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, View, .{}, .{ .size = size, .scale = scale, .background = .rgb(0xffffff), .sheet = sheet });
        defer window.deinit();
        try window.frame();
        var name_buffer: [48]u8 = undefined;
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "{s}-scale-{d}", .{ name, scale }), &report.writer);
        failed = failed or difference.over != 0;
    }
    var report_name: [48]u8 = undefined;
    try finish(report.written(), try std.mem.print(&report_name, "{s}-vs-software", .{name}), failed);
}

/// A row of boxes, each named by its class, which the sheet styles.
fn Row(comptime names: []const []const u8) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .padding = .all(12), .gap = 12, .wrap = .wrap });
            defer ui.close(root);
            inline for (names) |name| ui.close(ui.open(.{ .classes = &.{.named(name)} }));
        }
    };
}

const corners_sheet =
    \\.overlap { width: 90px; height: 40px; background-color: #0891b2; border-radius: 30px 0 0 20px }
    \\.single { width: 90px; height: 40px; background-color: #be123c; border-top-left-radius: 36px }
    \\.bordered { width: 90px; height: 40px; background-color: #fde68a; border: 6px solid #92400e; border-radius: 40px 10px 0 30px }
    \\.lens { width: 50px; height: 40px; background-color: #7c3aed; border-radius: 40px 0 }
    \\.inset { width: 90px; height: 40px; background-color: #ecfeff; border-radius: 34px 0 0 0; box-shadow: inset 6px 4px 0 #0e7490 }
    \\.layered { width: 90px; height: 40px; border-radius: 0 0 36px 0; background: linear-gradient(90deg, #16a34a, #2563eb) }
    \\.pill { width: 90px; height: 40px; background-color: #ea580c; border-radius: 999px }
    \\.spread { width: 90px; height: 40px; background-color: #f59e0b; border-radius: 0 50px 0 0; box-shadow: 0 0 0 6px #1e3a8a }
    \\.padded { width: 90px; height: 40px; border: 10px solid #fecaca; border-radius: 0 0 0 56px; background-color: #db2777 }
;

test "corners that overlap along a side scale together, and a corner rounder than half a side keeps its curve, as the software renderer draws them" {
    try compareWindow(Row(&.{ "overlap", "single", "bordered", "lens", "inset", "layered", "pill", "spread", "padded" }), corners_sheet, "corners", .{ .w = 520, .h = 140 });
}
