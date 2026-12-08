//! A sheet that a window reads at run time from a file, and reads again
//! when the file changes, so that a person who edits the sheet sees the
//! window restyle with no body run.
//!
//! The file is watched through `std.Io`: `poll` asks for its size, inode
//! and time of change, as `std.Build.Cache.File.Stat` fingerprints a file
//! (std/Build/Cache.zig), and reads it again only when one of them differs.
//! A text that differs from the one the window has goes to `setSheet`,
//! which restyles every view and runs no body. A text that is not valid CSS
//! changes nothing, so the window keeps the last good sheet, and `failure`
//! keeps the error and the line it is on until a later text parses.
//!
//! It owns the texts it read and frees them with `deinit(gpa)`, as the
//! unmanaged containers of std do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Diagnostics = @import("../css/Diagnostics.zig");
const SheetFile = @This();

/// The directory `path` is in, or the working directory's handle for a
/// path that is absolute or relative to it.
dir: Io.Dir,
/// The caller's, which outlives the watch.
path: []const u8,
/// What the window's sheet was made from: the text of the last read that
/// parsed.
text: [:0]const u8 = "",
/// What `poll` saw of the file the last time it read it, or null before
/// the first read.
seen: ?Stat = null,
/// Why the last text read did not parse, while it is the file's text.
failure: ?Failure = null,
/// How many times a changed text restyled the window.
reloads: u32 = 0,
/// When `poll` next asks about the file, on the awake clock.
deadline: ?Io.Timestamp = null,

/// How often `poll` asks about the file.
pub const interval: Io.Duration = .fromMilliseconds(250);

/// The largest sheet the watch reads.
pub const limit: Io.Limit = .limited(16 << 20);

/// What `poll` compares to tell that the file changed, as
/// `std.Build.Cache.File.Stat` holds it.
pub const Stat = struct {
    size: u64,
    inode: Io.File.INode,
    mtime: Io.Timestamp,

    pub fn init(stat: Io.File.Stat) Stat {
        return .{ .size = stat.size, .inode = stat.inode, .mtime = stat.mtime };
    }

    pub fn eql(a: Stat, b: Stat) bool {
        return a.size == b.size and a.inode == b.inode and a.mtime.nanoseconds == b.mtime.nanoseconds;
    }
};

/// A text of the file that is not valid CSS, and why.
pub const Failure = struct {
    /// The text, which `diagnostics.source` points into.
    text: [:0]const u8,
    diagnostics: Diagnostics,

    /// The line of the error, counting from 1.
    pub fn line(failure: *const Failure) usize {
        return failure.diagnostics.location().line;
    }

    /// Writes `path:line:column: message`, as the compiler writes an error.
    pub fn format(failure: *const Failure, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{f}", .{&failure.diagnostics});
    }
};

/// What a call of `poll` or `load` did.
pub const Outcome = enum {
    /// The file is as it was, or holds the text the window has.
    same,
    /// A new text restyled the window.
    reloaded,
    /// A new text is not valid CSS, and the window keeps the sheet it had.
    failed,
};

/// Watches the file at `path`, relative to `dir`. Nothing is read until
/// `load` or `poll`.
pub fn init(dir: Io.Dir, path: []const u8) SheetFile {
    return .{ .dir = dir, .path = path };
}

pub fn deinit(file: *SheetFile, gpa: Allocator) void {
    if (file.text.len != 0) gpa.free(file.text);
    if (file.failure) |failure| gpa.free(failure.text);
    file.* = undefined;
}

/// The file's name, for a person: what follows the last slash.
pub fn name(file: *const SheetFile) []const u8 {
    const slash = std.mem.findScalarLast(u8, file.path, '/') orelse return file.path;
    return file.path[slash + 1 ..];
}

/// Reads the file and hands its text to `window`, which is whatever has
/// `setSheet(source, diagnostics)`, as `zui.Window(Backend)` and its core
/// have, whether or not the file changed since the last read.
pub fn load(file: *SheetFile, gpa: Allocator, io: Io, window: anytype) !Outcome {
    const stat = try file.dir.statFile(io, file.path, .{});
    file.seen = .init(stat);
    const text = try file.dir.readFileAllocOptions(io, file.path, gpa, limit, .of(u8), 0);
    return file.take(gpa, text, window);
}

/// Asks about the file once its deadline has passed, by `now` on the awake
/// clock, and reads it and hands its text to `window` as `load` does when
/// its size, inode or time of change differ from the last read. A file
/// that is gone, or cannot be read for the moment, as while an editor
/// writes it, keeps the sheet the window has and is asked about again.
pub fn poll(file: *SheetFile, gpa: Allocator, io: Io, now: Io.Timestamp, window: anytype) !Outcome {
    if (file.deadline) |deadline| if (now.nanoseconds < deadline.nanoseconds) return .same;
    file.deadline = now.addDuration(interval);
    const stat = file.dir.statFile(io, file.path, .{}) catch return .same;
    const seen: Stat = .init(stat);
    if (file.seen) |last| if (last.eql(seen)) return .same;
    const text = file.dir.readFileAllocOptions(io, file.path, gpa, limit, .of(u8), 0) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .same,
    };
    file.seen = seen;
    return file.take(gpa, text, window);
}

/// Hands `text`, which the watch now owns, to `window` when it differs
/// from the text the window has, and keeps what came of it.
fn take(file: *SheetFile, gpa: Allocator, text: [:0]u8, window: anytype) !Outcome {
    if (std.mem.eql(u8, text, file.text)) {
        gpa.free(text);
        file.clearFailure(gpa);
        return .same;
    }
    if (file.failure) |failure| if (std.mem.eql(u8, text, failure.text)) {
        gpa.free(text);
        return .failed;
    };
    var diagnostics: Diagnostics = .{};
    window.setSheet(text, &diagnostics) catch |err| switch (err) {
        error.ParseCss => {
            file.clearFailure(gpa);
            // The cascade parsed a copy of `text`, so the place of the
            // error is the same in it.
            diagnostics.source = text;
            file.failure = .{ .text = text, .diagnostics = diagnostics };
            return .failed;
        },
        else => |other| {
            gpa.free(text);
            return other;
        },
    };
    file.clearFailure(gpa);
    if (file.text.len != 0) gpa.free(file.text);
    file.text = text;
    file.reloads += 1;
    return .reloaded;
}

fn clearFailure(file: *SheetFile, gpa: Allocator) void {
    const failure = file.failure orelse return;
    gpa.free(failure.text);
    file.failure = null;
}

const testing = std.testing;

/// A window as far as a watch sees one: what its last `setSheet` took.
const Recorder = struct {
    taken: u32 = 0,
    sheet: []const u8 = "",
    buffer: [256]u8 = undefined,

    pub const Error = error{ ParseCss, OutOfMemory };

    pub fn setSheet(recorder: *Recorder, source: ?[]const u8, diagnostics: ?*Diagnostics) Error!void {
        const text = source.?;
        if (std.mem.findScalar(u8, text, '!')) |at| {
            const start: u32 = @intCast(at);
            diagnostics.?.set(.invalid_important, .{ .start = start, .end = start + 1 });
            return error.ParseCss;
        }
        @memcpy(recorder.buffer[0..text.len], text);
        recorder.sheet = recorder.buffer[0..text.len];
        recorder.taken += 1;
    }
};

test "a watch reads the file again when it changes, and keeps the last good text when the new one fails" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = ".a { color: red; }" });
    var file: SheetFile = .init(tmp.dir, "app.css");
    defer file.deinit(testing.allocator);
    var window: Recorder = .{};
    try testing.expectEqual(.reloaded, try file.load(testing.allocator, io, &window));
    try testing.expectEqualStrings(".a { color: red; }", window.sheet);

    // Nothing changed, so nothing is read.
    const start: Io.Timestamp = .{ .nanoseconds = 0 };
    try testing.expectEqual(.same, try file.poll(testing.allocator, io, start, &window));
    try testing.expectEqual(1, window.taken);

    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = ".a {\n  color: blue;\n}" });
    // Before the deadline, the watch does not look.
    try testing.expectEqual(.same, try file.poll(testing.allocator, io, start, &window));
    const later = start.addDuration(interval);
    try testing.expectEqual(.reloaded, try file.poll(testing.allocator, io, later, &window));
    try testing.expectEqualStrings(".a {\n  color: blue;\n}", window.sheet);
    try testing.expectEqual(2, file.reloads);

    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = ".a {\n  color: green;\n  width: 3px !\n}" });
    const after = later.addDuration(interval);
    try testing.expectEqual(.failed, try file.poll(testing.allocator, io, after, &window));
    // The window keeps the sheet it had, and the watch says where the error is.
    try testing.expectEqualStrings(".a {\n  color: blue;\n}", window.sheet);
    try testing.expectEqual(3, file.failure.?.line());
    try testing.expectEqualStrings(".a {\n  color: blue;\n}", file.text);
}

test "a file that is gone keeps the sheet" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = ".a { color: red; }" });
    var file: SheetFile = .init(tmp.dir, "app.css");
    defer file.deinit(testing.allocator);
    var window: Recorder = .{};
    _ = try file.load(testing.allocator, io, &window);
    try tmp.dir.deleteFile(io, "app.css");
    try testing.expectEqual(.same, try file.poll(testing.allocator, io, .{ .nanoseconds = 0 }, &window));
    try testing.expectEqualStrings(".a { color: red; }", window.sheet);
}
