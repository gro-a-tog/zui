//! Box layout over one view's tape, by CSS Flexible Box Layout Level 1, in
//! four linear passes in Clay's order: widths up, widths and x down, heights
//! up, heights and y down, so a leaf that wraps has its width before its
//! height. Unlike CSS, a box does not shrink and aligns to the start by
//! default, and alignment is always safe.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const trace = @import("trace.zig");
const Ui = @import("Ui.zig");
const block = @import("layout/block.zig");
const block_item = @import("layout/block_item.zig");
const css_columns = @import("layout/columns.zig");
const css_float = @import("layout/float.zig");
const css_alignment = @import("layout/alignment.zig");
const css_baseline = @import("layout/baseline.zig");
const css_fragments = @import("layout/fragments.zig");
const css_flow = @import("layout/flow.zig");
const css_flows = @import("layout/flows.zig");
const css_grid = @import("layout/grid.zig");
const css_grid_area = @import("layout/grid_area.zig");
const css_grid_lanes = @import("layout/grid_lanes.zig");
const css_position = @import("layout/position.zig");
const css_ratio = @import("layout/ratio.zig");
const css_regions = @import("layout/regions.zig");
const css_table = @import("layout/table.zig");
const scroll_origin = @import("layout/scroll_origin.zig");
const inline_layout = @import("layout/inline.zig");
const line_balance = @import("layout/line_balance.zig");
const leaf_callback = @import("layout/leaf_callback.zig");
const Extreme = inline_layout.Extreme;
const phantom = @import("layout/phantom.zig");
const ruby = @import("layout/ruby.zig");
const margin_trim = @import("layout/margin_trim.zig");
const wrap = @import("text/wrap.zig");
const LineCache = @import("text/LineCache.zig");

/// What a tape is laid out in.
pub const Space = struct {
    /// What a root that grows takes, and what a root's percent is a fraction
    /// of, in logical pixels. An infinite length is an axis with no bound,
    /// where such a root fits its content.
    width: f32,
    height: f32,
    /// Device pixels for each logical pixel. Every edge lands on one.
    scale: f32 = 1,
    /// Where the corner of the space stands, less than a device pixel from
    /// one, from which every edge and every glyph rounds.
    corner: geometry.Point = .{},
};

/// Writes the `rect` of every element of `tape` and returns the root's size
/// with its margins.
///
/// `leafSize` sizes a leaf, which is a slot or a text. A leaf whose width is
/// `fit` or a percent is asked for its content size, with a null `width`.
/// Every leaf is then asked once more, when its width is final, with the
/// width of its content box, and only the height of that answer is read. A
/// text whose least width a row with too little room needs is asked with a
/// width of 0, and only the width is read. A leaf inside a column that wraps
/// is asked again once its line gives it a new width. When `leafSize` fails
/// with one of `Error`, the rectangles are left half written.
///
/// A `context` with a `baseline` method, as std's hash map contexts have
/// `hash` and `eql`, tells where a leaf's baselines lie when an element
/// aligns by them: `fn baseline(context, node: Tape.Node, width: f32)
/// ?Baselines`, with the width of the leaf's content box, once the leaf
/// was sized at it. A leaf of a context without one, and a leaf it answers
/// null for, has its baseline at its bottom edge.
///
/// A `context` with a `leastWidth` method, `fn leastWidth(context, node:
/// Tape.Node) Error!?f32`, tells the least width the content of a slot can
/// take, which a slot that fits its content is asked for where it has less
/// room than that content. A slot it answers null for, or of a context
/// without one, keeps its content's width.
///
/// A `context` with a `corner` method, `fn corner(context, node:
/// Tape.Node) *LineCache.Corner`, hears for each text how far its
/// corner stood from the device pixel its edges went on, so that paint
/// rounds its glyphs from there as WebKit does. One that also has a
/// `corners` method, `fn corners(context) Error![]LineCache.Corner`, keeps
/// them in a column with a place for each node of the tape it lays out,
/// which layout asks for once and writes for every leaf of a tape that
/// has texts, so that a text pays for a store and a tape with no text for
/// nothing. A context that wraps another has `corner` alone, and layout
/// asks it for each leaf of kind `text`, once it has asked the context it
/// wraps for its column, so that every corner has its place.
pub fn run(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "layout view" });
    defer zone.end();
    return runWith(true, Error, tape, space, context, leafSize);
}

/// Where a leaf's first and last baselines lie below the top of its content
/// box, in logical pixels, as css-align-3 §9.1 takes a box's first and last
/// baseline sets from its first and last line boxes.
pub const Baselines = struct {
    first: f32,
    last: f32,
    /// How far apart its rows are, for a text that cuts every row at one
    /// line height, or 0 where it says nothing of them.
    row_height: f32 = 0,
};

/// What `context` answers for the baselines of leaf `node` with a content
/// box `width` wide, or null when it has no `baseline` method, so that a
/// context that wraps another hands the question on as `run` asks it.
pub fn leafBaselines(context: anytype, node: Tape.Node, width: f32) ?Baselines {
    if (comptime !std.meta.hasMethod(@TypeOf(context), "baseline")) return null;
    return context.baseline(node, width);
}

/// What `context` answers for the least width of the content of slot `node`,
/// or null when it has no `leastWidth` method, so that a context that wraps
/// another hands the question on as `run` asks it.
pub fn slotLeastWidth(comptime Error: type, context: anytype, node: Tape.Node) Error!?f32 {
    if (comptime !std.meta.hasMethod(@TypeOf(context), "leastWidth")) return null;
    return context.leastWidth(node);
}

/// Whether `room` holds a view that is `taken` wide on device pixels, where the
/// slot that the view sized may have lost up to a pixel to its own edges.
pub fn hasRoom(taken: f32, room: f32, scale: f32) bool {
    // A pixel is often the exact difference, and rounding puts it on either side.
    return (taken - room) * scale < 1 + (1.0 / 64.0);
}

/// Whether `Context` keeps the corners of texts, as `run` says a context
/// with a `corner` method does.
pub fn keepsCorners(comptime Context: type) bool {
    return std.meta.hasMethod(Context, "corner");
}

/// Where `context` keeps the corner of text `node`, which a context that
/// wraps another hands on as `run` asks it. Asserts that it keeps corners.
pub fn leafCorner(context: anytype, node: Tape.Node) *LineCache.Corner {
    comptime assert(keepsCorners(@TypeOf(context)));
    return context.corner(node);
}

/// Whether passes tell a context of type `Context` how wide each text is
/// before its edges move to device pixels, by its method `keepWidth`: one
/// that declares `keeps_widths` as true. Null where `isKeepingWidths` tells it
/// of each context of the type.
pub fn keepsWidths(comptime Context: type) ?bool {
    return switch (@typeInfo(Context)) {
        .@"struct", .@"union" => if (@hasDecl(Context, "keeps_widths")) Context.keeps_widths else false,
        else => false,
    };
}

/// `keepsWidths` of `context`.
pub inline fn isKeepingWidths(context: anytype) bool {
    return (comptime keepsWidths(@TypeOf(context))) orelse context.isKeepingWidths();
}

/// Whether passes tell a context of type `Context` where each element stands
/// along each axis before its edges move to device pixels, by its method `keepRect`:
/// one that declares `keeps_rects` as true. Null where `isKeepingRects` tells
/// it of each context of the type.
pub fn keepsRects(comptime Context: type) ?bool {
    return switch (@typeInfo(Context)) {
        .@"struct", .@"union" => if (@hasDecl(Context, "keeps_rects")) Context.keeps_rects else false,
        else => false,
    };
}

/// `keepsRects` of `context`.
pub inline fn isKeepingRects(context: anytype) bool {
    return (comptime keepsRects(@TypeOf(context))) orelse context.isKeepingRects();
}

/// Asks `context` for its column of corners, where it keeps one and `tape`
/// has texts, before a layout whose passes run on copies of the tape and
/// ask a context that wraps this one for a corner at a time.
fn prepareCorners(comptime Error: type, tape: *const Tape, context: anytype) Error!void {
    if (comptime Corners.of(@TypeOf(context)) != .column) return;
    if (tape.texts.items.len != 0) _ = try context.corners();
}

/// How the passes of a tape keep the corners of its texts.
const Corners = enum {
    /// They keep none: the context takes none, or the tape has no text.
    none,
    /// They write each leaf's into the context's column.
    column,
    /// They ask the context where each text's goes.
    asked,

    /// How passes with a context of type `Context` keep them for a tape
    /// that has texts.
    fn of(comptime Context: type) Corners {
        if (!keepsCorners(Context)) return .none;
        return if (std.meta.hasMethod(Context, "corners")) .column else .asked;
    }
};

/// Where the first and last baselines of `tape` lie below the top of the
/// space it was last laid out in, as the slot that mounts its view takes
/// them, or null for a tape with no element. They are found as a pass
/// finds those of a box in a row: a block container's from the first or
/// the last child in flow that has one, and any other box's from its first
/// or last child, down to a leaf, whose baselines `context` tells as `run`
/// asks it. A box with neither has its baseline at its bottom edge.
pub fn laidOutBaselines(tape: *const Tape, context: anytype) ?Baselines {
    if (tape.nodes.len == 0) return null;
    return .{ .first = edgeBaseline(tape, context, 0, true), .last = edgeBaseline(tape, context, 0, false) };
}

/// `laidOutBaselines`, or null where the first element holds no baseline of its
/// own.
pub fn heldBaselines(tape: *const Tape, context: anytype) ?Baselines {
    return .{
        .first = heldEdgeBaseline(tape, context, 0, true) orelse return null,
        .last = heldEdgeBaseline(tape, context, 0, false) orelse return null,
    };
}

/// The first baseline of element `n` of laid-out `tape`, or its last where
/// `is_first` is false, as `Pass.ascentOf` and `Pass.descentOf` find it
/// before the element has a place.
fn edgeBaseline(tape: *const Tape, context: anytype, n: u32, comptime is_first: bool) f32 {
    return heldEdgeBaseline(tape, context, n, is_first) orelse {
        const rect = tape.nodes.items(.rect)[n];
        return rect.y + underEdge(edgeLines(tape.linesOf(n), tape.linesOf(tape.nodes.items(.parent)[n])), rect.h);
    };
}

/// `edgeBaseline`, or null where the element holds none.
fn heldEdgeBaseline(tape: *const Tape, context: anytype, n: u32, comptime is_first: bool) ?f32 {
    const nodes = tape.nodes.slice();
    if (nodes.items(.kind)[n] != .box or nodes.items(.end)[n] == n + 1) return leafEdgeBaseline(tape, context, n, is_first);
    if (laidOutRecord(tape, n).contain.layout or runsAcross(tape, n)) return null;
    if (isLaidOutBlock(tape, n)) return blockEdgeBaseline(tape, context, n, is_first);
    if (laidOutRecord(tape, n).display.isTable()) if (tableEdgeBaseline(tape, context, n, is_first)) |baseline| return baseline;
    const item = css_baseline.edgeItem(tape, nodes.items(.rect), 0, n, is_first) orelse return null;
    return heldInside(tape, n, if (item.takes_first) edgeBaseline(tape, context, item.node, true) else edgeBaseline(tape, context, item.node, false));
}

/// The baseline of the first row of laid-out table `n` of `tape`, or of its last,
/// as `Pass.tableBaseline` finds it, or null where it has no cell.
noinline fn tableEdgeBaseline(tape: *const Tape, context: anytype, n: u32, comptime is_first: bool) ?f32 {
    var cells: css_baseline.EdgeRow = .init(tape, tape.nodes.items(.rect), &.{}, 0, n, is_first);
    while (cells.nextAligned()) |cell| return heldEdgeBaseline(tape, context, cell, true) orelse cells.contentBottom(cell) orelse continue;
    return cells.contentEdge();
}

/// How far below the top of a box `height` high the baseline lies that its
/// border box gives it, with `lines` in it: at the line-under edge, or halfway
/// on a central baseline (css-align-3 §9.1).
fn underEdge(lines: Tape.RareLayout.Marks.Lines, height: f32) f32 {
    if (lines.isCentral()) return height / 2;
    return if (lines.mode().hasFlippedLines()) 0 else height;
}

/// The lines whose baseline the border box of an element gives, with `own` in it
/// and `around` around it: those around it where its own run across them.
fn edgeLines(own: Tape.RareLayout.Marks.Lines, around: Tape.RareLayout.Marks.Lines) Tape.RareLayout.Marks.Lines {
    return if (own.mode().isOrthogonal(around.mode())) around else own;
}

/// Whether element `n` of laid-out `tape` is a box whose lines run across those
/// of the first element, which take no baseline from them.
fn runsAcross(tape: *const Tape, n: u32) bool {
    const scratch = tape.layout_scratch orelse return false;
    return css_flows.hasRegions(scratch) and tape.nodes.items(.kind)[n] == .box and tape.modeOf(n).isOrthogonal(tape.modeOf(0));
}

/// Whether the blocks of an element of `mode` start at the high end of `axis`,
/// along which they follow each other in the flow of `frame`.
fn startsHigh(mode: style.WritingMode, comptime axis: Axis, frame: style.WritingMode) bool {
    return mode != frame and css_flows.isReversed(mode, false, frame)[@backingInt(axis)];
}

/// `baseline`, which element `n` of laid-out `tape` takes from what it holds,
/// or the border edge it lies past where the element is a scroll container.
fn heldInside(tape: *const Tape, n: u32, baseline: f32) f32 {
    if (!css_baseline.isScroller(tape, n)) return baseline;
    const rect = tape.nodes.items(.rect)[n];
    return std.math.clamp(baseline, rect.y, rect.y + rect.h);
}

/// The first baseline of block container `n` of laid-out `tape`, or its
/// last, as `Pass.blockBaseline` finds it: that of the first or last child
/// in flow that has one, or null when none has. The lines of a paragraph give
/// its own, and not the runs that stand in them.
fn blockEdgeBaseline(tape: *const Tape, context: anytype, n: u32, comptime is_first: bool) ?f32 {
    if (css_position.isParagraphBox(tape, n)) return heldInside(tape, n, leafEdgeBaseline(tape, context, n + 1, is_first) orelse return null);
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    var found: ?f32 = null;
    var children: css_baseline.Children = .declared(tape, n);
    while (children.next()) |c| {
        const record = laidOutRecord(tape, c);
        if (record.float != .none or record.contain.layout or runsAcross(tape, c)) continue;
        const own = if (kinds[c] != .box)
            leafEdgeBaseline(tape, context, c, is_first)
        else if (ends[c] == c + 1)
            null
        else if (isLaidOutBlock(tape, c))
            blockEdgeBaseline(tape, context, c, is_first)
        else
            edgeBaseline(tape, context, c, is_first);
        found = own orelse continue;
        if (is_first) break;
    }
    return heldInside(tape, n, found orelse return null);
}

/// What `context` says of the first or last baseline of leaf `n` of
/// laid-out `tape`, below the top of the space, or null when it says
/// nothing of it.
fn leafEdgeBaseline(tape: *const Tape, context: anytype, n: u32, comptime is_first: bool) ?f32 {
    const nodes = tape.nodes.slice();
    const kind = nodes.items(.kind)[n];
    if (kind != .text and kind != .slot) return null;
    const rect = nodes.items(.rect)[n];
    const padding = nodes.items(.layout)[n].padding;
    const found = leafBaselines(context, @fromBackingInt(n), @max(rect.w - padding.left - padding.right, 0)) orelse return null;
    return rect.y + padding.top + if (is_first) found.first else found.last;
}

/// Whether element `n` of laid-out `tape` lays out its children as blocks,
/// as `Columns.isBlock` asks it of a tape being laid out.
fn isLaidOutBlock(tape: *const Tape, n: u32) bool {
    const display = laidOutRecord(tape, n).display;
    if (!display.isBlockOrPart() and !(n == 0 and display == .contents)) return false;
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) orelse return true;
    return tape.grids.items[found].template == null;
}

/// The rare layout record of element `n` of `tape`, or the default one,
/// which lays out as none.
fn laidOutRecord(tape: *const Tape, n: u32) *const Tape.RareLayout {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return &default_rare_layout;
    return &tape.rare_layouts.items[found];
}

fn orderRareLayout(node: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
}

/// The margin box of a float, as a text cut around floats is handed them.
pub const FloatArea = css_float.Area;

/// What `context` answers for the size of leaf `node` with a content box
/// `width` wide, with each of its rows cut in the room that the floats of
/// `around` leave beside it, from the corner of the content box in device
/// pixels. Null when the context has no `sizeAround` method, as `leafSize`
/// alone does not cut so, or cuts the leaf at one width.
pub fn leafSizeAround(comptime Error: type, context: anytype, node: Tape.Node, width: f32, around: []const FloatArea) Error!?geometry.Size {
    if (comptime !std.meta.hasMethod(@TypeOf(context), "sizeAround")) return null;
    return context.sizeAround(node, width, around);
}

/// Whether leaf `node` is a text that aligns its rows itself in the width it
/// is given, as a paragraph does its lines. False when the context has no
/// `alignsRows` method.
pub fn leafAlignsRows(context: anytype, node: Tape.Node) bool {
    if (comptime !std.meta.hasMethod(@TypeOf(context), "alignsRows")) return false;
    return context.alignsRows(node);
}

/// `run` for a tape some of whose slots stand in for what they mount, as
/// `leaf_callback.StandIn` sizes them.
pub fn runStandingIn(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    // A slot has a corner here too, on a tape with no text.
    if (comptime Corners.of(@TypeOf(context)) == .column) _ = try context.corners();
    const Outer = leaf_callback.Outer(Error, @TypeOf(context), leafSize);
    const own: leaf_callback.StandIn(Error, Outer) = .{ .context = context };
    return run(Error, tape, space, Outer.Around.hold(&own), Outer.Around.size);
}

/// `run` with every element in flow where it stands, its position aside,
/// which `position.run` lays out the parts of a tape with.
pub fn runInFlow(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    return runWith(false, Error, tape, space, context, leafSize);
}

inline fn runWith(
    comptime positioned: bool,
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    assert(space.scale > 0);
    // A tape with a flexbox, a grid or a positioned element has scratch and
    // lays out by passes that look for them. Any other tape pays one test here
    // and runs passes that never look.
    if (tape.layout_scratch) |scratch| {
        if (comptime leaf_callback.isNested(@TypeOf(context))) if (css_flows.hasRegions(scratch)) return runRegions(positioned, Error, tape, space, context, leafSize);
        // Grids and columns share a test, so that the others pay for one.
        if ((tape.grids.items.len | @backingInt(scratch.columns_use)) != 0) {
            @branchHint(.unlikely);
            if (positioned and scratch.columns_use == .declared and tape.rare_layouts.items.len != 0) return @call(.never_inline, runColumns, .{ Error, tape, space, context, leafSize });
            if (tape.declaredParagraphs().len != 0) return runLines(positioned, Error, tape, space, context, leafSize);
            if (positioned and tape.hasPositions()) return @call(.never_inline, runPositioned, .{ Error, tape, space, context, leafSize });
            if (isGridded(tape)) return runScratch(positioned, true, Error, tape, space, context, leafSize);
        }
        if (tape.declaredParagraphs().len != 0) {
            @branchHint(.unlikely);
            return runLines(positioned, Error, tape, space, context, leafSize);
        }
        if (positioned and tape.hasPositions()) {
            @branchHint(.unlikely);
            return @call(.never_inline, runPositioned, .{ Error, tape, space, context, leafSize });
        }
        if (tape.rare_layouts.items.len != 0) {
            @branchHint(.unlikely);
            return runScratch(positioned, false, Error, tape, space, context, leafSize);
        }
    }
    // A tape with no text keeps no corner, and runs passes that never look
    // for one. A part that `position.run` lays out has no texts of its own
    // and keeps the corners of those of its tape.
    const corners = comptime Corners.of(@TypeOf(context));
    // Whoever calls `run` in line gets the passes in line too.
    const modifier: std.lang.CallModifier = if (positioned and corners != .asked) .always_inline else .auto;
    switch (corners) {
        .none => {},
        .column => if (tape.texts.items.len != 0) return @call(modifier, runAs, .{ false, false, .column, Error, tape, space, context, leafSize }),
        .asked => return @call(modifier, runAs, .{ false, false, .asked, Error, tape, space, context, leafSize }),
    }
    return @call(modifier, runAs, .{ false, false, .none, Error, tape, space, context, leafSize });
}

/// The writing mode by which the tape that keeps `scratch` lays out.
fn frameOf(scratch: *const Tape.LayoutScratch) style.WritingMode {
    const flows = scratch.flows orelse return .horizontal_tb;
    return flows.frame;
}

/// `run` for a tape with a box of another writing mode than the one around it.
fn runRegions(
    comptime positioned: bool,
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const scratch = tape.layout_scratch.?;
    const frames: css_flows.Frames = .{ .uniform = scratch.flows.?.frame };
    if (!positioned) return css_regions.run(Error, tape, frames, tape.declaredParagraphs().len != 0, space, context, leafSize);
    if (scratch.columns_use == .declared and tape.rare_layouts.items.len != 0) return runColumns(Error, tape, space, context, leafSize);
    if (tape.hasPositions()) return runPositioned(Error, tape, space, context, leafSize);
    try forgetLast(tape);
    try prepareCorners(Error, tape, context);
    var size = try css_regions.run(Error, tape, frames, tape.declaredParagraphs().len != 0, space, context, leafSize);
    if (tape.declaredParagraphs().len != 0) size.w = @ceil(size.w * space.scale - wrap.tolerance) / space.scale;
    const hidden = &scratch.block.hidden;
    try css_position.gatherHidden(hidden, scratch.gpa, tape);
    if (tape.paragraphScratch()) |paragraphs| try paragraphs.hideCutAtomics(tape, scratch.gpa, hidden);
    return size;
}

/// Lays out `tape`, whose boxes have one writing mode, with every element in
/// flow where it stands. `has_paragraphs` says whether it may hold a paragraph.
pub fn runGathered(
    comptime Error: type,
    tape: *Tape,
    has_paragraphs: bool,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    if (has_paragraphs) return runParagraphs(false, Error, tape, space, context, leafSize);
    return runCopy(Error, tape, space, context, leafSize);
}

/// `runParagraphs`, out of line. The slot of a view takes the size of its tape
/// and hands it back as the space to lay out in, which has to hold the lines,
/// so a whole tape is as wide as the device pixels its lines reach into.
inline fn runLines(
    comptime positioned: bool,
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const size = try @call(.never_inline, runParagraphs, .{ positioned, Error, tape, space, context, leafSize });
    if (!positioned) return size;
    return .{ .w = @ceil(size.w * space.scale - wrap.tolerance) / space.scale, .h = size.h };
}

/// Whether the passes of `tape`, which has scratch, are those that look for
/// grids. They alone look for columns too, so that the others pay for neither.
inline fn isGridded(tape: *const Tape) bool {
    return tape.grids.items.len != 0 or tape.layout_scratch.?.columns_use == .running;
}

/// `run` for a tape that lays an element's content out in columns: as one
/// tall column first, which `layout/fragments.zig` then cuts, and again where
/// a container turns out to have another height than the passes took for it.
fn runColumns(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const columns = try css_columns.prepare(tape);
    defer css_columns.restore(tape);
    const scratch = tape.layout_scratch.?;
    columns.is_running = true;
    columns.scale = space.scale;
    columns.room_height = space.height;
    scratch.columns_use = .running;
    defer {
        columns.is_running = false;
        scratch.columns_use = .declared;
    }
    var rounds: u32 = 0;
    while (true) : (rounds += 1) {
        columns.is_changed = false;
        columns.is_last = rounds == css_columns.max_rounds;
        const has_regions = (comptime leaf_callback.isNested(@TypeOf(context))) and css_flows.hasRegions(scratch);
        const has_positions = tape.hasPositions();
        const size = if (has_regions)
            try runRegions(true, Error, tape, space, context, leafSize)
        else if (tape.declaredParagraphs().len != 0)
            try @call(.never_inline, runParagraphs, .{ true, Error, tape, space, context, leafSize })
        else if (has_positions)
            try @call(.never_inline, runPositioned, .{ Error, tape, space, context, leafSize })
        else
            try runScratch(true, true, Error, tape, space, context, leafSize);
        // A tape that positions an element is cut before what is out of flow
        // is placed.
        if (!has_positions) {
            if (has_regions) css_position.keepScreen(tape, space);
            try css_fragments.cutFlow(tape, space.scale);
        }
        if (columns.is_changed and !columns.is_last) continue;
        const frame = if (has_regions) scratch.flows.?.frame else undefined;
        settleCorners(tape, space.scale, has_regions, context);
        try css_fragments.finish(tape, space.scale);
        if (has_regions) css_flows.turnTo(tape, frame, scratch.flows.?.screen);
        return size;
    }
}

/// Has the texts of a tape with columns, whose heights keep the fractions of
/// a device pixel until they are cut, round from where their corners stand, or
/// from the pixel that the cut finds where boxes have a writing mode of their
/// own.
fn settleCorners(tape: *const Tape, scale: f32, has_modes: bool, context: anytype) void {
    if (comptime !keepsCorners(@TypeOf(context))) return;
    for (tape.nodes.items(.kind), tape.nodes.items(.rect), 0..) |kind, rect, n| {
        if (kind != .text) continue;
        const at = rect.y * scale;
        Axis.vertical.setCornerPart(leafCorner(context, @fromBackingInt(@intCast(n))), if (has_modes) 0 else at - @floor(at + 0.5));
    }
}

/// `run` for a tape of which `Tape.hasPositions` holds, once it forgets what
/// its last layout noted.
fn runPositioned(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    try forgetLast(tape);
    try prepareCorners(Error, tape, context);
    return css_position.run(Error, tape, space, context, leafSize);
}

/// Forgets what the last layout of `tape` noted for paint, as a layout of
/// the whole tape starts, so that the parts it lays out note it again: the
/// texts it cut around floats, whether an element has an `order`, whether
/// the tape has a block container, and the items that give its grids their
/// baselines.
fn forgetLast(tape: *Tape) Allocator.Error!void {
    const scratch = tape.layout_scratch.?;
    scratch.is_ordered = false;
    scratch.has_block = false;
    scratch.has_spill = false;
    scratch.end_margin = null;
    if (tape.grids.items.len != 0) {
        @branchHint(.unlikely);
        try css_baseline.GridEdges.prepare(tape);
        try css_grid_area.gatherItems(tape);
    }
    if (scratch.floats) |floats| floats.forgetTexts();
    if (scratch.clamp) |clamp| clamp.start();
}

/// `run` for a tape with a flexbox or a grid. An element whose `display`
/// makes no box sends the tape through a copy that leaves it out, so that
/// the passes never look for one. Out of line, so that a tape with neither
/// pays nothing for it.
noinline fn runScratch(
    comptime is_whole: bool,
    comptime gridded: bool,
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    if (is_whole) try forgetLast(tape);
    if (try needsCopy(tape)) {
        try prepareCorners(Error, tape, context);
        return runBoxes(Error, tape, space, context, leafSize);
    }
    tape.layout_scratch.?.block.hidden.clearRetainingCapacity();
    switch (comptime Corners.of(@TypeOf(context))) {
        .none => {},
        .column => if (tape.texts.items.len != 0) return runAs(true, gridded, .column, Error, tape, space, context, leafSize),
        .asked => return runAs(true, gridded, .asked, Error, tape, space, context, leafSize),
    }
    return runAs(true, gridded, .none, Error, tape, space, context, leafSize);
}

/// The passes of a tape, with flexbox where `flexible`, with grids where
/// `gridded`, and keeping the corner of each text as `corners` says.
fn runAs(
    comptime flexible: bool,
    comptime gridded: bool,
    comptime corners: Corners,
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const nodes = tape.nodes.slice();
    if (nodes.len == 0) return .{};
    const scratch: *Tape.LayoutScratch = if (flexible or comptime (keepsWidths(@TypeOf(context)) != false or keepsRects(@TypeOf(context)) != false)) tape.layout_scratch.? else undefined;
    var displays: Displays = .empty;
    var has_share = false;
    // Whether an element has such a share, or a line in its gaps.
    var is_marked = false;
    var asked: u32 = 0;
    if (flexible) {
        try scratch.flexbox_index.resize(scratch.gpa, nodes.len);
        // The loop would read a pointer in the scratch again for each record.
        const index = scratch.flexbox_index.items;
        @memset(index, Tape.RareLayout.none);
        var alignments: std.EnumSet(style.AlignSelf) = .empty;
        // Each keeps the bits that any record sets, which takes no branch.
        var orders: i32 = 0;
        var shares: u1 = 0;
        var contained: u16 = 0;
        for (tape.rare_layouts.items, 0..) |*flexbox, i| {
            index[flexbox.node] = @intCast(i);
            displays.insert(flexbox.display);
            alignments.insert(flexbox.align_self);
            orders |= flexbox.order;
            shares |= @intFromBool(flexbox.has_padding_share);
            contained |= @bitCast(flexbox.contain);
        }
        has_share = shares != 0;
        is_marked = has_share or scratch.gaps != null;
        if (contained != 0) {
            @branchHint(.unlikely);
            asked = Columns.askedOf(tape, @bitCast(contained));
        }
        scratch.is_ordered = scratch.is_ordered or orders != 0;
        scratch.has_baseline_item = alignments.contains(.baseline) or alignments.contains(.last_baseline);
        scratch.has_padding_share = has_share;
        scratch.has_content_limit = false;
        scratch.ratio_container = .none;
        scratch.has_height_share = false;
        scratch.has_late_limit = false;
        scratch.has_late_root = false;
        scratch.has_block_entries = false;
        scratch.parents = nodes.items(.parent);
        scratch.room_height = space.height;
        scratch.room_width = space.width;
        if (has_share) resetPadding(tape, if (scratch.containing) |around| around.edges else space.width);
    }
    if (gridded) {
        const index = &scratch.grid_index;
        try index.resize(scratch.gpa, nodes.len);
        @memset(index.items, Tape.Grid.none);
        for (tape.grids.items, 0..) |record, i| index.items[record.node] = @intCast(i);
        scratch.grid_areas.keys = nodes.items(.key);
    }
    const P = Pass(flexible, gridded, corners, Error, @TypeOf(context), leafSize);
    // The passes of rows and columns take no list of rare layouts or grids,
    // which would cost the registers of their loops.
    var whole: P = .{
        .columns = .{
            .kind = nodes.items(.kind),
            .end = nodes.items(.end),
            .layout = nodes.items(.layout),
            .flexbox = if (flexible) scratch.flexbox_index.items else &.{},
            .rare_layouts = if (flexible) tape.rare_layouts.items else &.{},
            .lengths = if (flexible) scratch.lengths.items else &.{},
            .grid = if (gridded) scratch.grid_index.items else &.{},
            .grids = if (gridded) tape.grids.items else &.{},
            .rect = nodes.items(.rect),
            .is_ordered = flexible and scratch.is_ordered,
            .asked = if (flexible) asked else undefined,
        },
        .context = context,
        .scale = space.scale,
        .scratch = scratch,
        .tables = if (flexible) null else {},
        .has_shares = if (flexible) is_marked or scratch.has_calculation else {},
        .tape = if (flexible) {} else tape,
        .corner_column = if (corners == .column) (try context.corners()).ptr else {},
    };
    if (flexible and scratch.has_calculation) {
        @branchHint(.unlikely);
        whole.columns.lengths = try scratch.copyLengths();
    }
    if (flexible and scratch.has_natural_width) {
        @branchHint(.unlikely);
        return runHeld(gridded, corners, Error, tape, whole.columns, space, context, leafSize);
    }
    if (flexible and !displays.intersectWith(table_displays).eql(.empty)) whole.tables = try prepareTables(scratch, tape, whole.columns, space.scale);
    if (gridded) try prepareGrids(scratch, tape.grids.items, whole.columns);
    if (!displays.subsetOf(.initOne(.flex))) try prepareBlocks(scratch, tape, whole.columns, space.height, space.scale);

    if (flexible) whole.whole = &whole;
    var pass = whole;

    // The root ends where the tape does, and each pass reads that again from
    // the column its loop walks. A length or a tape held through a loop takes
    // a register there that LLVM copies or loads for every element.
    const ends = whole.columns.end;
    assert(ends[0] == nodes.len);
    var content = try @call(.always_inline, P.measure, .{ pass.fresh(), .horizontal, 0, ends[0], context });
    try pass.placeRoot(.horizontal, space.corner.x, space.width, content, space.width);
    // Whether a box laid out along the flow around it is turned in it later,
    // which takes the elements in parts that each start at such a box.
    const has_mirrored = P.can_turn and scratch.apart.has_modes and scratch.flows.?.has_mirrored;
    var begin: usize = 0;
    while (true) {
        const end = if (has_mirrored) moveContent(.horizontal, tape, context, begin, pass.scale) else ends[0];
        try @call(.always_inline, P.arrange, .{ pass.fresh(), .horizontal, begin, end });
        if (!has_mirrored or end == ends[0]) break;
        begin = end;
    }

    content = try @call(.always_inline, P.measure, .{ pass.fresh(), .vertical, 0, ends[0], context });
    try pass.placeRoot(.vertical, space.corner.y, space.height, content, space.width);
    if (comptime leaf_callback.isNested(@TypeOf(context))) scratch.root_height = whole.columns.rect[0].h;
    // The cut of a tape with columns rounds its heights, and needs the
    // fractions of a device pixel that this pass would drop.
    if (gridded) if (scratch.columns) |found| if (found.is_running) {
        @branchHint(.unlikely);
        pass.scale *= css_columns.detail;
        whole.scale = pass.scale;
    };
    begin = 0;
    while (true) {
        const end = if (has_mirrored) moveContent(.vertical, tape, context, begin, pass.scale) else ends[0];
        try @call(.always_inline, P.arrange, .{ pass.fresh(), .vertical, begin, end });
        if (!has_mirrored or end == ends[0]) break;
        begin = end;
    }
    if (flexible and is_marked) {
        @branchHint(.unlikely);
        if (has_share) try pass.whole.alignTexts();
        if (gridded) if (scratch.gaps != null) try pass.whole.noteEmptyGrids();
    }
    if (has_mirrored) returnPadding(tape, context);

    if (flexible and gridded and scratch.waits_for_rows) {
        @branchHint(.unlikely);
        scratch.waits_for_rows = false;
        if (scratch.held_heights.items.len == 0 and try whole.columns.holdAreas(scratch)) {
            defer scratch.held_heights.clearRetainingCapacity();
            return runAs(true, true, corners, Error, tape, space, context, leafSize);
        }
    }
    return pass.rootSize(space.width);
}

/// Moves what is in the box at `begin` along `axis`, if it is mirrored, and
/// returns where the next such box of `tape` starts, or the end. The passes round
/// the edges in it along the flow around it and `regions.place` turns them
/// afterwards, so its padding takes its content where each edge, once turned, is
/// on the pixel it would be on had it been turned first.
noinline fn moveContent(comptime axis: Axis, tape: *Tape, context: anytype, begin: usize, scale: f32) usize {
    const nodes = tape.nodes.slice();
    if (mirroredAt(context, begin)) |region| {
        const frame = halvesOf(frameOf(tape.layout_scratch.?));
        const around = halvesOf(region.around);
        const own = halvesOf(region.mode);
        const rect = &nodes.items(.rect)[begin];
        const i = @backingInt(axis);
        // Across, an edge leans before it is rounded, as `Pass.arrange` has the
        // first of the elements it takes do, which one inside another has done.
        const half = if (axis == .horizontal) 0.5 else frame[i];
        const lean: f32 = if (axis == .horizontal) (0.5 - frame[i]) / scale else 0;
        if (begin != 0) axis.position(rect).* += lean;
        const start = axis.position(rect).* - lean;
        const end = start + axis.extent(rect).*;
        const turned = (@floor(start * scale + half) + @floor(end * scale + half) + around[i] + own[i] - 2 * half) / scale;
        const by = if (css_flows.isReversed(region.mode, false, region.around)[i]) turned - start - end else 0;
        const padding = &nodes.items(.layout)[begin].padding;
        switch (axis) {
            .horizontal => {
                region.shift.x = by;
                padding.left += by;
                padding.right -= by;
            },
            .vertical => {
                region.shift.y = by;
                padding.top += by;
                padding.bottom -= by;
            },
        }
    }
    for (begin + 1..nodes.len) |n| if (mirroredAt(context, n) != null) return n;
    return nodes.len;
}

/// Gives each box that `moveContent` moved the content of its padding again.
noinline fn returnPadding(tape: *Tape, context: anytype) void {
    for (tape.nodes.items(.layout), 0..) |*layout, n| {
        const by = (mirroredAt(context, n) orelse continue).shift;
        layout.padding.left -= by.x;
        layout.padding.right += by.x;
        layout.padding.top -= by.y;
        layout.padding.bottom += by.y;
    }
}

/// The region that element `n` is the box of, where it is mirrored. The leaf
/// that a cell gets for its lines is in that box.
fn mirroredAt(context: anytype, n: usize) ?*css_regions.Region {
    const region = context.regionAt(@fromBackingInt(@intCast(n))) orelse return null;
    if (!region.isMirrored()) return null;
    return if (n != 0 and context.regionAt(@fromBackingInt(@intCast(n - 1))) == region) null else region;
}

/// `runAs` for a tape with a picture whose height, or a limit of it, is a
/// share of its containing block's. The passes know that height only after
/// every width, so they run again when it changes a picture whose width is
/// its natural one, with the width that goes with it (CSS 2.2 §10.3.2 and
/// §10.4). Out of line, as few tapes have one.
noinline fn runHeld(
    comptime gridded: bool,
    comptime corners: Corners,
    comptime Error: type,
    tape: *Tape,
    columns: Columns,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const scratch = tape.layout_scratch.?;
    const parents = tape.nodes.items(.parent);
    const pictures = &scratch.natural_widths;
    pictures.clearRetainingCapacity();
    scratch.has_natural_width = false;
    defer {
        for (pictures.items) |picture| {
            const flexbox = &columns.rare_layouts[picture.record];
            const layout = &columns.layout[flexbox.node];
            layout.width = picture.width;
            layout.height = picture.height;
            flexbox.min_height = picture.min_height;
            flexbox.max_height = picture.max_height;
        }
        scratch.has_natural_width = true;
    }
    for (columns.rare_layouts, 0..) |*flexbox, i| {
        const layout = &columns.layout[flexbox.node];
        const lengths = columns.lengthsOf(flexbox);
        if (!lengths.is_height_share and (!lengths.is_width_natural or layout.width != .fixed)) continue;
        try pictures.append(scratch.gpa, .{
            .record = @intCast(i),
            .width = layout.width,
            .height = layout.height,
            .min_height = flexbox.min_height,
            .max_height = flexbox.max_height,
        });
        const around = parents[flexbox.node];
        if (cellHeight(&columns.layout[around], columns.rareLayoutOf(around))) |height| {
            _ = holdPicture(layout, flexbox, lengths, height);
            continue;
        }
        if (columns.isContainerDefinite(scratch, flexbox.node)) continue;
        // A share of a height that is not definite is no height and no
        // limit (CSS 2.2 §10.5 and §10.7).
        if (layout.height == .percent) layout.height = .max_content;
        if (flexbox.min_height == .percent) flexbox.min_height = .zero;
        if (flexbox.max_height == .percent) flexbox.max_height = .auto;
    }
    const size = try runAs(true, gridded, corners, Error, tape, space, context, leafSize);
    var has_held = false;
    for (pictures.items) |picture| {
        const flexbox = &columns.rare_layouts[picture.record];
        if (columns.layout[flexbox.node].height != .percent and flexbox.min_height != .percent and flexbox.max_height != .percent) continue;
        if (flexbox.isReplaced()) {
            if (!columns.lengthsOf(flexbox).is_width_natural) continue;
            // The passes held to it a share of what was definite before them,
            // unless a padding around it waited for a width.
            if (!columns.hasAddedPaddingAround(scratch, flexbox.node) and columns.definiteHeightAround(scratch, flexbox.node) != null) continue;
            try columns.keepHeights(scratch, flexbox.node);
        }
        const basis = containerHeight(gridded, scratch, columns, parents, flexbox.node, space.height);
        if (holdPicture(&columns.layout[flexbox.node], flexbox, columns.lengthsOf(flexbox), basis)) has_held = true;
    }
    if (!has_held) return size;
    defer scratch.held_heights.clearRetainingCapacity();
    return runAs(true, gridded, corners, Error, tape, space, context, leafSize);
}

/// The height of the content box that `layout` and `flexbox` declare for a
/// table cell, or null for a cell that declares no length and for any other
/// element. The share that a picture or what a line holds is of the height of
/// a cell is of it, whatever the row makes of the cell.
fn cellHeight(layout: *const Tape.Layout, flexbox: *const Tape.RareLayout) ?f32 {
    if (layout.height != .fixed or flexbox.display != .table_cell) return null;
    const padding = layout.padding.top + layout.padding.bottom;
    return @max(layout.height.fixed + boxExtra(flexbox, padding) - padding, 0);
}

/// Gives the picture of `layout` and `flexbox`, which `lengths` go with,
/// the width that goes with its height as shares of `basis`, the height of
/// its containing block, make it, and those shares as lengths. Returns
/// whether that width is another.
fn holdPicture(layout: *Tape.Layout, flexbox: *Tape.RareLayout, lengths: *const style.Lengths, basis: f32) bool {
    const padding = layout.padding;
    const sides = css_ratio.sidesOf(flexbox, lengths, padding);
    const across = boxExtra(flexbox, padding.left + padding.right);
    const down = boxExtra(flexbox, padding.top + padding.bottom);
    const is_replaced = flexbox.isReplaced();
    const own = if (is_replaced) lengths.contained.w.? + padding.left + padding.right else layout.width.fixed + across;
    const natural = @max(own - sides.across, 0) / flexbox.aspect_ratio + sides.down;
    const height = switch (layout.height) {
        .percent => |fraction| atLeast(sumOf(.vertical, .height, flexbox, lengths, fraction, basis, down), padding.top + padding.bottom),
        .fit, .grow, .fixed, .min_content, .max_content, .fit_content => natural,
    };
    const held = clampLimitsOf(.vertical, flexbox, lengths, padding.top + padding.bottom, basis, height);
    if (held == natural and !is_replaced) return false;
    if (!is_replaced) layout.width = .{ .fixed = @max(held - sides.down, 0) * flexbox.aspect_ratio + sides.across - across };
    if (layout.height == .percent) layout.height = .{ .fixed = height - down };
    inline for (.{ "min_height", "max_height" }) |name| {
        const limit = &@field(flexbox, name);
        if (limit.* == .percent) {
            const length = resolveLimit(.vertical, @field(style.Calculations.Name, name), flexbox, lengths, 0, basis, 0);
            limit.* = .{ .fixed = length };
        }
    }
    return true;
}

/// Whether the first element takes its height from its space, `room` high,
/// where that is bounded.
fn isRootDefinite(columns: Columns, room: f32) bool {
    if (!std.math.isFinite(room)) return false;
    return switch (columns.layout[0].height) {
        .grow, .percent => true,
        .fit, .fixed, .min_content, .max_content, .fit_content => columns.rareLayoutOf(0).flex.grow > 0,
    };
}

/// The height of the containing block of element `c` as the last passes
/// left it, or `room` for the first element.
fn containerHeight(comptime gridded: bool, scratch: *const Tape.LayoutScratch, columns: Columns, parents: []const u32, c: usize, room: f32) f32 {
    if (c == 0) return room;
    const parent = parents[c];
    if (gridded and isGridContainer(columns, parent)) {
        var root: usize = parent;
        while (!columns.isGridRoot(root)) root = parents[root];
        const grid = columns.gridOf(root).?;
        const index = std.mem.findScalar(u32, scratch.grid_nodes.items[grid.first..grid.last], @intCast(c)).?;
        return scratch.grid_layouts.items[grid.layout].areaHeight(index);
    }
    const padding = columns.layout[parent].padding;
    return @max(columns.rect[parent].h - padding.top - padding.bottom, 0);
}

/// Whether element `n` lays out its children in a grid, its own or one it
/// is a subgrid of.
fn isGridContainer(columns: Columns, n: usize) bool {
    const record = columns.gridOf(n) orelse return false;
    return record.template != null;
}

/// The kinds of `display` that the records of a tape declare, which `runAs`
/// gathers with one `or` for each record and then asks once what the tape
/// has of blocks and of tables, where a test of each kind in each record
/// cost about ten instructions a record.
const Displays = std.EnumSet(style.Display);

/// The kinds of `display` that make a tape lay out tables, as
/// `style.Display.isTableKind` tells them.
const table_displays: Displays = displays: {
    var set: Displays = .empty;
    for (@typeInfo(style.Display).@"enum".field_names) |name| {
        const display = @field(style.Display, name);
        if (display.isTableKind()) set.insert(display);
    }
    break :displays set;
};

/// The columns that layout touches.
const Columns = struct {
    kind: []const Tape.Kind,
    end: []const u32,
    /// Layout writes the padding that a share of a containing block's width
    /// adds, and nothing else.
    layout: []Tape.Layout,
    flexbox: []const u32,
    /// And what that share added, in the record.
    rare_layouts: []Tape.RareLayout,
    /// What the records' lengths hold past their fields, as
    /// `Tape.LayoutScratch.lengths` says.
    lengths: []const style.Lengths,
    grid: []const u32,
    grids: []Tape.Grid,
    rect: []geometry.Rect,
    /// Whether an element of the tape declares an `order`, without which no
    /// walk over children reads one.
    is_ordered: bool,
    /// One past the last element that `containedContent` may answer for: the
    /// last picture, 0 for none, or `asks_all` where an element is contained.
    /// Undefined for passes that look for no record.
    asked: u32,

    const asks_all = std.math.maxInt(u32);

    /// `asked` for `tape`, whose records set `contained` between them.
    inline fn askedOf(tape: *const Tape, contained: Tape.RareLayout.Contain) u32 {
        if (contained != Tape.RareLayout.Contain{ .is_replaced = true }) return asks_all;
        return if (tape.pictures_end != 0) tape.pictures_end else asks_all - 1;
    }

    /// Whether `containedContent` may answer for element `i`. Compared as 32
    /// bits, so that one instruction reads `asked` and compares.
    inline fn asks(columns: *const Columns, i: usize) bool {
        return @as(u32, @intCast(i)) < columns.asked;
    }

    /// What element `i` declared of CSS grid, or null.
    fn gridOf(columns: Columns, i: usize) ?*Tape.Grid {
        const index = columns.grid[i];
        return if (index == Tape.Grid.none) null else &columns.grids[index];
    }

    /// Whether element `n` lays out its children as a grid of its own,
    /// which is a grid container that is not a subgrid of its parent's.
    fn isGridRoot(columns: Columns, n: usize) bool {
        const record = columns.gridOf(n) orelse return false;
        return record.role == .root;
    }

    /// Whether element `n` is a subgrid, whose children the grid it is in
    /// lays out.
    fn isSubgrid(columns: Columns, n: usize) bool {
        const record = columns.gridOf(n) orelse return false;
        return record.role == .subgrid;
    }

    /// What the element of `flexbox` counts for its content along `axis` where
    /// its size there is contained: its explicit intrinsic size, or 0
    /// (css-contain-3 §containment-size, css-sizing-4 §5). A picture counts its
    /// natural size. Null where its content counts.
    noinline fn containedContent(columns: *const Columns, axis: Axis, flexbox: *const Tape.RareLayout) ?f32 {
        const is_contained = switch (flexbox.contain.size) {
            .none => flexbox.isReplaced(),
            .inline_size => axis == .horizontal,
            .size => true,
        };
        if (!is_contained) return null;
        return columns.explicitContent(axis, flexbox) orelse 0;
    }

    /// The natural size of the picture of `flexbox` along `axis`.
    inline fn naturalContent(columns: *const Columns, axis: Axis, flexbox: *const Tape.RareLayout) f32 {
        const contained = &columns.lengths[flexbox.lengths].contained;
        return if (axis == .horizontal) contained.w.? else contained.h.?;
    }

    /// The explicit intrinsic inner size of the element of `flexbox` along
    /// `axis`, or null for none.
    fn explicitContent(columns: *const Columns, axis: Axis, flexbox: *const Tape.RareLayout) ?f32 {
        const contained = columns.lengthsOf(flexbox).contained;
        return if (axis == .horizontal) contained.w else contained.h;
    }

    /// What rare layout record `flexbox` holds past its fields, or an empty
    /// one, which lays out as none.
    fn lengthsOf(columns: Columns, flexbox: *const Tape.RareLayout) *const style.Lengths {
        return if (flexbox.lengths == Tape.RareLayout.none) &no_lengths else &columns.lengths[flexbox.lengths];
    }

    /// What gives the gap of flex container `n` along its direction, or between
    /// its lines, in place of a share, or null.
    fn gapCalculation(columns: *const Columns, n: usize, is_along: bool) ?*const style.Calculation {
        const calculations = &columns.lengthsOf(columns.rareLayoutOf(n)).calculations;
        return if ((columns.layout[n].direction == .row) == is_along) calculations.column_gap else calculations.row_gap;
    }

    /// The margin of `flexbox` on `side` in logical pixels, where a percent is
    /// of `basis`, which is null while it is not known, and adds the offset its
    /// lengths hold for that side, as css-values-4 §10.9 resolves
    /// `calc(10% + 4px)`. An `auto` margin is `auto`. One switch tests the tag,
    /// for a length first, since a flex item and a block ask for their margins
    /// in every step of their layout.
    fn marginOn(columns: Columns, flexbox: *const Tape.RareLayout, comptime side: Side, basis: ?f32, auto: f32) f32 {
        return switch (@field(flexbox.margin, @tagName(side))) {
            .auto => auto,
            .fixed => |value| length: {
                @branchHint(.likely);
                break :length value;
            },
            // Only a percent adds an offset, so only one looks for it.
            .percent => |fraction| (if (basis) |known| fraction * known else 0) + @field(columns.lengthsOf(flexbox).margin, @tagName(side)),
            // A margin never holds a size of content.
            .min_content, .max_content, .fit_content => 0,
        };
    }

    /// `value` between the minimum and the maximum that `flexbox` declares
    /// along `axis`, as `clampLimitsOf` puts it. Most boxes declare
    /// neither, and those look for no lengths.
    fn clampLimits(columns: Columns, comptime axis: Axis, flexbox: *const Tape.RareLayout, padding: f32, basis: ?f32, value: f32) f32 {
        if (axis.minimum(flexbox) == .auto and axis.maximum(flexbox) == .auto) return atLeast(value, padding);
        return clampLimitsOf(axis, flexbox, columns.lengthsOf(flexbox), padding, basis, value);
    }

    /// `resolveLimit` for the limit `which` of `flexbox`.
    fn limitOf(columns: Columns, comptime axis: Axis, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, extra: f32, basis: ?f32, otherwise: f32) f32 {
        return resolveLimit(axis, which, flexbox, columns.lengthsOf(flexbox), extra, basis, otherwise);
    }

    /// The border box that the percent `fraction` of `basis`, the size or
    /// limit `which` of `flexbox`, gives an element of `padding`, which is
    /// the least it takes. Inline, for a percent that no length goes with.
    inline fn shareOf(columns: Columns, comptime axis: Axis, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, fraction: f32, basis: f32, padding: f32) f32 {
        const extra = boxExtra(flexbox, padding);
        if (flexbox.lengths == Tape.RareLayout.none) return atLeast(fraction * basis + extra, padding);
        return atLeast(sumOf(axis, which, flexbox, &columns.lengths[flexbox.lengths], fraction, basis, extra), padding);
    }

    /// `clampLimits` where `Pass.resolveCalculations` left what each
    /// calculation gives in the place of its length, and where `basis` is
    /// null and none counts.
    fn clampResolved(columns: Columns, comptime axis: Axis, flexbox: *const Tape.RareLayout, padding: f32, basis: ?f32, value: f32) f32 {
        if (axis.minimum(flexbox) == .auto and axis.maximum(flexbox) == .auto) return atLeast(value, padding);
        const lengths = columns.lengthsOf(flexbox);
        const extra = boxExtra(flexbox, padding);
        const low = resolvedLimit(axis.names().minimum, flexbox, lengths, extra, basis, 0);
        const high = resolvedLimit(axis.names().maximum, flexbox, lengths, extra, basis, std.math.inf(f32));
        return atLeast(atLeast(atMost(value, high), low), padding);
    }

    /// `shareOf` where `clampResolved` holds.
    inline fn resolvedShare(columns: Columns, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, fraction: f32, basis: f32, padding: f32) f32 {
        return atLeast(fraction * basis + @field(columns.lengthsOf(flexbox), @tagName(which)) + boxExtra(flexbox, padding), padding);
    }

    /// The rare layout record of element `i`, or one of defaults when it
    /// declared none.
    fn rareLayoutOf(columns: Columns, i: usize) *const Tape.RareLayout {
        const index = columns.flexbox[i];
        return if (index == Tape.RareLayout.none) &default_rare_layout else &columns.rare_layouts[index];
    }

    /// Whether element `n` lays out its children by the code that follows
    /// CSS Flexible Box Layout. The rest take the rows and columns that
    /// came first, which give the same rectangles faster. An element that
    /// aligns its children to baselines has a flexbox, as `style.Box`
    /// declares.
    fn isFlexbox(columns: Columns, n: usize) bool {
        if (columns.flexbox[n] != Tape.RareLayout.none) return true;
        var c = n + 1;
        while (c < columns.end[n]) : (c = columns.end[c]) {
            if (columns.flexbox[c] != Tape.RareLayout.none) return true;
        }
        return false;
    }

    /// Whether element `n` stacks its children as blocks, as `block` lays
    /// them out: a box whose `display` is `block` or `flow_root`, a part of
    /// a table that no table places, as `style.Display.isBlockOrPart` says,
    /// or the first element when it is `contents`, as css-display-3 makes
    /// the root, and which a grid template does not make a grid container.
    fn isBlock(columns: Columns, n: usize) bool {
        const index = columns.flexbox[n];
        if (index == Tape.RareLayout.none or columns.kind[n] != .box) return false;
        const display = columns.rare_layouts[index].display;
        if (!display.isBlockOrPart() and !(n == 0 and display == .contents)) return false;
        const record = if (columns.grid.len == 0) null else columns.gridOf(n);
        return record == null or record.?.template == null;
    }

    /// Whether element `n`, which declared a flexbox record, is a flex column
    /// that wraps.
    fn isWrappedColumn(columns: Columns, n: usize) bool {
        return columns.rareLayoutOf(n).wrap != .nowrap and columns.isFlexColumn(n);
    }

    /// The height of the largest item of column `n` with its margins and the
    /// padding of `n`, once each is measured.
    noinline fn largestItem(columns: Columns, n: usize) f32 {
        const padding = columns.layout[n].padding;
        const width = @max(columns.rect[n].w - padding.left - padding.right, 0);
        var largest: f32 = 0;
        var c = n + 1;
        while (c < columns.end[n]) : (c = columns.end[c]) {
            const flexbox = columns.rareLayoutOf(c);
            largest = @max(largest, columns.rect[c].h + columns.marginOn(flexbox, .top, width, 0) + columns.marginOn(flexbox, .bottom, width, 0));
        }
        return largest + padding.top + padding.bottom;
    }

    /// The height of the content box that the lines of column `n` fill
    /// before they wrap: its own where it is definite, else its maximum, or
    /// null where neither is.
    fn lineRoom(columns: Columns, scratch: *const Tape.LayoutScratch, n: usize) ?f32 {
        const flexbox = columns.rareLayoutOf(n);
        const padding = columns.layout[n].padding.top + columns.layout[n].padding.bottom;
        const height = columns.definiteHeight(scratch, n) orelse most: {
            const basis = if (flexbox.max_height == .percent) columns.definiteHeightAround(scratch, n) else null;
            break :most columns.limitOf(.vertical, .max_height, flexbox, boxExtra(flexbox, padding), basis, std.math.inf(f32));
        };
        return if (std.math.isFinite(height)) @max(height - padding, 0) else null;
    }

    /// The fewest lines that flex container `n` balances its items over
    /// (css-flexbox-2 §5.3).
    fn leastLines(columns: Columns, n: usize) u32 {
        return @intCast(@max(columns.lengthsOf(columns.rareLayoutOf(n)).columns.flex_line_count, 1));
    }

    /// Whether the containing block of element `c` has a definite height
    /// (css-sizing-3 §2.1), as what is around it declares, which is known
    /// once that block is laid out. Out of line, as only a share of a
    /// height asks.
    noinline fn isContainerDefinite(columns: Columns, scratch: *const Tape.LayoutScratch, c: usize) bool {
        if (c == 0) return std.math.isFinite(scratch.room_height);
        const parent = scratch.parents[c];
        // A grid item's is its area.
        if (columns.grid.len != 0 and isGridContainer(columns, parent)) return true;
        return columns.isDefinite(scratch, parent);
    }

    /// Whether element `first` has a definite height, as
    /// `isContainerDefinite` finds it.
    noinline fn isDefinite(columns: Columns, scratch: *const Tape.LayoutScratch, first: usize) bool {
        const parents = scratch.parents;
        const is_gridded = columns.grid.len != 0;
        var n = first;
        while (true) {
            const height = columns.layout[n].height;
            const flexbox = columns.rareLayoutOf(n);
            if (n == 0) return height == .fixed or (height == .fit and flexbox.aspect_ratio > 0) or isRootDefinite(columns, scratch.room_height);
            const parent = parents[n];
            // The height that a basis other than `auto` hides is not the
            // one the item takes, which is definite where the basis is and
            // the item does not flex (css-flexbox-1 §9.8), and in browsers
            // where it does too.
            const is_hidden = flexbox.flex.basis != .auto and columns.isFlexColumn(parent);
            if (is_hidden) {
                if (flexbox.flex.basis == .fixed) return true;
            } else if (height == .fixed or (height == .fit and flexbox.aspect_ratio > 0)) return true;
            // The height of a cell is where it, its row or its table has one.
            if (flexbox.display.isTablePart() and flexbox.display != .table_caption) {
                n = parent;
                continue;
            }
            if (is_gridded and isGridContainer(columns, parent)) return !gridItem(columns, n).isContentSized(.vertical, columns.gridOf(parent).?.template.?);
            if (height != .percent and !is_hidden) {
                if (height.isIntrinsic() or columns.isBlock(parent)) return false;
                // A flex item that a line stretches, or that a definite
                // column flexes, has a definite height (css-flexbox-1 §9.8).
                if (columns.layout[parent].direction == .row) return height == .grow or columns.alignOf(parent, n).isStretch();
            }
            n = parent;
        }
    }

    /// Whether an element around `c` has a padding that is a share of a width.
    fn hasAddedPaddingAround(columns: Columns, scratch: *const Tape.LayoutScratch, c: usize) bool {
        if (!scratch.has_padding_share) return false;
        var n = c;
        while (n != 0) {
            n = scratch.parents[n];
            const added = columns.rareLayoutOf(n).padding_added;
            if (added.top != 0 or added.bottom != 0) return true;
        }
        return false;
    }

    /// The base size of picture `c` in a flex column that gives it no width,
    /// for a height left to it: what its own width makes of it, as the limits
    /// of its height do not hold the base, through its ratio neither
    /// (css-flexbox-1 §9.2). Null where no limit does. `basis` is the width of
    /// the content box of the column.
    noinline fn naturalBase(columns: Columns, scratch: *const Tape.LayoutScratch, c: usize, basis: ?f32) ?f32 {
        const flexbox = columns.rareLayoutOf(c);
        const layout = &columns.layout[c];
        if (!flexbox.isReplaced() or layout.width != .fit or (flexbox.min_height == .auto and flexbox.max_height == .auto)) return null;
        if (columns.alignOf(scratch.parents[c], c).isStretch() and flexbox.margin.left != .auto and flexbox.margin.right != .auto) return null;
        const lengths = columns.lengthsOf(flexbox);
        const padding = layout.padding.left + layout.padding.right;
        const own = (lengths.contained.w orelse return null) + padding;
        return css_ratio.heightOf(flexbox, lengths, layout.padding, columns.clampLimits(.horizontal, flexbox, boxExtra(flexbox, padding), basis, own));
    }

    /// Keeps the heights of the content boxes of the elements around `c` that
    /// layout has made definite, for `definiteHeight` to find in the next one.
    fn keepHeights(columns: Columns, scratch: *Tape.LayoutScratch, c: usize) Allocator.Error!void {
        const heights = &scratch.held_heights;
        if (heights.items.len == 0) try heights.appendNTimes(scratch.gpa, std.math.nan(f32), columns.rect.len);
        var n = c;
        while (n != 0) {
            n = scratch.parents[n];
            const padding = columns.layout[n].padding;
            if (columns.isDefinite(scratch, n)) heights.items[n] = @max(columns.rect[n].h - padding.top - padding.bottom, 0);
        }
    }

    /// Keeps the heights around each box whose ratio waited for the rows of a
    /// grid to give it a width, and returns whether a width is another with
    /// them (css-grid-2 §12.1, step 3). A picture has `runHeld`.
    noinline fn holdAreas(columns: Columns, scratch: *Tape.LayoutScratch) Allocator.Error!bool {
        var is_changed = false;
        for (columns.rare_layouts) |*flexbox| {
            const n = flexbox.node;
            if (flexbox.aspect_ratio <= 0 or columns.layout[n].height != .percent or flexbox.isReplaced()) continue;
            if (columns.layout[n].width == .fixed or !columns.isContainerDefinite(scratch, n)) continue;
            try columns.keepHeights(scratch, n);
            const rect = columns.rect[n];
            if (@abs(columns.widthOfRatio(n, rect.h) - rect.w) > 1e-3) is_changed = true;
        }
        if (!is_changed) scratch.held_heights.clearRetainingCapacity();
        return is_changed;
    }

    /// Whether item `c` of `n` is a picture that takes the width of the
    /// height that `n`, a column of one line, flexes it to: one that leaves its
    /// width to its ratio and that `n` does not stretch (css-flexbox-1 §9.4).
    fn isFitted(columns: Columns, n: usize, c: usize) bool {
        const flexbox = columns.rareLayoutOf(c);
        switch (columns.layout[c].width) {
            .fit => if (columns.alignOf(n, c).isStretch() and flexbox.margin.left != .auto and flexbox.margin.right != .auto) return false,
            .min_content, .max_content, .fit_content => {},
            .fixed, .percent, .grow => return false,
        }
        if (!flexbox.isReplaced() or flexbox.aspect_ratio <= 0) return false;
        if (isContentLimit(flexbox.min_width) or isContentLimit(flexbox.max_width)) return false;
        return columns.isFlexColumn(n) and columns.rareLayoutOf(n).wrap == .nowrap;
    }

    /// Whether element `n` lays its children out as a flex column.
    fn isFlexColumn(columns: Columns, n: usize) bool {
        if (columns.layout[n].direction != .column or columns.isBlock(n) or columns.rareLayoutOf(n).display.isTableKind()) return false;
        return columns.grid.len == 0 or !isGridContainer(columns, n);
    }

    /// The height of the border box of element `n` where the sizes declared
    /// on it and around it make it definite before any height is measured,
    /// or null (css-sizing-3 §2.1). A share of a grid area is null, since
    /// its rows have no size yet.
    noinline fn definiteHeight(columns: Columns, scratch: *const Tape.LayoutScratch, n: usize) ?f32 {
        const layout = &columns.layout[n];
        if (scratch.held_heights.items.len != 0) {
            const height = scratch.held_heights.items[n];
            if (!std.math.isNan(height)) return height + layout.padding.top + layout.padding.bottom;
        }
        const flexbox = columns.rareLayoutOf(n);
        const padding = layout.padding.top + layout.padding.bottom;
        switch (layout.height) {
            .fixed, .percent => if (n > 0 and flexbox.flex.basis != .auto and columns.isFlexColumn(scratch.parents[n])) return columns.basisHeight(scratch, n),
            .fit, .grow => if (n > 0) return columns.stretchedHeight(scratch, n, null) orelse columns.ratioOfFixed(n),
            .min_content, .max_content, .fit_content => return null,
        }
        const has_share = layout.height == .percent or flexbox.min_height == .percent or flexbox.max_height == .percent;
        const basis = if (has_share) columns.definiteHeightAround(scratch, n) else null;
        const height = switch (layout.height) {
            .fixed => |length| length + boxExtra(flexbox, padding),
            .percent => |fraction| columns.shareOf(.vertical, .height, flexbox, fraction, basis orelse return null, padding),
            else => if (isRootDefinite(columns, scratch.room_height)) scratch.room_height else return null,
        };
        return columns.clampLimits(.vertical, flexbox, padding, basis, height);
    }

    /// The height of item `n` of a column, whose basis hides the height that it
    /// declares: that of a basis that is a length, where the item does not flex
    /// or the column has no height to flex it to (css-flexbox-1 §9.8), or null.
    noinline fn basisHeight(columns: Columns, scratch: *const Tape.LayoutScratch, n: usize) ?f32 {
        const flexbox = columns.rareLayoutOf(n);
        if (flexbox.flex.basis != .fixed) return null;
        const flexes = flexbox.flex.grow != 0 or flexbox.flex.shrink != 0;
        if (flexes and columns.isDefinite(scratch, scratch.parents[n])) return null;
        const padding = columns.layout[n].padding.top + columns.layout[n].padding.bottom;
        return columns.clampLimits(.vertical, flexbox, padding, columns.definiteHeightAround(scratch, n), flexbox.flex.basis.fixed + boxExtra(flexbox, padding));
    }

    /// The height that the ratio of element `n`, which leaves its height to
    /// it, makes of a width that is a length, or null.
    fn ratioOfFixed(columns: Columns, n: usize) ?f32 {
        const layout = &columns.layout[n];
        const flexbox = columns.rareLayoutOf(n);
        if (flexbox.aspect_ratio <= 0 or layout.width != .fixed or layout.height != .fit) return null;
        const width = @max(layout.width.fixed, 0) + boxExtra(flexbox, layout.padding.left + layout.padding.right);
        return css_ratio.heightOf(flexbox, columns.lengthsOf(flexbox), layout.padding, width);
    }

    /// The height that a share of the containing block of element `c` is of,
    /// as `definiteHeight` finds it, or null.
    fn definiteHeightAround(columns: Columns, scratch: *const Tape.LayoutScratch, c: usize) ?f32 {
        if (c == 0) {
            const height = if (scratch.containing) |around| around.size.h else scratch.room_height;
            return if (std.math.isFinite(height)) height else null;
        }
        const n = scratch.parents[c];
        if (columns.grid.len != 0 and isGridContainer(columns, n)) return null;
        const padding = columns.layout[n].padding;
        return @max((columns.definiteHeight(scratch, n) orelse return null) - padding.top - padding.bottom, 0);
    }

    /// The width of the content box of the block that `c` is in where the
    /// block declares a length, or fills one around it that does, which is
    /// known before the pass going down.
    fn declaredWidthAround(columns: Columns, scratch: *const Tape.LayoutScratch, c: usize) ?f32 {
        if (c == 0) {
            const width = if (scratch.containing) |around| around.size.w else scratch.room_width;
            return if (std.math.isFinite(width)) width else null;
        }
        var taken: f32 = 0;
        var at = c;
        while (at != 0) {
            const n = scratch.parents[at];
            if (!columns.isBlock(n)) return null;
            const layout = &columns.layout[n];
            const flexbox = columns.rareLayoutOf(n);
            const padding = layout.padding.left + layout.padding.right;
            if (layout.width == .fixed) return @max(layout.width.fixed + boxExtra(flexbox, padding) - padding - taken, 0);
            const is_auto = std.meta.eql(layout.width, style.Sizing.auto) or layout.width == .grow;
            if (!is_auto or !scratch.block.entries.items[n].is_in_flow or flexbox.margin.left == .percent or flexbox.margin.right == .percent) return null;
            if (flexbox.min_width != .auto or flexbox.max_width != .auto or flexbox.isDerived()) return null;
            taken += padding + columns.marginOn(flexbox, .left, null, 0) + columns.marginOn(flexbox, .right, null, 0);
            at = n;
        }
        return null;
    }

    /// The height of the border box of element `c` where the flex row it is
    /// in stretches it to a definite height, or null: in a container of one
    /// line, an item that stretches is as high as the container's content
    /// box, between its own limits (css-flexbox-1 §9.8). `basis` is what a
    /// percent margin of `c` is a fraction of.
    fn stretchedHeight(columns: Columns, scratch: *const Tape.LayoutScratch, c: usize, basis: ?f32) ?f32 {
        const n = scratch.parents[c];
        const container = &columns.layout[n];
        const layout = &columns.layout[c];
        const flexbox = columns.rareLayoutOf(c);
        if (container.direction != .row or columns.isBlock(n) or columns.rareLayoutOf(n).display.isTableKind()) return null;
        if (columns.grid.len != 0 and isGridContainer(columns, n)) return null;
        if (columns.rareLayoutOf(n).wrap != .nowrap or !columns.alignOf(n, c).isStretch()) return null;
        if (layout.height != .fit or flexbox.margin.top == .auto or flexbox.margin.bottom == .auto) return null;
        const inner = @max((columns.definiteHeight(scratch, n) orelse return null) - container.padding.top - container.padding.bottom, 0);
        const margins = columns.marginOn(flexbox, .top, basis, 0) + columns.marginOn(flexbox, .bottom, basis, 0);
        return columns.clampLimits(.vertical, flexbox, layout.padding.top + layout.padding.bottom, inner, inner - margins);
    }

    /// The width that the aspect ratio of element `i` makes of `height`,
    /// both of its border box (css-sizing-4 §5.1).
    fn widthOfRatio(columns: Columns, i: usize, height: f32) f32 {
        const flexbox = columns.rareLayoutOf(i);
        return css_ratio.widthOf(flexbox, columns.lengthsOf(flexbox), columns.layout[i].padding, height);
    }

    /// `limits` of the automatic width of element `i`, which has an aspect
    /// ratio, with those of its height, as `css_ratio.transferLimits` sends
    /// them. A share of a height that is not definite sends nothing.
    noinline fn transferLimits(columns: Columns, scratch: *const Tape.LayoutScratch, i: usize, limits: css_ratio.Limits) css_ratio.Limits {
        const flexbox = columns.rareLayoutOf(i);
        const has_share = flexbox.min_height == .percent or flexbox.max_height == .percent;
        const basis = if (has_share) columns.definiteHeightAround(scratch, i) else null;
        return css_ratio.transferLimits(flexbox, columns.lengthsOf(flexbox), columns.layout[i].padding, basis, limits);
    }

    /// `width`, which the content of element `i` gives it, held to the limits
    /// that its height sends through its aspect ratio, where it has one: they
    /// are of its min-content and its max-content width too (css-sizing-4 §5.1,
    /// "Size transfers").
    fn heldByHeight(columns: Columns, scratch: *const Tape.LayoutScratch, i: usize, width: f32) f32 {
        if (columns.rareLayoutOf(i).aspect_ratio <= 0) return width;
        return columns.transferLimits(scratch, i, .{}).hold(width);
    }

    /// The space of a grid container whose content box along `axis` is `size`
    /// before the limits of element `n`, or null where it has no size yet: a
    /// max-content constraint within those limits, the ones its aspect ratio
    /// sends it among them. A limit that no length around it makes definite is
    /// none.
    noinline fn gridSpace(columns: Columns, scratch: *const Tape.LayoutScratch, axis: Axis, n: usize, size: ?f32) css_grid.Space {
        var space: css_grid.Space = .max_content;
        const flexbox = columns.rareLayoutOf(n);
        const lengths = columns.lengthsOf(flexbox);
        const padding = columns.layout[n].padding;
        const inf = std.math.inf(f32);
        var limits: css_ratio.Limits = .{};
        switch (axis) {
            .horizontal => {
                const extra = boxExtra(flexbox, padding.left + padding.right);
                const has_share = flexbox.min_width == .percent or flexbox.max_width == .percent;
                const basis = if (has_share) columns.declaredWidthAround(scratch, n) else null;
                limits.least = resolveLimit(.horizontal, .min_width, flexbox, lengths, extra, basis, 0);
                limits.most = resolveLimit(.horizontal, .max_width, flexbox, lengths, extra, basis, inf);
                if (flexbox.aspect_ratio > 0) limits = columns.transferLimits(scratch, n, limits);
            },
            .vertical => {
                const extra = boxExtra(flexbox, padding.top + padding.bottom);
                const has_share = flexbox.min_height == .percent or flexbox.max_height == .percent;
                const basis = if (has_share) columns.definiteHeightAround(scratch, n) else null;
                limits.least = resolveLimit(.vertical, .min_height, flexbox, lengths, extra, basis, 0);
                limits.most = resolveLimit(.vertical, .max_height, flexbox, lengths, extra, basis, inf);
            },
        }
        const sides = switch (axis) {
            .horizontal => padding.left + padding.right,
            .vertical => padding.top + padding.bottom,
        };
        space.min = @max(limits.least - sides, 0);
        space.max = @max(limits.most - sides, space.min);
        return if (size) |length| .definite(std.math.clamp(length, space.min, space.max)) else space;
    }

    /// Whether element `n` declares a limit of its size, or an aspect ratio
    /// that sends one across.
    fn hasLimits(columns: Columns, n: usize) bool {
        const flexbox = columns.rareLayoutOf(n);
        return flexbox.min_width != .auto or flexbox.max_width != .auto or flexbox.min_height != .auto or flexbox.max_height != .auto;
    }

    /// `held`, the width that element `i` contributes to a min-content width
    /// around it within its limits that are lengths, held to those that are
    /// sizes of content too: its min-content width, which is `content` and its
    /// padding before the limits of its height, or its max-content width, which
    /// the pass going up left in its rectangle.
    noinline fn leastWithin(columns: Columns, scratch: *const Tape.LayoutScratch, i: usize, content: f32, held: f32) f32 {
        const flexbox = columns.rareLayoutOf(i);
        const least = columns.heldByHeight(scratch, i, content);
        const most = columns.rect[i].w;
        const high = if (isContentLimit(flexbox.max_width)) (if (flexbox.max_width == .max_content) most else least) else std.math.inf(f32);
        const low = if (isContentLimit(flexbox.min_width)) (if (flexbox.min_width == .max_content) most else least) else 0;
        return @max(@min(held, high), low);
    }

    /// How child `c` aligns across the direction of `n`.
    fn alignOf(columns: Columns, n: usize, c: usize) style.AlignCross {
        return columns.rareLayoutOf(c).align_self.over(columns.layout[n].align_cross);
    }
};

const default_rare_layout: Tape.RareLayout = .{ .node = undefined };

const no_lengths: style.Lengths = .{};

/// The children of one element in the order CSS calls order-modified
/// document order: ascending `order`, and declaration order within one.
/// It is a value, so a copy walks the same children again from where the
/// copy was made.
///
/// Modelled on `std.mem.TokenIterator`: `next` returns the next child or
/// null, and the state is a few indices.
const Items = struct {
    end: [*]const u32,
    flexbox: [*]const u32,
    rare_layouts: [*]const Tape.RareLayout,
    first: u32,
    last: u32,
    at: u32,
    /// The `order` whose children the walk is going through.
    order: i32,
    /// Whether the children have more than one `order`. When they have one,
    /// the walk is in declaration order and never looks at it.
    is_ordered: bool,

    /// The children of `n`.
    fn init(columns: Columns, n: usize) Items {
        const items: Items = .{
            .end = columns.end.ptr,
            .flexbox = columns.flexbox.ptr,
            .rare_layouts = columns.rare_layouts.ptr,
            .first = @intCast(n + 1),
            .last = columns.end[n],
            .at = @intCast(n + 1),
            .order = 0,
            .is_ordered = false,
        };
        if (columns.is_ordered) {
            @branchHint(.unlikely);
            return items.fromLowest();
        }
        return items;
    }

    /// The walk from the children with the lowest `order` on. Out of line, as
    /// few tapes declare one.
    noinline fn fromLowest(items: Items) Items {
        var lowest: i32 = std.math.maxInt(i32);
        var highest: i32 = std.math.minInt(i32);
        var c = items.first;
        while (c < items.last) : (c = items.end[c]) {
            const order = orderOf(items.flexbox, items.rare_layouts, c);
            lowest = @min(lowest, order);
            highest = @max(highest, order);
        }
        var result = items;
        result.order = lowest;
        result.is_ordered = lowest < highest;
        return result;
    }

    fn orderOf(flexbox: [*]const u32, rare_layouts: [*]const Tape.RareLayout, c: u32) i32 {
        const index = flexbox[c];
        return if (index == Tape.RareLayout.none) 0 else rare_layouts[index].order;
    }

    /// Returns the next child, or null after the last.
    fn next(items: *Items) ?u32 {
        if (items.is_ordered) {
            @branchHint(.unlikely);
            // A copy, so that a walk in declaration order takes no address
            // and stays in registers.
            var ordered = items.*;
            defer items.* = ordered;
            return ordered.nextOrdered();
        }
        if (items.at >= items.last) return null;
        const c = items.at;
        items.at = items.end[c];
        return c;
    }

    noinline fn nextOrdered(items: *Items) ?u32 {
        while (true) {
            while (items.at < items.last) {
                const c = items.at;
                items.at = items.end[c];
                if (orderOf(items.flexbox, items.rare_layouts, c) == items.order) return c;
            }
            var following: ?i32 = null;
            var c = items.first;
            while (c < items.last) : (c = items.end[c]) {
                const order = orderOf(items.flexbox, items.rare_layouts, c);
                if (order > items.order and (following == null or order < following.?)) following = order;
            }
            items.order = following orelse {
                items.is_ordered = false;
                return null;
            };
            items.at = items.first;
        }
    }
};

/// The four passes are two functions, each run once along each axis.
pub const Axis = enum {
    horizontal,
    vertical,

    /// Gives `held` the start and the extent of `rect` along this axis.
    pub inline fn keep(comptime axis: Axis, held: *geometry.Rect, rect: geometry.Rect) void {
        switch (axis) {
            .horizontal => {
                held.x = rect.x;
                held.w = rect.w;
            },
            .vertical => {
                held.y = rect.y;
                held.h = rect.h;
            },
        }
    }

    /// The direction whose children follow this axis.
    fn direction(comptime axis: Axis) style.Direction {
        return switch (axis) {
            .horizontal => .row,
            .vertical => .column,
        };
    }

    fn other(comptime axis: Axis) Axis {
        return switch (axis) {
            .horizontal => .vertical,
            .vertical => .horizontal,
        };
    }

    /// Whether a scroll container that scrolls along `scroll` moves its
    /// children along this axis.
    fn scrolls(comptime axis: Axis, scroll: style.Scroll) bool {
        return switch (axis) {
            .horizontal => scroll.isHorizontal(),
            .vertical => scroll.isVertical(),
        };
    }

    fn sizing(comptime axis: Axis, layout: *const Tape.Layout) style.Sizing {
        return switch (axis) {
            .horizontal => layout.width,
            .vertical => layout.height,
        };
    }

    fn minimum(comptime axis: Axis, flexbox: *const Tape.RareLayout) style.Length {
        return switch (axis) {
            .horizontal => flexbox.min_width,
            .vertical => flexbox.min_height,
        };
    }

    fn maximum(comptime axis: Axis, flexbox: *const Tape.RareLayout) style.Length {
        return switch (axis) {
            .horizontal => flexbox.max_width,
            .vertical => flexbox.max_height,
        };
    }

    /// The names of the size along the axis and of its limits, by which
    /// `addedTo` and `resolveLimit` find what a `percent` adds.
    const Names = struct {
        size: style.Calculations.Name,
        minimum: style.Calculations.Name,
        maximum: style.Calculations.Name,
    };

    fn names(comptime axis: Axis) Names {
        return switch (axis) {
            .horizontal => .{ .size = .width, .minimum = .min_width, .maximum = .max_width },
            .vertical => .{ .size = .height, .minimum = .min_height, .maximum = .max_height },
        };
    }

    /// The padding before the content.
    fn leading(comptime axis: Axis, padding: geometry.Edges) f32 {
        return switch (axis) {
            .horizontal => padding.left,
            .vertical => padding.top,
        };
    }

    /// The padding after the content.
    fn trailing(comptime axis: Axis, padding: geometry.Edges) f32 {
        return switch (axis) {
            .horizontal => padding.right,
            .vertical => padding.bottom,
        };
    }

    /// The margin before the element.
    fn marginLeading(comptime axis: Axis, margin: style.Margin) style.Length {
        return switch (axis) {
            .horizontal => margin.left,
            .vertical => margin.top,
        };
    }

    /// The margin after the element.
    fn marginTrailing(comptime axis: Axis, margin: style.Margin) style.Length {
        return switch (axis) {
            .horizontal => margin.right,
            .vertical => margin.bottom,
        };
    }

    /// The side of the margin before the element.
    fn before(comptime axis: Axis) Side {
        return switch (axis) {
            .horizontal => .left,
            .vertical => .top,
        };
    }

    /// The side of the margin after the element.
    fn after(comptime axis: Axis) Side {
        return switch (axis) {
            .horizontal => .right,
            .vertical => .bottom,
        };
    }

    /// Sets the part of `corner` along this axis to `off`.
    fn setCornerPart(comptime axis: Axis, corner: *LineCache.Corner, off: f32) void {
        switch (axis) {
            .horizontal => corner.x = @floatCast(off),
            .vertical => corner.y = @floatCast(off),
        }
    }

    fn position(comptime axis: Axis, rect: *geometry.Rect) *f32 {
        return switch (axis) {
            .horizontal => &rect.x,
            .vertical => &rect.y,
        };
    }

    fn extent(comptime axis: Axis, rect: *geometry.Rect) *f32 {
        return switch (axis) {
            .horizontal => &rect.w,
            .vertical => &rect.h,
        };
    }
};

/// A side of a box.
const Side = enum { top, right, bottom, left };

/// The limit `which` of `flexbox`, whose lengths are `lengths`, in logical
/// pixels: `otherwise` for `auto`, and for a percent of a `basis` that is
/// not known. `extra` is the padding a `content_box` length leaves out. A
/// size of content is `otherwise` here, where nothing measures the element,
/// and `Pass.contentLimit` resolves it where something does.
pub fn resolveLimit(comptime axis: Axis, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, extra: f32, basis: ?f32, otherwise: f32) f32 {
    return switch (@field(flexbox, @tagName(which))) {
        .auto, .min_content, .max_content, .fit_content => otherwise,
        .fixed => |value| atLeast(value, 0) + extra,
        .percent => |fraction| if (basis) |known| sumOf(axis, which, flexbox, lengths, fraction, known, extra) else unresolvedLimit(which, lengths, extra, otherwise),
    };
}

/// `resolveLimit` where `Columns.clampResolved` holds.
fn resolvedLimit(comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, extra: f32, basis: ?f32, otherwise: f32) f32 {
    return switch (@field(flexbox, @tagName(which))) {
        .auto, .min_content, .max_content, .fit_content => otherwise,
        .fixed => |value| atLeast(value, 0) + extra,
        .percent => |fraction| if (basis) |known| atLeast(fraction * known + @field(lengths, @tagName(which)), 0) + extra else unresolvedLimit(which, lengths, extra, otherwise),
    };
}

/// What the percent `which` gives where nothing is known that it is of: the
/// length beside it for a least width, whose percent counts as nothing while the
/// content of a box is measured (css-sizing-3 §5.2.1), or `otherwise`.
inline fn unresolvedLimit(comptime which: style.Calculations.Name, lengths: *const style.Lengths, extra: f32, otherwise: f32) f32 {
    if (which != .min_width or lengths.calculations.min_width != null) return otherwise;
    return atLeast(lengths.min_width, 0) + extra;
}

/// `Columns.shareOf` for a percent beside `lengths`, which may add to it.
pub noinline fn sumOf(comptime axis: Axis, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, fraction: f32, basis: f32, extra: f32) f32 {
    return atLeast(fraction * basis + addedTo(axis, which, flexbox, lengths, basis, extra), 0) + extra;
}

/// What the percent `which` of `flexbox` along `axis`, whose lengths are
/// `lengths`, adds to its fraction of `basis`: a length, or all that a
/// calculation gives. `extra` is the padding that a `content_box` size
/// leaves out.
inline fn addedTo(comptime axis: Axis, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, basis: f32, extra: f32) f32 {
    if (@field(lengths.calculations, @tagName(which))) |calculation| {
        @branchHint(.unlikely);
        return calculate(calculation, flexbox, lengths, axis == .horizontal, basis, basis, extra);
    }
    return @field(lengths, @tagName(which));
}

/// What `calculation`, a size of `flexbox` across or down, comes to in a
/// containing block `basis` long, of which `stretch` fills `room`. A percent
/// margin above or below is of the width, which is not known here, and counts
/// as what it adds. Out of line, as few sizes are calculations.
noinline fn calculate(calculation: *const style.Calculation, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, is_across: bool, basis: f32, room: f32, extra: f32) f32 {
    if (calculation.over() != .stretch) return calculation.resolve(basis, 0);
    const margin = flexbox.margin;
    const sides: [2]style.Length = if (is_across) .{ margin.left, margin.right } else .{ margin.top, margin.bottom };
    const added: [2]f32 = if (is_across) .{ lengths.margin.left, lengths.margin.right } else .{ lengths.margin.top, lengths.margin.bottom };
    var around = extra;
    for (sides, added) |side, length| around += switch (side) {
        .fixed => |value| value,
        .percent => |fraction| (if (is_across) fraction * basis else 0) + length,
        .auto, .min_content, .max_content, .fit_content => 0,
    };
    return if (calculation.* == .mix) calculation.mix.resolve(basis, atLeast(room - around, 0)) else calculation.resolve(room, around);
}

/// Whether `calculation` is CSS's `stretch`.
fn isStretch(calculation: ?*const style.Calculation) bool {
    return if (calculation) |kept| kept.* == .stretch else false;
}

/// Whether `calculation` is `stretch` or a calculation over it.
pub fn isOverStretch(calculation: ?*const style.Calculation) bool {
    return if (calculation) |kept| kept.over() == .stretch else false;
}

/// Whether `length` is a size of content, which only a measure resolves.
fn isContentLimit(length: style.Length) bool {
    return switch (length) {
        .min_content, .max_content, .fit_content => true,
        .auto, .fixed, .percent => false,
    };
}

/// Whether `length` is a limit that an element's own lengths do not
/// resolve: a share of its containing block's size or a size of content.
fn isLateLimit(length: style.Length) bool {
    return switch (length) {
        .percent, .min_content, .max_content, .fit_content => true,
        .auto, .fixed => false,
    };
}

/// `value` between the minimum and the maximum that `flexbox` declares
/// along `axis`. The minimum wins where they disagree, as CSS 2.1 section
/// 10.4 has it, and `padding`, the padding and borders of the element, wins
/// over both, since no content box is less than nothing (css-sizing-3 §3.3).
pub fn clampLimitsOf(comptime axis: Axis, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, padding: f32, basis: ?f32, value: f32) f32 {
    const extra = boxExtra(flexbox, padding);
    const low = resolveLimit(axis, axis.names().minimum, flexbox, lengths, extra, basis, 0);
    const high = resolveLimit(axis, axis.names().maximum, flexbox, lengths, extra, basis, std.math.inf(f32));
    return atLeast(atLeast(atMost(value, high), low), padding);
}

/// Whether a `fit-content` limit is a length alone, which needs no room to
/// resolve.
fn isFixedLimit(limit: style.Distance) bool {
    return limit.percent == 0 and std.math.isFinite(limit.px);
}

fn addEdges(a: geometry.Edges, b: geometry.Edges) geometry.Edges {
    return .{ .top = a.top + b.top, .right = a.right + b.right, .bottom = a.bottom + b.bottom, .left = a.left + b.left };
}

pub fn subtractEdges(a: geometry.Edges, b: geometry.Edges) geometry.Edges {
    return .{ .top = a.top - b.top, .right = a.right - b.right, .bottom = a.bottom - b.bottom, .left = a.left - b.left };
}

/// Takes away from the padding of each element of `tape` what the shares
/// of its padding added in the last layout, so that layout resolves them
/// again from what the body declared, and resolves the root's against
/// `width`, the space the tape lays out in, as the initial containing
/// block's (CSS 2.2 §10.1), where that is bounded.
fn resetPadding(tape: *Tape, width: f32) void {
    const layouts = tape.nodes.items(.layout);
    for (tape.rare_layouts.items) |*flexbox| {
        if (!flexbox.has_padding_share) continue;
        const layout = &layouts[flexbox.node];
        layout.padding = subtractEdges(layout.padding, flexbox.padding_added);
        flexbox.padding_added = .{};
        if (flexbox.node == 0 and std.math.isFinite(width)) {
            if (tape.lengthsOf(flexbox)) |lengths| flexbox.padding_added = lengths.paddingIn(width);
            layout.padding = addEdges(layout.padding, flexbox.padding_added);
        }
    }
}

/// Gives each element of `tape` the padding that layout resolved for its
/// copy in `copy`, whose element `i` is element `map[i]` of `tape`, or
/// `css_table.none` for a box CSS makes, and what layout added to it, as it
/// left them in the copy, so that paint and the cascade find them on the
/// tape. Only a layout that added to a padding calls it. A tape's records
/// need not follow its elements, so each finds its own by a search from the
/// one before.
pub fn copyPadding(tape: *Tape, copy: *const Tape, map: []const u32) void {
    const layouts = tape.nodes.items(.layout);
    const copied = copy.nodes.items(.layout);
    const records = tape.rare_layouts.items;
    var next: usize = 0;
    for (copy.rare_layouts.items) |*record| {
        if (!record.hasAddedPadding()) continue;
        const n = map[record.node];
        if (n == css_table.none) continue;
        layouts[n].padding = copied[record.node].padding;
        for (0..records.len) |_| {
            const own = &records[next];
            next = if (next + 1 == records.len) 0 else next + 1;
            if (own.node != n) continue;
            own.padding_added = record.padding_added;
            break;
        }
    }
}

/// What a `content_box` length leaves out of the element's box.
pub fn boxExtra(flexbox: *const Tape.RareLayout, padding: f32) f32 {
    return switch (flexbox.box_sizing) {
        .border_box => 0,
        .content_box => padding,
    };
}

/// The cross size of one flex line and of the baselines in it, from the
/// outer sizes of its items, as CSS Flexible Box Layout section 9.4 step
/// 8 finds it.
const LineCross = struct {
    /// How many items the line has.
    count: u32 = 0,
    /// The largest outer size of an item that does not align by baseline.
    size: f32 = 0,
    /// The most any item that aligns its first baseline has before and
    /// after it, which is negative where the baseline lies outside it, and
    /// minus infinity where no item does.
    ascent: f32 = -std.math.inf(f32),
    descent: f32 = -std.math.inf(f32),
    /// The same for items that align their last baseline.
    last_ascent: f32 = -std.math.inf(f32),
    last_descent: f32 = -std.math.inf(f32),

    fn total(line: LineCross) f32 {
        return @max(line.size, line.ascent + line.descent, line.last_ascent + line.last_descent);
    }
};

/// Where the free space goes: before the first child and between two.
const Spread = struct { offset: f32 = 0, between: f32 = 0 };

/// What `align_main` makes of `free` space among `count` children, as CSS
/// Box Alignment section 5 does with `justify-content`. Null for one that
/// takes the `Way` of the axis: space that is missing, and the alignments
/// that a direction does not turn around.
inline fn spreadMain(alignment: style.AlignMain, free: f32, count: u32) ?Spread {
    if (alignment == .start or free == 0) return .{};
    if (free < 0) return null;
    const n: f32 = @floatFromInt(count);
    return switch (alignment) {
        .start => .{},
        .center, .center_unsafe => .{ .offset = free / 2 },
        .end, .end_unsafe => .{ .offset = free },
        .space_between => if (count > 1) .{ .between = free / (n - 1) } else .{},
        .space_around => .{ .offset = free / n / 2, .between = free / n },
        .space_evenly => .{ .offset = free / (n + 1), .between = free / (n + 1) },
        else => null,
    };
}

/// What `align_content` makes of `free` space among `count` lines, which
/// stretch has already shared out, on an axis that runs by `way`.
fn spreadLines(alignment: style.AlignContent, free: f32, count: u32, way: css_alignment.Way) Spread {
    const plain: ?Spread = switch (alignment) {
        .start, .stretch => .{},
        .center, .center_unsafe, .center_auto => spreadMain(.center, free, count),
        .end, .end_unsafe, .end_auto => spreadMain(.end, free, count),
        .space_between => spreadMain(.space_between, free, count),
        .space_around => spreadMain(.space_around, free, count),
        .space_evenly => spreadMain(.space_evenly, free, count),
        else => null,
    };
    return plain orelse .{ .offset = css_alignment.ofLines(alignment, way).offset(free) };
}

/// How the main axis of a container with the record `flexbox` runs, along
/// `axis`. Only blocks that follow each other to a side, which `can_turn` says
/// there may be, have a left down a column.
pub fn mainWay(comptime can_turn: bool, axis: Axis, flexbox: *const Tape.RareLayout) css_alignment.Way {
    const mode: style.WritingMode = if (can_turn) flexbox.writingMode() else .horizontal_tb;
    if (axis == .vertical and !mode.isVertical()) return .{ .is_reversed = flexbox.reverse };
    const is_flipped = if (axis == .horizontal) flexbox.is_rtl else mode == .vertical_rl or mode == .sideways_rl;
    return .{ .is_reversed = flexbox.reverse, .is_leftward = flexbox.reverse != is_flipped };
}

/// Whether the cross axis of a container with the record `flexbox`, along
/// `axis`, runs to the left or up: `wrap-reverse` turns it around, and so
/// does a right-to-left direction in a column (css-flexbox-1 §5).
fn isCrossMirrored(axis: Axis, flexbox: *const Tape.RareLayout) bool {
    return flexbox.wrap.isReversed() != (axis == .horizontal and flexbox.is_rtl);
}

/// Where item `item` of a container with the record `flexbox` goes across it
/// along `axis`, with `free` space beside it, for an alignment that reads
/// the directions of both. Out of line, as few items take one.
noinline fn crossOffset(axis: Axis, alignment: style.AlignCross, flexbox: *const Tape.RareLayout, item: *const Tape.RareLayout, free: f32) f32 {
    const is_self_leftward = axis == .horizontal and item.is_rtl;
    return css_alignment.ofCross(alignment, .{
        .is_reversed = flexbox.wrap.isReversed(),
        .is_self_reversed = is_self_leftward != isCrossMirrored(axis, flexbox),
    }).offset(free);
}

/// Whether the size that its aspect ratio gives a box of `flexbox` and
/// `layout` along `axis` is no smaller than its content, as the automatic
/// minimum of css-sizing-4 §5.1 ("Automatic content-based minimum sizes") has
/// it: where the minimum along `axis` is `auto` and the box is no scroll
/// container and clips nothing. Out of line, as few boxes have a ratio.
noinline fn hasContentFloor(comptime axis: Axis, flexbox: *const Tape.RareLayout, layout: *const Tape.Layout) bool {
    return !flexbox.isReplaced() and hasAutomaticMinimum(axis, flexbox, layout);
}

/// Whether the least size of a flex item of `flexbox` and `layout` along
/// `axis` is the one its content gives it (css-flexbox-1 §4.5).
fn hasAutomaticMinimum(comptime axis: Axis, flexbox: *const Tape.RareLayout, layout: *const Tape.Layout) bool {
    return axis.minimum(flexbox) == .auto and layout.scroll == .none and flexbox.context != .scroll_container;
}

/// Whether the flex base size of an item of `flexbox` and `layout` along
/// `axis` is what its content gives it, which the item's aspect ratio
/// replaces (css-flexbox-1 §9.2 step 3 B).
fn hasAutomaticBase(comptime axis: Axis, flexbox: *const Tape.RareLayout, layout: *const Tape.Layout) bool {
    return switch (flexbox.flex.basis) {
        .content => true,
        .auto => axis.sizing(layout) == .fit,
        .fixed, .percent, .min_content, .max_content, .fit_content => false,
    };
}

/// The passes over one tape, with the leaf callback and its context. With
/// `flexible` false they never look for a flexbox, which a tape that
/// declares none does not need.
///
/// Modelled on std/sort.zig, which takes a context and a comptime function
/// that receives it, as `run` takes `context` and `leafSize`.
fn Pass(
    comptime flexible: bool,
    comptime gridded: bool,
    comptime corners: Corners,
    comptime Error: type,
    comptime Context: type,
    comptime leafSize: fn (Context, node: Tape.Node, width: ?f32) Error!geometry.Size,
) type {
    return struct {
        /// Where the pass lies in memory. The loops over items call the
        /// methods that stay out of line through it, so that nothing takes
        /// the address of the copy they work with.
        whole: if (flexible) *const Self else void = if (flexible) undefined else {},
        columns: Columns,
        context: Context,
        scale: f32,
        /// What layout keeps for the tape's rare layouts and grids, whose grid
        /// layouts and items a grid reads. Undefined on a tape with neither.
        scratch: *Tape.LayoutScratch,
        /// What layout keeps for the tape's tables, or null on a tape with
        /// none, which every pass asks first. Passes of rows and columns
        /// have none, so that they carry nothing more than they did.
        tables: if (flexible) ?*css_table.Scratch else void,
        /// Whether an element's padding has a share of its containing
        /// block's width, or a size is a calculation, both of which
        /// `resolveShares` resolves.
        has_shares: if (flexible) bool else void,
        /// What passes of rows and columns hand to a call out of line, since
        /// taking the address of the pass would cost their loops registers.
        tape: if (flexible) void else *const Tape,
        /// Where each leaf's corner goes, by its node, in passes that
        /// write them into the context's column, which has one for each node.
        corner_column: if (corners == .column) [*]LineCache.Corner else void = if (corners == .column) undefined else {},

        // A method that is called out of line takes the pass by pointer, since
        // a call by value copies all of it, some 250 bytes. The loops over
        // the items of a line and what they inline take it by value, which
        // lets LLVM keep the columns in registers as long as nothing takes
        // the copy's address, as a call by pointer does.
        const Self = @This();

        /// Whether the boxes may have a vertical writing mode, which only the
        /// passes that stand in for the program's lay out.
        const can_turn = flexible and leaf_callback.isNested(Context);

        /// A copy for one pass down or up the tape. It comes from memory
        /// where the pass lies there, so that no register holds a column for
        /// the pass after this one.
        inline fn fresh(pass: Self) Self {
            return if (flexible) pass.whole.* else pass;
        }

        /// The pass going up, over the elements from `begin` up to `end`,
        /// which hold whole subtrees. It leaves in each `rect` the extent
        /// the element's own rule gives it before its parent has a say: the
        /// whole of it for `fit` and `fixed`, the least it can be for
        /// `grow`, and what `fit` would take for `percent`, between its
        /// minimum and its maximum. Returns the content and padding of the
        /// element at `begin`. `context` is the one `pass` holds, handed over
        /// as `run` received it, which calls a leaf with it and copies
        /// nothing.
        fn measure(pass: Self, comptime axis: Axis, begin: usize, end: usize, context: Context) Error!f32 {
            const columns = pass.columns;
            var padded: f32 = 0;
            var i = end;
            while (i > begin) {
                i -= 1;
                // Every walk over children steps through `end`, and one that
                // did not move forward would never finish.
                assert(columns.end[i] > i);
                assert(columns.end[i] <= columns.end.len);
                const layout = &columns.layout[i];
                const rect = &columns.rect[i];
                const rare = if (flexible) columns.flexbox[i] else Tape.RareLayout.none;
                const has_flexbox = flexible and rare != Tape.RareLayout.none;
                if (flexible and pass.tables != null and pass.isTableBox(i)) {
                    @branchHint(.unlikely);
                    padded = try pass.whole.measureTable(axis, i);
                    continue;
                }
                const measured = switch (columns.kind[i]) {
                    .box, .icon => if (gridded and columns.isGridRoot(i))
                        try pass.gridContent(axis, i)
                    else if (has_flexbox) (if (columns.end[i] == i + 1) pass.childlessContent(axis, i) else if (axis == .horizontal and columns.isWrappedColumn(i)) try pass.columnsContent(i) else try pass.ownContent(axis, i)) else contentExtent(flexible, axis, columns, i) orelse try pass.flexContent(axis, i),
                    .slot, .text => try pass.leafContent(axis, i, context),
                };
                // A grid still places its items, and a leaf still sizes
                // itself, inside an element whose size is contained. Only an
                // element with a rare layout record is one, or is a picture.
                var content = measured;
                if (has_flexbox and pass.columns.asks(i)) {
                    @branchHint(.unlikely);
                    content = try pass.contentInstead(axis, i, &columns.rare_layouts[rare], measured);
                }
                const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
                padded = content + padding;
                axis.extent(rect).* = if (has_flexbox) try pass.heldExtent(axis, i, &columns.rare_layouts[rare], padding, padded, context) else try pass.extentOf(axis, i, padding, padded, context);
            }
            // What a root that grows or is a percent takes where the space
            // has no bound.
            const root = &columns.layout[begin];
            if (axis.scrolls(root.scroll) and axis.sizing(root) != .fit) return axis.leading(root.padding) + axis.trailing(root.padding);
            // `extentOf` alone counts the content of a leaf of a percent width.
            if (!flexible and axis == .horizontal and root.width == .percent) return axis.extent(&columns.rect[begin]).*;
            return padded;
        }

        /// The extent that the size of element `i` gives it along `axis`, whose
        /// padding is `padding`, and `padded` with its content. `context` is
        /// what `measure` takes.
        inline fn extentOf(pass: anytype, comptime axis: Axis, i: usize, padding: f32, padded: f32, context: Context) Error!f32 {
            const layout = &pass.columns.layout[i];
            return switch (axis.sizing(layout)) {
                .fit => |fit| atLeast(atMost(padded, fit.max), fit.min),
                // Only here does a scroll container's content count, since
                // the others are no smaller where they scroll.
                .grow => if (axis.scrolls(layout.scroll)) padding else padded,
                .fixed => |length| fixed: {
                    if (flexible and axis == .vertical and padded > length) {
                        @branchHint(.unlikely);
                        pass.noteSpill(i, padded - length);
                    }
                    break :fixed atLeast(length, padding);
                },
                // A share of what the content decides counts as `auto`
                // (css-sizing-3 §5.2.1). A table takes the least of its
                // columns, which `tableExtent` gives it.
                .percent => if (flexible or axis == .vertical) @max(padded, 0) else try percentWidth(pass.tape, i, padded, context),
                // Only an element with a rare layout record sizes to its
                // content so.
                .min_content, .max_content, .fit_content => if (flexible) try pass.intrinsicExtent(axis, i, padded) else unreachable,
            };
        }

        /// What `measure` does for table `i`, whose box holds its columns and
        /// its rows: leaves its extent, and returns its content and padding.
        /// Out of line, as few tapes have a table.
        noinline fn measureTable(pass: *const Self, comptime axis: Axis, i: usize) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[i];
            if (i == 0) pass.scratch.has_late_root = true;
            const content = try pass.containedOr(axis, i, try pass.tableContent(axis, i));
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            const padded = content + padding;
            const held = try pass.heldExtent(axis, i, columns.rareLayoutOf(i), padding, padded, pass.context);
            const given = pass.tableExtent(axis, i, if (axis == .horizontal and pass.isEndlessTable(i)) css_table.endless else held);
            axis.extent(&columns.rect[i]).* = given;
            if (axis == .horizontal) pass.tables.?.tableOf(i).measured_width = given;
            return padded;
        }

        /// `content`, what the children or the text of element `i` need along
        /// `axis`, or what stands for it where the element is a picture or its
        /// size is contained.
        inline fn containedOr(pass: anytype, comptime axis: Axis, i: usize, content: f32) Error!f32 {
            if (!flexible or !pass.columns.asks(i)) return content;
            return pass.contentInstead(axis, i, pass.columns.rareLayoutOf(i), content);
        }

        /// `containedOr` for element `i` of `flexbox`, which `Columns.asks` has
        /// asked. A picture and what stands before one make no call.
        inline fn contentInstead(pass: anytype, comptime axis: Axis, i: usize, flexbox: *const Tape.RareLayout, content: f32) Error!f32 {
            if (flexbox.isReplaced()) return pass.columns.naturalContent(axis, flexbox);
            if (pass.columns.asked != Columns.asks_all) return content;
            const contained = pass.whole.columns.containedContent(axis, flexbox) orelse return content;
            return if (gridded and contained == 0) try pass.whole.bareContent(axis, i) else contained;
        }

        /// `extent`, what the pass going up gives element `i` along `axis`,
        /// whose limits there `isLateLimit` names, held to those that are
        /// sizes of content. Notes both kinds in the scratch.
        fn noteLateLimits(pass: *const Self, comptime axis: Axis, i: usize, padded: f32, extent: f32) Error!f32 {
            const flexbox = pass.columns.rareLayoutOf(i);
            if (axis == .vertical and pass.hasSharedLimit(i)) {
                pass.scratch.has_height_share = true;
                pass.scratch.has_late_limit = true;
            }
            if (!isContentLimit(axis.minimum(flexbox)) and !isContentLimit(axis.maximum(flexbox))) return extent;
            pass.scratch.has_content_limit = true;
            pass.scratch.has_late_limit = true;
            if (i == 0) pass.scratch.has_late_root = true;
            // What measures the element reads its extent.
            axis.extent(&pass.columns.rect[i]).* = extent;
            const is_leaf = pass.columns.kind[i] == .text or pass.columns.kind[i] == .slot;
            const is_unmeasured = axis == .horizontal and is_leaf and switch (pass.columns.layout[i].width) {
                .fixed, .grow => true,
                .fit, .percent, .min_content, .max_content, .fit_content => false,
            };
            return try pass.clampContent(axis, i, null, if (is_unmeasured) null else padded, extent);
        }

        /// Notes for paint and the hit test that the content of element `i` reaches
        /// `length` past the height it declares, over what follows, unless `i` clips
        /// it or it is no more than what rounds away.
        noinline fn noteSpill(pass: anytype, i: usize, length: f32) void {
            if (length <= 1 or pass.columns.layout[i].scroll != .none or pass.columns.rareLayoutOf(i).context == .scroll_container) return;
            pass.scratch.has_spill = true;
            pass.scratch.may_overlap = true;
            // The first test of whether elements lie over each other asks for it.
            pass.scratch.has_block = true;
        }

        /// What `extentOf` gives element `i` whose width is a percent, in
        /// passes of rows and columns, where `leafContent` left a leaf's content
        /// out of `padded`. Out of line, so that `measure` holds nothing for it.
        noinline fn percentWidth(tape: *const Tape, i: usize, padded: f32, context: Context) Error!f32 {
            return switch (tape.nodes.items(.kind)[i]) {
                .box, .icon => @max(padded, 0),
                .text, .slot => @max(padded + (try leafSize(context, @fromBackingInt(@intCast(i)), null)).w, 0),
            };
        }

        /// What a leaf needs along `axis` inside its padding.
        inline fn leafContent(pass: Self, comptime axis: Axis, i: usize, context: Context) Error!f32 {
            const layout = &pass.columns.layout[i];
            const node: Tape.Node = @fromBackingInt(@intCast(i));
            return switch (axis) {
                .horizontal => switch (layout.width) {
                    .fit => (try leafSize(context, node, null)).w,
                    // Passes of plain rows and columns ask a leaf of a
                    // percent width in `extentOf`, and only an element with
                    // a rare layout record has a size of content, so that
                    // their switch tests one tag.
                    .percent => if (flexible) (try leafSize(context, node, null)).w else 0,
                    .min_content, .max_content, .fit_content => if (flexible) (try leafSize(context, node, null)).w else unreachable,
                    .grow, .fixed => 0,
                },
                .vertical => (try leafSize(
                    context,
                    node,
                    @max(pass.columns.rect[i].w - layout.padding.left - layout.padding.right, 0),
                )).h,
            };
        }

        /// The extent of element `i`, which declared a flexbox, from `extent`,
        /// which its size alone gives: with `box_sizing`, the aspect ratio and the
        /// limits that do not need the parent. Inline, as `crossSize` is, since its
        /// call costs more than its body.
        inline fn ownExtent(pass: *const Self, comptime axis: Axis, i: usize, extent: f32) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(i);
            const layout = &columns.layout[i];
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            return columns.clampResolved(axis, flexbox, padding, null, pass.sizedExtent(axis, i, flexbox, padding, extent));
        }

        /// `ownExtent` of what `extentOf` gives, for the pass going up, which
        /// also holds the element to a limit that is a size of content. Most
        /// boxes have no limit, and ask no more than that. `flexbox` is the
        /// element's rare layout record, which the pass has read the place
        /// of. The sizes most boxes have ask for the size once.
        inline fn heldExtent(pass: *const Self, comptime axis: Axis, i: usize, flexbox: *const Tape.RareLayout, padding: f32, padded: f32, context: Context) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[i];
            const sized = switch (axis.sizing(layout)) {
                .fixed => |length| fixed: {
                    const extent = length + boxExtra(flexbox, padding);
                    if (axis == .vertical and padded > extent) {
                        @branchHint(.unlikely);
                        pass.noteSpill(i, padded - extent);
                    }
                    break :fixed extent;
                },
                .fit => |fit| fit: {
                    const extent = atLeast(atMost(padded, fit.max), fit.min);
                    if (!flexbox.isDerived()) break :fit extent;
                    break :fit if (axis == .horizontal) try pass.derivedWidth(i, extent) else pass.derivedHeight(i, extent);
                },
                .grow => if (axis.scrolls(layout.scroll)) padding else padded,
                .percent, .min_content, .max_content, .fit_content => share: {
                    const extent = try pass.extentOf(axis, i, padding, padded, context);
                    break :share if (axis == .horizontal) try pass.sizedExtent(axis, i, flexbox, padding, extent) else pass.sizedExtent(axis, i, flexbox, padding, extent);
                },
            };
            const held = columns.clampResolved(axis, flexbox, padding, null, sized);
            if (axis.minimum(flexbox) == .auto and axis.maximum(flexbox) == .auto) return held;
            if (axis == .vertical and padded > held) pass.noteSpill(i, padded - held);
            return if (isLateLimit(axis.minimum(flexbox)) or isLateLimit(axis.maximum(flexbox))) try pass.noteLateLimits(axis, i, padded, held) else held;
        }

        /// The extent of element `i` from `extent`, as `ownExtent` gives it
        /// before the limits, whose clamp takes a length no larger than
        /// `padding` to it. `flexbox` is the element's rare layout record.
        inline fn sizedExtent(pass: *const Self, comptime axis: Axis, i: usize, flexbox: *const Tape.RareLayout, padding: f32, extent: f32) if (axis == .horizontal) Error!f32 else f32 {
            return switch (axis.sizing(&pass.columns.layout[i])) {
                .fixed => |length| length + boxExtra(flexbox, padding),
                .fit => if (!flexbox.isDerived()) extent else if (axis == .horizontal) try pass.derivedWidth(i, extent) else pass.derivedHeight(i, extent),
                .grow => extent,
                // A share of a width not known counts as `auto`.
                .percent => if (!flexbox.isDerived())
                    extent
                else if (pass.scratch.has_calculation)
                    (if (axis == .horizontal) try pass.derivedShare(axis, i, extent) else pass.derivedShare(axis, i, extent))
                else if (axis == .horizontal) try pass.widthByRatio(i, extent) else extent,
                // A size of content is the size its ratio gives the box
                // from its other size (css-sizing-4 §5.1).
                .min_content, .max_content, .fit_content => if (!flexbox.isDerived()) extent else if (axis == .horizontal) try pass.derivedWidth(i, extent) else pass.derivedHeight(i, extent),
            };
        }

        /// The width of element `i`, whose width is `auto` or a size of its
        /// content, from `extent`, which its content gives it, by its aspect
        /// ratio and then by a `calc-size()`, one of which it has. Out of
        /// line, as few boxes have either.
        noinline fn derivedWidth(pass: *const Self, i: usize, extent: f32) Error!f32 {
            var own = extent;
            if (pass.columns.rareLayoutOf(i).aspect_ratio > 0) {
                own = try pass.widthByRatio(i, extent);
                if (i != 0) {
                    // `placeFitted` then looks for it in its column.
                    const n = pass.scratch.parents[i];
                    if (pass.columns.isFitted(n, i)) pass.scratch.ratio_container.add(n);
                }
            }
            return pass.calculatedSize(.horizontal, i, own);
        }

        /// `extent` for element `i`, whose size along `axis` is a share, or
        /// `stretch` in a calculation, of a size that is not known.
        noinline fn derivedShare(pass: *const Self, comptime axis: Axis, i: usize, extent: f32) if (axis == .horizontal) Error!f32 else f32 {
            const flexbox = pass.columns.rareLayoutOf(i);
            if (isOverStretch(@field(pass.columns.lengthsOf(flexbox).calculations, @tagName(axis.names().size)))) return pass.calculated(axis, axis.names().size, i, null, extent);
            return if (axis == .horizontal and flexbox.aspect_ratio > 0) try pass.widthByRatio(i, extent) else extent;
        }

        /// `derivedWidth` for the height.
        noinline fn derivedHeight(pass: *const Self, i: usize, extent: f32) f32 {
            const own = if (pass.columns.rareLayoutOf(i).aspect_ratio > 0) pass.heightByRatio(i, extent) else extent;
            return pass.calculatedSize(.vertical, i, own);
        }

        /// `calculated` for the size of element `i` while its container is
        /// measured, which knows no length for a percentage to be of. It
        /// keeps `extent` in the place of the size's length for `keywordSize`.
        fn calculatedSize(pass: *const Self, comptime axis: Axis, i: usize, extent: f32) f32 {
            const flexbox = pass.columns.rareLayoutOf(i);
            const which = comptime axis.names().size;
            if (!pass.columns.lengthsOf(flexbox).calculations.isOverContent(which)) return extent;
            @field(pass.scratch.resolved_lengths.items[flexbox.lengths], @tagName(which)) = extent;
            return pass.calculated(axis, which, i, null, extent);
        }

        /// The size along `axis` that the content of element `i` gives it
        /// under its `calc-size()`, which the pass going up kept, or null where
        /// it has none.
        fn keywordSize(pass: *const Self, comptime axis: Axis, i: usize) ?f32 {
            const flexbox = pass.columns.rareLayoutOf(i);
            const lengths = pass.columns.lengthsOf(flexbox);
            const which = comptime axis.names().size;
            if (!lengths.calculations.isOverContent(which)) return null;
            // The padding that is a share of the container's width came since.
            const added = if (axis == .horizontal) flexbox.padding_added.left + flexbox.padding_added.right else 0;
            return @field(lengths, @tagName(which)) + added;
        }

        /// `extent`, the border box of element `i` along `axis` as a size of
        /// content or an automatic minimum gives it, as the `calc-size()` of
        /// `which` makes it, or as it is where that is none (css-sizing-4
        /// §7). A percentage is of `basis`, and nothing while that is not
        /// known. Out of line, as few boxes have one.
        noinline fn calculated(pass: *const Self, comptime axis: Axis, comptime which: style.Calculations.Name, i: usize, basis: ?f32, extent: f32) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(i);
            const calculation = @field(columns.lengthsOf(flexbox).calculations, @tagName(which)) orelse return extent;
            const sides = columns.layout[i].padding;
            const padding = axis.leading(sides) + axis.trailing(sides);
            const extra = boxExtra(flexbox, padding);
            return @max(calculation.resolveContent(basis orelse 0, extent - extra) + extra, padding);
        }

        /// The width of element `i`, which has an aspect ratio and a width
        /// of `auto` or of its content, from `extent`, which its content
        /// gives it: what the ratio makes of a definite height, and no less
        /// than its min-content width where `hasContentFloor` says so
        /// (css-sizing-4 §5.1). Out of line, as few boxes have a ratio.
        noinline fn widthByRatio(pass: *const Self, i: usize, extent: f32) Error!f32 {
            pass.noteRatio(.horizontal, i);
            const ratio = pass.transferred(.horizontal, i) orelse pass.stretchedInRow(i) orelse {
                const flexbox = pass.columns.rareLayoutOf(i);
                // Few boxes with a ratio have a limit to send across.
                const has_least = flexbox.min_height != .auto and (flexbox.min_height != .fixed or flexbox.min_height.fixed > 0);
                if (!has_least and flexbox.max_height == .auto) return extent;
                return pass.columns.transferLimits(pass.scratch, i, .{}).hold(extent);
            };
            return if (hasContentFloor(.horizontal, pass.columns.rareLayoutOf(i), &pass.columns.layout[i])) @max(ratio, pass.calculated(.horizontal, .min_width, i, null, try pass.leastContent(i))) else ratio;
        }

        /// The height that the aspect ratio of element `i` makes of its
        /// width, where its height is `auto` or a size of its content, which
        /// are one height (css-sizing-3 §3.1), and no less than `extent`,
        /// which its content gives it, where `hasContentFloor` says so.
        noinline fn heightByRatio(pass: *const Self, i: usize, extent: f32) f32 {
            pass.noteRatio(.vertical, i);
            const ratio = pass.transferred(.vertical, i) orelse return extent;
            if (!hasContentFloor(.vertical, pass.columns.rareLayoutOf(i), &pass.columns.layout[i])) return ratio;
            // The least content of a column that wraps is its largest item
            // (css-flexbox-1 §9.9.1).
            const least = if (pass.columns.isWrappedColumn(i)) pass.columns.largestItem(i) else extent;
            return @max(pass.calculated(.vertical, .min_height, i, null, least), ratio);
        }

        /// Notes element `i`, whose aspect ratio gives it a size along `axis`,
        /// for the flex container that shares out its space along `axis`
        /// among its items, where the ratio has a say in what the item
        /// starts from or in its automatic minimum, as `prepareRatios` has
        /// it.
        inline fn noteRatio(pass: *const Self, comptime axis: Axis, i: usize) void {
            if (i == 0) return;
            const columns = pass.columns;
            const n = pass.scratch.parents[i];
            if (columns.layout[n].direction != axis.direction()) return;
            const flexbox = columns.rareLayoutOf(i);
            const layout = &columns.layout[i];
            if (hasAutomaticBase(axis, flexbox, layout) or hasAutomaticMinimum(axis, flexbox, layout)) pass.scratch.ratio_container.add(n);
        }

        /// The width that the aspect ratio of element `i` makes of the height its
        /// parent stretches it to, where the parent is a flex row that
        /// `stretchedHeight` finds a definite height in, or null. An item measured
        /// so adds that width to the content of its row (css-flexbox-1 §9.8 and
        /// §9.9.1). A percent margin counts for nothing here.
        fn stretchedInRow(pass: Self, i: usize) ?f32 {
            if (!flexible or i == 0) return null;
            switch (pass.columns.rareLayoutOf(i).flex.basis) {
                .auto, .content => {},
                .fixed, .percent, .min_content, .max_content, .fit_content => return null,
            }
            return pass.columns.widthOfRatio(i, pass.columns.stretchedHeight(pass.scratch, i, null) orelse return null);
        }

        /// What element `i`, which has an aspect ratio, adds to the
        /// min-content width of its container, from `own`, which its
        /// content and its width give: a width that the ratio makes of a
        /// definite height, that of a row it is stretched to too, is its
        /// min-content width (css-sizing-4 §5.1), and no less than its
        /// content where `hasContentFloor` says so. A `calc-size()` makes its
        /// own of what comes of that. Out of line, as few boxes have either.
        noinline fn derivedContribution(pass: *const Self, i: usize, own: f32) f32 {
            const flexbox = pass.columns.rareLayoutOf(i);
            const width = pass.columns.layout[i].width;
            // A share of a width not known yet is of zero for a picture, which
            // may then be as narrow as its container (css-sizing-3 §5.2.2),
            // unless the share is of what its own mode has as a height.
            if (flexbox.isReplaced() and (width == .percent or flexbox.max_width == .percent) and !(can_turn and flexbox.writingMode().isOrthogonal(frameOf(pass.scratch)))) {
                const padding = pass.paddingAcross(i);
                const sized = if (width == .percent) pass.columns.shareOf(.horizontal, .width, flexbox, width.percent, 0, padding) else own;
                return pass.columns.clampLimits(.horizontal, flexbox, padding, 0, sized);
            }
            switch (width) {
                .fit, .percent, .min_content => {},
                // `own` is what the pass going up made of these.
                .max_content => if (pass.keywordSize(.horizontal, i) != null) return own,
                .fit_content => |limit| if (isFixedLimit(limit) and pass.keywordSize(.horizontal, i) != null) return own,
                .grow, .fixed => return own,
            }
            const contribution = if (flexbox.aspect_ratio <= 0)
                own
            else if (pass.transferred(.horizontal, i) orelse pass.stretchedInRow(i)) |ratio|
                (if (hasContentFloor(.horizontal, flexbox, &pass.columns.layout[i])) @max(pass.calculated(.horizontal, .min_width, i, null, own), ratio) else ratio)
            else limited: {
                if (gridded and pass.columns.layout[i].height == .percent) pass.scratch.waits_for_rows = true;
                break :limited pass.columns.transferLimits(pass.scratch, i, .{}).hold(own);
            };
            return pass.calculated(.horizontal, .width, i, null, contribution);
        }

        /// The extent that the aspect ratio of element `i` gives it along
        /// `axis` from its size along the other, as CSS Box Sizing Level 4
        /// section 6 transfers it, or null when it has none: a width from a
        /// height that is definite, and a height from the width, which is
        /// final before any height is measured.
        fn transferred(pass: *const Self, comptime axis: Axis, i: usize) ?f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(i);
            if (flexbox.aspect_ratio <= 0) return null;
            return switch (axis) {
                .horizontal => switch (columns.layout[i].height) {
                    // The height its limits leave it is the one that
                    // transfers (css-sizing-4 §5.1, CSS 2.2 §10.7).
                    .fixed, .percent => columns.widthOfRatio(i, columns.definiteHeight(pass.scratch, i) orelse return null),
                    .fit, .grow, .min_content, .max_content, .fit_content => null,
                },
                .vertical => css_ratio.heightOf(flexbox, columns.lengthsOf(flexbox), columns.layout[i].padding, columns.rect[i].w),
            };
        }

        /// What a percent margin of a child of `n` is a fraction of: the
        /// width of the content box of `n`, or null while it is not known.
        fn marginBasis(pass: Self, comptime axis: Axis, n: usize, inner: ?f32) ?f32 {
            return switch (axis) {
                .horizontal => inner,
                .vertical => blk: {
                    const padding = pass.columns.layout[n].padding;
                    break :blk @max(pass.columns.rect[n].w - padding.left - padding.right, 0);
                },
            };
        }

        /// The margins of `c` before and after it along `axis`, with
        /// `auto` as nothing.
        fn margins(pass: Self, comptime axis: Axis, c: usize, basis: ?f32) f32 {
            if (pass.columns.flexbox[c] == Tape.RareLayout.none) return 0;
            const flexbox = pass.columns.rareLayoutOf(c);
            return pass.columns.marginOn(flexbox, axis.before(), basis, 0) + pass.columns.marginOn(flexbox, axis.after(), basis, 0);
        }

        /// What the children of `n`, which lays out by flexbox, need along
        /// `axis`, as CSS Flexible Box Layout section 9.9 sizes a container
        /// by its content: along the direction, every child on one line;
        /// across it, the lines that the pass along the direction made, or
        /// the largest child where that pass has not run yet.
        fn flexContent(noalias pass: *const Self, comptime axis: Axis, n: usize) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[n];
            if (columns.rareLayoutOf(n).wrap != .nowrap) {
                @branchHint(.unlikely);
                if (try pass.wrappedContent(axis, n)) |content| return content;
            }
            const basis = pass.marginBasis(axis, n, null);
            if (layout.direction == axis.direction()) return pass.sumContent(axis, n, basis);
            return pass.acrossContent(axis, n, basis);
        }

        /// What the items of `n` need across its direction on one line.
        inline fn acrossContent(pass: *const Self, comptime axis: Axis, n: usize, basis: ?f32) f32 {
            const columns = pass.columns;
            if (flexible and axis == .horizontal and (pass.scratch.has_baseline_item or columns.layout[n].align_cross.isBaseline())) {
                @branchHint(.unlikely);
                return pass.whole.edgesContent(n, basis);
            }
            var line: LineCross = .{};
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) pass.addToLine(axis, n, c, basis, null, false, &line);
            return line.total();
        }

        /// `acrossContent` of a column whose items may line their edges up,
        /// which may push one of them out past the widest.
        noinline fn edgesContent(pass: *const Self, n: usize, basis: ?f32) f32 {
            const columns = pass.columns;
            var line: LineCross = .{};
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) pass.addToColumn(n, c, basis, null, false, &line);
            return line.total();
        }

        /// What the items of `n` need on one line along its direction.
        inline fn sumContent(pass: *const Self, comptime axis: Axis, n: usize, basis: ?f32) Error!f32 {
            const columns = pass.columns;
            // The length of a sum with a share, which is of nothing here, can
            // be negative.
            const gap = atLeast(columns.layout[n].gap, 0);
            var result: f32 = 0;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (c != n + 1) result += gap;
                result += try pass.mainContribution(axis, c, basis);
            }
            return result;
        }

        /// `flexContent` of `n`, which wraps, or null where its lines count
        /// for nothing: across, a row is as wide as its items on one line,
        /// and `columnsContent` measured a column on the way up, since a
        /// measure of widths alone has no heights to break its lines by.
        /// Out of line, as few containers wrap.
        noinline fn wrappedContent(pass: *const Self, comptime axis: Axis, n: usize) Error!?f32 {
            const columns = pass.columns;
            const basis = pass.marginBasis(axis, n, null);
            const is_balanced = columns.rareLayoutOf(n).wrap.isBalanced();
            if (columns.layout[n].direction == .row) {
                if (axis == .vertical) return pass.linesContent(.vertical, n, basis);
                return if (is_balanced and columns.leastLines(n) > 1) try pass.balancedContent(.horizontal, n, basis) else null;
            }
            if (!columns.isFlexColumn(n)) return null;
            if (axis == .vertical) return if (is_balanced) try pass.balancedContent(.vertical, n, basis) else try pass.longestLine(n, basis);
            if (columns.layout[n].width != .fit) return null;
            const padding = columns.layout[n].padding;
            return @max(columns.rect[n].w - padding.left - padding.right, 0);
        }

        /// What the children of element `n`, which declared a flexbox
        /// record, need along `axis`: as blocks when it stacks them, and as
        /// flex items otherwise. Nothing of a subgrid, which the grid around it
        /// measures after it.
        fn ownContent(noalias pass: *const Self, comptime axis: Axis, n: usize) Error!f32 {
            if (gridded and pass.columns.isSubgrid(n)) return 0;
            return if (pass.columns.isBlock(n)) pass.blockContent(axis, n) else pass.flexContent(axis, n);
        }

        /// The height of the content of `n`, a column that wraps: its
        /// longest line, where its maximum height breaks them, and all of
        /// its items otherwise (css-flexbox-1 §9.9.1). Out of line, as few
        /// columns wrap.
        noinline fn longestLine(pass: Self, n: usize, basis: ?f32) Error!f32 {
            const columns = pass.columns;
            const whole = try pass.sumContent(.vertical, n, basis);
            const inner = columns.lineRoom(pass.scratch, n) orelse return whole;
            if (whole <= inner or columns.definiteHeight(pass.scratch, n) != null) return whole;
            const gap = atLeast(columns.layout[n].gap, 0);
            var longest: f32 = 0;
            var used: f32 = 0;
            var is_empty = true;
            var items: Items = .init(columns, n);
            while (items.next()) |c| {
                const outer = try pass.mainContribution(.vertical, c, basis);
                used = if (is_empty or used + gap + outer > inner + wrap.tolerance) outer else used + gap + outer;
                is_empty = false;
                longest = @max(longest, used);
            }
            return longest;
        }

        /// The max-content width of the content of `n`, a column that
        /// wraps: its lines side by side, each as wide as its widest item,
        /// where a definite height or a maximum breaks them, and one line
        /// otherwise (css-flexbox-1 §9.9.1). The heights that break them
        /// come from laying the items out at their max-content widths. Out
        /// of line, as few columns wrap.
        noinline fn columnsContent(pass: Self, n: usize) Error!f32 {
            const columns = pass.columns;
            const room = columns.lineRoom(pass.scratch, n);
            const is_balanced = columns.rareLayoutOf(n).wrap.isBalanced();
            if (room == null and (!is_balanced or columns.leastLines(n) < 2)) return pass.acrossContent(.horizontal, n, null);
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                columns.rect[c].x = 0;
                // A line is as wide as its items were before their edges
                // moved to device pixels.
                const exact = columns.rect[c].w;
                try pass.arrange(.horizontal, c, columns.end[c]);
                columns.rect[c].w = exact;
                _ = try pass.measure(.vertical, c, columns.end[c], pass.context);
            }
            try pass.breakColumn(n, room orelse try pass.whole.balancedContent(.vertical, n, pass.marginBasis(.vertical, n, null)));
            const width = pass.linesContent(.horizontal, n, null);
            // The pass down across starts from what the pass going up left.
            c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (columns.end[c] > c + 1) _ = try pass.measure(.horizontal, c + 1, columns.end[c], pass.context);
            }
            return width;
        }

        /// Leaves in the position across of each item of column `n` the line
        /// it is on in a content box `inner` high, by its hypothetical height
        /// (css-flexbox-1 §9.3), and gives an item with a ratio the width
        /// that its height makes once it takes its part of the line.
        fn breakColumn(pass: Self, n: usize, inner: f32) Error!void {
            const columns = pass.columns;
            const basis = pass.marginBasis(.vertical, n, null);
            const gap = pass.mainGap(n, inner);
            const is_balanced = columns.rareLayoutOf(n).wrap.isBalanced();
            var items: Items = .init(columns, n);
            if (is_balanced) try pass.whole.balanceColumn(n, items, gap, inner, basis);
            var first = items;
            var index: f32 = 0;
            var count: u32 = 0;
            var used: f32 = 0;
            var grow: f32 = 0;
            while (true) {
                const at = items;
                const c = items.next() orelse break;
                const outer = if (is_balanced) columns.rect[c].h + pass.margins(.vertical, c, basis) else try pass.lineHeight(n, c, inner, basis);
                if (count > 0 and if (is_balanced) columns.rect[c].x != index else used + gap + outer > inner + wrap.tolerance) {
                    try pass.widenRatios(first, count, inner - used, grow);
                    first = at;
                    index += 1;
                    count = 0;
                    grow = 0;
                }
                used = if (count == 0) outer else used + gap + outer;
                grow += columns.rareLayoutOf(c).flex.grow;
                count += 1;
                columns.rect[c].x = index;
            }
            try pass.widenRatios(first, count, inner - used, grow);
        }

        /// `balanceLines` of `items`, those of column `n`, for `breakColumn`, by
        /// the heights that `lineHeight` leaves in them.
        noinline fn balanceColumn(pass: *const Self, n: usize, items: Items, gap: f32, inner: f32, basis: ?f32) Error!void {
            const balance = try pass.balanceOf();
            const mark = balance.sizes.items.len;
            defer balance.sizes.shrinkRetainingCapacity(mark);
            var each = items;
            while (each.next()) |c| {
                const outer = try pass.lineHeight(n, c, inner, basis);
                try balance.sizes.append(pass.scratch.gpa, @max(outer, 0));
            }
            pass.setLines(.horizontal, items, try pass.divideLines(n, balance.sizes.items[mark..], gap, inner));
        }

        /// The hypothetical height of item `c` of column `n` with its
        /// margins, in a content box `inner` high, which it leaves in the
        /// item's extent without them.
        fn lineHeight(pass: Self, n: usize, c: usize, inner: f32, basis: ?f32) Error!f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const layout = &columns.layout[c];
            const margins_down = pass.margins(.vertical, c, basis);
            const height = if (flexbox.flex.basis == .auto and layout.height == .percent and pass.isShareDefinite(.vertical, n)) share: {
                const padding = layout.padding.top + layout.padding.bottom;
                break :share columns.clampLimits(.vertical, flexbox, padding, inner, columns.shareOf(.vertical, .height, flexbox, layout.height.percent, inner, padding));
            } else try pass.mainContribution(.vertical, c, basis) - margins_down;
            columns.rect[c].h = height;
            return height + margins_down;
        }

        /// Gives each of the `count` items from `first`, a line of a column
        /// with `free` space and the factors `grow`, that has a ratio and an
        /// automatic width the width its flexed height makes
        /// (css-flexbox-1 §9.8, css-sizing-4 §5.1).
        fn widenRatios(pass: Self, first: Items, count: u32, free: f32, grow: f32) Error!void {
            const columns = pass.columns;
            var items = first;
            for (0..count) |_| {
                const c = items.next().?;
                const flexbox = columns.rareLayoutOf(c);
                if (flexbox.aspect_ratio <= 0 or columns.layout[c].width != .fit) continue;
                const part = if (free > 0 and grow > 0) free * flexbox.flex.grow / @max(grow, 1) else 0;
                const width = columns.widthOfRatio(c, columns.rect[c].h + part);
                columns.rect[c].w = if (hasContentFloor(.horizontal, pass.columns.rareLayoutOf(c), &pass.columns.layout[c])) @max(width, try pass.leastContent(c)) else width;
            }
        }

        /// `ownContent` of element `n`, which has no children: nothing,
        /// as a block or as a flex container. Down, a block still offers
        /// its parent's stack whether its margins collapse through it, as
        /// `blockHeight` would have left in its entry. Most such blocks
        /// have a height that no margin collapses through, which one test
        /// of it finds, so that a page of empty blocks walks no stack and
        /// reads no record for them, as `std.sort.pdq` sorts a short range
        /// by insertion without choosing a pivot.
        inline fn childlessContent(pass: *const Self, comptime axis: Axis, n: usize) f32 {
            if (axis == .vertical) {
                switch (pass.columns.layout[n].height) {
                    .fixed => |length| if (length > 0) return 0,
                    .fit => |fit| if (fit.min > 0) return 0,
                    .grow, .percent, .min_content, .max_content, .fit_content => {},
                }
                pass.markThrough(n);
            }
            return 0;
        }

        /// Notes in the entry of block `n`, which has no children and a
        /// height that lets margins collapse through it, that they do,
        /// where `blockJoins` says nothing stands at its edges. Out of
        /// line, as few blocks are empty.
        noinline fn markThrough(pass: *const Self, n: usize) void {
            if (!pass.columns.isBlock(n)) return;
            const joins = pass.blockJoins(n);
            pass.scratch.block.entries.items[n].margins = .{ .is_through = joins.top and joins.through };
        }

        /// What the children of block container `n` need along `axis`.
        /// Across, the widest child with its margins, as CSS Box Sizing
        /// Level 3 gives a block container its max-content width. Down, the
        /// children stacked with their margins collapsed, as `blockHeight`
        /// stacks them.
        inline fn blockContent(pass: *const Self, comptime axis: Axis, n: usize) Error!f32 {
            const columns = pass.columns;
            if (axis == .vertical) return try pass.blockHeight(n);
            if (pass.floatScratch() != null) return pass.floatsContent(n);
            var widest: f32 = 0;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                widest = @max(widest, columns.rect[c].w + pass.margins(.horizontal, c, null));
            }
            return widest;
        }

        /// Whether the margins of block container `n` collapse with its
        /// children's: at its top when no border or padding stands there, at
        /// its bottom when none does and its height is `auto`, and through
        /// it when its height is `auto` or zero, its minimum height is zero
        /// and nothing stands at either edge, as CSS 2.2 section 8.3.1 has
        /// it. None of them do unless `n` is a block-level box of its
        /// parent's block formatting context and starts none of its own,
        /// which a `flow_root` and a scroll container do.
        const Joins = struct { top: bool, bottom: bool, through: bool, has_ratio: bool = false };

        fn blockJoins(noalias pass: *const Self, n: usize) Joins {
            if (flexible and pass.columns.asked == Columns.asks_all) {
                @branchHint(.unlikely);
                return pass.rareJoins(n);
            }
            return pass.joinsOf(false, n);
        }

        /// `blockJoins` on a tape with an element whose size is contained,
        /// which is no size of its children.
        noinline fn rareJoins(pass: *const Self, n: usize) Joins {
            return pass.joinsOf(true, n);
        }

        inline fn joinsOf(pass: *const Self, comptime is_rare: bool, n: usize) Joins {
            const columns = pass.columns;
            const layout = &columns.layout[n];
            const flexbox = columns.rareLayoutOf(n);
            const is_in_flow = pass.scratch.block.entries.items[n].is_in_flow and flexbox.isInContext(layout.scroll);
            if (!is_in_flow) return .{ .top = false, .bottom = false, .through = false, .has_ratio = flexbox.aspect_ratio > 0 };
            const is_auto = switch (layout.height) {
                .fit => |fit| fit.min <= 0,
                // A percent is `auto` until `percentHeight` finds it definite.
                .grow, .min_content, .max_content, .fit_content, .percent => true,
                .fixed => |length| length <= 0,
            };
            const has_minimum = flexbox.min_height != .auto and
                (!flexbox.min_height.isZero() or (flexbox.min_height == .percent and columns.lengthsOf(flexbox).min_height != 0));
            // A height that the aspect ratio gives is not `auto` to margin
            // collapsing: no margin collapses through the box, and the
            // bottom margin of its last child goes no further than its
            // bottom edge (css-sizing-4 §5.1, "Margin collapsing").
            const has_ratio = flexbox.aspect_ratio > 0;
            // Nor does it past the bottom of a box whose height its children
            // have no say in (css-contain-2 §containment-size).
            const contained: ?f32 = if (is_rare) columns.containedContent(.vertical, flexbox) else null;
            return .{
                .top = layout.padding.top == 0,
                .bottom = layout.padding.bottom == 0 and layout.height != .fixed and contained == null,
                .through = layout.padding.top == 0 and layout.padding.bottom == 0 and is_auto and !has_minimum and !has_ratio and (contained orelse 0) == 0,
                .has_ratio = has_ratio,
            };
        }

        /// The height of the content of block container `n`: its children
        /// stacked down it as `block.Stack` places them, with the margins
        /// of its first and last children left out where they collapse with
        /// its own. It leaves in the block scratch the margins of its
        /// children that collapse through its edges, which its parent joins
        /// with its own margins, and the height of each child whose height
        /// is a percent, which is of the height of `n` where that is fixed
        /// and is its content otherwise, as CSS 2.2 section 10.5 has it.
        fn blockHeight(noalias pass: *const Self, n: usize) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[n];
            const padding = layout.padding.top + layout.padding.bottom;
            const width = @max(columns.rect[n].w - layout.padding.left - layout.padding.right, 0);
            const definite = pass.fixedHeight(n);
            const joins = pass.blockJoins(n);
            const floats = pass.floatScratch();
            // The height an aspect ratio gives is definite, and a percent
            // inside is of it (css-sizing-4 §5.1).
            const known = definite orelse if (joins.has_ratio) pass.ratioHeight(n) else null;
            if (pass.scratch.has_height_share) {
                @branchHint(.unlikely);
                if (known) |inner| pass.holdHeights(n, inner);
            }
            const entries = pass.scratch.block.entries.items;
            var stack: block.Stack = .init(joins.top, .empty);
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (floats != null and pass.isFloat(c)) continue;
                if (columns.kind[c] == .text) try pass.cutExactly(c);
                if (columns.layout[c].height == .percent) columns.rect[c].h = try pass.percentHeight(c, if (pass.isCell(n)) null else known);
                _ = stack.place(marginsIn(columns, entries, c, width), columns.rect[c].h);
            }
            if (floats) |found| {
                if (found.roots.items[n]) {
                    const content = try pass.measureFloats(n, found);
                    return if (pass.columnScratch()) |held| held.contentHeight(columns.rareLayoutOf(n), content) else content;
                }
            }
            const finished = stack.finish(joins.bottom, .empty, joins.through);
            var kept = finished.margins;
            if (joins.bottom and !kept.is_through) {
                // Browsers keep the margins at the bottom inside a box that a
                // limit makes taller or shorter than its content.
                const padded = finished.content + padding;
                const extent = switch (layout.height) {
                    .fit => |fit| @max(@min(padded, fit.max), fit.min),
                    .grow, .fixed, .percent, .min_content, .max_content, .fit_content => padded,
                };
                if (joins.has_ratio or pass.ownExtent(.vertical, n, extent) != padded) kept.bottom = .empty;
            }
            entries[n].margins = kept;
            return finished.content;
        }

        /// The height of the content box of block container `n` where that
        /// is a length and no limit waits for its parent, or null.
        fn fixedHeight(pass: *const Self, n: usize) ?f32 {
            const layout = &pass.columns.layout[n];
            return switch (layout.height) {
                .fixed => |length| if (pass.hasSharedLimit(n) or (pass.columns.rareLayoutOf(n).flex.basis != .auto and pass.isBasisOver(n))) null else @max(pass.ownExtent(.vertical, n, @max(length, 0)) - layout.padding.top - layout.padding.bottom, 0),
                .fit, .grow, .percent, .min_content, .max_content, .fit_content => null,
            };
        }

        /// Whether the flex basis of element `n`, which is not `auto`, takes
        /// the place of its height, which then says nothing of the height it
        /// is flexed to (css-flexbox-1 §9.8). Out of line, as few blocks are
        /// items with a basis.
        noinline fn isBasisOver(pass: *const Self, n: usize) bool {
            return n > 0 and pass.columns.isFlexColumn(pass.scratch.parents[n]);
        }

        /// Whether the minimum or the maximum height of element `n` is a
        /// share of its containing block's.
        fn hasSharedLimit(pass: *const Self, n: usize) bool {
            const flexbox = pass.columns.rareLayoutOf(n);
            return flexbox.min_height == .percent or flexbox.max_height == .percent;
        }

        /// Holds each child of block container `n` to its limits as
        /// `holdHeight` does, before the children stack. Out of line, for a
        /// tape that `LayoutScratch.has_height_share` says has such a limit.
        noinline fn holdHeights(pass: *const Self, n: usize, inner: f32) void {
            const end = pass.columns.end;
            var c = n + 1;
            while (c < end[n]) : (c = end[c]) pass.holdHeight(c, inner);
        }

        /// Holds child `c` of a block container to the shares of `inner`,
        /// the definite height of its content box, that its limits are (CSS
        /// 2.2 §10.7). The pass going up applied the other limits.
        fn holdHeight(pass: *const Self, c: usize, inner: f32) void {
            if (!pass.hasSharedLimit(c)) return;
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const padding = columns.layout[c].padding;
            const height = if (flexible and pass.tables != null and pass.isTableBox(c))
                pass.heldTableHeight(c, inner)
            else if (pass.stretchesDown(c))
                pass.stretchedDown(c, inner, columns.rect[c].h)
            else
                columns.clampLimits(.vertical, flexbox, padding.top + padding.bottom, inner, columns.rect[c].h);
            if (height == columns.rect[c].h) return;
            columns.rect[c].h = height;
            pass.scratch.block.entries.items[c].margins.bottom = .empty;
        }

        /// The height of table `c` within the shares of `inner` that its
        /// limits are, which hold a declared height without the captions.
        noinline fn heldTableHeight(pass: *const Self, c: usize, inner: f32) f32 {
            const columns = pass.columns;
            const padding = columns.layout[c].padding;
            const captions = if (columns.layout[c].height == .fixed) pass.captionsHeight(pass.tables.?.tableOf(c)) else 0;
            const declared = columns.rect[c].h - captions;
            const height = if (pass.stretchesDown(c))
                pass.stretchedDown(c, inner, declared)
            else
                columns.clampLimits(.vertical, columns.rareLayoutOf(c), padding.top + padding.bottom, inner, declared);
            return pass.tableExtent(.vertical, c, height);
        }

        /// Whether the height of box `c`, or a limit of it, is `stretch`.
        inline fn stretchesDown(pass: *const Self, c: usize) bool {
            const flexbox = pass.columns.rareLayoutOf(c);
            if (flexbox.lengths == Tape.RareLayout.none) return false;
            const calculations = &pass.columns.lengths[flexbox.lengths].calculations;
            return isOverStretch(calculations.height) or isOverStretch(calculations.min_height) or isOverStretch(calculations.max_height);
        }

        /// The height of child `c` of a block container, of which
        /// `stretchesDown` says that it stretches, in a content box `inner`
        /// high: `height` where its height is no percent, between its limits.
        /// A margin that could collapse with that of its containing block,
        /// were that `auto` high, counts as zero (css-sizing-4 §6.1). The root
        /// of a formatting context has none, and neither has a float.
        noinline fn stretchedDown(pass: *const Self, c: usize, inner: f32, height: f32) f32 {
            const columns = pass.columns;
            const layout = &columns.layout[c];
            const n = pass.scratch.parents[c];
            var flexbox = columns.rareLayoutOf(c).*;
            if (pass.scratch.block.entries.items[c].is_in_flow and pass.continuesContext(n)) {
                if (columns.layout[n].padding.top == 0) flexbox.margin.top = .auto;
                if (columns.layout[n].padding.bottom == 0) flexbox.margin.bottom = .auto;
            }
            const padding = layout.padding.top + layout.padding.bottom;
            const own = if (layout.height == .percent) columns.shareOf(.vertical, .height, &flexbox, layout.height.percent, inner, padding) else height;
            return columns.clampLimits(.vertical, &flexbox, padding, inner, own);
        }

        /// The height of child `c`, whose height is a percent: of
        /// `definite`, the content box of its parent where that has a height
        /// of its own, and as if it were `auto` otherwise. A percent of a
        /// definite height is definite.
        fn percentHeight(pass: *const Self, c: usize, definite: ?f32) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[c];
            const flexbox = columns.rareLayoutOf(c);
            const padding = layout.padding.top + layout.padding.bottom;
            const entry = &pass.scratch.block.entries.items[c];
            entry.has_definite_height = definite != null;
            if (definite != null) {
                // A height of its own keeps the margins at its end inside.
                entry.margins.bottom = .empty;
                entry.margins.is_through = false;
            }
            const height = if (definite) |known| height: {
                if (pass.stretchesDown(c)) return pass.stretchedDown(c, known, 0);
                break :height columns.shareOf(.vertical, .height, flexbox, layout.height.percent, known, padding);
            } else if (flexible and pass.tables != null and flexbox.context == .scroll_container and pass.isInDeclaredCell(c))
                padding
            else
                try pass.automaticHeight(c);
            const given = columns.clampLimits(.vertical, flexbox, padding, definite, height);
            return if (flexible and pass.tables != null) pass.tableExtent(.vertical, c, given) else given;
        }

        /// Whether `n` is a cell of a table. A percent of its height is `auto`
        /// until the rows have theirs, whatever height it declares (css-tables-3
        /// §computing-the-table-height).
        fn isCell(pass: *const Self, n: usize) bool {
            return flexible and pass.tables != null and pass.columns.rareLayoutOf(n).display == .table_cell;
        }

        /// Whether `c` is a child of a cell that has a height or is in a table
        /// that has one, where a scroll container whose height is a percent
        /// asks its row for none, as it takes the height that the rows get
        /// (css-tables-3 §computing-the-table-height).
        noinline fn isInDeclaredCell(pass: *const Self, c: usize) bool {
            const tables = pass.tables.?;
            const cell = tables.placeOf(pass.scratch.parents[c]);
            if (cell.role != .cell) return false;
            const table = &tables.tables.items[cell.table];
            return table.cells.items[cell.index].height != null or pass.columns.layout[table.node].height != .fit;
        }

        /// The height of the content box of block container `n` that its
        /// aspect ratio gives it from its width, or null when its height is
        /// not `auto`. Out of line, as few boxes have a ratio.
        noinline fn ratioHeight(pass: *const Self, n: usize) ?f32 {
            const columns = pass.columns;
            const layout = &columns.layout[n];
            if (layout.height != .fit) return null;
            const height = pass.transferred(.vertical, n) orelse return null;
            const flexbox = columns.rareLayoutOf(n);
            const padding = layout.padding.top + layout.padding.bottom;
            return @max(columns.clampLimits(.vertical, flexbox, padding, null, height) - padding, 0);
        }

        /// The height of block `c` as `auto` gives it, which a percent of
        /// an indefinite height computes to (CSS 2.2 §10.5): its content,
        /// or what its aspect ratio makes of its width (css-sizing-4 §5.1).
        fn automaticHeight(pass: *const Self, c: usize) Error!f32 {
            const content = try pass.contentOf(.vertical, c);
            const ratio = pass.transferred(.vertical, c) orelse return content;
            return if (hasContentFloor(.vertical, pass.columns.rareLayoutOf(c), &pass.columns.layout[c])) @max(content, ratio) else ratio;
        }

        /// Cuts text `c`, a block-level box of a block container, as CSS cuts a
        /// line no wider than its box, which the pass across left `width` wide
        /// before its edges moved to device pixels. Snapping can make a box hold a
        /// line the line cache would cut, so a box that was narrower than the line
        /// before snapping is cut again at that width and takes it, so that paint
        /// cuts it alike, and so is one that was wider and held more of a line.
        fn cutExactly(pass: *const Self, c: usize) Error!void {
            const columns = pass.columns;
            const rect = &columns.rect[c];
            const padding = columns.layout[c].padding;
            const extra = padding.left + padding.right;
            const exact = pass.scratch.block.entries.items[c].width - extra;
            const node: Tape.Node = @fromBackingInt(@intCast(c));
            // A paragraph cuts its lines exactly already, and says so when
            // asked. A text whose widest row fits in `exact` is cut as CSS
            // cuts it.
            const blocks = &pass.scratch.block;
            blocks.is_paragraph_heard = false;
            const snapped = @max(rect.w - extra, 0);
            const is_wider = exact > snapped;
            const held = try leafSize(pass.context, node, if (is_wider) exact else snapped);
            if (blocks.is_paragraph_heard) return;
            if (held.w <= exact + wrap.tolerance) {
                rect.w = exact + extra;
                if (is_wider) rect.h = pass.flowExtent(c, held.h);
                return;
            }
            const whole = (try leafSize(pass.context, node, null)).w;
            if (exact + wrap.tolerance >= whole) return;
            const cut = @max(@min(exact, whole - (wrap.snap + wrap.tolerance) / pass.scale), 0);
            const height = pass.flowExtent(c, (try leafSize(pass.context, node, cut)).h);
            if (height == rect.h) return;
            rect.w = cut + extra;
            rect.h = height;
        }

        /// Cuts the rows of text `c` as CSS cuts them in the border box
        /// `width` wide that its parent gave it before its edges moved to
        /// device pixels, when that gives it other rows than its snapped
        /// width did, and gives it that width, so that paint cuts it alike.
        /// The line cache still holds a whole line in a box up to a device
        /// pixel narrower, so a text laid out on one row stays on one. A
        /// grid's areas give a text such a width.
        fn cutAt(pass: Self, c: usize, width: f32) Error!void {
            const columns = pass.columns;
            const rect = &columns.rect[c];
            const padding = columns.layout[c].padding;
            const extra = padding.left + padding.right;
            if (@abs(rect.w - width) < wrap.tolerance / pass.scale) return;
            const node: Tape.Node = @fromBackingInt(@intCast(c));
            const height = pass.flowExtent(c, (try leafSize(pass.context, node, @max(width - extra, 0))).h);
            if (height == rect.h) return;
            rect.w = width;
            rect.h = height;
        }

        /// The margins that child `c` of a block container offers the
        /// children around it, with a percent of `width`, the width of the
        /// container's content box, and `auto` as zero: its own, and those
        /// of its children that collapse through its edges, which
        /// `blockHeight` left for a block container and which no other
        /// element has.
        fn marginsOf(pass: *const Self, c: usize, width: f32) block.Margins {
            return marginsIn(pass.columns, pass.scratch.block.entries.items, c, width);
        }

        /// `marginsOf` for a loop that holds the columns and the entries.
        inline fn marginsIn(columns: Columns, entries: []const block.Entry, c: usize, width: f32) block.Margins {
            const flexbox = columns.rareLayoutOf(c);
            var result = entries[c].margins;
            result.top.add(columns.marginOn(flexbox, .top, width, 0));
            result.bottom.add(columns.marginOn(flexbox, .bottom, width, 0));
            return result;
        }

        /// Places the children of block container `n` along `axis` in its
        /// content box, which starts at `start` and is `inner` long. Across,
        /// each child takes the width and the margins that CSS 2.2 sections
        /// 10.3.3 and 10.4 give it in the width of the content box. Down,
        /// each goes under the one before it, after the margins that
        /// collapse between them, as `blockHeight` stacked them.
        fn blockArrange(noalias pass: *const Self, comptime axis: Axis, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            if (pass.floatScratch()) |floats| return pass.floatsArrange(axis, n, start, inner, floats);
            switch (axis) {
                .horizontal => {
                    const entries = pass.scratch.block.entries.items;
                    var c = n + 1;
                    while (c < columns.end[n]) : (c = columns.end[c]) {
                        // Inlined, so what a child declares stays in registers on its way to the
                        // width equation: a call costs every block about 50 instructions.
                        const used = block.widths(inner, try @call(.always_inline, Self.declaredAcross, .{ pass, c, inner, false }));
                        columns.rect[c].x = start + used.margin_left;
                        columns.rect[c].w = used.width;
                        entries[c].width = used.width;
                    }
                    if (flexible and pass.tables != null) {
                        @branchHint(.unlikely);
                        try pass.arrangeTables(n, start, inner);
                    }
                },
                .vertical => {
                    const layout = &columns.layout[n];
                    const width = @max(columns.rect[n].w - layout.padding.left - layout.padding.right, 0);
                    if (pass.isDefiniteLate(n)) try pass.resolvePercentHeights(n, inner);
                    const from = if (columns.rareLayoutOf(n).align_content == .stretch) start else start + pass.contentShift(n, pass.stackHeight(n));
                    const entries = pass.scratch.block.entries.items;
                    var stack: block.Stack = .init(pass.blockJoins(n).top, .empty);
                    var c = n + 1;
                    while (c < columns.end[n]) : (c = columns.end[c]) {
                        columns.rect[c].y = from + stack.place(marginsIn(columns, entries, c, width), columns.rect[c].h);
                    }
                },
            }
        }

        /// Gives each table among the children of block container `n` its place
        /// across, which `blockArrange` gave it as though it were a block of
        /// no columns.
        noinline fn arrangeTables(pass: *const Self, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (!pass.isTableBox(c)) continue;
                const used = block.widths(inner, try pass.declaredAcross(c, inner, true));
                columns.rect[c].x = start + used.margin_left;
                columns.rect[c].w = used.width;
                pass.scratch.block.entries.items[c].width = used.width;
            }
        }

        /// How far down its content box the `align-content` of block
        /// container `n` moves its content, which is `content` high
        /// (css-align-3 §5.1.1). A table cell's rows move its content
        /// instead. Out of line, as few blocks align their content.
        noinline fn contentShift(pass: *const Self, n: usize, content: f32) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            if (flexbox.display == .table_cell) return 0;
            const padding = columns.layout[n].padding;
            const free = columns.rect[n].h - padding.top - padding.bottom - content;
            const scrolls = columns.layout[n].scroll != .none or flexbox.context == .scroll_container;
            return (if (scrolls) css_alignment.ofScrolledBlocks(flexbox.align_content) else css_alignment.ofBlocks(flexbox.align_content)).offset(free);
        }

        /// Moves the lines of each text whose `align-content` moves them,
        /// once its height is final, by padding that it notes in the record
        /// as `resolvePadding` does.
        noinline fn alignTexts(pass: *const Self) Error!void {
            const columns = pass.columns;
            for (columns.rare_layouts) |*flexbox| {
                const n = flexbox.node;
                if (!flexbox.has_padding_share or flexbox.align_content == .stretch or columns.kind[n] != .text) continue;
                const shift = try pass.textShift(n);
                const moved: geometry.Edges = .{ .top = shift, .bottom = -shift };
                columns.layout[n].padding = addEdges(columns.layout[n].padding, moved);
                flexbox.padding_added = addEdges(flexbox.padding_added, moved);
            }
        }

        /// `contentShift` for text `n`, whose lines are its content.
        fn textShift(pass: *const Self, n: usize) Error!f32 {
            const padding = pass.columns.layout[n].padding;
            const width = @max(pass.columns.rect[n].w - padding.left - padding.right, 0);
            return pass.contentShift(n, (try leafSize(pass.context, @fromBackingInt(@intCast(n)), width)).h);
        }

        /// The height of the children of block container `n` in flow, which
        /// starts a block formatting context, from the heights they have.
        noinline fn stackHeight(pass: *const Self, n: usize) f32 {
            const columns = pass.columns;
            const padding = columns.layout[n].padding;
            const width = @max(columns.rect[n].w - padding.left - padding.right, 0);
            var stack: block.Stack = .init(false, .empty);
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (!pass.isFloat(c)) _ = stack.place(pass.marginsOf(c, width), columns.rect[c].h);
            }
            return stack.finish(false, .empty, false).content;
        }

        /// Whether block container `n` has a definite height, as
        /// css-sizing-3 section 2.1 defines one, that is known only once
        /// its parent has placed it: a percent of a definite height (CSS
        /// 2.2 section 10.5), a fixed height within a limit that is one, a
        /// grid item that its area sizes, or a flex item that grows or stretches
        /// (css-flexbox-1 section 9.8). One under a basis that is a length has
        /// the height that it flexes to, as browsers have it where nothing
        /// says how high its column is. A height that `fixedHeight`
        /// knows is known before, and `blockHeight` gives the children their
        /// percents of it.
        fn isDefiniteLate(pass: *const Self, n: usize) bool {
            const entry = pass.scratch.block.entries.items[n];
            return switch (pass.columns.layout[n].height) {
                .percent => entry.has_definite_height,
                .fit => entry.has_definite_height or (pass.columns.rareLayoutOf(n).flex.basis == .fixed and pass.isBasisOver(n)),
                .grow => if (n == 0) entry.has_definite_height else !entry.is_in_flow,
                .fixed => if (pass.isBasisOver(n))
                    entry.has_definite_height or pass.columns.rareLayoutOf(n).flex.basis == .fixed
                else
                    pass.scratch.has_height_share and pass.hasSharedLimit(n),
                .min_content, .max_content, .fit_content => false,
            };
        }

        /// Marks the items of flex container `n` as of a definite height
        /// where `n` lays them out down a definite height of its own, as
        /// css-flexbox-1 section 9.8 has a post-flexing main size. Only a tape
        /// with a block container keeps the marks, which only a block container
        /// reads: without one, the entries are those of a tape before this one.
        /// Out of line, so that `flexMain` holds nothing for it.
        noinline fn markDefiniteItems(pass: *const Self, n: usize) void {
            if (pass.columns.layout[n].height != .fixed and !pass.isDefiniteLate(n)) return;
            const entries = pass.scratch.block.entries.items;
            var items: Items = .init(pass.columns, n);
            while (items.next()) |c| entries[c].has_definite_height = true;
        }

        /// Gives each child of block container `n` whose height, or a limit
        /// of it, is a percent its part of `inner`, the definite height of
        /// the content box of `n`, before the children stack.
        fn resolvePercentHeights(pass: Self, n: usize, inner: f32) Error!void {
            const columns = pass.columns;
            if (pass.scratch.has_height_share) pass.holdHeights(n, inner);
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (columns.layout[c].height == .percent) columns.rect[c].h = try pass.percentHeight(c, inner);
            }
        }

        /// What child `c` of a block container declares across a content
        /// box `inner` wide, in the terms of `block.widths`: a `fit` or
        /// `grow` width is `auto`, and a `fit` width's own bounds join its
        /// minimum and maximum. Each margin is resolved once, a limit
        /// looks for its lengths only when it is a percent, and an aspect
        /// ratio's work is out of line behind one test, since every block
        /// of a block container comes here in every layout. `is_table` is
        /// whether `c` is a table, which its columns hold to their width.
        fn declaredAcross(pass: *const Self, c: usize, inner: f32, is_table: bool) Error!block.Declared {
            const columns = pass.columns;
            const layout = &columns.layout[c];
            const flexbox = columns.rareLayoutOf(c);
            const floor = layout.padding.left + layout.padding.right;
            const extra = boxExtra(flexbox, floor);
            const margin = flexbox.margin;
            const left = columns.marginOn(flexbox, .left, inner, 0);
            const right = columns.marginOn(flexbox, .right, inner, 0);
            const room = inner - left - right;
            var declared: block.Declared = .{
                .margin_left = if (margin.left == .auto) null else left,
                .width = switch (layout.width) {
                    .fit, .grow => null,
                    .fixed => |length| length + extra,
                    .percent => |fraction| across: {
                        // A box in the flow fills its containing block, or
                        // the room that the floats beside it leave.
                        if (flexbox.lengths != Tape.RareLayout.none and isStretch(columns.lengths[flexbox.lengths].calculations.width)) break :across null;
                        break :across columns.shareOf(.horizontal, .width, flexbox, fraction, inner, floor);
                    },
                    // The pass going up measured them.
                    .min_content, .max_content => columns.rect[c].w,
                    .fit_content => |limit| try pass.fitContentWidth(c, limit, inner, room),
                },
                .margin_right = if (margin.right == .auto) null else right,
                .floor = floor,
                .least = 0,
                .most = std.math.inf(f32),
            };
            if (flexbox.min_width != .auto or flexbox.max_width != .auto) {
                const limits = try pass.limitsAcross(c, flexbox, extra, inner, room);
                declared.least = limits.least;
                declared.most = limits.most;
            }
            switch (layout.width) {
                .fit => |fit| {
                    declared.least = @max(declared.least, fit.min);
                    declared.most = @min(declared.most, fit.max);
                },
                .grow, .fixed, .percent, .min_content, .max_content, .fit_content => {},
            }
            if (flexible and is_table) pass.boundTable(c, inner, &declared);
            if (flexbox.isDerived()) try pass.deriveAcross(c, inner, room, &declared);
            return declared;
        }

        /// The limits of the width of block `c`, whose record is `flexbox`,
        /// in a content box `inner` wide of which its margins leave it
        /// `room`. `extra` is the padding that a `content_box` limit leaves
        /// out. Out of line, as most blocks have none.
        noinline fn limitsAcross(pass: *const Self, c: usize, flexbox: *const Tape.RareLayout, extra: f32, inner: f32, room: f32) Error!css_ratio.Limits {
            const columns = pass.columns;
            return .{
                .least = if (isContentLimit(flexbox.min_width))
                    try pass.limitOfContent(.horizontal, .min_width, c, inner, room)
                else
                    columns.limitOf(.horizontal, .min_width, flexbox, extra, inner, 0),
                .most = if (isContentLimit(flexbox.max_width))
                    try pass.limitOfContent(.horizontal, .max_width, c, inner, room)
                else
                    columns.limitOf(.horizontal, .max_width, flexbox, extra, inner, std.math.inf(f32)),
            };
        }

        /// What the aspect ratio of block `c`, and then its `calc-size()`,
        /// make of `declared`, in a content box `inner` wide of which its
        /// margins leave it `room`.
        noinline fn deriveAcross(pass: *const Self, c: usize, inner: f32, room: f32, declared: *block.Declared) Error!void {
            if (pass.columns.rareLayoutOf(c).aspect_ratio > 0) try pass.ratioAcross(c, declared);
            const kept = pass.keywordSize(.horizontal, c) orelse return;
            const width = switch (pass.columns.layout[c].width) {
                .fit => declared.width orelse @max(@min(room, declared.most), declared.floor),
                // The pass going up made these with no width for a
                // percentage to be of.
                .min_content, .max_content => kept,
                .grow, .fixed, .percent, .fit_content => return,
            };
            declared.width = pass.calculated(.horizontal, .width, c, inner, width);
        }

        /// What the aspect ratio of block `c` makes of `declared`. A width
        /// of `auto` takes the width its definite height gives it
        /// (css-sizing-4 §5.1), no narrower than its min-content width
        /// where its minimum is automatic ("Automatic content-based minimum
        /// sizes"). That minimum gives way to its own maximum width, and
        /// wins over a maximum that a limit of the height transfers, which
        /// `transferLimits` gives it after. Out of line, as few boxes have
        /// a ratio.
        noinline fn ratioAcross(pass: Self, c: usize, declared: *block.Declared) Error!void {
            if (pass.columns.layout[c].width == .fit) {
                if (pass.transferred(.horizontal, c)) |width| {
                    declared.width = width;
                    if (hasContentFloor(.horizontal, pass.columns.rareLayoutOf(c), &pass.columns.layout[c])) declared.least = @max(declared.least, @min(pass.calculated(.horizontal, .min_width, c, null, try pass.leastContent(c)), declared.most));
                } else if (pass.columns.rareLayoutOf(c).isReplaced()) declared.width = pass.columns.rect[c].w;
            }
            // A width that is a length, a percent or all of the room is not
            // automatic, and takes no limit of the height.
            switch (pass.columns.layout[c].width) {
                .grow, .fixed, .percent => return,
                .fit, .min_content, .max_content, .fit_content => {},
            }
            const limits = pass.columns.transferLimits(pass.scratch, c, .{ .least = declared.least, .most = declared.most });
            declared.least = limits.least;
            declared.most = limits.most;
        }

        /// What layout keeps for floats, when the tape being laid out has a
        /// float in a block container, and null otherwise.
        fn floatScratch(pass: *const Self) ?*css_float.Scratch {
            if (!flexible) return null;
            const floats = pass.scratch.floats orelse return null;
            return if (floats.is_active) floats else null;
        }

        /// What the tape keeps for its containers of columns, or null where
        /// it has none.
        fn columnScratch(pass: *const Self) ?*css_columns.Scratch {
            if (!gridded) return null;
            const found = pass.scratch.columns orelse return null;
            return if (found.is_running) found else null;
        }

        /// The width that block container `n`, whose content box starts at
        /// `start` and is `inner` wide, gives its children.
        fn roomInside(pass: *const Self, n: usize, start: f32, inner: f32) f32 {
            const found = pass.columnScratch() orelse return inner;
            return found.roomIn(pass.columns.rareLayoutOf(n), start, inner);
        }

        /// The width that the content of block container `n` gives it, from
        /// `width`, that of its widest child.
        fn widthOfContent(pass: *const Self, n: usize, width: f32, is_least: bool) f32 {
            const found = pass.columnScratch() orelse return width;
            return found.contentWidth(pass.columns.rareLayoutOf(n), width, is_least);
        }

        /// Whether child `c` of a block container floats.
        fn isFloat(pass: *const Self, c: usize) bool {
            return pass.columns.rareLayoutOf(c).float != .none;
        }

        /// Whether block container `c` lays its children out in the block
        /// formatting context of its parent, as `blockJoins` asks: a block
        /// in flow, which neither floats, nor scrolls, nor is a `flow_root`.
        fn continuesContext(pass: *const Self, c: usize) bool {
            const columns = pass.columns;
            if (columns.kind[c] != .box or !columns.isBlock(c)) return false;
            const flexbox = columns.rareLayoutOf(c);
            return pass.scratch.block.entries.items[c].is_in_flow and flexbox.isInContext(columns.layout[c].scroll);
        }

        /// `blockContent` across, for a block container whose children may
        /// float, as WebKit gives such a container its max-content width:
        /// the floats beside each other add up until one clears them or a
        /// block stands below them, a text and a box that starts its own
        /// block formatting context stand beside them, and the widest wins.
        fn floatsContent(pass: *const Self, n: usize) f32 {
            const columns = pass.columns;
            const spanned = pass.columnScratch();
            var widest: f32 = 0;
            var lefts: f32 = 0;
            var rights: f32 = 0;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                const flexbox = columns.rareLayoutOf(c);
                const outer = columns.rect[c].w + pass.margins(.horizontal, c, null);
                const clears = flexbox.clear == .both or (flexbox.clear == .left and lefts > 0) or (flexbox.clear == .right and rights > 0);
                if (clears) {
                    widest = @max(widest, lefts + rights);
                    lefts = 0;
                    rights = 0;
                }
                switch (flexbox.float) {
                    .left => lefts += outer,
                    .right => rights += outer,
                    .none => {
                        // What spans the columns takes the width of all of them.
                        if (spanned) |found| if (found.noteSpan(flexbox, outer)) {
                            widest = @max(widest, lefts + rights);
                            lefts = 0;
                            rights = 0;
                            continue;
                        };
                        const beside = if (columns.kind[c] != .box)
                            lefts + outer + rights
                        else if (pass.continuesContext(c))
                            outer
                        else beside: {
                            // A margin is from the edge of the content box,
                            // and the floats stand in it.
                            const left = columns.marginOn(flexbox, .left, null, 0);
                            const right = columns.marginOn(flexbox, .right, null, 0);
                            break :beside columns.rect[c].w + (if (left > 0) @max(lefts, left) else lefts + left) +
                                (if (right > 0) @max(rights, right) else rights + right);
                        };
                        widest = @max(widest, @max(lefts + rights, beside));
                        lefts = 0;
                        rights = 0;
                    },
                }
            }
            return pass.widthOfContent(n, @max(widest, lefts + rights), false);
        }

        /// The width and the margins of child `c` of block container `n`
        /// that `declared` gives it in `inner`, the width of the content box.
        fn usedAcross(pass: *const Self, n: usize, c: usize, inner: f32, declared: block.Declared) Error!block.Used {
            const entries = pass.scratch.block.entries.items;
            const is_reversed = entries[n].is_right_to_left;
            var aligned = declared;
            if (gridded and entries[c].justify != .auto) try pass.justifyAcross(is_reversed, c, inner, &aligned);
            return if (is_reversed) block.widthsReversed(inner, aligned) else block.widths(inner, aligned);
        }

        /// Moves child `c` of a block container by its `justify-self`, which
        /// shares the space that its margins leave of `inner` between them
        /// (css-align-3 §6.1). A width that is `auto` is then `fit-content`,
        /// and margins that are `auto` take the space first.
        noinline fn justifyAcross(pass: *const Self, is_reversed: bool, c: usize, inner: f32, declared: *block.Declared) Error!void {
            const columns = pass.columns;
            const left = declared.margin_left orelse 0;
            const right = declared.margin_right orelse 0;
            if (declared.width == null and columns.layout[c].width == .fit) {
                declared.width = @min(columns.rect[c].w, @max(try pass.leastAcross(c), inner - left - right));
            }
            const free = inner - left - right - block.widths(inner, declared.*).width;
            if (free >= 0 and (declared.margin_left == null or declared.margin_right == null)) return;
            const before = css_alignment.ofItem(pass.scratch.block.entries.items[c].justify, .{
                .is_reversed = is_reversed,
                .is_leftward = false,
                .is_self_reversed = columns.rareLayoutOf(c).is_rtl,
            }).offset(free);
            declared.margin_left = left + before;
            declared.margin_right = right + free - before;
        }

        /// `blockArrange` for a block container whose children may float or
        /// align themselves across, or that reads from right to left.
        /// Across, a float takes the width CSS 2.2 section 10.3.5 gives it
        /// and goes to its side of the content box, until the walk of its
        /// block formatting context moves it beside the floats before it.
        /// Down, each child goes where that walk put it.
        fn floatsArrange(pass: *const Self, comptime axis: Axis, n: usize, start: f32, inner: f32, floats: *css_float.Scratch) Error!void {
            const columns = pass.columns;
            switch (axis) {
                .horizontal => {
                    const spanned = pass.columnScratch();
                    const room = pass.roomInside(n, start, inner);
                    floats.boxes.items[n] = .{ .start = start - @floor(columns.rect[n].x * pass.scale + 0.5) / pass.scale, .width = inner };
                    const is_reversed = pass.scratch.block.entries.items[n].is_right_to_left;
                    var c = n + 1;
                    while (c < columns.end[n]) : (c = columns.end[c]) {
                        if (!pass.isFloat(c)) {
                            const span = if (spanned) |found| found.spanIn(columns.rareLayoutOf(c)) else null;
                            const within = if (span) |found| found.inner else room;
                            var declared = try pass.declaredAcross(c, within, flexible and pass.isTableBox(c));
                            if (is_reversed and columns.kind[c] == .text and declared.width == null) declared.width = try pass.ownTextWidth(n, c, within, floats);
                            const used = try pass.usedAcross(n, c, within, declared);
                            columns.rect[c].x = (if (span) |found| found.start else start) + used.margin_left;
                            columns.rect[c].w = used.width;
                            pass.scratch.block.entries.items[c].width = used.width;
                            continue;
                        }
                        const flexbox = columns.rareLayoutOf(c);
                        const left = columns.marginOn(flexbox, .left, room, 0);
                        const right = columns.marginOn(flexbox, .right, room, 0);
                        const width = try pass.floatWidth(c, room - left - right, room);
                        columns.rect[c].x = if (flexbox.float == .left) start + left else start + room - right - width;
                        columns.rect[c].w = width;
                        floats.widths.items[c] = width;
                        floats.starts.items[c] = columns.rect[c].x;
                    }
                },
                .vertical => {
                    const offsets = floats.offsets.items;
                    const late = if (floats.roots.items[n] and pass.isDefiniteLate(n)) inner else null;
                    if (late != null and pass.holdsHeightShare(n)) _ = try pass.walkFloats(n, late, floats);
                    const from = if (columns.rareLayoutOf(n).align_content == .stretch) start else start + try pass.floatsShift(n, late, floats);
                    // A walk places every child of a container it reaches,
                    // and a container it did not reach holds no float.
                    if (std.math.isNan(offsets[n + 1])) {
                        const layout = &columns.layout[n];
                        const width = @max(columns.rect[n].w - layout.padding.left - layout.padding.right, 0);
                        if (pass.isDefiniteLate(n)) try pass.resolvePercentHeights(n, inner);
                        var stack: block.Stack = .init(pass.blockJoins(n).top, .empty);
                        var c = n + 1;
                        while (c < columns.end[n]) : (c = columns.end[c]) {
                            columns.rect[c].y = from + stack.place(pass.marginsOf(c, width), columns.rect[c].h);
                        }
                        return;
                    }
                    var c = n + 1;
                    while (c < columns.end[n]) : (c = columns.end[c]) columns.rect[c].y = from + offsets[c];
                },
            }
        }

        /// How wide `c` is in block container `n`, `inner` wide, that reads
        /// from right to left, where it is a text of its own: its widest line,
        /// which starts at the right (css-text-3 §6.1). Null for a paragraph
        /// and a text with a `text-align`, which fill the container and align
        /// their own rows, and among floats, whose room a text cuts and aligns
        /// its rows in.
        noinline fn ownTextWidth(pass: *const Self, n: usize, c: usize, inner: f32, floats: *const css_float.Scratch) Error!?f32 {
            var root = n;
            while (root != 0 and pass.continuesContext(root)) root = pass.scratch.parents[root];
            if (floats.roots.items[root] or leafAlignsRows(pass.context, @fromBackingInt(@intCast(c)))) return null;
            const blocks = &pass.scratch.block;
            blocks.is_paragraph_heard = false;
            const held = try leafSize(pass.context, @fromBackingInt(@intCast(c)), inner);
            return if (blocks.is_paragraph_heard) null else held.w;
        }

        /// `contentShift` for a block container whose content is as high as
        /// its floats where it is the root they float in. `late` is its
        /// height where `isDefiniteLate` says that it has one.
        noinline fn floatsShift(pass: *const Self, n: usize, late: ?f32, floats: *css_float.Scratch) Error!f32 {
            return pass.contentShift(n, if (floats.roots.items[n]) try pass.walkFloats(n, late orelse pass.fixedHeight(n), floats) else pass.stackHeight(n));
        }

        /// `walkFloats` for a root whose parent has yet to place it: its height
        /// is definite where it is a length or where its ratio gives it.
        noinline fn measureFloats(pass: *const Self, n: usize, floats: *css_float.Scratch) Error!f32 {
            return pass.walkFloats(n, pass.fixedHeight(n) orelse pass.ratioHeight(n), floats);
        }

        /// Whether an element inside `n` has a height, or a limit of it, that
        /// is a percent.
        noinline fn holdsHeightShare(pass: *const Self, n: usize) bool {
            if (pass.scratch.has_height_share) return true;
            for (pass.columns.layout[n + 1 .. pass.columns.end[n]]) |layout| if (layout.height == .percent) return true;
            return false;
        }

        /// The width of float `c` in a content box `inner` wide, of which
        /// its margins leave it `available`: a length or a fraction where it
        /// declares one, all of `available` where it grows, and otherwise
        /// the width CSS 2.2 section 10.3.5 gives a float whose width is
        /// `auto`, which shrinks to fit: its content, but no narrower than
        /// its content's least width and no wider than it needs to be to
        /// fill `available`. Its limits bound it.
        fn floatWidth(pass: *const Self, c: usize, available: f32, inner: f32) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[c];
            const flexbox = columns.rareLayoutOf(c);
            const padding = layout.padding.left + layout.padding.right;
            const width = switch (layout.width) {
                .fixed => |length| length + boxExtra(flexbox, padding),
                .percent => |fraction| columns.shareOf(.horizontal, .width, flexbox, fraction, inner, padding),
                .grow => @max(available, 0),
                // The pass going up left its content in its extent, which a
                // picture takes whatever room it has (CSS 2.2 §10.3.6).
                .fit => if (flexbox.isCalculated())
                    try pass.calculatedFit(c, .{ .px = std.math.inf(f32) }, inner, available)
                else if (columns.rect[c].w <= available or flexbox.isReplaced()) columns.rect[c].w else @min(@max(try pass.leastAcross(c), available), columns.rect[c].w),
                .min_content, .max_content => columns.rect[c].w,
                .fit_content => |limit| try pass.fitContentWidth(c, limit, inner, available),
            };
            const clamped = try pass.clampContent(.horizontal, c, inner, null, width);
            return if (flexible and pass.tables != null) pass.tableExtent(.horizontal, c, clamped) else clamped;
        }

        /// Lays out the block formatting context that block container
        /// `root` starts, which holds a float: places each float, each block
        /// and each paragraph in turn, from the top of its content box down,
        /// and returns the height of its content, which grows to hold the
        /// bottom margin edge of every float, as CSS 2.2 section 10.6.7
        /// sizes the root of a block formatting context. `definite` is the
        /// height of its content box where a percent inside is of one.
        ///
        /// The pass going up has measured every element inside, as if no
        /// float were there. The walk keeps those heights, but for each
        /// paragraph and each box of its own context that a float stands
        /// beside, which it lays out again, and each block in flow, whose
        /// content it stacks again. It leaves where it put each child in the
        /// float scratch, which the pass going down reads.
        fn walkFloats(pass: *const Self, root: usize, definite: ?f32, floats: *css_float.Scratch) Error!f32 {
            // A walk that starts inside another keeps the floats of the
            // other after its own.
            const outer = floats.first;
            floats.first = floats.areas.items.len;
            const given = if (root == 0) pass.scratch.given_floats else &.{};
            try floats.areas.appendSlice(pass.scratch.gpa, given);
            var frame: css_flow.Frame = undefined;
            var walk: css_flow.Walk = .init(&frame, &floats.waiting);
            defer {
                floats.areas.shrinkRetainingCapacity(floats.first);
                floats.waiting.shrinkRetainingCapacity(walk.first);
                floats.first = outer;
            }
            try pass.walkBlocks(root, definite, &walk, floats);
            const flow = @max(walk.edge + walk.margins.collapsed(), 0);
            if (pass.columns.rareLayoutOf(root).marks.is_clamped) return flow;
            return @max(flow, css_float.lowest(floats.current()[given.len..]));
        }

        /// Walks the children of block container `n`, the innermost box of
        /// `walk`, whose content box is `definite` high where a percent inside
        /// is of a height. A float goes where `css_float.place` puts it, from
        /// where an empty block would stand in its place (CSS 2.2 section
        /// 9.5.1, rule 4), once its container has a place.
        fn walkBlocks(pass: *const Self, n: usize, definite: ?f32, walk: *css_flow.Walk, floats: *css_float.Scratch) Error!void {
            const columns = pass.columns;
            const gpa = pass.scratch.gpa;
            // The shares of a width that fill the content box fit in it as they
            // were computed, and not in the box between its device pixels.
            const box = floats.boxes.items[n];
            const left = columns.rect[n].x + box.start;
            const width = if (pass.columnScratch()) |found| found.roomDown(columns.rareLayoutOf(n), left, box.width) else box.width;
            // The limits of the children that are shares of its height.
            const held = if (pass.scratch.has_height_share) definite else null;
            if (held) |inner| pass.holdHeights(n, inner);
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                const flexbox = columns.rareLayoutOf(c);
                const has_share = columns.layout[c].height == .percent;
                if (has_share) columns.rect[c].h = try pass.percentHeight(c, definite);
                // A share of no definite height is what the content takes.
                const is_share = has_share and definite != null;
                if (flexbox.float != .none) {
                    try floats.waiting.append(gpa, .{ .node = @intCast(c), .side = flexbox.float, .left = left, .width = width });
                    if (!walk.isOpen()) {
                        _ = walk.probe();
                        try pass.settleWaiting(walk, floats);
                    }
                    continue;
                }
                const clearance = if (flexbox.clear == .none) .none else try pass.clearanceOf(flexbox.clear, walk, floats);
                const is_text = columns.kind[c] == .text and pass.hasFlowingLines(c);
                if (!is_text and !pass.continuesContext(c)) {
                    const span = if (pass.columnScratch()) |found| found.spanIn(flexbox) else null;
                    try pass.besideFloats(n, c, walk, clearance, if (span) |found| found.start else left, if (span) |found| found.inner else width, floats);
                    continue;
                }
                const shared = columns.rect[c].h;
                const padding = columns.layout[c].padding;
                var frame: css_flow.Frame = undefined;
                // The margins of a paragraph's first block may be its own.
                const inside: block.Margins = if (is_text) pass.scratch.block.entries.items[c].margins else .{};
                const is_open = inside.is_through or !std.meta.eql(inside.top, .empty);
                walk.begin(&frame, columns.marginOn(flexbox, .top, width, 0), clearance, padding.top, is_text and !is_open);
                if (is_open) walk.beginLines(inside);
                if (!walk.isOpen()) try pass.settleWaiting(walk, floats);
                if (is_text) try pass.walkText(c, walk, floats) else try pass.walkBlocks(c, pass.knownHeight(c), walk, floats);
                if (is_text) walk.margins.join(pass.scratch.block.entries.items[c].margins.bottom);
                const content = walk.content(padding.bottom);
                columns.rect[c].h = if (is_share) shared else pass.flowExtent(c, content);
                if (held) |inner| pass.holdHeight(c, inner);
                const height = columns.rect[c].h;
                const is_fitted = !is_share and columns.layout[c].height != .fixed and
                    @abs(height - content - padding.top - padding.bottom) < css_float.tolerance;
                floats.offsets.items[c] = walk.end(height, is_fitted, columns.marginOn(flexbox, .bottom, width, 0));
                if (!walk.isOpen()) try pass.settleWaiting(walk, floats);
            }
        }

        /// The height of the content box of block `c` in flow, whose parent
        /// the walk is in, where it is definite, or null: a length, a percent
        /// of a definite height, or one that a limit of a percent bounds.
        fn knownHeight(pass: *const Self, c: usize) ?f32 {
            if (pass.fixedHeight(c)) |height| return height;
            if (!pass.isDefiniteLate(c)) return null;
            const padding = pass.columns.layout[c].padding;
            return @max(pass.columns.rect[c].h - padding.top - padding.bottom, 0);
        }

        /// Places the floats that wait in `walk`, which wait no more.
        fn settleWaiting(pass: *const Self, walk: *const css_flow.Walk, floats: *css_float.Scratch) Error!void {
            if (floats.waiting.items.len == walk.first) return;
            try pass.placeWaiting(walk, floats);
            floats.waiting.shrinkRetainingCapacity(walk.first);
        }

        /// Places the floats that wait in `walk` as `placeFloats` does, and
        /// lays each out across again that `placeFloats` finds between the
        /// device pixels of the place it was laid out in.
        fn placeWaiting(pass: *const Self, walk: *const css_flow.Walk, floats: *css_float.Scratch) Error!void {
            if (!try placeFloats(pass.scratch.gpa, pass.columns, floats, walk, pass.scale)) return;
            for (floats.waiting.items[walk.first..]) |float| if (float.is_between) try pass.arrangeFloat(float.node, float.x, floats);
        }

        /// Lays out float `c` across again with its left border edge at `x`,
        /// so that the edges and the glyphs inside round from there.
        noinline fn arrangeFloat(pass: *const Self, c: usize, x: f32, floats: *css_float.Scratch) Error!void {
            const columns = pass.columns;
            const height = columns.rect[c].h;
            _ = try pass.measure(.horizontal, c, columns.end[c], pass.context);
            columns.rect[c].x = x;
            columns.rect[c].w = floats.widths.items[c];
            floats.starts.items[c] = x;
            try pass.arrange(.horizontal, c, columns.end[c]);
            _ = try pass.measure(.vertical, c, columns.end[c], pass.context);
            columns.rect[c].h = height;
        }

        /// Where `clear` puts the next box of `walk`. The floats that wait
        /// have their place first when it names one of them, where the
        /// margins before the box put them.
        fn clearanceOf(pass: *const Self, clear: style.Clear, walk: *css_flow.Walk, floats: *css_float.Scratch) Error!css_flow.Clearance {
            const is_exact = walk.isWaitingFor(clear);
            if (is_exact) {
                _ = walk.settle();
                try pass.settleWaiting(walk, floats);
            }
            const bottom = css_float.clearance(floats.current(), clear);
            if (is_exact) return .{ .exact = bottom };
            return if (bottom == -std.math.inf(f32)) .none else .{ .least = bottom };
        }

        /// Whether text `c`, which may be a paragraph, lays its lines out in
        /// the block formatting context around it.
        fn hasFlowingLines(pass: *const Self, c: usize) bool {
            const record = pass.columns.rareLayoutOf(c);
            return pass.columns.layout[c].scroll == .none and record.context == .around and record.display != .flow_root;
        }

        /// Lays out the lines of text `c`, the innermost box of `walk`,
        /// around the floats beside them.
        fn walkText(pass: *const Self, c: usize, walk: *css_flow.Walk, floats: *css_float.Scratch) Error!void {
            const top = if (walk.isOpen()) walk.probe() else walk.edge;
            const lines = try pass.linesAround(c, top, floats);
            if (floats.is_heard) {
                if (!walk.isOpen()) walk.edge = top + lines;
                return pass.joinOwnFloats(c, top, floats);
            }
            const above = walk.frame.above;
            const beside = try pass.textBesideFloats(c, top - above, lines, floats);
            walk.frame.content = beside + above;
            walk.edge = beside + pass.columns.rect[c].h - pass.columns.layout[c].padding.bottom;
        }

        /// Places box `c` of block container `n`, whose content box starts at
        /// `left` and is `width` wide, clear of the floats of `walk`, as CSS
        /// 2.2 §9.5 asks of a box that starts a formatting context. Below
        /// floats that waited for its margin, the margin moves them no more.
        fn besideFloats(pass: *const Self, n: usize, c: usize, walk: *css_flow.Walk, clearance: css_flow.Clearance, left: f32, width: f32, floats: *css_float.Scratch) Error!void {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const margin = columns.marginOn(flexbox, .top, width, 0);
            const before = walk.margins;
            const placed = floats.areas.items.len;
            walk.margins.add(margin);
            const flow = walk.probe();
            const floor = switch (clearance) {
                .none => flow,
                .least => |bottom| @max(bottom, flow),
                .exact => |bottom| bottom,
            };
            var top = floor;
            var is_apart = floor != flow;
            if (!is_apart) {
                try pass.placeWaiting(walk, floats);
                top = try pass.fitBeside(n, c, flow, left, width, floats);
                is_apart = walk.isOpen() and margin != 0 and top > flow;
                if (is_apart) floats.areas.shrinkRetainingCapacity(placed);
            }
            if (is_apart) {
                walk.margins = before;
                const around = walk.settle();
                try pass.placeWaiting(walk, floats);
                top = try pass.fitBeside(n, c, if (floor != flow) floor else around, left, width, floats);
            } else _ = walk.settle();
            floats.waiting.shrinkRetainingCapacity(walk.first);
            floats.offsets.items[c] = walk.pass(top, columns.rect[c].h, columns.marginOn(flexbox, .bottom, width, 0));
        }

        /// Whether the width of box `c`, or a limit of it, is `stretch`.
        inline fn stretchesAcross(pass: *const Self, c: usize) bool {
            const flexbox = pass.columns.rareLayoutOf(c);
            if (flexbox.lengths == Tape.RareLayout.none) return false;
            const calculations = &pass.columns.lengths[flexbox.lengths].calculations;
            return isStretch(calculations.width) or isStretch(calculations.min_width) or isStretch(calculations.max_width);
        }

        /// Gives `declared`, the widths of box `c`, the limits that
        /// `stretch` makes of the `room` that the floats beside it leave.
        noinline fn stretchBeside(pass: *const Self, c: usize, declared: *block.Declared, room: f32) void {
            const calculations = &pass.columns.lengthsOf(pass.columns.rareLayoutOf(c)).calculations;
            if (isStretch(calculations.min_width)) declared.least = room;
            if (isStretch(calculations.max_width)) declared.most = room;
        }

        /// Finds the first place from `flow` down where the border box of `c`
        /// fits between the margin boxes of the floats beside its whole
        /// height, lays it out there, and returns the place. A width that is
        /// `auto` fills the room it finds, and what is inside it can then
        /// make the box taller, which can bring it beside more floats.
        fn fitBeside(pass: *const Self, n: usize, c: usize, flow: f32, left: f32, width: f32, floats: *css_float.Scratch) Error!f32 {
            const rect = &pass.columns.rect[c];
            const right = left + width;
            const is_table = flexible and pass.isTableBox(c);
            const declared = try pass.declaredAcross(c, width, is_table);
            const entries = pass.scratch.block.entries.items;
            const is_shrunk = pass.columns.layout[c].width == .fit_content or
                (pass.columns.layout[c].width == .fit and (entries[c].justify != .auto or is_table));
            const is_reversed = entries[n].is_right_to_left;
            const own = try pass.usedAcross(n, c, width, declared);
            var y = flow;
            var height: f32 = 0;
            while (true) {
                const areas = floats.current();
                const band = css_float.roomForBox(areas, y, y + height, left, right);
                const is_narrow = band.left > left or band.right < right;
                var x = left + own.margin_left;
                var w = own.width;
                if (is_narrow) {
                    // A margin is from the edge of the content box, and the
                    // floats may stand in it. Beside one a negative margin
                    // gives no room, as browsers have it.
                    const before = declared.margin_left orelse 0;
                    const after = declared.margin_right orelse 0;
                    const start = @max(band.left, left + before);
                    const end = @min(band.right, right - after);
                    if (is_shrunk) _ = try pass.measure(.horizontal, c, pass.columns.end[c], pass.context);
                    var inside = declared;
                    if (is_shrunk) {
                        inside = try pass.declaredAcross(c, @max(end - start, 0), is_table);
                        // A share is of the containing block, whatever the
                        // floats leave of it.
                        const record = pass.columns.rareLayoutOf(c);
                        if (record.max_width == .percent) inside.most = declared.most;
                        if (record.min_width == .percent) inside.least = @max(inside.least, declared.least);
                    }
                    if (inside.margin_left != null) inside.margin_left = 0;
                    if (inside.margin_right != null) inside.margin_right = 0;
                    // No `auto` width is less than what its negative margins
                    // add to a box with no room (CSS 2.2 §10.3.3).
                    if (inside.width == null) inside.least = @max(inside.least, @min(-(before + after), inside.most));
                    if (pass.stretchesAcross(c)) pass.stretchBeside(c, &inside, end - start);
                    const used = try pass.usedAcross(n, c, end - start, inside);
                    // The margin on the side it does not start from keeps no
                    // room: only the border box stands clear of the floats.
                    const room = if (is_reversed) end - band.left else band.right - start;
                    if (used.width > room + css_float.tolerance) {
                        y = css_float.belowForBox(areas, y, y + height) orelse return y;
                        height = 0;
                        continue;
                    }
                    x = start + used.margin_left;
                    w = used.width;
                }
                try pass.moveAcross(c, x, w, is_shrunk);
                if (rect.h <= height) return y;
                height = rect.h;
            }
        }

        /// Puts box `c`, which is laid out, at `x` and makes it `w` wide,
        /// which lays out what is inside it again where that changes its
        /// width, or always with `is_measured`.
        fn moveAcross(pass: *const Self, c: usize, x: f32, w: f32, is_measured: bool) Error!void {
            const columns = pass.columns;
            const rect = &columns.rect[c];
            const scale = pass.scale;
            const start = @floor(x * scale + 0.5) / scale;
            const end = @floor((x + w) * scale + 0.5) / scale;
            if (!is_measured and @abs(end - start - rect.w) < css_float.tolerance) {
                const moved = start - rect.x;
                if (moved != 0) for (columns.rect[c..columns.end[c]]) |*inside| {
                    inside.x += moved;
                };
                return;
            }
            _ = try pass.measure(.horizontal, c, columns.end[c], pass.context);
            rect.x = x;
            rect.w = w;
            pass.scratch.block.entries.items[c].width = w;
            try pass.arrange(.horizontal, c, columns.end[c]);
            const shared = rect.h;
            _ = try pass.measure(.vertical, c, columns.end[c], pass.context);
            if (columns.layout[c].height == .percent and pass.scratch.block.entries.items[c].has_definite_height) rect.h = shared;
        }

        /// The height of the content of leaf `c` laid out around the floats
        /// of the walk, with its content box starting `top` below the root's,
        /// which the leaf callback hands to a paragraph through the float
        /// scratch. A text that is no paragraph takes no notice, and the
        /// scratch says so in `is_heard`.
        fn linesAround(pass: *const Self, c: usize, top: f32, floats: *css_float.Scratch) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[c];
            const x = columns.rect[c].x + layout.padding.left;
            const width = @max(columns.rect[c].w - layout.padding.left - layout.padding.right, 0);
            floats.asked.clearRetainingCapacity();
            for (floats.current()) |area| {
                if (area.bottom > top) try floats.asked.append(pass.scratch.gpa, area.seenFrom(x, top, floats.scale));
            }
            floats.is_asking = true;
            floats.is_heard = false;
            defer floats.is_asking = false;
            return (try leafSize(pass.context, @fromBackingInt(@intCast(c)), width)).h;
        }

        /// Adds to the floats of the walk those that paragraph `c`, whose
        /// content box starts `top` below the root's, declares among its
        /// runs and placed as it laid its lines out, so that what comes
        /// after it stands clear of them and the root holds them, as CSS 2.2
        /// section 9.5 has a float in a paragraph float in the paragraph's
        /// block formatting context.
        fn joinOwnFloats(pass: *const Self, c: usize, top: f32, floats: *css_float.Scratch) Allocator.Error!void {
            const paragraphs = pass.scratch.paragraphs orelse return;
            const own = paragraphs.kept.items[floats.heard].lines.own.items;
            if (own.len == 0) return;
            const columns = pass.columns;
            const x = columns.rect[c].x + columns.layout[c].padding.left;
            const scale = floats.scale;
            for (own) |area| {
                try floats.areas.append(pass.scratch.gpa, .{
                    .left = x + area.left / scale,
                    .right = x + area.right / scale,
                    .top = top + area.top / scale,
                    .bottom = top + area.bottom / scale,
                    .side = area.side,
                    .shape = area.shape,
                });
            }
        }

        /// Places text `c`, a leaf that is no paragraph, whose top border
        /// edge the flow puts at `flow` and whose content is `content` high
        /// at the width of its content box. A text cuts all its lines at one
        /// width, so where a float stands beside it, its content box narrows
        /// to the room the floats beside all its lines leave, which CSS 2.2
        /// section 9.5 leaves each line box beside a float, and the text is
        /// cut again for that room. Where the room holds no line of it, it
        /// moves down past the floats beside it, as a line box with no room
        /// for its content does. Returns where its top border edge goes,
        /// from the top of the root's content box, and leaves its new
        /// width and height in its rectangle.
        ///
        /// A context that can cut each row of a text in its own room does
        /// so, by `textAround`. With any other, the lines below the floats
        /// keep the width of those beside them, where CSS widens each line
        /// box that no float stands beside.
        fn textBesideFloats(pass: *const Self, c: usize, flow: f32, content: f32, floats: *css_float.Scratch) Error!f32 {
            const columns = pass.columns;
            const rect = &columns.rect[c];
            const padding = columns.layout[c].padding;
            const node: Tape.Node = @fromBackingInt(@intCast(c));
            const start = rect.x + padding.left;
            const end = rect.x + rect.w - padding.right;
            const above = padding.top;
            var y = flow;
            var height = content;
            var band = css_float.room(floats.current(), y + above, y + above + height, start, end);
            if (!band.has_beside) {
                rect.h = pass.flowExtent(c, content);
                try pass.cutExactly(c);
                return flow;
            }
            const least = (try leafSize(pass.context, node, 0)).w;
            if (try pass.textAround(c, flow, least, floats)) |top| return top;
            // Each turn narrows the room or moves past a float, so a few
            // turns settle it; the last stands where floats keep narrowing.
            for (0..8) |_| {
                if (band.has_beside and band.width() + css_float.tolerance < least) {
                    y = (css_float.below(floats.current(), y + above, y + above + height) orelse break) - above;
                } else {
                    const cut = @max(band.width(), 0);
                    height = (try leafSize(pass.context, node, cut)).h;
                }
                const next = css_float.room(floats.current(), y + above, y + above + height, start, end);
                if (next.left == band.left and next.right == band.right and next.has_beside == band.has_beside) break;
                band = next;
            }
            const scale = floats.scale;
            const left = @floor(band.left * scale + 0.5) / scale;
            const right = @max(@floor(band.right * scale + 0.5) / scale, left);
            height = (try leafSize(pass.context, node, right - left)).h;
            rect.x = left - padding.left;
            rect.w = right - left + padding.left + padding.right;
            rect.h = pass.flowExtent(c, height);
            return y;
        }

        /// Places text `c` as `textBesideFloats` does, but with each of its
        /// rows cut in the room the floats beside that row leave, and moved
        /// down past them where that room holds less than the row's first
        /// piece that no break cuts, as CSS 2.2 section 9.5 lays each line
        /// box beside floats and leaves the line boxes below them whole.
        /// The context answers no size for a text whose first row moves
        /// so, and the text then moves down past the first float beside
        /// that row and asks again, so that its box starts at its first
        /// row. Returns where its top border edge goes, from the top of the
        /// root's content box, and leaves its height in its rectangle, or
        /// returns null where the context cuts a text at one width. The
        /// context finds each row's first piece, so `least` goes unread.
        fn textAround(pass: *const Self, c: usize, flow: f32, _: f32, floats: *css_float.Scratch) Error!?f32 {
            if (comptime !std.meta.hasMethod(Context, "sizeAround")) return null;
            const columns = pass.columns;
            const rect = &columns.rect[c];
            const padding = columns.layout[c].padding;
            const node: Tape.Node = @fromBackingInt(@intCast(c));
            const start = rect.x + padding.left;
            const width = @max(rect.w - padding.left - padding.right, 0);
            const baselines = leafBaselines(pass.context, node, width) orelse return null;
            if (baselines.row_height <= 0) return null;
            var y = flow;
            while (true) {
                const top = y + padding.top;
                floats.asked.clearRetainingCapacity();
                for (floats.current()) |area| {
                    if (area.bottom > top) try floats.asked.append(pass.scratch.gpa, area.seenFrom(start, top, floats.scale));
                }
                if (try leafSizeAround(Error, pass.context, node, width, floats.asked.items)) |size| {
                    rect.h = pass.flowExtent(c, size.h);
                    return y;
                }
                y = (css_float.below(floats.current(), top, top + baselines.row_height) orelse return null) - padding.top;
            }
        }

        /// The extent down of element `c` whose content is `content` high,
        /// as the pass going up gives it.
        fn flowExtent(pass: *const Self, c: usize, content: f32) f32 {
            const columns = pass.columns;
            const layout = &columns.layout[c];
            const has_flexbox = columns.flexbox[c] != Tape.RareLayout.none;
            // A grid is no block and holds no lines, so what is contained is
            // the explicit size alone.
            const inside = if (flexible and columns.asked == Columns.asks_all) columns.containedContent(.vertical, columns.rareLayoutOf(c)) orelse content else content;
            const padding = layout.padding.top + layout.padding.bottom;
            const padded = inside + padding;
            const extent: f32 = switch (layout.height) {
                .fit => |fit| @max(@min(padded, fit.max), fit.min),
                .grow => if (Axis.vertical.scrolls(layout.scroll)) padding else padded,
                .fixed => |length| atLeast(length, padding),
                // A percent of a height that is `auto`.
                .percent => padded,
                .min_content, .max_content, .fit_content => padded,
            };
            return if (has_flexbox) pass.ownExtent(.vertical, c, extent) else extent;
        }

        /// What child `c` adds along the direction to a parent that fits
        /// its content: its basis where that is a length, else its extent,
        /// between its limits, and its margins.
        inline fn mainContribution(pass: *const Self, comptime axis: Axis, c: usize, basis: ?f32) Error!f32 {
            const columns = pass.columns;
            const own = axis.extent(&columns.rect[c]).*;
            if (columns.flexbox[c] == Tape.RareLayout.none) return own;
            const flexbox = columns.rareLayoutOf(c);
            const size = switch (flexbox.flex.basis) {
                .auto => own,
                .min_content, .max_content, .fit_content => if (axis == .horizontal) own else try pass.basisContribution(axis, c, own),
                // An item that grows and shrinks is as wide as it is without
                // a basis (css-flexbox-1 §9.9.1).
                .fixed => if (axis == .horizontal and flexbox.flex.grow > 0 and flexbox.flex.shrink > 0) own else try pass.basisContribution(axis, c, own),
                .content, .percent => try pass.basisContribution(axis, c, own),
            };
            return size + pass.margins(axis, c, basis);
        }

        /// What child `c`, whose own size is `own`, adds along the direction
        /// before its margins, by its basis. Across, a length gives it the
        /// max-content contribution of css-flexbox-1 §9.9.1: its own size,
        /// but no larger than the basis where it does not grow, and no
        /// smaller where it does not shrink. Down, it is the length, or the
        /// content where the basis is a size of that. Its limits
        /// hold either, its automatic minimum among them. Out of
        /// line, as most items have a basis of `auto`.
        noinline fn basisContribution(pass: *const Self, comptime axis: Axis, c: usize, own: f32) Error!f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const sides = columns.layout[c].padding;
            const padding = axis.leading(sides) + axis.trailing(sides);
            const size = switch (flexbox.flex.basis) {
                .fixed => |length| basis: {
                    const base = atLeast(length + boxExtra(flexbox, padding), padding);
                    var size = base;
                    if (axis == .horizontal) {
                        const least = if (flexbox.flex.shrink > 0) 0 else base;
                        const most = if (flexbox.flex.grow > 0) std.math.inf(f32) else base;
                        size = @max(@min(own, most), least);
                    }
                    if (size < own and axis.minimum(flexbox) == .auto) {
                        // The width that the ratio makes of a definite height
                        // is the least of its content (css-flexbox-1 §4.5).
                        const has_ratio_width = axis == .horizontal and columns.layout[c].width == .fit;
                        const by_ratio = if (has_ratio_width) pass.transferred(axis, c) else null;
                        size = @max(size, pass.automaticMinimum(axis, c, size, own) orelse by_ratio orelse try pass.contentMinimum(axis, c, std.math.inf(f32), own));
                    }
                    break :basis size;
                },
                // A basis of `content` is the size the ratio gives, where
                // `heldExtent` left the size the item declares.
                .content => pass.transferred(axis, c) orelse if (axis == .horizontal or columns.layout[c].height == .fit) own else try pass.contentOf(axis, c),
                .percent => if (axis == .horizontal) return own else pass.transferred(axis, c) orelse if (columns.layout[c].height == .fit) return own else try pass.contentOf(axis, c),
                .min_content, .max_content, .fit_content => if (axis == .horizontal or columns.layout[c].height == .fit) own else try pass.contentOf(axis, c),
                .auto => own,
            };
            return columns.clampResolved(axis, flexbox, padding, null, size);
        }

        /// The size across of the lines of `n`, which wraps, from the line
        /// of each child that the pass along its direction left in its
        /// position along `axis`.
        fn linesContent(pass: Self, comptime axis: Axis, n: usize, basis: ?f32) f32 {
            const flexbox = pass.columns.rareLayoutOf(n);
            var items: Items = .init(pass.columns, n);
            var total: f32 = 0;
            var count: u32 = 0;
            while (pass.nextLine(axis, n, &items, basis, null, false)) |line| {
                total += line.total();
                count += 1;
            }
            if (count > 1) total += atLeast(flexbox.line_gap, 0) * @as(f32, @floatFromInt(count - 1));
            return total;
        }

        /// The cross size of the line that starts at `items`, which it then
        /// leaves at the start of the next line, or null when no line is
        /// left. A child's line is in its position across, where the pass
        /// along the direction left it.
        fn nextLine(pass: Self, comptime axis: Axis, n: usize, items: *Items, basis: ?f32, inner: ?f32, mirror: bool) ?LineCross {
            var line: LineCross = .{};
            var index: f32 = undefined;
            while (true) {
                var probe = items.*;
                const c = probe.next() orelse break;
                const at = axis.position(&pass.columns.rect[c]).*;
                if (line.count == 0) index = at else if (at != index) break;
                items.* = probe;
                if (axis == .horizontal) pass.addToColumn(n, c, basis, inner, mirror, &line) else pass.addToLine(axis, n, c, basis, inner, mirror, &line);
            }
            return if (line.count == 0) null else line;
        }

        /// Adds child `c` of `n` to `line`, with the size across that it
        /// has before any stretch. `inner` is the content box of `n` across,
        /// or null while it is not known. Of a baseline it looks in a row
        /// alone, and `addToColumn` does in a column.
        fn addToLine(noalias pass: *const Self, comptime axis: Axis, n: usize, c: usize, basis: ?f32, inner: ?f32, mirror: bool, line: *LineCross) void {
            const columns = pass.columns;
            line.count += 1;
            const extent = pass.crossExtent(axis, n, c, inner);
            // An item without a record has no margins and no limits, and
            // aligns as `n` says.
            if (columns.flexbox[c] == Tape.RareLayout.none and (axis == .horizontal or !columns.layout[n].align_cross.isBaseline())) {
                line.size = atLeast(line.size, extent);
                return;
            }
            const flexbox = columns.rareLayoutOf(c);
            const size = pass.limitedAcross(axis, c, inner, extent);
            const margin = flexbox.margin;
            const leading = columns.marginOn(flexbox, axis.before(), basis, 0);
            const trailing = columns.marginOn(flexbox, axis.after(), basis, 0);
            const outer = size + leading + trailing;
            if (axis == .vertical) {
                const alignment = columns.alignOf(n, c);
                // An item with an auto margin aligns by it instead
                // (css-flexbox-1 §8.1).
                if (alignment.isBaseline() and margin.top != .auto and margin.bottom != .auto) {
                    @branchHint(.unlikely);
                    return pass.addBaseline(axis, c, alignment, size, if (mirror) trailing else leading, outer, mirror, line);
                }
            }
            line.size = atLeast(line.size, outer);
        }

        /// `addToLine` for a line of column `n`, whose items align by a baseline
        /// that runs down. Out of line, as few columns wrap or align so.
        noinline fn addToColumn(pass: *const Self, n: usize, c: usize, basis: ?f32, inner: ?f32, mirror: bool, line: *LineCross) void {
            const columns = pass.columns;
            const alignment = columns.alignOf(n, c);
            const flexbox = columns.rareLayoutOf(c);
            if (!alignment.isBaseline() or flexbox.margin.left == .auto or flexbox.margin.right == .auto) return pass.addToLine(.horizontal, n, c, basis, inner, mirror, line);
            line.count += 1;
            const size = pass.limitedAcross(.horizontal, c, inner, pass.crossExtent(.horizontal, n, c, inner));
            const left = columns.marginOn(flexbox, .left, basis, 0);
            const right = columns.marginOn(flexbox, .right, basis, 0);
            pass.addBaseline(.horizontal, c, alignment, size, if (mirror) right else left, size + left + right, mirror, line);
        }

        /// Adds item `c` to `line`, `size` long across it and `outer` long
        /// with its margins, of which `before` lies before it, whose first
        /// or last baseline `alignment` lines up. Out of line, as few items
        /// align so.
        noinline fn addBaseline(pass: Self, comptime axis: Axis, c: usize, alignment: style.AlignCross, size: f32, before: f32, outer: f32, mirror: bool, line: *LineCross) void {
            const shared = pass.shareOf(axis, c, alignment == .baseline, size, mirror);
            if (shared.is_at_start) {
                const ascent = before + shared.reach;
                line.ascent = @max(line.ascent, ascent);
                line.descent = @max(line.descent, outer - ascent);
            } else {
                const descent = outer - before - size + shared.reach;
                line.last_ascent = @max(line.last_ascent, outer - descent);
                line.last_descent = @max(line.last_descent, descent);
            }
        }

        /// Whether the items that share the baseline of an item stand at the
        /// start of the line, as its cross axis runs, and how far from the edge
        /// of the item there the baseline lies.
        const LineShare = struct { is_at_start: bool, reach: f32 };

        /// The `LineShare` of item `c`, `size` long across, for its alignment by
        /// its first baseline or its last. Inline, for the loop over the items
        /// of a line.
        inline fn shareOf(pass: *const Self, comptime axis: Axis, c: usize, is_first: bool, size: f32, mirror: bool) LineShare {
            if (!can_turn and axis == .vertical) {
                const own = if (is_first) pass.ascentOf(c) else pass.descentOf(c);
                return .{ .is_at_start = is_first, .reach = if (mirror) size - own else own };
            }
            const edge = pass.sharedEdge(axis, c, size, is_first);
            // `wrap-reverse` turns the cross axis around without the item, and
            // so what it aligns to.
            const is_turned = pass.columns.rareLayoutOf(pass.scratch.parents[c]).wrap.isReversed();
            return .{
                .is_at_start = (edge.is_high != is_turned) == mirror,
                .reach = if (is_turned) size - edge.reach else edge.reach,
            };
        }

        /// The size across of child `c` of `n` before any stretch: its extent, or its
        /// percent of `inner` once that is known, between its limits. Inline, since
        /// the call costs each flex item more than the arms of the sizes of content.
        inline fn crossSize(pass: anytype, comptime axis: Axis, n: usize, c: usize, inner: ?f32) f32 {
            return pass.limitedAcross(axis, c, inner, pass.crossExtent(axis, n, c, inner));
        }

        /// `crossSize` before the limits of `c`.
        inline fn crossExtent(pass: anytype, comptime axis: Axis, n: usize, c: usize, inner: ?f32) f32 {
            const columns = pass.columns;
            const extent = axis.extent(&columns.rect[c]).*;
            const layout = &columns.layout[c];
            return switch (axis.sizing(layout)) {
                .percent => |fraction| share: {
                    const known = inner orelse break :share extent;
                    if (!pass.isShareDefinite(axis, n)) break :share extent;
                    const flexbox = columns.rareLayoutOf(c);
                    break :share columns.resolvedShare(axis.names().size, flexbox, fraction, known, axis.leading(layout.padding) + axis.trailing(layout.padding));
                },
                .fit, .grow, .fixed, .min_content, .max_content, .fit_content => extent,
            };
        }

        /// `extent` between the limits across of child `c`, which are of
        /// `inner` where they are a percent.
        inline fn limitedAcross(pass: anytype, comptime axis: Axis, c: usize, inner: ?f32, extent: f32) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const padding = columns.layout[c].padding;
            return columns.clampResolved(axis, flexbox, axis.leading(padding) + axis.trailing(padding), inner, extent);
        }

        /// How far below its top edge the first baseline of `c` lies, as
        /// its own layout at its measured size puts it. A box takes the
        /// baseline of a child, a text that of its first line, and a leaf
        /// that reports none has one at its bottom edge, as CSS Box
        /// Alignment section 9.1 synthesizes one.
        fn ascentOf(pass: *const Self, c: usize) f32 {
            const columns = pass.columns;
            var e = c;
            var offset: f32 = 0;
            while (columns.kind[e] == .box and columns.end[e] > e + 1) {
                if (pass.hasNoBaseline(e)) return offset + pass.standInEdge(e);
                if (flexible) return offset + (pass.innerBaseline(e, true) orelse pass.standInEdge(e));
                const layout = &columns.layout[e];
                const first = e + 1;
                const flexbox = columns.rareLayoutOf(first);
                const top = columns.marginOn(flexbox, .top, null, 0);
                offset += layout.padding.top + top;
                if (layout.direction == .row) {
                    const inner = columns.rect[e].h - layout.padding.top - layout.padding.bottom;
                    const free = inner - columns.rect[first].h - top - columns.marginOn(flexbox, .bottom, null, 0);
                    const alignment = columns.alignOf(e, first);
                    offset += switch (alignment) {
                        .start, .stretch, .fill, .baseline => 0,
                        .center => @max(free, 0) / 2,
                        .end, .last_baseline => @max(free, 0),
                        else => crossOffset(.vertical, alignment, &default_rare_layout, &default_rare_layout, free),
                    };
                }
                e = first;
            }
            const found = pass.baselinesOf(e) orelse return offset + pass.standInEdge(e);
            return offset + columns.layout[e].padding.top + found.first;
        }

        /// How far below the top of its border box the baseline of element `e`
        /// lies where it holds none: at the line-under edge, or halfway on a
        /// central baseline (css-align-3 §9.1).
        fn standInEdge(pass: *const Self, e: usize) f32 {
            const height = pass.columns.rect[e].h;
            if (!can_turn) return height;
            const around = pass.columns.rareLayoutOf(pass.scratch.parents[e]).marks.lines;
            return underEdge(edgeLines(pass.columns.rareLayoutOf(e).marks.lines, around), height);
        }

        /// `standInEdge`, from the bottom of the border box up.
        fn overStandInEdge(pass: *const Self, e: usize) f32 {
            return if (can_turn) pass.columns.rect[e].h - pass.standInEdge(e) else 0;
        }

        /// The baseline that item `c` of a grid or of a flex line, `extent` long
        /// along `axis`, aligns by, its first or its last, and the end at which
        /// those that share it stand. Its own writing mode says where that is,
        /// unless its blocks follow each other across the axis: then its border
        /// box gives one, in the mode of its container or in the one that
        /// css-align-3 §9.1 has it assume, and in the middle where the container
        /// has the central baseline (§9.3). Out of line, as few items align so.
        noinline fn sharedEdge(pass: *const Self, comptime axis: Axis, c: usize, extent: f32, is_first: bool) css_grid.Baseline {
            const flexbox = pass.columns.rareLayoutOf(c);
            if (!can_turn) return switch (axis) {
                .vertical => .{ .is_high = !is_first, .reach = if (is_first) pass.ascentOf(c) else pass.descentOf(c) },
                .horizontal => .{ .is_high = is_first == flexbox.is_rtl, .reach = if (is_first == flexbox.is_rtl) extent else 0 },
            };
            const frame = frameOf(pass.scratch);
            const around = pass.columns.rareLayoutOf(pass.scratch.parents[c]).marks.lines;
            const region: ?*const css_regions.Region = pass.context.region(@fromBackingInt(@intCast(c)));
            const own = if (region) |found| found.mode else flexbox.writingMode();
            const runs_across = own.isOrthogonal(frame) == (axis == .horizontal);
            const mode: style.WritingMode = if (runs_across)
                own
            else if (around.mode().isOrthogonal(frame) == (axis == .horizontal))
                around.mode()
            else if (own.isVertical())
                .horizontal_tb
            else if (flexbox.is_rtl)
                .vertical_rl
            else
                .vertical_lr;
            const held: ?f32 = if (!runs_across)
                null
            else if (region) |found|
                (if (found.baselines) |baselines| (if (is_first) baselines.first else baselines.last) else null)
            else
                pass.heldBaseline(c, is_first);
            // The items align by the dominant baseline of their container.
            const from_start = held orelse if (around.isCentral()) extent / 2 else underEdge(.of(mode, true), extent);
            return .{
                .is_high = startsHigh(mode, axis, frame) == is_first,
                .reach = if (is_first) from_start else extent - from_start,
            };
        }

        /// How far below its top edge the first or the last baseline of `c`
        /// lies, or null where it holds none.
        fn heldBaseline(pass: *const Self, c: usize, is_first: bool) ?f32 {
            const columns = pass.columns;
            if (columns.kind[c] == .box and columns.end[c] > c + 1) return if (pass.hasNoBaseline(c)) null else pass.innerBaseline(c, is_first);
            const found = pass.baselinesOf(c) orelse return null;
            return columns.layout[c].padding.top + if (is_first) found.first else found.last;
        }

        /// Whether element `e` has no baseline whatever it holds, as layout
        /// containment leaves it (css-contain-2 §containment-layout).
        fn hasNoBaseline(pass: *const Self, e: usize) bool {
            return flexible and pass.columns.asked == Columns.asks_all and pass.columns.rareLayoutOf(e).contain.layout;
        }

        /// What the context says of the baselines of element `e` when it is
        /// a leaf, at the width its content box has now.
        fn baselinesOf(pass: *const Self, e: usize) ?Baselines {
            const columns = pass.columns;
            if (columns.kind[e] != .text and columns.kind[e] != .slot) return null;
            if (pass.hasNoBaseline(e)) return null;
            const padding = columns.layout[e].padding;
            const width = @max(columns.rect[e].w - padding.left - padding.right, 0);
            var found = leafBaselines(pass.context, @fromBackingInt(@intCast(e)), width) orelse return null;
            if (flexible and pass.has_shares) {
                @branchHint(.unlikely);
                const flexbox = columns.rareLayoutOf(e);
                if (!flexbox.has_padding_share or flexbox.align_content == .stretch or columns.kind[e] != .text) return found;
                // `alignTexts` asks for the same height, and returns what fails.
                const shift = pass.textShift(e) catch 0;
                found.first += shift;
                found.last += shift;
            }
            return found;
        }

        /// How far above its bottom edge the last baseline of `c` lies, as
        /// `ascentOf` finds the first from its last child.
        fn descentOf(pass: *const Self, c: usize) f32 {
            const columns = pass.columns;
            var e = c;
            var offset: f32 = 0;
            while (columns.kind[e] == .box and columns.end[e] > e + 1) {
                if (pass.hasNoBaseline(e)) return offset + pass.overStandInEdge(e);
                if (flexible) return offset + columns.rect[e].h - (pass.innerBaseline(e, false) orelse pass.standInEdge(e));
                const layout = &columns.layout[e];
                var last = e + 1;
                while (columns.end[last] < columns.end[e]) last = columns.end[last];
                const flexbox = columns.rareLayoutOf(last);
                const bottom = columns.marginOn(flexbox, .bottom, null, 0);
                offset += layout.padding.bottom + bottom;
                if (layout.direction == .row) {
                    const inner = columns.rect[e].h - layout.padding.top - layout.padding.bottom;
                    const free = inner - columns.rect[last].h - bottom - columns.marginOn(flexbox, .top, null, 0);
                    const alignment = columns.alignOf(e, last);
                    offset += switch (alignment) {
                        .start, .stretch, .fill, .baseline => @max(free, 0),
                        .center => @max(free, 0) / 2,
                        .end, .last_baseline => 0,
                        else => free - crossOffset(.vertical, alignment, &default_rare_layout, &default_rare_layout, free),
                    };
                }
                e = last;
            }
            const found = pass.baselinesOf(e) orelse return offset + pass.overStandInEdge(e);
            return offset + @max(columns.rect[e].h - columns.layout[e].padding.top - found.last, 0);
        }

        /// How far below the top edge of box `n` its first baseline lies, or
        /// its last where `is_first` is false, by what it lays its children
        /// out as, or null where it has none. That of a box that scrolls or
        /// hides what overflows it stays inside its border edges (css-align-3
        /// §9.1). Out of line, as few boxes align by a baseline.
        noinline fn innerBaseline(pass: *const Self, n: usize, is_first: bool) ?f32 {
            const columns = pass.columns;
            const baseline = (if (pass.isTableBox(n))
                pass.tableBaseline(n, is_first)
            else if (columns.isBlock(n))
                pass.blockBaseline(n, is_first)
            else if (gridded and isGridContainer(columns, n))
                pass.gridBaseline(n, is_first)
            else
                pass.flexBaseline(n, is_first)) orelse return null;
            if (columns.layout[n].scroll == .none and columns.rareLayoutOf(n).context != .scroll_container) return baseline;
            return std.math.clamp(baseline, 0, columns.rect[n].h);
        }

        /// How far below the top edge of grid container `n` its first or its
        /// last baseline lies, with its rows at its measured height: that of
        /// the item `css_grid.Layout.baselineItem` names, or null where it has
        /// none (css-grid-2 §10.7).
        noinline fn gridBaseline(pass: *const Self, n: usize, is_first: bool) ?f32 {
            const columns = pass.columns;
            const own = pass.gridOf(n);
            const parts = pass.gridParts(own.root);
            const padding = columns.layout[n].padding;
            const inner = @max(columns.rect[n].h - padding.top - padding.bottom, 0);
            // Layout asks for the same rows, and returns what fails.
            const start = parts.layout.settleRows(pass.scratch.gpa, parts.template, parts.items, own.item, pass.rowSpace(own.root, parts.layout, inner), inner) catch return null;
            pass.noteLanes(parts, own.item);
            const item = parts.layout.baselineItem(parts.template, parts.items, own.item, is_first) orelse return null;
            const c = parts.nodes[item.index];
            const rect = parts.layout.itemRect(item.index);
            const measured = columns.rect[c].h;
            columns.rect[c].h = rect.h;
            defer columns.rect[c].h = measured;
            return padding.top + rect.y - start + if (item.takes_first) pass.ascentOf(c) else rect.h - pass.descentOf(c);
        }

        /// Finds which items give their baselines to the container of
        /// `grid-lanes` that is item `subgrid` of the grid of `parts`, or that
        /// grid for null, where they stack down.
        fn noteLanes(pass: *const Self, parts: GridParts, subgrid: ?usize) void {
            const layout = if (subgrid) |index| &parts.layout.subgrids.items[parts.layout.placed.items[index].child] else parts.layout;
            if (layout.stack.axis != .vertical) return;
            css_grid_lanes.noteBaselines(layout, GridSizes{ .pass = pass.*, .nodes = parts.nodes });
        }

        /// The grid that grid container `n` is in: the element that lays it
        /// out, `n` or one around it, and for a subgrid its place among the
        /// items of that grid.
        fn gridOf(pass: *const Self, n: usize) struct { root: usize, item: ?usize } {
            const columns = pass.columns;
            if (columns.isGridRoot(n)) return .{ .root = n, .item = null };
            for (columns.grids) |*record| {
                if (record.role != .root or record.node > n or columns.end[record.node] <= n) continue;
                const nodes = pass.scratch.grid_nodes.items[record.first..record.last];
                if (std.mem.findScalar(u32, nodes, @intCast(n))) |item| return .{ .root = record.node, .item = item };
            }
            unreachable;
        }

        /// How far below the top edge of flex container `n` its first
        /// baseline lies, or its last where `is_first` is false, with its
        /// items at their measured sizes (css-flexbox-1 §8.5): that of the
        /// top item of a column, and in a row the one that the items of the
        /// top line share, or else that of the item the line starts with.
        /// Out of line, as few rows align a container by its baseline.
        noinline fn flexBaseline(pass: Self, n: usize, is_first: bool) f32 {
            const columns = pass.columns;
            const layout = &columns.layout[n];
            const inner = @max(columns.rect[n].h - layout.padding.top - layout.padding.bottom, 0);
            if (pass.has_shares) pass.whole.resolveShares(.vertical, n, inner);
            const basis = pass.marginBasis(.vertical, n, inner);
            const item: ItemPlace = if (layout.direction == .column) pass.columnEdge(n, inner, basis, is_first) else row: {
                const line = pass.edgeLine(n, inner, basis, is_first);
                if (pass.sharedBaseline(n, inner, line, is_first)) |shared| return layout.padding.top + shared;
                break :row pass.rowEdge(n, inner, basis, line, is_first);
            };
            const own = if (is_first) pass.ascentOf(item.node) else item.extent - pass.descentOf(item.node);
            return layout.padding.top + item.top + own;
        }

        /// Whether item `c` is a text with no line, which is no item in CSS
        /// (css-flexbox-1 §4), as a generated box with a picture keeps one.
        fn isEmptyText(pass: Self, c: usize) bool {
            return pass.columns.kind[c] == .text and pass.columns.rect[c].h == 0;
        }

        /// An item of a flex container, how far below the top of the
        /// container's content box it starts, and its height.
        const ItemPlace = struct { node: usize, top: f32, extent: f32 };

        /// The top item of column `n`, or its bottom one, where
        /// `justify-content` puts it, and of a column that wraps the one of
        /// its first or its last line.
        fn columnEdge(pass: Self, n: usize, inner: f32, basis: ?f32, is_first: bool) ItemPlace {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            const gap = pass.mainGap(n, inner);
            const takes_first = is_first != flexbox.reverse;
            const line = if (flexbox.wrap == .nowrap)
                ColumnLine{ .first = .init(columns, n), .count = std.math.maxInt(u32) }
            else
                pass.columnLine(n, inner, gap, basis, is_first != flexbox.wrap.isReversed());
            var items = line.first;
            var edge = n + 1;
            var count: u32 = 0;
            var skipped: u32 = 0;
            var used: f32 = -gap;
            var grow: f32 = 0;
            while (count < line.count) {
                const c = items.next() orelse break;
                if (count == skipped and pass.isEmptyText(c)) skipped += 1;
                if (count <= skipped or !takes_first) edge = c;
                count += 1;
                used += columns.rect[c].h + pass.margins(.vertical, c, basis) + gap;
                grow += columns.rareLayoutOf(c).flex.grow;
            }
            const own = columns.rareLayoutOf(edge);
            const free = inner - used;
            var extent = columns.rect[edge].h;
            // The space before the first item, and what follows the last.
            var spread: Spread = .{};
            if (grow > 0 and free > 0) {
                extent += free * own.flex.grow / @max(grow, 1);
            } else {
                spread = spreadMain(columns.layout[n].align_main, free, count) orelse .{ .offset = css_alignment.ofMain(columns.layout[n].align_main, mainWay(can_turn, .vertical, flexbox)).offset(free) };
            }
            const before = (gap + spread.between) * @as(f32, @floatFromInt(@min(skipped, count -| 1)));
            const rest = if (takes_first) spread.offset + before else if (grow > 0 and free > 0) 0 else free - spread.offset - spread.between * @as(f32, @floatFromInt(count - 1));
            return .{
                .node = edge,
                .extent = extent,
                .top = if (!is_first) inner - rest - columns.marginOn(own, .bottom, basis, 0) - extent else rest + columns.marginOn(own, .top, basis, 0),
            };
        }

        /// A line of a column that wraps.
        const ColumnLine = struct { first: Items, count: u32 };

        /// The first line of column `n`, which wraps in a content box `inner`
        /// high, in the order of its items, or its last, as `breakColumn`
        /// breaks them.
        fn columnLine(pass: Self, n: usize, inner: f32, gap: f32, basis: ?f32, takes_first: bool) ColumnLine {
            if (pass.columns.rareLayoutOf(n).wrap.isBalanced()) return pass.whole.balancedLine(n, inner, gap, basis, takes_first);
            var items: Items = .init(pass.columns, n);
            var line: ColumnLine = .{ .first = items, .count = 0 };
            var used: f32 = 0;
            while (true) {
                const at = items;
                const c = items.next() orelse return line;
                const outer = pass.columns.rect[c].h + pass.margins(.vertical, c, basis);
                if (line.count > 0 and used + gap + outer > inner + wrap.tolerance) {
                    if (takes_first) return line;
                    line = .{ .first = at, .count = 0 };
                }
                used = if (line.count == 0) outer else used + gap + outer;
                line.count += 1;
            }
        }

        /// `columnLine` of column `n`, whose lines balance. Memory that runs
        /// out fails the next division, since a baseline cannot fail.
        noinline fn balancedLine(pass: *const Self, n: usize, inner: f32, gap: f32, basis: ?f32, takes_first: bool) ColumnLine {
            const columns = pass.columns;
            const items: Items = .init(columns, n);
            const whole: ColumnLine = .{ .first = items, .count = std.math.maxInt(u32) };
            const balance = pass.balanceOf() catch return whole;
            const mark = balance.sizes.items.len;
            defer balance.sizes.shrinkRetainingCapacity(mark);
            var each = items;
            while (each.next()) |c| balance.sizes.append(pass.scratch.gpa, @max(columns.rect[c].h + pass.margins(.vertical, c, basis), 0)) catch {
                balance.has_failed = true;
                return whole;
            };
            const ends = balance.divideOrFailLater(pass.scratch.gpa, balance.sizes.items[mark..], gap, inner, columns.leastLines(n));
            if (ends.len < 2) return whole;
            if (takes_first) return .{ .first = items, .count = ends[0] };
            each = items;
            const first = ends[ends.len - 2];
            for (0..first) |_| _ = each.next();
            return .{ .first = each, .count = ends[ends.len - 1] - first };
        }

        /// A line of a row, from the side of the row that its lines start
        /// at.
        const PlacedLine = struct { first: Items, cross: LineCross, start: f32, size: f32 };

        /// The top line of row `n`, or its bottom one.
        fn edgeLine(pass: Self, n: usize, inner: f32, basis: ?f32, is_first: bool) PlacedLine {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            var items: Items = .init(columns, n);
            if (flexbox.wrap == .nowrap) {
                var line: PlacedLine = .{ .first = items, .cross = .{}, .start = 0, .size = inner };
                while (items.next()) |c| pass.addToLine(.vertical, n, c, basis, inner, false, &line.cross);
                return line;
            }
            const mirror = isCrossMirrored(.vertical, flexbox);
            const lines = pass.linesAcross(.vertical, n, inner, basis, mirror);
            var line: PlacedLine = .{ .first = items, .cross = .{}, .start = lines.start, .size = inner };
            var at = lines.start;
            while (true) {
                const first = items;
                const cross = pass.nextLine(.vertical, n, &items, basis, inner, mirror) orelse return line;
                line = .{ .first = first, .cross = cross, .start = at, .size = cross.total() + lines.stretch };
                if (is_first != mirror) return line;
                at += line.size + lines.between;
            }
        }

        /// How far below the top of the content box of row `n` the baseline
        /// lies that items of `line` share, the first before the last where
        /// `is_first` says so, or null when none aligns by a baseline.
        fn sharedBaseline(pass: Self, n: usize, inner: f32, line: PlacedLine, is_first: bool) ?f32 {
            const has_first = line.cross.ascent != -std.math.inf(f32);
            const has_last = line.cross.last_descent != -std.math.inf(f32);
            if (!has_first and !has_last) return null;
            const at = line.start + if (has_first and (is_first or !has_last)) line.cross.ascent else line.size - line.cross.last_descent;
            return if (isCrossMirrored(.vertical, pass.columns.rareLayoutOf(n))) inner - at else at;
        }

        /// The item that `line` of row `n` starts with, or ends with, where
        /// its alignment puts it.
        fn rowEdge(pass: Self, n: usize, inner: f32, basis: ?f32, line: PlacedLine, is_first: bool) ItemPlace {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            const takes_first = is_first != flexbox.reverse;
            var items = line.first;
            var edge = n + 1;
            var skipped: usize = 0;
            for (0..line.cross.count) |index| {
                const c = items.next() orelse break;
                if (index == skipped and pass.isEmptyText(c)) skipped += 1;
                if (index <= skipped or !takes_first) edge = c;
            }
            const own = columns.rareLayoutOf(edge);
            const mirror = isCrossMirrored(.vertical, flexbox);
            const extent = pass.crossSize(.vertical, n, edge, inner);
            const top = columns.marginOn(own, .top, basis, 0);
            const bottom = columns.marginOn(own, .bottom, basis, 0);
            const free = line.size - extent - top - bottom;
            const before_length = if (mirror) own.margin.bottom else own.margin.top;
            const after_length = if (mirror) own.margin.top else own.margin.bottom;
            const offset = if (before_length == .auto)
                (if (after_length == .auto) @max(free, 0) / 2 else @max(free, 0))
            else if (after_length == .auto)
                0
            else
                crossOffset(.vertical, columns.alignOf(n, edge), flexbox, own, free);
            const at = line.start + offset;
            if (!mirror) return .{ .node = edge, .extent = extent, .top = at + top };
            // One that the line stretches starts at the far side of it.
            const is_stretched = free > 0 and before_length != .auto and after_length != .auto and switch (columns.layout[edge].height) {
                .grow => true,
                .fit => columns.alignOf(n, edge).isStretch(),
                else => false,
            };
            const height = if (is_stretched) pass.limitedAcross(.vertical, edge, inner, line.size - top - bottom) else extent;
            return .{ .node = edge, .extent = extent, .top = inner - at - bottom - height };
        }

        /// How far below the top edge of block container `n` its first or
        /// its last baseline lies: that of the first or the last of its
        /// children in flow that has one, where `block.Stack` puts the
        /// child, as css-align-3 section 9.1 takes the baselines of a block
        /// container from its line boxes. Null when no child has one, as a
        /// block container with no line box has none, so that the box
        /// around it looks on to the next child.
        fn blockBaseline(pass: *const Self, n: usize, is_first: bool) ?f32 {
            const columns = pass.columns;
            const layout = &columns.layout[n];
            if (pass.columnScratch()) |found| {
                if (found.baselineOf(columns.rareLayoutOf(n), is_first)) |own| return layout.padding.top + own;
            }
            const width = @max(columns.rect[n].w - layout.padding.left - layout.padding.right, 0);
            var stack: block.Stack = .init(pass.blockJoins(n).top, .empty);
            var found: ?f32 = null;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (pass.isFloat(c)) continue;
                const top = stack.place(pass.marginsOf(c, width), columns.rect[c].h);
                const own = pass.childBaseline(c, is_first) orelse continue;
                found = layout.padding.top + top + own;
                if (is_first) break;
            }
            if (columns.rareLayoutOf(n).align_content != .stretch) {
                if (found) |*baseline| baseline.* += pass.contentShift(n, pass.stackHeight(n));
            }
            return found;
        }

        /// How far below the top edge of child `c` of a block container its
        /// first baseline lies, or its last where `is_first` is false, or
        /// null when it has none: a text has one from its lines, and a box
        /// from its children.
        fn childBaseline(pass: *const Self, c: usize, is_first: bool) ?f32 {
            const columns = pass.columns;
            if (columns.kind[c] != .box) {
                const found = pass.baselinesOf(c) orelse return null;
                return columns.layout[c].padding.top + if (is_first) found.first else found.last;
            }
            if (columns.end[c] == c + 1 or pass.hasNoBaseline(c)) return null;
            return pass.innerBaseline(c, is_first);
        }

        /// Sets the root's place and extent along `axis` in `available`,
        /// which stands in for a parent's content box that starts at
        /// `corner`. The shares of the root are of that, and those of its
        /// margins of `width`, unless the scratch has another containing block.
        fn placeRoot(pass: Self, comptime axis: Axis, corner: f32, available: f32, content: f32, width: f32) Error!void {
            const columns = pass.columns;
            const root = &columns.rect[0];
            const layout = &columns.layout[0];
            if (!flexible or columns.flexbox[0] == Tape.RareLayout.none) {
                axis.position(root).* = corner;
                axis.extent(root).* = rootExtent(axis.sizing(layout), 0, available, axis.extent(root).*, content, 0, axis.leading(layout.padding) + axis.trailing(layout.padding));
                if (axis == .horizontal and layout.width == .fit and root.w > available) {
                    @branchHint(.unlikely);
                    root.w = if (flexible) try pass.whole.fitRoot(corner, available) else try pass.fitRoot(corner, available);
                }
                if (axis == .horizontal and (flexible or isKeepingWidths(pass.context))) pass.scratch.root_width = root.w;
                return;
            }
            const flexbox = columns.rareLayoutOf(0);
            var edges = width;
            var around = available;
            if (pass.scratch.containing) |containing| {
                edges = containing.edges;
                around = if (axis == .horizontal) containing.size.w else containing.size.h;
            }
            const basis: ?f32 = if (std.math.isFinite(edges)) edges else null;
            if (pass.has_shares and pass.scratch.has_calculation) {
                @branchHint(.unlikely);
                pass.resolveCalculations(axis, 0, around, available);
            }
            const before = columns.marginOn(flexbox, axis.before(), basis, 0);
            const after = columns.marginOn(flexbox, axis.after(), basis, 0);
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            const room, const left_out = switch (axis.sizing(layout)) {
                .percent => .{ available, boxExtra(flexbox, padding) },
                .fit, .grow, .fixed, .min_content, .max_content, .fit_content => .{ available - before - after, 0 },
            };
            var extent = rootExtent(axis.sizing(layout), @field(columns.lengthsOf(flexbox), @tagName(axis.names().size)), room, axis.extent(root).*, content, left_out, padding);
            if (axis == .vertical and std.math.isFinite(room)) extent = flexDown(layout, flexbox, pass.columns.lengthsOf(flexbox), extent, room);
            // The space a root lays out in is its containing block, which
            // `fit-content` shrinks to (css-sizing-3 §3.2).
            if (axis == .horizontal and layout.width == .fit_content and std.math.isFinite(room)) {
                @branchHint(.unlikely);
                extent = try pass.fitContentWidth(0, layout.width.fit_content, available, room);
            }
            // The width that a picture leaves to its content is its own, whatever
            // room it has (CSS 2.2 §10.3.6 and §10.3.10).
            if (axis == .horizontal and layout.width == .fit and extent > room and !flexbox.isReplaced()) {
                @branchHint(.unlikely);
                extent = try pass.whole.fitRoot(corner + before, room);
            }
            const bound: ?f32 = if (std.math.isFinite(around)) around else null;
            if (flexbox.isDerived()) extent = pass.calculatedRoot(axis, bound, extent);
            axis.position(root).* = corner + before;
            if (pass.scratch.has_late_root) {
                @branchHint(.unlikely);
                axis.extent(root).* = try pass.whole.lateRoot(axis, bound, extent);
                if (axis == .horizontal) pass.scratch.root_width = root.w;
                return;
            }
            axis.extent(root).* = columns.clampResolved(axis, flexbox, padding, bound, extent);
            if (axis == .horizontal) pass.scratch.root_width = root.w;
        }

        /// The extent of the root along `axis` from `extent`, where it has a
        /// limit that is a size of its content, or is a table, which the pass
        /// going up held to its grid. `basis` is what a share is of.
        noinline fn lateRoot(pass: *const Self, comptime axis: Axis, basis: ?f32, extent: f32) Error!f32 {
            const columns = pass.columns;
            const held = try pass.clampContent(axis, 0, basis, null, extent);
            if (!pass.isTableBox(0)) return held;
            if (axis == .horizontal or columns.layout[0].height != .fixed) return pass.tableExtent(axis, 0, held);
            // Its height counts its captions, which no limit does.
            return if (basis) |inner| pass.heldTableHeight(0, inner) else columns.rect[0].h;
        }

        /// `extent` as the `calc-size()` of the root's size makes it in a
        /// containing block `basis` long: of its content, or of the room that a
        /// size of `auto` fills between two insets.
        noinline fn calculatedRoot(pass: *const Self, comptime axis: Axis, basis: ?f32, extent: f32) f32 {
            const sizing = axis.sizing(&pass.columns.layout[0]);
            if (sizing == .grow) return pass.calculated(axis, axis.names().size, 0, basis, extent);
            const kept = pass.keywordSize(axis, 0) orelse return extent;
            return switch (sizing) {
                .fixed, .percent, .grow => extent,
                .fit, .min_content, .max_content => pass.calculated(axis, axis.names().size, 0, basis, kept),
                // `fitContentWidth` has made it.
                .fit_content => if (axis == .horizontal) extent else pass.calculated(axis, axis.names().size, 0, basis, kept),
            };
        }

        /// The width of a root that fits its content and is wider than its
        /// `room`: the room, but no less than its min-content width
        /// (css-sizing-3 §5.1). Whether it is wider goes by the device pixels
        /// it comes out with from its left edge at `x`, which is what
        /// `hasRoom` is asked about once it is laid out.
        noinline fn fitRoot(pass: Self, x: f32, room: f32) Error!f32 {
            const width = pass.columns.rect[0].w;
            // The room of a box out of flow is not its containing block's
            // width, so the positioned layout holds the box to it itself.
            if ((flexible or isKeepingRects(pass.context)) and pass.scratch.containing != null) return width;
            // A width that a height gives by the ratio fits no content
            // (css-sizing-4 §5.1).
            if (flexible and pass.transferred(.horizontal, 0) != null) return width;
            const taken = @floor((x + width) * pass.scale + 0.5) - @floor(x * pass.scale + 0.5);
            if (hasRoom(taken / pass.scale, room, pass.scale)) return width;
            // Only a part, whose root has a record, is asked.
            if (flexible) pass.scratch.is_root_held = true;
            return atLeast(atMost(width, atLeast(try pass.minContent(0), room)), pass.columns.layout[0].width.fit.min);
        }

        /// The height of a root `extent` high in a space `room` high, which
        /// is the content box of the slot of the root's view: a column whose
        /// one item is the root. By CSS Flexible Box Layout section 9.7, a
        /// root that grows takes its share of the room its height leaves,
        /// all of it with a factor of one or more, and one that shrinks
        /// gives back what the room lacks, down to its automatic minimum,
        /// which is its content unless it scrolls or declares a minimum
        /// (section 4.5).
        fn flexDown(layout: *const Tape.Layout, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, extent: f32, room: f32) f32 {
            const flex = flexbox.flex;
            const base = switch (flex.basis) {
                .auto, .content, .min_content, .max_content, .fit_content => extent,
                .fixed => |length| @max(length, 0) + boxExtra(flexbox, layout.padding.top + layout.padding.bottom),
                .percent => |fraction| @max(fraction * room + lengths.basis, 0) + boxExtra(flexbox, layout.padding.top + layout.padding.bottom),
            };
            if (base < room and flex.grow > 0) return base + (room - base) * @min(flex.grow, 1);
            if (base > room and flex.shrink > 0) {
                const least = if (flexbox.min_height == .auto and layout.scroll == .none) base else 0;
                return @max(room, least);
            }
            return base;
        }

        /// The root's size with its margins, and with the width it had before
        /// its edges moved to device pixels where a paragraph is inside.
        fn rootSize(pass: Self, width: f32) geometry.Size {
            var root = pass.columns.rect[0];
            if (isKeepingWidths(pass.context)) root.w = pass.scratch.root_width;
            if ((comptime leaf_callback.isNested(Context)) and pass.scratch.apart.has_modes) root.h = pass.scratch.root_height;
            if (!flexible or pass.columns.flexbox[0] == Tape.RareLayout.none) return .{ .w = root.w, .h = root.h };
            const basis: ?f32 = if (std.math.isFinite(width)) width else null;
            return .{
                .w = root.w + pass.margins(.horizontal, 0, basis),
                .h = root.h + pass.margins(.vertical, 0, basis),
            };
        }

        /// The pass going down, over the elements from `begin` up to `end`,
        /// which hold whole subtrees. An element's extent and position are
        /// final when the pass reaches it, and it hands its children
        /// theirs.
        fn arrange(pass: Self, comptime axis: Axis, begin: usize, end: usize) Error!void {
            const columns = pass.columns;
            const scale = pass.scale;
            // Multiplying by the length of a device pixel is about 7% faster than
            // dividing each edge by the scale.
            const pixel = 1 / scale;
            const corner_column = pass.corner_column;
            // The kinds of the leaves that keep a corner. A slot keeps one only
            // where a box may have a vertical writing mode.
            var cornered: std.EnumSet(Tape.Kind) = .initOne(.text);
            var half: f32 = 0.5;
            if ((comptime leaf_callback.isNested(Context)) and pass.scratch.apart.has_modes) {
                cornered.insert(.slot);
                const halves = halvesOf(frameOf(pass.scratch));
                // Every edge across follows from this one, so all of them lean with it.
                if (axis == .vertical) half = halves[1] else columns.rect[begin].x -= (0.5 - halves[0]) * pixel;
            }
            if (comptime flexible and corners == .none and keepsWidths(Context) == false and keepsRects(Context) == false) {
                var n = begin;
                while (n < end) {
                    if (columns.end[n] > n + 1) try pass.arrangeChildren(axis, n, &columns.rect[n], &columns.layout[n]);
                    // The leaves that follow need only their pixels, which a
                    // loop that calls nothing gives them with fewer loads.
                    while (true) {
                        snap(axis, &columns.rect[n], scale, pixel, half);
                        n += 1;
                        if (n == end) return;
                        if (columns.end[n] > n + 1) break;
                    }
                }
                return;
            }
            for (columns.rect[begin..end], columns.layout[begin..end], columns.end[begin..end], begin..) |*rect, *layout, last, n| {
                if (comptime axis == .horizontal and corners == .none and keepsWidths(Context) != false) {
                    if (columns.kind[n] == .text) pass.context.keepWidth(@fromBackingInt(@intCast(n)), rect.*, layout.padding, scale);
                }
                if (comptime keepsRects(Context) != false) pass.context.keepRect(axis, @fromBackingInt(@intCast(n)), rect.*);
                if (last > n + 1) {
                    try pass.arrangeChildren(axis, n, rect, layout);
                } else if (corners == .column and !flexible) {
                    // A text's glyphs round from where its corner stood,
                    // which is how far it was from the pixel its edge
                    // goes on. A column takes every leaf's, since a test
                    // of its kind costs more than the store. The pass
                    // across leaves a leaf where it stood, which rows and
                    // columns read of no leaf, and the pass down puts
                    // both parts of the corner on their pixels and keeps
                    // what that took in one store: about five
                    // instructions a leaf less than a store in each pass.
                    if (axis == .horizontal) {
                        const low = @floor(rect.x * scale + 0.5) * pixel;
                        const high = @floor((rect.x + rect.w) * scale + 0.5) * pixel;
                        rect.w = high - low;
                        continue;
                    }
                    const Pair = @Vector(2, f32);
                    const at = Pair{ rect.x, rect.y } * @as(Pair, @splat(scale));
                    const snapped = @floor(at + @as(Pair, @splat(0.5)));
                    corner_column[n] = .fromParts(@floatCast(at - snapped));
                    const low: [2]f32 = snapped * @as(Pair, @splat(pixel));
                    const high = @floor((rect.y + rect.h) * scale + 0.5) * pixel;
                    rect.x = low[0];
                    rect.y = low[1];
                    rect.h = high - low[1];
                    continue;
                } else if (corners != .none) {
                    const at = axis.position(rect).* * scale;
                    const snapped = @floor(at + half);
                    if (corners == .column) {
                        axis.setCornerPart(&corner_column[n], at - snapped);
                    } else if (cornered.contains(columns.kind[n])) {
                        // Here, so that no other element is asked for its kind.
                        if (comptime axis == .horizontal and keepsWidths(Context) != false) {
                            if (columns.kind[n] == .text) pass.context.keepWidth(@fromBackingInt(@intCast(n)), rect.*, layout.padding, scale);
                        }
                        axis.setCornerPart(leafCorner(pass.context, @fromBackingInt(@intCast(n))), at - snapped);
                    }
                    const low = snapped * pixel;
                    const high = @floor((axis.position(rect).* + axis.extent(rect).*) * scale + half) * pixel;
                    axis.position(rect).* = low;
                    axis.extent(rect).* = high - low;
                    continue;
                }
                // The children were placed from the edges as computed, so two
                // edges that met there meet on the same device pixel. Snapping
                // a size would let them drift apart. An edge rounds to the
                // nearest device pixel, a half up whatever its sign, as WebKit's
                // `roundToDevicePixel` rounds it, so that it lands where it
                // would from any corner a whole number of pixels away.
                snap(axis, rect, scale, pixel, half);
            }
        }

        /// Sizes and places the children of element `n`, whose own `rect` is
        /// as computed, for `arrange`. Inline, since its loops are the pass.
        inline fn arrangeChildren(pass: Self, comptime axis: Axis, n: usize, rect: *geometry.Rect, layout: *const Tape.Layout) Error!void {
            const columns = pass.columns;
            const leading = axis.leading(layout.padding);
            const inner = @max(axis.extent(rect).* - leading - axis.trailing(layout.padding), 0);
            const start = axis.position(rect).* + leading;
            if (flexible and pass.has_shares) {
                @branchHint(.unlikely);
                pass.whole.resolveShares(axis, n, inner);
                if (gridded and axis == .horizontal) try pass.whole.recountTracks(n, inner);
                if (pass.scratch.gaps != null and try pass.whole.arrangeNoted(axis, n, start, inner)) return;
            }
            if (gridded and columns.isGridRoot(n)) {
                try pass.whole.gridArrange(axis, n, start, inner);
            } else if (gridded and columns.isSubgrid(n)) {
                // The grid it is in placed its children.
            } else if (flexible and pass.tables != null and try pass.whole.tablePartArrange(axis, n, start, inner)) {
                // A table placed its parts, or a part its children.
            } else if (flexible and columns.isBlock(n)) {
                try pass.whole.blockArrange(axis, n, start, inner);
            } else if (flexible and columns.isFlexbox(n)) {
                if (layout.direction == axis.direction()) {
                    try pass.whole.flexMain(axis, n, start, inner);
                } else {
                    try pass.whole.flexCross(axis, n, start, inner);
                }
            } else if (layout.direction == axis.direction()) {
                // Inlined, the loops keep the columns in registers.
                switch (@call(.always_inline, arrangeAlong, .{ axis, false, columns, n, start, inner })) {
                    .fits => {},
                    .overflows => {
                        @branchHint(.unlikely);
                        try pass.squeezeRow(n, start, inner);
                    },
                    .has_share => {
                        @branchHint(.unlikely);
                        if (arrangeShares(axis, pass.columns, n, start, inner) == .overflows) try pass.squeezeRow(n, start, inner);
                    },
                }
            } else if (@call(.always_inline, arrangeAcross, .{ axis, columns, n, start, inner })) {
                @branchHint(.unlikely);
                try pass.fitAcrossStack(n, start, inner);
            }
        }

        /// Sizes and places the children of plain column `n` across it, in
        /// a content box that starts at `start` and is `inner` wide, as
        /// `arrangeAcross` does, which stopped at a child that fits its
        /// content and is wider than the box. Such a child takes the box,
        /// but no less than its min-content width, within its own bounds:
        /// the fit-content width of css-sizing-3 §5.1, which a flexbox's
        /// column gives an item that it does not stretch (css-flexbox-1
        /// §9.4). One that it stretches keeps at least its min-content
        /// width too, as zui's stretched children keep their content, and
        /// a child with no text has no other. Out of line, as few children
        /// are wider than their column.
        noinline fn fitAcrossStack(pass: Self, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            const alignment = columns.layout[n].align_cross;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                const rect = &columns.rect[c];
                switch (columns.layout[c].width) {
                    .fixed => {},
                    .min_content, .max_content, .fit_content => unreachable,
                    .fit => |fit| {
                        if (alignment == .stretch) rect.w = atLeast(rect.w, atMost(inner, fit.max));
                        if (rect.w > inner + wrap.tolerance) rect.w = atLeast(atMost(rect.w, atLeast(try pass.minContent(c), inner)), fit.min);
                    },
                    .grow => rect.w = atLeast(inner, 0),
                    .percent => |fraction| rect.w = atLeast(fraction * inner, columns.layout[c].padding.left + columns.layout[c].padding.right),
                }
                const free = inner - rect.w;
                rect.x = start + switch (alignment) {
                    .start, .stretch => 0,
                    .center => @max(free, 0) / 2,
                    .end => @max(free, 0),
                    else => unreachable,
                };
            }
        }

        /// Sizes and places the children of plain row `n`, whose content
        /// box starts at `start` and is `inner` wide and has too little
        /// room for the content of each. Out of line, as few rows do.
        noinline fn squeezeRow(pass: Self, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            if (try pass.growRow(n, inner) > inner + wrap.tolerance) return pass.shrinkRow(n, start, inner);
            var cursor = start;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                columns.rect[c].x = cursor;
                cursor += columns.rect[c].w + columns.layout[n].gap;
            }
        }

        /// Shares the free space of a content box `inner` wide among the
        /// growing children of plain row `n` by weight, none under its
        /// automatic minimum. Returns the width of the children and gaps.
        fn growRow(pass: Self, n: usize, inner: f32) Error!f32 {
            const columns = pass.columns;
            const end = columns.end[n];
            var taken: f32 = 0;
            var weight: f32 = 0;
            var c = n + 1;
            while (c < end) : (c = columns.end[c]) {
                const rect = &columns.rect[c];
                if (c != n + 1) taken += columns.layout[n].gap;
                const w = growthOf(columns.layout[c].width);
                weight += w;
                if (w > 0) rect.x = 0 else taken += rect.w;
            }
            if (weight == 0) return taken;
            const free = @max(inner - taken, 0);
            var unit = free / weight;
            // Each round lets the children that do not fit their share have
            // less than their content, which NaN in their `x` marks.
            while (true) {
                var is_settled = true;
                c = n + 1;
                while (c < end) : (c = columns.end[c]) {
                    const rect = &columns.rect[c];
                    const w = growthOf(columns.layout[c].width);
                    if (w == 0 or std.math.isNan(rect.x) or rect.w <= unit * w + wrap.tolerance) continue;
                    rect.w = atMost(rect.w, try pass.growingMinimum(c));
                    rect.x = std.math.nan(f32);
                    is_settled = false;
                }
                if (is_settled) break;
                unit = shareUnit(.horizontal, columns, n, free, free / weight);
            }
            c = n + 1;
            while (c < end) : (c = columns.end[c]) {
                const w = growthOf(columns.layout[c].width);
                if (w == 0) continue;
                columns.rect[c].w = atLeast(columns.rect[c].w, unit * w);
                taken += columns.rect[c].w;
            }
            return taken;
        }

        /// The automatic minimum width of growing child `c` of a row: its
        /// min-content width, or its padding where it is a scroll container
        /// (css-flexbox-1 §4.5).
        fn growingMinimum(pass: Self, c: usize) Error!f32 {
            const layout = &pass.columns.layout[c];
            const is_scroller = layout.scroll != .none or (flexible and pass.columns.rareLayoutOf(c).context == .scroll_container);
            return if (is_scroller) layout.padding.left + layout.padding.right else pass.minContent(c);
        }

        /// Shares what the children of plain row `n` run past its content
        /// box, which starts at `start` and is `inner` wide, among those
        /// that fit their content, as css-flexbox-1 §9.7 shrinks items
        /// whose `flex-shrink` is 1 and whose least size is their
        /// min-content width (§4.5): each gives up a part in proportion to
        /// its width, and none goes below its min-content width, so that a
        /// text alone takes `min(max-content, max(min-content, room))` of
        /// css-sizing-3 §5.1, the room being what its siblings leave. A
        /// child of another size keeps it, as an item whose `flex-shrink`
        /// is 0 does, and the children are placed again. Out of line, as
        /// `arrangeAlong` finds few rows that run past their box.
        noinline fn shrinkRow(pass: Self, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            const gap = columns.layout[n].gap;
            // Each child that may shrink holds its least width in its `x`
            // until it is frozen at a width, which NaN marks, as `resolve`
            // keeps a flex item's.
            var frozen: f32 = 0;
            // What stays past the box once no child can shrink further.
            var overflow: f32 = 0;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (c != n + 1) frozen += gap;
                const rect = &columns.rect[c];
                switch (columns.layout[c].width) {
                    .fit => |fit| {
                        rect.x = atLeast(try pass.minContent(c), fit.min);
                        if (rect.x < rect.w) continue;
                    },
                    .grow, .fixed, .percent, .min_content, .max_content, .fit_content => {},
                }
                rect.x = std.math.nan(f32);
                frozen += rect.w;
            }
            // Each round freezes the children that would go below their
            // least width, which leaves less for the others, until none
            // does.
            while (true) {
                var shrinking: f32 = 0;
                c = n + 1;
                while (c < columns.end[n]) : (c = columns.end[c]) {
                    if (!std.math.isNan(columns.rect[c].x)) shrinking += columns.rect[c].w;
                }
                const over = frozen + shrinking - inner;
                overflow = @max(over, 0);
                if (shrinking <= 0 or over <= 0) break;
                var is_clamped = false;
                c = n + 1;
                while (c < columns.end[n]) : (c = columns.end[c]) {
                    const rect = &columns.rect[c];
                    if (std.math.isNan(rect.x) or rect.w - over * rect.w / shrinking >= rect.x) continue;
                    rect.w = rect.x;
                    rect.x = std.math.nan(f32);
                    frozen += rect.w;
                    is_clamped = true;
                }
                if (is_clamped) continue;
                c = n + 1;
                while (c < columns.end[n]) : (c = columns.end[c]) {
                    const rect = &columns.rect[c];
                    if (!std.math.isNan(rect.x)) rect.w -= over * rect.w / shrinking;
                }
                overflow = 0;
                break;
            }
            var cursor = start;
            c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                columns.rect[c].x = cursor;
                cursor += columns.rect[c].w + gap;
            }
        }

        /// Resolves what the children of `n` declare as a share of its
        /// content box, `inner` along `axis`, and the gap between them that a
        /// calculation gives, for the passes to take as lengths. Out of line,
        /// as few tapes hold one.
        noinline fn resolveShares(pass: *const Self, comptime axis: Axis, n: usize, inner: f32) void {
            if (axis == .horizontal) pass.resolvePadding(n, inner);
            if (!pass.scratch.has_calculation) return;
            const own = pass.columns.rareLayoutOf(n);
            if (own.gap_percent == style.Calculation.placeholder and own.lengths != Tape.RareLayout.none and pass.columns.layout[n].direction == axis.direction()) {
                pass.scratch.resolved_lengths.items[own.lengths].gap = pass.sharedGap(n, inner, true);
            }
            var c = n + 1;
            while (c < pass.columns.end[n]) : (c = pass.columns.end[c]) {
                pass.resolveCalculations(axis, c, inner, inner);
                pass.resolveSize(axis, n, c, inner);
            }
        }

        /// Puts what each calculation of `c` gives along `axis`, less `boxExtra`, in
        /// the place of its length, in a containing block `inner` long with `room`
        /// free. The pass across resolves all four margins (CSS 2.2 §8.3).
        fn resolveCalculations(pass: *const Self, comptime axis: Axis, c: usize, inner: f32, room: f32) void {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            if (flexbox.lengths == Tape.RareLayout.none) return;
            // A `calc-size()` may give an item an automatic minimum past a
            // base size that needs none, which `prepareRatios` finds.
            if (flexbox.isCalculated()) pass.noteRatio(axis, c);
            const lengths = &pass.scratch.resolved_lengths.items[flexbox.lengths];
            if (axis == .horizontal) lengths.margin = lengths.marginIn(inner);
            const padding = columns.layout[c].padding;
            const around = boxExtra(flexbox, axis.leading(padding) + axis.trailing(padding));
            const names = comptime axis.names();
            inline for (.{ names.size, .basis, names.minimum, names.maximum }) |which| {
                if (@field(lengths.calculations, @tagName(which))) |calculation| {
                    // One over the content has what the pass going up kept.
                    if (!calculation.isOverContent()) @field(lengths, @tagName(which)) = calculate(calculation, flexbox, lengths, axis == .horizontal, inner, room, around);
                }
            }
        }

        /// Gives child `c` of `n`, whose size along `axis` is a `calc-size()`
        /// over its content, what that comes to in a content box `inner` long,
        /// which the pass going up had no percentage of.
        fn resolveSize(pass: *const Self, comptime axis: Axis, n: usize, c: usize, inner: f32) void {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            if (!flexbox.isDerived() or !pass.isShareDefinite(axis, n)) return;
            switch (axis.sizing(&columns.layout[c])) {
                .grow, .fixed, .percent => return,
                .fit, .min_content, .max_content, .fit_content => {},
            }
            const kept = pass.keywordSize(axis, c) orelse return;
            const padding = columns.layout[c].padding;
            const size = pass.calculated(axis, axis.names().size, c, inner, kept);
            axis.extent(&columns.rect[c]).* = columns.clampResolved(axis, flexbox, axis.leading(padding) + axis.trailing(padding), null, size);
        }

        /// Gives each child of `n` whose padding has a share of its
        /// containing block's width that share of `inner`, the width of the
        /// content box of `n`, as CSS 2.2 §8.4 resolves a percentage of
        /// padding, and notes in its record what it added, which the next
        /// layout and the cascade take away. The pass going up measured the
        /// child with none, as WebKit sizes content (css-sizing-3 §5.2.1),
        /// so a child whose width its content gives grows by as much.
        fn resolvePadding(pass: Self, n: usize, inner: f32) void {
            const columns = pass.columns;
            // A grid item's padding is of its area, which `gridArrange`
            // knows.
            if (gridded and columns.isGridRoot(n)) return;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                const index = columns.flexbox[c];
                if (index == Tape.RareLayout.none) continue;
                const flexbox = &columns.rare_layouts[index];
                if (!flexbox.has_padding_share) continue;
                const added = columns.lengthsOf(flexbox).paddingIn(inner);
                const layout = &columns.layout[c];
                layout.padding = addEdges(layout.padding, added);
                flexbox.padding_added = addEdges(flexbox.padding_added, added);
                switch (layout.width) {
                    // The columns give a cell its width.
                    .fit, .grow, .min_content, .max_content, .fit_content => if (!pass.isCell(c)) {
                        columns.rect[c].w += added.left + added.right;
                    },
                    .fixed, .percent => {},
                }
            }
        }

        /// Gives each child of `n` that is a grid with the width of its tracks, and
        /// repeats one as often as its largest width has room for, the width it
        /// has once `resolvePadding` has taken its padding from that room.
        noinline fn recountTracks(pass: *const Self, n: usize, inner: f32) Error!void {
            const columns = pass.columns;
            if (columns.isGridRoot(n)) return;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                const flexbox = columns.rareLayoutOf(c);
                if (!flexbox.has_padding_share or !columns.isGridRoot(c) or !columns.gridOf(c).?.template.?.hasAutoRepeat(.horizontal)) continue;
                switch (columns.layout[c].width) {
                    .fit, .grow, .min_content, .max_content, .fit_content => {},
                    .fixed, .percent => continue,
                }
                const padding = columns.layout[c].padding.left + columns.layout[c].padding.right;
                const width = try pass.gridContent(.horizontal, c) + padding;
                columns.rect[c].w = columns.clampLimits(.horizontal, flexbox, padding, inner, width);
            }
        }

        /// Sizes and places the children of `n` along its direction, in a
        /// content box that starts at `start` and is `inner` long, as CSS
        /// Flexible Box Layout section 9 does: the base size of each child
        /// (9.2), its lines (9.3), the lengths that grow and shrink (9.7),
        /// and their alignment along the direction (9.5). In a container
        /// that wraps, each child's line goes into its position across
        /// until the pass across reads it.
        fn flexMain(noalias pass: *const Self, comptime axis: Axis, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            const basis = pass.marginBasis(axis, n, inner);
            const items: Items = .init(columns, n);
            // The maxima its items note stay until its lines are shared out,
            // past what a layout of their content notes and takes away.
            const maxima = &pass.scratch.content_maxima;
            const mark = maxima.items.len;
            defer maxima.shrinkRetainingCapacity(mark);
            var each = items;
            // Whether an item grows from nothing and keeps its content, or
            // holds a slot that does, as `automaticMinimum` leaves it.
            var is_held = false;
            if (axis == .horizontal) pass.scratch.has_held_slot = false;
            while (each.next()) |c| try pass.prepare(axis, n, c, inner, basis, &is_held);
            if (axis == .horizontal) is_held = is_held or pass.scratch.has_held_slot;
            // The pass going up noted whether any element of the tape has a limit
            // that is a size of content or a share of a height. A tape with none
            // skips this, which keeps `prepare`, `resolve` and `place` to one
            // caller each, so LLVM inlines them.
            if (pass.scratch.has_late_limit) {
                @branchHint(.unlikely);
                try pass.whole.holdLateLimits(axis, n, items, inner, basis);
            }
            // As with the content limits, the pass going up, and the items
            // just prepared, noted which container has an aspect ratio to
            // look at.
            if (pass.scratch.ratio_container != .none) {
                @branchHint(.unlikely);
                if (pass.scratch.ratio_container.includes(n)) {
                    try pass.whole.prepareRatios(axis, items, inner, basis);
                    if (axis == .vertical and try pass.whole.placeFitted(n, start, inner)) return;
                }
            }
            if (flexible and pass.tables != null) {
                @branchHint(.unlikely);
                pass.whole.holdTables(axis, items);
            }
            if (axis == .vertical and pass.scratch.has_block_entries) pass.whole.markDefiniteItems(n);

            const is_multi = flexbox.wrap != .nowrap;
            const gap = pass.resolvedGap(n, inner);
            const is_rare = maxima.items.len != mark or is_held;
            if (is_multi) {
                @branchHint(.unlikely);
                if (axis == .horizontal and is_held) is_held = !try pass.whole.loosenLines(items, gap, inner, basis) or pass.scratch.has_held_slot;
                if (flexbox.wrap.isBalanced()) return pass.whole.placeRare(axis, n, gap, start, inner, is_held);
            }
            var line = items;
            var index: f32 = 0;
            while (true) : (index += 1) {
                // Written with the first child of the line.
                var after: Items = undefined;
                var probe = line;
                var count: u32 = 0;
                var used: f32 = 0;
                while (probe.next()) |c| {
                    const outer = pass.hypothetical(axis, c, inner) + pass.margins(axis, c, basis);
                    const added = if (count == 0) outer else used + gap + outer;
                    // Section 9.3: a child that does not fit starts the next
                    // line, unless it is the first of its own. The tolerance
                    // keeps a sum of fractions from pushing out a child that
                    // fits exactly.
                    if (is_multi and count > 0 and added > inner + 1e-3 and !pass.whole.isEndless(axis, n)) break;
                    used = added;
                    count += 1;
                    if (is_multi) {
                        after = probe;
                        (comptime axis.other()).position(&columns.rect[c]).* = index;
                    }
                }
                if (count == 0) break;
                const taken = if (is_rare) try pass.whole.resolveRare(axis, line, count, used, gap, inner, basis, is_held) else try pass.resolve(axis, false, line, count, used, gap, inner, basis, false);
                pass.place(axis, n, line, count, taken, gap, start, inner, basis);
                if (!is_multi) break;
                line = after;
            }
            if (is_multi and axis == .vertical) try pass.alignColumns(n);
        }

        /// What `flexMain` does once the items of column `n` are prepared, where
        /// one is a picture that `isFitted`. Returns whether one is. Out of line,
        /// as few columns hold one.
        noinline fn placeFitted(pass: *const Self, n: usize, start: f32, inner: f32) Error!bool {
            const items: Items = .init(pass.columns, n);
            var each = items;
            while (each.next()) |c| {
                if (pass.columns.isFitted(n, c)) break;
            } else return false;
            if (pass.tables != null) pass.holdTables(.vertical, items);
            if (pass.scratch.has_block_entries) pass.markDefiniteItems(n);
            // A copy, whose one other caller is `flexMain`.
            const gap = @call(.always_inline, resolvedGap, .{ pass, n, inner });
            try pass.placeRare(.vertical, n, gap, start, inner, false);
            return true;
        }

        /// Sizes and places the children of `n`, whose lines balance or which is
        /// a column of one line with a picture that `isFitted`, along its
        /// direction, as `flexMain` does those of any other container. Out of
        /// line, so that the loop there holds nothing for it, and with a copy of
        /// `place`, whose one caller is that loop, so that LLVM inlines it there.
        noinline fn placeRare(pass: *const Self, comptime axis: Axis, n: usize, gap: f32, start: f32, inner: f32, is_held: bool) Error!void {
            const items: Items = .init(pass.columns, n);
            const basis = pass.marginBasis(axis, n, inner);
            const columns = pass.columns;
            const is_multi = columns.rareLayoutOf(n).wrap != .nowrap;
            if (is_multi) try pass.balanceLines(axis, n, items, gap, inner, basis);
            var line = items;
            var index: f32 = 0;
            while (true) : (index += 1) {
                var after = line;
                var probe = line;
                var count: u32 = 0;
                var used: f32 = 0;
                while (probe.next()) |c| {
                    if (is_multi and (comptime axis.other()).position(&columns.rect[c]).* != index) break;
                    used += pass.hypothetical(axis, c, inner) + pass.margins(axis, c, basis);
                    if (count > 0) used += gap;
                    count += 1;
                    after = probe;
                }
                if (count == 0) break;
                const taken = try pass.resolveRare(axis, line, count, used, gap, inner, basis, is_held);
                if (axis == .vertical and !is_multi) pass.fitPictures(n, basis.?);
                @call(.always_inline, place, .{ pass.*, axis, n, line, count, taken, gap, start, inner, basis });
                line = after;
            }
            if (axis == .vertical and is_multi) try pass.alignColumns(n);
        }

        /// Leaves the line of each of `items`, those of `n`, in its position
        /// across, as `line_balance` divides them in a content box `inner` long
        /// by the hypothetical sizes that `prepare` left (css-flexbox-2 §9.3).
        /// Out of line, as few containers balance their lines.
        noinline fn balanceLines(pass: *const Self, comptime axis: Axis, n: usize, items: Items, gap: f32, inner: f32, basis: ?f32) Error!void {
            const balance = try pass.balanceOf();
            const mark = balance.sizes.items.len;
            defer balance.sizes.shrinkRetainingCapacity(mark);
            var each = items;
            while (each.next()) |c| try balance.sizes.append(pass.scratch.gpa, @max(pass.hypothetical(axis, c, inner) + pass.margins(axis, c, basis), 0));
            const room = if (pass.isEndless(axis, n)) std.math.inf(f32) else inner;
            pass.setLines(comptime axis.other(), items, try pass.divideLines(n, balance.sizes.items[mark..], gap, room));
        }

        /// Leaves the line of each of `items` in its position along `axis`,
        /// where `ends` has the item that follows each line.
        fn setLines(pass: *const Self, comptime axis: Axis, items: Items, ends: []const u32) void {
            var each = items;
            var first: u32 = 0;
            for (ends, 0..) |end, line| {
                for (first..end) |_| axis.position(&pass.columns.rect[each.next().?]).* = @floatFromInt(line);
                first = end;
            }
        }

        /// The item that follows each line of `n`, whose lines balance, where
        /// its items are of `sizes` in a content box `room` long.
        fn divideLines(pass: *const Self, n: usize, sizes: []const f32, gap: f32, room: f32) Error![]const u32 {
            const least = pass.columns.leastLines(n);
            // Lines that have no end are as long as `balancedContent` has them.
            const held = if (std.math.isFinite(room)) room else line_balance.leastRoom(sizes, gap, least);
            return pass.scratch.line_balance.?.divide(pass.scratch.gpa, sizes, gap, held, least);
        }

        /// What layout keeps for the containers whose lines balance, which it
        /// makes for the first of them.
        fn balanceOf(pass: *const Self) Allocator.Error!*line_balance.Scratch {
            const scratch = pass.scratch;
            return scratch.line_balance orelse {
                const made = try scratch.gpa.create(line_balance.Scratch);
                made.* = .{};
                scratch.line_balance = made;
                return made;
            };
        }

        /// The size along `axis`, its direction, of the content of `n`, whose
        /// lines balance: its longest line where its items take as few lines as
        /// it asks for, or as many as its maximum makes of them, in a column
        /// (css-flexbox-1 §9.9.1).
        noinline fn balancedContent(pass: *const Self, comptime axis: Axis, n: usize, basis: ?f32) Error!f32 {
            const columns = pass.columns;
            const balance = try pass.balanceOf();
            const mark = balance.sizes.items.len;
            defer balance.sizes.shrinkRetainingCapacity(mark);
            var items: Items = .init(columns, n);
            while (items.next()) |c| {
                const outer = try pass.mainContribution(axis, c, basis);
                try balance.sizes.append(pass.scratch.gpa, @max(outer, 0));
            }
            const sizes = balance.sizes.items[mark..];
            const gap = atLeast(columns.layout[n].gap, 0);
            const whole = line_balance.leastRoom(sizes, gap, columns.leastLines(n));
            if (axis == .horizontal or columns.definiteHeight(pass.scratch, n) != null) return whole;
            const room = columns.lineRoom(pass.scratch, n) orelse return whole;
            return if (whole <= room) whole else line_balance.longestOf(try pass.divideLines(n, sizes, gap, room), sizes, gap);
        }

        /// Whether the lines of flex container `n` have no end, as those of a
        /// column whose height is a `calc-size()` of its content have none,
        /// like that height (css-flexbox-1 §9.2).
        fn isEndless(pass: *const Self, comptime axis: Axis, n: usize) bool {
            if (axis == .horizontal or pass.columns.layout[n].height != .fit) return false;
            return pass.columns.lengthsOf(pass.columns.rareLayoutOf(n)).calculations.height != null;
        }

        /// The gap between two children along the direction of `n`, whose
        /// content box is `inner` long there: its length, and the share of
        /// `inner` that a percentage adds, which css-align-3 §8.1 resolves
        /// against the content box once it is known, and against nothing
        /// where its height is not definite.
        fn mainGap(pass: Self, n: usize, inner: f32) f32 {
            const columns = pass.columns;
            if (columns.rareLayoutOf(n).gap_percent != 0) {
                @branchHint(.cold);
                return pass.whole.sharedGap(n, inner, true);
            }
            return columns.layout[n].gap;
        }

        /// The gap between two lines of `n`, whose content box is `inner` across
        /// them, as `mainGap` has the one between two children.
        fn lineGap(pass: Self, n: usize, inner: f32) f32 {
            const flexbox = pass.columns.rareLayoutOf(n);
            if (flexbox.line_gap_percent != 0) {
                @branchHint(.cold);
                return pass.whole.sharedGap(n, inner, false);
            }
            return @max(flexbox.line_gap, 0);
        }

        /// `mainGap`, or `lineGap` for false, where a share of `inner` or a
        /// calculation gives it. Out of line, as few gaps have one.
        noinline fn sharedGap(pass: *const Self, n: usize, inner: f32, is_along: bool) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            const is_definite = (columns.layout[n].direction == .row) == is_along or columns.isContainerDefinite(pass.scratch, n + 1);
            const basis = if (is_definite) inner else 0;
            if (columns.gapCalculation(n, is_along)) |calculation| return @max(calculation.resolve(basis, 0), 0);
            const length, const percent = if (is_along) .{ columns.layout[n].gap, flexbox.gap_percent } else .{ flexbox.line_gap, flexbox.line_gap_percent };
            return @max(length + percent * basis, 0);
        }

        /// `mainGap` once `resolveShares` ran for `n`, for `flexMain`: a call
        /// here would take the registers of its loops.
        fn resolvedGap(pass: *const Self, n: usize, inner: f32) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            if (flexbox.gap_percent != 0) {
                @branchHint(.cold);
                if (columns.gapCalculation(n, true) != null) return columns.lengthsOf(flexbox).gap;
                const is_definite = columns.layout[n].direction == .row or columns.isContainerDefinite(pass.scratch, n + 1);
                return @max(columns.layout[n].gap + if (is_definite) flexbox.gap_percent * inner else 0, 0);
            }
            return columns.layout[n].gap;
        }

        /// Leaves the flex base size of child `c` in its position and its
        /// least main size in its extent, as CSS Flexible Box Layout
        /// section 9.2 step 3 and section 4.5 find them. `basis` is what a
        /// percent margin of `c` is a fraction of. Sets `is_held` where the
        /// least size of `c` in a row is its content, which `loosen` lowers.
        fn prepare(pass: Self, comptime axis: Axis, n: usize, c: usize, inner: f32, basis: ?f32, is_held: *bool) Error!void {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const layout = &columns.layout[c];
            const rect = &columns.rect[c];
            const measured = axis.extent(rect).*;
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            const extra = boxExtra(flexbox, padding);
            const sizing = axis.sizing(layout);
            const base: f32 = switch (flexbox.flex.basis) {
                .fixed => |length| atLeast(length + extra, padding),
                // A share of a height that is not definite is `content`
                // (css-flexbox-1 §7.2.3).
                .percent => |fraction| if (pass.isShareDefinite(axis, n)) columns.resolvedShare(.basis, flexbox, fraction, inner, padding) else try pass.whole.contentBase(axis, c),
                .content => try pass.whole.contentBase(axis, c),
                .min_content, .max_content, .fit_content => try pass.whole.contentBasis(axis, c, inner - pass.margins(axis, c, basis)),
                .auto => switch (sizing) {
                    .fit => if (axis.minimum(flexbox) == .auto and axis.maximum(flexbox) == .auto) measured else try pass.whole.fitBase(axis, c),
                    .fixed => |length| atLeast(length + extra, padding),
                    .percent => |fraction| if (pass.isShareDefinite(axis, n)) columns.resolvedShare(axis.names().size, flexbox, fraction, inner, padding) else measured,
                    .grow => grown: {
                        if (axis == .horizontal) is_held.* = true;
                        break :grown 0;
                    },
                    .min_content, .max_content => measured,
                    .fit_content => |limit| if (axis == .horizontal) try pass.whole.fitContentWidth(c, limit, inner, inner - pass.margins(axis, c, basis)) else measured,
                },
            };
            const least = switch (axis.minimum(flexbox)) {
                .fixed, .percent => resolvedLimit(axis.names().minimum, flexbox, columns.lengthsOf(flexbox), extra, inner, 0),
                .auto => pass.automaticMinimum(axis, c, base, measured) orelse try pass.whole.contentMinimum(axis, c, inner, measured),
                .min_content, .max_content, .fit_content => try pass.whole.limitOfContent(axis, axis.names().minimum, c, inner, inner - pass.margins(axis, c, basis)),
            };
            axis.position(rect).* = base;
            axis.extent(rect).* = atLeast(least, padding);
        }

        /// Whether a share of the size of flex container `n` along `axis` is
        /// of a definite one: a width is known by the time an item asks, and
        /// a height is where `Columns.isDefinite` says so.
        inline fn isShareDefinite(pass: anytype, comptime axis: Axis, n: usize) bool {
            if (axis == .horizontal) return true;
            const columns = pass.columns;
            if (columns.layout[n].height == .fixed and columns.rareLayoutOf(n).flex.basis == .auto) return true;
            return columns.isDefinite(pass.scratch, n);
        }

        /// The flex base size of child `c`, whose basis is `content`: what
        /// its content needs. It notes an aspect ratio, which a size that
        /// is not `auto` hides from the pass going up and a basis of a percent
        /// from `noteRatio`, so that the container looks for what the ratio
        /// gives. Out of line, as few items have a basis of `content`.
        noinline fn contentBase(pass: *const Self, comptime axis: Axis, c: usize) Error!f32 {
            if (pass.columns.rareLayoutOf(c).aspect_ratio > 0) pass.scratch.ratio_container.add(pass.scratch.parents[c]);
            return pass.contentOf(axis, c);
        }

        /// Holds each table among `items` to the size of its content at the
        /// least, whatever its limits say, and adds its captions to the
        /// height it declares, which is its grid's (css-tables-3
        /// §computing-the-table-width, §computing-the-table-height).
        /// `prepare` left the base size in each position and the least size
        /// in each extent.
        noinline fn holdTables(pass: *const Self, comptime axis: Axis, items: Items) void {
            const columns = pass.columns;
            var each = items;
            while (each.next()) |c| {
                if (!pass.isTableBox(c)) continue;
                const flexbox = columns.rareLayoutOf(c);
                const base = axis.position(&columns.rect[c]);
                const least = axis.extent(&columns.rect[c]);
                if (axis == .vertical) {
                    const captions = pass.captionsHeight(pass.tables.?.tableOf(c));
                    const is_declared = switch (flexbox.flex.basis) {
                        .fixed, .percent => true,
                        .auto => columns.layout[c].height == .fixed or columns.layout[c].height == .percent,
                        .content, .min_content, .max_content, .fit_content => false,
                    };
                    if (is_declared) base.* += captions;
                    if (flexbox.min_height != .auto) least.* += captions;
                }
                least.* = @max(least.*, pass.tableExtent(axis, c, 0));
            }
        }

        /// `prepareRatio` for each of `items` that has an aspect ratio, and
        /// `prepareCalculated` for each whose size is a `calc-size()`.
        noinline fn prepareRatios(pass: *const Self, comptime axis: Axis, items: Items, inner: f32, basis: ?f32) Error!void {
            var each = items;
            while (each.next()) |c| {
                const ratio = pass.columns.rareLayoutOf(c).aspect_ratio;
                if (ratio > 0) try pass.prepareRatio(axis, c, inner, basis) else if (std.math.signbit(ratio)) try pass.prepareCalculated(axis, c, inner);
            }
        }

        /// Gives item `c` of a flex container, which has an aspect ratio, the
        /// flex base size its ratio makes of its cross size, where its main
        /// size is automatic and its cross size definite (css-flexbox-1
        /// §9.2 step 3 B), and otherwise holds its base size between what
        /// the limits of its cross size transfer (css-sizing-4 §5.1, "Size
        /// transfers"). Its automatic minimum is its content, held between
        /// the same limits, and no less than the size the ratio gives it,
        /// which is its min-content size, but no more than the main size it
        /// declares or its maximum, shares of `inner` where they are
        /// percents (css-flexbox-1 §4.5). `prepare` left the base size in
        /// its position and the least size in its extent.
        fn prepareRatio(pass: *const Self, comptime axis: Axis, c: usize, inner: f32, basis: ?f32) Error!void {
            const columns = pass.columns;
            const inf = std.math.inf(f32);
            const flexbox = columns.rareLayoutOf(c);
            const layout = &columns.layout[c];
            const lengths = columns.lengthsOf(flexbox);
            const sizing = axis.sizing(layout);
            const is_automatic = hasAutomaticBase(axis, flexbox, layout) or
                (flexbox.flex.basis == .percent and !pass.isShareDefinite(axis, pass.scratch.parents[c]));
            // Without a floor, a size that the item declares stands.
            const has_floor = hasAutomaticMinimum(axis, flexbox, layout);
            if (!is_automatic and !has_floor) return;
            const rect = &columns.rect[c];
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            const extra = boxExtra(flexbox, padding);
            const given = pass.transferred(axis, c) orelse if (axis == .horizontal) pass.stretchedWidth(c, basis) else null;
            const limits: css_ratio.Limits = switch (axis) {
                .horizontal => columns.transferLimits(pass.scratch, c, .{}),
                .vertical => css_ratio.heightLimits(flexbox, lengths, layout.padding, basis),
            };
            if (is_automatic) {
                const own = if (axis == .vertical) columns.naturalBase(pass.scratch, c, basis) else null;
                axis.position(rect).* = if (own orelse given) |size| pass.calculated(axis, axis.names().size, c, inner, size) else limits.hold(axis.position(rect).*);
            }
            if (!has_floor or (sizing == .grow and flexbox.flex.basis == .auto)) return;
            const specified = switch (sizing) {
                .fixed => |length| atLeast(length + extra, padding),
                .percent => |fraction| columns.shareOf(axis, axis.names().size, flexbox, fraction, inner, padding),
                .fit, .grow, .min_content, .max_content, .fit_content => inf,
            };
            const most = resolveLimit(axis, axis.names().maximum, flexbox, lengths, extra, inner, inf);
            const content = limits.hold(switch (axis) {
                .horizontal => try pass.leastContent(c),
                .vertical => try pass.contentOf(.vertical, c),
            });
            // The size that the ratio gives a picture is its content's.
            const least = if (flexbox.isReplaced()) given orelse content else @max(content, given orelse 0);
            axis.extent(rect).* = pass.calculated(axis, axis.names().minimum, c, inner, @min(least, specified, most));
        }

        /// Gives item `c` the minimum that its `calc-size()` makes of its
        /// content, where `automaticMinimum` found that it needs none.
        noinline fn prepareCalculated(pass: *const Self, comptime axis: Axis, c: usize, inner: f32) Error!void {
            const least = axis.extent(&pass.columns.rect[c]);
            if (least.* != 0 or !hasContentFloor(axis, pass.columns.rareLayoutOf(c), &pass.columns.layout[c])) return;
            least.* = try pass.contentMinimum(axis, c, inner, std.math.inf(f32));
        }

        /// The width that the aspect ratio of flex item `c` gives it from
        /// the height its row stretches it to, or null when that height is
        /// not definite, as `stretchedHeight` finds it.
        fn stretchedWidth(pass: Self, c: usize, basis: ?f32) ?f32 {
            return pass.columns.widthOfRatio(c, pass.columns.stretchedHeight(pass.scratch, c, basis) orelse return null);
        }

        /// Notes in the layout scratch the maximum of each of `items` of `n`
        /// that is a size of content, as `contentLimit` measures it with the
        /// room `inner` leaves outside its margins, for the sharing of free
        /// space to cap its growth at (css-flexbox-1 §9.7). A limit that is a
        /// share of a height that is not definite is none (CSS 2.2 §10.7,
        /// css-sizing-4 §6.1). `basis` is what a percent margin is a fraction
        /// of.
        noinline fn holdLateLimits(pass: *const Self, comptime axis: Axis, n: usize, items: Items, inner: f32, basis: ?f32) Error!void {
            const is_definite = pass.isShareDefinite(axis, n);
            var each = items;
            while (each.next()) |c| {
                const flexbox = pass.columns.rareLayoutOf(c);
                if (!is_definite and axis.minimum(flexbox) == .percent) {
                    const padding = pass.columns.layout[c].padding;
                    axis.extent(&pass.columns.rect[c]).* = axis.leading(padding) + axis.trailing(padding);
                }
                const most = axis.maximum(flexbox);
                const size = if (isContentLimit(most))
                    try pass.limitOfContent(axis, axis.names().maximum, c, inner, inner - pass.margins(axis, c, basis))
                else if (most == .percent and !is_definite)
                    std.math.inf(f32)
                else
                    continue;
                try pass.scratch.content_maxima.append(pass.scratch.gpa, .{ .node = @intCast(c), .size = size });
            }
        }

        /// The extent of child `c`, whose size is `fit`, before its limits
        /// apply.
        noinline fn fitBase(pass: *const Self, comptime axis: Axis, c: usize) Error!f32 {
            if (pass.columns.rareLayoutOf(c).isDerived()) {
                @branchHint(.unlikely);
                return pass.derivedBase(axis, c);
            }
            const content = try pass.contentOf(axis, c);
            const fit = axis.sizing(&pass.columns.layout[c]).fit;
            return atLeast(atMost(content, fit.max), fit.min);
        }

        /// `fitBase` of a child with an aspect ratio or a `calc-size()`.
        noinline fn derivedBase(pass: *const Self, comptime axis: Axis, c: usize) Error!f32 {
            const extent = pass.transferred(axis, c) orelse pass.keywordSize(axis, c) orelse content: {
                const fit = axis.sizing(&pass.columns.layout[c]).fit;
                break :content atLeast(atMost(try pass.contentOf(axis, c), fit.max), fit.min);
            };
            return pass.calculatedIn(axis, c, extent);
        }

        /// What the `calc-size()` of flex item `c` makes of `extent`, where a
        /// percentage is of the content box of its container, which has its
        /// size.
        fn calculatedIn(pass: *const Self, comptime axis: Axis, c: usize, extent: f32) f32 {
            const n = pass.scratch.parents[c];
            const basis: ?f32 = if (!pass.isShareDefinite(axis, n)) null else inner: {
                const padding = pass.columns.layout[n].padding;
                break :inner @max(axis.extent(&pass.columns.rect[n]).* - axis.leading(padding) - axis.trailing(padding), 0);
            };
            return pass.calculated(axis, axis.names().size, c, basis, extent);
        }

        /// The least main size that a minimum of `auto` gives child `c`
        /// where its content does not matter, or null where
        /// `contentMinimum` finds it: a scroll container has none, nor a
        /// box that clips, as `overflow: hidden` makes one, and a child that
        /// neither shrinks nor starts from below its content needs none. A
        /// `grow` size has its content here, which is its least height, and
        /// which `loosen` lowers across a row that has less room.
        inline fn automaticMinimum(pass: Self, comptime axis: Axis, c: usize, base: f32, measured: f32) ?f32 {
            const flexbox = pass.columns.rareLayoutOf(c);
            const layout = &pass.columns.layout[c];
            if (axis.sizing(layout) == .grow and flexbox.flex.basis == .auto) return measured;
            if (layout.scroll != .none or flexbox.context == .scroll_container) return 0;
            if (pass.shrinkOf(axis, c) == 0 and base >= measured) return 0;
            return null;
        }

        /// The content-based minimum of child `c`, of CSS Flexible Box
        /// Layout section 4.5: the smaller of its specified size and its
        /// least content. Out of line, so that the loop over the items holds
        /// no measure of content. The slots in it hold their content, which
        /// `loosen` lowers too.
        noinline fn contentMinimum(noalias pass: *const Self, comptime axis: Axis, c: usize, inner: f32, measured: f32) Error!f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const layout = &columns.layout[c];
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            const extra = boxExtra(flexbox, padding);
            var least = switch (axis) {
                .horizontal => try pass.leastContent(c),
                .vertical => pass.leastDown(c) orelse try pass.contentOf(.vertical, c),
            };
            if (axis.maximum(flexbox) != .auto) least = @min(least, columns.limitOf(axis, axis.names().maximum, flexbox, extra, inner, std.math.inf(f32)));
            const held = switch (axis.sizing(layout)) {
                .fixed => |length| atMost(least, atLeast(length + extra, padding)),
                .percent => |fraction| @min(least, columns.shareOf(axis, axis.names().size, flexbox, fraction, inner, padding)),
                .fit => |fit| atLeast(least, fit.min),
                .grow => least,
                .min_content, .max_content, .fit_content => atMost(least, measured),
            };
            if (!flexbox.isDerived()) return held;
            // An item whose sizes are both lengths has met no ratio on the
            // way here, and `prepareRatios` has its minimum to raise.
            pass.noteRatio(axis, c);
            // The calculation of its size gives it a length, as one that it
            // declares would, or a size on its way to `auto` would not move.
            const own = if (pass.keywordSize(axis, c)) |kept| pass.calculatedIn(axis, c, kept) else std.math.inf(f32);
            const most = if (isContentLimit(axis.maximum(flexbox))) try pass.limitOfContent(axis, axis.names().maximum, c, inner, inner) else std.math.inf(f32);
            return pass.calculated(axis, axis.names().minimum, c, inner, @min(held, own, most));
        }

        /// The least height that item `c` needs where its lines run down, which
        /// more of them make shorter, or null where its content has one height.
        inline fn leastDown(pass: *const Self, c: usize) ?f32 {
            if (!can_turn) return null;
            const region = pass.context.region(@fromBackingInt(@intCast(c))) orelse return null;
            return region.least;
        }

        /// The height that item `c` of a grid needs where its lines run down
        /// and none wraps, or null where that is what it holds.
        inline fn mostDown(pass: *const Self, c: usize) ?f32 {
            if (!can_turn) return null;
            const region = pass.context.region(@fromBackingInt(@intCast(c))) orelse return null;
            return region.most;
        }

        /// What element `c` needs along `axis` for its content and padding,
        /// whatever its own size says.
        fn contentOf(pass: *const Self, comptime axis: Axis, c: usize) Error!f32 {
            const columns = pass.columns;
            const layout = &columns.layout[c];
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            const node: Tape.Node = @fromBackingInt(@intCast(c));
            const inside: f32 = switch (columns.kind[c]) {
                .box, .icon => if (gridded and columns.isGridRoot(c))
                    try pass.gridContent(axis, c)
                else if (columns.end[c] == c + 1)
                    0
                else if (flexible and pass.isTableBox(c))
                    try pass.tableContent(axis, c)
                else if (columns.flexbox[c] != Tape.RareLayout.none)
                    try pass.ownContent(axis, c)
                else
                    contentExtent(flexible, axis, columns, c) orelse try pass.flexContent(axis, c),
                .slot, .text => switch (axis) {
                    .horizontal => (try leafSize(pass.context, node, null)).w,
                    .vertical => (try leafSize(pass.context, node, @max(columns.rect[c].w - layout.padding.left - layout.padding.right, 0))).h,
                },
            };
            return try pass.containedOr(axis, c, inside) + padding;
        }

        /// Whether text `i`, whose width is no size of content, still has
        /// its longest word as its min-content width in the measure of
        /// `c`: when it is `c` itself, whose min-content size is of its
        /// content whatever width it declares (css-sizing-3 §5.1), as the
        /// content size suggestion of a flex item is (css-flexbox-1 §4.5),
        /// and when it is a paragraph in the flow of a block container,
        /// which fills the container and so declares no width of its own.
        fn hasWordFloor(pass: Self, i: usize, c: usize) bool {
            if (i == c) return true;
            const columns = pass.columns;
            if (columns.layout[i].width != .grow or columns.rareLayoutOf(i).float != .none) return false;
            // The entries of block flow may be those of a part laid out since.
            return columns.isBlock(pass.scratch.parents[i]);
        }

        /// The least width the content of element `c` and its padding can
        /// take without the content running out: CSS's min-content size,
        /// which a text has at its longest word and a slot at the least
        /// width of its view, whatever the width of `c` says.
        fn minContent(pass: Self, c: usize) Error!f32 {
            if (!flexible) return pass.leastContent(c);
            const was_asking = pass.scratch.asks_slots;
            pass.scratch.asks_slots = true;
            defer pass.scratch.asks_slots = was_asking;
            return pass.leastContent(c);
        }

        /// `minContent` with the content of each slot for its least width,
        /// as a grid sizes a track and a table a column: they ask for the
        /// least width of every item, whether or not it has room.
        fn heldContent(pass: Self, c: usize) Error!f32 {
            const was_asking = pass.scratch.asks_slots;
            pass.scratch.asks_slots = false;
            defer pass.scratch.asks_slots = was_asking;
            return pass.leastContent(c);
        }

        /// `minContent`, where a slot answers with its content and is noted as
        /// held unless the scratch says to ask it. Leaves the least width of
        /// each descendant in its `x`, which nothing has placed yet.
        fn leastContent(pass: Self, c: usize) Error!f32 {
            const columns = pass.columns;
            var i: usize = columns.end[c];
            while (i > c) {
                i -= 1;
                const layout = &columns.layout[i];
                // The passes of plain rows and columns, which `fitAcrossStack`
                // and `shrinkRow` ask, have no records.
                const flexbox = if (flexible) columns.rareLayoutOf(i) else &default_rare_layout;
                const padding = layout.padding.left + layout.padding.right;
                const inside: f32 = switch (columns.kind[i]) {
                    .box, .icon => blk: {
                        if (gridded and columns.isGridRoot(i)) break :blk try pass.gridMinContent(i);
                        if (flexible and pass.isTableBox(i)) break :blk try pass.tableMinContent(i);
                        var sum: f32 = 0;
                        var most: f32 = 0;
                        const spanned = pass.columnScratch();
                        var k = i + 1;
                        while (k < columns.end[i]) : (k = columns.end[k]) {
                            const outer = columns.rect[k].x + (if (flexible) pass.margins(.horizontal, k, null) else 0);
                            if (spanned) |found| if (columns.isBlock(i) and found.noteSpan(columns.rareLayoutOf(k), outer)) continue;
                            if (k != i + 1) sum += if (flexible) atLeast(layout.gap, 0) else layout.gap;
                            sum += outer;
                            most = @max(most, outer);
                        }
                        if (layout.direction == .row and flexbox.wrap == .nowrap and !(flexible and columns.isBlock(i))) break :blk sum;
                        break :blk pass.widthOfContent(i, most, true);
                    },
                    .text => switch (layout.width) {
                        .fit, .percent, .min_content, .max_content, .fit_content => (try leafSize(pass.context, @fromBackingInt(@intCast(i)), 0)).w,
                        .grow, .fixed => if (flexible and (pass.hasWordFloor(i, c) or isContentLimit(flexbox.min_width) or isContentLimit(flexbox.max_width))) (try leafSize(pass.context, @fromBackingInt(@intCast(i)), 0)).w else 0,
                    },
                    .slot => switch (layout.width) {
                        .fit, .percent, .min_content, .max_content, .fit_content => slot: {
                            const content = @max(columns.rect[i].w - padding, 0);
                            if (flexible and !pass.scratch.asks_slots) {
                                pass.scratch.has_held_slot = true;
                                break :slot content;
                            }
                            break :slot try slotLeastWidth(Error, pass.context, @fromBackingInt(@intCast(i))) orelse content;
                        },
                        .grow, .fixed => 0,
                    },
                };
                var content = inside;
                if (flexible and pass.columns.asks(i)) {
                    @branchHint(.unlikely);
                    content = try pass.contentInstead(.horizontal, i, flexbox, inside);
                }
                const padded = content + padding;
                if (i == c) return padded;
                const own = switch (layout.width) {
                    .fit => |fit| @max(@min(padded, fit.max), fit.min),
                    .fixed => |length| length + boxExtra(flexbox, padding),
                    // As the pass going up has it, the content of one that
                    // scrolls across gives it no width.
                    .grow => if (layout.scroll.isHorizontal()) padding else padded,
                    .percent, .min_content => padded,
                    // The pass going up measured these at their width,
                    // which no room changes.
                    .max_content => columns.rect[i].w,
                    .fit_content => |limit| if (isFixedLimit(limit)) columns.rect[i].w else padded,
                };
                const sized = if (flexible and flexbox.isDerived()) pass.whole.derivedContribution(i, own) else own;
                const held = columns.clampResolved(.horizontal, flexbox, padding, null, sized);
                const has_content_limit = flexible and (isContentLimit(flexbox.min_width) or isContentLimit(flexbox.max_width));
                const least = if (has_content_limit) columns.leastWithin(pass.scratch, i, padded, held) else held;
                // A table is never narrower than its columns, whatever it
                // declares (CSS 2.2 §17.5.2).
                columns.rect[i].x = if (flexible and pass.isTableBox(i)) @max(least, padded) else least;
            }
            unreachable;
        }

        /// The min-content width of element `c`: what its aspect ratio makes
        /// of a definite height, as `ratioInArea` finds it, and otherwise
        /// `minContent`.
        fn leastAcross(pass: Self, c: usize) Error!f32 {
            const was_asking = pass.scratch.asks_slots;
            pass.scratch.asks_slots = true;
            defer pass.scratch.asks_slots = was_asking;
            if (pass.columns.rareLayoutOf(c).aspect_ratio > 0) if (try pass.ratioInArea(c, null)) |width| return width;
            return pass.leastContent(c);
        }

        /// The extent that a size of content gives element `i` before its
        /// parent has a say, from `padded`, its content and padding at
        /// max-content: across, its min-content width, its max-content
        /// width, or what `fit-content` contributes, which is its
        /// max-content width but within a limit that is a length alone
        /// (css-sizing-3 §5.1); down, its content, since each of them is
        /// the height of its content there (§3.1).
        fn intrinsicExtent(pass: *const Self, comptime axis: Axis, i: usize, padded: f32) Error!f32 {
            if (axis == .vertical) return padded;
            const layout = &pass.columns.layout[i];
            return switch (layout.width) {
                .min_content => try pass.minContent(i),
                .fit_content => |limit| if (isFixedLimit(limit) and padded > limit.px + pass.extraAcross(i))
                    @min(padded, @max(try pass.minContent(i), limit.px + pass.extraAcross(i)))
                else
                    padded,
                // Margins below zero can leave the lines narrower than their
                // widest part, which min-content is. A slot has none, and
                // `leastContent` would find the width it had before.
                .max_content => if (pass.columns.kind[i] == .slot) padded else @max(padded, try pass.leastContent(i)),
                .fit, .grow, .fixed, .percent => padded,
            };
        }

        /// What a `content_box` width of element `c` leaves out.
        fn extraAcross(pass: Self, c: usize) f32 {
            return boxExtra(pass.columns.rareLayoutOf(c), pass.paddingAcross(c));
        }

        /// The padding and borders of element `c` across, the least width of
        /// its box.
        fn paddingAcross(pass: Self, c: usize) f32 {
            const padding = pass.columns.layout[c].padding;
            return padding.left + padding.right;
        }

        /// The width of element `c`, whose width is `fit-content(limit)`,
        /// in a content box `inner` wide, which is null while it is not
        /// known, of which its margins leave it `room`, as css-sizing-3
        /// §3.2 sizes it: its max-content width, no wider than its limit and
        /// no narrower than its min-content width. The keyword alone has
        /// `room` for its limit, and a limit that is a share of an `inner`
        /// not known is none. The pass going up left its max-content width
        /// in its extent, or its width already where the limit is a length
        /// alone.
        noinline fn fitContentWidth(pass: *const Self, c: usize, limit: style.Distance, inner: ?f32, room: f32) Error!f32 {
            if (pass.columns.rareLayoutOf(c).isCalculated()) return pass.calculatedFit(c, limit, inner, room);
            const most = pass.columns.rect[c].w;
            if (isFixedLimit(limit)) return most;
            const bound = if (std.math.isInf(limit.px))
                room
            else if (inner) |known|
                pass.fitLimit(c, limit, known) + pass.extraAcross(c)
            else
                return most;
            return if (most <= bound) most else @min(most, @max(try pass.leastAcross(c), bound));
        }

        /// `limit`, that of the `fit-content()` width of element `c`, in a
        /// content box `inner` wide.
        fn fitLimit(pass: *const Self, c: usize, limit: style.Distance, inner: f32) f32 {
            if (limit.percent == style.Calculation.placeholder) {
                @branchHint(.cold);
                return pass.anyFitLimit(c, limit, inner);
            }
            return limit.resolve(inner);
        }

        /// `fitLimit` where a calculation may give the limit.
        noinline fn anyFitLimit(pass: *const Self, c: usize, limit: style.Distance, inner: f32) f32 {
            const columns = pass.columns;
            const calculation = columns.lengthsOf(columns.rareLayoutOf(c)).calculations.width orelse return limit.resolve(inner);
            return if (calculation.* == .limit) @max(calculation.resolve(inner, 0), 0) else limit.resolve(inner);
        }

        /// `fitContentWidth` of an element whose width is a `calc-size()` over
        /// `fit-content`.
        noinline fn calculatedFit(pass: *const Self, c: usize, limit: style.Distance, inner: ?f32, room: f32) Error!f32 {
            const content = pass.keywordSize(.horizontal, c) orelse pass.columns.rect[c].w;
            const width = if (isFixedLimit(limit)) limit.px + pass.extraAcross(c) else if (std.math.isInf(limit.px)) room else if (inner) |known| pass.fitLimit(c, limit, known) + pass.extraAcross(c) else content;
            return pass.calculated(.horizontal, .width, c, inner, if (content <= width) content else @min(content, @max(try pass.minContent(c), width)));
        }

        /// The flex base size along `axis` of child `c`, whose basis is a
        /// size of content, of which its margins leave it `room` along the
        /// direction (css-flexbox-1 §7.2). Down, each is its content.
        noinline fn contentBasis(pass: *const Self, comptime axis: Axis, c: usize, room: f32) Error!f32 {
            if (axis == .vertical) return try pass.contentOf(.vertical, c);
            return switch (pass.columns.rareLayoutOf(c).flex.basis) {
                .min_content => try pass.minContent(c),
                .fit_content => @min(try pass.contentOf(.horizontal, c), @max(try pass.minContent(c), room)),
                else => try pass.contentOf(.horizontal, c),
            };
        }

        /// What `length`, a minimum or a maximum of element `c` that is a
        /// size of content, comes to along `axis` once `c` is measured, of
        /// which its margins leave it `room`: across, its min-content or
        /// max-content width, or its `fit-content` width in `room`; down,
        /// its content (css-sizing-3 §3.2). Each is the size its aspect ratio
        /// makes of its other size where it has one (css-sizing-4 §5.1).
        /// Across, it walks the subtree as `minContent` does, so only the
        /// passes across call it.
        noinline fn contentLimit(pass: *const Self, comptime axis: Axis, c: usize, length: style.Length, room: ?f32) Error!f32 {
            if (pass.transferred(axis, c)) |size| return size;
            if (axis == .vertical) return try pass.contentOf(.vertical, c);
            return pass.columns.heldByHeight(pass.scratch, c, switch (length) {
                .min_content => try pass.minContent(c),
                .max_content => try pass.contentOf(.horizontal, c),
                .fit_content => blk: {
                    const most = try pass.contentOf(.horizontal, c);
                    const bound = room orelse break :blk most;
                    break :blk @min(most, @max(try pass.minContent(c), bound));
                },
                .auto, .fixed, .percent => unreachable,
            });
        }

        /// `contentLimit` of the limit `which` of element `c`, as a
        /// `calc-size()` over it makes it in a containing block `basis` long. The
        /// children of `c` may have shrunk to such a limit since, so it takes
        /// the content that the pass going up kept.
        noinline fn limitOfContent(pass: *const Self, comptime axis: Axis, comptime which: style.Calculations.Name, c: usize, basis: ?f32, room: ?f32) Error!f32 {
            const flexbox = pass.columns.rareLayoutOf(c);
            const length = @field(flexbox, @tagName(which));
            const lengths = pass.columns.lengthsOf(flexbox);
            const kept = @field(lengths, @tagName(which));
            const size = if (!lengths.calculations.isOverContent(which) or kept == 0)
                try pass.contentLimit(axis, c, length, room)
            else
                try pass.measuredLimit(axis, c, length, room, kept + if (axis == .horizontal) flexbox.padding_added.left + flexbox.padding_added.right else 0);
            return pass.calculated(axis, which, c, basis, size);
        }

        /// Keeps `content`, that of element `c` and its padding, in the place
        /// of the length of its limit `which` for `limitOfContent`, where that is
        /// a `calc-size()`, and returns what the limit comes to with no
        /// containing block to be a percentage of.
        fn keepLimit(pass: Self, comptime axis: Axis, comptime which: style.Calculations.Name, c: usize, content: f32) Error!f32 {
            const flexbox = pass.columns.rareLayoutOf(c);
            const size = try pass.measuredLimit(axis, c, @field(flexbox, @tagName(which)), null, content);
            if (!pass.columns.lengthsOf(flexbox).calculations.isOverContent(which)) return size;
            @field(pass.scratch.resolved_lengths.items[flexbox.lengths], @tagName(which)) = content;
            return pass.calculated(axis, which, c, null, size);
        }

        /// `clampLimits` for element `c`, whose limits along `axis` may be
        /// sizes of content, which `contentLimit` measures: `fit-content` in
        /// what its margins leave of `basis`. `padded` is its
        /// content and padding at max-content where the pass going up knows
        /// them, which stand for its content down and its max-content width
        /// across, or null to measure them. Out of line, as few boxes have
        /// such a limit.
        noinline fn clampContent(pass: Self, comptime axis: Axis, c: usize, basis: ?f32, padded: ?f32, value: f32) Error!f32 {
            const flexbox = pass.columns.rareLayoutOf(c);
            const sides = pass.columns.layout[c].padding;
            const padding = axis.leading(sides) + axis.trailing(sides);
            const extra = boxExtra(flexbox, padding);
            const min = axis.minimum(flexbox);
            const max = axis.maximum(flexbox);
            if (!isContentLimit(min) and !isContentLimit(max)) return pass.columns.clampLimits(axis, flexbox, padding, basis, value);
            const room = if (basis) |known| known - pass.margins(axis, c, known) else null;
            // The pass going up held a length to these limits before their
            // room was known.
            const own = if (axis == .horizontal and basis != null) switch (pass.columns.layout[c].width) {
                .fixed => |length| atLeast(length, 0) + extra,
                .fit, .grow, .percent, .min_content, .max_content, .fit_content => value,
            } else value;
            const low = if (isContentLimit(min))
                if (padded) |content| try pass.keepLimit(axis, axis.names().minimum, c, content) else try pass.limitOfContent(axis, axis.names().minimum, c, basis, room)
            else
                pass.columns.limitOf(axis, axis.names().minimum, flexbox, extra, basis, 0);
            const high = if (isContentLimit(max))
                // The rows of a table share its height, so its content is never
                // shorter (css-tables-3 §height-distribution-algorithm).
                if (axis == .vertical and pass.tables != null and pass.isTableBox(c)) std.math.inf(f32) else if (padded) |content| try pass.keepLimit(axis, axis.names().maximum, c, content) else try pass.limitOfContent(axis, axis.names().maximum, c, basis, room)
            else
                pass.columns.limitOf(axis, axis.names().maximum, flexbox, extra, basis, std.math.inf(f32));
            return @max(@min(own, high), low, padding);
        }

        /// `contentLimit` of an element whose content and padding at
        /// max-content are `known`.
        fn measuredLimit(pass: Self, comptime axis: Axis, c: usize, length: style.Length, room: ?f32, known: f32) Error!f32 {
            if (pass.transferred(axis, c)) |size| return size;
            if (axis == .vertical) return known;
            return pass.columns.heldByHeight(pass.scratch, c, switch (length) {
                .min_content => try pass.minContent(c),
                .fit_content => if (room) |bound| @min(known, @max(try pass.minContent(c), bound)) else known,
                else => known,
            });
        }

        /// The width that the aspect ratio of grid item `c` gives it from
        /// its own height, or from `known`, the height its rows give it, or
        /// null: no less than its content where `hasContentFloor` says so.
        noinline fn ratioInArea(pass: Self, c: usize, known: ?f32) Error!?f32 {
            const ratio = pass.transferred(.horizontal, c) orelse pass.columns.widthOfRatio(c, known orelse return null);
            return if (hasContentFloor(.horizontal, pass.columns.rareLayoutOf(c), &pass.columns.layout[c])) @max(ratio, try pass.leastContent(c)) else ratio;
        }

        /// The content sizes of grid items that a grid asks for: a width
        /// at min-content and at max-content, and a height at the width
        /// the grid gave the item, each of its border box without its own
        /// size, which the grid applies.
        const GridSizes = struct {
            pass: Self,
            nodes: []const u32,

            pub fn width(sizes: GridSizes, item: usize, size: css_grid.Intrinsic, known: ?f32) Error!f32 {
                const c = sizes.nodes[item];
                const flexbox = sizes.pass.columns.rareLayoutOf(c);
                if (flexbox.aspect_ratio > 0) if (try sizes.pass.ratioInArea(c, known)) |extent| return extent;
                const content = switch (size) {
                    .min_content => try sizes.pass.heldContent(c),
                    .max_content => try sizes.pass.contentOf(.horizontal, c),
                };
                if (flexbox.aspect_ratio <= 0) return content;
                return sizes.pass.columns.transferLimits(sizes.pass.scratch, c, .{}).hold(content);
            }

            pub fn height(sizes: GridSizes, item: usize, known: f32) Error!f32 {
                const c = sizes.nodes[item];
                // And a height from the width the grid gave the item.
                if (sizes.pass.transferred(.vertical, c)) |extent| return extent;
                if (sizes.pass.columns.kind[c] == .text) try sizes.pass.cutAt(c, known);
                return sizes.pass.mostDown(c) orelse try sizes.pass.contentOf(.vertical, c);
            }

            /// The height that the aspect ratio of item `item` makes of a
            /// border box `across` wide.
            pub fn ratioHeight(sizes: GridSizes, item: usize, across: f32) error{}!f32 {
                const columns = sizes.pass.columns;
                const c = sizes.nodes[item];
                const flexbox = columns.rareLayoutOf(c);
                return css_ratio.heightOf(flexbox, columns.lengthsOf(flexbox), columns.layout[c].padding, across);
            }

            pub fn leastHeight(sizes: GridSizes, item: usize) ?f32 {
                return sizes.pass.leastDown(sizes.nodes[item]);
            }

            /// The least size of item `item` along `axis` where it is a table, which
            /// is never smaller than its cells, or null for another.
            pub fn leastSize(sizes: GridSizes, item: usize, axis: css_grid.Axis) ?f32 {
                const c = sizes.nodes[item];
                if (!sizes.pass.isTableBox(c)) return null;
                return switch (axis) {
                    .horizontal => sizes.pass.tableExtent(.horizontal, c, 0),
                    .vertical => sizes.pass.tableExtent(.vertical, c, 0),
                };
            }

            /// Puts item `item` across at `rect`, where its grid put it while it
            /// stacked its items.
            pub noinline fn placeAcross(sizes: GridSizes, item: usize, rect: css_grid.Rect) void {
                const columns = sizes.pass.columns;
                // The first item is the first child of the grid.
                const n = sizes.nodes[0] - 1;
                const own = &columns.rect[sizes.nodes[item]];
                // The pass across has put the edge of the grid on its pixel.
                own.x = columns.rect[n].x + sizes.pass.gridParts(n).layout.stack.rest + columns.layout[n].padding.left + rect.x;
                own.w = rect.w;
            }

            /// Lays item `item` out across again where `placeAcross` put it,
            /// and measures it down. A subgrid, which is not `is_whole`, only
            /// takes its pixels, since its grid lays out what it holds.
            pub noinline fn layAcross(sizes: GridSizes, item: usize, is_whole: bool) Error!void {
                const pass = sizes.pass;
                const columns = pass.columns;
                const node = sizes.nodes[item];
                if (!is_whole) return snap(.horizontal, &columns.rect[node], pass.scale, 1 / pass.scale, 0.5);
                const last = columns.end[node];
                if (last > node + 1) _ = try pass.measure(.horizontal, node + 1, last, pass.context);
                try pass.arrange(.horizontal, node, last);
                _ = try pass.measure(.vertical, node, last, pass.context);
            }

            /// How far down its grid the first or the last baseline of item
            /// `item` lies at `rect`, where the grid put it: null for an item
            /// that holds none, or where `stands_in` the one it is given.
            pub noinline fn baselineIn(sizes: GridSizes, item: usize, rect: css_grid.Rect, is_first: bool, stands_in: bool) ?f32 {
                const c = sizes.nodes[item];
                const own = &sizes.pass.columns.rect[c];
                const measured = own.h;
                own.h = rect.h;
                defer own.h = measured;
                if (!stands_in and sizes.pass.heldBaseline(c, is_first) == null) return null;
                return rect.y + if (is_first) sizes.pass.ascentOf(c) else rect.h - sizes.pass.descentOf(c);
            }

            /// Where the first or the last baseline of an item along `axis`
            /// lies at the size its content gave it.
            pub fn baseline(sizes: GridSizes, item: usize, axis: css_grid.Axis, is_first: bool) css_grid.Baseline {
                const c = sizes.nodes[item];
                const rect = &sizes.pass.columns.rect[c];
                return switch (axis) {
                    .horizontal => sizes.pass.sharedEdge(.horizontal, c, rect.w, is_first),
                    .vertical => sizes.pass.sharedEdge(.vertical, c, rect.h, is_first),
                };
            }

            /// How `baseline` follows the size of the item, as it is at the one
            /// its content gave it and at one a pixel larger.
            pub noinline fn baselineShift(sizes: GridSizes, item: usize, axis: css_grid.Axis, is_first: bool) css_grid.Shift {
                const rect = &sizes.pass.columns.rect[sizes.nodes[item]];
                const extent = switch (axis) {
                    .horizontal => &rect.w,
                    .vertical => &rect.h,
                };
                const size = extent.*;
                const reach = sizes.baseline(item, axis, is_first).reach;
                extent.* = size + 1;
                defer extent.* = size;
                return .{ .size = size, .slope = sizes.baseline(item, axis, is_first).reach - reach };
            }
        };

        /// The grid of element `n`: its layout, template, items and the
        /// elements they are.
        const GridParts = struct {
            layout: *css_grid.Layout,
            template: *const css_grid.Template,
            items: []const css_grid.Item,
            nodes: []const u32,
        };

        fn gridParts(pass: Self, n: usize) GridParts {
            const record = pass.columns.gridOf(n).?;
            const scratch = pass.scratch;
            return .{
                .layout = &scratch.grid_layouts.items[record.layout],
                .template = record.template.?,
                .items = scratch.grid_items.items[record.first..record.last],
                .nodes = scratch.grid_nodes.items[record.first..record.last],
            };
        }

        /// What the content box of element `n` is along `axis` before its
        /// parent has a say: its fixed size less its padding, what its
        /// content counts for where its size is contained, or null.
        fn gridInner(pass: Self, comptime axis: Axis, n: usize) ?f32 {
            const layout = &pass.columns.layout[n];
            const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
            const flexbox = pass.columns.rareLayoutOf(n);
            const extra = boxExtra(flexbox, padding);
            return switch (axis.sizing(layout)) {
                .fixed => |length| @max(length + extra - padding, 0),
                .fit, .grow, .percent, .min_content, .max_content, .fit_content => if (flexible and pass.columns.asks(n) and pass.columns.containedContent(axis, flexbox) != null) pass.columns.explicitContent(axis, flexbox) else null,
            };
        }

        fn gridSpaces(pass: Self, n: usize, width: ?f32) [2]css_grid.Space {
            const w = width orelse pass.gridInner(.horizontal, n);
            const h = pass.gridInner(.vertical, n);
            const has_limits = pass.columns.hasLimits(n);
            return .{
                if (w) |length| .definite(length) else if (has_limits) pass.columns.gridSpace(pass.scratch, .horizontal, n, null) else .max_content,
                if (has_limits) pass.columns.gridSpace(pass.scratch, .vertical, n, h) else if (h) |length| .definite(length) else .max_content,
            };
        }

        /// What the grid of element `n` needs along `axis`: its tracks and
        /// gaps in its fixed size, or at max-content, after placing its
        /// items when the axis is the first.
        fn gridContent(pass: Self, comptime axis: Axis, n: usize) Error!f32 {
            const parts = pass.gridParts(n);
            const gpa = pass.scratch.gpa;
            const spaces = pass.gridSpaces(n, null);
            if (axis == .horizontal) {
                if (parts.template.lanes != null) parts.layout.stack.restart();
                _ = try parts.layout.place(gpa, parts.template, parts.items, spaces);
            }
            const sizes: GridSizes = .{ .pass = pass, .nodes = parts.nodes };
            if (flexible and pass.tables != null) {
                @branchHint(.unlikely);
                // What a table declares never makes it smaller than its cells
                // (css-tables-3 §computing-the-table-width), but for a minimum,
                // which leaves it to run over its tracks.
                const record = pass.columns.gridOf(n).?;
                for (pass.scratch.grid_items.items[record.first..record.last], 0..) |*item, index| {
                    if (item.minimum(gridAxis(axis)) != .auto) continue;
                    if (sizes.leastSize(index, gridAxis(axis))) |least| item.padding[@backingInt(gridAxis(axis))] = least;
                }
            }
            try parts.layout.measure(gpa, gridAxis(axis), parts.template, parts.items, sizes);
            const space = spaces[@intFromBool(axis == .vertical)];
            const size = try parts.layout.sizeTracks(gpa, gridAxis(axis), parts.template, parts.items, space);
            if (axis == .vertical and (parts.layout.has_height_dependent or parts.layout.stack.is_recounted)) return pass.gridAgain(n, parts, space, size);
            return size;
        }

        /// What element `n`, whose size is contained along `axis` and whose
        /// explicit intrinsic size there is 0 or none, needs there as though
        /// it had no content: nothing, or with no explicit size the tracks and
        /// gaps of a grid or the columns that it declares (css-contain-2
        /// §containment-size).
        noinline fn bareContent(pass: *const Self, comptime axis: Axis, n: usize) Error!f32 {
            if (pass.columns.explicitContent(axis, pass.columns.rareLayoutOf(n)) != null) return 0;
            if (!pass.columns.isGridRoot(n)) return if (axis == .horizontal) pass.widthOfContent(n, 0, false) else 0;
            const gpa = pass.scratch.gpa;
            const template = pass.columns.gridOf(n).?.template.?;
            var spaces = pass.gridSpaces(n, null);
            // No item makes the least width of a contained grid.
            if (axis == .horizontal and pass.columns.layout[n].width == .min_content and spaces[0].available == .max_content) spaces[0].available = .min_content;
            const layout = &pass.scratch.bare_grid;
            _ = try layout.place(gpa, template, &.{}, spaces);
            try layout.measure(gpa, gridAxis(axis), template, &.{}, GridSizes{ .pass = pass.*, .nodes = &.{} });
            return try layout.sizeTracks(gpa, gridAxis(axis), template, &.{}, spaces[@intFromBool(axis == .vertical)]);
        }

        /// The second round of css-grid-2 §12.1, steps 3 and 4, for the
        /// grid of element `n`, whose rows `measure` sized `height` high in
        /// `space`. Widths are final before any height is known, so once
        /// the rows give each item whose width depends on its height that
        /// height, its width is asked again. When one changed, the columns
        /// are sized again in the content box the pass across gave `n`, each
        /// item is laid out across again at its new width and measured down
        /// again, and the rows are sized again. So are they where the rows
        /// that the items fill are others than those they were stacked across
        /// in. Returns the rows' height.
        noinline fn gridAgain(pass: Self, n: usize, parts: GridParts, space: css_grid.Space, height: f32) Error!f32 {
            const gpa = pass.scratch.gpa;
            const sizes: GridSizes = .{ .pass = pass, .nodes = parts.nodes };
            try parts.layout.arrange(gpa, .vertical, parts.template, parts.items, pass.gridInner(.vertical, n) orelse height);
            const is_recounted = parts.layout.stack.is_recounted;
            parts.layout.stack.is_recounted = false;
            if (!try parts.layout.remeasureDependent(gpa, parts.template, parts.items, sizes) and !is_recounted) return height;
            try pass.gridAcross(n, parts);
            return try parts.layout.sizeTracks(gpa, .vertical, parts.template, parts.items, space);
        }

        /// Counts the rows of an automatic repeat again in the content box,
        /// `inner` high, that the grid of element `n` has from what is around
        /// it, once that is definite, and lays its items out again where the
        /// count is another one than its own size gave (css-grid-2 §7.2.3.2).
        noinline fn recountRows(pass: Self, n: usize, parts: GridParts, inner: f32) Error!void {
            const columns = pass.columns;
            if (!columns.isDefinite(pass.scratch, n)) return;
            const gpa = pass.scratch.gpa;
            const padding = columns.layout[n].padding;
            const width = @max(columns.rect[n].w - padding.left - padding.right, 0);
            if (pass.gridSpaces(n, width)[1].size() == inner) return;
            if (!try parts.layout.place(gpa, parts.template, parts.items, .{ .definite(width), .definite(inner) })) return;
            try parts.layout.measure(gpa, .horizontal, parts.template, parts.items, GridSizes{ .pass = pass, .nodes = parts.nodes });
            try pass.runningScale().gridAcross(n, parts);
        }

        /// Stacks the items of the lanes of element `n` across again, in the
        /// rows that its content box, `inner` high, gives them, and sizes the
        /// rows in `space` again.
        noinline fn restackLanes(pass: Self, n: usize, parts: GridParts, space: css_grid.Space, inner: f32) Error!void {
            const gpa = pass.scratch.gpa;
            try parts.layout.arrange(gpa, .vertical, parts.template, parts.items, inner);
            try pass.runningScale().gridAcross(n, parts);
            _ = try parts.layout.sizeTracks(gpa, .vertical, parts.template, parts.items, space);
            parts.layout.stack.is_recounted = false;
        }

        /// The pass with the scale of the columns that are being filled, which
        /// lays out across while the pass down runs.
        fn runningScale(pass: Self) Self {
            var across = pass;
            if (pass.scratch.columns) |found| if (found.is_running) {
                across.scale = found.scale;
            };
            return across;
        }

        /// Sizes the columns of the grid of element `n` in the content box that
        /// the pass across gave it, lays each item out across again and
        /// measures it down again.
        noinline fn gridAcross(pass: Self, n: usize, parts: GridParts) Error!void {
            const columns = pass.columns;
            const gpa = pass.scratch.gpa;
            const padding = columns.layout[n].padding;
            const start = columns.rect[n].x + padding.left;
            const inner = @max(columns.rect[n].w - padding.left - padding.right, 0);
            _ = try parts.layout.sizeTracks(gpa, .horizontal, parts.template, parts.items, pass.columnSpace(n, inner));
            try parts.layout.arrange(gpa, .horizontal, parts.template, parts.items, inner);
            if (flexible and pass.tables != null) parts.layout.holdItems(.horizontal, parts.template, parts.items, GridSizes{ .pass = pass, .nodes = parts.nodes });
            for (parts.nodes, 0..) |node, index| {
                const rect = parts.layout.itemRect(index);
                columns.rect[node].x = start + rect.x;
                columns.rect[node].w = rect.w;
            }
            for (parts.nodes, parts.items) |node, *item| {
                // The items of a subgrid follow it, each placed by this
                // grid.
                if (item.subgrid != null) continue;
                const last = columns.end[node];
                if (last > node + 1) _ = try pass.measure(.horizontal, node + 1, last, pass.context);
                try pass.arrange(.horizontal, node, last);
                _ = try pass.measure(.vertical, node, last, pass.context);
            }
            try parts.layout.measure(gpa, .vertical, parts.template, parts.items, GridSizes{ .pass = pass, .nodes = parts.nodes });
        }

        /// The least width the grid of element `n` takes inside its padding:
        /// its tracks under a min-content constraint.
        fn gridMinContent(pass: Self, n: usize) Error!f32 {
            const parts = pass.gridParts(n);
            const gpa = pass.scratch.gpa;
            var spaces = pass.gridSpaces(n, null);
            // Its own width has no say in its min-content width, so an
            // automatic repeat counts no track in it (css-grid-2 §7.2.3.2).
            if (pass.columns.layout[n].width == .fixed) spaces[0] = pass.columns.gridSpace(pass.scratch, .horizontal, n, null);
            if (parts.template.lanes != null) parts.layout.stack.restart();
            _ = try parts.layout.place(gpa, parts.template, parts.items, spaces);
            const sizes: GridSizes = .{ .pass = pass, .nodes = parts.nodes };
            try parts.layout.measure(gpa, .horizontal, parts.template, parts.items, sizes);
            return parts.layout.sizeTracks(gpa, .horizontal, parts.template, parts.items, .min_content);
        }

        /// Sizes the tracks of the grid of element `n` along `axis` in its
        /// content box, which starts at `start` and is `inner` long, and
        /// places its items, those of its subgrids among them.
        fn gridArrange(pass: Self, comptime axis: Axis, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            const parts = pass.gridParts(n);
            const gpa = pass.scratch.gpa;
            const sizes: GridSizes = .{ .pass = pass, .nodes = parts.nodes };
            if (axis == .horizontal) {
                // An auto-fill repeat counts its tracks in the width it has.
                if (try parts.layout.place(gpa, parts.template, parts.items, pass.gridSpaces(n, inner)))
                    try parts.layout.measure(gpa, .horizontal, parts.template, parts.items, sizes);
            } else if (parts.template.hasAutoRepeat(.vertical)) {
                @branchHint(.unlikely);
                try pass.recountRows(n, parts, inner);
            }
            const space = if (axis == .vertical) pass.rowSpace(n, parts.layout, inner) else pass.columnSpace(n, inner);
            _ = try parts.layout.sizeTracks(gpa, gridAxis(axis), parts.template, parts.items, space);
            if (axis == .vertical and parts.layout.stack.is_recounted) {
                @branchHint(.unlikely);
                try pass.restackLanes(n, parts, space, inner);
            }
            if (axis == .horizontal and parts.layout.stack.axis == .vertical) {
                @branchHint(.unlikely);
                const x = columns.rect[n].x;
                parts.layout.stack.rest = x - @floor(x * pass.scale + 0.5) * (1 / pass.scale);
            }
            try parts.layout.arrange(gpa, gridAxis(axis), parts.template, parts.items, inner);
            if (flexible and pass.tables != null) {
                @branchHint(.unlikely);
                parts.layout.holdItems(gridAxis(axis), parts.template, parts.items, sizes);
            }
            for (parts.nodes, 0..) |node, index| {
                const rect = parts.layout.itemRect(index);
                const target = &columns.rect[node];
                switch (axis) {
                    .horizontal => {
                        target.x = start + rect.x;
                        target.w = rect.w;
                    },
                    .vertical => {
                        target.y = start + rect.y;
                        target.h = rect.h;
                    },
                }
            }
            if (flexible and axis == .horizontal and pass.has_shares) {
                @branchHint(.unlikely);
                pass.resolveGridPadding(n, parts, start);
            }
            if (flexible and axis == .vertical and pass.scratch.has_block_entries) {
                @branchHint(.unlikely);
                pass.markAreas(parts);
            }
            if (pass.scratch.grid_areas.is_asked or pass.scratch.grid_edges.is_asked) {
                @branchHint(.unlikely);
                pass.markAreasOut(gridAxis(axis), n, parts);
                if (axis == .vertical) {
                    css_grid_area.noteSizes(&pass.scratch.grid_areas, parts.nodes, parts.layout);
                    pass.markEdges(n, parts);
                    if (pass.scratch.gaps != null) try noteGridGaps(pass.scratch, columns, n, parts.layout, parts.items, parts.nodes);
                }
            }
        }

        /// The space for the columns of the grid of element `n` in its content
        /// box, `inner` wide, which its content gives a root of width `fit`.
        inline fn columnSpace(pass: *const Self, n: usize, inner: f32) css_grid.Space {
            var space: css_grid.Space = .definite(inner);
            if (n == 0) space.is_open = pass.columns.layout[0].width == .fit;
            return space;
        }

        /// The space for the rows of the grid of element `n`, which `layout`
        /// lays out, in its content box, `inner` high.
        inline fn rowSpace(pass: *const Self, n: usize, layout: *const css_grid.Layout, inner: f32) css_grid.Space {
            const columns = pass.columns;
            var space: css_grid.Space = .definite(inner);
            if (columns.rareLayoutOf(n).max_height != .auto)
                space.is_cut = columns.layout[n].height == .fit and !columns.isDefinite(pass.scratch, n);
            if (layout.stack.has_share or layout.sharers[1].items.len != 0) {
                @branchHint(.unlikely);
                space.is_open = !columns.isDefinite(pass.scratch, n);
            }
            return space;
        }

        /// Notes what the lines in the gaps of flex container `n` need as the
        /// pass along `axis` reaches it. Returns whether it placed the items as
        /// well, which it does along the direction, where the gaps between
        /// them are exact only until `arrange` reaches the items.
        noinline fn arrangeNoted(pass: *const Self, comptime axis: Axis, n: usize, start: f32, inner: f32) Error!bool {
            const columns = pass.columns;
            if (!pass.hasFlexGaps(n)) return false;
            const is_wrapped = columns.rareLayoutOf(n).wrap != .nowrap;
            if (columns.layout[n].direction != axis.direction()) {
                if (is_wrapped and axis == .vertical) try pass.noteLines(axis, n, inner, pass.marginBasis(axis, n, inner));
                return false;
            }
            // `alignColumns` notes both.
            if (is_wrapped and axis == .vertical) return false;
            try pass.flexMain(axis, n, start, inner);
            try pass.noteItems(axis, n, start, inner);
            return true;
        }

        /// Whether `n` is a flex container that has a line in its gaps.
        fn hasFlexGaps(pass: *const Self, n: usize) bool {
            const columns = pass.columns;
            const own = columns.rareLayoutOf(n);
            return columns.lengthsOf(own).gap_rules != null and !columns.isBlock(n) and (!gridded or columns.gridOf(n) == null);
        }

        /// Notes the lines of column `n`, which wraps, and the gaps between
        /// their items, while each item has its line in its position across.
        noinline fn noteColumnLines(pass: *const Self, n: usize, inner: f32) Error!void {
            if (!pass.hasFlexGaps(n)) return;
            const rect = &pass.columns.rect[n];
            const padding = pass.columns.layout[n].padding;
            try pass.noteItems(.vertical, n, rect.y + padding.top, @max(rect.h - padding.top - padding.bottom, 0));
            try pass.noteLines(.horizontal, n, inner, inner);
        }

        /// Notes the lines of `n`, which wraps in a content box `inner` across,
        /// where `alignLines` puts them.
        fn noteLines(pass: *const Self, comptime axis: Axis, n: usize, inner: f32, basis: ?f32) Error!void {
            const own = pass.columns.rareLayoutOf(n);
            const mirror = isCrossMirrored(axis, own);
            const lines = pass.linesAcross(axis, n, inner, basis, mirror);
            try pass.scratch.gaps.?.startLines(pass.scratch.gpa, own.lengths);
            var at = lines.start;
            var items: Items = .init(pass.columns, n);
            while (pass.nextLine(axis, n, &items, basis, inner, mirror)) |line| {
                const size = line.total() + lines.stretch;
                try pass.scratch.gaps.?.noteLine(pass.scratch.gpa, own.lengths, at, size, line.count, if (own.wrap.isReversed()) inner else null);
                at += size + lines.between;
            }
        }

        /// Notes the gaps between the items of each line of `n`, which
        /// `flexMain` placed in a content box that starts at `start` and is
        /// `inner` long along `axis`.
        fn noteItems(pass: *const Self, comptime axis: Axis, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            const own = columns.rareLayoutOf(n);
            const gap = pass.mainGap(n, inner);
            const basis = pass.marginBasis(axis, n, inner);
            const is_mirrored = axis == .horizontal and own.is_rtl;
            const gaps = pass.scratch.gaps.?;
            try gaps.startItems(pass.scratch.gpa, own.lengths);
            var items: Items = .init(columns, n);
            while (true) {
                const first = items;
                var count: u32 = 0;
                var size: f32 = 0;
                var autos: f32 = 0;
                var index: f32 = 0;
                while (true) {
                    var probe = items;
                    const c = probe.next() orelse break;
                    if (own.wrap != .nowrap) {
                        const at = (comptime axis.other()).position(&columns.rect[c]).*;
                        if (count == 0) index = at else if (at != index) break;
                    }
                    items = probe;
                    const margin = columns.rareLayoutOf(c).margin;
                    if (axis.marginLeading(margin) == .auto) autos += 1;
                    if (axis.marginTrailing(margin) == .auto) autos += 1;
                    size += axis.extent(&columns.rect[c]).* + pass.margins(axis, c, basis) + if (count == 0) 0 else gap;
                    count += 1;
                }
                if (count == 0) return;
                const auto = if (autos == 0) 0 else @max(inner - size, 0) / autos;
                // Where the item before ends, on the side of the next.
                var last: f32 = undefined;
                var each = first;
                for (0..count) |i| {
                    const c = each.next().?;
                    const flexbox = columns.rareLayoutOf(c);
                    const at = axis.position(&columns.rect[c]).* - start;
                    const before = at - columns.marginOn(flexbox, axis.before(), basis, auto);
                    const after = at + axis.extent(&columns.rect[c]).* + columns.marginOn(flexbox, axis.after(), basis, auto);
                    const edges: [2]f32 = if (is_mirrored) .{ inner - after, inner - before } else .{ before, after };
                    if (i != 0) try gaps.noteItemGap(pass.scratch.gpa, own.lengths, if (own.reverse) .{ edges[1], last } else .{ last, edges[0] });
                    last = if (own.reverse) edges[0] else edges[1];
                }
            }
        }

        /// Notes the tracks of each grid that has a line in its gaps and no item.
        /// The passes place the content only of an element that has some.
        noinline fn noteEmptyGrids(pass: *const Self) Error!void {
            const columns = pass.columns;
            const gpa = pass.scratch.gpa;
            for (columns.grids) |*record| {
                const n = record.node;
                if (record.role != .root or columns.end[n] != n + 1 or columns.lengthsOf(columns.rareLayoutOf(n)).gap_rules == null) continue;
                const parts = pass.gridParts(n);
                const rect = &columns.rect[n];
                const padding = columns.layout[n].padding;
                const w = @max(rect.w - padding.left - padding.right, 0);
                const h = @max(rect.h - padding.top - padding.bottom, 0);
                const sizes: GridSizes = .{ .pass = pass.*, .nodes = parts.nodes };
                if (try parts.layout.place(gpa, parts.template, parts.items, pass.gridSpaces(n, w)))
                    try parts.layout.measure(gpa, .horizontal, parts.template, parts.items, sizes);
                for ([2]css_grid.Axis{ .horizontal, .vertical }, [2]f32{ w, h }, [2]css_grid.Space{ .definite(w), pass.rowSpace(n, parts.layout, h) }) |axis, inner, space| {
                    _ = try parts.layout.sizeTracks(gpa, axis, parts.template, parts.items, space);
                    try parts.layout.arrange(gpa, axis, parts.template, parts.items, inner);
                }
                try noteGridGaps(pass.scratch, columns, n, parts.layout, parts.items, parts.nodes);
            }
        }

        /// Notes the items that give the grid of element `n` and each of its
        /// subgrids their baselines, once its rows are arranged.
        noinline fn markEdges(pass: Self, n: usize, parts: GridParts) void {
            const edges = &pass.scratch.grid_edges;
            if (edges.is_asked) pass.noteLanes(parts, null);
            const own = pass.columns.gridOf(n).?.edges;
            edges.mark(own, parts.layout, parts.template, parts.items, null);
            if (pass.scratch.scrolls() != null and own < edges.edges.items.len) edges.edges.items[own].tracks = scroll_origin.tracksPast(parts.layout);
            for (parts.nodes, parts.items, 0..) |node, *item, index| {
                if (item.subgrid == null) continue;
                if (edges.is_asked) pass.noteLanes(parts, index);
                edges.mark(pass.columns.gridOf(node).?.edges, parts.layout, parts.template, parts.items, index);
            }
        }

        /// Writes where the areas of the boxes out of flow lie in the grid
        /// of element `n` and in its subgrids, once it is arranged along
        /// `axis`.
        noinline fn markAreasOut(pass: Self, axis: css_grid.Axis, n: usize, parts: GridParts) void {
            const areas = pass.scratch.grid_areas.areas.items;
            if (areas.len == 0) return;
            css_grid_area.mark(areas, pass.columns.gridOf(n).?.outs, parts.layout, parts.items, null, axis);
            for (parts.nodes, parts.items, 0..) |node, *item, index| {
                if (item.subgrid == null) continue;
                css_grid_area.mark(areas, pass.columns.gridOf(node).?.outs, parts.layout, parts.items, index, axis);
            }
        }

        /// Marks the items of a grid that their areas size as of a definite
        /// height (css-grid-2 §6.2), on a tape with a block container, which
        /// alone reads the marks.
        fn markAreas(pass: Self, parts: GridParts) void {
            const entries = pass.scratch.block.entries.items;
            for (parts.nodes, parts.items) |node, *item| entries[node].has_definite_height = !item.isContentSized(.vertical, parts.template);
        }

        /// Gives each item of grid `n` whose padding has a share of its
        /// containing block's width that share of its area's width, since a
        /// grid item's containing block is its area (css-grid-2 §5.2, CSS 2.2
        /// §8.4), and sizes and places it there again, as its content and
        /// its padding make it.
        fn resolveGridPadding(pass: Self, n: usize, parts: GridParts, start: f32) void {
            const columns = pass.columns;
            const items = pass.scratch.grid_items.items[columns.gridOf(n).?.first..][0..parts.items.len];
            for (parts.nodes, items, 0..) |node, *item, index| {
                const at = columns.flexbox[node];
                if (at == Tape.RareLayout.none) continue;
                const flexbox = &columns.rare_layouts[at];
                if (!flexbox.has_padding_share) continue;
                const added = columns.lengthsOf(flexbox).paddingIn(parts.layout.areaWidth(index));
                const layout = &columns.layout[node];
                // A grid laid out across again finds its shares in place.
                layout.padding = addEdges(subtractEdges(layout.padding, flexbox.padding_added), added);
                const grown = (added.left + added.right) - (flexbox.padding_added.left + flexbox.padding_added.right);
                flexbox.padding_added = added;
                item.takeSizes(&gridItem(columns, node));
                parts.layout.placeGrown(.horizontal, parts.template, items, index, grown);
                const rect = parts.layout.itemRect(index);
                columns.rect[node].x = start + rect.x;
                columns.rect[node].w = rect.w;
            }
        }

        /// Whether element `n` is a table, whose grid it lays out.
        inline fn isTableBox(pass: anytype, n: usize) bool {
            if (!flexible) return false;
            const tables = pass.tables orelse return false;
            return tables.placeOf(n).role == .table;
        }

        /// What the table of element `n` needs along `axis` inside its
        /// border and padding, which the pass going up adds: across, its
        /// columns at their largest widths, and down, its captions and its
        /// rows at the widths the pass across gave them.
        fn tableContent(pass: Self, comptime axis: Axis, n: usize) Error!f32 {
            const table = pass.tables.?.tableOf(n);
            switch (axis) {
                .horizontal => {
                    try pass.measureCells(table);
                    table.measure();
                    return @max(table.max, table.caption_min - pass.insetsAcross(n));
                },
                .vertical => {
                    try pass.measureRows(table);
                    table.sizeRows();
                    return pass.captionsHeight(table) + table.height;
                },
            }
        }

        fn insetsAcross(pass: Self, n: usize) f32 {
            const padding = pass.columns.layout[n].padding;
            return padding.left + padding.right;
        }

        /// The least width the table of element `n` takes inside its border
        /// and padding, as `minContent` reads it: its columns at their least.
        fn tableMinContent(pass: Self, n: usize) Error!f32 {
            const table = pass.tables.?.tableOf(n);
            try pass.measureCells(table);
            table.measure();
            return @max(table.min, table.caption_min - pass.insetsAcross(n));
        }

        /// The extent of element `i` from `extent`, which its own size
        /// gives it: a table is never narrower than its columns or its
        /// captions at their least, nor shorter than its rows, and its
        /// captions lie outside the height it declares (CSS 2.2 sections 17.4,
        /// 17.5.2 and 17.5.3).
        noinline fn tableExtent(pass: *const Self, comptime axis: Axis, i: usize, extent: f32) f32 {
            if (!pass.isTableBox(i)) return extent;
            const table = pass.tables.?.tableOf(i);
            const used = pass.columns.layout[i].padding;
            return switch (axis) {
                .horizontal => @max(extent, table.leastWidth(used)),
                .vertical => blk: {
                    const captions = pass.captionsHeight(table);
                    const grid = table.height + used.top + used.bottom;
                    break :blk switch (pass.columns.layout[i].height) {
                        .fixed => @max(extent, grid) + captions,
                        .fit, .grow, .percent, .min_content, .max_content, .fit_content => @max(extent, grid + captions),
                    };
                },
            };
        }

        /// Whether table `i` fills the room of a box that shrinks to fit it,
        /// as one of fixed layout whose width is a percentage does in every
        /// browser.
        fn isEndlessTable(pass: Self, i: usize) bool {
            return pass.columns.layout[i].width == .percent and pass.tables.?.tableOf(i).options.layout == .fixed;
        }

        /// Holds a table among blocks to its least width, and gives one with
        /// no width of its own the width that shrinks to fit its columns in
        /// `inner`, never past their largest (CSS 2.2 section 17.5.2).
        noinline fn boundTable(pass: *const Self, c: usize, inner: f32, declared: *block.Declared) void {
            const table = pass.tables.?.tableOf(c);
            const least = table.leastWidth(pass.columns.layout[c].padding);
            declared.least = @max(declared.least, least);
            if (pass.columns.layout[c].width != .fit) return;
            const around = (declared.margin_left orelse 0) + (declared.margin_right orelse 0);
            const most = @max(table.measured_width, table.shared_max + pass.insetsAcross(c));
            declared.width = @max(@min(inner - around, most), least);
        }

        /// Fills in the least and the largest width of each cell of
        /// `table`, from the cell's content. A cell's own width is the most it
        /// takes where its content needs less, as css-tables-3
        /// §computing-cell-measures has it.
        fn measureCells(pass: Self, table: *css_table.Table) Error!void {
            table.caption_min = 0;
            for (table.captions.items) |caption| {
                table.caption_min = @max(table.caption_min, try pass.minContribution(caption.node));
            }
            for (table.cells.items) |*cell| {
                const c = cell.node;
                // A `calc()` whose length is negative takes nothing from
                // the content where its percentage counts as none.
                const insets = pass.columns.layout[c].padding;
                const lacking = @min(insets.left, 0) + @min(insets.right, 0);
                // A maximum bounds the least too, as css-sizing-3
                // §intrinsic-contribution has it, down to the cell's padding.
                const largest = @max(cell.max_width, cell.used.left + cell.used.right);
                const least = @max(@min(try pass.heldContent(c) - lacking, largest), cell.min_width);
                const most = @min(try pass.contentOf(.horizontal, c) - lacking, largest);
                cell.min = least;
                switch (cell.width) {
                    .fixed => |width| cell.max = @max(least, width),
                    .auto, .percent => cell.max = @max(least, most),
                }
            }
        }

        /// The least width that caption `c` takes with its margins: its own
        /// where it declares one, and otherwise its content's.
        fn minContribution(pass: Self, c: usize) Error!f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const own = switch (columns.layout[c].width) {
                .fixed => |length| length + pass.extraAcross(c),
                .max_content => columns.rect[c].w,
                .fit, .grow, .percent, .min_content, .fit_content => try pass.heldContent(c),
            };
            return columns.clampLimits(.horizontal, flexbox, pass.paddingAcross(c), null, own) + pass.margins(.horizontal, c, null);
        }

        /// Fills in the height of each cell's content at the width the pass
        /// across gave it, and how far its first baseline is below its top.
        fn measureRows(pass: Self, table: *css_table.Table) Error!void {
            const columns = pass.columns;
            for (table.cells.items) |*cell| {
                const c = cell.node;
                cell.content = try pass.contentOf(.vertical, c);
                cell.ascent = if (columns.end[c] > c + 1) pass.cellAscent(c, cell.content) else null;
            }
        }

        /// How far below the top edge of table cell `c` its baseline lies:
        /// that of its first line box, or the bottom of its content edge
        /// where it has none, as CSS 2.2 section 17.5.3 says. `content` is
        /// the height of its content and its padding.
        fn cellAscent(pass: Self, c: usize, content: f32) f32 {
            const columns = pass.columns;
            const none = content - columns.layout[c].padding.bottom;
            if (pass.hasNoBaseline(c)) return none;
            if (!columns.isBlock(c)) return pass.ascentOf(c);
            return pass.innerBaseline(c, true) orelse none;
        }

        /// How far below the top edge of the wrapper box of table `n` its
        /// first or its last baseline lies, which is that of its first or its
        /// last row (css-align-3 §9.1), or null where it has none.
        fn tableBaseline(pass: *const Self, n: usize, is_first: bool) ?f32 {
            const table = pass.tables.?.tableOf(n);
            const found = table.baseline(is_first) orelse return null;
            var above: f32 = 0;
            for (table.captions.items) |caption| {
                if (caption.side == .top) above += pass.columns.rect[caption.node].h + pass.margins(.vertical, caption.node, null);
            }
            return above + pass.columns.layout[n].padding.top + found;
        }

        /// The height the captions of `table` take, with their margins.
        fn captionsHeight(pass: Self, table: *const css_table.Table) f32 {
            var height: f32 = 0;
            for (table.captions.items) |caption| height += pass.columns.rect[caption.node].h + pass.margins(.vertical, caption.node, null);
            return height;
        }

        /// Places what element `n` holds as a part of a table along `axis`,
        /// and returns whether it did: a table's parts, a cell's content, and
        /// a caption's. A row, a group and a column hold nothing the table
        /// does not place.
        fn tablePartArrange(pass: *const Self, comptime axis: Axis, n: usize, start: f32, inner: f32) Error!bool {
            switch (pass.tables.?.placeOf(n).role) {
                .none, .block => return false,
                .table => try pass.tableArrange(axis, n),
                .cell => try pass.cellArrange(axis, n),
                .caption => try pass.blockArrange(axis, n, start, inner),
                .row, .row_group, .column, .column_group => {},
            }
            return true;
        }

        /// Sizes the columns or the rows of the table of element `n`, whose
        /// edge its parent has placed, and places its captions, groups,
        /// rows, columns and cells. Down the page, the edge `n` was given
        /// is that of the table wrapper box, and `n` keeps the table box
        /// alone, under its top captions and over its bottom ones (CSS 2.2
        /// section 17.4).
        fn tableArrange(pass: Self, comptime axis: Axis, n: usize) Error!void {
            const columns = pass.columns;
            const table = pass.tables.?.tableOf(n);
            const rect = &columns.rect[n];
            const insets = columns.layout[n].padding;
            switch (axis) {
                .horizontal => {
                    const left = rect.x + insets.left;
                    table.sizeColumns(@max(rect.w - insets.left - insets.right, 0));
                    for (table.captions.items) |caption| {
                        const used = block.widths(rect.w, try pass.declaredAcross(caption.node, rect.w, false));
                        columns.rect[caption.node].x = rect.x + used.margin_left;
                        columns.rect[caption.node].w = used.width;
                    }
                    for (table.cells.items, 0..) |cell, i| {
                        columns.rect[cell.node].x = left + table.cellLeft(i);
                        columns.rect[cell.node].w = table.cellWidth(i);
                    }
                    if (table.options.is_collapsed) pass.keepCellContents(table);
                    pass.placeTableParts(.horizontal, table, left, 0);
                },
                .vertical => {
                    var top = rect.y;
                    var below: f32 = 0;
                    for (table.captions.items) |caption| {
                        const height = columns.rect[caption.node].h + pass.margins(.vertical, caption.node, null);
                        if (caption.side == .top) {
                            columns.rect[caption.node].y = top + columns.marginOn(columns.rareLayoutOf(caption.node), .top, null, 0);
                            top += height;
                        } else below += height;
                    }
                    const box_height = @max(rect.h - (top - rect.y) - below, 0);
                    var bottom = top + box_height;
                    for (table.captions.items) |caption| {
                        if (caption.side != .bottom) continue;
                        columns.rect[caption.node].y = bottom + columns.marginOn(columns.rareLayoutOf(caption.node), .top, null, 0);
                        bottom += columns.rect[caption.node].h + pass.margins(.vertical, caption.node, null);
                    }
                    const content_top = top + insets.top;
                    table.is_height_definite = columns.layout[n].height == .fixed or pass.isDefiniteLate(n);
                    table.stretchRows(box_height - insets.top - insets.bottom);
                    for (table.cells.items, 0..) |cell, i| {
                        columns.rect[cell.node].y = content_top + table.cellTop(i);
                        columns.rect[cell.node].h = table.cellHeight(i);
                    }
                    pass.placeTableParts(.vertical, table, 0, content_top);
                    if (comptime leaf_callback.isNested(Context)) {
                        if (n == 0) pass.scratch.root_captions = .{ top - rect.y, below };
                    }
                    rect.y = top;
                    rect.h = box_height;
                },
            }
        }

        /// Gives the content of each cell of `table` the place across that it had
        /// before the lines of its columns moved to device pixels, so that a text that
        /// fits its column stays on one line and is centered where it was. The padding
        /// makes up for the difference, which the record of the cell notes.
        fn keepCellContents(pass: *const Self, table: *css_table.Table) void {
            const columns = pass.columns;
            for (table.cells.items, 0..) |*cell, i| {
                const moved = table.movedBy(i);
                // A table laid out across again finds what it added last.
                const added: geometry.Edges = .{ .left = cell.moved.left - moved.left, .right = moved.right - cell.moved.right };
                if (added.left == 0 and added.right == 0) continue;
                cell.moved = moved;
                const layout = &columns.layout[cell.node];
                layout.padding = addEdges(layout.padding, added);
                const record = &columns.rare_layouts[columns.flexbox[cell.node]];
                record.padding_added = addEdges(record.padding_added, added);
            }
        }

        /// Places the rows, groups of rows, columns and groups of columns of
        /// `table` along `axis`, from the corner of its content box at
        /// `left` and `top`.
        fn placeTableParts(pass: Self, comptime axis: Axis, table: *const css_table.Table, left: f32, top: f32) void {
            const columns = pass.columns;
            const Place = struct {
                fn set(target: *geometry.Rect, from: geometry.Rect, x: f32, y: f32) void {
                    switch (axis) {
                        .horizontal => {
                            target.x = x + from.x;
                            target.w = from.w;
                        },
                        .vertical => {
                            target.y = y + from.y;
                            target.h = from.h;
                        },
                    }
                }
            };
            for (table.rows.items, 0..) |row, r| {
                if (row.node != css_table.none) Place.set(&columns.rect[row.node], table.rowRect(r), left, top);
            }
            for (table.row_groups.items, 0..) |group, g| {
                if (group.node != css_table.none) Place.set(&columns.rect[group.node], table.rowGroupRect(g), left, top);
            }
            for (table.column_groups.items) |group| Place.set(&columns.rect[group.node], table.columnsRect(group.first, group.count), left, top);
            var c: usize = 0;
            const all = table.columns.items;
            while (c < all.len) {
                const node = all[c].node;
                var count: usize = 1;
                while (c + count < all.len and all[c + count].node == node and node != css_table.none) count += 1;
                if (node != css_table.none) Place.set(&columns.rect[node], table.columnsRect(c, count), left, top);
                c += count;
            }
        }

        /// Places the children of cell `n` as blocks in its content box, and
        /// down the page where its `vertical_align` puts them in its
        /// rows (CSS 2.2 section 17.5.3). A child whose height is a percent
        /// takes it of the height the rows gave the cell, where the cell, a
        /// row of its or the table declares one (css-tables-3
        /// §computing-the-table-height).
        fn cellArrange(pass: Self, comptime axis: Axis, n: usize) Error!void {
            const tables = pass.tables.?;
            const at = tables.placeOf(n);
            const table = &tables.tables.items[at.table];
            const insets = pass.columns.layout[n].padding;
            const rect = pass.columns.rect[n];
            switch (axis) {
                .horizontal => try pass.blockArrange(.horizontal, n, rect.x + insets.left, @max(rect.w - insets.left - insets.right, 0)),
                .vertical => {
                    const height = @max(rect.h - insets.top - insets.bottom, 0);
                    const is_definite = table.isDefiniteCell(at.index);
                    if (is_definite and pass.hasShares(n)) {
                        try pass.resolvePercentHeights(n, height);
                        table.cells.items[at.index].content = pass.stackHeight(n) + insets.top + insets.bottom;
                    }
                    const shift = table.cellShift(at.index);
                    try pass.blockArrange(.vertical, n, rect.y + insets.top + shift, @max(height - shift, 0));
                    // `lateHeight` reads it for what the lines of the cell hold.
                    pass.scratch.block.entries.items[n].has_definite_height = is_definite;
                },
            }
        }

        /// Whether the height of a child of block container `n` is a percent.
        fn hasShares(pass: Self, n: usize) bool {
            const columns = pass.columns;
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                if (columns.layout[c].height == .percent) return true;
            }
            return false;
        }

        /// The hypothetical main size of child `c`, which `prepare` left
        /// ready: its base size between its limits.
        fn hypothetical(pass: Self, comptime axis: Axis, c: usize, inner: f32) f32 {
            const rect = &pass.columns.rect[c];
            return atLeast(atMost(axis.position(rect).*, pass.mainMaximum(axis, c, inner)), axis.extent(rect).*);
        }

        fn mainMaximum(pass: Self, comptime axis: Axis, c: usize, inner: f32) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            if (axis.maximum(flexbox) == .auto) return std.math.inf(f32);
            const padding = columns.layout[c].padding;
            const extra = boxExtra(flexbox, axis.leading(padding) + axis.trailing(padding));
            return resolvedLimit(axis.names().maximum, flexbox, columns.lengthsOf(flexbox), extra, inner, std.math.inf(f32));
        }

        /// `resolve` for a line with an item whose maximum is a size of content,
        /// which reads what `prepare` measured of it, or in a row with one that
        /// `is_held`, which it lowers with `loosen`. Out of line, so that the
        /// lines without one pay nothing for it.
        noinline fn resolveRare(pass: *const Self, comptime axis: Axis, first: Items, count: u32, used: f32, gap: f32, inner: f32, basis: ?f32, is_held: bool) Error!Taken {
            return pass.resolve(axis, true, first, count, used, gap, inner, basis, is_held);
        }

        /// Gives each picture among the items of column `n` that `isFitted` the
        /// width that goes with the height `resolve` left in its position, which
        /// is definite then (css-flexbox-1 §9.4 step 7), and puts it again across
        /// the content box of `n`, `inner` wide.
        noinline fn fitPictures(pass: *const Self, n: usize, inner: f32) void {
            const columns = pass.columns;
            var items: Items = .init(columns, n);
            while (items.next()) |c| {
                if (!columns.isFitted(n, c)) continue;
                const flexbox = columns.rareLayoutOf(c);
                const margin = &flexbox.margin;
                const has_auto = margin.left == .auto or margin.right == .auto;
                const rect = &columns.rect[c];
                const width = columns.clampLimits(.horizontal, flexbox, pass.paddingAcross(c), inner, columns.widthOfRatio(c, rect.y));
                if (@abs(width - rect.w) * pass.scale < 1) continue;
                const before = columns.marginOn(flexbox, .left, inner, 0);
                const free = inner - width - before - columns.marginOn(flexbox, .right, inner, 0);
                const own = columns.rareLayoutOf(n);
                const offset = if (!has_auto)
                    crossOffset(.horizontal, columns.alignOf(n, c), own, flexbox, free)
                else if (margin.left == .auto)
                    @max(if (margin.right == .auto) free / 2 else free, 0)
                else
                    0;
                const at = before + offset;
                const start = columns.rect[n].x + columns.layout[n].padding.left;
                rect.x = start + if (isCrossMirrored(.horizontal, own)) inner - at - width else at;
                rect.w = width;
                snap(.horizontal, rect, pass.scale, 1 / pass.scale, 0.5);
            }
        }

        /// Lowers the least width of item `c` of a row, which `prepare` left
        /// in its extent, to its automatic minimum with the slots in it asked
        /// for theirs. One that declares a minimum keeps it.
        noinline fn loosen(pass: *const Self, c: usize, inner: f32, basis: ?f32) Error!void {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            const rect = &columns.rect[c];
            const held = rect.w;
            if (flexbox.min_width != .auto or !(held > 0)) return;
            if (columns.layout[c].width == .grow and flexbox.flex.basis == .auto) {
                if (pass.factor(.horizontal, c, true) == 0) return;
                rect.w = @min(held, try pass.growingMinimum(c), pass.mainMaximum(.horizontal, c, inner));
            } else {
                const was_asking = pass.scratch.asks_slots;
                pass.scratch.asks_slots = true;
                defer pass.scratch.asks_slots = was_asking;
                rect.w = try pass.contentMinimum(.horizontal, c, inner, held);
                if (flexbox.aspect_ratio > 0) try pass.prepareRatio(.horizontal, c, inner, basis);
                rect.w = @min(rect.w, held);
            }
            rect.w = pass.tableExtent(.horizontal, c, rect.w);
        }

        /// Whether the least width of item `c` of a row is more than its base
        /// size.
        fn isRaised(pass: Self, c: usize) bool {
            const rect = &pass.columns.rect[c];
            return rect.x < rect.w;
        }

        /// `loosen` for each of `items` that `isRaised`, where they would
        /// take more than one line, since they may still fit once none keeps
        /// more than its automatic minimum. Returns whether they would.
        noinline fn loosenLines(pass: *const Self, items: Items, gap: f32, inner: f32, basis: ?f32) Error!bool {
            var used: f32 = 0;
            var probe = items;
            while (probe.next()) |c| {
                used += pass.hypothetical(.horizontal, c, inner) + pass.margins(.horizontal, c, basis);
                if (used > inner + 1e-3) break;
                used += gap;
            } else return false;
            var each = items;
            while (each.next()) |c| if (pass.isRaised(c)) try pass.loosen(c, inner, basis);
            return true;
        }

        /// Calls `loosen` for the `count` items of a line from `first` where
        /// they take more than the `space` between its gaps, last for those
        /// that fit what the others leave. Returns what the items then take.
        noinline fn loosenLine(pass: *const Self, first: Items, count: u32, space: f32, inner: f32, basis: ?f32) Error!f32 {
            var free = space;
            var weight: f32 = 0;
            var items = first;
            for (0..count) |_| {
                const c = items.next().?;
                free -= pass.margins(.horizontal, c, basis);
                const is_sharing = pass.columns.layout[c].width == .grow or (pass.isRaised(c) and pass.factor(.horizontal, c, true) > 0);
                if (is_sharing) weight += pass.factor(.horizontal, c, true) else free -= pass.lineHypothetical(.horizontal, true, c, inner);
            }
            var unit = if (weight > 0) @max(free, 0) / weight else 0;
            while (true) : (unit = 0) {
                var sum: f32 = 0;
                items = first;
                for (0..count) |_| {
                    const c = items.next().?;
                    if (pass.isRaised(c) and pass.columns.rect[c].w > unit * pass.factor(.horizontal, c, true) + wrap.tolerance) try pass.loosen(c, inner, basis);
                    sum += pass.lineHypothetical(.horizontal, true, c, inner) + pass.margins(.horizontal, c, basis);
                }
                if (sum <= space + wrap.tolerance or unit == 0) return sum;
            }
        }

        /// `hypothetical` in `resolve`, which reads the maxima of sizes of
        /// content where `with_maxima` says.
        inline fn lineHypothetical(pass: Self, comptime axis: Axis, comptime with_maxima: bool, c: usize, inner: f32) f32 {
            if (!with_maxima) return pass.hypothetical(axis, c, inner);
            const rect = &pass.columns.rect[c];
            return @max(@min(axis.position(rect).*, pass.cappedMaximum(axis, c, inner)), axis.extent(rect).*);
        }

        /// `mainMaximum`, or what `holdLateLimits` noted for child `c`.
        fn cappedMaximum(pass: Self, comptime axis: Axis, c: usize, inner: f32) f32 {
            return switch (axis.maximum(pass.columns.rareLayoutOf(c))) {
                .auto, .fixed => pass.mainMaximum(axis, c, inner),
                .percent => pass.notedMaximum(c) orelse pass.mainMaximum(axis, c, inner),
                .min_content, .max_content, .fit_content => pass.notedMaximum(c) orelse std.math.inf(f32),
            };
        }

        /// The largest main size of child `c` as `holdLateLimits` noted it last.
        fn notedMaximum(pass: Self, c: usize) ?f32 {
            const maxima = pass.scratch.content_maxima.items;
            var i = maxima.len;
            while (i > 0) {
                i -= 1;
                if (maxima[i].node == c) return maxima[i].size;
            }
            return null;
        }

        fn factor(pass: Self, comptime axis: Axis, c: usize, is_growing: bool) f32 {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(c);
            if (!is_growing) return pass.shrinkOf(axis, c);
            if (flexbox.flex.grow != 0) return atLeast(flexbox.flex.grow, 0);
            return switch (axis.sizing(&columns.layout[c])) {
                .grow => |weight| @max(weight, 0),
                .fit, .fixed, .percent, .min_content, .max_content, .fit_content => 0,
            };
        }

        /// How much child `c` gives up of the space a line along `axis`
        /// lacks, by weight times its basis: its `flex-shrink`, and 1 for a
        /// child that declares no flexbox field and fits its content across
        /// a row, which shrinks as a plain row's does (`shrinkRow`).
        fn shrinkOf(pass: Self, comptime axis: Axis, c: usize) f32 {
            const columns = pass.columns;
            if (axis == .horizontal and columns.flexbox[c] == Tape.RareLayout.none and columns.layout[c].width == .fit) return 1;
            return atLeast(columns.rareLayoutOf(c).flex.shrink, 0);
        }

        /// What the children of a flex line take of it once `resolve` has sized
        /// them, with their gaps and margins, and how many of those are `auto`.
        const Taken = struct { size: f32, autos: u32 };

        /// Resolves the main sizes of the `count` children of one line from
        /// `first`, as CSS Flexible Box Layout section 9.7 does, and leaves
        /// each in the child's position. While it runs, a child that is
        /// still flexible holds its base size in its position and its least
        /// size in its extent, and a frozen one holds its size in its
        /// position and NaN in its extent. `used` is what the children and
        /// their gaps take before they flex, where none has a maximum that
        /// is a size of content. `is_held` says that a growing item of a row
        /// holds its content as its least width, which costs less than its
        /// automatic minimum and does as well where all have room.
        fn resolve(pass: Self, comptime axis: Axis, comptime is_rare: bool, first: Items, count: u32, used: f32, gap: f32, inner: f32, basis: ?f32, is_held: bool) Error!Taken {
            const columns = pass.columns;
            const gaps = gap * @as(f32, @floatFromInt(count - 1));
            const space = inner - gaps;

            // Step 1: grow when the hypothetical sizes leave room.
            var items = first;
            const is_growing = if (is_rare) growing: {
                var sum: f32 = 0;
                for (0..count) |_| {
                    const c = items.next().?;
                    sum += pass.lineHypothetical(axis, true, c, inner) + pass.margins(axis, c, basis);
                }
                if (axis == .horizontal and is_held and sum >= space) sum = try pass.whole.loosenLine(first, count, space, inner, basis);
                break :growing sum < space;
            } else used < inner;

            // Steps 2 and 3: freeze what does not flex this way. Each walk sums
            // up what the next step and `place` read.
            var initial = space;
            var taken: Taken = .{ .size = gaps, .autos = 0 };
            var factors: f32 = 0;
            var scaled: f32 = 0;
            var unfrozen: u32 = 0;
            items = first;
            for (0..count) |_| {
                const c = items.next().?;
                const rect = &columns.rect[c];
                const base = axis.position(rect).*;
                const target = pass.lineHypothetical(axis, is_rare, c, inner);
                const flex = pass.factor(axis, c, is_growing);
                const margin = pass.margins(axis, c, basis);
                const sides = columns.rareLayoutOf(c).margin;
                if (axis.marginLeading(sides) == .auto) taken.autos += 1;
                if (axis.marginTrailing(sides) == .auto) taken.autos += 1;
                if (flex == 0 or (is_growing and base > target) or (!is_growing and base < target)) {
                    axis.position(rect).* = target;
                    axis.extent(rect).* = std.math.nan(f32);
                    initial -= target;
                    taken.size += target + margin;
                } else {
                    initial -= base;
                    taken.size += base + margin;
                    unfrozen += 1;
                    factors += flex;
                    if (!is_growing) scaled += flex * base;
                }
                initial -= margin;
            }

            // Step 4: share the free space until nothing is flexible.
            while (unfrozen != 0) {
                var free = inner - taken.size;
                if (factors < 1 and @abs(initial * factors) < @abs(free)) free = initial * factors;

                var violation: f32 = 0;
                items = first;
                for (0..count) |_| {
                    const c = items.next().?;
                    const rect = &columns.rect[c];
                    if (std.math.isNan(axis.extent(rect).*)) continue;
                    const target = pass.share(axis, c, is_growing, free, factors, scaled);
                    if (is_rare and axis == .horizontal and is_held and rect.w > pass.clampMost(axis, true, c, inner, target) + wrap.tolerance) try pass.whole.loosen(c, inner, basis);
                    violation += pass.clampMain(axis, is_rare, c, inner, target) - target;
                }
                const shared_factors = factors;
                const shared_scaled = scaled;
                taken.size = gaps;
                factors = 0;
                scaled = 0;
                unfrozen = 0;
                items = first;
                for (0..count) |_| {
                    const c = items.next().?;
                    const rect = &columns.rect[c];
                    if (!std.math.isNan(axis.extent(rect).*)) {
                        const target = pass.share(axis, c, is_growing, free, shared_factors, shared_scaled);
                        const clamped = pass.clampMain(axis, is_rare, c, inner, target);
                        if (violation == 0 or (violation > 0 and clamped > target) or (violation < 0 and clamped < target)) {
                            axis.position(rect).* = clamped;
                            axis.extent(rect).* = std.math.nan(f32);
                        } else {
                            const flex = pass.factor(axis, c, is_growing);
                            unfrozen += 1;
                            factors += flex;
                            if (!is_growing) scaled += flex * axis.position(rect).*;
                        }
                    }
                    taken.size += axis.position(rect).* + pass.margins(axis, c, basis);
                }
            }
            return taken;
        }

        /// The target main size of flexible child `c` for one round of
        /// section 9.7 step 4.
        fn share(pass: Self, comptime axis: Axis, c: usize, is_growing: bool, free: f32, factors: f32, scaled: f32) f32 {
            const base = axis.position(&pass.columns.rect[c]).*;
            if (is_growing) {
                return if (factors > 0) base + free * pass.factor(axis, c, true) / factors else base;
            }
            return if (scaled > 0) base + free * pass.factor(axis, c, false) * base / scaled else base;
        }

        /// `target` between the least main size of flexible child `c` and its
        /// maximum.
        fn clampMain(pass: Self, comptime axis: Axis, comptime with_maxima: bool, c: usize, inner: f32, target: f32) f32 {
            return @max(pass.clampMost(axis, with_maxima, c, inner, target), axis.extent(&pass.columns.rect[c]).*);
        }

        /// `target`, or the maximum of child `c` where that is smaller.
        fn clampMost(pass: Self, comptime axis: Axis, comptime with_maxima: bool, c: usize, inner: f32, target: f32) f32 {
            return @min(target, if (with_maxima) pass.cappedMaximum(axis, c, inner) else pass.mainMaximum(axis, c, inner));
        }

        /// Places the `count` children of one line from `first`, `gap` apart, along
        /// the direction of `n`, whose sizes `resolve` left in their positions
        /// and which take `taken` of it: auto margins first, then `align_main`, as CSS Flexible Box Layout
        /// section 9.5 does. `reverse` places them from the far end.
        fn place(pass: Self, comptime axis: Axis, n: usize, first: Items, count: u32, taken: Taken, gap: f32, start: f32, inner: f32, basis: ?f32) void {
            const columns = pass.columns;
            const layout = &columns.layout[n];
            const own = columns.rareLayoutOf(n);
            const is_reversed = own.reverse != (axis == .horizontal and own.is_rtl);
            var free = inner - taken.size;
            var auto: f32 = 0;
            if (taken.autos > 0 and free > 0) {
                auto = free / @as(f32, @floatFromInt(taken.autos));
                free = 0;
            }
            const spread = spreadMain(layout.align_main, free, count) orelse
                Spread{ .offset = css_alignment.ofMain(layout.align_main, mainWay(can_turn, axis, own)).offset(free) };
            const between = gap + spread.between;
            var cursor = start + spread.offset;
            var items = first;
            for (0..count) |_| {
                const c = items.next().?;
                const rect = &columns.rect[c];
                const flexbox = columns.rareLayoutOf(c);
                const leading = columns.marginOn(flexbox, axis.before(), basis, auto);
                const trailing = columns.marginOn(flexbox, axis.after(), basis, auto);
                const size = axis.position(rect).*;
                cursor += if (is_reversed) trailing else leading;
                const at = cursor;
                cursor += size + (if (is_reversed) leading else trailing) + between;
                axis.extent(rect).* = size;
                axis.position(rect).* = if (is_reversed) start + start + inner - at - size else at;
            }
        }

        /// Sizes and places the children of `n` across its direction, in a
        /// content box that starts at `start` and is `inner` long, as CSS
        /// Flexible Box Layout section 9.4 sizes lines and section 9.6
        /// aligns them. A column that wraps has no lines yet when its
        /// children are placed across, so they go to the start at their
        /// hypothetical width, and `alignColumns` places them once it has
        /// lines.
        fn flexCross(noalias pass: *const Self, comptime axis: Axis, n: usize, start: f32, inner: f32) Error!void {
            const columns = pass.columns;
            const flexbox = columns.rareLayoutOf(n);
            const basis = pass.marginBasis(axis, n, inner);
            if (flexbox.wrap == .nowrap) {
                var line: LineCross = .{ .count = std.math.maxInt(u32) };
                if (axis == .vertical) {
                    line = .{};
                    var c = n + 1;
                    while (c < columns.end[n]) : (c = columns.end[c]) pass.addToLine(axis, n, c, basis, inner, false, &line);
                }
                try pass.alignLine(axis, n, .init(columns, n), line, start, inner, .{ .start = start, .inner = inner }, basis, axis == .horizontal and flexbox.is_rtl);
                return;
            }
            if (axis == .horizontal) return pass.startColumns(n, start, inner, basis);
            try pass.alignLines(axis, n, start, inner, basis);
        }

        /// Puts the children of column `n`, which wraps, at the start of its
        /// content box, which starts at `start` and is `inner` wide, and
        /// notes for `alignColumns` how wide each is. Out of line, as few
        /// columns wrap.
        noinline fn startColumns(pass: *const Self, n: usize, start: f32, inner: f32, basis: ?f32) Error!void {
            const columns = pass.columns;
            const exact = &pass.scratch.wrapped;
            if (exact.items.len < columns.end.len) try exact.resize(pass.scratch.gpa, columns.end.len);
            exact.items[n].start = start;
            exact.items[n].inner = inner;
            const room = pass.itemRoom(n, inner);
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                const rect = &columns.rect[c];
                // Each item fits the container, whatever its line leaves
                // it (§9.4 step 7).
                const around = pass.margins(.horizontal, c, basis);
                const measured = pass.crossSize(.horizontal, n, c, inner);
                rect.w = if (columns.layout[c].width == .fit_content) try pass.fitAcross(c, inner, around, measured) else try pass.fitColumn(c, room - around, measured, inner);
                rect.x = start + columns.marginOn(columns.rareLayoutOf(c), .left, basis, 0);
                exact.items[c].width = rect.w;
            }
        }

        /// How much of `inner`, the width of the content box of column `n`, an
        /// item may fill: all of it, or its part where the lines share it out
        /// between them (css-flexbox-2 §5.3).
        fn itemRoom(pass: *const Self, n: usize, inner: f32) f32 {
            const columns = pass.columns;
            if (columns.rareLayoutOf(n).wrap == .nowrap) return inner;
            return line_balance.sharedRoom(inner, columns.leastLines(n), pass.lineGap(n, inner));
        }

        /// Sizes and places the lines of `n`, which wraps, across its
        /// direction, and the children in each.
        fn alignLines(pass: Self, comptime axis: Axis, n: usize, start: f32, inner: f32, basis: ?f32) Error!void {
            const mirror = isCrossMirrored(axis, pass.columns.rareLayoutOf(n));
            const lines = pass.linesAcross(axis, n, inner, basis, mirror);
            var cursor = start + lines.start;
            var items: Items = .init(pass.columns, n);
            while (true) {
                const first = items;
                const line = pass.nextLine(axis, n, &items, basis, inner, mirror) orelse break;
                const size = line.total() + lines.stretch;
                try pass.alignLine(axis, n, first, line, cursor, size, .{ .start = start, .inner = inner }, basis, mirror);
                cursor += size + lines.between;
            }
        }

        /// Where the lines of a container that wraps go across it: how far
        /// after the start of its content box the first one starts, what
        /// each takes past its own size, and the space between two.
        const LinesAcross = struct { start: f32 = 0, stretch: f32 = 0, between: f32 = 0 };

        /// The `LinesAcross` of `n`, whose content box is `inner` across, by
        /// its `align_content` (css-flexbox-1 §9.4 step 9 and §9.6).
        fn linesAcross(pass: Self, comptime axis: Axis, n: usize, inner: f32, basis: ?f32, mirror: bool) LinesAcross {
            const flexbox = pass.columns.rareLayoutOf(n);
            var lines: u32 = 0;
            var total: f32 = 0;
            var items: Items = .init(pass.columns, n);
            while (pass.nextLine(axis, n, &items, basis, inner, mirror)) |line| {
                total += line.total();
                lines += 1;
            }
            if (lines == 0) return .{};
            const line_gap = pass.lineGap(n, inner);
            var free = inner - total - line_gap * @as(f32, @floatFromInt(lines - 1));
            var stretch: f32 = 0;
            if (flexbox.align_content == .stretch and free > 0) {
                stretch = free / @as(f32, @floatFromInt(lines));
                free = 0;
            }
            const spread = spreadLines(flexbox.align_content, free, lines, .{ .is_reversed = flexbox.wrap.isReversed() });
            return .{ .start = spread.offset, .stretch = stretch, .between = line_gap + spread.between };
        }

        /// The content box of a container across its direction.
        const Bounds = struct { start: f32, inner: f32 };

        /// Sizes and places the `line.count` children of one line from
        /// `first` across the direction of `n`, in a line that starts at
        /// `line_start` and is `line_size` long: auto margins, then
        /// `align_self` or the parent's `align_cross`. A `mirror` line, as
        /// `isCrossMirrored` says, is placed as if the axis ran the other way.
        fn alignLine(pass: Self, comptime axis: Axis, n: usize, first: Items, line: LineCross, line_start: f32, line_size: f32, bounds: Bounds, basis: ?f32, mirror: bool) Error!void {
            const columns = pass.columns;
            // Few tapes have either, and one test finds both.
            const has_late = pass.scratch.has_content_limit or pass.tables != null;
            var items = first;
            for (0..line.count) |_| {
                const c = items.next() orelse break;
                const rect = &columns.rect[c];
                const layout = &columns.layout[c];
                const flexbox = columns.rareLayoutOf(c);
                const padding = axis.leading(layout.padding) + axis.trailing(layout.padding);
                var alignment = columns.layout[n].align_cross;
                var is_before_auto = false;
                var is_after_auto = false;
                var before: f32 = 0;
                var after: f32 = 0;
                var max_content = pass.crossExtent(axis, n, c, bounds.inner);
                // An item without a record has no margins and no limits,
                // and aligns as `n` says.
                if (columns.flexbox[c] != Tape.RareLayout.none) {
                    alignment = flexbox.align_self.over(alignment);
                    const is_leading_auto = axis.marginLeading(flexbox.margin) == .auto;
                    const is_trailing_auto = axis.marginTrailing(flexbox.margin) == .auto;
                    const leading = columns.marginOn(flexbox, axis.before(), basis, 0);
                    const trailing = columns.marginOn(flexbox, axis.after(), basis, 0);
                    is_before_auto = if (mirror) is_trailing_auto else is_leading_auto;
                    is_after_auto = if (mirror) is_leading_auto else is_trailing_auto;
                    before = if (mirror) trailing else leading;
                    after = if (mirror) leading else trailing;
                    max_content = columns.clampResolved(axis, flexbox, padding, bounds.inner, max_content);
                }
                const has_auto = is_before_auto or is_after_auto;
                const stretched = line_size - before - after;
                // Across a column, an item wider than the room takes no
                // more of it than its min-content needs (css-flexbox-1
                // §9.4, css-sizing-3 §5.1), so that a text inside wraps.
                const measured = if (axis == .horizontal and max_content > stretched and (alignment != .fill or has_auto or has_late)) try pass.whole.fitColumn(c, stretched, max_content, bounds.inner) else max_content;
                // A child that declares its least size across may stretch
                // below its content, as every child does in CSS.
                const is_floored = alignment == .stretch and axis.minimum(flexbox) == .auto;
                const size = switch (axis.sizing(layout)) {
                    .fixed, .min_content, .max_content => measured,
                    .percent => share: {
                        if (axis == .vertical and pass.isShareDefinite(axis, n)) pass.markDefinite(axis, c);
                        const is_stretched = pass.scratch.has_calculation and flexbox.lengths != Tape.RareLayout.none and isOverStretch(@field(columns.lengthsOf(flexbox).calculations, @tagName(axis.names().size)));
                        if (!has_late and !is_stretched) break :share measured;
                        break :share try pass.whole.sharedAcross(axis, c, padding, bounds.inner, stretched, measured);
                    },
                    // The pass going up measured it at max-content: across
                    // a column it fits the container's content box less
                    // its margins (css-sizing-3 §3.2).
                    .fit_content => if (axis == .horizontal) try pass.whole.fitAcross(c, bounds.inner, before + after, measured) else measured,
                    .grow => if (has_auto)
                        measured
                    else if (has_late) try pass.whole.holdLate(axis, c, padding, bounds.inner, stretched) else columns.clampResolved(axis, flexbox, padding, bounds.inner, stretched),
                    .fit => |fit| if (alignment.isStretch() and !has_auto) stretch: {
                        pass.markDefinite(axis, c);
                        const least = if (is_floored) measured else atLeast(padding, fit.min);
                        const most = atMost(stretched, fit.max);
                        if (has_late) {
                            const held = @max(least, try pass.whole.holdLate(axis, c, padding, bounds.inner, most));
                            break :stretch if (pass.isTableBox(c)) pass.whole.tableExtent(axis, c, held) else held;
                        }
                        break :stretch atLeast(columns.clampResolved(axis, flexbox, padding, bounds.inner, most), least);
                    } else measured,
                };
                const free = line_size - size - before - after;
                var offset: f32 = 0;
                if (has_auto) {
                    if (free > 0) {
                        if (is_before_auto and is_after_auto) {
                            offset = free / 2;
                        } else if (is_before_auto) {
                            offset = free;
                        }
                    }
                } else if (alignment != .start and !alignment.isStretch()) {
                    switch (alignment) {
                        .start, .stretch, .fill => unreachable,
                        .center_unsafe => offset = free / 2,
                        .end_unsafe => offset = free,
                        .center => offset = if (free >= 0) free / 2 else crossOffset(axis, alignment, columns.rareLayoutOf(n), flexbox, free),
                        inline .baseline, .last_baseline => |tag| if (axis == .vertical) {
                            const shared = pass.whole.shareOf(axis, c, tag == .baseline, size, mirror);
                            offset = if (shared.is_at_start) line.ascent - before - shared.reach else line_size - line.last_descent - before - size + shared.reach;
                        } else {
                            offset = pass.whole.edgeOffset(n, first, c, line_start + before, size, free, bounds, mirror);
                        },
                        else => offset = crossOffset(axis, alignment, columns.rareLayoutOf(n), flexbox, free),
                    }
                }
                const at = line_start + before + offset;
                axis.extent(rect).* = size;
                axis.position(rect).* = if (mirror) bounds.start + bounds.start + bounds.inner - at - size else at;
            }
        }

        /// How far item `c` of column `n`, `size` wide, goes across its line
        /// from `start`, with `free` room beside it, for an alignment by
        /// baseline. Those of the line from `first` that share its baseline have
        /// it as far from the edge they align to as one of them needs
        /// (css-flexbox-1 §8.3). Moves the ones before `c` when it is that one.
        /// Out of line, as few columns align so.
        noinline fn edgeOffset(pass: *const Self, n: usize, first: Items, c: usize, start: f32, size: f32, free: f32, bounds: Bounds, mirror: bool) f32 {
            const columns = pass.columns;
            const own = pass.shareOf(.horizontal, c, columns.alignOf(n, c) == .baseline, size, mirror);
            const alone = crossOffset(.horizontal, if (own.is_at_start) .baseline else .last_baseline, columns.rareLayoutOf(n), columns.rareLayoutOf(c), free);
            const wanted = start + alone + if (own.is_at_start) own.reach else size - own.reach;
            var shared = wanted;
            var items = first;
            while (items.next()) |e| {
                if (e == c) break;
                const alignment = columns.alignOf(n, e);
                const margin = columns.rareLayoutOf(e).margin;
                if (!alignment.isBaseline() or margin.left == .auto or margin.right == .auto) continue;
                const rect = &columns.rect[e];
                const other = pass.shareOf(.horizontal, e, alignment == .baseline, rect.w, mirror);
                if (other.is_at_start != own.is_at_start) continue;
                const at = if (mirror) bounds.start + bounds.start + bounds.inner - rect.x - rect.w else rect.x;
                const stands = at + if (own.is_at_start) other.reach else rect.w - other.reach;
                shared = if (own.is_at_start) @max(stands, wanted) else @min(stands, wanted);
                rect.x += if (mirror) stands - shared else shared - stands;
            }
            return alone + shared - wanted;
        }

        /// `value` within the limits of item `c` across a line, those that
        /// are sizes of content among them. `padding` is the padding and
        /// borders of the item, and `basis` what a percent limit is a share
        /// of. Out of line, as few tapes have a limit that is a size of
        /// content.
        noinline fn holdLate(pass: *const Self, comptime axis: Axis, c: usize, padding: f32, basis: f32, value: f32) Error!f32 {
            if (pass.scratch.has_content_limit) return pass.clampContent(axis, c, basis, null, value);
            return pass.columns.clampLimits(axis, pass.columns.rareLayoutOf(c), padding, basis, value);
        }

        /// The size across of item `c`, whose size there is a percent that
        /// came to `measured`, or CSS's `stretch`, for which it takes the
        /// `room` its margins leave of its line (css-sizing-4 §6.1). `padding`
        /// and `basis` are as `holdLate` takes them. Out of line, as few
        /// items have either beside a length.
        noinline fn sharedAcross(pass: *const Self, comptime axis: Axis, c: usize, padding: f32, basis: f32, room: f32, measured: f32) Error!f32 {
            const flexbox = pass.columns.rareLayoutOf(c);
            const calculation = @field(pass.columns.lengthsOf(flexbox).calculations, @tagName(axis.names().size));
            if (!isOverStretch(calculation)) return pass.holdLate(axis, c, padding, basis, measured);
            pass.markDefinite(axis, c);
            return pass.holdLate(axis, c, padding, basis, pass.calculated(axis, axis.names().size, c, basis, room));
        }

        /// Marks item `c` of a flex line as of a definite height where
        /// `axis` runs down: one that its line stretches, or whose height
        /// is a share of the line's (css-flexbox-1 §9.8).
        inline fn markDefinite(pass: anytype, comptime axis: Axis, c: usize) void {
            if (axis == .horizontal) return;
            const entries = pass.scratch.block.entries.items;
            if (c < entries.len) entries[c].has_definite_height = true;
        }

        /// The width of child `c` of a column, which fits its content and
        /// `max_content` is wider than the `room` the column leaves it, as
        /// css-sizing-3 §5.1 fits it: the room, but no less than its
        /// min-content width. A child within the tolerance of the room
        /// keeps its content's width, and its own minimum and maximum,
        /// which are of the column's content box `inner` wide, hold as they
        /// do for any width (CSS 2.2 §10.4). Out of line, as few items
        /// overflow a column.
        noinline fn fitColumn(pass: *const Self, c: usize, room: f32, max_content: f32, inner: f32) Error!f32 {
            const columns = pass.columns;
            // A limit of `fit-content` waited for the room, and any limit of
            // a share for what it is a share of.
            const is_held = pass.scratch.has_content_limit and switch (columns.layout[c].width) {
                .fixed, .percent => true,
                .fit, .grow, .min_content, .max_content, .fit_content => false,
            };
            if (is_held) return pass.clampContent(.horizontal, c, inner, null, max_content);
            if (columns.layout[c].width != .fit) return max_content;
            const fitted = if (columns.rareLayoutOf(c).isCalculated())
                try pass.calculatedFit(c, .{ .px = std.math.inf(f32) }, inner, room)
            else if (max_content <= room + wrap.tolerance)
                return max_content
            else
                @min(max_content, @max(try pass.leastAcross(c), room));
            return columns.clampLimits(.horizontal, columns.rareLayoutOf(c), pass.paddingAcross(c), inner, fitted);
        }

        /// The width of child `c` of a column, whose width is `fit-content` and was
        /// `measured` at max-content going up, in the column's content box `inner`
        /// wide, of which its margins take `around`. Out of line, since inline it
        /// grows the loop of `alignLine`.
        noinline fn fitAcross(pass: *const Self, c: usize, inner: f32, around: f32, measured: f32) Error!f32 {
            const columns = pass.columns;
            const limit = columns.layout[c].width.fit_content;
            if (isFixedLimit(limit)) return measured;
            const flexbox = columns.rareLayoutOf(c);
            const width = try pass.fitContentWidth(c, limit, inner, pass.itemRoom(pass.scratch.parents[c], inner) - around);
            return columns.clampLimits(.horizontal, flexbox, pass.paddingAcross(c), inner, width);
        }

        /// `exact`, where the edge or the width `at` was before it moved to
        /// a device pixel, or `at` where it has since become another.
        fn beforePixel(pass: *const Self, at: f32, exact: f32) f32 {
            return if (@abs(at - exact) * pass.scale < 1) exact else at;
        }

        /// Places the children of column `n`, which wraps, across it, once
        /// the pass down the column has made its lines, and lays each
        /// child's subtree out across again at its new width and place.
        fn alignColumns(pass: Self, n: usize) Error!void {
            const columns = pass.columns;
            const rect = columns.rect[n];
            const layout = &columns.layout[n];
            // The pass across moved every edge to a device pixel since
            // `startColumns` noted where it was.
            const exact = pass.scratch.wrapped.items;
            const start = pass.beforePixel(rect.x + layout.padding.left, exact[n].start);
            const inner = pass.beforePixel(@max(rect.w - layout.padding.left - layout.padding.right, 0), exact[n].inner);
            var c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                columns.rect[c].w = pass.beforePixel(columns.rect[c].w, exact[c].width);
            }
            if (pass.scratch.gaps != null) {
                @branchHint(.unlikely);
                try pass.whole.noteColumnLines(n, inner);
            }
            try pass.alignLines(.horizontal, n, start, inner, inner);
            c = n + 1;
            while (c < columns.end[n]) : (c = columns.end[c]) {
                const last = columns.end[c];
                if (last > c + 1) _ = try pass.measure(.horizontal, c + 1, last, pass.context);
                try pass.arrange(.horizontal, c, last);
                if (last > c + 1) _ = try pass.measure(.vertical, c + 1, last, pass.context);
            }
        }
    };
}

/// Notes the tracks of the grid of element `n`, which `layout` lays out with
/// `items`, the elements at `nodes`, and those of its subgrids, for the lines
/// in their gaps. Out of line, as few grids have any.
noinline fn noteGridGaps(scratch: *Tape.LayoutScratch, columns: Columns, n: usize, layout: *const css_grid.Layout, items: []const css_grid.Item, nodes: []const u32) Allocator.Error!void {
    const gaps = scratch.gaps.?;
    const own = columns.rareLayoutOf(n);
    if (columns.lengthsOf(own).gap_rules != null) try gaps.noteGrid(scratch.gpa, own.lengths, layout, items, null, false);
    for (nodes, items, 0..) |node, *item, index| {
        if (item.subgrid == null) continue;
        const inside = columns.rareLayoutOf(node);
        if (columns.lengthsOf(inside).gap_rules != null) try gaps.noteGrid(scratch.gpa, inside.lengths, layout, items, index, columns.gridOf(node).?.is_turned);
    }
}

/// The axis of `grid` that is `axis`.
fn gridAxis(comptime axis: Axis) css_grid.Axis {
    return switch (axis) {
        .horizontal => .horizontal,
        .vertical => .vertical,
    };
}

/// `run` for a tape that declares a paragraph. A paragraph is a leaf of the
/// passes, which its anchor sizes, so they lay out a copy of the tape that
/// leaves out what is inside each paragraph, and then each element inside
/// goes where the paragraph's lines put it, as `layout/inline.zig` cut
/// them. A tape of which `Tape.hasPositions` holds lays out by `position.run`, whose
/// parts come back here through `runInFlow`.
///
/// Before the passes, each view mounted inside a paragraph is asked for the
/// size of its content, which is the size it takes on its line, and each
/// float and atomic inline among a paragraph's runs is laid out on its own.
fn runParagraphs(
    comptime positioned: bool,
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    if (positioned) try forgetLast(tape);
    try prepareCorners(Error, tape, context);
    if (positioned and tape.hasPositions()) return css_position.run(Error, tape, space, context, leafSize);
    const paragraphs = tape.paragraphScratch().?;
    try gatherParagraphs(paragraphs, tape);
    const nodes = tape.nodes.slice();
    if (nodes.len == 0) return .{};
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        kept.box_width = std.math.nan(f32);
        try kept.sizes.resize(paragraphs.gpa, ends[found.node] - found.node - 1);
        @memset(kept.sizes.items, .{});
        for (kinds[found.node + 1 .. ends[found.node]], found.node + 1..) |kind, n| {
            if (kind != .slot) continue;
            kept.sizes.items[n - found.node - 1] = try leafSize(context, @fromBackingInt(@intCast(n)), null);
        }
    }
    // The parts share the layout scratch of the tape, which the passes use,
    // so they lay out before the passes.
    const has_parts = paragraphs.has_blocks or hasPartRecord(tape.rare_layouts.items);
    if (has_parts) {
        try sizeFloats(Error, paragraphs, tape, space.scale, context, leafSize);
    } else {
        forgetFloats(paragraphs);
    }

    const copy = &paragraphs.copy;
    const Outer = leaf_callback.Outer(Error, @TypeOf(context), leafSize);
    const own: ParagraphLeaf(Error, Outer) = .{ .context = Outer.hold(&context), .nodes = paragraphs.copy_nodes.items, .kinds = kinds, .keys = nodes.items(.key), .payloads = copy.nodes.items(.payload), .scratch = tape.layout_scratch.?, .copy = copy, .has_parts = has_parts };
    const leaf = leaf_callback.plain(&own);
    const Leaf = @TypeOf(leaf);
    copy.layout_scratch = tape.layout_scratch;
    defer copy.layout_scratch = null;
    const floats = tape.layout_scratch.?.floats;
    if (floats != null) markUnasked(paragraphs);
    var size = try runCopy(Error, copy, space, leaf, Leaf.size);
    // A paragraph keeps the floats it was laid out around until the walk of
    // its block formatting context asks again, and one that no walk asked
    // is laid out again with none, as the whole copy is, which happens on
    // the frame it leaves the last context with a float.
    if (floats != null and dropUnasked(paragraphs)) size = try runCopy(Error, copy, space, leaf, Leaf.size);
    if (has_parts and try freeParts(Error, paragraphs, tape, space.scale, context, leafSize)) size = try runCopy(Error, copy, space, leaf, Leaf.size);
    // A paragraph asked for its least width the first time answered with the
    // atomic inlines as they were sized.
    if (has_parts and try findExtremes(Error, paragraphs, tape, space.scale, context, leafSize)) size = try runCopy(Error, copy, space, leaf, Leaf.size);
    // A float or an atomic inline sized in another width than its
    // paragraph's is sized again in that width, and the copy laid out again.
    // A height that the first round finds may give the paragraph another width
    // for the second. The widest line that a box shrinks to fit has the parts
    // as wide as they were before that width held them.
    for (0..2) |_| {
        if (!has_parts or !try boundParts(Error, paragraphs, tape, space.scale, context, leafSize)) break;
        size = try runCopy(Error, copy, space, leaf, Leaf.size);
        if (try findExtremes(Error, paragraphs, tape, space.scale, context, leafSize)) size = try runCopy(Error, copy, space, leaf, Leaf.size);
    }
    // A block that other floats stand beside is another height, which moves the
    // blocks after it. A few turns settle them, and the last stands. A height
    // that only layout knows is found from the settled blocks, and moves the
    // floats that are a share of it, so the blocks settle after it again.
    for (0..2) |round| {
        if (paragraphs.has_blocks) for (0..16) |_| {
            if (!try settleBlocks(Error, paragraphs, tape, space.scale, context, leafSize)) break;
            size = try runCopy(Error, copy, space, leaf, Leaf.size);
        };
        if (round != 0 or !has_parts or !try boundLateParts(Error, paragraphs, tape, space.scale, context, leafSize)) break;
        size = try runCopy(Error, copy, space, leaf, Leaf.size);
        if (tape.layout_scratch.?.has_natural_width and try boundParts(Error, paragraphs, tape, space.scale, context, leafSize)) {
            size = try runCopy(Error, copy, space, leaf, Leaf.size);
        }
    }
    // Paint reads which elements are hidden by their place in the tape.
    if (copy.rare_layouts.items.len != 0) {
        for (tape.layout_scratch.?.block.hidden.items) |*hidden| hidden.* = paragraphs.copy_nodes.items[hidden.*];
    }
    const rects = nodes.items(.rect);
    for (paragraphs.copy_nodes.items, copy.nodes.items(.rect)) |n, rect| rects[n] = rect;
    if (tape.layout_scratch.?.has_padding_share) copyPadding(tape, copy, paragraphs.copy_nodes.items);
    try placeParagraphs(Error, paragraphs, tape, space.scale, context, leafSize);
    // The copy leaves out what a paragraph holds, which a part laid out.
    if (has_parts) tape.layout_scratch.?.has_padding_share = hasPaddingShare(tape.rare_layouts.items);
    // The whole tape's layout hides the atomic inlines a clamp cut, once
    // every paragraph has its lines. A part's layout leaves them to it.
    if (positioned and has_parts) {
        const hidden = &tape.layout_scratch.?.block.hidden;
        if (copy.rare_layouts.items.len == 0) hidden.clearRetainingCapacity();
        try paragraphs.hideCutAtomics(tape, tape.layout_scratch.?.gpa, hidden);
    }
    return size;
}

/// Whether layout adds to the padding of an element of `rare_layouts`.
pub fn hasPaddingShare(rare_layouts: []const Tape.RareLayout) bool {
    for (rare_layouts) |*flexbox| {
        if (flexbox.hasAddedPadding()) return true;
    }
    return false;
}

/// Whether a record of `rare_layouts` declares a float or a `display` that
/// makes an atomic inline inside a paragraph, which `sizeFloats` lays out.
fn hasPartRecord(rare_layouts: []const Tape.RareLayout) bool {
    for (rare_layouts) |flexbox| {
        if (flexbox.float != .none or flexbox.display.isAtomicInline()) return true;
    }
    return false;
}

/// Sizes each float that a paragraph of `tape` declares among its runs, as
/// `inline_layout.floatOf` names them, and each atomic inline and block-level
/// box, as `inline_layout.isWhole` names them, before any paragraph is laid
/// out: its elements lay out as a part of their own in a space with no bound,
/// where a width that fits its content is that content (CSS 2.2 sections
/// 10.3.5 and 10.3.9 with no room to bound it), and the paragraph keeps the
/// size of its margin box and the rectangle of each element from that
/// box's corner, for its lines to place it. The size of what is no float is the
/// size of its unit, in `sizes`. It runs before the passes, since the part
/// shares the layout scratch of the tape, which they use, and after the
/// paragraph's `sizes` are emptied.
fn sizeFloats(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!void {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const parents = nodes.items(.parent);
    const payloads = nodes.items(.payload);
    const keys = nodes.items(.key);
    var reset: u32 = std.math.maxInt(u32);
    // The paragraph being sized, and how many of the floats it had when its
    // content was built it has met in order.
    var current: ?*inline_layout.Kept = null;
    var met: usize = 0;
    var met_atomics: usize = 0;
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        kept.is_float_met = false;
        if (kept.held_height == null) continue;
        // The box may take another height than the one the last layout found.
        kept.held_height = null;
        kept.part_height = std.math.inf(f32);
        kept.is_shaped = false;
    }
    var f: usize = 0;
    while (f < tape.rare_layouts.items.len) : (f += 1) {
        const record = tape.rare_layouts.items[f];
        const n = record.node;
        if ((record.float == .none and !record.display.isAtomicInline() and !(paragraphs.has_blocks and block_item.isBlockLevel(record.display))) or n == 0) continue;
        // The paragraph whose lines hold it: the outermost around it with
        // no float and no atomic inline between them. A paragraph inside
        // another with neither between them stays an inline box of it, so
        // the outer one's content holds what the inner one holds, as
        // `buildParagraph` of text/element.zig walks it. A float or an
        // atomic inline that a paragraph's lines hold is a block container
        // of its own, which lays out the paragraphs it holds as a part,
        // and the floats and atomic inlines of their lines with them, so
        // this tape passes over one whose paragraph stands inside another
        // paragraph's float or atomic inline.
        var paragraph: ?u32 = null;
        var at = parents[n];
        var paragraph_node = at;
        var is_past_part = false;
        var is_inside_part = false;
        while (true) : (at = parents[at]) {
            // A box around it that makes no box on this tape, as one out
            // of flow that a paragraph holds does not, lays out what it
            // holds as a tape of its own.
            if (std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, at, orderRareLayout)) |found| {
                if (tape.rare_layouts.items[found].display == .none) {
                    is_inside_part = true;
                    break;
                }
            }
            if (kinds[at] == .box and at + 1 < ends[at] and kinds[at + 1] == .text) {
                if (paragraphs.paragraphOfAnchor(payloads[at + 1])) |p| {
                    if (paragraphs.declared.items[p].key == keys[at]) {
                        if (is_past_part) {
                            is_inside_part = true;
                            break;
                        }
                        paragraph = p;
                        paragraph_node = at;
                    }
                }
            }
            if (at == 0) break;
            if (inline_layout.floatOf(tape, at) != .none or inline_layout.isWholeInPart(tape, at)) {
                // The paragraph around a ruby places the floats of its
                // annotations.
                if (record.float != .none and !is_past_part and ruby.isAnnotation(tape, at)) {
                    paragraph = null;
                    continue;
                }
                if (paragraph == null) break;
                is_past_part = true;
            }
        }
        if (is_inside_part) continue;
        const p = paragraph orelse continue;
        at = paragraph_node;
        const is_float = inline_layout.floatOf(tape, n) != .none;
        if (!is_float and !inline_layout.isWholeInPart(tape, n)) continue;
        const kept = &paragraphs.kept.items[p];
        if (reset != at) {
            if (current) |done| {
                if (met != done.floats.items.len or met_atomics != done.atomics.items.len) done.is_shaped = false;
                done.is_least_asked = false;
            }
            current = kept;
            kept.forgetExtremes();
            kept.is_float_met = true;
            kept.has_height_share = false;
            kept.has_box_share = false;
            if (kept.is_widest_held) freeWidth(kept);
            met = 0;
            met_atomics = 0;
            reset = at;
            const count = ends[at] - at - 1;
            try kept.float_rects.resize(paragraphs.gpa, count);
            try kept.exact_rects.resize(paragraphs.gpa, count);
            // The content was built before any of the new ones had a size.
            if (count > kept.float_extents.items.len) kept.is_shaped = false;
            try kept.float_extents.resize(paragraphs.gpa, count);
            const padding = tape.nodes.items(.layout)[at].padding;
            if (!std.meta.eql(kept.padding, padding)) {
                kept.padding = padding;
                kept.is_shaped = false;
            }
        }
        const offset = n - at;
        // A float or an atomic inline its content does not hold where it
        // stands, or one whose size changed, has the paragraph built again.
        const had = kept.float_extents.items[offset - 1];
        const list = if (is_float) kept.floats.items else kept.atomics.items;
        const counted = if (is_float) &met else &met_atomics;
        if (counted.* >= list.len or list[counted.*] != offset) kept.is_shaped = false;
        counted.* += 1;
        if (record.display == .ruby_text) paragraphs.noteRuby();
        const has_extremes = kept.is_least_asked;
        const extremes = if (has_extremes) try extremesOf(Error, paragraphs, tape, n, at, kept, scale, context, leafSize) else null;
        if (nodes.items(.layout)[n].height == .percent or record.min_height == .percent or record.max_height == .percent) {
            kept.has_height_share = true;
            if (!record.isReplaced()) kept.has_box_share = true;
        }
        if (css_flows.hasRegions(tape.layout_scratch.?) and record.writingMode().isOrthogonal(tape.modeOf(at))) kept.has_height_share = true;
        try sizeFloat(Error, paragraphs, tape, n, at, kept, scale, context, leafSize);
        const extent = kept.float_extents.items[offset - 1];
        if (has_extremes) try kept.noteExtremes(paragraphs.gpa, is_float, extremes orelse .initFill(extent.w));
        // One that is new to the paragraph has cleared the flag above, and
        // has no size to compare.
        if (kept.is_shaped and !std.meta.eql(had, extent)) kept.is_shaped = false;
        if (!is_float and offset - 1 < kept.sizes.items.len) kept.sizes.items[offset - 1] = extent.size();
        if (record.display == .ruby_text and !is_float) ruby.noteLayouts(paragraphs, tape, kept, n, offset);
    }
    if (current) |done| {
        if (met != done.floats.items.len or met_atomics != done.atomics.items.len) done.is_shaped = false;
        done.is_least_asked = false;
    }
    // A paragraph whose floats and atomic inlines the walk met none of has
    // lost them all.
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if ((kept.floats.items.len != 0 or kept.atomics.items.len != 0) and !kept.is_float_met) {
            kept.is_shaped = false;
            // Its content is built with no size for them, and again once they
            // come back with one.
            @memset(kept.float_extents.items, .{});
        }
    }
}

/// Has the parts of the paragraph that `kept` keeps sized in no width, as
/// before layout knew any.
fn freeWidth(kept: *inline_layout.Kept) void {
    kept.is_widest_held = false;
    kept.part_limit = std.math.inf(f32);
}

/// Sizes again, in no width, the parts of each paragraph that the copy's layout
/// asked for its widest line while the width of the last layout held one of
/// them, and returns whether it sized any. The copy lays out again after any,
/// as after `boundParts`, which then holds them to the width it finds.
fn freeParts(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!bool {
    var is_sized = false;
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (!kept.is_widest_held or !kept.is_float_met) continue;
        freeWidth(kept);
        is_sized = true;
        // Those of a share of the width were what the width made it.
        const has_extremes = kept.atomic_extremes.items.len == kept.atomics.items.len;
        try sizeParts(Error, paragraphs, tape, found.node, kept, has_extremes, scale, context, leafSize);
    }
    return is_sized;
}

/// Sizes again each float and atomic inline of each paragraph whose content
/// box the copy's layout gave another width, or another definite height, than
/// the one they were sized in, and returns whether it sized any. The parts
/// share the layout scratch of the tape, so the copy lays out again after any.
fn boundParts(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!bool {
    const columns = tape.layout_scratch.?.columns;
    var is_sized = false;
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (kept.floats.items.len == 0 and kept.atomics.items.len == 0) continue;
        // One in a box out of flow lays out as a part of that box.
        if (!kept.is_float_met) continue;
        var width = kept.exact_width / scale;
        if (!found.is_table_part) if (columns) |cut| {
            width = cut.lineWidth(tape.nodes.items(.key)[found.node], width).?;
        };
        const definite = if (kept.held_height != null) kept.part_height else if (kept.has_height_share) partHeight(paragraphs, tape, found) else null;
        const height = definite orelse std.math.inf(f32);
        if (width == kept.part_limit and height == kept.part_height) continue;
        // A limit of a picture's width that is a share is none while its
        // paragraph's width is found (css-sizing-3 §5.2.1).
        if (height != kept.part_height and tape.layout_scratch.?.has_natural_width) width = std.math.inf(f32);
        const has_extremes = height != kept.part_height and kept.atomic_extremes.items.len == kept.atomics.items.len;
        kept.part_limit = width;
        kept.part_height = height;
        is_sized = true;
        try sizeParts(Error, paragraphs, tape, found.node, kept, has_extremes, scale, context, leafSize);
    }
    return is_sized;
}

/// Sizes again each block-level box of each paragraph that the copy's layout
/// put beside other floats than it was laid out around, and returns whether it
/// sized any. The copy lays out again after any, as after `boundParts`.
fn settleBlocks(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!bool {
    var is_sized = false;
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (!try block_item.gatherBeside(kept, paragraphs.gpa, scale)) continue;
        kept.is_shaped = false;
        is_sized = true;
        for (kept.atomics.items) |offset| {
            if (!kept.beside.isChanged(offset)) continue;
            const n = found.node + offset;
            if (tape.layout_scratch.?.floats) |floats| floats.forgetTextsIn(n, tape.nodes.items(.end)[n]);
            try sizeFloat(Error, paragraphs, tape, n, found.node, kept, scale, context, leafSize);
            kept.sizes.items[offset - 1] = kept.float_extents.items[offset - 1].size();
        }
    }
    return is_sized;
}

/// Sizes each float and atomic inline of the paragraph at element `n` again in
/// `kept.part_limit` and `kept.part_height`, and with `has_extremes` finds the
/// least and the most width that the height gives each atomic inline too.
fn sizeParts(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    n: u32,
    kept: *inline_layout.Kept,
    has_extremes: bool,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!void {
    kept.is_shaped = false;
    for (kept.atomics.items, 0..) |offset, i| {
        const extremes = if (has_extremes) try extremesOf(Error, paragraphs, tape, n + offset, n, kept, scale, context, leafSize) else null;
        try sizeFloat(Error, paragraphs, tape, n + offset, n, kept, scale, context, leafSize);
        const extent = kept.float_extents.items[offset - 1];
        kept.sizes.items[offset - 1] = extent.size();
        if (has_extremes) kept.atomic_extremes.items[i] = extremes orelse .initFill(extent.w);
    }
    const has_least = has_extremes and kept.floats_least != null;
    if (has_least) kept.floats_least = null;
    // After the annotations of a ruby, which may hold some.
    for (kept.floats.items) |offset| {
        const extremes = if (has_least) try extremesOf(Error, paragraphs, tape, n + offset, n, kept, scale, context, leafSize) else null;
        try sizeFloat(Error, paragraphs, tape, n + offset, n, kept, scale, context, leafSize);
        if (has_least) try kept.noteExtremes(paragraphs.gpa, true, extremes orelse .initFill(kept.float_extents.items[offset - 1].w));
    }
}

/// Sizes again the floats and atomic inlines with a percent height of each
/// paragraph whose content box only the copy's layout gives a definite height,
/// as a flex line that stretches it does (css-flexbox-1 §9.8), and returns
/// whether it sized any. Each percent counted as `auto` until then, and the
/// paragraph keeps the height that its lines had with it, so that the copy
/// lays out again with the box as high as it was.
noinline fn boundLateParts(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!bool {
    var is_sized = false;
    // Every height comes first, since a part shares the layout scratch that
    // says which are definite.
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (!kept.is_float_met or !kept.has_height_share) continue;
        if (partHeight(paragraphs, tape, found) != null) continue;
        const height = try lateHeight(paragraphs, tape, blockAround(paragraphs, tape, found)) orelse continue;
        const held = try leafSize(context, @fromBackingInt(found.node + 1), kept.part_limit);
        kept.part_height = height;
        kept.held_height = held.h;
        is_sized = true;
    }
    if (!is_sized) return false;
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (kept.held_height == null) continue;
        // As in `boundParts`, which finds the width after this.
        if (tape.layout_scratch.?.has_natural_width) kept.part_limit = std.math.inf(f32);
        // The height of a cell has no say in the widths of its columns.
        const is_celled = laidOutRecord(tape, blockAround(paragraphs, tape, found)).display == .table_cell;
        const has_extremes = !is_celled and kept.atomic_extremes.items.len == kept.atomics.items.len;
        try sizeParts(Error, paragraphs, tape, found.node, kept, has_extremes, scale, context, leafSize);
    }
    return true;
}

/// The element whose content box holds the lines of paragraph `found`: its
/// own, or for the anonymous box of a line beside a block, its parent.
fn blockAround(paragraphs: *const inline_layout.Scratch, tape: *const Tape, found: inline_layout.Found) u32 {
    const is_anonymous = paragraphs.declared.items[found.paragraph].is_anonymous and found.node != 0;
    return if (is_anonymous) tape.nodes.items(.parent)[found.node] else found.node;
}

/// The height that a percent height of a float or an atomic inline of paragraph
/// `found` is of: that of a table cell, which `cellHeight` gives, or what
/// `definiteHeight` finds. Null where only layout may make one definite, and
/// for a cell with a box that is no picture, whose percent is `auto` until the
/// rows have their heights (css-tables-3 §computing-the-table-height).
fn partHeight(paragraphs: *const inline_layout.Scratch, tape: *const Tape, found: inline_layout.Found) ?f32 {
    const around = blockAround(paragraphs, tape, found);
    const is_late = paragraphs.kept.items[found.paragraph].has_box_share;
    if (!is_late and (around != found.node or found.is_table_part)) if (cellHeight(&tape.nodes.items(.layout)[around], laidOutRecord(tape, around))) |height| return height;
    return if (found.is_table_part) null else definiteHeight(paragraphs, tape, around);
}

/// The height of the content box of element `n` of `tape`, which holds the
/// lines of a paragraph, where the last layout of the copy made it definite,
/// as `isDefiniteLate` has it for a block container and `cellArrange` for a
/// cell, or null.
fn lateHeight(paragraphs: *const inline_layout.Scratch, tape: *const Tape, n: u32) Allocator.Error!?f32 {
    const copy = &paragraphs.copy;
    const scratch = tape.layout_scratch.?;
    const kept = &scratch.block;
    var at = paragraphs.before.items[n];
    const height = copy.nodes.items(.rect)[at].h;
    if (try needsCopy(copy)) {
        // An element's own box is the last one made at it.
        const past = kept.before.items[at + 1];
        if (past == kept.before.items[at]) return null;
        at = past - 1;
    }
    // The passes of rows and columns alone leave the entries of a part's layout.
    const has_entry = copy.rare_layouts.items.len != 0 and scratch.has_block_entries and at < kept.entries.items.len;
    const entry: block.Entry = if (has_entry) kept.entries.items[at] else .{};
    const is_definite = if (laidOutRecord(tape, n).display == .table_cell) entry.has_definite_height else switch (tape.nodes.items(.layout)[n].height) {
        .fixed => true,
        .fit => entry.has_definite_height or isHeldByBasis(tape, n),
        .percent => entry.has_definite_height or isShareOfFixed(tape, n),
        .grow => if (at == 0) entry.has_definite_height else has_entry and !entry.is_in_flow,
        .min_content, .max_content, .fit_content => false,
    };
    if (!is_definite) return null;
    const padding = tape.nodes.items(.layout)[n].padding;
    return @max(height - padding.top - padding.bottom, 0);
}

/// The height of the content box of element `n` of `tape`, which the copy's
/// layout placed, where a percent height inside it is of one (CSS 2.2 §10.5):
/// a fixed height, or a percent of one. Null where its content sets it or has
/// a say in it, for `lateHeight` to find.
fn definiteHeight(paragraphs: *const inline_layout.Scratch, tape: *const Tape, n: u32) ?f32 {
    if (!isShareOfFixed(tape, n) or isRoomShared(tape, n)) return null;
    const copied = paragraphs.before.items[n];
    const padding = paragraphs.copy.nodes.items(.layout)[copied].padding;
    return @max(paragraphs.copy.nodes.items(.rect)[copied].h - padding.top - padding.bottom, 0);
}

/// Whether element `n` is an item of a flex column whose basis is a length,
/// which gives it a definite height.
fn isHeldByBasis(tape: *const Tape, n: u32) bool {
    if (n == 0 or laidOutRecord(tape, n).flex.basis != .fixed) return false;
    const parent = css_position.boxParent(tape, n);
    const display = laidOutRecord(tape, parent).display;
    return (display == .flex or display == .inline_flex) and tape.nodes.items(.layout)[parent].direction == .column and css_baseline.gridOf(tape, parent) == null;
}

/// Whether element `n` declares a height that is fixed, or a percent of one
/// that is.
fn isShareOfFixed(tape: *const Tape, n: u32) bool {
    const layouts = tape.nodes.items(.layout);
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (layouts[at].height != .fixed) : (at = parents[at]) if (layouts[at].height != .percent or at == 0) return false;
    return true;
}

/// Whether an element between element `n`, of which `isShareOfFixed` holds,
/// and the fixed height is in a grid, a flex column or a table cell. What is
/// in such an item may leave it another height than it declares
/// (css-grid-2 §12.5, css-flexbox-1 §4.5, css-tables-3 §3.10).
fn isRoomShared(tape: *const Tape, n: u32) bool {
    const layouts = tape.nodes.items(.layout);
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (at != 0) : (at = parents[at]) {
        const around = parents[at];
        const is_fixed = layouts[at].height == .fixed;
        switch (laidOutRecord(tape, around).display) {
            .flex, .inline_flex => if (layouts[around].direction == .column or (!is_fixed and isGridAt(tape, around))) return true,
            .table_cell => if (!is_fixed) return true,
            else => {},
        }
        if (is_fixed) return false;
    }
    return false;
}

/// Whether element `n` of `tape` lays its children out in a grid.
fn isGridAt(tape: *const Tape, n: u32) bool {
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) orelse return false;
    const grid = &tape.grids.items[found];
    return grid.template != null or grid.subgrid.isAny();
}

/// Gives element `n` of `part`, its root or the one element in it, whose
/// lengths `scratch` holds, the share of `height` that each percent height it
/// declares is, as a length, and a picture whose width is its natural one the
/// width that goes with them.
noinline fn holdPart(part: *Tape, n: u32, scratch: *const Tape.LayoutScratch, height: f32) void {
    const layout = &part.nodes.items(.layout)[n];
    if (part.rare_layouts.items.len <= n or part.rare_layouts.items[n].node != n) {
        const fraction = if (layout.height == .percent) layout.height.percent else return;
        layout.height = .{ .fixed = @max(fraction * height, 0) };
        return;
    }
    const record = &part.rare_layouts.items[n];
    const lengths = if (record.lengths == Tape.RareLayout.none) &no_lengths else &scratch.lengths.items[record.lengths];
    if (lengths.is_width_natural and layout.width == .fixed) _ = holdPicture(layout, record, lengths, height);
    const extra = boxExtra(record, layout.padding.top + layout.padding.bottom);
    if (layout.height == .percent) {
        const share = layout.height.percent * height + addedTo(.vertical, .height, record, lengths, height, extra);
        layout.height = .{ .fixed = @max(share, 0) };
    }
    inline for (.{ .min_height, .max_height }) |which| {
        const limit = &@field(record, @tagName(which));
        if (limit.* == .percent) {
            const share = limit.percent * height + addedTo(.vertical, which, record, lengths, height, extra);
            limit.* = .{ .fixed = @max(share, 0) };
        }
    }
}

/// Has each paragraph of the tape being laid out whose content holds floats
/// or atomic inlines built again, for a tape that declares none any more.
/// A paragraph builds its content from what it notes of its elements,
/// which a float's side is not part of, so a float that goes is told here.
/// Only the paragraphs `gatherParagraphs` found are told: the tape may be a
/// part of another, as a box out of flow or a float is, which holds some
/// of that tape's paragraphs and says nothing of the others.
fn forgetFloats(paragraphs: *inline_layout.Scratch) void {
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (kept.floats.items.len != 0 or kept.atomics.items.len != 0) kept.is_shaped = false;
    }
}

/// Lays out float or atomic inline `n` of the paragraph at element
/// `paragraph` as a part of its own, for `sizeFloats`, in the width that
/// `kept.part_limit` gives the paragraph's content box, and keeps its size
/// and where it put each element.
fn sizeFloat(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    n: u32,
    paragraph: u32,
    kept: *inline_layout.Kept,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!void {
    const is_block = paragraphs.has_blocks and block_item.isInPart(tape, n);
    // What the last frame found beside a block that is none now is stale.
    const beside = if (is_block) kept.beside.of(n - paragraph) else &.{};
    kept.float_extents.items[n - paragraph - 1] = try sizePartIn(Error, paragraphs, tape, n, paragraph, kept, beside, kept.part_limit, scale, context, leafSize);
    const rects = paragraphs.float_part.nodes.items(.rect)[@intFromBool(is_block)..];
    const exacts = paragraphs.float_exact.items[@intFromBool(is_block)..];
    if (tape.layout_scratch.?.apart.has_modes) {
        @memset(exacts, .{});
        // The root of its part stands at the corner of its margin box, and
        // `Kept.placePart` rounds the box's edge once, from where it stands. Its
        // part leaned as every edge along its lines does.
        if (!is_block) rects[0].x = leadingMargin(&paragraphs.float_part, tape.layout_scratch.?, kept.part_limit) - (0.5 - halvesOf(tape.modeOf(paragraph))[0]) / scale;
    }
    const first = n - paragraph - 1;
    for (rects, exacts, kept.float_rects.items[first..][0..rects.len], kept.exact_rects.items[first..][0..rects.len]) |rect, exact, *held, *held_exact| {
        if (std.meta.eql(held.*, rect) and std.meta.eql(held_exact.*, exact)) continue;
        // The box may stand on another baseline now, though it is no larger.
        held.* = rect;
        held_exact.* = exact;
        kept.is_shaped = false;
    }
    if (tape.layout_scratch.?.has_tables) keepCellInsets(kept, &paragraphs.float_part, n - @intFromBool(is_block) - paragraph);
    if (is_block) try block_item.keepPlace(kept, paragraphs.gpa, n - paragraph, &paragraphs.float_part, tape.layout_scratch.?, kept.part_limit, scale);
}

/// Keeps in `kept` what each table cell in `part` takes below its content, half
/// of a collapsed border included, by which a line places the table. `offset` is
/// that of the root of the part from the paragraph.
noinline fn keepCellInsets(kept: *inline_layout.Kept, part: *const Tape, offset: u32) void {
    const layouts = part.nodes.items(.layout);
    for (part.rare_layouts.items) |*record| {
        if (record.display != .table_cell or record.node == 0) continue;
        const inset = layouts[record.node].padding.bottom;
        const held = &kept.float_extents.items[offset + record.node - 1].h;
        if (held.* == inset) continue;
        held.* = inset;
        kept.is_shaped = false;
    }
}

/// The least and the most width that atomic inline or float `n` of a paragraph takes,
/// with a percent of its margins and its padding as 0 (css-sizing-3 §5.2.1), or
/// null for one that no width of the paragraph changes. The texts inside it
/// are left cut for its most, so `sizeFloat` lays it out again.
noinline fn extremesOf(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    n: u32,
    paragraph: u32,
    kept: *const inline_layout.Kept,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!?inline_layout.Extremes {
    const unbounded = std.math.inf(f32);
    const width = &tape.nodes.items(.layout)[n].width;
    const declared = width.*;
    defer width.* = declared;
    if (tape.modeOf(n).isOrthogonal(tape.modeOf(paragraph))) {
        const record = laidOutRecord(tape, n);
        if (record.isReplaced() and (declared == .percent or record.max_width == .percent)) {
            // Along its blocks a picture has one size of content, which no share
            // makes less (css-sizing-3 §2.1).
            if (declared == .percent) width.* = .auto;
            return .initFill((try sizePartIn(Error, paragraphs, tape, n, paragraph, kept, &.{}, unbounded, scale, context, leafSize)).w);
        }
        if (css_flows.hasRegions(tape.layout_scratch.?)) return null;
    }
    // A block-level box fills its paragraph, whatever width it declares.
    // A share of a width not known yet is no size, but of zero in the least
    // width of a picture (css-sizing-3 §5.2.1, §5.2.2).
    var is_zero = false;
    if (!(paragraphs.has_blocks and block_item.isInPart(tape, n))) switch (declared) {
        .fit => {},
        .fixed, .percent => {
            const record = laidOutRecord(tape, n);
            is_zero = record.isReplaced() and (declared == .percent or record.max_width == .percent) and !record.writingMode().isOrthogonal(frameOf(tape.layout_scratch.?));
            if (!is_zero and declared == .fixed) {
                if (record.margin.left != .percent and record.margin.right != .percent and !record.has_padding_share) return null;
                return .initFill((try sizePartIn(Error, paragraphs, tape, n, paragraph, kept, &.{}, unbounded, scale, context, leafSize)).w);
            }
        },
        else => return null,
    };
    var extremes: inline_layout.Extremes = .initUndefined();
    for (std.enums.values(Extreme)) |extreme| {
        width.* = if (declared == .percent and !(is_zero and extreme == .least)) .auto else declared;
        const size = try sizePartIn(Error, paragraphs, tape, n, paragraph, kept, &.{}, extreme.room() orelse unbounded, scale, context, leafSize);
        extremes.set(extreme, size.w);
    }
    return extremes;
}

/// Fills in `Kept.atomic_extremes` and `Kept.floats_least` of each paragraph
/// asked for its least width that does not have them, and returns whether it
/// sized any part. The parts share the layout scratch of the tape, so the copy
/// lays out again after that.
fn findExtremes(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!bool {
    var is_sized = false;
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (!kept.lacksExtremes() or !kept.is_float_met) continue;
        kept.forgetExtremes();
        for ([_][]const u32{ kept.atomics.items, kept.floats.items }, [_]bool{ false, true }) |offsets, is_float| {
            for (offsets) |offset| {
                const n = found.node + offset;
                const own = if (is_float) kept.float_extents.items[offset - 1].w else kept.sizes.items[offset - 1].w;
                const extremes = try extremesOf(Error, paragraphs, tape, n, found.node, kept, scale, context, leafSize);
                try kept.noteExtremes(paragraphs.gpa, is_float, extremes orelse .initFill(own));
                if (extremes == null) continue;
                try sizeFloat(Error, paragraphs, tape, n, found.node, kept, scale, context, leafSize);
                is_sized = true;
            }
        }
    }
    return is_sized;
}

/// Lays out float or atomic inline `n` of a paragraph as a part of its own, in
/// `paragraphs.float_part`, where the content box of the paragraph is `limit`
/// wide, and returns the size of its margin box: a percent width is of
/// `limit`, and a width that fits its content shrinks to fit it, as CSS 2.2
/// sections 10.3.5 and 10.3.9 have it, never below the part's least width. A
/// percent height is of `kept.part_height`, or `auto` where that is infinite.
/// A block-level box is laid out around `floats`, from its corner.
fn sizePartIn(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    n: u32,
    paragraph: u32,
    kept: *const inline_layout.Kept,
    floats: []const css_float.Area,
    limit: f32,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!inline_layout.PartSize {
    const gpa = paragraphs.gpa;
    const nodes = tape.nodes.slice();
    const end = nodes.items(.end)[n];
    const part = &paragraphs.float_part;
    part.nodes.clearRetainingCapacity();
    part.rare_layouts.clearRetainingCapacity();
    part.grids.clearRetainingCapacity();
    // The root of a block-level box's part is the box around it.
    const is_block = paragraphs.has_blocks and block_item.isInPart(tape, n);
    const base = n - @intFromBool(is_block);
    const has_regions = css_flows.hasRegions(tape.layout_scratch.?);
    const mode: style.WritingMode = if (has_regions) tape.modeOf(paragraph) else .horizontal_tb;
    if (is_block) {
        try block_item.open(gpa, part, if (limit > 0 and std.math.isFinite(limit)) limit else null, end - n);
        part.rare_layouts.items[0].marks.lines = .of(mode, false);
    }
    if (is_block and tape.grids.items.len != 0) try block_item.takeJustifyItems(gpa, part, tape, n);
    try part.nodes.ensureTotalCapacity(gpa, end - base);
    var holds_paragraph = false;
    var is_annotation = false;
    var extent: inline_layout.PartSize = .{};
    for (n..end) |at| {
        var element = nodes.get(at);
        element.end -= base;
        element.parent = if (at == n) 0 else element.parent - base;
        if (element.kind == .text and tape.texts.items[element.payload].max_lines == Tape.paragraph_lines) holds_paragraph = true;
        part.nodes.appendAssumeCapacity(element);
    }
    for (tape.rare_layouts.items) |flexbox| {
        if (flexbox.node < n or flexbox.node >= end) continue;
        var record = flexbox;
        record.node -= base;
        // The paragraph's lines place it, and inside the part it is the
        // root, which floats nowhere and whose inside lays out as the
        // block-level box of its `display` does: a float and an inline
        // block start a block formatting context of their own (CSS 2.2
        // section 9.4.1), where their children stack as blocks.
        if (record.node == 0) {
            extent.float = record.float;
            extent.clear = record.clear;
            is_annotation = record.display == .ruby_text and record.float == .none;
            record.float = .none;
            record.display = switch (record.display) {
                .@"inline", .inline_block, .block, .ruby, .ruby_base, .ruby_text, .ruby_base_container, .ruby_text_container => .flow_root,
                .inline_flex => .flex,
                .inline_table => .table,
                else => |display| display,
            };
        }
        try part.rare_layouts.append(gpa, record);
    }
    if (is_annotation) ruby.dropFloats(part, tape, n);
    if (paragraphs.has_blocks) ruby.inlinize(part, tape, base);
    for (tape.grids.items) |grid| {
        if (grid.node < n or grid.node >= end) continue;
        var record = grid;
        record.node -= base;
        try part.grids.append(gpa, record);
    }
    try part.copyDirections(gpa, tape, if (is_block) .{ .under = .{ .root = paragraph, .first = base } } else .{ .first = base });
    try paragraphs.float_exact.resize(gpa, end - base);
    @memset(paragraphs.float_exact.items, .{});
    const Outer = leaf_callback.Outer(Error, @TypeOf(context), leafSize);
    const own: FloatLeaf(Error, Outer) = .{ .context = Outer.hold(&context), .first = base, .exact = paragraphs.float_exact.items, .is_whole = tape.layout_scratch.?.columns_use != .running };
    const leaf = leaf_callback.given(&own);
    const Leaf = @TypeOf(leaf);
    const is_turned = has_regions and tape.modeOf(n).isOrthogonal(mode);
    if (std.math.isFinite(kept.part_height) and !is_turned) holdPart(part, n - base, tape.layout_scratch.?, kept.part_height);
    const flows = if (has_regions) tape.layout_scratch.?.flows.? else undefined;
    const frame = if (has_regions) flows.frame else undefined;
    // The baselines of what is turned in it tell a paragraph by its text.
    if (has_regions) {
        flows.frame = mode;
        part.texts = tape.texts;
    }
    defer if (has_regions) {
        flows.frame = frame;
        part.texts = .empty;
    };
    const around = tape.layout_scratch.?.given_floats;
    tape.layout_scratch.?.given_floats = floats;
    defer tape.layout_scratch.?.given_floats = around;
    const is_held = tape.layout_scratch.?.is_root_held;
    tape.layout_scratch.?.is_root_held = false;
    defer tape.layout_scratch.?.is_root_held = is_held;
    const space: Space = .{ .width = limit, .height = if (is_turned and !is_block) kept.part_height else std.math.inf(f32), .scale = scale };
    const size = if (holds_paragraph)
        try sizeParagraphPart(Error, paragraphs, tape, space, leaf, Leaf.size)
    else
        try sizePart(Error, part, tape.layout_scratch, space, leaf, Leaf.size);
    extent.w = size.w;
    extent.h = size.h;
    extent.is_held = tape.layout_scratch.?.is_root_held or (std.math.isFinite(limit) and takesWidthShare(part));
    if (extent.float != .none) extent.shape = try partShape(tape.layout_scratch.?, part, size, limit);
    if (tape.layout_scratch.?.has_padding_share) copyPartPadding(tape, part, base);
    return extent;
}

/// Whether the width of the margin box of the root of `part` follows the width
/// of its space: it fills it, or a length of it is a share.
fn takesWidthShare(part: *const Tape) bool {
    switch (part.nodes.items(.layout)[0].width) {
        .grow, .percent, .fit_content => return true,
        .fixed, .fit, .min_content, .max_content => {},
    }
    const records = part.rare_layouts.items;
    if (records.len == 0 or records[0].node != 0) return false;
    const root = &records[0];
    return root.min_width == .percent or root.max_width == .percent or root.margin.left == .percent or root.margin.right == .percent or root.hasAddedPadding();
}

/// The left margin of the root of `part`, whose lengths `scratch` holds,
/// where a percent is of `width`.
fn leadingMargin(part: *const Tape, scratch: *const Tape.LayoutScratch, width: f32) f32 {
    const records = part.rare_layouts.items;
    if (records.len == 0 or records[0].node != 0) return 0;
    return switch (records[0].margin.left) {
        .fixed => |length| length,
        .percent => |fraction| fraction * width + if (records[0].lengths == Tape.RareLayout.none) 0 else scratch.lengths.items[records[0].lengths].margin.left,
        .auto, .min_content, .max_content, .fit_content => 0,
    };
}

/// The shape of the float that is the root of `part`, whose margin box is
/// `size` and whose containing block is `width` wide, or none for its margin
/// box. A paragraph asked for its widest line counts margin boxes alone.
noinline fn partShape(scratch: *Tape.LayoutScratch, part: *const Tape, size: geometry.Size, width: f32) Allocator.Error!css_float.Shape.Ref {
    const records = part.rare_layouts.items;
    if (records.len == 0 or records[0].node != 0 or records[0].lengths == Tape.RareLayout.none or !std.math.isFinite(width)) return .none;
    const declared = scratch.lengths.items[records[0].lengths].float_shape orelse return .none;
    const nodes = part.nodes.slice();
    const root = nodes.items(.rect)[0];
    const left = leadingMargin(part, scratch, width);
    const shapes = &(try css_float.scratchOf(scratch)).shapes;
    shapes.mode = css_flows.frameIn(scratch);
    return shapes.of(scratch.gpa, declared, .{
        .border = .{ .x = left, .y = root.y, .w = root.w, .h = root.h },
        .widths = nodes.items(.paint)[0].border_widths,
        .insets = nodes.items(.layout)[0].padding,
        .margin = .{ .top = root.y, .left = left, .right = size.w - left - root.w, .bottom = size.h - root.y - root.h },
    }, width);
}

/// `copyPadding` for `part`, which holds the elements of `tape` from
/// `first` on. Out of line, as few parts have an element whose padding
/// layout adds to.
noinline fn copyPartPadding(tape: *Tape, part: *const Tape, first: u32) void {
    const layouts = tape.nodes.items(.layout);
    const copied = part.nodes.items(.layout);
    for (part.rare_layouts.items) |record| {
        if (!record.hasAddedPadding()) continue;
        const n = first + record.node;
        layouts[n].padding = copied[record.node].padding;
        for (tape.rare_layouts.items) |*own| {
            if (own.node == n) own.padding_added = record.padding_added;
        }
    }
}

/// Lays out `part`, the elements of a float or an atomic inline that holds
/// no paragraph, in `space`, with the layout scratch of the tape it is a
/// part of, and returns the size of its margin box. A width that fits its
/// content shrinks to fit the width of `space`, never below the part's
/// least width.
fn sizePart(
    comptime Error: type,
    part: *Tape,
    layout_scratch: ?*Tape.LayoutScratch,
    space: Space,
    leaf: anytype,
    comptime leafSize: fn (@TypeOf(leaf), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    part.layout_scratch = layout_scratch;
    defer part.layout_scratch = null;
    const limit = space.width;
    const has_regions = css_flows.hasRegions(part.layout_scratch.?);
    if (has_regions and isTurned(part)) return runPart(Error, part, false, space, leaf, leafSize);
    // The part holds no paragraph, so it lays out by the passes alone.
    var size = if (has_regions) try runPart(Error, part, false, space, leaf, leafSize) else try runCopy(Error, part, space, leaf, leafSize);
    const root = &part.nodes.items(.layout)[0];
    // As in `placeRoot`, a picture shrinks to fit nothing.
    if (root.width == .fit and size.w > limit + wrap.tolerance and !laidOutRecord(part, 0).isReplaced()) {
        const margins = size.w - part.nodes.items(.rect)[0].w;
        const widest = part.layout_scratch.?.root_width;
        // The part shares the tape's paragraph scratch, which `leastWidth`
        // would gather the tape's paragraphs into, and holds no paragraph.
        const least = if (has_regions) try css_regions.least(Error, part, .local, false, space, leaf, leafSize) else try leastOfBoxes(Error, part, space, leaf, leafSize);
        fixWidth(part, @min(@max(limit - margins, least), widest));
        size = if (has_regions) try runPart(Error, part, false, space, leaf, leafSize) else try runCopy(Error, part, space, leaf, leafSize);
    }
    // A box in a line stands where the line put it, and the line goes on
    // from where the box ends (CSS 2.2 section 10.3.9), so two boxes of 57.6
    // pixels take 115.2 of a line, and one 19.2 high makes a line as high.
    const placed = &part.nodes.items(.rect)[0];
    size.w += part.layout_scratch.?.root_width - placed.w;
    placed.w = part.layout_scratch.?.root_width;
    if (!has_regions) keepHeight(part, &size);
    return size;
}

/// Gives the root of `part` the height it had before its edges moved to device
/// pixels, and `size`, its margin box, with it. The captions of a table are in
/// that margin box and not in the root (CSS 2.2 section 17.4).
fn keepHeight(part: *Tape, size: *geometry.Size) void {
    const scratch = part.layout_scratch.?;
    const placed = &part.nodes.items(.rect)[0];
    size.h += scratch.root_height - placed.h;
    placed.h = scratch.root_height;
    const records = part.rare_layouts.items;
    if (records.len != 0 and records[0].node == 0 and records[0].display.isTable()) {
        placed.h -= scratch.root_captions[0] + scratch.root_captions[1];
    }
}

/// Lays out `part`, in which each element has its sides and sizes in its own
/// flow.
fn runPart(
    comptime Error: type,
    part: *Tape,
    has_paragraphs: bool,
    space: Space,
    leaf: anytype,
    comptime leafSize: fn (@TypeOf(leaf), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    return css_regions.run(Error, part, .local, has_paragraphs, space, leaf, leafSize);
}

/// Whether the lines of the root of `part` run across those of the paragraph
/// that holds it, so that its content alone gives it its extent along them.
fn isTurned(part: *const Tape) bool {
    return part.modeOf(0).isOrthogonal(part.layout_scratch.?.flows.?.frame);
}

/// Gives the root of `part`, whose content is wider than its space, a border
/// box `width` wide.
fn fixWidth(part: *Tape, width: f32) void {
    const layout = &part.nodes.items(.layout)[0];
    const extra = if (part.rare_layouts.items.len != 0 and part.rare_layouts.items[0].node == 0) boxExtra(&part.rare_layouts.items[0], layout.padding.left + layout.padding.right) else 0;
    layout.width = .{ .fixed = width - extra };
    part.layout_scratch.?.is_root_held = true;
}

/// `sizePart` for the part in the paragraph scratch of `tape` that holds
/// paragraphs of its own, as a float and an inline block that are block
/// containers do (CSS 2.2 §9.2.4 and §9.5): the part lays them out as a
/// tape lays out its own, with the floats and the atomic inlines of their
/// lines, each a part in its turn. What `paragraphs` gathered of `tape` is
/// set aside meanwhile, since the part gathers its own through the same
/// lists, and the part is back in `float_part` on return. Out of line, as
/// few floats and atomic inlines hold a paragraph.
noinline fn sizeParagraphPart(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    space: Space,
    leaf: anytype,
    comptime leafSize: fn (@TypeOf(leaf), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const level = try paragraphs.enter();
    defer paragraphs.leave(level);
    const part = &level.part;
    part.layout_scratch = tape.layout_scratch;
    defer part.layout_scratch = null;
    // The part's texts keep their payloads, which index the tape's texts,
    // and sizing a part inside this one reads them to tell whether it
    // holds a paragraph.
    part.texts = tape.texts;
    defer part.texts = .empty;
    const limit = space.width;
    const has_regions = css_flows.hasRegions(part.layout_scratch.?);
    if (has_regions and isTurned(part)) return runPart(Error, part, true, space, leaf, leafSize);
    var size = if (has_regions) try runPart(Error, part, true, space, leaf, leafSize) else try runParagraphs(false, Error, part, space, leaf, leafSize);
    const root = &part.nodes.items(.layout)[0];
    if (root.width == .fit and size.w > limit + wrap.tolerance) {
        const widest = part.layout_scratch.?.root_width;
        const margins = size.w - widest;
        const least = if (has_regions) try css_regions.least(Error, part, .local, true, space, leaf, leafSize) else try leastGathered(Error, part, true, space, leaf, leafSize);
        fixWidth(part, @min(@max(limit - margins, least), widest));
        size = if (has_regions) try runPart(Error, part, true, space, leaf, leafSize) else try runParagraphs(false, Error, part, space, leaf, leafSize);
    }
    part.nodes.items(.rect)[0].w = part.layout_scratch.?.root_width;
    if (!has_regions) keepHeight(part, &size);
    return size;
}

/// Whether `context` is the leaf callback of a part that `sizeFloat` lays
/// out.
pub inline fn isFloatLeaf(context: anytype) bool {
    if (comptime !std.meta.hasMethod(@TypeOf(context), "isFloat")) return false;
    return context.isFloat();
}

/// The leaf callback of the part that `sizeFloat` lays out, which hands
/// each leaf to that of `Outer` by its index on the tape, `first` past its
/// own.
pub fn FloatLeaf(comptime Error: type, comptime Outer: type) type {
    return struct {
        context: Context,
        first: u32,
        /// `inline_layout.Scratch.float_exact` of the part.
        exact: []geometry.Rect,
        /// Whether the passes move the edges down to device pixels: not in a tape cut
        /// into columns, whose cut does.
        is_whole: bool,

        pub const Around = Outer.Around;
        const Context = Outer.Context;

        pub fn size(leaf: @This(), node: Tape.Node, width: ?f32) Error!geometry.Size {
            return Outer.size(leaf.context, @fromBackingInt(leaf.first + @backingInt(node)), width);
        }

        pub fn baseline(leaf: @This(), node: Tape.Node, width: f32) ?Baselines {
            return leafBaselines(leaf.context, @fromBackingInt(leaf.first + @backingInt(node)), width);
        }

        pub fn leastWidth(leaf: @This(), node: Tape.Node) Error!?f32 {
            return slotLeastWidth(Error, leaf.context, @fromBackingInt(leaf.first + @backingInt(node)));
        }

        pub fn sizeAround(leaf: @This(), node: Tape.Node, width: f32, around: []const FloatArea) Error!?geometry.Size {
            return leafSizeAround(Error, leaf.context, @fromBackingInt(leaf.first + @backingInt(node)), width, around);
        }

        pub fn alignsRows(leaf: @This(), node: Tape.Node) bool {
            return leafAlignsRows(leaf.context, @fromBackingInt(leaf.first + @backingInt(node)));
        }

        pub const keeps_rects = true;

        pub fn keepRect(leaf: @This(), comptime axis: Axis, node: Tape.Node, rect: geometry.Rect) void {
            if (axis == .horizontal or leaf.is_whole) axis.keep(&leaf.exact[@backingInt(node)], rect);
        }

        pub const corner = if (keepsCorners(Context)) cornerOf else {};

        fn cornerOf(leaf: @This(), node: Tape.Node) *LineCache.Corner {
            return leafCorner(leaf.context, @fromBackingInt(leaf.first + @backingInt(node)));
        }
    };
}

/// Gathers into the paragraph scratch a copy of `tape` in which each
/// paragraph is a leaf with nothing inside it, and notes the paragraphs.
/// A paragraph is a box whose first child is the anchor of a paragraph the
/// tape declared with the box's key, which holds in a part of the tape as
/// in the tape itself. A table or a part of one that is a paragraph stays
/// a box, with a leaf for its lines inside it, so that a table places them.
fn gatherParagraphs(paragraphs: *inline_layout.Scratch, tape: *const Tape) Allocator.Error!void {
    const has_tables = if (tape.layout_scratch) |scratch| scratch.has_tables else false;
    return if (has_tables) gatherParagraphsOf(true, paragraphs, tape) else gatherParagraphsOf(false, paragraphs, tape);
}

/// `gatherParagraphs` for a tape with parts of a table when `tabled` is true,
/// and with none otherwise.
fn gatherParagraphsOf(comptime tabled: bool, paragraphs: *inline_layout.Scratch, tape: *const Tape) Allocator.Error!void {
    const gpa = paragraphs.gpa;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const payloads = nodes.items(.payload);
    const keys = nodes.items(.key);
    const kept = &paragraphs.copy_nodes;
    kept.clearRetainingCapacity();
    paragraphs.found.clearRetainingCapacity();
    // Each node goes in once, and a part of a table twice.
    const declared = paragraphs.declared.items.len;
    try kept.ensureTotalCapacity(gpa, nodes.len + declared);
    try paragraphs.found.ensureTotalCapacity(gpa, declared);
    try paragraphs.before.resize(gpa, nodes.len + 1);
    const before = paragraphs.before.items;
    if (tabled) {
        @memset(before, 0);
        for (tape.rare_layouts.items) |*record| {
            if (record.display.isTableKind()) before[record.node] = 1;
        }
    }
    var next: u32 = 0;
    while (next < nodes.len) {
        const i = next;
        next += 1;
        const is_part = tabled and before[i] == 1;
        before[i] = @intCast(kept.items.len);
        kept.appendAssumeCapacity(i);
        if (kinds[i] != .box or next >= ends[i] or kinds[next] != .text) continue;
        const p = paragraphs.paragraphOfAnchor(payloads[next]) orelse continue;
        if (paragraphs.declared.items[p].key != keys[i]) continue;
        if (is_part) kept.appendAssumeCapacity(i);
        paragraphs.found.appendAssumeCapacity(.{ .node = i, .paragraph = p, .is_table_part = is_part });
        // The copy has nothing of what is inside a paragraph.
        @memset(before[next..ends[i]], @intCast(kept.items.len));
        next = ends[i];
    }
    before[nodes.len] = @intCast(kept.items.len);

    const copy = &paragraphs.copy;
    copy.nodes.clearRetainingCapacity();
    copy.rare_layouts.clearRetainingCapacity();
    copy.grids.clearRetainingCapacity();
    try copy.nodes.ensureTotalCapacity(gpa, kept.items.len);
    var next_found: usize = 0;
    for (kept.items) |n| {
        var element = nodes.get(n);
        element.end = before[element.end];
        element.parent = before[element.parent];
        if (next_found < paragraphs.found.items.len and paragraphs.found.items[next_found].node == n) {
            const at: u32 = @intCast(copy.nodes.len);
            if (tabled and paragraphs.found.items[next_found].is_table_part and at == before[n]) {
                copy.nodes.appendAssumeCapacity(element);
                continue;
            }
            // A leaf of the passes, which `ParagraphLeaf` hands to the anchor.
            element.kind = .text;
            element.payload = paragraphs.found.items[next_found].paragraph;
            if (tabled and at != before[n]) {
                element.parent = before[n];
                element.layout.width = .{ .fit = .{} };
                element.layout.height = .{ .fit = .{} };
                element.layout.padding = .{};
                element.layout.scroll = .none;
            }
            next_found += 1;
        }
        copy.nodes.appendAssumeCapacity(element);
    }
    paragraphs.has_floats = false;
    paragraphs.has_blocks = false;
    for (tape.rare_layouts.items) |flexbox| {
        if (before[flexbox.node + 1] == before[flexbox.node]) {
            if (flexbox.float != .none) noteFloat(paragraphs, tape, flexbox.node);
            if (block_item.isBlockLevel(flexbox.display)) {
                paragraphs.has_blocks = true;
                tape.layout_scratch.?.has_block = true;
            }
            continue;
        }
        var record = flexbox;
        record.node = before[flexbox.node];
        if (record.display.isInlineContainer()) record.display = displayOutside(record.display);
        try copy.rare_layouts.append(gpa, record);
    }
    for (tape.grids.items) |grid| {
        if (before[grid.node + 1] == before[grid.node]) continue;
        var record = grid;
        record.node = before[grid.node];
        try copy.grids.append(gpa, record);
    }
    try copy.copyDirections(gpa, tape, .{ .nodes = kept.items });
}

/// What an element of the inline kind `display` that no paragraph holds lays
/// out as (css-display-3 §2.7).
fn displayOutside(display: style.Display) style.Display {
    return switch (display) {
        .inline_block, .ruby_text => .flow_root,
        else => .block,
    };
}

/// Marks the paragraph on whose lines float `n` is, in the copy that
/// `gatherParagraphs` makes. One in an inline block is on no line of it.
noinline fn noteFloat(paragraphs: *inline_layout.Scratch, tape: *const Tape, n: u32) void {
    const parents = tape.nodes.items(.parent);
    const before = paragraphs.before.items;
    var at = parents[n];
    while (before[at + 1] == before[at]) : (at = parents[at]) {
        const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, at, orderRareLayout) orelse return;
        const display = tape.rare_layouts.items[found].display;
        if (!display.isInlineBox() and display != .contents and display != .ruby_text) return;
    }
    // Its record is the last one copied, as what is inside it comes after it.
    const records = paragraphs.copy.rare_layouts.items;
    if (records.len == 0 or records[records.len - 1].node != before[at]) return;
    records[records.len - 1].marks.holds_float = true;
    paragraphs.has_floats = true;
}

/// The leaf callback of the copy that `gatherParagraphs` makes, which hands
/// each leaf to that of `Outer` by its index on the tape it was gathered from,
/// and a paragraph to its anchor.
pub fn ParagraphLeaf(comptime Error: type, comptime Outer: type) type {
    return struct {
        context: Context,
        nodes: []const u32,
        /// The kinds of the elements of the tape gathered from.
        kinds: []const Tape.Kind,
        /// The payloads of the copy, which for a paragraph is its index.
        payloads: []const u32,
        /// Their keys, by which a paragraph finds its columns.
        keys: []const Tape.Key,
        /// What the tape keeps for layout, whose float scratch says which
        /// floats a paragraph lays out around.
        scratch: *Tape.LayoutScratch,
        /// The tape laid out, on which a paragraph is one leaf.
        copy: *const Tape,
        /// Whether a paragraph may hold an atomic inline, as `hasPartRecord`
        /// tells it.
        has_parts: bool,

        pub const Around = Outer.Around;
        const Context = Outer.Context;

        pub fn size(leaf: @This(), node: Tape.Node, width: ?f32) Error!geometry.Size {
            const at = leaf.nodes[@backingInt(node)];
            // A box is a leaf of the copy only when it is a paragraph.
            if (leaf.kinds[at] != .box) return Outer.size(leaf.context, @fromBackingInt(at), width);
            leaf.scratch.block.is_paragraph_heard = true;
            if (leaf.scratch.floats) |floats| try aroundFloats(leaf.scratch.paragraphs.?, floats, at);
            const kept = &leaf.scratch.paragraphs.?.kept.items[leaf.payloads[@backingInt(node)]];
            const has_blocks = leaf.scratch.paragraphs.?.has_blocks;
            if (has_blocks) block_item.noteJoins(kept, leaf.copy, leaf.scratch, @backingInt(node));
            // A cell of text is a box of the copy too, whose columns share
            // out its width before its paragraph asks.
            const i = @backingInt(node);
            const columns = if (i != 0 and leaf.nodes[i - 1] == at) null else leaf.scratch.columns;
            var held = try Outer.size(leaf.context, @fromBackingInt(at + 1), if (columns) |cut| columnWidth(cut, kept, leaf.keys[at], width) else width);
            if (leaf.has_parts) {
                if ((width orelse 0) == 0) held.w = extremeWidth(kept, held.w, if (width == null) .largest else .least);
                if (kept.held_height) |height| held.h = height;
            }
            if (held.h == 0 and kept.shaped.is_phantom) phantom.markThrough(leaf.copy, &leaf.scratch.block, @backingInt(node));
            if (has_blocks and kept.lines.blocks.items.len != 0) block_item.shareMargins(kept, leaf.copy, &leaf.scratch.block, @backingInt(node), held.h);
            return if (columns) |cut| cut.paragraphSize(leaf.keys[at], width, held) else held;
        }

        pub fn baseline(leaf: @This(), node: Tape.Node, width: f32) ?Baselines {
            const at = leaf.nodes[@backingInt(node)];
            const leaf_node: u32 = if (leaf.kinds[at] == .box) at + 1 else at;
            return leafBaselines(leaf.context, @fromBackingInt(leaf_node), width);
        }

        pub fn leastWidth(leaf: @This(), node: Tape.Node) Error!?f32 {
            return slotLeastWidth(Error, leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]));
        }

        /// A paragraph lays its lines out around floats as `size` asks
        /// it, so only a text is asked here.
        pub fn sizeAround(leaf: @This(), node: Tape.Node, width: f32, around: []const FloatArea) Error!?geometry.Size {
            const at = leaf.nodes[@backingInt(node)];
            if (leaf.kinds[at] == .box) return null;
            return leafSizeAround(Error, leaf.context, @fromBackingInt(at), width, around);
        }

        pub fn alignsRows(leaf: @This(), node: Tape.Node) bool {
            return leafAlignsRows(leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]));
        }

        pub const keeps_widths = true;
        pub const keeps_rects = keepsRects(Context);

        pub fn isKeepingRects(leaf: @This()) bool {
            return leaf.context.isKeepingRects();
        }

        /// Notes how wide a paragraph `rect` across makes its content box,
        /// before and after its edges move to device pixels.
        pub fn keepWidth(leaf: @This(), node: Tape.Node, rect: geometry.Rect, padding: geometry.Edges, scale: f32) void {
            if (leaf.kinds[leaf.nodes[@backingInt(node)]] != .box) return;
            const kept = &leaf.scratch.paragraphs.?.kept.items[leaf.payloads[@backingInt(node)]];
            const extra = (padding.left + padding.right) * scale;
            const exact = @max(rect.w * scale - extra, 0);
            // One laid out across again takes the width it left the last
            // time, on device pixels, where nothing gave it another.
            if (!(@abs(exact - kept.box_width) <= wrap.tolerance)) kept.exact_width = exact;
            kept.box_width = @max(@floor((rect.x + rect.w) * scale + 0.5) - @floor(rect.x * scale + 0.5) - extra, 0);
        }

        pub fn keepRect(leaf: @This(), comptime axis: Axis, node: Tape.Node, rect: geometry.Rect) void {
            leaf.context.keepRect(axis, @fromBackingInt(leaf.nodes[@backingInt(node)]), rect);
        }

        pub const corner = if (keepsCorners(Context)) cornerOf else {};

        /// A paragraph keeps its corner at its own element, where
        /// `placeParagraphs` reads it.
        fn cornerOf(leaf: @This(), node: Tape.Node) *LineCache.Corner {
            return leafCorner(leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]));
        }
    };
}

/// The width of a paragraph whose lines are `width` wide, with each atomic
/// inline on them as wide as it goes at `extreme`. The least holds each float,
/// which the lines go under.
fn extremeWidth(kept: *inline_layout.Kept, width: f32, extreme: Extreme) f32 {
    const is_held = extreme == .largest and kept.hasHeldPart();
    if (is_held) kept.is_widest_held = true;
    if (kept.atomics.items.len == 0 and (extreme == .largest or kept.floats.items.len == 0)) return width;
    // A block-level box is as wide as the paragraph was the last time.
    if (extreme == .least or is_held or kept.lines.blocks.items.len != 0) kept.is_least_asked = true;
    return kept.extremeWidth(extreme) orelse width;
}

/// How wide the lines are of the paragraph `kept` keeps, which has `key` and
/// a content box `width` wide on device pixels, in a tape with columns: as
/// wide as each of its own columns in the box before its edges moved.
noinline fn columnWidth(columns: *css_columns.Scratch, kept: *const inline_layout.Kept, key: Tape.Key, width: ?f32) ?f32 {
    const inner = width orelse return null;
    if (!columns.hasLines(key)) return inner;
    return columns.lineWidth(key, kept.limitFor(inner * columns.scale) / columns.scale);
}

/// Lays out the copy of a tape that `gatherParagraphs` made.
fn runCopy(
    comptime Error: type,
    copy: *Tape,
    space: Space,
    leaf: anytype,
    comptime leafSize: fn (@TypeOf(leaf), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    // The passes that look for these are large, and take a wrapper as `Nested`.
    const Outer = leaf_callback.Outer(Error, @TypeOf(leaf), leafSize);
    if (isGridded(copy)) return runScratch(false, true, Error, copy, space, Outer.hold(&leaf), Outer.size);
    if (copy.rare_layouts.items.len != 0) return runScratch(false, false, Error, copy, space, Outer.hold(&leaf), Outer.size);
    return runAs(false, false, comptime Corners.of(@TypeOf(leaf)), Error, copy, space, leaf, leafSize);
}

/// The least width the root of `tape` and its padding can take without its
/// content running out, CSS's min-content size, which a width that shrinks
/// to fit is never narrower than (CSS 2.2 sections 10.3.5 and 10.3.7). It
/// takes the tape as `run` laid it out last in `space`, and leaves its
/// rectangles half written, so `run` lays it out again after it.
pub fn leastWidth(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!f32 {
    if (tape.nodes.len == 0) return 0;
    if (comptime leaf_callback.isNested(@TypeOf(context))) if (tape.layout_scratch) |scratch| {
        if (css_flows.hasRegions(scratch)) return css_regions.least(Error, tape, .{ .uniform = scratch.flows.?.frame }, tape.declaredParagraphs().len != 0, space, context, leafSize);
    };
    return leastGathered(Error, tape, tape.declaredParagraphs().len != 0, space, context, leafSize);
}

/// `leastWidth` of a tape whose boxes have one writing mode.
pub fn leastGathered(
    comptime Error: type,
    tape: *Tape,
    has_paragraphs: bool,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!f32 {
    if (!has_paragraphs) return leastOfBoxes(Error, tape, space, context, leafSize);
    const paragraphs = tape.paragraphScratch().?;
    try gatherParagraphs(paragraphs, tape);
    const copy = &paragraphs.copy;
    const has_parts = paragraphs.has_blocks or hasPartRecord(tape.rare_layouts.items);
    if (has_parts) {
        for (paragraphs.found.items) |found| paragraphs.kept.items[found.paragraph].is_least_asked = true;
        _ = try findExtremes(Error, paragraphs, tape, space.scale, context, leafSize);
    }
    const Outer = leaf_callback.Outer(Error, @TypeOf(context), leafSize);
    const own: ParagraphLeaf(Error, Outer) = .{ .context = Outer.hold(&context), .nodes = paragraphs.copy_nodes.items, .kinds = tape.nodes.items(.kind), .keys = tape.nodes.items(.key), .payloads = copy.nodes.items(.payload), .scratch = tape.layout_scratch.?, .copy = copy, .has_parts = has_parts };
    const leaf = leaf_callback.given(&own);
    const Leaf = @TypeOf(leaf);
    copy.layout_scratch = tape.layout_scratch;
    defer copy.layout_scratch = null;
    return leastOfBoxes(Error, copy, space, leaf, Leaf.size);
}

/// `leastWidth` for a tape with no paragraph, through the tape of boxes
/// where an element makes none.
fn leastOfBoxes(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!f32 {
    const scratch = tape.layout_scratch orelse return leastOf(false, false, Error, tape, space, context, leafSize);
    if (!try needsCopy(tape)) {
        if (tape.grids.items.len != 0) return leastOf(true, true, Error, tape, space, context, leafSize);
        return leastOf(true, false, Error, tape, space, context, leafSize);
    }
    try gatherBoxes(scratch, tape);
    const boxes = &scratch.block.boxes;
    if (boxes.nodes.len == 0) return 0;
    const Outer = leaf_callback.Outer(Error, @TypeOf(context), leafSize);
    const own: BoxLeaf(Error, Outer) = .{ .context = Outer.hold(&context), .nodes = scratch.block.nodes.items };
    const leaf = leaf_callback.given(&own);
    const Leaf = @TypeOf(leaf);
    boxes.layout_scratch = scratch;
    defer boxes.layout_scratch = null;
    if (boxes.grids.items.len != 0) return leastOf(true, true, Error, boxes, space, leaf, Leaf.size);
    return leastOf(true, false, Error, boxes, space, leaf, Leaf.size);
}

/// `leastWidth` over the passes that `runAs` would lay `tape` out by.
fn leastOf(
    comptime flexible: bool,
    comptime gridded: bool,
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!f32 {
    const nodes = tape.nodes.slice();
    if (nodes.len == 0) return 0;
    const scratch: *Tape.LayoutScratch = if (flexible) tape.layout_scratch.? else undefined;
    var has_table = false;
    var asked: u32 = 0;
    var has_order = false;
    if (flexible) {
        const index = &scratch.flexbox_index;
        try index.resize(scratch.gpa, nodes.len);
        @memset(index.items, Tape.RareLayout.none);
        var contained: u16 = 0;
        for (tape.rare_layouts.items, 0..) |flexbox, i| {
            index.items[flexbox.node] = @intCast(i);
            has_table = has_table or flexbox.display.isTableKind();
            has_order = has_order or flexbox.order != 0;
            contained |= @bitCast(flexbox.contain);
        }
        if (contained != 0) asked = Columns.askedOf(tape, @bitCast(contained));
        scratch.is_ordered = scratch.is_ordered or has_order;
        scratch.parents = nodes.items(.parent);
        scratch.room_height = space.height;
        scratch.room_width = space.width;
    }
    if (gridded) {
        const index = &scratch.grid_index;
        try index.resize(scratch.gpa, nodes.len);
        @memset(index.items, Tape.Grid.none);
        for (tape.grids.items, 0..) |record, i| index.items[record.node] = @intCast(i);
        scratch.grid_areas.keys = nodes.items(.key);
    }
    const P = Pass(flexible, gridded, .none, Error, @TypeOf(context), leafSize);
    var whole: P = .{
        .columns = .{
            .kind = nodes.items(.kind),
            .end = nodes.items(.end),
            .layout = nodes.items(.layout),
            .flexbox = if (flexible) scratch.flexbox_index.items else &.{},
            .rare_layouts = if (flexible) tape.rare_layouts.items else &.{},
            .lengths = if (flexible) scratch.lengths.items else &.{},
            .grid = if (gridded) scratch.grid_index.items else &.{},
            .grids = if (gridded) tape.grids.items else &.{},
            .rect = nodes.items(.rect),
            .is_ordered = flexible and scratch.is_ordered,
            .asked = if (flexible) asked else undefined,
        },
        .context = context,
        .scale = space.scale,
        .scratch = scratch,
        .tables = if (flexible) null else {},
        .has_shares = if (flexible) false else {},
        .tape = if (flexible) {} else tape,
    };
    if (flexible and has_table) whole.tables = try prepareTables(scratch, tape, whole.columns, space.scale);
    if (gridded) try prepareGrids(scratch, tape.grids.items, whole.columns);
    if (flexible) whole.whole = &whole;
    const pass = whole;

    return pass.leastAcross(0);
}

/// Gives the lines of the paragraph at element `node` the floats that the
/// walk of its block formatting context asks it to lay out around, and has
/// it laid out again when they changed. Asked by anything else, the
/// paragraph keeps the floats it has, so that a layout in which nothing
/// moved lays no line out again: the pass going up, which measures each
/// paragraph as if no float were there, has its heights replaced by the
/// walk's wherever a float stands.
fn aroundFloats(paragraphs: *inline_layout.Scratch, floats: *css_float.Scratch, node: u32) Allocator.Error!void {
    if (!floats.is_asking) return;
    const index = std.sort.binarySearch(inline_layout.Found, paragraphs.found.items, node, orderFound) orelse return;
    floats.is_heard = true;
    floats.heard = paragraphs.found.items[index].paragraph;
    const lines = &paragraphs.kept.items[paragraphs.found.items[index].paragraph].lines;
    lines.setAsked(true);
    const asked = floats.asked.items;
    if (lines.around.items.len == asked.len) {
        for (lines.around.items, asked) |had, wants| {
            if (!std.meta.eql(had, wants)) break;
        } else return;
    }
    try setAround(paragraphs, index, asked);
}

/// Has the paragraph found at `index` lay its lines out around `areas`.
fn setAround(paragraphs: *inline_layout.Scratch, index: usize, areas: []const css_float.Area) Allocator.Error!void {
    const kept = &paragraphs.kept.items[paragraphs.found.items[index].paragraph];
    kept.lines.around.clearRetainingCapacity();
    try kept.lines.around.appendSlice(paragraphs.gpa, areas);
    kept.limit = std.math.nan(f32);
}

/// Notes that no walk has asked any paragraph of the tape for its floats
/// yet.
fn markUnasked(paragraphs: *inline_layout.Scratch) void {
    for (paragraphs.found.items) |found| paragraphs.kept.items[found.paragraph].lines.setAsked(false);
}

/// Takes its floats from each paragraph that has some and that no walk
/// asked, and returns whether there was any.
fn dropUnasked(paragraphs: *inline_layout.Scratch) bool {
    var dropped = false;
    for (paragraphs.found.items) |found| {
        const kept = &paragraphs.kept.items[found.paragraph];
        if (kept.lines.is_asked or kept.lines.around.items.len == 0) continue;
        kept.lines.around.clearRetainingCapacity();
        kept.limit = std.math.nan(f32);
        dropped = true;
    }
    return dropped;
}

fn orderFound(node: u32, found: inline_layout.Found) std.math.Order {
    return std.math.order(node, found.node);
}

/// Puts each element inside each paragraph that `gatherParagraphs` found
/// where the paragraph's lines put it, from the corner of the paragraph's
/// content box. A paragraph whose last layout was for another width than
/// its content box's is laid out again for that width first.
fn placeParagraphs(
    comptime Error: type,
    paragraphs: *inline_layout.Scratch,
    tape: *Tape,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!void {
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const layouts = nodes.items(.layout);
    const ends = nodes.items(.end);
    var next_record: usize = 0;
    const has_tables = if (tape.layout_scratch.?.tables) |tables| tables.count != 0 else false;
    const columns = tape.layout_scratch.?.columns;
    for (paragraphs.found.items) |found| {
        const n = found.node;
        const kept = &paragraphs.kept.items[found.paragraph];
        const padding: geometry.Edges = if (found.is_table_part) .{} else layouts[n].padding;
        // The leaf of a cell, whose lines go in it, is the last that the
        // copy gave the cell's element.
        var rect = rects[n];
        if (found.is_table_part) {
            const outer = paragraphs.copy.nodes.items(.rect)[paragraphs.before.items[n]];
            rects[n] = outer;
            var shift = rect.y - outer.y - layouts[n].padding.top;
            if (kept.held_height != null) {
                @branchHint(.unlikely);
                const room = outer.h - layouts[n].padding.top - layouts[n].padding.bottom;
                const height = (try leafSize(context, @fromBackingInt(n + 1), rect.w)).h;
                shift = css_table.lateShift(laidOutRecord(tape, n), shift, room - height);
                rect.y = outer.y + layouts[n].padding.top + shift;
            }
            if (shift > 0) padCell(tape, n, shift, &next_record);
            kept.fall = @max(shift, 0);
        }
        var width = @max(rect.w - padding.left - padding.right, 0);
        if (!found.is_table_part) if (columns) |cut| {
            width = columnWidth(cut, kept, nodes.items(.key)[n], width).?;
        };
        // What is inside rounds from where the paragraph stands on the
        // page, so a paragraph that moved off the device pixel it was
        // placed for places it again.
        if (comptime keepsCorners(@TypeOf(context))) {
            kept.corner = leafCorner(context, @fromBackingInt(n)).*;
            kept.laid_shift = kept.shift;
            if (!found.is_table_part) if (columns) |cut| if (cut.is_running) {
                // The passes kept the fractions of its height for the cut,
                // which puts it on its pixel where it moves it.
                const at = rect.y * scale;
                const half = halvesOf(css_flows.frameOf(tape))[1];
                Axis.vertical.setCornerPart(&kept.corner, at - @floor(at + half));
                if (cut.isOutside(tape, n)) {
                    snap(.vertical, &rect, scale, 1 / scale, half);
                    rects[n] = rect;
                }
            };
        }
        if (has_tables and !found.is_table_part) rects[n].w = roundedWidth(rect, kept.corner.offset().x, scale);
        // Inside a float or an atomic inline, the corner counts how far
        // that box stands from its device pixel on its line.
        if (comptime keepsCorners(@TypeOf(context))) if (isFloatLeaf(context)) {
            kept.corner = shiftedCorner(kept.corner, kept.shift);
        };
        // In an element out of flow inside such a box it counts that along
        // the axes the element's leaf says.
        if (comptime keepsCorners(@TypeOf(context)) and std.meta.hasMethod(@TypeOf(context), "shiftOf")) {
            const shift = context.shiftOf(kept.shift);
            if (!shift.eql(.{})) kept.corner = shiftedCorner(kept.corner, shift);
        }
        if (comptime keepsCorners(@TypeOf(context))) if (columns) |cut| if (cut.is_running) {
            var cut_top: f32 = 0;
            if (!cut.isOutside(tape, n)) {
                const top = kept.corner.offset().y;
                cut_top = top - @floor(top + halvesOf(css_flows.frameOf(tape))[1]);
                Axis.vertical.setCornerPart(&kept.corner, cut_top);
            }
            if (kept.cut_top != cut_top) {
                kept.cut_top = cut_top;
                kept.placed_corner.y = std.math.nan(f16);
            }
        };
        if (comptime keepsCorners(@TypeOf(context)) and leaf_callback.isNested(@TypeOf(context))) if (tape.layout_scratch.?.apart.has_modes) {
            // From where its lines start, which `moveContent` found.
            if (!found.is_table_part) if (mirroredAt(context, n)) |region| {
                kept.corner = shiftedCorner(kept.corner, .fromParts(.{ @floatCast(region.shift.x * scale), @floatCast(region.shift.y * scale) }));
            };
            // So that a half pixel of an inline box goes where one of a block does.
            kept.corner.y -= @floatCast(0.5 - halvesOf(css_flows.frameOf(tape))[1]);
        };
        // The content box goes on a device pixel too, with what the padding
        // has of one in the corner.
        const Pair = @Vector(2, f32);
        const off = if (comptime keepsCorners(@TypeOf(context))) kept.corner.offset() else geometry.Point{};
        const stands = Pair{ off.x, off.y } + Pair{ padding.left, padding.top } * @as(Pair, @splat(scale));
        const whole = @floor(stands + @as(Pair, @splat(0.5)));
        if (comptime keepsCorners(@TypeOf(context))) kept.corner = .fromParts(@floatCast(stands - whole));
        const x = rect.x + whole[0] / scale;
        const y = rect.y + whole[1] / scale;
        kept.inset = .{ .x = x - rects[n].x, .y = y - rects[n].y };
        if (!kept.is_shaped or kept.limit != kept.limitFor(width * scale) or !kept.placed_corner.eql(kept.corner)) _ = try leafSize(context, @fromBackingInt(n + 1), width);
        const inside = rects[n + 1 .. ends[n]];
        const placed = kept.placed.items[0..@min(kept.placed.items.len, inside.len)];
        for (inside[0..placed.len], placed) |*to, from| {
            to.* = .{ .x = x + from.x, .y = y + from.y, .w = from.w, .h = from.h };
        }
        @memset(inside[placed.len..], .{ .x = x, .y = y });
        if (comptime keepsCorners(@TypeOf(context))) if (kept.shifts.items.len != 0) shiftTexts(paragraphs, tape, kept, n, context);
    }
}

/// Moves the corner of each text inside a float or an atomic inline of `kept`,
/// the paragraph at element `n`, as far as the lines put that box from its
/// device pixel. A paragraph inside the box moves by its own `Kept.shift`.
noinline fn shiftTexts(paragraphs: *const inline_layout.Scratch, tape: *const Tape, kept: *const inline_layout.Kept, n: u32, context: anytype) void {
    const has_modes = tape.layout_scratch.?.apart.has_modes;
    for ([_][]const u32{ kept.atomics.items, kept.floats.items }) |offsets| {
        for (offsets) |offset| {
            const shifts = kept.shifts.items[offset - 1 ..];
            if (has_modes) {
                if (!shifts[0].eql(.{})) moveCorners(paragraphs, tape, n + offset, tape.modeOf(n), .{ .all = shifts[0] }, context);
                continue;
            }
            for (shifts[0 .. tape.nodes.items(.end)[n + offset] - n - offset]) |shift| {
                if (!shift.eql(.{})) break;
            } else continue;
            moveCorners(paragraphs, tape, n + offset, .horizontal_tb, .{ .each = shifts }, context);
        }
    }
}

/// How far `moveCorners` moves the corner of a text.
pub const Move = union(enum) {
    /// As far as every other one.
    all: LineCache.Corner,
    /// By its element's offset from the outermost one.
    each: []const LineCache.Corner,
};

/// Moves the corner of each text in element `n` by `move` in the flow of
/// `frame`, but for the texts of a paragraph inside it, which the paragraph
/// places.
pub fn moveCorners(paragraphs: ?*const inline_layout.Scratch, tape: *const Tape, n: u32, frame: style.WritingMode, move: Move, context: anytype) void {
    const has_modes = if (tape.layout_scratch) |scratch| scratch.apart.has_modes else false;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const end = ends[n];
    var c = n;
    while (c < end) {
        if (kinds[c] == .text) {
            const corner = leafCorner(context, @fromBackingInt(c));
            const shift = switch (move) {
                .all => |all| all,
                .each => |each| each[c - n],
            };
            corner.* = shiftedCorner(corner.*, if (has_modes) css_flows.shiftOfText(tape, c, frame, shift) else shift);
        } else if (c + 1 < end and kinds[c + 1] == .text) {
            const anchor = nodes.items(.payload)[c + 1];
            if (if (paragraphs) |all| all.paragraphOfAnchor(anchor) != null else false) {
                c = ends[c];
                continue;
            }
        }
        c += 1;
    }
}

/// The width of `rect` with its right edge on a device pixel, as its left one
/// is, `corner` device pixels before where the layout put it.
fn roundedWidth(rect: geometry.Rect, corner: f32, scale: f32) f32 {
    return @floor((rect.x + rect.w) * scale + corner + 0.5) / scale - rect.x;
}

/// Adds to the padding of cell `n`, a paragraph, how far `vertical-align`
/// moved its lines down, so that paint and the pointer find them where they
/// find those of any paragraph. `next` is where the search for its record
/// starts, and then the record after it.
noinline fn padCell(tape: *Tape, n: u32, shift: f32, next: *usize) void {
    const records = tape.rare_layouts.items;
    for (0..records.len) |_| {
        const record = &records[next.*];
        next.* = if (next.* + 1 == records.len) 0 else next.* + 1;
        if (record.node != n) continue;
        record.padding_added.top += shift;
        tape.nodes.items(.layout)[n].padding.top += shift;
        tape.layout_scratch.?.has_padding_share = true;
        return;
    }
}

/// `corner` moved by `shift`, for a paragraph inside a float or an atomic
/// inline that stands `shift` from the device pixel it was put on.
pub fn shiftedCorner(corner: LineCache.Corner, shift: LineCache.Corner) LineCache.Corner {
    const from = corner.offset();
    const by = shift.offset();
    return .fromParts(.{ @floatCast(from.x + by.x), @floatCast(from.y + by.y) });
}

/// Marks the children of every block container as block-level boxes of its
/// block formatting context, and empties what block flow keeps of each
/// element but whether the first has a definite height, in a space `room`
/// high.
fn prepareBlocks(scratch: *Tape.LayoutScratch, tape: *const Tape, columns: Columns, room: f32, scale: f32) Allocator.Error!void {
    const rare_layouts = tape.rare_layouts.items;
    const parents = tape.nodes.items(.parent);
    try scratch.block.entries.resize(scratch.gpa, columns.end.len);
    const entries = scratch.block.entries.items;
    // An empty entry is all zeros, and one fill of bytes writes many
    // entries at a time.
    comptime assert(std.meta.eql(block.Entry{}, std.mem.zeroes(block.Entry)));
    @memset(std.mem.sliceAsBytes(entries), 0);
    entries[0].has_definite_height = isRootDefinite(columns, room);
    scratch.has_block_entries = true;
    scratch.has_block = true;
    var has_float = false;
    for (rare_layouts) |*flexbox| {
        has_float = has_float or flexbox.float != .none;
        const n = flexbox.node;
        const end = columns.end[n];
        // An element with no children has none to mark, and asks no more.
        if (end == n + 1 or !columns.isBlock(n)) continue;
        var c = n + 1;
        while (c < end) : (c = columns.end[c]) entries[c].is_in_flow = true;
    }
    const is_reversed = tape.hasRightToLeft();
    const is_justified = tape.grids.items.len != 0 and markJustified(scratch, tape, columns);
    if (scratch.paragraphs) |paragraphs| has_float = has_float or paragraphs.has_floats or scratch.given_floats.len != 0;
    if (has_float or is_reversed or is_justified or (scratch.columns != null and scratch.columns.?.is_running)) {
        try prepareFloats(scratch, rare_layouts, columns, parents, tape.nodes.items(.key));
        scratch.floats.?.scale = scale;
        scratch.floats.?.paints = tape.nodes.items(.paint);
        if (is_reversed) markReversed(scratch, tape, columns);
        if (is_justified) scratch.floats.?.is_active = true;
        return;
    }
    if (scratch.floats) |floats| floats.is_active = false;
}

/// Takes each float out of the flow of the block container it is in, and
/// marks the root of the block formatting context it floats in, which the
/// pass going up walks once it has measured what is inside, and that of each
/// paragraph with a float among its runs. A float whose parent lays out as a
/// flex or a grid container is an item there, and does not float, as
/// css-flexbox-1 section 3 has it.
noinline fn prepareFloats(scratch: *Tape.LayoutScratch, rare_layouts: []const Tape.RareLayout, columns: Columns, parents: []const u32, keys: []const Tape.Key) Allocator.Error!void {
    const gpa = scratch.gpa;
    const floats = try css_float.scratchOf(scratch);
    floats.shapes.mode = css_flows.frameIn(scratch);
    const count = columns.end.len;
    try floats.roots.resize(gpa, count);
    @memset(floats.roots.items, false);
    try floats.offsets.resize(gpa, count);
    @memset(floats.offsets.items, std.math.nan(f32));
    try floats.widths.resize(gpa, count);
    try floats.starts.resize(gpa, count);
    try floats.boxes.resize(gpa, count);
    floats.drops.clearRetainingCapacity();
    floats.areas.clearRetainingCapacity();
    floats.first = 0;
    const entries = scratch.block.entries.items;
    floats.is_active = false;
    for (rare_layouts) |flexbox| {
        if (flexbox.float == .none or !entries[flexbox.node].is_in_flow) continue;
        entries[flexbox.node].is_in_flow = false;
        floats.is_active = true;
    }
    for (rare_layouts) |flexbox| {
        const n = flexbox.node;
        if (n == 0 or !columns.isBlock(parents[n])) continue;
        if (flexbox.float == .none) {
            // A paragraph that starts a context of its own holds the floats
            // on its lines itself.
            if (!flexbox.marks.holds_float or !entries[n].is_in_flow or !flexbox.isInContext(columns.layout[n].scroll)) continue;
            floats.is_active = true;
        }
        var root = parents[n];
        while (root != 0 and entries[root].is_in_flow and columns.rareLayoutOf(root).isInContext(columns.layout[root].scroll)) {
            root = parents[root];
        }
        floats.roots.items[root] = true;
    }
    if (scratch.given_floats.len != 0) {
        floats.roots.items[0] = true;
        floats.is_active = true;
    }
    const cut = scratch.columns orelse return;
    if (!cut.is_running) return;
    for (rare_layouts) |*flexbox| {
        if (cut.isContainer(flexbox)) floats.roots.items[flexbox.node] = true;
    }
    if (cut.drops.items.len != 0) {
        try floats.drops.resize(gpa, count);
        for (floats.drops.items, keys) |*drop, key| drop.* = cut.dropOf(key);
    }
    floats.is_active = true;
}

/// Places the floats that wait in `walk`, each from where `Walk.probe` put
/// the top of its margin box, among the floats of `floats` placed before it.
/// The pass across placed what is inside a float, so all of it moves across
/// with it where that is by whole device pixels, which keeps every edge on
/// one. Returns whether it marked a float that moves by a part of one.
noinline fn placeFloats(gpa: Allocator, columns: Columns, floats: *css_float.Scratch, walk: *const css_flow.Walk, scale: f32) Allocator.Error!bool {
    var has_between = false;
    for (floats.waiting.items[walk.first..]) |*float| {
        const c = float.node;
        const flexbox = columns.rareLayoutOf(c);
        const margin_left = columns.marginOn(flexbox, .left, float.width, 0);
        const margin_top = columns.marginOn(flexbox, .top, float.width, 0);
        const margin_right = columns.marginOn(flexbox, .right, float.width, 0);
        const margin_bottom = columns.marginOn(flexbox, .bottom, float.width, 0);
        const rect = columns.rect[c];
        var area = css_float.placeLower(floats.current(), .{
            .side = float.side,
            .width = floats.widths.items[c] + margin_left + margin_right,
            .height = rect.h + margin_top + margin_bottom,
            .top = float.top,
            .clear = flexbox.clear,
        }, float.left, float.left + float.width, if (floats.drops.items.len == 0) 0 else floats.drops.items[c]);
        if (columns.lengthsOf(flexbox).float_shape) |declared| area.shape = try floats.shapes.of(gpa, declared, .{
            .border = .{ .x = margin_left, .y = margin_top, .w = floats.widths.items[c], .h = rect.h },
            .widths = floats.paints[c].border_widths,
            .insets = columns.layout[c].padding,
            .margin = .{ .top = margin_top, .right = margin_right, .bottom = margin_bottom, .left = margin_left },
        }, float.width);
        try floats.areas.append(gpa, area);
        floats.offsets.items[c] = area.top + margin_top - float.content;
        float.x = area.left + margin_left;
        const off = (float.x - floats.starts.items[c]) * scale;
        float.is_between = @abs(off - @round(off)) > wrap.tolerance;
        has_between = has_between or float.is_between;
        const moved = @floor(float.x * scale + 0.5) / scale - rect.x;
        if (!float.is_between and moved != 0) {
            for (columns.rect[c..columns.end[c]]) |*inside| inside.x += moved;
        }
    }
    return has_between;
}

/// Marks each block-level box that its `justify-self` moves, or the
/// `justify-items` of the block container it is in where its own is `auto`
/// (css-align-3 §6.1), and returns whether there may be one.
noinline fn markJustified(scratch: *Tape.LayoutScratch, tape: *const Tape, columns: Columns) bool {
    const entries = scratch.block.entries.items;
    var has_justified = false;
    // A container's record comes before those of its children, whose own
    // alignment then takes the place of what it gave them.
    for (tape.grids.items) |record| {
        const n = record.node;
        if (record.justify_self != .auto and entries[n].is_in_flow) {
            const is_filling = css_alignment.isFilling(record.justify_self);
            entries[n].justify = if (is_filling) .auto else css_alignment.alone(record.justify_self);
            has_justified = has_justified or !is_filling;
        }
        if (css_alignment.isFilling(record.justify_items)) continue;
        var c = n + 1;
        while (c < columns.end[n]) : (c = columns.end[c]) {
            if (!entries[c].is_in_flow or isAnonymous(scratch, tape, c)) continue;
            entries[c].justify = css_alignment.alone(record.justify_items);
            has_justified = true;
        }
    }
    return has_justified;
}

/// Whether child `c` of a block container of `tape` is an anonymous box: a
/// text that no element holds, or a table that CSS makes around parts of one.
fn isAnonymous(scratch: *const Tape.LayoutScratch, tape: *const Tape, c: u32) bool {
    const boxes = &scratch.block;
    const is_box_tape = tape == &boxes.boxes;
    switch (tape.nodes.items(.kind)[c]) {
        .text => {
            const paragraphs = scratch.paragraphs orelse return true;
            const is_of_paragraphs = if (is_box_tape) boxes.is_of_paragraphs else tape == &paragraphs.copy;
            if (!is_of_paragraphs) return true;
            const node = paragraphs.copy_nodes.items[if (is_box_tape) boxes.nodes.items[c] else c];
            return std.sort.binarySearch(inline_layout.Found, paragraphs.found.items, node, orderFound) == null;
        },
        .box => {
            const tables = scratch.tables orelse return false;
            return is_box_tape and std.sort.binarySearch(css_table.Missing, tables.missing.items, c, css_table.Missing.order) != null;
        },
        .icon, .slot => return false,
    }
}

/// Marks each block container of `tape` that reads from right to left.
noinline fn markReversed(scratch: *Tape.LayoutScratch, tape: *const Tape, columns: Columns) void {
    for (tape.rare_layouts.items) |flexbox| {
        const n = flexbox.node;
        if (columns.end[n] == n + 1 or !columns.isBlock(n) or !tape.isRightToLeft(n)) continue;
        scratch.block.entries.items[n].is_right_to_left = true;
        scratch.floats.?.is_active = true;
    }
}

/// Whether layout runs on a copy of `tape`: an element of it declares a
/// `display` that makes no box of its own, a `margin-trim`, or a part of a
/// table around which CSS makes a box.
fn needsCopy(tape: *const Tape) Allocator.Error!bool {
    const scratch = tape.layout_scratch.?;
    if (scratch.tables) |tables| {
        tables.missing.clearRetainingCapacity();
        tables.unseen.clearRetainingCapacity();
    }
    for (tape.rare_layouts.items) |record| {
        if (record.display.mayNeedCopy()) return needsCopyOf(tape);
    }
    return scratch.trims_margins;
}

/// `needsCopy` for a tape with an element that makes no box or is of a table.
noinline fn needsCopyOf(tape: *const Tape) Allocator.Error!bool {
    const scratch = tape.layout_scratch.?;
    var needs_copy = scratch.trims_margins;
    var has_table = false;
    for (tape.rare_layouts.items) |record| {
        if (record.display == .contents or record.display == .none) needs_copy = true;
        if (record.display.isTableKind()) has_table = true;
    }
    if (has_table and try (try tablesOf(scratch)).findMissing(tape)) needs_copy = true;
    return needs_copy;
}

/// What layout keeps for the tables of a tape, which it makes the first time.
fn tablesOf(scratch: *Tape.LayoutScratch) Allocator.Error!*css_table.Scratch {
    return scratch.tables orelse {
        const made = try scratch.gpa.create(css_table.Scratch);
        made.* = .{ .gpa = scratch.gpa };
        scratch.tables = made;
        return made;
    };
}

/// `run` for a tape that `needsCopy`: gathers the elements that make a box
/// into a tape of their own, with the margins that `margin-trim` leaves,
/// lays that out, and copies each rectangle back. An element that makes no
/// box gets an empty rectangle, which the pointer never hits.
fn runBoxes(
    comptime Error: type,
    tape: *Tape,
    space: Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const scratch = tape.layout_scratch.?;
    const kept = &scratch.block;
    try gatherBoxes(scratch, tape);
    const boxes = &kept.boxes;
    if (boxes.nodes.len == 0) return .{};
    const Outer = leaf_callback.Outer(Error, @TypeOf(context), leafSize);
    const own: BoxLeaf(Error, Outer) = .{ .context = Outer.hold(&context), .nodes = kept.nodes.items };
    const leaf = leaf_callback.given(&own);
    const Leaf = @TypeOf(leaf);
    boxes.layout_scratch = scratch;
    defer boxes.layout_scratch = null;
    const size = if (isGridded(boxes))
        try runAs(true, true, comptime Corners.of(Leaf), Error, boxes, space, leaf, Leaf.size)
    else
        try runAs(true, false, comptime Corners.of(Leaf), Error, boxes, space, leaf, Leaf.size);
    const rects = tape.nodes.items(.rect);
    for (kept.nodes.items, boxes.nodes.items(.rect)) |node, rect| {
        if (node != css_table.none) rects[node] = rect;
    }
    if (scratch.has_padding_share) copyPadding(tape, boxes, kept.nodes.items);
    return size;
}

/// The leaf callback of a tape of boxes, which hands each leaf to that of
/// `Outer` by its index on the tape it was gathered from.
pub fn BoxLeaf(comptime Error: type, comptime Outer: type) type {
    return struct {
        context: Context,
        nodes: []const u32,

        pub const Around = Outer.Around;
        const Context = Outer.Context;

        pub fn size(leaf: @This(), node: Tape.Node, width: ?f32) Error!geometry.Size {
            return Outer.size(leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]), width);
        }

        pub fn baseline(leaf: @This(), node: Tape.Node, width: f32) ?Baselines {
            return leafBaselines(leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]), width);
        }

        pub fn leastWidth(leaf: @This(), node: Tape.Node) Error!?f32 {
            return slotLeastWidth(Error, leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]));
        }

        pub fn sizeAround(leaf: @This(), node: Tape.Node, width: f32, around: []const FloatArea) Error!?geometry.Size {
            return leafSizeAround(Error, leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]), width, around);
        }

        pub fn alignsRows(leaf: @This(), node: Tape.Node) bool {
            return leafAlignsRows(leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]));
        }

        pub const keeps_widths = keepsWidths(Context);
        pub const keeps_rects = keepsRects(Context);

        pub fn isKeepingWidths(leaf: @This()) bool {
            return leaf.context.isKeepingWidths();
        }

        pub fn isKeepingRects(leaf: @This()) bool {
            return leaf.context.isKeepingRects();
        }

        pub fn keepWidth(leaf: @This(), node: Tape.Node, rect: geometry.Rect, padding: geometry.Edges, scale: f32) void {
            leaf.context.keepWidth(@fromBackingInt(leaf.nodes[@backingInt(node)]), rect, padding, scale);
        }

        pub fn keepRect(leaf: @This(), comptime axis: Axis, node: Tape.Node, rect: geometry.Rect) void {
            const at = leaf.nodes[@backingInt(node)];
            // The tape has no element for a box that CSS makes around the
            // parts of a table.
            if (at != css_table.none) leaf.context.keepRect(axis, @fromBackingInt(at), rect);
        }

        pub const corner = if (keepsCorners(Context)) cornerOf else {};

        fn cornerOf(leaf: @This(), node: Tape.Node) *LineCache.Corner {
            return leafCorner(leaf.context, @fromBackingInt(leaf.nodes[@backingInt(node)]));
        }
    };
}

/// Gathers the elements of `tape` that make a box into the tape of boxes of
/// the block scratch, where an element's children are those that make a
/// box, and the children of any of them whose `display` is `contents`, as
/// css-display-3 has it, and the boxes that `needsCopy` found missing around
/// parts of a table. Notes each element whose `display` is `none`, or that a
/// column drops, and that is inside no other, which paint passes over.
fn gatherBoxes(scratch: *Tape.LayoutScratch, tape: *Tape) Allocator.Error!void {
    const is_mended = if (scratch.tables) |tables| tables.missing.items.len + tables.unseen.items.len != 0 else false;
    scratch.block.is_of_paragraphs = if (scratch.paragraphs) |paragraphs| tape == &paragraphs.copy else false;
    return if (is_mended) gatherBoxesOf(true, scratch, tape) else gatherBoxesOf(false, scratch, tape);
}

/// `gatherBoxes` for a tape where `needsCopy` found a box missing or an
/// element that a column drops when `mended` is true, and none otherwise.
fn gatherBoxesOf(comptime mended: bool, scratch: *Tape.LayoutScratch, tape: *Tape) Allocator.Error!void {
    const gpa = scratch.gpa;
    scratch.lacks_boxes = true;
    const kept = &scratch.block;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const parents = nodes.items(.parent);
    const rects = nodes.items(.rect);
    const kinds = nodes.items(.kind);
    const missing: []css_table.Missing = if (mended) scratch.tables.?.missing.items else &.{};
    const unseen: []const u32 = if (mended) scratch.tables.?.unseen.items else &.{};
    // A tape's records need not follow its elements, so each element finds
    // its own through an index.
    const index = &scratch.flexbox_index;
    try index.resize(gpa, nodes.len);
    @memset(index.items, Tape.RareLayout.none);
    for (tape.rare_layouts.items, 0..) |flexbox, i| index.items[flexbox.node] = @intCast(i);

    kept.nodes.clearRetainingCapacity();
    kept.hidden.clearRetainingCapacity();
    try kept.before.resize(gpa, nodes.len + 1);
    var hidden_end: u32 = 0;
    var next: usize = 0;
    var next_unseen: usize = 0;
    for (0..nodes.len) |i| {
        kept.before.items[i] = @intCast(kept.nodes.items.len);
        if (mended) while (next < missing.len and missing[next].inside.at == i) : (next += 1) {
            missing[next].box = @intCast(kept.nodes.items.len);
            // A box that CSS makes reads as what holds it does.
            try kept.nodes.append(gpa, parents[i]);
        };
        const display: style.Display = if (index.items[i] == Tape.RareLayout.none) .flex else tape.rare_layouts.items[index.items[i]].display;
        const is_unseen = mended and next_unseen < unseen.len and unseen[next_unseen] == i;
        if (mended) next_unseen += @intFromBool(is_unseen);
        if (i >= hidden_end and (display == .none or is_unseen)) {
            hidden_end = ends[i];
            try kept.hidden.append(gpa, @intCast(i));
        }
        // A slot whose `display` is `contents` stays, as the leaf that the
        // first element of its view stands in for.
        if (i < hidden_end or (display == .contents and i != 0 and kinds[i] != .slot)) {
            rects[i] = .{};
            continue;
        }
        try kept.nodes.append(gpa, @intCast(i));
    }
    const before = kept.before.items;
    before[nodes.len] = @intCast(kept.nodes.items.len);

    const boxes = &kept.boxes;
    boxes.nodes.clearRetainingCapacity();
    boxes.rare_layouts.clearRetainingCapacity();
    boxes.grids.clearRetainingCapacity();
    try boxes.nodes.ensureTotalCapacity(gpa, kept.nodes.items.len);
    next = 0;
    for (kept.nodes.items, 0..) |node, i| {
        const is_missing = mended and next < missing.len and missing[next].box == i;
        var element = if (is_missing) css_table.missing_element else nodes.get(node);
        element.end = before[if (is_missing) missing[next].inside.limit else element.end];
        if (mended) {
            next += @intFromBool(is_missing);
            element.parent = @intCast(i -| 1);
            if (i != 0) {
                while (boxes.nodes.items(.end)[element.parent] <= i) element.parent = boxes.nodes.items(.parent)[element.parent];
            }
        } else {
            var parent = element.parent;
            while (before[parent + 1] == before[parent]) parent = parents[parent];
            element.parent = before[parent];
        }
        boxes.nodes.appendAssumeCapacity(element);
    }
    // An element's own box is the last one made at it.
    for (tape.rare_layouts.items) |flexbox| {
        if (before[flexbox.node + 1] == before[flexbox.node]) continue;
        var copy = flexbox;
        copy.node = before[flexbox.node + 1] - 1;
        try boxes.rare_layouts.append(gpa, copy);
    }
    for (missing) |box| try boxes.rare_layouts.append(gpa, .{ .node = box.box, .display = box.display });
    for (tape.grids.items) |record| {
        if (before[record.node + 1] == before[record.node]) continue;
        var copy = record;
        copy.node = before[record.node + 1] - 1;
        try boxes.grids.append(gpa, copy);
    }
    try boxes.copyDirections(gpa, tape, .{ .nodes = kept.nodes.items });
    for (missing) |box| kept.nodes.items[box.box] = css_table.none;
    if (scratch.trims_margins) {
        @memset(index.items[0..boxes.nodes.len], Tape.RareLayout.none);
        for (boxes.rare_layouts.items, 0..) |flexbox, i| index.items[flexbox.node] = @intCast(i);
        margin_trim.apply(boxes, index.items);
    }
}

/// Finds the tables of the tape and builds each, in the tape's table
/// scratch, which it makes the first time, and gives those whose borders
/// collapse the padding they lay out with. Returns the scratch, or null when
/// the tape has no table after all.
noinline fn prepareTables(scratch: *Tape.LayoutScratch, tape: *const Tape, columns: Columns, scale: f32) Allocator.Error!?*css_table.Scratch {
    const tables = try tablesOf(scratch);
    for (columns.rare_layouts) |*record| {
        const layout = &columns.layout[record.node];
        if (!record.has_padding_share and record.hasAddedPadding()) {
            layout.padding = record.declaredPadding(layout.padding);
            record.padding_added = .{};
        }
    }
    const has_table = try css_table.gather(tables, .{
        .kinds = columns.kind,
        .ends = columns.end,
        .layouts = columns.layout,
        .paints = tape.nodes.items(.paint),
        .flexbox = columns.flexbox,
        .rare_layouts = columns.rare_layouts,
        .decors = tape.decors.items,
        .scale = scale,
        .tape = tape,
        .frame = frameOf(scratch),
    }, &.{});
    if (!has_table) return null;
    if (tables.useInsets(columns.layout, columns.flexbox, columns.rare_layouts)) scratch.has_padding_share = true;
    return tables;
}

/// Finds which elements lay out a grid of their own and which are subgrids
/// of the grid they are in, and gathers the items of each grid of its own,
/// its subgrids' items after each subgrid, into the tape's scratch.
fn prepareGrids(scratch: *Tape.LayoutScratch, grids: []Tape.Grid, columns: Columns) Allocator.Error!void {
    const gpa = scratch.gpa;
    for (grids) |*record| record.role = if (record.template != null) .root else .item;
    var subgrids: usize = 0;
    for (grids) |*record| {
        if (record.role != .root) continue;
        subgrids += markSubgrids(columns, record.node);
    }
    scratch.grid_items.clearRetainingCapacity();
    scratch.grid_nodes.clearRetainingCapacity();
    scratch.grid_subgrids.clearRetainingCapacity();
    // Items point at their subgrids, which must not move.
    try scratch.grid_subgrids.ensureTotalCapacity(gpa, subgrids);
    var layouts: u32 = 0;
    for (grids) |*record| {
        if (record.role != .root) continue;
        record.layout = layouts;
        layouts += 1;
        record.first = @intCast(scratch.grid_items.items.len);
        try appendGridItems(scratch, columns, record.node, record.template.?.stackingAxis(.{}));
        record.last = @intCast(scratch.grid_items.items.len);
    }
    while (scratch.grid_layouts.items.len < layouts) try scratch.grid_layouts.append(gpa, .empty);
    for (grids) |*record| {
        if (record.role == .root) scratch.grid_layouts.items[record.layout].is_reversed = .{ columns.rareLayoutOf(record.node).is_rtl, false };
    }
}

/// Marks the children of grid `n` that are subgrids, and theirs, and
/// returns how many there are.
fn markSubgrids(columns: Columns, n: usize) usize {
    var count: usize = 0;
    var c = n + 1;
    while (c < columns.end[n]) : (c = columns.end[c]) {
        const record = columns.gridOf(c) orelse continue;
        if (record.template == null or !record.subgrid.isAny()) continue;
        // A box that containment gives a formatting context of its own is no
        // subgrid (css-grid-2 §9).
        if (columns.rareLayoutOf(c).contain.isIndependent()) continue;
        record.role = .subgrid;
        count += 1 + markSubgrids(columns, c);
    }
    return count;
}

/// Appends the children of grid `n` as items, each subgrid followed by its
/// own items. `stacking` is the axis that `n` stacks them along, or null.
fn appendGridItems(scratch: *Tape.LayoutScratch, columns: Columns, n: usize, stacking: ?css_grid.Axis) Allocator.Error!void {
    const gpa = scratch.gpa;
    const container = columns.gridOf(n).?;
    const is_reversed: [2]bool = .{ columns.rareLayoutOf(n).is_rtl, container.is_upward };
    const template = container.template.?;
    const across = if (container.is_turned) template.align_items else template.justify_items;
    const shares_columns = across == .baseline or across == .last_baseline;
    var c = n + 1;
    while (c < columns.end[n]) : (c = columns.end[c]) {
        const index = scratch.grid_items.items.len;
        try scratch.grid_items.append(gpa, gridItem(columns, c));
        scratch.grid_items.items[index].is_in_reversed = is_reversed;
        const item = &scratch.grid_items.items[index];
        if (container.is_turned) item.turn(container.is_right_to_left);
        item.may_share_columns = shares_columns or item.justify_self == .baseline or item.justify_self == .last_baseline;
        try scratch.grid_nodes.append(gpa, @intCast(c));
        if (!columns.isSubgrid(c)) continue;
        const record = columns.gridOf(c).?;
        const padding = columns.layout[c].padding;
        const subgrid = scratch.grid_subgrids.addOneAssumeCapacity();
        subgrid.* = .{
            .template = if (record.is_turned) record.template.?.turned(record.subgrid, record.is_right_to_left) else record.template.?.*,
            .columns = if (record.is_turned) record.subgrid.rows else record.subgrid.columns,
            .rows = if (record.is_turned) record.subgrid.columns else record.subgrid.rows,
            .insets = .{ .top = padding.top, .right = padding.right, .bottom = padding.bottom, .left = padding.left },
        };
        const own_stacking = if (stacking != null or subgrid.template.lanes != null) stacking: {
            @branchHint(.unlikely);
            break :stacking css_grid_lanes.join(subgrid, stacking);
        } else null;
        try appendGridItems(scratch, columns, c, own_stacking);
        subgrid.count = @intCast(scratch.grid_items.items.len - index - 1);
        scratch.grid_items.items[index].subgrid = subgrid;
    }
}

/// What element `c` declares as a grid item, in the terms of `grid`: its
/// place, its alignment, and its sizes as a border box.
fn gridItem(columns: Columns, c: usize) css_grid.Item {
    const layout = &columns.layout[c];
    const flexbox = columns.rareLayoutOf(c);
    const lengths = columns.lengthsOf(flexbox);
    const record = columns.gridOf(c);
    var item: css_grid.Item = .{
        .order = flexbox.order,
        .align_self = css_alignment.inGrid(flexbox.align_self),
        .is_reversed = .{ flexbox.is_rtl, false },
        .margin = .{
            .top = gridMargin(flexbox, lengths, .top),
            .right = gridMargin(flexbox, lengths, .right),
            .bottom = gridMargin(flexbox, lengths, .bottom),
            .left = gridMargin(flexbox, lengths, .left),
        },
        .padding = .{ layout.padding.left + layout.padding.right, layout.padding.top + layout.padding.bottom },
        .is_scroll_container = layout.scroll != .none or flexbox.context == .scroll_container,
        .has_ratio = flexbox.aspect_ratio > 0,
        .is_replaced = flexbox.isReplaced(),
    };
    if (record) |own| {
        item.column = own.column;
        item.row = own.row;
        item.justify_self = own.justify_self;
        item.is_reversed[1] = own.is_upward;
    }
    const padding = layout.padding;
    const across = boxExtra(flexbox, padding.left + padding.right);
    const down = boxExtra(flexbox, padding.top + padding.bottom);
    gridSizing(.horizontal, layout, flexbox, lengths, across, &item.width, &item.min_width, &item.max_width);
    gridSizing(.vertical, layout, flexbox, lengths, down, &item.height, &item.min_height, &item.max_height);
    return item;
}

/// A length of `style` as `grid` takes it, with `extra` added to a fixed
/// one and to a percent, which `offset` adds to as well.
fn gridLength(length: style.Length, offset: f32, extra: f32) css_grid.Length {
    return switch (length) {
        .auto => .auto,
        .fixed => |value| .{ .fixed = value + extra },
        .percent => |fraction| if (offset + extra == 0) .{ .percent = fraction } else .{ .mixed = .{ .percent = fraction, .px = offset + extra } },
        .min_content => .min_content,
        .max_content => .max_content,
        .fit_content => css_grid.Length.fit_content_stretch,
    };
}

/// `length`, `auto` or a size of content, as the `calc-size()` that
/// `lengths` have for `which` makes it, of a border box that holds `extra`
/// more than it says, or as it is where they have none.
fn gridCalculated(comptime which: style.Calculations.Name, lengths: *const style.Lengths, length: css_grid.Length, extra: f32) css_grid.Length {
    if (!lengths.calculations.isOverContent(which)) return length;
    return .{ .calculated = .{
        .over = switch (length) {
            .min_content => .min_content,
            .max_content => .max_content,
            .fit_content => .fit_content,
            .auto, .fixed, .percent, .mixed, .calculated => .auto,
        },
        .extra = extra,
        .calculation = @field(lengths.calculations, @tagName(which)).?,
    } };
}

/// The margin of `flexbox` on `side` as `grid` takes it.
fn gridMargin(flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, comptime side: Side) css_grid.Length {
    const name = @tagName(side);
    if (@field(lengths.calculations.margin, name)) |calculation| return .{ .mixed = .{ .percent = css_grid.Length.Mixed.of_either_sign, .px = 0, .calculation = calculation } };
    return gridLength(@field(flexbox.margin, name), @field(lengths.margin, name), 0);
}

/// The percent `which` of `flexbox` along `axis` as `grid` takes it, with
/// `extra` and what `lengths` say it adds. A size that stretches is the
/// area less what `addedTo` takes off it.
fn gridPercent(comptime axis: Axis, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, fraction: f32, extra: f32) css_grid.Length {
    if (@field(lengths.calculations, @tagName(which))) |calculation| {
        if (calculation.over() == .stretch and calculation.* == .mix) return .{ .calculated = .{ .over = .stretch, .extra = extra, .calculation = calculation } };
        if (calculation.* == .stretch) return .{ .mixed = .{ .percent = 1, .px = addedTo(axis, which, flexbox, lengths, 0, extra) + extra } };
        return .{ .mixed = .{ .percent = 0, .px = extra, .calculation = calculation } };
    }
    return gridLength(.{ .percent = fraction }, @field(lengths, @tagName(which)), extra);
}

/// The limit `which` of `flexbox` along `axis` as `grid` takes it.
fn gridLimit(comptime axis: Axis, comptime which: style.Calculations.Name, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, extra: f32) css_grid.Length {
    const length = @field(flexbox, @tagName(which));
    return switch (length) {
        .percent => |fraction| gridPercent(axis, which, flexbox, lengths, fraction, extra),
        .fixed => gridLength(length, 0, extra),
        .auto, .min_content, .max_content, .fit_content => gridCalculated(which, lengths, gridLength(length, 0, extra), extra),
    };
}

/// `calculation` where it is the limit of a `fit-content()`, or null.
fn fitLimitOf(calculation: ?*const style.Calculation) ?*const style.Calculation {
    const found = calculation orelse return null;
    return if (found.* == .limit) found else null;
}

/// An item's size along `axis` and its limits from zui's sizing: `fit`
/// is `auto` within its own limits, `grow` is `auto`, which the grid
/// stretches, `fixed` and `percent` are lengths, and a size of content is
/// one, `fit-content(L)` with its limit of the area.
fn gridSizing(comptime axis: Axis, layout: *const Tape.Layout, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, extra: f32, size: *css_grid.Length, least: *css_grid.Length, most: *css_grid.Length) void {
    const sizing = axis.sizing(layout);
    const which = comptime axis.names().size;
    size.* = switch (sizing) {
        .fit, .grow => gridCalculated(which, lengths, .auto, extra),
        .fixed => |length| .{ .fixed = @max(length, 0) + extra },
        .percent => |fraction| gridPercent(axis, which, flexbox, lengths, fraction, extra),
        .min_content => gridCalculated(which, lengths, .min_content, extra),
        .max_content => gridCalculated(which, lengths, .max_content, extra),
        .fit_content => |limit| if (std.math.isInf(limit.px)) gridCalculated(which, lengths, css_grid.Length.fit_content_stretch, extra) else .{ .fit_content = .{ .percent = limit.percent, .px = limit.px + extra, .calculation = fitLimitOf(@field(lengths.calculations, @tagName(which))) } },
    };
    least.* = gridLimit(axis, axis.names().minimum, flexbox, lengths, extra);
    most.* = gridLimit(axis, axis.names().maximum, flexbox, lengths, extra);
    if (sizing == .fit) {
        if (least.* == .auto and sizing.fit.min > 0) least.* = .{ .fixed = sizing.fit.min };
        if (most.* == .auto and std.math.isFinite(sizing.fit.max)) most.* = .{ .fixed = sizing.fit.max };
    }
}

/// What the children of `n` need along `axis`: their sum and the gaps along
/// the direction, and the largest of them across it. Null when a child
/// needs the flexbox code instead, which only a `flexible` pass looks for.
fn contentExtent(comptime flexible: bool, comptime axis: Axis, columns: Columns, n: usize) ?f32 {
    const layout = &columns.layout[n];
    const end = columns.end[n];
    var result: f32 = 0;
    var c = n + 1;
    if (layout.direction == axis.direction()) {
        while (c < end) : (c = columns.end[c]) {
            if (flexible and columns.flexbox[c] != Tape.RareLayout.none) return null;
            if (c != n + 1) result += layout.gap;
            result += axis.extent(&columns.rect[c]).*;
        }
    } else {
        while (c < end) : (c = columns.end[c]) {
            if (flexible and columns.flexbox[c] != Tape.RareLayout.none) return null;
            result = atLeast(result, axis.extent(&columns.rect[c]).*);
        }
    }
    return result;
}

/// The weight by which a child of size `sizing` takes free space.
fn growthOf(sizing: style.Sizing) f32 {
    return switch (sizing) {
        .grow => |weight| @max(weight, 0),
        .fit, .fixed, .percent, .min_content, .max_content, .fit_content => 0,
    };
}

/// `x`, or `least` where that is larger: `@max` for lengths, none of which
/// is NaN. A comparison is one instruction, where `@max` of two variables
/// also handles NaN, which took three more on every element that the
/// passes of rows and columns sized so.
pub inline fn atLeast(x: f32, least: f32) f32 {
    return if (least > x) least else x;
}

/// `x`, or `most` where that is smaller, as `atLeast` is `@max`.
inline fn atMost(x: f32, most: f32) f32 {
    return if (x > most) most else x;
}

/// What to add to an edge along each axis of a flow of `frame` before it is cut to a
/// whole device pixel. An edge halfway between two goes to the right or the lower one
/// on the screen, which is the one before where the axis runs the other way.
pub fn halvesOf(frame: style.WritingMode) [2]f32 {
    const before = 0.5 - wrap.tolerance / 4.0;
    return switch (frame) {
        .horizontal_tb, .vertical_lr => .{ 0.5, 0.5 },
        .vertical_rl, .sideways_rl => .{ 0.5, before },
        .sideways_lr => .{ before, 0.5 },
    };
}

/// Puts the edges of `rect` along `axis` on device pixels, each `pixel` long.
/// `half` is added before each is cut, so it says where one that is halfway goes.
inline fn snap(comptime axis: Axis, rect: *geometry.Rect, scale: f32, pixel: f32, half: f32) void {
    const start = axis.position(rect).*;
    // As one vector, the two edges take three instructions fewer.
    const edges: Edges = .{ start, start + axis.extent(rect).* };
    const snapped = @floor(edges * @as(Edges, @splat(scale)) + @as(Edges, @splat(half))) * @as(Edges, @splat(pixel));
    axis.position(rect).* = snapped[0];
    axis.extent(rect).* = snapped[1] - snapped[0];
}

/// The two edges of a rectangle along one axis.
const Edges = @Vector(2, f32);

/// The root has no parent, so `available` stands in for a parent's content
/// box. `offset` is what a percent adds, `left_out` the padding that a
/// `content_box` one leaves out, and `padding` the least it gives. Only the
/// arms that read the bound test it.
fn rootExtent(sizing: style.Sizing, offset: f32, available: f32, measured: f32, content: f32, left_out: f32, padding: f32) f32 {
    return switch (sizing) {
        .fit, .fixed, .min_content, .max_content, .fit_content => measured,
        .grow => if (std.math.isFinite(available)) @max(available, 0) else content,
        .percent => |fraction| if (std.math.isFinite(available)) atLeast(fraction * available + offset + left_out, padding) else content,
    };
}

/// What `arrangeAlong` made of the children of an element.
const Arrangement = enum {
    fits,
    /// A growing child of a row has less of it than its content needs, or
    /// the children run past its width, which `Pass.squeezeRow` then shares
    /// out. Never down.
    overflows,
    /// The size of a child is a percent, and no child has been placed.
    has_share,
};

/// Sizes and places the children of `n` along its direction, in a content
/// box that starts at `start` and is `inner` long. It takes a child whose
/// size is a percent only with `takes_shares`: such a size is no less than
/// the padding, and reading that costs every other child an instruction.
///
/// A child here has no rare layout record, so its size is no size of
/// content: `style.Box.hasRareLayout`, `Style.nextRecords` of the cascade
/// and `shownSizing` of animation.zig give a record to every element with
/// one. Those arms are unreachable here, which leaves LLVM switches of four
/// sizes, about 3,000 instructions less on a rebuild of a small grid.
fn arrangeAlong(comptime axis: Axis, comptime takes_shares: bool, columns: Columns, n: usize, start: f32, inner: f32) Arrangement {
    const layout = &columns.layout[n];
    const end = columns.end[n];

    var count: u32 = 0;
    // What the gaps and the children that do not grow take.
    var taken: f32 = 0;
    var weight: f32 = 0;
    // What a unit of weight is worth where every growing child holds its
    // content.
    var least_unit: f32 = 0;
    var c = n + 1;
    while (c < end) : (c = columns.end[c]) {
        const extent = axis.extent(&columns.rect[c]);
        if (count > 0) taken += layout.gap;
        count += 1;
        switch (axis.sizing(&columns.layout[c])) {
            .fit, .fixed => taken += extent.*,
            .min_content, .max_content, .fit_content => unreachable,
            .percent => |fraction| {
                if (!takes_shares) return .has_share;
                const padding = columns.layout[c].padding;
                extent.* = atLeast(fraction * inner, axis.leading(padding) + axis.trailing(padding));
                taken += extent.*;
            },
            .grow => |w| if (w > 0) {
                weight += w;
                least_unit = atLeast(least_unit, extent.* / w);
            } else {
                taken += extent.*;
            },
        }
    }
    const free = @max(inner - taken, 0);

    // The length one unit of weight is worth.
    var unit: f32 = 0;
    var offset: f32 = 0;
    var between = layout.gap;
    if (weight > 0) {
        unit = free / weight;
        // Any less, and a child keeps its content.
        if (least_unit > unit) {
            if (axis == .horizontal) return .overflows;
            unit = shareUnit(axis, columns, n, free, unit);
        }
    } else switch (layout.align_main) {
        .start => {},
        .center => offset = free / 2,
        .end => offset = free,
        .space_between => if (count > 1) {
            between += free / @as(f32, @floatFromInt(count - 1));
        },
        .space_around => {
            offset = free / @as(f32, @floatFromInt(count)) / 2;
            between += free / @as(f32, @floatFromInt(count));
        },
        .space_evenly => {
            offset = free / @as(f32, @floatFromInt(count + 1));
            between += free / @as(f32, @floatFromInt(count + 1));
        },
        // `style.Box.hasRareLayout` takes a container with any other.
        else => unreachable,
    }

    var cursor = start + offset;
    c = n + 1;
    while (c < end) : (c = columns.end[c]) {
        const rect = &columns.rect[c];
        const extent = axis.extent(rect);
        switch (axis.sizing(&columns.layout[c])) {
            .grow => |w| if (w > 0) {
                extent.* = atLeast(extent.*, unit * w);
            },
            .fit, .fixed, .percent => {},
            .min_content, .max_content, .fit_content => unreachable,
        }
        axis.position(rect).* = cursor;
        cursor += extent.* + between;
    }
    // Children that run past the far edge have no free space, so `between`
    // is the gap.
    return if (axis == .horizontal and cursor - between > start + inner + wrap.tolerance) .overflows else .fits;
}

/// `arrangeAlong` where the size of a child is a percent.
noinline fn arrangeShares(comptime axis: Axis, columns: Columns, n: usize, start: f32, inner: f32) Arrangement {
    return arrangeAlong(axis, true, columns, n, start, inner);
}

/// The length one unit of weight is worth once the growing children of `n`
/// whose share would be smaller than their extent have kept their extent
/// and left `free` to the others. `unit` is the length before any has.
///
/// A child that keeps its extent makes the unit smaller, so it never comes
/// back, and each round but the last takes at least one child out.
fn shareUnit(comptime axis: Axis, columns: Columns, n: usize, free: f32, unit: f32) f32 {
    const end = columns.end[n];
    var result = unit;
    var kept: u32 = 0;
    while (true) {
        var rest = free;
        var rest_weight: f32 = 0;
        var keeping: u32 = 0;
        var c = n + 1;
        while (c < end) : (c = columns.end[c]) {
            switch (axis.sizing(&columns.layout[c])) {
                .grow => |w| if (w > 0) {
                    const minimum = axis.extent(&columns.rect[c]).*;
                    if (minimum > result * w) {
                        rest -= minimum;
                        keeping += 1;
                    } else {
                        rest_weight += w;
                    }
                },
                .fit, .fixed, .percent => {},
                .min_content, .max_content, .fit_content => unreachable,
            }
        }
        if (keeping <= kept) return result;
        kept = keeping;
        result = if (rest_weight > 0) @max(rest, 0) / rest_weight else 0;
    }
}

/// Sizes and places the children of `n` across its direction, in a content
/// box that starts at `start` and is `inner` long. It stops and returns
/// true at a child that fits its content and is wider than the box, which
/// `Pass.fitAcrossStack` then fits to it as it places them all. Down, none
/// calls for it.
fn arrangeAcross(comptime axis: Axis, columns: Columns, n: usize, start: f32, inner: f32) bool {
    const layout = &columns.layout[n];
    const end = columns.end[n];
    var c = n + 1;
    while (c < end) : (c = columns.end[c]) {
        const rect = &columns.rect[c];
        const extent = axis.extent(rect);
        switch (axis.sizing(&columns.layout[c])) {
            .fixed => {},
            // A child here has no size of content, as `arrangeAlong` says.
            .min_content, .max_content, .fit_content => unreachable,
            .fit => |fit| {
                if (layout.align_cross == .stretch) extent.* = atLeast(extent.*, atMost(inner, fit.max));
                if (axis == .horizontal and extent.* > inner) {
                    @branchHint(.unlikely);
                    return true;
                }
            },
            .grow => extent.* = atLeast(inner, 0),
            .percent => |fraction| {
                const padding = columns.layout[c].padding;
                extent.* = atLeast(fraction * inner, axis.leading(padding) + axis.trailing(padding));
            },
        }
        const free = @max(inner - extent.*, 0);
        axis.position(rect).* = start + switch (layout.align_cross) {
            .start, .stretch => 0,
            .center => free / 2,
            .end => free,
            // `style.Box.hasRareLayout` takes a parent with any other.
            else => unreachable,
        };
    }
    return false;
}

test {
    _ = block;
    _ = css_alignment;
    _ = css_columns;
    _ = css_float;
    _ = css_grid_area;
    _ = css_grid_lanes;
    _ = css_fragments;
    _ = leaf_callback;
}

/// Appends an element to a tape built by hand, in declaration order, and
/// returns it. A null `parent` makes the root.
fn append(tape: *Tape, kind: Tape.Kind, parent: ?Tape.Node, box: style.Box) !Tape.Node {
    const index: u32 = @intCast(tape.nodes.len);
    const parent_index = if (parent) |p| @backingInt(p) else index;
    assert((parent == null) == (index == 0));
    try tape.nodes.append(std.testing.allocator, .{
        .kind = kind,
        .parent = parent_index,
        .end = index + 1,
        .key = @fromBackingInt(index),
        .layout = .{
            .direction = box.direction,
            .align_main = box.align_main,
            .align_cross = box.align_cross,
            .width = box.width,
            .height = box.height,
            .padding = box.insets(),
            .gap = box.gap,
            .scroll = box.scroll,
        },
        .paint = .{
            .background = box.background,
            .border_color = box.border.color,
            .border_widths = box.border.widths,
            .radius = box.radius,
        },
        .payload = 0,
        .rect = stale,
    });
    if (box.hasRareLayout()) try tape.appendRareLayout(std.testing.allocator, .init(index, box), box.lengths);
    const ends = tape.nodes.items(.end);
    const parents = tape.nodes.items(.parent);
    var ancestor = parent_index;
    while (true) : (ancestor = parents[ancestor]) {
        // Declaration order: the new element comes right after the last
        // descendant of each of its ancestors.
        assert(ancestor == index or ends[ancestor] == index);
        ends[ancestor] = index + 1;
        if (ancestor == 0) break;
    }
    return @fromBackingInt(index);
}

/// A rectangle that no test expects, so that one layout forgot shows.
const stale: geometry.Rect = .{
    .x = std.math.nan(f32),
    .y = std.math.nan(f32),
    .w = std.math.nan(f32),
    .h = std.math.nan(f32),
};

/// For a tape with no slot.
fn noLeaf(_: void, _: Tape.Node, _: ?f32) Allocator.Error!geometry.Size {
    unreachable;
}

/// Lays out a tape that has no slot, and then its mirror image across the
/// diagonal, which must come out as the mirror image of its rectangles.
/// Only a slot, a baseline, a percent margin, an aspect ratio and a percent
/// size in a parent that fits tell one axis from the other, so every other
/// rule a test checks this way holds along both. Each of the two is laid
/// out once more with every element given a flexbox of defaults, which
/// sends every container through the flexbox code, and must come out the
/// same: rows and columns are what flexbox does with them.
fn runBothWays(tape: *Tape, space: Space) !geometry.Size {
    const gpa = std.testing.allocator;
    const size = try runAsFlexbox(tape, space);

    var mirror: Tape = .{ .nodes = try tape.nodes.clone(gpa) };
    defer mirror.deinit(gpa);
    for (tape.rare_layouts.items) |*flexbox| try mirror.appendRareLayout(gpa, flexbox.*, tape.lengthsOf(flexbox));
    @memset(mirror.nodes.items(.rect), stale);
    for (mirror.nodes.items(.layout)) |*layout| {
        layout.direction = switch (layout.direction) {
            .row => .column,
            .column => .row,
        };
        std.mem.swap(style.Sizing, &layout.width, &layout.height);
        layout.scroll = switch (layout.scroll) {
            .vertical => .horizontal,
            .horizontal => .vertical,
            .none, .both => layout.scroll,
        };
        const padding = layout.padding;
        layout.padding = .{ .top = padding.left, .right = padding.bottom, .bottom = padding.right, .left = padding.top };
    }
    for (mirror.rare_layouts.items) |*flexbox| {
        std.mem.swap(style.Length, &flexbox.min_width, &flexbox.min_height);
        std.mem.swap(style.Length, &flexbox.max_width, &flexbox.max_height);
        const margin = flexbox.margin;
        flexbox.margin = .{ .top = margin.left, .right = margin.bottom, .bottom = margin.right, .left = margin.top };
    }
    const mirror_size = try runAsFlexbox(&mirror, .{ .width = space.height, .height = space.width, .scale = space.scale });

    try std.testing.expectEqual(geometry.Size{ .w = size.h, .h = size.w }, mirror_size);
    for (tape.nodes.items(.rect), mirror.nodes.items(.rect)) |rect, mirrored| {
        try std.testing.expectEqual(geometry.Rect{ .x = rect.y, .y = rect.x, .w = rect.h, .h = rect.w }, mirrored);
    }
    return size;
}

/// Lays out a tape that has no slot, and then a copy in which every element
/// that declared no flexbox has one of defaults, which must come out the
/// same.
fn runAsFlexbox(tape: *Tape, space: Space) !geometry.Size {
    const gpa = std.testing.allocator;
    const size = try run(Allocator.Error, tape, space, {}, noLeaf);

    var forced: Tape = .{ .nodes = try tape.nodes.clone(gpa) };
    defer forced.deinit(gpa);
    for (tape.rare_layouts.items) |*flexbox| try forced.appendRareLayout(gpa, flexbox.*, tape.lengthsOf(flexbox));
    @memset(forced.nodes.items(.rect), stale);
    var declared: std.bit_set.Dynamic = try .initEmpty(gpa, forced.nodes.len);
    defer declared.deinit(gpa);
    for (forced.rare_layouts.items) |flexbox| declared.set(flexbox.node);
    for (0..forced.nodes.len) |i| {
        if (!declared.isSet(i)) try forced.appendRareLayout(gpa, .{ .node = @intCast(i) }, null);
    }
    const forced_size = try run(Allocator.Error, &forced, space, {}, noLeaf);
    try std.testing.expectEqual(size, forced_size);
    try std.testing.expectEqualSlices(geometry.Rect, tape.nodes.items(.rect), forced.nodes.items(.rect));
    return size;
}

fn fixed(width: f32, height: f32) style.Box {
    return .{ .width = .{ .fixed = width }, .height = .{ .fixed = height } };
}

fn expectRects(expected: []const geometry.Rect, tape: Tape) !void {
    try std.testing.expectEqualSlices(geometry.Rect, expected, tape.nodes.items(.rect));
}

test "a column of fixed boxes with padding and gap" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .padding = .{ .top = 10, .right = 20, .bottom = 30, .left = 40 }, .gap = 5 });
    _ = try append(&tape, .box, root, fixed(100, 20));
    _ = try append(&tape, .box, root, fixed(60, 30));
    _ = try append(&tape, .box, root, fixed(80, 10));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The root fits: 40 + 100 + 20 wide, and 10 + 20 + 5 + 30 + 5 + 10 + 30 high.
    try std.testing.expectEqual(geometry.Size{ .w = 160, .h = 110 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 160, .h = 110 },
        .{ .x = 40, .y = 10, .w = 100, .h = 20 },
        .{ .x = 40, .y = 35, .w = 60, .h = 30 },
        .{ .x = 40, .y = 70, .w = 80, .h = 10 },
    }, tape);
}

test "grow shares the free space by weight" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
    _ = try append(&tape, .box, root, .{ .width = .{ .grow = 1 }, .height = .fill });
    _ = try append(&tape, .box, root, fixed(50, 20));
    _ = try append(&tape, .box, root, .{ .width = .{ .grow = 3 }, .height = .{ .fixed = 20 } });

    const size = try runBothWays(&tape, .{ .width = 400, .height = 100 });

    // The content box is 380 wide. The fixed box and two gaps leave 310,
    // which is 77.5 for each unit of weight. The edge at 87.5 snaps to 88.
    try std.testing.expectEqual(geometry.Size{ .w = 400, .h = 100 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 400, .h = 100 },
        .{ .x = 10, .y = 10, .w = 78, .h = 80 },
        .{ .x = 98, .y = 10, .w = 50, .h = 20 },
        .{ .x = 158, .y = 10, .w = 232, .h = 20 },
    }, tape);
}

test "a growing child keeps at least its content" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 300 }, .height = .{ .fixed = 40 } });
    const wide = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, wide, fixed(200, 10));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // A third of 300 is less than the first child's content, so it keeps
    // 200 and the other two share the 100 that is left.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 40 },
        .{ .x = 0, .y = 0, .w = 200, .h = 40 },
        .{ .x = 0, .y = 0, .w = 200, .h = 10 },
        .{ .x = 200, .y = 0, .w = 50, .h = 40 },
        .{ .x = 250, .y = 0, .w = 50, .h = 40 },
    }, tape);
}

test "growing children leave the sharing one at a time" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(300, 10);
    box.direction = .row;
    const root = try append(&tape, .box, null, box);
    const first = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, first, fixed(150, 10));
    const second = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });
    _ = try append(&tape, .box, second, fixed(80, 10));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // A third of 300 is 100, which only the first child's content exceeds.
    // Without it the other two would get 75 each, and now the second
    // child's content exceeds that. The third takes the 70 that is left.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 10 },
        .{ .x = 0, .y = 0, .w = 150, .h = 10 },
        .{ .x = 0, .y = 0, .w = 150, .h = 10 },
        .{ .x = 150, .y = 0, .w = 80, .h = 10 },
        .{ .x = 150, .y = 0, .w = 80, .h = 10 },
        .{ .x = 230, .y = 0, .w = 70, .h = 10 },
    }, tape);
}

test "a weight of zero takes no share" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 20);
    box.direction = .row;
    box.align_main = .end;
    const root = try append(&tape, .box, null, box);
    const child = try append(&tape, .box, root, .{ .width = .{ .grow = 0 } });
    _ = try append(&tape, .box, child, fixed(30, 20));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The child keeps its content, and since nothing grows, the alignment
    // places it.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 70, .y = 0, .w = 30, .h = 20 },
        .{ .x = 70, .y = 0, .w = 30, .h = 20 },
    }, tape);
}

test "percent and grow share a row" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(200, 10);
    box.direction = .row;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, .{ .width = .{ .percent = 0.25 }, .height = .fill });
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 10 },
        .{ .x = 0, .y = 0, .w = 50, .h = 10 },
        .{ .x = 50, .y = 0, .w = 150, .h = 10 },
    }, tape);
}

test "a share of a width that fits counts as its content, and one of a height that fits is auto (css-sizing-3 §5.2.1, CSS 2.2 §10.5)" {
    const half: style.Sizing = .{ .percent = 0.5 };
    for ([_]style.Direction{ .row, .column }) |direction| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .direction = direction, .gap = 10 });
        _ = try append(&tape, .box, root, fixed(20, 20));
        const share = try append(&tape, .box, root, .{ .width = half, .height = half, .flex = .{ .shrink = 1 } });
        _ = try append(&tape, .box, share, fixed(40, 5));

        const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

        // The root counts the 40 inside the share, which then takes half of
        // the root's width and overflows by the rest.
        const rects = tape.nodes.items(.rect);
        switch (direction) {
            .row => {
                try std.testing.expectEqual(geometry.Size{ .w = 70, .h = 20 }, size);
                try std.testing.expectEqual(geometry.Rect{ .x = 30, .w = 35, .h = 5 }, rects[@backingInt(share)]);
            },
            .column => {
                try std.testing.expectEqual(geometry.Size{ .w = 40, .h = 35 }, size);
                try std.testing.expectEqual(geometry.Rect{ .y = 30, .w = 20, .h = 5 }, rects[@backingInt(share)]);
            },
        }
    }
}

test "a least width of a percent and a length counts as the length for the content of its container (css-sizing-3 §5.2.1)" {
    const Fits = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *@import("Ui.zig"), _: Props) !void {
            const root = ui.open(.{ .align_cross = .start });
            defer ui.close(root);
            inline for (.{ .block, .flex, .table }, 0..) |display, i| {
                const outer = ui.open(.{ .id = .index(2 * i), .display = display });
                defer ui.close(outer);
                ui.close(ui.open(.{ .id = .index(2 * i + 1), .classes = comptime &.{.fromName("least")}, .display = .block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 5 } }));
            }
        }
    };
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(std.testing.allocator, std.testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Fits, .{}, .{ .size = .{ .w = 300, .h = 100 }, .sheet = ".least { min-width: calc(80px + 10%) }" });
    for (0..3) |i| {
        try std.testing.expectEqual(80, (try driver.find(.{ .id = .index(2 * i) })).rect.w);
        try std.testing.expectEqual(88, (try driver.find(.{ .id = .index(2 * i + 1) })).rect.w);
    }
}

test "a slot of a percent width counts as its content in a row that fits it, with a flexbox and without (css-sizing-3 §5.2.1)" {
    for ([_]style.Flex{ .{}, .{ .shrink = 1 } }) |flex| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .direction = .row, .gap = 10 });
        _ = try append(&tape, .box, root, fixed(20, 20));
        const share = try append(&tape, .slot, root, .{ .width = .{ .percent = 0.5 }, .flex = flex });
        var calls: [4]Paragraph.Call = undefined;
        var paragraph: Paragraph = .{ .line = .{ .w = 40, .h = 5 }, .calls = .initBuffer(&calls) };

        const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

        // The root counts the 40 of the line, and the slot takes half of the
        // root's 70, where the line breaks once.
        try std.testing.expectEqual(geometry.Size{ .w = 70, .h = 20 }, size);
        try std.testing.expectEqual(geometry.Rect{ .x = 30, .w = 35, .h = 10 }, tape.nodes.items(.rect)[@backingInt(share)]);
    }
}

test "a leaf of a percent width alone in an endless space is as wide as its content, with a flexbox and without" {
    for ([_]style.Flex{ .{}, .{ .shrink = 1 } }) |flex| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        _ = try append(&tape, .slot, null, .{ .width = .{ .percent = 0.5 }, .padding = .all(3), .flex = flex });
        var calls: [2]Paragraph.Call = undefined;
        var paragraph: Paragraph = .{ .line = .{ .w = 40, .h = 5 }, .calls = .initBuffer(&calls) };

        const size = try run(Allocator.Error, &tape, .{ .width = std.math.inf(f32), .height = 600 }, &paragraph, Paragraph.leafSize);

        try std.testing.expectEqual(geometry.Size{ .w = 46, .h = 11 }, size);
    }
}

test "percent is a fraction of the parent's content box" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .percent = 0.5 }, .height = .{ .percent = 1 }, .padding = .all(20) });
    _ = try append(&tape, .box, root, .{ .width = .{ .percent = 0.25 }, .height = .{ .percent = 0.5 } });
    _ = try append(&tape, .box, root, .{ .width = .{ .percent = 0.75 }, .height = .{ .percent = 1 } });

    const size = try runBothWays(&tape, .{ .width = 880, .height = 240 });

    // The root is half of 880 wide, and its content box is 400 by 200.
    try std.testing.expectEqual(geometry.Size{ .w = 440, .h = 240 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 440, .h = 240 },
        .{ .x = 20, .y = 20, .w = 100, .h = 100 },
        .{ .x = 120, .y = 20, .w = 300, .h = 200 },
    }, tape);
}

test "fit wraps its children and their padding" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .padding = .all(4), .gap = 6 });
    const column = try append(&tape, .box, root, .{ .padding = .symmetric(3, 2), .gap = 1 });
    _ = try append(&tape, .box, column, fixed(30, 10));
    _ = try append(&tape, .box, column, fixed(50, 20));
    _ = try append(&tape, .box, root, fixed(20, 60));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The column is 3 + 50 + 3 wide and 2 + 10 + 1 + 20 + 2 high. The root
    // is 4 + 56 + 6 + 20 + 4 wide, and as high as its taller child and
    // padding.
    try std.testing.expectEqual(geometry.Size{ .w = 90, .h = 68 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 90, .h = 68 },
        .{ .x = 4, .y = 4, .w = 56, .h = 35 },
        .{ .x = 7, .y = 6, .w = 30, .h = 10 },
        .{ .x = 7, .y = 17, .w = 50, .h = 20 },
        .{ .x = 66, .y = 4, .w = 20, .h = 60 },
    }, tape);
}

test "fit stays between its min and max" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .gap = 10 });
    const small = try append(&tape, .box, root, .{
        .width = .{ .fit = .{ .min = 100 } },
        .height = .{ .fit = .{ .min = 50 } },
    });
    _ = try append(&tape, .box, small, fixed(30, 20));
    const large = try append(&tape, .box, root, .{
        .width = .{ .fit = .{ .max = 40 } },
        .height = .{ .fit = .{ .max = 15 } },
    });
    _ = try append(&tape, .box, large, fixed(70, 30));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The child of the second box is larger than the box may be, and
    // overflows it.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 75 },
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 0, .y = 0, .w = 30, .h = 20 },
        .{ .x = 0, .y = 60, .w = 40, .h = 15 },
        .{ .x = 0, .y = 60, .w = 70, .h = 30 },
    }, tape);
}

test "align_main places children in the free space" {
    const Case = struct { align_main: style.AlignMain, positions: [3]f32 };
    // Three children of 20 with gaps of 5 take 70 of the 100.
    const cases = [_]Case{
        .{ .align_main = .start, .positions = .{ 0, 25, 50 } },
        .{ .align_main = .center, .positions = .{ 15, 40, 65 } },
        .{ .align_main = .end, .positions = .{ 30, 55, 80 } },
        .{ .align_main = .space_between, .positions = .{ 0, 40, 80 } },
    };
    for (cases) |case| {
        for ([_]style.Direction{ .row, .column }) |direction| {
            var tape: Tape = .empty;
            defer tape.deinit(std.testing.allocator);
            var box = fixed(100, 100);
            box.direction = direction;
            box.align_main = case.align_main;
            box.gap = 5;
            const root = try append(&tape, .box, null, box);
            for (0..3) |_| _ = try append(&tape, .box, root, fixed(20, 20));

            _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

            for (case.positions, tape.nodes.items(.rect)[1..]) |position, rect| {
                const expected: geometry.Rect = switch (direction) {
                    .row => .{ .x = position, .y = 0, .w = 20, .h = 20 },
                    .column => .{ .x = 0, .y = position, .w = 20, .h = 20 },
                };
                try std.testing.expectEqual(expected, rect);
            }
        }
    }
}

test "space_between with one child starts at the start" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 100);
    box.direction = .row;
    box.align_main = .space_between;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(20, 20));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 20, .h = 20 },
    }, tape);
}

test "align_main does nothing when a child grows" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 20);
    box.direction = .row;
    box.align_main = .end;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(20, 20));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 0, .y = 0, .w = 20, .h = 20 },
        .{ .x = 20, .y = 0, .w = 80, .h = 20 },
    }, tape);
}

test "align_cross places a child across the direction" {
    const Case = struct { align_cross: style.AlignCross, position: f32, extent: f32 };
    // A child that fits 20 of content, in a content box of 100.
    const cases = [_]Case{
        .{ .align_cross = .start, .position = 0, .extent = 20 },
        .{ .align_cross = .center, .position = 40, .extent = 20 },
        .{ .align_cross = .end, .position = 80, .extent = 20 },
        .{ .align_cross = .stretch, .position = 0, .extent = 100 },
    };
    for (cases) |case| {
        for ([_]style.Direction{ .row, .column }) |direction| {
            var tape: Tape = .empty;
            defer tape.deinit(std.testing.allocator);
            var box = fixed(100, 100);
            box.direction = direction;
            box.align_cross = case.align_cross;
            const root = try append(&tape, .box, null, box);
            const child = try append(&tape, .box, root, .{});
            _ = try append(&tape, .box, child, fixed(20, 20));

            _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

            const expected: geometry.Rect = switch (direction) {
                .row => .{ .x = 0, .y = case.position, .w = 20, .h = case.extent },
                .column => .{ .x = case.position, .y = 0, .w = case.extent, .h = 20 },
            };
            try std.testing.expectEqual(expected, tape.nodes.items(.rect)[1]);
        }
    }
}

test "stretch leaves a fixed child alone and stops at a max" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 100);
    box.direction = .row;
    box.align_cross = .stretch;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(10, 30));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 10 }, .height = .{ .fit = .{ .max = 60 } } });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 10, .h = 30 },
        .{ .x = 10, .y = 0, .w = 10, .h = 60 },
    }, tape);
}

test "a child that grows is as large as its parent across it, and one that stretches keeps its content" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 20);
    box.direction = .row;
    box.align_cross = .stretch;
    const root = try append(&tape, .box, null, box);
    const growing = try append(&tape, .box, root, .{ .height = .fill });
    _ = try append(&tape, .box, growing, fixed(30, 50));
    const stretched = try append(&tape, .box, root, .{});
    _ = try append(&tape, .box, stretched, fixed(30, 40));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 0, .y = 0, .w = 30, .h = 20 },
        .{ .x = 0, .y = 0, .w = 30, .h = 50 },
        .{ .x = 30, .y = 0, .w = 30, .h = 40 },
        .{ .x = 30, .y = 0, .w = 30, .h = 40 },
    }, tape);
}

test "a row that grows across a column wraps at the column's width" {
    const gpa = std.testing.allocator;
    for ([_]style.Sizing{ .fill, .{ .percent = 1 }, .auto }) |width| {
        var tape: Tape = .empty;
        defer tape.deinit(gpa);
        const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 300 } });
        const row = try append(&tape, .box, root, .{ .direction = .row, .wrap = .wrap, .gap = 8, .line_gap = 8, .width = width });
        for (0..3) |_| _ = try append(&tape, .box, row, fixed(130, 20));
        _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });
        try expectRects(&.{
            .{ .w = 300, .h = 48 },
            .{ .w = 300, .h = 48 },
            .{ .w = 130, .h = 20 },
            .{ .x = 138, .w = 130, .h = 20 },
            .{ .y = 28, .w = 130, .h = 20 },
        }, tape);
    }
}

test "children that do not fit overflow" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var box = fixed(100, 30);
    box.direction = .row;
    box.align_main = .center;
    box.align_cross = .center;
    box.gap = 10;
    const root = try append(&tape, .box, null, box);
    _ = try append(&tape, .box, root, fixed(60, 50));
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .{ .fixed = 10 } });
    _ = try append(&tape, .box, root, fixed(60, 10));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // Free space is never negative: the children start at the start on both
    // axes and run past the far edges, and the growing child gets nothing.
    try std.testing.expectEqual(geometry.Size{ .w = 100, .h = 30 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 30 },
        .{ .x = 0, .y = 0, .w = 60, .h = 50 },
        .{ .x = 70, .y = 10, .w = 0, .h = 10 },
        .{ .x = 80, .y = 10, .w = 60, .h = 10 },
    }, tape);
}

test "children that overflow start at the start under every alignment" {
    for ([_]style.AlignMain{ .start, .center, .end, .space_between }) |align_main| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        var box = fixed(100, 20);
        box.direction = .row;
        box.align_main = align_main;
        const root = try append(&tape, .box, null, box);
        _ = try append(&tape, .box, root, fixed(80, 20));
        _ = try append(&tape, .box, root, fixed(80, 20));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 100, .h = 20 },
            .{ .x = 0, .y = 0, .w = 80, .h = 20 },
            .{ .x = 80, .y = 0, .w = 80, .h = 20 },
        }, tape);
    }
}

test "nested rows and columns" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 10 });
    const header = try append(&tape, .box, root, .{ .direction = .row, .width = .fill, .padding = .all(5), .gap = 5, .align_cross = .center });
    _ = try append(&tape, .box, header, fixed(40, 20));
    _ = try append(&tape, .box, header, .{ .width = .fill, .height = .{ .fixed = 10 } });
    _ = try append(&tape, .box, header, fixed(40, 30));
    const body = try append(&tape, .box, root, .{ .direction = .row, .width = .fill, .height = .fill, .gap = 10 });
    const sidebar = try append(&tape, .box, body, .{ .width = .{ .fixed = 100 }, .height = .fill, .gap = 4 });
    _ = try append(&tape, .box, sidebar, .{ .width = .fill, .height = .{ .fixed = 20 } });
    _ = try append(&tape, .box, sidebar, .{ .width = .fill, .height = .{ .fixed = 20 } });
    const main = try append(&tape, .box, body, .{ .width = .fill, .height = .fill, .align_main = .end, .align_cross = .end });
    _ = try append(&tape, .box, main, fixed(50, 25));

    const size = try runBothWays(&tape, .{ .width = 500, .height = 300 });

    try std.testing.expectEqual(geometry.Size{ .w = 500, .h = 300 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 500, .h = 300 },
        // The header is as high as its tallest child and its padding.
        .{ .x = 10, .y = 10, .w = 480, .h = 40 },
        .{ .x = 15, .y = 20, .w = 40, .h = 20 },
        .{ .x = 60, .y = 25, .w = 380, .h = 10 },
        .{ .x = 445, .y = 15, .w = 40, .h = 30 },
        // The body takes what the header and the gap leave of 280.
        .{ .x = 10, .y = 60, .w = 480, .h = 230 },
        .{ .x = 10, .y = 60, .w = 100, .h = 230 },
        .{ .x = 10, .y = 60, .w = 100, .h = 20 },
        .{ .x = 10, .y = 84, .w = 100, .h = 20 },
        .{ .x = 120, .y = 60, .w = 370, .h = 230 },
        .{ .x = 440, .y = 265, .w = 50, .h = 25 },
    }, tape);
}

test "boxes nested a hundred deep" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    var innermost = try append(&tape, .box, null, .{ .padding = .all(1) });
    for (1..100) |_| innermost = try append(&tape, .box, innermost, .{ .padding = .all(1) });
    _ = try append(&tape, .box, innermost, fixed(10, 10));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try std.testing.expectEqual(geometry.Size{ .w = 210, .h = 210 }, size);
    const rects = tape.nodes.items(.rect);
    for (rects[0..100], 0..) |rect, depth| {
        const inset: f32 = @floatFromInt(depth);
        try std.testing.expectEqual(geometry.Rect{ .x = inset, .y = inset, .w = 210 - (2 * inset), .h = 210 - (2 * inset) }, rect);
    }
    try std.testing.expectEqual(geometry.Rect{ .x = 100, .y = 100, .w = 10, .h = 10 }, rects[100]);
}

test "laying out again reads nothing from the time before" {
    const gpa = std.testing.allocator;
    var tape: Tape = .empty;
    defer tape.deinit(gpa);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(7), .gap = 3, .align_cross = .center });
    _ = try append(&tape, .box, root, .{ .width = .fill, .height = .{ .percent = 0.5 } });
    const middle = try append(&tape, .box, root, .{ .padding = .all(2) });
    _ = try append(&tape, .box, middle, fixed(33, 21));
    _ = try append(&tape, .box, root, .{ .width = .{ .grow = 2 }, .height = .fill });

    _ = try runBothWays(&tape, .{ .width = 500, .height = 300 });
    const first = try gpa.dupe(geometry.Rect, tape.nodes.items(.rect));
    defer gpa.free(first);
    _ = try runBothWays(&tape, .{ .width = 641, .height = 479, .scale = 1.25 });
    _ = try runBothWays(&tape, .{ .width = 500, .height = 300 });

    try expectRects(first, tape);
}

test "a border takes layout space between the edge and the padding" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .padding = .all(2), .border = .{ .widths = .all(8), .color = .rgb(0xffffff) } });
    _ = try append(&tape, .box, root, fixed(10, 10));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 30 }, .border = .{ .widths = .all(4) } });
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 30 }, .padding = .all(1), .border = .{ .widths = .all(4) }, .box_sizing = .content_box });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // A fixed size holds the border, unless the box sizes its content box.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 60, .h = 48 },
        .{ .x = 10, .y = 10, .w = 10, .h = 10 },
        .{ .x = 10, .y = 20, .w = 30, .h = 8 },
        .{ .x = 10, .y = 28, .w = 40, .h = 10 },
    }, tape);
}

test "an empty tape has no size" {
    var tape: Tape = .empty;
    try std.testing.expectEqual(geometry.Size{}, try runBothWays(&tape, .{ .width = 800, .height = 600 }));
}

test "a root that grows fits its content where the space has no bound" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .fill, .height = .{ .percent = 0.5 }, .padding = .all(5) });
    _ = try append(&tape, .box, root, fixed(30, 40));

    const size = try runBothWays(&tape, .{ .width = std.math.inf(f32), .height = std.math.inf(f32) });

    try std.testing.expectEqual(geometry.Size{ .w = 40, .h = 50 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 40, .h = 50 },
        .{ .x = 5, .y = 5, .w = 30, .h = 40 },
    }, tape);
}

/// A leaf like a paragraph: it is `line` on one line, and in a narrower
/// width it breaks into as many lines as it needs.
const Paragraph = struct {
    line: geometry.Size,
    calls: std.ArrayList(Call),

    const Call = struct { node: Tape.Node, width: ?f32 };

    fn leafSize(paragraph: *Paragraph, node: Tape.Node, width: ?f32) Allocator.Error!geometry.Size {
        try paragraph.calls.appendBounded(.{ .node = node, .width = width });
        const available = width orelse return paragraph.line;
        return .{
            .w = @min(paragraph.line.w, available),
            .h = @ceil(paragraph.line.w / available) * paragraph.line.h,
        };
    }
};

test "a scroll container that grows takes its share, and its children run past its far edge" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, fixed(100, 100));
    _ = try append(&tape, .box, root, fixed(100, 20));
    const list = try append(&tape, .box, root, .{ .width = .fill, .height = .fill, .padding = .all(4), .gap = 2, .scroll = .vertical });
    for (0..4) |_| _ = try append(&tape, .box, list, fixed(30, 25));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The list's content is 4 + 4 * 25 + 3 * 2 + 4 = 114 high. It takes
    // the 80 below the bar, and its last child ends at 20 + 4 + 106 = 130,
    // past the list's bottom edge at 100. Across, it still fits nothing
    // larger than the root gives it.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 0, .y = 20, .w = 100, .h = 80 },
        .{ .x = 4, .y = 24, .w = 30, .h = 25 },
        .{ .x = 4, .y = 51, .w = 30, .h = 25 },
        .{ .x = 4, .y = 78, .w = 30, .h = 25 },
        .{ .x = 4, .y = 105, .w = 30, .h = 25 },
    }, tape);
}

test "a scroll container that fits its content is as large as it, up to its max" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .gap = 10 });
    const short = try append(&tape, .box, root, .{ .scroll = .vertical });
    _ = try append(&tape, .box, short, fixed(20, 30));
    const capped = try append(&tape, .box, root, .{ .height = .{ .fit = .{ .max = 40 } }, .scroll = .vertical });
    for (0..3) |_| _ = try append(&tape, .box, capped, fixed(20, 30));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 50, .h = 40 },
        .{ .x = 0, .y = 0, .w = 20, .h = 30 },
        .{ .x = 0, .y = 0, .w = 20, .h = 30 },
        .{ .x = 30, .y = 0, .w = 20, .h = 40 },
        .{ .x = 30, .y = 0, .w = 20, .h = 30 },
        .{ .x = 30, .y = 30, .w = 20, .h = 30 },
        .{ .x = 30, .y = 60, .w = 20, .h = 30 },
    }, tape);
}

test "a scroll container at the root of a space with no bound is as large as its padding along its axis" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .fill, .height = .fill, .padding = .all(6), .scroll = .vertical });
    _ = try append(&tape, .box, root, fixed(40, 500));

    // This is how a view whose root scrolls is measured for its slot: it
    // asks for no more than its padding, so the slot decides its height.
    const size = try runBothWays(&tape, .{ .width = std.math.inf(f32), .height = std.math.inf(f32) });

    try std.testing.expectEqual(geometry.Size{ .w = 52, .h = 12 }, size);
}

test "a slot that fits is asked for its content, then for its height" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .padding = .all(10) });
    const slot = try append(&tape, .slot, root, .{});
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try std.testing.expectEqual(geometry.Size{ .w = 140, .h = 36 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 140, .h = 36 },
        .{ .x = 10, .y = 10, .w = 120, .h = 16 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 120 },
    }, paragraph.calls.items);
}

test "a root of a tape with no record is as wide as its least content in a narrower space" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row });
    for (0..3) |_| _ = try append(&tape, .box, root, fixed(130, 10));
    try std.testing.expectEqual(0, tape.rare_layouts.items.len);
    const size = try run(Allocator.Error, &tape, .{ .width = 320, .height = 240 }, {}, noLeaf);
    try std.testing.expectEqual(geometry.Size{ .w = 390, .h = 10 }, size);
}

test "a slot as wide as its content gets narrower with it" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{});
    const slot = try append(&tape, .slot, root, .{ .width = .max_content });
    for ([_]f32{ 120, 50 }) |width| {
        var calls: [4]Paragraph.Call = undefined;
        var paragraph: Paragraph = .{ .line = .{ .w = width, .h = 16 }, .calls = .initBuffer(&calls) };
        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);
        try std.testing.expectEqual(width, tape.nodes.items(.rect)[@backingInt(slot)].w);
    }
}

test "a slot given a width is asked only for its height" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 200 }, .gap = 10 });
    _ = try append(&tape, .box, root, fixed(110, 20));
    const slot = try append(&tape, .slot, root, .{ .width = .fill, .padding = .symmetric(10, 2) });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    // The slot is 80 wide and its content box 60, so 120 of content takes
    // two lines, and the root is as high as the slot.
    try std.testing.expectEqual(geometry.Size{ .w = 200, .h = 36 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 36 },
        .{ .x = 0, .y = 0, .w = 110, .h = 20 },
        .{ .x = 120, .y = 0, .w = 80, .h = 36 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = 60 },
    }, paragraph.calls.items);
}

test "a slot's max makes its content wrap" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{});
    const slot = try append(&tape, .slot, root, .{ .width = .{ .fit = .{ .max = 60 } } });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try std.testing.expectEqual(geometry.Size{ .w = 60, .h = 32 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 60, .h = 32 },
        .{ .x = 0, .y = 0, .w = 60, .h = 32 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 60 },
    }, paragraph.calls.items);
}

test "a slot that is stretched is asked for its height at the stretched width" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 200 }, .align_cross = .stretch });
    const slot = try append(&tape, .slot, root, .{});
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 16 },
        .{ .x = 0, .y = 0, .w = 200, .h = 16 },
    }, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 200 },
    }, paragraph.calls.items);
}

test "a slot with a height of its own is still told its width" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 100 } });
    const first = try append(&tape, .slot, root, .{ .width = .fill, .height = .{ .fixed = 50 } });
    const second = try append(&tape, .slot, root, .{ .width = .{ .percent = 0.5 }, .height = .{ .fixed = 5 } });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 55 },
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 0, .y = 50, .w = 50, .h = 5 },
    }, tape);
    // A percent width first counts as `auto` (css-sizing-3 §5.2.1). Heights
    // go up, so the later slot is asked first.
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = second, .width = null },
        .{ .node = second, .width = 50 },
        .{ .node = first, .width = 100 },
    }, paragraph.calls.items);
}

test "a tape that is one slot" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const slot = try append(&tape, .slot, null, .{ .padding = .all(4) });
    var calls: [4]Paragraph.Call = undefined;
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&calls) };

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize);

    try std.testing.expectEqual(geometry.Size{ .w = 128, .h = 24 }, size);
    try expectRects(&.{.{ .x = 0, .y = 0, .w = 128, .h = 24 }}, tape);
    try std.testing.expectEqualSlices(Paragraph.Call, &.{
        .{ .node = slot, .width = null },
        .{ .node = slot, .width = 120 },
    }, paragraph.calls.items);
}

test "a failure to size a slot fails the layout" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{});
    _ = try append(&tape, .slot, root, .{});
    var paragraph: Paragraph = .{ .line = .{ .w = 120, .h = 16 }, .calls = .initBuffer(&.{}) };

    try std.testing.expectError(error.OutOfMemory, run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, &paragraph, Paragraph.leafSize));
}

test "edges snap to device pixels at scale 1.5" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .fill, .height = .fill, .align_cross = .center });
    for (0..5) |_| _ = try append(&tape, .box, root, fixed(10.3, 7.7));

    const scale = 1.5;
    const size = try runBothWays(&tape, .{ .width = 200, .height = 100, .scale = scale });

    try std.testing.expectEqual(geometry.Size{ .w = 200, .h = 100 }, size);
    // A child is 15.45 device pixels wide. Its size snapped alone is 15,
    // which would put the fifth child's far edge at 75. The edges are at 0,
    // 15.45, 30.9, 46.35, 61.8 and 77.25, and each snaps by itself, so the
    // children are 15 and 16 wide in turn and each starts where the one
    // before it ends.
    const edges = [_]f32{ 0, 15, 31, 46, 62, 77 };
    // Dividing by the scale and multiplying again can be off by one bit.
    const tolerance = 1e-4;
    for (tape.nodes.items(.rect)[1..], edges[0..5], edges[1..6]) |rect, low, high| {
        try std.testing.expectApproxEqAbs(low, rect.x * scale, tolerance);
        try std.testing.expectApproxEqAbs(high, (rect.x + rect.w) * scale, tolerance);
        // Centered in 100, a child of 7.7 has its edges at 46.15 and 53.85,
        // which are 69.225 and 80.775 device pixels.
        try std.testing.expectApproxEqAbs(69, rect.y * scale, tolerance);
        try std.testing.expectApproxEqAbs(81, (rect.y + rect.h) * scale, tolerance);
    }
}

/// The grid of `bench/scenes.md`.
const Grid = struct {
    rows: u32,
    cells: u32,
    cell_h: f32,
    row_pad: f32,
    gap: f32,
    fixed_w: f32,
    root_pad: f32,

    const small: Grid = .{ .rows = 50, .cells = 20, .cell_h = 12, .row_pad = 2, .gap = 2, .fixed_w = 48, .root_pad = 8 };
    const large: Grid = .{ .rows = 100, .cells = 100, .cell_h = 6, .row_pad = 1, .gap = 2, .fixed_w = 8, .root_pad = 8 };

    fn build(grid: Grid, tape: *Tape) !void {
        const root = try append(tape, .box, null, .{ .width = .fill, .height = .fill, .padding = .all(grid.root_pad), .gap = grid.gap });
        for (0..grid.rows) |_| {
            const row = try append(tape, .box, root, .{ .direction = .row, .width = .fill, .padding = .all(grid.row_pad), .gap = grid.gap });
            for (0..grid.cells) |c| _ = try append(tape, .box, row, .{
                .width = if (c % 2 == 0) .fill else .{ .fixed = grid.fixed_w },
                .height = .{ .fixed = grid.cell_h },
            });
        }
    }

    fn rowRect(grid: Grid, tape: Tape, r: u32) geometry.Rect {
        return tape.nodes.items(.rect)[1 + (r * (grid.cells + 1))];
    }

    fn cellRect(grid: Grid, tape: Tape, r: u32, c: u32) geometry.Rect {
        return tape.nodes.items(.rect)[1 + (r * (grid.cells + 1)) + 1 + c];
    }

    /// What holds for every cell, whatever the sizes are.
    fn expectRows(grid: Grid, tape: Tape) !void {
        for (0..grid.rows) |r| {
            const row_rect = grid.rowRect(tape, @intCast(r));
            var edge = row_rect.x + grid.row_pad;
            for (0..grid.cells) |c| {
                const rect = grid.cellRect(tape, @intCast(r), @intCast(c));
                try std.testing.expectEqual(edge, rect.x);
                try std.testing.expectEqual(row_rect.y + grid.row_pad, rect.y);
                try std.testing.expectEqual(grid.cell_h, rect.h);
                if (c % 2 == 1) try std.testing.expectEqual(grid.fixed_w, rect.w);
                edge = rect.x + rect.w + grid.gap;
            }
            try std.testing.expectEqual(row_rect.x + row_rect.w - grid.row_pad, edge - grid.gap);
        }
    }
};

test "the small grid of the benchmark" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const grid: Grid = .small;
    try grid.build(&tape);
    try std.testing.expectEqual(1051, tape.nodes.len);

    const size = try runBothWays(&tape, .{ .width = 1920, .height = 1080 });

    try std.testing.expectEqual(geometry.Size{ .w = 1920, .h = 1080 }, size);
    // A row is 1920 - 16 wide and 12 + 4 high, and rows are 18 apart.
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 8, .w = 1904, .h = 16 }, grid.rowRect(tape, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 890, .w = 1904, .h = 16 }, grid.rowRect(tape, 49));
    // A row's content box is 1900 wide. Ten fixed cells take 480 and
    // nineteen gaps 38, so each growing cell gets 138.2, and a pair of
    // cells with its gaps is 190.2 long. Edges: 10, 148.2, 150.2, 198.2,
    // 200.2, 338.4, 340.4, 388.4, 390.4, 528.6.
    try std.testing.expectEqual(geometry.Rect{ .x = 10, .y = 10, .w = 138, .h = 12 }, grid.cellRect(tape, 0, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 150, .y = 10, .w = 48, .h = 12 }, grid.cellRect(tape, 0, 1));
    try std.testing.expectEqual(geometry.Rect{ .x = 200, .y = 10, .w = 138, .h = 12 }, grid.cellRect(tape, 0, 2));
    try std.testing.expectEqual(geometry.Rect{ .x = 390, .y = 10, .w = 139, .h = 12 }, grid.cellRect(tape, 0, 4));
    // The last cell starts at 10 + 9 * 190.2 + 140.2 and ends on the
    // content box's far edge, 1910.
    try std.testing.expectEqual(geometry.Rect{ .x = 1862, .y = 892, .w = 48, .h = 12 }, grid.cellRect(tape, 49, 19));
    try grid.expectRows(tape);
}

test "the large grid of the benchmark" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const grid: Grid = .large;
    try grid.build(&tape);
    try std.testing.expectEqual(10101, tape.nodes.len);

    const size = try runBothWays(&tape, .{ .width = 1920, .height = 1080 });

    try std.testing.expectEqual(geometry.Size{ .w = 1920, .h = 1080 }, size);
    // A row is 6 + 2 high, and rows are 10 apart.
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 8, .w = 1904, .h = 8 }, grid.rowRect(tape, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 8, .y = 998, .w = 1904, .h = 8 }, grid.rowRect(tape, 99));
    // A row's content box is 1902 wide. Fifty fixed cells take 400 and
    // ninety-nine gaps 198, so each growing cell gets 26.08, and a pair of
    // cells with its gaps is 38.08 long. Edges: 9, 35.08, 37.08, 45.08.
    try std.testing.expectEqual(geometry.Rect{ .x = 9, .y = 9, .w = 26, .h = 6 }, grid.cellRect(tape, 0, 0));
    try std.testing.expectEqual(geometry.Rect{ .x = 37, .y = 9, .w = 8, .h = 6 }, grid.cellRect(tape, 0, 1));
    // The seventh pair starts at 9 + 6 * 38.08 = 237.48. Its edges are
    // 237.48, 263.56, 265.56 and 273.56, so its growing cell is 27 wide.
    try std.testing.expectEqual(geometry.Rect{ .x = 237, .y = 9, .w = 27, .h = 6 }, grid.cellRect(tape, 0, 12));
    try std.testing.expectEqual(geometry.Rect{ .x = 266, .y = 9, .w = 8, .h = 6 }, grid.cellRect(tape, 0, 13));
    // The last cell ends on the content box's far edge, 1911.
    try std.testing.expectEqual(geometry.Rect{ .x = 1903, .y = 999, .w = 8, .h = 6 }, grid.cellRect(tape, 99, 99));
    try grid.expectRows(tape);
}

/// A row `width` by `height` that declares `extra` on top.
fn flexRow(width: f32, height: f32, extra: style.Box) style.Box {
    var box = extra;
    box.direction = .row;
    box.width = .{ .fixed = width };
    box.height = .{ .fixed = height };
    return box;
}

/// A box `width` by `height` that declares `extra` on top.
fn boxOf(width: f32, height: f32, extra: style.Box) style.Box {
    var box = extra;
    box.width = .{ .fixed = width };
    box.height = .{ .fixed = height };
    return box;
}

test "children shrink by their basis times their weight (flexbox 9.7)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(300, 10, .{}));
    const shrink: style.Box = .{ .height = .{ .fixed = 10 }, .min_width = .zero };
    var a = shrink;
    a.flex = .{ .shrink = 1, .basis = .{ .fixed = 200 } };
    var b = shrink;
    b.flex = .{ .shrink = 1, .basis = .{ .fixed = 100 } };
    _ = try append(&tape, .box, root, a);
    _ = try append(&tape, .box, root, b);
    _ = try append(&tape, .box, root, b);

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // 100 is missing. The first child's basis is half of the 400 the three
    // weigh, so it gives up 50, and the others 25 each.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 10 },
        .{ .x = 0, .y = 0, .w = 150, .h = 10 },
        .{ .x = 150, .y = 0, .w = 75, .h = 10 },
        .{ .x = 225, .y = 0, .w = 75, .h = 10 },
    }, tape);
}

test "a child that reaches its maximum freezes, and the others share what is left (flexbox 9.7)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(400, 10, .{}));
    const grow: style.Box = .{ .height = .{ .fixed = 10 }, .flex = .weight(1) };
    var capped = grow;
    capped.max_width = .{ .fixed = 50 };
    _ = try append(&tape, .box, root, capped);
    _ = try append(&tape, .box, root, grow);
    _ = try append(&tape, .box, root, grow);

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // A third of 400 passes the first child's maximum, so it stops at 50
    // and the other two share 350.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 400, .h = 10 },
        .{ .x = 0, .y = 0, .w = 50, .h = 10 },
        .{ .x = 50, .y = 0, .w = 175, .h = 10 },
        .{ .x = 225, .y = 0, .w = 175, .h = 10 },
    }, tape);
}

test "a child that reaches its minimum while shrinking freezes (flexbox 9.7)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(300, 10, .{}));
    _ = try append(&tape, .box, root, .{ .height = .{ .fixed = 10 }, .flex = .{ .shrink = 1, .basis = .{ .fixed = 200 } }, .min_width = .{ .fixed = 180 } });
    _ = try append(&tape, .box, root, .{ .height = .{ .fixed = 10 }, .flex = .{ .shrink = 1, .basis = .{ .fixed = 200 } }, .min_width = .zero });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // Each would give up 50, which takes the first below 180. It stays
    // there, and the second gives up the other 80.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 10 },
        .{ .x = 0, .y = 0, .w = 180, .h = 10 },
        .{ .x = 180, .y = 0, .w = 120, .h = 10 },
    }, tape);
}

test "weights that sum below one take that fraction of the free space (flexbox 9.7)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(400, 10, .{}));
    const quarter: style.Box = .{ .height = .{ .fixed = 10 }, .flex = .{ .grow = 0.25, .basis = .{ .fixed = 0 } } };
    _ = try append(&tape, .box, root, quarter);
    _ = try append(&tape, .box, root, quarter);

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 400, .h = 10 },
        .{ .x = 0, .y = 0, .w = 100, .h = 10 },
        .{ .x = 100, .y = 0, .w = 100, .h = 10 },
    }, tape);
}

test "a child that shrinks stops at its content unless its minimum says less (flexbox 4.5)" {
    for ([_]style.Length{ .auto, .zero }, [_]f32{ 120, 100 }) |minimum, width| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(100, 20, .{}));
        const child = try append(&tape, .box, root, .{ .flex = .initial, .min_width = minimum });
        _ = try append(&tape, .box, child, fixed(120, 10));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 100, .h = 20 },
            .{ .x = 0, .y = 0, .w = width, .h = 10 },
            .{ .x = 0, .y = 0, .w = 120, .h = 10 },
        }, tape);
    }
}

test "an auto margin takes the free space before align_main does (flexbox 8.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(300, 10, .{ .align_main = .center }));
    _ = try append(&tape, .box, root, fixed(50, 10));
    _ = try append(&tape, .box, root, fixed(50, 10));
    _ = try append(&tape, .box, root, boxOf(50, 10, .{ .margin = .{ .left = .auto } }));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The specification's example: the last item of a menu pushed to the
    // far end.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 10 },
        .{ .x = 0, .y = 0, .w = 50, .h = 10 },
        .{ .x = 50, .y = 0, .w = 50, .h = 10 },
        .{ .x = 250, .y = 0, .w = 50, .h = 10 },
    }, tape);
}

test "auto margins on every side center a child along both axes (flexbox 8.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(300, 100, .{ .align_cross = .stretch }));
    _ = try append(&tape, .box, root, boxOf(50, 20, .{ .margin = .auto }));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 50 }, .margin = .{ .top = .auto } });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The first child's two margins along the row take 100 each. The
    // second has a margin above it that takes the free space across, so it
    // is not stretched and sits at the bottom with no height.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 100, .y = 40, .w = 50, .h = 20 },
        .{ .x = 250, .y = 100, .w = 50, .h = 0 },
    }, tape);
}

test "space_around and space_evenly (flexbox 8.2)" {
    for ([_]style.AlignMain{ .space_around, .space_evenly }, [_][3]f32{ .{ 20, 120, 220 }, .{ 30, 120, 210 } }) |alignment, xs| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(300, 10, .{ .align_main = alignment }));
        for (0..3) |_| _ = try append(&tape, .box, root, fixed(60, 10));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 300, .h = 10 },
            .{ .x = xs[0], .y = 0, .w = 60, .h = 10 },
            .{ .x = xs[1], .y = 0, .w = 60, .h = 10 },
            .{ .x = xs[2], .y = 0, .w = 60, .h = 10 },
        }, tape);
    }
}

test "reverse places children from the far end, margins and all (flexbox 5.1)" {
    for ([_]style.AlignMain{ .start, .end }, [_][2]f32{ .{ 250, 140 }, .{ 110, 0 } }) |alignment, xs| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(300, 10, .{ .reverse = true, .align_main = alignment }));
        _ = try append(&tape, .box, root, boxOf(50, 10, .{ .margin = .{ .left = .{ .fixed = 10 } } }));
        _ = try append(&tape, .box, root, fixed(100, 10));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 300, .h = 10 },
            .{ .x = xs[0], .y = 0, .w = 50, .h = 10 },
            .{ .x = xs[1], .y = 0, .w = 100, .h = 10 },
        }, tape);
    }
}

test "a right-to-left row starts at the right, and a column at its right edge (flexbox 5.1)" {
    // `flow_start` and `left` do not turn with `reverse`.
    const cases = [_]struct { box: style.Box, xs: [2]f32 }{
        .{ .box = .{}, .xs = .{ 250, 150 } },
        .{ .box = .{ .reverse = true }, .xs = .{ 0, 50 } },
        .{ .box = .{ .align_main = .left }, .xs = .{ 100, 0 } },
        .{ .box = .{ .reverse = true, .align_main = .flow_start }, .xs = .{ 150, 200 } },
        .{ .box = .{ .align_cross = .start }, .xs = .{ 250, 200 } },
        .{ .box = .{ .align_cross = .end }, .xs = .{ 0, 0 } },
        .{ .box = .{ .align_cross = .self_start }, .xs = .{ 0, 0 } },
    };
    for (cases, 0..) |case, index| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        var box = flexRow(300, 20, case.box);
        if (index >= 4) box.direction = .column;
        const root = try append(&tape, .box, null, box);
        if (tape.rare_layouts.items.len == 0) try tape.appendRareLayout(std.testing.allocator, .init(0, box), null);
        tape.rare_layouts.items[0].is_rtl = true;
        _ = try append(&tape, .box, root, fixed(50, 10));
        _ = try append(&tape, .box, root, fixed(100, 10));

        _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });

        for (case.xs, tape.nodes.items(.rect)[1..]) |x, rect| try std.testing.expectEqual(x, rect.x);
    }
}

test "children that do not fit run past the edges their alignment says (css-align-3 4.4)" {
    const cases = [_]struct { box: style.Box, at: [2]f32 }{
        .{ .box = .{ .align_main = .center, .align_cross = .center }, .at = .{ 0, 0 } },
        .{ .box = .{ .align_main = .center_unsafe, .align_cross = .center_unsafe }, .at = .{ -50, -10 } },
        .{ .box = .{ .align_main = .end_unsafe, .align_cross = .end_unsafe }, .at = .{ -100, -20 } },
        .{ .box = .{ .align_main = .end_unsafe, .align_cross = .end_unsafe, .wrap = .wrap }, .at = .{ -100, 0 } },
        .{ .box = .{ .reverse = true, .align_main = .center, .wrap = .wrap_reverse, .align_content = .center }, .at = .{ 0, 0 } },
        .{ .box = .{ .reverse = true, .align_main = .start, .wrap = .wrap_reverse, .align_content = .start }, .at = .{ -100, -20 } },
        .{ .box = .{ .reverse = true, .align_main = .start_safe, .wrap = .wrap_reverse, .align_content = .start_safe }, .at = .{ 0, 0 } },
    };
    for (cases) |case| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(100, 20, case.box));
        _ = try append(&tape, .box, root, fixed(200, 40));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        const rect = tape.nodes.items(.rect)[1];
        try std.testing.expectEqual(case.at, .{ rect.x, rect.y });
    }
}

test "order places children by ascending order, and by declaration within one (flexbox 5.4)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(200, 10, .{}));
    _ = try append(&tape, .box, root, boxOf(10, 10, .{ .order = 2 }));
    _ = try append(&tape, .box, root, boxOf(20, 10, .{ .order = -1 }));
    _ = try append(&tape, .box, root, fixed(30, 10));
    _ = try append(&tape, .box, root, boxOf(40, 10, .{ .order = 2 }));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 10 },
        .{ .x = 50, .y = 0, .w = 10, .h = 10 },
        .{ .x = 0, .y = 0, .w = 20, .h = 10 },
        .{ .x = 20, .y = 0, .w = 30, .h = 10 },
        .{ .x = 60, .y = 0, .w = 40, .h = 10 },
    }, tape);
}

test "children that do not fit start a new line, with line_gap between lines (flexbox 9.3)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(100, 25, .{ .wrap = .wrap, .gap = 10, .line_gap = 5 }));
    for (0..4) |_| _ = try append(&tape, .box, root, fixed(40, 10));

    // The mirror image is a column that wraps, which finds its lines in the
    // pass down and places them across after.
    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 25 },
        .{ .x = 0, .y = 0, .w = 40, .h = 10 },
        .{ .x = 50, .y = 0, .w = 40, .h = 10 },
        .{ .x = 0, .y = 15, .w = 40, .h = 10 },
        .{ .x = 50, .y = 15, .w = 40, .h = 10 },
    }, tape);
}

test "a row that wraps fits the height of its lines" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 100 }, .wrap = .wrap, .line_gap = 5 });
    _ = try append(&tape, .box, root, fixed(60, 10));
    _ = try append(&tape, .box, root, fixed(60, 30));
    _ = try append(&tape, .box, root, fixed(30, 20));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 45 },
        .{ .x = 0, .y = 0, .w = 60, .h = 10 },
        .{ .x = 0, .y = 15, .w = 60, .h = 30 },
        .{ .x = 60, .y = 15, .w = 30, .h = 20 },
    }, tape);
}

test "align_content places the lines in the free space across (flexbox 8.4)" {
    const cases = [_]struct { style.AlignContent, [2]f32 }{
        .{ .stretch, .{ 0, 50 } },
        .{ .start, .{ 0, 10 } },
        .{ .center, .{ 40, 50 } },
        .{ .end, .{ 80, 90 } },
        .{ .space_between, .{ 0, 90 } },
        .{ .space_around, .{ 20, 70 } },
        .{ .space_evenly, .{ 27, 63 } },
    };
    for (cases) |case| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(100, 100, .{ .wrap = .wrap, .align_content = case[0] }));
        for (0..4) |_| _ = try append(&tape, .box, root, fixed(40, 10));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        const ys = case[1];
        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 100, .h = 100 },
            .{ .x = 0, .y = ys[0], .w = 40, .h = 10 },
            .{ .x = 40, .y = ys[0], .w = 40, .h = 10 },
            .{ .x = 0, .y = ys[1], .w = 40, .h = 10 },
            .{ .x = 40, .y = ys[1], .w = 40, .h = 10 },
        }, tape);
    }
}

test "lines that stretch stretch the children that stretch (flexbox 9.4)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(100, 100, .{ .wrap = .wrap, .align_cross = .stretch }));
    for (0..3) |_| _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 40 } });
    _ = try append(&tape, .box, root, fixed(40, 10));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The lines are 0 and 10 high, and each gets half of the 90 left. The
    // fixed child keeps its height.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 40, .h = 45 },
        .{ .x = 40, .y = 0, .w = 40, .h = 45 },
        .{ .x = 0, .y = 45, .w = 40, .h = 55 },
        .{ .x = 40, .y = 45, .w = 40, .h = 10 },
    }, tape);
}

test "wrap_reverse stacks the lines from the far end (flexbox 5.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(100, 100, .{ .wrap = .wrap_reverse, .align_content = .start }));
    for (0..3) |_| _ = try append(&tape, .box, root, fixed(40, 10));
    _ = try append(&tape, .box, root, boxOf(40, 10, .{ .margin = .{ .bottom = .{ .fixed = 3 } } }));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The start across is the bottom, so a margin below a child is the one
    // before it, and the second line is 13 high.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 90, .w = 40, .h = 10 },
        .{ .x = 40, .y = 90, .w = 40, .h = 10 },
        .{ .x = 0, .y = 80, .w = 40, .h = 10 },
        .{ .x = 40, .y = 77, .w = 40, .h = 10 },
    }, tape);
}

test "align_self overrides the parent's align_cross (flexbox 8.3)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(100, 50, .{ .align_cross = .center }));
    _ = try append(&tape, .box, root, boxOf(10, 10, .{ .align_self = .end }));
    _ = try append(&tape, .box, root, fixed(10, 10));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 10 }, .align_self = .stretch });
    _ = try append(&tape, .box, root, boxOf(10, 10, .{ .align_self = .start }));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 0, .y = 40, .w = 10, .h = 10 },
        .{ .x = 10, .y = 20, .w = 10, .h = 10 },
        .{ .x = 20, .y = 0, .w = 10, .h = 50 },
        .{ .x = 30, .y = 0, .w = 10, .h = 10 },
    }, tape);
}

test "a basis may be a percent or the content, whatever the size says (flexbox 7.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(200, 10, .{}));
    _ = try append(&tape, .box, root, .{ .height = .{ .fixed = 10 }, .flex = .{ .basis = .{ .percent = 0.25 } } });
    const content = try append(&tape, .box, root, boxOf(100, 10, .{ .flex = .{ .basis = .content } }));
    _ = try append(&tape, .box, content, fixed(30, 10));

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 10 },
        .{ .x = 0, .y = 0, .w = 50, .h = 10 },
        .{ .x = 50, .y = 0, .w = 30, .h = 10 },
        .{ .x = 50, .y = 0, .w = 30, .h = 10 },
    }, tape);
}

test "a border box is no smaller than its padding and borders (css-sizing-3 3.3)" {
    const around: style.Box = .{ .padding = .all(15), .border = .{ .widths = .all(5) } };
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, fixed(200, 200));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .padding = around.padding, .border = around.border });
    _ = try append(&tape, .box, root, .{ .width = .{ .percent = 0.05 }, .height = .{ .percent = 0.05 }, .padding = around.padding, .border = around.border });
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .max_width = .{ .fixed = 10 }, .max_height = .{ .percent = 0.05 }, .padding = around.padding, .border = around.border });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 200 },
        .{ .x = 0, .y = 0, .w = 40, .h = 40 },
        .{ .x = 0, .y = 40, .w = 40, .h = 40 },
        .{ .x = 0, .y = 80, .w = 40, .h = 40 },
    }, tape);
}

test "the flex base size of an item is no smaller than its padding and borders (flexbox 9.2)" {
    for ([_]style.Basis{ .{ .fixed = 0 }, .{ .percent = 0 } }) |basis| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(200, 100, .{}));
        for ([_]f32{ 20, 5 }) |padding| {
            _ = try append(&tape, .box, root, .{ .flex = .{ .grow = 1, .shrink = 1, .basis = basis }, .min_width = .{ .fixed = 0 }, .height = .{ .fixed = 1 }, .padding = .all(padding) });
        }

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        // The bases of 40 and 10 leave 150, half for each item.
        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 200, .h = 100 },
            .{ .x = 0, .y = 0, .w = 115, .h = 40 },
            .{ .x = 115, .y = 0, .w = 85, .h = 10 },
        }, tape);
    }
}

test "an item shrinks to its padding and borders where its minimum is a share of no definite height (css-sizing-3 3.3, CSS 2.2 10.7)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(200, 200, .{}));
    const column = try append(&tape, .box, root, .{ .width = .{ .fixed = 50 }, .max_height = .{ .fixed = 30 } });
    for ([_]f32{ 10, 1 }) |padding| {
        _ = try append(&tape, .box, column, .{ .flex = .{ .shrink = 1 }, .height = .{ .fixed = 40 }, .min_height = .{ .percent = 0.5 }, .padding = .all(padding) });
    }

    _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 200 },
        .{ .x = 0, .y = 0, .w = 50, .h = 30 },
        .{ .x = 0, .y = 0, .w = 20, .h = 20 },
        .{ .x = 0, .y = 20, .w = 2, .h = 10 },
    }, tape);
}

test "box_sizing, a minimum and a maximum on any element" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, fixed(200, 200));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 100 }, .padding = .all(10), .box_sizing = .content_box });
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 100 }, .min_width = .{ .fixed = 150 } });
    _ = try append(&tape, .box, root, .{ .width = .fill, .max_width = .{ .percent = 0.5 } });
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 50 }, .padding = .all(5), .box_sizing = .content_box, .min_width = .{ .fixed = 60 } });

    _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    // The padding comes on top of a content box's lengths, its minimum's
    // too, and a percent maximum is of the parent's content box.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 200 },
        .{ .x = 0, .y = 0, .w = 120, .h = 20 },
        .{ .x = 0, .y = 20, .w = 150, .h = 0 },
        .{ .x = 0, .y = 20, .w = 100, .h = 0 },
        .{ .x = 0, .y = 20, .w = 70, .h = 10 },
    }, tape);
}

test "an element with size containment is sized as if it had no content, css-contain-3 §containment-size" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 200 }, .direction = .row });
    const contained = [_]Tape.RareLayout.Contain{ .{ .size = .inline_size }, .{ .size = .size }, .none };
    for (contained) |contain| {
        const box = try append(&tape, .box, root, .{ .padding = .all(5) });
        try tape.appendRareLayout(std.testing.allocator, .{ .node = @backingInt(box), .contain = contain }, null);
        _ = try append(&tape, .box, box, fixed(100, 40));
    }

    // The mirror image of inline-size containment is not inline-size
    // containment, so this tape is laid out one way.
    _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });

    // Inline-size containment leaves the width at the padding and the
    // height to the content; size containment leaves both; and the
    // content is laid out inside each all the same, past its edges.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 200 },
        .{ .x = 0, .y = 0, .w = 10, .h = 50 },
        .{ .x = 5, .y = 5, .w = 100, .h = 40 },
        .{ .x = 10, .y = 0, .w = 10, .h = 10 },
        .{ .x = 15, .y = 5, .w = 100, .h = 40 },
        .{ .x = 20, .y = 0, .w = 110, .h = 50 },
        .{ .x = 25, .y = 5, .w = 100, .h = 40 },
    }, tape);
}

test "a picture counts its natural size, on a tape that knows where its last one ends and on a copy (css-sizing-3 §5.1)" {
    const gpa = std.testing.allocator;
    var tape: Tape = .empty;
    defer tape.deinit(gpa);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 200 }, .direction = .row });
    const natural: style.Lengths = .{ .is_replaced = true, .contained = .{ .w = 30, .h = 20 } };
    var last: u32 = 0;
    for ([_]bool{ false, true, false, true, false }) |is_picture| {
        const box = @backingInt(try append(&tape, .box, root, .{ .padding = .all(5) }));
        try tape.appendRareLayout(gpa, .{ .node = box, .contain = .{ .is_replaced = is_picture } }, if (is_picture) &natural else null);
        if (is_picture) last = box else _ = try append(&tape, .box, @fromBackingInt(box), fixed(10, 4));
    }
    try std.testing.expectEqual(last + 1, tape.pictures_end);
    for ([_]u32{ last + 1, 0 }) |end| {
        tape.pictures_end = end;
        _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });
        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 300, .h = 200 },
            .{ .x = 0, .y = 0, .w = 20, .h = 14 },
            .{ .x = 5, .y = 5, .w = 10, .h = 4 },
            .{ .x = 20, .y = 0, .w = 40, .h = 30 },
            .{ .x = 60, .y = 0, .w = 20, .h = 14 },
            .{ .x = 65, .y = 5, .w = 10, .h = 4 },
            .{ .x = 80, .y = 0, .w = 40, .h = 30 },
            .{ .x = 120, .y = 0, .w = 20, .h = 14 },
            .{ .x = 125, .y = 5, .w = 10, .h = 4 },
        }, tape);
    }
}

test "a contained box takes its explicit intrinsic size for its content (css-sizing-4 §5)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 200 }, .direction = .row });
    for ([_]Tape.RareLayout.Contain{ .{ .size = .size }, .{ .size = .inline_size }, .none }) |contain| {
        const box = try append(&tape, .box, root, .{ .padding = .all(5) });
        try tape.appendRareLayout(std.testing.allocator, .{ .node = @backingInt(box), .contain = contain }, &.{ .contained = .{ .w = 30, .h = 20 } });
        _ = try append(&tape, .box, box, fixed(100, 40));
    }

    _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 200 },
        .{ .x = 0, .y = 0, .w = 40, .h = 30 },
        .{ .x = 5, .y = 5, .w = 100, .h = 40 },
        .{ .x = 40, .y = 0, .w = 40, .h = 50 },
        .{ .x = 45, .y = 5, .w = 100, .h = 40 },
        .{ .x = 80, .y = 0, .w = 110, .h = 50 },
        .{ .x = 85, .y = 5, .w = 100, .h = 40 },
    }, tape);
}

test "margins keep siblings apart and count in a parent that fits" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .gap = 5 });
    _ = try append(&tape, .box, root, boxOf(50, 20, .{ .margin = .{ .top = .{ .fixed = 10 }, .left = .{ .fixed = 15 }, .bottom = .{ .fixed = 5 } } }));
    _ = try append(&tape, .box, root, boxOf(50, 20, .{ .margin = .all(2) }));

    const size = try runBothWays(&tape, .{ .width = 800, .height = 600 });

    try std.testing.expectEqual(geometry.Size{ .w = 65, .h = 64 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 65, .h = 64 },
        .{ .x = 15, .y = 10, .w = 50, .h = 20 },
        .{ .x = 2, .y = 42, .w = 50, .h = 20 },
    }, tape);
}

test "a percent margin is of the parent's width along both axes" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(200, 100, .{}));
    _ = try append(&tape, .box, root, boxOf(20, 20, .{ .margin = .{ .top = .{ .percent = 0.1 }, .left = .{ .percent = 0.05 } } }));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 100 },
        .{ .x = 10, .y = 20, .w = 20, .h = 20 },
    }, tape);
}

test "a root's margins place it and count in its size" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    _ = try append(&tape, .box, null, .{ .width = .fill, .height = .{ .fixed = 30 }, .margin = .symmetric(10, 4) });

    const size = try runBothWays(&tape, .{ .width = 200, .height = 100 });

    try std.testing.expectEqual(geometry.Size{ .w = 200, .h = 38 }, size);
    try expectRects(&.{.{ .x = 10, .y = 4, .w = 180, .h = 30 }}, tape);
}

test "an aspect ratio gives a height from the width, and a width from a fixed height" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, fixed(300, 300));
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 200 }, .aspect_ratio = 2 });
    _ = try append(&tape, .box, root, .{ .height = .{ .fixed = 50 }, .aspect_ratio = 2 });
    _ = try append(&tape, .box, root, .{ .width = .fill, .aspect_ratio = 3 });
    const tall = try append(&tape, .box, root, .{ .width = .{ .fixed = 100 }, .aspect_ratio = 4 });
    _ = try append(&tape, .box, tall, fixed(10, 40));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    // The last one's content is taller than its ratio allows, and wins.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 300 },
        .{ .x = 0, .y = 0, .w = 200, .h = 100 },
        .{ .x = 0, .y = 100, .w = 100, .h = 50 },
        .{ .x = 0, .y = 150, .w = 300, .h = 100 },
        .{ .x = 0, .y = 250, .w = 100, .h = 40 },
        .{ .x = 0, .y = 250, .w = 10, .h = 40 },
    }, tape);
}

test "a sum of a length and a percent resolves both in a margin, a limit, a basis and an inset (css-values-4 §10.9)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(200, 100, .{}));
    // 10% of 200 and 5 more; at least half of 200 less 20.
    _ = try append(&tape, .box, root, boxOf(20, 20, .{
        .margin = .{ .left = .{ .percent = 0.1 } },
        .min_width = .{ .percent = 0.5 },
        .lengths = &.{ .margin = .{ .left = 5 }, .min_width = -20 },
    }));
    // A basis of 30% of 200 less 10.
    _ = try append(&tape, .box, root, .{ .height = .{ .fixed = 10 }, .flex = .{ .basis = .{ .percent = 0.3 } }, .lengths = &.{ .basis = -10 } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 100 },
        .{ .x = 25, .y = 0, .w = 80, .h = 20 },
        .{ .x = 105, .y = 0, .w = 50, .h = 10 },
    }, tape);
}

test "a share of padding is of the containing block's width, on every side (CSS 2.2 §8.4)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, fixed(200, 200));
    // 10% of 200 on every side, around content 20 square, which the box
    // fits.
    const padded = try append(&tape, .box, root, .{ .lengths = &.{ .padding = .all(0.1) } });
    _ = try append(&tape, .box, padded, fixed(20, 20));
    // A fixed width keeps its border box, and its content narrows.
    const narrow = try append(&tape, .box, root, .{ .width = .{ .fixed = 100 }, .padding = .{ .left = 4 }, .lengths = &.{ .padding = .{ .left = 0.05 } } });
    _ = try append(&tape, .box, narrow, fixed(10, 10));

    for (0..2) |_| _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    // A second layout takes away what the first added before it resolves
    // the shares again, and comes out the same.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 200 },
        .{ .x = 0, .y = 0, .w = 60, .h = 60 },
        .{ .x = 20, .y = 20, .w = 20, .h = 20 },
        .{ .x = 0, .y = 60, .w = 100, .h = 10 },
        .{ .x = 14, .y = 60, .w = 10, .h = 10 },
    }, tape);
    try std.testing.expectEqual(20, tape.nodes.items(.layout)[1].padding.left);
    try std.testing.expectEqual(14, tape.nodes.items(.layout)[3].padding.left);
}

test "a size of content: min-content, max-content and fit-content in a block, where auto fills (css-sizing-3 §3.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const sizes = [_]style.Sizing{ .min_content, .max_content, .fit_content_stretch, .{ .fit_content = .{ .px = 120 } }, .{ .fit_content = .{ .percent = 0.5 } } };
    for (sizes) |size| {
        const row = try append(&tape, .box, root, .{ .direction = .row, .wrap = .wrap, .width = size });
        _ = try append(&tape, .box, row, fixed(40, 10));
        _ = try append(&tape, .box, row, fixed(60, 10));
        _ = try append(&tape, .box, row, fixed(80, 10));
    }

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    // The least is the widest box, the most all three in a row.
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 80, .h = 30 }, rects[1]);
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 30, .w = 180, .h = 10 }, rects[5]);
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 40, .w = 180, .h = 10 }, rects[9]);
    // 120 holds the first two on a line; half of 300 the same.
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 50, .w = 120, .h = 20 }, rects[13]);
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 70, .w = 150, .h = 20 }, rects[17]);
}

test "a size of content as a limit, and as a size of a flex item and a float" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const floor = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .wrap = .wrap, .width = .{ .fixed = 10 }, .min_width = .min_content });
    _ = try append(&tape, .box, floor, fixed(40, 10));
    _ = try append(&tape, .box, floor, fixed(60, 10));
    const ceiling = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .wrap = .wrap, .width = .{ .fixed = 250 }, .max_width = .max_content });
    _ = try append(&tape, .box, ceiling, fixed(40, 10));
    _ = try append(&tape, .box, ceiling, fixed(60, 10));
    const line = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .width = .{ .fixed = 300 } });
    const item = try append(&tape, .box, line, .{ .direction = .row, .wrap = .wrap, .width = .{ .fit_content = .{ .px = 70 } } });
    _ = try append(&tape, .box, item, fixed(40, 10));
    _ = try append(&tape, .box, item, fixed(60, 10));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 60, .h = 20 }, rects[@backingInt(floor)]);
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 20, .w = 100, .h = 10 }, rects[@backingInt(ceiling)]);
    // 70 is between the least, 60, and the most, 100.
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 30, .w = 70, .h = 20 }, rects[@backingInt(item)]);
}

test "a maximum width of max-content holds a table where nothing else has such a limit (css-sizing-3 §3.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const table = try append(&tape, .box, root, .{ .display = .table, .width = .{ .fixed = 250 }, .max_width = .max_content });
    const row = try append(&tape, .box, table, .{ .display = .table_row });
    const cell = try append(&tape, .box, row, .{ .display = .table_cell });
    _ = try append(&tape, .box, cell, fixed(60, 10));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 0, .w = 60, .h = 10 }, tape.nodes.items(.rect)[@backingInt(table)]);
}

test "a root whose height gives its width by a ratio does not shrink to its room (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .height = .{ .fixed = 40 }, .aspect_ratio = 2, .flex = .initial });
    _ = try append(&tape, .box, root, fixed(10, 10));
    const size = try run(Allocator.Error, &tape, .{ .width = 50, .height = 600 }, {}, noLeaf);
    try std.testing.expectEqual(geometry.Size{ .w = 80, .h = 40 }, size);
}

test "an aspect ratio with auto is of the content box, and gives a block its width from its height (css-sizing-4 §5)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    // Content 60 wide, so 30 high, and 50 with the padding.
    _ = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 80 }, .padding = .all(10), .aspect_ratio = 2, .lengths = &.{ .is_ratio_auto = true } });
    // Without auto, of the border box: 40 high.
    _ = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 80 }, .padding = .all(10), .aspect_ratio = 2 });
    // A block whose width is auto takes 4 times its height.
    _ = try append(&tape, .box, root, .{ .display = .block, .height = .{ .fixed = 30 }, .aspect_ratio = 4 });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 120 },
        .{ .x = 0, .y = 0, .w = 80, .h = 50 },
        .{ .x = 0, .y = 50, .w = 80, .h = 40 },
        .{ .x = 0, .y = 90, .w = 120, .h = 30 },
    }, tape);
}

test "a block whose aspect ratio gives its height takes its room in the flow (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    // Neither is empty to margin collapsing, though each holds nothing.
    _ = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .aspect_ratio = 2 });
    _ = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .aspect_ratio = 2 });
    // The bottom margin of its child stays inside it, as in a box whose
    // height is a length.
    const keeper = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .aspect_ratio = 2 });
    _ = try append(&tape, .box, keeper, .{ .display = .block, .height = .{ .fixed = 10 }, .margin = .{ .bottom = .{ .fixed = 70 } } });
    _ = try append(&tape, .box, root, .{ .display = .block, .height = .{ .fixed = 10 } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 160 },
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 0, .y = 50, .w = 100, .h = 50 },
        .{ .x = 0, .y = 100, .w = 100, .h = 50 },
        .{ .x = 0, .y = 100, .w = 100, .h = 10 },
        .{ .x = 0, .y = 150, .w = 300, .h = 10 },
    }, tape);
}

test "the height an aspect ratio gives is no less than the content, unless the box clips or declares a minimum (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const floored = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .aspect_ratio = 1 });
    _ = try append(&tape, .box, floored, .{ .display = .block, .height = .{ .fixed = 150 } });
    const clipped = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .aspect_ratio = 1, .clip = true });
    _ = try append(&tape, .box, clipped, .{ .display = .block, .height = .{ .fixed = 150 } });
    const declared = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .aspect_ratio = 1, .min_height = .zero });
    _ = try append(&tape, .box, declared, .{ .display = .block, .height = .{ .fixed = 150 } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 350 },
        .{ .x = 0, .y = 0, .w = 100, .h = 150 },
        .{ .x = 0, .y = 0, .w = 100, .h = 150 },
        .{ .x = 0, .y = 150, .w = 100, .h = 100 },
        .{ .x = 0, .y = 150, .w = 100, .h = 150 },
        .{ .x = 0, .y = 250, .w = 100, .h = 100 },
        .{ .x = 0, .y = 250, .w = 100, .h = 150 },
    }, tape);
}

test "a height's limits apply before its aspect ratio gives the width (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    _ = try append(&tape, .box, root, .{ .display = .block, .height = .{ .fixed = 300 }, .max_height = .{ .fixed = 25 }, .aspect_ratio = 4 });
    _ = try append(&tape, .box, root, .{ .display = .block, .height = .{ .fixed = 10 }, .min_height = .{ .fixed = 25 }, .aspect_ratio = 4 });
    // A flex item's base size is of the limited height too, where no
    // limit transfers beside it.
    const row = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .align_cross = .start });
    _ = try append(&tape, .box, row, .{ .height = .{ .fixed = 300 }, .max_height = .{ .fixed = 25 }, .aspect_ratio = 4, .min_width = .zero });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 75 },
        .{ .x = 0, .y = 0, .w = 100, .h = 25 },
        .{ .x = 0, .y = 25, .w = 100, .h = 25 },
        .{ .x = 0, .y = 50, .w = 300, .h = 25 },
        .{ .x = 0, .y = 50, .w = 100, .h = 25 },
    }, tape);
}

test "a block's aspect ratio sends the limits of its height to its automatic width (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    // The maximum height makes a maximum width of 40, which the minimum
    // width of 100 floors.
    _ = try append(&tape, .box, root, .{ .display = .block, .max_height = .{ .fixed = 40 }, .min_width = .{ .fixed = 100 }, .aspect_ratio = 1 });
    // A maximum width of 80 from the maximum height.
    _ = try append(&tape, .box, root, .{ .display = .block, .max_height = .{ .fixed = 40 }, .aspect_ratio = 2 });
    // A width that is a length takes no limit from the height.
    _ = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 200 }, .max_height = .{ .fixed = 40 }, .aspect_ratio = 2 });
    // The width a definite height gives is no narrower than the content,
    // 150, up to the maximum width, 120, and a maximum height that
    // transfers 60 does not narrow it.
    const wide = try append(&tape, .box, root, .{ .display = .block, .height = .{ .fixed = 60 }, .max_height = .{ .fixed = 30 }, .max_width = .{ .fixed = 120 }, .aspect_ratio = 2 });
    _ = try append(&tape, .box, wide, .{ .display = .block, .width = .{ .fixed = 150 } });
    // A percent of a height that is not definite is `auto`, which the
    // ratio fills from the width.
    const holder = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 } });
    _ = try append(&tape, .box, holder, .{ .display = .block, .height = .{ .percent = 1 }, .aspect_ratio = 2 });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 200 },
        .{ .x = 0, .y = 0, .w = 100, .h = 40 },
        .{ .x = 0, .y = 40, .w = 80, .h = 40 },
        .{ .x = 0, .y = 80, .w = 200, .h = 40 },
        .{ .x = 0, .y = 120, .w = 120, .h = 30 },
        .{ .x = 0, .y = 120, .w = 150, .h = 0 },
        .{ .x = 0, .y = 150, .w = 100, .h = 50 },
        .{ .x = 0, .y = 150, .w = 100, .h = 50 },
    }, tape);
}

test "an aspect ratio raises no automatic minimum past the item's own maximum (css-flexbox-1 §4.5)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const column = try append(&tape, .box, root, .{ .display = .flex, .direction = .column, .width = .{ .fixed = 200 }, .height = .{ .fixed = 80 } });
    _ = try append(&tape, .box, column, .{ .width = .{ .fixed = 100 }, .aspect_ratio = 1, .max_height = .{ .fixed = 40 }, .flex = .initial });
    _ = try append(&tape, .box, column, .{ .width = .{ .fixed = 100 }, .height = .max_content, .aspect_ratio = 1, .max_height = .{ .percent = 0.5 }, .flex = .initial });
    const row = try append(&tape, .box, root, .{ .display = .flex, .direction = .row });
    _ = try append(&tape, .box, row, .{ .height = .{ .fixed = 100 }, .aspect_ratio = 1, .max_width = .{ .fixed = 40 }, .flex = .initial });
    // Nor does the minimum that a minimum height transfers.
    _ = try append(&tape, .box, row, .{ .min_height = .{ .fixed = 100 }, .aspect_ratio = 1, .max_width = .{ .fixed = 40 }, .flex = .initial });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 180 },
        .{ .x = 0, .y = 0, .w = 200, .h = 80 },
        .{ .x = 0, .y = 0, .w = 100, .h = 40 },
        .{ .x = 0, .y = 40, .w = 100, .h = 40 },
        .{ .x = 0, .y = 80, .w = 300, .h = 100 },
        .{ .x = 0, .y = 80, .w = 40, .h = 100 },
        .{ .x = 40, .y = 80, .w = 40, .h = 100 },
    }, tape);
}

test "a flex item's aspect ratio makes its base size of a definite cross size (css-flexbox-1 §9.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    // The item stretches to the row's own height, which is definite, and
    // its ratio makes its width of it.
    const row = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .fixed = 100 } });
    _ = try append(&tape, .box, row, .{ .aspect_ratio = 1, .min_width = .zero, .flex = .initial });
    // A basis of content passes over the width, and the ratio fills it
    // from the height.
    const content = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .align_cross = .stretch });
    _ = try append(&tape, .box, content, .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 50 }, .aspect_ratio = 2, .min_width = .zero, .flex = .{ .shrink = 1, .basis = .content } });
    // Down a column the width is the definite one.
    const column = try append(&tape, .box, root, .{ .display = .flex, .direction = .column, .align_cross = .stretch, .width = .{ .fixed = 80 } });
    _ = try append(&tape, .box, column, .{ .aspect_ratio = 2, .min_height = .zero, .flex = .{ .shrink = 1, .basis = .content } });
    // The minimum height transfers to an item whose height is not definite.
    const limited = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .align_cross = .stretch });
    _ = try append(&tape, .box, limited, .{ .aspect_ratio = 2, .min_height = .{ .fixed = 30 }, .min_width = .zero, .flex = .initial });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 220 },
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 100, .w = 300, .h = 50 },
        .{ .x = 0, .y = 100, .w = 100, .h = 50 },
        .{ .x = 0, .y = 150, .w = 80, .h = 40 },
        .{ .x = 0, .y = 150, .w = 80, .h = 40 },
        .{ .x = 0, .y = 190, .w = 300, .h = 30 },
        .{ .x = 0, .y = 190, .w = 60, .h = 30 },
    }, tape);
}

test "a box whose aspect ratio gives its width adds it to its container's min-content width (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const narrow = try append(&tape, .box, root, .{ .display = .block, .width = .min_content });
    _ = try append(&tape, .box, narrow, .{ .display = .block, .height = .{ .fixed = 100 }, .aspect_ratio = 1 });
    // A width of content inside is the ratio's too.
    const nested = try append(&tape, .box, root, .{ .display = .block, .width = .min_content });
    _ = try append(&tape, .box, nested, .{ .display = .block, .width = .min_content, .height = .{ .fixed = 40 }, .aspect_ratio = 2 });
    // A `min-content` width is no less than the content.
    const floored = try append(&tape, .box, root, .{ .display = .block, .width = .min_content, .height = .{ .fixed = 25 }, .aspect_ratio = 1 });
    _ = try append(&tape, .box, floored, .{ .display = .block, .width = .{ .fixed = 60 } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 165 },
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 100, .w = 80, .h = 40 },
        .{ .x = 0, .y = 100, .w = 80, .h = 40 },
        .{ .x = 0, .y = 140, .w = 60, .h = 25 },
        .{ .x = 0, .y = 140, .w = 60, .h = 0 },
    }, tape);
}

test "a height of content is the height an aspect ratio gives (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    _ = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .height = .min_content, .aspect_ratio = 2 });
    _ = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 }, .height = .fit_content_stretch, .aspect_ratio = 4 });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 75 },
        .{ .x = 0, .y = 0, .w = 100, .h = 50 },
        .{ .x = 0, .y = 50, .w = 100, .h = 25 },
    }, tape);
}

test "only the flex container of an item with an aspect ratio looks for one" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    // Its row has no room, and it shrinks no further than what its ratio
    // makes of its height.
    const square: style.Box = .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .aspect_ratio = 1, .flex = .initial };
    const narrow: style.Box = .{ .display = .flex, .direction = .row, .width = .{ .fixed = 0 } };
    const root = try append(&tape, .box, null, .{ .display = .flex, .direction = .column, .width = .{ .fixed = 300 }, .height = .{ .fixed = 300 } });
    const plain = try append(&tape, .box, root, narrow);
    _ = try append(&tape, .box, plain, .{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .flex = .initial });
    const row = try append(&tape, .box, root, narrow);
    const item = try append(&tape, .box, row, square);
    // A basis of a length and a minimum of zero leave this one's ratio no say
    // in the column it is in.
    _ = try append(&tape, .box, root, .{ .width = .fill, .aspect_ratio = 2, .min_height = .zero, .flex = .{ .grow = 1, .shrink = 1, .basis = .{ .fixed = 0 } } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try std.testing.expectEqual(100, tape.nodes.items(.rect)[@backingInt(item)].w);
    const noted = tape.layout_scratch.?.ratio_container;
    try std.testing.expect(noted.includes(@backingInt(row)));
    for ([_]Tape.Node{ root, plain }) |n| try std.testing.expect(!noted.includes(@backingInt(n)));
}

test "each of two flex rows finds the aspect ratio of its item (css-flexbox-1 §9.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 200 } });
    var items: [2]Tape.Node = undefined;
    for (&items) |*item| {
        const row = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .fixed = 100 } });
        // Its row stretches it to 100 less a margin of 10% of 200.
        item.* = try append(&tape, .box, row, .{ .aspect_ratio = 1, .min_width = .zero, .margin = .{ .top = .{ .percent = 0.1 } }, .flex = .initial });
    }

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    for (items, [_]f32{ 20, 120 }) |item, y| {
        try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = y, .w = 80, .h = 80 }, tape.nodes.items(.rect)[@backingInt(item)]);
    }
}

test "a flex item's content size suggestion goes through its aspect ratio (css-flexbox-1 §4.5)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    // An item of a set width shrinks no further than what its ratio makes
    // of its height, and down a column no further than what it makes of
    // its width.
    const row = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .align_cross = .start, .width = .{ .fixed = 0 }, .height = .{ .fixed = 100 } });
    _ = try append(&tape, .box, row, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .aspect_ratio = 1, .flex = .initial });
    const column = try append(&tape, .box, root, .{ .display = .flex, .direction = .column, .align_cross = .start, .width = .{ .fixed = 100 }, .height = .{ .fixed = 0 } });
    _ = try append(&tape, .box, column, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 80 }, .aspect_ratio = 2, .flex = .initial });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 0, .y = 0, .w = 0, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 0, .y = 100, .w = 100, .h = 0 },
        .{ .x = 0, .y = 100, .w = 100, .h = 50 },
    }, tape);

    // The minimum height, through the ratio, limits the suggestion of an
    // item whose sizes are automatic.
    var limits: Tape = .empty;
    defer limits.deinit(std.testing.allocator);
    const limited = try append(&limits, .box, null, .{ .display = .flex, .direction = .row, .align_cross = .start, .width = .{ .fixed = 1 } });
    _ = try append(&limits, .box, limited, .{ .min_height = .{ .fixed = 25 }, .aspect_ratio = 8, .flex = .initial });

    _ = try run(Allocator.Error, &limits, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 1, .h = 25 },
        .{ .x = 0, .y = 0, .w = 200, .h = 25 },
    }, limits);
}

test "a column item's content size suggestion lies between the limits of its width sent through its ratio (css-flexbox-1 §4.5)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const short: style.Box = .{ .display = .flex, .direction = .column, .height = .{ .fixed = 1 } };
    const content: style.Box = .{ .display = .block, .height = .{ .fixed = 500 } };
    // The maximum width of 25 transfers a maximum height of 200, below the
    // content's 500.
    const held = try append(&tape, .box, try append(&tape, .box, root, short), .{ .width = .{ .fixed = 100 }, .max_width = .{ .fixed = 25 }, .aspect_ratio = 0.125, .flex = .initial });
    _ = try append(&tape, .box, held, content);
    // A width that is no limit leaves the content its height.
    const free = try append(&tape, .box, try append(&tape, .box, root, short), .{ .width = .{ .fixed = 25 }, .aspect_ratio = 0.125, .flex = .initial });
    _ = try append(&tape, .box, free, content);

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try std.testing.expectEqual(200, tape.nodes.items(.rect)[@backingInt(held)].h);
    try std.testing.expectEqual(500, tape.nodes.items(.rect)[@backingInt(free)].h);
}

test "a basis of content adds the size an aspect ratio gives to its container's content (css-flexbox-1 §9.9.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const column = try append(&tape, .box, root, .{ .display = .flex, .direction = .column });
    _ = try append(&tape, .box, column, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .aspect_ratio = 1, .min_height = .zero, .flex = .{ .shrink = 1, .basis = .content } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .w = 300, .h = 100 },
        .{ .w = 300, .h = 100 },
        .{ .w = 100, .h = 100 },
    }, tape);
}

test "a basis that is a share of no length is the size an aspect ratio gives (css-flexbox-1 §7.2.1, §9.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const column = try append(&tape, .box, root, .{ .display = .flex, .direction = .column, .align_cross = .start });
    _ = try append(&tape, .box, column, .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 500 }, .aspect_ratio = 0.4, .min_height = .zero, .flex = .{ .basis = .{ .percent = 0 } } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .w = 300, .h = 100 },
        .{ .w = 300, .h = 100 },
        .{ .w = 40, .h = 100 },
    }, tape);
}

test "items of a weight are as high as their content in a column of no height, and share one that it has (css-flexbox-1 §7.2.1)" {
    for ([_]?f32{ null, 60 }) |height| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .display = .flex, .direction = .column, .width = .{ .fixed = 300 } });
        const row = try append(&tape, .box, root, .{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = if (height) |h| .{ .fixed = h } else .{ .fit = .{} } });
        const column = try append(&tape, .box, row, .{ .display = .flex, .direction = .column });
        const item = try append(&tape, .box, column, .{ .flex = .weight(1), .min_height = .zero });
        _ = try append(&tape, .box, item, fixed(50, 20));
        const after = try append(&tape, .box, column, fixed(50, 20));

        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

        const rects = tape.nodes.items(.rect);
        const high: f32 = if (height) |h| h - 20 else 20;
        try std.testing.expectEqual(geometry.Rect{ .w = 50, .h = high }, rects[@backingInt(item)]);
        try std.testing.expectEqual(geometry.Rect{ .y = high, .w = 50, .h = 20 }, rects[@backingInt(after)]);
    }
}

test "an item of a basis below its automatic minimum adds the width its ratio makes to its row (css-flexbox-1 §4.5, §9.9.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 300 } });
    const least = try append(&tape, .box, root, .{ .display = .flex, .direction = .row });
    _ = try append(&tape, .box, least, .{ .height = .{ .fixed = 50 }, .aspect_ratio = 2, .flex = .{ .basis = .{ .fixed = 0 } } });
    const none = try append(&tape, .box, root, .{ .display = .flex, .direction = .row });
    _ = try append(&tape, .box, none, .{ .height = .{ .fixed = 50 }, .aspect_ratio = 2, .min_width = .zero, .flex = .{ .basis = .{ .fixed = 0 } } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    for ([_]f32{ 300, 100, 100, 0, 0 }, rects) |width, rect| try std.testing.expectEqual(width, rect.w);
}

test "a height that is a share of a definite height goes through an aspect ratio (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 }, .height = .{ .fixed = 200 } });
    const half = try append(&tape, .box, root, .{ .display = .block, .height = .{ .percent = 0.5 }, .aspect_ratio = 2 });
    // And one that a row stretches from a share of a share.
    const row = try append(&tape, .box, half, .{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .percent = 0.4 } });
    const item = try append(&tape, .box, row, .{ .aspect_ratio = 1.5, .flex = .initial });
    // A share of a height that the content gives is no height to send.
    const holder = try append(&tape, .box, root, .{ .display = .block });
    const free = try append(&tape, .box, holder, .{ .display = .block, .height = .{ .percent = 0.5 }, .max_height = .{ .percent = 0.1 }, .aspect_ratio = 6 });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual(geometry.Rect{ .w = 200, .h = 100 }, rects[@backingInt(half)]);
    try std.testing.expectEqual(geometry.Rect{ .w = 60, .h = 40 }, rects[@backingInt(item)]);
    try std.testing.expectEqual(geometry.Rect{ .y = 100, .w = 300, .h = 50 }, rects[@backingInt(free)]);
}

test "a limit that is a size of content is the size an aspect ratio gives (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const wide = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 10 }, .min_width = .min_content, .height = .{ .fixed = 40 }, .aspect_ratio = 2 });
    const high = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 50 }, .height = .{ .fixed = 10 }, .min_height = .min_content, .aspect_ratio = 0.5 });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual(geometry.Rect{ .w = 80, .h = 40 }, rects[@backingInt(wide)]);
    try std.testing.expectEqual(geometry.Rect{ .y = 40, .w = 50, .h = 100 }, rects[@backingInt(high)]);
}

test "a float that shrinks to fit keeps the width its aspect ratio makes of its height (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const narrow = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 0 } });
    const float = try append(&tape, .box, narrow, .{ .display = .block, .float = .left, .height = .{ .fixed = 100 }, .aspect_ratio = 1 });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try std.testing.expectEqual(geometry.Rect{ .w = 100, .h = 100 }, tape.nodes.items(.rect)[@backingInt(float)]);
}

test "a row's content counts the width an item's aspect ratio makes of the height it stretches to (css-flexbox-1 §9.8)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const column = try append(&tape, .box, root, .{ .display = .flex, .direction = .column, .align_cross = .start });
    const row = try append(&tape, .box, column, .{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .fixed = 100 } });
    _ = try append(&tape, .box, row, .{ .aspect_ratio = 1, .flex = .initial });
    _ = try append(&tape, .box, row, .{ .aspect_ratio = 2, .margin = .all(10), .flex = .initial });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 0, .y = 0, .w = 280, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 110, .y = 10, .w = 160, .h = 80 },
    }, tape);
}

test "the min-content width of a row counts the width an item's aspect ratio makes of a height that is a share (css-sizing-4 §5.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const outer = try append(&tape, .box, root, .{ .display = .block, .width = .min_content, .height = .{ .fixed = 100 } });
    const row = try append(&tape, .box, outer, .{ .display = .flex, .direction = .row, .align_cross = .stretch, .height = .{ .percent = 1 } });
    _ = try append(&tape, .box, row, .{ .width = .{ .fixed = 30 }, .flex = .initial });
    _ = try append(&tape, .box, row, .{ .aspect_ratio = 2, .flex = .initial });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .w = 300, .h = 100 },
        .{ .w = 230, .h = 100 },
        .{ .w = 230, .h = 100 },
        .{ .w = 30, .h = 100 },
        .{ .x = 30, .w = 200, .h = 100 },
    }, tape);
}

test "a wrapped column is as wide as an item's aspect ratio makes the height it is flexed to (css-flexbox-1 §9.8)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .flex, .direction = .column, .align_cross = .start, .width = .{ .fixed = 300 } });
    const column = try append(&tape, .box, root, .{ .display = .flex, .direction = .column, .wrap = .wrap, .height = .{ .fixed = 100 } });
    _ = try append(&tape, .box, column, .{ .height = .{ .fixed = 50 }, .min_height = .zero, .aspect_ratio = 1, .flex = .{ .grow = 1, .shrink = 1, .basis = .{ .fixed = 0 } } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .w = 300, .h = 100 },
        .{ .w = 100, .h = 100 },
        .{ .w = 100, .h = 100 },
    }, tape);
}

test "an item wider than its column keeps its minimum width (CSS 2.2 §10.4)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .flex, .direction = .column, .align_cross = .start, .width = .{ .fixed = 20 } });
    _ = try append(&tape, .box, root, .{ .min_width = .{ .fixed = 100 }, .height = .{ .fixed = 10 }, .flex = .initial });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 20, .h = 10 },
        .{ .x = 0, .y = 0, .w = 100, .h = 10 },
    }, tape);
}

test "baseline lines up the first baselines of a row's children (flexbox 8.3)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 200 }, .align_cross = .baseline });
    _ = try append(&tape, .box, root, fixed(30, 20));
    _ = try append(&tape, .box, root, fixed(30, 40));
    const padded = try append(&tape, .box, root, .{ .padding = .{ .top = 5 } });
    _ = try append(&tape, .box, padded, fixed(10, 10));
    _ = try append(&tape, .box, root, boxOf(30, 10, .{ .margin = .{ .top = .{ .fixed = 6 } } }));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    // A box with no baseline has one at its bottom edge, and a box with
    // children takes its first child's. Every baseline is at 40.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 40 },
        .{ .x = 0, .y = 20, .w = 30, .h = 20 },
        .{ .x = 30, .y = 0, .w = 30, .h = 40 },
        .{ .x = 60, .y = 25, .w = 10, .h = 15 },
        .{ .x = 60, .y = 30, .w = 10, .h = 10 },
        .{ .x = 70, .y = 30, .w = 30, .h = 10 },
    }, tape);
}

test "last_baseline lines up the last baselines at the end of the line" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(200, 100, .{ .align_cross = .last_baseline }));
    _ = try append(&tape, .box, root, fixed(30, 20));
    const padded = try append(&tape, .box, root, .{ .padding = .{ .bottom = 5 } });
    _ = try append(&tape, .box, padded, fixed(10, 10));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    // The box's last baseline is its child's bottom edge, 5 above its own.
    // Both baselines are at 95.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 100 },
        .{ .x = 0, .y = 75, .w = 30, .h = 20 },
        .{ .x = 30, .y = 85, .w = 10, .h = 15 },
        .{ .x = 30, .y = 85, .w = 10, .h = 10 },
    }, tape);
}

test "a table gives the view it is the root of the baselines that it gives a row (CSS 2.2 §17.5.3)" {
    const Case = struct { cells: [2]style.Box, collapse: ?style.BorderCollapse = null, first: f32, last: f32 };
    const low: style.Box = .{ .display = .table_cell, .vertical_align = .middle, .height = .{ .fixed = 40 }, .padding = .{ .bottom = 5 } };
    var bordered = low;
    bordered.border = .{ .widths = .all(8) };
    var aligned = low;
    aligned.vertical_align = .baseline;
    var top = low;
    top.vertical_align = .top;
    top.padding.bottom = 12;
    for ([_]Case{
        .{ .cells = .{ low, top }, .first = 35, .last = 75 },
        .{ .cells = .{ top, aligned }, .first = 10, .last = 50 },
        // Half of a collapsed border is the cell's. The other half of one at the edge
        // is the table's.
        .{ .cells = .{ bordered, bordered }, .collapse = .collapse, .first = 35, .last = 75 },
    }) |case| {
        for ([_]bool{ false, true }) |is_root| {
            var tape: Tape = .empty;
            defer tape.deinit(std.testing.allocator);
            const around: ?Tape.Node = if (is_root) null else try append(&tape, .box, null, .{ .direction = .row, .align_cross = .baseline });
            if (around) |row| _ = try append(&tape, .box, row, fixed(10, 100));
            const table = try append(&tape, .box, around, .{ .display = .table, .border_collapse = case.collapse });
            for (0..2) |_| {
                const row = try append(&tape, .box, table, .{ .display = .table_row });
                for (case.cells) |cell| _ = try append(&tape, .box, try append(&tape, .box, row, cell), fixed(10, 10));
            }
            _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
            if (!is_root) {
                try std.testing.expectEqual(100 - case.first, tape.nodes.items(.rect)[@backingInt(table)].y);
                continue;
            }
            try std.testing.expectEqual(Baselines{ .first = case.first, .last = case.last }, laidOutBaselines(&tape, {}));
        }
    }
}

test "a flex container takes its baselines from the items of its top and bottom line that share one, or from the items at either end (css-flexbox-1 §8.5)" {
    const Case = struct { container: style.Box, items: [2]style.Box, first: f32, last: f32 };
    const cases = [_]Case{
        // The second item aligns by its baseline, and the first does not.
        .{ .container = .{ .direction = .row }, .items = .{ fixed(10, 10), boxOf(10, 30, .{ .align_self = .baseline }) }, .first = 30, .last = 30 },
        .{ .container = .{ .direction = .row }, .items = .{ boxOf(10, 10, .{ .order = 1 }), fixed(10, 20) }, .first = 20, .last = 10 },
        .{ .container = .{ .direction = .row, .height = .{ .fixed = 40 }, .align_cross = .center_unsafe }, .items = .{ fixed(10, 10), fixed(10, 20) }, .first = 25, .last = 30 },
        .{ .container = .{ .height = .{ .fixed = 40 }, .align_main = .center }, .items = .{ fixed(10, 10), boxOf(10, 6, .{ .align_self = .end_unsafe }) }, .first = 22, .last = 28 },
        .{ .container = .{ .reverse = true }, .items = .{ fixed(10, 10), fixed(10, 6) }, .first = 6, .last = 16 },
        .{ .container = .{ .direction = .row, .reverse = true }, .items = .{ fixed(10, 10), fixed(10, 6) }, .first = 6, .last = 10 },
        .{ .container = .{ .direction = .row, .width = .{ .fixed = 20 }, .wrap = .wrap }, .items = .{ fixed(20, 10), fixed(20, 30) }, .first = 10, .last = 40 },
        .{ .container = .{ .direction = .row, .width = .{ .fixed = 20 }, .wrap = .wrap_reverse }, .items = .{ fixed(20, 10), fixed(20, 30) }, .first = 30, .last = 40 },
    };
    for (cases) |case| {
        for ([_]style.AlignCross{ .baseline, .last_baseline }, [_]f32{ case.first, case.last }) |alignment, baseline| {
            var tape: Tape = .empty;
            defer tape.deinit(std.testing.allocator);
            const root = try append(&tape, .box, null, .{ .direction = .row, .align_cross = alignment });
            _ = try append(&tape, .box, root, fixed(10, 100));
            const container = try append(&tape, .box, root, case.container);
            for (case.items) |item| _ = try append(&tape, .box, container, item);
            _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
            try std.testing.expectEqual(100 - baseline, tape.nodes.items(.rect)[@backingInt(container)].y);
        }
        // The same container as the root of a view, once laid out.
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, case.container);
        for (case.items) |item| _ = try append(&tape, .box, root, item);
        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
        try std.testing.expectEqual(Baselines{ .first = case.first, .last = case.last }, laidOutBaselines(&tape, {}));
    }
}

test "a baseline outside its item takes no more of the line than the item (css-flexbox-1 §9.4 step 8)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .align_cross = .baseline });
    const low = try append(&tape, .box, root, .{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 20 } });
    _ = try append(&tape, .box, low, boxOf(10, 10, .{ .margin = .{ .top = .{ .fixed = 50 } }, .flex = .{ .shrink = 0 } }));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try std.testing.expectEqual(geometry.Rect{ .w = 10, .h = 20 }, tape.nodes.items(.rect)[@backingInt(low)]);
    try std.testing.expectEqual(20, tape.nodes.items(.rect)[@backingInt(root)].h);
}

test "a baseline across a column is flex-start, and a last one flex-end (css-flexbox-1 §8.3)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .wrap = .wrap_reverse });
    const first = try append(&tape, .box, root, boxOf(10, 10, .{ .align_self = .baseline }));
    const last = try append(&tape, .box, root, boxOf(10, 10, .{ .align_self = .last_baseline }));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try std.testing.expectEqual(90, tape.nodes.items(.rect)[@backingInt(first)].x);
    try std.testing.expectEqual(0, tape.nodes.items(.rect)[@backingInt(last)].x);
}

test "items that align by baseline across a column share their left edges (css-flexbox-1 §8.3, css-align-3 §9.1)" {
    // The left margin and the width of each of three items, the second of
    // which does not align so, and where the first and the last stand.
    const cases = [_]struct { is_rtl: bool = false, wrap: style.FlexWrap = .nowrap, align_self: style.AlignSelf = .baseline, items: [3][2]f32, first: f32, last: f32 }{
        .{ .items = .{ .{ 5, 10 }, .{ 20, 10 }, .{ 8, 40 } }, .first = 8, .last = 8 },
        .{ .items = .{ .{ 8, 10 }, .{ 20, 10 }, .{ 5, 40 } }, .first = 8, .last = 8 },
        .{ .is_rtl = true, .items = .{ .{ 0, 10 }, .{ 0, 90 }, .{ 0, 40 } }, .first = 60, .last = 60 },
        .{ .is_rtl = true, .items = .{ .{ 0, 40 }, .{ 0, 90 }, .{ 0, 10 } }, .first = 60, .last = 60 },
        .{ .wrap = .wrap_reverse, .items = .{ .{ 0, 10 }, .{ 0, 20 }, .{ 0, 40 } }, .first = 60, .last = 60 },
        .{ .align_self = .last_baseline, .items = .{ .{ 0, 10 }, .{ 0, 90 }, .{ 0, 40 } }, .first = 60, .last = 60 },
        .{ .is_rtl = true, .align_self = .last_baseline, .items = .{ .{ 5, 10 }, .{ 20, 10 }, .{ 8, 40 } }, .first = 8, .last = 8 },
    };
    for (cases) |case| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const box: style.Box = .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .wrap = case.wrap, .align_cross = .center };
        const root = try append(&tape, .box, null, box);
        if (tape.rare_layouts.items.len == 0) try tape.appendRareLayout(std.testing.allocator, .init(0, box), null);
        var items: [3]Tape.Node = undefined;
        for (&items, case.items, 0..) |*item, declared, i| {
            item.* = try append(&tape, .box, root, boxOf(declared[1], 10, .{ .margin = .{ .left = .{ .fixed = declared[0] } }, .align_self = if (i == 1) .auto else case.align_self }));
        }
        for (tape.rare_layouts.items) |*record| record.is_rtl = case.is_rtl;

        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

        try std.testing.expectEqual(case.first, tape.nodes.items(.rect)[@backingInt(items[0])].x);
        try std.testing.expectEqual(case.last, tape.nodes.items(.rect)[@backingInt(items[2])].x);
    }
}

test "a line that runs right to left or stacks from the far end aligns by baseline alike in a pass that can turn" {
    const gpa = std.testing.allocator;
    const texts = [_]Lined.Text{
        .{ .width = 10, .height = 10, .ascent = 8 },
        .{ .width = 30, .height = 24, .ascent = 12 },
        .{ .width = 20, .height = 40, .ascent = 31 },
        .{ .width = 25, .height = 8, .ascent = 6 },
    };
    for ([_]style.Direction{ .row, .column }) |direction| for ([_]bool{ false, true }) |is_rtl| for ([_]bool{ false, true }) |has_rtl_items| for (std.enums.values(style.FlexWrap)) |flex_wrap| for ([_]style.AlignSelf{ .baseline, .last_baseline }) |align_self| {
        errdefer std.debug.print("{t}, rtl {}, items rtl {}, {t}, {t}\n", .{ direction, is_rtl, has_rtl_items, flex_wrap, align_self });
        var rects: [2][texts.len]geometry.Rect = undefined;
        for (&rects, [_]bool{ false, true }) |*laid, is_standing_in| {
            var tape: Tape = .empty;
            defer tape.deinit(gpa);
            // Two items fit each line of a row, and all fit one of a column.
            const box: style.Box = .{ .direction = direction, .width = .{ .fixed = 60 }, .height = .{ .fixed = 150 }, .wrap = flex_wrap, .align_cross = .center };
            const root = try append(&tape, .box, null, box);
            if (tape.rare_layouts.items.len == 0) try tape.appendRareLayout(gpa, .init(0, box), null);
            var nodes: [texts.len]u32 = undefined;
            for (&nodes, 0..) |*node, i| {
                const left: f32 = @floatFromInt(2 * i);
                node.* = @backingInt(try append(&tape, .text, root, .{ .align_self = align_self, .margin = .{ .left = .{ .fixed = left }, .top = .{ .fixed = 1 } } }));
            }
            for (tape.rare_layouts.items) |*record| record.is_rtl = if (record.node == 0) is_rtl else has_rtl_items;
            const lined: Lined = .{ .texts = &texts, .nodes = &nodes };
            const space: Space = .{ .width = 800, .height = 600 };
            _ = if (is_standing_in)
                try runStandingIn(Allocator.Error, &tape, space, lined, Lined.size)
            else
                try run(Allocator.Error, &tape, space, lined, Lined.size);
            for (laid, nodes) |*rect, node| rect.* = tape.nodes.items(.rect)[node];
        }
        try std.testing.expectEqualDeep(rects[0], rects[1]);
    };
}

/// Texts, one for each leaf in declaration order, that each wrap to as
/// many rows `height` high as their whole `width` needs at the width they
/// are given, with a baseline `ascent` below the top of each row.
const Lined = struct {
    texts: []const Text,
    /// The leaf each text is, in order.
    nodes: []const u32,

    const Text = struct { width: f32, height: f32, ascent: f32 };

    fn textOf(lined: Lined, node: Tape.Node) Text {
        const index = std.mem.findScalar(u32, lined.nodes, @backingInt(node)).?;
        return lined.texts[index];
    }

    fn rows(text: Text, width: ?f32) f32 {
        const given = width orelse return 1;
        return @max(@ceil(text.width / @max(given, 1) - 1e-3), 1);
    }

    fn size(lined: Lined, node: Tape.Node, width: ?f32) Allocator.Error!geometry.Size {
        const text = lined.textOf(node);
        return .{ .w = @min(text.width, width orelse text.width), .h = rows(text, width) * text.height };
    }

    /// `size`, for a tape that `runStandingIn` lays out.
    pub const sizeStandingIn = size;

    pub fn leastWidthStandingIn(_: Lined, _: Tape.Node) Allocator.Error!?f32 {
        return null;
    }

    pub fn baseline(lined: Lined, node: Tape.Node, width: f32) ?Baselines {
        const text = lined.textOf(node);
        return .{ .first = text.ascent, .last = (rows(text, width) - 1) * text.height + text.ascent };
    }
};

test "texts line up their first baselines in a row, a box taking its first text's (css-align-3 §9.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 300 }, .align_cross = .baseline });
    const small = try append(&tape, .text, root, .{});
    const large = try append(&tape, .text, root, .{ .width = .{ .fixed = 60 } });
    const padded = try append(&tape, .box, root, .{ .padding = .{ .top = 10 } });
    const inside = try append(&tape, .text, padded, .{});
    const lined: Lined = .{
        .texts = &.{ .{ .width = 40, .height = 17, .ascent = 13 }, .{ .width = 100, .height = 29, .ascent = 22 }, .{ .width = 30, .height = 20, .ascent = 15 } },
        .nodes = &.{ @backingInt(small), @backingInt(large), @backingInt(inside) },
    };

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, lined, Lined.size);

    // The first baselines are 13, 22 and 10 + 15 below the tops, and all
    // stand at 25. The large text wraps to two rows.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 61 },
        .{ .x = 0, .y = 12, .w = 40, .h = 17 },
        .{ .x = 40, .y = 3, .w = 60, .h = 58 },
        .{ .x = 100, .y = 0, .w = 30, .h = 30 },
        .{ .x = 100, .y = 10, .w = 30, .h = 20 },
    }, tape);
}

test "texts line up their last baselines in a row" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 300 }, .align_cross = .last_baseline });
    const small = try append(&tape, .text, root, .{});
    const large = try append(&tape, .text, root, .{ .width = .{ .fixed = 60 } });
    const lined: Lined = .{
        .texts = &.{ .{ .width = 40, .height = 17, .ascent = 13 }, .{ .width = 100, .height = 29, .ascent = 22 } },
        .nodes = &.{ @backingInt(small), @backingInt(large) },
    };

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, lined, Lined.size);

    // The large text's last baseline is 29 + 22 below its top, and the
    // small text's stands beside it, 51 below the row's top.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 58 },
        .{ .x = 0, .y = 38, .w = 40, .h = 17 },
        .{ .x = 40, .y = 0, .w = 60, .h = 58 },
    }, tape);
}

test "a block container takes its baselines from its line boxes, past a child that holds none (css-align-3 §9.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 300 }, .align_cross = .baseline });
    const small = try append(&tape, .text, root, .{});
    const container = try append(&tape, .box, root, .{ .display = .block, .width = .{ .fixed = 100 } });
    _ = try append(&tape, .box, container, .{ .display = .block, .height = .{ .fixed = 18 } });
    const inside = try append(&tape, .text, container, .{});
    const lined: Lined = .{
        .texts = &.{ .{ .width = 40, .height = 17, .ascent = 13 }, .{ .width = 30, .height = 20, .ascent = 15 } },
        .nodes = &.{ @backingInt(small), @backingInt(inside) },
    };

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, lined, Lined.size);

    // The bar holds no line, so the block's baseline is its text's, 18 +
    // 15 below its top, and the small text stands 33 - 13 below the row's.
    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual(20, rects[@backingInt(small)].y);
    try std.testing.expectEqual(0, rects[@backingInt(container)].y);
    try std.testing.expectEqual(18, rects[@backingInt(inside)].y);
}

test "a block container holds a child to a minimum and a maximum that are shares of its definite height (CSS 2.2 §10.7)" {
    const half: style.Length = .{ .percent = 0.5 };
    const tall: style.Box = .{ .display = .block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 80 }, .max_height = half };
    const short: style.Box = .{ .display = .block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .min_height = half };
    const parents = [_]struct { box: style.Box, held: [2]f32 }{
        .{ .box = .{ .display = .block, .width = .fill, .height = .{ .fixed = 100 } }, .held = .{ 50, 50 } },
        // A share of a height that the content gives is no limit.
        .{ .box = .{ .display = .block, .width = .fill, .height = .max_content }, .held = .{ 80, 10 } },
        // Heights that only the parent of the block gives it.
        .{ .box = .{ .display = .block, .width = .fill, .height = .{ .grow = 1 } }, .held = .{ 60, 60 } },
        .{ .box = .{ .display = .block, .width = .fill, .height = .{ .percent = 0.5 } }, .held = .{ 30, 30 } },
        .{ .box = .{ .display = .block, .width = .fill, .height = .{ .fixed = 200 }, .max_height = .{ .percent = 1 } }, .held = .{ 60, 60 } },
        .{ .box = .{ .display = .flow_root, .width = .fill, .height = .{ .fixed = 100 } }, .held = .{ 50, 50 } },
    };
    const roots = [_]style.Box{
        .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 120 } },
        .{ .width = .fill, .height = .fill },
        .{ .width = .fill, .height = .fill, .direction = .row },
        .{ .width = .fill, .height = .fill, .display = .block },
    };
    for (roots, 0..) |around, i| for (parents, 0..) |parent, j| {
        // A height that grows in a block container is `auto`.
        if (around.display == .block and parent.box.height == .grow) continue;
        errdefer std.debug.print("root {d}, parent {d}\n", .{ i, j });
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, around);
        const outer = try append(&tape, .box, root, parent.box);
        _ = try append(&tape, .box, outer, tall);
        _ = try append(&tape, .box, outer, short);
        _ = try run(Allocator.Error, &tape, .{ .width = 200, .height = 120 }, {}, noLeaf);
        const rects = tape.nodes.items(.rect);
        try std.testing.expectEqual(parent.held, .{ rects[2].h, rects[3].h });
        try std.testing.expectEqual(rects[2].y + rects[2].h, rects[3].y);
    };
}

test "a tape without a block container reads nothing that one before it left" {
    const gpa = std.testing.allocator;
    const space: Space = .{ .width = 800, .height = 600 };
    const words: Words = .{ .widths = &.{ 30, 40, 20 } };
    var tape: Tape = .empty;
    defer tape.deinit(gpa);
    const before = try append(&tape, .box, null, .{ .display = .block });
    for (0..2) |_| _ = try append(&tape, .text, before, .{ .width = .fill });
    _ = try run(Allocator.Error, &tape, space, words, Words.size);

    // More items than there were elements, down a definite height.
    tape.clearRetainingCapacity();
    const column = try append(&tape, .box, null, .{ .height = .{ .fixed = 100 }, .wrap = .wrap });
    for (0..8) |_| _ = try append(&tape, .box, column, fixed(10, 10));
    _ = try run(Allocator.Error, &tape, space, words, Words.size);
    for (tape.nodes.items(.rect)[1..], 0..) |rect, i| try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = @floatFromInt(10 * i), .w = 10, .h = 10 }, rect);

    // A text in the place of one that filled a block. It grows from nothing
    // here, and its words give the item no width.
    tape.clearRetainingCapacity();
    const row = try append(&tape, .box, null, flexRow(60, 50, .{}));
    const item = try append(&tape, .box, row, .{ .flex = .initial });
    _ = try append(&tape, .text, item, .{ .width = .fill });
    _ = try run(Allocator.Error, &tape, space, words, Words.size);
    try std.testing.expectEqual(0, tape.nodes.items(.rect)[1].w);
}

test "a block that is a grid item holds a child to a share of its area's height (css-grid-2 §6.2)" {
    const template: css_grid.Template = .{ .rows = &.{.{ .track = .fixed(100) }} };
    for ([_]style.Sizing{ .auto, .fill, .{ .percent = 1 } }) |height| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 200 }, .grid = &template });
        const outer = try appendGridded(&tape, .box, root, .{ .display = .block, .height = height });
        _ = try appendGridded(&tape, .box, outer, .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 80 }, .max_height = .{ .percent = 0.5 } });
        _ = try run(Allocator.Error, &tape, .{ .width = 200, .height = 120 }, {}, noLeaf);
        try std.testing.expectEqual(50, tape.nodes.items(.rect)[2].h);
    }
}

test "a table of a definite height gives it to a block that its row holds in no cell (CSS 2.2 §17.5.3)" {
    const Case = struct { height: style.Sizing, child: f32 };
    for ([_]Case{ .{ .height = .{ .percent = 1 }, .child = 60 }, .{ .height = .{ .fixed = 80 }, .child = 40 }, .{ .height = .auto, .child = 0 } }) |case| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .display = .block, .width = .fill, .height = .fill });
        const table = try append(&tape, .box, root, .{ .display = .table, .width = .{ .fixed = 100 }, .height = case.height });
        const row = try append(&tape, .box, table, .{ .display = .table_row });
        _ = try append(&tape, .box, row, .{ .display = .block, .height = .{ .percent = 0.5 } });
        _ = try run(Allocator.Error, &tape, .{ .width = 200, .height = 120 }, {}, noLeaf);
        try std.testing.expectEqual(case.child, tape.nodes.items(.rect)[3].h);
    }
}

test "a block beside a float is held to a share of its container's height (CSS 2.2 §10.7)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .flow_root, .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 } });
    _ = try append(&tape, .box, root, .{ .float = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 80 }, .max_height = .{ .percent = 0.3 } });
    const block_box = try append(&tape, .box, root, .{ .display = .block, .max_height = .{ .percent = 0.5 } });
    _ = try append(&tape, .box, block_box, .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 80 } });
    _ = try append(&tape, .box, root, .{ .display = .block, .clear = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } });
    _ = try run(Allocator.Error, &tape, .{ .width = 200, .height = 100 }, {}, noLeaf);
    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual([3]f32{ 30, 50, 50 }, .{ rects[1].h, rects[2].h, rects[4].y });
}

test "a flow root beside a float keeps its share of a definite height, and without one is as high as its content (CSS 2.2 §9.5 and §10.5)" {
    for ([_]style.Sizing{ .{ .fixed = 100 }, .{ .fit = .{} } }, [_]f32{ 50, 40 }) |height, expected| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .display = .flow_root, .width = .{ .fixed = 60 }, .height = height });
        _ = try append(&tape, .box, root, .{ .float = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 80 } });
        const beside = try append(&tape, .box, root, .{ .display = .flow_root, .height = .{ .percent = 0.5 } });
        // Two floats of 30 fit a line of 60 and not one of 40.
        for (0..2) |_| _ = try append(&tape, .box, beside, .{ .float = .left, .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 } });
        _ = try run(Allocator.Error, &tape, .{ .width = 200, .height = 100 }, {}, noLeaf);
        const rect = tape.nodes.items(.rect)[@backingInt(beside)];
        try std.testing.expectEqual([3]f32{ 20, 40, expected }, .{ rect.x, rect.w, rect.h });
    }
}

test "a percent height of a float is of its container's height, or `auto` where that is (CSS 2.2 §10.5)" {
    for ([_]style.Sizing{ .{ .fixed = 60 }, .{ .fit = .{} } }, [_][2]f32{ .{ 30, 30 }, .{ 10, 10 } }) |height, expected| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .display = .flow_root, .width = .{ .fixed = 200 }, .height = height });
        const float = try append(&tape, .box, root, .{ .display = .block, .float = .left, .width = .{ .fixed = 20 }, .height = .{ .percent = 0.5 } });
        _ = try append(&tape, .box, float, fixed(10, 10));
        _ = try append(&tape, .box, root, .{ .display = .block, .clear = .left, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } });
        _ = try run(Allocator.Error, &tape, .{ .width = 200, .height = 100 }, {}, noLeaf);
        const rects = tape.nodes.items(.rect);
        try std.testing.expectEqual(expected, .{ rects[1].h, rects[3].y });
    }
}

test "a percentage gap is of the content box along the direction, and of nothing while measured (css-align-3 §8.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 300 } });
    const row = try append(&tape, .box, root, .{ .direction = .row, .width = .{ .fixed = 210 }, .padding = .all(5), .gap_percent = 0.1 });
    for (0..3) |_| _ = try append(&tape, .box, row, fixed(30, 10));
    const lines = try append(&tape, .box, root, .{ .direction = .row, .width = .{ .fixed = 70 }, .height = .{ .fixed = 50 }, .wrap = .wrap, .align_content = .start, .line_gap_percent = 0.2 });
    for (0..2) |_| _ = try append(&tape, .box, lines, fixed(40, 10));
    const fits = try append(&tape, .box, root, .{ .direction = .row, .gap_percent = 0.5 });
    for (0..2) |_| _ = try append(&tape, .box, fits, fixed(20, 10));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    // A tenth of the row's content box of 200 is 20, a fifth of the lines'
    // height of 50 is 10, and the row that fits its content measures no
    // gap and then lays its children out half of its 40 apart.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 80 },
        .{ .x = 0, .y = 0, .w = 210, .h = 20 },
        .{ .x = 5, .y = 5, .w = 30, .h = 10 },
        .{ .x = 55, .y = 5, .w = 30, .h = 10 },
        .{ .x = 105, .y = 5, .w = 30, .h = 10 },
        .{ .x = 0, .y = 20, .w = 70, .h = 50 },
        .{ .x = 0, .y = 20, .w = 40, .h = 10 },
        .{ .x = 0, .y = 40, .w = 40, .h = 10 },
        .{ .x = 0, .y = 70, .w = 40, .h = 10 },
        .{ .x = 0, .y = 70, .w = 20, .h = 10 },
        .{ .x = 40, .y = 70, .w = 20, .h = 10 },
    }, tape);
}

test "a gap of a share less a length is never below none, measured or laid out (css-values-4 §10.12)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .align_cross = .start });
    const cases = [_]struct { style.Box, f32, f32 }{
        // A tenth of 200 is 20, and 5 less is 15.
        .{ .{ .direction = .row, .width = .{ .fixed = 200 }, .gap = -5, .gap_percent = 0.1 }, 45, 0 },
        // A tenth of 40 is less than 5.
        .{ .{ .direction = .row, .width = .{ .fixed = 40 }, .gap = -5, .gap_percent = 0.1 }, 30, 0 },
        // A row as wide as its content measures no gap, and lays out half
        // of its 60 less 10.
        .{ .{ .direction = .row, .gap = -10, .gap_percent = 0.5 }, 50, 0 },
        .{ .{ .direction = .row, .width = .{ .fixed = 40 }, .height = .{ .fixed = 100 }, .wrap = .wrap, .align_content = .start, .line_gap = -5, .line_gap_percent = 0.1 }, 0, 15 },
        // Lines share no part of a height that is by their content.
        .{ .{ .direction = .row, .width = .{ .fixed = 40 }, .wrap = .wrap, .align_content = .start, .line_gap = -5, .line_gap_percent = 0.5 }, 0, 10 },
    };
    var rows: [cases.len]Tape.Node = undefined;
    for (cases, &rows) |case, *row| {
        row.* = try append(&tape, .box, root, case[0]);
        for (0..2) |_| _ = try append(&tape, .box, row.*, fixed(30, 10));
    }

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    for (cases, rows) |case, row| {
        const second = rects[@backingInt(row) + 2];
        try std.testing.expectEqual(case[1], second.x);
        try std.testing.expectEqual(case[2], second.y - rects[@backingInt(row)].y);
    }
    try std.testing.expectEqual(60, rects[@backingInt(rows[2])].w);
    try std.testing.expectEqual(20, rects[@backingInt(rows[4])].h);
}

test "a flexbox layout reads nothing from the time before" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 100 }, .wrap = .wrap, .align_cross = .baseline });
    for (0..5) |i| _ = try append(&tape, .box, root, boxOf(30, @floatFromInt(10 + i), .{ .flex = .weight(1), .order = @intCast(i % 2) }));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    const first = try std.testing.allocator.dupe(geometry.Rect, tape.nodes.items(.rect));
    defer std.testing.allocator.free(first);
    for (tape.nodes.items(.rect), 0..) |*rect, i| rect.* = .{ .x = @floatFromInt(i * 7), .y = -3, .w = 1e9, .h = 0.5 };
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(first, tape);
}

/// Leaves that hold words of these widths with a space of 5 between two,
/// which wrap at the width they are given onto rows 10 high, as a text
/// does.
const Words = struct {
    widths: []const f32,

    fn size(words: Words, _: Tape.Node, width: ?f32) Allocator.Error!geometry.Size {
        const space = 5;
        var widest: f32 = 0;
        var row_width: f32 = 0;
        var rows: f32 = 1;
        for (words.widths, 0..) |word, i| {
            const next = if (i == 0) word else row_width + space + word;
            if (i > 0 and width != null and next > width.?) {
                widest = @max(widest, row_width);
                row_width = word;
                rows += 1;
            } else {
                row_width = next;
            }
        }
        return .{ .w = @max(widest, row_width), .h = rows * 10 };
    }
};

test "a text that shrinks stops at its longest word (flexbox 4.5)" {
    for ([_]f32{ 100, 70 }, [_]f32{ 50, 40 }, [_]f32{ 30, 30 }) |container, width, height| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(container, 50, .{}));
        _ = try append(&tape, .text, root, .{ .flex = .initial });
        _ = try append(&tape, .box, root, fixed(50, 10));

        const words: Words = .{ .widths = &.{ 30, 40, 20 } };
        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, words, Words.size);

        // The text is 100 wide on one row. It gives up what the row lacks,
        // down to its longest word, and wraps at the width it gets.
        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = container, .h = 50 },
            .{ .x = 0, .y = 0, .w = width, .h = height },
            .{ .x = width, .y = 0, .w = 50, .h = 10 },
        }, tape);
    }
}

test "an item that shrinks keeps the least width its own size declares" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 100 } });
    _ = try append(&tape, .text, root, .{ .width = .{ .fit = .{ .min = 60 } } });
    // A margin gives the box a record, and so sends the row through flexbox.
    _ = try append(&tape, .box, root, .{ .width = .{ .fixed = 70 }, .height = .{ .fixed = 10 }, .margin = .{ .left = .{ .fixed = 5 } } });

    // The text is 100 wide and its longest word 40.
    _ = try runWords(&tape, &.{ 40, 20, 20 });

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 20 },
        .{ .x = 0, .y = 0, .w = 60, .h = 20 },
        .{ .x = 65, .y = 0, .w = 70, .h = 10 },
    }, tape);
}

test "an item that holds a paragraph, or is a text of a set width, shrinks no further than its longest word (css-flexbox-1 §4.5)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, flexRow(60, 50, .{}));
    // A block whose paragraph fills it: 100 wide on one row.
    const holder = try append(&tape, .box, root, .{ .display = .block, .flex = .initial });
    _ = try append(&tape, .text, holder, .{ .width = .fill });
    // A text with a width of its own, which a basis of zero passes over.
    _ = try append(&tape, .text, root, .{ .width = .{ .fixed = 90 }, .flex = .{ .basis = .{ .fixed = 0 } } });

    const words: Words = .{ .widths = &.{ 30, 40, 20 } };
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, words, Words.size);

    // Each stops at the longest word, 40, and wraps onto three rows.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 60, .h = 50 },
        .{ .x = 0, .y = 0, .w = 40, .h = 30 },
        .{ .x = 0, .y = 0, .w = 40, .h = 30 },
        .{ .x = 40, .y = 0, .w = 40, .h = 30 },
    }, tape);
}

/// `Words` that count how often layout asks a leaf for its least width.
const CountedWords = struct {
    words: Words,
    asked: *u32,

    fn size(counted: CountedWords, node: Tape.Node, width: ?f32) Allocator.Error!geometry.Size {
        if (width == 0) counted.asked.* += 1;
        return counted.words.size(node, width);
    }
};

/// Lays `tape` out with `words` in its texts, once as declared and once with
/// a record for every box, expects the same rectangles of both, and returns
/// how often the one that asked more asked for a least width.
fn runWords(tape: *Tape, words: []const f32) !u32 {
    const gpa = std.testing.allocator;
    const space: Space = .{ .width = 800, .height = 600 };
    var asked: u32 = 0;
    _ = try run(Allocator.Error, tape, space, CountedWords{ .words = .{ .widths = words }, .asked = &asked }, CountedWords.size);

    var forced: Tape = .{ .nodes = try tape.nodes.clone(gpa) };
    defer forced.deinit(gpa);
    for (tape.rare_layouts.items) |*flexbox| try forced.appendRareLayout(gpa, flexbox.*, tape.lengthsOf(flexbox));
    for (0..forced.nodes.len) |i| {
        // A text that fits shrinks only while it has no record.
        if (forced.nodes.items(.kind)[i] == .text) continue;
        for (tape.rare_layouts.items) |flexbox| {
            if (flexbox.node == i) break;
        } else try forced.appendRareLayout(gpa, .{ .node = @intCast(i) }, null);
    }
    var forced_asked: u32 = 0;
    _ = try run(Allocator.Error, &forced, space, CountedWords{ .words = .{ .widths = words }, .asked = &forced_asked }, CountedWords.size);
    try std.testing.expectEqualSlices(geometry.Rect, tape.nodes.items(.rect), forced.nodes.items(.rect));
    return @max(asked, forced_asked);
}

test "a growing column in a row is as narrow as the widest child of a row that wraps in it (css-flexbox-1 §4.5, §9.9.1)" {
    for ([_]f32{ 300, 100 }, [_]f32{ 300, 130 }) |room, width| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = room } });
        const column = try append(&tape, .box, root, .{ .width = .fill });
        const row = try append(&tape, .box, column, .{ .direction = .row, .wrap = .wrap, .gap = 8, .line_gap = 8 });
        for (0..3) |_| _ = try append(&tape, .box, row, fixed(130, 20));
        _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });
        try std.testing.expectEqual(width, tape.nodes.items(.rect)[1].w);
        try std.testing.expectEqual(width, tape.nodes.items(.rect)[2].w);
        try std.testing.expectEqual(@as(f32, if (room == 300) 48 else 76), tape.nodes.items(.rect)[1].h);
    }
}

test "growing columns of a row share it by weight down to their longest words (css-flexbox-1 §4.5, §9.7)" {
    // Each text is 100 wide on one row, and its longest word 40.
    const words = &.{ 30, 40, 20 };
    for ([_]struct { room: f32, weights: [2]f32, held: [2]f32, is_asked: bool }{
        // Each has its content, and no least width is asked for.
        .{ .room = 200, .weights = .{ 1, 1 }, .held = .{ 100, 100 }, .is_asked = false },
        .{ .room = 300, .weights = .{ 1, 1 }, .held = .{ 150, 150 }, .is_asked = false },
        // One has less than its content.
        .{ .room = 200, .weights = .{ 1, 3 }, .held = .{ 50, 150 }, .is_asked = true },
        // Its longest word is wider than its share.
        .{ .room = 200, .weights = .{ 1, 9 }, .held = .{ 40, 160 }, .is_asked = true },
        // It leaves the other less than that one's content.
        .{ .room = 130, .weights = .{ 1, 5 }, .held = .{ 40, 90 }, .is_asked = true },
        .{ .room = 70, .weights = .{ 1, 1 }, .held = .{ 40, 40 }, .is_asked = true },
    }) |case| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = case.room } });
        for (case.weights) |weight| {
            const column = try append(&tape, .box, root, .{ .width = .{ .grow = weight } });
            _ = try append(&tape, .text, column, .{});
        }
        try std.testing.expectEqual(case.is_asked, try runWords(&tape, words) > 0);
        const rects = tape.nodes.items(.rect);
        try std.testing.expectEqual(case.held, [2]f32{ rects[1].w, rects[3].w });
        try std.testing.expectEqual(case.held[0], rects[3].x);
    }
}

test "a growing column takes what a text that shrinks beside it leaves, down to its longest word (css-flexbox-1 §9.7)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 120 }, .gap = 10 });
    const column = try append(&tape, .box, root, .{ .width = .fill });
    _ = try append(&tape, .text, column, .{});
    _ = try append(&tape, .text, root, .{});
    _ = try runWords(&tape, &.{ 30, 40, 20 });
    // The text gives up what the column's longest word and the gap lack.
    try expectRects(&.{
        .{ .w = 120, .h = 30 },
        .{ .w = 40, .h = 30 },
        .{ .w = 40, .h = 30 },
        .{ .x = 50, .w = 70, .h = 20 },
    }, tape);
}

test "a growing child of a row keeps the minimum it declares, and one that scrolls keeps its padding alone (css-flexbox-1 §4.5)" {
    for ([_]style.Box{
        .{ .width = .fill, .min_width = .{ .fixed = 90 } },
        .{ .width = .fill, .min_width = .zero },
        .{ .width = .fill, .scroll = .vertical, .padding = .all(4) },
        .{ .width = .fill, .scroll = .horizontal, .padding = .all(4) },
        .{ .width = .fill, .max_width = .{ .percent = 0.5 } },
    }, [_]f32{ 90, 0, 8, 8, 30 }) |declared, width| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 60 } });
        const column = try append(&tape, .box, root, declared);
        _ = try append(&tape, .box, column, fixed(40, 10));
        _ = try append(&tape, .box, root, fixed(60, 10));
        _ = try runAsFlexbox(&tape, .{ .width = 800, .height = 600 });
        try std.testing.expectEqual(width, tape.nodes.items(.rect)[1].w);
        try std.testing.expectEqual(width, tape.nodes.items(.rect)[3].x);
    }
}

test "a row that wraps breaks its lines by the least widths of its growing children (css-flexbox-1 §9.3)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 100 }, .wrap = .wrap });
    for (0..3) |_| {
        const column = try append(&tape, .box, root, .{ .width = .fill });
        _ = try append(&tape, .text, column, .{});
    }
    _ = try runWords(&tape, &.{ 30, 40, 20 });
    const rects = tape.nodes.items(.rect);
    // Each is 100 wide on one row and 40 at the least, so two share a line.
    try std.testing.expectEqual(geometry.Rect{ .w = 50, .h = 30 }, rects[1]);
    try std.testing.expectEqual(geometry.Rect{ .x = 50, .w = 50, .h = 30 }, rects[3]);
    try std.testing.expectEqual(geometry.Rect{ .y = 30, .w = 100, .h = 10 }, rects[5]);
}

/// A view that declares a row that wraps, with margins, an order and an
/// auto margin, through `Ui`.
const Wrapping = struct {
    pub const Props = struct {};

    pub fn render(_: *Wrapping, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .wrap = .wrap, .gap = 10, .line_gap = 4, .padding = .all(5) });
        defer ui.close(root);
        for (0..3) |i| {
            const order: i32 = if (i == 0) 1 else 0;
            ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 20 }, .order = order, .margin = .{ .top = .{ .fixed = 2 } }, .background = .rgb(0x101010) }));
        }
        ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .margin = .{ .left = .auto }, .background = .rgb(0x202020) }));
    }
};

test "a body's flexbox fields reach layout, and a warm frame allocates nothing" {
    const TestWindow = @import("testing.zig").Window;
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), std.testing.io, Wrapping, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(std.testing.allocator);
    defer std.testing.allocator.free(records);
    var rects: [4]geometry.Rect = undefined;
    for (records, &rects) |record, *rect| rect.* = record.rect;
    // The content box is 190 wide. The first child declared goes last,
    // after the small one, so the first line holds the second and third,
    // and the small one's auto margin takes the free space of the second
    // line ahead of the first. Records follow the order too.
    try std.testing.expectEqualSlices(geometry.Rect, &.{
        .{ .x = 5, .y = 7, .w = 80, .h = 20 },
        .{ .x = 95, .y = 7, .w = 80, .h = 20 },
        .{ .x = 75, .y = 31, .w = 30, .h = 10 },
        .{ .x = 115, .y = 33, .w = 80, .h = 20 },
    }, &rects);

    const before = failing;
    window.invalidate();
    try window.frame();
    try std.testing.expectEqual(before.allocations, failing.allocations);
    try std.testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

test "a child that declares its least height stretches to a line smaller than its content" {
    for ([_]style.Length{ .auto, .zero }, [_]f32{ 40, 20 }) |minimum, height| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, flexRow(100, 20, .{ .align_cross = .stretch }));
        const child = try append(&tape, .box, root, .{ .min_height = minimum });
        _ = try append(&tape, .box, child, fixed(10, 40));

        _ = try runBothWays(&tape, .{ .width = 800, .height = 600 });

        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 100, .h = 20 },
            .{ .x = 0, .y = 0, .w = 10, .h = height },
            .{ .x = 0, .y = 0, .w = 10, .h = 40 },
        }, tape);
    }
}

/// Appends an element as `append` does, with what it declares of CSS grid.
fn appendGridded(tape: *Tape, kind: Tape.Kind, parent: ?Tape.Node, box: style.Box) !Tape.Node {
    const node = try append(tape, kind, parent, box);
    if (box.isGrid()) try tape.appendGrid(std.testing.allocator, .init(@backingInt(node), box));
    return node;
}

test "a grid container places and sizes its children by CSS grid" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{ .{ .track = .fixed(100) }, .{ .track = .fr(1) } }, .column_gap = .{ .fixed = 10 } };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .grid = &template });
    // A fixed size is not stretched, and an auto one is.
    _ = try appendGridded(&tape, .box, root, fixed(50, 20));
    const fill = try appendGridded(&tape, .box, root, .{ .padding = .all(5) });
    _ = try appendGridded(&tape, .box, fill, fixed(40, 30));
    _ = try appendGridded(&tape, .box, root, .{ .grid_column = &.lines(1, 3), .height = .{ .fixed = 10 } });

    const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    try std.testing.expectEqual(geometry.Size{ .w = 300, .h = 50 }, size);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 50 },
        .{ .x = 0, .y = 0, .w = 50, .h = 20 },
        .{ .x = 110, .y = 0, .w = 190, .h = 40 },
        .{ .x = 115, .y = 5, .w = 40, .h = 30 },
        .{ .x = 0, .y = 40, .w = 300, .h = 10 },
    }, tape);
}

test "a grid laid out again on the same tape allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{
        .columns = &.{.{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .track = .minmax(.{ .fixed = 60 }, .{ .fr = 1 }) }} } }},
        .is_dense = true,
        .row_gap = .{ .fixed = 4 },
    };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .grid = &template });
    for (0..12) |index| {
        const box: style.Box = if (index % 5 == 0) .{ .grid_column = &.span(2), .padding = .all(2) } else .{ .padding = .all(2) };
        const item = try appendGridded(&tape, .box, root, box);
        _ = try appendGridded(&tape, .box, item, fixed(@floatFromInt(10 + index * 3), 20));
    }
    // The tape's grids take the allocator they were declared with.
    tape.layout_scratch.?.gpa = failing.allocator();
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    const before = failing;
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    try std.testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    try std.testing.expectEqual(before.deallocations, failing.deallocations);
    // The lists a grid kept go with the tape, which frees them with the
    // allocator that grew them, the failing one.
}

test "a subgrid's children line up with the rows of the grid it is in" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{ .{ .track = .fixed(100) }, .{ .track = .fixed(100) } }, .rows = &.{ .{ .track = .auto }, .{ .track = .auto } } };
    const card: css_grid.Template = .{};
    const root = try appendGridded(&tape, .box, null, .{ .grid = &template });
    for ([_][2]f32{ .{ 60, 20 }, .{ 20, 100 } }) |heights| {
        const node = try appendGridded(&tape, .box, root, .{ .grid = &card, .subgrid = .{ .rows = true }, .grid_row = &.span(2) });
        for (heights) |height| _ = try appendGridded(&tape, .box, node, .{ .height = .{ .fixed = height } });
    }
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    // The first row is as high as the taller header, the second as the
    // taller body, and each fixed height keeps its own.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 160 },
        .{ .x = 0, .y = 0, .w = 100, .h = 160 },
        .{ .x = 0, .y = 0, .w = 100, .h = 60 },
        .{ .x = 0, .y = 60, .w = 100, .h = 20 },
        .{ .x = 100, .y = 0, .w = 100, .h = 160 },
        .{ .x = 100, .y = 0, .w = 100, .h = 20 },
        .{ .x = 100, .y = 60, .w = 100, .h = 100 },
    }, tape);
}

test "a grid that containment gives a formatting context of its own takes no tracks of the grid it is in (css-grid-2 §9)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{.{ .track = .fixed(100) }}, .rows = &.{ .{ .track = .fixed(30) }, .{ .track = .fixed(40) } } };
    const card: css_grid.Template = .{ .align_content = .start };
    for ([_]Tape.RareLayout.Contain{ .none, .{ .layout = true }, .{ .paint = true }, .{ .context = true } }, [_]f32{ 30, 0, 0, 0 }) |contain, second| {
        tape.deinit(std.testing.allocator);
        tape = .empty;
        const root = try appendGridded(&tape, .box, null, .{ .grid = &template });
        const node = try appendGridded(&tape, .box, root, .{ .grid = &card, .subgrid = .{ .rows = true }, .grid_row = &.span(2), .flex = .initial });
        tape.rare_layouts.items[tape.rare_layouts.items.len - 1].contain = contain;
        _ = try appendGridded(&tape, .box, node, .{});
        const item = try appendGridded(&tape, .box, node, .{});
        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
        try std.testing.expectEqual(second, tape.nodes.items(.rect)[@backingInt(item)].y);
    }
}

test "a grid item with an aspect ratio is as high as its width gives it" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{ .{ .track = .fixed(120) }, .{ .track = .fixed(80) } }, .align_items = .start };
    const root = try appendGridded(&tape, .box, null, .{ .grid = &template });
    _ = try appendGridded(&tape, .box, root, .{ .aspect_ratio = 2 });
    _ = try appendGridded(&tape, .box, root, .{ .height = .{ .fixed = 30 } });
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 200, .h = 60 },
        .{ .x = 0, .y = 0, .w = 120, .h = 60 },
        .{ .x = 120, .y = 0, .w = 80, .h = 30 },
    }, tape);
}

test "a grid item whose height is a share of its own row is as high as its aspect ratio makes the width of its column (css-grid-2 §11.5)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{};
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 100 }, .grid = &template });
    _ = try appendGridded(&tape, .box, root, .{ .height = .{ .percent = 1 }, .aspect_ratio = 2 });

    for (0..2) |_| {
        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
        try expectRects(&.{ .{ .w = 100, .h = 50 }, .{ .w = 100, .h = 50 } }, tape);
    }
}

test "a grid sizes its columns again once its rows give an item a height its width depends on (css-grid-2 §12.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{ .{ .track = .auto }, .{ .track = .auto } } };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .grid = &template });
    _ = try appendGridded(&tape, .box, root, .{ .height = .{ .percent = 1 }, .aspect_ratio = 1, .justify_self = .start });
    _ = try appendGridded(&tape, .box, root, .{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } });
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    // The second item makes the row 100 high, which the first takes and
    // turns into a width of 100 by its ratio. The columns are then 100
    // and 50, and each takes half of the 150 left.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 175, .y = 0, .w = 50, .h = 100 },
    }, tape);

    // An item of a subgrid does the same to the columns of the grid that
    // the subgrid is in.
    tape.deinit(std.testing.allocator);
    tape = .empty;
    const around = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .grid = &template });
    const card = try appendGridded(&tape, .box, around, .{ .grid = &.{}, .subgrid = .{ .rows = true } });
    _ = try appendGridded(&tape, .box, card, .{ .height = .{ .percent = 1 }, .aspect_ratio = 1, .justify_self = .start });
    _ = try appendGridded(&tape, .box, around, .{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 100 } });
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 0, .y = 0, .w = 175, .h = 100 },
        .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .{ .x = 175, .y = 0, .w = 50, .h = 100 },
    }, tape);
}

test "a box in a grid item takes its width from the height the rows give the item (css-grid-2 §12.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .justify_items = .center };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .grid = &template });
    const item = try appendGridded(&tape, .box, root, .{ .height = .{ .percent = 1 } });
    _ = try appendGridded(&tape, .box, item, .{ .height = .{ .percent = 1 }, .aspect_ratio = 1 });
    // A second layout of the same tape starts from nothing the first kept.
    for (0..2) |_| {
        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
        try expectRects(&.{
            .{ .x = 0, .y = 0, .w = 100, .h = 40 },
            .{ .x = 30, .y = 0, .w = 40, .h = 40 },
            .{ .x = 30, .y = 0, .w = 40, .h = 40 },
        }, tape);
    }
}

test "a grid lays its items out inside its border and its padding" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{ .{ .track = .fixed(50) }, .{ .track = .fixed(30) } }, .rows = &.{.{ .track = .fixed(20) }} };
    const root = try appendGridded(&tape, .box, null, .{ .grid = &template, .padding = .all(6), .border = .{ .widths = .all(4) } });
    _ = try appendGridded(&tape, .box, root, .{ .border = .{ .widths = .all(2) } });
    _ = try appendGridded(&tape, .box, root, .{ .width = .{ .fixed = 20 }, .padding = .all(1), .border = .{ .widths = .all(2) }, .box_sizing = .content_box, .justify_self = .start });
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    // The tracks start inside the border and the padding. The second item's
    // width is of its content box, so its border box is 6 wider.
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 100, .h = 40 },
        .{ .x = 10, .y = 10, .w = 50, .h = 20 },
        .{ .x = 60, .y = 10, .w = 26, .h = 20 },
    }, tape);
}

test "a grid item with an aspect ratio starts in its area under normal, and stretch overrides it (css-grid-2 §6.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{.{ .track = .fixed(200) }}, .auto_rows = &.{.fixed(80)} };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 200 }, .grid = &template });
    const normal = try appendGridded(&tape, .box, root, .{ .height = .{ .fixed = 40 }, .aspect_ratio = 2 });
    const filled = try appendGridded(&tape, .box, root, .{ .aspect_ratio = 2, .align_self = .stretch });
    const both = try appendGridded(&tape, .box, root, .{ .aspect_ratio = 2, .align_self = .stretch, .justify_self = .stretch });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual(geometry.Rect{ .w = 80, .h = 40 }, rects[@backingInt(normal)]);
    try std.testing.expectEqual(geometry.Rect{ .y = 80, .w = 160, .h = 80 }, rects[@backingInt(filled)]);
    try std.testing.expectEqual(geometry.Rect{ .y = 160, .w = 200, .h = 80 }, rects[@backingInt(both)]);
}

test "an automatic repeat counts tracks in the limits of a grid whose size is its content, those of its aspect ratio among them (css-grid-2 §7.2.3.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try appendGridded(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const template: css_grid.Template = .{ .columns = &.{.{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .track = .fixed(50) }} } }} };
    const least = try appendGridded(&tape, .box, root, .{ .float = .left, .min_width = .{ .fixed = 120 }, .grid = &template });
    const ratio = try appendGridded(&tape, .box, root, .{ .float = .left, .min_height = .{ .fixed = 60 }, .aspect_ratio = 1, .grid = &template });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual(150, rects[@backingInt(least)].w);
    // The first float has no height, so the second stands under it.
    try std.testing.expectEqual(geometry.Rect{ .w = 100, .h = 100 }, rects[@backingInt(ratio)]);
}

test "an automatic repeat counts tracks in a limit that is a share of the block around it, of what that block fills, or of the room (css-grid-2 §7.2.3.2)" {
    const template: css_grid.Template = .{ .columns = &.{.{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .track = .fixed(50) }} } }} };
    const grid: style.Box = .{ .float = .left, .min_width = .{ .percent = 0.6 }, .grid = &template };
    const around: [2][]const style.Box = .{
        &.{ .{ .display = .block, .width = .{ .fixed = 200 } }, .{ .display = .block, .padding = .{ .left = 20 }, .margin = .{ .right = .{ .fixed = 10 } } } },
        &.{},
    };
    for (around) |boxes| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        var parent: ?Tape.Node = null;
        for (boxes) |box| parent = try appendGridded(&tape, .box, parent, box);
        const node = try appendGridded(&tape, .box, parent, grid);
        for (0..2) |_| {
            _ = try run(Allocator.Error, &tape, .{ .width = 170, .height = 600 }, {}, noLeaf);
            // 60% of 170 holds two tracks and a part of a third.
            try std.testing.expectEqual(150, tape.nodes.items(.rect)[@backingInt(node)].w);
        }
    }
}

test "a grid item's fit-content(L) takes its own limit, and a share of its padding is of its area (css-sizing-3 §3.2, css-grid-2 §5.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{ .{ .track = .fixed(100) }, .{ .track = .fixed(200) } }, .justify_items = .start, .align_items = .start };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .grid = &template });
    // Boxes 40 and 30 wide that wrap: 40 at the least and 70 at the most,
    // in an area 100 wide that a limit of 60 cuts to 60.
    const limited = try appendGridded(&tape, .box, root, .{ .direction = .row, .wrap = .wrap, .width = .{ .fit_content = .{ .px = 60 } } });
    _ = try appendGridded(&tape, .box, limited, fixed(40, 10));
    _ = try appendGridded(&tape, .box, limited, fixed(30, 10));
    // 10% of its area's 200 on the left, not of the grid's 300.
    const padded = try appendGridded(&tape, .box, root, .{ .lengths = &.{ .padding = .{ .left = 0.1 } } });
    _ = try appendGridded(&tape, .box, padded, fixed(20, 10));

    for (0..2) |_| _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 20 },
        .{ .x = 0, .y = 0, .w = 60, .h = 20 },
        .{ .x = 0, .y = 0, .w = 40, .h = 10 },
        .{ .x = 0, .y = 10, .w = 30, .h = 10 },
        .{ .x = 100, .y = 0, .w = 40, .h = 10 },
        .{ .x = 120, .y = 0, .w = 20, .h = 10 },
    }, tape);
}

test "a grid item of a set size takes its percent padding beside it, and is placed by both (css-grid-2 §6.2, CSS 2.2 §8.4)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{ .{ .track = .fixed(100) }, .{ .track = .fixed(200) } }, .justify_items = .center, .align_items = .start };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 300 }, .grid = &template });
    // A tenth of an area 100 and of one 200 wide, on each side.
    const lengths: style.Lengths = .{ .padding = .all(0.1) };
    _ = try appendGridded(&tape, .box, root, .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 }, .box_sizing = .content_box, .lengths = &lengths });
    _ = try appendGridded(&tape, .box, root, .{ .width = .{ .percent = 0.25 }, .height = .{ .fixed = 10 }, .box_sizing = .content_box, .lengths = &lengths });
    // A border box holds its padding and is no less than that.
    _ = try appendGridded(&tape, .box, root, .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 }, .lengths = &lengths });
    const padded = try appendGridded(&tape, .box, root, .{ .lengths = &lengths });
    _ = try appendGridded(&tape, .box, padded, fixed(20, 10));

    for (0..2) |_| _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 300, .h = 100 },
        .{ .x = 20, .y = 0, .w = 60, .h = 30 },
        .{ .x = 155, .y = 0, .w = 90, .h = 50 },
        .{ .x = 30, .y = 50, .w = 40, .h = 20 },
        .{ .x = 170, .y = 50, .w = 60, .h = 50 },
        .{ .x = 190, .y = 70, .w = 20, .h = 10 },
    }, tape);
}

test "a column that wraps is as wide as its lines, which break at its greatest height (css-flexbox-1 §9.3, §9.9.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .direction = .row });
    const column = try append(&tape, .box, root, .{ .wrap = .wrap, .max_height = .{ .fixed = 50 } });
    for (0..3) |_| _ = try append(&tape, .box, column, fixed(30, 20));
    // A box that fits its content is no wider than the room, and its boxes
    // 40 and 30 wide wrap in it.
    const narrow = try append(&tape, .box, root, .{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 60 }, .wrap = .wrap });
    const fits = try append(&tape, .box, narrow, .{ .direction = .row, .wrap = .wrap });
    _ = try append(&tape, .box, fits, fixed(40, 10));
    _ = try append(&tape, .box, fits, fixed(30, 10));

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 110, .h = 60 },
        .{ .x = 0, .y = 0, .w = 60, .h = 40 },
        .{ .x = 0, .y = 0, .w = 30, .h = 20 },
        .{ .x = 0, .y = 20, .w = 30, .h = 20 },
        .{ .x = 30, .y = 0, .w = 30, .h = 20 },
        .{ .x = 60, .y = 0, .w = 50, .h = 60 },
        .{ .x = 60, .y = 0, .w = 50, .h = 20 },
        .{ .x = 60, .y = 0, .w = 40, .h = 10 },
        .{ .x = 60, .y = 10, .w = 30, .h = 10 },
    }, tape);
}

test "a basis that is a length is what an item that flexes no way adds to its container's content (css-flexbox-1 §9.9.1)" {
    const cases = [_]struct { style.Flex, f32 }{
        .{ .{ .basis = .{ .fixed = 80 } }, 80 },
        .{ .{ .basis = .{ .fixed = 80 }, .shrink = 1 }, 30 },
        .{ .{ .basis = .{ .fixed = 10 }, .grow = 1 }, 30 },
        .{ .{ .basis = .{ .fixed = 10 } }, 30 },
    };
    for (cases) |case| {
        const flex, const expected = case;
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .direction = .row });
        const item = try append(&tape, .box, root, .{ .flex = flex });
        _ = try append(&tape, .box, item, fixed(30, 10));

        const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

        try std.testing.expectEqual(geometry.Size{ .w = expected, .h = 10 }, size);
    }
}

test "a column is as tall as the content of an item whose basis is that, whatever height the item declares (css-flexbox-1 §9.2, §9.3)" {
    for ([_]style.Basis{ .content, .min_content, .auto }, [_]f32{ 50, 50, 10 }) |basis, expected| {
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{});
        const item = try append(&tape, .box, root, .{ .height = .{ .fixed = 10 }, .flex = .{ .shrink = 1, .basis = basis } });
        _ = try append(&tape, .box, item, fixed(30, 50));

        const size = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

        try std.testing.expectEqual(geometry.Size{ .w = 30, .h = expected }, size);
        try std.testing.expectEqual(expected, tape.nodes.items(.rect)[1].h);
    }
}

test "a grid counts its padding once in its min-content width, and no item is smaller than its own padding (css-sizing-3 §5.1, css-grid-2 §6.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{.{ .track = .fixed(20) }}, .rows = &.{.{ .track = .fixed(20) }} };
    const root = try appendGridded(&tape, .box, null, .{ .width = .min_content, .padding = .all(10), .grid = &template });
    _ = try appendGridded(&tape, .box, root, .{ .padding = .all(15) });

    for (0..2) |_| _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{ .{ .x = 0, .y = 0, .w = 40, .h = 40 }, .{ .x = 10, .y = 10, .w = 30, .h = 30 } }, tape);
}

test "a share of a height that nothing makes definite is auto as a basis and nothing as a gap, and a basis no flex changes is definite (css-flexbox-1 §7.2.3, §9.8, css-align-3 §8.1)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .gap_percent = 0.5 });
    const share = try append(&tape, .box, root, .{ .flex = .{ .basis = .{ .percent = 0.5 } } });
    _ = try append(&tape, .box, share, fixed(10, 20));
    const rigid = try append(&tape, .box, root, .{ .flex = .{ .basis = .{ .fixed = 40 } } });
    _ = try append(&tape, .box, rigid, .{ .width = .{ .fixed = 10 }, .height = .{ .percent = 0.5 } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 10, .h = 60 },
        .{ .x = 0, .y = 0, .w = 10, .h = 20 },
        .{ .x = 0, .y = 0, .w = 10, .h = 20 },
        .{ .x = 0, .y = 20, .w = 10, .h = 40 },
        .{ .x = 0, .y = 20, .w = 10, .h = 20 },
    }, tape);
}

test "an item that fills its line is as small as the line, but no smaller than its padding (css-flexbox-1 §9.4)" {
    const cases = [_]struct { style.AlignCross, geometry.Edges, f32 }{
        .{ .stretch, .{}, 50 },
        .{ .fill, .{}, 20 },
        .{ .fill, .all(15), 30 },
    };
    for (cases) |case| {
        const alignment, const padding, const expected = case;
        for ([_]style.Direction{ .row, .column }) |direction| {
            var tape: Tape = .empty;
            defer tape.deinit(std.testing.allocator);
            const root = try append(&tape, .box, null, boxOf(20, 20, .{ .direction = direction, .align_cross = alignment }));
            const item = try append(&tape, .box, root, .{ .padding = padding });
            _ = try append(&tape, .box, item, if (direction == .row) fixed(10, 50) else fixed(50, 10));

            _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

            const rect = tape.nodes.items(.rect)[@backingInt(item)];
            try std.testing.expectEqual(expected, if (direction == .row) rect.h else rect.w);
        }
    }
}

test "a limit of content holds a width at min-content and one that fills its line (css-sizing-3 §5.1, css-flexbox-1 §9.4)" {
    const cases = [_]struct { style.Sizing, style.Box, f32 }{
        .{ .min_content, .{ .min_width = .max_content }, 70 },
        .{ .min_content, .{ .max_width = .min_content }, 40 },
        .{ .{ .fixed = 200 }, .{ .max_width = .min_content }, 40 },
        .{ .{ .fixed = 200 }, .{ .max_width = .max_content }, 70 },
        .{ .{ .fixed = 20 }, .{ .min_width = .min_content }, 40 },
    };
    for (cases) |case| {
        const width, const limits, const expected = case;
        var tape: Tape = .empty;
        defer tape.deinit(std.testing.allocator);
        const root = try append(&tape, .box, null, .{ .width = width, .align_cross = .fill });
        // Boxes 40 and 30 wide that wrap: 40 at the least and 70 at the most.
        var box = limits;
        box.direction = .row;
        box.wrap = .wrap;
        const item = try append(&tape, .box, root, box);
        _ = try append(&tape, .box, item, fixed(40, 10));
        _ = try append(&tape, .box, item, fixed(30, 10));

        _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

        try std.testing.expectEqual(expected, tape.nodes.items(.rect)[@backingInt(item)].w);
    }
}

test "fit-content shrinks at the root and across a column, and a maximum of content caps a growing flex item (css-sizing-3 §3.2, css-flexbox-1 §9.7)" {
    const wide: style.Sizing = .{ .fit_content = .{ .percent = 0.5 } };
    for ([_]style.Sizing{ .fit_content_stretch, wide }, [_]f32{ 150, 80 }) |size, expected| {
        // Boxes 40, 60 and 80 wide that wrap: 80 at the least and 180 at
        // the most, in a space 150 wide.
        var root: Tape = .empty;
        defer root.deinit(std.testing.allocator);
        const top = try append(&root, .box, null, .{ .direction = .row, .wrap = .wrap, .width = size, .min_height = .zero });
        for ([_]f32{ 40, 60, 80 }) |w| _ = try append(&root, .box, top, fixed(w, 10));
        const measured = try run(Allocator.Error, &root, .{ .width = 150, .height = 600 }, {}, noLeaf);
        try std.testing.expectEqual(expected, measured.w);

        // The same as the item of a column 150 wide.
        var column: Tape = .empty;
        defer column.deinit(std.testing.allocator);
        const parent = try append(&column, .box, null, .{ .width = .{ .fixed = 150 }, .min_height = .zero });
        const item = try append(&column, .box, parent, .{ .direction = .row, .wrap = .wrap, .width = size, .min_height = .zero });
        for ([_]f32{ 40, 60, 80 }) |w| _ = try append(&column, .box, item, fixed(w, 10));
        _ = try run(Allocator.Error, &column, .{ .width = 800, .height = 600 }, {}, noLeaf);
        try std.testing.expectEqual(expected, column.nodes.items(.rect)[1].w);
    }

    // An item that grows stops at its max-content width, 50, and its
    // sibling takes the rest.
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const row = try append(&tape, .box, null, flexRow(300, 20, .{}));
    const capped = try append(&tape, .box, row, .{ .flex = .{ .grow = 1 }, .max_width = .max_content });
    _ = try append(&tape, .box, capped, fixed(50, 10));
    _ = try append(&tape, .box, row, .{ .flex = .{ .grow = 1 }, .min_width = .zero });
    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);
    try std.testing.expectEqual(50, tape.nodes.items(.rect)[1].w);
    try std.testing.expectEqual(geometry.Rect{ .x = 50, .y = 0, .w = 250, .h = 0 }, tape.nodes.items(.rect)[3]);
}

const KeptShare = struct {
    clicks: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *KeptShare, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const padded = ui.open(.{ .id = .named("padded"), .lengths = &.{ .padding = .all(0.1) }, .clickable = true, .background = .rgb(0x336699) });
        defer ui.close(padded);
        if (ui.wasClicked(padded)) self.clicks += 1;
        ui.close(ui.open(.{ .id = .named("inside"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } }));
    }
};

test "a tape with a share of padding whose body declares what it declared is kept, and lays out nothing" {
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(std.testing.allocator, std.testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(KeptShare, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    const at: geometry.Point = .{ .x = 30, .y = 30 };
    try driver.act(&.{.{ .pointer_move = at }});
    const undrawn = driver.window.undrawn_frames;
    try driver.act(&.{
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    // The click ran the body, which declared what it declared, and the tape
    // it kept, with its shares, is the one laid out before.
    try std.testing.expect(driver.window.undrawn_frames > undrawn);
    try std.testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try std.testing.expectEqual(geometry.Rect{ .w = 60, .h = 60 }, (try driver.find(.{ .id = .named("padded") })).rect);
    try std.testing.expectEqual(geometry.Rect{ .x = 20, .y = 20, .w = 20, .h = 20 }, (try driver.find(.{ .id = .named("inside") })).rect);
}

test "a table that is a flex item is no smaller than its columns, and one of fixed layout fills a box that fits it (css-flexbox-1 §4.5, CSS 2.2 §17.5.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const root = try append(&tape, .box, null, .{ .display = .block, .width = .{ .fixed = 300 } });
    const flex = try append(&tape, .box, root, .{ .direction = .row, .width = .{ .fixed = 100 } });
    const table = try append(&tape, .box, flex, .{ .display = .table, .width = .{ .fixed = 200 }, .min_width = .zero, .flex = .{ .shrink = 1 } });
    const row = try append(&tape, .box, table, .{ .display = .table_row });
    const cell = try append(&tape, .box, row, .{ .display = .table_cell });
    _ = try append(&tape, .box, cell, fixed(150, 10));
    const holder = try append(&tape, .box, root, .{ .display = .block, .float = .left });
    const share = try append(&tape, .box, holder, .{ .display = .table, .table_layout = .fixed, .width = .{ .percent = 1 } });
    const share_row = try append(&tape, .box, share, .{ .display = .table_row });
    const share_cell = try append(&tape, .box, share_row, .{ .display = .table_cell });
    _ = try append(&tape, .box, share_cell, fixed(50, 10));
    const bare_holder = try append(&tape, .box, root, .{ .display = .block, .float = .left });
    const bare = try append(&tape, .box, bare_holder, .{ .display = .table, .table_layout = .fixed, .width = .{ .percent = 1 }, .height = .{ .fixed = 20 } });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    const rects = tape.nodes.items(.rect);
    try std.testing.expectEqual(150, rects[@backingInt(table)].w);
    try std.testing.expectEqual(300, rects[@backingInt(holder)].w);
    try std.testing.expectEqual(300, rects[@backingInt(share)].w);
    // A table with nothing in it is one too.
    try std.testing.expectEqual(300, rects[@backingInt(bare_holder)].w);
    try std.testing.expectEqual(geometry.Rect{ .x = 0, .y = 20, .w = 300, .h = 20 }, rects[@backingInt(bare)]);
}

test "an automatic repeat counts one track in the min-content width of a grid whatever width it declares (css-grid-2 §7.2.3.2)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .columns = &.{.{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .track = .fixed(50) }} } }} };
    const root = try appendGridded(&tape, .box, null, .{ .direction = .row, .width = .{ .fixed = 60 } });
    const grid = try appendGridded(&tape, .box, root, .{ .width = .{ .fixed = 120 }, .flex = .{ .shrink = 1 }, .grid = &template });

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try std.testing.expectEqual(60, tape.nodes.items(.rect)[@backingInt(grid)].w);
}

test "a maximum height that cuts a grid leaves its rows as high as their content made them (css-grid-2 §12.6)" {
    var tape: Tape = .empty;
    defer tape.deinit(std.testing.allocator);
    const template: css_grid.Template = .{ .rows = &.{ .{ .track = .minmax(.{ .fixed = 10 }, .{ .fixed = 60 }) }, .{ .track = .minmax(.{ .fixed = 10 }, .{ .fixed = 60 }) } } };
    const root = try appendGridded(&tape, .box, null, .{ .width = .{ .fixed = 50 }, .max_height = .{ .fixed = 80 }, .grid = &template });
    for (0..2) |_| _ = try appendGridded(&tape, .box, root, .{});

    _ = try run(Allocator.Error, &tape, .{ .width = 800, .height = 600 }, {}, noLeaf);

    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 50, .h = 80 },
        .{ .x = 0, .y = 0, .w = 50, .h = 60 },
        .{ .x = 0, .y = 60, .w = 50, .h = 60 },
    }, tape);
}

/// Paragraphs of a font whose glyphs are 7.5 wide, in the containers that
/// place a box by the width of another.
const Halves = struct {
    pub const Props = struct {};

    fn word(ui: *Ui, comptime name: []const u8, over: style.Box, bytes: []const u8) void {
        var box = over;
        box.id = .named(name);
        const p = ui.openParagraph(box, .{});
        ui.write(bytes, .{});
        ui.closeParagraph(p);
    }

    pub fn render(_: *Halves, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .{ .fixed = 200 } });
        defer ui.close(root);
        ui.styleText(.{ .size = 15, .line_height = 16 });
        {
            const row = ui.open(.{ .direction = .row });
            defer ui.close(row);
            word(ui, "in a row", .{}, "a");
            word(ui, "after it", .{}, "abc");
        }
        {
            const column = ui.open(.{ .height = .{ .fixed = 16 }, .wrap = .wrap, .align_content = .start });
            defer ui.close(column);
            word(ui, "in a column", .{}, "a");
            word(ui, "beside it", .{}, "b");
        }
        {
            const flow = ui.open(.{ .display = .block, .height = .{ .fixed = 16 } });
            defer ui.close(flow);
            word(ui, "floating", .{ .float = .right }, "a");
            word(ui, "before it", .{ .float = .right }, "abc");
        }
        {
            const flow = ui.open(.{ .position = .relative, .display = .block, .height = .{ .fixed = 16 } });
            defer ui.close(flow);
            word(ui, "from the right", .{ .position = .absolute, .inset = &.{ .right = .{ .fixed = 0 } } }, "a");
        }
        {
            const flow = ui.open(.{ .display = .block, .height = .{ .fixed = 16 } });
            defer ui.close(flow);
            const p = ui.openParagraph(.{ .position = .relative, .float = .left }, .{});
            defer ui.closeParagraph(p);
            ui.write("abcde", .{});
            ui.close(ui.open(.{ .id = .named("in the middle"), .position = .absolute, .inset = &.{ .left = .{ .percent = 0.54 } }, .width = .{ .fixed = 5 }, .height = .{ .fixed = 5 } }));
        }
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        const inner = ui.openParagraph(.{ .display = .inline_block }, .{});
        ui.write("a", .{});
        ui.closeParagraph(inner);
        ui.close(ui.open(.{ .id = .named("on a line"), .display = .inline_block, .width = .{ .fixed = 5.5 }, .height = .{ .fixed = 5 } }));
    }
};

test "a text is as wide as its glyphs to whatever stands beside it, and no edge moves to a device pixel before (css-sizing-3 §5.1)" {
    const Harness = @import("testing.zig").Harness;
    var harness: Harness = .init(std.testing.allocator, std.testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Halves, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    // Each pair of edges rounds on its own from where the glyphs put it. A
    // width that took the next whole pixel would end each box one later.
    inline for ([_]struct { []const u8, f32, f32 }{
        .{ "in a row", 0, 8 },         .{ "after it", 8, 22 },
        .{ "in a column", 0, 8 },      .{ "beside it", 8, 7 },
        .{ "floating", 193, 7 },       .{ "before it", 170, 23 },
        .{ "from the right", 193, 7 }, .{ "in the middle", 20, 5 },
        .{ "on a line", 8, 5 },
    }) |case| {
        const name, const x, const width = case;
        const rect = (try driver.find(.{ .id = .named(name) })).rect;
        errdefer std.debug.print("{s}: {any}\n", .{ name, rect });
        try std.testing.expectEqual(x, rect.x);
        try std.testing.expectEqual(width, rect.w);
    }
}
