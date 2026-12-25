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
const visibility = @import("../visibility.zig");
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
    /// The positions that the elements try past the one they declare, of which
    /// each entry names a run.
    options: std.ArrayList(Option) = .empty,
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
        declared.options.deinit(gpa);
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
        declared.options.clearRetainingCapacity();
    }

    /// Adds `entry`, whose element comes after those before it, with the
    /// positions `options`. An element that declares what it did before keeps
    /// the position it took (§6.5.1).
    pub fn append(declared: *Declared, entry: Entry, options: []const Option) Allocator.Error!void {
        var added = entry;
        added.first = @intCast(declared.options.items.len);
        added.count = @intCast(options.len);
        if (options.len != 0) for (declared.last.items) |*before| {
            if (before.key != entry.key) continue;
            if (before.hash == entry.hash) added.chosen = before.chosen;
            break;
        };
        try declared.options.appendSlice(declared.gpa, options);
        try declared.entries.append(declared.gpa, added);
    }

    /// Empties the entries, whose names point into a sheet that goes.
    pub fn forget(declared: *Declared) void {
        declared.entries.clearRetainingCapacity();
        declared.options.clearRetainingCapacity();
        declared.last.clearRetainingCapacity();
    }

    /// Whether the entries are those of the restyle before `begin`.
    pub fn isUnchanged(declared: *const Declared) bool {
        if (declared.entries.items.len != declared.last.items.len) return false;
        for (declared.entries.items, declared.last.items) |*a, *b| if (!a.eql(b)) return false;
        return true;
    }

    /// Makes `entry` the one of its element, with the positions `options`, or
    /// takes that away when nothing is in it. Returns whether that changed the
    /// entries.
    pub fn put(declared: *Declared, entry: Entry, options: []const Option) Allocator.Error!bool {
        const at = std.sort.lowerBound(Entry, declared.entries.items, entry.node, Entry.order);
        const is_held = at < declared.entries.items.len and declared.entries.items[at].node == entry.node;
        if (entry.isEmpty()) {
            if (is_held) {
                try declared.replaceOptions(at, &.{});
                _ = declared.entries.orderedRemove(at);
            }
            return is_held;
        }
        if (is_held and declared.entries.items[at].eql(&entry)) return false;
        if (!is_held) try declared.entries.insert(declared.gpa, at, .{ .node = entry.node, .key = entry.key, .properties = .{}, .first = @intCast(declared.options.items.len) });
        try declared.replaceOptions(at, options);
        const slot = &declared.entries.items[at];
        const first = slot.first;
        slot.* = entry;
        slot.first = first;
        slot.count = @intCast(options.len);
        return true;
    }

    /// Puts `options` in the place of those of the entry at `at`.
    fn replaceOptions(declared: *Declared, at: usize, options: []const Option) Allocator.Error!void {
        const own = &declared.entries.items[at];
        try declared.options.replaceRange(declared.gpa, own.first, own.count, options);
        for (declared.entries.items) |*entry| {
            if (entry.first > own.first) entry.first = entry.first - own.count + @as(u32, @intCast(options.len));
        }
        own.count = @intCast(options.len);
    }

    /// The positions that `entry` tries past the one it declares.
    pub fn optionsOf(declared: *const Declared, entry: *const Entry) []const Option {
        return declared.options.items[entry.first..][0..entry.count];
    }

    /// The entry of element `node`, or null when it has none.
    pub fn find(declared: *const Declared, node: u32) ?*const Entry {
        const at = std.sort.binarySearch(Entry, declared.entries.items, node, Entry.order) orelse return null;
        return &declared.entries.items[at];
    }

    fn findMutable(declared: *Declared, node: u32) ?*Entry {
        const at = std.sort.binarySearch(Entry, declared.entries.items, node, Entry.order) orelse return null;
        return &declared.entries.items[at];
    }

    /// Whether an element takes something from an anchor, or tries more than
    /// one position.
    pub fn isTaking(declared: *const Declared) bool {
        for (declared.entries.items) |*entry| if (entry.takes) return true;
        return false;
    }
};

/// What one element declares, whose names live as long as the sheet.
pub const Entry = struct {
    node: u32,
    /// What names its element across the runs of a body.
    key: Tape.Key,
    /// Whether it asks something of an anchor, or tries more than one
    /// position.
    takes: bool = false,
    properties: Properties,
    /// Its run of `Declared.options`.
    first: u32 = 0,
    count: u32 = 0,
    /// A hash of all its positions, or 0 where it tries none.
    hash: u64 = 0,
    /// The position that the last layout gave it, 0 for the one it declares
    /// and one more than its place among its options for another, or null
    /// before the first layout.
    chosen: ?u8 = null,
    /// Whether `position-visibility` hides it, by the last layout.
    is_hidden: bool = false,

    pub fn isEmpty(entry: *const Entry) bool {
        const properties = &entry.properties;
        return !entry.takes and properties.anchor_name.len == 0 and properties.anchor_scope == .none and properties.position_anchor == .normal;
    }

    fn eql(a: *const Entry, b: *const Entry) bool {
        const x = &a.properties;
        const y = &b.properties;
        return a.node == b.node and a.key == b.key and a.takes == b.takes and a.hash == b.hash and std.meta.eql(x.position_area, y.position_area) and
            std.meta.eql(x.position_visibility, y.position_visibility) and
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

/// A position that an element tries: that of its `@position-try` rule, or the
/// one it declares, with an area of its own or turned by flips (§6.1).
pub const Option = struct {
    placement: ?Placement = null,
    area: ?style.anchor.Area = null,
    flips: style.anchor.Flips = .none,

    /// The position over `own`, the one its element declares, in a containing
    /// block that reads from right to left where `is_reversed`.
    fn over(option: *const Option, own: *const Placement, is_reversed: bool) Placement {
        var made = if (option.placement) |*found| found.* else own.*;
        if (option.area) |area| made.position_area = area;
        for (option.flips.items) |flip| made.mirror(.of(flip orelse break, is_reversed));
        return made;
    }
};

/// Where and how large an element asks to be: the properties that a
/// `@position-try` rule may set (§6.4), as the records of a tape hold them.
pub const Placement = struct {
    inset: style.Inset = .{},
    margin: style.Margin = .{},
    width: style.Sizing = .auto,
    height: style.Sizing = .auto,
    min_width: style.Length = .auto,
    max_width: style.Length = .auto,
    min_height: style.Length = .auto,
    max_height: style.Length = .auto,
    lengths: style.Lengths = .{},
    position_anchor: style.anchor.Default = .normal,
    position_area: ?style.anchor.Area = null,
    /// How it is aligned across and down.
    alignments: [2]style.anchor.Alignment = @splat(.{}),
    /// What turned it, in order, which the functions of its insets have still
    /// to follow.
    mirrors: [std.enums.values(style.anchor.Flip).len]?Mirror = @splat(null),

    /// The one that element `n` of `tape` declares.
    fn of(scratch: *const position.Scratch, tape: *const Tape, n: u32, properties: *const Properties) Placement {
        const own = tape.nodes.items(.layout)[n];
        var made: Placement = .{
            .inset = scratch.records.items[scratch.index.items[n]].inset,
            .width = own.width,
            .height = own.height,
            .position_anchor = properties.position_anchor,
            .position_area = properties.position_area,
            .alignments = .{ properties.justify_anchored, properties.align_anchored },
        };
        if (position.rareRecordOf(tape, n)) |i| {
            const record = &tape.rare_layouts.items[i];
            made.margin = record.margin;
            inline for (limits) |name| @field(made, name) = @field(record, name);
            if (tape.lengthsOf(record)) |lengths| made.lengths = lengths.*;
        }
        return made;
    }

    /// Writes it into the records of element `n` of `tape`.
    fn write(placement: *const Placement, scratch: *position.Scratch, tape: *Tape, n: u32) void {
        scratch.records.items[scratch.index.items[n]].inset = placement.inset;
        const own = &tape.nodes.items(.layout)[n];
        own.width = placement.width;
        own.height = placement.height;
        const record = &tape.rare_layouts.items[position.rareRecordOf(tape, n) orelse return];
        record.margin = placement.margin;
        inline for (limits) |name| @field(record, name) = @field(placement, name);
        if (record.lengths == Tape.RareLayout.none) return;
        const kept = tape.layout_scratch.?;
        kept.lengths.items[record.lengths] = placement.lengths;
        // What only a fallback calculates is to be looked for too.
        if (placement.lengths.calculations.isAny()) kept.has_calculation = true;
        const ratio = if (record.aspect_ratio == Tape.RareLayout.calculated_ratio) 0 else record.aspect_ratio;
        record.aspect_ratio = placement.lengths.markRatio(ratio);
    }

    const limits = .{ "min_width", "max_width", "min_height", "max_height" };

    /// Turns it as `way` says (§6.5.2).
    fn mirror(placement: *Placement, way: Mirror) void {
        switch (way) {
            .across => placement.swapSides("left", "right"),
            .down => placement.swapSides("top", "bottom"),
            .diagonal => {
                placement.swapSides("top", "left");
                placement.swapSides("bottom", "right");
            },
            .antidiagonal => {
                placement.swapSides("top", "right");
                placement.swapSides("bottom", "left");
            },
        }
        if (way.swapsAxes()) {
            std.mem.swap(style.Sizing, &placement.width, &placement.height);
            std.mem.swap(style.Length, &placement.min_width, &placement.min_height);
            std.mem.swap(style.Length, &placement.max_width, &placement.max_height);
            const lengths = &placement.lengths;
            inline for (.{ .{ "width", "height" }, .{ "min_width", "min_height" }, .{ "max_width", "max_height" } }) |pair| {
                std.mem.swap(f32, &@field(lengths, pair[0]), &@field(lengths, pair[1]));
                std.mem.swap(?*const Calculation, &@field(lengths.calculations, pair[0]), &@field(lengths.calculations, pair[1]));
            }
            std.mem.swap(bool, &lengths.is_width_calc_size, &lengths.is_height_calc_size);
            std.mem.swap(style.anchor.Alignment, &placement.alignments[0], &placement.alignments[1]);
        }
        for (&placement.alignments, 0..) |*alignment, axis| alignment.keyword = way.turnKeyword(alignment.keyword, axis == 0);
        if (placement.position_area) |*area| {
            if (way.swapsAxes()) std.mem.swap(style.anchor.Area.Tracks, &area.across, &area.down);
            if (way == .across) area.across.span = area.across.span.opposite();
            if (way == .down) area.down.span = area.down.span.opposite();
            if (way == .antidiagonal) for ([_]*style.anchor.Area.Tracks{ &area.across, &area.down }) |tracks| {
                if (tracks.by == .physical) tracks.span = tracks.span.opposite();
            };
        }
        for (&placement.mirrors) |*slot| {
            if (slot.* != null) continue;
            slot.* = way;
            break;
        }
    }

    fn swapSides(placement: *Placement, comptime a: []const u8, comptime b: []const u8) void {
        const lengths = &placement.lengths;
        inline for (.{ &placement.inset, &placement.margin, &lengths.inset, &lengths.margin, &lengths.calculations.inset, &lengths.calculations.margin }) |sides| {
            const first = &@field(sides, a);
            std.mem.swap(@TypeOf(first.*), first, &@field(sides, b));
        }
    }

    /// `side`, which a function of an inset along the axis `is_across` names, as
    /// it stood before the placement was turned, on the axis where the inset
    /// is now.
    fn turnedSide(placement: *const Placement, side: style.anchor.Side, is_across: bool) style.anchor.Side {
        var on_across = is_across;
        for (placement.mirrors) |way| if ((way orelse break).swapsAxes()) {
            on_across = !on_across;
        };
        var turned = side;
        for (placement.mirrors) |way| {
            turned = (way orelse break).turnSide(turned, on_across);
            if (way.?.swapsAxes()) on_across = !on_across;
        }
        return turned;
    }

    /// `dimension`, which a function names, as `turnedSide` turns a side.
    fn turnedDimension(placement: *const Placement, dimension: style.anchor.Dimension) style.anchor.Dimension {
        var turned = dimension;
        for (placement.mirrors) |way| if ((way orelse break).swapsAxes()) {
            turned = switch (turned) {
                .own => .own,
                .width => .height,
                .height => .width,
                .block => .@"inline",
                .@"inline" => .block,
                .self_block => .self_inline,
                .self_inline => .self_block,
            };
        };
        return turned;
    }
};

/// The line that a flip mirrors a box across (§6.1).
const Mirror = enum {
    /// Its left side becomes its right.
    across,
    /// Its top becomes its bottom.
    down,
    /// Its left side becomes its top.
    diagonal,
    /// Its right side becomes its top.
    antidiagonal,

    fn of(flip: style.anchor.Flip, is_reversed: bool) Mirror {
        return switch (flip) {
            .x, .@"inline" => .across,
            .y, .block => .down,
            // The start of the text becomes the start of the blocks.
            .start => if (is_reversed) .antidiagonal else .diagonal,
        };
    }

    fn swapsAxes(way: Mirror) bool {
        return way == .diagonal or way == .antidiagonal;
    }

    fn turnSide(way: Mirror, side: style.anchor.Side, is_across: bool) style.anchor.Side {
        return switch (way) {
            .across, .down => if ((way == .across) != is_across) side else switch (side) {
                .inside => .inside,
                .outside => .outside,
                .top => .bottom,
                .bottom => .top,
                .left => .right,
                .right => .left,
                .start => .end,
                .end => .start,
                .self_start => .self_end,
                .self_end => .self_start,
                .share => |share| .{ .share = 1 - share },
            },
            .diagonal => switch (side) {
                .top => .left,
                .left => .top,
                .bottom => .right,
                .right => .bottom,
                else => side,
            },
            .antidiagonal => switch (side) {
                .top => .right,
                .right => .top,
                .bottom => .left,
                .left => .bottom,
                else => side,
            },
        };
    }

    /// `keyword`, which aligns a box across where `is_across`, once the box is
    /// turned and has it on that axis.
    fn turnKeyword(way: Mirror, keyword: style.anchor.Alignment.Keyword, is_across: bool) style.anchor.Alignment.Keyword {
        return switch (way) {
            .across, .down => if ((way == .across) != is_across) keyword else switch (keyword) {
                .start => .end,
                .end => .start,
                .self_start => .self_end,
                .self_end => .self_start,
                .left => .right,
                .right => .left,
                else => keyword,
            },
            // Down, no keyword names a side.
            .diagonal => switch (keyword) {
                .left => .self_start,
                .right => .self_end,
                else => keyword,
            },
            .antidiagonal => switch (keyword) {
                .left => .self_end,
                .right => .self_start,
                else => keyword,
            },
        };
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

    /// The default anchor element of `n` (§2.4), whose `position-anchor` is
    /// `default` and which has an area where `has_area`, or null for none.
    fn defaultOf(finder: *const Finder, n: u32, default: style.anchor.Default, has_area: bool) ?u32 {
        const placed = finder.scratch.positionOf(n);
        if (placed != .absolute and placed != .fixed) return null;
        return switch (default) {
            .none => null,
            .normal => if (has_area) finder.implicitOf(n) else null,
            .auto => finder.implicitOf(n),
            .match_parent => {
                if (n == 0) return null;
                const parent = finder.parents[n];
                const properties = (finder.declared.find(parent) orelse return null).properties;
                const found = finder.defaultOf(parent, properties.position_anchor, properties.position_area != null) orelse return null;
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
        const record = position.rareLayoutOf(finder.tape, n);
        const properties = &entry.properties;
        listAnchors(declared, finder, n, properties.position_anchor, properties.position_area != null, if (finder.tape.lengthsOf(&record)) |lengths| &lengths.calculations else null);
        for (declared.optionsOf(entry)) |*option| {
            const placement = if (option.placement) |*found| found else {
                if (option.area != null) listAnchors(declared, finder, n, properties.position_anchor, true, null);
                continue;
            };
            listAnchors(declared, finder, n, placement.position_anchor, placement.position_area != null, &placement.lengths.calculations);
        }
    };
    declared.order.appendAssumeCapacity(n);
}

/// `listAround` for the default anchor of `n`, which `anchor` and `has_area`
/// give, and for those that `calculations` take from.
fn listAnchors(declared: *Declared, finder: *const Finder, n: u32, anchor: style.anchor.Default, has_area: bool, calculations: ?*const style.Calculations) void {
    const default = finder.defaultOf(n, anchor, has_area);
    if (default) |found| listAround(declared, finder, found);
    var taken: Taken.Iterator = .{ .calculations = calculations orelse return };
    while (taken.next()) |one| for (one.anchored.functions) |function| {
        if (finder.of(function, n, default)) |found| listAround(declared, finder, found);
    };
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

/// What an element out of flow takes from its anchors while it lays out in one
/// of its positions.
pub const Held = struct {
    node: u32,
    /// Its containing block.
    block: Rect,
    /// How it is aligned across and down.
    ways: [2]Way = .{ .own, .own },
    /// The position, with what the anchors give in the place of what it takes
    /// from them.
    placement: Placement,
    /// What layout reads in the place of the sizes that take from anchors.
    sizes: [std.enums.values(style.Calculations.Name).len]values.Node = undefined,
    calculations: [std.enums.values(style.Calculations.Name).len]Calculation = undefined,
    /// Its default anchor, or null for none, and whether it takes something
    /// from that.
    default: ?u32,
    needs_default: bool = false,
    /// What the element declared, which `release` puts back.
    declared: Placement,

    const Way = union(enum) {
        /// As its records say.
        own,
        /// It fills the space between its insets.
        fills,
        aligned: Aligned,
    };

    /// Whether the element fills the space between its insets along the axis
    /// that `axis` names, 0 for the one across, where its records say `own`.
    pub fn isFilling(held: *const Held, axis: u1, own: bool) bool {
        return switch (held.ways[axis]) {
            .own => own,
            .fills => true,
            .aligned => false,
        };
    }

    /// How far from the start of the containing block the border box goes
    /// along the axis that `axis` names, or null where its records say.
    pub fn offset(held: *const Held, axis: u1, insets: [2]?f32, extent: f32, margins: [2]?f32) ?f32 {
        const aligned = switch (held.ways[axis]) {
            .aligned => |*aligned| aligned,
            else => return null,
        };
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

/// Whether element `n` of `tape` takes something from an anchor or tries more
/// than one position, for which `hold` then has to be called.
pub fn isHeld(declared: *const Declared, scratch: *const position.Scratch, n: u32) bool {
    const entry = declared.find(n) orelse return false;
    return entry.takes and switch (scratch.positionOf(n)) {
        .absolute, .fixed => true,
        else => false,
    };
}

/// Gives element `n` of `tape`, of which `isHeld` holds and which lays out
/// next, its position `option`, 0 for the one it declares and one more than its
/// place among its options for another, with what that takes from its anchors.
/// `release` puts back what it declared.
pub noinline fn hold(declared: *Declared, scratch: *position.Scratch, tape: *Tape, n: u32, space: layout.Space, option: u8) void {
    const entry = declared.find(n).?;
    const placed = scratch.positionOf(n);
    const finder: Finder = .init(declared, scratch, tape, space.scale);
    const container = position.containerAround(scratch, tape, n, placed);
    const reversed: Reversed = .{
        .container = tape.isRightToLeft(container orelse 0),
        .self = position.rareLayoutOf(tape, n).is_rtl,
    };
    const own: Placement = .of(scratch, tape, n, &entry.properties);
    // `areaBlockOf` gives the block of what is held where something is.
    var outer = position.areaBlockOf(scratch, tape, n, space);
    declared.held = .{
        .node = n,
        .block = undefined,
        .default = undefined,
        .placement = if (option == 0) own else declared.optionsOf(entry)[option - 1].over(&own, reversed.container),
        .declared = own,
    };
    const held = &declared.held.?;
    const placement = &held.placement;
    const default = finder.defaultOf(n, placement.position_anchor, placement.position_area != null);
    held.default = default;
    held.needs_default = placement.position_area != null or placement.alignments[0].keyword == .anchor_center or placement.alignments[1].keyword == .anchor_center;
    // A grid container that gives the box an area holds it too.
    var limit = if (container) |around| scene.hull(outer, position.paddingBoxOf(tape, around)) else outer;
    if (default != null) if (container) |around| if (scrolledBlockOf(tape, around, space.scale)) |whole| {
        outer = whole;
        limit = whole;
    };
    const anchored: ?Rect = if (default) |found| finder.rectOf(found, container) else null;
    held.block = outer;
    const area: ?[2]style.anchor.Area.Span = spans: {
        const around = anchored orelse break :spans null;
        const found = placement.position_area orelse break :spans null;
        const across = found.across.physical(reversed.container, reversed.self);
        const down = found.down.physical(false, false);
        held.block.x, held.block.w = trackOf(across, .{ outer.x, outer.w }, .{ around.x, around.w });
        held.block.y, held.block.h = trackOf(down, .{ outer.y, outer.h }, .{ around.y, around.h });
        break :spans .{ across, down };
    };

    take(&.{ .finder = &finder, .n = n, .default = default, .container = container, .block = held.block, .reversed = reversed, .placement = placement }, held);
    defer placement.write(scratch, tape, n);
    for (placement.alignments, 0..) |alignment, axis| {
        const is_centered = anchored != null and alignment.keyword == .anchor_center;
        const insets: [2]*style.Length = if (axis == 0) .{ &placement.inset.left, &placement.inset.right } else .{ &placement.inset.top, &placement.inset.bottom };
        const was_auto: [2]bool = .{ insets[0].* == .auto, insets[1].* == .auto };
        if (area == null and !is_centered) {
            // The records align it as it declares, whichever position it takes.
            if (entry.count == 0 or was_auto[0] or was_auto[1]) continue;
            switch (alignment.keyword) {
                .auto, .normal, .stretch, .anchor_center => {
                    held.ways[axis] = .fills;
                    continue;
                },
                else => {},
            }
        }
        if (area != null or is_centered) {
            // An `auto` inset is 0, and so is such a margin (§3.1 and §4.2).
            const margins: [2]*style.Length = if (axis == 0) .{ &placement.margin.left, &placement.margin.right } else .{ &placement.margin.top, &placement.margin.bottom };
            for (insets ++ margins) |side| if (side.* == .auto) {
                side.* = .zero;
            };
        }
        const block_start = if (axis == 0) held.block.x else held.block.y;
        const middle = if (anchored) |around| (if (axis == 0) around.x + around.w / 2 else around.y + around.h / 2) - block_start else 0;
        var aligned = alignedBy(alignment, if (area) |spans| spans[axis] else .all, was_auto, .{
            .container = axis == 0 and reversed.container,
            .self = axis == 0 and reversed.self,
        }, middle) orelse {
            held.ways[axis] = .fills;
            continue;
        };
        aligned.limit = if (axis == 0) .{ limit.x - block_start, limit.x + limit.w - block_start } else .{ limit.y - block_start, limit.y + limit.h - block_start };
        // A box that a scroll container holds may run past it where that
        // scrolls to, and a `fixed` one over all that scrolls (css-align-3
        // §4.4.1.2).
        if (if (container) |c| isScrollContainer(tape, c) else scratch.viewport == null) {
            if (placed == .absolute) {
                if (axis == 0 and reversed.container) aligned.limit[0] = -std.math.inf(f32) else aligned.limit[1] = std.math.inf(f32);
            } else if (alignment.overflow == .auto and default != null and container == null) {
                const reach = reachOf(tape);
                const ends: [2]f32 = if (axis == 0) .{ reach.x - block_start, reach.x + reach.w - block_start } else .{ reach.y - block_start, reach.y + reach.h - block_start };
                aligned.limit = .{ @min(aligned.limit[0], ends[0]), @max(aligned.limit[1], ends[1]) };
            }
        }
        held.ways[axis] = .{ .aligned = aligned };
    }
}

/// Puts back what `hold` changed of what element `n` declared.
pub noinline fn release(declared: *Declared, scratch: *position.Scratch, tape: *Tape, n: u32) void {
    const held = &declared.held.?;
    assert(held.node == n);
    held.declared.write(scratch, tape, n);
    declared.held = null;
}

/// The positions that an element tries, in order, each of which the caller
/// lays it out in until one fits (§6.5).
pub const Trials = struct {
    entry: *Entry,
    /// The position that the element took last, where it has one, and then the
    /// others, sorted as it asks.
    order: [style.anchor.max_fallbacks + 1]u8,
    count: usize,
    /// The one that it is in where it fits in none.
    current: u8,
    index: usize = 0,

    /// The positions of element `n` of `tape`, of which `isHeld` holds.
    pub fn init(declared: *Declared, scratch: *position.Scratch, tape: *Tape, n: u32, space: layout.Space) Trials {
        const entry = declared.findMutable(n).?;
        const last: ?u8 = if (entry.chosen) |chosen| (if (chosen <= entry.count) chosen else null) else null;
        var trials: Trials = .{ .entry = entry, .order = undefined, .count = 0, .current = last orelse 0 };
        if (last) |found| {
            trials.order[0] = found;
            trials.count = 1;
        }
        const from = trials.count;
        for (0..@min(entry.count, style.anchor.max_fallbacks) + 1) |i| {
            const option: u8 = @intCast(i);
            if (option == last) continue;
            trials.order[trials.count] = option;
            trials.count += 1;
        }
        const order = entry.properties.position_try_order;
        if (order == .normal or trials.count - from < 2) return trials;
        // A stable sort by the size of the space each leaves (§6.2).
        var sizes: [style.anchor.max_fallbacks + 1]f32 = undefined;
        for (from..trials.count) |i| {
            hold(declared, scratch, tape, n, space, trials.order[i]);
            defer release(declared, scratch, tape, n);
            const block = position.insetBlockOf(scratch, tape, n, declared.held.?.block);
            const size = switch (order) {
                .normal => unreachable,
                .most_width, .most_inline_size => block.w,
                .most_height, .most_block_size => block.h,
            };
            const option = trials.order[i];
            var at = i;
            while (at > from and sizes[at - 1] < size) : (at -= 1) {
                sizes[at] = sizes[at - 1];
                trials.order[at] = trials.order[at - 1];
            }
            sizes[at] = size;
            trials.order[at] = option;
        }
        return trials;
    }

    /// The first position to lay the element out in.
    pub fn first(trials: *const Trials) u8 {
        return trials.order[0];
    }

    /// Whether the element stays in the position that it is tried in now,
    /// fit or not.
    pub fn isLast(trials: *const Trials) bool {
        return trials.index == trials.count or (trials.index + 1 == trials.count and trials.order[trials.index] == trials.current);
    }

    /// The position to lay the element out in after the one it was tried in
    /// last, in which it fits where `is_fitting`, or null where it stays in
    /// that one.
    pub fn after(trials: *Trials, declared: *const Declared, tape: *const Tape, is_fitting: bool) ?u8 {
        const entry = trials.entry;
        if (is_fitting or trials.isLast()) {
            entry.chosen = if (trials.index == trials.count) trials.current else trials.order[trials.index];
            entry.is_hidden = isHiding(declared, tape, entry.properties.position_visibility, is_fitting);
            return null;
        }
        trials.index += 1;
        return if (trials.index == trials.count) trials.current else trials.order[trials.index];
    }
};

/// Whether `condition` hides the element that is held, whose last position fits
/// where `is_fitting` (§6.6).
fn isHiding(declared: *const Declared, tape: *const Tape, condition: style.anchor.Visibility, is_fitting: bool) bool {
    if (condition.no_overflow and !is_fitting) return true;
    const held = &declared.held.?;
    const default = held.default orelse return condition.anchor_valid and held.needs_default;
    if (!condition.anchor_visible) return false;
    if (visibility.isHidden(tape, default)) return true;
    // An anchor that is hidden so hides what stands against it.
    const parents = tape.nodes.items(.parent);
    var at = default;
    while (true) : (at = parents[at]) {
        if (declared.find(at)) |entry| if (entry.is_hidden) return true;
        if (at == 0) return false;
    }
}

/// Whether the text of the containing block and of the element runs from right
/// to left.
const Reversed = struct { container: bool, self: bool };

/// Writes into the position of `held` each length it takes from an anchor. One
/// that finds no anchor and has no fallback leaves the property at its initial
/// value (§3.2.1).
fn take(query: *const Query, held: *Held) void {
    const placement = &held.placement;
    const lengths = &placement.lengths;
    var taken: Taken.Iterator = .{ .calculations = &lengths.calculations };
    while (taken.next()) |one| {
        for (one.anchored.functions) |function| held.needs_default = held.needs_default or function.name == null;
        const found = query.resolve(one);
        switch (one.of) {
            inline .margin, .inset => |side, tag| switch (side) {
                inline else => |name| {
                    @field(@field(placement, @tagName(tag)), @tagName(name)) = if (found) |length| .{ .fixed = length } else if (tag == .margin) .zero else .auto;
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
                        @field(placement, @tagName(tag)) = .auto;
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
    placement: *const Placement,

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
                const is_across = switch (query.placement.turnedDimension(dimension)) {
                    .width, .@"inline", .self_inline => true,
                    .height, .block, .self_block => false,
                    .own => switch (of) {
                        .size => |name| isAcross(name),
                        .margin, .inset => |side| side == .left or side == .right,
                    },
                };
                return if (is_across) rect.w else rect.h;
            },
            .side => |side| return query.sideOf(query.placement.turnedSide(side, of.inset == .left or of.inset == .right), of.inset, rect),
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
