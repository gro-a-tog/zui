//! When each stage of a frame ran, for Tracy's viewer and for the probes
//! under `.audit/probes/`. Every call compiles to nothing in a build that
//! asks for neither, so a frame costs what it cost without them.
//!
//! With `-Dtracy` the program links Tracy's client, listens on port 8086,
//! and sends a viewer zones, frame marks, plots, messages and thread names
//! from its start. The viewer must be Tracy 0.13.1, the client's release.
//! `-Dtracy` fetches Tracy, and a build without it fetches nothing.
//!
//! With `-Dtrace-marks` each `mark` also writes a line to stderr, such as
//! `zui-stage gpu/takeover-end 1764700000123456789`, in nanoseconds of the
//! wall clock, which the start-up probes read from the compositor's log. A
//! mark in the source moves with its code, where a patch of prints stopped
//! applying whenever its files moved.
//!
//! The calls are those of the owner's engine, `src/trace.zig` of
//! `gamedev/engine`, so that one viewer serves both. The lines on stderr
//! are written as `std.log.defaultLog` (std/log.zig) writes its own: with
//! stderr locked through `std.Options.debug_io`, the `Io` that std keeps
//! for debugging, so a mark needs no `io` from its caller.

const std = @import("std");
const hang = @import("debug/hang.zig");
const options = @import("trace_options");
const tracy = if (enabled) @import("trace/ffi/tracy.zig") else struct {};

/// Whether the build links Tracy's client (`-Dtracy`).
pub const enabled = options.tracy;
/// Whether each mark also writes a line to stderr (`-Dtrace-marks`).
pub const marks = options.marks;

/// A stretch of a thread's time that the viewer shows under a name. Zones
/// on one thread nest: end each before the one it began inside.
pub const Zone = struct {
    context: if (enabled) tracy.ZoneContext else void,

    pub const Options = struct {
        /// Null for the function's name.
        name: ?[:0]const u8 = null,
        src: std.lang.SourceLocation,
        /// 0xRRGGBB, or 0 for the viewer's choice.
        color: u24 = 0,
    };

    pub inline fn begin(comptime zone_options: Options) Zone {
        if (hang.is_compiled) hang.enter((zone_options.name orelse zone_options.src.fn_name).ptr);
        if (!enabled) return .{ .context = {} };
        return .{ .context = tracy.zoneBegin(tracy.location(zone_options.name, zone_options.src, zone_options.color)) };
    }

    /// As `begin`, named as the program runs: the viewer tells zones apart
    /// by their names.
    pub inline fn beginNamed(comptime zone_options: Options, name: []const u8) Zone {
        if (hang.is_compiled) hang.enter((zone_options.name orelse zone_options.src.fn_name).ptr);
        if (!enabled) return .{ .context = {} };
        return .{ .context = tracy.zoneBeginNamed(zone_options.src, name, zone_options.color) };
    }

    pub inline fn end(zone: Zone) void {
        if (hang.is_compiled) hang.leave();
        if (enabled) tracy.zoneEnd(zone.context);
    }

    /// Shown with this run of the zone.
    pub inline fn value(zone: Zone, number: u64) void {
        if (enabled) tracy.zoneValue(zone.context, number);
    }

    pub inline fn text(zone: Zone, words: []const u8) void {
        if (enabled) tracy.zoneText(zone.context, words);
    }
};

/// Call when a frame reaches the screen. The viewer measures frames from
/// one mark to the next.
pub inline fn frameMark() void {
    if (enabled) tracy.frameMark();
}

/// Adds a point to the graph `name`. The viewer tells graphs apart by
/// `name`'s address, so it must live for the whole run.
pub inline fn plot(name: [:0]const u8, number: anytype) void {
    if (!enabled) return;
    switch (@typeInfo(@TypeOf(number))) {
        .int, .comptime_int => tracy.plotInt(name, @intCast(number)),
        .float, .comptime_float => tracy.plotFloat(name, number),
        else => @compileError("plot takes a number"),
    }
}

/// Adds a point to a graph for each field of the struct `fields`, each
/// named `<prefix>.<field>`, such as `frame.layouts` for a field of
/// `Window.FrameStats`.
pub inline fn plotFields(comptime prefix: []const u8, fields: anytype) void {
    if (!enabled) return;
    inline for (@typeInfo(@TypeOf(fields)).@"struct".field_names) |name| {
        plot(prefix ++ "." ++ name, @field(fields, name));
    }
}

/// Set once, before the graph's first point.
pub inline fn plotConfig(name: [:0]const u8, plot_options: PlotOptions) void {
    if (enabled) tracy.plotConfig(name, @backingInt(plot_options.format), plot_options.step, plot_options.fill, plot_options.color);
}

pub const PlotOptions = struct {
    format: PlotFormat = .number,
    /// Steps instead of lines.
    step: bool = false,
    fill: bool = true,
    /// 0xRRGGBB, or 0 for the viewer's choice.
    color: u24 = 0,
};

/// Tracy's values.
pub const PlotFormat = enum(i32) {
    number = 0,
    /// Bytes.
    memory = 1,
    /// 0 to 100.
    percentage = 2,
    watts = 3,
};

/// To the viewer's message log.
pub inline fn message(words: []const u8) void {
    if (enabled) tracy.message(words);
}

/// Shown with the whole capture.
pub inline fn appInfo(words: []const u8) void {
    if (enabled) tracy.appInfo(words);
}

/// Names the calling thread in the viewer.
pub inline fn setThreadName(comptime name: [:0]const u8) void {
    if (enabled) tracy.setThreadName(name);
}

/// Marks a moment by its name, such as `gpu/takeover-end`: a message in the
/// viewer's log, and with `-Dtrace-marks` the line `zui-stage <name> <ns>`
/// on stderr.
pub inline fn mark(comptime name: []const u8) void {
    if (hang.is_compiled) hang.note(std.fmt.comptimePrint("{s}", .{name}));
    if (enabled) tracy.message(name);
    if (marks) writeLine(writeMark, .{ name, now() });
}

/// Writes `format` with `args` as a line, to the viewer's log and with
/// `-Dtrace-marks` to stderr, for a fact a probe reads that is more than a
/// moment, such as whether the driver took a pipeline from its cache. The
/// viewer gets at most 255 bytes of it.
pub inline fn print(comptime format: []const u8, args: anytype) void {
    if (enabled) {
        var buffer: [255]u8 = undefined;
        tracy.message(std.mem.print(&buffer, format, args) catch &buffer);
    }
    if (marks) writeLine(writePrint(format, @TypeOf(args)), .{args});
}

/// The waits of a thread that sleeps until it has work, such as the loop of
/// an app. The viewer shows each wait as a zone named `wait`, and with
/// `-Dtrace-marks` each stretch between two waits is the line
/// `zui-busy <from> <to>` on stderr, which
/// `.audit/probes/startup-stall/stall.py` reads.
pub const Waits = struct {
    /// When the last wait ended, by the wall clock, or 0 before the first.
    since: if (marks) i96 else void = if (marks) 0 else {},
    zone: if (enabled) ?tracy.ZoneContext else void = if (enabled) null else {},

    /// Call right before the thread waits.
    pub inline fn begin(waits: *Waits) void {
        if (marks and waits.since != 0) writeLine(writeBusy, .{ waits.since, now() });
        if (enabled) waits.zone = tracy.zoneBegin(tracy.location("wait", @src(), 0));
    }

    /// Call right after the wait returns.
    pub inline fn end(waits: *Waits) void {
        if (enabled) if (waits.zone) |zone| tracy.zoneEnd(zone);
        if (enabled) waits.zone = null;
        if (marks) waits.since = now();
    }
};

/// The wall clock in nanoseconds, which the probes compare with the time
/// they launched a program at.
fn now() i96 {
    return std.Io.Clock.real.now(std.Options.debug_io).toNanoseconds();
}

/// Writes one line to stderr with `write`, as `std.log.defaultLog` writes a
/// message, ignoring errors.
fn writeLine(comptime write: anytype, args: anytype) void {
    const io = std.Options.debug_io;
    const previous = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(previous);
    var buffer: [128]u8 = undefined;
    const stderr = std.debug.lockStderr(&buffer);
    defer std.debug.unlockStderr();
    @call(.auto, write, .{&stderr.file_writer.interface} ++ args) catch {};
}

fn writeMark(writer: *std.Io.Writer, name: []const u8, ns: i96) std.Io.Writer.Error!void {
    try writer.print("zui-stage {s} {d}\n", .{ name, ns });
}

fn writeBusy(writer: *std.Io.Writer, from: i96, to: i96) std.Io.Writer.Error!void {
    try writer.print("zui-busy {d} {d}\n", .{ from, to });
}

fn writePrint(comptime format: []const u8, comptime Args: type) fn (*std.Io.Writer, Args) std.Io.Writer.Error!void {
    return struct {
        fn write(writer: *std.Io.Writer, args: Args) std.Io.Writer.Error!void {
            try writer.print(format ++ "\n", args);
        }
    }.write;
}

const testing = std.testing;

test "without Tracy, everything is callable and does nothing" {
    if (enabled) return error.SkipZigTest;
    const zone = Zone.begin(.{ .src = @src(), .name = "test", .color = 0xff0000 });
    Zone.beginNamed(.{ .src = @src() }, "named").end();
    zone.value(3);
    zone.text("three");
    zone.end();
    frameMark();
    plot("things", 3);
    plot("seconds", 0.5);
    plotFields("frame", struct { layouts: u32 = 2, segments_painted: u32 = 1 }{});
    plotConfig("share", .{ .format = .percentage, .step = true, .fill = false });
    message("hello");
    appInfo("test");
    setThreadName("test");
    var waits: Waits = .{};
    waits.begin();
    waits.end();
    if (!marks) {
        mark("test");
        print("zui-test {d}", .{3});
        try testing.expectEqual(0, @sizeOf(Waits));
    }
}

test "a mark, a stretch between waits and a printed fact are the lines the probes read" {
    var bytes: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    try writeMark(&writer, "gpu/takeover-end", 1764700000123456789);
    try writeBusy(&writer, 10, 25);
    try writePrint("zui-cache {s} format {t}", struct { []const u8, PlotFormat })(&writer, .{ "hit", .memory });
    try testing.expectEqualStrings(
        \\zui-stage gpu/takeover-end 1764700000123456789
        \\zui-busy 10 25
        \\zui-cache hit format memory
        \\
    , writer.buffered());
}
