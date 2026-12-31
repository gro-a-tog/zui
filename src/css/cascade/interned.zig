//! Values that restyles composed for the elements of a window, each once and
//! at a place of its own, so that a restyle that composes an equal one leaves
//! its element as it was.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Holes = @import("Holes.zig");
const Style = @import("Style.zig");

/// Values of type `T`, which a sweep frees once no element has them.
pub fn Interned(comptime T: type) type {
    return struct {
        const Self = @This();

        held: std.ArrayList(Held) = .empty,
        /// The rooms of copies that a sweep freed, `limit` at most, which the next
        /// copies take, so that a value that changes in every frame soon allocates
        /// nothing.
        spares: std.ArrayList(std.heap.ArenaAllocator.State) = .empty,
        /// How many values may be held before `isFull`.
        limit: usize = least_limit,

        const least_limit = 256;

        const Held = struct {
            value: *const T,
            /// Whether the sweep under way found an element that has it.
            is_named: bool = false,
            /// Whether `value` is that of a `Copy`.
            is_copy: bool = false,

            fn deinit(held: Held, gpa: Allocator) void {
                if (!held.is_copy) return gpa.destroy(held.value);
                held.roomOf().promote(gpa).deinit();
            }

            /// The arena that `value`, that of a `Copy`, lies in.
            fn roomOf(held: Held) std.heap.ArenaAllocator.State {
                const copy: *const Copy = @fieldParentPtr("value", held.value);
                return copy.arena;
            }
        };

        /// A value with lists of its own, all of it in `arena`.
        const Copy = struct {
            value: T,
            arena: std.heap.ArenaAllocator.State,
        };

        pub fn deinit(interned: *Self, gpa: Allocator) void {
            for (interned.held.items) |held| held.deinit(gpa);
            interned.held.deinit(gpa);
            for (interned.spares.items) |spare| spare.promote(gpa).deinit();
            interned.spares.deinit(gpa);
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

        /// As `intern`, for a value whose lists may end with the restyle or
        /// with another that is held. They are copied where no copy held
        /// equals it.
        pub fn internCopy(interned: *Self, gpa: Allocator, value: T) Allocator.Error!*const T {
            for (interned.held.items) |held| {
                // The lists of any other may have ended.
                if (held.is_copy and Style.eqlDeep(held.value.*, value)) return held.value;
            }
            try interned.held.ensureUnusedCapacity(gpa, 1);
            var arena: std.heap.ArenaAllocator = if (interned.spares.pop()) |spare| spare.promote(gpa) else .init(gpa);
            errdefer arena.deinit();
            const made = try arena.allocator().create(Copy);
            made.value = try Holes.copy(.float_shape, arena.allocator(), value);
            made.arena = arena.state;
            interned.held.appendAssumeCapacity(.{ .value = &made.value, .is_copy = true });
            return &made.value;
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

        /// `name` for the value that is the list `list`.
        pub fn nameList(interned: *Self, list: T) void {
            if (list.len == 0) return;
            for (interned.held.items) |*held| {
                if (held.value.ptr != list.ptr) continue;
                held.is_named = true;
                return;
            }
        }

        /// Ends a sweep: lets go of each value that no element named, and lets
        /// twice what is left come before the next sweep.
        pub fn forgetUnnamed(interned: *Self, gpa: Allocator) void {
            var i: usize = 0;
            while (i < interned.held.items.len) {
                if (interned.held.items[i].is_named) {
                    i += 1;
                } else {
                    interned.release(gpa, interned.held.swapRemove(i));
                }
            }
            interned.limit = @max(least_limit, 2 * interned.held.items.len);
            while (interned.spares.items.len > interned.limit) interned.spares.pop().?.promote(gpa).deinit();
        }

        /// Frees `held`, or keeps its room for a next copy.
        fn release(interned: *Self, gpa: Allocator, held: Held) void {
            if (!held.is_copy or interned.spares.items.len >= interned.limit) return held.deinit(gpa);
            interned.spares.ensureUnusedCapacity(gpa, 1) catch return held.deinit(gpa);
            var arena = held.roomOf().promote(gpa);
            _ = arena.reset(.retain_capacity);
            interned.spares.appendAssumeCapacity(arena.state);
        }
    };
}
