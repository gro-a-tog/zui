//! The tests of `RenderDoc.zig` against the system's RenderDoc: the table
//! declared there against the installed `renderdoc_app.h`, and the library
//! itself. `zig build test-renderdoc` runs them, on a machine with
//! RenderDoc installed, as `context_test.zig` runs beside the renderer.

const std = @import("std");
const c = @import("renderdoc_c");
const RenderDoc = @import("RenderDoc.zig");

const testing = std.testing;

test {
    _ = RenderDoc;
}

test "the table of the API is laid out as the installed header's" {
    const header = c.RENDERDOC_API_1_6_0;
    try testing.expectEqual(@sizeOf(header), @sizeOf(RenderDoc.Api));
    inline for (.{
        .{ "GetAPIVersion", "getApiVersion" },
        .{ "GetNumCaptures", "getNumCaptures" },
        .{ "GetCapture", "getCapture" },
        .{ "StartFrameCapture", "startFrameCapture" },
        .{ "IsFrameCapturing", "isFrameCapturing" },
        .{ "EndFrameCapture", "endFrameCapture" },
        .{ "SetCaptureTitle", "set_capture_title" },
    }) |names| {
        try testing.expectEqual(@offsetOf(header, names[0]), @offsetOf(RenderDoc.Api, names[1]));
    }
}

test "the system's RenderDoc loads, at version 1.6 or later, and captures nothing unasked" {
    const renderdoc = try RenderDoc.load("librenderdoc.so");
    try testing.expect(renderdoc.version().order(.{ .major = 1, .minor = 6, .patch = 0 }) != .lt);
    try testing.expect(!renderdoc.isFrameCapturing());
    try testing.expectEqual(0, renderdoc.captureCount());
}
