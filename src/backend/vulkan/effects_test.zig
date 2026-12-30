//! Effect groups drawn by this renderer and by `zui.software.Renderer` and
//! compared pixel by pixel, each at two scales, and the same picture drawn
//! again from the textures the layers kept. They are held to two steps of
//! 255, since the software renderer keeps a group's texture in floats and
//! this one in bytes, which strays by up to one step at each filter step.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const style = zui.style;
const Ui = zui.Ui;
const build_options = @import("build_options");
const Planner = @import("Effects.zig");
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
const circle: style.ClipPath = .{ .shape = .{ .circle = .{} } };
const triangle: style.ClipPath = .{ .shape = .{ .polygon = .{ .points = &.{ .{ .x = .share(0.5), .y = .share(0) }, .{ .x = .share(1), .y = .share(1) }, .{ .x = .share(0), .y = .share(1) } } } } };
const inset: style.ClipPath = .{ .shape = .{ .inset = .{ .top = .pixels(6), .right = .pixels(4), .bottom = .pixels(8), .left = .pixels(10), .radii = @splat(.{ .x = .pixels(6), .y = .pixels(6) }) } } };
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
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xffffff), .backgrounds = &stripes, .padding = .all(16), .gap = 16 });
        defer ui.close(root);
        {
            const row = ui.open(.{ .direction = .row, .gap = 16 });
            defer ui.close(row);
            box(ui, .{ .background = ink, .filter = &blur });
            box(ui, .{ .backgrounds = &gradient, .filter = &colors });
            box(ui, .{ .radius = .all(10), .background = .rgba(0xffffff4d), .backdrop_filter = &frost });
            box(ui, .{ .background = amber, .images = &.{ .mask = &.{fade} } });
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
        box(ui, .{ .background = .rgb(0x405020), .blend = .plus_lighter });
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
            const outer = ui.open(Effects.sized(.{ .background = .rgb(0xffffff), .images = &.{ .mask = &.{fade} }, .padding = .all(10) }));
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

const hidden_shadow = [_]style.Filter{.{ .drop_shadow = .{ .offset = .{ .x = -70, .y = 0 }, .blur = 2, .color = red } }};

/// Filters whose elements a rounded clip, a clip around a group inside a
/// group, a clip around a turned plane, and the window's edges cut.
const Cut = struct {
    pub const Props = struct {};

    pub fn render(_: *Cut, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .position = .relative, .padding = .all(16), .direction = .row, .gap = 20 });
        defer ui.close(root);
        {
            // Past every edge of the window, with a group inside it.
            const bleed = ui.open(.{ .position = .absolute, .inset = &.all(-24), .backgrounds = &stripes, .filter = &blur, .padding = .all(10) });
            defer ui.close(bleed);
            ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .background = amber, .clip_path = &inset }));
        }
        {
            const clip = ui.open(frame(.all(14)));
            defer ui.close(clip);
            ui.close(ui.open(.{ .width = .{ .fixed = 90 }, .height = .{ .fixed = 40 }, .background = ink, .filter = &blur }));
        }
        {
            const clip = ui.open(frame(.{}));
            defer ui.close(clip);
            ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .position = .relative, .inset = &.{ .left = .{ .fixed = 70 } }, .background = blue, .filter = &hidden_shadow }));
        }
        {
            const clip = ui.open(frame(.{}));
            defer ui.close(clip);
            const outer = ui.open(.{ .width = .{ .fixed = 90 }, .height = .{ .fixed = 60 }, .background = amber, .filter = &soft_shadow, .padding = .all(8) });
            defer ui.close(outer);
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = red, .filter = &blur, .images = &.{ .mask = &.{fade} } }));
        }
        const clip = ui.open(frame(.{}));
        defer ui.close(clip);
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 40 }, .background = ink, .filter = &blur, .transform = .rotation(.{ .x = 0, .y = 1, .z = 0.2 }, 0.5) }));
    }

    fn frame(radius: zui.geometry.Corners) style.Box {
        return .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 56 }, .clip = true, .radius = radius, .background = .rgb(0xffffff) };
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
        var window: zui.testing.Window = try .init(gpa, testing.io, Effects, .{}, .{ .size = .{ .w = 460, .h = 200 }, .scale = scale, .background = .rgb(0xffffff) });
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

test "filters whose elements a clip or the window's edge cuts match the software renderer's pictures to within two steps" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Cut, .{}, .{ .size = .{ .w = 360, .h = 100 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        // The layers hold a home for all but one of the textures.
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "cut-scale-{d}", .{scale}), 6, &report.writer);
        failed = failed or difference.over != 0;
    }
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

/// A box with a filter that is as wide as the window, from its top.
const Filling = struct {
    pub const Props = struct { filter: []const style.Filter, height: f32, count: u32 = 1 };

    const corner: style.Inset = .{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 }, .right = .{ .fixed = 0 } };

    pub fn render(_: *Filling, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(root);
        for (0..props.count) |_| ui.close(ui.open(.{ .position = .absolute, .inset = &corner, .height = .{ .fixed = props.height }, .background = blue, .filter = props.filter }));
    }
};

test "the layers are as large as what a filter reads, which ends at the window for an element that does" {
    const size: zui.geometry.Size = .{ .w = 120, .h = 80 };
    for ([_]struct { Filling.Props, [2]u32 }{
        .{ .{ .filter = &blur, .height = 80 }, .{ 120, 80 } },
        .{ .{ .filter = &sharp_shadow, .height = 80 }, .{ 120, 80 } },
        // The blur reads 9 pixels past the bottom of the window.
        .{ .{ .filter = &blur, .height = 200 }, .{ 120, 89 } },
        // The second blur reads what the first draws around the box.
        .{ .{ .filter = &(blur ++ frost), .height = 80 }, .{ 138, 98 } },
        // Two textures get a home, and the rest draw over them in turn.
        .{ .{ .filter = &blur, .height = 200, .count = 4 }, .{ 120, 178 } },
    }, 0..) |case, i| {
        errdefer std.log.err("case {d}", .{i});
        var window: zui.testing.Window = try .init(gpa, testing.io, Filling, case[0], .{ .size = size });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        try vulkan.draw(&window.core.scene);
        try vulkan.waitIdle();
        try testing.expectEqual(case[1], vulkan.effects.sizeOf(.first));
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

/// Masks of two layers met by each operator of css-masking-1
/// §the-mask-composite, a mask of luminance and a border image of a
/// gradient, from a sheet. A gradient clipped to a text is left to
/// `scene/text_clip_test.zig`, since the window empties its glyphs'
/// uploads after its frame and these renderers start with none.
const Layered = struct {
    pub const Props = struct {};

    const sheet =
        \\.tile { width: 56px; height: 56px; background-color: #f59e0b; }
        \\.add { mask-image: linear-gradient(transparent 20px, #000000 20px, #000000 36px, transparent 36px), radial-gradient(circle closest-side, #000000 99%, transparent); }
        \\.intersect { mask-image: linear-gradient(transparent 20px, #000000 20px, #000000 36px, transparent 36px), radial-gradient(circle closest-side, #000000 99%, transparent); mask-composite: intersect; }
        \\.subtract { mask-image: linear-gradient(transparent 20px, #000000 20px, #000000 36px, transparent 36px), radial-gradient(circle closest-side, #000000 99%, transparent); mask-composite: subtract; }
        \\.exclude { mask-image: linear-gradient(transparent 20px, #000000 20px, #000000 36px, transparent 36px), radial-gradient(circle closest-side, #000000 99%, transparent); mask-composite: exclude; }
        \\.luminance { mask-image: linear-gradient(90deg, #ffffff, #000000); mask-mode: luminance; }
        \\.bordered { border: 8px solid #000000; border-image: linear-gradient(45deg, #dc2626, #2563eb) 8; }
    ;

    pub fn render(_: *Layered, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes, .padding = .all(16), .gap = 16 });
        defer ui.close(root);
        {
            const row = ui.open(.{ .direction = .row, .gap = 16 });
            defer ui.close(row);
            inline for (.{ "add", "intersect", "subtract", "exclude", "luminance" }) |name| ui.close(ui.open(.{ .classes = &.{ .named("tile"), .named(name) } }));
        }
        ui.close(ui.open(.{ .classes = &.{ .named("tile"), .named("bordered") } }));
    }
};

test "masks of several layers and a border image match the software renderer's pictures to within two steps" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Layered, .{}, .{ .size = .{ .w = 400, .h = 180 }, .scale = scale, .background = .rgb(0xffffff), .sheet = Layered.sheet });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        // A group for each mask.
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "layered-scale-{d}", .{scale}), 5, &report.writer);
        failed = failed or difference.over != 0;
    }
    const cwd = std.Io.Dir.cwd();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/layered-vs-software.txt", .{build_options.images_dir});
    try cwd.writeFile(testing.io, .{ .sub_path = path, .data = report.written() });
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

/// Images made of other images: a `cross-fade()`, tiles whose filter reaches
/// past them, one of them half outside a clip, a mask, a border image and a
/// turned box. The last is a border whose sides show beside transparent ones.
const Composed = struct {
    pub const Props = struct {};

    const sheet =
        \\.tile { width: 56px; height: 56px; }
        \\.faded { background-image: cross-fade(25% linear-gradient(90deg, #dc2626 50%, transparent 50%), linear-gradient(#f59e0b, #111827), #2563eb 30%); }
        \\.spread { background: filter(linear-gradient(90deg, transparent 50%, #111827 50%), drop-shadow(-6px 3px 2px #dc2626)) 0 0 / 28px 28px #ffffff; }
        \\.round { border-radius: 12px; }
        \\.masked { background-color: #f59e0b; mask-image: filter(linear-gradient(#000000 50%, transparent 50%), blur(4px)); }
        \\.bordered { border: 8px solid #000000; border-image: filter(linear-gradient(45deg, #dc2626, #2563eb), hue-rotate(90deg)) 8; }
        \\.turned { transform: rotate(20deg); }
        \\.clip { overflow: hidden; width: 56px; height: 40px; }
        \\.corner { border: solid transparent; border-width: 14px 22px 34px 10px; border-bottom-color: #dc2626; border-left-color: #11182780; }
    ;

    pub fn render(_: *Composed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes, .padding = .all(16), .gap = 16 });
        defer ui.close(root);
        {
            const row = ui.open(.{ .direction = .row, .gap = 16 });
            defer ui.close(row);
            inline for (.{ "faded", "spread", "masked", "bordered" }) |name| ui.close(ui.open(.{ .classes = &.{ .named("tile"), .named(name), .named("round") } }));
        }
        const row = ui.open(.{ .direction = .row, .gap = 16 });
        defer ui.close(row);
        const clip = ui.open(.{ .classes = &.{.named("clip")} });
        ui.close(ui.open(.{ .classes = &.{ .named("tile"), .named("spread") } }));
        ui.close(clip);
        ui.close(ui.open(.{ .classes = &.{ .named("tile"), .named("spread"), .named("turned") } }));
        ui.close(ui.open(.{ .classes = &.{.named("corner")} }));
    }
};

test "images made of other images match the software renderer's pictures to within three steps" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Composed, .{}, .{ .size = .{ .w = 320, .h = 180 }, .scale = scale, .background = .rgb(0xffffff), .sheet = Composed.sheet });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        // The fade and its three images, four tiles in each of three boxes, the
        // mask and its image, and the eight parts of the border image.
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "composed-scale-{d}", .{scale}), 4 + 12 + 2 + 8, &report.writer);
        // A blurred shadow and its mask take six passes, whose steps add up
        // to one more than a filter alone may stray.
        failed = failed or difference.largest > tolerance + 1;
    }
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

const wide = [_]style.Filter{ .{ .blur = 30 }, .{ .saturate = 1.25 } };
const inverted = [_]style.Filter{.{ .invert = 1 }};
const tilt: zui.space.Mat4 = zui.space.Mat4.perspective(120).times(.rotationY(0.6));

/// Backdrop filters beside each other effect of the same element, and each
/// effect on an element that a transform turns, one of them inside another.
const Taken = struct {
    pub const Props = struct {};

    fn box(ui: *Ui, look: style.Box) void {
        ui.close(ui.open(Effects.sized(look)));
    }

    pub fn render(_: *Taken, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xffffff), .backgrounds = &stripes, .padding = .all(16), .gap = 16 });
        defer ui.close(root);
        {
            const row = ui.open(.{ .direction = .row, .gap = 16 });
            defer ui.close(row);
            box(ui, .{ .backdrop_filter = &wide, .radius = .all(10), .opacity = 0.5 });
            box(ui, .{ .backdrop_filter = &frost, .background = .rgba(0xffffff4d), .filter = &inverted });
            box(ui, .{ .backdrop_filter = &frost, .images = &.{ .mask = &.{fade} } });
            box(ui, .{ .backdrop_filter = &frost, .clip_path = &circle });
            box(ui, .{ .backdrop_filter = &inverted, .background = .rgba(0xf59e0b80), .blend = .multiply });
        }
        const row = ui.open(.{ .direction = .row, .gap = 16 });
        defer ui.close(row);
        box(ui, .{ .background = amber, .filter = &sharp_shadow, .transform = tilt });
        box(ui, .{ .background = amber, .images = &.{ .mask = &.{fade} }, .transform = .rotationZ(0.4) });
        box(ui, .{ .backdrop_filter = &frost, .radius = .all(12), .transform = tilt });
        box(ui, .{ .background = amber, .clip_path = &triangle, .transform = .rotationZ(0.4) });
        const turned = ui.open(Effects.sized(.{ .background = ink, .filter = &blur, .transform = .rotationZ(-0.3) }));
        defer ui.close(turned);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = amber, .blend = .difference, .transform = .translation(.{ .x = 30, .y = 10, .z = 0 }) }));
    }
};

test "backdrop filters beside other effects, and the effects of elements that a transform turns, match the software renderer's pictures" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Taken, .{}, .{ .size = .{ .w = 460, .h = 200 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "taken-scale-{d}", .{scale}), 9, &report.writer);
        failed = failed or difference.over != 0;
    }
    const cwd = std.Io.Dir.cwd();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/taken-vs-software.txt", .{build_options.images_dir});
    try cwd.writeFile(testing.io, .{ .sub_path = path, .data = report.written() });
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

/// Glass over stripes, boxes with a shadow as large as the window over it,
/// and a pane of glass over them, or inside the glass, which together ask
/// the layers for more room than they have.
const Panes = struct {
    /// A clip path cuts nothing of the glass and the pane, and has the records
    /// of each drawn into a texture.
    pub const Props = struct { glass: ?f32 = null, boxes: u8 = 0, is_inside: bool = false, is_clipped: bool = true };

    const at: style.Inset = .{ .top = .{ .fixed = 30 }, .left = .{ .fixed = 40 } };
    const across: style.Inset = .{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 }, .right = .{ .fixed = 0 } };
    const whole: style.ClipPath = .{ .shape = .{ .inset = .{ .top = .pixels(0), .right = .pixels(0), .bottom = .pixels(0), .left = .pixels(0) } } };

    pub fn render(_: *Panes, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes });
        defer ui.close(root);
        const clip_path = if (props.is_clipped) &whole else null;
        if (props.glass) |height| {
            const glass = ui.open(.{ .position = .absolute, .inset = &across, .height = .{ .fixed = height }, .background = .rgba(0xffffff40), .backdrop_filter = &frost, .clip_path = clip_path, .padding = .all(20) });
            defer ui.close(glass);
            ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 40 }, .backgrounds = &stripes }));
            if (props.is_inside) pane(ui, clip_path);
        }
        for (0..props.boxes) |_| ui.close(ui.open(.{ .position = .absolute, .inset = &style.Inset.zero, .background = .rgba(0x2563eb80), .filter = &sharp_shadow }));
        if (!props.is_inside) pane(ui, clip_path);
    }

    fn pane(ui: *Ui, clip_path: ?*const style.ClipPath) void {
        ui.close(ui.open(.{ .position = .absolute, .inset = &at, .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .radius = .all(8), .background = .rgba(0xffffff4d), .backdrop_filter = &frost, .clip_path = clip_path }));
    }
};

test "a pane of glass blurs what is behind it as the software renderer does, however full the layers are" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    const size: zui.geometry.Size = .{ .w = 240, .h = 160 };
    const cases = [_]struct { name: []const u8, props: Panes.Props, groups: usize }{
        // The glass's filter and its texture take twice the window.
        .{ .name = "after", .props = .{ .glass = size.h }, .groups = 2 },
        .{ .name = "inside", .props = .{ .glass = size.h, .is_inside = true }, .groups = 2 },
        // The second box finds no home, so its texture takes the glass's
        // place, and the pane's filter then draws over it.
        .{ .name = "over-box", .props = .{ .glass = 96, .boxes = 2 }, .groups = 2 },
        // The boxes and their shadows leave the pane's filter no home.
        .{ .name = "full", .props = .{ .boxes = 2 }, .groups = 1 },
        // Without a clip path only glass around glass has a texture.
        .{ .name = "bare-after", .props = .{ .glass = size.h, .is_clipped = false }, .groups = 0 },
        .{ .name = "bare-inside", .props = .{ .glass = size.h, .is_inside = true, .is_clipped = false }, .groups = 2 },
        .{ .name = "bare-over-box", .props = .{ .glass = 96, .boxes = 2, .is_clipped = false }, .groups = 1 },
        .{ .name = "bare-full", .props = .{ .boxes = 2, .is_clipped = false }, .groups = 1 },
    };
    for (cases) |case| for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Panes, case.props, .{ .size = size, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "panes-{s}-scale-{d}", .{ case.name, scale }), case.groups, &report.writer);
        failed = failed or difference.over != 0;
    };
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

/// A box over a page of glass, each with a backdrop filter, whose border
/// shape makes each of its blurred shadows a group inside its own, and
/// `faded` more groups between the two.
const Shades = struct {
    pub const Props = struct { classes: []const zui.Tape.Class, faded: u8 = 0 };

    const sheet =
        \\.page { width: 100%; height: 100%; backdrop-filter: blur(4px); background-color: #ffffff60 }
        \\.box { position: absolute; top: 14px; left: 20px; width: 90px; height: 110px; background-color: #ffffff90; backdrop-filter: blur(3px); border-shape: polygon(0 10%, 40% 10%, 50% 0, 60% 10%, 100% 10%, 100% 100%, 0 100%) }
        \\.shaded { box-shadow: 0 6px 12px #dc2626, 0 2px 6px #11182780, inset 0 0 6px 2px #2563eb, inset 0 1px 9px 2px #f59e0b }
        \\.faded { width: 200px; height: 140px; filter: brightness(0.95) }
        \\.large { top: 8px; left: 8px; width: 224px; height: 144px }
    ;

    pub fn render(_: *Shades, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes });
        defer ui.close(root);
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        inside(ui, props, props.faded);
    }

    fn inside(ui: *Ui, props: Props, faded: u8) void {
        if (faded == 0) return ui.close(ui.open(.{ .classes = props.classes }));
        const around = ui.open(.{ .classes = &.{.named("faded")} });
        defer ui.close(around);
        inside(ui, props, faded - 1);
    }
};

test "every blurred shadow of a shaped box over glass matches the software renderer's, though the layers have no room for all at once" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    const cases = [_]struct { name: []const u8, size: zui.geometry.Size, classes: []const zui.Tape.Class, groups: usize }{
        // The third shadow takes the home of the first.
        .{ .name = "small", .size = .{ .w = 280, .h = 160 }, .classes = &.{ .named("box"), .named("shaded") }, .groups = 4 },
        // The box takes the room that one shadow needs.
        .{ .name = "large", .size = .{ .w = 240, .h = 160 }, .classes = &.{ .named("box"), .named("shaded"), .named("large") }, .groups = 3 },
    };
    for (cases) |case| for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Shades, .{ .classes = case.classes }, .{ .size = case.size, .scale = scale, .background = .rgb(0xffffff), .sheet = Shades.sheet });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "shades-{s}-scale-{d}", .{ case.name, scale }), case.groups, &report.writer);
        // Four shadows over each other round once more.
        failed = failed or difference.largest > tolerance + 1;
    };
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

test "a blurred shadow past the deepest group that the layers have room for is left out, and not drawn with no blur" {
    const io = testing.io;
    var pictures: [2][]u8 = undefined;
    for (&pictures, [_][]const zui.Tape.Class{ &.{.named("box")}, &.{ .named("box"), .named("shaded") } }, 0..) |*picture, classes, i| {
        errdefer for (pictures[0..i]) |made| gpa.free(made);
        var window: zui.testing.Window = try .init(gpa, io, Shades, .{ .classes = classes, .faded = Planner.max_depth }, .{ .size = .{ .w = 240, .h = 160 }, .background = .rgb(0xffffff), .sheet = Shades.sheet });
        defer window.deinit();
        try window.frame();
        var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, window.core.scene.pixelSize());
        defer vulkan.deinit();
        try vulkan.draw(&window.core.scene);
        picture.* = try vulkan.readPixels(gpa);
    }
    defer for (pictures) |picture| gpa.free(picture);
    try testing.expectEqualSlices(u8, pictures[0], pictures[1]);
}

/// Whether the blob and the swatch of `Moving` have gone to their places.
var is_moved = false;

/// A droplet inside a stage drawn through the filter element `goo`, and a
/// box before the stage and one after it, each of which a sheet's
/// transition of `transform` moves, so that each is a plane: one inside an
/// effect group, which draws into the group's texture, and two outside
/// every group, on either side of where the group's records stand.
const Moving = struct {
    pub const Props = struct {};

    pub fn render(_: *Moving, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .classes = &.{.named("box")}, .states = .init(.{ .open = is_moved }) }));
        {
            const stage = ui.open(.{ .classes = &.{.named("stage")} });
            defer ui.close(stage);
            ui.close(ui.open(.{ .classes = &.{.named("blob")}, .states = .init(.{ .open = is_moved }) }));
        }
        ui.close(ui.open(.{ .classes = &.{.named("box")}, .states = .init(.{ .open = is_moved }) }));
    }
};

test "a plane inside a filter element's group draws into the group's texture as the software renderer draws it, frame by frame as it moves" {
    const io = testing.io;
    is_moved = false;
    var window: zui.testing.Window = try .init(gpa, io, Moving, .{}, .{ .size = .{ .w = 320, .h = 200 }, .background = .rgb(0xffffff), .filters = &goo, .sheet =
        \\.stage { width: 200px; height: 60px; padding: 6px; filter: url(#goo); }
        \\.blob { width: 48px; height: 48px; border-radius: 24px; background-color: #0000ff; transition: transform 1s linear; }
        \\.blob:open { transform: translateX(100px); }
        \\.box { width: 100px; height: 40px; background-color: #ff0000; transition: transform 1s linear; }
        \\.box:open { transform: translateX(100px); }
    });
    defer window.deinit();
    // A window draws only what changed, as the Vulkan renderer's own does.
    window.core.scene.has_damage = true;
    try window.frame();
    const size = window.core.scene.pixelSize();
    var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
    defer vulkan.deinit();
    try vulkan.draw(&window.core.scene);
    is_moved = true;
    window.invalidate();
    try window.frame();
    try vulkan.draw(&window.core.scene);
    // Half way, after a frame every 16 milliseconds.
    var milliseconds: i96 = 16;
    while (milliseconds <= 512) : (milliseconds += 16) {
        try window.runTimers(.{ .nanoseconds = milliseconds * std.time.ns_per_ms });
        try window.runFrameTimers();
        try window.frame();
        try vulkan.draw(&window.core.scene);
    }
    const vulkan_pixels = try vulkan.readPixels(gpa);
    defer gpa.free(vulkan_pixels);
    Renderer.unpremultiply(vulkan_pixels);
    var software: zui.software.Renderer = try .init(gpa, io, .headless, size);
    defer software.deinit();
    try software.draw(&window.core.scene);
    const software_pixels = software.pixels();
    var largest: u8 = 0;
    var over: usize = 0;
    var droplet: usize = 0;
    for (0..size[0] * size[1]) |i| {
        var most: u8 = 0;
        for (vulkan_pixels[i * 4 ..][0..4], software_pixels[i * 4 ..][0..4]) |a, b| most = @max(most, @max(a, b) - @min(a, b));
        largest = @max(largest, most);
        over += @intFromBool(most > tolerance);
        droplet += @intFromBool(vulkan_pixels[i * 4 + 2] > 200 and vulkan_pixels[i * 4] < 50);
    }
    // Half way across, the first box covers 50 to 150 of its row.
    const row = 20 * size[0];
    for ([_]usize{ 10, 140 }, [_]bool{ false, true }) |x, is_red| try testing.expectEqual(is_red, vulkan_pixels[(row + x) * 4] > 200 and vulkan_pixels[(row + x) * 4 + 1] < 50);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);
    inline for (.{ "vulkan", "software" }, .{ vulkan_pixels, software_pixels }) |kind, pixels| {
        try zui.image.writePngFile(gpa, io, cwd, build_options.images_dir ++ "/effects-moving." ++ kind ++ ".png", size[0], size[1], pixels);
    }
    // The droplet shows, about the area of a disc of 48 pixels, where it
    // was gone when a group passed over the planes inside it, and a box
    // before the group shows where it moved, which it did not when a group
    // that opened after it drew its records flat.
    try testing.expect(droplet > 1500);
    // The matrix multiplies alpha by 24 at the edge of the droplet, as in
    // the test of the droplets above.
    try testing.expect(largest <= 26);
    try testing.expect(over * 20 <= size[0] * size[1]);
}

/// A group that takes most of the light from a plane, which holds a box with a
/// look for the pointer and below it a view of a color.
const Held = struct {
    pub const Props = struct { color: *const zui.geometry.Color };

    pub fn render(_: *Held, ui: *Ui, props: Props) !void {
        const group = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .filter = &.{.{ .brightness = 0.2 }} });
        defer ui.close(group);
        const plane = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .transform = .translation(.{ .x = 10, .y = 10, .z = 0 }) });
        defer ui.close(plane);
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = .rgb(0xff0000), .hover = .{ .background = .rgb(0x00ff00) } }));
        _ = ui.mount(Filled, .{ .color = props.color.* }, .{});
    }
};

const Filled = struct {
    pub const Props = struct { color: zui.geometry.Color };

    pub fn render(_: *Filled, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = props.color }));
    }
};

test "a kept group draws again when a look or a view changes in a plane inside it" {
    const io = testing.io;
    var color: zui.geometry.Color = .rgb(0xff0000);
    var window: zui.testing.Window = try .init(gpa, io, Held, .{ .color = &color }, .{ .size = .{ .w = 60, .h = 60 }, .background = .rgb(0xffffff), .has_damage = true });
    defer window.deinit();
    try window.frame();
    const size = window.core.scene.pixelSize();
    var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
    defer vulkan.deinit();
    try vulkan.draw(&window.core.scene);
    window.core.scene.damage.clear();
    try window.dispatch(.{ .pointer_move = .{ .x = 30, .y = 20 } });
    try window.frame();
    try vulkan.draw(&window.core.scene);
    window.core.scene.damage.clear();
    color = .rgb(0x0000ff);
    window.invalidate();
    try window.frame();
    try vulkan.draw(&window.core.scene);
    const pixels = try vulkan.readPixels(gpa);
    defer gpa.free(pixels);
    for ([_]usize{ 20, 40 }, [_][4]u8{ .{ 0, 51, 0, 255 }, .{ 0, 0, 51, 255 } }) |y, expected| try testing.expectEqual(expected, pixels[(y * size[0] + 30) * 4 ..][0..4].*);
}

/// A tile that a transform makes a plane, which fades under the pointer, half
/// under glass with `has_glass`.
const Tile = struct {
    pub const Props = struct { has_glass: bool };

    pub fn render(_: *Tile, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 } });
        defer ui.close(page);
        ui.close(ui.open(.{ .classes = &.{.named("tile")} }));
        if (props.has_glass) ui.close(ui.open(.{ .classes = &.{.named("glass")} }));
    }

    const sheet =
        \\.tile { width: 40px; height: 40px; background-color: #ff0000; transform: translate(10px, 10px); transition: opacity 1s linear }
        \\.tile:hover { opacity: 0 }
        \\.glass { position: absolute; left: 30px; top: 0; width: 30px; height: 60px; backdrop-filter: brightness(0.2) }
    ;
};

/// A view of a tile inside a group.
const Grouped = struct {
    pub const Props = struct {};

    pub fn render(_: *Grouped, ui: *Ui, _: Props) !void {
        const group = ui.open(.{ .filter = &.{.{ .brightness = 0.2 }} });
        defer ui.close(group);
        _ = ui.mount(Tile, .{ .has_glass = false }, .{});
    }
};

test "a plane that its view alone paints again in its place draws again in the group around the view" {
    try expectFaded(Grouped, .{});
}

test "a plane that its view paints again in its place draws again under glass" {
    try expectFaded(Tile, .{ .has_glass = true });
}

/// Fades the tile of a window of `View` and checks that each frame, drawn
/// over the one before, is the frame drawn whole.
fn expectFaded(comptime View: type, props: View.Props) !void {
    const io = testing.io;
    var window: zui.testing.Window = try .init(gpa, io, View, props, .{ .size = .{ .w = 60, .h = 60 }, .background = .rgb(0xffffff), .has_damage = true, .sheet = Tile.sheet });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const context = try test_context.get();
    var kept: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
    defer kept.deinit();
    try kept.draw(drawn);
    drawn.damage.clear();
    try window.dispatch(.{ .pointer_move = .{ .x = 15, .y = 30 } });
    for (0..6) |step| {
        try window.runTimers(.fromNanoseconds(@as(i96, step) * 100 * std.time.ns_per_ms));
        try window.runFrameTimers();
        try window.frame();
        try kept.draw(drawn);
        drawn.damage.clear();
        const pixels = try kept.readPixels(gpa);
        defer gpa.free(pixels);
        var anew: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
        defer anew.deinit();
        try anew.draw(drawn);
        const expected = try anew.readPixels(gpa);
        defer gpa.free(expected);
        try testing.expectEqualSlices(u8, expected, pixels);
    }
}

/// Two groups that a sheet makes, the first around a box that fades and one
/// in a plane, the second around another group.
const Fading = struct {
    pub const Props = struct {};

    pub fn render(_: *Fading, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xffffff), .classes = &.{.named("page")} });
        defer ui.close(page);
        for ([_]zui.Tape.Class{ .named("glass"), .named("gray") }, 0..) |class, i| {
            const group = ui.open(.{ .id = .index(i), .classes = &.{ .named("group"), class } });
            defer ui.close(group);
            for ([_]zui.Tape.Class{ .named("flat"), .named("raised"), .named("bright") }, 0..) |box, b| {
                ui.close(ui.open(.{ .id = .index(b), .classes = &.{ .named("box"), box } }));
            }
        }
    }

    const sheet =
        \\.page { flex-direction: row; gap: 10px; padding: 10px; background-image: linear-gradient(90deg, #ff0000, #0000ff) }
        \\.group { width: 40px; height: 80px; gap: 5px; padding: 5px; border-radius: 9px; overflow: hidden }
        \\.glass { backdrop-filter: blur(3px); clip-path: inset(0px) }
        \\.gray { filter: grayscale(0.5) }
        \\.box { width: 30px; height: 20px; background-color: #202020; transition: background-color 1s linear }
        \\.box:hover { background-color: #ffffff }
        \\.raised { transform: translateZ(1px) }
        \\.bright { filter: brightness(1.4) }
    ;
};

test "a frame that changes what records hold alone keeps the plan of its groups, and draws what one made anew does" {
    const io = testing.io;
    var window: zui.testing.Window = try .init(gpa, io, Fading, .{}, .{ .size = .{ .w = 120, .h = 100 }, .has_damage = true, .sheet = Fading.sheet });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const context = try test_context.get();
    var kept: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
    defer kept.deinit();
    var frames: usize = 0;
    // The middle of each box, in each group.
    for ([_]f32{ 30, 80 }) |x| for ([_]f32{ 25, 50, 75 }) |y| {
        try window.dispatch(.{ .pointer_move = .{ .x = x, .y = y } });
        for (0..5) |step| {
            frames += 1;
            try window.runTimers(.fromNanoseconds(@as(i96, frames) * 100 * std.time.ns_per_ms));
            try window.runFrameTimers();
            try window.frame();
            try kept.draw(drawn);
            // Each of the frames in flight has a plan of its own.
            if (step >= 3) try testing.expect(kept.stats.is_kept);
            const pixels = try kept.readPixels(gpa);
            defer gpa.free(pixels);
            var anew: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
            defer anew.deinit();
            try anew.draw(drawn);
            try testing.expect(!anew.stats.is_kept);
            const expected = try anew.readPixels(gpa);
            defer gpa.free(expected);
            try testing.expectEqualSlices(u8, expected, pixels);
            drawn.damage.clear();
        }
    };
}

/// Glass that fades while the pointer is over it, which has a texture only
/// then.
const Glass = struct {
    pub const Props = struct { blinks: bool = false };

    const sheet =
        \\.page { padding: 10px; background-image: linear-gradient(90deg, #ff0000, #0000ff) }
        \\.glass { width: 60px; height: 60px; padding: 8px; background-color: #ffffff40; backdrop-filter: blur(3px); transition: opacity 0.4s linear }
        \\.glass:hover { opacity: 0.3 }
        \\.blinking { animation: blink 0.8s linear infinite }
        \\.box { width: 30px; height: 20px; background-color: #202020a0 }
        \\@keyframes blink { 0%, 40%, 100% { opacity: 1 } 60%, 80% { opacity: 0.3 } }
    ;

    pub fn render(_: *Glass, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xffffff), .classes = &.{.named("page")} });
        defer ui.close(page);
        const glass = ui.open(.{ .id = .named("glass"), .classes = if (props.blinks) &.{ .named("glass"), .named("blinking") } else &.{.named("glass")} });
        defer ui.close(glass);
        ui.close(ui.open(.{ .classes = &.{.named("box")} }));
    }
};

test "glass that begins to fade gets a texture, and gives it up when it has faded back" {
    const io = testing.io;
    const context = try test_context.get();
    // A hover's transition makes the plan anew at its start and at its end. An
    // animation keeps it through both.
    for ([_]bool{ false, true }) |blinks| {
        var window: zui.testing.Window = try .init(gpa, io, Glass, .{ .blinks = blinks }, .{ .size = .{ .w = 90, .h = 90 }, .has_damage = true, .sheet = Glass.sheet });
        defer window.deinit();
        try window.frame();
        const drawn = &window.core.scene;
        var kept: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
        defer kept.deinit();
        var counts: [2]usize = @splat(0);
        for (0..16) |step| {
            if (!blinks and step % 8 == 0) try window.dispatch(.{ .pointer_move = if (step == 0) .{ .x = 40, .y = 40 } else .{ .x = 85, .y = 85 } });
            try window.runTimers(.fromNanoseconds(@as(i96, step + 1) * 100 * std.time.ns_per_ms));
            try window.runFrameTimers();
            try window.frame();
            try kept.draw(drawn);
            const pixels = try kept.readPixels(gpa);
            defer gpa.free(pixels);
            var anew: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
            defer anew.deinit();
            try anew.draw(drawn);
            const expected = try anew.readPixels(gpa);
            defer gpa.free(expected);
            try testing.expectEqualSlices(u8, expected, pixels);
            counts[anew.effects.kept.items.len] += 1;
            drawn.damage.clear();
        }
        // Both with no texture and with one.
        try testing.expect(counts[0] >= 4 and counts[1] >= 4);
    }
}

test "the stamps of a plan kept through a fade are those of a plan made anew" {
    var window: zui.testing.Window = try .init(gpa, testing.io, Fading, .{}, .{ .size = .{ .w = 120, .h = 100 }, .has_damage = true, .sheet = Fading.sheet });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    var half_planes: std.ArrayList(zui.space.HalfPlane) = .empty;
    defer half_planes.deinit(gpa);
    var kept: Planner.Plan = .{};
    defer kept.deinit(gpa);
    var anew: Planner.Plan = .{};
    defer anew.deinit(gpa);
    try Planner.plan(gpa, &kept, drawn, drawn.pixelSize(), 4096, 0, &half_planes);
    var now: i96 = 0;
    // The box in a plane and the one beside it, in the first group.
    for ([_]f32{ 50, 25 }) |y| {
        try window.dispatch(.{ .pointer_move = .{ .x = 30, .y = y } });
        for (0..6) |step| {
            const arrangement = drawn.arrangement;
            const before = kept.draws.items[0].stamp;
            now += 100 * std.time.ns_per_ms;
            try window.runTimers(.fromNanoseconds(now));
            try window.runFrameTimers();
            try window.frame();
            // A move of the pointer may compose the scene once more.
            if (drawn.arrangement == arrangement) {
                try Planner.stamp(gpa, &kept, drawn, &half_planes);
            } else {
                try testing.expect(step < 2);
                try Planner.plan(gpa, &kept, drawn, drawn.pixelSize(), 4096, 0, &half_planes);
            }
            try Planner.plan(gpa, &anew, drawn, drawn.pixelSize(), 4096, 0, &half_planes);
            try testing.expectEqual(4, kept.draws.items.len);
            for (kept.draws.items, anew.draws.items) |draw, expected| try testing.expectEqual(expected.stamp, draw.stamp);
            if (step >= 2) try testing.expect(before != kept.draws.items[0].stamp);
        }
    }
}

/// Boxes that an opacity fades as one picture, alone and with each other
/// effect, over stripes.
const Faded = struct {
    pub const Props = struct {};

    pub fn render(_: *Faded, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .backgrounds = &stripes, .padding = .all(16), .gap = 16 });
        defer ui.close(root);
        box(ui, .{ .background = amber, .opacity = 0.5 }, 1);
        box(ui, .{ .background = amber, .opacity = 0.7 }, 0.4);
        box(ui, .{ .backdrop_filter = &frost, .background = .rgba(0xffffff4d), .opacity = 0.6 }, 1);
        box(ui, .{ .backdrop_filter = &frost, .background = .rgba(0xffffff4d), .filter = &inverted, .opacity = 0.6 }, 1);
        box(ui, .{ .background = amber, .images = &.{ .mask = &.{fade} }, .opacity = 0.8 }, 1);
        box(ui, .{ .background = amber, .clip_path = &circle, .blend = .multiply, .opacity = 0.8 }, 0.5);
    }

    /// A box with a smaller one of opacity `inner` over it, which holds two
    /// that lie over each other.
    fn box(ui: *Ui, options: style.Box, inner: f32) void {
        const outer = ui.open(Effects.sized(options));
        defer ui.close(outer);
        const held = ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 30 }, .background = blue, .opacity = inner });
        defer ui.close(held);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = red }));
    }
};

test "elements that fade as one picture, alone and beside other effects, match the software renderer's pictures" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 1, 2 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Faded, .{}, .{ .size = .{ .w = 460, .h = 100 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        // One for each box and for two of those inside, and the page, which
        // the blend mode mixes with.
        const difference = try compare(&window.core.scene, try std.mem.print(&name_buffer, "faded-scale-{d}", .{scale}), 9, &report.writer);
        failed = failed or difference.over != 0;
    }
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestUnexpectedResult;
    }
}

/// Boxes inside each other, `count` deep, each of which fades as one picture.
const Deep = struct {
    pub const Props = struct { count: u32, opacity: f32 };

    pub fn render(_: *Deep, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        hold(ui, props, props.count);
    }

    fn hold(ui: *Ui, props: Props, left: u32) void {
        if (left == 0) return;
        const box = ui.open(.{ .id = .index(left), .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .background = blue, .opacity = props.opacity });
        defer ui.close(box);
        hold(ui, props, left - 1);
        // A positioned box draws after the box that fades before it.
        ui.close(ui.open(.{ .position = .relative, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = red }));
    }
};

test "elements too deep for a texture of their own fade in the one around them" {
    var half_planes: std.ArrayList(zui.space.HalfPlane) = .empty;
    defer half_planes.deinit(gpa);
    var plan: Planner.Plan = .{};
    defer plan.deinit(gpa);
    for ([_]f32{ 0.5, 1 }) |opacity| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Deep, .{ .count = Planner.max_depth + 2, .opacity = opacity }, .{ .size = .{ .w = 400, .h = 400 } });
        defer window.deinit();
        try window.frame();
        const drawn = &window.core.scene;
        try Planner.plan(gpa, &plan, drawn, drawn.pixelSize(), 4096, 0, &half_planes);
        try testing.expectEqual(opacity != 1, plan.has_faded_run);
        if (opacity == 1) continue;
        try testing.expectEqual(Planner.max_depth, plan.draws.items.len);
        var least: f32 = 1;
        for (plan.runs.items) |run| least = @min(least, run.opacity);
        try testing.expectApproxEqAbs(opacity * opacity, least, 0.01);
        try testing.expectEqual(1, plan.runs.items[plan.runs.items.len - 1].opacity);
    }
}

/// Boxes that a hover fades as one picture: one in the group of a filter,
/// one with a backdrop filter of its own, and one whose filter holds that.
const Dimming = struct {
    pub const Props = struct {};

    pub fn render(_: *Dimming, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        for ([_]zui.Tape.Class{ .named("gray"), .named("plain"), .named("plain") }, [_]zui.Tape.Class{ .named("flat"), .named("glass"), .named("held") }, 0..) |class, held, i| {
            const group = ui.open(.{ .id = .index(i), .classes = &.{class} });
            defer ui.close(group);
            const box = ui.open(.{ .classes = &.{ .named("box"), held } });
            defer ui.close(box);
            ui.close(ui.open(.{ .classes = &.{.named("mark")} }));
        }
    }

    const sheet =
        \\.page { flex-direction: row; width: 100%; height: 100%; gap: 10px; padding: 10px; background-image: linear-gradient(90deg, #ff0000, #0000ff) }
        \\.gray { filter: grayscale(0.5) }
        \\.box { width: 30px; height: 40px; border-radius: 6px; background-color: #ffffff60; opacity: 0.9; transition: opacity 1s linear }
        \\.box:hover { opacity: 0.2 }
        \\.mark { width: 20px; height: 20px; background-color: #00ff00 }
        \\.glass { backdrop-filter: blur(3px) }
        \\.held { backdrop-filter: blur(3px); filter: brightness(1.2) }
    ;
};

test "a frame that fades an element as one picture keeps the plan of its groups, and draws what one made anew does" {
    const io = testing.io;
    var window: zui.testing.Window = try .init(gpa, io, Dimming, .{}, .{ .size = .{ .w = 130, .h = 60 }, .has_damage = true, .sheet = Dimming.sheet });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const context = try test_context.get();
    var kept: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
    defer kept.deinit();
    var software: zui.software.Renderer = try .init(gpa, io, .headless, drawn.pixelSize());
    defer software.deinit();
    var frames: usize = 0;
    var last: ?[]u8 = null;
    defer if (last) |pixels| gpa.free(pixels);
    for ([_]f32{ 25, 65, 105 }) |x| {
        try window.dispatch(.{ .pointer_move = .{ .x = x, .y = 30 } });
        for (0..6) |step| {
            frames += 1;
            try window.runTimers(.fromNanoseconds(@as(i96, frames) * 100 * std.time.ns_per_ms));
            try window.runFrameTimers();
            try window.frame();
            try kept.draw(drawn);
            if (step >= 3) try testing.expect(kept.stats.is_kept);
            const pixels = try kept.readPixels(gpa);
            if (last) |before| {
                defer gpa.free(before);
                if (step >= 2) try testing.expect(!std.mem.eql(u8, before, pixels));
            }
            last = pixels;
            var anew: Renderer = try .init(gpa, io, context, .headless, drawn.pixelSize());
            defer anew.deinit();
            try anew.draw(drawn);
            const expected = try anew.readPixels(gpa);
            defer gpa.free(expected);
            try testing.expectEqualSlices(u8, expected, pixels);
            // The software renderer keeps its textures through the fade too.
            try software.draw(drawn);
            for (software.pixels(), pixels) |a, b| try testing.expect(@max(a, b) - @min(a, b) <= tolerance);
            drawn.damage.clear();
        }
    }
}
