//! The radii of the corners that are more than one length, which a corner of
//! `Style.radius` and of `Tape.Paint.radius` names by a number below zero. The
//! numbers of the sheet's declarations stay. A number that a restyle gave
//! goes to other radii once a sweep finds that no element has it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../../geometry.zig");
const Radius = @import("../../style.zig").paint.Contour.Radius;
const Radii = @This();

/// The radii in the order of their numbers.
slots: std.ArrayList(Slot) = .empty,
/// How many slots, the first ones, hold the radii that the sheet declares.
declared: usize = 0,
/// How many slots hold radii.
count: usize = 0,
/// How many slots may hold radii before `isFull`.
limit: usize = least_limit,

const least_limit = 256;

const Slot = struct {
    /// Null once no element has it, until `numberOf` takes the slot again.
    radius: ?Radius,
    /// Whether the sweep under way found an element that has it.
    is_named: bool = false,
};

pub fn deinit(radii: *Radii, gpa: Allocator) void {
    radii.slots.deinit(gpa);
    radii.* = undefined;
}

/// The number of `radius`, which takes a slot when it has none.
pub fn numberOf(radii: *Radii, gpa: Allocator, radius: Radius) Allocator.Error!f32 {
    var free: ?usize = null;
    for (radii.slots.items, 0..) |*slot, i| {
        const held = slot.radius orelse {
            free = i;
            continue;
        };
        if (std.meta.eql(held, radius)) return numberAt(i);
    }
    const index = free orelse radii.slots.items.len;
    if (free == null) try radii.slots.append(gpa, undefined);
    radii.slots.items[index] = .{ .radius = radius };
    radii.count += 1;
    return numberAt(index);
}

fn numberAt(index: usize) f32 {
    return -@as(f32, @floatFromInt(index + 1));
}

fn indexOf(corner: f32) usize {
    return @as(usize, @trunc(-corner)) - 1;
}

/// The radii that `corner`, a number of `numberOf`, names.
pub fn radiusOf(radii: *const Radii, corner: f32) Radius {
    return radii.slots.items[indexOf(corner)].radius.?;
}

/// Whether so many radii are held that a sweep may find some that no
/// element has any more.
pub fn isFull(radii: *const Radii) bool {
    return radii.count >= radii.limit;
}

/// Whether a restyle gave a number, which a sweep may take back.
pub fn hasComputed(radii: *const Radii) bool {
    return radii.count > radii.declared;
}

/// Makes the radii held so far those that the sheet declares.
pub fn keepDeclared(radii: *Radii) void {
    radii.declared = radii.slots.items.len;
    radii.limit = @max(least_limit, 2 * radii.count);
}

/// Starts a sweep. The caller then calls `name` for the corners of each
/// element of the window, and ends it with `forgetUnnamed`.
pub fn beginSweep(radii: *Radii) void {
    for (radii.slots.items) |*slot| slot.is_named = false;
}

/// Says that an element has `corners`. A number that no slot has is of a
/// sheet that went.
pub fn name(radii: *Radii, corners: geometry.Corners) void {
    for ([4]f32{ corners.top_left, corners.top_right, corners.bottom_right, corners.bottom_left }) |corner| {
        if (corner < 0 and indexOf(corner) < radii.slots.items.len) radii.slots.items[indexOf(corner)].is_named = true;
    }
}

/// Ends a sweep: empties each slot past the declared ones that no element
/// named, and lets twice what is left come before the next sweep.
pub fn forgetUnnamed(radii: *Radii) void {
    for (radii.slots.items[radii.declared..]) |*slot| {
        if (slot.is_named or slot.radius == null) continue;
        slot.radius = null;
        radii.count -= 1;
    }
    while (radii.slots.items.len > radii.declared and radii.slots.getLast().radius == null) radii.slots.items.len -= 1;
    radii.limit = @max(least_limit, 2 * radii.count);
}

test "a radius keeps its number while an element names it, and gives it away after" {
    const gpa = std.testing.allocator;
    var radii: Radii = .{};
    defer radii.deinit(gpa);
    const of = struct {
        fn of(px: f32) Radius {
            return .{ .x = .{ .px = px }, .y = .{ .px = 1 } };
        }
    }.of;
    const declared = try radii.numberOf(gpa, of(1));
    radii.keepDeclared();
    const gone = try radii.numberOf(gpa, of(2));
    const kept = try radii.numberOf(gpa, of(3));
    try std.testing.expectEqual(kept, try radii.numberOf(gpa, of(3)));
    radii.beginSweep();
    radii.name(.{ .top_left = kept, .top_right = 4 });
    radii.forgetUnnamed();
    try std.testing.expectEqual(of(1), radii.radiusOf(declared));
    try std.testing.expectEqual(of(3), radii.radiusOf(kept));
    try std.testing.expectEqual(gone, try radii.numberOf(gpa, of(4)));
    try std.testing.expectEqual(3, radii.count);
}
