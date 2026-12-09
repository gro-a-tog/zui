//! The flow-relative properties of CSS Logical Properties Level 1
//! (css-logical-1) in the horizontal writing mode, the one zui lays out:
//! the physical property each names, and which of them follow `direction`.
//!
//! A block side is physical here, since block-start is always the top. An
//! inline side is the left under `ltr` and the right under `rtl`, and so is
//! the inline half of each corner (§box, §border-radius-properties).
//!
//! A class reads a flow-relative property as the physical property it names
//! under `ltr`. A class compiled at build time has no element, so it keeps
//! that reading. The run-time cascade marks each application of a
//! declaration whose sides follow the direction (`Rules.Application.flow`)
//! and offers it to the mirrored property where the element's direction is
//! `rtl` (`Style.mirrored`). The `inline-start` and `inline-end` of `float`
//! and `clear` follow the direction of the containing block, which is the
//! one the element inherits (§float-clear).
//!
//! Modelled on std/zig/tokenizer.zig's `Token.keywords`, a
//! `std.StaticStringMap` of the words a grammar names.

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
});

/// A flow-relative shorthand of both sides of one axis: the physical
/// properties of its start and its end under `ltr`, and whether it takes
/// one value for both, as `border-inline` does, or a value for each, as
/// `border-inline-width` does, the second one being the first where it is
/// left out.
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
};

const pairs = std.StaticStringMap(Pair).initComptime(pair_list);

/// Whether the sides that the property `name` sets swap under `rtl`: an
/// inline side, both inline sides, or a corner. A property of the block
/// axis alone, and a logical size, names the same sides in either
/// direction.
pub fn isMirrored(name: []const u8) bool {
    return mirrored.has(name);
}

const mirrored = std.StaticStringMap(void).initComptime(.{
    .{"margin-inline"},             .{"margin-inline-start"},       .{"margin-inline-end"},
    .{"padding-inline"},            .{"padding-inline-start"},      .{"padding-inline-end"},
    .{"inset-inline"},              .{"inset-inline-start"},        .{"inset-inline-end"},
    .{"border-inline"},             .{"border-inline-start"},       .{"border-inline-end"},
    .{"border-inline-width"},       .{"border-inline-start-width"}, .{"border-inline-end-width"},
    .{"border-inline-style"},       .{"border-inline-start-style"}, .{"border-inline-end-style"},
    .{"border-inline-color"},       .{"border-inline-start-color"}, .{"border-inline-end-color"},
    .{"border-start-start-radius"}, .{"border-start-end-radius"},   .{"border-end-start-radius"},
    .{"border-end-end-radius"},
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
