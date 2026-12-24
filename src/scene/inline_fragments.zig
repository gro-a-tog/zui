//! The parts of an inline box that lines cut and that paints more than its
//! color and its border: css-break-3 §5.4 draws such a box whole, as if its
//! fragments stood one after another on a single line, and shows of it on
//! each line the part that the line cuts. A box that `box-decoration-break`
//! clones paints each fragment as a whole box.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bidi = @import("../text/bidi.zig");
const geometry = @import("../geometry.zig");
const inline_layout = @import("../layout/inline.zig");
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
    /// Whether it has the left and the right edge of the box.
    has_left: bool,
    has_right: bool,

    /// `look`, the box's, with no border and no round corners at an edge
    /// where a line cut the fragment.
    pub fn slice(piece: Piece, look: Tape.Paint) Tape.Paint {
        var cut = look;
        if (!piece.has_left) {
            cut.border_widths.left = 0;
            cut.radius.top_left = 0;
            cut.radius.bottom_left = 0;
        }
        if (!piece.has_right) {
            cut.border_widths.right = 0;
            cut.radius.top_right = 0;
            cut.radius.bottom_right = 0;
        }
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
    /// The corner of the paragraph's content box.
    origin: geometry.Point,
    scale: f32,
    /// The length of the whole box, and how much of it is passed.
    length: f32,
    passed: f32 = 0,
    /// The room of an edge that no fragment has, since the lines end before
    /// the box does.
    hidden: f32,
    index: usize = 0,
    is_cloned: bool,

    pub fn next(it: *Iterator) ?Piece {
        const fragments = &it.fragments;
        const all = fragments.all;
        while (it.index < all.len and all[it.index].box != fragments.box) it.index += 1;
        if (it.index == all.len) return null;
        const fragment = &all[it.index];
        const rect = it.rectOf(it.index);
        it.index += 1;
        defer it.passed += rect.w;
        const is_reversed = fragments.direction == .right_to_left;
        // A cloned fragment is a box of its own, which the string of
        // `text-overflow` may cut.
        const is_cut = !(fragment.has_left and fragment.has_right);
        const passed, const length = if (!it.is_cloned)
            .{ it.passed, it.length + if (fragments.is_open) it.hidden else 0 }
        else
            .{ 0, rect.w + if (is_cut) it.hidden else 0 };
        // How much of the whole box stands on the fragment's left.
        const past = if (is_reversed) length - passed - rect.w else passed;
        const before: f32 = if (fragment.has_left) far else 0;
        const after: f32 = if (fragment.has_right) far else 0;
        return .{
            .whole = .{ .x = rect.x - past, .y = rect.y, .w = length, .h = rect.h },
            .band = .{ .x = rect.x - before, .y = rect.y - far, .w = before + rect.w + after, .h = far + rect.h + far },
            .rect = rect,
            .has_left = fragment.has_left,
            .has_right = fragment.has_right,
        };
    }

    fn rectOf(it: *const Iterator, index: usize) Rect {
        return inline_layout.Fragments.rectOf(it.fragments.all[index], it.origin, it.fragments.at, it.scale);
    }
};

/// The fragments of element `n` of `tape`, at `scale`, or null when it is
/// no inline box that lines cut or end before.
pub noinline fn iterate(tape: *const Tape, n: u32, scale: f32) ?Iterator {
    const scratch = tape.paragraphScratch() orelse return null;
    if (tape.nodes.items(.kind)[n] != .box) return null;
    const fragments = scratch.fragmentsOf(tape, n) orelse return null;
    if (fragments.count() < 2 and !fragments.is_open) return null;
    const box = tape.nodes.items(.rect)[fragments.paragraph];
    const padding = tape.nodes.items(.layout)[fragments.paragraph].padding;
    var it: Iterator = .{
        .fragments = fragments,
        .origin = .{ .x = box.x + padding.left, .y = box.y + padding.top },
        .scale = scale,
        .length = 0,
        .hidden = endRoomOf(tape.nodes.items(.paint)[n], fragments.direction),
        .is_cloned = fragments.lines.isCloned(fragments.box),
    };
    for (fragments.all, 0..) |fragment, i| {
        if (fragment.box == fragments.box) it.length += it.rectOf(i).w;
    }
    return it;
}

/// The room that the end edge of a box takes with its border and its corners.
fn endRoomOf(look: Tape.Paint, direction: bidi.Direction) f32 {
    return switch (direction) {
        .left_to_right => look.border_widths.right + @max(look.radius.top_right, look.radius.bottom_right),
        .right_to_left => look.border_widths.left + @max(look.radius.top_left, look.radius.bottom_left),
    };
}

/// Whether an element of `tape` with a decor is an inline box that lines
/// cut or end before, which `paint` draws in runs of its own.
pub noinline fn hasBroken(tape: *const Tape) bool {
    const scratch = tape.paragraphScratch() orelse return false;
    for (scratch.kept.items[0..scratch.declared.items.len]) |*kept| {
        const count = kept.lines.fragments.items.len;
        if (count == 0) continue;
        const lines = kept.lines.lines.items;
        const is_cut = lines.len > 1 or kept.shaped.levels.items.len != 0;
        if ((is_cut and count > 1) or lines[lines.len - 1].end < kept.shaped.glyphs.items.len) break;
    } else return false;
    for (tape.decors.items) |*decor| if (iterate(tape, decor.node, 1) != null) return true;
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
            if (!piece.has_left) padding.left = 0;
            padding.right = if (piece.has_right) insets.right else 0;
        }
        // Not `ensureUnusedCapacity`, for the reason `scene.paintInlineText`
        // gives.
        try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + room);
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
