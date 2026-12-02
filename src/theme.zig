//! A theme: the colors, text sizes, spacing steps and radii that an app's
//! components share, derived from a few seeds, and the classes of the
//! common elements, built from them.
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
//! `std.Io.Threaded.UseSendfile.default` is. `Classes.init` builds its boxes
//! from a theme the same way, as one value made at compile time.
//!
//! `Schemes` holds a theme for each color scheme. A body picks one by the
//! preferences of its window, which the desktop says, and a sheet takes
//! both as custom properties, which follow the window's color scheme with
//! no body run. Its `format` writes them, as `std.SemanticVersion.format`
//! (std/SemanticVersion.zig) writes a version for `{f}`.

const std = @import("std");
const color = @import("color.zig");
const geometry = @import("geometry.zig");
const query = @import("css/query.zig");
const style = @import("style.zig");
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
    /// Text for every state of `danger`.
    on_danger: Color,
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
    /// The color of an element whose action destroys or cannot be undone.
    danger: Color = .rgb(0xdc2626),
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
    /// An element whose action destroys, as `accent` is derived.
    danger: States,
    /// The outline of a surface.
    border: States,
    text: Text,
    type_scale: TypeScale,
    spacing: Spacing,
    radii: Radii,

    pub const light: Theme = .init(.{ .background = .rgb(0xffffff), .text = .rgb(0x18181b), .accent = .rgb(0x2563eb) });
    pub const dark: Theme = .init(.{ .background = .rgb(0x18181b), .text = .rgb(0xf4f4f5), .accent = .rgb(0x60a5fa), .danger = .rgb(0xf87171) });

    /// Derives every color from the seeds. Steps are in Oklab lightness, so
    /// a hover looks like the same change in a light theme as in a dark one.
    ///
    /// The two named themes give text a contrast ratio of at least 4.5 on
    /// each surface it is meant for. Other seeds are derived by the same
    /// rules and are not checked: `color.contrast` tells what they reach.
    pub fn init(seeds: Seeds) Theme {
        const scheme: Scheme = if (color.luminance(seeds.background) < color.luminance(seeds.text)) .dark else .light;
        // Lightening moves a dark background toward its light text, and
        // darkening moves a light one toward its dark text.
        const toward_text: f32 = if (scheme == .dark) 1 else -1;
        const on_accent = color.pickText(seeds.accent);
        const on_danger = color.pickText(seeds.danger);
        return .{
            .scheme = scheme,
            .background = seeds.background,
            .surface = .{
                .rest = color.lighten(seeds.background, 0.04 * toward_text),
                .hover = color.lighten(seeds.background, 0.07 * toward_text),
                .pressed = color.lighten(seeds.background, 0.10 * toward_text),
            },
            .accent = awayFrom(seeds.accent, on_accent),
            .danger = awayFrom(seeds.danger, on_danger),
            .border = .{
                .rest = color.lighten(seeds.background, 0.14 * toward_text),
                .hover = color.lighten(seeds.background, 0.24 * toward_text),
                .pressed = color.lighten(seeds.background, 0.34 * toward_text),
            },
            .text = .{
                .primary = seeds.text,
                .muted = color.mix(seeds.text, seeds.background, 0.3),
                .on_accent = on_accent,
                .on_danger = on_danger,
            },
            .type_scale = seeds.type_scale,
            .spacing = seeds.spacing,
            .radii = seeds.radii,
        };
    }

    /// This theme with `accent` as its accent seed, as the color a user
    /// picked on the desktop: the accent's states and the text on it are
    /// derived again by the rules of `init`, and nothing else changes.
    pub fn withAccent(theme: Theme, accent: Color) Theme {
        var picked = theme;
        picked.text.on_accent = color.pickText(accent);
        picked.accent = awayFrom(accent, picked.text.on_accent);
        return picked;
    }

    /// Writes each color as a custom property, one declaration to a line,
    /// each line after `indent`.
    fn writeProperties(theme: Theme, w: *std.Io.Writer, indent: []const u8) std.Io.Writer.Error!void {
        const properties = [_]struct { []const u8, Color }{
            .{ "background", theme.background },
            .{ "surface", theme.surface.rest },
            .{ "surface-hover", theme.surface.hover },
            .{ "surface-pressed", theme.surface.pressed },
            .{ "accent", theme.accent.rest },
            .{ "accent-hover", theme.accent.hover },
            .{ "accent-pressed", theme.accent.pressed },
            .{ "danger", theme.danger.rest },
            .{ "danger-hover", theme.danger.hover },
            .{ "danger-pressed", theme.danger.pressed },
            .{ "border", theme.border.rest },
            .{ "border-hover", theme.border.hover },
            .{ "border-pressed", theme.border.pressed },
            .{ "text", theme.text.primary },
            .{ "text-muted", theme.text.muted },
            .{ "text-on-accent", theme.text.on_accent },
            .{ "text-on-danger", theme.text.on_danger },
        };
        for (properties) |property| {
            const value = property[1];
            try w.print("{s}--{s}: #{x:0>2}{x:0>2}{x:0>2}", .{ indent, property[0], value.r, value.g, value.b });
            if (value.a != 255) try w.print("{x:0>2}", .{value.a});
            try w.writeAll(";\n");
        }
    }
};

/// A theme for each color scheme, of which a window's preferences pick one.
pub const Schemes = struct {
    light: Theme = .light,
    dark: Theme = .dark,

    pub const default: Schemes = .{};

    /// The theme for `preferences`: the one of their color scheme, with the
    /// accent color the user picked where they name one. A body that reads
    /// them with `Ui.preferences` runs again when they change.
    pub fn pick(schemes: Schemes, preferences: query.Preferences) Theme {
        const theme = switch (preferences.color_scheme) {
            .light => schemes.light,
            .dark => schemes.dark,
        };
        const accent = preferences.accent_color orelse return theme;
        return theme.withAccent(accent);
    }

    /// Both themes with `accent` as their accent seed, or as they are when
    /// it is null.
    pub fn withAccent(schemes: Schemes, accent: ?Color) Schemes {
        const picked = accent orelse return schemes;
        return .{ .light = schemes.light.withAccent(picked), .dark = schemes.dark.withAccent(picked) };
    }

    /// Writes both themes as a sheet: each color a custom property of
    /// `:root`, such as `--accent` and `--text-muted`, the light theme's
    /// first and the dark theme's in `@media (prefers-color-scheme: dark)`.
    /// A rule that reads one with `var()` follows the window's color scheme
    /// with no body run.
    pub fn format(schemes: Schemes, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll(":root {\n");
        try schemes.light.writeProperties(w, "  ");
        try w.writeAll("}\n@media (prefers-color-scheme: dark) {\n  :root {\n");
        try schemes.dark.writeProperties(w, "    ");
        try w.writeAll("  }\n}\n");
    }
};

/// The states of an element of color `rest` whose text is `text`, each a step
/// further from the text so that the text never loses contrast.
fn awayFrom(rest: Color, text: Color) States {
    const direction: f32 = if (text.r == 0) 1 else -1;
    return .{
        .rest = rest,
        .hover = color.lighten(rest, 0.05 * direction),
        .pressed = color.lighten(rest, 0.10 * direction),
    };
}

/// The boxes and texts of the common elements, built from one theme's
/// tokens. Each is a class: a box to open as it is or to put fields over
/// with `style.Box.with`, a partial to put over such a box, or a look for
/// `Ui.write`. A box's own text goes in the `*_text` style beside it, which
/// `Ui.styleText` sets on the element so that its texts take it.
///
/// Classes are a plain value, as a theme is. Built in a container-level
/// constant, as `const classes: Classes = .init(.light);` builds them, or
/// behind `comptime` in a function, they cost nothing in a frame, and
/// neither does a merge of them behind `comptime`.
pub const Classes = struct {
    /// The window's own area, which fills it, with the body text over it.
    surface: style.Box,
    /// The body text: on the background, and on every surface and card.
    text: style.Inherited,
    /// An area set apart from the background, with an outline.
    card: style.Box,
    /// The element that asks for attention, in the accent color, which
    /// takes a click and the focus and shows its hover, its press and its
    /// focus by itself.
    button: style.Box,
    button_text: style.Inherited,
    /// Over `button`: a quieter button on a surface, with an outline.
    quiet: style.Partial(style.Box),
    quiet_text: style.Inherited,
    /// Over `button`: a button whose action destroys.
    danger: style.Partial(style.Box),
    danger_text: style.Inherited,
    /// Over `button`: a button that takes neither a click nor the focus,
    /// and shows no hover.
    disabled: style.Partial(style.Box),
    disabled_text: style.Inherited,
    /// Where text is typed: a surface whose outline shows the hover and, in
    /// the accent color, the focus.
    field: style.Box,
    /// A label beside or above a field.
    label: style.Text,
    /// The title of a page or a section.
    heading: style.Text,

    pub fn init(theme: Theme) Classes {
        const spacing = theme.spacing;
        const button: style.Box = .{
            .direction = .row,
            .padding = .{ .left = spacing.medium, .right = spacing.medium, .top = spacing.small, .bottom = spacing.small },
            .gap = spacing.small,
            .align_main = .center,
            .align_cross = .center,
            .background = theme.accent.rest,
            .border = .{ .widths = .all(1), .color = theme.accent.rest },
            .radius = .all(theme.radii.medium),
            .hover = .{ .background = theme.accent.hover, .border_color = theme.accent.hover },
            .active = .{ .background = theme.accent.pressed, .border_color = theme.accent.pressed },
            .focus = .{ .border_color = theme.text.primary },
            .clickable = true,
            .focusable = true,
        };
        return .{
            .surface = .{
                .width = .fill,
                .height = .fill,
                .padding = .all(spacing.large),
                .gap = spacing.medium,
                .background = theme.background,
            },
            .text = .{ .size = theme.type_scale.body, .color = theme.text.primary },
            .card = .{
                .padding = .all(spacing.large),
                .gap = spacing.small,
                .background = theme.surface.rest,
                .border = .{ .widths = .all(1), .color = theme.border.rest },
                .radius = .all(theme.radii.large),
            },
            .button = button,
            .button_text = .{ .color = theme.text.on_accent, .weight = .medium },
            .quiet = .{
                .background = theme.surface.rest,
                .border = .{ .widths = .all(1), .color = theme.border.rest },
                .hover = .{ .background = theme.surface.hover, .border_color = theme.border.hover },
                .active = .{ .background = theme.surface.pressed, .border_color = theme.border.pressed },
                .focus = .{ .border_color = theme.accent.rest },
            },
            .quiet_text = .{ .color = theme.text.primary, .weight = .medium },
            .danger = .{
                .background = theme.danger.rest,
                .border = .{ .widths = .all(1), .color = theme.danger.rest },
                .hover = .{ .background = theme.danger.hover, .border_color = theme.danger.hover },
                .active = .{ .background = theme.danger.pressed, .border_color = theme.danger.pressed },
            },
            .danger_text = .{ .color = theme.text.on_danger, .weight = .medium },
            .disabled = .{
                .background = theme.surface.rest,
                .border = .{ .widths = .all(1), .color = theme.surface.rest },
                .states = .init(.{ .disabled = true }),
            },
            .disabled_text = .{ .color = theme.text.muted },
            .field = .{
                .width = .fill,
                .padding = .{ .left = spacing.small, .right = spacing.small, .top = spacing.smallest, .bottom = spacing.smallest },
                .background = theme.surface.rest,
                .border = .{ .widths = .all(1), .color = theme.border.rest },
                .radius = .all(theme.radii.small),
                .hover = .{ .border_color = theme.border.hover },
                .focus = .{ .border_color = theme.accent.rest },
                .focusable = true,
            },
            .label = .{ .size = theme.type_scale.small, .color = theme.text.muted, .weight = .medium },
            .heading = .{ .size = theme.type_scale.title, .color = theme.text.primary, .weight = .semibold },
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
        for ([_]Color{ theme.danger.rest, theme.danger.hover, theme.danger.pressed }) |danger| {
            try std.testing.expect(color.contrast(theme.text.on_danger, danger) >= 4.5);
        }
    }
}

test "every color of a named theme is opaque" {
    for (named_themes) |theme| {
        const colors = [_]Color{
            theme.background,     theme.text.primary,   theme.text.muted,      theme.text.on_accent,
            theme.surface.rest,   theme.surface.hover,  theme.surface.pressed, theme.accent.rest,
            theme.accent.hover,   theme.accent.pressed, theme.border.rest,     theme.border.hover,
            theme.border.pressed, theme.danger.rest,    theme.danger.hover,    theme.danger.pressed,
            theme.text.on_danger,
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
        .{ .background = .rgb(0x18181b), .text = .rgb(0xf4f4f5), .accent = .rgb(0x60a5fa), .danger = .rgb(0xf87171) },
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

test "classes built at compile time equal the same ones built at run time" {
    const at_compile_time = comptime [_]Classes{ .init(.light), .init(.dark) };
    var themes = named_themes;
    _ = &themes;
    for (at_compile_time, themes) |classes, theme| try std.testing.expectEqual(classes, Classes.init(theme));
}

test "classes compose over a box, and the result is known at compile time" {
    const classes: Classes = comptime .init(.light);
    const button = comptime classes.button.with(classes.danger).with(.{ .padding = .all(4) });
    comptime std.debug.assert(button.background.r == Theme.light.danger.rest.r);
    try std.testing.expectEqual(Theme.light.danger.rest, button.background);
    try std.testing.expectEqual(Theme.light.danger.hover, button.hover.background.?);
    try std.testing.expectEqual(geometry.Edges.all(4), button.padding);
    // What the danger class leaves alone comes from the button.
    try std.testing.expectEqual(classes.button.radius, button.radius);
    try std.testing.expect(button.clickable);
}

test "a disabled button takes no input and shows no hover" {
    for (named_themes) |theme| {
        const classes: Classes = .init(theme);
        try std.testing.expect(classes.button.isTarget());
        try std.testing.expect(!classes.button.with(classes.disabled).isTarget());
        try std.testing.expect(classes.button.with(classes.quiet).isTarget());
    }
}

test "the text of each class is legible on its box in the named themes" {
    for (named_themes) |theme| {
        const classes: Classes = .init(theme);
        const pairs = [_]struct { style.Box, style.Inherited }{
            .{ classes.surface, classes.text },
            .{ classes.card, classes.text },
            .{ classes.field, classes.text },
            .{ classes.button, classes.button_text },
            .{ classes.button.with(classes.quiet), classes.quiet_text },
            .{ classes.button.with(classes.danger), classes.danger_text },
        };
        for (pairs) |pair| {
            const box, const text = pair;
            try std.testing.expect(color.contrast(text.color.?, box.background) >= 4.5);
            if (box.hover.background) |hover| try std.testing.expect(color.contrast(text.color.?, hover) >= 4.5);
            if (box.active.background) |pressed| try std.testing.expect(color.contrast(text.color.?, pressed) >= 4.5);
        }
        try std.testing.expect(color.contrast(classes.label.color.?, classes.card.background) >= 4.5);
        try std.testing.expect(classes.heading.size.? > classes.text.size.?);
    }
}

test "a theme with another accent derives the accent's states and its text again, and keeps the rest" {
    const red: Color = .rgb(0xe01b24);
    const picked = Theme.light.withAccent(red);
    try std.testing.expectEqual(red, picked.accent.rest);
    try std.testing.expect(color.contrast(picked.text.on_accent, picked.accent.pressed) >= 4.5);
    try std.testing.expectEqual(Theme.light.background, picked.background);
    try std.testing.expectEqual(Theme.light.surface, picked.surface);
    try std.testing.expectEqual(Theme.light.text.primary, picked.text.primary);
}

test "the preferences pick the theme of their color scheme, with the user's accent" {
    const schemes: Schemes = .default;
    try std.testing.expectEqual(Theme.light, schemes.pick(.{}));
    try std.testing.expectEqual(Theme.dark, schemes.pick(.{ .color_scheme = .dark }));
    const accented = schemes.pick(.{ .color_scheme = .dark, .accent_color = .rgb(0x2ec27e) });
    try std.testing.expectEqual(Theme.dark.background, accented.background);
    try std.testing.expectEqual(Color.rgb(0x2ec27e), accented.accent.rest);
}

test "the schemes write a sheet whose dark properties wait on prefers-color-scheme" {
    var buffer: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try w.print("{f}", .{Schemes.default});
    const sheet = w.buffered();
    try std.testing.expectStringStartsWith(sheet, ":root {\n  --background: #ffffff;\n  --surface: ");
    const dark = std.mem.find(u8, sheet, "@media (prefers-color-scheme: dark) {\n  :root {\n    --background: #18181b;\n").?;
    try std.testing.expect(std.mem.find(u8, sheet[0..dark], "--accent: #2563eb;\n") != null);
    try std.testing.expect(std.mem.find(u8, sheet[dark..], "--accent: #60a5fa;\n") != null);
    try std.testing.expectStringEndsWith(sheet, "  }\n}\n");
    try std.testing.expectEqual(2 * 17, std.mem.count(u8, sheet, ": #"));
}

test "a window styled by the schemes' sheet follows the color scheme with no body run" {
    const Window = @import("testing.zig").Window;
    const Ui = @import("Ui.zig");
    const Page = struct {
        pub const Props = struct {};
        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            ui.close(ui.open(.{ .classes = &.{.named("page")} }));
        }
    };
    var source: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&source);
    try w.print("{f}.page {{ width: 40px; height: 40px; background-color: var(--accent); }}", .{Schemes.default});
    var window: Window = try .init(std.testing.allocator, std.testing.io, Page, .{}, .{ .sheet = w.buffered() });
    defer window.deinit();
    try window.frame();
    const paint = &window.core.views.items(.tape)[0].nodes;
    try std.testing.expectEqual(Theme.light.accent.rest, paint.items(.paint)[0].background);
    window.setDesktopPreferences(.{ .color_scheme = .dark });
    try window.frame();
    try std.testing.expectEqual(Theme.dark.accent.rest, paint.items(.paint)[0].background);
    try std.testing.expectEqual(0, window.core.stats.views_rendered);
}
