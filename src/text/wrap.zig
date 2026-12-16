//! Cutting a shaped line into rows.
//!
//! A text is shaped once, one segment for each stretch between hard line
//! breaks, with every glyph on one long line. `place` keeps a `Break` for
//! each place the line may be cut, holding the pen positions around it.
//! `rows` then wraps greedily over those breaks alone, so wrapping to a new
//! width reads no glyph and shapes nothing.
//!
//! Lengths are in device pixels, as the text stack reports them.
//!
//! `SegmentIterator` follows `std.mem.SplitIterator`, and `rows` writes into
//! the caller's buffer and returns what it wrote, as `std.mem.print` does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.lang.assert;
const line_break = @import("line_break.zig");
const text = @import("../text.zig");
const wrapping = @import("wrapping.zig");

/// A place where a row may end.
pub const Break = struct {
    /// The glyph that the next row starts with.
    glyph: u32,
    /// The pen position where the next row starts, from the start of the
    /// line.
    x: f32,
    /// The pen position where the content before the break ends: `x` less
    /// the white space that hangs when a row is cut here.
    content_end: f32,
    /// Whether a row must end here. The last break of a line is the end of
    /// the text, which is mandatory.
    mandatory: bool,
    /// When a row may end here besides where it must. One field and not
    /// two flags, so that `place` writes a break's two bytes of flags with
    /// one store, as it did before the patterns.
    kind: Kind = .soft,

    pub const Kind = enum {
        /// A soft wrap opportunity, or the end of the text.
        soft,
        /// A row may end here only when the word around it does not fit
        /// a row alone, as `line_break.Break.is_emergency` says.
        emergency,
        /// The patterns of the text's language put the break inside a
        /// word, as `line_break.Break.is_hyphen` says, or a soft hyphen
        /// stands before it in a text that shows one, so that a row that
        /// ends here shows a hyphen.
        hyphen,
        /// A soft wrap opportunity after a solidus, as
        /// `line_break.Break.is_after_solidus` says, which ranks below the
        /// others: a row ends here only where no break of the kind `soft`
        /// or `hyphen` since it started keeps it within the limit.
        after_solidus,
    };
};

/// A run of glyphs drawn on one baseline.
pub const Row = struct {
    /// The first glyph, and one past the last.
    first: u32,
    end: u32,
    /// The pen position of the row's start, from the start of the line. A
    /// glyph's place in the row is its `x` less this.
    x: f32,
    /// The width of the content. A row cut by wrapping leaves the white
    /// space before the cut out of its width. A row that a mandatory break
    /// ends keeps the white space before it. A row that shows an ellipsis
    /// counts it: one at its end starts at this width less its own.
    width: f32,
    /// Where the row shows an ellipsis in place of the glyphs it leaves
    /// out. A row with one at its end shows its glyphs up to `end`, which
    /// the cut moved back, and one with one at its start or in its middle
    /// keeps `first` and `end` and shows `kept` of the glyphs between.
    ellipsis: Ellipsis.Place = .none,
    /// Whether the row ends at a soft hyphen, or inside a word where the
    /// patterns of its language break it, and shows a hyphen after its
    /// glyphs, which `width` counts, as `markHyphens` sets it.
    hyphen: bool = false,
    /// Which glyphs a row whose ellipsis stands at its start or in its
    /// middle shows. Zero for every other row.
    kept: Kept = .{},

    /// How many of a row's glyphs it shows before its ellipsis, from
    /// `first`, and after it, up to `end`.
    pub const Kept = struct {
        before: u32 = 0,
        after: u32 = 0,
    };

    /// Whether the row keeps the end of its glyphs and leaves out some
    /// before it, as an ellipsis at its start or in its middle does, so
    /// that it shows only `kept` of them.
    pub fn keepsEnd(row: Row) bool {
        return row.ellipsis == .start or row.ellipsis == .middle;
    }

    /// One past the last glyph the row shows before its ellipsis, or
    /// before its end where it keeps no end.
    pub fn headEnd(row: Row) u32 {
        return if (row.keepsEnd()) row.first + row.kept.before else row.end;
    }

    /// The first glyph the row shows after its ellipsis, which is `end`
    /// where it keeps no end.
    pub fn tailStart(row: Row) u32 {
        return if (row.keepsEnd()) row.end - row.kept.after else row.end;
    }
};

/// What becomes of a line in a width it does not fit, besides being cut at
/// its hard line breaks.
///
/// One word, as `std.elf.Elf64.Dyn` packs its tag, so that a line compares
/// the rule it was cut by with the one asked for in one comparison on the
/// path of every text: with fields of their own, LLVM tested the flags
/// with one mask while each was a bool, and shifted and compared the place
/// of the ellipsis as a byte of its own, six instructions more for each
/// text of the benchmark's scenes of small texts.
pub const Cut = bitpack struct(u64) {
    /// The most rows to keep. The rows past it are dropped. In the low
    /// bits, so that reading it takes no shift.
    max_rows: u32 = unlimited,
    /// Whether rows also end at the break opportunities that keep them
    /// within the width.
    wrap: bool = true,
    /// Where a row wider than the width shows an ellipsis in place of the
    /// glyphs that do not fit: after the start it keeps, before the end it
    /// keeps, or between the two. When rows were dropped, the last row
    /// kept ends in one too, whatever the place, since what was dropped
    /// follows it.
    ellipsis: Ellipsis.Place = .none,
    /// Whether what holds the line goes on past its rows, as a clamp goes
    /// on to the texts after it, so that the last row kept ends in an
    /// ellipsis as when rows were dropped.
    goes_on: bool = false,
    _: u28 = 0,

    pub const unlimited = std.math.maxInt(u32);

    /// Whether the rows depend on the width.
    pub fn isWidthBound(cut: Cut) bool {
        return cut.wrap or cut.ellipsis != .none;
    }
};

/// The glyphs of an ellipsis in one font at one size, as the stack shaped
/// them, with positions from 0. A row that ends in one draws them after its
/// last glyph.
///
/// Holds a few glyphs in place, as `std.Io.net.Interface.Name` holds its
/// bytes, so that a line keeps a copy and its rows need no allocation.
pub const Ellipsis = struct {
    glyphs: [max_len]text.ShapedGlyph,
    len: u8,
    /// The sum of the advances.
    width: f32,

    /// The most glyphs an ellipsis has. One is usual, and three is "...".
    pub const max_len = 3;

    /// Where a row shows an ellipsis in place of the glyphs it leaves out,
    /// in the order the row reads, so that the start of a row that reads
    /// right to left is at its right. Two bits, as `std.lang.SymbolVisibility`
    /// is, so that it packs into `Cut`.
    pub const Place = enum(u2) {
        none,
        /// After the start of the row, as css-overflow-3's `ellipsis` puts
        /// it at a line's end edge.
        end,
        /// Before the end of the row.
        start,
        /// Between the start and the end of the row, with as much of each
        /// as fits.
        middle,
    };

    /// Asserts that `glyphs` is no longer than `max_len`.
    pub fn fromGlyphs(glyphs: []const text.ShapedGlyph) Ellipsis {
        assert(glyphs.len <= max_len);
        var result: Ellipsis = .{ .glyphs = undefined, .len = @intCast(glyphs.len), .width = 0 };
        @memcpy(result.glyphs[0..glyphs.len], glyphs);
        for (glyphs) |glyph| result.width += glyph.advance;
        return result;
    }

    pub fn slice(ellipsis: *const Ellipsis) []const text.ShapedGlyph {
        return ellipsis.glyphs[0..ellipsis.len];
    }
};

/// Keeps the first `cut.max_rows` of `cut_rows` and returns them. With an
/// ellipsis in `cut`, each kept row wider than `limit` leaves out the
/// glyphs that make no room for an ellipsis `ellipsis_width` wide and shows
/// one in their place: at its end, at its start or in its middle, as
/// `cut.ellipsis` says. The last kept row ends in one when rows were
/// dropped, whatever the place, since what was dropped follows it.
///
/// A row leaves out whole clusters: it ends or starts where a glyph whose
/// cluster differs from its neighbour's starts, so a cluster is kept whole
/// or not at all, and the white space beside the ellipsis is left out too.
/// A row with no room for any glyph is the ellipsis alone. `bytes` and
/// `glyphs` are the line's, as `place` left them.
pub fn truncate(
    bytes: []const u8,
    glyphs: []const text.ShapedGlyph,
    cut_rows: []Row,
    limit: f32,
    cut: Cut,
    ellipsis_width: f32,
) []Row {
    const kept = cut_rows[0..@min(cut_rows.len, cut.max_rows)];
    if (cut.ellipsis == .none) return kept;
    const has_dropped = kept.len < cut_rows.len or cut.goes_on;
    for (kept, 0..) |*row, index| {
        const goes_on = has_dropped and index + 1 == kept.len;
        if (!goes_on and row.width <= limit + tolerance) continue;
        const room = limit - ellipsis_width;
        const side: Ellipsis.Place = if (goes_on) .end else cut.ellipsis;
        row.* = switch (side) {
            .none, .end => shorten(bytes, glyphs, row.*, room),
            .start => shortenStart(bytes, glyphs, row.*, room, row.first),
            .middle => shortenMiddle(bytes, glyphs, row.*, room),
        };
        row.width += ellipsis_width;
        row.ellipsis = if (side == .none) .end else side;
    }
    return kept;
}

/// Ends each row of `cut_rows` but the last that a soft hyphen ends, or a
/// break of the kind `hyphen`, in a hyphen `hyphen_width` wide, which
/// takes room at its end, as css-text-3 §5.4 shows one where a line breaks
/// at a soft hyphen or where `hyphens: auto` breaks a word. `bytes`,
/// `glyphs` and `breaks` are the line's.
pub fn markHyphens(bytes: []const u8, glyphs: []const text.ShapedGlyph, breaks: []const Break, cut_rows: []Row, hyphen_width: f32) void {
    for (cut_rows) |*row| {
        if (row.end >= glyphs.len) continue;
        if (!std.mem.endsWith(u8, bytes[0..glyphs[row.end].cluster], soft_hyphen)) {
            const at = std.sort.binarySearch(Break, breaks, row.end, orderGlyph) orelse continue;
            if (breaks[at].kind != .hyphen) continue;
        }
        row.hyphen = true;
        row.width += hyphen_width;
    }
}

/// U+00AD, where a word may break with a hyphen shown.
pub const soft_hyphen = "\u{ad}";

/// The start of `row` that ends within `room` of the row's start, with no
/// white space at its end.
fn shorten(bytes: []const u8, glyphs: []const text.ShapedGlyph, row: Row, room: f32) Row {
    var result: Row = .{ .first = row.first, .end = row.first, .x = row.x, .width = 0 };
    var start = row.first;
    while (start < row.end) {
        const cluster = glyphs[start].cluster;
        var end = start + 1;
        var right = glyphs[start].x + glyphs[start].advance;
        while (end < row.end and glyphs[end].cluster == cluster) : (end += 1) {
            right = @max(right, glyphs[end].x + glyphs[end].advance);
        }
        if (right - row.x > room + tolerance) break;
        if (!(cluster < bytes.len and isBlank(bytes[cluster]))) {
            result.end = end;
            result.width = right - row.x;
        }
        start = end;
    }
    return result;
}

/// The end of `row` that starts within `room` of where the row's content
/// ends, among its glyphs from `from` on, with no white space at its
/// start, as the row with its `first` and `end` and those glyphs in
/// `kept.after`. The mirror of `shorten`, as `std.mem.trimStart` mirrors
/// `std.mem.trimEnd`.
fn shortenStart(bytes: []const u8, glyphs: []const text.ShapedGlyph, row: Row, room: f32, from: u32) Row {
    const right = row.x + row.width;
    // The pen at the row's end, from its start, as `place` summed it.
    var pen = row.x;
    for (glyphs[row.first..row.end]) |glyph| pen += glyph.advance;
    var start = row.end;
    var kept = row.end;
    while (start > from) {
        const cluster = glyphs[start - 1].cluster;
        var first = start - 1;
        var advance = glyphs[first].advance;
        while (first > from and glyphs[first - 1].cluster == cluster) {
            first -= 1;
            advance += glyphs[first].advance;
        }
        // A cluster that reaches back past `from` is not the row's to keep.
        if (first > row.first and glyphs[first - 1].cluster == cluster) break;
        pen -= advance;
        if (right - pen > room + tolerance) break;
        start = first;
        if (!(cluster < bytes.len and isBlank(bytes[cluster]))) kept = first;
    }
    return .{
        .first = row.first,
        .end = row.end,
        .x = row.x,
        .width = if (kept == row.end) 0 else right - penAt(glyphs, row, kept),
        .kept = .{ .after = row.end - kept },
    };
}

/// `row` with as much of its start and of its end as fits `room` with no
/// white space beside the gap between them, as the row with its `first`
/// and `end` and the glyphs it keeps in `kept`. The start takes the
/// clusters that fit half the room, the end those that fit what the start
/// left, and the start then those that fit what the end left.
fn shortenMiddle(bytes: []const u8, glyphs: []const text.ShapedGlyph, row: Row, room: f32) Row {
    const half = shorten(bytes, glyphs, row, room / 2);
    const tail = shortenStart(bytes, glyphs, row, room - half.width, half.end);
    const before: Row = .{ .first = row.first, .end = row.end - tail.kept.after, .x = row.x, .width = 0 };
    const head = shorten(bytes, glyphs, before, room - tail.width);
    return .{
        .first = row.first,
        .end = row.end,
        .x = row.x,
        // The start's width from the pens, as the row shows it.
        .width = penAt(glyphs, row, head.end) - row.x + tail.width,
        .kept = .{ .before = head.end - row.first, .after = tail.kept.after },
    };
}

/// The pen where glyph `index` of `row` starts, from the start of the line:
/// the row's `x` and the advances before it, summed as `place` summed
/// them.
pub fn penAt(glyphs: []const text.ShapedGlyph, row: Row, index: u32) f32 {
    var pen = row.x;
    for (glyphs[row.first..index]) |glyph| pen += glyph.advance;
    return pen;
}

/// How far a row may pass the limit before it is cut. Widths are sums of
/// advances, and a limit comes back from layout through a division and a
/// multiplication by the scale, so the two can differ in the last bits.
pub const tolerance = 1.0 / 64.0;

/// How much narrower than the width layout gave it a box may end up, in
/// device pixels, once its two edges have each moved to the nearest device
/// pixel: less than half a pixel at each edge.
pub const snap = 1.0;

/// Cuts a line into rows no wider than `limit` where it can, and returns the
/// rows it wrote into `out`.
///
/// A row is filled with as much as fits and cut at the last break before the
/// limit. Content with no break in it overflows. A `limit` of infinity cuts
/// only at mandatory breaks.
///
/// Asserts that the last break is mandatory and that `out` holds a row for
/// each break, which is the most a line can have.
pub fn rows(breaks: []const Break, limit: f32, out: []Row) []Row {
    assert(breaks[breaks.len - 1].mandatory);
    assert(out.len >= breaks.len);
    var count: usize = 0;
    var first: u32 = 0;
    var x: f32 = 0;
    var candidate: ?Break = null;
    for (breaks) |b| {
        if (candidate) |cut| {
            if (b.content_end - x > limit + tolerance) {
                out[count] = .{ .first = first, .end = cut.glyph, .x = x, .width = @max(0, cut.content_end - x) };
                count += 1;
                first = cut.glyph;
                x = cut.x;
                candidate = null;
            }
        }
        if (b.mandatory) {
            out[count] = .{ .first = first, .end = b.glyph, .x = x, .width = b.x - x };
            count += 1;
            first = b.glyph;
            x = b.x;
            candidate = null;
        } else {
            candidate = b;
        }
    }
    return out[0..count];
}

/// How the rows of a line choose among its breaks, as a sheet's wrapping
/// asks, which the line keeps beside its breaks since it shaped them by the
/// same wrapping.
pub const Breaking = struct {
    /// Which breaks of the kind `emergency` a row may end at, as
    /// `overflow-wrap` asks: none, all, or all but where the width is 0,
    /// which is how layout asks for the min-content width.
    emergency: line_break.Emergency = .none,
    /// How rows choose among the breaks, as `text-wrap-style` asks.
    style: wrapping.Style = .auto,
    /// Whether the line holds a break of the kind `hyphen`. Such a line
    /// has the style `stable` where its wrapping asks for `auto`, which
    /// cuts the same rows, so that `cutRows` tells it from a plain line by
    /// the test it makes of every line.
    has_patterns: bool = false,

    /// `breaking` for a line that holds a break by the patterns.
    pub fn withPatterns(breaking: Breaking) Breaking {
        var result = breaking;
        result.has_patterns = true;
        if (result.style == .auto) result.style = .stable;
        return result;
    }

    /// `breaking` for a line that holds a break of the kind
    /// `after_solidus`, which `rows` takes as any other. Such a line has
    /// the style `stable` where its wrapping asks for `auto`, as a line
    /// with breaks by the patterns has, so that `cutRows` hands it to the
    /// walk that ranks breaks by the test it makes of every line.
    pub fn withAfterSolidus(breaking: Breaking) Breaking {
        var result = breaking;
        if (result.style == .auto) result.style = .stable;
        return result;
    }
};

/// Cuts a line into rows as `rows` does, as `breaking` asks: at the breaks
/// of the kind `emergency` where a word does not fit a row alone and it
/// takes them, and with the breaks chosen as its `style` asks. A row ends
/// at a break of the kind `hyphen` only where a hyphen `hyphen_width`
/// wide fits after it, unless the row has nowhere else to end. A line that
/// asks none of them cuts as `rows` does.
///
/// Asserts what `rows` asserts.
pub fn cutRows(breaks: []const Break, limit: f32, breaking: Breaking, hyphen_width: f32, out: []Row) []Row {
    if (breaking.emergency == .none and breaking.style == .auto) return rows(breaks, limit, out);
    return styledRows(breaks, limit, breaking, hyphen_width, out);
}

/// `cutRows` for a line that asks for emergency breaks or a style, or
/// holds breaks by the patterns. Out of line, as few texts do.
noinline fn styledRows(breaks: []const Break, limit: f32, breaking: Breaking, hyphen_width: f32, out: []Row) []Row {
    const uses_emergency = breaking.emergency == .anywhere or (breaking.emergency == .break_word and limit > tolerance);
    const cut_rows = greedyRows(breaks, limit, uses_emergency, hyphen_width, out);
    return switch (breaking.style) {
        .auto, .stable => cut_rows,
        .balance => balancedRows(breaks, limit, uses_emergency, hyphen_width, out, cut_rows.len),
        .pretty => prettyRows(breaks, limit, out[0..cut_rows.len]),
    };
}

/// Cuts a line into rows as `rows` does, ending a row at a break after a
/// solidus only when no break of higher rank since the row started keeps
/// it within `limit`, at an emergency break, where `uses_emergency`, only
/// when no other break does, and at a break by the patterns only where a
/// hyphen `hyphen_width` wide fits after it too or the row has nowhere
/// else to end, as a paragraph's `cutWrapped` in `layout/inline.zig` cuts
/// its lines.
fn greedyRows(breaks: []const Break, limit: f32, uses_emergency: bool, hyphen_width: f32, out: []Row) []Row {
    assert(breaks[breaks.len - 1].mandatory);
    assert(out.len >= breaks.len);
    var count: usize = 0;
    var first: u32 = 0;
    var x: f32 = 0;
    var candidate: ?usize = null;
    var after_solidus: ?usize = null;
    var emergency: ?usize = null;
    var i: usize = 0;
    while (i < breaks.len) : (i += 1) {
        const b = breaks[i];
        if (b.kind == .emergency and !uses_emergency) continue;
        const mark: f32 = if (b.kind == .hyphen) hyphen_width else 0;
        if (b.content_end + mark - x > limit + tolerance) {
            if (candidate orelse after_solidus orelse emergency) |at| {
                // The content after a break by the patterns may fit where
                // its hyphen does not.
                if (mark != 0 and b.content_end - x <= limit + tolerance) continue;
                const cut = breaks[at];
                out[count] = .{ .first = first, .end = cut.glyph, .x = x, .width = @max(0, cut.content_end - x) };
                count += 1;
                first = cut.glyph;
                x = cut.x;
                candidate = null;
                after_solidus = null;
                emergency = null;
                // The word that moved to the new row may need its own
                // breaks of lower rank, so the walk goes on from the cut.
                i = at;
                continue;
            }
        }
        if (b.mandatory) {
            out[count] = .{ .first = first, .end = b.glyph, .x = x, .width = b.x - x };
            count += 1;
            first = b.glyph;
            x = b.x;
            candidate = null;
            after_solidus = null;
            emergency = null;
        } else if (b.kind == .emergency) {
            emergency = i;
        } else if (b.kind == .after_solidus) {
            after_solidus = i;
        } else {
            candidate = i;
        }
    }
    return out[0..count];
}

/// The most rows `text-wrap-style: balance` evens out, as css-text-4 §6.2
/// lets a user agent limit it. A longer text cuts greedily.
pub const max_balanced_rows = 10;

/// Rows of the narrowest width that cuts the line into no more than
/// `count` rows, which `greedyRows` gave for `limit`, found by halving the
/// range between no width and `limit`. One row, or more than
/// `max_balanced_rows`, stay as they were.
fn balancedRows(breaks: []const Break, limit: f32, uses_emergency: bool, hyphen_width: f32, out: []Row, count: usize) []Row {
    if (count < 2 or count > max_balanced_rows or std.math.isInf(limit)) return out[0..count];
    var low: f32 = 0;
    var high: f32 = limit;
    for (0..16) |_| {
        const middle = (low + high) / 2;
        if (greedyRows(breaks, middle, uses_emergency, hyphen_width, out).len <= count) high = middle else low = middle;
    }
    return greedyRows(breaks, high, uses_emergency, hyphen_width, out);
}

/// `cut_rows` with a last row that a soft break started and that holds a
/// single word given the last word of the row before it too, where the two
/// still fit `limit`, as `text-wrap-style: pretty` asks.
fn prettyRows(breaks: []const Break, limit: f32, cut_rows: []Row) []Row {
    if (cut_rows.len < 2) return cut_rows;
    const last = &cut_rows[cut_rows.len - 1];
    const before = &cut_rows[cut_rows.len - 2];
    // The row before ended at a soft break where the last row starts.
    const start = std.sort.binarySearch(Break, breaks, last.first, orderGlyph) orelse return cut_rows;
    if (breaks[start].mandatory) return cut_rows;
    for (breaks[start + 1 ..]) |b| {
        if (b.glyph >= last.end) break;
        if (!b.mandatory and b.kind == .soft) return cut_rows;
    }
    var at = start;
    const end_break = std.sort.binarySearch(Break, breaks, last.end, orderGlyph) orelse return cut_rows;
    while (at > 0) {
        at -= 1;
        const b = breaks[at];
        if (b.glyph <= before.first or b.mandatory) return cut_rows;
        if (b.kind != .soft) continue;
        const end = breaks[end_break];
        if (end.content_end - b.x > limit + tolerance) return cut_rows;
        before.* = .{ .first = before.first, .end = b.glyph, .x = before.x, .width = @max(0, b.content_end - before.x) };
        last.* = .{ .first = b.glyph, .end = last.end, .x = b.x, .width = @max(0, end.content_end - b.x) };
        return cut_rows;
    }
    return cut_rows;
}

fn orderGlyph(glyph: u32, b: Break) std.math.Order {
    return std.math.order(glyph, b.glyph);
}

/// The stretch of a text between two hard line breaks.
pub const Segment = struct {
    /// The byte offset in the text where the segment starts.
    start: u32,
    /// The byte offset where its content ends, before the line terminator.
    end: u32,
    /// The break opportunities inside the segment.
    opportunities: []const line_break.Break,
};

/// Splits a text at its mandatory break opportunities. A text always has
/// one segment, and a text that ends in a line terminator ends in an empty
/// one.
pub const SegmentIterator = struct {
    bytes: []const u8,
    /// What `line_break.opportunities` gave for `bytes`.
    opportunities: []const line_break.Break,
    index: usize = 0,
    /// Where the next segment starts, or null after the last one.
    start: ?u32 = 0,

    pub fn next(it: *SegmentIterator) ?Segment {
        const start = it.start orelse return null;
        const first = it.index;
        while (it.index < it.opportunities.len) : (it.index += 1) {
            const opportunity = it.opportunities[it.index];
            if (!opportunity.mandatory) continue;
            const terminator = terminatorLength(it.bytes[start..opportunity.offset]);
            // A shaped line must hold no terminator, so a mandatory break
            // counts only where one is there to strip.
            if (terminator == 0) continue;
            defer it.index += 1;
            it.start = opportunity.offset;
            return .{
                .start = start,
                .end = opportunity.offset - terminator,
                .opportunities = it.opportunities[first..it.index],
            };
        }
        it.start = null;
        return .{ .start = start, .end = @intCast(it.bytes.len), .opportunities = it.opportunities[first..] };
    }
};

/// The length of the line terminator that `bytes` ends in, or 0.
fn terminatorLength(bytes: []const u8) u32 {
    const terminators = [_][]const u8{ "\r\n", "\n", "\r", "\x0b", "\x0c", "\u{85}", "\u{2028}", "\u{2029}" };
    for (terminators) |terminator| {
        if (std.mem.endsWith(u8, bytes, terminator)) return @intCast(terminator.len);
    }
    return 0;
}

/// Puts the glyphs of one segment on the line, and appends the breaks inside
/// it and the mandatory break that ends it.
///
/// `glyphs` are the segment's glyphs as the stack shaped them: clusters and
/// positions start at 0. `first_glyph` is how many glyphs the line has before
/// them, and `pen` is where the line's pen stands. Returns the pen after the
/// segment.
///
/// A row can be cut only where a glyph starts at the opportunity's offset,
/// and only when the glyphs are in the order of the text. A segment whose
/// glyphs are not, as in right-to-left text, gets no breaks inside it.
pub fn place(
    gpa: Allocator,
    bytes: []const u8,
    segment: Segment,
    glyphs: []text.ShapedGlyph,
    first_glyph: u32,
    pen: f32,
    breaks: *std.ArrayList(Break),
) Allocator.Error!f32 {
    try breaks.ensureUnusedCapacity(gpa, segment.opportunities.len + 1);
    const breaks_before = breaks.items.len;
    var x = pen;
    var content_end = pen;
    var next: usize = 0;
    var last_cluster = segment.start;
    var is_in_text_order = true;
    for (glyphs, first_glyph..) |*glyph, index| {
        glyph.cluster += segment.start;
        glyph.x += pen;
        if (glyph.cluster < last_cluster) is_in_text_order = false;
        last_cluster = glyph.cluster;

        while (next < segment.opportunities.len and segment.opportunities[next].offset <= glyph.cluster) : (next += 1) {
            if (segment.opportunities[next].offset != glyph.cluster) continue;
            breaks.appendAssumeCapacity(.{ .glyph = @intCast(index), .x = x, .content_end = content_end, .mandatory = false });
        }
        x += glyph.advance;
        const is_blank = glyph.cluster < bytes.len and isBlank(bytes[glyph.cluster]);
        if (!is_blank) content_end = x;
    }
    if (!is_in_text_order) breaks.shrinkRetainingCapacity(breaks_before);
    breaks.appendAssumeCapacity(.{
        .glyph = first_glyph + @as(u32, @intCast(glyphs.len)),
        .x = x,
        .content_end = content_end,
        .mandatory = true,
    });
    return x;
}

/// Marks each break in `breaks`, made from `opportunities` in the order of
/// the text, whose place is one that `line_break.Break.is_emergency`
/// marks. Apart from `place` and a paragraph's own placing, which every
/// line runs, since only a line whose wrapping asks for `overflow-wrap`
/// has such places. `glyphs` are those a break's `glyph` indexes, each
/// with its cluster in the text of `opportunities`.
pub fn markEmergency(opportunities: []const line_break.Break, glyphs: []const text.ShapedGlyph, breaks: []Break) void {
    var next: usize = 0;
    for (breaks) |*b| {
        if (b.mandatory or b.glyph >= glyphs.len) continue;
        const cluster = glyphs[b.glyph].cluster;
        while (next < opportunities.len and opportunities[next].offset < cluster) next += 1;
        if (next < opportunities.len and opportunities[next].offset == cluster and opportunities[next].is_emergency) b.kind = .emergency;
    }
}

/// Marks each break in `breaks` whose place is one that
/// `line_break.Break.is_hyphen` marks, as `markEmergency` marks the
/// emergency ones, and returns whether it marked any. Only a line whose
/// text `line_break.hyphenate` gave such places runs it.
pub fn markHyphenated(opportunities: []const line_break.Break, glyphs: []const text.ShapedGlyph, breaks: []Break) bool {
    var has_any = false;
    var next: usize = 0;
    for (breaks) |*b| {
        if (b.mandatory or b.glyph >= glyphs.len) continue;
        const cluster = glyphs[b.glyph].cluster;
        while (next < opportunities.len and opportunities[next].offset < cluster) next += 1;
        if (next < opportunities.len and opportunities[next].offset == cluster and opportunities[next].is_hyphen) {
            b.kind = .hyphen;
            has_any = true;
        }
    }
    return has_any;
}

/// Marks each break in `breaks` whose place is one that
/// `line_break.Break.is_after_solidus` marks, as `markHyphenated` marks
/// the breaks by the patterns, and returns whether it marked any. Only a
/// line whose text `line_break.opportunities` says holds such a place runs
/// it.
pub fn markAfterSolidus(opportunities: []const line_break.Break, glyphs: []const text.ShapedGlyph, breaks: []Break) bool {
    var has_any = false;
    var next: usize = 0;
    for (breaks) |*b| {
        if (b.mandatory or b.glyph >= glyphs.len) continue;
        const cluster = glyphs[b.glyph].cluster;
        while (next < opportunities.len and opportunities[next].offset < cluster) next += 1;
        if (next < opportunities.len and opportunities[next].offset == cluster and opportunities[next].is_after_solidus) {
            b.kind = .after_solidus;
            has_any = true;
        }
    }
    return has_any;
}

/// Marks each break in `breaks` that follows a soft hyphen as
/// `markHyphenated` marks the breaks by the patterns, so that a row ends
/// there only where its hyphen fits after it, and returns whether it
/// marked any. `bytes` and `glyphs` are the line's. Only a line whose text
/// holds a soft hyphen and shows a hyphen runs it.
pub fn markSoftHyphens(bytes: []const u8, glyphs: []const text.ShapedGlyph, breaks: []Break) bool {
    var has_any = false;
    for (breaks) |*b| {
        if (b.mandatory or b.kind == .emergency or b.glyph >= glyphs.len) continue;
        if (!std.mem.endsWith(u8, bytes[0..glyphs[b.glyph].cluster], soft_hyphen)) continue;
        b.kind = .hyphen;
        has_any = true;
    }
    return has_any;
}

/// White space that hangs past the end of a row that wrapping cut.
fn isBlank(byte: u8) bool {
    return byte == ' ' or byte == '\t';
}

/// Breaks for glyphs that all advance by `advance`, as a hand would write
/// them: each soft break is the glyph the next row starts with and how many
/// blanks stand before it.
fn testBreaks(comptime advance: f32, comptime soft: []const [2]u32, comptime glyph_count: u32) [soft.len + 1]Break {
    var breaks: [soft.len + 1]Break = undefined;
    for (soft, breaks[0..soft.len]) |entry, *b| {
        const glyph, const blanks = entry;
        b.* = .{ .glyph = glyph, .x = advance * glyph, .content_end = advance * (glyph - blanks), .mandatory = false };
    }
    breaks[soft.len] = .{ .glyph = glyph_count, .x = advance * glyph_count, .content_end = advance * glyph_count, .mandatory = true };
    return breaks;
}

test rows {
    // "aaa bbb ccc" with glyphs 8 wide: a row may start at "bbb" and at "ccc".
    const breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 8, 1 } }, 11);
    var buffer: [3]Row = undefined;

    // Seven glyphs fit "aaa bbb", and the space after it hangs.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 8, .x = 0, .width = 56 },
        .{ .first = 8, .end = 11, .x = 64, .width = 24 },
    }, rows(&breaks, 7 * 8, &buffer));

    // One glyph less, and "bbb" no longer fits beside "aaa".
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 24 },
        .{ .first = 4, .end = 8, .x = 32, .width = 24 },
        .{ .first = 8, .end = 11, .x = 64, .width = 24 },
    }, rows(&breaks, 6 * 8, &buffer));

    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 11, .x = 0, .width = 88 },
    }, rows(&breaks, std.math.inf(f32), &buffer));
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 11, .x = 0, .width = 88 },
    }, rows(&breaks, 11 * 8, &buffer));
}

test cutRows {
    // "aaa bbbbbb" with glyphs 8 wide: a row may start at "bbbbbb", and
    // between its letters where it fits no row alone.
    var breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 5, 0 }, .{ 6, 0 }, .{ 7, 0 }, .{ 8, 0 }, .{ 9, 0 } }, 10);
    for (breaks[1..6]) |*b| b.kind = .emergency;
    var buffer: [10]Row = undefined;
    // The word fits a row of six alone, so it takes no break inside it.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 24 },
        .{ .first = 4, .end = 10, .x = 32, .width = 48 },
    }, cutRows(&breaks, 48, .{ .emergency = .anywhere }, 0, &buffer));
    // In a row of four it breaks where it must.
    try std.testing.expectEqual(3, cutRows(&breaks, 32, .{ .emergency = .anywhere }, 0, &buffer).len);
    // At no width, `anywhere` puts each letter on a row of its own, and
    // `break-word` keeps the word whole, as their min-content widths ask.
    try std.testing.expectEqual(7, cutRows(&breaks, 0, .{ .emergency = .anywhere }, 0, &buffer).len);
    try std.testing.expectEqual(2, cutRows(&breaks, 0, .{ .emergency = .break_word }, 0, &buffer).len);
}

test "a row ends at a break by the patterns where its hyphen fits" {
    // "aaa bbbbbb" with glyphs 8 wide: a row may start at "bbbbbb", and the
    // patterns break the word as "bb-bb-bb".
    var breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 6, 0 }, .{ 8, 0 } }, 10);
    breaks[1].kind = .hyphen;
    breaks[2].kind = .hyphen;
    const breaking = (Breaking{}).withPatterns();
    var buffer: [4]Row = undefined;
    // Eight glyphs hold "aaa bbbb", but not the hyphen after it, so the
    // row ends at "bb" with its hyphen.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 6, .x = 0, .width = 48 },
        .{ .first = 6, .end = 10, .x = 48, .width = 32 },
    }, cutRows(&breaks, 64, breaking, 8, &buffer));
    // With room for the hyphen it ends at "bbbb".
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 8, .x = 0, .width = 64 },
        .{ .first = 8, .end = 10, .x = 64, .width = 16 },
    }, cutRows(&breaks, 72, breaking, 8, &buffer));
    // Where no hyphen fits after the word's first part either, the row
    // ends before the word.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 24 },
        .{ .first = 4, .end = 10, .x = 32, .width = 48 },
    }, cutRows(&breaks, 52, breaking, 8, &buffer));
    // At no width each part stands on a row of its own, which is how
    // layout asks for the min-content width.
    const narrowest = cutRows(&breaks, 0, breaking, 8, &buffer);
    try std.testing.expectEqual(4, narrowest.len);
    // The rows that end inside the word show a hyphen, which their width
    // counts, and the one that ends at the space shows none.
    const glyphs: [10]text.ShapedGlyph = @splat(.{ .glyph = 1, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 8, .cluster = 0 });
    var with_clusters = glyphs;
    for (&with_clusters, 0..) |*glyph, index| glyph.cluster = @intCast(index);
    markHyphens("aaa bbbbbb", &with_clusters, &breaks, narrowest, 8);
    try std.testing.expectEqualSlices(bool, &.{ false, true, true, false }, &.{ narrowest[0].hyphen, narrowest[1].hyphen, narrowest[2].hyphen, narrowest[3].hyphen });
    try std.testing.expectEqual(24, narrowest[1].width);
    // A plain line cuts as ever, whatever the hyphen's width.
    var plain = breaks;
    for (&plain) |*b| b.kind = .soft;
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 8, .x = 0, .width = 64 },
        .{ .first = 8, .end = 10, .x = 64, .width = 16 },
    }, cutRows(&plain, 64, .{}, 8, &buffer));
}

test markHyphenated {
    const opportunities = [_]line_break.Break{
        .{ .offset = 4, .mandatory = false },
        .{ .offset = 6, .mandatory = false, .is_hyphen = true },
    };
    var glyphs: [10]text.ShapedGlyph = @splat(.{ .glyph = 1, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 8, .cluster = 0 });
    for (&glyphs, 0..) |*glyph, index| glyph.cluster = @intCast(index);
    var breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 6, 0 } }, 10);
    try std.testing.expect(markHyphenated(&opportunities, &glyphs, &breaks));
    try std.testing.expectEqualSlices(Break.Kind, &.{ .soft, .hyphen, .soft }, &.{ breaks[0].kind, breaks[1].kind, breaks[2].kind });
    try std.testing.expect(!markHyphenated(opportunities[0..1], &glyphs, breaks[0..1]));
}

test markAfterSolidus {
    const opportunities = [_]line_break.Break{
        .{ .offset = 4, .mandatory = false },
        .{ .offset = 6, .mandatory = false, .is_after_solidus = true },
    };
    var glyphs: [8]text.ShapedGlyph = @splat(.{ .glyph = 1, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 8, .cluster = 0 });
    for (&glyphs, 0..) |*glyph, index| glyph.cluster = @intCast(index);
    var breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 6, 0 } }, 8);
    try std.testing.expect(markAfterSolidus(&opportunities, &glyphs, &breaks));
    try std.testing.expectEqualSlices(Break.Kind, &.{ .soft, .after_solidus, .soft }, &.{ breaks[0].kind, breaks[1].kind, breaks[2].kind });
    try std.testing.expect(!markAfterSolidus(opportunities[0..1], &glyphs, breaks[0..1]));
}

test markSoftHyphens {
    // "aa", a soft hyphen, "bb cc": a glyph for each character, of which
    // the soft hyphen takes two bytes. A row may start at "bb" and at "cc".
    const bytes = "aa\u{ad}bb cc";
    var glyphs: [8]text.ShapedGlyph = @splat(.{ .glyph = 1, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 8, .cluster = 0 });
    for (&glyphs, [_]u32{ 0, 1, 2, 4, 5, 6, 7, 8 }) |*glyph, cluster| glyph.cluster = cluster;
    var breaks = comptime testBreaks(8, &.{ .{ 3, 0 }, .{ 6, 1 } }, 8);
    try std.testing.expect(markSoftHyphens(bytes, &glyphs, &breaks));
    try std.testing.expectEqualSlices(Break.Kind, &.{ .hyphen, .soft, .soft }, &.{ breaks[0].kind, breaks[1].kind, breaks[2].kind });
    // A break that `overflow-wrap` makes after a soft hyphen stays one.
    breaks[0] = .{ .glyph = 3, .x = 24, .content_end = 24, .mandatory = false, .kind = .emergency };
    try std.testing.expect(!markSoftHyphens(bytes, &glyphs, &breaks));
}

test "balance evens the rows out, and pretty gives a last word company" {
    // "aaa bbb ccc ddd" with glyphs 8 wide, in twelve glyphs.
    const breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 8, 1 }, .{ 12, 1 } }, 15);
    var buffer: [4]Row = undefined;
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 12, .x = 0, .width = 88 },
        .{ .first = 12, .end = 15, .x = 96, .width = 24 },
    }, cutRows(&breaks, 96, .{}, 0, &buffer));
    const even = [_]Row{
        .{ .first = 0, .end = 8, .x = 0, .width = 56 },
        .{ .first = 8, .end = 15, .x = 64, .width = 56 },
    };
    try std.testing.expectEqualSlices(Row, &even, cutRows(&breaks, 96, .{ .style = .balance }, 0, &buffer));
    try std.testing.expectEqualSlices(Row, &even, cutRows(&breaks, 96, .{ .style = .pretty }, 0, &buffer));
}

test "a word wider than the limit overflows on a row of its own" {
    // "a bbbbbb c" with glyphs 10 wide.
    const breaks = comptime testBreaks(10, &.{ .{ 2, 1 }, .{ 9, 1 } }, 10);
    var buffer: [3]Row = undefined;
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 2, .x = 0, .width = 10 },
        .{ .first = 2, .end = 9, .x = 20, .width = 60 },
        .{ .first = 9, .end = 10, .x = 90, .width = 10 },
    }, rows(&breaks, 30, &buffer));
    // No limit is narrow enough to cut inside a word.
    try std.testing.expectEqual(3, rows(&breaks, 0, &buffer).len);
    try std.testing.expectEqual(3, rows(&breaks, -5, &buffer).len);
}

test "a limit that lost its last bits to the scale still fits" {
    const breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 8, 1 } }, 11);
    var buffer: [3]Row = undefined;
    const scale: f32 = 1.5;
    const limit = (56.0 / scale) * scale - 0.001;
    try std.testing.expect(limit < 56);
    try std.testing.expectEqual(2, rows(&breaks, limit, &buffer).len);
}

test "a mandatory break ends a row, and blanks before it stay in its width" {
    // "aa \nb": the terminator has no glyph, so "b" is glyph 3.
    const breaks = [_]Break{
        .{ .glyph = 3, .x = 30, .content_end = 20, .mandatory = true },
        .{ .glyph = 4, .x = 40, .content_end = 40, .mandatory = true },
    };
    var buffer: [2]Row = undefined;
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 3, .x = 0, .width = 30 },
        .{ .first = 3, .end = 4, .x = 30, .width = 10 },
    }, rows(&breaks, std.math.inf(f32), &buffer));
    // The blank hangs when the limit is the content.
    try std.testing.expectEqual(2, rows(&breaks, 20, &buffer).len);
}

test "a row ends after a solidus only where no other break keeps it within the limit" {
    // "aaa b/cc/dd" with glyphs 8 wide: a row may start at "b/cc/dd", and
    // after each solidus in it, which css-text-3 §5.1 ranks lower.
    var breaks = comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 6, 0 }, .{ 9, 0 } }, 11);
    breaks[1].kind = .after_solidus;
    breaks[2].kind = .after_solidus;
    var buffer: [4]Row = undefined;
    // Eight glyphs hold "aaa b/" but the space ranks higher, and
    // "b/cc/dd" fits a row of its own.
    const moved = [_]Row{
        .{ .first = 0, .end = 4, .x = 0, .width = 24 },
        .{ .first = 4, .end = 11, .x = 32, .width = 56 },
    };
    const ranked = (Breaking{}).withAfterSolidus();
    try std.testing.expectEqualSlices(Row, &moved, cutRows(&breaks, 64, ranked, 0, &buffer));
    try std.testing.expectEqualSlices(Row, &moved, cutRows(&breaks, 64, .{ .emergency = .anywhere }, 0, &buffer));
    // Where the word fits no row alone, it breaks after a solidus.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 24 },
        .{ .first = 4, .end = 9, .x = 32, .width = 40 },
        .{ .first = 9, .end = 11, .x = 72, .width = 16 },
    }, cutRows(&breaks, 40, ranked, 0, &buffer));
    // `rows`, which cuts a line that holds no such break, ends the row at
    // the last break that fits.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 6, .x = 0, .width = 48 },
        .{ .first = 6, .end = 11, .x = 48, .width = 40 },
    }, rows(&breaks, 64, &buffer));
}

/// Shapes as the testing stack does, one glyph of `advance` for each byte.
fn testShape(gpa: Allocator, segment_bytes: []const u8, advance: f32, out: *std.ArrayList(text.ShapedGlyph)) !void {
    for (segment_bytes, 0..) |byte, offset| {
        try out.append(gpa, .{
            .glyph = byte,
            .font = @fromBackingInt(0),
            .x = advance * @as(f32, @floatFromInt(offset)),
            .y = 0,
            .advance = advance,
            .cluster = @intCast(offset),
        });
    }
}

fn testPlace(gpa: Allocator, bytes: []const u8, glyphs: *std.ArrayList(text.ShapedGlyph), breaks: *std.ArrayList(Break)) !void {
    var opportunities: std.ArrayList(line_break.Break) = .empty;
    defer opportunities.deinit(gpa);
    _ = try line_break.opportunities(gpa, bytes, &opportunities);
    var segments: SegmentIterator = .{ .bytes = bytes, .opportunities = opportunities.items };
    var pen: f32 = 0;
    while (segments.next()) |segment| {
        const first = glyphs.items.len;
        try testShape(gpa, bytes[segment.start..segment.end], 8, glyphs);
        pen = try place(gpa, bytes, segment, glyphs.items[first..], @intCast(first), pen, breaks);
    }
}

test place {
    const gpa = std.testing.allocator;
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);

    try testPlace(gpa, "aaa bbb ccc", &glyphs, &breaks);
    try std.testing.expectEqual(11, glyphs.items.len);
    try std.testing.expectEqualSlices(Break, &comptime testBreaks(8, &.{ .{ 4, 1 }, .{ 8, 1 } }, 11), breaks.items);
}

test "segments are shaped apart and placed on one line" {
    const gpa = std.testing.allocator;
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);

    try testPlace(gpa, "ab \r\nc d\n", &glyphs, &breaks);

    // "ab ", then "c d", then the empty line that the last terminator opens.
    const clusters = [_]u32{ 0, 1, 2, 5, 6, 7 };
    const xs = [_]f32{ 0, 8, 16, 24, 32, 40 };
    try std.testing.expectEqual(clusters.len, glyphs.items.len);
    for (glyphs.items, clusters, xs) |glyph, cluster, x| {
        try std.testing.expectEqual(cluster, glyph.cluster);
        try std.testing.expectEqual(x, glyph.x);
    }
    try std.testing.expectEqualSlices(Break, &.{
        .{ .glyph = 3, .x = 24, .content_end = 16, .mandatory = true },
        .{ .glyph = 5, .x = 40, .content_end = 32, .mandatory = false },
        .{ .glyph = 6, .x = 48, .content_end = 48, .mandatory = true },
        .{ .glyph = 6, .x = 48, .content_end = 48, .mandatory = true },
    }, breaks.items);
}

test "glyphs out of text order get no breaks inside their segment" {
    const gpa = std.testing.allocator;
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);

    const bytes = "aaa bbb";
    try testShape(gpa, bytes, 8, &glyphs);
    std.mem.reverse(text.ShapedGlyph, glyphs.items);
    const opportunities = [_]line_break.Break{.{ .offset = 4, .mandatory = false }};
    const segment: Segment = .{ .start = 0, .end = bytes.len, .opportunities = &opportunities };
    const pen = try place(gpa, bytes, segment, glyphs.items, 0, 0, &breaks);

    try std.testing.expectEqual(56, pen);
    try std.testing.expectEqualSlices(Break, &.{
        .{ .glyph = 7, .x = 56, .content_end = 56, .mandatory = true },
    }, breaks.items);
}

test SegmentIterator {
    const gpa = std.testing.allocator;
    var opportunities: std.ArrayList(line_break.Break) = .empty;
    defer opportunities.deinit(gpa);

    var empty: SegmentIterator = .{ .bytes = "", .opportunities = &.{} };
    try std.testing.expectEqual(Segment{ .start = 0, .end = 0, .opportunities = &.{} }, empty.next().?);
    try std.testing.expectEqual(null, empty.next());

    const bytes = "one two\u{2028}three\n\nfour";
    _ = try line_break.opportunities(gpa, bytes, &opportunities);
    var segments: SegmentIterator = .{ .bytes = bytes, .opportunities = opportunities.items };
    const expected = [_][]const u8{ "one two", "three", "", "four" };
    const soft_breaks = [_]usize{ 1, 0, 0, 0 };
    for (expected, soft_breaks) |content, soft| {
        const segment = segments.next().?;
        try std.testing.expectEqualStrings(content, bytes[segment.start..segment.end]);
        try std.testing.expectEqual(soft, segment.opportunities.len);
    }
    try std.testing.expectEqual(null, segments.next());
}

/// The glyphs of `bytes` placed as `testPlace` places them, cut into rows
/// for `limit` and then by `cut`, with an ellipsis one glyph wide.
fn testTruncate(gpa: Allocator, bytes: []const u8, limit: f32, cut: Cut, out: []Row) ![]Row {
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var breaks: std.ArrayList(Break) = .empty;
    defer breaks.deinit(gpa);
    try testPlace(gpa, bytes, &glyphs, &breaks);
    const all_rows = rows(breaks.items, if (cut.wrap) limit else std.math.inf(f32), out);
    return truncate(bytes, glyphs.items, all_rows, limit, cut, 8);
}

test truncate {
    const gpa = std.testing.allocator;
    var buffer: [4]Row = undefined;
    const ellipsis: Cut = .{ .wrap = false, .ellipsis = .end };

    // Nine glyphs leave room for the ellipsis in ten.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 9, .x = 0, .width = 80, .ellipsis = .end },
    }, try testTruncate(gpa, "aaaa bbbb cccc", 80, ellipsis, &buffer));

    // The blank before the ellipsis is left out, whether it fits or not.
    for ([_]f32{ 40, 44, 48 }) |limit| {
        try std.testing.expectEqualSlices(Row, &.{
            .{ .first = 0, .end = 4, .x = 0, .width = 40, .ellipsis = .end },
        }, try testTruncate(gpa, "aaaa bbbb cccc", limit, ellipsis, &buffer));
    }

    // With no room for a glyph the ellipsis stands alone.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 0, .x = 0, .width = 8, .ellipsis = .end },
    }, try testTruncate(gpa, "aaaa", 4, ellipsis, &buffer));

    // A row that fits is left alone, and so is every row without the
    // ellipsis.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 32 },
    }, try testTruncate(gpa, "aaaa", 32, ellipsis, &buffer));
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 14, .x = 0, .width = 112 },
    }, try testTruncate(gpa, "aaaa bbbb cccc", 80, .{ .wrap = false }, &buffer));
}

test "the last row kept ends in an ellipsis when rows were dropped" {
    const gpa = std.testing.allocator;
    var buffer: [4]Row = undefined;

    // "aaa bbb" and "ccc" at seven glyphs. "aaa bbb" fits, but the text goes
    // on, so its last "b" makes room for the ellipsis.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 6, .x = 0, .width = 56, .ellipsis = .end },
    }, try testTruncate(gpa, "aaa bbb ccc", 56, .{ .max_rows = 1, .ellipsis = .end }, &buffer));
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 8, .x = 0, .width = 56 },
    }, try testTruncate(gpa, "aaa bbb ccc", 56, .{ .max_rows = 1 }, &buffer));

    // With no width the whole row stays, and the ellipsis follows it.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 2, .x = 0, .width = 24, .ellipsis = .end },
    }, try testTruncate(gpa, "ab\ncd\nef", std.math.inf(f32), .{ .max_rows = 1, .ellipsis = .end }, &buffer));

    // Rows that a clamp goes on past end in one too.
    try std.testing.expectEqual(.end, (try testTruncate(gpa, "ab\ncd", 100, .{ .ellipsis = .end, .goes_on = true }, &buffer))[1].ellipsis);
    // Rows that all fit under the most get no ellipsis.
    const all = try testTruncate(gpa, "ab\ncd\nef", 100, .{ .max_rows = 3, .ellipsis = .end }, &buffer);
    try std.testing.expectEqual(3, all.len);
    for (all) |row| try std.testing.expectEqual(.none, row.ellipsis);
}

test "a row keeps its end, or its start and its end, around the ellipsis" {
    const gpa = std.testing.allocator;
    var buffer: [4]Row = undefined;
    const start: Cut = .{ .wrap = false, .ellipsis = .start };
    const middle: Cut = .{ .wrap = false, .ellipsis = .middle };

    // Nine glyphs from the end leave room for the ellipsis in ten, and the
    // row keeps its first and its last glyph.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 14, .x = 0, .width = 80, .ellipsis = .start, .kept = .{ .after = 9 } },
    }, try testTruncate(gpa, "aaaa bbbb cccc", 80, start, &buffer));
    // The blank after the ellipsis is left out, whether it fits or not.
    for ([_]f32{ 40, 44, 48 }) |limit| {
        try std.testing.expectEqualSlices(Row, &.{
            .{ .first = 0, .end = 14, .x = 0, .width = 40, .ellipsis = .start, .kept = .{ .after = 4 } },
        }, try testTruncate(gpa, "aaaa bbbb cccc", limit, start, &buffer));
    }
    // With no room for a glyph the ellipsis stands alone.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 8, .ellipsis = .start },
    }, try testTruncate(gpa, "aaaa", 4, start, &buffer));

    // The middle gives each side half the room: three and three of ten.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 10, .x = 0, .width = 56, .ellipsis = .middle, .kept = .{ .before = 3, .after = 3 } },
    }, try testTruncate(gpa, "abcdefghij", 56, middle, &buffer));
    // A half that holds no whole glyph leaves its rest to the end.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 10, .x = 0, .width = 48, .ellipsis = .middle, .kept = .{ .before = 2, .after = 3 } },
    }, try testTruncate(gpa, "abcdefghij", 52, middle, &buffer));
    // The blanks beside the ellipsis are left out on both sides.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 14, .x = 0, .width = 72, .ellipsis = .middle, .kept = .{ .before = 4, .after = 4 } },
    }, try testTruncate(gpa, "aaaa bbbb cccc", 80, middle, &buffer));

    // A row that fits is left alone on every side.
    for ([_]Cut{ start, middle }) |cut| {
        try std.testing.expectEqualSlices(Row, &.{
            .{ .first = 0, .end = 4, .x = 0, .width = 32 },
        }, try testTruncate(gpa, "aaaa", 32, cut, &buffer));
    }

    // Rows past the most kept are dropped from the end, and the last kept
    // ends in an ellipsis at its end, since what was dropped follows it.
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 40, .ellipsis = .end },
    }, try testTruncate(gpa, "aaaa bbbb", 40, .{ .max_rows = 1, .ellipsis = .middle }, &buffer));
}

test "a cluster is kept whole or not at all" {
    // "ae" with a mark that shapes onto the "e", then "b". The mark is in
    // the "e"'s cluster and reaches past it. The "e" alone would fit before
    // the ellipsis, and the "e" with its mark does not.
    const glyphs = [_]text.ShapedGlyph{
        .{ .glyph = 'a', .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = 8, .cluster = 0 },
        .{ .glyph = 'e', .font = @fromBackingInt(0), .x = 8, .y = 0, .advance = 8, .cluster = 1 },
        .{ .glyph = 0x301, .font = @fromBackingInt(0), .x = 16, .y = 0, .advance = 8, .cluster = 1 },
        .{ .glyph = 'b', .font = @fromBackingInt(0), .x = 24, .y = 0, .advance = 8, .cluster = 4 },
    };
    var row = [_]Row{.{ .first = 0, .end = 4, .x = 0, .width = 32 }};
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 1, .x = 0, .width = 16, .ellipsis = .end },
    }, truncate("ae\u{301}b", &glyphs, &row, 28, .{ .wrap = false, .ellipsis = .end }, 8));

    // So at the start and in the middle: "b" alone after the ellipsis,
    // and "a" and "b" around it.
    row[0] = .{ .first = 0, .end = 4, .x = 0, .width = 32 };
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 16, .ellipsis = .start, .kept = .{ .after = 1 } },
    }, truncate("ae\u{301}b", &glyphs, &row, 28, .{ .wrap = false, .ellipsis = .start }, 8));
    row[0] = .{ .first = 0, .end = 4, .x = 0, .width = 32 };
    try std.testing.expectEqualSlices(Row, &.{
        .{ .first = 0, .end = 4, .x = 0, .width = 24, .ellipsis = .middle, .kept = .{ .before = 1, .after = 1 } },
    }, truncate("ae\u{301}b", &glyphs, &row, 28, .{ .wrap = false, .ellipsis = .middle }, 8));
}
