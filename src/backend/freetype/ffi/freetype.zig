//! FreeType behind typed handles: a library, a face read from memory, and the
//! bitmap of one rendered glyph.

const std = @import("std");
const c = @import("text_c");

/// One FreeType instance. Close every face opened from it before it.
pub const Library = struct {
    handle: *c.struct_FT_LibraryRec_,

    pub const InitError = error{ OutOfMemory, FreeTypeUnavailable };

    pub fn init() InitError!Library {
        var handle: c.FT_Library = null;
        return switch (c.FT_Init_FreeType(&handle)) {
            c.FT_Err_Ok => .{ .handle = handle orelse return error.FreeTypeUnavailable },
            c.FT_Err_Out_Of_Memory => error.OutOfMemory,
            else => error.FreeTypeUnavailable,
        };
    }

    pub fn deinit(library: *Library) void {
        _ = c.FT_Done_FreeType(library.handle);
        library.* = undefined;
    }

    /// A module of FreeType that can darken stems. Each name is the
    /// module's own, as `freetype/ftdriver.h` gives it.
    pub const Module = enum {
        /// The auto-hinter, which hints every TrueType outline at the light
        /// target.
        autofitter,
        /// The Adobe engine of the CFF driver.
        cff,
        /// The Adobe engine of the Type 1 driver.
        type1,
        /// The Adobe engine of the CID-keyed Type 1 driver.
        t1cid,
    };

    /// How much a module darkens a stem of each width: four points, and
    /// straight lines between them. Every number is in thousandths of a
    /// pixel. As `darkening-parameters` in `freetype/ftdriver.h` asks, the
    /// widths grow, the amounts do not, no amount passes 500, and each line
    /// falls by less than its run.
    pub const Darkening = struct {
        points: [4]Point,

        pub const Point = struct { width: u16, amount: u16 };

        /// FreeType's own parameters, which a module starts with.
        pub const freetype: Darkening = .{ .points = .{
            .{ .width = 500, .amount = 400 },
            .{ .width = 1000, .amount = 275 },
            .{ .width = 1667, .amount = 275 },
            .{ .width = 2333, .amount = 0 },
        } };
    };

    pub const PropertyError = error{
        /// FreeType was built without the module.
        ModuleMissing,
        /// The module has no darkening, or refused the parameters.
        PropertyRejected,
    };

    /// Turns `module`'s stem darkening off for null, or on with
    /// `darkening`. Faces opened before keep what the module cached for
    /// them.
    pub fn setStemDarkening(library: Library, module: Module, darkening: ?Darkening) PropertyError!void {
        const name = @tagName(module);
        if (darkening) |parameters| {
            var values: [8]c.FT_Int = undefined;
            for (parameters.points, 0..) |point, i| {
                values[2 * i] = point.width;
                values[2 * i + 1] = point.amount;
            }
            try checkProperty(c.FT_Property_Set(library.handle, name, "darkening-parameters", &values));
        }
        const is_off: c.FT_Bool = @intFromBool(darkening == null);
        try checkProperty(c.FT_Property_Set(library.handle, name, "no-stem-darkening", &is_off));
    }

    /// How `module` darkens stems: null when it does not.
    pub fn getStemDarkening(library: Library, module: Module) PropertyError!?Darkening {
        const name = @tagName(module);
        var is_off: c.FT_Bool = 0;
        try checkProperty(c.FT_Property_Get(library.handle, name, "no-stem-darkening", &is_off));
        if (is_off != 0) return null;
        var values: [8]c.FT_Int = undefined;
        try checkProperty(c.FT_Property_Get(library.handle, name, "darkening-parameters", &values));
        var darkening: Darkening = undefined;
        for (&darkening.points, 0..) |*point, i| {
            point.* = .{
                .width = std.math.cast(u16, values[2 * i]) orelse return error.PropertyRejected,
                .amount = std.math.cast(u16, values[2 * i + 1]) orelse return error.PropertyRejected,
            };
        }
        return darkening;
    }

    fn checkProperty(code: c.FT_Error) PropertyError!void {
        return switch (code) {
            c.FT_Err_Ok => {},
            c.FT_Err_Missing_Module => error.ModuleMissing,
            else => error.PropertyRejected,
        };
    }

    pub const OpenError = error{ OutOfMemory, UnsupportedFont };

    /// Opens a face of the font file held in `bytes`, which must outlive
    /// the face. `index` is Fontconfig's: the face in the file in the lower
    /// sixteen bits, and above them a named instance of a variable font,
    /// counted from one.
    pub fn openFace(library: Library, bytes: []const u8, index: u32) OpenError!Face {
        var handle: c.FT_Face = null;
        const size = std.math.cast(c.FT_Long, bytes.len) orelse return error.UnsupportedFont;
        return switch (c.FT_New_Memory_Face(library.handle, bytes.ptr, size, index, &handle)) {
            c.FT_Err_Ok => .{ .handle = @as(?*c.struct_FT_FaceRec_, handle) orelse return error.UnsupportedFont },
            c.FT_Err_Out_Of_Memory => error.OutOfMemory,
            else => error.UnsupportedFont,
        };
    }
};

/// One face of a font file, which rasterizes its glyphs.
pub const Face = struct {
    handle: *c.struct_FT_FaceRec_,

    pub fn close(face: *Face) void {
        _ = c.FT_Done_Face(face.handle);
        face.* = undefined;
    }

    /// The OpenType font the face reads, as bytes the caller owns: the
    /// font that FreeType unwrapped from a file that compresses one, as
    /// WOFF and WOFF2 do, and the file itself for a font it read as it is.
    /// A face of a font that is no OpenType one has none.
    pub fn sfnt(face: Face, gpa: std.mem.Allocator) error{ OutOfMemory, UnsupportedFont }![]u8 {
        // A tag of 0 names the whole font, and no buffer asks its length.
        var length: c.FT_ULong = 0;
        if (c.FT_Load_Sfnt_Table(face.handle, 0, 0, null, &length) != c.FT_Err_Ok) return error.UnsupportedFont;
        const bytes = try gpa.alloc(u8, std.math.cast(usize, length) orelse return error.UnsupportedFont);
        errdefer gpa.free(bytes);
        if (c.FT_Load_Sfnt_Table(face.handle, 0, 0, bytes.ptr, &length) != c.FT_Err_Ok) return error.UnsupportedFont;
        return bytes;
    }

    /// Whether the face has outlines, which render at any size.
    pub fn isScalable(face: Face) bool {
        return (face.handle.face_flags & c.FT_FACE_FLAG_SCALABLE) != 0;
    }

    /// Whether the face has glyphs in color.
    pub fn hasColor(face: Face) bool {
        return (face.handle.face_flags & c.FT_FACE_FLAG_COLOR) != 0;
    }

    /// The number of sizes the face carries bitmaps for.
    pub fn strikeCount(face: Face) u32 {
        return @intCast(face.handle.num_fixed_sizes);
    }

    /// The size of one set of bitmaps, in sixty-fourths of a pixel.
    pub fn strikeSize(face: Face, strike: u32) u32 {
        std.safety.assert(strike < face.strikeCount());
        return std.math.cast(u32, face.handle.available_sizes[strike].y_ppem) orelse 0;
    }

    /// `FT_PARAM_TAG_STEM_DARKENING` of `freetype/ftparams.h`, a macro the
    /// translator leaves out: `FT_MAKE_TAG('d', 'a', 'r', 'k')`.
    const stem_darkening_tag: c.FT_ULong = std.mem.readInt(u32, "dark", .big);

    /// Turns the face's stem darkening off, or leaves it to what
    /// `Library.setStemDarkening` set for each module, which FreeType reads
    /// at each glyph it loads.
    pub fn setStemDarkening(face: Face, is_on: bool) error{PropertyRejected}!void {
        var is_darkened: c.FT_Bool = 0;
        var property: c.FT_Parameter = .{ .tag = stem_darkening_tag, .data = if (is_on) null else &is_darkened };
        if (c.FT_Face_Properties(face.handle, 1, &property) != c.FT_Err_Ok) return error.PropertyRejected;
    }

    pub const SizeError = error{ OutOfMemory, InvalidSize };

    /// Sets the size outlines render at, in sixty-fourths of a pixel.
    pub fn setSize(face: Face, size: u32) SizeError!void {
        const height = std.math.cast(c.FT_F26Dot6, size) orelse return error.InvalidSize;
        // At 72 dots an inch a point is a pixel.
        return switch (c.FT_Set_Char_Size(face.handle, 0, height, 72, 72)) {
            c.FT_Err_Ok => {},
            c.FT_Err_Out_Of_Memory => error.OutOfMemory,
            else => error.InvalidSize,
        };
    }

    /// Chooses one of the sizes the face carries bitmaps for.
    pub fn selectStrike(face: Face, strike: u32) SizeError!void {
        std.safety.assert(strike < face.strikeCount());
        return switch (c.FT_Select_Size(face.handle, @intCast(strike))) {
            c.FT_Err_Ok => {},
            c.FT_Err_Out_Of_Memory => error.OutOfMemory,
            else => error.InvalidSize,
        };
    }

    pub const VariationError = error{ OutOfMemory, AxisNotFound };

    /// One setting of a variable font's axis, such as `wght` at 600.
    pub const Variation = struct {
        tag: [4]u8,
        value: f32,
    };

    /// Moves a variable font along the axis the font names `tag`, such as
    /// `wght`. Every other axis goes to its default.
    pub fn setVariation(face: Face, tag: [4]u8, value: f32) VariationError!void {
        return face.setVariations(&.{.{ .tag = tag, .value = value }});
    }

    /// Moves a variable font along each axis `variations` names, and every
    /// other axis to its default. Fails when the font has none of them.
    pub fn setVariations(face: Face, variations: []const Variation) VariationError!void {
        var handle: [*c]c.FT_MM_Var = null;
        switch (c.FT_Get_MM_Var(face.handle, &handle)) {
            c.FT_Err_Ok => {},
            c.FT_Err_Out_Of_Memory => return error.OutOfMemory,
            // A font with no axes, or a FreeType built without them.
            else => return error.AxisNotFound,
        }
        const axes = @as(?*c.FT_MM_Var, handle) orelse return error.AxisNotFound;
        const slot: *c.struct_FT_GlyphSlotRec_ = face.handle.glyph;
        defer _ = c.FT_Done_MM_Var(slot.library, axes);

        // FreeType takes the axes in the font's order, as far as the last
        // one that leaves its default.
        var coordinates: [16]c.FT_Fixed = undefined;
        const count = @min(axes.num_axis, coordinates.len);
        var used: usize = 0;
        for (axes.axis[0..count], coordinates[0..count], 0..) |axis, *coordinate, index| {
            coordinate.* = axis.def;
            for (variations) |variation| {
                if (axis.tag != std.mem.readInt(u32, &variation.tag, .big)) continue;
                // Sixteen bits of fraction.
                coordinate.* = @round(variation.value * 65536);
                used = index + 1;
            }
        }
        if (used == 0) return error.AxisNotFound;
        return switch (c.FT_Set_Var_Design_Coordinates(face.handle, @intCast(used), &coordinates)) {
            c.FT_Err_Ok => {},
            c.FT_Err_Out_Of_Memory => error.OutOfMemory,
            else => error.AxisNotFound,
        };
    }

    pub const RenderOptions = struct {
        /// Shifts an outline right before it is rendered, in sixty-fourths
        /// of a pixel.
        offset_x: u8 = 0,
        /// Whether a bitmap the face carries for the size replaces the
        /// outline.
        embedded_bitmaps: bool = false,
        /// How much wider and taller an outline grows, in sixty-fourths of
        /// a pixel, half on each side, for a bold that the face lacks.
        embolden: i64 = 0,
        /// How far an outline leans right for each unit up, for a slant
        /// that the face lacks.
        slant: f32 = 0,
        /// Whether stem darkening is on at the size set last. The outline
        /// then keeps to the pixel columns of the plain one where it fits.
        is_darkened: bool = false,
    };

    pub const RenderError = error{ OutOfMemory, GlyphNotRendered };

    /// Renders `glyph` at the size set last. The bitmap is the face's, and
    /// the next `render` replaces it.
    pub fn render(face: Face, glyph: u32, options: RenderOptions) RenderError!Bitmap {
        // The light target hints along y only. An outline then keeps its
        // widths, so shifting it by a part of a pixel stays exact and it
        // agrees with advances that HarfBuzz reports unhinted.
        var flags: c.FT_Int32 = load_target_light | c.FT_LOAD_COLOR | c.FT_LOAD_NO_SVG;
        if (!options.embedded_bitmaps) flags |= c.FT_LOAD_NO_BITMAP;
        // Skia hints no glyph whose matrix leans, as a slant it makes up
        // does, since a hint along y would bend the slant.
        if (options.slant != 0) flags |= c.FT_LOAD_NO_HINTING;
        const plain: ?Plain = if (options.is_darkened) .load(face, glyph) else null;
        try check(c.FT_Load_Glyph(face.handle, glyph, flags));

        const slot: *c.struct_FT_GlyphSlotRec_ = face.handle.glyph;
        if (slot.format == c.FT_GLYPH_FORMAT_OUTLINE) {
            // Slanted about the baseline, then widened, as Skia makes up a
            // style and a weight for WebKit. FreeType grows an outline to
            // the right and up, and Skia strokes it, which grows it half
            // as far on every side, so it moves back by half.
            if (options.slant != 0) {
                var matrix: c.FT_Matrix = .{ .xx = 0x10000, .xy = @round(options.slant * 0x10000), .yx = 0, .yy = 0x10000 };
                c.FT_Outline_Transform(&slot.outline, &matrix);
            }
            var offset_y: c.FT_Pos = 0;
            var offset_x: c.FT_Pos = options.offset_x;
            if (plain) |*found| offset_x -= found.excess(&slot.outline, options.offset_x, face.handle.size.*.metrics.x_scale);
            if (options.embolden != 0) {
                const strength: c.FT_Pos = @intCast(options.embolden);
                try check(c.FT_Outline_EmboldenXY(&slot.outline, strength, strength));
                offset_x -= @divTrunc(strength, 2);
                offset_y -= @divTrunc(strength, 2);
            }
            c.FT_Outline_Translate(&slot.outline, offset_x, offset_y);
        }
        if (slot.format != c.FT_GLYPH_FORMAT_BITMAP) try check(c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL));

        const bitmap = &slot.bitmap;
        const format: Bitmap.Format = switch (bitmap.pixel_mode) {
            c.FT_PIXEL_MODE_MONO => .mono,
            c.FT_PIXEL_MODE_GRAY => .gray,
            c.FT_PIXEL_MODE_BGRA => .bgra,
            else => return error.GlyphNotRendered,
        };
        // FreeType renders rows from the top down, which a pitch above zero
        // says.
        const stride = std.math.cast(usize, bitmap.pitch) orelse return error.GlyphNotRendered;
        const height: usize = bitmap.rows;
        return .{
            .width = bitmap.width,
            .height = bitmap.rows,
            .left = slot.bitmap_left,
            .top = slot.bitmap_top,
            .format = format,
            .stride = stride,
            .bytes = if (bitmap.buffer == null) &.{} else bitmap.buffer[0 .. stride * height],
        };
    }

    /// The outline of a glyph as the font has it, against which `render`
    /// measures the one that the auto-hinter darkened. FreeType tells no
    /// caller by how much it darkens a glyph.
    const Plain = struct {
        /// How many points the outline has.
        len: usize,
        /// Where each of the first points stands from the left, in units
        /// of the font.
        xs: [capacity]c.FT_Pos,
        /// How far `FT_Outline_EmboldenXY` by `strength` moves each to the
        /// right.
        moves: [capacity]c.FT_Pos,
        /// In units of the font.
        strength: c.FT_Pos,

        /// Enough of the points to tell a growth by.
        const capacity = 128;

        /// Null for a glyph with no outline.
        fn load(face: Face, glyph: u32) ?Plain {
            if (c.FT_Load_Glyph(face.handle, glyph, c.FT_LOAD_NO_SCALE) != c.FT_Err_Ok) return null;
            const slot: *c.struct_FT_GlyphSlotRec_ = face.handle.glyph;
            if (slot.format != c.FT_GLYPH_FORMAT_OUTLINE) return null;
            const outline = &slot.outline;
            var plain: Plain = .{
                .len = @intCast(outline.n_points),
                .xs = undefined,
                .moves = undefined,
                // About as much as FreeType darkens at small sizes, since a
                // corner moves less than in proportion when it moves far.
                .strength = @divTrunc(face.handle.units_per_EM, 32),
            };
            const count = @min(plain.len, capacity);
            for (outline.points, plain.xs[0..count]) |point, *x| x.* = point.x;
            if (c.FT_Outline_EmboldenXY(outline, plain.strength, 0) != c.FT_Err_Ok) return null;
            for (outline.points, plain.xs[0..count], plain.moves[0..count]) |point, x, *move| move.* = point.x - x;
            return plain;
        }

        /// How far to move `darkened` to the left, once it stands at
        /// `offset`, for it to end in the pixel column where the plain
        /// outline ends, or as far as its own left edge stays in its column.
        /// The auto-hinter darkens a stem on its right side alone.
        fn excess(plain: *const Plain, darkened: *const c.FT_Outline, offset: c.FT_Pos, x_scale: c.FT_Fixed) c.FT_Pos {
            const grown = plain.growth(darkened, x_scale);
            if (grown == 0) return 0;
            var box: c.FT_BBox = undefined;
            c.FT_Outline_Get_CBox(darkened, &box);
            const left = box.xMin + offset;
            const right = box.xMax + offset;
            // The end of the last column that the plain outline is in.
            const end = std.mem.alignForward(i64, right - grown, 64);
            return std.math.clamp(right - end, 0, @mod(left, 64));
        }

        /// How much wider `darkened` is, the same glyph at a scale of
        /// `x_scale`, in sixty-fourths of a pixel. Zero for one whose points
        /// moved in another way: the driver of CFF grows a stem on both
        /// sides, and the auto-hinter puts the stems of a Han glyph on whole
        /// pixels.
        fn growth(plain: *const Plain, darkened: *const c.FT_Outline, x_scale: c.FT_Fixed) c.FT_Pos {
            if (darkened.n_points != plain.len) return 0;
            const count = @min(plain.len, capacity);
            const scale = @as(f32, @floatFromInt(x_scale)) / 0x10000;
            var moved: f32 = 0;
            var expected: f32 = 0;
            for (darkened.points, plain.xs[0..count], plain.moves[0..count]) |point, x, move| {
                moved += @as(f32, @floatFromInt(point.x)) - @as(f32, @floatFromInt(x)) * scale;
                expected += @floatFromInt(move);
            }
            if (expected <= 0 or moved <= 0) return 0;
            const ratio = moved / expected;
            var error_sum: f32 = 0;
            for (darkened.points, plain.xs[0..count], plain.moves[0..count]) |point, x, move| {
                error_sum += @abs(@as(f32, @floatFromInt(point.x)) - @as(f32, @floatFromInt(x)) * scale - ratio * @as(f32, @floatFromInt(move)));
            }
            // FreeType rounds each point to a sixty-fourth.
            if (error_sum > @as(f32, @floatFromInt(count))) return 0;
            return @round(ratio * @as(f32, @floatFromInt(plain.strength)));
        }
    };

    fn check(code: c.FT_Error) RenderError!void {
        return switch (code) {
            c.FT_Err_Ok => {},
            c.FT_Err_Out_Of_Memory => error.OutOfMemory,
            else => error.GlyphNotRendered,
        };
    }

    /// What `FT_LOAD_TARGET_LIGHT` expands to. The macro does not survive
    /// translation.
    const load_target_light: c.FT_Int32 = c.FT_RENDER_MODE_LIGHT << 16;
};

/// The pixels of one rendered glyph.
pub const Bitmap = struct {
    width: u32,
    height: u32,
    /// From the glyph's origin right to the bitmap's left edge, in pixels.
    left: i32,
    /// From the baseline up to the bitmap's top edge, in pixels.
    top: i32,
    format: Format,
    /// The number of bytes from one row to the next.
    stride: usize,
    bytes: []const u8,

    pub const Format = enum {
        /// One bit a pixel, the leftmost in the high bit of a byte.
        mono,
        /// One byte of coverage a pixel.
        gray,
        /// Four bytes a pixel: blue, green, red, alpha. The colors are
        /// already multiplied by alpha.
        bgra,
    };

    /// The bytes of row `y`, counted from the top.
    pub fn row(bitmap: Bitmap, y: usize) []const u8 {
        std.safety.assert(y < bitmap.height);
        return bitmap.bytes[y * bitmap.stride ..][0..bitmap.stride];
    }
};
