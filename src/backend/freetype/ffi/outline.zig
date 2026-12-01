//! FreeType's outline rasterizer and its stroker, which draw zui's icons.
//! An outline of `zui.icon` is filled into a gray bitmap, or stroked first
//! into the outline of its lines. Only this directory names the translated
//! C, as `freetype.zig` says.
//!
//! The lists follow std/array_list.zig: the allocator on each call that
//! grows one, and capacity kept between calls.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("text_c");
const zui = @import("zui");
const freetype = @import("freetype.zig");

/// A gray bitmap, one byte of coverage a pixel, row by row from the top.
pub const Bitmap = struct {
    pixels: []u8,
    width: u16,
    height: u16,
};

pub const Error = error{ OutOfMemory, OutlineNotRendered };

/// Fills outlines and strokes them, with one stroker.
pub const Rasterizer = struct {
    stroker: *c.struct_FT_StrokerRec_,
    /// The outline being drawn, in FreeType's form.
    outline: List = .{},
    /// The outline of its lines, which the stroker writes.
    stroked: List = .{},

    pub fn init(library: freetype.Library) Error!Rasterizer {
        var stroker: c.FT_Stroker = null;
        try check(c.FT_Stroker_New(library.handle, &stroker));
        return .{ .stroker = stroker orelse return error.OutOfMemory };
    }

    pub fn deinit(rasterizer: *Rasterizer, gpa: Allocator) void {
        c.FT_Stroker_Done(rasterizer.stroker);
        rasterizer.outline.deinit(gpa);
        rasterizer.stroked.deinit(gpa);
        rasterizer.* = undefined;
    }

    /// Writes into `bitmap` how much of each pixel `outline` encloses, by
    /// the even-odd rule. A pixel the outline does not touch keeps what it
    /// held.
    pub fn fill(rasterizer: *Rasterizer, library: freetype.Library, gpa: Allocator, outline: *const zui.icon.Outline, bitmap: Bitmap) Error!void {
        try rasterizer.outline.set(gpa, outline, bitmap.height);
        var view = rasterizer.outline.view(c.FT_OUTLINE_EVEN_ODD_FILL);
        try render(library, &view, bitmap);
    }

    /// Writes into `bitmap` how much of each pixel lines along the
    /// contours of `outline` cover, `width` pixels wide, with round caps
    /// and joins. A contour is stroked as an open line, so one that ends
    /// where it starts shows no seam.
    pub fn stroke(rasterizer: *Rasterizer, library: freetype.Library, gpa: Allocator, outline: *const zui.icon.Outline, width: f32, bitmap: Bitmap) Error!void {
        try rasterizer.outline.set(gpa, outline, bitmap.height);
        const radius: c.FT_Fixed = @intFromFloat(@round(width * 64 / 2));
        c.FT_Stroker_Set(rasterizer.stroker, radius, c.FT_STROKER_LINECAP_ROUND, c.FT_STROKER_LINEJOIN_ROUND, 0);
        var view = rasterizer.outline.view(0);
        try check(c.FT_Stroker_ParseOutline(rasterizer.stroker, &view, 1));

        var point_count: c.FT_UInt = 0;
        var contour_count: c.FT_UInt = 0;
        try check(c.FT_Stroker_GetCounts(rasterizer.stroker, &point_count, &contour_count));
        const stroked = &rasterizer.stroked;
        try stroked.points.resize(gpa, point_count);
        try stroked.tags.resize(gpa, point_count);
        try stroked.contours.resize(gpa, contour_count);
        // `FT_Stroker_Export` appends to the outline and counts as it goes.
        var border = stroked.view(0);
        border.n_points = 0;
        border.n_contours = 0;
        c.FT_Stroker_Export(rasterizer.stroker, &border);
        try render(library, &border, bitmap);
    }
};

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

    /// Holds `outline` of a bitmap `height` pixels tall.
    fn set(list: *List, gpa: Allocator, outline: *const zui.icon.Outline, height: u16) Error!void {
        const count = outline.points.items.len;
        if (count > std.math.maxInt(c_ushort)) return error.OutlineNotRendered;
        try list.points.resize(gpa, count);
        try list.tags.resize(gpa, count);
        try list.contours.resize(gpa, outline.ends.items.len);
        const top: f32 = @floatFromInt(height);
        for (list.points.items, outline.points.items) |*to, from| {
            to.* = .{ .x = @intFromFloat(@round(from.x * 64)), .y = @intFromFloat(@round((top - from.y) * 64)) };
        }
        for (list.tags.items, outline.tags.items) |*to, from| to.* = switch (from) {
            .on => c.FT_CURVE_TAG_ON,
            .conic => c.FT_CURVE_TAG_CONIC,
            .cubic => c.FT_CURVE_TAG_CUBIC,
        };
        for (list.contours.items, outline.ends.items) |*to, end| to.* = @intCast(end - 1);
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

fn render(library: freetype.Library, outline: *c.FT_Outline, bitmap: Bitmap) Error!void {
    if (outline.n_points == 0) return;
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
    try check(c.FT_Outline_Get_Bitmap(library.handle, outline, &target));
}

fn check(code: c.FT_Error) Error!void {
    return switch (code) {
        c.FT_Err_Ok => {},
        c.FT_Err_Out_Of_Memory => error.OutOfMemory,
        else => error.OutlineNotRendered,
    };
}
