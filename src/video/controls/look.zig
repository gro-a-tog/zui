//! zui's own look of a video player's controls, twice: as CSS for a window
//! that has a sheet, and as the fields of each part for a window that has
//! none, for the reason `slider/look.zig` gives. The test "controls in a
//! window with no sheet look as zui's sheet draws them" holds the two
//! together, but for the focus look, as `slider/look.zig` says.
//!
//! The functions return a `style.Box` as `style.Box.with` does, for the
//! caller to add what the part is to it.

const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Color = geometry.Color;

/// The look as CSS, the text of `controls.look`.
pub const css = @embedFile("default.css");

const accent: Color = .rgb(0x2563eb);
const bar: Color = .rgb(0xf4f4f5);
const ink: Color = .rgb(0x18181b);
const ink_disabled: Color = .rgb(0xa1a1aa);
const button_hover: Color = .rgb(0xe4e4e7);
const button_active: Color = .rgb(0xd4d4d8);
const backdrop: Color = .rgb(0x000000);

const button_size = 28;

/// How tall a glyph is.
pub const glyph_size = 18;

/// How long the volume is.
pub const volume_length = 72;

/// What the controls hand down to their texts and their glyphs.
pub const text: style.Inherited = .{ .size = 13, .color = ink };

pub fn player() style.Box {
    return .{
        .direction = .column,
        .width = .{ .percent = 1 },
        .height = .{ .percent = 1 },
        .background = backdrop,
    };
}

pub fn picture() style.Box {
    return .{
        .flex = .weight(1),
        .width = .{ .percent = 1 },
        .min_height = .zero,
    };
}

pub fn controls() style.Box {
    return .{
        .direction = .row,
        .align_cross = .center,
        .gap = 8,
        .width = .{ .percent = 1 },
        .padding = .symmetric(10, 4),
        .background = bar,
    };
}

pub fn button(is_disabled: bool) style.Box {
    return .{
        .direction = .row,
        .flex = .{},
        .align_main = .center,
        .align_cross = .center,
        .min_width = .{ .fixed = button_size },
        .height = .{ .fixed = button_size },
        .padding = .symmetric(4, 0),
        .border = .{ .widths = .all(2), .color = .transparent },
        .radius = .all(6),
        .hover = .{ .background = button_hover },
        .active = .{ .background = button_active },
        .focus = .{ .border_color = accent },
        .cursor = if (is_disabled) .default else .pointer,
    };
}

/// What a disabled button hands down in place of `text`.
pub const text_disabled: style.Inherited = .{ .color = ink_disabled };

/// The slider that seeks, among the parts of the row.
pub const seek_length: style.Sizing = .{ .grow = 1 };

pub fn time() style.Box {
    return .{ .direction = .row, .gap = 4 };
}
