//! One node of a parsed condition of `@media`, `@container` or `@supports`.
//! The nodes sit in one list and name each other by index, as in
//! std/zig/Ast.zig: a node names its first child and its next sibling.
//! A feature keeps its value with its unit, so that `em` or `vw` resolves
//! when the condition is evaluated.

const std = @import("std");
const Sheet = @import("../Sheet.zig");
const values = @import("../values.zig");

tag: Tag,
/// The first node inside it, or `none`.
first: u32 = none,
/// The next node inside its parent, or `none`.
next: u32 = none,
data: Data = .none,

pub const none = std.math.maxInt(u32);

/// The initial value of `font-size`, which `em` in a query is of
/// (mediaqueries-5 §units).
pub const initial_font_size = 16;

pub const Tag = enum(u8) {
    /// Media queries or container conditions split by commas, true when one
    /// of them is. A media query list with no query is true
    /// (mediaqueries-5 §mq-list).
    list,
    /// A media query: its media type, whether `not` negates it, and the
    /// condition inside it, if any (mediaqueries-5 §mq-syntax).
    media_query,
    /// A container condition of `@container`: the name of the container it
    /// queries, if any, and its query inside it, if any (css-conditional-5
    /// §container-rule).
    container,
    @"and",
    @"or",
    not,
    feature,
    /// A `<style-feature>` of a `style()` query, which compares a custom
    /// property of the query container (css-conditional-5
    /// §style-container).
    style_feature,
    /// A `<general-enclosed>`, a feature zui does not know, or a value it
    /// cannot read, whose truth is unknown (mediaqueries-5 §evaluating).
    unknown,
    /// A test decided when the sheet was read: a test of `@supports`, or a
    /// media query that does not parse, which is `not all`
    /// (mediaqueries-5 §error-handling).
    known,
};

pub const Data = union(enum) {
    none,
    media_query: MediaQuery,
    container: Container,
    feature: Feature,
    style_feature: StyleFeature,
    known: bool,
};

/// `(--name)`, true where the custom property has a value other than its
/// initial one, or `(--name: value)`, true where its computed value is
/// the value. Both name tokens of the sheet the condition was read from.
pub const StyleFeature = struct {
    /// The token of the property's name.
    name: u32,
    /// The tokens of the value, with the whitespace at either end left
    /// out, or empty in a boolean context.
    value: Sheet.Range = .empty,
    has_value: bool,
};

pub const MediaQuery = struct {
    media_type: MediaType = .all,
    is_negated: bool = false,
};

/// The media types of mediaqueries-5 §media-types. zui draws on a screen.
/// The types the specification deprecates match nothing, as does a name it
/// does not define.
pub const MediaType = enum(u8) {
    all,
    screen,
    print,
    other,

    pub fn matches(media_type: MediaType) bool {
        return media_type == .all or media_type == .screen;
    }
};

pub const Container = struct {
    /// The atom of the name it queries, or 0 for any container.
    name: u64 = 0,
    /// The axes its size features read, which a container must have
    /// containment along to be queried (css-conditional-5 §query-container).
    axes: Axes = .{},
    /// Whether it reads a `style()` query, which every element answers,
    /// and a `scroll-state()` query, which only a container whose type
    /// says `scroll-state` answers.
    reads_style: bool = false,
    reads_scroll_state: bool = false,

    /// Whether only a `style()` query and no name pick its container, which
    /// is then the nearest ancestor of all.
    pub fn isStyleOnly(container: Container) bool {
        return container.name == 0 and container.reads_style and !container.reads_scroll_state and
            container.axes == Axes{};
    }
};

/// The axes a container query reads, on the screen and in the flow of the
/// container.
pub const Axes = bitpack struct(u4) {
    horizontal: bool = false,
    vertical: bool = false,
    inline_axis: bool = false,
    block_axis: bool = false,

    pub fn with(axes: Axes, other: Axes) Axes {
        return @bitCast(@as(u4, @bitCast(axes)) | @as(u4, @bitCast(other)));
    }

    /// Whether they read the size across the lines of a container, which
    /// `is_vertical` says run down.
    pub fn readsAcross(axes: Axes, is_vertical: bool) bool {
        return axes.block_axis or if (is_vertical) axes.horizontal else axes.vertical;
    }
};

pub const Feature = struct {
    name: Name,
    check: Check,
};

/// How a feature is tested: in a boolean context, `(hover)`, against a
/// range of numbers, `(width >= 600px)` or `(min-width: 600px)`, or
/// against a keyword, `(orientation: portrait)`.
pub const Check = union(enum) {
    /// True where the feature's value is not zero, `none` or
    /// `no-preference` (mediaqueries-5 §mq-boolean-context).
    boolean,
    range: Range,
    /// The keyword's index in the feature's `keywords`.
    keyword: u8,
};

/// The numbers a feature's value must lie between. `(width = 600px)` is a
/// range whose two ends are both 600px and both inclusive.
pub const Range = struct {
    low: ?Bound = null,
    high: ?Bound = null,
};

pub const Bound = struct {
    value: values.Numeric,
    is_inclusive: bool,
};

/// What a feature's value is.
pub const Kind = enum {
    /// A `<length>`.
    length,
    /// A `<ratio>`, which is kept as one number, width over height.
    ratio,
    /// A `<resolution>`, kept in `dppx`.
    resolution,
    /// An `<integer>`.
    integer,
    /// One of the feature's `keywords`.
    discrete,
};

/// The features of mediaqueries-5 that zui evaluates, with `scan` of
/// mediaqueries-4 and `display-mode` of the Web Application Manifest, and
/// the size features of css-conditional-5 §size-container. A feature of
/// none of them is unknown.
pub const Name = enum(u8) {
    width,
    height,
    inline_size,
    block_size,
    aspect_ratio,
    orientation,
    device_width,
    device_height,
    device_aspect_ratio,
    resolution,
    color,
    color_index,
    monochrome,
    color_gamut,
    grid,
    update,
    hover,
    any_hover,
    pointer,
    any_pointer,
    overflow_block,
    overflow_inline,
    prefers_color_scheme,
    prefers_reduced_motion,
    prefers_reduced_transparency,
    prefers_reduced_data,
    prefers_contrast,
    forced_colors,
    inverted_colors,
    dynamic_range,
    scripting,
    scan,
    display_mode,
    environment_blending,
    nav_controls,
    video_color_gamut,
    video_dynamic_range,
    horizontal_viewport_segments,
    vertical_viewport_segments,
    /// The features of a `scroll-state()` query (css-conditional-5
    /// §scroll-state-container).
    scrollable,
    stuck,
    snapped,

    pub fn kind(name: Name) Kind {
        return switch (name) {
            .width, .height, .inline_size, .block_size, .device_width, .device_height => .length,
            .aspect_ratio, .device_aspect_ratio => .ratio,
            .resolution => .resolution,
            .color, .color_index, .monochrome, .grid, .horizontal_viewport_segments, .vertical_viewport_segments => .integer,
            else => .discrete,
        };
    }

    /// The keywords a discrete feature takes, in order. The first is the
    /// one a boolean context reads as false, where the feature has one.
    pub fn keywords(name: Name) []const []const u8 {
        return switch (name) {
            .orientation => &.{ "portrait", "landscape" },
            .color_gamut, .video_color_gamut => &.{ "srgb", "p3", "rec2020" },
            .update => &.{ "none", "slow", "fast" },
            .hover, .any_hover => &.{ "none", "hover" },
            .pointer, .any_pointer => &.{ "none", "coarse", "fine" },
            .overflow_block => &.{ "none", "scroll", "optional-paged", "paged" },
            .overflow_inline => &.{ "none", "scroll" },
            .prefers_color_scheme => &.{ "light", "dark" },
            .prefers_reduced_motion, .prefers_reduced_transparency, .prefers_reduced_data => &.{ "no-preference", "reduce" },
            .prefers_contrast => &.{ "no-preference", "more", "less", "custom" },
            .forced_colors => &.{ "none", "active" },
            .inverted_colors => &.{ "none", "inverted" },
            .dynamic_range, .video_dynamic_range => &.{ "standard", "high" },
            .scan => &.{ "interlace", "progressive" },
            .display_mode => &.{ "fullscreen", "standalone", "minimal-ui", "browser", "picture-in-picture" },
            .environment_blending => &.{ "opaque", "additive", "subtractive" },
            .nav_controls => &.{ "none", "back" },
            .scripting => &.{ "none", "initial-only", "enabled" },
            .scrollable => &.{ "none", "top", "right", "bottom", "left", "block-start", "inline-start", "block-end", "inline-end", "x", "y", "block", "inline" },
            .stuck => &.{ "none", "top", "right", "bottom", "left", "block-start", "inline-start", "block-end", "inline-end" },
            .snapped => &.{ "none", "x", "y", "block", "inline", "both" },
            else => &.{},
        };
    }

    /// Whether a boolean context reads the first keyword as false. Neither
    /// orientation nor a color scheme has a value that means none.
    pub fn hasNone(name: Name) bool {
        return switch (name) {
            .orientation, .prefers_color_scheme, .color_gamut, .dynamic_range, .video_color_gamut, .video_dynamic_range, .scan, .display_mode => false,
            else => true,
        };
    }

    /// The axes a container must have containment along for a query of
    /// this feature, by css-conditional-5 §size-container.
    pub fn axes(name: Name) Axes {
        return switch (name) {
            .width => .{ .horizontal = true },
            .height => .{ .vertical = true },
            .inline_size => .{ .inline_axis = true },
            .block_size => .{ .block_axis = true },
            else => .{ .inline_axis = true, .block_axis = true },
        };
    }

    /// Whether the feature is a size feature of a container query.
    pub fn isContainerFeature(name: Name) bool {
        return switch (name) {
            .width, .height, .inline_size, .block_size, .aspect_ratio, .orientation => true,
            else => false,
        };
    }

    /// Whether the feature is one of mediaqueries-5.
    pub fn isMediaFeature(name: Name) bool {
        return switch (name) {
            .inline_size, .block_size => false,
            else => !name.isScrollStateFeature(),
        };
    }

    /// Whether the feature is one of a `scroll-state()` query.
    pub fn isScrollStateFeature(name: Name) bool {
        return switch (name) {
            .scrollable, .stuck, .snapped => true,
            else => false,
        };
    }

    /// The feature `text` names, compared as CSS compares names, or null.
    pub fn lookup(text: []const u8) ?Name {
        var buffer: [32]u8 = undefined;
        if (text.len > buffer.len) return null;
        for (text, buffer[0..text.len]) |c, *out| out.* = if (c == '-') '_' else std.ascii.toLower(c);
        return std.meta.stringToEnum(Name, buffer[0..text.len]);
    }
};

test "feature names are read as CSS writes them" {
    try std.testing.expectEqual(Name.prefers_color_scheme, Name.lookup("prefers-color-scheme"));
    try std.testing.expectEqual(Name.width, Name.lookup("WIDTH"));
    try std.testing.expectEqual(Name.horizontal_viewport_segments, Name.lookup("horizontal-viewport-segments"));
    try std.testing.expectEqual(null, Name.lookup("device-posture"));
    try std.testing.expectEqual(null, Name.lookup("min-width"));
}
