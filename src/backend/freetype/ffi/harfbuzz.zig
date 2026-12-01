//! HarfBuzz behind typed handles: a font file in memory, a font made from
//! it, and a buffer that shapes text. Only this directory names the
//! translated C, as std/dynamic_library.zig keeps `dlopen` behind `DlDynLib`.

const std = @import("std");
const c = @import("text_c");

/// A font file mapped into memory.
pub const Blob = struct {
    handle: *c.hb_blob_t,

    pub const OpenError = error{FileUnreadable};

    pub fn openFile(path: [:0]const u8) OpenError!Blob {
        return .{ .handle = c.hb_blob_create_from_file_or_fail(path.ptr) orelse return error.FileUnreadable };
    }

    /// A font file that is already in memory. `file` must outlive the blob
    /// and every font made from it. Asserts that it is shorter than 4 GiB.
    pub fn fixed(file: []const u8) error{OutOfMemory}!Blob {
        const len: c_uint = @intCast(file.len);
        return .{ .handle = c.hb_blob_create_or_fail(file.ptr, len, c.HB_MEMORY_MODE_READONLY, null, null) orelse return error.OutOfMemory };
    }

    pub fn close(blob: *Blob) void {
        c.hb_blob_destroy(blob.handle);
        blob.* = undefined;
    }

    /// The file's bytes, which live until `close`.
    pub fn bytes(blob: Blob) []const u8 {
        var len: c_uint = 0;
        const data: ?[*]const u8 = c.hb_blob_get_data(blob.handle, &len);
        return (data orelse return &.{})[0..len];
    }
};

/// One face of a font file, which maps characters to glyphs and measures
/// them.
pub const Font = struct {
    handle: *c.hb_font_t,

    pub const InitError = error{ OutOfMemory, UnsupportedFont };

    /// Makes a font from face `index` of the file in `blob`. The font keeps
    /// the file's bytes alive by itself. `instance` chooses a named
    /// instance of a variable font, counted from zero.
    pub fn init(blob: Blob, index: u32, instance: ?u32) InitError!Font {
        const face = c.hb_face_create(blob.handle, index);
        defer c.hb_face_destroy(face);
        // HarfBuzz reads only fonts in an OpenType container. Any other
        // file makes a face with no glyph.
        if (c.hb_face_get_glyph_count(face) == 0) return error.UnsupportedFont;

        const handle = c.hb_font_create(face) orelse return error.OutOfMemory;
        // On failure HarfBuzz hands out one shared font that ignores every
        // call.
        if (handle == c.hb_font_get_empty()) return error.OutOfMemory;
        if (instance) |named| c.hb_font_set_var_named_instance(handle, named);
        return .{ .handle = handle };
    }

    pub fn deinit(font: *Font) void {
        c.hb_font_destroy(font.handle);
        font.* = undefined;
    }

    /// Moves a variable font along the axis the font names `tag`, such as
    /// `wght`. Every other axis goes to its default, and a font without
    /// the axis stays as it is.
    pub fn setVariation(font: Font, tag: [4]u8, value: f32) void {
        const variation: c.hb_variation_t = .{ .tag = std.mem.readInt(u32, &tag, .big), .value = value };
        c.hb_font_set_variations(font.handle, &variation, 1);
    }

    /// Sets the font size, in sixty-fourths of a pixel. Positions and
    /// extents come back in the same unit.
    pub fn setSize(font: Font, size: u32) void {
        const scale = std.math.cast(c_int, size) orelse std.math.maxInt(c_int);
        c.hb_font_set_scale(font.handle, scale, scale);
    }

    /// The glyph the font maps `code_point` to, or null when it has none.
    pub fn glyph(font: Font, code_point: u21) ?u32 {
        var index: c.hb_codepoint_t = 0;
        if (c.hb_font_get_nominal_glyph(font.handle, code_point, &index) == 0) return null;
        return index;
    }

    /// Line metrics at the size set last. `descender` is below the
    /// baseline and negative.
    pub const Extents = struct {
        ascender: i32,
        descender: i32,
        line_gap: i32,
    };

    /// The metrics of a horizontal line. HarfBuzz makes them up from the
    /// size when the font has none.
    pub fn extents(font: Font) Extents {
        var result: c.hb_font_extents_t = .{};
        c.hb_font_get_extents_for_direction(font.handle, c.HB_DIRECTION_LTR, &result);
        return .{ .ascender = result.ascender, .descender = result.descender, .line_gap = result.line_gap };
    }
};

/// The way a line runs.
pub const Direction = enum {
    left_to_right,
    right_to_left,
};

/// One shaped glyph, laid out as `hb_glyph_info_t`. `codepoint` is the
/// glyph's index in the font, where 0 is the glyph a font shows for a
/// character it lacks, and `cluster` is the byte offset of the text the
/// glyph came from.
pub const Glyph = extern struct {
    codepoint: u32,
    mask: u32,
    cluster: u32,
    /// HarfBuzz's own.
    reserved: [2]u32,

    comptime {
        assertSameLayout(Glyph, c.hb_glyph_info_t, &.{ "codepoint", "mask", "cluster" });
    }
};

/// Where one shaped glyph goes, laid out as `hb_glyph_position_t`, with y
/// growing upward: its advance, and its offset from the pen.
pub const Position = extern struct {
    x_advance: i32,
    y_advance: i32,
    x_offset: i32,
    y_offset: i32,
    /// HarfBuzz's own.
    reserved: u32,

    comptime {
        assertSameLayout(Position, c.hb_glyph_position_t, &.{ "x_advance", "y_advance", "x_offset", "y_offset" });
    }
};

/// Fails to compile unless `Ours` has the size of `Theirs` and each named
/// field at the same offset, so that a slice of one reads as the other.
fn assertSameLayout(comptime Ours: type, comptime Theirs: type, comptime fields: []const []const u8) void {
    if (@sizeOf(Ours) != @sizeOf(Theirs)) @compileError(@typeName(Ours) ++ " differs in size from the C struct");
    for (fields) |field| {
        if (@offsetOf(Ours, field) != @offsetOf(Theirs, field)) @compileError(@typeName(Ours) ++ "." ++ field ++ " is not where C has it");
    }
}

/// Text on its way to becoming glyphs. A buffer keeps its memory, so
/// shaping with a warm one allocates nothing.
pub const Buffer = struct {
    handle: *c.hb_buffer_t,

    pub fn init() error{OutOfMemory}!Buffer {
        const handle = c.hb_buffer_create() orelse return error.OutOfMemory;
        // On failure HarfBuzz hands out one shared buffer that holds
        // nothing.
        if (handle == c.hb_buffer_get_empty()) return error.OutOfMemory;
        return .{ .handle = handle };
    }

    pub fn deinit(buffer: *Buffer) void {
        c.hb_buffer_destroy(buffer.handle);
        buffer.* = undefined;
    }

    /// Shapes `line[start..end]` with `font` at its size, replacing what
    /// the buffer held. The rest of `line` is context, and clusters are
    /// byte offsets into `line`. HarfBuzz guesses the script from the text,
    /// and the direction too when `forced` is null. Bytes that are not
    /// UTF-8 shape as the replacement character.
    pub fn shape(buffer: Buffer, font: Font, line: []const u8, start: usize, end: usize, forced: ?Direction) error{OutOfMemory}!void {
        std.debug.assert(start <= end);
        std.debug.assert(end <= line.len);
        c.hb_buffer_clear_contents(buffer.handle);
        c.hb_buffer_add_utf8(buffer.handle, line.ptr, @intCast(line.len), @intCast(start), @intCast(end - start));
        if (forced) |way| c.hb_buffer_set_direction(buffer.handle, switch (way) {
            .left_to_right => c.HB_DIRECTION_LTR,
            .right_to_left => c.HB_DIRECTION_RTL,
        });
        c.hb_buffer_guess_segment_properties(buffer.handle);
        c.hb_shape(font.handle, buffer.handle, null, 0);
        if (c.hb_buffer_allocation_successful(buffer.handle) == 0) return error.OutOfMemory;
    }

    /// The way the shaped text runs. Glyphs are in visual order, so their
    /// clusters fall when it runs right to left.
    pub fn direction(buffer: Buffer) Direction {
        return if (c.hb_buffer_get_direction(buffer.handle) == c.HB_DIRECTION_RTL) .right_to_left else .left_to_right;
    }

    /// The shaped glyphs, in visual order. They are the buffer's, and the
    /// next `shape` replaces them.
    pub fn glyphs(buffer: Buffer) []const Glyph {
        var len: c_uint = 0;
        const infos: ?[*]const c.hb_glyph_info_t = c.hb_buffer_get_glyph_infos(buffer.handle, &len);
        return @ptrCast((infos orelse return &.{})[0..len]);
    }

    /// One position for each of `glyphs`.
    pub fn positions(buffer: Buffer) []const Position {
        var len: c_uint = 0;
        const all: ?[*]const c.hb_glyph_position_t = c.hb_buffer_get_glyph_positions(buffer.handle, &len);
        return @ptrCast((all orelse return &.{})[0..len]);
    }
};
