//! FreeType's outline rasterizer and its stroker, which draw the paths a
//! view's code builds. A `zui.path.Path` in device pixels is filled into a
//! gray bitmap by its fill rule, or stroked first into the outline of its
//! lines, contour by contour, so that a closed contour gets a join where it
//! started and an open one a cap at each end. Only this directory names the
//! translated C, as `freetype.zig` says.
//!
//! The lists follow std/array_list.zig: the allocator on each call that
//! grows one, and capacity kept between calls.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("text_c");
const zui = @import("zui");
const freetype = @import("freetype.zig");
const outline = @import("outline.zig");

pub const Bitmap = outline.Bitmap;

pub const Error = error{ OutOfMemory, OutlineNotRendered };

/// Fills paths and strokes them, with one stroker.
pub const Rasterizer = struct {
    stroker: *c.struct_FT_StrokerRec_,
    /// The path being filled, in FreeType's form, or the outline of its
    /// lines that the stroker writes.
    list: List = .{},

    pub fn init(library: freetype.Library) Error!Rasterizer {
        var stroker: c.FT_Stroker = null;
        try check(c.FT_Stroker_New(library.handle, &stroker));
        return .{ .stroker = stroker orelse return error.OutOfMemory };
    }

    pub fn deinit(rasterizer: *Rasterizer, gpa: Allocator) void {
        c.FT_Stroker_Done(rasterizer.stroker);
        rasterizer.list.deinit(gpa);
        rasterizer.* = undefined;
    }

    /// Writes into `bitmap` how much of each pixel `drawn` encloses by
    /// `rule`, over what the bitmap held, which must be clear.
    pub fn fill(rasterizer: *Rasterizer, library: freetype.Library, gpa: Allocator, drawn: zui.path.Path, rule: zui.path.FillRule, bitmap: Bitmap) Error!void {
        try rasterizer.list.set(gpa, drawn, bitmap.height);
        var view = rasterizer.list.view(switch (rule) {
            .nonzero => 0,
            .even_odd => c.FT_OUTLINE_EVEN_ODD_FILL,
        });
        try render(library, &view, bitmap);
    }

    /// Writes into `bitmap` how much of each pixel lines along the
    /// contours of `drawn` cover, as `lines` says.
    pub fn stroke(rasterizer: *Rasterizer, library: freetype.Library, gpa: Allocator, drawn: zui.path.Path, lines: zui.path.Paint.Lines, bitmap: Bitmap) Error!void {
        const stroker = rasterizer.stroker;
        const radius: c.FT_Fixed = @intFromFloat(@round(lines.width * 64 / 2));
        if (radius <= 0) return;
        const join: c.FT_Stroker_LineJoin = switch (lines.join) {
            // SVG bevels a miter past its limit, as PostScript does.
            .miter => c.FT_STROKER_LINEJOIN_MITER_FIXED,
            .round => c.FT_STROKER_LINEJOIN_ROUND,
            .bevel => c.FT_STROKER_LINEJOIN_BEVEL,
        };
        const cap: c.FT_Stroker_LineCap = switch (lines.cap) {
            .butt => c.FT_STROKER_LINECAP_BUTT,
            .round => c.FT_STROKER_LINECAP_ROUND,
            .square => c.FT_STROKER_LINECAP_SQUARE,
        };
        const miter_limit: c.FT_Fixed = @intFromFloat(@round(std.math.clamp(lines.miter_limit, 1, 32767) * 65536));
        c.FT_Stroker_Set(stroker, radius, cap, join, miter_limit);

        const top: f32 = @floatFromInt(bitmap.height);
        var contours = Contours{ .path = drawn };
        while (contours.next()) |contour| {
            if (!contour.hasLength()) continue;
            var it = contour.path.iterator();
            var start = vector(it.next().?.move, top);
            try check(c.FT_Stroker_BeginSubPath(stroker, &start, @intFromBool(!contour.is_closed)));
            while (it.next()) |segment| switch (segment) {
                .move, .close => {},
                .line => |to| {
                    var end = vector(to, top);
                    try check(c.FT_Stroker_LineTo(stroker, &end));
                },
                .quad => |curve| {
                    var control = vector(curve.control, top);
                    var end = vector(curve.to, top);
                    try check(c.FT_Stroker_ConicTo(stroker, &control, &end));
                },
                .cubic => |curve| {
                    var control_0 = vector(curve.control_0, top);
                    var control_1 = vector(curve.control_1, top);
                    var end = vector(curve.to, top);
                    try check(c.FT_Stroker_CubicTo(stroker, &control_0, &control_1, &end));
                },
            };
            try check(c.FT_Stroker_EndSubPath(stroker));
        }

        var point_count: c.FT_UInt = 0;
        var contour_count: c.FT_UInt = 0;
        try check(c.FT_Stroker_GetCounts(stroker, &point_count, &contour_count));
        if (point_count > std.math.maxInt(c_ushort)) return error.OutlineNotRendered;
        const list = &rasterizer.list;
        try list.points.resize(gpa, point_count);
        try list.tags.resize(gpa, point_count);
        try list.contours.resize(gpa, contour_count);
        // `FT_Stroker_Export` appends to the outline and counts as it goes.
        var border = list.view(0);
        border.n_points = 0;
        border.n_contours = 0;
        c.FT_Stroker_Export(stroker, &border);
        try render(library, &border, bitmap);
    }
};

/// Splits a path at each `move`.
const Contours = struct {
    path: zui.path.Path,
    verb: usize = 0,
    point: usize = 0,

    const Contour = struct {
        path: zui.path.Path,
        is_closed: bool,

        /// Whether the contour goes anywhere, which a stroker needs to
        /// know where its caps point.
        fn hasLength(contour: Contour) bool {
            if (contour.path.verbs.len < 2 or contour.path.verbs[0] != .move) return false;
            const start = contour.path.points[0];
            for (contour.path.points[1..]) |point| {
                if (point.x != start.x or point.y != start.y) return true;
            }
            return false;
        }
    };

    fn next(contours: *Contours) ?Contour {
        const verbs = contours.path.verbs;
        if (contours.verb == verbs.len) return null;
        const first_verb = contours.verb;
        const first_point = contours.point;
        var is_closed = false;
        while (contours.verb < verbs.len) {
            const verb = verbs[contours.verb];
            if (verb == .move and contours.verb != first_verb) break;
            contours.verb += 1;
            contours.point += verb.pointCount();
            if (verb == .close) {
                is_closed = true;
                break;
            }
        }
        return .{
            .path = .{ .verbs = verbs[first_verb..contours.verb], .points = contours.path.points[first_point..contours.point] },
            .is_closed = is_closed,
        };
    }
};

/// A point in device pixels with y growing downward from the top of a
/// bitmap `top` pixels tall, in FreeType's sixty-fourths with y growing
/// upward.
fn vector(point: zui.geometry.Point, top: f32) c.FT_Vector {
    return .{ .x = @intFromFloat(@round(point.x * 64)), .y = @intFromFloat(@round((top - point.y) * 64)) };
}

/// An outline in FreeType's form: points in sixty-fourths of a pixel with y
/// growing upward, a tag for each point, and the index of the last point
/// of each contour.
const List = struct {
    points: std.ArrayList(c.FT_Vector) = .empty,
    tags: std.ArrayList(u8) = .empty,
    contours: std.ArrayList(c_ushort) = .empty,

    fn deinit(list: *List, gpa: Allocator) void {
        list.points.deinit(gpa);
        list.tags.deinit(gpa);
        list.contours.deinit(gpa);
    }

    /// Holds `drawn` in a bitmap `height` pixels tall. Every contour is
    /// closed, as a fill takes it.
    fn set(list: *List, gpa: Allocator, drawn: zui.path.Path, height: u16) Error!void {
        if (drawn.points.len > std.math.maxInt(c_ushort)) return error.OutlineNotRendered;
        list.points.clearRetainingCapacity();
        list.tags.clearRetainingCapacity();
        list.contours.clearRetainingCapacity();
        try list.points.ensureTotalCapacity(gpa, drawn.points.len);
        try list.tags.ensureTotalCapacity(gpa, drawn.points.len);
        try list.contours.ensureTotalCapacity(gpa, drawn.verbs.len);
        const top: f32 = @floatFromInt(height);
        var it = drawn.iterator();
        while (it.next()) |segment| switch (segment) {
            .move => |to| {
                list.endContour();
                list.add(vector(to, top), c.FT_CURVE_TAG_ON);
            },
            .line => |to| list.add(vector(to, top), c.FT_CURVE_TAG_ON),
            .quad => |curve| {
                list.add(vector(curve.control, top), c.FT_CURVE_TAG_CONIC);
                list.add(vector(curve.to, top), c.FT_CURVE_TAG_ON);
            },
            .cubic => |curve| {
                list.add(vector(curve.control_0, top), c.FT_CURVE_TAG_CUBIC);
                list.add(vector(curve.control_1, top), c.FT_CURVE_TAG_CUBIC);
                list.add(vector(curve.to, top), c.FT_CURVE_TAG_ON);
            },
            .close => {},
        };
        list.endContour();
    }

    fn add(list: *List, point: c.FT_Vector, tag: u8) void {
        list.points.appendAssumeCapacity(point);
        list.tags.appendAssumeCapacity(tag);
    }

    /// Ends the contour that the points since the last end make, if any.
    fn endContour(list: *List) void {
        const end = list.points.items.len;
        const start = if (list.contours.items.len == 0) 0 else @as(usize, list.contours.items[list.contours.items.len - 1]) + 1;
        if (end > start) list.contours.appendAssumeCapacity(@intCast(end - 1));
    }

    fn view(list: *List, flags: c_int) c.FT_Outline {
        return .{
            .n_contours = @intCast(list.contours.items.len),
            .n_points = @intCast(list.points.items.len),
            .points = list.points.items.ptr,
            .tags = list.tags.items.ptr,
            .contours = list.contours.items.ptr,
            .flags = flags,
        };
    }
};

fn render(library: freetype.Library, drawn: *c.FT_Outline, bitmap: Bitmap) Error!void {
    if (drawn.n_points == 0) return;
    std.debug.assert(bitmap.pixels.len == @as(usize, bitmap.width) * bitmap.height);
    const target: c.FT_Bitmap = .{
        .rows = bitmap.height,
        .width = bitmap.width,
        .pitch = bitmap.width,
        .buffer = bitmap.pixels.ptr,
        .num_grays = 256,
        .pixel_mode = c.FT_PIXEL_MODE_GRAY,
        .palette_mode = 0,
        .palette = null,
    };
    try check(c.FT_Outline_Get_Bitmap(library.handle, drawn, &target));
}

fn check(code: c.FT_Error) Error!void {
    return switch (code) {
        c.FT_Err_Ok => {},
        c.FT_Err_Out_Of_Memory => error.OutOfMemory,
        else => error.OutlineNotRendered,
    };
}
