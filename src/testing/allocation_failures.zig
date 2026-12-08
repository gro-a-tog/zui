//! A check that every allocation of a frame can fail: the frame fails with
//! `error.OutOfMemory`, the window draws the next frames as if the failure
//! had never been, and closing it leaks nothing.
//!
//! zui keeps the first allocation failure of a frame and fails the frame,
//! and a later frame does the work again (`docs/design.md`, "Errors"). Each
//! stage needs its own care for that: a list half grown, a mark cleared
//! before the work it stands for, a record kept for a view that never
//! rendered. A test of one failure shows one path. This runs them all.
//!
//! Modelled on `checkAllAllocationFailures` of std/testing.zig: a test
//! function runs once to count the allocations, and then once for each of
//! them with it failing, with `std.testing.FailingAllocator` and every
//! resize failing, so that a list that grows allocates and the count holds.
//! Where std fails any allocation of the function, this fails only those of
//! the frame that the function hands to `Run.frame`, so that the function
//! can open its window and set up what the frame changes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const FailingAllocator = std.testing.FailingAllocator;
const Record = @import("../scene.zig").Record;
const stale = @import("../debug/stale.zig");
const Window = @import("../testing.zig").Window;

/// The most frames a window may take to settle.
pub const max_frames = 64;

pub const Error = error{
    /// The frame succeeded although an allocation failed.
    SwallowedOutOfMemoryError,
    /// The frame allocated less than it did when nothing failed.
    NondeterministicMemoryUsage,
    /// After the failed frame, the window drew other records than it does
    /// when nothing fails.
    WrongFrameAfterFailure,
    /// The test function did not hand a frame to `Run.frame`.
    NoFrame,
    /// Closing the window freed less than the window allocated.
    MemoryLeakDetected,
    /// The window still had something to draw after `max_frames` frames.
    FrameLoop,
};

/// One run of a test function: the allocator its window must use, and the
/// frame it checks.
pub const Run = struct {
    failing: FailingAllocator,
    mode: Mode,
    /// The records that a window which failed nothing draws once it
    /// settles after the frame, which the first run keeps.
    wanted: []Record = &.{},
    /// How many allocations the frame made in the first run.
    needed: usize = 0,
    has_frame: bool = false,

    pub const Mode = union(enum) {
        /// The first run, which fails nothing.
        count,
        /// A run that fails the allocation of the frame with this index.
        fail: usize,
    };

    /// The allocator that the window of the test function must use.
    pub fn allocator(run: *Run) Allocator {
        return run.failing.allocator();
    }

    /// Runs frames until `window` has nothing left to draw.
    pub fn settle(run: *Run, window: *Window) !void {
        _ = run;
        var frames: u32 = 0;
        while (window.needsFrame()) : (frames += 1) {
            if (frames == max_frames) return error.FrameLoop;
            try window.frame();
        }
    }

    /// Runs the frame under check. The first run counts its allocations
    /// and keeps what the window draws once it settles. A later run fails
    /// one of those allocations, expects the frame to fail, lets the
    /// window settle with nothing failing, and expects it to draw what the
    /// first run kept.
    pub fn frame(run: *Run, window: *Window) !void {
        if (run.has_frame) @panic("a test function of checkFrame hands it one frame");
        run.has_frame = true;
        // The stale-view check allocates for itself after the frame and
        // keeps the frame's result whatever it meets, so it would count as
        // a frame that swallowed a failure.
        if (stale.is_compiled) window.core.stale_check.is_on = false;
        const gpa = run.failing.internal_allocator;
        switch (run.mode) {
            .count => {
                const start = run.failing.alloc_index;
                try window.frame();
                run.needed = run.failing.alloc_index - start;
                try run.settle(window);
                run.wanted = try window.renderer.records(gpa);
            },
            .fail => |index| {
                const start = run.failing.alloc_index;
                run.failing.fail_index = start + index;
                if (window.frame()) |_| {
                    if (run.failing.has_induced_failure) {
                        report(&run.failing, "the frame succeeded although allocation {d} of {d} failed", .{ index, run.needed });
                        return error.SwallowedOutOfMemoryError;
                    }
                    std.testing.failPrint("\nthe frame made {d} allocations where it made {d} before\n", .{ run.failing.alloc_index - start, run.needed });
                    return error.NondeterministicMemoryUsage;
                } else |err| switch (err) {
                    error.OutOfMemory => {},
                    else => |other| return other,
                }
                run.failing.fail_index = std.math.maxInt(usize);
                try run.settle(window);
                const drawn = try window.renderer.records(gpa);
                defer gpa.free(drawn);
                if (!std.mem.eql(u8, std.mem.sliceAsBytes(drawn), std.mem.sliceAsBytes(run.wanted))) {
                    report(&run.failing, "after allocation {d} of {d} failed, the next frames drew {d} records where a window that failed nothing draws {d}, or other ones", .{ index, run.needed, drawn.len, run.wanted.len });
                    return error.WrongFrameAfterFailure;
                }
            },
        }
    }
};

/// Runs `test_fn` once with nothing failing, and then once for each
/// allocation of the frame it hands to `Run.frame`, failing that one. Each
/// failed frame must fail with `error.OutOfMemory`, the frames after it
/// must draw what the first run drew, and the window must free all it
/// allocated. On a breach it prints which allocation failed and where, and
/// returns the reason.
///
/// `test_fn` takes a `*Run` and then `extra_args`. It opens a window with
/// `run.allocator()`, sets up its state from the start each time, hands one
/// frame to `run.frame`, and closes the window before it returns.
pub fn checkFrame(gpa: Allocator, comptime test_fn: anytype, extra_args: anytype) !void {
    var first: Run = .{ .failing = .init(gpa, .{ .resize_fail_index = 0 }), .mode = .count };
    try @call(.auto, test_fn, .{&first} ++ extra_args);
    defer gpa.free(first.wanted);
    if (!first.has_frame) return error.NoFrame;
    for (0..first.needed) |index| {
        var run: Run = .{ .failing = .init(gpa, .{ .resize_fail_index = 0 }), .mode = .{ .fail = index }, .wanted = first.wanted, .needed = first.needed };
        try @call(.auto, test_fn, .{&run} ++ extra_args);
        if (run.failing.allocated_bytes != run.failing.freed_bytes) {
            report(&run.failing, "after allocation {d} of {d} failed, closing the window freed {d} of {d} bytes", .{ index, first.needed, run.failing.freed_bytes, run.failing.allocated_bytes });
            return error.MemoryLeakDetected;
        }
    }
}

/// Prints `format` with `args` as `failPrint` of std/testing.zig does, and
/// where the allocation that failed was made.
fn report(failing: *FailingAllocator, comptime format: []const u8, args: anytype) void {
    std.testing.failPrint("\n" ++ format ++ "\nthe allocation that failed:\n{f}", args ++ .{std.debug.FormatStackTrace{ .stack_trace = failing.getStackTrace() }});
}

const testing = std.testing;
const Ui = @import("../Ui.zig");

/// What the views of these tests show: how many rows, and a revision that
/// moves on with each change.
const Rows = struct {
    count: u32 = 0,
    revision: u32 = 0,
};

/// A row that a list mounts: a text in a box that a sheet may style.
const Row = struct {
    pub const Props = struct { index: u32, revision: u32 };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .classes = &.{.named("row")}, .padding = .all(2), .background = .rgb(0xeeeeee) });
        defer ui.close(box);
        ui.print("row {d} of revision {d}", .{ props.index, props.revision }, .{});
    }
};

/// A list of rows in a column that scrolls, with a heading.
const List = struct {
    pub const Props = struct { rows: *const Rows };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const column = ui.scroll(.{ .width = .fill, .height = .fill, .scroll = .vertical, .gap = 4 });
        defer ui.close(column);
        ui.print("{d} rows", .{props.rows.count}, .{ .size = 18 });
        for (0..props.rows.count) |i| {
            _ = ui.mount(Row, .{ .index = @intCast(i), .revision = props.rows.revision }, .{ .id = .index(i), .width = .fill });
        }
    }
};

/// Opens a list of two rows, styled by `sheet` when it has one, and checks
/// the frame that grows it to eight.
fn growList(run: *Run, sheet: ?[]const u8) !void {
    var rows: Rows = .{ .count = 2 };
    var window: Window = try .init(run.allocator(), testing.io, List, .{ .rows = &rows }, .{ .size = .{ .w = 200, .h = 400 }, .sheet = sheet });
    defer window.deinit();
    try run.settle(&window);
    rows = .{ .count = 8, .revision = 1 };
    window.invalidate();
    try run.frame(&window);
}

test "every allocation of a frame that mounts new views can fail" {
    try checkFrame(testing.allocator, growList, .{null});
}

test "every allocation of a frame that a sheet styles can fail" {
    try checkFrame(testing.allocator, growList, .{".row { background: #336699; padding: 6px; } .row:hover { background: #3388aa; }"});
}
