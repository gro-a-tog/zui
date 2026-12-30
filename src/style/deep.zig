//! Copies and compares values together with what they point at. `eql` is
//! `std.meta.eql` that follows pointers.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// `value` with everything it points at copied into `arena`.
pub fn dupe(arena: Allocator, value: anytype) Allocator.Error!@TypeOf(value) {
    const T = @TypeOf(value);
    if (comptime !hasPointer(T)) return value;
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            var copy: T = undefined;
            inline for (info.field_names) |name| @field(copy, name) = try dupe(arena, @field(value, name));
            return copy;
        },
        .@"union" => switch (value) {
            inline else => |held, tag| return @unionInit(T, @tagName(tag), try dupe(arena, held)),
        },
        .array => {
            var copy: T = undefined;
            for (&copy, value) |*to, from| to.* = try dupe(arena, from);
            return copy;
        },
        .optional => return if (value) |held| try dupe(arena, held) else null,
        .pointer => |info| {
            if (info.size == .one) {
                const copy = try arena.create(info.child);
                copy.* = try dupe(arena, value.*);
                return copy;
            }
            const copy = try arena.alloc(info.child, value.len);
            for (copy, value) |*to, from| to.* = try dupe(arena, from);
            return copy;
        },
        else => comptime unreachable,
    }
}

/// Whether `a` and `b` hold the same, wherever what they point at lies.
///
/// It leaves no part to `std.meta.eql`. The restyle compares by that, and LLVM
/// inlines a function there by who else calls it.
pub fn eql(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return a == b;
            inline for (info.field_names) |name| if (!eql(@field(a, name), @field(b, name))) return false;
            return true;
        },
        .@"union" => |info| {
            if (info.layout == .@"bitpack") return a == b;
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return switch (a) {
                inline else => |held, tag| eql(held, @field(b, @tagName(tag))),
            };
        },
        .array => return for (a, b) |x, y| {
            if (!eql(x, y)) break false;
        } else true,
        .optional => {
            const x = a orelse return b == null;
            return eql(x, b orelse return false);
        },
        .pointer => |info| {
            if (info.size == .one) return a == b or eql(a.*, b.*);
            if (a.len != b.len) return false;
            return for (a, b) |x, y| {
                if (!eql(x, y)) break false;
            } else true;
        },
        else => return a == b,
    }
}

/// Whether `value` points at anything but an empty list.
pub fn isPointing(value: anytype) bool {
    const T = @TypeOf(value);
    if (comptime !hasPointer(T)) return false;
    return switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.field_names) |name| {
            if (isPointing(@field(value, name))) break true;
        } else false,
        .@"union" => switch (value) {
            inline else => |held| isPointing(held),
        },
        .array => for (value) |held| {
            if (isPointing(held)) break true;
        } else false,
        .optional => isPointing(value orelse return false),
        .pointer => |info| info.size == .one or value.len != 0,
        else => comptime unreachable,
    };
}

fn hasPointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => true,
        .optional => |info| hasPointer(info.child),
        .array => |info| hasPointer(info.child),
        inline .@"struct", .@"union" => |info| for (info.field_types) |Field| {
            if (hasPointer(Field)) break true;
        } else false,
        else => false,
    };
}

test "a copy holds what the value points at, and equals it until something there differs" {
    const Held = struct { list: []const f32, one: ?*const union(enum) { none, number: f32 } };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var numbers = [_]f32{ 1, 2 };
    const held: Held = .{ .list = &numbers, .one = &.{ .number = 3 } };
    const copy = try dupe(arena.allocator(), held);
    try std.testing.expect(eql(held, copy) and copy.list.ptr != held.list.ptr and copy.one != held.one);
    try std.testing.expect(isPointing(held) and isPointing(Held{ .list = &numbers, .one = null }) and isPointing(Held{ .list = &.{}, .one = held.one }));
    try std.testing.expect(!isPointing(Held{ .list = &.{}, .one = null }));
    numbers[1] = 4;
    try std.testing.expect(!eql(held, copy) and copy.list[1] == 2);
    try std.testing.expect(!eql(copy, Held{ .list = copy.list, .one = null }) and !eql(copy, Held{ .list = copy.list[0..1], .one = copy.one }));
}

test "values that point at nothing compare as `std.meta.eql` compares them" {
    const Flags = bitpack struct(u8) { a: bool = false, rest: u7 = 0 };
    const Held = struct { one: ?f32 = null, flags: Flags = .{}, pair: [2]i32 = .{ 1, 2 }, kind: union(enum) { none, number: f32 } = .none };
    const held: Held = .{};
    try std.testing.expect(eql(held, held) and eql(@as(?f32, 1), 1));
    for ([_]Held{
        .{ .one = 1 },
        .{ .one = std.math.nan(f32) },
        .{ .flags = .{ .a = true } },
        .{ .pair = .{ 1, 3 } },
        .{ .kind = .{ .number = 0 } },
    }) |other| {
        try std.testing.expect(!eql(held, other) and !eql(other, held));
        try std.testing.expectEqual(std.meta.eql(other, other), eql(other, other));
    }
}
