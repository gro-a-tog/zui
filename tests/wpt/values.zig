//! The program that asks zui what the pages of web-platform-tests about values
//! ask a browser: which values a property takes, what they compute to and what
//! lies between two of them.
//!
//!     wpt-values run <root> <out> <record> [--quick | --starting] [--gains <file> <lost>] [--jobs <n>]
//!     wpt-values worker <start> <root> <page>...
//!
//! `run` finds the pages under `css/` of the checkout at `<root>`, runs their
//! checks in worker processes, and writes each check with what came of it to
//! `values.tsv` in `<out>`. It fails on each check that `<record>` holds and that
//! no longer passes, and on each page that crashes zui. `--quick` runs the
//! pages of the record alone, and `--gains` writes the record with each new
//! pass to `<file>`. It then fails on nothing, since the build copies what a run
//! wrote only when the run succeeds, and writes to `<lost>` what it would have
//! failed on. `--starting` runs the transitions of the record from a starting style
//! in the place of a style before, into `starting.tsv`, and fails on each that
//! passes the other way alone. A worker prints a line for each check of a page, and
//! then one for the page. The driver is modelled on std/Build/Step/Run.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const NativeText = @import("text");
const Checks = @import("values/Checks.zig");
const Document = @import("Document.zig");
const judge = @import("values/judge.zig");
const Record = @import("values/Record.zig");
const Script = @import("Script.zig");
const html = @import("html.zig");
const manifest = @import("manifest.zig");
const names = @import("values/names.zig");
const xhtml = @import("xhtml.zig");

/// The native text stack, whose fonts the lengths of a font measure, and a
/// renderer that draws nothing.
const Backend = struct {
    pub const Renderer = zui.testing.Backend.Renderer;
    pub const Text = NativeText;
};

/// How many pages one worker is given at a time.
const batch_size = 8;

/// How long a worker may print nothing before the page it is on counts as
/// hung.
const timeout_seconds = 180;

/// How many bytes of addresses a worker may take.
const worker_memory = 4 << 30;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 5) usage(args[0]);
    const is_worker = std.mem.eql(u8, args[1], "worker");
    const root_path = args[if (is_worker) 3 else 2];
    var root = Io.Dir.cwd().openDir(io, root_path, .{}) catch |err|
        std.process.fatal("cannot open the checkout of web-platform-tests at {s}: {t}; tests/wpt/fetch.sh makes it", .{ root_path, err });
    defer root.close(io);
    if (is_worker) return worker(gpa, io, root, std.meta.stringToEnum(judge.Start, args[2]) orelse usage(args[0]), args[4..]);
    if (!std.mem.eql(u8, args[1], "run")) usage(args[0]);
    var driver: Driver = .{
        .arena = arena,
        .gpa = gpa,
        .io = io,
        .root = root,
        .root_path = args[2],
        .out_path = args[3],
        .record_path = args[4],
        .self_path = try std.process.executablePathAlloc(io, arena),
    };
    var i: usize = 5;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--quick")) {
            driver.is_quick = true;
        } else if (std.mem.eql(u8, args[i], "--starting")) {
            driver.start = .starting_style;
        } else if (std.mem.eql(u8, args[i], "--gains") and i + 2 < args.len) {
            driver.gains = .{ .record_path = args[i + 1], .lost_path = args[i + 2] };
            i += 2;
        } else if (std.mem.eql(u8, args[i], "--jobs") and i + 1 < args.len) {
            i += 1;
            driver.jobs = std.fmt.parseInt(u32, args[i], 10) catch usage(args[0]);
        } else usage(args[0]);
    }
    return driver.drive();
}

fn usage(name: []const u8) noreturn {
    std.process.fatal(
        \\usage: {s} run <root> <out> <record> [--quick | --starting] [--gains <file> <lost>] [--jobs <n>]
        \\       {s} worker <start> <root> <page>...
    , .{ name, name });
}

/// What stands before a line about one check.
const check_mark = "\t";

fn worker(gpa: Allocator, io: Io, root: Io.Dir, start: judge.Start, pages: []const []const u8) !void {
    limitMemory();
    var buffer: [16 << 10]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const out = &stdout.interface;
    for (pages) |path| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        try runPage(arena_state.allocator(), gpa, io, root, start, path, out);
        try out.flush();
    }
}

/// Has an allocation past `worker_memory` fail in this process, on systems
/// that have such a limit.
fn limitMemory() void {
    if (@import("builtin").os.tag == .windows or std.posix.rlimit_resource == void) return;
    var limits = std.posix.getrlimit(.AS) catch return;
    limits.cur = @min(worker_memory, limits.max);
    std.posix.setrlimit(.AS, limits) catch {};
}

/// Prints what comes of each check of the page at `path`, and then the page.
fn runPage(arena: Allocator, gpa: Allocator, io: Io, root: Io.Dir, start: judge.Start, path: []const u8, out: *Io.Writer) !void {
    const bytes = try root.readFileAlloc(io, path, arena, .limited(16 << 20));
    if (start == .starting_style and !Checks.hasMotions(bytes)) return out.print("{s}\t0\t0\t\n", .{path});
    const document = load(arena, path, bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.MalformedXml => return out.print("{s}\t0\t0\tXML that the reader refuses\n", .{path}),
    };
    var checks: Checks = .{};
    const why = try Script.runChecks(gpa, arena, io, root, path, &document, &checks);
    const results = try judge.judge(Backend, arena, .{ .gpa = gpa, .io = io, .root = root, .path = path }, .{ .stack = .{ .stem_darkening = false } }, &checks, start);
    for (checks.list.items, results) |*check, result| {
        try out.print(check_mark ++ "{t}\t{t}\t{s}\t", .{ result.verdict, check.kind, if (check.property.len == 0) "-" else check.property });
        try writePlain(out, try names.nameOf(arena, check));
        try out.writeAll("\t");
        try writePlain(out, result.why);
        try out.writeAll("\n");
    }
    try out.print("{s}\t{d}\t{d}\t{s}\n", .{ path, checks.list.items.len, checks.others, why orelse "" });
}

fn load(arena: Allocator, path: []const u8, bytes: []const u8) !Document {
    const extension = Io.Dir.path.extension(path);
    if (std.ascii.eqlIgnoreCase(extension, ".html") or std.ascii.eqlIgnoreCase(extension, ".htm")) return html.parse(arena, bytes);
    var failure: xhtml.Failure = undefined;
    return xhtml.parse(arena, bytes, &failure);
}

/// Writes `text` on one line, with no tab.
fn writePlain(out: *Io.Writer, text: []const u8) Io.Writer.Error!void {
    for (text) |c| try out.writeByte(if (c < 0x20 or c == 0x7f) ' ' else c);
}

/// What came of one page, as its worker printed it.
const Outcome = struct {
    /// Why the page's script was not read to its end, or how zui crashed.
    why: []const u8 = "",
    is_crash: bool = false,
    /// The names that each check of the page with that name passes.
    passes: Record.Passes = .empty,
    /// The lines of its checks.
    checks: []const []const u8 = &.{},

    fn isPassed(check: []const u8) bool {
        return std.mem.startsWith(u8, check, "pass\t");
    }

    /// The key of the name in the line of a check.
    fn keyOf(check: []const u8) Record.Key {
        var fields = std.mem.splitScalar(u8, check, '\t');
        for (0..3) |_| _ = fields.next();
        return Record.keyOf(fields.next().?);
    }

    fn keep(outcome: *Outcome, arena: Allocator) Allocator.Error!void {
        for (outcome.checks) |check| if (isPassed(check)) try outcome.passes.put(arena, keyOf(check), {});
        for (outcome.checks) |check| if (!isPassed(check)) {
            _ = outcome.passes.swapRemove(keyOf(check));
        };
    }
};

const Driver = struct {
    /// Holds what outlives a page.
    arena: Allocator,
    gpa: Allocator,
    io: Io,
    root: Io.Dir,
    root_path: []const u8,
    out_path: []const u8,
    record_path: []const u8,
    self_path: []const u8,
    gains: ?Gains = null,
    is_quick: bool = false,
    start: judge.Start = .before_change,
    jobs: u32 = 0,
    pages: []const []const u8 = &.{},
    outcomes: []Outcome = &.{},
    /// The first page that no task has taken.
    next: std.atomic.Value(usize) = .init(0),
    /// Guards `arena`.
    mutex: Io.Mutex = .init,

    const Gains = struct {
        /// Gets the record with each new pass.
        record_path: []const u8,
        /// Gets what a run without gains fails on, empty when that is nothing.
        lost_path: []const u8,
    };

    fn drive(driver: *Driver) !void {
        const arena = driver.arena;
        const io = driver.io;
        const start = Io.Clock.awake.now(io);
        const cwd = Io.Dir.cwd();
        const text = cwd.readFileAlloc(io, driver.record_path, arena, .limited(64 << 20)) catch |err| switch (err) {
            error.FileNotFound => "",
            else => return err,
        };
        var record: Record = Record.parse(arena, text) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.MalformedRecord => std.process.fatal("{s} has a line that names no checks of a page", .{driver.record_path}),
        };
        // Only a check of the record starts wrong from a starting style alone.
        const is_whole = !driver.is_quick and driver.start == .before_change;
        driver.pages = if (is_whole) try driver.discover() else record.pages.keys();
        driver.outcomes = try arena.alloc(Outcome, driver.pages.len);
        @memset(driver.outcomes, .{});
        const jobs = if (driver.jobs != 0) driver.jobs else @as(u32, @intCast(std.Thread.getCpuCount() catch 1));
        var group: Io.Group = .init;
        for (0..jobs) |_| try group.concurrent(io, runBatches, .{driver});
        try group.await(io);
        try driver.report(&record, start);
    }

    /// The pages that load a file whose functions `Checks` gives.
    fn discover(driver: *Driver) ![]const []const u8 {
        const arena = driver.arena;
        const io = driver.io;
        var dir = try driver.root.openDir(io, "css", .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(driver.gpa);
        defer walker.deinit(io);
        var pages: std.ArrayList([]const u8) = .empty;
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            const path = try arena.print("css/{s}", .{entry.path});
            if (manifest.byName(path) != .page) continue;
            const bytes = try entry.dir.readFileAlloc(io, entry.basename, driver.gpa, .limited(16 << 20));
            defer driver.gpa.free(bytes);
            if (!Checks.isPage(bytes)) continue;
            try pages.append(arena, path);
        }
        std.mem.sort([]const u8, pages.items, {}, struct {
            fn lessThan(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lessThan);
        return pages.items;
    }

    /// Runs batches of pages until none are left.
    fn runBatches(driver: *Driver) Io.Cancelable!void {
        while (true) {
            var first = driver.next.fetchAdd(batch_size, .monotonic);
            const stop = @min(first + batch_size, driver.pages.len);
            if (first >= stop) return;
            var end = stop;
            while (first < stop) {
                if (end == first) end = stop;
                first = driver.runBatch(first, end) catch |err| switch (err) {
                    error.Canceled => return error.Canceled,
                    // What the worker had printed is lost, so each of its pages
                    // runs alone.
                    error.Timeout => if (end > first + 1) {
                        end = first + 1;
                        continue;
                    } else first: {
                        driver.outcomes[first] = .{ .why = "no end", .is_crash = true };
                        break :first first + 1;
                    },
                    else => first: {
                        driver.outcomes[first] = .{ .why = @errorName(err), .is_crash = true };
                        break :first first + 1;
                    },
                };
            }
        }
    }

    /// Runs the pages from `first` up to `stop` in one worker, and returns the
    /// first that it did not finish, once it knows why.
    fn runBatch(driver: *Driver, first: usize, stop: usize) !usize {
        const gpa = driver.gpa;
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ driver.self_path, "worker", @tagName(driver.start), driver.root_path });
        try argv.appendSlice(gpa, driver.pages[first..stop]);
        const result = try std.process.run(gpa, driver.io, .{
            .argv = argv.items,
            .timeout = .{ .duration = .{ .raw = .fromSeconds(timeout_seconds), .clock = .awake } },
        });
        defer gpa.free(result.stdout);
        defer gpa.free(result.stderr);
        driver.mutex.lockUncancelable(driver.io);
        defer driver.mutex.unlock(driver.io);
        const arena = driver.arena;
        var next = first;
        var checks: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.tokenizeScalar(u8, result.stdout, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, check_mark)) {
                try checks.append(arena, try arena.dupe(u8, line[check_mark.len..]));
                continue;
            }
            if (next == stop) break;
            const why = line[std.mem.findScalarLast(u8, line, '\t').? + 1 ..];
            driver.outcomes[next] = .{ .why = try arena.dupe(u8, why), .checks = checks.items };
            try driver.outcomes[next].keep(arena);
            checks = .empty;
            next += 1;
        }
        if (next == stop) return stop;
        driver.outcomes[next] = .{ .why = try arena.dupe(u8, reasonOf(result.stderr)), .is_crash = true };
        return next + 1;
    }

    /// The line of what a crashed worker wrote to stderr that says why.
    fn reasonOf(text: []const u8) []const u8 {
        for ([_][]const u8{ "panic: ", "fault at", "error: " }) |start| {
            const at = std.mem.find(u8, text, start) orelse continue;
            const line = text[at..][0 .. std.mem.findScalar(u8, text[at..], '\n') orelse (text.len - at)];
            return line[0..@min(line.len, 200)];
        }
        return "no reason";
    }

    /// Prints why the run from starting styles left checks out, and how many each time.
    fn printLeftOut(driver: *const Driver, out: *Io.Writer) !void {
        var reasons: std.array_hash_map.String(usize) = .empty;
        for (driver.outcomes) |*outcome| for (outcome.checks) |check| {
            if (!std.mem.startsWith(u8, check, "unread\t")) continue;
            const entry = try reasons.getOrPutValue(driver.arena, check[std.mem.findScalarLast(u8, check, '\t').? + 1 ..], 0);
            entry.value_ptr.* += 1;
        };
        for (reasons.keys(), reasons.values()) |reason, count| try out.print("  left out, {s}: {d}\n", .{ reason, count });
    }

    fn report(driver: *Driver, record: *Record, start: Io.Timestamp) !void {
        const arena = driver.arena;
        const io = driver.io;
        var out_dir = try Io.Dir.cwd().createDirPathOpen(io, driver.out_path, .{});
        defer out_dir.close(io);
        var tsv: Io.Writer.Allocating = .init(arena);
        var counts: std.EnumArray(judge.Verdict, usize) = .initFill(0);
        var unread: usize = 0;
        var crashed: usize = 0;
        for (driver.pages, driver.outcomes) |path, *outcome| {
            for (outcome.checks, 0..) |check, i| {
                try tsv.writer.print("{s}\t{d}\t{s}\n", .{ path, i, check });
                counts.getPtr(std.meta.stringToEnum(judge.Verdict, check[0..std.mem.findScalar(u8, check, '\t').?]).?).* += 1;
            }
            if (outcome.why.len == 0) continue;
            try tsv.writer.print("{s}\t-\t{s}\t{s}\n", .{ path, if (outcome.is_crash) "crash" else "script", outcome.why });
            if (outcome.is_crash) crashed += 1 else unread += 1;
        }
        // The quick run leaves the results of a whole one where they are.
        if (!driver.is_quick) try out_dir.writeFile(io, .{ .sub_path = if (driver.start == .starting_style) "starting.tsv" else "values.tsv", .data = tsv.written() });

        var buffer: [4096]u8 = undefined;
        var stdout = Io.File.stdout().writerStreaming(io, &buffer);
        const out = &stdout.interface;
        defer out.flush() catch {};
        var total: usize = 0;
        for (counts.values) |count| total += count;
        try out.print("{d} checks of values on {d} pages{s} in {d}s:", .{ total, driver.pages.len, if (driver.start == .starting_style) ", their transitions from a starting style," else "", start.durationTo(Io.Clock.awake.now(io)).toSeconds() });
        for (std.enums.values(judge.Verdict)) |verdict| try out.print(" {d} {t}", .{ counts.get(verdict), verdict });
        try out.print("; {d} pages not read to their end, {d} crashed\n", .{ unread, crashed });
        if (driver.start == .starting_style) try driver.printLeftOut(out);

        var failures: Io.Writer.Allocating = .init(arena);
        var lost: usize = 0;
        for (driver.pages, driver.outcomes) |path, *outcome| {
            if (outcome.is_crash) try failures.writer.print("  {s}: crashed: {s}\n", .{ path, outcome.why });
            const passes = record.pages.get(path) orelse continue;
            for (passes.keys()) |key| {
                if (outcome.passes.contains(key)) continue;
                const found = for (outcome.checks) |check| {
                    if (!Outcome.isPassed(check) and std.mem.eql(u8, &Outcome.keyOf(check), &key)) break check;
                } else null;
                // The other run tells of what this one does not read.
                if (driver.start == .starting_style and (found == null or std.mem.startsWith(u8, found.?, "unread\t"))) continue;
                lost += 1;
                if (lost > max_named) continue;
                const check = found orelse {
                    try failures.writer.print("  {s}: the check {s} is no longer made\n", .{ path, key });
                    continue;
                };
                const how = if (driver.start == .starting_style) "passes, but not from a starting style" else "no longer passes";
                try failures.writer.print("  {s} {s}: {s}\n", .{ path, how, check });
            }
        }
        if (lost != 0) try failures.writer.print("{d} recorded checks {s}\n", .{ lost, if (driver.start == .starting_style) "do not pass from a starting style" else "no longer pass" });

        if (driver.gains) |gains| {
            const cwd = Io.Dir.cwd();
            var gained: usize = 0;
            for (driver.pages, driver.outcomes) |page, *outcome| gained += try record.add(arena, page, &outcome.passes);
            var written: Io.Writer.Allocating = .init(arena);
            try record.write(&written.writer);
            try cwd.writeFile(io, .{ .sub_path = gains.record_path, .data = written.written() });
            try cwd.writeFile(io, .{ .sub_path = gains.lost_path, .data = failures.written() });
            try out.print("recorded {d} new passes\n", .{gained});
            return;
        }
        try out.writeAll(failures.written());
        if (failures.written().len != 0) {
            try out.flush();
            std.process.exit(1);
        }
    }

    /// How many lost checks a run names.
    const max_named = 40;
};
