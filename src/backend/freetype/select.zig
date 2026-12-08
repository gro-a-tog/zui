//! Chooses among the faces of one family, as css-fonts-4 §5.2 matches a
//! request's width, then its style, then its weight: the faces a sheet's
//! `@font-face` rules offer, and those of the fonts an app hands over.
//! Fontconfig chooses among installed faces itself.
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
    italic: bool = false,
    stretch: [2]f32 = .{ 100, 100 },
};

/// What a text asks for.
pub const Request = struct {
    weight: f32 = 400,
    italic: bool = false,
    stretch: f32 = 100,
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

/// Whether `a` serves `request` better than `b`.
fn isBetter(request: Request, a: Face, b: Face) bool {
    const width_a = widthRank(request.stretch, a.stretch);
    const width_b = widthRank(request.stretch, b.stretch);
    if (width_a != width_b) return width_a < width_b;
    const style_a = styleRank(request.italic, a.italic);
    const style_b = styleRank(request.italic, b.italic);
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

/// The order of styles §5.2 tries: an italic request takes an italic face
/// first, and a normal one a normal face. An oblique request goes as an
/// italic one, as no face here says it is oblique.
fn styleRank(wanted: bool, italic: bool) u8 {
    return if (wanted == italic) 0 else 1;
}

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
        .{ .weight = .{ 400, 400 }, .italic = true },
    };
    // An exact weight wins, and the style comes before the weight.
    try std.testing.expectEqual(1, best(&statics, .{ .weight = 400 }));
    try std.testing.expectEqual(4, best(&statics, .{ .weight = 700, .italic = true }));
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
