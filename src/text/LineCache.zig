//! Shaped lines, kept between frames and found by one hash of their bytes,
//! font, size and line height, or with no hash through the `text.LineRef` an
//! earlier lookup returned. An evicted line's slot changes its generation, so
//! an old reference misses. When the lines hold more bytes than the budget,
//! the ones used longest ago go first.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const text = @import("../text.zig");
const trace = @import("../trace.zig");
const bidi = @import("bidi.zig");
const utf8 = @import("../edit/utf8.zig");
const vertical = @import("vertical.zig");
const TextAlign = @import("../layout/inline.zig").TextAlign;
const wrap = @import("wrap.zig");
const LineCache = @This();

slots: std.ArrayList(Line) = .empty,
/// From a key's hash to the slot of its line.
index: Index = .empty,
/// The line used last, and the line used longest ago.
newest: u32 = none,
oldest: u32 = none,
/// The first slot with no line. The rest follow through `older`.
free: u32 = none,
/// The bytes the lines hold.
bytes: usize = 0,
/// The bytes the lines may hold before the ones used longest ago go.
budget: usize,
/// How many entries `index` lost since it was last rehashed.
removed: u32 = 0,

const none: u32 = std.math.maxInt(u32);

const Index = std.hash_map.Custom(u64, u32, HashContext, std.hash_map.default_max_load_percentage);

/// The keys are hashes already.
const HashContext = struct {
    pub fn hash(_: HashContext, key: u64) u64 {
        return key;
    }

    pub fn eql(_: HashContext, a: u64, b: u64) bool {
        return a == b;
    }
};

/// What a line is found by, besides its bytes.
pub const Key = struct {
    hash: u64,
    font: text.Font,
    /// The font size, as `text.GlyphKey.sizeFromPixels` gives it.
    size: u32,
    /// The distance from one baseline to the next, in the units of `size`,
    /// or `font_line_height` for the font's own.
    line_height: u32,
    /// The length of the text in bytes.
    len: u32,
    /// How UAX #9 reads the text: the bits of the `bidi.Properties` of a
    /// text, or a hash of the levels a paragraph gave a stretch of its
    /// text, and 0 for text that is all left to right either way.
    reading: u64,

    /// One pass over the bytes. The font, the size, the line height and the
    /// reading seed it.
    pub fn init(bytes: []const u8, font: text.Font, size: u32, line_height: u32, reading: u64) Key {
        const face = (@as(u64, @backingInt(font.family)) << 32) | size;
        const look = (@as(u64, line_height) << 9) | (@as(u64, @backingInt(font.weight)) << 1) | @intFromBool(font.italic);
        return .{
            .hash = std.hash.Wyhash.hash(face ^ (look *% 0x9e3779b97f4a7c15) ^ reading, bytes),
            .font = font,
            .size = size,
            .line_height = line_height,
            .len = @intCast(bytes.len),
            .reading = reading,
        };
    }

    pub fn eql(a: Key, b: Key) bool {
        return a.hash == b.hash and a.len == b.len and a.size == b.size and a.line_height == b.line_height and
            a.reading == b.reading and std.meta.eql(a.font, b.font);
    }
};

/// The line height of a `Key` whose rows are as far apart as the font's
/// metrics put them.
pub const font_line_height = 0;

/// The line height of a `Key` for a stretch of a paragraph's text, which
/// `System.item` shapes with the places a line may break that the
/// paragraph found. Its rows are as far apart as the font's metrics put
/// them, and no text's key has it, since a text finds its own breaks.
pub const paragraph_item = std.math.maxInt(u32);

/// The line height of a `Key` for one run of a text as the stack shaped it,
/// before a spacing moved its glyphs, which `System.shapeKept` keeps.
pub const unspaced_run = std.math.maxInt(u32) - 1;

/// One shaped text. Lengths are in device pixels.
pub const Line = struct {
    key: Key,
    generation: u32,
    /// The lines used just after and just before this one.
    newer: u32,
    older: u32,
    /// What this line adds to `LineCache.bytes`.
    bytes: usize,

    /// The bytes that were shaped.
    text: []u8,
    /// Every glyph on one long line, in the order of the text, run by run.
    /// A glyph of a run that reads right to left stands at its pen less the
    /// offset the stack gave it, so that mirroring the run's room, as
    /// `placeRow` does, puts it where the stack put it.
    glyphs: []text.ShapedGlyph,
    /// The embedding level of each glyph, by UAX #9, or nothing when every
    /// level is 0 and the glyphs are in visual order already.
    levels: []bidi.Level,
    /// The level of the paragraph: odd for text that reads right to left,
    /// whose rows stand at the right of the widest one.
    base_level: bidi.Level,
    /// Where the line may be cut. The last one is the end of the text.
    breaks: []wrap.Break,
    /// How its rows choose among `breaks`, which the wrapping that shaped
    /// it gives.
    breaking: wrap.Breaking = .{},
    /// Room for the most rows the line can have. The first `row_count` are
    /// the rows for `limit` and `rule`.
    rows: []wrap.Row,
    row_count: u32,
    /// The width the rows were cut for. Infinity leaves each line whole.
    limit: f32,
    /// What the rows were cut with besides the limit.
    rule: wrap.Cut,
    standing: Standing = .start,
    /// Whether the line is one text's alone, under a key that no other finds, so
    /// that `cutAs` may file rows a clamp cut under the text's own rule. The
    /// system sets it after `insert`.
    is_own: bool = false,
    /// Whether its breaks hold only the mandatory ones, as a sheet's `nowrap`
    /// leaves them, so that a text a sheet stops or starts wrapping finds the line
    /// that holds its breaks. The system sets it after `insert`.
    is_nowrap: bool = false,
    /// Whether the stack drew part of the text in a face other than the
    /// one asked for, whose ascent and descent its metrics hold too.
    has_fallback: bool = false,
    /// The top of each row that `cutAround` cut, from the top of the first row's
    /// band, in device pixels, with room for one a break. A pointer with no
    /// length, as the room is as long as `breaks`, so the line stays 256 bytes.
    tops: ?[*]f32 = null,
    /// What makes only the rows that a fallback face draws in taller, for a
    /// line of `line-height: normal` that the stack drew partly in faces
    /// other than the font's. Null for every other line, whose rows are all
    /// `line_height` apart.
    tall: ?*Tall = null,
    /// The size of the rows for `limit` and `rule`.
    wrapped: geometry.Size,
    /// The size with no row cut by wrapping.
    whole: geometry.Size,
    /// The least limit that cuts no row.
    content_width: f32,
    /// The width of the ellipsis of the line's font at its size, once
    /// `System` shaped it. A cut that asks for an ellipsis needs it. The
    /// glyphs stay with `System`, which alone draws them.
    ellipsis_width: ?f32,
    /// The width of the hyphen that ends the line's rows at a soft hyphen or a
    /// break by the patterns, in the line's font at its size, and which of the
    /// system's hyphens it is: its index plus one, or 0 for none. A hyphen may be
    /// no width wide, as `hyphenate-character: ""` is.
    hyphen_width: f32 = 0,
    hyphen_mark: u16 = 0,
    /// Which of the system's strings of `text-overflow` the rows show in place
    /// of an ellipsis, and `ellipsis_width` measures: its index plus one, or 0.
    string_mark: u16 = 0,

    /// The distance from one baseline to the next.
    line_height: f32,
    /// The distance from the top of a row to its baseline.
    baseline: f32,

    /// The glyph records for the rows, relative to the top-left corner of
    /// the first row, in logical pixels. Empty until the line is first
    /// painted, then room for at least one record for each glyph. The first
    /// `record_count` are in use.
    records: []scene.Record,
    record_count: u32,
    /// The scale the records were made for, or 0 when the rows changed since.
    records_scale: f32,
    /// The generation of the atlas the records point into.
    records_generation: u32,
    /// The corner the records were made for, relative to the device pixel
    /// a text's box stands on.
    records_corner: Corner = .{},

    /// Where the rows stand.
    pub const Standing = enum(u8) {
        /// At the left, or at the right of the widest in text that reads right
        /// to left.
        start,
        /// Where `alignRows` put each, so that a row's `x` is its pen less how
        /// far into the box it starts.
        aligned,
        /// Each in the band `cutAround` gave it, with its `x` as `aligned` has
        /// it and its top in `tops`.
        around,
    };

    /// Whether this is the line of these bytes in this font at this size,
    /// with rows this far apart, read this way.
    pub fn isFor(line: *const Line, bytes: []const u8, font: text.Font, size: u32, line_height: u32, reading: u64) bool {
        return line.key.size == size and line.key.line_height == line_height and line.key.reading == reading and
            std.meta.eql(line.key.font, font) and std.mem.eql(u8, line.text, bytes);
    }

    /// Whether the paragraph reads right to left.
    pub fn isRightToLeft(line: *const Line) bool {
        return line.base_level & 1 == 1;
    }

    /// How far right of the left of the rows `row` starts: at the left in
    /// text that reads left to right, and so that it ends where the widest
    /// row ends in text that reads right to left, or where `cutAround` or
    /// `alignRows` put it.
    pub fn rowOffset(line: *const Line, row: wrap.Row) f32 {
        if (line.standing != .start) return line.movedLeft(row);
        return if (line.isRightToLeft()) line.wrapped.w - row.width else 0;
    }

    /// How far right of the left of the rows a row that `cutAround` or
    /// `alignRows` moved starts, since the row's `x` is its pen less that.
    fn movedLeft(line: *const Line, row: wrap.Row) f32 {
        return line.rowPen(row) - row.x;
    }

    /// The pen on the line where `row` starts. A row that `cutAround` or
    /// `alignRows` moved keeps its pen less how far it stands from the left in
    /// its `x`, so its pen comes from the break it starts at.
    fn rowPen(line: *const Line, row: wrap.Row) f32 {
        if (line.standing == .start) return row.x;
        if (row.first == 0) return 0;
        const found = std.sort.binarySearch(wrap.Break, line.breaks, row.first, orderBreak) orelse return row.x;
        return line.breaks[found].x;
    }

    fn orderBreak(glyph: u32, b: wrap.Break) std.math.Order {
        return std.math.order(glyph, b.glyph);
    }

    /// Fills `xs` with where each glyph of `row` stands from the left of the rows,
    /// once the row is in visual order by rules L1 and L2 of UAX #9, with `levels`
    /// and `advances` as scratch. `ellipsis_width` is the width of the ellipsis
    /// that ends the row, or 0. Asserts that the line has levels. In text that
    /// reads right to left, the hanging white space goes past the row's start, on
    /// the left, and the ellipsis stands first. A hyphen stands where the ellipsis
    /// would, or where `hyphenWithin` says.
    pub fn placeRow(line: *const Line, row: wrap.Row, ellipsis_width: f32, levels: []bidi.Level, xs: []f32, advances: []f32) void {
        const glyphs = line.glyphs[row.first..row.end];
        const pen = line.rowPen(row);
        var right: f32 = 0;
        for (glyphs, xs, advances) |glyph, *x, *advance| {
            x.* = glyph.x - pen;
            advance.* = glyph.advance;
            right = @max(right, x.* + advance.*);
        }
        var mark_width = ellipsis_width;
        const broken = if (row.hyphen) line.brokenAgainst(row) else null;
        if (broken) |g| {
            advances[g] += mark_width;
            for (xs[g + 1 ..]) |*x| x.* += mark_width;
            right += mark_width;
            mark_width = 0;
        }
        const shaped = line.levels[row.first..row.end];
        lineLevels(line.text, glyphs, shaped, line.base_level, levels);
        reorderRow(glyphs, pen, shaped, levels, xs, advances);
        if (broken) |g| if (!line.isRightToLeft()) {
            xs[g] += ellipsis_width;
        };
        var shift = line.rowOffset(row);
        if (line.isRightToLeft()) shift += mark_width - @max(0, right - (row.width - mark_width));
        if (shift == 0) return;
        for (xs) |*x| x.* += shift;
    }

    /// The last glyph of `row`, counted from its first, where the row ends in a
    /// hyphen and the word that the hyphen breaks reads against the line. The
    /// hyphen is a letter of that word, and stands after it and not at the line's
    /// edge (css-text-4 §5.3).
    noinline fn brokenAgainst(line: *const Line, row: wrap.Row) ?u32 {
        if (line.levels.len == 0 or row.ellipsis != .none) return null;
        var end = row.end;
        while (end > row.first and std.mem.startsWith(u8, line.text[line.glyphs[end - 1].cluster..], wrap.soft_hyphen)) end -= 1;
        if (end == row.first) return null;
        const is_right_to_left = line.levels[end - 1] & 1 == 1;
        return if (is_right_to_left != line.isRightToLeft()) end - 1 - row.first else null;
    }

    /// Where the pen of a hyphen `width` wide stands that ends `row` beside a word
    /// that reads against the line, whose glyphs `placeRow` put at `xs`, or null
    /// where the hyphen stands at the row's end.
    pub fn hyphenWithin(line: *const Line, row: wrap.Row, width: f32, xs: []const f32) ?f32 {
        const g = line.brokenAgainst(row) orelse return null;
        const glyphs = line.glyphs[row.first..row.end];
        var pen = line.rowPen(row);
        for (glyphs[0..g]) |glyph| pen += glyph.advance;
        const offset = glyphs[g].x - pen;
        return if (line.isRightToLeft()) xs[g] - offset + glyphs[g].advance else xs[g] + offset - width;
    }

    /// Fills `xs` as `placeRow` does for a row that shows an ellipsis
    /// `ellipsis_width` wide at its start or middle, and returns where the
    /// ellipsis stands. Glyphs it leaves out get no place. Each side of the
    /// ellipsis is in visual order on its own, the kept start on the side the row
    /// reads from. Asserts that the row keeps its end. Out of line, as few rows
    /// leave out their start.
    pub noinline fn placeElided(line: *const Line, row: wrap.Row, ellipsis_width: f32, levels: []bidi.Level, xs: []f32, advances: []f32) f32 {
        assert(row.keepsEnd());
        const head_len = row.headEnd() - row.first;
        const tail_first = row.tailStart() - row.first;
        const glyphs = line.glyphs[row.first..row.end];
        const pen = line.rowPen(row);
        var head_width: f32 = 0;
        for (glyphs[0..head_len]) |glyph| head_width += glyph.advance;
        var tail_pen = pen;
        for (glyphs[0..tail_first]) |glyph| tail_pen += glyph.advance;
        const tail_width = row.width - ellipsis_width - head_width;
        const offset = line.rowOffset(row);
        const is_right_to_left = line.isRightToLeft();
        _ = line.placePart(row.first, row.first + head_len, pen, levels, xs, advances);
        const tail_right = line.placePart(row.first + tail_first, row.end, tail_pen, levels[tail_first..], xs[tail_first..], advances[tail_first..]);
        const head_at = offset + if (is_right_to_left) tail_width + ellipsis_width else 0;
        const tail_at = offset + if (is_right_to_left) -@max(0, tail_right - tail_width) else head_width + ellipsis_width;
        for (xs[0..head_len]) |*x| x.* += head_at;
        for (xs[tail_first..]) |*x| x.* += tail_at;
        return offset + if (is_right_to_left) tail_width else head_width;
    }

    /// Fills `xs` with where each of the line's glyphs from `first` up to
    /// `end` stands from the left of them once they are in visual order on
    /// their own, as `placeRow` does for a row whose pen is `pen`, and
    /// returns where the rightmost of them ends.
    fn placePart(line: *const Line, first: u32, end: u32, pen: f32, levels: []bidi.Level, xs: []f32, advances: []f32) f32 {
        const glyphs = line.glyphs[first..end];
        const len = end - first;
        var right: f32 = 0;
        for (glyphs, xs[0..len], advances[0..len]) |glyph, *x, *advance| {
            x.* = glyph.x - pen;
            advance.* = glyph.advance;
            right = @max(right, x.* + advance.*);
        }
        if (line.levels.len == 0) return right;
        const shaped = line.levels[first..end];
        lineLevels(line.text, glyphs, shaped, line.base_level, levels[0..len]);
        reorderRow(glyphs, pen, shaped, levels[0..len], xs[0..len], advances[0..len]);
        return right;
    }

    /// The rows for the last limit asked.
    pub fn rowSlice(line: *const Line) []const wrap.Row {
        return line.rows[0..line.row_count];
    }

    /// The limit to cut the rows at for a width to wrap to. Every width that holds
    /// the whole content gives the same limit, so rows and records outlive a
    /// change of width that moves nothing. A width up to `wrap.snap` short counts
    /// as whole, since layout's snapping can make a box that much narrower than
    /// its text.
    pub fn limitFor(line: *const Line, width: ?f32) f32 {
        const limit = width orelse return std.math.inf(f32);
        return if (limit + wrap.snap > line.content_width) std.math.inf(f32) else limit;
    }

    /// Cuts the rows for a box `width` wide, or of no width when it is
    /// null, by `rule`, unless they are cut so already. Asserts that a rule
    /// with an ellipsis finds the line's ellipsis shaped.
    pub fn cut(line: *Line, width: ?f32, rule: wrap.Cut) void {
        const limit = if (rule.isWidthBound()) line.limitFor(width) else std.math.inf(f32);
        if (limit == line.limit and std.meta.eql(rule, line.rule)) return;
        line.recut(limit, rule);
    }

    /// Has each row reach at least `above` its baseline and `below` it, in
    /// device pixels, and cuts the line again where that makes the rows taller.
    pub fn reach(line: *Line, above: f32, below: f32) void {
        if (line.tall) |tall| {
            const half = tall.gap / 2;
            tall.ascent = @max(tall.ascent, above - half);
            tall.descent = @max(tall.descent, below - half);
        }
        const under = @max(line.line_height - line.baseline, below);
        line.baseline = @max(line.baseline, above);
        line.line_height = line.baseline + under;
        line.recut(std.math.inf(f32), .{});
        line.whole = line.wrapped;
    }

    /// The rows of a line whose rows may end in its hyphen, cut for
    /// `limit` and ended in the hyphen where a soft hyphen or a break by
    /// the patterns ends them. Out of line, as few lines show a hyphen,
    /// so that `recut` keeps nothing for it across a call.
    noinline fn hyphenatedRows(line: *const Line, limit: f32) []wrap.Row {
        const all_rows = wrap.cutRows(line.breaks, limit, line.breaking, line.hyphen_width, line.rows);
        wrap.markHyphens(line.text, line.glyphs, line.breaks, all_rows, line.hyphen_width);
        return all_rows;
    }

    /// Cuts the rows for `limit` by `rule`. Kept apart from `cut`, whose
    /// check runs for every text in every frame and is all a warm frame
    /// needs.
    noinline fn recut(line: *Line, limit: f32, rule: wrap.Cut) void {
        const wrap_limit = if (rule.wrap) limit else std.math.inf(f32);
        // A line with no hyphen has no break by the patterns either.
        const all_rows = if (line.hyphen_mark != 0) line.hyphenatedRows(wrap_limit) else wrap.cutRows(line.breaks, wrap_limit, line.breaking, 0, line.rows);
        const ellipsis_width = if (rule.ellipsis != .none) line.ellipsis_width.? else 0;
        const cut_rows = wrap.truncate(line.text, line.glyphs, all_rows, limit, rule, ellipsis_width);
        line.row_count = @intCast(cut_rows.len);
        line.limit = limit;
        line.rule = rule;
        line.wrapped = line.sizeOf(cut_rows);
        // Rows that read right to left and may show an ellipsis end at the right of
        // their limit, as a line box is its block's width (css-text-3 §7.1), so the
        // room an ellipsis leaves goes at their left.
        if (rule.ellipsis != .none and line.isRightToLeft() and !std.math.isInf(limit)) line.wrapped.w = @max(line.wrapped.w, limit);
        line.records_scale = 0;
        line.standing = .start;
    }

    /// Stands each row where `text_align` puts it in a box `width` device pixels
    /// wide. A row wider than the box keeps to the box's start edge
    /// (css-text-3 §6.1), and so does each where `text_align` opens room inside
    /// a row. The rows stand until the next cut that changes them. Only for a
    /// line whose key holds the alignment, and rows that `cutAround` cut, which
    /// it aligned, stay.
    pub fn alignRows(line: *Line, width: f32, text_align: TextAlign) void {
        if (line.standing == .around) return;
        const is_right_to_left = line.isRightToLeft();
        for (line.rows[0..line.row_count]) |*row| {
            const x = line.rowPen(row.*) - leftOf(text_align, width - row.width, is_right_to_left);
            if (x == row.x) continue;
            row.x = x;
            line.records_scale = 0;
        }
        line.standing = .aligned;
    }

    /// Cuts the rows for a box `width` device pixels wide by `rule`, which a clamp
    /// laid over `asked`, and files them under `asked`, so that a `cut` by `asked`
    /// at that width finds them. Only for a line no other text shares.
    pub fn cutAs(line: *Line, width: f32, rule: wrap.Cut, asked: wrap.Cut) void {
        line.recut(if (rule.isWidthBound()) line.limitFor(width) else std.math.inf(f32), rule);
        line.fileUnder(width, asked);
    }

    /// Files the rows as they stand under `asked` for a box `width` device
    /// pixels wide, as `cutAs` does.
    pub fn fileUnder(line: *Line, width: f32, asked: wrap.Cut) void {
        line.limit = if (asked.isWidthBound()) line.limitFor(width) else std.math.inf(f32);
        line.rule = asked;
    }

    /// Has the next `cut` cut the rows again whatever it asks, after a
    /// `cutAround` whose rows no other text should find.
    pub fn forgetCut(line: *Line) void {
        line.limit = std.math.nan(f32);
    }

    /// How far below the top of the first row's band the top of row `index`
    /// stands: a line height a row, or where `cutAround` or a taller fallback face
    /// put it.
    pub fn rowTop(line: *const Line, index: usize) f32 {
        if (line.standing == .around) return line.tops.?[index];
        if (line.tall) |tall| return tall.marks[index];
        return line.line_height * @as(f32, @floatFromInt(index));
    }

    /// How far below the top of the first row's band the baseline of row
    /// `index` stands: `baseline` below the row's top, or where the faces
    /// on the row put it in a line whose rows a fallback face makes taller.
    pub fn rowBaseline(line: *const Line, index: usize) f32 {
        if (line.standing == .around) return line.baseline + line.tops.?[index];
        if (line.tall) |tall| return tall.marks[tall.marks.len / 2 + index];
        return line.baseline + line.line_height * @as(f32, @floatFromInt(index));
    }

    /// `rowBaseline` of the row mirrored about its middle, as the flow has a row
    /// whose ascenders point to the block's end.
    pub fn flippedBaseline(line: *const Line, index: usize) f32 {
        const top = line.rowTop(index);
        const bottom = if (line.standing == .around or line.tall == null)
            top + line.line_height
        else if (index + 1 < line.row_count) line.rowTop(index + 1) else line.wrapped.h;
        return top + bottom - line.rowBaseline(index);
    }

    /// The size of the text cut by `rule` for a box `width` wide, or of no
    /// width when it is null. The width keeps its fraction, as CSS keeps
    /// the sum of a text's advances, and `limitFor` lets a box that snapping
    /// made narrower hold the rows it was measured for.
    pub fn measure(line: *Line, width: ?f32, rule: wrap.Cut) geometry.Size {
        if (rule.max_rows == wrap.Cut.unlimited and
            (!rule.isWidthBound() or std.math.isInf(line.limitFor(width)))) return line.whole;
        line.cut(width, rule);
        return line.wrapped;
    }

    /// How many records the rows need: one for each glyph they hold,
    /// `ellipsis_len` for each ellipsis and `hyphen_len` for each hyphen.
    pub fn recordsNeeded(line: *const Line, ellipsis_len: usize, hyphen_len: usize) usize {
        var needed: usize = 0;
        for (line.rowSlice()) |row| {
            needed += row.end - row.first;
            if (row.ellipsis != .none) needed += ellipsis_len;
            if (row.hyphen) needed += hyphen_len;
        }
        return needed;
    }

    fn sizeOf(line: *const Line, of: []const wrap.Row) geometry.Size {
        var width: f32 = 0;
        for (of) |row| width = @max(width, row.width);
        if (line.tall) |tall| return .{ .w = width, .h = tall.mark(of) };
        return .{ .w = width, .h = line.line_height * @as(f32, @floatFromInt(of.len)) };
    }
};

/// The size of a `Line` on a 64-bit target. The cache finds a line's slot
/// with one shift at 256 bytes, and with a multiply of two instructions at
/// most other sizes, which every text pays for each slot it reads: at 264
/// bytes the benchmark's grid of labels cost 0.9% more a frame.
const line_size = 256;

comptime {
    if (@sizeOf(usize) == 8 and @sizeOf(Line) != line_size) @compileError(std.fmt.comptimePrint(
        "LineCache.Line is {d} bytes, and line_size in src/text/LineCache.zig records {d}. Put what few lines need behind a pointer, as `tall` is. If the size must change, keep it a power of two, set line_size to {d} in the commit that changes it, and say why in its message.",
        .{ @sizeOf(Line), line_size, @sizeOf(Line) },
    ));
}

/// How far the corner of a text's box stood from the device pixel layout put
/// it on, each part from -0.5 to 0.5, in device pixels. A line's records are
/// made for one corner, since a glyph lands where its own screen place rounds
/// to, as WebKit (`TextBoxPainter::textOriginFromPaintRect`) and Skia
/// (`SkGlyphPositionRoundingSpec::HalfAxisSampleFreq`) round. An `f16` part
/// holds a 64th of a pixel, WebKit's `LayoutUnit`, exactly, in four bytes.
pub const Corner = bitpack struct(u32) {
    x: f16 = 0,
    y: f16 = 0,

    /// The corner whose parts are `parts`, across and then down, which
    /// layout rounds together and stores as one integer.
    pub fn fromParts(parts: @Vector(2, f16)) Corner {
        return @bitCast(parts);
    }

    /// Whether `a` and `b` hold the same bits, so that records made for
    /// one serve the other. One compare of four bytes, which every emit of
    /// a line makes.
    pub fn eql(a: Corner, b: Corner) bool {
        return @as(u32, @bitCast(a)) == @as(u32, @bitCast(b));
    }

    /// The corner in device pixels, with a part that is no number, as an
    /// edge at infinity leaves, read as none.
    pub fn offset(corner: Corner) geometry.Point {
        const x: f32 = corner.x;
        const y: f32 = corner.y;
        return .{ .x = if (std.math.isNan(x)) 0 else x, .y = if (std.math.isNan(y)) 0 else y };
    }
};

/// What a line of `line-height: normal` drawn partly in fallback faces keeps,
/// so that only the rows those faces draw in grow, as WebKitGTK builds each
/// line box from the fonts on it (CSS 2.2 §10.8, css-inline-3 §4.2). The
/// line's `line_height` and `baseline` still hold every face. Lengths are in
/// device pixels.
pub const Tall = struct {
    /// The font's own ascent and descent, rounded, which a row that holds
    /// no stretch of `fallbacks` keeps.
    ascent: f32,
    descent: f32,
    /// The font's line gap, rounded, which every row keeps, and how much of
    /// it goes above the text.
    gap: f32,
    above: f32,
    /// Each stretch of glyphs drawn in another face, in the order of the
    /// glyphs.
    fallbacks: []Fallback,
    /// The top of each row of the last cut below the top of the first,
    /// then the baseline of each below the same top: room for two for
    /// each break.
    marks: []f32,

    /// Notes the top and the baseline of each of `rows` in `marks`, and
    /// returns how tall they are. A row grows for each stretch that has a
    /// glyph on it. Out of line, as few lines draw in a fallback face.
    noinline fn mark(tall: *const Tall, rows: []const wrap.Row) f32 {
        const half = tall.marks.len / 2;
        var top: f32 = 0;
        var next: usize = 0;
        for (rows, 0..) |row, i| {
            var ascent = tall.ascent;
            var descent = tall.descent;
            while (next < tall.fallbacks.len and tall.fallbacks[next].end <= row.first) next += 1;
            for (tall.fallbacks[next..]) |fallback| {
                if (fallback.first >= row.end) break;
                ascent = @max(ascent, fallback.ascent);
                descent = @max(descent, fallback.descent);
            }
            tall.marks[i] = top;
            tall.marks[half + i] = top + tall.above + ascent;
            top += ascent + descent + tall.gap;
        }
        return top;
    }
};

/// A stretch of a line's glyphs that the stack drew in a face other than
/// the font's, with the ascent and the descent that a row holding it
/// takes: the larger of the face's and the font's, each with half its own
/// line gap, less half the font's gap, as `System` grows a line, rounded.
pub const Fallback = struct {
    first: u32,
    end: u32,
    ascent: f32,
    descent: f32,
};

/// What `LineCache.growRows` takes for a line of `line-height: normal`
/// that the stack drew partly in faces other than the font's.
pub const Faces = struct {
    /// The metrics of the font alone.
    own: text.Metrics,
    /// Whether they are from a central baseline.
    is_central: bool = false,
    /// Each stretch drawn in another face, in the order of the glyphs.
    fallbacks: []const Fallback,
};

/// The room one row of a text has beside the floats around it: how far
/// right of the left of the rows it starts, and how long it may be, in
/// device pixels, and whether a float stands beside it, which a row with
/// no room for its content moves down past.
pub const Band = struct {
    left: f32,
    width: f32,
    has_beside: bool,
};

/// `wrap.rows` with each row cut no longer than the band `around` gives it, as
/// CSS 2.2 §9.5 shortens a line box beside a float, breaking only at mandatory
/// breaks where `rule.wrap` is false. A row whose first unbreakable piece is
/// wider than its band moves down past the floats beside it until it fits or
/// none is left. A row that does not wrap stays beside the float where
/// `is_nowrap` says that its block does not wrap, or where it ends in an
/// ellipsis, as browsers keep it. Writes each row's top to `tops` and leaves
/// each row's `x` at its pen.
///
/// `around` declares `band(top, bottom) Band` and `below(top, bottom) ?f32`,
/// where the first float beside that stretch ends. Asserts what `wrap.rows`
/// asserts, and that `tops` holds a top for each break.
fn rowsAround(breaks: []const wrap.Break, rule: wrap.Cut, is_nowrap: bool, line_height: f32, around: anytype, out: []wrap.Row, tops: []f32) []wrap.Row {
    assert(breaks[breaks.len - 1].mandatory);
    assert(out.len >= breaks.len);
    assert(tops.len >= breaks.len);
    var row: usize = 0;
    var first: u32 = 0;
    var x: f32 = 0;
    var top: f32 = 0;
    var band: Band = around.band(top, top + line_height);
    var candidate: ?wrap.Break = null;
    const moves = rule.wrap or (rule.ellipsis == .none and !is_nowrap);
    for (breaks) |b| {
        if (!rule.wrap and !b.mandatory) continue;
        if (candidate) |cut| {
            if (b.content_end - x > band.width + wrap.tolerance) {
                out[row] = .{ .first = first, .end = cut.glyph, .x = x, .width = @max(0, cut.content_end - x) };
                tops[row] = top;
                row += 1;
                first = cut.glyph;
                x = cut.x;
                candidate = null;
                top += line_height;
                band = around.band(top, top + line_height);
            }
        }
        if (moves and candidate == null) {
            while (band.has_beside and b.content_end - x > band.width + wrap.tolerance) {
                top = around.below(top, top + line_height) orelse break;
                band = around.band(top, top + line_height);
            }
        }
        if (b.mandatory) {
            out[row] = .{ .first = first, .end = b.glyph, .x = x, .width = b.x - x };
            tops[row] = top;
            row += 1;
            first = b.glyph;
            x = b.x;
            candidate = null;
            top += line_height;
            band = around.band(top, top + line_height);
        } else {
            candidate = b;
        }
    }
    return out[0..row];
}

/// What a text stack made of one text.
pub const Shaped = struct {
    glyphs: []const text.ShapedGlyph,
    /// From `wrap.place`, one call for each segment.
    breaks: []const wrap.Break,
    /// Of the font the text asked for, at its size.
    metrics: text.Metrics,
    /// Whether they are from a central baseline.
    is_central: bool = false,
    /// The level of each glyph, or nothing when all are 0.
    levels: []const bidi.Level = &.{},
    base_level: bidi.Level = 0,
    /// How its rows choose among `breaks`.
    breaking: wrap.Breaking = .{},
};

/// Rule L1 of UAX #9 for the glyphs of one row: copies `glyph_levels` to
/// `out`, with the paragraph's level for the white space and the isolate
/// controls at the row's end, and for each segment separator with the white
/// space before it. A glyph's class is that of the first character of its
/// cluster in `bytes`.
pub fn lineLevels(bytes: []const u8, glyphs: []const text.ShapedGlyph, glyph_levels: []const bidi.Level, paragraph: bidi.Level, out: []bidi.Level) void {
    @memcpy(out, glyph_levels);
    var is_trailing = true;
    var i = glyphs.len;
    while (i > 0) {
        i -= 1;
        const cluster = glyphs[i].cluster;
        const class: bidi.Class = if (cluster < bytes.len) bidi.classOf(utf8.decodeFirst(bytes[cluster..]).value) else .whitespace;
        switch (class) {
            .segment_separator, .paragraph_separator => {
                out[i] = paragraph;
                is_trailing = true;
            },
            .whitespace, .boundary_neutral, .left_to_right_isolate, .right_to_left_isolate, .first_strong_isolate, .pop_directional_isolate => {
                if (is_trailing) out[i] = paragraph;
            },
            else => is_trailing = false,
        }
    }
}

/// Rule L2 of UAX #9 for the glyphs of one row, in place: moves `xs` to where
/// each glyph stands once the row is in visual order by `levels`. `pen` is the
/// pen of the line's first glyph, and `shaped` the level each glyph was shaped
/// at. Each stretch turns within the room of its glyphs' pens, and each glyph
/// then takes its offset back, as WebKit draws a kerned first letter of a
/// right-to-left line.
pub fn reorderRow(glyphs: []const text.ShapedGlyph, pen: f32, shaped: []const bidi.Level, levels: []const bidi.Level, xs: []f32, advances: []const f32) void {
    assert(glyphs.len == xs.len);
    assert(shaped.len == xs.len);
    var pen_at = pen;
    for (glyphs, xs) |glyph, *x| {
        x.* -= glyph.x - pen_at;
        pen_at += glyph.advance;
    }
    bidi.reorderSpans(levels, xs, advances);
    pen_at = pen;
    for (glyphs, shaped, xs) |glyph, level, *x| {
        const offset = glyph.x - pen_at;
        x.* += if (level & 1 == 1) -offset else offset;
        pen_at += glyph.advance;
    }
}

pub fn init(budget: usize) LineCache {
    return .{ .budget = budget };
}

pub fn deinit(cache: *LineCache, gpa: Allocator) void {
    var slot = cache.newest;
    while (slot != none) {
        const line = &cache.slots.items[slot];
        slot = line.older;
        release(gpa, line);
    }
    cache.slots.deinit(gpa);
    cache.index.deinit(gpa);
    cache.* = undefined;
}

/// How many lines the cache holds.
pub fn count(cache: *const LineCache) usize {
    return cache.index.count();
}

/// Evicts every line, which a window needs when a font may now find another
/// face. The cache keeps its room, and a reference to a line it held is to no
/// line.
pub fn clearRetainingCapacity(cache: *LineCache, gpa: Allocator) void {
    cache.shrinkRetainingCapacity(gpa, 0);
}

/// Evicts all but the `new_len` lines used last.
pub fn shrinkRetainingCapacity(cache: *LineCache, gpa: Allocator, new_len: usize) void {
    while (cache.count() > new_len) cache.evict(gpa, cache.oldest);
}

/// Evicts each line for which `keepsFn` returns false.
pub fn retain(
    cache: *LineCache,
    gpa: Allocator,
    context: anytype,
    comptime keepsFn: fn (@TypeOf(context), line: *const Line) bool,
) void {
    var next = cache.oldest;
    while (next != none) {
        const slot = next;
        const line = &cache.slots.items[slot];
        next = line.newer;
        if (!keepsFn(context, line)) cache.evict(gpa, slot);
    }
}

/// Whether `ref` is to a line the cache still holds. It marks nothing as
/// used.
pub fn isLive(cache: *const LineCache, ref: text.LineRef) bool {
    return ref.index < cache.slots.items.len and cache.slots.items[ref.index].generation == ref.generation;
}

/// Marks a line as used now. Returns false when `ref` is to no line or to an
/// evicted one.
pub fn touch(cache: *LineCache, ref: text.LineRef) bool {
    if (!cache.isLive(ref)) return false;
    if (cache.newest != ref.index) {
        cache.unlink(ref.index);
        cache.linkNewest(ref.index);
    }
    return true;
}

/// Finds the line of `bytes`, whose key is `key`, and marks it as used now.
pub fn find(cache: *LineCache, key: Key, bytes: []const u8) ?text.LineRef {
    const slot = cache.index.get(key.hash) orelse return null;
    const line = &cache.slots.items[slot];
    if (!line.key.eql(key) or !std.mem.eql(u8, line.text, bytes)) return null;
    const ref: text.LineRef = .{ .index = slot, .generation = line.generation };
    const is_live = cache.touch(ref);
    assert(is_live);
    return ref;
}

/// The line `ref` is to. Asserts that the line was not evicted: a reference
/// is good from the `touch`, `find` or `insert` that proved it until the next
/// `insert`.
pub fn at(cache: *LineCache, ref: text.LineRef) *Line {
    const line = &cache.slots.items[ref.index];
    assert(line.generation == ref.generation);
    return line;
}

/// Keeps a copy of a text and what it shaped to as the line used last, then
/// evicts the lines used longest ago while the cache is over its budget. The
/// new line stays whatever its size.
///
/// Asserts that `shaped` has the break that ends the text.
pub fn insert(cache: *LineCache, gpa: Allocator, key: Key, bytes: []const u8, shaped: Shaped) Allocator.Error!text.LineRef {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "shaped line" });
    defer zone.end();
    zone.value(bytes.len);
    assert(shaped.breaks[shaped.breaks.len - 1].mandatory);

    try cache.index.ensureUnusedCapacity(gpa, 1);
    if (cache.free == none) try cache.slots.ensureUnusedCapacity(gpa, 1);
    const parts: Parts = try .init(gpa, shaped.breaks.len, shaped.glyphs.len, shaped.levels.len, bytes.len);
    errdefer comptime unreachable;
    @memcpy(parts.breaks, shaped.breaks);
    @memcpy(parts.glyphs, shaped.glyphs);
    @memcpy(parts.levels, shaped.levels);
    @memcpy(parts.text, bytes);

    const slot = cache.free;
    const line = if (slot != none) reused: {
        const line = &cache.slots.items[slot];
        cache.free = line.older;
        break :reused line;
    } else added: {
        const line = cache.slots.addOneAssumeCapacity();
        line.generation = 1;
        break :added line;
    };
    const index: u32 = if (slot != none) slot else @intCast(cache.slots.items.len - 1);

    const ascent = vertical.rounded(shaped.metrics.ascent, shaped.is_central);
    const descent = vertical.rounded(shaped.metrics.descent, shaped.is_central);
    // A line height the key states keeps its fraction, as WebKit keeps
    // 17.5 for 1.25 at 14 pixels, so that rows start where its lines do and
    // paint rounds each baseline.
    const is_normal = key.line_height == font_line_height or key.line_height == paragraph_item;
    const line_height = if (is_normal)
        ascent + descent + @round(shaped.metrics.line_gap)
    else
        @as(f32, @floatFromInt(key.line_height)) / 64;
    const leading = line_height - ascent - descent;
    line.* = .{
        .key = key,
        .generation = line.generation,
        .newer = none,
        .older = none,
        .bytes = @sizeOf(Line) + @sizeOf(u32) * parts.len(),
        .text = parts.text,
        .glyphs = parts.glyphs,
        .levels = parts.levels,
        .base_level = shaped.base_level,
        .breaks = parts.breaks,
        .breaking = shaped.breaking,
        .rows = parts.rows,
        .row_count = 0,
        .limit = std.math.nan(f32),
        .rule = .{},
        .wrapped = .{},
        .whole = .{},
        .content_width = contentWidth(parts.breaks),
        .ellipsis_width = null,
        .line_height = line_height,
        // Half of what the line has beyond the ascent and the descent goes
        // above the text, as it does in a line box, unrounded as WebKit's
        // inline layout keeps it: an odd leading puts the baseline on a
        // half pixel, which paint rounds down the line. The odd pixel of a
        // font's line gap goes below.
        .baseline = (if (is_normal) vertical.halfGap(leading, shaped.is_central) else leading / 2) + ascent,
        .records = &.{},
        .record_count = 0,
        .records_scale = 0,
        .records_generation = 0,
    };
    line.cut(null, .{});
    line.whole = line.wrapped;

    const indexed = cache.index.getOrPutAssumeCapacity(key.hash);
    if (!indexed.found_existing) indexed.value_ptr.* = index else {
        // Two texts with one hash share an entry, and the later one takes it.
        cache.evict(gpa, indexed.value_ptr.*);
        cache.index.putAssumeCapacityNoClobber(key.hash, index);
    }
    cache.linkNewest(index);
    cache.bytes += line.bytes;
    while (cache.bytes > cache.budget and cache.oldest != index) cache.evict(gpa, cache.oldest);
    return .{ .index = index, .generation = line.generation };
}

/// Has only the rows of `line` that hold a stretch of `faces` grow, for a line
/// of `line-height: normal` drawn partly in other faces: keeps the stretches
/// beside the line and cuts it again. The bytes count against the budget from
/// the next `insert`. Asserts that the line keeps no stretches yet.
pub fn growRows(cache: *LineCache, gpa: Allocator, line: *Line, faces: Faces) Allocator.Error!void {
    assert(line.tall == null);
    const tall = try createTall(gpa, faces, line.breaks.len);
    line.tall = tall;
    line.bytes += tallBytes(tall);
    cache.bytes += tallBytes(tall);
    line.recut(std.math.inf(f32), .{});
    line.whole = line.wrapped;
}

/// Gives a line the room for at least `needed` records, and for no fewer
/// than one for each glyph, so that most cuts fit the first room. The
/// records are made again after this. The bytes count against the budget
/// from the next `insert`.
pub fn reserveRecords(cache: *LineCache, gpa: Allocator, line: *Line, needed: usize) Allocator.Error!void {
    if (line.records.len >= needed) return;
    const records = try gpa.alloc(scene.Record, @max(needed, line.glyphs.len));
    const old_bytes = @sizeOf(scene.Record) * line.records.len;
    const bytes = @sizeOf(scene.Record) * records.len;
    gpa.free(line.records);
    line.records = records;
    line.record_count = 0;
    line.records_scale = 0;
    line.bytes += bytes - old_bytes;
    cache.bytes += bytes - old_bytes;
}

/// Cuts the rows of `line` for a box `width` wide by `rule`, as `Line.cut`
/// does, but each in the band `around` gives it beside the floats, by
/// `rowsAround`. A row stands in its band as `around.text_align` asks, an
/// ellipsis shortens a row to its band, and rows past `rule.max_rows` are
/// dropped. The rows stand until `Line.forgetCut`. The line keeps the room for
/// the rows' tops, so a steady frame allocates nothing. Asserts that a rule with
/// an ellipsis finds the ellipsis shaped.
pub fn cutAround(cache: *LineCache, gpa: Allocator, line: *Line, width: f32, rule: wrap.Cut, around: anytype) Allocator.Error!void {
    const tops = (line.tops orelse room: {
        const room = try gpa.alloc(f32, line.breaks.len);
        line.tops = room.ptr;
        line.bytes += @sizeOf(f32) * room.len;
        cache.bytes += @sizeOf(f32) * room.len;
        break :room room.ptr;
    })[0..line.breaks.len];
    const line_height = line.line_height;
    const all = rowsAround(line.breaks, rule, line.is_nowrap, line_height, around, line.rows, tops);
    if (line.hyphen_mark != 0) wrap.markHyphens(line.text, line.glyphs, line.breaks, all, line.hyphen_width);
    const kept = all[0..@min(all.len, rule.max_rows)];
    if (rule.ellipsis != .none) {
        const ellipsis_width = line.ellipsis_width.?;
        for (0..kept.len) |i| {
            // A row at a time, each shortened to its own band, and the last
            // kept one handed with the row after it, which says that rows
            // were dropped.
            const has_after = kept.len < all.len and i + 1 == kept.len;
            const room = around.band(tops[i], tops[i] + line_height).width;
            const rows = all[i .. i + @as(usize, if (has_after) 2 else 1)];
            const goes_on = rule.goes_on and i + 1 == kept.len;
            _ = wrap.truncate(line.text, line.glyphs, rows, room, .{ .max_rows = 1, .ellipsis = rule.ellipsis, .goes_on = goes_on }, ellipsis_width);
        }
    }
    const is_right_to_left = line.isRightToLeft();
    var right: f32 = 0;
    for (kept, tops[0..kept.len]) |*row, top| {
        const band: Band = around.band(top, top + line_height);
        const left = band.left + leftOf(around.text_align, band.width - row.width, is_right_to_left);
        row.x -= left;
        right = @max(right, left + row.width);
    }
    line.row_count = @intCast(kept.len);
    line.limit = if (rule.isWidthBound()) line.limitFor(width) else std.math.inf(f32);
    line.rule = rule;
    line.wrapped = .{ .w = right, .h = if (kept.len == 0) 0 else tops[kept.len - 1] + line_height };
    line.records_scale = 0;
    line.standing = .around;
}

/// How far from the left of a band a row starts that leaves `room` of it free,
/// which is negative for a row wider than the band.
fn leftOf(text_align: TextAlign, room: f32, is_right_to_left: bool) f32 {
    const start: f32 = if (is_right_to_left) room else 0;
    if (room < 0) return start;
    return switch (text_align.physical(is_right_to_left)) {
        .left => 0,
        .right => room,
        .center => room / 2,
        .justify => start,
        .start, .end => unreachable,
    };
}

/// The widest stretch between two mandatory breaks, without the white space
/// that would hang at its end.
fn contentWidth(breaks: []const wrap.Break) f32 {
    var widest: f32 = 0;
    var x: f32 = 0;
    for (breaks) |b| {
        if (!b.mandatory) continue;
        widest = @max(widest, b.content_end - x);
        x = b.x;
    }
    return widest;
}

/// The parts of a line that keep their size, one after the other in one block of
/// words, so that a line asks the allocator once.
const Parts = struct {
    /// First, since a line always has one.
    breaks: []wrap.Break,
    rows: []wrap.Row,
    glyphs: []text.ShapedGlyph,
    levels: []bidi.Level,
    text: []u8,

    /// Room for `break_count` breaks and as many rows, and for the rest.
    fn init(gpa: Allocator, break_count: usize, glyph_count: usize, level_count: usize, text_len: usize) Allocator.Error!Parts {
        const block = try gpa.alloc(u32, lenOf(break_count, glyph_count, level_count, text_len));
        var rest = block;
        const breaks = take(wrap.Break, &rest, break_count);
        const rows = take(wrap.Row, &rest, break_count);
        const glyphs = take(text.ShapedGlyph, &rest, glyph_count);
        const tail = std.mem.sliceAsBytes(rest);
        return .{ .breaks = breaks, .rows = rows, .glyphs = glyphs, .levels = tail[0..level_count], .text = tail[level_count..][0..text_len] };
    }

    fn deinit(parts: *const Parts, gpa: Allocator) void {
        const first = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(parts.breaks));
        gpa.free(first.ptr[0..parts.len()]);
    }

    /// How many words the block has.
    fn len(parts: *const Parts) usize {
        return lenOf(parts.breaks.len, parts.glyphs.len, parts.levels.len, parts.text.len);
    }

    fn lenOf(break_count: usize, glyph_count: usize, level_count: usize, text_len: usize) usize {
        const tail = std.math.divCeil(usize, level_count + text_len, @sizeOf(u32)) catch unreachable;
        return (wordsOf(wrap.Break) + wordsOf(wrap.Row)) * break_count + wordsOf(text.ShapedGlyph) * glyph_count + tail;
    }

    /// The first `n` of `T` in `rest`, which then begins after them.
    fn take(comptime T: type, rest: *[]u32, n: usize) []T {
        const end = wordsOf(T) * n;
        defer rest.* = rest.*[end..];
        return std.mem.bytesAsSlice(T, std.mem.sliceAsBytes(rest.*[0..end]));
    }

    fn wordsOf(comptime T: type) comptime_int {
        comptime assert(@alignOf(T) == @alignOf(u32));
        return @divExact(@sizeOf(T), @sizeOf(u32));
    }
};

fn evict(cache: *LineCache, gpa: Allocator, slot: u32) void {
    const line = &cache.slots.items[slot];
    cache.unlink(slot);
    const was_indexed = cache.index.remove(line.key.hash);
    assert(was_indexed);
    cache.removed += 1;
    // std's map leaves a tombstone for each removal, and lookups walk over
    // them until a rehash clears them.
    if (cache.removed > cache.index.capacity() / 2) {
        cache.index.rehash();
        cache.removed = 0;
    }
    cache.bytes -= line.bytes;
    release(gpa, line);
    line.generation +%= 1;
    line.older = cache.free;
    cache.free = slot;
}

fn release(gpa: Allocator, line: *Line) void {
    const parts: Parts = .{ .breaks = line.breaks, .rows = line.rows, .glyphs = line.glyphs, .levels = line.levels, .text = line.text };
    parts.deinit(gpa);
    gpa.free(line.records);
    if (line.tops) |tops| gpa.free(tops[0..line.breaks.len]);
    if (line.tall) |tall| destroyTall(gpa, tall);
}

/// A `Tall` for `faces`, with room for the marks of `break_count` rows.
fn createTall(gpa: Allocator, faces: Faces, break_count: usize) Allocator.Error!*Tall {
    const tall = try gpa.create(Tall);
    errdefer gpa.destroy(tall);
    const fallbacks = try gpa.dupe(Fallback, faces.fallbacks);
    errdefer gpa.free(fallbacks);
    const marks = try gpa.alloc(f32, 2 * break_count);
    tall.* = .{
        .ascent = vertical.rounded(faces.own.ascent, faces.is_central),
        .descent = vertical.rounded(faces.own.descent, faces.is_central),
        .gap = @round(faces.own.line_gap),
        .above = vertical.halfGap(@round(faces.own.line_gap), faces.is_central),
        .fallbacks = fallbacks,
        .marks = marks,
    };
    return tall;
}

fn destroyTall(gpa: Allocator, tall: *Tall) void {
    gpa.free(tall.fallbacks);
    gpa.free(tall.marks);
    gpa.destroy(tall);
}

/// What `tall` adds to a line's bytes.
fn tallBytes(tall: *const Tall) usize {
    return @sizeOf(Tall) + @sizeOf(Fallback) * tall.fallbacks.len + @sizeOf(f32) * tall.marks.len;
}

fn unlink(cache: *LineCache, slot: u32) void {
    const line = &cache.slots.items[slot];
    if (line.newer != none) cache.slots.items[line.newer].older = line.older else cache.newest = line.older;
    if (line.older != none) cache.slots.items[line.older].newer = line.newer else cache.oldest = line.newer;
}

fn linkNewest(cache: *LineCache, slot: u32) void {
    const line = &cache.slots.items[slot];
    line.newer = none;
    line.older = cache.newest;
    if (cache.newest != none) cache.slots.items[cache.newest].newer = slot else cache.oldest = slot;
    cache.newest = slot;
}

const test_font: text.Font = .{};
const test_metrics: text.Metrics = .{ .ascent = 12, .descent = 4, .line_gap = 0 };

/// A text of `glyph_count` glyphs, 8 wide each, that may be cut before each
/// glyph in `soft` with one blank hanging.
fn testShaped(comptime glyph_count: u32, comptime soft: []const u32) Shaped {
    const glyphs = comptime glyphs: {
        var glyphs: [glyph_count]text.ShapedGlyph = undefined;
        for (&glyphs, 0..) |*glyph, index| {
            glyph.* = .{ .glyph = 'a', .font = @fromBackingInt(0), .x = 8 * index, .y = 0, .advance = 8, .cluster = index };
        }
        const made = glyphs;
        break :glyphs made;
    };
    const breaks = comptime breaks: {
        var breaks: [soft.len + 1]wrap.Break = undefined;
        for (soft, breaks[0..soft.len]) |glyph, *b| {
            b.* = .{ .glyph = glyph, .x = 8 * glyph, .content_end = 8 * (glyph - 1), .mandatory = false };
        }
        breaks[soft.len] = .{ .glyph = glyph_count, .x = 8 * glyph_count, .content_end = 8 * glyph_count, .mandatory = true };
        const made = breaks;
        break :breaks made;
    };
    return .{ .glyphs = &glyphs, .breaks = &breaks, .metrics = test_metrics };
}

/// The bytes one line of `testShaped(glyph_count, &.{})` holds for a text
/// of `text_len` bytes.
fn testLineBytes(text_len: usize, glyph_count: usize) usize {
    return @sizeOf(Line) + std.mem.alignForward(usize, text_len, @sizeOf(u32)) + @sizeOf(text.ShapedGlyph) * glyph_count + @sizeOf(wrap.Break) + @sizeOf(wrap.Row);
}

/// Inserts `bytes` in the test font at 16 pixels.
fn testInsert(cache: *LineCache, gpa: Allocator, bytes: []const u8, shaped: Shaped) !text.LineRef {
    return cache.insert(gpa, .init(bytes, test_font, 1024, font_line_height, 0), bytes, shaped);
}

fn testFind(cache: *LineCache, bytes: []const u8) ?text.LineRef {
    return cache.find(.init(bytes, test_font, 1024, font_line_height, 0), bytes);
}

test "a line is found by its bytes and by its reference" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    try std.testing.expectEqual(null, testFind(&cache, "hello"));
    const ref = try testInsert(&cache, gpa, "hello", testShaped(5, &.{}));
    try std.testing.expectEqual(ref, testFind(&cache, "hello").?);
    try std.testing.expect(cache.touch(ref));
    try std.testing.expectEqual(5, cache.at(ref).glyphs.len);
    try std.testing.expectEqualStrings("hello", cache.at(ref).text);
    try std.testing.expect(cache.at(ref).isFor("hello", test_font, 1024, font_line_height, 0));
    try std.testing.expect(!cache.at(ref).isFor("hellp", test_font, 1024, font_line_height, 0));
    try std.testing.expect(!cache.at(ref).isFor("hello", test_font, 1025, font_line_height, 0));
    try std.testing.expect(!cache.at(ref).isFor("hello", test_font, 1024, 1280, 0));
    try std.testing.expectEqual(1, cache.count());
    try std.testing.expectEqual(testLineBytes(5, 5), cache.bytes);

    try std.testing.expect(!cache.touch(.none));
    try std.testing.expect(!cache.touch(.{ .index = ref.index, .generation = ref.generation + 1 }));
}

test "the bytes, the font and the size each tell two lines apart" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    const Case = struct { bytes: []const u8, font: text.Font = test_font, size: u32 = 1024, line_height: u32 = font_line_height };
    const cases = [_]Case{
        .{ .bytes = "hello" },
        .{ .bytes = "hellp" },
        .{ .bytes = "hello", .size = 1025 },
        .{ .bytes = "hello", .line_height = 1280 },
        .{ .bytes = "hello", .font = .{ .family = .mono } },
        .{ .bytes = "hello", .font = .{ .weight = .bold } },
        .{ .bytes = "hello", .font = .{ .italic = true } },
    };
    var refs: [cases.len]text.LineRef = undefined;
    for (cases, &refs) |case, *ref| {
        ref.* = try cache.insert(gpa, .init(case.bytes, case.font, case.size, case.line_height, 0), case.bytes, testShaped(5, &.{}));
    }
    try std.testing.expectEqual(cases.len, cache.count());
    for (cases, refs, 0..) |case, ref, index| {
        try std.testing.expectEqual(ref, cache.find(.init(case.bytes, case.font, case.size, case.line_height, 0), case.bytes).?);
        for (refs[0..index]) |earlier| try std.testing.expect(earlier.index != ref.index);
    }
}

test "a line asks the allocator once for its parts" {
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    const gpa = failing.allocator();
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);
    _ = try testInsert(&cache, gpa, "first", testShaped(5, &.{}));

    const before = failing.allocations;
    var shaped = testShaped(6, &.{3});
    shaped.levels = &.{ 0, 0, 1, 1, 1, 2 };
    const line = cache.at(try testInsert(&cache, gpa, "second", shaped));
    try std.testing.expectEqual(before + 1, failing.allocations);
    try std.testing.expectEqualStrings("second", line.text);
    try std.testing.expectEqualSlices(bidi.Level, shaped.levels, line.levels);
    try std.testing.expectEqualSlices(wrap.Break, shaped.breaks, line.breaks);
    try std.testing.expectEqualSlices(text.ShapedGlyph, shaped.glyphs, line.glyphs);
    try std.testing.expectEqual(shaped.breaks.len, line.rows.len);
}

test "two texts with one hash are never taken for each other" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    // No two such texts are at hand, so the test gives both one key.
    const key: Key = .init("Count: 5", test_font, 1024, font_line_height, 0);
    const five = try cache.insert(gpa, key, "Count: 5", testShaped(8, &.{}));
    try std.testing.expectEqual(five, cache.find(key, "Count: 5").?);
    try std.testing.expectEqual(null, cache.find(key, "Count: 6"));

    // They share an entry of the index, and the later one takes it.
    const six = try cache.insert(gpa, key, "Count: 6", testShaped(8, &.{}));
    try std.testing.expect(!cache.touch(five));
    try std.testing.expectEqual(six, cache.find(key, "Count: 6").?);
    try std.testing.expectEqual(null, cache.find(key, "Count: 5"));
    try std.testing.expectEqual(1, cache.count());
    try std.testing.expectEqual(testLineBytes(8, 8), cache.bytes);
}

test "the line used longest ago goes first, and a reference to it goes stale" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(3 * testLineBytes(1, 4));
    defer cache.deinit(gpa);

    const a = try testInsert(&cache, gpa, "a", testShaped(4, &.{}));
    const b = try testInsert(&cache, gpa, "b", testShaped(4, &.{}));
    const c = try testInsert(&cache, gpa, "c", testShaped(4, &.{}));
    try std.testing.expectEqual(3, cache.count());

    // `a` is used again, so `b` is the oldest when `d` needs room.
    try std.testing.expect(cache.touch(a));
    const d = try testInsert(&cache, gpa, "d", testShaped(4, &.{}));
    try std.testing.expectEqual(3, cache.count());
    try std.testing.expect(!cache.touch(b));
    try std.testing.expectEqual(null, testFind(&cache, "b"));
    try std.testing.expect(cache.touch(a));
    try std.testing.expect(cache.touch(c));
    try std.testing.expect(cache.touch(d));
    try std.testing.expectEqual(3 * testLineBytes(1, 4), cache.bytes);

    // The slot `b` left is used again, and the old reference still misses.
    const b_again = try testInsert(&cache, gpa, "b", testShaped(4, &.{}));
    try std.testing.expectEqual(b.index, b_again.index);
    try std.testing.expect(b.generation != b_again.generation);
    try std.testing.expect(!cache.touch(b));
    try std.testing.expect(cache.touch(b_again));
}

test "a line larger than the budget is kept alone" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(testLineBytes(5, 4));
    defer cache.deinit(gpa);

    const small = try testInsert(&cache, gpa, "small", testShaped(4, &.{}));
    const large = try testInsert(&cache, gpa, "large", testShaped(40, &.{}));
    try std.testing.expect(!cache.touch(small));
    try std.testing.expect(cache.touch(large));
    try std.testing.expectEqual(1, cache.count());
    try std.testing.expectEqual(testLineBytes(5, 40), cache.bytes);
}

test "many lines through a small cache leave it whole" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(16 * testLineBytes(2, 4));
    defer cache.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();

    var refs: [64]text.LineRef = @splat(.none);
    var name: [2]u8 = undefined;
    for (0..20_000) |_| {
        const which = random.uintLessThan(u32, refs.len);
        const bytes = try std.mem.print(&name, "{d:0>2}", .{which});
        if (cache.touch(refs[which])) {
            try std.testing.expect(cache.at(refs[which]).isFor(bytes, test_font, 1024, font_line_height, 0));
            continue;
        }
        try std.testing.expectEqual(null, testFind(&cache, bytes));
        refs[which] = try testInsert(&cache, gpa, bytes, testShaped(4, &.{}));
        try std.testing.expect(cache.bytes <= cache.budget);
    }
    try std.testing.expectEqual(16, cache.count());
    // A line comes in before the oldest goes, so one more slot than lines.
    try std.testing.expectEqual(17, cache.slots.items.len);

    var forward: usize = 0;
    var slot = cache.newest;
    var last = none;
    while (slot != none) : (slot = cache.slots.items[slot].older) {
        try std.testing.expectEqual(last, cache.slots.items[slot].newer);
        last = slot;
        forward += 1;
    }
    try std.testing.expectEqual(16, forward);
    try std.testing.expectEqual(cache.oldest, last);
}

test "a line measures whole, and wrapped to a width" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    // "aaa bbb ccc" with glyphs 8 wide, on lines 16 tall.
    const ref = try testInsert(&cache, gpa, "aaa bbb ccc", testShaped(11, &.{ 4, 8 }));
    const line = cache.at(ref);
    try std.testing.expectEqual(geometry.Size{ .w = 88, .h = 16 }, line.measure(null, .{}));
    try std.testing.expectEqual(1, line.rowSlice().len);

    try std.testing.expectEqual(geometry.Size{ .w = 56, .h = 32 }, line.measure(56, .{}));
    try std.testing.expectEqualSlices(wrap.Row, &.{
        .{ .first = 0, .end = 8, .x = 0, .width = 56 },
        .{ .first = 8, .end = 11, .x = 64, .width = 24 },
    }, line.rowSlice());

    try std.testing.expectEqual(geometry.Size{ .w = 88, .h = 16 }, line.measure(null, .{}));
    try std.testing.expectEqual(2, line.rowSlice().len);
    try std.testing.expectEqual(geometry.Size{ .w = 24, .h = 48 }, line.measure(30, .{}));
    try std.testing.expectEqual(geometry.Size{ .w = 88, .h = 16 }, line.measure(88, .{}));
    try std.testing.expectEqual(geometry.Size{ .w = 88, .h = 16 }, line.measure(500, .{}));
}

test "records made for the rows go stale when the rows change, and only then" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    const ref = try testInsert(&cache, gpa, "aaa bbb ccc", testShaped(11, &.{ 4, 8 }));
    const line = cache.at(ref);
    try cache.reserveRecords(gpa, line, line.glyphs.len);
    try std.testing.expectEqual(11, line.records.len);
    const with_two_more_breaks = testLineBytes(11, 11) + 2 * (@sizeOf(wrap.Break) + @sizeOf(wrap.Row));
    try std.testing.expectEqual(with_two_more_breaks + 11 * @sizeOf(scene.Record), cache.bytes);

    line.cut(null, .{});
    line.records_scale = 1;
    line.cut(88, .{});
    line.cut(1000, .{});
    _ = line.measure(null, .{});
    try std.testing.expectEqual(1, line.records_scale);

    line.cut(56, .{});
    try std.testing.expectEqual(0, line.records_scale);
    line.records_scale = 1;
    line.cut(56, .{});
    try std.testing.expectEqual(1, line.records_scale);
}

test "the size keeps the fraction of the width and the line height comes from rounded metrics" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    const glyphs = [_]text.ShapedGlyph{
        .{ .glyph = 'a', .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 7.3, .cluster = 0 },
        .{ .glyph = 'b', .font = @fromBackingInt(0), .x = 7.3, .y = 0, .advance = 7.3, .cluster = 1 },
    };
    const breaks = [_]wrap.Break{.{ .glyph = 2, .x = 14.6, .content_end = 14.6, .mandatory = true }};
    const ref = try testInsert(&cache, gpa, "ab", .{
        .glyphs = &glyphs,
        .breaks = &breaks,
        .metrics = .{ .ascent = 11.6, .descent = 3.2, .line_gap = 2.9 },
    });
    const line = cache.at(ref);
    try std.testing.expectEqual(geometry.Size{ .w = 14.6, .h = 18 }, line.measure(null, .{}));
    try std.testing.expectEqual(18, line.line_height);
    // One of the 3 pixels of the line gap goes above the ascent of 12.
    try std.testing.expectEqual(13, line.baseline);
    // A box whose snapped edges took less than a device pixel from the
    // width holds the line whole, and one narrower than that cuts it.
    try std.testing.expectEqual(geometry.Size{ .w = 14.6, .h = 18 }, line.measure(14, .{ .wrap = true }));
    try std.testing.expectEqual(std.math.inf(f32), line.limitFor(13.7));
    try std.testing.expectEqual(13.5, line.limitFor(13.5));
}

/// A float beside the rows of a test of `cutAround`: the edge of its
/// margin box that faces the rows, and the stretch down it stands beside.
const TestFloat = struct {
    side: enum { left, right },
    edge: f32,
    top: f32,
    bottom: f32,
};

/// The floats around the rows of a test, as `cutAround` asks for them,
/// beside rows `width` wide.
const TestAround = struct {
    width: f32,
    floats: []const TestFloat,
    text_align: TextAlign = .start,

    pub fn band(around: TestAround, top: f32, bottom: f32) Band {
        var result: Band = .{ .left = 0, .width = around.width, .has_beside = false };
        var right = around.width;
        for (around.floats) |float| {
            if (float.bottom <= top or float.top >= bottom) continue;
            result.has_beside = true;
            switch (float.side) {
                .left => result.left = @max(result.left, float.edge),
                .right => right = @min(right, float.edge),
            }
        }
        result.width = @max(right - result.left, 0);
        return result;
    }

    pub fn below(around: TestAround, top: f32, bottom: f32) ?f32 {
        var result: ?f32 = null;
        for (around.floats) |float| {
            if (float.bottom <= top or float.top >= bottom) continue;
            result = if (result) |found| @min(found, float.bottom) else float.bottom;
        }
        return result;
    }
};

test "a row whose first piece has no room beside a float moves down past it, and the rows after it follow (CSS 2.2 9.5)" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    // "aaa bbb ccc ddd" in rows 64 wide and 16 tall. The float leaves 20
    // beside the second row, where "ccc" needs 24, so that row moves down
    // to the float's bottom at 40 and holds "ccc ddd".
    const ref = try testInsert(&cache, gpa, "aaa bbb ccc ddd", testShaped(15, &.{ 4, 8, 12 }));
    const line = cache.at(ref);
    const around: TestAround = .{ .width = 64, .floats = &.{.{ .side = .left, .edge = 44, .top = 16, .bottom = 40 }} };
    try cache.cutAround(gpa, line, 64, .{}, around);
    try std.testing.expectEqualSlices(wrap.Row, &.{
        .{ .first = 0, .end = 8, .x = 0, .width = 56 },
        .{ .first = 8, .end = 15, .x = 64, .width = 56 },
    }, line.rowSlice());
    try std.testing.expectEqual(0, line.rowTop(0));
    try std.testing.expectEqual(40, line.rowTop(1));
    try std.testing.expectEqual(geometry.Size{ .w = 56, .h = 56 }, line.wrapped);

    line.cut(64, .{});
    try std.testing.expectEqual(40, line.rowTop(1));
    line.forgetCut();
    line.cut(64, .{});
    try std.testing.expectEqual(16, line.rowTop(1));
}

test "every row beside a float takes its band, however many rows stand beside it" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    // A hundred words of one glyph, one to a row of the 16 that the float
    // leaves, from 50 to 66.
    const words = 100;
    const bytes = comptime bytes: {
        var bytes: [2 * words - 1]u8 = @splat(' ');
        for (0..words) |word| bytes[2 * word] = 'a';
        const made = bytes;
        break :bytes made;
    };
    const soft = comptime soft: {
        var soft: [words - 1]u32 = undefined;
        for (&soft, 1..) |*glyph, word| glyph.* = 2 * word;
        break :soft soft;
    };
    const ref = try testInsert(&cache, gpa, &bytes, testShaped(bytes.len, &soft));
    const line = cache.at(ref);
    const around: TestAround = .{ .width = 66, .floats = &.{.{ .side = .left, .edge = 50, .top = 0, .bottom = 16 * words }} };
    try cache.cutAround(gpa, line, 66, .{}, around);
    const rows = line.rowSlice();
    try std.testing.expectEqual(words, rows.len);
    for (rows, 0..) |row, index| {
        try std.testing.expectEqual(50, line.rowOffset(row));
        try std.testing.expectEqual(16 * @as(f32, @floatFromInt(index)), line.rowTop(index));
    }
    try std.testing.expectEqual(geometry.Size{ .w = 58, .h = 16 * words }, line.wrapped);
}

test "a row of text that reads right to left ends at the right of its band" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    // A float on the right ends the first row's band at 70, and the second
    // row, below it, ends at the box's right at 100.
    var shaped = testShaped(11, &.{ 4, 8 });
    shaped.base_level = 1;
    const ref = try cache.insert(gpa, .init("aaa bbb ccc", test_font, 1024, font_line_height, 1), "aaa bbb ccc", shaped);
    const line = cache.at(ref);
    const around: TestAround = .{ .width = 100, .floats = &.{.{ .side = .right, .edge = 70, .top = 0, .bottom = 10 }} };
    try cache.cutAround(gpa, line, 100, .{}, around);
    const rows = line.rowSlice();
    try std.testing.expectEqual(2, rows.len);
    try std.testing.expectEqual(70 - 56, line.rowOffset(rows[0]));
    try std.testing.expectEqual(100 - 24, line.rowOffset(rows[1]));
}

test "a text that keeps a number of rows ends its last row in an ellipsis within that row's band" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    // Two rows of "aaa bbb ccc ddd eee" are kept beside a float that
    // leaves them 60, from 40. The second row, "ccc ddd", goes on, and
    // "ccc dd" leaves room for the ellipsis 8 wide within the 60.
    const ref = try testInsert(&cache, gpa, "aaa bbb ccc ddd eee", testShaped(19, &.{ 4, 8, 12, 16 }));
    const line = cache.at(ref);
    line.ellipsis_width = 8;
    const around: TestAround = .{ .width = 100, .floats = &.{.{ .side = .left, .edge = 40, .top = 0, .bottom = 32 }} };
    try cache.cutAround(gpa, line, 100, .{ .max_rows = 2, .ellipsis = .end }, around);
    const rows = line.rowSlice();
    try std.testing.expectEqual(2, rows.len);
    try std.testing.expectEqual(wrap.Row{ .first = 0, .end = 8, .x = -40, .width = 56 }, rows[0]);
    try std.testing.expectEqual(wrap.Row{ .first = 8, .end = 14, .x = 64 - 40, .width = 56, .ellipsis = .end }, rows[1]);
    try std.testing.expectEqual(40, line.rowOffset(rows[1]));
    try std.testing.expectEqual(geometry.Size{ .w = 96, .h = 32 }, line.wrapped);
}

test "a row that does not wrap moves down past a float that leaves it too little room, unless its block does not wrap or an ellipsis ends it within its band" {
    const gpa = std.testing.allocator;
    var cache: LineCache = .init(1 << 20);
    defer cache.deinit(gpa);

    // "aaa bbb" is 56 wide, where the float leaves 50 from 50. The row
    // moves down past the float. In a block that does not wrap it stays and
    // goes past the edge, and with an ellipsis 8 wide it keeps "aaa b" and
    // the ellipsis within the 50.
    const ref = try testInsert(&cache, gpa, "aaa bbb", testShaped(7, &.{4}));
    const line = cache.at(ref);
    line.ellipsis_width = 8;
    const around: TestAround = .{ .width = 100, .floats = &.{.{ .side = .left, .edge = 50, .top = 0, .bottom = 20 }} };
    try cache.cutAround(gpa, line, 100, .{ .wrap = false }, around);
    try std.testing.expectEqualSlices(wrap.Row, &.{.{ .first = 0, .end = 7, .x = 0, .width = 56 }}, line.rowSlice());
    try std.testing.expectEqual(20, line.rowTop(0));
    line.is_nowrap = true;
    try cache.cutAround(gpa, line, 100, .{ .wrap = false }, around);
    try std.testing.expectEqualSlices(wrap.Row, &.{.{ .first = 0, .end = 7, .x = -50, .width = 56 }}, line.rowSlice());
    try std.testing.expectEqual(0, line.rowTop(0));
    try cache.cutAround(gpa, line, 100, .{ .wrap = false, .ellipsis = .end }, around);
    try std.testing.expectEqualSlices(wrap.Row, &.{.{ .first = 0, .end = 5, .x = -50, .width = 48, .ellipsis = .end }}, line.rowSlice());
    try std.testing.expectEqual(0, line.rowTop(0));
}

test reorderRow {
    // Kaf and lamed as HarfBuzz shapes them from Liberation Sans, in 64ths: the
    // pair's kern moves kaf, which reads first, 41 units left of its pen. The pair
    // turns within the room of its pens, from 0 to 2119, and kaf takes its offset
    // back, as WebKit draws it.
    const glyphs = [_]text.ShapedGlyph{
        .{ .glyph = 1, .font = @fromBackingInt(0), .x = 41, .y = 0, .advance = 1034, .cluster = 0 },
        .{ .glyph = 2, .font = @fromBackingInt(0), .x = 1034, .y = 0, .advance = 1085, .cluster = 2 },
    };
    var xs = [_]f32{ 41, 1034 };
    reorderRow(&glyphs, 0, &.{ 1, 1 }, &.{ 1, 1 }, &xs, &.{ 1034, 1085 });
    try std.testing.expectEqualSlices(f32, &.{ 1044, 0 }, &xs);
}
