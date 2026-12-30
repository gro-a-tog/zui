//! The marks that the lines of a `LineCache` name by an index of two bytes, such
//! as the hyphens their rows end in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("../text.zig");
const Vacancies = @import("../Vacancies.zig");
const LineCache = @import("LineCache.zig");
const wrap = @import("wrap.zig");

/// Marks by `Key`. The field `field` of a line names one by its index plus one,
/// or is 0 for none. A mark that no line of the cache names any more gives its
/// index to a new one.
pub fn LineMarks(comptime Key: type, comptime field: []const u8) type {
    return struct {
        entries: std.array_hash_map.Auto(Key, wrap.Ellipsis) = .empty,
        vacancies: Vacancies = .none,
        /// How many marks it holds before it looks for those that no line names.
        limit: usize = least_limit,
        /// How many marks a line can tell apart.
        capacity: usize = std.math.maxInt(@FieldType(LineCache.Line, field)),

        const Marks = @This();
        const least_limit = 256;

        pub const empty: Marks = .{};

        pub fn deinit(marks: *Marks, gpa: Allocator) void {
            for (marks.entries.values()) |mark| gpa.free(mark.glyphs);
            marks.entries.deinit(gpa);
            marks.vacancies.deinit(gpa);
            marks.* = undefined;
        }

        /// Frees every mark. The caller lets go of every line that names one.
        pub fn clearRetainingCapacity(marks: *Marks, gpa: Allocator) void {
            for (marks.entries.values()) |mark| gpa.free(mark.glyphs);
            marks.entries.clearRetainingCapacity();
            marks.vacancies.clear();
        }

        /// The index of the mark of `key`, or null for one it does not hold.
        pub fn find(marks: *Marks, key: Key) ?usize {
            const index = marks.entries.getIndex(key) orelse return null;
            marks.vacancies.restore(index);
            return index;
        }

        /// Makes room for one new mark. Past the most marks that a line can tell
        /// apart, it evicts the half of `lines` used longest ago.
        pub fn ensureUnusedCapacity(marks: *Marks, gpa: Allocator, lines: *LineCache) Allocator.Error!void {
            if (marks.vacancies.count != 0) return;
            const len = marks.entries.count();
            if (len >= marks.limit) {
                try marks.sweep(gpa, lines);
                while (marks.vacancies.count == 0 and len >= marks.capacity) {
                    lines.shrinkRetainingCapacity(gpa, lines.count() / 2);
                    try marks.sweep(gpa, lines);
                }
                marks.limit = @min(marks.capacity, @max(least_limit, 2 * (len - marks.vacancies.count)));
                if (marks.vacancies.count != 0) return;
            }
            try marks.entries.ensureUnusedCapacity(gpa, 1);
        }

        /// Keeps `mark` as that of `key`, which it does not hold, and returns its
        /// index. The glyphs of `mark` are then its own. Asserts that there is room.
        pub fn putAssumeCapacity(marks: *Marks, gpa: Allocator, key: Key, mark: wrap.Ellipsis) usize {
            const index = marks.vacancies.take() orelse {
                marks.entries.putAssumeCapacityNoClobber(key, mark);
                return marks.entries.count() - 1;
            };
            const held = &marks.entries.values()[index];
            gpa.free(held.glyphs);
            held.* = mark;
            marks.entries.setKey(index, key);
            return index;
        }

        /// Finds the marks that no line of `lines` names.
        fn sweep(marks: *Marks, gpa: Allocator, lines: *const LineCache) Allocator.Error!void {
            try marks.vacancies.beginSweep(gpa, marks.entries.count());
            var slots = lines.index.valueIterator();
            while (slots.next()) |slot| {
                const named = @field(lines.slots.items[slot.*], field);
                if (named != 0) marks.vacancies.name(named - 1);
            }
            marks.vacancies.endSweep();
        }
    };
}

const testing = std.testing;

/// Puts a line of `bytes` in `lines`.
fn testLine(lines: *LineCache, bytes: []const u8) !*LineCache.Line {
    const ref = try lines.insert(testing.allocator, .init(bytes, .{}, 1024, LineCache.font_line_height, 0), bytes, .{
        .glyphs = &.{},
        .breaks = &.{.{ .glyph = 0, .x = 0, .content_end = 0, .mandatory = true }},
        .metrics = .{ .ascent = 12, .descent = 4, .line_gap = 0 },
    });
    return lines.at(ref);
}

/// Gives the line of `bytes` the mark of `key`, one glyph wide `key`.
fn testMark(marks: *LineMarks(u32, "hyphen_mark"), lines: *LineCache, key: u32) !usize {
    const gpa = testing.allocator;
    const line = try testLine(lines, std.mem.asBytes(&key));
    const index = marks.find(key) orelse index: {
        try marks.ensureUnusedCapacity(gpa, lines);
        const glyphs = try gpa.dupe(text.ShapedGlyph, &.{.{ .glyph = 1, .font = @fromBackingInt(0), .x = 0, .y = 0, .advance = @floatFromInt(key), .cluster = 0 }});
        break :index marks.putAssumeCapacity(gpa, key, .fromGlyphs(glyphs));
    };
    line.hyphen_mark = @intCast(index + 1);
    return index;
}

test LineMarks {
    const gpa = testing.allocator;
    var lines: LineCache = .init(1 << 20);
    defer lines.deinit(gpa);
    var marks: LineMarks(u32, "hyphen_mark") = .{ .limit = 4 };
    defer marks.deinit(gpa);

    for (0..4) |key| try testing.expectEqual(key, try testMark(&marks, &lines, @intCast(key)));
    // The lines of the last two marks stay.
    lines.shrinkRetainingCapacity(gpa, 2);
    try testing.expectEqual(0, try testMark(&marks, &lines, 10));
    try testing.expectEqual(null, marks.find(0));
    // A mark that comes back before another took its place finds itself.
    try testing.expectEqual(1, marks.find(1).?);
    try testing.expectEqual(4, try testMark(&marks, &lines, 11));
    for ([_]u32{ 10, 1, 2, 3, 11 }, marks.entries.values()) |key, mark| try testing.expectEqual(@as(f32, @floatFromInt(key)), mark.width);
}

test "past the most marks that lines can tell apart, the lines used longest ago go" {
    const gpa = testing.allocator;
    var lines: LineCache = .init(1 << 20);
    defer lines.deinit(gpa);
    var marks: LineMarks(u32, "hyphen_mark") = .{ .limit = 8, .capacity = 8 };
    defer marks.deinit(gpa);
    for (0..100) |key| {
        const index = try testMark(&marks, &lines, @intCast(key));
        try testing.expect(index < 8);
        try testing.expectEqual(@as(f32, @floatFromInt(key)), marks.entries.values()[index].width);
    }
    try testing.expectEqual(8, marks.entries.count());
    try testing.expect(lines.count() >= 4);
}
