//! The leaf callbacks of the tapes that layout gathers from another tape.
//!
//! Each is a wrapper: it turns the index of an element into its index on the
//! tape it was gathered from, and hands the question on. The passes are
//! compiled for every type of callback they are given. A wrapper of the
//! program's own callback is a type of its own, which costs no more than its
//! work. A wrapper of another wrapper is given as `Nested`, one type for all of
//! them, which finds out at run time which it is.

const std = @import("std");
const geometry = @import("../geometry.zig");
const layout = @import("../layout.zig");
const position = @import("position.zig");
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
        pub const Context = ProgramContext;
        pub const size = leafSize;
        pub const Around = Nested(Error, @This());

        pub inline fn hold(context: *const Context) Context {
            return context.*;
        }
    };
}

/// The type that passes take a `Wrapper` as: its own where it wraps the
/// program's callback, and `Nested` where it wraps another wrapper.
pub fn Given(comptime Wrapper: type) type {
    return if (@FieldType(Wrapper, "context") == Wrapper.Around) Wrapper.Around else Wrapper;
}

/// `wrapper` as passes take it. A `Nested` points to it.
pub inline fn given(wrapper: anytype) Given(@TypeOf(wrapper.*)) {
    const Wrapper = @TypeOf(wrapper.*);
    return if (Given(Wrapper) == Wrapper) wrapper.* else Wrapper.Around.hold(wrapper);
}

/// A wrapper that wraps another one, or that another one wraps, where
/// `Innermost` is the program's callback. It holds pointers, so it lives no
/// longer than the call that made what they point to.
pub fn Nested(comptime Error: type, comptime Innermost: type) type {
    return union(enum) {
        whole: *const position.Whole(Error, Innermost),
        part: *const position.Part(Error, Innermost),
        float: *const layout.FloatLeaf(Error, Innermost),
        paragraphs: *const layout.ParagraphLeaf(Error, Innermost),
        nested_float: *const layout.FloatLeaf(Error, @This()),
        nested_paragraphs: *const layout.ParagraphLeaf(Error, @This()),
        /// No wrapper wraps a tape of boxes, so this is only ever outermost.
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

        pub fn keepRect(leaf: Self, node: Tape.Node, rect: geometry.Rect, scale: f32) void {
            switch (leaf) {
                inline else => |wrapper| if (comptime layout.keepsRects(@TypeOf(wrapper.*)) != false) wrapper.keepRect(node, rect, scale),
            }
        }

        pub const corner = if (layout.keepsCorners(Innermost.Context)) cornerOf else {};

        fn cornerOf(leaf: Self, node: Tape.Node) *LineCache.Corner {
            return switch (leaf) {
                inline else => |wrapper| wrapper.corner(node),
            };
        }

        /// Whether the tape laid out is a float or an atomic inline.
        pub fn isFloat(leaf: Self) bool {
            return switch (leaf) {
                .float, .nested_float => true,
                .whole, .part, .paragraphs, .nested_paragraphs, .nested_boxes => false,
            };
        }

        /// `position.Part.shiftOf` of a part, and no shift for any other tape.
        pub fn shiftOf(leaf: Self, shift: LineCache.Corner) LineCache.Corner {
            return switch (leaf) {
                .part => |part| part.shiftOf(shift),
                .whole, .float, .paragraphs, .nested_float, .nested_paragraphs, .nested_boxes => .{},
            };
        }
    };
}

fn sizeNothing(_: void, _: Tape.Node, _: ?f32) error{}!geometry.Size {
    return .{};
}

test "every wrapper of a wrapper is one type, and one of the program's callback keeps its own" {
    const Own = Outer(error{}, void, sizeNothing);
    const Paragraphs = layout.ParagraphLeaf(error{}, Own);
    try std.testing.expect(Given(Paragraphs) == Paragraphs);
    const Around = Outer(error{}, Paragraphs, Paragraphs.size);
    try std.testing.expect(Around == Own.Around);
    try std.testing.expect(Given(layout.BoxLeaf(error{}, Around)) == Around);
    try std.testing.expect(Given(layout.ParagraphLeaf(error{}, Around)) == Around);
    try std.testing.expect(Outer(error{}, Around, Around.size) == Around);
}
