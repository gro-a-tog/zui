//! The typographic pseudo-elements of css-pseudo-4 §2 in a paragraph's
//! content, lines and records: the first line, whose look reaches each run
//! on it that takes that look from the paragraph, and the first letter, a
//! box of its own around the first typographic letter unit and the
//! punctuation beside it, as `css/cascade/typographic.zig` computed them
//! into `layout.inline.Firsts`.
//!
//! Building the content of such a paragraph splits a run at the end of a
//! first line whose look moves glyphs and around the first letter, and
//! gives each part the look of its pseudo-element (`Unit.pseudo`) and the
//! metrics of its font. A first line whose look moves glyphs is laid out
//! twice, as `text/element.zig` asks: once with every run in its look,
//! which says where it ends, as WebKit lays a first line out in the first
//! line's style, and once with only the runs before that end in the look,
//! and the break there forced. A first letter that floats leaves the line
//! as a float of its own, shaped apart. A first line whose look only
//! colors builds the content once, and paint alone gives it its color.
//!
//! Paint takes the first line's color for the records of the first line
//! of each run that takes its color from the paragraph, and the first
//! letter's for the letter's, and paints the first line's background and
//! the box of a first letter that floats.
//!
//! The scan of the first letter reads the text a grapheme cluster at a
//! time, as `edit/grapheme.zig`'s iterator hands them out, modelled on
//! std/unicode.zig's `Utf8Iterator`. The rest extends `text/element.zig`,
//! whose functions call these out of line, so that a paragraph with
//! neither pseudo-element pays one test.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const geometry = @import("../geometry.zig");
const grapheme = @import("../edit/grapheme.zig");
const utf8 = @import("../edit/utf8.zig");
const inline_layout = @import("../layout/inline.zig");
const scene = @import("../scene.zig");
const text = @import("../text.zig");
const Tape = @import("../Tape.zig");
const element = @import("element.zig");
const style = @import("../style.zig");
const text_spacing = @import("spacing.zig");
const transform = @import("transform.zig");
const text_system = @import("system.zig");
const Firsts = inline_layout.Firsts;
const Typographic = inline_layout.Typographic;
const Unit = inline_layout.Unit;

/// The first letter of `bytes`, the text of a paragraph's first run, as
/// the offset of its first byte and one past its last: the punctuation
/// before the first typographic letter unit, the unit, which is one
/// grapheme cluster, and the punctuation after it (css-pseudo-4 §2.4), with
/// the white space between them but none before or after. Punctuation is
/// what WebKit takes: the General_Category Ps, Pe, Pi, Pf and Po. Null when
/// no letter unit follows the punctuation.
pub fn letterRange(bytes: []const u8) ?[2]u32 {
    var clusters = grapheme.iterator(bytes);
    while (clusters.peek()) |cluster| {
        if (!isSpace(cluster)) break;
        _ = clusters.next();
    }
    const start = clusters.index;
    while (clusters.peek()) |cluster| {
        if (!isSpace(cluster) and !isPunctuation(cluster)) break;
        _ = clusters.next();
    }
    _ = clusters.next() orelse return null;
    var end = clusters.index;
    while (clusters.next()) |cluster| {
        if (isPunctuation(cluster)) {
            end = clusters.index;
        } else if (!isSpace(cluster)) break;
    }
    return .{ @intCast(start), @intCast(end) };
}

/// Whether `cluster` is white space as WebKit skips it before a first
/// letter: a space, a tab, a line feed, a carriage return or a no-break
/// space.
fn isSpace(cluster: []const u8) bool {
    return switch (utf8.decodeFirst(cluster).value) {
        ' ', '\t', '\n', '\r', 0xa0 => true,
        else => false,
    };
}

/// Whether `cluster` is punctuation a first letter takes with it.
fn isPunctuation(cluster: []const u8) bool {
    return switch (uucode.get(.general_category, utf8.decodeFirst(cluster).value)) {
        .punctuation_open,
        .punctuation_close,
        .punctuation_initial_quote,
        .punctuation_final_quote,
        .punctuation_other,
        => true,
        else => false,
    };
}

/// `run`, a run of the paragraph at element `paragraph` whose anchor is
/// `anchor`, as it stands on the first line, whose look is `look`: each
/// value of the look reaches the run where the run takes that value from
/// the paragraph, since an inline box around it that sets its own stands
/// between it and the first line (§2.3.3). A run tells where its color
/// comes from, and for its font, its size and its line height it takes
/// them from the paragraph when it holds the paragraph's.
pub fn lineRun(look: inline_layout.FirstLook, anchor: Tape.Text, paragraph: u32, run: Tape.Text) Tape.Text {
    var made = run;
    if (look.size) |size| {
        if (!run.own.size and run.size == anchor.size) made.size = size;
    }
    if (look.weight) |weight| {
        if (!run.own.weight and run.font.weight == anchor.font.weight) made.font.weight = weight;
    }
    if (look.line_height) |line_height| {
        if (!run.own.line_height and run.line_height == anchor.line_height) made.line_height = line_height;
    }
    if (look.color) |color| {
        if (isColorHanded(run, paragraph)) made.color = color;
    }
    if (look.family) |family| {
        if (!run.own.font and run.font.family == anchor.font.family) made.font.family = family;
    }
    return made;
}

/// The spacing of `run` as it stands on a first line whose look is `look`,
/// in a paragraph whose own spacing is `anchor`: each property of the look
/// where the run holds the paragraph's, as `lineRun` gives the font.
fn lineSpacing(look: inline_layout.FirstLook, anchor: style.TextSpacing, run: style.TextSpacing) style.TextSpacing {
    var made = run;
    if (look.letter_spacing) |letter| {
        if (run.letter_spacing == anchor.letter_spacing) made.letter_spacing = letter;
    }
    if (look.word_spacing) |word| {
        if (std.meta.eql(run.word_spacing, anchor.word_spacing)) made.word_spacing = word;
    }
    if (look.text_transform) |case| {
        if (std.meta.eql(run.text_transform, anchor.text_transform)) made.text_transform = case;
    }
    return made;
}

/// The spacing and the case that `run`, a run of a tape whose window's
/// table is `table`, takes from the elements around it.
fn spacingOfRun(tape: *const Tape, run: Tape.Text) style.TextSpacing {
    if (run.spacing == .none) return .none;
    return tape.spacings.?.get(run.spacing);
}

/// The spacing and the case that unit `unit` of the paragraph `declared`
/// of `tape` shapes and shows with: its element's run's, with the look of
/// its pseudo-element put over it as `runOf` puts the font.
pub noinline fn spacingOf(tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, unit: Unit) style.TextSpacing {
    const run = tape.texts.items[tape.nodes.items(.payload)[declared.node + unit.element]];
    const own = spacingOfRun(tape, run);
    if (unit.pseudo == .none) return own;
    const on_line = if (firsts.line) |line| lineSpacing(line.look, spacingOfRun(tape, tape.texts.items[declared.anchor]), own) else own;
    if (unit.pseudo == .first_line) return on_line;
    return firsts.letter.?.look.spacingOver(on_line);
}

/// Whether either pseudo-element of `firsts` changes the case of the text,
/// which `appendRun` then shows.
pub fn isTransforming(firsts: Firsts) bool {
    if (firsts.line) |line| {
        if (line.look.isTransforming()) return true;
    }
    if (firsts.letter) |letter| {
        if (letter.look.isTransforming()) return true;
    }
    return false;
}

/// Appends to the text of `shaped` what the run at element `n` of the
/// paragraph `declared` shows, in a paragraph whose first line or first
/// letter changes the case, and ends the run's unit, the last, there. The
/// text before byte `line_end` of the paragraph's text stands on the first
/// line, and takes the case the first line gives the run, and the first
/// letter of the paragraph's first run the case the letter gives it; the
/// rest takes the run's own. Lines laid out to find where the first line
/// ends lay out every run in the first line's case, so the text before
/// that end is the same in both. Out of line, as `runOf` says.
pub noinline fn appendRun(gpa: Allocator, tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, n: u32, shaped: *inline_layout.Shaped, line_end: u32) Allocator.Error!void {
    const run = tape.texts.items[tape.nodes.items(.payload)[n]];
    const bytes = tape.textBytes(run);
    const own = spacingOfRun(tape, run);
    const anchor = spacingOfRun(tape, tape.texts.items[declared.anchor]);
    const on_line = if (firsts.line) |line| lineSpacing(line.look, anchor, own) else own;
    const text_out = &shaped.text;
    var from: usize = 0;
    if (text_out.items.len == 0 and firsts.letter != null) {
        if (letterRange(bytes)) |range| {
            const letter = firsts.letter.?.look.spacingOver(on_line);
            try transform.append(gpa, text_out, bytes[0..range[0]], on_line.text_transform);
            try transform.append(gpa, text_out, bytes[range[0]..range[1]], letter.text_transform);
            from = range[1];
        }
    }
    if (text_out.items.len < line_end) {
        var it: transform.Iterator = .init(bytes[from..], on_line.text_transform);
        var to = bytes.len;
        while (it.next()) |mapped| {
            if (text_out.items.len >= line_end) {
                to = from + mapped.start;
                break;
            }
            try transform.appendMapped(gpa, text_out, &mapped);
        }
        from = to;
    }
    try transform.append(gpa, text_out, bytes[from..], own.text_transform);
    shaped.units.items[shaped.units.items.len - 1].text_end = @intCast(text_out.items.len);
}

/// Whether `run` takes its color from the paragraph at element
/// `paragraph`, or from what is around it: whether no element between the
/// two, and not the run itself, set a color.
fn isColorHanded(run: Tape.Text, paragraph: u32) bool {
    return run.color_source <= paragraph;
}

/// The run that unit `unit` of the paragraph `declared` of `tape` shapes
/// and paints as: its element's run in the look of its pseudo-element. A
/// first letter stands on the first line, inside the inline boxes around
/// its run, so its look goes over the run as the first line gives it.
/// Out of line, as are the other functions `buildParagraph` calls for a
/// paragraph with a first line or a first letter, so that it builds every
/// other paragraph as it did.
pub noinline fn runOf(tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, unit: Unit) Tape.Text {
    const run = tape.texts.items[tape.nodes.items(.payload)[declared.node + unit.element]];
    if (unit.pseudo == .none) return run;
    const on_line = if (firsts.line) |line| lineRun(line.look, tape.texts.items[declared.anchor], declared.node, run) else run;
    if (unit.pseudo == .first_line) return on_line;
    return firsts.letter.?.look.apply(on_line);
}

/// Splits the units of paragraph `p`, which `buildParagraph` made from its
/// elements and has yet to shape, for what `firsts` gives the paragraph's
/// first line and first letter: a run around the first letter, and a run
/// across the end of a first line whose look moves glyphs, where
/// `Typographic.line_end` says it ends. Each part takes the look of its
/// pseudo-element and the metrics of its font, which shaping and the
/// height of a line read, and a first letter that floats becomes a float of
/// its own, shaped here. Out of line, as `runOf` says.
pub noinline fn splitUnits(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    firsts: Firsts,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const shaped = &kept.shaped;
    const typographic = &kept.typographic;
    const line: inline_layout.FirstLine = firsts.line orelse .{};
    const root = try element.boxMetrics(system, gpa, line.look.apply(tape.texts.items[declared.anchor]), scale);
    typographic.line_ascent = root.ascent;
    typographic.line_descent = root.descent;
    typographic.letter_unit = Typographic.none;
    typographic.letter_glyphs.clearRetainingCapacity();
    if (firsts.letter != null) {
        if (firstRun(shaped.units.items)) |u| {
            const unit = shaped.units.items[u];
            if (letterRange(shaped.text.items[unit.text_start..unit.text_end])) |range| {
                var at = u;
                if (range[0] != 0) {
                    try split(own_gpa, shaped, at, unit.text_start + range[0]);
                    at += 1;
                }
                try split(own_gpa, shaped, at, unit.text_start + range[1]);
                shaped.units.items[at].pseudo = .first_letter;
                typographic.letter_unit = @intCast(at);
            }
        }
    }
    if (line.look.isSized()) {
        const end = typographic.line_end;
        for (shaped.units.items, 0..) |unit, u| {
            if (unit.is_atomic or end <= unit.text_start or end >= unit.text_end or unit.pseudo != .none) continue;
            try split(own_gpa, shaped, u, end);
            break;
        }
        for (shaped.units.items) |*unit| {
            if (unit.pseudo == .none and !unit.is_atomic and unit.text_end <= end) unit.pseudo = .first_line;
        }
    }
    for (shaped.units.items) |*unit| {
        if (unit.pseudo == .none or unit.is_atomic) continue;
        const run = runOf(tape, declared, firsts, unit.*);
        const metrics = try element.boxMetrics(system, gpa, run, scale);
        unit.size = system.keySize(run.size * scale);
        unit.ascent = metrics.ascent;
        unit.descent = metrics.descent;
        unit.line_height = metrics.line_height;
    }
    if (typographic.letter_unit == Typographic.none) return;
    const letter = firsts.letter.?;
    if (letter.float != .none) {
        try floatLetter(system, gpa, tape, paragraphs, p, firsts, letter, scale);
    } else if (letter.hasBox() or hasFrame(letter)) {
        try boxLetter(system, gpa, tape, paragraphs, p, firsts, letter, scale);
    }
}

/// Whether the margins, the border or the padding of a first letter take
/// room on the line.
fn hasFrame(letter: inline_layout.FirstLetter) bool {
    const frame = frameOf(letter);
    return frame.left != 0 or frame.right != 0 or frame.top != 0 or frame.bottom != 0;
}

/// Gives the first letter of paragraph `p`, which does not float, an
/// inline box of its own around its unit, as css-pseudo-4 §2.2 makes
/// `::first-letter` an inline box: its border and padding grow its
/// fragment from its font's content area, its start and end edges and its
/// margins take room on the line, and `paintRun` paints its background and
/// border under its glyphs. The box is the run's element's, inside the box
/// around the run, and its edges stand in `edges` where its unit starts and
/// ends, inside the edges of the boxes around it.
fn boxLetter(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    firsts: Firsts,
    letter: inline_layout.FirstLetter,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const shaped = &paragraphs.kept.items[p].shaped;
    const u = paragraphs.kept.items[p].typographic.letter_unit;
    const unit = shaped.units.items[u];
    var made = try element.boxMetrics(system, gpa, runOf(tape, declared, firsts, unit), scale);
    const border = letter.border_widths;
    const padding = letter.padding;
    made.element = unit.element;
    made.parent = unit.box;
    made.vertical_align = letter.vertical_align;
    made.direction = shaped.boxes.items[unit.box].direction;
    made.padding = .{
        .top = (border.top + padding.top) * scale,
        .right = (border.right + padding.right) * scale,
        .bottom = (border.bottom + padding.bottom) * scale,
        .left = (border.left + padding.left) * scale,
    };
    made.margin_left = letter.margin.left * scale;
    made.margin_right = letter.margin.right * scale;
    const index: u32 = @intCast(shaped.boxes.items.len);
    try shaped.boxes.append(own_gpa, made);
    shaped.units.items[u].box = index;
    const edges = &paragraphs.edges;
    var at: usize = 0;
    while (at < edges.items.len and edges.items[at].offset <= unit.text_start) at += 1;
    try edges.insert(own_gpa, at, .{ .offset = unit.text_start, .box = index, .is_start = true });
    at += 1;
    while (at < edges.items.len and edges.items[at].offset < unit.text_end) at += 1;
    try edges.insert(own_gpa, at, .{ .offset = unit.text_end, .box = index, .is_start = false });
}

/// The first unit of a paragraph that is a run, or null: a first letter is
/// the first letter of the first run only, since an atomic inline before
/// it leaves the paragraph none (§2.4.2).
fn firstRun(units: []const Unit) ?usize {
    for (units, 0..) |unit, u| {
        if (unit.is_atomic) {
            if (unit.float != .none) continue;
            return null;
        }
        if (unit.text_end > unit.text_start) return u;
    }
    return null;
}

/// Splits unit `u` of `shaped` at byte `at`, which is inside it, into a
/// unit before `at` and one from it, of the same element and box.
fn split(gpa: Allocator, shaped: *inline_layout.Shaped, u: usize, at: u32) Allocator.Error!void {
    var after = shaped.units.items[u];
    if (at <= after.text_start or at >= after.text_end) return;
    after.text_start = at;
    shaped.units.items[u].text_end = at;
    try shaped.units.insert(gpa, u + 1, after);
}

/// Makes the first letter of paragraph `p` a float of its own: its unit
/// marks its place among the runs, as a float's does, and its glyphs are
/// shaped apart, with the margin box of its float, which its padding,
/// border and margins grow from one line of its font (CSS 2.2 §10.6.6).
fn floatLetter(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    firsts: Firsts,
    letter: inline_layout.FirstLetter,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const own_gpa = paragraphs.gpa;
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const typographic = &kept.typographic;
    const units = kept.shaped.units.items;
    const unit = &units[typographic.letter_unit];
    const run = runOf(tape, declared, firsts, unit.*);
    const px = run.size * scale;
    const bytes = kept.shaped.text.items[unit.text_start..unit.text_end];
    const device: text_spacing.Device = .of(spacingOf(tape, declared, firsts, unit.*), scale);
    // Inlined here, so that `buildParagraph` stays the one caller of
    // `System.item` that LLVM sees, and inlines it there as before.
    const ref = if (!device.isNone())
        try system.spacedItem(gpa, bytes, run.font, px, &.{}, 0, &.{}, device)
    else
        try @call(.always_inline, @TypeOf(system.*).item, .{ system, gpa, bytes, run.font, px, &.{}, 0, &.{} });
    const glyphs = system.lines.at(ref).glyphs;
    if (glyphs.len == 0) return;
    try typographic.letter_glyphs.appendSlice(own_gpa, glyphs);
    typographic.letter_size = system.keySize(px);
    var advance: f32 = 0;
    for (glyphs) |glyph| advance += glyph.advance;
    const metrics = try element.boxMetrics(system, gpa, run, scale);
    const frame = frameOf(letter);
    typographic.letter_extent = .{
        .w = advance + (frame.left + frame.right) * scale,
        .h = metrics.line_height + (frame.top + frame.bottom) * scale,
    };
    typographic.letter_ascent = metrics.ascent;
    typographic.letter_descent = metrics.descent;
    typographic.letter_line_height = metrics.line_height;
    var before: u32 = 0;
    for (units[0..typographic.letter_unit]) |other| before += @intFromBool(other.float != .none);
    typographic.letter_float = before;
    unit.* = .{
        .element = unit.element,
        .box = unit.box,
        .first = 0,
        .end = 0,
        .text_start = unit.text_start,
        .text_end = unit.text_end,
        .is_atomic = true,
        .float = letter.float,
        .pseudo = .first_letter,
    };
    // Layout sizes the floats of a paragraph that has some.
    try kept.lines.float_sizes.append(own_gpa, typographic.letter_extent);
}

/// What a first letter's margins, border and padding add to its glyphs on
/// each side, in logical pixels.
fn frameOf(letter: inline_layout.FirstLetter) geometry.Edges {
    const margin = letter.margin;
    const border = letter.border_widths;
    const padding = letter.padding;
    return .{
        .top = margin.top + border.top + padding.top,
        .right = margin.right + border.right + padding.right,
        .bottom = margin.bottom + border.bottom + padding.bottom,
        .left = margin.left + border.left + padding.left,
    };
}

/// The byte where the first line of a paragraph with `firsts` ends, as
/// building its content reads it: `Typographic.line_end` when the first
/// line's look moves glyphs, and `whole` when it only colors them, since
/// such a first line ends where the paragraph's lines break.
pub fn lineEnd(kept: *const inline_layout.Kept, firsts: Firsts) u32 {
    const line = firsts.line orelse return Typographic.whole;
    return if (line.look.isSized()) kept.typographic.line_end else Typographic.whole;
}

/// Whether paragraph `p`, whose lines were just laid out at `limit`, is to
/// be built and laid out again for where its first line ends, and steps
/// `Typographic.line_state` toward it. WebKit lays a first line out in the
/// first line's style (css-pseudo-4 §2.3.2), so a look that moves glyphs
/// moves its break. Lines laid out with every run in that look give the
/// byte where the first line ends; the content is then split there and its
/// break forced, and the lines laid out from that are the paragraph's. The
/// end stands while the content and the limit do, so a steady frame lays
/// nothing out again. Out of line, and asked only in a tape whose sheet
/// styles a first line or a first letter.
pub noinline fn isLineEndMoved(paragraphs: *inline_layout.Scratch, p: u32, limit: f32) bool {
    const firsts = paragraphs.firstsOf(paragraphs.declared.items[p].node) orelse return false;
    const line = firsts.line orelse return false;
    if (!line.look.isSized()) return false;
    const kept = &paragraphs.kept.items[p];
    const typographic = &kept.typographic;
    switch (typographic.line_state) {
        .finding => {
            const lines = kept.lines.lines.items;
            typographic.line_end = if (lines.len > 1) kept.shaped.glyphs.items[lines[0].end].cluster else Typographic.whole;
            typographic.line_state = .splitting;
            return true;
        },
        .splitting => {
            typographic.line_contents = kept.contents;
            typographic.line_limit = limit;
            typographic.line_state = .found;
            return false;
        },
        .found => {
            if (kept.contents == typographic.line_contents and limit == typographic.line_limit) return false;
            typographic.line_end = Typographic.whole;
            typographic.line_state = .finding;
            return true;
        },
    }
}

/// Forces the break where the first line of `shaped` ends, at byte
/// `line_end` of its text, so that the runs after it, which are smaller
/// than the first line laid out in its look, stay off it. Out of line, as
/// `runOf` says.
pub noinline fn forceLineEnd(shaped: *inline_layout.Shaped, line_end: u32) void {
    if (line_end == Typographic.whole) return;
    const glyphs = shaped.glyphs.items;
    for (shaped.breaks.items) |*made| {
        if (made.glyph >= glyphs.len) return;
        const cluster = glyphs[made.glyph].cluster;
        if (cluster < line_end) continue;
        if (cluster == line_end) made.mandatory = true;
        return;
    }
}

/// Puts the glyphs of a floating first letter where the lines of the
/// paragraph placed its float, and notes its border box. The letter's
/// baseline is its font's ascent and half the leading of its line below
/// the top of its content box, as a line box of one line puts it.
pub fn placeLetter(gpa: Allocator, kept: *inline_layout.Kept, letter: inline_layout.FirstLetter, scale: f32) Allocator.Error!void {
    const typographic = &kept.typographic;
    if (!typographic.isLetterFloating() or typographic.letter_float >= kept.lines.own.items.len) return;
    const area = kept.lines.own.items[typographic.letter_float];
    const margin = letter.margin;
    typographic.letter_rect = .{
        .x = area.left + margin.left * scale,
        .y = area.top + margin.top * scale,
        .w = area.right - area.left - (margin.left + margin.right) * scale,
        .h = area.bottom - area.top - (margin.top + margin.bottom) * scale,
    };
    const frame = frameOf(letter);
    const x = area.left + frame.left * scale;
    const half = (typographic.letter_line_height - typographic.letter_ascent - typographic.letter_descent) / 2;
    const baseline = area.top + frame.top * scale + half + typographic.letter_ascent;
    const glyphs = typographic.letter_glyphs.items;
    const pens = &typographic.letter_pens;
    pens.clearRetainingCapacity();
    try pens.ensureTotalCapacity(gpa, glyphs.len);
    for (glyphs) |glyph| pens.appendAssumeCapacity(.{ .x = x + glyph.x, .y = baseline });
}

/// Gives each element whose run is in several units the rectangle that
/// holds all of them, and the element of a floating first letter its
/// letter too, in logical pixels on device pixels, from the corner of the
/// content box: `layOutParagraph` gave each element its last unit's.
pub fn placeParts(kept: *inline_layout.Kept, scale: f32) void {
    const units = kept.shaped.units.items;
    const rects = kept.lines.unit_rects.items;
    const typographic = &kept.typographic;
    var u: usize = 0;
    while (u < units.len) {
        var held: geometry.Rect = .{ .x = 0, .y = 0, .w = -1, .h = -1 };
        var end = u;
        while (end < units.len and units[end].element == units[u].element) : (end += 1) {
            if (end == typographic.letter_unit and typographic.isLetterFloating()) {
                cover(&held, typographic.letter_rect);
            } else if (rects[end].w >= 0) cover(&held, rects[end]);
        }
        if (end - u > 1 and held.w >= 0) kept.placed.items[units[u].element - 1] = element.snapped(held, scale, kept.corner.offset());
        u = end;
    }
}

fn cover(into: *geometry.Rect, rect: geometry.Rect) void {
    if (into.w < 0) {
        into.* = rect;
        return;
    }
    const x = @min(into.x, rect.x);
    const y = @min(into.y, rect.y);
    const right = @max(into.x + into.w, rect.x + rect.w);
    const bottom = @max(into.y + into.h, rect.y + rect.h);
    into.* = .{ .x = x, .y = y, .w = right - x, .h = bottom - y };
}

/// Hands `sink` what building the content of paragraph `p` reads of its
/// first line and first letter, as `text/element.zig`'s `visitInputs` hands
/// it the rest: of each, the values that move a glyph, and where a first
/// line whose look moves glyphs ends. Colors and backgrounds are left out.
pub fn visitInputs(paragraphs: *const inline_layout.Scratch, p: u32, sink: anytype) void {
    const kept = &paragraphs.kept.items[p];
    const firsts = paragraphs.firstsOf(paragraphs.declared.items[p].node) orelse return sinkValue(sink, @as(u8, 0));
    const no_size = std.math.nan(f32);
    const no_weight = std.math.maxInt(u8);
    const line: inline_layout.FirstLine = firsts.line orelse .{};
    sinkValue(sink, [6]u32{
        @intFromBool(firsts.line != null),
        @bitCast(line.look.size orelse no_size),
        if (line.look.weight) |weight| @backingInt(weight) else no_weight,
        @bitCast(line.look.line_height orelse no_size),
        lineEnd(kept, firsts),
        @intFromBool(firsts.letter != null),
    });
    visitSpacing(line.look, sink);
    const letter = firsts.letter orelse return;
    sinkValue(sink, [4]u32{
        @bitCast(letter.look.size orelse no_size),
        if (letter.look.weight) |weight| @backingInt(weight) else no_weight,
        @bitCast(letter.look.line_height orelse no_size),
        @backingInt(letter.float),
    });
    visitSpacing(letter.look, sink);
    const frame = [3]geometry.Edges{ letter.margin, letter.border_widths, letter.padding };
    for (frame) |edges| sinkValue(sink, [4]f32{ edges.top, edges.right, edges.bottom, edges.left });
}

/// Hands `sink` the family, the spacing and the case of `look`, which move
/// glyphs too.
fn visitSpacing(look: inline_layout.FirstLook, sink: anytype) void {
    const no_size = std.math.nan(f32);
    const word: style.Distance = look.word_spacing orelse .{ .px = no_size, .percent = no_size };
    const transform_of: style.text_spacing.Transform = look.text_transform orelse .{};
    sinkValue(sink, [7]u32{
        if (look.family) |family| @backingInt(family) else std.math.maxInt(u32),
        @bitCast(look.letter_spacing orelse no_size),
        @bitCast(word.px),
        @bitCast(word.percent),
        @intFromBool(look.text_transform != null),
        @backingInt(transform_of.case) | (@as(u32, @intFromBool(transform_of.full_width)) << 8),
        @backingInt(transform_of.language),
    });
}

fn sinkValue(sink: anytype, value: anytype) void {
    sink.update(std.mem.asBytes(&value));
}

/// Appends the records of a floating first letter to `made`, the records
/// `makeParagraphRecords` is making, after every glyph's, and notes where
/// they are. Returns false when the atlas started over under them, as
/// `System.appendGlyphRecords` does. Out of line, so that
/// `makeParagraphRecords` makes every other paragraph's records as it did.
pub noinline fn appendLetterRecords(
    system: anytype,
    gpa: Allocator,
    own_gpa: Allocator,
    kept: *inline_layout.Kept,
    target: *scene.Scene,
    made: *std.ArrayList(scene.Record),
) @TypeOf(system.*).Error!bool {
    const typographic = &kept.typographic;
    const glyphs = typographic.letter_glyphs.items;
    if (typographic.letter_pens.items.len != glyphs.len) return true;
    // The letter rounds from the page as the paragraph's glyphs do.
    const at = kept.corner.offset();
    try typographic.letter_moved.resize(own_gpa, glyphs.len);
    for (typographic.letter_moved.items, typographic.letter_pens.items) |*to, from| to.* = .{ .x = from.x + at.x, .y = from.y + at.y };
    const pens = typographic.letter_moved.items;
    try typographic.letter_firsts.resize(own_gpa, glyphs.len);
    const start: u32 = @intCast(made.items.len);
    // Inlined here, so that `makeParagraphRecords` stays the one caller of
    // `System.appendGlyphRecords` that LLVM sees: a second call cost the
    // benchmark's warm paragraph 4% a frame, its loop over the glyphs out
    // of line.
    const is_whole = try @call(.always_inline, @TypeOf(system.*).appendGlyphRecords, .{ system, gpa, typographic.letter_size, glyphs, pens, typographic.letter_firsts.items, target.scale, target, made });
    typographic.letter_records = .{ start, @intCast(made.items.len) };
    return is_whole;
}

/// `text/element.zig`'s `paintRun` for a run of a paragraph in a tape whose
/// paragraphs have a first line or a first letter: each unit of the run
/// copies its records in the color of the line or the letter they stand
/// for, and the paragraph's first run paints the first line's background
/// and the box of a floating first letter under them.
pub noinline fn paintRun(
    gpa: Allocator,
    tape: *Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    n: u32,
    origin: geometry.Point,
    scale: f32,
    out: *std.ArrayList(scene.Record),
) Allocator.Error!void {
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
    const units = kept.shaped.units.items;
    const offset = n - declared.node;
    const start = std.sort.lowerBound(Unit, units, offset, orderUnit);
    var end = start;
    while (end < units.len and units[end].element == offset) end += 1;
    if (start == end) return;
    const firsts: Firsts = paragraphs.firstsOf(declared.node) orelse .{ .node = declared.node };
    const typographic = &kept.typographic;
    const lines = kept.lines.lines.items;
    // The records before this one are those of the first line.
    const line_records: u32 = if (lines.len > 1) kept.glyph_records.items[lines[0].end] else std.math.maxInt(u32);
    const line_color = if (firsts.line) |line| lineRun(line.look, tape.texts.items[declared.anchor], declared.node, run.*).color else run.color;
    const letter_color = if (firsts.letter) |letter| letter.look.color orelse line_color else line_color;
    const letter_unit = typographic.letter_unit;
    const is_floating = typographic.isLetterFloating();

    var count: usize = 2;
    for (start..end) |u| count += kept.unit_records.items[u][1] - kept.unit_records.items[u][0];
    if (is_floating) count += typographic.letter_records[1] - typographic.letter_records[0];
    const letter_box = if (!is_floating and letter_unit >= start and letter_unit < end) letterBox(kept) else null;
    if (letter_box) |b| {
        for (kept.lines.fragments.items) |fragment| count += @intFromBool(fragment.box == b);
    }
    // Not `ensureUnusedCapacity`, which paint calls on the path of every
    // text: a second caller kept LLVM from inlining it there, and cost the
    // benchmark's text scene 1.8% a frame, as `element.paintRun` says.
    try out.ensureTotalCapacity(gpa, out.items.len + count);
    const first = firstRun(units) orelse 0;
    if (firsts.line) |line| {
        if (line.background.a != 0 and lines.len != 0 and first >= start and first < end) {
            const top = lines[0].top + lines[0].baseline - typographic.line_ascent;
            out.appendAssumeCapacity(.quad(.{
                .rect = .{
                    .x = origin.x + lines[0].offset / scale,
                    .y = origin.y + top / scale,
                    .w = lines[0].width / scale,
                    .h = (typographic.line_ascent + typographic.line_descent) / scale,
                },
                .background = line.background,
            }));
        }
    }
    if (firsts.letter) |letter| {
        if (is_floating and letter_unit >= start and letter_unit < end and letter.hasBox()) {
            const rect = typographic.letter_rect;
            out.appendAssumeCapacity(.quad(.{
                .rect = .{ .x = origin.x + rect.x / scale, .y = origin.y + rect.y / scale, .w = rect.w / scale, .h = rect.h / scale },
                .background = letter.background,
                .border_color = letter.border_color,
                .border_widths = letter.border_widths,
                .corner_radii = letter.radius,
            }));
        }
        if (letter_box) |b| {
            if (letter.hasBox()) for (kept.lines.fragments.items) |fragment| {
                if (fragment.box != b) continue;
                out.appendAssumeCapacity(.quad(.{
                    .rect = inline_layout.Fragments.rectOf(fragment, origin, kept.corner.offset(), scale),
                    .background = letter.background,
                    .border_color = letter.border_color,
                    .border_widths = letter.border_widths,
                    .corner_radii = letter.radius,
                }));
            };
        }
    }
    run.first_record = @intCast(out.items.len);
    for (start..end) |u| {
        if (u == letter_unit) {
            const range = if (is_floating) typographic.letter_records else kept.unit_records.items[u];
            place(out, kept.records.items[range[0]..range[1]], origin, letter_color);
            continue;
        }
        if (units[u].is_atomic) continue;
        const range = kept.unit_records.items[u];
        const middle = std.math.clamp(line_records, range[0], range[1]);
        place(out, kept.records.items[range[0]..middle], origin, line_color);
        place(out, kept.records.items[middle..range[1]], origin, run.color);
    }
    run.end_record = @intCast(out.items.len);
}

/// The box that `boxLetter` gave the first letter of the paragraph `kept`
/// holds, as an index into its boxes, or null where the letter has none:
/// the box of the letter's unit, when that box is its run's element's own,
/// which no box around a run is.
fn letterBox(kept: *const inline_layout.Kept) ?u32 {
    const u = kept.typographic.letter_unit;
    if (u == Typographic.none) return null;
    const unit = kept.shaped.units.items[u];
    if (unit.box == 0 or kept.shaped.boxes.items[unit.box].element != unit.element) return null;
    return unit.box;
}

/// Appends `records` to `out`, which has room for them, moved by `origin`
/// and in `color`.
fn place(out: *std.ArrayList(scene.Record), records: []const scene.Record, origin: geometry.Point, color: geometry.Color) void {
    text_system.placeRecords(out.addManyAsSliceAssumeCapacity(records.len), records, origin, color);
}

fn orderUnit(offset: u32, unit: Unit) std.math.Order {
    return std.math.order(offset, unit.element);
}

const testing = std.testing;
const Core = @import("../Window.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

test "a first letter takes the punctuation before and after it, with the white space between, and none at its ends" {
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "Plain text", "P" },
        .{ "\u{201c}Quoted words,\u{201d}", "\u{201c}Q" },
        .{ "(A) letter", "(A)" },
        .{ "  Spaced", "S" },
        .{ "\u{201c} Q", "\u{201c} Q" },
        .{ "A , b", "A ," },
        .{ "A.\u{201d} more", "A.\u{201d}" },
        // A letter with its accent is one grapheme cluster.
        .{ "e\u{301}t\u{e9}", "e\u{301}" },
        // A dash is no punctuation WebKit takes, and is the letter itself.
        .{ "-dash", "-" },
        .{ "...", null },
        .{ "", null },
    };
    for (cases) |case| {
        const found = letterRange(case[0]);
        const expected = case[1] orelse {
            try testing.expectEqual(null, found);
            continue;
        };
        const range = found orelse return error.TestExpectedLetter;
        try testing.expectEqualStrings(expected, case[0][range[0]..range[1]]);
    }
}

/// A paragraph of one run in a column, which a sheet styles with `.para`.
fn Page(comptime words: []const u8) type {
    return struct {
        pub const Props = struct {};

        const para: []const Tape.Class = &.{.fromName("para")};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const column = ui.open(.{});
            defer ui.close(column);
            const p = ui.openParagraph(.{ .classes = para }, .{});
            defer ui.closeParagraph(p);
            ui.write(words, .{});
        }
    };
}

fn open(gpa: Allocator, comptime words: []const u8, sheet: []const u8) !TestWindow {
    var window: TestWindow = try .init(gpa, testing.io, Page(words), .{}, .{ .sheet = sheet, .size = .{ .w = 400, .h = 300 } });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn keptOf(window: *TestWindow) *inline_layout.Kept {
    return &window.core.views.items(.tape)[Core.root].paragraphScratch().?.kept.items[0];
}

test "a first line in a larger size breaks where that size breaks it, and the runs after it keep the paragraph's size" {
    // At 20 pixels a glyph is 10 wide, so "aaaa bbbb cccc" is 140 wide and
    // the first line ends after "bbbb ". At 10 pixels "cccc" would fit
    // beside it in 125, which the break that the first line forces keeps
    // off it.
    var window = try open(testing.allocator, "aaaa bbbb cccc dddd eeee ffff",
        \\.para { font-size: 10px; width: 125px }
        \\.para::first-line { font-size: 20px }
    );
    defer window.deinit();
    const kept = keptOf(&window);
    const lines = kept.lines.lines.items;
    try testing.expectEqual(10, kept.shaped.glyphs.items[lines[0].end].cluster);
    // A line's metrics round to whole pixels: at 10 pixels an ascent of
    // 7.5 and a descent of 2.5 make a line 11 high.
    try testing.expectEqual(20, lines[0].height);
    try testing.expectEqual(11, lines[1].height);
    const units = kept.shaped.units.items;
    try testing.expectEqual(2, units.len);
    try testing.expectEqual(text.GlyphKey.sizeFromPixels(20), units[0].size);
    try testing.expectEqual(text.GlyphKey.sizeFromPixels(10), units[1].size);
    try testing.expectEqual(units[0].element, units[1].element);
    // The run's rectangle holds both of its parts.
    const rect = window.core.views.items(.tape)[Core.root].nodes.items(.rect)[3];
    try testing.expectEqual(lines[0].top, rect.y - window.core.views.items(.tape)[Core.root].nodes.items(.rect)[1].y);
    try testing.expect(rect.h >= lines[0].height + lines[1].height);
}

test "text-box-trim cuts a first line in a larger size to the edge of that size's font (css-inline-3 §5.3, css-pseudo-4 §2.3)" {
    var window = try open(testing.allocator, "aaaa bbbb cccc dddd",
        \\.para { font-size: 10px; line-height: 3; width: 125px; text-box: trim-start text }
        \\.para::first-line { font-size: 20px }
    );
    defer window.deinit();
    const lines = keptOf(&window).lines.lines.items;
    // At 20 pixels the first line is 60 high with its baseline at 35, and
    // the font's ascent is 15, so 20 above it go. The ascent of 8 that
    // the paragraph's own 10 pixels have would take 27.
    try testing.expectEqual(-20, lines[0].top);
}

test "a first letter is a unit of its own in its look, with the punctuation beside it" {
    var window = try open(testing.allocator, "\u{201c}(A)\u{201d} words after it",
        \\.para { font-size: 10px; width: 200px }
        \\.para::first-letter { font-size: 20px }
    );
    defer window.deinit();
    const kept = keptOf(&window);
    const units = kept.shaped.units.items;
    try testing.expectEqual(2, units.len);
    try testing.expectEqual(.first_letter, units[0].pseudo);
    try testing.expectEqualStrings("\u{201c}(A)\u{201d}", kept.shaped.text.items[units[0].text_start..units[0].text_end]);
    try testing.expectEqual(text.GlyphKey.sizeFromPixels(20), units[0].size);
    try testing.expectEqual(text.GlyphKey.sizeFromPixels(10), units[1].size);
}

test "a first letter that floats is a float of its own that the lines beside it go around" {
    // The letter is 15 wide at 30 pixels, and its margin makes its float
    // 20 wide and 30 tall. A line at 10 pixels is 11 high, so three lines
    // stand beside it.
    var window = try open(testing.allocator, "Once upon a time a paragraph ran on and on and on past its first letter",
        \\.para { font-size: 10px; width: 100px }
        \\.para::first-letter { float: left; font-size: 30px; line-height: 30px; margin-right: 5px }
    );
    defer window.deinit();
    const kept = keptOf(&window);
    const own = kept.lines.own.items;
    try testing.expectEqual(1, own.len);
    try testing.expectEqual(0, own[0].left);
    try testing.expectEqual(0, own[0].top);
    try testing.expectEqual(20, own[0].right);
    try testing.expectEqual(30, own[0].bottom);
    const lines = kept.lines.lines.items;
    try testing.expect(lines.len > 3);
    for (lines[0..3]) |line| try testing.expectEqual(20, line.offset);
    try testing.expectEqual(0, lines[3].offset);
    // The letter stands on its own baseline, half the leading of its line
    // and its ascent below the top of the float, which its record rounds
    // from where the paragraph stands on the page.
    const typographic = &kept.typographic;
    try testing.expectEqual(1, typographic.letter_pens.items.len);
    try testing.expectEqual(geometry.Point{ .x = 0, .y = 22.5 }, typographic.letter_pens.items[0]);
    // The lines start after the letter.
    try testing.expectEqual('n', kept.shaped.text.items[kept.shaped.glyphs.items[lines[0].first + 1].cluster]);
}

test "a first letter that does not float is an inline box whose edges push the text after it along, under its background (css-pseudo-4 2.2)" {
    // At 10 pixels a glyph is 5 wide. The letter's box starts with its
    // border and its left padding, 3 wide, and ends with its right padding,
    // its border and its margin, 8 wide, so the glyph after the letter
    // stands 13 past it, where it would stand 5 past it with no box.
    var window = try open(testing.allocator, "Once upon a time",
        \\.para { font-size: 10px; width: 200px; color: #000000 }
        \\.para::first-letter { background-color: #00ff00; border: 1px solid #0000ff; padding: 0 3px 0 2px; margin-right: 4px }
    );
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var background: ?geometry.Rect = null;
    var xs: std.ArrayList(f32) = .empty;
    defer xs.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, geometry.Color.rgb(0x00ff00))) background = record.rect;
        if (record.kind == .glyph) try xs.append(testing.allocator, record.rect.x);
    }
    const rect = background orelse return error.TestExpectedBackground;
    // The box spans its glyph, its padding and its border, and stands as
    // tall as its font's content area, 11 at 10 pixels, with its border.
    try testing.expectEqual(12, rect.w);
    try testing.expectEqual(13, rect.h);
    try testing.expectEqual(-1, rect.y);
    try testing.expect(xs.items.len > 2);
    try testing.expectEqual(3, xs.items[0] - rect.x);
    try testing.expectEqual(13, xs.items[1] - xs.items[0]);
    try testing.expectEqual(5, xs.items[2] - xs.items[1]);
}

test "a first line in letter spacing and capitals breaks where they break it, and the lines after keep the paragraph's case" {
    // At 10 pixels a glyph is 5 wide, so "aaa bbb ccc ddd" fits 100 in 75,
    // and with 2 after each character it is 105 wide, so "ddd" goes to the
    // second line, in the paragraph's case.
    var window = try open(testing.allocator, "aaa bbb ccc ddd",
        \\.para { font-size: 10px; width: 100px }
        \\.para::first-line { letter-spacing: 2px; text-transform: uppercase }
    );
    defer window.deinit();
    const kept = keptOf(&window);
    try testing.expectEqualStrings("AAA BBB CCC ddd", kept.shaped.text.items);
    const lines = kept.lines.lines.items;
    try testing.expectEqual(2, lines.len);
    try testing.expectEqual(12, kept.shaped.glyphs.items[lines[0].end].cluster);
    const glyphs = kept.shaped.glyphs.items;
    try testing.expectEqual(7, glyphs[1].x - glyphs[0].x);
    // The second line keeps the paragraph's spacing.
    try testing.expectEqual(5, glyphs[lines[1].first + 1].x - glyphs[lines[1].first].x);
}

test "a first letter takes its family, its spacing and its case, and the rest of the text keeps the paragraph's" {
    var window = try open(testing.allocator, "big words",
        \\.para { font-size: 10px; width: 200px }
        \\.para::first-letter { font-family: "Nowhere", serif; letter-spacing: 3px; text-transform: uppercase }
    );
    defer window.deinit();
    const kept = keptOf(&window);
    try testing.expectEqualStrings("Big words", kept.shaped.text.items);
    const units = kept.shaped.units.items;
    try testing.expectEqual(.first_letter, units[0].pseudo);
    const tape = &window.core.views.items(.tape)[Core.root];
    const paragraphs = tape.paragraphScratch().?;
    const declared = paragraphs.declared.items[0];
    const firsts = paragraphs.firstsOf(declared.node).?;
    try testing.expectEqual(text.Family.list(&.{ .{ .name = "Nowhere" }, .{ .generic = .serif } }), runOf(tape, declared, firsts, units[0]).font.family);
    try testing.expectEqual(text.Family.sans, runOf(tape, declared, firsts, units[1]).font.family);
    const glyphs = kept.shaped.glyphs.items;
    try testing.expectEqual(8, glyphs[1].x - glyphs[0].x);
    try testing.expectEqual(5, glyphs[2].x - glyphs[1].x);
}

test "the first line's records take its color and the first letter's its own, and the lines after keep the paragraph's" {
    var window = try open(testing.allocator, "aaaa bbbb cccc dddd",
        \\.para { font-size: 10px; width: 60px; color: #000000 }
        \\.para::first-line { color: #ff0000; background-color: #00ff00 }
        \\.para::first-letter { color: #0000ff }
    );
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var colors: [3]usize = @splat(0);
    var background: ?geometry.Rect = null;
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, geometry.Color.rgb(0x00ff00))) background = record.rect;
        if (record.kind != .glyph) continue;
        if (std.meta.eql(record.color, geometry.Color.rgb(0x0000ff))) colors[0] += 1;
        if (std.meta.eql(record.color, geometry.Color.rgb(0xff0000))) colors[1] += 1;
        if (std.meta.eql(record.color, geometry.Color.rgb(0x000000))) colors[2] += 1;
    }
    // "a" is the letter, "aaa bbbb" the rest of the first line, and the
    // two words after it the paragraph's. White space has no record.
    try testing.expectEqual([3]usize{ 1, 7, 8 }, colors);
    // The background spans the first line's content, as tall as its font.
    const rect = background orelse return error.TestExpectedBackground;
    try testing.expectEqual(45, rect.w);
    try testing.expectEqual(11, rect.h);
}

test "a warm frame of a paragraph with a first line and a floating first letter allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try open(failing.allocator(), "Once upon a time a paragraph ran on and on",
        \\.para { font-size: 10px; width: 100px }
        \\.para::first-line { font-size: 12px; color: #ff0000; background-color: #ffff00 }
        \\.para::first-letter { float: left; font-size: 30px; line-height: 30px; margin-right: 5px; border: 1px solid #0000ff }
    );
    defer window.deinit();
    // The first render after the first frame grows lists to hold what the
    // render before held, as it does under any sheet.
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

test "a warm frame of a paragraph whose first letter is an inline box allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try open(failing.allocator(), "Once upon a time a paragraph ran on and on",
        \\.para { font-size: 10px; width: 100px }
        \\.para::first-letter { font-size: 20px; background-color: #ffff00; border: 1px solid #0000ff; padding: 0 2px; margin-right: 3px }
    );
    defer window.deinit();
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

/// How many glyph records of `window`'s last frame are in `color`.
fn countGlyphs(window: *TestWindow, color: geometry.Color) !usize {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| count += @intFromBool(record.kind == .glyph and std.meta.eql(record.color, color));
    return count;
}

test "a hover on a paragraph's first line recolors the records of that line, and runs no body" {
    var window = try open(testing.allocator, "aaaa bbbb cccc dddd",
        \\.para { font-size: 10px; width: 60px; color: #000000 }
        \\.para:hover::first-line { color: #ff0000 }
    );
    defer window.deinit();
    const core = &window.core;
    try testing.expectEqual(0, try countGlyphs(&window, .rgb(0xff0000)));
    const renders = core.views.items(.renders)[Core.root];
    const rect = core.views.items(.tape)[Core.root].nodes.items(.rect)[1];
    try window.dispatch(.{ .pointer_move = .{ .x = rect.x + 4, .y = rect.y + 4 } });
    try window.frame();
    try testing.expectEqual(8, try countGlyphs(&window, .rgb(0xff0000)));
    try testing.expectEqual(8, try countGlyphs(&window, .rgb(0x000000)));
    try window.dispatch(.pointer_leave);
    try window.frame();
    try testing.expectEqual(0, try countGlyphs(&window, .rgb(0xff0000)));
    try testing.expectEqual(renders, core.views.items(.renders)[Core.root]);
}
