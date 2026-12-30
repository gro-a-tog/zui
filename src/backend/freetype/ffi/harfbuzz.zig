//! HarfBuzz behind typed handles: a font file in memory, a font made from it,
//! and a buffer that shapes text.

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

    /// How many faces the file holds: one for a lone font, and each of a
    /// collection's. HarfBuzz gives a lone font's face for any index.
    pub fn faceCount(blob: Blob) u32 {
        return c.hb_face_count(blob.handle);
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
        font.setVariations(&.{.of(tag, value)});
    }

    /// One setting of a variable font's axis, laid out as `hb_variation_t`.
    pub const Variation = extern struct {
        tag: u32,
        value: f32,

        comptime {
            assertSameLayout(Variation, c.hb_variation_t, &.{ "tag", "value" });
        }

        pub fn of(tag: [4]u8, value: f32) Variation {
            return .{ .tag = std.mem.readInt(u32, &tag, .big), .value = value };
        }
    };

    /// Moves a variable font along each axis `variations` names, to the
    /// nearest value the axis has, and every other axis to its value in the
    /// font's named instance or to its default. The last of two settings of
    /// one axis wins.
    pub fn setVariations(font: Font, variations: []const Variation) void {
        c.hb_font_set_variations(font.handle, @ptrCast(variations.ptr), @intCast(variations.len));
    }

    /// How far the font's variations move the metric that `MVAR` names `tag`,
    /// such as `undo` for the underline's offset, in the units of its em.
    pub fn metricVariation(font: Font, tag: [4]u8) f32 {
        return c.hb_ot_metrics_get_variation(font.handle, std.mem.readInt(u32, &tag, .big));
    }

    /// The range of a variable font's axis.
    pub const Axis = struct {
        min: f32,
        default: f32,
        max: f32,
    };

    /// The range of the axis the font names `tag`, or null for a font
    /// without it.
    pub fn axis(font: Font, tag: [4]u8) ?Axis {
        var info: c.hb_ot_var_axis_info_t = undefined;
        if (c.hb_ot_var_find_axis_info(c.hb_font_get_face(font.handle), std.mem.readInt(u32, &tag, .big), &info) == 0) return null;
        return .{ .min = info.min_value, .default = info.default_value, .max = info.max_value };
    }

    /// What the font says of its own style, by the tags of
    /// `hb_style_tag_t`: `wght` for its weight from 1 to 1000, `wdth` for
    /// its width in percent, `ital` as 1 for an italic, and `slnt` for an
    /// oblique's angle, counterclockwise.
    pub fn style(font: Font, tag: [4]u8) f32 {
        return c.hb_style_get_value(font.handle, std.mem.readInt(u32, &tag, .big));
    }

    /// Writes into `buffer` the font's family name in English, the
    /// typographic one where the font has it, as UTF-8, and returns what it
    /// wrote, which is empty for a font that names no family. A name longer
    /// than `buffer` is cut.
    pub fn familyName(font: Font, buffer: []u8) []const u8 {
        const face = c.hb_font_get_face(font.handle);
        for ([_]c.hb_ot_name_id_t{ c.HB_OT_NAME_ID_TYPOGRAPHIC_FAMILY, c.HB_OT_NAME_ID_FONT_FAMILY }) |id| {
            var len: c_uint = @intCast(buffer.len);
            // No language asks HarfBuzz for the English name.
            const total = c.hb_ot_name_get_utf8(face, id, null, &len, buffer.ptr);
            if (total != 0) return buffer[0..len];
        }
        return buffer[0..0];
    }

    /// How many colors each palette of the font has, or 0 for a font with no
    /// palette.
    pub fn paletteLen(font: Font) u32 {
        return c.hb_ot_color_palette_get_colors(c.hb_font_get_face(font.handle), 0, 0, null, null);
    }

    /// Writes the colors of the palette at `index` into `out`, each as red,
    /// green, blue and alpha, and returns false for a font without it. Asserts
    /// that `out` has room for `paletteLen` colors.
    pub fn palette(font: Font, index: u32, out: [][4]u8) bool {
        const face = c.hb_font_get_face(font.handle);
        if (index >= c.hb_ot_color_palette_get_count(face)) return false;
        for (out, 0..) |*color, at| {
            var len: c_uint = 1;
            var value: c.hb_color_t = 0;
            _ = c.hb_ot_color_palette_get_colors(face, index, @intCast(at), &len, &value);
            std.safety.assert(len == 1);
            color.* = .{ c.hb_color_get_red(value), c.hb_color_get_green(value), c.hb_color_get_blue(value), c.hb_color_get_alpha(value) };
        }
        return true;
    }

    /// What a palette is marked as readable on.
    pub const Background = enum { light, dark };

    /// The first palette the font marks for text on `background`, or null when
    /// it marks none.
    pub fn paletteFor(font: Font, background: Background) ?u32 {
        const face = c.hb_font_get_face(font.handle);
        const flag: c_uint = switch (background) {
            .light => c.HB_OT_COLOR_PALETTE_FLAG_USABLE_WITH_LIGHT_BACKGROUND,
            .dark => c.HB_OT_COLOR_PALETTE_FLAG_USABLE_WITH_DARK_BACKGROUND,
        };
        for (0..c.hb_ot_color_palette_get_count(face)) |index| {
            if (c.hb_ot_color_palette_get_flags(face, @intCast(index)) & flag != 0) return @intCast(index);
        }
        return null;
    }

    /// Whether glyph `index` is made of layers that all draw in the color of
    /// the text, which `COLR` names by the index 0xFFFF.
    pub fn isInTextColor(font: Font, index: u32) bool {
        const face = c.hb_font_get_face(font.handle);
        var layers: [16]c.hb_ot_color_layer_t = undefined;
        var at: c_uint = 0;
        while (true) {
            var len: c_uint = layers.len;
            const total = c.hb_ot_color_glyph_get_layers(face, index, at, &len, &layers);
            for (layers[0..len]) |layer| if (layer.color_index != 0xffff) return false;
            at += len;
            if (len == 0 or at >= total) return total != 0;
        }
    }

    /// Whether the font's substitutions offer the feature `tag` in any
    /// script.
    pub fn hasSubstitution(font: Font, tag: [4]u8) bool {
        const face = c.hb_font_get_face(font.handle);
        var index: c_uint = 0;
        return c.hb_ot_layout_table_find_feature(face, c.HB_OT_TAG_GSUB, std.mem.readInt(u32, &tag, .big), &index) != 0;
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

    /// The horizontal advance of glyph `index` at the size set last, with
    /// the font's variations.
    pub fn advance(font: Font, index: u32) i32 {
        return c.hb_font_get_glyph_h_advance(font.handle, index);
    }

    /// The advance of glyph `index` down a vertical line at the size set
    /// last, with the font's variations.
    pub fn verticalAdvance(font: Font, index: u32) i32 {
        return -c.hb_font_get_glyph_v_advance(font.handle, index);
    }

    /// A baseline that a font's `BASE` table may give.
    pub const Baseline = enum(c.hb_ot_layout_baseline_tag_t) {
        roman = c.HB_OT_LAYOUT_BASELINE_TAG_ROMAN,
        hanging = c.HB_OT_LAYOUT_BASELINE_TAG_HANGING,
        math = c.HB_OT_LAYOUT_BASELINE_TAG_MATH,
        ideographic_under = c.HB_OT_LAYOUT_BASELINE_TAG_IDEO_EMBOX_BOTTOM_OR_LEFT,
        ideographic_over = c.HB_OT_LAYOUT_BASELINE_TAG_IDEO_EMBOX_TOP_OR_RIGHT,
    };

    /// The script whose baselines are read, in place of which HarfBuzz takes the
    /// table's default for a font that does not list it.
    const baseline_script = c.HB_TAG('l', 'a', 't', 'n');
    const baseline_language = c.HB_TAG('d', 'f', 'l', 't');

    /// How far above the zero of the glyphs the font's `BASE` table puts
    /// `which` in a horizontal line, at the size set last, or null for a font that
    /// does not say.
    pub fn baseline(font: Font, which: Baseline) ?i32 {
        var height: c.hb_position_t = 0;
        if (c.hb_ot_layout_get_baseline(font.handle, @backingInt(which), c.HB_DIRECTION_LTR, baseline_script, baseline_language, &height) == 0) return null;
        return height;
    }

    /// `baseline`, or what HarfBuzz works out from the font's glyphs and its other
    /// metrics for one that does not say.
    pub fn workedBaseline(font: Font, which: Baseline) i32 {
        var height: c.hb_position_t = 0;
        c.hb_ot_layout_get_baseline_with_fallback(font.handle, @backingInt(which), c.HB_DIRECTION_LTR, baseline_script, baseline_language, &height);
        return height;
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

/// One OpenType feature to turn on or off as a run is shaped, laid out as
/// `hb_feature_t`: over the whole run when `start` is 0 and `end` the
/// largest value.
pub const Feature = extern struct {
    tag: u32,
    value: u32,
    start: c_uint = 0,
    end: c_uint = std.math.maxInt(c_uint),

    comptime {
        assertSameLayout(Feature, c.hb_feature_t, &.{ "tag", "value", "start", "end" });
    }

    /// The feature `tag` at `value` over the whole run.
    pub fn of(tag: [4]u8, value: u32) Feature {
        return .{ .tag = std.mem.readInt(u32, &tag, .big), .value = value };
    }
};

/// A language as HarfBuzz holds one, which picks the OpenType language system
/// a font's features are looked up in, as `locl` needs. HarfBuzz interns each
/// language for the life of the process, so making one again allocates nothing.
pub const Language = struct {
    handle: c.hb_language_t,

    /// No language, for which shaping takes the one HarfBuzz guesses.
    pub const none: Language = .{ .handle = null };

    /// The language of `tag`, a tag of BCP 47 such as `zh-Hant-HK`. HarfBuzz
    /// maps it to a language system as it shapes.
    pub fn of(code: []const u8) Language {
        if (code.len == 0) return .none;
        return .{ .handle = c.hb_language_from_string(code.ptr, @intCast(code.len)) };
    }

    /// A language that stands for the OpenType language system `system`
    /// itself, such as `TRK `, as css-fonts-4's `font-language-override`
    /// names one, by `hb_ot_tag_to_language`.
    pub fn ofSystem(system: [4]u8) Language {
        return .{ .handle = c.hb_ot_tag_to_language(std.mem.readInt(u32, &system, .big)) };
    }

    pub fn isNone(language: Language) bool {
        return language.handle == null;
    }
};

/// The way a line runs. The two that run along the height take the font's
/// vertical metrics and its forms for vertical text.
pub const Direction = enum {
    left_to_right,
    right_to_left,
    top_to_bottom,
    bottom_to_top,

    pub fn isVertical(direction: Direction) bool {
        return switch (direction) {
            .left_to_right, .right_to_left => false,
            .top_to_bottom, .bottom_to_top => true,
        };
    }

    /// Whether the glyphs come in the opposite order of the text.
    pub fn isBackward(direction: Direction) bool {
        return switch (direction) {
            .left_to_right, .top_to_bottom => false,
            .right_to_left, .bottom_to_top => true,
        };
    }
};

/// A script of Unicode (UAX #24), by its ISO 15924 tag.
pub const Script = enum(u32) {
    _,

    /// The script of `code_point`, or null for a character that takes the
    /// script of the text around it. Kana, Hangul and Bopomofo count as Han,
    /// which one word sets beside them.
    pub fn of(code_point: u21) ?Script {
        return switch (c.hb_unicode_script(c.hb_unicode_funcs_get_default(), code_point)) {
            c.HB_SCRIPT_COMMON, c.HB_SCRIPT_INHERITED, c.HB_SCRIPT_UNKNOWN => null,
            c.HB_SCRIPT_HIRAGANA, c.HB_SCRIPT_KATAKANA, c.HB_SCRIPT_HANGUL, c.HB_SCRIPT_BOPOMOFO => @fromBackingInt(c.HB_SCRIPT_HAN),
            else => |script| @fromBackingInt(script),
        };
    }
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
    /// the direction too when `forced` is null, and the language from the
    /// process's locale. Bytes that are not UTF-8 shape as the replacement
    /// character.
    pub fn shape(buffer: Buffer, font: Font, line: []const u8, start: usize, end: usize, forced: ?Direction) error{OutOfMemory}!void {
        return buffer.shapeWith(font, line, start, end, forced, .none, &.{}, true);
    }

    /// Shapes as `shape` does, in `language` unless it is none, with each of
    /// `features` turned on or off over the font's own. A no-break space is
    /// drawn and kerned as a space where `has_no_break_space` says that the
    /// text may hold one.
    pub fn shapeWith(buffer: Buffer, font: Font, line: []const u8, start: usize, end: usize, forced: ?Direction, language: Language, features: []const Feature, has_no_break_space: bool) error{OutOfMemory}!void {
        std.safety.assert(start <= end);
        std.safety.assert(end <= line.len);
        c.hb_buffer_clear_contents(buffer.handle);
        c.hb_buffer_add_utf8(buffer.handle, line.ptr, @intCast(line.len), @intCast(start), @intCast(end - start));
        if (has_no_break_space) buffer.replaceNoBreakSpaces();
        if (forced) |way| c.hb_buffer_set_direction(buffer.handle, switch (way) {
            .left_to_right => c.HB_DIRECTION_LTR,
            .right_to_left => c.HB_DIRECTION_RTL,
            .top_to_bottom => c.HB_DIRECTION_TTB,
            .bottom_to_top => c.HB_DIRECTION_BTT,
        });
        // Set before the guess, which takes a language only where none is.
        if (language.handle != null) c.hb_buffer_set_language(buffer.handle, language.handle);
        c.hb_buffer_guess_segment_properties(buffer.handle);
        const settings: [*c]const c.hb_feature_t = if (features.len == 0) null else @ptrCast(features.ptr);
        const is_down = if (forced) |way| way == .top_to_bottom or way == .bottom_to_top else false;
        if (is_down) {
            buffer.shapeDown(font, settings, @intCast(features.len));
        } else {
            c.hb_shape(font.handle, buffer.handle, settings, @intCast(features.len));
        }
        if (c.hb_buffer_allocation_successful(buffer.handle) == 0) return error.OutOfMemory;
    }

    /// `hb_shape` for text that runs down. HarfBuzz 12 keeps the vertical origin
    /// of a glyph as it was at the size first asked for, so every such text is
    /// shaped at one size and its positions brought to the font's.
    noinline fn shapeDown(buffer: Buffer, font: Font, settings: [*c]const c.hb_feature_t, len: c_uint) void {
        var size: c_int = 0;
        c.hb_font_get_scale(font.handle, &size, null);
        const units: c_int = @intCast(c.hb_face_get_upem(c.hb_font_get_face(font.handle)));
        const held = units * 4096;
        c.hb_font_set_scale(font.handle, held, held);
        c.hb_shape(font.handle, buffer.handle, settings, len);
        c.hb_font_set_scale(font.handle, size, size);

        var count: c_uint = 0;
        const all: ?[*]c.hb_glyph_position_t = c.hb_buffer_get_glyph_positions(buffer.handle, &count);
        for ((all orelse return)[0..count]) |*position| {
            inline for (.{ "x_advance", "y_advance", "x_offset", "y_offset" }) |field| {
                const value = &@field(position, field);
                value.* = @intCast(@divFloor(@as(i64, value.*) * size + @divTrunc(held, 2), held));
            }
        }
    }

    /// Gives each no-break space of the text added the glyph of a space, which
    /// alone a font may kern. One that a mark stands on stays, since it holds
    /// the place of a letter there and a space does not.
    noinline fn replaceNoBreakSpaces(buffer: Buffer) void {
        var len: c_uint = 0;
        const all: ?[*]c.hb_glyph_info_t = c.hb_buffer_get_glyph_infos(buffer.handle, &len);
        const infos = (all orelse return)[0..len];
        for (infos, 1..) |*info, next| {
            if (info.codepoint != 0xa0) continue;
            if (next < infos.len and isMark(infos[next].codepoint)) continue;
            info.codepoint = ' ';
        }
    }

    fn isMark(code_point: u32) bool {
        return switch (c.hb_unicode_general_category(c.hb_unicode_funcs_get_default(), code_point)) {
            c.HB_UNICODE_GENERAL_CATEGORY_SPACING_MARK, c.HB_UNICODE_GENERAL_CATEGORY_ENCLOSING_MARK, c.HB_UNICODE_GENERAL_CATEGORY_NON_SPACING_MARK => true,
            else => false,
        };
    }

    /// The way the shaped text runs. Glyphs are in visual order, so their
    /// clusters fall when it runs right to left or bottom to top.
    pub fn direction(buffer: Buffer) Direction {
        return switch (c.hb_buffer_get_direction(buffer.handle)) {
            c.HB_DIRECTION_RTL => .right_to_left,
            c.HB_DIRECTION_TTB => .top_to_bottom,
            c.HB_DIRECTION_BTT => .bottom_to_top,
            else => .left_to_right,
        };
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
