//! Times a hover across 1,000 elements of a sheet with `:hover` rules on
//! the testing backend, for the recipe of lane css-invalidate. Built with
//! `-Doptimize=ReleaseFast`, the test moves the pointer onto each of 1,000
//! items in turn, one round to warm up and then five, and writes one line
//! of JSON for each round and sheet to `zig-out/css-invalidate-hover.jsonl`:
//! the mean and the median time of a move and the frame after it. In any
//! other mode it is skipped, since a debug build times nothing a user runs.
//!
//! The sheets are those of `.audit/probes/css-invalidate/look.css` and
//! `layout.css`, which the probe's page for Electron and WebKitGTK reads,
//! and the tree is the page's: 40 rows of 25 items.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const testing = std.testing;
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

const base = ".page { padding: 10px; gap: 2px } .row { flex-direction: row; gap: 4px } .item { width: 24px; height: 12px; background-color: #d1d5db }";

/// Each sheet by its name: a hover rule that only colors, which rewrites a
/// look, and one that changes padding too, which restyles and lays out.
const sheets = [_]struct { []const u8, []const u8 }{
    .{ "look", base ++ " .item:hover { background-color: #2563eb }" },
    .{ "layout", base ++ " .item:hover { padding: 3px; background-color: #2563eb }" },
};

const rows = 40;
const columns = 25;

const Grid = struct {
    pub const Props = struct {};

    pub fn render(_: *Grid, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        for (0..rows) |r| {
            const row = ui.open(.{ .id = .index(r), .classes = &.{.named("row")} });
            defer ui.close(row);
            for (0..columns) |c| ui.close(ui.open(.{ .id = .index(c), .classes = &.{.named("item")} }));
        }
    }
};

/// The middle of item `i`, in the page's pixels.
fn middleOf(i: usize) @import("../../geometry.zig").Point {
    const r: f32 = @floatFromInt(i / columns);
    const c: f32 = @floatFromInt(i % columns);
    return .{ .x = 10 + (c * 28) + 12, .y = 10 + (r * 14) + 6 };
}

test "time a hover across 1000 elements of a sheet with hover rules" {
    if (builtin.mode != .fast) return error.SkipZigTest;
    const gpa = testing.allocator;
    const io = testing.io;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const times = try gpa.alloc(u64, rows * columns);
    defer gpa.free(times);
    for (0..6) |round| {
        for (sheets) |sheet| {
            var window: TestWindow = try .init(gpa, io, Grid, .{}, .{ .sheet = sheet[1] });
            defer window.deinit();
            try window.frame();
            for (times, 0..) |*time, i| {
                const started = Io.Clock.awake.now(io);
                try window.dispatch(.{ .pointer_move = middleOf(i) });
                try window.frame();
                time.* = @intCast(started.durationTo(Io.Clock.awake.now(io)).toNanoseconds());
            }
            // The pointer ends on the last item, and no body ran past the
            // first frame.
            try testing.expectEqual(0, window.core.stats.views_rendered);
            if (round == 0) continue;
            var total: u64 = 0;
            for (times) |time| total += time;
            std.mem.sort(u64, times, {}, std.sort.asc(u64));
            try out.writer.print("{{\"side\":\"zui\",\"sheet\":\"{s}\",\"round\":{d},\"moves\":{d},\"mean_us\":{d:.2},\"median_us\":{d:.2}}}\n", .{
                sheet[0],
                round,
                times.len,
                @as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(times.len)) / 1000,
                @as(f64, @floatFromInt(times[times.len / 2])) / 1000,
            });
        }
    }
    const cwd: Io.Dir = .cwd();
    try cwd.createDirPath(io, "zig-out");
    try cwd.writeFile(io, .{ .sub_path = "zig-out/css-invalidate-hover.jsonl", .data = out.written() });
}
