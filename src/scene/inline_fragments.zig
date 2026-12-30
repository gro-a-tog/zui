//! The parts of an inline box that lines cut and that paints more than its
//! color and its border: css-break-3 §5.4 draws such a box whole, as if its
//! fragments stood one after another on a single line, and shows of it on
//! each line the part that the line cuts. A box that `box-decoration-break`
//! clones paints each fragment as a whole box.

const std = @import("std");
const Allocator = std.mem.Allocator;
const block_item = @import("../layout/block_item.zig");
const flows = @import("../layout/flows.zig");
const scene_fragments = @import("fragments.zig");
const geometry = @import("../geometry.zig");
const inline_layout = @import("../layout/inline.zig");
const logical = @import("../css/logical.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const Rect = geometry.Rect;
const Segment = scene.Segment;

/// One fragment of a box.
pub const Piece = struct {
    /// The whole box, where its part for this fragment stands on the
    /// fragment.
    whole: Rect,
    /// What the fragment shows of it: everything past an edge that is the
    /// box's own, and nothing past one where a line cut it.
    band: Rect,
    /// The fragment's own rectangle.
    rect: Rect,
    /// Whether it has the line-left and the line-right edge of the box.
    has_left: bool,
    has_right: bool,
    lines: flows.Lines,

    /// `look`, the box's, with no border and no round corners at an edge
    /// where a line cut the fragment.
    pub fn slice(piece: Piece, look: Tape.Paint) Tape.Paint {
        var cut = look;
        if (!piece.has_left) scene_fragments.squareOff(&cut.border_widths, &cut.radius, scene_fragments.sideOf(piece.lines.mode, .left));
        if (!piece.has_right) scene_fragments.squareOff(&cut.border_widths, &cut.radius, scene_fragments.sideOf(piece.lines.mode, .right));
        return cut;
    }
};

/// How far a band reaches past an edge that it leaves open: past any shadow,
/// and near enough that an `f32` still tells the band's other edge to a
/// thousandth of a pixel.
const far = 1 << 14;

/// Iterates over the fragments of a box, in the order of its lines and, on
/// one, from the side where the box's direction starts.
pub const Iterator = struct {
    fragments: inline_layout.Fragments,
    /// Where the lines of the paragraph start for the box.
    origin: geometry.Point,
    lines: flows.Lines,
    scale: f32,
    /// The length of the whole box, and how much of it is passed.
    length: f32,
    passed: f32 = 0,
    /// The room of an edge that no fragment has, since the lines end before
    /// the box does.
    hidden: f32,
    index: usize = 0,
    is_cloned: bool,
    /// The block-level boxes among the fragments, or null for none.
    blocks: ?Blocks = null,
    /// What says where the columns that took the lines show them, or null for
    /// lines that none took.
    cut: ?Cut = null,

    pub fn next(it: *Iterator) ?Piece {
        const fragments = &it.fragments;
        const all = fragments.all;
        while (true) {
            while (it.index < all.len and all[it.index].box != fragments.box) it.index += 1;
            if (it.blocks) |*blocks| if (blocks.next(it.index)) |rect| return it.pieceOf(rect, blocks.is_alone, blocks.is_alone);
            if (it.index == all.len) return null;
            const fragment = &all[it.index];
            const rect = it.rectOf(it.index);
            it.index += 1;
            const shown = if (it.cut) |cut| cut.rectOf(fragment.*) else rect;
            if (shown) |found| return it.pieceOf(found, fragment.has_left, fragment.has_right);
            it.passed += it.lines.fromTape(rect).w;
        }
    }

    /// The part of the box that shows at `shown`, and passes it.
    fn pieceOf(it: *Iterator, shown: Rect, has_left: bool, has_right: bool) Piece {
        const fragments = &it.fragments;
        const rect = it.lines.fromTape(shown);
        defer it.passed += rect.w;
        const is_reversed = fragments.direction == .right_to_left;
        // A cloned fragment is a box of its own, which the string of
        // `text-overflow` may cut.
        const is_cut = !(has_left and has_right);
        const passed, const length = if (!it.is_cloned)
            .{ it.passed, it.length + if (fragments.is_open) it.hidden else 0 }
        else
            .{ 0, rect.w + if (is_cut) it.hidden else 0 };
        // How much of the whole box stands on the fragment's left.
        const past = if (is_reversed) length - passed - rect.w else passed;
        const before: f32 = if (has_left) far else 0;
        const after: f32 = if (has_right) far else 0;
        return .{
            .whole = it.lines.toTape(.{ .x = rect.x - past, .y = rect.y, .w = length, .h = rect.h }),
            .band = it.lines.toTape(.{ .x = rect.x - before, .y = rect.y - far, .w = before + rect.w + after, .h = far + rect.h + far }),
            .rect = shown,
            .has_left = has_left,
            .has_right = has_right,
            .lines = it.lines,
        };
    }

    fn rectOf(it: *const Iterator, index: usize) Rect {
        return inline_layout.Fragments.rectIn(it.lines, it.fragments.all[index], it.origin, it.fragments.at, it.scale);
    }
};

/// A box whose lines columns took.
const Cut = struct {
    tape: *const Tape,
    node: u32,
    /// The paragraph, as an index into those the tape declares.
    paragraph: u32,
    scale: f32,

    fn of(tape: *const Tape, n: u32, paragraph: u32, scale: f32) ?Cut {
        const columns = tape.columnScratch() orelse return null;
        if (columns.cut.piecesOf(paragraph).len == 0) return null;
        return .{ .tape = tape, .node = n, .paragraph = tape.paragraphScratch().?.paragraphOfNode(paragraph).?, .scale = scale };
    }

    /// Where paint shows `fragment` of the box, or null in a column that it
    /// leaves out.
    noinline fn rectOf(cut: Cut, fragment: inline_layout.Fragment) ?Rect {
        return scene_fragments.LineMover.of(cut.tape, cut.paragraph, cut.scale).?.rectOf(cut.tape, cut.node, fragment);
    }
};

/// The block-level boxes that break an inline box (CSS 2.2 §9.2.1.1), each as
/// wide as the lines, and those with no fragment between them as one.
const Blocks = struct {
    tape: *const Tape,
    kept: *const inline_layout.Kept,
    /// The element of the paragraph, and the box they break.
    paragraph: u32,
    box: u32,
    lines: flows.Lines,
    scale: f32,
    index: usize = 0,
    /// Whether the box has no fragment, so that they are all of it.
    is_alone: bool,

    /// The rectangle of the next of them that stand before fragment `end` of
    /// the paragraph.
    fn next(blocks: *Blocks, end: usize) ?Rect {
        const items = blocks.kept.lines.blocks.items;
        var all: ?Rect = null;
        while (blocks.index < items.len and items[blocks.index].fragment_count <= end) : (blocks.index += 1) {
            const rect = blocks.rectOf(items[blocks.index]) orelse continue;
            all = if (all) |others| scene.hull(others, rect) else rect;
        }
        return all;
    }

    fn onPixel(blocks: *const Blocks, edge: f32) f32 {
        return @floor(edge * blocks.scale + 0.5) / blocks.scale;
    }

    /// The rectangle of `item`, or null where it is not inside the box or on
    /// no line.
    fn rectOf(blocks: *const Blocks, item: block_item.Item) ?Rect {
        const shaped = &blocks.kept.shaped;
        const unit = shaped.units.items[item.unit];
        var box = unit.box;
        while (box != blocks.box) : (box = shaped.boxes.items[box].parent) if (box == 0) return null;
        const room = blocks.kept.lines.unit_rects.items[item.unit];
        if (room.w < 0) return null;
        // Its border box, from the corner of its margin box.
        const own = blocks.kept.float_rects.items[unit.element - 1];
        const rect = blocks.lines.fromTape(blocks.tape.nodes.items(.rect)[blocks.paragraph + unit.element]);
        const left = blocks.onPixel(rect.x - own.x);
        const right = blocks.onPixel(rect.x + rect.w + room.w / blocks.scale - own.x - own.w);
        return blocks.lines.toTape(.{ .x = left, .y = rect.y, .w = right - left, .h = rect.h });
    }
};

/// The parts of element `n` that its mask covers, or null as `iterate` has it:
/// the fragments, and between them the block-level boxes that break the box,
/// which the mask cuts with all else inside it.
pub noinline fn iterateMask(tape: *const Tape, n: u32, scale: f32) ?Iterator {
    const scratch = tape.paragraphScratch() orelse return null;
    if (tape.nodes.items(.kind)[n] != .box) return null;
    const fragments = scratch.fragmentsOf(tape, n) orelse return null;
    const kept = &scratch.kept.items[scratch.paragraphOfNode(fragments.paragraph).?];
    if (kept.lines.blocks.items.len == 0) return iterate(tape, n, scale);
    const count = fragments.count();
    var it = iteratorOf(tape, n, fragments, scale);
    it.blocks = .{ .tape = tape, .kept = kept, .paragraph = fragments.paragraph, .box = fragments.box, .lines = it.lines, .scale = scale, .is_alone = count == 0 };
    var parts: usize = 0;
    var walk = it;
    while (walk.next()) |_| parts += 1;
    if (parts == 1 and count == 1 and !fragments.is_open and it.cut == null) return null;
    it.length = walk.passed;
    return it;
}

/// The fragments of element `n` of `tape`, at `scale`, or null when it is no
/// inline box or stands whole on one line that no column took. One that holds
/// only blocks has none.
pub noinline fn iterate(tape: *const Tape, n: u32, scale: f32) ?Iterator {
    const scratch = tape.paragraphScratch() orelse return null;
    if (tape.nodes.items(.kind)[n] != .box) return null;
    const fragments = scratch.fragmentsOf(tape, n) orelse return null;
    if (fragments.count() == 1 and !fragments.is_open and Cut.of(tape, n, fragments.paragraph, scale) == null) return null;
    return iteratorOf(tape, n, fragments, scale);
}

fn iteratorOf(tape: *const Tape, n: u32, fragments: inline_layout.Fragments, scale: f32) Iterator {
    var it: Iterator = .{
        .fragments = fragments,
        .origin = position.lineOrigin(tape, fragments.paragraph, fragments.inset, n),
        .lines = .of(tape, fragments.paragraph),
        .scale = scale,
        .length = 0,
        .hidden = 0,
        .is_cloned = fragments.lines.isCloned(fragments.box),
        .cut = .of(tape, n, fragments.paragraph, scale),
    };
    for (fragments.all, 0..) |fragment, i| {
        if (fragment.box == fragments.box) it.length += it.lines.fromTape(it.rectOf(i)).w;
    }
    it.hidden = endRoomOf(tape.nodes.items(.paint)[n], scene_fragments.sideOf(it.lines.mode, if (fragments.direction == .left_to_right) .right else .left));
    return it;
}

/// The room that the edge of a box at `side` takes with its border and its
/// corners.
fn endRoomOf(look: Tape.Paint, side: logical.Side) f32 {
    const width = switch (side) {
        inline else => |name| @field(look.border_widths, @tagName(name)),
    };
    return width + scene_fragments.radiusAt(look.radius, side);
}

/// Whether an element of `tape` with a decor is an inline box that lines
/// cut or end before, which `paint` draws in runs of its own.
pub noinline fn hasBroken(tape: *const Tape) bool {
    const scratch = tape.paragraphScratch() orelse return false;
    for (scratch.kept.items[0..scratch.declared.items.len]) |*kept| {
        if (kept.lines.blocks.items.len != 0) break;
        const count = kept.lines.fragments.items.len;
        if (count == 0) continue;
        const lines = kept.lines.lines.items;
        const is_cut = lines.len > 1 or kept.shaped.levels.items.len != 0;
        if ((is_cut and count > 1) or lines[lines.len - 1].end < kept.shaped.glyphs.items.len) break;
    } else return false;
    for (tape.decors.items) |*decor| {
        if (iterate(tape, decor.node, 1) != null) return true;
        if (decor.effect.images) |images| if (images.hasMask() and iterateMask(tape, decor.node, 1) != null) return true;
    }
    return false;
}

/// Paints the decor of element `n`, the box whose fragments `it` gives, by
/// `painter.paint` with the element's rectangle at each piece in turn, in a
/// run that shows the piece's band. Without `has_runs`, `segment` takes no
/// run, and each fragment paints as a box of its own with the edges that
/// `Piece.slice` leaves it. The looks that the pieces add to
/// `Segment.effect_looks` follow one another. Leaves room for the elements
/// after `n`, and returns a rectangle that holds what the pieces draw, or
/// null.
pub fn paint(gpa: Allocator, tape: *Tape, segment: *Segment, n: u32, given: Iterator, has_runs: bool, painter: anytype) !?Rect {
    var it = given;
    const rect = &tape.nodes.items(.rect)[n];
    const look = &tape.nodes.items(.paint)[n];
    const padding = &tape.nodes.items(.layout)[n].padding;
    const first, const whole_look, const insets = .{ rect.*, look.*, padding.* };
    defer rect.*, look.*, padding.* = .{ first, whole_look, insets };
    // For the two records that a decor appends with no look at the room.
    const room = 2 + tape.nodes.len - n + tape.decors.items.len;
    var drawn: ?Rect = null;
    var last_look: ?usize = null;
    while (it.next()) |piece| {
        rect.* = if (has_runs) piece.whole else piece.rect;
        if (!has_runs) {
            look.* = piece.slice(whole_look);
            padding.* = insets;
            if (!piece.has_left) clearSide(padding, scene_fragments.sideOf(piece.lines.mode, .left));
            if (!piece.has_right) clearSide(padding, scene_fragments.sideOf(piece.lines.mode, .right));
        }
        try segment.records.ensureUnusedCapacity(gpa, room);
        const looks = segment.effect_looks.items.len;
        const run = segment.clips.items.len;
        if (has_runs) try openBand(gpa, segment, piece.band);
        const painted: ?Rect = try painter.paint();
        if (has_runs) closeBand(segment, run);
        if (segment.effect_looks.items.len > looks) {
            segment.effect_looks.items[looks].piece = rect.*;
            if (last_look) |last| segment.effect_looks.items[last].is_followed = true;
            last_look = looks;
        }
        const shown = if (has_runs) scene.intersect(painted orelse continue, piece.band) else painted orelse continue;
        drawn = if (drawn) |inside| scene.hull(inside, shown) else shown;
    }
    return drawn;
}

fn clearSide(edges: *geometry.Edges, side: logical.Side) void {
    switch (side) {
        inline else => |name| @field(edges, @tagName(name)) = 0,
    }
}

/// Opens a run of `segment` that shows what it holds inside `band`.
pub fn openBand(gpa: Allocator, segment: *Segment, band: Rect) Allocator.Error!void {
    try segment.clips.ensureUnusedCapacity(gpa, 1);
    try segment.stacking.sources.ensureUnusedCapacity(gpa, 1);
    scene.openRun(segment, .{}, band);
    segment.stacking.sources.appendAssumeCapacity(position.none);
}

pub fn closeBand(segment: *Segment, run: usize) void {
    const opened = &segment.clips.items[run];
    opened.end = @intCast(segment.records.items.len);
    opened.end_child = @intCast(segment.children.items.len);
    opened.end_clip = @intCast(segment.clips.items.len);
}
