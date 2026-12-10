//! The rare group of the cascade's `Style` that holds how text wraps:
//! css-text-4's `white-space-collapse` (§4.1), `text-wrap-mode` (§6.1) and
//! `text-wrap-style` (§6.2), which `white-space` and `text-wrap` set,
//! css-text-3's `overflow-wrap` (§5.5), `word-break` (§5.2), `line-break`
//! (§5.3), `hyphens` (§5.4), `text-align-last` (§7.2) and `text-justify`
//! (§7.4), and css-overflow's `text-overflow` and `line-clamp`. Each is
//! null where the element takes what the elements around it hand down,
//! and the group is null while all are.
//!
//! It hangs off the group of the spacing, `Spacing.text_wrap`, since the
//! texts inside an element take it in their `style.TextSpacing`, which
//! `Spacing.over` makes. An element that sets none of these costs no more
//! than one that sets no spacing, and one that sets a spacing alone a null
//! pointer more.
//!
//! CSS inherits all but `text-overflow` and `line-clamp`. An element hands
//! its texts a `text-overflow` only where it sets one itself and clips its
//! inline overflow, as `scope` says, and `Styles` hands the elements inside
//! it none. zui hands `line-clamp` down within the spacing, marked with the
//! element that set it, so that the texts of the elements inside a clamped
//! one count their rows against its clamp together, as css-overflow-4
//! counts the lines of a block across the blocks inside it and WebKit
//! clamps them. `Style.Property.isInherited` still says CSS's answer, which
//! is what `unset` reads.
//!
//! Modelled on `Spacing.zig` beside it, and so on `std.Target.Query` and
//! `resolveTargetQuery` in std/zig/system.zig: a struct of optional fields,
//! each put over a whole value where it is set.

const std = @import("std");
const classes = @import("../classes.zig");
const text_wrap = @import("../../text/wrapping.zig");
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
line_clamp: ?text_wrap.Clamp = null,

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
        .clamp = group.line_clamp orelse inherited.clamp,
        .clamp_owner = if (group.line_clamp != null) 0 else inherited.clamp_owner,
    };
}

/// `made`, what an element of the group `group`, or of none when it is
/// null, hands its texts, as the element at `node` whose inline overflow
/// is `overflow_x` hands it: with no `text-overflow` it does not set
/// itself or that its overflow leaves visible, where css-overflow-3 §3.2
/// gives it no effect, and with a clamp it sets marked as its own, which
/// `line-clamp` with no number does not need.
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
