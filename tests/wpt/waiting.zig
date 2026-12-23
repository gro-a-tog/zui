//! The list of tests that wait for a feature: blocks apart by a blank line,
//! each a reason in `#` lines and the paths of the tests that wait for it.

const std = @import("std");
const Writer = std.Io.Writer;

/// Writes `list` to `w` without the paths that `passes`, which is sorted,
/// holds, and without the reason of a block that has no other path.
pub fn write(list: []const u8, passes: []const []const u8, w: *Writer) Writer.Error!void {
    var blocks = std.mem.tokenizeSequence(u8, std.mem.trimEnd(u8, list, "\n"), "\n\n");
    var is_first = true;
    while (blocks.next()) |block| {
        if (isDone(block, passes)) continue;
        if (!is_first) try w.writeByte('\n');
        is_first = false;
        var lines = std.mem.tokenizeScalar(u8, block, '\n');
        while (lines.next()) |line| if (!isPass(line, passes)) try w.print("{s}\n", .{line});
    }
}

/// Whether `block` names a test and every test it names passes.
fn isDone(block: []const u8, passes: []const []const u8) bool {
    var lines = std.mem.tokenizeScalar(u8, block, '\n');
    var is_done = false;
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        if (!isPass(line, passes)) return false;
        is_done = true;
    }
    return is_done;
}

fn isPass(line: []const u8, passes: []const []const u8) bool {
    return std.sort.binarySearch([]const u8, passes, std.mem.trim(u8, line, " \t\r"), struct {
        fn order(key: []const u8, item: []const u8) std.math.Order {
            return std.mem.order(u8, key, item);
        }
    }.order) != null;
}

test "a test that passes leaves the list, and the last of its block takes the reason along" {
    const list =
        \\# What the list is.
        \\
        \\# Waits for one.
        \\a.html
        \\b.html
        \\
        \\# Waits for two.
        \\c.html
        \\
        \\# Waits for three.
        \\d.html
        \\
    ;
    var buffer: [256]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try write(list, &.{ "a.html", "c.html", "e.html" }, &w);
    try std.testing.expectEqualStrings(
        \\# What the list is.
        \\
        \\# Waits for one.
        \\b.html
        \\
        \\# Waits for three.
        \\d.html
        \\
    , w.buffered());

    w = .fixed(&buffer);
    try write(list, &.{}, &w);
    try std.testing.expectEqualStrings(list, w.buffered());
}
