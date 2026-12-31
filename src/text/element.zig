//! A text element between a tape and a text system: its size for layout and
//! its records for paint, with the scale applied here, since a tape speaks
//! logical pixels and a system device pixels. A paragraph is shaped one item
//! at a time, a stretch of runs in one font and size, so that kerning and
//! ligatures reach across runs (css-text-3 §2.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const grapheme = @import("../edit/grapheme.zig");
const css_clamp = @import("../layout/clamp.zig");
const css_flows = @import("../layout/flows.zig");
const float = @import("../layout/float.zig");
const block_item = @import("../layout/block_item.zig");
const inline_layout = @import("../layout/inline.zig");
const phantom = @import("../layout/phantom.zig");
const position = @import("../layout/position.zig");
const ruby = @import("../layout/ruby.zig");
const css_layout = @import("../layout.zig");
const Baselines = css_layout.Baselines;
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const style_line_height = @import("../style/line_height.zig");
const style_text_spacing = @import("../style/text_spacing.zig");
const writing_mode = @import("../style/writing_mode.zig");
const text = @import("../text.zig");
const Tape = @import("../Tape.zig");
const baselines_of = @import("baselines.zig");
const bidi = @import("bidi.zig");
const caret = @import("caret.zig");
const justify = @import("justify.zig");
const line_break = @import("line_break.zig");
const LineCache = @import("LineCache.zig");
const autospace = @import("autospace.zig");
const hanging = @import("hanging.zig");
const cursive = @import("cursive.zig");
const emphasis = @import("emphasis.zig");
const spacing = @import("spacing.zig");
const text_system = @import("system.zig");
const transform = @import("transform.zig");
const typographic = @import("typographic.zig");
const vertical = @import("vertical.zig");
const white_space = @import("white_space.zig");
const white_space_trim = @import("white_space_trim.zig");
const wrap = @import("wrap.zig");
const text_wrap = @import("wrapping.zig");

/// The size of text `index` of `tape` in logical pixels, as the leaf
/// callback of `layout.run` asks for it: on one row for each hard line break
/// when `width` is null, else in a box `width` wide. Only a text that wraps
/// gets more rows in a narrower box, and a text with a largest number of
/// lines never gets more than that.
pub fn measure(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    frame: u32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    if (isWhole(run.*, width)) return content(system, run, scale);
    return cutMeasure(system, gpa, tape, index, scale, width);
}

/// Where the first and the last baselines of text `index` of `tape` lie
/// below the top of its content box in a box `width` logical pixels wide,
/// in logical pixels: the baselines of its first and its last rows as
/// `measure` cuts them, or of its first and last line boxes for the anchor
/// of a paragraph. Null for a text with no row, and for one whose line is
/// gone and fails to shape again: it fails with nothing, so that layout can
/// ask it while it aligns.
pub fn baselines(system: anytype, gpa: Allocator, tape: *Tape, index: u32, scale: f32, frame: u32, width: f32) ?Baselines {
    const run = &tape.texts.items[index];
    if (run.max_lines == Tape.paragraph_lines) return paragraphBaselines(tape, index, scale);
    if (run.used != frame or !system.lines.isLive(run.line)) findAgain(system, gpa, tape, run, scale, frame) catch return null;
    const line = system.lines.at(run.line);
    if (line.tall != null) return tallBaselines(line, run.*, writingOf(tape, run.*).mode.hasFlippedLines(), width, scale);
    const height = if (isWhole(run.*, width)) content(system, run, scale).h else height: {
        // A text with no row has no baseline.
        if (run.max_lines == 0) return null;
        break :height cutSize(system, run.*, width, scale).h;
    };
    const baseline = if (run.spacing != .none and writingOf(tape, run.*).mode.hasFlippedLines()) line.line_height - line.baseline else line.baseline;
    const first = baseline / scale;
    return .{ .first = first, .last = @max(height - (line.line_height - baseline) / scale, first), .row_height = line.line_height / scale };
}

/// `find` for a text of a view that keeps its last layout, which measured
/// nothing in this frame. Out of line, as few frames ask for one.
noinline fn findAgain(system: anytype, gpa: Allocator, tape: *const Tape, run: *Tape.Text, scale: f32, frame: u32) @TypeOf(system.*).Error!void {
    @branchHint(.cold);
    return find(system, gpa, tape, run, scale, frame);
}

/// `baselines` for a text whose rows a fallback face makes taller, where
/// each row's baseline is where the faces on it put it. It says nothing
/// of how far apart the rows are, since they are not all as far. Out of
/// line, as few texts draw in a fallback face.
noinline fn tallBaselines(line: *LineCache.Line, run: Tape.Text, is_flipped: bool, width: f32, scale: f32) Baselines {
    const cut = cutOf(run);
    line.cut(cutWidth(cut, width, scale), cut);
    if (line.row_count == 0) return .{ .first = line.baseline / scale, .last = line.baseline / scale };
    if (is_flipped) return .{ .first = line.flippedBaseline(0) / scale, .last = line.flippedBaseline(line.row_count - 1) / scale };
    return .{ .first = line.rowBaseline(0) / scale, .last = line.rowBaseline(line.row_count - 1) / scale };
}

/// `baselines` for the anchor of a paragraph, from the line boxes its last
/// layout made.
fn paragraphBaselines(tape: *const Tape, index: u32, scale: f32) ?Baselines {
    const paragraphs = tape.paragraphScratch() orelse return null;
    const p = paragraphs.paragraphOfAnchor(index) orelse return null;
    const lines = paragraphs.kept.items[p].lines.lineBoxes();
    if (lines.len == 0) return null;
    const first = lines[0];
    const last = lines[lines.len - 1];
    return .{ .first = (first.top + first.baseline) / scale, .last = (last.top + last.baseline) / scale };
}

/// `measure` for a text whose rows are cut, or for the anchor of a
/// paragraph, which asks for every row that could be and so comes here.
noinline fn cutMeasure(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const run = tape.texts.items[index];
    if (run.max_lines == Tape.paragraph_lines) {
        if (hasModes(tape)) return measureTurned(system, gpa, tape, index, scale, width);
        return @call(.always_inline, measureParagraph, .{ system, gpa, tape, index, scale, width });
    }
    // A text with no width counts no clamp, which cuts its rows only at a
    // width.
    if (width != null and run.spacing != .none) {
        if (try clampedSize(system, gpa, tape, index, scale, width.?)) |size| return size;
    }
    return cutSize(system, run, width, scale);
}

/// Whether `tape` has elements of more than one writing mode.
inline fn hasModes(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return scratch.apart.has_modes;
}

/// `measureParagraph` in a tape that has more than one writing mode.
noinline fn measureTurned(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const node = turnParagraph(tape, index);
    defer if (node) |paragraph| css_flows.turnContent(tape, paragraph, true);
    return measureParagraph(system, gpa, tape, index, scale, width);
}

/// Turns the edges inside the paragraph that text `index` of `tape` anchors
/// to the flow of its lines, where the tape has more than one, and returns
/// its element for `turnContent` to turn them back.
inline fn turnParagraph(tape: *Tape, index: u32) ?u32 {
    if (!hasModes(tape)) return null;
    const paragraphs = tape.paragraphScratch() orelse return null;
    const node = paragraphs.declared.items[paragraphs.paragraphOfAnchor(index) orelse return null].node;
    css_flows.turnContent(tape, node, false);
    return node;
}

/// Whether a text in a box `width` wide, or of no width when it is null,
/// keeps every row whole, which it does wherever the box holds its widest
/// row, whether it wraps or not, and whatever its overflow. That costs
/// the tests that reading its wrap and its overflow did, and a text whose
/// box does not hold it asks the line, which finds whether it is cut.
fn isWhole(run: Tape.Text, width: ?f32) bool {
    return run.max_lines == null and (width == null or (run.has_content and width.? >= run.content.w));
}

/// The size of a text whose rows are cut, in logical pixels. A function of
/// its own keeps `measure` small enough for layout to take it inline, which
/// the benchmark's `text` scene showed in a profile.
noinline fn cutSize(system: anytype, run: Tape.Text, width: ?f32, scale: f32) geometry.Size {
    const cut = cutOf(run);
    const size = system.measure(run.line, cutWidth(cut, width, scale), cut);
    return .{ .w = size.w / scale, .h = size.h / scale };
}

/// Appends the glyph records of text `index` of `tape` to `out`, the first
/// row's top-left corner at `rect`'s, wrapped as `measure` cut it for `rect`'s
/// width. `corner` is how far the text's corner stood from the device pixel
/// `rect` is on, which each glyph rounds from. New glyph bitmaps go to
/// `target` as uploads. Returns the rows' size in logical pixels, which is
/// larger than `rect` where the text runs past it.
pub fn paint(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    rect: geometry.Rect,
    corner: LineCache.Corner,
    frame: u32,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!geometry.Size {
    const scale = target.scale;
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const is_whole = isWhole(run.*, rect.w);
    const cut = paintCut(run.*, is_whole);
    const limit = cutWidth(cut, rect.w, scale);
    try system.emit(gpa, run.line, .{
        .origin = .{ .x = rect.x, .y = rect.y },
        .corner = corner,
        .color = run.color,
        .scale = scale,
        .width = limit,
        .cut = cut,
    }, target, out);
    if (is_whole) return content(system, run, scale);
    return cutSize(system, run.*, rect.w, scale);
}

/// How `run` of `tape` sets in its line.
pub fn writingOf(tape: *const Tape, run: Tape.Text) writing_mode.Writing {
    return if (run.spacing == .none) .{} else tape.spacings.?.writingOf(run.spacing);
}

/// `paint` for a text of `mode`, which is vertical, whose box on the screen is
/// `rect`. `corner` is how far the corner where its flow starts stands from
/// its device pixel, in the flow. Returns the rectangle of its rows on the
/// screen.
pub noinline fn paintVertical(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    mode: style.WritingMode,
    rect: geometry.Rect,
    corner: LineCache.Corner,
    frame: u32,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!geometry.Rect {
    const scale = target.scale;
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const length = mode.sizeOf(.{ .w = rect.w, .h = rect.h }).w;
    const is_whole = isWhole(run.*, length);
    const cut = paintCut(run.*, is_whole);
    const origin = vertical.cornerOf(mode, rect);
    try system.emitVertical(gpa, run.line, mode, .{
        .origin = origin,
        .corner = corner,
        .color = run.color,
        .scale = scale,
        .width = cutWidth(cut, length, scale),
        .cut = cut,
    }, target, out);
    const size = if (is_whole) content(system, run, scale) else cutSize(system, run.*, length, scale);
    const rows = vertical.rectOf(mode, .{ .w = size.w, .h = size.h });
    return .{ .x = origin.x + rows.x, .y = origin.y + rows.y, .w = rows.w, .h = rows.h };
}

/// The line of text `index` of `tape` with its rows cut as `paint` cuts them
/// in a box `width` wide, for what goes under the glyphs. The last measure
/// may have cut them for another width.
pub noinline fn cutRows(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    width: f32,
    scale: f32,
    frame: u32,
) @TypeOf(system.*).Error!*LineCache.Line {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const cut = paintCut(run.*, isWhole(run.*, width));
    const line = system.lines.at(run.line);
    line.cut(cutWidth(cut, width, scale), cut);
    return line;
}

/// Where the rows of `run` of `tape` go in their box, if it stands in no
/// paragraph.
pub noinline fn alignOf(tape: *const Tape, run: Tape.Text) inline_layout.TextAlign {
    return if (run.spacing == .none) .start else tape.spacings.?.alignOf(run.spacing);
}

/// Stands the rows of text element `n` of `tape`, which is in no paragraph,
/// where its `text-align` puts them in the box layout gave it, for its paint
/// and what goes under and over its glyphs.
pub noinline fn alignRows(system: anytype, gpa: Allocator, tape: *Tape, n: u32, scale: f32, frame: u32) @TypeOf(system.*).Error!void {
    const nodes = tape.nodes.slice();
    const index = nodes.items(.payload)[n];
    const text_align = alignOf(tape, tape.texts.items[index]);
    if (text_align == .start) return;
    const width = lineSize(tape, n, nodes.items(.rect)[n]).w;
    const line = try cutRows(system, gpa, tape, index, width, scale, frame);
    line.alignRows(width * scale, text_align);
}

/// The rule by which paint asks for the rows of `run`: that of a text that
/// does not wrap where its rows are whole, as `isWhole` finds them, so
/// that a text that wraps and fits its box asks the line what one that
/// does not wrap asks, at no width, and its own otherwise.
fn paintCut(run: Tape.Text, is_whole: bool) wrap.Cut {
    return if (is_whole) .{ .wrap = false } else cutOf(run);
}

/// The size of text `index` of `tape` in logical pixels in a box `width` wide,
/// each row cut in the room the floats of `around` leave beside it and moved
/// down past them where that room holds none of its content (CSS 2.2 §9.5).
/// Notes `around` for element `node`, so that paint cuts the text as measured.
/// Null, noting nothing, for a paragraph's anchor, whose lines go around
/// floats by themselves, and for a text whose first row has no room at the
/// box's top, which layout moves down before it asks again.
pub fn measureAround(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    node: u32,
    scale: f32,
    frame: u32,
    width: f32,
    around: []const float.Area,
) @TypeOf(system.*).Error!?geometry.Size {
    const run = &tape.texts.items[index];
    if (run.max_lines == Tape.paragraph_lines) return null;
    try find(system, gpa, tape, run, scale, frame);
    const line = system.lines.at(run.line);
    try system.lines.cutAround(gpa, line, width * scale, try cutIn(system, gpa, tape, index, scale, frame), Around{ .areas = around, .width = width * scale });
    defer line.forgetCut();
    if (line.row_count != 0 and line.tops.?[0] > 0) return null;
    const floats = tape.layout_scratch.?.floats.?;
    try floats.noteText(tape.layout_scratch.?.gpa, node, around);
    return .{ .w = line.wrapped.w / scale, .h = line.wrapped.h / scale };
}

/// The floats that the last layout of `tape` cut text element `n` around,
/// as `measureAround` noted them, or null for a text cut at one width.
pub fn aroundOf(tape: *const Tape, n: u32) ?[]const float.Area {
    const scratch = tape.layout_scratch orelse return null;
    const floats = scratch.floats orelse return null;
    if (floats.texts.items.len == 0) return null;
    return floats.textAreas(n);
}

/// Cuts text `index` of `tape`, which `aroundOf` finds cut around `around`, as
/// `measureAround` cut it, so that `paint` finds those rows; `forgetAround`
/// undoes it. Inline, since with its two callers out of line it cost each of
/// the benchmark's positioned boxes two instructions, though none is a text.
pub inline fn cutAround(system: anytype, gpa: Allocator, tape: *Tape, index: u32, rect: geometry.Rect, frame: u32, scale: f32, around: []const float.Area) @TypeOf(system.*).Error!void {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const line = system.lines.at(run.line);
    const asked = paintCut(run.*, isWhole(run.*, rect.w));
    const rule = try cutIn(system, gpa, tape, index, scale, frame);
    try system.lines.cutAround(gpa, line, rect.w * scale, rule, Around{ .areas = around, .width = rect.w * scale, .text_align = alignOf(tape, run.*) });
    // Paint asks for the rows by the rule `paintCut` gives it.
    if (!std.meta.eql(rule, asked)) line.fileUnder(rect.w * scale, asked);
}

/// Undoes `cutAround` once text `index` of `tape` is painted.
pub fn forgetAround(system: anytype, tape: *const Tape, index: u32) void {
    system.lines.at(tape.texts.items[index].line).forgetCut();
}

/// The floats around a text, as `LineCache.cutAround` asks for the band of
/// each row: their margin boxes from the corner of a box `width` device
/// pixels wide.
const Around = struct {
    areas: []const float.Area,
    width: f32,
    text_align: inline_layout.TextAlign = .start,

    pub fn band(around: Around, top: f32, bottom: f32) LineCache.Band {
        const room = float.room(around.areas, top, bottom, 0, around.width);
        return .{ .left = room.left, .width = @max(room.width(), 0), .has_beside = room.has_beside };
    }

    pub fn below(around: Around, top: f32, bottom: f32) ?f32 {
        return float.below(around.areas, top, bottom);
    }
};

/// Fills `out` with where a caret can stand in text `index` of `tape`, as
/// `caret.edges` finds it, in logical pixels from the text's origin, and
/// returns the level of its paragraph. The text is on one row: a caret
/// follows the shaped line, which a hard line break does not cut.
/// `clusters` is room for `caret.edges` to work in, and holds the shaped
/// clusters after, in logical pixels too.
pub fn caretEdges(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    frame: u32,
    clusters: *std.ArrayList(caret.Cluster),
    out: *std.ArrayList(caret.Edge),
) @TypeOf(system.*).Error!bidi.Level {
    const run = &tape.texts.items[index];
    try find(system, gpa, tape, run, scale, frame);
    const line = system.lines.at(run.line);
    if (line.levels.len == 0) {
        try caret.edges(gpa, line.glyphs, &.{}, line.base_level, line.text, clusters, out);
    } else {
        const placed = try system.visualGlyphs(gpa, run.line);
        try caret.edges(gpa, placed, line.levels, line.base_level, line.text, clusters, out);
    }
    for (out.items) |*edge| edge.x /= scale;
    for (clusters.items) |*cluster| {
        cluster.left /= scale;
        cluster.right /= scale;
    }
    if (run.spacing != .none) toSource(tape, run.*, clusters, out);
    return line.base_level;
}

/// What a selection reads of one text or paragraph: its rows in the order of
/// its lines, and for each the bytes it shows and their shaped clusters where
/// they stand along it, in logical pixels of the flow of the lines from the
/// corner of the element where that starts. The offsets are of the text
/// `selectionRows` returns. It keeps its room between calls.
pub const SelectionRows = struct {
    list: std.ArrayList(Row) = .empty,
    clusters: std.ArrayList(caret.Cluster) = .empty,
    /// Room for the glyphs of one row where they stand on screen.
    glyphs: std.ArrayList(text.ShapedGlyph) = .empty,
    work: std.ArrayList(caret.Cluster) = .empty,
    levels: std.ArrayList(bidi.Level) = .empty,
    xs: std.ArrayList(f32) = .empty,
    advances: std.ArrayList(f32) = .empty,

    pub const empty: SelectionRows = .{};

    pub const Row = struct {
        top: f32,
        bottom: f32,
        /// The bytes the row shows: from `start` up to `end`.
        start: u32,
        end: u32,
        /// The row's clusters in `clusters`, in text order.
        first: u32,
        len: u32,
    };

    pub fn deinit(rows: *SelectionRows, gpa: Allocator) void {
        rows.list.deinit(gpa);
        rows.clusters.deinit(gpa);
        rows.glyphs.deinit(gpa);
        rows.work.deinit(gpa);
        rows.levels.deinit(gpa);
        rows.xs.deinit(gpa);
        rows.advances.deinit(gpa);
        rows.* = undefined;
    }

    /// Holds one row of one cluster, a box of `size` in the flow of its lines,
    /// and returns the U+FFFC that stands for the box.
    pub fn setBox(rows: *SelectionRows, gpa: Allocator, size: geometry.Size) Allocator.Error![]const u8 {
        rows.list.clearRetainingCapacity();
        rows.clusters.clearRetainingCapacity();
        try rows.clusters.append(gpa, .{ .start = 0, .left = 0, .right = size.w, .level = 0 });
        try rows.list.append(gpa, .{ .top = 0, .bottom = size.h, .start = 0, .end = inline_layout.object_replacement.len, .first = 0, .len = 1 });
        return inline_layout.object_replacement;
    }

    /// The clusters of `row`, in text order.
    pub fn clustersOf(rows: *const SelectionRows, row: Row) []const caret.Cluster {
        return rows.clusters.items[row.first..][0..row.len];
    }

    /// The row whose band holds `y`, or the nearest one above or below it,
    /// as an index into `list`. Null for a text with no row.
    pub fn rowAt(rows: *const SelectionRows, y: f32) ?usize {
        const list = rows.list.items;
        if (list.len == 0) return null;
        for (list, 0..) |row, i| {
            if (y < row.bottom) return i;
        }
        return list.len - 1;
    }

    /// Fills `rows.glyphs` with the glyphs that `row` of `line` shows, where
    /// they stand on screen from the left of the text's box in device pixels, and
    /// returns the level of each, or nothing where the line has no levels. The
    /// ellipsis of a row that keeps its end is one of them, as `elidedGlyphs`
    /// says.
    pub fn place(rows: *SelectionRows, system: anytype, gpa: Allocator, line: *const LineCache.Line, row: wrap.Row) Allocator.Error![]const bidi.Level {
        if (row.keepsEnd()) return elidedGlyphs(gpa, line, row, rows);
        const shaped = line.glyphs[row.first..row.end];
        try rows.glyphs.resize(gpa, shaped.len);
        @memcpy(rows.glyphs.items, shaped);
        if (line.levels.len == 0) {
            for (rows.glyphs.items) |*glyph| glyph.x -= row.x;
            return &.{};
        }
        try rows.levels.resize(gpa, shaped.len);
        try rows.xs.resize(gpa, shaped.len);
        try rows.advances.resize(gpa, shaped.len);
        const mark_width = if (row.ellipsis != .none)
            (if (system.ellipses.getPtr(.{ .font = line.key.font, .size = line.key.size })) |mark| mark.width else 0)
        else if (row.hyphen)
            line.hyphen_width
        else
            0;
        line.placeRow(row, mark_width, rows.levels.items, rows.xs.items, rows.advances.items);
        for (rows.glyphs.items, rows.xs.items) |*glyph, x| glyph.x = x;
        return rows.levels.items;
    }

    /// Adds a row that shows the glyphs of `rows.glyphs`, which stand where
    /// they do on screen in device pixels, `left` right of the box's
    /// corner. Its bytes end where the next row added starts.
    fn append(rows: *SelectionRows, gpa: Allocator, levels: []const bidi.Level, left: f32, top: f32, bottom: f32, scale: f32) Allocator.Error!void {
        if (rows.glyphs.items.len == 0) return;
        try caret.rowClusters(gpa, rows.glyphs.items, levels, &rows.work);
        const first: u32 = @intCast(rows.clusters.items.len);
        const start = rows.work.items[0].start;
        if (rows.list.items.len != 0) rows.list.items[rows.list.items.len - 1].end = start;
        try rows.clusters.ensureUnusedCapacity(gpa, rows.work.items.len);
        for (rows.work.items) |cluster| rows.clusters.appendAssumeCapacity(.{
            .start = cluster.start,
            .left = (cluster.left + left) / scale,
            .right = (cluster.right + left) / scale,
            .level = cluster.level,
        });
        try rows.list.append(gpa, .{ .top = top / scale, .bottom = bottom / scale, .start = start, .end = start, .first = first, .len = @intCast(rows.work.items.len) });
    }
};

/// Fills `out` with the rows of the element at `node` of `tape`, a text
/// that stands on rows of its own or a paragraph, as the last layout cut
/// them, and returns the text they show: what a transform or a collapse
/// of white space left of the bytes the body declared, and for a
/// paragraph the texts inside it together, with U+FFFC where a box stands
/// among them. A paragraph that no layout has cut has no rows.
pub fn selectionRows(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    node: u32,
    scale: f32,
    frame: u32,
    out: *SelectionRows,
) @TypeOf(system.*).Error![]const u8 {
    out.list.clearRetainingCapacity();
    out.clusters.clearRetainingCapacity();
    const nodes = tape.nodes.slice();
    if (nodes.items(.kind)[node] != .text) return paragraphRows(gpa, tape, node, scale, out);
    const run = &tape.texts.items[nodes.items(.payload)[node]];
    try find(system, gpa, tape, run, scale, frame);
    const line = system.lines.at(run.line);
    // A text beside a float keeps the rows `cutAround` gave it.
    if (line.standing != .around) {
        const width = lineSize(tape, node, nodes.items(.rect)[node]).w;
        const cut = paintCut(run.*, isWhole(run.*, width));
        line.cut(cutWidth(cut, width, scale), cut);
        const text_align = alignOf(tape, run.*);
        if (text_align != .start) line.alignRows(width * scale, text_align);
    }
    const cut_rows = line.rowSlice();
    for (cut_rows, 0..) |row, i| {
        const levels = try out.place(system, gpa, line, row);
        const top = line.rowTop(i);
        const bottom = if (i + 1 < cut_rows.len) line.rowTop(i + 1) else @max(top + line.line_height, line.wrapped.h);
        try out.append(gpa, levels, 0, top, bottom, scale);
    }
    if (out.list.items.len != 0) out.list.items[out.list.items.len - 1].end = @intCast(line.text.len);
    return line.text;
}

/// Fills `out.glyphs` with the glyphs that `row`, which shows an ellipsis at
/// its start or middle, shows on screen, with a glyph as wide as the ellipsis
/// whose cluster starts at the first byte the row leaves out, so that a
/// selection over the ellipsis copies the whole text. Returns each glyph's
/// level, the ellipsis at the paragraph's as css-overflow-4 §4.1 isolates it,
/// or nothing where the line has no levels. Out of line, as few rows leave
/// out their start.
noinline fn elidedGlyphs(gpa: Allocator, line: *const LineCache.Line, row: wrap.Row, out: *SelectionRows) Allocator.Error![]const bidi.Level {
    const len = row.end - row.first;
    try out.levels.resize(gpa, len);
    try out.xs.resize(gpa, len);
    try out.advances.resize(gpa, len);
    const ellipsis_width = line.ellipsis_width orelse 0;
    const ellipsis_x = line.placeElided(row, ellipsis_width, out.levels.items, out.xs.items, out.advances.items);
    const head = row.headEnd() - row.first;
    const tail = row.tailStart() - row.first;
    const has_mark = tail > head;
    const glyphs = line.glyphs[row.first..row.end];
    out.glyphs.clearRetainingCapacity();
    try out.glyphs.ensureTotalCapacity(gpa, head + @intFromBool(has_mark) + (len - tail));
    for (glyphs[0..head], out.xs.items[0..head]) |glyph, x| {
        var placed = glyph;
        placed.x = x;
        out.glyphs.appendAssumeCapacity(placed);
    }
    if (has_mark) {
        var mark = glyphs[head];
        mark.x = ellipsis_x;
        mark.y = 0;
        mark.advance = ellipsis_width;
        out.glyphs.appendAssumeCapacity(mark);
    }
    for (glyphs[tail..], out.xs.items[tail..]) |glyph, x| {
        var placed = glyph;
        placed.x = x;
        out.glyphs.appendAssumeCapacity(placed);
    }
    if (line.levels.len == 0) return &.{};
    // The levels of the glyphs it shows, beside them, as `placeElided`
    // left them.
    const levels = out.levels.items;
    var count = head;
    if (has_mark) {
        levels[count] = line.base_level;
        count += 1;
    }
    std.mem.copyForwards(bidi.Level, levels[count..], levels[tail..]);
    return levels[0 .. count + len - tail];
}

/// `selectionRows` for the paragraph whose element is `node`: one row for
/// each of its lines, with the glyphs where the lines put them.
fn paragraphRows(gpa: Allocator, tape: *const Tape, node: u32, scale: f32, out: *SelectionRows) Allocator.Error![]const u8 {
    const scratch = tape.paragraphScratch() orelse return "";
    const p = std.sort.binarySearch(Tape.Paragraph, scratch.declared.items, node, orderParagraph) orelse return "";
    const kept = &scratch.kept.items[p];
    if (!kept.is_shaped or std.math.isNan(kept.limit)) return "";
    const inset: geometry.Point = .{ .x = kept.inset.x * scale, .y = kept.inset.y * scale };
    const glyphs = kept.shaped.glyphs.items;
    const positions = kept.lines.positions.items;
    for (kept.lines.lines.items) |line| {
        if (line.end > positions.len) break;
        try out.glyphs.resize(gpa, line.end - line.first);
        for (out.glyphs.items, glyphs[line.first..line.end], positions[line.first..line.end]) |*placed, glyph, at| {
            placed.* = glyph;
            placed.x = at.x;
        }
        const levels: []const bidi.Level = if (kept.shaped.levels.items.len != 0) kept.shaped.levels.items[line.first..line.end] else &.{};
        const top, const bottom = if (kept.lines.rubies.items.len != 0) ruby.extentOf(kept, line) else .{ line.top, line.top + line.height };
        try out.append(gpa, levels, inset.x, inset.y + top, inset.y + bottom, scale);
    }
    if (out.list.items.len != 0) out.list.items[out.list.items.len - 1].end = @intCast(kept.shaped.text.items.len);
    return kept.shaped.text.items;
}

fn orderParagraph(node: u32, paragraph: Tape.Paragraph) std.math.Order {
    return std.math.order(node, paragraph.node);
}

/// Carries the offsets of the edges and the clusters of a text whose
/// transform shows other bytes to the bytes the body declared, which a
/// caret and a selection read, and drops each edge inside what one
/// character shows as, as between the two S that ß shows as.
noinline fn toSource(tape: *const Tape, run: Tape.Text, clusters: *std.ArrayList(caret.Cluster), out: *std.ArrayList(caret.Edge)) void {
    const value = tape.spacings.?.get(run.spacing);
    if (value.wrapping.changesText()) return toCollapsedSource(tape.textBytes(run), value.wrapping.collapse, clusters, out);
    const shown = value.text_transform;
    if (shown.isNone()) return;
    const source = tape.textBytes(run);
    var kept: usize = 0;
    for (out.items) |edge| {
        const at = transform.sourceOffset(source, shown, edge.offset);
        if (transform.mapOffset(source, shown, at) != edge.offset) continue;
        out.items[kept] = .{ .offset = @intCast(at), .x = edge.x };
        kept += 1;
    }
    out.shrinkRetainingCapacity(kept);
    for (clusters.items) |*cluster| cluster.start = @intCast(transform.sourceOffset(source, shown, cluster.start));
}

/// Carries the offsets of the edges and the clusters of a text whose white
/// space collapses to the bytes the body declared, as `toSource` carries
/// those of a transformed text. A transform of such a text maps no
/// offsets, which a caret in it reads off by what the transform changed.
fn toCollapsedSource(source: []const u8, collapse: text_wrap.Collapse, clusters: *std.ArrayList(caret.Cluster), out: *std.ArrayList(caret.Edge)) void {
    for (out.items) |*edge| edge.offset = @intCast(white_space.sourceOffset(source, collapse, edge.offset));
    for (clusters.items) |*cluster| cluster.start = @intCast(white_space.sourceOffset(source, collapse, cluster.start));
}

/// Which way a run of text reads.
pub const Direction = bidi.Direction;

/// Whether an element of `tape` declared a direction. Few elements keep a
/// record of what they hand down, so the walk is short.
pub fn declaresDirection(tape: *const Tape) bool {
    for (tape.inherited.items) |record| {
        if (record.direction != null) return true;
    }
    return false;
}

/// Gives each text of `tape` the direction the elements around it hand
/// down: the innermost that declared one with `Ui.styleDirection`, or left
/// to right. One pass over the elements, with the elements that declared a
/// direction kept by where they end.
pub fn assignDirections(tape: *Tape) void {
    assignDirectionsFrom(tape, .left_to_right);
}

/// Drops the shaped line that a text of `tape` took from a text of the
/// render before that read from right to left, since a text is declared to
/// read from left to right. Out of line, as `hashLong` is in
/// std/hash/xxhash.zig, so that a tape with no such text pays nothing for it.
pub noinline fn forgetTurnedLines(tape: *Tape) void {
    @branchHint(.cold);
    const count = @min(tape.texts.items.len, tape.last_texts.items.len);
    for (tape.texts.items[0..count], tape.last_texts.items[0..count]) |*run, last| {
        if (last.bidi.direction != .right_to_left) continue;
        run.line = .none;
        run.used = 0;
        run.has_content = false;
    }
}

/// Gives each text of `tape` the direction the elements around it hand
/// down, as `assignDirections` does, or `base` where none declared one:
/// the direction the slot of the tape's view hands it.
pub fn assignDirectionsFrom(tape: *Tape, base: bidi.Direction) void {
    if (tape.layout_scratch) |scratch| scratch.is_right_to_left = base == .right_to_left;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const payloads = nodes.items(.payload);
    const records = tape.inherited.items;
    var open: [64][2]u32 = undefined;
    var depth: usize = 0;
    var next_record: usize = 0;
    for (0..nodes.len) |i| {
        const n: u32 = @intCast(i);
        while (depth > 0 and open[depth - 1][0] <= n) depth -= 1;
        while (next_record < records.len and records[next_record].node < n) next_record += 1;
        if (next_record < records.len and records[next_record].node == n) {
            if (records[next_record].direction) |direction| {
                // Past the room, the deepest stay as they were declared.
                if (depth == open.len) depth -= 1;
                open[depth] = .{ ends[n], @backingInt(direction) };
                depth += 1;
            }
        }
        if (kinds[n] != .text) continue;
        const direction: bidi.Direction = if (depth > 0) @fromBackingInt(@as(u1, @intCast(open[depth - 1][1]))) else base;
        const run = &tape.texts.items[payloads[n]];
        if (run.bidi.direction == direction) continue;
        run.bidi.direction = direction;
        tape.lasting.has_turned_text = true;
        // The shaped line and the size were for the other direction.
        run.line = .none;
        run.used = 0;
        run.has_content = false;
    }
}

/// Leaves in `run.line` the shaped line of a text, good until the next call
/// for another text. The first call in a frame marks the line as used, and
/// a later one in that frame only checks that the line is still cached.
fn find(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    run: *Tape.Text,
    scale: f32,
    frame: u32,
) @TypeOf(system.*).Error!void {
    if (run.used == frame and system.lines.isLive(run.line)) return;
    // A spacing and a line height that is a number go out of line, so that
    // a plain text reads its line height as it did before either could be
    // set: the number's decoding on this path cost each text five
    // instructions, in the benchmark's grid of labels.
    if (run.spacing != .none or style_line_height.isNumber(run.line_height)) return findStyled(system, gpa, tape, run, scale, frame);
    const line_height: ?f32 = if (run.line_height > 0) run.line_height * scale else null;
    // In line: a paragraph shapes its items through `line` too, and with a
    // second caller LLVM kept it out of line here, on the path of every
    // text.
    run.line = try @call(.always_inline, @TypeOf(system.*).line, .{ system, gpa, run.line, tape.textBytes(run.*), run.font, run.size * scale, line_height, run.bidi });
    if (run.overflow != .visible) try system.shapeEllipsis(gpa, run.line);
    run.used = frame;
}

/// Leaves in `run.line` the shaped line of a text whose spacing is not
/// `none` or whose line height is a number, as `find` does a plain one:
/// the text its transform shows, with its glyphs moved apart by its
/// spacing, and lines as high as the number times its size. Out of line,
/// as few texts set either.
noinline fn findStyled(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    run: *Tape.Text,
    scale: f32,
    frame: u32,
) @TypeOf(system.*).Error!void {
    const distance = style_line_height.of(run.line_height, run.size);
    // A line's key tells apart line heights a 64th of a pixel apart, of
    // which 0 is the font's own.
    const line_height: ?f32 = if (distance > 0) @max(distance * scale, 1.0 / 64.0) else null;
    if (run.spacing == .none) {
        run.unwrap();
        run.line = try system.line(gpa, run.line, tape.textBytes(run.*), run.font, run.size * scale, line_height, run.bidi);
        if (run.overflow != .visible) try system.shapeEllipsis(gpa, run.line);
    } else {
        const value = tape.spacings.?.get(run.spacing);
        // The anchor of a paragraph wraps as its paragraph does.
        const is_anchor = run.max_lines == Tape.paragraph_lines;
        if (!is_anchor) run.wrapAs(value.wrappingAtEnd(run.bidi.direction == .right_to_left));
        // A clamp cuts a text's rows by what the texts before it inside
        // the clamped block take, so a clamped text keeps a line of its
        // own, which `clampedSize` files those rows on, and one that a
        // clamp no longer cuts goes back to a line others share.
        const is_clamped = !is_anchor and value.wrapping.isClamped();
        // A text whose own wrap ranks over a sheet's nowrap keeps the
        // breaks that the nowrap takes out, as `Wrapping.isWrapping` ranks
        // the two.
        const is_nowrap = value.wrapping.mode == .nowrap and (is_anchor or !run.wrap.isWrapping());
        if (!system.lines.touch(run.line) or system.lines.at(run.line).is_own != is_clamped or system.lines.at(run.line).is_nowrap != is_nowrap) {
            const bytes = try shownBytes(system, gpa, tape.textBytes(run.*), value);
            var device = spacing.Device.of(value, run.size, scale).over(bytes);
            device.is_respaced = tape.spacings.?.isRespaced(run.spacing);
            device.breaks.is_nowrap = is_nowrap;
            device.autospace = value.autospaceIn();
            device.autospace_size = value.autospace_size;
            if (!is_anchor and !value.text_indent.isZero()) {
                // A share is of a width that the text's own size may decide.
                device.indent = indentOf(value.text_indent, scale, 0).of(0, true, false);
                device.indents_each = value.text_indent.each_line;
            }
            if (!is_anchor) device.text_align = value.text_align;
            if (is_clamped) device.own = system.nextOwn();
            run.line = try system.spacedLine(gpa, bytes, run.font, run.size * scale, line_height, run.bidi, device);
            const ends_clamp = value.wrapping.isClamped() and value.wrapping.clamp.has_ellipsis;
            // One mark ends the rows of a text, and a clamp's is its ellipsis.
            const strings = value.overflow_strings orelse &text_wrap.text_overflow.Sides{};
            const side = if (ends_clamp) &strings.block else if (value.wrapping.overflow == .strings) strings.atEnd(system.lines.at(run.line).isRightToLeft()) else &text_wrap.text_overflow.Side.clip;
            if (side.kind == .string) {
                try system.shapeOverflow(gpa, run.line, side, value.writing);
            } else if (run.overflow != .visible or ends_clamp) {
                if (value.writing.mode.isVertical()) try system.shapeOverflow(gpa, run.line, &comptime text_wrap.text_overflow.Side.of("\u{2026}"), value.writing) else try system.shapeEllipsis(gpa, run.line);
            }
            if (value.emphasis != null) if (emphasis.ofSpacing(value)) |marks| try emphasis.growRows(system, gpa, run.line, value.writing, marks);
            if (value.wrapping.hyphens.showsHyphen() and (system.lines.at(run.line).breaking.has_patterns or std.mem.find(u8, bytes, wrap.soft_hyphen) != null)) {
                try system.shapeHyphen(gpa, run.line, value.hyphenation.character, device.letter, value.writing);
            }
        }
        if (!is_anchor and run.len != 0 and system.lines.at(run.line).text.len == 0) run.dropRows();
    }
    run.used = frame;
}

/// The text that `bytes` shows with `value`: with its white space
/// processed as its wrapping asks, which comes before its transform
/// (css-text-3 §2), and then transformed. `bytes` themselves where neither
/// changes them, and else a copy in the system's room for it, good until
/// the next call.
fn shownBytes(system: anytype, gpa: Allocator, bytes: []const u8, value: style_text_spacing.TextSpacing) Allocator.Error![]const u8 {
    const shown = value.text_transform;
    if (value.wrapping.changesText()) return collapsedBytes(system, gpa, bytes, value.wrapping.collapse, shown, value.variant.language);
    if (shown.isNone()) return bytes;
    system.transformed.clearRetainingCapacity();
    try transform.append(gpa, &system.transformed, bytes, shown);
    return system.transformed.items;
}

/// `shownBytes` for a text whose spaces collapse or whose segment breaks
/// are spaces. A collapsible space at its start and at its end goes, as
/// it does at a line's (css-text-3 §4.1.2). Out of line, as few texts
/// collapse.
noinline fn collapsedBytes(system: anytype, gpa: Allocator, bytes: []const u8, collapse: text_wrap.Collapse, shown: style_text_spacing.Transform, language: text.Language) Allocator.Error![]const u8 {
    system.transformed.clearRetainingCapacity();
    var state: white_space.State = .{ .language = language };
    try white_space.append(gpa, &system.transformed, bytes, collapse, &state);
    white_space.trimEnd(&system.transformed, 0, collapse);
    if (shown.isNone()) return system.transformed.items;
    const collapsed = try gpa.dupe(u8, system.transformed.items);
    defer gpa.free(collapsed);
    system.transformed.clearRetainingCapacity();
    try transform.append(gpa, &system.transformed, collapsed, shown);
    return system.transformed.items;
}

/// The size of a text with only its hard line breaks, in logical pixels. It
/// is the same for as long as the text stands, so the tape keeps it.
fn content(system: anytype, run: *Tape.Text, scale: f32) geometry.Size {
    if (!run.has_content) {
        const size = system.measure(run.line, null, .{});
        run.content = .{ .w = size.w / scale, .h = size.h / scale };
        run.has_content = true;
    }
    return run.content;
}

/// How the rows of a text are cut. Its line keeps which breaks they take
/// and how they choose among them, as the wrapping of its spacing asks.
fn cutOf(run: Tape.Text) wrap.Cut {
    return .{
        .wrap = run.wrap.isWrapping(),
        .max_rows = run.max_lines orelse wrap.Cut.unlimited,
        .ellipsis = placeOf(run.overflow),
    };
}

/// Where a text whose `overflow` is `overflow` shows an ellipsis on a row
/// too wide for it. The values line up, so that the switch is a copy on
/// the path of every text.
pub fn placeOf(overflow: style.Text.Overflow) wrap.Ellipsis.Place {
    return switch (overflow) {
        .visible => .none,
        .ellipsis => .end,
        .ellipsis_start => .start,
        .ellipsis_middle => .middle,
    };
}

/// How the rows of text `index` of `tape` are cut: as `cutOf` gives it,
/// and as the clamp of the block around it leaves it, which `clampOf`
/// works out from the texts before it. For the rare paths, beside a
/// float, where a text's rows are cut by an explicit rule.
fn cutIn(system: anytype, gpa: Allocator, tape: *Tape, index: u32, scale: f32, frame: u32) @TypeOf(system.*).Error!wrap.Cut {
    const cut = cutOf(tape.texts.items[index]);
    if (tape.texts.items[index].spacing == .none) return cut;
    return clampedCut(cut, try clampOf(system, gpa, tape, index, scale, frame, true));
}

/// The size of text `index` of `tape` in a box `width` logical pixels wide,
/// its rows cut as a block's clamp leaves them, or null where no clamp cuts
/// them. The rows stand on the text's own line under the rule the text asks
/// for, so that paint and later measures find them. Out of line, as few texts
/// are clamped, and it reads the frame from the text, so that a plain measure
/// keeps no frame in a register.
noinline fn clampedSize(system: anytype, gpa: Allocator, tape: *Tape, index: u32, scale: f32, width: f32) @TypeOf(system.*).Error!?geometry.Size {
    const run = tape.texts.items[index];
    const clamped = try clampOf(system, gpa, tape, index, scale, run.used, true) orelse return null;
    const asked = cutOf(run);
    const line = system.lines.at(run.line);
    line.cutAs(width * scale, clampedCut(asked, clamped), asked);
    return .{ .w = line.wrapped.w / scale, .h = line.wrapped.h / scale };
}

/// `cut` with what `clamped` leaves of it, or `cut` where it is null.
fn clampedCut(cut: wrap.Cut, clamped: ?Clamped) wrap.Cut {
    const found = clamped orelse return cut;
    var result = cut;
    result.max_rows = found.max_rows;
    if (result.ellipsis == .none and found.has_ellipsis) result.ellipsis = .end;
    result.goes_on = found.goes_on;
    return result;
}

/// What the clamp of the block around a text leaves it: the most rows it
/// shows, whether its last one ends in an ellipsis, and whether the block
/// goes on past them, to texts after it that the clamp cuts.
pub const Clamped = struct {
    max_rows: u32 = wrap.Cut.unlimited,
    has_ellipsis: bool = false,
    goes_on: bool = false,
    /// Whether the block is a container of columns, which no clamp cuts.
    is_lifted: bool = false,
    /// Whether lines that `text-wrap-style` balances wait for the clamp point.
    is_unbalanced: bool = false,
    /// The edges that the `text-box-trim` of an element around a
    /// paragraph cuts its lines to, which no other text has.
    trim: inline_layout.Trim = .{},
};

/// What the clamp of the block around text `index` of `tape` leaves it, or
/// null where no block clamps it or its own `max_lines` ranks over its own
/// block's normal clamp. css-overflow-4 §4.1 counts a block's lines across
/// the blocks inside it, so the text shows the clamp's number less the rows
/// of the texts before it. With `may_shape` false it shapes nothing, and
/// counts a text its last layout did not cut as no rows.
fn clampOf(system: anytype, gpa: Allocator, tape: *Tape, index: u32, scale: f32, frame: u32, comptime may_shape: bool) @TypeOf(system.*).Error!?Clamped {
    const run = tape.texts.items[index];
    const wrapping = tape.spacings.?.get(run.spacing).wrapping;
    if (!wrapping.isClamped()) return null;
    const kinds = tape.nodes.items(.kind);
    const payloads = tape.nodes.items(.payload);
    const parents = tape.nodes.items(.parent);
    const ends = tape.nodes.items(.end);
    var owner: u32 = wrapping.clamp_owner;
    // `clamp_owner` holds the low bits of the element's index.
    while (owner < kinds.len) : (owner += 1 << @bitSizeOf(@TypeOf(wrapping.clamp_owner))) {
        if (kinds[owner] == .text or kinds[owner] == .icon) continue;
        var before: u32 = 0;
        var target: ?u32 = null;
        var has_after = false;
        var n = owner + 1;
        while (n < ends[owner]) {
            const at = n;
            n += 1;
            if (kinds[at] != .text) continue;
            const other = tape.texts.items[payloads[at]];
            // The runs of a paragraph are lines of its anchor.
            if (other.max_lines == Tape.paragraph_lines) n = ends[parents[at]];
            if (!isClampedBy(tape, other, wrapping.clamp_owner)) continue;
            if (target != null) {
                has_after = true;
                break;
            }
            if (payloads[at] == index) {
                target = at;
                continue;
            }
            before += try rowsOf(system, gpa, tape, at, scale, frame, may_shape);
        }
        const t = target orelse continue;
        // A clamp has no effect on a container of columns (css-overflow-4
        // §line-clamp).
        if (tape.columnScratch()) |columns| if (columns.containerAt(owner) != null) return .{ .is_lifted = true };
        const clamp = wrapping.clamp;
        const is_own = parents[t] == owner;
        const own_rows: ?u32 = if (run.max_lines == Tape.paragraph_lines or run.declared.is_clamped) null else run.max_lines;
        if (is_own and own_rows != null and !clamp.is_important) return null;
        const point = if (tape.layout_scratch.?.clamp) |points| points.pointOf(owner) else null;
        const budget = (if (point) |found| found.lines else clamp.most()) -| before;
        const most = if (is_own) budget else @min(own_rows orelse wrap.Cut.unlimited, budget);
        return .{
            .max_rows = most,
            .has_ellipsis = clamp.has_ellipsis,
            .goes_on = (if (point) |found| found.is_after_line and budget != 0 else has_after) and most <= try rowsOf(system, gpa, tape, t, scale, frame, may_shape),
        };
    }
    return null;
}

/// Whether every text of `tape` that a block's clamp counts has the height
/// that its clamp leaves it at the widths the last layout gave the texts
/// before it. Layout sizes some texts before it places the ones before
/// them, so a layout that leaves one otherwise lays out again, and then
/// finds each width where the last left it. Asserts that the tape was laid
/// out in frame `frame`.
pub fn isClampSettled(system: anytype, gpa: Allocator, tape: *Tape, scale: f32, frame: u32) @TypeOf(system.*).Error!bool {
    const spacings = tape.spacings orelse return true;
    const nodes = tape.nodes.slice();
    for (nodes.items(.kind), nodes.items(.payload), nodes.items(.rect), 0..) |kind, payload, rect, n| {
        if (kind != .text) continue;
        const run = tape.texts.items[payload];
        if (run.spacing == .none or !spacings.get(run.spacing).wrapping.isClamped()) continue;
        const is_anchor = run.max_lines == Tape.paragraph_lines;
        if (!is_anchor and isRun(tape, @intCast(n))) continue;
        const placed = lineSize(tape, @intCast(n), rect);
        const width = if (is_anchor) placedWidth(tape, payload, placed.w, scale) else placed.w;
        const size = try measure(system, gpa, tape, payload, scale, frame, width);
        if (@abs(size.h - placed.h) > 1 / scale) return false;
    }
    return true;
}

/// How large `rect`, that of text `n` of `tape`, is along its lines and across
/// them.
fn lineSize(tape: *const Tape, n: u32, rect: geometry.Rect) geometry.Size {
    const lines: css_flows.Lines = .of(tape, n);
    return if (lines.mode.isOrthogonal(lines.frame)) .{ .w = rect.h, .h = rect.w } else .{ .w = rect.w, .h = rect.h };
}

/// The width that the lines of the paragraph that text `index` of `tape`
/// anchors are cut at in the box layout gave it, `width` wide.
fn placedWidth(tape: *const Tape, index: u32, width: f32, scale: f32) f32 {
    const paragraphs = tape.paragraphScratch() orelse return width;
    const p = paragraphs.paragraphOfAnchor(index) orelse return width;
    return paragraphs.kept.items[p].placedLimit(width * scale) / scale;
}

/// Whether text `n` of `tape`, which is no anchor, is a run of a paragraph,
/// whose rows are lines of the paragraph's anchor.
fn isRun(tape: *const Tape, n: u32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    const parents = tape.nodes.items(.parent);
    var around = parents[n];
    while (paragraphs.paragraphOfNode(around) == null) : (around = parents[around]) {
        if (around == parents[around] or position.hasOwnLines(tape, around)) return false;
    }
    return true;
}

/// Whether text `run` counts its rows against the clamp of the element
/// whose `clamp_owner` is `owner`.
fn isClampedBy(tape: *const Tape, run: Tape.Text, owner: u17) bool {
    if (run.spacing == .none) return false;
    const wrapping = tape.spacings.?.get(run.spacing).wrapping;
    return wrapping.isClamped() and wrapping.clamp_owner == owner;
}

/// How many rows the text at element `n` of `tape` shows at the width
/// layout gave it, by its own fields and with no clamp of a block around
/// it: the lines of the paragraph it anchors, or the rows of a text. A
/// text that layout gave no width shows none.
pub fn rowsOf(system: anytype, gpa: Allocator, tape: *Tape, n: u32, scale: f32, frame: u32, comptime may_shape: bool) @TypeOf(system.*).Error!u32 {
    const width = lineSize(tape, n, tape.nodes.items(.rect)[n]).w;
    if (width <= 0) return 0;
    const index = tape.nodes.items(.payload)[n];
    const run = &tape.texts.items[index];
    if (run.max_lines == Tape.paragraph_lines) {
        const paragraphs = tape.paragraphScratch() orelse return 0;
        const p = paragraphs.paragraphOfAnchor(index) orelse return 0;
        const kept = &paragraphs.kept.items[p];
        const limit = kept.placedLimit(width * scale);
        if (may_shape and kept.limit != limit) {
            const node = turnParagraph(tape, index);
            defer if (node) |paragraph| css_flows.turnContent(tape, paragraph, true);
            while (true) {
                try shapeParagraph(system, gpa, tape, paragraphs, p, scale, limit);
                try layOutParagraph(tape, paragraphs, p, limit, scale, .{ .max_rows = kept.lines.max_lines, .goes_on = kept.lines.goes_on, .is_lifted = !kept.lines.wrapping.isClamped(), .trim = kept.lines.trim });
                if (paragraphs.firsts.items.len == 0 or !typographic.isUnsettled(paragraphs, p, limit)) break;
                if (run.spacing != .none) kept.lines.trim = try trimOf(system, gpa, tape, index, scale);
            }
        }
        return kept.lines.natural_count;
    }
    if (may_shape) try find(system, gpa, tape, run, scale, frame) else if (!system.lines.isLive(run.line)) return 0;
    const cut = cutOf(run.*);
    const line = system.lines.at(run.line);
    // Rows that a fallback face makes taller are not all one line height,
    // so the line counts them.
    if (line.tall != null) {
        line.cut(cutWidth(cut, width, scale), cut);
        return line.row_count;
    }
    const size = system.measure(run.line, cutWidth(cut, width, scale), cut);
    return @intFromFloat(@round(size.h / line.line_height));
}

/// The width in device pixels that the rows of a text in a box `width`
/// logical pixels wide are cut for, or null when the box's width changes
/// nothing.
fn cutWidth(cut: wrap.Cut, width: ?f32, scale: f32) ?f32 {
    if (!cut.isWidthBound()) return null;
    return if (width) |logical| logical * scale else null;
}

/// The size of the content box of the paragraph that text `index` of `tape`
/// anchors, in logical pixels, laid out `width` wide or with no width. The
/// paragraph is shaped again only when what shaping reads changed, and cut
/// again only when that, its width or its alignment did. Where each element
/// inside it goes is left in the tape for layout to read.
fn measureParagraph(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    index: u32,
    scale: f32,
    width: ?f32,
) @TypeOf(system.*).Error!geometry.Size {
    const paragraphs = tape.paragraphScratch() orelse return .{};
    const p = paragraphs.paragraphOfAnchor(index) orelse return .{};
    const limit = if (width) |logical| paragraphs.kept.items[p].limitFor(logical * scale) else std.math.inf(f32);
    // A clamp of a block around the paragraph counts the lines of the
    // texts before it, which a paragraph with no width has not.
    var clamped: Clamped = if (tape.texts.items[index].spacing != .none)
        try paragraphClamp(system, gpa, tape, index, scale, width != null)
    else
        .{};
    // A first line whose look moves glyphs, and lines that scale to their
    // width, take the content laid out more than once
    // (`typographic.isUnsettled`). Each pass is inlined here: when LLVM
    // left `shapeParagraph` out of line, a paragraph that did not change cost
    // about 380 instructions more a frame.
    while (true) {
        try @call(.always_inline, shapeParagraph, .{ system, gpa, tape, paragraphs, p, scale, limit });
        try @call(.always_inline, layOutParagraph, .{ tape, paragraphs, p, limit, scale, clamped });
        if (paragraphs.firsts.items.len == 0 or !typographic.isUnsettled(paragraphs, p, limit)) break;
        // The edges follow the size of the first line and of the last.
        if (tape.texts.items[index].spacing != .none) clamped.trim = try trimOf(system, gpa, tape, index, scale);
    }
    const size = paragraphs.kept.items[p].lines.size;
    return .{ .w = size.w / scale, .h = size.h / scale };
}

/// What the clamp of a block around the paragraph that text `index` of
/// `tape` anchors leaves it, as `clampOf` works it out, for a paragraph
/// that `has_width`, and the edges its lines are cut to, as `trimOf`
/// finds them. Out of line, as few paragraphs are clamped or trimmed, and
/// it reads the frame from the anchor, which `find` marked.
noinline fn paragraphClamp(system: anytype, gpa: Allocator, tape: *Tape, index: u32, scale: f32, has_width: bool) @TypeOf(system.*).Error!Clamped {
    var clamped: Clamped = .{};
    const wrapping = tape.spacings.?.get(tape.texts.items[index].spacing).wrapping;
    const is_balanced = wrapping.style == .balance and wrapping.isClamped();
    if (has_width) clamped = try clampOf(system, gpa, tape, index, scale, tape.texts.items[index].used, true) orelse .{};
    clamped.trim = try trimOf(system, gpa, tape, index, scale);
    clamped.is_unbalanced = is_balanced and css_clamp.isUnsettled(tape);
    return clamped;
}

/// The edges `text-box-trim` cuts the lines of the paragraph that text
/// `index` of `tape` anchors to, in device pixels (css-inline-3 §5.3): the
/// start where it holds the first formatted line of an element that trims
/// its start, and the end for the last line and the end.
/// `text-box-edge` names each edge's metric (§5.2), in whole pixels. The start
/// takes the font a sheet's `::first-line` gives (css-pseudo-4 §2.3), and both
/// the factor at which `text-fit` scales their line.
fn trimOf(system: anytype, gpa: Allocator, tape: *const Tape, index: u32, scale: f32) @TypeOf(system.*).Error!inline_layout.Trim {
    const run = tape.texts.items[index];
    const box = tape.spacings.?.get(run.spacing).text_box;
    if (!box.isTrimmed()) return .{};
    const trims_start = box.trims_start and holdsEdgeLine(tape, index, box.start_owner, .first);
    const trims_end = box.trims_end and holdsEdgeLine(tape, index, box.end_owner, .last);
    const in_columns = tape.columnScratch() != null;
    if (!trims_start and !trims_end and !in_columns) return .{};
    const shown = typographic.edgeRuns(tape, index, run);
    return .{
        .over = if (trims_start) .fromPixels(try edgeOf(system, gpa, tape, box, shown.first, scale, .start)) else .none,
        .under = if (trims_end) .fromPixels(try edgeOf(system, gpa, tape, box, shown.last, scale, .end)) else .none,
        .column_over = if (in_columns and box.trims_start) .fromPixels(try edgeOf(system, gpa, tape, box, shown.any, scale, .start)) else .none,
        .column_under = if (in_columns and box.trims_end) .fromPixels(try edgeOf(system, gpa, tape, box, shown.any, scale, .end)) else .none,
    };
}

/// The distance from the baseline of a line of `run` to the edge of `box` at
/// `side` of the block, which is line-under at the start of `vertical-lr`.
fn edgeOf(system: anytype, gpa: Allocator, tape: *const Tape, box: style_text_spacing.TextBox, run: Tape.Text, scale: f32, side: enum { start, end }) @TypeOf(system.*).Error!f32 {
    const writing = writingOf(tape, run);
    const drop = if (vertical.isCentral(writing)) vertical.alphabeticDrop(system.fontMetrics(try faceOf(system, gpa, tape, run), run.size * scale)) else 0;
    const is_over = (side == .start) != writing.mode.hasFlippedLines();
    return if (is_over) try overOf(system, gpa, tape, box, run, scale) - drop else try underOf(system, gpa, tape, box, run, scale) + drop;
}

/// The distance from the alphabetic baseline up to the over edge of `box`,
/// that of a text in the font of `run`.
fn overOf(system: anytype, gpa: Allocator, tape: *const Tape, box: style_text_spacing.TextBox, run: Tape.Text, scale: f32) @TypeOf(system.*).Error!f32 {
    const px = run.size * scale;
    const face = try faceOf(system, gpa, tape, run);
    return switch (box.over) {
        .text => @round(system.fontMetrics(face, px).ascent),
        .cap => system.capHeight(face, px),
        .ex => system.xHeight(face, px),
    };
}

/// The distance from the alphabetic baseline down to the under edge of `box`.
fn underOf(system: anytype, gpa: Allocator, tape: *const Tape, box: style_text_spacing.TextBox, run: Tape.Text, scale: f32) @TypeOf(system.*).Error!f32 {
    return switch (box.under) {
        .text => @round(system.fontMetrics(try faceOf(system, gpa, tape, run), run.size * scale).descent),
        .alphabetic => 0,
    };
}

/// Cuts the content area of `made`, the inline box at element `n` with the
/// font of `run`, to the edges that its own `text-box-trim` names. Its
/// padding and its border go with the edge, and the line keeps its height
/// (css-inline-3 §6.2).
noinline fn trimBox(system: anytype, gpa: Allocator, tape: *const Tape, run: Tape.Text, n: u32, scale: f32, made: *inline_layout.Box) @TypeOf(system.*).Error!void {
    const cuts = try cutsOf(system, gpa, tape, run, n, scale, made.*);
    made.padding.top -= cuts[0];
    made.padding.bottom -= cuts[1];
}

/// How far `trimBox` moves the edges of `made` at the start of the block and at
/// its end.
fn cutsOf(system: anytype, gpa: Allocator, tape: *const Tape, run: Tape.Text, n: u32, scale: f32, made: inline_layout.Box) @TypeOf(system.*).Error![2]f32 {
    const box = tape.spacings.?.get(run.spacing).text_box;
    const owner = style_text_spacing.TextBox.ownerOf(n);
    const start, const end = if (writingOf(tape, run).mode.hasFlippedLines()) .{ made.descent, made.ascent } else .{ made.ascent, made.descent };
    return .{
        if (box.trims_start and box.start_owner == owner) start - try edgeOf(system, gpa, tape, box, run, scale, .start) else 0,
        if (box.trims_end and box.end_owner == owner) end - try edgeOf(system, gpa, tape, box, run, scale, .end) else 0,
    };
}

/// Moves the edges that `text-box-trim` cuts `made`, the inline box at element
/// `n`, to from where the font of `run` with the metrics `before` has them to
/// where that of `shown` does, whose metrics it has.
pub noinline fn retrimBox(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    runs: struct { run: Tape.Text, shown: Tape.Text },
    n: u32,
    scale: f32,
    before: inline_layout.Box,
    made: *inline_layout.Box,
) @TypeOf(system.*).Error!void {
    if (!tape.spacings.?.get(runs.run.spacing).text_box.isTrimmed()) return;
    const old = try cutsOf(system, gpa, tape, runs.run, n, scale, before);
    const new = try cutsOf(system, gpa, tape, runs.shown, n, scale, made.*);
    made.padding.top += old[0] - new[0];
    made.padding.bottom += old[1] - new[1];
}

/// Whether text `index` of `tape` holds the first formatted line, or the
/// last, of the element whose index ends in `owner`, which trims that
/// edge: whether it is the first, or the last, text in flow inside that
/// element, with no border and no padding between its line and the
/// element's edge, which leave the trim no effect (css-inline-3 §5.3), and
/// no block in flow without a line between them. A float and a box out of
/// flow hold no line of the element's.
fn holdsEdgeLine(tape: *const Tape, index: u32, owner: u16, comptime edge: enum { first, last }) bool {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    const parents = nodes.items(.parent);
    const ends = nodes.items(.end);
    const layouts = nodes.items(.layout);
    var element: u32 = owner;
    // `owner` holds the low bits of the element's index.
    while (element < kinds.len) : (element += 1 << @bitSizeOf(@TypeOf(owner))) {
        if (kinds[element] != .box) continue;
        var found: ?u32 = null;
        var is_inside = false;
        var n = element + 1;
        while (n < ends[element]) {
            const at = n;
            n += 1;
            if (kinds[at] != .text) {
                if (kinds[at] == .box and (inline_layout.floatOf(tape, at) != .none or inline_layout.isOutOfFlow(tape, at))) n = ends[at];
                continue;
            }
            // The runs of a paragraph are lines of its anchor.
            if (tape.texts.items[payloads[at]].max_lines == Tape.paragraph_lines) n = ends[parents[at]];
            is_inside = is_inside or payloads[at] == index;
            if (edge == .first and found != null) continue;
            found = at;
        }
        if (!is_inside) continue;
        const holder = found.?;
        if (payloads[holder] != index) return false;
        var around = parents[holder];
        while (around != element) : (around = parents[around]) {
            const padding = layouts[around].padding;
            if ((if (edge == .first) padding.top else padding.bottom) != 0) return false;
            // The first formatted line of a block is that of its first
            // block-level child in flow (CSS 2.2 §5.12.1), and the last
            // that of its last, so a block with no line before this one,
            // or after it, leaves the element none to trim.
            const parent = parents[around];
            var c = if (edge == .first) parent + 1 else ends[around];
            const stop = if (edge == .first) around else ends[parent];
            while (c < stop) : (c = ends[c]) {
                if (kinds[c] != .box or !inline_layout.isDisplayed(tape, c)) continue;
                if (inline_layout.floatOf(tape, c) == .none and !inline_layout.isOutOfFlow(tape, c)) return false;
            }
        }
        return true;
    }
    return false;
}

/// Builds the content of paragraph `p` of `tape` again, unless what it was
/// built from is as it was. The percents of its inline boxes are of `limit`,
/// its width in device pixels, and of nothing where that is infinite, as it is
/// while its content sizes it (css-sizing-3 §5.2.1).
fn shapeParagraph(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    scale: f32,
    limit: f32,
) @TypeOf(system.*).Error!void {
    const kept = &paragraphs.kept.items[p];
    if (kept.is_shaped) {
        var same: Compare = .{ .noted = kept.inputs.items };
        // In line, as LLVM took it before `measureParagraph` asked for a
        // clamp, after which it left it out of line.
        if (@call(.always_inline, visitInputs, .{ tape, paragraphs, p, scale, limit, &same })) {
            if (same.isAtEnd() and (kept.atomics.items.len == 0 or try keepsBaselines(system, gpa, tape, paragraphs, p, scale))) return;
        } else |err| switch (err) {
            error.InputChanged => {},
        }
    }
    kept.is_shaped = false;
    kept.limit = std.math.nan(f32);
    // Out of line: it runs only when the paragraph changed, and inlined it
    // left the comparison above too few registers, which cost a paragraph
    // that did not change about twenty-five instructions a frame.
    try @call(.never_inline, buildParagraph, .{ system, gpa, tape, paragraphs, p, scale, limit });
    kept.inputs.clearRetainingCapacity();
    var note: Note = .{ .gpa = paragraphs.gpa, .inputs = &kept.inputs };
    try @call(.always_inline, visitInputs, .{ tape, paragraphs, p, scale, limit, &note });
    kept.contents +%= 1;
    kept.is_shaped = true;
}

/// Whether each atomic inline of paragraph `p` has its baseline, and each
/// block-level box its place, as the paragraph was built with them. What moves
/// inside one may leave its size as it was, which is all that layout compares.
/// Out of line, as few paragraphs hold one.
noinline fn keepsBaselines(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *const inline_layout.Scratch,
    p: u32,
    scale: f32,
) @TypeOf(system.*).Error!bool {
    const kept = &paragraphs.kept.items[p];
    const declared = paragraphs.declared.items[p];
    const atomics = kept.atomics.items;
    var met: usize = 0;
    for (kept.shaped.units.items) |*unit| {
        // The annotation of a ruby is an atomic inline without a unit.
        while (met < atomics.len and atomics[met] < unit.element) met += 1;
        if (met == atomics.len) break;
        if (unit.element != atomics[met]) continue;
        met += 1;
        if (try atomicAscent(system, gpa, tape, paragraphs, kept, declared, declared.node + unit.element, unit.height, scale) != unit.ascent) return false;
    }
    return block_item.keepsPlaces(kept, scale);
}

/// Hands `sink` everything that building the content of paragraph `p` reads,
/// as bytes: the scale, and for each element inside it its kind, place in the
/// tree, and what shaping and line layout read. Colors are left out, since
/// they change no glyph. A sink declares `update`, as `std.hash.Wyhash` does,
/// and the `Error` with which it ends the walk, so the same walk notes the
/// inputs once and compares them every render after, which cost a sixth of
/// hashing every byte. The bytes of the texts come after the elements, whose
/// values say how long each text is.
fn visitInputs(tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32, scale: f32, limit: f32, sink: anytype) @TypeOf(sink.*).Error!void {
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const payloads = nodes.items(.payload);
    const layouts = nodes.items(.layout);
    const texts = tape.texts.items;
    // Where an element declared a direction, each run may read its own way,
    // and the runs' directions are inputs too. Elsewhere every run reads as
    // the anchor does.
    if (declaresDirection(tape)) {
        for (declared.node + 1..ends[declared.node]) |n| {
            if (kinds[n] == .text) try sinkValue(sink, @as(u8, @bitCast(tape.texts.items[payloads[n]].bidi)));
        }
    }
    if (paragraphs.is_trimming) {
        try sinkValue(sink, paragraphs.placeOf(declared.node));
        if (paragraphs.has_rubies) try ruby.visitInputs(tape, declared, sink);
    }
    try sinkValue(sink, scale);
    try sinkValue(sink, [3]u8{ @backingInt(declared.text_align), @backingInt(embeddingOf(tape, paragraphs, declared)), @as(u8, @bitCast(tape.texts.items[declared.anchor].bidi)) });
    // Where the bytes of the texts end, which follow the anchor's in one piece
    // unless something else kept bytes between two texts.
    const bytes_start = texts[declared.anchor].start;
    var bytes_end = bytes_start;
    var is_apart = false;
    for (declared.node + 1..ends[declared.node]) |n| {
        const kind = @backingInt(kinds[n]);
        const declares = paragraphs.placeOf(@intCast(n));
        const place: [2]u32 = .{ ends[n] - @as(u32, @intCast(n)), @truncate(declares >> 32) };
        // A text, which most elements are, is one value of at most 32 bytes,
        // the longest that `std.mem.eql` compares in line. It has no vertical
        // alignment.
        if (kinds[n] != .text) try sinkValue(sink, place ++ [_]u32{ kind, @truncate(declares) });
        switch (kinds[n]) {
            .text => {
                const run = &texts[payloads[n]];
                try sinkValue(sink, place ++ [_]u32{
                    @bitCast([_]u8{ kind, @backingInt(run.font.weight), @intFromBool(run.font.italic), 0 }),
                    @backingInt(run.font.family),
                    @bitCast(run.size),
                    @bitCast(run.line_height),
                    run.len,
                });
                if (run.start != bytes_end) {
                    @branchHint(.unlikely);
                    is_apart = true;
                }
                bytes_end = run.start + run.len;
            },
            .box => {
                const edges = inlineEdges(tape, @intCast(n), layouts[n].padding, scale, limit);
                try sinkValue(sink, [6]f32{ edges.padding.top, edges.padding.right, edges.padding.bottom, edges.padding.left, edges.margin[0], edges.margin[1] });
            },
            .icon => try sinkValue(sink, iconSize(layouts[n])),
            .slot => {
                const offset = n - declared.node - 1;
                const size: geometry.Size = if (offset < kept.sizes.items.len) kept.sizes.items[offset] else .{};
                try sinkValue(sink, size);
            },
        }
    }
    if (tape.rare_layouts.items.len != 0 or tape.layout_scratch.?.position != null) try visitPlaces(tape, declared, sink);
    if (is_apart) try visitBytes(tape, declared, sink) else try sink.update(tape.bytes.items[bytes_start..bytes_end]);
    if (tape.spacings != null) try visitSpacings(tape, declared, sink);
    if (paragraphs.firsts.items.len != 0) try typographic.visitInputs(paragraphs, p, sink);
}

/// Hands `sink` what each box of the paragraph `declared` that is more than an
/// inline box on its lines is there. Only a box with a record of a layout or of
/// a position can be, so the walk is of the records.
noinline fn visitPlaces(tape: *const Tape, declared: Tape.Paragraph, sink: anytype) @TypeOf(sink.*).Error!void {
    const end = tape.nodes.items(.end)[declared.node];
    const rare_layouts = tape.rare_layouts.items;
    for (rare_layouts[std.sort.upperBound(Tape.RareLayout, rare_layouts, declared.node, orderRareLayout)..]) |*record| {
        if (record.node >= end) break;
        try visitPlace(tape, declared.node, record.node, sink);
    }
    const positions = tape.declaredPositions();
    for (positions[std.sort.upperBound(Tape.Position, positions, declared.node, orderPosition)..]) |*record| {
        if (record.node >= end) break;
        try visitPlace(tape, declared.node, record.node, sink);
    }
}

fn visitPlace(tape: *const Tape, paragraph: u32, n: u32, sink: anytype) @TypeOf(sink.*).Error!void {
    if (tape.nodes.items(.kind)[n] != .box) return;
    const level = inline_layout.levelOf(tape, n);
    const side = inline_layout.floatOf(tape, n);
    const is_out = inline_layout.isOutOfFlow(tape, n);
    if (level == .box and side == .none and !is_out) return;
    try sinkValue(sink, [_]u32{ n - paragraph, @bitCast([_]u8{ @backingInt(level), @backingInt(side), @intFromBool(is_out), 0 }) });
}

fn orderPosition(n: u32, record: Tape.Position) std.math.Order {
    return std.math.order(n, record.node);
}

/// Hands `sink` the bytes of the texts of the paragraph `declared`, those
/// that lie one after another in one piece.
noinline fn visitBytes(tape: *const Tape, declared: Tape.Paragraph, sink: anytype) @TypeOf(sink.*).Error!void {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    const texts = tape.texts.items;
    const bytes = tape.bytes.items;
    var start = texts[declared.anchor].start;
    var end = start;
    for (declared.node + 1..nodes.items(.end)[declared.node]) |n| {
        if (kinds[n] != .text) continue;
        const run = &texts[payloads[n]];
        if (run.start != end) {
            @branchHint(.unlikely);
            try sink.update(bytes[start..end]);
            start = run.start;
        }
        end = run.start + run.len;
    }
    try sink.update(bytes[start..end]);
}

/// Hands `sink` the spacing of each run of the paragraph `declared`, as the
/// window's table names it, only where the window has a table: in the walk of
/// every run, it cost a paragraph that did not change about ten instructions a
/// run. A table made after the paragraph was noted makes it build once more.
/// Out of line, as few windows set a spacing.
noinline fn visitSpacings(tape: *const Tape, declared: Tape.Paragraph, sink: anytype) @TypeOf(sink.*).Error!void {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    for (declared.node + 1..nodes.items(.end)[declared.node]) |n| {
        if (kinds[n] == .text) try sinkValue(sink, tape.texts.items[payloads[n]].spacing);
    }
}

fn sinkValue(sink: anytype, value: anytype) @TypeOf(sink.*).Error!void {
    return sink.update(std.mem.asBytes(&value));
}

/// A sink of `visitInputs` that ends the walk at the first input that is not
/// the one noted.
const Compare = struct {
    noted: []const u8,
    at: usize = 0,

    pub const Error = error{InputChanged};

    pub fn update(compare: *Compare, bytes: []const u8) Error!void {
        const end = compare.at + bytes.len;
        if (end > compare.noted.len or !std.mem.eql(u8, compare.noted[compare.at..end], bytes)) return error.InputChanged;
        compare.at = end;
    }

    /// Whether the walk met all that is noted.
    fn isAtEnd(compare: *const Compare) bool {
        return compare.at == compare.noted.len;
    }
};

/// A sink of `visitInputs` that notes the inputs, for `Compare` to read.
const Note = struct {
    gpa: Allocator,
    inputs: *std.ArrayList(u8),

    pub const Error = Allocator.Error;

    pub fn update(note: *Note, bytes: []const u8) Error!void {
        return note.inputs.appendSlice(note.gpa, bytes);
    }
};

/// The size an icon declared, as `Ui.icon` declares one: a fixed width and
/// height.
fn iconSize(layout: Tape.Layout) geometry.Size {
    const width: f32 = switch (layout.width) {
        .fixed => |length| length,
        else => 0,
    };
    const height: f32 = switch (layout.height) {
        .fixed => |length| length,
        else => 0,
    };
    return .{ .w = width, .h = height };
}

/// What an inline box keeps clear around its content, in logical pixels: its
/// padding, and its left and right margins.
pub const InlineEdges = struct { padding: geometry.Edges, margin: [2]f32 = .{ 0, 0 } };

/// The edges of inline box `n`, whose padding has the lengths `padding`, in a
/// paragraph `limit` device pixels wide. An `auto` margin takes no room (CSS
/// 2.2 §10.3.1).
pub fn inlineEdges(tape: *const Tape, n: u32, padding: geometry.Edges, scale: f32, limit: f32) InlineEdges {
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return .{ .padding = padding };
    const margin = &rare_layouts[found].margin;
    if (rare_layouts[found].lengths != Tape.RareLayout.none or margin.left == .percent or margin.right == .percent) {
        return inlineShares(tape, &rare_layouts[found], padding, if (std.math.isInf(limit)) 0 else limit / scale);
    }
    return .{ .padding = padding, .margin = .{ fixedLength(margin.left), fixedLength(margin.right) } };
}

/// `inlineEdges` for a box that may have shares of `basis`, the paragraph's
/// width in logical pixels. Out of line, as few inline boxes have any.
noinline fn inlineShares(tape: *const Tape, record: *const Tape.RareLayout, padding: geometry.Edges, basis: f32) InlineEdges {
    const none: style.Lengths = .{};
    const lengths = tape.lengthsOf(record) orelse &none;
    const added = lengths.paddingIn(basis);
    const offsets = lengths.marginIn(basis);
    var edges: InlineEdges = .{ .padding = padding };
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        @field(edges.padding, side) = @max(@field(padding, side) + @field(added, side), 0);
    }
    for (&edges.margin, [_]style.Length{ record.margin.left, record.margin.right }, [_]f32{ offsets.left, offsets.right }) |*edge, margin, offset| {
        edge.* = if (margin == .percent) margin.percent * basis + offset else fixedLength(margin);
    }
    return edges;
}

fn orderRareLayout(n: u32, flexbox: Tape.RareLayout) std.math.Order {
    return std.math.order(n, flexbox.node);
}

fn fixedLength(length: anytype) f32 {
    return switch (length) {
        .fixed => |value| value,
        else => 0,
    };
}

/// The metrics of the font of `run` at `scale`, as a box of
/// `layout/inline.zig` holds them: rounded to whole pixels as a line rounds
/// them, with the line height the run states or the font's own.
pub inline fn boxMetrics(system: anytype, gpa: Allocator, tape: *const Tape, run: Tape.Text, scale: f32) @TypeOf(system.*).Error!inline_layout.Box {
    return metricsIn(system, tape, try faceOf(system, gpa, tape, run), run, scale);
}

/// `boxMetrics` for a run in `face`.
pub fn metricsIn(system: anytype, tape: *const Tape, face: text.FontId, run: Tape.Text, scale: f32) inline_layout.Box {
    if (run.spacing == .none) return facedMetrics(system, face, run, scale);
    return writtenMetrics(system, tape, face, run, scale);
}

/// `metricsIn` for a run that may set in a vertical line: from the baseline
/// that its writing gives the line. Out of line, as few runs set a spacing.
noinline fn writtenMetrics(system: anytype, tape: *const Tape, face: text.FontId, run: Tape.Text, scale: f32) inline_layout.Box {
    var made = facedMetrics(system, face, run, scale);
    if (!vertical.isCentral(writingOf(tape, run))) return made;
    const central = vertical.centered(.{ .ascent = made.ascent, .descent = made.descent, .line_gap = 0 });
    made.ascent = central.ascent;
    made.descent = central.descent;
    made.is_normal = false;
    return made;
}

/// `boxMetrics` from the alphabetic baseline, whatever baseline the line of
/// `run` has.
pub fn alphabeticMetrics(system: anytype, gpa: Allocator, tape: *const Tape, run: Tape.Text, scale: f32) @TypeOf(system.*).Error!inline_layout.Box {
    return facedMetrics(system, try faceOf(system, gpa, tape, run), run, scale);
}

inline fn facedMetrics(system: anytype, face: text.FontId, run: Tape.Text, scale: f32) inline_layout.Box {
    const px = run.size * scale;
    const metrics = system.fontMetrics(face, px);
    const ascent = @round(metrics.ascent);
    const descent = @round(metrics.descent);
    return .{
        .element = 0,
        .parent = 0,
        .ascent = ascent,
        .descent = descent,
        // A line height the run states grows with the text scale, as
        // its font does.
        .line_height = lineHeightOf(run, scale * system.text_scale, ascent + descent + @round(metrics.line_gap)),
        .is_normal = style_line_height.of(run.line_height, run.size) <= 0,
        .x_height = system.xHeight(face, px),
        .size = px,
        .first = 0,
        .end = 0,
        .start_x = 0,
        .end_x = 0,
    };
}

/// The face that `run` of `tape` is drawn in, which its metrics are of: that
/// of its font, or the one a variant of its font chooses.
pub inline fn faceOf(system: anytype, gpa: Allocator, tape: *const Tape, run: Tape.Text) @TypeOf(system.*).Error!text.FontId {
    if (run.spacing == .none) return system.matchFont(gpa, run.font);
    return variantFace(system, gpa, tape, run);
}

/// `faceOf` for a run that may have a variant. Out of line, as few texts set
/// a spacing.
noinline fn variantFace(system: anytype, gpa: Allocator, tape: *const Tape, run: Tape.Text) @TypeOf(system.*).Error!text.FontId {
    return system.matchVariant(gpa, run.font, &tape.spacings.?.get(run.spacing).variant);
}

/// The distance from one baseline to the next of `run` in device pixels at
/// `scale`, with its fraction, as a line keeps it, or `normal` where the
/// run takes what its font's metrics give. A number multiplies the run's
/// own size (CSS 2.2 §10.8.1).
pub fn lineHeightOf(run: Tape.Text, scale: f32, normal: f32) f32 {
    const distance = style_line_height.of(run.line_height, run.size);
    return if (distance > 0) distance * scale else normal;
}

/// Whether a forced break at the end of the paragraph that text `anchor`
/// of `tape` anchors ends its last line and starts no other: whether a
/// sheet says how the paragraph wraps, as `inline_layout.Builder` has it.
fn endsAtBreak(tape: *const Tape, anchor: u32) bool {
    const id = tape.texts.items[anchor].spacing;
    return id != .none and !tape.spacings.?.get(id).wrapping.isNone();
}

/// The run whose font an inline box at element `n` takes its metrics from: a
/// text that sets none of the font, the weight, the size and the line height
/// itself, and so shows what the box hands down. A text right inside the box
/// comes before one inside a box in it, which may set its own.
pub fn boxRun(tape: *const Tape, n: u32) ?Tape.Text {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    const ends = nodes.items(.end);
    var c = n + 1;
    while (c < ends[n]) : (c = ends[c]) {
        if (kinds[c] == .text and takesFont(tape.texts.items[payloads[c]].own)) return tape.texts.items[payloads[c]];
    }
    for (n + 1..ends[n]) |inside| {
        if (kinds[inside] == .text and takesFont(tape.texts.items[payloads[inside]].own)) return tape.texts.items[payloads[inside]];
    }
    return null;
}

fn takesFont(own: Tape.Own) bool {
    return !own.font and !own.weight and !own.size and !own.line_height;
}

/// Builds the content of paragraph `p` of `tape`: its text, its units and
/// boxes from the elements inside it, and its glyphs and breaks from shaping
/// each item. A paragraph with a first line or a first letter has its runs
/// split by `typographic.splitUnits`. One function for both, since a second
/// copy kept LLVM from inlining `System.item` into the one every other
/// paragraph uses. The percents of an inline box are of `limit`, as
/// `inlineEdges` takes them.
fn buildParagraph(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    scale: f32,
    limit: f32,
) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const shaped = &kept.shaped;
    shaped.clearRetainingCapacity();
    shaped.scale = scale;
    const edges = &paragraphs.edges;
    const open = &paragraphs.open_boxes;
    edges.clearRetainingCapacity();
    open.clearRetainingCapacity();
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const payloads = nodes.items(.payload);
    const parents = nodes.items(.parent);
    const layouts = nodes.items(.layout);
    const first = declared.node;

    var root = try boxMetrics(system, gpa, tape, tape.texts.items[declared.anchor], scale);
    root.element = 0;
    try shaped.boxes.append(own_gpa, root);
    try open.append(own_gpa, 0);
    kept.floats.clearRetainingCapacity();
    kept.atomics.clearRetainingCapacity();
    kept.outs.clearRetainingCapacity();
    var floated_end: u32 = 0;
    const firsts: ?inline_layout.Firsts = if (paragraphs.firsts.items.len != 0) paragraphs.firstsOf(first) else null;
    const is_transforming = firsts != null and typographic.isTransforming(firsts.?);
    const is_trimming = paragraphs.is_trimming;
    kept.lines.rubies.clearRetainingCapacity();
    kept.lines.gaps.clearRetainingCapacity();
    kept.lines.blocks.clearRetainingCapacity();
    if (is_trimming) {
        try white_space_trim.gather(own_gpa, tape, declared, paragraphs, &paragraphs.cuts);
        if (paragraphs.has_rubies) try ruby.gather(own_gpa, tape, declared, &kept.lines.rubies, paragraphs.cuts.items, &paragraphs.unbroken);
    }
    const is_rare = is_transforming or is_trimming;
    // The anchor is the first element inside, and is no run.
    for (first + 2..ends[first]) |c| {
        const n: u32 = @intCast(c);
        if (n < floated_end) continue;
        try closeBoxes(own_gpa, kept, edges, open, ends, first, n);
        const box = open.items[open.items.len - 1];
        const offset: u32 = @intCast(shaped.text.items.len);
        switch (kinds[n]) {
            .text => {
                const run = tape.texts.items[payloads[n]];
                var metrics = try boxMetrics(system, gpa, tape, run, scale);
                // The parent of a text makes no box where that around the text is
                // another element's. The text then stretches no line past the
                // height that box gives it (css-display-3 §2.5).
                const around = &shaped.boxes.items[box];
                if (parents[n] != first + around.element and !run.own.line_height and !around.is_normal) {
                    metrics.line_height = 0;
                    metrics.is_normal = false;
                }
                try shaped.units.append(own_gpa, .{
                    .element = n - first,
                    .box = box,
                    .first = 0,
                    .end = 0,
                    .size = system.keySize(run.size * scale),
                    .ascent = metrics.ascent,
                    .descent = metrics.descent,
                    .line_height = metrics.line_height,
                    .is_normal = metrics.is_normal,
                    .text_start = offset,
                    .text_end = offset + run.len,
                });
                if (is_rare) {
                    const bytes = white_space_trim.keptOf(paragraphs.cuts.items, n, tape.textBytes(run));
                    if (is_transforming)
                        try typographic.appendRun(own_gpa, tape, declared, firsts.?, n, bytes, shaped, typographic.lineEnd(kept, firsts.?))
                    else
                        try appendShown(own_gpa, tape, run, bytes, shaped, first);
                } else if (run.spacing != .none) {
                    try appendShown(own_gpa, tape, run, tape.textBytes(run), shaped, first);
                } else {
                    try shaped.text.appendSlice(own_gpa, tape.textBytes(run));
                }
            },
            .box => {
                const side = inline_layout.floatOf(tape, n);
                if (side != .none) {
                    if (!paragraphs.has_rubies or !ruby.isAnnotation(tape, first)) try appendFloat(own_gpa, kept, n - first, box, side);
                    floated_end = ends[n];
                    continue;
                }
                switch (inline_layout.levelOf(tape, n)) {
                    .box => {},
                    .ruby => if (!paragraphs.has_rubies) {
                        // Its white space shows nowhere that a text of it
                        // appended before may have kept.
                        paragraphs.noteRuby();
                        return buildParagraph(system, gpa, tape, paragraphs, p, scale, limit);
                    },
                    .atomic => {
                        try appendAtomic(system, gpa, tape, paragraphs, kept, declared, n, box, scale);
                        floated_end = ends[n];
                        continue;
                    },
                    .block => {
                        try block_item.append(system, gpa, tape, paragraphs, kept, first, n, box, scale);
                        floated_end = ends[n];
                        continue;
                    },
                    .none => continue,
                    .hidden => {
                        floated_end = ends[n];
                        continue;
                    },
                }
                // A box out of flow is a block container of its own, which
                // takes no room on the line (CSS 2.2 sections 9.6 and
                // 10.1): the line keeps an empty box where it would have
                // stood, as tall as the box around it, and what is inside it
                // is no run of this paragraph.
                const is_out = inline_layout.isOutOfFlow(tape, n);
                const own: InlineEdges = if (is_out) .{ .padding = .{} } else inlineEdges(tape, n, layouts[n].padding, scale, limit);
                const shown = if (is_out) null else boxRun(tape, n);
                var made: inline_layout.Box = if (shown) |run| try boxMetrics(system, gpa, tape, run, scale) else shaped.boxes.items[box];
                made.element = n - first;
                made.parent = box;
                made.vertical_align = if (is_out) .baseline else paragraphs.alignmentOf(n);
                made.padding = scaled(own.padding, scale);
                if (shown) |run| {
                    if (run.spacing != .none) {
                        try trimBox(system, gpa, tape, run, n, scale, &made);
                    }
                }
                made.margin_left = own.margin[0] * scale;
                made.margin_right = own.margin[1] * scale;
                if (is_out) {
                    try kept.outs.append(own_gpa, n - first);
                    floated_end = ends[n];
                }
                made.direction = if (tape.isRightToLeft(n)) .right_to_left else .left_to_right;
                const index: u32 = @intCast(shaped.boxes.items.len);
                try shaped.boxes.append(own_gpa, made);
                try edges.append(own_gpa, .{ .offset = offset, .box = index, .is_start = true });
                try open.append(own_gpa, index);
            },
            .icon, .slot => {
                const size = if (kinds[n] == .icon)
                    iconSize(layouts[n])
                else if (c - first - 1 < kept.sizes.items.len) kept.sizes.items[c - first - 1] else geometry.Size{};
                try shaped.units.append(own_gpa, .{
                    .element = n - first,
                    .box = box,
                    .first = 0,
                    .end = 0,
                    .height = size.h * scale,
                    .ascent = size.h * scale,
                    .is_atomic = true,
                    .vertical_align = paragraphs.alignmentOf(n),
                    .text_start = offset,
                    .text_end = offset + @as(u32, object_replacement.len),
                });
                try shaped.text.appendSlice(own_gpa, object_replacement);
            },
        }
    }
    try closeBoxes(own_gpa, kept, edges, open, ends, first, ends[first]);
    if (paragraphs.has_rubies) ruby.dropForcedBreaks(shaped, paragraphs.unbroken.items);
    if (tape.spacings != null) trimLastSpace(tape, shaped, edges.items, first);
    if (kept.lines.rubies.items.len != 0) try ruby.wrapBases(own_gpa, tape, declared, kept, edges);
    if (firsts) |given| {
        try typographic.splitUnits(system, gpa, tape, paragraphs, p, given, scale);
    } else {
        // The paragraph before in this place may have had a floating letter, or
        // lines that `text-fit` scaled.
        kept.typographic.letter_glyphs.clearRetainingCapacity();
        if (kept.lines.fits) |fits| fits.close();
    }
    if (baselines_of.isShown(system, tape, paragraphs, tape.texts.items[declared.anchor])) try baselines_of.alignBoxes(system, gpa, tape, paragraphs, p, scale);
    try resolveLevels(tape, paragraphs, p);
    if (paragraphs.byte_levels.items.len == 0 and startsOnRight(shaped.boxes.items)) try paragraphs.byte_levels.appendNTimes(own_gpa, 0, shaped.text.items.len);
    const byte_levels = paragraphs.byte_levels.items;

    const opportunities = &paragraphs.opportunities;
    opportunities.clearRetainingCapacity();
    const has_after_solidus = if (kept.floats.items.len == 0)
        try line_break.opportunities(own_gpa, shaped.text.items, opportunities)
    else
        try floatOpportunities(own_gpa, shaped, opportunities);
    if (tape.spacings != null) try tailorBreaks(tape, paragraphs, p);
    if (kept.atomics.items.len != 0) keepMarker(shaped, opportunities);
    // After `tailorBreaks`, which starts the marks from none. Its rules
    // may take the rank away again, which `markBreaks` then finds.
    shaped.tailored.after_solidus = has_after_solidus;
    var builder: inline_layout.Builder = .{
        .shaped = shaped,
        .edges = edges.items,
        .opportunities = opportunities.items,
        .keeps_offsets = byte_levels.len != 0,
        .ends_at_break = endsAtBreak(tape, declared.anchor),
    };
    const may_join = shaped.units.items.len > 1 and (byte_levels.len != 0 or (tape.spacings != null and tape.spacings.?.has_modes));
    var u: usize = 0;
    while (u < shaped.units.items.len) {
        const unit = shaped.units.items[u];
        if (unit.is_atomic) {
            const node = first + unit.element;
            const size: geometry.Size = if (unit.float != .none) .{} else if (kinds[node] == .icon) iconSize(layouts[node]) else kept.sizes.items[unit.element - 1];
            const advance = if (unit.hang != 0 or (kept.lines.blocks.items.len != 0 and block_item.isEnd(shaped, unit))) 0 else size.w * scale;
            const placeholder: text.ShapedGlyph = .{ .glyph = 0, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = advance, .cluster = 0 };
            if (unit.float != .none) try builder.addFloat(own_gpa, unit.text_start, placeholder) else try builder.addItem(own_gpa, unit.text_start, &.{placeholder});
            u += 1;
            continue;
        }
        const run = if (unit.pseudo != .none) typographic.runOf(tape, declared, firsts.?, unit) else tape.texts.items[payloads[first + unit.element]];
        var end = u + 1;
        var item_end = unit.text_end;
        while (end < shaped.units.items.len and canJoin(tape, shaped, edges.items, opportunities.items, byte_levels, first, end)) : (end += 1) {
            // Two parts of one run in two looks shape apart.
            if (shaped.units.items[end].pseudo != unit.pseudo and !try typographic.joinsLetter(system, gpa, tape, declared, firsts.?, shaped, end, scale)) break;
            item_end = shaped.units.items[end].text_end;
        }
        if (item_end > unit.text_start) {
            const levels = if (byte_levels.len == 0) byte_levels else byte_levels[unit.text_start..item_end];
            const bytes = shaped.text.items[unit.text_start..item_end];
            if (bytes[0] == '\n') {
                @branchHint(.unlikely);
                if (unit.box != 0) try holdEdges(system, gpa, own_gpa, &builder, unit, run, scale);
            }
            // In line, as `find` calls `line`: `shapeSpaced` calls `item`
            // too, and with a second caller LLVM kept it out of line here,
            // which cost a paragraph shaped again about 90 instructions an
            // item.
            const joins: cursive.Joins = if (may_join) joinsOf(shaped, edges.items, byte_levels, unit, item_end) else .{};
            const ref = if (!joins.isNone())
                try shapeJoined(system, gpa, tape, paragraphs, declared, firsts, unit, run, bytes, scale, levels, joins)
            else if (run.spacing != .none or unit.pseudo != .none)
                try shapeSpaced(system, gpa, tape, declared, firsts, unit, run, bytes, scale, opportunities.items, levels)
            else
                try @call(.always_inline, @TypeOf(system.*).item, .{ system, gpa, bytes, run.font, run.size * scale, opportunities.items, unit.text_start, levels });
            const glyphs = if (!joins.isNone()) paragraphs.joined.items else system.lines.at(ref).glyphs;
            // The text of a bullet in the paragraph is an inside marker's,
            // which paint draws as a shape, and which takes the shape's
            // width, not its glyphs'.
            const bullet = if (tape.bullets) |bullets| inline_layout.bulletOf(bullets.items, first + unit.element) else null;
            if (bullet) |shape| {
                var buffer: [4]text.ShapedGlyph = undefined;
                const ascent = @round(unit.ascent / scale) * scale;
                try builder.addItem(own_gpa, unit.text_start, inline_layout.markerGlyphs(&buffer, glyphs, shape, run.size * scale, ascent));
            } else {
                const base = shaped.glyphs.items.len;
                try builder.addItem(own_gpa, unit.text_start, glyphs);
                const System = @TypeOf(system.*);
                if (comptime @hasDecl(System, "counts_fallbacks") and System.counts_fallbacks) {
                    if (system.lines.at(ref).has_fallback) try addFallbacks(system, gpa, own_gpa, tape, declared, firsts, shaped, base, run, run.size * scale);
                }
            }
        }
        u = end;
    }
    if (kept.lines.blocks.items.len != 0 and block_item.endsInBlock(kept)) builder.ends_at_break = true;
    if (edges.items.len != 0 and builder.ends_at_break) builder.ends_at_break = !endsInBox(kept, edges.items);
    try builder.finish(own_gpa);
    if (!shaped.tailored.isNone()) markBreaks(paragraphs.opportunities.items, shaped);
    if (firsts) |given| typographic.forceLineEnd(shaped, typographic.lineEnd(kept, given));
    kept.lines.first_boxes.clearRetainingCapacity();
    if (firsts) |given| try typographic.sizeBoxes(system, gpa, tape, paragraphs, p, given, scale);
    shaped.boxes.items[0].end = @intCast(shaped.glyphs.items.len);
    shaped.boxes.items[0].end_x = builder.pen;
    if (shaped.boxes.items.len > 1 and std.mem.findScalar(u8, shaped.text.items, '\n') != null) try addBreaks(own_gpa, shaped, edges.items);
    if (byte_levels.len != 0) {
        try shaped.levels.resize(own_gpa, shaped.glyphs.items.len);
        for (shaped.levels.items, shaped.glyphs.items) |*level, glyph| level.* = byte_levels[glyph.cluster];
    }
    if (tape.spacings != null) {
        if (endsAtBreak(tape, declared.anchor)) {
            shaped.is_phantom = phantom.isPhantom(shaped);
            shaped.ends_in_floats = kept.floats.items.len != 0 and phantom.endsInFloats(shaped);
        }
        try shapeMarks(system, gpa, tape, paragraphs, p, scale);
        if (autospace.isOn(tape)) try autospace.openParagraph(system, gpa, tape, paragraphs, p, firsts, scale);
        if (emphasis.isOn(tape)) try emphasis.makeRoom(system, gpa, tape, paragraphs, p, firsts, scale);
        if (std.mem.findScalar(u8, shaped.text.items, '\t') != null) try gatherTabs(system, gpa, tape, paragraphs, p, scale);
        kept.lines.has_ogham = std.mem.findScalar(u8, shaped.text.items, white_space.ogham[0]) != null and
            std.mem.find(u8, shaped.text.items, white_space.ogham) != null;
        kept.lines.start_hang = 0;
        kept.lines.hangs.clearRetainingCapacity();
        if (hanging.isOn(tape)) try hanging.gather(own_gpa, tape, paragraphs, p);
    }
    if (kept.lines.blocks.items.len != 0 and kept.floats.items.len != 0) shaped.ends_in_floats = phantom.endsInFloats(shaped);
    if (paragraphs.has_rubies) ruby.holdBases(shaped, paragraphs.unbroken.items);
    if (kept.lines.rubies.items.len != 0) try ruby.widenBases(tape, paragraphs, p);
    kept.lines.avoids.clearRetainingCapacity();
    if (paragraphs.has_avoids) try paragraphs.gatherAvoids(p);
    kept.lines.clones.clearRetainingCapacity();
    if (paragraphs.has_clones) try paragraphs.gatherClones(p);
    kept.lines.noteRare(shaped.tailored, shaped.boxes.items.len);
}

/// Keeps in the content of paragraph `p` each tab of a run that a sheet
/// spaces, with the distance between its stops: its `tab-size`, in spaces of
/// the paragraph's own font, at the factor of its line, with their letter and
/// word spacing (css-text-3 §4.2). Out of line, as few paragraphs preserve a
/// tab.
noinline fn gatherTabs(system: anytype, gpa: Allocator, tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, scale: f32) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const shaped = &paragraphs.kept.items[p].shaped;
    const anchor = tape.texts.items[declared.anchor];
    var factor = std.math.nan(f32);
    var own: spacing.Device = .{};
    var space: f32 = 0;
    var zero: f32 = 0;
    const payloads = tape.nodes.items(.payload);
    for (shaped.glyphs.items, shaped.owners.items, 0..) |glyph, owner, g| {
        const unit = shaped.units.items[owner];
        if (unit.is_atomic or shaped.text.items[glyph.cluster] != '\t') continue;
        const run = tape.texts.items[payloads[declared.node + unit.element]];
        if (run.spacing == .none) continue;
        const its = typographic.factorOf(tape, declared.node, unit);
        if (its != factor) {
            factor = its;
            const px = anchor.size * factor * scale;
            own = if (anchor.spacing == .none) .{} else .of(tape.spacings.?.get(anchor.spacing), anchor.size * factor, scale);
            space = try advanceOf(system, gpa, " ", anchor.font, px);
            zero = try advanceOf(system, gpa, "0", anchor.font, px);
        }
        var device = own;
        const size = tape.spacings.?.get(run.spacing).tab_size;
        device.tab_spaces = !size.is_length;
        device.tab = if (size.is_length) size.amount * scale else size.amount;
        try shaped.tabs.append(own_gpa, .{ .glyph = @intCast(g), .interval = device.tabInterval(space), .least = zero / 2 });
    }
}

/// The advance of `bytes`, one character, in `font` at `px` device pixels.
pub fn advanceOf(system: anytype, gpa: Allocator, bytes: []const u8, font: text.Font, px: f32) @TypeOf(system.*).Error!f32 {
    var sum: f32 = 0;
    for (system.lines.at(try system.item(gpa, bytes, font, px, &.{}, 0, &.{})).glyphs) |glyph| sum += glyph.advance;
    return sum;
}

/// Keeps in `shaped`, the paragraph `declared` of `tape`, each stretch of the
/// glyphs from `base` on, which texts in the font of `run` at `px` shaped,
/// that the stack drew in a face of other metrics for a text in
/// `line-height: normal`, so that each line holding one grows to that face's
/// bounds and the others keep the font's (CSS 2.2 §10.8). `own_gpa` holds
/// `shaped`. Out of line, as few items draw in another face.
noinline fn addFallbacks(system: anytype, gpa: Allocator, own_gpa: Allocator, tape: *const Tape, declared: Tape.Paragraph, firsts: ?inline_layout.Firsts, shaped: *inline_layout.Shaped, base: usize, run: Tape.Text, px: f32) !void {
    const payloads = tape.nodes.items(.payload);
    const glyphs = shaped.glyphs.items;
    const owners = shaped.owners.items;
    const units = shaped.units.items;
    if (base == glyphs.len) return;
    const shown = units[owners[base]];
    const face = if (shown.pseudo != .none) try typographic.faceOf(system, gpa, tape, declared, firsts.?, shown) else try faceOf(system, gpa, tape, run);
    var at = base;
    while (at < glyphs.len) {
        const drawn = glyphs[at].font;
        const box = units[owners[at]].box;
        var end = at + 1;
        while (end < glyphs.len and glyphs[end].font == drawn and units[owners[end]].box == box) end += 1;
        const unit = units[owners[at]];
        const line_height = if (unit.pseudo != .none) run.line_height else tape.texts.items[payloads[declared.node + unit.element]].line_height;
        if (line_height == style_line_height.normal) if (system.fallbackBounds(face, drawn, px, writingOf(tape, run))) |bounds| {
            try shaped.fallbacks.append(own_gpa, .{ .first = @intCast(at), .end = @intCast(end), .box = box, .bounds = bounds });
        };
        at = end;
    }
}

/// Keeps in `shaped` each forced break in an inline box that no character
/// of its run comes before on its line, so that the line has the height of
/// the box, as one with a glyph of it has (CSS 2.2 §10.8), and each after a
/// box of `edges` that ends with no glyph and stays on the line. `gpa` holds
/// `shaped`. Out of line, as few paragraphs with inline boxes break a line.
noinline fn addBreaks(gpa: Allocator, shaped: *inline_layout.Shaped, edges: []const inline_layout.Edge) Allocator.Error!void {
    const bytes = shaped.text.items;
    for (shaped.units.items) |unit| {
        if (unit.is_atomic or unit.box == 0) continue;
        var start: usize = unit.text_start;
        while (std.mem.findScalarPos(u8, bytes[0..unit.text_end], start, '\n')) |at| : (start = at + 1) {
            if (at > start) continue;
            const glyph: u32 = @intCast(std.sort.partitionPoint(text.ShapedGlyph, shaped.glyphs.items, @as(u32, @intCast(at)), startsBefore));
            try shaped.fallbacks.append(gpa, breakOf(bytes, at, glyph, unit.box, unit.bounds()));
        }
    }
    for (edges) |edge| {
        const box = shaped.boxes.items[edge.box];
        if (edge.is_start or box.first != box.end) continue;
        const after = if (box.first < shaped.glyphs.items.len) shaped.glyphs.items[box.first].cluster else bytes.len;
        const at = std.mem.findScalarPos(u8, bytes[0..after], edge.offset, '\n') orelse continue;
        // Its own bounds are those of a box on the line.
        try shaped.fallbacks.append(gpa, breakOf(bytes, at, box.first, edge.box, .{ std.math.inf(f32), -std.math.inf(f32) }));
    }
}

/// Appends a placeholder for the forced break that `unit`, a text of `run`,
/// starts with, where a start edge comes right before it: the glyph of a space
/// with no advance. Out of line, as few boxes start at a break.
noinline fn holdEdges(system: anytype, gpa: Allocator, own_gpa: Allocator, builder: *inline_layout.Builder, unit: inline_layout.Unit, run: Tape.Text, scale: f32) @TypeOf(system.*).Error!void {
    if (!try builder.endsAtEdge(own_gpa, unit.text_start, unit.box)) return;
    const spaces = system.lines.at(try system.item(gpa, " ", run.font, run.size * scale, &.{}, 0, &.{})).glyphs;
    if (spaces.len == 0) return;
    var placeholder = spaces[0];
    placeholder.advance = 0;
    placeholder.cluster = 0;
    try builder.addItem(own_gpa, unit.text_start, &.{placeholder});
}

/// Whether an inline box that takes room along the line comes after the forced
/// break that the text of `kept` ends in, on a line of its own (css-inline-3
/// §2.1). Out of line, as few paragraphs end in a box.
noinline fn endsInBox(kept: *const inline_layout.Kept, edges: []const inline_layout.Edge) bool {
    const bytes = kept.shaped.text.items;
    if (bytes.len == 0 or bytes[bytes.len - 1] != '\n') return false;
    var e = edges.len;
    while (e != 0 and edges[e - 1].offset == bytes.len) {
        e -= 1;
        if (!edges[e].is_start) continue;
        const box = kept.shaped.boxes.items[edges[e].box];
        if (box.padding.left != 0 or box.padding.right != 0 or box.margin_left != 0 or box.margin_right != 0) return true;
        // An annotation is yet to widen its base.
        for (kept.lines.rubies.items) |column| if (column.box == edges[e].box) return true;
    }
    return false;
}

/// The forced break at byte `at` of `bytes`, before `glyph`, in or after inline
/// box `box`, whose layout bounds are `bounds`.
fn breakOf(bytes: []const u8, at: usize, glyph: u32, box: u32, bounds: [2]f32) inline_layout.Fallback {
    const breaks_before = at - std.mem.trimEnd(u8, bytes[0..at], "\n").len;
    return .{ .first = glyph, .end = glyph, .is_break = true, .breaks_before = @intCast(breaks_before), .box = box, .bounds = bounds };
}

fn startsBefore(offset: u32, glyph: text.ShapedGlyph) bool {
    return glyph.cluster < offset;
}

/// Shapes `bytes`, the text of unit `unit` of the paragraph `declared` and
/// of those joined to it, which shape as `run`, with the spacing it takes:
/// its run's, under the look of its pseudo-element. A unit whose spacing is
/// none shapes as `System.item` shapes it. Out of line, as few runs set a
/// spacing and few paragraphs have a first line or a first letter.
noinline fn shapeSpaced(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    declared: Tape.Paragraph,
    firsts: ?inline_layout.Firsts,
    unit: inline_layout.Unit,
    run: Tape.Text,
    bytes: []const u8,
    scale: f32,
    opportunities: []const line_break.Break,
    levels: []const bidi.Level,
) @TypeOf(system.*).Error!text.LineRef {
    const value = if (unit.pseudo != .none) typographic.spacingOf(tape, declared, firsts.?, unit) else tape.spacings.?.get(run.spacing);
    var device = spacing.Device.of(value, run.size, scale).over(bytes);
    device.is_spread = value.wrapping.justify == .inter_character and (declared.text_align == .justify or value.wrapping.align_last == .justify);
    // A run whose wrapping keeps its tabs advances them to the stops of
    // its tab size, which only a spaced item does.
    if (device.isNone() and value.wrapping.isNone()) return system.item(gpa, bytes, run.font, run.size * scale, opportunities, unit.text_start, levels);
    // A first line may be spaced in a tape that has no table.
    if (tape.spacings) |table| device.is_respaced = table.isRespaced(run.spacing);
    return system.spacedItem(gpa, bytes, run.font, run.size * scale, opportunities, unit.text_start, levels, device);
}

/// Appends to the text of `shaped` what `run` shows of `bytes`, its text or
/// what a trim leaves of it, with its transform, and ends its last unit,
/// `run`'s, where that text ends. The first element of the paragraph is
/// `first`. Out of line, as few runs set a spacing.
noinline fn appendShown(gpa: Allocator, tape: *const Tape, run: Tape.Text, bytes: []const u8, shaped: *inline_layout.Shaped, first: u32) Allocator.Error!void {
    const value: style.TextSpacing = if (run.spacing == .none) .{} else tape.spacings.?.get(run.spacing);
    const unit = &shaped.units.items[shaped.units.items.len - 1];
    if (value.wrapping.changesText()) {
        // What stands before is a piece of the text, which must stay in its place.
        try shaped.text.ensureUnusedCapacity(gpa, bytes.len);
        var state = spaceBefore(tape, shaped, first, value);
        const before = state.before;
        // One that starts a line leaves no place for that line to end.
        const follows_space = std.mem.endsWith(u8, before, " ");
        if (value.text_transform.isNone()) {
            try white_space.append(gpa, &shaped.text, bytes, value.wrapping.collapse, &state);
        } else {
            var collapsed: std.ArrayList(u8) = .empty;
            defer collapsed.deinit(gpa);
            try white_space.append(gpa, &collapsed, bytes, value.wrapping.collapse, &state);
            try transform.appendAfter(gpa, &shaped.text, before.len, collapsed.items, value.text_transform);
        }
        unit.has_lost_space = state.has_lost_space and follows_space;
    } else {
        try transform.appendAfter(gpa, &shaped.text, flowingEnd(shaped), bytes, value.text_transform);
    }
    unit.text_end = @intCast(shaped.text.items.len);
}

/// Whether all of the inline box that holds the run `unit` of `value` shares the
/// room of one character, which it takes even where it is blank
/// (css-writing-modes-4 §9.1.2). White space between boxes has no such box.
fn isCombinedBox(unit: inline_layout.Unit, value: style.TextSpacing) bool {
    return unit.box != 0 and value.writing.combine == .all and vertical.combines(value.writing);
}

/// What the last unit of `shaped`, a run of `value`, collapses its white space
/// after. A collapsible space after the paragraph's start or after another goes,
/// the one before it in another run among them (css-text-3 §4.1.1). A float and
/// an outside marker are out of flow and stand between neither, as Blink
/// collapses spaces around a float. A box whose text shares the room of one
/// character collapses its own spaces alone, as an inline block does.
fn spaceBefore(tape: *const Tape, shaped: *const inline_layout.Shaped, first: u32, value: style.TextSpacing) white_space.State {
    const units = shaped.units.items;
    const before = shaped.text.items[0..flowingEnd(shaped)];
    const is_after_space = before.len == 0 or before[before.len - 1] == '\n' or
        (before[before.len - 1] == ' ' and !endsInKeptSpace(tape, units[0 .. units.len - 1], before.len, first));
    return .{
        .is_after_space = is_after_space and !isCombinedBox(units[units.len - 1], value),
        .before = before,
        .language = value.variant.language,
    };
}

/// Whether no space collapses into the one before `end` in the text of a paragraph
/// whose first element is `first`: it is preserved (css-text-3 §4.1.1), or of a
/// unit that `isCombinedBox` is true of.
fn endsInKeptSpace(tape: *const Tape, units: []const inline_layout.Unit, end: usize, first: u32) bool {
    var u = units.len;
    while (u > 0) {
        u -= 1;
        if (units[u].text_start >= end) continue;
        const run = tape.texts.items[tape.nodes.items(.payload)[first + units[u].element]];
        if (run.spacing == .none) return false;
        const value = tape.spacings.?.get(run.spacing);
        return !value.wrapping.collapse.isCollapsing() or isCombinedBox(units[u], value);
    }
    return false;
}

/// Appends to `out` what `bytes`, of the last unit of `shaped`, show of their
/// white space, and notes in the unit where a space that starts it went. The
/// first element of the paragraph is `first`.
pub noinline fn collapseInto(gpa: Allocator, tape: *const Tape, out: *std.ArrayList(u8), bytes: []const u8, value: style.TextSpacing, shaped: *inline_layout.Shaped, first: u32) Allocator.Error!void {
    var state = spaceBefore(tape, shaped, first, value);
    const follows_space = std.mem.endsWith(u8, state.before, " ");
    try white_space.append(gpa, out, bytes, value.wrapping.collapse, &state);
    shaped.units.items[shaped.units.items.len - 1].has_lost_space = state.has_lost_space and follows_space;
}

/// Takes the collapsible space at the end of the last run from the text of
/// `shaped`, whose first element is `first`, before a font can kern the
/// letter ahead of it (css-text-3 §4.1.2). An edge of a box after the space
/// goes where the text then ends.
noinline fn trimLastSpace(tape: *const Tape, shaped: *inline_layout.Shaped, edges: []inline_layout.Edge, first: u32) void {
    if (shaped.units.items.len == 0) return;
    const last = &shaped.units.items[shaped.units.items.len - 1];
    if (last.is_atomic) return;
    const run = tape.texts.items[tape.nodes.items(.payload)[first + last.element]];
    if (run.spacing == .none) return;
    const value = tape.spacings.?.get(run.spacing);
    if (isCombinedBox(last.*, value)) return;
    white_space.trimEnd(&shaped.text, last.text_start, value.wrapping.collapse);
    last.text_end = @intCast(shaped.text.items.len);
    for (edges) |*edge| edge.offset = @min(edge.offset, last.text_end);
}

/// Where the text of `shaped` ends before the floats and the outside marker
/// that stand just ahead of its last unit, and before the runs among them
/// whose spaces all went: the text's end where none stands there.
fn flowingEnd(shaped: *const inline_layout.Shaped) usize {
    const units = shaped.units.items;
    var end = shaped.text.items.len;
    var u = units.len - 1;
    while (u > 0 and (units[u - 1].float != .none or units[u - 1].text_start == units[u - 1].text_end or units[u - 1].hang != 0 or block_item.isEnd(shaped, units[u - 1]))) : (u -= 1) end = units[u - 1].text_start;
    return end;
}

/// Appends the places where a line of a paragraph whose runs hold a float may
/// break, as `line_break.opportunities` finds them with each float's
/// placeholder left out, since out-of-flow elements introduce no soft wrap
/// opportunity (css-text-3 §5.1). A place where a float stood comes after it,
/// so the float stays on the line before, and a forced break comes before it,
/// since the float stands past the break. Returns what
/// `line_break.opportunities` returns. Out of line, as few paragraphs hold a
/// float.
noinline fn floatOpportunities(gpa: Allocator, shaped: *const inline_layout.Shaped, out: *std.ArrayList(line_break.Break)) Allocator.Error!bool {
    const text_bytes = shaped.text.items;
    var flowing: std.ArrayList(u8) = .empty;
    defer flowing.deinit(gpa);
    // The offset in `flowing` where each float stood, and the bytes of the
    // floats there and before it.
    var holes: std.ArrayList([2]u32) = .empty;
    defer holes.deinit(gpa);
    var from: u32 = 0;
    var removed: u32 = 0;
    for (shaped.units.items) |unit| {
        if (unit.float == .none) continue;
        try flowing.appendSlice(gpa, text_bytes[from..unit.text_start]);
        removed += unit.text_end - unit.text_start;
        try holes.append(gpa, .{ @intCast(flowing.items.len), removed });
        from = unit.text_end;
    }
    try flowing.appendSlice(gpa, text_bytes[from..]);
    const first = out.items.len;
    const has_after_solidus = try line_break.opportunities(gpa, flowing.items, out);
    var hole: usize = 0;
    var shift: u32 = 0;
    for (out.items[first..]) |*opportunity| {
        const before = if (opportunity.mandatory) opportunity.offset else opportunity.offset + 1;
        while (hole < holes.items.len and holes.items[hole][0] < before) : (hole += 1) shift = holes.items[hole][1];
        opportunity.offset += shift;
    }
    return has_after_solidus;
}

/// Has no line break between an outside marker, which takes no room, and what
/// comes after it on the first line (css-lists-3 §3.4). Out of line, as few
/// paragraphs have one.
noinline fn keepMarker(shaped: *const inline_layout.Shaped, opportunities: *std.ArrayList(line_break.Break)) void {
    for (shaped.units.items) |unit| {
        if (unit.hang == 0) continue;
        const found = std.sort.binarySearch(line_break.Break, opportunities.items, unit.text_end, orderOpportunity) orelse return;
        if (!opportunities.items[found].mandatory) _ = opportunities.orderedRemove(found);
        return;
    }
}

/// Applies to the places a line of paragraph `p` may break what each run's
/// wrapping asks, over its own bytes. Notes in each unit whether its run's
/// spaces take room at a line's end, and in the content whether any break is
/// an emergency one or one by a language's patterns (`hyphens: auto`). Out of
/// line, and asked for only where the window has a table of spacings.
noinline fn tailorBreaks(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32) Allocator.Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const shaped = &paragraphs.kept.items[p].shaped;
    const payloads = tape.nodes.items(.payload);
    const kinds = tape.nodes.items(.kind);
    shaped.tailored = .none;
    // A line shows a hyphen as the paragraph's anchor says, so a
    // paragraph whose anchor shows none breaks no word by the patterns.
    const anchor = tape.texts.items[declared.anchor].spacing;
    const shows_hyphen = anchor != .none and tape.spacings.?.get(anchor).wrapping.hyphens.showsHyphen();
    var words: Words = .{};
    var has_combined = false;
    if (tape.spacings.?.has_modes) cutDigits(tape, declared, shaped);
    for (shaped.units.items) |*unit| {
        if (unit.is_atomic) continue;
        const n = declared.node + unit.element;
        if (kinds[n] != .text) continue;
        const run = tape.texts.items[payloads[n]];
        if (run.spacing == .none) continue;
        const value = tape.spacings.?.get(run.spacing);
        const wrapping = value.wrapping;
        unit.keeps_spaces = wrapping.keepsSpaces();
        unit.holds_spaces = wrapping.holdsSpaces();
        const rules = wrapping.rulesIn(value.variant.language);
        if (rules != line_break.Rules{}) {
            try line_break.tailor(own_gpa, shaped.text.items, unit.text_start, unit.text_end, rules, &paragraphs.opportunities, 0);
            if (rules.emergency != .none) shaped.tailored.emergency = true;
        }
        const is_combined = vertical.combines(value.writing);
        has_combined = has_combined or is_combined;
        if (is_combined) vertical.dropBreaksInside(value.writing, shaped.text.items, unit.text_start, unit.text_end, unit.cut, &paragraphs.opportunities);
        const hyphenation = spacing.Device.hyphenationOf(value);
        if (is_combined and value.writing.combine == .all) continue;
        if (!shows_hyphen or hyphenation.language == .none or rules.is_nowrap) continue;
        // Runs that stand end to end under one language break together,
        // so that a word that an inline box cuts breaks as one word.
        if (words.end != unit.text_start or words.language != hyphenation.language or !std.meta.eql(words.limits, hyphenation.limits)) {
            try words.hyphenate(paragraphs, shaped);
            words = .{ .start = unit.text_start, .language = hyphenation.language, .limits = hyphenation.limits };
        }
        words.end = unit.text_end;
    }
    const kept = &paragraphs.kept.items[p];
    if (shaped.boxes.items.len > 1 or kept.atomics.items.len != 0 or kept.floats.items.len != 0) try tailorBoundaries(tape, paragraphs, p);
    try words.hyphenate(paragraphs, shaped);
    // Once the places to break are known, which the characters themselves say.
    if (has_combined) for (shaped.units.items) |unit| {
        const n = declared.node + unit.element;
        if (unit.is_atomic or kinds[n] != .text or tape.texts.items[payloads[n]].spacing == .none) continue;
        const value = tape.spacings.?.get(tape.texts.items[payloads[n]].spacing);
        vertical.holdSpaces(value.writing, shaped.text.items[unit.text_start..unit.text_end], value.wrapping.collapse.isCollapsing());
    };
}

/// Notes on the units of the paragraph whose digits go on in the next one,
/// where both and the box around them combine digits alike: such digits share
/// no room (css-writing-modes-4 §9.1.1). Out of line, as few windows have a
/// vertical text.
noinline fn cutDigits(tape: *const Tape, declared: Tape.Paragraph, shaped: *inline_layout.Shaped) void {
    const bytes = shaped.text.items;
    var last: ?*inline_layout.Unit = null;
    for (shaped.units.items) |*unit| {
        const at = unit.text_start;
        if (at == unit.text_end) continue;
        defer last = unit;
        const before = last orelse continue;
        if (!std.ascii.isDigit(bytes[at - 1]) or !std.ascii.isDigit(bytes[at])) continue;
        const combine = combineOf(tape, spacingOfBox(tape, declared, shaped, inline_layout.commonBox(shaped.boxes.items, before.box, unit.box)));
        if (combine.digits() == null) continue;
        if (combineOf(tape, spacingOfUnit(tape, declared, shaped, before.*)) != combine) continue;
        if (combineOf(tape, spacingOfUnit(tape, declared, shaped, unit.*)) != combine) continue;
        before.cut.after = true;
        unit.cut.before = true;
    }
}

fn combineOf(tape: *const Tape, id: style_text_spacing.Id) writing_mode.TextCombine {
    return if (id == .none) .none else tape.spacings.?.writingOf(id).combine;
}

/// Decides again the place between each two units of paragraph `p` that
/// stand in different inline boxes or have a float between them, and the
/// place beside an atomic inline (css-text-3 §5.1). The `white-space` of their nearest common ancestor
/// controls it, and the other properties of either side may let a line break
/// there, which §5.1 leaves open. A space that goes or hangs at the line's
/// end stays with its own box's.
fn tailorBoundaries(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32) Allocator.Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const shaped = &paragraphs.kept.items[p].shaped;
    const bytes = shaped.text.items;
    const units = shaped.units.items;
    const has_floats = paragraphs.kept.items[p].floats.items.len != 0;
    // The places as Unicode's rules give them, which a run's rules may
    // have taken away.
    var given: std.ArrayList(line_break.Break) = .empty;
    defer given.deinit(own_gpa);
    var last: ?inline_layout.Unit = null;
    // The rules of the last collapsed space that lets a line break where it
    // stood (css-text-3 §4.1.1).
    var lost_space: ?line_break.Rules = null;
    // Where the floats between that unit and the next one start.
    var floats_start: ?u32 = null;
    for (units) |unit| {
        if (unit.has_lost_space) {
            const rules = rulesOf(tape, spacingOfUnit(tape, declared, shaped, unit));
            if (!rules.is_nowrap) lost_space = rules;
        }
        if (unit.text_start == unit.text_end) continue;
        if (unit.float != .none) {
            if (floats_start == null) floats_start = unit.text_start;
            continue;
        }
        defer last = unit;
        defer lost_space = null;
        defer floats_start = null;
        const before = last orelse continue;
        const at = unit.text_start;
        // The floats start the line that a forced break before them opens, and
        // no line ends between them and what follows.
        if (floats_start) |start| {
            const index = std.sort.binarySearch(line_break.Break, paragraphs.opportunities.items, start, orderOpportunity);
            if (index) |i| if (paragraphs.opportunities.items[i].mandatory) continue;
        }
        if (lost_space) |rules| {
            _ = try line_break.retailor(own_gpa, bytes, before.text_end, at, .{ .offset = at, .mandatory = false }, @splat(rules), &paragraphs.opportunities);
            continue;
        }
        const is_beside_atomic = before.is_atomic or unit.is_atomic;
        const is_kept = !is_beside_atomic and floats_start == null;
        if (is_kept and before.box == unit.box) continue;
        const is_after_space = !before.is_atomic and white_space.isHanging(bytes, grapheme.previousBoundary(bytes, before.text_end));
        if (is_kept and is_after_space) continue;
        const ids: [2]style_text_spacing.Id = .{ spacingOfUnit(tape, declared, shaped, before), spacingOfUnit(tape, declared, shaped, unit) };
        const outer = spacingOfBox(tape, declared, shaped, inline_layout.commonBox(shaped.boxes.items, before.box, unit.box));
        if (is_kept and ids[0] == ids[1] and ids[0] == outer) continue;
        const around = rulesOf(tape, outer);
        var sides: [2]line_break.Rules = .{ rulesOf(tape, ids[0]), rulesOf(tape, ids[1]) };
        if (is_after_space) sides[1] = sides[0] else for (&sides) |*side| {
            side.is_nowrap = around.is_nowrap;
            side.is_space_breaking = around.is_space_breaking;
        }
        if (given.items.len == 0) _ = if (has_floats) try floatOpportunities(own_gpa, shaped, &given) else try line_break.opportunities(own_gpa, bytes, &given);
        const index = std.sort.binarySearch(line_break.Break, given.items, at, orderOpportunity);
        var place: ?line_break.Break = if (index) |i| given.items[i] else null;
        if (is_beside_atomic and (place == null or place.?.is_after_solidus) and
            (before.is_atomic or line_break.isOpenBeforeAtomic(bytes[0..before.text_end])) and (unit.is_atomic or line_break.isOpenAfterAtomic(bytes[at..])))
        {
            place = .{ .offset = at, .mandatory = false };
        }
        if (try line_break.retailor(own_gpa, bytes, before.text_end, at, place, sides, &paragraphs.opportunities)) shaped.tailored.emergency = true;
    }
}

/// What the spacing `id` asks of line breaking.
fn rulesOf(tape: *const Tape, id: style_text_spacing.Id) line_break.Rules {
    if (id == .none) return .{};
    const value = tape.spacings.?.get(id);
    return value.wrapping.rulesIn(value.variant.language);
}

/// The spacing of the run of `unit`, or for an atomic inline that of the
/// inline box around it.
pub fn spacingOfUnit(tape: *const Tape, declared: Tape.Paragraph, shaped: *const inline_layout.Shaped, unit: inline_layout.Unit) style_text_spacing.Id {
    const n = declared.node + unit.element;
    if (unit.is_atomic or tape.nodes.items(.kind)[n] != .text) return spacingOfBox(tape, declared, shaped, unit.box);
    return tape.texts.items[tape.nodes.items(.payload)[n]].spacing;
}

/// The spacing that inline box `box` of the paragraph hands its texts: the
/// anchor's for the root, and otherwise that of a run right inside it, or of
/// the first run anywhere inside when it holds none.
pub fn spacingOfBox(tape: *const Tape, declared: Tape.Paragraph, shaped: *const inline_layout.Shaped, box: u32) style_text_spacing.Id {
    if (box == 0) return tape.texts.items[declared.anchor].spacing;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const payloads = nodes.items(.payload);
    for (shaped.units.items) |unit| {
        const n = declared.node + unit.element;
        if (unit.box == box and !unit.is_atomic and kinds[n] == .text) return tape.texts.items[payloads[n]].spacing;
    }
    const n = declared.node + shaped.boxes.items[box].element;
    return if (boxRun(tape, n)) |run| run.spacing else .none;
}

/// Marks on the breaks of `shaped` the places among `opportunities` that
/// the wrapping of its runs marked, and those after a solidus, as
/// `shaped.tailored` says, and keeps in it whether any break is one by the
/// patterns or after a solidus. Out of line, as most paragraphs mark none.
noinline fn markBreaks(opportunities: []const line_break.Break, shaped: *inline_layout.Shaped) void {
    if (shaped.tailored.emergency) wrap.markEmergency(opportunities, shaped.glyphs.items, shaped.breaks.items);
    if (shaped.tailored.patterns) shaped.tailored.patterns = wrap.markHyphenated(opportunities, shaped.glyphs.items, shaped.breaks.items);
    if (shaped.tailored.after_solidus) shaped.tailored.after_solidus = wrap.markAfterSolidus(opportunities, shaped.glyphs.items, shaped.breaks.items);
}

/// A stretch of a paragraph's text whose runs break their words by the
/// patterns of one language under the same limits.
const Words = struct {
    start: u32 = 0,
    end: u32 = 0,
    language: text_wrap.hyphenation.Language = .none,
    limits: text_wrap.hyphenation.Limits = .auto,

    /// Adds the places where the patterns break the words of the stretch
    /// to the paragraph's opportunities, and notes in `shaped` whether
    /// there are any.
    fn hyphenate(words: Words, paragraphs: *inline_layout.Scratch, shaped: *inline_layout.Shaped) Allocator.Error!void {
        if (words.language == .none or words.end == words.start) return;
        if (try line_break.hyphenate(paragraphs.gpa, shaped.text.items, words.start, words.end, words.language, words.limits, &paragraphs.opportunities, 0)) shaped.tailored.patterns = true;
    }
};

/// Shapes the marks paragraph `p`'s lines may end in, where its anchor's
/// wrapping shows them: the ellipsis or the string of `line-clamp` and of
/// `text-overflow`, and the hyphen, or the anchor's
/// `hyphenate-character`, in the anchor's font and size, or that at which
/// `text-fit` shows their line. Out of line, as few paragraphs show any.
noinline fn shapeMarks(system: anytype, gpa: Allocator, tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, scale: f32) @TypeOf(system.*).Error!void {
    const kept = &paragraphs.kept.items[p];
    const anchor = tape.texts.items[paragraphs.declared.items[p].anchor];
    const marks = &kept.marks;
    marks.clearRetainingCapacity();
    if (anchor.spacing == .none) return;
    const value = tape.spacings.?.get(anchor.spacing);
    const wrapping = value.wrapping;
    const px = anchor.size * kept.lines.fitsOf().markFactor(wrapping.clamp.has_ellipsis) * scale;
    const direction: bidi.Direction = .ofLevel(kept.shaped.base_level);
    marks.size = system.keySize(px);
    const overflow = value.overflowAtEnd(direction == .right_to_left);
    const block_string = if (wrapping.clamp.has_ellipsis) value.blockString() else null;
    if (overflow == .ellipsis or (wrapping.clamp.has_ellipsis and block_string == null)) {
        marks.ellipsis = try marks.append(paragraphs.gpa, try markGlyphs(system, gpa, anchor.font, px, value.writing, "\u{2026}", "..."));
    }
    marks.overflow = switch (overflow) {
        .unset, .clip => null,
        .ellipsis => marks.ellipsis,
        .string => |string| try marks.append(paragraphs.gpa, try system.shapeString(gpa, string, anchor.font, px, direction, value.writing)),
    };
    if (block_string) |string| {
        const shaped = try system.shapeString(gpa, string.mark().string, anchor.font, px, direction, value.writing);
        marks.ellipsis = try marks.append(paragraphs.gpa, shaped);
        marks.ellipsis_hang = value.hanging.ofString(string.mark().string, shaped.glyphs);
    }
    if (marks.cutsOff()) paragraphs.paints_anchors = true;
    if (overflow == .string and autospace.isOn(tape)) {
        marks.overflow_room = try .of(system, gpa, overflow.string, value.autospaceIn(), value.autospace_size, anchor.font, px);
    }
    if (wrapping.hyphens.showsHyphen() and (kept.shaped.tailored.patterns or std.mem.find(u8, kept.shaped.text.items, "\u{ad}") != null)) {
        marks.hyphen = try appendHyphen(system, gpa, paragraphs.gpa, marks, anchor, value, scale, direction);
        try shapeOwnHyphens(system, gpa, tape, paragraphs, p, scale);
    }
}

/// Shapes the hyphen of each unit of paragraph `p` whose run has another font,
/// size or hyphen than the anchor's. A hyphen has the style of the text that it
/// ends (css-text-4 §5.3). Out of line, as few paragraphs have such a unit.
noinline fn shapeOwnHyphens(system: anytype, gpa: Allocator, tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, scale: f32) @TypeOf(system.*).Error!void {
    const kept = &paragraphs.kept.items[p];
    const declared = paragraphs.declared.items[p];
    const anchor = tape.texts.items[declared.anchor];
    for (kept.shaped.units.items) |unit| {
        if (unit.is_atomic or unit.first == unit.end) continue;
        const own = tape.texts.items[tape.nodes.items(.payload)[declared.node + unit.element]];
        const run = if (unit.pseudo == .none) own else typographic.runOf(tape, declared, paragraphs.firstsOf(declared.node).?, unit);
        if (run.size == anchor.size and std.meta.eql(run.font, anchor.font) and run.spacing == anchor.spacing) continue;
        // A run with no spacing of its own has none, and the default string.
        const value: style.TextSpacing = if (run.spacing == .none) .{} else tape.spacings.?.get(run.spacing);
        const mark = try appendHyphen(system, gpa, paragraphs.gpa, &kept.marks, run, value, scale, .ofLevel(kept.shaped.base_level));
        try kept.marks.own_hyphens.append(paragraphs.gpa, .{ .first = unit.first, .end = unit.end, .size = system.keySize(run.size * scale), .mark = mark });
    }
}

/// Appends to `marks` the hyphen of `run`, whose spacing is `value`: its
/// `hyphenate-character`, or the hyphen of its font, with its letter spacing.
fn appendHyphen(system: anytype, gpa: Allocator, own_gpa: Allocator, marks: *inline_layout.Marks, run: Tape.Text, value: style.TextSpacing, scale: f32, direction: bidi.Direction) @TypeOf(system.*).Error!inline_layout.Marks.Mark {
    const px = run.size * scale;
    const shaped = if (value.hyphenation.character.slice()) |string|
        try system.shapeString(gpa, string, run.font, px, direction, value.writing)
    else
        try markGlyphs(system, gpa, run.font, px, value.writing, "\u{2010}", "-");
    var mark = try marks.append(own_gpa, shaped);
    const device: spacing.Device = .of(value, run.size, scale);
    if (device.letter == 0) return mark;
    // The characters go apart as `wrap.spaceMark` moves them.
    const glyphs = marks.glyphs.items[mark.first..mark.end];
    std.sort.insertion(text.ShapedGlyph, glyphs, {}, isLeftOf);
    wrap.spaceMark(glyphs, device.letter);
    mark.width = wrap.Ellipsis.fromGlyphs(glyphs).width;
    return mark;
}

fn isLeftOf(_: void, a: text.ShapedGlyph, b: text.ShapedGlyph) bool {
    return a.x < b.x;
}

/// The glyphs of `mark` in `font` at `px` device pixels in a line of `writing`,
/// or of `fallback` where the font has no glyph for `mark`, which are the
/// system's until it next shapes a line.
fn markGlyphs(system: anytype, gpa: Allocator, font: text.Font, px: f32, writing: writing_mode.Writing, mark: []const u8, fallback: []const u8) @TypeOf(system.*).Error!wrap.Ellipsis {
    if (writing.mode.isVertical()) return system.shapeString(gpa, mark, font, px, .left_to_right, writing);
    var glyphs = system.lines.at(try system.item(gpa, mark, font, px, &.{}, 0, &.{})).glyphs;
    if (glyphs.len == 0 or glyphs[0].glyph == 0) glyphs = system.lines.at(try system.item(gpa, fallback, font, px, &.{}, 0, &.{})).glyphs;
    return .fromGlyphs(glyphs);
}

/// Appends the unit of the float `offset` elements into its paragraph, inside
/// inline box `box`. It leaves the line, whose layout places it where the unit stands
/// (CSS 2.2 §9.5).
fn appendFloat(gpa: Allocator, kept: *inline_layout.Kept, offset: u32, box: u32, side: style.Float) Allocator.Error!void {
    const start: u32 = @intCast(kept.shaped.text.items.len);
    try kept.shaped.units.append(gpa, .{
        .element = offset,
        .box = box,
        .first = 0,
        .end = 0,
        .is_atomic = true,
        .float = side,
        .text_start = start,
        .text_end = start + @as(u32, object_replacement.len),
    });
    try kept.shaped.text.appendSlice(gpa, object_replacement);
    try kept.floats.append(gpa, offset);
}

/// Appends the unit of box `n`, an atomic inline inside the innermost
/// inline box `box` of the paragraph `declared`, as large as layout
/// sized its margin box and on its baseline (CSS 2.2 §10.8.1).
fn appendAtomic(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *inline_layout.Scratch,
    kept: *inline_layout.Kept,
    declared: Tape.Paragraph,
    n: u32,
    box: u32,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const first = declared.node;
    if (ruby.isAnnotation(tape, n)) {
        var floats = ruby.floatsOf(tape, n);
        while (floats.next()) |f| try appendFloat(own_gpa, kept, f - first, box, inline_layout.floatOf(tape, f));
        return kept.atomics.append(own_gpa, n - first);
    }
    const shaped = &kept.shaped;
    const offset: u32 = @intCast(shaped.text.items.len);
    const size = if (n - first - 1 < kept.sizes.items.len) kept.sizes.items[n - first - 1] else geometry.Size{};
    const height = size.h * scale;
    // A marker that is atomic is an outside one, which the cascade makes
    // an inline block, and which hangs before the first line.
    const is_hanging = Tape.generatedOf(tape.nodes.slice(), n) == .marker;
    try shaped.units.append(own_gpa, .{
        .element = n - first,
        .box = box,
        .first = 0,
        .end = 0,
        .height = height,
        .ascent = try atomicAscent(system, gpa, tape, paragraphs, kept, declared, n, height, scale),
        .is_atomic = true,
        .vertical_align = paragraphs.alignmentOf(n),
        .text_start = offset,
        .text_end = offset + @as(u32, object_replacement.len),
        .hang = if (is_hanging) size.w * scale else 0,
    });
    try shaped.text.appendSlice(own_gpa, object_replacement);
    try kept.atomics.append(own_gpa, n - first);
}

/// How far under the over edge of atomic inline `n`, `height` high in a line of
/// the paragraph `declared`, its baseline stands. The middle or the under edge
/// stands in for one that has none, as has one whose lines run across those
/// around it (css-writing-modes-4 §4.3).
fn atomicAscent(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *const inline_layout.Scratch,
    kept: *const inline_layout.Kept,
    declared: Tape.Paragraph,
    n: u32,
    height: f32,
    scale: f32,
) @TypeOf(system.*).Error!f32 {
    const writing = writingOf(tape, tape.texts.items[declared.anchor]);
    const stands = try lineBaseline(system, gpa, tape, paragraphs, kept, declared, n, scale) orelse return if (vertical.isCentral(writing)) height / 2 else height;
    return if (writing.mode.hasFlippedLines()) height - stands.y else stands.y;
}

/// `inline_layout.atomicBaseline` of atomic inline `n` in the paragraph
/// `declared`.
pub fn lineBaseline(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *const inline_layout.Scratch,
    kept: *const inline_layout.Kept,
    declared: Tape.Paragraph,
    n: u32,
    scale: f32,
) @TypeOf(system.*).Error!?inline_layout.Stand {
    return inline_layout.atomicBaseline(system, gpa, tape, paragraphs, kept, declared.node, n, scale);
}

/// Gives each byte of paragraph `p`'s text its embedding level by UAX #9,
/// in `paragraphs.byte_levels`, and the paragraph its level, with the
/// controls that the `unicode-bidi` of the paragraph and of its inline
/// boxes place in its text (css-writing-modes-4 §2.4.2). The levels stay
/// empty when every one is 0.
fn resolveLevels(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32) Allocator.Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const shaped = &paragraphs.kept.items[p].shaped;
    const properties: bidi.Properties = .{
        .direction = tape.texts.items[declared.anchor].bidi.direction,
        .unicode_bidi = embeddingOf(tape, paragraphs, declared),
    };
    const controls = &paragraphs.controls;
    controls.clearRetainingCapacity();
    const end: u32 = @intCast(shaped.text.items.len);
    var block: [2]bidi.Control = undefined;
    const around = properties.blockControls(0, end, &block);
    if (around.len != 0) try controls.append(own_gpa, around[0]);
    for (paragraphs.edges.items) |edge| {
        for (edgeControls(paragraphs, p, edge)) |class| try controls.append(own_gpa, .{ .offset = edge.offset, .class = class });
    }
    if (around.len != 0) try controls.append(own_gpa, around[1]);
    if (tape.texts.items[declared.anchor].spacing != .none and vertical.isUpright(writingOf(tape, tape.texts.items[declared.anchor]))) {
        paragraphs.byte_levels.clearRetainingCapacity();
        shaped.base_level = 0;
        return;
    }
    shaped.base_level = try bidi.resolve(own_gpa, &paragraphs.bidi, shaped.text.items, properties.base(), controls.items, &paragraphs.byte_levels);
    // Where every level is 0, a break leaves each side of it as it is.
    if (paragraphs.byte_levels.items.len != 0 and std.mem.findAny(u8, shaped.text.items, "\n\r") != null) return resolveSplitLevels(paragraphs, p, properties);
    if (controls.items.len != 0) try bidi.appendIsolates(own_gpa, &paragraphs.bidi, 0, end, &shaped.isolates);
}

/// The `unicode-bidi` of the block container that holds the lines of
/// `declared`, which for an anonymous block is the box around it
/// (css-writing-modes-4 §2.2).
fn embeddingOf(tape: *const Tape, paragraphs: *const inline_layout.Scratch, declared: Tape.Paragraph) bidi.UnicodeBidi {
    if (!declared.is_anonymous) return declared.unicode_bidi;
    const container = tape.nodes.items(.parent)[declared.node];
    return if (position.isBlockContainer(tape, container)) paragraphs.embeddingOf(container) else .normal;
}

/// The controls that the inline box of `edge` places in the text of
/// paragraph `p` at that edge, by its `unicode-bidi`.
fn edgeControls(paragraphs: *const inline_layout.Scratch, p: u32, edge: inline_layout.Edge) []const bidi.Class {
    const box = paragraphs.kept.items[p].shaped.boxes.items[edge.box];
    const embedding = paragraphs.embeddingOf(paragraphs.declared.items[p].node + box.element);
    if (embedding == .normal) return &.{};
    const properties: bidi.Properties = .{ .direction = box.direction, .unicode_bidi = embedding };
    return if (edge.is_start) properties.inlineStart() else properties.inlineEnd();
}

/// Whether one of `boxes` has its start edge on the right and takes room at
/// an edge, which only a line that is reordered places (CSS 2.2 §8.6).
fn startsOnRight(boxes: []const inline_layout.Box) bool {
    for (boxes[1..]) |box| {
        if (box.direction != .right_to_left) continue;
        if (box.margin_left != 0 or box.margin_right != 0 or box.padding.left != 0 or box.padding.right != 0) return true;
    }
    return false;
}

/// `resolveLevels` for a paragraph whose text holds a forced break, each of
/// which ends a bidi paragraph with a level of its own under `unicode-bidi:
/// plaintext`. An inline box open at the break closes its embedding before
/// it and opens it again after it (css-writing-modes-4 §2.4.2).
noinline fn resolveSplitLevels(paragraphs: *inline_layout.Scratch, p: u32, properties: bidi.Properties) Allocator.Error!void {
    const own_gpa = paragraphs.gpa;
    const shaped = &paragraphs.kept.items[p].shaped;
    const bytes = shaped.text.items;
    const controls = &paragraphs.controls;
    const edges = paragraphs.edges.items;
    const levels = &paragraphs.byte_levels;
    levels.clearRetainingCapacity();
    var open: std.ArrayList(inline_layout.Edge) = .empty;
    defer open.deinit(own_gpa);
    var part: std.ArrayList(bidi.Level) = .empty;
    defer part.deinit(own_gpa);
    var next_edge: usize = 0;
    var start: u32 = 0;
    while (true) {
        const found = std.mem.findAnyPos(u8, bytes, start, "\n\r");
        const is_last = found == null;
        var end: u32 = @intCast(if (found) |at| at + 1 else bytes.len);
        if (std.mem.startsWith(u8, bytes[found orelse end ..], "\r\n")) end += 1;
        controls.clearRetainingCapacity();
        const override: ?bidi.Class = if (!properties.isOverride()) null else if (properties.direction == .right_to_left) .right_to_left_override else .left_to_right_override;
        if (override) |class| try controls.append(own_gpa, .{ .offset = 0, .class = class });
        for (open.items) |edge| {
            for (edgeControls(paragraphs, p, edge)) |class| try controls.append(own_gpa, .{ .offset = 0, .class = class });
        }
        while (next_edge < edges.len) : (next_edge += 1) {
            const edge = edges[next_edge];
            // A box that starts after the break is the next one's, with
            // its end where it holds nothing.
            if (!is_last and (edge.offset > end or (edge.offset == end and edge.is_start))) break;
            for (edgeControls(paragraphs, p, edge)) |class| try controls.append(own_gpa, .{ .offset = edge.offset - start, .class = class });
            if (edge.is_start) try open.append(own_gpa, edge) else _ = open.pop();
        }
        const level = try bidi.resolve(own_gpa, &paragraphs.bidi, bytes[start..end], properties.base(), controls.items, &part);
        if (controls.items.len != 0) try bidi.appendIsolates(own_gpa, &paragraphs.bidi, start, end - start, &shaped.isolates);
        if (part.items.len != 0 and levels.items.len == 0) try levels.appendNTimes(own_gpa, 0, start);
        if (part.items.len != 0) try levels.appendSlice(own_gpa, part.items) else if (levels.items.len != 0) try levels.appendNTimes(own_gpa, 0, end - start);
        if (start == 0) {
            shaped.base_level = level;
        } else if (level != shaped.base_level or shaped.levels_after.items.len != 0) {
            try shaped.levels_after.append(own_gpa, .{ .start = start, .level = level });
        }
        if (is_last or end == bytes.len) break;
        start = end;
    }
}

/// U+FFFC, which stands for an atomic inline in a paragraph's text, as
/// css-text-3 §5.1 has line breaking treat one.
const object_replacement = inline_layout.object_replacement;

/// Ends each open inline box whose last element comes before element `n`,
/// innermost first, with an end edge where the text stands.
fn closeBoxes(
    gpa: Allocator,
    kept: *inline_layout.Kept,
    edges: *std.ArrayList(inline_layout.Edge),
    open: *std.ArrayList(u32),
    ends: []const u32,
    first: u32,
    n: u32,
) Allocator.Error!void {
    const shaped = &kept.shaped;
    while (open.items.len > 1) {
        const box = open.items[open.items.len - 1];
        const end = ends[first + shaped.boxes.items[box].element];
        if (n < end) return;
        if (kept.lines.blocks.items.len != 0) try block_item.holdEnd(gpa, kept, box, end - 1 - first);
        try edges.append(gpa, .{ .offset = @intCast(shaped.text.items.len), .box = box, .is_start = false });
        open.items.len -= 1;
    }
}

/// Whether unit `u` of a paragraph's content shapes in one item with the
/// unit before it: both are runs of one font at one size that meet, no
/// edge that takes room stands between them, nor the edge of a box that
/// stands off its parent's baseline, and no line has to break there
/// (css-text-3 §7.3). One may break there as it may inside a run.
fn canJoin(
    tape: *const Tape,
    shaped: *const inline_layout.Shaped,
    edges: []const inline_layout.Edge,
    opportunities: []const line_break.Break,
    levels: []const bidi.Level,
    first: u32,
    u: usize,
) bool {
    const units = shaped.units.items;
    const before = units[u - 1];
    const unit = units[u];
    if (unit.is_atomic or before.text_end != unit.text_start or before.size != unit.size) return false;
    const payloads = tape.nodes.items(.payload);
    const a = tape.texts.items[payloads[first + before.element]];
    const b = tape.texts.items[payloads[first + unit.element]];
    if (!std.meta.eql(a.font, b.font) or (a.spacing != b.spacing and !shapeAlike(tape, .{ a.spacing, b.spacing }))) return false;
    if (std.sort.binarySearch(line_break.Break, opportunities, unit.text_start, orderOpportunity)) |found| {
        if (opportunities[found].mandatory) return false;
    }
    if (tape.bullets) |bullets| {
        // Paint draws the text of one alone as a shape.
        for ([_]u32{ before.element, unit.element }) |element| {
            if (inline_layout.bulletOf(bullets.items, first + element) != null) return false;
        }
    }
    // Characters share the room of one only within one box.
    if (a.spacing != .none and vertical.combines(tape.spacings.?.writingOf(a.spacing))) return false;
    return meetsAt(shaped, edges, levels, unit.text_start);
}

/// Whether runs of the two spacings `ids`, which differ, shape as one: what
/// differs is how their text wraps or transforms, or something else that moves
/// no glyph. Out of line, as few runs beside each other differ so.
noinline fn shapeAlike(tape: *const Tape, ids: [2]style_text_spacing.Id) bool {
    const none: style.TextSpacing = .none;
    const spacings = tape.spacings.?;
    const a = if (ids[0] == .none) none else spacings.get(ids[0]);
    const b = if (ids[1] == .none) none else spacings.get(ids[1]);
    if (a.wrapping.isNone() != b.wrapping.isNone()) return false;
    inline for (.{ "letter_spacing", "letter_share", "letter_calculation", "word_spacing", "tab_size", "variant", "writing" }) |name| {
        if (!std.meta.eql(@field(a, name), @field(b, name))) return false;
    }
    return true;
}

/// Whether the text before byte `offset` of a paragraph meets the text after
/// it: no edge there takes room or belongs to a box that stands off its
/// parent's baseline (css-text-3 §7.3). `levels` has the level of each byte,
/// or nothing when all read left to right.
inline fn meetsAt(shaped: *const inline_layout.Shaped, edges: []const inline_layout.Edge, levels: []const bidi.Level, offset: u32) bool {
    for (edges[std.sort.partitionPoint(inline_layout.Edge, edges, offset, standsBefore)..]) |edge| {
        if (edge.offset != offset) break;
        const box = shaped.boxes.items[edge.box];
        // The text, and not the box, says which edge stands between the two.
        const is_right_to_left = offset < levels.len and levels[offset] & 1 == 1;
        const is_left = edge.is_start != is_right_to_left;
        const room = if (is_left) box.margin_left + box.padding.left else box.padding.right + box.margin_right;
        if (room != 0 or box.vertical_align.isMoving()) return false;
    }
    return true;
}

fn standsBefore(offset: u32, edge: inline_layout.Edge) bool {
    return edge.offset < offset;
}

/// How the text of a paragraph from the start of `unit` to `end`, which shapes
/// by itself, goes on in the runs beside it. `levels` has the level of each
/// byte of the paragraph, or nothing when all read left to right. Out of line,
/// as few paragraphs read right to left or are vertical.
noinline fn joinsOf(shaped: *const inline_layout.Shaped, edges: []const inline_layout.Edge, levels: []const bidi.Level, unit: inline_layout.Unit, end: u32) cursive.Joins {
    return .{
        .before = if (unit.cut.before) .digits else neighborAt(shaped, edges, levels, unit.text_start),
        // A unit whose digits go on shapes in no item with the one after it.
        .after = if (unit.cut.after) .digits else neighborAt(shaped, edges, levels, end),
    };
}

fn neighborAt(shaped: *const inline_layout.Shaped, edges: []const inline_layout.Edge, levels: []const bidi.Level, at: u32) cursive.Neighbor {
    if (levels.len == 0) return .none;
    return if (cursive.joinsAt(shaped.text.items, levels, at) and meetsAt(shaped, edges, levels, at)) .letter else .none;
}

/// Shapes `bytes` as `shapeSpaced` does, beside what stands in for each
/// neighbor that `joins` names, and leaves the glyphs of `bytes` in
/// `paragraphs.joined`.
noinline fn shapeJoined(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *inline_layout.Scratch,
    declared: Tape.Paragraph,
    firsts: ?inline_layout.Firsts,
    unit: inline_layout.Unit,
    run: Tape.Text,
    bytes: []const u8,
    scale: f32,
    levels: []const bidi.Level,
    joins: cursive.Joins,
) @TypeOf(system.*).Error!text.LineRef {
    const own_gpa = paragraphs.gpa;
    const before: u32 = @intCast(joins.before.bytes().len);
    const joined = try std.mem.concat(own_gpa, u8, &.{ joins.before.bytes(), bytes, joins.after.bytes() });
    defer own_gpa.free(joined);
    const joined_levels = try own_gpa.alloc(bidi.Level, if (levels.len == 0) 0 else joined.len);
    defer own_gpa.free(joined_levels);
    if (levels.len != 0) {
        @memset(joined_levels[0..before], levels[0]);
        @memcpy(joined_levels[before..][0..levels.len], levels);
        @memset(joined_levels[before + levels.len ..], levels[levels.len - 1]);
    }
    var breaks: std.ArrayList(line_break.Break) = .empty;
    defer breaks.deinit(own_gpa);
    for (paragraphs.opportunities.items) |opportunity| {
        if (!opportunity.mandatory or opportunity.offset <= unit.text_start or opportunity.offset > unit.text_start + bytes.len) continue;
        try breaks.append(own_gpa, .{ .offset = opportunity.offset - unit.text_start + before, .mandatory = true });
    }
    var alone = unit;
    alone.text_start = 0;
    const ref = if (run.spacing != .none or unit.pseudo != .none)
        try shapeSpaced(system, gpa, tape, declared, firsts, alone, run, joined, scale, breaks.items, joined_levels)
    else
        try system.item(gpa, joined, run.font, run.size * scale, breaks.items, 0, joined_levels);
    paragraphs.joined.clearRetainingCapacity();
    var skipped: f32 = 0;
    for (system.lines.at(ref).glyphs) |glyph| {
        if (glyph.cluster < before) skipped += glyph.advance;
        if (glyph.cluster < before or glyph.cluster >= before + bytes.len) continue;
        var moved = glyph;
        moved.cluster -= before;
        moved.x -= skipped;
        try paragraphs.joined.append(own_gpa, moved);
    }
    return ref;
}

fn orderOpportunity(offset: u32, opportunity: line_break.Break) std.math.Order {
    return std.math.order(offset, opportunity.offset);
}

fn scaled(edges: geometry.Edges, scale: f32) geometry.Edges {
    return .{ .top = edges.top * scale, .right = edges.right * scale, .bottom = edges.bottom * scale, .left = edges.left * scale };
}

/// Cuts paragraph `p` of `tape` into lines `limit` device pixels wide, unless
/// it is cut so already, and keeps where each element inside it goes, in
/// logical pixels on device pixels, from its content box's corner. A paragraph
/// whose corner moved off the device pixel it was placed for, as
/// `Kept.corner` has it, places its elements again and cuts no line.
fn layOutParagraph(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, limit: f32, scale: f32, clamped: Clamped) Allocator.Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const anchor_spacing = tape.texts.items[declared.anchor].spacing;
    if (kept.laid_contents == kept.contents and kept.limit == limit and kept.text_align == declared.text_align and kept.spacing == anchor_spacing and
        (anchor_spacing == .none or (kept.lines.max_lines == clamped.max_rows and kept.lines.goes_on == clamped.goes_on and kept.lines.is_unbalanced == clamped.is_unbalanced and std.meta.eql(kept.lines.trim, clamped.trim))))
    {
        if (kept.placed_corner.eql(kept.corner)) return;
        // The records and the fragments follow the corner as they follow
        // a layout.
        kept.layouts +%= 1;
        return placeInside(tape, paragraphs, p, limit, scale);
    }
    kept.lines.max_lines = clamped.max_rows;
    kept.lines.goes_on = clamped.goes_on;
    kept.lines.trim = clamped.trim;
    kept.lines.is_unbalanced = clamped.is_unbalanced;
    if (anchor_spacing != .none) {
        setStyled(kept, tape.spacings.?.get(anchor_spacing), scale, limit);
        kept.lines.is_flipped = tape.spacings.?.writingOf(anchor_spacing).mode.hasFlippedLines();
        if (kept.lines.is_flipped) kept.lines.is_rare = true;
        if (clamped.is_lifted) kept.lines.wrapping.clamp = .none;
    } else if (kept.shaped.tailored.emergency) {
        // A run inside may still ask for breaks inside a word.
        kept.lines.indent = .{};
        kept.lines.wrapping = .{ .overflow_wrap = .anywhere };
        kept.lines.is_rare = true;
    } else {
        kept.lines.indent = .{};
        // Content that a fallback face drew in takes the rare path, whose
        // lines grow to that face.
        kept.lines.wrapping = .{};
        kept.lines.is_rare = kept.shaped.fallbacks.items.len != 0;
    }
    // Ideographs that `justify` spreads and tabs that it keeps take it too.
    const justifies = declared.text_align == .justify or kept.lines.wrapping.align_last == .justify;
    kept.lines.has_ideographs = justifies and justify.holdsIdeograph(kept.shaped.text.items);
    if (justifies) try justify.noteRuns(tape, declared, kept, own_gpa, kept.lines.wrapping.justify) else kept.lines.reaches.clearRetainingCapacity();
    kept.lines.has_tabs = justifies and kept.shaped.tabs.items.len != 0;
    if (kept.lines.has_ideographs or kept.lines.has_tabs or kept.lines.reaches.items.len != 0) kept.lines.is_rare = true;
    if (kept.lines.is_content_rare) kept.lines.is_rare = true;
    kept.spacing = anchor_spacing;
    if (kept.shaped.tabs.items.len != 0) kept.shaped.settleTabs(&kept.lines, limit);
    const content_view = kept.shaped.content();
    if (kept.floats.items.len != 0 or kept.lines.float_sizes.items.len != 0) try setFloatSizes(own_gpa, kept, scale);
    // In line, as LLVM took it before the clamp joined the check above.
    try @call(.always_inline, inline_layout.Lines.layOut, .{ &kept.lines, own_gpa, content_view, limit, declared.text_align });
    if (kept.atomics.items.len != 0) {
        const is_context = kept.lines.float_sizes.items.len != 0 and
            !position.rareLayoutOf(tape, declared.node).isInContext(tape.nodes.items(.layout)[declared.node].scroll);
        kept.hangMarker(limit, scale, is_context);
    }
    kept.laid_contents = kept.contents;
    kept.limit = limit;
    kept.text_align = declared.text_align;
    kept.layouts +%= 1;
    return placeInside(tape, paragraphs, p, limit, scale);
}

/// Keeps where each element inside paragraph `p` of `tape` goes, as its
/// lines of `limit` device pixels put it, in logical pixels on device
/// pixels, from the corner of its content box, which stands `Kept.corner`
/// from its device pixel.
pub fn placeInside(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, limit: f32, scale: f32) Allocator.Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const content_view = kept.shaped.content();
    kept.placed_corner = kept.corner;
    const at = kept.corner.offset();
    const count = tape.nodes.items(.end)[declared.node] - declared.node - 1;
    try kept.placed.resize(own_gpa, count);
    @memset(kept.placed.items, .{});
    const size = kept.lines.size;
    const width = if (std.math.isInf(limit)) size.w else limit;
    for (content_view.units, kept.lines.unit_rects.items) |unit, rect| {
        if (rect.w >= 0) kept.placed.items[unit.element - 1] = snapped(rect, scale, at);
    }
    for (content_view.boxes[1..], kept.lines.box_rects.items[1..]) |box, rect| {
        if (rect.w >= 0) kept.placed.items[box.element - 1] = snapped(rect, scale, at);
    }
    // After the boxes that `ruby.wrapBases` made, which have the anchor's place.
    kept.placed.items[0] = snapped(.{ .x = 0, .y = 0, .w = width, .h = size.h }, scale, at);
    if (kept.floats.items.len != 0) placeFloats(tape, kept, declared.node, scale, at);
    if (kept.atomics.items.len != 0) kept.placeAtomics(tape, declared.node, scale, at);
    if (kept.floats.items.len != 0 or kept.atomics.items.len != 0) try shiftParts(tape, paragraphs, p, scale, at);
    if (paragraphs.firsts.items.len != 0) try placeFirsts(tape, paragraphs, p, scale);
}

/// Gives the lines of a paragraph the indent and the wrapping of its
/// anchor's spacing `value`, at `scale`, with the widths of the marks its
/// lines may end in, in a paragraph `limit` device pixels wide. Content with emergency breaks that the anchor's own
/// wrapping does not ask for wraps as `overflow-wrap: anywhere` does,
/// since a run inside asked for them.
fn setStyled(kept: *inline_layout.Kept, value: style_text_spacing.TextSpacing, scale: f32, limit: f32) void {
    kept.lines.indent = indentOf(value.text_indent, scale, limit);
    var wrapping = value.wrappingAtEnd(kept.shaped.base_level & 1 == 1);
    if (kept.shaped.tailored.emergency and wrapping.rules().emergency == .none) wrapping.overflow_wrap = .anywhere;
    kept.lines.wrapping = wrapping;
    kept.lines.has_patterns = kept.shaped.tailored.patterns;
    kept.lines.hyphen_width = kept.marks.widthOf(.hyphen);
    kept.lines.own_hyphens = kept.marks.own_hyphens.items;
    kept.lines.ellipsis_width = kept.marks.widthOf(.ellipsis) - kept.marks.ellipsis_hang;
    kept.lines.overflow_width = kept.marks.widthOf(.overflow);
    kept.lines.overflow_room = kept.marks.overflow_room;
    kept.lines.is_phantom = kept.shaped.is_phantom;
    kept.lines.is_rare = !kept.lines.indent.isZero() or !wrapping.isNone() or kept.shaped.fallbacks.items.len != 0 or !kept.lines.trim.isNone() or kept.shaped.is_phantom;
}

/// `indent` in device pixels at `scale`, with its share as it is, and what a
/// calculation gives in a paragraph `limit` device pixels wide.
fn indentOf(indent: style_text_spacing.Indent, scale: f32, limit: f32) style_text_spacing.Indent {
    var result = indent;
    if (indent.length.calculation) |calculation| {
        @branchHint(.unlikely);
        result.length = .pixels(calculation.resolve(if (std.math.isInf(limit)) 0 else limit / scale, 0));
    }
    result.length.distance.px *= scale;
    return result;
}

/// Places the floating first letter of paragraph `p` and gives each run
/// split into parts the rectangle of all of them. Out of line, and asked
/// for only in a tape whose sheet styles a first line or a first letter.
noinline fn placeFirsts(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, scale: f32) Allocator.Error!void {
    const declared = paragraphs.declared.items[p];
    const firsts = paragraphs.firstsOf(declared.node) orelse return;
    const kept = &paragraphs.kept.items[p];
    if (firsts.letter) |letter| try typographic.placeLetter(paragraphs.gpa, kept, writingOf(tape, tape.texts.items[declared.anchor]).mode, letter, scale);
    typographic.placeParts(kept, scale);
}

/// Gives the lines of a paragraph the margin box of each float among its runs,
/// a floating first letter included, in device pixels, as layout sized it, and
/// says whether the last line holds floats alone.
/// Out of line and asked for only by a paragraph that has or had floats, so
/// that one with none pays one test.
noinline fn setFloatSizes(gpa: Allocator, kept: *inline_layout.Kept, scale: f32) Allocator.Error!void {
    kept.lines.ends_in_floats = kept.shaped.ends_in_floats;
    const sizes = &kept.lines.float_sizes;
    sizes.clearRetainingCapacity();
    const letter = &kept.typographic;
    const has_letter = letter.isLetterFloating();
    try sizes.ensureTotalCapacity(gpa, kept.floats.items.len + @intFromBool(has_letter));
    for (kept.floats.items, 0..) |offset, i| {
        if (has_letter and i == letter.letter_float) sizes.appendAssumeCapacity(.of(letter.letter_extent));
        const extent: inline_layout.PartSize = if (offset - 1 < kept.float_extents.items.len) kept.float_extents.items[offset - 1] else .{};
        sizes.appendAssumeCapacity(extent.scaled(scale));
    }
    if (has_letter and letter.letter_float >= kept.floats.items.len) sizes.appendAssumeCapacity(.of(letter.letter_extent));
    if (sizes.items.len == 0) kept.lines.own.clearRetainingCapacity();
}

/// Puts each element of each float among a paragraph's runs where the
/// paragraph's lines placed the float, from the corner of its content box,
/// in logical pixels on device pixels: layout laid each float out from the
/// corner of its margin box. The content box stands `at` from its device
/// pixel, which each float rounds from.
noinline fn placeFloats(tape: *const Tape, kept: *inline_layout.Kept, paragraph: u32, scale: f32, at: geometry.Point) void {
    // A floating first letter's float is among them, and holds no element.
    const letter = &kept.typographic;
    const has_letter = letter.isLetterFloating();
    const own = kept.lines.own.items;
    if (own.len != kept.floats.items.len + @intFromBool(has_letter)) return;
    for (kept.floats.items, 0..) |offset, i| {
        const area = own[i + @intFromBool(has_letter and i >= letter.letter_float)];
        kept.placePart(tape, paragraph, offset, scale, .{ .x = area.left + at.x, .y = area.top + at.y });
    }
}

/// Tells each paragraph inside a float or an atomic inline among the runs of
/// paragraph `p` how far that box stands from the device pixel `p`'s lines put
/// it on, and places again the elements of each that moved: a box stands
/// between two device pixels wherever the text before it on its line ends
/// there. The content box of `p` stands `at` from its device pixel.
noinline fn shiftParts(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, scale: f32, at: geometry.Point) Allocator.Error!void {
    const kept = &paragraphs.kept.items[p];
    try kept.shifts.resize(paragraphs.gpa, kept.placed.items.len);
    @memset(kept.shifts.items, .{});
    if (kept.lines.rubies.items.len != 0) {
        try ruby.place(tape, paragraphs, p, scale, at);
        // The annotations took the floats inside them along.
        if (kept.floats.items.len != 0) placeFloats(tape, kept, paragraphs.declared.items[p].node, scale, at);
    }
    const letter = &kept.typographic;
    const has_letter = letter.isLetterFloating();
    const own = kept.lines.own.items;
    if (own.len == kept.floats.items.len + @intFromBool(has_letter)) {
        for (kept.floats.items, 0..) |offset, i| {
            const area = own[i + @intFromBool(has_letter and i >= letter.letter_float)];
            try shiftPart(tape, paragraphs, p, offset, scale, .{ .x = area.left + at.x, .y = area.top + at.y });
        }
    }
    const units = kept.shaped.units.items;
    for (kept.atomics.items) |offset| {
        const u = inline_layout.unitOf(units, offset) orelse continue;
        const corner = kept.lines.unit_rects.items[u];
        if (corner.w < 0) continue;
        try shiftPart(tape, paragraphs, p, offset, scale, .{ .x = corner.x + at.x, .y = corner.y + at.y });
    }
}

/// `shiftParts` for the float or the atomic inline at `offset` from the
/// element of paragraph `p`, whose margin box's corner stands `corner`
/// device pixels from the device pixel of the content box's corner.
pub fn shiftPart(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, offset: u32, scale: f32, corner: geometry.Point) Allocator.Error!void {
    const ends = tape.nodes.items(.end);
    const declared = paragraphs.declared.items;
    const paragraph = declared[p].node;
    const end = ends[paragraph + offset];
    const around = &paragraphs.kept.items[p];
    if (offset - 1 >= around.float_rects.items.len) return;
    const spot = around.spotOf(tape, offset, scale, corner);
    const from: geometry.Point = .{ .x = corner.x - spot.pixel.x, .y = corner.y - spot.pixel.y };
    const shift: LineCache.Corner = .fromParts(.{ @floatCast(from.x), @floatCast(from.y) });
    around.shifts.items[offset - 1] = shift;
    const is_apart = !shift.eql(.{}) and !tape.layout_scratch.?.apart.has_modes;
    if (is_apart) for (offset..end - paragraph) |e| {
        if (e - 1 >= around.exact_rects.items.len) break;
        const steps = around.stepsOf(@intCast(e), scale, spot);
        around.shifts.items[e - 1] = .fromParts(.{ @floatCast(from.x - steps[0]), @floatCast(from.y - steps[1]) });
    };
    // The paragraphs of the box itself: each declared inside it that no
    // paragraph declared before it there holds, which takes its own shift
    // from the paragraph around it.
    var q = p + 1;
    while (q < declared.len and declared[q].node < end) {
        const node = declared[q].node;
        if (node < paragraph + offset) {
            q += 1;
            continue;
        }
        const inner = &paragraphs.kept.items[q];
        const next = ends[node];
        defer while (q < declared.len and declared[q].node < next) : (q += 1) {};
        const lie = css_flows.Lines.between(tape, node, paragraph);
        const own: LineCache.Corner = if (is_apart) around.shifts.items[node - paragraph - 1] else if (lie.isPlain()) shift else lie.cornerFromTape(shift);
        const is_placed = inner.laid_shift.eql(own) and (!is_apart or own.eql(shift));
        if (is_placed and inner.shift.eql(own)) continue;
        const before = inner.shift.offset();
        const now = own.offset();
        const base = inner.corner.offset();
        inner.shift = own;
        var down = now.y - before.y;
        if (spot.cut != null) {
            const top = inner.cut_top + down;
            down -= @floor(top + css_layout.halvesOf(css_flows.frameOf(tape))[1]);
            inner.cut_top += down;
        }
        inner.corner = .fromParts(.{ @floatCast(base.x - before.x + now.x), @floatCast(base.y + down) });
        if (!inner.is_shaped or std.math.isNan(inner.limit)) continue;
        // One out of flow in the box may not be measured yet, and still hold
        // the elements of a paragraph that the last tape had in its place.
        if (inner.placed.items.len != next - node - 1) continue;
        if (!inner.placed_corner.eql(inner.corner)) {
            inner.layouts +%= 1;
            try placeInside(tape, paragraphs, q, inner.limit, scale);
        }
        if (is_placed) continue;
        // What is inside it goes where its lines now put it, as
        // `placeParagraphs` of layout.zig put it in the box's own layout.
        const kept = &paragraphs.kept.items[p];
        const at = node - paragraph;
        if (at - 1 >= kept.placed.items.len) continue;
        const box = kept.placed.items[at - 1];
        const start = if (lie.isPlain()) geometry.Point{ .x = box.x, .y = box.y } else lie.cornerOf(box);
        for (inner.placed.items, at..) |placed, e| {
            if (e >= kept.placed.items.len) break;
            const inside: geometry.Rect = .{ .x = inner.inset.x + placed.x, .y = inner.inset.y + placed.y, .w = placed.w, .h = placed.h };
            const rect = if (lie.isPlain()) inside else lie.toTape(inside);
            kept.placed.items[e] = .{ .x = start.x + rect.x, .y = start.y + rect.y, .w = rect.w, .h = rect.h };
        }
    }
}

/// A rectangle in device pixels, from a corner that stands `at` from its
/// device pixel, with each edge moved to the nearest device pixel of the
/// page, a half up, as WebKit's `snapRectToDevicePixels` moves it, in
/// logical pixels from that device pixel.
pub fn snapped(rect: geometry.Rect, scale: f32, at: geometry.Point) geometry.Rect {
    const left = @floor(rect.x + at.x + 0.5);
    const top = @floor(rect.y + at.y + 0.5);
    const right = @floor(rect.x + rect.w + at.x + 0.5);
    const bottom = @floor(rect.y + rect.h + at.y + 0.5);
    return .{ .x = left / scale, .y = top / scale, .w = (right - left) / scale, .h = (bottom - top) / scale };
}

/// Appends the glyph records of text element `n` of `tape`, a run of
/// paragraph `p` of `mode`, which `is_vertical` where it is vertical, to
/// `out`, with the paragraph's content box corner at `origin`, or that of the
/// corner where its flow starts in a vertical one.
/// The run learns where its records are, which a look that colors
/// it rewrites. New glyph bitmaps go to `target` as uploads. The paragraph's
/// records are made once for each layout, scale and atlas, and each run copies
/// its part.
pub fn paintRun(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    p: u32,
    n: u32,
    mode: style.WritingMode,
    comptime is_vertical: bool,
    origin: geometry.Point,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!void {
    const paragraphs = tape.paragraphScratch().?;
    const kept = &paragraphs.kept.items[p];
    const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
    const first = out.items.len;
    run.first_record = @intCast(first);
    run.end_record = @intCast(first);
    if (!kept.is_shaped or std.math.isNan(kept.limit)) return;
    if (kept.records_layouts != kept.layouts or kept.records_scale != target.scale or kept.records_generation != system.atlas.generation or
        !kept.records_corner.eql(kept.corner))
    {
        try makeParagraphRecords(system, gpa, paragraphs.gpa, kept, target, mode, is_vertical);
        if (target.has_damage) noteOverhang(system, kept, mode);
    }
    if (paragraphs.paints_anchors) {
        // A shadow counts the records of a text from before them.
        if (n == kept.raising_run and tape.text_shadows == null) {
            try raiseMarks(gpa, tape, p, out);
            run.first_record = @intCast(out.items.len);
            run.end_record = run.first_record;
        }
        if (paragraphs.firsts.items.len != 0) return typographic.paintRun(gpa, tape, paragraphs, p, n, origin, .{ .target = target, .atlas = &system.atlas }, out);
    }
    const element = n - paragraphs.declared.items[p].node;
    const u = paintedUnit(kept, element) orelse return;
    const range = kept.unit_records.items[u];
    const records = kept.records.items[range[0]..range[1]];
    try scene.ensureUnusedRecords(out, gpa, records.len);
    @call(.always_inline, text_system.placeRecords, .{ out.addManyAsSliceAssumeCapacity(records.len), records, origin, run.color });
    run.end_record = @intCast(out.items.len);
}

/// Has `system` note how far the glyphs of each run of a paragraph of `mode`
/// reach out of the run's rectangle, once the paragraph's records are made.
noinline fn noteOverhang(system: anytype, kept: *const inline_layout.Kept, mode: style.WritingMode) void {
    if (mode == .horizontal_tb) return noteOverhangIn(system, kept, .horizontal_tb);
    noteOverhangIn(system, kept, mode);
}

inline fn noteOverhangIn(system: anytype, kept: *const inline_layout.Kept, mode: style.WritingMode) void {
    const units = kept.shaped.units.items;
    const placed = kept.placed.items;
    for (units, kept.unit_records.items) |unit, range| {
        if (range[0] != range[1]) system.noteOverhang(kept.records.items[range[0]..range[1]], vertical.rectOf(mode, placed[unit.element - 1]));
    }
    const first_letter = &kept.typographic;
    if (!first_letter.isLetterFloating()) return;
    const range = first_letter.letter_records;
    system.noteOverhang(kept.records.items[range[0]..range[1]], vertical.rectOf(mode, placed[units[first_letter.letter_unit].element - 1]));
}

/// The unit of the paragraph whose element is `element`. Paint takes the
/// runs in the order of the text, so it looks first from the unit after
/// the one it found last, and searches all of them only when that fails, as
/// it does for the first run of a frame. A search for every run cost a
/// paragraph of 50 runs 3,800 instructions a frame.
fn paintedUnit(kept: *inline_layout.Kept, element: u32) ?usize {
    const units = kept.shaped.units.items;
    var u: usize = kept.painted_unit;
    while (u < units.len and units[u].element < element) u += 1;
    if (u >= units.len or units[u].element != element) {
        u = std.sort.binarySearch(inline_layout.Unit, units, element, orderUnit) orelse return null;
    }
    kept.painted_unit = @intCast(u + 1);
    return u;
}

fn orderUnit(element: u32, unit: inline_layout.Unit) std.math.Order {
    return std.math.order(element, unit.element);
}

/// Appends the records of mark `kind` that `line` ends in, at the end its
/// paragraph reads to, or a hyphen after the word it breaks where that reads
/// the other way, on the root's baseline, and returns whether every
/// glyph of it has its bitmap, as `appendGlyphRecords` does. Out of line, as
/// few lines end in a mark.
noinline fn appendMark(
    system: anytype,
    gpa: Allocator,
    kept: *const inline_layout.Kept,
    line: inline_layout.Line,
    kind: inline_layout.Marks.Kind,
    scale: f32,
    mode: style.WritingMode,
    target: *scene.Scene,
    made: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!bool {
    const own = if (kind == .hyphen) inline_layout.OwnHyphen.before(kept.marks.own_hyphens.items, line.end) else null;
    const mark = if (own) |found| found.mark else kept.marks.of(kind) orelse return true;
    const size = if (own) |found| found.size else kept.marks.size;
    // An ellipsis stands after the hyphen.
    const hang = if (line.mark.hasEllipsis()) kept.marks.ellipsis_hang else 0;
    const content_view = kept.shaped.content();
    // The hyphen stands inside the boxes whose edges the line repeats.
    const edges = if (kind == .hyphen and content_view.levels.len == 0) kept.lines.repeatedAfter(line) else 0;
    const beside = (if (kind == .hyphen and line.mark == .hyphen_ellipsis) kept.marks.widthOf(.ellipsis) else 0) - hang + edges;
    const at = kept.corner.offset();
    const within = if (kind == .hyphen) kept.lines.hyphenWithin(content_view, line) else null;
    const x = at.x + (within orelse (line.offset + if (content_view.isRightToLeft(line.first)) beside else line.stretchedWidth(content_view) - mark.width - beside));
    // It stands on the baseline of its text, which `vertical-align` may move.
    const y = if (own != null) kept.lines.positions.items[line.end - 1].y else line.top + line.baseline;
    const pen: geometry.Point = .{ .x = x, .y = y + at.y };
    const glyphs = kept.marks.glyphs.items[mark.first..mark.end];
    const is_right_to_left = content_view.isRightToLeft(line.first);
    const width = widthOf(glyphs);
    const shown = (if (kind == .ellipsis) shownWidth(kept, line, width, glyphs, is_right_to_left) else null) orelse
        return appendMarkGlyphs(system, gpa, size, glyphs, pen, scale, mode, target, made);
    // The clusters of a string in two directions that the cut keeps need not
    // follow one another.
    var first: usize = 0;
    while (first < glyphs.len) {
        const cluster: Cluster = .of(glyphs, first, width, is_right_to_left);
        defer first = cluster.end;
        if (cluster.far > shown) continue;
        if (!try appendMarkGlyphs(system, gpa, kept.marks.size, glyphs[first..cluster.end], pen, scale, mode, target, made)) return false;
    }
    const over = kept.marks.overflow orelse return true;
    const over_glyphs = kept.marks.glyphs.items[over.first..over.end];
    const over_x = if (is_right_to_left) width - shown - over.width else shown;
    return appendMarkGlyphs(system, gpa, kept.marks.size, over_glyphs, .{ .x = pen.x + over_x, .y = pen.y }, scale, mode, target, made);
}

/// Appends the records of `glyphs`, each at its place from `at`, and returns
/// whether every one has its bitmap.
fn appendMarkGlyphs(
    system: anytype,
    gpa: Allocator,
    size: u32,
    glyphs: []const text.ShapedGlyph,
    at: geometry.Point,
    scale: f32,
    mode: style.WritingMode,
    target: *scene.Scene,
    made: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!bool {
    var left = glyphs;
    while (left.len != 0) {
        var pens: [16]geometry.Point = undefined;
        var firsts: [16]u32 = undefined;
        const some = left[0..@min(left.len, pens.len)];
        for (some, pens[0..some.len]) |glyph, *pen| pen.* = .{ .x = at.x + glyph.x, .y = at.y };
        const is_whole = if (mode.isVertical())
            try system.appendVerticalRecords(mode, gpa, size, some, pens[0..some.len], firsts[0..some.len], scale, target, made)
        else
            try system.appendGlyphRecords(gpa, size, some, pens[0..some.len], firsts[0..some.len], scale, target, made);
        if (!is_whole) return false;
        left = left[some.len..];
    }
    return true;
}

/// How far `glyphs`, a string in visual order, reach from its left.
fn widthOf(glyphs: []const text.ShapedGlyph) f32 {
    var width: f32 = 0;
    for (glyphs) |glyph| width = @max(width, glyph.x + glyph.advance);
    return width;
}

/// A cluster of a string: where its glyphs end, and how far it reaches from the
/// edge the string starts at.
const Cluster = struct {
    end: usize,
    far: f32,

    /// The one that starts at `first` in `glyphs`, a string `width` wide.
    fn of(glyphs: []const text.ShapedGlyph, first: usize, width: f32, is_right_to_left: bool) Cluster {
        var result: Cluster = .{ .end = first, .far = 0 };
        while (result.end < glyphs.len and glyphs[result.end].cluster == glyphs[first].cluster) : (result.end += 1) {
            const glyph = glyphs[result.end];
            result.far = @max(result.far, if (is_right_to_left) width - glyph.x else glyph.x + glyph.advance);
        }
        return result;
    }
};

/// How much of the string of `block-ellipsis` that ends `line`, `glyphs` of
/// `width` in all, `text-overflow` leaves where the string is wider than the
/// line, or null where it fits. It keeps whole clusters, and at least the first
/// (css-overflow-4 §4.1, §4.2). Out of line, as few lines end in a string.
noinline fn shownWidth(kept: *const inline_layout.Kept, line: inline_layout.Line, width: f32, glyphs: []const text.ShapedGlyph, is_right_to_left: bool) ?f32 {
    if (kept.lines.wrapping.overflow != .ellipsis or std.math.isInf(kept.limit)) return null;
    // The right edge of a line stands on a whole pixel.
    const limit = if (is_right_to_left) line.offset + line.width + kept.limit - @floor(kept.limit) else kept.limit - line.offset;
    if (width - kept.marks.ellipsis_hang <= limit + wrap.tolerance) return null;
    const room = limit - kept.marks.widthOf(.overflow);
    var shown: f32 = 0;
    var nearest = std.math.inf(f32);
    var first: usize = 0;
    while (first < glyphs.len) {
        const cluster: Cluster = .of(glyphs, first, width, is_right_to_left);
        nearest = @min(nearest, cluster.far);
        if (cluster.far <= room + wrap.tolerance) shown = @max(shown, cluster.far);
        first = cluster.end;
    }
    return if (shown == 0) nearest else shown;
}

/// Appends to `out` the records of the marks that end lines of paragraph `p`
/// of `tape` for what its block cuts off, with the corner of its content box at
/// `origin`. They take the look of the block (css-overflow-4 §4.1, §4.2), so
/// its anchor, element `n`, learns where they are.
pub noinline fn paintMarks(
    system: anytype,
    gpa: Allocator,
    tape: *Tape,
    p: u32,
    n: u32,
    origin: geometry.Point,
    target: *scene.Scene,
    out: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!void {
    const paragraphs = tape.paragraphScratch().?;
    const kept = &paragraphs.kept.items[p];
    if (!kept.is_shaped or std.math.isNan(kept.limit)) return;
    const lines = kept.lines.lines.items;
    const anchor = &tape.texts.items[tape.nodes.items(.payload)[n]];
    const first_color, const color = typographic.colorsOf(tape, paragraphs, p);
    // Scratch until the records of the runs are next made.
    const made = &kept.spare_records;
    try made.ensureTotalCapacity(paragraphs.gpa, lines.len * kept.marks.longest());
    try out.ensureTotalCapacity(gpa, out.items.len + lines.len * kept.marks.longest());
    var attempts: u2 = 0;
    attempt: while (attempts < 2) : (attempts += 1) {
        const generation = system.atlas.generation;
        made.clearRetainingCapacity();
        var in_first: usize = 0;
        for (lines, 0..) |line, index| {
            if (line.mark != .overflow and !line.mark.hasEllipsis()) continue;
            if (!try appendMark(system, gpa, kept, line, if (line.mark == .overflow) .overflow else .ellipsis, target.scale, writingOf(tape, anchor.*).mode, target, made) or system.atlas.generation != generation) continue :attempt;
            // The ellipsis of a clamp is in no `::first-line`
            // (css-overflow-4 §4.2).
            if (index == 0 and !line.mark.hasEllipsis()) in_first = made.items.len;
        }
        kept.typographic.mark_records = @intCast(in_first);
        anchor.first_record = @intCast(out.items.len);
        text_system.placeRecords(out.addManyAsSliceAssumeCapacity(in_first), made.items[0..in_first], origin, first_color);
        text_system.placeRecords(out.addManyAsSliceAssumeCapacity(made.items.len - in_first), made.items[in_first..], origin, color);
        anchor.end_record = @intCast(out.items.len);
        if (made.items.len != 0) kept.raising_run = raisingRun(tape, paragraphs, p);
        return;
    }
    return error.AtlasFull;
}

/// Draws the marks that `paintMarks` drew for paragraph `p` of `tape` again,
/// and no more where they were, since a mark stands above the boxes of its line.
/// `raisingRun` says before which run.
pub noinline fn raiseMarks(gpa: Allocator, tape: *Tape, p: u32, out: *std.ArrayList(scene.Record)) Allocator.Error!void {
    const paragraphs = tape.paragraphScratch().?;
    const anchor = &tape.texts.items[paragraphs.declared.items[p].anchor];
    const held = anchor.first_record & Tape.Text.held_flag;
    const first = anchor.first_record & ~Tape.Text.held_flag;
    const end = anchor.end_record & ~Tape.Text.held_flag;
    // A mark that nothing covers stays where it is. A box with no look yet has a
    // quad where a hover may give it one.
    for (out.items[end..]) |record| {
        if (record.kind != .glyph and record.rect.w > 0) break;
    } else return;
    try out.ensureUnusedCapacity(gpa, end - first);
    anchor.first_record = @as(u32, @intCast(out.items.len)) | held;
    out.appendSliceAssumeCapacity(out.items[first..end]);
    anchor.end_record = @as(u32, @intCast(out.items.len)) | held;
    for (out.items[first..end]) |*record| record.* = .quad(.{ .rect = .{} });
    paragraphs.kept.items[p].raised_from = end;
}

/// The last run of paragraph `p` of `tape` in an inline box that goes on past the
/// mark of its line, or `none`. A box that is painted in a layer of its own
/// stays above the marks (CSS 2.2 Appendix E).
fn raisingRun(tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32) u32 {
    const kept = &paragraphs.kept.items[p];
    const node = paragraphs.declared.items[p].node;
    const boxes = kept.shaped.boxes.items;
    var asked: u32 = 0;
    var is_past = false;
    var units = std.mem.reverseIterator(kept.shaped.units.items);
    while (units.next()) |unit| {
        if (unit.box == 0 or unit.is_atomic) continue;
        var outermost = unit.box;
        while (boxes[outermost].parent != 0) outermost = boxes[outermost].parent;
        if (outermost != asked) is_past = goesPastMark(&kept.lines, boxes[outermost]);
        asked = outermost;
        if (is_past and !isInLayer(tape, node + unit.element, node)) return node + unit.element;
    }
    return inline_layout.Typographic.none;
}

/// Whether element `n`, inside the paragraph at `node`, is in an inline box that
/// is painted in a layer of its own.
fn isInLayer(tape: *const Tape, n: u32, node: u32) bool {
    const parents = tape.nodes.items(.parent);
    var around = parents[n];
    while (around != node) : (around = parents[around]) {
        if (position.isLayer(tape, around)) return true;
    }
    return false;
}

/// Whether `box`, which holds a glyph, goes on under the mark of one of `lines`,
/// as `Lines.placeCut` has it.
fn goesPastMark(lines: *const inline_layout.Lines, box: inline_layout.Box) bool {
    const all = lines.lines.items;
    const next = std.sort.partitionPoint(inline_layout.Line, all, box.first + 1, inline_layout.startsBefore);
    for (all[next -| 1..]) |line| {
        if (line.first >= box.end) return false;
        if (lines.isCut(line) and (line.hides_glyphs or box.end > line.end)) return true;
    }
    return false;
}

/// Appends the records of the glyphs of `line` that its mark did not take the
/// place of, as `makeParagraphRecords` does for a line that hides none, and
/// returns whether the atlas had room for each. `on` is what the line holds.
/// Out of line, as only a line in two directions hides glyphs within it.
noinline fn appendShownGlyphs(
    system: anytype,
    gpa: Allocator,
    kept: *inline_layout.Kept,
    line: inline_layout.Line,
    on: inline_layout.OnLine,
    positions: []const geometry.Point,
    scale: f32,
    mode: style.WritingMode,
    target: *scene.Scene,
    made: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!bool {
    const content_view = kept.shaped.content();
    const firsts = kept.spare_glyph_records.items;
    for (content_view.units[on.first..on.end]) |unit| {
        const end = @min(unit.end, line.end);
        var first = @max(unit.first, line.first);
        while (first < end) {
            var next = first + 1;
            const is_hidden = kept.lines.isHidden(first);
            while (next < end and kept.lines.isHidden(next) == is_hidden) next += 1;
            if (is_hidden or unit.is_atomic) {
                @memset(firsts[first..next], @intCast(made.items.len));
            } else if (mode.isVertical()) {
                if (!try system.appendVerticalRecords(mode, gpa, unit.size, content_view.glyphs[first..next], positions[first..next], firsts[first..next], scale, target, made)) return false;
            } else if (!try system.appendGlyphRecords(gpa, unit.size, content_view.glyphs[first..next], positions[first..next], firsts[first..next], scale, target, made)) return false;
            first = next;
        }
    }
    return true;
}

/// Makes the glyph records of a paragraph's lines from the device pixel its
/// content box stands `Kept.corner` from, so each glyph rounds once from its
/// place on the page, and notes each unit's part. A line with the same glyphs
/// at the same place as last time takes its old records. When the atlas starts
/// over, it starts over too, as `System.makeRecords` does. `paintRun` is its
/// one caller: a second cost the benchmark's paragraphs about 6,600
/// instructions a frame each. The paragraph is of `mode`, which `is_vertical`
/// where it is vertical.
fn makeParagraphRecords(
    system: anytype,
    gpa: Allocator,
    own_gpa: Allocator,
    kept: *inline_layout.Kept,
    target: *scene.Scene,
    mode: style.WritingMode,
    comptime is_vertical: bool,
) @TypeOf(system.*).Error!void {
    const content_view = kept.shaped.content();
    const scale = target.scale;
    const lines = kept.lines.lines.items;
    const glyph_count = content_view.glyphs.len;
    // Each pen stands where the lines put it from the corner of the content
    // box. A paragraph that stands off its device pixel moves them by that
    // much first, so that the records round from the page.
    const at = kept.corner.offset();
    const positions = if (at.x == 0 and at.y == 0) kept.lines.positions.items else try movedPens(own_gpa, kept, at);
    const has_marks = kept.marks.hasAny();
    const mark_room = if (has_marks) lines.len * kept.marks.longest() else 0;
    try kept.spare_records.ensureTotalCapacity(own_gpa, glyph_count + kept.typographic.letter_glyphs.items.len + mark_room);
    try kept.spare_glyph_records.resize(own_gpa, glyph_count + 1);
    try kept.unit_records.resize(own_gpa, content_view.units.len);
    try kept.records_lines.ensureTotalCapacity(own_gpa, lines.len);
    var can_keep = kept.records_contents == kept.contents and kept.records_scale == scale and
        kept.records_generation == system.atlas.generation and kept.glyph_records.items.len == glyph_count + 1 and
        kept.records_corner.eql(kept.corner) and !kept.lines.is_spread and !kept.has_spread_records;
    var attempts: u2 = 0;
    attempt: while (attempts < 2) : (attempts += 1) {
        const generation = system.atlas.generation;
        const made = &kept.spare_records;
        const firsts = kept.spare_glyph_records.items;
        made.clearRetainingCapacity();
        const old_lines = kept.records_lines.items;
        var old_index: usize = 0;
        var on: inline_layout.OnLine = .start;
        // The glyphs that no line holds, past a line an ellipsis ended or
        // a clamp dropped, have no records.
        var covered: u32 = 0;
        for (lines) |line| {
            if (has_marks) {
                if (line.first > covered) @memset(firsts[covered..line.first], @intCast(made.items.len));
                covered = line.end;
            }
            on.advance(content_view.units, line);
            if (can_keep) {
                while (old_index < old_lines.len and old_lines[old_index].first < line.first) old_index += 1;
                if (old_index < old_lines.len and old_lines[old_index].isPlacedAlike(line) and (!has_marks or old_lines[old_index].isMarkedAlike(line))) {
                    const old_firsts = kept.glyph_records.items;
                    const from = old_firsts[line.first];
                    const to = old_firsts[line.end];
                    const start: u32 = @intCast(made.items.len);
                    made.appendSliceAssumeCapacity(kept.records.items[from..to]);
                    for (firsts[line.first..line.end], old_firsts[line.first..line.end]) |*first, old| first.* = old - from + start;
                    continue;
                }
            }
            var units = content_view.units[on.first..on.end];
            if (line.hides_glyphs) {
                @branchHint(.unlikely);
                if (!try appendShownGlyphs(system, gpa, kept, line, on, positions, scale, mode, target, made) or system.atlas.generation != generation) {
                    can_keep = false;
                    continue :attempt;
                }
                units = &.{};
            }
            for (units) |unit| {
                const first = @max(unit.first, line.first);
                const end = @min(unit.end, line.end);
                if (first >= end) continue;
                if (unit.is_atomic) {
                    @memset(firsts[first..end], @intCast(made.items.len));
                    continue;
                }
                // In line: `appendMark` appends a mark's records through it
                // too, and with that second caller LLVM kept it out of
                // line here, which cost the benchmark's warm paragraph 5%.
                const is_whole = if (is_vertical)
                    try system.appendVerticalRecords(mode, gpa, unit.size, content_view.glyphs[first..end], positions[first..end], firsts[first..end], scale, target, made)
                else
                    try @call(.always_inline, @TypeOf(system.*).appendGlyphRecords, .{ system, gpa, unit.size, content_view.glyphs[first..end], positions[first..end], firsts[first..end], scale, target, made });
                if (!is_whole or system.atlas.generation != generation) {
                    can_keep = false;
                    continue :attempt;
                }
            }
            if (line.mark.hasHyphen()) {
                @branchHint(.unlikely);
                if (!try appendMark(system, gpa, kept, line, .hyphen, scale, mode, target, made) or system.atlas.generation != generation) {
                    can_keep = false;
                    continue :attempt;
                }
            }
        }
        if (!has_marks and lines.len != 0) covered = lines[lines.len - 1].end;
        if (glyph_count > covered) @memset(firsts[covered..glyph_count], @intCast(made.items.len));
        firsts[glyph_count] = @intCast(made.items.len);
        // A floating first letter's records come after every glyph's.
        if (kept.typographic.isLetterFloating() and
            (!try typographic.appendLetterRecords(system, gpa, own_gpa, kept, target, mode, made) or system.atlas.generation != generation))
        {
            can_keep = false;
            continue :attempt;
        }
        std.mem.swap(std.ArrayList(scene.Record), &kept.records, &kept.spare_records);
        std.mem.swap(std.ArrayList(u32), &kept.glyph_records, &kept.spare_glyph_records);
        kept.records_lines.clearRetainingCapacity();
        kept.records_lines.appendSliceAssumeCapacity(lines);
        for (content_view.units, kept.unit_records.items) |unit, *range| {
            range.* = if (unit.is_atomic or unit.first == unit.end)
                .{ 0, 0 }
            else
                .{ kept.glyph_records.items[unit.first], kept.glyph_records.items[unit.end] };
        }
        kept.records_layouts = kept.layouts;
        kept.records_contents = kept.contents;
        kept.records_scale = scale;
        kept.records_generation = generation;
        kept.records_corner = kept.corner;
        kept.has_spread_records = kept.lines.is_spread;
        return;
    }
    return error.AtlasFull;
}

/// The pens of a paragraph's glyphs moved by `at`, how far the corner of
/// its content box stands from its device pixel, in the paragraph's own
/// list. Out of line, as few paragraphs stand off a device pixel.
noinline fn movedPens(own_gpa: Allocator, kept: *inline_layout.Kept, at: geometry.Point) Allocator.Error![]const geometry.Point {
    const positions = kept.lines.positions.items;
    try kept.corner_pens.resize(own_gpa, positions.len);
    for (kept.corner_pens.items, positions) |*to, from| to.* = .{ .x = from.x + at.x, .y = from.y + at.y };
    return kept.corner_pens.items;
}

test {
    _ = caret;
    _ = typographic;
}

const testing = std.testing;
const Core = @import("../Window.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// A view of a block 100 wide that holds a float 84 wide and a text of
/// `words` words of one glyph beside it, in text 16 pixels high, whose
/// glyphs the test stack makes 8 wide: the float leaves each row 16, which
/// holds one word.
fn ManyRows(comptime words: usize) type {
    return struct {
        pub const Props = struct {};

        const bytes = bytes: {
            var made: [2 * words - 1]u8 = @splat(' ');
            for (0..words) |word| made[2 * word] = 'a';
            const kept = made;
            break :bytes kept;
        };

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
            defer ui.close(root);
            ui.styleText(.{ .size = 16 });
            ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 84 }, .height = .{ .fixed = 16 * words } }));
            ui.write(&bytes, .{ .wrap = .words });
        }
    };
}

test "a text beside a float lays out every row it has in the room the float leaves, past sixty-four rows (CSS 2.2 9.5)" {
    const words = 80;
    var window: TestWindow = try .init(testing.allocator, testing.io, ManyRows(words), .{}, .{});
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var row: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        try testing.expectEqual(84, record.rect.x);
        try testing.expectEqual(16 * @as(f32, @floatFromInt(row)), record.rect.y);
        row += 1;
    }
    try testing.expectEqual(words, row);
    try testing.expectEqual(16 * words, window.core.tapeOf(Core.root).nodes.items(.rect)[2].h);
}

test "a warm frame of a text cut beside a float allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, ManyRows(80), .{}, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    for (0..2) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
