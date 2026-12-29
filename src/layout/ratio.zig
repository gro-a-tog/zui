//! The sizes that an aspect ratio gives and holds, where they need no pass
//! over a tape (css-sizing-4 §5.1).

const std = @import("std");
const geometry = @import("../geometry.zig");
const layout = @import("../layout.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");

/// The padding that the box a ratio is of leaves out of a border box, across
/// and down.
pub const Sides = struct { across: f32, down: f32 };

/// The `Sides` of `flexbox`, whose padding is `padding`: none where the ratio
/// is of the border box, and the padding where it is of the content box, which
/// `box_sizing` picks, and which `aspect-ratio: auto && <ratio>` picks
/// whatever it says.
pub fn sidesOf(flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, padding: geometry.Edges) Sides {
    const is_content = flexbox.box_sizing == .content_box or lengths.is_ratio_auto;
    if (!is_content) return .{ .across = 0, .down = 0 };
    return .{ .across = padding.left + padding.right, .down = padding.top + padding.bottom };
}

/// The width that the ratio of `flexbox` makes of `height`, both of its
/// border box.
pub fn widthOf(flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, padding: geometry.Edges, height: f32) f32 {
    const sides = sidesOf(flexbox, lengths, padding);
    return @max(height - sides.down, 0) * flexbox.aspect_ratio + sides.across;
}

/// The height that the ratio of `flexbox` makes of `width`, both of its
/// border box.
pub fn heightOf(flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, padding: geometry.Edges, width: f32) f32 {
    const sides = sidesOf(flexbox, lengths, padding);
    return @max(width - sides.across, 0) / flexbox.aspect_ratio + sides.down;
}

/// The least and the largest size of a border box along one axis.
pub const Limits = struct {
    least: f32 = 0,
    most: f32 = std.math.inf(f32),

    /// `size` between the two. The least wins where they disagree.
    pub fn hold(limits: Limits, size: f32) f32 {
        return @max(@min(size, limits.most), limits.least);
    }
};

/// `limits` of the automatic width of a box with a ratio, with those of its
/// height sent through the ratio ("Size transfers"): a minimum height as a
/// minimum width no larger than its maximum width, and a maximum height as a
/// maximum width no smaller than its minimum width. Neither is less than the
/// padding the box has down. A share is of `basis`, and sends nothing where
/// that is null.
pub fn transferLimits(flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, padding: geometry.Edges, basis: ?f32, limits: Limits) Limits {
    const sides = padding.top + padding.bottom;
    const extra = layout.boxExtra(flexbox, sides);
    const least = layout.resolveLimit(.vertical, .min_height, flexbox, lengths, extra, basis, 0);
    const most = layout.resolveLimit(.vertical, .max_height, flexbox, lengths, extra, basis, std.math.inf(f32));
    return .{
        .least = if (least > 0) @max(limits.least, @min(widthOf(flexbox, lengths, padding, @max(least, sides)), limits.most)) else limits.least,
        .most = if (std.math.isFinite(most)) @min(limits.most, @max(widthOf(flexbox, lengths, padding, @max(most, sides)), limits.least)) else limits.most,
    };
}

/// The limits that the height of a flex item takes from those of its width
/// through its ratio (css-flexbox-1 §4.5), which are no less than the padding
/// it has across. A share is of `basis`.
pub fn heightLimits(flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, padding: geometry.Edges, basis: ?f32) Limits {
    const sides = padding.left + padding.right;
    const extra = layout.boxExtra(flexbox, sides);
    const inf = std.math.inf(f32);
    const least = layout.resolveLimit(.horizontal, .min_width, flexbox, lengths, extra, basis, 0);
    const most = layout.resolveLimit(.horizontal, .max_width, flexbox, lengths, extra, basis, inf);
    return .{
        .least = if (least > 0) heightOf(flexbox, lengths, padding, @max(least, sides)) else 0,
        .most = if (std.math.isFinite(most)) heightOf(flexbox, lengths, padding, @max(most, sides)) else inf,
    };
}

/// Gives `root`, a box out of flow with a ratio, the sizes to lay out by
/// where it left them `auto`, whose insets and margins leave it `room` in a
/// containing block `block_height` high (css-position-3 §4.2). Its height is
/// the one its ratio makes of its width, and fills `room` only where
/// `align-self` says `stretch` or nothing gives the box a width. Its width is the one its ratio makes of a
/// definite height, and otherwise what `auto` gives any box, between the
/// limits its height sends it. `is_between` says of each axis whether both
/// of its insets are lengths.
pub noinline fn holdOut(root: *Tape.Layout, flexbox: *const Tape.RareLayout, lengths: *const style.Lengths, room: geometry.Size, block_height: f32, is_between: [2]bool) void {
    const padding = root.padding;
    // Two insets stretch no picture (css-position-3 §4.2).
    const is_replaced = flexbox.isReplaced();
    if (std.meta.eql(root.height, style.Sizing.auto)) {
        const lacks_width = !is_replaced and !is_between[0] and std.meta.eql(root.width, style.Sizing.auto);
        const is_stretched = is_between[1] and (lacks_width or flexbox.align_self.isStretch());
        root.height = if (is_stretched) .{ .fixed = @max(room.h - layout.boxExtra(flexbox, padding.top + padding.bottom), 0) } else .max_content;
    }
    if (!std.meta.eql(root.width, style.Sizing.auto)) return;
    switch (root.height) {
        .fixed, .percent => {
            // The width the ratio gives, and no less than the content
            // where the minimum is `auto`.
            root.width = .min_content;
        },
        .fit, .grow, .min_content, .max_content, .fit_content => if (is_replaced) {
            root.width = .max_content;
        } else if (is_between[0]) {
            const width = transferLimits(flexbox, lengths, padding, block_height, .{}).hold(room.w);
            root.width = .{ .fixed = @max(width - layout.boxExtra(flexbox, padding.left + padding.right), 0) };
        },
    }
}
