//! A window behind glass drawn frame by frame from its damage and compared
//! byte for byte with the scene drawn whole. A change inside the glass runs
//! no filter, a change behind it filters only around the change, and a new
//! clip path of a group draws the whole group again.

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

/// The shell's filter.
const shell_filter = [_]style.Filter{ .{ .blur = 23 }, .{ .saturate = 1.25 } };
/// A filter of the glass's own instead, for a scene with groups and no
/// backdrop filter.
const own_filter = [_]style.Filter{.{ .blur = 2 }};

const stripes = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 60, .repeating = true, .stops = &.{
    .{ .color = .rgb(0x1d4ed8), .at = .pixels(0) },  .{ .color = .rgb(0x1d4ed8), .at = .pixels(14) },
    .{ .color = .rgb(0xf59e0b), .at = .pixels(14) }, .{ .color = .rgb(0xf59e0b), .at = .pixels(28) },
} } } }};
const swatches = [_]Color{ .rgb(0xdc2626), .rgb(0x16a34a), .rgb(0x111827) };

const row_width = 180;
const row_height = 20;
const rows = 6;

const State = struct {
    /// The row under the pointer.
    hovered: usize = 0,
    /// The swatch's color, as an index into `swatches`.
    swatch: usize = 0,
    /// Where the glass stands in the window.
    inset: style.Inset = .{ .top = .{ .fixed = 24 }, .left = .{ .fixed = 30 }, .right = .{ .fixed = 50 }, .bottom = .{ .fixed = 16 } },
    look: Look = .backdrop,
    /// The glass's clip path, which a step writes over while its records
    /// stay the same.
    clip: ?style.ClipPath = null,

    const Look = enum {
        backdrop,
        /// A backdrop under a `Lid`.
        lidded,
        /// A backdrop inside a group that fades everything.
        faded,
        filter,
        /// No filter at all, so that the clip path alone makes the glass a
        /// group, whose own records change only their own pixels.
        clip,
    };
};

/// Stripes, a swatch in flow, and the glass over both, out of flow, with
/// its rows. Everything is one view's, so the swatch's records and the
/// rows' share a segment.
const Glass = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Glass, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes, .padding = .all(40), .opacity = if (state.look == .faded) 0.8 else 1 });
        defer ui.close(root);
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 70 }, .radius = .all(16), .background = swatches[state.swatch] }));
        const glass = ui.open(.{
            .position = .absolute,
            .inset = &state.inset,
            .padding = .all(12),
            .gap = 4,
            .radius = .all(14),
            .background = .rgba(0xffffff40),
            .backdrop_filter = switch (state.look) {
                .backdrop, .lidded, .faded => &shell_filter,
                .filter, .clip => &.{},
            },
            .filter = if (state.look == .filter) &own_filter else &.{},
            .clip_path = if (state.clip != null) &state.clip.? else null,
        });
        defer if (state.look == .lidded) {
            for (0..Lid.count) |lid| _ = ui.mount(Lid, .{}, .{ .id = .index(lid), .position = .absolute, .inset = &Lid.inset, .height = .{ .fixed = Lid.height } });
        };
        defer ui.close(glass);
        for (0..rows) |row| {
            const line = ui.open(.{
                .direction = .row,
                .gap = 8,
                .padding = .all(4),
                .width = .{ .fixed = row_width },
                .height = .{ .fixed = row_height },
                .radius = .all(6),
                .background = if (row == state.hovered) .rgba(0xffffffa0) else .rgba(0xffffff1a),
            });
            defer ui.close(line);
            ui.close(ui.open(.{ .width = .{ .fixed = 12 }, .height = .{ .fixed = 12 }, .radius = .all(6), .background = .rgb(0x334155) }));
            ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 6 }, .radius = .all(3), .background = .rgba(0x0f172ab0) }));
        }
    }
};

/// A strip across the top of the window with a filter of its own, in a view
/// that no step runs again. The glass's filter and the textures of the strips
/// before it leave the last one of `count` no room of its own. It is narrower
/// than the glass, so it lies where the glass's filter draws.
const Lid = struct {
    pub const Props = struct {};

    const count = 5;
    const height = 100;
    const inset: style.Inset = .{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 40 }, .right = .{ .fixed = 60 } };

    pub fn render(_: *Lid, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgba(0x16a34a80), .filter = &own_filter }));
    }
};

/// What a step of the walk changes, and so what its frame must draw.
const Change = enum {
    /// Only rows inside the glass: the frame draws those rows and runs no
    /// filter.
    inside,
    /// What is behind the glass: the frame filters around the change.
    behind,
    /// The glass itself: the frame filters what is behind all of it.
    glass,
};

const Step = struct {
    name: []const u8,
    hovered: ?usize = null,
    swatch: ?usize = null,
    top: ?f32 = null,
    clip: ?style.ClipPath = null,
    change: Change,
};

fn corners(radius: f32) [4]style.Shape.CornerRadius {
    return @splat(.{ .x = .pixels(radius), .y = .pixels(radius) });
}

const steps = [_]Step{
    .{ .name = "hover a row", .hovered = 1, .change = .inside },
    .{ .name = "hover another row", .hovered = 4, .change = .inside },
    .{ .name = "recolor the swatch behind", .swatch = 1, .change = .behind },
    .{ .name = "hover and recolor at once", .hovered = 2, .swatch = 2, .change = .behind },
    .{ .name = "move the glass", .top = 30, .change = .glass },
    .{ .name = "hover after the move", .hovered = 5, .change = .inside },
    .{ .name = "recolor after the move", .swatch = 0, .change = .behind },
    .{ .name = "clip the glass's corners", .clip = .{ .shape = .{ .inset = .{ .radii = corners(40) } } }, .change = .glass },
    .{ .name = "clip the glass closer", .clip = .{ .shape = .{ .inset = .{ .top = .pixels(10), .left = .pixels(20), .radii = corners(40) } } }, .change = .glass },
    .{ .name = "hover inside the clip", .hovered = 3, .change = .inside },
};

/// What one frame of the walk drew.
const Drawn = struct {
    /// The device pixels the frame from damage drew, and those its backdrop
    /// filters drew, and those the filters of the frame drawn whole drew.
    pixels: u64,
    filtered: u64,
    filtered_whole: u64,
    /// The first byte at which the two pictures differ, or null.
    differs_at: ?usize,
};

/// The window's size: wide and tall enough that the blur's reach, three
/// standard deviations of 23 pixels, grown twice around the swatch, leaves
/// some of the glass unfiltered.
const window_size: zui.geometry.Size = .{ .w = 640, .h = 420 };

/// Walks the steps at `scale`, drawing each frame from its damage with one
/// renderer and whole with a new one, and hands `check` what each frame
/// drew.
fn walk(scale: f32, look: State.Look, check: *const fn (Step, f32, Drawn) anyerror!void) !void {
    const io = testing.io;
    var state: State = .{ .look = look, .clip = if (look == .clip) .{ .shape = .{ .inset = .{ .radii = corners(14) } } } else null };
    var window: zui.testing.Window = try .init(gpa, io, Glass, .{ .state = &state }, .{ .size = window_size, .scale = scale, .background = .rgb(0xffffff), .has_damage = true });
    defer window.deinit();
    try window.frame();
    const size = window.core.scene.pixelSize();
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
    defer renderer.deinit();
    try renderer.draw(&window.core.scene);
    window.core.scene.damage.clear();
    for (steps) |step| {
        if (step.hovered) |row| state.hovered = row;
        if (step.swatch) |swatch| state.swatch = swatch;
        if (step.top) |top| state.inset.top = .{ .fixed = top };
        if (step.clip) |clip| state.clip = clip;
        window.invalidate();
        try window.frame();
        try renderer.draw(&window.core.scene);
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        const drawn_pixels = try renderer.pixelsDrawn();
        const filtered = try renderer.pixelsFiltered();
        window.core.scene.damage.clear();

        var whole: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
        defer whole.deinit();
        try whole.draw(&window.core.scene);
        const expected = try whole.readPixels(gpa);
        defer gpa.free(expected);
        try check(step, scale, .{
            .pixels = drawn_pixels,
            .filtered = filtered,
            .filtered_whole = try whole.pixelsFiltered(),
            .differs_at = std.mem.findDiff(u8, expected, pixels),
        });
    }
}

const scales = [_]f32{ 1, 1.5, 2 };

/// What each frame drew, for the report that the first test writes.
var report: std.Io.Writer.Allocating = undefined;

fn checkSame(step: Step, scale: f32, drawn: Drawn) !void {
    try report.writer.print("{s} at scale {d}: drew {d} pixels, filtered {d}, and the frame drawn whole filtered {d}\n", .{ step.name, scale, drawn.pixels, drawn.filtered, drawn.filtered_whole });
    if (drawn.differs_at) |at| {
        std.debug.print("{s} at scale {d}: the frame from damage differs from the frame drawn whole at byte {d}\n", .{ step.name, scale, at });
        return error.TestUnexpectedResult;
    }
}

test "every frame of glass drawn from its damage gives the bytes of the frame drawn whole" {
    report = .init(gpa);
    defer report.deinit();
    for (scales) |scale| try walk(scale, .backdrop, checkSame);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(testing.io, build_options.images_dir);
    try cwd.writeFile(testing.io, .{ .sub_path = build_options.images_dir ++ "/backdrop-damage.txt", .data = report.written() });
}

fn checkLid(step: Step, scale: f32, drawn: Drawn) !void {
    const at = drawn.differs_at orelse return;
    std.debug.print("{s} at scale {d}: the lid over the glass differs from the frame drawn whole at byte {d}\n", .{ step.name, scale, at });
    return error.TestUnexpectedResult;
}

test "a texture that lies where the filter of glass draws is drawn again after it" {
    for (scales) |scale| try walk(scale, .lidded, checkLid);
}

fn checkFaded(step: Step, scale: f32, drawn: Drawn) !void {
    const at = drawn.differs_at orelse return;
    std.debug.print("{s} at scale {d}: the glass inside a group differs from the frame drawn whole at byte {d}\n", .{ step.name, scale, at });
    return error.TestUnexpectedResult;
}

test "glass inside a group shows a change behind it as far as its blur carries it" {
    for (scales) |scale| try walk(scale, .faded, checkFaded);
}

fn checkInside(step: Step, scale: f32, drawn: Drawn) !void {
    if (step.change != .inside) return;
    // Two rows changed: the one the pointer left and the one it is over,
    // each with the half pixel of its edge's smoothing.
    const width: u64 = @intFromFloat(@ceil((row_width + 2) * scale));
    const height: u64 = @intFromFloat(@ceil((row_height + 2) * scale));
    if (drawn.filtered != 0 or drawn.pixels > 2 * width * height) {
        std.debug.print("{s} at scale {d}: drew {d} pixels, at most {d} expected, and filtered {d}, none expected\n", .{ step.name, scale, drawn.pixels, 2 * width * height, drawn.filtered });
        return error.TestUnexpectedResult;
    }
}

test "a change inside glass draws only the rows it changed and filters nothing behind" {
    for (scales) |scale| try walk(scale, .backdrop, checkInside);
}

fn checkBehind(step: Step, scale: f32, drawn: Drawn) !void {
    if (step.change != .behind) return;
    if (drawn.filtered == 0 or drawn.filtered >= drawn.filtered_whole) {
        std.debug.print("{s} at scale {d}: filtered {d} pixels, some but fewer than the {d} of the frame drawn whole expected\n", .{ step.name, scale, drawn.filtered, drawn.filtered_whole });
        return error.TestUnexpectedResult;
    }
}

test "a change behind glass filters only around the change" {
    for (scales) |scale| try walk(scale, .backdrop, checkBehind);
}

fn checkLocal(step: Step, scale: f32, drawn: Drawn) !void {
    if (drawn.differs_at) |at| {
        std.debug.print("{s} at scale {d}: the clipped glass drawn from its damage differs from the frame drawn whole at byte {d}\n", .{ step.name, scale, at });
        return error.TestUnexpectedResult;
    }
    try checkInside(step, scale, drawn);
}

test "glass with only a clip path draws a change inside where it changed, and a new clip all over" {
    for (scales) |scale| try walk(scale, .clip, checkLocal);
}

fn checkNoTexture(step: Step, scale: f32, drawn: Drawn) !void {
    if (drawn.differs_at == null and drawn.filtered == 0) return;
    std.debug.print("{s} at scale {d}: the filter-only glass differs at byte {?d} and filtered {d} pixels behind it\n", .{ step.name, scale, drawn.differs_at, drawn.filtered });
    return error.TestUnexpectedResult;
}

test "a scene with groups and no backdrop filter keeps no texture for one" {
    try walk(1, .filter, checkNoTexture);
    var state: State = .{ .look = .filter };
    var window: zui.testing.Window = try .init(gpa, testing.io, Glass, .{ .state = &state }, .{ .size = window_size, .background = .rgb(0xffffff), .has_damage = true });
    defer window.deinit();
    try window.frame();
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, window.core.scene.pixelSize());
    defer renderer.deinit();
    try renderer.draw(&window.core.scene);
    try renderer.waitIdle();
    try testing.expectEqual(null, renderer.effects.backdrops.texture);
}
