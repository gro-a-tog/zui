//! zui's own look of a slider, twice: as CSS for a window that has a
//! sheet, and as the fields of each part for a window that has none.
//!
//! A window with a sheet styles the parts by the cascade, where a field an
//! element sets in Zig beats every rule (`css/cascade/Rules.zig`), so there
//! the look can only be rules, which `slider.look` gives the sheet in the
//! user agent origin, and a slider sets no field of it. A window
//! with no sheet has no cascade, so there the look is fields. The test "a
//! slider in a window with no sheet looks as zui's sheet draws it" holds
//! the two together. They differ in one thing: the fields show the focus
//! look on every focus, a click's among them, since `style.Box.focus`
//! knows no other, and the sheet shows it under `:focus-visible`, on a
//! focus the keyboard gave.
//!
//! The functions return a `style.Box` as `style.Box.with` does, for the
//! caller to add what the part is to it.

const style = @import("../style.zig");
const geometry = @import("../geometry.zig");
const Color = geometry.Color;

/// The look as CSS, the text of `slider.look`.
pub const css = @embedFile("default.css");

const accent: Color = .rgb(0x2563eb);
const groove: Color = .rgb(0xd4d4d8);
const line: Color = .rgb(0xa1a1aa);
const line_hover: Color = .rgb(0x52525b);
const knob: Color = .rgb(0xffffff);
const knob_disabled: Color = .rgb(0xf4f4f5);

/// How long the slider is, how thick, and how wide its thumb.
const length = 160;
const thickness = 22;
const thumb_size = 14;
const track_size = 4;
/// How far the thumb reaches past each side of the track, which its
/// margins take back, so that the track's row has it in its middle.
const overhang = (thumb_size - track_size) / 2;

/// The slider itself, `long` along its axis, or as long as the plain look
/// is with null.
pub fn root(is_vertical: bool, long: ?style.Sizing) style.Box {
    const along: style.Sizing = long orelse .{ .fixed = length };
    return .{
        .direction = .row,
        .align_main = .center,
        .align_cross = .center,
        .width = if (is_vertical) .{ .fixed = thickness } else along,
        .height = if (is_vertical) along else .{ .fixed = thickness },
        .padding = if (is_vertical) .symmetric(0, thumb_size / 2) else .symmetric(thumb_size / 2, 0),
        .border = .{ .widths = .all(2), .color = .transparent },
        .radius = .all(6),
        .focus = .{ .border_color = accent },
        .cursor = .pointer,
    };
}

pub fn track(is_vertical: bool) style.Box {
    return .{
        .align_cross = .center,
        .width = if (is_vertical) .{ .fixed = track_size } else .{ .percent = 1 },
        .height = if (is_vertical) .{ .percent = 1 } else .{ .fixed = track_size },
        .radius = .all(track_size / 2),
        .background = groove,
    };
}

pub fn fill(is_vertical: bool, is_disabled: bool) style.Box {
    return .{
        .width = if (is_vertical) .{ .percent = 1 } else .auto,
        .height = if (is_vertical) .auto else .{ .percent = 1 },
        .radius = .all(track_size / 2),
        .background = if (is_disabled) line else accent,
    };
}

pub fn thumb(is_vertical: bool, is_disabled: bool, is_dragging: bool) style.Box {
    return .{
        .width = .{ .fixed = thumb_size },
        .height = .{ .fixed = thumb_size },
        .margin = if (is_vertical) .symmetric(-overhang, -thumb_size / 2) else .symmetric(-thumb_size / 2, -overhang),
        .border = .{ .widths = .all(1), .color = if (is_dragging) accent else line },
        .radius = .all(thumb_size / 2),
        .background = if (is_disabled) knob_disabled else knob,
        .hover = if (is_dragging) .{} else .{ .border_color = line_hover },
    };
}
