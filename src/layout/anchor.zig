//! The boxes that css-anchor-position-1 places against other elements: which
//! element a name means, the order in which the boxes out of flow then lay out,
//! and the containing block, the lengths and the alignment that each takes from
//! its anchors. Only a tape whose sheet names an anchor comes here.
//!
//! The order is found as std/Build/Graph.zig's steps are, each after what it
//! depends on.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const layout = @import("../layout.zig");
const position = @import("position.zig");
const scene = @import("../scene.zig");
const scrollable_overflow = @import("../scene/scrollable_overflow.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const values = @import("../css/values.zig");
const Calculation = style.Calculation;
const Properties = style.anchor.Properties;

/// What the elements of a tape declare of their anchors, which the cascade
/// writes, and what layout takes from them. Every list keeps its capacity, so
/// that a steady frame allocates nothing.
pub const Declared = struct {
    gpa: Allocator,
    /// The elements that name themselves or a scope, or take something from an
    /// anchor, in declaration order.
    entries: std.ArrayList(Entry) = .empty,
    /// The entries of the restyle before, which `begin` keeps and
    /// `isUnchanged` compares.
    last: std.ArrayList(Entry) = .empty,
    /// Scratch of layout: the elements out of flow in the order they lay out,
    /// and which of them, by their index in `position.Scratch.outs`, it holds.
    order: std.ArrayList(u32) = .empty,
    listed: std.ArrayList(bool) = .empty,
    /// What the element that lays out now takes from its anchors.
    held: ?Held = null,

    pub fn deinit(declared: *Declared) void {
        const gpa = declared.gpa;
        declared.entries.deinit(gpa);
        declared.last.deinit(gpa);
        declared.order.deinit(gpa);
        declared.listed.deinit(gpa);
        declared.* = undefined;
    }

    /// Starts a restyle of the whole tape, which the cascade fills again in
    /// declaration order.
    pub fn begin(declared: *Declared) void {
        std.mem.swap(std.ArrayList(Entry), &declared.entries, &declared.last);
        declared.entries.clearRetainingCapacity();
    }

    /// Empties the entries, whose names point into a sheet that goes.
    pub fn forget(declared: *Declared) void {
        declared.entries.clearRetainingCapacity();
        declared.last.clearRetainingCapacity();
    }

    /// Whether the entries are those of the restyle before `begin`.
    pub fn isUnchanged(declared: *const Declared) bool {
        if (declared.entries.items.len != declared.last.items.len) return false;
        for (declared.entries.items, declared.last.items) |*a, *b| if (!a.eql(b)) return false;
        return true;
    }

    /// Makes `entry` the one of its element, or takes that away when nothing
    /// is in it. Returns whether that changed the entries.
    pub fn put(declared: *Declared, entry: Entry) Allocator.Error!bool {
        const items = declared.entries.items;
        const at = std.sort.lowerBound(Entry, items, entry.node, Entry.order);
        const is_held = at < items.len and items[at].node == entry.node;
        if (entry.isEmpty()) {
            if (is_held) _ = declared.entries.orderedRemove(at);
            return is_held;
        }
        if (!is_held) {
            try declared.entries.insert(declared.gpa, at, entry);
            return true;
        }
        if (items[at].eql(&entry)) return false;
        items[at] = entry;
        return true;
    }

    /// The entry of element `node`, or null when it has none.
    pub fn find(declared: *const Declared, node: u32) ?*const Entry {
        const at = std.sort.binarySearch(Entry, declared.entries.items, node, Entry.order) orelse return null;
        return &declared.entries.items[at];
    }

    /// Whether an element takes something from an anchor.
    pub fn isTaking(declared: *const Declared) bool {
        for (declared.entries.items) |*entry| if (entry.takes) return true;
        return false;
    }
};

/// What one element declares, whose names live as long as the sheet.
pub const Entry = struct {
    node: u32,
    /// Whether it asks something of an anchor.
    takes: bool = false,
    properties: Properties,

    pub fn isEmpty(entry: *const Entry) bool {
        const properties = &entry.properties;
        return !entry.takes and properties.anchor_name.len == 0 and properties.anchor_scope == .none and properties.position_anchor == .normal;
    }

    fn eql(a: *const Entry, b: *const Entry) bool {
        const x = &a.properties;
        const y = &b.properties;
        return a.node == b.node and a.takes == b.takes and std.meta.eql(x.position_area, y.position_area) and
            std.meta.eql(x.align_anchored, y.align_anchored) and std.meta.eql(x.justify_anchored, y.justify_anchored) and
            eqlNames(x.anchor_name, y.anchor_name) and eqlScope(x.anchor_scope, y.anchor_scope) and eqlDefault(x.position_anchor, y.position_anchor);
    }

    fn eqlNames(a: []const []const u8, b: []const []const u8) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
        return true;
    }

    fn eqlScope(a: style.anchor.Scope, b: style.anchor.Scope) bool {
        if (std.meta.activeTag(a) != b) return false;
        return a != .names or eqlNames(a.names, b.names);
    }

    fn eqlDefault(a: style.anchor.Default, b: style.anchor.Default) bool {
        if (std.meta.activeTag(a) != b) return false;
        return a != .name or std.mem.eql(u8, a.name, b.name);
    }

    fn order(node: u32, entry: Entry) std.math.Order {
        return std.math.order(node, entry.node);
    }
};

/// The sides of a box, as an inset names them.
const Side = enum { top, right, bottom, left };

/// Finds the anchors of the boxes out of flow of one tape, by the positions of
/// its last layout.
const Finder = struct {
    declared: *const Declared,
    scratch: *const position.Scratch,
    tape: *const Tape,
    parents: []const u32,
    ends: []const u32,
    /// How many device pixels make one pixel of layout.
    scale: f32,

    fn init(declared: *const Declared, scratch: *const position.Scratch, tape: *const Tape, scale: f32) Finder {
        const nodes = tape.nodes.slice();
        return .{ .declared = declared, .scratch = scratch, .tape = tape, .parents = nodes.items(.parent), .ends = nodes.items(.end), .scale = scale };
    }

    /// The default anchor element of `n` (§2.4), or null for none.
    fn defaultOf(finder: *const Finder, n: u32) ?u32 {
        const entry = finder.declared.find(n) orelse return null;
        const placed = finder.scratch.positionOf(n);
        if (placed != .absolute and placed != .fixed) return null;
        return switch (entry.properties.position_anchor) {
            .none => null,
            .normal => if (entry.properties.position_area != null) finder.implicitOf(n) else null,
            .auto => finder.implicitOf(n),
            .match_parent => {
                if (n == 0) return null;
                const found = finder.defaultOf(finder.parents[n]) orelse return null;
                return if (finder.isAcceptable(found, n)) found else null;
            },
            .name => |name| finder.named(n, name),
        };
    }

    /// The implicit anchor element of `n`, which a pseudo-element has in the
    /// element it is of (§2.4.1).
    fn implicitOf(finder: *const Finder, n: u32) ?u32 {
        if (Tape.generatedOf(finder.tape.nodes.slice(), n) == null) return null;
        const origin = finder.parents[n];
        return if (finder.isAcceptable(origin, n)) origin else null;
    }

    /// The element that `name` means to `n`: the last one of the tape that `n`
    /// may stand against (§2.3). The draft asks the elements around `n` first,
    /// which its tests and the browsers do not.
    fn named(finder: *const Finder, n: u32, name: []const u8) ?u32 {
        const scope = finder.scopeOf(n, name, false);
        var i = finder.declared.entries.items.len;
        while (i > 0) {
            i -= 1;
            const entry = &finder.declared.entries.items[i];
            if (finder.means(entry, n, name, scope)) return entry.node;
        }
        return null;
    }

    /// Whether `name` in the scope of element `scope` may mean the element of
    /// `entry` to `n`.
    fn means(finder: *const Finder, entry: *const Entry, n: u32, name: []const u8, scope: ?u32) bool {
        if (!style.anchor.isAmong(entry.properties.anchor_name, name)) return false;
        return finder.scopeOf(entry.node, name, true) == scope and finder.isAcceptable(entry.node, n);
    }

    /// The innermost element around `n`, or `n` itself where `is_inclusive`,
    /// whose `anchor-scope` holds `name` (§2.2). Two elements of one such
    /// element see the names of each other, and no others do.
    fn scopeOf(finder: *const Finder, n: u32, name: []const u8, is_inclusive: bool) ?u32 {
        var at = n;
        var is_asked = is_inclusive;
        while (true) {
            if (is_asked) if (finder.declared.find(at)) |entry| if (entry.properties.anchor_scope.holds(name)) return at;
            if (at == 0) return null;
            at = finder.parents[at];
            is_asked = true;
        }
    }

    /// Whether `n` may stand against `anchor`: whether that has a box, which
    /// is laid out before the one of `n` (§2.3).
    fn isAcceptable(finder: *const Finder, anchor: u32, n: u32) bool {
        if (finder.scratch.isHidden(finder.ends, anchor)) return false;
        if (position.rareLayoutOf(finder.tape, anchor).display == .contents) return false;
        const around = finder.containerOf(n);
        var at = anchor;
        while (true) {
            if (at != 0 and finder.scratch.positionOf(at).isOutOfFlow()) {
                const own = finder.containerOf(at);
                if (own == around) return at < n;
                at = own orelse return false;
            } else {
                if (at == 0) return around == null;
                at = finder.parents[at];
                if (at == around) return true;
            }
        }
    }

    fn containerOf(finder: *const Finder, n: u32) ?u32 {
        return position.containerAround(finder.scratch, finder.tape, n, finder.scratch.positionOf(n));
    }

    /// Where the box of anchor `n` is drawn in the plane of `container`, which
    /// holds the box that stands against it: around every fragment of it
    /// (§3.2).
    fn rectOf(finder: *const Finder, n: u32, container: ?u32) Rect {
        const rect = position.rectOverLines(finder.tape, n, finder.scale) orelse position.exactRectOf(finder.scratch, finder.tape, n);
        return scrollable_overflow.drawnRect(finder.tape, container orelse 0, n, rect);
    }

    /// The anchor that `function` of an element with the default anchor
    /// `default` names.
    fn of(finder: *const Finder, function: style.anchor.Function, n: u32, default: ?u32) ?u32 {
        return if (function.name) |name| finder.named(n, name) else default;
    }
};

/// The elements out of flow of `tape` in an order in which each comes after the
/// elements around it and after its anchors.
pub noinline fn sequence(declared: *Declared, scratch: *const position.Scratch, tape: *const Tape, scale: f32) Allocator.Error![]const u32 {
    const outs = scratch.outs.items;
    try declared.order.resize(declared.gpa, outs.len);
    declared.order.clearRetainingCapacity();
    try declared.listed.resize(declared.gpa, outs.len);
    @memset(declared.listed.items, false);
    const finder: Finder = .init(declared, scratch, tape, scale);
    for (outs, 0..) |_, i| list(declared, &finder, i);
    return declared.order.items;
}

/// Adds the element at `i` of the elements out of flow to `order`, after what
/// it depends on. It is marked first, so that a circle of anchors ends.
fn list(declared: *Declared, finder: *const Finder, i: usize) void {
    if (declared.listed.items[i]) return;
    declared.listed.items[i] = true;
    const n = finder.scratch.outs.items[i];
    listAround(declared, finder, finder.parents[n]);
    if (declared.find(n)) |entry| if (entry.takes) {
        const default = finder.defaultOf(n);
        if (default) |found| listAround(declared, finder, found);
        const record = position.rareLayoutOf(finder.tape, n);
        if (finder.tape.lengthsOf(&record)) |lengths| {
            var taken: Taken.Iterator = .{ .calculations = &lengths.calculations };
            while (taken.next()) |one| for (one.anchored.functions) |function| {
                if (finder.of(function, n, default)) |found| listAround(declared, finder, found);
            };
        }
    };
    declared.order.appendAssumeCapacity(n);
}

/// `list` for `n` and each element around it that is out of flow.
fn listAround(declared: *Declared, finder: *const Finder, n: u32) void {
    const outs = finder.scratch.outs.items;
    var at = n;
    while (at != 0) : (at = finder.parents[at]) {
        if (!finder.scratch.positionOf(at).isOutOfFlow()) continue;
        if (std.sort.binarySearch(u32, outs, at, orderU32)) |found| return list(declared, finder, found);
    }
}

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

/// A length of an element that takes some of it from an anchor.
const Taken = struct {
    of: Of,
    anchored: *const style.anchor.Anchored,

    const Of = union(enum) {
        size: style.Calculations.Name,
        margin: Side,
        inset: Side,
    };

    const Iterator = struct {
        calculations: *const style.Calculations,
        index: usize = 0,

        const all = list: {
            const sizes = std.enums.values(style.Calculations.Name);
            var made: [sizes.len + 8]Of = undefined;
            for (sizes, made[0..sizes.len]) |name, *one| one.* = .{ .size = name };
            for (std.enums.values(Side), 0..) |side, i| {
                made[sizes.len + i] = .{ .inset = side };
                made[sizes.len + 4 + i] = .{ .margin = side };
            }
            const final = made;
            break :list final;
        };

        fn next(it: *Iterator) ?Taken {
            while (it.index < all.len) {
                const one = all[it.index];
                it.index += 1;
                const calculation = switch (one) {
                    .size => |name| switch (name) {
                        inline else => |tag| @field(it.calculations, @tagName(tag)),
                    },
                    inline .margin, .inset => |side, tag| switch (side) {
                        inline else => |name| @field(@field(it.calculations, @tagName(tag)), @tagName(name)),
                    },
                } orelse continue;
                if (calculation.* == .anchored) return .{ .of = one, .anchored = &calculation.anchored };
            }
            return null;
        }
    };
};

/// Whether one of `calculations` takes a length from an anchor.
pub fn takesLength(calculations: *const style.Calculations) bool {
    var taken: Taken.Iterator = .{ .calculations = calculations };
    return taken.next() != null;
}

/// What an element out of flow takes from its anchors while it lays out.
pub const Held = struct {
    node: u32,
    /// Its containing block.
    block: Rect,
    /// How it is aligned across and down, or null where its own alignment
    /// says.
    aligned: [2]?Aligned = .{ null, null },
    /// What layout reads in the place of the sizes that take from anchors.
    sizes: [std.enums.values(style.Calculations.Name).len]values.Node = undefined,
    calculations: [std.enums.values(style.Calculations.Name).len]Calculation = undefined,
    /// What the element declared, which `release` puts back.
    inset: style.Inset,
    margin: style.Margin = .{},
    limits: [4]style.Length = @splat(.auto),
    extents: [2]style.Sizing,
    lengths: style.Lengths = .{},

    /// How far from the start of the containing block the border box goes
    /// along the axis that `axis` names, 0 for the one across, or null where
    /// its own alignment says.
    pub fn offset(held: *const Held, axis: u1, insets: [2]?f32, extent: f32, margins: [2]?f32) ?f32 {
        const aligned = held.aligned[axis] orelse return null;
        const size = if (axis == 0) held.block.w else held.block.h;
        return aligned.place(size, .{ insets[0] orelse 0, insets[1] orelse 0 }, extent, .{ margins[0] orelse 0, margins[1] orelse 0 });
    }
};

/// How an axis of an element between its insets is aligned, in lengths from the
/// start of its containing block.
const Aligned = struct {
    at: union(enum) {
        /// The part of the space left over that goes before it.
        share: f32,
        /// The place its middle goes to.
        middle: f32,
    },
    is_unsafe: bool = false,
    /// Whether its start is at the high end of the axis.
    is_reversed: bool = false,
    /// From where to where it may run past the space between its insets.
    limit: [2]f32,

    /// Where the border box goes, by css-align-3 §4.4.1.2.
    fn place(aligned: Aligned, size: f32, insets: [2]f32, extent: f32, margins: [2]f32) f32 {
        const outer = margins[0] + extent + margins[1];
        const low = insets[0];
        const high = size - insets[1];
        const asked = switch (aligned.at) {
            .share => |share| low + share * (high - low - outer),
            .middle => |middle| middle - outer / 2,
        };
        if (aligned.is_unsafe) return asked + margins[0];
        const least = @min(aligned.limit[0], low);
        const most = @max(aligned.limit[1], high);
        const at = if (outer <= high - low)
            @max(@min(asked, high - outer), low)
        else if (outer <= most - least)
            @max(@min(@max(@min(asked, low), high - outer), most - outer), least)
        else if (aligned.is_reversed) most - outer else least;
        return at + margins[0];
    }
};

test Aligned {
    const expectEqual = std.testing.expectEqual;
    const end: Aligned = .{ .at = .{ .share = 1 }, .limit = .{ -30, 100 } };
    // One that fits stays between its insets.
    try expectEqual(20, end.place(50, .{ 0, 10 }, 20, .{ 0, 0 }));
    // One that does not covers the space and stays in the limit.
    try expectEqual(-20, end.place(50, .{ 0, 0 }, 70, .{ 0, 0 }));
    try expectEqual(-30, end.place(50, .{ 0, 0 }, 90, .{ 0, 0 }));
    // One larger than the limit starts where that starts.
    try expectEqual(-30, end.place(50, .{ 0, 0 }, 200, .{ 0, 0 }));
    try expectEqual(-100, (Aligned{ .at = .{ .share = 1 }, .is_reversed = true, .limit = .{ -30, 100 } }).place(50, .{ 0, 0 }, 200, .{ 0, 0 }));
    // The middle of the margin box goes to that of the anchor.
    const middle: Aligned = .{ .at = .{ .middle = 10 }, .limit = .{ -30, 100 } };
    try expectEqual(4, middle.place(50, .{ 0, 0 }, 10, .{ 2, 4 }));
    try expectEqual(2, middle.place(50, .{ 0, 0 }, 30, .{ 2, 4 }));
    try expectEqual(-150, (Aligned{ .at = .{ .share = 1 }, .is_unsafe = true, .limit = .{ 0, 0 } }).place(50, .{ 0, 0 }, 200, .{ 0, 0 }));
}

/// Gives element `n` of `tape`, which is out of flow and lays out next, what it
/// takes from its anchors, and returns whether it takes anything, which
/// `release` then puts back.
pub noinline fn hold(declared: *Declared, scratch: *position.Scratch, tape: *Tape, n: u32, space: layout.Space) bool {
    const entry = declared.find(n) orelse return false;
    if (!entry.takes) return false;
    const placed = scratch.positionOf(n);
    if (placed != .absolute and placed != .fixed) return false;
    const finder: Finder = .init(declared, scratch, tape, space.scale);
    const nodes = tape.nodes.slice();
    const default = finder.defaultOf(n);
    const container = position.containerAround(scratch, tape, n, placed);
    var outer = position.areaBlockOf(scratch, tape, n, space);
    // A grid container that gives the box an area holds it too.
    var limit = if (container) |around| scene.hull(outer, position.paddingBoxOf(tape, around)) else outer;
    if (default != null) if (container) |around| if (scrolledBlockOf(tape, around, space.scale)) |whole| {
        outer = whole;
        limit = whole;
    };
    const record = &scratch.records.items[scratch.index.items[n]];
    const reversed: Reversed = .{
        .container = tape.isRightToLeft(container orelse 0),
        .self = position.rareLayoutOf(tape, n).is_rtl,
    };
    const properties = &entry.properties;
    const anchored: ?Rect = if (default) |found| finder.rectOf(found, container) else null;
    declared.held = .{ .node = n, .block = outer, .inset = record.inset, .extents = .{ nodes.items(.layout)[n].width, nodes.items(.layout)[n].height } };
    const held = &declared.held.?;
    const area: ?[2]style.anchor.Area.Span = spans: {
        const around = anchored orelse break :spans null;
        const found = properties.position_area orelse break :spans null;
        const across = found.across.physical(reversed.container, reversed.self);
        const down = found.down.physical(false, false);
        held.block.x, held.block.w = trackOf(across, .{ outer.x, outer.w }, .{ around.x, around.w });
        held.block.y, held.block.h = trackOf(down, .{ outer.y, outer.h }, .{ around.y, around.h });
        break :spans .{ across, down };
    };

    const query: Query = .{ .finder = &finder, .n = n, .default = default, .container = container, .block = held.block, .reversed = reversed };
    const flexbox = if (position.rareRecordOf(tape, n)) |i| &tape.rare_layouts.items[i] else null;
    if (flexbox) |own| {
        held.margin = own.margin;
        held.limits = .{ own.min_width, own.max_width, own.min_height, own.max_height };
        if (own.lengths != Tape.RareLayout.none) {
            const lengths = &tape.layout_scratch.?.lengths.items[own.lengths];
            held.lengths = lengths.*;
            take(&query, held, lengths, record, own, &nodes.items(.layout)[n]);
        }
    }

    const alignments: [2]style.anchor.Alignment = .{ properties.justify_anchored, properties.align_anchored };
    for (0..2) |axis| {
        const is_centered = anchored != null and alignments[axis].keyword == .anchor_center;
        if (area == null and !is_centered) continue;
        const insets: [2]*style.Length = if (axis == 0) .{ &record.inset.left, &record.inset.right } else .{ &record.inset.top, &record.inset.bottom };
        const was_auto: [2]bool = .{ insets[0].* == .auto, insets[1].* == .auto };
        // An `auto` inset is 0, and so is such a margin (§3.1 and §4.2).
        for (insets) |inset| if (inset.* == .auto) {
            inset.* = .zero;
        };
        if (flexbox) |own| {
            const margins: [2]*style.Length = if (axis == 0) .{ &own.margin.left, &own.margin.right } else .{ &own.margin.top, &own.margin.bottom };
            for (margins) |margin| if (margin.* == .auto) {
                margin.* = .zero;
            };
        }
        const around = anchored.?;
        const block_start = if (axis == 0) held.block.x else held.block.y;
        var aligned = alignedBy(alignments[axis], if (area) |spans| spans[axis] else .all, was_auto, .{
            .container = axis == 0 and reversed.container,
            .self = axis == 0 and reversed.self,
        }, if (axis == 0) around.x + around.w / 2 - block_start else around.y + around.h / 2 - block_start) orelse continue;
        aligned.limit = if (axis == 0) .{ limit.x - block_start, limit.x + limit.w - block_start } else .{ limit.y - block_start, limit.y + limit.h - block_start };
        // A box that a scroll container holds may run past it where that
        // scrolls to, and a `fixed` one over all that scrolls (css-align-3
        // §4.4.1.2).
        if (if (container) |c| isScrollContainer(tape, c) else scratch.viewport == null) {
            if (placed == .absolute) {
                if (axis == 0 and reversed.container) aligned.limit[0] = -std.math.inf(f32) else aligned.limit[1] = std.math.inf(f32);
            } else if (alignments[axis].overflow == .auto and default != null and container == null) {
                const reach = reachOf(tape);
                const ends: [2]f32 = if (axis == 0) .{ reach.x - block_start, reach.x + reach.w - block_start } else .{ reach.y - block_start, reach.y + reach.h - block_start };
                aligned.limit = .{ @min(aligned.limit[0], ends[0]), @max(aligned.limit[1], ends[1]) };
            }
        }
        held.aligned[axis] = aligned;
    }
    return true;
}

/// Puts back what `hold` changed of what element `n` declared.
pub noinline fn release(declared: *Declared, scratch: *position.Scratch, tape: *Tape, n: u32) void {
    const held = &declared.held.?;
    assert(held.node == n);
    scratch.records.items[scratch.index.items[n]].inset = held.inset;
    const own = &tape.nodes.items(.layout)[n];
    own.width, own.height = held.extents;
    if (position.rareRecordOf(tape, n)) |i| {
        const flexbox = &tape.rare_layouts.items[i];
        flexbox.margin = held.margin;
        flexbox.min_width, flexbox.max_width, flexbox.min_height, flexbox.max_height = held.limits;
        if (flexbox.lengths != Tape.RareLayout.none) tape.layout_scratch.?.lengths.items[flexbox.lengths] = held.lengths;
    }
    declared.held = null;
}

/// Whether the text of the containing block and of the element runs from right
/// to left.
const Reversed = struct { container: bool, self: bool };

/// Writes into the records of an element each length it takes from an anchor.
/// One that finds no anchor and has no fallback leaves the property at its
/// initial value (§3.2.1).
fn take(query: *const Query, held: *Held, lengths: *style.Lengths, record: *Tape.Position, flexbox: *Tape.RareLayout, own: *Tape.Layout) void {
    var taken: Taken.Iterator = .{ .calculations = &held.lengths.calculations };
    while (taken.next()) |one| {
        const found = query.resolve(one);
        switch (one.of) {
            inline .margin, .inset => |side, tag| switch (side) {
                inline else => |name| {
                    const field = if (tag == .margin) &@field(flexbox.margin, @tagName(name)) else &@field(record.inset, @tagName(name));
                    field.* = if (found) |length| .{ .fixed = length } else if (tag == .margin) .zero else .auto;
                    @field(@field(lengths, @tagName(tag)), @tagName(name)) = 0;
                    @field(@field(lengths.calculations, @tagName(tag)), @tagName(name)) = null;
                },
            },
            .size => |name| switch (name) {
                .basis => {},
                inline else => |tag| {
                    const calculation = &@field(lengths.calculations, @tagName(tag));
                    if (found) |length| {
                        const i = @backingInt(name);
                        held.sizes[i] = .{ .tag = .value, .value = .init(length, .px) };
                        held.calculations[i] = .{ .nodes = held.sizes[i..][0..1] };
                        calculation.* = &held.calculations[i];
                    } else {
                        calculation.* = null;
                        @field(lengths, @tagName(tag)) = 0;
                        const field = if (tag == .width or tag == .height) &@field(own, @tagName(tag)) else &@field(flexbox, @tagName(tag));
                        field.* = .auto;
                    }
                },
            },
        }
    }
}

/// What asks the anchors of element `n` for lengths.
const Query = struct {
    finder: *const Finder,
    n: u32,
    default: ?u32,
    /// The element that makes the containing block of `n`, or null for the
    /// window, and that block.
    container: ?u32,
    block: Rect,
    reversed: Reversed,

    /// The length that `taken` comes to, or null where it finds no anchor.
    fn resolve(query: *const Query, taken: Taken) ?f32 {
        var lengths: [values.max_nodes]?f32 = undefined;
        const functions = taken.anchored.functions;
        for (functions, lengths[0..functions.len]) |function, *length| length.* = query.lengthOf(function, taken.of);
        var buffer: [values.max_nodes]values.Node = undefined;
        const calculation = taken.anchored.resolved(lengths[0..functions.len], &buffer) orelse return null;
        const is_across = switch (taken.of) {
            .size => |name| isAcross(name),
            .inset => |side| side == .left or side == .right,
            .margin => true,
        };
        return calculation.resolve(if (is_across) query.block.w else query.block.h, 0);
    }

    fn isAcross(name: style.Calculations.Name) bool {
        return switch (name) {
            .width, .min_width, .max_width, .basis => true,
            .height, .min_height, .max_height => false,
        };
    }

    fn lengthOf(query: *const Query, function: style.anchor.Function, of: Taken.Of) ?f32 {
        const found = query.finder.of(function, query.n, query.default) orelse return null;
        const rect = query.finder.rectOf(found, query.container);
        switch (function.takes) {
            .size => |dimension| {
                const is_across = switch (dimension) {
                    .width, .@"inline", .self_inline => true,
                    .height, .block, .self_block => false,
                    .own => switch (of) {
                        .size => |name| isAcross(name),
                        .margin, .inset => |side| side == .left or side == .right,
                    },
                };
                return if (is_across) rect.w else rect.h;
            },
            .side => |side| return query.sideOf(side, of.inset, rect),
        }
    }

    /// How far `side` of the anchor at `rect` is from the edge of the
    /// containing block that inset `inset` measures from (§3.2), or null for a
    /// side of the other axis.
    fn sideOf(query: *const Query, side: style.anchor.Side, inset: Side, rect: Rect) ?f32 {
        const is_across = inset == .left or inset == .right;
        const is_low = inset == .left or inset == .top;
        const edges: [2]f32 = if (is_across) .{ rect.x - query.block.x, rect.x + rect.w - query.block.x } else .{ rect.y - query.block.y, rect.y + rect.h - query.block.y };
        const is_reversed = is_across and query.reversed.container;
        const is_self_reversed = is_across and query.reversed.self;
        const at = switch (side) {
            .inside => edges[@intFromBool(!is_low)],
            .outside => edges[@intFromBool(is_low)],
            .left, .right => if (is_across) edges[@intFromBool(side == .right)] else return null,
            .top, .bottom => if (!is_across) edges[@intFromBool(side == .bottom)] else return null,
            .start => edges[@intFromBool(is_reversed)],
            .end => edges[@intFromBool(!is_reversed)],
            .self_start => edges[@intFromBool(is_self_reversed)],
            .self_end => edges[@intFromBool(!is_self_reversed)],
            .share => |share| edges[0] + (edges[1] - edges[0]) * (if (is_reversed) 1 - share else share),
        };
        if (is_low) return at;
        return (if (is_across) query.block.w else query.block.h) - at;
    }
};

/// The start and the length of the tracks that `span` holds of an axis whose
/// containing block and whose anchor start and are long as `outer` and
/// `around` say (§3.1.1).
fn trackOf(span: style.anchor.Area.Span, outer: [2]f32, around: [2]f32) [2]f32 {
    const lines: [4]f32 = .{ @min(outer[0], around[0]), around[0], around[0] + around[1], @max(outer[0] + outer[1], around[0] + around[1]) };
    const from: usize, const to: usize = switch (span) {
        .start => .{ 0, 1 },
        .center => .{ 1, 2 },
        .end => .{ 2, 3 },
        .to_start => .{ 0, 2 },
        .to_end => .{ 1, 3 },
        .all => .{ 0, 3 },
    };
    return .{ lines[from], lines[to] - lines[from] };
}

/// How `alignment` aligns a box in the tracks `span`, whose insets were `auto`
/// as `was_auto` says and whose anchor has its middle at `middle`, or null for
/// a box that stretches. `limit` is the caller's to set.
fn alignedBy(alignment: style.anchor.Alignment, span: style.anchor.Area.Span, was_auto: [2]bool, reversed: Reversed, middle: f32) ?Aligned {
    const start: f32 = if (reversed.container) 1 else 0;
    const self_start: f32 = if (reversed.self) 1 else 0;
    var made: Aligned = .{ .at = undefined, .is_unsafe = alignment.overflow == .unsafe, .is_reversed = reversed.container, .limit = undefined };
    made.at = switch (alignment.keyword) {
        .stretch => return null,
        // The side towards the anchor, or the one with the only inset
        // (§4.1).
        .auto, .normal => if (was_auto[0] != was_auto[1]) one: {
            made.is_unsafe = true;
            break :one .{ .share = if (was_auto[0]) 1 else 0 };
        } else switch (span) {
            .center => .{ .share = 0.5 },
            .all => .{ .middle = middle },
            .start, .to_start => .{ .share = 1 },
            .end, .to_end => .{ .share = 0 },
        },
        .anchor_center => .{ .middle = middle },
        .center => .{ .share = 0.5 },
        .start => .{ .share = start },
        .end => .{ .share = 1 - start },
        .self_start => .{ .share = self_start },
        .self_end => .{ .share = 1 - self_start },
        .left => .{ .share = 0 },
        .right => .{ .share = 1 },
    };
    return made;
}

/// Whether element `n` of `tape` is a scroll container.
fn isScrollContainer(tape: *const Tape, n: u32) bool {
    return tape.nodes.items(.layout)[n].scroll != .none or position.rareLayoutOf(tape, n).context == .scroll_container;
}

/// What the children of the root of `tape` cover.
fn reachOf(tape: *const Tape) Rect {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    var reach = rects[0];
    var child: u32 = 1;
    while (child < ends[0]) : (child = ends[child]) reach = scene.hull(reach, rects[child]);
    return reach;
}

/// The scrollable containing block that element `n` makes as a scroll
/// container: the whole area it scrolls over, or null for another element.
fn scrolledBlockOf(tape: *const Tape, n: u32, scale: f32) ?Rect {
    if (!isScrollContainer(tape, n)) return null;
    return scrollable_overflow.flowRectOf(tape, n, position.paddingBoxOf(tape, n), scale);
}

test {
    _ = Declared;
}
