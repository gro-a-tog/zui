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
const space = @import("../space.zig");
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
    const columns = tape.columnScratch() orelse return scene.paintOwn(true, target, gpa, system, frame, tape, segment, segments, n, alpha);
    var drawn: ?Rect = null;
    if (hasBrokenClip(tape, columns, n)) {
        const place = columns.cut.places.items[n];
        for (place.first..place.last + 1) |k| {
            const run = segment.clips.items.len;
            const band = clipIn(tape, columns, n, @intCast(k));
            try openCut(gpa, tape, segment, band);
            if (try paintPart(true, target, gpa, system, frame, tape, segment, segments, n, alpha, @intCast(k))) |part| {
                const shown = scene.intersect(part, band);
                drawn = if (drawn) |inside| scene.hull(inside, shown) else shown;
            }
            closeCut(segment, run);
        }
    } else drawn = try paintPart(true, target, gpa, system, frame, tape, segment, segments, n, alpha, null);
    if (columns.containerAt(n)) |m| if (try paintRules(target, gpa, tape, segment, &columns.all()[m], alpha)) |rect| {
        drawn = if (drawn) |inside| scene.hull(inside, rect) else rect;
    };
    return drawn;
}

/// `paintOwn` for an element that plane `plane` of `spatial` holds, whose
/// segment takes no cut: a box that needs one, and one with a look of its
/// own, shows whole. So does what a plane does more than move, since each
/// fragment turns about an origin of its own (css-break-3 §5.4).
pub fn paintHeld(
    target: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    held: *Segment,
    spatial: *const scene.Spatial,
    plane: u32,
    segments: []const u32,
    n: u32,
    alpha: f32,
) @TypeOf(system.*).Error!void {
    const fragments = tape.columnScratch().?.cut.fragmentsOf(n);
    const has_look = if (tape.targetOf(n)) |found| tape.targets.items[found].flags.hasAny(.looks) else false;
    const look = tape.nodes.items(.paint)[n];
    const is_whole = has_look or !isMove(spatial, plane) or (!isCloned(tape, n) and for (fragments) |fragment| {
        if (tape.decorOf(n) != null or !fitsRadii(look, fragment)) break true;
    } else false);
    if (is_whole) {
        _ = try scene.paintOwn(false, target, gpa, system, frame, tape, held, segments, n, alpha);
        return;
    }
    _ = try paintPart(false, target, gpa, system, frame, tape, held, segments, n, alpha, null);
    // A look rewrites records of the view's segment.
    for (fragments) |*fragment| fragment.record = css_columns.none;
}

/// Whether `plane` and the planes around it move what they hold in the plane
/// of the view, and do no more.
fn isMove(spatial: *const scene.Spatial, plane: u32) bool {
    var at = plane;
    while (at != scene.Plane.none) : (at = spatial.planes.items[at].outer) {
        const transform = spatial.planes.items[at].transform;
        if (!std.meta.eql(transform, .translation(.{ .x = transform.r0.w, .y = transform.r1.w, .z = 0 }))) return false;
    }
    return true;
}

/// Paints element `n`, or what of it stands in column `k` where that is not
/// null. `has_runs` is as in `scene.paintOwn`.
fn paintPart(
    comptime has_runs: bool,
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
    // A row of a table paints under its cells, each where it is broken.
    const is_under_cells = scene.tablePieces(tape, n) != null;
    const drawn = if (fragments.len != 0 and !is_under_cells)
        try paintBroken(has_runs, target, gpa, system, frame, tape, segment, segments, n, alpha, shown)
    else
        try scene.paintOwn(has_runs, target, gpa, system, frame, tape, segment, segments, n, alpha);
    if (cut.pieces.items.len != 0) switch (scene.lineHolderOf(tape, n)) {
        .paragraph => |p| if (moveLines(tape, segment, p, n, first, target.scale, k)) |rect| return rect,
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
            clippers.at = if (declared.isOutOfFlow()) position.containerPastSpans(positions.?, tape, at, declared) orelse return null else parents[at];
            if (tape.clipOf(clippers.at) != null) return clippers.at;
        }
        return null;
    }
};

/// Whether columns break element `n` of `tape`, or an element that cuts it.
pub fn isBroken(tape: *const Tape, n: u32) bool {
    const columns = tape.columnScratch() orelse return false;
    return columns.cut.fragmentsOf(n).len != 0 or hasBrokenClip(tape, columns, n);
}

/// Whether an element that is broken cuts element `n`, or one that does so
/// at another edge than its padding edge. `n` then shows in each column
/// inside the fragment there alone (css-break-3 §5).
fn hasBrokenClip(tape: *const Tape, columns: *const css_columns.Scratch, n: u32) bool {
    if (tape.clips.items.len == 0 or columns.cut.places.items[n].flow == css_columns.none) return false;
    var clippers: Clippers = .{ .tape = tape, .at = n };
    while (clippers.next()) |around| {
        if (columns.cut.fragmentsOf(around).len != 0) return true;
        const clip = &tape.clips.items[tape.clipOf(around).?];
        if (clip.edge != Tape.Clip.Edge{} and columns.cut.places.items[around].flow != css_columns.none) return true;
    }
    return false;
}

/// What the elements around `n` that are broken let it show in column `k`.
fn clipIn(tape: *const Tape, columns: *const css_columns.Scratch, n: u32, k: u32) Rect {
    var band: Rect = .{ .x = -far, .y = -far, .w = 2 * far, .h = 2 * far };
    var flow = columns.cut.places.items[n].flow;
    var column = k;
    var clippers: Clippers = .{ .tape = tape, .at = n };
    while (clippers.next()) |around| {
        const clip = &tape.clips.items[tape.clipOf(around).?];
        const place = columns.cut.places.items[around];
        const rect = tape.nodes.items(.rect)[around];
        const whole: Fragment = .{ .node = around, .flow = place.flow, .column = place.first, .rect = rect, .offset = 0, .whole = rect.h, .is_first = true, .is_last = true };
        var fragments: []const Fragment = columns.cut.fragmentsOf(around);
        if (fragments.len == 0) {
            if (clip.edge == Tape.Clip.Edge{} or place.flow == css_columns.none) continue;
            fragments = (&whole)[0..1];
        }
        while (flow != fragments[0].flow and flow != css_columns.none) {
            const container = &columns.all()[flow];
            column = container.rows.items[container.columns.items[column].row].outer;
            flow = columns.cut.places.items[container.node].flow;
        }
        if (flow == css_columns.none) return band;
        const cut = cutOf(tape, clip, &columns.all()[flow], fragments, column) orelse return .{};
        band = scene.intersect(band, cut);
    }
    return band;
}

/// A rectangle around what `clip` lets show in each column where its element
/// is broken, or null where that is whole.
pub fn hullOfClip(tape: *const Tape, clip: *const Tape.Clip) ?Rect {
    const columns = tape.columnScratch() orelse return null;
    const fragments = columns.cut.fragmentsOf(clip.node);
    if (fragments.len == 0) return null;
    const container = &columns.all()[fragments[0].flow];
    // What an edge that is open lets out goes on in the columns after it.
    const last: usize = if (clip.edge.is_open_down) container.columns.items.len - 1 else fragments[fragments.len - 1].column;
    var result: ?Rect = null;
    for (fragments[0].column..last + 1) |k| {
        const cut = cutOf(tape, clip, container, fragments, @intCast(k)) orelse continue;
        result = if (result) |found| scene.hull(found, cut) else cut;
    }
    return result orelse .{};
}

/// What `clip`, whose element has `fragments` in the columns of `container`,
/// lets show in column `k` of them, or null for nothing.
fn cutOf(tape: *const Tape, clip: *const Tape.Clip, container: *const css_columns.Container, fragments: []const Fragment, k: u32) ?Rect {
    if (clip.edge.kind == .nothing) return null;
    const box = tape.nodes.items(.rect)[clip.node];
    const shape: scene.ClipShape = .of(tape, clip);
    // How far inside its border edges it cuts.
    const left = shape.rect.x + shape.widths.left - box.x;
    const top = shape.rect.y + shape.widths.top - box.y;
    const right = box.x + box.w - (shape.rect.x + shape.rect.w - shape.widths.right);
    const bottom = box.y + box.h - (shape.rect.y + shape.rect.h - shape.widths.bottom);
    const is_clone = isCloned(tape, clip.node);
    var result: Rect = for (fragments) |fragment| {
        if (fragment.column != k) continue;
        const above = if (fragment.is_first or is_clone) top else 0;
        const below = if (fragment.is_last or is_clone) bottom else 0;
        const rect = fragment.rect;
        break .{ .x = rect.x + left, .y = rect.y + above, .w = @max(rect.w - left - right, 0), .h = @max(rect.h - above - below, 0) };
    } else past: {
        // What stands above the box or under it in another column.
        if (!clip.edge.is_open_down) return null;
        const nearest = if (k < fragments[0].column) fragments[0] else fragments[fragments.len - 1];
        const across = container.columns.items[k].by.x - container.columns.items[nearest.column].by.x;
        break :past .{ .x = nearest.rect.x + across + left, .y = 0, .w = @max(nearest.rect.w - left - right, 0), .h = 0 };
    };
    if (clip.edge.is_open_across) {
        result.x = -far;
        result.w = 2 * far;
    }
    if (clip.edge.is_open_down) {
        result.y = -far;
        result.h = 2 * far;
    }
    return result;
}

/// Paints each of `fragments`, those of box `n`. A box that is cloned paints
/// each as a box of its own, and any other is painted whole and cut
/// (css-break-3 §5.4).
fn paintBroken(
    comptime has_runs: bool,
    target: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    segment: *Segment,
    segments: []const u32,
    n: u32,
    alpha: f32,
    fragments: []Fragment,
) @TypeOf(system.*).Error!?Rect {
    const nodes = tape.nodes.slice();
    const rect = &nodes.items(.rect)[n];
    const whole = rect.*;
    defer rect.* = whole;
    const look = nodes.items(.paint)[n];
    const is_clone = isCloned(tape, n);
    const is_plain = tape.decorOf(n) == null;
    const pointed: ?*Tape.Target = if (tape.targetOf(n)) |found| &tape.targets.items[found] else null;
    const has_look = if (pointed) |found| found.flags.hasAny(.looks) else false;
    var drawn: ?Rect = null;
    for (fragments) |*fragment| {
        fragment.record = css_columns.none;
        fragment.is_slice = !is_clone and is_plain and fitsRadii(look, fragment.*);
        if (fragment.is_slice) {
            const record: u32 = @intCast(segment.records.items.len);
            if (try paintSlice(gpa, tape, segment, look, fragment.*, has_look)) |part| {
                segment.records.items[record] = segment.records.items[record].faded(alpha);
                fragment.record = record;
                if (has_look) {
                    pointed.?.record = record;
                    pointed.?.alpha = alpha;
                }
                drawn = if (drawn) |inside| scene.hull(inside, part) else part;
            }
            continue;
        }
        rect.* = paintedRect(fragment.*, is_clone);
        const run = segment.clips.items.len;
        if (!is_clone) try openCut(gpa, tape, segment, bandOf(fragment.*));
        if (try scene.paintOwn(has_runs, target, gpa, system, frame, tape, segment, segments, n, alpha)) |part| {
            const shown = if (is_clone) part else cutTo(part, bandOf(fragment.*));
            drawn = if (drawn) |inside| scene.hull(inside, shown) else shown;
        }
        if (has_look) fragment.record = pointed.?.record;
        if (!is_clone) closeCut(segment, run);
    }
    return drawn;
}

/// The box that paint draws for `fragment`: itself where the box is cloned,
/// and the whole box, of which the fragment shows its part, where not.
fn paintedRect(fragment: Fragment, is_clone: bool) Rect {
    if (is_clone) return fragment.rect;
    return .{ .x = fragment.rect.x, .y = fragment.rect.y - fragment.offset, .w = fragment.rect.w, .h = fragment.whole };
}

/// `scene.repaint` for element `n` of `tape`, an element with a look that
/// columns break: gives the records of each of its fragments what it paints
/// now, and returns whether one changed. Null for any other element.
pub noinline fn repaint(
    tape: *const Tape,
    segment: *Segment,
    n: u32,
    look: Tape.Paint,
    shadow: ?style.Shadow,
    gradient: ?style.Gradient,
    alpha: f32,
) ?bool {
    const columns = tape.columnScratch() orelse return null;
    const fragments = columns.cut.fragmentsOf(n);
    if (fragments.len == 0 or scene.tablePieces(tape, n) != null) return null;
    const is_clone = isCloned(tape, n);
    var is_changed = false;
    for (fragments) |fragment| {
        if (fragment.record >= segment.records.items.len) continue;
        if (!fragment.is_slice) {
            is_changed = scene.repaint(segment, fragment.record, paintedRect(fragment, is_clone), look, shadow, gradient, alpha) or is_changed;
            continue;
        }
        const record = &segment.records.items[fragment.record];
        var painted = record.*;
        painted.color = look.background;
        painted.border_color = look.border_color;
        painted = painted.faded(alpha);
        if (std.meta.eql(record.*, painted)) continue;
        record.* = painted;
        segment.generation +%= 1;
        is_changed = true;
    }
    return is_changed;
}

/// Whether each fragment of element `n` has the edges of a box of its own
/// (css-break-3 §5.4).
pub fn isCloned(tape: *const Tape, n: u32) bool {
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
/// them. Returns its rectangle, or null when it shows nothing and has no
/// look that may.
fn paintSlice(gpa: Allocator, tape: *const Tape, segment: *Segment, look: Tape.Paint, fragment: Fragment, has_look: bool) Allocator.Error!?Rect {
    if (!has_look and look.background.a == 0 and (look.border_color.a == 0 or !scene.hasBorder(look.border_widths))) return null;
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
    // Not `ensureUnusedCapacity`, as in `scene.paintInlineText`.
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1 + tape.nodes.len + tape.decors.items.len);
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
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + container.columns.items.len + tape.nodes.len + tape.decors.items.len);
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
pub noinline fn moveLines(tape: *const Tape, segment: *Segment, p: u32, n: u32, first: usize, scale: f32, k: ?u32) ?Rect {
    const columns = tape.columnScratch() orelse return null;
    const paragraphs = tape.paragraphScratch().?;
    const paragraph = paragraphs.declared.items[p].node;
    const pieces = columns.cut.piecesOf(paragraph);
    if (pieces.len == 0) return null;
    const nodes = tape.nodes.slice();
    const kept = &paragraphs.kept.items[p];
    const box = nodes.items(.rect)[paragraph];
    // A `relative` inline box moves what is in it once its lines are cut.
    const top = box.y + kept.inset.y + position.shiftAround(tape, paragraph, n).y;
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

const testing = std.testing;
const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");

/// A box 100 tall that turns under the pointer, in two columns 90 wide and
/// 60 tall with a rule in the gap of 20 between them.
const Broken = struct {
    pub const Props = struct { gradient: ?style.Gradient = null };

    const lengths: style.Lengths = .{ .columns = .{
        .column_count = 2,
        .column_fill = .auto,
        .gap = .{ .px = 20 },
        .column_rule_width = 2,
        .column_rule_style = .solid,
        .column_rule_color = black,
    } };

    pub fn render(_: *Broken, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &lengths });
        defer ui.close(page);
        ui.close(ui.open(.{
            .display = .block,
            .height = .{ .fixed = 100 },
            .border = .{ .color = black, .widths = .all(4) },
            .background = at_rest,
            .gradient = props.gradient,
            .hover = .{ .background = pointed_at, .border_color = pointed_at },
        }));
    }
};

const black: geometry.Color = .rgb(0x000000);
const at_rest: geometry.Color = .rgb(0xff0000);
const pointed_at: geometry.Color = .rgb(0x0000ff);

fn edgesOf(record: Record) [4]f32 {
    return .{ Record.lengthOf(record.b[0]), Record.lengthOf(record.b[1]), Record.lengthOf(record.b[2]), Record.lengthOf(record.b[3]) };
}

test "a broken box draws each fragment with the edges it has there, and a rule stands between the columns (css-break-3 §5.4)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Broken, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const records = try driver.window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(3, records.len);
    try testing.expectEqual(Rect{ .x = 99, .y = 0, .w = 2, .h = 60 }, records[0].rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 90, .h = 60 }, records[1].rect);
    try testing.expectEqual([4]f32{ 4, 4, 0, 4 }, edgesOf(records[1]));
    try testing.expectEqual(Rect{ .x = 110, .y = 0, .w = 90, .h = 40 }, records[2].rect);
    try testing.expectEqual([4]f32{ 0, 4, 4, 4 }, edgesOf(records[2]));
}

test "the hover look of a broken box shows on every fragment, and runs no body" {
    inline for (.{ null, style.Gradient{ .from = at_rest, .to = at_rest } }) |gradient| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Broken, .{ .gradient = gradient }, .{ .size = .{ .w = 300, .h = 200 } });
        try driver.act(&.{.{ .pointer_move = .{ .x = 150, .y = 20 } }});
        const records = try driver.window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var shown: usize = 0;
        for (records) |record| {
            if (std.meta.eql(record.border_color, pointed_at)) shown += 1;
        }
        try testing.expectEqual(2, shown);
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    }
}

/// A box of the class `cut` in two columns 100 wide and 60 high, with two
/// boxes in it.
const Overflowing = struct {
    pub const Props = struct { height: f32 };

    pub fn render(_: *Overflowing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{ .column_count = 2, .column_fill = .auto } } });
        defer ui.close(page);
        const cut = ui.open(.{ .classes = comptime &.{.fromName("cut")}, .display = .block, .height = .{ .fixed = props.height }, .padding = .all(10) });
        defer ui.close(cut);
        for (0..2) |_| ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 50 } }));
    }
};

test "a clip shows in each column what stands in the part of its box there, and what goes past an edge that it leaves open, css-break-3 §5 and css-overflow-3 §3.1" {
    const wide = 2 * far;
    const Case = struct { sheet: []const u8, height: f32 = 110, shown: [2]Rect };
    for ([_]Case{
        .{ .sheet = ".cut { overflow: clip }", .shown = .{ .{ .w = 100, .h = 60 }, .{ .x = 100, .w = 100, .h = 50 } } },
        .{ .sheet = ".cut { overflow: clip; overflow-clip-margin: content-box }", .shown = .{ .{ .x = 10, .y = 10, .w = 80, .h = 50 }, .{ .x = 110, .w = 80, .h = 40 } } },
        .{ .sheet = ".cut { overflow-y: clip }", .shown = .{ .{ .x = -far, .w = wide, .h = 60 }, .{ .x = -far, .w = wide, .h = 50 } } },
        .{ .sheet = ".cut { overflow-x: clip }", .shown = .{ .{ .y = -far, .w = 100, .h = wide }, .{ .x = 100, .y = -far, .w = 100, .h = wide } } },
        // The box ends in the first column, and what it holds goes on.
        .{ .sheet = ".cut { overflow-y: clip }", .height = 50, .shown = .{ .{ .x = -far, .w = wide, .h = 50 }, .{} } },
        .{ .sheet = ".cut { overflow-x: clip }", .height = 50, .shown = .{ .{ .y = -far, .w = 100, .h = wide }, .{ .x = 100, .y = -far, .w = 100, .h = wide } } },
    }) |case| {
        errdefer std.debug.print("{s}, {d} high\n", .{ case.sheet, case.height });
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Overflowing, .{ .height = case.height }, .{ .size = .{ .w = 300, .h = 200 }, .sheet = case.sheet });
        const tape = &driver.window.core.views.items(.tape)[0];
        const columns = tape.columnScratch().?;
        const last = @as(u32, @intCast(tape.nodes.len)) - 1;
        try testing.expect(hasBrokenClip(tape, columns, last));
        for (case.shown, 0..) |shown, k| try testing.expectEqual(shown, clipIn(tape, columns, last, @intCast(k)));
    }
}

/// Four lines of four glyphs in an inline box that is moved down and to the
/// right, two in each of two columns 100 wide.
const MovedLines = struct {
    pub const Props = struct {};

    pub fn render(_: *MovedLines, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 40 }, .lengths = &.{ .columns = .{ .column_count = 2, .column_fill = .auto } } });
        defer ui.close(page);
        const paragraph = ui.openParagraph(.{ .display = .block, .width = .{ .fixed = 40 } }, .{});
        defer ui.closeParagraph(paragraph);
        const moved = ui.open(.{ .position = .relative, .inset = &.{ .left = .{ .fixed = 5 }, .top = .{ .fixed = 100 } }, .clickable = true, .background = at_rest });
        defer ui.close(moved);
        ui.write("aaaa aaaa aaaa aaaa", .{ .size = 16, .line_height = 20 });
    }
};

test "a relative inline box moves each of its lines from the column that the line stands in, CSS 2.2 §9.4.3" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(MovedLines, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const records = try driver.window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    const lines = [_]Rect{
        .{ .x = 5, .y = 100, .w = 32, .h = 20 },
        .{ .x = 5, .y = 120, .w = 32, .h = 20 },
        .{ .x = 105, .y = 100, .w = 32, .h = 20 },
        .{ .x = 105, .y = 120, .w = 32, .h = 20 },
    };
    var counts: [lines.len]usize = @splat(0);
    for (records) |record| {
        for (lines, &counts) |line, *count| {
            if (std.meta.eql(scene.intersect(record.rect, line), record.rect)) count.* += 1;
        }
    }
    // Four glyphs and the background behind them.
    try testing.expectEqual(@as([lines.len]usize, @splat(5)), counts);
    const tape = &driver.window.core.views.items(.tape)[0];
    const moved = tape.targets.items[0].node;
    for (lines) |line| try testing.expect(css_fragments.isOn(tape, moved, .{ .x = line.x + 16, .y = line.y + 10 }, 1));
    try testing.expect(!css_fragments.isOn(tape, moved, .{ .x = 50, .y = 110 }, 1));
}

/// A box of a plane that holds a box broken over two columns 100 wide.
const BrokenInPlane = struct {
    pub const Props = struct { transform: space.Mat4, position: style.Position = .static };

    pub fn render(_: *BrokenInPlane, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{ .column_count = 2, .column_fill = .auto } } });
        defer ui.close(page);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 40 } }));
        const plane = ui.open(.{ .display = .block, .position = props.position, .transform = props.transform });
        defer ui.close(plane);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 30 }, .background = at_rest }));
    }
};

test "a box broken inside a box that a transform moves draws its fragments, css-break-3 §5.4" {
    for ([_]style.Position{ .static, .relative }) |positioned| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(BrokenInPlane, .{ .transform = .translation(.{ .x = 5, .y = 0, .z = 0 }), .position = positioned }, .{ .size = .{ .w = 300, .h = 200 } });
        var shown: [2]Rect = @splat(.{});
        var count: usize = 0;
        for (driver.window.core.scene.segments.items) |segment| {
            for (segment.records.items) |record| {
                if (!std.meta.eql(record.color, at_rest)) continue;
                if (count < shown.len) shown[count] = record.rect;
                count += 1;
            }
        }
        try testing.expectEqual(2, count);
        try testing.expectEqual([2]Rect{ .{ .y = 40, .w = 100, .h = 20 }, .{ .x = 100, .w = 100, .h = 10 } }, shown);
    }
}
