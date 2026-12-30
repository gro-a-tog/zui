//! The typographic pseudo-elements of css-pseudo-4 §2 in a paragraph's
//! content, lines and records: the first line, whose look reaches each run on
//! it that takes that look from the paragraph, and the first letter, a box of
//! its own around the first typographic letter unit and its punctuation. The
//! functions run out of line, so a paragraph with neither pays one test.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const geometry = @import("../geometry.zig");
const grapheme = @import("../edit/grapheme.zig");
const utf8 = @import("../edit/utf8.zig");
const css_position = @import("../layout/position.zig");
const flows = @import("../layout/flows.zig");
const inline_layout = @import("../layout/inline.zig");
const looks = @import("../looks.zig");
const ruby = @import("../layout/ruby.zig");
const scene = @import("../scene.zig");
const layers = @import("../scene/layers.zig");
const text_decoration = @import("../scene/text_decoration.zig");
const text = @import("../text.zig");
const Tape = @import("../Tape.zig");
const baselines_of = @import("baselines.zig");
const element = @import("element.zig");
const emphasis = @import("emphasis.zig");
const style = @import("../style.zig");
const text_spacing = @import("spacing.zig");
const transform = @import("transform.zig");
const WritingMode = style.WritingMode;
const text_system = @import("system.zig");
const Firsts = inline_layout.Firsts;
const Typographic = inline_layout.Typographic;
const Fits = @import("../layout/text_fit.zig").Fits;
const Unit = inline_layout.Unit;

/// How `letterRange` reads a run.
const LetterOptions = struct {
    /// Whether the letters I and J that start a word are one letter, as in
    /// Dutch.
    has_digraph: bool = false,
    /// Whether a run goes on after `bytes`, so that punctuation alone is the
    /// first letter's part of this one.
    goes_on: bool = false,
};

/// The first letter of `bytes`, the text of a paragraph's first run, as
/// the offset of its first byte and one past its last: the punctuation
/// before the first typographic letter unit, the unit, which is one
/// grapheme cluster, and the punctuation after it but for a dash or an
/// opening one, with the typographic space between them (css-pseudo-4
/// §2.2.1). Null when no letter unit follows the punctuation. The part of a
/// first letter that another run holds is none of it, as §2.2.3 allows.
pub fn letterRange(bytes: []const u8, options: LetterOptions) ?[2]u32 {
    var clusters = grapheme.iterator(bytes);
    while (clusters.peek()) |cluster| {
        if (!isSpace(cluster)) break;
        // The letter after a line that ends stands on no first line.
        if (isLineEnd(cluster)) return null;
        _ = clusters.next();
    }
    const start = clusters.index;
    var end = start;
    const letter = while (clusters.next()) |cluster| {
        switch (categoryOf(cluster)) {
            .punctuation_connector, .punctuation_dash, .punctuation_open, .punctuation_close, .punctuation_initial_quote, .punctuation_final_quote, .punctuation_other => end = clusters.index,
            .separator_space => if (isIdeographicSpace(cluster)) return null,
            // A line that ends before the letter leaves it off the first.
            .separator_line, .separator_paragraph => return null,
            .other_control => if (isLineEnd(cluster)) return null else break cluster,
            else => break cluster,
        }
    } else return if (options.goes_on and end != start) .{ @intCast(start), @intCast(end) } else null;
    if (options.has_digraph) {
        if (clusters.peek()) |after| {
            if (isDigraph(letter, after)) _ = clusters.next();
        }
    }
    end = clusters.index;
    while (clusters.next()) |cluster| {
        switch (categoryOf(cluster)) {
            .punctuation_connector, .punctuation_close, .punctuation_initial_quote, .punctuation_final_quote, .punctuation_other => end = clusters.index,
            // A word separator ends the letter (css-text-4 §8.2 names them).
            .separator_space => if (isSpace(cluster) or isIdeographicSpace(cluster)) break,
            else => break,
        }
    }
    return .{ @intCast(start), @intCast(end) };
}

fn categoryOf(cluster: []const u8) uucode.types.GeneralCategory {
    return uucode.get(.general_category, utf8.decodeFirst(cluster).value);
}

/// Whether the control `cluster` ends a line and shows no glyph. A vertical tab
/// and a form feed end one too, and show theirs.
fn isLineEnd(cluster: []const u8) bool {
    return switch (cluster[0]) {
        '\n', '\r' => true,
        // U+0085 is C2 85.
        else => cluster.len > 1 and cluster[1] == 0x85,
    };
}

fn isIdeographicSpace(cluster: []const u8) bool {
    return utf8.decodeFirst(cluster).value == 0x3000;
}

/// Whether `first` and `second` are the two letters of the Dutch digraph,
/// both in one case.
fn isDigraph(first: []const u8, second: []const u8) bool {
    return (std.mem.eql(u8, first, "I") and std.mem.eql(u8, second, "J")) or
        (std.mem.eql(u8, first, "i") and std.mem.eql(u8, second, "j"));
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

/// `run`, of the paragraph at element `paragraph` whose anchor is `anchor`,
/// as it stands on the first line, whose look is `look`: each value of the
/// look reaches the run where the run takes that value from the paragraph
/// (§2.3.3).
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
    if (look.italic) |italic| {
        if (!run.own.font and run.font.italic == anchor.font.italic) made.font.italic = italic;
    }
    return made;
}

/// The spacing of `run` as it stands on a first line whose look is `look`,
/// in a paragraph whose own spacing is `anchor`: each property of the look
/// where the run holds the paragraph's, as `lineRun` gives the font.
fn lineSpacing(look: inline_layout.FirstLook, anchor: style.TextSpacing, run: style.TextSpacing) style.TextSpacing {
    var made = run;
    if (look.letter_spacing) |letter| {
        if (std.meta.eql(run.letterSpacing(), anchor.letterSpacing())) made = made.withLetterSpacing(letter);
    }
    if (look.word_spacing) |word| {
        if (std.meta.eql(run.word_spacing, anchor.word_spacing)) made.word_spacing = word;
    }
    if (look.text_transform) |case| {
        if (std.meta.eql(run.text_transform, anchor.text_transform)) made.text_transform = case;
    }
    if (look.variant) |variant| {
        if (std.meta.eql(run.variant, anchor.variant)) made.variant = variant;
    }
    if (look.ruby_position) |position| {
        if (run.ruby.position == anchor.ruby.position) made.ruby.position = position;
    }
    if (look.dominant_baseline) |baseline| {
        if (run.dominant_baseline == anchor.dominant_baseline) made.dominant_baseline = baseline;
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
    if (unit.pseudo == .none or unit.pseudo == .fitted) return own;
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

/// Appends to the text of `shaped` what the run at element `n` shows in a
/// paragraph whose first line or first letter changes the case, and ends the
/// run's unit there. `source` is the text of the run past its trimming. What
/// comes before byte `line_end` takes the first line's case, the first letter
/// the letter's, and the rest the run's. Out of line, as `runOf` says.
pub noinline fn appendRun(gpa: Allocator, tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, n: u32, source: []const u8, shaped: *inline_layout.Shaped, line_end: u32) Allocator.Error!void {
    const run = tape.texts.items[tape.nodes.items(.payload)[n]];
    const own = spacingOfRun(tape, run);
    var collapsed: std.ArrayList(u8) = .empty;
    defer collapsed.deinit(gpa);
    const is_collapsing = own.wrapping.changesText();
    if (is_collapsing) try element.collapseInto(gpa, tape, &collapsed, source, own, shaped, declared.node);
    const bytes = if (is_collapsing) collapsed.items else source;
    const anchor = spacingOfRun(tape, tape.texts.items[declared.anchor]);
    const on_line = if (firsts.line) |line| lineSpacing(line.look, anchor, own) else own;
    const text_out = &shaped.text;
    var from: usize = 0;
    const units = shaped.units.items;
    // The text of the run at hand is not in `text_out` yet.
    if (firsts.letter != null and LetterPlace.of(tape, declared, units[0 .. units.len - 1], text_out.items) == .open) {
        if (letterRange(bytes, .{ .has_digraph = firsts.letter.?.has_digraph })) |range| {
            const letter = firsts.letter.?.look.spacingOver(on_line);
            try transform.appendAfter(gpa, text_out, text_out.items.len, bytes[0..range[0]], on_line.text_transform);
            try transform.appendAfter(gpa, text_out, text_out.items.len, bytes[range[0]..range[1]], letter.text_transform);
            from = range[1];
        }
    }
    if (text_out.items.len < line_end) {
        var it: transform.Iterator = .initAfter(text_out.items, bytes[from..], on_line.text_transform);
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
    try transform.appendAfter(gpa, text_out, text_out.items.len, bytes[from..], own.text_transform);
    shaped.units.items[shaped.units.items.len - 1].text_end = @intCast(text_out.items.len);
}

/// Whether `run` takes its color from the paragraph at element
/// `paragraph`, or from what is around it: whether no element between the
/// two, and not the run itself, set a color.
fn isColorHanded(run: Tape.Text, paragraph: u32) bool {
    return run.color_source <= paragraph;
}

/// The run that unit `unit` of the paragraph `declared` shapes and paints as:
/// its element's run in the look of its pseudo-element. A first letter stands
/// on the first line, so its look goes over the first line's. Out of line, as
/// is everything `buildParagraph` calls for a paragraph with a first line or
/// letter, so that it builds every other paragraph as it did.
pub noinline fn runOf(tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, unit: Unit) Tape.Text {
    return lookOn(tape, declared, firsts, unit, tape.texts.items[tape.nodes.items(.payload)[declared.node + unit.element]]);
}

/// `runOf` for a unit of `run`, whose size `text-fit` scales with its line.
fn lookOn(tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, unit: Unit, run: Tape.Text) Tape.Text {
    var made = switch (unit.pseudo) {
        .none => return run,
        .fitted => run,
        .first_line, .first_letter => if (firsts.line) |line| lineRun(line.look, tape.texts.items[declared.anchor], declared.node, run) else run,
    };
    if (unit.pseudo == .first_letter) made = firsts.letter.?.look.apply(made);
    const kept = keptOfNode(tape, declared.node) orelse return made;
    return scaledRun(made, kept.lines.fitsOf().factorAt(unit.text_start), kept.shaped.scale);
}

/// The factor by which `text-fit` scales unit `unit` of the paragraph at element
/// `paragraph` of `tape`.
pub fn factorOf(tape: *const Tape, paragraph: u32, unit: Unit) f32 {
    if (unit.pseudo == .none) return 1;
    const kept = keptOfNode(tape, paragraph) orelse return 1;
    return kept.lines.fitsOf().factorAt(unit.text_start);
}

/// What the paragraph at element `node` of `tape` keeps.
fn keptOfNode(tape: *const Tape, node: u32) ?*const inline_layout.Kept {
    const paragraphs = tape.paragraphScratch() orelse return null;
    return &paragraphs.kept.items[paragraphs.paragraphOfNode(node) orelse return null];
}

/// `run` with its size at `factor`, in the largest size of `text.GlyphKey` at
/// `scale` that is no larger, so that the line it fills holds it.
fn scaledRun(run: Tape.Text, factor: f32, scale: f32) Tape.Text {
    if (factor == 1) return run;
    // What the division that made the factor may leave of a size.
    const slack = 1.0 / 64.0;
    var made = run;
    made.size = @floor(run.size * factor * scale * 64 + slack) / 64 / scale;
    return made;
}

/// The face that unit `unit` of the paragraph `declared` is drawn in, by the
/// font of `runOf` and the variant of `spacingOf`.
pub fn faceOf(system: anytype, gpa: Allocator, tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, unit: Unit) @TypeOf(system.*).Error!text.FontId {
    return system.matchVariant(gpa, runOf(tape, declared, firsts, unit).font, &spacingOf(tape, declared, firsts, unit).variant);
}

/// Splits the units of paragraph `p`, not yet shaped, for its first line and
/// first letter: a run around the first letter, and a run across the end of a
/// first line whose look moves glyphs, at `Typographic.line_end`. Each part
/// takes its pseudo-element's look and font metrics, and a floating first
/// letter becomes a float of its own, shaped here. A run on lines that
/// `text-fit` scales apart is split at the end of each. Out of line, as `runOf`
/// says.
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
    const anchor = tape.texts.items[declared.anchor];
    const anchor_spacing = spacingOfRun(tape, anchor);
    if (anchor_spacing.fit.kind != .none and kept.lines.fits == null) {
        const made = try own_gpa.create(Fits);
        made.* = .none;
        kept.lines.fits = made;
    }
    if (kept.lines.fits) |found| found.open(anchor_spacing.fit, if (line.look.isSized()) typographic.line_end else Typographic.whole);
    const fits = kept.lines.fitsOf();
    const root_face = try system.matchVariant(gpa, line.look.apply(anchor).font, &lineSpacing(line.look, anchor_spacing, anchor_spacing).variant);
    const root = element.metricsIn(system, tape, root_face, scaledRun(line.look.apply(anchor), fits.factorAt(0), scale), scale);
    typographic.line_ascent = root.ascent;
    typographic.line_descent = root.descent;
    typographic.letter_unit = Typographic.none;
    typographic.letter_glyphs.clearRetainingCapacity();
    if (firsts.letter != null) {
        const place_of: LetterPlace = .of(tape, declared, shaped.units.items, shaped.text.items);
        if (place_of == .unit) {
            const u = place_of.unit;
            const unit = shaped.units.items[u];
            const options: LetterOptions = .{ .has_digraph = firsts.letter.?.has_digraph, .goes_on = goesOn(shaped.units.items[u + 1 ..]) };
            if (letterRange(shaped.text.items[unit.text_start..unit.text_end], options)) |range| {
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
    if (fits.is_scaled) try splitLines(own_gpa, shaped, fits, &typographic.letter_unit);
    for (shaped.units.items) |*unit| {
        if (unit.pseudo == .none or unit.is_atomic) continue;
        const run = runOf(tape, declared, firsts, unit.*);
        const metrics = element.metricsIn(system, tape, try faceOf(system, gpa, tape, declared, firsts, unit.*), run, scale);
        unit.size = system.keySize(run.size * scale);
        unit.ascent = metrics.ascent;
        unit.descent = metrics.descent;
        // A text whose parent makes no box has no height to scale.
        if (unit.pseudo == .fitted and unit.line_height == 0 and !unit.is_normal) continue;
        unit.line_height = metrics.line_height;
        unit.is_normal = metrics.is_normal;
    }
    if (typographic.letter_unit == Typographic.none) return;
    const letter = letterIn(element.writingOf(tape, anchor).mode, firsts.letter.?);
    if (letter.float != .none) {
        try floatLetter(system, gpa, tape, paragraphs, p, firsts, letter, scale);
    } else if (letter.hasBox() or hasFrame(letter) or letter.vertical_align.isMoving() or baselines_of.isShown(system, tape, paragraphs, anchor)) {
        try boxLetter(system, gpa, tape, paragraphs, p, firsts, letter, scale);
    }
}

/// Marks the runs of `shaped` that `fits` scales, each split where it goes on to
/// a line of another factor, and moves `letter_unit` with its unit.
fn splitLines(gpa: Allocator, shaped: *inline_layout.Shaped, fits: *const Fits, letter_unit: *u32) Allocator.Error!void {
    const lines = fits.lines.items;
    var u: usize = 0;
    while (u < shaped.units.items.len) : (u += 1) {
        const unit = shaped.units.items[u];
        if (unit.is_atomic) continue;
        const index = fits.lineAt(unit.text_start);
        for (lines[index .. lines.len - 1], lines[index + 1 ..]) |line, next| {
            if (line.end >= unit.text_end) break;
            // The end of a line that an earlier text left is none of this one's.
            if (line.factor == next.factor or line.end <= unit.text_start or !utf8.isBoundary(shaped.text.items, line.end)) continue;
            try split(gpa, shaped, u, line.end);
            if (letter_unit.* != Typographic.none and letter_unit.* > u) letter_unit.* += 1;
            break;
        }
        if (unit.pseudo == .none and lines[index].factor != 1) shaped.units.items[u].pseudo = .fitted;
    }
}

/// Gives the boxes of paragraph `p`, whose glyphs stand, the metrics they have
/// on lines that show them in another font: in `Lines.first_boxes` those of a
/// first line whose look changes them, which each inline box inherits as the
/// strut of the root inline box does (css-pseudo-4 §2.1.3), and those at the
/// factors of `text-fit` in the boxes themselves, where one scales every line,
/// or in `Fits.boxes`. Out of line, as `runOf` says.
pub noinline fn sizeBoxes(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    firsts: Firsts,
    scale: f32,
) @TypeOf(system.*).Error!void {
    const kept = &paragraphs.kept.items[p];
    const line: inline_layout.FirstLine = firsts.line orelse .{};
    const own = kept.shaped.boxes.items;
    const fits = kept.lines.fitsOf();
    const has_look = line.look.isSized();
    if (fits.is_scaled and fits.fit.lines != .consistent) {
        const boxes = &kept.lines.fits.?.boxes;
        for (fits.lines.items, 0..) |*fitted, index| {
            const look: inline_layout.FirstLook = if (index == 0 and has_look) line.look else .{};
            fitted.boxes = Fits.whole;
            if (fitted.factor == 1 and !(index == 0 and has_look)) continue;
            fitted.boxes = @intCast(boxes.items.len);
            try boxes.appendSlice(paragraphs.gpa, own);
            try sizeBoxesIn(system, gpa, tape, paragraphs, p, look, fitted.factor, scale, boxes.items[fitted.boxes..]);
        }
        return;
    }
    const factor = fits.factorAt(0);
    if (has_look) {
        const boxes = &kept.lines.first_boxes;
        try boxes.appendSlice(paragraphs.gpa, own);
        try sizeBoxesIn(system, gpa, tape, paragraphs, p, line.look, factor, scale, boxes.items);
    }
    if (factor != 1) try sizeBoxesIn(system, gpa, tape, paragraphs, p, .{}, factor, scale, own);
}

/// Gives `boxes`, those of paragraph `p`, the metrics of their fonts in `look` at
/// `factor`.
fn sizeBoxesIn(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *const inline_layout.Scratch,
    p: u32,
    look: inline_layout.FirstLook,
    factor: f32,
    scale: f32,
    boxes: []inline_layout.Box,
) @TypeOf(system.*).Error!void {
    const declared = paragraphs.declared.items[p];
    const anchor = tape.texts.items[declared.anchor];
    const anchor_spacing = spacingOfRun(tape, anchor);
    const is_aligning = baselines_of.isShown(system, tape, paragraphs, anchor);
    for (boxes, 0..) |*box, b| {
        const n = declared.node + box.element;
        // The box of the first letter has the letter's own look.
        if (b != 0 and tape.nodes.items(.kind)[n] != .box) continue;
        const before = box.*;
        const run = baselines_of.runOf(tape, declared, boxes, @intCast(b));
        const shown = scaledRun(lineRun(look, anchor, declared.node, run), factor, scale);
        const face = try system.matchVariant(gpa, shown.font, &lineSpacing(look, anchor_spacing, spacingOfRun(tape, run)).variant);
        const metrics = element.metricsIn(system, tape, face, shown, scale);
        box.ascent = metrics.ascent;
        box.descent = metrics.descent;
        box.line_height = metrics.line_height;
        box.is_normal = metrics.is_normal;
        box.x_height = metrics.x_height;
        box.size = metrics.size;
        if (b == 0) continue;
        if (run.spacing != .none and element.boxRun(tape, n) != null) try element.retrimBox(system, gpa, tape, .{ .run = run, .shown = shown }, n, scale, before, box);
        if (!is_aligning or !baselines_of.isPlaced(tape, declared, boxes, @intCast(b))) continue;
        box.vertical_align = baselines_of.settled(
            system,
            paragraphs.alignmentOf(n),
            .{ .font = .of(tape, face, shown, scale) },
            try fittedIn(system, gpa, tape, declared, look, factor, baselines_of.runOf(tape, declared, boxes, box.parent), scale),
            boxes[box.parent],
            box.line_height,
            scale,
        );
    }
}

/// `run`, one of the paragraph `declared` or its anchor, on a line of `look` that
/// `text-fit` scales by `factor`.
fn fittedIn(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    declared: Tape.Paragraph,
    look: inline_layout.FirstLook,
    factor: f32,
    run: Tape.Text,
    scale: f32,
) @TypeOf(system.*).Error!baselines_of.Fitted {
    const anchor = tape.texts.items[declared.anchor];
    const shown = scaledRun(lineRun(look, anchor, declared.node, run), factor, scale);
    const spacing = lineSpacing(look, spacingOfRun(tape, anchor), spacingOfRun(tape, run));
    var fitted: baselines_of.Fitted = .of(tape, try system.matchVariant(gpa, shown.font, &spacing.variant), shown, scale);
    fitted.dominant = spacing.dominant_baseline;
    return fitted;
}

/// `run`, one of the paragraph `declared` or its anchor, on the line of byte
/// `offset` of the paragraph's text, whose first line and first letter are
/// `firsts`.
pub fn fittedAt(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    declared: Tape.Paragraph,
    firsts: ?Firsts,
    run: Tape.Text,
    offset: u32,
    scale: f32,
) @TypeOf(system.*).Error!baselines_of.Fitted {
    var look: inline_layout.FirstLook = .{};
    var factor: f32 = 1;
    if (firsts) |found| if (keptOfNode(tape, declared.node)) |kept| {
        if (found.line) |line| {
            if (line.look.isSized() and offset < lineEnd(kept, found)) look = line.look;
        }
        factor = kept.lines.fitsOf().factorAt(offset);
    };
    return fittedIn(system, gpa, tape, declared, look, factor, run, scale);
}

/// The run of a paragraph's root inline box as the edges of its lines have it.
pub const EdgeRuns = struct {
    first: Tape.Text,
    last: Tape.Text,
    /// On a line that no factor of its own scales.
    any: Tape.Text,
};

/// `run`, the anchor of the paragraph that text `index` of `tape` anchors, as the
/// root inline box has it on the first line, in the look a sheet's `::first-line`
/// gives the paragraph, and on the last.
pub fn edgeRuns(tape: *const Tape, index: u32, run: Tape.Text) EdgeRuns {
    const plain: EdgeRuns = .{ .first = run, .last = run, .any = run };
    const paragraphs = tape.paragraphScratch() orelse return plain;
    if (paragraphs.firsts.items.len == 0) return plain;
    const p = paragraphs.paragraphOfAnchor(index) orelse return plain;
    const firsts = paragraphs.firstsOf(paragraphs.declared.items[p].node) orelse return plain;
    const kept = &paragraphs.kept.items[p];
    const fits = kept.lines.fitsOf();
    const scale = kept.shaped.scale;
    return .{
        .first = scaledRun(if (firsts.line) |line| line.look.apply(run) else run, fits.factorAt(0), scale),
        .last = scaledRun(run, fits.lastFactor(), scale),
        .any = scaledRun(run, fits.commonFactor(), scale),
    };
}

/// `letter` with its margins, its border and its padding on the sides of the flow
/// of `mode`.
fn letterIn(mode: WritingMode, letter: inline_layout.FirstLetter) inline_layout.FirstLetter {
    var result = letter;
    result.margin = mode.flowEdges(letter.margin);
    result.border_widths = mode.flowEdges(letter.border_widths);
    result.padding = mode.flowEdges(letter.padding);
    return result;
}

/// Whether the margins, the border or the padding of a first letter take
/// room on the line.
fn hasFrame(letter: inline_layout.FirstLetter) bool {
    const frame = frameOf(letter);
    return frame.left != 0 or frame.right != 0 or frame.top != 0 or frame.bottom != 0;
}

/// Gives the first letter of paragraph `p`, which does not float, an inline
/// box of its own around its unit, as css-pseudo-4 §2.2 asks: its border and
/// padding grow its fragment from its font's content area, its edges and
/// margins take room on the line, and `paintRun` paints its background and
/// border under its glyphs.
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
    const run = runOf(tape, declared, firsts, unit);
    const face = try faceOf(system, gpa, tape, declared, firsts, unit);
    var made = element.metricsIn(system, tape, face, run, scale);
    const border = letter.border_widths;
    const padding = letter.padding;
    made.element = unit.element;
    made.parent = unit.box;
    made.vertical_align = letter.vertical_align;
    if (baselines_of.isShown(system, tape, paragraphs, tape.texts.items[declared.anchor])) {
        const boxes = shaped.boxes.items;
        const outer = try fittedAt(system, gpa, tape, declared, firsts, baselines_of.runOf(tape, declared, boxes, unit.box), unit.text_start, scale);
        var parent = boxes[unit.box];
        parent.size = outer.px;
        made.vertical_align = baselines_of.settled(system, letter.vertical_align, .{ .font = .of(tape, face, run, scale) }, outer, parent, made.line_height, scale);
    }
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

/// Where the first letter of a paragraph is among the units at its start.
const LetterPlace = union(enum) {
    /// In a run after them.
    open,
    /// Nowhere, since an atomic inline or a forced break comes first.
    none,
    /// In the run at this index.
    unit: usize,

    /// The place of the first letter in `units` of the paragraph `declared`
    /// of `tape`, whose text is `bytes`. Markers, boxes out of the flow and
    /// runs of white space are passed over (css-pseudo-4 §2.2.2).
    fn of(tape: *const Tape, declared: Tape.Paragraph, units: []const Unit, bytes: []const u8) LetterPlace {
        for (units, 0..) |unit, u| {
            if (unit.float != .none or isMarker(tape, declared.node, unit.element)) continue;
            if (unit.is_atomic) return .none;
            const run = bytes[unit.text_start..unit.text_end];
            if (std.mem.findNone(u8, run, " \t\r\n") != null) return .{ .unit = u };
            if (std.mem.findScalar(u8, run, '\n') != null) return .none;
        }
        return .open;
    }
};

/// Whether element `offset` of the paragraph at element `paragraph` is a
/// `::marker` or inside one.
fn isMarker(tape: *const Tape, paragraph: u32, offset: u32) bool {
    const nodes = tape.nodes.slice();
    var n = paragraph + offset;
    while (n != paragraph) : (n = nodes.items(.parent)[n]) {
        if (Tape.generatedOf(nodes, n) == .marker) return true;
    }
    return false;
}

/// Whether text goes on in `units`, which follow a run, before an atomic
/// inline.
fn goesOn(units: []const Unit) bool {
    for (units) |unit| {
        if (unit.float != .none) continue;
        if (unit.is_atomic) return false;
        if (unit.text_end > unit.text_start) return true;
    }
    return false;
}

/// Whether the first letter of a paragraph shapes with the text beside it,
/// so that the two are kerned: whether unit `u` of `shaped` or the one before
/// it is a first letter whose look changes no glyph, and no glyph stands for
/// both. A ligature keeps them apart, since it takes one color. Out of line,
/// as `runOf` says.
pub noinline fn joinsLetter(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    declared: Tape.Paragraph,
    firsts: Firsts,
    shaped: *const inline_layout.Shaped,
    u: usize,
    scale: f32,
) @TypeOf(system.*).Error!bool {
    const before = shaped.units.items[u - 1];
    const after = shaped.units.items[u];
    if (before.pseudo != .first_letter and after.pseudo != .first_letter) return false;
    if (firsts.letter.?.look.isSized()) return false;
    const run = runOf(tape, declared, firsts, before);
    const bytes = shaped.text.items[before.text_start..after.text_end];
    // Inlined here, as in `floatLetter`.
    const ref = try @call(.always_inline, @TypeOf(system.*).item, .{ system, gpa, bytes, run.font, run.size * scale, &.{}, 0, &.{} });
    for (system.lines.at(ref).glyphs) |glyph| {
        if (glyph.cluster == before.text_end - before.text_start) return true;
    }
    return false;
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
    const device: text_spacing.Device = .of(spacingOf(tape, declared, firsts, unit.*), run.size, scale);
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
    const metrics = element.metricsIn(system, tape, try faceOf(system, gpa, tape, declared, firsts, unit.*), run, scale);
    const frame = frameOf(letter);
    typographic.letter_extent = .{
        .w = advance + (frame.left + frame.right) * scale,
        .h = metrics.line_height + (frame.top + frame.bottom) * scale,
    };
    typographic.letter_ascent = metrics.ascent;
    typographic.letter_descent = metrics.descent;
    typographic.letter_leading = -metrics.bounds()[0] - metrics.ascent;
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
    dropSpace(tape, declared, firsts, &kept.shaped, typographic.letter_unit);
    // Layout sizes the floats of a paragraph that has some.
    try kept.lines.float_sizes.append(own_gpa, .of(typographic.letter_extent));
}

/// Gives the spaces after the first letter that unit `u` of `shaped` stands for
/// to that unit, so that no line shows them: the letter is out of the flow, and
/// a space that collapses goes at the start of a line (css-text-3 §4.1.2).
fn dropSpace(tape: *const Tape, declared: Tape.Paragraph, firsts: Firsts, shaped: *inline_layout.Shaped, u: usize) void {
    const letter = &shaped.units.items[u];
    for (shaped.units.items[u + 1 ..]) |*unit| {
        if (unit.is_atomic) return;
        const spaces = std.mem.trimStart(u8, shaped.text.items[unit.text_start..unit.text_end], " ");
        const start: u32 = @intCast(unit.text_end - spaces.len);
        if (start == unit.text_start and start != unit.text_end) return;
        const wrapping = spacingOf(tape, declared, firsts, unit.*).wrapping;
        if (start != unit.text_start and !wrapping.changesText() and !wrapping.isNone()) return;
        unit.text_start = start;
        letter.text_end = start;
        if (spaces.len != 0) return;
    }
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

/// Whether paragraph `p`, whose lines were just laid out at `limit`, is to be
/// laid out again, for where its first line ends or for the factors at which
/// `text-fit` scales its lines, which follow that. Out of line, as `runOf` says.
pub noinline fn isUnsettled(paragraphs: *inline_layout.Scratch, p: u32, limit: f32) bool {
    const kept = &paragraphs.kept.items[p];
    const fits = kept.lines.fitsOf();
    // Building the content at other factors leaves the first line's end.
    if (fits.state == .guessed or fits.state == .solved) kept.typographic.line_contents = kept.contents;
    if (isLineEndMoved(paragraphs, p, limit)) return true;
    if (!kept.lines.stepFits(kept.contents, limit)) return false;
    // Where no factor changed, the content stands and its lines do not.
    kept.limit = std.math.nan(f32);
    return true;
}

/// Whether paragraph `p`, whose lines were just laid out at `limit`, is to be
/// built and laid out again for where its first line ends, and steps
/// `Typographic.line_state` toward it. WebKit lays a first line out in its
/// own style (css-pseudo-4 §2.3.2), so a look that moves glyphs moves its
/// break. The end stands while the content and the limit do, so a steady
/// frame lays nothing out again.
fn isLineEndMoved(paragraphs: *inline_layout.Scratch, p: u32, limit: f32) bool {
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
/// baseline is its font's ascent and what its line has above that below the
/// top of its content box, as a line box of one line of `mode` puts it.
pub fn placeLetter(gpa: Allocator, kept: *inline_layout.Kept, mode: WritingMode, first_letter: inline_layout.FirstLetter, scale: f32) Allocator.Error!void {
    const typographic = &kept.typographic;
    if (!typographic.isLetterFloating() or typographic.letter_float >= kept.lines.own.items.len) return;
    const letter = letterIn(mode, first_letter);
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
    const over = typographic.letter_leading + if (mode.hasFlippedLines()) typographic.letter_descent else typographic.letter_ascent;
    const baseline = area.top + frame.top * scale + over;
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
/// it the rest: of each, the values that move a glyph, where a first line whose
/// look moves glyphs ends, and whether the letter has a box to paint, and the
/// factors that scale its lines. Colors and backgrounds are left out.
pub fn visitInputs(paragraphs: *const inline_layout.Scratch, p: u32, sink: anytype) @TypeOf(sink.*).Error!void {
    const kept = &paragraphs.kept.items[p];
    const firsts = paragraphs.firstsOf(paragraphs.declared.items[p].node) orelse return sinkValue(sink, @as(u8, 0));
    const no_size = std.math.nan(f32);
    const no_weight = std.math.maxInt(u8);
    const line: inline_layout.FirstLine = firsts.line orelse .{};
    try sinkValue(sink, [6]u32{
        @intFromBool(firsts.line != null),
        @bitCast(line.look.size orelse no_size),
        if (line.look.weight) |weight| @backingInt(weight) else no_weight,
        @bitCast(line.look.line_height orelse no_size),
        lineEnd(kept, firsts),
        @intFromBool(firsts.letter != null),
    });
    try visitSpacing(line.look, sink);
    const fits = kept.lines.fitsOf();
    if (fits.is_scaled) for (fits.lines.items) |fitted| try sinkValue(sink, [2]u32{ fitted.end, @bitCast(fitted.factor) });
    const letter = firsts.letter orelse return;
    try sinkValue(sink, [6]u32{
        @bitCast(letter.look.size orelse no_size),
        if (letter.look.weight) |weight| @backingInt(weight) else no_weight,
        @bitCast(letter.look.line_height orelse no_size),
        @backingInt(letter.float),
        @intFromBool(letter.hasBox()),
        @bitCast(letter.vertical_align),
    });
    try visitSpacing(letter.look, sink);
    const frame = [3]geometry.Edges{ letter.margin, letter.border_widths, letter.padding };
    for (frame) |edges| try sinkValue(sink, [4]f32{ edges.top, edges.right, edges.bottom, edges.left });
}

/// Hands `sink` the family, the spacing and the case of `look`, which move
/// glyphs too.
fn visitSpacing(look: inline_layout.FirstLook, sink: anytype) @TypeOf(sink.*).Error!void {
    const no_size = std.math.nan(f32);
    const none: style.paint.AnyDistance = .{ .distance = .{ .px = no_size, .percent = no_size } };
    const letter = look.letter_spacing orelse none;
    const word = look.word_spacing orelse none;
    const transform_of: style.text_spacing.Transform = look.text_transform orelse .{};
    try sinkValue(sink, [8]u32{
        if (look.family) |family| @backingInt(family) else std.math.maxInt(u32),
        @bitCast(letter.distance.px),
        @bitCast(letter.distance.percent),
        @bitCast(word.distance.px),
        @bitCast(word.distance.percent),
        @intFromBool(look.text_transform != null),
        @backingInt(transform_of.case) | (@as(u32, @intFromBool(transform_of.full_width)) << 8) |
            (@as(u32, @intFromBool(transform_of.full_size_kana)) << 9) | (@as(u32, @intFromBool(transform_of.math_auto)) << 10),
        @backingInt(transform_of.language),
    });
    for ([_]?*const style.Calculation{ letter.calculation, word.calculation }) |any| if (any) |calculation| try visitCalculation(calculation, sink);
    try sinkValue(sink, look.variant orelse text.Variant.none);
    try sinkValue(sink, [4]u8{
        @intFromBool(look.variant != null),
        if (look.italic) |italic| @intFromBool(italic) else 2,
        if (look.ruby_position) |position| @backingInt(position) else 2,
        if (look.dominant_baseline) |baseline| @backingInt(baseline) else std.math.maxInt(u8),
    });
}

/// Hands `sink` what `calculation`, that of a length of a look, holds. Out of
/// line, as few lengths have one.
noinline fn visitCalculation(calculation: *const style.Calculation, sink: anytype) @TypeOf(sink.*).Error!void {
    for (calculation.nodes) |node| {
        try sinkValue(sink, node.value.value);
        try sinkValue(sink, [5]u8{ @backingInt(node.tag), @backingInt(node.value.unit), @backingInt(node.first), @backingInt(node.next), @backingInt(node.rounding) });
    }
}

fn sinkValue(sink: anytype, value: anytype) @TypeOf(sink.*).Error!void {
    return sink.update(std.mem.asBytes(&value));
}

/// Appends the records of a floating first letter to `made`, the records
/// `makeParagraphRecords` is making of a paragraph of `mode`, after every
/// glyph's, and notes where they are. Returns false when the atlas started over under them, as
/// `System.appendGlyphRecords` does. Out of line, so that
/// `makeParagraphRecords` makes every other paragraph's records as it did.
pub noinline fn appendLetterRecords(
    system: anytype,
    gpa: Allocator,
    own_gpa: Allocator,
    kept: *inline_layout.Kept,
    target: *scene.Scene,
    mode: WritingMode,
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
    const is_whole = if (mode.isVertical())
        try system.appendVerticalRecords(mode, gpa, typographic.letter_size, glyphs, pens, typographic.letter_firsts.items, target.scale, target, made)
    else
        try @call(.always_inline, @TypeOf(system.*).appendGlyphRecords, .{ system, gpa, typographic.letter_size, glyphs, pens, typographic.letter_firsts.items, target.scale, target, made });
    typographic.letter_records = .{ start, @intCast(made.items.len) };
    return is_whole;
}

/// `text/element.zig`'s `paintRun` for a run of a paragraph in a tape whose
/// paragraphs have a first line or a first letter: each unit of the run
/// copies its records in the color of the line or the letter they stand
/// for, over the box of the first letter.
pub noinline fn paintRun(
    gpa: Allocator,
    tape: *Tape,
    paragraphs: *inline_layout.Scratch,
    p: u32,
    n: u32,
    origin: geometry.Point,
    pictures: layers.Pictures,
    out: *std.ArrayList(scene.Record),
) Allocator.Error!void {
    const scale = pictures.target.scale;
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
    const lie: flows.Lines = .of(tape, declared.node);
    // The records before this one are those of the first line.
    const line_records: u32 = if (lines.len > 1) kept.glyph_records.items[lines[0].end] else std.math.maxInt(u32);
    const inks: Inks = .of(tape, paragraphs, p, run.*);
    const letter_unit = typographic.letter_unit;
    const is_floating = typographic.isLetterFloating();

    var count: usize = 1;
    for (start..end) |u| count += kept.unit_records.items[u][1] - kept.unit_records.items[u][0];
    if (is_floating) count += typographic.letter_records[1] - typographic.letter_records[0];
    const letter_box = if (!is_floating and letter_unit >= start and letter_unit < end) letterBox(kept) else null;
    if (letter_box) |b| {
        for (kept.lines.fragments.items) |fragment| count += @intFromBool(fragment.box == b);
    }
    try out.ensureUnusedCapacity(gpa, count);
    if (firsts.letter) |letter| {
        if (is_floating and letter_unit >= start and letter_unit < end and letter.hasBox()) {
            // The box covers whole pixels, as that of a float of text does.
            const rect = lie.toTape(element.snapped(typographic.letter_rect, scale, kept.corner.offset()));
            try paintBox(gpa, &letter, .{ .x = origin.x + rect.x, .y = origin.y + rect.y, .w = rect.w, .h = rect.h }, pictures, count, out);
        }
        if (letter_box) |b| {
            if (letter.hasBox()) for (kept.lines.fragments.items) |fragment| {
                if (fragment.box != b) continue;
                try paintBox(gpa, &letter, inline_layout.Fragments.rectIn(lie, fragment, origin, kept.corner.offset(), scale), pictures, count, out);
            };
        }
    }
    run.first_record = @intCast(out.items.len);
    for (start..end) |u| {
        if (u == letter_unit) {
            const range = if (is_floating) typographic.letter_records else kept.unit_records.items[u];
            place(out, kept.records.items[range[0]..range[1]], origin, inks.letter);
            continue;
        }
        if (units[u].is_atomic) continue;
        const range = kept.unit_records.items[u];
        const middle = std.math.clamp(line_records, range[0], range[1]);
        place(out, kept.records.items[range[0]..middle], origin, inks.line);
        place(out, kept.records.items[middle..range[1]], origin, inks.own);
    }
    run.end_record = @intCast(out.items.len);
}

/// Appends the border box `rect` of first letter `letter` to `out`, which
/// has room for it: its background color, its pictures over that and its
/// border, and leaves room for `room` records after it.
fn paintBox(gpa: Allocator, letter: *const inline_layout.FirstLetter, rect: geometry.Rect, pictures: layers.Pictures, room: usize, out: *std.ArrayList(scene.Record)) Allocator.Error!void {
    var box: scene.Record = .quad(.{
        .rect = rect,
        .background = faded(letter.background, letter.opacity),
        .border_color = faded(letter.border_color, letter.opacity),
        .border_widths = letter.border_widths,
        .corner_radii = letter.radius,
    });
    if (letter.backgrounds.len == 0) return out.appendAssumeCapacity(box);
    out.appendAssumeCapacity(.quad(.{ .rect = rect, .background = faded(letter.background, letter.opacity), .corner_radii = letter.radius }));
    const widths = letter.border_widths;
    const insets: geometry.Edges = .{
        .top = widths.top + letter.padding.top,
        .right = widths.right + letter.padding.right,
        .bottom = widths.bottom + letter.padding.bottom,
        .left = widths.left + letter.padding.left,
    };
    const first = out.items.len;
    _ = try layers.append(gpa, out, pictures, .of(rect, letter.radius, widths, insets), letter.backgrounds);
    if (letter.opacity != 1) for (out.items[first..]) |*record| {
        record.* = record.faded(letter.opacity);
    };
    box.color.a = 0;
    try out.ensureUnusedCapacity(gpa, room + 1);
    out.appendAssumeCapacity(box);
}

/// The color of `run` as the first letter of paragraph `p`, or, where `letter`
/// is null, as it stands on its first line.
pub fn colorOf(tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32, letter: ?inline_layout.FirstLetter, run: Tape.Text) geometry.Color {
    const outer = ruby.firstLineAround(tape, paragraphs, paragraphs.declared.items[p].node);
    const color = lineColor(tape, paragraphs, outer orelse p, run);
    return if (letter) |own| own.look.color orelse color else color;
}

/// Whether text element `n` of `tape` is in a paragraph whose first line or
/// first letter draws a box or lines, which its glyphs stand over.
pub fn hasDrawnFirsts(tape: *const Tape, n: u32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    if (paragraphs.firsts.items.len == 0) return false;
    const p = ruby.paragraphAround(tape, paragraphs, n) orelse return false;
    const firsts = paragraphs.firstsOf(paragraphs.declared.items[p].node) orelse return false;
    return firsts.hasBox() or firsts.hasLines();
}

/// The colors of the glyphs of a run: of the first letter, of the rest of the
/// first line, and of the lines after it.
const Inks = struct {
    letter: geometry.Color,
    line: geometry.Color,
    own: geometry.Color,

    /// Those of `run`, a run of paragraph `p`.
    fn of(tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32, run: Tape.Text) Inks {
        const node = paragraphs.declared.items[p].node;
        // An annotation on the first line of its paragraph inherits from it,
        // on every line of its own.
        const outer = ruby.firstLineAround(tape, paragraphs, node);
        const own = if (outer) |o| lineColor(tape, paragraphs, o, run) else run.color;
        const line = if (outer == null) lineColor(tape, paragraphs, p, run) else own;
        const firsts = paragraphs.firstsOf(node) orelse return .{ .letter = line, .line = line, .own = own };
        const letter = firsts.letter orelse return .{ .letter = line, .line = line, .own = own };
        return .{ .letter = faded(letter.look.color orelse line, letter.opacity), .line = line, .own = own };
    }
};

/// Gives the glyphs that `paintRun` and `element.paintMarks` drew for element
/// `n` of `tape` the colors they have where its text is in `color`, faded by
/// `alpha` as `looks.recolor` fades them. Returns whether a record changed.
/// Out of line, as few tapes style a first line or a first letter.
pub noinline fn recolorRun(tape: *const Tape, records: []scene.Record, n: u32, color: geometry.Color, alpha: f32) bool {
    const paragraphs = tape.paragraphScratch().?;
    const index = tape.nodes.items(.payload)[n];
    var run = tape.texts.items[index];
    const p = ruby.paragraphAround(tape, paragraphs, n) orelse return looks.recolor(records, run.first_record, run.end_record, color, alpha);
    const kept = &paragraphs.kept.items[p];
    // A paragraph laid out since is painted before it shows.
    if (kept.records_layouts != kept.layouts or run.first_record > run.end_record or run.end_record > records.len) return false;
    run.color = color;
    const inks: Inks = .of(tape, paragraphs, p, run);
    const declared = paragraphs.declared.items[p];
    var glyphs: Glyphs = .{ .records = records[run.first_record..run.end_record], .alpha = alpha };
    glyphs.is_changed = recolorLines(tape, records, n, declared, inks);
    if (index == declared.anchor) {
        glyphs.recolor(kept.typographic.mark_records, inks.line);
    } else {
        const lines = kept.lines.lines.items;
        const line_records: u32 = if (lines.len > 1) kept.glyph_records.items[lines[0].end] else std.math.maxInt(u32);
        const units = kept.shaped.units.items;
        const offset = n - declared.node;
        const start = std.sort.lowerBound(Unit, units, offset, orderUnit);
        var end = start;
        while (end < units.len and units[end].element == offset) end += 1;
        for (start..end) |u| {
            if (u == kept.typographic.letter_unit) {
                const range = if (kept.typographic.isLetterFloating()) kept.typographic.letter_records else kept.unit_records.items[u];
                glyphs.recolor(range[1] - range[0], inks.letter);
                continue;
            }
            if (units[u].is_atomic) continue;
            const range = kept.unit_records.items[u];
            const middle = std.math.clamp(line_records, range[0], range[1]);
            glyphs.recolor(middle - range[0], inks.line);
            glyphs.recolor(range[1] - middle, inks.own);
        }
        // The marks of emphasis come after the text.
        if (glyphs.records.len == 0 or kept.typographic.emphasis_records.items.len != units.len) return glyphs.is_changed;
        const firsts: Firsts = paragraphs.firstsOf(declared.node) orelse .{ .node = declared.node };
        for (units[start..end], kept.typographic.emphasis_records.items[start..end]) |unit, count| {
            const shown = lookOn(tape, declared, firsts, unit, run);
            const marks = emphasis.of(tape, shown) orelse continue;
            if (marks.color == null) glyphs.recolor(count, shown.color) else _ = glyphs.take(count);
        }
    }
    return glyphs.is_changed;
}

/// Gives the lines in `currentcolor` of the first line of `declared`, where `n`
/// is its anchor, or of its first letter, where that stands in text `n`, the
/// color of theirs in `inks`. Returns whether a record changed.
fn recolorLines(tape: *const Tape, records: []scene.Record, n: u32, declared: Tape.Paragraph, inks: Inks) bool {
    const is_anchor = tape.nodes.items(.payload)[n] == declared.anchor;
    var is_changed = false;
    for (text_decoration.drawnOf(tape)) |*drawn| {
        const color = switch (drawn.by) {
            .decor => continue,
            .first_line => |paragraph| if (is_anchor and paragraph == declared.node) inks.line else continue,
            .first_letter => |paragraph| if (drawn.text == n and paragraph == declared.node) inks.letter else continue,
        };
        if (drawn.recolor(records, color, looks.alphaOf(tape, drawn.text))) is_changed = true;
    }
    return is_changed;
}

/// Goes over the glyphs among the records of a run, which may stand between
/// the backgrounds of a line.
const Glyphs = struct {
    records: []scene.Record,
    alpha: f32,
    is_changed: bool = false,

    /// Gives the next `count` glyphs the color `color`.
    fn recolor(glyphs: *Glyphs, count: u32, color: geometry.Color) void {
        const records = glyphs.take(count);
        if (looks.recolor(records, 0, @intCast(records.len), color, glyphs.alpha)) glyphs.is_changed = true;
    }

    /// Returns the records up to the end of the next `count` glyphs, or all
    /// where fewer are left, and goes on past them.
    fn take(glyphs: *Glyphs, count: u32) []scene.Record {
        var left = count;
        var end: usize = 0;
        while (left != 0 and end < glyphs.records.len) : (end += 1) switch (glyphs.records[end].kind) {
            .glyph, .image => left -= 1,
            .quad, .shadow, .gradient => {},
        };
        defer glyphs.records = glyphs.records[end..];
        return glyphs.records[0..end];
    }
};

/// The color of `run` as it stands on the first line of paragraph `p`.
fn lineColor(tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32, run: Tape.Text) geometry.Color {
    const declared = paragraphs.declared.items[p];
    const firsts = paragraphs.firstsOf(declared.node) orelse return run.color;
    const line = firsts.line orelse return run.color;
    return lineRun(line.look, tape.texts.items[declared.anchor], declared.node, run).color;
}

/// The color of the block's own text on the first line of paragraph `p` and on
/// the lines after it.
pub fn colorsOf(tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32) [2]geometry.Color {
    const declared = paragraphs.declared.items[p];
    const anchor = tape.texts.items[declared.anchor];
    const firsts = paragraphs.firstsOf(declared.node) orelse return .{ anchor.color, anchor.color };
    const line = firsts.line orelse return .{ anchor.color, anchor.color };
    return .{ line.look.color orelse anchor.color, anchor.color };
}

/// Appends the backgrounds that the first line of paragraph `p` of `tape` has,
/// if any, to `out`, under all that the line holds, and leaves room there for
/// `room` records after it. Returns the rectangle it fills, or an empty one.
pub noinline fn paintLine(gpa: Allocator, tape: *Tape, p: u32, pictures: layers.Pictures, room: usize, out: *std.ArrayList(scene.Record)) Allocator.Error!geometry.Rect {
    const paragraphs = tape.paragraphScratch().?;
    const kept = &paragraphs.kept.items[p];
    const node = paragraphs.declared.items[p].node;
    const firsts = paragraphs.firstsOf(node) orelse return .{};
    const line = firsts.line orelse return .{};
    if (!line.hasBackground() or !kept.is_shaped or std.math.isNan(kept.limit) or kept.lines.lines.items.len == 0) return .{};
    const first = kept.lines.lines.items[0];
    const typographic = &kept.typographic;
    const root: inline_layout.Fragment = .{ .box = 0, .rect = .{
        .x = first.offset,
        .y = first.top + first.baseline - if (kept.lines.is_flipped) typographic.line_descent else typographic.line_ascent,
        .w = first.width,
        .h = typographic.line_ascent + typographic.line_descent,
    } };
    const origin = css_position.lineOrigin(tape, node, kept.inset, node + 1);
    const rect = inline_layout.Fragments.rectIn(.of(tape, node), root, origin, kept.corner.offset(), pictures.target.scale);
    try out.ensureTotalCapacity(gpa, out.items.len + 1 + room);
    out.appendAssumeCapacity(.quad(.{ .rect = rect, .background = line.background }));
    if (line.backgrounds.len != 0) {
        _ = try layers.append(gpa, out, pictures, .of(rect, .{}, .{}, .{}), line.backgrounds);
        try out.ensureUnusedCapacity(gpa, room);
    }
    return rect;
}

/// `color` under an opacity, which fades each record, as an element's does.
pub fn faded(color: geometry.Color, opacity: f32) geometry.Color {
    if (opacity == 1) return color;
    var result = color;
    result.a = @trunc(@as(f32, @floatFromInt(color.a)) * opacity + 0.5);
    return result;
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
        .{ " \nSecond line", null },
        .{ "\u{201c} Q", "\u{201c} Q" },
        // A space ends it, since it is a word separator, and an em space is
        // none.
        .{ "A , b", "A" },
        .{ "A\u{2003}.b", "A\u{2003}." },
        .{ "A.\u{201d} more", "A.\u{201d}" },
        // A letter with its accent is one grapheme cluster.
        .{ "e\u{301}t\u{e9}", "e\u{301}" },
        // A dash and an opening mark go with the letter after them alone.
        .{ "-dash", "-d" },
        .{ "a-b", "a" },
        .{ "f(x)", "f" },
        .{ "_f_x", "_f_" },
        .{ "IJssel", "I" },
        // A control is a letter as another character is, but for one that
        // ends the line.
        .{ "\x19Test", "\x19" },
        .{ "\"\x0bTest", "\"\x0b" },
        .{ "\"\u{85}Test", null },
        .{ "...", null },
        .{ "", null },
    };
    for (cases) |case| {
        const found = letterRange(case[0], .{});
        const expected = case[1] orelse {
            try testing.expectEqual(null, found);
            continue;
        };
        const range = found orelse return error.TestExpectedLetter;
        try testing.expectEqualStrings(expected, case[0][range[0]..range[1]]);
    }
    try testing.expectEqual([2]u32{ 0, 2 }, letterRange("IJssel", .{ .has_digraph = true }).?);
    try testing.expectEqual([2]u32{ 0, 1 }, letterRange("Ijota", .{ .has_digraph = true }).?);
    // Punctuation alone is the letter's part of a run that another follows.
    try testing.expectEqual([2]u32{ 1, 2 }, letterRange(" \"", .{ .goes_on = true }).?);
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

test "the first letter comes after a marker and in the first run alone, and is kerned with the text after it (css-pseudo-4 §2.2.2)" {
    const Marked = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .classes = &.{.fromName("para")} }, .{});
            defer ui.closeParagraph(p);
            {
                const box = ui.open(.{});
                defer ui.close(box);
                ui.write("\u{201c}", .{});
            }
            ui.write("abc", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Marked, .{}, .{ .sheet =
        \\.para { display: list-item; list-style: inside decimal }
        \\.para::first-letter { color: #00ff00 }
    });
    defer window.deinit();
    try window.frame();
    const shaped = &keptOf(&window).shaped;
    var letters: usize = 0;
    for (shaped.units.items) |unit| {
        if (unit.pseudo != .first_letter) continue;
        letters += 1;
        try testing.expectEqualStrings("\u{201c}", shaped.text.items[unit.text_start..unit.text_end]);
    }
    try testing.expectEqual(1, letters);
}

/// A paragraph of two lines in one inline box.
const Boxed = struct {
    pub const Props = struct {};

    pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .classes = &.{.fromName("para")} }, .{});
        defer ui.closeParagraph(p);
        const box = ui.open(.{ .background = .rgb(0x00ff00), .classes = &.{.fromName("box")} });
        defer ui.close(box);
        ui.write("aaaa bbbb", .{});
    }

    fn open(sheet: []const u8) !TestWindow {
        var window: TestWindow = try .init(testing.allocator, testing.io, Boxed, .{}, .{ .sheet = sheet });
        errdefer window.deinit();
        try window.frame();
        return window;
    }
};

test "the strut of a first line and of the boxes on it takes the line's look (css-pseudo-4 §2.1.3)" {
    var window = try Boxed.open(
        \\.para { font-size: 20px; line-height: 60px; width: 40px }
        \\.para::first-line { font-size: 10px; line-height: 12px }
    );
    defer window.deinit();
    const lines = &keptOf(&window).lines;
    try testing.expectEqual(2, lines.lines.items.len);
    try testing.expectEqual(12, lines.lines.items[0].height);
    try testing.expectEqual(60, lines.lines.items[1].height);
    // Each fragment is as tall as the font its line shows it in, 11 at 10
    // pixels.
    try testing.expectEqual(2, lines.fragments.items.len);
    try testing.expectEqual(11, lines.fragments.items[0].rect.h);
    try testing.expectEqual(20, lines.fragments.items[1].rect.h);
}

test "an inline box on a first line is cut to the edges of the font it has there (css-inline-3 §6.2, css-pseudo-4 §2.1.3)" {
    inline for (.{ "horizontal-tb", "vertical-lr" }) |mode| {
        var window = try Boxed.open(
            \\.para { font-size: 20px; line-height: 60px; width: 40px; height: 40px; text-orientation: sideways; writing-mode:
        ++ " " ++ mode ++
            \\ }
            \\.para::first-line { font-size: 10px }
            \\.box { text-box: trim-both ex alphabetic }
        );
        defer window.deinit();
        const lines = &keptOf(&window).lines;
        try testing.expectEqual(2, lines.fragments.items.len);
        // The x-height is half the size, and stands on the baseline.
        for (lines.fragments.items, lines.lines.items, [_]f32{ 5, 10 }) |fragment, line, height| {
            const baseline = line.top + line.baseline;
            try testing.expectEqual(height, fragment.rect.h);
            try testing.expectEqual(if (lines.is_flipped) baseline else baseline - height, fragment.rect.y);
        }
    }
}

test "a first letter fades by its opacity" {
    var window = try open(testing.allocator, "abc",
        \\.para { color: #000000 }
        \\.para::first-letter { opacity: 0.5 }
    );
    defer window.deinit();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var alphas: [3]u8 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        alphas[count] = record.color.a;
        count += 1;
    }
    try testing.expectEqualSlices(u8, &.{ 128, 255, 255 }, &alphas);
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

test "the float of a first letter is as wide as its glyphs, under a background of whole pixels" {
    // The letter is 15.5 wide at 31 pixels.
    var window = try open(testing.allocator, "Once upon",
        \\.para { font-size: 10px; width: 100px }
        \\.para::first-letter { float: left; font-size: 31px; background: #00ff00 }
    );
    defer window.deinit();
    try testing.expectEqual(15.5, keptOf(&window).lines.own.items[0].right);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (!std.meta.eql(record.color, geometry.Color.rgb(0x00ff00))) continue;
        try testing.expectEqual(16, record.rect.w);
        break;
    } else return error.TestExpectedBackground;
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

test "white space collapses before a first line changes the case of its text (css-text-3 §2.1)" {
    var window = try open(testing.allocator, "  aaa \n bbb   ccc",
        \\.para { font-size: 10px; width: 45px; white-space: normal }
        \\.para::first-line { text-transform: uppercase }
    );
    defer window.deinit();
    const kept = keptOf(&window);
    try testing.expectEqualStrings("AAA BBB ccc", kept.shaped.text.items);
    try testing.expectEqual(2, kept.lines.lines.items.len);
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

test "the background of a first line goes under an atomic inline that starts it, and under the boxes of its runs" {
    const Mixed = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .classes = &.{.fromName("para")} }, .{});
            defer ui.closeParagraph(p);
            ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = 10 }, .height = .{ .fixed = 4 }, .background = .rgb(0x0000ff) }));
            const run = ui.open(.{ .background = .rgb(0xff0000) });
            defer ui.close(run);
            ui.write("aa", .{});
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Mixed, .{}, .{ .sheet =
        \\.para { font-size: 10px; width: 100px }
        \\.para::first-line { background-color: #00ff00 }
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    const colors = [_]u24{ 0x00ff00, 0x0000ff, 0xff0000 };
    for (colors, records[0..3]) |color, record| try testing.expectEqual(geometry.Color.rgb(color), record.color);
    try testing.expectEqual(20, records[0].rect.w);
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
