//! What a computed value means, wherever it lies in memory: `isNear` compares
//! two within a tolerance, and `write` says one in words. `isNear` is modelled
//! on `eql` of std/meta.zig, and follows each pointer.

const std = @import("std");
const Writer = std.Io.Writer;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Forms = zui.style.shape.Forms;

/// How far two numbers of one value may be apart.
pub const Tolerance = struct {
    /// Of a number, and of a large one, this share of it.
    absolute: f64 = 5e-4,
    relative: f64 = 1e-5,
    /// Of a channel of a color, which runs to 255.
    channel: u8 = 1,

    /// The tolerance of a page that lets a number be `number` away. Colors
    /// run from 0 to 1 there.
    pub fn of(number: f64) Tolerance {
        return .{ .absolute = @max(number, 5e-4), .channel = @trunc(std.math.clamp(@ceil(number * 255), 1, 255)) };
    }
};

/// Whether `a` and `b` mean the same.
pub fn isNear(a: anytype, b: @TypeOf(a), tolerance: Tolerance) bool {
    const T = @TypeOf(a);
    if (T == Color) return isNearColor(a, b, tolerance);
    if (T == Forms) return a.areAlike(b);
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return a == b;
            inline for (info.field_names) |name| {
                if (!isNear(@field(a, name), @field(b, name), toleranceOf(name, tolerance))) return false;
            }
            return true;
        },
        .@"union" => |info| {
            if (info.tag_type == null) return std.mem.eql(u8, std.mem.asBytes(&a), std.mem.asBytes(&b));
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return switch (a) {
                inline else => |held, tag| isNear(held, @field(b, @tagName(tag)), toleranceOf(@tagName(tag), tolerance)),
            };
        },
        .array => return for (a, b) |x, y| {
            if (!isNear(x, y, tolerance)) break false;
        } else true,
        .optional => {
            const x = a orelse return b == null;
            return isNear(x, b orelse return false, tolerance);
        },
        .pointer => |info| {
            if (comptime !isRead(info)) return a == b;
            if (info.size == .one) return a == b or isNear(a.*, b.*, tolerance);
            if (a.len != b.len) return false;
            return for (a, b) |x, y| {
                if (!isNear(x, y, tolerance)) break false;
            } else true;
        },
        .float => return std.math.approxEqAbs(f64, a, b, tolerance.absolute) or std.math.approxEqRel(f64, a, b, tolerance.relative) or (std.math.isNan(a) and std.math.isNan(b)),
        else => return std.meta.eql(a, b),
    }
}

/// The tolerance of the part `name` of a value. zui keeps 1% as 0.01.
fn toleranceOf(comptime name: []const u8, tolerance: Tolerance) Tolerance {
    if (comptime !std.mem.endsWith(u8, name, "percent") and !std.mem.eql(u8, name, "share")) return tolerance;
    var found = tolerance;
    found.absolute /= 100;
    return found;
}

/// Every color with no opacity looks the same.
fn isNearColor(a: Color, b: Color, tolerance: Tolerance) bool {
    if (a.a == 0 and b.a == 0) return true;
    // A color that is hardly there keeps little of its channels.
    const channel = @max(tolerance.channel, if (a.a == 0) 1 else 255 / a.a / 2);
    inline for (.{ "r", "g", "b" }) |name| {
        if (@abs(@as(i32, @field(a, name)) - @field(b, name)) > channel) return false;
    }
    return @abs(@as(i32, a.a) - b.a) <= tolerance.channel;
}

/// Whether what a pointer of this kind points at can be read.
fn isRead(comptime info: std.lang.Type.Pointer) bool {
    return switch (info.size) {
        .one => @typeInfo(info.child) != .@"fn" and @typeInfo(info.child) != .@"opaque",
        .slice => true,
        .many, .c => false,
    };
}

/// Writes `value` in words, the same words for the same meaning.
pub fn write(out: *Writer, value: anytype) Writer.Error!void {
    const T = @TypeOf(value);
    if (T == Color) return out.print("#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ value.r, value.g, value.b, value.a });
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return out.print("{x}", .{@as(info.backing_integer.?, @bitCast(value))});
            try out.writeAll("{");
            inline for (info.field_names, 0..) |name, i| {
                if (i != 0) try out.writeAll(" ");
                if (!info.is_tuple) try out.writeAll(name ++ "=");
                try write(out, @field(value, name));
            }
            try out.writeAll("}");
        },
        .@"union" => |info| {
            if (info.tag_type == null) return out.print("{x}", .{std.mem.asBytes(&value)});
            switch (value) {
                inline else => |held, tag| {
                    try out.writeAll(@tagName(tag));
                    if (@TypeOf(held) == void) return;
                    try out.writeAll(":");
                    try write(out, held);
                },
            }
        },
        .array => try writeAll(out, &value),
        .optional => if (value) |held| try write(out, held) else try out.writeAll("null"),
        .pointer => |info| {
            if (comptime !isRead(info)) return out.writeAll("@");
            if (info.size == .one) return write(out, value.*);
            if (info.child == u8 and std.unicode.utf8ValidateSlice(value)) return out.print("\"{s}\"", .{value});
            try writeAll(out, value);
        },
        .float => try out.print("{d}", .{@round(@as(f64, value) * 1000) / 1000}),
        .@"enum" => |info| if (std.enums.tagName(T, value)) |name| try out.writeAll(name) else try out.print("{d}", .{@as(info.tag_type, @backingInt(value))}),
        .bool => try out.writeAll(if (value) "true" else "false"),
        .int, .comptime_int => try out.print("{d}", .{value}),
        .void => {},
        else => try out.print("{any}", .{value}),
    }
}

fn writeAll(out: *Writer, values: anytype) Writer.Error!void {
    try out.writeAll("[");
    for (values, 0..) |value, i| {
        if (i != 0) try out.writeAll(" ");
        try write(out, value);
    }
    try out.writeAll("]");
}

test isNear {
    const Inner = struct { px: f32, name: []const u8 };
    const Outer = struct { inner: ?*const Inner, color: Color, kind: union(enum) { none, count: u8 } };
    var name: [2]u8 = "ab".*;
    const a: Outer = .{ .inner = &.{ .px = 1, .name = "ab" }, .color = .rgb(0x102030), .kind = .{ .count = 3 } };
    const b: Outer = .{ .inner = &.{ .px = 1.0001, .name = &name }, .color = .rgb(0x112030), .kind = .{ .count = 3 } };
    try std.testing.expect(isNear(a, b, .{}));
    // Each part of a value made wrong.
    try std.testing.expect(!isNear(a, .{ .inner = &.{ .px = 1.01, .name = "ab" }, .color = a.color, .kind = a.kind }, .{}));
    try std.testing.expect(isNear(a, .{ .inner = &.{ .px = 1.01, .name = "ab" }, .color = a.color, .kind = a.kind }, .of(0.01)));
    try std.testing.expect(!isNear(a, .{ .inner = &.{ .px = 1, .name = "ac" }, .color = a.color, .kind = a.kind }, .{}));
    try std.testing.expect(!isNear(a, .{ .inner = a.inner, .color = .rgb(0x122030), .kind = a.kind }, .{}));
    try std.testing.expect(!isNear(a, .{ .inner = a.inner, .color = a.color, .kind = .none }, .{}));
    try std.testing.expect(!isNear(a, .{ .inner = null, .color = a.color, .kind = a.kind }, .{}));
    // 15% and 16%, where a number may be 0.01 away.
    const Length = union(enum) { px: f32, percent: f32 };
    try std.testing.expect(!isNear(@as(Length, .{ .percent = 0.15 }), .{ .percent = 0.16 }, .of(0.01)));
    try std.testing.expect(isNear(@as(Length, .{ .percent = 0.15 }), .{ .percent = 0.15005 }, .of(0.01)));
}

test write {
    var buffer: [128]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    const Value = struct { px: ?f32, names: []const []const u8 };
    try write(&out, &Value{ .px = 1.50001, .names = &.{ "a", "b" } });
    try std.testing.expectEqualStrings("{px=1.5 names=[\"a\" \"b\"]}", out.buffered());
}
