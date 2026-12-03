//! The lines that an element draws across the text inside it, as CSS Text
//! Decoration 3 and 4 draw them: paint appends them for an element whose
//! decor has a `text_decoration`, once the element's descendants have
//! painted, from where layout put each text and the records paint drew for
//! its glyphs.
//!
//! The lines cross every text inside the element and inside the inline and
//! block boxes in its flow, in the element's color (css-text-decor-3
//! §2.1). They stop at a view mounted inside it, whose tape paints its own,
//! at an atomic inline, at a float and at a box out of flow. Each text
//! takes them at its own baseline and from its own font, as WebKit draws
//! them for each text box.
//!
//! Where a line goes and how thick it is follow WebKit, measured against
//! WebKitGTK 2.54 in `.audit/probes/text-decoration/`: an auto thickness of
//! a sixteenth of the font size, an underline below the baseline by half of
//! that, an overline at the top of the font's ascent, a line through at the
//! middle of the font's strikeout, each edge pushed down to a whole device
//! pixel. Dots are squares as wide as the line is thick with gaps as long,
//! dashes twice as long with gaps as long, and a wave is WebKit's chain of
//! cubic curves, drawn as one quad for each column of device pixels.
//!
//! An underline skips the ink of the glyphs it crosses by the ink boxes
//! their records cover, which leaves a gap the width of a glyph where its
//! outline would leave a narrower one, as the probe's README says.
//!
//! Every line paints after the text it crosses, where CSS 2's appendix E
//! puts only a line through: an underline and an overline that skip no ink
//! cover the glyphs they cross, as the README says too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const Color = geometry.Color;
const inline_layout = @import("../layout/inline.zig");
const scene = @import("../scene.zig");
const Record = scene.Record;
const style = @import("../style.zig");
const decoration = style.text_decoration;
const TextDecoration = style.TextDecoration;
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");

/// Appends the lines of the element whose decor is `decor` in `tape` to
/// `segment`, across the texts inside it, and returns a rectangle that
/// holds them, or null when it draws none. `system` is the text system, as
/// `text/element.zig` takes it, for the lines of each text and the metrics
/// of its font.
pub fn paint(
    target: *const scene.Scene,
    gpa: Allocator,
    system: anytype,
    tape: *Tape,
    segment: *scene.Segment,
    decor: u32,
) @TypeOf(system.*).Error!?Rect {
    const declared = tape.decors.items[decor].text_decoration orelse return null;
    if (declared.line.isNone()) return null;
    const color = declared.color orelse tape.decors.items[decor].text_color;
    if (color.a == 0) return null;
    const look: Look = .{
        .declared = declared.*,
        .inherited = inheritedOf(tape, decor),
        .color = color,
        .alpha = tape.decors.items[decor].alpha,
    };
    var painter: Painter = .{ .segment = segment, .gpa = gpa, .scale = target.scale, .look = look };
    // The walk gave each element after this one room for its records.
    defer if (painter.drawn != null) segment.records.ensureTotalCapacity(gpa, segment.records.items.len + tape.nodes.len + tape.decors.items.len) catch {};
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const element = tape.decors.items[decor].node;
    const end = ends[element];
    var paragraphs: Paragraphs = .{ .declared = tape.declaredParagraphs(), .ends = ends };
    var n: u32 = element;
    while (n < end) {
        if (n != element and stopsAt(tape, n)) {
            n = ends[n];
            continue;
        }
        if (kinds[n] == .text) try painter.paintText(system, tape, &paragraphs, n);
        n += 1;
    }
    return painter.drawn;
}

/// The properties of a decoration that CSS inherits, as the element that
/// draws it has them: its own where it set them, or those of the innermost
/// element around it that did, or their initial values.
pub const Inherited = struct {
    underline_offset: decoration.Offset = .auto,
    underline_position: decoration.UnderlinePosition = .auto,
    skip_ink: decoration.SkipInk = .auto,
};

/// What `paint` draws: the declaration, what it inherits, its color, and
/// the alpha of the opacities around it.
const Look = struct {
    declared: TextDecoration,
    inherited: Inherited,
    color: Color,
    alpha: f32,
};

/// What the element of decor `decor` inherits of a decoration, from its
/// own and from the decors of the elements around it, which come before it
/// in `decors`.
fn inheritedOf(tape: *const Tape, decor: u32) Inherited {
    const decors = tape.decors.items;
    const ends = tape.nodes.items(.end);
    const node = decors[decor].node;
    var offset: ?decoration.Offset = null;
    var position: ?decoration.UnderlinePosition = null;
    var skip_ink: ?decoration.SkipInk = null;
    var d = decor + 1;
    while (d > 0 and (offset == null or position == null or skip_ink == null)) {
        d -= 1;
        const around = decors[d];
        if (around.node > node or ends[around.node] <= node) continue;
        const declared = around.text_decoration orelse continue;
        offset = offset orelse declared.underline_offset;
        position = position orelse declared.underline_position;
        skip_ink = skip_ink orelse declared.skip_ink;
    }
    return .{ .underline_offset = offset orelse .auto, .underline_position = position orelse .auto, .skip_ink = skip_ink orelse .auto };
}

/// Whether the lines of an element around element `n` stop at it: a view
/// mounted there, an atomic inline, a float or a box out of flow.
fn stopsAt(tape: *const Tape, n: u32) bool {
    switch (tape.nodes.items(.kind)[n]) {
        .slot => return true,
        .box => {},
        .text, .icon => return false,
    }
    if (inline_layout.isAtomic(tape, n) or inline_layout.floatOf(tape, n) != .none) return true;
    const positions = tape.declaredPositions();
    const found = std.sort.binarySearch(Tape.Position, positions, n, orderPosition) orelse return false;
    return positions[found].position.isOutOfFlow();
}

fn orderPosition(n: u32, record: Tape.Position) std.math.Order {
    return std.math.order(n, record.node);
}

/// Which paragraph of a tape the texts of a walk in declaration order are
/// in, as `scene.zig`'s `InlineCursor` finds it.
const Paragraphs = struct {
    declared: []const Tape.Paragraph,
    ends: []const u32,
    next: usize = 0,

    fn find(paragraphs: *Paragraphs, n: u32) ?u32 {
        while (paragraphs.next < paragraphs.declared.len and paragraphs.ends[paragraphs.declared[paragraphs.next].node] <= n) paragraphs.next += 1;
        if (paragraphs.next == paragraphs.declared.len) return null;
        return if (paragraphs.declared[paragraphs.next].node < n) @intCast(paragraphs.next) else null;
    }
};

/// One stretch of a text on one line, in device pixels in the coordinates
/// of the tape: where it starts and how wide it is, its baseline, and its
/// font's size and metrics.
pub const Span = struct {
    /// Device pixels for each logical pixel, which a length the decoration
    /// declares is in.
    scale: f32 = 1,
    x: f32,
    width: f32,
    baseline: f32,
    size: f32,
    /// The font's ascent and descent, in whole device pixels.
    ascent: f32,
    descent: f32,
    metrics: text.DecorationMetrics = .{},
};

/// Where one line goes: the top of its first stroke and its thickness, in
/// whole device pixels.
pub const Placed = struct {
    top: f32,
    thickness: f32,
};

/// Which of the lines of a decoration.
pub const Kind = enum { underline, overline, line_through };

/// Where the line `kind` of a decoration that declares `declared` and
/// inherits `inherited` goes across `span`, as WebKit puts it.
pub fn place(kind: Kind, declared: TextDecoration, inherited: Inherited, span: Span) Placed {
    // What WebKit takes for `auto`: a sixteenth of the font size.
    const auto = span.size / 16;
    const thickness: f32 = switch (declared.thickness) {
        .auto => auto,
        .from_font => if (span.metrics.underline_thickness > 0) span.metrics.underline_thickness else auto,
        .length => |length| length * span.scale,
        .percent => |share| share * span.size,
    };
    const y: f32 = switch (kind) {
        .underline => underline: {
            const gap = @max(1, @ceil(auto / 2));
            const offset: ?f32 = switch (inherited.underline_offset) {
                .auto => null,
                .length => |length| length * span.scale,
                .percent => |share| share * span.size,
            };
            break :underline switch (inherited.underline_position) {
                .auto => span.baseline + (offset orelse gap),
                .from_font => span.baseline + (offset orelse 0) + (if (span.metrics.underline_thickness > 0) @round(span.metrics.underline_position) else gap),
                .under => span.baseline + span.descent + (offset orelse gap),
            };
        },
        .overline => span.baseline - span.ascent + snap(auto) - snap(thickness),
        .line_through => through: {
            const center = if (span.metrics.strikeout_thickness > 0)
                span.baseline - span.metrics.strikeout_position + span.metrics.strikeout_thickness / 2
            else
                span.baseline - span.ascent / 3;
            break :through center - snap(thickness) / 2;
        },
    };
    return .{ .top = edge(y), .thickness = snap(thickness) };
}

/// A thickness as WebKit draws it: whole device pixels, at least one.
fn snap(thickness: f32) f32 {
    return @max(1, edge(thickness));
}

/// A y pushed down to a whole device pixel, as WebKit's
/// `computeLineBoundsAndAntialiasingModeForText` puts a line's edge, with
/// room for the error of the sums before it.
fn edge(y: f32) f32 {
    return @ceil(y - 1.0 / 256.0);
}

/// Appends the records of one decoration across the texts of one element.
const Painter = struct {
    segment: *scene.Segment,
    gpa: Allocator,
    scale: f32,
    look: Look,
    drawn: ?Rect = null,

    fn paintText(painter: *Painter, system: anytype, tape: *Tape, paragraphs: *Paragraphs, n: u32) @TypeOf(system.*).Error!void {
        const nodes = tape.nodes.slice();
        const run = tape.texts.items[nodes.items(.payload)[n]];
        const px = run.size * painter.scale;
        if (!(px > 0)) return;
        const metrics = try system.fontMetrics(painter.gpa, run.font, px);
        var span: Span = .{
            .scale = painter.scale,
            .x = 0,
            .width = 0,
            .baseline = 0,
            .size = px,
            .ascent = @round(metrics.ascent),
            .descent = @round(metrics.descent),
            .metrics = try system.decorationMetrics(painter.gpa, run.font, px),
        };
        if (paragraphs.find(n)) |p| {
            const paragraph = paragraphs.declared[p].node;
            if (n == paragraph + 1) return;
            const scratch = tape.paragraphScratch().?;
            const kept = &scratch.kept.items[p];
            if (!kept.is_shaped or std.math.isNan(kept.limit)) return;
            const units = kept.shaped.units.items;
            const u = std.sort.binarySearch(inline_layout.Unit, units, n - paragraph, orderUnit) orelse return;
            const unit = units[u];
            const box = nodes.items(.rect)[paragraph];
            const padding = nodes.items(.layout)[paragraph].padding;
            const origin_x = (box.x + padding.left) * painter.scale;
            const origin_y = (box.y + padding.top) * painter.scale;
            const glyphs = kept.shaped.glyphs.items;
            const positions = kept.lines.positions.items;
            const bytes = kept.shaped.text.items;
            for (kept.lines.lines.items) |line| {
                const first = @max(unit.first, line.first);
                var last = @min(unit.end, line.end);
                if (first >= last) continue;
                // The white space that hangs at the end of a line takes no
                // line.
                if (last == line.end) {
                    while (last > first and isSpace(bytes, glyphs[last - 1].cluster)) last -= 1;
                    if (first == last) continue;
                }
                var left = std.math.inf(f32);
                var right = -std.math.inf(f32);
                for (first..last) |g| {
                    left = @min(left, positions[g].x);
                    right = @max(right, positions[g].x + glyphs[g].advance);
                }
                span.x = origin_x + left;
                span.width = right - left;
                span.baseline = origin_y + @round(positions[first].y);
                try painter.paintSpan(span, run);
            }
            return;
        }
        if (run.line.index == text.LineRef.none.index) return;
        const rect = nodes.items(.rect)[n];
        const line = system.lines.at(run.line);
        for (line.rowSlice(), 0..) |row, index| {
            if (!(row.width > 0)) continue;
            const row_index: f32 = @floatFromInt(index);
            span.x = rect.x * painter.scale + line.rowOffset(row);
            span.width = row.width;
            span.baseline = rect.y * painter.scale + @round(line.baseline + line.line_height * row_index);
            try painter.paintSpan(span, run);
        }
    }

    /// Appends the lines across one span of text `run`, whose glyph records
    /// paint drew already.
    fn paintSpan(painter: *Painter, span: Span, run: Tape.Text) Allocator.Error!void {
        const lines = painter.look.declared.line;
        if (lines.underline) try painter.paintLine(.underline, span, run);
        if (lines.overline) try painter.paintLine(.overline, span, run);
        if (lines.line_through) try painter.paintLine(.line_through, span, run);
    }

    fn paintLine(painter: *Painter, kind: Kind, span: Span, run: Tape.Text) Allocator.Error!void {
        const look = painter.look;
        const placed = place(kind, look.declared, look.inherited, span);
        const left = @round(span.x);
        const right = @round(span.x + span.width);
        if (!(right > left)) return;
        if (look.declared.style == .wavy) return painter.paintWave(span, placed, left, right);
        const is_double = look.declared.style == .double;
        // A double line skips the ink of both its strokes.
        const band: Placed = .{ .top = placed.top, .thickness = if (is_double) 3 * placed.thickness else placed.thickness };
        const skips = kind == .underline and look.inherited.skip_ink != .none;
        const records = if (skips) painter.segment.records.items[run.first_record..run.end_record] else &.{};
        try painter.paintStroke(.init(records, band, left, right, painter.scale), placed.top, placed.thickness, left);
        if (is_double) try painter.paintStroke(.init(records, band, left, right, painter.scale), placed.top + 2 * placed.thickness, placed.thickness, left);
    }

    /// Appends one stroke of a solid, dotted or dashed line over each
    /// stretch that `clear` gives. Dots and dashes start at `start`, the
    /// line's left end.
    fn paintStroke(painter: *Painter, clear: Clear, top: f32, thickness: f32, start: f32) Allocator.Error!void {
        const dash: Dash = switch (painter.look.declared.style) {
            .solid, .double, .wavy => .{ .on = 0, .period = 0 },
            .dotted => .{ .on = thickness, .period = 2 * thickness },
            .dashed => .{ .on = 2 * thickness, .period = 4 * thickness },
        };
        var pieces = clear;
        while (pieces.next()) |piece| {
            if (dash.period == 0) {
                try painter.appendQuad(piece[0], top, piece[1] - piece[0], thickness);
                continue;
            }
            var x = start + @floor((piece[0] - start) / dash.period) * dash.period;
            while (x < piece[1]) : (x += dash.period) {
                const from = @max(x, piece[0]);
                const to = @min(x + dash.on, piece[1]);
                if (to > from) try painter.appendQuad(from, top, to - from, thickness);
            }
        }
    }

    /// Appends a wave from `left` to `right` as WebKit's
    /// `strokeWavyTextDecoration` strokes it: cubic curves, each two steps
    /// long, through a control point below the axis and one above, which
    /// start two steps before the line and are cut at its ends. Each column
    /// of device pixels takes one quad, as tall as the stroke is across the
    /// curve there.
    fn paintWave(painter: *Painter, span: Span, placed: Placed, left: f32, right: f32) Allocator.Error!void {
        const step = span.size / 4.5;
        const distance = span.size * 1.5 / 16;
        const odd = @mod(placed.thickness, 2) == 1;
        const axis = placed.top + 1 + @as(f32, if (odd) 0.5 else 0);
        const start = left - 2 * step;
        var x = left;
        while (x < right) : (x += 1) {
            const along = (x + 0.5 - start) / step;
            const u = along - 2 * @floor(along / 2);
            const t = solveWave(u);
            const y = axis + 3 * distance * t * (1 - t) * (1 - 2 * t);
            const slope = (distance * (1 - 6 * t + 6 * t * t)) / (step * (1 - 2 * t + 2 * t * t));
            const half = placed.thickness / 2 * @sqrt(1 + slope * slope);
            try painter.appendQuad(x, y - half, @min(1, right - x), 2 * half);
        }
    }

    /// Appends a quad in the decoration's color, from a rectangle in device
    /// pixels.
    fn appendQuad(painter: *Painter, x: f32, y: f32, w: f32, h: f32) Allocator.Error!void {
        const scale = painter.scale;
        const rect: Rect = .{ .x = x / scale, .y = y / scale, .w = w / scale, .h = h / scale };
        var record: Record = .quad(.{ .rect = rect, .background = painter.look.color });
        if (painter.look.alpha != 1) record = record.faded(painter.look.alpha);
        try painter.segment.records.append(painter.gpa, record);
        painter.drawn = if (painter.drawn) |drawn| hull(drawn, rect) else rect;
    }
};

/// How a dotted or a dashed stroke repeats: how long each mark is, and how
/// far one starts from the next. A period of 0 is a solid stroke.
const Dash = struct {
    on: f32,
    period: f32,
};

/// The stretches of a line that the ink of a text's glyphs leaves clear, as
/// WebKit's `translateIntersectionPointsToSkipInkBoundaries` finds them:
/// each glyph whose ink box meets the line cuts it from a thickness before
/// the box to a thickness after, cuts that meet merge, and a stretch no
/// longer than the thickness is dropped. It follows `std.mem.SplitIterator`:
/// `next` returns each stretch from the left, then null.
///
/// The records of a line are in the order of its glyphs, which a line that
/// reads one way puts in the order of their x, so the cuts come in order.
pub const Clear = struct {
    records: []const Record,
    top: f32,
    bottom: f32,
    dilation: f32,
    right: f32,
    scale: f32,
    /// The record `next` reads first.
    index: usize = 0,
    /// Where the next stretch starts, or null after the last.
    from: ?f32,

    /// The stretches of a line at `placed` from `left` to `right` in device
    /// pixels that the glyph records `records` leave, whose rectangles are
    /// in logical pixels at `scale`.
    pub fn init(records: []const Record, placed: Placed, left: f32, right: f32, scale: f32) Clear {
        return .{
            .records = records,
            .top = placed.top,
            .bottom = placed.top + placed.thickness,
            .dilation = placed.thickness,
            .right = right,
            .scale = scale,
            .from = left,
        };
    }

    pub fn next(clear: *Clear) ?[2]f32 {
        while (clear.from) |from| {
            var cut: ?[2]f32 = null;
            while (clear.index < clear.records.len) : (clear.index += 1) {
                const record = clear.records[clear.index];
                if (record.kind != .glyph and record.kind != .image) continue;
                const rect = record.rect;
                if ((rect.y + rect.h) * clear.scale <= clear.top or rect.y * clear.scale >= clear.bottom) continue;
                const a = rect.x * clear.scale - clear.dilation;
                const b = (rect.x + rect.w) * clear.scale + clear.dilation;
                if (b <= from or a >= clear.right) continue;
                if (cut) |*found| {
                    // A cut that does not meet this one is the next call's.
                    if (a > found[1]) break;
                    found[1] = @max(found[1], b);
                    continue;
                }
                cut = .{ a, b };
            }
            if (cut) |found| {
                clear.from = found[1];
                if (found[0] - from > clear.dilation) return .{ from, found[0] };
                continue;
            }
            clear.from = null;
            if (clear.right - from > clear.dilation) return .{ from, clear.right };
        }
        return null;
    }
};

/// The `t` at which a wave's curve, from its start at 0 to its end at 2,
/// reaches `u` steps along: the root of `3t - 3t² + 2t³ = u`, which rises
/// all the way, by Newton's method.
fn solveWave(u: f32) f32 {
    var t = u / 2;
    for (0..6) |_| {
        const value = t * (3 - 3 * t + 2 * t * t) - u;
        const slope = 3 - 6 * t + 6 * t * t;
        t = std.math.clamp(t - value / slope, 0, 1);
    }
    return t;
}

fn isSpace(bytes: []const u8, at: u32) bool {
    return at < bytes.len and bytes[at] == ' ';
}

fn orderUnit(element: u32, unit: inline_layout.Unit) std.math.Order {
    return std.math.order(element, unit.element);
}

fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

const testing = std.testing;

test "lines go where WebKitGTK 2.54 puts them for Inter" {
    // The baselines, sizes and metrics of the probe's pages, whose rows the
    // README gives.
    const inter: text.DecorationMetrics = .{ .strikeout_position = 671.0 / 2048.0, .strikeout_thickness = 140.0 / 2048.0, .underline_position = 348.0 / 2048.0, .underline_thickness = 140.0 / 2048.0 };
    const Case = struct { kind: Kind, size: f32, baseline: f32, ascent: f32, declared: TextDecoration = .{}, inherited: Inherited = .{}, placed: Placed };
    const cases = [_]Case{
        .{ .kind = .underline, .size = 14, .baseline = 20, .ascent = 14, .placed = .{ .top = 21, .thickness = 1 } },
        .{ .kind = .underline, .size = 17, .baseline = 233, .ascent = 16, .placed = .{ .top = 234, .thickness = 2 } },
        .{ .kind = .underline, .size = 20, .baseline = 224, .ascent = 19, .declared = .{ .thickness = .{ .percent = 0.2 } }, .placed = .{ .top = 225, .thickness = 4 } },
        .{ .kind = .underline, .size = 14, .baseline = 290, .ascent = 14, .declared = .{ .thickness = .{ .length = 3 } }, .inherited = .{ .underline_offset = .{ .length = 3 } }, .placed = .{ .top = 293, .thickness = 3 } },
        .{ .kind = .underline, .size = 14, .baseline = 20, .ascent = 14, .inherited = .{ .underline_position = .from_font }, .placed = .{ .top = 22, .thickness = 1 } },
        .{ .kind = .overline, .size = 14, .baseline = 83, .ascent = 14, .declared = .{ .thickness = .{ .length = 3 } }, .placed = .{ .top = 67, .thickness = 3 } },
        .{ .kind = .overline, .size = 20, .baseline = 200, .ascent = 19, .placed = .{ .top = 181, .thickness = 2 } },
        .{ .kind = .line_through, .size = 14, .baseline = 20, .ascent = 14, .placed = .{ .top = 16, .thickness = 1 } },
        .{ .kind = .line_through, .size = 14, .baseline = 20, .ascent = 14, .declared = .{ .thickness = .{ .length = 3 } }, .placed = .{ .top = 15, .thickness = 3 } },
        .{ .kind = .line_through, .size = 20, .baseline = 53, .ascent = 19, .declared = .{ .thickness = .{ .length = 6 } }, .placed = .{ .top = 45, .thickness = 6 } },
        .{ .kind = .line_through, .size = 20, .baseline = 134, .ascent = 19, .placed = .{ .top = 128, .thickness = 2 } },
        .{ .kind = .line_through, .size = 16, .baseline = 166, .ascent = 16, .placed = .{ .top = 161, .thickness = 1 } },
        .{ .kind = .line_through, .size = 17, .baseline = 264, .ascent = 16, .placed = .{ .top = 259, .thickness = 2 } },
    };
    for (cases) |case| {
        const metrics: text.DecorationMetrics = .{
            .underline_position = inter.underline_position * case.size,
            .underline_thickness = inter.underline_thickness * case.size,
            .strikeout_position = inter.strikeout_position * case.size,
            .strikeout_thickness = inter.strikeout_thickness * case.size,
        };
        const span: Span = .{ .x = 0, .width = 100, .baseline = case.baseline, .size = case.size, .ascent = case.ascent, .descent = 4, .metrics = metrics };
        try testing.expectEqual(case.placed, place(case.kind, case.declared, case.inherited, span));
    }
}

test "an underline leaves a gap a thickness wide around the ink of each glyph it crosses" {
    const glyph = struct {
        fn at(x: f32, w: f32) Record {
            return .glyph(.{ .x = x, .y = 0, .w = w, .h = 12 }, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, 0, .rgb(0));
        }
    };
    // Two glyphs whose cuts meet, a quad that is no glyph, and one alone.
    const records = [_]Record{ glyph.at(10, 8), glyph.at(19, 4), .quad(.{ .rect = .{ .x = 30, .y = 0, .w = 4, .h = 12 } }), glyph.at(40, 8) };
    var clear: Clear = .init(&records, .{ .top = 10, .thickness = 1 }, 0, 60, 1);
    try testing.expectEqual([2]f32{ 0, 9 }, clear.next().?);
    try testing.expectEqual([2]f32{ 24, 39 }, clear.next().?);
    try testing.expectEqual([2]f32{ 49, 60 }, clear.next().?);
    try testing.expectEqual(null, clear.next());
    // A line below the ink crosses none of it.
    var below: Clear = .init(&records, .{ .top = 12, .thickness = 1 }, 0, 60, 1);
    try testing.expectEqual([2]f32{ 0, 60 }, below.next().?);
    try testing.expectEqual(null, below.next());
}

const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// Text at 16 pixels, whose testing font draws each glyph as a box half
/// as wide, standing on the baseline as tall as three quarters of it, in a
/// box that decorates it as `Props` says, in red.
const Decorated = struct {
    pub const Props = struct {
        decoration: ?*const TextDecoration,
        bytes: []const u8 = "abc",
        /// Whether the text is in a box inside the decorated one.
        is_nested: bool = false,
    };

    pub fn render(_: *Decorated, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const box = ui.open(.{});
        defer ui.close(box);
        ui.styleText(.{ .size = 16, .color = .rgb(0xff0000) });
        if (props.decoration) |declared| ui.decorateText(declared);
        const inner = if (props.is_nested) ui.open(.{}) else null;
        if (props.is_nested) ui.styleText(.{ .color = .rgb(0x0000ff) });
        ui.write(props.bytes, .{});
        if (inner) |node| ui.close(node);
    }
};

fn quadsOf(props: Decorated.Props) ![]Record {
    var window: TestWindow = try .init(testing.allocator, testing.io, Decorated, props, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var quads: std.ArrayList(Record) = .empty;
    defer quads.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .quad) try quads.append(testing.allocator, record);
    }
    return quads.toOwnedSlice(testing.allocator);
}

test "an element's underline and line through cross its text in its color, inside a box that colors the text otherwise" {
    const none = try quadsOf(.{ .decoration = null });
    defer testing.allocator.free(none);
    try testing.expectEqual(0, none.len);

    const both: TextDecoration = .{ .line = .{ .underline = true, .line_through = true } };
    const quads = try quadsOf(.{ .decoration = &both, .is_nested = true });
    defer testing.allocator.free(quads);
    // The text's baseline is 12 below its top at 10, and its three glyphs
    // are 24 wide. The underline is a pixel below the baseline, and the line
    // through a third of the ascent above it.
    try testing.expectEqual(2, quads.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 23, .w = 24, .h = 1 }, quads[0].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 18, .w = 24, .h = 1 }, quads[1].rect);
    for (quads) |quad| try testing.expectEqual(Color.rgb(0xff0000), quad.color);
}

test "an underline raised into the glyphs skips their ink" {
    const raised: TextDecoration = .{ .line = .{ .underline = true }, .underline_offset = .{ .length = -2 } };
    const quads = try quadsOf(.{ .decoration = &raised, .bytes = "a b" });
    defer testing.allocator.free(quads);
    // The glyphs stand from 10 to 18 and from 26 to 34, and the line keeps
    // what lies a pixel clear of both.
    try testing.expectEqual(1, quads.len);
    try testing.expectEqual(Rect{ .x = 19, .y = 20, .w = 6, .h = 1 }, quads[0].rect);

    const crossing: TextDecoration = .{ .line = .{ .underline = true }, .underline_offset = .{ .length = -2 }, .skip_ink = .none };
    const crossed = try quadsOf(.{ .decoration = &crossing, .bytes = "a b" });
    defer testing.allocator.free(crossed);
    try testing.expectEqual(1, crossed.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .w = 24, .h = 1 }, crossed[0].rect);
}

test "dots and dashes start at the text and repeat by the thickness" {
    const dotted: TextDecoration = .{ .line = .{ .underline = true }, .style = .dotted, .thickness = .{ .length = 2 } };
    const dots = try quadsOf(.{ .decoration = &dotted });
    defer testing.allocator.free(dots);
    // 24 pixels of text take a dot of 2 every 4.
    try testing.expectEqual(6, dots.len);
    for (dots, 0..) |dot, i| try testing.expectEqual(Rect{ .x = 10 + 4 * @as(f32, @floatFromInt(i)), .y = 23, .w = 2, .h = 2 }, dot.rect);

    const dashed: TextDecoration = .{ .line = .{ .underline = true }, .style = .dashed, .thickness = .{ .length = 2 } };
    const dashes = try quadsOf(.{ .decoration = &dashed });
    defer testing.allocator.free(dashes);
    try testing.expectEqual(3, dashes.len);
    try testing.expectEqual(Rect{ .x = 18, .y = 23, .w = 4, .h = 2 }, dashes[1].rect);
}
