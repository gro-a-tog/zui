//! RenderDoc's in-app API, loaded from the system's `librenderdoc.so` as
//! std/dynamic_library.zig loads a library, which captures a frame the
//! program asks for into a file that RenderDoc's replay opens, with each
//! draw, texture and buffer in it.
//!
//! zui loads it only when asked, with `ZUI_RENDERDOC`, so a program that
//! is not asked opens no library and pays one look at the environment when
//! its Vulkan context is made. RenderDoc's header is not needed to build
//! zui: the table of version 1.6.0 of the API is declared here, in the
//! order of `RENDERDOC_API_1_6_0` in `renderdoc_app.h`, and
//! `zig build test-renderdoc` compares it with the installed header. Only
//! this directory holds RenderDoc's C types and casts.

const RenderDoc = @This();

const std = @import("std");

const log = std.log.scoped(.renderdoc);

library: std.DynLib,
api: *const Api,

pub const LoadError = error{
    /// The library is not there, or it is not RenderDoc 1.6 or later.
    RenderDocUnavailable,
};

/// The version of the API that zui asks for, `eRENDERDOC_API_Version_1_6_0`.
const api_version = 10600;

/// RenderDoc's table of entry points, `RENDERDOC_API_1_6_0`, field by
/// field. A function that zui does not call is an opaque pointer.
pub const Api = extern struct {
    getApiVersion: *const fn (major: *c_int, minor: *c_int, patch: *c_int) callconv(.c) void,
    set_capture_option_u32: ?*const anyopaque,
    set_capture_option_f32: ?*const anyopaque,
    get_capture_option_u32: ?*const anyopaque,
    get_capture_option_f32: ?*const anyopaque,
    set_focus_toggle_keys: ?*const anyopaque,
    set_capture_keys: ?*const anyopaque,
    get_overlay_bits: ?*const anyopaque,
    mask_overlay_bits: ?*const anyopaque,
    remove_hooks: ?*const anyopaque,
    unload_crash_handler: ?*const anyopaque,
    setCaptureFilePathTemplate: *const fn (template: [*:0]const u8) callconv(.c) void,
    get_capture_file_path_template: ?*const anyopaque,
    getNumCaptures: *const fn () callconv(.c) u32,
    getCapture: *const fn (index: u32, filename: ?[*]u8, length: ?*u32, timestamp: ?*u64) callconv(.c) u32,
    trigger_capture: ?*const anyopaque,
    is_target_control_connected: ?*const anyopaque,
    launch_replay_ui: ?*const anyopaque,
    set_active_window: ?*const anyopaque,
    startFrameCapture: *const fn (device: ?*anyopaque, window: ?*anyopaque) callconv(.c) void,
    isFrameCapturing: *const fn () callconv(.c) u32,
    endFrameCapture: *const fn (device: ?*anyopaque, window: ?*anyopaque) callconv(.c) u32,
    trigger_multi_frame_capture: ?*const anyopaque,
    set_capture_file_comments: ?*const anyopaque,
    discard_frame_capture: ?*const anyopaque,
    show_replay_ui: ?*const anyopaque,
    set_capture_title: ?*const anyopaque,
};

/// Loads RenderDoc from `path`, such as `librenderdoc.so`, which the
/// loader finds where the system keeps libraries. A program that
/// `renderdoccmd capture` launched has it loaded already, and gets that
/// copy. Load it before the Vulkan instance is made, so that its layer
/// hooks the instance. The library stays loaded for the rest of the run,
/// since its hooks stay in the driver's calls.
pub fn load(path: [:0]const u8) LoadError!RenderDoc {
    var library = std.DynLib.openZ(path) catch return error.RenderDocUnavailable;
    errdefer library.close();
    const get_api = library.lookup(*const fn (version: c_int, api: *?*const Api) callconv(.c) c_int, "RENDERDOC_GetAPI") orelse return error.RenderDocUnavailable;
    var api: ?*const Api = null;
    if (get_api(api_version, &api) != 1) return error.RenderDocUnavailable;
    return .{ .library = library, .api = api orelse return error.RenderDocUnavailable };
}

/// The version of the library, which may be later than the API's.
pub fn version(renderdoc: RenderDoc) std.SemanticVersion {
    var major: c_int = 0;
    var minor: c_int = 0;
    var patch: c_int = 0;
    renderdoc.api.getApiVersion(&major, &minor, &patch);
    return .{ .major = @intCast(major), .minor = @intCast(minor), .patch = @intCast(patch) };
}

/// Where captures go: RenderDoc appends the frame's number and `.rdc` to
/// `template`, such as `/tmp/notes` for `/tmp/notes_frame12.rdc`.
pub fn setCaptureFileTemplate(renderdoc: RenderDoc, template: [:0]const u8) void {
    renderdoc.api.setCaptureFilePathTemplate(template.ptr);
}

/// Starts to capture whatever any device draws and presents, until
/// `endFrameCapture`.
pub fn startFrameCapture(renderdoc: RenderDoc) void {
    renderdoc.api.startFrameCapture(null, null);
}

pub fn isFrameCapturing(renderdoc: RenderDoc) bool {
    return renderdoc.api.isFrameCapturing() != 0;
}

/// Ends the capture and writes its file. Returns false when RenderDoc
/// captured nothing, as when its layer did not hook the instance.
pub fn endFrameCapture(renderdoc: RenderDoc) bool {
    return renderdoc.api.endFrameCapture(null, null) != 0;
}

pub fn captureCount(renderdoc: RenderDoc) u32 {
    return renderdoc.api.getNumCaptures();
}

/// The path of capture `index`, in `buffer`, or null when it does not fit
/// or there is no such capture.
pub fn capturePath(renderdoc: RenderDoc, index: u32, buffer: []u8) ?[]const u8 {
    var length: u32 = 0;
    if (renderdoc.api.getCapture(index, null, &length, null) == 0) return null;
    // The length counts the terminating zero.
    if (length == 0 or length > buffer.len) return null;
    if (renderdoc.api.getCapture(index, buffer.ptr, &length, null) == 0) return null;
    return buffer[0 .. length - 1];
}

/// What a Vulkan context captures with RenderDoc: nothing, unless
/// `ZUI_RENDERDOC` names the template of the capture's file. Then it
/// captures the frame that `ZUI_RENDERDOC_FRAME` numbers, counted from 1
/// over the presents of every renderer of the context, and by default the
/// first: the first frame after the GPU takes over from the CPU.
pub const Capture = struct {
    renderdoc: ?RenderDoc = null,
    frame: u32 = 1,
    presents: std.atomic.Value(u32) = .init(0),

    /// Reads the two variables, and loads RenderDoc when the first is set.
    /// A library that does not load is logged and leaves no capture.
    pub fn fromEnvironment() Capture {
        const template = std.c.getenv("ZUI_RENDERDOC") orelse return .{};
        return init(std.mem.span(template), std.c.getenv("ZUI_RENDERDOC_FRAME"), "librenderdoc.so") catch |err| {
            log.warn("ZUI_RENDERDOC is set, but librenderdoc.so did not load: {t}", .{err});
            return .{};
        };
    }

    /// As `fromEnvironment`, with the variables' values given, and RenderDoc
    /// loaded from `path`.
    pub fn init(template: [:0]const u8, frame: ?[*:0]const u8, path: [:0]const u8) LoadError!Capture {
        const renderdoc = try load(path);
        renderdoc.setCaptureFileTemplate(template);
        const number = if (frame) |text| std.fmt.parseInt(u32, std.mem.span(text), 10) catch 1 else 1;
        log.info("RenderDoc {f} captures frame {d} into {s}_frame<n>.rdc", .{ renderdoc.version(), number, template });
        return .{ .renderdoc = renderdoc, .frame = @max(number, 1) };
    }

    /// Counts a frame about to be drawn and presented, and starts to
    /// capture when it is the frame asked for. Returns whether it started,
    /// and then the caller ends the capture with `end` once the frame is
    /// presented.
    pub fn begin(capture: *Capture) bool {
        const renderdoc = capture.renderdoc orelse return false;
        if (capture.presents.fetchAdd(1, .monotonic) + 1 != capture.frame) return false;
        renderdoc.startFrameCapture();
        return true;
    }

    /// Ends the capture that `begin` started and logs its file.
    pub fn end(capture: *Capture) void {
        const renderdoc = capture.renderdoc.?;
        if (!renderdoc.endFrameCapture()) {
            log.warn("RenderDoc captured nothing of frame {d}: its layer did not hook the Vulkan instance", .{capture.frame});
            return;
        }
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const count = renderdoc.captureCount();
        if (count == 0) return;
        const path = renderdoc.capturePath(count - 1, &buffer) orelse return;
        log.info("RenderDoc captured frame {d} into {s}", .{ capture.frame, path });
    }
};

const testing = std.testing;

test "a library that is not there loads no RenderDoc" {
    try testing.expectError(error.RenderDocUnavailable, load("librenderdoc-not-installed.so"));
}

test "a library that is not RenderDoc loads no RenderDoc" {
    try testing.expectError(error.RenderDocUnavailable, load("libc.so.6"));
}

test "without RenderDoc, a capture starts nothing" {
    try testing.expectError(error.RenderDocUnavailable, Capture.init("unused", null, "librenderdoc-not-installed.so"));
    var capture: Capture = .{};
    try testing.expect(!capture.begin());
    try testing.expect(!capture.begin());
}
