//! The rare group of the cascade's `Style` that holds the spacing and the
//! case of text: css-text-3's `letter-spacing` (§8.2), `word-spacing`
//! (§8.1), `text-indent` (§9.1), `tab-size` (§4.2) and `text-transform`
//! (§2.1), and with them css-fonts-4's `font-family` (§2.1), which no
//! other field holds. CSS inherits each, so each is null where the element
//! takes what the elements around it hand down, as `caption_side` is in
//! the table's group, and the group is null while all six are.
//!
//! The texts inside an element take the first five whole, as one
//! `style.TextSpacing`, which `over` makes from the group and the value the
//! element inherits, and the family in their font. Few elements set any of them, so an element that sets
//! none costs a null pointer, as section "How zui stores them" of
//! `docs/research/css-engine.md` designs.
//!
//! Modelled on `std.Target.Query` and how `resolveTargetQuery` in
//! std/zig/system.zig puts what a query sets over the native target: a
//! struct of optional fields, each put over a whole value where it is set.

const std = @import("std");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const tree = @import("../tree.zig");
const text = @import("../../text.zig");
const text_spacing = style.text_spacing;
const Spacing = @This();

letter_spacing: ?f32 = null,
word_spacing: ?style.Distance = null,
text_indent: ?text_spacing.Indent = null,
tab_size: ?text_spacing.TabSize = null,
text_transform: ?text_spacing.Transform = null,
font_family: ?text.Family = null,

/// Each property at its initial value: `normal` spacing, no indent, tabs
/// of eight spaces, no transform, and the family a text has by default.
pub const initial: Spacing = initial: {
    var spacing = of(.none);
    spacing.font_family = .sans;
    break :initial spacing;
};

/// The group that sets each property of a spacing to what `whole` holds,
/// as an element that declares a spacing with `Ui.styleText` sets all five,
/// and leaves the family to inherit.
pub fn of(whole: style.TextSpacing) Spacing {
    return .{
        .letter_spacing = whole.letter_spacing,
        .word_spacing = whole.word_spacing,
        .text_indent = whole.text_indent,
        .tab_size = whole.tab_size,
        .text_transform = whole.text_transform,
    };
}

/// Whether it sets a property of the spacing, and not only the family.
pub fn isSpacing(spacing: Spacing) bool {
    var family_only = spacing;
    family_only.font_family = null;
    return !std.meta.eql(family_only, Spacing{});
}

/// What the texts inside an element of this group take: each property of
/// the spacing it sets, and what `inherited` holds of the rest.
pub fn over(spacing: Spacing, inherited: style.TextSpacing) style.TextSpacing {
    return .{
        .letter_spacing = spacing.letter_spacing orelse inherited.letter_spacing,
        .word_spacing = spacing.word_spacing orelse inherited.word_spacing,
        .text_indent = spacing.text_indent orelse inherited.text_indent,
        .tab_size = spacing.tab_size orelse inherited.tab_size,
        .text_transform = spacing.text_transform orelse inherited.text_transform,
    };
}

/// The language whose case rules a transform that `element` sets follows:
/// that of the `lang` attribute of the element, or of the nearest element
/// around it that has one, as HTML gives an element its language.
pub fn languageOf(core: *const Core, element: tree.Element) text_spacing.Language {
    const lang: Tape.Attribute.Name = .fromName("lang");
    var ancestors: tree.Ancestors = .init(core, element);
    var at: ?tree.Element = element;
    while (at) |found| : (at = ancestors.next()) {
        if (tree.declaredBy(core, found).attribute(lang)) |tag| return .ofTag(tag);
    }
    return .other;
}

test over {
    const inherited: style.TextSpacing = .{ .letter_spacing = 2, .text_transform = .{ .case = .uppercase } };
    const own: Spacing = .{ .letter_spacing = 0, .tab_size = .{ .amount = 4 } };
    try std.testing.expectEqual(style.TextSpacing{
        .letter_spacing = 0,
        .tab_size = .{ .amount = 4 },
        .text_transform = .{ .case = .uppercase },
    }, own.over(inherited));
    try std.testing.expectEqual(style.TextSpacing.none, initial.over(inherited));
    try std.testing.expectEqual(inherited, (Spacing{}).over(inherited));
}
