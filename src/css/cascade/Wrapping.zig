//! The rare group of the cascade's `Style` that holds how text wraps: the
//! wrapping properties of css-text-3 and css-text-4, and `text-overflow` and
//! `line-clamp` of css-overflow. A null field takes what the ancestors hand
//! down, and the group is null while all are. `line-clamp` is handed down
//! marked with its element, so the texts inside count rows against one clamp.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("../classes.zig");
const text_wrap = @import("../../text/wrapping.zig");
const Trim = @import("../../text/white_space_trim.zig").Trim;
const Side = text_wrap.text_overflow.Side;
const Sides = text_wrap.text_overflow.Sides;
const Wrapping = @This();

white_space_collapse: ?text_wrap.Collapse = null,
text_wrap_mode: ?text_wrap.Mode = null,
text_wrap_style: ?text_wrap.Style = null,
overflow_wrap: ?text_wrap.OverflowWrap = null,
word_break: ?text_wrap.WordBreak = null,
line_break: ?text_wrap.LineBreak = null,
hyphens: ?text_wrap.Hyphens = null,
text_align_last: ?text_wrap.AlignLast = null,
text_justify: ?text_wrap.Justify = null,
text_overflow: ?text_wrap.Overflow = null,
/// The strings that `text_overflow` shows where it is `strings`, and
/// otherwise ignored.
text_overflow_strings: ?*const text_wrap.text_overflow.Sides = null,
line_clamp: ?text_wrap.Clamp = null,
/// css-overflow-4's `block-ellipsis` (§4.2), with `clip` for `no-ellipsis`, and
/// `continue` (§5.3), which `Style.settleBox` puts into `line_clamp`.
block_ellipsis: ?*const text_wrap.text_overflow.Side = null,
continues: ?text_wrap.Continue = null,
/// Null is `none`: it acts on the element's own box and no text takes it.
white_space_trim: ?Trim = null,
/// Null is `auto`: it acts on the element's own box too.
wrap_inside: ?text_wrap.Inside = null,
/// `-webkit-box-orient`, which no element hands down and the cascade reads
/// alone, in `Style.settleBox`.
box_orient: ?classes.BoxOrient = null,

/// Each property at its initial value.
pub const initial: Wrapping = .of(.initial);

/// The group that sets each property to what `whole` holds, as an element
/// that declares a spacing with `Ui.styleText` sets all of it.
pub fn of(whole: text_wrap.Wrapping) Wrapping {
    return .{
        .white_space_collapse = whole.collapse,
        .text_wrap_mode = whole.mode,
        .text_wrap_style = whole.style,
        .overflow_wrap = whole.overflow_wrap,
        .word_break = whole.word_break,
        .line_break = whole.line_break,
        .hyphens = whole.hyphens,
        .text_align_last = whole.align_last,
        .text_justify = whole.justify,
        .text_overflow = whole.overflow,
        .line_clamp = whole.clamp,
    };
}

/// What the texts inside an element of this group take: each property it
/// sets, and what `inherited` holds of the rest.
pub fn over(group: Wrapping, inherited: text_wrap.Wrapping) text_wrap.Wrapping {
    return .{
        .collapse = group.white_space_collapse orelse inherited.collapse,
        .mode = group.text_wrap_mode orelse inherited.mode,
        .style = group.text_wrap_style orelse inherited.style,
        .overflow_wrap = group.overflow_wrap orelse inherited.overflow_wrap,
        .word_break = group.word_break orelse inherited.word_break,
        .line_break = group.line_break orelse inherited.line_break,
        .hyphens = group.hyphens orelse inherited.hyphens,
        .align_last = group.text_align_last orelse inherited.align_last,
        .justify = group.text_justify orelse inherited.justify,
        .overflow = group.text_overflow orelse .unset,
        .clamp = group.clampOver(inherited.clamp),
        .clamp_owner = if (group.line_clamp != null) 0 else inherited.clamp_owner,
    };
}

/// Puts `continue` into the clamp of an element that sets it.
pub fn settleClamp(group: *Wrapping) void {
    const continues = group.continues orelse return;
    if (continues == .normal) {
        group.line_clamp = .none;
        return;
    }
    var clamp = group.line_clamp orelse text_wrap.Clamp.none;
    // `max-lines` starts as `auto`.
    if (clamp.lines == 0) clamp.is_auto = true;
    clamp.is_container = true;
    clamp.is_legacy = continues == .legacy;
    group.line_clamp = clamp;
}

/// The clamp its texts take over `inherited`, whose ellipsis inherits
/// (css-overflow-4 §4.2).
fn clampOver(group: *const Wrapping, inherited: text_wrap.Clamp) text_wrap.Clamp {
    var clamp = group.line_clamp orelse inherited;
    if (group.block_ellipsis) |side| {
        clamp.has_ellipsis = side.isShown();
    } else if (group.continues != null) {
        clamp.has_ellipsis = inherited.has_ellipsis;
    }
    return clamp;
}

/// The strings its texts take over those of `inherited`, written into `arena`
/// where the two combine: its own `text-overflow`, which does not inherit, and
/// its `block-ellipsis`, which does.
pub fn stringsOver(group: *const Wrapping, arena: Allocator, inherited: ?*const Sides) Allocator.Error!?*const Sides {
    const outer: Side = if (inherited) |sides| sides.block else .clip;
    const own = if (group.block_ellipsis) |side| (if (side.kind == .string) side.* else Side.clip) else outer;
    if (own.kind == .clip) return group.text_overflow_strings;
    const made = try arena.create(Sides);
    made.* = if (group.text_overflow_strings) |sides| sides.* else .{};
    made.block = own;
    return made;
}

/// What an element of group `group`, or of none, hands its texts of `made`,
/// as the element at `node` with inline overflow `overflow_x`: no
/// `text-overflow` unless it sets one and clips (css-overflow-3 §3.2), and a
/// clamp it sets marked as its own.
pub fn scope(group: ?*const Wrapping, made: text_wrap.Wrapping, node: u32, overflow_x: classes.Overflow) text_wrap.Wrapping {
    var result = made;
    const own = group orelse &Wrapping{};
    if (own.text_overflow == null or overflow_x == .visible) result.overflow = .unset;
    if (own.line_clamp != null) result.clamp_owner = if (result.isClamped()) text_wrap.Wrapping.ownerOf(node) else 0;
    return result;
}

test over {
    const inherited: text_wrap.Wrapping = .{ .collapse = .collapse, .mode = .wrap, .overflow_wrap = .anywhere };
    const own: Wrapping = .{ .text_wrap_mode = .nowrap, .line_clamp = .of(3, true) };
    try std.testing.expectEqual(text_wrap.Wrapping{
        .collapse = .collapse,
        .mode = .nowrap,
        .overflow_wrap = .anywhere,
        .clamp = .of(3, true),
    }, own.over(inherited));
    try std.testing.expectEqual(text_wrap.Wrapping.initial, initial.over(inherited));
    // `text-overflow` is not inherited, and `line-clamp` keeps its owner.
    const clamped: text_wrap.Wrapping = .{ .overflow = .ellipsis, .clamp = .of(2, true), .clamp_owner = 7 };
    try std.testing.expectEqual(text_wrap.Wrapping{ .clamp = .of(2, true), .clamp_owner = 7 }, (Wrapping{}).over(clamped));
    try std.testing.expectEqual(inherited, (Wrapping{}).over(inherited));
    try std.testing.expectEqual(text_wrap.Wrapping.none, Wrapping.of(.none).over(inherited));
}

test scope {
    const own: Wrapping = .{ .text_overflow = .ellipsis, .line_clamp = .of(3, false) };
    const made = own.over(.none);
    try std.testing.expectEqual(text_wrap.Wrapping{ .overflow = .ellipsis, .clamp = .of(3, false), .clamp_owner = 9 }, scope(&own, made, 9, .hidden));
    // An overflow left visible gives `text-overflow` no effect.
    try std.testing.expectEqual(text_wrap.Overflow.unset, scope(&own, made, 9, .visible).overflow);
    // An element that sets neither hands a clamp on, with its owner.
    const handed: text_wrap.Wrapping = .{ .clamp = .of(3, false), .clamp_owner = 2 };
    try std.testing.expectEqual(handed, scope(null, handed, 9, .hidden));
}

test {
    _ = @import("text_wrap_examples.zig");
}
