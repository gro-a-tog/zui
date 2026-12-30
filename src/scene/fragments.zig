//! Paints the elements of a tape with columns, once `layout/fragments.zig`
//! cut them: a box that is broken as its fragments, the lines of a paragraph
//! in the columns they stand in, and the rules between columns.

const std = @import("std");
const Allocator = std.mem.Allocator;
const css_columns = @import("../layout/columns.zig");
const animation = @import("../animation.zig");
const css_fragments = @import("../layout/fragments.zig");
const geometry = @import("../geometry.zig");
const css_table = @import("../layout/table.zig");
const inline_layout = @import("../layout/inline.zig");
const layout = @import("../layout.zig");
const looks = @import("../looks.zig");
const logical = @import("../css/logical.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const text_shadow = @import("text_shadow.zig");
const Rect = geometry.Rect;
const Fragment = css_fragments.Fragment;
const Piece = css_fragments.Piece;
const Record = scene.Record;
const Scene = scene.Scene;
const Segment = scene.Segment;

/// Where paint writes an element: a segment, and for the plane segment of a
/// view, the view's own and what it holds of its planes, which keeps the runs
/// that a cut opens.
pub const Target = struct {
    segment: *Segment,
    view: ?*Segment = null,
    spatial: ?*scene.Spatial = null,

    /// Opens a run that shows what it holds inside `band`, and returns it.
    fn openCut(into: Target, gpa: Allocator, tape: *const Tape, band: Rect) Allocator.Error!u32 {
        const spatial = into.spatial orelse {
            const run: u32 = @intCast(into.segment.clips.items.len);
            try makeRoom(gpa, tape, into.segment);
            scene.openRun(into.segment, .{}, band);
            into.segment.stacking.sources.appendAssumeCapacity(position.none);
            return run;
        };
        const view = into.view.?;
        const run: u32 = @intCast(view.clips.items.len);
        try makeRoom(gpa, tape, view);
        scene.openRun(view, .{}, band);
        view.stacking.sources.appendAssumeCapacity(position.none);
        view.clips.items[run].end = view.clips.items[run].first;
        view.clips.items[run].end_child = view.clips.items[run].first_child;
        view.clips.items[run].end_clip = run + 1;
        try spatial.runs.append(gpa, .{
            .first = @intCast(into.segment.records.items.len),
            .end = 0,
            .first_child = @intCast(into.segment.children.items.len),
            .end_child = 0,
            .end_run = 0,
            .kind = .clip,
            .index = run,
            .rect = band,
        });
        return @intCast(spatial.runs.items.len - 1);
    }

    /// The walk opens the runs of the tape's clips in the room it made.
    fn makeRoom(gpa: Allocator, tape: *const Tape, segment: *Segment) Allocator.Error!void {
        try segment.clips.ensureUnusedCapacity(gpa, 1 + tape.clips.items.len);
        try segment.stacking.sources.ensureUnusedCapacity(gpa, 1 + tape.clips.items.len);
    }

    fn closeCut(into: Target, run: u32) void {
        if (into.spatial) |spatial| {
            const held = &spatial.runs.items[run];
            held.end = @intCast(into.segment.records.items.len);
            held.end_child = @intCast(into.segment.children.items.len);
            held.end_run = @intCast(spatial.runs.items.len);
            return;
        }
        const clip = &into.segment.clips.items[run];
        clip.end = @intCast(into.segment.records.items.len);
        clip.end_child = @intCast(into.segment.children.items.len);
        clip.end_clip = @intCast(into.segment.clips.items.len);
    }
};

/// `scene.paintOwn` for a tape with columns.
pub fn paintOwn(
    comptime has_runs: bool,
    target: *Scene,
    gpa: Allocator,
    system: anytype,
    frame: u32,
    tape: *Tape,
    into: Target,
    segments: []const u32,
    n: u32,
    alpha: f32,
) @TypeOf(system.*).Error!?Rect {
    const columns = tape.columnScratch() orelse return scene.paintOwn(has_runs, target, gpa, system, frame, tape, into.segment, segments, n, alpha);
    const shown = columns.cut.shown;
    var drawn: ?Rect = null;
    const first = into.segment.records.items.len;
    const is_cut = hasBrokenClip(tape, columns, n);
    if (is_cut or shown != null) {
        const place = css_fragments.placeOf(tape, n);
        for (place.first..place.last + 1) |k| {
            if (shown) |spot| if (place.flow != css_columns.none and !spot.holds(columns, place.flow, @intCast(k))) continue;
            const cut: Shown = if (is_cut) clipIn(tape, columns, n, @intCast(k)) else undefined;
            const band = cut.band;
            const run = if (is_cut) try into.openCut(gpa, tape, band) else undefined;
            if (is_cut) if (cut.curve) |shape| if (into.spatial == null) try appendCurve(target, gpa, tape, into.segment, shape);
            if (try paintPart(has_runs, target, gpa, system, frame, tape, into, segments, n, alpha, @intCast(k))) |part| {
                const seen = if (is_cut) scene.intersect(part, band) else part;
                drawn = if (drawn) |inside| scene.hull(inside, seen) else seen;
            }
            if (is_cut) into.closeCut(run);
        }
    } else drawn = try paintPart(has_runs, target, gpa, system, frame, tape, into, segments, n, alpha, null);
    if (columns.cut.repeats.items.len == 0 or shown != null) return drawn;
    return if (drawn) |rect| try drawAgain(gpa, tape, into.segment, n, first, rect) else null;
}

/// Draws the records from `first` on, which element `n` drew inside `drawn`,
/// once more in each column where the header or the footer of a table around
/// `n` stands again. Returns a rectangle around all of them.
pub fn drawAgain(gpa: Allocator, tape: *const Tape, segment: *Segment, n: u32, first: usize, drawn: Rect) Allocator.Error!Rect {
    const cut = &tape.columnScratch().?.cut;
    const count = segment.records.items.len - first;
    var all = drawn;
    for (cut.repeats.items) |repeat| {
        if (!css_fragments.isRepeatedWith(tape, n, repeat.node)) continue;
        const to = segment.records.items.len;
        try segment.records.ensureUnusedCapacity(gpa, count + tape.nodes.len + tape.decors.items.len);
        for (0..count) |i| segment.records.appendAssumeCapacity(movedBy(segment.records.items[first + i], repeat.by));
        try cut.copies.append(gpa, .{ .node = n, .from = @intCast(first), .to = @intCast(to), .count = @intCast(count), .by = repeat.by });
        all = scene.hull(all, .{ .x = drawn.x + repeat.by.x, .y = drawn.y + repeat.by.y, .w = drawn.w, .h = drawn.h });
    }
    return all;
}

fn movedBy(record: scene.Record, by: geometry.Point) scene.Record {
    var moved = record;
    moved.rect.x += by.x;
    moved.rect.y += by.y;
    return moved;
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
    into: Target,
    segments: []const u32,
    n: u32,
    alpha: f32,
    k: ?u32,
) @TypeOf(system.*).Error!?Rect {
    const cut = &tape.columnScratch().?.cut;
    const fragments = cut.fragmentsOf(n);
    const segment = into.segment;
    const mark = segment.records.items.len;
    const shown = if (k) |column| fragments[@min(column -| cut.places.items[n].first, fragments.len)..@min(column -| cut.places.items[n].first + 1, fragments.len)] else fragments;
    // A row of a table paints under its cells, each where it is broken.
    const is_under_cells = scene.tablePieces(tape, n) != null;
    cut.column = k;
    defer cut.column = null;
    const drawn = if (fragments.len != 0 and !is_under_cells)
        try paintBroken(has_runs, target, gpa, system, frame, tape, into, segments, n, alpha, shown)
    else
        try scene.paintOwn(has_runs, target, gpa, system, frame, tape, segment, segments, n, alpha);
    if (cut.pieces.items.len != 0) switch (scene.lineHolderOf(tape, n)) {
        .paragraph => |p| {
            const lines = LineMover.of(tape, p, target.scale) orelse return drawn;
            const box = tape.paragraphScratch().?.fragmentsOf(tape, n) orelse return moveLines(tape, segment, lines, n, mark, k);
            // The decor of an inline box is drawn in the columns of its lines.
            return if (tape.decorOf(n) == null) moveQuads(tape, segment, lines, box, n, mark) else drawn;
        },
        .outside, .none => {},
    };
    return drawn;
}

/// Moves the quads that paint appended to `segment` past `mark` for the
/// fragments of inline box `n` to where these stand, and returns the rectangle
/// around them, or null for none.
fn moveQuads(tape: *const Tape, segment: *Segment, lines: LineMover, box: inline_layout.Fragments, n: u32, mark: usize) ?Rect {
    var quads = segment.records.items[mark..];
    var drawn: ?Rect = null;
    for (box.all) |fragment| {
        if (fragment.box != box.box or quads.len == 0) continue;
        const quad = &quads[0];
        quads = quads[1..];
        quad.rect = lines.rectOf(tape, n, fragment) orelse {
            quad.rect = .{};
            continue;
        };
        drawn = if (drawn) |inside| scene.hull(inside, quad.rect) else quad.rect;
    }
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
        if (!clip.edge.isPlain() and columns.cut.places.items[around].flow != css_columns.none) return true;
    }
    return false;
}

/// What the elements around an element let it show in one column: what lies in
/// `band` and inside the padding edge of `curve`, the nearest that is broken and
/// has round corners.
const Shown = struct {
    band: Rect,
    curve: ?scene.ClipShape = null,
};

/// What the elements around `n` that are broken let it show in column `k`.
fn clipIn(tape: *const Tape, columns: *const css_columns.Scratch, n: u32, k: u32) Shown {
    var shown: Shown = .{ .band = .{ .x = -far, .y = -far, .w = 2 * far, .h = 2 * far } };
    var flow = columns.cut.places.items[n].flow;
    var column = k;
    var clippers: Clippers = .{ .tape = tape, .at = n };
    while (clippers.next()) |around| {
        const clip = &tape.clips.items[tape.clipOf(around).?];
        const whole = wholeOf(tape, columns, around);
        var fragments: []const Fragment = columns.cut.fragmentsOf(around);
        const is_broken = fragments.len != 0;
        if (!is_broken) {
            if (clip.edge.isPlain() or whole.flow == css_columns.none) continue;
            fragments = (&whole)[0..1];
        }
        while (flow != fragments[0].flow and flow != css_columns.none) {
            const container = &columns.all()[flow];
            column = container.rows.items[container.columns.items[column].row].outer;
            flow = columns.cut.places.items[container.node].flow;
        }
        if (flow == css_columns.none) return shown;
        const container = &columns.all()[flow];
        const cut = cutOf(tape, clip, container, fragments, column) orelse return .{ .band = .{} };
        shown.band = scene.intersect(shown.band, cut);
        if (!is_broken or shown.curve != null) continue;
        for (fragments) |fragment| {
            if (fragment.column == column) shown.curve = curveOf(tape, clip, container.mode, fragment);
        }
    }
    return shown;
}

/// The box along whose padding edge `clip` cuts what stands in `fragment` of its
/// element, or null where no corner of it is round: the whole box, of which the
/// fragment shows a slice, or the fragment where the box is cloned
/// (css-break-3 §5.4).
fn curveOf(tape: *const Tape, clip: *const Tape.Clip, mode: style.WritingMode, fragment: Fragment) ?scene.ClipShape {
    var shape: scene.ClipShape = .of(tape, clip);
    if (shape.edge != null or !scene.hasPaddingCurve(shape.radii, shape.widths)) return null;
    const box = tape.nodes.items(.rect)[clip.node];
    var rect = mode.flowRect(fragment.rect, .{});
    if (!css_fragments.isCloned(tape, clip.node)) {
        rect.y -= fragment.offset;
        rect.h = fragment.whole;
    }
    const part = mode.rectOf(rect, .{});
    // A clip margin moves the edge out of the border box or into it.
    shape.rect = .{
        .x = part.x + shape.rect.x - box.x,
        .y = part.y + shape.rect.y - box.y,
        .w = part.w + shape.rect.w - box.w,
        .h = part.h + shape.rect.h - box.h,
    };
    return shape;
}

/// Whether `point` is inside the curve along which `clip` of `tape` cuts in the
/// column where it is, or null where the clip cuts along that of its whole box.
pub fn isInCurve(tape: *const Tape, clip: *const Tape.Clip, point: geometry.Point) ?bool {
    const columns = tape.columnScratch() orelse return null;
    for (columns.cut.fragmentsOf(clip.node)) |fragment| {
        const rect = fragment.rect;
        if (point.x < rect.x or point.y < rect.y or point.x >= rect.x + rect.w or point.y >= rect.y + rect.h) continue;
        const shape = curveOf(tape, clip, css_fragments.flowMode(columns, fragment.flow), fragment) orelse return null;
        return shape.holds(point);
    }
    return null;
}

/// Starts the run that a cut just opened in `segment` with the curve record of
/// `shape`, and makes room for the records of the elements after it.
fn appendCurve(target: *Scene, gpa: Allocator, tape: *const Tape, segment: *Segment, shape: scene.ClipShape) Allocator.Error!void {
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + 1 + tape.nodes.len + tape.decors.items.len);
    segment.records.appendAssumeCapacity(.curve(shape.rect, shape.radii, shape.widths));
    target.extras.curves = true;
}

/// Whether the elements that `clip` of `tape` cuts take its curve in each
/// column, from the cuts that `paintOwn` opens for them.
pub fn hasBrokenCurve(tape: *const Tape, clip: *const Tape.Clip) bool {
    const columns = tape.columnScratch() orelse return false;
    const fragments = columns.cut.fragmentsOf(clip.node);
    return fragments.len != 0 and curveOf(tape, clip, .horizontal_tb, fragments[0]) != null;
}

/// The one fragment of element `n`, which no column breaks.
fn wholeOf(tape: *const Tape, columns: *const css_columns.Scratch, n: u32) Fragment {
    const place = columns.cut.places.items[n];
    const rect = tape.nodes.items(.rect)[n];
    const whole = css_fragments.flowMode(columns, place.flow).flowRect(rect, .{}).h;
    return .{ .node = n, .flow = place.flow, .column = place.first, .rect = rect, .start = place.top, .offset = 0, .whole = whole, .is_first = true, .is_last = true };
}

/// A rectangle around what `clip` lets show in each column where its element
/// is broken or lets go what is past its bottom, or null where that is whole.
pub fn hullOfClip(tape: *const Tape, clip: *const Tape.Clip) ?Rect {
    const columns = tape.columnScratch() orelse return null;
    var fragments: []const Fragment = columns.cut.fragmentsOf(clip.node);
    const whole = wholeOf(tape, columns, clip.node);
    if (fragments.len == 0) {
        if (!clip.edge.is_open_down or whole.flow == css_columns.none) return null;
        fragments = (&whole)[0..1];
    }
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
    const mode = container.mode;
    const inner = mode.flowEdges(.{
        .top = shape.rect.y + shape.widths.top - box.y,
        .right = box.x + box.w - (shape.rect.x + shape.rect.w - shape.widths.right),
        .bottom = box.y + box.h - (shape.rect.y + shape.rect.h - shape.widths.bottom),
        .left = shape.rect.x + shape.widths.left - box.x,
    });
    const is_clone = css_fragments.isCloned(tape, clip.node);
    const result: Rect = for (fragments) |fragment| {
        if (fragment.column != k) continue;
        const above = if (fragment.is_first or is_clone) inner.top else 0;
        const below = if (fragment.is_last or is_clone) inner.bottom else 0;
        const rect = mode.flowRect(fragment.rect, .{});
        break .{ .x = rect.x + inner.left, .y = rect.y + above, .w = @max(rect.w - inner.left - inner.right, 0), .h = @max(rect.h - above - below, 0) };
    } else past: {
        // What stands above the box or under it in another column.
        if (!clip.edge.is_open_down) return null;
        const nearest = if (k < fragments[0].column) fragments[0] else fragments[fragments.len - 1];
        const across = container.columns.items[k].by.x - container.columns.items[nearest.column].by.x;
        const rect = mode.flowRect(nearest.rect, .{});
        break :past .{ .x = rect.x + across + inner.left, .y = 0, .w = @max(rect.w - inner.left - inner.right, 0), .h = 0 };
    };
    var shown = mode.rectOf(result, .{});
    if (clip.edge.is_open_across) {
        shown.x = -far;
        shown.w = 2 * far;
    }
    if (clip.edge.is_open_down) {
        shown.y = -far;
        shown.h = 2 * far;
    }
    return shown;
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
    into: Target,
    segments: []const u32,
    n: u32,
    alpha: f32,
    fragments: []Fragment,
) @TypeOf(system.*).Error!?Rect {
    const segment = into.segment;
    const nodes = tape.nodes.slice();
    const rect = &nodes.items(.rect)[n];
    const whole = rect.*;
    defer rect.* = whole;
    const substitute = substituteOf(tape, n);
    const background: Rect = if (substitute) |own| own.rect else whole;
    defer if (substitute) |own| {
        own.rect = background;
    };
    const look = nodes.items(.paint)[n];
    const is_clone = css_fragments.isCloned(tape, n);
    const mode = css_fragments.flowMode(tape.columnScratch().?, if (fragments.len == 0) css_columns.none else fragments[0].flow);
    const is_plain = tape.decorOf(n) == null and substitute == null;
    const pointed: ?*Tape.Target = if (tape.targetOf(n)) |found| &tape.targets.items[found] else null;
    const has_look = if (pointed) |found| found.flags.hasAny(.looks) else false;
    var drawn: ?Rect = null;
    for (fragments) |*fragment| {
        fragment.record = css_columns.none;
        fragment.is_slice = !is_clone and is_plain and fitsRadii(look, fragment.*, mode);
        if (fragment.is_slice) {
            const record: u32 = @intCast(segment.records.items.len);
            if (try paintSlice(gpa, tape, segment, look, fragment.*, mode, has_look)) |part| {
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
        rect.* = paintedRect(fragment.*, mode, is_clone);
        if (substitute) |own| own.rect = substitutedRect(background, whole, rect.*, mode);
        const run = if (is_clone) undefined else try into.openCut(gpa, tape, bandOf(fragment.*, mode));
        // Each fragment takes a record, and the walk made room for one.
        try scene.reserveAll(gpa, tape, segment);
        if (try scene.paintOwn(has_runs, target, gpa, system, frame, tape, segment, segments, n, alpha)) |part| {
            const shown = if (is_clone) part else cutTo(part, bandOf(fragment.*, mode));
            drawn = if (drawn) |inside| scene.hull(inside, shown) else shown;
        }
        if (has_look) fragment.record = pointed.?.record;
        if (!is_clone) into.closeCut(run);
    }
    return drawn;
}

/// Where the background `substitute` of an element, whose box is `whole`, goes in a
/// fragment that paints `rect`. `mode` is that of its columns.
fn substitutedRect(substitute: Rect, whole: Rect, rect: Rect, mode: style.WritingMode) Rect {
    const box = mode.flowRect(rect, .{});
    const natural = mode.flowRect(whole, .{});
    const shown = mode.flowRect(substitute, .{});
    return mode.rectOf(.{ .x = box.x + shown.x - natural.x, .y = box.y, .w = box.w + shown.w - natural.w, .h = box.h }, .{});
}

/// The background that a table or a cell whose borders collapse paints in
/// place of its own box, or null for any other element.
pub fn substituteOf(tape: *const Tape, n: u32) ?*css_table.Substitute {
    const tables = tape.layout_scratch.?.tables orelse return null;
    const own = tables.substituteOf(n) orelse return null;
    return if (own.kind == .background) own else null;
}

/// The area that a part of a table with `substitute` places its images in
/// under the cell of `piece`, as if no column broke it (css-break-3 §5.4).
pub fn areaAround(tape: *const Tape, substitute: *const css_table.Substitute, piece: Rect, scale: f32) Rect {
    const columns = tape.columnScratch() orelse return substitute.rect;
    const n = substitute.node;
    for (columns.cut.fragmentsOf(n)) |fragment| {
        const shown = scene.intersect(fragment.rect, piece);
        if (shown.w > 0 and shown.h > 0) return paintedRect(fragment, css_fragments.flowMode(columns, fragment.flow), css_fragments.isCloned(tape, n));
    }
    if (substitute.part != .column) return substitute.rect;
    const parents = tape.nodes.items(.parent);
    var table = parents[n];
    while (table != 0 and !position.rareLayoutOf(tape, table).display.isTable()) table = parents[table];
    const breaks = css_fragments.Breaks.of(tape, table, scale) orelse return substitute.rect;
    return breaks.mode.rectOf(breaks.around(breaks.mode.flowRect(substitute.rect, .{}), breaks.mode.flowRect(piece, .{})), .{});
}

/// The box that paint draws for `fragment`: itself where the box is cloned,
/// and the whole box, of which the fragment shows its part, where not.
/// `mode` is that of its columns.
fn paintedRect(fragment: Fragment, mode: style.WritingMode, is_clone: bool) Rect {
    if (is_clone) return fragment.rect;
    const rect = mode.flowRect(fragment.rect, .{});
    return mode.rectOf(.{ .x = rect.x, .y = rect.y - fragment.offset, .w = rect.w, .h = fragment.whole }, .{});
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
    if (columns.cut.repeats.items.len != 0) if (repaintCopies(tape, segment, n, look, shadow, gradient, alpha)) |is_changed| return is_changed;
    if (fragments.len == 0 or scene.tablePieces(tape, n) != null) return null;
    const is_clone = css_fragments.isCloned(tape, n);
    const substitute = substituteOf(tape, n);
    var is_changed = false;
    for (fragments) |fragment| {
        if (fragment.record >= segment.records.items.len) continue;
        if (!fragment.is_slice) {
            const mode = css_fragments.flowMode(columns, fragment.flow);
            const rect = paintedRect(fragment, mode, is_clone);
            is_changed = (if (substitute) |own|
                looks.repaintCollapsed(tape, segment, own, substitutedRect(own.rect, tape.nodes.items(.rect)[n], rect, mode), fragment.record, look, .{ .shadow = shadow, .gradient = gradient }, alpha)
            else
                scene.repaint(segment, fragment.record, rect, look, shadow, gradient, alpha)) or is_changed;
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

/// `repaint` for an element that stands again with the header or the footer
/// of a table, or null for any other.
fn repaintCopies(tape: *const Tape, segment: *Segment, n: u32, look: Tape.Paint, shadow: ?style.Shadow, gradient: ?style.Gradient, alpha: f32) ?bool {
    var is_changed: ?bool = null;
    for (tape.columnScratch().?.cut.copies.items) |copy| {
        if (copy.node != n or copy.to + copy.count > segment.records.items.len) continue;
        if (is_changed == null) {
            const first = copy.from + scene.laterShadows(segment.records.items[copy.from..][0..copy.count]);
            is_changed = scene.repaint(segment, @intCast(first), tape.nodes.items(.rect)[n], look, shadow, gradient, alpha);
        }
        for (0..copy.count) |i| segment.records.items[copy.to + i] = movedBy(segment.records.items[copy.from + i], copy.by);
    }
    // The generation moves on once more, which has `Window.damageLooks` damage
    // the segment whole.
    if (is_changed orelse false) segment.generation +%= 1;
    return is_changed;
}

/// Has the steps of paint open a plane for each column that a transformed box,
/// or something in it, stands in, and take what is inside it again for each:
/// a transform applies to each fragment, about its own origin (css-break-3
/// §5.4). Makes room in `spatial` for the planes.
pub noinline fn repeatPlanes(gpa: Allocator, tape: *const Tape, scratch: *position.Scratch, spatial: *scene.Spatial) Allocator.Error!void {
    const columns = tape.columnScratch().?;
    const cut = &columns.cut;
    cut.shown = null;
    cut.turned = 0;
    cut.turns.clearRetainingCapacity();
    const steps = try gpa.dupe(position.Step, scratch.steps.items);
    defer gpa.free(steps);
    scratch.steps.clearRetainingCapacity();
    const repeater: Repeater = .{ .gpa = gpa, .tape = tape, .columns = columns, .steps = steps, .made = &scratch.steps };
    try repeater.walk(0, steps.len, null);
    // Each plane has two turns.
    const count = cut.turns.items.len / 2;
    try spatial.planes.ensureTotalCapacity(gpa, count);
    try spatial.contexts.ensureTotalCapacity(gpa, count);
    try spatial.fragments.ensureTotalCapacity(gpa, count);
}

const Repeater = struct {
    gpa: Allocator,
    tape: *const Tape,
    columns: *css_columns.Scratch,
    steps: []const position.Step,
    made: *std.ArrayList(position.Step),

    /// Adds the steps from `from` up to `to` that draw something in `shown`.
    fn walk(repeater: *const Repeater, from: usize, to: usize, shown: ?css_fragments.Spot) Allocator.Error!void {
        const steps = repeater.steps;
        const turns = &repeater.columns.cut.turns;
        var i = from;
        while (i < to) : (i += 1) {
            const step = steps[i];
            if (step.kind != .plane_open) {
                if (repeater.isIn(step, shown)) try repeater.made.append(repeater.gpa, step) else i = repeater.endOf(i);
                continue;
            }
            const end = repeater.endOf(i);
            const node = repeater.tape.declaredTransforms()[step.index].node;
            const flow, const first, const last = repeater.columnsOf(node, shown);
            const is_fragment = first != last or shown != null;
            for (first..last + 1) |k| {
                const spot: ?css_fragments.Spot = if (is_fragment) .{ .flow = flow, .column = @intCast(k) } else null;
                if (shown) |around| if (flow != css_columns.none and !around.holds(repeater.columns, flow, @intCast(k))) continue;
                try repeater.made.append(repeater.gpa, step);
                try turns.append(repeater.gpa, .{ .spot = spot, .is_fragment = is_fragment });
                try repeater.walk(i + 1, end, spot);
                try repeater.made.append(repeater.gpa, steps[end]);
                try turns.append(repeater.gpa, .{ .spot = shown });
            }
            i = end;
        }
    }

    /// The step that ends what step `i` opens, or `i` for one that opens
    /// nothing.
    fn endOf(repeater: *const Repeater, i: usize) usize {
        var depth: usize = 0;
        for (repeater.steps[i..], i..) |step, at| {
            switch (step.kind) {
                .open, .copy, .sticky, .floor, .cut, .cell, .top, .plane_open => depth += 1,
                .close, .plane_close => depth -= 1,
                else => {},
            }
            if (depth == 0) return at;
        }
        unreachable;
    }

    /// Whether what `step` draws or cuts has a part in `shown`.
    fn isIn(repeater: *const Repeater, step: position.Step, shown: ?css_fragments.Spot) bool {
        const spot = shown orelse return true;
        const node = switch (step.kind) {
            .own, .open, .rules => step.index,
            .copy => repeater.tape.clips.items[step.index].node,
            .lift => repeater.tape.positionScratch().?.proxies.items[step.index].node,
            else => return true,
        };
        return css_fragments.isIn(repeater.tape, node, spot);
    }

    /// The flow that element `node` is in, and the first and the last of its
    /// columns that the element or something inside it stands in.
    fn columnsOf(repeater: *const Repeater, node: u32, shown: ?css_fragments.Spot) struct { u32, u32, u32 } {
        const places = repeater.columns.cut.places.items;
        const own = css_fragments.placeOf(repeater.tape, node);
        if (own.flow == css_columns.none) return .{ own.flow, 0, 0 };
        if (shown) |spot| if (spot.flow == own.flow) return .{ own.flow, spot.column, spot.column };
        var first = own.first;
        var last = own.last;
        for (places[node..repeater.tape.nodes.items(.end)[node]]) |place| {
            if (place.flow == css_columns.none or !(place.isSet() or place.is_line)) continue;
            first = @min(first, css_fragments.columnIn(repeater.columns, place.flow, place.first, own.flow) orelse continue);
            last = @max(last, css_fragments.columnIn(repeater.columns, place.flow, place.last, own.flow) orelse continue);
        }
        return .{ own.flow, first, last };
    }
};

/// `scene.openPlane` for a tape that may have columns, where the plane may be
/// that of one fragment of the element.
pub fn openPlane(gpa: Allocator, tape: *Tape, view: *Segment, held: *Segment, spatial: *scene.Spatial, animations: *const animation.Table, index: u32) Allocator.Error!void {
    const columns = tape.columnScratch() orelse return scene.openPlane(gpa, tape, view, held, spatial, animations, index);
    const cut = &columns.cut;
    const turn = cut.turns.items[cut.turned];
    cut.turned += 1;
    cut.shown = turn.spot;
    const before = tape.declaredTransforms()[index].plane;
    spatial.fragments.appendAssumeCapacity(.{ .before = before, .spot = turn.spot });
    const rect = &tape.nodes.items(.rect)[tape.declaredTransforms()[index].node];
    const whole = rect.*;
    defer rect.* = whole;
    if (turn.is_fragment) if (turn.spot) |spot| {
        rect.* = rectIn(tape, tape.declaredTransforms()[index].node, spot);
    };
    return scene.openPlane(gpa, tape, view, held, spatial, animations, index);
}

/// `scene.closePlane` for a tape that may have columns.
pub fn closePlane(tape: *Tape, held: *const Segment, spatial: *scene.Spatial, index: u32) void {
    scene.closePlane(tape, held, spatial, index);
    const cut = if (tape.columnScratch()) |columns| &columns.cut else return;
    cut.shown = cut.turns.items[cut.turned].spot;
    cut.turned += 1;
}

/// Marks each element of `tape` that has a plane for each of its fragments,
/// once paint has numbered them.
pub fn endPlanes(tape: *Tape, spatial: *const scene.Spatial) void {
    for (tape.declaredTransforms()) |*declared| {
        if (declared.plane == scene.Plane.none or spatial.fragments.items[declared.plane].before == scene.Plane.none) continue;
        declared.plane |= scene.Plane.broken_mark;
    }
}

/// Where the fragment of box `n` in column `spot` stands. A box that has none
/// there is as if it had one with no height, at the top of the column once it
/// has ended and before it starts where the first of what it holds stands.
fn rectIn(tape: *const Tape, n: u32, spot: css_fragments.Spot) Rect {
    const scratch = tape.columnScratch().?;
    const place = css_fragments.placeOf(tape, n);
    const fragments = scratch.cut.fragmentsOf(n);
    for (fragments) |fragment| if (fragment.column == spot.column) return fragment.rect;
    const whole = tape.nodes.items(.rect)[n];
    if (place.flow != spot.flow or (fragments.len == 0 and place.first == spot.column)) return whole;
    const columns = scratch.all()[spot.flow].columns.items;
    const column = &columns[spot.column];
    var top = column.start;
    if (spot.column < place.first) {
        top += column.height;
        for (scratch.cut.places.items[n..tape.nodes.items(.end)[n]]) |inside| {
            if (!inside.isSet() or inside.flow != spot.flow or spot.column < inside.first or inside.last < spot.column) continue;
            top = @min(top, @max(inside.top, column.start));
        }
    }
    const mode = scratch.all()[spot.flow].mode;
    const first = mode.flowRect(if (fragments.len != 0) fragments[0].rect else whole, .{});
    const by = columns[place.first].by;
    return mode.rectOf(.{ .x = first.x + column.by.x - by.x, .y = first.y - place.top + top + column.by.y - by.y, .w = first.w, .h = 0 }, .{});
}

/// Whether the round corners of a box lie inside `fragment` where it has
/// them, so that a quad of its own draws it.
fn fitsRadii(look: Tape.Paint, fragment: Fragment, mode: style.WritingMode) bool {
    const radii = look.radius;
    if (std.meta.eql(radii, .{})) return true;
    const top = radiusAt(radii, sideOf(mode, .top));
    const bottom = radiusAt(radii, sideOf(mode, .bottom));
    if (top == 0 and bottom == 0) return true;
    const height = mode.flowRect(fragment.rect, .{}).h;
    const above = fragment.offset;
    const below = fragment.whole - fragment.offset - height;
    return (above >= top or (fragment.is_first and height >= top)) and (below >= bottom or (fragment.is_last and height >= bottom)) and top + bottom <= fragment.whole;
}

/// The side on screen of a box whose side in the flow of `mode` is `side`.
pub fn sideOf(mode: style.WritingMode, side: logical.Side) logical.Side {
    const flow: logical.Flow = .{ .mode = mode };
    return flow.sideOf(side);
}

/// The larger radius of the two corners at `side`.
pub fn radiusAt(radii: geometry.Corners, side: logical.Side) f32 {
    var largest: f32 = 0;
    for (css_fragments.cornersAt(side)) |corner| switch (corner) {
        inline else => |name| largest = @max(largest, @field(radii, @tagName(name))),
    };
    return largest;
}

/// Takes the border and the round corners at `side` from a slice of a box.
pub fn squareOff(widths: *geometry.Edges, radii: *geometry.Corners, side: logical.Side) void {
    switch (side) {
        inline else => |name| @field(widths, @tagName(name)) = 0,
    }
    css_fragments.squareOff(radii, side);
}

/// Appends the quad of `fragment`, with the edges of the box where it has
/// them. Returns its rectangle, or null when it shows nothing and has no
/// look that may.
fn paintSlice(gpa: Allocator, tape: *const Tape, segment: *Segment, look: Tape.Paint, fragment: Fragment, mode: style.WritingMode, has_look: bool) Allocator.Error!?Rect {
    if (!has_look and look.background.a == 0 and (look.border_color.a == 0 or !scene.hasBorder(look.border_widths))) return null;
    var widths = look.border_widths;
    var radii = look.radius;
    if (!fragment.is_first) squareOff(&widths, &radii, sideOf(mode, .top));
    if (!fragment.is_last) squareOff(&widths, &radii, sideOf(mode, .bottom));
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
fn bandOf(fragment: Fragment, mode: style.WritingMode) Rect {
    const rect = mode.flowRect(fragment.rect, .{});
    const top = if (fragment.is_first) -far else rect.y;
    const bottom = if (fragment.is_last) far else rect.y + rect.h;
    return mode.rectOf(.{ .x = -far, .y = top, .w = 2 * far, .h = bottom - top }, .{});
}

const far = 1e6;

fn cutTo(rect: Rect, band: Rect) Rect {
    const left = @max(rect.x, band.x);
    const top = @max(rect.y, band.y);
    const right = @min(rect.x + rect.w, band.x + band.w);
    const bottom = @min(rect.y + rect.h, band.y + band.h);
    return .{ .x = left, .y = top, .w = @max(right - left, 0), .h = @max(bottom - top, 0) };
}

/// Moves the records that run `n` of the paragraph of `lines` drew in
/// `segment` past `mark` into the columns that their lines stand in, and
/// returns the rectangle around them, or null for an element that no column
/// holds a part of. Empties those outside column `k` where that is not null.
pub noinline fn moveLines(tape: *const Tape, segment: *Segment, lines: LineMover, n: u32, mark: usize, k: ?u32) ?Rect {
    const mode = lines.mode;
    const box = mode.flowRect(tape.nodes.items(.rect)[lines.paragraph], .{});
    // A `relative` inline box moves what is in it once its lines are cut.
    const moved = position.shiftAround(tape, lines.paragraph, n);
    const top = box.y + lines.kept.inset.y + mode.flowRect(.{ .x = moved.x, .y = moved.y }, .{}).y;
    const cast = shadowsOf(tape, n, mark);
    var shadows = cast;
    var drawn: ?Rect = null;
    for (segment.records.items[mark..], mark..) |*record, i| {
        const rect = mode.flowRect(record.rect, .{});
        while (shadows.len != 0 and shadows[0].end <= i) shadows = shadows[1..];
        // A shadow goes with the line that casts it.
        const lift = if (shadows.len != 0 and shadows[0].first <= i) mode.flowRect(.{ .x = shadows[0].offset.x, .y = shadows[0].offset.y }, .{}).y else 0;
        const line = lines.lineAt((rect.y + rect.h / 2 - lift - top) * lines.scale);
        if (k) |column| if (lines.pieceOf(line).column != column) {
            record.rect = .{};
            continue;
        };
        const by = lines.stepOf(line);
        record.rect.x += by.x;
        record.rect.y += by.y;
        drawn = if (drawn) |inside| scene.hull(inside, record.rect) else record.rect;
    }
    for (cast) |*shadow| if (shadow.regroup(segment)) |shown| {
        drawn = scene.hull(drawn orelse continue, shown);
    };
    return drawn;
}

/// The shadows of text `n` that paint drew past record `mark`.
fn shadowsOf(tape: *const Tape, n: u32, mark: usize) []const text_shadow.Declared.Drawn {
    const declared = tape.text_shadows orelse return &.{};
    const all = declared.drawn.items;
    var first = all.len;
    while (first != 0 and all[first - 1].text == n and all[first - 1].first >= mark) first -= 1;
    return all[first..];
}

/// The columns that hold the lines of a paragraph.
pub const LineMover = struct {
    paragraph: u32,
    pieces: []const Piece,
    kept: *const inline_layout.Kept,
    /// The mode of the columns.
    mode: style.WritingMode,
    /// How far down the lines would start below the pixel that paint has them
    /// start on, in device pixels, if no column took them further.
    rest: f32,
    scale: f32,

    /// Those of paragraph `p` of the ones that `tape` declares, or null where
    /// its lines stand where its corner puts them.
    pub fn of(tape: *const Tape, p: u32, scale: f32) ?LineMover {
        const columns = tape.columnScratch() orelse return null;
        const paragraphs = tape.paragraphScratch().?;
        const paragraph = paragraphs.declared.items[p].node;
        const pieces = columns.cut.piecesOf(paragraph);
        if (pieces.len == 0) return null;
        const kept = &paragraphs.kept.items[p];
        const mode = css_fragments.flowMode(columns, pieces[0].flow);
        const padding = mode.flowEdges(tape.nodes.items(.layout)[paragraph].padding);
        return .{
            .paragraph = paragraph,
            .pieces = pieces,
            .kept = kept,
            .mode = mode,
            .rest = (padding.top - kept.inset.y) * scale - (0.5 - layout.halvesOf(mode)[1]),
            .scale = scale,
        };
    }

    /// Where paint draws `fragment` of inline box `n`, each edge on the device
    /// pixel nearest to its place, or null in a column that it leaves out.
    pub fn rectOf(lines: LineMover, tape: *const Tape, n: u32, fragment: inline_layout.Fragment) ?Rect {
        const piece = lines.pieceOf(lines.lineAt(lines.kept.middleOf(fragment)));
        const columns = tape.columnScratch().?;
        if (columns.cut.column) |column| if (piece.column != column) return null;
        if (columns.cut.shown) |spot| if (!spot.holds(columns, piece.flow, piece.column)) return null;
        const at: geometry.Point = .{ .x = lines.kept.corner.offset().x + piece.by.x * lines.scale, .y = lines.rest + piece.by.y * lines.scale };
        const origin = position.lineOrigin(tape, lines.paragraph, lines.kept.inset, n);
        return inline_layout.Fragments.rectIn(.of(tape, lines.paragraph), fragment, origin, at, lines.scale);
    }

    /// The line at `y` below the first one's top, in device pixels.
    fn lineAt(lines: LineMover, y: f32) usize {
        const all = lines.kept.lines.lines.items;
        return @min(std.sort.upperBound(inline_layout.Line, all, y, orderLine), all.len - 1);
    }

    /// The piece that holds line `line`.
    fn pieceOf(lines: LineMover, line: usize) *const Piece {
        for (lines.pieces) |*piece| {
            if (line < piece.end) return piece;
        }
        return &lines.pieces[lines.pieces.len - 1];
    }

    /// How far the glyphs of line `line` stand from where paint puts them, so
    /// that they are on the device pixel nearest to their own place.
    fn stepOf(lines: LineMover, line: usize) geometry.Point {
        const scale = lines.scale;
        const by = lines.pieceOf(line).by;
        const own = lines.kept.lines.lines.items[line];
        const baseline = own.top + own.baseline;
        const step = lines.mode.rectOf(.{
            .x = @floor(by.x * scale + layout.halvesOf(lines.mode)[0]) / scale,
            .y = (@round(baseline + lines.rest + by.y * scale) - @round(baseline + lines.kept.corner.offset().y)) / scale,
        }, .{});
        return .{ .x = step.x, .y = step.y };
    }
};

fn orderLine(y: f32, line: inline_layout.Line) std.math.Order {
    return std.math.order(y, line.top + line.height);
}

const testing = std.testing;
const Core = @import("../Window.zig");
const Mat4 = @import("../space.zig").Mat4;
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
    }, .gap_rules = &.{ .column = .{
        .widths = .{ .leading = &.{2} },
        .styles = .{ .leading = &.{.solid} },
        .colors = .{ .leading = &.{black} },
    } } };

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

/// A box in as many columns 10 wide and 60 high as it takes.
const InManyColumns = struct {
    pub const Props = struct { count: u16, radius: geometry.Corners = .{}, decoration: style.columns.Decoration = .slice };

    const lengths: [2]style.Lengths = .{
        .{ .columns = .{ .box_decoration_break = .slice } },
        .{ .columns = .{ .box_decoration_break = .clone } },
    };

    pub fn render(_: *InManyColumns, ui: *Ui, props: Props) !void {
        const width: f32 = @floatFromInt(props.count * @as(u32, 10));
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = width }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{ .column_width = 10, .column_fill = .auto, .gap = .{ .px = 0 } } } });
        defer ui.close(page);
        ui.close(ui.open(.{
            .display = .block,
            .height = .{ .fixed = @floatFromInt(props.count * @as(u32, 60)) },
            .radius = props.radius,
            .background = at_rest,
            .lengths = &lengths[@backingInt(props.decoration)],
        }));
    }
};

test "a box stands in more columns than its view has elements, css-break-3 §5.4" {
    for ([_]InManyColumns.Props{
        .{ .count = 30, .decoration = .clone },
        // Round corners too high for a fragment to draw by itself.
        .{ .count = 30, .radius = .all(2000) },
    }) |props| {
        errdefer std.debug.print("{any}\n", .{props});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(InManyColumns, props, .{ .size = .{ .w = 300, .h = 200 } });
        const records = try driver.window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(props.count, records.len);
        for (records) |record| try testing.expectEqual(at_rest, record.color);
    }
}

/// A box whose background clips to its text of two lines, each in a column 50
/// wide of its own.
const Clipped = struct {
    pub const Props = struct {};

    const layers = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = at_rest }, .{ .color = at_rest } } } }, .clip = .text }};

    pub fn render(_: *Clipped, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .lengths = &.{ .columns = .{ .column_count = 2, .gap = .{ .px = 0 }, .orphans = 1, .widows = 1 } } });
        defer ui.close(page);
        const box = ui.open(.{ .display = .block, .backgrounds = &layers });
        defer ui.close(box);
        const lines = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(lines);
        ui.write("aaa bbb", .{ .size = 20, .line_height = 20, .wrap = .words, .color = .transparent });
    }
};

test "a background clipped to the text of a broken box shows in the column of each line, css-backgrounds-4 §background-clip" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Clipped, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const records = try driver.window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var counts: [2]u32 = @splat(0);
    for (records) |record| {
        if (record.kind != .glyph or record.color.a == 0) continue;
        try testing.expect(record.rect.y < 20);
        counts[@intFromBool(record.rect.x >= 50)] += 1;
    }
    // Each fragment masks its layer with every glyph.
    try testing.expectEqual([2]u32{ 6, 6 }, counts);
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

/// The box of `Broken` without its edges, a quarter turned while `is_turned`
/// says so.
const Turned = struct {
    pub const Props = struct { is_turned: *const bool, transition: ?*const style.Transition = null };

    const linear: style.Transition = .{ .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

    pub fn render(_: *Turned, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &Broken.lengths });
        defer ui.close(page);
        ui.close(ui.open(.{
            .display = .block,
            .height = .{ .fixed = 100 },
            .background = at_rest,
            .hover = .{ .background = pointed_at },
            .transform = if (props.is_turned.*) quarter else .identity,
            .transition = props.transition,
        }));
    }
};

const quarter: Mat4 = .rotationZ(std.math.pi / 2.0);

fn spatialOf(driver: *const Harness.Driver) *const scene.Spatial {
    const core = &driver.window.core;
    return &core.scene.spatial.items[core.views.items(.segment)[Core.root]];
}

test "a turned box that is broken has a plane for each fragment, which turns about its own center (css-break-3 §5.4.1)" {
    var is_turned = true;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Turned, .{ .is_turned = &is_turned }, .{ .size = .{ .w = 300, .h = 200 } });
    const spatial = spatialOf(driver);
    const held = &driver.window.core.scene.segments.items[spatial.segment];
    try testing.expectEqual(2, spatial.planes.items.len);
    for (spatial.planes.items, [_]Rect{ .{ .x = 0, .y = 0, .w = 90, .h = 60 }, .{ .x = 110, .y = 0, .w = 90, .h = 40 } }) |plane, rect| {
        const run = spatial.runs.items[plane.run];
        try testing.expectEqual(1, run.end - run.first);
        try testing.expectEqual(rect, held.records.items[run.first].rect);
        try testing.expectEqual(rect.x + rect.w / 2, plane.origin.x);
        try testing.expectEqual(rect.y + rect.h / 2, plane.origin.y);
    }
    try driver.moveTo(.{ .x = 155, .y = 50 });
    for (held.records.items) |record| try testing.expectEqual(pointed_at, record.color);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
}

test "a transition turns every fragment of a broken box, and runs no body" {
    var is_turned = false;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Turned, .{ .is_turned = &is_turned, .transition = &Turned.linear }, .{ .size = .{ .w = 300, .h = 200 } });
    is_turned = true;
    driver.window.invalidate();
    try driver.settle();
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    const planes = spatialOf(driver).planes.items;
    try testing.expectEqual(2, planes.len);
    for (planes) |plane| try testing.expectApproxEqAbs(@sqrt(0.5), plane.transform.r0.x, 0.01);
}

test "a fade shows on every fragment of a turned box that is broken, and gives each 3D context a new stamp" {
    var is_turned = true;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Turned, .{ .is_turned = &is_turned, .transition = &Turned.linear }, .{ .size = .{ .w = 300, .h = 200 } });
    const spatial = spatialOf(driver);
    try testing.expectEqual(2, spatial.contexts.items.len);
    const stamps = [_]u32{ spatial.contexts.items[0].stamp, spatial.contexts.items[1].stamp };
    try driver.moveTo(.{ .x = 155, .y = 50 });
    try harness.advance(.fromMilliseconds(500));
    const records = driver.window.core.scene.segments.items[spatial.segment].records.items;
    try testing.expectEqual(2, records.len);
    try testing.expect(!std.meta.eql(at_rest, records[0].color));
    try testing.expect(!std.meta.eql(pointed_at, records[0].color));
    try testing.expectEqual(records[0].color, records[1].color);
    for (spatial.contexts.items, stamps) |context, stamp| try testing.expect(context.stamp != stamp);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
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

/// A box of no height that clips, with what is out of flow in it 90 high, in
/// columns 60 high.
const OutOfClip = struct {
    pub const Props = struct {};

    pub fn render(_: *OutOfClip, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 210 }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{ .column_count = 2, .column_fill = .auto, .gap = .{ .px = 10 } } } });
        defer ui.close(page);
        const cut = ui.open(.{ .classes = comptime &.{.fromName("cut")}, .display = .block, .position = .relative });
        defer ui.close(cut);
        ui.close(ui.open(.{ .display = .block, .position = .absolute, .width = .{ .fixed = 120 }, .height = .{ .fixed = 90 } }));
    }
};

test "a clip across leaves the columns after its box open, and one down hides them, css-overflow-3 §3.1" {
    for ([_]struct { []const u8, bool, Rect }{
        .{ ".cut { overflow-x: clip }", false, .{ .y = -far, .w = 210, .h = 2 * far } },
        .{ ".cut { overflow: clip }", true, .{ .w = 100 } },
    }) |case| {
        const sheet, const is_hidden, const shown = case;
        errdefer std.debug.print("{s}\n", .{sheet});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(OutOfClip, .{}, .{ .size = .{ .w = 300, .h = 200 }, .sheet = sheet });
        const tape = &driver.window.core.views.items(.tape)[0];
        const columns = tape.columnScratch().?.all()[0].columns.items;
        try testing.expectEqual(2, columns.len);
        try testing.expectEqual(is_hidden, columns[1].is_hidden);
        try testing.expectEqual(shown, tape.clips.items[0].rect);
    }
}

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
        for (case.shown, 0..) |shown, k| try testing.expectEqual(Shown{ .band = shown }, clipIn(tape, columns, last, @intCast(k)));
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
    for (lines) |line| try testing.expect(css_fragments.isOn(tape, moved, .{ .x = line.x + 16, .y = line.y + 10 }, 1, null));
    try testing.expect(!css_fragments.isOn(tape, moved, .{ .x = 50, .y = 110 }, 1, null));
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

/// A plane over two columns 100 wide and 60 high, with a box in it that the
/// class `cut` may cut.
const CutInPlane = struct {
    pub const Props = struct {};

    pub fn render(_: *CutInPlane, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{ .column_count = 2, .column_fill = .auto } } });
        defer ui.close(page);
        const plane = ui.open(.{ .display = .block, .height = .{ .fixed = 100 }, .transform = .translation(.{ .x = 5, .y = 0, .z = 0 }) });
        defer ui.close(plane);
        ui.close(ui.open(.{ .classes = comptime &.{.fromName("cut")}, .display = .block, .position = .absolute, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = at_rest }));
    }
};

test "a box that clip cuts shows once in the planes of a broken box, css-masking-1 §clip-property" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(CutInPlane, .{}, .{ .size = .{ .w = 300, .h = 200 }, .sheet = ".cut { clip: rect(0, 10px, 15px, 0) }" });
    const spatial = spatialOf(driver);
    const planes = spatial.planes.items;
    try testing.expectEqual(2, planes.len);
    // The first plane closes before the second opens.
    try testing.expectEqual(planes[1].run, spatial.runs.items[planes[0].run].end_run);
    const held = &driver.window.core.scene.segments.items[spatial.segment];
    var shown: usize = 0;
    for (spatial.runs.items) |run| {
        if (run.kind != .clip) continue;
        try testing.expectEqual(Rect{ .w = 10, .h = 15 }, run.rect);
        for (held.records.items[run.first..run.end]) |record| shown += @intFromBool(std.meta.eql(record.color, at_rest));
    }
    try testing.expectEqual(1, shown);
}

/// A table over two columns 100 wide and 60 high, whose header holds a box in
/// its flow and one whose containing block is the window.
const Headed = struct {
    pub const Props = struct {};

    const apart: geometry.Color = .rgb(0x00ff00);

    pub fn render(_: *Headed, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &.{ .columns = .{ .column_count = 2, .column_fill = .auto } } });
        defer ui.close(page);
        const table = ui.open(.{ .display = .table, .width = .{ .fixed = 100 } });
        defer ui.close(table);
        {
            const header = ui.open(.{ .display = .table_header_group, .lengths = &.{ .columns = .{ .break_inside = .avoid } } });
            defer ui.close(header);
            const cell = ui.open(.{ .display = .table_cell });
            defer ui.close(cell);
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .background = at_rest, .hover = .{ .background = pointed_at } }));
            ui.close(ui.open(.{ .display = .block, .position = .absolute, .width = .{ .fixed = 5 }, .height = .{ .fixed = 5 }, .background = apart }));
        }
        ui.close(ui.open(.{ .display = .table_cell, .height = .{ .fixed = 80 } }));
    }
};

test "a header that stands again shows its looks there, and the pointer finds it, css-tables-3 §repeated-headers" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Headed, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const Look = struct { color: geometry.Color, expected: []const Rect };
    const both: []const Rect = &.{ .{ .w = 100, .h = 10 }, .{ .x = 100, .w = 100, .h = 10 } };
    for ([_]?geometry.Point{ null, .{ .x = 150, .y = 5 }, .{ .x = 50, .y = 5 } }) |pointer| {
        if (pointer) |point| {
            try driver.act(&.{.{ .pointer_move = .{ .x = point.x, .y = point.y } }});
            try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        }
        const records = try driver.window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        for ([_]Look{
            .{ .color = if (pointer == null) at_rest else pointed_at, .expected = both },
            .{ .color = Headed.apart, .expected = &.{.{ .y = 10, .w = 5, .h = 5 }} },
        }) |look| {
            var shown: usize = 0;
            for (records) |record| {
                if (!std.meta.eql(record.color, look.color)) continue;
                try testing.expect(shown < look.expected.len);
                try testing.expectEqual(look.expected[shown], record.rect);
                shown += 1;
            }
            try testing.expectEqual(look.expected.len, shown);
        }
        try driver.act(&.{.{ .pointer_move = .{ .x = 250, .y = 150 } }});
        driver.window.invalidate();
        try driver.settle();
    }
    try testing.expectEqual(1, driver.window.core.views.items(.tape)[0].columnScratch().?.cut.copies.items.len);
}

/// A cell 100 tall whose borders collapse, in the columns of `Broken`.
const CollapsedCell = struct {
    pub const Props = struct {};

    pub fn render(_: *CollapsedCell, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &Broken.lengths });
        defer ui.close(page);
        const table = ui.open(.{ .display = .table, .width = .{ .fixed = 90 }, .border_collapse = .collapse });
        defer ui.close(table);
        ui.close(ui.open(.{
            .display = .table_cell,
            .height = .{ .fixed = 100 },
            .border = .{ .color = black, .widths = .all(4) },
            .background = at_rest,
            .hover = .{ .background = pointed_at },
        }));
    }
};

test "a cell whose borders collapse shows its background and its hover look in each column that it stands in, css-break-3 §5.4" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(CollapsedCell, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    for ([_]geometry.Color{ at_rest, pointed_at }) |color| {
        const records = try driver.window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var shown: usize = 0;
        for (records) |record| {
            if (!std.meta.eql(record.color, color)) continue;
            try testing.expect(shown < 2);
            // The table keeps the outer halves of the borders.
            try testing.expectEqual(@as(f32, if (shown == 0) 2 else 112), record.rect.x);
            try testing.expectEqual(86, record.rect.w);
            shown += 1;
        }
        try testing.expectEqual(2, shown);
        try driver.act(&.{.{ .pointer_move = .{ .x = 150, .y = 20 } }});
    }
}

/// A table over two columns 600 high, whose header holds `count` boxes and
/// stands again in the second.
const CrowdedHeader = struct {
    pub const Props = struct { count: u16 };

    pub fn render(_: *CrowdedHeader, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 600 }, .lengths = &Broken.lengths });
        defer ui.close(page);
        const table = ui.open(.{ .display = .table, .width = .{ .fixed = 90 } });
        defer ui.close(table);
        const header = ui.open(.{ .display = .table_header_group, .lengths = &.{ .columns = .{ .break_inside = .avoid } } });
        const names = ui.open(.{ .display = .table_row });
        const name = ui.open(.{ .display = .table_cell });
        for (0..props.count) |_| ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 1 }, .background = at_rest }));
        ui.close(name);
        ui.close(names);
        ui.close(header);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        ui.close(ui.open(.{ .display = .table_cell, .height = .{ .fixed = 900 } }));
    }
};

test "a header that stands again leaves room for the boxes after it, css-tables-3 §repeated-headers" {
    for (60..90) |count| {
        errdefer std.debug.print("{d} boxes\n", .{count});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(CrowdedHeader, .{ .count = @intCast(count) }, .{ .size = .{ .w = 300, .h = 700 } });
        const records = try driver.window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var shown: usize = 0;
        for (records) |record| shown += @intFromBool(std.meta.eql(record.color, at_rest));
        try testing.expectEqual(2 * count, shown);
    }
}

/// A table of two cells, one under the other, whose borders collapse, in the
/// columns of `Broken`, where a header 12 tall may stand again in each.
const CollapsedRows = struct {
    pub const Props = struct { first: f32, second: f32, break_inside: style.columns.Inside = .auto, has_header: bool = false };

    pub fn render(_: *CollapsedRows, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &Broken.lengths });
        defer ui.close(page);
        const table = ui.open(.{ .display = .table, .width = .{ .fixed = 90 }, .border_collapse = .collapse });
        defer ui.close(table);
        if (props.has_header) {
            const header = ui.open(.{ .display = .table_header_group, .lengths = &.{ .columns = .{ .break_inside = .avoid } } });
            defer ui.close(header);
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            ui.close(ui.open(.{ .display = .table_cell, .height = .{ .fixed = 12 }, .border = .{ .color = at_rest, .widths = .all(4) } }));
        }
        for ([_]f32{ props.first, props.second }) |height| {
            const row = ui.open(.{ .display = .table_row, .lengths = &.{ .columns = .{ .break_inside = props.break_inside } } });
            defer ui.close(row);
            ui.close(ui.open(.{ .display = .table_cell, .height = .{ .fixed = height }, .border = .{ .color = black, .widths = .all(4) } }));
        }
    }
};

fn expectColored(props: CollapsedRows.Props, color: geometry.Color, expected: []const Rect) !void {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(CollapsedRows, props, .{ .size = .{ .w = 300, .h = 200 } });
    const records = try driver.window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var shown: std.ArrayList(Rect) = .empty;
    defer shown.deinit(testing.allocator);
    // The rule between the columns stands in the gap.
    for (records) |record| if (std.meta.eql(record.color, color) and record.rect.x != 99) try shown.append(testing.allocator, record.rect);
    try testing.expectEqualSlices(Rect, expected, shown.items);
}

test "the collapsed borders of a table go on in each column that it stands in, css-tables-3 §fragmentation" {
    // The borders of the first cell are over those of the second.
    // A column breaks the second row.
    try expectColored(.{ .first = 40, .second = 40 }, black, &.{
        .{ .x = 110, .y = 20, .w = 90, .h = 4 },
        .{ .x = 0, .y = 40, .w = 4, .h = 20 },
        .{ .x = 110, .y = 0, .w = 4, .h = 24 },
        .{ .x = 86, .y = 40, .w = 4, .h = 20 },
        .{ .x = 196, .y = 0, .w = 4, .h = 24 },
        .{ .x = 0, .y = 0, .w = 90, .h = 4 },
        .{ .x = 0, .y = 40, .w = 90, .h = 4 },
        .{ .x = 0, .y = 0, .w = 4, .h = 44 },
        .{ .x = 86, .y = 0, .w = 4, .h = 44 },
    });
    // A column ends between the rows and takes half of the border there.
    try expectColored(.{ .first = 58, .second = 40 }, black, &.{
        .{ .x = 110, .y = 38, .w = 90, .h = 4 },
        .{ .x = 110, .y = 0, .w = 4, .h = 42 },
        .{ .x = 196, .y = 0, .w = 4, .h = 42 },
        .{ .x = 0, .y = 0, .w = 90, .h = 4 },
        .{ .x = 0, .y = 58, .w = 90, .h = 2 },
        .{ .x = 110, .y = 0, .w = 90, .h = 2 },
        .{ .x = 0, .y = 0, .w = 4, .h = 60 },
        .{ .x = 86, .y = 0, .w = 4, .h = 60 },
    });
    // The first column has room left under its row.
    try expectColored(.{ .first = 48, .second = 40, .break_inside = .avoid }, black, &.{
        .{ .x = 110, .y = 38, .w = 90, .h = 4 },
        .{ .x = 110, .y = 0, .w = 4, .h = 42 },
        .{ .x = 196, .y = 0, .w = 4, .h = 42 },
        .{ .x = 0, .y = 0, .w = 90, .h = 4 },
        .{ .x = 0, .y = 48, .w = 90, .h = 2 },
        .{ .x = 110, .y = 0, .w = 90, .h = 2 },
        .{ .x = 0, .y = 0, .w = 4, .h = 50 },
        .{ .x = 86, .y = 0, .w = 4, .h = 50 },
    });
}

test "the borders around a header that stands again stand again with it, css-tables-3 §repeated-headers" {
    try expectColored(.{ .first = 60, .second = 10, .has_header = true }, at_rest, &.{
        .{ .x = 0, .y = 0, .w = 90, .h = 4 },
        .{ .x = 0, .y = 12, .w = 90, .h = 4 },
        .{ .x = 0, .y = 0, .w = 4, .h = 16 },
        .{ .x = 86, .y = 0, .w = 4, .h = 16 },
        .{ .x = 110, .y = 0, .w = 90, .h = 4 },
        .{ .x = 110, .y = 12, .w = 90, .h = 4 },
        .{ .x = 110, .y = 0, .w = 4, .h = 16 },
        .{ .x = 196, .y = 0, .w = 4, .h = 16 },
    });
}

/// A table whose groups of rows hold a block each and no cell, with the footer
/// before the others, in the columns of `Broken`.
const GroupsAlone = struct {
    pub const Props = struct {};

    pub fn render(_: *GroupsAlone, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &Broken.lengths });
        defer ui.close(page);
        const table = ui.open(.{ .display = .table, .width = .{ .fixed = 90 } });
        defer ui.close(table);
        for ([_]style.Display{ .table_footer_group, .table_row_group, .table_row_group }, [_]f32{ 30, 40, 40 }) |display, height| {
            const group = ui.open(.{ .display = display, .background = at_rest });
            defer ui.close(group);
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = height } }));
        }
    }
};

test "a group of rows shows its background under cells that CSS makes, in the columns that they stand in, CSS 2.2 §17.5.1" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(GroupsAlone, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const records = try driver.window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var shown: std.ArrayList(Rect) = .empty;
    defer shown.deinit(testing.allocator);
    for (records) |record| if (std.meta.eql(record.color, at_rest)) try shown.append(testing.allocator, record.rect);
    try testing.expectEqualSlices(Rect, &.{
        .{ .x = 110, .y = 20, .w = 90, .h = 30 },
        .{ .x = 0, .y = 0, .w = 90, .h = 40 },
        .{ .x = 0, .y = 40, .w = 90, .h = 20 },
        .{ .x = 110, .y = 0, .w = 90, .h = 20 },
    }, shown.items);
}

/// A table with an element for its one column, in the columns of `Broken`. The
/// rows that hold a cell stand between blocks, around which CSS makes one. The
/// first row that holds a cell goes whole to the next column, and so does the
/// last block.
const ColumnOfMade = struct {
    pub const Props = struct { column: style.Display };

    const whole: style.Lengths = .{ .columns = .{ .break_inside = .avoid } };

    pub fn render(_: *ColumnOfMade, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &Broken.lengths });
        defer ui.close(page);
        const table = ui.open(.{ .display = .table, .width = .{ .fixed = 90 } });
        defer ui.close(table);
        ui.close(ui.open(.{ .display = props.column, .background = at_rest }));
        for ([_]f32{ 30, 15, 20 }, [_]f32{ 40, 4, 5 }) |alone, height| {
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = alone }, .lengths = &whole }));
            const row = ui.open(.{ .display = .table_row, .lengths = &whole });
            defer ui.close(row);
            ui.close(ui.open(.{ .display = .table_cell, .height = .{ .fixed = height } }));
        }
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 } }));
    }
};

test "a column of a broken table paints under the rows that CSS makes, and not in the room that a break leaves, CSS 2.2 §17.5.1" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]style.Display{ .table_column, .table_column_group }) |column| {
        const driver = try harness.openWindow(ColumnOfMade, .{ .column = column }, .{ .size = .{ .w = 400, .h = 200 } });
        const records = try driver.window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var shown: std.ArrayList(Rect) = .empty;
        defer shown.deinit(testing.allocator);
        for (records) |record| if (std.meta.eql(record.color, at_rest)) try shown.append(testing.allocator, record.rect);
        try testing.expectEqualSlices(Rect, &.{
            .{ .x = 0, .y = 0, .w = 90, .h = 30 },
            .{ .x = 110, .y = 0, .w = 90, .h = 40 },
            .{ .x = 110, .y = 40, .w = 90, .h = 15 },
            .{ .x = 110, .y = 55, .w = 90, .h = 4 },
            .{ .x = 220, .y = 0, .w = 90, .h = 20 },
            .{ .x = 220, .y = 20, .w = 90, .h = 5 },
            .{ .x = 220, .y = 25, .w = 90, .h = 10 },
        }, shown.items);
    }
}

/// A column and a row around a cell 100 tall, in the columns of `Broken`.
const PaintedParts = struct {
    pub const Props = struct {};

    pub fn render(_: *PaintedParts, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 60 }, .lengths = &Broken.lengths });
        defer ui.close(page);
        const table = ui.open(.{ .display = .table, .width = .{ .fixed = 90 } });
        defer ui.close(table);
        ui.close(ui.open(.{ .display = .table_column, .background = at_rest }));
        const row = ui.open(.{ .display = .table_row, .background = at_rest });
        defer ui.close(row);
        ui.close(ui.open(.{ .display = .table_cell, .height = .{ .fixed = 100 } }));
    }
};

test "a column and a row place their images as if no column broke them, css-break-3 §5.4" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(PaintedParts, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const tables = tape.layout_scratch.?.tables.?;
    try testing.expectEqual(2, tables.substitutes.items.len);
    for (tables.substitutes.items) |*substitute| {
        const pieces = tables.pieces.items[substitute.first_piece..substitute.end_piece];
        try testing.expectEqualSlices(css_table.Piece, &.{ .{ .rect = .{ .w = 90, .h = 60 } }, .{ .rect = .{ .x = 110, .w = 90, .h = 40 } } }, pieces);
        try testing.expectEqual(Rect{ .w = 90, .h = 100 }, areaAround(tape, substitute, pieces[0].rect, 1));
        try testing.expectEqual(Rect{ .x = 110, .y = -60, .w = 90, .h = 100 }, areaAround(tape, substitute, pieces[1].rect, 1));
    }
}
