//! Fills the scene's `Highlight` for one selected text or paragraph, in the
//! order of css-pseudo-4 §3.6: the background goes over the shadows of a text
//! and under its lines and letters, a color that `::selection` gives replaces
//! that of the letters and of every line across them, and a picture among the
//! words shows through a wash.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const looks = @import("../looks.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const emphasis_marks = @import("../scene/emphasis.zig");
const text_decoration = @import("../scene/text_decoration.zig");
const Tape = @import("../Tape.zig");
const caret = @import("../text/caret.zig");
const text_element = @import("../text/element.zig");
const emphasis = @import("../text/emphasis.zig");
const Core = @import("../Window.zig");
const Highlight = @import("Highlight.zig");
const Inside = @import("Inside.zig");
const Source = @import("../selection.zig").Source;
const Point = geometry.Point;
const Rect = geometry.Rect;
const Color = geometry.Color;
const Record = scene.Record;

/// What a highlight paints: the color behind the selected text, and the
/// color of the text itself, or null where it keeps its own.
pub const Look = struct {
    background: Color,
    color: ?Color = null,

    /// The color of the wash over a selected picture, or null for none.
    fn wash(look: Look) ?Color {
        const color = if (look.background.a != 0) look.background else look.color orelse return null;
        return if (color.a == 0) null else blendWithWhite(color);
    }
};

/// `color` as a wash that what is under it shows through: `color` where it is
/// translucent, and otherwise the color of the least alpha from 60% on that
/// comes to it over white, as WebKit and Blink make one.
fn blendWithWhite(color: Color) Color {
    if (color.a != 255) return color;
    const parts: @Vector(3, i32) = .{ color.r, color.g, color.b };
    var alpha: u8 = 153;
    while (true) : (alpha += 17) {
        const over = parts - @as(@Vector(3, i32), @splat(255 - @as(i32, alpha)));
        if (alpha < 204 and @reduce(.Min, over) < 0) continue;
        const mixed = @divFloor(@max(over, @as(@Vector(3, i32), @splat(0))) * @as(@Vector(3, i32), @splat(255)), @as(@Vector(3, i32), @splat(alpha)));
        return .{ .r = @intCast(mixed[0]), .g = @intCast(mixed[1]), .b = @intCast(mixed[2]), .a = alpha };
    }
}

/// Selected stretches of rows, in the order of the rows.
const Spans = struct {
    /// In window coordinates, those of one row in the order they stand along it.
    rects: std.ArrayList(Rect) = .empty,
    bands: std.ArrayList(Band) = .empty,

    /// What of the flow of the lines belongs to a row, and the row's rectangles.
    const Band = struct {
        top: f32,
        bottom: f32,
        first: u32,
        end: u32,
        /// Whether no letter of the text stands before the first rectangle on
        /// the row, and whether none stands after the last.
        is_outermost: [2]bool = .{ false, false },
    };

    /// The rectangles of a row, for its letters.
    const Row = struct {
        rects: []const Rect,
        is_outermost: [2]bool,

        /// The ends along the row of what rectangle `i` holds. A letter may
        /// reach past its cell, and does so past an outermost rectangle where
        /// no other letter can.
        fn along(row: Row, i: usize, is_vertical: bool) [2]f32 {
            const ends = alongOf(row.rects[i], is_vertical);
            return .{
                if (i == 0 and row.is_outermost[0]) -std.math.inf(f32) else ends[0],
                if (i + 1 == row.rects.len and row.is_outermost[1]) std.math.inf(f32) else ends[1],
            };
        }
    };

    fn deinit(spans: *Spans, gpa: Allocator) void {
        spans.rects.deinit(gpa);
        spans.bands.deinit(gpa);
        spans.* = undefined;
    }

    fn clearRetainingCapacity(spans: *Spans) void {
        spans.rects.clearRetainingCapacity();
        spans.bands.clearRetainingCapacity();
    }

    fn add(spans: *Spans, gpa: Allocator, top: f32, bottom: f32, rect: Rect) Allocator.Error!void {
        const bands = spans.bands.items;
        if (bands.len == 0 or bands[bands.len - 1].top != top or bands[bands.len - 1].bottom != bottom) {
            const first: u32 = @intCast(spans.rects.items.len);
            try spans.bands.append(gpa, .{ .top = top, .bottom = bottom, .first = first, .end = first });
        }
        try spans.rects.append(gpa, rect);
        spans.bands.items[spans.bands.items.len - 1].end += 1;
    }

    /// The row whose band holds `y`, looking first at row `hint`, which it
    /// moves there.
    fn rowAt(spans: *const Spans, y: f32, hint: *usize) Row {
        const bands = spans.bands.items;
        for (0..bands.len) |i| {
            const at = (hint.* + i) % bands.len;
            if (y < bands[at].top or y >= bands[at].bottom) continue;
            hint.* = at;
            return .{ .rects = spans.rects.items[bands[at].first..bands[at].end], .is_outermost = bands[at].is_outermost };
        }
        return .{ .rects = &.{}, .is_outermost = .{ false, false } };
    }
};

/// What painting a highlight keeps for its capacity.
pub const Room = struct {
    spans: Spans = .{},
    stretches: std.ArrayList(caret.Span) = .empty,
    /// Backgrounds of texts that drew nothing, which go before the next one
    /// that did.
    waiting: std.ArrayList(Waiting) = .empty,
    /// Takes the lines around a text again, to count them.
    lines: scene.Segment = .{},

    const Waiting = struct { record: Record, rect: Rect };

    pub fn deinit(room: *Room, gpa: Allocator) void {
        room.spans.deinit(gpa);
        room.stretches.deinit(gpa);
        room.waiting.deinit(gpa);
        room.lines.records.deinit(gpa);
        room.* = undefined;
    }
};

/// Adds to `highlight` the bytes from `part[0]` up to `part[1]` of `source`,
/// which shows `bytes` on the rows that `text_element.selectionRows` left.
pub fn add(core: *Core, system: anytype, highlight: *Highlight, source: Source, bytes: []const u8, part: [2]u32, look: Look) @TypeOf(system.*).Error!void {
    const views = core.columns;
    const tape = &views.items(.tape)[source.view];
    const box = tape.nodes.items(.rect)[source.node];
    var painter: Painter = .{
        .core = core,
        .gpa = core.gpa,
        .tape = tape,
        .segment = views.items(.segment)[source.view],
        .highlight = highlight,
        .source = source,
        .bytes = bytes,
        .look = look,
        .offset = .{ .x = source.corner.x - box.x, .y = source.corner.y - box.y },
    };
    core.selection.room.waiting.clearRetainingCapacity();
    if (source.is_picture) return painter.standingPicture(source.node);
    if (tape.nodes.items(.kind)[source.node] == .text) {
        painter.last = painter.drawnBy(source.node);
        try painter.text(system, null, source.node, part, .{ 0, @intCast(bytes.len) });
    } else {
        try painter.paragraph(system, part);
    }
    try painter.finish();
}

/// The records of a text: its letters, in a segment.
const Drawn = struct {
    segment: u32,
    first: u32,
    end: u32,
    /// The segment of the view whose planes `segment` holds, or `none`.
    planes_of: u32 = Highlight.none,
};

const Painter = struct {
    core: *Core,
    gpa: Allocator,
    tape: *Tape,
    /// The view's segment.
    segment: u32,
    highlight: *Highlight,
    source: Source,
    bytes: []const u8,
    look: Look,
    /// From the coordinates of the tape to those of the window.
    offset: Point,
    /// The first row that the text under way may reach.
    row: usize = 0,
    /// The records of the last text that drew any.
    last: ?Drawn = null,

    /// Where the records of text element `n` are, or null where paint left no
    /// note of it.
    fn drawnBy(painter: *const Painter, n: u32) ?Drawn {
        const tape = painter.tape;
        const target = &painter.core.scene;
        const run = tape.texts.items[tape.nodes.items(.payload)[n]];
        var drawn: Drawn = .{ .segment = painter.segment, .first = run.first_record, .end = run.end_record };
        if (run.first_record & Tape.Text.held_flag != 0) {
            drawn.first &= ~Tape.Text.held_flag;
            drawn.end &= ~Tape.Text.held_flag;
            drawn.segment = scene.heldSegment(target, tape, painter.segment, n) orelse return null;
            if (position.planeAround(tape.declaredTransforms(), tape.nodes.items(.end), n) != Tape.Transform.none) drawn.planes_of = painter.segment;
        }
        if (drawn.segment >= target.segments.items.len) return null;
        return if (drawn.first <= drawn.end and drawn.end <= target.segments.items[drawn.segment].records.items.len) drawn else null;
    }

    fn paragraph(painter: *Painter, system: anytype, part: [2]u32) @TypeOf(system.*).Error!void {
        const tape = painter.tape;
        const node = painter.source.node;
        const scratch = tape.paragraphScratch().?;
        const p = scratch.paragraphOfNode(node) orelse return;
        const units = scratch.kept.items[p].shaped.units.items;
        // The anchor is the first element inside, and paint draws it first.
        painter.last = painter.drawnBy(node + 1);
        var u: usize = 0;
        while (u < units.len and units[u].text_start < part[1]) {
            const unit = units[u];
            const n = node + unit.element;
            var end = unit.text_end;
            u += 1;
            // A `::first-letter` cuts a text into two units.
            while (u < units.len and units[u].element == unit.element) : (u += 1) end = units[u].text_end;
            if (!painter.source.shows(painter.core, n)) continue;
            const held: [2]u32 = .{ @max(part[0], unit.text_start), @min(part[1], end) };
            if (unit.is_atomic) {
                // The texts and the pictures inside it are selected on their own.
                if (held[0] < held[1]) for (n..tape.nodes.items(.end)[n]) |inside| {
                    if (inside == n or painter.isIcon(@intCast(inside))) try painter.picture(@intCast(inside));
                };
                continue;
            }
            if (held[0] < held[1]) try painter.text(system, p, n, held, .{ unit.text_start, end });
            if (painter.drawnBy(n)) |drawn| if (drawn.first != drawn.end) {
                painter.last = drawn;
            };
        }
    }

    /// Adds the bytes of `part`, which is all or some of `whole`, those that
    /// text element `n` shows. It is a run of paragraph `p` or a text on rows of
    /// its own.
    fn text(painter: *Painter, system: anytype, p: ?u32, n: u32, part: [2]u32, whole: [2]u32) @TypeOf(system.*).Error!void {
        const core = painter.core;
        const tape = painter.tape;
        const room = &core.selection.room;
        const rows = &core.selection.rows;
        const spans = &room.spans;
        spans.clearRetainingCapacity();
        const drawn = painter.drawnBy(n);
        const by = if (p != null and position.hasShift(tape)) position.shiftAround(tape, painter.source.node, n) else Point{};
        while (painter.row < rows.list.items.len and rows.list.items[painter.row].end <= part[0]) painter.row += 1;
        for (rows.list.items[painter.row..], painter.row..) |row, r| {
            if (row.start >= part[1]) break;
            // The spaces a row ends in where the text wraps take no room
            // (css-text-3 section 4.1.2), so the highlight leaves them out.
            var end = row.end;
            if (end < painter.bytes.len and painter.bytes[end] != '\n') {
                while (end > row.start and painter.bytes[end - 1] == ' ') end -= 1;
            }
            const from = @max(part[0], row.start);
            const to = @min(part[1], end);
            if (from >= to) continue;
            try caret.spans(core.gpa, rows.clustersOf(row), painter.bytes[0..row.end], from, to, &room.stretches);
            const moved = painter.source.rowMove(core, row.top, row.bottom);
            // What stands over the first row or under the last is theirs.
            const top = if (r == 0) -std.math.inf(f32) else moved.y + row.top;
            const bottom = if (r + 1 == rows.list.items.len) std.math.inf(f32) else moved.y + @max(row.bottom, rows.list.items[r + 1].top);
            for (room.stretches.items) |stretch| {
                const rect = painter.stretchRect(row, stretch, moved, by);
                if (!(rect.w > 0 and rect.h > 0)) continue;
                if (!painter.isVisible(rect)) continue;
                try spans.add(painter.gpa, top, bottom, rect);
            }
            if (spans.bands.items.len == 0) continue;
            const band = &spans.bands.items[spans.bands.items.len - 1];
            if (band.top != top) continue;
            const is_vertical = painter.source.mode.isVertical();
            const rects = spans.rects.items[band.first..band.end];
            if (rects.len > 1) std.mem.sort(Rect, rects, is_vertical, isAlongBefore);
            if (painter.look.color == null) continue;
            const all: [2]u32 = .{ @max(whole[0], row.start), @min(whole[1], end) };
            band.is_outermost = @splat(true);
            if (from == all[0] and to == all[1]) continue;
            try caret.spans(core.gpa, rows.clustersOf(row), painter.bytes[0..row.end], all[0], all[1], &room.stretches);
            for (room.stretches.items) |stretch| {
                const ends = alongOf(painter.stretchRect(row, stretch, moved, by), is_vertical);
                if (ends[0] < alongOf(rects[0], is_vertical)[0]) band.is_outermost[0] = false;
                if (ends[1] > alongOf(rects[rects.len - 1], is_vertical)[1]) band.is_outermost[1] = false;
            }
        }
        if (spans.rects.items.len == 0) return;
        const found = drawn orelse return;
        if (found.first == found.end) {
            const color = faded(painter.look.background, looks.alphaOf(tape, n));
            if (color.a == 0) return;
            for (spans.rects.items) |rect| try room.waiting.append(painter.gpa, .{ .record = .quad(.{ .rect = painter.local(rect), .background = color }), .rect = painter.source.shownPart(rect) });
            return;
        }
        const around = try painter.linesAround(system, p, n, found);
        const is_ordered = if (p) |which| tape.paragraphScratch().?.kept.items[which].line_paint == .done else false;
        try painter.emit(found, around[0], around[1], spans, n, by, is_ordered);
    }

    /// Where the window shows `stretch` of `row`, which a break moved by `moved`
    /// and the `relative` boxes around its text by `by`.
    fn stretchRect(painter: *const Painter, row: text_element.SelectionRows.Row, stretch: caret.Span, moved: Point, by: Point) Rect {
        const rect = painter.source.shownRect(.{ .x = moved.x + stretch.left, .y = moved.y + row.top, .w = stretch.right - stretch.left, .h = row.bottom - row.top });
        return painter.snapped(.{ .x = rect.x + by.x, .y = rect.y + by.y, .w = rect.w, .h = rect.h });
    }

    /// How far the records of text element `n`, whose letters are `drawn`, reach
    /// with the lines around it: from the first line under it up to the last
    /// line through it. Paint notes the letters alone, so this paints the lines
    /// again to count them.
    fn linesAround(painter: *Painter, system: anytype, p: ?u32, n: u32, drawn: Drawn) @TypeOf(system.*).Error![2]u32 {
        const alone: [2]u32 = .{ drawn.first, drawn.end };
        const tape = painter.tape;
        if (tape.decorations == null and !emphasis.isOn(tape)) return alone;
        const core = painter.core;
        const lines = &core.selection.room.lines;
        const records = &lines.records;
        records.clearRetainingCapacity();
        // Painting them notes those in `currentcolor` as well.
        const noted = text_decoration.drawnOf(tape).len;
        defer if (tape.decorations) |declared| declared.drawn.shrinkRetainingCapacity(noted);
        _ = try text_decoration.paintAround(&core.scene, painter.gpa, system, core.frame, tape, lines, n, .under, null);
        const under = records.items.len;
        if (emphasis.isOn(tape)) {
            const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
            const before = .{ run.first_record, run.end_record };
            defer run.first_record, run.end_record = before;
            run.first_record = 0;
            run.end_record = std.math.maxInt(u32);
            _ = try emphasis_marks.paint(&core.scene, painter.gpa, system, tape, lines, p, n);
            // Marks in the color of the text are among its letters.
            if (run.end_record != std.math.maxInt(u32)) records.shrinkRetainingCapacity(under);
        }
        _ = try text_decoration.paintAround(&core.scene, painter.gpa, system, core.frame, tape, lines, n, .over, null);
        const over = records.items.len - under;
        const len = core.scene.segments.items[drawn.segment].records.items.len;
        if (under > drawn.first or drawn.end + over > len) return alone;
        return .{ drawn.first - @as(u32, @intCast(under)), drawn.end + @as(u32, @intCast(over)) };
    }

    /// Puts the backgrounds of `spans` before record `first` of the text `n`,
    /// whose letters are `drawn` and which reaches up to `end` with its lines,
    /// and its records in the look's color where the look gives one. With
    /// `is_ordered` the backgrounds of the boxes around it stand before its
    /// letters on each row, and those of the rows go after them.
    fn emit(painter: *Painter, drawn: Drawn, first: u32, end: u32, spans: *const Spans, n: u32, by: Point, is_ordered: bool) Allocator.Error!void {
        const waiting = &painter.core.selection.room.waiting;
        const alpha = looks.alphaOf(painter.tape, n);
        const background = faded(painter.look.background, alpha);
        const own = painter.core.scene.segments.items[drawn.segment].records.items;
        if (waiting.items.len != 0 or (background.a != 0 and !is_ordered)) {
            try painter.highlight.open(painter.gpa, .{ .segment = drawn.segment, .at = first, .end = first, .first = 0, .planes_of = drawn.planes_of, .is_mounted = painter.source.is_turned and drawn.planes_of == Highlight.none });
            try painter.takeWaiting();
        }
        if (background.a != 0) for (spans.bands.items) |band| {
            if (is_ordered) {
                const at = for (own[drawn.first..drawn.end], drawn.first..) |record, i| {
                    if (record.kind == .quad) continue;
                    const y = painter.flowOf(record, by);
                    if (y >= band.top and y < band.bottom) break i;
                } else drawn.first;
                try painter.highlight.open(painter.gpa, .{ .segment = drawn.segment, .at = @intCast(at), .end = @intCast(at), .first = 0, .planes_of = drawn.planes_of, .is_mounted = painter.source.is_turned and drawn.planes_of == Highlight.none });
            }
            for (spans.rects.items[band.first..band.end]) |rect| {
                try painter.highlight.append(painter.gpa, .quad(.{ .rect = painter.local(rect), .background = background }), .{ .rect = painter.source.shownPart(rect) });
            }
        };
        const color = faded(painter.look.color orelse return, alpha);
        var is_open = false;
        var row: usize = 0;
        for (own[first..end], first..) |record, i| {
            // A quad among the letters is the background of a box.
            const is_line = i < drawn.first or i >= drawn.end;
            const takes_color = record.kind == .glyph or (record.kind == .quad and is_line);
            is_open = takes_color and try painter.recolor(drawn, @intCast(i), record, spans.rowAt(painter.flowOf(record, by), &row), color, is_open);
        }
    }

    /// Puts record `i` of `drawn` in `color` where `row` holds it, in place of
    /// the record, and returns whether it holds any of it. With `is_open` the
    /// record before it was replaced as well.
    fn recolor(painter: *Painter, drawn: Drawn, i: u32, record: Record, row: Spans.Row, color: Color, is_open: bool) Allocator.Error!bool {
        const is_vertical = painter.source.mode.isVertical();
        const reach = alongOf(painter.shown(record.rect), is_vertical);
        // A dot of a dotted line is one color, that of its center.
        const is_round = record.kind == .quad and !std.meta.eql(record.a, @splat(0));
        const center = (reach[0] + reach[1]) / 2;
        const is_met = for (0..row.rects.len) |k| {
            const along = row.along(k, is_vertical);
            if (if (is_round) along[0] <= center and center < along[1] else along[0] < reach[1] and along[1] > reach[0]) break true;
        } else false;
        if (!is_met) return false;
        if (is_open)
            painter.highlight.last().end = i + 1
        else
            try painter.highlight.open(painter.gpa, .{ .segment = drawn.segment, .at = i, .end = i + 1, .first = 0, .planes_of = drawn.planes_of, .is_mounted = painter.source.is_turned and drawn.planes_of == Highlight.none });
        if (is_round) {
            var colored = record;
            colored.color = color;
            try painter.highlight.append(painter.gpa, colored, .{ .rect = painter.source.shownPart(painter.shown(record.rect)) });
            return true;
        }
        var at = reach[0];
        for (0..row.rects.len) |k| {
            const along = row.along(k, is_vertical);
            const from = std.math.clamp(along[0], at, reach[1]);
            const to = std.math.clamp(along[1], at, reach[1]);
            if (from >= to) continue;
            try painter.appendPart(record, at - reach[0], from - reach[0], null, i);
            try painter.appendPart(record, from - reach[0], to - reach[0], color, i);
            at = to;
        }
        try painter.appendPart(record, at - reach[0], reach[1] - reach[0], null, i);
        return true;
    }

    /// Adds the part of record `i` between `from` and `to` along its row, from
    /// where it starts, in `color` or in its own for null.
    fn appendPart(painter: *Painter, record: Record, from: f32, to: f32, color: ?Color, i: u32) Allocator.Error!void {
        const part = partOf(record, from, to, painter.source.mode.isVertical()) orelse return;
        var colored = part;
        if (color) |given| colored.color = given;
        try painter.highlight.append(painter.gpa, colored, .{
            .rect = painter.source.shownPart(painter.shown(part.rect)),
            .origin = if (color == null) i else Highlight.none,
        });
    }

    /// Adds the wash over element `n`, a picture that stands in no line, after
    /// the last record that draws it, or nothing where none does.
    fn standingPicture(painter: *Painter, n: u32) Allocator.Error!void {
        const tape = painter.tape;
        const target = &painter.core.scene;
        const wash = painter.look.wash() orelse return;
        const decor = tape.decors.items[tape.decorOf(n) orelse return];
        const color = faded(wash, if (decor.opacity != 1) decor.alpha else looks.alphaOf(tape, n));
        const rect = tape.nodes.items(.rect)[n];
        if (color.a == 0 or !painter.isVisible(painter.shown(rect))) return;
        const is_in_plane = position.planeAround(tape.declaredTransforms(), tape.nodes.items(.end), n) != Tape.Transform.none;
        const segment = scene.heldSegment(target, tape, painter.segment, n) orelse painter.segment;
        const planes_of = if (is_in_plane) painter.segment else Highlight.none;
        var over: ?u32 = null;
        for (target.segments.items[segment].records.items, 0..) |record, i| {
            if (record.kind == .image and isInside(record.rect, rect)) over = @intCast(i);
        }
        const at = (over orelse return) + 1;
        try painter.highlight.open(painter.gpa, .{ .segment = segment, .at = at, .end = at, .first = 0, .is_after = true, .planes_of = planes_of, .is_mounted = painter.source.is_turned and !is_in_plane });
        try painter.highlight.append(painter.gpa, .quad(.{ .rect = rect, .background = color }), .{ .rect = painter.source.shownPart(painter.shown(rect)) });
    }

    /// Whether element `n`, in a box among the words, is an icon that stands on
    /// the lines of no paragraph there.
    fn isIcon(painter: *const Painter, n: u32) bool {
        if (painter.tape.nodes.items(.kind)[n] != .icon) return false;
        const part = Inside.Part.around(painter.tape, n) orelse return false;
        return part.paragraph == painter.source.node;
    }

    /// Adds the wash over element `n` of the paragraph where it is a picture.
    fn picture(painter: *Painter, n: u32) Allocator.Error!void {
        const tape = painter.tape;
        const nodes = tape.nodes.slice();
        const decor: ?Tape.Decor = if (tape.decorOf(n)) |found| tape.decors.items[found] else null;
        if (nodes.items(.kind)[n] != .icon and (decor == null or decor.?.image == null)) return;
        const wash = painter.look.wash() orelse return;
        const color = faded(wash, if (decor != null and decor.?.opacity != 1) decor.?.alpha else looks.alphaOf(tape, n));
        const rect = nodes.items(.rect)[n];
        const drawn = painter.last orelse return;
        if (color.a == 0 or !(rect.w > 0 and rect.h > 0) or !painter.isVisible(painter.shown(rect))) return;
        const record: Record = .quad(.{ .rect = rect, .background = color });
        const shown_rect = painter.source.shownPart(painter.shown(rect));
        // Paint draws it after the text before it, and notes nowhere where.
        const own = painter.core.scene.segments.items[drawn.segment].records.items;
        var found: ?u32 = null;
        for (own[drawn.end..], drawn.end..) |other, i| {
            if (isInside(other.rect, rect)) {
                found = @intCast(i);
            } else if (found != null or other.kind == .glyph) break;
        }
        const over = found orelse return painter.core.selection.room.waiting.append(painter.gpa, .{ .record = record, .rect = shown_rect });
        try painter.highlight.open(painter.gpa, .{ .segment = drawn.segment, .at = over + 1, .end = over + 1, .first = 0, .is_after = true, .planes_of = drawn.planes_of, .is_mounted = painter.source.is_turned and drawn.planes_of == Highlight.none });
        try painter.highlight.append(painter.gpa, record, .{ .rect = shown_rect });
    }

    fn takeWaiting(painter: *Painter) Allocator.Error!void {
        const waiting = &painter.core.selection.room.waiting;
        for (waiting.items) |quad| try painter.highlight.append(painter.gpa, quad.record, .{ .rect = quad.rect });
        waiting.clearRetainingCapacity();
    }

    /// Puts what still waits after the last text that drew something, or where
    /// one that drew nothing stands.
    fn finish(painter: *Painter) Allocator.Error!void {
        if (painter.core.selection.room.waiting.items.len == 0) return;
        const drawn = painter.last orelse return;
        const segment = &painter.core.scene.segments.items[drawn.segment];
        const is_after = drawn.first != drawn.end or drawn.end == segment.records.items.len;
        if (is_after and drawn.end == 0) return;
        // Only paint knows on which side of the edge of a clip it stands.
        if (drawn.first == drawn.end) for (segment.clips.items) |run| {
            if (run.first == drawn.end or run.end == drawn.end) return;
        };
        try painter.highlight.open(painter.gpa, .{ .segment = drawn.segment, .at = drawn.end, .end = drawn.end, .first = 0, .is_after = is_after, .planes_of = drawn.planes_of, .is_mounted = painter.source.is_turned and drawn.planes_of == Highlight.none });
        try painter.takeWaiting();
    }

    /// `rect` of the tape where the window shows it.
    fn shown(painter: *const Painter, rect: Rect) Rect {
        return .{ .x = rect.x + painter.offset.x, .y = rect.y + painter.offset.y, .w = rect.w, .h = rect.h };
    }

    /// The inverse of `shown`.
    fn local(painter: *const Painter, rect: Rect) Rect {
        return .{ .x = rect.x - painter.offset.x, .y = rect.y - painter.offset.y, .w = rect.w, .h = rect.h };
    }

    /// How far across the lines the center of `record` stands, which the
    /// `relative` boxes around its text moved by `by`.
    fn flowOf(painter: *const Painter, record: Record, by: Point) f32 {
        return painter.source.flowPoint(.{
            .x = record.rect.x + record.rect.w / 2 + painter.offset.x - by.x,
            .y = record.rect.y + record.rect.h / 2 + painter.offset.y - by.y,
        }).y;
    }

    /// `rect` with its edges on device pixels, as those of a box are.
    fn snapped(painter: *const Painter, rect: Rect) Rect {
        const scale = painter.core.scene.scale;
        const left = @round(rect.x * scale) / scale;
        const top = @round(rect.y * scale) / scale;
        return .{ .x = left, .y = top, .w = @round((rect.x + rect.w) * scale) / scale - left, .h = @round((rect.y + rect.h) * scale) / scale - top };
    }

    fn isVisible(painter: *const Painter, rect: Rect) bool {
        const part = painter.source.shownPart(rect);
        return part.w > 0 and part.h > 0;
    }
};

/// The two ends of `rect` along a line.
fn alongOf(rect: Rect, is_vertical: bool) [2]f32 {
    return if (is_vertical) .{ rect.y, rect.y + rect.h } else .{ rect.x, rect.x + rect.w };
}

fn isAlongBefore(is_vertical: bool, a: Rect, b: Rect) bool {
    return if (is_vertical) a.y < b.y else a.x < b.x;
}

/// The part of `record`, a glyph or a quad, from `from` to `to` along its row,
/// both from where it starts, or null for none. A glyph is cut between two
/// texels of its bitmap.
fn partOf(record: Record, from: f32, to: f32, is_vertical: bool) ?Record {
    var part = record;
    const at, const len = if (is_vertical) .{ &part.rect.y, &part.rect.h } else .{ &part.rect.x, &part.rect.w };
    if (record.kind == .quad) {
        if (from >= to) return null;
        at.* += from;
        len.* = to - from;
        return part;
    }
    const source, const count = if (is_vertical) .{ &part.a[1], &part.a[3] } else .{ &part.a[0], &part.a[2] };
    const texels: f32 = @floatFromInt(count.*);
    const texel = len.* / texels;
    const first = std.math.clamp(@round(from / texel), 0, texels);
    const end = std.math.clamp(@round(to / texel), 0, texels);
    if (!(first < end)) return null;
    if (first == 0 and end == texels) return part;
    at.* += first * texel;
    len.* = (end - first) * texel;
    source.* += @as(u16, @trunc(first));
    count.* = @trunc(end - first);
    return part;
}

/// Whether `inner` lies in `outer`, but for less than half a pixel.
fn isInside(inner: Rect, outer: Rect) bool {
    return inner.x > outer.x - 0.5 and inner.y > outer.y - 0.5 and inner.x + inner.w < outer.x + outer.w + 0.5 and inner.y + inner.h < outer.y + outer.h + 0.5;
}

fn faded(color: Color, alpha: f32) Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = @round(@as(f32, @floatFromInt(color.a)) * alpha) };
}

const testing = std.testing;

test blendWithWhite {
    try testing.expectEqual(Color{ .r = 1, .g = 2, .b = 3, .a = 77 }, blendWithWhite(.{ .r = 1, .g = 2, .b = 3, .a = 77 }));
    // White stays white, and black is as dark as a wash may be.
    try testing.expectEqual(Color{ .r = 255, .g = 255, .b = 255, .a = 153 }, blendWithWhite(.rgb(0xffffff)));
    try testing.expectEqual(Color{ .r = 0, .g = 0, .b = 0, .a = 204 }, blendWithWhite(.rgb(0x000000)));
    try testing.expectEqual(Color{ .r = 170, .g = 86, .b = 85, .a = 153 }, blendWithWhite(.{ .r = 204, .g = 154, .b = 153, .a = 255 }));
}

test partOf {
    const glyph: Record = .glyph(.{ .x = 10, .y = 4, .w = 5, .h = 8 }, .{ .x = 100, .y = 200, .w = 10, .h = 16 }, 0, .rgb(0));
    const part = partOf(glyph, 1.2, 3, false).?;
    try testing.expectEqual(Rect{ .x = 11, .y = 4, .w = 2, .h = 8 }, part.rect);
    try testing.expectEqual([4]u16{ 102, 200, 4, 16 }, part.a);
    try testing.expectEqual([4]u16{ 100, 204, 10, 12 }, partOf(glyph, 2, 8, true).?.a);
    try testing.expectEqual(null, partOf(glyph, 1, 1.1, false));
    try testing.expectEqual(glyph, partOf(glyph, 0, 5, false).?);
}
