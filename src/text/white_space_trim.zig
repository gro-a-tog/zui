//! `white-space-trim` (css-text-4 §4.2): the white space that a box takes
//! from around it and from its own ends, before any of it collapses.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Collapse = @import("wrapping.zig").Collapse;
const inline_layout = @import("../layout/inline.zig");
const Tape = @import("../Tape.zig");

/// The keywords a box sets, or none.
pub const Trim = bitpack struct(u8) {
    /// `discard-before`: the collapsible white space just before the box.
    before: bool = false,
    /// `discard-after`: the collapsible white space just after it.
    after: bool = false,
    /// `discard-inner`: the white space at both ends of what is inside it.
    inner: bool = false,
    _: u5 = 0,

    pub const none: Trim = .{};
};

/// The bytes of a text that its paragraph keeps.
pub const Cut = struct {
    /// The text, as an index into the tape's nodes.
    node: u32,
    start: u32 = 0,
    end: u32,
};

/// What of a text's white space a box takes.
const Taken = enum { collapsible, all };

/// An inline box that sets a trim, while its end is ahead.
const Open = struct {
    end: u32,
    trim: Trim,
    first: usize,
    /// Whether nothing but white space came inside it so far.
    is_leading: bool,
};

/// Finds the bytes that each text of paragraph `declared` keeps, into
/// `cuts` in declaration order. Out of line, as few sheets trim.
pub noinline fn gather(gpa: Allocator, tape: *const Tape, declared: Tape.Paragraph, scratch: *const inline_layout.Scratch, cuts: *std.ArrayList(Cut)) Allocator.Error!void {
    cuts.clearRetainingCapacity();
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    var walk: Walk = .{ .tape = tape, .cuts = cuts };
    defer walk.open.deinit(gpa);
    const end = ends[declared.node];
    // The anchor is the first element inside, and is no run.
    var n = declared.node + 2;
    while (n < end) {
        walk.closeBefore(n);
        switch (kinds[n]) {
            .text => try walk.text(gpa, n),
            .icon, .slot => walk.atomic(.none),
            .box => switch (levelOf(tape, n)) {
                .none => {},
                .out => {
                    n = ends[n];
                    continue;
                },
                .atomic => {
                    walk.atomic(if (inline_layout.isInlineBlock(tape, n)) scratch.trimOf(n) else .none);
                    n = ends[n];
                    continue;
                },
                .box => {
                    const trim = scratch.trimOf(n);
                    if (trim.before) walk.trimBack(walk.barrier, .collapsible);
                    if (trim != Trim.none) try walk.open.append(gpa, .{ .end = ends[n], .trim = trim, .first = cuts.items.len, .is_leading = trim.inner });
                },
            },
        }
        n += 1;
    }
    walk.closeBefore(end);
    if (scratch.trimOf(declared.node).inner) walk.trimBlock();
}

/// The bytes of `bytes`, the text at `node`, that `cuts` keep.
pub fn keptOf(cuts: []const Cut, node: u32, bytes: []const u8) []const u8 {
    const found = std.sort.binarySearch(Cut, cuts, node, struct {
        fn order(key: u32, cut: Cut) std.math.Order {
            return std.math.order(key, cut.node);
        }
    }.order) orelse return bytes;
    return bytes[cuts[found].start..cuts[found].end];
}

const Walk = struct {
    tape: *const Tape,
    cuts: *std.ArrayList(Cut),
    open: std.ArrayList(Open) = .empty,
    /// Whether the white space that comes next is just after a box that
    /// takes it.
    is_after: bool = false,
    /// The texts from the first atomic inline on, and from the last one
    /// on, which white space next to a box does not reach across.
    first_atomic: ?usize = null,
    barrier: usize = 0,

    fn text(walk: *Walk, gpa: Allocator, n: u32) Allocator.Error!void {
        const len = walk.runOf(n).len;
        try walk.cuts.append(gpa, .{ .node = n, .end = len });
        const cut = &walk.cuts.items[walk.cuts.items.len - 1];
        const bytes = walk.bytesOf(cut.*);
        const is_leading = for (walk.open.items) |box| {
            if (box.is_leading) break true;
        } else false;
        if (is_leading or walk.is_after) {
            const taken = walk.takenFrom(n, if (is_leading) .all else .collapsible);
            cut.start = @intCast(std.mem.findNone(u8, bytes, taken) orelse bytes.len);
        }
        if (cut.start < cut.end) walk.meetContent();
    }

    fn atomic(walk: *Walk, trim: Trim) void {
        if (trim.before) walk.trimBack(walk.barrier, .collapsible);
        walk.meetContent();
        walk.barrier = walk.cuts.items.len;
        if (walk.first_atomic == null) walk.first_atomic = walk.barrier;
        walk.is_after = trim.after;
    }

    /// Ends the white space just after a box and at the start of the open
    /// ones.
    fn meetContent(walk: *Walk) void {
        walk.is_after = false;
        for (walk.open.items) |*box| box.is_leading = false;
    }

    /// Ends each open box that ends before element `n`.
    fn closeBefore(walk: *Walk, n: u32) void {
        while (walk.open.items.len != 0 and walk.open.items[walk.open.items.len - 1].end <= n) {
            const box = walk.open.pop().?;
            if (box.trim.inner) walk.trimBack(@max(box.first, walk.barrier), .all);
            if (box.trim.after) walk.is_after = true;
        }
    }

    /// Takes the white space at the end of the texts from `first` on.
    fn trimBack(walk: *Walk, first: usize, which: Taken) void {
        var at = walk.cuts.items.len;
        while (at > first) {
            at -= 1;
            const cut = &walk.cuts.items[at];
            const bytes = walk.bytesOf(cut.*);
            const kept = if (std.mem.findLastNone(u8, bytes, walk.takenFrom(cut.node, which))) |last| last + 1 else 0;
            cut.end = cut.start + @as(u32, @intCast(kept));
            if (kept != 0) return;
        }
    }

    /// `discard-inner` on a block container: takes the white space at its
    /// start up to the last segment break before its content, and that at
    /// its end from the first segment break after it.
    fn trimBlock(walk: *Walk) void {
        const cuts = walk.cuts.items;
        var broken: ?usize = null;
        for (cuts[0 .. walk.first_atomic orelse cuts.len], 0..) |*cut, i| {
            const bytes = walk.bytesOf(cut.*);
            const solid = std.mem.findNone(u8, bytes, white) orelse bytes.len;
            if (std.mem.findLastAny(u8, bytes[0..solid], breaks)) |last| {
                for (cuts[broken orelse 0 .. i]) |*before| before.start = before.end;
                broken = i;
                cut.start += @intCast(last + 1);
            }
            if (solid != bytes.len) break;
        }
        var at = cuts.len;
        broken = null;
        while (at > walk.barrier) {
            at -= 1;
            const cut = &cuts[at];
            const bytes = walk.bytesOf(cut.*);
            const solid = if (std.mem.findLastNone(u8, bytes, white)) |last| last + 1 else 0;
            if (std.mem.findAnyPos(u8, bytes, solid, breaks)) |first| {
                for (cuts[at + 1 .. broken orelse cuts.len]) |*after| after.end = after.start;
                broken = at + 1;
                cut.end = cut.start + @as(u32, @intCast(first));
            }
            if (solid != 0) break;
        }
    }

    fn runOf(walk: *const Walk, n: u32) Tape.Text {
        return walk.tape.texts.items[walk.tape.nodes.items(.payload)[n]];
    }

    fn bytesOf(walk: *const Walk, cut: Cut) []const u8 {
        return walk.tape.textBytes(walk.runOf(cut.node))[cut.start..cut.end];
    }

    /// The characters of the text at `n` that a box takes.
    fn takenFrom(walk: *const Walk, n: u32, which: Taken) []const u8 {
        if (which == .all) return white;
        const run = walk.runOf(n);
        const collapse: Collapse = if (run.spacing == .none) .preserve else walk.tape.spacings.?.get(run.spacing).wrapping.collapse;
        return switch (collapse) {
            .collapse => white,
            .preserve_breaks => " \t",
            .preserve, .break_spaces, .preserve_spaces => "",
        };
    }
};

const white = " \t\n\r";
const breaks = "\n\r";

/// What element `n` of `tape` is to the white space around it.
fn levelOf(tape: *const Tape, n: u32) enum { box, atomic, none, out } {
    if (inline_layout.floatOf(tape, n) != .none or inline_layout.isOutOfFlow(tape, n)) return .out;
    return switch (inline_layout.levelOf(tape, n)) {
        .box, .ruby => .box,
        .atomic, .block => .atomic,
        .none => .none,
        .hidden => .out,
    };
}
