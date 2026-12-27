//! The clamp points of css-overflow-4 §5.3: where the content that a block
//! with a `line-clamp` shows ends. `Rounds` lays a tape out until its clamps
//! are settled: `settle` finds the point of each such block from the layout of
//! all its content, and takes the boxes that follow the point out of the layout
//! after it, which `restore` puts back.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Tape = @import("../Tape.zig");
const style = @import("../style.zig");
const text_element = @import("../text/element.zig");
const Strut = @import("block.zig").Strut;
const flows = @import("flows.zig");
const inline_layout = @import("inline.zig");
const position = @import("position.zig");
const ruby = @import("ruby.zig");

/// Where the content that a block shows ends (css-overflow-4 §5.3.1).
pub const Point = struct {
    /// The block.
    owner: u32,
    /// How many lines of its formatting context come before the point.
    lines: u32,
    /// The first element after the point.
    first: u32,
    /// Whether a line comes right before it, which then ends in the block's
    /// ellipsis (css-overflow-4 §4.2).
    is_after_line: bool,
};

/// What a tape keeps between `settle` and the layout after it.
pub const Scratch = struct {
    /// The points of the last `settle`, in declaration order of their blocks.
    points: std.ArrayList(Point) = .empty,
    /// The records the tape declared, while its own hold what `settle` hides.
    records: std.ArrayList(Tape.RareLayout) = .empty,
    /// The elements that make no box in the next layout, in declaration order.
    changes: std.ArrayList(Change) = .empty,
    /// The widths of the blocks whose content gives them theirs.
    widths: std.ArrayList(Width) = .empty,
    /// The rectangles of the tape, while it stands in the flow of a block.
    rects: std.ArrayList(geometry.Rect) = .empty,
    /// The rectangles that the last layout left the elements of the view.
    last_rects: std.ArrayList(geometry.Rect) = .empty,
    /// Whether the next layout is of the content before the points alone.
    is_applied: bool = false,
    /// Whether the tape was laid out since the last `settle`.
    is_fresh: bool = true,
    /// Whether the next layout balances lines before an `auto` point, which may
    /// then no longer fit.
    is_rebalanced: bool = false,

    const Change = struct { node: u32, display: style.Display };
    /// The size of a block along its lines, which `is_height` says is its height
    /// in the flow of the tape.
    const Width = struct { node: u32, declared: style.Sizing, is_height: bool };

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.points.deinit(gpa);
        scratch.records.deinit(gpa);
        scratch.changes.deinit(gpa);
        scratch.widths.deinit(gpa);
        scratch.rects.deinit(gpa);
        scratch.last_rects.deinit(gpa);
        scratch.* = undefined;
    }

    /// Forgets the points, as a layout of the whole tape starts with all of
    /// its content.
    pub fn start(scratch: *Scratch) void {
        if (scratch.is_applied) return;
        scratch.points.clearRetainingCapacity();
        scratch.is_fresh = true;
        scratch.is_rebalanced = false;
    }

    /// The point of block `owner`, or null where it shows all of its content.
    pub fn pointOf(scratch: *const Scratch, owner: u32) ?*const Point {
        const found = std.sort.binarySearch(Point, scratch.points.items, owner, orderPoint) orelse return null;
        return &scratch.points.items[found];
    }

    fn orderPoint(owner: u32, point: Point) std.math.Order {
        return std.math.order(owner, point.owner);
    }
};

/// The layouts of a tape that has a clamp, for one space.
pub const Rounds = struct {
    /// Whether the texts were counted since the clamp points last moved.
    is_counted: bool = false,

    /// Whether `tape`, just laid out at `scale` in frame `frame`, has to be laid
    /// out again: a text has another height than its clamp leaves it, or a clamp
    /// point moved. The caller calls `restore` after the last layout.
    pub fn next(rounds: *Rounds, system: anytype, gpa: Allocator, tape: *Tape, scale: f32, frame: u32) @TypeOf(system.*).Error!bool {
        if (!rounds.is_counted) {
            rounds.is_counted = true;
            if (!try text_element.isClampSettled(system, gpa, tape, scale, frame)) return true;
        }
        if (!try settle(system, gpa, tape, scale, frame)) return false;
        rounds.is_counted = false;
        return true;
    }
};

/// Whether the layout of `tape` running now is of all its content, before
/// `settle` finds its clamp points. Its lines are balanced only after that
/// (css-overflow-4 §5.3).
pub fn isUnsettled(tape: *const Tape) bool {
    for (tape.rare_layouts.items) |record| {
        if (record.marks.is_clamped) break;
    } else return false;
    const scratch = tape.layout_scratch.?.clamp orelse return true;
    return scratch.is_fresh;
}

/// Finds the clamp point of each block of `tape`, which was laid out at
/// `scale` with all of its content, and returns whether it has to be laid out
/// again without what follows them, as it then is until `restore`.
fn settle(system: anytype, gpa: Allocator, tape: *Tape, scale: f32, frame: u32) @TypeOf(system.*).Error!bool {
    const layout_scratch = tape.layout_scratch orelse return false;
    var has_block = false;
    for (tape.rare_layouts.items) |record| has_block = has_block or record.marks.is_clamped;
    if (!has_block) return false;
    const scratch = layout_scratch.clamp.?;
    if (scratch.is_rebalanced) return lower(system, gpa, tape, scale, frame);
    if (!scratch.is_fresh) return false;
    scratch.is_fresh = false;
    scratch.changes.clearRetainingCapacity();
    assert(scratch.points.items.len == 0);
    const owned = layout_scratch.gpa;
    const ends = tape.nodes.items(.end);
    var is_changed = false;
    var has_auto = false;
    for (tape.rare_layouts.items) |record| {
        if (!record.marks.is_clamped or !holdsFlow(tape, record.node)) continue;
        const clamp = clampOf(tape, record.node);
        has_auto = has_auto or clamp.is_auto;
        const point = try pointIn(system, gpa, tape, record.node, clamp, scale, frame) orelse continue;
        try scratch.points.append(owned, point);
        is_changed = is_changed or clamp.is_auto;
        // A block inside what another one hides is hidden with it.
        if (scratch.changes.items.len != 0 and record.node < ends[scratch.changes.last().?.node]) continue;
        try hideAfter(scratch, owned, tape, point);
    }
    const is_unbalanced = holdsUnbalanced(tape);
    if (scratch.changes.items.len == 0 and !is_changed and !is_unbalanced) return false;
    scratch.is_rebalanced = has_auto and is_unbalanced;
    try apply(scratch, owned, tape);
    return true;
}

/// Moves each `auto` point of `tape` up to where the content before it fits,
/// now that its lines are balanced, and returns whether one moved. It applies
/// them as `settle` does.
noinline fn lower(system: anytype, gpa: Allocator, tape: *Tape, scale: f32, frame: u32) @TypeOf(system.*).Error!bool {
    const layout_scratch = tape.layout_scratch.?;
    const scratch = layout_scratch.clamp.?;
    var is_changed = false;
    for (tape.rare_layouts.items) |record| {
        if (!record.marks.is_clamped or !holdsFlow(tape, record.node)) continue;
        var clamp = clampOf(tape, record.node);
        if (!clamp.is_auto) continue;
        const at = std.sort.lowerBound(Point, scratch.points.items, record.node, Scratch.orderPoint);
        const is_known = at < scratch.points.items.len and scratch.points.items[at].owner == record.node;
        if (is_known) clamp.lines = @intCast(scratch.points.items[at].lines);
        const point = try pointIn(system, gpa, tape, record.node, clamp, scale, frame) orelse continue;
        if (!is_known) {
            try scratch.points.insert(layout_scratch.gpa, at, point);
        } else if (point.lines < scratch.points.items[at].lines) {
            scratch.points.items[at] = point;
        } else continue;
        is_changed = true;
    }
    scratch.is_rebalanced = is_changed;
    if (!is_changed) return false;
    restore(tape);
    scratch.changes.clearRetainingCapacity();
    const ends = tape.nodes.items(.end);
    for (scratch.points.items) |point| {
        if (scratch.changes.items.len != 0 and point.owner < ends[scratch.changes.last().?.node]) continue;
        try hideAfter(scratch, layout_scratch.gpa, tape, point);
    }
    try apply(scratch, layout_scratch.gpa, tape);
    return true;
}

/// The clamp point of block `owner` of `tape`, laid out whole, or null where it
/// shows all of its content. The tape stands in the flow of the block for it.
fn pointIn(system: anytype, gpa: Allocator, tape: *Tape, owner: u32, clamp: style.text_wrap.Clamp, scale: f32, frame: u32) @TypeOf(system.*).Error!?Point {
    const lines: flows.Lines = .of(tape, owner);
    const layout_scratch = tape.layout_scratch.?;
    const kept = &layout_scratch.clamp.?.rects;
    kept.clearRetainingCapacity();
    if (!lines.isPlain()) {
        try kept.appendSlice(layout_scratch.gpa, tape.nodes.items(.rect));
        flows.turnTo(tape, lines.mode, .{});
    }
    defer if (!lines.isPlain()) {
        flows.turnTo(tape, lines.frame, .{});
        @memcpy(tape.nodes.items(.rect), kept.items);
    };
    var walk: Walk(@TypeOf(system)) = .init(system, gpa, tape, owner, clamp, scale, frame);
    return walk.find();
}

/// Whether a paragraph of `tape` waits for its clamp point to be balanced.
fn holdsUnbalanced(tape: *const Tape) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    for (paragraphs.kept.items[0..tape.declaredParagraphs().len]) |*kept| {
        if (kept.lines.is_unbalanced) return true;
    }
    return false;
}

/// The `line-clamp` of element `n` of `tape`, marked `is_clamped`.
fn clampOf(tape: *const Tape, n: u32) style.text_wrap.Clamp {
    const paragraphs = tape.paragraphScratch() orelse return .unset;
    return paragraphs.clampOf(n);
}

/// What shows of float `n` of `tape` in the view's coordinates: all before the
/// end of the content box of the block with a `line-clamp` that it floats in
/// (css-overflow-4 §5.3.1). Null for a float in no such one.
pub fn shownOf(tape: *const Tape, n: u32) ?geometry.Rect {
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    var around = parents[n];
    while (around != 0 and !position.hasOwnLines(tape, around)) around = parents[around];
    if (!position.rareLayoutOf(tape, around).marks.is_clamped or !holdsFlow(tape, around)) return null;
    const rect = nodes.items(.rect)[around];
    const padding = nodes.items(.layout)[around].padding;
    // No edge is so far that adding one to it loses a fraction of a pixel.
    const far = 1 << 17;
    return switch (tape.modeOf(around)) {
        .horizontal_tb => .{ .x = -far, .y = rect.y + rect.h - padding.bottom - far, .w = 2 * far, .h = far },
        .vertical_rl, .sideways_rl => .{ .x = rect.x + padding.left, .y = -far, .w = far, .h = 2 * far },
        .vertical_lr, .sideways_lr => .{ .x = rect.x + rect.w - padding.right - far, .y = -far, .w = far, .h = 2 * far },
    };
}

/// Readies `tape`, which has a clamp, for its first layout in a space. A clamp
/// counts the rows of a text at the width in its rectangle before the layout
/// writes it, so each element starts with the one that the last layout left in
/// its place, or with an empty one. The caller calls `restore` after the last
/// layout.
pub fn begin(tape: *Tape) Allocator.Error!void {
    const layout_scratch = tape.layout_scratch.?;
    const scratch = layout_scratch.clamp orelse made: {
        const made = try layout_scratch.gpa.create(Scratch);
        made.* = .{};
        layout_scratch.clamp = made;
        break :made made;
    };
    const rects = tape.nodes.items(.rect);
    const last = &scratch.last_rects;
    try last.ensureTotalCapacity(layout_scratch.gpa, rects.len);
    const len = @min(rects.len, last.items.len);
    @memcpy(rects[0..len], last.items[0..len]);
    @memset(rects[len..], .{});
}

/// Puts back what `settle` took out of the layout of `tape`, and keeps the
/// rectangles for the next `begin`.
pub fn restore(tape: *Tape) void {
    const scratch = tape.layout_scratch.?.clamp.?;
    scratch.last_rects.clearRetainingCapacity();
    scratch.last_rects.appendSliceAssumeCapacity(tape.nodes.items(.rect));
    if (!scratch.is_applied) return;
    scratch.is_applied = false;
    std.mem.swap(std.ArrayList(Tape.RareLayout), &tape.rare_layouts, &scratch.records);
    // The layout noted in its records what it added to the padding.
    var at: usize = 0;
    for (tape.rare_layouts.items) |*record| {
        while (scratch.records.items[at].node < record.node) at += 1;
        record.padding_added = scratch.records.items[at].padding_added;
    }
    const layouts = tape.nodes.items(.layout);
    for (scratch.widths.items) |width| {
        (if (width.is_height) &layouts[width.node].height else &layouts[width.node].width).* = width.declared;
    }
    scratch.widths.clearRetainingCapacity();
}

/// Swaps the records of `tape` for ones that give each element of `changes`
/// the `display` it names there.
fn apply(scratch: *Scratch, gpa: Allocator, tape: *Tape) Allocator.Error!void {
    const declared = tape.rare_layouts.items;
    scratch.records.clearRetainingCapacity();
    try scratch.records.ensureTotalCapacity(gpa, declared.len + scratch.changes.items.len);
    var at: usize = 0;
    for (scratch.changes.items) |change| {
        while (at < declared.len and declared[at].node < change.node) : (at += 1) scratch.records.appendAssumeCapacity(declared[at]);
        var record: Tape.RareLayout = .{ .node = change.node };
        if (at < declared.len and declared[at].node == change.node) {
            record = declared[at];
            at += 1;
        }
        record.display = change.display;
        scratch.records.appendAssumeCapacity(record);
    }
    scratch.records.appendSliceAssumeCapacity(declared[at..]);
    std.mem.swap(std.ArrayList(Tape.RareLayout), &tape.rare_layouts, &scratch.records);
    // What is hidden still counts in the width that the content gives
    // (css-overflow-4 §5.3).
    const nodes = tape.nodes.slice();
    const layouts = nodes.items(.layout);
    for (scratch.points.items) |point| {
        const layout = &layouts[point.owner];
        const lines: flows.Lines = .of(tape, point.owner);
        const is_height = lines.mode.isOrthogonal(lines.frame);
        const width = if (is_height) &layout.height else &layout.width;
        switch (width.*) {
            .fit, .min_content, .max_content, .fit_content => {},
            .grow, .fixed, .percent => continue,
        }
        try scratch.widths.append(gpa, .{ .node = point.owner, .declared = width.*, .is_height = is_height });
        const rect = nodes.items(.rect)[point.owner];
        const extra = if (is_height) layout.padding.top + layout.padding.bottom else layout.padding.left + layout.padding.right;
        const is_content = position.rareLayoutOf(tape, point.owner).box_sizing == .content_box;
        width.* = .{ .fixed = (if (is_height) rect.h else rect.w) - if (is_content) extra else 0 };
    }
    scratch.is_applied = true;
}

/// Notes the boxes of `tape` that follow `point` in its block: each one in
/// flow, each float, and what is inside them but the boxes out of flow whose
/// containing block is none of them.
fn hideAfter(scratch: *Scratch, gpa: Allocator, tape: *const Tape, point: Point) Allocator.Error!void {
    const ends = tape.nodes.items(.end);
    var n = point.first;
    while (n < ends[point.owner]) : (n = ends[n]) {
        if (inline_layout.isOutOfFlow(tape, n)) continue;
        try hide(scratch, gpa, tape, n, n);
    }
}

/// Hides element `n` of `tape`, which is `top`, the outermost box hidden, or
/// inside it.
fn hide(scratch: *Scratch, gpa: Allocator, tape: *const Tape, n: u32, top: u32) Allocator.Error!void {
    const ends = tape.nodes.items(.end);
    if (!holdsShown(tape, n, top)) return scratch.changes.append(gpa, .{ .node = n, .display = .none });
    try scratch.changes.append(gpa, .{ .node = n, .display = .contents });
    var c = n + 1;
    while (c < ends[n]) : (c = ends[c]) {
        if (inline_layout.isOutOfFlow(tape, c) and isShown(tape, c, top)) continue;
        try hide(scratch, gpa, tape, c, top);
    }
}

/// Whether a box out of flow inside element `n` stays, though `top` around it
/// is hidden.
fn holdsShown(tape: *const Tape, n: u32, top: u32) bool {
    const end = tape.nodes.items(.end)[n];
    for (tape.declaredPositions()) |record| {
        if (record.node > n and record.node < end and inline_layout.isOutOfFlow(tape, record.node) and isShown(tape, record.node, top)) return true;
    }
    return false;
}

fn isShown(tape: *const Tape, n: u32, top: u32) bool {
    const scratch = tape.positionScratch().?;
    const around = position.containerAround(scratch, tape, n, scratch.positionOf(n)) orelse return true;
    return around < top;
}

/// The walk over the content of one block, laid out whole, that meets each
/// clamp opportunity in turn (css-overflow-4 §5.3.1): the block's start, each
/// place between two lines and each place between two blocks in flow.
fn Walk(comptime System: type) type {
    return struct {
        system: System,
        gpa: Allocator,
        tape: *Tape,
        nodes: std.MultiArrayList(Tape.Element).Slice,
        owner: u32,
        scale: f32,
        frame: u32,
        /// The most lines before the point.
        most: u32,
        /// The bottom of the block's content box, which an `auto` point keeps
        /// the content above.
        limit: f32,
        lines: u32 = 0,
        is_after_line: bool = false,
        /// The last opportunity met, before which the content fits.
        last: Point,
        /// The point, once it is found.
        found: ?Point = null,

        const Self = @This();
        const Error = std.meta.Child(System).Error;

        fn init(system: System, gpa: Allocator, tape: *Tape, owner: u32, clamp: style.text_wrap.Clamp, scale: f32, frame: u32) Self {
            const nodes = tape.nodes.slice();
            const rect = nodes.items(.rect)[owner];
            return .{
                .system = system,
                .gpa = gpa,
                .tape = tape,
                .nodes = nodes,
                .owner = owner,
                .scale = scale,
                .frame = frame,
                .most = clamp.most(),
                .limit = if (clamp.is_auto) rect.y + rect.h - nodes.items(.layout)[owner].padding.bottom else std.math.inf(f32),
                .last = .{ .owner = owner, .lines = 0, .first = owner + 1, .is_after_line = false },
            };
        }

        /// The point of the block, or null where it shows all of its content.
        fn find(w: *Self) Error!?Point {
            var flow: Flow = .{ .y = w.nodes.items(.rect)[w.owner].y + w.nodes.items(.layout)[w.owner].padding.top, .is_empty = false };
            try w.visitContent(w.owner, &flow);
            if (w.found == null and !w.fits(w.owner, flow)) w.found = w.last;
            return w.found;
        }

        /// Walks the content of block `n`, which starts at `flow`, and leaves in
        /// `flow` where it ends.
        fn visitContent(w: *Self, n: u32, flow: *Flow) Error!void {
            if (w.tape.paragraphScratch()) |paragraphs| if (paragraphs.paragraphOfNode(n)) |p| {
                const kept = &paragraphs.kept.items[p];
                const lines = &kept.lines;
                const top = flow.y;
                for (lines.lines.items, 1..) |line, count| {
                    if (line.height == 0) continue;
                    const under = if (lines.rubies.items.len != 0) ruby.roomUnder(lines, kept.shaped.boxes.items, line) else 0;
                    w.addLine(flow, top + (line.top + line.height + under) / w.scale);
                    if (count < lines.natural_count) w.offer(n, flow.*, w.nodes.items(.end)[n]);
                    if (w.found != null) return;
                }
                return;
            };
            var has_before = false;
            try w.visitChildren(n, n, flow, &has_before);
        }

        /// Walks the children of `n`, which is `block` or an element inside it
        /// that makes no box, and notes in `has_before` whether a box in flow of
        /// `block` came before.
        fn visitChildren(w: *Self, n: u32, block: u32, flow: *Flow, has_before: *bool) Error!void {
            const ends = w.nodes.items(.end);
            var c = n + 1;
            var before = c;
            while (c < ends[n]) : (c = ends[c]) {
                const record = position.rareLayoutOf(w.tape, c);
                if (record.display == .contents) {
                    try w.visitChildren(c, block, flow, has_before);
                    before = ends[c];
                    continue;
                }
                if (record.display == .none or record.float != .none or inline_layout.isOutOfFlow(w.tape, c)) continue;
                // A box out of flow between two blocks follows the opportunity.
                if (has_before.*) w.offer(block, flow.*, before);
                if (w.found != null) return;
                try w.visitBox(c, record, flow);
                if (w.found != null) return;
                has_before.* = true;
                before = ends[c];
            }
        }

        /// Walks block `n`, in flow after `flow`.
        fn visitBox(w: *Self, n: u32, record: Tape.RareLayout, flow: *Flow) Error!void {
            const rect = w.nodes.items(.rect)[n];
            if (w.nodes.items(.kind)[n] == .text) {
                const rows = try text_element.rowsOf(w.system, w.gpa, w.tape, n, w.scale, w.frame, true);
                for (1..rows + 1) |count| {
                    w.addLine(flow, rect.y + rect.h * @as(f32, @floatFromInt(count)) / @as(f32, @floatFromInt(rows)));
                    if (count < rows) w.offer(w.nodes.items(.parent)[n], flow.*, w.nodes.items(.end)[n]);
                    if (w.found != null) return;
                }
                return;
            }
            const width = w.widthAround(n);
            const top = marginOf(w.tape, record, .top, width);
            const padding = w.nodes.items(.layout)[n].padding;
            const is_inside = !position.hasOwnLines(w.tape, n) and holdsFlow(w.tape, n);
            const joins = is_inside and padding.top == 0;
            var inner: Flow = .{ .y = rect.y + padding.top, .is_empty = false };
            if (joins) {
                inner = .{ .y = flow.y, .strut = flow.strut };
                inner.strut.add(top);
            }
            if (is_inside) {
                const start = inner;
                // The lines of a paragraph stand below the margins before it.
                if (isParagraph(w.tape, n)) inner = .{ .y = rect.y + padding.top, .is_empty = false };
                w.is_after_line = w.is_after_line and joins;
                try w.visitContent(n, &inner);
                if (w.found != null) return;
                if (isParagraph(w.tape, n) and !w.is_after_line) inner = start;
            }
            if (inner.is_empty and rect.h == 0) {
                flow.strut = inner.strut;
                flow.strut.add(marginOf(w.tape, record, .bottom, width));
                w.is_after_line = false;
                return;
            }
            if (!is_inside or inner.is_empty) w.is_after_line = false;
            flow.* = w.close(n, record, inner);
        }

        fn addLine(w: *Self, flow: *Flow, bottom: f32) void {
            w.lines += 1;
            w.is_after_line = true;
            flow.* = .{ .y = bottom, .is_empty = false };
        }

        /// Notes the opportunity after `flow` in block `n`, before element
        /// `first`.
        fn offer(w: *Self, n: u32, flow: Flow, first: u32) void {
            if (!w.fits(n, flow)) {
                w.found = w.last;
                return;
            }
            w.last = .{ .owner = w.owner, .lines = w.lines, .first = first, .is_after_line = w.is_after_line };
            if (w.lines >= w.most) w.found = w.last;
        }

        /// Whether the content fits in the block when it ends after `flow` in
        /// block `n`, in the blocks around it that end with it.
        fn fits(w: *const Self, n: u32, flow: Flow) bool {
            if (w.limit == std.math.inf(f32)) return true;
            var end = flow;
            var at = n;
            while (at != w.owner) : (at = w.nodes.items(.parent)[at]) {
                const record = position.rareLayoutOf(w.tape, at);
                if (record.display != .contents) end = w.close(at, record, end);
            }
            return end.y + end.strut.collapsed() <= w.limit + tolerance;
        }

        /// Where the flow around block `n` goes on when its content ends at
        /// `inner` (CSS 2.2 §8.3.1 and §10.6.3).
        fn close(w: *const Self, n: u32, record: Tape.RareLayout, inner: Flow) Flow {
            const rect = w.nodes.items(.rect)[n];
            const layout = &w.nodes.items(.layout)[n];
            const margin: Strut = .of(marginOf(w.tape, record, .bottom, w.widthAround(n)));
            if (w.isDefinite(n)) return .{ .y = rect.y + rect.h, .strut = margin, .is_empty = false };
            const is_inside = !position.hasOwnLines(w.tape, n) and holdsFlow(w.tape, n);
            if (!is_inside) return .{ .y = rect.y + rect.h, .strut = margin, .is_empty = false };
            const joins = layout.padding.bottom == 0;
            const natural = @max(inner.y + (if (joins) 0 else inner.strut.collapsed() + layout.padding.bottom) - rect.y, 0);
            const height = w.held(n, record, natural);
            var strut = if (joins and height == natural) inner.strut else Strut.empty;
            strut.join(margin);
            return .{ .y = rect.y + height, .strut = strut, .is_empty = false };
        }

        /// `height` between the least and the most height of element `n`.
        fn held(w: *const Self, n: u32, record: Tape.RareLayout, height: f32) f32 {
            const layout = &w.nodes.items(.layout)[n];
            const extra = if (record.box_sizing == .content_box) layout.padding.top + layout.padding.bottom else 0;
            const fit: @FieldType(style.Sizing, "fit") = switch (layout.height) {
                .fit => |fit| fit,
                else => .{},
            };
            const most = if (w.lengthOf(n, record.max_height)) |length| length + extra else fit.max;
            const least = if (w.lengthOf(n, record.min_height)) |length| length + extra else fit.min;
            return @max(@min(height, most), least);
        }

        /// The limit `length` of the height of element `n`, or null where it is
        /// none, as a share of a height that content gives is.
        fn lengthOf(w: *const Self, n: u32, length: style.Length) ?f32 {
            return switch (length) {
                .fixed => |value| value,
                .percent => |fraction| {
                    const around = w.nodes.items(.parent)[n];
                    if (!w.isDefinite(around)) return null;
                    const padding = w.nodes.items(.layout)[around].padding;
                    return fraction * (w.nodes.items(.rect)[around].h - padding.top - padding.bottom);
                },
                .auto, .min_content, .max_content, .fit_content => null,
            };
        }

        /// Whether the height of block `n` is another than its content gives it.
        fn isDefinite(w: *const Self, n: u32) bool {
            return switch (w.nodes.items(.layout)[n].height) {
                .fixed => true,
                .percent => n == 0 or w.isDefinite(w.nodes.items(.parent)[n]),
                else => false,
            };
        }

        fn widthAround(w: *const Self, n: u32) f32 {
            const around = w.nodes.items(.parent)[n];
            const padding = w.nodes.items(.layout)[around].padding;
            return w.nodes.items(.rect)[around].w - padding.left - padding.right;
        }
    };
}

/// Whether element `n` of `tape` breaks its content into blocks or lines that
/// a clamp ends: a block container, or a paragraph, whose content is lines
/// whatever its `display`. A container of columns ends none (css-overflow-4
/// §5.3).
fn holdsFlow(tape: *const Tape, n: u32) bool {
    if (tape.columnScratch()) |columns| if (columns.containerAt(n) != null) return false;
    return position.isBlockContainer(tape, n) or isParagraph(tape, n);
}

fn isParagraph(tape: *const Tape, n: u32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    return paragraphs.paragraphOfNode(n) != null;
}

/// A place in block flow: the bottom of the last border edge or line above it,
/// and the margins that adjoin it.
const Flow = struct {
    y: f32,
    strut: Strut = .empty,
    /// Whether nothing of the block that the flow is in stands above it.
    is_empty: bool = true,
};

/// What rounding to device pixels may add to the height of content that fits,
/// in logical pixels.
const tolerance = 1.0 / 64.0;

/// The margin of `record` above or below, in a containing block `width` wide.
fn marginOf(tape: *const Tape, record: Tape.RareLayout, comptime side: enum { top, bottom }, width: f32) f32 {
    return switch (@field(record.margin, @tagName(side))) {
        .fixed => |value| value,
        .percent => |fraction| fraction * width + if (tape.lengthsOf(&record)) |lengths| @field(lengths.marginIn(width), @tagName(side)) else 0,
        .auto, .min_content, .max_content, .fit_content => 0,
    };
}
