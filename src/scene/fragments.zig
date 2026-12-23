//! Paints the elements of a tape with columns, once `layout/fragments.zig`
//! cut them: a box that is broken as its fragments, the lines of a paragraph
//! in the columns they stand in, and the rules between columns.

const std = @import("std");
const Allocator = std.mem.Allocator;
const css_columns = @import("../layout/columns.zig");
const css_fragments = @import("../layout/fragments.zig");
const geometry = @import("../geometry.zig");
const inline_layout = @import("../layout/inline.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Rect = geometry.Rect;
const Fragment = css_fragments.Fragment;
const Piece = css_fragments.Piece;
const Record = scene.Record;
const Scene = scene.Scene;
const Segment = scene.Segment;

/// `scene.paintOwn` for a tape with columns.
pub fn paintOwn(
    target: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: u32,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    const columns = tape.columnScratch() orelse return scene.paintOwn(target, gpa, system, frame, tape, segment, segments, n, alpha);
    var drawn: ?Rect = null;
    if (hasBrokenClip(tape, columns, n)) {
        const place = columns.cut.places.items[n];
        for (place.first..place.last + 1) |k| {
            const run = segment.clips.items.len;
            const band = clipIn(tape, columns, n, @intCast(k));
            try openCut(gpa, tape, segment, band);
            if (try paintPart(target, gpa, system, frame, tape, segment, segments, n, alpha, @intCast(k))) |part| {
                const shown = scene.intersect(part, band);
                drawn = if (drawn) |inside| scene.hull(inside, shown) else shown;
            }
            closeCut(segment, run);
        }
    } else drawn = try paintPart(target, gpa, system, frame, tape, segment, segments, n, alpha, null);
    if (columns.containerAt(n)) |m| if (try paintRules(target, gpa, tape, segment, &columns.all()[m], alpha)) |rect| {
        drawn = if (drawn) |inside| scene.hull(inside, rect) else rect;
    };
    return drawn;
}

/// Paints element `n`, or what of it stands in column `k` where that is not
/// null.
fn paintPart(
    target: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: u32,
    alpha: f32,
    k: ?u32,
) @TypeOf(system.*).Error!?Rect {
    const cut = &tape.columnScratch().?.cut;
    const fragments = cut.fragmentsOf(n);
    const first = segment.records.items.len;
    const shown = if (k) |column| fragments[@min(column -| cut.places.items[n].first, fragments.len)..@min(column -| cut.places.items[n].first + 1, fragments.len)] else fragments;
    const drawn = if (fragments.len != 0)
        try paintBroken(target, gpa, system, frame, tape, segment, segments, n, alpha, shown)
    else
        try scene.paintOwn(target, gpa, system, frame, tape, segment, segments, n, alpha);
    if (cut.pieces.items.len != 0) switch (scene.lineHolderOf(tape, n)) {
        .paragraph => |p| if (moveLines(tape, segment, p, first, target.scale, k)) |rect| return rect,
        .outside, .none => {},
    };
    return drawn;
}

/// The elements around `n` that cut it, from the nearest out: those around
/// its containing block where it is out of flow (css-overflow-3 §3).
const Clippers = struct {
    tape: *const Tape,
    at: u32,

    fn next(clippers: *Clippers) ?u32 {
        const tape = clippers.tape;
        const parents = tape.nodes.items(.parent);
        const positions = tape.positionScratch();
        while (clippers.at != 0) {
            const at = clippers.at;
            const declared = if (positions) |scratch| scratch.positionOf(at) else .static;
            clippers.at = if (declared.isOutOfFlow()) position.containerAround(positions.?, tape, at, declared) orelse return null else parents[at];
            if (tape.clipOf(clippers.at) != null) return clippers.at;
        }
        return null;
    }
};

/// Whether an element that is broken cuts element `n`, which then shows in
/// each column inside the fragment there alone (css-break-3 §5).
fn hasBrokenClip(tape: *const Tape, columns: *const css_columns.Scratch, n: u32) bool {
    if (tape.clips.items.len == 0 or columns.cut.broken.items.len == 0 or columns.cut.places.items[n].flow == css_columns.none) return false;
    var clippers: Clippers = .{ .tape = tape, .at = n };
    while (clippers.next()) |around| if (columns.cut.fragmentsOf(around).len != 0) return true;
    return false;
}

/// What the elements around `n` that are broken let it show in column `k`.
fn clipIn(tape: *const Tape, columns: *const css_columns.Scratch, n: u32, k: u32) Rect {
    const looks = tape.nodes.items(.paint);
    var band: Rect = .{ .x = -far, .y = -far, .w = 2 * far, .h = 2 * far };
    var flow = columns.cut.places.items[n].flow;
    var column = k;
    var clippers: Clippers = .{ .tape = tape, .at = n };
    while (clippers.next()) |around| {
        const fragments = columns.cut.fragmentsOf(around);
        if (fragments.len == 0) continue;
        while (flow != fragments[0].flow and flow != css_columns.none) {
            const container = &columns.all()[flow];
            column = container.rows.items[container.columns.items[column].row].outer;
            flow = columns.cut.places.items[container.node].flow;
        }
        if (flow == css_columns.none) return band;
        const widths = looks[around].border_widths;
        const is_clone = isCloned(tape, around);
        for (fragments) |fragment| {
            if (fragment.column != column) continue;
            const top = if (fragment.is_first or is_clone) widths.top else 0;
            const bottom = if (fragment.is_last or is_clone) widths.bottom else 0;
            const rect = fragment.rect;
            band = scene.intersect(band, .{ .x = rect.x + widths.left, .y = rect.y + top, .w = @max(rect.w - widths.left - widths.right, 0), .h = @max(rect.h - top - bottom, 0) });
            break;
        } else return .{};
    }
    return band;
}

/// Paints each of `fragments`, those of box `n`. A box that is cloned paints
/// each as a box of its own, and any other is painted whole and cut
/// (css-break-3 §5.4).
fn paintBroken(
    target: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: u32,
    alpha: f32,
    fragments: []const Fragment,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const rect = &nodes.items(.rect)[n];
    const whole = rect.*;
    defer rect.* = whole;
    const look = nodes.items(.paint)[n];
    const is_clone = isCloned(tape, n);
    const is_plain = tape.decorOf(n) == null;
    var drawn: ?Rect = null;
    for (fragments) |fragment| {
        if (is_clone) {
            rect.* = fragment.rect;
        } else if (is_plain and fitsRadii(look, fragment)) {
            if (try paintSlice(target, gpa, tape, segment, look, fragment)) |part| {
                if (alpha != 1) segment.records.items[segment.records.items.len - 1] = segment.records.items[segment.records.items.len - 1].faded(alpha);
                drawn = if (drawn) |inside| scene.hull(inside, part) else part;
            }
            continue;
        } else rect.* = .{ .x = fragment.rect.x, .y = fragment.rect.y - fragment.offset, .w = fragment.rect.w, .h = fragment.whole };
        const run = segment.clips.items.len;
        if (!is_clone) try openCut(gpa, tape, segment, bandOf(fragment));
        if (try scene.paintOwn(target, gpa, system, frame, tape, segment, segments, n, alpha)) |part| {
            const shown = if (is_clone) part else cutTo(part, bandOf(fragment));
            drawn = if (drawn) |inside| scene.hull(inside, shown) else shown;
        }
        if (!is_clone) closeCut(segment, run);
    }
    return drawn;
}

fn isCloned(tape: *const Tape, n: u32) bool {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return false;
    const lengths = tape.lengthsOf(&tape.rare_layouts.items[found]) orelse return false;
    return lengths.columns.box_decoration_break == .clone;
}

fn orderRareLayout(n: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(n, record.node);
}

/// Whether the round corners of a box lie inside `fragment` where it has
/// them, so that a quad of its own draws it.
fn fitsRadii(look: Tape.Paint, fragment: Fragment) bool {
    const radii = look.radius;
    const top = @max(radii.top_left, radii.top_right);
    const bottom = @max(radii.bottom_left, radii.bottom_right);
    if (top == 0 and bottom == 0) return true;
    const above = fragment.offset;
    const below = fragment.whole - fragment.offset - fragment.rect.h;
    return (above >= top or (fragment.is_first and fragment.rect.h >= top)) and (below >= bottom or (fragment.is_last and fragment.rect.h >= bottom)) and top + bottom <= fragment.whole;
}

/// Appends the quad of `fragment`, with the edges of the box where it has
/// them. Returns its rectangle, or null when it shows nothing.
fn paintSlice(target: *Scene, gpa: Allocator, tape: *const Tape, segment: *Segment, look: Tape.Paint, fragment: Fragment) Allocator.Error!?Rect {
    _ = target;
    if (look.background.a == 0 and (look.border_color.a == 0 or !scene.hasBorder(look.border_widths))) return null;
    var widths = look.border_widths;
    var radii = look.radius;
    if (!fragment.is_first) {
        widths.top = 0;
        radii.top_left = 0;
        radii.top_right = 0;
    }
    if (!fragment.is_last) {
        widths.bottom = 0;
        radii.bottom_left = 0;
        radii.bottom_right = 0;
    }
    try segment.records.ensureUnusedCapacity(gpa, 1 + tape.nodes.len + tape.decors.items.len);
    segment.records.appendAssumeCapacity(.quad(.{
        .rect = fragment.rect,
        .background = look.background,
        .border_color = look.border_color,
        .border_widths = widths,
        .corner_radii = radii,
    }));
    return fragment.rect;
}

/// What a fragment shows of its box: all beside it, and past an edge of the
/// box that it has.
fn bandOf(fragment: Fragment) Rect {
    const top = if (fragment.is_first) -far else fragment.rect.y;
    const bottom = if (fragment.is_last) far else fragment.rect.y + fragment.rect.h;
    return .{ .x = -far, .y = top, .w = 2 * far, .h = bottom - top };
}

const far = 1e6;

fn cutTo(rect: Rect, band: Rect) Rect {
    const top = @max(rect.y, band.y);
    const bottom = @min(rect.y + rect.h, band.y + band.h);
    return .{ .x = rect.x, .y = top, .w = rect.w, .h = @max(bottom - top, 0) };
}

/// Opens a run of `segment` that shows what it holds inside `band`.
fn openCut(gpa: Allocator, tape: *const Tape, segment: *Segment, band: Rect) Allocator.Error!void {
    // The walk opens the runs of the tape's clips in the room it made.
    try segment.clips.ensureUnusedCapacity(gpa, 1 + tape.clips.items.len);
    try segment.stacking.sources.ensureUnusedCapacity(gpa, 1 + tape.clips.items.len);
    scene.openRun(segment, .{}, band);
    segment.stacking.sources.appendAssumeCapacity(std.math.maxInt(u32));
}

fn closeCut(segment: *Segment, run: usize) void {
    const clip = &segment.clips.items[run];
    clip.end = @intCast(segment.records.items.len);
    clip.end_child = @intCast(segment.children.items.len);
    clip.end_clip = @intCast(segment.clips.items.len);
}

/// Draws the rules of `container` over its background: one in the middle of
/// each gap between two columns that hold content (css-multicol-1 §4.2).
fn paintRules(target: *Scene, gpa: Allocator, tape: *const Tape, segment: *Segment, container: *const css_columns.Container, alpha: f32) Allocator.Error!?Rect {
    const declared = &container.declared;
    const color = declared.column_rule_color orelse geometry.Color.rgb(0x000000);
    if (declared.column_rule_style.isNone() or declared.column_rule_width <= 0 or color.a == 0) return null;
    const scale = target.scale;
    const width = @max(@floor(declared.column_rule_width * scale), 1) / scale;
    try segment.records.ensureUnusedCapacity(gpa, container.columns.items.len + tape.nodes.len + tape.decors.items.len);
    const first = segment.records.items.len;
    var drawn: ?Rect = null;
    for (container.columns.items, 0..) |column, k| {
        const row = container.rows.items[column.row];
        if (k == row.first or row.shown <= 0 or column.is_hidden) continue;
        const x = @round((column.at.x - (container.gap + width) / 2) * scale) / scale;
        const rect: Rect = .{ .x = x, .y = column.at.y, .w = width, .h = row.shown };
        segment.records.appendAssumeCapacity(ruleOf(rect, color, declared.column_rule_style));
        drawn = if (drawn) |inside| scene.hull(inside, rect) else rect;
    }
    if (alpha != 1) for (segment.records.items[first..]) |*record| {
        record.* = record.faded(alpha);
    };
    return drawn;
}

/// The record of a rule at `rect`: a quad, or, of another style than
/// `solid`, the left side of a box as wide as that side.
fn ruleOf(rect: Rect, color: geometry.Color, drawn: style.BorderStyle) Record {
    if (drawn == .solid) return .quad(.{ .rect = rect, .background = color });
    var styles: style.BorderStyles = .all(.hidden);
    // The values mean what they do for the borders of a table that collapse
    // (css-multicol-1 §4.4).
    styles.left = switch (drawn) {
        .inset => .ridge,
        .outset => .groove,
        else => drawn,
    };
    // Wide enough that no pixel of the side is nearer to the right one.
    const box: Rect = .{ .x = rect.x, .y = rect.y, .w = 4 * rect.w, .h = rect.h };
    return .styledQuad(.{ .rect = box, .border_color = color, .border_widths = .{ .left = rect.w } }, styles);
}

/// Moves the records that run or inline box `n` of a paragraph drew, from
/// record `first` of `segment` on, into the columns that their lines stand
/// in, and returns the rectangle around them, or null for an element that
/// no column holds a part of. Empties those outside column `k` where that is
/// not null.
pub noinline fn moveLines(tape: *const Tape, segment: *Segment, p: u32, first: usize, scale: f32, k: ?u32) ?Rect {
    const columns = tape.columnScratch() orelse return null;
    const paragraphs = tape.paragraphScratch().?;
    const paragraph = paragraphs.declared.items[p].node;
    const pieces = columns.cut.piecesOf(paragraph);
    if (pieces.len == 0) return null;
    const nodes = tape.nodes.slice();
    const kept = &paragraphs.kept.items[p];
    const box = nodes.items(.rect)[paragraph];
    const padding = nodes.items(.layout)[paragraph].padding;
    const top = box.y + padding.top;
    const lines = kept.lines.lines.items;
    const corner = kept.corner.offset().y;
    var drawn: ?Rect = null;
    for (segment.records.items[first..]) |*record| {
        const middle = (record.rect.y + record.rect.h / 2 - top) * scale;
        const line = @min(std.sort.upperBound(inline_layout.Line, lines, middle, orderLine), lines.len - 1);
        const piece = pieceOf(pieces, @intCast(line));
        if (k) |column| if (piece.column != column) {
            record.rect = .{};
            continue;
        };
        // Each line goes on the device pixel nearest to its own place.
        const baseline = lines[line].top + lines[line].baseline + corner;
        record.rect.x += @round(piece.by.x * scale) / scale;
        record.rect.y += (@round(baseline + piece.by.y * scale) - @round(baseline)) / scale;
        drawn = if (drawn) |inside| scene.hull(inside, record.rect) else record.rect;
    }
    return drawn;
}

fn orderLine(y: f32, line: inline_layout.Line) std.math.Order {
    return std.math.order(y, line.top + line.height);
}

/// The piece that holds line `line`.
fn pieceOf(pieces: []const Piece, line: u32) *const Piece {
    for (pieces) |*piece| {
        if (line < piece.end) return piece;
    }
    return &pieces[pieces.len - 1];
}
