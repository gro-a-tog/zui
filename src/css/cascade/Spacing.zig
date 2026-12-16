//! The rare group of the cascade's `Style` that holds the spacing and the
//! case of text: css-text-3's `letter-spacing` (§8.2), `word-spacing`
//! (§8.1), `text-indent` (§9.1), `tab-size` (§4.2) and `text-transform`
//! (§2.1), and with them the properties of a font that no other field
//! holds: css-fonts-4's `font-family` (§2.1), `font-style` (§2.3),
//! `font-width` (§2.4), `font-synthesis` (§2.8), the `font-variant-*`
//! properties (§6), among them `font-variant-alternates` (§6.8) and
//! `font-variant-emoji` (§9.3), `font-kerning` (§6.5),
//! `font-feature-settings` (§7.1) and `font-language-override`. CSS
//! inherits each, so each is null where the element takes what the
//! elements around it hand down, as `caption_side` is in the table's
//! group, and the group is null while all are.
//!
//! css-inline-3's `text-box-edge` (§5.2) is one more of them, and its
//! `text-box-trim` (§5.3) is here though CSS does not inherit it: `scope`
//! hands the texts inside the element each side it trims, marked with the
//! element, as `Wrapping.scope` hands them a clamp, and
//! `Style.Property.isInherited` still says CSS's answer.
//!
//! The texts inside an element take the first five whole, as one
//! `style.TextSpacing`, which `over` makes from the group and the value the
//! element inherits, with the variant of their font that the font's
//! properties make, and the family and the slant in their font. Few
//! elements set any of them, so an element that sets none costs a null
//! pointer, as section "How zui stores them" of
//! `docs/research/css-engine.md` designs.
//!
//! How the texts wrap hangs off it as a group of its own, `text_wrap`,
//! which `over` puts into the spacing too, so that an element that sets a
//! spacing and no wrapping costs a null pointer more.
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
const fonts = @import("../fonts.zig");
const Wrapping = @import("Wrapping.zig");
const text_spacing = style.text_spacing;
const Spacing = @This();

letter_spacing: ?f32 = null,
word_spacing: ?style.Distance = null,
text_indent: ?text_spacing.Indent = null,
tab_size: ?text_spacing.TabSize = null,
text_transform: ?text_spacing.Transform = null,
font_family: ?text.Family = null,
font_style: ?fonts.Slant = null,
font_stretch: ?text.Stretch = null,
font_feature_settings: ?fonts.Settings = null,
font_variant_ligatures: ?fonts.Ligatures = null,
font_variant_caps: ?text.Features.Caps = null,
font_variant_numeric: ?fonts.Numeric = null,
font_variant_east_asian: ?fonts.EastAsian = null,
font_variant_position: ?text.Features.Position = null,
font_kerning: ?text.Features.Kerning = null,
font_synthesis: ?text.Synthesis = null,
font_variant_alternates: ?fonts.Alternates = null,
font_variant_emoji: ?text.Features.Emoji = null,
font_language_override: ?text.LanguageSystem = null,
text_box_trim: ?text_spacing.TextBox.Trim = null,
text_box_edge: ?text_spacing.TextBox.Edge = null,
/// How the texts wrap, or null while the element sets none of it.
text_wrap: ?*const Wrapping = null,

/// Each property at its initial value: `normal` spacing, no indent, tabs
/// of eight spaces, no transform, the family a text has by default, an
/// upright face, every property of the variant at its own, and each of
/// the wrapping at its own.
pub const initial: Spacing = initial: {
    var spacing = of(.none);
    spacing.font_family = .sans;
    spacing.font_style = .normal;
    spacing.text_wrap = &Wrapping.initial;
    break :initial spacing;
};

/// The group that sets each property of a spacing to what `whole` holds,
/// as an element that declares a spacing with `Ui.styleText` sets all of
/// it, its variant too, and leaves the family and the slant to inherit,
/// which the element's font holds. Its wrapping is a group of its own,
/// which `Wrapping.of` makes from `whole.wrapping`.
pub fn of(whole: style.TextSpacing) Spacing {
    const variant = whole.variant;
    const features = variant.features;
    return .{
        .letter_spacing = whole.letter_spacing,
        .word_spacing = whole.word_spacing,
        .text_indent = whole.text_indent,
        .tab_size = whole.tab_size,
        .text_transform = whole.text_transform,
        .font_stretch = variant.stretch,
        .font_feature_settings = variant.settings,
        .font_variant_ligatures = .{
            .common = features.common_ligatures,
            .discretionary = features.discretionary_ligatures,
            .historical = features.historical_ligatures,
            .contextual = features.contextual,
        },
        .font_variant_caps = features.caps,
        .font_variant_numeric = .{
            .figures = features.figures,
            .spacing = features.figure_spacing,
            .fractions = features.fractions,
            .ordinal = features.ordinal,
            .slashed_zero = features.slashed_zero,
        },
        .font_variant_east_asian = .{ .variant = features.east_asian, .width = features.east_asian_width, .ruby = features.ruby },
        .font_variant_position = features.position,
        .font_kerning = features.kerning,
        .font_synthesis = variant.synthesis,
        .font_variant_alternates = .{ .list = variant.alternates, .historical_forms = features.historical_forms },
        .font_variant_emoji = features.emoji,
        .font_language_override = variant.language_override,
        .text_box_trim = .{ .start = whole.text_box.trims_start, .end = whole.text_box.trims_end },
        .text_box_edge = .{ .over = whole.text_box.over, .under = whole.text_box.under },
    };
}

/// Whether it sets a property that a text's `style.TextSpacing` holds:
/// one of the spacing, or one of the font's variant, which an oblique's
/// angle is. The family and an upright or italic slant go to the font.
pub fn isSpacing(spacing: Spacing) bool {
    var others = spacing;
    others.font_family = null;
    if (others.font_style) |slant| {
        if (slant.oblique == 0) others.font_style = null;
    }
    return !std.meta.eql(others, Spacing{});
}

/// What the texts inside an element of this group take: each property of
/// the spacing and of the variant it sets, and what `inherited` holds of
/// the rest.
pub fn over(spacing: Spacing, inherited: style.TextSpacing) style.TextSpacing {
    return .{
        .letter_spacing = spacing.letter_spacing orelse inherited.letter_spacing,
        .word_spacing = spacing.word_spacing orelse inherited.word_spacing,
        .text_indent = spacing.text_indent orelse inherited.text_indent,
        .tab_size = spacing.tab_size orelse inherited.tab_size,
        .text_transform = spacing.text_transform orelse inherited.text_transform,
        .variant = spacing.variantOver(inherited.variant),
        .wrapping = if (spacing.text_wrap) |group| group.over(inherited.wrapping) else inherited.wrapping,
        // No property of the cascade sets it: `css/hyphenation.zig` puts
        // a sheet's over the spacing, and `Styles.spacingOf` an element's
        // own.
        .hyphenation = inherited.hyphenation,
        .text_box = spacing.textBoxOver(inherited.text_box),
    };
}

/// The edges of a text's block that this group puts over `inherited`: its
/// `text-box-edge`, and each side its `text-box-trim` cuts, which the
/// element that declared them with `Ui.styleText` hands down as it
/// declared them. A side it leaves is still cut where an element around
/// it cuts it, since that element's first or last line may stand inside
/// this one.
fn textBoxOver(spacing: Spacing, inherited: text_spacing.TextBox) text_spacing.TextBox {
    var box = inherited;
    if (spacing.text_box_edge) |edge| {
        box.over = edge.over;
        box.under = edge.under;
    }
    const trim = spacing.text_box_trim orelse return box;
    if (trim.start) {
        box.trims_start = true;
        box.start_owner = 0;
    }
    if (trim.end) {
        box.trims_end = true;
        box.end_owner = 0;
    }
    return box;
}

/// `made`, what an element of the group `group` hands its texts, as the
/// element at `node` hands it: with each side its `text-box-trim` cuts
/// marked as its own (css-inline-3 §5.3).
pub fn scope(group: Spacing, made: text_spacing.TextBox, node: u32) text_spacing.TextBox {
    var result = made;
    const trim = group.text_box_trim orelse return result;
    if (trim.start) result.start_owner = text_spacing.TextBox.ownerOf(node);
    if (trim.end) result.end_owner = text_spacing.TextBox.ownerOf(node);
    return result;
}

/// The variant of a font that this group's font properties put over
/// `inherited`, each property whole, as each is inherited on its own.
fn variantOver(spacing: Spacing, inherited: text.Variant) text.Variant {
    var variant = inherited;
    var features = &variant.features;
    if (spacing.font_style) |slant| variant.oblique = slant.oblique;
    if (spacing.font_stretch) |stretch| variant.stretch = stretch;
    if (spacing.font_feature_settings) |settings| variant.settings = settings;
    if (spacing.font_variant_ligatures) |ligatures| {
        features.common_ligatures = ligatures.common;
        features.discretionary_ligatures = ligatures.discretionary;
        features.historical_ligatures = ligatures.historical;
        features.contextual = ligatures.contextual;
    }
    if (spacing.font_variant_caps) |caps| features.caps = caps;
    if (spacing.font_variant_numeric) |numeric| {
        features.figures = numeric.figures;
        features.figure_spacing = numeric.spacing;
        features.fractions = numeric.fractions;
        features.ordinal = numeric.ordinal;
        features.slashed_zero = numeric.slashed_zero;
    }
    if (spacing.font_variant_east_asian) |east_asian| {
        features.east_asian = east_asian.variant;
        features.east_asian_width = east_asian.width;
        features.ruby = east_asian.ruby;
    }
    if (spacing.font_variant_position) |position| features.position = position;
    if (spacing.font_kerning) |kerning| features.kerning = kerning;
    if (spacing.font_synthesis) |synthesis| variant.synthesis = synthesis;
    if (spacing.font_variant_alternates) |alternates| {
        variant.alternates = alternates.list;
        features.historical_forms = alternates.historical_forms;
    }
    if (spacing.font_variant_emoji) |emoji| features.emoji = emoji;
    if (spacing.font_language_override) |system| variant.language_override = system;
    return variant;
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
    try std.testing.expectEqual(style.TextSpacing{ .wrapping = .initial }, initial.over(inherited));
    try std.testing.expectEqual(inherited, (Spacing{}).over(inherited));
}

test scope {
    // An element that trims its end leaves the start that an element
    // around it trims, and takes the edges it inherits.
    const inherited: style.TextSpacing = .{ .text_box = .{ .trims_start = true, .start_owner = 3, .over = .cap } };
    const own: Spacing = .{ .text_box_trim = .{ .end = true } };
    const made = scope(own, own.over(inherited).text_box, 9);
    try std.testing.expectEqual(text_spacing.TextBox{ .trims_start = true, .trims_end = true, .start_owner = 3, .end_owner = 9, .over = .cap }, made);
    // `text-box-trim: none` cuts nothing more and nothing less.
    const none: Spacing = .{ .text_box_trim = .{}, .text_box_edge = .{ .under = .alphabetic } };
    try std.testing.expectEqual(text_spacing.TextBox{ .trims_start = true, .start_owner = 3, .under = .alphabetic }, scope(none, none.over(inherited).text_box, 9));
}

test "a font's properties go over the variant it inherits, each whole" {
    const inherited: style.TextSpacing = .{ .variant = .{ .features = .{ .caps = .small_caps, .figures = .oldstyle } } };
    const own: Spacing = .{ .font_variant_numeric = .{ .spacing = .tabular }, .font_style = .{ .italic = true, .oblique = 10 } };
    const made = own.over(inherited).variant;
    try std.testing.expectEqual(text.Features.Caps.small_caps, made.features.caps);
    // `font-variant-numeric` sets all of its keywords, so the inherited
    // old-style figures are gone.
    try std.testing.expectEqual(text.Features.Figures.normal, made.features.figures);
    try std.testing.expectEqual(text.Features.FigureSpacing.tabular, made.features.figure_spacing);
    try std.testing.expectEqual(10, made.oblique);
    try std.testing.expect(own.isSpacing());
    try std.testing.expect(!(Spacing{ .font_family = .serif, .font_style = .{ .italic = true } }).isSpacing());
    // `font-language-override` sets the language system and leaves the
    // language, and `normal` takes back the one an element around sets.
    const turkish: style.TextSpacing = .{ .variant = .{ .language = .of("de"), .language_override = text.LanguageSystem.of("TRK").? } };
    try std.testing.expectEqual(text.LanguageSystem.of("TRK").?, (Spacing{}).over(turkish).variant.language_override);
    const reset = (Spacing{ .font_language_override = .normal }).over(turkish).variant;
    try std.testing.expect(!reset.overridesLanguage());
    try std.testing.expectEqual(text.Language.of("de"), reset.language);
    try std.testing.expect((Spacing{ .font_language_override = .normal }).isSpacing());
}
