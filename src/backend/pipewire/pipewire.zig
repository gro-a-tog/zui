//! Sound through PipeWire: an output that plays what a source gives it on
//! the stream of a thread loop, and tells the source when each part of it
//! is heard.
//!
//! `Output(Source)` is made for the type it plays, as `std.Io.Queue(Elem)`
//! (std/Io.zig) is made for the type it holds, so that this module knows
//! nothing of what the sound is. `zui.video` makes it of its `Sound`. A
//! `Source` has:
//!
//! - `format`, with `sample_rate: u32` and `channel_count: u8`.
//! - `fn read(source: *Source, io: Io, into: []f32) Taken`, which takes the
//!   next moments of sound into `into`, as many as it has, without
//!   waiting, and returns how many (`moments`), the place of the first
//!   (`place`, an `Io.Duration`), and a `serial` to say it by.
//! - `fn noteHeard(source: *Source, io: Io, serial: u32, place:
//!   Io.Duration, at: Io.Timestamp) void`, which the output calls with
//!   the place a `read` returned and when that sound reaches the speaker,
//!   on `Io.Clock.awake`.
//!
//! Three threads of PipeWire's live while an output lives. The loop's
//! thread speaks to the daemon. The data thread calls `process` once for
//! each cycle of the graph while the output plays: it reads the source
//! into the stream's buffer, fills what the source did not give with
//! silence, and says when the first of it is heard, which is now plus
//! what the stream holds and the graph's delay. The third is the thread
//! of the module that asks the system for the data thread's priority,
//! and sleeps once it has. An output that is silent asks for nothing,
//! and all three sleep.
//!
//! An output is made with `create` and freed with `destroy`, as
//! `std.heap.ArenaAllocator` and `std.Thread.Pool` name what allocates
//! itself: PipeWire keeps a pointer to it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const pw = @import("ffi/pw.zig");

pub const Format = pw.Format;
pub const Label = pw.Label;
pub const max_channels = pw.max_channels;

/// What an output is asked to do.
pub const Mode = enum {
    /// It asks its source for nothing.
    silent,
    /// It reads its source for each cycle of the graph.
    playing,
    /// It reads its source until the source has no more, lets PipeWire
    /// play what it holds, and falls silent.
    ending,
};

pub const CreateError = Allocator.Error || pw.Error;

pub fn Output(comptime Source: type) type {
    return struct {
        gpa: Allocator,
        io: Io,
        source: *Source,
        loop: pw.Loop,
        stream: Stream,
        /// What `set` was last asked for. The caller's thread's alone.
        mode: Mode = .silent,
        /// Whether `process` drains the stream once the source runs
        /// short.
        is_ending: std.atomic.Value(bool) = .init(false),
        /// Whether the daemon went away or refused the stream.
        is_lost: std.atomic.Value(bool) = .init(false),
        /// How often `process` ran.
        cycles: std.atomic.Value(u64) = .init(0),
        /// How often the stream played out and fell silent.
        drains: std.atomic.Value(u64) = .init(0),

        const Self = @This();
        const Stream = pw.Stream(Self);

        /// Connects to the daemon and offers it a stream of the source's
        /// format, which is silent until `set`. `source` outlives the
        /// output. Fails with `ConnectionRefused` when no daemon answers.
        pub fn create(gpa: Allocator, io: Io, source: *Source, label: Label) CreateError!*Self {
            const output = try gpa.create(Self);
            errdefer gpa.destroy(output);
            pw.init();
            errdefer pw.deinit();
            var loop: pw.Loop = try .init("zui-sound");
            errdefer loop.deinit();
            output.* = .{
                .gpa = gpa,
                .io = io,
                .source = source,
                .loop = loop,
                .stream = undefined,
            };
            output.stream = try .init(loop, output, .{
                .sample_rate = source.format.sample_rate,
                .channel_count = source.format.channel_count,
            }, label);
            errdefer output.stream.deinit();
            try output.stream.connect();
            try loop.start();
            return output;
        }

        /// Stops PipeWire's threads and closes the stream. What the graph
        /// still held is not played.
        pub fn destroy(output: *Self) void {
            output.loop.stop();
            output.stream.deinit();
            output.loop.deinit();
            pw.deinit();
            output.gpa.destroy(output);
        }

        /// Has the output do `mode` from now on. A call with the mode it
        /// has does nothing.
        pub fn set(output: *Self, mode: Mode) void {
            if (mode == output.mode) return;
            output.mode = mode;
            output.is_ending.store(mode == .ending, .release);
            output.loop.lock();
            defer output.loop.unlock();
            output.stream.setActive(mode != .silent);
        }

        /// Drops what the stream holds and has not played, after its
        /// source moved to another place.
        pub fn flush(output: *Self) void {
            output.loop.lock();
            defer output.loop.unlock();
            output.stream.flush();
        }

        /// Whether the daemon went away or refused the stream. The output
        /// then plays nothing more, and is only good to destroy.
        pub fn isLost(output: *const Self) bool {
            return output.is_lost.load(.acquire);
        }

        /// PipeWire's data thread calls this for each cycle of the graph.
        pub fn process(output: *Self) void {
            const stream = output.stream;
            const buffer = stream.dequeue() orelse return;
            const channels: usize = stream.format.channel_count;
            const asked = buffer.samples.len / channels;
            const taken = output.source.read(output.io, buffer.samples);
            _ = output.cycles.fetchAdd(1, .monotonic);
            if (taken.moments != 0) if (stream.delay()) |ahead| {
                output.source.noteHeard(output.io, taken.serial, taken.place, Io.Clock.awake.now(output.io).addDuration(ahead));
            };
            if (taken.moments < asked and output.is_ending.load(.acquire)) {
                // The source has no more. As `pw-cat` ends a file: the
                // last of it is queued, and a buffer with nothing in it
                // is not. The stream gets that one back, since it has no
                // other: kept, it leaves every later cycle without a
                // buffer, and the output that plays again silent.
                if (taken.moments != 0) stream.queue(buffer, taken.moments) else stream.putBack(buffer);
                stream.drain();
                return;
            }
            @memset(buffer.samples[taken.moments * channels ..], 0);
            stream.queue(buffer, asked);
        }

        /// PipeWire's loop thread calls this when the stream's state
        /// changes.
        pub fn stateChanged(output: *Self, state: pw.State) void {
            switch (state) {
                // A stream is unconnected before `connect`, which is no
                // change, so this is the daemon's going.
                .failed, .unconnected => output.is_lost.store(true, .release),
                .connecting, .paused, .streaming => {},
            }
        }

        /// PipeWire's loop thread calls this when the stream has played
        /// what it held after `process` drained it.
        pub fn drained(output: *Self) void {
            _ = output.drains.fetchAdd(1, .monotonic);
            output.stream.setActive(false);
        }
    };
}

test {
    _ = @import("test.zig");
}
