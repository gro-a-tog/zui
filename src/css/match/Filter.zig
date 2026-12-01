//! The keys of the ancestors of the element being matched: their tags, ids,
//! classes and attribute names. An entry that needs a key on an ancestor
//! which no ancestor has is rejected with no check.
//!
//! It is Blink's `SelectorFilter` (`blink/core/css/selector_filter.h`): one
//! hash, a set of 8,192 bits, and the bits that each ancestor set kept on a
//! stack, so that leaving the ancestor clears them. A bit set by two keys
//! stays set until the ancestor that set it first is left, so the filter
//! may let an entry through that no ancestor fits, and never rejects one
//! that some ancestor does.
//!
//! The bits are a `std.bit_set.Dynamic` from std/bit_set.zig, allocated at
//! the first push and kept, and the stacks are lists that keep their
//! capacity, as the probe of the design keeps them
//! (`.audit/probes/css-engine/match.zig`). The probe used a
//! `std.bit_set.Static`, whose `isSet` takes the set by value, and a set of
//! 8,192 bits is a kilobyte to copy at every test: those copies were a fifth
//! of the instructions of matching the class sheet with the filter.
//! `Dynamic` passes a pointer and a length.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Index = @import("Index.zig");
const Tape = @import("../../Tape.zig");
const Filter = @This();

/// Empty until the first push.
bits: std.bit_set.Dynamic = .{},
/// The bits that an ancestor set and that were clear before it.
set_bits: std.ArrayList(u16) = .empty,
/// For each ancestor in the filter, where its bits start in `set_bits`.
marks: std.ArrayList(u32) = .empty,

pub fn deinit(filter: *Filter, gpa: Allocator) void {
    filter.bits.deinit(gpa);
    filter.set_bits.deinit(gpa);
    filter.marks.deinit(gpa);
    filter.* = undefined;
}

/// Leaves every ancestor.
pub fn clear(filter: *Filter) void {
    for (filter.set_bits.items) |bit| filter.bits.unset(bit);
    filter.set_bits.clearRetainingCapacity();
    filter.marks.clearRetainingCapacity();
}

/// Enters an ancestor that declares `declared` and has the id `id`.
pub fn push(filter: *Filter, gpa: Allocator, declared: Tape.Declared, id: Tape.Id) Allocator.Error!void {
    if (filter.bits.bit_length == 0) filter.bits = try .initEmpty(gpa, Index.filter_bits);
    try filter.marks.append(gpa, @intCast(filter.set_bits.items.len));
    try filter.set_bits.ensureUnusedCapacity(gpa, 2 + declared.classes.len + declared.attributes.len);
    if (declared.tag != .none) filter.insert(@backingInt(declared.tag));
    if (id != .none) filter.insert(@backingInt(id));
    for (declared.classes) |class| filter.insert(@backingInt(class));
    for (declared.attributes) |attribute| filter.insert(@backingInt(attribute.name));
}

fn insert(filter: *Filter, atom: u64) void {
    const bit = Index.filterBit(atom);
    if (filter.bits.isSet(bit)) return;
    filter.bits.set(bit);
    filter.set_bits.appendAssumeCapacity(bit);
}

/// Leaves the ancestor entered last.
pub fn pop(filter: *Filter) void {
    const mark = filter.marks.pop().?;
    for (filter.set_bits.items[mark..]) |bit| filter.bits.unset(bit);
    filter.set_bits.shrinkRetainingCapacity(mark);
}

/// Whether some ancestor may have every key that `entry` needs on one.
pub fn mayMatch(filter: *const Filter, entry: *const Index.Entry) bool {
    // Nothing was pushed: there are no ancestors.
    if (filter.bits.bit_length == 0) return entry.ancestor_len == 0;
    for (entry.ancestors[0..entry.ancestor_len]) |bit| {
        if (!filter.bits.isSet(bit)) return false;
    }
    return true;
}

test "leaving an ancestor clears the bits it set, and not those an outer one set" {
    const gpa = std.testing.allocator;
    var filter: Filter = .{};
    defer filter.deinit(gpa);
    const card = Tape.Class.named("card");
    const title = Tape.Class.named("title");
    var entry: Index.Entry = .{ .rule = 0, .selector = 0, .ancestor_len = 2 };
    entry.ancestors[0] = Index.filterBit(@backingInt(card));
    entry.ancestors[1] = Index.filterBit(@backingInt(title));

    try filter.push(gpa, .{ .classes = &.{card} }, .none);
    try std.testing.expect(!filter.mayMatch(&entry));
    try filter.push(gpa, .{ .classes = &.{ card, title } }, .named("x"));
    try std.testing.expect(filter.mayMatch(&entry));
    filter.pop();
    try std.testing.expect(!filter.mayMatch(&entry));
    try std.testing.expect(filter.bits.isSet(entry.ancestors[0]));
    filter.clear();
    try std.testing.expectEqual(0, filter.bits.count());
}
