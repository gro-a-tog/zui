//! Where a picture goes inside the box that shows it: CSS's `object-fit` and
//! `object-position` (css-images-3 §5.5, §5.6). `place` returns the rectangle
//! the whole picture covers, which may reach past the box.

const std = @import("std");
const geometry = @import("../geometry.zig");
const AnyPosition = @import("../style/paint.zig").AnyPosition;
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
/// edge: the sum of a share and a length.
pub const Offset = struct {
    /// A fraction of the room the picture leaves, the box's length less the
    /// picture's, as in a percentage of `object-position`: 0 at the start, 1 at
    /// the end. The room is negative where the picture is larger.
    percent: f32 = 0,
    /// Logical pixels past that.
    fixed: f32 = 0,

    pub const start: Offset = .{};
    pub const center: Offset = .{ .percent = 0.5 };
    pub const end: Offset = .{ .percent = 1 };

    /// Where the picture's start edge goes when it is `length` long in a box
    /// `extent` long, from the box's start edge.
    pub fn resolve(offset: Offset, extent: f32, length: f32) f32 {
        return (extent - length) * offset.percent + offset.fixed;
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

/// Moves both ends of the `length` that starts at `start` to the device pixels
/// nearest them, as a picture or a lone tile lands, but where that would leave
/// nothing.
pub fn land(start: *f32, length: *f32, scale: f32) void {
    const low = @floor(start.* * scale + 0.5) / scale;
    const high = @floor((start.* + length.*) * scale + 0.5) / scale;
    if (high <= low) return;
    start.* = low;
    length.* = high - low;
}

/// `box` with its edges where `land` moves them.
pub fn landed(box: Rect, scale: f32) Rect {
    var on_pixels = box;
    land(&on_pixels.x, &on_pixels.w, scale);
    land(&on_pixels.y, &on_pixels.h, scale);
    return on_pixels;
}

/// The position that comes to `position` for a picture of `size` in `box`,
/// where math functions resolve against the room that the picture leaves.
pub fn positionIn(fit: Fit, position: *const AnyPosition, size: Size, box: Rect) Position {
    const covered = place(fit, .top_left, size, box);
    return .{
        .x = .{ .fixed = position.x.resolve(box.w - covered.w) },
        .y = .{ .fixed = position.y.resolve(box.h - covered.h) },
    };
}

/// Where a picture goes of which only a part shows: the rectangle that the
/// whole of it covers, and the one that the part does.
pub const Viewed = struct { whole: Rect, view: Rect };

/// `place` for `view`, a rectangle of a picture of `size` in the picture's
/// own pixels, as if it were the picture: CSS's `object-view-box`. Out of
/// line, as few pictures have one.
pub noinline fn placeView(fit: Fit, position: Position, size: Size, view: Rect, box: Rect) Viewed {
    const placed = place(fit, position, .{ .w = view.w, .h = view.h }, box);
    const across = placed.w / view.w;
    const down = placed.h / view.h;
    return .{
        .whole = .{ .x = placed.x - (view.x * across), .y = placed.y - (view.y * down), .w = size.w * across, .h = size.h * down },
        .view = placed,
    };
}

const testing = std.testing;

const wide_box: Rect = .{ .x = 10, .y = 20, .w = 200, .h = 100 };

test "fill stretches the picture over the box" {
    const picture: Size = .{ .w = 50, .h = 50 };
    try testing.expectEqual(wide_box, place(.fill, .center, picture, wide_box));
    try testing.expectEqual(wide_box, place(.fill, .bottom_right, picture, wide_box));
}

test "contain keeps the proportions and fits inside, centered by default" {
    try testing.expectEqual(Rect{ .x = 60, .y = 20, .w = 100, .h = 100 }, place(.contain, .center, .{ .w = 50, .h = 50 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = 45, .w = 200, .h = 50 }, place(.contain, .center, .{ .w = 400, .h = 100 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .w = 100, .h = 100 }, place(.contain, .top_left, .{ .w = 50, .h = 50 }, wide_box));
    try testing.expectEqual(Rect{ .x = 110, .y = 20, .w = 100, .h = 100 }, place(.contain, .bottom_right, .{ .w = 50, .h = 50 }, wide_box));
}

test "cover keeps the proportions and covers the box, reaching past it" {
    try testing.expectEqual(Rect{ .x = 10, .y = -30, .w = 200, .h = 200 }, place(.cover, .center, .{ .w = 50, .h = 50 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .w = 200, .h = 200 }, place(.cover, .top_left, .{ .w = 50, .h = 50 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = -80, .w = 200, .h = 200 }, place(.cover, .bottom_right, .{ .w = 50, .h = 50 }, wide_box));
}

test "none keeps the picture's own size, and a position moves it" {
    const picture: Size = .{ .w = 300, .h = 40 };
    try testing.expectEqual(Rect{ .x = -40, .y = 50, .w = 300, .h = 40 }, place(.none, .center, picture, wide_box));
    try testing.expectEqual(Rect{ .x = -15, .y = 65, .w = 300, .h = 40 }, place(.none, .{ .x = .{ .percent = 0.25 }, .y = .{ .percent = 0.75 } }, picture, wide_box));
    try testing.expectEqual(Rect{ .x = 18, .y = 16, .w = 300, .h = 40 }, place(.none, .{ .x = .{ .fixed = 8 }, .y = .{ .fixed = -4 } }, picture, wide_box));
    try testing.expectEqual(Rect{ .x = -98, .y = 79, .w = 300, .h = 40 }, place(.none, .{ .x = .{ .percent = 1, .fixed = -8 }, .y = .{ .percent = 1, .fixed = -1 } }, picture, wide_box));
}

test "scale-down is none for a picture that fits, and contain for one that does not" {
    try testing.expectEqual(Rect{ .x = 90, .y = 50, .w = 40, .h = 40 }, place(.scale_down, .center, .{ .w = 40, .h = 40 }, wide_box));
    try testing.expectEqual(Rect{ .x = 10, .y = 57.5, .w = 200, .h = 25 }, place(.scale_down, .center, .{ .w = 800, .h = 100 }, wide_box));
    try testing.expectEqual(wide_box, place(.scale_down, .center, .{ .w = 200, .h = 100 }, wide_box));
}

test land {
    for ([_][5]f32{
        .{ 11.5, 19.5, 1, 12, 19 },
        .{ 15.25, 19.5, 2, 15.5, 19.5 },
        .{ -0.5, 1, 1, 0, 1 },
        .{ 3.6, 0.4, 1, 3.6, 0.4 },
    }) |case| {
        var start, var length = case[0..2].*;
        land(&start, &length, case[2]);
        try testing.expectEqual(case[3..5].*, .{ start, length });
    }
}

test placeView {
    // The lower right quarter of a picture, at twice its size.
    const quarter: Rect = .{ .x = 25, .y = 25, .w = 25, .h = 25 };
    try testing.expectEqual(Viewed{
        .whole = .{ .x = 60 - 50, .y = 20 - 50, .w = 100, .h = 100 },
        .view = .{ .x = 60, .y = 20, .w = 50, .h = 50 },
    }, placeView(.contain, .{ .y = .start }, .{ .w = 50, .h = 50 }, quarter, .{ .x = 10, .y = 20, .w = 150, .h = 50 }));
}

test "a picture or a box with no area covers nothing" {
    try testing.expectEqual(Rect{ .x = 10, .y = 20 }, place(.cover, .center, .{ .w = 0, .h = 10 }, wide_box));
    try testing.expectEqual(Rect{ .x = 3, .y = 4 }, place(.contain, .center, .{ .w = 10, .h = 10 }, .{ .x = 3, .y = 4, .w = 0, .h = 9 }));
    try testing.expectEqual(Rect{}, place(.fill, .center, .{ .w = std.math.nan(f32), .h = 10 }, .{}));
}
