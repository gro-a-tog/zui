//! UAX #9 against the annex's own test files, `BidiTest.txt` and
//! `BidiCharacterTest.txt`, every line of both.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const bidi = @import("../bidi.zig");
const Base = bidi.Base;
const Class = bidi.Class;
const Level = bidi.Level;
const Scratch = bidi.Scratch;

const class_names: std.StaticStringMap(Class) = .initComptime(.{
    .{ "L", .left_to_right },            .{ "R", .right_to_left },              .{ "AL", .right_to_left_arabic },
    .{ "EN", .european_number },         .{ "ES", .european_number_separator }, .{ "ET", .european_number_terminator },
    .{ "AN", .arabic_number },           .{ "CS", .common_number_separator },   .{ "NSM", .nonspacing_mark },
    .{ "BN", .boundary_neutral },        .{ "B", .paragraph_separator },        .{ "S", .segment_separator },
    .{ "WS", .whitespace },              .{ "ON", .other_neutrals },            .{ "LRE", .left_to_right_embedding },
    .{ "LRO", .left_to_right_override }, .{ "RLE", .right_to_left_embedding },  .{ "RLO", .right_to_left_override },
    .{ "PDF", .pop_directional_format }, .{ "LRI", .left_to_right_isolate },    .{ "RLI", .right_to_left_isolate },
    .{ "FSI", .first_strong_isolate },   .{ "PDI", .pop_directional_isolate },
});

/// The text of one of the annex's test files, which the repository keeps
/// compressed with xz.
fn testFile(gpa: Allocator, comptime name: []const u8) ![]u8 {
    var input: std.Io.Reader = .fixed(@embedFile(name ++ ".xz"));
    var decompress: std.compress.xz.Decompress = try .init(&input, gpa, &.{});
    defer decompress.deinit();
    return decompress.reader.allocRemaining(gpa, .unlimited);
}

/// Checks the version the first line of a test file names against
/// `bidi.unicode_version`, as `# BidiTest-18.0.0.txt` names it.
fn expectVersion(file: []const u8, comptime name: []const u8) !void {
    const first = file[0 .. std.mem.findScalar(u8, file, '\n') orelse file.len];
    var buffer: [64]u8 = undefined;
    const expected = try std.mem.print(&buffer, "# {s}-{d}.{d}.{d}.txt", .{ name, bidi.unicode_version.major, bidi.unicode_version.minor, bidi.unicode_version.patch });
    try testing.expectEqualStrings(expected, first);
}

/// The levels and the visual order a test expects, as the files write them:
/// a level, or `x` for a unit X9 removes, and the indexes left to right.
const Expected = struct {
    levels: std.ArrayList(?Level) = .empty,
    order: std.ArrayList(u32) = .empty,
    /// The levels of the units of a line that X9 leaves, and their indexes,
    /// which `matches` keeps for their capacity.
    kept: std.ArrayList(Level) = .empty,
    indexes: std.ArrayList(u32) = .empty,

    fn deinit(expected: *Expected, gpa: Allocator) void {
        expected.levels.deinit(gpa);
        expected.order.deinit(gpa);
        expected.kept.deinit(gpa);
        expected.indexes.deinit(gpa);
    }

    fn parseLevels(expected: *Expected, gpa: Allocator, field: []const u8) !void {
        expected.levels.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, field, " \t");
        while (tokens.next()) |token| {
            try expected.levels.append(gpa, if (std.mem.eql(u8, token, "x")) null else try std.fmt.parseInt(Level, token, 10));
        }
    }

    fn parseOrder(expected: *Expected, gpa: Allocator, field: []const u8) !void {
        expected.order.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, field, " \t");
        while (tokens.next()) |token| try expected.order.append(gpa, try std.fmt.parseInt(u32, token, 10));
    }

    /// Applies L1 and L2 to the paragraph `scratch` holds as one line, as
    /// the test files do, and tells whether the levels and the order are
    /// those expected.
    fn matches(expected: *Expected, gpa: Allocator, scratch: *Scratch, paragraph: Level) !bool {
        const n = scratch.original.items.len;
        if (expected.levels.items.len != n) return false;
        const line = scratch.levels.items;
        bidi.lineLevels(scratch.original.items, paragraph, line);
        expected.kept.clearRetainingCapacity();
        expected.indexes.clearRetainingCapacity();
        // The order leaves out the removed units.
        for (expected.levels.items, line, 0..) |wanted, level, i| {
            const is_removed = scratch.isRemoved(i);
            if (wanted != if (is_removed) null else level) return false;
            if (is_removed) continue;
            try expected.kept.append(gpa, level);
            try expected.indexes.append(gpa, @intCast(i));
        }
        try scratch.order.resize(gpa, expected.kept.items.len);
        bidi.reorder(expected.kept.items, scratch.order.items);
        if (scratch.order.items.len != expected.order.items.len) return false;
        for (scratch.order.items, expected.order.items) |at, wanted| {
            if (expected.indexes.items[at] != wanted) return false;
        }
        return true;
    }
};

// Each data line of `BidiTest.txt` is a list of classes and the paragraph
// directions it holds for, under the levels and the order of the `@Levels`
// and `@Reorder` lines before it.
test "BidiTest.txt" {
    const gpa = testing.allocator;
    const file = try testFile(gpa, "BidiTest.txt");
    defer gpa.free(file);
    try expectVersion(file, "BidiTest");

    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var expected: Expected = .{};
    defer expected.deinit(gpa);
    var classes: std.ArrayList(Class) = .empty;
    defer classes.deinit(gpa);

    var tests: usize = 0;
    var failures: usize = 0;
    var lines = std.mem.splitScalar(u8, file, '\n');
    var line_number: usize = 0;
    while (lines.next()) |line| {
        line_number += 1;
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.cutPrefix(u8, line, "@Levels:")) |rest| {
            try expected.parseLevels(gpa, rest);
            continue;
        }
        if (std.mem.cutPrefix(u8, line, "@Reorder:")) |rest| {
            try expected.parseOrder(gpa, rest);
            continue;
        }
        if (line[0] == '@') continue;
        const semicolon = std.mem.findScalar(u8, line, ';') orelse return error.MalformedLine;
        classes.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, line[0..semicolon], " \t");
        while (tokens.next()) |token| try classes.append(gpa, class_names.get(token) orelse return error.UnknownClass);
        const bitset = try std.fmt.parseInt(u8, std.mem.trim(u8, line[semicolon + 1 ..], " \t"), 16);
        for ([_]struct { u8, Base }{ .{ 1, .auto }, .{ 2, .left_to_right }, .{ 4, .right_to_left } }) |entry| {
            if (bitset & entry[0] == 0) continue;
            tests += 1;
            const paragraph = try bidi.resolveClasses(gpa, &scratch, classes.items, entry[1]);
            if (!try expected.matches(gpa, &scratch, paragraph)) {
                failures += 1;
                if (failures <= 20) std.debug.print("BidiTest.txt:{d}: {s} ({t})\n", .{ line_number, line, entry[1] });
            }
        }
    }
    if (failures != 0) {
        std.debug.print("BidiTest.txt: {d} of {d} tests fail\n", .{ failures, tests });
        return error.TestUnexpectedResult;
    }
    // The 18.0.0 file holds this many tests, a line for each paragraph
    // direction it names, so that a truncated copy cannot pass.
    try testing.expectEqual(bidi_test_count, tests);
}

/// How many tests `BidiTest.txt` holds: one for each paragraph direction
/// that each data line names.
const bidi_test_count = 770241;

// Each line of `BidiCharacterTest.txt` is a list of code points, a
// paragraph direction, the paragraph's level, the levels and the order.
test "BidiCharacterTest.txt" {
    const gpa = testing.allocator;
    const file = try testFile(gpa, "BidiCharacterTest.txt");
    defer gpa.free(file);
    try expectVersion(file, "BidiCharacterTest");

    var scratch: Scratch = .empty;
    defer scratch.deinit(gpa);
    var expected: Expected = .{};
    defer expected.deinit(gpa);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    var levels: std.ArrayList(Level) = .empty;
    defer levels.deinit(gpa);

    var tests: usize = 0;
    var failures: usize = 0;
    var lines = std.mem.splitScalar(u8, file, '\n');
    var line_number: usize = 0;
    while (lines.next()) |line| {
        line_number += 1;
        if (line.len == 0 or line[0] == '#') continue;
        tests += 1;
        var fields = std.mem.splitScalar(u8, line, ';');
        const code_points = fields.next() orelse return error.MalformedLine;
        const direction = fields.next() orelse return error.MalformedLine;
        const paragraph_field = fields.next() orelse return error.MalformedLine;
        try expected.parseLevels(gpa, fields.next() orelse return error.MalformedLine);
        try expected.parseOrder(gpa, fields.next() orelse return error.MalformedLine);

        bytes.clearRetainingCapacity();
        var tokens = std.mem.tokenizeAny(u8, code_points, " \t");
        while (tokens.next()) |token| {
            var encoded: [4]u8 = undefined;
            const len = try std.unicode.utf8Encode(try std.fmt.parseInt(u21, token, 16), &encoded);
            try bytes.appendSlice(gpa, encoded[0..len]);
        }
        const base: Base = switch (try std.fmt.parseInt(u8, direction, 10)) {
            0 => .left_to_right,
            1 => .right_to_left,
            else => .auto,
        };
        // `resolve` skips the rules for a paragraph whose levels are all 0,
        // so the levels it leaves must be all 0 where it does. The check
        // reads what the rules leave in the scratch, so they run in full.
        const quick = try bidi.resolve(gpa, &scratch, bytes.items, base, &.{}, &levels);
        const is_quick_right = levels.items.len != 0 or for (expected.levels.items) |level| {
            if (level != null and level != 0) break false;
        } else true;
        try bidi.loadUnits(gpa, &scratch, bytes.items, &.{});
        const paragraph = try bidi.resolveUnits(gpa, &scratch, base);
        const is_pass = is_quick_right and quick == paragraph and
            paragraph == try std.fmt.parseInt(Level, paragraph_field, 10) and
            try expected.matches(gpa, &scratch, paragraph);
        if (!is_pass) {
            failures += 1;
            if (failures <= 20) std.debug.print("BidiCharacterTest.txt:{d}: {s}\n", .{ line_number, line });
        }
    }
    if (failures != 0) {
        std.debug.print("BidiCharacterTest.txt: {d} of {d} tests fail\n", .{ failures, tests });
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(bidi_character_test_count, tests);
}

/// How many lines of tests `BidiCharacterTest.txt` holds.
const bidi_character_test_count = 91707;
