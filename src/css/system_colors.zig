//! The colors of the system colors of css-color-4 (§css-system-colors) in
//! each color scheme. The specification leaves their values to the user
//! agent, so zui takes those WebKitGTK 2.54 draws, the answer key of its
//! reference pages, which `.audit/probes/css-color-logical/system-colors/`
//! renders and reads back. Where the desktop names an accent color, it
//! stands for `AccentColor`, and `AccentColorText` is black or white,
//! whichever contrasts more with it, as `color.pickText` chooses.
//!
//! Modelled on the tables of std/zig/system/x86.zig: one constant for each
//! case, which a function picks from what it is given.

const std = @import("std");
const color = @import("../color.zig");
const css_color = @import("color.zig");
const geometry = @import("../geometry.zig");
const Color = geometry.Color;
const System = css_color.System;

/// The system colors of a light scheme.
pub const light: System = .init(.{
    .accent_color = .rgb(0x007aff),
    .accent_color_text = .rgb(0x000000),
    .active_text = .rgb(0xff0000),
    .button_border = .rgb(0xffffff),
    .button_face = .rgb(0xc0c0c0),
    .button_text = .rgba(0x000000cc),
    .canvas = .rgb(0xffffff),
    .canvas_text = .rgb(0x000000),
    .field = .rgb(0xffffff),
    .field_text = .rgb(0x000000),
    .gray_text = .rgba(0x00000066),
    .highlight = .rgb(0x3484e4),
    .highlight_text = .rgb(0xffffff),
    .link_text = .rgb(0x0000ee),
    .mark = .rgb(0xffff00),
    .mark_text = .rgb(0x000000),
    .selected_item = .rgb(0xc0c0c0),
    .selected_item_text = .rgb(0x000000),
    .visited_text = .rgb(0x551a8b),
});

/// The system colors of a dark scheme.
pub const dark: System = .init(.{
    .accent_color = .rgb(0x007aff),
    .accent_color_text = .rgb(0x000000),
    .active_text = .rgb(0xff9e9e),
    .button_border = .rgb(0xffffff),
    .button_face = .rgb(0xc0c0c0),
    .button_text = .rgb(0xffffff),
    .canvas = .rgb(0x1e1e1e),
    .canvas_text = .rgb(0xffffff),
    .field = .rgb(0x2d2d2d),
    .field_text = .rgb(0xffffff),
    .gray_text = .rgba(0xffffff7f),
    .highlight = .rgb(0x3484e4),
    .highlight_text = .rgb(0xffffff),
    .link_text = .rgb(0x9e9eff),
    .mark = .rgb(0xffff00),
    .mark_text = .rgb(0x000000),
    .selected_item = .rgb(0xc0c0c0),
    .selected_item_text = .rgb(0x000000),
    .visited_text = .rgb(0xd0adf0),
});

/// The system colors of `scheme`, with `accent` as the accent color where
/// the desktop names one.
pub fn palette(scheme: css_color.Scheme, accent: ?Color) System {
    var colors = switch (scheme) {
        .light => light,
        .dark => dark,
    };
    if (accent) |picked| {
        colors.set(.accent_color, picked);
        colors.set(.accent_color_text, color.pickText(picked));
    }
    return colors;
}

test palette {
    try std.testing.expectEqual(Color.rgb(0xffffff), palette(.light, null).get(.canvas));
    try std.testing.expectEqual(Color.rgb(0x1e1e1e), palette(.dark, null).get(.canvas));
    const picked = palette(.dark, .rgb(0x1c71d8));
    try std.testing.expectEqual(Color.rgb(0x1c71d8), picked.get(.accent_color));
    try std.testing.expectEqual(Color.rgb(0xffffff), picked.get(.accent_color_text));
    try std.testing.expectEqual(dark.get(.canvas_text), picked.get(.canvas_text));
}

test "every system color reads from its palette" {
    const colors = palette(.dark, null);
    inline for (@typeInfo(css_color.SystemColor).@"enum".field_names) |field| {
        var name: [field.len]u8 = undefined;
        var len: usize = 0;
        for (field) |c| {
            if (c == '_') continue;
            name[len] = c;
            len += 1;
        }
        const tokens = [_]@import("tokenizer.zig").Token{.{ .tag = .ident, .loc = .{ .start = 0, .end = @intCast(len) } }};
        var reader: @import("values.zig").Reader = .{ .tokens = &tokens, .source = name[0..len] };
        const parsed = css_color.parse(&reader, .{ .system = &colors }) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(colors.get(@field(css_color.SystemColor, field)), parsed.absolute.toColor());
    }
}
