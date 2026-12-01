//! Where a picture goes inside the box that shows it: CSS's `object-fit`
//! and `object-position`, from CSS Images Level 3, section 5.5 and 5.6.
//!
//! `place` takes the picture's own size and the element's content box and
//! returns the rectangle the whole picture covers, which may reach past the
//! box. What reaches past it is cut away where the picture is drawn.
//!
//! Pure functions of values, as std/math.zig has them: nothing is kept and
//! nothing can fail.

const std = @import("std");
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const Size = geometry.Size;

/// How a picture's size follows its box: CSS's `object-fit`.
pub const Fit = enum(u3) {
    /// As large as the box, whatever its proportions.
    fill,
    /// As large as fits inside the box in its own proportions.
    contain,
    /// As small as covers the box in its own proportions.
    cover,
    /// Its own size.
    none,
    /// Its own size, or `contain` where that is smaller.
    scale_down,
};

/// Where a picture goes along one axis of its box, from the box's start
/// edge.
pub const Offset = union(enum) {
    /// A fraction of the room the picture leaves, which is the box's length
    /// less the picture's: 0 puts it at the start, 1 at the end, as CSS's
    /// percentages of `object-position` do. The room is negative where the
    /// picture is the larger.
    percent: f32,
    /// Logical pixels from the start edge to the picture's.
    fixed: f32,

    pub const start: Offset = .{ .percent = 0 };
    pub const center: Offset = .{ .percent = 0.5 };
    pub const end: Offset = .{ .percent = 1 };

    /// Where the picture's start edge goes when it is `length` long in a box
    /// `extent` long, from the box's start edge.
    pub fn resolve(offset: Offset, extent: f32, length: f32) f32 {
        return switch (offset) {
            .percent => |fraction| (extent - length) * fraction,
            .fixed => |pixels| pixels,
        };
    }
};

/// Where a picture goes in its box: CSS's `object-position`, whose initial
/// value is the center.
pub const Position = struct {
    x: Offset = .center,
    y: Offset = .center,

    pub const center: Position = .{};
    pub const top_left: Position = .{ .x = .start, .y = .start };
    pub const bottom_right: Position = .{ .x = .end, .y = .end };
};

/// The rectangle a picture of `size` logical pixels covers in `box` when it
/// fits as `fit` says and sits where `position` says. A picture or a box
/// with no area covers nothing.
pub fn place(fit: Fit, position: Position, size: Size, box: Rect) Rect {
    if (!(size.w > 0 and size.h > 0 and box.w > 0 and box.h > 0)) return .{ .x = box.x, .y = box.y };
    const contain = @min(box.w / size.w, box.h / size.h);
    const scale: Size = switch (fit) {
        .fill => .{ .w = box.w / size.w, .h = box.h / size.h },
        .contain => .{ .w = contain, .h = contain },
        .cover => cover: {
            const factor = @max(box.w / size.w, box.h / size.h);
            break :cover .{ .w = factor, .h = factor };
        },
        .none => .{ .w = 1, .h = 1 },
        .scale_down => .{ .w = @min(contain, 1), .h = @min(contain, 1) },
    };
    const w = size.w * scale.w;
    const h = size.h * scale.h;
    return .{
        .x = box.x + position.x.resolve(box.w, w),
        .y = box.y + position.y.resolve(box.h, h),
        .w = w,
        .h = h,
    };
}

const testing = std.testing;

/// A box of 200 by 100 logical pixels whose top left is at 10, 20.
const wide_box: Rect = .{ .x = 10, .y = 20, .w = 200, .h = 100 };

test "fill stretches the picture over the box" {
    const picture: Size = .{ .w = 50, .h = 50 };
    try testing.expectEqual(wide_box, place(.fill, .center, picture, wide_box));
    // Its position has no room to act on.
    try testing.expectEqual(wide_box, place(.fill, .bottom_right, picture, wide_box));
}

test "contain keeps the proportions and fits inside, centered by default" {
    // A square in a wide box is as tall as the box, with room on each side.
    try testing.expectEqual(Rect{ .x = 60, .y = 20, .w = 100, .h = 100 }, place(.contain, .center, .{ .w = 50, .h = 50 }, wide_box));
    // A wider picture is as wide as the box, with room above and below.
    try testing.expectEqual(Rect{ .x = 10, .y = 45, .w = 200, .h = 50 }, place(.contain, .center, .{ .w = 400, .h = 100 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .w = 100, .h = 100 }, place(.contain, .top_left, .{ .w = 50, .h = 50 }, wide_box));
    try testing.expectEqual(Rect{ .x = 110, .y = 20, .w = 100, .h = 100 }, place(.contain, .bottom_right, .{ .w = 50, .h = 50 }, wide_box));
}

test "cover keeps the proportions and covers the box, reaching past it" {
    // A square in a wide box is as wide as the box and twice as tall.
    try testing.expectEqual(Rect{ .x = 10, .y = -30, .w = 200, .h = 200 }, place(.cover, .center, .{ .w = 50, .h = 50 }, wide_box));
    // At the top, the bottom half reaches past the box.
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .w = 200, .h = 200 }, place(.cover, .top_left, .{ .w = 50, .h = 50 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = -80, .w = 200, .h = 200 }, place(.cover, .bottom_right, .{ .w = 50, .h = 50 }, wide_box));
}

test "none keeps the picture's own size, and a position moves it" {
    const picture: Size = .{ .w = 300, .h = 40 };
    try testing.expectEqual(Rect{ .x = -40, .y = 50, .w = 300, .h = 40 }, place(.none, .center, picture, wide_box));
    // CSS's `object-position: 25% 75%`: a quarter of the room on the left,
    // which is negative, and three quarters of it above.
    try testing.expectEqual(Rect{ .x = -15, .y = 65, .w = 300, .h = 40 }, place(.none, .{ .x = .{ .percent = 0.25 }, .y = .{ .percent = 0.75 } }, picture, wide_box));
    // CSS's `object-position: 8px -4px`.
    try testing.expectEqual(Rect{ .x = 18, .y = 16, .w = 300, .h = 40 }, place(.none, .{ .x = .{ .fixed = 8 }, .y = .{ .fixed = -4 } }, picture, wide_box));
}

test "scale-down is none for a picture that fits, and contain for one that does not" {
    try testing.expectEqual(Rect{ .x = 90, .y = 50, .w = 40, .h = 40 }, place(.scale_down, .center, .{ .w = 40, .h = 40 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = 57.5, .w = 200, .h = 25 }, place(.scale_down, .center, .{ .w = 800, .h = 100 }, wide_box));
    // A picture as large as the box is the same either way.
    try testing.expectEqual(wide_box, place(.scale_down, .center, .{ .w = 200, .h = 100 }, wide_box));
}

test "a picture or a box with no area covers nothing" {
    try testing.expectEqual(Rect{ .x = 10, .y = 20 }, place(.cover, .center, .{ .w = 0, .h = 10 }, wide_box));
    try testing.expectEqual(Rect{ .x = 3, .y = 4 }, place(.contain, .center, .{ .w = 10, .h = 10 }, .{ .x = 3, .y = 4, .w = 0, .h = 9 }));
    try testing.expectEqual(Rect{}, place(.fill, .center, .{ .w = std.math.nan(f32), .h = 10 }, .{}));
}
