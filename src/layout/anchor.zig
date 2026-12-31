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
const Point = geometry.Point;
const Rect = geometry.Rect;
const layout = @import("../layout.zig");
const position = @import("position.zig");
const column_anchor = @import("column_anchor.zig");
const scene = @import("../scene.zig");
const scrolling = @import("../scroll.zig");
const scroll_origin = @import("scroll_origin.zig");
const scrollable_overflow = @import("../scene/scrollable_overflow.zig");
const style = @import("../style.zig");
const deep = @import("../style/deep.zig");
const Tape = @import("../Tape.zig");
const Core = @import("../Window.zig");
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
    /// How far a scroll had moved each anchor that an element takes from when
    /// the element took its place, which layout goes on from (§3.3).
    remembered: std.ArrayList(Remembered) = .empty,
    /// Scratch of layout: those of the element that lays out now.
    uses: std.ArrayList(Remembered) = .empty,
    /// Written by layout: the elements that follow their default anchors, in
    /// the order they laid out, and what moves those, of which each names a
    /// run.
    followers: std.ArrayList(position.Sticky) = .empty,
    moves: std.ArrayList(Move) = .empty,
    /// The names that an element found no anchor for in this tape, each with
    /// what the window found for it in another view after the last layout.
    outside: std.ArrayList(Outside) = .empty,
    /// The window in the coordinates of this tape, which holds the elements of
    /// the top layer, or null where none of them has asked for it.
    window: ?Rect = null,
    /// Whether that is a guess of the first layout, which knows of no window.
    is_window_guessed: bool = false,
    /// Whether a layout is under way that places the elements which take
    /// something.
    is_placing: bool = false,
    /// Whether a restyle of the whole tape is under way, which fills `entries`.
    is_filling: bool = false,
    /// Where `append` looks first for the entry of the restyle before.
    matched: usize = 0,
    /// What the element that lays out now takes from its anchors.
    held: ?Held = null,

    pub fn deinit(declared: *Declared) void {
        const gpa = declared.gpa;
        declared.entries.deinit(gpa);
        declared.options.deinit(gpa);
        declared.last.deinit(gpa);
        declared.order.deinit(gpa);
        declared.listed.deinit(gpa);
        declared.remembered.deinit(gpa);
        declared.uses.deinit(gpa);
        declared.followers.deinit(gpa);
        declared.moves.deinit(gpa);
        declared.outside.deinit(gpa);
        declared.* = undefined;
    }

    /// Starts a restyle of the whole tape, which the cascade fills again in
    /// declaration order.
    pub fn begin(declared: *Declared) void {
        std.mem.swap(std.ArrayList(Entry), &declared.entries, &declared.last);
        declared.entries.clearRetainingCapacity();
        declared.options.clearRetainingCapacity();
        declared.matched = 0;
        declared.is_filling = true;
    }

    /// Adds `entry`, whose element comes after those before it, with the
    /// positions `options`. An element that declares what it did before keeps
    /// the position it took (§6.5.1).
    pub fn append(declared: *Declared, entry: Entry, options: []const Option) Allocator.Error!void {
        var added = entry;
        added.first = @intCast(declared.options.items.len);
        added.count = @intCast(options.len);
        if (entry.takes) if (declared.before(entry.key)) |was| added.keep(was);
        try declared.options.appendSlice(declared.gpa, options);
        try declared.entries.append(declared.gpa, added);
    }

    /// The entry that the element `key` had in the restyle before, or null.
    /// The elements come in the order they did, but for those that are new.
    fn before(declared: *Declared, key: Tape.Key) ?*const Entry {
        const last = declared.last.items;
        for (0..last.len) |i| {
            const at = (declared.matched + i) % last.len;
            if (last[at].key != key) continue;
            declared.matched = at + 1;
            return &last[at];
        }
        return null;
    }

    /// Empties the entries, whose names point into a sheet that goes.
    pub fn forget(declared: *Declared) void {
        declared.entries.clearRetainingCapacity();
        declared.options.clearRetainingCapacity();
        declared.last.clearRetainingCapacity();
        declared.remembered.clearRetainingCapacity();
        declared.followers.clearRetainingCapacity();
        declared.moves.clearRetainingCapacity();
        declared.outside.clearRetainingCapacity();
        declared.window = null;
        declared.is_filling = false;
    }

    /// The entry that the element at `node`, whose key is `key`, had before the
    /// restyle under way, or null where it had none.
    pub fn entryBefore(declared: *Declared, node: u32, key: Tape.Key) ?*const Entry {
        return if (declared.is_filling) declared.before(key) else declared.find(node);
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
        const was = slot.*;
        slot.* = entry;
        if (is_held) slot.keep(&was);
        slot.first = was.first;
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
    fn isTaking(declared: *const Declared) bool {
        for (declared.entries.items) |*entry| if (entry.takes) return true;
        return false;
    }

    /// Those of `scratch` where an element takes something of them, or null.
    pub fn taking(scratch: *const position.Scratch) ?*Declared {
        const declared = scratch.anchors orelse return null;
        return if (declared.isTaking()) declared else null;
    }

    /// Adds the elements that follow their anchors to the sticky ones of
    /// `scratch`, in declaration order among them.
    fn listFollowers(declared: *const Declared, scratch: *position.Scratch) Allocator.Error!void {
        for (declared.followers.items) |follower| try insertFollower(scratch, follower);
    }

    fn insertFollower(scratch: *position.Scratch, follower: position.Sticky) Allocator.Error!void {
        const at = std.sort.lowerBound(position.Sticky, scratch.stickies.items, follower.node, orderSticky);
        try scratch.stickies.insert(scratch.gpa, at, follower);
    }

    fn orderSticky(node: u32, sticky: position.Sticky) std.math.Order {
        return std.math.order(node, sticky.node);
    }

    /// Starts a layout that places the elements which take something.
    fn start(declared: *Declared) void {
        declared.is_placing = true;
        declared.followers.clearRetainingCapacity();
        declared.moves.clearRetainingCapacity();
        for (declared.remembered.items) |*memory| memory.is_used = false;
        var i = declared.outside.items.len;
        while (i != 0) {
            i -= 1;
            const one = &declared.outside.items[i];
            if (one.is_used) one.is_used = false else _ = declared.outside.swapRemove(i);
        }
        for (declared.entries.items) |*entry| entry.placed = null;
    }

    /// Ends a layout. An element that it gave no place forgets the one it had
    /// (§3.3 and §6.5.1).
    pub noinline fn finish(declared: *Declared, scratch: *position.Scratch) Allocator.Error!void {
        if (!declared.is_placing) declared.start();
        declared.is_placing = false;
        for (declared.entries.items) |*entry| {
            entry.settles = .{ false, false };
            if (entry.placed == null) entry.chosen = null;
        }
        var i = declared.remembered.items.len;
        while (i != 0) {
            i -= 1;
            if (!declared.remembered.items[i].is_used) _ = declared.remembered.swapRemove(i);
        }
        try declared.listFollowers(scratch);
    }

    /// Brings the sticky elements of `scratch` up to date for the element that
    /// lays out next, whose anchors may be in one that the layout has placed.
    pub fn refreshStickies(declared: *const Declared, scratch: *position.Scratch, tape: *const Tape) Allocator.Error!void {
        if (scratch.stickies.items.len == declared.followers.items.len) return;
        try position.keepStickies(scratch, tape);
        try declared.listFollowers(scratch);
    }

    /// Has the element `key`, or each one for null, try its positions anew in
    /// the next layout, since it took the last with no regard to where it
    /// stands.
    pub fn forgetChoice(declared: *Declared, key: ?Tape.Key) void {
        for (declared.entries.items) |*entry| {
            if (key == null or entry.key == key) entry.chosen = null;
        }
    }

    fn useOf(declared: *const Declared, anchor: Tape.Key) ?*const Remembered {
        for (declared.uses.items) |*use| if (use.anchor == anchor) return use;
        return null;
    }

    /// What `box` remembers of `anchor`, or null for nothing.
    fn memoryOf(declared: *Declared, box: Tape.Key, anchor: Tape.Key) ?*Remembered {
        for (declared.remembered.items) |*memory| if (memory.box == box and memory.anchor == anchor) return memory;
        return null;
    }
};

/// How far the scroll containers and the sticky elements around the anchor
/// `anchor` had moved it when `box` took its place from it.
const Remembered = struct {
    box: Tape.Key,
    anchor: Tape.Key,
    by: Point,
    /// Whether the last layout read it.
    is_used: bool = true,
};

/// A name that an element takes for that of an anchor and that no element of
/// its view has.
pub const Outside = struct {
    /// The element that asks, and the name.
    box: Tape.Key,
    name: []const u8,
    /// The anchor in another view that `name` means to it, or null for none.
    anchor: ?Anchor = null,
    /// Whether the last layout asked for it.
    is_used: bool = true,

    pub const Anchor = struct {
        key: Tape.Key,
        /// Where it stands in the coordinates of the tape that asks, before
        /// anything scrolls, and how far what scrolls has moved it there.
        rect: Rect,
        by: Point,
        /// Whether nothing of it shows.
        is_hidden: bool,
    };

    /// Marks an index of `Declared.outside` among those of `Tape.nodes`.
    const mark: u32 = 1 << 31;
};

/// What moves an anchor in the containing block of the element that stands
/// against it.
pub const Move = struct {
    of: Of,
    /// Whether it moves that block, and so the anchor in it the other way.
    is_back: bool = false,

    pub const Of = union(enum) {
        /// The scroll of a clip, by its index in `Tape.clips`.
        clip: u32,
        /// The offset of a sticky element or of one that follows its anchor, by
        /// its index in `Tape.nodes`.
        sticky: u32,
        /// What moves an anchor of another view, by its index in
        /// `Declared.outside`.
        outside: u32,
    };
};

/// How an element follows its default anchor: moved by what has moved that
/// since the element took its place (§3.3).
pub const Follow = struct {
    /// Its run of `Declared.moves`.
    first: u32,
    count: u32,
    /// How far they had moved the anchor then.
    remembered: Point,
    /// Whether it follows across and down.
    axes: [2]bool,

    /// How far it is moved, by where the last paint left what moves the
    /// anchor.
    pub fn offset(follow: Follow, tape: *const Tape, scale: f32) Point {
        const moves = tape.positionScratch().?.anchors.?.moves.items[follow.first..][0..follow.count];
        var by: Point = .{ .x = -follow.remembered.x, .y = -follow.remembered.y };
        for (moves) |move| {
            const moved = movedBy(tape, move, scale);
            by = .{ .x = by.x + moved.x, .y = by.y + moved.y };
        }
        return along(follow.axes, by);
    }

    /// The offsets furthest up and to the left, and furthest down and to the
    /// right, that a scroll may move the element by.
    pub fn extremes(follow: Follow, tape: *const Tape) [2]Point {
        const scratch = tape.positionScratch().?;
        var least: Point = .{ .x = -follow.remembered.x, .y = -follow.remembered.y };
        var most = least;
        for (scratch.anchors.?.moves.items[follow.first..][0..follow.count]) |move| {
            const near: Point, const far: Point = switch (move.of) {
                .clip => |index| ends: {
                    const clip = &tape.clips.items[index];
                    const start = startOf(tape, clip);
                    break :ends .{ .{ .x = start.x - clip.limit().x, .y = start.y - clip.limit().y }, start };
                },
                .sticky => |node| reach: {
                    const sticky = scratch.stickies.items[scratch.stickyOf(node) orelse continue];
                    if (sticky.follow) |around| break :reach around.extremes(tape);
                    break :reach .{
                        .{ .x = @min(sticky.bounds.x - sticky.rect.x, 0), .y = @min(sticky.bounds.y - sticky.rect.y, 0) },
                        .{ .x = @max(sticky.bounds.x + sticky.bounds.w - sticky.rect.x - sticky.rect.w, 0), .y = @max(sticky.bounds.y + sticky.bounds.h - sticky.rect.y - sticky.rect.h, 0) },
                    };
                },
                // This tape knows no end of it.
                .outside => .{ .{ .x = -1e6, .y = -1e6 }, .{ .x = 1e6, .y = 1e6 } },
            };
            const low, const high = if (move.is_back) .{ far, near } else .{ near, far };
            const way: f32 = if (move.is_back) -1 else 1;
            least = .{ .x = least.x + way * low.x, .y = least.y + way * low.y };
            most = .{ .x = most.x + way * high.x, .y = most.y + way * high.y };
        }
        return .{ along(follow.axes, least), along(follow.axes, most) };
    }

    fn along(axes: [2]bool, by: Point) Point {
        return .{ .x = if (axes[0]) by.x else 0, .y = if (axes[1]) by.y else 0 };
    }
};

/// The offset at which `clip` of `tape` shows the start of what it holds.
fn startOf(tape: *const Tape, clip: *const Tape.Clip) Point {
    return scroll_origin.startOf(tape, clip.key);
}

fn movedBy(tape: *const Tape, move: Move, scale: f32) Point {
    const by: Point = switch (move.of) {
        .clip => |index| by: {
            const clip = &tape.clips.items[index];
            const placed = clip.placed(scale);
            const start = startOf(tape, clip);
            break :by .{ .x = start.x - placed.x, .y = start.y - placed.y };
        },
        .sticky => |node| position.stickyOffset(tape, node, scale),
        .outside => |i| if (tape.positionScratch().?.anchors.?.outside.items[i].anchor) |found| found.by else .{},
    };
    return if (move.is_back) .{ .x = -by.x, .y = -by.y } else by;
}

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
    /// Where the last layout put it, or null where that gave it no place.
    placed: ?Placed = null,
    /// Whether `settle` has the next layout take its anchors where they are by
    /// now, across and down.
    settles: [2]bool = .{ false, false },

    /// What a scroll reads to tell whether the element still fits and still
    /// shows.
    const Placed = struct {
        /// Its default anchor, and the element that makes its containing
        /// block, or null for none.
        default: ?u32,
        needs_default: bool,
        container: ?u32,
        /// Its margin box, and the space between its insets.
        outer: Rect,
        room: Rect,
        /// Along which axes it goes where the default anchor does, which sides
        /// of that space do, and how far that had gone.
        follows: [2]bool,
        moving: Moving,
        by: Point,
        /// Its own corner, and that of its default anchor where it stood for
        /// this place.
        corner: Point,
        anchored: Point,

        fn fits(placed: *const Placed, by: Point, scale: f32) bool {
            const room = moveSides(placed.moving, placed.room, by);
            if (room.w < 0 or room.h < 0) return false;
            const outer = placed.outer;
            return position.isWithin(.{ .x = outer.x + by.x, .y = outer.y + by.y, .w = outer.w, .h = outer.h }, room, scale);
        }
    };

    /// Takes over what the last layout gave the element, from the entry `was`
    /// that it had. It keeps its position where it declares the same ones.
    fn keep(entry: *Entry, was: *const Entry) void {
        if (was.hash == entry.hash) entry.chosen = was.chosen;
        entry.is_hidden = was.is_hidden;
        entry.placed = was.placed;
        entry.settles = was.settles;
    }

    pub fn isEmpty(entry: *const Entry) bool {
        const properties = &entry.properties;
        return !entry.takes and properties.anchor_name.len == 0 and properties.anchor_scope == .none and properties.position_anchor == .normal and
            properties.position_try_fallbacks.len == 0 and properties.position_try_order == .normal;
    }

    fn eql(a: *const Entry, b: *const Entry) bool {
        const x = &a.properties;
        const y = &b.properties;
        return a.node == b.node and a.key == b.key and a.takes == b.takes and a.hash == b.hash and std.meta.eql(x.position_area, y.position_area) and
            std.meta.eql(x.position_visibility, y.position_visibility) and
            std.meta.eql(x.align_anchored, y.align_anchored) and std.meta.eql(x.justify_anchored, y.justify_anchored) and
            x.position_try_order == y.position_try_order and deep.eql(x.position_try_fallbacks, y.position_try_fallbacks) and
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

    /// The position over `own`, the one its element declares, where that and its
    /// containing block read as `ways`. `anchored` is as `Placement.beside`
    /// takes it.
    fn over(option: *const Option, own: *const Placement, anchored: ?style.Anchor, ways: Ways) Placement {
        var made = if (option.placement) |*found| found.onScreen(ways) else own.*;
        if (option.area) |area| made.position_area = ways.areaOf(area) else made = made.beside(anchored);
        for (option.flips.items) |flip| made.mirror(.of(flip orelse break, ways.container));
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

    /// It with its alignments and its area across the screen and down.
    fn onScreen(own: *const Placement, ways: Ways) Placement {
        var made = own.*;
        if (own.position_area) |area| made.position_area = ways.areaOf(area);
        if (!ways.container.is_upright) return made;
        std.mem.swap(style.anchor.Alignment, &made.alignments[0], &made.alignments[1]);
        // No side of the axis is the left or the right one (css-align-3 §4.1).
        if (made.alignments[1].keyword == .left or made.alignments[1].keyword == .right) made.alignments[1].keyword = .start;
        return made;
    }

    /// The one that an element of the top layer has where its body opens it
    /// beside its anchor as `anchored` says, and nothing in this places it
    /// against that. Null is for any other element.
    fn beside(own: Placement, anchored: ?style.Anchor) Placement {
        const asked = anchored orelse return own;
        if (own.isPlaced()) return own;
        var made = own;
        made.position_area = asked.area();
        // The gap adds to the inset on the side of the anchor.
        switch (asked.side) {
            inline else => |side| {
                const name = @tagName(comptime side.opposite());
                const inset = &@field(made.inset, name);
                switch (inset.*) {
                    .fixed => |length| inset.* = .{ .fixed = length + asked.gap },
                    .percent => @field(made.lengths.inset, name) += asked.gap,
                    else => inset.* = .{ .fixed = asked.gap },
                }
            },
        }
        return made;
    }

    /// Whether something in it places its element against an anchor.
    pub fn isPlaced(placement: *const Placement) bool {
        if (placement.position_area != null) return true;
        for (placement.alignments) |alignment| if (alignment.keyword == .anchor_center) return true;
        const inset = &placement.lengths.calculations.inset;
        for ([_]?*const Calculation{ inset.top, inset.right, inset.bottom, inset.left }) |calculation| {
            if (calculation) |found| if (found.* == .anchored) return true;
        }
        return false;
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

    /// The line of `flip` in a containing block that reads as `way`.
    fn of(flip: style.anchor.Flip, way: Ways.Way) Mirror {
        return switch (flip) {
            .x => .across,
            .y => .down,
            .@"inline" => if (way.is_upright) .down else .across,
            .block => if (way.is_upright) .across else .down,
            // The start of the text becomes the start of the blocks.
            .start => if (way.is_reversed[0] != way.is_reversed[1]) .antidiagonal else .diagonal,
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

/// Which sides of the space that an element has go where its default anchor
/// does, since that or what scrolls with it places them.
const Moving = std.enums.EnumFieldStruct(Side, bool, false);

/// `room` with each side of `moving` moved by `by`.
fn moveSides(moving: Moving, room: Rect, by: Point) Rect {
    const left = room.x + if (moving.left) by.x else 0;
    const top = room.y + if (moving.top) by.y else 0;
    const right = room.x + room.w + if (moving.right) by.x else 0;
    const bottom = room.y + room.h + if (moving.bottom) by.y else 0;
    return .{ .x = left, .y = top, .w = right - left, .h = bottom - top };
}

/// Finds the anchors of the boxes out of flow of one tape, by the positions of
/// its last layout.
const Finder = struct {
    declared: *Declared,
    scratch: *const position.Scratch,
    tape: *const Tape,
    parents: []const u32,
    ends: []const u32,
    /// How many device pixels make one pixel of layout.
    scale: f32,

    fn init(declared: *Declared, scratch: *const position.Scratch, tape: *const Tape, scale: f32) Finder {
        const nodes = tape.nodes.slice();
        return .{ .declared = declared, .scratch = scratch, .tape = tape, .parents = nodes.items(.parent), .ends = nodes.items(.end), .scale = scale };
    }

    /// The default anchor element of `n` (§2.4), whose `position-anchor` is
    /// `default` and which has an area where `has_area`, or null for none.
    fn defaultOf(finder: *const Finder, n: u32, default: style.anchor.Default, has_area: bool) Allocator.Error!?u32 {
        if (!finder.tape.positionOf(n).isOutOfFlow()) return null;
        return switch (default) {
            .none => null,
            .normal => if (has_area) finder.implicitOf(n) else null,
            .auto => finder.implicitOf(n),
            .match_parent => {
                if (n == 0) return null;
                const parent = finder.parents[n];
                const properties = (finder.declared.find(parent) orelse return null).properties;
                const found = try finder.defaultOf(parent, properties.position_anchor, properties.position_area != null) orelse return null;
                return if (found & Outside.mark != 0 or finder.isAcceptable(found, n)) found else null;
            },
            .name => |name| try finder.named(n, name),
        };
    }

    /// The implicit anchor element of `n`: the one that an element of the top
    /// layer opens beside, and the one that a pseudo-element is of (§2.4.1).
    fn implicitOf(finder: *const Finder, n: u32) ?u32 {
        switch (finder.tape.positionOf(n)) {
            .anchored => |anchored| return position.anchorOf(finder.tape, n, anchored),
            else => {},
        }
        if (Tape.generatedOf(finder.tape.nodes.slice(), n) == null) return null;
        const origin = finder.parents[n];
        return if (finder.isAcceptable(origin, n)) origin else null;
    }

    /// The element that `name` means to `n`: the last one of the tape that `n`
    /// may stand against (§2.3). The draft asks the elements around `n` first,
    /// which its tests and the browsers do not. Where the tape has none, it is
    /// the one that the window found in another view.
    fn named(finder: *const Finder, n: u32, name: []const u8) Allocator.Error!?u32 {
        const scope = finder.scopeOf(n, name, false);
        var i = finder.declared.entries.items.len;
        while (i > 0) {
            i -= 1;
            const entry = &finder.declared.entries.items[i];
            if (finder.means(entry, n, name, scope)) return entry.node;
        }
        const box = finder.tape.nodes.items(.key)[n];
        const outside = &finder.declared.outside;
        for (outside.items, 0..) |*one, k| {
            if (one.box != box or !values.eqlCustomName(one.name, name)) continue;
            one.is_used = true;
            return if (one.anchor != null) Outside.mark | @as(u32, @intCast(k)) else null;
        }
        try outside.append(finder.declared.gpa, .{ .box = box, .name = name });
        return null;
    }

    /// The anchor `n` where another view has it, or null.
    fn outsideOf(finder: *const Finder, n: u32) ?*const Outside.Anchor {
        if (n & Outside.mark == 0) return null;
        return &finder.declared.outside.items[n & ~Outside.mark].anchor.?;
    }

    fn keyOf(finder: *const Finder, n: u32) Tape.Key {
        return if (finder.outsideOf(n)) |found| found.key else finder.tape.nodes.items(.key)[n];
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
        if (!hasBox(finder.scratch.hidden.items, finder.tape, anchor)) return false;
        const around = finder.containerOf(n);
        var at = anchor;
        while (true) {
            if (at != 0 and finder.tape.positionOf(at).isOutOfFlow()) {
                const own = finder.containerOf(at);
                if (own == around) return at < n;
                at = own orelse return false;
            } else {
                if (at == 0) return around == null;
                at = finder.holderOf(at);
                if (at == around) return true;
            }
        }
    }

    /// The element that holds `n`, which is in flow: its parent, or the
    /// container whose columns it spans (css-multicol-1 §6.1).
    fn holderOf(finder: *const Finder, n: u32) u32 {
        if (finder.scratch.is_cut) {
            const columns = finder.tape.columnScratch().?;
            if (columns.spannedBy(&position.rareLayoutOf(finder.tape, n))) |m| return columns.all()[m].node;
        }
        return finder.parents[n];
    }

    fn containerOf(finder: *const Finder, n: u32) ?u32 {
        const placed = finder.tape.positionOf(n);
        // Nothing of the tape holds an element of the top layer.
        if (placed == .anchored) return null;
        if (finder.scratch.is_cut) return position.containerPastSpans(finder.scratch, finder.tape, n, placed);
        return position.containerAround(finder.scratch, finder.tape, n, placed);
    }

    /// Where the box of anchor `n` is drawn in the plane of `container`, which
    /// holds the box that stands against it: around every fragment of it
    /// (§3.2).
    fn rectOf(finder: *const Finder, n: u32, container: ?u32) Rect {
        if (finder.outsideOf(n)) |found| return found.rect;
        const rect = if (finder.scratch.is_cut) column_anchor.rectIn(finder.tape, n, container, finder.scale) else position.rectOverLines(finder.tape, n, finder.scale) orelse position.exactRectOf(finder.scratch, finder.tape, n);
        return scrollable_overflow.drawnRect(finder.tape, container orelse 0, n, rect);
    }

    /// `rectOf`, where scrolling had moved the anchor when the element `box`
    /// took its place from it, or has moved it by now along the axes in
    /// `renews` (§3.3).
    fn scrolledRectOf(finder: *const Finder, n: u32, container: ?u32, box: Tape.Key, renews: [2]bool) Allocator.Error!Rect {
        const rect = finder.rectOf(n, container);
        const now = finder.movedNow(n, container) orelse return rect;
        const key = finder.keyOf(n);
        const by = if (finder.declared.useOf(key)) |use| use.by else by: {
            const by: Point = if (finder.declared.memoryOf(box, key)) |memory| .{
                .x = if (renews[0]) now.x else memory.by.x,
                .y = if (renews[1]) now.y else memory.by.y,
            } else now;
            try finder.declared.uses.append(finder.declared.gpa, .{ .box = box, .anchor = key, .by = by });
            break :by by;
        };
        return .{ .x = rect.x + by.x, .y = rect.y + by.y, .w = rect.w, .h = rect.h };
    }

    /// How far the last paint moved `n` in what `container` makes, or null
    /// where nothing moves it there.
    fn movedNow(finder: *const Finder, n: u32, container: ?u32) ?Point {
        var moved: ?Point = null;
        var moves: Moves = .init(finder.scratch, finder.tape, n, container);
        while (moves.next()) |move| {
            const by = movedBy(finder.tape, move, finder.scale);
            const total: Point = moved orelse .{};
            moved = .{ .x = total.x + by.x, .y = total.y + by.y };
        }
        return moved;
    }

    /// How far the last layout moved `n` to the starts of the scroll containers
    /// around it.
    fn startsAround(finder: *const Finder, n: u32) Point {
        var by: Point = .{};
        var moves: Moves = .init(finder.scratch, finder.tape, n, null);
        while (moves.next()) |move| switch (move.of) {
            .clip => |index| {
                const start = startOf(finder.tape, &finder.tape.clips.items[index]);
                by = .{ .x = by.x + start.x, .y = by.y + start.y };
            },
            .sticky, .outside => {},
        };
        return by;
    }

    /// The nearest scroll container around `n` that scrolls across, or down, or
    /// `n` itself where another view has it.
    fn scrollerOf(finder: *const Finder, n: u32, is_across: bool) ?u32 {
        if (n & Outside.mark != 0) return n;
        var walk: position.Applying = .init(finder.scratch, finder.tape, n);
        while (walk.next()) |outer| {
            if (!outer.applies) continue;
            const scroll = finder.tape.clips.items[finder.tape.clipOf(outer.node) orelse continue].scroll;
            if (if (is_across) scroll.isHorizontal() else scroll.isVertical()) return outer.node;
        }
        return null;
    }

    /// The anchor that `function` of an element with the default anchor
    /// `default` names.
    fn of(finder: *const Finder, function: style.anchor.Function, n: u32, default: ?u32) Allocator.Error!?u32 {
        return if (function.name) |name| try finder.named(n, name) else default;
    }
};

/// Whether every element of the tape of `scratch` is in flow, for which layout
/// writes nothing into that.
fn isPlain(scratch: *const position.Scratch) bool {
    return scratch.records.items.len == 0;
}

/// Whether element `n` of `tape`, whose `display` hides the elements `hidden` with
/// what they hold, has a box for others to stand against.
pub fn hasBox(hidden: []const u32, tape: *const Tape, n: u32) bool {
    return !position.isAmongHidden(hidden, tape.nodes.items(.end), n) and position.rareLayoutOf(tape, n).display != .contents;
}

/// Where the box of element `n` of `tape` is drawn in the coordinates of that,
/// before anything scrolls: around every fragment of it (§3.2).
pub fn drawnBoxOf(scratch: *const position.Scratch, tape: *const Tape, n: u32, scale: f32) Rect {
    const rect = position.rectOverLines(tape, n, scale) orelse if (isPlain(scratch)) tape.nodes.items(.rect)[n] else position.exactRectOf(scratch, tape, n);
    return scrollable_overflow.drawnRect(tape, 0, n, rect);
}

/// What moves an anchor inside the containing block that an element around it
/// makes, from the innermost out.
const Moves = struct {
    scratch: *const position.Scratch,
    tape: *const Tape,
    walk: position.Applying,
    container: ?u32,
    /// The element whose own offset comes next, or null.
    at: ?u32,
    /// The anchor of another view that comes first, or null. What moves the
    /// containing block follows it.
    outside: ?u32 = null,
    is_back: bool = false,
    /// The clip of the containing block, which comes second, or null.
    held_clip: ?u32 = null,

    fn init(scratch: *const position.Scratch, tape: *const Tape, n: u32, container: ?u32) Moves {
        if (n & Outside.mark == 0) return .{ .scratch = scratch, .tape = tape, .walk = .init(scratch, tape, n), .container = container, .at = if (n == container) null else n };
        var moves: Moves = .{
            .scratch = scratch,
            .tape = tape,
            .walk = .init(scratch, tape, container orelse 0),
            .container = null,
            .at = container,
            .outside = n & ~Outside.mark,
            .is_back = true,
        };
        if (container == null) moves.walk.is_done = true;
        return moves;
    }

    fn next(moves: *Moves) ?Move {
        if (moves.outside) |i| {
            moves.outside = null;
            // The scroll of the container moves what it holds.
            if (moves.at) |at| if (moves.scrollOf(at)) |clip| {
                moves.held_clip = clip;
            };
            return .{ .of = .{ .outside = i } };
        }
        if (moves.held_clip) |clip| {
            moves.held_clip = null;
            return .{ .of = .{ .clip = clip }, .is_back = true };
        }
        while (true) {
            if (moves.at) |at| {
                moves.at = null;
                if (moves.scratch.stickyOf(at) != null) return .{ .of = .{ .sticky = at }, .is_back = moves.is_back };
            }
            const outer = moves.walk.next() orelse return null;
            if (outer.node == moves.container) {
                moves.walk.is_done = true;
                return null;
            }
            if (!outer.applies) continue;
            moves.at = outer.node;
            if (moves.scrollOf(outer.node)) |clip| return .{ .of = .{ .clip = clip }, .is_back = moves.is_back };
        }
    }

    /// The clip of element `n` where that scrolls what it holds, or null.
    fn scrollOf(moves: *const Moves, n: u32) ?u32 {
        const clip = moves.tape.clipOf(n) orelse return null;
        return if (moves.tape.clips.items[clip].scroll == .none) null else clip;
    }
};

/// The elements out of flow of `tape` in an order in which each comes after the
/// elements around it and after its anchors. The caller lays them out, and then
/// `finish` ends the layout.
pub noinline fn sequence(declared: *Declared, scratch: *position.Scratch, tape: *const Tape, scale: f32) Allocator.Error![]const u32 {
    declared.start();
    try position.keepStickies(scratch, tape);
    const outs = scratch.outs.items;
    try declared.order.resize(declared.gpa, outs.len);
    declared.order.clearRetainingCapacity();
    try declared.listed.resize(declared.gpa, outs.len);
    @memset(declared.listed.items, false);
    const finder: Finder = .init(declared, scratch, tape, scale);
    for (outs, 0..) |_, i| try list(declared, &finder, i);
    return declared.order.items;
}

/// Adds the element at `i` of the elements out of flow to `order`, after what
/// it depends on. It is marked first, so that a circle of anchors ends.
fn list(declared: *Declared, finder: *const Finder, i: usize) Allocator.Error!void {
    if (declared.listed.items[i]) return;
    declared.listed.items[i] = true;
    const n = finder.scratch.outs.items[i];
    try listAround(declared, finder, finder.parents[n]);
    if (declared.find(n)) |entry| if (entry.takes) {
        const record = position.rareLayoutOf(finder.tape, n);
        const properties = &entry.properties;
        try listAnchors(declared, finder, n, properties.position_anchor, properties.position_area != null, if (finder.tape.lengthsOf(&record)) |lengths| &lengths.calculations else null);
        for (declared.optionsOf(entry)) |*option| {
            const placement = if (option.placement) |*found| found else {
                if (option.area != null) try listAnchors(declared, finder, n, properties.position_anchor, true, null);
                continue;
            };
            try listAnchors(declared, finder, n, placement.position_anchor, placement.position_area != null, &placement.lengths.calculations);
        }
    };
    declared.order.appendAssumeCapacity(n);
}

/// `listAround` for the default anchor of `n`, which `anchor` and `has_area`
/// give, and for those that `calculations` take from.
fn listAnchors(declared: *Declared, finder: *const Finder, n: u32, anchor: style.anchor.Default, has_area: bool, calculations: ?*const style.Calculations) Allocator.Error!void {
    const default = try finder.defaultOf(n, anchor, has_area);
    if (default) |found| try listAround(declared, finder, found);
    var taken: Taken.Iterator = .{ .calculations = calculations orelse return };
    while (taken.next()) |one| for (one.anchored.functions) |function| {
        if (try finder.of(function, n, default)) |found| try listAround(declared, finder, found);
    };
}

/// `list` for `n` and each element around it that is out of flow.
fn listAround(declared: *Declared, finder: *const Finder, n: u32) Allocator.Error!void {
    if (n & Outside.mark != 0) return;
    const outs = finder.scratch.outs.items;
    var at = n;
    while (at != 0) : (at = finder.parents[at]) {
        if (!finder.tape.positionOf(at).isOutOfFlow()) continue;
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
    /// The element that makes its containing block, or null for none.
    container: ?u32,
    /// Whether it takes its place anew, from where its anchors are by now.
    is_anew: bool,
    /// Along which axes it follows its default anchor, how far that has gone
    /// since it took its place, and which sides of its space go along.
    follows: [2]bool = .{ false, false },
    by: Point = .{},
    moving: Moving = .{},
    /// The corner of its default anchor for this place.
    anchored: Point = .{},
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

    /// Whether the anchor and not the insets places it along the axis that
    /// `axis` names.
    pub fn isPlacing(held: *const Held, axis: u1) bool {
        return held.ways[axis] != .own;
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
pub fn isHeld(declared: *const Declared, tape: *const Tape, n: u32) bool {
    const entry = declared.find(n) orelse return false;
    return entry.takes and switch (tape.positionOf(n)) {
        .absolute, .fixed => true,
        .anchored => |anchored| !anchored.is_fixed,
        else => false,
    };
}

/// Gives element `n` of `tape`, of which `isHeld` holds and which lays out
/// next, its position `option`, 0 for the one it declares and one more than its
/// place among its options for another, with what that takes from its anchors.
/// `release` puts back what it declared.
pub noinline fn hold(declared: *Declared, scratch: *position.Scratch, tape: *Tape, n: u32, space: layout.Space, option: u8) Allocator.Error!void {
    const entry = declared.find(n).?;
    const placed = tape.positionOf(n);
    const beside: ?style.Anchor = if (placed == .anchored) placed.anchored else null;
    const finder: Finder = .init(declared, scratch, tape, space.scale);
    const container = finder.containerOf(n);
    const ways: Ways = .of(tape, container, n);
    const declares: Placement = .of(scratch, tape, n, &entry.properties);
    const own = declares.onScreen(ways);
    // `areaBlockOf` gives the block of what is held where something is.
    var outer = if (beside == null) position.areaBlockOf(scratch, tape, n, space) else declared.window orelse position.initialBlock(space, tape.nodes.items(.rect)[0]);
    if (beside != null and declared.window == null) {
        declared.window = outer;
        declared.is_window_guessed = true;
    }
    declared.held = .{
        .node = n,
        .block = undefined,
        .default = undefined,
        .container = container,
        .is_anew = entry.chosen == null or entry.chosen.? != option,
        .placement = if (option == 0) own.beside(beside) else declared.optionsOf(entry)[option - 1].over(&own, beside, ways),
        .declared = declares,
    };
    errdefer release(declared, scratch, tape, n);
    declared.uses.clearRetainingCapacity();
    const held = &declared.held.?;
    const placement = &held.placement;
    const default = try finder.defaultOf(n, placement.position_anchor, placement.position_area != null);
    held.default = default;
    held.needs_default = placement.position_area != null or placement.alignments[0].keyword == .anchor_center or placement.alignments[1].keyword == .anchor_center;
    // A grid container that gives the box an area holds it too.
    var limit = if (container) |around| scene.hull(outer, position.paddingBoxOf(tape, around)) else outer;
    if (default != null) if (container) |around| if (scrolledBlockOf(tape, around, space.scale)) |whole| {
        outer = whole;
        limit = whole;
    };
    const renews: [2]bool = if (held.is_anew) .{ true, true } else entry.settles;
    const anchored: ?Rect = if (default) |found| try finder.scrolledRectOf(found, container, entry.key, renews) else null;
    held.block = outer;
    if (anchored) |around| held.anchored = .{ .x = around.x, .y = around.y };
    const area: ?[2]style.anchor.Area.Span = spans: {
        const around = anchored orelse break :spans null;
        const found = placement.position_area orelse break :spans null;
        const across = found.across.physical(ways.container.is_reversed[0], ways.self.is_reversed[0]);
        const down = found.down.physical(ways.container.is_reversed[1], ways.self.is_reversed[1]);
        held.block.x, held.block.w = trackOf(across, .{ outer.x, outer.w }, .{ around.x, around.w });
        held.block.y, held.block.h = trackOf(down, .{ outer.y, outer.h }, .{ around.y, around.h });
        held.follows = .{ true, true };
        held.moving = .{ .left = across.isFromAnchor(), .right = across.isToAnchor(), .top = down.isFromAnchor(), .bottom = down.isToAnchor() };
        break :spans .{ across, down };
    };

    defer placement.write(scratch, tape, n);
    if (anchored != null) for (placement.alignments, &held.follows) |alignment, *follows| {
        if (alignment.keyword == .anchor_center) follows.* = true;
    };
    try take(&.{ .finder = &finder, .n = n, .key = entry.key, .renews = renews, .default = default, .container = container, .block = held.block, .ways = ways, .placement = placement }, held);
    if (default) |found| if (held.follows[0] or held.follows[1]) if (declared.useOf(finder.keyOf(found))) |use| {
        const now = finder.movedNow(found, container).?;
        held.by = Follow.along(held.follows, .{ .x = now.x - use.by.x, .y = now.y - use.by.y });
    };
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
            .container = ways.container.is_reversed[axis],
            .self = ways.self.is_reversed[axis],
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
                if (ways.container.is_reversed[axis]) aligned.limit[0] = -std.math.inf(f32) else aligned.limit[1] = std.math.inf(f32);
            } else if (alignment.overflow == .auto and default != null and container == null) {
                // Paint moves both the page and the box.
                const page: Point = if (tape.clipOf(0)) |clip| movedBy(tape, .{ .of = .{ .clip = clip } }, space.scale) else .{};
                const reach = translated(reachOf(tape), .{ .x = page.x - held.by.x, .y = page.y - held.by.y });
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
    pub fn init(declared: *Declared, scratch: *position.Scratch, tape: *Tape, n: u32, space: layout.Space) Allocator.Error!Trials {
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
        const is_upright = Ways.of(tape, Finder.init(declared, scratch, tape, space.scale).containerOf(n), n).container.is_upright;
        // A stable sort by the size of the space each leaves (§6.2).
        var sizes: [style.anchor.max_fallbacks + 1]f32 = undefined;
        for (from..trials.count) |i| {
            try hold(declared, scratch, tape, n, space, trials.order[i]);
            defer release(declared, scratch, tape, n);
            const block = position.insetBlockOf(scratch, tape, n, declared.held.?.block);
            const is_across = switch (order) {
                .normal => unreachable,
                .most_width => true,
                .most_height => false,
                .most_inline_size => !is_upright,
                .most_block_size => is_upright,
            };
            const size = if (is_across) block.w else block.h;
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
    /// last, which gave it the margin box `outer` in the space `room` between
    /// its insets, or null where it stays in that one.
    pub fn after(trials: *Trials, declared: *Declared, scratch: *position.Scratch, tape: *const Tape, outer: Rect, room: Rect, scale: f32) Allocator.Error!?u8 {
        const entry = trials.entry;
        const held = &declared.held.?;
        const own = tape.nodes.items(.rect)[held.node];
        const placed: Entry.Placed = .{
            .default = held.default,
            .needs_default = held.needs_default,
            .container = held.container,
            .outer = outer,
            .room = room,
            .follows = held.follows,
            .moving = held.moving,
            .by = held.by,
            .corner = .{ .x = own.x, .y = own.y },
            .anchored = held.anchored,
        };
        const is_fitting = placed.fits(held.by, scale);
        if (is_fitting or trials.isLast()) {
            entry.chosen = if (trials.index == trials.count) trials.current else trials.order[trials.index];
            entry.placed = placed;
            entry.is_hidden = isHiding(declared, scratch, tape, entry.properties.position_visibility, &placed, is_fitting, scale);
            try keepUses(declared);
            try followDefault(declared, scratch, tape);
            return null;
        }
        trials.index += 1;
        return if (trials.index == trials.count) trials.current else trials.order[trials.index];
    }
};

/// Has the element that is held remember how far its anchors had moved when it
/// took its place.
fn keepUses(declared: *Declared) Allocator.Error!void {
    const held = &declared.held.?;
    if (held.is_anew) {
        const box = declared.find(held.node).?.key;
        var i = declared.remembered.items.len;
        while (i != 0) {
            i -= 1;
            if (declared.remembered.items[i].box == box) _ = declared.remembered.swapRemove(i);
        }
    }
    for (declared.uses.items) |use| {
        if (declared.memoryOf(use.box, use.anchor)) |memory| memory.* = use else try declared.remembered.append(declared.gpa, use);
    }
}

/// Has the element that is held follow its default anchor, where a scroll or a
/// sticky element moves that.
fn followDefault(declared: *Declared, scratch: *position.Scratch, tape: *const Tape) Allocator.Error!void {
    const held = &declared.held.?;
    // The top layer moves what it holds.
    if ((!held.follows[0] and !held.follows[1]) or tape.positionOf(held.node) == .anchored) return;
    const default = held.default orelse return;
    const finder: Finder = .init(declared, scratch, tape, 1);
    const use = declared.useOf(finder.keyOf(default)) orelse return;
    const first: u32 = @intCast(declared.moves.items.len);
    var moves: Moves = .init(scratch, tape, default, held.container);
    while (moves.next()) |move| try declared.moves.append(declared.gpa, move);
    const follower: position.Sticky = .{
        .node = held.node,
        .clip = Tape.Clip.none,
        .inset = .{},
        .rect = .{},
        .bounds = .{},
        .follow = .{
            .first = first,
            .count = @intCast(declared.moves.items.len - first),
            .remembered = use.by,
            .axes = held.follows,
        },
    };
    try declared.followers.append(declared.gpa, follower);
    try Declared.insertFollower(scratch, follower);
}

/// The corner of element `n` of the top layer of `tape` beside its anchor,
/// wherever something has moved that since the last layout, or null for one that
/// a sheet has not placed.
pub fn cornerOf(tape: *const Tape, n: u32, scale: f32) ?Point {
    const declared = tape.anchors() orelse return null;
    const placed = &((declared.find(n) orelse return null).placed orelse return null);
    const by = besideBy(declared, tape, placed, scale);
    return .{ .x = placed.corner.x + by.x, .y = placed.corner.y + by.y };
}

/// How far the anchor of the element of the top layer that the last layout put
/// where `placed` says has moved since, along the axes that it follows.
fn besideBy(declared: *Declared, tape: *const Tape, placed: *const Entry.Placed, scale: f32) Point {
    const default = placed.default orelse return .{};
    const finder: Finder = .init(declared, tape.positionScratch().?, tape, scale);
    const rect = if (finder.outsideOf(default)) |found| found.rect else drawnBoxOf(finder.scratch, tape, default, scale);
    const by = finder.movedNow(default, null) orelse Point{};
    // The layout moved the anchor to the start of what holds it afterwards.
    const start = finder.startsAround(default);
    return Follow.along(placed.follows, .{ .x = rect.x - start.x + by.x - placed.anchored.x, .y = rect.y - start.y + by.y - placed.anchored.y });
}

/// How far the element of `entry`, which the last layout put where `placed`
/// says, has gone with its default anchor since.
fn movedSince(declared: *Declared, tape: *const Tape, entry: *const Entry, placed: *const Entry.Placed, scale: f32) Point {
    if (tape.positionOf(entry.node) == .anchored) return besideBy(declared, tape, placed, scale);
    for (declared.followers.items) |*follower| {
        if (follower.node == entry.node) return follower.follow.?.offset(tape, scale);
    }
    return .{};
}

/// Has the next layout of `tape` place anew each element that went with its
/// default anchor since the last, once every scroll that moved it has ended (§3.3,
/// as w3c/csswg-drafts#14112 resolves it). Returns whether one does, or waits.
pub fn settle(declared: *Declared, core: *const Core, tape: *const Tape) enum { rests, waits, settles } {
    if (tape.declaredPositions().len == 0) return .rests;
    const scratch = tape.positionScratch().?;
    const scale = core.scene.scale;
    var has_settled = false;
    var has_waiting = false;
    entries: for (declared.entries.items) |*entry| {
        const placed = &(entry.placed orelse continue);
        const default = placed.default orelse continue;
        const by = movedSince(declared, tape, entry, placed, scale);
        if (@max(@abs(by.x), @abs(by.y)) * scale < 0.5) continue;
        var moves: Moves = .init(scratch, tape, default, if (tape.positionOf(entry.node) == .anchored) null else placed.container);
        while (moves.next()) |move| if (isScrolling(core, tape, move)) {
            has_waiting = true;
            continue :entries;
        };
        entry.settles = placed.follows;
        has_settled = true;
    }
    return if (has_settled) .settles else if (has_waiting) .waits else .rests;
}

/// Whether a scroll that is under way moves an anchor of `tape` by `move`.
fn isScrolling(core: *const Core, tape: *const Tape, move: Move) bool {
    const scratch = tape.positionScratch().?;
    const clip = switch (move.of) {
        .clip => |index| index,
        .sticky => |node| clip: {
            const sticky = &scratch.stickies.items[scratch.stickyOf(node) orelse return false];
            const follow = sticky.follow orelse break :clip sticky.clip;
            for (scratch.anchors.?.moves.items[follow.first..][0..follow.count]) |inner| if (isScrolling(core, tape, inner)) return true;
            return false;
        },
        .outside => Tape.Clip.none,
    };
    return scrolling.isUnderWay(core, if (clip == Tape.Clip.none) null else tape.clips.items[clip].key);
}

/// Whether a scroll since the last layout of `tape` changed which of its
/// elements fit or show, for which they have to lay out again.
pub fn isOutdated(declared: *Declared, tape: *const Tape, scale: f32) bool {
    // A layout that places no element leaves where the last one put them.
    if (tape.declaredPositions().len == 0) return false;
    const scratch = tape.positionScratch().?;
    for (declared.entries.items) |*entry| {
        const placed = &(entry.placed orelse continue);
        const by = movedSince(declared, tape, entry, placed, scale);
        const is_fitting = placed.fits(by, scale);
        if (entry.count != 0 and !is_fitting and !std.meta.eql(by, placed.by)) return true;
        if (isHiding(declared, scratch, tape, entry.properties.position_visibility, placed, is_fitting, scale) != entry.is_hidden) return true;
    }
    return false;
}

/// Whether `condition` hides an element that the last layout put where `placed`
/// says and that fits there where `is_fitting` (§6.6).
fn isHiding(declared: *const Declared, scratch: *const position.Scratch, tape: *const Tape, condition: style.anchor.Visibility, placed: *const Entry.Placed, is_fitting: bool, scale: f32) bool {
    if (condition.no_overflow and !is_fitting) return true;
    const default = placed.default orelse return condition.anchor_valid and placed.needs_default;
    if (!condition.anchor_visible) return false;
    if (default & Outside.mark != 0) return declared.outside.items[default & ~Outside.mark].anchor.?.is_hidden;
    if (visibility.isHidden(tape, default)) return true;
    // An anchor that is hidden so hides what stands against it.
    const parents = tape.nodes.items(.parent);
    var at = default;
    while (true) : (at = parents[at]) {
        if (declared.find(at)) |entry| if (entry.is_hidden) return true;
        if (at == 0) break;
    }
    const rect = if (column_anchor.isInFlow(tape)) column_anchor.rectIn(tape, default, null, scale) else position.rectOverLines(tape, default, scale) orelse position.exactRectOf(scratch, tape, default);
    return shownOf(scratch, tape, default, rect, placed.container, scale) == null;
}

/// What the clips around element `n` inside what `container` makes leave to see
/// of `all`, which it holds, and where they do, or null for nothing.
pub fn shownOf(scratch: *const position.Scratch, tape: *const Tape, n: u32, all: Rect, container: ?u32, scale: f32) ?Rect {
    var rect = all;
    if (n == container) return rect;
    if (isPlain(scratch)) {
        const clips = tape.clips.items;
        var clip = tape.clipAround(n);
        while (clip != Tape.Clip.none and clips[clip].node != container) : (clip = clips[clip].parent) {
            rect = within(tape, clip, rect, scale) orelse return null;
        }
        return rect;
    }
    rect = translated(rect, position.stickyOffset(tape, n, scale));
    var walk: position.Applying = .init(scratch, tape, n);
    while (walk.next()) |outer| {
        if (outer.node == container) return rect;
        if (!outer.applies) continue;
        if (tape.clipOf(outer.node)) |clip| rect = within(tape, clip, rect, scale) orelse return null;
        rect = translated(rect, position.stickyOffset(tape, outer.node, scale));
    }
    return rect;
}

/// What clip `index` of `tape` leaves to see of `inner`, which it holds, once it
/// has scrolled that, or null for nothing.
fn within(tape: *const Tape, index: u32, inner: Rect, scale: f32) ?Rect {
    // What a container holds moves to its start once every box has its place.
    const is_placing = if (tape.anchors()) |declared| declared.is_placing else false;
    const placed = tape.clips.items[index].placed(scale);
    const rect = translated(inner, if (is_placing) movedBy(tape, .{ .of = .{ .clip = index } }, scale) else .{ .x = -placed.x, .y = -placed.y });
    const shown = if (column_anchor.isInFlow(tape)) column_anchor.clipRectIn(tape, tape.clips.items[index], scale) else scene.clipRectOf(tape, index);
    const right = @min(rect.x + rect.w, shown.x + shown.w);
    const bottom = @min(rect.y + rect.h, shown.y + shown.h);
    const left = @max(rect.x, shown.x);
    const top = @max(rect.y, shown.y);
    if (right < left or bottom < top) return null;
    // Of an anchor with an area, some of that has to show.
    if (rect.w > 0 and rect.h > 0 and (right == left or bottom == top)) return null;
    return .{ .x = left, .y = top, .w = right - left, .h = bottom - top };
}

fn translated(rect: Rect, by: Point) Rect {
    return .{ .x = rect.x + by.x, .y = rect.y + by.y, .w = rect.w, .h = rect.h };
}

/// Whether the containing block and the element start at the high end of an
/// axis.
const Reversed = struct { container: bool, self: bool };

/// How the containing block of an element and the element read on screen.
const Ways = struct {
    container: Way,
    self: Way,

    const Way = struct {
        /// Whether its lines run up or down.
        is_upright: bool = false,
        /// Whether it starts at its right and at its bottom.
        is_reversed: [2]bool,

        fn of(tape: *const Tape, n: u32) Way {
            const turned = position.turnedFlows(tape) orelse return .{ .is_reversed = .{ tape.isRightToLeft(n), false } };
            return .{ .is_upright = turned.modes.items[n].isVertical(), .is_reversed = position.startsReversed(tape, n) };
        }
    };

    /// Those of element `n` of `tape`, which stands on that as on the screen,
    /// and of `container`, which makes its containing block.
    fn of(tape: *const Tape, container: ?u32, n: u32) Ways {
        return .{ .container = .of(tape, container orelse 0), .self = .of(tape, n) };
    }

    fn areaOf(ways: Ways, area: style.anchor.Area) style.anchor.Area {
        return area.onScreen(ways.container.is_upright, ways.self.is_upright);
    }
};

/// Writes into the position of `held` each length it takes from an anchor. One
/// that finds no anchor and has no fallback leaves the property at its initial
/// value (§3.2.1).
fn take(query: *const Query, held: *Held) Allocator.Error!void {
    const placement = &held.placement;
    const lengths = &placement.lengths;
    var taken: Taken.Iterator = .{ .calculations = &lengths.calculations };
    while (taken.next()) |one| {
        for (one.anchored.functions) |function| held.needs_default = held.needs_default or function.name == null;
        const found = try query.resolve(one);
        if (one.of == .inset) {
            const side = one.of.inset;
            const is_across = side == .left or side == .right;
            const is_following = found != null and try query.isFollowing(one, is_across);
            if (is_following) held.follows[if (is_across) 0 else 1] = true;
            switch (side) {
                inline else => |name| @field(held.moving, @tagName(name)) = is_following,
            }
        }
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
    key: Tape.Key,
    renews: [2]bool,
    default: ?u32,
    /// The element that makes the containing block of `n`, or null for the
    /// window, and that block.
    container: ?u32,
    block: Rect,
    ways: Ways,
    placement: *const Placement,

    /// The length that `taken` comes to, or null where it finds no anchor.
    fn resolve(query: *const Query, taken: Taken) Allocator.Error!?f32 {
        var lengths: [values.max_nodes]?f32 = undefined;
        const functions = taken.anchored.functions;
        for (functions, lengths[0..functions.len]) |function, *length| length.* = try query.lengthOf(function, taken.of);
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

    /// Whether an inset that takes `taken` goes where the default anchor does
    /// in a scroll: one of its functions names that, or an anchor that the same
    /// scroll container moves (§3.3).
    fn isFollowing(query: *const Query, taken: Taken, is_across: bool) Allocator.Error!bool {
        const default = query.default orelse return false;
        for (taken.anchored.functions) |function| {
            const found = try query.finder.of(function, query.n, query.default) orelse continue;
            if (found == default or query.finder.scrollerOf(found, is_across) == query.finder.scrollerOf(default, is_across)) return true;
        }
        return false;
    }

    fn lengthOf(query: *const Query, function: style.anchor.Function, of: Taken.Of) Allocator.Error!?f32 {
        const found = try query.finder.of(function, query.n, query.default) orelse return null;
        const rect = try query.finder.scrolledRectOf(found, query.container, query.key, query.renews);
        switch (function.takes) {
            .size => |dimension| {
                const is_across = switch (query.placement.turnedDimension(dimension)) {
                    .width => true,
                    .height => false,
                    .@"inline" => !query.ways.container.is_upright,
                    .block => query.ways.container.is_upright,
                    .self_inline => !query.ways.self.is_upright,
                    .self_block => query.ways.self.is_upright,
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
        const axis = @intFromBool(!is_across);
        const is_reversed = query.ways.container.is_reversed[axis];
        const is_self_reversed = query.ways.self.is_reversed[axis];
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

/// Whether element `n` of `tape` is a scroll container, which one that hides
/// what overflows it is too (css-overflow-3 §3.1).
pub fn isScrollContainer(tape: *const Tape, n: u32) bool {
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
