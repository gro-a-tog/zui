//! Values that restyles composed for the elements of a window, each once and
//! at a place of its own, so that a restyle that composes an equal one leaves
//! its element as it was.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Values of type `T`, which a sweep frees once no element has them.
pub fn Interned(comptime T: type) type {
    return struct {
        const Self = @This();

        held: std.ArrayList(Held) = .empty,
        /// How many values may be held before `isFull`.
        limit: usize = least_limit,

        const least_limit = 256;

        const Held = struct {
            value: *const T,
            /// Whether the sweep under way found an element that has it.
            is_named: bool = false,
        };

        pub fn deinit(interned: *Self, gpa: Allocator) void {
            for (interned.held.items) |held| gpa.destroy(held.value);
            interned.held.deinit(gpa);
            interned.* = undefined;
        }

        /// The value equal to `value` that is held, a copy of it when none
        /// was. Its lists are those of the sheet, of a class that the
        /// resolver keeps or of what an element declares itself, which
        /// outlive it.
        pub fn intern(interned: *Self, gpa: Allocator, value: T) Allocator.Error!*const T {
            for (interned.held.items) |held| {
                if (std.meta.eql(held.value.*, value)) return held.value;
            }
            try interned.held.ensureUnusedCapacity(gpa, 1);
            const made = try gpa.create(T);
            made.* = value;
            interned.held.appendAssumeCapacity(.{ .value = made });
            return made;
        }

        /// Whether so many values are held that a sweep may find some that
        /// no element has any more.
        pub fn isFull(interned: *const Self) bool {
            return interned.held.items.len >= interned.limit;
        }

        /// Starts a sweep. The caller then calls `name` for each value of the
        /// window, and ends it with `forgetUnnamed`.
        pub fn beginSweep(interned: *Self) void {
            for (interned.held.items) |*held| held.is_named = false;
        }

        /// Says that an element has `value`.
        pub fn name(interned: *Self, value: *const T) void {
            for (interned.held.items) |*held| {
                if (held.value != value) continue;
                held.is_named = true;
                return;
            }
        }

        /// Ends a sweep: frees each value that no element named, and lets
        /// twice what is left come before the next sweep.
        pub fn forgetUnnamed(interned: *Self, gpa: Allocator) void {
            var i: usize = 0;
            while (i < interned.held.items.len) {
                if (interned.held.items[i].is_named) {
                    i += 1;
                } else {
                    gpa.destroy(interned.held.swapRemove(i).value);
                }
            }
            interned.limit = @max(least_limit, 2 * interned.held.items.len);
        }
    };
}
