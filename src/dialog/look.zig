//! zui's own look of a dialog, twice: as CSS for a window that has a sheet,
//! and as the fields of each part for a window that has none, as
//! `src/slider/look.zig` keeps a slider's.
//!
//! Both come from the themes of src/theme.zig. The fields take the theme of
//! the window's color scheme, which the dialog picks by the window's
//! preferences as a tooltip does, and the CSS is written at compile time
//! from the light theme, with the dark theme's colors under
//! `@media (prefers-color-scheme: dark)`, as `theme.Schemes.format` writes a
//! sheet of both. The default answer is the theme's accent button, an
//! answer that destroys its danger button, and any other its quiet button,
//! as `theme.Classes` builds them.
//!
//! The functions return a `style.Box` or a text style, as
//! `src/slider/look.zig` does, for the caller to add what the part is.

const std = @import("std");
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const theme_ = @import("../theme.zig");
const Color = geometry.Color;
const Theme = theme_.Theme;

/// How wide the dialog grows at most, in logical pixels.
pub const max_width = 400;

/// What kind of button an answer is.
pub const Kind = enum { default, destructive, other };

/// The backdrop's color, which dims the window under the dialog.
fn scrim(theme: Theme) Color {
    return switch (theme.scheme) {
        .light => .rgba(0x00000066),
        .dark => .rgba(0x00000099),
    };
}

/// The shadow under the dialog.
const shadow: style.Shadow = .{ .offset = .{ .y = 8 }, .blur = 24, .color = .rgba(0x00000040) };

pub fn backdrop(theme: Theme) style.Box {
    return .{
        .direction = .column,
        .align_main = .center,
        .align_cross = .center,
        .padding = .all(theme.spacing.large),
        .background = scrim(theme),
    };
}

pub fn dialog(theme: Theme) style.Box {
    return .{
        .direction = .column,
        .width = .{ .percent = 1 },
        .max_width = .{ .fixed = max_width },
        .padding = .all(theme.spacing.largest),
        .gap = theme.spacing.medium,
        .background = theme.background,
        .border = .{ .widths = .all(1), .color = theme.border.rest },
        .radius = .all(theme.radii.large),
        .shadow = shadow,
    };
}

/// What the texts of the dialog take, unless they set their own.
pub fn text(theme: Theme) style.Inherited {
    return .{ .size = theme.type_scale.body, .color = theme.text.primary };
}

/// The box of the message and of the detail, which wraps their text at
/// the dialog's width.
pub fn message() style.Box {
    return .{ .width = .{ .percent = 1 } };
}

pub fn messageText(theme: Theme) style.Inherited {
    return .{ .size = theme.type_scale.large, .weight = .semibold };
}

pub fn detailText(theme: Theme) style.Inherited {
    return .{ .color = theme.text.muted };
}

pub fn answers(theme: Theme) style.Box {
    return .{
        .direction = .row,
        .align_main = .end,
        .width = .{ .percent = 1 },
        .gap = theme.spacing.small,
        .padding = .{ .top = theme.spacing.small },
    };
}

pub fn answer(theme: Theme, kind: Kind) style.Box {
    const classes: theme_.Classes = .init(theme);
    return switch (kind) {
        .default => classes.button,
        .destructive => classes.button.with(classes.danger),
        .other => classes.button.with(classes.quiet),
    };
}

pub fn answerText(theme: Theme, kind: Kind) style.Inherited {
    const classes: theme_.Classes = .init(theme);
    return switch (kind) {
        .default => classes.button_text,
        .destructive => classes.danger_text,
        .other => classes.quiet_text,
    };
}

/// The look as CSS, the text of `dialog.look`.
pub const css = layout ++ colors(.light, "") ++ "@media (prefers-color-scheme: dark) {\n" ++ colors(.dark, "  ") ++ "}\n";

/// The rules that set no color, which the two schemes share.
const layout = std.fmt.comptimePrint(
    \\.zui-dialog-backdrop {{ display: flex; flex-direction: column; align-items: center; justify-content: center; box-sizing: border-box; padding: {d}px; }}
    \\.zui-dialog {{ display: flex; flex-direction: column; box-sizing: border-box; width: 100%; max-width: {d}px; padding: {d}px; gap: {d}px; border: 1px solid; border-radius: {d}px; box-shadow: 0 8px 24px rgba(0, 0, 0, 0.25); font-size: {d}px; }}
    \\.zui-dialog-message {{ width: 100%; font-size: {d}px; font-weight: 600; }}
    \\.zui-dialog-detail {{ width: 100%; }}
    \\.zui-dialog-answers {{ display: flex; flex-direction: row; justify-content: flex-end; width: 100%; gap: {d}px; padding-top: {d}px; }}
    \\.zui-dialog-answer {{ display: flex; flex-direction: row; align-items: center; justify-content: center; padding: {d}px {d}px; border: 1px solid; border-radius: {d}px; font-weight: 500; cursor: default; }}
    \\
, .{
    light.spacing.large,
    max_width,
    light.spacing.largest,
    light.spacing.medium,
    light.radii.large,
    light.type_scale.body,
    light.type_scale.large,
    light.spacing.small,
    light.spacing.small,
    light.spacing.small,
    light.spacing.medium,
    light.radii.medium,
});

const light: Theme = .light;

/// The rules that set the colors of the theme of `scheme`, each line after
/// `indent`.
fn colors(comptime scheme: theme_.Scheme, comptime indent: []const u8) []const u8 {
    const theme: Theme = switch (scheme) {
        .light => .light,
        .dark => .dark,
    };
    @setEvalBranchQuota(20_000);
    return std.fmt.comptimePrint(
        indent ++ ".zui-dialog-backdrop {{ background-color: {s}; }}\n" ++
            indent ++ ".zui-dialog {{ background-color: {s}; border-color: {s}; color: {s}; }}\n" ++
            indent ++ ".zui-dialog-detail {{ color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer {{ background-color: {s}; border-color: {s}; color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:hover {{ background-color: {s}; border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:active {{ background-color: {s}; border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:focus-visible {{ border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(default) {{ background-color: {s}; border-color: {s}; color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(default):hover {{ background-color: {s}; border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(default):active {{ background-color: {s}; border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(default):focus-visible {{ border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(destructive) {{ background-color: {s}; border-color: {s}; color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(destructive):hover {{ background-color: {s}; border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(destructive):active {{ background-color: {s}; border-color: {s}; }}\n" ++
            indent ++ ".zui-dialog-answer:state(destructive):focus-visible {{ border-color: {s}; }}\n",
        .{
            hex(scrim(theme)),
            hex(theme.background),
            hex(theme.border.rest),
            hex(theme.text.primary),
            hex(theme.text.muted),
            // The quiet button.
            hex(theme.surface.rest),
            hex(theme.border.rest),
            hex(theme.text.primary),
            hex(theme.surface.hover),
            hex(theme.border.hover),
            hex(theme.surface.pressed),
            hex(theme.border.pressed),
            hex(theme.accent.rest),
            // The accent button.
            hex(theme.accent.rest),
            hex(theme.accent.rest),
            hex(theme.text.on_accent),
            hex(theme.accent.hover),
            hex(theme.accent.hover),
            hex(theme.accent.pressed),
            hex(theme.accent.pressed),
            hex(theme.text.primary),
            // The danger button.
            hex(theme.danger.rest),
            hex(theme.danger.rest),
            hex(theme.text.on_danger),
            hex(theme.danger.hover),
            hex(theme.danger.hover),
            hex(theme.danger.pressed),
            hex(theme.danger.pressed),
            hex(theme.text.primary),
        },
    );
}

/// `color` as CSS's `#rrggbbaa`, at compile time.
fn hex(comptime color: Color) []const u8 {
    return std.fmt.comptimePrint("#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ color.r, color.g, color.b, color.a });
}
