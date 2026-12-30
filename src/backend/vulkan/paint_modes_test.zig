//! Both renderers against each other, pixel by pixel within two steps of
//! 255: corners that overlap along a side and scale as css-backgrounds-3
//! §corner-overlap says, a corner rounder than half a side, a picture scaled
//! by nearest texels, and a conic gradient that turns with the slices of a
//! border image, each at two scales. `-Dvulkan-images` saves the pictures.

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
/// and saves the report as `name`. A `View` with a `prepare` function
/// gets the window to prepare after its first frame, is drawn again, and
/// puts back with `uploadAgain` the uploads the window emptied.
fn compareWindow(comptime View: type, sheet: []const u8, name: []const u8, size: zui.geometry.Size) !void {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var state: View.State = .{};
        var window: zui.testing.Window = try .init(gpa, testing.io, View, .{ .state = &state }, .{ .size = size, .scale = scale, .background = .rgb(0xffffff), .sheet = sheet });
        defer window.deinit();
        try window.frame();
        if (@hasDecl(View, "prepare")) {
            try View.prepare(&window, &state);
            window.invalidate();
            try window.frame();
            try View.uploadAgain(&window.core.scene);
        }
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
        pub const State = struct {};
        pub const Props = struct { state: *State };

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

/// A picture of 4 by 4 texels in the sizes `sizes` gives, each of the
/// classes `classes` names, once `prepare` has added it to the window.
fn Pictures(comptime sizes: []const [2]f32, comptime classes: []const []const u8) type {
    return struct {
        pub const State = struct { handle: ?zui.image.Handle = null };
        pub const Props = struct { state: *State };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .padding = .all(12), .gap = 12, .wrap = .wrap });
            defer ui.close(root);
            const handle = props.state.handle orelse return;
            inline for (sizes, classes) |size, name| {
                _ = ui.image(.{ .handle = handle }, .{ .width = .{ .fixed = size[0] }, .height = .{ .fixed = size[1] }, .classes = &.{.named(name)} }, .{});
            }
        }

        pub fn prepare(window: *zui.testing.Window, state: *State) !void {
            state.handle = try window.addImage(.{ .width = 4, .height = 4, .pixels = try gpa.dupe(u8, &texels) });
        }

        /// Uploads the picture's texels again under each image record's
        /// source, since the window empties a frame's uploads once it has
        /// drawn it, and the renderers of `compare` start with none.
        pub fn uploadAgain(drawn: *zui.scene.Scene) !void {
            for (drawn.segments.items) |segment| {
                for (segment.records.items) |record| {
                    if (record.kind != .image) continue;
                    try testing.expectEqual([2]u16{ 4, 4 }, [2]u16{ record.a[2], record.a[3] });
                    try drawn.uploads.append(gpa, .{
                        .format = .rgba8,
                        .page = record.page,
                        .rect = .{ .x = record.a[0], .y = record.a[1], .w = 4, .h = 4 },
                        .start = @intCast(drawn.upload_bytes.items.len),
                    });
                    try drawn.upload_bytes.appendSlice(gpa, &texels);
                }
            }
        }

        /// Red, amber, green and blue over a checker of white and slate,
        /// and violet, pink, cyan and lime over the checker turned.
        const texels = texels: {
            const colors = [16]u32{
                0xdc2626, 0xf59e0b, 0x16a34a, 0x2563eb,
                0xffffff, 0x0f172a, 0xffffff, 0x0f172a,
                0x7c3aed, 0xdb2777, 0x06b6d4, 0x84cc16,
                0x0f172a, 0xffffff, 0x0f172a, 0xffffff,
            };
            var bytes: [colors.len * 4]u8 = undefined;
            for (colors, 0..) |color, i| bytes[i * 4 ..][0..4].* = .{ @truncate(color >> 16), @truncate(color >> 8), @truncate(color), 0xff };
            break :texels bytes;
        };
    };
}

const pictures_sheet =
    \\.pixelated { image-rendering: pixelated }
    \\.crisp { image-rendering: crisp-edges }
    \\.rounded { image-rendering: pixelated; border-radius: 12px }
    \\.contained { image-rendering: pixelated; object-fit: contain; background-color: #e2e8f0 }
;

test "a picture that image-rendering scales by nearest texels draws the same pixels as the software renderer" {
    const sizes = [_][2]f32{ .{ 48, 48 }, .{ 64, 32 }, .{ 44, 44 }, .{ 20, 20 }, .{ 48, 48 }, .{ 72, 48 } };
    const classes = [_][]const u8{ "pixelated", "crisp", "pixelated", "crisp", "rounded", "contained" };
    try compareWindow(Pictures(&sizes, &classes), pictures_sheet, "pictures", .{ .w = 420, .h = 140 });
}

/// One picture, a row of texels each of its own color, as wide as a page of
/// the atlas holds, at each of `ratios`, which are pixels to texels. `Strips`
/// lays each out across the window, or down it by a quarter turn.
fn Strips(comptime is_turned: bool) type {
    return struct {
        pub const State = struct { handle: ?zui.image.Handle = null };
        pub const Props = struct { state: *State };

        const count = zui.scene.atlas_page_size - 2;
        /// The picture's own size only across, since a turn puts the middle of
        /// a strip of an even length between two pixels.
        const ratios = [_][2]u32{ .{ 3, 2 }, .{ 1, 2 }, .{ 5, 6 } } ++ if (is_turned) [_][2]u32{} else [_][2]u32{.{ 1, 1 }};
        /// How far a strip is from the window's edge and from the next.
        const margin = 4;
        const long: f32 = count * 3 / 2 + 2 * margin;
        const short: f32 = (ratios.len + 1) * margin;

        /// How many pixels the strip `ratio` covers.
        fn lengthOf(ratio: [2]u32) u32 {
            return count * ratio[0] / ratio[1];
        }

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(root);
            const handle = props.state.handle orelse return;
            inline for (ratios, 1..) |ratio, i| {
                const length: f32 = comptime @floatFromInt(lengthOf(ratio));
                // The turn keeps the middle of a strip where it is.
                const moved = if (is_turned) (length - 1) / 2 else 0;
                const inset: zui.style.Inset = .{
                    .left = .{ .fixed = (if (is_turned) margin * i else margin) - moved },
                    .top = .{ .fixed = (if (is_turned) margin else margin * i) + moved },
                };
                _ = ui.image(.{ .handle = handle }, .{
                    .width = .{ .fixed = length },
                    .height = .{ .fixed = 1 },
                    .position = .absolute,
                    .inset = &inset,
                    .transform = if (is_turned) .rotationZ(std.math.pi / 2.0) else null,
                    .classes = &.{.named("pixelated")},
                }, .{});
            }
        }

        fn texelOf(i: usize) [4]u8 {
            return .{ @truncate(i), @truncate(i >> 8), 0x40, 0xff };
        }

        /// Fails unless each pixel of each strip of `pixels` has the texel
        /// before its center, which is `(2 at + 1) / (2 length)` along.
        fn check(pixels: []const u8, size: [2]u32) !void {
            for (ratios, 1..) |ratio, i| {
                const length = lengthOf(ratio);
                for (0..length) |at| {
                    const along = margin + at;
                    const pixel = if (is_turned) along * size[0] + margin * i else margin * i * size[0] + along;
                    try testing.expectEqual(texelOf(((2 * at + 1) * count - 1) / (2 * length)), pixels[pixel * 4 ..][0..4].*);
                }
            }
        }
    };
}

test "a picture by nearest texels takes the earlier of two that a pixel's center is between, across a whole atlas page and turned" {
    inline for (.{ false, true }) |is_turned| {
        const View = Strips(is_turned);
        var state: View.State = .{};
        var window: zui.testing.Window = try .init(gpa, testing.io, View, .{ .state = &state }, .{
            .size = if (is_turned) .{ .w = View.short, .h = View.long } else .{ .w = View.long, .h = View.short },
            .background = .rgb(0xffffff),
            .sheet = pictures_sheet,
        });
        defer window.deinit();
        try window.frame();
        const texels = try gpa.alloc([4]u8, View.count);
        for (texels, 0..) |*texel, i| texel.* = View.texelOf(i);
        state.handle = try window.addImage(.{ .width = View.count, .height = 1, .pixels = std.mem.sliceAsBytes(texels) });
        window.invalidate();
        try window.frame();

        // The window empties a frame's uploads once it has drawn it.
        const drawn = &window.core.scene;
        const record = found: {
            for (drawn.segments.items) |segment| {
                for (segment.records.items) |record| if (record.kind == .image) break :found record;
            }
            return error.TestUnexpectedResult;
        };
        try drawn.uploads.append(gpa, .{ .format = .rgba8, .page = record.page, .rect = .{ .x = record.a[0], .y = record.a[1], .w = View.count, .h = 1 }, .start = @intCast(drawn.upload_bytes.items.len) });
        for (0..View.count) |i| try drawn.upload_bytes.appendSlice(gpa, &View.texelOf(i));

        const size = drawn.pixelSize();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
        defer vulkan.deinit();
        try vulkan.draw(drawn);
        const pixels = try vulkan.readPixels(gpa);
        defer gpa.free(pixels);
        try View.check(pixels, size);

        var software: zui.software.Renderer = try .init(gpa, testing.io, .headless, size);
        defer software.deinit();
        try software.draw(drawn);
        try View.check(software.pixels(), size);
    }
}

const conic_sheet =
    \\.wheel { width: 170px; height: 90px; border: 16px solid #000000; border-image: conic-gradient(from 30deg, #dc2626, #f59e0b, #16a34a, #2563eb, #7c3aed, #dc2626) 30 fill / 16px }
    \\.stripes { width: 170px; height: 90px; border: 14px solid #000000; border-image: repeating-conic-gradient(#0f172a 0deg, #fde68a 15deg, #0f172a 30deg) 24 fill / 14px }
    \\.offset { width: 120px; height: 90px; border: 12px solid #000000; border-image: conic-gradient(at 25% 75%, #0891b2, #fde68a, #be123c, #0891b2) 20 fill / 12px }
;

test "a conic gradient in a border image turns with each slice, as the software renderer draws it" {
    try compareWindow(Row(&.{ "wheel", "stripes", "offset" }), conic_sheet, "conic", .{ .w = 420, .h = 240 });
}

const blend_sheet =
    \\.multiply, .screen, .difference, .two, .rounded, .bare { width: 112px; height: 64px }
    \\.multiply { background: linear-gradient(to right, #ff0000, #0000ff), #ffff00; background-blend-mode: multiply }
    \\.screen { background-image: linear-gradient(#00ff00, #000000); background-color: #ff0000; background-blend-mode: screen }
    \\.difference { background-image: linear-gradient(to right, #ffffff, #000000); background-color: #3366cc; background-blend-mode: difference }
    \\.two { background-image: linear-gradient(to right, #ffffff, #000000), radial-gradient(circle, #ff0000, #0000ff); background-color: #222222; background-blend-mode: difference, screen }
    \\.rounded { border-radius: 24px; background-image: linear-gradient(to bottom, #000000, #ffffff); background-color: #ff8800; background-blend-mode: overlay }
    \\.bare { background-image: linear-gradient(to right, #ff0000, #00ff00), linear-gradient(to bottom, #ffffff, #0000ff); background-blend-mode: multiply, normal }
;

const mixed_sheet =
    \\.hue, .saturation, .color, .luminosity { width: 180px; height: 64px; background-image: linear-gradient(to right, #ff0000, #ffff00, #00ff80), linear-gradient(to right, #1020ff, #30ffd0, #20c010) }
    \\.hue { background-blend-mode: hue } .saturation { background-blend-mode: saturation }
    \\.color { background-blend-mode: color } .luminosity { background-blend-mode: luminosity }
;

test "layers whose blend mixes the channels draw the same pixels as the software renderer draws them" {
    try compareWindow(Row(&.{ "hue", "saturation", "color", "luminosity" }), mixed_sheet, "mixed", .{ .w = 420, .h = 240 });
}

test "background layers that blend draw the same pixels as the software renderer draws them" {
    try compareWindow(Row(&.{ "multiply", "screen", "difference", "two", "rounded", "bare" }), blend_sheet, "blend", .{ .w = 420, .h = 240 });
}
