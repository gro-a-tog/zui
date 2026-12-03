//! Effect groups drawn by this renderer and by `zui.software.Renderer`,
//! and compared pixel by pixel: blurs, color functions, a backdrop blur, a
//! mask, the shapes of a clip path and blend modes, then drop shadows and
//! groups inside groups, then droplets joined by a filter element of a
//! blur and a color matrix, each in one window at two scales, and the same
//! picture drawn again from the textures the layers kept.
//!
//! The software renderer keeps a group's texture in floats, and this one in
//! bytes, between the steps of its filters. The two are held to the
//! tolerance of `space_test.zig`, two steps of 255, as a channel rounded to
//! a byte between steps strays by up to one step in each.
//!
//! Modelled on `space_test.zig`, which draws a window's scene with both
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

const stripes = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .repeating = true, .stops = &.{
    .{ .color = red, .at = .pixels(0) },  .{ .color = red, .at = .pixels(6) },
    .{ .color = blue, .at = .pixels(6) }, .{ .color = blue, .at = .pixels(12) },
} } } }};
const gradient = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = red }, .{ .color = amber }, .{ .color = blue } } } } }};
const fade: style.Background = .{ .image = .{ .linear = .{ .stops = &.{ .{ .color = .rgb(0x000000) }, .{ .color = .rgba(0x00000000) } } } } };
const circle: style.ClipPath = .{ .circle = .{} };
const triangle: style.ClipPath = .{ .polygon = &.{ .{ .x = .share(0.5), .y = .share(0) }, .{ .x = .share(1), .y = .share(1) }, .{ .x = .share(0), .y = .share(1) } } };
const inset: style.ClipPath = .{ .inset = .{ .top = .pixels(6), .right = .pixels(4), .bottom = .pixels(8), .left = .pixels(10), .radius = .all(6) } };
const blur = [_]style.Filter{.{ .blur = 3 }};
const colors = [_]style.Filter{ .{ .grayscale = 0.5 }, .{ .hue_rotate = 90 }, .{ .contrast = 1.5 } };
const frost = [_]style.Filter{.{ .blur = 4 }};
const soft_shadow = [_]style.Filter{.{ .drop_shadow = .{ .offset = .{ .x = 4, .y = 6 }, .blur = 3, .color = .rgba(0x000000a0) } }};
const sharp_shadow = [_]style.Filter{.{ .drop_shadow = .{ .offset = .{ .x = -5, .y = 4 }, .color = blue } }};
const gray = [_]style.Filter{.{ .grayscale = 1 }};
const faint = [_]style.Filter{.{ .opacity = 0.7 }};

/// Every effect, in a grid of boxes over stripes.
const Effects = struct {
    pub const Props = struct {};

    pub fn render(_: *Effects, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes, .padding = .all(16), .gap = 16 });
        defer ui.close(root);
        {
            const row = ui.open(.{ .direction = .row, .gap = 16 });
            defer ui.close(row);
            box(ui, .{ .background = ink, .filter = &blur });
            box(ui, .{ .backgrounds = &gradient, .filter = &colors });
            box(ui, .{ .radius = .all(10), .background = .rgba(0xffffff4d), .backdrop_filter = &frost });
            box(ui, .{ .background = amber, .mask = &fade });
        }
        const row = ui.open(.{ .direction = .row, .gap = 16 });
        defer ui.close(row);
        {
            const clipped = ui.open(sized(.{ .background = amber, .clip_path = &circle }));
            defer ui.close(clipped);
            ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 16 }, .background = ink, .margin = .{ .top = .{ .fixed = 20 } } }));
        }
        box(ui, .{ .background = ink, .clip_path = &triangle });
        box(ui, .{ .background = amber, .clip_path = &inset });
        box(ui, .{ .background = .rgb(0x808080), .blend = .multiply });
        box(ui, .{ .background = .rgb(0x808080), .blend = .screen });
    }

    fn sized(look: style.Box) style.Box {
        var result = look;
        result.width = .{ .fixed = 56 };
        result.height = .{ .fixed = 56 };
        return result;
    }

    fn box(ui: *Ui, look: style.Box) void {
        ui.close(ui.open(sized(look)));
    }
};

/// Drop shadows, and groups inside groups: a filter around a blur, a clip
/// path around a blend mode, a mask around a drop shadow, a filter around
/// a backdrop blur, and three deep.
const Nested = struct {
    pub const Props = struct {};

    pub fn render(_: *Nested, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes, .padding = .all(16), .gap = 16 });
        defer ui.close(root);
        {
            const row = ui.open(.{ .direction = .row, .gap = 20 });
            defer ui.close(row);
            Effects.box(ui, .{ .background = amber, .radius = .all(8), .filter = &soft_shadow });
            Effects.box(ui, .{ .background = ink, .filter = &sharp_shadow });
            {
                const outer = ui.open(Effects.sized(.{ .background = amber, .filter = &gray, .padding = .all(12) }));
                defer ui.close(outer);
                ui.close(ui.open(.{ .width = .{ .fixed = 32 }, .height = .{ .fixed = 32 }, .background = red, .filter = &blur }));
            }
            {
                const outer = ui.open(Effects.sized(.{ .background = amber, .clip_path = &circle, .padding = .all(8) }));
                defer ui.close(outer);
                ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .background = .rgb(0x808080), .blend = .multiply }));
            }
        }
        const row = ui.open(.{ .direction = .row, .gap = 20 });
        defer ui.close(row);
        {
            const outer = ui.open(Effects.sized(.{ .background = .rgb(0xffffff), .mask = &fade, .padding = .all(10) }));
            defer ui.close(outer);
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 30 }, .background = blue, .filter = &soft_shadow }));
        }
        {
            const outer = ui.open(Effects.sized(.{ .backgrounds = &stripes, .filter = &gray, .padding = .all(10) }));
            defer ui.close(outer);
            ui.close(ui.open(.{ .width = .{ .fixed = 36 }, .height = .{ .fixed = 36 }, .radius = .all(8), .background = .rgba(0xffffff4d), .backdrop_filter = &frost }));
        }
        {
            const outer = ui.open(Effects.sized(.{ .background = amber, .filter = &faint, .padding = .all(6) }));
            defer ui.close(outer);
            const middle = ui.open(.{ .width = .{ .fixed = 44 }, .height = .{ .fixed = 44 }, .background = blue, .blend = .screen, .padding = .all(6) });
            defer ui.close(middle);
            ui.close(ui.open(.{ .width = .{ .fixed = 32 }, .height = .{ .fixed = 32 }, .background = ink, .clip_path = &triangle }));
        }
    }
};

const steep: style.paint.ColorMatrix = .{ .{ 1, 0, 0, 0, 0 }, .{ 0, 1, 0, 0, 0 }, .{ 0, 0, 1, 0, 0 }, .{ 0, 0, 0, 24, -10 } };
const goo = [_]style.paint.FilterElement{.{ .id = "goo", .primitives = &.{ .{ .blur = 6.5 }, .{ .color_matrix = &steep } } }};
const neck = [_]style.Filter{.{ .url = "goo" }};

/// Two droplets through a filter element of a blur and a color matrix that
/// steepens alpha, which SVG calls a gooey filter: a pair close enough to
/// join with a neck, and a pair far enough apart to stay two.
const Droplets = struct {
    pub const Props = struct {};

    pub fn render(_: *Droplets, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes, .padding = .all(16), .gap = 24, .direction = .row });
        defer ui.close(root);
        for ([_]f32{ 4, 60 }) |gap| {
            const pair = ui.open(.{ .direction = .row, .gap = gap, .padding = .all(20), .filter = &neck });
            defer ui.close(pair);
            for ([_]Color{ blue, ink }) |color| ui.close(ui.open(.{ .width = .{ .fixed = 48 }, .height = .{ .fixed = 48 }, .radius = .all(24), .background = color }));
        }
    }
};

const Difference = struct { largest: u8 = 0, x: usize = 0, y: usize = 0, over: u32 = 0 };

/// Draws `drawn` with both renderers, saves the pictures as `name`, and
/// returns how far apart they are. Draws it with this renderer a second
/// time, from what its layers kept, and fails unless that is the same
/// picture and the layers keep `groups` textures.
fn compare(drawn: *zui.scene.Scene, name: []const u8, groups: usize, report: *std.Io.Writer) !Difference {
    const io = testing.io;
    const size = drawn.pixelSize();
    var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
    defer vulkan.deinit();
    try vulkan.draw(drawn);
    const vulkan_pixels = try vulkan.readPixels(gpa);
    defer gpa.free(vulkan_pixels);
    Renderer.unpremultiply(vulkan_pixels);
    // Again, all of it, from the kept textures.
    drawn.damageAll();
    try vulkan.draw(drawn);
    const again = try vulkan.readPixels(gpa);
    defer gpa.free(again);
    Renderer.unpremultiply(again);
    try testing.expectEqualSlices(u8, vulkan_pixels, again);
    try testing.expectEqual(groups, vulkan.effects.kept.items.len);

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
        const path = try std.mem.print(&path_buffer, "{s}/effects-{s}.{s}.png", .{ build_options.images_dir, name, kind });
        try zui.image.writePngFile(gpa, io, cwd, path, size[0], size[1], pixels);
    }
    try report.print("{s}: {d} by {d}, largest difference {d} at {d}, {d}, {d} pixels over {d}\n", .{ name, size[0], size[1], difference.largest, difference.x, difference.y, difference.over, tolerance });
    return difference;
}

test "effect groups match the software renderer's pictures to within two steps, and draw again from their kept textures" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Effects, .{}, .{ .size = .{ .w = 400, .h = 200 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "scale-{d}", .{scale}), 9, &report.writer);
        failed = failed or difference.over != 0;
    }
    const cwd = std.Io.Dir.cwd();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/effects-vs-software.txt", .{build_options.images_dir});
    try cwd.writeFile(testing.io, .{ .sub_path = path, .data = report.written() });
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

test "drop shadows and groups inside groups match the software renderer's pictures to within two steps" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Nested, .{}, .{ .size = .{ .w = 400, .h = 200 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        // Each group has a texture of its own, those inside others too.
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "nested-scale-{d}", .{scale}), 13, &report.writer);
        failed = failed or difference.over != 0;
    }
    const cwd = std.Io.Dir.cwd();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/nested-vs-software.txt", .{build_options.images_dir});
    try cwd.writeFile(testing.io, .{ .sub_path = path, .data = report.written() });
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

test "a filter element of a blur and a color matrix joins droplets as the software renderer does, to within the matrix's slope of a step" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Droplets, .{}, .{ .size = .{ .w = 400, .h = 140 }, .scale = scale, .background = .rgb(0xffffff), .filters = &goo });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "droplets-scale-{d}", .{scale}), 2, &report.writer);
        // This renderer rounds the blur to a byte before the matrix,
        // whose slope of 24 makes one step of 255 into 24 along the edge
        // it draws. The rest of the picture keeps two steps.
        const size = window.core.scene.pixelSize();
        failed = failed or difference.largest > 24 + tolerance or difference.over * 20 > size[0] * size[1];
    }
    const cwd = std.Io.Dir.cwd();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/droplets-vs-software.txt", .{build_options.images_dir});
    try cwd.writeFile(testing.io, .{ .sub_path = path, .data = report.written() });
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}
