//! Where an anchor in columns stands for a box out of flow, which layout
//! places before `fragments.finish` moves what is in the columns to where they
//! stand. A box whose containing block is in the same columns meets the anchor
//! in the flow of those, unbroken, and one outside them meets the box around
//! every fragment of it (css-anchor-position-1 §3.2).

const css_columns = @import("columns.zig");
const fragments = @import("fragments.zig");
const flows = @import("flows.zig");
const geometry = @import("../geometry.zig");
const inline_layout = @import("inline.zig");
const position = @import("position.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

const none = css_columns.none;

/// Whether layout has not yet moved what the columns of `tape` hold to where
/// they stand.
pub fn isInFlow(tape: *const Tape) bool {
    const scratch = tape.columnScratch() orelse return false;
    return scratch.is_running;
}

/// What clip `clip` of `tape`, whose columns are cut, leaves to see in the view.
pub noinline fn clipRectIn(tape: *const Tape, clip: Tape.Clip, scale: f32) Rect {
    const rect = rectIn(tape, clip.node, null, scale);
    const borders = tape.nodes.items(.paint)[clip.node].border_widths;
    return .{
        .x = rect.x + borders.left,
        .y = rect.y + borders.top,
        .w = @max(rect.w - borders.left - borders.right, 0),
        .h = @max(rect.h - borders.top - borders.bottom, 0),
    };
}

/// The box of element `n` of `tape`, whose columns are cut, in the flow that
/// holds `container`, or in the view for null.
pub noinline fn rectIn(tape: *const Tape, n: u32, container: ?u32, scale: f32) Rect {
    const scratch = tape.columnScratch().?;
    const rect = tape.nodes.items(.rect)[n];
    const place = placeOf(tape, n) orelse return position.rectOverLines(tape, n, scale) orelse rect;
    var hull: Hull = .{ .tape = tape, .scratch = scratch, .target = if (container) |holder| (if (placeOf(tape, holder)) |outer| outer.flow else none) else none };
    if (place.flow == hull.target or place.flow == none) return position.rectOverLines(tape, n, scale) orelse rect;
    if (addLines(&hull, tape, n, place, scale)) return hull.rect.?;
    const around: Turned = .of(tape, scratch.all()[place.flow].mode);
    const box = around.fromTape(rect);
    const columns = scratch.all()[place.flow].columns.items;
    // A relative position moved it since the cut.
    const own = scratch.cut.places.items[n];
    const moved = if (own.isSet()) box.y - own.top else if (own.is_line) box.y - own.over else 0;
    var top = box.y - moved;
    const bottom = top + box.h;
    for (columns[place.first .. place.last + 1], place.first..) |column, k| {
        const is_last = k == place.last;
        const end = if (is_last) bottom else @max(@min(column.start + column.height, bottom), top);
        hull.add(place.flow, @intCast(k), around.toTape(.{ .x = box.x, .y = top + moved, .w = box.w, .h = end - top }));
        if (!is_last) top = @max(columns[k + 1].start, top);
    }
    return hull.rect.?;
}

/// Adds to `hull` each fragment of element `n` as an inline box that lines
/// break. Returns whether it is one.
fn addLines(hull: *Hull, tape: *const Tape, n: u32, place: fragments.Place, scale: f32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    const own = paragraphs.fragmentsOf(tape, n) orelse return false;
    if (own.count() < 2) return false;
    for (own.all) |fragment| {
        if (fragment.box != own.box) continue;
        const piece = pieceOf(tape, own, fragment, scale);
        hull.add(place.flow, if (piece) |found| found.column else place.first, lineRect(tape, n, own, fragment, scale));
    }
    return true;
}

fn pieceOf(tape: *const Tape, lines: inline_layout.Fragments, fragment: inline_layout.Fragment, scale: f32) ?*const fragments.Piece {
    return fragments.pieceAround(tape, lines.paragraph, lines.inset.y + (fragment.rect.y + fragment.rect.h / 2) / scale, scale);
}

/// Where `fragment` of element `n` among the `lines` of a paragraph of `tape`
/// stands, wherever a column took its line.
pub fn lineRect(tape: *const Tape, n: u32, lines: inline_layout.Fragments, fragment: inline_layout.Fragment, scale: f32) Rect {
    const flow: flows.Lines = .of(tape, lines.paragraph);
    var origin = position.lineOrigin(tape, lines.paragraph, lines.inset, n);
    if (tape.columnScratch() != null) {
        const by = flow.vectorToTape(movedLine(tape, lines, fragment, scale));
        origin = .{ .x = origin.x + by.x, .y = origin.y + by.y };
    }
    return inline_layout.Fragments.rectIn(flow, fragment, origin, lines.at, scale);
}

/// How far the line of `fragment` stands from where the corner of its paragraph
/// puts it.
noinline fn movedLine(tape: *const Tape, lines: inline_layout.Fragments, fragment: inline_layout.Fragment, scale: f32) Point {
    const piece = pieceOf(tape, lines, fragment, scale) orelse return .{};
    if (!isInFlow(tape)) return piece.by;
    const scratch = tape.columnScratch().?;
    const n = lines.paragraph;
    const around: Turned = .of(tape, flows.Lines.of(tape, n).mode);
    const top = around.fromTape(tape.nodes.items(.rect)[n]).y;
    const corner = top + around.edgesOf(tape.nodes.items(.layout)[n].padding).top;
    const place = scratch.cut.places.items[n];
    const flow = &scratch.all()[piece.flow];
    const start = if (flow.node == n) flow.columns.items[0].start else if (place.isSet()) piece.top + top - place.top else corner - scratch.cut.piecesOf(n)[0].by.y;
    return .{ .y = start + piece.by.y - corner };
}

/// The place that the walk gave element `n`, or the nearest one around it that
/// has one.
fn placeOf(tape: *const Tape, n: u32) ?fragments.Place {
    const places = tape.columnScratch().?.cut.places.items;
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (!places[at].isSet() and !places[at].is_line) : (at = parents[at]) if (at == 0) return null;
    return places[at];
}

/// The flow of `mode` and the one that a tape is in, both from the corner of
/// the space of the tape.
const Turned = struct {
    mode: style.WritingMode = .horizontal_tb,
    frame: style.WritingMode = .horizontal_tb,
    screen: geometry.Size = .{},

    fn of(tape: *const Tape, mode: style.WritingMode) Turned {
        const turned = position.turnedFlows(tape) orelse return .{};
        return .{ .mode = mode, .frame = turned.frame, .screen = turned.screen };
    }

    fn fromTape(turned: *const Turned, rect: Rect) Rect {
        return flows.rectBetween(rect, turned.frame, turned.mode, turned.screen);
    }

    fn toTape(turned: *const Turned, rect: Rect) Rect {
        return flows.rectBetween(rect, turned.mode, turned.frame, turned.screen);
    }

    fn edgesOf(turned: *const Turned, edges: geometry.Edges) geometry.Edges {
        return flows.turned(geometry.Edges, edges, turned.frame, turned.mode);
    }
};

const Hull = struct {
    tape: *const Tape,
    scratch: *const css_columns.Scratch,
    /// The flow that the rectangle is in, or `none` for the view.
    target: u32,
    rect: ?Rect = null,

    /// Adds `part`, which stands in column `k` of the flow of `flow`.
    fn add(hull: *Hull, flow: u32, k: u32, part: Rect) void {
        var at = flow;
        var column_index = k;
        var moved = part;
        while (at != hull.target and at != none) {
            const container = &hull.scratch.all()[at];
            const column = container.columns.items[column_index];
            const row = container.rows.items[column.row];
            const turned: Turned = .of(hull.tape, container.mode);
            const by = flows.vectorBetween(.{
                .x = @as(f32, @floatFromInt(column_index - row.first)) * (container.width + container.gap),
                .y = row.y - column.start,
            }, turned.mode, turned.frame);
            moved.x += by.x;
            moved.y += by.y;
            column_index = row.outer;
            at = hull.scratch.cut.places.items[container.node].flow;
        }
        const held = hull.rect orelse {
            hull.rect = moved;
            return;
        };
        const x = @min(held.x, moved.x);
        const y = @min(held.y, moved.y);
        hull.rect = .{ .x = x, .y = y, .w = @max(held.x + held.w, moved.x + moved.w) - x, .h = @max(held.y + held.h, moved.y + moved.h) - y };
    }
};
