//! Opens one window of vector paths that its code builds: a filled heart
//! and a star filled by each rule, a curve stroked with round joins, dashed
//! lines, and a chart whose line a timer moves on each second.
//!
//! Each path is an element that `ui.path` declares, drawn as a glyph record
//! from a raster that FreeType made at the path's exact size. A path drawn
//! the same again rasterizes nothing. The chart's line changes each second,
//! so it rasterizes again, and its last raster gives its room back. The
//! body logs each render, so the log shows one a second.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Point = zui.geometry.Point;
const Builder = zui.path.Builder;

pub fn main(init: std.process.Init) !void {
    var paths: Paths = .{};
    defer paths.deinit(init.gpa);
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.paths" });
    defer app.deinit();
    _ = try app.openWindow(Window, .{
        .gpa = init.gpa,
        .paths = &paths,
        .opened = std.Io.Clock.awake.now(init.io),
    }, .{ .title = "zui paths", .size = .{ .w = 800, .h = 560 } });
    try app.run();
}

const page: Color = .rgb(0x1e222a);
const tile: Color = .rgb(0x2c313a);
const ink: Color = .rgb(0xabb2bf);
const red: Color = .rgb(0xe06c75);
const yellow: Color = .rgb(0xe5c07b);
const green: Color = .rgb(0x98c379);
const blue: Color = .rgb(0x61afef);
const shade: Color = .{ .r = 0x61, .g = 0xaf, .b = 0xef, .a = 0x40 };

/// The builders the window's paths are built in, which keep their capacity
/// from one run of the body to the next.
const Paths = struct {
    heart: Builder = .empty,
    star: Builder = .empty,
    wave: Builder = .empty,
    dashes: Builder = .empty,
    line: Builder = .empty,
    area: Builder = .empty,

    fn deinit(paths: *Paths, gpa: std.mem.Allocator) void {
        inline for (@typeInfo(Paths).@"struct".field_names) |name| @field(paths, name).deinit(gpa);
    }
};

/// How many seconds the chart shows, one sample each.
const samples = 30;
const chart_width = 720;
const chart_height = 180;

/// The sample of second `n`: a wave of two frequencies, from 10 to 90.
fn sample(n: i64) f32 {
    const t: f32 = @floatFromInt(n);
    return 50 + 28 * @sin(t * 0.45) + 12 * @sin(t * 1.7 + 1);
}

const Window = struct {
    renders: u32 = 0,

    pub const Props = struct {
        gpa: std.mem.Allocator,
        paths: *Paths,
        /// When the window opened, on the awake clock that the app's timers
        /// count on.
        opened: std.Io.Timestamp,
    };

    const tick: zui.Tape.Id = .named("tick");

    pub fn render(self: *Window, ui: *zui.Ui, props: Props) !void {
        const since = props.opened.durationTo(ui.now());
        const seconds: i64 = @intCast(since.toSeconds());
        const into_second = @mod(since.nanoseconds, std.time.ns_per_s);
        ui.runAfter(tick, .fromNanoseconds(std.time.ns_per_s - into_second));
        // A timer runs the body for an event pass and then to render, and
        // only the render declares what the window shows.
        if (ui.mode == .render) {
            self.renders += 1;
            std.log.info("rendered {d} times, at {d} ms into second {d}", .{ self.renders, @divTrunc(into_second, std.time.ns_per_ms), seconds });
        }

        const gpa = props.gpa;
        const paths = props.paths;
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 16, .background = page });
        defer ui.close(root);
        ui.styleText(.{ .color = ink, .size = 16 });
        {
            const row = ui.open(.{ .direction = .row, .gap = 16 });
            defer ui.close(row);
            const square: zui.style.Box = .{ .width = .{ .fixed = 160 }, .height = .{ .fixed = 160 }, .padding = .all(12), .background = tile, .radius = .all(8) };
            ui.path(try heart(gpa, &paths.heart), square, .{ .fill = red, .view_box = .{ .w = 100, .h = 100 } });
            const star_path = try star(gpa, &paths.star);
            ui.path(star_path, square, .{ .fill = yellow, .view_box = .{ .w = 100, .h = 100 } });
            ui.path(star_path, square, .{ .fill = yellow, .fill_rule = .even_odd, .view_box = .{ .w = 100, .h = 100 } });
            ui.path(try wave(gpa, &paths.wave), square, .{
                .stroke = .{ .color = green, .width = 10, .join = .round, .cap = .round },
                .view_box = .{ .w = 100, .h = 100 },
            });
        }
        ui.path(try dashes(gpa, &paths.dashes), .{ .width = .{ .fixed = chart_width }, .height = .{ .fixed = 40 }, .background = tile, .radius = .all(8) }, .{
            .stroke = .{ .color = ink, .width = 4, .cap = .round, .dashes = &.{ 24, 12, 4, 12 } },
        });
        ui.print("The last {d} seconds, at second {d}", .{ samples, seconds }, .{});
        const chart: zui.style.Box = .{ .width = .{ .fixed = chart_width }, .height = .{ .fixed = chart_height }, .background = tile, .radius = .all(8) };
        const line = try chartLine(gpa, &paths.line, &paths.area, seconds);
        const stack = ui.open(.{ .width = .{ .fixed = chart_width }, .height = .{ .fixed = chart_height } });
        defer ui.close(stack);
        ui.path(line.area, chart, .{ .fill = shade });
        // The line goes over the area, on the same box.
        ui.path(line.line, .{ .width = .{ .fixed = chart_width }, .height = .{ .fixed = chart_height }, .margin = .{ .top = .{ .fixed = -chart_height } } }, .{
            .stroke = .{ .color = blue, .width = 3, .join = .round, .cap = .round },
        });
    }
};

/// A heart of two cubic lobes on a grid of 100.
fn heart(gpa: std.mem.Allocator, builder: *Builder) !zui.path.Path {
    builder.clearRetainingCapacity();
    try builder.moveTo(gpa, .{ .x = 50, .y = 88 });
    try builder.cubicTo(gpa, .{ .x = 10, .y = 60 }, .{ .x = 0, .y = 30 }, .{ .x = 25, .y = 16 });
    try builder.cubicTo(gpa, .{ .x = 40, .y = 8 }, .{ .x = 50, .y = 20 }, .{ .x = 50, .y = 28 });
    try builder.cubicTo(gpa, .{ .x = 50, .y = 20 }, .{ .x = 60, .y = 8 }, .{ .x = 75, .y = 16 });
    try builder.cubicTo(gpa, .{ .x = 100, .y = 30 }, .{ .x = 90, .y = 60 }, .{ .x = 50, .y = 88 });
    try builder.close(gpa);
    return builder.path();
}

/// A five-pointed star as one contour that crosses itself, on a grid of 100.
fn star(gpa: std.mem.Allocator, builder: *Builder) !zui.path.Path {
    builder.clearRetainingCapacity();
    for (0..5) |i| {
        const angle = -std.math.pi / 2.0 + @as(f32, @floatFromInt(i * 2)) * std.math.tau / 5.0;
        const point: Point = .{ .x = 50 + 46 * @cos(angle), .y = 52 + 46 * @sin(angle) };
        if (i == 0) try builder.moveTo(gpa, point) else try builder.lineTo(gpa, point);
    }
    try builder.close(gpa);
    return builder.path();
}

/// A zigzag that turns sharp corners, and an S of quadratic curves.
fn wave(gpa: std.mem.Allocator, builder: *Builder) !zui.path.Path {
    builder.clearRetainingCapacity();
    try builder.moveTo(gpa, .{ .x = 10, .y = 40 });
    try builder.lineTo(gpa, .{ .x = 30, .y = 12 });
    try builder.lineTo(gpa, .{ .x = 50, .y = 40 });
    try builder.lineTo(gpa, .{ .x = 70, .y = 12 });
    try builder.lineTo(gpa, .{ .x = 90, .y = 40 });
    try builder.moveTo(gpa, .{ .x = 10, .y = 75 });
    try builder.quadTo(gpa, .{ .x = 30, .y = 50 }, .{ .x = 50, .y = 75 });
    try builder.quadTo(gpa, .{ .x = 70, .y = 100 }, .{ .x = 90, .y = 75 });
    return builder.path();
}

/// A line across the window, for its dashes.
fn dashes(gpa: std.mem.Allocator, builder: *Builder) !zui.path.Path {
    builder.clearRetainingCapacity();
    try builder.moveTo(gpa, .{ .x = 16, .y = 20 });
    try builder.lineTo(gpa, .{ .x = chart_width - 16, .y = 20 });
    return builder.path();
}

/// The chart's line through the samples of the last `samples` seconds up to
/// `seconds`, and the area under it.
fn chartLine(gpa: std.mem.Allocator, line: *Builder, area: *Builder, seconds: i64) !struct { line: zui.path.Path, area: zui.path.Path } {
    line.clearRetainingCapacity();
    area.clearRetainingCapacity();
    const step: f32 = (chart_width - 32) / @as(f32, samples - 1);
    try area.moveTo(gpa, .{ .x = 16, .y = chart_height - 12 });
    for (0..samples) |i| {
        const value = sample(seconds - samples + 1 + @as(i64, @intCast(i)));
        const point: Point = .{ .x = 16 + step * @as(f32, @floatFromInt(i)), .y = chart_height - 12 - value / 100 * (chart_height - 24) };
        if (i == 0) try line.moveTo(gpa, point) else try line.lineTo(gpa, point);
        try area.lineTo(gpa, point);
    }
    try area.lineTo(gpa, .{ .x = chart_width - 16, .y = chart_height - 12 });
    try area.close(gpa);
    return .{ .line = line.path(), .area = area.path() };
}
