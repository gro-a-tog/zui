//! Typed wrappers over the calls of libpipewire that play one stream of
//! sound: the thread loop that speaks to the daemon, and a playback stream
//! of 32-bit floats on it.
//!
//! This directory is the only place that names the translated header, casts
//! a pointer, or holds a C pointer, as `src/backend/vulkan/ffi/vk.zig` is
//! for Vulkan. Each wrapper takes Zig values and turns a negative errno
//! into an error.
//!
//! PipeWire calls a stream's events with a pointer the program gave it.
//! `Stream(Listener)` takes the listener's type at compile time and casts
//! the pointer back inside, as `std.Thread.spawn` (std/Thread.zig) takes a
//! function and its arguments typed and erases them where the thread
//! starts, so that no caller holds an untyped pointer.
//!
//! The format a stream offers is a SPA pod. The header builds one with
//! `spa_format_audio_raw_build`, which the translation cannot give
//! (`.audit/patches/translate-c.md`), so `formatPod` builds the same pod
//! with the builder's calls that take no variable arguments.

const std = @import("std");
const Io = std.Io;
const assert = std.lang.assert;
const c = @import("pipewire_c");

pub const Error = error{
    OutOfMemory,
    /// No daemon answers at the socket.
    ConnectionRefused,
    Unexpected,
};

/// The most channels a stream has, which is how many positions `positions`
/// names.
pub const max_channels = 8;

/// What a stream's samples are: 32-bit floats, channel after channel for
/// each moment.
pub const Format = struct {
    /// Moments in each second.
    sample_rate: u32,
    channel_count: u8,
};

/// What a stream says of itself to the daemon, whose mixer shows it. The
/// library adds the name, the binary and the process of the program.
pub const Label = struct {
    /// The name of the stream's node.
    node: []const u8 = "zui",
    /// What plays, such as a file's name.
    title: ?[]const u8 = null,
    /// The application's id, as its desktop file names it.
    app_id: ?[]const u8 = null,
    /// The socket of the daemon, as a name in the runtime directory or a
    /// whole path. Null is the one the environment names, or `pipewire-0`.
    remote: ?[]const u8 = null,
};

/// Starts a use of the library. Each call is paired with one of `deinit`.
pub fn init() void {
    c.pw_init(null, null);
}

pub fn deinit() void {
    c.pw_deinit();
}

/// A thread of PipeWire's that runs a loop, and the lock that every call
/// into a stream of the loop from another thread holds.
pub const Loop = struct {
    handle: *c.struct_pw_thread_loop,

    pub fn init(name: [:0]const u8) Error!Loop {
        return .{ .handle = c.pw_thread_loop_new(name.ptr, null) orelse return error.OutOfMemory };
    }

    /// Stops the thread, when it runs. Every stream of the loop must be
    /// gone.
    pub fn deinit(loop: *Loop) void {
        c.pw_thread_loop_destroy(loop.handle);
        loop.* = undefined;
    }

    pub fn start(loop: Loop) Error!void {
        try check(c.pw_thread_loop_start(loop.handle));
    }

    /// Waits for the thread to end. Call it without the lock.
    pub fn stop(loop: Loop) void {
        c.pw_thread_loop_stop(loop.handle);
    }

    pub fn lock(loop: Loop) void {
        c.pw_thread_loop_lock(loop.handle);
    }

    pub fn unlock(loop: Loop) void {
        c.pw_thread_loop_unlock(loop.handle);
    }
};

/// What a stream is doing.
pub const State = enum {
    /// It failed, as when the daemon refused it.
    failed,
    /// It has no daemon: not yet, or no more.
    unconnected,
    connecting,
    /// Connected, and asked for no sound.
    paused,
    streaming,
};

/// A buffer of the stream's to fill.
pub const Buffer = struct {
    handle: *c.struct_pw_buffer,
    /// What to fill: whole moments, as many as the daemon asked for.
    samples: []f32,
};

/// A playback stream whose events go to a `Listener`, which has:
///
/// - `fn process(listener: *Listener) void`, called on PipeWire's data
///   thread when the stream wants a buffer. It must not wait.
/// - `fn stateChanged(listener: *Listener, state: State) void` and
///   `fn drained(listener: *Listener) void`, called on the loop's thread.
pub fn Stream(comptime Listener: type) type {
    return struct {
        handle: *c.struct_pw_stream,
        format: Format,

        const Self = @This();

        const events: c.struct_pw_stream_events = .{
            .version = c.PW_VERSION_STREAM_EVENTS,
            .state_changed = onStateChanged,
            .process = onProcess,
            .drained = onDrained,
        };

        fn onStateChanged(data: ?*anyopaque, old: c.enum_pw_stream_state, state: c.enum_pw_stream_state, message: [*c]const u8) callconv(.c) void {
            _ = old;
            _ = message;
            const listener: *Listener = @ptrCast(@alignCast(data.?));
            listener.stateChanged(switch (state) {
                c.PW_STREAM_STATE_UNCONNECTED => .unconnected,
                c.PW_STREAM_STATE_CONNECTING => .connecting,
                c.PW_STREAM_STATE_PAUSED => .paused,
                c.PW_STREAM_STATE_STREAMING => .streaming,
                else => .failed,
            });
        }

        fn onProcess(data: ?*anyopaque) callconv(.c) void {
            const listener: *Listener = @ptrCast(@alignCast(data.?));
            listener.process();
        }

        fn onDrained(data: ?*anyopaque) callconv(.c) void {
            const listener: *Listener = @ptrCast(@alignCast(data.?));
            listener.drained();
        }

        /// Makes a stream on `loop` that plays a movie's sound. `listener`
        /// outlives it and does not move. The stream speaks to no daemon
        /// until `connect`.
        pub fn init(loop: Loop, listener: *Listener, format: Format, label: Label) Error!Self {
            assert(format.channel_count >= 1);
            assert(format.channel_count <= max_channels);
            const properties = c.pw_properties_new(null, @as(?*anyopaque, null)) orelse return error.OutOfMemory;
            // `pw_stream_new_simple` takes the properties, also when it
            // fails.
            set(properties, c.PW_KEY_MEDIA_TYPE, "Audio");
            set(properties, c.PW_KEY_MEDIA_CATEGORY, "Playback");
            set(properties, c.PW_KEY_MEDIA_ROLE, "Movie");
            set(properties, c.PW_KEY_NODE_NAME, label.node);
            if (label.title) |title| set(properties, c.PW_KEY_MEDIA_NAME, title);
            if (label.app_id) |app_id| set(properties, c.PW_KEY_APP_ID, app_id);
            if (label.remote) |remote| set(properties, c.PW_KEY_REMOTE_NAME, remote);
            const handle = c.pw_stream_new_simple(c.pw_thread_loop_get_loop(loop.handle), "zui", properties, &events, listener) orelse
                return error.OutOfMemory;
            return .{ .handle = handle, .format = format };
        }

        /// The loop's thread must not run, or the caller holds its lock.
        pub fn deinit(stream: *Self) void {
            c.pw_stream_destroy(stream.handle);
            stream.* = undefined;
        }

        /// Connects to the daemon and offers the stream's format to
        /// whatever sink the session manager chooses. The stream starts
        /// inactive, and `process` runs on the data thread once it is
        /// active and linked.
        pub fn connect(stream: Self) Error!void {
            var buffer: [1024]u8 align(8) = undefined;
            var params = [1][*c]const c.struct_spa_pod{formatPod(&buffer, stream.format)};
            const flags = c.PW_STREAM_FLAG_AUTOCONNECT | c.PW_STREAM_FLAG_MAP_BUFFERS | c.PW_STREAM_FLAG_RT_PROCESS | c.PW_STREAM_FLAG_INACTIVE;
            const result = c.pw_stream_connect(stream.handle, c.PW_DIRECTION_OUTPUT, c.PW_ID_ANY, @intCast(flags), &params, params.len);
            if (result >= 0) return;
            return switch (@as(std.posix.E, @fromBackingInt(@intCast(-result)))) {
                .NOMEM => error.OutOfMemory,
                .HOSTDOWN, .CONNREFUSED, .NOENT => error.ConnectionRefused,
                else => error.Unexpected,
            };
        }

        /// Whether the daemon calls `process`. An inactive stream asks
        /// for nothing and wakes no thread.
        pub fn setActive(stream: Self, is_active: bool) void {
            _ = c.pw_stream_set_active(stream.handle, is_active);
        }

        /// Drops what the stream and its converter hold and have not
        /// played.
        pub fn flush(stream: Self) void {
            _ = c.pw_stream_flush(stream.handle, false);
        }

        /// Has the stream play what it holds and then call `drained`,
        /// without another `process`. This one call may come from
        /// `process`.
        pub fn drain(stream: Self) void {
            _ = c.pw_stream_flush(stream.handle, true);
        }

        /// The next buffer to fill, or null when the stream has none. For
        /// `process` only.
        pub fn dequeue(stream: Self) ?Buffer {
            const handle: *c.struct_pw_buffer = c.pw_stream_dequeue_buffer(stream.handle) orelse return null;
            const data = &handle.buffer.*.datas[0];
            const channels: usize = stream.format.channel_count;
            const floats: [*]f32 = @ptrCast(@alignCast(data.data orelse {
                _ = c.pw_stream_queue_buffer(stream.handle, handle);
                return null;
            }));
            const room = data.maxsize / (@sizeOf(f32) * channels);
            const asked: usize = @intCast(handle.requested);
            const moments = if (asked == 0) room else @min(asked, room);
            return .{ .handle = handle, .samples = floats[0 .. moments * channels] };
        }

        /// Hands `buffer` back with `moments` of sound at its start. For
        /// `process` only.
        pub fn queue(stream: Self, buffer: Buffer, moments: usize) void {
            const stride = @sizeOf(f32) * @as(usize, stream.format.channel_count);
            const chunk = buffer.handle.buffer.*.datas[0].chunk;
            chunk.*.offset = 0;
            chunk.*.stride = @intCast(stride);
            chunk.*.size = @intCast(moments * stride);
            // What the stream counts as queued is in moments, so that
            // `delay` reads it as time.
            buffer.handle.size = moments;
            _ = c.pw_stream_queue_buffer(stream.handle, buffer.handle);
        }

        /// Hands `buffer`, which `dequeue` gave, back with nothing in it,
        /// and the next `dequeue` gives it again. A buffer that is neither
        /// queued nor put back is lost to the stream, which may have no
        /// other. For `process` only.
        pub fn putBack(stream: Self, buffer: Buffer) void {
            _ = c.pw_stream_return_buffer(stream.handle, buffer.handle);
        }

        /// How long the next sample written takes to reach the speaker:
        /// what the stream has queued and its converter holds, and the
        /// delay of the graph less what passed since the graph said it, as
        /// `pipewire/stream.h` works it out. Null before the graph runs.
        /// For `process` only.
        pub fn delay(stream: Self) ?Io.Duration {
            var time: c.struct_pw_time = .{};
            if (c.pw_stream_get_time_n(stream.handle, &time, @sizeOf(c.struct_pw_time)) < 0) return null;
            if (time.rate.denom == 0) return null;
            const second: i128 = std.time.ns_per_s;
            const rate: i128 = stream.format.sample_rate;
            const held: i128 = @as(i128, time.buffered) + time.queued;
            const graph = @divFloor(@as(i128, time.delay) * second * time.rate.num, time.rate.denom);
            const passed = @as(i128, c.pw_stream_get_nsec(stream.handle)) - time.now;
            return .fromNanoseconds(@intCast(@divFloor(held * second, rate) + graph - passed));
        }
    };
}

fn set(properties: *c.struct_pw_properties, key: [:0]const u8, value: []const u8) void {
    var buffer: [256]u8 = undefined;
    // A value too long for the buffer is cut, which a name can bear.
    const len = @min(value.len, buffer.len - 1);
    @memcpy(buffer[0..len], value[0..len]);
    buffer[len] = 0;
    _ = c.pw_properties_set(properties, key.ptr, &buffer);
}

/// Where one channel plays alone.
const mono = [_]u32{c.SPA_AUDIO_CHANNEL_MONO};

/// Where the channels of stereo, 5.1 and 7.1 play, in the order FFmpeg's
/// default layout for each has them, which is the order the samples come
/// in.
const layout = [max_channels]u32{
    c.SPA_AUDIO_CHANNEL_FL, c.SPA_AUDIO_CHANNEL_FR,
    c.SPA_AUDIO_CHANNEL_FC, c.SPA_AUDIO_CHANNEL_LFE,
    c.SPA_AUDIO_CHANNEL_RL, c.SPA_AUDIO_CHANNEL_RR,
    c.SPA_AUDIO_CHANNEL_SL, c.SPA_AUDIO_CHANNEL_SR,
};

/// Where each channel of `count` plays, or nothing for a count whose
/// layout is no start of `layout`, such as 2.1 and 5.0. A sink mixes
/// channels it is told nothing of as they come.
fn positions(count: u8) []const u32 {
    return switch (count) {
        1 => &mono,
        2, 6, 8 => layout[0..count],
        else => &.{},
    };
}

/// Builds in `buffer` the pod that offers `format`, as
/// `spa_format_audio_raw_build` of `spa/param/audio/raw-utils.h` builds it
/// for `SPA_PARAM_EnumFormat`.
fn formatPod(buffer: []align(8) u8, format: Format) *const c.struct_spa_pod {
    var builder: c.struct_spa_pod_builder = undefined;
    c.spa_pod_builder_init(&builder, buffer.ptr, @intCast(buffer.len));
    var frame: c.struct_spa_pod_frame = undefined;
    _ = c.spa_pod_builder_push_object(&builder, &frame, c.SPA_TYPE_OBJECT_Format, c.SPA_PARAM_EnumFormat);
    _ = c.spa_pod_builder_prop(&builder, c.SPA_FORMAT_mediaType, 0);
    _ = c.spa_pod_builder_id(&builder, c.SPA_MEDIA_TYPE_audio);
    _ = c.spa_pod_builder_prop(&builder, c.SPA_FORMAT_mediaSubtype, 0);
    _ = c.spa_pod_builder_id(&builder, c.SPA_MEDIA_SUBTYPE_raw);
    _ = c.spa_pod_builder_prop(&builder, c.SPA_FORMAT_AUDIO_format, 0);
    _ = c.spa_pod_builder_id(&builder, c.SPA_AUDIO_FORMAT_F32);
    _ = c.spa_pod_builder_prop(&builder, c.SPA_FORMAT_AUDIO_rate, 0);
    _ = c.spa_pod_builder_int(&builder, @intCast(format.sample_rate));
    _ = c.spa_pod_builder_prop(&builder, c.SPA_FORMAT_AUDIO_channels, 0);
    _ = c.spa_pod_builder_int(&builder, format.channel_count);
    const places = positions(format.channel_count);
    if (places.len != 0) {
        _ = c.spa_pod_builder_prop(&builder, c.SPA_FORMAT_AUDIO_position, 0);
        _ = c.spa_pod_builder_array(&builder, @sizeOf(u32), c.SPA_TYPE_Id, @intCast(places.len), places.ptr);
    }
    const pod: *const c.struct_spa_pod = @ptrCast(@alignCast(c.spa_pod_builder_pop(&builder, &frame).?));
    return pod;
}

fn check(result: c_int) Error!void {
    if (result >= 0) return;
    return switch (@as(std.posix.E, @fromBackingInt(@intCast(-result)))) {
        .NOMEM => error.OutOfMemory,
        else => error.Unexpected,
    };
}
