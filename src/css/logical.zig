//! The flow-relative properties of css-logical-1 in the horizontal writing
//! mode, the only one zui lays out: the physical property each names. A
//! block side is always physical, and an inline side is the left under
//! `ltr` and the right under `rtl`, which classes and the cascade mirror
//! for an `rtl` element (`Compiled.classIn`, `Style.mirrored`).

const std = @import("std");

/// The physical property that the flow-relative property `name` names
/// under `ltr`, for one whose values read as that property's do, or null.
pub fn physicalOf(name: []const u8) ?[]const u8 {
    return physical.get(name);
}

const physical = std.StaticStringMap([]const u8).initComptime(.{
    .{ "inline-size", "width" },
    .{ "block-size", "height" },
    .{ "min-inline-size", "min-width" },
    .{ "min-block-size", "min-height" },
    .{ "max-inline-size", "max-width" },
    .{ "max-block-size", "max-height" },
    .{ "contain-intrinsic-inline-size", "contain-intrinsic-width" },
    .{ "contain-intrinsic-block-size", "contain-intrinsic-height" },
    .{ "border-block-start", "border-top" },
    .{ "border-block-end", "border-bottom" },
    .{ "border-inline-start", "border-left" },
    .{ "border-inline-end", "border-right" },
    .{ "border-block-start-width", "border-top-width" },
    .{ "border-block-end-width", "border-bottom-width" },
    .{ "border-inline-start-width", "border-left-width" },
    .{ "border-inline-end-width", "border-right-width" },
    .{ "border-block-start-style", "border-top-style" },
    .{ "border-block-end-style", "border-bottom-style" },
    .{ "border-inline-start-style", "border-left-style" },
    .{ "border-inline-end-style", "border-right-style" },
    .{ "border-block-start-color", "border-top-color" },
    .{ "border-block-end-color", "border-bottom-color" },
    .{ "border-inline-start-color", "border-left-color" },
    .{ "border-inline-end-color", "border-right-color" },
    .{ "border-start-start-radius", "border-top-left-radius" },
    .{ "border-start-end-radius", "border-top-right-radius" },
    .{ "border-end-start-radius", "border-bottom-left-radius" },
    .{ "border-end-end-radius", "border-bottom-right-radius" },
    .{ "border-block-start-radius", "border-top-radius" },
    .{ "border-block-end-radius", "border-bottom-radius" },
    .{ "border-inline-start-radius", "border-left-radius" },
    .{ "border-inline-end-radius", "border-right-radius" },
    .{ "corner-start-start", "corner-top-left" },
    .{ "corner-start-end", "corner-top-right" },
    .{ "corner-end-start", "corner-bottom-left" },
    .{ "corner-end-end", "corner-bottom-right" },
    .{ "corner-block-start", "corner-top" },
    .{ "corner-block-end", "corner-bottom" },
    .{ "corner-inline-start", "corner-left" },
    .{ "corner-inline-end", "corner-right" },
    .{ "corner-start-start-shape", "corner-top-left-shape" },
    .{ "corner-start-end-shape", "corner-top-right-shape" },
    .{ "corner-end-start-shape", "corner-bottom-left-shape" },
    .{ "corner-end-end-shape", "corner-bottom-right-shape" },
    .{ "corner-block-start-shape", "corner-top-shape" },
    .{ "corner-block-end-shape", "corner-bottom-shape" },
    .{ "corner-inline-start-shape", "corner-left-shape" },
    .{ "corner-inline-end-shape", "corner-right-shape" },
    .{ "overflow-clip-margin-block-start", "overflow-clip-margin-top" },
    .{ "overflow-clip-margin-block-end", "overflow-clip-margin-bottom" },
    .{ "overflow-clip-margin-inline-start", "overflow-clip-margin-left" },
    .{ "overflow-clip-margin-inline-end", "overflow-clip-margin-right" },
});

/// A flow-relative shorthand of both sides of one axis: the physical
/// properties of its start and end under `ltr`, and whether it takes one
/// value for both (`border-inline`) or one for each (`border-inline-width`,
/// whose second value defaults to the first).
pub const Pair = struct {
    start: []const u8,
    end: []const u8,
    is_one_value: bool = false,
};

/// The pair that `name` names, or null for any other property.
pub fn pairOf(name: []const u8) ?Pair {
    return pairs.get(name);
}

/// Each pair by its name.
pub const pair_list = [_]struct { []const u8, Pair }{
    .{ "border-block", .{ .start = "border-top", .end = "border-bottom", .is_one_value = true } },
    .{ "border-inline", .{ .start = "border-left", .end = "border-right", .is_one_value = true } },
    .{ "border-block-width", .{ .start = "border-top-width", .end = "border-bottom-width" } },
    .{ "border-inline-width", .{ .start = "border-left-width", .end = "border-right-width" } },
    .{ "border-block-style", .{ .start = "border-top-style", .end = "border-bottom-style" } },
    .{ "border-inline-style", .{ .start = "border-left-style", .end = "border-right-style" } },
    .{ "border-block-color", .{ .start = "border-top-color", .end = "border-bottom-color" } },
    .{ "border-inline-color", .{ .start = "border-left-color", .end = "border-right-color" } },
    .{ "overflow-clip-margin-block", .{ .start = "overflow-clip-margin-top", .end = "overflow-clip-margin-bottom", .is_one_value = true } },
    .{ "overflow-clip-margin-inline", .{ .start = "overflow-clip-margin-left", .end = "overflow-clip-margin-right", .is_one_value = true } },
};

const pairs = std.StaticStringMap(Pair).initComptime(pair_list);

/// Whether the sides that the property `name` sets swap under `rtl`: an
/// inline side, both inline sides, or a corner.
pub fn isMirrored(name: []const u8) bool {
    return mirrored.has(name);
}

const mirrored = std.StaticStringMap(void).initComptime(.{
    .{"margin-inline"},               .{"margin-inline-start"},               .{"margin-inline-end"},
    .{"padding-inline"},              .{"padding-inline-start"},              .{"padding-inline-end"},
    .{"inset-inline"},                .{"inset-inline-start"},                .{"inset-inline-end"},
    .{"border-inline"},               .{"border-inline-start"},               .{"border-inline-end"},
    .{"border-inline-width"},         .{"border-inline-start-width"},         .{"border-inline-end-width"},
    .{"border-inline-style"},         .{"border-inline-start-style"},         .{"border-inline-end-style"},
    .{"border-inline-color"},         .{"border-inline-start-color"},         .{"border-inline-end-color"},
    .{"border-start-start-radius"},   .{"border-start-end-radius"},           .{"border-end-start-radius"},
    .{"border-end-end-radius"},       .{"corner-start-start-shape"},          .{"corner-start-end-shape"},
    .{"corner-end-start-shape"},      .{"corner-end-end-shape"},              .{"corner-block-start-shape"},
    .{"corner-block-end-shape"},      .{"corner-inline-start-shape"},         .{"corner-inline-end-shape"},
    .{"overflow-clip-margin-inline"}, .{"overflow-clip-margin-inline-start"}, .{"overflow-clip-margin-inline-end"},
    .{"border-block-start-radius"},   .{"border-block-end-radius"},           .{"border-inline-start-radius"},
    .{"border-inline-end-radius"},    .{"corner-start-start"},                .{"corner-start-end"},
    .{"corner-end-start"},            .{"corner-end-end"},                    .{"corner-block-start"},
    .{"corner-block-end"},            .{"corner-inline-start"},               .{"corner-inline-end"},
});

/// The flow-relative property that names, under `rtl`, the other inline
/// side or corner half from `name`, or null for a property of both inline
/// sides and for any other property.
pub fn otherSide(name: []const u8) ?[]const u8 {
    return other_sides.get(name);
}

const other_sides = std.StaticStringMap([]const u8).initComptime(list: {
    const sides = [_][2][]const u8{
        .{ "margin-inline-start", "margin-inline-end" },
        .{ "padding-inline-start", "padding-inline-end" },
        .{ "inset-inline-start", "inset-inline-end" },
        .{ "border-inline-start", "border-inline-end" },
        .{ "border-inline-start-width", "border-inline-end-width" },
        .{ "border-inline-start-style", "border-inline-end-style" },
        .{ "border-inline-start-color", "border-inline-end-color" },
        .{ "border-start-start-radius", "border-start-end-radius" },
        .{ "border-end-start-radius", "border-end-end-radius" },
        .{ "border-inline-start-radius", "border-inline-end-radius" },
        .{ "corner-start-start", "corner-start-end" },
        .{ "corner-end-start", "corner-end-end" },
        .{ "corner-inline-start", "corner-inline-end" },
        .{ "corner-start-start-shape", "corner-start-end-shape" },
        .{ "corner-end-start-shape", "corner-end-end-shape" },
        .{ "corner-inline-start-shape", "corner-inline-end-shape" },
        .{ "overflow-clip-margin-inline-start", "overflow-clip-margin-inline-end" },
    };
    var entries: [2 * sides.len]struct { []const u8, []const u8 } = undefined;
    for (sides, 0..) |pair, i| {
        entries[2 * i] = .{ pair[0], pair[1] };
        entries[2 * i + 1] = .{ pair[1], pair[0] };
    }
    break :list entries;
});

/// Whether `name` is `float` or `clear`, whose `inline-start` and
/// `inline-end` name a side of the containing block.
pub fn isFloatSide(name: []const u8) bool {
    return std.mem.eql(u8, name, "float") or std.mem.eql(u8, name, "clear");
}

/// Whether `word`, a value of `float` or `clear`, names an inline side,
/// which a class reads as the side it is under `ltr`.
pub fn isInlineSide(word: []const u8) bool {
    return std.ascii.eqlIgnoreCase(word, "inline-start") or std.ascii.eqlIgnoreCase(word, "inline-end");
}

test physicalOf {
    try std.testing.expectEqualStrings("border-left", physicalOf("border-inline-start").?);
    try std.testing.expectEqualStrings("border-top-right-radius", physicalOf("border-start-end-radius").?);
    try std.testing.expectEqualStrings("height", physicalOf("block-size").?);
    try std.testing.expectEqual(null, physicalOf("margin-inline-start"));
}

test otherSide {
    try std.testing.expectEqualStrings("margin-inline-end", otherSide("margin-inline-start").?);
    try std.testing.expectEqualStrings("border-end-start-radius", otherSide("border-end-end-radius").?);
    try std.testing.expectEqual(null, otherSide("margin-inline"));
    for (mirrored.keys()) |name| {
        if (otherSide(name)) |other| try std.testing.expectEqualStrings(name, otherSide(other).?);
    }
}

test isMirrored {
    try std.testing.expect(isMirrored("margin-inline-start"));
    try std.testing.expect(isMirrored("border-end-start-radius"));
    try std.testing.expect(!isMirrored("margin-block-start"));
    try std.testing.expect(!isMirrored("inline-size"));
    try std.testing.expect(!isMirrored("margin-left"));
}

test "every mirrored property names a side or a corner that a class maps" {
    for (mirrored.keys()) |name| {
        const known = physicalOf(name) != null or pairOf(name) != null or std.mem.startsWith(u8, name, "margin-") or
            std.mem.startsWith(u8, name, "padding-") or std.mem.startsWith(u8, name, "inset-");
        try std.testing.expect(known);
    }
}
