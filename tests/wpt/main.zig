//! The program behind `zig build wpt`, in six modes:
//!
//!     wpt [--fonts <dir>] run <root> <out> <record> <flaky> <crashes> [--quick] [--gains <file> <waiting> <file> <lost>] [--jobs <n>]
//!     wpt [--fonts <dir>] live <root> <out> <record> <changes> [--jobs <n>]
//!     wpt [--fonts <dir>] worker <root> [--live <changes>] <test>...
//!     wpt [--fonts <dir>] draw <root> [--live <changes>] <page> <out.png> [<root of the page>]
//!     wpt fonts <woff> <dir>
//!     wpt lost <file>
//!
//! `run` finds the reference tests, the tests of positions and the crash tests
//! under the `test_directories` of the checkout at `<root>` (`manifest.zig`),
//! runs them in worker processes, writes `results.tsv`
//! and `summary.md` to `<out>`, and fails on each test `<record>` lists
//! that did not pass and on each crash. It counts each kind apart. `--quick` runs only the recorded
//! tests and those `<crashes>` lists. `--gains` writes to `<file>` the
//! record with each new pass added, leaving out the tests `<flaky>` lists,
//! and to the second `<file>` the list `<waiting>` without what passes. It
//! then fails on nothing, since the build copies what a run wrote only when the
//! run succeeds, and writes to `<lost>` what it would have failed on. `lost`
//! prints that file and fails when it says anything.
//!
//! `live` makes at most `<changes>` changes of its own to the page of each
//! recorded test that has no script and is no crash test, undoes each, moves the pointer to half as
//! many elements, and writes to `<out>` where the window then shows something
//! else than a new one (`live.zig`). It fails on nothing but a crash.
//!
//! A worker prints one line per test as it finishes, so the driver knows
//! which test crashed or hung and starts a worker for the rest. `draw`
//! writes zui's picture of one page, and prints each position that differs in
//! a test of positions. Of a page that its scripts change it also writes
//! `<out>.before.png`, the page before them, and `<out>.new.png` where a new
//! window shows the changed page otherwise. `--live` has either of the two make
//! changes of its own as `live` does, and `draw` then writes both windows of
//! the n-th fault to `<out>.<n>.png` and `<out>.<n>.new.png`. `fonts` writes
//! the suite's Japanese font to `<dir>`, which `--fonts` names for the text of
//! the other modes (`fonts.zig`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const NativeText = @import("text");
const Picture = @import("compare").Picture;
const Document = @import("Document.zig");
const fonts = @import("fonts.zig");
const html = @import("html.zig");
const xhtml = @import("xhtml.zig");
const manifest = @import("manifest.zig");
const run_test = @import("run.zig");
const waiting = @import("waiting.zig");

/// The software renderer and the native text stack, as the reference
/// harness of `tests/reftest/` draws with.
const Backend = struct {
    pub const Renderer = zui.software.Renderer;
    pub const Text = NativeText;
};

const Renderer = run_test.Renderer(Backend);

/// How many tests one worker is given at a time.
const batch_size = 16;

/// How long a worker may print nothing before the test it runs counts as
/// hung. A debug build needs over 20 seconds for some tests on a machine
/// with three times the load it has cores for.
const test_timeout_seconds = 180;

/// How many bytes of addresses a worker or a `draw` may take. The largest
/// test needs under 1 GB in a debug build, while one that never stops
/// appending fills the memory of the machine well before it counts as hung.
const worker_memory = 4 << 30;

/// How much of what a worker writes to stderr during one test is kept.
const trace_limit = 64 << 10;

/// ASCII's record separator, which a worker writes to stderr before each test.
/// Its two streams arrive in no order, so a result cannot end a trace.
const trace_start = 0x1e;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) usage(args[0]);
    const cwd = Io.Dir.cwd();
    if (std.mem.eql(u8, args[1], "--fonts")) return withFonts(init, args);
    if (std.mem.eql(u8, args[1], "lost")) {
        if (args.len != 3) usage(args[0]);
        const report = try cwd.readFileAlloc(io, args[2], init.arena.allocator(), .limited(64 << 20));
        try Io.File.stdout().writeStreamingAll(io, report);
        if (report.len != 0) std.process.exit(1);
        return;
    }
    if (std.mem.eql(u8, args[1], "fonts")) {
        if (args.len != 4) usage(args[0]);
        const woff = try cwd.readFileAlloc(io, args[2], init.arena.allocator(), .limited(64 << 20));
        var dir = try cwd.createDirPathOpen(io, args[3], .{});
        defer dir.close(io);
        return fonts.write(gpa, io, woff, dir);
    }
    const is_live = args.len > 4 and std.mem.eql(u8, args[3], "--live");
    const changes = if (is_live) std.fmt.parseInt(u32, args[4], 10) catch usage(args[0]) else 0;
    const rest = args[if (is_live) 5 else 3..];
    // `draw` takes a root of its own after its page and picture, for a
    // page outside the checkout.
    const root_path = if (std.mem.eql(u8, args[1], "draw") and rest.len == 3) rest[2] else args[2];
    var root = cwd.openDir(io, root_path, .{}) catch |err|
        std.process.fatal("cannot open the checkout of web-platform-tests at {s}: {t}; tests/wpt/fetch.sh makes it", .{ root_path, err });
    defer root.close(io);
    if (std.mem.eql(u8, args[1], "worker")) return worker(gpa, io, root, rest, changes);
    if (std.mem.eql(u8, args[1], "draw")) {
        if (rest.len != 2 and rest.len != 3) usage(args[0]);
        limitMemory();
        return if (is_live) drawLive(gpa, io, root, rest[0], rest[1], changes) else draw(gpa, io, root, rest[0], rest[1]);
    }
    if (std.mem.eql(u8, args[1], "run")) {
        if (args.len < 7) usage(args[0]);
        var options: Options = .{ .root_path = args[2], .out_path = args[3], .record_path = args[4], .flaky_path = args[5], .crashes_path = args[6] };
        var i: usize = 7;
        while (i < args.len) : (i += 1) {
            if (std.mem.eql(u8, args[i], "--quick")) {
                options.is_quick = true;
            } else if (std.mem.eql(u8, args[i], "--gains") and i + 4 < args.len) {
                options.gains = .{ .record_path = args[i + 1], .waiting_path = args[i + 2], .still_waiting_path = args[i + 3], .lost_path = args[i + 4] };
                i += 4;
            } else if (std.mem.eql(u8, args[i], "--jobs") and i + 1 < args.len) {
                i += 1;
                options.jobs = std.fmt.parseInt(u32, args[i], 10) catch usage(args[0]);
            } else usage(args[0]);
        }
        options.self_path = try std.process.executablePathAlloc(io, init.arena.allocator());
        return driver(gpa, io, root, options);
    }
    if (std.mem.eql(u8, args[1], "live")) {
        if (args.len != 6 and (args.len != 8 or !std.mem.eql(u8, args[6], "--jobs"))) usage(args[0]);
        return live(gpa, io, .{
            .root_path = args[2],
            .out_path = args[3],
            .record_path = args[4],
            .changes = std.fmt.parseInt(u32, args[5], 10) catch usage(args[0]),
            .jobs = if (args.len == 8) std.fmt.parseInt(u32, args[7], 10) catch usage(args[0]) else 0,
            .self_path = try std.process.executablePathAlloc(io, init.arena.allocator()),
        });
    }
    usage(args[0]);
}

fn usage(name: []const u8) noreturn {
    std.process.fatal(
        \\usage: {s} [--fonts <dir>] run <root> <out> <record> <flaky> <crashes> [--quick] [--gains <file> <waiting> <file> <lost>] [--jobs <n>]
        \\       {s} [--fonts <dir>] live <root> <out> <record> <changes> [--jobs <n>]
        \\       {s} [--fonts <dir>] worker <root> [--live <changes>] <test>...
        \\       {s} [--fonts <dir>] draw <root> [--live <changes>] <page> <out.png> [<root of the page>]
        \\       {s} fonts <woff> <dir>
        \\       {s} lost <file>
    , .{ name, name, name, name, name, name });
}

/// Runs the command after `--fonts <dir>` with the fonts that `fonts.write` put
/// into the directory. Fontconfig finds its configuration by the environment of
/// its process alone, so the process starts over.
fn withFonts(init: std.process.Init, args: []const [:0]const u8) !void {
    const arena = init.arena.allocator();
    if (args.len < 5) usage(args[0]);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(arena, try std.process.executablePathAlloc(init.io, arena));
    for (args[3..]) |arg| try argv.append(arena, arg);
    var environ = try init.environ_map.clone(arena);
    const config = try std.Io.Dir.path.join(arena, &.{ args[2], fonts.config_name });
    try environ.put("FONTCONFIG_FILE", try Io.Dir.cwd().realPathFileAlloc(init.io, config, arena));
    return std.process.replace(init.io, .{ .argv = argv.items, .environ_map = &environ });
}

/// Reads a page into a document by its extension.
fn load(gpa: Allocator, path: []const u8, bytes: []const u8, why: *[]const u8) run_test.LoadError!Document {
    const extension = std.Io.Dir.path.extension(path);
    if (std.ascii.eqlIgnoreCase(extension, ".html") or std.ascii.eqlIgnoreCase(extension, ".htm")) return html.parse(gpa, bytes);
    var failure: xhtml.Failure = undefined;
    return xhtml.parse(gpa, bytes, &failure) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.MalformedXml => {
            why.* = @tagName(failure.code);
            return error.Malformed;
        },
    };
}

/// The text options of every window: the machine's fonts, which a page
/// names as a browser's, with Ahem added to each window by `run.zig`.
const text_options: zui.text.System(NativeText).Options = .{ .stack = .{ .stem_darkening = false } };

/// Has an allocation past `worker_memory` fail in this process, on systems
/// that have such a limit.
fn limitMemory() void {
    const have_rlimit = @import("builtin").os.tag != .windows and std.posix.rlimit_resource != void;
    if (!have_rlimit) return;
    var limits = std.posix.getrlimit(.AS) catch return;
    limits.cur = @min(worker_memory, limits.max);
    std.posix.setrlimit(.AS, limits) catch {};
}

/// Runs `tests` and prints what became of each, or where `changes` is not 0,
/// makes that many changes of its own to the page of each.
fn worker(gpa: Allocator, io: Io, root: Io.Dir, tests: []const []const u8, changes: u32) !void {
    limitMemory();
    var renderer: Renderer = try .init(gpa, io, root, load, text_options);
    defer renderer.deinit();
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const out = &stdout.interface;
    for (tests) |path| {
        if (manifest.isPrint(path) and manifest.byName(path) != .crash) {
            try out.print("{s}\tpaged\tprint\t\n", .{path});
            try out.flush();
            continue;
        }
        if (changes != 0) {
            try printLive(gpa, &renderer, path, changes, out);
            try out.flush();
            continue;
        }
        var report: run_test.Report = .{ .gpa = gpa };
        defer report.deinit();
        try Io.File.stderr().writeStreamingAll(io, &.{trace_start});
        const outcome = try renderer.runTest(path, &report);
        defer outcome.deinit(gpa);
        try out.print("{s}\t", .{path});
        switch (outcome) {
            .pass => try out.writeAll("pass\t"),
            .fail => |failure| try out.print("fail\t{s} {t} {s}: {f}", .{ failure.left, failure.relation, failure.right, failure.difference }),
            .misplaced => |misplaced| try out.print("{s}\t{d} of {d} positions differ{s}, first {s}", .{
                if (misplaced.is_stale) "stale" else "fail",
                misplaced.failed,
                misplaced.count,
                if (misplaced.is_stale) " after a change and none in a new window" else "",
                sanitized(misplaced.first()),
            }),
            .stale => |stale| try out.print("stale\t{s} differs from a new window: {f}, {s} its references, a new window {s} them", .{ stale.path, stale.difference, verb(stale.is_match), verb(stale.is_new_match) }),
            .not_run => |blocker| try out.print("{t}\t{s}", .{ blocker.reason, sanitized(blocker.detail) }),
        }
        try out.writeAll("\t");
        for (report.causes.items, 0..) |cause, i| {
            if (i != 0) try out.writeAll("|");
            try out.writeAll(sanitized(cause));
        }
        try out.writeAll("\n");
        try out.flush();
    }
}

/// Prints the line of the test at `path` whose page took `changes` changes: each
/// that left something else on the screen than a new window shows.
fn printLive(gpa: Allocator, renderer: *Renderer, path: []const u8, changes: u32, out: *Io.Writer) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const faults = try renderer.findLive(arena, path, changes, false) orelse return out.print("{s}\tunmeasured\t\t\n", .{path});
    try out.print("{s}\t{s}\t", .{ path, if (faults.len == 0) "pass" else "stale" });
    for (faults, 0..) |fault, i| {
        if (i != 0) try out.writeAll("; ");
        try out.print("{f}", .{fault});
    }
    try out.writeAll("\t\n");
}

fn verb(is_match: bool) []const u8 {
    return if (is_match) "matches" else "fails";
}

/// `text` when it is printable UTF-8 with no `|`, which a worker's line
/// splits its causes on, and a placeholder otherwise, as the lexeme of a
/// sheet in UTF-16 is.
fn sanitized(text: []const u8) []const u8 {
    if (!std.unicode.utf8ValidateSlice(text)) return "(unprintable)";
    for (text) |c| if (c < 0x20 or c == 0x7f or c == '|') return "(unprintable)";
    return text;
}

fn draw(gpa: Allocator, io: Io, root: Io.Dir, path: []const u8, out_path: []const u8) !void {
    var renderer: Renderer = try .init(gpa, io, root, load, text_options);
    defer renderer.deinit();
    const shot = switch (try renderer.draw(path, null)) {
        .not_run => |blocker| std.process.fatal("{s} is not run: {t} {s}", .{ path, blocker.reason, blocker.detail }),
        .shot => |shot| shot,
    };
    try writePicture(gpa, io, out_path, "", shot.picture);
    // What a new window shows of a page that its scripts changed, where it is
    // something else.
    if (shot.renewed) |renewed| try writePicture(gpa, io, out_path, ".new", renewed);
    var page = try renderer.open(path) orelse return;
    defer page.deinit();
    if (page.earlier.len != 0) {
        const first = try renderer.drawPage(&page.earlier[0], null);
        defer gpa.free(first.picture.pixels);
        try writePicture(gpa, io, out_path, ".before", first.picture);
    }
    if (!page.is_positions) return;
    const outcome = try renderer.runTest(path, null);
    defer outcome.deinit(gpa);
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const out = &stdout.interface;
    switch (outcome) {
        .misplaced => |misplaced| try out.print("{d} of {d} positions differ:\n{s}", .{ misplaced.failed, misplaced.count, misplaced.differences }),
        .not_run => |blocker| try out.print("not run: {t} {s}\n", .{ blocker.reason, blocker.detail }),
        .pass, .fail, .stale => try out.writeAll("every position holds\n"),
    }
    try out.flush();
}

/// Prints each of the faults that `printLive` finds, and writes its two windows.
fn drawLive(gpa: Allocator, io: Io, root: Io.Dir, path: []const u8, out_path: []const u8, changes: u32) !void {
    var renderer: Renderer = try .init(gpa, io, root, load, text_options);
    defer renderer.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const faults = try renderer.findLive(arena, path, changes, true) orelse std.process.fatal("{s} is not run", .{path});
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const out = &stdout.interface;
    for (faults, 1..) |fault, i| {
        try out.print("{d}: {f}\n", .{ i, fault });
        try writePicture(gpa, io, out_path, try arena.print(".{d}", .{i}), fault.shown.?);
        try writePicture(gpa, io, out_path, try arena.print(".{d}.new", .{i}), fault.renewed.?);
    }
    try out.flush();
}

/// Writes `picture` beside `out_path`, with `suffix` after the name's stem.
fn writePicture(gpa: Allocator, io: Io, out_path: []const u8, suffix: []const u8, picture: Picture) !void {
    var dir = try Io.Dir.cwd().createDirPathOpen(io, Io.Dir.path.dirname(out_path) orelse ".", .{});
    defer dir.close(io);
    const name = try gpa.print("{s}{s}{s}", .{ Io.Dir.path.stem(out_path), suffix, Io.Dir.path.extension(out_path) });
    defer gpa.free(name);
    try zui.image.writePngFile(gpa, io, dir, name, picture.width, picture.height, picture.pixels);
}

const Options = struct {
    root_path: []const u8,
    out_path: []const u8,
    record_path: []const u8,
    flaky_path: []const u8 = "",
    crashes_path: []const u8 = "",
    gains: ?Gains = null,
    /// How many changes each page takes, or 0 to run it as a test.
    changes: u32 = 0,
    is_quick: bool = false,
    jobs: u32 = 0,
    self_path: []const u8 = "",

    /// Where the next record goes, the list of tests that wait, and where
    /// that list goes without the tests that pass.
    const Gains = struct {
        record_path: []const u8,
        waiting_path: []const u8,
        still_waiting_path: []const u8,
        /// Gets what a run without gains fails on, empty when that is nothing.
        lost_path: []const u8,
    };
};

/// A test, by its path from the root, and how it is decided.
const Test = struct {
    path: []const u8,
    kind: manifest.Kind = .pictures,
};

/// What became of one test, as its worker printed it.
const Result = struct {
    status: []const u8 = "",
    detail: []const u8 = "",
    causes: []const u8 = "",

    fn isPass(result: Result) bool {
        return std.mem.eql(u8, result.status, "pass");
    }

    fn isCrash(result: Result) bool {
        return std.mem.eql(u8, result.status, "crash");
    }

    /// Whether the test took longer than a worker waits for one.
    fn isTimeout(result: Result) bool {
        return std.mem.eql(u8, result.status, "timeout");
    }

    /// Whether the page's window, once its scripts changed it, shows something
    /// else than a new window does.
    fn isStale(result: Result) bool {
        return std.mem.eql(u8, result.status, "stale");
    }

    fn isFail(result: Result) bool {
        return std.mem.eql(u8, result.status, "fail") or result.isStale() or result.isCrash() or result.isTimeout();
    }
};

/// What the driver's tasks share.
const Shared = struct {
    gpa: Allocator,
    io: Io,
    options: *const Options,
    tests: []const Test,
    results: []Result,
    /// The next test no task took yet.
    next: usize = 0,
    done: usize = 0,
    mutex: Io.Mutex = .init,
    /// Holds what results point at.
    arena: Allocator,

    fn take(shared: *Shared) ?[2]usize {
        shared.mutex.lockUncancelable(shared.io);
        defer shared.mutex.unlock(shared.io);
        if (shared.next == shared.tests.len) return null;
        const start = shared.next;
        shared.next = @min(start + batch_size, shared.tests.len);
        return .{ start, shared.next };
    }

    fn record(shared: *Shared, index: usize, status: []const u8, detail: []const u8, causes: []const u8) Allocator.Error!void {
        shared.mutex.lockUncancelable(shared.io);
        defer shared.mutex.unlock(shared.io);
        const arena = shared.arena;
        shared.results[index] = .{
            .status = try arena.dupe(u8, status),
            .detail = try arena.dupe(u8, detail),
            .causes = try arena.dupe(u8, causes),
        };
        shared.done += 1;
    }
};

/// Runs `tests` in worker processes, and returns what became of each, which
/// `arena` holds.
fn runAll(arena: Allocator, gpa: Allocator, io: Io, options: *const Options, tests: []const Test) ![]const Result {
    const results = try arena.alloc(Result, tests.len);
    @memset(results, .{});
    var shared: Shared = .{ .gpa = gpa, .io = io, .options = options, .tests = tests, .results = results, .arena = arena };
    const jobs = if (options.jobs != 0) options.jobs else @as(u32, @intCast(std.Thread.getCpuCount() catch 1));
    var group: Io.Group = .init;
    for (0..jobs) |_| try group.concurrent(io, workerTask, .{&shared});
    try group.await(io);
    return results;
}

/// Changes the pages of the recorded tests, as the `live` mode does.
fn live(gpa: Allocator, io: Io, options: Options) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const start = Io.Clock.awake.now(io);
    var judged: std.ArrayList(Test) = .empty;
    for (try readRecord(arena, io, Io.Dir.cwd(), options.record_path)) |item| {
        if (item.kind != .crash) try judged.append(arena, item);
    }
    const tests = judged.items;
    const results = try runAll(arena, gpa, io, &options, tests);
    var written: Io.Writer.Allocating = .init(arena);
    var counts: struct { judged: usize = 0, stale: usize = 0, crashed: usize = 0 } = .{};
    for (tests, results) |item, result| {
        try written.writer.print("{s}\t{s}\t{s}\n", .{ item.path, result.status, result.detail });
        if (result.isPass() or result.isStale()) counts.judged += 1;
        if (result.isStale()) counts.stale += 1;
        if (result.isCrash()) counts.crashed += 1;
    }
    var out_dir = try Io.Dir.cwd().createDirPathOpen(io, options.out_path, .{});
    defer out_dir.close(io);
    try out_dir.writeFile(io, .{ .sub_path = "live.tsv", .data = written.written() });
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    try stdout.interface.print("{d} pages took up to {d} changes each in {d}s, {d} of them show something else than a new window, {d} crashed\nresults in {s}/live.tsv\n", .{
        counts.judged, options.changes, start.durationTo(Io.Clock.awake.now(io)).toSeconds(), counts.stale, counts.crashed, options.out_path,
    });
    try stdout.interface.flush();
    if (counts.crashed != 0) std.process.exit(1);
}

fn driver(gpa: Allocator, io: Io, root: Io.Dir, options: Options) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const start = Io.Clock.awake.now(io);

    const cwd = Io.Dir.cwd();
    const recorded = try readRecord(arena, io, cwd, options.record_path);
    const record = try pathsOf(arena, recorded);
    const flaky = try readList(arena, io, cwd, options.flaky_path);
    const crashes = try readRecord(arena, io, cwd, options.crashes_path);

    var tests: std.ArrayList(Test) = .empty;
    var other_count: usize = 0;
    if (options.is_quick) {
        try tests.appendSlice(arena, recorded);
        // A test that crashed once and passes now is in both lists.
        for (crashes) |item| if (!contains(record, item.path)) try tests.append(arena, item);
    } else {
        other_count = try discover(arena, gpa, io, root, &tests);
    }
    std.mem.sort(Test, tests.items, {}, isBefore);
    const paths = try pathsOf(arena, tests.items);
    const discovered = Io.Clock.awake.now(io);

    const results = try runAll(arena, gpa, io, &options, tests.items);
    const finished = Io.Clock.awake.now(io);

    var out_dir = try cwd.createDirPathOpen(io, options.out_path, .{});
    defer out_dir.close(io);
    var tsv: Io.Writer.Allocating = .init(gpa);
    defer tsv.deinit();
    for (tests.items, results) |item, result| {
        try tsv.writer.print("{s}\t{s}\t{s}\t{s}\t{t}\n", .{ item.path, result.status, result.detail, result.causes, item.kind });
    }
    try out_dir.writeFile(io, .{ .sub_path = "results.tsv", .data = tsv.written() });

    var summary: Io.Writer.Allocating = .init(gpa);
    defer summary.deinit();
    for (std.enums.values(manifest.Kind)) |kind| {
        var of_kind: std.MultiArrayList(struct { path: []const u8, result: Result }) = .empty;
        for (tests.items, results) |item, result| {
            if (item.kind == kind) try of_kind.append(arena, .{ .path = item.path, .result = result });
        }
        try summary.writer.writeAll(switch (kind) {
            .pictures => "# Reference tests, which compare pictures\n\n",
            .positions => "# Tests of positions, which compare where elements stand\n\n",
            .crash => "# Crash tests, which pass when zui draws the page and lives\n\n",
        });
        try writeSummary(&summary.writer, arena, of_kind.items(.path), of_kind.items(.result));
    }
    try out_dir.writeFile(io, .{ .sub_path = "summary.md", .data = summary.written() });

    var regressions: std.ArrayList([]const u8) = .empty;
    var crashed: std.ArrayList([]const u8) = .empty;
    var passes: std.EnumArray(manifest.Kind, usize) = .initFill(0);
    var counts: std.EnumArray(manifest.Kind, usize) = .initFill(0);
    for (tests.items, paths, results) |item, path, result| {
        counts.getPtr(item.kind).* += 1;
        if (result.isPass()) passes.getPtr(item.kind).* += 1;
        if (!result.isPass() and contains(record, path) and !contains(flaky, path)) try regressions.append(arena, path);
        // A page that never ends stops zui as a crash does.
        if (result.isCrash() or (item.kind == .crash and result.isTimeout())) try crashed.append(arena, path);
    }
    for (record) |path| if (!containsSorted(paths, path) and !contains(flaky, path)) try regressions.append(arena, path);

    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const out = &stdout.interface;
    try out.print("{d} reference tests, {d} tests of positions and {d} crash tests{s} in {d}s ({d}s to find them, {d} other tests skipped), {d}, {d} and {d} passed, {d} recorded, {d} crashed\n", .{
        counts.get(.pictures),
        counts.get(.positions),
        counts.get(.crash),
        if (options.is_quick) " (the recorded passes and the tests that once crashed)" else "",
        start.durationTo(finished).toSeconds(),
        start.durationTo(discovered).toSeconds(),
        other_count,
        passes.get(.pictures),
        passes.get(.positions),
        passes.get(.crash),
        record.len,
        crashed.items.len,
    });
    try out.print("results in {s}/results.tsv and {s}/summary.md\n", .{ options.out_path, options.out_path });

    var lost: Io.Writer.Allocating = .init(gpa);
    defer lost.deinit();
    if (regressions.items.len != 0) {
        try lost.writer.print("{d} recorded passes no longer pass:\n", .{regressions.items.len});
        for (regressions.items) |path| {
            const index = indexSorted(paths, path);
            const result: Result = if (index) |i| results[i] else .{ .status = "not found" };
            try lost.writer.print("  {s}: {s} {s}\n", .{ path, result.status, result.detail });
        }
    }
    // A crash names its place in what it says, as `crashReason` writes it.
    if (crashed.items.len != 0) {
        try lost.writer.print("{d} tests crash zui:\n", .{crashed.items.len});
        for (crashed.items) |path| try lost.writer.print("  {s}: {s}\n", .{ path, results[indexSorted(paths, path).?].detail });
    }

    if (options.gains) |gains| {
        var next: std.ArrayList(Test) = .empty;
        for (recorded) |item| if (!contains(flaky, item.path)) try next.append(arena, item);
        for (tests.items, results) |item, result| {
            if (result.isPass() and !contains(record, item.path) and !contains(flaky, item.path)) try next.append(arena, item);
        }
        std.mem.sort(Test, next.items, {}, isBefore);
        var written: Io.Writer.Allocating = .init(gpa);
        defer written.deinit();
        try written.writer.writeAll(record_header);
        for (next.items) |item| {
            try written.writer.writeAll(item.path);
            if (item.kind.mark()) |mark| try written.writer.print(" {s}", .{mark});
            try written.writer.writeByte('\n');
        }
        try cwd.writeFile(io, .{ .sub_path = gains.record_path, .data = written.written() });
        written.clearRetainingCapacity();
        try waiting.write(try cwd.readFileAlloc(io, gains.waiting_path, arena, .limited(1 << 20)), try pathsOf(arena, next.items), &written.writer);
        try cwd.writeFile(io, .{ .sub_path = gains.still_waiting_path, .data = written.written() });
        try out.print("recorded {d} passes, {d} of them new\n", .{ next.items.len, next.items.len - (record.len -| countIn(record, flaky)) });
        try cwd.writeFile(io, .{ .sub_path = gains.lost_path, .data = lost.written() });
        try out.flush();
        return;
    }
    try out.writeAll(lost.written());
    try out.flush();
    if (lost.written().len != 0) std.process.exit(1);
}

/// The first lines of the record.
const record_header =
    \\# The CSS tests of web-platform-tests that zui passes, which `zig build wpt` checks. `zig build wpt -Dwpt-gains` adds new passes.
    \\# A line with nothing after its path is a reference test, whose picture zui draws as it draws the test's reference. One marked `# positions` compares no picture: zui puts each element where the page's `data-*` attributes say, and every number in the page was compared. One marked `# crash` compares nothing: zui draws the page and does not stop.
    \\
;

/// Reads the record or the list of crashes at `path`, each test with its
/// kind, in the order of their paths.
fn readRecord(arena: Allocator, io: Io, dir: Io.Dir, path: []const u8) ![]const Test {
    const bytes = dir.readFileAlloc(io, path, arena, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    var list: std.ArrayList(Test) = .empty;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const comment = std.mem.findScalar(u8, line, '#') orelse line.len;
        const test_path = std.mem.trim(u8, line[0..comment], " \t\r");
        if (test_path.len == 0) continue;
        try list.append(arena, .{ .path = test_path, .kind = .of(test_path, std.mem.trimEnd(u8, line[comment..], " \t\r")) });
    }
    std.mem.sort(Test, list.items, {}, isBefore);
    return list.items;
}

fn pathsOf(arena: Allocator, tests: []const Test) Allocator.Error![]const []const u8 {
    const paths = try arena.alloc([]const u8, tests.len);
    for (paths, tests) |*path, item| path.* = item.path;
    return paths;
}

fn isBefore(_: void, a: Test, b: Test) bool {
    return lessThan({}, a.path, b.path);
}

/// Reads a list of paths, one a line, skipping `#` comments and blank
/// lines. A missing file is an empty list.
fn readList(arena: Allocator, io: Io, dir: Io.Dir, path: []const u8) ![]const []const u8 {
    const bytes = dir.readFileAlloc(io, path, arena, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    var list: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw[0 .. std.mem.findScalar(u8, raw, '#') orelse raw.len], " \t\r");
        if (line.len != 0) try list.append(arena, line);
    }
    std.mem.sort([]const u8, list.items, {}, lessThan);
    return list.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn contains(sorted: []const []const u8, path: []const u8) bool {
    return containsSorted(sorted, path);
}

fn containsSorted(sorted: []const []const u8, path: []const u8) bool {
    return indexSorted(sorted, path) != null;
}

fn indexSorted(sorted: []const []const u8, path: []const u8) ?usize {
    return std.sort.binarySearch([]const u8, sorted, path, struct {
        fn order(key: []const u8, item: []const u8) std.math.Order {
            return std.mem.order(u8, key, item);
        }
    }.order);
}

fn countIn(list: []const []const u8, other: []const []const u8) usize {
    var count: usize = 0;
    for (list) |path| {
        if (contains(other, path)) count += 1;
    }
    return count;
}

/// Where the checkout holds tests of CSS, each of which `fetch.sh` fetches.
const test_directories = [_][]const u8{ "css", "scroll-animations/css" };

/// Appends to `tests` each test of a kind that zui runs under
/// `test_directories` of `root`, and returns how many other tests it passed
/// over.
fn discover(arena: Allocator, gpa: Allocator, io: Io, root: Io.Dir, tests: *std.ArrayList(Test)) !usize {
    var other: usize = 0;
    for (test_directories) |directory| other += try discoverIn(arena, gpa, io, root, directory, tests);
    return other;
}

fn discoverIn(arena: Allocator, gpa: Allocator, io: Io, root: Io.Dir, directory: []const u8, tests: *std.ArrayList(Test)) !usize {
    var dir = try root.openDir(io, directory, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit(io);
    var other: usize = 0;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const path = try arena.print("{s}/{s}", .{ directory, entry.path });
        switch (manifest.byName(path)) {
            .none => continue,
            .other => {
                other += 1;
                continue;
            },
            .crash => {
                try tests.append(arena, .{ .path = path, .kind = .crash });
                continue;
            },
            .page => {},
        }
        const bytes = try entry.dir.readFileAlloc(io, entry.basename, gpa, .limited(16 << 20));
        defer gpa.free(bytes);
        var why: []const u8 = "";
        var document = load(gpa, path, bytes, &why) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported => continue,
            // An XML page the reader refuses is a reference test when its
            // bytes link a reference, which the run then reports as such.
            error.Malformed => {
                if (std.mem.find(u8, bytes, "match\"") != null or std.mem.find(u8, bytes, "match'") != null) try tests.append(arena, .{ .path = path });
                continue;
            },
        };
        defer document.deinit(gpa);
        if (manifest.kindOf(path, &document)) |kind| try tests.append(arena, .{ .path = path, .kind = kind }) else other += 1;
    }
    return other;
}

/// One task of the driver: takes batches of tests and runs each in a
/// worker process until none are left.
fn workerTask(shared: *Shared) Io.Cancelable!void {
    while (shared.take()) |range| {
        var first = range[0];
        while (first < range[1]) {
            first = runBatch(shared, first, range[1]) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => fail: {
                    // The worker could not start or its output not be
                    // read: the test it was on counts as a crash.
                    shared.record(first, "crash", @errorName(err), "") catch return;
                    break :fail first + 1;
                },
            };
        }
    }
}

/// Runs the tests from `first` up to `stop` in one worker, records each it
/// reports, and returns the index of the first it did not. A worker that
/// ends early or hangs makes the test it was on a crash or a timeout.
fn runBatch(shared: *Shared, first: usize, stop: usize) !usize {
    const gpa = shared.gpa;
    const io = shared.io;
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, &.{ shared.options.self_path, "worker", shared.options.root_path });
    var number: [10]u8 = undefined;
    if (shared.options.changes != 0) try argv.appendSlice(gpa, &.{ "--live", std.mem.print(&number, "{d}", .{shared.options.changes}) catch unreachable });
    for (shared.tests[first..stop]) |item| try argv.append(gpa, item.path);

    var child = try std.process.spawn(io, .{
        .argv = argv.items,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(io);

    var multi_reader_buffer: Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: Io.File.MultiReader = undefined;
    multi_reader.init(gpa, io, multi_reader_buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer multi_reader.deinit();
    const stdout = multi_reader.reader(0);
    const stderr = multi_reader.reader(1);

    // What the worker wrote to stderr during the test it is on.
    var trace: std.ArrayList(u8) = .empty;
    defer trace.deinit(gpa);
    var next = first;
    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(test_timeout_seconds), .clock = .awake } };
    var is_timeout = false;
    while (true) {
        multi_reader.fill(256, timeout) catch |err| switch (err) {
            error.EndOfStream => break,
            error.Timeout => {
                is_timeout = true;
                break;
            },
            else => |e| return e,
        };
        while (std.mem.findScalar(u8, stdout.buffered(), '\n')) |end| {
            const line = stdout.buffered()[0..end];
            try takeLine(shared, &next, stop, line);
            stdout.toss(end + 1);
        }
        try keepTrace(gpa, &trace, stderr);
    }
    if (next == stop) return stop;
    try keepTrace(gpa, &trace, stderr);
    const reason = if (is_timeout) "" else try crashReason(shared.arena, trace.items);
    try shared.record(next, if (is_timeout) "timeout" else "crash", reason, "");
    return next + 1;
}

/// Moves what `stderr` holds of the last test in it to `trace`, which keeps the
/// first `trace_limit` bytes of a test: a panic or an error comes before the
/// traces and leaks after it.
fn keepTrace(gpa: Allocator, trace: *std.ArrayList(u8), stderr: *Io.Reader) Allocator.Error!void {
    var said = stderr.buffered();
    if (std.mem.findScalarLast(u8, said, trace_start)) |at| {
        trace.clearRetainingCapacity();
        said = said[at + 1 ..];
    }
    try trace.appendSlice(gpa, said[0..@min(said.len, trace_limit - trace.items.len)]);
    stderr.tossBuffered();
}

/// The names a fault takes in what std's handler prints, as
/// `handleSegfaultPosix` of std/debug.zig names a signal.
const fault_names = [_][]const u8{
    "Segmentation fault", "General protection exception", "Illegal instruction", "Bus error", "Arithmetic exception",
};

/// The panic, fault or error in `text`, what a crashed worker wrote to stderr,
/// with the first place in zui's source its trace names, as one line.
fn crashReason(arena: Allocator, text: []const u8) ![]const u8 {
    const message = message: {
        if (std.mem.find(u8, text, "panic: ")) |at| break :message text[at + "panic: ".len ..];
        for (fault_names) |name| if (std.mem.find(u8, text, name)) |at| break :message text[at..];
        // What `main` returned, as std's start code logs it.
        if (std.mem.findLast(u8, text, "error: ")) |at| break :message text[at..];
        return lastLine(text);
    };
    const first_line = message[0 .. std.mem.findScalar(u8, message, '\n') orelse message.len];
    // A fault's address differs from run to run.
    const message_line = first_line[0 .. std.mem.find(u8, first_line, " at address ") orelse first_line.len];
    // The first frame under src/ of the repository, as `src/file.zig:line`,
    // or else under tests/wpt/, the loader's own.
    var place: []const u8 = "";
    var lines = std.mem.splitScalar(u8, message, '\n');
    while (lines.next()) |line| {
        const at = std.mem.find(u8, line, "/src/") orelse std.mem.find(u8, line, "/tests/wpt/") orelse continue;
        const rest = line[at + 1 ..];
        const first_colon = std.mem.findScalar(u8, rest, ':') orelse continue;
        const second_colon = std.mem.findScalarPos(u8, rest, first_colon + 1, ':') orelse continue;
        place = rest[0..second_colon];
        break;
    }
    // Numbers in a message, such as an index, differ from test to test, so
    // the cause keeps its words alone.
    var words: std.ArrayList(u8) = .empty;
    for (message_line[0..@min(message_line.len, 100)]) |c| {
        if (c == '\t' or c == '|') continue;
        try words.append(arena, if (std.ascii.isDigit(c)) 'N' else c);
    }
    return if (place.len == 0) words.items else arena.print("{s} at {s}", .{ words.items, place });
}

fn takeLine(shared: *Shared, next: *usize, stop: usize, line: []const u8) !void {
    var fields = std.mem.splitScalar(u8, line, '\t');
    const path = fields.next() orelse return;
    const status = fields.next() orelse "";
    const detail = fields.next() orelse "";
    const causes = fields.next() orelse "";
    if (next.* >= stop or !std.mem.eql(u8, shared.tests[next.*].path, path)) return;
    try shared.record(next.*, status, detail, causes);
    next.* += 1;
}

/// The last line of `text` that is not empty, cut to a length a table
/// shows.
fn lastLine(text: []const u8) []const u8 {
    var lines = std.mem.splitBackwardsScalar(u8, std.mem.trimEnd(u8, text, "\n\r "), '\n');
    const line = std.mem.trim(u8, lines.next() orelse "", "\r\t ");
    const clean = line[0..@min(line.len, 120)];
    return if (std.mem.findAny(u8, clean, "\t|") != null) "(unprintable)" else clean;
}

/// The outcome classes the summary counts, in its order.
const columns = [_][]const u8{ "pass", "fail", "stale", "crash", "timeout", "script", "element", "paged", "resource", "malformed", "unmeasured" };

/// How many of `columns`, from the first, are those of tests that ran.
const run_columns = 5;

fn columnOf(status: []const u8) usize {
    for (columns, 0..) |column, i| if (std.mem.eql(u8, column, status)) return i;
    return columnOf("malformed");
}

/// The specification a test belongs to: its directory under `css/`, or the
/// one that is beside `css/`.
fn specOf(path: []const u8) []const u8 {
    const rest = std.mem.cutPrefix(u8, path, "css/") orelse path;
    return rest[0 .. std.mem.findScalar(u8, rest, '/') orelse rest.len];
}

/// Writes the table of outcomes by specification, the totals, the reasons
/// tests do not run, and the most common causes in each specification that
/// fails.
fn writeSummary(w: *Io.Writer, arena: Allocator, tests: []const []const u8, results: []const Result) !void {
    const Counts = [columns.len]usize;
    var by_spec: std.array_hash_map.String(Counts) = .empty;
    var totals: Counts = @splat(0);
    for (tests, results) |path, result| {
        const entry = try by_spec.getOrPut(arena, specOf(path));
        if (!entry.found_existing) entry.value_ptr.* = @splat(0);
        const column = columnOf(result.status);
        entry.value_ptr[column] += 1;
        totals[column] += 1;
    }
    const keys = try arena.dupe([]const u8, by_spec.keys());
    std.mem.sort([]const u8, keys, {}, lessThan);

    try w.writeAll("| specification | tests | run | pass | fail | stale | crash | timeout | script | element | paged | resource | malformed | unmeasured |\n");
    try w.writeAll("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n");
    for (keys) |spec| {
        const counts = by_spec.get(spec).?;
        try writeRow(w, spec, counts);
    }
    try writeRow(w, "**total**", totals);

    try w.writeAll("\n## Why tests do not run\n\n");
    for (columns[run_columns..]) |reason| {
        var details: std.array_hash_map.String(usize) = .empty;
        for (results) |result| {
            if (!std.mem.eql(u8, result.status, reason)) continue;
            const key = if (std.mem.eql(u8, reason, "resource")) topOf(result.detail) else result.detail;
            const entry = try details.getOrPut(arena, key);
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
        }
        if (details.count() == 0) continue;
        try w.print("- **{s}**: ", .{reason});
        try writeTop(w, arena, &details, 12);
        try w.writeAll("\n");
    }

    try w.writeAll("\n## Pages that a change leaves stale\n\nEach shows something else than a new window of the same page, which is a fault of zui whatever its references say.\n\n");
    for (tests, results) |path, result| if (result.isStale()) try w.print("- `{s}`: {s}\n", .{ path, result.detail });

    try w.writeAll("\n## Causes of failure by specification\n\n");
    try w.writeAll("A cause is what zui dropped from a failing test's sheet: what its parser does not read (`unknown_property`, `unknown_pseudo_class` and so on), or a declaration whose property it does not draw or whose value it cannot read (`skipped property`, `skipped value`), less the properties of counters, lists and `content`, which zui reads outside the cascade. A declaration inside a group rule whose condition zui does not decide is `skipped condition`. A crash or a timeout counts as a cause of its own. A failure with none is one zui read in full and drew otherwise.\n\n");
    const Ranked = struct { spec: []const u8, fails: usize };
    var ranked: std.ArrayList(Ranked) = .empty;
    for (keys) |spec| {
        const counts = by_spec.get(spec).?;
        const fails = runOf(counts) - counts[0];
        if (fails != 0) try ranked.append(arena, .{ .spec = spec, .fails = fails });
    }
    std.mem.sort(Ranked, ranked.items, {}, struct {
        fn more(_: void, a: Ranked, b: Ranked) bool {
            return a.fails > b.fails or (a.fails == b.fails and std.mem.lessThan(u8, a.spec, b.spec));
        }
    }.more);
    for (ranked.items) |entry| {
        var causes: std.array_hash_map.String(usize) = .empty;
        var examples: std.array_hash_map.String([]const u8) = .empty;
        var none: usize = 0;
        var none_example: []const u8 = "";
        for (tests, results) |path, result| {
            if (!result.isFail() or !std.mem.eql(u8, specOf(path), entry.spec)) continue;
            if (!std.mem.eql(u8, result.status, "fail")) {
                const cause = if (result.isStale()) "differs from a new window" else try arena.print("{s} {s}", .{ result.status, result.detail });
                const counted = try causes.getOrPut(arena, cause);
                if (!counted.found_existing) counted.value_ptr.* = 0;
                counted.value_ptr.* += 1;
                const example = try examples.getOrPut(arena, cause);
                if (!example.found_existing) example.value_ptr.* = path;
                continue;
            }
            if (result.causes.len == 0) {
                none += 1;
                if (none_example.len == 0) none_example = path;
                continue;
            }
            var it = std.mem.splitScalar(u8, result.causes, '|');
            while (it.next()) |cause| {
                const counted = try causes.getOrPut(arena, cause);
                if (!counted.found_existing) counted.value_ptr.* = 0;
                counted.value_ptr.* += 1;
                const example = try examples.getOrPut(arena, cause);
                if (!example.found_existing) example.value_ptr.* = path;
            }
        }
        try w.print("### {s}: {d} failed\n\n", .{ entry.spec, entry.fails });
        if (none != 0) try w.print("- no cause read: {d}, such as `{s}`\n", .{ none, none_example });
        const sorted = try sortedCounts(arena, &causes);
        for (sorted[0..@min(sorted.len, 8)]) |item| {
            try w.print("- {s}: {d}, such as `{s}`\n", .{ item.key, item.count, examples.get(item.key).? });
        }
        try w.writeAll("\n");
    }
}

fn writeRow(w: *Io.Writer, name: []const u8, counts: [columns.len]usize) !void {
    var total: usize = 0;
    for (counts) |count| total += count;
    try w.print("| {s} | {d} | {d} |", .{ name, total, runOf(counts) });
    for (counts) |count| try w.print(" {d} |", .{count});
    try w.writeAll("\n");
}

fn runOf(counts: [columns.len]usize) usize {
    var run: usize = 0;
    for (counts[0..run_columns]) |count| run += count;
    return run;
}

/// The first two parts of a resource's path, which group what a test could
/// not load.
fn topOf(detail: []const u8) []const u8 {
    const first = std.mem.findScalar(u8, detail, '/') orelse return detail;
    const second = std.mem.findScalarPos(u8, detail, first + 1, '/') orelse return detail;
    return detail[0..second];
}

const Count = struct { key: []const u8, count: usize };

fn sortedCounts(arena: Allocator, map: *const std.array_hash_map.String(usize)) ![]Count {
    const list = try arena.alloc(Count, map.count());
    for (list, map.keys(), map.values()) |*item, key, count| item.* = .{ .key = key, .count = count };
    std.mem.sort(Count, list, {}, struct {
        fn more(_: void, a: Count, b: Count) bool {
            return a.count > b.count or (a.count == b.count and std.mem.lessThan(u8, a.key, b.key));
        }
    }.more);
    return list;
}

fn writeTop(w: *Io.Writer, arena: Allocator, map: *const std.array_hash_map.String(usize), limit: usize) !void {
    const sorted = try sortedCounts(arena, map);
    for (sorted[0..@min(sorted.len, limit)], 0..) |item, i| {
        if (i != 0) try w.writeAll(", ");
        try w.print("{s} {d}", .{ if (item.key.len == 0) "(none)" else item.key, item.count });
    }
    if (sorted.len > limit) try w.print(", and {d} more", .{sorted.len - limit});
}

test {
    _ = manifest;
}
