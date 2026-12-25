//! The rare group of the cascade's `Style` that holds the emphasis marks of
//! css-text-decor-4 §3 and the fill of the Compatibility Standard §3.6. A null
//! field takes what the ancestors hand down, and the group is null while all
//! are.

const std = @import("std");
const emphasis = @import("../../text/emphasis.zig");
const Color = @import("../../geometry.zig").Color;
const Emphasis = @This();

text_emphasis_style: ?*const emphasis.Mark = null,
text_emphasis_color: ?Tint = null,
text_emphasis_position: ?emphasis.Position = null,
text_emphasis_skip: ?emphasis.Skip = null,
text_fill_color: ?Tint = null,

/// A value of `text-emphasis-color` or `-webkit-text-fill-color`, in which a
/// null color is `currentcolor`, the color of the text.
pub const Tint = struct { color: ?Color = null };

/// Each property at its initial value.
pub const initial: Emphasis = .of(&.{});

/// The group that sets each property to what `whole` holds, which it points
/// into.
pub fn of(whole: *const emphasis.Emphasis) Emphasis {
    return .{
        .text_emphasis_style = &whole.mark,
        .text_emphasis_color = .{ .color = whole.color },
        .text_emphasis_position = whole.position,
        .text_emphasis_skip = whole.skip,
        .text_fill_color = .{ .color = whole.fill },
    };
}

/// What the texts inside an element of this group take: each property it sets,
/// and what `inherited` holds of the rest.
pub fn over(group: Emphasis, inherited: emphasis.Emphasis) emphasis.Emphasis {
    return .{
        .mark = if (group.text_emphasis_style) |mark| mark.* else inherited.mark,
        .color = if (group.text_emphasis_color) |tint| tint.color else inherited.color,
        .position = group.text_emphasis_position orelse inherited.position,
        .skip = group.text_emphasis_skip orelse inherited.skip,
        .fill = if (group.text_fill_color) |tint| tint.color else inherited.fill,
    };
}

test over {
    const inherited: emphasis.Emphasis = .{ .mark = .of("x"), .color = .rgb(0xff0000), .position = .{ .side = .under }, .fill = .rgb(0x00ff00) };
    try std.testing.expectEqual(inherited, (Emphasis{}).over(inherited));
    try std.testing.expectEqual(emphasis.Emphasis{}, initial.over(inherited));
    const own: Emphasis = .{ .text_emphasis_style = &.none, .text_emphasis_color = .{}, .text_fill_color = .{} };
    try std.testing.expectEqual(emphasis.Emphasis{ .position = .{ .side = .under } }, own.over(inherited));
}
