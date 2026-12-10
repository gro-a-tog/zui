//! A sheet that a window reads at run time from a file, and reads again
//! when the file changes, so that a person who edits the sheet sees the
//! window restyle with no body run.
//!
//! The file is watched through `std.Io`: `poll` asks for its size, inode
//! and time of change, as `std.Build.Cache.File.Stat` fingerprints a file
//! (std/Build/Cache.zig), and reads it again only when one of them differs.
//! A text that differs from the one the window has goes to `setSheet`,
//! which restyles every view and runs no body. A text that holds an error
//! restyles the window too, with what CSS keeps of it, as a file being
//! edited is read half written, and `errors` keeps each error with what it
//! dropped and where, until the next text.
//!
//! It owns the text it read and the errors and frees them with
//! `deinit(gpa)`, as the unmanaged containers of std do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Diagnostics = @import("../css/Diagnostics.zig");
const tokenizer = @import("../css/tokenizer.zig");
const SheetFile = @This();

/// The directory `path` is in, or the working directory's handle for a
/// path that is absolute or relative to it.
dir: Io.Dir,
/// The caller's, which outlives the watch.
path: []const u8,
/// What the window's sheet was made from: the text of the last read.
text: [:0]const u8 = "",
/// What `poll` saw of the file the last time it read it, or null before
/// the first read.
seen: ?Stat = null,
/// What the window dropped from `text` and why, in the text's order, as
/// `Window.setSheet` reported it.
errors: []const Diagnostics.Error = &.{},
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

/// What a call of `poll` or `load` did.
pub const Outcome = enum {
    /// The file is as it was, or holds the text the window has.
    same,
    /// A new text restyled the window, with what `errors` lists dropped.
    reloaded,
};

/// Watches the file at `path`, relative to `dir`. Nothing is read until
/// `load` or `poll`.
pub fn init(dir: Io.Dir, path: []const u8) SheetFile {
    return .{ .dir = dir, .path = path };
}

pub fn deinit(file: *SheetFile, gpa: Allocator) void {
    if (file.text.len != 0) gpa.free(file.text);
    gpa.free(file.errors);
    file.* = undefined;
}

/// The errors of the text the window has, with that text, for
/// `Diagnostics.fmt` to write each one as `line:column: message`.
pub fn diagnose(file: *const SheetFile) Diagnostics {
    return .{ .source = file.text, .errors = file.errors };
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
/// from the text the window has, and keeps what the window dropped from it.
fn take(file: *SheetFile, gpa: Allocator, text: [:0]u8, window: anytype) !Outcome {
    if (std.mem.eql(u8, text, file.text)) {
        gpa.free(text);
        return .same;
    }
    var found: Diagnostics = .{};
    window.setSheet(text, &found) catch |err| {
        gpa.free(text);
        return err;
    };
    if (file.text.len != 0) gpa.free(file.text);
    file.text = text;
    file.reloads += 1;
    gpa.free(file.errors);
    file.errors = &.{};
    // The window's own list goes with its next sheet. The places are the
    // same in `text`, which the window parsed a copy of.
    file.errors = try gpa.dupe(Diagnostics.Error, found.errors);
    return .reloaded;
}

const testing = std.testing;

/// A window as far as a watch sees one: what its last `setSheet` took,
/// and for each `!` in it an error that drops a declaration.
const Recorder = struct {
    taken: u32 = 0,
    sheet: []const u8 = "",
    buffer: [256]u8 = undefined,
    errors: [4]Diagnostics.Error = undefined,

    pub const Error = error{OutOfMemory};

    pub fn setSheet(recorder: *Recorder, source: ?[]const u8, diagnostics: ?*Diagnostics) Error!void {
        const text = source.?;
        @memcpy(recorder.buffer[0..text.len], text);
        recorder.sheet = recorder.buffer[0..text.len];
        recorder.taken += 1;
        var len: usize = 0;
        for (text, 0..) |c, at| {
            if (c != '!') continue;
            const loc: tokenizer.Token.Loc = .{ .start = @intCast(at), .end = @intCast(at + 1) };
            recorder.errors[len] = .{ .tag = .invalid_important, .dropped = .declaration, .loc = loc, .extent = loc };
            len += 1;
        }
        diagnostics.?.errors = recorder.errors[0..len];
    }
};

test "a watch reads the file again when it changes, and keeps what the window dropped from a text with an error" {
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
    try testing.expectEqual(0, file.errors.len);

    const broken = ".a {\n  color: green;\n  width: 3px !\n}";
    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = broken });
    const after = later.addDuration(interval);
    try testing.expectEqual(.reloaded, try file.poll(testing.allocator, io, after, &window));
    // The window takes the text, and the watch says where each error is.
    try testing.expectEqualStrings(broken, window.sheet);
    try testing.expectEqualStrings(broken, file.text);
    try testing.expectEqual(1, file.errors.len);
    const found = file.diagnose();
    try testing.expectEqual(3, found.locationOf(file.errors[0].loc).line);
    var buffer: [128]u8 = undefined;
    try testing.expectEqualStrings("3:14: a '!' in a value must be '!important' at its end, which drops the declaration", try std.mem.print(&buffer, "{f}", .{found.fmt(file.errors[0])}));

    // A text with no error clears them.
    try tmp.dir.writeFile(io, .{ .sub_path = "app.css", .data = ".a { color: red; }" });
    try testing.expectEqual(.reloaded, try file.poll(testing.allocator, io, after.addDuration(interval), &window));
    try testing.expectEqual(0, file.errors.len);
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
