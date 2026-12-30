//! Which entries of a table that names them by index nothing has any more. An
//! entry keeps its index and its value until a new value takes it over, so
//! that a value which comes back finds itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Vacancies = @This();

/// A bit for each entry that the table had at the last sweep. Past
/// `beginSweep` the vacant ones are those that nothing named yet.
vacant: std.bit_set.Dynamic = .{},
count: usize = 0,

pub const none: Vacancies = .{};

pub fn deinit(vacancies: *Vacancies, gpa: Allocator) void {
    vacancies.vacant.deinit(gpa);
    vacancies.* = undefined;
}

/// Starts a sweep of a table of `len` entries. The caller then calls `name`
/// for each that something has, and ends it with `endSweep`.
pub fn beginSweep(vacancies: *Vacancies, gpa: Allocator, len: usize) Allocator.Error!void {
    try vacancies.vacant.resize(gpa, len, true);
    vacancies.vacant.setAll();
}

/// Says that something has the entry at `index`.
pub fn name(vacancies: *Vacancies, index: usize) void {
    vacancies.vacant.unset(index);
}

pub fn endSweep(vacancies: *Vacancies) void {
    vacancies.count = vacancies.vacant.count();
}

/// Whether the entry at `index` waits for a new value.
pub fn isVacant(vacancies: *const Vacancies, index: usize) bool {
    return index < vacancies.vacant.bit_length and vacancies.vacant.isSet(index);
}

/// Gives the entry at `index` back to its own value, which came again.
pub fn restore(vacancies: *Vacancies, index: usize) void {
    if (vacancies.count == 0 or !vacancies.isVacant(index)) return;
    vacancies.vacant.unset(index);
    vacancies.count -= 1;
}

/// The index of a vacant entry, which is then the caller's, or null when the
/// table has none.
pub fn take(vacancies: *Vacancies) ?usize {
    if (vacancies.count == 0) return null;
    vacancies.count -= 1;
    return vacancies.vacant.toggleFirstSet().?;
}

/// Lets go of every entry of a table that was cleared.
pub fn clear(vacancies: *Vacancies) void {
    vacancies.vacant.unsetAll();
    vacancies.count = 0;
}

const testing = std.testing;

test Vacancies {
    const gpa = testing.allocator;
    var vacancies: Vacancies = .none;
    defer vacancies.deinit(gpa);
    try testing.expectEqual(null, vacancies.take());

    try vacancies.beginSweep(gpa, 70);
    for (0..70) |i| if (i != 3 and i != 5 and i != 69) vacancies.name(i);
    vacancies.endSweep();
    try testing.expectEqual(3, vacancies.count);
    try testing.expect(vacancies.isVacant(3) and !vacancies.isVacant(4) and !vacancies.isVacant(70));

    vacancies.restore(5);
    vacancies.restore(4);
    try testing.expectEqual(3, vacancies.take().?);
    try testing.expectEqual(69, vacancies.take().?);
    try testing.expectEqual(null, vacancies.take());

    // A sweep of a table that grew finds the new entries too.
    try vacancies.beginSweep(gpa, 71);
    for (0..70) |i| vacancies.name(i);
    vacancies.endSweep();
    try testing.expectEqual(70, vacancies.take().?);
}
