//! The flow-relative properties of css-logical-1: the physical property each
//! names in the horizontal writing mode under `ltr`, and the side it names
//! in any other `Flow`, which classes and the cascade turn it to for an
//! element that has one (`Compiled.classIn`, `Style.flowed`).

const std = @import("std");
const WritingMode = @import("../style/writing_mode.zig").WritingMode;

/// Which way the lines and the blocks of an element run: its `writing-mode`
/// and its `direction`.
pub const Flow = bitpack struct(u8) {
    mode: WritingMode = .horizontal_tb,
    is_rtl: bool = false,
    _: u4 = 0,

    /// The initial flow, in which a flow-relative side is the physical one
    /// that `physicalOf` gives.
    pub const initial: Flow = .{};

    /// A flow in which each axis of the screen starts at its far side.
    pub const far: Flow = .{ .mode = .vertical_rl, .is_rtl = true };

    /// The side on screen that `side` names in `flow`, where the top is the
    /// block's start and the left the start of its lines
    /// (css-writing-modes-4 §6.4).
    pub fn sideOf(flow: Flow, side: Side) Side {
        const line_side: Side = if (!flow.is_rtl) side else switch (side) {
            .left => .right,
            .right => .left,
            .top, .bottom => side,
        };
        return switch (flow.mode) {
            .horizontal_tb => line_side,
            .vertical_rl, .sideways_rl => switch (line_side) {
                .top => .right,
                .right => .bottom,
                .bottom => .left,
                .left => .top,
            },
            .vertical_lr => switch (line_side) {
                .top => .left,
                .right => .bottom,
                .bottom => .right,
                .left => .top,
            },
            .sideways_lr => switch (line_side) {
                .top => .left,
                .right => .top,
                .bottom => .right,
                .left => .bottom,
            },
        };
    }

    /// Whether `axis` of the screen starts at its far side, the right or the
    /// bottom, which `x-start` and `y-start` then name (css-values-5
    /// §position).
    pub fn startsFar(flow: Flow, axis: ScreenAxis) bool {
        const is_block = flow.mode.isVertical() == (axis == .x);
        return !isStart(flow.sideOf(if (is_block) .top else .left));
    }
};

/// An axis of the screen, which every flow has.
pub const ScreenAxis = enum { x, y };

/// A side of a box.
pub const Side = enum(u2) { top, right, bottom, left };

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

/// What of an element's flow says which side, corner or axis a flow-relative
/// property names.
pub const Follows = enum {
    /// Its direction and its writing mode, for an inline side or a corner.
    direction,
    /// Its writing mode alone, for a block side or a size.
    mode,
};

/// What the property `name` follows, or null for one that names the same
/// sides in every flow.
pub fn followsOf(name: []const u8) ?Follows {
    return follows.get(name);
}

const follows = std.StaticStringMap(Follows).initComptime(list: {
    @setEvalBranchQuota(100_000);
    const inline_sides = [_][]const u8{
        "margin-inline",               "margin-inline-start",               "margin-inline-end",
        "padding-inline",              "padding-inline-start",              "padding-inline-end",
        "inset-inline",                "inset-inline-start",                "inset-inline-end",
        "scroll-margin-inline",        "scroll-margin-inline-start",        "scroll-margin-inline-end",
        "scroll-padding-inline",       "scroll-padding-inline-start",       "scroll-padding-inline-end",
        "border-inline",               "border-inline-start",               "border-inline-end",
        "border-inline-width",         "border-inline-start-width",         "border-inline-end-width",
        "border-inline-style",         "border-inline-start-style",         "border-inline-end-style",
        "border-inline-color",         "border-inline-start-color",         "border-inline-end-color",
        "border-start-start-radius",   "border-start-end-radius",           "border-end-start-radius",
        "border-end-end-radius",       "corner-start-start-shape",          "corner-start-end-shape",
        "corner-end-start-shape",      "corner-end-end-shape",              "corner-block-start-shape",
        "corner-block-end-shape",      "corner-inline-start-shape",         "corner-inline-end-shape",
        "overflow-clip-margin-inline", "overflow-clip-margin-inline-start", "overflow-clip-margin-inline-end",
        "border-block-start-radius",   "border-block-end-radius",           "border-inline-start-radius",
        "border-inline-end-radius",    "corner-start-start",                "corner-start-end",
        "corner-end-start",            "corner-end-end",                    "corner-block-start",
        "corner-block-end",            "corner-inline-start",               "corner-inline-end",
    };
    const block_sides = [_][]const u8{
        "margin-block",                  "margin-block-start",               "margin-block-end",
        "padding-block",                 "padding-block-start",              "padding-block-end",
        "inset-block",                   "inset-block-start",                "inset-block-end",
        "scroll-margin-block",           "scroll-margin-block-start",        "scroll-margin-block-end",
        "scroll-padding-block",          "scroll-padding-block-start",       "scroll-padding-block-end",
        "border-block",                  "border-block-start",               "border-block-end",
        "border-block-width",            "border-block-start-width",         "border-block-end-width",
        "border-block-style",            "border-block-start-style",         "border-block-end-style",
        "border-block-color",            "border-block-start-color",         "border-block-end-color",
        "overflow-clip-margin-block",    "overflow-clip-margin-block-start", "overflow-clip-margin-block-end",
        "inline-size",                   "min-inline-size",                  "max-inline-size",
        "block-size",                    "min-block-size",                   "max-block-size",
        "contain-intrinsic-inline-size", "contain-intrinsic-block-size",     "overscroll-behavior-inline",
        "overscroll-behavior-block",
    };
    var entries: [inline_sides.len + block_sides.len]struct { []const u8, Follows } = undefined;
    for (inline_sides, 0..) |name, i| entries[i] = .{ name, .direction };
    for (block_sides, inline_sides.len..) |name, i| entries[i] = .{ name, .mode };
    break :list entries;
});

/// A flow-relative property as the initial flow names what another names in
/// its own.
pub const Turned = struct {
    property: []const u8,
    /// Whether the two values it takes go the other way round.
    is_reversed: bool = false,
};

/// What the flow-relative property `name` of an element that has `flow`
/// names, as `physicalOf` and `pairOf` read it. Any other property is itself.
pub fn turned(name: []const u8, flow: Flow) Turned {
    const follows_of = followsOf(name) orelse return .{ .property = name };
    if (flow == Flow.initial or (follows_of == .mode and !flow.mode.isVertical())) return .{ .property = name };
    const named: Named = .of(name);
    const block_start = flow.sideOf(.top);
    const line_start = flow.sideOf(.left);
    return switch (named.place) {
        .size => |axis| .{ .property = named.with(.{ .size = axis.other() }) },
        .both => |axis| {
            const start = if (axis == .block) block_start else line_start;
            return .{ .property = named.with(.{ .both = .of(start) }), .is_reversed = !isStart(start) };
        },
        .side => |side| .{
            .property = named.with(.{ .side = flow.sideOf(side) }),
            // Two corners go along the side, from the start of the other axis.
            .is_reversed = !isStart(if (Axis.of(side) == .block) line_start else block_start) and
                (std.mem.findPos(u8, name, 0, "radius") != null or std.mem.startsWith(u8, name, "corner-")),
        },
        .corner => |corner| {
            const block_side = flow.sideOf(corner[0]);
            const line_side = flow.sideOf(corner[1]);
            const is_turned = Axis.of(block_side) == .line;
            return .{ .property = named.with(.{ .corner = if (is_turned) .{ line_side, block_side } else .{ block_side, line_side } }) };
        },
    };
}

/// Whether `side` is where its axis starts in the initial flow.
fn isStart(side: Side) bool {
    return side == .top or side == .left;
}

const Axis = enum {
    block,
    line,

    fn of(side: Side) Axis {
        return if (side == .top or side == .bottom) .block else .line;
    }

    fn other(axis: Axis) Axis {
        return if (axis == .block) .line else .block;
    }
};

/// A flow-relative property's name, apart from the place it names.
const Named = struct {
    before: []const u8,
    place: Place,
    after: []const u8,

    const Place = union(enum) {
        side: Side,
        /// Both sides of an axis.
        both: Axis,
        /// The side of the block and the side of the line that meet there.
        corner: [2]Side,
        size: Axis,

        fn eql(a: Place, b: Place) bool {
            return std.meta.eql(a, b);
        }
    };

    fn of(name: []const u8) Named {
        for ([_]struct { []const u8, [2]Side }{
            .{ "start-start", .{ .top, .left } },  .{ "start-end", .{ .top, .right } },
            .{ "end-start", .{ .bottom, .left } }, .{ "end-end", .{ .bottom, .right } },
        }) |corner| {
            const at = std.mem.findPos(u8, name, 0, corner[0]) orelse continue;
            return .{ .before = name[0..at], .place = .{ .corner = corner[1] }, .after = name[at + corner[0].len ..] };
        }
        const is_block = std.mem.findPos(u8, name, 0, "block") != null;
        const word = if (is_block) "block" else "inline";
        const at = std.mem.findPos(u8, name, 0, word).?;
        const rest = name[at + word.len ..];
        const axis: Axis = if (is_block) .block else .line;
        if (std.mem.startsWith(u8, rest, "-start")) return .{ .before = name[0..at], .place = .{ .side = if (is_block) .top else .left }, .after = rest["-start".len..] };
        if (std.mem.startsWith(u8, rest, "-end")) return .{ .before = name[0..at], .place = .{ .side = if (is_block) .bottom else .right }, .after = rest["-end".len..] };
        const is_size = std.mem.startsWith(u8, rest, "-size") or std.mem.startsWith(u8, name, "overscroll-");
        return .{ .before = name[0..at], .place = if (is_size) .{ .size = axis } else .{ .both = axis }, .after = rest };
    }

    /// The property that names `place` where `named` names its own.
    fn with(named: Named, place: Place) []const u8 {
        for (follows.keys()) |name| {
            const candidate: Named = .of(name);
            if (candidate.place.eql(place) and std.mem.eql(u8, candidate.before, named.before) and std.mem.eql(u8, candidate.after, named.after)) return name;
        }
        unreachable;
    }
};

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

test "Flow.startsFar" {
    const cases = [_]struct { WritingMode, bool, bool, bool }{
        .{ .horizontal_tb, false, false, false }, .{ .horizontal_tb, true, true, false },
        .{ .vertical_rl, false, true, false },    .{ .vertical_rl, true, true, true },
        .{ .vertical_lr, false, false, false },   .{ .vertical_lr, true, false, true },
        .{ .sideways_lr, false, false, true },    .{ .sideways_lr, true, false, false },
    };
    for (cases) |case| {
        const mode, const is_rtl, const is_x_far, const is_y_far = case;
        const flow: Flow = .{ .mode = mode, .is_rtl = is_rtl };
        try std.testing.expectEqual(is_x_far, flow.startsFar(.x));
        try std.testing.expectEqual(is_y_far, flow.startsFar(.y));
    }
    try std.testing.expect(Flow.far.startsFar(.x) and Flow.far.startsFar(.y));
}

test physicalOf {
    try std.testing.expectEqualStrings("border-left", physicalOf("border-inline-start").?);
    try std.testing.expectEqualStrings("border-top-right-radius", physicalOf("border-start-end-radius").?);
    try std.testing.expectEqualStrings("height", physicalOf("block-size").?);
    try std.testing.expectEqual(null, physicalOf("margin-inline-start"));
}

test turned {
    const rl: Flow = .{ .mode = .vertical_rl };
    try std.testing.expectEqualStrings("margin-block-start", turned("margin-inline-start", rl).property);
    try std.testing.expectEqualStrings("margin-inline-end", turned("margin-block-start", rl).property);
    try std.testing.expectEqualStrings("margin-inline-end", turned("margin-inline-start", .{ .is_rtl = true }).property);
    try std.testing.expectEqualStrings("margin-block-start", turned("margin-block-start", .{ .is_rtl = true }).property);
    try std.testing.expectEqualStrings("border-end-end-radius", turned("border-start-start-radius", .{ .mode = .vertical_rl, .is_rtl = true }).property);
    try std.testing.expectEqualStrings("max-block-size", turned("max-inline-size", rl).property);
    try std.testing.expectEqualStrings("margin-left", turned("margin-left", rl).property);
    // The first of the two values goes to the right, the start of the block.
    try std.testing.expectEqual(Turned{ .property = "padding-inline", .is_reversed = true }, turned("padding-block", rl));
    try std.testing.expectEqual(Turned{ .property = "padding-block" }, turned("padding-inline", rl));
    // A property names one side in each flow that no other names.
    for (std.enums.values(WritingMode)) |mode| for ([_]bool{ false, true }) |is_rtl| {
        for (follows.keys(), 0..) |name, i| for (follows.keys()[0..i]) |other| {
            const flow: Flow = .{ .mode = mode, .is_rtl = is_rtl };
            try std.testing.expect(!std.mem.eql(u8, turned(name, flow).property, turned(other, flow).property));
        };
    };
}

test followsOf {
    try std.testing.expectEqual(.direction, followsOf("margin-inline-start"));
    try std.testing.expectEqual(.direction, followsOf("border-end-start-radius"));
    try std.testing.expectEqual(.mode, followsOf("margin-block-start"));
    try std.testing.expectEqual(.mode, followsOf("inline-size"));
    try std.testing.expectEqual(null, followsOf("margin-left"));
    // Every property that names a flow-relative side, corner or size is one.
    for (physical.keys()) |name| try std.testing.expect(followsOf(name) != null);
    for (pairs.keys()) |name| try std.testing.expect(followsOf(name) != null);
}

test "a flow puts each side of a box where its lines and blocks start (css-writing-modes-4 §6.4)" {
    const Sides = struct { WritingMode, [4]Side };
    // The sides that the start of the block, the end of the line, the end of
    // the block and the start of the line name under `ltr`.
    for ([_]Sides{
        .{ .horizontal_tb, .{ .top, .right, .bottom, .left } },
        .{ .vertical_rl, .{ .right, .bottom, .left, .top } },
        .{ .vertical_lr, .{ .left, .bottom, .right, .top } },
        .{ .sideways_rl, .{ .right, .bottom, .left, .top } },
        .{ .sideways_lr, .{ .left, .top, .right, .bottom } },
    }) |expected| {
        const mode, const sides = expected;
        for (std.enums.values(Side), sides) |side, named| {
            try std.testing.expectEqual(named, (Flow{ .mode = mode }).sideOf(side));
            // Under `rtl` the ends of the line swap.
            const other: Side = switch (side) {
                .left => .right,
                .right => .left,
                else => side,
            };
            try std.testing.expectEqual(named, (Flow{ .mode = mode, .is_rtl = true }).sideOf(other));
        }
    }
}
