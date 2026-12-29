//! Ruby (css-ruby-1): short annotations over or under the text they read, as
//! furigana over Japanese and pinyin over Chinese. The text of a base stays on
//! the lines of its paragraph, inside an inline box as wide as the wider of the
//! two, and its annotation is laid out as an atomic inline is and stands over
//! or under that box.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const autospace = @import("../text/autospace.zig");
const block_item = @import("block_item.zig");
const element = @import("../text/element.zig");
const emphasis = @import("../text/emphasis.zig");
const geometry = @import("../geometry.zig");
const inline_layout = @import("inline.zig");
const justify = @import("../text/justify.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const typographic = @import("../text/typographic.zig");
const utf8 = @import("../edit/utf8.zig");
const white_space_trim = @import("../text/white_space_trim.zig");
const Box = inline_layout.Box;
const Content = inline_layout.Content;
const Edge = inline_layout.Edge;
const Kept = inline_layout.Kept;
const Line = inline_layout.Line;
const Lines = inline_layout.Lines;
const Shaped = inline_layout.Shaped;

/// How the ruby of a text stands.
pub const Ruby = bitpack struct(u4) {
    position: Position = .over,
    alignment: Align = .space_around,
    overhang: Overhang = .auto,

    /// Which side of its base an annotation stands on: CSS's `ruby-position`.
    pub const Position = enum(u1) { over, under };

    /// Where the room goes that a base or an annotation leaves in the wider of
    /// the two: CSS's `ruby-align`.
    pub const Align = enum(u2) { space_around, start, center, space_between };

    /// What an annotation wider than its base hangs over beside it: CSS's
    /// `ruby-overhang`, whose old value `none` is `spaces`.
    pub const Overhang = enum(u1) { auto, spaces };

    pub const initial: Ruby = .{};
};

/// The places between the characters of a base or an annotation that take room.
const Places = struct {
    count: u32 = 0,
    /// How many of them are after a space, which takes room on both sides.
    spaces: u32 = 0,
};

/// Where the room that content leaves goes.
const Room = struct {
    /// Before the content, and after it.
    start: f32 = 0,
    end: f32 = 0,
    /// At each of the places inside it.
    gap: f32 = 0,

    /// `room` for content with `places` that take room (css-ruby-1 §4.3).
    fn of(alignment: Ruby.Align, room: f32, places: Places) Room {
        const count: f32 = @floatFromInt(places.count);
        const around = room / @as(f32, @floatFromInt(places.count + places.spaces + 1));
        return switch (alignment) {
            .start => .{ .end = room },
            .center => .{ .start = room / 2, .end = room / 2 },
            .space_between => if (places.count == 0) .of(.center, room, .{}) else .{ .gap = room / count },
            .space_around => .{ .start = around / 2, .end = around / 2, .gap = if (places.count == 0) 0 else (room - around) / count },
        };
    }
};

/// A base with its annotation.
pub const Column = struct {
    /// The elements of the base, as offsets from the paragraph's element: the
    /// first, and one past the last. An empty base stands before its first.
    base: [2]u32,
    /// The annotation, as such an offset, or `none` for a base without one.
    annotation: u32 = none,
    /// Whether the base is an element of its own, whose inline box is the
    /// base's.
    is_element: bool = false,
    /// Whether the base is all of several bases.
    is_span: bool = false,
    /// Whether the annotation is the text of its base, and so shows nowhere.
    is_hidden: bool = false,
    position: Ruby.Position = .over,
    /// The level of the annotation, counted from the base out, in its segment
    /// of its ruby, which `ruby` and `segment` tell from the others.
    level: u32 = 0,
    ruby: u32,
    segment: usize,
    /// The inline box of the base, as an index into the paragraph's boxes.
    box: u32 = 0,
    /// The height of the annotation's margin box in device pixels, and how far
    /// from the base it stands, past the annotations of the levels before.
    height: f32 = 0,
    distance: f32 = 0,
    /// The width of the annotation's margin box in device pixels, and the
    /// room it adds before and after its base.
    extent: f32 = 0,
    room: [2]f32 = @splat(0),
    /// How far the emphasis marks over and under the base reach past it, in
    /// device pixels. They stand past an annotation at their side
    /// (css-text-decor-4 §3.4).
    marks: [2]f32 = @splat(0),
    /// The room its text was last spread over, and how many layouts the
    /// annotation had had then.
    width: f32 = std.math.nan(f32),
    layouts: u32 = 0,

    pub const none = std.math.maxInt(u32);

    /// Whether this annotates the base that `before` does, one level on.
    fn sharesBase(column: Column, before: Column) bool {
        return column.base[0] == before.base[0] and column.base[1] == before.base[1] and column.base[0] != column.base[1];
    }

    /// Whether element `offset` of the paragraph is in the base.
    fn holds(column: Column, offset: u32) bool {
        return column.base[0] <= offset and offset < column.base[1];
    }

    /// How far from its base the annotation reaches, with the emphasis marks of
    /// the base past it.
    fn reach(column: Column) f32 {
        return column.distance + column.height + column.marks[@backingInt(column.position)];
    }
};

/// How far what stands on a line reaches past the line's lower edge, or short
/// of it where that is negative.
pub const Below = struct {
    /// The line, counted from the first.
    line: usize = std.math.maxInt(usize),
    reach: f32 = 0,
    /// Whether an annotation reaches there.
    is_ruby: bool = false,
};

/// Finds the bases and the annotations of paragraph `declared` and pairs them,
/// into `columns` in the order of their annotations' containers, takes from
/// `cuts` the white space between the parts of a ruby that shows nowhere, and
/// notes in `unbroken` the elements whose forced breaks are spaces
/// (css-ruby-1 §2.2, §2.3).
pub noinline fn gather(gpa: Allocator, tape: *const Tape, declared: Tape.Paragraph, columns: *std.ArrayList(Column), cuts: []white_space_trim.Cut, unbroken: *std.ArrayList(Unbroken)) Allocator.Error!void {
    columns.clearRetainingCapacity();
    unbroken.clearRetainingCapacity();
    const kinds = tape.nodes.items(.kind);
    const ends = tape.nodes.items(.end);
    var walk: Walk = .{ .gpa = gpa, .tape = tape, .first = declared.node, .columns = columns, .cuts = cuts, .unbroken = unbroken };
    try walk.container(declared.node);
    // The anchor is the first element inside, and is no run.
    var n = declared.node + 2;
    while (n < ends[declared.node]) {
        if (kinds[n] == .box) switch (partOf(tape, n)) {
            .annotation, .atomic, .none => {
                n = ends[n];
                continue;
            },
            // Their container walks them.
            .annotations, .contents => {},
            .bases => try walk.misplaced(n),
            .ruby, .base, .content => try walk.container(n),
        };
        n += 1;
    }
    var count: usize = 0;
    for (columns.items) |column| {
        if (column.annotation == Column.none) {
            try unbroken.append(gpa, .{ .first = column.base[0], .end = column.base[1], .is_base = true });
            continue;
        }
        columns.items[count] = column;
        count += 1;
    }
    columns.shrinkRetainingCapacity(count);
}

/// Elements of a paragraph whose forced breaks are spaces, as offsets from the
/// paragraph's own.
pub const Unbroken = struct {
    first: u32,
    end: u32,
    /// Whether they are a base without an annotation, in which no line ends.
    is_base: bool = false,
};

/// What an element among the runs of a paragraph is to the ruby around it.
const Part = enum {
    ruby,
    /// A `ruby-base`.
    base,
    /// A `ruby-base-container`.
    bases,
    annotation,
    /// A `ruby-text-container` around annotations.
    annotations,
    /// Any other inline box.
    content,
    /// An atomic inline, which is content of the ruby too, and holds none of
    /// the paragraph's runs.
    atomic,
    contents,
    /// No box, or one out of flow.
    none,
};

fn partOf(tape: *const Tape, n: u32) Part {
    if (inline_layout.floatOf(tape, n) != .none or inline_layout.isOutOfFlow(tape, n)) return .none;
    const display = displayOf(tape, n);
    return switch (inline_layout.levelOf(tape, n)) {
        .none => .contents,
        .hidden => .none,
        .atomic => if (display == .ruby_text) .annotation else .atomic,
        .block => .atomic,
        .box => .content,
        .ruby => switch (display) {
            .ruby => .ruby,
            .ruby_base => .base,
            .ruby_base_container => .bases,
            .ruby_text_container => .annotations,
            else => .content,
        },
    };
}

fn displayOf(tape: *const Tape, n: u32) style.Display {
    const records = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, records, n, orderRareLayout) orelse return .flex;
    return records[found].display;
}

/// How many bases annotation `n` spans.
fn spanOf(tape: *const Tape, n: u32) u16 {
    const records = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, records, n, orderRareLayout) orelse return 1;
    return records[found].column_span;
}

fn orderRareLayout(n: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(n, record.node);
}

/// Whether block-level box `n` of `tape` stands in a ruby with nothing but
/// inline boxes between them, which makes it an atomic inline (css-ruby-1 §2.2,
/// css-display-3 §2.7).
pub noinline fn isInlinized(tape: *const Tape, n: u32) bool {
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (at != 0) {
        at = parents[at];
        const display = displayOf(tape, at);
        if (display == .@"inline" or display == .contents) continue;
        return display == .ruby_text or display.isInlineBox();
    }
    return false;
}

/// Gives each block-level box of `part` that `isInlinized` in `tape`, whose
/// elements from `first` it holds, the display of the atomic inline it is, since
/// the root of a part is no ruby.
pub noinline fn inlinize(part: *Tape, tape: *const Tape, first: u32) void {
    for (part.rare_layouts.items) |*record| {
        if (record.node == 0 or record.float != .none or !block_item.isBlockLevel(record.display)) continue;
        if (isInlinized(tape, first + record.node)) record.display = if (record.display == .table) .inline_table else .inline_block;
    }
}

/// Whether atomic inline `n` of `tape` is an annotation, which stands on no
/// line of its own.
pub fn isAnnotation(tape: *const Tape, n: u32) bool {
    return displayOf(tape, n) == .ruby_text;
}

/// The floats among the runs of annotation `n` of `tape`, which the lines of the
/// paragraph around the ruby place, since no block is between them (CSS 2.2
/// §9.5).
pub fn floatsOf(tape: *const Tape, n: u32) FloatIterator {
    return .{ .tape = tape, .next_node = n + 1, .end = tape.nodes.items(.end)[n] };
}

pub const FloatIterator = struct {
    tape: *const Tape,
    next_node: u32,
    end: u32,

    pub fn next(it: *FloatIterator) ?u32 {
        const kinds = it.tape.nodes.items(.kind);
        const ends = it.tape.nodes.items(.end);
        while (it.next_node < it.end) {
            const n = it.next_node;
            it.next_node += 1;
            if (kinds[n] != .box) continue;
            const is_float = inline_layout.floatOf(it.tape, n) != .none;
            // Any other block container keeps its own floats.
            if (is_float or inline_layout.isOutOfFlow(it.tape, n) or (inline_layout.isWhole(it.tape, n) and !isAnnotation(it.tape, n))) it.next_node = ends[n];
            if (is_float) return n;
        }
        return null;
    }
};

/// Has `part`, a copy of annotation `n` of `tape`, lay out none of the floats
/// that the paragraph around the ruby places.
pub noinline fn dropFloats(part: *Tape, tape: *const Tape, n: u32) void {
    var floats = floatsOf(tape, n);
    while (floats.next()) |float| {
        const found = std.sort.binarySearch(Tape.RareLayout, part.rare_layouts.items, float - n, orderRareLayout).?;
        part.rare_layouts.items[found].float = .none;
        part.rare_layouts.items[found].display = .none;
    }
}

/// Hands `sink` what each box of paragraph `declared` is to a ruby, which says
/// what the paragraph's content is built of.
pub noinline fn visitInputs(tape: *const Tape, declared: Tape.Paragraph, sink: anytype) @TypeOf(sink.*).Error!void {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    for (declared.node..nodes.items(.end)[declared.node]) |n| {
        if (kinds[n] == .box) try sink.update(&.{@backingInt(displayOf(tape, @intCast(n)))});
    }
}

/// The walk over the children of one container, a ruby or an inline box whose
/// misplaced parts make a ruby of their own.
const Walk = struct {
    gpa: Allocator,
    tape: *const Tape,
    first: u32,
    columns: *std.ArrayList(Column),
    cuts: []white_space_trim.Cut,
    unbroken: *std.ArrayList(Unbroken),
    is_ruby: bool = false,
    /// Whether the walk is inside a `ruby-base-container`, which holds bases
    /// alone.
    is_in_bases: bool = false,
    /// The first base of the segment, as an index into `columns`, and the first
    /// one that this level has no annotation for yet.
    segment: usize = 0,
    unpaired: usize = 0,
    level: u32 = 0,
    /// The first element of the content being walked.
    ruby: u32 = 0,
    /// The texts and inline boxes since the last part of the ruby: the first of
    /// them, and whether they are white space alone.
    run: ?u32 = null,
    is_blank: bool = true,
    /// The first of them that is no white space, and one past the last.
    shown: [2]u32 = undefined,
    before: Neighbor = .none,

    /// What stands beside white space.
    const Neighbor = enum { none, content, base, bases, annotation };

    fn container(walk: *Walk, n: u32) Allocator.Error!void {
        const end = walk.tape.nodes.items(.end)[n];
        const display = displayOf(walk.tape, n);
        walk.is_ruby = display == .ruby;
        if (display == .ruby or display == .ruby_base or display == .ruby_text) try walk.keepWhole(n, end);
        // The anchor of a paragraph is no run.
        try walk.content(n + @as(u32, if (n == walk.first) 2 else 1), end);
    }

    /// Walks the elements from `from` up to `end`, all the content of a ruby or
    /// of an inline box.
    fn content(walk: *Walk, from: u32, end: u32) Allocator.Error!void {
        walk.ruby = from - walk.first;
        walk.startSegment();
        walk.run = null;
        walk.before = .none;
        try walk.children(from, end);
        try walk.endRun(end, .none);
    }

    /// Walks the runs of `ruby-base-container` `n` that hold an annotation,
    /// each a base with a ruby of its own inside.
    fn misplaced(walk: *Walk, n: u32) Allocator.Error!void {
        const ends = walk.tape.nodes.items(.end);
        const kinds = walk.tape.nodes.items(.kind);
        walk.is_ruby = false;
        var run: ?u32 = null;
        var has_annotation = false;
        var c = n + 1;
        while (c < ends[n]) : (c = ends[c]) switch (if (kinds[c] == .box) partOf(walk.tape, c) else .content) {
            .none => {},
            .base => {
                if (has_annotation) try walk.content(run.?, c);
                run = null;
                has_annotation = false;
            },
            else => |part| {
                run = run orelse c;
                has_annotation = has_annotation or part == .annotation or part == .annotations;
            },
        };
        if (has_annotation) try walk.content(run.?, c);
    }

    fn children(walk: *Walk, from: u32, end: u32) Allocator.Error!void {
        const ends = walk.tape.nodes.items(.end);
        const kinds = walk.tape.nodes.items(.kind);
        var n = from;
        while (n < end) : (n = ends[n]) switch (kinds[n]) {
            .text => {
                const run = walk.tape.texts.items[walk.tape.nodes.items(.payload)[n]];
                walk.append(n, std.mem.findNone(u8, walk.tape.textBytes(run), &std.ascii.whitespace) == null);
            },
            .icon, .slot => walk.append(n, false),
            .box => switch (partOf(walk.tape, n)) {
                .none => {},
                .contents => try walk.children(n + 1, ends[n]),
                .content, .atomic, .ruby => walk.append(n, false),
                .base => {
                    try walk.endRun(n, .base);
                    try walk.appendBase(n, ends[n], true);
                },
                .bases => {
                    try walk.endRun(n, .base);
                    try walk.keepWhole(n, ends[n]);
                    walk.startSegment();
                    walk.before = .none;
                    walk.is_in_bases = true;
                    try walk.children(n + 1, ends[n]);
                    try walk.endRun(ends[n], .none);
                    walk.is_in_bases = false;
                    walk.before = .bases;
                },
                .annotation, .annotations => |part| {
                    if (walk.is_in_bases) {
                        walk.append(n, false);
                        continue;
                    }
                    try walk.endRun(n, .annotation);
                    walk.before = .annotation;
                    if (part == .annotation) {
                        try walk.annotate(n);
                        continue;
                    }
                    // Each container is a level of its own.
                    walk.startLevel();
                    try walk.children(n + 1, ends[n]);
                    try walk.endRun(ends[n], .annotation);
                    walk.startLevel();
                },
            },
        };
    }

    fn append(walk: *Walk, n: u32, is_blank: bool) void {
        if (walk.run == null) {
            walk.run = n;
            walk.is_blank = true;
        }
        if (is_blank) return;
        if (walk.is_blank) walk.shown[0] = n;
        walk.shown[1] = walk.tape.nodes.items(.end)[n];
        walk.is_blank = false;
    }

    /// Ends the texts and inline boxes before element `end`, which `after`
    /// follows: a base with no element of its own in a ruby, and white space
    /// that shows only between two bases or two segments.
    fn endRun(walk: *Walk, end: u32, after: Neighbor) Allocator.Error!void {
        const run = walk.run orelse return;
        walk.run = null;
        if (!walk.is_blank) {
            if (walk.is_ruby or walk.is_in_bases) {
                if (walk.before == .none) walk.cut(run, walk.shown[0]);
                if (after == .none) walk.cut(walk.shown[1], end);
            }
            if (walk.is_ruby or walk.is_in_bases) return walk.appendBase(run, end, false);
            walk.before = .content;
            walk.startSegment();
            return;
        }
        const is_shown = switch (walk.before) {
            .none => !walk.is_ruby or after == .none,
            .content => true,
            .base, .bases, .annotation => after == .base or (!walk.is_ruby and after == .none),
        };
        if (is_shown) {
            if (after == .base and (walk.before == .base or walk.before == .bases)) try walk.keepWhole(run, end);
            return;
        }
        walk.cut(run, end);
    }

    /// Shows nothing of the texts from element `first` up to `end`.
    fn cut(walk: *Walk, first: u32, end: u32) void {
        const start = std.sort.lowerBound(white_space_trim.Cut, walk.cuts, first, orderCut);
        for (walk.cuts[start..]) |*each| {
            if (each.node >= end) break;
            each.end = each.start;
        }
    }

    /// Makes each forced break from element `first` up to `end` a space.
    fn keepWhole(walk: *Walk, first: u32, end: u32) Allocator.Error!void {
        try walk.unbroken.append(walk.gpa, .{ .first = first - walk.first, .end = end - walk.first });
    }

    fn startSegment(walk: *Walk) void {
        walk.segment = walk.columns.items.len;
        walk.unpaired = walk.segment;
        walk.level = 0;
    }

    fn startLevel(walk: *Walk) void {
        if (walk.unpaired == walk.segment) return;
        walk.unpaired = walk.segment;
        walk.level += 1;
    }

    fn appendBase(walk: *Walk, first: u32, end: u32, is_element: bool) Allocator.Error!void {
        if (walk.before == .annotation or walk.before == .bases) walk.startSegment();
        walk.before = .base;
        var column = walk.columnOf(first - walk.first, end - walk.first, Column.none);
        column.is_element = is_element;
        try walk.columns.append(walk.gpa, column);
    }

    fn columnOf(walk: *const Walk, first: u32, end: u32, annotation: u32) Column {
        return .{ .base = .{ first, end }, .annotation = annotation, .level = walk.level, .ruby = walk.ruby, .segment = walk.segment };
    }

    /// Pairs annotation `n` with the next bases of the segment, as many as it
    /// spans, or with an empty one after the last (css-ruby-1 §2.3).
    fn annotate(walk: *Walk, n: u32) Allocator.Error!void {
        const annotation = n - walk.first;
        const columns = walk.columns;
        var at = walk.unpaired;
        while (at < columns.items.len and columns.items[at].is_span) at += 1;
        if (at == columns.items.len) {
            try columns.append(walk.gpa, walk.columnOf(annotation, annotation, annotation));
            walk.unpaired = columns.items.len;
            return;
        }
        const base = columns.items[at];
        var end = walk.endOfBase(at);
        if (end < columns.items.len) {
            const span = spanOf(walk.tape, n);
            var count: u32 = 1;
            while (count < span and end < columns.items.len) : (count += 1) end = walk.endOfBase(end);
            if (count > 1) {
                var column = walk.columnOf(base.base[0], columns.items[end - 1].base[1], annotation);
                column.is_span = true;
                // Its box is around theirs.
                try columns.insert(walk.gpa, at, column);
                walk.unpaired = end + 1;
                return;
            }
        }
        walk.unpaired = end;
        if (base.annotation == Column.none) {
            columns.items[at].annotation = annotation;
            columns.items[at].level = walk.level;
            return;
        }
        var column = walk.columnOf(base.base[0], base.base[1], annotation);
        column.is_element = base.is_element;
        try columns.insert(walk.gpa, end, column);
        walk.unpaired += 1;
    }

    /// One past the columns of the base of column `at`, which stand together,
    /// the first level first.
    fn endOfBase(walk: *const Walk, at: usize) usize {
        const columns = walk.columns.items;
        var end = at + 1;
        while (end < columns.len and columns[end].sharesBase(columns[at])) end += 1;
        return end;
    }
};

fn orderCut(node: u32, each: white_space_trim.Cut) std.math.Order {
    return std.math.order(node, each.node);
}

/// Makes a space of each forced break in the elements `unbroken` of a
/// paragraph, whose units stand (css-ruby-1 §2.2).
pub fn dropForcedBreaks(shaped: *Shaped, unbroken: []const Unbroken) void {
    for (unbroken) |range| {
        const bytes = shaped.text.items[offsetOf(shaped, range.first)..offsetOf(shaped, range.end)];
        std.mem.replaceScalar(u8, bytes, '\n', ' ');
    }
}

/// Takes the places a line may end inside the bases of `unbroken`, which have no
/// annotation. The paragraph is shaped.
pub fn holdBases(shaped: *Shaped, unbroken: []const Unbroken) void {
    for (unbroken) |range| {
        if (!range.is_base) continue;
        const units = shaped.units.items;
        const first = std.sort.partitionPoint(inline_layout.Unit, units, range.first, startsBefore);
        const end = std.sort.partitionPoint(inline_layout.Unit, units, range.end, startsBefore);
        if (first < end) dropBreaks(shaped, units[first].first, units[end - 1].end);
    }
}

/// Puts an inline box around each base of `kept` that is no element of its own,
/// and notes the box of every base. The units and the edges of the paragraph
/// stand, and shaping is to come. The new boxes have the element of the
/// paragraph's anchor, which has no box of its own.
pub noinline fn wrapBases(gpa: Allocator, tape: *const Tape, declared: Tape.Paragraph, kept: *Kept, edges: *std.ArrayList(Edge)) Allocator.Error!void {
    const shaped = &kept.shaped;
    const boxes = &shaped.boxes;
    const columns = kept.lines.rubies.items;
    // Last first, since the columns of a ruby inside a base come after it.
    var c = columns.len;
    while (c > 0) {
        c -= 1;
        const column = &columns[c];
        // The first of those that share a base makes its box.
        if (c > 0 and column.sharesBase(columns[c - 1])) continue;
        const first, const end = column.base;
        const index: u32 = for (boxes.items[1..], 1..) |box, b| {
            if (box.element >= first) break @intCast(b);
        } else @intCast(boxes.items.len);
        column.box = index;
        if (column.is_element) continue;
        for (columns[c + 1 ..]) |*later| later.box += @intFromBool(later.box >= index);
        const parent = boxAround(tape, declared.node, boxes.items[0..index], column.base);
        var made = boxes.items[parent];
        made.element = first;
        made.parent = parent;
        made.vertical_align = .baseline;
        made.padding = .{};
        made.margin_left = 0;
        made.margin_right = 0;
        try boxes.insert(gpa, index, made);
        for (boxes.items[index + 1 ..]) |*box| {
            if (box.parent >= index) box.parent += 1 else if (box.parent == parent and box.element < end) box.parent = index;
        }
        for (shaped.units.items) |*unit| {
            if (unit.box >= index) unit.box += 1 else if (unit.box == parent and unit.element >= first and unit.element < end) unit.box = index;
        }
        for (edges.items) |*edge| edge.box += @intFromBool(edge.box >= index);
        const start = edgeAt(boxes.items, edges.items, 0, first, index);
        try edges.insert(gpa, start, .{ .offset = offsetOf(shaped, first), .box = index, .is_start = true });
        try edges.insert(gpa, edgeAt(boxes.items, edges.items, start + 1, end, index), .{ .offset = offsetOf(shaped, end), .box = index, .is_start = false });
    }
    for (columns, 0..) |*column, i| {
        if (i > 0 and column.sharesBase(columns[i - 1])) column.box = columns[i - 1].box;
        if (!column.is_element) boxes.items[column.box].element = 1;
    }
}

/// The innermost of `boxes`, those of the paragraph at `paragraph` before
/// `base`, that is around it. The empty base of an annotation stands in no
/// container of annotations.
fn boxAround(tape: *const Tape, paragraph: u32, boxes: []const Box, base: [2]u32) u32 {
    const parents = tape.nodes.items(.parent);
    var at = parents[paragraph + base[0]];
    while (at > paragraph) : (at = parents[at]) {
        if (base[0] == base[1] and displayOf(tape, at) == .ruby_text_container) continue;
        for (boxes[1..], 1..) |box, b| if (box.element == at - paragraph) return @intCast(b);
    }
    return 0;
}

/// Where the text of the elements from `offset` on starts.
fn offsetOf(shaped: *const Shaped, offset: u32) u32 {
    const units = shaped.units.items;
    const at = std.sort.partitionPoint(inline_layout.Unit, units, offset, startsBefore);
    return if (at < units.len) units[at].text_start else @intCast(shaped.text.items.len);
}

fn startsBefore(offset: u32, unit: inline_layout.Unit) bool {
    return unit.element < offset;
}

/// Where among `edges`, from `from` on, an edge of box `index` goes that stands
/// before element `offset`: before the starts of the boxes from there on, and
/// before the ends of those around it.
fn edgeAt(boxes: []const Box, edges: []const Edge, from: usize, offset: u32, index: u32) usize {
    for (edges[from..], from..) |edge, e| {
        const is_after = if (edge.is_start)
            edge.box > index and boxes[edge.box].element >= offset
        else
            inline_layout.isAround(boxes, edge.box, boxes[index].parent);
        if (is_after) return e;
    }
    return edges.len;
}

/// Makes each base of paragraph `p` as wide as its annotation where that is
/// wider, spreading its text by its `ruby-align` (css-ruby-1 §4.3), takes from
/// it the places a line may end, and notes what its lines need. The paragraph
/// is shaped, and its glyphs stand on one long line.
pub noinline fn widenBases(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32) Allocator.Error!void {
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const shaped = &kept.shaped;
    const columns = kept.lines.rubies.items;
    var has_room = false;
    // Those inside a base first, which its width counts.
    var c = columns.len;
    while (c > 0) {
        c -= 1;
        const column = &columns[c];
        const box = &shaped.boxes.items[column.box];
        const size = sizeOf(paragraphs, declared, kept, column);
        column.extent = size.w;
        const look = lookOfBase(tape, paragraphs, declared, shaped, column.*);
        column.position = look.position;
        column.height = size.h;
        dropBreaks(shaped, box.first, box.end);
        const width = size.w - (box.end_x - box.start_x);
        column.room = @splat(0);
        if (width > 0) {
            // Bases that an annotation spans stay together.
            const room: Room = .of(if (column.is_span) .start else look.alignment, width, placesIn(shaped, box.first, box.end));
            if (room.gap != 0) for (box.first..@max(box.end, box.first + 1) - 1) |g| {
                if (isPlace(shaped, g)) shaped.advanceGlyph(@intCast(g), shaped.glyphs.items[g].advance + room.gap);
            };
            pad(shaped, column.box, room.start, room.end);
            // With `space-between` an annotation keeps to its base, as in
            // Chrome.
            if (!column.is_span and look.alignment != .space_between) {
                column.room = .{ room.start, room.end };
                has_room = true;
            }
        }
        const start = if (box.first < shaped.glyphs.items.len) shaped.glyphs.items[box.first].cluster else 0;
        const shown = kept.lines.fitsOf().boxAt(start, column.box, box.*);
        try shaped.fallbacks.append(paragraphs.gpa, .{ .first = box.first, .end = box.end, .box = column.box, .bounds = .{ -shown.ascent, shown.descent } });
    }
    stackLevels(columns);
    if (has_room) try hangOver(tape, paragraphs, p);
}

/// Has the annotations wider than their bases hang over the text beside them
/// (css-ruby-1 §5.1), whose room comes off the gap between the two, so that a
/// line that ends there keeps it. A ruby inside a base hangs over nothing, nor
/// does the annotation of a base that shows no character or that another
/// annotation spans.
noinline fn hangOver(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32) Allocator.Error!void {
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const shaped = &kept.shaped;
    const columns = kept.lines.rubies.items;
    for (shaped.tabs.items) |tab| shaped.advanceGlyph(tab.glyph, 0);
    var beside: Beside = .{ .tape = tape, .declared = declared, .shaped = shaped };
    var first: usize = 0;
    while (first < columns.len) {
        const column = columns[first];
        const box = shaped.boxes.items[column.box];
        var widest = first;
        var room: @Vector(2, f32) = column.room;
        var next = first + 1;
        while (next < columns.len and (columns[next].is_span or columns[next].base[0] < column.base[1])) : (next += 1) {
            if (!columns[next].sharesBase(column)) continue;
            room += columns[next].room;
            if (columns[next].extent > columns[widest].extent) widest = next;
        }
        defer first = next;
        beside.from = beside.to;
        beside.to = box.first;
        defer beside.to = @max(beside.to, box.end);
        const hung = beside.hung;
        beside.hung = 0;
        if (@reduce(.Max, room) <= 0 or isBlank(shaped, box) or isSpanned(columns, column)) continue;
        const annotation = paragraphs.paragraphOfNode(declared.node + columns[widest].annotation) orelse continue;

        const look = lookOfBase(tape, paragraphs, declared, shaped, column);
        beside.look = look;
        const unit = shaped.units.items[shaped.owners.items[box.first]];
        beside.size = if (unit.is_atomic) text.GlyphKey.sizeFromPixels(tape.texts.items[declared.anchor].size * shaped.scale) else unit.size;
        const most: @Vector(2, f32) = switch (look.overhang) {
            // Chrome's half an em of the annotation.
            .auto => @splat(tape.texts.items[paragraphs.declared.items[annotation].anchor].size * shaped.scale / 2),
            .spaces => room,
        };
        const limit = @min(room, most);

        const start = @min(limit[0], beside.roomBefore(hung));
        if (start > 0 and !autospace.hasSpaceAt(kept.lines.gaps.items, box.first)) {
            try autospace.widen(paragraphs.gpa, &kept.lines.gaps, box.first, -start, true);
            close(shaped, column.box, box.first, start);
        }
        beside.from = box.end;
        beside.to = for (columns[next..]) |after| {
            if (!after.is_span) break shaped.boxes.items[after.box].first;
        } else @intCast(shaped.glyphs.items.len);
        const end = @min(limit[1], beside.roomAfter());
        beside.to = box.end;
        if (end > 0) {
            try autospace.widen(paragraphs.gpa, &kept.lines.gaps, box.end, -end, false);
            close(shaped, column.box, box.end, end);
            beside.hung = end;
        }
    }
}

/// Whether `box` holds no character that shows.
fn isBlank(shaped: *const Shaped, box: Box) bool {
    for (shaped.glyphs.items[box.first..box.end], shaped.owners.items[box.first..box.end]) |glyph, owner| {
        if (shaped.units.items[owner].is_atomic) return false;
        switch (uucode.get(.general_category, utf8.decodeFirst(shaped.text.items[glyph.cluster..]).value)) {
            .separator_space, .other_control, .other_format => {},
            else => return false,
        }
    }
    return true;
}

/// Whether an annotation spans the base of `column` with others.
fn isSpanned(columns: []const Column, column: Column) bool {
    for (columns) |other| if (other.is_span and other.holds(column.base[0])) return true;
    return false;
}

/// Moves what stands from glyph `glyph` on, which starts or follows the base of
/// box `base`, `room` device pixels back.
fn close(shaped: *Shaped, base: u32, glyph: u32, room: f32) void {
    for (shaped.glyphs.items[glyph..]) |*each| each.x -= room;
    for (shaped.breaks.items) |*b| {
        if (b.glyph < glyph) continue;
        b.x -= room;
        if (b.glyph > glyph) b.content_end -= room;
    }
    const is_after = shaped.boxes.items[base].end == glyph;
    for (shaped.boxes.items, 0..) |*box, b| {
        // One that ends in the base with no glyph stays with it.
        if (is_after and (b == base or inline_layout.isAround(shaped.boxes.items, base, @intCast(b)))) continue;
        if (box.first >= glyph) box.start_x -= room;
        if (box.end > glyph or box.first >= glyph) box.end_x -= room;
    }
}

/// The text beside a base, over which its annotation may hang.
const Beside = struct {
    tape: *const Tape,
    declared: Tape.Paragraph,
    shaped: *Shaped,
    /// How the ruby of the base stands, and the size of its font.
    look: Ruby = .initial,
    size: u32 = 0,
    /// The glyphs between the base and the next one on that side.
    from: u32 = 0,
    to: u32 = 0,
    /// How far the annotation before hangs over them.
    hung: f32 = 0,
    /// The first tab that has no advance yet.
    next_tab: usize = 0,

    /// How far an annotation may hang over the text before its base, where the
    /// annotation before hangs `hung` over it.
    fn roomBefore(beside: *Beside, hung: f32) f32 {
        const shaped = beside.shaped;
        const glyphs = shaped.glyphs.items;
        for (shaped.breaks.items) |b| if (b.mandatory and b.glyph > beside.from and b.glyph <= beside.to) {
            beside.from = b.glyph;
        };
        if (beside.from == beside.to or !beside.takes(beside.to - 1)) return 0;
        beside.settleTabs(beside.to);
        var sum: f32 = 0;
        var g = beside.to;
        if (beside.look.overhang == .auto) {
            const first = @max(beside.from, shaped.units.items[shaped.owners.items[g - 1]].first);
            while (g > first and !beside.isTab(g - 1)) : (g -= 1) sum += glyphs[g - 1].advance;
            return sum / 2;
        }
        while (g > beside.from and beside.isSpace(g - 1)) : (g -= 1) sum += glyphs[g - 1].advance;
        if (g == beside.from) return sum - hung;
        // The annotation before may hang over the other side of a narrow dot.
        var all = sum - hung;
        for (glyphs[beside.from..g]) |glyph| all += glyph.advance;
        return @min(all, sum + beside.blankOf(g - 1)[1]);
    }

    /// How far an annotation may hang over the text after its base.
    fn roomAfter(beside: *Beside) f32 {
        const shaped = beside.shaped;
        for (shaped.breaks.items) |b| if (b.mandatory and b.glyph >= beside.from) {
            beside.to = @min(beside.to, b.glyph);
            break;
        };
        if (beside.from == beside.to or !beside.takes(beside.from)) return 0;
        var sum: f32 = 0;
        var g = beside.from;
        if (beside.look.overhang == .auto) {
            const end = @min(beside.to, shaped.units.items[shaped.owners.items[g]].end);
            while (g < end and !beside.isTab(g)) : (g += 1) sum += shaped.glyphs.items[g].advance;
            return sum / 2;
        }
        while (g < beside.to and beside.isSpace(g)) : (g += 1) {
            beside.settleTabs(g + 1);
            sum += shaped.glyphs.items[g].advance;
        }
        return if (g < beside.to) sum + beside.blankOf(g)[0] else sum;
    }

    /// Whether glyph `g`, the nearest to the base, is of a text that an
    /// annotation may hang over: one in no larger a font than the base, with no
    /// emphasis marks on the annotation's side, as in Chrome.
    fn takes(beside: *const Beside, g: u32) bool {
        if (beside.isTab(g)) return beside.look.overhang == .spaces;
        const unit = beside.shaped.units.items[beside.shaped.owners.items[g]];
        if (unit.is_atomic or unit.size > beside.size) return false;
        const id = element.spacingOfUnit(beside.tape, beside.declared, beside.shaped, unit);
        if (id == .none) return true;
        const marks = emphasis.ofSpacing(beside.tape.spacings.?.get(id)) orelse return true;
        return marks.position.side.ofRuby() != beside.look.position;
    }

    fn isTab(beside: *const Beside, g: u32) bool {
        return beside.shaped.text.items[beside.shaped.glyphs.items[g].cluster] == '\t';
    }

    fn characterOf(beside: *const Beside, g: u32) u21 {
        return utf8.decodeFirst(beside.shaped.text.items[beside.shaped.glyphs.items[g].cluster..]).value;
    }

    /// Whether glyph `g` is a space of §5.1.
    fn isSpace(beside: *const Beside, g: u32) bool {
        return beside.isTab(g) or uucode.get(.general_category, beside.characterOf(g)) == .separator_space;
    }

    /// The parts of the punctuation at glyph `g` that §5.1 counts as spaces, at
    /// its start and at its end: half of an opening or a closing mark as wide as
    /// its font, and a quarter on both sides of a middle dot.
    fn blankOf(beside: *const Beside, g: u32) [2]f32 {
        const glyph = beside.shaped.glyphs.items[g];
        const unit = beside.shaped.units.items[beside.shaped.owners.items[g]];
        if (unit.is_atomic) return @splat(0);
        const em = @as(f32, @floatFromInt(unit.size)) / 64;
        const char = beside.characterOf(g);
        switch (char) {
            // A narrow one counts as wide as the font, as in browsers.
            0x00b7, 0x2027, 0x30fb, 0xff1a, 0xff1b => return @splat(@min(@max(em, glyph.advance) / 4, glyph.advance)),
            else => {},
        }
        // Chrome's test for a full-width mark.
        if (glyph.advance <= 0.9 * em) return @splat(0);
        return switch (char) {
            0x3001, 0x3002, 0xff0c, 0xff0e => .{ 0, glyph.advance / 2 },
            else => switch (uucode.get(.general_category, char)) {
                .punctuation_open, .punctuation_initial_quote => .{ glyph.advance / 2, 0 },
                .punctuation_close, .punctuation_final_quote => .{ 0, glyph.advance / 2 },
                else => @splat(0),
            },
        };
    }

    /// Advances each tab before glyph `end` to its stop on the line that the
    /// last forced break before it starts.
    fn settleTabs(beside: *Beside, end: u32) void {
        const shaped = beside.shaped;
        while (beside.next_tab < shaped.tabs.items.len) : (beside.next_tab += 1) {
            const tab = shaped.tabs.items[beside.next_tab];
            if (tab.glyph >= end) return;
            var start: f32 = 0;
            for (shaped.breaks.items) |b| if (b.mandatory and b.glyph <= tab.glyph) {
                start = b.x;
            };
            shaped.advanceGlyph(tab.glyph, tab.advanceFrom(shaped.glyphs.items[tab.glyph].x - start));
        }
    }
};

/// The size in device pixels of the margin box of the annotation of `column` in
/// paragraph `kept`, or none where the annotation is the text of its base and
/// hides (css-ruby-1 §2.5).
fn sizeOf(paragraphs: *const inline_layout.Scratch, declared: Tape.Paragraph, kept: *const Kept, column: *Column) geometry.Size {
    const shaped = &kept.shaped;
    if (column.annotation - 1 >= kept.sizes.items.len) return .{};
    const size = kept.sizes.items[column.annotation - 1];
    const whole: geometry.Size = .{ .w = size.w * shaped.scale, .h = size.h * shaped.scale };
    const inner = &paragraphs.kept.items[paragraphs.paragraphOfNode(declared.node + column.annotation) orelse return whole];
    const base = shaped.text.items[offsetOf(shaped, column.base[0])..offsetOf(shaped, column.base[1])];
    // An atomic inline is no text, and has the same character as another.
    column.is_hidden = base.len != 0 and inner.atomics.items.len == 0 and std.mem.eql(u8, inner.shaped.text.items, base);
    return if (column.is_hidden) .{} else whole;
}

/// Stacks the annotations of each segment of `columns` outward by their levels,
/// past those of the rubies inside its bases.
fn stackLevels(columns: []Column) void {
    var end = columns.len;
    while (end > 0) {
        const last = columns[end - 1];
        var start = end - 1;
        while (start > 0 and columns[start - 1].ruby == last.ruby and columns[start - 1].segment == last.segment) start -= 1;
        const segment = columns[start..end];
        // What the annotations over and under the bases reach so far.
        var reach: [2]f32 = @splat(0);
        const bases_end = last.base[1];
        for (columns[end..]) |inner| {
            if (inner.ruby == last.ruby) continue;
            if (inner.base[0] >= bases_end) break;
            if (inner.base[0] < segment[0].base[0]) continue;
            const side = &reach[@backingInt(inner.position)];
            side.* = @max(side.*, inner.distance + inner.height);
        }
        var level: u32 = 0;
        var is_done = false;
        while (!is_done) : (level += 1) {
            is_done = true;
            const before = reach;
            for (segment) |*column| {
                if (column.level > level) is_done = false;
                if (column.level != level) continue;
                const side = @backingInt(column.position);
                column.distance = before[side];
                reach[side] = @max(reach[side], column.distance + column.height);
            }
        }
        end = start;
    }
}

/// How the ruby of the base of `column` stands, as the first text in the base
/// inherits it, or that of its annotation where the base is empty.
fn lookOfBase(tape: *const Tape, paragraphs: *const inline_layout.Scratch, declared: Tape.Paragraph, shaped: *const Shaped, column: Column) Ruby {
    const spacings = tape.spacings orelse return .initial;
    const units = shaped.units.items;
    const at = std.sort.partitionPoint(inline_layout.Unit, units, column.base[0], startsBefore);
    if (at < units.len and units[at].element < column.base[1]) {
        if (units[at].pseudo != .none) return typographic.spacingOf(tape, declared, paragraphs.firstsOf(declared.node).?, units[at]).ruby;
        const id = element.spacingOfUnit(tape, declared, shaped, units[at]);
        return if (id == .none) .initial else spacings.get(id).ruby;
    }
    return lookInside(tape, declared.node + column.annotation);
}

/// How the ruby of the first text inside element `n` stands.
fn lookInside(tape: *const Tape, n: u32) Ruby {
    const spacings = tape.spacings orelse return .initial;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    for (n..nodes.items(.end)[n]) |at| {
        if (kinds[at] != .text) continue;
        const id = tape.texts.items[nodes.items(.payload)[at]].spacing;
        return if (id == .none) .initial else spacings.get(id).ruby;
    }
    return .initial;
}

/// The places between the glyphs from `first` up to `end` that take room.
fn placesIn(shaped: *const Shaped, first: u32, end: u32) Places {
    var places: Places = .{};
    for (first..@max(end, first + 1) - 1) |g| {
        if (!isPlace(shaped, g)) continue;
        places.count += 1;
        places.spaces += @intFromBool(inline_layout.startsSeparator(shaped.text.items, shaped.glyphs.items[g].cluster));
    }
    return places;
}

/// Whether room goes after glyph `g` of a base, as `text-justify: auto` has it.
fn isPlace(shaped: *const Shaped, g: usize) bool {
    const glyphs = shaped.glyphs.items;
    return justify.opens(shaped.text.items, glyphs[g].cluster, glyphs[g + 1].cluster, .ideographs, .ideographs);
}

/// Takes from `shaped` the places a line may end between the glyphs from `first`
/// up to `end`, but for forced breaks.
fn dropBreaks(shaped: *Shaped, first: u32, end: u32) void {
    const breaks = &shaped.breaks;
    var count: usize = 0;
    for (breaks.items) |b| {
        if (!b.mandatory and b.glyph > first and b.glyph < end) continue;
        breaks.items[count] = b;
        count += 1;
    }
    breaks.shrinkRetainingCapacity(count);
}

/// Adds `start` and `end` device pixels to the padding of box `index` on the
/// sides it starts and ends on, and moves what follows on the long line.
fn pad(shaped: *Shaped, index: u32, start: f32, end: f32) void {
    const box = shaped.boxes.items[index];
    const both = start + end;
    // The forced break after a box with no glyph, of those at its place.
    var breaks_before: usize = for (shaped.fallbacks.items) |fallback| {
        if (fallback.is_break and fallback.box == index and box.first == box.end) break fallback.breaks_before;
    } else shaped.breaks.items.len;
    for (shaped.glyphs.items[box.first..], box.first..) |*glyph, g| glyph.x += if (g < box.end) start else both;
    const breaks = shaped.breaks.items;
    for (breaks, 0..) |*b, i| {
        // A line that ends at an empty box leaves it to the next one, but for
        // the last line.
        var is_after = b.glyph >= box.end and (b.glyph > box.first or i + 1 == breaks.len);
        if (b.mandatory and b.glyph == box.first) {
            is_after = is_after or breaks_before == 0;
            breaks_before -|= 1;
        }
        if (!is_after and b.glyph <= box.first) continue;
        b.x += if (is_after) both else start;
        b.content_end = if (is_after) @max(b.content_end, box.end_x) + both else b.content_end + start;
    }
    for (shaped.boxes.items, 0..) |*other, b| {
        if (b == index) {
            other.end_x += both;
        } else if (inline_layout.isAround(shaped.boxes.items, @intCast(b), index)) {
            other.end_x += both;
        } else if (inline_layout.isAround(shaped.boxes.items, index, @intCast(b))) {
            other.start_x += start;
            other.end_x += start;
        } else if (b > index) {
            other.start_x += both;
            other.end_x += both;
        }
    }
    const padding = &shaped.boxes.items[index].padding;
    switch (box.direction) {
        .left_to_right => {
            padding.left += start;
            padding.right += end;
        },
        .right_to_left => {
            padding.right += start;
            padding.left += end;
        },
    }
}

/// The side of a base where the line before is: the over side, unless the
/// ascenders of `lines` point to the block's end.
fn startSide(lines: *const Lines) Ruby.Position {
    return if (lines.is_flipped) .under else .over;
}

/// Grows `line` of `lines`, which comes after `count` others and stands as the
/// boxes on it leave it, by what the annotations on it and those of the line
/// before reach past the free room of both lines (css-ruby-1 §3.4).
pub noinline fn makeRoom(lines: *Lines, content: Content, line: *Line, count: usize) void {
    const high = -line.baseline;
    const low = high + line.height;
    var top = std.math.inf(f32);
    var bottom = -std.math.inf(f32);
    for (content.units, content.boxes.len..) |unit, at| {
        if (unit.float != .none or unit.first >= line.end or unit.end <= line.first) continue;
        const shift = lines.shiftOf(if (unit.is_atomic) at else unit.box);
        top = @min(top, shift - unit.ascent);
        bottom = @max(bottom, shift + if (unit.is_atomic) unit.height - unit.ascent else unit.descent);
    }
    // Text of a fallback font under `line-height: normal` is as tall as its line.
    for (content.fallbacks) |fallback| {
        if (fallback.is_break or fallback.first >= line.end or fallback.end <= line.first) continue;
        const shift = lines.shiftOf(fallback.box);
        top = @min(top, shift + fallback.bounds[0]);
        bottom = @max(bottom, shift + fallback.bounds[1]);
    }
    // How far each side reaches past the line's edge. Text of a small line
    // height alone may, and its lines then overlap.
    var reaches: [2]f32 = if (std.math.isInf(top)) @splat(0) else .{ @min(high - top, 0), @min(bottom - low, 0) };
    var has_ruby: [2]bool = @splat(false);
    for (lines.rubies.items) |column| {
        const box = content.boxes[column.box];
        if (!lines.is_present.items[column.box] or box.first < line.first) continue;
        const shift = lines.shiftOf(column.box);
        const reach = switch (column.position) {
            .over => high - (shift - box.ascent - column.reach()),
            .under => shift + box.descent + column.reach() - low,
        };
        const side = @backingInt(column.position);
        reaches[side] = if (has_ruby[side]) @max(reaches[side], reach) else reach;
        has_ruby[side] = true;
    }
    const start = @backingInt(startSide(lines));
    const before = lines.ruby_below[(count +% 1) & 1];
    const follows = count != 0 and before.line == count - 1;
    if (has_ruby[start] or (follows and before.is_ruby)) {
        const grown = @max(reaches[start] + if (follows) before.reach else 0, 0);
        line.height += grown;
        // `Lines.flipLine` measures the baseline from the other edge.
        if (!lines.is_flipped) line.baseline += grown;
    }
    lines.ruby_below[count & 1] = .{ .line = count, .reach = reaches[1 - start], .is_ruby = has_ruby[1 - start] };
}

/// Grows the last of `lines`, which stand, by the room under it.
pub noinline fn growLast(lines: *Lines, boxes: []const Box) void {
    if (lines.lines.items.len == 0) return;
    const last = &lines.lines.items[lines.lines.items.len - 1];
    const grown = roomUnder(lines, boxes, last.*);
    last.height += grown;
    lines.flow_height += grown;
    if (lines.float_sizes.items.len != 0) lines.settleHeight() else lines.size.h += grown;
}

/// How tall the line of `lines` after `count` others is for the floats beside
/// it, `height` with the annotations under it.
pub fn heightBeside(lines: *const Lines, count: usize, height: f32) f32 {
    const below = lines.ruby_below[count & 1];
    return if (below.is_ruby) height + @max(below.reach, 0) else height;
}

/// How far the annotations at the end side of `line` of `lines`, which stand,
/// reach past it, in device pixels.
pub fn roomUnder(lines: *const Lines, boxes: []const Box, line: Line) f32 {
    const low = line.top + line.height;
    const start = startSide(lines);
    var room: f32 = 0;
    for (lines.rubies.items) |column| {
        const box = boxes[column.box];
        const rect = lines.box_rects.items[column.box];
        if (column.position == start or rect.w < 0 or box.first < line.first or box.first > line.end or rect.y >= low) continue;
        room = @max(room, rect.y + rect.h - box.padding.bottom + column.reach() - low);
    }
    return room;
}

/// Has the bases that hold element `offset` of a paragraph with `columns` keep
/// room for emphasis marks that reach `height` device pixels past it at `side`.
pub noinline fn noteMarks(columns: []Column, offset: u32, side: Ruby.Position, height: f32) void {
    for (columns) |*column| {
        const marks = &column.marks[@backingInt(side)];
        if (column.holds(offset)) marks.* = @max(marks.*, height);
    }
}

/// Where the annotations over or under element `offset` of the paragraph of
/// `kept` end, at `side`, in the paragraph's device pixels, or null for none.
pub noinline fn edgeOf(kept: *const Kept, offset: u32, side: Ruby.Position) ?f32 {
    const is_start = side == startSide(&kept.lines);
    var edge: ?f32 = null;
    for (kept.lines.rubies.items) |column| {
        const rect = kept.lines.box_rects.items[column.box];
        if (column.position != side or !column.holds(offset) or rect.w < 0) continue;
        const padding = kept.shaped.boxes.items[column.box].padding;
        const room = column.distance + column.height;
        edge = if (is_start)
            @min(edge orelse std.math.inf(f32), rect.y + padding.top - room)
        else
            @max(edge orelse -std.math.inf(f32), rect.y + rect.h - padding.bottom + room);
    }
    return edge;
}

/// Puts each annotation of paragraph `p` over or under its base, whose lines
/// stand, and spreads its text over the width of the two. The content box of the
/// paragraph stands `at` from its device pixel.
pub noinline fn place(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, scale: f32, at: geometry.Point) Allocator.Error!void {
    const paragraph = paragraphs.declared.items[p].node;
    const kept = &paragraphs.kept.items[p];
    const start = startSide(&kept.lines);
    for (kept.lines.rubies.items) |*column| {
        const offset = column.annotation;
        const box = kept.shaped.boxes.items[column.box];
        const rect = kept.lines.box_rects.items[column.box];
        if (rect.w < 0 or offset - 1 >= kept.placed.items.len) continue;
        const width = box.margin_left + rect.w + box.margin_right;
        var corner: geometry.Point = .{
            .x = rect.x - box.margin_left + at.x,
            .y = at.y + if (column.position == start) rect.y + box.padding.top - column.distance - column.height else rect.y + rect.h - box.padding.bottom + column.distance,
        };
        const inner = paragraphs.paragraphOfNode(paragraph + offset);
        const alignment = lookInside(tape, paragraph + offset).alignment;
        const lines = if (inner) |q| paragraphs.kept.items[q].lines.lines.items.len else 0;
        // Content of more than one line keeps its own, and moves whole.
        if (lines != 1) corner.x += Room.of(alignment, @max(width - column.extent, 0), .{}).start;
        kept.placePart(tape, paragraph, offset, scale, corner);
        try element.shiftPart(tape, paragraphs, p, offset, scale, corner);
        const q = inner orelse continue;
        if (lines == 1) try placeText(tape, paragraphs, p, q, column, corner.x, width, alignment, scale);
        column.layouts = paragraphs.kept.items[q].layouts;
    }
}

/// Makes the annotation of `column`, a paragraph `q` of one line, `width` wide
/// from `left` on, and spreads its text over that.
fn placeText(tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32, q: u32, column: *Column, left: f32, width: f32, alignment: Ruby.Align, scale: f32) Allocator.Error!void {
    const paragraph = paragraphs.declared.items[p].node;
    const outer = &paragraphs.kept.items[p];
    const inner = &paragraphs.kept.items[q];
    const offset = column.annotation;
    const edges = element.inlineEdges(tape, paragraph + offset, tape.nodes.items(.layout)[paragraph + offset].padding, scale, outer.limit);
    const margins = edges.margin;
    const padding = edges.padding;
    const rect = &outer.placed.items[offset - 1];
    const from = @floor(left + margins[0] * scale + 0.5);
    const to = @floor(left + width - margins[1] * scale + 0.5);
    rect.x = from / scale;
    rect.w = (to - from) / scale;
    const room = width - (margins[0] + padding.left + padding.right + margins[1]) * scale;
    if (column.layouts != inner.layouts or column.width != room) {
        try spread(paragraphs.gpa, inner, room, alignment);
        column.width = room;
        inner.layouts +%= 1;
        try element.placeInside(tape, paragraphs, q, inner.limit, scale);
        inner.placed.items[0].w = room / scale;
    }
    for (inner.placed.items, offset..) |placed, e| {
        if (e >= outer.placed.items.len) break;
        outer.placed.items[e] = .{ .x = rect.x + inner.inset.x + placed.x, .y = rect.y + inner.inset.y + placed.y, .w = placed.w, .h = placed.h };
    }
}

/// Spreads the one line of `kept`, an annotation's, over `width` device pixels
/// from where its content box starts.
fn spread(gpa: Allocator, kept: *Kept, width: f32, alignment: Ruby.Align) Allocator.Error!void {
    const lines = &kept.lines;
    const content = kept.shaped.content();
    // From where the lines put it, whatever it was spread over before.
    try lines.layOut(gpa, content, kept.limit, kept.text_align);
    if (lines.lines.items.len != 1) return;
    const line = &lines.lines.items[0];
    const end = inline_layout.hangStart(content.text, content.glyphs, content.units, content.owners, line.first, line.end);
    const left_over = @max(width - line.width, 0);
    var places: Places = .{};
    if (content.levels.len == 0) {
        places.count = justify.placesOn(lines, &content, line.*, end, .ideographs);
        for (content.glyphs[line.first..end]) |glyph| places.spaces += @intFromBool(inline_layout.startsSeparator(content.text, glyph.cluster));
        places.spaces = @min(places.spaces, places.count);
    }
    const is_reversed = content.base_level & 1 == 1;
    const room: Room = .of(alignment, left_over, places);
    const left = (if (is_reversed) room.end else room.start) - line.offset;
    if (room.gap != 0) {
        try justify.spread(lines, gpa, &content, line.*, end, line.width + room.gap * @as(f32, @floatFromInt(places.count)), -left, .ideographs, 0);
    } else if (left != 0) {
        for (lines.positions.items) |*position| position.x += left;
        for ([_][]geometry.Rect{ lines.unit_rects.items, lines.box_rects.items }) |rects| {
            for (rects) |*rect| rect.x += left;
        }
        for (lines.fragments.items) |*fragment| fragment.rect.x += left;
    }
    line.offset += left;
}

/// Has paragraph `kept` place its annotation `n` of `tape` again, which is
/// `offset` from its element, where the lines of that changed since.
pub noinline fn noteLayouts(paragraphs: *const inline_layout.Scratch, tape: *const Tape, kept: *Kept, n: u32, offset: u32) void {
    if (n + 1 >= tape.nodes.items(.end)[n] or tape.nodes.items(.kind)[n + 1] != .text) return;
    const q = paragraphs.paragraphOfAnchor(tape.nodes.items(.payload)[n + 1]) orelse return;
    for (kept.lines.rubies.items) |column| {
        if (column.annotation != offset) continue;
        if (column.layouts != paragraphs.kept.items[q].layouts) kept.limit = std.math.nan(f32);
        return;
    }
}

/// The paragraph whose first line the annotation at element `n` of `tape`
/// stands on, or null for none.
pub fn firstLineAround(tape: *const Tape, paragraphs: *const inline_layout.Scratch, n: u32) ?u32 {
    if (!isAnnotation(tape, n)) return null;
    const p = paragraphAround(tape, paragraphs, n) orelse return null;
    const kept = &paragraphs.kept.items[p];
    const lines = kept.lines.lines.items;
    for (kept.lines.rubies.items) |column| {
        if (column.annotation != n - paragraphs.declared.items[p].node) continue;
        return if (lines.len > 1 and kept.shaped.boxes.items[column.box].first >= lines[0].end) null else p;
    }
    return null;
}

/// Where an annotation comes in the text of the paragraph around it.
pub const Place = struct {
    /// The element of the paragraph.
    paragraph: u32,
    /// The byte of the paragraph's text that it comes before in document
    /// order, and whether that is its end.
    offset: u32,
    is_last: bool,
    /// Whether the paragraph's lines show its base.
    is_shown: bool,
};

/// Where element `n` of `tape` comes in its paragraph's text, or null for one
/// that is no annotation.
pub fn placeOf(tape: *const Tape, n: u32) ?Place {
    const paragraphs = tape.paragraphScratch() orelse return null;
    if (!isAnnotation(tape, n)) return null;
    const p = paragraphAround(tape, paragraphs, n) orelse return null;
    const kept = &paragraphs.kept.items[p];
    const node = paragraphs.declared.items[p].node;
    const offset = offsetOf(&kept.shaped, n - node);
    return .{ .paragraph = node, .offset = offset, .is_last = offset == kept.shaped.text.items.len, .is_shown = isShown(kept, n - node) };
}

/// The nearest paragraph around element `n` of `tape`: the one whose lines
/// hold a run of text, or the base of an annotation.
pub fn paragraphAround(tape: *const Tape, paragraphs: *const inline_layout.Scratch, n: u32) ?u32 {
    const parents = tape.nodes.items(.parent);
    var around = parents[n];
    while (true) : (around = parents[around]) {
        if (paragraphs.paragraphOfNode(around)) |found| return found;
        if (parents[around] == around) return null;
    }
}

/// The top and the bottom of `line` of `kept` without the annotations over and
/// under it.
pub noinline fn extentOf(kept: *const Kept, line: Line) [2]f32 {
    var extent: [2]f32 = .{ line.top, line.top + line.height };
    const start = startSide(&kept.lines);
    var top = std.math.inf(f32);
    var bottom = -std.math.inf(f32);
    for (kept.lines.rubies.items) |column| {
        const box = kept.shaped.boxes.items[column.box];
        const rect = kept.lines.box_rects.items[column.box];
        if (rect.w < 0 or box.first < line.first or box.end > line.end) continue;
        if (column.position == start) {
            top = @min(top, rect.y + box.padding.top);
        } else {
            bottom = @max(bottom, rect.y + rect.h - box.padding.bottom);
        }
    }
    if (std.math.isFinite(top)) extent[0] = @max(extent[0], top);
    if (std.math.isFinite(bottom)) extent[1] = @min(extent[1], bottom);
    return extent;
}

/// Whether the lines of `kept` show the base of its annotation at `offset`.
pub fn isShown(kept: *const Kept, offset: u32) bool {
    for (kept.lines.rubies.items) |column| {
        if (column.annotation != offset) continue;
        if (column.is_hidden) return false;
        if (column.box >= kept.lines.box_rects.items.len) return true;
        return kept.lines.box_rects.items[column.box].w >= 0 and !kept.lines.isHidden(kept.shaped.boxes.items[column.box].first);
    }
    return true;
}
