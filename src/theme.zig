//! A theme: the colors, text sizes, spacing steps and radii that an app's
//! components share, derived from a few seeds.
//!
//! A `Theme` is a plain value, and zui keeps no current one. An app holds a
//! theme in its state or hands one down in props, where it hashes like any
//! other prop, so a view runs again when its theme changes. `Theme.init`
//! runs at compile time, so a theme that is a constant costs nothing in a
//! frame.
//!
//! `Theme.init` expands its seeds as `std.Random.Xoshiro256.init` in
//! std/Random/Xoshiro256.zig expands one integer into a generator's state,
//! and the named themes and scales are declarations on their type, as
//! `std.Io.Threaded.UseSendfile.default` is.

const std = @import("std");
const color = @import("color.zig");
const geometry = @import("geometry.zig");
const Color = geometry.Color;

/// Whether a theme puts dark text on a light background or the reverse.
pub const Scheme = enum { light, dark };

/// The colors one part of an element takes as the pointer acts on it. They
/// are data an element declares, so changing between them runs no app code.
pub const States = struct {
    rest: Color,
    hover: Color,
    pressed: Color,
};

/// Text colors, each with the surfaces it is legible on.
pub const Text = struct {
    /// Body text, for the background and every state of `surface`.
    primary: Color,
    /// Quieter text such as a caption or a placeholder, for the same
    /// surfaces as `primary`.
    muted: Color,
    /// Text for every state of `accent`.
    on_accent: Color,
};

/// Text sizes in logical pixels, each a whole number so glyphs sit on the
/// pixel grid at a scale of 1.
pub const TypeScale = struct {
    small: f32,
    body: f32,
    large: f32,
    title: f32,
    display: f32,

    pub const default: TypeScale = .init(14, 1.25);

    /// A scale where each size is `ratio` times the one before it, around
    /// `body`.
    pub fn init(body: f32, ratio: f32) TypeScale {
        return .{
            .small = @round(body / ratio),
            .body = @round(body),
            .large = @round(body * ratio),
            .title = @round(body * ratio * ratio),
            .display = @round(body * ratio * ratio * ratio),
        };
    }
};

/// Lengths in logical pixels for padding and gaps.
pub const Spacing = struct {
    smallest: f32,
    small: f32,
    medium: f32,
    large: f32,
    largest: f32,

    pub const default: Spacing = .init(4);

    /// Steps of 1, 2, 3, 4 and 6 times `unit`.
    pub fn init(unit: f32) Spacing {
        return .{ .smallest = unit, .small = 2 * unit, .medium = 3 * unit, .large = 4 * unit, .largest = 6 * unit };
    }
};

/// Corner radii in logical pixels.
pub const Radii = struct {
    small: f32,
    medium: f32,
    large: f32,

    pub const default: Radii = .init(4);

    /// Radii of 1, 1.5 and 2.5 times `unit`.
    pub fn init(unit: f32) Radii {
        return .{ .small = unit, .medium = 1.5 * unit, .large = 2.5 * unit };
    }
};

/// What a theme is derived from.
pub const Seeds = struct {
    /// The window's own color.
    background: Color,
    /// Body text on the background. Which of the two is lighter decides
    /// the scheme.
    text: Color,
    /// The color of the element that asks for attention: a primary button,
    /// a selection, a focus ring.
    accent: Color,
    type_scale: TypeScale = .default,
    spacing: Spacing = .default,
    radii: Radii = .default,
};

pub const Theme = struct {
    scheme: Scheme,
    /// The window's own color.
    background: Color,
    /// An area set apart from the background: a card, a field, a quiet
    /// button. Each state steps further from the background toward the text.
    surface: States,
    /// The element that asks for attention. Each state steps further from
    /// `text.on_accent`, so its label never loses contrast.
    accent: States,
    /// The outline of a surface.
    border: States,
    text: Text,
    type_scale: TypeScale,
    spacing: Spacing,
    radii: Radii,

    pub const light: Theme = .init(.{ .background = .rgb(0xffffff), .text = .rgb(0x18181b), .accent = .rgb(0x2563eb) });
    pub const dark: Theme = .init(.{ .background = .rgb(0x18181b), .text = .rgb(0xf4f4f5), .accent = .rgb(0x60a5fa) });

    /// Derives every color from the seeds. Steps are in Oklab lightness, so
    /// a hover looks like the same change in a light theme as in a dark one.
    ///
    /// The two named themes give text a contrast ratio of at least 4.5 on
    /// each surface it is meant for. Other seeds are derived by the same
    /// rules and are not checked: `color.contrast` tells what they reach.
    pub fn init(seeds: Seeds) Theme {
        @setEvalBranchQuota(100_000);
        const scheme: Scheme = if (color.luminance(seeds.background) < color.luminance(seeds.text)) .dark else .light;
        // Lightening moves a dark background toward its light text, and
        // darkening moves a light one toward its dark text.
        const toward_text: f32 = if (scheme == .dark) 1 else -1;
        const on_accent = color.pickText(seeds.accent);
        const from_on_accent: f32 = if (on_accent.r == 0) 1 else -1;
        return .{
            .scheme = scheme,
            .background = seeds.background,
            .surface = .{
                .rest = color.lighten(seeds.background, 0.04 * toward_text),
                .hover = color.lighten(seeds.background, 0.07 * toward_text),
                .pressed = color.lighten(seeds.background, 0.10 * toward_text),
            },
            .accent = .{
                .rest = seeds.accent,
                .hover = color.lighten(seeds.accent, 0.05 * from_on_accent),
                .pressed = color.lighten(seeds.accent, 0.10 * from_on_accent),
            },
            .border = .{
                .rest = color.lighten(seeds.background, 0.14 * toward_text),
                .hover = color.lighten(seeds.background, 0.24 * toward_text),
                .pressed = color.lighten(seeds.background, 0.34 * toward_text),
            },
            .text = .{
                .primary = seeds.text,
                .muted = color.mix(seeds.text, seeds.background, 0.3),
                .on_accent = on_accent,
            },
            .type_scale = seeds.type_scale,
            .spacing = seeds.spacing,
            .radii = seeds.radii,
        };
    }
};

const named_themes = [_]Theme{ .light, .dark };

fn lightness(of: Color) f32 {
    return color.Oklab.fromColor(of).l;
}

test "the named themes give text a contrast of 4.5 on each surface it is meant for" {
    for (named_themes) |theme| {
        const surfaces = [_]Color{ theme.background, theme.surface.rest, theme.surface.hover, theme.surface.pressed };
        for ([_]Color{ theme.text.primary, theme.text.muted }) |text| {
            for (surfaces) |surface| try std.testing.expect(color.contrast(text, surface) >= 4.5);
        }
        for ([_]Color{ theme.accent.rest, theme.accent.hover, theme.accent.pressed }) |accent| {
            try std.testing.expect(color.contrast(theme.text.on_accent, accent) >= 4.5);
        }
    }
}

test "every color of a named theme is opaque" {
    for (named_themes) |theme| {
        const colors = [_]Color{
            theme.background,     theme.text.primary,   theme.text.muted,      theme.text.on_accent,
            theme.surface.rest,   theme.surface.hover,  theme.surface.pressed, theme.accent.rest,
            theme.accent.hover,   theme.accent.pressed, theme.border.rest,     theme.border.hover,
            theme.border.pressed,
        };
        for (colors) |opaque_color| try std.testing.expectEqual(255, opaque_color.a);
    }
}

test "each state steps further the same way" {
    try std.testing.expectEqual(Scheme.light, Theme.light.scheme);
    try std.testing.expectEqual(Scheme.dark, Theme.dark.scheme);

    for (named_themes) |theme| {
        const toward_text: f32 = if (theme.scheme == .dark) 1 else -1;
        for ([_]States{ theme.surface, theme.border }) |states| {
            // A step is the lightness the seeds asked for, within what 8
            // bits can hold.
            try std.testing.expect((lightness(states.rest) - lightness(theme.background)) * toward_text > 0.03);
            try std.testing.expect((lightness(states.hover) - lightness(states.rest)) * toward_text > 0.02);
            try std.testing.expect((lightness(states.pressed) - lightness(states.hover)) * toward_text > 0.02);
        }
        // A border shows against the surface it outlines, in every state.
        try std.testing.expect((lightness(theme.border.rest) - lightness(theme.surface.pressed)) * toward_text > 0.03);

        try std.testing.expect(color.contrast(theme.text.on_accent, theme.accent.hover) > color.contrast(theme.text.on_accent, theme.accent.rest));
        try std.testing.expect(color.contrast(theme.text.on_accent, theme.accent.pressed) > color.contrast(theme.text.on_accent, theme.accent.hover));
        try std.testing.expect(color.contrast(theme.text.muted, theme.background) < color.contrast(theme.text.primary, theme.background));
    }
}

test "the light theme's colors" {
    const theme: Theme = .light;
    try std.testing.expectEqual(Color.rgb(0xffffff), theme.background);
    try std.testing.expectEqual(States{ .rest = .rgb(0xf2f2f2), .hover = .rgb(0xe8e8e8), .pressed = .rgb(0xdedede) }, theme.surface);
    try std.testing.expectEqual(States{ .rest = .rgb(0x2563eb), .hover = .rgb(0x1652da), .pressed = .rgb(0x0442c8) }, theme.accent);
    try std.testing.expectEqual(States{ .rest = .rgb(0xd1d1d1), .hover = .rgb(0xb1b1b1), .pressed = .rgb(0x929292) }, theme.border);
    try std.testing.expectEqual(Color.rgb(0x18181b), theme.text.primary);
    try std.testing.expectEqual(Color.rgb(0x545457), theme.text.muted);
    try std.testing.expectEqual(color.white, theme.text.on_accent);
    try std.testing.expectEqual(color.black, Theme.dark.text.on_accent);
}

test "one seed restyles what derives from it and nothing else" {
    var seeds: Seeds = .{ .background = .rgb(0xffffff), .text = .rgb(0x18181b), .accent = .rgb(0x2563eb) };
    _ = &seeds;
    const base: Theme = .init(seeds);

    var recolored = seeds;
    recolored.accent = .rgb(0xfacc15);
    const yellow: Theme = .init(recolored);
    try std.testing.expectEqual(Color.rgb(0xfacc15), yellow.accent.rest);
    try std.testing.expectEqual(color.black, yellow.text.on_accent);
    // Dark text on the accent, so its states grow lighter.
    try std.testing.expect(lightness(yellow.accent.pressed) > lightness(yellow.accent.hover));
    try std.testing.expect(lightness(yellow.accent.hover) > lightness(yellow.accent.rest));
    try std.testing.expectEqual(base.surface, yellow.surface);
    try std.testing.expectEqual(base.border, yellow.border);
    try std.testing.expectEqual(base.text.muted, yellow.text.muted);

    var tinted = seeds;
    tinted.background = .rgb(0xfdf6e3);
    const sepia: Theme = .init(tinted);
    try std.testing.expectEqual(base.accent, sepia.accent);
    try std.testing.expect(!std.meta.eql(base.surface, sepia.surface));
    try std.testing.expect(!std.meta.eql(base.border, sepia.border));
    try std.testing.expect(!std.meta.eql(base.text.muted, sepia.text.muted));
    // A tinted background keeps its hue in what derives from it.
    const background: color.Oklch = .fromColor(sepia.background);
    const surface: color.Oklch = .fromColor(sepia.surface.pressed);
    try std.testing.expectApproxEqAbs(background.h, surface.h, 3);

    var resized = seeds;
    resized.type_scale = .init(16, 1.5);
    resized.spacing = .init(5);
    resized.radii = .init(0);
    const large: Theme = .init(resized);
    try std.testing.expectEqual(36, large.type_scale.title);
    try std.testing.expectEqual(15, large.spacing.medium);
    try std.testing.expectEqual(0, large.radii.large);
    try std.testing.expectEqual(base.surface, large.surface);
}

test "a theme computed at compile time equals the same one computed at run time" {
    const seeds = comptime [_]Seeds{
        .{ .background = .rgb(0xffffff), .text = .rgb(0x18181b), .accent = .rgb(0x2563eb) },
        .{ .background = .rgb(0x18181b), .text = .rgb(0xf4f4f5), .accent = .rgb(0x60a5fa) },
        .{ .background = .rgb(0xfdf6e3), .text = .rgb(0x586e75), .accent = .rgb(0xcb4b16), .type_scale = .init(15, 1.2) },
    };
    const at_compile_time = comptime themes: {
        var themes: [seeds.len]Theme = undefined;
        for (&themes, seeds) |*theme, seed| theme.* = .init(seed);
        break :themes themes;
    };
    // The seeds reach the run-time call through a variable, so that nothing
    // can fold it into a constant.
    var runtime_seeds = seeds;
    _ = &runtime_seeds;
    for (at_compile_time, runtime_seeds) |theme, seed| try std.testing.expectEqual(theme, Theme.init(seed));
    try std.testing.expectEqual(Theme.light, Theme.init(runtime_seeds[0]));
    try std.testing.expectEqual(Theme.dark, Theme.init(runtime_seeds[1]));
}

test "a theme in props changes their hash when it changes" {
    const hashProps = @import("view.zig").hashProps;
    const Props = struct { theme: Theme, count: u32 };
    const light = hashProps(Props{ .theme = .light, .count = 1 });
    try std.testing.expectEqual(light, hashProps(Props{ .theme = .light, .count = 1 }));
    try std.testing.expect(light != hashProps(Props{ .theme = .dark, .count = 1 }));

    var nudged: Theme = .light;
    nudged.radii.small += 1;
    try std.testing.expect(light != hashProps(Props{ .theme = nudged, .count = 1 }));
}

test TypeScale {
    try std.testing.expectEqual(TypeScale{ .small = 11, .body = 14, .large = 18, .title = 22, .display = 27 }, TypeScale.default);
    try std.testing.expectEqual(TypeScale{ .small = 11, .body = 16, .large = 24, .title = 36, .display = 54 }, TypeScale.init(16, 1.5));
}

test Spacing {
    try std.testing.expectEqual(Spacing{ .smallest = 4, .small = 8, .medium = 12, .large = 16, .largest = 24 }, Spacing.default);
}

test Radii {
    try std.testing.expectEqual(Radii{ .small = 4, .medium = 6, .large = 10 }, Radii.default);
}
