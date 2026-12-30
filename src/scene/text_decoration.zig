//! The lines an element draws across the text inside it (css-text-decor-3 and
//! 4), in its color, at each text's own baseline and font. Placement follows
//! WebKitGTK 2.54: an auto thickness of a sixteenth of the font size, an
//! underline half that below the baseline, and edges on whole device pixels.
//! Underlines and overlines skip the ink of the glyphs they cross.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const Color = geometry.Color;
const inline_layout = @import("../layout/inline.zig");
const decoration_inset = @import("decoration_inset.zig");
const scene = @import("../scene.zig");
const Record = scene.Record;
const style = @import("../style.zig");
const deep = @import("../style/deep.zig");
const decoration = style.text_decoration;
const TextDecoration = style.TextDecoration;
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const Atlas = @import("../text/Atlas.zig");
const text_element = @import("../text/element.zig");
const typographic = @import("../text/typographic.zig");
const vertical = @import("../text/vertical.zig");
const writing_mode = @import("../style/writing_mode.zig");
const Turn = writing_mode.Turn;
const Writing = writing_mode.Writing;

/// Which lines of the decorations around a text `paintAround` draws: the
/// underlines and overlines, which paint under the text's glyphs, or the
/// lines through, which paint over them, as CSS 2.2 Appendix E (step
/// 7.2.1.4.1.1) and css-text-decor-3 §2.6 order them.
pub const Part = enum {
    under,
    over,

    fn isIn(part: Part, lines: decoration.Lines) bool {
        return switch (part) {
            .under => lines.underline or lines.overline,
            .over => lines.line_through,
        };
    }
};

/// The most room an underline leaves on either side of the ink it crosses,
/// however thick it is, in logical pixels, as Chrome and Firefox bound it.
const max_dilation = 13;

/// The most elements around one text whose lines it takes. Past them the
/// outermost draw none.
const max_around = 16;

/// Appends to `segment` the lines of `part` that the elements around text
/// element `n` of `tape` draw across it, the outermost first, and then those of
/// its paragraph's first line and first letter, and returns a
/// rectangle that holds them, or null when it draws none. Paint calls it with
/// `.under` before the text's glyphs and `.over` after. What fades the text
/// fades its lines too. With `mask` the lines are part of a mask, in that
/// color whatever theirs is.
pub fn paintAround(
    target: *scene.Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *scene.Segment,
    n: u32,
    part: Part,
    mask: ?Color,
) @TypeOf(system.*).Error!?Rect {
    var found: [max_around]u32 = undefined;
    const around = decoratingAround(tape, n, &found);
    const has_firsts = tape.decorations != null and if (tape.paragraphScratch()) |scratch| scratch.firsts.items.len != 0 else false;
    if (around.len == 0 and !has_firsts) return null;
    var painter: Painter = .{ .target = target, .segment = segment, .gpa = gpa, .scale = target.scale, .frame = frame, .part = part, .look = undefined };
    var paragraphs: Paragraphs = .{ .declared = tape.declaredParagraphs(), .ends = tape.nodes.items(.end) };
    const declared = tape.decorations.?;
    var i = around.len;
    while (i > 0) {
        i -= 1;
        painter.look = lookOf(tape, around[i], n, part, mask) orelse continue;
        paragraphs.next = 0;
        const first = segment.records.items.len;
        try painter.paintText(system, tape, &paragraphs, n, tape.decors.items[around[i]].node);
        const end = segment.records.items.len;
        if (painter.look.follows and end != first) {
            try declared.drawn.append(gpa, .{ .by = .{ .decor = around[i] }, .text = n, .first = @intCast(first), .end = @intCast(end), .color = painter.look.color });
        }
    }
    if (has_firsts) {
        paragraphs.next = 0;
        try painter.paintFirsts(system, tape, &paragraphs, n, mask);
    }
    // The walk gave each element after this one room for its records.
    if (painter.drawn != null) try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + tape.nodes.len + tape.decors.items.len);
    return painter.drawn;
}

/// What the element of decor `decor` in `tape` draws of `part` across
/// text element `n`, or null when it draws none of it, in the color of `mask`
/// for a mask.
fn lookOf(tape: *const Tape, decor: u32, n: u32, part: Part, mask: ?Color) ?Look {
    const entry = Declared.get(tape, decor) orelse return null;
    const declared = entry.declared;
    if (declared.line.mistake != .none) return lookOfMistake(declared.line.mistake, part, mask);
    if (!part.isIn(declared.line)) return null;
    const color = mask orelse declared.color orelse restColor(tape, decor, n);
    if (color.a == 0) return null;
    return .{ .declared = declared, .inherited = inheritedOf(tape, tape.decors.items[decor].node, decor + 1), .color = color, .follows = declared.color == null and mask == null };
}

/// What the lines that mark `mistake` draw of `part`, or null for none of it, in
/// the color of `mask` for a mask. They take nothing that the element inherits
/// (css-text-decor-4 §2.7).
noinline fn lookOfMistake(mistake: decoration.Lines.Mistake, part: Part, mask: ?Color) ?Look {
    const declared: TextDecoration = .marking(mistake);
    if (!part.isIn(declared.line)) return null;
    return .{ .declared = declared, .inherited = .{}, .color = mask orelse declared.color.?, .follows = false };
}

/// The color of the lines in `currentcolor` that the element of decor `decor`
/// draws across text element `n`: the text's color where the text takes it
/// from that element or one around it, and else the color the element gave
/// its text where it declared the decoration.
pub fn restColor(tape: *const Tape, decor: u32, n: u32) Color {
    const run = tape.texts.items[tape.nodes.items(.payload)[n]];
    if (run.color_source <= tape.decors.items[decor].node) return run.color;
    return Declared.get(tape, decor).?.color;
}

/// Says that paint moved the records it drew for text element `n` of `tape`
/// from `from` on by `by`, so that the lines in `currentcolor` stay found. The
/// text's lines are the last that `drawnOf` holds.
pub fn moveDrawn(tape: *const Tape, n: u32, from: u32, by: u32) void {
    const declared = tape.decorations orelse return;
    var i = declared.drawn.items.len;
    while (i > 0) {
        i -= 1;
        const drawn = &declared.drawn.items[i];
        if (drawn.text != n) break;
        if (drawn.first < from) continue;
        drawn.first += by;
        drawn.end += by;
    }
}

/// The lines in `currentcolor` that the last paint of `tape` drew, in the
/// order it drew them, or none.
pub fn drawnOf(tape: *const Tape) []Drawn {
    const declared = tape.decorations orelse return &.{};
    return declared.drawn.items;
}

/// The lines in `currentcolor` that one element drew across one text, where
/// paint put them, so that what changes the element's color rewrites them.
pub const Drawn = struct {
    /// What draws them, in its own color.
    by: union(enum) {
        /// An element, by its decor, as an index into the tape's decors.
        decor: u32,
        /// The first line of the paragraph at this element.
        first_line: u32,
        /// The first letter of the paragraph at this element.
        first_letter: u32,
    },
    /// The text, as an index into the tape's elements.
    text: u32,
    /// The records of the lines in the segment of the tape's view, from
    /// `first` up to `end`.
    first: u32,
    end: u32,
    /// The color they show, before the opacity around them fades it.
    color: Color,

    /// Gives the records of the lines among `records` the color `color`,
    /// faded by `alpha` as paint fades them, as `looks.recolor` colors the
    /// glyphs, and returns whether a record changed. A range that no longer
    /// holds the lines, as that of a plane's segment, changes nothing.
    pub fn recolor(drawn: *Drawn, records: []Record, color: Color, alpha: f32) bool {
        if (drawn.first > drawn.end or drawn.end > records.len) return false;
        const lines = records[drawn.first..drawn.end];
        for (lines) |record| {
            if (record.kind != .quad or record.color.r != drawn.color.r or record.color.g != drawn.color.g or record.color.b != drawn.color.b) return false;
        }
        drawn.color = color;
        const shown: Color = .{ .r = color.r, .g = color.g, .b = color.b, .a = @round(@as(f32, @floatFromInt(color.a)) * alpha) };
        var changed = false;
        for (lines) |*record| {
            if (std.meta.eql(record.color, shown)) continue;
            record.color = shown;
            changed = true;
        }
        return changed;
    }
};

/// The decors of the elements around text element `n` of `tape` whose lines
/// reach it, innermost first, in `out`: each element up to the first whose own
/// lines reach the text and those around it stop there, as `stopsAt` says.
fn decoratingAround(tape: *const Tape, n: u32, out: []u32) []u32 {
    const parents = tape.nodes.items(.parent);
    var count: usize = 0;
    var at = n;
    while (true) {
        if (tape.decorOf(at)) |decor| {
            if (tape.decors.items[decor].effect.text_decoration != 0 and count < out.len and !isContents(tape, at)) {
                out[count] = decor;
                count += 1;
            }
        }
        if (at != n and stopsAt(tape, at)) break;
        const parent = parents[at];
        if (parent == at) break;
        at = parent;
    }
    return out[0..count];
}

/// Whether the lines of an element reach text element `n` of `tape`.
pub fn isAround(tape: *const Tape, n: u32) bool {
    var decor: [1]u32 = undefined;
    return decoratingAround(tape, n, &decor).len != 0;
}

/// The decorations one tape declares, which `Ui.decorateText` copies in and
/// paint reads back, each with the color of its element's text. A decor names
/// its decoration by one past its index. A tape holds them behind a pointer
/// made with its first decoration, and the first decoration of a render
/// empties those of the last.
pub const Declared = struct {
    entries: std.ArrayList(Entry) = .empty,
    /// The lines in `currentcolor` that the last paint drew, which each
    /// paint empties, keeping their capacity.
    drawn: std.ArrayList(Drawn) = .empty,
    /// The decor of the element that declared the last decoration, as an
    /// index into the tape's decors, which tells this render's decorations
    /// from an earlier one's.
    last_decor: u32 = Tape.Decor.none,
    /// Whether an entry holds what a motion made (`internMoving`).
    has_made: bool = false,

    /// One declared decoration, and the color of its element's text, which
    /// a decoration whose color is null takes: CSS's `currentcolor`.
    pub const Entry = struct {
        declared: TextDecoration,
        color: Color,
        /// The element whose motion writes it, which shares it with none.
        owner: u32 = Tape.Decor.none,
        /// Holds what the decoration points at where a motion made it.
        arena: std.heap.ArenaAllocator.State = .init,

        fn eql(a: Entry, b: Entry) bool {
            return std.meta.eql(a.declared, b.declared) and std.meta.eql(a.color, b.color);
        }
    };

    /// The most decorations a tape keeps, which an index in the padding of
    /// `Tape.Effect` counts.
    pub const capacity = std.math.maxInt(u16) - 1;

    pub fn deinit(declared: *Declared, gpa: Allocator) void {
        declared.freeMade(gpa);
        declared.entries.deinit(gpa);
        declared.drawn.deinit(gpa);
        declared.* = undefined;
    }

    /// Frees what motions made, before the entries go.
    fn freeMade(declared: *Declared, gpa: Allocator) void {
        if (!declared.has_made) return;
        for (declared.entries.items) |*entry| entry.arena.promote(gpa).deinit();
        declared.has_made = false;
    }

    fn clearRetainingCapacity(declared: *Declared, gpa: Allocator) void {
        declared.freeMade(gpa);
        declared.entries.clearRetainingCapacity();
        declared.drawn.clearRetainingCapacity();
        declared.last_decor = Tape.Decor.none;
    }

    /// The decorations that `held`, a tape's field, points at, made the
    /// first time.
    pub fn of(gpa: Allocator, held: *?*Declared) Allocator.Error!*Declared {
        if (held.*) |declared| return declared;
        const made = try gpa.create(Declared);
        made.* = .{};
        held.* = made;
        return made;
    }

    /// Empties the decorations when they are an earlier render's, which
    /// `decors`, the tape's, tells: this render's last decoration is the
    /// one its decor names, and before this render's first decoration no
    /// decor names one.
    pub fn forgetStale(declared: *Declared, gpa: Allocator, decors: []const Tape.Decor) void {
        const count = declared.entries.items.len;
        if (count == 0) return;
        const last = declared.last_decor;
        if (last < decors.len and decors[last].effect.text_decoration == count) return;
        declared.clearRetainingCapacity(gpa);
    }

    /// Keeps `entry` for the decor at `decor` in the tape's decors, over
    /// the one it keeps for that decor from this render, and names it in
    /// the decor. A tape that keeps `capacity` already keeps no more.
    pub fn put(declared: *Declared, gpa: Allocator, decors: []Tape.Decor, decor: u32, entry: Entry) Allocator.Error!void {
        const held = decors[decor].effect.text_decoration;
        if (held != 0) {
            declared.entries.items[held - 1] = entry;
            return;
        }
        if (declared.entries.items.len >= capacity) return;
        try declared.entries.append(gpa, entry);
        decors[decor].effect.text_decoration = @intCast(declared.entries.items.len);
        if (declared.last_decor == Tape.Decor.none or decor >= declared.last_decor) declared.last_decor = decor;
    }

    /// The index past `entry` in the decorations `held` points at, for the decor
    /// of element `node` that a sheet restyled to name: of an equal entry, which
    /// it shares, or of one appended, so that a sheet that gives one decoration
    /// to many elements keeps one. 0 when the tape keeps `capacity` already.
    pub fn intern(gpa: Allocator, held: *?*Declared, node: u32, entry: Entry) Allocator.Error!u16 {
        const declared = try of(gpa, held);
        for (declared.entries.items, 1..) |kept, index| {
            if (kept.eql(entry) and (kept.owner == Tape.Decor.none or kept.owner == node)) return @intCast(index);
        }
        if (declared.entries.items.len >= capacity) return 0;
        try declared.entries.append(gpa, entry);
        return @intCast(declared.entries.items.len);
    }

    /// `intern` for an element whose motion makes another entry in each frame,
    /// whose tape then keeps two for it: the one it shows and the one that
    /// comes next. `entry` may point at what ends with the frame.
    pub fn internMoving(gpa: Allocator, tape: *Tape, node: u32, entry: Entry) Allocator.Error!u16 {
        const declared = try of(gpa, &tape.decorations);
        const shown: u16 = if (tape.decorOf(node)) |decor| tape.decors.items[decor].effect.text_decoration else 0;
        if (shown != 0) {
            const held = &declared.entries.items[shown - 1];
            if (deep.eql(held.declared, entry.declared) and std.meta.eql(held.color, entry.color)) return shown;
        }
        const next = for (declared.entries.items, 1..) |*kept, index| {
            if (kept.owner == node and index != shown) break index;
        } else next: {
            if (declared.entries.items.len >= capacity) return shown;
            try declared.entries.append(gpa, .{ .declared = .{}, .color = entry.color, .owner = node });
            break :next declared.entries.items.len;
        };
        const kept = &declared.entries.items[next - 1];
        declared.has_made = true;
        var arena = kept.arena.promote(gpa);
        defer kept.arena = arena.state;
        _ = arena.reset(.retain_capacity);
        kept.color = entry.color;
        kept.declared = try deep.dupe(arena.allocator(), entry.declared);
        return @intCast(next);
    }

    /// Gives the decor at `decor` of `decors`, the tape's, a decoration that no
    /// other element shares or comes to share, for a motion to write. A tape
    /// that keeps `capacity` leaves it shared.
    pub fn own(declared: *Declared, gpa: Allocator, decors: []Tape.Decor, decor: u32) Allocator.Error!void {
        const node = decors[decor].node;
        const named = &decors[decor].effect.text_decoration;
        if (named.* == 0) return;
        const held = &declared.entries.items[named.* - 1];
        if (held.owner == node) return;
        const is_shared = for (decors, 0..) |other, i| {
            if (i != decor and other.effect.text_decoration == named.*) break true;
        } else false;
        if (!is_shared) {
            held.owner = node;
            return;
        }
        const made: Entry = .{ .declared = held.declared, .color = held.color, .owner = node };
        // An earlier motion of the element may have left one.
        for (declared.entries.items, 1..) |*kept, index| {
            if (kept.owner != node) continue;
            const arena = kept.arena;
            kept.* = made;
            kept.arena = arena;
            named.* = @intCast(index);
            return;
        }
        if (declared.entries.items.len >= capacity) return;
        try declared.entries.append(gpa, made);
        named.* = @intCast(declared.entries.items.len);
    }

    /// Says that a decor was put at `at` in the tape's decors, which moves
    /// each after it.
    pub fn moved(declared: *Declared, at: u32) void {
        if (declared.last_decor != Tape.Decor.none and declared.last_decor >= at) declared.last_decor += 1;
    }

    /// The decoration of the decor at `decor` in `tape`, or null for none.
    pub fn get(tape: *const Tape, decor: u32) ?Entry {
        const index = tape.decors.items[decor].effect.text_decoration;
        if (index == 0) return null;
        return tape.decorations.?.entries.items[index - 1];
    }

    /// Whether the decorations that the decors `decors` of two tapes, the
    /// same in both, draw are the same. A render that declares none leaves
    /// those of an earlier one, and a sheet leaves those it gave elements
    /// after the ones a render declared, which no decor of `decors` names.
    pub fn eqlDrawn(a: ?*const Declared, b: ?*const Declared, decors: []const Tape.Decor) bool {
        for (decors) |decor| {
            const index = decor.effect.text_decoration;
            if (index == 0) continue;
            const a_entries = (a orelse return false).entries.items;
            const b_entries = (b orelse return false).entries.items;
            if (index > a_entries.len or index > b_entries.len) return false;
            if (!a_entries[index - 1].eql(b_entries[index - 1])) return false;
        }
        return true;
    }
};

/// The properties of a decoration that CSS inherits, as the element that
/// draws it has them: its own where it set them, or those of the innermost
/// element around it that did, or their initial values.
pub const Inherited = struct {
    underline_offset: decoration.Offset = .auto,
    underline_position: decoration.UnderlinePosition = .auto,
    skip_ink: decoration.SkipInk = .auto,
};

/// What `paintAround` draws of one decoration: the declaration, what it
/// inherits, and its color.
const Look = struct {
    declared: TextDecoration,
    inherited: Inherited,
    color: Color,
    /// Whether the color is `currentcolor`, which paint notes in `drawn`.
    follows: bool,
};

/// What element `node` inherits of a decoration, from its own and from the
/// decors of the elements around it, which are among the first `count` of the
/// tape's.
fn inheritedOf(tape: *const Tape, node: u32, count: usize) Inherited {
    const decors = tape.decors.items;
    const ends = tape.nodes.items(.end);
    var offset: ?decoration.Offset = null;
    var position: ?decoration.UnderlinePosition = null;
    var skip_ink: ?decoration.SkipInk = null;
    var d: u32 = @intCast(count);
    while (d > 0 and (offset == null or position == null or skip_ink == null)) {
        d -= 1;
        const around = decors[d];
        if (around.node > node or ends[around.node] <= node) continue;
        const declared = (Declared.get(tape, d) orelse continue).declared;
        offset = offset orelse declared.underline_offset;
        position = position orelse declared.underline_position;
        skip_ink = skip_ink orelse declared.skip_ink;
    }
    return .{ .underline_offset = offset orelse .auto, .underline_position = position orelse .auto, .skip_ink = skip_ink orelse .auto };
}

/// Whether element `n` makes no box (css-display-3 §2.5), and so draws no
/// line across the text inside it.
fn isContents(tape: *const Tape, n: u32) bool {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return false;
    return tape.rare_layouts.items[found].display == .contents;
}

fn orderRareLayout(n: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(n, record.node);
}

/// Whether the lines of an element around element `n` stop at it: a view
/// mounted there, an atomic inline, a float or a box out of flow.
fn stopsAt(tape: *const Tape, n: u32) bool {
    switch (tape.nodes.items(.kind)[n]) {
        .slot => return true,
        .box => {},
        .text, .icon => return false,
    }
    if ((inline_layout.isAtomic(tape, n) and isOnLine(tape, n)) or inline_layout.floatOf(tape, n) != .none) return true;
    const positions = tape.declaredPositions();
    const found = std.sort.binarySearch(Tape.Position, positions, n, orderPosition) orelse return false;
    return positions[found].position.isOutOfFlow();
}

/// Whether a paragraph has box `n` on its lines. An item of a flex or a grid
/// container is a block, whatever its `display` (css-display-3 §2.7).
fn isOnLine(tape: *const Tape, n: u32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (parents[at] != at) {
        at = parents[at];
        if (paragraphs.paragraphOfNode(at) != null) return true;
        switch (inline_layout.levelOf(tape, at)) {
            .atomic, .block, .hidden => return false,
            .box, .ruby, .none => {},
        }
    }
    return false;
}

fn orderPosition(n: u32, record: Tape.Position) std.math.Order {
    return std.math.order(n, record.node);
}

/// Which paragraph of a tape the texts of a walk in declaration order are in.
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
    /// Where the decorating box starts on this line, which a wave runs on
    /// from, so that it has no break where one text ends and the next starts.
    /// Null is `x`.
    wave: ?f32 = null,
    baseline: f32,
    size: f32,
    /// The font's ascent and descent, in whole device pixels.
    ascent: f32,
    descent: f32,
    metrics: text.DecorationMetrics = .{},
    /// The side of a vertical line that takes the underline clear of the
    /// text and leaves the other to the overline, or null for a line whose
    /// underline goes by the baseline.
    underline_side: ?Side = null,
    /// Whether the line runs down the screen.
    is_vertical: bool = false,
};

/// Which side of a line.
pub const Side = enum { over, under };

/// The side of a line of `writing` that takes an underline at `position` with
/// text in `language`, or null where it goes by the baseline, as in text that
/// sets as if in a horizontal line (css-text-decor-4 §2.7 and appendix B).
fn sideOf(position: decoration.UnderlinePosition, writing: Writing, language: text.Language) ?Side {
    if (!vertical.isCentral(writing)) return null;
    return switch (position.side) {
        .left => .under,
        .right => .over,
        .auto => {
            for ([_][]const u8{ "ja", "ko", "mn" }) |code| {
                if (language.code[2] == 0 and std.mem.eql(u8, language.code[0..2], code)) return .over;
            }
            return .under;
        },
    };
}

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
    // css-text-decor-4 §2.4 rounds what the sheet asks for to the nearest
    // device pixel.
    const thickness: f32 = switch (declared.thickness) {
        .auto => auto,
        .from_font => if (span.metrics.underline_thickness > 0) @round(span.metrics.underline_thickness) else auto,
        .length => |length| @round(length * span.scale),
        .percent => |share| @round(share * span.size),
        .sum => |sum| @round(sum.px * span.scale + sum.percent * span.size),
        .calculation => |calculation| @max(0, @round(calculation.resolve(span.size / span.scale, 0) * span.scale)),
    };
    const gap = @max(1, @ceil(auto / 2));
    const y: f32 = switch (kind) {
        .underline => underline: {
            // WebKit moves the line by whole device pixels, the nearest.
            const offset: ?f32 = switch (inherited.underline_offset) {
                .auto => null,
                .length => |length| @round(length * span.scale),
                .percent => |share| @round(share * span.size),
                .sum => |sum| @round(sum.px * span.scale + sum.percent * span.size),
                .calculation => |calculation| @round(calculation.resolve(span.size / span.scale, 0) * span.scale),
            };
            if (span.underline_side) |side| break :underline switch (side) {
                .over => span.baseline - span.ascent - (offset orelse gap),
                .under => span.baseline + span.descent + (offset orelse gap),
            };
            break :underline switch (inherited.underline_position.line) {
                .auto => span.baseline + (offset orelse gap),
                .from_font => span.baseline + (offset orelse 0) + (if (span.metrics.underline_thickness > 0) @round(span.metrics.underline_position) else gap),
                .under => span.baseline + span.descent + (offset orelse gap),
            };
        },
        .overline => snap(auto) - snap(thickness) + if (span.underline_side) |side| switch (side) {
            .over => span.baseline + span.descent + gap,
            .under => span.baseline - span.ascent - gap,
        } else span.baseline - span.ascent,
        .line_through => through: {
            const center = if (span.metrics.strikeout_thickness > 0)
                span.baseline - span.metrics.strikeout_position + span.metrics.strikeout_thickness / 2
            else
                span.baseline - span.ascent / 3;
            break :through center - snap(thickness) / 2;
        },
    };
    // WebKit takes the nearest device pixel across a vertical line.
    return .{ .top = if (span.is_vertical) @ceil(y - 0.5) else edge(y), .thickness = snap(thickness) };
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

/// The glyphs of one span, and where their pens stand, for the ink an
/// underline skips: each pen is a point of `positions`, or, where
/// `positions` is empty, the glyph's `x`, less `shift`, past `origin`, on
/// the span's baseline, in device pixels.
const Glyphs = struct {
    shaped: []const text.ShapedGlyph = &.{},
    positions: []const geometry.Point = &.{},
    origin: geometry.Point = .{},
    /// How far left of where its record says each pen stands: the start
    /// of a text's row, less how far the corner of the text or of its
    /// paragraph stood from the device pixel of `origin`, so that a pen
    /// picks the bitmap its glyph was drawn with.
    shift: f32 = 0,
    /// How far below the span's baseline their own stands: other than 0
    /// for the glyphs of a box that `vertical-align` moved off the
    /// baseline of the box whose lines cross them.
    rise: f32 = 0,
    /// The size they rasterize at, as `text.GlyphKey.sizeFromPixels`
    /// gives it.
    size: u32 = 0,
};

/// Appends the records of the lines of `part` of one decoration across one
/// text.
const Painter = struct {
    target: *scene.Scene,
    segment: *scene.Segment,
    gpa: Allocator,
    scale: f32,
    frame: u32,
    part: Part,
    look: Look,
    /// The frame in which the spans of a vertical text stand, or null for a
    /// horizontal text.
    flow: ?vertical.Frame = null,
    /// The units of the first line or the first letter that draws the lines, or
    /// null for an element, which draws across the units inside it.
    first: ?[]const inline_layout.Unit = null,
    /// On how many lines of the paragraph it draws, from the first.
    line_count: usize = std.math.maxInt(usize),
    drawn: ?Rect = null,

    /// Appends the lines that element `decorator` draws across text
    /// element `n`.
    fn paintText(painter: *Painter, system: anytype, tape: *Tape, paragraphs: *Paragraphs, n: u32, decorator: u32) @TypeOf(system.*).Error!void {
        const nodes = tape.nodes.slice();
        const run = tape.texts.items[nodes.items(.payload)[n]];
        const px = run.size * painter.scale;
        if (!(px > 0)) return;
        const face = try text_element.faceOf(system, painter.gpa, tape, run);
        var span: Span = .{ .scale = painter.scale, .x = 0, .width = 0, .baseline = 0, .size = px, .ascent = 0, .descent = 0 };
        var drop = painter.measureSpan(&span, system, tape, face, run);
        const mode = text_element.writingOf(tape, run).mode;
        // A text inside a float or an atomic inline is on the lines of
        // the paragraph inside that box, which is a block container of
        // its own (CSS 2.2 section 9.2.4), or on its own lines where no
        // paragraph there holds it.
        const holder: ?u32 = if (paragraphs.find(n)) |outer| tape.paragraphScratch().?.holderOf(tape, outer, n) else null;
        if (holder) |p| {
            const paragraph = paragraphs.declared[p].node;
            if (n == paragraph + 1) return;
            const scratch = tape.paragraphScratch().?;
            const kept = &scratch.kept.items[p];
            if (!kept.is_shaped or std.math.isNan(kept.limit)) return;
            const units = kept.shaped.units.items;
            const element = n - paragraph;
            var u = inline_layout.unitOf(units, element) orelse return;
            // A first line and a first letter cut a text into units (css-pseudo-4
            // §2), and so does `text-fit`, which scales each with its line.
            var factor: f32 = 1;
            while (u < units.len and units[u].element == element) : (u += 1) {
                if (units[u].is_atomic) continue;
                const own = typographic.factorOf(tape, paragraph, units[u]);
                if (own != factor) {
                    factor = own;
                    span.size = px * factor;
                    drop = painter.measureSpan(&span, system, tape, face, run);
                }
                try painter.paintUnit(system, tape, kept, units[u], paragraph, decorator, run, span, drop, factor);
            }
            return;
        }
        if (run.line.index == text.LineRef.none.index) return;
        const rect = nodes.items(.rect)[n];
        const at = tape.cornerOf(n).offset();
        painter.flow = if (mode.isVertical()) .of(mode, rect, painter.scale) else null;
        const origin: geometry.Point = if (painter.flow != null) .{} else .{ .x = rect.x * painter.scale, .y = rect.y * painter.scale };
        const length = if (painter.flow != null) rect.h else rect.w;
        const line = try text_element.cutRows(system, painter.gpa, tape, nodes.items(.payload)[n], length, painter.scale, painter.frame);
        var insets = painter.rowInsets(tape, line, run, px, decorator);
        for (line.rowSlice(), 0..) |row, index| {
            if (!(row.width > 0)) continue;
            var left = line.rowOffset(row);
            var right = left + row.width;
            if (insets) |*fragments| {
                const extent: decoration_inset.Extent = .{ .left = left, .right = right };
                const shown = decoration_inset.cut(extent, extent, fragments.next(extent)) orelse continue;
                left = shown.left;
                right = shown.right;
            }
            span.x = origin.x + at.x + left;
            span.width = right - left;
            const y = if (mode.hasFlippedLines()) line.flippedBaseline(index) else line.rowBaseline(index);
            span.baseline = origin.y + painter.baselineOf(y + painter.underOf(drop) + at.y);
            // A row that bidi reorders, or that shows an ellipsis at its
            // start or in its middle, puts its glyphs where only paint
            // knows, and skips no ink.
            const glyphs: Glyphs = if (line.levels.len != 0 or row.keepsEnd()) .{} else .{
                .shaped = line.glyphs[row.first..row.end],
                .origin = .{ .x = origin.x, .y = span.baseline },
                .shift = row.x - at.x,
                .rise = -drop,
                .size = line.key.size,
            };
            try painter.paintSpan(system, span, glyphs);
        }
    }

    /// Appends the lines that the first line and the first letter of the
    /// paragraph around text element `n` draw across it, each an inline box
    /// around what it holds (css-pseudo-4 §2.1, §2.2). `mask` is as `paintAround`
    /// has it.
    noinline fn paintFirsts(painter: *Painter, system: anytype, tape: *Tape, paragraphs: *Paragraphs, n: u32, mask: ?Color) @TypeOf(system.*).Error!void {
        const outer = paragraphs.find(n) orelse return;
        const scratch = tape.paragraphScratch().?;
        const p = scratch.holderOf(tape, outer, n) orelse return;
        const declared = scratch.declared.items[p];
        const firsts = scratch.firstsOf(declared.node) orelse return;
        const kept = &scratch.kept.items[p];
        if (n == declared.node + 1 or !kept.is_shaped or std.math.isNan(kept.limit)) return;
        const units = kept.shaped.units.items;
        const run = tape.texts.items[tape.nodes.items(.payload)[n]];
        // The lines of the first line are in its color and not in that of a
        // text on it (css-text-decor-3 §2.3).
        const anchor = tape.texts.items[declared.anchor];
        const drawn = &tape.decorations.?.drawn;
        var u = inline_layout.unitOf(units, n - declared.node) orelse return;
        while (u < units.len and units[u].element == n - declared.node) : (u += 1) {
            const unit = units[u];
            const is_letter = u == kept.typographic.letter_unit;
            if (unit.is_atomic and !is_letter) continue;
            const shown = typographic.runOf(tape, declared, firsts, unit);
            const px = shown.size * painter.scale;
            if (!(px > 0)) continue;
            const face = try typographic.faceOf(system, painter.gpa, tape, declared, firsts, unit);
            var span: Span = .{ .scale = painter.scale, .x = 0, .width = 0, .baseline = 0, .size = px, .ascent = 0, .descent = 0 };
            defer painter.first = null;
            defer painter.line_count = std.math.maxInt(usize);
            if (firsts.line) |line| if (painter.startFirst(tape, declared.node, line.decoration, mask orelse typographic.colorOf(tape, scratch, p, null, anchor), mask != null)) {
                painter.first = units;
                painter.line_count = 1;
                const drop = painter.measureSpan(&span, system, tape, face, shown);
                const first = painter.segment.records.items.len;
                if (!unit.is_atomic) try painter.paintUnit(system, tape, kept, unit, declared.node, declared.node, run, span, drop, 1);
                try painter.noteFirst(drawn, .{ .by = .{ .first_line = declared.node }, .text = n, .first = @intCast(first), .end = undefined, .color = painter.look.color });
            };
            const letter = firsts.letter orelse continue;
            if (!is_letter or !painter.startFirst(tape, declared.node, letter.decoration, mask orelse typographic.colorOf(tape, scratch, p, letter, run), mask != null)) continue;
            painter.look.color = typographic.faded(painter.look.color, letter.opacity);
            painter.first = units[u..][0..1];
            painter.line_count = std.math.maxInt(usize);
            const drop = painter.measureSpan(&span, system, tape, face, shown);
            const first = painter.segment.records.items.len;
            if (unit.is_atomic)
                try painter.paintFloating(system, tape, kept, declared.node, run, span, drop)
            else
                try painter.paintUnit(system, tape, kept, unit, declared.node, n, run, span, drop, 1);
            try painter.noteFirst(drawn, .{ .by = .{ .first_letter = declared.node }, .text = n, .first = @intCast(first), .end = undefined, .color = painter.look.color });
        }
    }

    /// Adds `lines`, which end with the last record, to `drawn` where they
    /// follow the color of the text.
    fn noteFirst(painter: *const Painter, drawn: *std.ArrayList(Drawn), lines: Drawn) Allocator.Error!void {
        const end: u32 = @intCast(painter.segment.records.items.len);
        if (!painter.look.follows or end == lines.first) return;
        var noted = lines;
        noted.end = end;
        try drawn.append(painter.gpa, noted);
    }

    /// Sets the look of the lines that a first line or a first letter of the
    /// paragraph at `paragraph` declares as `declared`, in `color` where it
    /// names none, and returns whether it draws some of `part`. `is_masked`
    /// says that `color` is a mask's.
    fn startFirst(painter: *Painter, tape: *const Tape, paragraph: u32, declared: ?TextDecoration, color: Color, is_masked: bool) bool {
        const own = declared orelse return false;
        if (own.line.mistake != .none) {
            painter.look = lookOfMistake(own.line.mistake, painter.part, if (is_masked) color else null) orelse return false;
            return painter.look.color.a != 0;
        }
        if (!painter.part.isIn(own.line)) return false;
        const around = inheritedOf(tape, paragraph, tape.decors.items.len);
        painter.look = .{
            .declared = own,
            .inherited = .{
                .underline_offset = own.underline_offset orelse around.underline_offset,
                .underline_position = own.underline_position orelse around.underline_position,
                .skip_ink = own.skip_ink orelse around.skip_ink,
            },
            .color = if (is_masked) color else own.color orelse color,
            .follows = own.color == null and !is_masked,
        };
        return painter.look.color.a != 0;
    }

    /// Appends the lines of the floating first letter of the paragraph at
    /// `paragraph`, of text `run`, whose glyphs `kept` has apart from its lines.
    fn paintFloating(painter: *Painter, system: anytype, tape: *Tape, kept: *const inline_layout.Kept, paragraph: u32, run: Tape.Text, measured: Span, drop: f32) @TypeOf(system.*).Error!void {
        const glyphs = kept.typographic.letter_glyphs.items;
        const pens = kept.typographic.letter_pens.items;
        if (glyphs.len == 0 or pens.len != glyphs.len) return;
        const origin = painter.originIn(tape, kept, paragraph, run);
        const at = kept.corner.offset();
        var left = std.math.inf(f32);
        var right = -std.math.inf(f32);
        for (pens, glyphs) |pen, glyph| {
            left = @min(left, pen.x);
            right = @max(right, pen.x + glyph.advance);
        }
        var span = measured;
        span.x = origin.x + at.x + left;
        span.width = right - left;
        span.baseline = origin.y + painter.baselineOf(pens[0].y + painter.underOf(drop) + at.y);
        try painter.paintSpan(system, span, .{
            .shaped = glyphs,
            .positions = pens,
            .origin = origin,
            .shift = -at.x,
            .rise = -drop,
            .size = kept.typographic.letter_size,
        });
    }

    /// Where the content box of the paragraph at `paragraph`, of text `run`,
    /// starts in device pixels, and makes the frame of a vertical one `flow`.
    fn originIn(painter: *Painter, tape: *const Tape, kept: *const inline_layout.Kept, paragraph: u32, run: Tape.Text) geometry.Point {
        const box = tape.nodes.items(.rect)[paragraph];
        const mode = text_element.writingOf(tape, run).mode;
        painter.flow = if (mode.isVertical()) .of(mode, box, painter.scale) else null;
        if (painter.flow) |flow| return .{ .x = kept.inset.x * painter.scale, .y = flow.underOf(kept.inset.y * painter.scale) };
        return .{ .x = (box.x + kept.inset.x) * painter.scale, .y = (box.y + kept.inset.y) * painter.scale };
    }

    /// Appends the lines that element `decorator` draws across `unit`, which is
    /// of text `run` in the paragraph at `paragraph`, whose lines are `kept`.
    /// `own_span` and `own_drop` are what `measureSpan` found for `run` at
    /// `factor`, that of the line in an element's lines.
    fn paintUnit(painter: *Painter, system: anytype, tape: *Tape, kept: *const inline_layout.Kept, unit: inline_layout.Unit, paragraph: u32, decorator: u32, run: Tape.Text, own_span: Span, own_drop: f32, factor: f32) @TypeOf(system.*).Error!void {
        const nodes = tape.nodes.slice();
        const units = kept.shaped.units.items;
        var span = own_span;
        var drop = own_drop;
        // The lines of one decorating box keep one position and thickness on a line
        // (css-text-decor-4 §2), so a text in a box inside it takes them from that
        // box's baseline, which `vertical-align` may have moved, and by its font.
        const boxes = kept.shaped.boxes.items;
        const outer = decorator -| paragraph;
        var shift: f32 = 0;
        if (boxes[unit.box].element != outer and unit.box != 0) {
            if (inline_layout.shiftWithin(boxes, unit.box, outer, painter.scale)) |below| {
                shift = below;
                // The span of a first line has its font already.
                const of = if (painter.first != null) run else if (outer == 0) tape.texts.items[nodes.items(.payload)[paragraph + 1]] else text_element.boxRun(tape, decorator) orelse run;
                const size = of.size * factor * painter.scale;
                if (size > 0 and painter.first == null) {
                    const outer_face = try text_element.faceOf(system, painter.gpa, tape, of);
                    span.size = size;
                    drop = painter.measureSpan(&span, system, tape, outer_face, of);
                }
            }
        }
        const origin = painter.originIn(tape, kept, paragraph, run);
        // The lines stand where the glyphs do, which round from where
        // the paragraph stood before layout put it on a device pixel.
        const at = kept.corner.offset();
        const glyphs = kept.shaped.glyphs.items;
        const positions = kept.lines.positions.items;
        const inside = painter.first orelse unitsInside(units, outer, nodes.items(.end)[decorator] - paragraph);
        var insets = painter.insetsOf(tape, kept, inside, paragraph, decorator, run);
        for (kept.lines.lines.items[0..@min(kept.lines.lines.items.len, painter.line_count)]) |line| {
            const edges: ?[2]decoration_inset.Extent = if (insets) |*fragments| edges: {
                const extent = decoration_inset.extentOn(kept, inside, line) orelse continue;
                break :edges .{ extent, fragments.next(extent) };
            } else null;
            const first, const last = decoration_inset.spanOn(kept, unit, line) orelse continue;
            var left = std.math.inf(f32);
            var right = -std.math.inf(f32);
            for (first..last) |g| {
                left = @min(left, positions[g].x);
                right = @max(right, positions[g].x + glyphs[g].advance);
            }
            if (painter.look.declared.style == .wavy) {
                const extent = if (edges) |found| found[1] else decoration_inset.extentOn(kept, inside, line).?;
                span.wave = origin.x + at.x + extent.left;
            }
            if (edges) |found| {
                const shown = decoration_inset.cut(.{ .left = left, .right = right }, found[0], found[1]) orelse continue;
                left = shown.left;
                right = shown.right;
            }
            span.x = origin.x + at.x + left;
            span.width = right - left;
            const y = positions[first].y + painter.underOf(drop) + at.y;
            const own = origin.y + painter.baselineOf(y);
            span.baseline = if (shift == 0) own else origin.y + painter.baselineOf(y - painter.underOf(shift));
            try painter.paintSpan(system, span, .{
                .shaped = glyphs[first..last],
                .positions = positions[first..last],
                .origin = origin,
                .shift = -at.x,
                .rise = own - span.baseline - drop,
                .size = unit.size,
            });
        }
    }

    /// Gives `span` what the font `face` says at its size and the side of the
    /// underline of `run`, and returns how far under the baseline of the line
    /// the alphabetic one of the font stands, in device pixels.
    fn measureSpan(painter: *const Painter, span: *Span, system: anytype, tape: *const Tape, face: text.FontId, run: Tape.Text) f32 {
        const metrics = system.fontMetrics(face, span.size);
        span.ascent = @round(metrics.ascent);
        span.descent = @round(metrics.descent);
        span.metrics = system.decorationMetrics(face, span.size);
        const writing = text_element.writingOf(tape, run);
        if (!writing.mode.isVertical()) return 0;
        span.is_vertical = true;
        const language = tape.spacings.?.get(run.spacing).variant.language;
        span.underline_side = sideOf(painter.look.inherited.underline_position, writing, language);
        return if (vertical.isCentral(writing)) vertical.alphabeticDrop(metrics) else 0;
    }

    /// The whole device pixel of a baseline at `y` of the lines, where the
    /// glyphs on it stand.
    fn baselineOf(painter: *const Painter, y: f32) f32 {
        return if (painter.flow) |flow| flow.baselineOf(y) else @floor(y + 0.5);
    }

    /// How far `y` across the lines stands toward line-under.
    fn underOf(painter: *const Painter, y: f32) f32 {
        return if (painter.flow) |flow| flow.underOf(y) else y;
    }

    /// The fragments of element `decorator` over the lines of the paragraph
    /// at `paragraph`, whose units inside the element are `inside`, or null
    /// where its lines end where the text does. `run` is a text inside.
    fn insetsOf(painter: *const Painter, tape: *const Tape, kept: *const inline_layout.Kept, inside: []const inline_layout.Unit, paragraph: u32, decorator: u32, run: Tape.Text) ?decoration_inset.Fragments {
        const inset = painter.look.declared.inset;
        if (std.meta.eql(inset, decoration.Inset.zero)) return null;
        var count: usize = 0;
        var after: f32 = 0;
        for (kept.lines.lines.items) |line| {
            const extent = decoration_inset.extentOn(kept, inside, line) orelse continue;
            count += 1;
            after += extent.right - extent.left;
        }
        const anchor = tape.texts.items[tape.nodes.items(.payload)[paragraph + 1]];
        var box: decoration_inset.Box = .{ .scale = painter.scale, .size = anchor.size * painter.scale, .is_right_to_left = anchor.bidi.direction == .right_to_left, .is_cloned = tape.paragraphScratch().?.isCloned(decorator) };
        // The lines of an element around the paragraph belong to the inline
        // box around all of it (css-text-decor-4 §2), as wide as its text.
        var size = after;
        for (kept.shaped.boxes.items[1..], 1..) |own, b| {
            if (paragraph + own.element != decorator) continue;
            box.size = (text_element.boxRun(tape, decorator) orelse run).size * painter.scale;
            box.is_right_to_left = own.direction == .right_to_left;
            box.edges = own.padding.left + own.padding.right;
            size = 0;
            for (kept.lines.fragments.items) |fragment| {
                if (fragment.box == b) size += fragment.rect.w;
            }
        }
        return .init(inset, box, count, after, size);
    }

    /// `insetsOf` for the rows of `line`, a text of its own in no paragraph.
    fn rowInsets(painter: *const Painter, tape: *const Tape, line: anytype, run: Tape.Text, px: f32, decorator: u32) ?decoration_inset.Fragments {
        const inset = painter.look.declared.inset;
        if (std.meta.eql(inset, decoration.Inset.zero)) return null;
        var count: usize = 0;
        var width: f32 = 0;
        for (line.rowSlice()) |row| {
            if (!(row.width > 0)) continue;
            count += 1;
            width += row.width;
        }
        const is_cloned = if (tape.paragraphScratch()) |paragraphs| paragraphs.isCloned(decorator) else false;
        return .init(inset, .{ .scale = painter.scale, .size = px, .is_right_to_left = run.bidi.direction == .right_to_left, .is_cloned = is_cloned }, count, width, width);
    }

    /// Appends the lines of `part` across one span, whose glyphs are
    /// `glyphs`.
    fn paintSpan(painter: *Painter, system: anytype, span: Span, glyphs: Glyphs) @TypeOf(system.*).Error!void {
        const lines = painter.look.declared.line;
        switch (painter.part) {
            .under => {
                if (lines.underline) try painter.paintLine(system, .underline, span, glyphs);
                if (lines.overline) try painter.paintLine(system, .overline, span, glyphs);
            },
            .over => if (lines.line_through) try painter.paintLine(system, .line_through, span, glyphs),
        }
    }

    fn paintLine(painter: *Painter, system: anytype, kind: Kind, span: Span, glyphs: Glyphs) @TypeOf(system.*).Error!void {
        const look = painter.look;
        const placed = place(kind, look.declared, look.inherited, span);
        // WebKit puts each end of a line on the nearest device pixel.
        const left = @round(span.x);
        const right = @round(span.x + span.width);
        if (!(right > left)) return;
        if (look.declared.style == .wavy) return painter.paintWave(span, placed, left, right);
        const is_double = look.declared.style == .double;
        // Both strokes of a double line leave the gaps that the ink leaves
        // in the first, as WebKit cuts them.
        const band = placed;
        const skips = kind != .line_through and look.inherited.skip_ink != .none;
        const strokes: usize = if (is_double) 2 else 1;
        for (0..strokes) |stroke| {
            const top = placed.top + 2 * placed.thickness * @as(f32, @floatFromInt(stroke));
            var ink: Ink(@TypeOf(system.*)) = .{
                .system = system,
                .gpa = painter.gpa,
                .target = painter.target,
                .glyphs = if (skips) glyphs else .{},
                .is_vertical = painter.flow != null,
                .baseline = span.baseline + glyphs.rise,
                .band = band,
            };
            var clear: Clear(@TypeOf(ink)) = .init(&ink, @min(band.thickness, max_dilation * painter.scale), left, right);
            try painter.paintStroke(&clear, top, placed.thickness, left);
        }
    }

    /// Appends one stroke of a solid, dotted or dashed line over each
    /// stretch that `clear` gives. Dots and dashes start at `start`, the
    /// line's left end.
    fn paintStroke(painter: *Painter, clear: anytype, top: f32, thickness: f32, start: f32) !void {
        const dash: Dash = switch (painter.look.declared.style) {
            .solid, .double, .wavy => .{ .on = 0, .period = 0 },
            .dotted => .{ .on = thickness, .period = 2 * thickness },
            .dashed => .{ .on = 2 * thickness, .period = 4 * thickness },
        };
        while (try clear.next()) |piece| {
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

    /// Appends a wave from `left` to `right` as WebKit's `strokeWavyTextDecoration`
    /// strokes it: cubic curves two steps long, through a control point below the
    /// axis and one above, cut at the line's ends. Each column of device pixels
    /// takes one quad, as tall as the stroke is across the curve there.
    fn paintWave(painter: *Painter, span: Span, placed: Placed, left: f32, right: f32) Allocator.Error!void {
        const step = span.size / 4.5;
        const distance = span.size * 1.5 / 16;
        const odd = @mod(placed.thickness, 2) == 1;
        const axis = placed.top + 1 + @as(f32, if (odd) 0.5 else 0);
        const start = (if (span.wave) |from| @round(from) else left) - 2 * step;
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
        const at: Rect = if (painter.flow) |flow| flow.onScreen(.{ .x = x, .y = y, .w = w, .h = h }) else .{ .x = x, .y = y, .w = w, .h = h };
        const rect: Rect = .{ .x = at.x / scale, .y = at.y / scale, .w = at.w / scale, .h = at.h / scale };
        try painter.segment.records.append(painter.gpa, .quad(.{ .rect = rect, .background = painter.look.color }));
        painter.drawn = if (painter.drawn) |drawn| hull(drawn, rect) else rect;
    }
};

/// How a dotted or a dashed stroke repeats: how long each mark is, and how
/// far one starts from the next. A period of 0 is a solid stroke.
const Dash = struct {
    on: f32,
    period: f32,
};

/// Where the ink of the glyphs of a span crosses a line, glyph by glyph from
/// the span's start: the columns of device pixels a glyph's coverage reaches
/// in the line's rows, as WebKit intersects a glyph's outline with the line. A
/// glyph whose bitmap stays clear of the rows is not rasterized again. In a
/// vertical line only the turned glyphs have ink to skip, as in Chrome, and the
/// line's rows are columns of the screen.
fn Ink(comptime System: type) type {
    return struct {
        system: *System,
        gpa: Allocator,
        target: *scene.Scene,
        glyphs: Glyphs,
        is_vertical: bool,
        baseline: f32,
        band: Placed,
        /// The glyph `next` reads first.
        index: usize = 0,

        const Self = @This();

        /// The next glyph's columns of ink in the band, from the left
        /// edge of the first to the right edge of the last, or null after
        /// the last glyph.
        pub fn next(ink: *Self) System.Error!?[2]f32 {
            const glyphs = ink.glyphs;
            while (ink.index < glyphs.shaped.len) {
                const g = ink.index;
                ink.index += 1;
                const shaped = glyphs.shaped[g];
                const pen = (if (glyphs.positions.len != 0) glyphs.positions[g].x else shaped.x) - glyphs.shift;
                if (ink.is_vertical) {
                    if (shaped.font.turn() == .none) continue;
                    return try ink.turnedInk(shaped, pen) orelse continue;
                }
                const quarters: i32 = @round(pen * 4);
                const key: text.GlyphKey = .{ .font = shaped.font, .glyph = shaped.glyph, .size = glyphs.size, .subpixel_x = @intCast(@mod(quarters, 4)) };
                const placed = try ink.system.atlas.get(ink.gpa, &ink.system.stack, key, ink.target);
                if (placed.isEmpty()) continue;
                const top = @round(ink.baseline + shaped.y) + @as(f32, @floatFromInt(placed.bearing_y));
                const height: f32 = @floatFromInt(placed.rect.h);
                const band_bottom = ink.band.top + ink.band.thickness;
                if (top + height <= ink.band.top or top >= band_bottom) continue;
                const left = glyphs.origin.x + @as(f32, @floatFromInt(@divFloor(quarters, 4) + placed.bearing_x));
                const inked = try ink.columns(key, .none, ink.band.top - top, band_bottom - top) orelse continue;
                return .{ left + inked[0], left + inked[1] };
            }
            return null;
        }

        /// `next` for the turned glyph `shaped` of a vertical line, whose pen
        /// stands `pen` along the line from the origin of the glyphs, or null
        /// where its ink stays clear of the band. It reads the bitmap that
        /// `System.verticalRecord` puts on the screen.
        noinline fn turnedInk(ink: *Self, shaped: text.ShapedGlyph, pen: f32) System.Error!?[2]f32 {
            const turn = shaped.font.turn();
            const is_clockwise = turn == .clockwise;
            const quarters: i32 = @round((if (is_clockwise) pen else -pen) * 4);
            const key: text.GlyphKey = .{ .font = shaped.font, .glyph = shaped.glyph, .size = ink.glyphs.size, .subpixel_x = @intCast(@mod(quarters, 4)) };
            const placed = try ink.system.atlas.get(ink.gpa, &ink.system.stack, key, ink.target);
            if (placed.isEmpty()) return null;
            const width: f32 = @floatFromInt(placed.rect.w);
            const height: f32 = @floatFromInt(placed.rect.h);
            const under = ink.baseline + @round(shaped.y);
            const bearing: f32 = @floatFromInt(placed.bearing_x);
            const down: f32 = @floatFromInt(@divFloor(quarters, 4) + placed.bearing_y);
            // Where the bitmap starts in the frame of the line.
            const top = under + if (is_clockwise) -bearing - width else bearing;
            const left = ink.glyphs.origin.x + if (is_clockwise) down else -down - height;
            const band_bottom = ink.band.top + ink.band.thickness;
            if (top + width <= ink.band.top or top >= band_bottom) return null;
            const inked = try ink.columns(key, turn, ink.band.top - top, band_bottom - top) orelse return null;
            return .{ left + inked[0], left + inked[1] };
        }

        /// Where the ink of glyph `key`, which stands as `turn`, starts and ends
        /// between rows `first` and `end` of its line, in device pixels from the
        /// start of its bitmap along the line, or null where it has none. The
        /// atlas keeps what `inkBetween` read of the bitmap once.
        fn columns(ink: *Self, key: text.GlyphKey, turn: Turn, first: f32, end: f32) System.Error!?[2]f32 {
            const crossings = &ink.system.atlas.crossings;
            if (crossings.count() == Atlas.max_crossings) crossings.clearRetainingCapacity();
            // No bitmap has as many rows.
            const rows: [2]i16 = .{ std.math.lossyCast(i16, first), std.math.lossyCast(i16, end) };
            const entry = try crossings.getOrPut(ink.gpa, .of(key, rows[0], rows[1]));
            if (entry.found_existing) return entry.value_ptr.*;
            errdefer crossings.removeByPtr(entry.key_ptr);
            entry.value_ptr.* = try ink.inkBetween(key, turn, rows[0], rows[1]);
            return entry.value_ptr.*;
        }

        /// `columns` from the bitmap of the glyph, which the stack makes. A row's
        /// edge lies as far inside its end pixel as that pixel is
        /// clear, and the band's ends lie halfway between the middles of the rows
        /// on either side, as WebKit intersects an outline that slants across them.
        noinline fn inkBetween(ink: *Self, key: text.GlyphKey, turn: Turn, top: i32, bottom: i32) System.Error!?[2]f32 {
            const bitmap = &ink.system.atlas.bitmap;
            bitmap.clearRetainingCapacity();
            const image: text.GlyphImage = try ink.system.stack.rasterize(ink.gpa, key, bitmap);
            const texel: usize = switch (image.format) {
                .a8 => 1,
                .rgba8 => 4,
            };
            const rows: Rows = .of(bitmap.items, image.width, image.height, texel, turn);
            var low = std.math.inf(f32);
            var high = -std.math.inf(f32);
            var row = top;
            while (row < bottom) : (row += 1) {
                const edges = rows.edges(row) orelse continue;
                low = @min(low, edges[0]);
                high = @max(high, edges[1]);
            }
            for ([2][2]i32{ .{ top - 1, top }, .{ bottom - 1, bottom } }) |pair| {
                const outer = rows.edges(pair[0]) orelse continue;
                const inner = rows.edges(pair[1]) orelse continue;
                low = @min(low, (outer[0] + inner[0]) / 2);
                high = @max(high, (outer[1] + inner[1]) / 2);
            }
            if (!(high > low)) return null;
            return .{ low, high };
        }
    };
}

/// The rows of a glyph's coverage as they cross its line, from the over side:
/// `width` texels each, whose last byte says how much the texel covers.
const Rows = struct {
    coverage: []const u8,
    width: usize,
    height: usize,
    /// The byte that says so of the first texel of the first row, and how far
    /// from one texel's to the next one's along a row and across the rows.
    start: isize,
    along: isize,
    across: isize,

    /// The rows of a bitmap `width` by `height` texels of `texel` bytes each, of
    /// a glyph that stands as `turn`.
    fn of(coverage: []const u8, width: usize, height: usize, texel: usize, turn: Turn) Rows {
        const step: isize = @intCast(texel);
        const stride: isize = @intCast(width * texel);
        const down: isize = @intCast(height -| 1);
        return switch (turn) {
            .none, .upright => .{ .coverage = coverage, .width = width, .height = height, .start = step - 1, .along = step, .across = stride },
            .clockwise => .{ .coverage = coverage, .width = height, .height = width, .start = stride - 1, .along = stride, .across = -step },
            .counterclockwise => .{ .coverage = coverage, .width = height, .height = width, .start = down * stride + step - 1, .along = -stride, .across = step },
        };
    }

    /// Where the ink of row `row` starts and ends, from the start of the row,
    /// or null where the row is outside the bitmap or clear.
    fn edges(rows: Rows, row: i32) ?[2]f32 {
        if (row < 0 or row >= rows.height) return null;
        var first: usize = 0;
        while (first < rows.width and rows.at(row, first) == 0) first += 1;
        if (first == rows.width) return null;
        var last = rows.width - 1;
        while (rows.at(row, last) == 0) last -= 1;
        const left: f32 = @floatFromInt(first);
        const right: f32 = @floatFromInt(last);
        return .{ left + 1 - rows.at(row, first), right + rows.at(row, last) };
    }

    /// How much texel `column` of row `row` covers, from 0 to 1.
    fn at(rows: Rows, row: i32, column: usize) f32 {
        const byte = rows.start + rows.across * row + rows.along * @as(isize, @intCast(column));
        return @as(f32, @floatFromInt(rows.coverage[@intCast(byte)])) / 255;
    }
};

/// The stretches of a line that the crossings of `Cuts` leave clear, as
/// WebKit's `translateIntersectionPointsToSkipInkBoundaries` finds them: each
/// crossing cuts from the dilation before it to the dilation after, cuts that
/// meet merge, and a stretch beside a cut drops where it is no longer than the
/// dilation. `next` returns each stretch from the left, then null, and
/// `Cuts.next` each crossing from the left, which a span in one direction
/// gives in order.
pub fn Clear(comptime Cuts: type) type {
    return struct {
        cuts: *Cuts,
        dilation: f32,
        right: f32,
        /// A cut `next` read and did not merge, which the next call takes
        /// first.
        pending: ?[2]f32 = null,
        /// Where the next stretch starts, or null after the last.
        from: ?f32,
        is_cut: bool = false,

        const Self = @This();

        /// The stretches of a line from `left` to `right`, in device pixels,
        /// that the crossings of `cuts` leave.
        pub fn init(cuts: *Cuts, dilation: f32, left: f32, right: f32) Self {
            return .{ .cuts = cuts, .dilation = dilation, .right = right, .from = left };
        }

        pub fn next(clear: *Self) !?[2]f32 {
            while (clear.from) |from| {
                var cut: ?[2]f32 = null;
                while (true) {
                    const crossing = clear.pending orelse try clear.cuts.next() orelse break;
                    clear.pending = null;
                    const a = crossing[0] - clear.dilation;
                    const b = crossing[1] + clear.dilation;
                    if (b <= from or a >= clear.right) continue;
                    if (cut) |*found| {
                        if (a > found[1]) {
                            clear.pending = crossing;
                            break;
                        }
                        found[1] = @max(found[1], b);
                        continue;
                    }
                    cut = .{ a, b };
                }
                if (cut) |found| {
                    clear.is_cut = true;
                    clear.from = found[1];
                    if (found[0] - from > clear.dilation) return .{ from, found[0] };
                    continue;
                }
                clear.from = null;
                if (!clear.is_cut or clear.right - from > clear.dilation) return .{ from, clear.right };
            }
            return null;
        }
    };
}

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

/// The units of a paragraph among `units` that stand inside its element
/// `outer`, whose subtree ends before `end`, or all where `outer` is 0.
fn unitsInside(units: []const inline_layout.Unit, outer: u32, end: u32) []const inline_layout.Unit {
    if (outer == 0) return units;
    const from = std.sort.lowerBound(inline_layout.Unit, units, outer, orderUnit);
    const to = std.sort.lowerBound(inline_layout.Unit, units, end, orderUnit);
    return units[from..to];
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
    // The baselines, sizes and metrics of pages that WebKitGTK 2.54 drew.
    const inter: text.DecorationMetrics = .{ .strikeout_position = 671.0 / 2048.0, .strikeout_thickness = 140.0 / 2048.0, .underline_position = 348.0 / 2048.0, .underline_thickness = 140.0 / 2048.0 };
    const Case = struct { kind: Kind, size: f32, baseline: f32, ascent: f32, declared: TextDecoration = .{}, inherited: Inherited = .{}, placed: Placed };
    const cases = [_]Case{
        .{ .kind = .underline, .size = 14, .baseline = 20, .ascent = 14, .placed = .{ .top = 21, .thickness = 1 } },
        .{ .kind = .underline, .size = 17, .baseline = 233, .ascent = 16, .placed = .{ .top = 234, .thickness = 2 } },
        .{ .kind = .underline, .size = 20, .baseline = 224, .ascent = 19, .declared = .{ .thickness = .{ .percent = 0.2 } }, .placed = .{ .top = 225, .thickness = 4 } },
        // css-text-decor-4 §2.4 has a length take the nearest device pixel.
        .{ .kind = .underline, .size = 14, .baseline = 20, .ascent = 14, .declared = .{ .thickness = .{ .length = 2.3 } }, .placed = .{ .top = 21, .thickness = 2 } },
        .{ .kind = .underline, .size = 14, .baseline = 20, .ascent = 14, .declared = .{ .thickness = .{ .length = 0.2 } }, .placed = .{ .top = 21, .thickness = 1 } },
        .{ .kind = .underline, .size = 20, .baseline = 20, .ascent = 19, .declared = .{ .thickness = .{ .sum = .{ .px = 2, .percent = 0.1 } } }, .inherited = .{ .underline_offset = .{ .sum = .{ .px = -4, .percent = 0.5 } } }, .placed = .{ .top = 26, .thickness = 4 } },
        .{ .kind = .underline, .size = 14, .baseline = 290, .ascent = 14, .declared = .{ .thickness = .{ .length = 3 } }, .inherited = .{ .underline_offset = .{ .length = 3 } }, .placed = .{ .top = 293, .thickness = 3 } },
        .{ .kind = .underline, .size = 20, .baseline = 20, .ascent = 19, .declared = .{ .thickness = .from_font }, .placed = .{ .top = 21, .thickness = 1 } },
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

test "an underline leaves a gap a thickness wide around the ink it crosses" {
    const Crossings = struct {
        left: []const [2]f32,

        pub fn next(crossings: *@This()) error{}!?[2]f32 {
            if (crossings.left.len == 0) return null;
            defer crossings.left = crossings.left[1..];
            return crossings.left[0];
        }
    };
    var crossings: Crossings = .{ .left = &.{ .{ 10, 18 }, .{ 19, 23 }, .{ 40, 48 } } };
    var clear: Clear(Crossings) = .init(&crossings, 1, 0, 60);
    try testing.expectEqual([2]f32{ 0, 9 }, (try clear.next()).?);
    try testing.expectEqual([2]f32{ 24, 39 }, (try clear.next()).?);
    try testing.expectEqual([2]f32{ 49, 60 }, (try clear.next()).?);
    try testing.expectEqual(null, try clear.next());
    var close: Crossings = .{ .left = &.{ .{ 2, 10 }, .{ 12, 20 } } };
    var crowded: Clear(Crossings) = .init(&close, 1, 0, 22);
    try testing.expectEqual([2]f32{ 21, 22 }, (try crowded.next()) orelse [2]f32{ 21, 22 });
    // A line that crosses no ink shows whole, however short it is.
    var apart: Crossings = .{ .left = &.{} };
    var short: Clear(Crossings) = .init(&apart, 40, 0, 20);
    try testing.expectEqual([2]f32{ 0, 20 }, (try short.next()).?);
    try testing.expectEqual(null, try short.next());
}

const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

/// Text at 16 pixels, whose testing font draws each glyph as a box half
/// as wide, standing on the baseline as tall as three quarters of it, in a
/// box that decorates it as `Props` says, in red.
const Decorated = struct {
    pub const Props = struct {
        decoration: ?TextDecoration,
        bytes: []const u8 = "abc",
        /// Whether the text is in a box inside the decorated one.
        is_nested: bool = false,
        /// The background of that box.
        nested_background: Color = .transparent,
        /// The classes of the page and of the decorated box, for a sheet.
        page_classes: []const Tape.Class = &.{},
        classes: []const Tape.Class = &.{},
    };

    pub fn render(_: *Decorated, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .classes = props.page_classes });
        defer ui.close(page);
        const box = ui.open(.{ .classes = props.classes });
        defer ui.close(box);
        ui.styleText(.{ .size = 16, .color = .rgb(0xff0000) });
        if (props.decoration) |declared| ui.decorateText(declared);
        const inner = if (props.is_nested) ui.open(.{ .background = props.nested_background }) else null;
        if (props.is_nested) ui.styleText(.{ .color = .rgb(0x0000ff) });
        ui.write(props.bytes, .{});
        if (inner) |node| ui.close(node);
    }
};

fn quadsOf(props: Decorated.Props) ![]Record {
    return quadsWith(props, null);
}

/// The quads of `Decorated` in a window that reads `sheet`.
fn quadsWith(props: Decorated.Props, sheet: ?[]const u8) ![]Record {
    var window: TestWindow = try .init(testing.allocator, testing.io, Decorated, props, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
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
    const quads = try quadsOf(.{ .decoration = both, .is_nested = true });
    defer testing.allocator.free(quads);
    // The text's baseline is 12 below its top at 10, and its three glyphs
    // are 24 wide. The underline is a pixel below the baseline, and the line
    // through a third of the ascent above it.
    try testing.expectEqual(2, quads.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 23, .w = 24, .h = 1 }, quads[0].rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 18, .w = 24, .h = 1 }, quads[1].rect);
    for (quads) |quad| try testing.expectEqual(Color.rgb(0xff0000), quad.color);
}

/// A paragraph that a sheet styles by the class `lead`.
const Lettered = struct {
    pub const Props = struct {};

    pub fn render(_: *Lettered, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .classes = &.{.fromName("lead")}, .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.write("ab cd", .{});
    }
};

test "the underline of a paragraph runs under its first letter and both parts of a text that its first line ends in (css-text-decor-4 §2)" {
    const sheet =
        \\.lead { font-size: 16px; color: #ff0000; text-decoration: underline; text-decoration-skip-ink: none }
        \\.lead::first-letter { color: #0000ff } .lead::first-line { color: #00ff00 }
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Lettered, .{}, .{ .size = .{ .w = 20, .h = 60 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind != .quad) continue;
        try testing.expectEqual(Color.rgb(0xff0000), record.color);
        try rects.append(testing.allocator, record.rect);
    }
    try testing.expectEqualSlices(Rect, &.{
        .{ .x = 0, .y = 13, .w = 8, .h = 1 },
        .{ .x = 8, .y = 13, .w = 8, .h = 1 },
        .{ .x = 0, .y = 29, .w = 16, .h = 1 },
    }, rects.items);
}

test "a first line and a first letter draw lines across what each holds, in its color (css-pseudo-4 §2.1.2, §2.2.3)" {
    const sheet =
        \\.lead { font-size: 16px; color: #ff0000; text-decoration-skip-ink: none }
        \\.lead::first-line { color: #00ff00; text-decoration: underline }
        \\.lead::first-letter { color: #0000ff; text-decoration: line-through }
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Lettered, .{}, .{ .size = .{ .w = 20, .h = 60 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    const Line = struct { rect: Rect, color: Color };
    var lines: std.ArrayList(Line) = .empty;
    defer lines.deinit(testing.allocator);
    for (records) |record| if (record.kind == .quad) try lines.append(testing.allocator, .{ .rect = record.rect, .color = record.color });
    // "ab" is the first line and "cd" the second, which no line crosses.
    try testing.expectEqualSlices(Line, &.{
        .{ .rect = .{ .x = 0, .y = 13, .w = 8, .h = 1 }, .color = .rgb(0x00ff00) },
        .{ .rect = .{ .x = 8, .y = 13, .w = 8, .h = 1 }, .color = .rgb(0x00ff00) },
        .{ .rect = .{ .x = 0, .y = 8, .w = 8, .h = 1 }, .color = .rgb(0x0000ff) },
    }, lines.items);
}

test "an underline raised into the glyphs skips their ink" {
    const raised: TextDecoration = .{ .line = .{ .underline = true }, .underline_offset = .{ .length = -2 } };
    const quads = try quadsOf(.{ .decoration = raised, .bytes = "a b" });
    defer testing.allocator.free(quads);
    // The glyphs stand from 10 to 18 and from 26 to 34, and the line keeps
    // what lies a pixel clear of both.
    try testing.expectEqual(1, quads.len);
    try testing.expectEqual(Rect{ .x = 19, .y = 20, .w = 6, .h = 1 }, quads[0].rect);

    const crossing: TextDecoration = .{ .line = .{ .underline = true }, .underline_offset = .{ .length = -2 }, .skip_ink = .none };
    const crossed = try quadsOf(.{ .decoration = crossing, .bytes = "a b" });
    defer testing.allocator.free(crossed);
    try testing.expectEqual(1, crossed.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .w = 24, .h = 1 }, crossed[0].rect);
}

test "an underline that is drawn again reads no bitmap again, until the atlas starts over" {
    const raised: TextDecoration = .{ .line = .{ .underline = true }, .underline_offset = .{ .length = -2 } };
    var window: TestWindow = try .init(testing.allocator, testing.io, Decorated, .{ .decoration = raised, .bytes = "a b aa" }, .{});
    defer window.deinit();
    try window.frame();
    const stack = &window.text.stack;
    const drawn = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(drawn);
    for ([_]bool{ false, true }) |is_cleared| {
        const calls = stack.rasterize_calls;
        if (is_cleared) window.text.atlas.clear();
        window.core.allowKeep(0);
        window.invalidate();
        try window.frame();
        try testing.expectEqual(is_cleared, stack.rasterize_calls != calls);
        const again = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(again);
        try testing.expectEqual(drawn.len, again.len);
        for (drawn, again) |a, b| if (a.kind == .quad) try testing.expectEqual(a.rect, b.rect);
    }
}

test "an overline skips the ink of the glyphs that rise into it, as WebKit skips it, and a line through skips none" {
    // The testing font's glyphs are boxes as tall as its ascent, whose top
    // the overline sits on, at 10.
    const over: TextDecoration = .{ .line = .{ .overline = true } };
    const quads = try quadsOf(.{ .decoration = over, .bytes = "a b" });
    defer testing.allocator.free(quads);
    try testing.expectEqual(1, quads.len);
    try testing.expectEqual(Rect{ .x = 19, .y = 10, .w = 6, .h = 1 }, quads[0].rect);

    const crossing: TextDecoration = .{ .line = .{ .overline = true }, .skip_ink = .none };
    const crossed = try quadsOf(.{ .decoration = crossing, .bytes = "a b" });
    defer testing.allocator.free(crossed);
    try testing.expectEqual(1, crossed.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 24, .h = 1 }, crossed[0].rect);

    const through: TextDecoration = .{ .line = .{ .line_through = true } };
    const struck = try quadsOf(.{ .decoration = through, .bytes = "a b" });
    defer testing.allocator.free(struck);
    try testing.expectEqual(1, struck.len);
    try testing.expectEqual(24, struck[0].rect.w);
}

test "a sheet's text-decoration draws as Ui.decorateText does, in the element's color, and its underline takes the offset an element around sets" {
    const sheet =
        \\.under { text-decoration: underline }
        \\.struck { text-decoration: line-through #00ff00 }
        \\.thick { text-decoration-line: underline; text-decoration-thickness: 2px }
        \\.raised { text-underline-offset: -2px }
        \\.summed { text-decoration: underline calc(25% - 1px); text-underline-offset: calc(0.5em + 25% - 8px) }
    ;
    const summed = try quadsWith(.{ .decoration = null, .classes = &.{.fromName("summed")} }, sheet);
    defer testing.allocator.free(summed);
    try testing.expectEqual(1, summed.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 26, .w = 24, .h = 3 }, summed[0].rect);

    const under = try quadsWith(.{ .decoration = null, .classes = &.{.fromName("under")} }, sheet);
    defer testing.allocator.free(under);
    try testing.expectEqual(1, under.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 23, .w = 24, .h = 1 }, under[0].rect);
    try testing.expectEqual(Color.rgb(0xff0000), under[0].color);

    const struck = try quadsWith(.{ .decoration = null, .classes = &.{.fromName("struck")} }, sheet);
    defer testing.allocator.free(struck);
    try testing.expectEqual(1, struck.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 18, .w = 24, .h = 1 }, struck[0].rect);
    try testing.expectEqual(Color.rgb(0x00ff00), struck[0].color);

    const thick = try quadsWith(.{ .decoration = null, .classes = &.{.fromName("thick")} }, sheet);
    defer testing.allocator.free(thick);
    try testing.expectEqual(1, thick.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 23, .w = 24, .h = 2 }, thick[0].rect);

    // The page hands its offset down to the box, whose underline then
    // rises into the glyphs and skips their ink, as the one `Ui` declares.
    const raised = try quadsWith(.{ .decoration = null, .bytes = "a b", .page_classes = &.{.fromName("raised")}, .classes = &.{.fromName("under")} }, sheet);
    defer testing.allocator.free(raised);
    try testing.expectEqual(1, raised.len);
    try testing.expectEqual(Rect{ .x = 19, .y = 20, .w = 6, .h = 1 }, raised[0].rect);
}

test "text-decoration-inset moves the ends of a line in or out, and one longer than the text leaves none" {
    const sheet =
        \\.under { text-decoration: underline; text-decoration-inset: 4px -6px }
        \\.even { text-decoration: underline; text-decoration-inset: calc(25% + 1px) }
        \\.auto { text-decoration: underline; text-decoration-inset: auto }
        \\.gone { text-decoration: underline; text-decoration-inset: 12px }
    ;
    const cases = [_]struct { Tape.Class, []const [2]f32 }{
        .{ .fromName("under"), &.{.{ 14, 26 }} }, .{ .fromName("even"), &.{.{ 17, 10 }} },
        .{ .fromName("auto"), &.{.{ 11, 22 }} },  .{ .fromName("gone"), &.{} },
    };
    inline for (cases) |case| {
        const quads = try quadsWith(.{ .decoration = null, .classes = &.{case[0]} }, sheet);
        defer testing.allocator.free(quads);
        try testing.expectEqual(case[1].len, quads.len);
        for (quads, case[1]) |quad, expected| try testing.expectEqual(expected, [2]f32{ quad.rect.x, quad.rect.w });
    }
}

test "dots and dashes start at the text and repeat by the thickness" {
    const dotted: TextDecoration = .{ .line = .{ .underline = true }, .style = .dotted, .thickness = .{ .length = 2 } };
    const dots = try quadsOf(.{ .decoration = dotted });
    defer testing.allocator.free(dots);
    // 24 pixels of text take a dot of 2 every 4.
    try testing.expectEqual(6, dots.len);
    for (dots, 0..) |dot, i| try testing.expectEqual(Rect{ .x = 10 + 4 * @as(f32, @floatFromInt(i)), .y = 23, .w = 2, .h = 2 }, dot.rect);

    const dashed: TextDecoration = .{ .line = .{ .underline = true }, .style = .dashed, .thickness = .{ .length = 2 } };
    const dashes = try quadsOf(.{ .decoration = dashed });
    defer testing.allocator.free(dashes);
    try testing.expectEqual(3, dashes.len);
    try testing.expectEqual(Rect{ .x = 18, .y = 23, .w = 4, .h = 2 }, dashes[1].rect);
}

/// Where the records of the lines and the glyphs of `Decorated` stand in
/// the order a renderer draws them: the index of its underline, overline
/// and line through, each a red quad one pixel tall, of its first and last
/// glyph, and of the green background inside, or null for each that is not
/// there.
const Order = struct {
    underline: ?usize = null,
    overline: ?usize = null,
    line_through: ?usize = null,
    first_glyph: ?usize = null,
    last_glyph: ?usize = null,
    background: ?usize = null,

    fn of(records: []const Record) Order {
        var order: Order = .{};
        for (records, 0..) |record, i| {
            if (record.kind == .glyph) {
                order.first_glyph = order.first_glyph orelse i;
                order.last_glyph = i;
            }
            if (record.kind != .quad) continue;
            if (std.meta.eql(record.color, Color.rgb(0x00ff00))) order.background = i;
            if (!std.meta.eql(record.color, Color.rgb(0xff0000)) or record.rect.h != 1) continue;
            if (record.rect.y == 23) order.underline = i else if (record.rect.y == 18) order.line_through = i else order.overline = i;
        }
        return order;
    }
};

test "an underline and an overline paint under the glyphs and over a background inside, and a line through over the glyphs" {
    // CSS 2.2 Appendix E step 7.2.1.4.1.1 and css-text-decor-3 §2.6.
    const all: TextDecoration = .{ .line = .{ .underline = true, .overline = true, .line_through = true }, .skip_ink = .none };
    var window: TestWindow = try .init(testing.allocator, testing.io, Decorated, .{ .decoration = all, .is_nested = true, .nested_background = .rgb(0x00ff00) }, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    const order: Order = .of(records);
    try testing.expect(order.background.? < order.underline.?);
    try testing.expect(order.background.? < order.overline.?);
    try testing.expect(order.underline.? < order.first_glyph.?);
    try testing.expect(order.overline.? < order.first_glyph.?);
    try testing.expect(order.last_glyph.? < order.line_through.?);
}

/// A paragraph whose inline block underlines its own two lines in red.
const InlineBlockLines = struct {
    pub const Props = struct {};

    pub fn render(_: *InlineBlockLines, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16, .color = .rgb(0xff0000) });
        ui.write("ab", .{});
        const block = ui.openParagraph(.{ .display = .inline_block, .width = .{ .fixed = 16 } }, .{});
        ui.decorateText(.{ .line = .{ .underline = true }, .skip_ink = .none });
        ui.write("cd ef", .{});
        ui.closeParagraph(block);
    }
};

test "an inline block's underline follows the lines of its own paragraph (css-text-decor-3 §2.1, CSS 2.2 §9.2.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, InlineBlockLines, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var quads: std.ArrayList(Record) = .empty;
    defer quads.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .quad) try quads.append(testing.allocator, record);
    }
    // "cd" and "ef" stand on two lines of 16 after "ab", and each has its
    // line a pixel below its baseline.
    try testing.expectEqual(2, quads.items.len);
    try testing.expectEqual(Rect{ .x = 26, .y = 23, .w = 16, .h = 1 }, quads.items[0].rect);
    try testing.expectEqual(Rect{ .x = 26, .y = 39, .w = 16, .h = 1 }, quads.items[1].rect);
}

/// A row that underlines its text, with an inline block as its item.
const InlineBlockItem = struct {
    pub const Props = struct {};

    pub fn render(_: *InlineBlockItem, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(row);
        ui.decorateText(.{ .line = .{ .underline = true }, .skip_ink = .none });
        const item = ui.open(.{ .display = .inline_block });
        defer ui.close(item);
        ui.write("ab", .{});
    }
};

test "an inline block that is an item of a flexbox takes the underline around it (css-text-decor-3 §2.1, css-display-3 §2.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, InlineBlockItem, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| if (record.kind == .quad) {
        count += 1;
    };
    try testing.expectEqual(1, count);
}

/// A paragraph that underlines its text of 32 pixels, the last two letters
/// of which are half as large in a box that `super` raises.
const RaisedInside = struct {
    pub const Props = struct {};

    pub fn render(_: *RaisedInside, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 32, .color = .rgb(0xff0000) });
        ui.decorateText(.{ .line = .{ .underline = true }, .skip_ink = .none });
        ui.write("ab", .{});
        const raised = ui.open(.{});
        ui.alignInline(.super);
        ui.styleText(.{ .size = 16 });
        ui.write("cd", .{});
        ui.close(raised);
    }
};

test "an underline keeps its place and its thickness under a box raised inside the decorating box (css-text-decor-4 §2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, RaisedInside, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var quads: std.ArrayList(Record) = .empty;
    defer quads.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .quad) try quads.append(testing.allocator, record);
    }
    // "ab" is 32 wide and "cd" 16. The paragraph's baseline is 24 below
    // its top at 10, and its line is two pixels thick, a sixteenth of its
    // font size, a pixel below that. It runs on under the raised letters,
    // whose own font would draw it one pixel thick below their baseline.
    try testing.expectEqual(2, quads.items.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 35, .w = 32, .h = 2 }, quads.items[0].rect);
    try testing.expectEqual(Rect{ .x = 42, .y = 35, .w = 16, .h = 2 }, quads.items[1].rect);
}

const Beside = struct {
    pub const Props = struct {};

    pub fn render(_: *Beside, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .{ .fixed = 100 }, .direction = .column });
        defer ui.close(page);
        const column = ui.open(.{ .direction = .column });
        defer ui.close(column);
        ui.styleText(.{ .size = 16 });
        const lined = ui.open(.{});
        ui.decorateText(.{ .line = .{ .underline = true } });
        ui.write("ab cd", .{ .wrap = .words });
        ui.close(lined);
        const other = ui.open(.{});
        defer ui.close(other);
        ui.write("a text that wraps", .{ .wrap = .words });
    }
};

test "an underline follows the rows its text shows, whatever width layout measured the text at last" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Beside, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .quad) continue;
        try testing.expectEqual(Rect{ .x = 0, .y = 13, .w = 40, .h = 1 }, record.rect);
        count += 1;
    }
    try testing.expectEqual(1, count);
}

const Wave = struct {
    pub const Props = struct { is_split: bool };

    pub fn render(_: *Wave, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 17, .color = .rgb(0xff0000) });
        ui.decorateText(.{ .line = .{ .underline = true }, .style = .wavy, .skip_ink = .none });
        if (!props.is_split) return ui.write("abcd", .{});
        ui.write("a", .{});
        const inner = ui.open(.{});
        defer ui.close(inner);
        ui.write("bcd", .{});
    }
};

test "a wave has no break where a box starts inside the decorating box" {
    var waves: [2]std.ArrayList(Record) = @splat(.empty);
    defer for (&waves) |*wave| wave.deinit(testing.allocator);
    for ([_]bool{ false, true }, &waves) |is_split, *wave| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Wave, .{ .is_split = is_split }, .{ .size = .{ .w = 100, .h = 60 } });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        for (records) |record| {
            if (record.kind == .quad) try wave.append(testing.allocator, record);
        }
    }
    try testing.expect(waves[0].items.len != 0);
    try testing.expectEqualSlices(Record, waves[0].items, waves[1].items);
}

const Boxless = struct {
    pub const Props = struct {};

    pub fn render(_: *Boxless, ui: *Ui, _: Props) !void {
        const around = ui.open(.{ .width = .fill, .padding = .all(10) });
        defer ui.close(around);
        ui.decorateText(.{ .line = .{ .underline = true }, .color = .rgb(0x0000ff) });
        const boxless = ui.open(.{ .display = .contents });
        defer ui.close(boxless);
        ui.decorateText(.{ .line = .{ .underline = true }, .color = .rgb(0xff0000) });
        const inner = ui.open(.{});
        defer ui.close(inner);
        ui.write("abc", .{});
    }
};

test "an element that makes no box draws no line, and lets through those of the box around it (css-display-3 §2.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Boxless, .{}, .{ .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .quad) continue;
        try testing.expectEqual(Color.rgb(0x0000ff), record.color);
        count += 1;
    }
    try testing.expectEqual(1, count);
}

/// An element placed absolutely that underlines its text in red, and one in
/// flow that underlines its own in blue and holds a child placed
/// absolutely, whose text the line does not reach.
const Positioned = struct {
    pub const Props = struct {};

    pub fn render(_: *Positioned, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .position = .relative });
        defer ui.close(page);
        {
            const placed = ui.open(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 60 }, .left = .{ .fixed = 10 } } });
            defer ui.close(placed);
            ui.styleText(.{ .size = 16, .color = .rgb(0xff0000) });
            ui.decorateText(.{ .line = .{ .underline = true } });
            ui.write("abc", .{});
        }
        const box = ui.open(.{});
        defer ui.close(box);
        ui.styleText(.{ .size = 16, .color = .rgb(0x0000ff) });
        ui.decorateText(.{ .line = .{ .underline = true } });
        ui.write("de", .{});
        const child = ui.open(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 30 }, .left = .{ .fixed = 10 } } });
        defer ui.close(child);
        ui.write("fghij", .{});
    }
};

test "a positioned element draws its own lines, and the lines of an element around one do not reach it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Positioned, .{}, .{ .size = .{ .w = 120, .h = 100 } });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var red: std.ArrayList(Rect) = .empty;
    defer red.deinit(testing.allocator);
    var blue: std.ArrayList(Rect) = .empty;
    defer blue.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind != .quad) continue;
        if (std.meta.eql(record.color, Color.rgb(0xff0000))) try red.append(testing.allocator, record.rect);
        if (std.meta.eql(record.color, Color.rgb(0x0000ff))) try blue.append(testing.allocator, record.rect);
    }
    // css-text-decor-3 §2.1: a box out of flow takes no line of the
    // element around it, and draws its own.
    try testing.expectEqual(1, red.items.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 73, .w = 24, .h = 1 }, red.items[0]);
    try testing.expectEqual(1, blue.items.len);
    try testing.expectEqual(Rect{ .x = 10, .y = 23, .w = 16, .h = 1 }, blue.items[0]);
}

const Harness = @import("../testing/Harness.zig");

/// Two links at 10, 10 and 10, 38 whose texts "abc" are 16 pixels, which
/// the testing font draws 24 wide with their baselines at 22 and 50, so
/// that their underlines lie at 23 and 51. The sheet gives them their
/// colors, lines and motions.
const Links = struct {
    pub const Props = struct {
        renders: *u32,
    };

    pub fn render(_: *Links, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 12 });
        defer ui.close(page);
        inline for (.{ "a", "b" }) |name| {
            const link = ui.open(.{ .id = .named(name), .classes = &.{.named(name)} });
            defer ui.close(link);
            ui.styleText(.{ .size = 16 });
            ui.write("abc", .{});
        }
    }
};

/// The color of the line that `driver` draws at `rect`.
fn lineColor(driver: *const Harness.Driver, rect: Rect) !Color {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, rect)) return record.color;
    }
    return error.TestExpectedLine;
}

test "a restyle that gives an element the decoration a motion writes for another keeps its own" {
    // The animation starts at the green a declares, and b's hover gives b an
    // underline in that green, which must not share the decoration of a, since
    // the animation writes it.
    const sheet =
        \\@keyframes lines { from { text-decoration-color: #00ff00 } to { text-decoration-color: #0000ff } }
        \\.a { text-decoration: underline #00ff00; animation: lines 1s linear }
        \\.b { color: #ff0000 }
        \\.b:hover { text-decoration: underline #00ff00 }
    ;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Links, .{ .renders = &renders }, .{ .size = .{ .w = 100, .h = 80 }, .sheet = sheet });
    const a_line: Rect = .{ .x = 10, .y = 23, .w = 24, .h = 1 };
    const b_line: Rect = .{ .x = 10, .y = 51, .w = 24, .h = 1 };
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0x00ff00), try lineColor(driver, a_line));
    try driver.hover(.{ .id = .named("b") });
    try testing.expectEqual(Color.rgb(0x00ff00), try lineColor(driver, b_line));
    try harness.advance(.fromMilliseconds(500));
    // Half way from green to blue in gamma-encoded sRGB, as css-color-4
    // §12 mixes the legacy colors.
    try testing.expectEqual(Color.rgb(0x008080), try lineColor(driver, a_line));
    try testing.expectEqual(Color.rgb(0x00ff00), try lineColor(driver, b_line));
    try testing.expectEqual(1, renders);
}

test "the mark of a mistake is a wave that nothing else of the element changes (css-text-decor-4 §2.1, §2.7)" {
    for ([_][2][]const u8{
        .{ "text-decoration: spelling-error 3px dotted blue; text-decoration-inset: 4px", "text-decoration: underline wavy #ff0000" },
        .{ "text-decoration-line: grammar-error; text-decoration-color: blue", "text-decoration: underline wavy #008000" },
    }) |pair| {
        errdefer std.debug.print("{s}\n", .{pair[0]});
        var records: [2][]Record = undefined;
        for (pair, &records, 0..) |declarations, *kept, at| {
            const sheet = try testing.allocator.print(".page {{ {s} }} .box {{ {s} }}", .{ if (at == 0) "text-underline-offset: 9px" else "", declarations });
            defer testing.allocator.free(sheet);
            var window: TestWindow = try .init(testing.allocator, testing.io, Decorated, .{ .decoration = null, .page_classes = &.{.named("page")}, .classes = &.{.named("box")} }, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet });
            defer window.deinit();
            try window.frame();
            kept.* = try window.renderer.records(testing.allocator);
        }
        defer for (records) |kept| testing.allocator.free(kept);
        try testing.expect(records[0].len > 3);
        try testing.expectEqualSlices(Record, records[1], records[0]);
    }
}
