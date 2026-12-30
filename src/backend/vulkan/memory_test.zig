//! What the renderer holds on the GPU: an atlas holds only the pages and
//! rows its uploads reached, and an effect group's layers exist only while
//! the window draws a group. A frame the GPU has no room for is held and
//! drawn by a later try. `Renderer.image_failures` injects the lack of room,
//! since filling the GPU's memory would hit the desktop that shares it.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Rect = zui.geometry.Rect;
const scene = zui.scene;
const style = zui.style;
const Ui = zui.Ui;
const build_options = @import("build_options");
const Renderer = @import("Renderer.zig");
const Effects = @import("Effects.zig");
const test_context = @import("test_context.zig");

const everything: Rect = .{ .w = 4096, .h = 4096 };
const black: Color = .rgb(0x000000);
const white: Color = .rgb(0xffffff);

/// A headless renderer and a scene to fill by hand, as in `test.zig`.
const Stage = struct {
    renderer: Renderer,
    drawn: scene.Scene = .empty,

    fn init(size: [2]u32) !Stage {
        var stage: Stage = .{ .renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size) };
        stage.drawn.viewport = .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
        return stage;
    }

    fn deinit(stage: *Stage) void {
        stage.drawn.deinit(gpa);
        stage.renderer.deinit();
    }

    /// Adds a segment of `records` and an item that draws all of it.
    fn add(stage: *Stage, records: []const scene.Record) !void {
        var segment: scene.Segment = .{};
        errdefer segment.records.deinit(gpa);
        try segment.records.appendSlice(gpa, records);
        try stage.drawn.segments.append(gpa, segment);
        errdefer _ = stage.drawn.segments.pop();
        try stage.drawn.placements.append(gpa, .{ .clip = everything });
        errdefer _ = stage.drawn.placements.pop();
        try stage.drawn.items.append(gpa, .{
            .segment = @intCast(stage.drawn.segments.items.len - 1),
            .first = 0,
            .len = @intCast(records.len),
            .placement = @intCast(stage.drawn.placements.items.len - 1),
        });
    }

    fn upload(stage: *Stage, format: scene.AtlasFormat, page: u16, rect: scene.AtlasRect, texels: []const u8) !void {
        try stage.drawn.uploads.append(gpa, .{
            .format = format,
            .page = page,
            .rect = rect,
            .start = @intCast(stage.drawn.upload_bytes.items.len),
        });
        errdefer _ = stage.drawn.uploads.pop();
        try stage.drawn.upload_bytes.appendSlice(gpa, texels);
    }

    /// Draws all of the scene and reads the picture back. The uploads go
    /// only once a draw took them, as the core keeps them after a draw that
    /// failed.
    fn draw(stage: *Stage) ![]u8 {
        stage.drawn.damageAll();
        try stage.renderer.draw(&stage.drawn);
        stage.drawn.uploads.clearRetainingCapacity();
        stage.drawn.upload_bytes.clearRetainingCapacity();
        return stage.renderer.readPixels(gpa);
    }
};

/// Draws `stage`, and fails, naming what it found, unless the renderer
/// then holds the frame after `tries` tries and the picture is still
/// `shown`, the last one drawn.
fn expectHeld(stage: *Stage, shown: []const u8, when: []const u8, tries: u32) !void {
    const pixels = try stage.draw();
    defer gpa.free(pixels);
    try expectTries(&stage.renderer, when, tries);
    if (std.mem.findDiff(u8, shown, pixels)) |at| {
        std.debug.print("{s}: the picture changed at byte {d}, though the frame was held\n", .{ when, at });
        return error.TestUnexpectedResult;
    }
}

/// Fails, naming what it found, unless the renderer holds frames after
/// `tries` tries, where zero is holding none.
fn expectTries(renderer: *const Renderer, when: []const u8, tries: u32) !void {
    if (renderer.held.tries == tries) return;
    std.debug.print("{s}: the renderer holds its frames after {d} tries, where {d} were expected\n", .{ when, renderer.held.tries, tries });
    return error.TestUnexpectedResult;
}

/// Ends the wait for the next try, as time passing would.
fn endWait(renderer: *Renderer) void {
    renderer.held.retry_at = .now(testing.io, .awake);
}

/// Fails, naming the atlas and what it holds, unless the atlas of `format`
/// holds `pages` pages of `rows` rows, and an image only when it holds a
/// page.
fn expectAtlas(renderer: *const Renderer, when: []const u8, format: scene.AtlasFormat, pages: u32, rows: u32) !void {
    const atlas = renderer.atlases[@backingInt(format)];
    if (atlas.pages == pages and atlas.rows == rows and (atlas.image != null) == (pages != 0)) return;
    std.debug.print("{s}: the {t} atlas holds {d} pages of {d} rows, with {s} image, where {d} of {d} were expected\n", .{ when, format, atlas.pages, atlas.rows, if (atlas.image != null) "an" else "no", pages, rows });
    return error.TestUnexpectedResult;
}

/// Fails unless the pixel at `x` and `y` is `expected`.
fn expectPixel(pixels: []const u8, width: u32, x: u32, y: u32, expected: Color) !void {
    const at = pixels[(@as(usize, y) * width + x) * 4 ..][0..4];
    const found: Color = .{ .r = at[0], .g = at[1], .b = at[2], .a = at[3] };
    if (std.meta.eql(found, expected)) return;
    std.debug.print("pixel ({d}, {d}): expected {any}, found {any}\n", .{ x, y, expected, found });
    return error.TestExpectedEqual;
}

/// Sixteen coverages, no two equal, starting from `first`.
fn coverage(first: u8) [16]u8 {
    var texels: [16]u8 = undefined;
    for (&texels, 0..) |*texel, index| texel.* = first +% @as(u8, @intCast(index * 15));
    return texels;
}

/// Fails unless the glyph at `x` and `y` shows `texels` in white over black.
fn expectGlyph(pixels: []const u8, width: u32, x: u32, y: u32, texels: [16]u8) !void {
    for (texels, 0..) |texel, index| {
        try expectPixel(pixels, width, x + @as(u32, @intCast(index % 4)), y + @as(u32, @intCast(index / 4)), .{ .r = texel, .g = texel, .b = texel, .a = 255 });
    }
}

test "an atlas holds nothing before its first upload and grows by what the uploads reach, keeping what it held" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var stage: Stage = try .init(.{ 64, 16 });
    defer stage.deinit();
    stage.drawn.background = black;
    const renderer = &stage.renderer;
    try expectAtlas(renderer, "before the first draw", .a8, 0, 0);
    try expectAtlas(renderer, "before the first draw", .rgba8, 0, 0);

    try stage.add(&.{.quad(.{ .rect = .{ .x = 1, .y = 1, .w = 2, .h = 2 }, .background = white })});
    gpa.free(try stage.draw());
    try expectAtlas(renderer, "after a draw with no upload", .a8, 0, 0);
    try expectAtlas(renderer, "after a draw with no upload", .rgba8, 0, 0);

    // A few glyphs on the first rows of the first page, as a window's
    // first text lays them out.
    const first: scene.AtlasRect = .{ .x = 100, .y = 50, .w = 4, .h = 4 };
    try stage.upload(.a8, 0, first, &coverage(0));
    try stage.add(&.{.glyph(.{ .x = 4, .y = 4, .w = 4, .h = 4 }, first, 0, white)});
    {
        const pixels = try stage.draw();
        defer gpa.free(pixels);
        try expectAtlas(renderer, "after a few glyphs", .a8, 1, 256);
        try expectAtlas(renderer, "after a few glyphs", .rgba8, 0, 0);
        try expectGlyph(pixels, 64, 4, 4, coverage(0));
    }

    // Each step reaches past what the atlas holds, and every glyph drawn
    // before shows what it showed.
    const Growth = struct { name: []const u8, page: u16, rect: scene.AtlasRect, pages: u32, rows: u32 };
    const growths = [_]Growth{
        .{ .name = "a glyph past the first rows", .page = 0, .rect = .{ .x = 8, .y = 300, .w = 4, .h = 4 }, .pages = 1, .rows = 512 },
        .{ .name = "a glyph on the third page", .page = 2, .rect = .{ .x = 2000, .y = 100, .w = 4, .h = 4 }, .pages = 3, .rows = 512 },
        .{ .name = "a glyph at the foot of the fourth page", .page = 3, .rect = .{ .x = 2044, .y = 2044, .w = 4, .h = 4 }, .pages = 4, .rows = 2048 },
    };
    var shown: [growths.len + 1]scene.AtlasRect = undefined;
    var pages: [growths.len + 1]u16 = undefined;
    shown[0] = first;
    pages[0] = 0;
    for (growths, 1..) |growth, index| {
        try stage.upload(.a8, growth.page, growth.rect, &coverage(@intCast(index * 50)));
        try stage.add(&.{.glyph(.{ .x = @floatFromInt(4 + 12 * index), .y = 4, .w = 4, .h = 4 }, growth.rect, growth.page, white)});
        shown[index] = growth.rect;
        pages[index] = growth.page;
        const pixels = try stage.draw();
        defer gpa.free(pixels);
        const grown_ns = try renderer.gpuNanoseconds();
        try expectAtlas(renderer, growth.name, .a8, growth.pages, growth.rows);
        try expectAtlas(renderer, growth.name, .rgba8, 0, 0);
        for (0..index + 1) |at| try expectGlyph(pixels, 64, @intCast(4 + 12 * at), 4, coverage(@intCast(at * 50)));
        // The same scene again, which grows nothing, for the GPU time of a
        // frame that only draws.
        gpa.free(try stage.draw());
        const steady_ns = try renderer.gpuNanoseconds();
        try report.writer.print("{s}: a8 grew to {d} pages of {d} rows; the frame that grew took {?d} ns on the GPU, the same frame again {?d} ns\n", .{ growth.name, growth.pages, growth.rows, grown_ns, steady_ns });
    }

    // A picture reaches the other atlas, which starts as small.
    try stage.upload(.rgba8, 0, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, &.{ 255, 0, 0, 255 });
    gpa.free(try stage.draw());
    try expectAtlas(renderer, "after a picture", .rgba8, 1, 256);
    try expectAtlas(renderer, "after a picture", .a8, 4, 2048);

    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(testing.io, build_options.images_dir);
    try cwd.writeFile(testing.io, .{ .sub_path = build_options.images_dir ++ "/gpu-memory.txt", .data = report.written() });
}

test "a GPU with no room for an atlas holds the frames until a try after the wait draws them all" {
    // The renderer warns of the lack of room that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var stage: Stage = try .init(.{ 32, 16 });
    defer stage.deinit();
    stage.drawn.background = black;
    const renderer = &stage.renderer;
    // No wait ends but by `endWait`.
    renderer.first_retry = .fromSeconds(3600);
    var failures: std.atomic.Value(u32) = .init(0);
    renderer.image_failures = &failures;
    try stage.add(&.{.quad(.{ .rect = .{ .x = 0, .y = 0, .w = 2, .h = 2 }, .background = white })});
    const before = try stage.draw();
    defer gpa.free(before);

    failures.store(1, .monotonic);
    const first: scene.AtlasRect = .{ .x = 100, .y = 50, .w = 4, .h = 4 };
    try stage.upload(.a8, 0, first, &coverage(0));
    try stage.add(&.{.glyph(.{ .x = 4, .y = 4, .w = 4, .h = 4 }, first, 0, white)});
    try expectHeld(&stage, before, "a first glyph", 1);
    try expectAtlas(renderer, "after the draw that had no room", .a8, 0, 0);
    // A frame before the wait is over holds its glyph too, and tries
    // nothing, so the GPU would have had room for it.
    const second: scene.AtlasRect = .{ .x = 120, .y = 50, .w = 4, .h = 4 };
    try stage.upload(.a8, 0, second, &coverage(100));
    try stage.add(&.{.glyph(.{ .x = 10, .y = 4, .w = 4, .h = 4 }, second, 0, white)});
    try expectHeld(&stage, before, "a glyph while the first waits", 1);
    if (renderer.needsRedraw()) {
        std.debug.print("the renderer asked for a try before the wait was over\n", .{});
        return error.TestUnexpectedResult;
    }

    // The loop's try, with the scene as the last frame left it, whose
    // uploads the core forgot, draws both glyphs.
    endWait(renderer);
    if (!renderer.needsRedraw()) {
        std.debug.print("the renderer asked for no try once the wait was over\n", .{});
        return error.TestUnexpectedResult;
    }
    try renderer.redraw(&stage.drawn);
    try expectTries(renderer, "after the try that had room", 0);
    {
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        try expectAtlas(renderer, "after the try that had room", .a8, 1, 256);
        try expectGlyph(pixels, 32, 4, 4, coverage(0));
        try expectGlyph(pixels, 32, 10, 4, coverage(100));
    }

    // An atlas that grows past what it held keeps it through two tries
    // that have no room, the second after a longer wait.
    const shown = try stage.draw();
    defer gpa.free(shown);
    failures.store(2, .monotonic);
    const later: scene.AtlasRect = .{ .x = 8, .y = 300, .w = 4, .h = 4 };
    try stage.upload(.a8, 0, later, &coverage(200));
    try stage.add(&.{.glyph(.{ .x = 16, .y = 4, .w = 4, .h = 4 }, later, 0, white)});
    try expectHeld(&stage, shown, "a glyph past the first rows", 1);
    const first_wait = renderer.held.retry_at;
    endWait(renderer);
    try renderer.redraw(&stage.drawn);
    try expectTries(renderer, "after a try that had no room", 2);
    try expectAtlas(renderer, "after a try that had no room", .a8, 1, 256);
    if (!renderer.held.retry_at.compare(.gt, first_wait)) {
        std.debug.print("the second wait ended no later than the first\n", .{});
        return error.TestUnexpectedResult;
    }
    endWait(renderer);
    try renderer.redraw(&stage.drawn);
    try expectTries(renderer, "after the try that had room", 0);
    const grown = try renderer.readPixels(gpa);
    defer gpa.free(grown);
    try expectAtlas(renderer, "after the growth that had room", .a8, 1, 512);
    try expectGlyph(grown, 32, 4, 4, coverage(0));
    try expectGlyph(grown, 32, 10, 4, coverage(100));
    try expectGlyph(grown, 32, 16, 4, coverage(200));
}

test "frames held upload to one place once, as an animated picture's do" {
    // The renderer warns of the lack of room that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var stage: Stage = try .init(.{ 16, 16 });
    defer stage.deinit();
    stage.drawn.background = black;
    const renderer = &stage.renderer;
    renderer.first_retry = .fromSeconds(3600);
    var failures: std.atomic.Value(u32) = .init(1);
    renderer.image_failures = &failures;
    const place: scene.AtlasRect = .{ .x = 0, .y = 0, .w = 4, .h = 4 };
    try stage.add(&.{.glyph(.{ .x = 4, .y = 4, .w = 4, .h = 4 }, place, 0, white)});
    for (0..10) |index| {
        try stage.upload(.a8, 0, place, &coverage(@intCast(index * 20)));
        gpa.free(try stage.draw());
    }
    try expectTries(renderer, "ten frames of an animated glyph", 1);
    if (renderer.held.uploads.items.len != 1 or renderer.held.upload_bytes.items.len != 16) {
        std.debug.print("ten frames uploading to one place hold {d} uploads of {d} bytes, where 1 of 16 were expected\n", .{ renderer.held.uploads.items.len, renderer.held.upload_bytes.items.len });
        return error.TestUnexpectedResult;
    }
    endWait(renderer);
    try renderer.redraw(&stage.drawn);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    try expectGlyph(pixels, 16, 4, 4, coverage(9 * 20));
}

/// Stripes, and over them an element that may draw an effect group: a
/// backdrop filter over all of the window, alone or under a menu with one
/// of its own, or a small blurred box.
const Pane = struct {
    pub const Props = struct { state: *const State };

    const State = struct {
        look: Look = .backdrop,
        menu_height: f32 = 60,
        /// How many boxes as large as the window lie over it, each with a
        /// filter.
        covers: u8 = 0,
        /// Whether a box is in the pane, over its filter.
        has_mark: bool = true,
        /// The color of a box behind the pane, where it has one.
        swatch: ?u24 = null,
        /// The radius of the corners of 120 boxes over the pane that clip what
        /// is in them, where it has them.
        corners: ?f32 = null,
    };
    const Look = enum { none, backdrop, clipped, menu, small_filter };

    const stripes = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 60, .repeating = true, .stops = &.{
        .{ .color = .rgb(0x1d4ed8), .at = .pixels(0) },  .{ .color = .rgb(0x1d4ed8), .at = .pixels(14) },
        .{ .color = .rgb(0xf59e0b), .at = .pixels(14) }, .{ .color = .rgb(0xf59e0b), .at = .pixels(28) },
    } } } }};
    /// The chat client's shell's filter.
    const shell_filter = [_]style.Filter{ .{ .blur = 23 }, .{ .saturate = 1.25 } };
    const small_filter = [_]style.Filter{.{ .blur = 2 }};
    const dim = [_]style.Filter{.{ .brightness = 0.9 }};
    const whole: style.ClipPath = .{ .shape = .{ .inset = .{ .top = .pixels(0), .right = .pixels(0), .bottom = .pixels(0), .left = .pixels(0) } } };
    const all: style.Inset = .{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 }, .right = .{ .fixed = 0 }, .bottom = .{ .fixed = 0 } };
    const menu: style.Inset = .{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 60 } };
    const foot: style.Inset = .{ .bottom = .{ .fixed = 0 }, .left = .{ .fixed = 0 } };

    pub fn render(_: *Pane, ui: *Ui, props: Props) !void {
        const look = props.state.look;
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes });
        defer ui.close(root);
        if (look == .small_filter) {
            ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 }, .background = .rgb(0x16a34a), .filter = &small_filter }));
            return;
        }
        if (props.state.swatch) |color| ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .background = .rgb(color) }));
        const pane = ui.open(.{
            .position = .absolute,
            .inset = &all,
            .background = .rgba(0xffffff40),
            .backdrop_filter = if (look != .none) &shell_filter else &.{},
            .clip_path = if (look == .clipped) &whole else null,
        });
        if (props.state.has_mark) ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 20 }, .background = .rgb(0x334155) }));
        ui.close(pane);
        if (props.state.corners) |radius| {
            const row = ui.open(.{ .position = .absolute, .inset = &foot, .direction = .row });
            defer ui.close(row);
            for (0..120) |_| {
                const box = ui.open(.{ .width = .{ .fixed = 2 }, .height = .{ .fixed = 6 }, .clip = true, .radius = .all(radius) });
                ui.close(ui.open(.{ .width = .{ .fixed = 12 }, .height = .{ .fixed = 12 }, .background = .rgb(0x16a34a) }));
                ui.close(box);
            }
        }
        for (0..props.state.covers) |_| ui.close(ui.open(.{ .position = .absolute, .inset = &all, .background = .rgba(0x16a34a30), .filter = &dim }));
        if (look != .menu) return;
        ui.close(ui.open(.{ .position = .absolute, .inset = &menu, .width = .{ .fixed = 90 }, .height = .{ .fixed = props.state.menu_height }, .background = .rgba(0xffffff80), .backdrop_filter = &small_filter }));
    }
};

const pane_size: zui.geometry.Size = .{ .w = 320, .h = 200 };

/// A window of `Pane` and a headless renderer of its size.
const PaneStage = struct {
    state: *Pane.State,
    window: zui.testing.Window,
    renderer: Renderer,

    /// Made in place, since the window keeps pointers into itself once it
    /// laid out a frame.
    fn init(stage: *PaneStage, state: *Pane.State) !void {
        stage.state = state;
        stage.window = try .init(gpa, testing.io, Pane, .{ .state = state }, .{ .size = pane_size, .background = .rgb(0xffffff), .has_damage = true });
        errdefer stage.window.deinit();
        try stage.window.frame();
        stage.renderer = try .init(gpa, testing.io, try test_context.get(), .headless, stage.window.core.scene.pixelSize());
    }

    fn deinit(stage: *PaneStage) void {
        stage.renderer.deinit();
        stage.window.deinit();
    }

    /// Lays the window out again with the state as it is and draws it.
    fn draw(stage: *PaneStage) !void {
        stage.window.invalidate();
        try stage.window.frame();
        try stage.renderer.draw(&stage.window.core.scene);
        stage.window.core.scene.damage.clear();
    }

    /// The picture of the scene as it is, drawn whole by a renderer of its
    /// own.
    fn drawnWhole(stage: *PaneStage) ![]u8 {
        var whole: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, stage.window.core.scene.pixelSize());
        defer whole.deinit();
        try whole.draw(&stage.window.core.scene);
        return whole.readPixels(gpa);
    }
};

/// Fails, naming the layer and its size, unless `layer` is `expected`
/// large, where zero is a layer not made.
fn expectLayer(renderer: *const Renderer, when: []const u8, layer: Effects.Layer, expected: [2]u32) !void {
    const size = renderer.effects.sizeOf(layer);
    if (std.mem.eql(u32, &size, &expected)) return;
    std.debug.print("{s}: the {t} layer is {d}x{d}, where {d}x{d} was expected\n", .{ when, layer, size[0], size[1], expected[0], expected[1] });
    return error.TestUnexpectedResult;
}

/// Fails, naming `when` and the first byte apart, unless the renderer of `stage`
/// shows what a new one draws of the scene.
fn expectDrawnWhole(stage: *PaneStage, when: []const u8) !void {
    const pixels = try stage.renderer.readPixels(gpa);
    defer gpa.free(pixels);
    const expected = try stage.drawnWhole();
    defer gpa.free(expected);
    const at = std.mem.findDiff(u8, expected, pixels) orelse return;
    const w: usize = @intFromFloat(pane_size.w);
    std.debug.print("{s}: byte {d} of pixel {d}, {d} is {d}, where {d} was expected\n", .{ when, at % 4, (at / 4) % w, (at / 4) / w, pixels[at], expected[at] });
    return error.TestUnexpectedResult;
}

test "a window that draws no effect group makes no layer for one" {
    var state: Pane.State = .{ .look = .none };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    for (0..3) |_| try stage.draw();
    try stage.renderer.waitIdle();
    for (std.enums.values(Effects.Layer)) |layer| try expectLayer(&stage.renderer, "a window with no group", layer, .{ 0, 0 });
}

test "a backdrop filter over all of the window holds four window-sized images of layers, a menu's over it the menu's rows more, and a clip path of its element two more" {
    for ([_]Pane.Look{ .backdrop, .menu, .clipped }) |look| {
        var state: Pane.State = .{ .look = look };
        var stage: PaneStage = undefined;
        try stage.init(&state);
        defer stage.deinit();
        try stage.draw();
        try stage.renderer.waitIdle();
        const w: u32 = @intFromFloat(pane_size.w);
        const h: u32 = @intFromFloat(pane_size.h);
        // What the filter reads and filters; the filter's other side; what is
        // behind; and the kept picture, with the menu's below it. A clip path
        // needs the pane's records in a texture, and cut in another, under the
        // first two.
        const when = @tagName(look);
        const rows = if (look == .clipped) 2 * h else h;
        try expectLayer(&stage.renderer, when, .first, .{ w, rows });
        try expectLayer(&stage.renderer, when, .second, .{ w, rows });
        try expectLayer(&stage.renderer, when, .third, .{ w, h });
        try expectLayer(&stage.renderer, when, .kept, .{ w, if (look == .menu) h + 60 else h });
    }
}

test "the texture of the backdrops grows for a menu over the window's glass by an eighth of the window at a time, and to no more than twice the window" {
    var state: Pane.State = .{ .look = .backdrop };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    try stage.draw();
    state = .{ .look = .menu, .menu_height = 30 };
    const w: u32 = @intFromFloat(pane_size.w);
    const h: u32 = @intFromFloat(pane_size.h);
    for ([_]f32{ 30, 50, 60, 190, 200 }, [_]u32{ 34, 60, 60, 190, 200 }) |height, rows| {
        state.menu_height = height;
        try stage.draw();
        try stage.renderer.waitIdle();
        try expectLayer(&stage.renderer, "a menu opened", .kept, .{ w, h + rows });
    }
}

test "textures over glass take a third height of the window only when the rest is full, and give back what no draw used for release_after draws" {
    var state: Pane.State = .{};
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    const w: u32 = @intFromFloat(pane_size.w);
    const h: u32 = @intFromFloat(pane_size.h);
    try stage.draw();
    // The filters of the glass, one texture below them, one in their place,
    // and one below those.
    for ([_]u8{ 0, 1, 2, 3 }, [_]u32{ 1, 2, 2, 3 }) |covers, heights| {
        state.covers = covers;
        try stage.draw();
        try stage.renderer.waitIdle();
        try expectLayer(&stage.renderer, "covers come", .first, .{ w, heights * h });
        try expectLayer(&stage.renderer, "covers come", .second, .{ w, heights * h });
    }
    state.covers = 0;
    state.look = .menu;
    // The menu's kept picture grows a layer, so the draws after it count.
    try stage.draw();
    for (1..Effects.release_after) |_| try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    try expectLayer(&stage.renderer, "a draw before release_after without the covers", .first, .{ w, 3 * h });
    try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    // Many draws more find them as large as they need.
    for (0..2) |_| {
        try expectLayer(&stage.renderer, "after release_after draws without the covers", .first, .{ w, h });
        try expectLayer(&stage.renderer, "after release_after draws without the covers", .second, .{ w, h });
        try expectLayer(&stage.renderer, "after release_after draws without the covers", .third, .{ w, h });
        try expectLayer(&stage.renderer, "after release_after draws without the covers", .kept, .{ w, h + 60 });
        const pixels = try stage.renderer.readPixels(gpa);
        defer gpa.free(pixels);
        const expected = try stage.drawnWhole();
        defer gpa.free(expected);
        try testing.expectEqualSlices(u8, expected, pixels);
        for (0..Effects.release_after + 1) |_| try stage.renderer.draw(&stage.window.core.scene);
        try stage.renderer.waitIdle();
    }

    // A layer that nothing uses goes alone.
    state.look = .small_filter;
    try stage.draw();
    for (0..Effects.release_after) |_| try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    try expectLayer(&stage.renderer, "a small filter alone", .third, .{ 0, 0 });
    try expectLayer(&stage.renderer, "a small filter alone", .kept, .{ 0, 0 });
    if (!stage.renderer.effects.holdsLayers()) return error.TestUnexpectedResult;
}

test "a layer stays as large as it is while the GPU has no room for a smaller one beside it" {
    var state: Pane.State = .{ .covers = 3 };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    const w: u32 = @intFromFloat(pane_size.w);
    const h: u32 = @intFromFloat(pane_size.h);
    try stage.draw();
    state.covers = 0;
    try stage.draw();
    try stage.renderer.waitIdle();
    var failures: std.atomic.Value(u32) = .init(1);
    stage.renderer.image_failures = &failures;
    for (0..Effects.release_after) |_| try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    try testing.expectEqual(0, failures.load(.monotonic));
    try expectLayer(&stage.renderer, "with no room for a smaller layer", .first, .{ w, 3 * h });
    // The next as many draws try again.
    for (0..Effects.release_after) |_| try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    try expectLayer(&stage.renderer, "with room again", .first, .{ w, h });
    const pixels = try stage.renderer.readPixels(gpa);
    defer gpa.free(pixels);
    const expected = try stage.drawnWhole();
    defer gpa.free(expected);
    try testing.expectEqualSlices(u8, expected, pixels);
}

test "glass whose picture went with a smaller layer in a draw that presents nothing filters again in the next that does" {
    var state: Pane.State = .{ .look = .menu, .menu_height = 200 };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    stage.renderer.is_as_shown = true;
    const w: u32 = @intFromFloat(pane_size.w);
    const h: u32 = @intFromFloat(pane_size.h);
    try stage.draw();
    state.look = .backdrop;
    try stage.draw();
    try stage.renderer.waitIdle();
    try expectLayer(&stage.renderer, "a menu closed", .kept, .{ w, 2 * h });
    _ = stage.renderer.takePresent();
    for (0..Effects.release_after) |_| try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    try expectLayer(&stage.renderer, "after release_after draws without the menu", .kept, .{ w, h });
    if (stage.renderer.takePresent()) return error.TestUnexpectedPresent;

    // A change in front of the glass draws a few pixels, which show the filter.
    state.has_mark = false;
    try stage.draw();
    try expectDrawnWhole(&stage, "after a change in front of the glass");
}

test "a try of a frame that the GPU had no room for once it was planned filters what changed behind the glass" {
    // The renderer warns of the lack of room that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var state: Pane.State = .{ .swatch = 0xef4444, .corners = 0 };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    const renderer = &stage.renderer;
    renderer.first_retry = .fromSeconds(3600);
    var failures: std.atomic.Value(u32) = .init(0);
    renderer.buffer_failures = &failures;
    // Both frames of the renderer get buffers.
    for (0..3) |_| try stage.draw();

    // The curves of so many round corners need more room in the buffer of planes
    // than it has at first, and the shapes of the plan before them do not.
    failures.store(1, .monotonic);
    state.swatch = 0x22c55e;
    state.corners = 1;
    try stage.draw();
    try expectTries(renderer, "round corners with no room for their curves", 1);
    try testing.expectEqual(0, failures.load(.monotonic));

    endWait(renderer);
    try renderer.redraw(&stage.window.core.scene);
    try expectTries(renderer, "after the try that had room", 0);
    try expectDrawnWhole(&stage, "after the try that had room");
}

/// A column of pictures.
const Gallery = struct {
    pub const Props = struct { pictures: *const []const zui.image.Handle };

    pub fn render(_: *Gallery, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for (props.pictures.*) |handle| _ = ui.image(.{ .handle = handle }, .{}, .{});
    }
};

test "a picture that takes the room of the one before it in the atlas shows in a draw of the damage alone" {
    var pictures: []const zui.image.Handle = &.{};
    var window: zui.testing.Window = try .init(gpa, testing.io, Gallery, .{ .pictures = &pictures }, .{ .size = pane_size, .has_damage = true });
    defer window.deinit();
    const core = &window.core;
    // Each takes a page of its own, so the second four go where the first were.
    const side = 1100;
    var shown: [8]zui.image.Handle = undefined;
    for (&shown, 0..) |*handle, i| {
        const pixels = try gpa.alloc(u8, side * side * 4);
        @memset(std.mem.bytesAsSlice([4]u8, pixels), if (i < 4) .{ 0x80, 0x80, 0x80, 0xff } else .{ 0xff, 0, 0, 0xff });
        handle.* = try window.addImage(.{ .width = side, .height = side, .pixels = pixels });
    }
    var partial: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, core.scene.pixelSize());
    defer partial.deinit();
    var whole: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, core.scene.pixelSize());
    defer whole.deinit();
    for ([_][]const zui.image.Handle{ shown[0..4], shown[4..8], shown[0..4] }, [_]Color{ .rgb(0x808080), .rgb(0xff0000), .rgb(0x808080) }) |next, color| {
        pictures = next;
        window.invalidate();
        try testing.expect(try core.update(&window.text));
        try partial.draw(&core.scene);
        core.scene.damageAll();
        try whole.draw(&core.scene);
        core.scene.damage.clear();
        core.scene.uploads.clearRetainingCapacity();
        core.scene.upload_bytes.clearRetainingCapacity();
        const expected = try whole.readPixels(gpa);
        defer gpa.free(expected);
        try expectPixel(expected, @intFromFloat(pane_size.w), 10, 10, color);
        const found = try partial.readPixels(gpa);
        defer gpa.free(found);
        try testing.expectEqualSlices(u8, expected, found);
    }
}

test "a small filtered box makes layers as small as the box" {
    var state: Pane.State = .{ .look = .small_filter };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    try stage.draw();
    try stage.renderer.waitIdle();
    const first = stage.renderer.effects.sizeOf(.first);
    // The box and the blur's reach around it.
    if (first[0] == 0 or first[0] > 64 or first[1] > 64) {
        std.debug.print("a 40x30 box blurred by 2 pixels: the first layer is {d}x{d}\n", .{ first[0], first[1] });
        return error.TestUnexpectedResult;
    }
    try expectLayer(&stage.renderer, "a small filtered box", .kept, .{ 0, 0 });
}

test "the layers go after release_after draws without a group, and come back for the next" {
    var state: Pane.State = .{ .look = .backdrop };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    try stage.draw();
    state.look = .none;
    try stage.draw();
    for (1..Effects.release_after - 1) |_| try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    if (!stage.renderer.effects.holdsLayers()) {
        std.debug.print("the layers went after {d} draws without a group, before {d}\n", .{ Effects.release_after - 1, Effects.release_after });
        return error.TestUnexpectedResult;
    }
    try stage.renderer.draw(&stage.window.core.scene);
    try stage.renderer.waitIdle();
    for (std.enums.values(Effects.Layer)) |layer| try expectLayer(&stage.renderer, "after release_after draws without a group", layer, .{ 0, 0 });

    state.look = .backdrop;
    try stage.draw();
    const pixels = try stage.renderer.readPixels(gpa);
    defer gpa.free(pixels);
    const expected = try stage.drawnWhole();
    defer gpa.free(expected);
    if (std.mem.findDiff(u8, expected, pixels)) |at| {
        std.debug.print("the backdrop drawn after the layers went differs from a new renderer's at byte {d}\n", .{at});
        return error.TestUnexpectedResult;
    }
}

test "a GPU with no room for a layer keeps the last picture, and a try draws what a new renderer draws" {
    // The renderer warns of the lack of room that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var state: Pane.State = .{ .look = .none };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    const renderer = &stage.renderer;
    renderer.first_retry = .fromSeconds(3600);
    var failures: std.atomic.Value(u32) = .init(0);
    renderer.image_failures = &failures;
    try stage.draw();
    const before = try renderer.readPixels(gpa);
    defer gpa.free(before);

    // The pane's backdrop filter needs four layers, and the GPU has room
    // for none of them, nor for them at the first try.
    failures.store(2, .monotonic);
    state.look = .backdrop;
    try stage.draw();
    try expectTries(renderer, "a backdrop filter with no room for its layers", 1);
    endWait(renderer);
    try renderer.redraw(&stage.window.core.scene);
    try expectTries(renderer, "a try with no room", 2);
    const held = try renderer.readPixels(gpa);
    defer gpa.free(held);
    if (std.mem.findDiff(u8, before, held)) |at| {
        std.debug.print("the picture changed at byte {d}, though the frames were held\n", .{at});
        return error.TestUnexpectedResult;
    }
    for (std.enums.values(Effects.Layer)) |layer| try expectLayer(renderer, "after the tries with no room", layer, .{ 0, 0 });

    endWait(renderer);
    try renderer.redraw(&stage.window.core.scene);
    try expectTries(renderer, "after the try that had room", 0);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    const expected = try stage.drawnWhole();
    defer gpa.free(expected);
    if (std.mem.findDiff(u8, expected, pixels)) |at| {
        std.debug.print("the backdrop drawn after the tries with no room differs from a new renderer's at byte {d}\n", .{at});
        return error.TestUnexpectedResult;
    }
}

/// The loop of a window, which waits for the renderer's wake.
const Loop = struct {
    wake: zui.input.Wake = .init(notify),
    is_woken: std.Io.Event = .unset,

    fn notify(wake: *zui.input.Wake, woken_io: std.Io) void {
        const loop: *Loop = @fieldParentPtr("wake", wake);
        loop.is_woken.set(woken_io);
    }
};

test "the renderer wakes the window's loop once the wait for a try is over" {
    // The renderer warns of the lack of room that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var state: Pane.State = .{ .look = .backdrop };
    var stage: PaneStage = undefined;
    try stage.init(&state);
    defer stage.deinit();
    const renderer = &stage.renderer;
    var loop: Loop = .{};
    renderer.setWake(&loop.wake);
    renderer.first_retry = .fromMilliseconds(20);
    var failures: std.atomic.Value(u32) = .init(1);
    renderer.image_failures = &failures;
    try stage.draw();
    try expectTries(renderer, "a backdrop filter with no room for its layers", 1);
    try loop.is_woken.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } });
    if (!renderer.needsRedraw()) {
        std.debug.print("the renderer woke the loop and asked for no try\n", .{});
        return error.TestUnexpectedResult;
    }
    try renderer.redraw(&stage.window.core.scene);
    try expectTries(renderer, "after the try the wake asked for", 0);
    try expectLayer(renderer, "after the try the wake asked for", .kept, .{ @intFromFloat(pane_size.w), @intFromFloat(pane_size.h) });
}
