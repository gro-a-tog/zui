//! The rare group of the cascade's `Style` that holds the spacing and case of
//! text: the spacing, indent, tab size and transform of css-text-3, the font
//! properties no other field holds, and `text-box-edge` and `text-box-trim`.
//! Each is null where the element inherits, and the group is null while all
//! are. Texts take it as one `style.TextSpacing`, which `over` makes.

const std = @import("std");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const tree = @import("../tree.zig");
const text = @import("../../text.zig");
const fonts = @import("../fonts.zig");
const Emphasis = @import("Emphasis.zig");
const Wrapping = @import("Wrapping.zig");
const text_spacing = style.text_spacing;
const Spacing = @This();

letter_spacing: ?style.paint.AnyDistance = null,
word_spacing: ?style.paint.AnyDistance = null,
text_autospace: ?text.autospace.Autospace = null,
text_autospace_size: ?f32 = null,
hanging_punctuation: ?text_spacing.Hanging = null,
text_fit: ?text_spacing.Fit = null,
dominant_baseline: ?text.Baseline = null,
ruby_position: ?text_spacing.Ruby.Position = null,
ruby_align: ?text_spacing.Ruby.Align = null,
ruby_overhang: ?text_spacing.Ruby.Overhang = null,
writing_mode: ?style.WritingMode = null,
text_orientation: ?style.writing_mode.TextOrientation = null,
text_combine_upright: ?style.writing_mode.TextCombine = null,
text_indent: ?text_spacing.Indent = null,
tab_size: ?text_spacing.TabSize = null,
text_transform: ?text_spacing.Transform = null,
font_family: ?text.Family = null,
font_style: ?fonts.Slant = null,
font_stretch: ?text.Stretch = null,
font_size_adjust: ?text.SizeAdjust = null,
font_palette: ?text.Palette = null,
font_feature_settings: ?fonts.Settings = null,
font_variation_settings: ?fonts.Variations = null,
font_variant_ligatures: ?fonts.Ligatures = null,
font_variant_caps: ?text.Features.Caps = null,
font_variant_numeric: ?fonts.Numeric = null,
font_variant_east_asian: ?fonts.EastAsian = null,
font_variant_position: ?text.Features.Position = null,
font_kerning: ?text.Features.Kerning = null,
font_synthesis_weight: ?fonts.Synthesis = null,
font_synthesis_style: ?fonts.Synthesis = null,
font_synthesis_small_caps: ?fonts.Synthesis = null,
font_synthesis_position: ?fonts.Synthesis = null,
font_variant_alternates: ?fonts.Alternates = null,
font_variant_emoji: ?text.Features.Emoji = null,
font_language_override: ?text.LanguageSystem = null,
text_box_trim: ?text_spacing.TextBox.Trim = null,
text_box_edge: ?text_spacing.TextBox.Edge = null,
/// How the texts wrap, or null while the element sets none of it.
text_wrap: ?*const Wrapping = null,
/// The emphasis marks of the texts, or null while the element sets none of it.
emphasis: ?*const Emphasis = null,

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

/// The group that sets each property of a spacing, its variant too, to what
/// `whole` holds, as `Ui.styleText` does. The family and the slant inherit,
/// since the element's font holds them. `Wrapping.of` makes the wrapping.
pub fn of(whole: style.TextSpacing) Spacing {
    const variant = whole.variant;
    const features = variant.features;
    return .{
        .letter_spacing = whole.letterSpacing(),
        .word_spacing = whole.word_spacing,
        .text_autospace = whole.autospace,
        .text_autospace_size = whole.autospace_size,
        .hanging_punctuation = whole.hanging,
        .text_fit = whole.fit,
        .dominant_baseline = whole.dominant_baseline,
        .ruby_position = whole.ruby.position,
        .ruby_align = whole.ruby.alignment,
        .ruby_overhang = whole.ruby.overhang,
        .writing_mode = whole.writing.mode,
        .text_orientation = whole.writing.orientation,
        .text_combine_upright = whole.writing.combine,
        .text_indent = whole.text_indent,
        .tab_size = whole.tab_size,
        .text_transform = whole.text_transform,
        .font_stretch = variant.stretch,
        .font_size_adjust = variant.size_adjust,
        .font_palette = variant.palette,
        .font_feature_settings = variant.settings,
        .font_variation_settings = .{ .list = variant.variations },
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
        .font_synthesis_weight = .of(variant.synthesis.no_weight),
        .font_synthesis_style = .ofStyle(variant.synthesis),
        .font_synthesis_small_caps = .of(variant.synthesis.no_small_caps),
        .font_synthesis_position = .of(variant.synthesis.no_position),
        .font_variant_alternates = .{ .list = variant.alternates, .historical_forms = features.historical_forms },
        .font_variant_emoji = features.emoji,
        .font_language_override = variant.language_override,
        .text_box_trim = .{ .start = whole.text_box.trims_start, .end = whole.text_box.trims_end },
        .text_box_edge = .{ .over = whole.text_box.over, .under = whole.text_box.under },
        // `Styles.attachSpacing` sets any other.
        .emphasis = &Emphasis.initial,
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
    const letter = spacing.letter_spacing orelse inherited.letterSpacing();
    return .{
        .letter_spacing = letter.distance.px,
        .letter_share = letter.distance.percent,
        .letter_calculation = letter.calculation,
        .word_spacing = spacing.word_spacing orelse inherited.word_spacing,
        .autospace = spacing.text_autospace orelse inherited.autospace,
        .autospace_size = spacing.text_autospace_size orelse inherited.autospace_size,
        .hanging = spacing.hanging_punctuation orelse inherited.hanging,
        .fit = spacing.text_fit orelse inherited.fit,
        .dominant_baseline = spacing.dominant_baseline orelse inherited.dominant_baseline,
        .ruby = .{
            .position = spacing.ruby_position orelse inherited.ruby.position,
            .alignment = spacing.ruby_align orelse inherited.ruby.alignment,
            .overhang = spacing.ruby_overhang orelse inherited.ruby.overhang,
        },
        .writing = .{
            .mode = spacing.writing_mode orelse inherited.writing.mode,
            .orientation = spacing.text_orientation orelse inherited.writing.orientation,
            .combine = spacing.text_combine_upright orelse inherited.writing.combine,
        },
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
        // `Styles.spacingOf` puts the group's over these.
        .emphasis = inherited.emphasis,
        .overflow_strings = inherited.overflow_strings,
    };
}

/// The edges of a text's block that this group puts over `inherited`: its
/// `text-box-edge`, and each side its `text-box-trim` cuts. A side it leaves
/// is still cut where an ancestor cuts it, since that ancestor's first or
/// last line may stand inside this element.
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
pub fn variantOver(spacing: Spacing, inherited: text.Variant) text.Variant {
    var variant = inherited;
    var features = &variant.features;
    if (spacing.font_style) |slant| variant.oblique = slant.oblique;
    if (spacing.font_stretch) |stretch| variant.stretch = stretch;
    if (spacing.font_size_adjust) |adjust| variant.size_adjust = adjust;
    if (spacing.font_palette) |palette| variant.palette = palette;
    if (spacing.font_feature_settings) |settings| variant.settings = settings;
    if (spacing.font_variation_settings) |variations| variant.variations = variations.list;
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
    if (spacing.font_synthesis_weight) |synthesis| variant.synthesis.no_weight = synthesis == .none;
    if (spacing.font_synthesis_style) |synthesis| {
        variant.synthesis.no_style = synthesis == .none;
        variant.synthesis.oblique_only = synthesis == .oblique_only;
    }
    if (spacing.font_synthesis_small_caps) |synthesis| variant.synthesis.no_small_caps = synthesis == .none;
    if (spacing.font_synthesis_position) |synthesis| variant.synthesis.no_position = synthesis == .none;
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
    const own: Spacing = .{ .letter_spacing = .{}, .tab_size = .{ .amount = 4 } };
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
