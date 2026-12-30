//! The leaf callbacks of the tapes that layout gathers from another tape.
//!
//! Each is a wrapper: it turns the index of an element into its index on the
//! tape it was gathered from, and hands the question on. The passes are
//! compiled for every type of callback they are given, so each wrapper is given
//! as `Nested`, one type for all of them, which finds out at run time which it
//! is. So is the callback of a tape with a slot that stands in for its view.
//! Only the passes of a tape with neither a rare layout nor a grid, which are
//! small, take a wrapper as `Plain` says.

const std = @import("std");
const geometry = @import("../geometry.zig");
const layout = @import("../layout.zig");
const position = @import("position.zig");
const regions = @import("regions.zig");
const css_table = @import("table.zig");
const LineCache = @import("../text/LineCache.zig");
const Tape = @import("../Tape.zig");

/// What a wrapper wraps, where a tape is laid out with a `context` of type
/// `Context` and `leafSize`: the callback of the program, or a `Nested` where
/// `Context` is a wrapper. It names the type `Context` of what the wrapper
/// holds, the function `size` that sizes a leaf with it, and `hold`, which
/// makes it.
pub fn Outer(
    comptime Error: type,
    comptime Context: type,
    comptime leafSize: fn (Context, node: Tape.Node, width: ?f32) Error!geometry.Size,
) type {
    switch (@typeInfo(Context)) {
        .@"struct", .@"union" => if (@hasDecl(Context, "Around")) return Context.Around,
        else => {},
    }
    return Program(Error, Context, leafSize);
}

fn Program(
    comptime Error: type,
    comptime ProgramContext: type,
    comptime leafSize: fn (ProgramContext, node: Tape.Node, width: ?f32) Error!geometry.Size,
) type {
    return struct {
        pub const Context: type = ProgramContext;
        pub const size = leafSize;
        pub const Around = Nested(Error, @This());

        pub inline fn hold(context: *const Context) Context {
            return context.*;
        }
    };
}

/// Whether `Context` is the `Nested` of some program's callback.
pub fn isNested(comptime Context: type) bool {
    return switch (@typeInfo(Context)) {
        .@"union" => @hasDecl(Context, "Around") and Context.Around == Context,
        else => false,
    };
}

/// `wrapper` as passes take it: as a `Nested` that points to it.
pub inline fn given(wrapper: anytype) @TypeOf(wrapper.*).Around {
    return .hold(wrapper);
}

/// The type that the passes of a tape with neither a rare layout nor a grid
/// take a `Wrapper` as: its own where it wraps the program's callback, since
/// most tapes with a paragraph are laid out so, and `Nested` where it wraps
/// another wrapper.
pub fn Plain(comptime Wrapper: type) type {
    return if (@FieldType(Wrapper, "context") == Wrapper.Around) Wrapper.Around else Wrapper;
}

/// `wrapper` as `Plain`.
pub inline fn plain(wrapper: anytype) Plain(@TypeOf(wrapper.*)) {
    return if (comptime Plain(@TypeOf(wrapper.*)) == @TypeOf(wrapper.*)) wrapper.* else given(wrapper);
}

/// The leaf callback of a tape some of whose slots stand in for what they
/// mount. It asks the program's context for `sizeStandingIn` and
/// `leastWidthStandingIn` in the place of its callback and `leastWidth`.
pub fn StandIn(comptime Error: type, comptime Innermost: type) type {
    return struct {
        context: Context,

        const Context = Innermost.Context;

        pub fn size(leaf: @This(), node: Tape.Node, width: ?f32) Error!geometry.Size {
            if (comptime !std.meta.hasMethod(Context, "sizeStandingIn")) unreachable;
            return leaf.context.sizeStandingIn(node, width);
        }

        pub fn leastWidth(leaf: @This(), node: Tape.Node) Error!?f32 {
            if (comptime !std.meta.hasMethod(Context, "leastWidthStandingIn")) unreachable;
            return leaf.context.leastWidthStandingIn(node);
        }

        pub fn baseline(leaf: @This(), node: Tape.Node, width: f32) ?layout.Baselines {
            return layout.leafBaselines(leaf.context, node, width);
        }

        pub fn sizeAround(leaf: @This(), node: Tape.Node, width: f32, around: []const layout.FloatArea) Error!?geometry.Size {
            return layout.leafSizeAround(Error, leaf.context, node, width, around);
        }

        pub fn alignsRows(leaf: @This(), node: Tape.Node) bool {
            return layout.leafAlignsRows(leaf.context, node);
        }

        pub const corner = if (layout.keepsCorners(Context)) cornerOf else {};

        fn cornerOf(leaf: @This(), node: Tape.Node) *LineCache.Corner {
            return layout.leafCorner(leaf.context, node);
        }
    };
}

/// A wrapper of the program's callback, `Innermost`, a wrapper of another one,
/// or a `StandIn`. It holds a pointer, so it lives no longer than the call that
/// made what that points to.
pub fn Nested(comptime Error: type, comptime Innermost: type) type {
    return union(enum) {
        whole: *const position.Whole(Error, Innermost),
        part: *const position.Part(Error, Innermost),
        float: *const layout.FloatLeaf(Error, Innermost),
        paragraphs: *const layout.ParagraphLeaf(Error, Innermost),
        /// No wrapper wraps a tape of boxes, so it is only ever outermost.
        boxes: *const layout.BoxLeaf(Error, Innermost),
        stand_in: *const StandIn(Error, Innermost),
        nested_whole: *const position.Whole(Error, @This()),
        nested_part: *const position.Part(Error, @This()),
        nested_float: *const layout.FloatLeaf(Error, @This()),
        nested_paragraphs: *const layout.ParagraphLeaf(Error, @This()),
        nested_regions: *const regions.Leaf(Error, @This()),
        nested_boxes: *const layout.BoxLeaf(Error, @This()),

        const Self = @This();

        pub const Around = Self;
        pub const Context = Self;

        /// `context`, a pointer to a wrapper, as this type.
        pub inline fn hold(context: anytype) Self {
            if (@TypeOf(context.*) == Self) return context.*;
            const info = @typeInfo(Self).@"union";
            inline for (info.field_names, info.field_types) |name, Pointer| {
                if (Pointer == @TypeOf(context)) return @unionInit(Self, name, context);
            }
            @compileError("a wrapper of layout has no field in Nested: " ++ @typeName(@TypeOf(context.*)));
        }

        pub fn size(leaf: Self, node: Tape.Node, width: ?f32) Error!geometry.Size {
            return switch (leaf) {
                inline else => |wrapper| wrapper.size(node, width),
            };
        }

        pub fn baseline(leaf: Self, node: Tape.Node, width: f32) ?layout.Baselines {
            return switch (leaf) {
                inline else => |wrapper| wrapper.baseline(node, width),
            };
        }

        pub fn leastWidth(leaf: Self, node: Tape.Node) Error!?f32 {
            return switch (leaf) {
                inline else => |wrapper| wrapper.leastWidth(node),
            };
        }

        pub fn sizeAround(leaf: Self, node: Tape.Node, width: f32, around: []const layout.FloatArea) Error!?geometry.Size {
            return switch (leaf) {
                inline else => |wrapper| wrapper.sizeAround(node, width, around),
            };
        }

        pub fn alignsRows(leaf: Self, node: Tape.Node) bool {
            return switch (leaf) {
                inline else => |wrapper| wrapper.alignsRows(node),
            };
        }

        pub const keeps_widths: ?bool = null;
        pub const keeps_rects: ?bool = null;

        pub fn isKeepingWidths(leaf: Self) bool {
            return switch (leaf) {
                inline else => |wrapper| layout.isKeepingWidths(wrapper.*),
            };
        }

        pub fn isKeepingRects(leaf: Self) bool {
            return switch (leaf) {
                inline else => |wrapper| layout.isKeepingRects(wrapper.*),
            };
        }

        pub fn keepWidth(leaf: Self, node: Tape.Node, rect: geometry.Rect, padding: geometry.Edges, scale: f32) void {
            switch (leaf) {
                inline else => |wrapper| if (comptime layout.keepsWidths(@TypeOf(wrapper.*)) != false) wrapper.keepWidth(node, rect, padding, scale),
            }
        }

        /// In line, since the passes ask it of every element.
        pub inline fn keepRect(leaf: Self, comptime axis: layout.Axis, node: Tape.Node, rect: geometry.Rect) void {
            switch (leaf) {
                .part => |part| part.keepRect(axis, node, rect),
                inline else => |wrapper| if (comptime layout.keepsRects(@TypeOf(wrapper.*)) != false) leaf.keepNestedRect(axis, node, rect),
            }
        }

        noinline fn keepNestedRect(leaf: Self, comptime axis: layout.Axis, node: Tape.Node, rect: geometry.Rect) void {
            switch (leaf) {
                inline else => |wrapper| if (comptime layout.keepsRects(@TypeOf(wrapper.*)) != false) wrapper.keepRect(axis, node, rect),
            }
        }

        pub const corner = if (layout.keepsCorners(Innermost.Context)) cornerOf else {};

        fn cornerOf(leaf: Self, node: Tape.Node) *LineCache.Corner {
            return switch (leaf) {
                inline else => |wrapper| wrapper.corner(node),
            };
        }

        pub const viewport = if (std.meta.hasMethod(Innermost.Context, "viewport")) viewportOf else {};

        fn viewportOf(leaf: Self) ?geometry.Size {
            return switch (leaf) {
                .stand_in => |stand_in| stand_in.context.viewport(),
                else => null,
            };
        }

        /// The region that element `node` stands for, or null for an element
        /// that is of the flow of the tape.
        pub fn region(leaf: Self, node: Tape.Node) ?*const regions.Region {
            const found = leaf.regionAt(node) orelse return null;
            return if (found.is_orthogonal) found else null;
        }

        /// `region`, or the one that element `node` is the box of along the flow
        /// of the tape.
        pub fn regionAt(leaf: Self, node: Tape.Node) ?*regions.Region {
            return switch (leaf) {
                .nested_regions => |wrapper| wrapper.regionAt(node),
                .nested_whole => |wrapper| wrapper.context.regionAt(node),
                .nested_float => |wrapper| wrapper.context.regionAt(@fromBackingInt(wrapper.first + @backingInt(node))),
                .nested_boxes => |wrapper| {
                    const at = wrapper.nodes[@backingInt(node)];
                    // The tape has no element for a box that CSS makes around
                    // the parts of a table.
                    return if (at == css_table.none) null else wrapper.context.regionAt(@fromBackingInt(at));
                },
                inline .nested_part, .nested_paragraphs => |wrapper| wrapper.context.regionAt(@fromBackingInt(wrapper.nodes[@backingInt(node)])),
                else => null,
            };
        }

        /// Whether the tape laid out is a float or an atomic inline.
        pub fn isFloat(leaf: Self) bool {
            return switch (leaf) {
                .float, .nested_float => true,
                .nested_regions => |wrapper| wrapper.isFloat(),
                else => false,
            };
        }

        /// `position.Part.shiftOf` of a part, and no shift for any other tape.
        pub fn shiftOf(leaf: Self, shift: LineCache.Corner) LineCache.Corner {
            return switch (leaf) {
                inline .part, .nested_part => |part| part.shiftOf(shift),
                else => .{},
            };
        }
    };
}

fn sizeNothing(_: void, _: Tape.Node, _: ?f32) error{}!geometry.Size {
    return .{};
}

test "passes take every wrapper as one type, whether it wraps the program's callback or another wrapper" {
    const Own = Outer(error{}, void, sizeNothing);
    const Around = Own.Around;
    const boxes: layout.BoxLeaf(error{}, Own) = .{ .context = {}, .nodes = &.{} };
    const nested: layout.BoxLeaf(error{}, Around) = .{ .context = .hold(&boxes), .nodes = &.{} };
    try std.testing.expect(@TypeOf(given(&boxes)) == Around);
    try std.testing.expect(@TypeOf(given(&nested)) == Around);
    try std.testing.expect(Outer(error{}, Around, Around.size) == Around);
}

test "the passes of a tape with no rare layout take a wrapper of the program's callback as its own type" {
    const Own = Outer(error{}, void, sizeNothing);
    const Paragraphs = layout.ParagraphLeaf(error{}, Own);
    try std.testing.expect(Plain(Paragraphs) == Paragraphs);
    try std.testing.expect(Plain(layout.ParagraphLeaf(error{}, Own.Around)) == Own.Around);
}
