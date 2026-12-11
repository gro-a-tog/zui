//! Icons: small vector pictures that draw as glyphs do.
//!
//! An icon ships as TinyVG, which `build/icons.zig` makes from SVG at build
//! time. It is rasterized once for each size it is drawn at, into the `a8`
//! atlas, and drawn as one glyph record in the color of the record. A look
//! that changes the color, such as hover, rewrites that one record and
//! rasterizes nothing.
//!
//! The core reads TinyVG with the forge's svg2tvg and turns each shape into
//! an outline. A backend fills the outlines, as the native one does with
//! FreeType in `src/backend/freetype/Icons.zig`. So the core holds no
//! rasterizer, and a backend holds no TinyVG parser, as `image.zig` keeps
//! its codec to itself.
//!
//! The callbacks follow std/sort.zig and `text.Atlas.get`: a context of any
//! type whose methods are known at compile time, so every call is direct.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tvg = @import("svg2tvg").tvg;
const geometry = @import("geometry.zig");
const scene = @import("scene.zig");
const Atlas = @import("text/Atlas.zig");

/// zui's own icons, made from `assets/icons/`: `check`, `chevron_down`,
/// `chevron_left`, `chevron_right`, `chevron_up`, `close`, `minus`, `plus`
/// and `search`. Each is drawn on a grid of 24 by 24 with lines 2 wide.
pub const set = @import("icon_set");

/// A TinyVG document and what the core needs to know of it before it draws.
pub const Icon = struct {
    /// The document, which must outlive every frame that draws the icon.
    tvg: []const u8,
    /// The size the document's header gives, in its own units.
    width: u32,
    height: u32,
    /// A hash of `tvg`. Two icons with the same document share their
    /// rasters in the atlas.
    id: u64,

    pub const InitError = error{
        /// The bytes are not a TinyVG document that svg2tvg can read.
        InvalidData,
    } || Allocator.Error;

    /// Reads the header of the TinyVG document in `bytes`, which the icon
    /// then refers to. `gpa` holds the parser's tables until the call
    /// returns.
    pub fn init(gpa: Allocator, bytes: []const u8) InitError!Icon {
        var reader: std.Io.Reader = .fixed(bytes);
        var parser = tvg.parse(gpa, &reader) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.InvalidData,
        };
        defer parser.deinit();
        if (parser.header.width == 0 or parser.header.height == 0) return error.InvalidData;
        return .{
            .tvg = bytes,
            .width = parser.header.width,
            .height = parser.header.height,
            .id = std.hash.Wyhash.hash(0, bytes),
        };
    }

    /// The width in device pixels of the icon drawn `height` device pixels
    /// tall, in its own proportions.
    pub fn widthAt(icon: Icon, height: u16) u16 {
        const width = @round(@as(f32, @floatFromInt(height)) * @as(f32, @floatFromInt(icon.width)) / @as(f32, @floatFromInt(icon.height)));
        return @intFromFloat(std.math.clamp(width, 1, std.math.maxInt(u16)));
    }
};

/// One raster of an icon in the atlas: the document, and the size in device
/// pixels.
pub const Key = struct {
    id: u64,
    width: u16,
    height: u16,
};

/// How the points of an outline join, as FreeType and TrueType tag them.
pub const Tag = enum(u8) {
    /// A point on the curve.
    on,
    /// The control point of a quadratic curve.
    conic,
    /// One of the two control points of a cubic curve.
    cubic,
};

/// The contours of one shape, in device pixels from the raster's top-left
/// corner, with y growing downward. A contour is a run of points that
/// starts on the curve.
///
/// The lists follow std/array_list.zig: `empty`, the allocator on each call
/// that grows one, and capacity kept by `clear`.
pub const Outline = struct {
    points: std.ArrayList(geometry.Point) = .empty,
    tags: std.ArrayList(Tag) = .empty,
    /// One past the last point of each contour.
    ends: std.ArrayList(u32) = .empty,

    pub const empty: Outline = .{};

    pub fn deinit(outline: *Outline, gpa: Allocator) void {
        outline.points.deinit(gpa);
        outline.tags.deinit(gpa);
        outline.ends.deinit(gpa);
        outline.* = undefined;
    }

    pub fn clear(outline: *Outline) void {
        outline.points.clearRetainingCapacity();
        outline.tags.clearRetainingCapacity();
        outline.ends.clearRetainingCapacity();
    }

    /// The points of contour `index`, with their tags.
    pub fn contour(outline: Outline, index: usize) struct { []const geometry.Point, []const Tag } {
        const start = if (index == 0) 0 else outline.ends.items[index - 1];
        const end = outline.ends.items[index];
        return .{ outline.points.items[start..end], outline.tags.items[start..end] };
    }
};

/// What `decode` fails with, besides the errors of the painter.
pub const DecodeError = error{
    /// The bytes are not a TinyVG document that svg2tvg can read.
    InvalidData,
} || Allocator.Error;

/// Reads `icon` as drawn `width` by `height` device pixels and hands its
/// shapes to `painter`, a pointer, in the order they are drawn. Each shape
/// is in `outline`, which keeps its capacity from one shape to the next.
/// `gpa` grows it, and holds the parser's tables until the call returns.
///
/// A painter declares
///
///     fill(painter: *Painter, outline: *const Outline, opacity: u8) !void
///     stroke(painter: *Painter, outline: *const Outline, width: f32, opacity: u8) !void
///
/// `fill` covers what the outline encloses by the even-odd rule, which is
/// TinyVG's. `stroke` covers lines along the outline's contours, `width`
/// device pixels wide, with round caps and joins, which is how TinyVG draws
/// every line. `opacity` is of 255, and what a later shape covers lies over
/// what an earlier one did.
pub fn decode(
    gpa: Allocator,
    icon: Icon,
    width: u16,
    height: u16,
    outline: *Outline,
    painter: anytype,
) !void {
    var reader: std.Io.Reader = .fixed(icon.tvg);
    var parser = tvg.parse(gpa, &reader) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidData,
    };
    defer parser.deinit();
    var builder: Builder = .{
        .gpa = gpa,
        .outline = outline,
        .scale_x = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(parser.header.width)),
        .scale_y = @as(f32, @floatFromInt(height)) / @as(f32, @floatFromInt(parser.header.height)),
    };
    const colors = parser.color_table;

    while (parser.next() catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidData,
    }) |command| {
        outline.clear();
        switch (command) {
            .fill_path => |data| {
                try builder.addPath(data.path);
                try painter.fill(outline, try opacityOf(colors, data.style));
            },
            .fill_polygon => |data| {
                try builder.addPolygon(data.vertices, true);
                try painter.fill(outline, try opacityOf(colors, data.style));
            },
            .fill_rectangles => |data| {
                for (data.rectangles) |rectangle| try builder.addRectangle(rectangle);
                try painter.fill(outline, try opacityOf(colors, data.style));
            },
            .draw_line_path => |data| {
                try builder.addPath(data.path);
                try painter.stroke(outline, builder.lineWidth(data.line_width), try opacityOf(colors, data.style));
            },
            .draw_line_strip, .draw_line_loop => |data| {
                try builder.addPolygon(data.vertices, command == .draw_line_loop);
                try painter.stroke(outline, builder.lineWidth(data.line_width), try opacityOf(colors, data.style));
            },
            .draw_lines => |data| {
                for (data.lines) |line| try builder.addPolygon(&.{ line.start, line.end }, false);
                try painter.stroke(outline, builder.lineWidth(data.line_width), try opacityOf(colors, data.style));
            },
            .outline_fill_path => |data| {
                try builder.addPath(data.path);
                try painter.fill(outline, try opacityOf(colors, data.fill_style));
                try painter.stroke(outline, builder.lineWidth(data.line_width), try opacityOf(colors, data.line_style));
            },
            .outline_fill_polygon => |data| {
                try builder.addPolygon(data.vertices, true);
                try painter.fill(outline, try opacityOf(colors, data.fill_style));
                try painter.stroke(outline, builder.lineWidth(data.line_width), try opacityOf(colors, data.line_style));
            },
            .outline_fill_rectangles => |data| {
                for (data.rectangles) |rectangle| try builder.addRectangle(rectangle);
                try painter.fill(outline, try opacityOf(colors, data.fill_style));
                try painter.stroke(outline, builder.lineWidth(data.line_width), try opacityOf(colors, data.line_style));
            },
        }
    }
}

/// The opacity of a style, of 255. An icon keeps coverage and no color, so
/// a gradient counts with the alpha of its first color.
fn opacityOf(colors: []const tvg.Color, style: tvg.Style) error{InvalidData}!u8 {
    const index = switch (style) {
        .flat => |index| index,
        .linear, .radial => |gradient| gradient.color_0,
    };
    if (index >= colors.len) return error.InvalidData;
    return @intFromFloat(@round(std.math.clamp(colors[index].a, 0, 1) * 255));
}

/// Appends TinyVG shapes to an outline, scaled to device pixels.
const Builder = struct {
    gpa: Allocator,
    outline: *Outline,
    /// Device pixels for each unit of the document, along each axis.
    scale_x: f32,
    scale_y: f32,

    fn lineWidth(builder: Builder, width: f32) f32 {
        return width * (builder.scale_x + builder.scale_y) / 2;
    }

    fn add(builder: Builder, point: tvg.Point, tag: Tag) Allocator.Error!void {
        const outline = builder.outline;
        try outline.points.append(builder.gpa, .{ .x = point.x * builder.scale_x, .y = point.y * builder.scale_y });
        try outline.tags.append(builder.gpa, tag);
    }

    fn endContour(builder: Builder) Allocator.Error!void {
        const outline = builder.outline;
        try outline.ends.append(builder.gpa, @intCast(outline.points.items.len));
    }

    /// Appends `vertices` as one contour, back to the first when `closed`.
    fn addPolygon(builder: Builder, vertices: []const tvg.Point, closed: bool) Allocator.Error!void {
        if (vertices.len == 0) return;
        for (vertices) |vertex| try builder.add(vertex, .on);
        if (closed) try builder.add(vertices[0], .on);
        try builder.endContour();
    }

    fn addRectangle(builder: Builder, r: tvg.Rectangle) Allocator.Error!void {
        try builder.addPolygon(&.{
            .{ .x = r.x, .y = r.y },
            .{ .x = r.x + r.width, .y = r.y },
            .{ .x = r.x + r.width, .y = r.y + r.height },
            .{ .x = r.x, .y = r.y + r.height },
        }, true);
    }

    /// Appends each segment of `path` as one contour.
    fn addPath(builder: Builder, path: tvg.Path) Allocator.Error!void {
        for (path.segments) |segment| {
            var at = segment.start;
            try builder.add(at, .on);
            for (segment.commands) |node| switch (node) {
                .line => |n| {
                    at = n.data;
                    try builder.add(at, .on);
                },
                .horiz => |n| {
                    at.x = n.data;
                    try builder.add(at, .on);
                },
                .vert => |n| {
                    at.y = n.data;
                    try builder.add(at, .on);
                },
                .bezier => |n| {
                    try builder.add(n.data.c0, .cubic);
                    try builder.add(n.data.c1, .cubic);
                    at = n.data.p1;
                    try builder.add(at, .on);
                },
                .quadratic_bezier => |n| {
                    try builder.add(n.data.c, .conic);
                    at = n.data.p1;
                    try builder.add(at, .on);
                },
                // TinyVG sets the sweep flag for a turn to the left, where
                // SVG sets it for an arc drawn at growing angles, which
                // turns right on a screen. `addArc` follows SVG's formula,
                // so it takes the opposite bit, as the SDK's own writer of
                // SVG does (svg.zig of svg2tvg's tinyvg).
                .arc_circle => |n| {
                    try builder.addArc(at, n.data.radius, n.data.radius, 0, n.data.large_arc, !n.data.sweep, n.data.target);
                    at = n.data.target;
                },
                .arc_ellipse => |n| {
                    try builder.addArc(at, n.data.radius_x, n.data.radius_y, n.data.rotation, n.data.large_arc, !n.data.sweep, n.data.target);
                    at = n.data.target;
                },
                .close => {
                    at = segment.start;
                    try builder.add(at, .on);
                },
            };
            try builder.endContour();
        }
    }

    /// Appends an SVG arc as cubic curves of at most a quarter turn each, by
    /// the conversion from endpoints to a center in the SVG implementation
    /// notes, section B.2.4.
    fn addArc(builder: Builder, from: tvg.Point, radius_x: f32, radius_y: f32, degrees: f32, large_arc: bool, sweep: bool, to: tvg.Point) Allocator.Error!void {
        if (from.x == to.x and from.y == to.y) return;
        var rx = @abs(radius_x);
        var ry = @abs(radius_y);
        if (rx == 0 or ry == 0) return builder.add(to, .on);

        const phi = std.math.degreesToRadians(degrees);
        const cos_phi = @cos(phi);
        const sin_phi = @sin(phi);
        const half_x = (from.x - to.x) / 2;
        const half_y = (from.y - to.y) / 2;
        const x1 = cos_phi * half_x + sin_phi * half_y;
        const y1 = -sin_phi * half_x + cos_phi * half_y;

        // Radii too small to reach from one end to the other grow until
        // they do.
        const lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
        if (lambda > 1) {
            rx *= @sqrt(lambda);
            ry *= @sqrt(lambda);
        }
        const numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
        const denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1;
        var factor = @sqrt(@max(0, numerator / denominator));
        if (large_arc == sweep) factor = -factor;
        const cx1 = factor * rx * y1 / ry;
        const cy1 = -factor * ry * x1 / rx;
        const cx = cos_phi * cx1 - sin_phi * cy1 + (from.x + to.x) / 2;
        const cy = sin_phi * cx1 + cos_phi * cy1 + (from.y + to.y) / 2;

        const start = std.math.atan2((y1 - cy1) / ry, (x1 - cx1) / rx);
        var delta = std.math.atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - start;
        if (sweep and delta < 0) delta += std.math.tau;
        if (!sweep and delta > 0) delta -= std.math.tau;

        const count: u32 = @max(1, @as(u32, @intFromFloat(@ceil(@abs(delta) / (std.math.pi / 2.0) - 1e-4))));
        const step = delta / @as(f32, @floatFromInt(count));
        // The handle of a cubic that follows a circle through `step`.
        const handle = 4.0 / 3.0 * @tan(step / 4);
        const ellipse: Ellipse = .{ .cx = cx, .cy = cy, .rx = rx, .ry = ry, .cos_phi = cos_phi, .sin_phi = sin_phi };
        for (0..count) |i| {
            const a0 = start + step * @as(f32, @floatFromInt(i));
            const a1 = a0 + step;
            const p0 = ellipse.point(a0);
            const p1 = ellipse.point(a1);
            const d0 = ellipse.tangent(a0);
            const d1 = ellipse.tangent(a1);
            try builder.add(.{ .x = p0.x + handle * d0.x, .y = p0.y + handle * d0.y }, .cubic);
            try builder.add(.{ .x = p1.x - handle * d1.x, .y = p1.y - handle * d1.y }, .cubic);
            try builder.add(if (i + 1 == count) to else p1, .on);
        }
    }
};

/// An ellipse turned by an angle, to walk along by its parameter.
const Ellipse = struct {
    cx: f32,
    cy: f32,
    rx: f32,
    ry: f32,
    cos_phi: f32,
    sin_phi: f32,

    fn point(e: Ellipse, angle: f32) tvg.Point {
        const x = e.rx * @cos(angle);
        const y = e.ry * @sin(angle);
        return .{ .x = e.cx + x * e.cos_phi - y * e.sin_phi, .y = e.cy + x * e.sin_phi + y * e.cos_phi };
    }

    fn tangent(e: Ellipse, angle: f32) tvg.Point {
        const x = -e.rx * @sin(angle);
        const y = e.ry * @cos(angle);
        return .{ .x = x * e.cos_phi - y * e.sin_phi, .y = x * e.sin_phi + y * e.cos_phi };
    }
};

/// What an icon's raster needs of a backend: `rasterizer` is a pointer to a
/// type that declares
///
///     rasterizeIcon(rasterizer: *Rasterizer, gpa: Allocator, icon: Icon, width: u16, height: u16, out: *std.ArrayList(u8)) !void
///
/// which appends `width` times `height` bytes of coverage, row by row from
/// the top.
///
/// Returns the glyph record of `icon` drawn in `color` and centered in
/// `rect`, as tall as `rect` and in its own proportions, in logical pixels
/// on a scene of `target.scale`. An icon drawn at a size the atlas has not
/// seen is rasterized, and its texels go to `target` as an upload. Returns
/// null when the icon is too small or too large to draw.
///
/// The caller compares `atlas.generation` before and after, as
/// `Atlas.get` asks.
pub fn record(
    atlas: *Atlas,
    gpa: Allocator,
    rasterizer: anytype,
    icon: Icon,
    rect: geometry.Rect,
    color: geometry.Color,
    target: *scene.Scene,
) !?scene.Record {
    const scale = target.scale;
    const device_height = @round(rect.h * scale);
    if (!(device_height >= 1 and device_height <= Atlas.max_glyph_size)) return null;
    const height: u16 = @intFromFloat(device_height);
    const width = icon.widthAt(height);
    const glyph = try atlas.getIcon(gpa, rasterizer, icon, width, height, target);
    if (glyph.isEmpty()) return null;
    const w = @as(f32, @floatFromInt(width)) / scale;
    const h = @as(f32, @floatFromInt(height)) / scale;
    // The raster is a whole number of device pixels, so it goes on device
    // pixels, where layout put the corner of `rect`.
    const x = rect.x + @round((rect.w - w) / 2 * scale) / scale;
    const y = rect.y + @round((rect.h - h) / 2 * scale) / scale;
    return .glyph(.{ .x = x, .y = y, .w = w, .h = h }, glyph.rect, glyph.page, color);
}

const testing = std.testing;

test "each icon of the set reads its header back" {
    var count: usize = 0;
    inline for (comptime std.meta.declarations(set)) |name| {
        const icon: Icon = @field(set, name);
        const read: Icon = try .init(testing.allocator, icon.tvg);
        try testing.expectEqual(icon, read);
        try testing.expectEqual(24, icon.width);
        try testing.expectEqual(24, icon.height);
        count += 1;
    }
    try testing.expectEqual(9, count);
    try testing.expectError(error.InvalidData, Icon.init(testing.allocator, "<svg/>"));
}

test "an icon keeps its proportions at any height" {
    const wide: Icon = .{ .tvg = "", .width = 48, .height = 24, .id = 0 };
    try testing.expectEqual(32, wide.widthAt(16));
    try testing.expectEqual(1, wide.widthAt(0));
    try testing.expectEqual(16, set.check.widthAt(16));
}

/// A painter that keeps a copy of every shape it is handed.
const Recorder = struct {
    shapes: std.ArrayList(Shape) = .empty,
    points: std.ArrayList(geometry.Point) = .empty,

    const Shape = struct { width: ?f32, opacity: u8, contours: usize, first: usize, len: usize };

    fn deinit(recorder: *Recorder) void {
        recorder.shapes.deinit(testing.allocator);
        recorder.points.deinit(testing.allocator);
    }

    fn keep(recorder: *Recorder, outline: *const Outline, width: ?f32, opacity: u8) Allocator.Error!void {
        try recorder.shapes.append(testing.allocator, .{
            .width = width,
            .opacity = opacity,
            .contours = outline.ends.items.len,
            .first = recorder.points.items.len,
            .len = outline.points.items.len,
        });
        try recorder.points.appendSlice(testing.allocator, outline.points.items);
    }

    pub fn fill(recorder: *Recorder, outline: *const Outline, opacity: u8) Allocator.Error!void {
        return recorder.keep(outline, null, opacity);
    }

    pub fn stroke(recorder: *Recorder, outline: *const Outline, width: f32, opacity: u8) Allocator.Error!void {
        return recorder.keep(outline, width, opacity);
    }
};

test "a stroked icon decodes to its points, scaled to the raster" {
    var outline: Outline = .empty;
    defer outline.deinit(testing.allocator);
    var recorder: Recorder = .{};
    defer recorder.deinit();

    // check.svg is the polyline 20,6.5 9.5,17 4,11.5, two units wide.
    try decode(testing.allocator, set.check, 48, 48, &outline, &recorder);
    try testing.expectEqual(1, recorder.shapes.items.len);
    const shape = recorder.shapes.items[0];
    try testing.expectEqual(4, shape.width);
    try testing.expectEqual(255, shape.opacity);
    try testing.expectEqual(1, shape.contours);
    const want = [_]geometry.Point{ .{ .x = 40, .y = 13 }, .{ .x = 19, .y = 34 }, .{ .x = 8, .y = 23 } };
    const got = recorder.points.items[shape.first..][0..shape.len];
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectApproxEqAbs(w.x, g.x, 0.01);
        try testing.expectApproxEqAbs(w.y, g.y, 0.01);
    }
}

test "a circle decodes to curves that stay on it" {
    var outline: Outline = .empty;
    defer outline.deinit(testing.allocator);
    var recorder: Recorder = .{};
    defer recorder.deinit();

    // search.svg: a circle of radius 6.5 about 10.5,10.5, and a line.
    try decode(testing.allocator, set.search, 24, 24, &outline, &recorder);
    const circle = recorder.shapes.items[0];
    try testing.expectEqual(2, circle.width);
    var on_curve: usize = 0;
    for (recorder.points.items[circle.first..][0..circle.len]) |point| {
        const distance = std.math.hypot(point.x - 10.5, point.y - 10.5);
        // Control points lie off the circle, and its points on it.
        if (@abs(distance - 6.5) < 0.01) on_curve += 1;
    }
    // Four quarter turns, each ending on the circle, and the start.
    try testing.expect(on_curve >= 5);
    // The arc makes the whole circle, so its points reach every side.
    var low: geometry.Point = .{ .x = 99, .y = 99 };
    var high: geometry.Point = .{ .x = -99, .y = -99 };
    for (recorder.points.items[circle.first..][0..circle.len]) |point| {
        low = .{ .x = @min(low.x, point.x), .y = @min(low.y, point.y) };
        high = .{ .x = @max(high.x, point.x), .y = @max(high.y, point.y) };
    }
    try testing.expectApproxEqAbs(4, low.x, 0.6);
    try testing.expectApproxEqAbs(17, high.x, 0.6);
    try testing.expectApproxEqAbs(4, low.y, 0.6);
    try testing.expectApproxEqAbs(17, high.y, 0.6);
}

/// A stand-in rasterizer that covers the whole raster and counts its calls.
const Solid = struct {
    calls: usize = 0,

    pub fn rasterizeIcon(solid: *Solid, gpa: Allocator, icon: Icon, width: u16, height: u16, out: *std.ArrayList(u8)) Allocator.Error!void {
        _ = icon;
        solid.calls += 1;
        try out.appendNTimes(gpa, 0xff, @as(usize, width) * height);
    }
};

test "an icon draws as one glyph record, rasterized once for each size" {
    const gpa = testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    target.scale = 2;
    var solid: Solid = .{};
    const white: geometry.Color = .rgb(0xffffff);

    const first = (try record(&atlas, gpa, &solid, set.check, .{ .x = 10, .y = 20, .w = 30, .h = 16 }, white, &target)).?;
    try testing.expectEqual(scene.Record.Kind.glyph, first.kind);
    // 16 logical pixels at scale 2, centered in the width.
    try testing.expectEqual(geometry.Rect{ .x = 17, .y = 20, .w = 16, .h = 16 }, first.rect);
    try testing.expectEqual([4]u16{ 1, 1, 32, 32 }, first.a);
    try testing.expectEqual(1, solid.calls);
    try testing.expectEqual(1, target.uploads.items.len);

    // Another place, another color: the same raster.
    const red: geometry.Color = .rgb(0xff0000);
    const moved = (try record(&atlas, gpa, &solid, set.check, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, red, &target)).?;
    try testing.expectEqual(first.a, moved.a);
    try testing.expectEqual(red, moved.color);
    try testing.expectEqual(1, solid.calls);

    // Another size or another icon is another raster.
    _ = try record(&atlas, gpa, &solid, set.check, .{ .x = 0, .y = 0, .w = 24, .h = 24 }, white, &target);
    _ = try record(&atlas, gpa, &solid, set.plus, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, white, &target);
    try testing.expectEqual(3, solid.calls);
    try testing.expectEqual(3, target.uploads.items.len);

    // An icon of no height draws nothing and asks for nothing.
    try testing.expectEqual(null, try record(&atlas, gpa, &solid, set.check, .{ .x = 0, .y = 0, .w = 0, .h = 0 }, white, &target));
    try testing.expectEqual(3, solid.calls);
}

test "a warm icon rasterizes nothing, uploads nothing and allocates nothing" {
    const gpa = testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var solid: Solid = .{};
    const sizes = [_]f32{ 16, 24, 48 };

    inline for (comptime std.meta.declarations(set)) |name| {
        for (sizes) |size| _ = try record(&atlas, gpa, &solid, @field(set, name), .{ .x = 0, .y = 0, .w = size, .h = size }, .rgb(0), &target);
    }
    const calls = solid.calls;
    try testing.expectEqual(9 * sizes.len, calls);
    target.uploads.clearRetainingCapacity();
    target.upload_bytes.clearRetainingCapacity();

    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0 });
    inline for (comptime std.meta.declarations(set)) |name| {
        for (sizes) |size| _ = try record(&atlas, failing.allocator(), &solid, @field(set, name), .{ .x = 4, .y = 4, .w = size, .h = size }, .rgb(0x336699), &target);
    }
    try testing.expectEqual(calls, solid.calls);
    try testing.expectEqual(0, target.uploads.items.len);
    try testing.expectEqual(0, failing.allocations);
}

test "an arc bends the way its sweep flag says" {
    const gpa = testing.allocator;
    // From the left end to the right end of a circle about 12,12, with the
    // sweep flag set: clockwise on a screen, so over the top.
    const svg =
        \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="2"><path d="M4 12A8 8 0 0 1 20 12"/></svg>
    ;
    const bytes = try @import("svg2tvg").tvg_from_svg(gpa, svg, .{});
    defer gpa.free(bytes);
    var outline: Outline = .empty;
    defer outline.deinit(gpa);
    var recorder: Recorder = .{};
    defer recorder.deinit();

    try decode(gpa, try .init(gpa, bytes), 24, 24, &outline, &recorder);
    var top: f32 = 99;
    var bottom: f32 = -99;
    for (recorder.points.items) |point| {
        top = @min(top, point.y);
        bottom = @max(bottom, point.y);
    }
    try testing.expectApproxEqAbs(12, bottom, 0.01);
    // The control points of a half circle lie past it, above y = 4.
    try testing.expect(top < 4.5);
}
