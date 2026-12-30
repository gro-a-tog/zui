//! Every CSS property, and what zui does with each: the properties a class
//! sets on `style.Box` or hands down as `style.Inherited`, and the rest,
//! which a parsed sheet keeps for the cascade.

const std = @import("std");
const tokenizer = @import("tokenizer.zig");

/// The sorted names, from the W3C's index.
pub const names = @import("property_names.zig").names;

/// A property a declaration names: an index into `names`, or one of the
/// two kinds whose names CSS does not list.
pub const Name = enum(u16) {
    /// A custom property, `--name`, whose name is the author's.
    custom = std.math.maxInt(u16),
    /// A vendor's property, such as `-webkit-appearance`.
    vendor = std.math.maxInt(u16) - 1,
    /// A descriptor of an at-rule, such as `src` in `@font-face`, or a name
    /// a `@font-feature-values` block gives a feature.
    descriptor = std.math.maxInt(u16) - 2,
    _,

    /// The property's name as `names` has it, or null for a custom or a
    /// vendor's property, whose name is in the sheet.
    pub fn text(name: Name) ?[]const u8 {
        return switch (name) {
            .custom, .vendor, .descriptor => null,
            _ => names[@backingInt(name)],
        };
    }

    /// Whether `names` has the name and it starts with `prefix`, told from
    /// where it stands, since `names` is in order.
    pub fn startsWith(name: Name, comptime prefix: []const u8) bool {
        const start, const end = comptime rangeOf(prefix);
        return @backingInt(name) >= start and @backingInt(name) < end;
    }
};

/// The property `raw` names, compared as CSS compares property names, or
/// null when CSS defines no such property.
pub fn lookup(raw: []const u8) ?Name {
    if (raw.len >= 2 and raw[0] == '-' and raw[1] == '-') return .custom;
    if (raw.len >= 2 and (raw[0] == '\\' or raw[1] == '\\') and isDashed(raw)) return .custom;
    const is_prefixed = raw.len >= 2 and raw[0] == '-';
    var buffer: [64]u8 = undefined;
    var len: usize = 0;
    var it: tokenizer.CodePoints = .{ .raw = raw };
    while (it.next()) |c| {
        if (len == buffer.len or c > 0x7f) return if (is_prefixed) .vendor else null;
        buffer[len] = std.ascii.toLower(@intCast(c));
        len += 1;
    }
    const key: []const u8 = buffer[0..len];
    if (is_prefixed) return prefixed.get(key) orelse .vendor;
    if (key.len == 0 or !std.ascii.isLower(key[0])) return null;
    const start: usize = first_letters[key[0] - 'a'];
    const index = start + (std.sort.binarySearch([]const u8, names[start..first_letters[key[0] - 'a' + 1]], key, orderName) orelse return null);
    inline for (aliases) |alias| {
        if (index == comptime indexOf(alias[0])) return @fromBackingInt(@as(u16, comptime indexOf(alias[1])));
    }
    return @fromBackingInt(@intCast(index));
}

/// Where the names that start with each letter start in `names`, after those
/// that keep a prefix, and last how many names there are.
const first_letters: [27]u16 = starts: {
    @setEvalBranchQuota(100_000);
    var starts: [27]u16 = undefined;
    var at: u16 = 0;
    while (names[at][0] == '-') at += 1;
    for (starts[0..26], 'a'..) |*start, letter| {
        start.* = at;
        while (at < names.len and names[at][0] == letter) at += 1;
    }
    std.safety.assert(at == names.len);
    starts[26] = at;
    break :starts starts;
};

/// Whether `raw` starts with two dashes once its escapes are decoded.
fn isDashed(raw: []const u8) bool {
    var it: tokenizer.CodePoints = .{ .raw = raw };
    return it.next() == '-' and it.next() == '-';
}

/// The place of `name` in `names`, which holds it.
fn indexOf(comptime name: []const u8) usize {
    @setEvalBranchQuota(100_000);
    return std.sort.binarySearch([]const u8, &names, name, orderName).?;
}

/// The legacy names that css-align-3 §8.3 keeps for the gaps, each with the
/// property it is an alias of, which a declaration that names it names
/// instead.
const aliases = [_]struct { []const u8, []const u8 }{
    .{ "grid-column-gap", "column-gap" },
    .{ "grid-gap", "gap" },
    .{ "grid-row-gap", "row-gap" },
    // css-text-3 §5.5 keeps `word-wrap` as an alias of `overflow-wrap`.
    .{ "word-wrap", "overflow-wrap" },
};

/// The properties whose names keep a prefix, which `lookup` reads as
/// themselves or as the property each is an alias of.
const prefixed: std.StaticStringMap(Name) = .initComptime(prefixes: {
    // The aliases of the Compatibility Standard §3.4.1.
    const aliased = [_][]const u8{
        "align-content",           "align-items",                "align-self",                 "animation",                 "animation-delay",
        "animation-direction",     "animation-duration",         "animation-fill-mode",        "animation-iteration-count", "animation-name",
        "animation-play-state",    "animation-timing-function",  "backface-visibility",        "background-clip",           "background-origin",
        "background-size",         "border-bottom-left-radius",  "border-bottom-right-radius", "border-radius",             "border-top-left-radius",
        "border-top-right-radius", "box-decoration-break",       "box-shadow",                 "box-sizing",                "filter",
        "flex",                    "flex-basis",                 "flex-direction",             "flex-flow",                 "flex-grow",
        "flex-shrink",             "flex-wrap",                  "justify-content",            "mask",                      "mask-clip",
        "mask-composite",          "mask-image",                 "mask-origin",                "mask-position",             "mask-repeat",
        "mask-size",               "order",                      "perspective",                "perspective-origin",        "transform",
        "transform-origin",        "transform-style",            "transition",                 "transition-delay",          "transition-duration",
        "transition-property",     "transition-timing-function",
        // css-ui-4 §6.2.
        "user-select",
    };
    const others = [_]struct { []const u8, []const u8 }{
        // css-overflow-4 §webkit-line-clamp keeps the two for the pages that
        // clamp with them.
        .{ "-webkit-line-clamp", "-webkit-line-clamp" },
        .{ "-webkit-box-orient", "-webkit-box-orient" },
        // The Compatibility Standard §3.6.
        .{ "-webkit-text-fill-color", "-webkit-text-fill-color" },
        // The mappings of the Compatibility Standard §3.4.4.
        .{ "-webkit-box-align", "align-items" },
        .{ "-webkit-box-flex", "flex-grow" },
        .{ "-webkit-box-ordinal-group", "order" },
        .{ "-webkit-box-pack", "justify-content" },
    };
    var list: [aliased.len + others.len]struct { []const u8, Name } = undefined;
    for (aliased, list[0..aliased.len]) |name, *entry| entry.* = .{ "-webkit-" ++ name, @fromBackingInt(@as(u16, indexOf(name))) };
    for (others, list[aliased.len..]) |other, *entry| entry.* = .{ other[0], @fromBackingInt(@as(u16, indexOf(other[1]))) };
    break :prefixes list;
});

fn orderName(key: []const u8, name: []const u8) std.math.Order {
    return std.mem.order(u8, key, name);
}

/// Where the names that start with `prefix` start and end in `names`.
fn rangeOf(comptime prefix: []const u8) struct { usize, usize } {
    @setEvalBranchQuota(100_000);
    return std.sort.equalRange([]const u8, &names, prefix, orderPrefix);
}

fn orderPrefix(prefix: []const u8, name: []const u8) std.math.Order {
    return std.mem.order(u8, prefix, name[0..@min(prefix.len, name.len)]);
}

/// The descriptors of the at-rules whose blocks hold descriptors, from
/// CSS Fonts Level 4 and 5, CSS Counter Styles Level 3, CSS Properties and
/// Values API Level 1, CSS View Transitions Level 2 and CSS Paged Media
/// Level 3.
pub const descriptors = struct {
    pub const font_face = [_][]const u8{
        "ascent-override",       "descent-override",        "font-display",        "font-family",
        "font-feature-settings", "font-language-override",  "font-named-instance", "font-stretch",
        "font-style",            "font-variation-settings", "font-weight",         "font-width",
        "line-gap-override",     "size-adjust",             "src",                 "unicode-range",
    };
    pub const counter_style = [_][]const u8{ "additive-symbols", "fallback", "negative", "pad", "prefix", "range", "speak-as", "suffix", "symbols", "system" };
    pub const property = [_][]const u8{ "inherits", "initial-value", "syntax" };
    pub const font_palette_values = [_][]const u8{ "base-palette", "font-family", "override-colors" };
    pub const font_feature_values = [_][]const u8{"font-display"};
    pub const view_transition = [_][]const u8{ "navigation", "types" };
    /// `@page` takes these beside the properties.
    pub const page = [_][]const u8{ "bleed", "marks", "page-orientation", "size" };
};

/// Whether `raw` names one of `list`, compared as CSS compares names.
pub fn isDescriptor(list: []const []const u8, raw: []const u8) bool {
    for (list) |name| {
        if (tokenizer.eqlKeyword(raw, name)) return true;
    }
    return false;
}

/// Where a mapped property's value goes.
pub const Target = enum {
    /// A field of `style.Box`.
    box,
    /// A field of `style.Inherited`, which the texts inside take.
    inherited,
    /// A field of `css.Line`, which a paragraph or an element on one of
    /// its lines takes.
    line,
};

pub const Mapping = struct {
    property: []const u8,
    target: Target,
    /// The fields it sets.
    fields: []const []const u8,
    /// Whether a rule for a state, such as `:hover`, may set it, which is
    /// whether `style.Look` has a field for it. A look runs no layout, so a
    /// state sets a border's color or a shadow's only where the border or
    /// the shadow keeps its size.
    in_look: bool = false,
};

/// The properties zui maps, sorted by name.
pub const mapped = [_]Mapping{
    .{ .property = "-webkit-box-orient", .target = .box, .fields = &.{} },
    .{ .property = "-webkit-line-clamp", .target = .box, .fields = &.{} },
    .{ .property = "align-content", .target = .box, .fields = &.{ "align_content", "grid" } },
    .{ .property = "align-items", .target = .box, .fields = &.{ "align_cross", "grid" } },
    .{ .property = "align-self", .target = .box, .fields = &.{"align_self"} },
    .{ .property = "aspect-ratio", .target = .box, .fields = &.{"aspect_ratio"} },
    .{ .property = "backdrop-filter", .target = .box, .fields = &.{"backdrop_filter"} },
    .{ .property = "backface-visibility", .target = .box, .fields = &.{"backface_visibility"} },
    .{ .property = "background", .target = .box, .fields = &.{ "background", "gradient", "backgrounds" }, .in_look = true },
    .{ .property = "background-attachment", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-blend-mode", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-clip", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-color", .target = .box, .fields = &.{"background"}, .in_look = true },
    .{ .property = "background-image", .target = .box, .fields = &.{ "gradient", "backgrounds" }, .in_look = true },
    .{ .property = "background-origin", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-position", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-position-x", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-position-y", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-repeat", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "background-size", .target = .box, .fields = &.{"backgrounds"} },
    .{ .property = "block-ellipsis", .target = .box, .fields = &.{} },
    .{ .property = "block-size", .target = .box, .fields = &.{"height"} },
    .{ .property = "border", .target = .box, .fields = &.{"border"}, .in_look = true },
    .{ .property = "border-block", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-end", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-end-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-end-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-end-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-start", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-start-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-start-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-start-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-block-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-bottom", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-bottom-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-bottom-left-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-bottom-right-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-bottom-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-bottom-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-collapse", .target = .box, .fields = &.{"border_collapse"} },
    .{ .property = "border-color", .target = .box, .fields = &.{"border"}, .in_look = true },
    .{ .property = "border-end-end-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-end-start-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-image", .target = .box, .fields = &.{"images"} },
    .{ .property = "border-image-outset", .target = .box, .fields = &.{"images"} },
    .{ .property = "border-image-repeat", .target = .box, .fields = &.{"images"} },
    .{ .property = "border-image-slice", .target = .box, .fields = &.{"images"} },
    .{ .property = "border-image-source", .target = .box, .fields = &.{"images"} },
    .{ .property = "border-image-width", .target = .box, .fields = &.{"images"} },
    .{ .property = "border-inline", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-end", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-end-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-end-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-end-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-start", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-start-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-start-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-start-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-inline-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-left", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-left-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-left-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-left-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-right", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-right-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-right-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-right-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-spacing", .target = .box, .fields = &.{"border_spacing"} },
    .{ .property = "border-start-end-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-start-start-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-top", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-top-color", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-top-left-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-top-right-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-top-style", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-top-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "border-width", .target = .box, .fields = &.{"border"} },
    .{ .property = "bottom", .target = .box, .fields = &.{"inset"} },
    .{ .property = "box-decoration-break", .target = .box, .fields = &.{} },
    .{ .property = "box-shadow", .target = .box, .fields = &.{ "shadow", "more_shadows" }, .in_look = true },
    .{ .property = "box-sizing", .target = .box, .fields = &.{"box_sizing"} },
    .{ .property = "break-after", .target = .box, .fields = &.{} },
    .{ .property = "break-before", .target = .box, .fields = &.{} },
    .{ .property = "break-inside", .target = .box, .fields = &.{} },
    .{ .property = "caption-side", .target = .box, .fields = &.{"caption_side"} },
    .{ .property = "clear", .target = .box, .fields = &.{"clear"} },
    .{ .property = "clip", .target = .box, .fields = &.{} },
    .{ .property = "clip-path", .target = .box, .fields = &.{"clip_path"} },
    .{ .property = "color", .target = .inherited, .fields = &.{"color"}, .in_look = true },
    .{ .property = "column-count", .target = .box, .fields = &.{} },
    .{ .property = "column-fill", .target = .box, .fields = &.{} },
    .{ .property = "column-gap", .target = .box, .fields = &.{ "gap", "line_gap", "gap_percent", "line_gap_percent", "grid" } },
    .{ .property = "corner-block-end-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-block-start-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-bottom-left-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-bottom-right-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-bottom-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-end-end-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-end-start-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-inline-end-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-inline-start-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-left-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-right-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "border-top-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-right-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-bottom-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-left-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-block-start-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-block-end-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-inline-start-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "border-inline-end-radius", .target = .box, .fields = &.{"radius"} },
    .{ .property = "corner", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-top", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-right", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-bottom", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-left", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-block-start", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-block-end", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-inline-start", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-inline-end", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-top-left", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-top-right", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-bottom-left", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-bottom-right", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-start-start", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-start-end", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-end-start", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "corner-end-end", .target = .box, .fields = &.{ "radius", "images" } },
    .{ .property = "border-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-start-end-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-start-start-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-top-left-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-top-right-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "corner-top-shape", .target = .box, .fields = &.{"images"} },
    .{ .property = "column-height", .target = .box, .fields = &.{} },
    .{ .property = "column-rule", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-break", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-color", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-cap", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-cap-end", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-cap-start", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-end", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-junction", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-junction-end", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-junction-start", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-inset-start", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-style", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-visibility-items", .target = .box, .fields = &.{} },
    .{ .property = "column-rule-width", .target = .box, .fields = &.{} },
    .{ .property = "row-rule", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-break", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-color", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-cap", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-cap-end", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-cap-start", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-end", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-junction", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-junction-end", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-junction-start", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-inset-start", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-style", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-visibility-items", .target = .box, .fields = &.{} },
    .{ .property = "row-rule-width", .target = .box, .fields = &.{} },
    .{ .property = "rule", .target = .box, .fields = &.{} },
    .{ .property = "rule-break", .target = .box, .fields = &.{} },
    .{ .property = "rule-color", .target = .box, .fields = &.{} },
    .{ .property = "rule-inset", .target = .box, .fields = &.{} },
    .{ .property = "rule-inset-cap", .target = .box, .fields = &.{} },
    .{ .property = "rule-inset-end", .target = .box, .fields = &.{} },
    .{ .property = "rule-inset-junction", .target = .box, .fields = &.{} },
    .{ .property = "rule-inset-start", .target = .box, .fields = &.{} },
    .{ .property = "rule-overlap", .target = .box, .fields = &.{} },
    .{ .property = "rule-style", .target = .box, .fields = &.{} },
    .{ .property = "rule-visibility-items", .target = .box, .fields = &.{} },
    .{ .property = "rule-width", .target = .box, .fields = &.{} },
    .{ .property = "column-span", .target = .box, .fields = &.{} },
    .{ .property = "column-width", .target = .box, .fields = &.{} },
    .{ .property = "column-wrap", .target = .box, .fields = &.{} },
    .{ .property = "columns", .target = .box, .fields = &.{} },
    .{ .property = "continue", .target = .box, .fields = &.{} },
    // No field of the box holds these: `contain`, which alone has them
    // read, is the cascade's.
    .{ .property = "contain-intrinsic-block-size", .target = .box, .fields = &.{} },
    .{ .property = "contain-intrinsic-height", .target = .box, .fields = &.{} },
    .{ .property = "contain-intrinsic-inline-size", .target = .box, .fields = &.{} },
    .{ .property = "contain-intrinsic-size", .target = .box, .fields = &.{} },
    .{ .property = "contain-intrinsic-width", .target = .box, .fields = &.{} },
    .{ .property = "cursor", .target = .box, .fields = &.{"cursor"} },
    .{ .property = "direction", .target = .line, .fields = &.{"direction"} },
    .{ .property = "display", .target = .box, .fields = &.{ "display", "grid", "subgrid" } },
    .{ .property = "empty-cells", .target = .box, .fields = &.{"empty_cells"} },
    .{ .property = "filter", .target = .box, .fields = &.{"filter"} },
    .{ .property = "fit-tolerance", .target = .box, .fields = &.{"grid"} },
    .{ .property = "flex", .target = .box, .fields = &.{"flex"} },
    .{ .property = "flex-basis", .target = .box, .fields = &.{"flex"} },
    .{ .property = "flex-direction", .target = .box, .fields = &.{ "direction", "reverse" } },
    .{ .property = "flex-flow", .target = .box, .fields = &.{ "direction", "reverse", "wrap" } },
    .{ .property = "flex-grow", .target = .box, .fields = &.{"flex"} },
    .{ .property = "flex-line-count", .target = .box, .fields = &.{} },
    .{ .property = "flex-shrink", .target = .box, .fields = &.{"flex"} },
    .{ .property = "flex-wrap", .target = .box, .fields = &.{"wrap"} },
    .{ .property = "float", .target = .box, .fields = &.{"float"} },
    // The `font` shorthand (css-fonts-4 §2.7) sets the size, weight and line
    // height the texts inherit, and the longhands below, which the cascade
    // keeps apart.
    .{ .property = "font", .target = .inherited, .fields = &.{ "size", "weight", "line_height" } },
    // The family of a font is no field of the box: the cascade keeps it
    // beside the spacing of text, and hands it down in the font.
    .{ .property = "font-family", .target = .box, .fields = &.{} },
    // So are the rest of a font past its size and weight: the cascade
    // keeps them in the same group and hands them down in the font and in
    // the variant of `style.TextSpacing`.
    .{ .property = "font-feature-settings", .target = .box, .fields = &.{} },
    .{ .property = "font-kerning", .target = .box, .fields = &.{} },
    .{ .property = "font-language-override", .target = .box, .fields = &.{} },
    .{ .property = "font-palette", .target = .box, .fields = &.{} },
    .{ .property = "font-size", .target = .inherited, .fields = &.{"size"} },
    .{ .property = "font-size-adjust", .target = .box, .fields = &.{} },
    .{ .property = "font-stretch", .target = .box, .fields = &.{} },
    .{ .property = "font-style", .target = .box, .fields = &.{} },
    .{ .property = "font-synthesis", .target = .box, .fields = &.{} },
    .{ .property = "font-synthesis-position", .target = .box, .fields = &.{} },
    .{ .property = "font-synthesis-small-caps", .target = .box, .fields = &.{} },
    .{ .property = "font-synthesis-style", .target = .box, .fields = &.{} },
    .{ .property = "font-synthesis-weight", .target = .box, .fields = &.{} },
    .{ .property = "font-variant", .target = .box, .fields = &.{} },
    .{ .property = "font-variant-alternates", .target = .box, .fields = &.{} },
    .{ .property = "font-variant-caps", .target = .box, .fields = &.{} },
    .{ .property = "font-variant-east-asian", .target = .box, .fields = &.{} },
    .{ .property = "font-variant-emoji", .target = .box, .fields = &.{} },
    .{ .property = "font-variant-ligatures", .target = .box, .fields = &.{} },
    .{ .property = "font-variant-numeric", .target = .box, .fields = &.{} },
    .{ .property = "font-variant-position", .target = .box, .fields = &.{} },
    .{ .property = "font-variation-settings", .target = .box, .fields = &.{} },
    .{ .property = "font-weight", .target = .inherited, .fields = &.{"weight"} },
    .{ .property = "font-width", .target = .box, .fields = &.{} },
    .{ .property = "gap", .target = .box, .fields = &.{ "gap", "line_gap", "gap_percent", "line_gap_percent", "grid" } },
    .{ .property = "grid", .target = .box, .fields = &.{"grid"} },
    .{ .property = "grid-area", .target = .box, .fields = &.{ "grid_row", "grid_column" } },
    .{ .property = "grid-auto-columns", .target = .box, .fields = &.{"grid"} },
    .{ .property = "grid-auto-flow", .target = .box, .fields = &.{"grid"} },
    .{ .property = "grid-auto-rows", .target = .box, .fields = &.{"grid"} },
    .{ .property = "grid-column", .target = .box, .fields = &.{"grid_column"} },
    .{ .property = "grid-column-end", .target = .box, .fields = &.{"grid_column"} },
    .{ .property = "grid-column-start", .target = .box, .fields = &.{"grid_column"} },
    .{ .property = "grid-lanes", .target = .box, .fields = &.{ "grid", "subgrid" } },
    .{ .property = "grid-lanes-direction", .target = .box, .fields = &.{"grid"} },
    .{ .property = "grid-lanes-pack", .target = .box, .fields = &.{"grid"} },
    .{ .property = "grid-row", .target = .box, .fields = &.{"grid_row"} },
    .{ .property = "grid-row-end", .target = .box, .fields = &.{"grid_row"} },
    .{ .property = "grid-row-start", .target = .box, .fields = &.{"grid_row"} },
    .{ .property = "grid-template", .target = .box, .fields = &.{ "grid", "subgrid" } },
    .{ .property = "grid-template-areas", .target = .box, .fields = &.{"grid"} },
    .{ .property = "grid-template-columns", .target = .box, .fields = &.{ "grid", "subgrid" } },
    .{ .property = "grid-template-rows", .target = .box, .fields = &.{ "grid", "subgrid" } },
    .{ .property = "height", .target = .box, .fields = &.{"height"} },
    // How text wraps is no field of the box: the cascade keeps it with the
    // spacing, which the texts take whole.
    .{ .property = "hyphens", .target = .box, .fields = &.{} },
    .{ .property = "image-orientation", .target = .box, .fields = &.{} },
    .{ .property = "image-rendering", .target = .box, .fields = &.{} },
    .{ .property = "inline-size", .target = .box, .fields = &.{"width"} },
    .{ .property = "inset", .target = .box, .fields = &.{"inset"} },
    .{ .property = "inset-block", .target = .box, .fields = &.{"inset"} },
    .{ .property = "inset-block-end", .target = .box, .fields = &.{"inset"} },
    .{ .property = "inset-block-start", .target = .box, .fields = &.{"inset"} },
    .{ .property = "inset-inline", .target = .box, .fields = &.{"inset"} },
    .{ .property = "inset-inline-end", .target = .box, .fields = &.{"inset"} },
    .{ .property = "inset-inline-start", .target = .box, .fields = &.{"inset"} },
    .{ .property = "isolation", .target = .box, .fields = &.{"blend"} },
    .{ .property = "justify-content", .target = .box, .fields = &.{ "align_main", "grid" } },
    .{ .property = "justify-items", .target = .box, .fields = &.{"grid"} },
    .{ .property = "justify-self", .target = .box, .fields = &.{"justify_self"} },
    .{ .property = "left", .target = .box, .fields = &.{"inset"} },
    // The spacing and the case of text are no field of the box: the
    // cascade composes them into `style.TextSpacing`, as `Ui.styleText`
    // declares one.
    .{ .property = "letter-spacing", .target = .box, .fields = &.{} },
    .{ .property = "line-break", .target = .box, .fields = &.{} },
    .{ .property = "line-clamp", .target = .box, .fields = &.{} },
    .{ .property = "line-height", .target = .inherited, .fields = &.{"line_height"} },
    .{ .property = "margin", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-block", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-block-end", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-block-start", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-bottom", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-inline", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-inline-end", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-inline-start", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-left", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-right", .target = .box, .fields = &.{"margin"} },
    .{ .property = "margin-top", .target = .box, .fields = &.{"margin"} },
    .{ .property = "mask", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-border", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-border-mode", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-border-outset", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-border-repeat", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-border-slice", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-border-source", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-border-width", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-clip", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-composite", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-image", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-mode", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-origin", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-position", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-repeat", .target = .box, .fields = &.{"images"} },
    .{ .property = "mask-size", .target = .box, .fields = &.{"images"} },
    .{ .property = "max-block-size", .target = .box, .fields = &.{"max_height"} },
    .{ .property = "max-height", .target = .box, .fields = &.{"max_height"} },
    .{ .property = "max-inline-size", .target = .box, .fields = &.{"max_width"} },
    .{ .property = "max-lines", .target = .box, .fields = &.{} },
    .{ .property = "max-width", .target = .box, .fields = &.{"max_width"} },
    .{ .property = "min-block-size", .target = .box, .fields = &.{"min_height"} },
    .{ .property = "min-height", .target = .box, .fields = &.{"min_height"} },
    .{ .property = "min-inline-size", .target = .box, .fields = &.{"min_width"} },
    .{ .property = "min-width", .target = .box, .fields = &.{"min_width"} },
    .{ .property = "mix-blend-mode", .target = .box, .fields = &.{"blend"} },
    .{ .property = "object-fit", .target = .box, .fields = &.{} },
    .{ .property = "object-position", .target = .box, .fields = &.{} },
    .{ .property = "object-view-box", .target = .box, .fields = &.{} },
    // The motion path, which no field of the box holds and the cascade
    // composes into the element's 3D record.
    .{ .property = "offset", .target = .box, .fields = &.{} },
    .{ .property = "offset-anchor", .target = .box, .fields = &.{} },
    .{ .property = "anchor-name", .target = .box, .fields = &.{} },
    .{ .property = "anchor-scope", .target = .box, .fields = &.{} },
    .{ .property = "position-anchor", .target = .box, .fields = &.{} },
    .{ .property = "position-area", .target = .box, .fields = &.{} },
    .{ .property = "position-try", .target = .box, .fields = &.{} },
    .{ .property = "position-try-fallbacks", .target = .box, .fields = &.{} },
    .{ .property = "position-try-order", .target = .box, .fields = &.{} },
    .{ .property = "position-visibility", .target = .box, .fields = &.{} },
    .{ .property = "offset-distance", .target = .box, .fields = &.{} },
    .{ .property = "offset-path", .target = .box, .fields = &.{} },
    .{ .property = "offset-position", .target = .box, .fields = &.{} },
    .{ .property = "offset-rotate", .target = .box, .fields = &.{} },
    .{ .property = "opacity", .target = .box, .fields = &.{"opacity"} },
    .{ .property = "order", .target = .box, .fields = &.{"order"} },
    .{ .property = "orphans", .target = .box, .fields = &.{} },
    .{ .property = "outline", .target = .box, .fields = &.{"outline"} },
    .{ .property = "outline-color", .target = .box, .fields = &.{"outline"} },
    .{ .property = "outline-offset", .target = .box, .fields = &.{"outline"} },
    .{ .property = "outline-style", .target = .box, .fields = &.{"outline"} },
    .{ .property = "outline-width", .target = .box, .fields = &.{"outline"} },
    .{ .property = "overflow", .target = .box, .fields = &.{ "clip", "scroll" } },
    // The cascade writes where a clip cuts beside the clip.
    .{ .property = "overflow-clip-margin", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-block", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-block-end", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-block-start", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-bottom", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-inline", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-inline-end", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-inline-start", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-left", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-right", .target = .box, .fields = &.{} },
    .{ .property = "overflow-clip-margin-top", .target = .box, .fields = &.{} },
    .{ .property = "overflow-wrap", .target = .box, .fields = &.{} },
    .{ .property = "overflow-x", .target = .box, .fields = &.{ "clip", "scroll" } },
    .{ .property = "overflow-y", .target = .box, .fields = &.{ "clip", "scroll" } },
    // Overscroll, scroll behavior and scroll snapping are no fields of the box:
    // the cascade gives them to the window, where a scroll reads them.
    .{ .property = "overscroll-behavior", .target = .box, .fields = &.{} },
    .{ .property = "overscroll-behavior-block", .target = .box, .fields = &.{} },
    .{ .property = "overscroll-behavior-inline", .target = .box, .fields = &.{} },
    .{ .property = "overscroll-behavior-x", .target = .box, .fields = &.{} },
    .{ .property = "overscroll-behavior-y", .target = .box, .fields = &.{} },
    .{ .property = "padding", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-block", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-block-end", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-block-start", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-bottom", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-inline", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-inline-end", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-inline-start", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-left", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-right", .target = .box, .fields = &.{"padding"} },
    .{ .property = "padding-top", .target = .box, .fields = &.{"padding"} },
    .{ .property = "page-break-after", .target = .box, .fields = &.{} },
    .{ .property = "page-break-before", .target = .box, .fields = &.{} },
    .{ .property = "page-break-inside", .target = .box, .fields = &.{} },
    .{ .property = "perspective", .target = .box, .fields = &.{"perspective"} },
    .{ .property = "perspective-origin", .target = .box, .fields = &.{"perspective_origin"} },
    .{ .property = "place-content", .target = .box, .fields = &.{ "align_content", "align_main", "grid" } },
    .{ .property = "place-items", .target = .box, .fields = &.{ "align_cross", "grid" } },
    .{ .property = "place-self", .target = .box, .fields = &.{ "align_self", "justify_self" } },
    // The cascade writes it into the tape's inherited records, as it writes
    // the visibility.
    .{ .property = "pointer-events", .target = .box, .fields = &.{} },
    .{ .property = "position", .target = .box, .fields = &.{"position"} },
    .{ .property = "right", .target = .box, .fields = &.{"inset"} },
    // The individual transforms are no field of the box: the cascade
    // composes them into the element's 3D record.
    .{ .property = "rotate", .target = .box, .fields = &.{} },
    .{ .property = "row-gap", .target = .box, .fields = &.{ "gap", "line_gap", "gap_percent", "line_gap_percent", "grid" } },
    .{ .property = "scale", .target = .box, .fields = &.{} },
    .{ .property = "scroll-behavior", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-block", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-block-end", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-block-start", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-bottom", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-inline", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-inline-end", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-inline-start", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-left", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-right", .target = .box, .fields = &.{} },
    .{ .property = "scroll-margin-top", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-block", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-block-end", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-block-start", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-bottom", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-inline", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-inline-end", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-inline-start", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-left", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-right", .target = .box, .fields = &.{} },
    .{ .property = "scroll-padding-top", .target = .box, .fields = &.{} },
    .{ .property = "scroll-snap-align", .target = .box, .fields = &.{} },
    .{ .property = "scroll-snap-stop", .target = .box, .fields = &.{} },
    .{ .property = "scroll-snap-type", .target = .box, .fields = &.{} },
    // The scrollbars are no field of the box: the cascade writes their width
    // into the clip and their gutter into the padding, and gives the window
    // their colors, as `Ui.styleScrollbar` asks for them.
    .{ .property = "scrollbar-color", .target = .box, .fields = &.{} },
    .{ .property = "scrollbar-gutter", .target = .box, .fields = &.{} },
    .{ .property = "scrollbar-width", .target = .box, .fields = &.{} },
    // The shape that lines wrap around is no field of the box: the cascade
    // writes it beside the element's lengths.
    .{ .property = "shape-image-threshold", .target = .box, .fields = &.{} },
    .{ .property = "shape-margin", .target = .box, .fields = &.{} },
    .{ .property = "shape-outside", .target = .box, .fields = &.{} },
    .{ .property = "tab-size", .target = .box, .fields = &.{} },
    .{ .property = "table-layout", .target = .box, .fields = &.{"table_layout"} },
    .{ .property = "text-align", .target = .line, .fields = &.{"text_align"} },
    .{ .property = "text-align-all", .target = .line, .fields = &.{"text_align"} },
    .{ .property = "text-align-last", .target = .box, .fields = &.{} },
    // The edges of a text's block are no field of the box either: the
    // cascade hands them to the texts in their `style.TextSpacing`.
    .{ .property = "text-box", .target = .box, .fields = &.{} },
    .{ .property = "text-box-edge", .target = .box, .fields = &.{} },
    .{ .property = "text-box-trim", .target = .box, .fields = &.{} },
    // A decoration is no field of the box: the cascade composes it, as
    // `Ui.decorateText` declares one.
    .{ .property = "text-decoration", .target = .box, .fields = &.{} },
    .{ .property = "text-decoration-color", .target = .box, .fields = &.{} },
    .{ .property = "text-decoration-inset", .target = .box, .fields = &.{} },
    .{ .property = "text-decoration-line", .target = .box, .fields = &.{} },
    .{ .property = "text-autospace", .target = .box, .fields = &.{} },
    .{ .property = "text-autospace-size", .target = .box, .fields = &.{} },
    .{ .property = "hanging-punctuation", .target = .box, .fields = &.{} },
    .{ .property = "ruby-align", .target = .box, .fields = &.{} },
    .{ .property = "ruby-overhang", .target = .box, .fields = &.{} },
    .{ .property = "ruby-position", .target = .box, .fields = &.{} },
    .{ .property = "text-combine-upright", .target = .box, .fields = &.{} },
    .{ .property = "text-orientation", .target = .box, .fields = &.{} },
    .{ .property = "writing-mode", .target = .box, .fields = &.{} },
    .{ .property = "text-decoration-skip-ink", .target = .box, .fields = &.{} },
    .{ .property = "text-decoration-style", .target = .box, .fields = &.{} },
    .{ .property = "text-decoration-thickness", .target = .box, .fields = &.{} },
    .{ .property = "-webkit-text-fill-color", .target = .box, .fields = &.{} },
    .{ .property = "text-emphasis", .target = .box, .fields = &.{} },
    .{ .property = "text-emphasis-color", .target = .box, .fields = &.{} },
    .{ .property = "text-emphasis-position", .target = .box, .fields = &.{} },
    .{ .property = "text-emphasis-skip", .target = .box, .fields = &.{} },
    .{ .property = "text-emphasis-style", .target = .box, .fields = &.{} },
    .{ .property = "text-fit", .target = .box, .fields = &.{} },
    .{ .property = "dominant-baseline", .target = .box, .fields = &.{} },
    .{ .property = "text-indent", .target = .box, .fields = &.{} },
    .{ .property = "text-justify", .target = .box, .fields = &.{} },
    .{ .property = "text-overflow", .target = .box, .fields = &.{} },
    .{ .property = "text-transform", .target = .box, .fields = &.{} },
    .{ .property = "text-underline-offset", .target = .box, .fields = &.{} },
    .{ .property = "text-underline-position", .target = .box, .fields = &.{} },
    // Nor is a text's shadow: the cascade takes it to the texts.
    .{ .property = "text-shadow", .target = .box, .fields = &.{} },
    .{ .property = "text-wrap", .target = .box, .fields = &.{} },
    .{ .property = "text-wrap-mode", .target = .box, .fields = &.{} },
    .{ .property = "text-wrap-style", .target = .box, .fields = &.{} },
    .{ .property = "top", .target = .box, .fields = &.{"inset"} },
    .{ .property = "transform", .target = .box, .fields = &.{"transform"} },
    .{ .property = "transform-box", .target = .box, .fields = &.{} },
    .{ .property = "transform-origin", .target = .box, .fields = &.{"transform_origin"} },
    .{ .property = "transform-style", .target = .box, .fields = &.{"transform_style"} },
    .{ .property = "translate", .target = .box, .fields = &.{} },
    .{ .property = "unicode-bidi", .target = .line, .fields = &.{"unicode_bidi"} },
    .{ .property = "vertical-align", .target = .line, .fields = &.{"vertical_align"} },
    .{ .property = "alignment-baseline", .target = .line, .fields = &.{"vertical_align"} },
    .{ .property = "baseline-shift", .target = .line, .fields = &.{"vertical_align"} },
    .{ .property = "baseline-source", .target = .line, .fields = &.{"vertical_align"} },
    .{ .property = "view-transition-name", .target = .box, .fields = &.{} },
    // Visibility is no field of the box: the cascade writes it into the
    // tape's inherited records, as `Ui.styleVisibility` declares it.
    .{ .property = "visibility", .target = .box, .fields = &.{} },
    .{ .property = "white-space", .target = .box, .fields = &.{} },
    .{ .property = "white-space-collapse", .target = .box, .fields = &.{} },
    .{ .property = "will-change", .target = .box, .fields = &.{} },
    .{ .property = "white-space-trim", .target = .box, .fields = &.{} },
    .{ .property = "widows", .target = .box, .fields = &.{} },
    .{ .property = "width", .target = .box, .fields = &.{"width"} },
    .{ .property = "word-break", .target = .box, .fields = &.{} },
    .{ .property = "word-spacing", .target = .box, .fields = &.{} },
    .{ .property = "wrap-inside", .target = .box, .fields = &.{} },
    .{ .property = "z-index", .target = .box, .fields = &.{"z_index"} },
    // The cascade multiplies the lengths of the element by it.
    .{ .property = "zoom", .target = .box, .fields = &.{} },
};

/// The properties that name an element for a view transition
/// (css-view-transitions-1 §view-transition-name, and `view-transition-class`
/// and `view-transition-group` of level 2). A transition reads them from the
/// matched rules when it starts, so they map to no field. The cascade takes
/// from the name alone that its element stacks what is inside it.
pub const Transition = enum {
    name,
    class,
    group,

    /// Which of them `name` is, or null for any other property.
    pub fn of(name: Name) ?Transition {
        return switch (name) {
            transition_name => .name,
            transition_class => .class,
            transition_group => .group,
            else => null,
        };
    }

    /// Whether `value` is one the property takes. A CSS-wide keyword is,
    /// and gives the initial value, since none of the three inherits.
    pub fn isValid(which: Transition, value: []const tokenizer.Token, source: []const u8) bool {
        return switch (which) {
            .name, .group => TransitionName.parse(value, source) != null,
            .class => classes: {
                var it: TransitionClasses = .init(value, source);
                while (it.next()) |_| {}
                break :classes it.is_valid;
            },
        };
    }
};

const transition_name: Name = @fromBackingInt(@as(u16, indexOf("view-transition-name")));
const transition_class: Name = @fromBackingInt(@as(u16, indexOf("view-transition-class")));
const transition_group: Name = @fromBackingInt(@as(u16, indexOf("view-transition-group")));

/// `hyphenate-limit-chars` (css-text-4 §6.3.2) and `hyphenate-character`
/// (§6.3.1). A restyle reads them from the matched rules, only for a sheet
/// that asks for hyphenation, so they map to no field and no element pays
/// for them.
pub const Hyphenation = enum {
    limit_chars,
    character,

    /// Which of them `name` is, or null for any other property.
    pub fn of(name: Name) ?Hyphenation {
        return switch (name) {
            hyphenate_limit_chars => .limit_chars,
            hyphenate_character => .character,
            else => null,
        };
    }
};

const hyphenate_limit_chars: Name = @fromBackingInt(@as(u16, indexOf("hyphenate-limit-chars")));
const hyphenate_character: Name = @fromBackingInt(@as(u16, indexOf("hyphenate-character")));

/// What `view-transition-name` gives an element.
pub const TransitionName = union(enum) {
    /// The element takes part in a transition only inside the picture of
    /// an element around it.
    none,
    /// A name that no other element has, from the element itself. `auto`
    /// gives it too, since an element of zui has no `id` attribute for
    /// `auto` to prefer.
    match_element,
    /// The name as the sheet writes it, which `tokenizer.eqlName` compares
    /// with another.
    named: []const u8,

    /// The one name `value` holds, or null when it holds none.
    pub fn parse(value: []const tokenizer.Token, source: []const u8) ?TransitionName {
        var found: ?TransitionName = null;
        for (value) |token| {
            if (token.tag == .whitespace) continue;
            if (token.tag != .ident or found != null) return null;
            const raw = token.loc.slice(source);
            if (tokenizer.eqlKeyword(raw, "default")) return null;
            found = if (tokenizer.eqlKeyword(raw, "none") or tokenizer.isReserved(raw))
                .none
            else if (tokenizer.eqlKeyword(raw, "match-element") or tokenizer.eqlKeyword(raw, "auto"))
                .match_element
            else
                .{ .named = raw };
        }
        return found;
    }
};

/// The names `view-transition-class` gives an element, one at a time, as
/// `std.mem.TokenIterator` gives the tokens of a buffer. `none` and a
/// CSS-wide keyword give no name.
pub const TransitionClasses = struct {
    value: []const tokenizer.Token,
    source: []const u8,
    index: usize = 0,
    /// Whether every token read so far is one the property takes. False
    /// after `next` returned null at a token that is no name, and for an
    /// empty value.
    is_valid: bool = false,

    pub fn init(value: []const tokenizer.Token, source: []const u8) TransitionClasses {
        return .{ .value = value, .source = source };
    }

    /// The next name as the sheet writes it, or null after the last.
    pub fn next(it: *TransitionClasses) ?[]const u8 {
        while (it.index < it.value.len) {
            const token = it.value[it.index];
            it.index += 1;
            if (token.tag == .whitespace) continue;
            if (token.tag != .ident) {
                it.is_valid = false;
                it.index = it.value.len;
                return null;
            }
            const raw = token.loc.slice(it.source);
            if (tokenizer.eqlKeyword(raw, "none") or tokenizer.isReserved(raw)) {
                // Either stands alone.
                it.is_valid = it.value.len == 1 and !tokenizer.eqlKeyword(raw, "default");
                it.index = it.value.len;
                return null;
            }
            it.is_valid = true;
            return raw;
        }
        return null;
    }
};

/// The mapping of a property, or null when zui does not map it yet.
pub fn mapping(name: Name) ?*const Mapping {
    const place = switch (name) {
        .custom, .vendor, .descriptor => return null,
        _ => places[@backingInt(name)],
    };
    return if (place == mapped.len) null else &mapped[place];
}

/// The place in `mapped` of each property of `names`, or the length of
/// `mapped` for one that zui does not map yet.
const places: [names.len]u16 = places: {
    @setEvalBranchQuota(1_000_000);
    var result: [names.len]u16 = @splat(mapped.len);
    for (mapped, 0..) |entry, i| result[indexOf(entry.property)] = i;
    break :places result;
};

/// The properties CSS defines that zui does not map yet, sorted. A legacy
/// name is in neither list, since `lookup` gives the property it is an
/// alias of.
pub const unmapped: [names.len - mapped.len - aliases.len][]const u8 = list: {
    @setEvalBranchQuota(1_000_000);
    var result: [names.len - mapped.len - aliases.len][]const u8 = undefined;
    var len: usize = 0;
    for (names) |name| {
        if (isAlias(name)) continue;
        for (mapped) |entry| {
            if (std.mem.eql(u8, entry.property, name)) break;
        } else {
            result[len] = name;
            len += 1;
        }
    }
    break :list result;
};

fn isAlias(name: []const u8) bool {
    for (aliases) |alias| {
        if (std.mem.eql(u8, name, alias[0])) return true;
    }
    return false;
}

test lookup {
    try std.testing.expectEqualStrings("padding", lookup("padding").?.text().?);
    try std.testing.expectEqualStrings("grid-template-areas", lookup("GRID-template-areas").?.text().?);
    try std.testing.expectEqualStrings("color", lookup("c\\6flor").?.text().?);
    try std.testing.expectEqualStrings("box-decoration-break", lookup("-Webkit-box-decoration-break").?.text().?);
    try std.testing.expectEqual(Name.custom, lookup("--accent"));
    try std.testing.expectEqual(Name.custom, lookup("-\\2d accent"));
    try std.testing.expectEqual(Name.custom, lookup("\\2d\\-accent"));
    try std.testing.expectEqual(Name.vendor, lookup("-\\61 ccent"));
    try std.testing.expectEqual(Name.vendor, lookup("-webkit-appearance"));
    try std.testing.expectEqualStrings("flex-basis", lookup("-WebKit-flex-basis").?.text().?);
    try std.testing.expectEqual(Name.vendor, lookup("-webkit-color"));
    try std.testing.expectEqual(null, lookup("colour"));
    for ([_][]const u8{ "", "a", "zzz", "{", "`", "2d" }) |none| try std.testing.expectEqual(null, lookup(none));
    try std.testing.expectEqualStrings("accent-color", lookup("accent-color").?.text().?);
    try std.testing.expectEqualStrings("zoom", lookup("zoom").?.text().?);
    try std.testing.expectEqualStrings("flex-flow", lookup("-webkit-Flex-Flow").?.text().?);
    try std.testing.expectEqualStrings("justify-content", lookup("-webkit-box-pack").?.text().?);
    try std.testing.expectEqualStrings("-webkit-line-clamp", lookup("-webkit-line-clamp").?.text().?);
    try std.testing.expectEqualStrings("user-select", lookup("-webkit-user-select").?.text().?);
    try std.testing.expectEqualStrings("gap", lookup("grid-gap").?.text().?);
    try std.testing.expectEqualStrings("row-gap", lookup("Grid-Row-Gap").?.text().?);
    try std.testing.expectEqualStrings("column-gap", lookup("grid-column-gap").?.text().?);
}

test "every mapped property is a CSS property, and the lists split them" {
    for (&mapped) |*entry| try std.testing.expectEqual(entry, mapping(lookup(entry.property).?).?);
    try std.testing.expectEqual(names.len, mapped.len + unmapped.len + aliases.len);
    for (aliases) |alias| {
        try std.testing.expect(std.sort.binarySearch([]const u8, &names, alias[0], orderName) != null);
        try std.testing.expect(mapping(lookup(alias[1]).?) != null);
    }
    try std.testing.expect(mapping(lookup("initial-letter").?) == null);
    try std.testing.expectEqualStrings("table_layout", mapping(lookup("table-layout").?).?.fields[0]);
    try std.testing.expectEqualStrings("float", mapping(lookup("float").?).?.fields[0]);
    try std.testing.expectEqualStrings("display", mapping(lookup("display").?).?.fields[0]);
    try std.testing.expectEqualStrings("radius", mapping(lookup("border-radius").?).?.fields[0]);
    for (names[1..], names[0 .. names.len - 1]) |name, before| {
        try std.testing.expectEqual(.gt, std.mem.order(u8, name, before));
    }
}

test "a name tells from its place what it starts with" {
    inline for (.{ "border-image", "mask-border", "a", "z-index", "none-of-them" }) |prefix| {
        for (names) |name| try std.testing.expectEqual(std.mem.startsWith(u8, name, prefix), lookup(name).?.startsWith(prefix));
        for ([_]Name{ .custom, .vendor, .descriptor }) |name| try std.testing.expect(!name.startsWith(prefix));
    }
}

test Hyphenation {
    try std.testing.expectEqual(.limit_chars, Hyphenation.of(lookup("hyphenate-limit-chars").?).?);
    try std.testing.expectEqual(.character, Hyphenation.of(lookup("hyphenate-character").?).?);
    try std.testing.expectEqual(null, Hyphenation.of(lookup("hyphens").?));
    try std.testing.expectEqual(null, Hyphenation.of(lookup("hyphenate-limit-zone").?));
}

test Transition {
    const Sheet = @import("Sheet.zig");
    var sheet = try Sheet.parse(std.testing.allocator, "a { view-transition-name: card; view-transition-name: none; view-transition-name: match-element; view-transition-name: a b; view-transition-class: row odd; view-transition-class: none; view-transition-class: 1px; view-transition-group: nearest; color: red }", null);
    defer sheet.deinit(std.testing.allocator);
    const d = sheet.declarations;
    try std.testing.expectEqual(.name, Transition.of(d[0].property).?);
    try std.testing.expectEqual(.class, Transition.of(d[4].property).?);
    try std.testing.expectEqual(.group, Transition.of(d[7].property).?);
    try std.testing.expectEqual(null, Transition.of(d[8].property));
    const valueOf = struct {
        fn valueOf(s: *const Sheet, declaration: Sheet.Declaration) []const tokenizer.Token {
            return s.tokens[declaration.value.start..declaration.value.end];
        }
    }.valueOf;
    try std.testing.expectEqualStrings("card", TransitionName.parse(valueOf(&sheet, d[0]), sheet.source).?.named);
    try std.testing.expectEqual(.none, TransitionName.parse(valueOf(&sheet, d[1]), sheet.source).?);
    try std.testing.expectEqual(.match_element, TransitionName.parse(valueOf(&sheet, d[2]), sheet.source).?);
    try std.testing.expectEqual(null, TransitionName.parse(valueOf(&sheet, d[3]), sheet.source));
    var classes: TransitionClasses = .init(valueOf(&sheet, d[4]), sheet.source);
    try std.testing.expectEqualStrings("row", classes.next().?);
    try std.testing.expectEqualStrings("odd", classes.next().?);
    try std.testing.expectEqual(null, classes.next());
    try std.testing.expect(classes.is_valid);
    try std.testing.expect(Transition.isValid(.class, valueOf(&sheet, d[5]), sheet.source));
    try std.testing.expect(!Transition.isValid(.class, valueOf(&sheet, d[6]), sheet.source));
    try std.testing.expect(Transition.isValid(.group, valueOf(&sheet, d[7]), sheet.source));
}
