//! The lifetime check of debug builds: a box may point to values that must
//! live until the body runs again, such as its background layers, and one
//! on the stack of the body is gone before the frame is painted. The check
//! stops the program where such a box is declared.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const style = @import("../style.zig");

/// Whether the build has the check.
pub const is_compiled = builtin.mode == .debug;

/// Where the stack of the outermost running body starts, or in a build
/// without the check nothing.
pub const Frame = if (is_compiled) usize else void;

const Field = std.meta.FieldEnum(style.Box);

/// The fields of a box whose value the tape copies, so that only what that
/// value points to must live.
const copied = [_]Field{ .more_shadows, .outline, .lengths, .grid_column, .grid_row, .inset };

/// The fields of a box that the tape copies with all they point to.
const copied_whole = [_]Field{ .classes, .attributes };

/// How far below its own frame the check looks, for what a function that
/// the body called left on its stack.
const reach = 64 * 1024;

/// Panics when `box` keeps a pointer into the stack below `frame`.
pub noinline fn check(box: *const style.Box, frame: Frame) void {
    const gone: Gone = .{ .start = @frameAddress() -| reach, .end = frame };
    const field = gone.fieldOf(box) orelse return;
    std.debug.panic("the value of `{t}` of this box lies on the stack of the body, which is gone when the frame is painted: make it a constant, as `comptime &.{{ ... }}` does, or keep it in the state of the view", .{field});
}

/// The part of the stack that is gone once the outermost body returns.
const Gone = struct {
    start: usize,
    end: usize,

    /// The bytes that `value` points to.
    fn around(value: anytype) Gone {
        const bytes = std.mem.asBytes(value);
        return .{ .start = @intFromPtr(bytes), .end = @intFromPtr(bytes) + bytes.len };
    }

    /// The first field of `box` that keeps a pointer into it.
    fn fieldOf(gone: Gone, box: *const style.Box) ?Field {
        @setEvalBranchQuota(20_000);
        inline for (comptime std.enums.values(Field)) |field| {
            if (comptime std.mem.findScalar(Field, &copied_whole, field) != null) continue;
            const value = @field(box, @tagName(field));
            const is_kept = if (comptime std.mem.findScalar(Field, &copied, field) != null)
                if (value) |pointer| gone.isReachedFrom(pointer.*) else false
            else
                gone.isReachedFrom(value);
            if (is_kept) return field;
        }
        return null;
    }

    fn holds(gone: Gone, address: usize) bool {
        return address >= gone.start and address < gone.end;
    }

    /// Whether `value`, or a value it points to, has a pointer into it.
    /// Walks as `std.hash.autoHashStrat` does with `.DeepRecursive`.
    fn isReachedFrom(gone: Gone, value: anytype) bool {
        const T = @TypeOf(value);
        if (comptime !hasPointer(T)) return false;
        switch (@typeInfo(T)) {
            .pointer => |pointer| switch (pointer.size) {
                .one => {
                    if (gone.holds(@intFromPtr(value))) return true;
                    return switch (@typeInfo(pointer.child)) {
                        .@"fn", .@"opaque" => false,
                        else => gone.isReachedFrom(value.*),
                    };
                },
                .slice => {
                    if (value.len == 0) return false;
                    if (gone.holds(@intFromPtr(value.ptr))) return true;
                    if (comptime !hasPointer(pointer.child)) return false;
                    for (value) |item| if (gone.isReachedFrom(item)) return true;
                    return false;
                },
                .many, .c => return gone.holds(@intFromPtr(value)),
            },
            .optional => return if (value) |payload| gone.isReachedFrom(payload) else false,
            .array => {
                for (value) |item| if (gone.isReachedFrom(item)) return true;
                return false;
            },
            .@"struct" => |info| {
                inline for (info.field_names, info.field_attrs) |name, attrs| {
                    if (!attrs.@"comptime" and gone.isReachedFrom(@field(value, name))) return true;
                }
                return false;
            },
            .@"union" => switch (value) {
                inline else => |payload| return gone.isReachedFrom(payload),
            },
            else => comptime unreachable,
        }
    }
};

/// Whether a value of type `T` holds a pointer.
fn hasPointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => true,
        .optional => |optional| hasPointer(optional.child),
        .array => |array| hasPointer(array.child),
        .@"struct" => |info| for (info.field_types) |Child| {
            if (hasPointer(Child)) break true;
        } else false,
        .@"union" => |info| for (info.field_types) |Child| {
            if (hasPointer(Child)) break true;
        } else false,
        else => false,
    };
}

test "a box that keeps a pointer to the stack is found, and one whose value the tape copies is not" {
    var blur = [_]style.Filter{.{ .blur = 3 }};
    const blurred: Gone = .around(&blur);
    try testing.expectEqual(.filter, blurred.fieldOf(&.{ .filter = &blur }));
    try testing.expectEqual(null, blurred.fieldOf(&.{ .filter = &.{.{ .blur = 3 }} }));

    var stops = [_]style.Stop{ .{ .color = .rgb(0xff0000) }, .{ .color = .rgb(0x0000ff) } };
    const layers = [_]style.Background{.{ .image = .{ .linear = .{ .stops = &stops } } }};
    try testing.expectEqual(.backgrounds, Gone.around(&stops).fieldOf(&.{ .backgrounds = &layers }));

    var drop = [_]style.Shadow{.{ .color = .rgb(0x000000) }};
    const more: style.Shadows = .{ .list = &drop };
    try testing.expectEqual(.more_shadows, Gone.around(&drop).fieldOf(&.{ .more_shadows = &more }));

    const inset: style.Inset = .all(4);
    try testing.expectEqual(null, Gone.around(&inset).fieldOf(&.{ .inset = &inset }));
}
