//! gpui's debug mode for zui: every element of a window outlined after the
//! frame, colored by how it lays out what it holds, and the element a
//! person points at or picked filled over.
//!
//! The outlines are records that `Session` draws over the window's scene,
//! read from the last layout as `inspect.rectOf` reads it. Each is cut as
//! its element is: by the window, and by each scroll container or clipping
//! box around the element, and around the slots of the views it is mounted
//! in, that applies to it. The records go into a list the caller keeps, a
//! run of them for each cut in another, and both keep their capacity, as
//! the unmanaged list of std/array_list.zig does. Nothing here runs while
//! no inspector looks, so outlines cost a window nothing when they are off.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const css_tree = @import("../css/tree.zig");
const inspect = @import("../inspect.zig");
const position = @import("../layout/position.zig");
const Core = @import("../Window.zig");
const Color = geometry.Color;
const Rect = geometry.Rect;

/// How an element lays out what it holds, which picks its outline's color.
pub const Mode = enum {
    /// A flex container whose children go across.
    row,
    /// A flex container whose children go down, zui's default.
    column,
    /// A grid container.
    grid,
    /// A block, inline or table container, which CSS's flow lays out.
    flow,
    text,
    /// An icon, a picture or a path.
    leaf,
    /// The slot of a mounted view.
    view,

    /// The color of the outline, one for each mode, as gpui's debug mode
    /// gives each kind of box its own.
    pub fn color(mode: Mode) Color {
        return switch (mode) {
            .row => .rgb(0x3b82f6),
            .column => .rgb(0x06b6d4),
            .grid => .rgb(0xf97316),
            .flow => .rgb(0xa855f7),
            .text => .rgb(0x22c55e),
            .leaf => .rgb(0xeab308),
            .view => .rgb(0xec4899),
        };
    }
};

/// A run of records that one clip cuts, which `Session.push` draws with
/// one placement, as `scene.DrawItem` draws a run of a segment's records.
pub const Cut = struct {
    /// One past the run's last record.
    end: u32,
    /// Nothing of the run draws outside this, in window coordinates.
    clip: Rect,
};

/// How element `n` of `tape` lays out what it holds.
pub fn modeOf(tape: *const Tape, n: u32) Mode {
    const nodes = tape.nodes.slice();
    switch (nodes.items(.kind)[n]) {
        .text => return .text,
        .icon => return .leaf,
        .slot => return .view,
        .box => {},
    }
    if (findNode(Tape.Grid, tape.grids.items, n)) |found| {
        if (tape.grids.items[found].template != null) return .grid;
    }
    if (findNode(Tape.RareLayout, tape.rare_layouts.items, n)) |found| switch (tape.rare_layouts.items[found].display) {
        .flex, .inline_flex => {},
        else => return .flow,
    };
    return switch (nodes.items(.layout)[n].direction) {
        .row => .row,
        .column => .column,
    };
}

/// The record of `T`, a list sorted by element as the tape declares them,
/// for element `n`, or null.
pub fn findNode(comptime T: type, records: []const T, n: u32) ?usize {
    return std.sort.binarySearch(T, records, n, struct {
        fn order(node: u32, record: T) std.math.Order {
            return std.math.order(node, record.node);
        }
    }.order);
}

/// Appends to `records` an outline of every element of every view `core`
/// holds, in window coordinates, in the order the bodies declared them,
/// and to `cuts` the runs of them that each clip cuts. An element that its
/// clips cut away entirely gets none.
pub fn appendAll(gpa: Allocator, core: *const Core, records: *std.ArrayList(scene.Record), cuts: *std.ArrayList(Cut)) Allocator.Error!void {
    const views = core.views.slice();
    for (0..views.len) |i| {
        const index: u32 = @intCast(i);
        if (core.by_key.get(views.items(.key)[index]) != index) continue;
        const tape = &views.items(.tape)[index];
        try records.ensureUnusedCapacity(gpa, tape.nodes.len);
        var clipper: Clipper = .init(core, index);
        for (0..tape.nodes.len) |n| {
            const element: css_tree.Element = .{ .view = index, .node = @intCast(n) };
            const rect = inspect.rectOf(core, element);
            if (rect.w <= 0 and rect.h <= 0) continue;
            const clip = clipper.of(element.node);
            if (isApart(rect, clip)) continue;
            records.appendAssumeCapacity(outline(rect, modeOf(tape, element.node).color(), 1));
            try appendCut(gpa, cuts, @intCast(records.items.len), clip);
        }
    }
}

/// Appends to `records` the fill and the outline that mark `element`, as a
/// browser's tools mark the element under the pointer, and to `cuts` the
/// clip that cuts it.
pub fn appendMark(gpa: Allocator, core: *const Core, element: css_tree.Element, color: Color, records: *std.ArrayList(scene.Record), cuts: *std.ArrayList(Cut)) Allocator.Error!void {
    const rect = inspect.rectOf(core, element);
    var fill = color;
    fill.a = 0x40;
    try records.append(gpa, .quad(.{ .rect = rect, .background = fill, .border_color = color, .border_widths = .all(2) }));
    try appendCut(gpa, cuts, @intCast(records.items.len), clipOf(core, element));
}

/// What cuts `element` where the window draws it, in window coordinates:
/// the window, each clip around the element that applies to it, and each
/// around the slots of the views it is mounted in, as `scene.compose` cuts
/// the element's records.
pub fn clipOf(core: *const Core, element: css_tree.Element) Rect {
    var clipper: Clipper = .init(core, element.view);
    return clipper.of(element.node);
}

/// Ends the last run of `cuts` at `end` when `clip` cuts it too, and
/// starts a run that `clip` cuts otherwise.
fn appendCut(gpa: Allocator, cuts: *std.ArrayList(Cut), end: u32, clip: Rect) Allocator.Error!void {
    if (cuts.items.len != 0) {
        const last = &cuts.items[cuts.items.len - 1];
        if (std.meta.eql(last.clip, clip)) {
            last.end = end;
            return;
        }
    }
    try cuts.append(gpa, .{ .end = end, .clip = clip });
}

/// What cuts the elements of one view, which keeps its last answer, as
/// `Reacher` of src/hit.zig keeps its own: siblings mostly stand in the
/// same clips, as the rows of a list do.
const Clipper = struct {
    core: *const Core,
    view: u32,
    /// What cuts the whole view: the window, and the clips around its slot
    /// in the views above.
    outer: Rect,
    /// The innermost clip of the last answer, in a tape that positions
    /// no element, or null before the first.
    innermost: ?u32 = null,
    clip: Rect = .{},

    fn init(core: *const Core, index: u32) Clipper {
        return .{ .core = core, .view = index, .outer = viewClip(core, index) };
    }

    fn of(clipper: *Clipper, node: u32) Rect {
        const tape = &clipper.core.views.items(.tape)[clipper.view];
        if (tape.clips.items.len == 0) return clipper.outer;
        if (tape.positionScratch()) |scratch| {
            if (scratch.records.items.len != 0) return clipper.applying(scratch, tape, node);
        }
        const innermost = tape.clipAround(node);
        if (clipper.innermost == innermost) return clipper.clip;
        var clip = clipper.outer;
        var at = innermost;
        while (at != Tape.Clip.none) : (at = tape.clips.items[at].parent) clip = scene.intersect(clip, clipper.placed(tape, at));
        clipper.innermost = innermost;
        clipper.clip = clip;
        return clip;
    }

    /// `of` in a tape that positions an element, where only the clips that
    /// `position.Applying` finds apply to it, as they move it.
    fn applying(clipper: *const Clipper, scratch: *const position.Scratch, tape: *const Tape, node: u32) Rect {
        var clip = clipper.outer;
        var walk: position.Applying = .init(scratch, tape, node);
        while (walk.next()) |outer| {
            if (!outer.applies) continue;
            const at = tape.clipOf(outer.node) orelse continue;
            clip = scene.intersect(clip, clipper.placed(tape, @intCast(at)));
        }
        return clip;
    }

    /// Clip `at` of `tape` in window coordinates: its rectangle, moved as
    /// its own element is.
    fn placed(clipper: *const Clipper, tape: *const Tape, at: u32) Rect {
        const clip = tape.clips.items[at];
        const box = tape.nodes.items(.rect)[clip.node];
        const shown = inspect.rectOf(clipper.core, .{ .view = clipper.view, .node = clip.node });
        return .{ .x = clip.rect.x + shown.x - box.x, .y = clip.rect.y + shown.y - box.y, .w = clip.rect.w, .h = clip.rect.h };
    }
};

/// What cuts the view in row `index`: the window for the root, and what
/// cuts its slot for any other.
fn viewClip(core: *const Core, index: u32) Rect {
    if (index == Core.root) return .{ .w = core.scene.viewport.w, .h = core.scene.viewport.h };
    const views = core.views.slice();
    return clipOf(core, .{ .view = views.items(.parent)[index], .node = views.items(.slot)[index] });
}

/// Whether `rect` lies wholly outside `clip`. One that only touches its
/// edge, as an element of no width does, does not.
fn isApart(rect: Rect, clip: Rect) bool {
    if (clip.w <= 0 or clip.h <= 0) return true;
    return rect.x > clip.x + clip.w or rect.x + rect.w < clip.x or
        rect.y > clip.y + clip.h or rect.y + rect.h < clip.y;
}

/// A quad that draws only its border, `width` wide, inside `rect`.
fn outline(rect: Rect, color: Color, width: f32) scene.Record {
    return .quad(.{ .rect = rect, .border_color = color, .border_widths = .all(width) });
}
