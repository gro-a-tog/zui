//! The checks of web-platform-tests' pages about values that zui passes, as
//! `tests/wpt/value-passes.txt` holds them: a line for each page, sorted by
//! path, with a key of four letters for the name of each check that passes,
//! such as `css/css-color/a.html: Ab3_ x-9Q`. A check keeps its key while the
//! page keeps its name, so the lines of two branches join as sets do. Modelled
//! on std/zig/WindowsSdk.zig's reader of one line at a time and on
//! std/hash/crc.zig, whose checksum of a name is the same in every version of
//! Zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Record = @This();

pages: std.array_hash_map.String(Passes) = .empty,

/// The checks of a page that pass.
pub const Passes = std.array_hash_map.Auto(Key, void);

pub const Key = [4]u8;

/// The key of the check that upstream names `name`.
pub fn keyOf(name: []const u8) Key {
    var bytes: [3]u8 = undefined;
    std.mem.writeInt(u24, &bytes, std.hash.crc.@"CRC-24/OPENPGP".hash(name), .big);
    var key: Key = undefined;
    _ = std.base64.url_safe_no_pad.Encoder.encode(&key, &bytes);
    return key;
}

pub const header =
    \\# The checks of the pages of web-platform-tests about values that zui
    \\# passes: a page a line, with a key made of the name of each check.
    \\# `zig build wpt` fails on each that no longer passes, and
    \\# `zig build wpt -Dwpt-gains` adds what newly passes.
    \\
;

/// Reads `bytes`, which must outlive the record. All of it lives in `arena`.
pub fn parse(arena: Allocator, bytes: []const u8) (Allocator.Error || error{MalformedRecord})!Record {
    var record: Record = .{};
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const colon = std.mem.findScalarLast(u8, line, ':') orelse return error.MalformedRecord;
        var passes: Passes = .empty;
        var keys = std.mem.tokenizeScalar(u8, line[colon + 1 ..], ' ');
        while (keys.next()) |key| {
            if (key.len != @typeInfo(Key).array.len) return error.MalformedRecord;
            try passes.put(arena, key[0..4].*, {});
        }
        try record.pages.put(arena, line[0..colon], passes);
    }
    return record;
}

/// Adds the checks of `passes` to those of the page at `path`, and returns how
/// many are new.
pub fn add(record: *Record, arena: Allocator, path: []const u8, passes: *const Passes) Allocator.Error!usize {
    const entry = try record.pages.getOrPut(arena, path);
    if (!entry.found_existing) entry.value_ptr.* = .empty;
    const before = entry.value_ptr.count();
    for (passes.keys()) |key| try entry.value_ptr.put(arena, key, {});
    return entry.value_ptr.count() - before;
}

/// Writes the pages that pass a check by path, and the checks of each by key.
pub fn write(record: *Record, w: *Io.Writer) Io.Writer.Error!void {
    record.pages.sort(struct {
        paths: []const []const u8,
        pub fn lessThan(by: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, by.paths[a], by.paths[b]);
        }
    }{ .paths = record.pages.keys() });
    try w.writeAll(header);
    for (record.pages.keys(), record.pages.values()) |path, *passes| {
        if (passes.count() == 0) continue;
        passes.sort(struct {
            keys: []const Key,
            pub fn lessThan(by: @This(), a: usize, b: usize) bool {
                return std.mem.lessThan(u8, &by.keys[a], &by.keys[b]);
            }
        }{ .keys = passes.keys() });
        try w.print("{s}:", .{path});
        for (passes.keys()) |key| try w.print(" {s}", .{key});
        try w.writeAll("\n");
    }
}

test Record {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var record: Record = try .parse(arena, "# text\nb.html: Ab3_ 0-aa\na.html: zzzz\nc.html:\n");
    try std.testing.expectEqual(3, record.pages.count());
    try std.testing.expect(record.pages.get("b.html").?.contains("Ab3_".*));
    try std.testing.expect(!record.pages.get("b.html").?.contains("zzzz".*));
    var more: Passes = .empty;
    for ([_]Key{ "Ab3_".*, "1111".* }) |key| try more.put(arena, key, {});
    try std.testing.expectEqual(1, try record.add(arena, "b.html", &more));
    var out: Io.Writer.Allocating = .init(arena);
    try record.write(&out.writer);
    try std.testing.expectEqualStrings(header ++ "a.html: zzzz\nb.html: 0-aa 1111 Ab3_\n", out.written());
    for ([_][]const u8{ "a.html Ab3_", "a.html: Ab3" }) |text| try std.testing.expectError(error.MalformedRecord, parse(arena, text));
}

test keyOf {
    // The checksum of RFC 9580 §6.1, whose bytes are 21 CF 02.
    try std.testing.expectEqualStrings("Ic8C", &keyOf("123456789"));
}
