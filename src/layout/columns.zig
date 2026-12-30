//! The columns of css-multicol-1, for the passes of `layout.zig`: which
//! elements of a tape lay their content out in columns, how wide a column is,
//! and how high the columns of each are. The passes lay the content out as
//! one tall column, and `fragments.zig` cuts it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const fragments = @import("fragments.zig");
const margin_trim = @import("margin_trim.zig");
const position = @import("position.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");

/// How many steps of a device pixel the heights of a tape with columns keep,
/// from which the cut finds where each column ends.
pub const detail = 1024;

/// The most times that the passes run again. Heights settle in two rounds,
/// one that a percent of another drives in as many as they nest, and columns
/// balanced around what is out of flow in a few more.
pub const max_rounds = 8;

/// No element, no container or no column.
pub const none = std.math.maxInt(u32);

/// An element that lays its content out in columns.
pub const Container = struct {
    node: u32,
    /// The element's key, by which a later layout finds the height this one
    /// ended with.
    key: Tape.Key,
    declared: style.columns.Columns,
    /// What gives `declared.gap` in place of a share, or null.
    gap_calculation: ?*const style.Calculation = null,
    /// The container whose columns hold this one, or `none`.
    outer: u32 = none,
    /// The nearest element out of flow that it is or is inside of, or `none`.
    out: u32 = none,
    /// Its writing mode, in whose flow its columns are.
    mode: style.WritingMode = .horizontal_tb,
    /// Whether its columns go from the right to the left.
    is_rtl: bool = false,
    /// Whether it was cut by itself, though a column around it may hold it.
    is_apart: bool = false,
    /// Where its content box starts and how wide it is, how many columns
    /// stand in it, and the width of each and of the gap between them, as
    /// the pass across found them.
    start: f32 = 0,
    inner: f32 = 0,
    count: u32 = 1,
    width: f32 = 0,
    gap: f32 = 0,
    /// Whether this layout has found them, which it does for the first box
    /// inside.
    is_fit: bool = false,
    /// The left edge of its first column before the cut moved it, and the
    /// top of its box when its content was cut.
    left: f32 = 0,
    top: f32 = 0,
    /// The least height of its row of columns `floor_row`, which what is out
    /// of flow needs where the columns are balanced.
    floor: f32 = 0,
    floor_row: u32 = 0,
    /// The height of its columns and of what spans them, which its content
    /// box takes where its height is `auto`. Null before the first cut.
    held: ?f32 = null,
    /// The height that the last layout took for its content.
    laid: f32 = 0,
    /// How far under the top of its content box the highest and the lowest
    /// baseline in its columns are, where they are not those of its content in
    /// one column, and whether a pass has asked for them.
    baselines: ?[2]f32 = null,
    is_aligned: bool = false,
    /// The width of the widest element that spans its columns, of those that
    /// the pass across has measured.
    widest: f32 = 0,
    /// What `fragments.zig` made of its content.
    columns: std.ArrayList(fragments.Column) = .empty,
    rows: std.ArrayList(fragments.Row) = .empty,
    gaps: std.ArrayList(fragments.TierGap) = .empty,
    plan: std.ArrayList(fragments.Plan) = .empty,

    fn deinit(container: *Container, gpa: Allocator) void {
        container.columns.deinit(gpa);
        container.rows.deinit(gpa);
        container.gaps.deinit(gpa);
        container.plan.deinit(gpa);
    }

    /// Finds the columns of a content box from `start` that is `inner` wide.
    pub fn fit(container: *Container, start: f32, inner: f32) f32 {
        const gap: style.paint.AnyDistance = .{ .distance = container.declared.gap, .calculation = container.gap_calculation };
        container.start = start;
        container.inner = inner;
        container.gap = @max(gap.resolve(inner), 0);
        const used = container.declared.use(inner, container.gap);
        container.count = used.count;
        container.is_fit = true;
        container.width = used.width;
        return used.width;
    }

    /// How far column `k` of a row stands from where the passes lay it out, which
    /// is on the left.
    pub fn acrossOf(container: *const Container, k: u32) f32 {
        const at: i64 = if (container.is_rtl) @as(i64, container.count) - 1 - k else k;
        return @as(f32, @floatFromInt(at)) * (container.width + container.gap);
    }

    /// The width that its content gives a container, from `width`, the one
    /// that a single column of it takes: the least width where `is_least`,
    /// and otherwise the width it takes with room.
    /// What spans the columns takes the width of all of them.
    fn intrinsic(container: *Container, width: f32, is_least: bool) f32 {
        const declared = container.declared;
        const count: f32 = @floatFromInt(@max(declared.column_count, 1));
        const gaps = @max(declared.gap.px, 0) * (count - 1);
        const shared = if (declared.column_width) |own|
            (if (is_least) @min(width, own) else @max(width, own) * count + gaps)
        else
            width * count + gaps;
        defer container.widest = 0;
        return @max(shared, container.widest);
    }
};

/// What an element whose record has lengths is to columns.
const Role = struct {
    /// The container it is.
    container: u32 = none,
    /// The container whose columns it spans.
    spanned: u32 = none,
    /// What its record says for as long as layout does not run, where layout
    /// changes it.
    declared: ?struct { clear: style.Clear, display: style.Display, contain: Tape.RareLayout.Contain } = null,
};

/// How much further down a float goes than the flow puts it, so that what is
/// beside it goes around where it stands once the content is cut.
const Drop = struct { key: Tape.Key, by: f32 };

pub const Scratch = struct {
    gpa: Allocator,
    /// The containers of the tape in the order of their elements, of which
    /// the first `used` are this layout's.
    containers: std.ArrayList(Container) = .empty,
    used: usize = 0,
    /// By the index of an element's lengths, which every copy of a tape's
    /// records keeps.
    roles: std.ArrayList(Role) = .empty,
    /// For each element, its rare layout record, or `none`.
    records: std.ArrayList(u32) = .empty,
    /// The margin that each record says for as long as layout does not run,
    /// where a `margin-trim` cuts some of them.
    margins: std.ArrayList(style.Margin) = .empty,
    /// Whether the passes that run now lay a tape with columns out.
    is_running: bool = false,
    /// The device pixels of a logical one in the space they lay out in.
    scale: f32 = 1,
    /// The height of that space, which is infinite where only the content of
    /// the first element is asked for.
    room_height: f32 = std.math.inf(f32),
    /// The first element of the tape that has the containers.
    root: Tape.Key = undefined,
    /// Whether the cut found another height for a container than the passes
    /// took, so that they have to run again, which they do not after the last
    /// round.
    is_changed: bool = false,
    is_last: bool = false,
    cut: fragments.Cut = .{},
    /// The floats that a break took over to a later column.
    drops: std.ArrayList(Drop) = .empty,

    pub fn deinit(scratch: *Scratch) void {
        for (scratch.containers.items) |*container| container.deinit(scratch.gpa);
        scratch.containers.deinit(scratch.gpa);
        scratch.roles.deinit(scratch.gpa);
        scratch.records.deinit(scratch.gpa);
        scratch.margins.deinit(scratch.gpa);
        scratch.cut.deinit(scratch.gpa);
        scratch.drops.deinit(scratch.gpa);
        scratch.* = undefined;
    }

    /// The containers of this layout.
    pub fn all(scratch: *const Scratch) []Container {
        return scratch.containers.items[0..scratch.used];
    }

    /// How much further down the float with `key` goes than the flow of its
    /// container puts it.
    pub fn dropOf(scratch: *const Scratch, key: Tape.Key) f32 {
        for (scratch.drops.items) |drop| {
            if (drop.key == key) return drop.by;
        }
        return 0;
    }

    /// Has the passes put the float with `key` `by` further down, and run
    /// again.
    pub fn dropFloat(scratch: *Scratch, key: Tape.Key, by: f32) Allocator.Error!void {
        scratch.is_changed = true;
        for (scratch.drops.items) |*drop| {
            if (drop.key != key) continue;
            drop.by += by;
            return;
        }
        try scratch.drops.append(scratch.gpa, .{ .key = key, .by = by });
    }

    /// The container that element `n` is, or null.
    pub fn containerAt(scratch: *const Scratch, n: u32) ?u32 {
        const found = std.sort.binarySearch(Container, scratch.all(), n, orderContainer) orelse return null;
        return @intCast(found);
    }

    /// Whether no container is element `n` of `tape` or holds it. A part of the
    /// tape that has the containers does not know, and says no.
    pub noinline fn isOutside(scratch: *const Scratch, tape: *const Tape, n: u32) bool {
        const keys = tape.nodes.items(.key);
        if (keys[0] != scratch.root) return false;
        const parents = tape.nodes.items(.parent);
        var at = n;
        while (true) : (at = parents[at]) {
            for (scratch.all()) |container| if (container.key == keys[at]) return false;
            if (at == 0) return true;
        }
    }

    /// The first container at or after element `n`, as an index into `all`.
    pub fn firstFrom(scratch: *const Scratch, n: u32) usize {
        return std.sort.lowerBound(Container, scratch.all(), n, orderContainer);
    }

    /// Gives the element whose lengths are those of `record`, copied to the end
    /// of the lengths of its tape, the role that `record` has: what it is to the
    /// columns inside it where `is_inside`, and to those around it where
    /// `is_outside`.
    pub fn copyRole(scratch: *Scratch, record: *const Tape.RareLayout, is_inside: bool, is_outside: bool) Allocator.Error!void {
        var role = scratch.roleOf(record);
        role.declared = null;
        if (!is_inside) role.container = none;
        if (!is_outside) role.spanned = none;
        try scratch.roles.append(scratch.gpa, role);
    }

    fn roleOf(scratch: *const Scratch, record: *const Tape.RareLayout) Role {
        return if (record.lengths < scratch.roles.items.len) scratch.roles.items[record.lengths] else .{};
    }

    /// Whether the element of `record` lays its content out in columns.
    pub fn isContainer(scratch: *const Scratch, record: *const Tape.RareLayout) bool {
        return scratch.roleOf(record).container != none;
    }

    /// Whether the element of `record` spans the columns around it, and those
    /// of which container.
    pub fn spannedBy(scratch: *const Scratch, record: *const Tape.RareLayout) ?u32 {
        const spanned = scratch.roleOf(record).spanned;
        return if (spanned == none) null else spanned;
    }

    /// Whether the element of `record` is the container `spanned`, which
    /// `spannedBy` gave.
    pub fn isSpanned(scratch: *const Scratch, record: *const Tape.RareLayout, spanned: u32) bool {
        return scratch.roleOf(record).container == spanned;
    }

    /// The width that the element of `record`, whose content box starts at
    /// `start` and is `inner` wide, gives its children: that of a column
    /// where it is a container.
    pub fn roomIn(scratch: *Scratch, record: *const Tape.RareLayout, start: f32, inner: f32) f32 {
        const role = scratch.roleOf(record);
        if (role.container == none) return inner;
        return scratch.all()[role.container].fit(start, inner);
    }

    /// `roomIn` in the pass down, where the edges of the content box stand on
    /// device pixels. The columns are as wide as the pass across made them,
    /// since fewer of them may fit the box a part of a pixel narrower.
    pub fn roomDown(scratch: *Scratch, record: *const Tape.RareLayout, start: f32, inner: f32) f32 {
        const role = scratch.roleOf(record);
        if (role.container == none) return inner;
        const container = &scratch.all()[role.container];
        if (@abs(inner - container.inner) * scratch.scale >= 1) return container.fit(start, inner);
        container.start = start;
        return container.width;
    }

    /// Where the element of `record` starts and the width it has to fill,
    /// where it spans columns: the content box of their container.
    pub fn spanIn(scratch: *const Scratch, record: *const Tape.RareLayout) ?struct { start: f32, inner: f32 } {
        const spanned = scratch.spannedBy(record) orelse return null;
        const container = &scratch.all()[spanned];
        return .{ .start = container.start, .inner = container.inner };
    }

    /// Notes for its container that the element of `record` needs `width`,
    /// where it spans the columns. Returns whether it does.
    pub fn noteSpan(scratch: *Scratch, record: *const Tape.RareLayout, width: f32) bool {
        const spanned = scratch.spannedBy(record) orelse return false;
        const container = &scratch.all()[spanned];
        container.widest = @max(container.widest, width);
        return true;
    }

    /// The width that the content of the element of `record` gives it, from
    /// `width`, that of its widest child.
    pub fn contentWidth(scratch: *const Scratch, record: *const Tape.RareLayout, width: f32, is_least: bool) f32 {
        const role = scratch.roleOf(record);
        return if (role.container == none) width else scratch.all()[role.container].intrinsic(width, is_least);
    }

    /// The height of the content box of the element of `record`, from
    /// `content`, that of its content in one column.
    pub fn contentHeight(scratch: *const Scratch, record: *const Tape.RareLayout, content: f32) f32 {
        const role = scratch.roleOf(record);
        if (role.container == none) return content;
        const container = &scratch.all()[role.container];
        container.laid = container.held orelse content;
        return container.laid;
    }

    /// The first baseline of the element of `record`, or its last, from the
    /// top of its content box: where its columns put it. Null for one that
    /// lays nothing out in columns or whose content is in one.
    pub noinline fn baselineOf(scratch: *const Scratch, record: *const Tape.RareLayout, is_first: bool) ?f32 {
        const role = scratch.roleOf(record);
        if (role.container == none) return null;
        const container = &scratch.all()[role.container];
        container.is_aligned = true;
        const found = container.baselines orelse return null;
        return found[@intFromBool(!is_first)];
    }

    /// The container that is the paragraph whose element has `key`, or null.
    fn paragraphOf(scratch: *Scratch, key: Tape.Key) ?*Container {
        if (!scratch.is_running) return null;
        for (scratch.all()) |*container| {
            if (container.key == key) return container;
        }
        return null;
    }

    /// Whether the paragraph with `key` has columns of its own.
    pub fn hasLines(scratch: *Scratch, key: Tape.Key) bool {
        return scratch.paragraphOf(key) != null;
    }

    /// The width that the lines of the paragraph with `key` have, whose
    /// content box is `width` wide, or null or zero where layout asks for
    /// the width that they take or need.
    pub noinline fn lineWidth(scratch: *Scratch, key: Tape.Key, width: ?f32) ?f32 {
        const inner = width orelse return null;
        const container = scratch.paragraphOf(key) orelse return width;
        return if (inner == 0) 0 else container.fit(0, inner);
    }

    /// The size of the content of the paragraph with `key`, from `size`, that
    /// of its lines at the width that `lineWidth` gave for `width`.
    pub noinline fn paragraphSize(scratch: *Scratch, key: Tape.Key, width: ?f32, size: geometry.Size) geometry.Size {
        const container = scratch.paragraphOf(key) orelse return size;
        const height = container.held orelse size.h;
        container.laid = height;
        const inner = width orelse return .{ .w = container.intrinsic(size.w, false), .h = height };
        return .{ .w = if (inner == 0) container.intrinsic(size.w, true) else inner, .h = height };
    }
};

fn orderContainer(n: u32, container: Container) std.math.Order {
    return std.math.order(n, container.node);
}

/// Finds the containers of `tape` and what spans their columns, before the
/// passes run. A container keeps the height that the last layout gave it, but for
/// a cell with a height of its own.
pub fn prepare(tape: *Tape) Allocator.Error!*Scratch {
    const layout_scratch = tape.layout_scratch.?;
    const gpa = layout_scratch.gpa;
    const scratch = layout_scratch.columns orelse made: {
        const made = try gpa.create(Scratch);
        made.* = .{ .gpa = gpa };
        layout_scratch.columns = made;
        break :made made;
    };
    const nodes = tape.nodes.slice();
    const keys = nodes.items(.key);
    const parents = nodes.items(.parent);
    const ends = nodes.items(.end);
    const lengths = layout_scratch.lengths.items;
    scratch.drops.clearRetainingCapacity();
    scratch.root = if (nodes.len != 0) keys[0] else undefined;
    try scratch.records.resize(gpa, nodes.len);
    @memset(scratch.records.items, none);
    try scratch.roles.resize(gpa, lengths.len);
    @memset(scratch.roles.items, .{});
    if (layout_scratch.trims_margins) try scratch.margins.ensureTotalCapacity(gpa, tape.rare_layouts.items.len);
    const turned = position.turnedFlows(tape);
    var count: usize = 0;
    for (tape.rare_layouts.items, 0..) |*record, i| {
        scratch.records.items[record.node] = @intCast(i);
        const of = tape.lengthsOf(record) orelse continue;
        if (!of.columns.isContainer() or !(isBlockContainer(record.display) or isBlockified(tape, record))) continue;
        if (count == scratch.containers.items.len) try scratch.containers.append(gpa, .{ .node = 0, .key = undefined, .declared = .{} });
        const container = &scratch.containers.items[count];
        const is_same = container.held != null and container.key == keys[record.node];
        container.node = record.node;
        container.key = keys[record.node];
        container.declared = of.columns;
        container.gap_calculation = of.calculations.column_gap;
        container.outer = none;
        container.out = none;
        container.mode = if (turned) |flows| flows.modes.items[record.node] else if (layout_scratch.apart.has_modes) layout_scratch.flows.?.frame else .horizontal_tb;
        container.is_rtl = record.is_rtl;
        container.is_apart = false;
        container.is_fit = false;
        container.floor = 0;
        container.is_aligned = false;
        // The columns of a cell with a height end with its row, which that
        // number makes, so they would never outgrow what they held before.
        const is_held_in = record.display == .table_cell and switch (nodes.items(.layout)[record.node].height) {
            .fixed, .percent => true,
            else => false,
        };
        if (!is_same or is_held_in) container.held = null;
        if (!is_same) container.baselines = null;
        const role = &scratch.roles.items[record.lengths];
        role.container = @intCast(count);
        if (ends[record.node] == record.node + 1 and record.contain.size != .size) {
            // The passes ask only a box whose size is contained for the width
            // of its columns with nothing in them.
            role.declared = .{ .clear = record.clear, .display = record.display, .contain = record.contain };
            record.contain.size = .inline_size;
        }
        // The containers go in order, so the last one around it is the
        // nearest whose subtree holds it.
        var before = count;
        while (before > 0) {
            before -= 1;
            const around = scratch.containers.items[before].node;
            if (ends[around] > record.node) {
                // No break goes through a box of another writing mode than the
                // one around it.
                if (turned == null or isInMode(turned.?.modes.items, parents, record.node, around)) container.outer = @intCast(before);
                break;
            }
        }
        count += 1;
    }
    scratch.used = count;
    scratch.margins.clearRetainingCapacity();
    if (layout_scratch.trims_margins) {
        for (tape.rare_layouts.items) |record| scratch.margins.appendAssumeCapacity(record.margin);
        margin_trim.apply(tape, scratch.records.items);
    }
    const positions: ?*const position.Scratch = if (tape.declaredPositions().len != 0) tape.positionScratch().? else null;
    if (positions) |found| for (scratch.all()) |*container| {
        var at = container.node;
        while (at != 0 and !declaredPosition(found, at).isOutOfFlow()) at = parents[at];
        if (at != 0) container.out = at;
    };
    // The cut places columns in the columns around them by the height that they
    // start from, and has the passes run again for none, so they start from
    // their content as in a first layout.
    for (scratch.all()) |*container| {
        if (container.outer != none and scratch.all()[container.outer].out == container.out) container.held = null;
    }
    for (tape.rare_layouts.items) |*record| {
        const of = tape.lengthsOf(record) orelse continue;
        if (of.columns.column_span != .all or record.node == 0 or record.float != .none) continue;
        // A box in flow in the block formatting context of the columns spans
        // them (css-multicol-1 §6.1).
        var at = record.node;
        while (at != 0) {
            if (positions) |found| if (declaredPosition(found, at).isOutOfFlow()) break;
            at = parents[at];
            if (turned) |flows| if (flows.modes.items[at] != flows.modes.items[parents[record.node]]) break;
            const i = scratch.records.items[at];
            if (i == none) break;
            const around = &tape.rare_layouts.items[i];
            const found = scratch.roleOf(around).container;
            if (found != none) {
                const role = &scratch.roles.items[record.lengths];
                role.spanned = found;
                if (role.declared == null) role.declared = .{ .clear = record.clear, .display = record.display, .contain = record.contain };
                // No float of the columns above it is beside it, and it
                // starts a block formatting context (css-multicol-1 §6.1).
                record.clear = .both;
                if (record.display == .block) record.display = .flow_root;
                break;
            }
            if (around.display == .contents) continue;
            if (!around.isInContext(tape.nodes.items(.layout)[at].scroll) or around.float != .none) break;
            // No column breaks inside a box of size containment.
            if (around.contain.size == .size) break;
            // Nor do the columns reach into a containing block of fixed boxes.
            if (position.isTransformContainer(tape, at)) break;
            if (tape.decorOf(at)) |d| if (tape.decors.items[d].effect.filter.len != 0) break;
        }
    }
    return scratch;
}

/// Whether element `n` and each element between it and `around` lay out in the
/// mode of `around`.
pub fn isInMode(modes: []const style.WritingMode, parents: []const u32, n: u32, around: u32) bool {
    var at = n;
    while (at != around) : (at = parents[at]) if (modes[at] != modes[around]) return false;
    return true;
}

/// Gives each record of `tape` that `prepare` changed what it said before.
pub fn restore(tape: *Tape) void {
    const scratch = tape.columnScratch().?;
    if (scratch.margins.items.len != 0) {
        for (tape.rare_layouts.items, scratch.margins.items) |*record, margin| record.margin = margin;
    }
    for (tape.rare_layouts.items) |*record| {
        const declared = scratch.roleOf(record).declared orelse continue;
        record.clear = declared.clear;
        record.display = declared.display;
        record.contain = declared.contain;
    }
}

/// What element `n` declares of its position, from the records alone, which
/// are in the order of their elements.
fn declaredPosition(positions: *const position.Scratch, n: u32) style.Position {
    const found = std.sort.binarySearch(Tape.Position, positions.records.items, n, orderPosition) orelse return .static;
    return positions.records.items[found].position;
}

fn orderPosition(n: u32, record: Tape.Position) std.math.Order {
    return std.math.order(n, record.node);
}

/// Whether an element of `display` is a block container that starts a block
/// formatting context, which a container of columns is (css-multicol-1 §3).
fn isBlockContainer(display: style.Display) bool {
    return switch (display) {
        .flow_root, .inline_block, .table_cell, .table_caption => true,
        else => false,
    };
}

/// Whether the element of `record`, whose `display` is `inline`, is a block all
/// the same: a float, one out of flow, or one on no line of a paragraph
/// (css-display-3 §2.7).
fn isBlockified(tape: *const Tape, record: *const Tape.RareLayout) bool {
    if (record.display != .@"inline") return false;
    if (record.float != .none) return true;
    if (tape.positionScratch()) |positions| if (declaredPosition(positions, record.node).isOutOfFlow()) return true;
    var at = record.node;
    while (at != 0) {
        at = tape.nodes.items(.parent)[at];
        if (position.isParagraphBox(tape, at)) return false;
        const display = position.rareLayoutOf(tape, at).display;
        if (display != .flex and display != .contents and !display.isInlineBox()) break;
    }
    return true;
}
