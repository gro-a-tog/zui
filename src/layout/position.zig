//! Positioning by css-position-3, and the order a stacking context paints in
//! by CSS 2.2 Appendix E. `run` lays out the elements in flow, then each
//! `absolute` and `fixed` one against its containing block (CSS 2.2 §10.3.7
//! and §10.6.4). `plan` writes the steps of paint, a nested view hands its
//! stacked elements to the view around it as `Lift`s, and `reach` hit-tests.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Strut = @import("block.zig").Strut;
const css_float = @import("float.zig");
const css_table = @import("table.zig");
const inline_layout = @import("inline.zig");
const clamp = @import("clamp.zig");
const LineCache = @import("../text/LineCache.zig");
const wrap = @import("../text/wrap.zig");
const layout = @import("../layout.zig");
const covering = @import("../scene/covering.zig");
const leaf_callback = @import("leaf_callback.zig");
const alignment = @import("alignment.zig");
const grid = @import("grid.zig");
const grid_area = @import("grid_area.zig");
const ratio = @import("ratio.zig");
const anchor = @import("../overlay/anchor.zig");
const block_item = @import("block_item.zig");
const css_anchor = @import("anchor.zig");
const scroll_origin = @import("scroll_origin.zig");
const column_anchor = @import("column_anchor.zig");
const flows = @import("flows.zig");
const fragments = @import("fragments.zig");
const text_element = @import("../text/element.zig");
const scene = @import("../scene.zig");
const scrollbar = @import("../scrollbar.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

/// An index into a list that names nothing.
pub const none = std.math.maxInt(u32);

/// What layout and restyles note of the elements that have a record.
const Noted = struct {
    /// How many records the last layout found.
    count: usize = 0,
    /// Written by layout where `run` finds that something reads it: the rectangle of
    /// each element before its edges moved to device pixels, from the corner of the
    /// part it was laid out in. Zero along an axis that a line placed it on.
    exact: std.ArrayList(Rect) = .empty,
    /// The elements that the last layout found a record for and a restyle took
    /// it from since, in declaration order. It may have put it in again.
    removed: std.ArrayList(u32) = .empty,
};

/// What a tape's elements declare of positioning and stacking, and what
/// layout and paint keep for them. Every list keeps its capacity, so that a
/// steady frame allocates nothing.
pub const Scratch = struct {
    /// The allocator the records were declared with, which layout and paint
    /// grow these lists with.
    gpa: Allocator,
    /// What the elements declared, in declaration order.
    records: std.ArrayList(Tape.Position) = .empty,
    /// What a sheet declares of css-anchor-position-1 for the elements, or null
    /// on a tape whose sheet names no anchor.
    anchors: ?*css_anchor.Declared = null,

    /// Written by layout: each element's index in `records`, or `none`. A
    /// restyle keeps it in step with `records`.
    index: std.ArrayList(u32) = .empty,
    noted: Noted = .{},
    /// Written by layout and by `plan`: whether an element of the tape may be
    /// a containing block by its transform or its filter, for which
    /// `containerAround` looks only then.
    has_containers: bool = false,
    /// Scratch of layout: the element whose padding box was the last
    /// containing block, or `none`, and that box, since most of a tape's
    /// boxes out of flow share one, which is in place before all of them.
    around: u32 = none,
    around_box: Rect = .{},
    /// Written by layout: the elements whose `display` is `none` and that
    /// are inside no other such element, in declaration order.
    hidden: std.ArrayList(u32) = .empty,
    /// Written by layout: the elements out of flow, in declaration order.
    outs: std.ArrayList(u32) = .empty,
    /// Written by layout: whether the tape has columns, which cut what is in
    /// flow before what is out of it is placed.
    is_cut: bool = false,
    /// What the last layout and `plan` met that few tapes have.
    met: Met = .none,
    /// Written by layout: the sticky elements, in declaration order.
    stickies: std.ArrayList(Sticky) = .empty,
    /// Scratch of layout: a part of the tape laid out on its own, the
    /// element of the tape each of its elements stands for, and for each
    /// element of the tape, how many elements of the part come before it.
    part: Tape = .empty,
    part_nodes: std.ArrayList(u32) = .empty,
    before: std.ArrayList(u32) = .empty,

    /// Written by paint: the steps of the last paint, in order.
    steps: std.ArrayList(Step) = .empty,
    /// Written by paint: each element's place in the order of the last
    /// paint, or `none` for one that paints nothing.
    rank: std.ArrayList(u32) = .empty,
    /// Scratch of paint: each element's clip, as an index into the tape's
    /// `clips` or a cell under `cell_mark`, and its index in `stacked`, or
    /// `none`.
    clip_of: std.ArrayList(u32) = .empty,
    member: std.ArrayList(u32) = .empty,
    /// Written by paint: whether `clip` cuts an element, as `cutOf` says.
    has_cuts: bool = false,
    /// Written by paint: whether that or a clip path keeps the pointer from
    /// some of an element.
    cuts_pointer: bool = false,
    /// Scratch of paint: the stacked elements in declaration order, their
    /// indices sorted by stacking context and level, and a stack that the
    /// walks push to and pop from.
    stacked: std.ArrayList(Stacked) = .empty,
    order: std.ArrayList(u32) = .empty,
    pending: std.ArrayList(u32) = .empty,
    /// Written by paint: the run of each anchored element in its view's
    /// segment, in declaration order.
    tops: std.ArrayList(Top) = .empty,
    /// Scratch of paint: the floats that a walk in flow set aside, which
    /// paint after the rest of that walk.
    floats: std.ArrayList(u32) = .empty,
    /// Scratch of paint: a stack of the children of the flex and grid
    /// containers that a walk is inside, each container's in the order
    /// that their `order` gives, and each element's place in the tape's
    /// order-modified document order.
    children: std.ArrayList(u32) = .empty,
    sequence: std.ArrayList(u32) = .empty,
    /// Written by the caller of `plan`: the outlines that `plan` writes a step
    /// for, in declaration order of their elements.
    outlines: std.ArrayList(Outline) = .empty,
    /// Scratch of paint: the steps of a walk in flow, and which of
    /// `outlines` it has met and not drawn.
    flowing: std.ArrayList(Step) = .empty,
    outlined: std.ArrayList(u32) = .empty,
    /// Scratch of paint: the elements that paint whole and the runs around a
    /// step of `flowing`, each with how many of `outlined` were met before it.
    wholes: std.ArrayList(struct {
        /// The element, or `none` for a run.
        node: u32,
        outlined: u32,
    }) = .empty,
    /// Written by paint: whether the last paint followed `plan` for a tape
    /// with nothing positioned, one with a float or an `order`, which hit
    /// testing then follows too.
    is_planned: bool = false,

    /// Written by the caller of `plan`: what the views mounted in the tape's
    /// slots hand to it, in declaration order of their slots, which `plan`
    /// orders among the tape's own stacked elements.
    proxies: std.ArrayList(Proxy) = .empty,
    /// Written by the caller of `plan`: whether the view is mounted in
    /// another, and not a window's root, which places every `fixed` element
    /// of its tape against the window and hands it to the view around it.
    is_nested: bool = false,
    /// Written by the caller of `plan`: whether the view hands the
    /// positioned elements and stacking contexts of its root's stacking
    /// context to the view around it, which it does when it is nested and
    /// its root makes no stacking context of its own.
    hands: bool = false,
    /// Written by the window: whether a view mounted in a slot of the tape
    /// handed it something at its last paint, which takes the tape to the
    /// order of `plan`.
    has_lifts: bool = false,
    /// Written by paint: whether an element of the tape has a background
    /// layer that `background-attachment` fixes to the window, for which the
    /// view lays out and paints again when the window has another size.
    has_fixed_layer: bool = false,
    /// Written by `run`, from its context: the window's size, which a
    /// `fixed` element of a nested view is placed against, or null for a
    /// root view, whose space is the window's.
    viewport: ?geometry.Size = null,
    /// Written by `run`: the space it laid the tape out in.
    space: layout.Space = .{ .width = std.math.inf(f32), .height = std.math.inf(f32) },
    /// Written by `run`: the inline boxes of paragraphs that are `relative`
    /// and that their insets move, whose runs paint reads the place of from
    /// the paragraph's lines. Sorted by element, each once.
    shifts: std.ArrayList(Shift) = .empty,
    /// Written by `plan`: what the view hands to the view around it, in
    /// the order of the steps `lift_open` and `forward` that name them.
    lifts: std.ArrayList(Lift) = .empty,
    /// Written by `plan`: each proxy's place in the order of the last
    /// paint, or `none` for one that paints elsewhere or nowhere.
    proxy_rank: std.ArrayList(u32) = .empty,

    pub const Met = bitpack struct(u8) {
        /// Written by layout: whether an outside marker stands out of flow, in an
        /// item that is no paragraph.
        has_marker: bool = false,
        /// Written by layout: whether an element is `fixed`.
        has_fixed: bool = false,
        /// Written by `plan`: whether an element may be a stacking context that
        /// contains no element out of flow inside it.
        has_open_context: bool = false,
        /// Written by `plan`: whether a step is a `group_open`.
        has_group: bool = false,
        /// Written by `plan`: whether the elements in flow paint in layers, as
        /// `isLayered` says.
        is_layered: bool = false,
        /// Written by layout: whether insets may move a `relative` element by a
        /// part of a device pixel.
        has_part_shift: bool = false,
        /// Written by `plan`: whether a `fixed` element stands in one that sticks or
        /// follows its anchor, and that does not contain it.
        leaves_sticky: bool = false,
        _: u1 = 0,

        pub const none: Met = .{};
    };

    pub fn deinit(scratch: *Scratch) void {
        const gpa = scratch.gpa;
        scratch.records.deinit(gpa);
        if (scratch.anchors) |anchors| {
            anchors.deinit();
            gpa.destroy(anchors);
        }
        scratch.index.deinit(gpa);
        scratch.noted.exact.deinit(gpa);
        scratch.noted.removed.deinit(gpa);
        scratch.hidden.deinit(gpa);
        scratch.outs.deinit(gpa);
        scratch.stickies.deinit(gpa);
        // The part borrows the layout scratch of the tape it is made from
        // while it is laid out, and holds none of its own.
        assert(scratch.part.layout_scratch == null);
        scratch.part.deinit(gpa);
        scratch.part_nodes.deinit(gpa);
        scratch.before.deinit(gpa);
        scratch.steps.deinit(gpa);
        scratch.rank.deinit(gpa);
        scratch.clip_of.deinit(gpa);
        scratch.member.deinit(gpa);
        scratch.stacked.deinit(gpa);
        scratch.order.deinit(gpa);
        scratch.pending.deinit(gpa);
        scratch.tops.deinit(gpa);
        scratch.floats.deinit(gpa);
        scratch.children.deinit(gpa);
        scratch.sequence.deinit(gpa);
        scratch.outlines.deinit(gpa);
        scratch.flowing.deinit(gpa);
        scratch.outlined.deinit(gpa);
        scratch.wholes.deinit(gpa);
        scratch.proxies.deinit(gpa);
        scratch.shifts.deinit(gpa);
        scratch.lifts.deinit(gpa);
        scratch.proxy_rank.deinit(gpa);
        scratch.* = undefined;
    }

    /// The lift that element `n` paints in by the last `plan`, as an index
    /// into `lifts`: the innermost element of the view's own that the view
    /// hands to the view around it with `n` inside it or `n` itself, or
    /// `none` when `n` paints in the view's own segment.
    pub fn liftOf(scratch: *const Scratch, ends: []const u32, n: u32) u32 {
        var found: u32 = none;
        // In declaration order, so that the last that holds `n` is the
        // innermost.
        for (scratch.lifts.items, 0..) |lift, i| {
            if (lift.node > n) break;
            if (lift.proxy == none and n < ends[lift.node]) found = @intCast(i);
        }
        return found;
    }

    /// Whether the view hands proxy `p` on to the view around it, by the
    /// last `plan`, which places it there and not here.
    pub fn isHanded(scratch: *const Scratch, p: u32) bool {
        for (scratch.lifts.items) |lift| {
            if (lift.proxy == p) return true;
        }
        return false;
    }

    /// Whether element `n` is inside an element whose `display` is `none`,
    /// or is one, by the last layout.
    pub fn isHidden(scratch: *const Scratch, ends: []const u32, n: u32) bool {
        return isAmongHidden(scratch.hidden.items, ends, n);
    }

    /// Adds to `stacked`, which has room, what each proxy from `first` on that
    /// comes before element `before` hands, unless it is hidden. Returns the
    /// next proxy.
    noinline fn stackProxies(scratch: *Scratch, ends: []const u32, first: usize, before: u32) usize {
        for (scratch.proxies.items[first..], first..) |*proxy, p| {
            if (proxy.node >= before) return p;
            if (scratch.isHidden(ends, proxy.node)) continue;
            scratch.stacked.appendAssumeCapacity(.{
                .node = proxy.node,
                .z = proxy.z,
                .is_context = false,
                .position = if (proxy.is_fixed) .fixed else .absolute,
                .proxy = @intCast(p),
            });
        }
        return scratch.proxies.items.len;
    }

    /// The record of element `n`, or null when it declared none. A pointer,
    /// since a copy costs each absolute box about fifty instructions a call.
    fn recordOf(scratch: *const Scratch, n: u32) ?*const Tape.Position {
        const at = scratch.index.items[n];
        return if (at == none) null else &scratch.records.items[at];
    }

    /// Has `index` name the record of each element that the last layout found
    /// one for, now that a restyle put one in for `node` or took it away. One
    /// that no layout has seen yet stays unnamed until the next. To take away
    /// one that was put in allocates nothing.
    pub noinline fn followRecord(scratch: *Scratch, tape: *const Tape, node: u32) Allocator.Error!void {
        const gpa = scratch.gpa;
        const records = scratch.records.items;
        const first = std.sort.lowerBound(Tape.Position, records, node, orderRecord);
        const is_put_in = first < records.len and records[first].node == node;
        if (is_put_in) try scratch.noted.removed.ensureTotalCapacity(gpa, records.len);
        // The last layout found nothing positioned, and wrote nothing then.
        if (is_put_in and records.len == 1 and scratch.noted.count == 0) try forgetRecords(scratch, tape.nodes.len);
        const index = scratch.index.items;
        // The view declared other elements since, which a layout follows.
        if (index.len != tape.nodes.len) return;
        const at = std.sort.lowerBound(u32, scratch.noted.removed.items, node, orderNode);
        const was_removed = at < scratch.noted.removed.items.len and scratch.noted.removed.items[at] == node;
        if (is_put_in) {
            if (was_removed) index[node] = @intCast(first);
        } else if (index[node] != none) {
            index[node] = none;
            if (!was_removed) try scratch.noted.removed.insert(gpa, at, node);
        }
        // A view that declares again what it declared before is not laid out,
        // so each element that had a record then has it by its new index.
        for (records[first..], first..) |*record, i| {
            if (index[record.node] != none) index[record.node] = @intCast(i);
        }
    }

    /// How element `n` is placed, as `run` last found it. Outside of what `run` does,
    /// `Tape.positionOf` answers, since `run` leaves out a tape that positions
    /// nothing.
    fn positionOf(scratch: *const Scratch, n: u32) style.Position {
        const record = scratch.recordOf(n) orelse return .static;
        return record.position;
    }

    /// The sticky element `n`, as an index into `stickies`, or null when it
    /// is not one.
    pub fn stickyOf(scratch: *const Scratch, n: u32) ?u32 {
        const index = std.sort.binarySearch(Sticky, scratch.stickies.items, n, orderSticky) orelse return null;
        return @intCast(index);
    }
};

/// An inline box and how far its insets move it.
pub const Shift = struct {
    node: u32,
    /// How far it moves on screen.
    by: Point,
};

/// Where the lines of paragraph box `paragraph` of `tape` start for element
/// `n` among its runs: at the corner of the content box, `inset` from the
/// box's in the flow of the lines, moved with each `relative` inline box around `n` (CSS 2.2 §9.4.3).
pub fn lineOrigin(tape: *const Tape, paragraph: u32, inset: Point, n: u32) Point {
    const box = tape.nodes.items(.rect)[paragraph];
    const by = if (hasShift(tape)) shiftAround(tape, paragraph, n) else Point{};
    const lines: flows.Lines = .of(tape, paragraph);
    if (!lines.isPlain()) {
        const corner = lines.cornerOf(box);
        const start = lines.vectorToTape(inset);
        return .{ .x = corner.x + start.x + by.x, .y = corner.y + start.y + by.y };
    }
    return .{ .x = box.x + inset.x + by.x, .y = box.y + inset.y + by.y };
}

/// Whether the last layout of `tape` moved a `relative` inline box.
pub inline fn hasShift(tape: *const Tape) bool {
    const scratch = tape.positionScratch() orelse return false;
    return scratch.shifts.items.len != 0;
}

/// How far the `relative` inline boxes around element `n` among the runs of
/// paragraph box `paragraph` of `tape` move it.
pub fn shiftAround(tape: *const Tape, paragraph: u32, n: u32) Point {
    var by: Point = .{};
    const scratch = tape.positionScratch() orelse return by;
    // A view that positions nothing any more is laid out without `run`.
    if (scratch.records.items.len == 0) return by;
    const ends = tape.nodes.items(.end);
    for (scratch.shifts.items) |shift| {
        if (shift.node <= paragraph or shift.node > n or ends[shift.node] <= n) continue;
        by.x += shift.by.x;
        by.y += shift.by.y;
    }
    return if (frameOf(tape)) |frame| flows.vectorBetween(by, .horizontal_tb, frame) else by;
}

/// The flow that `tape`, which has a vertical element, is in, or null for any
/// other tape.
fn frameOf(tape: *const Tape) ?style.WritingMode {
    const scratch = tape.layout_scratch orelse return null;
    return if (scratch.apart.has_modes) scratch.flows.?.frame else null;
}

/// A positioned element or a stacking context of a view mounted in a slot,
/// which that view hands to the view around it to order among its own.
pub const Proxy = struct {
    /// The slot, as an index into the tape's `nodes`.
    node: u32,
    /// Its level.
    z: i32,
    /// Whether it is `fixed`, which no clip of the tape applies to.
    is_fixed: bool,
    /// The segment that holds what it paints, and where that segment's
    /// origin is in the coordinates of the view the slot mounts.
    segment: u32,
    origin: Point,
    /// Along which axes a `fixed` element keeps its static position, since
    /// both its insets there are `auto`.
    is_static: [2]bool = .{ false, false },
    /// Its index among what the mounted view hands, which hit testing
    /// follows into that view.
    hand: u32,
};

/// What a view hands to the view around it: one of its own stacked
/// elements, with what is inside it, or a proxy that it hands on.
pub const Lift = struct {
    /// The element, or for a proxy its slot, as an index into `nodes`.
    node: u32,
    /// The proxy, as an index into `Scratch.proxies`, or `none` for an
    /// element of the view's own.
    proxy: u32,
    /// Its level.
    z: i32,
    /// Whether it is `fixed`, and along which axes it keeps its static
    /// position, as `Proxy` says.
    is_fixed: bool = false,
    is_static: [2]bool = .{ false, false },
};

/// The run an anchored element paints in, which src/scene.zig composes
/// above every view.
pub const Top = struct {
    /// The element, as an index into the tape's `nodes`.
    node: u32,
    /// Its run, as an index into the segment's `clips`.
    run: u32,
};

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

fn orderSticky(node: u32, sticky: Sticky) std.math.Order {
    return std.math.order(node, sticky.node);
}

fn orderNode(node: u32, other: u32) std.math.Order {
    return std.math.order(node, other);
}

fn orderRecord(node: u32, record: Tape.Position) std.math.Order {
    return std.math.order(node, record.node);
}

fn orderShift(node: u32, shift: Shift) std.math.Order {
    return std.math.order(node, shift.node);
}

fn orderParagraph(node: u32, paragraph: Tape.Paragraph) std.math.Order {
    return std.math.order(node, paragraph.node);
}

fn orderRareLayout(node: u32, flexbox: Tape.RareLayout) std.math.Order {
    return std.math.order(node, flexbox.node);
}

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
}

/// What a scroll needs to move a sticky element, or one that follows its
/// anchor as `follow` says. Each inset of a sticky one that is not `auto`
/// keeps the element's edge at least that far inside the content box of the
/// nearest scroll container around it, as the content scrolls, and the
/// element never leaves its containing block (css-position-3 §3.4).
pub const Sticky = struct {
    /// The element, as an index into the tape's `nodes`.
    node: u32,
    /// The scroll container whose scroll moves it, as an index into the
    /// tape's `clips`, or `none` when no element around it scrolls, and the
    /// space its view lays out in is its scrollport.
    clip: u32,
    /// The padding of that scroll container, which the element keeps out of.
    padding: geometry.Edges = .{},
    /// The nearest sticky element around it in that scroll container, as an
    /// index into the tape's `nodes`, or `none`. It takes this one along.
    outer: u32 = none,
    /// The nearest that is its containing block or around that, which takes
    /// `bounds` along too, or `none`.
    block_outer: u32 = none,
    inset: style.Inset,
    /// What each `percent` inset adds, as `style.Lengths.inset` keeps a
    /// `calc()` of a length and a percentage, and what gives one in its
    /// place.
    offsets: geometry.Edges = .{},
    calculations: style.CalculatedSides = .{},
    /// Its border box as it lies in flow, in the view's coordinates.
    rect: Rect,
    /// The content box of its containing block less the element's margins, which
    /// it does not leave.
    bounds: Rect,
    /// What moves an element that stands against an anchor which scrolls, for
    /// which the fields but `node` say nothing.
    follow: ?css_anchor.Follow = null,

    /// How far the element moves, on device pixels at `scale`, when its
    /// scrollport is `port` and the content is scrolled by `scroll`, which
    /// moves the element's place up and to the left by as much. A percent
    /// inset is of the scrollport. Where `top` and `bottom` would both move
    /// it, `top` wins, and `left` wins over `right`.
    pub fn offset(sticky: *const Sticky, port: Rect, scroll: Point, scale: f32) Point {
        if (sticky.calculations.isAny()) return sticky.calculatedOffset(port, scroll, scale);
        return sticky.offsetWith(sticky.offsets, port, scroll, scale);
    }

    /// The element with its bounds where they lie once the sticky elements
    /// between it and its containing block have moved it by `moved`.
    pub fn movedBy(sticky: *const Sticky, moved: Point) Sticky {
        var held = sticky.*;
        held.bounds.x -= moved.x;
        held.bounds.y -= moved.y;
        return held;
    }

    /// `offset` with a calculated inset. Out of line, as few elements have
    /// one.
    noinline fn calculatedOffset(sticky: *const Sticky, port: Rect, scroll: Point, scale: f32) Point {
        const offsets = sticky.calculations.resolve(sticky.offsets, .{ .w = port.w, .h = port.h });
        return sticky.offsetWith(offsets, port, scroll, scale);
    }

    inline fn offsetWith(sticky: *const Sticky, offsets: geometry.Edges, port: Rect, scroll: Point, scale: f32) Point {
        const x = shift(.{ sticky.inset.left, sticky.inset.right }, .{ offsets.left, offsets.right }, port.x, port.w, sticky.rect.x - scroll.x, sticky.rect.w, sticky.rect.x, sticky.bounds.x, sticky.bounds.w);
        const y = shift(.{ sticky.inset.top, sticky.inset.bottom }, .{ offsets.top, offsets.bottom }, port.y, port.h, sticky.rect.y - scroll.y, sticky.rect.h, sticky.rect.y, sticky.bounds.y, sticky.bounds.h);
        // A half goes to the right and down, as an edge of the element does.
        return .{ .x = @floor(x * scale + 0.5) / scale, .y = @floor(y * scale + 0.5) / scale };
    }

    /// The offset along one axis from its leading and trailing insets and
    /// what a percent of each adds: `seen` is where the element's leading
    /// edge shows, `start` where it lies in flow, and the bounds are those of
    /// its containing block.
    fn shift(insets: [2]style.Length, offsets: [2]f32, port_start: f32, port_size: f32, seen: f32, size: f32, start: f32, bounds_start: f32, bounds_size: f32) f32 {
        const leading, const trailing = insets;
        var moved: f32 = 0;
        if (resolveLength(trailing, offsets[1], port_size)) |inset| {
            const room = (port_start + port_size - inset) - (seen + size);
            moved = @max(@min(room, 0), @min(bounds_start - start, 0));
        }
        if (resolveLength(leading, offsets[0], port_size)) |inset| {
            const room = (port_start + inset) - seen;
            moved = @min(@max(room, moved), @max(bounds_start + bounds_size - (start + size), moved));
        }
        return moved;
    }
};

/// A length in logical pixels, where a percent is of `basis` and adds
/// `offset`, as `style.Lengths` keeps a `calc()` of the two, or null for
/// `auto`.
fn resolveLength(length: style.Length, offset: f32, basis: f32) ?f32 {
    return switch (length) {
        .auto, .min_content, .max_content, .fit_content => null,
        .fixed => |value| value,
        .percent => |fraction| fraction * basis + offset,
    };
}

/// The used margins of the element of `record` in a containing block `width`
/// wide, of which an `auto` one is zero.
pub fn marginOf(tape: *const Tape, record: *const Tape.RareLayout, width: f32) geometry.Edges {
    const added = marginsIn(tape, record, width);
    const margin = record.margin;
    return .{
        .top = resolveLength(margin.top, added.top, width) orelse 0,
        .right = resolveLength(margin.right, added.right, width) orelse 0,
        .bottom = resolveLength(margin.bottom, added.bottom, width) orelse 0,
        .left = resolveLength(margin.left, added.left, width) orelse 0,
    };
}

/// The used margins of element `n` of the laid out `tape`, whose shares are
/// of what its parent leaves inside its padding.
pub fn usedMarginOf(tape: *const Tape, n: u32) geometry.Edges {
    const parent = boxParent(tape, n);
    const padding = tape.nodes.items(.layout)[parent].padding;
    const record = rareLayoutOf(tape, n);
    return marginOf(tape, &record, @max(tape.nodes.items(.rect)[parent].w - padding.left - padding.right, 0));
}

/// Where the boxes of element `n` of the laid out `tape` are.
pub fn boxesOf(tape: *const Tape, n: u32) style.shape.Boxes {
    const nodes = tape.nodes.slice();
    const paint = nodes.items(.paint)[n];
    return .{
        .border = nodes.items(.rect)[n],
        .widths = paint.border_widths,
        .insets = nodes.items(.layout)[n].padding,
        .margin = usedMarginOf(tape, n),
        .radius = paint.radius,
        .contour = tape.contourOf(n) orelse .{},
    };
}

/// Where the boxes are of the element whose box holds element `n` of the
/// laid out `tape` as its containing block, or the initial containing block
/// alone where none does.
pub fn containerBoxesOf(tape: *const Tape, n: u32) style.shape.Boxes {
    if (tape.declaredPositions().len == 0) return boxesOf(tape, boxParent(tape, n));
    const scratch = tape.positionScratch().?;
    const own = scratch.positionOf(n);
    if (own != .absolute and own != .fixed) return boxesOf(tape, boxParent(tape, n));
    if (containerAround(scratch, tape, n, own)) |at| return boxesOf(tape, at);
    if (own == .fixed) if (scratch.viewport) |viewport| return .{ .border = .{ .w = viewport.w, .h = viewport.h } };
    return .{ .border = initialBlock(scratch.space, tape.nodes.items(.rect)[0]) };
}

/// The box inside `rect` less `edges`.
fn inside(rect: Rect, edges: geometry.Edges) Rect {
    return .{ .x = rect.x + edges.left, .y = rect.y + edges.top, .w = @max(rect.w - edges.left - edges.right, 0), .h = @max(rect.h - edges.top - edges.bottom, 0) };
}

/// The index of the rare layout record of element `n`, or null for none.
pub fn rareRecordOf(tape: *const Tape, n: u32) ?usize {
    return std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout);
}

/// What the rare layout record of element `n` declares, or the defaults.
pub fn rareLayoutOf(tape: *const Tape, n: u32) Tape.RareLayout {
    const found = std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) orelse return .{ .node = n };
    return tape.rare_layouts.items[found];
}

/// What rare layout record `flexbox` of `tape` holds past its fields, or an
/// empty one, which lays out as none.
fn lengthsOf(tape: *const Tape, flexbox: *const Tape.RareLayout) *const style.Lengths {
    return tape.lengthsOf(flexbox) orelse &no_lengths;
}

const no_lengths: style.Lengths = .{};

/// What the insets of `record` add in a containing block of `size`. The rest
/// is out of line, as few records name lengths, and the loops that place the
/// others then run in registers.
fn insetsIn(tape: *const Tape, record: *const Tape.RareLayout, size: geometry.Size) geometry.Edges {
    return if (record.lengths == Tape.RareLayout.none) .{} else addedInsets(tape, record.lengths, size);
}

noinline fn addedInsets(tape: *const Tape, index: u32, size: geometry.Size) geometry.Edges {
    return tape.layout_scratch.?.lengths.items[index].insetIn(size);
}

/// What the margins of `record` add in a containing block `width` wide, as
/// `insetsIn` gives the insets.
fn marginsIn(tape: *const Tape, record: *const Tape.RareLayout, width: f32) geometry.Edges {
    return if (record.lengths == Tape.RareLayout.none) .{} else addedMargins(tape, record.lengths, width);
}

noinline fn addedMargins(tape: *const Tape, index: u32, width: f32) geometry.Edges {
    return tape.layout_scratch.?.lengths.items[index].marginIn(width);
}

/// Where the clip of element `n` of `tape` cuts, for one that says so.
pub fn clipMarginOf(tape: *const Tape, n: u32) style.ClipMargin {
    const record = rareLayoutOf(tape, n);
    return lengthsOf(tape, &record).clip_margin;
}

/// The box around table `n` of `tape` that holds its captions and their
/// margins (CSS 2.2 §17.4).
pub fn tableWrapperOf(tape: *const Tape, n: u32) Rect {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const table_grid = rects[n];
    var result = table_grid;
    var c = n + 1;
    while (c < ends[n]) {
        const caption = rareLayoutOf(tape, c);
        // Such an element gives the table its children in its place.
        if (caption.display == .contents) {
            c += 1;
            continue;
        }
        if (caption.display == .table_caption) {
            const offsets = marginsIn(tape, &caption, table_grid.w);
            const left = rects[c].x - (resolveLength(caption.margin.left, offsets.left, table_grid.w) orelse 0);
            const top = rects[c].y - (resolveLength(caption.margin.top, offsets.top, table_grid.w) orelse 0);
            const right = rects[c].x + rects[c].w + (resolveLength(caption.margin.right, offsets.right, table_grid.w) orelse 0);
            const bottom = rects[c].y + rects[c].h + (resolveLength(caption.margin.bottom, offsets.bottom, table_grid.w) orelse 0);
            const held = result;
            const x = @min(held.x, left);
            const y = @min(held.y, top);
            result = .{ .x = x, .y = y, .w = @max(held.x + held.w, right) - x, .h = @max(held.y + held.h, bottom) - y };
        }
        c = ends[c];
    }
    return result;
}

/// Whether the lines of element `n` of `tape` are of another formatting
/// context than those around it, or give it no height.
pub fn hasOwnLines(tape: *const Tape, n: u32) bool {
    if (tape.nodes.items(.kind)[n] != .box) return false;
    const record = rareLayoutOf(tape, n);
    if (record.display == .contents) return false;
    if (record.context != .around or record.float != .none or record.contain.size == .size or tape.nodes.items(.layout)[n].scroll != .none) return true;
    if (inline_layout.isOutOfFlow(tape, n)) return true;
    return switch (record.display) {
        .block, .@"inline", .ruby, .ruby_base, .ruby_base_container, .ruby_text_container => isGrid(tape, n),
        .flex => !isColumn(tape, n),
        else => true,
    };
}

/// Whether element `n` of `tape` holds lines that its own clamp counts.
pub fn holdsLines(tape: *const Tape, n: u32) bool {
    if (tape.nodes.items(.kind)[n] != .box) return true;
    const display = rareLayoutOf(tape, n).display;
    return switch (display) {
        .flex, .inline_flex => isColumn(tape, n),
        else => display.isInlineBox() or display == .ruby_text or (display.isBlockContainer() and !isGrid(tape, n)),
    };
}

/// Whether element `n`, a flexbox, stacks its children, as an element does
/// by zui's default, and so stands for a block where lines are counted.
fn isColumn(tape: *const Tape, n: u32) bool {
    return tape.nodes.items(.layout)[n].direction == .column and !isGrid(tape, n);
}

fn isGrid(tape: *const Tape, n: u32) bool {
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) orelse return false;
    return tape.grids.items[found].template != null;
}

/// Whether element `n` lays out its children as blocks: a `block` or a
/// `flow_root` with no grid template.
pub fn isBlockContainer(tape: *const Tape, n: u32) bool {
    return rareLayoutOf(tape, n).display.isBlockContainer() and !isGrid(tape, n);
}

/// Whether what is inside element `n` paints with the blocks around it and
/// not whole: `n` lays out blocks, or is a table, a group of rows or of
/// columns or a row, whose parts paint in step 4 of CSS 2.2 Appendix E.
fn holdsBlocks(tape: *const Tape, n: u32) bool {
    return switch (rareLayoutOf(tape, n).display) {
        .table, .inline_table, .table_row_group, .table_header_group, .table_footer_group, .table_row, .table_column_group => true,
        else => isBlockContainer(tape, n),
    };
}

/// The nearest element around `n` that makes a box, past those whose
/// `display` is `contents`.
pub fn boxParent(tape: *const Tape, n: u32) u32 {
    const parents = tape.nodes.items(.parent);
    var at = parents[n];
    while (at != 0 and rareLayoutOf(tape, at).display == .contents) at = parents[at];
    return at;
}

/// What an element out of flow is placed against when no positioned
/// element around it is its containing block: the space the tape lays out
/// in, or the root's box along an axis that space leaves unbounded.
pub fn initialBlock(space: layout.Space, root: Rect) Rect {
    return .{
        .w = if (std.math.isFinite(space.width)) space.width else root.w,
        .h = if (std.math.isFinite(space.height)) space.height else root.h,
    };
}

/// The containing block of element `n`, which is out of flow: the padding
/// box of the element that `containerAround` finds, and the initial
/// containing block when it finds none (css-position-3 section 2.1).
/// `nodes` is the slice of the tape's columns that the caller made, since
/// a slice costs about fifteen instructions to make.
fn containingBlock(comptime against: Against, scratch: *Scratch, tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32, position: style.Position, space: layout.Space) Rect {
    if (against == .grids) if (heldOf(scratch)) |held| return held.block;
    if (position == .absolute or position == .fixed) {
        if (containerAround(scratch, tape, n, position)) |at| {
            if (at != scratch.around) {
                scratch.around = at;
                scratch.around_box = inside(exactRect(scratch, tape, nodes, at), nodes.items(.paint)[at].border_widths);
                if (against == .grids and tape.layout_scratch.?.apart.has_gutters) leaveOutGutter(scratch, tape, at);
            }
            const padding_box = scratch.around_box;
            if (against != .grids) return padding_box;
            const content_box = inside(exactRect(scratch, tape, nodes, at), nodes.items(.layout)[at].padding);
            if (turnedFlows(tape)) |turned| return turnedArea(turned, tape, n, at, padding_box, content_box, space.scale);
            return grid_area.containingBlock(tape.layout_scratch.?.grid_areas.areas.items, n, padding_box, content_box, space.scale, .{ 0.5, 0.5 });
        }
    }
    // The window's viewport is the initial containing block of a nested
    // view's `fixed` element, which the root places against the window.
    if (position == .fixed) {
        scratch.met.has_fixed = true;
        if (scratch.viewport) |viewport| return .{ .w = viewport.w, .h = viewport.h };
    }
    return initialBlock(space, nodes.items(.rect)[0]);
}

/// Takes the room that element `n` keeps for a bar out of `around_box`, its
/// padding box, since it is no part of a containing block (css-overflow-3 §5.2).
noinline fn leaveOutGutter(scratch: *Scratch, tape: *const Tape, n: u32) void {
    const clip = tape.clips.items[tape.clipOf(n) orelse return];
    if (clip.edge.gutter == .auto) return;
    const room = scrollbar.gutterOf(clip.scrollbar);
    scratch.around_box = inside(scratch.around_box, .{ .left = if (clip.edge.gutter == .stable_both_edges) room else 0, .right = room });
}

/// `grid_area.containingBlock` of element `n` in container `at`, whose edges
/// are in the flow of the container.
noinline fn turnedArea(turned: *const flows.Scratch, tape: *const Tape, n: u32, at: u32, padding_box: Rect, content_box: Rect, scale: f32) Rect {
    const mode = turned.modes.items[at];
    const area = grid_area.containingBlock(
        tape.layout_scratch.?.grid_areas.areas.items,
        n,
        flows.rectBetween(padding_box, turned.frame, mode, .{}),
        flows.rectBetween(content_box, turned.frame, mode, .{}),
        scale,
        layout.halvesOf(mode),
    );
    return flows.rectBetween(area, mode, turned.frame, .{});
}

/// What layout keeps for the writing modes of a tape whose boxes have more
/// than one, and null for any other.
pub inline fn turnedFlows(tape: *const Tape) ?*flows.Scratch {
    const scratch = tape.layout_scratch.?;
    if (!scratch.apart.has_modes) return null;
    const found = scratch.flows.?;
    return if (found.has_regions) found else null;
}

/// Whether the lines of element `n`, or its blocks where they run across those
/// of the flow that `tape` is in, start at the right of that flow, and
/// whether the others start at the bottom.
pub fn startsReversed(tape: *const Tape, n: u32) [2]bool {
    const is_rtl = tape.isRightToLeft(n);
    const turned = turnedFlows(tape) orelse return .{ is_rtl, false };
    return flows.isReversed(turned.modes.items[n], is_rtl, turned.frame);
}

/// Keeps the size on screen of `space`, which `tape` was laid out in, for what
/// turns the tape.
pub fn keepScreen(tape: *const Tape, space: layout.Space) void {
    const turned = tape.layout_scratch.?.flows.?;
    const block = initialBlock(space, tape.nodes.items(.rect)[0]);
    turned.screen = turned.frame.sizeOf(.{ .w = block.w, .h = block.h });
}

/// The flow that a tape with more than one writing mode is laid out in, from
/// which it turns to that of each element out of flow and back.
const Home = struct {
    turned: *flows.Scratch,
    frame: style.WritingMode,
    /// The size on screen of the space of the tape.
    screen: geometry.Size,
    space: layout.Space,
    viewport: ?geometry.Size,

    fn of(turned: *flows.Scratch, scratch: *const Scratch, tape: *const Tape, space: layout.Space) Home {
        keepScreen(tape, space);
        return .{
            .turned = turned,
            .frame = turned.frame,
            .screen = turned.screen,
            .space = space,
            .viewport = scratch.viewport,
        };
    }

    /// Turns `tape` to the flow of `mode`, and returns its space there.
    fn turnTo(home: *const Home, scratch: *Scratch, tape: *Tape, mode: style.WritingMode) layout.Space {
        var space = home.space;
        const size = mode.sizeOf(home.frame.sizeOf(.{ .w = space.width, .h = space.height }));
        space.width = size.w;
        space.height = size.h;
        if (home.turned.frame == mode) return space;
        flows.turnTo(tape, mode, home.screen);
        scratch.space = space;
        if (home.viewport) |viewport| scratch.viewport = mode.sizeOf(home.frame.sizeOf(viewport));
        scratch.around = none;
        @memset(scratch.noted.exact.items, .{});
        return space;
    }

    /// `turnTo` for the flow in which element `n` takes its place: its own,
    /// or for one that takes it from an anchor that of the screen.
    fn turnFor(home: *const Home, scratch: *Scratch, tape: *Tape, n: u32, is_held: bool) layout.Space {
        const is_shown = is_held or scratch.recordOf(n).?.position == .anchored;
        return home.turnTo(scratch, tape, if (is_shown) .horizontal_tb else home.turned.modes.items[n]);
    }

    fn turnBack(home: *const Home, scratch: *Scratch, tape: *Tape) void {
        _ = home.turnTo(scratch, tape, home.frame);
        scratch.space = home.space;
        scratch.viewport = home.viewport;
    }

    /// The static position of element `n`, whose margin box is `outer`, where
    /// its parent has another mode, as `lineStatic` and `staticPosition` find it
    /// in the flow of `parent`.
    fn staticPositionOf(home: *const Home, scratch: *Scratch, tape: *Tape, n: u32, parent: u32, cb: Rect, outer: geometry.Size) Point {
        const own = home.turned.frame;
        const mode = home.turned.modes.items[parent];
        const space = home.turnTo(scratch, tape, mode);
        defer _ = home.turnTo(scratch, tape, own);
        const size = mode.sizeOf(own.sizeOf(outer));
        const block = flows.rectBetween(cb, own, mode, home.screen);
        const nodes = tape.nodes.slice();
        const content = staticBox(scratch, tape, nodes, n, parent, scratch.positionOf(n), block);
        const at = lineStatic(scratch, tape, n, size, space) orelse
            staticPosition(.grids, scratch, tape, n, parent, content, size, true, true);
        const rect = flows.rectBetween(.{ .x = at.x, .y = at.y, .w = size.w, .h = size.h }, mode, own, home.screen);
        return .{ .x = rect.x, .y = rect.y };
    }
};

/// What the element out of flow that lays out now takes from its anchors, or
/// null for one that takes nothing.
fn heldOf(scratch: *const Scratch) ?*const css_anchor.Held {
    const anchors = scratch.anchors orelse return null;
    return if (anchors.held) |*held| held else null;
}

/// The containing block of `absolute` or `fixed` element `n` on a tape that may
/// have a grid, before its anchors change it.
pub fn areaBlockOf(scratch: *Scratch, tape: *const Tape, n: u32, space: layout.Space) Rect {
    if (scratch.is_cut) return blockPastSpans(scratch, tape, n, scratch.positionOf(n), space);
    return containingBlock(.grids, scratch, tape, tape.nodes.slice(), n, scratch.positionOf(n), space);
}

/// The rectangle of element `n` before its edges moved to device pixels, as
/// far as layout noted it.
pub fn exactRectOf(scratch: *const Scratch, tape: *const Tape, n: u32) Rect {
    return exactRect(scratch, tape, tape.nodes.slice(), n);
}

/// The padding box of element `n`.
pub fn paddingBoxOf(tape: *const Tape, n: u32) Rect {
    const nodes = tape.nodes.slice();
    return inside(nodes.items(.rect)[n], nodes.items(.paint)[n].border_widths);
}

/// `exactRectOf` element `n` of the tape whose columns are `nodes`.
fn exactRect(scratch: *const Scratch, tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32) Rect {
    const rect = nodes.items(.rect)[n];
    if (n >= scratch.noted.exact.items.len) return rect;
    const exact = scratch.noted.exact.items[n];
    if (std.meta.eql(exact, .{})) return exactInLines(scratch, tape, n) orelse rect;
    return unsnapped(rect, exact, scratch.space.scale);
}

/// `exactRect` of element `n` as the lines of the paragraph around it have it: an
/// inline box, or an element of a float or an atomic inline. Null for an element
/// that no paragraph holds or that its lines do not place.
noinline fn exactInLines(scratch: *const Scratch, tape: *const Tape, n: u32) ?Rect {
    const paragraphs = tape.paragraphScratch() orelse return null;
    if (tape.layout_scratch.?.apart.has_modes) return null;
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    var rect = nodes.items(.rect)[n];
    const scale = scratch.space.scale;
    var at = n;
    var is_in_part = false;
    const kept = while (at != 0) {
        is_in_part = is_in_part or inline_layout.floatOf(tape, at) != .none or inline_layout.isWholeInPart(tape, at);
        at = parents[at];
        if (paragraphs.paragraphOfNode(at)) |p| break &paragraphs.kept.items[p];
    } else return null;
    const offset = n - at;
    if (is_in_part and offset - 1 < kept.exact_rects.items.len) {
        const exact = kept.exact_rects.items[offset - 1];
        if (!std.meta.eql(exact, .{})) {
            const shift = if (offset - 1 < kept.shifts.items.len) kept.shifts.items[offset - 1].offset() else Point{};
            var found = unsnapped(rect, exact, scale);
            found.x += shift.x / scale;
            // The rectangle keeps it for the cut into columns.
            if (!scratch.is_cut) found.y += shift.y / scale;
            return found;
        }
    }
    const boxes = kept.shaped.boxes.items;
    const rects = kept.lines.box_rects.items;
    for (boxes[@min(1, boxes.len)..], 1..) |box, b| {
        if (box.element != offset) continue;
        if (b >= rects.len or rects[b].w < 0) return null;
        const from = kept.corner.offset();
        rect.y -= if (scratch.is_cut) kept.cut_top / scale else 0;
        return unsnapped(rect, .{ .x = (rects[b].x + from.x) / scale, .y = (rects[b].y + from.y) / scale, .w = rects[b].w / scale, .h = rects[b].h / scale }, scale);
    }
    return null;
}

/// `containingBlock` of an `absolute` or `fixed` element in a tape with
/// columns.
noinline fn blockPastSpans(scratch: *Scratch, tape: *const Tape, n: u32, position: style.Position, space: layout.Space) Rect {
    const nodes = tape.nodes.slice();
    if (containerPastSpans(scratch, tape, n, position)) |at| {
        if (blockOverLines(tape, at, space.scale)) |block| return block;
        const rect = exactRect(scratch, tape, nodes, at);
        const padding_box = inside(rect, nodes.items(.paint)[at].border_widths);
        if (tape.grids.items.len == 0) return padding_box;
        return grid_area.containingBlock(tape.layout_scratch.?.grid_areas.areas.items, n, padding_box, inside(rect, nodes.items(.layout)[at].padding), space.scale, layout.halvesOf(flows.frameOf(tape)));
    }
    if (position == .fixed) {
        scratch.met.has_fixed = true;
        if (scratch.viewport) |viewport| return .{ .w = viewport.w, .h = viewport.h };
    }
    return initialBlock(space, nodes.items(.rect)[0]);
}

/// The containing block that element `n` of `tape` makes as an inline box in
/// several fragments, or in one after the line it starts at the end of (CSS
/// 2.2 §10.1): from the start and the top of its padding box in the first to
/// the end and the bottom of it in the last, with no width where the end
/// stands before the start. Where columns cut the paragraph, it reaches as far
/// down as they moved the last fragment. Null for any other element, which its
/// rectangle holds whole.
noinline fn blockOverLines(tape: *const Tape, n: u32, scale: f32) ?Rect {
    const paragraphs = tape.paragraphScratch() orelse return null;
    const own = paragraphs.fragmentsOf(tape, n) orelse return null;
    const kept = &paragraphs.kept.items[paragraphs.paragraphOfNode(own.paragraph).?];
    const before = kept.startAtLineEnd(own.box, tape.isRightToLeft(own.paragraph));
    const count = own.count();
    if (count == 0 and kept.lines.blocks.items.len != 0) return beforeBlocks(tape, n);
    if (count == 0 or (count == 1 and before == null)) return null;
    const borders = tape.nodes.items(.paint)[n].border_widths;
    const lines: flows.Lines = .of(tape, own.paragraph);
    var start: ?Rect = null;
    if (before) |fragment| start = lines.fromTape(inside(column_anchor.lineRect(tape, n, own, fragment, scale), borders));
    var end: Rect = undefined;
    // The parts of one line come from the end of the box to its start, which
    // has the index 0.
    var is_line_done = true;
    // `clone` gives every fragment an end edge.
    const is_cloned = own.lines.isCloned(own.box);
    var is_last = false;
    for (own.all) |fragment| {
        if (fragment.box != own.box) continue;
        const rect = lines.fromTape(inside(column_anchor.lineRect(tape, n, own, fragment, scale), borders));
        if (is_line_done) {
            end = rect;
            is_last = !is_cloned and switch (own.direction) {
                .left_to_right => fragment.has_right,
                .right_to_left => fragment.has_left,
            };
        }
        is_line_done = fragment.index == 0;
        if (!is_line_done) continue;
        if (start == null) start = rect;
        // An empty box at the start of the next line has a fragment of this
        // one there, past its end edge.
        if (is_last) break;
    }
    const top = start.?.y;
    const height = @max(end.y + end.h - top, 0);
    switch (own.direction) {
        .left_to_right => {
            const left = start.?.x;
            return lines.toTape(.{ .x = left, .y = top, .w = @max(end.x + end.w - left, 0), .h = height });
        },
        .right_to_left => {
            const right = start.?.x + start.?.w;
            const width = @max(right - end.x, 0);
            return lines.toTape(.{ .x = right - width, .y = top, .w = width, .h = height });
        },
    }
}

/// The containing block that element `n` makes as an inline box of blocks alone:
/// its lines before and after them hold nothing, so it starts and ends at the
/// start of a line and has no width.
fn beforeBlocks(tape: *const Tape, n: u32) Rect {
    var block = paddingBoxOf(tape, n);
    if (tape.isRightToLeft(n)) block.x += block.w;
    block.w = 0;
    return block;
}

/// The smallest rectangle around the fragments of element `n` of `tape` as an
/// inline box that lines or block-level boxes break or that lines put in
/// another order, and around those boxes, or null for any other element, which
/// its rectangle holds whole.
pub noinline fn rectOverLines(tape: *const Tape, n: u32, scale: f32) ?Rect {
    const paragraphs = tape.paragraphScratch() orelse return null;
    const own = paragraphs.fragmentsOf(tape, n) orelse return null;
    var around = if (paragraphs.has_blocks) block_item.rectInside(&paragraphs.kept.items[paragraphs.paragraphOfNode(own.paragraph).?], tape, own.paragraph, n, scale) else null;
    if (own.count() < 2 and around == null) return null;
    for (own.all) |fragment| {
        if (fragment.box != own.box) continue;
        const rect = column_anchor.lineRect(tape, n, own, fragment, scale);
        around = if (around) |held| scene.hull(held, rect) else rect;
    }
    return around;
}

/// Whether an element out of flow of `tape` takes something from an anchor, or
/// has for its containing block an element that may keep room for a scrollbar or
/// one among the runs of a paragraph, whose lines may break it.
noinline fn hasRareBlock(scratch: *const Scratch, tape: *const Tape) bool {
    if (tape.layout_scratch.?.apart.has_gutters) return true;
    if (css_anchor.Declared.taking(scratch) != null) return true;
    if (tape.declaredParagraphs().len == 0) return false;
    for (scratch.outs.items) |n| {
        const at = containerAround(scratch, tape, n, scratch.positionOf(n)) orelse continue;
        if (paragraphEndAround(tape, 0, at) != 0) return true;
    }
    return false;
}

/// Along which axes, across and down, the window places element `node` of the
/// laid out `tape` of a mounted view: those of an inset of a `fixed` element
/// that it is or is inside, whose view hands it to the root.
pub noinline fn isAgainstWindow(tape: *const Tape, node: u32) [2]bool {
    var is_against: [2]bool = .{ false, false };
    const scratch = tape.positionScratch() orelse return is_against;
    if (scratch.viewport == null) return is_against;
    const ends = tape.nodes.items(.end);
    for (scratch.outs.items) |n| {
        if (n > node) break;
        if (node >= ends[n] or scratch.positionOf(n) != .fixed) continue;
        if (containerAround(scratch, tape, n, .fixed) != null or (tape.declaredTransforms().len != 0 and touchesPlane(tape, n))) continue;
        const inset = scratch.recordOf(n).?.inset;
        if (inset.left != .auto or inset.right != .auto) is_against[0] = true;
        if (inset.top != .auto or inset.bottom != .auto) is_against[1] = true;
    }
    return is_against;
}

/// Whether an element out of flow of the laid out `tape` has for its containing
/// block the space the tape was laid out in.
pub noinline fn isAgainstSpace(tape: *const Tape) bool {
    if (tape.declaredPositions().len == 0) return false;
    const scratch = tape.positionScratch().?;
    for (scratch.outs.items) |n| {
        const position = scratch.positionOf(n);
        if (position == .fixed and scratch.viewport != null) continue;
        if (containerAround(scratch, tape, n, position) == null) return true;
    }
    return false;
}

/// Makes the block of `blockOverLines` the one that `containingBlock` found
/// last, where it is the containing block of element `n`, out of flow.
noinline fn holdBlockOverLines(scratch: *Scratch, tape: *const Tape, n: u32, scale: f32) void {
    const at = containerAround(scratch, tape, n, scratch.positionOf(n)) orelse return;
    if (at == scratch.around) return;
    scratch.around_box = blockOverLines(tape, at, scale) orelse return;
    scratch.around = at;
}

/// The containing block of an element of the top layer that stands against
/// the window, whatever stands around it (css-position-4 §2): the window's
/// viewport, as `containingBlock` gives a nested view's `fixed` element,
/// or the initial containing block of the root's tape.
fn topBlock(scratch: *const Scratch, space: layout.Space, root: Rect) Rect {
    if (scratch.viewport) |viewport| return .{ .w = viewport.w, .h = viewport.h };
    return initialBlock(space, root);
}

/// The element around `n`, which is `absolute` or `fixed` by `position`,
/// whose padding box is its containing block: the nearest positioned
/// element, transform container or filtered element for an `absolute`
/// element, and the nearest of the last two for a `fixed` one
/// (css-position-3 §2.1, css-transforms-1 §2, filter-effects-1 §5). Null for
/// the initial containing block.
pub fn containerAround(scratch: *const Scratch, tape: *const Tape, n: u32, position: style.Position) ?u32 {
    if (scratch.has_containers) return containedAround(scratch, tape, n, position);
    return if (position == .absolute) positionedAround(scratch, tape.nodes.items(.parent), n) else null;
}

/// `containerAround` for a tape that declares some of CSS's 3D space or has a
/// filter. Out of line, since most tapes have neither, and in line its calls
/// cost each absolute box of those the registers they save.
noinline fn containedAround(scratch: *const Scratch, tape: *const Tape, n: u32, position: style.Position) ?u32 {
    if (n == 0) return null;
    const parents = tape.nodes.items(.parent);
    const has_filter = tape.hasFilter();
    var at = parents[n];
    while (true) : (at = parents[at]) {
        if (position == .absolute and (scratch.positionOf(at) != .static or willChangeOf(tape, at).contains_absolute)) return at;
        if (isTransformContainer(tape, at)) return at;
        if (has_filter and isFilterContainer(tape, at)) return at;
        if (at == 0) return null;
    }
}

fn hasContainers(tape: *const Tape) bool {
    return tape.declaredTransforms().len != 0 or tape.hasFilter();
}

/// `containerAround` in a tape with columns, whose layout and paint ask it.
/// The containing block of an element that spans the columns is their
/// container (css-multicol-1 §6.1), so what stands between the two contains
/// nothing of the element.
pub noinline fn containerPastSpans(scratch: *const Scratch, tape: *const Tape, n: u32, position: style.Position) ?u32 {
    if (n == 0) return null;
    const columns = tape.columnScratch().?;
    const parents = tape.nodes.items(.parent);
    var at = parents[n];
    while (true) {
        if (position == .absolute and (scratch.positionOf(at) != .static or willChangeOf(tape, at).contains_absolute)) return at;
        if (isTransformContainer(tape, at) or isFilterContainer(tape, at)) return at;
        if (at == 0) return null;
        const spanned = columns.spannedBy(&rareLayoutOf(tape, at));
        at = parents[at];
        if (spanned) |container| while (!columns.isSpanned(&rareLayoutOf(tape, at), container)) {
            at = parents[at];
        };
    }
}

/// Whether element `n` of `tape` is the containing block of the `absolute`
/// and `fixed` elements inside it by what it declares of CSS's 3D space: a
/// transform other than `none` (css-transforms-1 section 2), an individual
/// transform (css-transforms-2 section 5), a perspective or `preserve-3d`
/// (css-transforms-2 sections 8 and 9), by layout or paint containment
/// (css-contain-2 section 3), or by a `will-change` that names one of them
/// or a filter (css-will-change-1 section 3). Of these an inline box takes
/// the filter alone, and an element that makes no box none. A transition or
/// an animation of its transform, with none declared, makes it no containing
/// block, as `transform: none` makes none.
pub fn isTransformContainer(tape: *const Tape, n: u32) bool {
    const found = tape.transformOf(n) orelse return false;
    return makesContainer(tape, &tape.declaredTransforms()[found]);
}

/// `isTransformContainer` for the element of `tape` whose 3D record is
/// `declared`.
pub fn makesContainer(tape: *const Tape, declared: *const Tape.Transform) bool {
    const n = declared.node;
    const will = declared.individual.will_change;
    const is_transformed = declared.individual.isSet() or declared.is_contained or declared.matrix != null or declared.perspective != null or declared.style == .preserve_3d or will.transforms;
    if (!is_transformed and !will.contains_fixed) return false;
    const found = rareRecordOf(tape, n) orelse return true;
    return switch (tape.rare_layouts.items[found].display) {
        .@"inline" => will.contains_fixed or !isInlineBox(tape, n),
        .contents => false,
        else => true,
    };
}

/// Whether the element of `tape` whose 3D record is `declared` makes a stacking context
/// by what that declares.
pub fn makesContext(tape: *const Tape, declared: *const Tape.Transform) bool {
    return declared.role != .none or declared.individual.will_change.makes_context or makesContainer(tape, declared);
}

/// Whether the filter of element `n` makes it such a containing block, as that
/// of the root element does not (filter-effects-1 section 5).
fn isFilterContainer(tape: *const Tape, n: u32) bool {
    if (n == 0) return false;
    const found = tape.decorOf(n) orelse return false;
    return tape.decors.items[found].effect.isFilter() and rareLayoutOf(tape, n).display != .contents;
}

/// What `will-change` makes element `n`.
fn willChangeOf(tape: *const Tape, n: u32) style.WillChange {
    const found = tape.transformOf(n) orelse return .none;
    return tape.declaredTransforms()[found].individual.will_change;
}

/// Whether the box of element `n` takes a transform, which every box does
/// but an inline box (css-transforms-1 section 1).
fn isTransformable(tape: *const Tape, n: u32) bool {
    return rareLayoutOf(tape, n).display != .@"inline" or n == 0 or isItem(tape, n) or inline_layout.floatOf(tape, n) != .none;
}

/// Whether the `will-change` of element `n`, whose position is `position`,
/// makes it a stacking context (css-will-change-1 section 3).
/// Notes it in `scratch`, as `isFaded` does.
noinline fn willMakeContext(scratch: *Scratch, tape: *const Tape, n: u32, position: style.Position) bool {
    const will = willChangeOf(tape, n);
    if (will == style.WillChange.none) return false;
    const is_context = will.makes_context or (will.transforms and isTransformable(tape, n)) or
        (will.levels and (position != .static or isItem(tape, n)));
    if (is_context) scratch.met.has_open_context = true;
    return is_context;
}

/// The nearest positioned element around `n`, or null when none is.
fn positionedAround(scratch: *const Scratch, parents: []const u32, n: u32) ?u32 {
    if (n == 0) return null;
    var at = parents[n];
    while (true) : (at = parents[at]) {
        if (scratch.positionOf(at) != .static) return at;
        if (at == 0) return null;
    }
}

/// Whether layout containment makes what stands past the edges of element
/// `n` of `tape` ink (css-contain-2 §containment-layout).
pub fn isLayoutContained(tape: *const Tape, n: u32) bool {
    return tape.rare_layouts.items.len != 0 and rareLayoutOf(tape, n).contain.layout;
}

/// Whether an element between `n` and `around` has layout containment.
pub fn isInContained(tape: *const Tape, n: u32, around: u32) bool {
    if (tape.declaredTransforms().len == 0) return false;
    const parents = tape.nodes.items(.parent);
    var at = parents[n];
    while (at > around) : (at = parents[at]) {
        if (isLayoutContained(tape, at)) return true;
    }
    return false;
}

/// Lays out `tape`, of which `Tape.hasPositions` holds, as `layout.run` does,
/// and returns the root's size with its margins.
pub fn run(
    comptime Error: type,
    tape: *Tape,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!geometry.Size {
    const can_turn = comptime leaf_callback.isNested(@TypeOf(context));
    const scratch = tape.positionScratch().?;
    const gpa = scratch.gpa;
    const nodes = tape.nodes.slice();
    if (nodes.len == 0) return .{};
    // A context with a `viewport` method, as one with a `baseline` method
    // tells where baselines lie, says what a `fixed` element is placed
    // against in a view mounted in another.
    scratch.viewport = if (comptime std.meta.hasMethod(@TypeOf(context), "viewport")) context.viewport() else null;
    scratch.space = space;

    scratch.has_containers = hasContainers(tape);
    scratch.is_cut = if (tape.layout_scratch.?.columns) |columns| columns.is_running else false;
    try findHidden(scratch, tape);
    try scratch.index.resize(gpa, nodes.len);
    @memset(scratch.index.items, none);
    scratch.noted.count = scratch.records.items.len;
    scratch.noted.removed.clearRetainingCapacity();
    scratch.around = none;
    scratch.outs.clearRetainingCapacity();
    scratch.met = .none;
    scratch.shifts.clearRetainingCapacity();
    try scratch.outs.ensureUnusedCapacity(gpa, scratch.records.items.len);
    indexRecords(scratch, tape);
    const is_noted = scratch.is_cut or scratch.outs.items.len != 0 or scratch.met.has_part_shift;
    try scratch.noted.exact.resize(gpa, if (is_noted) nodes.len else 0);
    @memset(scratch.noted.exact.items, .{});
    if (scratch.has_containers) noteFixed(scratch);

    var size: geometry.Size = undefined;
    if (scratch.is_cut) {
        @branchHint(.unlikely);
        size = try runCut(Error, scratch, tape, space, context, leafSize) orelse return .{};
    } else if (!is_noted) {
        // Through a wrapper, so that the passes keep the one caller with
        // `context` that LLVM inlines: a second costs the benchmark's text scene
        // about 2,000 instructions a frame, on tapes that position nothing.
        const own: Whole(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context };
        const leaf = leaf_callback.given(&own);
        size = try layout.runInFlow(Error, tape, space, leaf, @TypeOf(leaf).size);
        try moveRelative(can_turn, scratch, tape, 0, @intCast(nodes.len), space);
    } else {
        const has_areas = tape.grids.items.len != 0 or hasRareBlock(scratch, tape) or (can_turn and turnedFlows(tape) != null);
        if (has_areas) try grid_area.gather(scratch, tape);
        try gather(scratch, tape, 0);
        size = try layOutPart(Error, scratch, tape, space, context, leafSize, .{}, .{ false, false });
        try moveRelative(can_turn, scratch, tape, 0, @intCast(nodes.len), space);
        if (has_areas) {
            @branchHint(.unlikely);
            try placeInAreas(Error, scratch, tape, space, context, leafSize);
        } else {
            const outs = scratch.outs.items;
            // `placeLeaf` rounds as lines that go down or to the right do.
            const is_vertical = can_turn and tape.layout_scratch.?.apart.has_modes;
            var at = if (is_vertical) 0 else placeLeaves(scratch, tape, outs, space);
            while (at < outs.len) {
                try placeOut(.boxes, Error, scratch, tape, nodes, outs[at], space, context, leafSize, if (can_turn) null else {});
                at += 1;
                if (!is_vertical) at += placeLeaves(scratch, tape, outs[at..], space);
            }
        }
        try hideCutAway(scratch, tape);
    }
    try keepStickies(scratch, tape);
    if (scratch.anchors) |anchors| try anchors.finish(scratch);

    // Paint reads which elements are hidden from the layout scratch, which
    // the parts laid out last have written for themselves.
    const kept = &tape.layout_scratch.?.block.hidden;
    kept.clearRetainingCapacity();
    if (tape.rare_layouts.items.len != 0) try kept.appendSlice(tape.layout_scratch.?.gpa, scratch.hidden.items);
    if (tape.paragraphScratch()) |paragraphs| try paragraphs.hideCutAtomics(tape, tape.layout_scratch.?.gpa, kept);
    return size;
}

/// Writes which record each element has, and gathers into `outs` those out of
/// flow. Out of line, since `run` holds too much in registers for a loop over
/// every box to run well in it.
noinline fn indexRecords(scratch: *Scratch, tape: *const Tape) void {
    return if (tape.rare_layouts.items.len != 0) indexIn(true, scratch, tape) else indexIn(false, scratch, tape);
}

/// `indexRecords` of a tape that has records of layouts past the plainest, one of
/// which may say that an element makes no box, or of one that has none.
inline fn indexIn(comptime has_rare_layout: bool, scratch: *Scratch, tape: *const Tape) void {
    const ends = tape.nodes.items(.end);
    const index = scratch.index.items;
    const outs = scratch.outs.unusedCapacitySlice();
    var count: usize = 0;
    for (scratch.records.items, 0..) |*record, i| {
        // An element that makes no box has nothing to place, and is no
        // containing block (css-display-3 §2.5).
        if (has_rare_layout and record.position != .static and rareLayoutOf(tape, record.node).display == .contents) continue;
        index[record.node] = @intCast(i);
        if (!record.position.isOutOfFlow()) {
            if (record.position == .relative and isPartShift(&record.inset, scratch.space.scale)) scratch.met.has_part_shift = true;
            continue;
        }
        if (record.node == 0 or scratch.isHidden(ends, record.node)) continue;
        outs[count] = record.node;
        count += 1;
    }
    scratch.outs.items.len += count;
}

/// Whether `inset` may move an element by a part of a device pixel. Out of line,
/// so that the loop of `indexRecords` stays small.
noinline fn isPartShift(inset: *const style.Inset, scale: f32) bool {
    inline for (@typeInfo(style.Inset).@"struct".field_names) |name| switch (@field(inset, name)) {
        .fixed => |length| if (length * scale != @floor(length * scale)) return true,
        .percent => return true,
        else => {},
    };
    return false;
}

/// Notes whether an element out of flow is `fixed`, for a tape in which another
/// element may contain it, as `containingBlock` notes it for the rest.
noinline fn noteFixed(scratch: *Scratch) void {
    for (scratch.outs.items) |n| {
        if (scratch.positionOf(n) == .fixed) scratch.met.has_fixed = true;
    }
}

/// Places the elements of `outs`, on a tape with no grid, up to the first that
/// needs a layout, which `placeOut` gives it, and returns how many it placed.
/// Out of line, as `indexRecords` is.
noinline fn placeLeaves(scratch: *Scratch, tape: *Tape, outs: []const u32, space: layout.Space) usize {
    const nodes = tape.nodes.slice();
    for (outs, 0..) |n, placed| {
        if (!isPlainLeaf(tape, nodes, n) or scratch.recordOf(n).?.position == .anchored) return placed;
        placeLeaf(.boxes, scratch, tape, nodes, n, space);
    }
    return outs.len;
}

/// Lays out a tape with columns: what is in flow, which is cut before what is
/// out of flow takes its place from it, and then each element out of flow,
/// cut before the next, which may stand in it. Returns the root's size with
/// its margins, or null where the passes have to run again.
noinline fn runCut(
    comptime Error: type,
    scratch: *Scratch,
    tape: *Tape,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!?geometry.Size {
    const has_grid = tape.grids.items.len != 0;
    if (has_grid) try grid_area.gather(scratch, tape);
    try gather(scratch, tape, 0);
    const can_turn = comptime leaf_callback.isNested(@TypeOf(context));
    const size = try layOutPart(Error, scratch, tape, space, context, leafSize, .{}, .{ false, false });
    const turned = if (can_turn) turnedFlows(tape) else null;
    const base: Home = if (turned) |found| .of(found, scratch, tape, space) else undefined;
    defer if (turned != null) base.turnBack(scratch, tape);
    const home = if (can_turn) (if (turned != null) &base else null) else {};
    try fragments.cutFlow(tape, space.scale);
    const columns = tape.layout_scratch.?.columns.?;
    if (columns.is_changed and !columns.is_last) return null;
    try moveRelative(true, scratch, tape, 0, @intCast(tape.nodes.len), space);
    const anchors = css_anchor.Declared.taking(scratch);
    for (if (anchors) |declared| try css_anchor.sequence(declared, scratch, tape, space.scale) else scratch.outs.items) |n| {
        const is_held = if (anchors) |declared| css_anchor.isHeld(declared, tape, n) else false;
        const own_space = if (turned != null) base.turnFor(scratch, tape, n, is_held) else space;
        if (has_grid) try grid_area.markEmpty(scratch, tape, n);
        if (is_held) {
            try placeFitting(Error, anchors.?, scratch, tape, n, own_space, context, leafSize, home);
            continue;
        }
        try placeOut(.columns, Error, scratch, tape, tape.nodes.slice(), n, own_space, context, leafSize, home);
        try cutOut(scratch, tape, n, own_space, if (turned != null) &base else null);
    }
    if (anchors) |declared| try hideAnchored(declared, scratch, tape);
    try hideCutAway(scratch, tape);
    return size;
}

/// Cuts element `n`, which is out of flow and placed, in the columns that
/// hold its containing block (css-break-3 §4.4), and moves what is relative
/// in it, which goes after the cut. `home` is what the tape turns by, or null
/// for one of one writing mode, and `own_space` its space.
noinline fn cutOut(scratch: *Scratch, tape: *Tape, n: u32, own_space: layout.Space, home: ?*const Home) Allocator.Error!void {
    const record = scratch.recordOf(n).?;
    const is_placed = record.position == .absolute or record.position == .fixed;
    const around = if (is_placed) containerPastSpans(scratch, tape, n, record.position) else null;
    const mode = if (home != null) fragments.modeOfFlow(tape, around) else null;
    const space = if (mode) |found| home.?.turnTo(scratch, tape, found) else own_space;
    const offsets = lengthsOf(tape, &rareLayoutOf(tape, n)).inset;
    const inset = record.inset;
    const is_static: [2]bool = .{
        resolveLength(inset.left, offsets.left, 0) == null and resolveLength(inset.right, offsets.right, 0) == null,
        resolveLength(inset.top, offsets.top, 0) == null and resolveLength(inset.bottom, offsets.bottom, 0) == null,
    };
    // An area or `anchor-center` places it whatever its insets are.
    const held = heldOf(scratch);
    try fragments.cutOut(tape, space.scale, n, .{
        .around = around,
        .is_static = if (!is_placed) .{ false, false } else if (held) |taken| .{ is_static[0] and !taken.isPlacing(0), is_static[1] and !taken.isPlacing(1) } else is_static,
    });
    try moveRelative(true, scratch, tape, n, tape.nodes.items(.end)[n], space);
}

/// Whether element `n` is one of `hidden`, which are inside no other of them, or
/// inside one.
pub fn isAmongHidden(hidden: []const u32, ends: []const u32, n: u32) bool {
    if (hidden.len == 0) return false;
    const after = std.sort.upperBound(u32, hidden, n, orderU32);
    return after != 0 and n < ends[hidden[after - 1]];
}

/// Notes the elements that paint passes over, as `gatherHidden` finds them.
fn findHidden(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    return gatherHidden(&scratch.hidden, scratch.gpa, tape);
}

/// Gathers into `hidden` the elements whose `display` is `none` and those that
/// a column drops, each inside no other.
pub fn gatherHidden(hidden: *std.ArrayList(u32), gpa: Allocator, tape: *const Tape) Allocator.Error!void {
    const ends = tape.nodes.items(.end);
    hidden.clearRetainingCapacity();
    var hidden_end: u32 = 0;
    for (tape.rare_layouts.items) |*flexbox| {
        if (flexbox.node < hidden_end) continue;
        switch (flexbox.display) {
            .none => try hidden.append(gpa, flexbox.node),
            .table_column, .table_column_group => {
                if (isBlockified(tape, flexbox)) continue;
                try hideInColumn(hidden, gpa, tape, flexbox);
            },
            else => continue,
        }
        hidden_end = ends[flexbox.node];
    }
}

/// Appends to `hidden` the children of `column`, a column or a group of
/// columns, that make no box: a column holds none, and a group columns alone
/// (css-tables-3 §2.1).
noinline fn hideInColumn(hidden: *std.ArrayList(u32), gpa: Allocator, tape: *const Tape, column: *const Tape.RareLayout) Allocator.Error!void {
    const ends = tape.nodes.items(.end);
    var c = column.node + 1;
    while (c < ends[column.node]) : (c = ends[c]) {
        const inner = rareLayoutOf(tape, c);
        if (column.display == .table_column_group and inner.display == .table_column) {
            try hideInColumn(hidden, gpa, tape, &inner);
        } else {
            try hidden.append(gpa, c);
        }
    }
}

/// Whether the element of `record` is a block whatever its `display` is: the
/// first, one out of flow, a float, or an item of a flex or a grid container
/// (css-display-3 §2.7).
noinline fn isBlockified(tape: *const Tape, record: *const Tape.RareLayout) bool {
    const n = record.node;
    if (n == 0 or record.float != .none) return true;
    for (tape.declaredPositions()) |position| {
        if (position.node == n and position.position.isOutOfFlow()) return true;
    }
    const parents = tape.nodes.items(.parent);
    var parent = parents[n];
    while (parent != 0 and rareLayoutOf(tape, parent).display == .contents) parent = parents[parent];
    const display = rareLayoutOf(tape, parent).display;
    return display == .flex or display == .inline_flex;
}

/// Gathers into `scratch.part` the elements of the subtree of `root` that
/// are in flow from where `root` stands. `root` is the part's first element,
/// and its own parent. An element out of flow inside a paragraph stays, with
/// its subtree, since layout reads the text system's data for a paragraph by
/// offset, but makes no box in the part.
fn gather(scratch: *Scratch, tape: *const Tape, root: u32) Allocator.Error!void {
    const gpa = scratch.gpa;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const part = &scratch.part;
    part.nodes.clearRetainingCapacity();
    part.rare_layouts.clearRetainingCapacity();
    part.grids.clearRetainingCapacity();
    scratch.part_nodes.clearRetainingCapacity();
    try scratch.before.resize(gpa, nodes.len + 1);
    const before = scratch.before.items;

    // A tape with no paragraph keeps no element out of flow, so it takes the
    // copies that look for none.
    if (tape.declaredParagraphs().len == 0) {
        _ = try gatherNodes(scratch, tape, ends, root, false);
        try gatherRecords(scratch, tape, ends, root, false);
    } else if (try gatherNodesInParagraphs(scratch, tape, ends, root)) {
        try gatherKeptRecords(scratch, tape, ends, root);
    } else {
        try gatherRecords(scratch, tape, ends, root, false);
    }
    const kept: u32 = @intCast(scratch.part_nodes.items.len);

    try part.nodes.ensureTotalCapacity(gpa, kept);
    for (scratch.part_nodes.items) |n| {
        var element = nodes.get(n);
        element.end = before[element.end];
        element.parent = if (n == root) 0 else before[element.parent];
        part.nodes.appendAssumeCapacity(element);
    }
    const first_grid = std.sort.lowerBound(Tape.Grid, tape.grids.items, root, orderGrid);
    for (tape.grids.items[first_grid..]) |record| {
        if (record.node >= ends[root]) break;
        if (!isKept(scratch, record.node)) continue;
        var copy = record;
        copy.node = before[record.node];
        try part.grids.append(gpa, copy);
    }
    try part.copyDirections(gpa, tape, .{ .nodes = scratch.part_nodes.items });
}

/// The walk of `gather`: notes in `scratch.part_nodes` each element of the
/// subtree of `root` that the part holds, and in `scratch.before` how many of
/// them stand before each element of the tape. With `in_paragraphs`, an
/// element out of flow that a paragraph of the part holds stays, and the walk
/// returns whether one did.
inline fn gatherNodes(scratch: *Scratch, tape: *const Tape, ends: []const u32, root: u32, comptime in_paragraphs: bool) Allocator.Error!bool {
    const gpa = scratch.gpa;
    const before = scratch.before.items;
    const outs = scratch.outs.items;
    var next_out = std.sort.upperBound(u32, outs, root, orderU32);
    var i = root;
    var kept: u32 = 0;
    // The end of the paragraph around the element out of flow that the walk
    // kept last.
    var paragraph_end: u32 = 0;
    var has_kept_out = false;
    while (i < ends[root]) {
        if (next_out < outs.len and outs[next_out] == i) keep: {
            if (in_paragraphs) {
                if (i >= paragraph_end) paragraph_end = paragraphEndAround(tape, root, i);
                if (i < paragraph_end) {
                    next_out += 1;
                    has_kept_out = true;
                    break :keep;
                }
            }
            const stop = ends[i];
            while (i < stop) : (i += 1) before[i] = kept;
            while (next_out < outs.len and outs[next_out] < stop) next_out += 1;
            continue;
        }
        before[i] = kept;
        try scratch.part_nodes.append(gpa, i);
        kept += 1;
        i += 1;
    }
    before[ends[root]] = kept;
    return has_kept_out;
}

/// Copies into the part the record of each element it holds, renumbered.
/// With `has_kept_out`, an element out of flow that stays takes no room in
/// flow (CSS 2.2 §9.6), so its record says it makes no box, unless the
/// paragraph's lines hold it as a float or an atomic inline, which layout
/// sizes on its own.
inline fn gatherRecords(scratch: *Scratch, tape: *const Tape, ends: []const u32, root: u32, comptime has_kept_out: bool) Allocator.Error!void {
    const before = scratch.before.items;
    const outs = scratch.outs.items;
    const first_flexbox = std.sort.lowerBound(Tape.RareLayout, tape.rare_layouts.items, root, orderRareLayout);
    var next_kept = if (has_kept_out) std.sort.upperBound(u32, outs, root, orderU32) else {};
    for (tape.rare_layouts.items[first_flexbox..]) |flexbox| {
        if (flexbox.node >= ends[root]) break;
        if (has_kept_out) {
            while (next_kept < outs.len and outs[next_kept] < flexbox.node) : (next_kept += 1) try keepOut(scratch, outs[next_kept]);
        }
        if (!isKept(scratch, flexbox.node)) continue;
        var copy = flexbox;
        copy.node = before[flexbox.node];
        if (has_kept_out and next_kept < outs.len and outs[next_kept] == flexbox.node) {
            if (!isInLines(tape, flexbox.node)) copy.display = .none;
            next_kept += 1;
        }
        try scratch.part.rare_layouts.append(scratch.gpa, copy);
    }
    if (has_kept_out) {
        while (next_kept < outs.len and outs[next_kept] < ends[root]) : (next_kept += 1) try keepOut(scratch, outs[next_kept]);
    }
}

/// `gatherNodes` for a tape that declares a paragraph. Out of line, as
/// `gatherKeptRecords` is, since in line it makes the walk of a tape with no
/// paragraph keep the tape's ends on the stack.
noinline fn gatherNodesInParagraphs(scratch: *Scratch, tape: *const Tape, ends: []const u32, root: u32) Allocator.Error!bool {
    return gatherNodes(scratch, tape, ends, root, true);
}

/// `gatherRecords` for a part that keeps an element out of flow.
noinline fn gatherKeptRecords(scratch: *Scratch, tape: *const Tape, ends: []const u32, root: u32) Allocator.Error!void {
    return gatherRecords(scratch, tape, ends, root, true);
}

/// The end of the nearest paragraph around element `n` of `tape` that the
/// part of `root` holds, `root` itself among them, or 0 when it holds none.
/// `n` is inside `root`.
fn paragraphEndAround(tape: *const Tape, root: u32, n: u32) u32 {
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    var at = n;
    while (at != root) {
        at = parents[at];
        if (isParagraphBox(tape, at)) return nodes.items(.end)[at];
    }
    return 0;
}

/// Gives element `n` of the tape, out of flow and with no record of its
/// own, a record in the part that `gather` is making that says it makes no
/// box, when the part keeps it.
fn keepOut(scratch: *Scratch, n: u32) Allocator.Error!void {
    if (!isKept(scratch, n)) return;
    try scratch.part.rare_layouts.append(scratch.gpa, .{ .node = scratch.before.items[n], .display = .none });
}

/// Whether a paragraph's lines hold element `n` of `tape` as a float or an
/// atomic inline, as `sizeFloats` of layout.zig finds one: it is one, and no
/// float or atomic inline stands between it and the nearest paragraph
/// around it.
fn isInLines(tape: *const Tape, n: u32) bool {
    if (inline_layout.floatOf(tape, n) == .none and !inline_layout.isWhole(tape, n)) return false;
    const parents = tape.nodes.items(.parent);
    var at = parents[n];
    while (true) : (at = parents[at]) {
        if (isParagraphBox(tape, at)) return true;
        if (at == 0 or inline_layout.floatOf(tape, at) != .none or inline_layout.isWhole(tape, at)) return false;
    }
}

/// Whether a float or an atomic inline stands between element `n` of `tape`,
/// out of flow, and the nearest paragraph around it.
fn isInsideWhole(tape: *const Tape, n: u32) bool {
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (at != 0) {
        at = parents[at];
        if (isParagraphBox(tape, at)) return false;
        if (inline_layout.floatOf(tape, at) != .none or inline_layout.isWhole(tape, at)) return true;
    }
    return false;
}

/// Whether element `n` of the tape is in the part that `gather` made last.
fn isKept(scratch: *const Scratch, n: u32) bool {
    const at = scratch.before.items[n];
    return at < scratch.part_nodes.items.len and scratch.part_nodes.items[at] == n;
}

/// The leaf callback of a whole tape, which hands each leaf to that of
/// `Outer` as it is.
pub fn Whole(comptime Error: type, comptime Outer: type) type {
    return struct {
        context: Context,

        pub const Around = Outer.Around;
        const Context = Outer.Context;

        pub fn size(whole: @This(), node: Tape.Node, width: ?f32) Error!geometry.Size {
            return Outer.size(whole.context, node, width);
        }

        pub fn baseline(whole: @This(), node: Tape.Node, width: f32) ?layout.Baselines {
            return layout.leafBaselines(whole.context, node, width);
        }

        pub fn leastWidth(whole: @This(), node: Tape.Node) Error!?f32 {
            return layout.slotLeastWidth(Error, whole.context, node);
        }

        pub fn sizeAround(whole: @This(), node: Tape.Node, width: f32, around: []const layout.FloatArea) Error!?geometry.Size {
            return layout.leafSizeAround(Error, whole.context, node, width, around);
        }

        pub fn alignsRows(whole: @This(), node: Tape.Node) bool {
            return layout.leafAlignsRows(whole.context, node);
        }

        pub const corner = if (layout.keepsCorners(Context)) cornerOf else {};

        fn cornerOf(whole: @This(), node: Tape.Node) *LineCache.Corner {
            return layout.leafCorner(whole.context, node);
        }
    };
}

/// The leaf callback of a part, which hands each leaf to that of `Outer` by its
/// index on the tape the part was gathered from.
pub fn Part(comptime Error: type, comptime Outer: type) type {
    return struct {
        context: Context,
        nodes: []const u32,
        scratch: *Scratch,
        /// The tape that `nodes` index.
        tape: *const Tape,
        /// Whether the part's first element stands at its static position
        /// across, and down.
        is_static: [2]bool = .{ false, false },
        /// Whether the passes move the edges down to device pixels where `Scratch`
        /// has what they noted: not in a tape cut into columns, whose cut does,
        /// nor in one whose boxes differ in writing mode.
        is_whole: bool,

        pub const Around = Outer.Around;
        const Context = Outer.Context;

        pub fn size(part: @This(), node: Tape.Node, width: ?f32) Error!geometry.Size {
            return Outer.size(part.context, @fromBackingInt(part.nodes[@backingInt(node)]), width);
        }

        pub const keeps_rects = true;

        /// Notes where an element stands, for the boxes out of flow that it
        /// contains or that would stand in it.
        pub fn keepRect(part: @This(), comptime axis: layout.Axis, node: Tape.Node, rect: Rect) void {
            if (axis == .horizontal or part.is_whole) axis.keep(&part.scratch.noted.exact.items[part.nodes[@backingInt(node)]], rect);
        }

        /// What a paragraph of the part takes of `shift`, how far the float or
        /// atomic inline around it stood from its device pixel: along an axis where
        /// the part's element keeps its static position it keeps that shift too
        /// (CSS 2.2 §10.3.7 and §10.6.4), and along an axis with an inset none. The
        /// element itself may have been that box before it left the flow, which
        /// leaves none. A part that `is_whole` starts from its exact place, which has
        /// the shift already.
        pub fn shiftOf(part: @This(), shift: LineCache.Corner) LineCache.Corner {
            if (part.is_whole or shift.eql(.{}) or !isInsideWhole(part.tape, part.nodes[0])) return .{};
            return .{ .x = if (part.is_static[0]) shift.x else 0, .y = if (part.is_static[1]) shift.y else 0 };
        }

        pub fn baseline(part: @This(), node: Tape.Node, width: f32) ?layout.Baselines {
            return layout.leafBaselines(part.context, @fromBackingInt(part.nodes[@backingInt(node)]), width);
        }

        pub fn leastWidth(part: @This(), node: Tape.Node) Error!?f32 {
            return layout.slotLeastWidth(Error, part.context, @fromBackingInt(part.nodes[@backingInt(node)]));
        }

        pub fn sizeAround(part: @This(), node: Tape.Node, width: f32, around: []const layout.FloatArea) Error!?geometry.Size {
            return layout.leafSizeAround(Error, part.context, @fromBackingInt(part.nodes[@backingInt(node)]), width, around);
        }

        pub fn alignsRows(part: @This(), node: Tape.Node) bool {
            return layout.leafAlignsRows(part.context, @fromBackingInt(part.nodes[@backingInt(node)]));
        }

        pub const corner = if (layout.keepsCorners(Context)) cornerOf else {};

        fn cornerOf(part: @This(), node: Tape.Node) *LineCache.Corner {
            return layout.leafCorner(part.context, @fromBackingInt(part.nodes[@backingInt(node)]));
        }
    };
}

/// Lays out the part that `gather` made last in `space`, and copies each
/// rectangle back to the tape moved by `by`. `is_static` says whether the
/// part's first element stands at its static position across, and down.
/// Returns the part's size with the margins of its first element.
fn layOutPart(
    comptime Error: type,
    scratch: *Scratch,
    tape: *Tape,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
    by: Point,
    is_static: [2]bool,
) Error!geometry.Size {
    const part = &scratch.part;
    const own: Part(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context, .nodes = scratch.part_nodes.items, .scratch = scratch, .tape = tape, .is_static = is_static, .is_whole = isWhole(scratch, tape) };
    const leaf = leaf_callback.given(&own);
    part.layout_scratch = tape.layout_scratch;
    defer part.layout_scratch = null;
    // The part's texts keep their payloads, which index the tape's texts,
    // and layout reads them to tell an inline block that holds a
    // paragraph.
    part.texts = tape.texts;
    defer part.texts = .empty;
    const size = try layout.runInFlow(Error, part, space, leaf, @TypeOf(leaf).size);
    copyBack(scratch, tape, by);
    return size;
}

/// `Part.is_whole` of the parts of `tape`.
fn isWhole(scratch: *const Scratch, tape: *const Tape) bool {
    return !scratch.is_cut and !tape.layout_scratch.?.apart.has_modes;
}

/// How large element `n`, the root of the part that `layOutPart` laid out last,
/// is before its edges moved to device pixels. A part whose boxes differ in
/// writing mode notes no width.
fn exactSize(scratch: *const Scratch, tape: *const Tape, n: u32) geometry.Size {
    const width = scratch.noted.exact.items[n].w;
    return .{
        .w = if (width == 0) scratch.part.nodes.items(.rect)[0].w else width,
        .h = tape.layout_scratch.?.root_height,
    };
}

/// Forgets what the last try of element `n` noted, before another.
fn forgetExact(scratch: *Scratch, n: u32) void {
    scratch.noted.exact.items[n] = .{};
}

/// How far from its device pixel a margin box starts along an axis where its
/// leading inset `leading` alone places it in a containing block that starts at
/// `at`, or 0 where its size may have a part in that.
fn leadingOff(at: f32, leading: ?f32, trailing: ?f32, margins: [2]?f32, scale: f32) f32 {
    const lead = leading orelse return 0;
    if (trailing != null and (margins[0] == null or margins[1] == null)) return 0;
    return offPixel(at + lead, scale);
}

/// What to take from a place in the flow of `tape` before it goes to the nearest
/// device pixels at `scale`, so that one halfway between two goes where
/// `layout.halvesOf` puts an edge in flow.
fn leanOf(tape: *const Tape, scale: f32) Point {
    const halves = layout.halvesOf(frameOf(tape) orelse return .{});
    return .{ .x = (0.5 - halves[0]) / scale, .y = (0.5 - halves[1]) / scale };
}

/// How far `x` stands from the device pixel nearest it at `scale`.
fn offPixel(x: f32, scale: f32) f32 {
    const off = x - @floor(x * scale + 0.5) / scale;
    return if (@abs(off) * scale <= wrap.tolerance) 0 else off;
}

/// `rect`, whose edges layout moved to device pixels, as far from its pixels as
/// `exact` was before, and as large, but along an axis where it is another size
/// altogether, as a table without its captions.
pub fn unsnapped(rect: Rect, exact: Rect, scale: f32) Rect {
    const off = offPixels(.{ .x = exact.x, .y = exact.y }, scale);
    return .{
        .x = rect.x + off.x,
        .y = rect.y + off.y,
        .w = if (@abs(exact.w - rect.w) * scale < 1) exact.w else rect.w,
        .h = if (@abs(exact.h - rect.h) * scale < 1) exact.h else rect.h,
    };
}

/// `offPixel` of both coordinates of `point`, for about the cost of one.
fn offPixels(point: Point, scale: f32) Point {
    const Pair = @Vector(2, f32);
    const at: Pair = .{ point.x, point.y };
    const scales: Pair = @splat(scale);
    const off = at - @floor(at * scales + @as(Pair, @splat(0.5))) / scales;
    const is_on = @abs(off) * scales <= @as(Pair, @splat(wrap.tolerance));
    const x, const y = @select(f32, is_on, @as(Pair, @splat(0)), off);
    return .{ .x = x, .y = y };
}

/// Whether `a` and `b` stand apart along an axis on the device pixels at `scale`.
fn isApart(a: Point, b: Point, scale: f32) bool {
    const Pair = @Vector(2, f32);
    const way = @as(Pair, .{ a.x, a.y }) - @as(Pair, .{ b.x, b.y });
    return @reduce(.Or, @abs(way) * @as(Pair, @splat(scale)) > @as(Pair, @splat(wrap.tolerance)));
}

/// The least width of the root of the part that `layOutPart` laid out last
/// in `space`, as `layout.leastWidth` finds it.
fn leastWidthOfPart(
    comptime Error: type,
    scratch: *Scratch,
    tape: *Tape,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!f32 {
    const part = &scratch.part;
    const own: Part(Error, leaf_callback.Outer(Error, @TypeOf(context), leafSize)) = .{ .context = context, .nodes = scratch.part_nodes.items, .scratch = scratch, .tape = tape, .is_whole = isWhole(scratch, tape) };
    const leaf = leaf_callback.given(&own);
    part.layout_scratch = tape.layout_scratch;
    defer part.layout_scratch = null;
    part.texts = tape.texts;
    defer part.texts = .empty;
    return layout.leastWidth(Error, part, space, leaf, @TypeOf(leaf).size);
}

/// Copies each rectangle of the part back to the element of the tape it
/// stands for, moved by `by`.
fn copyBack(scratch: *Scratch, tape: *Tape, by: Point) void {
    const rects = tape.nodes.items(.rect);
    for (scratch.part_nodes.items, scratch.part.nodes.items(.rect)) |n, rect| {
        rects[n] = .{ .x = rect.x + by.x, .y = rect.y + by.y, .w = rect.w, .h = rect.h };
    }
    if (tape.layout_scratch.?.has_padding_share) layout.copyPadding(tape, &scratch.part, scratch.part_nodes.items);
}

/// The way from `from` to the device pixel nearest `to` at `scale`, in whole
/// device pixels, so that the edges layout snapped stay snapped. The two ends
/// are rounded and not the distance, whose half pixel would move an element
/// that stands on its pixel to the next.
pub fn wayTo(to: Point, from: Point, scale: f32) Point {
    return .{
        .x = (@floor(to.x * scale + 0.5) - @floor(from.x * scale + 0.5)) / scale,
        .y = (@floor(to.y * scale + 0.5) - @floor(from.y * scale + 0.5)) / scale,
    };
}

/// How an element out of flow lays out along one axis, and the space its
/// part lays out in along it.
const Along = struct {
    sizing: style.Sizing,
    space: f32,
};

/// The sizing that an element out of flow lays out by along one axis, by
/// CSS 2.2 section 10.3.7 across and 10.6.4 down: an `auto` size between two
/// insets fills what they leave, and beside an `auto` inset, an `auto` width
/// shrinks to fit the room left from its leading edge and an `auto` height is
/// the content's. `basis` is the containing block's size, `lead` the leading
/// inset, or the static position's distance from the containing block's edge,
/// and `margins` the two margins that are not `auto`.
fn along(sizing: style.Sizing, basis: f32, leading: ?f32, trailing: ?f32, lead: f32, margins: f32, is_across: bool) Along {
    return switch (sizing) {
        .fit => |fit| if (leading != null and trailing != null)
            .{ .sizing = .{ .grow = 1 }, .space = basis - leading.? - trailing.? }
        else if (!is_across)
            .{ .sizing = sizing, .space = basis }
        else
            .{ .sizing = .{ .fit = .{ .min = fit.min, .max = @min(fit.max, @max(basis - lead - (trailing orelse 0) - margins, 0)) } }, .space = basis },
        .grow => .{ .sizing = .{ .grow = 1 }, .space = basis - lead - (trailing orelse 0) },
        .fixed, .percent, .min_content, .max_content, .fit_content => .{ .sizing = sizing, .space = basis },
    };
}

/// Makes each size of `root` that `calculations` says is over `stretch` one
/// that grows, to which `along` gives the room between the insets.
noinline fn growStretched(root: *Tape.Layout, calculations: *const style.Calculations) void {
    if (layout.isOverStretch(calculations.width)) root.width = .{ .grow = 1 };
    if (layout.isOverStretch(calculations.height)) root.height = .{ .grow = 1 };
}

/// Where an element out of flow goes along one axis, as the distance of its
/// border edge from the containing block's leading edge, by sections 10.3.7
/// and 10.6.4: from its leading inset, from its trailing inset, or at its
/// static position `static`. `size` is its border box and the margins are
/// null for `auto`. With both insets, `auto` margins share the room left, and
/// where nothing is `auto` the side the containing block starts on holds,
/// which is the right one across when it `is_reversed`. Two `auto` margins
/// along the lines of the containing block, as `is_along` has them, are never
/// negative.
fn placeAlong(basis: f32, leading: ?f32, trailing: ?f32, size: f32, margin_leading: ?f32, margin_trailing: ?f32, static: f32, is_along: bool, is_reversed: bool) f32 {
    const before = margin_leading orelse 0;
    const after = margin_trailing orelse 0;
    if (leading) |lead| {
        if (trailing) |trail| {
            const free = basis - lead - trail - size;
            if (margin_leading == null) {
                if (margin_trailing != null) return lead + free - after;
                const half = free / 2;
                if (!is_along or half >= 0) return lead + half;
                return if (is_reversed) lead + free else lead;
            }
            if (is_reversed and margin_trailing != null) return lead + free - after;
        }
        return lead + before;
    }
    if (trailing) |trail| return basis - trail - after - size;
    return static;
}

/// Where `justify` or `align-self` puts element `n`, out of flow between two
/// insets, by `alignment.Between.place`. `container` is the element that makes
/// its containing block, or null for the space. Out of line, as few boxes out
/// of flow are aligned.
noinline fn alignedBetween(tape: *const Tape, between: alignment.Between, extent: f32, margins: [2]?f32, self: grid.SelfAlignment, container: ?u32, is_across: bool, position: style.Position, n: u32) f32 {
    const around = container orelse 0;
    const way = if (is_across) wayIn(tape, around, n) else wayDown(tape, around, n);
    var aligned = between;
    if (container != null and position == .absolute and css_anchor.isScrollContainer(tape, around)) {
        const corner = scroll_origin.cornerIn(tape, around, if (turnedFlows(tape)) |turned| turned.frame else .horizontal_tb);
        aligned.reach = if (if (is_across) corner.is_right else corner.is_bottom) .low else .high;
    }
    return aligned.place(extent, margins, alignment.ofItem(alignment.alone(self), way), way.is_reversed);
}

/// Whether `justify-self` of element `n`, which is out of flow by `position`,
/// runs down and `align-self` across: by the axes of its containing block, or
/// of its parent along an axis where it stands at its static position.
noinline fn areSwapped(scratch: *const Scratch, tape: *const Tape, n: u32, parent: u32, position: style.Position, is_static: [2]bool) [2]bool {
    const turned = turnedFlows(tape) orelse return .{ false, false };
    const modes = turned.modes.items;
    const around = modes[containerAround(scratch, tape, n, position) orelse 0].isOrthogonal(turned.frame);
    const static = modes[parent].isOrthogonal(turned.frame);
    return .{ if (is_static[0]) static else around, if (is_static[1]) static else around };
}

/// The way across element `container`, from its left, for element `n`, which is
/// aligned in it.
pub fn wayIn(tape: *const Tape, container: u32, n: u32) alignment.Way {
    if (turnedFlows(tape)) |turned| return turnedWay(turned, tape, container, n, 0);
    const is_reversed = tape.isRightToLeft(container);
    return .{ .is_reversed = is_reversed, .is_leftward = false, .is_self_reversed = rareLayoutOf(tape, n).is_rtl };
}

/// The way down element `container` for element `n`, which is aligned in it.
pub fn wayDown(tape: *const Tape, container: u32, n: u32) alignment.Way {
    return turnedWay(turnedFlows(tape) orelse return .{}, tape, container, n, 1);
}

/// The way of `wayIn`, or of `wayDown` where `axis` is one, on a tape with
/// more than one writing mode. `left` is where the lines of the container
/// start that read left to right, also where they run down (css-align-3 §4.1).
fn turnedWay(turned: *const flows.Scratch, tape: *const Tape, container: u32, n: u32, axis: u1) alignment.Way {
    return .{
        .is_reversed = startsReversed(tape, container)[axis],
        .is_leftward = flows.isReversed(turned.modes.items[container], false, turned.frame)[axis],
        .is_self_reversed = startsReversed(tape, n)[axis],
    };
}

/// Whether the containing block of element `n`, which is out of flow by
/// `position`, reads from right to left. Only a box with both insets across
/// asks, since the walk to its containing block costs each box about thirty
/// instructions.
inline fn isContainerReversed(scratch: *const Scratch, tape: *const Tape, n: u32, position: style.Position, comptime can_turn: bool) bool {
    if (can_turn and turnedFlows(tape) != null) return startsReversed(tape, containerAround(scratch, tape, n, position) orelse 0)[0];
    if (tape.inherited.items.len == 0) return tape.isRightToLeft(0);
    return tape.isRightToLeft(containerAround(scratch, tape, n, position) orelse 0);
}

/// The insets of an element of the top layer that stands against the
/// window, which declares `inset`: those of the user agent's look of a
/// modal dialog, 0 on every side (HTML §15.3.4), where it declares none.
pub fn topInset(inset: style.Inset) style.Inset {
    return if (std.meta.eql(inset, style.Inset{})) .zero else inset;
}

/// The margins of such an element, which declares `margin`: `auto` on
/// each side it leaves as it comes, as the user agent's look of a modal
/// dialog has them. A side set to 0 is one left as it comes.
pub fn topMargin(margin: style.Margin) style.Margin {
    var made = margin;
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (std.meta.eql(@field(made, side), style.Length.zero)) @field(made, side) = .auto;
    }
    return made;
}

/// `along` for such an element: where it declares no size, its size is
/// `fit-content`, as the user agent's look of a modal dialog has it: its
/// content's height, and across, its content's width, no larger than the
/// room inside its insets and its margins (CSS 2.2 §10.3.7's shrink-to-fit).
/// `placeOut` keeps it no narrower than its content's least width.
fn topAlong(sizing: style.Sizing, basis: f32, leading: ?f32, trailing: ?f32, lead: f32, margins: f32, is_across: bool) Along {
    if (!std.meta.eql(sizing, style.Sizing.auto)) return along(sizing, basis, leading, trailing, lead, margins, is_across);
    if (!is_across) return .{ .sizing = .auto, .space = basis };
    return .{ .sizing = .{ .fit = .{ .max = @max(basis - lead - (trailing orelse 0) - margins, 0) } }, .space = basis };
}

/// What an element out of flow is placed against.
const Against = enum {
    /// A box, on a tape with no grid and no gutter, which so looks for none.
    boxes,
    /// A box or the grid area of one.
    grids,
    /// Either, on a tape with columns, which something may span.
    columns,
    /// The window, as an element of the top layer, which `placeTop` lays out.
    window,

    /// Whether a grid of `tape` may set where an element stands.
    inline fn hasGrid(comptime against: Against, tape: *const Tape) bool {
        return against == .grids or (against == .columns and tape.grids.items.len != 0);
    }
};

/// Places the elements out of flow of a tape with a grid, whose areas `gather`
/// has listed, with an element that takes something from an anchor, or with a
/// containing block among the runs of a paragraph. Out of line, so that a tape
/// with none of them runs its loop alone.
noinline fn placeInAreas(
    comptime Error: type,
    scratch: *Scratch,
    tape: *Tape,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!void {
    const nodes = tape.nodes.slice();
    const can_turn = comptime leaf_callback.isNested(@TypeOf(context));
    const is_vertical = can_turn and tape.layout_scratch.?.apart.has_modes;
    const turned = if (can_turn) turnedFlows(tape) else null;
    const base: Home = if (turned) |found| .of(found, scratch, tape, space) else undefined;
    defer if (turned != null) base.turnBack(scratch, tape);
    const home = if (can_turn) (if (turned != null) &base else null) else {};
    const anchors = css_anchor.Declared.taking(scratch);
    if (anchors != null) clearOuts(scratch, tape);
    for (if (anchors) |declared| try css_anchor.sequence(declared, scratch, tape, space.scale) else scratch.outs.items) |n| {
        const is_held = if (anchors) |declared| css_anchor.isHeld(declared, tape, n) else false;
        const own_space = if (turned != null) base.turnFor(scratch, tape, n, is_held) else space;
        try grid_area.markEmpty(scratch, tape, n);
        holdBlockOverLines(scratch, tape, n, space.scale);
        if (is_held) {
            try placeFitting(Error, anchors.?, scratch, tape, n, own_space, context, leafSize, home);
            continue;
        }
        // A call of `placeOut` costs a box with nothing inside more than its
        // place does.
        if (!is_vertical and isPlainLeaf(tape, nodes, n) and scratch.recordOf(n).?.position != .anchored)
            placeLeaf(.grids, scratch, tape, nodes, n, space)
        else
            try placeOut(.grids, Error, scratch, tape, nodes, n, own_space, context, leafSize, home);
    }
    if (anchors) |declared| try hideAnchored(declared, scratch, tape);
}

/// Hides each element that its anchor leaves without a place
/// (css-anchor-position-1 §6.6).
noinline fn hideAnchored(declared: *const css_anchor.Declared, scratch: *Scratch, tape: *Tape) Allocator.Error!void {
    for (declared.entries.items) |*entry| {
        if (entry.is_hidden and css_anchor.isHeld(declared, tape, entry.node)) try hide(scratch, tape, entry.node);
    }
}

/// `placeOut` for an element that takes from an anchor or tries more than one
/// position: in the first of its positions in which its margin box does not run
/// past the space between its insets, or in the one it was in where it fits in
/// none (css-anchor-position-1 §6.5).
noinline fn placeFitting(
    comptime Error: type,
    declared: *css_anchor.Declared,
    scratch: *Scratch,
    tape: *Tape,
    n: u32,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
    home: if (leaf_callback.isNested(@TypeOf(context))) ?*const Home else void,
) Error!void {
    try declared.refreshStickies(scratch, tape);
    var trials: css_anchor.Trials = try .init(declared, scratch, tape, n, space);
    var option: ?u8 = trials.first();
    while (option) |tried| {
        try css_anchor.hold(declared, scratch, tape, n, space, tried);
        defer css_anchor.release(declared, scratch, tape, n);
        const block = declared.held.?.block;
        const room = insetBlockOf(scratch, tape, n, block);
        // Where the insets cross, nothing fits.
        if ((room.w >= 0 and room.h >= 0) or trials.isLast()) {
            forgetExact(scratch, n);
            if (scratch.is_cut)
                try placeOut(.columns, Error, scratch, tape, tape.nodes.slice(), n, space, context, leafSize, home)
            else
                try placeOut(.grids, Error, scratch, tape, tape.nodes.slice(), n, space, context, leafSize, home);
        }
        option = try trials.after(declared, scratch, tape, marginBoxOf(scratch, tape, n, block), room, space.scale);
        if (option != null or !scratch.is_cut) continue;
        const base: ?*const Home = if (comptime leaf_callback.isNested(@TypeOf(context))) home else null;
        const own = if (base) |found| found.turned.frame else undefined;
        try cutOut(scratch, tape, n, space, base);
        // `release` puts back what the element declares in this flow.
        if (base) |found| _ = found.turnTo(scratch, tape, own);
    }
}

/// The space between the insets of element `n` in its containing block `cb`,
/// in which an `auto` inset is 0 (css-anchor-position-1 §6.2). One of its sizes
/// is negative where the insets cross.
pub fn insetBlockOf(scratch: *const Scratch, tape: *const Tape, n: u32, cb: Rect) Rect {
    const flexbox = rareLayoutOf(tape, n);
    const inset = scratch.recordOf(n).?.inset;
    const offsets = insetsIn(tape, &flexbox, .{ .w = cb.w, .h = cb.h });
    const left = resolveLength(inset.left, offsets.left, cb.w) orelse 0;
    const top = resolveLength(inset.top, offsets.top, cb.h) orelse 0;
    return .{
        .x = cb.x + left,
        .y = cb.y + top,
        .w = cb.w - left - (resolveLength(inset.right, offsets.right, cb.w) orelse 0),
        .h = cb.h - top - (resolveLength(inset.bottom, offsets.bottom, cb.h) orelse 0),
    };
}

/// The margin box of element `n`, placed last in its containing block `cb`,
/// in which an `auto` margin is 0.
fn marginBoxOf(scratch: *const Scratch, tape: *const Tape, n: u32, cb: Rect) Rect {
    const flexbox = rareLayoutOf(tape, n);
    const line = lineOf(scratch, tape, n, cb);
    const margins = marginsIn(tape, &flexbox, line);
    const left = resolveLength(flexbox.margin.left, margins.left, line) orelse 0;
    const top = resolveLength(flexbox.margin.top, margins.top, line) orelse 0;
    const rect = exactRectOf(scratch, tape, n);
    return .{
        .x = rect.x - left,
        .y = rect.y - top,
        .w = rect.w + left + (resolveLength(flexbox.margin.right, margins.right, line) orelse 0),
        .h = rect.h + top + (resolveLength(flexbox.margin.bottom, margins.bottom, line) orelse 0),
    };
}

/// How long the lines of `cb` are, the containing block of element `n`, which
/// a percent margin or padding of the element is of, along both axes
/// (css-writing-modes-4 §7.2).
noinline fn lineOf(scratch: *const Scratch, tape: *const Tape, n: u32, cb: Rect) f32 {
    const turned = turnedFlows(tape) orelse return cb.w;
    const around = containerAround(scratch, tape, n, scratch.positionOf(n)) orelse 0;
    return if (turned.modes.items[around].isOrthogonal(turned.frame)) cb.h else cb.w;
}

/// Whether `inner` is within `outer`, give or take the half of a device pixel
/// by which the edges of a box may have moved to the grid of them.
pub fn isWithin(inner: Rect, outer: Rect, scale: f32) bool {
    const slack = 0.51 / scale;
    return inner.x >= outer.x - slack and inner.y >= outer.y - slack and
        inner.x + inner.w <= outer.x + outer.w + slack and inner.y + inner.h <= outer.y + outer.h + slack;
}

/// Empties the rectangles that the last layout gave the elements out of flow,
/// so that the size of what a scroll container holds counts none before it is
/// placed.
noinline fn clearOuts(scratch: *const Scratch, tape: *Tape) void {
    const nodes = tape.nodes.slice();
    for (scratch.outs.items) |n| @memset(nodes.items(.rect)[n..nodes.items(.end)[n]], .{});
}

/// Lays out element `n`, which is out of flow, after its containing block
/// and its parent, and puts it in place. `nodes` is the slice of the tape's
/// columns, which the caller makes once for all of its elements.
fn placeOut(
    comptime against: Against,
    comptime Error: type,
    scratch: *Scratch,
    tape: *Tape,
    nodes: std.MultiArrayList(Tape.Element).Slice,
    n: u32,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
    home: if (leaf_callback.isNested(@TypeOf(context))) ?*const Home else void,
) Error!void {
    const is_top = against == .window;
    const turned = if (comptime leaf_callback.isNested(@TypeOf(context))) turnedFlows(tape) else null;
    const record = scratch.recordOf(n).?;
    if (!is_top) switch (record.position) {
        // A sheet may place it as it does a `fixed` element.
        .anchored => |anchored| if ((against != .grids and against != .columns) or heldOf(scratch) == null) return placeAnchored(Error, scratch, tape, n, anchored, space, context, leafSize),
        else => {},
    };
    try gather(scratch, tape, n);
    const lean: Point = if (comptime leaf_callback.isNested(@TypeOf(context))) leanOf(tape, space.scale) else .{};
    const cb = switch (against) {
        .boxes, .grids => containingBlock(against, scratch, tape, nodes, n, record.position, space),
        .columns => if (heldOf(scratch)) |taken| taken.block else blockPastSpans(scratch, tape, n, record.position, space),
        .window => topBlock(scratch, space, nodes.items(.rect)[0]),
    };
    const flexbox = rareLayoutOf(tape, n);

    // An element of the top layer takes a modal dialog's look where it
    // left its fields as they come.
    const inset = if (is_top) topInset(record.inset) else record.inset;
    const margin = if (is_top) topMargin(flexbox.margin) else flexbox.margin;
    const offsets = insetsIn(tape, &flexbox, .{ .w = cb.w, .h = cb.h });
    const left = resolveLength(inset.left, offsets.left, cb.w);
    const right = resolveLength(inset.right, offsets.right, cb.w);
    const top = resolveLength(inset.top, offsets.top, cb.h);
    const bottom = resolveLength(inset.bottom, offsets.bottom, cb.h);
    const line = if (turned != null) lineOf(scratch, tape, n, cb) else cb.w;
    const margins = marginsIn(tape, &flexbox, line);
    const margin_left = resolveLength(margin.left, margins.left, line);
    const margin_right = resolveLength(margin.right, margins.right, line);
    const margin_top = resolveLength(margin.top, margins.top, line);
    const margin_bottom = resolveLength(margin.bottom, margins.bottom, line);

    // The static position before the element's size is known, at the start
    // of its parent's content box, which is where the room it may take
    // across starts.
    const parent = boxParent(tape, n);
    const content = if (against.hasGrid(tape)) staticBox(scratch, tape, nodes, n, parent, record.position, cb) else inside(exactRect(scratch, tape, nodes, parent), nodes.items(.layout)[parent].padding);
    const start: Point = .{ .x = content.x - cb.x, .y = content.y - cb.y };

    // A box that its alignment moves between two insets fits its content
    // (css-align-3 §6.1).
    const is_static_block = left == null and right == null and isBlockContainer(tape, parent);
    const justify = if (against != .grids)
        .auto
    else if (is_static_block)
        grid_area.staticJustify(tape, n, parent)
    else
        grid_area.justifySelf(tape, n);
    // Where lines run down the containing block, the two change places.
    const is_swapped: [2]bool = if (turned != null) areSwapped(scratch, tape, n, parent, record.position, .{ left == null and right == null, top == null and bottom == null }) else .{ false, false };
    const self_across: grid.SelfAlignment = if (is_swapped[0]) alignment.alone(alignment.inGrid(flexbox.align_self)) else justify;
    const held = if (against == .grids or against == .columns) heldOf(scratch) else null;
    var fills: [2]bool = .{ against != .grids or alignment.isFilling(self_across), is_top or flexbox.align_self == .auto or alignment.isFilling(alignment.inGrid(flexbox.align_self)) };
    if (turned != null) fills = .{ is_top or alignment.isFilling(self_across), is_top or alignment.isFilling(if (is_swapped[1]) justify else alignment.inGrid(flexbox.align_self)) };
    if (held) |taken| fills = .{ taken.isFilling(0, fills[0]), taken.isFilling(1, fills[1]) };

    const root = &scratch.part.nodes.items(.layout)[0];
    keepRigid(scratch);
    if (!is_top and flexbox.aspect_ratio > 0) {
        const room: geometry.Size = .{
            .w = cb.w - (left orelse 0) - (right orelse 0) - (margin_left orelse 0) - (margin_right orelse 0),
            .h = cb.h - (top orelse 0) - (bottom orelse 0) - (margin_top orelse 0) - (margin_bottom orelse 0),
        };
        ratio.holdOut(root, &scratch.part.rare_layouts.items[0], lengthsOf(tape, &flexbox), room, cb.h, .{ left != null and right != null and fills[0], top != null and bottom != null and fills[1] });
    }
    const declared_width = root.width;
    const declared_height = root.height;
    if (declared_width == .percent or declared_height == .percent) growStretched(root, &lengthsOf(tape, &flexbox).calculations);
    // From where the block it stands in starts, the room across lies on
    // that block's other side.
    const reversed: [2]bool = if (turned != null) startsReversed(tape, parent) else .{ tape.isRightToLeft(parent), false };
    const is_reversed = reversed[0];
    const lead_across = left orelse if (right != null)
        0
    else if (!fills[0] and is_static_block)
        alignment.outOfReach(alignment.ofItem(self_across, wayIn(tape, parent, n)), cb.w, start.x, content.w)
    else if (is_reversed) cb.w - (start.x + content.w) else start.x;
    const lead_down = top orelse if (bottom != null) 0 else if (reversed[1]) cb.h - (start.y + content.h) else start.y;
    const margins_across = (margin_left orelse 0) + (margin_right orelse 0);
    const margins_down = (margin_top orelse 0) + (margin_bottom orelse 0);
    // A table fits its columns between two insets too (CSS 2.2 §17.5.2).
    const is_fitted = is_top or flexbox.display == .table;
    const across = if (is_fitted) fitted: {
        var made = topAlong(root.width, cb.w, left, right, lead_across, margins_across, true);
        // Its room is never wider than its containing block, wherever its
        // insets put it (css-tables-3 §abspos).
        if (flexbox.display == .table and made.sizing == .fit) made.sizing.fit.max = @min(made.sizing.fit.max, cb.w);
        break :fitted made;
    } else along(root.width, cb.w, if (fills[0]) left else null, right, lead_across, margins_across, true);
    var down = if (is_fitted) topAlong(root.height, cb.h, top, bottom, lead_down, margins_down, false) else along(root.height, cb.h, if (fills[1]) top else null, bottom, lead_down, margins_down, false);
    // An anchored box takes its place in the flow of the screen, where its own
    // lines may run down, no longer than the room its insets leave.
    if (turned) |found| if (held != null and down.sizing == .fit and found.modes.items[n].isOrthogonal(found.frame)) {
        @branchHint(.unlikely);
        down.space = @max(cb.h - lead_down - (bottom orelse 0), 0);
    };
    root.width = across.sizing;
    root.height = down.sizing;
    const room: layout.Space = .{ .width = across.space, .height = down.space, .scale = space.scale };
    const layout_scratch = tape.layout_scratch.?;
    layout_scratch.containing = .{ .size = .{ .w = cb.w, .h = cb.h }, .edges = line };
    defer layout_scratch.containing = null;
    const across_static = left == null and right == null;
    const down_static = top == null and bottom == null;
    const is_static: [2]bool = .{ across_static, down_static };
    // A box is laid out from where it stands between device pixels, so that its
    // edges, those of what it holds and its glyphs round as in flow. Where its
    // size has a part in that, the layout below runs again from there.
    var from = room;
    from.corner = .{
        .x = leadingOff(cb.x - lean.x, left, right, .{ margin_left, margin_right }, space.scale),
        .y = leadingOff(cb.y - lean.y, top, bottom, .{ margin_top, margin_bottom }, space.scale),
    };
    _ = try layOutPart(Error, scratch, tape, from, context, leafSize, .{}, is_static);
    // A width that shrinks to fit is the content's, bounded by the room the
    // insets leave but never narrower than the content's least width (CSS
    // 2.2 section 10.3.7). Only a box the room cut short asks for that.
    if (across.sizing == .fit and declared_width == .fit) {
        const cut = across.sizing.fit.max;
        if (cut < declared_width.fit.max and exactSize(scratch, tape, n).w >= cut) {
            const least = try leastWidthOfPart(Error, scratch, tape, room, context, leafSize);
            root.width = .{ .fit = .{ .min = across.sizing.fit.min, .max = @min(declared_width.fit.max, @max(cut, least)) } };
            forgetExact(scratch, n);
            _ = try layOutPart(Error, scratch, tape, from, context, leafSize, .{}, is_static);
        }
    }

    var placed = scratch.part.nodes.items(.rect)[0];
    const exact = exactSize(scratch, tape, n);
    placed.w = exact.w;
    placed.h = exact.h;
    const outer: geometry.Size = .{
        .w = placed.w + (margin_left orelse 0) + (margin_right orelse 0),
        .h = placed.h + (margin_top orelse 0) + (margin_bottom orelse 0),
    };
    const is_home = if (comptime leaf_callback.isNested(@TypeOf(context))) home != null and turned.?.modes.items[parent] != turned.?.frame else false;
    var static = if (is_home and (across_static or down_static))
        home.?.staticPositionOf(scratch, tape, n, parent, cb, outer)
    else
        (if (across_static or down_static) lineStatic(scratch, tape, n, outer, space) else null) orelse
            staticPosition(against, scratch, tape, n, parent, content, outer, across_static, down_static);
    const is_marker = down_static and Tape.generatedOf(nodes, n) == .marker;
    if (is_marker) {
        static.y = markerTop(scratch, tape, context, n, parent, margin_top orelse 0, space.scale) orelse static.y;
        scratch.met.has_marker = true;
    }
    const anchored: [2]?f32 = if (held) |taken| .{
        taken.offset(0, .{ left, right }, placed.w, .{ margin_left, margin_right }),
        taken.offset(1, .{ top, bottom }, placed.h, .{ margin_top, margin_bottom }),
    } else .{ null, null };
    const x = cb.x - lean.x + if (anchored[0]) |across_by|
        across_by
    else if (!fills[0] and left != null and right != null)
        alignedBetween(tape, .{ .size = cb.w, .leading = left.?, .trailing = right.? }, placed.w, .{ margin_left, margin_right }, self_across, containerAround(scratch, tape, n, record.position), true, record.position, n)
    else
        placeAlong(cb.w, left, right, placed.w, margin_left, margin_right, static.x + (margin_left orelse 0) - cb.x, !is_swapped[0], left != null and right != null and isContainerReversed(scratch, tape, n, record.position, comptime leaf_callback.isNested(@TypeOf(context))));
    const y = cb.y - lean.y + if (anchored[1]) |down_by|
        down_by
    else if (!fills[1] and top != null and bottom != null)
        alignedBetween(tape, .{ .size = cb.h, .leading = top.?, .trailing = bottom.? }, placed.h, .{ margin_top, margin_bottom }, if (is_swapped[1]) justify else alignment.inGrid(flexbox.align_self), containerAround(scratch, tape, n, record.position), false, record.position, n)
    else
        placeAlong(cb.h, top, bottom, placed.h, margin_top, margin_bottom, static.y + (margin_top orelse 0) - cb.y, is_swapped[1], turned != null and top != null and bottom != null and startsReversed(tape, containerAround(scratch, tape, n, record.position) orelse 0)[1]);
    // A marker holds one text alone, which starts at its corner.
    const corner = offPixels(.{ .x = x - (margin_left orelse 0), .y = y - (margin_top orelse 0) }, space.scale);
    if (is_marker) {
        if (comptime layout.keepsCorners(@TypeOf(context))) layout.leafCorner(context, @fromBackingInt(n + 1)).* = .fromParts(.{ @floatCast(corner.x * space.scale), @floatCast(corner.y * space.scale) });
    } else if (isApart(corner, from.corner, space.scale)) {
        from.corner = corner;
        _ = try layOutPart(Error, scratch, tape, from, context, leafSize, .{}, is_static);
        placed = scratch.part.nodes.items(.rect)[0];
    }
    scratch.noted.exact.items[n] = .{ .x = x, .y = y, .w = exact.w, .h = exact.h };
    // The captions over a table are part of the box that its insets place.
    if (flexbox.display == .table and layout_scratch.root_captions[0] != 0) placed.y = from.corner.y + (margin_top orelse 0);
    copyBack(scratch, tape, wayTo(.{ .x = x, .y = y }, .{ .x = placed.x, .y = placed.y }, space.scale));
    if (against == .boxes or against == .grids or (is_top and !scratch.is_cut)) try moveRelative(comptime leaf_callback.isNested(@TypeOf(context)), scratch, tape, n, nodes.items(.end)[n], space);
}

/// Takes the `flex` of the element whose part `gather` made last: a box out
/// of flow is no flex item (css-flexbox-1 §4.1), and the root of a tape
/// grows and shrinks as one.
fn keepRigid(scratch: *Scratch) void {
    const records = scratch.part.rare_layouts.items;
    if (records.len > 0 and records[0].node == 0) records[0].flex = .{};
}

/// Lays out element `n`, which is anchored and stands against the window,
/// as `placeOut` lays out a `fixed` element, with a modal dialog's look
/// where it left its fields as they come. Out of line, so that what `run`
/// inlines of `placeOut` stays small: in line, it costs a frame about one
/// instruction more for each absolute box.
noinline fn placeTop(
    comptime Error: type,
    scratch: *Scratch,
    tape: *Tape,
    n: u32,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!void {
    return placeOut(.window, Error, scratch, tape, tape.nodes.slice(), n, space, context, leafSize, if (comptime leaf_callback.isNested(@TypeOf(context))) null else {});
}

/// Lays out element `n`, which is anchored, as `placeOut` lays out a
/// `fixed` element with `auto` insets, but with its content unbounded along
/// an axis where it fits its content, and puts it beside its anchor inside
/// the space its view lays out in by `anchor.place`. The top layer
/// moves it again once the window has placed every view, for the window's
/// edges.
fn placeAnchored(
    comptime Error: type,
    scratch: *Scratch,
    tape: *Tape,
    n: u32,
    anchored: style.Anchor,
    space: layout.Space,
    context: anytype,
    comptime leafSize: fn (@TypeOf(context), node: Tape.Node, width: ?f32) Error!geometry.Size,
) Error!void {
    // One that stands against the window lays out as a `fixed` one, and
    // the top layer places it.
    if (anchored.is_fixed) return placeTop(Error, scratch, tape, n, space, context, leafSize);
    try gather(scratch, tape, n);
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const bounds = initialBlock(space, rects[0]);
    const root = &scratch.part.nodes.items(.layout)[0];
    keepRigid(scratch);
    if (root.width == .grow) root.width = .{ .grow = 1 };
    if (root.height == .grow) root.height = .{ .grow = 1 };
    // A size that fits the content takes as much as the content needs:
    // the view may be far smaller than the window it opens over.
    const unbounded = std.math.inf(f32);
    const width = if (root.width == .fit) unbounded else bounds.w;
    const height = if (root.height == .fit) unbounded else bounds.h;
    _ = try layOutPart(Error, scratch, tape, .{ .width = width, .height = height, .scale = space.scale }, context, leafSize, .{}, .{ false, false });
    const placed = scratch.part.nodes.items(.rect)[0];
    const target = rects[anchorOf(tape, n, anchored)];
    const at = anchor.placeSpaced(target, .{ .w = placed.w, .h = placed.h }, anchored, bounds, spacingOf(scratch, tape, n, bounds));
    const lean: Point = if (comptime leaf_callback.isNested(@TypeOf(context))) leanOf(tape, space.scale) else .{};
    copyBack(scratch, tape, wayTo(.{ .x = at.x - lean.x, .y = at.y - lean.y }, .{ .x = placed.x, .y = placed.y }, space.scale));
    if (!scratch.is_cut) try moveRelative(comptime leaf_callback.isNested(@TypeOf(context)), scratch, tape, n, nodes.items(.end)[n], space);
}

/// The insets and the margins that anchored element `n` keeps from its
/// anchor, where a percent inset is of `bounds` along its axis and a
/// percent margin is of its width, as for any element out of flow.
pub fn spacingOf(scratch: *const Scratch, tape: *const Tape, n: u32, bounds: Rect) anchor.Spacing {
    const inset = (scratch.recordOf(n) orelse return .{}).inset;
    const flexbox = rareLayoutOf(tape, n);
    const margin = flexbox.margin;
    const lengths = lengthsOf(tape, &flexbox);
    const offsets = lengths.insetIn(.{ .w = bounds.w, .h = bounds.h });
    const margins = lengths.marginIn(bounds.w);
    return .{
        .inset = .{
            .top = resolveLength(inset.top, offsets.top, bounds.h) orelse 0,
            .right = resolveLength(inset.right, offsets.right, bounds.w) orelse 0,
            .bottom = resolveLength(inset.bottom, offsets.bottom, bounds.h) orelse 0,
            .left = resolveLength(inset.left, offsets.left, bounds.w) orelse 0,
        },
        .margin = .{
            .top = resolveLength(margin.top, margins.top, bounds.w) orelse 0,
            .right = resolveLength(margin.right, margins.right, bounds.w) orelse 0,
            .bottom = resolveLength(margin.bottom, margins.bottom, bounds.w) orelse 0,
            .left = resolveLength(margin.left, margins.left, bounds.w) orelse 0,
        },
    };
}

/// The element that element `n`, anchored by `anchored`, is placed against:
/// the one it names when the body declared that one before it, and its
/// parent otherwise, past those whose `display` is `contents`.
pub fn anchorOf(tape: *const Tape, n: u32, anchored: style.Anchor) u32 {
    const to = @backingInt(anchored.to);
    return if (to < n) to else boxParent(tape, n);
}

/// The static position of element `n`, out of flow among the runs of a
/// paragraph, in the view's coordinates: where the paragraph's lines would
/// have put its margin box, which is `outer`, as
/// `inline_layout.Scratch.staticOf` finds it, moved with the `relative` inline
/// boxes around it. Null for an element that no paragraph holds among its
/// runs, and where the lines say nothing of it.
fn lineStatic(scratch: *const Scratch, tape: *const Tape, n: u32, outer: geometry.Size, space: layout.Space) ?Point {
    const paragraphs = tape.paragraphScratch() orelse return null;
    if (paragraphs.declared.items.len == 0) return null;
    const standing = paragraphs.standingOf(tape, n) orelse return null;
    const display = rareLayoutOf(tape, n).display;
    // A box of zui's default `display` among a paragraph's runs is an
    // inline box there, as one in flow is, unless it is a grid container,
    // which is no inline box under any `display` but an atomic one.
    const is_grid = display == .flex and std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) != null;
    const is_inline = (display == .flex and !is_grid) or display.isInlineBox() or display.isAtomicInline();
    const node = paragraphs.declared.items[standing.paragraph].node;
    const is_reversed = tape.isRightToLeft(node);
    const at = paragraphs.staticOf(standing, !is_inline, is_reversed) orelse return null;
    const nodes = tape.nodes.slice();
    const content = inside(exactRect(scratch, tape, nodes, node), nodes.items(.layout)[node].padding);
    // The rectangle it is aligned in is as wide as the content box and no
    // higher than nothing for a block, and the other way about on a line
    // (css-position-3 §3.5.3).
    const room: Rect = if (at.x) |x|
        .{ .x = content.x + x / space.scale, .y = content.y + at.y / space.scale, .w = 0, .h = at.height / space.scale }
    else
        .{ .x = content.x, .y = content.y + at.y / space.scale, .w = content.w, .h = 0 };
    var static = alignedIn(tape, n, node, room, outer, at.x != null);
    const parents = nodes.items(.parent);
    var around = parents[n];
    while (around != node) : (around = parents[around]) {
        const record = scratch.recordOf(around) orelse continue;
        if (record.position != .relative) continue;
        const shift = relativeShift(true, scratch, tape, record, space);
        static.x += shift.whole.x;
        static.y += shift.whole.y;
    }
    return static;
}

/// Whether the clamp of a block hides element `n`, out of flow: its
/// containing block is an inline box that the clamp left on no line, or a
/// paragraph that it left no line (css-overflow-4 §5). An element whose
/// containing block is before the clamp's last line shows, wherever its
/// own place among the lines is.
fn isCutAway(scratch: *const Scratch, tape: *const Tape, n: u32, position: style.Position) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    if (paragraphs.declared.items.len == 0) return false;
    const around = containerAround(scratch, tape, n, position) orelse return false;
    if (paragraphs.paragraphOfNode(around)) |p| return paragraphs.isCutWhole(p);
    const standing = paragraphs.standingOf(tape, around) orelse return false;
    return paragraphs.isCut(standing);
}

/// Hides each element out of flow that the clamp of a block cut away, once
/// all of them are placed and the paragraphs inside them have their lines.
/// A pass of its own, since the test in `placeOut` costs each absolute box
/// about 29 instructions on a tape with no paragraph.
fn hideCutAway(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    const paragraphs = tape.paragraphScratch() orelse return;
    if (paragraphs.declared.items.len == 0) return;
    const ends = tape.nodes.items(.end);
    for (scratch.outs.items) |n| {
        // One inside an element that a clamp hid is hidden with it.
        if (scratch.isHidden(ends, n)) continue;
        if (isCutAway(scratch, tape, n, scratch.recordOf(n).?.position)) try hide(scratch, tape, n);
    }
}

/// Hides element `n` and what is inside it, as `findHidden` hides an
/// element whose `display` is `none`.
fn hide(scratch: *Scratch, tape: *const Tape, n: u32) Allocator.Error!void {
    return inline_layout.hide(&scratch.hidden, scratch.gpa, tape.nodes.items(.end), n);
}

/// The box that the static position of element `n` is in on a tape with a
/// grid: the content box of `parent`, or `cb`, its own containing block,
/// when `parent` is a grid container that makes it (css-grid-2 §9.2).
fn staticBox(scratch: *const Scratch, tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32, parent: u32, position: style.Position, cb: Rect) Rect {
    if (grid_area.templateOf(tape, parent) != null and containerAround(scratch, tape, n, position) == parent) return cb;
    return inside(exactRect(scratch, tape, nodes, parent), nodes.items(.layout)[parent].padding);
}

/// Whether element `n` is a box with no children and no flexbox or grid
/// record, whose size its own fields give with no layout.
fn isPlainLeaf(tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32) bool {
    if (nodes.items(.kind)[n] != .box or nodes.items(.end)[n] != n + 1) return false;
    if (std.sort.binarySearch(Tape.RareLayout, tape.rare_layouts.items, n, orderRareLayout) != null) return false;
    return std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) == null;
}

/// The size of a leaf with no content along one axis, from the sizing and
/// the space that `along` gives: its padding where it fits its content, the
/// whole space where it grows, and a length or a share that is no less than
/// its padding.
fn leafExtent(sizing: style.Sizing, space: f32, padding: f32) f32 {
    return switch (sizing) {
        .fit => |fit| @max(@min(padding, fit.max), fit.min),
        .grow => @max(space, 0),
        .fixed => |length| layout.atLeast(length, padding),
        .percent => |fraction| layout.atLeast(fraction * space, padding),
        .min_content, .max_content, .fit_content => padding,
    };
}

/// `placeOut` for element `n`, which `isPlainLeaf` says needs no layout:
/// its size and its place by the same sections, with no part to gather and
/// lay out. Its edges land on device pixels as layout lands them.
fn placeLeaf(comptime against: Against, scratch: *Scratch, tape: *Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32, space: layout.Space) void {
    const exact = leafRect(against, scratch, tape, nodes, n, space);
    const scale = space.scale;
    const Edges = @Vector(4, f32);
    const edges = Edges{ exact.x, exact.y, exact.x + exact.w, exact.y + exact.h } * @as(Edges, @splat(scale));
    const pixels: [4]f32 = @floor(edges + @as(Edges, @splat(0.5))) / @as(Edges, @splat(scale));
    nodes.items(.rect)[n] = .{ .x = pixels[0], .y = pixels[1], .w = pixels[2] - pixels[0], .h = pixels[3] - pixels[1] };
}

/// How far the left and the top edge of element `n` of `tape` were from the
/// device pixels that the last layout moved them to, or nothing where that is not
/// known.
pub fn cornerOffOf(tape: *const Tape, n: u32) Point {
    const scratch = tape.positionScratch() orelse return .{};
    // What is noted of a vertical tape is in its flow.
    if (n >= scratch.noted.exact.items.len or tape.layout_scratch.?.apart.has_modes) return .{};
    const nodes = tape.nodes.slice();
    const exact = if (isPlacedLeaf(scratch, tape, nodes, n)) placedLeafRect(scratch, tape, n) else exactRect(scratch, tape, nodes, n);
    return offPixels(.{ .x = exact.x, .y = exact.y }, scratch.space.scale);
}

/// Whether `placeLeaf` placed element `n`.
fn isPlacedLeaf(scratch: *const Scratch, tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32) bool {
    if (scratch.noted.exact.items[n].h != 0) return false;
    const position = scratch.positionOf(n);
    return position.isOutOfFlow() and position != .anchored and isPlainLeaf(tape, nodes, n);
}

/// How large element `n` of `tape` was before the last layout moved its edges
/// to device pixels, and the size between those along an axis where that is
/// not known.
pub fn exactSizeOf(tape: *const Tape, n: u32) geometry.Size {
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const snapped: geometry.Size = .{ .w = rect.w, .h = rect.h };
    const scratch = tape.positionScratch() orelse return snapped;
    // What is noted of a vertical tape is in its flow.
    if (n >= scratch.noted.exact.items.len or tape.layout_scratch.?.apart.has_modes) return snapped;
    const exact = if (isPlacedLeaf(scratch, tape, nodes, n)) placedLeafRect(scratch, tape, n) else exactRect(scratch, tape, nodes, n);
    return .{ .w = exact.w, .h = exact.h };
}

/// Where `placeLeaf` placed element `n`, before its edges moved to device
/// pixels. It notes nothing, since few of what it places ask.
fn placedLeafRect(scratch: *Scratch, tape: *const Tape, n: u32) Rect {
    scratch.around = none;
    const nodes = tape.nodes.slice();
    const has_areas = tape.grids.items.len != 0 or hasRareBlock(scratch, tape);
    return if (has_areas) leafRect(.grids, scratch, tape, nodes, n, scratch.space) else leafRect(.boxes, scratch, tape, nodes, n, scratch.space);
}

/// Where `placeLeaf` places element `n`, before its edges move to device
/// pixels.
inline fn leafRect(comptime against: Against, scratch: *Scratch, tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32, space: layout.Space) Rect {
    const record = scratch.recordOf(n).?;
    const cb = containingBlock(against, scratch, tape, nodes, n, record.position, space);
    const insets: LeafInsets = .of(record.inset, cb);
    // A box that its insets place along both axes reads nothing of the box it
    // stands in, so one that reads it has a function of its own.
    if (insets.isStatic(true) or insets.isStatic(false)) return staticLeafRect(against, scratch, tape, nodes, n, cb, space);
    return leafRectIn(against, false, scratch, tape, nodes, n, record.position, cb, insets, space);
}

/// `leafRect` of an element that stands at its static position along an axis.
noinline fn staticLeafRect(comptime against: Against, scratch: *Scratch, tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32, cb: Rect, space: layout.Space) Rect {
    const record = scratch.recordOf(n).?;
    return leafRectIn(against, true, scratch, tape, nodes, n, record.position, cb, .of(record.inset, cb), space);
}

/// The insets of an element that `placeLeaf` places, or null for `auto`. With no
/// record of its layout, it has no `calc()` that adds a length to a percent.
const LeafInsets = struct {
    left: ?f32,
    right: ?f32,
    top: ?f32,
    bottom: ?f32,

    inline fn of(inset: style.Inset, cb: Rect) LeafInsets {
        return .{
            .left = resolveLength(inset.left, 0, cb.w),
            .right = resolveLength(inset.right, 0, cb.w),
            .top = resolveLength(inset.top, 0, cb.h),
            .bottom = resolveLength(inset.bottom, 0, cb.h),
        };
    }

    /// Whether both insets are `auto` across, or down.
    inline fn isStatic(insets: LeafInsets, comptime is_across: bool) bool {
        return if (is_across) insets.left == null and insets.right == null else insets.top == null and insets.bottom == null;
    }
};

/// `leafRect` of an element in the containing block `cb`.
inline fn leafRectIn(comptime against: Against, comptime is_static: bool, scratch: *Scratch, tape: *const Tape, nodes: std.MultiArrayList(Tape.Element).Slice, n: u32, position: style.Position, cb: Rect, insets: LeafInsets, space: layout.Space) Rect {
    const own = nodes.items(.layout)[n];
    const across_static = is_static and insets.isStatic(true);
    const down_static = is_static and insets.isStatic(false);
    const parent = if (is_static) boxParent(tape, n) else 0;
    // The box of `staticBox`, from the columns that are at hand here.
    const content: Rect = if (!is_static)
        .{}
    else if (against.hasGrid(tape))
        staticBox(scratch, tape, nodes, n, parent, position, cb)
    else
        inside(exactRect(scratch, tape, nodes, parent), nodes.items(.layout)[parent].padding);
    const across = along(own.width, cb.w, insets.left, insets.right, if (across_static) content.x - cb.x else insets.left orelse 0, 0, true);
    const down = along(own.height, cb.h, insets.top, insets.bottom, 0, 0, false);
    var w = leafExtent(across.sizing, across.space, own.padding.left + own.padding.right);
    // Its least width is its padding, which shrinking to fit never goes
    // below (CSS 2.2 section 10.3.7).
    if (own.width == .fit) w = @max(w, @min(own.padding.left + own.padding.right, own.width.fit.max));
    const h = leafExtent(down.sizing, down.space, own.padding.top + own.padding.bottom);
    const static: Point = if (is_static)
        lineStatic(scratch, tape, n, .{ .w = w, .h = h }, space) orelse staticPosition(against, scratch, tape, n, parent, content, .{ .w = w, .h = h }, across_static, down_static)
    else
        .{};
    const is_reversed = insets.left != null and insets.right != null and isContainerReversed(scratch, tape, n, position, false);
    const x = cb.x + placeAlong(cb.w, insets.left, insets.right, w, 0, 0, static.x - cb.x, true, is_reversed);
    const y = cb.y + placeAlong(cb.h, insets.top, insets.bottom, h, 0, 0, static.y - cb.y, false, false);
    return .{ .x = x, .y = y, .w = w, .h = h };
}

/// Whether the list item of the marker `n` reads right to left, which its text
/// inherits.
fn isMarkerOnRight(tape: *const Tape, n: u32) bool {
    const nodes = tape.nodes.slice();
    if (nodes.items(.end)[n] <= n + 1 or nodes.items(.kind)[n + 1] != .text) return false;
    return tape.texts.items[nodes.items(.payload)[n + 1]].bidi.direction == .right_to_left;
}

/// Where the margin box of the outside marker `n` of list item `item` stands
/// so that its text's first baseline is the item's first, as WebKit places an
/// outside marker on its item's first line box (css-lists-3 §3.4). A line box
/// that holds nothing gives no baseline (CSS 2.2 §9.4.2). Null when the item
/// holds no text in flow, or `context` gives no baseline for it.
fn markerTop(scratch: *const Scratch, tape: *const Tape, context: anytype, n: u32, item: u32, margin_top: f32, scale: f32) ?f32 {
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const part = scratch.part.nodes.slice();
    if (part.len < 2 or part.items(.kind)[1] != .text) return null;
    const own = part.items(.rect)[1];
    const own_line = layout.leafBaselines(context, @fromBackingInt(n + 1), own.w) orelse return null;
    const below_top = own.y - part.items(.rect)[0].y + part.items(.layout)[1].padding.top + own_line.first;
    const c = firstTextIn(scratch, tape, item) orelse return null;
    const padding = nodes.items(.layout)[c].padding;
    const line = layout.leafBaselines(context, @fromBackingInt(c), rects[c].w - padding.left - padding.right) orelse return null;
    // Paint puts each baseline on the nearest device pixel.
    const baseline = (rects[c].y + padding.top + line.first) * scale + tape.cornerOf(c).offset().y;
    return (@floor(baseline + 0.5) - @floor(below_top * scale + 0.5)) / scale - margin_top;
}

/// The first text in flow inside element `item` that has a line box, which a
/// marker of `item` stands beside, or null.
pub fn firstTextIn(scratch: *const Scratch, tape: *const Tape, item: u32) ?u32 {
    const kinds = tape.nodes.items(.kind);
    const payloads = tape.nodes.items(.payload);
    const ends = tape.nodes.items(.end);
    var c = item + 1;
    while (c < ends[item]) {
        if (scratch.positionOf(c).isOutOfFlow() or scratch.isHidden(ends, c) or isFloating(tape, c)) {
            c = ends[c];
            continue;
        }
        if (kinds[c] == .text) {
            if (isEmptyParagraph(tape, payloads[c])) {
                c += 1;
                continue;
            }
            return c;
        }
        c += 1;
    }
    return null;
}

/// The bottom border edge of the boxes that a walk down a block container
/// passed, or null where the margins of each collapse through it, and the
/// margins that wait below it (CSS 2.2 §8.3.1).
const Passed = struct {
    bottom: ?f32 = null,
    margins: Strut = .empty,
};

/// Walks the boxes in flow from element `begin` up to `end`, which stand in
/// a block container whose content box is `width` wide.
fn passBlocks(scratch: *const Scratch, tape: *const Tape, begin: u32, end: u32, width: f32) Passed {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    var passed: Passed = .{};
    var c = begin;
    while (c < end) {
        const flexbox = rareLayoutOf(tape, c);
        if (flexbox.display == .contents) {
            // It makes no box, so its children stand here.
            c += 1;
            continue;
        }
        defer c = ends[c];
        if (scratch.positionOf(c).isOutOfFlow() or flexbox.float != .none or scratch.isHidden(ends, c)) continue;
        const rect = exactRect(scratch, tape, nodes, c);
        const own = &nodes.items(.layout)[c];
        const offsets = marginsIn(tape, &flexbox, width);
        const is_open = flexbox.isInContext(own.scroll) and own.height != .fixed and own.height != .percent;
        const inner: Passed = if (is_open and own.padding.bottom == 0) passBlocks(scratch, tape, c + 1, ends[c], inside(rect, own.padding).w) else .{};
        var margins: Strut = .of(resolveLength(flexbox.margin.bottom, offsets.bottom, width) orelse 0);
        if (!isHeldFrom(&flexbox, own, rect.y + rect.h, inner.bottom orelse rect.y)) margins.join(inner.margins);
        if (rect.h == 0 and inner.bottom == null and flexbox.display.isPlainBlock()) {
            margins.add(resolveLength(flexbox.margin.top, offsets.top, width) orelse 0);
            passed.margins.join(margins);
        } else passed = .{ .bottom = rect.y + rect.h, .margins = margins };
    }
    return passed;
}

/// Whether a limit of a box puts its bottom edge, at `bottom`, elsewhere than
/// at `content`, the bottom of what is inside it, and so keeps the margins at
/// its end inside.
fn isHeldFrom(flexbox: *const Tape.RareLayout, own: *const Tape.Layout, bottom: f32, content: f32) bool {
    const is_limited = flexbox.min_height != .auto or flexbox.max_height != .auto or
        !std.meta.eql(own.height, style.Sizing.auto);
    return is_limited and !std.math.approxEqAbs(f32, bottom, content, css_float.tolerance);
}

/// Where a line at `y` before element `n` of block container `parent`
/// puts a box of no width beside the floats around it, when `text_align`
/// aligns it (CSS 2.2 §9.5, css-text-3 §7.1): the left edge of an element
/// `width` wide whose start edge stands there.
fn besideFloats(tape: *const Tape, n: u32, parent: u32, content: Rect, width: f32, y: f32, text_align: inline_layout.TextAlign) f32 {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    var left = content.x;
    var right = content.x + content.w;
    const floats = if (tape.layout_scratch) |scratch| scratch.floats else null;
    var root = parent;
    var c = n;
    if (floats != null) {
        while (root != 0 and isOpenBlock(tape, root)) root = boxParent(tape, root);
        c = root + 1;
    }
    while (c < n) {
        const flexbox = rareLayoutOf(tape, c);
        const is_open = ends[c] > n or isOpenBlock(tape, c);
        defer c = if (is_open) c + 1 else ends[c];
        if (flexbox.float == .none) continue;
        const rect = nodes.items(.rect)[c];
        const lengths = marginsIn(tape, &flexbox, content.w);
        if (rect.y > y or rect.y + rect.h + (resolveLength(flexbox.margin.bottom, lengths.bottom, content.w) orelse 0) <= y) continue;
        if (flexbox.float == .left) {
            left = @max(left, rect.x + rect.w + (resolveLength(flexbox.margin.right, lengths.right, content.w) orelse 0));
        } else {
            right = @min(right, rect.x - (resolveLength(flexbox.margin.left, lengths.left, content.w) orelse 0));
        }
    }
    const is_rtl = tape.isRightToLeft(parent);
    const start = switch (text_align.physical(is_rtl)) {
        .left => left,
        .right => right,
        .center => left + ((right - left) / 2),
        else => if (is_rtl) right else left,
    };
    return if (is_rtl) start - width else start;
}

/// Whether element `n` is a block container in flow whose floats are in the
/// formatting context around it (CSS 2.2 §9.4.1).
fn isOpenBlock(tape: *const Tape, n: u32) bool {
    const flexbox = rareLayoutOf(tape, n);
    if (flexbox.display == .contents) return true;
    if (flexbox.float != .none or !flexbox.isInContext(tape.nodes.items(.layout)[n].scroll)) return false;
    const scratch = tape.positionScratch() orelse return false;
    return isBlockContainer(tape, n) and isBlockContainer(tape, boxParent(tape, n)) and !scratch.positionOf(n).isOutOfFlow();
}

/// Whether a box in flow stands from element `begin` up to `end`.
fn holdsFlow(scratch: *const Scratch, tape: *const Tape, begin: u32, end: u32) bool {
    const ends = tape.nodes.items(.end);
    var c = begin;
    while (c < end) : (c = ends[c]) {
        if (!scratch.positionOf(c).isOutOfFlow() and rareLayoutOf(tape, c).float == .none and !scratch.isHidden(ends, c)) return true;
    }
    return false;
}

/// Where the top of a box with no margin would be before element `n` in
/// block container `parent`, whose content box is `content`: under the
/// margins of the boxes before it, which collapse, and at the top where
/// they all collapse out of it.
fn flowPosition(scratch: *const Scratch, tape: *const Tape, n: u32, parent: u32, content: Rect) f32 {
    const passed = passBlocks(scratch, tape, parent + 1, n, content.w);
    const flexbox = rareLayoutOf(tape, parent);
    if (passed.bottom) |bottom| {
        const is_trimmed = flexbox.contain.trims_end and !holdsFlow(scratch, tape, n, tape.nodes.items(.end)[parent]);
        return bottom + if (is_trimmed) 0 else passed.margins.collapsed();
    }
    if (flexbox.align_content != .stretch or flexbox.display == .table_cell) return alignedTop(scratch, tape, n, parent, content);
    if (flexbox.contain.trims_start) return content.y;
    const own = &tape.nodes.items(.layout)[parent];
    const is_joined = parent != 0 and own.padding.top == 0 and flexbox.float == .none and
        flexbox.isInContext(own.scroll) and !scratch.positionOf(parent).isOutOfFlow() and isBlockContainer(tape, boxParent(tape, parent));
    return content.y + if (is_joined) 0 else passed.margins.collapsed();
}

/// The static position of element `n`, out of flow, whose margin box is
/// `outer`: the top left corner of its margin box if it were in flow, in the
/// view's coordinates (CSS 2.2 §10.3.7). In a flex or a grid container it is
/// where the container's only item would go (css-flexbox-1 §4.1, css-grid-2
/// §10.2). An axis that `across` or `down` does not ask for is the content
/// box's start, since the walk over the siblings costs time.
fn staticPosition(comptime against: Against, scratch: *const Scratch, tape: *const Tape, n: u32, parent: u32, content: Rect, outer: geometry.Size, across: bool, down: bool) Point {
    // Its insets place it along both axes, so no caller reads this, and the
    // test for a marker below hashes three keys.
    if (!across and !down) return .{ .x = content.x, .y = content.y };
    const nodes = tape.nodes.slice();
    // The outside marker of a list item that is no paragraph stands before
    // the item's border box, beside its first line (css-lists-3 §3.4).
    if (Tape.generatedOf(nodes, n) == .marker) {
        const item = exactRect(scratch, tape, nodes, parent);
        return .{ .x = if (isMarkerOnRight(tape, n)) item.x + item.w else item.x - outer.w, .y = content.y };
    }
    if (isBlockContainer(tape, parent)) {
        const y = if (down) flowPosition(scratch, tape, n, parent, content) else content.y;
        const display = rareLayoutOf(tape, n).display;
        const is_inline = display.isInlineBox() or display.isAtomicInline();
        const text_align = if (scratch.recordOf(n)) |record| record.text_align else .start;
        const x = if (is_inline) besideFloats(tape, n, parent, content, 0, y, text_align) else content.x;
        return alignedIn(tape, n, parent, .{ .x = x, .y = y, .w = if (is_inline) 0 else content.w, .h = 0 }, outer, is_inline);
    }
    if (against != .boxes) {
        if (grid_area.templateOf(tape, parent)) |template| return grid_area.staticPosition(tape, n, parent, template, content, outer);
    }
    const own = &nodes.items(.layout)[parent];
    const flexbox = rareLayoutOf(tape, parent);
    if (flexbox.display.isTableKind()) return staticInTable(scratch, tape, n, parent, content, outer);
    const is_row = own.direction == .row;
    const free: [2]f32 = .{ content.w - outer.w, content.h - outer.h };
    // The one item of a flexbox with one line (css-flexbox-1 §4.1).
    const is_main_mirrored = flexbox.reverse != (is_row and flexbox.is_rtl);
    const is_cross_mirrored = flexbox.wrap.isReversed() != (!is_row and flexbox.is_rtl);
    const item = rareLayoutOf(tape, n);
    const is_self_reversed = if (turnedFlows(tape) == null) !is_row and item.is_rtl else startsReversed(tape, n)[if (is_row) 1 else 0];
    // A box out of flow that does not fit stays centered under these, where
    // the items of a flexbox go from its start.
    const align_main: style.AlignMain = switch (own.align_main) {
        .space_around, .space_evenly => .center_unsafe,
        else => own.align_main,
    };
    const way = if (is_row) layout.mainWay(true, .horizontal, &flexbox) else layout.mainWay(true, .vertical, &flexbox);
    const main = alignment.ofMain(align_main, way).offset(free[if (is_row) 0 else 1]);
    // It shares its baseline with nothing, and falls back to the start or the
    // end of its container (css-align-3 §9.3), as browsers have it, and not to
    // its own.
    const align_cross: style.AlignCross = switch (item.align_self.over(own.align_cross)) {
        .baseline => .flow_start,
        .last_baseline => .flow_end_unsafe,
        else => |declared| declared,
    };
    const cross = alignment.ofCross(align_cross, .{
        .is_reversed = flexbox.wrap.isReversed(),
        .is_self_reversed = is_self_reversed != is_cross_mirrored,
    }).offset(free[if (is_row) 1 else 0]);
    return if (is_row) .{
        .x = content.x + if (is_main_mirrored) free[0] - main else main,
        .y = content.y + if (is_cross_mirrored) free[1] - cross else cross,
    } else .{
        .x = content.x + if (is_cross_mirrored) free[0] - cross else cross,
        .y = content.y + if (is_main_mirrored) free[1] - main else main,
    };
}

/// `staticPosition` in `parent`, a table, a group of its rows or a row: where
/// the row or the cell would start that CSS 2.2 §17.2.1 puts around the element
/// in flow, after the rows or the cells before it.
noinline fn staticInTable(scratch: *const Scratch, tape: *const Tape, n: u32, parent: u32, content: Rect, outer: geometry.Size) Point {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const values: fragments.TableValues = .of(tape, parent);
    const spacing: geometry.Size = .{ .w = values.columnSpacing(), .h = values.rowSpacing() };
    const display = rareLayoutOf(tape, parent).display;
    var room = content;
    if (display.isTable()) room = inside(content, .{ .left = spacing.w, .right = spacing.w, .top = spacing.h });
    const is_leftward = tape.isRightToLeft(parent);
    var c = parent + 1;
    while (c < n) {
        const flexbox = rareLayoutOf(tape, c);
        if (flexbox.display == .contents) {
            c += 1;
            continue;
        }
        const is_track = switch (flexbox.display) {
            .table_caption, .table_column, .table_column_group => false,
            else => !scratch.positionOf(c).isOutOfFlow() and !scratch.isHidden(ends, c),
        };
        if (is_track) if (display != .table_row) {
            room.y = rects[c].y + rects[c].h + spacing.h;
        } else if (is_leftward) {
            room.w = rects[c].x - spacing.w - room.x;
        } else {
            const x = rects[c].x + rects[c].w + spacing.w;
            room.w -= x - room.x;
            room.x = x;
        };
        c = ends[c];
    }
    return .{ .x = if (is_leftward) room.x + room.w - outer.w else room.x, .y = room.y };
}

/// The corner of the margin box of element `n`, which is `outer`, at its
/// static position in `room`, where `justify-self` and `align-self` move it.
/// `container` is the block container whose direction it starts by, and whose
/// `justify-items` a box that is not `is_inline` takes.
fn alignedIn(tape: *const Tape, n: u32, container: u32, room: Rect, outer: geometry.Size, is_inline: bool) Point {
    const justify = if (tape.grids.items.len == 0)
        .auto
    else if (is_inline)
        grid_area.justifySelf(tape, n)
    else
        grid_area.staticJustify(tape, n, container);
    const down = rareLayoutOf(tape, n).align_self;
    const x = room.x + if (justify == .auto)
        (if (tape.isRightToLeft(container)) room.w - outer.w else 0)
    else
        alignment.ofItem(justify, wayIn(tape, container, n)).offset(room.w - outer.w);
    return .{ .x = x, .y = room.y + if (down == .auto) 0 else alignment.ofItem(alignment.alone(alignment.inGrid(down)), wayDown(tape, container, n)).offset(room.h - outer.h) };
}

/// The top of the content of block container `parent`, which its
/// `align-content` moves, or the `vertical-align` of a cell (CSS 2.2 §17.5.3),
/// for a box out of flow `n` that no child in flow comes before: over the
/// first child in flow after it, or where content of no height goes
/// (css-align-3 §5.1.1).
noinline fn alignedTop(scratch: *const Scratch, tape: *const Tape, n: u32, parent: u32, content: Rect) f32 {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    var c = ends[n];
    while (c < ends[parent]) {
        const flexbox = rareLayoutOf(tape, c);
        if (flexbox.display == .contents) {
            c += 1;
            continue;
        }
        if (!scratch.positionOf(c).isOutOfFlow() and !scratch.isHidden(ends, c) and flexbox.float == .none) {
            return rects[c].y - (resolveLength(flexbox.margin.top, marginsIn(tape, &flexbox, content.w).top, content.w) orelse 0);
        }
        c = ends[c];
    }
    const own = rareLayoutOf(tape, parent);
    if (own.display == .table_cell) return content.y + css_table.lateShift(&own, 0, content.h);
    return content.y + alignment.ofBlocks(own.align_content).offset(content.h);
}

/// Moves each `relative` element from `begin` up to `end` by its insets,
/// with everything inside it: css-position-3 section 3.1. `left` wins over
/// `right`, but where the parent reads from right to left, and `top` over
/// `bottom`. A percent is of the parent's content box, and `auto` down where
/// the parent's height comes from its content (CSS 2.2 §9.3.2). An outer
/// element moves first, so an inner one moves from where the outer one took
/// it. `can_turn` says whether the tape may have more than one writing mode.
fn moveRelative(comptime can_turn: bool, scratch: *Scratch, tape: *Tape, begin: u32, end: u32, space: layout.Space) Allocator.Error!void {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const records = scratch.records.items;
    // What a box out of flow holds moves again once that box has its place.
    if (scratch.shifts.items.len != 0) forgetShifts(scratch, begin, end);
    if (begin != 0 and scratch.met.has_part_shift) forgetMoved(scratch, tape, begin, end);
    var next = std.sort.lowerBound(Tape.Position, records, begin, orderRecord);
    while (findRelativePos(records, next, end)) |i| {
        next = i + 1;
        const record = &records[i];
        const n = record.node;
        if (scratch.isHidden(ends, n)) continue;
        const shift = relativeShift(can_turn, scratch, tape, record, space);
        if (!shift.rest.eql(.{})) try moveByRest(scratch, tape, n, shift, space.scale);
        if (shift.whole.x == 0 and shift.whole.y == 0) continue;
        if (isInlineBox(tape, n)) try scratch.shifts.insert(scratch.gpa, std.sort.lowerBound(Shift, scratch.shifts.items, n, orderShift), .{
            .node = n,
            .by = if (frameOf(tape)) |frame| flows.vectorBetween(shift.whole, frame, .horizontal_tb) else shift.whole,
        });
        for (rects[n..ends[n]]) |*rect| {
            rect.x += shift.whole.x;
            rect.y += shift.whole.y;
        }
    }
}

/// Forgets how far the inline boxes from `begin` up to `end` moved.
noinline fn forgetShifts(scratch: *Scratch, begin: u32, end: u32) void {
    const shifts = scratch.shifts.items;
    const first = std.sort.lowerBound(Shift, shifts, begin, orderShift);
    const last = first + std.sort.lowerBound(Shift, shifts[first..], end, orderShift);
    scratch.shifts.replaceRangeAssumeCapacity(first, last - first, &.{});
}

/// Forgets where `moveEdges` had what the paragraphs from `begin` up to `end`
/// hold. The layout since then has noted every other element there again.
noinline fn forgetMoved(scratch: *Scratch, tape: *const Tape, begin: u32, end: u32) void {
    const paragraphs = tape.paragraphScratch() orelse return;
    const ends = tape.nodes.items(.end);
    const declared = paragraphs.declared.items;
    for (declared[std.sort.lowerBound(Tape.Paragraph, declared, begin, orderParagraph)..]) |paragraph| {
        if (paragraph.node >= end) break;
        @memset(scratch.noted.exact.items[paragraph.node + 1 .. ends[paragraph.node]], .{});
    }
}

/// Moves each edge in element `n` to the device pixel where the rest of `shift`
/// has it, and where its texts start with it, before `shift.whole` moves them
/// all, and places each paragraph in it again from there, as its layout placed
/// it. The text of an inline box and one whose lines were cut into columns keep
/// their pixels.
noinline fn moveByRest(scratch: *Scratch, tape: *Tape, n: u32, shift: RelativeShift, scale: f32) Allocator.Error!void {
    if (scratch.is_cut or isInlineBox(tape, n)) return;
    if (turnedFlows(tape)) |turned| if (turned.modes.items[n] != turned.frame) return;
    const corners = tape.layout_scratch.?.corners.items;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const paragraphs = tape.paragraphScratch();
    const declared: []const Tape.Paragraph = if (paragraphs) |found| found.declared.items else &.{};
    const has_modes = tape.layout_scratch.?.apart.has_modes;
    var p = std.sort.lowerBound(Tape.Paragraph, declared, n, orderParagraph);
    var c = n;
    while (c < ends[n]) {
        const rest = if (has_modes) shift.rest else moveEdges(scratch, tape, c, shift, scale);
        if (p == declared.len or declared[p].node != c) {
            if (nodes.items(.kind)[c] == .text and c < corners.len) {
                corners[c] = layout.shiftedCorner(corners[c], if (has_modes) flows.shiftOfText(tape, c, tape.modeOf(n), rest) else rest);
            }
            c += 1;
            continue;
        }
        const end = ends[c];
        const kept = &paragraphs.?.kept.items[p];
        if (kept.is_shaped and !std.math.isNan(kept.limit)) {
            kept.corner = layout.shiftedCorner(kept.corner, rest);
            kept.layouts +%= 1;
            try text_element.placeInside(tape, paragraphs.?, @intCast(p), kept.limit, scale);
            const x = rects[c].x + kept.inset.x;
            const y = rects[c].y + kept.inset.y;
            const inner = rects[c + 1 .. end];
            const count = @min(inner.len, kept.placed.items.len);
            for (inner[0..count], kept.placed.items[0..count]) |*to, from| {
                to.* = .{ .x = x + from.x, .y = y + from.y, .w = from.w, .h = from.h };
            }
        }
        // It took the paragraphs inside it along.
        while (p < declared.len and declared[p].node < end) p += 1;
        c = end;
    }
}

/// `moveByRest` for the edges of element `c` alone. Returns what is left of the
/// rest once its left and its top edge moved.
fn moveEdges(scratch: *Scratch, tape: *Tape, c: u32, shift: RelativeShift, scale: f32) LineCache.Corner {
    if (c >= scratch.noted.exact.items.len) return shift.rest;
    const nodes = tape.nodes.slice();
    var exact = exactRect(scratch, tape, nodes, c);
    const Edges = @Vector(4, f32);
    const edges = Edges{ exact.x, exact.y, exact.x + exact.w, exact.y + exact.h } * @as(Edges, @splat(scale));
    const rest = shift.rest.offset();
    const half: Edges = @splat(0.5);
    var steps: [4]f32 = @floor(edges + Edges{ rest.x, rest.y, rest.x, rest.y } + half) - @floor(edges + half);
    // A text is cut again at the width that its layout gave it.
    if (nodes.items(.kind)[c] == .text) steps[2..].* = steps[0..2].*;
    const rect = &nodes.items(.rect)[c];
    rect.x += steps[0] / scale;
    rect.y += steps[1] / scale;
    rect.w += (steps[2] - steps[0]) / scale;
    rect.h += (steps[3] - steps[1]) / scale;
    exact.x += rest.x / scale;
    exact.y += rest.y / scale;
    scratch.noted.exact.items[c] = exact;
    return .fromParts(.{ @floatCast(rest.x - steps[0]), @floatCast(rest.y - steps[1]) });
}

/// The index of the first `relative` record from `start_index` on whose
/// element is before `end`. Returns null when there is none.
fn findRelativePos(records: []const Tape.Position, start_index: usize, end: u32) ?usize {
    for (records[start_index..], start_index..) |*record, i| {
        if (record.node >= end) return null;
        if (record.position == .relative) return i;
    }
    return null;
}

/// Whether the lines of a paragraph of `tape` hold element `n`.
fn isInlineBox(tape: *const Tape, n: u32) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    const ends = tape.nodes.items(.end);
    for (paragraphs.declared.items, 0..) |declared, p| {
        if (declared.node >= n) return false;
        if (n < ends[declared.node]) return paragraphs.holderOf(tape, @intCast(p), n) != null;
    }
    return false;
}

/// How far insets move a `relative` element.
const RelativeShift = struct {
    /// The device pixels its boxes move by, in logical pixels.
    whole: Point,
    /// What is left, in device pixels, which its glyphs round with.
    rest: LineCache.Corner,
};

/// How far the insets of the `relative` element of `record` move it.
inline fn relativeShift(comptime can_turn: bool, scratch: *const Scratch, tape: *const Tape, record: *const Tape.Position, space: layout.Space) RelativeShift {
    const nodes = tape.nodes.slice();
    const rects = nodes.items(.rect);
    const n = record.node;
    var basis = if (n == 0) initialBlock(space, rects[0]) else blk: {
        const parent = boxParent(tape, n);
        break :blk inside(rects[parent], nodes.items(.layout)[parent].padding);
    };
    const turned = if (can_turn) turnedFlows(tape) else null;
    const parent = if (turned != null and n != 0) boxParent(tape, n) else 0;
    // The parent's height is along its lines where they run down.
    const is_across = if (turned) |found| found.modes.items[parent].isOrthogonal(found.frame) else false;
    const has_percent = record.inset.top == .percent or record.inset.bottom == .percent;
    // The containing block of a grid item is its area (css-grid-2 §5.2).
    const area = if (n != 0) grid_area.sizeOf(tape, n) else null;
    if (area) |size| {
        @branchHint(.unlikely);
        basis.w = size[@intFromBool(is_across)];
        basis.h = size[@intFromBool(!is_across)];
    }
    const height = if (has_percent and n != 0 and !is_across and area == null) heightBasis(scratch, tape, boxParent(tape, n)) else basis.h;
    const offsets = insetsIn(tape, &rareLayoutOf(tape, n), .{ .w = basis.w, .h = height orelse 0 });
    const left = resolveLength(record.inset.left, offsets.left, basis.w);
    const right = resolveLength(record.inset.right, offsets.right, basis.w);
    const top = if (record.inset.top == .percent and height == null) null else resolveLength(record.inset.top, offsets.top, height orelse 0);
    const bottom = if (record.inset.bottom == .percent and height == null) null else resolveLength(record.inset.bottom, offsets.bottom, height orelse 0);
    const prefers_right = left != null and right != null and if (turned != null) startsReversed(tape, parent)[0] else tape.isRightToLeft(if (n == 0) 0 else boxParent(tape, n));
    const prefers_bottom = turned != null and top != null and bottom != null and startsReversed(tape, parent)[1];
    const dx = if (prefers_right) -right.? else left orelse if (right) |distance| -distance else 0;
    const dy = if (prefers_bottom) -bottom.? else top orelse if (bottom) |distance| -distance else 0;
    const Pair = @Vector(2, f32);
    const by = Pair{ dx, dy } * @as(Pair, @splat(space.scale));
    const whole = @floor(by + @as(Pair, if (can_turn) layout.halvesOf(flows.frameOf(tape)) else .{ 0.5, 0.5 }));
    const rest = by - whole;
    const is_whole = @abs(rest) <= @as(Pair, @splat(wrap.tolerance));
    return .{
        .whole = .{ .x = whole[0] / space.scale, .y = whole[1] / space.scale },
        .rest = .fromParts(@floatCast(@select(f32, is_whole, @as(Pair, @splat(0)), rest))),
    };
}

/// How far the last layout moved element `n`, which is not the root, from
/// where the flow puts it: by its insets where it is `relative`. `scale` is
/// how many device pixels make one pixel of layout.
pub noinline fn insetShiftOf(scratch: *const Scratch, tape: *const Tape, n: u32, scale: f32) Point {
    const record = scratch.recordOf(n) orelse return .{};
    if (record.position != .relative) return .{};
    return relativeShift(true, scratch, tape, record, .{ .width = 0, .height = 0, .scale = scale }).whole;
}

/// The height that a percentage down is of for a child of element `n`: of
/// the content box of the nearest block container around it, or null where
/// that height comes from its content (CSS 2.2 §10.5, css-flexbox-1 §9.8).
fn heightBasis(scratch: *const Scratch, tape: *const Tape, n: u32) ?f32 {
    const layouts = tape.nodes.items(.layout);
    // A block inside an inline box stands in the block around the inline
    // box (CSS 2.2 §9.2.1.1).
    var at = n;
    while (at != 0 and rareLayoutOf(tape, at).display.isInlineBox()) at = boxParent(tape, at);
    // Their content may make a table and its parts higher than they declare.
    const own = rareLayoutOf(tape, at).display;
    if (own.isTable() and layouts[at].height == .fixed) return layouts[at].height.fixed;
    if (own.isTablePart()) return if (layouts[at].height == .fixed) layouts[at].height.fixed else null;
    const height = inside(tape.nodes.items(.rect)[at], layouts[at].padding).h;
    while (at != 0) : (at = boxParent(tape, at)) {
        const is_out = scratch.positionOf(at).isOutOfFlow();
        switch (layouts[at].height) {
            .fixed, .grow => return height,
            .percent => if (is_out) return height,
            .fit, .min_content, .max_content, .fit_content => {
                if (is_out) {
                    const inset = scratch.recordOf(at).?.inset;
                    return if (inset.top != .auto and inset.bottom != .auto) height else null;
                }
                const display = rareLayoutOf(tape, boxParent(tape, at)).display;
                return if (display.isBlockOrPart() or display.isTableKind() or display.isInlineBox()) null else height;
            },
        }
    }
    return height;
}

/// Notes each sticky element, where it lies in flow, how far it may move in its
/// containing block, and the scroll container around it.
pub fn keepStickies(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    scratch.stickies.clearRetainingCapacity();
    for (scratch.records.items) |*record| {
        if (record.position != .sticky or record.node == 0 or scratch.isHidden(ends, record.node)) continue;
        const n = record.node;
        const parent = flowContainer(tape, n);
        var clip: u32 = none;
        var padding: geometry.Edges = .{};
        var outer: u32 = none;
        var block_outer: u32 = none;
        var is_past = false;
        // A clip or a sticky element between a box out of flow and its
        // containing block moves nothing of it. The clip of the root moves
        // all that its view paints.
        var around: Applying = .init(scratch, tape, n);
        while (around.next()) |outside| {
            const at = outside.node;
            is_past = is_past or at == parent;
            if (!outside.applies and at != 0) continue;
            if (tape.clipOf(at)) |found| {
                if (css_anchor.isScrollContainer(tape, at)) {
                    clip = found;
                    padding = layout.subtractEdges(nodes.items(.layout)[at].padding, nodes.items(.paint)[at].border_widths);
                    break;
                }
            }
            if (block_outer == none and at != 0 and scratch.positionOf(at) == .sticky) {
                if (outer == none) outer = at;
                if (is_past) block_outer = at;
            }
        }
        var bounds = inside(rects[parent], nodes.items(.layout)[parent].padding);
        const width = bounds.w;
        if (clip != none and tape.clips.items[clip].node == parent) {
            // Its parent scrolls, and the content it holds runs on past its
            // box: a header stays stuck through all of it, up to the padding
            // that ends it. A box out of flow has none after it.
            var c = parent + 1;
            while (c < ends[parent]) : (c = ends[c]) {
                const after: geometry.Edges = switch (scratch.positionOf(c)) {
                    .absolute, .fixed, .anchored => padding,
                    .static, .relative, .sticky => .{},
                };
                bounds.w = @max(bounds.w, rects[c].x + rects[c].w - after.right - bounds.x);
                bounds.h = @max(bounds.h, rects[c].y + rects[c].h - after.bottom - bounds.y);
            }
        }
        const flexbox = rareLayoutOf(tape, n);
        const lengths = lengthsOf(tape, &flexbox);
        // Its margins stay in its containing block too, as css-position-3 has
        // it, and every browser without the exception for one that has no room.
        if (!std.meta.eql(flexbox.margin, style.Margin{})) bounds = inside(bounds, marginOf(tape, &flexbox, width));
        try scratch.stickies.append(scratch.gpa, .{
            .node = n,
            .clip = clip,
            .padding = padding,
            .outer = outer,
            .block_outer = block_outer,
            .inset = record.inset,
            .offsets = lengths.inset,
            .calculations = lengths.calculations.inset,
            .rect = rects[n],
            .bounds = bounds,
        });
    }
}

/// The element whose content box is the containing block of `n`, which is in
/// flow (CSS 2.2 §10.1): past the inline boxes, the anonymous paragraphs and
/// the rows of a table around it.
fn flowContainer(tape: *const Tape, n: u32) u32 {
    var at = boxParent(tape, n);
    while (at != 0) : (at = boxParent(tape, at)) switch (rareLayoutOf(tape, at).display) {
        .@"inline", .table_row, .table_row_group, .table_header_group, .table_footer_group => {},
        else => {
            const paragraphs = tape.paragraphScratch() orelse break;
            const found = paragraphs.paragraphOfNode(at) orelse break;
            if (!paragraphs.declared.items[found].is_anonymous) break;
        },
    };
    return at;
}

/// Where sticky element `sticky` stays and how far that is scrolled, as the
/// last paint left its scroll container: the container's content box, or for
/// a sticky element with none around it, the root's box.
pub fn portOf(tape: *const Tape, sticky: Sticky, scale: f32) struct { Rect, Point } {
    if (sticky.clip == none) return .{ tape.nodes.items(.rect)[0], .{} };
    const clip = tape.clips.items[sticky.clip];
    return .{ inside(clip.rect, sticky.padding), clip.placed(scale) };
}

/// How far the scroll of its scrollport, as the last paint left it, moves
/// element `n` of `tape` from where it lies in flow: its sticky offset, or
/// zero for an element that is not sticky.
pub fn stickyOffset(tape: *const Tape, n: u32, scale: f32) Point {
    const scratch = tape.positionScratch() orelse return .{};
    if (n >= scratch.index.items.len) return .{};
    const index = scratch.stickyOf(n) orelse return .{};
    return offsetOf(tape, scratch.stickies.items[index], scale);
}

/// `Sticky.offset` by where the last paint left what moves `sticky`.
pub fn offsetOf(tape: *const Tape, sticky: Sticky, scale: f32) Point {
    if (sticky.follow) |follow| return follow.offset(tape, scale);
    const port, const scroll = portOf(tape, sticky, scale);
    if (sticky.outer == none) return sticky.offset(port, scroll, scale);
    const outer = movedAround(tape, sticky.outer, scale);
    const block = movedAround(tape, sticky.block_outer, scale);
    const held = sticky.movedBy(.{ .x = outer.x - block.x, .y = outer.y - block.y });
    return held.offset(port, .{ .x = scroll.x - outer.x, .y = scroll.y - outer.y }, scale);
}

/// How far sticky element `n` and those around it in its scroll container
/// move together, or zero where `n` is `none`.
pub fn movedAround(tape: *const Tape, n: u32, scale: f32) Point {
    if (n == none) return .{};
    const scratch = tape.positionScratch().?;
    const sticky = scratch.stickies.items[scratch.stickyOf(n) orelse return .{}];
    const own = offsetOf(tape, sticky, scale);
    const outer = movedAround(tape, sticky.outer, scale);
    return .{ .x = own.x + outer.x, .y = own.y + outer.y };
}

/// Marks a clip of `Scratch.clip_of` as the box of a cell of
/// `css_table.Scratch.cut`, by the cell's index into `nodes`: the tape
/// declares no clip there.
const cell_mark: u32 = 1 << 30;

/// The cell whose box cuts, for `clip` of `Scratch.clip_of` that is no clip of
/// the tape's own, or null.
fn cellOf(clip: u32) ?u32 {
    return if (clip & cell_mark != 0) clip & ~cell_mark else null;
}

/// One thing the paint loop does.
pub const Step = struct {
    kind: Kind,
    /// For `own`, `open`, `floor`, `cut`, `cell`, `borders`, `top`, `group_open`
    /// and `group_close`, the element, as an index into `nodes`. For `copy`, the
    /// clip, as an index into the tape's `clips`. For `sticky`, the sticky
    /// element, as an index into `Scratch.stickies`. For `plane_open` and
    /// `plane_close`, the element's 3D record, as an index into the tape's
    /// `transforms`.
    index: u32,
    /// For `own`, what multiplies the alpha of the element's records: its
    /// opacity and that of every element around it.
    alpha: f32 = 1,

    pub const Kind = enum(u8) {
        /// Paint the element's own records.
        own,
        /// Open the run of the element's own clip, right after its records.
        open,
        /// Open a run that copies a clip: cut by its rectangle and moved by
        /// its scroll.
        copy,
        /// Open a run that moves what it holds by the offset of a sticky
        /// element.
        sticky,
        /// Open a run that cuts float `index` where `clamp.shownOf` says.
        floor,
        /// Open a run cut by what `clip` leaves of the element, as `cutOf`
        /// says.
        cut,
        /// Close the innermost run open.
        close,
        /// Open the run of an anchored element, which src/scene.zig
        /// composes above every view.
        top,
        /// Place what proxy `index` paints, faded by `alpha`.
        lift,
        /// Start the segment of what the view hands as lift `index`, which
        /// takes every step up to the `lift_close` after it.
        lift_open,
        /// End the segment that `lift_open` started.
        lift_close,
        /// Hand on as lift `index` what a proxy paints, unplaced: a
        /// `fixed` element, which only the root places.
        forward,
        /// Open the plane of the element whose 3D record is `index`, as an
        /// index into the tape's `transforms`, before its own records:
        /// every step up to the `plane_close` that names it draws in it.
        plane_open,
        /// Open a run that cuts what it holds at the box of a cell, and moves
        /// nothing.
        cell,
        /// Paint the collapsed borders of the table of element `index`, faded by
        /// `alpha`.
        borders,
        /// Draw the outline that is `index` of `Scratch.outlines`, faded by
        /// `alpha`.
        outline,
        /// Draw the lines in the gaps of element `index`, faded by `alpha`.
        /// `plan` writes none: src/scene/gap_rules.zig adds them.
        rules,
        /// Close the plane that `plane_open` opened, after the last step of
        /// its element's stacking context.
        plane_close,
        /// Start the group of element `index`, faded by `alpha`, where it has one,
        /// before the clips that hold only a part of it.
        group_open,
        /// End what `group_open` started.
        group_close,
    };
};

/// An outline that paint draws in a step of its own, and not with its
/// element.
pub const Outline = struct {
    /// Its decor, as an index into the tape's `decors`.
    decor: u32,
    node: u32,
    outline: style.Outline,

    fn order(node: u32, held: Outline) std.math.Order {
        return std.math.order(node, held.node);
    }
};

/// An element that paints away from its place in declaration order: one
/// that is positioned or is a stacking context.
pub const Stacked = struct {
    /// The `sticky` of an element with no sticky offset that may paint inside
    /// a float that a `line-clamp` cuts.
    const maybe_cut = none - 1;
    /// The `proxy` of a stacking context of the tape's own that an element out of
    /// flow inside it may leave a clip around, which `Planner.member` looks for.
    const maybe_apart = none - 1;

    node: u32,
    /// Its level: its `z-index`, or 0 for `auto`.
    z: i32,
    /// Whether it is a stacking context, rather than an element that paints
    /// as one whose positioned elements and stacking contexts belong to the
    /// stacking context around it.
    is_context: bool,
    position: style.Position,
    /// Its stacking context: the nearest stacking context around it, as an
    /// index into `nodes`, which is the root's 0 when none is.
    context: u32 = 0,
    /// Its index in `Scratch.stickies`, `none`, or `maybe_cut`.
    sticky: u32 = none,
    /// For what a mounted view hands, its index in `Scratch.proxies`, and
    /// `none` or `maybe_apart` for an element of the tape's own.
    proxy: u32 = none,
    /// Whether the view hands it to the view around it, which paints it in
    /// its own stacking context, and the view's own passes over it.
    is_lifted: bool = false,
    /// For a stacking context, where the stacked elements whose context it
    /// is start in `Scratch.order`, or `none` when it has none.
    members: u32 = none,
};

/// The level of the stacking context that the root of `tape` makes: its `z-index`
/// where that applies, or 0 for one whose position makes it, whose opacity is under
/// one, that groups what it paints or that is transformed (css-position-3 section 4,
/// css-color-4 section 15). Null for a root that makes none, whose view hands the
/// stacked elements of its root's context to the view around it.
pub fn rootLevel(tape: *const Tape) ?i32 {
    if (tape.nodes.len == 0) return null;
    const records = tape.declaredPositions();
    if (records.len != 0 and records[0].node == 0) switch (records[0].position) {
        .fixed, .sticky, .anchored => return records[0].z_index orelse 0,
        .relative, .absolute => if (records[0].z_index) |level| return level,
        .static => {},
    };
    // Each list is in declaration order, so the first record is the root's or it has none.
    const decors = tape.decors.items;
    if (decors.len != 0 and decors[0].node == 0) {
        if (decors[0].opacity < 1 or decors[0].effect.isContext()) return 0;
    }
    const transforms = tape.declaredTransforms();
    if (transforms.len == 0 or transforms[0].node != 0) return null;
    const makes = makesContext(tape, &transforms[0]) or (transforms[0].individual.will_change.levels and isRootPositioned(tape));
    return if (makes) 0 else null;
}

/// Whether the root of `tape` is positioned with no `z-index`, which has it paint among
/// the elements at level 0 where it makes no stacking context (CSS 2.2 Appendix E).
pub fn isRootPositioned(tape: *const Tape) bool {
    const records = tape.declaredPositions();
    if (records.len == 0 or records[0].node != 0 or records[0].z_index != null) return false;
    return records[0].position == .relative or records[0].position == .absolute;
}

/// Whether inline box `n` of `tape` is painted in a layer above what is in flow
/// around it (CSS 2.2 Appendix E, steps 8 and 9).
pub fn isLayer(tape: *const Tape, n: u32) bool {
    if (tape.positionOf(n) != .static) return true;
    return isFaded(&tape.decors.items[tape.decorOf(n) orelse return false]);
}

/// The rectangle that `clip` cuts element `n` and everything inside it to
/// (css-masking-1 §clip-property), or null when it cuts nothing, or cuts
/// the group that the element's effects paint into.
pub fn cutOf(tape: *const Tape, n: u32) ?Rect {
    const effect = &tape.decors.items[tape.decorOf(n) orelse return null].effect;
    const path = effect.clip_path orelse return null;
    if (!path.is_clip or effect.isGroup()) return null;
    return path.shape.?.inset.within(tape.nodes.items(.rect)[n]);
}

fn clipPathOf(tape: *const Tape, n: u32) ?*const style.ClipPath {
    return tape.decors.items[tape.decorOf(n) orelse return null].effect.clip_path;
}

/// Whether a clip path or a mask of element `n` cuts what its group draws.
fn isShaped(tape: *const Tape, n: u32) bool {
    const effect = &tape.decors.items[tape.decorOf(n) orelse return false].effect;
    return effect.isGroup() and (effect.clip_path != null or (effect.images != null and effect.images.?.hasMask()));
}

/// Whether `decor`, which has a clip path, makes its element a stacking
/// context. Notes in `scratch` that the tape has one, and one whose path is a
/// `clip`, which cuts the element in place.
noinline fn isFadedOrCut(scratch: *Scratch, decor: *const Tape.Decor) bool {
    scratch.cuts_pointer = true;
    if (!decor.isGroup()) scratch.has_cuts = true;
    return isFaded(decor);
}

/// Whether `decor`, which has no clip path or one that `isFadedOrCut` noted,
/// makes its element a stacking context.
inline fn isFaded(decor: *const Tape.Decor) bool {
    return decor.opacity < 1 or decor.effect.isContext();
}

/// The first of `decors` from `first` on that makes its element a stacking
/// context, which it notes in `scratch`, or their count. Out of line, as the
/// walk of `plan` then holds no decor in its registers.
noinline fn nextFaded(scratch: *Scratch, decors: []const Tape.Decor, first: usize) usize {
    for (decors[first..], first..) |*decor, d| {
        const is_faded = if (decor.effect.clip_path != null) isFadedOrCut(scratch, decor) else isFaded(decor);
        if (!is_faded) continue;
        scratch.met.has_open_context = true;
        return d;
    }
    return decors.len;
}

/// The opacity of element `n`, between 0 and 1.
fn opacityOf(tape: *const Tape, n: u32) f32 {
    const found = tape.decorOf(n) orelse return 1;
    return std.math.clamp(tape.decors.items[found].opacity, 0, 1);
}

/// Whether element `n` is an item of a flex or a grid container, where a
/// `z-index` applies to it whether it is positioned or not.
fn isItem(tape: *const Tape, n: u32) bool {
    return !isBlockContainer(tape, boxParent(tape, n));
}

/// Whether element `n`, which has a level and no position, is such an item and
/// so a stacking context, which it notes in `scratch`. Out of line, as few are.
noinline fn isLeveledItem(scratch: *Scratch, tape: *const Tape, n: u32) bool {
    if (!isItem(tape, n)) return false;
    scratch.met.has_open_context = true;
    return true;
}

/// The 3D record of element `n` of `tape` when paint gave it a plane, as
/// an index into the tape's `transforms`, or `none`.
fn planeOf(tape: *const Tape, n: u32) u32 {
    const found = tape.transformOf(n) orelse return none;
    return if (tape.declaredTransforms()[found].role != .none) found else none;
}

/// The 3D record of the innermost element with a plane whose element holds
/// the element at `node`, the element itself included, as an index into
/// `declared`, or `Tape.Transform.none`. `declared` holds the roles and the
/// records around of the last paint, which `ends` of the tape goes with.
pub fn planeAround(declared: []const Tape.Transform, ends: []const u32, node: u32) u32 {
    const after = std.sort.upperBound(Tape.Transform, declared, node, orderTransform);
    if (after == 0) return Tape.Transform.none;
    var record: u32 = @intCast(after - 1);
    while (record != Tape.Transform.none) {
        const around = declared[record];
        if (around.role != .none and node < ends[around.node]) return record;
        record = around.outer;
    }
    return Tape.Transform.none;
}

fn orderTransform(node: u32, transform: Tape.Transform) std.math.Order {
    return std.math.order(node, transform.node);
}

/// Whether element `n` of `tape` has a plane, is inside an element with
/// one, or holds one, by the roles of the last paint, where an element that
/// rests counts as one with a plane, so that no motion changes the answer.
/// Out of line, as `isInPlane` is, since in line it costs each box of `plan`
/// about eight instructions on tapes with no plane.
noinline fn touchesPlane(tape: *const Tape, n: u32) bool {
    const declared = tape.declaredTransforms();
    const ends = tape.nodes.items(.end);
    const first = std.sort.lowerBound(Tape.Transform, declared, n, orderTransform);
    for (declared[first..]) |record| {
        if (record.node >= ends[n]) break;
        if (record.role != .none or record.rests) return true;
    }
    return planeAround(declared, ends, n) != Tape.Transform.none or isInResting(tape, n);
}

/// Whether element `n` of `tape` or an element around it `rests`.
fn isInResting(tape: *const Tape, n: u32) bool {
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (true) : (at = parents[at]) {
        if (tape.transformOf(at)) |found| if (tape.declaredTransforms()[found].rests) return true;
        if (at == 0) return false;
    }
}

/// Whether an element around element `n` of `tape` has a plane, by the
/// roles of the last paint. Out of line, as `touchesPlane` is.
noinline fn isInPlane(tape: *const Tape, n: u32) bool {
    const nodes = tape.nodes.slice();
    return planeAround(tape.declaredTransforms(), nodes.items(.end), nodes.items(.parent)[n]) != Tape.Transform.none;
}

/// Whether a nested view may hand stacked element `stacked` to the view
/// around it, in a tape with 3D records: the view around it places what a
/// view hands as a flat segment, so no element that touches a plane goes,
/// and no `fixed` element that a transformed element contains, since that
/// element places it. What a mounted view handed holds no plane.
fn isLiftable(scratch: *const Scratch, tape: *const Tape, stacked: Stacked) bool {
    if (stacked.proxy != none) return stacked.position == .fixed or !isInResting(tape, stacked.node);
    if (touchesPlane(tape, stacked.node)) return false;
    return stacked.position != .fixed or containerAround(scratch, tape, stacked.node, .fixed) == null;
}

/// The stacking context that a `fixed` element a mounted view handed, in
/// slot `slot` whose nearest stacking context is `context`, paints in:
/// the nearest stacking context around the outermost plane around the
/// slot, since its view placed it against the window and no plane may draw
/// it there. `scratch.pending` holds the stacking contexts around the slot,
/// the innermost last.
fn contextOutsidePlanes(scratch: *const Scratch, tape: *const Tape, slot: u32, context: u32) u32 {
    const declared = tape.declaredTransforms();
    var record = planeAround(declared, tape.nodes.items(.end), slot);
    if (record == Tape.Transform.none) return context;
    while (declared[record].outer != Tape.Transform.none) record = declared[record].outer;
    const outermost = declared[record].node;
    var k = scratch.pending.items.len;
    while (k != 0) {
        k -= 1;
        if (scratch.pending.items[k] < outermost) return scratch.pending.items[k];
    }
    return 0;
}

/// Leaves in the scratch no record for any of the `len` elements of a tape that
/// positions nothing, where an earlier layout may have left some.
pub noinline fn forgetRecords(scratch: *Scratch, len: usize) Allocator.Error!void {
    scratch.noted.count = 0;
    scratch.noted.exact.clearRetainingCapacity();
    scratch.noted.removed.clearRetainingCapacity();
    try scratch.index.resize(scratch.gpa, len);
    @memset(scratch.index.items, none);
}

/// Leaves in the scratch what layout leaves of a tape that positions
/// nothing, which `run` did not lay out: no record for any element, no
/// sticky element, and the hidden elements that `layout.run` found.
fn forgetLayout(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    try forgetRecords(scratch, tape.nodes.len);
    scratch.stickies.clearRetainingCapacity();
    scratch.hidden.clearRetainingCapacity();
    if (tape.rare_layouts.items.len != 0) try scratch.hidden.appendSlice(scratch.gpa, tape.layout_scratch.?.block.hidden.items);
}

/// Makes each slot of `tape` whose view has a root that makes a stacking context, or is
/// positioned beside one that does, stand for that root among the stacked elements,
/// which stay in declaration order.
noinline fn stackSlots(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    const slots = covering.keptSlots(tape);
    const ends = tape.nodes.items(.end);
    const member = scratch.member.items;
    var added: usize = 0;
    for (slots) |*slot| {
        if (!slot.isStacked()) continue;
        if (member[slot.node] == none) {
            added += @intFromBool(isBoxed(scratch, tape, ends, slot.node));
            continue;
        }
        const level = slot.level orelse continue;
        const stacked = &scratch.stacked.items[member[slot.node]];
        // Inside a context of the slot's own it orders nothing around that.
        if (stacked.is_context) continue;
        stacked.is_context = true;
        stacked.z = level;
    }
    if (added == 0) return;
    if (scratch.records.items.len == 0) scratch.is_planned = true;
    var from = scratch.stacked.items.len;
    var to = from + added;
    try scratch.stacked.resize(scratch.gpa, to);
    const stacked = scratch.stacked.items;
    var at = slots.len;
    while (to != from) {
        at -= 1;
        const slot = &slots[at];
        if (!slot.isStacked() or member[slot.node] != none or !isBoxed(scratch, tape, ends, slot.node)) continue;
        // What its view hands comes after the slot, though it names the same element.
        while (from != 0 and stacked[from - 1].node >= slot.node) {
            from -= 1;
            to -= 1;
            stacked[to] = stacked[from];
            if (stacked[to].proxy == none) member[stacked[to].node] = @intCast(to);
        }
        to -= 1;
        stacked[to] = .{ .node = slot.node, .z = slot.level orelse 0, .is_context = slot.level != null, .position = if (slot.level != null) .static else .relative };
        member[slot.node] = @intCast(to);
    }
}

/// Whether element `n` of `tape` shows and has a box.
fn isBoxed(scratch: *const Scratch, tape: *const Tape, ends: []const u32, n: u32) bool {
    return !scratch.isHidden(ends, n) and rareLayoutOf(tape, n).display != .contents;
}

/// Takes the outside markers out of the stacked elements: layout places one
/// as a box out of flow, but it is positioned by nothing and paints with its
/// item's content, which it comes before (css-lists-3 §3.4).
noinline fn unstackMarkers(scratch: *Scratch, tape: *const Tape) void {
    const nodes = tape.nodes.slice();
    var kept: usize = 0;
    for (scratch.stacked.items) |stacked| {
        if (stacked.proxy == none) {
            const is_marker = !stacked.is_context and stacked.position == .absolute and Tape.generatedOf(nodes, stacked.node) == .marker;
            scratch.member.items[stacked.node] = if (is_marker) none else @intCast(kept);
            if (is_marker) continue;
        }
        scratch.stacked.items[kept] = stacked;
        kept += 1;
    }
    scratch.stacked.shrinkRetainingCapacity(kept);
}

/// Writes the steps by which paint walks `tape` in the order of CSS 2.2
/// Appendix E, and each element's place in that order. Reads what the last
/// layout left in the scratch.
pub fn plan(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    const gpa = scratch.gpa;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const len = nodes.len;
    if (scratch.records.items.len == 0) try forgetLayout(scratch, tape);
    scratch.has_containers = hasContainers(tape);
    scratch.steps.clearRetainingCapacity();
    const is_layered = isLayered(tape);
    scratch.met.is_layered = is_layered;
    const has_order = isOrdered(tape);
    scratch.is_planned = (is_layered or has_order or scratch.proxies.items.len != 0) and scratch.records.items.len == 0;
    scratch.lifts.clearRetainingCapacity();
    try scratch.proxy_rank.resize(gpa, scratch.proxies.items.len);
    @memset(scratch.proxy_rank.items, none);
    try scratch.rank.resize(gpa, len);
    @memset(scratch.rank.items, none);
    try scratch.clip_of.resize(gpa, len);
    @memset(scratch.clip_of.items, none);
    for (tape.clips.items, 0..) |clip, i| scratch.clip_of.items[clip.node] = @intCast(i);
    if (cutCells(tape).len != 0) markCells(scratch, tape);
    try scratch.member.resize(gpa, len);
    @memset(scratch.member.items, none);
    if (len == 0 or scratch.isHidden(ends, 0)) return;

    // The stacked elements, from the records, the opacities under one and
    // the proxies, all in declaration order. A slot's own record comes
    // before what its view hands, which is inside it.
    scratch.stacked.clearRetainingCapacity();
    scratch.has_cuts = false;
    scratch.cuts_pointer = false;
    scratch.met.has_open_context = false;
    scratch.met.has_group = false;
    scratch.met.leaves_sticky = false;
    const records = scratch.records.items;
    const decors = tape.decors.items;
    const proxies = scratch.proxies.items;
    const transforms = tape.declaredTransforms();
    try scratch.stacked.ensureUnusedCapacity(gpa, records.len + decors.len + proxies.len + transforms.len);
    var r: usize = 0;
    var d: usize = nextFaded(scratch, decors, 0);
    var p: usize = 0;
    var t: usize = 0;
    var record_node = nodeAt(records, 0);
    var decor_node = nodeAt(decors, d);
    var proxy_node = nodeAt(proxies, 0);
    var transform_node = nodeAt(transforms, 0);
    while (true) {
        const n = @min(@min(record_node, decor_node), transform_node);
        if (proxy_node < n) {
            p = scratch.stackProxies(ends, p, n);
            proxy_node = nodeAt(proxies, p);
        }
        if (n == none) break;
        const record: ?*const Tape.Position = if (record_node == n) &records[r] else null;
        const is_faded = decor_node == n;
        // css-transforms-1 section 2 and css-transforms-2 section 3.1: an
        // element with a plane, and one that contains what is positioned
        // inside it by what it declares of 3D space, makes a stacking
        // context, which keeps what its plane draws together.
        const is_transformed = transform_node == n and (transforms[t].role != .none or isTransformContainer(tape, n) or
            willMakeContext(scratch, tape, n, if (record) |found| found.position else .static));
        if (record_node == n) {
            r += 1;
            record_node = nodeAt(records, r);
        }
        if (decor_node == n) {
            d = nextFaded(scratch, decors, d + 1);
            decor_node = nodeAt(decors, d);
        }
        if (transform_node == n) {
            t += 1;
            transform_node = nodeAt(transforms, t);
        }
        if (n == 0 or scratch.isHidden(ends, n) or rareLayoutOf(tape, n).display == .contents) continue;
        const position: style.Position = if (record) |found| found.position else .static;
        const z_index: ?i32 = if (record) |found| found.z_index else null;
        // css-position-3 section 4: a level makes a positioned element a
        // stacking context, as it does a flex or grid item, and `fixed` and
        // `sticky` always do. css-color-4 section 15: so does an opacity
        // under one, and filter-effects-1, css-masking-1 and compositing-1:
        // so do a filter, a clip path, a mask and a blend mode.
        const is_leveled = z_index != null and (position != .static or isLeveledItem(scratch, tape, n));
        const is_context = is_leveled or position == .fixed or position == .sticky or position == .anchored or is_faded or is_transformed;
        if (position == .static and !is_context) continue;
        scratch.member.items[n] = @intCast(scratch.stacked.items.len);
        scratch.stacked.appendAssumeCapacity(.{
            .node = n,
            .z = if (is_leveled) z_index.? else 0,
            .is_context = is_context,
            .position = position,
            .sticky = if (position == .sticky) scratch.stickyOf(n) orelse none else none,
        });
    }
    if (tape.layout_scratch.?.passed_slots.items.len != 0) try stackSlots(scratch, tape);
    if (scratch.met.has_marker) unstackMarkers(scratch, tape);
    if (scratch.anchors) |anchors| if (anchors.followers.items.len != 0) markFollowers(scratch);
    const has_clamp = tape.layout_scratch.?.clamp != null;
    if (has_clamp) markMaybeCut(scratch);

    // Each stacked element's stacking context, from a stack of the contexts
    // open at it.
    scratch.pending.clearRetainingCapacity();
    try scratch.pending.ensureUnusedCapacity(gpa, scratch.stacked.items.len);
    for (scratch.stacked.items) |*stacked| {
        while (scratch.pending.items.len != 0 and ends[scratch.pending.items[scratch.pending.items.len - 1]] <= stacked.node) _ = scratch.pending.pop();
        stacked.context = if (scratch.pending.items.len == 0) 0 else scratch.pending.items[scratch.pending.items.len - 1];
        // An anchored element belongs to no stacking context of the view,
        // and sorts after every element that does, with the planes inside
        // it, unless a plane around it holds it, which only its place in
        // the view can draw.
        if (stacked.position == .anchored and (transforms.len == 0 or !isInPlane(tape, stacked.node))) stacked.context = none;
        if (transforms.len != 0 and stacked.proxy != none and stacked.position == .fixed) stacked.context = contextOutsidePlanes(scratch, tape, stacked.node, stacked.context);
        if (stacked.is_context) scratch.pending.appendAssumeCapacity(stacked.node);
        // A nested view hands its `fixed` elements to the root, wherever
        // they stand, and the elements of its root's context to the view
        // around it when its root makes no stacking context.
        stacked.is_lifted = scratch.is_nested and stacked.position != .anchored and
            (stacked.position == .fixed or (scratch.hands and stacked.context == 0)) and
            (transforms.len == 0 or isLiftable(scratch, tape, stacked.*));
    }
    scratch.pending.clearRetainingCapacity();

    try scratch.order.resize(gpa, scratch.stacked.items.len);
    for (scratch.order.items, 0..) |*index, i| index.* = @intCast(i);
    if (has_order and scratch.stacked.items.len > 1) {
        try sortOrdered(scratch, tape);
    } else if (scratch.stacked.items.len < few_stacked or !placeByLevel(scratch)) {
        std.mem.sort(u32, scratch.order.items, @as([]const Stacked, scratch.stacked.items), lessStacked);
    }
    // The length comes from the tape and not from `transforms`: keeping that
    // slice alive past the sort costs a frame of 1,000 absolute boxes about 800
    // instructions.
    if (scratch.hands and tape.declaredTransforms().len != 0) keepAroundKept(scratch);
    // Where each stacking context's members start in the order, which
    // `Planner.context` reads; two binary searches of the order for each context
    // cost a frame of 1,000 absolute boxes about 176 instructions a box.
    var root_members: u32 = none;
    for (scratch.order.items, 0..) |index, i| {
        const around = scratch.stacked.items[index].context;
        if (i != 0 and around == scratch.stacked.items[scratch.order.items[i - 1]].context) continue;
        if (around == 0) {
            root_members = @intCast(i);
        } else if (around != none) {
            scratch.stacked.items[scratch.member.items[around]].members = @intCast(i);
        }
    }

    const has_clips = tape.clips.items.len != 0 or cutCells(tape).len != 0;
    if (has_clips and (scratch.met.has_open_context or scratch.met.has_fixed)) markMaybeApart(scratch);
    if (scratch.stickies.items.len != 0 and (scratch.met.has_fixed or proxies.len != 0)) markLeftStickies(scratch, tape);

    var planner: Planner = .{ .scratch = scratch, .tape = tape, .is_layered = is_layered, .has_clips = has_clips, .has_order = has_order, .has_clamp = has_clamp, .layers = if (is_layered) .of(tape) else undefined, .is_rare = is_layered or has_order or scratch.outlines.items.len != 0, .root_members = root_members };
    switch (scratch.has_cuts) {
        inline else => |has_cuts| try planner.context(has_cuts, 0, 1),
    }
    // What the view hands to the view around it, each in a segment of its
    // own, in declaration order, which the view around it orders. A
    // `fixed` element that a mounted view handed goes on as it is.
    for (scratch.stacked.items, 0..) |stacked, i| {
        if (!stacked.is_lifted) continue;
        const ordinal: u32 = @intCast(scratch.lifts.items.len);
        var lift: Lift = .{ .node = stacked.node, .proxy = stacked.proxy, .z = stacked.z, .is_fixed = stacked.position == .fixed };
        if (stacked.proxy != none) {
            lift.is_static = proxies[stacked.proxy].is_static;
        } else if (lift.is_fixed) {
            const inset = scratch.recordOf(stacked.node).?.inset;
            lift.is_static = .{ inset.left == .auto and inset.right == .auto, inset.top == .auto and inset.bottom == .auto };
        }
        try scratch.lifts.append(gpa, lift);
        if (stacked.proxy != none and stacked.position == .fixed) {
            try planner.step(.forward, ordinal);
            continue;
        }
        try planner.step(.lift_open, ordinal);
        switch (scratch.has_cuts) {
            inline else => |has_cuts| try planner.member(has_cuts, @intCast(i), none, 1),
        }
        try planner.step(.lift_close, 0);
    }
    // The top layer: each anchored element in declaration order, faded by
    // nothing around it.
    for (scratch.stacked.items) |stacked| {
        if (stacked.position != .anchored or stacked.context != none) continue;
        try planner.step(.top, stacked.node);
        switch (scratch.has_cuts) {
            inline else => |has_cuts| try planner.context(has_cuts, stacked.node, 1),
        }
        try planner.step(.close, 0);
    }
    if (cutCells(tape).len != 0) nameCells(scratch);
}

/// The element of entry `i` of `entries`, or `none` past their end.
fn nodeAt(entries: anytype, i: usize) u32 {
    return if (i < entries.len) entries[i].node else none;
}

/// Gives each stacked element that follows its anchor the run that moves it,
/// and has the walk look for one around each element inside it.
noinline fn markFollowers(scratch: *Scratch) void {
    scratch.has_cuts = true;
    for (scratch.stickies.items, 0..) |*sticky, i| {
        if (sticky.follow == null) continue;
        const at = scratch.member.items[sticky.node];
        if (at != none) scratch.stacked.items[at].sticky = @intCast(i);
    }
}

/// Marks each stacked element with no sticky offset as one that may paint
/// inside a float that a `line-clamp` cuts.
noinline fn markMaybeCut(scratch: *Scratch) void {
    for (scratch.stacked.items) |*stacked| {
        if (stacked.sticky == none) stacked.sticky = Stacked.maybe_cut;
    }
}

/// Marks each stacking context of the tape's own that an element out of flow
/// inside it may leave a clip around. One that the view hands on copies every
/// clip around it, and one with a run of its own moves all that it holds.
noinline fn markMaybeApart(scratch: *Scratch) void {
    if (scratch.outs.items.len == 0) return;
    for (scratch.stacked.items) |*stacked| {
        if (stacked.is_context and stacked.sticky == none and stacked.proxy == none and !stacked.is_lifted) stacked.proxy = Stacked.maybe_apart;
    }
}

/// Marks every stacking context of the tape's own where a `fixed` element stands
/// in one that sticks or follows its anchor, which moves nothing that it does
/// not contain, and has the walk look for the runs of those that do.
noinline fn markLeftStickies(scratch: *Scratch, tape: *const Tape) void {
    const parents = tape.nodes.items(.parent);
    scratch.met.leaves_sticky = for (scratch.stacked.items) |*held| {
        if (held.position != .fixed) continue;
        const is_own = held.proxy == none or held.proxy == Stacked.maybe_apart;
        const container = if (is_own) containerAround(scratch, tape, held.node, .fixed) orelse 0 else 0;
        var at = if (is_own) parents[held.node] else held.node;
        while (at > container) : (at = parents[at]) {
            if (scratch.stickyOf(at) != null) break;
        } else continue;
        break true;
    } else return;
    scratch.has_cuts = true;
    for (scratch.stacked.items) |*stacked| {
        if (stacked.is_context and stacked.proxy == none and !stacked.is_lifted) stacked.proxy = Stacked.maybe_apart;
    }
}

/// Gives each cell of `tape` that cuts what it holds a clip for the planner,
/// which writes its steps as those of a clip of the tape.
noinline fn markCells(scratch: *Scratch, tape: *const Tape) void {
    for (cutCells(tape)) |n| {
        if (scratch.clip_of.items[n] == none) scratch.clip_of.items[n] = cell_mark | n;
    }
}

/// Makes a `cell` of each step that opens or copies a clip that `markCells`
/// gave.
noinline fn nameCells(scratch: *Scratch) void {
    for (scratch.steps.items) |*step| {
        const clip = switch (step.kind) {
            .open => scratch.clip_of.items[step.index],
            .copy => step.index,
            else => continue,
        };
        if (cellOf(clip)) |cell| step.* = .{ .kind = .cell, .index = cell };
    }
}

/// Keeps in a view that hands the stacked elements of its root's stacking
/// context, beside each one that `isLiftable` keeps, every one whose order
/// against a kept one a hand would turn. What the view keeps paints at its
/// slot's place, so one with a negative level goes only from before the
/// first element kept, and one with a level of zero or more only from after
/// the last. A `fixed` element goes to the root wherever it paints.
fn keepAroundKept(scratch: *Scratch) void {
    const stacked = scratch.stacked.items;
    const order = scratch.order.items;
    // The root's context is 0, the least, so its members sort first.
    var end: usize = 0;
    while (end < order.len and stacked[order[end]].context == 0) end += 1;
    const members = order[0..end];
    const first = for (members, 0..) |index, i| {
        if (!stacked[index].is_lifted) break i;
    } else return;
    var last = members.len;
    while (last != 0) {
        last -= 1;
        if (!stacked[members[last]].is_lifted) break;
    }
    for (members, 0..) |index, i| {
        const member = &stacked[index];
        if (!member.is_lifted or member.position == .fixed) continue;
        if (if (member.z < 0) i > first else i < last) member.is_lifted = false;
    }
}

/// How many stacked elements `placeByLevel` is worth its two passes for, where a
/// sort of fewer costs less.
const few_stacked = 32;

/// Puts `order`, which names the stacked elements in declaration order, in the
/// order of `lessStacked`, by counting how many are at each level and in each
/// stacking context. Returns false, and changes nothing, where the levels lie
/// too far apart to count.
noinline fn placeByLevel(scratch: *Scratch) bool {
    const stacked = scratch.stacked.items;
    const order = scratch.order.items;
    var low = stacked[0].z;
    var high = low;
    var has_contexts = false;
    for (stacked) |*one| {
        low = @min(low, one.z);
        high = @max(high, one.z);
        has_contexts = has_contexts or one.context != 0;
    }
    var starts: [64]u32 = undefined;
    const last: u32 = @bitCast(high -% low);
    if (last >= starts.len) return false;
    if (last != 0) {
        const levels = starts[0 .. last + 1];
        @memset(levels, 0);
        for (stacked) |*one| levels[@as(u32, @bitCast(one.z -% low))] += 1;
        var next: u32 = 0;
        for (levels) |*start| {
            const count = start.*;
            start.* = next;
            next += count;
        }
        for (stacked, 0..) |*one, i| {
            const start = &levels[@as(u32, @bitCast(one.z -% low))];
            order[start.*] = @intCast(i);
            start.* += 1;
        }
    }
    if (has_contexts) placeByContext(scratch);
    return true;
}

/// Puts `order` in the order of the stacking contexts, each of which keeps the
/// order of its members. Leaves the end of each context in its `members`, and
/// `pending`, which has room for every stacked element, empty.
noinline fn placeByContext(scratch: *Scratch) void {
    const stacked = scratch.stacked.items;
    const member = scratch.member.items;
    const order = scratch.order.items;
    const before = scratch.pending.addManyAsSliceAssumeCapacity(order.len);
    defer scratch.pending.clearRetainingCapacity();
    @memcpy(before, order);
    // A context with no member holds `none`, so one with some holds one less.
    var outside: u32 = 0;
    for (stacked) |*one| {
        if (one.context == 0) outside += 1 else if (one.context != none) stacked[member[one.context]].members +%= 1;
    }
    for (stacked) |*one| {
        if (one.members == none) continue;
        const count = one.members + 1;
        one.members = outside;
        outside += count;
    }
    var in_root: u32 = 0;
    for (before) |index| {
        const start = switch (stacked[index].context) {
            0 => &in_root,
            // What belongs to no context of the view comes after all that do.
            none => &outside,
            else => |context| &stacked[member[context]].members,
        };
        order[start.*] = index;
        start.* += 1;
    }
}

/// Whether stacked element `a` paints before `b`: by stacking context, then
/// by level. The sort is stable, so one level keeps declaration order;
/// `std.mem.sortUnstable` with declaration order as a third key costs a
/// frame of 1,000 boxes about 27,500 instructions more.
fn lessStacked(stacked: []const Stacked, a: u32, b: u32) bool {
    const left = stacked[a];
    const right = stacked[b];
    if (left.context != right.context) return left.context < right.context;
    return left.z < right.z;
}

/// The stacked elements and each element's place in order-modified
/// document order, which `lessOrderedStacked` sorts by.
const OrderedStacked = struct {
    stacked: []const Stacked,
    sequence: []const u32,
};

/// Sorts `Scratch.order` for a tape with an `order`. Out of line, so that the
/// plan of a tape with none carries none of its code.
noinline fn sortOrdered(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    try numberOrdered(scratch, tape);
    const sorting: OrderedStacked = .{ .stacked = scratch.stacked.items, .sequence = scratch.sequence.items };
    std.mem.sortUnstable(u32, scratch.order.items, sorting, lessOrderedStacked);
}

/// `lessStacked` for a tape with an `order`, where one level keeps
/// order-modified document order (css-flexbox-1 section 5.4).
fn lessOrderedStacked(sorting: OrderedStacked, a: u32, b: u32) bool {
    const left = sorting.stacked[a];
    const right = sorting.stacked[b];
    if (left.context != right.context) return left.context < right.context;
    if (left.z != right.z) return left.z < right.z;
    return sorting.sequence[left.node] < sorting.sequence[right.node];
}

/// Whether the last layout of `tape` found an element with an `order`, which
/// paint then follows for the items of flex and grid containers by `plan`. A
/// tape with no rare layout record has none, and its layout leaves the flag
/// as it was.
pub fn isOrdered(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return tape.rare_layouts.items.len != 0 and scratch.is_ordered;
}

/// Whether the children of element `n` go in the order their `order`
/// gives: those of a flex or a grid container (css-flexbox-1 section 5.4,
/// css-grid-2 section 9).
fn isOrdering(tape: *const Tape, n: u32) bool {
    return tape.nodes.items(.kind)[n] == .box and !isBlockContainer(tape, n);
}

/// The `order` that paint gives child `n` of a flex or a grid container: a
/// box out of flow is no item, and counts as 0 (css-flexbox-1 section 5.4).
fn paintOrder(tape: *const Tape, n: u32) i32 {
    switch (tape.positionOf(n)) {
        .absolute, .fixed, .anchored => return 0,
        .static, .relative, .sticky => {},
    }
    return rareLayoutOf(tape, n).order;
}

/// Whether child `a` paints before `b`: by `order`, then as declared.
fn lessOrder(tape: *const Tape, a: u32, b: u32) bool {
    const left = paintOrder(tape, a);
    const right = paintOrder(tape, b);
    return if (left != right) left < right else a < b;
}

/// Pushes the children of element `n` onto `Scratch.children`, in the
/// order their `order` gives where `n` is a flex or a grid container, and
/// in declaration order otherwise, and returns where they start.
fn pushChildren(scratch: *Scratch, tape: *const Tape, n: u32) Allocator.Error!usize {
    const ends = tape.nodes.items(.end);
    const mark = scratch.children.items.len;
    var c = n + 1;
    while (c < ends[n]) : (c = ends[c]) try scratch.children.append(scratch.gpa, c);
    if (isOrdering(tape, n)) std.mem.sortUnstable(u32, scratch.children.items[mark..], tape, lessOrder);
    return mark;
}

/// Writes each element's place in the order-modified document order of
/// `tape` to `Scratch.sequence`: the tape's order, with the children of
/// each flex and grid container in the order their `order` gives.
fn numberOrdered(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
    try scratch.sequence.resize(scratch.gpa, tape.nodes.len);
    var next: u32 = 0;
    try numberSubtree(scratch, tape, 0, &next);
}

fn numberSubtree(scratch: *Scratch, tape: *const Tape, n: u32, next: *u32) Allocator.Error!void {
    scratch.sequence.items[n] = next.*;
    next.* += 1;
    const mark = try pushChildren(scratch, tape, n);
    const end = scratch.children.items.len;
    for (mark..end) |k| try numberSubtree(scratch, tape, scratch.children.items[k], next);
    scratch.children.shrinkRetainingCapacity(mark);
}

/// The walk that writes the steps of `plan`.
const Planner = struct {
    scratch: *Scratch,
    tape: *const Tape,
    /// Whether the elements in flow paint in layers, as `isLayered` says.
    is_layered: bool,
    /// Whether an element of the tape clips or a cell of it cuts.
    has_clips: bool,
    /// Whether some element of the tape declares an `order`.
    has_order: bool,
    /// Whether a block of the tape has a `line-clamp`.
    has_clamp: bool,
    /// What the walk in layers looks for, `undefined` unless `is_layered`.
    layers: Layers,
    /// Whether the elements in flow paint in layers or in the order their
    /// `order` gives, or an outline goes over them.
    is_rare: bool,
    /// The next element's place in paint order.
    next_rank: u32 = 0,
    /// Where the stacked elements of the root's stacking context start in
    /// `Scratch.order`, or `none` when there are none.
    root_members: u32,

    const Layers = struct {
        /// Whether a table of the tape has columns that come after its cells.
        has_late_columns: bool,
        /// Whether a paragraph of the tape has a block-level box among its runs.
        has_line_blocks: bool,
        /// Whether a block that clips paints its background and its content
        /// apart, as a negative margin may pull the next block between the two.
        splits_clips: bool,

        /// Those of `tape`. Out of line, as most tapes paint in tree order.
        noinline fn of(tape: *const Tape) Layers {
            return .{
                .has_late_columns = hasLateColumns(tape),
                .has_line_blocks = hasLineBlocks(tape),
                .splits_clips = tape.clips.items.len != 0 and tape.layout_scratch.?.may_overlap and hasOverlap(tape),
            };
        }
    };

    fn step(planner: *Planner, kind: Step.Kind, index: u32) Allocator.Error!void {
        try planner.append(.{ .kind = kind, .index = index });
    }

    fn own(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        scratch.rank.items[n] = planner.next_rank;
        planner.next_rank += 1;
        try planner.append(.{ .kind = .own, .index = n, .alpha = alpha });
    }

    /// Appends `made`, for the check alone where the list has room, as it has
    /// from the second plan of a tape on.
    inline fn append(planner: *Planner, made: Step) Allocator.Error!void {
        const steps = &planner.scratch.steps;
        if (steps.items.len == steps.capacity) try planner.reserveStep();
        steps.appendAssumeCapacity(made);
    }

    noinline fn reserveStep(planner: *Planner) Allocator.Error!void {
        @branchHint(.cold);
        try planner.scratch.steps.ensureUnusedCapacity(planner.scratch.gpa, 1);
    }

    /// Paints stacking context `n`, whose elements outside it are faded by
    /// `outer`, in the phases of Appendix E. With `has_cuts`, `clip` cuts an
    /// element of the tape: a copy for each, so that a tape with no `clip`
    /// tests nothing for one.
    fn context(planner: *Planner, comptime has_cuts: bool, n: u32, outer: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const alpha = outer * opacityOf(planner.tape, n);
        // A plane holds its element and the whole of its stacking context,
        // which nothing else paints into.
        const plane = planeOf(planner.tape, n);
        if (plane != none) try planner.step(.plane_open, plane);
        const is_cut = has_cuts and cutOf(planner.tape, n) != null;
        if (is_cut) try planner.step(.cut, n);
        try planner.own(n, alpha);
        const clips = scratch.clip_of.items[n] != none;
        if (clips) try planner.step(.open, n);
        const stacked = scratch.stacked.items;
        const order = scratch.order.items;
        const first = if (n == 0) planner.root_members else stacked[scratch.member.items[n]].members;
        var at: usize = if (first == none) order.len else first;
        // Step 2: the stacking contexts with a negative level. What the
        // view hands to the view around it paints there instead.
        while (at < order.len and stacked[order[at]].context == n and stacked[order[at]].z < 0) : (at += 1) {
            if (!stacked[order[at]].is_lifted) try planner.member(has_cuts, order[at], n, alpha);
        }
        // Steps 3 to 7: the elements in flow.
        try planner.flow(n, alpha);
        // Steps 8 and 9: the positioned elements and stacking contexts at
        // level 0, then those above.
        while (at < order.len and stacked[order[at]].context == n) : (at += 1) {
            if (!stacked[order[at]].is_lifted) try planner.member(has_cuts, order[at], n, alpha);
        }
        if (clips) try planner.closeOwn(n, alpha);
        if (is_cut) try planner.step(.close, 0);
        if (plane != none) try planner.step(.plane_close, plane);
    }

    /// Paints stacked element `index` among the stacked elements of stacking
    /// context `around`, inside copies of the clips between the two that
    /// apply to it, and the run of its sticky offset. With `around` of
    /// `none`, every clip around it that applies to it is copied, as for
    /// what the view hands to the view around it.
    fn member(planner: *Planner, comptime has_cuts: bool, index: u32, around: u32, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const stacked = scratch.stacked.items[index];
        if (stacked.proxy != none) return planner.proxy(has_cuts, stacked, around, alpha);
        // A tape with no clip has none to copy, and the walk finds the
        // containing block of each element out of flow.
        var opened: u32 = if (has_cuts or planner.has_clips) try planner.copyClips(has_cuts, stacked.node, around, false) else 0;
        if (stacked.sticky != none) opened += try planner.openRuns(stacked, around);
        if (stacked.is_context) {
            try planner.context(has_cuts, stacked.node, alpha);
        } else {
            if (has_cuts and cutOf(planner.tape, stacked.node) != null) {
                try planner.step(.cut, stacked.node);
                opened += 1;
            }
            try planner.own(stacked.node, alpha);
            const clips = scratch.clip_of.items[stacked.node] != none;
            if (clips) try planner.step(.open, stacked.node);
            try planner.flow(stacked.node, alpha);
            if (clips) try planner.closeOwn(stacked.node, alpha);
        }
        while (opened != 0) : (opened -= 1) try planner.step(.close, 0);
    }

    /// `member` for a stacking context that is `maybe_apart`.
    noinline fn memberApart(planner: *Planner, comptime has_cuts: bool, n: u32, around: u32, alpha: f32) Allocator.Error!void {
        if (!has_cuts or planner.scratch.met.leaves_sticky) {
            if (planner.baseOf(has_cuts, n, around)) |base| return planner.apart(has_cuts, n, around, base, alpha);
        }
        const index = planner.scratch.member.items[n];
        planner.scratch.stacked.items[index].proxy = none;
        return planner.member(has_cuts, index, around, alpha);
    }

    /// The nearest element around stacking context `n`, or `around`, whose clip
    /// applies to all that `n` paints, where an element out of flow inside `n`
    /// leaves a clip nearer than that, or null where none does. With `has_cuts`,
    /// one may leave a sticky element too.
    noinline fn baseOf(planner: *const Planner, comptime has_cuts: bool, n: u32, around: u32) ?u32 {
        const scratch = planner.scratch;
        const nodes = planner.tape.nodes.slice();
        const end = nodes.items(.end)[n];
        var base = n;
        for (scratch.stacked.items[scratch.member.items[n] + 1 ..]) |*held| {
            if (held.node >= end) break;
            const is_own = held.proxy == none or held.proxy == Stacked.maybe_apart;
            const container = switch (held.position) {
                .absolute => if (is_own) containerAround(scratch, planner.tape, held.node, .absolute) else continue,
                .fixed => if (is_own) containerAround(scratch, planner.tape, held.node, .fixed) else null,
                .static, .relative, .sticky, .anchored => continue,
            };
            base = @min(base, @max(container orelse around, around));
        }
        var may_leave = false;
        var at = n;
        while (at > base) : (at = nodes.items(.parent)[at]) {
            if (scratch.clip_of.items[at] != none) {
                if (!has_cuts) return base;
                may_leave = true;
            }
            if (!has_cuts or scratch.stickyOf(at) == null) continue;
            // A path or a mask of `n` stands where the group of `n` does, which
            // no sticky element would then move.
            if (isShaped(planner.tape, n)) return null;
            may_leave = true;
        }
        return if (may_leave) base else null;
    }

    /// `context` for stacking context `n`, a member of `around`, where `baseOf`
    /// found `base`: each part of it opens the clips inside `base` that apply to
    /// it, all in one group (css-overflow-3 §3, css-color-4 §3.2).
    noinline fn apart(planner: *Planner, comptime has_cuts: bool, n: u32, around: u32, base: u32, outer: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const alpha = outer * opacityOf(planner.tape, n);
        var held: u32 = if (base != around) try planner.copyClips(has_cuts, base, around, true) else 0;
        try scratch.steps.append(scratch.gpa, .{ .kind = .group_open, .index = n, .alpha = alpha });
        scratch.met.has_group = true;
        const stacked = scratch.stacked.items;
        const order = scratch.order.items;
        const first = stacked[scratch.member.items[n]].members;
        var at: usize = if (first == none) order.len else first;
        const clip = scratch.clip_of.items[n];
        var opened = try planner.openPart(has_cuts, n, base);
        try planner.own(n, alpha);
        if (clip != none) try planner.step(.open, n);
        if (at < order.len and stacked[order[at]].context == n and stacked[order[at]].z < 0) {
            opened += @intFromBool(clip != none);
            while (opened != 0) : (opened -= 1) try planner.step(.close, 0);
            while (at < order.len and stacked[order[at]].context == n and stacked[order[at]].z < 0) : (at += 1) {
                if (!stacked[order[at]].is_lifted) try planner.member(has_cuts, order[at], base, alpha);
            }
            opened = try planner.openPart(has_cuts, n, base);
            if (clip != none) try planner.step(.copy, clip);
        }
        try planner.flow(n, alpha);
        if (clip != none) try planner.closeOwn(n, alpha);
        while (opened != 0) : (opened -= 1) try planner.step(.close, 0);
        while (at < order.len and stacked[order[at]].context == n) : (at += 1) {
            if (!stacked[order[at]].is_lifted) try planner.member(has_cuts, order[at], base, alpha);
        }
        try planner.step(.group_close, n);
        while (held != 0) : (held -= 1) try planner.step(.close, 0);
    }

    /// Opens the runs inside `base` that hold what stacking context `n`, which
    /// paints in parts, draws of its own, and returns how many.
    fn openPart(planner: *Planner, comptime has_cuts: bool, n: u32, base: u32) Allocator.Error!u32 {
        var opened = try planner.copyClips(has_cuts, n, base, false);
        if (!has_cuts) return opened;
        const stacked = planner.scratch.stacked.items[planner.scratch.member.items[n]];
        if (stacked.sticky != none) opened += try planner.openRuns(stacked, base);
        if (cutOf(planner.tape, n) == null) return opened;
        try planner.step(.cut, n);
        return opened + 1;
    }

    /// Closes the run of the clip of element `n`, which its outline is
    /// outside of.
    fn closeOwn(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        try planner.step(.close, 0);
        const outlines = planner.scratch.outlines.items;
        if (outlines.len == 0) return;
        const held = std.sort.binarySearch(Outline, outlines, n, Outline.order) orelse return;
        try planner.scratch.steps.append(planner.scratch.gpa, .{ .kind = .outline, .index = @intCast(held), .alpha = alpha });
    }

    /// Opens the runs of `stacked`, whose stacking context is `around`, for
    /// its sticky offset and for the float around it that a `line-clamp`
    /// cuts, and returns how many it opened.
    noinline fn openRuns(planner: *Planner, stacked: Stacked, around: u32) Allocator.Error!u32 {
        var opened: u32 = 0;
        if (stacked.sticky != Stacked.maybe_cut) {
            try planner.step(.sticky, stacked.sticky);
            opened += 1;
        }
        if (planner.has_clamp) if (planner.floatAround(stacked.node, around)) |found| {
            try planner.step(.floor, found);
            opened += 1;
        };
        return opened;
    }

    /// The float that stacked element `n` is or that holds it inside stacking
    /// context `around`, where a `line-clamp` cuts that float, or null.
    fn floatAround(planner: *const Planner, n: u32, around: u32) ?u32 {
        const tape = planner.tape;
        const parents = tape.nodes.items(.parent);
        var at = n;
        while (at != around and at != 0) : (at = parents[at]) {
            if (rareLayoutOf(tape, at).float != .none and clamp.shownOf(tape, at) != null) return at;
            if (inline_layout.isOutOfFlow(tape, at)) return null;
        }
        return null;
    }

    /// Marks an index in `Scratch.pending` as an element that `clip` cuts,
    /// rather than a clip to copy.
    const cut_mark: u32 = 1 << 31;
    /// Marks one as an index in `Scratch.stickies`, below `cell_mark`.
    const follower_mark: u32 = 1 << 29;

    /// Opens the run that copies `pending`, a clip, or an element that
    /// `clip` cuts when `cut_mark` marks it, or that follows its anchor when
    /// `follower_mark` does.
    fn copy(planner: *Planner, pending: u32) Allocator.Error!void {
        if (pending & cut_mark != 0) return planner.step(.cut, pending & ~cut_mark);
        if (pending & (cell_mark | follower_mark) == follower_mark) return planner.step(.sticky, pending & ~follower_mark);
        try planner.step(.copy, pending);
    }

    /// Opens copies of the clips that apply to element `n` between it and
    /// `around`, with `with_own` its own too, and with `has_cuts` those of
    /// each element that `clip` cuts and the runs of those that follow their
    /// anchors, or that stick where a `fixed` element leaves one, the outermost
    /// first, and returns how many.
    noinline fn copyClips(planner: *Planner, comptime has_cuts: bool, n: u32, around: u32, with_own: bool) Allocator.Error!u32 {
        const scratch = planner.scratch;
        const mark = scratch.pending.items.len;
        defer scratch.pending.shrinkRetainingCapacity(mark);
        const moves = has_cuts and scratch.met.leaves_sticky;
        if (with_own) {
            if (scratch.clip_of.items[n] != none) try scratch.pending.append(scratch.gpa, scratch.clip_of.items[n]);
            if (moves) if (scratch.stickyOf(n)) |held| try scratch.pending.append(scratch.gpa, follower_mark | held);
        }
        var walk: Applying = .init(scratch, planner.tape, n);
        while (walk.next()) |outer| {
            if (outer.node == around) break;
            const clip = scratch.clip_of.items[outer.node];
            if (outer.applies and clip != none) try scratch.pending.append(scratch.gpa, clip);
            if (!has_cuts) continue;
            if (cutOf(planner.tape, outer.node) != null) try scratch.pending.append(scratch.gpa, cut_mark | outer.node);
            if (outer.applies) if (scratch.stickyOf(outer.node)) |held| {
                if (moves or scratch.stickies.items[held].follow != null) try scratch.pending.append(scratch.gpa, follower_mark | held);
            };
        }
        const copied = scratch.pending.items[mark..];
        var i = copied.len;
        while (i > 0) {
            i -= 1;
            if (has_cuts) try planner.copy(copied[i]) else try planner.step(.copy, copied[i]);
        }
        return @intCast(copied.len);
    }

    /// Places what a mounted view hands, the proxy `stacked`, among the
    /// stacked elements of stacking context `around`, inside copies of the
    /// clips that apply to its slot's content: the slot's own, when the
    /// slot is not `around`, whose run is open already, and those between
    /// the slot and `around`. No clip applies to a `fixed` element. Places a
    /// stacking context of the tape's own that is `maybe_apart` too.
    fn proxy(planner: *Planner, comptime has_cuts: bool, stacked: Stacked, around: u32, alpha: f32) Allocator.Error!void {
        if (stacked.proxy == Stacked.maybe_apart) return planner.memberApart(has_cuts, stacked.node, around, alpha);
        const scratch = planner.scratch;
        const slot = stacked.node;
        var opened: u32 = if (stacked.position != .fixed and slot != around) try planner.copyClips(has_cuts, slot, around, true) else 0;
        scratch.proxy_rank.items[stacked.proxy] = planner.next_rank;
        planner.next_rank += 1;
        try scratch.steps.append(scratch.gpa, .{ .kind = .lift, .index = stacked.proxy, .alpha = alpha });
        while (opened != 0) : (opened -= 1) try planner.step(.close, 0);
    }

    /// Paints the elements inside `n` that are in flow and not stacked, in
    /// declaration order, each with its clip around the elements inside it.
    /// The floats among them paint after the rest, in declaration order,
    /// each with what is inside it as though it made a stacking context:
    /// step 5 of Appendix E, after the backgrounds of the blocks in flow of
    /// step 4. A float inside a box that clips paints at the end of that
    /// box's run, inside its clip.
    fn flow(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        if (planner.is_rare) return planner.flowRarely(n, alpha);
        return planner.flowInTree(n, alpha);
    }

    /// `flow` in the order that the tape asks for, with the outlines among the
    /// steps over them.
    noinline fn flowRarely(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const first = planner.scratch.steps.items.len;
        if (planner.is_layered) {
            try planner.flowInLayers(n, alpha);
        } else if (planner.has_order) {
            try planner.flowOrdered(n, alpha);
        } else {
            try planner.flowInTree(n, alpha);
        }
        if (planner.scratch.outlines.items.len != 0) try planner.placeOutlines(n, first, alpha);
    }

    /// Writes a step for each outline of the elements that the steps from
    /// `first` on paint, all in flow inside element `n`, and for that of `n`,
    /// unless it clips: after the last step of the nearest element around it
    /// that paints whole, or of the flow, and outside the run of its own clip
    /// (CSS 2.2 Appendix E, step 10).
    fn placeOutlines(planner: *Planner, n: u32, first: usize, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const gpa = scratch.gpa;
        const ends = planner.tape.nodes.items(.end);
        scratch.flowing.clearRetainingCapacity();
        try scratch.flowing.appendSlice(gpa, scratch.steps.items[first..]);
        scratch.steps.shrinkRetainingCapacity(first);
        scratch.outlined.clearRetainingCapacity();
        scratch.wholes.clearRetainingCapacity();
        if (scratch.clip_of.items[n] == none) try planner.meetOutline(n);
        for (scratch.flowing.items) |flowing| {
            if (flowing.kind == .close) {
                // What paints whole inside a run ends before the run does.
                while (scratch.wholes.pop()) |open| {
                    try planner.drawOutlines(open.outlined, alpha);
                    if (open.node == none) break;
                }
                try scratch.steps.append(gpa, flowing);
                continue;
            }
            const node = flowing.index;
            while (scratch.wholes.getLastOrNull()) |open| {
                if (open.node == none or (node >= open.node and node < ends[open.node])) break;
                try planner.drawOutlines(open.outlined, alpha);
                _ = scratch.wholes.pop();
            }
            try scratch.steps.append(gpa, flowing);
            const outlined: u32 = @intCast(scratch.outlined.items.len);
            switch (flowing.kind) {
                .own => {
                    if (planner.isWhole(node)) try scratch.wholes.append(gpa, .{ .node = node, .outlined = outlined });
                    try planner.meetOutline(node);
                },
                .open, .copy, .floor => try scratch.wholes.append(gpa, .{ .node = none, .outlined = outlined }),
                .borders => {},
                .close, .sticky, .cut, .cell, .outline, .rules, .top, .lift, .lift_open, .lift_close, .forward, .plane_open, .plane_close, .group_open, .group_close => unreachable,
            }
        }
        try planner.drawOutlines(0, alpha);
    }

    /// Whether element `n`, in flow, paints with everything inside it before
    /// anything after it, outlines too, as though it made a stacking context: a
    /// float, an atomic inline, or an item of a flex or a grid container.
    fn isWhole(planner: *const Planner, n: u32) bool {
        const tape = planner.tape;
        const record = rareLayoutOf(tape, n);
        if (record.float != .none or record.display.isAtomicInline()) return true;
        if (tape.paragraphScratch()) |paragraphs| if (paragraphs.standingOf(tape, n) != null) return false;
        return !holdsBlocks(tape, boxParent(tape, n));
    }

    /// Notes the outline of element `n`, if paint holds one, for the next
    /// `drawOutlines`.
    fn meetOutline(planner: *Planner, n: u32) Allocator.Error!void {
        const scratch = planner.scratch;
        const held = std.sort.binarySearch(Outline, scratch.outlines.items, n, Outline.order) orelse return;
        try scratch.outlined.append(scratch.gpa, @intCast(held));
    }

    /// Writes a step for each outline met since there were `mark` of them, that
    /// of an element after those inside it, and forgets them.
    fn drawOutlines(planner: *Planner, mark: usize, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const met = scratch.outlined.items[mark..];
        std.mem.sortUnstable(u32, met, planner, isInnerFirst);
        for (met) |held| {
            try scratch.steps.append(scratch.gpa, .{ .kind = .outline, .index = held, .alpha = alpha });
        }
        scratch.outlined.shrinkRetainingCapacity(mark);
    }

    fn isInnerFirst(planner: *const Planner, a: u32, b: u32) bool {
        const outlines = planner.scratch.outlines.items;
        const ends = planner.tape.nodes.items(.end);
        const left = outlines[a].node;
        const right = outlines[b].node;
        return if (ends[left] != ends[right]) ends[left] < ends[right] else left > right;
    }

    /// `flow` in declaration order. Inline, so that `flow` is this walk and
    /// one test for a tape that asks for nothing else.
    inline fn flowInTree(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const ends = planner.tape.nodes.items(.end);
        const mark = scratch.pending.items.len;
        var i = n + 1;
        while (i < ends[n]) {
            while (scratch.pending.items.len > mark and scratch.pending.items[scratch.pending.items.len - 1] <= i) {
                _ = scratch.pending.pop();
                try planner.step(.close, 0);
            }
            if (scratch.member.items[i] != none or scratch.isHidden(ends, i)) {
                i = ends[i];
                continue;
            }
            try planner.own(i, alpha);
            if (scratch.clip_of.items[i] != none) {
                try planner.step(.open, i);
                try scratch.pending.append(scratch.gpa, ends[i]);
            }
            i += 1;
        }
        while (scratch.pending.items.len > mark) {
            _ = scratch.pending.pop();
            try planner.step(.close, 0);
        }
    }

    /// `flow` for a tape with an `order` and no layers: the children of each
    /// element in order-modified document order, which puts the items of a
    /// flex or a grid container in the order their `order` gives
    /// (css-flexbox-1 section 5.4), each with its clip around the elements
    /// inside it.
    fn flowOrdered(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const mark = try pushChildren(scratch, planner.tape, n);
        const end = scratch.children.items.len;
        for (mark..end) |k| {
            const c = scratch.children.items[k];
            if (planner.isSkipped(c)) continue;
            try planner.own(c, alpha);
            const clips = scratch.clip_of.items[c] != none;
            if (clips) try planner.step(.open, c);
            try planner.flowOrdered(c, alpha);
            if (clips) try planner.step(.close, 0);
        }
        scratch.children.shrinkRetainingCapacity(mark);
    }

    /// `flow` in the order of CSS 2.2 Appendix E: the backgrounds of blocks in
    /// flow (step 4), then floats (step 5), then the content of lines (step 7).
    /// Flex and grid items (css-flexbox-1 §5.4), atomic inlines and boxes that
    /// clip paint whole.
    fn flowInLayers(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const tape = planner.tape;
        const scratch = planner.scratch;
        const mark = scratch.floats.items.len;
        if (isParagraphBox(tape, n)) {
            // A paragraph that the walk enters by itself, as a float, an
            // atomic inline or the root of a stacking context is one, has
            // no block around it whose step 4 set its floats aside.
            try planner.paragraphBackgrounds(n, alpha);
            var f = if (planner.has_clamp) try planner.clampedFloats(mark, alpha) else mark;
            while (f < scratch.floats.items.len) : (f += 1) try planner.whole(scratch.floats.items[f], alpha);
            scratch.floats.shrinkRetainingCapacity(mark);
            return planner.inlineContent(n, alpha);
        }
        const is_inline_box = planner.layers.has_line_blocks and isInlineBox(tape, n);
        if (is_inline_box) {
            try planner.paragraphBackgrounds(n, alpha);
        } else {
            if (!holdsBlocks(tape, n)) return planner.items(n, alpha);
            try planner.blockBackgrounds(n, alpha);
        }
        // The floats this walk set aside, each of which may set aside more
        // and paint them before it returns.
        var f = if (planner.has_clamp) try planner.clampedFloats(mark, alpha) else mark;
        while (f < scratch.floats.items.len) : (f += 1) try planner.whole(scratch.floats.items[f], alpha);
        scratch.floats.shrinkRetainingCapacity(mark);
        if (is_inline_box) return planner.inlineContent(n, alpha);
        try planner.blockForeground(n, alpha);
    }

    /// Whether the walk passes over element `i` and everything inside it:
    /// a stacked element, which its stacking context paints, and one whose
    /// `display` is `none`.
    fn isSkipped(planner: *const Planner, i: u32) bool {
        const scratch = planner.scratch;
        return scratch.member.items[i] != none or scratch.isHidden(planner.tape.nodes.items(.end), i);
    }

    /// Paints element `c` and everything inside it, inside its clip, as
    /// though it made a stacking context.
    fn whole(planner: *Planner, c: u32, alpha: f32) Allocator.Error!void {
        try planner.own(c, alpha);
        const clips = planner.scratch.clip_of.items[c] != none;
        if (clips) try planner.step(.open, c);
        try planner.flowInLayers(c, alpha);
        if (clips) try planner.step(.close, 0);
    }

    /// Paints the floats set aside since `mark`, each of which may set aside
    /// more, inside the runs that a `line-clamp` cuts them with. Returns
    /// where the floats end.
    noinline fn clampedFloats(planner: *Planner, mark: usize, alpha: f32) Allocator.Error!usize {
        const scratch = planner.scratch;
        var f = mark;
        while (f < scratch.floats.items.len) : (f += 1) {
            const c = scratch.floats.items[f];
            const has_floor = clamp.shownOf(planner.tape, c) != null;
            if (has_floor) try planner.step(.floor, c);
            try planner.whole(c, alpha);
            if (has_floor) try planner.step(.close, 0);
        }
        return f;
    }

    /// Paints each child of `n`, which lays them out as items, whole, in
    /// the order their `order` gives.
    fn items(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        const mark = try pushChildren(scratch, planner.tape, n);
        const end = scratch.children.items.len;
        for (mark..end) |k| {
            const c = scratch.children.items[k];
            if (!planner.isSkipped(c)) try planner.whole(c, alpha);
        }
        scratch.children.shrinkRetainingCapacity(mark);
    }

    /// Step 4 inside block container or table `n`: the backgrounds of its
    /// blocks in flow and of those inside them, in tree order, which sets the
    /// floats among them aside, and those among the runs of its paragraphs. The
    /// collapsed borders of a table go over the backgrounds in it.
    fn blockBackgrounds(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const tape = planner.tape;
        const scratch = planner.scratch;
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const kinds = nodes.items(.kind);
        var c = n + 1;
        while (c < ends[n]) : (c = ends[c]) {
            if (planner.layers.has_late_columns and try planner.lateColumns(c, alpha)) continue;
            if (planner.isSkipped(c)) continue;
            if (isFloating(tape, c)) {
                try scratch.floats.append(scratch.gpa, c);
                continue;
            }
            if (kinds[c] == .box) try planner.blockBackground(c, alpha);
        }
        const tables = tape.layout_scratch.?.tables orelse return;
        if (tables.bordersOf(n) == null) return;
        tables.has_border_steps = true;
        try scratch.steps.append(scratch.gpa, .{ .kind = .borders, .index = n, .alpha = alpha });
    }

    /// Step 4 for block `c` in flow, whole when it clips and nothing comes
    /// between its background and its content.
    fn blockBackground(planner: *Planner, c: u32, alpha: f32) Allocator.Error!void {
        if (planner.scratch.clip_of.items[c] != none) {
            return if (planner.layers.splits_clips) planner.clippedBackground(c, alpha) else planner.whole(c, alpha);
        }
        try planner.own(c, alpha);
        try planner.backgroundsIn(c, alpha);
    }

    /// Steps 4 and 5 for block `c` in flow, which clips: its floats paint
    /// inside its clip.
    noinline fn clippedBackground(planner: *Planner, c: u32, alpha: f32) Allocator.Error!void {
        const scratch = planner.scratch;
        try planner.own(c, alpha);
        try planner.step(.open, c);
        const mark = scratch.floats.items.len;
        try planner.backgroundsIn(c, alpha);
        var f = if (planner.has_clamp) try planner.clampedFloats(mark, alpha) else mark;
        while (f < scratch.floats.items.len) : (f += 1) try planner.whole(scratch.floats.items[f], alpha);
        scratch.floats.shrinkRetainingCapacity(mark);
        try planner.step(.close, 0);
    }

    /// Step 4 inside block `c` in flow.
    fn backgroundsIn(planner: *Planner, c: u32, alpha: f32) Allocator.Error!void {
        const tape = planner.tape;
        if (isParagraphBox(tape, c)) {
            try planner.paragraphBackgrounds(c, alpha);
        } else if (holdsBlocks(tape, c) or rareLayoutOf(tape, c).display == .contents) {
            try planner.blockBackgrounds(c, alpha);
        }
    }

    /// Paints the columns of the table whose cells start at element `c`, where
    /// some come after them, first the groups and then the columns (CSS 2.2
    /// §17.5.1). Returns whether `c` is such a column, which has painted.
    noinline fn lateColumns(planner: *Planner, c: u32, alpha: f32) Allocator.Error!bool {
        const tables = planner.tape.layout_scratch.?.tables.?;
        if (tables.isLateColumn(c)) return true;
        const table = tables.columnsBefore(c) orelse return false;
        for (table.column_groups.items) |group| {
            if (!planner.isSkipped(group.node)) try planner.own(group.node, alpha);
        }
        var last: u32 = none;
        for (table.columns.items) |column| {
            // A column that spans several stands here once for each.
            if (column.node == none or column.node == last) continue;
            last = column.node;
            if (!planner.isSkipped(last)) try planner.own(last, alpha);
        }
        return false;
    }

    /// Step 4 inside paragraph or inline box `n`: the backgrounds of the blocks
    /// among its runs, which sets the floats there aside. What an atomic inline
    /// holds paints with it.
    fn paragraphBackgrounds(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const tape = planner.tape;
        const scratch = planner.scratch;
        const ends = tape.nodes.items(.end);
        const kinds = tape.nodes.items(.kind);
        var i = n + 1;
        while (i < ends[n]) {
            if (planner.isSkipped(i)) {
                i = ends[i];
                continue;
            }
            if (kinds[i] != .box) {
                i += 1;
                continue;
            }
            if (inline_layout.floatOf(tape, i) != .none) {
                try scratch.floats.append(scratch.gpa, i);
                i = ends[i];
                continue;
            }
            const level = inline_layout.levelOf(tape, i);
            if (level == .block) try planner.blockBackground(i, alpha);
            i = if (level == .block or level == .atomic) ends[i] else i + 1;
        }
    }

    /// Step 7 inside block container or table `n`: the content of the lines
    /// of its paragraphs, its texts and the views it mounts, and the items of
    /// the flex and grid containers among its blocks, in tree order.
    fn blockForeground(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const tape = planner.tape;
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const kinds = nodes.items(.kind);
        var c = n + 1;
        while (c < ends[n]) : (c = ends[c]) {
            if (planner.isSkipped(c) or isFloating(tape, c)) continue;
            if (kinds[c] == .box) try planner.blockContent(c, alpha) else try planner.whole(c, alpha);
        }
    }

    /// Step 7 for block `c` in flow, unless it clips and `blockBackground`
    /// painted it whole.
    fn blockContent(planner: *Planner, c: u32, alpha: f32) Allocator.Error!void {
        const clip = planner.scratch.clip_of.items[c];
        if (clip == none) return planner.contentIn(c, alpha);
        if (!planner.layers.splits_clips) return;
        try planner.step(.copy, clip);
        try planner.contentIn(c, alpha);
        try planner.step(.close, 0);
    }

    /// Step 7 inside block `c` in flow.
    fn contentIn(planner: *Planner, c: u32, alpha: f32) Allocator.Error!void {
        const tape = planner.tape;
        if (isParagraphBox(tape, c)) return planner.inlineContent(c, alpha);
        if (holdsBlocks(tape, c) or rareLayoutOf(tape, c).display == .contents) return planner.blockForeground(c, alpha);
        try planner.flowInLayers(c, alpha);
    }

    /// The content of paragraph or inline box `n` in tree order: its inline
    /// boxes, its runs, the content of the blocks among them, and its atomic
    /// inlines and boxes that clip whole, leaving out the floats among its
    /// runs, which step 5 painted.
    fn inlineContent(planner: *Planner, n: u32, alpha: f32) Allocator.Error!void {
        const tape = planner.tape;
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const kinds = nodes.items(.kind);
        var i = n + 1;
        while (i < ends[n]) {
            if (planner.isSkipped(i) or inline_layout.floatOf(tape, i) != .none) {
                i = ends[i];
                continue;
            }
            if (kinds[i] == .box and (planner.scratch.clip_of.items[i] != none or inline_layout.isWhole(tape, i))) {
                const is_block = inline_layout.levelOf(tape, i) == .block;
                if (is_block) try planner.blockContent(i, alpha) else try planner.whole(i, alpha);
                i = ends[i];
                continue;
            }
            try planner.own(i, alpha);
            i += 1;
        }
    }
};

/// Whether text `index` of `tape` is the anchor of a paragraph whose one
/// line box holds nothing that CSS 2.2 §9.4.2 counts: no glyph, which an
/// atomic inline is too, no inline box with a margin, a border or padding,
/// and no forced break, which would make a second line.
fn isEmptyParagraph(tape: *const Tape, index: u32) bool {
    if (tape.texts.items[index].max_lines != Tape.paragraph_lines) return false;
    const paragraphs = tape.paragraphScratch() orelse return false;
    const p = paragraphs.paragraphOfAnchor(index) orelse return false;
    const kept = &paragraphs.kept.items[p];
    if (!kept.is_shaped or kept.shaped.glyphs.items.len != 0 or kept.lines.lines.items.len > 1) return false;
    const boxes = kept.shaped.boxes.items;
    for (boxes[@min(1, boxes.len)..]) |box| {
        if (box.margin_left != 0 or box.margin_right != 0 or !std.meta.eql(box.padding, .{})) return false;
    }
    return true;
}

/// Whether a paragraph of `tape` has a block-level box among its runs, by its
/// last layout.
fn hasLineBlocks(tape: *const Tape) bool {
    const paragraphs = tape.paragraphScratch() orelse return false;
    return paragraphs.has_blocks;
}

/// Whether element `n` of `tape` is a paragraph: a box whose first child is
/// the anchor of a paragraph, as `inline_layout.floatOf` tells one.
pub fn isParagraphBox(tape: *const Tape, n: u32) bool {
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    if (kinds[n] != .box or n + 1 >= nodes.items(.end)[n] or kinds[n + 1] != .text) return false;
    return tape.texts.items[nodes.items(.payload)[n + 1]].max_lines == Tape.paragraph_lines;
}

/// The cells of `tape` that cut what they hold at their boxes, by its last
/// paint.
fn cutCells(tape: *const Tape) []const u32 {
    const scratch = tape.layout_scratch orelse return &.{};
    return if (scratch.tables) |tables| tables.cut.items else &.{};
}

/// Whether a table of `tape` has columns that paint and come after its cells,
/// by its last paint.
fn hasLateColumns(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    return if (scratch.tables) |tables| tables.late.items.len != 0 else false;
}

/// Whether `plan` may write a step of kind `cell` or `borders` for `tape`, by
/// its last paint.
pub fn hasTableSteps(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    const tables = scratch.tables orelse return false;
    return tables.cut.items.len != 0 or tables.borders.items.len != 0;
}

/// Whether paint takes the elements in flow of `tape` in the layers of CSS
/// 2.2 Appendix E, by `plan`: as `isLayeredInFlow` says, or a block reaches
/// over the collapsed borders around it, a line over the cell after its own, a
/// cell cuts what it holds, or a column comes after the cells it lies under.
pub fn isLayered(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    if (scratch.has_tables and isTableLayered(scratch)) return true;
    return isLayeredInFlow(tape);
}

/// `isLayered` for a tape without a list of transforms, which has no table: an
/// element floats, a negative margin pulls a block, or an element or a paragraph
/// reaches out of its box or holds a block. A tape with neither a float nor a
/// block container pays three tests.
pub fn isLayeredInFlow(tape: *const Tape) bool {
    const scratch = tape.layout_scratch orelse return false;
    if (scratch.floats != null and hasFloat(tape)) return true;
    if (!scratch.has_block) return false;
    if (scratch.may_overlap and hasOverlap(tape)) return true;
    return tape.declaredParagraphs().len != 0 and hasWideParagraph(tape);
}

/// The elements of a view that may stand outside one around them, from the first
/// to the last, which a hit test looks at beside the view's targets, since the
/// pointer on what is inside an element is on the element wherever that stands
/// (selectors-4 §9.1): those the view positions, or every element where what is
/// in flow may reach out of its box. It leaves out what a transform moves.
pub const Strays = struct {
    /// Null for every element.
    records: ?[]const Tape.Position,
    next_at: u32 = 0,
    len: u32,

    pub fn init(tape: *const Tape) Strays {
        const records = tape.declaredPositions();
        return if (isLayeredInFlow(tape))
            .{ .records = null, .len = @intCast(tape.nodes.len) }
        else
            .{ .records = records, .len = @intCast(records.len) };
    }

    pub fn next(strays: *Strays) ?u32 {
        if (strays.next_at == strays.len) return null;
        defer strays.next_at += 1;
        return if (strays.records) |records| records[strays.next_at].node else strays.next_at;
    }
};

/// Whether a table of the last layout, whose scratch is `scratch`, paints in
/// layers.
noinline fn isTableLayered(scratch: *const Tape.LayoutScratch) bool {
    const tables = scratch.tables orelse return false;
    return tables.has_covered_borders or tables.has_wide_lines or tables.cut.items.len != 0 or tables.late.items.len != 0;
}

fn hasFloat(tape: *const Tape) bool {
    for (tape.rare_layouts.items) |flexbox| {
        if (flexbox.float != .none) return true;
    }
    return false;
}

/// Whether an element of `tape` reaches out of its box, or a block has a negative
/// margin above or below.
noinline fn hasOverlap(tape: *const Tape) bool {
    if (tape.layout_scratch.?.has_spill) return true;
    for (tape.rare_layouts.items) |*flexbox| {
        if (flexbox.node != 0 and isPulled(tape, flexbox)) return true;
    }
    return false;
}

/// Whether a negative margin pulls the element of `flexbox` over the block
/// above it, or the block below over it.
fn isPulled(tape: *const Tape, flexbox: *const Tape.RareLayout) bool {
    const lengths = lengthsOf(tape, flexbox);
    if (!flexbox.margin.mayOverlap() and lengths.margin.top >= 0 and lengths.margin.bottom >= 0 and !lengths.calculations.margin.isAny()) return false;
    const parent = boxParent(tape, flexbox.node);
    if (!isBlockContainer(tape, parent)) return false;
    const padding = tape.nodes.items(.layout)[parent].padding;
    const width = tape.nodes.items(.rect)[parent].w - padding.left - padding.right;
    const margins = lengths.marginIn(width);
    return usedMargin(flexbox.margin.top, margins.top, width) < 0 or usedMargin(flexbox.margin.bottom, margins.bottom, width) < 0;
}

/// A margin in logical pixels in a containing block `width` wide, where a
/// percent adds `offset`, and `auto` is zero.
fn usedMargin(margin: style.Length, offset: f32, width: f32) f32 {
    return switch (margin) {
        .fixed => |length| length,
        .percent => |fraction| fraction * width + offset,
        .auto, .min_content, .max_content, .fit_content => 0,
    };
}

/// Whether a paragraph of `tape` among blocks shows something past its box:
/// a font taller than its lines, the padding of an inline box, or lines that
/// `text-box-trim` cuts or that its height leaves out. So may the lines around
/// a block among a paragraph's runs, over that block.
noinline fn hasWideParagraph(tape: *const Tape) bool {
    if (hasLineBlocks(tape)) return true;
    const declared = tape.declaredParagraphs();
    const kept = tape.paragraphScratch().?.kept.items;
    for (declared[0..@min(declared.len, kept.len)], kept[0..@min(declared.len, kept.len)]) |paragraph, *found| {
        if (!isWide(tape, paragraph.node, found) or paragraph.node == 0) continue;
        if (isBlockContainer(tape, boxParent(tape, paragraph.node))) return true;
    }
    return false;
}

fn isWide(tape: *const Tape, n: u32, kept: *const inline_layout.Kept) bool {
    if (!kept.lines.trim.isNone()) return true;
    for (kept.shaped.boxes.items) |box| {
        if (box.line_height < box.ascent + box.descent or box.padding.top != 0 or box.padding.bottom != 0) return true;
    }
    const padding = tape.nodes.items(.layout)[n].padding;
    const height = (tape.nodes.items(.rect)[n].h - padding.top - padding.bottom) * kept.shaped.scale;
    // The box is on whole device pixels, and its lines need not be.
    return kept.lines.size.h > height + 1;
}

/// Whether element `n` of `tape` floats: it declares a float, and its
/// parent is a block container, where a float in a flex or a grid container
/// is an item (css-flexbox-1 section 3).
fn isFloating(tape: *const Tape, n: u32) bool {
    if (rareLayoutOf(tape, n).float == .none) return false;
    return isBlockContainer(tape, boxParent(tape, n));
}

/// The elements around an element, from the innermost out, each with
/// whether its clip applies to the element: every one does, but those
/// between an element out of flow and its containing block, which
/// css-overflow-3 §3 leaves out, and for a `fixed` or an `anchored` element,
/// those around it.
pub const Applying = struct {
    scratch: *const Scratch,
    tape: *const Tape,
    parents: []const u32,
    /// The element whose parent comes next.
    at: u32,
    is_done: bool = false,
    /// The element whose clip applies again past an element out of flow,
    /// `none` while every clip applies, or `all` when none does.
    resume_at: u32 = none,

    const all = none - 1;

    pub const Outer = struct {
        node: u32,
        applies: bool,
    };

    pub fn init(scratch: *const Scratch, tape: *const Tape, n: u32) Applying {
        var walk: Applying = .{ .scratch = scratch, .tape = tape, .parents = tape.nodes.items(.parent), .at = n };
        walk.skipFor(n);
        return walk;
    }

    /// Leaves out the clips that do not apply past element `n` when it is
    /// out of flow: those up to its containing block, which a transformed
    /// element may be for a `fixed` element too.
    inline fn skipFor(walk: *Applying, n: u32) void {
        if (walk.resume_at != none) return;
        const record = walk.scratch.recordOf(n) orelse return;
        switch (record.position) {
            .static, .relative, .sticky => {},
            .absolute, .fixed, .anchored => walk.skipOut(n),
        }
    }

    /// `skipFor` for an element out of flow. Out of line, so that a walk asks
    /// each of the others, which are most, without a call.
    noinline fn skipOut(walk: *Applying, n: u32) void {
        const placed = walk.scratch.positionOf(n);
        const container = if (placed == .anchored) null else containerAround(walk.scratch, walk.tape, n, placed);
        walk.resume_at = container orelse all;
    }

    /// The next element around, or null past the root.
    pub fn next(walk: *Applying) ?Outer {
        if (walk.is_done or walk.at == 0) {
            walk.is_done = true;
            return null;
        }
        const n = walk.parents[walk.at];
        walk.at = n;
        if (walk.resume_at == n) walk.resume_at = none;
        const applies = walk.resume_at == none;
        walk.skipFor(n);
        return .{ .node = n, .applies = applies };
    }
};

/// Where `point`, in the coordinates of a view, falls among the rectangles
/// layout gave its tape, as seen by element `n` as the last paint placed
/// it: moved by the scroll of each clip around it that applies to it and by
/// the offset of each sticky element around it or that it is. Null when the
/// clip of one of those leaves the point out. Reads the scratch of the last
/// paint of the tape.
pub fn reach(tape: *const Tape, n: u32, point: Point, scale: f32) ?Point {
    return reachWithin(tape, n, point, scale, none);
}

/// `reach` inside the plane of the element at `outermost`, which draws what
/// it holds in its own coordinates: only the clips from `n` out to the
/// clip of `outermost` itself, and the sticky offsets inside it, move and
/// cut the point, since those around the plane moved and cut it before it
/// came into the plane. With `outermost` of `none`, every one does.
pub fn reachWithin(tape: *const Tape, n: u32, point: Point, scale: f32, outermost: u32) ?Point {
    const scratch = tape.positionScratch().?;
    if (scratch.cuts_pointer and isOutsideCut(tape, n, point, scale, outermost)) return null;
    const clips = tape.clips.items;
    // Most tapes have nothing that moves or cuts an element, for which the walk
    // below looks at every element around this one.
    if (clips.len == 0 and scratch.stickies.items.len == 0 and cutCells(tape).len == 0) return point;
    // What every mover around the element adds, then each clip's rectangle
    // checked in the coordinates of the movers around it alone.
    var walk: Movers = .init(scratch, tape, n, scale, outermost);
    // Nothing moves or cuts most elements.
    var total: Point = (walk.next() orelse return point).by;
    while (walk.next()) |moved| total = .{ .x = total.x + moved.by.x, .y = total.y + moved.by.y };
    var within: Point = .{};
    walk = .init(scratch, tape, n, scale, outermost);
    while (walk.next()) |moved| {
        if (moved.clip) |clip| {
            within = .{ .x = within.x + moved.by.x, .y = within.y + moved.by.y };
            const seen: Point = .{ .x = point.x + total.x - within.x, .y = point.y + total.y - within.y };
            if (!contains(clips[clip].rect, seen) or !clips[clip].isInCurve(tape, seen)) return null;
        } else if (moved.cell) |cell| {
            const seen: Point = .{ .x = point.x + total.x - within.x, .y = point.y + total.y - within.y };
            if (!contains(tape.nodes.items(.rect)[cell], seen)) return null;
        } else {
            within = .{ .x = within.x + moved.by.x, .y = within.y + moved.by.y };
        }
    }
    return .{ .x = point.x + total.x, .y = point.y + total.y };
}

/// Whether `clip` or a clip path cuts away what `reachWithin` finds of
/// element `n` at `point` (css-masking-1 §the-clip-path). Out of line, as few
/// tapes have either.
noinline fn isOutsideCut(tape: *const Tape, n: u32, point: Point, scale: f32, outermost: u32) bool {
    var at = n;
    while (true) : (at = tape.nodes.items(.parent)[at]) {
        if (clipPathOf(tape, at)) |path| {
            // The path of an element with a plane cuts inside the plane.
            if (at == outermost or planeOf(tape, at) == none) {
                const shift = shiftWithin(tape, at, scale, outermost);
                if (!path.figureIn(boxesOf(tape, at)).contains(.{ .x = point.x + shift.x, .y = point.y + shift.y })) return true;
            }
        }
        if (at == 0 or at == outermost) return false;
    }
}

/// How far paint moves element `n` up and to the left of where layout put
/// it, as the last paint placed it: by the scroll of each clip around it
/// that applies to it, less the offset of each sticky element around it
/// or that it is. It is what `reach` adds to a point.
pub fn shiftOf(tape: *const Tape, n: u32, scale: f32) Point {
    return shiftWithin(tape, n, scale, none);
}

/// `shiftOf` inside the plane of the element at `outermost`, by what
/// `reachWithin` moves a point with.
pub fn shiftWithin(tape: *const Tape, n: u32, scale: f32, outermost: u32) Point {
    const scratch = tape.positionScratch().?;
    var total: Point = .{};
    var walk: Movers = .init(scratch, tape, n, scale, outermost);
    while (walk.next()) |moved| total = .{ .x = total.x + moved.by.x, .y = total.y + moved.by.y };
    return total;
}

/// The part of the view that shows element `n`, in the view's coordinates: what
/// is inside the clips and the cells of tables that apply to it, each where the
/// last paint placed it. Null where none cuts it.
pub fn shownPart(tape: *const Tape, n: u32, scale: f32) ?Rect {
    const total = shiftOf(tape, n, scale);
    var shown: ?Rect = null;
    var within: Point = .{};
    var walk: Movers = .init(tape.positionScratch().?, tape, n, scale, none);
    while (walk.next()) |moved| {
        within = .{ .x = within.x + moved.by.x, .y = within.y + moved.by.y };
        const rect = if (moved.clip) |clip| tape.clips.items[clip].rect else tape.nodes.items(.rect)[moved.cell orelse continue];
        const placed: Rect = .{ .x = rect.x + within.x - total.x, .y = rect.y + within.y - total.y, .w = rect.w, .h = rect.h };
        shown = if (shown) |part| scene.intersect(part, placed) else placed;
    }
    return shown;
}

/// The offsets of element `n` and of the sticky elements around it, all
/// together, as the last paint placed them: how far down and to the right
/// of where layout put it the sticky elements move it.
pub fn stickyShift(tape: *const Tape, n: u32, scale: f32) Point {
    const scratch = tape.positionScratch() orelse return .{};
    if (scratch.stickies.items.len == 0 or n >= scratch.index.items.len) return .{};
    const parents = tape.nodes.items(.parent);
    var total: Point = .{};
    var at = n;
    while (true) : (at = parents[at]) {
        const offset = stickyOffset(tape, at, scale);
        total = .{ .x = total.x + offset.x, .y = total.y + offset.y };
        if (at == 0) return total;
    }
}

/// Whether `point` is in `rect`, its right and bottom edges left out, as
/// src/hit.zig tests it.
fn contains(rect: Rect, point: Point) bool {
    return point.x >= rect.x and point.x < rect.x + rect.w and
        point.y >= rect.y and point.y < rect.y + rect.h;
}

/// What moves an element where paint draws it, from the innermost out: the
/// sticky offset of the element itself, then for each element around it,
/// the scroll of its clip where the clip applies, then its sticky offset.
const Movers = struct {
    scratch: *const Scratch,
    tape: *const Tape,
    walk: Applying,
    scale: f32,
    /// The element whose sticky offset comes next, or `none`.
    sticky_at: u32,
    /// The element past whose clip nothing moves, or `none`.
    stop: u32,
    /// The tables of the tape, when a cell of one cuts what it holds.
    tables: ?*const css_table.Scratch,

    const Moved = struct {
        /// What it adds to a point of the window to find the point among
        /// the rectangles of layout.
        by: Point,
        /// The clip that moves it, as an index into the tape's `clips`, or
        /// null for a sticky offset and for `cell`.
        clip: ?u32,
        /// The cell of a table whose box cuts it, which moves nothing.
        cell: ?u32 = null,
    };

    fn init(scratch: *const Scratch, tape: *const Tape, n: u32, scale: f32, stop: u32) Movers {
        return .{ .scratch = scratch, .tape = tape, .walk = .init(scratch, tape, n), .scale = scale, .sticky_at = n, .stop = stop, .tables = if (cutCells(tape).len != 0) tape.layout_scratch.?.tables else null };
    }

    fn next(movers: *Movers) ?Moved {
        while (true) {
            if (movers.sticky_at != none) {
                const n = movers.sticky_at;
                movers.sticky_at = none;
                if (n == movers.stop) return null;
                if (movers.scratch.stickyOf(n)) |index| {
                    const offset = offsetOf(movers.tape, movers.scratch.stickies.items[index], movers.scale);
                    return .{ .by = .{ .x = -offset.x, .y = -offset.y }, .clip = null };
                }
            }
            const outer = movers.walk.next() orelse return null;
            // One that sticks or follows its anchor moves nothing whose
            // containing block it does not hold.
            if (!outer.applies) {
                if (outer.node == movers.stop) return null;
                continue;
            }
            movers.sticky_at = outer.node;
            const clip = movers.tape.clipOf(outer.node) orelse {
                const tables = movers.tables orelse continue;
                if (!tables.isCut(outer.node)) continue;
                return .{ .by = .{}, .clip = null, .cell = outer.node };
            };
            return .{ .by = movers.tape.clips.items[clip].placed(movers.scale), .clip = clip };
        }
    }
};

const testing = std.testing;
const TestWindow = @import("../testing.zig").Window;
const Harness = @import("../testing.zig").Harness;
const TestCore = @import("../Window.zig");
const Ui = @import("../Ui.zig");
const hit = @import("../hit.zig");

const Color = geometry.Color;

const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);
const blue: Color = .rgb(0x0000ff);
const yellow: Color = .rgb(0xffff00);
const gray: Color = .rgb(0x808080);

fn fixed(length: f32) style.Length {
    return .{ .fixed = length };
}

fn sized(w: f32, h: f32, color: Color, extra: style.Box) style.Box {
    var box = extra;
    box.width = .{ .fixed = w };
    box.height = .{ .fixed = h };
    box.background = color;
    return box;
}

fn declare(ui: *Ui, box: style.Box) void {
    ui.close(ui.open(box));
}

/// The window of the tests, 200 wide and 100 high.
const small: TestWindow.Options = .{ .size = .{ .w = 200, .h = 100 } };

/// Checks that the window draws one record of each color, in this order,
/// at these rectangles.
fn expectDrawn(window: anytype, expected: []const struct { Color, Rect }) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(expected.len, records.len);
    for (expected, records) |wanted, record| {
        try testing.expectEqual(wanted[0], record.color);
        try testing.expectEqual(wanted[1], record.rect);
    }
}

const Paragraphs = struct {
    pub const Props = struct {};

    pub fn render(_: *Paragraphs, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        {
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.close(ui.open(.{}));
        }
        {
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.close(ui.open(.{ .padding = .{ .left = 4 } }));
        }
        {
            const p = ui.openParagraph(.{ .width = .fill }, .{});
            defer ui.closeParagraph(p);
            ui.write("words", .{});
        }
    }
};

test "the stacked elements stand in the order that a stable sort gives them, however many there are" {
    const gpa = std.testing.allocator;
    var random_state: std.Random.DefaultPrng = .init(0);
    const random = random_state.random();
    for (0..200) |round| {
        var scratch: Scratch = .{ .gpa = gpa };
        defer scratch.deinit();
        const len = random.uintAtMost(u32, 100);
        try scratch.member.resize(gpa, len + 1);
        @memset(scratch.member.items, none);
        const far: i32 = if (round % 4 == 0) 1000 else random.intRangeAtMost(i32, 0, 9);
        for (1..len + 1) |n| {
            const around = random.uintLessThan(u32, @intCast(n));
            const is_member = around != 0 and scratch.stacked.items[around - 1].is_context and round % 3 != 0;
            scratch.member.items[n] = @intCast(n - 1);
            try scratch.stacked.append(gpa, .{
                .node = @intCast(n),
                .z = random.intRangeAtMost(i32, -far, far),
                .is_context = random.boolean(),
                .position = .absolute,
                .context = if (is_member) around else if (random.uintLessThan(u32, 20) == 0) none else 0,
            });
        }
        try scratch.pending.ensureTotalCapacity(gpa, len);
        try scratch.order.resize(gpa, len);
        for (scratch.order.items, 0..) |*index, i| index.* = @intCast(i);
        const sorted = try gpa.dupe(u32, scratch.order.items);
        defer gpa.free(sorted);
        std.mem.sort(u32, sorted, @as([]const Stacked, scratch.stacked.items), lessStacked);
        if (len == 0 or !placeByLevel(&scratch)) continue;
        try std.testing.expectEqualSlices(u32, sorted, scratch.order.items);
        try std.testing.expectEqual(0, scratch.pending.items.len);
    }
}

test "a paragraph whose line holds only an empty inline box is empty, and one with padding or words is not (CSS 2.2 9.4.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraphs, .{}, small);
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[0];
    const nodes = tape.nodes.slice();
    var found: [3]bool = undefined;
    var count: usize = 0;
    for (0..nodes.len) |n| {
        if (!isParagraphBox(tape, @intCast(n))) continue;
        found[count] = isEmptyParagraph(tape, nodes.items(.payload)[n + 1]);
        count += 1;
    }
    try testing.expectEqual(3, count);
    try testing.expectEqual([3]bool{ true, false, false }, found);
}

const Relative = struct {
    pub const Props = struct {};

    pub fn render(_: *Relative, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(root);
        declare(ui, sized(50, 20, red, .{}));
        declare(ui, sized(50, 20, green, .{ .position = .relative, .inset = &.{ .top = fixed(5), .left = fixed(7) } }));
        declare(ui, sized(50, 20, blue, .{ .position = .relative, .inset = &.{ .bottom = .{ .percent = 0.1 }, .right = fixed(3) } }));
        declare(ui, sized(30, 20, yellow, .{ .position = .relative, .inset = &.{ .left = fixed(4), .right = fixed(50) } }));
    }
};

test "a relative element moves by its insets, and its siblings stay where flow put them (css-position-3 3.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Relative, .{}, small);
    defer window.deinit();
    try window.frame();
    // The one in flow paints first, and the positioned ones after it in
    // declaration order (CSS 2.2 Appendix E, steps 3 to 8). A percent is of
    // the parent's content box, 80 high, `bottom` and `right` move up and
    // to the left, and `left` wins over `right`.
    try expectDrawn(&window, &.{
        .{ red, .{ .x = 10, .y = 10, .w = 50, .h = 20 } },
        .{ green, .{ .x = 67, .y = 15, .w = 50, .h = 20 } },
        .{ blue, .{ .x = 107, .y = 2, .w = 50, .h = 20 } },
        .{ yellow, .{ .x = 164, .y = 10, .w = 30, .h = 20 } },
    });
}

/// An absolute element whose insets and outline follow the body's state:
/// the body points the box at variables of its own, which live only until
/// `open` returns, since the tape keeps a copy.
const Following = struct {
    pub const Props = struct { left: *const f32 };

    pub fn render(_: *Following, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const inset: style.Inset = .{ .top = fixed(5), .left = fixed(props.left.*) };
        const outline: style.Outline = .{ .width = props.left.* / 10, .color = blue };
        declare(ui, sized(20, 10, red, .{ .position = .absolute, .inset = &inset, .outline = &outline }));
    }
};

test "a body that sets an element's insets from its state moves the element in the next frame" {
    var left: f32 = 10;
    var window: TestWindow = try .init(testing.allocator, testing.io, Following, .{ .left = &left }, small);
    defer window.deinit();
    try window.frame();
    const tape = &window.core.views.items(.tape)[0];
    try testing.expectEqual(Rect{ .x = 10, .y = 5, .w = 20, .h = 10 }, tape.nodes.items(.rect)[1]);
    try testing.expectEqual(1, tape.decors.items[0].effect.outline.?.width);
    left = 40;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(Rect{ .x = 40, .y = 5, .w = 20, .h = 10 }, tape.nodes.items(.rect)[1]);
    try testing.expectEqual(4, tape.decors.items[0].effect.outline.?.width);
}

const OutOfFlow = struct {
    pub const Props = struct {};

    pub fn render(_: *OutOfFlow, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const column = ui.open(.{ .background = gray });
        defer ui.close(column);
        declare(ui, sized(50, 20, red, .{}));
        declare(ui, sized(100, 100, green, .{ .position = .absolute }));
        declare(ui, sized(50, 20, blue, .{}));
    }
};

test "an absolute element is out of flow: its parent lays out as though it were not there (css-position-3 3.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, OutOfFlow, .{}, small);
    defer window.deinit();
    try window.frame();
    // The column fits the two in flow, and the absolute element keeps its
    // static position at the start of the column, over everything in flow.
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 50, .h = 40 } },
        .{ red, .{ .w = 50, .h = 20 } },
        .{ blue, .{ .y = 20, .w = 50, .h = 20 } },
        .{ green, .{ .w = 100, .h = 100 } },
    });
}

/// A paragraph that holds an absolute element and then an atomic inline,
/// or the atomic inline alone.
const OutInParagraph = struct {
    pub const Props = struct { has_out: bool = true };

    pub fn render(_: *OutInParagraph, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .position = .relative });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 120 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("ab", .{});
        if (props.has_out) declare(ui, sized(10, 10, red, .{ .position = .absolute, .inset = &.{ .top = fixed(0), .right = fixed(0) } }));
        declare(ui, sized(20, 20, blue, .{ .display = .inline_block }));
    }
};

test "an absolute element inside a paragraph leaves the elements after it where the paragraph's lines put them (css-position-3 3.2)" {
    var alone: TestWindow = try .init(testing.allocator, testing.io, OutInParagraph, .{ .has_out = false }, small);
    defer alone.deinit();
    try alone.frame();
    var window: TestWindow = try .init(testing.allocator, testing.io, OutInParagraph, .{}, small);
    defer window.deinit();
    try window.frame();
    // The atomic inline stands after "ab" at its size, as it stands with
    // no absolute element, which its insets put at the root's top right.
    const rects = window.core.views.items(.tape)[TestCore.root].nodes.items(.rect);
    const atomic = alone.core.views.items(.tape)[TestCore.root].nodes.items(.rect)[4];
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 20 }, atomic);
    try testing.expectEqual(atomic, rects[5]);
    try testing.expectEqual(Rect{ .x = 190, .y = 0, .w = 10, .h = 10 }, rects[4]);
}

/// A paragraph that holds a paragraph that is an inline-block, which holds
/// an absolute inline-block and a run.
const AtomicOutInParagraph = struct {
    pub const Props = struct {};

    pub fn render(_: *AtomicOutInParagraph, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 120 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("ab", .{});
        const inner = ui.openParagraph(.{ .display = .inline_block }, .{});
        defer ui.closeParagraph(inner);
        declare(ui, sized(10, 10, red, .{ .display = .inline_block, .position = .absolute, .inset = &.{ .top = fixed(30), .left = fixed(0) } }));
        ui.write("cd", .{});
    }
};

test "an absolute inline-block inside a paragraph is sized as the paragraph's lines hold it, and placed by its insets (css-position-3 3.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, AtomicOutInParagraph, .{}, small);
    defer window.deinit();
    try window.frame();
    const rects = window.core.views.items(.tape)[TestCore.root].nodes.items(.rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 30, .w = 10, .h = 10 }, rects[6]);
}

/// A paragraph whose atomic inline holds an absolute element and then a
/// block.
const OutInAtomic = struct {
    pub const Props = struct {};

    pub fn render(_: *OutInAtomic, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 120 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("ab", .{});
        const atomic = ui.open(.{ .display = .inline_block, .position = .relative });
        defer ui.close(atomic);
        declare(ui, sized(10, 10, red, .{ .position = .absolute, .inset = &.{ .top = fixed(30), .left = fixed(0) } }));
        declare(ui, sized(20, 20, blue, .{ .display = .block }));
    }
};

test "an absolute element inside an atomic inline in a paragraph takes no room in it (CSS 2.2 9.6)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, OutInAtomic, .{}, small);
    defer window.deinit();
    try window.frame();
    // The atomic inline fits the block alone, which stands at its top, and
    // the absolute element stands 30 below the atomic inline's top.
    const rects = window.core.views.items(.tape)[TestCore.root].nodes.items(.rect);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 20 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 20 }, rects[6]);
    try testing.expectEqual(Rect{ .x = 16, .y = 30, .w = 10, .h = 10 }, rects[5]);
}

const Contained = struct {
    pub const Props = struct {};

    pub fn render(_: *Contained, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const outer = ui.open(sized(200, 100, gray, .{
            .position = .relative,
            .margin = .{ .left = fixed(20), .top = fixed(10) },
            .border = .{ .widths = .all(5) },
            .padding = .all(10),
        }));
        defer ui.close(outer);
        const wrapper = ui.open(.{ .padding = .all(7) });
        defer ui.close(wrapper);
        declare(ui, sized(30, 30, red, .{ .position = .absolute, .inset = &.{ .top = fixed(0), .left = fixed(0) } }));
        declare(ui, sized(30, 30, green, .{ .position = .absolute, .inset = &.{ .bottom = fixed(0), .right = fixed(0) } }));
        declare(ui, sized(20, 20, blue, .{ .position = .absolute, .inset = &.{ .left = .{ .percent = 0.5 }, .top = .{ .percent = 0.2 } } }));
    }
};

test "an absolute element is placed in the padding box of the nearest positioned element around it (css-position-3 2.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Contained, .{}, small);
    defer window.deinit();
    try window.frame();
    // The positioned box's border box runs from 20 to 220 across and from
    // 10 to 110 down, so its padding box from 25 to 215 and from 15 to 105.
    // The wrapper between them is not positioned and places nothing. A
    // percent is of the padding box: half of 190 and a fifth of 90.
    try expectDrawn(&window, &.{
        .{ gray, .{ .x = 20, .y = 10, .w = 200, .h = 100 } },
        .{ red, .{ .x = 25, .y = 15, .w = 30, .h = 30 } },
        .{ green, .{ .x = 185, .y = 75, .w = 30, .h = 30 } },
        .{ blue, .{ .x = 120, .y = 33, .w = 20, .h = 20 } },
    });
}

const Stretched = struct {
    pub const Props = struct {};

    pub fn render(_: *Stretched, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        declare(ui, .{ .position = .absolute, .inset = &.{ .left = fixed(10), .right = fixed(30), .top = fixed(5) }, .height = .{ .fixed = 10 }, .background = red });
        declare(ui, sized(60, 40, green, .{ .position = .absolute, .inset = &.zero, .margin = .auto }));
        const fitted = ui.open(.{ .position = .absolute, .inset = &.{ .right = fixed(0), .bottom = fixed(0) }, .padding = .all(5), .background = blue });
        defer ui.close(fitted);
        declare(ui, sized(25, 15, yellow, .{}));
    }
};

test "insets on both sides stretch an auto size, auto margins center a sized box, and an auto size beside an auto inset fits its content (CSS 2.2 10.3.7, 10.6.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Stretched, .{}, small);
    defer window.deinit();
    try window.frame();
    // No element around them is positioned, so the window of 200 by 100 is
    // their containing block.
    try expectDrawn(&window, &.{
        .{ red, .{ .x = 10, .y = 5, .w = 160, .h = 10 } },
        .{ green, .{ .x = 70, .y = 30, .w = 60, .h = 40 } },
        .{ blue, .{ .x = 165, .y = 75, .w = 35, .h = 25 } },
        .{ yellow, .{ .x = 170, .y = 80, .w = 25, .h = 15 } },
    });
}

const Reversed = struct {
    pub const Props = struct {};

    pub fn render(_: *Reversed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const holder = ui.open(sized(100, 60, gray, .{ .display = .block, .position = .relative }));
        defer ui.close(holder);
        ui.styleDirection(.right_to_left);
        {
            const p = ui.openParagraph(.{ .width = .fill, .height = .{ .fixed = 5 } }, .{});
            defer ui.closeParagraph(p);
        }
        declare(ui, sized(20, 10, red, .{ .position = .absolute }));
        declare(ui, sized(20, 10, green, .{ .position = .absolute, .inset = &.{ .left = fixed(10), .right = fixed(30), .top = fixed(20) } }));
        declare(ui, sized(150, 10, yellow, .{ .position = .absolute, .inset = &.{ .left = fixed(0), .right = fixed(0), .top = fixed(40) }, .margin = .{ .left = .auto, .right = .auto } }));
        declare(ui, sized(30, 10, blue, .{ .position = .relative, .inset = &.{ .left = fixed(5), .right = fixed(15) } }));
    }
};

test "in a block that reads from right to left, positioned boxes start at the right and its right insets hold (CSS 2.2 10.3.7, 9.4.3)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Reversed, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 100, .h = 60 } },
        // Its static position is the right edge.
        .{ red, .{ .x = 80, .y = 5, .w = 20, .h = 10 } },
        // Over-constrained, so `left` gives way.
        .{ green, .{ .x = 50, .y = 20, .w = 20, .h = 10 } },
        // Two `auto` margins are never negative, and the left one gives way.
        .{ yellow, .{ .x = -50, .y = 40, .w = 150, .h = 10 } },
        // In flow it stands at the right, 15 from which its inset moves it.
        .{ blue, .{ .x = 55, .y = 5, .w = 30, .h = 10 } },
    });
}

const Overconstrained = struct {
    pub const Props = struct {};

    pub fn render(_: *Overconstrained, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const holder = ui.open(sized(100, 20, gray, .{ .position = .relative }));
        defer ui.close(holder);
        {
            const tall = ui.open(.{ .position = .absolute, .inset = &.{ .left = fixed(0), .top = fixed(0) }, .background = red });
            defer ui.close(tall);
            declare(ui, sized(10, 50, green, .{}));
        }
        declare(ui, sized(120, 10, blue, .{ .position = .absolute, .inset = &.{ .left = fixed(0), .right = fixed(0), .top = fixed(0) }, .margin = .{ .left = .auto } }));
        declare(ui, .{ .height = .{ .fixed = 10 }, .max_width = .{ .fixed = 40 }, .background = yellow, .position = .absolute, .inset = &.{ .left = fixed(0), .right = fixed(0), .top = fixed(10) }, .margin = .{ .left = .auto, .right = .auto } });
        {
            const table = ui.open(.{ .display = .table, .background = gray, .position = .absolute, .inset = &.{ .left = fixed(0), .right = fixed(0), .top = fixed(0) }, .margin = .{ .left = .auto, .right = .auto } });
            defer ui.close(table);
            const cell = ui.open(.{ .display = .table_cell });
            defer ui.close(cell);
            declare(ui, sized(30, 10, red, .{}));
        }
    }
};

test "an absolute box keeps its content's height past its containing block, and its auto margins take what a width leaves (CSS 2.2 10.3.7, 10.6.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Overconstrained, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 100, .h = 20 } },
        .{ red, .{ .w = 10, .h = 50 } },
        .{ green, .{ .w = 10, .h = 50 } },
        // A lone `auto` margin may be negative.
        .{ blue, .{ .x = -20, .w = 120, .h = 10 } },
        // A maximum cut the width, which the margins then center.
        .{ yellow, .{ .x = 30, .y = 10, .w = 40, .h = 10 } },
        // A table fits its columns between its insets.
        .{ gray, .{ .x = 35, .w = 30, .h = 10 } },
        .{ red, .{ .x = 35, .w = 30, .h = 10 } },
    });
}

const BetweenRows = struct {
    pub const Props = struct { is_reversed: bool };

    pub fn render(_: *BetweenRows, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .align_main = if (props.is_reversed) .end else .start });
        defer ui.close(root);
        if (props.is_reversed) ui.styleDirection(.right_to_left);
        const table = ui.open(.{ .display = .table, .position = .relative, .background = gray, .border_spacing = .{ .horizontal = 3, .vertical = 5 } });
        defer ui.close(table);
        row(ui);
        declare(ui, sized(4, 4, red, .{ .position = .absolute }));
        row(ui);
    }

    fn row(ui: *Ui) void {
        const cells = ui.open(.{ .display = .table_row });
        defer ui.close(cells);
        declare(ui, sized(20, 10, green, .{ .display = .table_cell }));
        declare(ui, sized(4, 4, blue, .{ .position = .absolute }));
        declare(ui, sized(20, 10, yellow, .{ .display = .table_cell }));
    }
};

test "a box out of flow in a table stands where its own row or cell would start (CSS 2.2 10.3.7, 17.2.1)" {
    for ([_]bool{ false, true }, [_][5]f32{ .{ 0, 3, 26, 26, 3 }, .{ 0, 26, 3, 19, 42 } }) |is_reversed, lefts| {
        var window: TestWindow = try .init(testing.allocator, testing.io, BetweenRows, .{ .is_reversed = is_reversed }, .{ .size = .{ .w = 49, .h = 40 } });
        defer window.deinit();
        try window.frame();
        const table, const first, const second, const in_row, const under_row = lefts;
        try expectDrawn(&window, &.{
            .{ gray, .{ .x = table, .w = 49, .h = 35 } },
            .{ green, .{ .x = first, .y = 5, .w = 20, .h = 10 } },
            .{ yellow, .{ .x = second, .y = 5, .w = 20, .h = 10 } },
            .{ green, .{ .x = first, .y = 20, .w = 20, .h = 10 } },
            .{ yellow, .{ .x = second, .y = 20, .w = 20, .h = 10 } },
            .{ blue, .{ .x = in_row, .y = 5, .w = 4, .h = 4 } },
            .{ red, .{ .x = under_row, .y = 20, .w = 4, .h = 4 } },
            .{ blue, .{ .x = in_row, .y = 20, .w = 4, .h = 4 } },
        });
    }
}

const Shared = struct {
    pub const Props = struct {};

    pub fn render(_: *Shared, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const holder = ui.open(sized(100, 60, gray, .{ .position = .relative }));
        defer ui.close(holder);
        const inset: style.Inset = .{ .left = .{ .percent = 0.2 }, .right = fixed(0), .top = .{ .percent = 0.5 }, .bottom = fixed(0) };
        declare(ui, .{ .background = red, .position = .absolute, .inset = &inset, .margin = .{ .right = .{ .percent = 0.25 }, .bottom = .{ .percent = 0.1 } } });
        declare(ui, .{ .background = green, .position = .absolute, .inset = &inset, .max_width = .{ .percent = 0.5 }, .max_height = .{ .percent = 0.25 } });
        declare(ui, .{ .background = blue, .position = .absolute, .inset = &.{ .left = fixed(20), .right = fixed(20), .top = fixed(20), .bottom = fixed(20) }, .min_width = .{ .percent = 0.7 }, .min_height = .{ .percent = 0.5 } });
    }
};

test "a percent margin and a percent limit of an absolute box are of its containing block, not of what its insets leave (CSS 2.2 10.1, 10.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Shared, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 100, .h = 60 } },
        // It leaves 25 of the 80 and 10 of the 30 between its insets.
        .{ red, .{ .x = 20, .y = 30, .w = 55, .h = 20 } },
        .{ green, .{ .x = 20, .y = 30, .w = 50, .h = 15 } },
        .{ blue, .{ .x = 20, .y = 20, .w = 70, .h = 30 } },
    });
}

const PercentTop = struct {
    pub const Props = struct {};

    pub fn render(_: *PercentTop, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill });
        defer ui.close(root);
        for ([_]style.Sizing{ .auto, .{ .fixed = 40 } }) |height| {
            const holder = ui.open(.{ .display = .block, .width = .{ .fixed = 50 }, .background = gray });
            defer ui.close(holder);
            const inner = ui.open(.{ .display = .block, .height = height });
            defer ui.close(inner);
            declare(ui, sized(10, 20, red, .{ .position = .relative, .inset = &.{ .top = .{ .percent = 0.5 } } }));
        }
    }
};

test "a percent of a height that comes from the content moves a relative box nowhere (CSS 2.2 9.3.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, PercentTop, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 50, .h = 20 } },
        .{ gray, .{ .y = 20, .w = 50, .h = 40 } },
        .{ red, .{ .w = 10, .h = 20 } },
        .{ red, .{ .y = 40, .w = 10, .h = 20 } },
    });
}

const Shrunk = struct {
    pub const Props = struct {};

    pub fn render(_: *Shrunk, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const holder = ui.open(sized(100, 60, gray, .{ .position = .relative }));
        defer ui.close(holder);
        {
            const fitted = ui.open(.{ .position = .absolute, .inset = &.{ .left = fixed(60), .top = fixed(0) }, .padding = .all(5), .background = blue });
            defer ui.close(fitted);
            declare(ui, sized(70, 10, yellow, .{}));
        }
        declare(ui, .{ .position = .absolute, .inset = &.{ .left = fixed(70), .top = fixed(40) }, .padding = .symmetric(30, 5), .background = red });
    }
};

test "a width that shrinks to fit is never narrower than the content's least width (CSS 2.2 10.3.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Shrunk, .{}, small);
    defer window.deinit();
    try window.frame();
    // The insets leave 40 and 30 of the holder's 100, and the content's
    // least widths are 80 and the padding's 60, so both boxes run past the
    // holder: min(max(least, room), content).
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 100, .h = 60 } },
        .{ blue, .{ .x = 60, .w = 80, .h = 20 } },
        .{ yellow, .{ .x = 65, .y = 5, .w = 70, .h = 10 } },
        .{ red, .{ .x = 70, .y = 40, .w = 60, .h = 10 } },
    });
}

/// Boxes that fit their content, each absolute and 20 out of the left of a
/// holder 60 wide: a row of two items that wraps, one of three, and a plain
/// box whose content of 70 may shrink.
const Hanging = struct {
    pub const Props = struct {};

    pub fn render(_: *Hanging, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .{ .left = 20 } });
        defer ui.close(root);
        for ([_]usize{ 2, 3 }) |count| {
            const holder = ui.open(sized(60, 20, gray, .{ .position = .relative }));
            defer ui.close(holder);
            const hanging = ui.open(.{ .direction = .row, .wrap = .wrap, .position = .absolute, .inset = &.{ .left = fixed(-20), .top = fixed(0) } });
            defer ui.close(hanging);
            for (0..count) |_| declare(ui, sized(35, 5, blue, .{}));
        }
        const holder = ui.open(sized(60, 20, gray, .{ .position = .relative }));
        defer ui.close(holder);
        const plain = ui.open(.{ .position = .absolute, .inset = &.{ .left = fixed(-20), .top = fixed(0) }, .background = green });
        defer ui.close(plain);
        const share = ui.open(.{ .width = .{ .percent = 1 } });
        defer ui.close(share);
        declare(ui, sized(70, 5, blue, .{}));
    }
};

test "a box that stands out to the left of its containing block has that much more room (CSS 2.2 10.3.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Hanging, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ gray, .{ .x = 20, .w = 60, .h = 20 } },
        .{ blue, .{ .w = 35, .h = 5 } },
        .{ blue, .{ .x = 35, .w = 35, .h = 5 } },
        .{ gray, .{ .x = 20, .y = 20, .w = 60, .h = 20 } },
        .{ blue, .{ .y = 20, .w = 35, .h = 5 } },
        .{ blue, .{ .x = 35, .y = 20, .w = 35, .h = 5 } },
        .{ blue, .{ .y = 25, .w = 35, .h = 5 } },
        .{ gray, .{ .x = 20, .y = 40, .w = 60, .h = 20 } },
        .{ green, .{ .y = 40, .w = 70, .h = 5 } },
        .{ blue, .{ .y = 40, .w = 70, .h = 5 } },
    });
}

const Static = struct {
    pub const Props = struct {};

    pub fn render(_: *Static, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const blocks = ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .padding = .all(10), .background = gray });
            defer ui.close(blocks);
            declare(ui, .{ .height = .{ .fixed = 20 }, .margin = .{ .bottom = fixed(5) }, .background = red });
            declare(ui, sized(30, 30, green, .{ .position = .absolute }));
            declare(ui, .{ .height = .{ .fixed = 10 }, .background = blue });
        }
        const centered = ui.open(.{ .direction = .row, .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .align_main = .center, .align_cross = .center, .background = yellow });
        defer ui.close(centered);
        declare(ui, sized(20, 10, red, .{ .position = .absolute }));
    }
};

test "an absolute element with auto insets keeps its static position, in block flow and in a flex container (CSS 2.2 10.3.7, css-flexbox-1 4.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Static, .{}, small);
    defer window.deinit();
    try window.frame();
    // In block flow it stands under the last block before it and its
    // margin, and the block after it stands where it would without it. In
    // a flex container it is placed as the container's only item would be.
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 100, .h = 55 } },
        .{ red, .{ .x = 10, .y = 10, .w = 80, .h = 20 } },
        .{ blue, .{ .x = 10, .y = 35, .w = 80, .h = 10 } },
        .{ yellow, .{ .x = 100, .w = 100, .h = 50 } },
        .{ green, .{ .x = 10, .y = 35, .w = 30, .h = 30 } },
        .{ red, .{ .x = 140, .y = 20, .w = 20, .h = 10 } },
    });
}

const Aligned = struct {
    pub const Props = struct {};

    pub fn render(_: *Aligned, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .{ .fixed = 100 } });
        defer ui.close(root);
        const out = sized(20, 10, red, .{ .position = .absolute });
        {
            const alone = ui.open(.{ .display = .block, .height = .{ .fixed = 50 }, .align_content = .end_auto });
            defer ui.close(alone);
            declare(ui, out);
        }
        const around = ui.open(.{ .display = .block, .height = .{ .fixed = 50 }, .align_content = .center_auto });
        defer ui.close(around);
        declare(ui, out);
        declare(ui, sized(40, 10, blue, .{ .margin = .{ .top = .{ .fixed = 4 }, .bottom = .{ .fixed = 6 } } }));
        declare(ui, sized(20, 10, green, .{ .position = .absolute }));
    }
};

test "a box out of flow stands with the content that align-content moves (css-align-3 5.1.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Aligned, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ blue, .{ .y = 69, .w = 40, .h = 10 } },
        .{ red, .{ .y = 50, .w = 20, .h = 10 } },
        .{ red, .{ .y = 65, .w = 20, .h = 10 } },
        .{ green, .{ .y = 85, .w = 20, .h = 10 } },
    });
}

const InInlineBlock = struct {
    pub const Props = struct {};

    pub fn render(_: *InInlineBlock, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 100 } }, .{});
        defer ui.closeParagraph(p);
        const block = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .lengths = &.{ .padding = .{ .left = 0.1, .top = 0.2 } }, .background = blue });
        defer ui.close(block);
        declare(ui, sized(20, 10, red, .{ .position = .absolute }));
    }
};

test "a box out of flow stands inside the padding of an inline block, a share of the paragraph's width (CSS 2.2 8.4, 10.3.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, InInlineBlock, .{}, small);
    defer window.deinit();
    for (0..2) |_| {
        try window.frame();
        try expectDrawn(&window, &.{
            .{ blue, .{ .w = 60, .h = 40 } },
            .{ red, .{ .x = 10, .y = 20, .w = 20, .h = 10 } },
        });
        window.invalidate();
    }
}

/// Block containers side by side whose absolute red boxes have auto insets:
/// after a block and an empty one whose margins collapse, after a block whose
/// last child's margin comes out of it, first in a block whose margins come
/// out of it, and beside a float, one at block level and one at inline level.
const StaticInFlow = struct {
    pub const Props = struct {};

    pub fn render(_: *StaticInFlow, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        const column: style.Box = .{ .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 100 } };
        {
            const blocks = ui.open(column);
            defer ui.close(blocks);
            declare(ui, sized(40, 10, blue, .{ .display = .block, .margin = .{ .bottom = fixed(5) } }));
            declare(ui, .{ .display = .block, .margin = .{ .top = fixed(8), .bottom = fixed(12) } });
            declare(ui, sized(10, 10, red, .{ .position = .absolute }));
        }
        {
            const blocks = ui.open(column);
            defer ui.close(blocks);
            {
                const holder = ui.open(.{ .display = .block });
                defer ui.close(holder);
                declare(ui, sized(40, 10, blue, .{ .display = .block, .margin = .{ .bottom = fixed(20) } }));
            }
            declare(ui, sized(10, 10, red, .{ .position = .absolute }));
        }
        {
            const blocks = ui.open(column);
            defer ui.close(blocks);
            const holder = ui.open(.{ .display = .block });
            defer ui.close(holder);
            declare(ui, .{ .display = .block, .margin = .{ .top = fixed(30) } });
            declare(ui, sized(10, 10, red, .{ .position = .absolute }));
            declare(ui, sized(40, 10, blue, .{ .display = .block }));
        }
        const blocks = ui.open(column);
        defer ui.close(blocks);
        declare(ui, sized(15, 50, blue, .{ .float = .left }));
        declare(ui, sized(10, 10, red, .{ .position = .absolute }));
        declare(ui, sized(10, 10, green, .{ .display = .inline_block, .position = .absolute }));
    }
};

test "a static position is under the margins that collapse before it, past no float, and beside one for a box at inline level (CSS 2.2 8.3.1, 9.5, 10.3.7, 10.6.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, StaticInFlow, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ blue, .{ .w = 40, .h = 10 } },
        .{ blue, .{ .x = 40, .w = 40, .h = 10 } },
        .{ blue, .{ .x = 80, .y = 30, .w = 40, .h = 10 } },
        .{ blue, .{ .x = 120, .w = 15, .h = 50 } },
        .{ red, .{ .y = 22, .w = 10, .h = 10 } },
        .{ red, .{ .x = 40, .y = 30, .w = 10, .h = 10 } },
        .{ red, .{ .x = 80, .y = 30, .w = 10, .h = 10 } },
        .{ red, .{ .x = 120, .w = 10, .h = 10 } },
        .{ green, .{ .x = 135, .w = 10, .h = 10 } },
    });
}

/// Block containers side by side, each with a block that holds a child 10
/// high over a margin of 20 and a red absolute box after it: a block cut by
/// a length, one by a percent, one that a minimum raises, one that fits.
const StaticAfterLimit = struct {
    pub const Props = struct {};

    pub fn render(_: *StaticAfterLimit, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        for ([_]style.Box{
            .{ .display = .block, .max_height = fixed(6) },
            .{ .display = .block, .max_height = .{ .percent = 0.08 } },
            .{ .display = .block, .min_height = fixed(15) },
            .{ .display = .block, .max_height = fixed(50) },
        }) |held| {
            const blocks = ui.open(.{ .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 100 } });
            defer ui.close(blocks);
            {
                const holder = ui.open(held);
                defer ui.close(holder);
                declare(ui, sized(40, 10, blue, .{ .display = .block, .margin = .{ .bottom = fixed(20) } }));
            }
            declare(ui, sized(10, 10, red, .{ .position = .absolute }));
        }
    }
};

test "a static position is under no margin that a limit keeps inside the box before it (CSS 2.2 8.3.1, 10.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, StaticAfterLimit, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ blue, .{ .w = 40, .h = 10 } },
        .{ blue, .{ .x = 40, .w = 40, .h = 10 } },
        .{ blue, .{ .x = 80, .w = 40, .h = 10 } },
        .{ blue, .{ .x = 120, .w = 40, .h = 10 } },
        .{ red, .{ .y = 6, .w = 10, .h = 10 } },
        .{ red, .{ .x = 40, .y = 8, .w = 10, .h = 10 } },
        .{ red, .{ .x = 80, .y = 15, .w = 10, .h = 10 } },
        .{ red, .{ .x = 120, .y = 30, .w = 10, .h = 10 } },
    });
}

/// An absolute box between device pixels with nothing inside, one that holds a box
/// in flow, and one placed from its right and bottom edges that holds a box out
/// of flow.
const BetweenPixels = struct {
    pub const Props = struct {};

    pub fn render(_: *BetweenPixels, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const place: style.Inset = .{ .left = fixed(4.5), .top = fixed(4.25) };
        const size: style.Box = .{ .position = .absolute, .width = .{ .fixed = 33.5 }, .height = .{ .fixed = 40.25 } };
        var box = size;
        box.inset = &place;
        box.id = .named("bare");
        declare(ui, box);
        box.id = .named("holder");
        {
            const holder = ui.open(box);
            defer ui.close(holder);
            declare(ui, .{ .id = .named("held"), .width = .{ .fixed = 10.5 }, .height = .{ .fixed = 10.5 } });
        }
        box = size;
        box.inset = &.{ .right = fixed(4.75), .bottom = fixed(4.5) };
        box.id = .named("last");
        const last = ui.open(box);
        defer ui.close(last);
        declare(ui, .{ .id = .named("nested"), .position = .absolute, .inset = &.{ .right = fixed(5.25), .top = fixed(5.5) }, .width = .{ .fixed = 10.5 }, .height = .{ .fixed = 10.5 } });
    }
};

test "each edge of a box out of flow goes to the device pixel nearest it, and so do those of what it holds" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(BetweenPixels, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    inline for ([_]struct { []const u8, Rect }{
        .{ "bare", .{ .x = 5, .y = 4, .w = 33, .h = 41 } },
        .{ "holder", .{ .x = 5, .y = 4, .w = 33, .h = 41 } },
        // From 4.5 to 15 across and from 4.25 to 14.75 down.
        .{ "held", .{ .x = 5, .y = 4, .w = 10, .h = 11 } },
        // From 61.75 to 95.25 across and from 55.25 to 95.5 down.
        .{ "last", .{ .x = 62, .y = 55, .w = 33, .h = 41 } },
        // From 79.5 to 90 across and from 60.75 to 71.25 down.
        .{ "nested", .{ .x = 80, .y = 61, .w = 10, .h = 10 } },
    }) |expected| {
        const name, const rect = expected;
        try testing.expectEqual(rect, (try driver.find(.{ .id = .named(name) })).rect);
    }
}

/// Four texts that insets move by a quarter of a pixel, the first by two
/// pixels more: one alone in its box, one that is a paragraph, and one in a
/// paragraph in an inline block, after which the last is moved twice.
const RelativeText = struct {
    pub const Props = struct {};

    pub fn render(_: *RelativeText, ui: *Ui, _: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        ui.styleText(.{ .size = 15.5 });
        const quarter: style.Box = .{ .position = .relative, .inset = &.{ .left = fixed(0.25) } };
        {
            const box = ui.open(.{ .position = .relative, .inset = &.{ .left = fixed(2.25) } });
            defer ui.close(box);
            ui.write("ab", .{});
        }
        {
            const p = ui.openParagraph(quarter, .{});
            defer ui.closeParagraph(p);
            ui.write("ab", .{});
        }
        {
            const p = ui.openParagraph(.{}, .{});
            defer ui.closeParagraph(p);
            var block = quarter;
            block.display = .inline_block;
            const inner = ui.openParagraph(block, .{});
            defer ui.closeParagraph(inner);
            ui.write("ab", .{});
        }
        const outer = ui.open(quarter);
        defer ui.close(outer);
        const inner = ui.openParagraph(quarter, .{});
        defer ui.closeParagraph(inner);
        ui.write("abcd", .{});
    }
};

test "the text of a relative box starts where its insets put it, between two device pixels, in each layout (CSS 2.2 9.4.3)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, RelativeText, .{}, small);
    defer window.deinit();
    for (0..4) |_| {
        window.invalidate();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var starts: [10]f32 = undefined;
        var count: usize = 0;
        for (records) |record| {
            if (record.kind != .glyph) continue;
            starts[count] = record.rect.x;
            count += 1;
        }
        // A letter is 7.75 wide, so from a whole pixel the second pens would
        // stand at 9.75 and 7.75, and the third of the last at 15.5.
        try testing.expectEqual([10]f32{ 2, 10, 0, 8, 0, 8, 0, 8, 16, 23 }, starts);
    }
}

/// A paragraph 80 wide whose green span breaks across two lines, moves by
/// insets that follow the body's state, and holds an absolute box with auto
/// insets.
const RelativeSpan = struct {
    pub const Props = struct { top: *const f32 };

    pub fn render(_: *RelativeSpan, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 80 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("ab ", .{});
        {
            const span = ui.open(.{
                .id = .named("span"),
                .display = .@"inline",
                .position = .relative,
                .inset = &.{ .top = fixed(props.top.*), .left = fixed(props.top.* * 2) },
                .background = yellow,
                .clickable = true,
            });
            defer ui.close(span);
            {
                const lined = ui.open(.{ .display = .@"inline" });
                defer ui.close(lined);
                ui.styleText(.{ .size = 16, .color = green });
                ui.decorateText(.{ .line = .{ .underline = true } });
                ui.write("cd ef gh", .{});
            }
            declare(ui, sized(4, 4, red, .{ .display = .@"inline", .position = .absolute }));
        }
        ui.write(" ij", .{});
    }
};

test "a relative inline box moves its text, its lines and the static positions inside it with its background, and takes the pointer there (CSS 2.2 9.4.3)" {
    var top: f32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, RelativeSpan, .{ .top = &top }, small);
    defer window.deinit();
    try window.frame();
    const still = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(still);
    top = 5;
    window.invalidate();
    try window.frame();
    const moved = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(moved);
    try testing.expectEqual(still.len, moved.len);
    var count: u32 = 0;
    for (still, moved) |before, after| {
        if (std.meta.eql(before.color, yellow)) {
            try testing.expect(null == hit.find(&window.core, .{ .x = before.rect.x + 1, .y = before.rect.y + 1 }, .{ .clickable = true }));
            try testing.expect(null != hit.find(&window.core, .{ .x = after.rect.x + 1, .y = after.rect.y + after.rect.h - 1 }, .{ .clickable = true }));
        }
        const is_inside = std.meta.eql(before.color, green) or std.meta.eql(before.color, yellow) or std.meta.eql(before.color, red);
        count += @intFromBool(is_inside);
        const by: Point = if (is_inside) .{ .x = 10, .y = 5 } else .{};
        try testing.expectEqual(Rect{ .x = before.rect.x + by.x, .y = before.rect.y + by.y, .w = before.rect.w, .h = before.rect.h }, after.rect);
    }
    // Six letters, two pieces of the background, two of the underline, and
    // the absolute box.
    try testing.expectEqual(11, count);
}

/// A letter in a relative inline box, inside `depth` absolute boxes.
const SpanOutOfFlow = struct {
    pub const Props = struct { depth: u32 };

    pub fn render(_: *SpanOutOfFlow, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        declareIn(ui, props.depth);
    }

    fn declareIn(ui: *Ui, depth: u32) void {
        if (depth != 0) {
            const box = ui.open(.{ .position = .absolute, .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 } });
            defer ui.close(box);
            return declareIn(ui, depth - 1);
        }
        const p = ui.openParagraph(.{ .width = .{ .fixed = 60 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        const span = ui.open(.{ .display = .@"inline", .position = .relative, .inset = &.{ .top = fixed(3), .left = fixed(5) }, .background = yellow });
        defer ui.close(span);
        ui.write("a", .{});
    }
};

test "the text of a relative inline box moves once however many boxes out of flow are around it (CSS 2.2 9.4.3)" {
    var flowing: TestWindow = try .init(testing.allocator, testing.io, SpanOutOfFlow, .{ .depth = 0 }, small);
    defer flowing.deinit();
    try flowing.frame();
    const expected = try flowing.renderer.records(testing.allocator);
    defer testing.allocator.free(expected);
    try testing.expectEqual(2, expected.len);
    for ([_]u32{ 1, 3 }) |depth| {
        var window: TestWindow = try .init(testing.allocator, testing.io, SpanOutOfFlow, .{ .depth = depth }, small);
        defer window.deinit();
        try window.frame();
        const found = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(found);
        try testing.expectEqual(expected.len, found.len);
        for (expected, found) |before, after| try testing.expectEqual(before.rect, after.rect);
    }
}

/// A paragraph 96 wide with a box 30 wide and a relative inline box around
/// `count` more, which holds an absolute box that fills it and one in its last
/// corner.
const BrokenAround = struct {
    pub const Props = struct { count: u32, is_reversed: bool };

    pub fn render(_: *BrokenAround, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        if (props.is_reversed) ui.styleDirection(.right_to_left);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 96 } }, .{});
        defer ui.closeParagraph(p);
        declare(ui, sized(30, 20, .transparent, .{ .display = .inline_block }));
        const span = ui.open(.{ .display = .@"inline", .position = .relative, .border = .{ .widths = .all(1) }, .background = yellow });
        defer ui.close(span);
        for (0..props.count) |_| declare(ui, sized(30, 20, .transparent, .{ .display = .inline_block }));
        const filled: style.Inset = .{ .top = fixed(0), .right = fixed(0), .bottom = fixed(0), .left = fixed(0) };
        declare(ui, .{ .position = .absolute, .inset = &filled, .width = .fill, .height = .fill, .background = green });
        declare(ui, sized(10, 10, red, .{ .position = .absolute, .inset = &.{ .right = fixed(0), .bottom = fixed(0) } }));
    }
};

test "an inline box on two lines is the containing block from its start on the first to its end on the second (CSS 2.2 10.1)" {
    // The start and the end of the padding box, and the direction.
    const Case = struct { u32, bool, f32, f32 };
    for ([_]Case{ .{ 4, false, 31, 60 }, .{ 5, false, 31, 90 }, .{ 4, true, 36, 65 }, .{ 5, true, 6, 65 } }) |case| {
        const count, const is_reversed, const left, const right = case;
        var window: TestWindow = try .init(testing.allocator, testing.io, BrokenAround, .{ .count = count, .is_reversed = is_reversed }, small);
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var top: f32 = std.math.inf(f32);
        var bottom: f32 = 0;
        for (records) |record| {
            if (!std.meta.eql(record.color, yellow)) continue;
            top = @min(top, record.rect.y + 1);
            bottom = @max(bottom, record.rect.y + record.rect.h - 1);
        }
        try testing.expect(bottom > top + 20);
        var found: u32 = 0;
        for (records) |record| {
            if (std.meta.eql(record.color, green)) {
                try testing.expectEqual(Rect{ .x = left, .y = top, .w = right - left, .h = bottom - top }, record.rect);
            } else if (std.meta.eql(record.color, red)) {
                try testing.expectEqual(Rect{ .x = right - 10, .y = bottom - 10, .w = 10, .h = 10 }, record.rect);
            } else continue;
            found += 1;
        }
        try testing.expectEqual(2, found);
    }
}

test "an inline box that ends before it starts makes a containing block of no width at its start (CSS 2.2 10.1)" {
    for ([_]bool{ false, true }, [_]f32{ 31 - 10, 65 - 10 }) |is_reversed, x| {
        var window: TestWindow = try .init(testing.allocator, testing.io, BrokenAround, .{ .count = 3, .is_reversed = is_reversed }, small);
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        for (records) |record| {
            if (std.meta.eql(record.color, red)) break try testing.expectEqual(x, record.rect.x);
        } else return error.TestExpectedEqual;
    }
}

/// Three words on three lines, with an absolute box before the second, one at
/// the start of an inline box that starts with the third, and one there
/// before a space. The last two stand in the corner of their inline box.
const LineEnds = struct {
    pub const Props = struct { is_reversed: bool };

    pub fn render(_: *LineEnds, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.styleText(.{ .size = 16 });
        if (props.is_reversed) ui.styleDirection(.right_to_left);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 40 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("aaa-", .{});
        declare(ui, sized(4, 4, green, .{ .position = .absolute }));
        for ([_][]const u8{ "bbbb ", " cccc" }) |word| {
            const span = ui.open(.{ .display = .@"inline", .position = .relative });
            defer ui.close(span);
            declare(ui, sized(4, 4, red, .{ .position = .absolute, .inset = &.{ .top = fixed(0), .left = fixed(0) } }));
            ui.write(word, .{});
        }
    }
};

test "a box out of flow where a line wraps stands at its end, unless an inline box holds it with the next word (CSS 2.2 10.3.7)" {
    for ([_]bool{ false, true }, [_][3]f32{ .{ 32, 0, 32 }, .{ 4, 8, 8 } }) |is_reversed, xs| {
        var window: TestWindow = try .init(testing.allocator, testing.io, LineEnds, .{ .is_reversed = is_reversed }, small);
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var found: [3]Point = undefined;
        var count: usize = 0;
        for (records) |record| {
            if (!std.meta.eql(record.color, green) and !std.meta.eql(record.color, red)) continue;
            found[count] = .{ .x = record.rect.x, .y = record.rect.y };
            count += 1;
        }
        // The first is beside "aaa-". The inline box that starts with "bbbb"
        // starts on its line, and the one that starts with a space after it.
        try testing.expectEqualSlices(Point, &.{ .{ .x = xs[0], .y = 0 }, .{ .x = xs[1], .y = 16 }, .{ .x = xs[2], .y = 16 } }, found[0..count]);
    }
}

/// A paragraph with a relative inline box of three lines, which holds an
/// absolute box as large as its containing block.
const SpanOfLines = struct {
    pub const Props = struct { direction: @import("../text.zig").bidi.Direction };

    pub fn render(_: *SpanOfLines, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.styleDirection(props.direction);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 80 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16, .line_height = 20 });
        ui.write("aa", .{});
        const span = ui.open(.{ .display = .@"inline", .position = .relative });
        defer ui.close(span);
        ui.write("bbbb\ncccccccc\nddd", .{});
        ui.close(ui.open(.{ .display = .block, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .right = .{ .fixed = 0 }, .bottom = .{ .fixed = 0 }, .left = .{ .fixed = 0 } }, .background = red }));
    }
};

test "an inline box contains what is out of flow from the start of its first line to the end of its last (css-position-3 2.1)" {
    for ([_]@FieldType(SpanOfLines.Props, "direction"){ .left_to_right, .right_to_left }, [_]Rect{
        .{ .x = 16, .y = 2, .w = 8, .h = 56 },
        .{ .x = 56, .y = 2, .w = 24, .h = 56 },
    }) |direction, expected| {
        var window: TestWindow = try .init(testing.allocator, testing.io, SpanOfLines, .{ .direction = direction }, small);
        defer window.deinit();
        try window.frame();
        const tape = &window.core.views.items(.tape)[0];
        try testing.expectEqual(expected, tape.nodes.items(.rect)[tape.positionScratch().?.outs.items[0]]);
    }
}

/// A paragraph with a `contents` element that would float and one that would
/// be absolute.
const ContentsInParagraph = struct {
    pub const Props = struct { display: style.Display };

    pub fn render(_: *ContentsInParagraph, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("ab", .{});
        {
            const floated = ui.open(.{ .display = props.display, .float = if (props.display == .contents) .right else .none, .background = if (props.display == .contents) red else .transparent });
            defer ui.close(floated);
            ui.write("cd", .{});
        }
        const absolute = ui.open(.{ .display = props.display, .position = if (props.display == .contents) .absolute else .static, .padding = if (props.display == .contents) .all(9) else .{} });
        defer ui.close(absolute);
        ui.write("ef", .{});
    }
};

test "an element inside a paragraph that makes no box floats nowhere, is placed nowhere and paints nothing (css-display-3 2.5)" {
    var plain: TestWindow = try .init(testing.allocator, testing.io, ContentsInParagraph, .{ .display = .@"inline" }, small);
    defer plain.deinit();
    try plain.frame();
    var window: TestWindow = try .init(testing.allocator, testing.io, ContentsInParagraph, .{ .display = .contents }, small);
    defer window.deinit();
    try window.frame();
    const expected = try plain.renderer.records(testing.allocator);
    defer testing.allocator.free(expected);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(6, records.len);
    try testing.expectEqual(expected.len, records.len);
    for (expected, records) |wanted, record| try testing.expectEqual(wanted.rect, record.rect);
}

const Levels = struct {
    pub const Props = struct {};

    pub fn render(_: *Levels, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        declare(ui, sized(40, 10, red, .{ .position = .relative, .z_index = 2 }));
        declare(ui, sized(40, 10, green, .{}));
        declare(ui, sized(40, 10, blue, .{ .position = .relative, .z_index = -1 }));
        declare(ui, sized(40, 10, yellow, .{ .position = .relative }));
        declare(ui, sized(40, 10, gray, .{ .opacity = 0.5 }));
        declare(ui, sized(40, 10, red, .{ .z_index = 1 }));
    }
};

test "a stacking context paints its levels below zero, then flow, then level zero, then the levels above, as CSS 2.2 Appendix E orders them" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Levels, .{}, small);
    defer window.deinit();
    try window.frame();
    const faded = fade(gray);
    // Step 2, the negative level; steps 3 to 7, flow; step 8, the
    // positioned element at `auto` and the stacking context that an opacity
    // makes, in declaration order; step 9, levels 1 and 2. A flex item's
    // level counts though it is not positioned (css-flexbox-1 5.4).
    try expectDrawn(&window, &.{
        .{ blue, .{ .y = 20, .w = 40, .h = 10 } },
        .{ green, .{ .y = 10, .w = 40, .h = 10 } },
        .{ yellow, .{ .y = 30, .w = 40, .h = 10 } },
        .{ faded, .{ .y = 40, .w = 40, .h = 10 } },
        .{ red, .{ .y = 50, .w = 40, .h = 10 } },
        .{ red, .{ .w = 40, .h = 10 } },
    });
}

/// `color` as a record of it faded to half shows it.
fn fade(color: Color) Color {
    return scene.Record.quad(.{ .rect = .{}, .background = color }).faded(0.5).color;
}

const Trapped = struct {
    pub const Props = struct {};

    pub fn render(_: *Trapped, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const faded = ui.open(sized(50, 50, red, .{ .opacity = 0.5 }));
            defer ui.close(faded);
            declare(ui, sized(30, 30, green, .{ .position = .relative, .z_index = 10 }));
        }
        declare(ui, sized(50, 50, blue, .{ .position = .relative, .z_index = 1 }));
    }
};

test "an opacity under one makes a stacking context, which keeps the levels inside it (css-color-4 15)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Trapped, .{}, small);
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    // Level 10 orders the green box among what the faded box holds, and the
    // faded box paints at level 0, under the blue box at level 1.
    try testing.expectEqual(5, records.len);
    try testing.expectEqual(.open, records[0].groupOf().?.part);
    try testing.expectEqual(red, records[1].color);
    try testing.expectEqual(green, records[2].color);
    try testing.expectEqual(.close, records[3].groupOf().?.part);
    try testing.expectEqual(blue, records[4].color);
}

/// Two clickable boxes that overlap, the first raised by a level, and what
/// a click hit.
const Overlap = struct {
    pub const State = struct { clicked: ?enum { raised, later } = null };
    pub const Props = struct { state: *State };

    pub fn render(_: *Overlap, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const raised = ui.open(sized(100, 60, red, .{ .id = .named("raised"), .position = .absolute, .inset = &.{ .left = fixed(10), .top = fixed(10) }, .z_index = 2, .clickable = true }));
        ui.close(raised);
        if (ui.wasClicked(raised)) props.state.clicked = .raised;
        const later = ui.open(sized(100, 60, blue, .{ .id = .named("later"), .position = .absolute, .inset = &.{ .left = fixed(60), .top = fixed(30) }, .clickable = true }));
        ui.close(later);
        if (ui.wasClicked(later)) props.state.clicked = .later;
    }
};

test "a click where two positioned elements overlap goes to the one with the higher level, though it is declared first" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Overlap.State = .{};
    const driver = try harness.openWindow(Overlap, .{ .state = &state }, .{ .size = .{ .w = 200, .h = 100 } });
    const at: Point = .{ .x = 80, .y = 50 };
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(.raised, state.clicked.?);
    // Where only the later one is, it takes the click.
    const below: Point = .{ .x = 150, .y = 80 };
    try driver.act(&.{
        .{ .pointer_move = below },
        .{ .pointer_button = .{ .position = below, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = below, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(.later, state.clicked.?);
}

/// A scroll container 100 high with a sticky header and ten rows.
const Headed = struct {
    pub const State = struct { runs: u32 = 0, header_clicks: u32 = 0 };
    pub const Props = struct { state: *State };

    pub fn render(_: *Headed, ui: *Ui, props: Props) !void {
        props.state.runs += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.open(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 }, .scroll = .vertical });
        defer ui.close(list);
        const header = ui.open(.{ .id = .named("header"), .width = .fill, .height = .{ .fixed = 20 }, .position = .sticky, .inset = &.{ .top = fixed(0) }, .background = red, .clickable = true });
        ui.close(header);
        if (ui.wasClicked(header)) props.state.header_clicks += 1;
        for (0..10) |i| declare(ui, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = if (i % 2 == 0) blue else green, .clickable = true });
    }
};

test "a sticky box stays inside a box that clips what overflows it and does not scroll (css-position-3 3.4)" {
    const Clipped = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(root);
            const port = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .clip = true, .display = .block });
            defer ui.close(port);
            const wide = ui.open(.{ .width = .{ .fixed = 500 }, .direction = .row });
            defer ui.close(wide);
            declare(ui, .{ .width = .{ .fixed = 400 } });
            declare(ui, .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .position = .sticky, .inset = &.{ .right = fixed(10) }, .background = red });
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Clipped, .{}, .{ .size = .{ .w = 800, .h = 200 } });
    defer window.deinit();
    try window.frame();
    const placed = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    try testing.expectEqual(Rect{ .x = 30, .w = 60, .h = 20 }, placed[0].shown());
}

test "a sticky box takes along what hangs out of it, past its parent's content box too" {
    const Hung = struct {
        pub const Props = struct { opacity: f32 = 1, is_plane: bool = false };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(root);
            var around: style.Box = .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 30 }, .display = .block };
            if (props.is_plane) around.transform = .translation(.{ .x = 10, .y = 0, .z = 0 });
            const plane = ui.open(around);
            defer ui.close(plane);
            const parent = ui.open(.{ .width = .fill, .height = .{ .fixed = 30 }, .display = .block, .opacity = props.opacity });
            defer ui.close(parent);
            const box = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .display = .block, .position = .sticky, .inset = &.{ .top = fixed(10) } });
            defer ui.close(box);
            declare(ui, sized(50, 60, red, .{}));
        }
    };
    for ([_]Hung.Props{ .{}, .{ .opacity = 0.5 }, .{ .is_plane = true }, .{ .opacity = 0.5, .is_plane = true } }) |props| {
        errdefer std.debug.print("{}\n", .{props});
        var window: TestWindow = try .init(testing.allocator, testing.io, Hung, props, .{ .size = .{ .w = 200, .h = 100 } });
        defer window.deinit();
        try window.frame();
        const drawn = &window.core.scene;
        const index = window.core.views.items(.segment)[0];
        const bounds = drawn.segments.items[index].bounds;
        try testing.expect(bounds.y + bounds.h >= 70);
        // The group of an element that fades is as large as what it draws.
        const segment = if (props.is_plane) drawn.spatial.items[index].segment else index;
        const groups = if (segment < drawn.effects.items.len) drawn.effects.items[segment].groups.items else &.{};
        try testing.expectEqual(@intFromBool(props.opacity != 1), groups.len);
        for (groups) |group| try testing.expect(group.bounds.?.y + group.bounds.?.h >= 70);
    }
}

test "a sticky header stays at the top of its scroll container, and a scroll moves it with no body, layout or paint (css-position-3 3.4)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Headed.State = .{};
    const driver = try harness.openWindow(Headed, .{ .state = &state }, .{ .size = .{ .w = 200, .h = 100 } });
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 50 });
    try testing.expectEqual(Point{ .y = 50 }, try driver.scrollOffset(.{ .id = .named("list") }));
    const frame = driver.lastFrame();
    try testing.expectEqual(1, frame.frames);
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(0, frame.stats.layouts);
    try testing.expectEqual(0, frame.stats.segments_painted);
    try testing.expectEqual(1, state.runs);

    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    // The rows paint first, moved up by the scroll, and the header over
    // them, held at the top of the scrollport.
    try testing.expectEqual(11, placed.len);
    try testing.expectEqual(Rect{ .y = 20 - 50, .w = 200, .h = 30 }, placed[0].record.rect);
    try testing.expectEqual(red, placed[10].record.color);
    try testing.expectEqual(Rect{ .w = 200, .h = 20 }, placed[10].shown());

    // The header takes a click where it is drawn, over the row below it.
    const at: Point = .{ .x = 100, .y = 10 };
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(1, state.header_clicks);

    // Scrolled to the end of the rows, it is still at the top: the rows its
    // parent scrolls are its bounds, past the parent's own box.
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 170 });
    try testing.expectEqual(Point{ .y = 220 }, try driver.scrollOffset(.{ .id = .named("list") }));
    const end = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(end);
    try testing.expectEqual(Rect{ .w = 200, .h = 20 }, end[10].shown());

    // Scrolled back, it lies where flow put it.
    try driver.scroll(.{ .id = .named("list") }, .{ .y = -220 });
    const back = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(back);
    try testing.expectEqual(Rect{ .w = 200, .h = 20 }, back[10].shown());
    try testing.expectEqual(Rect{ .y = 20, .w = 200, .h = 30 }, back[0].record.rect);
}

const Escaping = struct {
    pub const Props = struct {};

    pub fn render(_: *Escaping, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const clipped = ui.open(sized(50, 50, gray, .{ .clip = true, .margin = .{ .left = fixed(10), .top = fixed(10) } }));
        defer ui.close(clipped);
        declare(ui, sized(80, 20, red, .{ .position = .relative, .inset = &.{ .left = fixed(5) }, .clickable = true }));
        declare(ui, sized(80, 20, green, .{ .position = .absolute, .inset = &.{ .left = fixed(30), .top = fixed(60) }, .clickable = true }));
    }
};

test "a clip holds a relative element inside it, and leaves out an absolute one whose containing block is outside it (css-overflow-3 3)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Escaping, .{}, small);
    defer window.deinit();
    try window.frame();
    const placed = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    try testing.expectEqual(3, placed.len);
    const box: Rect = .{ .x = 10, .y = 10, .w = 50, .h = 50 };
    try testing.expectEqual(red, placed[1].record.color);
    try testing.expectEqual(box, placed[1].clip);
    try testing.expectEqual(Rect{ .x = 15, .y = 10, .w = 45, .h = 20 }, placed[1].shown());
    try testing.expectEqual(green, placed[2].record.color);
    try testing.expectEqual(Rect{ .x = 30, .y = 60, .w = 80, .h = 20 }, placed[2].shown());
    // The pointer finds the absolute element outside the clip, and the
    // relative one only inside it.
    const tape = window.core.tapeOf(0);
    const escaped = hit.find(&window.core, .{ .x = 100, .y = 70 }, .pointer).?;
    try testing.expectEqual(3, tape.targets.items[escaped.target].node);
    const inside_clip = hit.find(&window.core, .{ .x = 50, .y = 20 }, .pointer).?;
    try testing.expectEqual(2, tape.targets.items[inside_clip.target].node);
    try testing.expectEqual(null, hit.find(&window.core, .{ .x = 70, .y = 20 }, .pointer));
}

/// `Escaping`, whose clipped box holds a faded one that the absolute box is in,
/// or a fixed one where the faded box is `relative`.
const EscapingFade = struct {
    pub const Props = struct { does_fade_clip: bool, z_index: ?i32, is_fixed: bool };

    pub fn render(_: *EscapingFade, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const clipped = ui.open(sized(50, 50, gray, .{ .clip = true, .margin = .{ .left = fixed(10), .top = fixed(10) } }));
        defer ui.close(clipped);
        const faded = ui.open(sized(80, 30, red, .{ .opacity = 0.5, .clip = props.does_fade_clip, .position = if (props.is_fixed) .relative else .static }));
        defer ui.close(faded);
        declare(ui, sized(40, 40, blue, .{}));
        declare(ui, sized(80, 40, green, .{ .position = if (props.is_fixed) .fixed else .absolute, .z_index = props.z_index, .inset = &.{ .left = fixed(30), .top = fixed(30) }, .clickable = true }));
    }
};

test "a box out of flow in a faded one leaves the clips that its containing block is outside of, and fades with the rest (css-overflow-3 3, css-color-4 3.2)" {
    for ([_]bool{ false, true }) |is_fixed| for ([_]bool{ false, true }) |does_fade_clip| for ([_]?i32{ null, -1 }) |z_index| {
        var window: TestWindow = try .init(testing.allocator, testing.io, EscapingFade, .{ .does_fade_clip = does_fade_clip, .z_index = z_index, .is_fixed = is_fixed }, small);
        defer window.deinit();
        try window.frame();
        const placed = try window.renderer.placed(testing.allocator);
        defer testing.allocator.free(placed);
        try testing.expectEqual(6, placed.len);
        try testing.expectEqual(gray, placed[0].record.color);
        // One group fades them all.
        try testing.expectEqual(.open, placed[1].record.groupOf().?.part);
        try testing.expectEqual(red, placed[2].record.color);
        try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 50, .h = 30 }, placed[2].shown());
        const escaped, const held = if (z_index == null) .{ placed[4], placed[3] } else .{ placed[3], placed[4] };
        try testing.expectEqual(blue, held.record.color);
        try testing.expectEqual(Rect{ .x = 10, .y = 10, .w = 40, .h = if (does_fade_clip) 30 else 40 }, held.shown());
        try testing.expectEqual(green, escaped.record.color);
        try testing.expectEqual(Rect{ .x = 30, .y = 30, .w = 80, .h = 40 }, escaped.shown());
        try testing.expectEqual(.close, placed[5].record.groupOf().?.part);
        const tape = window.core.tapeOf(0);
        for ([_]Point{ .{ .x = 100, .y = 60 }, .{ .x = 50, .y = 40 } }) |point| {
            const found = hit.find(&window.core, point, .pointer).?;
            try testing.expectEqual(4, tape.targets.items[found.target].node);
        }
    };
}

/// A flow root with a float, then a block in flow under it, inside a box
/// that clips with a float of its own, then a block after that box.
const Floated = struct {
    pub const State = struct { clicked: ?enum { float, block } = null };
    pub const Props = struct { state: *State };

    pub fn render(_: *Floated, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
        defer ui.close(root);
        const float = ui.open(sized(30, 20, blue, .{ .float = .left, .clickable = true }));
        ui.close(float);
        const block = ui.open(.{ .display = .block, .height = .{ .fixed = 40 }, .background = green, .clickable = true });
        ui.close(block);
        if (ui.wasClicked(float)) props.state.clicked = .float;
        if (ui.wasClicked(block)) props.state.clicked = .block;
        {
            const clipped = ui.open(.{ .display = .flow_root, .clip = true, .background = gray });
            defer ui.close(clipped);
            declare(ui, sized(20, 10, red, .{ .float = .right }));
            declare(ui, .{ .display = .block, .height = .{ .fixed = 10 }, .background = yellow });
        }
    }
};

test "a float paints above the backgrounds of the blocks in flow after it, and takes the pointer there (CSS 2.2 Appendix E, step 5)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Floated.State = .{};
    const driver = try harness.openWindow(Floated, .{ .state = &state }, small);
    // The block's background runs under the float, and the float paints
    // after every block in flow of its stacking context. The float inside
    // the box that clips paints last in that box's run, inside its clip.
    try expectDrawn(&driver.window, &.{
        .{ green, .{ .w = 100, .h = 40 } },
        .{ gray, .{ .y = 40, .w = 100, .h = 10 } },
        .{ yellow, .{ .y = 40, .w = 100, .h = 10 } },
        .{ red, .{ .x = 80, .y = 40, .w = 20, .h = 10 } },
        .{ blue, .{ .w = 30, .h = 20 } },
    });
    const at: Point = .{ .x = 10, .y = 10 };
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
    try testing.expectEqual(.float, state.clicked.?);
}

/// A line with an atomic inline, in a cell with a background or in a block,
/// and after it a block that a negative margin pulls over the line.
const Pulled = struct {
    pub const Props = struct { is_in_table: bool = false, pull: f32 = -20, clip: bool = false };

    pub fn render(_: *Pulled, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
        defer ui.close(root);
        {
            const table = ui.open(.{ .display = if (props.is_in_table) .table else .block });
            defer ui.close(table);
            const row = ui.open(.{ .display = if (props.is_in_table) .table_row else .block });
            defer ui.close(row);
            const cell = ui.open(.{ .display = if (props.is_in_table) .table_cell else .block, .background = gray, .clip = props.clip });
            defer ui.close(cell);
            const line = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(line);
            ui.styleText(.{ .size = 0, .line_height = 0 });
            declare(ui, sized(40, 20, blue, .{ .display = .inline_block, .clickable = true }));
        }
        declare(ui, sized(30, 20, green, .{ .display = .block, .margin = .{ .top = fixed(props.pull) }, .clickable = true }));
    }
};

test "a block that a negative margin pulls over a line paints its background under the line's content, and over the parts of a table (CSS 2.2 Appendix E, steps 4 and 7)" {
    for ([_]bool{ false, true }) |is_in_table| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Pulled, .{ .is_in_table = is_in_table }, small);
        defer window.deinit();
        try window.frame();
        try expectDrawn(&window, &.{
            .{ gray, .{ .w = if (is_in_table) 40 else 100, .h = 20 } },
            .{ green, .{ .w = 30, .h = 20 } },
            .{ blue, .{ .w = 40, .h = 20 } },
        });
        const tape = window.core.tapeOf(0);
        const target = hit.find(&window.core, .{ .x = 10, .y = 10 }, .pointer).?;
        try testing.expectEqual(blue, tape.nodes.items(.paint)[tape.targets.items[target.target].node].background);
    }
}

test "a block that a negative margin pulls over a block that clips paints between its background and its content (CSS 2.2 Appendix E, steps 4 and 7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Pulled, .{ .clip = true, .pull = -10 }, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 100, .h = 20 } },
        .{ green, .{ .y = 10, .w = 30, .h = 20 } },
        .{ blue, .{ .w = 40, .h = 20 } },
    });
}

/// A box of the sizes in `look` around a row 20 high, and a block with a
/// background after it.
const Spilling = struct {
    pub const Props = struct { look: style.Box };

    pub fn render(_: *Spilling, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
        defer ui.close(root);
        {
            const box = ui.open(props.look);
            defer ui.close(box);
            const row = ui.open(.{ .direction = .row });
            defer ui.close(row);
            declare(ui, sized(40, 20, blue, .{}));
        }
        declare(ui, sized(30, 20, green, .{ .display = .block }));
    }
};

test "the content of a box past the height it declares paints over the background of the block after it (CSS 2.2 Appendix E, steps 4 and 7)" {
    const looks = [_]style.Box{
        .{ .display = .block, .height = .{ .fixed = 10 } },
        .{ .direction = .row, .height = .{ .fixed = 10 } },
        .{ .direction = .row, .align_cross = .baseline, .height = .{ .fixed = 10 } },
        .{ .direction = .row, .max_height = .{ .fixed = 10 } },
    };
    for (looks) |look| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Spilling, .{ .look = look }, small);
        defer window.deinit();
        try window.frame();
        try expectDrawn(&window, &.{
            .{ green, .{ .y = 10, .w = 30, .h = 20 } },
            .{ blue, .{ .w = 40, .h = 20 } },
        });
    }

    // One that clips keeps it inside, and paints as declared.
    var window: TestWindow = try .init(testing.allocator, testing.io, Spilling, .{ .look = .{ .direction = .row, .height = .{ .fixed = 10 }, .clip = true } }, small);
    defer window.deinit();
    try window.frame();
    try testing.expect(!isLayered(window.core.tapeOf(0)));
}

test "a tape whose boxes no negative margin moves paints in declaration order" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Pulled, .{ .pull = 0 }, small);
    defer window.deinit();
    try window.frame();
    try testing.expect(!isLayered(window.core.tapeOf(0)));
    try expectDrawn(&window, &.{
        .{ gray, .{ .w = 100, .h = 20 } },
        .{ blue, .{ .w = 40, .h = 20 } },
        .{ green, .{ .y = 20, .w = 30, .h = 20 } },
    });
}

/// Two scroll containers 100 high whose rows end at 60, each with an
/// absolute box 150 down inside a wrapper in flow. The first is positioned,
/// so it is that box's containing block, and the second is not.
const Reaching = struct {
    pub const Props = struct {};

    pub fn render(_: *Reaching, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        for ([_]style.Position{ .relative, .static }, 0..) |position, i| {
            const list = ui.open(.{ .id = .index(i), .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .scroll = .vertical, .position = position });
            defer ui.close(list);
            declare(ui, sized(50, 60, blue, .{}));
            const wrapper = ui.open(.{});
            defer ui.close(wrapper);
            declare(ui, sized(30, 40, green, .{ .position = .absolute, .inset = &.{ .top = fixed(150), .left = fixed(10) } }));
        }
    }
};

test "an absolute box adds to the scrollable overflow of the scroll container it is placed in, and of no other (css-overflow-3 2.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Reaching, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    // The first scrolls down to the box's bottom, 190, less its 100.
    try driver.scroll(.{ .id = .index(0) }, .{ .y = 500 });
    try testing.expectEqual(Point{ .y = 90 }, try driver.scrollOffset(.{ .id = .index(0) }));
    // The second is not the box's containing block, so the box neither
    // scrolls with it nor makes it scroll.
    try driver.scroll(.{ .id = .index(1) }, .{ .y = 500 });
    try testing.expectEqual(Point{}, try driver.scrollOffset(.{ .id = .index(1) }));
}

const Hidden = struct {
    pub const Props = struct {};

    pub fn render(_: *Hidden, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const none_box = ui.open(.{ .display = .none });
            defer ui.close(none_box);
            declare(ui, sized(50, 50, red, .{ .position = .absolute, .inset = &.zero, .z_index = 3, .clickable = true }));
        }
        declare(ui, sized(50, 50, blue, .{ .position = .relative, .inset = &.{ .left = fixed(10) } }));
    }
};

test "a positioned element inside an element whose display is none paints nothing and takes no pointer" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Hidden, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{.{ blue, .{ .x = 10, .w = 50, .h = 50 } }});
    try testing.expectEqual(null, hit.find(&window.core, .{ .x = 5, .y = 5 }, .pointer));
}

/// A box 40 by 20 in the middle of the window, with a box anchored to each
/// of its sides, each lined up another way.
const Anchored = struct {
    pub const Props = struct {};

    pub fn render(_: *Anchored, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center });
        defer ui.close(root);
        const target = ui.open(sized(40, 20, gray, .{}));
        ui.close(target);
        declare(ui, sized(30, 10, red, .{ .position = .{ .anchored = .{ .to = target, .side = .top, .alignment = .start, .gap = 2 } } }));
        declare(ui, sized(10, 30, green, .{ .position = .{ .anchored = .{ .to = target, .side = .right, .alignment = .center } } }));
        declare(ui, sized(30, 10, blue, .{ .position = .{ .anchored = .{ .to = target, .side = .bottom, .alignment = .end, .gap = 2 } } }));
        declare(ui, sized(10, 10, yellow, .{ .position = .{ .anchored = .{ .to = target, .side = .left, .alignment = .end, .gap = 4 } } }));
    }
};

test "an anchored element stands on the side of its anchor that it names, lined up as it says, and draws after everything" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Anchored, .{}, small);
    defer window.deinit();
    try window.frame();
    // The anchor runs from 80,40 to 120,60. The anchored boxes draw after
    // it, in the order the body declared them.
    try expectDrawn(&window, &.{
        .{ gray, .{ .x = 80, .y = 40, .w = 40, .h = 20 } },
        .{ red, .{ .x = 80, .y = 28, .w = 30, .h = 10 } },
        .{ green, .{ .x = 120, .y = 35, .w = 10, .h = 30 } },
        .{ blue, .{ .x = 90, .y = 62, .w = 30, .h = 10 } },
        .{ yellow, .{ .x = 66, .y = 50, .w = 10, .h = 10 } },
    });
}

/// A row of three boxes that overlap by 10, declared red, green, blue, and
/// ordered green, blue, red by their `order`.
const Ordered = struct {
    pub const Props = struct { is_grid: bool = false };

    const template: grid.Template = .{ .columns = &.{ .{ .track = .fixed(20) }, .{ .track = .fixed(20) }, .{ .track = .fixed(30) } } };

    pub fn render(_: *Ordered, ui: *Ui, props: Props) !void {
        const root = ui.open(if (props.is_grid)
            .{ .grid = &template, .width = .fill, .height = .fill }
        else
            .{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        const overlap: style.Margin = .{ .right = fixed(if (props.is_grid) 0 else -10) };
        declare(ui, sized(30, 20, red, .{ .order = 2, .margin = overlap, .clickable = true }));
        declare(ui, sized(30, 20, green, .{ .margin = overlap, .clickable = true }));
        declare(ui, sized(30, 20, blue, .{ .order = 1, .margin = overlap, .clickable = true }));
    }
};

test "flex and grid items paint and take the pointer in the order their `order` gives (css-flexbox-1 5.4)" {
    for ([_]bool{ false, true }) |is_grid| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Ordered, .{ .is_grid = is_grid }, small);
        defer window.deinit();
        try window.frame();
        // Layout puts green first, then blue, then red, each 20 on from
        // the one before, and paint draws them in the same order, so each
        // covers the one before where they overlap.
        try expectDrawn(&window, &.{
            .{ green, .{ .w = 30, .h = 20 } },
            .{ blue, .{ .x = 20, .w = 30, .h = 20 } },
            .{ red, .{ .x = 40, .w = 30, .h = 20 } },
        });
        const tape = window.core.tapeOf(0);
        const over_green = hit.find(&window.core, .{ .x = 25, .y = 10 }, .pointer).?;
        try testing.expectEqual(3, tape.targets.items[over_green.target].node);
        const over_blue = hit.find(&window.core, .{ .x = 45, .y = 10 }, .pointer).?;
        try testing.expectEqual(1, tape.targets.items[over_blue.target].node);
    }
}

/// A row whose first item is out of flow and declares an `order`.
const OrderedOut = struct {
    pub const Props = struct {};

    pub fn render(_: *OrderedOut, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        declare(ui, sized(30, 20, red, .{ .order = 2, .position = .absolute }));
        declare(ui, sized(30, 20, green, .{ .order = 1, .position = .relative }));
    }
};

test "a box out of flow paints as if its order were 0 (css-flexbox-1 §5.4.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, OrderedOut, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{ .{ red, .{ .w = 30, .h = 20 } }, .{ green, .{ .w = 30, .h = 20 } } });
}

/// A row on a line, whose items stand over one another and go by `order`.
const OrderedOnLine = struct {
    pub const Props = struct {};

    pub fn render(_: *OrderedOnLine, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
        defer ui.close(root);
        const line = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(line);
        ui.styleText(.{ .size = 0, .line_height = 0 });
        const row = ui.open(.{ .display = .inline_flex, .direction = .row });
        defer ui.close(row);
        declare(ui, sized(30, 20, red, .{ .order = 1, .margin = .{ .left = fixed(-30) } }));
        declare(ui, sized(30, 20, green, .{}));
    }
};

test "the items of a flex container on a line paint in the order their `order` gives (css-flexbox-1 5.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, OrderedOnLine, .{}, small);
    defer window.deinit();
    try window.frame();
    try expectDrawn(&window, &.{ .{ green, .{ .w = 30, .h = 20 } }, .{ red, .{ .w = 30, .h = 20 } } });
}

/// The anchor of `Anchored`, with two boxes anchored to it that declare
/// insets and margins.
const AnchoredSpaced = struct {
    pub const Props = struct {};

    pub fn render(_: *AnchoredSpaced, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center });
        defer ui.close(root);
        const target = ui.open(sized(40, 20, gray, .{}));
        ui.close(target);
        declare(ui, sized(30, 10, red, .{
            .position = .{ .anchored = .{ .to = target, .side = .bottom, .alignment = .start, .gap = 2 } },
            .inset = &.{ .top = fixed(5), .left = fixed(6) },
            .margin = .{ .top = fixed(3), .left = fixed(4) },
        }));
        declare(ui, sized(10, 10, green, .{
            .position = .{ .anchored = .{ .to = target, .side = .right, .alignment = .end } },
            .inset = &.{ .bottom = fixed(1) },
            .margin = .{ .left = fixed(2), .bottom = fixed(3) },
        }));
    }
};

test "an anchored element keeps its insets and margins from its anchor (css-anchor-position-1 3.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, AnchoredSpaced, .{}, small);
    defer window.deinit();
    try window.frame();
    // The anchor runs from 80,40 to 120,60. Below it, the red box's area
    // starts the gap down and shrinks by its insets, and its margin box
    // stands at the area's start. Right of it, the green box lines up its
    // margin box's bottom with the area's, which its inset raises by 1.
    try expectDrawn(&window, &.{
        .{ gray, .{ .x = 80, .y = 40, .w = 40, .h = 20 } },
        .{ red, .{ .x = 90, .y = 70, .w = 30, .h = 10 } },
        .{ green, .{ .x = 122, .y = 46, .w = 10, .h = 10 } },
    });
}

test "a warm frame of positioned elements allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Contained, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    const before = failing;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

/// A view that positions a clickable box at level `z` in the corner of its
/// slot, and whose root makes a stacking context when `is_context`.
const Handing = struct {
    pub const State = struct { runs: u32 = 0, clicked: u32 = 0 };
    pub const Props = struct { z: i32, is_context: bool = false, tick: u32 = 0, state: *State };

    pub fn render(_: *Handing, ui: *Ui, props: Props) !void {
        props.state.runs += 1;
        const root = ui.open(.{
            .width = .fill,
            .height = .fill,
            .position = if (props.is_context) .relative else .static,
            .z_index = if (props.is_context) 0 else null,
        });
        defer ui.close(root);
        const box = ui.open(sized(60, 40, blue, .{ .id = .named("handed"), .position = .absolute, .inset = &.{ .left = fixed(0), .top = fixed(0) }, .z_index = props.z, .clickable = true }));
        ui.close(box);
        if (ui.wasClicked(box)) props.state.clicked += 1;
    }
};

/// A root that positions a clickable red box at level `z`, which overlaps
/// the box of the `Handing` view it mounts 10 from its left edge.
const Hosting = struct {
    pub const State = struct { ticks: u32 = 0, clicked: u32 = 0 };
    pub const Props = struct { z: i32, child: Handing.Props, state: *State, is_ticking: bool = false };

    pub fn render(_: *Hosting, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(root);
        const own = ui.open(sized(60, 40, red, .{ .id = .named("own"), .position = .absolute, .inset = &.{ .left = fixed(20), .top = fixed(10) }, .z_index = props.z, .clickable = true }));
        ui.close(own);
        if (ui.wasClicked(own)) props.state.clicked += 1;
        var child = props.child;
        if (props.is_ticking) {
            props.state.ticks += 1;
            child.tick = props.state.ticks;
        }
        _ = ui.mount(Handing, child, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 80 }, .margin = .{ .left = fixed(10) } });
    }
};

fn clickPoint(driver: anytype, at: Point) !void {
    try driver.act(&.{
        .{ .pointer_move = at },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = true } },
        .{ .pointer_button = .{ .position = at, .button = .left, .pressed = false } },
    });
}

test "a z-index orders the positioned elements of a view whose root makes no stacking context among those of the view around it, each way, in paint and in hits (CSS 2.2 Appendix E)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    // The mounted view's box at level 2 paints over the root's at level 1,
    // though the root's is its own and the view's slot is in flow, and it
    // takes the click where the two overlap.
    var child_state: Handing.State = .{};
    var state: Hosting.State = .{};
    const over = try harness.openWindow(Hosting, .{ .z = 1, .child = .{ .z = 2, .state = &child_state }, .state = &state }, small);
    {
        const records = try over.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(2, records.len);
        try testing.expectEqual(red, records[0].color);
        try testing.expectEqual(blue, records[1].color);
        try testing.expectEqual(Rect{ .x = 10, .w = 60, .h = 40 }, records[1].rect);
    }
    try clickPoint(over, .{ .x = 40, .y = 20 });
    try testing.expectEqual(1, child_state.clicked);
    try testing.expectEqual(0, state.clicked);
    // Where only the root's box is, the root's box takes it.
    try clickPoint(over, .{ .x = 75, .y = 45 });
    try testing.expectEqual(1, state.clicked);

    // At level 1 under the root's at level 2, it paints under it, and the
    // root's takes the click.
    var under_child: Handing.State = .{};
    var under_state: Hosting.State = .{};
    const under = try harness.openWindow(Hosting, .{ .z = 2, .child = .{ .z = 1, .state = &under_child }, .state = &under_state }, small);
    {
        const records = try under.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(2, records.len);
        try testing.expectEqual(blue, records[0].color);
        try testing.expectEqual(red, records[1].color);
    }
    try clickPoint(under, .{ .x = 40, .y = 20 });
    try testing.expectEqual(0, under_child.clicked);
    try testing.expectEqual(1, under_state.clicked);
}

test "a view whose root makes a stacking context keeps its positioned elements, whose levels order nothing of the view around it (css-position-3 4)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    // The view goes to level 0, that of the context its root makes: under the root's box
    // at level 1, and over the one at level 0 that comes before it, whatever the level of
    // the box inside it.
    for ([_]i32{ 1, 1, 0, 0 }, [_]i32{ 2, -1, 2, -1 }) |z, inner| {
        errdefer std.log.err("the box of the root at {d}, that of the view at {d}", .{ z, inner });
        var child_state: Handing.State = .{};
        var state: Hosting.State = .{};
        const driver = try harness.openWindow(Hosting, .{ .z = z, .child = .{ .z = inner, .is_context = true, .state = &child_state }, .state = &state }, small);
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(2, records.len);
        const is_over = z == 0;
        try testing.expectEqual(if (is_over) red else blue, records[0].color);
        try testing.expectEqual(if (is_over) blue else red, records[1].color);
        try clickPoint(driver, .{ .x = 40, .y = 20 });
        try testing.expectEqual(@intFromBool(is_over), child_state.clicked);
        try testing.expectEqual(@intFromBool(!is_over), state.clicked);
    }
}

/// A list of ten rows, each 30 high, with a clickable toast fixed 10 from
/// the window's bottom right corner.
const Feed = struct {
    pub const State = struct { runs: u32 = 0, toasted: u32 = 0 };
    pub const Props = struct { state: *State };

    const toast: Color = .rgb(0xff8000);

    pub fn render(_: *Feed, ui: *Ui, props: Props) !void {
        props.state.runs += 1;
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        for (0..10) |i| declare(ui, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = if (i % 2 == 0) blue else green });
        const box = ui.open(sized(50, 20, toast, .{ .id = .named("toast"), .position = .fixed, .inset = &.{ .right = fixed(10), .bottom = fixed(10) }, .clickable = true }));
        ui.close(box);
        if (ui.wasClicked(box)) props.state.toasted += 1;
    }
};

/// A root whose scroll container, as high as the window, mounts a `Feed`.
const Scrolled = struct {
    pub const Props = struct { feed: Feed.Props };

    pub fn render(_: *Scrolled, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.open(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 }, .scroll = .vertical });
        defer ui.close(list);
        _ = ui.mount(Feed, props.feed, .{ .width = .fill });
    }
};

/// Where the one record of `color` among `records` is.
fn rectOf(records: []const scene.Record, color: Color) !Rect {
    var found: ?Rect = null;
    for (records) |record| {
        if (!std.meta.eql(record.color, color)) continue;
        if (found != null) return error.TestUnexpectedResult;
        found = record.rect;
    }
    return found orelse error.TestUnexpectedResult;
}

test "a fixed element of a view mounted in a scroll container stands against the window, stays there while the container scrolls with no body, layout or paint, and takes the click (css-position-3 2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var state: Feed.State = .{};
    const driver = try harness.openWindow(Scrolled, .{ .feed = .{ .state = &state } }, small);
    const at: Rect = .{ .x = 140, .y = 70, .w = 50, .h = 20 };
    {
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(at, try rectOf(records, Feed.toast));
    }
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 60 });
    try testing.expectEqual(Point{ .y = 60 }, try driver.scrollOffset(.{ .id = .named("list") }));
    try testing.expectEqual(1, state.runs);
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    {
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(at, try rectOf(records, Feed.toast));
    }
    try clickPoint(driver, .{ .x = 165, .y = 80 });
    try testing.expectEqual(1, state.toasted);
}

/// A root whose box, moved 10 right by a transform, holds a clickable red
/// box at level 1 and mounts a `Handing` view whose box overlaps it.
const Translated = struct {
    pub const State = struct { clicked: u32 = 0 };
    pub const Props = struct { child: Handing.Props, state: *State };

    pub fn render(_: *Translated, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(sized(120, 90, gray, .{ .transform = .translation(.{ .x = 10, .y = 0, .z = 0 }) }));
        defer ui.close(box);
        const own = ui.open(sized(60, 40, red, .{ .position = .absolute, .inset = &.{ .left = fixed(20), .top = fixed(10) }, .z_index = 1, .clickable = true }));
        ui.close(own);
        if (ui.wasClicked(own)) props.state.clicked += 1;
        _ = ui.mount(Handing, props.child, .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 80 } });
    }
};

test "a view mounted in a box with a transform hands its positioned elements to that box, which orders them among its own inside its plane, each way, in paint and in hits (css-transforms-1 2)" {
    for ([_]i32{ 2, 0 }) |z| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var child_state: Handing.State = .{};
        var state: Translated.State = .{};
        const driver = try harness.openWindow(Translated, .{ .child = .{ .z = z, .state = &child_state }, .state = &state }, small);
        const core = &driver.window.core;
        const views = core.views.slice();
        const child = views.items(.children)[TestCore.root].items[0];
        const segment = views.items(.segment)[child];
        try testing.expectEqual(1, core.scene.lifted.items[segment].hands.items.len);
        const lift = core.scene.lifted.items[segment].segments.items[0];
        // The box's plane draws its records, the red box's among them, and
        // the blue box the view handed, under the red one at level 0 and
        // over it at level 2, both at the box's origin.
        const held = &core.scene.segments.items[core.scene.spatial.items[views.items(.segment)[TestCore.root]].segment];
        try testing.expectEqual(Rect{ .x = 20, .y = 10, .w = 60, .h = 40 }, try rectOf(held.records.items, red));
        var red_record: u32 = 0;
        for (held.records.items, 0..) |record, i| {
            if (std.meta.eql(record.color, red)) red_record = @intCast(i);
        }
        const placed = for (held.children.items) |placed| {
            if (placed.segment == lift) break placed;
        } else return error.TestUnexpectedResult;
        try testing.expectEqual(Point{}, placed.origin);
        try testing.expectEqual(z > 1, placed.before > red_record);
        // Where the two overlap, 50,20 through the transform, the click goes
        // to the one on top.
        try clickPoint(driver, .{ .x = 50, .y = 20 });
        try testing.expectEqual(@as(u32, @intFromBool(z > 1)), child_state.clicked);
        try testing.expectEqual(@as(u32, @intFromBool(z <= 1)), state.clicked);
    }
}

/// A box turned a quarter about its middle, 50,50, which shows its point
/// x,y at 100 - y,x. It holds a green box in flow, then a red box at level
/// 2 and a blue one at level 1 declared after it, which overlap, and whose
/// hover look turns the blue one yellow.
const Rotated = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Rotated, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(sized(100, 100, gray, .{ .display = .block, .transform = .rotationZ(std.math.pi / 2.0) }));
        defer ui.close(box);
        declare(ui, sized(40, 40, green, .{ .display = .block, .clickable = true }));
        declare(ui, sized(40, 40, red, .{ .position = .absolute, .inset = &.{ .left = fixed(10), .top = fixed(10) }, .z_index = 2, .clickable = true }));
        declare(ui, sized(40, 40, blue, .{ .position = .absolute, .inset = &.{ .left = fixed(30), .top = fixed(30) }, .z_index = 1, .clickable = true, .hover = .{ .background = yellow } }));
    }
};

/// The colors of the records that the plane segment of `driver`'s root
/// view holds, in paint order.
fn heldColors(driver: *const Harness.Driver, buffer: []Color) ![]const Color {
    const drawn = &driver.window.core.scene;
    const spatial = drawn.spatial.items[driver.window.core.views.items(.segment)[TestCore.root]];
    const records = drawn.segments.items[spatial.segment].records.items;
    if (records.len > buffer.len) return error.TestUnexpectedResult;
    for (records, buffer[0..records.len]) |record, *color| color.* = record.color;
    return buffer[0..records.len];
}

/// The key of the element on top at `at` in `driver`'s window.
fn keyAt(driver: *const Harness.Driver, at: Point) ?Tape.Key {
    const found = hit.find(&driver.window.core, at, .pointer) orelse return null;
    return hit.keyOf(&driver.window.core, found);
}

/// The key of element `n` of the root view of `driver`'s window.
fn keyOfNode(driver: *const Harness.Driver, n: u32) Tape.Key {
    return driver.window.core.views.items(.tape)[TestCore.root].nodes.items(.key)[n];
}

test "a transformed element is a stacking context, whose z-index orders the elements inside it in paint and in hits, through the transform, and whose hover look runs no body (css-transforms-1 2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(Rotated, .{ .runs = &runs }, .{ .size = .{ .w = 200, .h = 200 } });
    var buffer: [8]Color = undefined;
    // CSS 2.2 Appendix E: the box, the green box in flow, then the
    // positioned boxes by level, blue at 1 under red at 2.
    try testing.expectEqualSlices(Color, &.{ gray, green, blue, red }, try heldColors(driver, &buffer));
    // The two overlap at 30,30 to 50,50 in the box, which shows at 50,30
    // to 70,50, and the red box takes the point there. The blue box alone
    // is at 60,60, which shows at 40,60, and the green alone at 5,5.
    try testing.expectEqual(keyOfNode(driver, 3), keyAt(driver, .{ .x = 60, .y = 40 }));
    try testing.expectEqual(keyOfNode(driver, 4), keyAt(driver, .{ .x = 40, .y = 60 }));
    try testing.expectEqual(keyOfNode(driver, 2), keyAt(driver, .{ .x = 95, .y = 5 }));
    try driver.moveTo(.{ .x = 40, .y = 60 });
    try testing.expectEqualSlices(Color, &.{ gray, green, yellow, red }, try heldColors(driver, &buffer));
    try testing.expectEqual(1, runs);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
}

/// A box scaled by half about its middle, 40 from the left and 20 from the
/// top of a positioned root, which holds a red box placed and sized by
/// percentages.
const Scaled = struct {
    pub const Props = struct {};

    pub fn render(_: *Scaled, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(root);
        const box = ui.open(sized(100, 60, gray, .{ .display = .block, .margin = .{ .left = fixed(40), .top = fixed(20) }, .transform = .scaling(.{ .x = 0.5, .y = 0.5, .z = 1 }) }));
        defer ui.close(box);
        declare(ui, .{
            .position = .absolute,
            .inset = &.{ .left = .{ .percent = 0.25 }, .top = .{ .percent = 0.5 } },
            .width = .{ .percent = 0.5 },
            .height = .{ .percent = 0.25 },
            .background = red,
        });
    }
};

test "a transformed element is the containing block of an absolute element inside it, for its insets and its percentages (css-transforms-1 2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Scaled, .{}, small);
    const rects = driver.window.core.views.items(.tape)[TestCore.root].nodes.items(.rect);
    // Against the box from 40,20 to 140,80, and not the positioned root.
    try testing.expectEqual(Rect{ .x = 65, .y = 50, .w = 50, .h = 15 }, rects[2]);
}

/// A box 40 from the left and 20 from the top of the window, in a root,
/// which holds a red box in its bottom right corner.
const Filtered = struct {
    pub const Props = struct {
        root: []const style.Filter = &.{},
        filter: []const style.Filter = &.{},
        backdrop_filter: []const style.Filter = &.{},
        position: style.Position,
    };

    pub fn render(_: *Filtered, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .display = .block, .filter = props.root });
        defer ui.close(root);
        const box = ui.open(sized(100, 60, gray, .{ .display = .block, .margin = .{ .left = fixed(40), .top = fixed(20) }, .filter = props.filter, .backdrop_filter = props.backdrop_filter }));
        defer ui.close(box);
        declare(ui, sized(30, 20, red, .{ .position = props.position, .inset = &.{ .right = fixed(0), .bottom = fixed(0) } }));
    }
};

test "an element with a filter or a backdrop filter is the containing block of an absolute and of a fixed element inside it, except the root (filter-effects-1 5)" {
    const dim: []const style.Filter = &.{.{ .brightness = 0.5 }};
    for ([_]style.Position{ .absolute, .fixed }) |position| {
        for ([_]Filtered.Props{
            .{ .position = position },
            .{ .position = position, .root = dim },
            .{ .position = position, .filter = dim },
            .{ .position = position, .backdrop_filter = dim },
        }, 0..) |props, i| {
            var harness: Harness = .init(testing.allocator, testing.io, .{});
            defer harness.deinit();
            const driver = try harness.openWindow(Filtered, props, small);
            const rects = driver.window.core.views.items(.tape)[TestCore.root].nodes.items(.rect);
            const expected: Rect = if (i < 2) .{ .x = 170, .y = 80, .w = 30, .h = 20 } else .{ .x = 110, .y = 60, .w = 30, .h = 20 };
            try testing.expectEqual(expected, rects[2]);
        }
    }
}

/// Two boxes out of flow, sized by percentages, whose sizes leave out their
/// padding and borders.
const ContentBoxed = struct {
    pub const Props = struct {};

    pub fn render(_: *ContentBoxed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .position = .relative });
        defer ui.close(root);
        for ([_]style.Position{ .absolute, .fixed }) |position| declare(ui, .{
            .position = position,
            .inset = &.{ .left = fixed(0), .top = fixed(0) },
            .width = .{ .percent = 0.5 },
            .height = .{ .percent = 0.25 },
            .padding = .all(3),
            .border = .{ .widths = .all(2) },
            .box_sizing = .content_box,
            .background = red,
        });
    }
};

test "a percentage sizes the content box of an element out of flow where box-sizing says so (css-sizing-3 §3.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(ContentBoxed, .{}, .{ .size = .{ .w = 200, .h = 120 } });
    const rects = driver.window.core.views.items(.tape)[TestCore.root].nodes.items(.rect);
    // Half of 200 and a quarter of 120, and 5 more on each side.
    const expected: Rect = .{ .x = 0, .y = 0, .w = 110, .h = 40 };
    try testing.expectEqualSlices(Rect, &.{ expected, expected }, rects[1..3]);
}

/// A page that scrolls, with a box 20 from its top left corner moved 10
/// right by a transform, which holds a red box `fixed` 10 from its bottom
/// right corner, and a tall strip after it.
const FixedInside = struct {
    pub const Props = struct {};

    pub fn render(_: *FixedInside, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .display = .block, .width = .fill, .height = .fill, .scroll = .vertical });
        defer ui.close(page);
        {
            const box = ui.open(sized(100, 80, gray, .{ .display = .block, .margin = .{ .left = fixed(20), .top = fixed(20) }, .transform = .translation(.{ .x = 10, .y = 0, .z = 0 }) }));
            defer ui.close(box);
            declare(ui, sized(30, 20, red, .{ .position = .fixed, .inset = &.{ .right = fixed(10), .bottom = fixed(10) }, .clickable = true }));
        }
        declare(ui, sized(10, 300, blue, .{ .display = .block }));
    }
};

test "a transformed element is the containing block of a fixed element inside it, which scrolls with it and takes the click there (css-transforms-1 2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(FixedInside, .{}, .{ .size = .{ .w = 200, .h = 150 } });
    const rects = driver.window.core.views.items(.tape)[TestCore.root].nodes.items(.rect);
    // Against the box from 20,20 to 120,100, and not the window.
    try testing.expectEqual(Rect{ .x = 80, .y = 70, .w = 30, .h = 20 }, rects[2]);
    try testing.expectEqual(keyOfNode(driver, 2), keyAt(driver, .{ .x = 95, .y = 75 }));
    try driver.scroll(.{ .id = .named("page") }, .{ .y = 30 });
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try testing.expectEqual(keyOfNode(driver, 2), keyAt(driver, .{ .x = 95, .y = 45 }));
    try testing.expect(keyAt(driver, .{ .x = 95, .y = 75 }) != keyOfNode(driver, 2));
}

/// A box moved 10 right by a transform, which holds a list that scrolls
/// with a sticky header at its top.
const StickyInside = struct {
    /// With `is_sticky` false the header stays in flow, and the tape
    /// positions nothing.
    pub const Props = struct { is_sticky: bool = true };

    pub fn render(_: *StickyInside, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(sized(120, 100, gray, .{ .display = .block, .transform = .translation(.{ .x = 10, .y = 0, .z = 0 }) }));
        defer ui.close(box);
        const list = ui.open(sized(100, 60, gray, .{ .id = .named("list"), .display = .block, .scroll = .vertical }));
        defer ui.close(list);
        declare(ui, .{ .display = .block, .position = if (props.is_sticky) .sticky else .static, .inset = &.{ .top = fixed(0) }, .width = .fill, .height = .{ .fixed = 20 }, .background = yellow, .clickable = true });
        for (0..5) |i| declare(ui, .{ .id = .index(i), .display = .block, .width = .fill, .height = .{ .fixed = 30 }, .background = if (i % 2 == 0) blue else green, .clickable = true });
    }
};

test "a sticky element in a scroll container inside a transformed element draws, and sticks there as the container scrolls with no paint, and takes the click (css-position-3 3.4)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(StickyInside, .{}, small);
    var buffer: [16]Color = undefined;
    const colors = try heldColors(driver, &buffer);
    try testing.expectEqual(yellow, colors[colors.len - 1]);
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 40 });
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    // The header's run in the view's segment moves it down by the scroll,
    // which keeps it at the list's top, where it takes the click through
    // the transform.
    const drawn = &driver.window.core.scene;
    const view = &drawn.segments.items[driver.window.core.views.items(.segment)[TestCore.root]];
    const stickies = view.stacking.stickyRuns();
    try testing.expectEqual(1, stickies.len);
    try testing.expectEqual(Point{ .y = 40 }, view.clips.items[stickies[0].run].origin);
    try testing.expectEqual(keyOfNode(driver, 3), keyAt(driver, .{ .x = 20, .y = 5 }));
}

test "a scroll of a container inside a transformed element damages what its view shows, whether the view positions elements or none" {
    for ([_]bool{ true, false }) |is_sticky| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(StickyInside, .{ .is_sticky = is_sticky }, .{ .has_damage = true, .size = small.size });
        const drawn = &driver.window.core.scene;
        drawn.damage.clear();
        try driver.scroll(.{ .id = .named("list") }, .{ .y = 40 });
        try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
        // The plane draws the list's rows through its matrix, which a
        // transition changes with no paint, so the scroll damages all that
        // the view shows: the whole window.
        try testing.expectEqualSlices(scene.PixelRect, &.{.{ .w = 200, .h = 100 }}, drawn.damage.rects());
    }
}

test "a warm frame of a transformed element that orders positioned and sticky elements allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, StickyInside, .{}, small);
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    const before = failing;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

test "a warm frame of a view that hands its positioned elements to the view around it allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var child_state: Handing.State = .{};
    var state: Hosting.State = .{};
    var window: TestWindow = try .init(failing.allocator(), testing.io, Hosting, .{ .z = 1, .child = .{ .z = 2, .state = &child_state }, .state = &state, .is_ticking = true }, small);
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    const runs = child_state.runs;
    const before = failing;
    window.invalidate();
    try window.frame();
    // The mounted view ran and painted again, and so did the root.
    try testing.expect(child_state.runs > runs);
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

test Sticky {
    // A header 20 high that lies 40 down a scrollport from 0 to 100, in a
    // parent whose content box runs from 30 to 130.
    const sticky: Sticky = .{ .node = 1, .clip = 0, .inset = .{ .top = fixed(5) }, .rect = .{ .y = 40, .w = 50, .h = 20 }, .bounds = .{ .y = 30, .w = 50, .h = 100 } };
    const port: Rect = .{ .w = 50, .h = 100 };
    // Unscrolled, its edge is 40 inside, past the 5 it keeps.
    try testing.expectEqual(Point{}, sticky.offset(port, .{}, 1));
    // Scrolled by 60, it would show at -20, and it stays at 5.
    try testing.expectEqual(Point{ .y = 25 }, sticky.offset(port, .{ .y = 60 }, 1));
    // Its parent ends at 130, which its bottom edge at 60 does not pass: 70
    // at most.
    try testing.expectEqual(Point{ .y = 70 }, sticky.offset(port, .{ .y = 500 }, 1));
    // A bottom inset holds it inside the scrollport's bottom edge, above
    // where it lies, but never above its parent's top.
    const low: Sticky = .{ .node = 1, .clip = 0, .inset = .{ .bottom = fixed(0) }, .rect = .{ .y = 150, .w = 50, .h = 20 }, .bounds = .{ .y = 120, .w = 50, .h = 60 } };
    try testing.expectEqual(Point{ .y = -30 }, low.offset(port, .{}, 1));
    try testing.expectEqual(Point{ .y = -20 }, low.offset(port, .{ .y = 50 }, 1));
}

/// A scroll container 100 high whose sticky header keeps `calc(10% + 5px)`
/// of the scrollport above it.
const SummedHeader = struct {
    pub const Props = struct {};

    pub fn render(_: *SummedHeader, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.open(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 }, .scroll = .vertical });
        defer ui.close(list);
        for (0..2) |i| declare(ui, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = blue });
        declare(ui, .{ .width = .fill, .height = .{ .fixed = 20 }, .position = .sticky, .inset = &.{ .top = .{ .percent = 0.1 } }, .lengths = &.{ .inset = .{ .top = 5 } }, .background = red });
        for (2..10) |i| declare(ui, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = green });
    }
};

test "a sticky inset of a sum keeps both its length and its percent of the scrollport (css-position-3 3.4, css-values-4 §10.9)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(SummedHeader, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try driver.scroll(.{ .id = .named("list") }, .{ .y = 100 });
    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    // The header lies at 60 in flow, and scrolled by 100 it stays 10% of
    // 100 and 5 more below the scrollport's top.
    try testing.expectEqual(red, placed[placed.len - 1].record.color);
    try testing.expectEqual(Rect{ .y = 15, .w = 200, .h = 20 }, placed[placed.len - 1].shown());
}

/// An element 200 wide holds an absolutely positioned element with both
/// insets and a padding of 10% on each side.
const SharedPadding = struct {
    pub const Props = struct {};

    pub fn render(_: *SharedPadding, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const block = ui.open(sized(200, 80, gray, .{ .position = .relative }));
        defer ui.close(block);
        const out = ui.open(.{ .id = .named("out"), .position = .absolute, .inset = &.{ .left = fixed(10), .right = fixed(30), .top = fixed(0) }, .lengths = &.{ .padding = .{ .left = 0.1 } }, .background = red });
        defer ui.close(out);
        declare(ui, .{ .id = .named("inside"), .width = .fill, .height = .{ .fixed = 10 }, .background = blue });
    }
};

test "a share of the padding of an absolutely positioned element with both insets is of its containing block (CSS 2.2 §8.4, §10.3.7)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(SharedPadding, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    // The insets leave it 160 across, and its padding is 10% of the
    // containing block's 200, not of the 160.
    const out = (try driver.find(.{ .id = .named("out") })).rect;
    try testing.expectEqual(Rect{ .x = 10, .w = 160, .h = 10 }, out);
    const child = (try driver.find(.{ .id = .named("inside") })).rect;
    try testing.expectEqual(Rect{ .x = 30, .w = 140, .h = 10 }, child);
}

/// Absolute boxes of a containing block 200 wide and 100 high, or of one with
/// no height.
const OutOfFlowSizes = struct {
    pub const Props = struct {};

    pub fn render(_: *OutOfFlowSizes, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const flat = ui.open(sized(200, 0, gray, .{ .position = .relative }));
            defer ui.close(flat);
            declare(ui, .{ .id = .named("rigid"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 50 }, .min_height = .zero, .flex = .initial, .position = .absolute, .background = red });
        }
        const block = ui.open(sized(200, 100, gray, .{ .position = .relative }));
        defer ui.close(block);
        const edges: *const style.Inset = &.{ .left = fixed(10), .right = fixed(10), .top = fixed(0), .bottom = fixed(0) };
        declare(ui, .{ .id = .named("wide"), .aspect_ratio = 3, .position = .absolute, .inset = edges, .background = red });
        declare(ui, .{ .id = .named("high"), .aspect_ratio = 1.5, .align_self = .stretch, .position = .absolute, .inset = edges, .background = red });
        const sides: *const style.Inset = &.{ .left = fixed(10), .top = fixed(0), .bottom = fixed(0) };
        declare(ui, .{ .id = .named("tall"), .aspect_ratio = 0.5, .position = .absolute, .inset = sides, .background = red });
        declare(ui, .{ .id = .named("held"), .aspect_ratio = 2, .max_height = .{ .fixed = 40 }, .position = .absolute, .inset = edges, .background = red });
    }
};

test "a box out of flow is no flex item, and shrinks to no containing block (css-flexbox-1 §4.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(OutOfFlowSizes, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    try testing.expectEqual(Rect{ .w = 20, .h = 50 }, (try driver.find(.{ .id = .named("rigid") })).rect);
}

test "an aspect ratio gives a box out of flow its height between its insets, unless it stretches down or has no width (css-position-3 §4.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(OutOfFlowSizes, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    try testing.expectEqual(Rect{ .x = 10, .w = 180, .h = 60 }, (try driver.find(.{ .id = .named("wide") })).rect);
    try testing.expectEqual(Rect{ .x = 10, .w = 150, .h = 100 }, (try driver.find(.{ .id = .named("high") })).rect);
    try testing.expectEqual(Rect{ .x = 10, .w = 80, .h = 40 }, (try driver.find(.{ .id = .named("held") })).rect);
    try testing.expectEqual(Rect{ .x = 10, .w = 50, .h = 100 }, (try driver.find(.{ .id = .named("tall") })).rect);
}

/// A relative inline box that holds an absolute box, which holds another as
/// large as its containing block.
const OutOfLine = struct {
    pub const Props = struct {};

    pub fn render(_: *OutOfLine, ui: *Ui, _: Props) !void {
        const paragraph = ui.openParagraph(.{ .display = .block, .width = .fill }, .{});
        defer ui.closeParagraph(paragraph);
        const span = ui.open(.{ .display = .@"inline", .position = .relative });
        defer ui.close(span);
        {
            const out = ui.open(.{ .id = .named("out"), .display = .block, .position = .absolute, .width = .{ .fixed = 50 }, .height = .{ .fixed = 80 }, .background = red });
            defer ui.close(out);
            declare(ui, .{ .id = .named("inside"), .position = .absolute, .inset = &.{ .left = fixed(0), .right = fixed(0), .top = fixed(0), .bottom = fixed(0) }, .background = blue });
        }
        ui.write("aa", .{ .size = 20, .line_height = 20 });
    }
};

test "a box out of flow in an inline box is a containing block by its own box, not by its place on the line (css-position-3 §2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(OutOfLine, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    try testing.expectEqual(Rect{ .w = 50, .h = 80 }, (try driver.find(.{ .id = .named("out") })).rect);
    try testing.expectEqual(Rect{ .w = 50, .h = 80 }, (try driver.find(.{ .id = .named("inside") })).rect);
}

/// A relative inline box of `text` that ends in an absolute box as large as
/// its containing block, before `after`.
const EndsAtBreak = struct {
    pub const Props = struct { text: []const u8, after: []const u8 };

    pub fn render(_: *EndsAtBreak, ui: *Ui, props: Props) !void {
        const paragraph = ui.openParagraph(.{ .display = .block, .width = .fill }, .{});
        defer ui.closeParagraph(paragraph);
        ui.styleText(.{ .size = 20, .line_height = 20 });
        {
            const span = ui.open(.{ .id = .named("span"), .display = .@"inline", .position = .relative });
            defer ui.close(span);
            ui.write(props.text, .{});
            declare(ui, .{ .id = .named("inside"), .position = .absolute, .inset = &.{ .left = fixed(0), .right = fixed(0), .top = fixed(0), .bottom = fixed(0) }, .background = blue });
        }
        ui.write(props.after, .{});
    }
};

test "the containing block of an inline box ends at its end edge, before the line that a break after it starts (css-position-3 §2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    // A line feed ends the first line of the first, and that of the second wraps.
    for ([_]EndsAtBreak.Props{ .{ .text = "aaaa", .after = "\nb" }, .{ .text = "aaaa ", .after = "bbbb" } }) |props| {
        const driver = try harness.openWindow(EndsAtBreak, props, .{ .size = .{ .w = 60, .h = 200 } });
        try testing.expectEqual(Rect{ .w = 40, .h = 20 }, (try driver.find(.{ .id = .named("inside") })).rect);
    }
}

/// A scroll container that is `list` to a sheet, with an absolute box as large
/// as its containing block.
const InGutter = struct {
    pub const Props = struct {};

    pub fn render(_: *InGutter, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .display = .block, .position = .relative, .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .classes = &.{.named("list")} });
        defer ui.close(list);
        declare(ui, .{ .id = .named("inside"), .position = .absolute, .inset = &.{ .left = fixed(0), .right = fixed(0), .top = fixed(0), .bottom = fixed(0) } });
    }
};

test "the room that a scrollbar-gutter keeps is no part of a containing block (css-overflow-3 §5.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(InGutter, .{}, .{ .size = small.size, .sheet = ".list { overflow: hidden; scrollbar-gutter: stable }" });
    const room = scrollbar.gutterOf(.auto);
    try testing.expectEqual(Rect{ .w = 100 - room, .h = 50 }, (try driver.find(.{ .id = .named("inside") })).rect);
    try driver.window.setSheet(".list { overflow: auto; scrollbar-gutter: stable both-edges }", null);
    try driver.settle();
    try testing.expectEqual(Rect{ .x = room, .w = 100 - (2 * room), .h = 50 }, (try driver.find(.{ .id = .named("inside") })).rect);
    try driver.window.setSheet(".list { overflow: auto }", null);
    try driver.settle();
    try testing.expectEqual(Rect{ .w = 100, .h = 50 }, (try driver.find(.{ .id = .named("inside") })).rect);
}

test {
    _ = @import("sticky_test.zig");
    _ = @import("static_position_test.zig");
}
