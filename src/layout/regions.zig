//! Lays out a tape with boxes of another writing mode than the one around
//! them (css-writing-modes-4 §7). The passes run on a copy of the tape in
//! which each element has its sides and sizes in its own flow. A box whose
//! lines run across those around it is a leaf of the copy, and what is inside
//! it lays out as a tape of its own. One whose lines run along the others lays
//! out in the copy, and is mirrored afterwards.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const geometry = @import("../geometry.zig");
const layout = @import("../layout.zig");
const css_alignment = @import("alignment.zig");
const css_flows = @import("flows.zig");
const inline_layout = @import("inline.zig");
const leaf_callback = @import("leaf_callback.zig");
const line_balance = @import("line_balance.zig");
const LineCache = @import("../text/LineCache.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const wrap = @import("../text/wrap.zig");
const Frames = css_flows.Frames;
const Size = geometry.Size;
const WritingMode = style.WritingMode;

/// How many times a region lays out again for the size that the boxes around
/// it give it, which its own size may change.
const max_rounds = 4;

/// A box of another mode than the one around it.
pub const Region = struct {
    node: u32,
    /// Its element in the copy, or for a table cell the leaf in it.
    leaf: u32,
    mode: WritingMode,
    around: WritingMode,
    is_orthogonal: bool,
    is_cell: bool,
    /// How long its lines may be where nothing else says, and the size on
    /// screen that bounds those of a region inside it.
    limit: f32 = 0,
    /// `limit` with its margins.
    reach: f32 = 0,
    room: Size = .{},
    /// What a share of its containing block along its lines is of, or null
    /// where only layout tells.
    basis: ?f32 = null,
    /// The flex basis that hides the size it declares along the direction of its
    /// container, or `auto`, and whether that size is the one along its lines.
    flex_basis: style.Basis = .auto,
    is_flexed_along: bool = false,
    /// The size of its border box in its flow that the boxes around it give
    /// it, where its content does not.
    inline_size: ?f32 = null,
    block_size: ?f32 = null,
    /// Its padding in its flow, once the shares in it are known.
    padding: ?geometry.Edges = null,
    /// Its border box in its flow and its content box in the flow around it,
    /// as it laid out last.
    size: Size = .{},
    content: Size = .{},
    /// The box of a table with captions, which stand above and below it in the
    /// rest of `size` (CSS 2.2 §17.4), and null for anything else.
    table: ?geometry.Rect = null,
    /// The least length of its border box along its lines, where what lays it
    /// out as an item asks.
    least: ?f32 = null,
    /// The largest of an item of a grid whose lines the grid cut shorter, which
    /// its rows take for its content (css-grid-2 §algo-content).
    most: ?f32 = null,
    /// Its border box in its flow before its edges moved to device pixels.
    exact: Size = .{},
    /// Where the baselines it holds lie below its top in its flow, where
    /// something aligns by them.
    baselines: ?layout.Baselines = null,
    /// How far its leaf stood from its device pixel, and how far, in its flow,
    /// the corner that its content starts from stands from its own.
    corner: LineCache.Corner = .{},
    start: geometry.Point = .{},

    fn orderLeaf(leaf: u32, region: Region) std.math.Order {
        return std.math.order(leaf, region.leaf);
    }
};

/// A subgrid of another mode than the grid it is in, whose tracks it takes, so
/// that it lays out in the flow of that.
const Subgrid = struct { node: u32, mode: WritingMode };

/// What a tape with regions lays out in.
pub const Level = struct {
    /// The mode that what is in each element stands in.
    modes: std.ArrayList(WritingMode) = .empty,
    subgrids: std.ArrayList(Subgrid) = .empty,
    regions: std.ArrayList(Region) = .empty,
    /// The copy without the insides of orthogonal regions, which element of
    /// the tape each of its elements is, and how many of its elements come
    /// before each of the tape's.
    copy: Tape = .empty,
    nodes: std.ArrayList(u32) = .empty,
    before: std.ArrayList(u32) = .empty,
    /// The region being laid out.
    part: Tape = .empty,
    part_nodes: std.ArrayList(u32) = .empty,

    pub fn deinit(level: *Level, gpa: Allocator) void {
        assert(level.copy.layout_scratch == null);
        assert(level.part.layout_scratch == null);
        level.modes.deinit(gpa);
        level.subgrids.deinit(gpa);
        level.regions.deinit(gpa);
        level.copy.deinit(gpa);
        level.nodes.deinit(gpa);
        level.before.deinit(gpa);
        level.part.deinit(gpa);
        level.part_nodes.deinit(gpa);
        level.* = undefined;
    }

    /// The mode around element `n` of `tape`, whose first stands in `around`.
    fn modeAround(level: *const Level, tape: *const Tape, n: u32, around: WritingMode) WritingMode {
        return if (n == 0) around else level.modes.items[tape.nodes.items(.parent)[n]];
    }

    /// Finds the regions of `tape`, which `frames` has the sides of, and makes
    /// the copy. Returns false where the tape lays out as it is.
    fn gather(level: *Level, gpa: Allocator, tape: *const Tape, frames: Frames, around: WritingMode) Allocator.Error!bool {
        try css_flows.readModes(gpa, &level.modes, tape, around);
        try level.joinSubgrids(gpa, tape);
        level.regions.clearRetainingCapacity();
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const modes = level.modes.items;
        const is_mixed = for (modes, 0..) |mode, n| {
            if (mode != level.modeAround(tape, @intCast(n), around)) break true;
        } else level.subgrids.items.len != 0;
        if (!is_mixed) return false;

        level.nodes.clearRetainingCapacity();
        try level.before.resize(gpa, nodes.len + 1);
        const before = level.before.items;
        var n: u32 = 0;
        // The end of what lays its regions out itself or not at all.
        var closed_end: u32 = 0;
        while (n < nodes.len) {
            const outer = level.modeAround(tape, n, around);
            before[n] = @intCast(level.nodes.items.len);
            try level.nodes.append(gpa, n);
            const display = displayOf(tape, n);
            if (n >= closed_end and display == .none) closed_end = ends[n];
            if (n >= closed_end and modes[n] != outer) {
                const is_orthogonal = modes[n].isOrthogonal(outer);
                const is_cell = is_orthogonal and display == .table_cell;
                if (is_cell) try level.nodes.append(gpa, n);
                try level.regions.append(gpa, .{
                    .node = n,
                    .leaf = @intCast(level.nodes.items.len - 1),
                    .mode = modes[n],
                    .around = outer,
                    .is_orthogonal = is_orthogonal,
                    .is_cell = is_cell,
                });
                if (is_orthogonal) {
                    @memset(before[n + 1 .. ends[n]], @intCast(level.nodes.items.len));
                    n = ends[n];
                    continue;
                }
            }
            if (n >= closed_end and isParagraph(tape, n)) closed_end = ends[n];
            n += 1;
        }
        before[nodes.len] = @intCast(level.nodes.items.len);
        if (level.regions.items.len == 0 and level.subgrids.items.len == 0 and frames == .local) return false;
        try level.gatherCopy(gpa, tape, frames, around);
        return true;
    }

    /// Finds the subgrids of `tape` of another mode than the grid they are in,
    /// and has what is in each stand in the flow of that grid.
    fn joinSubgrids(level: *Level, gpa: Allocator, tape: *const Tape) Allocator.Error!void {
        level.subgrids.clearRetainingCapacity();
        const parents = tape.nodes.items(.parent);
        const ends = tape.nodes.items(.end);
        const modes = level.modes.items;
        for (tape.grids.items) |*record| {
            const n = record.node;
            if (n == 0 or record.template == null or !record.subgrid.isAny()) continue;
            var parent = parents[n];
            while (parent != 0 and displayOf(tape, parent) == .contents) parent = parents[parent];
            if (modes[n] == modes[parent] or !isGrid(tape, parent)) continue;
            if (recordOf(tape, n)) |held| if (held.contain.isIndependent()) continue;
            // The layout of a paragraph joins one on its lines, with the sides
            // that it has here.
            if (!isClosed(tape, n)) try level.subgrids.append(gpa, .{ .node = n, .mode = modes[n] });
            modes[n] = modes[parent];
            var child = n + 1;
            while (child < ends[n]) {
                const is_contents = displayOf(tape, child) == .contents;
                if (is_contents) modes[child] = modes[n];
                child = if (is_contents) child + 1 else ends[child];
            }
        }
    }

    /// The mode of element `n` as a subgrid that lays out in another, or null
    /// for any other element.
    fn subgridMode(level: *const Level, n: u32) ?WritingMode {
        const found = std.sort.binarySearch(Subgrid, level.subgrids.items, n, struct {
            fn order(node: u32, subgrid: Subgrid) std.math.Order {
                return std.math.order(node, subgrid.node);
            }
        }.order) orelse return null;
        return level.subgrids.items[found].mode;
    }

    fn gatherCopy(level: *Level, gpa: Allocator, tape: *const Tape, frames: Frames, around: WritingMode) Allocator.Error!void {
        const nodes = tape.nodes.slice();
        const before = level.before.items;
        const modes = level.modes.items;
        const copy = &level.copy;
        clear(copy);
        try copy.nodes.ensureTotalCapacity(gpa, level.nodes.items.len);
        var next_region: usize = 0;
        for (level.nodes.items, 0..) |n, i| {
            var element = nodes.get(n);
            const outer = level.modeAround(tape, n, around);
            element.end = before[element.end];
            element.parent = before[element.parent];
            while (next_region < level.regions.items.len and level.regions.items[next_region].leaf < i) next_region += 1;
            const region: ?*const Region = if (next_region < level.regions.items.len and level.regions.items[next_region].node == n) &level.regions.items[next_region] else null;
            const is_leaf = if (region) |found| found.is_orthogonal and found.leaf == i else false;
            const to = if (region) |found| (if (found.is_orthogonal) outer else modes[n]) else modes[n];
            css_flows.turnElement(&element.layout, &element.paint, frames.inside(modes[n]), to);
            if (is_leaf) {
                element.kind = .slot;
                if (region.?.is_cell) {
                    element.parent = @intCast(i - 1);
                    element.layout.width = .auto;
                    element.layout.height = .auto;
                    element.layout.padding = .{};
                    element.layout.scroll = .none;
                } else if (element.layout.width == .fit and isBlockIn(tape, n)) {
                    // Its block size is its content's (§7.3.2).
                    element.layout.width = .max_content;
                }
            }
            copy.nodes.appendAssumeCapacity(element);
        }

        next_region = 0;
        var next_bare: usize = 0;
        for (tape.rare_layouts.items) |*source| {
            try level.appendBare(gpa, &next_bare, source.node);
            const n = source.node;
            if (before[n + 1] == before[n]) continue;
            var record = source.*;
            record.node = before[n];
            const outer = level.modeAround(tape, n, around);
            while (next_region < level.regions.items.len and level.regions.items[next_region].node < n) next_region += 1;
            const is_turned = next_region < level.regions.items.len and level.regions.items[next_region].node == n and level.regions.items[next_region].is_orthogonal;
            const inside = [2]WritingMode{ frames.inside(modes[n]), if (is_turned) outer else modes[n] };
            const outside = [2]WritingMode{ frames.outside(outer), outer };
            const lengths = if (inside[0] == inside[1] and outside[0] == outside[1] and !is_turned) null else try ownLengths(tape, &record, !is_turned, true);
            css_flows.turnInside(&record, lengths, inside[0], inside[1]);
            css_flows.turnOutside(&record, lengths, outside[0], outside[1]);
            if (lengths) |held| css_flows.notePicture(tape.layout_scratch.?, &copy.nodes.items(.layout)[record.node], &record, held);
            if (n != 0 and modes[n] != outer) {
                const parent = nodes.items(.parent)[n];
                const held = nodes.items(.layout)[parent];
                const is_item_of_grid = isGrid(tape, parent);
                const is_down = is_item_of_grid or held.direction == .row;
                const alignment = if (is_item_of_grid) record.align_self else record.align_self.within(held.align_cross);
                record.align_self = css_alignment.ofOwnFlow(alignment, level.isOpposed(tape, n, outer)[@intFromBool(is_down)]);
            }
            if (is_turned) {
                record.marks.lines = .of(outer, false);
                if (level.regions.items[next_region].is_cell) {
                    // It aligns its content along its own lines and blocks.
                    record.vertical_align = .top;
                    record.align_content = .stretch;
                    const held = &copy.nodes.items(.layout)[record.node];
                    held.padding = record.declaredPadding(held.padding);
                    record.padding_added = .{};
                } else {
                    record.display = if (record.display == .table_caption) .table_caption else .flow_root;
                    record.contain.size = .none;
                    // The content of one in blocks or lines has the ratio.
                    if (isInBlocks(tape, n)) record.aspect_ratio = 0;
                }
            }
            try copy.rare_layouts.append(gpa, record);
        }
        try level.appendBare(gpa, &next_bare, @intCast(nodes.len));
        next_region = 0;
        for (tape.grids.items) |source| {
            if (before[source.node + 1] == before[source.node]) continue;
            var record = source;
            record.node = before[source.node];
            while (next_region < level.regions.items.len and level.regions.items[next_region].node < source.node) next_region += 1;
            if (next_region < level.regions.items.len and level.regions.items[next_region].node == source.node and level.regions.items[next_region].is_orthogonal) {
                record.template = null;
                record.subgrid = .{};
            }
            if (source.node != 0) {
                const outer = level.modeAround(tape, source.node, around);
                if (modes[source.node] != outer) record.justify_self = css_alignment.ofOwnFlow(record.justify_self, level.isOpposed(tape, source.node, outer)[0]);
            }
            if (level.subgridMode(source.node)) |mode| {
                const held = try css_flows.ensureRecord(copy, gpa, record.node, .horizontal_tb);
                const flow = modes[source.node];
                record.is_turned = mode.isOrthogonal(flow);
                record.is_right_to_left = held.is_rtl;
                held.is_rtl, record.is_upward = css_flows.isReversed(mode, held.is_rtl, flow);
                held.marks.lines = .of(flow, held.marks.lines.isSideways());
            }
            try copy.grids.append(gpa, record);
        }
        try copy.copyDirections(gpa, tape, .{ .nodes = level.nodes.items });
    }

    /// Whether the lines and the blocks of element `n` of `tape`, which is in
    /// the flow of `outer`, start from the other end than those of its parent.
    fn isOpposed(level: *const Level, tape: *const Tape, n: u32, outer: WritingMode) [2]bool {
        const is_rtl = if (recordOf(tape, n)) |record| record.is_rtl else false;
        const own = css_flows.isReversed(level.modes.items[n], is_rtl, outer);
        const around = recordOf(tape, tape.nodes.items(.parent)[n]) orelse return own;
        return .{ own[0] != around.is_rtl, own[1] };
    }

    /// Gives each region from `next` on that comes before element `end` of the
    /// tape and is a leaf without a record there one in the copy.
    fn appendBare(level: *Level, gpa: Allocator, next: *usize, end: u32) Allocator.Error!void {
        while (next.* < level.regions.items.len) : (next.* += 1) {
            const region = &level.regions.items[next.*];
            if (region.node >= end) {
                if (region.node == end) next.* += 1;
                return;
            }
            if (!region.is_orthogonal) continue;
            const n = level.before.items[region.node];
            var record: Tape.RareLayout = .bare(level.copy.nodes.slice(), n, level.copy.nodes.items(.layout)[n].width);
            record.display = .flow_root;
            record.marks.lines = .of(region.around, false);
            try level.copy.rare_layouts.append(gpa, record);
        }
    }

    /// Gives each leaf that is a region the size it laid out at, which a table,
    /// a grid and a box of the size of its content find in its rectangle.
    fn holdLeaves(level: *Level) void {
        const nodes = level.copy.nodes.slice();
        for (level.regions.items) |*region| {
            if (!region.is_orthogonal) continue;
            const padding = nodes.items(.layout)[region.leaf].padding;
            nodes.items(.rect)[region.leaf] = .{
                .w = region.content.w + padding.left + padding.right,
                .h = region.content.h + padding.top + padding.bottom,
            };
        }
    }

    /// Makes the tape of `region`, whose first element stands alone.
    fn gatherPart(level: *Level, gpa: Allocator, tape: *const Tape, frames: Frames, region: *const Region) Allocator.Error!void {
        const nodes = tape.nodes.slice();
        const parents = nodes.items(.parent);
        const modes = level.modes.items;
        const first = region.node;
        const end = nodes.items(.end)[first];
        const part = &level.part;
        clear(part);
        level.part_nodes.clearRetainingCapacity();
        try part.nodes.ensureTotalCapacity(gpa, end - first);
        try level.part_nodes.ensureTotalCapacity(gpa, end - first);
        for (first..end) |n| {
            var element = nodes.get(n);
            element.end -= first;
            element.parent = if (n == first) 0 else element.parent - first;
            css_flows.turnElement(&element.layout, &element.paint, frames.inside(modes[n]), modes[n]);
            part.nodes.appendAssumeCapacity(element);
            level.part_nodes.appendAssumeCapacity(@intCast(n));
        }
        const records = tape.rare_layouts.items;
        const from = std.sort.lowerBound(Tape.RareLayout, records, first, orderRareLayout);
        if (from == records.len or records[from].node != first) {
            var root: Tape.RareLayout = .bare(nodes, first, nodes.items(.layout)[first].width);
            root.node = 0;
            root.marks.lines = .of(region.mode, false);
            try part.rare_layouts.append(gpa, root);
        }
        for (records[from..]) |source| {
            if (source.node >= end) break;
            var record = source;
            record.node -= first;
            const n = source.node;
            const outer = if (n == first) region.around else modes[parents[n]];
            const own = if (n == first) region.mode else outer;
            const is_same = frames.inside(modes[n]) == modes[n] and frames.outside(outer) == own;
            const lengths = if (is_same and n != first) null else try ownLengths(tape, &record, true, n != first);
            css_flows.turnInside(&record, lengths, frames.inside(modes[n]), modes[n]);
            css_flows.turnOutside(&record, lengths, frames.outside(outer), own);
            if (lengths) |held| css_flows.notePicture(tape.layout_scratch.?, &part.nodes.items(.layout)[record.node], &record, held);
            try part.rare_layouts.append(gpa, record);
        }
        const lengths: ?*style.Lengths = if (part.rare_layouts.items[0].lengths == Tape.RareLayout.none) null else &tape.layout_scratch.?.lengths.items[part.rare_layouts.items[0].lengths];
        standAlone(&part.nodes.items(.layout)[0], &part.rare_layouts.items[0], lengths, region);
        if (region.is_cell) part.nodes.items(.paint)[0].border_widths = .{};
        for (tape.grids.items) |source| {
            if (source.node < first or source.node >= end) continue;
            var record = source;
            record.node -= first;
            try part.grids.append(gpa, record);
        }
        try part.copyDirections(gpa, tape, .{ .first = first });
    }

    /// `gatherPart`, and the scratch as the layout of `region` needs it until
    /// `Around.leave`.
    fn enterPart(level: *Level, tape: *Tape, frames: Frames, region: *const Region) Allocator.Error!Around {
        const scratch = tape.layout_scratch.?;
        const flows = scratch.flows.?;
        try level.gatherPart(scratch.gpa, tape, frames, region);
        const around: Around = .{
            .scratch = scratch,
            .frame = flows.frame,
            .room = flows.room,
            .containing = scratch.containing,
            .given_floats = scratch.given_floats,
            .root_width = scratch.root_width,
            .root_height = scratch.root_height,
        };
        flows.frame = region.mode;
        flows.room = region.room;
        scratch.containing = null;
        scratch.given_floats = &.{};
        level.part.layout_scratch = scratch;
        level.part.texts = tape.texts;
        return around;
    }
};

/// Makes the first element of the tape of `region` one that stands alone, as
/// large as the boxes around it have it.
fn standAlone(held: *Tape.Layout, record: *Tape.RareLayout, lengths: ?*style.Lengths, region: *const Region) void {
    record.margin = .{};
    record.float = .none;
    record.clear = .none;
    record.flex = .{};
    record.order = 0;
    record.align_self = .auto;
    record.display = switch (record.display) {
        .@"inline", .inline_block, .block, .ruby, .ruby_base, .ruby_text, .ruby_base_container, .ruby_text_container, .table_cell, .table_caption => .flow_root,
        .inline_flex => .flex,
        .inline_table => .table,
        else => |display| display,
    };
    if (region.is_cell) {
        held.padding = region.padding orelse record.declaredPadding(held.padding);
        held.width = .auto;
        held.height = .auto;
        held.scroll = .none;
        record.padding_added = .{};
        // It is as large as the cell, which aligns what is in it.
        if (record.align_content == .stretch) record.align_content = switch (record.vertical_align) {
            .baseline, .top => .stretch,
            .middle => .center_auto,
            .bottom => .end_auto,
        };
        record.has_padding_share = Tape.RareLayout.alignsLines(record.align_content, record.display, record.wrap);
        inline for (.{ "min_width", "min_height", "max_width", "max_height" }) |name| @field(record, name) = .auto;
    } else if (record.has_padding_share) {
        held.padding = region.padding orelse record.declaredPadding(held.padding);
        record.has_padding_share = false;
        record.padding_added = .{};
    }
    // A share of a size that is not known before layout is none.
    if (region.basis == null and held.width == .percent) held.width = .auto;
    // A flex basis takes the place of the size along the direction, which its
    // content then knows nothing of (css-flexbox-1 §7.2, §4.5).
    const is_width_hidden = region.flex_basis != .auto and region.is_flexed_along;
    const is_height_hidden = region.flex_basis != .auto and !region.is_flexed_along;
    if (is_width_hidden) held.width = switch (region.flex_basis) {
        .min_content => .min_content,
        .max_content => .max_content,
        .auto, .content, .fixed, .percent, .fit_content => .auto,
    };
    if (is_height_hidden) held.height = .auto;
    const extra = layout.boxExtra(record, held.padding.left + held.padding.right);
    inline for (.{ .min_width, .max_width }) |name| {
        const limit = &@field(record, @tagName(name));
        if (limit.* == .percent) {
            const length = if (region.basis) |basis| layout.sumOf(.horizontal, name, record, lengths orelse &no_lengths, limit.percent, basis, extra) else null;
            limit.* = if (length) |known| .{ .fixed = known - extra } else .auto;
        }
    }
    if (region.inline_size) |length| {
        held.width = .{ .fixed = length - layout.boxExtra(record, held.padding.left + held.padding.right) };
        record.min_width = .auto;
        record.max_width = .auto;
    }
    if (region.block_size) |length| {
        const captions = if (region.table) |box| region.size.h - box.h else 0;
        held.height = .{ .fixed = length - captions - layout.boxExtra(record, held.padding.top + held.padding.bottom) };
        record.min_height = .auto;
        record.max_height = .auto;
    }
    const kept = lengths orelse return;
    kept.margin = .{};
    kept.calculations.margin = .{};
    if (region.inline_size != null or is_width_hidden) kept.calculations.width = null;
    if (region.block_size != null or is_height_hidden) kept.calculations.height = null;
}

/// Lays out `tape`, which `frames` has the sides of and whose first element
/// stands in the flow of `Scratch.frame`, as `layout.runGathered` does one of
/// one mode. Its rectangles are in that flow. `has_paragraphs` says whether it
/// may hold a paragraph, which only one that has the lists of the paragraph
/// scratch to itself does.
pub fn run(
    comptime Error: type,
    tape: *Tape,
    frames: Frames,
    has_paragraphs: bool,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!Size,
) Error!Size {
    const scratch = tape.layout_scratch.?;
    const flows = scratch.flows.?;
    const level = try flows.enterLevel(scratch.gpa);
    defer flows.leaveLevel();
    const lengths = scratch.lengths.items.len;
    defer dropLengths(scratch, lengths);
    if (!try level.gather(scratch.gpa, tape, frames, flows.frame)) return layout.runGathered(Error, tape, has_paragraphs, space, context, leafSize);

    const own: Leaf(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context, .nodes = level.nodes.items, .regions = level.regions.items };
    const leaf = leaf_callback.given(&own);
    level.copy.layout_scratch = scratch;
    level.copy.texts = tape.texts;
    defer {
        level.copy.layout_scratch = null;
        level.copy.texts = .empty;
    }
    try layRegions(Error, level, tape, frames, has_paragraphs, space, context, leafSize);
    var size: Size = undefined;
    for (0..max_rounds) |round| {
        size = try layout.runGathered(Error, &level.copy, has_paragraphs, space, leaf, @TypeOf(leaf).size);
        if (round + 1 == max_rounds) break;
        var is_changed = false;
        for (level.regions.items) |*region| {
            if (!region.is_orthogonal or !adopt(&level.copy, region, space.scale)) continue;
            try lay(Error, level, tape, frames, has_paragraphs, region, space.scale, context, leafSize);
            is_changed = true;
        }
        if (!is_changed) break;
    }
    const kinds = tape.nodes.items(.kind);
    const ends = tape.nodes.items(.end);
    for (level.regions.items) |*region| {
        if (!region.is_orthogonal or std.mem.findScalar(Tape.Kind, kinds[region.node..ends[region.node]], .text) == null) continue;
        // A box among blocks stands on the pixels that their lines stand on.
        if (region.around == .horizontal_tb and isBlockIn(tape, region.node)) region.corner.y = 0;
        const start = startOf(&level.copy, region, space.scale);
        if (std.meta.eql(start, region.start)) continue;
        region.start = start;
        try lay(Error, level, tape, frames, has_paragraphs, region, space.scale, context, leafSize);
    }
    if (comptime layout.keepsCorners(@TypeOf(context))) turnCorners(level, tape, context);
    place(level, tape, frames);
    return size;
}

/// Turns the corner of each text of a mirrored region into the flow of its
/// lines, as the copy laid out in that around them.
fn turnCorners(level: *const Level, tape: *const Tape, context: anytype) void {
    const frame = tape.layout_scratch.?.flows.?.frame;
    const parents = tape.nodes.items(.parent);
    for (level.nodes.items, level.copy.nodes.items(.kind), 0..) |n, kind, i| {
        if (kind != .text or (i != 0 and level.nodes.items[i - 1] == n)) continue;
        const lines: css_flows.Lines = .{ .mode = level.modes.items[parents[n]], .frame = frame };
        const corner = layout.leafCorner(context, @fromBackingInt(n));
        corner.* = lines.mirroredCorner(corner.*);
    }
}

/// The least width of `tape`, as `layout.leastWidth` finds that of one of one
/// mode. It leaves the rectangles half written.
pub fn least(
    comptime Error: type,
    tape: *Tape,
    frames: Frames,
    has_paragraphs: bool,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!Size,
) Error!f32 {
    const scratch = tape.layout_scratch.?;
    const flows = scratch.flows.?;
    const level = try flows.enterLevel(scratch.gpa);
    defer flows.leaveLevel();
    const lengths = scratch.lengths.items.len;
    defer dropLengths(scratch, lengths);
    if (!try level.gather(scratch.gpa, tape, frames, flows.frame)) return layout.leastGathered(Error, tape, has_paragraphs, space, context, leafSize);

    const own: Leaf(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context, .nodes = level.nodes.items, .regions = level.regions.items };
    const leaf = leaf_callback.given(&own);
    level.copy.layout_scratch = scratch;
    level.copy.texts = tape.texts;
    defer {
        level.copy.layout_scratch = null;
        level.copy.texts = .empty;
    }
    try layRegions(Error, level, tape, frames, has_paragraphs, space, context, leafSize);
    level.holdLeaves();
    return layout.leastGathered(Error, &level.copy, has_paragraphs, space, leaf, @TypeOf(leaf).size);
}

/// Lays out each orthogonal region in the room that is known before what is
/// around it lays out.
fn layRegions(
    comptime Error: type,
    level: *Level,
    tape: *Tape,
    frames: Frames,
    has_paragraphs: bool,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!Size,
) Error!void {
    const has_clamp = tape.layout_scratch.?.apart.has_clamp;
    for (level.regions.items) |*region| {
        if (!region.is_orthogonal) continue;
        bound(&level.copy, region, space.height);
        // A clamp counts the rows of a text at the width it last laid out with,
        // which stands in the flow around the region.
        if (has_clamp) for (tape.nodes.items(.rect)[region.node..tape.nodes.items(.end)[region.node]]) |*rect| {
            std.mem.swap(f32, &rect.w, &rect.h);
        };
        try lay(Error, level, tape, frames, has_paragraphs, region, space.scale, context, leafSize);
        switch (displayOf(tape, region.node)) {
            .table, .inline_table => try keepLeast(Error, level, tape, frames, has_paragraphs, region, space.scale, context, leafSize),
            else => if (hasOwnLength(tape, &level.copy, region)) {
                if (region.exact.w >= region.limit and isGrid(&level.copy, level.copy.nodes.items(.parent)[region.leaf]))
                    region.most = try extremeOf(Error, .most, level, tape, frames, has_paragraphs, region, space.scale, context, leafSize);
                region.least = try extremeOf(Error, .least, level, tape, frames, has_paragraphs, region, space.scale, context, leafSize);
                // A text keeps the lines of its last layout, as the least has them.
                try lay(Error, level, tape, frames, has_paragraphs, region, space.scale, context, leafSize);
            },
        }
    }
}

/// Whether `region` of `tape` is an item of a flex or of a grid container of
/// `copy` that holds a text, which its own lines make as long as it is.
fn hasOwnLength(tape: *const Tape, copy: *const Tape, region: *const Region) bool {
    if (region.is_cell or copy.nodes.items(.layout)[region.leaf].height == .fixed) return false;
    const end = tape.nodes.items(.end)[region.node];
    if (std.mem.findScalar(Tape.Kind, tape.nodes.items(.kind)[region.node..end], .text) == null) return false;
    const parent = copy.nodes.items(.parent)[region.leaf];
    return isGrid(copy, parent) or switch (displayOf(copy, parent)) {
        .flex, .inline_flex => true,
        else => false,
    };
}

/// The least or the largest length of `region` along its lines.
fn extremeOf(
    comptime Error: type,
    extreme: enum { least, most },
    level: *Level,
    tape: *Tape,
    frames: Frames,
    has_paragraphs: bool,
    region: *const Region,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!Size,
) Error!f32 {
    const lengths = tape.layout_scratch.?.lengths.items.len;
    defer dropLengths(tape.layout_scratch.?, lengths);
    const around = try level.enterPart(tape, frames, region);
    defer around.leave(level);
    const own: Leaf(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context, .nodes = level.part_nodes.items, .regions = &.{} };
    const leaf = leaf_callback.given(&own);
    const space: layout.Space = .{ .width = if (extreme == .most) std.math.inf(f32) else region.limit, .height = std.math.inf(f32), .scale = scale };
    return switch (extreme) {
        .least => least(Error, &level.part, .local, has_paragraphs, space, leaf, @TypeOf(leaf).size),
        .most => (try run(Error, &level.part, .local, has_paragraphs, space, leaf, @TypeOf(leaf).size)).w,
    };
}

/// Has the leaf of `region`, a table, no smaller than what the cells need,
/// whatever sizes it declares (CSS 2.2 §17.5), nor than its captions leave it.
fn keepLeast(
    comptime Error: type,
    level: *Level,
    tape: *Tape,
    frames: Frames,
    has_paragraphs: bool,
    region: *const Region,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!Size,
) Error!void {
    const lengths = tape.layout_scratch.?.lengths.items.len;
    defer dropLengths(tape.layout_scratch.?, lengths);
    const length = try extremeOf(Error, .least, level, tape, frames, has_paragraphs, region, scale, context, leafSize);
    const around = try level.enterPart(tape, frames, region);
    defer around.leave(level);
    const own: Leaf(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context, .nodes = level.part_nodes.items, .regions = &.{} };
    const leaf = leaf_callback.given(&own);
    const part = &level.part;
    part.nodes.items(.layout)[0].height = .auto;
    part.rare_layouts.items[0].min_height = .auto;
    const natural = try run(Error, part, .local, has_paragraphs, .{ .width = region.limit, .height = std.math.inf(f32), .scale = scale }, leaf, @TypeOf(leaf).size);
    const size: Size = .{ .w = length, .h = if (region.table != null) @max(natural.h, region.size.h) else part.nodes.items(.rect)[0].h };
    const shown = region.around.sizeOf(region.mode.sizeOf(size));
    const padding = level.copy.nodes.items(.layout)[region.leaf].padding;
    const at = std.sort.binarySearch(Tape.RareLayout, level.copy.rare_layouts.items, region.leaf, orderRareLayout).?;
    const record = &level.copy.rare_layouts.items[at];
    record.min_width = raised(record.min_width, shown.w - layout.boxExtra(record, padding.left + padding.right));
    record.min_height = raised(record.min_height, shown.h - layout.boxExtra(record, padding.top + padding.bottom));
}

/// The least size `declared`, no less than `length` unless it is a share.
fn raised(declared: style.Length, length: f32) style.Length {
    return switch (declared) {
        .percent => declared,
        .fixed => |own| .{ .fixed = @max(own, length) },
        else => .{ .fixed = length },
    };
}

/// What stood in the scratch of a tape while one of its regions lays out.
const Around = struct {
    scratch: *Tape.LayoutScratch,
    frame: WritingMode,
    room: Size,
    containing: @FieldType(Tape.LayoutScratch, "containing"),
    given_floats: @FieldType(Tape.LayoutScratch, "given_floats"),
    root_width: f32,
    root_height: f32,

    fn leave(around: *const Around, level: *Level) void {
        const scratch = around.scratch;
        scratch.flows.?.frame = around.frame;
        scratch.flows.?.room = around.room;
        scratch.containing = around.containing;
        scratch.given_floats = around.given_floats;
        scratch.root_width = around.root_width;
        scratch.root_height = around.root_height;
        level.part.layout_scratch = null;
        level.part.texts = .empty;
    }
};

/// Lays out `region` of `tape`, and leaves the rectangles of what is inside it
/// in its flow, from the corner of its border box.
fn lay(
    comptime Error: type,
    level: *Level,
    tape: *Tape,
    frames: Frames,
    has_paragraphs: bool,
    region: *Region,
    scale: f32,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!Size,
) Error!void {
    const lengths = tape.layout_scratch.?.lengths.items.len;
    defer dropLengths(tape.layout_scratch.?, lengths);
    const around = try level.enterPart(tape, frames, region);
    defer around.leave(level);
    const part = &level.part;
    const own: Leaf(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context, .nodes = level.part_nodes.items, .regions = &.{} };
    const leaf = leaf_callback.given(&own);
    const gives_baselines = !region.is_cell and alignsByBaseline(&level.copy, region.leaf);
    if (gives_baselines) tape.layout_scratch.?.grid_edges.is_asked = true;
    region.exact = try run(Error, part, .local, has_paragraphs, .{ .width = region.limit, .height = std.math.inf(f32), .scale = scale, .corner = region.start }, leaf, @TypeOf(leaf).size);

    const rects = part.nodes.items(.rect);
    @memcpy(tape.nodes.items(.rect)[region.node..][0..rects.len], rects);
    const padding = part.nodes.items(.layout)[0].padding;
    const has_captions = displayOf(tape, region.node).isTable() and region.exact.h - rects[0].h > 0.5 / scale;
    region.table = if (has_captions) rects[0] else null;
    region.size = .{ .w = rects[0].w, .h = if (has_captions) region.exact.h else rects[0].h };
    if (gives_baselines) region.baselines = layout.heldBaselines(part, leaf);
    // A size that the boxes around it give it says nothing of its content.
    var content = region.mode.sizeOf(region.around.sizeOf(region.content));
    if (region.inline_size == null) content.w = @max(region.exact.w - padding.left - padding.right, 0);
    if (region.block_size == null) content.h = @max(region.exact.h - padding.top - padding.bottom, 0);
    region.content = region.around.sizeOf(region.mode.sizeOf(content));
    keepPadding(tape, part, level.part_nodes.items, level.modes.items, frames, null);
    const laid = recordOf(part, 0) orelse return;
    if (!laid.display.isTable() or !laid.hasAddedPadding()) return;
    // The halves of its collapsed borders stand in for what the table declares.
    const leaf_record = recordOf(&level.copy, region.leaf).?;
    leaf_record.has_padding_share = false;
    leaf_record.padding_added = .{};
    level.copy.nodes.items(.layout)[region.leaf].padding = css_flows.turned(geometry.Edges, padding, region.mode, region.around);
}

/// Whether leaf `n` of `copy` is an item that aligns by a baseline, along the
/// lines of its container or across them.
fn alignsByBaseline(copy: *const Tape, n: u32) bool {
    const parent = copy.nodes.items(.parent)[n];
    const record = recordOf(copy, n);
    if (copy.nodes.items(.layout)[parent].align_cross.isBaseline()) return true;
    if (record) |own| if (own.align_self == .baseline or own.align_self == .last_baseline) return true;
    for ([_]u32{ n, parent }) |at| {
        const found = std.sort.binarySearch(Tape.Grid, copy.grids.items, at, orderGrid) orelse continue;
        const grid = &copy.grids.items[found];
        const alignment = if (at == n) grid.justify_self else (grid.template orelse continue).justify_items;
        if (alignment == .baseline or alignment == .last_baseline) return true;
    }
    return false;
}

/// Gives `region` the size and the padding of its leaf in `copy`, as the
/// boxes around it have it, and returns whether it has another than it laid
/// out with.
fn adopt(copy: *const Tape, region: *Region, scale: f32) bool {
    const box = boxOf(copy, region);
    const rect = copy.nodes.items(.rect)[box];
    const wanted = region.mode.sizeOf(region.around.sizeOf(.{ .w = rect.w, .h = rect.h }));
    var is_changed = false;
    if (recordOf(copy, box)) |record| if (region.is_cell or record.has_padding_share) {
        const padding = css_flows.turned(geometry.Edges, copy.nodes.items(.layout)[box].padding, region.around, region.mode);
        if (region.padding == null or !std.meta.eql(region.padding.?, padding)) {
            region.padding = padding;
            is_changed = true;
        }
    };
    // A device pixel more or less may come of where its edges are.
    const slack = 1.01 / scale;
    const parent = copy.nodes.items(.parent)[region.leaf];
    if (region.leaf != 0 and !isGrid(copy, parent)) {
        const held = copy.nodes.items(.layout)[parent].padding;
        const width = copy.nodes.items(.rect)[parent].w - held.left - held.right;
        const limit = @max(region.reach - marginsOf(copy, region.leaf, width), 0);
        if (@abs(limit - region.limit) > slack) {
            region.limit = limit;
            is_changed = true;
        }
    }
    if (@abs(wanted.w - region.size.w) > slack) {
        region.inline_size = wanted.w;
        // Its content says anew how large it is across them.
        region.block_size = null;
        return true;
    }
    if (@abs(wanted.h - region.size.h) > slack) {
        region.block_size = wanted.h;
        is_changed = true;
    }
    return is_changed;
}

/// The element of `copy` that `region` is as large as: its leaf, or the table
/// cell that its leaf measures the content of.
fn boxOf(copy: *const Tape, region: *const Region) u32 {
    return if (region.is_cell) copy.nodes.items(.parent)[region.leaf] else region.leaf;
}

/// How far, in logical pixels, the corner that the flow of `region`
/// starts from stands from the one that its leaf in `copy` has on the device
/// pixels, for the text in it to start there.
fn startOf(copy: *const Tape, region: *const Region, scale: f32) geometry.Point {
    const rect = copy.nodes.items(.rect)[boxOf(copy, region)];
    const low = region.corner.offset();
    const exact = region.around.sizeOf(region.mode.sizeOf(region.exact));
    const is_reversed = css_flows.isReversed(region.mode, false, region.around);
    const across = if (is_reversed[0]) (rect.w - exact.w) * scale - low.x else low.x;
    const down = if (is_reversed[1]) (rect.h - exact.h) * scale - low.y else low.y;
    return .{ .x = css_flows.offPixel(down) / scale, .y = css_flows.offPixel(across) / scale };
}

/// Finds how long the lines of `region`, a leaf of `copy`, may be: as long as
/// its containing block where that has a definite size, and else as the
/// largest size of that, the nearest scroll container and the window leave
/// (css-writing-modes-4 §7.3.1). `height` is that of the space of `copy`.
fn bound(copy: *const Tape, region: *Region, height: f32) void {
    const flows = copy.layout_scratch.?.flows.?;
    const nodes = copy.nodes.slice();
    const parents = nodes.items(.parent);
    const outer = region.around;
    var room = outer.sizeOf(flows.room);
    var at = region.leaf;
    while (at != 0) {
        at = parents[at];
        if (!isScrollContainer(copy, at)) continue;
        const window = outer.sizeOf(flows.window);
        room.h = if (definiteHeight(copy, at, height)) |own| @min(own, window.h) else @min(room.h, largestHeight(copy, at) orelse room.h);
        const own = nodes.items(.layout)[at];
        if (own.width == .fixed) room.w = @min(own.width.fixed, window.w);
        break;
    }
    region.room = outer.sizeOf(room);

    var limit = room.h;
    if (region.leaf == 0) {
        if (std.math.isFinite(height)) limit = height;
        region.basis = if (copy.layout_scratch.?.containing) |around| around.size.h else limit;
    } else {
        var parent = parents[region.leaf];
        while (parent != 0 and displayOf(copy, parent) == .contents) parent = parents[parent];
        const definite = definiteHeight(copy, parent, height);
        limit = definite orelse @min(limit, largestHeight(copy, parent) orelse limit);
        // The area of a grid item comes of the tracks.
        const is_in_grid = isGrid(copy, parent);
        region.basis = if (is_in_grid) null else limit;
        const is_item = !is_in_grid and switch (displayOf(copy, parent)) {
            .flex, .inline_flex => true,
            else => false,
        };
        if (is_item) if (recordOf(copy, region.leaf)) |record| {
            region.flex_basis = record.flex.basis;
            region.is_flexed_along = nodes.items(.layout)[parent].direction == .column;
        };
        if (definite != null) limit = lineRoom(copy, parent, limit);
    }
    if (region.is_cell) {
        const padding = nodes.items(.layout)[parents[region.leaf]].padding;
        limit += padding.top + padding.bottom;
    }
    region.reach = limit;
    region.limit = @max(limit - marginsOf(copy, region.leaf, null), 0);
}

/// How much of `height`, that of the content box of element `n` of `copy`, an
/// item of it may fill: its part where `n` is a row whose lines share it out
/// between them (css-flexbox-2 §5.3), and else all of it.
fn lineRoom(copy: *const Tape, n: u32, height: f32) f32 {
    const record = recordOf(copy, n) orelse return height;
    const lengths = copy.lengthsOf(record) orelse return height;
    const count = lengths.columns.flex_line_count;
    if (count < 2 or record.wrap == .nowrap or copy.nodes.items(.layout)[n].direction != .row or isGrid(copy, n)) return height;
    switch (displayOf(copy, n)) {
        .flex, .inline_flex => {},
        else => return height,
    }
    const calculation = lengths.calculations.row_gap;
    const gap = if (calculation) |found| found.resolve(height, 0) else record.line_gap + record.line_gap_percent * height;
    return line_balance.sharedRoom(height, @intCast(count), @max(gap, 0));
}

/// What the margins of leaf `n` of `copy` take from the length of its lines,
/// where a share is of `width`, that of its containing block, once it is known.
fn marginsOf(copy: *const Tape, n: u32, width: ?f32) f32 {
    if (copy.nodes.items(.layout)[n].height == .percent) return 0;
    const record = recordOf(copy, n) orelse return 0;
    const lengths = copy.lengthsOf(record) orelse &no_lengths;
    var sum: f32 = 0;
    inline for (.{ "top", "bottom" }) |side| switch (@field(record.margin, side)) {
        .fixed => |margin| sum += margin,
        .percent => |fraction| if (width) |basis| {
            sum += fraction * basis + @field(lengths.margin, side);
        },
        .auto, .min_content, .max_content, .fit_content => {},
    };
    return sum;
}

/// The height of the content box of element `n` of `copy` where it does not
/// come from its content, in a space `height` high.
fn definiteHeight(copy: *const Tape, n: u32, height: f32) ?f32 {
    const held = &copy.nodes.items(.layout)[n];
    const record = recordOf(copy, n) orelse &plain;
    const lengths = copy.lengthsOf(record) orelse &no_lengths;
    const padding = held.padding.top + held.padding.bottom;
    const basis: ?f32 = if (n == 0)
        (if (std.math.isFinite(height)) height else null)
    else
        definiteHeight(copy, copy.nodes.items(.parent)[n], height);
    const own = switch (held.height) {
        .fixed => |length| length + layout.boxExtra(record, padding),
        .percent => |fraction| layout.sumOf(.vertical, .height, record, lengths, fraction, basis orelse return null, layout.boxExtra(record, padding)),
        .grow => if (n == 0) basis orelse return null else return null,
        .fit, .min_content, .max_content, .fit_content => return null,
    };
    return @max(layout.clampLimitsOf(.vertical, record, lengths, padding, basis, own) - padding, 0);
}

/// The height that the content box of element `n` of `copy`, whose content
/// sets it, may grow to by its largest one, or null where it has none.
fn largestHeight(copy: *const Tape, n: u32) ?f32 {
    const record = recordOf(copy, n) orelse return null;
    if (record.max_height != .fixed) return null;
    const padding = copy.nodes.items(.layout)[n].padding;
    const across = padding.top + padding.bottom;
    const lengths = copy.lengthsOf(record) orelse &no_lengths;
    return @max(layout.clampLimitsOf(.vertical, record, lengths, across, null, std.math.inf(f32)) - across, 0);
}

fn isScrollContainer(tape: *const Tape, n: u32) bool {
    if (tape.nodes.items(.layout)[n].scroll != .none) return true;
    const record = recordOf(tape, n) orelse return false;
    return record.context == .scroll_container;
}

/// Puts each rectangle that the copy and the regions laid out where it stands
/// in the flow around `tape`.
fn place(level: *Level, tape: *Tape, frames: Frames) void {
    const copy = &level.copy;
    const rects = tape.nodes.items(.rect);
    const laid = copy.nodes.items(.rect);
    for (level.nodes.items, laid, 0..) |n, rect, i| {
        if (i == 0 or level.nodes.items[i - 1] != n) rects[n] = rect;
    }
    keepPadding(tape, copy, level.nodes.items, level.modes.items, frames, level.regions.items);
    tape.layout_scratch.?.has_padding_share = layout.hasPaddingShare(tape.rare_layouts.items);
    const ends = tape.nodes.items(.end);
    var i = level.regions.items.len;
    while (i > 0) {
        i -= 1;
        const region = &level.regions.items[i];
        // Its content was laid out from the corner of its box where it is
        // orthogonal, and from where the box stood in the copy elsewhere.
        const box = laid[boxOf(copy, region)];
        const from: geometry.Point = if (region.is_orthogonal) .{} else .{ .x = box.x, .y = box.y };
        const shown = region.around.sizeOf(.{ .w = box.w, .h = box.h });
        const first = if (region.table) |table| first: {
            rects[region.node] = table;
            break :first region.node;
        } else region.node + 1;
        for (rects[first..ends[region.node]]) |*rect| {
            const inside: geometry.Rect = .{ .x = rect.x - from.x, .y = rect.y - from.y, .w = rect.w, .h = rect.h };
            rect.* = css_flows.rectBetween(inside, region.mode, region.around, shown);
            rect.x += box.x;
            rect.y += box.y;
        }
    }
}

/// Gives each element of `tape` the padding that layout resolved for the one
/// of `copy` that `nodes` says it is. `modes` are those of the tape. The leaves
/// of `regions` have theirs in the flow around them.
fn keepPadding(tape: *Tape, copy: *const Tape, nodes: []const u32, modes: []const WritingMode, frames: Frames, regions: ?[]const Region) void {
    const layouts = tape.nodes.items(.layout);
    for (copy.rare_layouts.items) |*record| {
        if (!record.hasAddedPadding()) continue;
        const n = nodes[record.node];
        const mode = for (regions orelse &.{}) |*region| {
            if (region.node == n and region.is_orthogonal) break region.around;
        } else modes[n];
        const to = frames.inside(modes[n]);
        layouts[n].padding = css_flows.turned(geometry.Edges, copy.nodes.items(.layout)[record.node].padding, mode, to);
        const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse continue;
        tape.rare_layouts.items[found].padding_added = css_flows.turned(geometry.Edges, record.padding_added, mode, to);
    }
}

/// The leaf callback of a tape that `Level` gathers, which hands each leaf to
/// that of `Outer` by its index on the tape it was gathered from, and answers
/// for a region itself.
pub fn Leaf(comptime Error: type, comptime Outer: type) type {
    return struct {
        context: Context,
        nodes: []const u32,
        regions: []Region,

        pub const Around = Outer.Around;
        const Context = Outer.Context;

        pub fn regionOf(leaf: @This(), node: Tape.Node) ?*Region {
            const found = std.sort.binarySearch(Region, leaf.regions, @backingInt(node), Region.orderLeaf) orelse return null;
            return if (leaf.regions[found].is_orthogonal) &leaf.regions[found] else null;
        }

        fn outer(leaf: @This(), node: Tape.Node) Tape.Node {
            return @fromBackingInt(leaf.nodes[@backingInt(node)]);
        }

        pub fn size(leaf: @This(), node: Tape.Node, width: ?f32) Error!Size {
            if (leaf.regionOf(node)) |region| return region.content;
            return Outer.size(leaf.context, leaf.outer(node), width);
        }

        pub fn baseline(leaf: @This(), node: Tape.Node, width: f32) ?layout.Baselines {
            if (leaf.regionOf(node) != null) return null;
            return layout.leafBaselines(leaf.context, leaf.outer(node), width);
        }

        pub fn leastWidth(leaf: @This(), node: Tape.Node) Error!?f32 {
            if (leaf.regionOf(node)) |region| return region.content.w;
            return layout.slotLeastWidth(Error, leaf.context, leaf.outer(node));
        }

        pub fn sizeAround(leaf: @This(), node: Tape.Node, width: f32, around: []const layout.FloatArea) Error!?Size {
            if (leaf.regionOf(node) != null) return null;
            return layout.leafSizeAround(Error, leaf.context, leaf.outer(node), width, around);
        }

        /// Whether the tape the boxes come from is a float or an atomic inline.
        pub fn isFloat(leaf: @This()) bool {
            return layout.isFloatLeaf(leaf.context);
        }

        pub const corner = if (layout.keepsCorners(Context)) cornerOf else {};

        fn cornerOf(leaf: @This(), node: Tape.Node) *LineCache.Corner {
            if (leaf.regionOf(node)) |region| return &region.corner;
            return layout.leafCorner(leaf.context, leaf.outer(node));
        }
    };
}

const plain: Tape.RareLayout = .{ .node = 0 };
const no_lengths: style.Lengths = .{};

fn clear(tape: *Tape) void {
    tape.nodes.clearRetainingCapacity();
    tape.rare_layouts.clearRetainingCapacity();
    tape.grids.clearRetainingCapacity();
}

/// Gives `record`, a copy of one of `tape`, lengths of its own, which stand
/// until the level ends, or null where it has none. `is_inside` and
/// `is_outside` are as in `columns.Scratch.copyRole`.
fn ownLengths(tape: *const Tape, record: *Tape.RareLayout, is_inside: bool, is_outside: bool) Allocator.Error!?*style.Lengths {
    if (record.lengths == Tape.RareLayout.none) return null;
    const scratch = tape.layout_scratch.?;
    if (scratch.columns_use == .running) try scratch.columns.?.copyRole(record, is_inside, is_outside);
    try scratch.lengths.append(scratch.gpa, scratch.lengths.items[record.lengths]);
    const copy: u32 = @intCast(scratch.lengths.items.len - 1);
    if (scratch.gaps) |gaps| try gaps.shareNotes(scratch.gpa, record.lengths, copy);
    record.lengths = copy;
    return &scratch.lengths.items[record.lengths];
}

/// Drops the lengths that `ownLengths` made since there were `count`.
fn dropLengths(scratch: *Tape.LayoutScratch, count: usize) void {
    scratch.lengths.shrinkRetainingCapacity(count);
    if (scratch.columns_use == .running) scratch.columns.?.roles.shrinkRetainingCapacity(count);
    if (scratch.gaps) |gaps| gaps.dropShares(count);
}

fn recordOf(tape: *const Tape, n: u32) ?*Tape.RareLayout {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return null;
    return &tape.rare_layouts.items[found];
}

fn displayOf(tape: *const Tape, n: u32) style.Display {
    return (recordOf(tape, n) orelse return .flex).display;
}

/// Whether element `n` of `tape` is a block-level box in flow.
fn isBlockIn(tape: *const Tape, n: u32) bool {
    if (recordOf(tape, n)) |record| if (record.float != .none) return false;
    return isInBlocks(tape, n);
}

/// Whether a block container and no flexbox or grid holds element `n` of
/// `tape`.
fn isInBlocks(tape: *const Tape, n: u32) bool {
    if (n == 0) return false;
    const parents = tape.nodes.items(.parent);
    var at = parents[n];
    while (at != 0 and displayOf(tape, at) == .contents) at = parents[at];
    return displayOf(tape, at).isBlockContainer() and !isGrid(tape, at);
}

/// Whether element `n` of `tape` lays out its children in a grid.
fn isGrid(tape: *const Tape, n: u32) bool {
    return for (tape.grids.items) |*grid| {
        if (grid.node == n) break grid.template != null;
    } else false;
}

/// Whether element `n` of `tape` is a paragraph, whose lines hold what is
/// inside it.
fn isParagraph(tape: *const Tape, n: u32) bool {
    const nodes = tape.nodes.slice();
    if (nodes.items(.kind)[n] != .box or n + 1 >= nodes.items(.end)[n] or nodes.items(.kind)[n + 1] != .text) return false;
    const paragraphs: *const inline_layout.Scratch = tape.paragraphScratch() orelse return false;
    const found = paragraphs.paragraphOfAnchor(nodes.items(.payload)[n + 1]) orelse return false;
    return paragraphs.declared.items[found].key == nodes.items(.key)[n];
}

/// Whether element `n` of `tape` is inside a paragraph, which lays out what is
/// on its lines itself, or in a subtree that lays nothing out.
fn isClosed(tape: *const Tape, n: u32) bool {
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (at != 0) {
        at = parents[at];
        if (displayOf(tape, at) == .none or isParagraph(tape, at)) return true;
    }
    return false;
}

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
}

fn orderRareLayout(node: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}
