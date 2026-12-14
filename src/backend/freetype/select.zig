//! Chooses among the faces of one family, as css-fonts-4 §5.2 matches a
//! request's width, then its style, then its weight: the faces a sheet's
//! `@font-face` rules offer, those of the fonts an app hands over, and the
//! installed faces of a family, in the order Fontconfig sorted them. An
//! italic face and an oblique one are two styles, as the section tells
//! them apart.
//!
//! Each property narrows the faces to those nearest the request, in the
//! order the section gives for it, before the next property looks. A face
//! serves a range, so a face whose range holds what is asked for is
//! nearest. Modelled on `std.sort.argMin` in std/sort.zig: the index of
//! the best of a slice, by a comparison of two.

const std = @import("std");

/// What one face serves, as its rule's descriptors or its font say.
pub const Face = struct {
    weight: [2]f32 = .{ 400, 400 },
    style: Style = .normal,
    stretch: [2]f32 = .{ 100, 100 },
};

/// The style a face serves, as css-fonts-4 §5.2 tells the styles apart:
/// italic, or oblique at a range of angles in degrees, from the lesser to
/// the greater, where an upright face is oblique at 0deg alone.
pub const Style = union(enum) {
    italic,
    oblique: [2]f32,

    pub const normal: Style = .{ .oblique = .{ 0, 0 } };

    /// Whether a face of this style slants at all, so that a request for a
    /// slant needs none made up for it.
    pub fn isSlanted(style: Style) bool {
        return switch (style) {
            .italic => true,
            .oblique => |range| range[0] != 0 or range[1] != 0,
        };
    }
};

/// What a text asks for.
pub const Request = struct {
    weight: f32 = 400,
    style: Request.Style = .normal,
    stretch: f32 = 100,

    /// A `font-style` (css-fonts-4 §2.3): upright, italic, or oblique at
    /// an angle in degrees.
    pub const Style = union(enum) {
        normal,
        italic,
        oblique: f32,
    };
};

/// The index of the face of `faces` that §5.2 chooses for `request`, or
/// null when there is none. Of faces that tie, the first wins.
pub fn best(faces: []const Face, request: Request) ?usize {
    if (faces.len == 0) return null;
    var chosen: usize = 0;
    for (faces[1..], 1..) |face, index| {
        if (isBetter(request, face, faces[chosen])) chosen = index;
    }
    return chosen;
}

/// Whether two faces serve the same weights, style and widths. The rules
/// of one family that do, and whose `unicode-range`s differ, are one
/// composite face to §5.2, which then takes each character from the last
/// declared of them that has it.
pub fn isSame(a: Face, b: Face) bool {
    return std.meta.eql(a, b);
}

/// Whether `a` serves `request` better than `b`.
fn isBetter(request: Request, a: Face, b: Face) bool {
    const width_a = widthRank(request.stretch, a.stretch);
    const width_b = widthRank(request.stretch, b.stretch);
    if (width_a != width_b) return width_a < width_b;
    const style_a = styleRank(request.style, a.style);
    const style_b = styleRank(request.style, b.style);
    if (style_a != style_b) return style_a < style_b;
    return weightRank(request.weight, a.weight) < weightRank(request.weight, b.weight);
}

/// How far down the order of §5.2 a face of width `range` comes for a
/// request of `wanted` percent, as one number where less is nearer: the
/// widths in the direction the section tries first, then the others,
/// each by distance.
fn widthRank(wanted: f32, range: [2]f32) f32 {
    if (range[0] <= wanted and wanted <= range[1]) return 0;
    const narrower = range[1] < wanted;
    const distance = if (narrower) wanted - range[1] else range[0] - wanted;
    // At or below normal, narrower widths come first, and above it wider.
    const is_first = if (wanted <= 100) narrower else !narrower;
    return if (is_first) distance else 1000 + distance;
}

/// How far down the order of styles §5.2 tries for `wanted` a face of
/// `style` comes, as one number where less is nearer. Each step of the
/// section is a thousand, and within a step the angles go by distance.
///
/// An italic request takes italic faces, then oblique ones of positive
/// angles, those of 11deg and over first, then upright and backward
/// faces. An oblique request takes the faces whose range holds its angle,
/// the other positive angles in the order its size gives, italic faces,
/// and last upright and backward ones; a negative angle goes the same way
/// with every angle negated, which puts italic faces after the upright
/// ones. An upright request takes upright faces and forward obliques,
/// then italic faces, then backward obliques.
fn styleRank(wanted: Request.Style, style: Style) f32 {
    switch (wanted) {
        .normal => return switch (style) {
            .italic => 1000,
            .oblique => |range| if (range[1] >= 0) @max(range[0], 0) else 2000 - range[1],
        },
        .italic => return switch (style) {
            .italic => 0,
            .oblique => |range| if (range[1] <= 0)
                3000 - range[1]
            else if (range[1] >= italic_threshold)
                1000 + (@max(range[0], italic_threshold) - italic_threshold)
            else
                2000 + (italic_threshold - range[1]),
        },
        .oblique => |angle| {
            const sign: f32 = if (angle < 0) -1 else 1;
            const asked = angle * sign;
            const range = switch (style) {
                .italic => return if (sign > 0) 3000 else 5000,
                .oblique => |range| range,
            };
            const low = @min(range[0] * sign, range[1] * sign);
            const high = @max(range[0] * sign, range[1] * sign);
            if (low <= asked and asked <= high) return 0;
            if (high <= 0) return 4000 - high;
            const is_above = low > asked;
            const distance = if (is_above) low - asked else asked - high;
            // From 11deg the angles above come first, and under it those
            // below, down to 0.
            const is_first = if (asked >= italic_threshold) is_above else !is_above;
            return (if (is_first) @as(f32, 1000) else 2000) + distance;
        },
    }
}

/// The angle in degrees from which §5.2 tries steeper obliques first, and
/// which an italic request tries first among obliques.
const italic_threshold = 11;

/// The order of weights §5.2 tries for a request of `wanted`: from 400 to
/// 500, the weights above it up to 500, then those below it, then those
/// above 500; below 400, the lighter weights then the heavier; above 500,
/// the heavier then the lighter. Each step by distance.
fn weightRank(wanted: f32, range: [2]f32) f32 {
    if (range[0] <= wanted and wanted <= range[1]) return 0;
    const is_lighter = range[1] < wanted;
    const distance = if (is_lighter) wanted - range[1] else range[0] - wanted;
    if (wanted >= 400 and wanted <= 500) {
        if (!is_lighter and range[0] <= 500) return distance;
        if (is_lighter) return 1000 + distance;
        return 2000 + distance;
    }
    const is_first = if (wanted < 400) is_lighter else !is_lighter;
    return if (is_first) distance else 1000 + distance;
}

test best {
    const statics = [_]Face{
        .{ .weight = .{ 300, 300 } },
        .{ .weight = .{ 400, 400 } },
        .{ .weight = .{ 600, 600 } },
        .{ .weight = .{ 700, 700 } },
        .{ .weight = .{ 400, 400 }, .style = .italic },
    };
    // An exact weight wins, and the style comes before the weight.
    try std.testing.expectEqual(1, best(&statics, .{ .weight = 400 }));
    try std.testing.expectEqual(4, best(&statics, .{ .weight = 700, .style = .italic }));
    // 450 looks up to 500 first, finds none, and then down: 400.
    try std.testing.expectEqual(1, best(&statics, .{ .weight = 450 }));
    // Below 400 lighter weights come first: 350 takes 300.
    try std.testing.expectEqual(0, best(&statics, .{ .weight = 350 }));
    // Above 500 heavier weights come first: 550 takes 600, 650 takes 700.
    try std.testing.expectEqual(2, best(&statics, .{ .weight = 550 }));
    try std.testing.expectEqual(3, best(&statics, .{ .weight = 650 }));
    // 900 has nothing heavier, so it takes the heaviest.
    try std.testing.expectEqual(3, best(&statics, .{ .weight = 900 }));
    // A range holds every weight in it.
    const variable = [_]Face{ .{ .weight = .{ 400, 400 } }, .{ .weight = .{ 100, 900 } } };
    try std.testing.expectEqual(1, best(&variable, .{ .weight = 250 }));
    try std.testing.expectEqual(0, best(&variable, .{ .weight = 400 }));
    try std.testing.expectEqual(null, best(&.{}, .{}));
}

test isSame {
    const regular: Face = .{};
    try std.testing.expect(isSame(regular, .{}));
    try std.testing.expect(isSame(.{ .style = .italic, .weight = .{ 100, 900 } }, .{ .style = .italic, .weight = .{ 100, 900 } }));
    try std.testing.expect(!isSame(regular, .{ .stretch = .{ 200, 200 } }));
    try std.testing.expect(!isSame(regular, .{ .weight = .{ 400, 700 } }));
    try std.testing.expect(!isSame(regular, .{ .style = .italic }));
    try std.testing.expect(!isSame(.{ .style = .{ .oblique = .{ 10, 14 } } }, .{ .style = .{ .oblique = .{ 10, 16 } } }));
}

test "the width comes first, and below normal the narrower widths" {
    const faces = [_]Face{
        .{ .stretch = .{ 100, 100 } },
        .{ .stretch = .{ 75, 75 }, .weight = .{ 700, 700 } },
        .{ .stretch = .{ 125, 125 } },
    };
    try std.testing.expectEqual(1, best(&faces, .{ .stretch = 87 }));
    try std.testing.expectEqual(2, best(&faces, .{ .stretch = 113 }));
    try std.testing.expectEqual(0, best(&faces, .{ .stretch = 100, .weight = 700 }));
}

test "an oblique request takes an oblique face first, and an italic one only after" {
    const family = [_]Face{
        .{ .style = .italic },
        .{ .style = .{ .oblique = .{ 10, 16 } } },
        .{},
    };
    // The italic face comes first, so a tie would take it.
    try std.testing.expectEqual(1, best(&family, .{ .style = .{ .oblique = 12 } }));
    try std.testing.expectEqual(1, best(&family, .{ .style = .{ .oblique = 14 } }));
    // Past the oblique range, its nearest angle still comes before italic.
    try std.testing.expectEqual(1, best(&family, .{ .style = .{ .oblique = 30 } }));
    try std.testing.expectEqual(0, best(&family, .{ .style = .italic }));
    try std.testing.expectEqual(2, best(&family, .{}));
    // A backward angle takes the upright face before either slant.
    try std.testing.expectEqual(2, best(&family, .{ .style = .{ .oblique = -12 } }));
    // With no oblique face an oblique request takes the italic one, and
    // with no italic face an italic request takes an oblique one.
    const italic_only = [_]Face{ .{}, .{ .style = .italic } };
    try std.testing.expectEqual(1, best(&italic_only, .{ .style = .{ .oblique = 20 } }));
    const oblique_only = [_]Face{ .{}, .{ .style = .{ .oblique = .{ 10, 16 } } } };
    try std.testing.expectEqual(1, best(&oblique_only, .{ .style = .italic }));
}

test "under 11deg an oblique request tries the lesser angles first" {
    const family = [_]Face{
        .{ .style = .{ .oblique = .{ 8, 8 } } },
        .{ .style = .{ .oblique = .{ 3, 3 } } },
        .{ .style = .{ .oblique = .{ 20, 20 } } },
    };
    try std.testing.expectEqual(1, best(&family, .{ .style = .{ .oblique = 5 } }));
    try std.testing.expectEqual(2, best(&family, .{ .style = .{ .oblique = 12 } }));
    // An italic request takes the angles from 11deg up first.
    try std.testing.expectEqual(2, best(&family, .{ .style = .italic }));
}
