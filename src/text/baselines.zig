//! Which baseline of an inline box or an atomic inline stands on the same one
//! of the box around it (css-inline-3 §4), where a font says how far apart the
//! two are: the lines of a paragraph know a box by the baseline its text stands
//! on, and take the rest as a length.

const std = @import("std");
const Allocator = std.mem.Allocator;
const element = @import("element.zig");
const inline_layout = @import("../layout/inline.zig");
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const typographic = @import("typographic.zig");
const vertical = @import("vertical.zig");
const Writing = @import("../style/writing_mode.zig").Writing;
const VerticalAlign = inline_layout.VerticalAlign;

/// A font at the size a line shows it in, in device pixels.
pub const Fitted = struct {
    face: text.FontId,
    px: f32,
    /// How the text of its box sets, and the baseline that what is in it stands
    /// on.
    writing: Writing,
    dominant: text.Baseline,

    /// That of `run`, which `face` draws at `scale`.
    pub fn of(tape: *const Tape, face: text.FontId, run: Tape.Text, scale: f32) Fitted {
        const spacing = if (run.spacing == .none) null else tape.spacings.?.get(run.spacing);
        return .{
            .face = face,
            .px = run.size * scale,
            .writing = if (spacing) |found| found.writing else .{},
            .dominant = if (spacing) |found| found.dominant_baseline else .auto,
        };
    }

    /// Which of its baselines a box in it that asks for `alignment` stands on.
    fn baselineFor(outer: Fitted, alignment: text.Baseline) text.Baseline {
        const asked = if (alignment != .auto) alignment else outer.dominant;
        if (asked != .auto) return asked;
        return if (vertical.isCentral(outer.writing)) .central else .alphabetic;
    }
};

/// What stands on a line: a text, or a box with no line of its own, by how far
/// under its over edge it stands on the baseline and how high it is, whose
/// baselines are at its edges and its middle (css-inline-3 §A.3).
pub const Placed = union(enum) {
    font: Fitted,
    box: struct { ascent: f32, height: f32 },
};

/// How far `baseline` of `placed` is above the one its text stands on, in device
/// pixels. Asserts that it is one that `settled` asks for.
fn heightOf(system: anytype, placed: Placed, baseline: text.Baseline) f32 {
    const own = switch (placed) {
        .box => |box| return switch (baseline) {
            .alphabetic, .ideographic => box.ascent - box.height,
            .central, .mathematical => box.ascent - box.height / 2,
            .hanging => box.ascent,
            .auto, .middle, .text_top, .text_bottom => unreachable,
        },
        .font => |font| font,
    };
    const height = system.baselineHeight(own.face, own.px, baseline);
    return if (vertical.isCentral(own.writing)) height - vertical.alphabeticDrop(system.fontMetrics(own.face, own.px)) else height;
}

/// `vertical_align` of `own`, a box of `line_height` in the box `parent`, whose
/// font is `outer`, with the lines knowing all of it: the baseline that a font
/// gives has become a length.
pub fn settled(system: anytype, vertical_align: VerticalAlign, own: Placed, outer: Fitted, parent: inline_layout.Box, line_height: f32, scale: f32) VerticalAlign {
    if (vertical_align.isLineEdge()) return vertical_align;
    const baseline = outer.baselineFor(vertical_align.alignment);
    const is_of_box = switch (baseline) {
        .middle, .text_top, .text_bottom => true,
        else => false,
    };
    var result = vertical_align;
    result.alignment = if (is_of_box) baseline else .auto;
    const drop = switch (baseline) {
        // The lines place these by the layout bounds of the box, as CSS 2.2 has it
        // and as browsers do, and take the middle of the text over where it stands
        // as half its x-height.
        .text_top, .text_bottom => 0,
        .middle => parent.x_height / 2 - system.baselineHeight(outer.face, outer.px, .middle),
        else => heightOf(system, own, baseline) - heightOf(system, .{ .font = outer }, baseline),
    };
    return result.lowered(drop, parent, line_height, scale);
}

/// Whether what is in the paragraph that `anchor` of `tape` anchors may stand on
/// another baseline than its text, which `alignBoxes` then works out.
pub inline fn isShown(system: anytype, tape: *const Tape, paragraphs: *const inline_layout.Scratch, anchor: Tape.Text) bool {
    if (paragraphs.has_baselines or system.raisesAlphabetic()) return true;
    const table = tape.spacings orelse return false;
    return table.has_baselines or (anchor.spacing != .none and table.writingOf(anchor.spacing).mode.isVertical());
}

/// The run whose font box `b` of `boxes` has, those of the paragraph `declared`
/// of `tape`: that of the box around one with no text.
pub fn runOf(tape: *const Tape, declared: Tape.Paragraph, boxes: []const inline_layout.Box, b: u32) Tape.Text {
    var at = b;
    while (at != 0) : (at = boxes[at].parent) {
        if (element.boxRun(tape, declared.node + boxes[at].element)) |run| return run;
    }
    return tape.texts.items[declared.anchor];
}

/// Whether box `b` of `boxes`, those of the paragraph `declared`, stands where its
/// element's `vertical-align` puts it. The box of a first letter has the element
/// of a text and stands where the letter says, one around a ruby base has the
/// element of the box in it, and one out of flow stands on no line.
pub fn isPlaced(tape: *const Tape, declared: Tape.Paragraph, boxes: []const inline_layout.Box, b: u32) bool {
    const n = declared.node + boxes[b].element;
    if (tape.nodes.items(.kind)[n] != .box or inline_layout.isOutOfFlow(tape, n)) return false;
    return b + 1 == boxes.len or boxes[b + 1].element != boxes[b].element;
}

/// Puts each inline box and each atomic inline of paragraph `p`, whose text is
/// not yet shaped, where its baseline stands on that of the box around it. Out
/// of line, as few paragraphs align another baseline.
pub noinline fn alignBoxes(system: anytype, gpa: Allocator, tape: *const Tape, paragraphs: *const inline_layout.Scratch, p: u32, scale: f32) @TypeOf(system.*).Error!void {
    const declared = paragraphs.declared.items[p];
    const kept = &paragraphs.kept.items[p];
    const boxes = kept.shaped.boxes.items;
    const firsts = if (paragraphs.firsts.items.len != 0) paragraphs.firstsOf(declared.node) else null;
    for (boxes[1..], 1..) |*box, b| {
        if (!isPlaced(tape, declared, boxes, @intCast(b))) continue;
        const n = declared.node + box.element;
        const own = runOf(tape, declared, boxes, @intCast(b));
        const outer = runOf(tape, declared, boxes, box.parent);
        box.vertical_align = settled(
            system,
            paragraphs.alignmentOf(n),
            .{ .font = .of(tape, try element.faceOf(system, gpa, tape, own), own, scale) },
            .of(tape, try element.faceOf(system, gpa, tape, outer), outer, scale),
            boxes[box.parent],
            box.line_height,
            scale,
        );
    }
    for (kept.shaped.units.items) |*unit| {
        if (!unit.is_atomic or unit.float != .none) continue;
        const n = declared.node + unit.element;
        // A block on a line of its own and what holds the edge of an inline box
        // are atomic too.
        if (tape.nodes.items(.kind)[n] == .box and !inline_layout.isAtomic(tape, n)) continue;
        const outer = try typographic.fittedAt(system, gpa, tape, declared, firsts, runOf(tape, declared, boxes, unit.box), unit.text_start, scale);
        // The line of the unit may show the box around it in another size.
        var parent = boxes[unit.box];
        parent.size = outer.px;
        unit.vertical_align = settled(
            system,
            paragraphs.alignmentOf(n),
            try placedAt(system, gpa, tape, paragraphs, kept, declared, n, unit.*, scale),
            outer,
            parent,
            parent.line_height,
            scale,
        );
    }
}

/// Atomic inline `n` of the paragraph `declared`, which `unit` stands for: the
/// font of the line that gives its baseline, or its box where none does.
fn placedAt(
    system: anytype,
    gpa: Allocator,
    tape: *const Tape,
    paragraphs: *const inline_layout.Scratch,
    kept: *const inline_layout.Kept,
    declared: Tape.Paragraph,
    n: u32,
    unit: inline_layout.Unit,
    scale: f32,
) @TypeOf(system.*).Error!Placed {
    const box: Placed = .{ .box = .{ .ascent = unit.ascent, .height = unit.height } };
    if (tape.nodes.items(.kind)[n] != .box) return box;
    const stand = try element.lineBaseline(system, gpa, tape, paragraphs, kept, declared, n, scale) orelse return box;
    if (stand.is_box) {
        // Its baseline is where that of the line has it: in the middle of the item,
        // or at its under edge.
        const height = kept.float_rects.items[stand.node - declared.node - 1].h * scale;
        const is_central = vertical.isCentral(element.writingOf(tape, tape.texts.items[declared.anchor]));
        return .{ .box = .{ .ascent = if (is_central) height / 2 else height, .height = height } };
    }
    const run = lineRun(tape, paragraphs, stand.node, inline_layout.takesLastLine(tape, paragraphs, n)) orelse return box;
    return .{ .font = .of(tape, try element.faceOf(system, gpa, tape, run), run, scale) };
}

/// The run of the root inline box of the first line in flow inside element `n` of
/// `tape`, or of the last, or null for an element without a line.
fn lineRun(tape: *const Tape, paragraphs: *const inline_layout.Scratch, n: u32, is_last: bool) ?Tape.Text {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    var found: ?Tape.Text = null;
    var c = n;
    while (c < ends[n]) {
        const run = switch (kinds[c]) {
            .box => box: {
                if (c != n and (inline_layout.floatOf(tape, c) != .none or inline_layout.isOutOfFlow(tape, c))) {
                    c = ends[c];
                    continue;
                }
                const q = paragraphs.paragraphOfNode(c) orelse {
                    c += 1;
                    continue;
                };
                break :box tape.texts.items[paragraphs.declared.items[q].anchor];
            },
            .text => tape.texts.items[nodes.items(.payload)[c]],
            else => {
                c += 1;
                continue;
            },
        };
        if (!is_last) return run;
        found = run;
        c = ends[c];
    }
    return found;
}
